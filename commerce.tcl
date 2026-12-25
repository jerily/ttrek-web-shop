# The broker executes tpersist statements in the caller's project and transaction.
# Services are request-bound public commands supplied by the host.
oo::class create ::ttrek::web::shop::Request {
    variable broker services mounts settings request buyer sellerName changed failure csrfToken store
    constructor {persist bindings prefixes options input user {accountStore {}}} {
        namespace path [list ::ttrek::web::shop ::tpersist ::oo::Helpers]
        set store $accountStore
        set broker $persist
        set services $bindings
        set mounts $prefixes
        set settings $options
        if {[dict getdef $settings checkout_mode single_seller] ni {single_seller combined}} {fail 422 "Choose single_seller or combined checkout."}
        set request $input
        set buyer [dict getdef $user id {}]
        set sellerName [dict getdef $user display_name $buyer]
        set changed 0
        set failure {}
    }
    method service {name args} {
        if {![dict exists $services $name]} {fail 403 "This service is unavailable for this request."}
        {*}[dict get $services $name] {*}$args
    }
    method input {} {dict getdef $request input body {}}
    method url {suffix} {return "[string trimright [dict get $mounts ttrek-web-shop] /]$suffix"}
    method login {url} {
        return "[string trimright [dict get $mounts ttrek-web-user] /]/login?return_to=[::twebserver::encode_uri_component $url]"
    }
    method payment_updates_url {} {
        return "[string trimright [dict get $mounts ttrek-web-payments] /]/assets/updates.js"
    }
    method authenticated {} {expr {$buyer ne {}}}
    method Member {} {if {$buyer eq {}} {fail 403 "Sign in to use your shop account."}}
    method DirectoryTable {} {
        set table [dict getdef $settings seller_directory {}]
        if {![regexp {^[a-z][a-z0-9_]*$} $table]} {fail 422 "Invalid seller directory."}
        return $table
    }
    method Directory {member} {
        set table [my DirectoryTable]
        set q [db_where [db_select $table -columns {shop_name buying_paused selling_paused}] -expr {member_id=:member}]
        lindex [dict get [my Run [db_limit $q 1] [dict create member $member]] rows] 0
    }
    method Seller {} {
        if {[dict getdef $settings seller_directory {}] ne {}} {
            set profile [my Directory $buyer]
            if {[dict getdef $profile shop_name {}] eq {}} {fail 403 "Open a shop to sell."}
            set sellerName [dict get $profile shop_name]
            return $buyer
        }
        if {![my service accounts has_permission shop.sell]} {fail 403 "Seller access required."}
        return [expr {[dict getdef $settings merchant_id {}] ne {} ? [dict get $settings merchant_id] : $buyer}]
    }
    method Run {query {params {}}} {
        set result [{*}$broker db_execute $query -params $params]
        if {[dict get $query kind] ne "select"} {incr changed}
        return $result
    }
    method One {table condition params} {
        set q [db_where [db_select $table] -expr $condition]
        lindex [dict get [my Run [db_limit $q 1] $params] rows] 0
    }
    method Insert {table values} {my Run [db_values [db_insert $table] $values]}
    method Update {table values condition params} {
        dict get [my Run [db_where [db_values [db_update $table] $values] -expr $condition] $params] rowcount
    }
    method LockBasket {} {
        set q [db_values [db_insert shop_baskets] [dict create buyer $buyer]]
        my Run [db_on_conflict $q buyer [dict create buyer $buyer]]
    }
    method check {} {if {$failure ne {}} {lassign $failure message opts; return -options $opts $message}}
    method call {operation args} {
        my check
        if {$operation ni {cart-summary product-summaries list-products get-product get-variant}} {my Member}
        if {$operation in $::ttrek::web::shop::writes} {
            if {[dict getdef $request method {}] ne "POST" || ![my service csrf verify [lindex $args end]]} {fail 403 "Submit the form again."}
            set csrfToken [lindex $args end]
            set args [lrange $args 0 end-1]
        }
        if {$operation in {add-item reserve-checkout} && [dict getdef $settings seller_directory {}] ne {} &&
            [dict getdef [my Directory $buyer] buying_paused 0]} {fail 403 "Buying is paused for this account."}
        set before $changed
        try {my $operation {*}$args} on error {message opts} {
            if {[dict get $opts -errorcode] eq {TCL WRONGARGS}} {dict set opts -errorcode {TTREK DATA 422}; set message "Check the arguments to shop $operation."}
            if {$changed != $before} {set failure [list $message $opts]}
            return -options $opts $message
        }
    }
    method save-product {product revision title {origin {}}} {
        set seller [my Seller]
        set title [short_text $title 180]
        set origin [short_text $origin 160 true]
        if {$product eq {}} {
            if {[integer $revision 0 2147483646] != 0} {fail 409 "Use revision zero to create a product."}
            set product [id product]
            my Insert shop_listings [dict create public_id $product seller_id $seller seller_name [expr {$seller eq $buyer ? $sellerName : $seller}] title $title ship_from $origin revision 1]
        } elseif {![my Update shop_listings [dict create title $title ship_from $origin revision [expr {[integer $revision 1 2147483646]+1}]] {public_id=:p AND seller_id=:s AND revision=:rev} [dict create p $product s $seller rev $revision]]} {fail 409 "Reload the product before saving."}
        return $product
    }
    method save-variant {product variant revision label amount stock active} {
        set seller [my Seller]
        if {[my One shop_listings {public_id=:p AND seller_id=:s} [dict create p $product s $seller]] eq {}} {fail 404 "Product not found."}
        set values [dict create label [short_text $label 120 true] unit_amount [integer $amount 1 99999999] stock [integer $stock 0 999999999] active [integer $active 0 1]]
        if {$variant eq {}} {
            if {[integer $revision 0 2147483646] != 0} {fail 409 "Use revision zero to create a variant."}
            set count [db_where [db_select shop_variants -expr {COUNT(*) AS n}] -expr {product_id=:p}]
            if {[dict get [lindex [dict get [my Run $count [dict create p $product]] rows] 0] n]>=100} {fail 422 "A product can have up to 100 variants."}
            set variant [id variant]
            my Insert shop_variants [dict merge $values [dict create public_id $variant product_id $product seller_id $seller revision 1]]
        } else {
            dict set values revision [expr {[integer $revision 1 2147483646]+1}]
            if {![my Update shop_variants $values {public_id=:v AND product_id=:p AND seller_id=:s AND revision=:rev} [dict create v $variant p $product s $seller rev $revision]]} {fail 409 "Stock or listing details changed. Review them before saving."}
        }
        return $variant
    }
    method set-delivery-rate {owner country method fee threshold revision} {
        if {![my service accounts has_permission shop.delivery]} {fail 403 "Delivery settings access required."}
        set country [string toupper $country]
        if {$owner eq {} || [string length $owner]>128 || ![regexp {^[A-Z]{2}$} $country]} {fail 422 "Choose a seller or * and a two-letter destination country."}
        set values [dict create method [short_text $method 80] fee [integer $fee 0 99999999] threshold [integer $threshold -1 99999999] revision [expr {[integer $revision 0 2147483646]+1}]]
        set params [dict create owner $owner country $country]
        if {$revision == 0} {
            set q [db_values [db_insert shop_delivery_rates] [dict merge $values $params]]
            set n [dict get [my Run [db_on_conflict $q {owner country} {}]] rowcount]
        } else {set n [my Update shop_delivery_rates $values {owner=:owner AND country=:country AND revision=:revision} [dict merge $params [dict create revision $revision]]]}
        if {!$n} {fail 409 "Delivery terms changed. Reload the rate."}
        return [dict get $values revision]
    }
    method Visible {q sellerColumn} {
        if {[dict getdef $settings seller_directory {}] eq {}} {return $q}
        set q [db_join $q [db_table [my DirectoryTable] -as directory] [db_eq [db_col member_id -table directory] $sellerColumn]]
        db_where $q [db_or [db_eq [db_col selling_paused -table directory] [db_value 0]] [db_eq $sellerColumn [db_value $buyer]]]
    }
    method product-summaries {products} {
        if {[llength $products]>100} {fail 422 "Request at most 100 product summaries."}
        if {![llength $products]} {return {}}
        set q [db_select [db_table shop_variants -as v] -expr {product_id,MIN(unit_amount) AS price,SUM(stock) AS stock,COUNT(*) AS options}]
        set q [my Visible $q [db_col seller_id -table v]]
        set keys [lmap product $products {db_value $product}]
        set q [db_where [db_where $q -expr {active=1}] [db_in [db_col product_id] $keys]]
        set result {}
        foreach row [dict get [my Run [db_limit [db_group_by $q -expr product_id] 100]] rows] {
            dict set result [dict get $row product_id] $row
        }
        return $result
    }
    method list-products {{page 1} {limit 20}} {
        set page [integer $page 1 10000]; set limit [integer $limit 1 40]
        set q [db_select [db_table shop_listings -as p] -expr {p.public_id,p.title,p.seller_id,p.seller_name,MIN(v.unit_amount) AS minimum_amount,MAX(v.unit_amount) AS maximum_amount,SUM(v.stock) AS stock}]
        set q [db_join $q [db_table shop_variants -as v] -expr {p.public_id=v.product_id}]
        set q [my Visible $q [db_col seller_id -table p]]
        set q [db_group_by [db_where $q -expr {v.active=1}] -expr {p.id,p.public_id,p.title,p.seller_id,p.seller_name}]
        set q [db_offset [db_limit [db_order_by $q -expr {p.id DESC}] [expr {$limit+1}]] [expr {($page-1)*$limit}]]
        set rows [dict get [my Run $q] rows]
        return [dict create products [lrange $rows 0 $limit-1] next_page [expr {[llength $rows]>$limit ? $page+1 : {}}] currency usd]
    }
    method get-product {product} {
        set item [my One shop_listings {public_id=:p} [dict create p $product]]
        if {$item ne {} && [dict getdef $settings seller_directory {}] ne {} && [dict get $item seller_id] ne $buyer &&
            [dict getdef [my Directory [dict get $item seller_id]] selling_paused 1]} {fail 404 "Product not found."}
        set q [db_where [db_select shop_variants] -expr {product_id=:p AND active=1}]
        set variants [dict get [my Run [db_limit [db_order_by $q -expr {id ASC}] 100] [dict create p $product]] rows]
        if {$item eq {} || ![llength $variants]} {fail 404 "Product not found."}
        dict merge $item [dict create variants $variants currency usd]
    }
    method get-delivery-rate {owner country} {
        if {![my service accounts has_permission shop.delivery]} {fail 403 "Delivery settings access required."}
        my One shop_delivery_rates {owner=:o AND country=:c} [dict create o $owner c [string toupper $country]]
    }
    method get-variant {variant} {
        set q [db_select [db_table shop_variants -as v] -expr {v.public_id,v.product_id,v.label,v.unit_amount,v.stock,v.revision,v.weight_g,v.length_mm,v.width_mm,v.height_mm,v.seller_id,p.seller_name,p.title}]
        set q [db_join $q [db_table shop_listings -as p] -expr {p.public_id=v.product_id}]
        set q [my Visible $q [db_col seller_id -table v]]
        set row [lindex [dict get [my Run [db_limit [db_where $q -expr {v.public_id=:v AND v.active=1}] 1] [dict create v $variant]] rows] 0]
        if {$row eq {}} {fail 404 "Variant not found."}
        dict set row currency usd
        return $row
    }
    method cart-summary {} {
        set url [my url /cart]
        set count 0
        if {$buyer ne {}} {
            set q [db_where [db_select shop_basket_lines -expr {SUM(quantity) AS units}] -expr {buyer=:b}]
            set result [lindex [dict get [my Run $q [dict create b $buyer]] rows] 0]
            if {[string is integer -strict [dict getdef $result units {}]]} {set count [dict get $result units]}
        } else {set url [my login $url]}
        dict create cart_url $url unit_count $count
    }
    method add-item {variant qty} {
        set qty [integer $qty 1 9999]
        my LockBasket
        set v [my get-variant $variant]
        if {[dict getdef $settings seller_directory {}] ne {} && [my Directory $buyer] eq {}} {
            set q [db_values [db_insert [my DirectoryTable]] [dict create member_id $buyer member_name $sellerName]]
            my Run [db_on_conflict $q member_id {}]
        }
        if {[dict getdef $settings seller_directory {}] ne {} && [dict getdef [my Directory [dict get $v seller_id]] selling_paused 1]} {
            fail 409 "This shop is unavailable."
        }
        set line [my One shop_basket_lines {buyer=:b AND variant_id=:v} [dict create b $buyer v $variant]]
        set qty [expr {$qty+[dict getdef $line quantity 0]}]
        if {$qty>[dict get $v stock] || $qty>9999} {fail 409 "Review the available quantity."}
        if {$line eq {}} {
            set q [db_where [db_select shop_basket_lines -expr {COUNT(*) AS n}] -expr {buyer=:b}]
            if {[dict get [lindex [dict get [my Run $q [dict create b $buyer]] rows] 0] n]>=12} {fail 422 "A cart can hold twelve different items."}
            set key [id line]
            my Insert shop_basket_lines [dict create buyer $buyer variant_id $variant public_id $key quantity $qty seen_amount [dict get $v unit_amount] revision 1]
        } else {
            set key [dict get $line public_id]
            my SetLine $line $qty [dict get $v unit_amount]
        }
        return $key
    }
    method SetLine {line qty amount} {
        my Update shop_basket_lines [dict create quantity $qty seen_amount $amount revision [expr {[dict get $line revision]+1}]] {public_id=:l AND buyer=:b} [dict create l [dict get $line public_id] b $buyer]
    }
    method set-quantity {key qty} {
        set qty [integer $qty 0 9999]
        my LockBasket
        set params [dict create b $buyer l $key]
        set line [my One shop_basket_lines {public_id=:l AND buyer=:b} $params]
        if {$line eq {}} {fail 404 "Cart line not found."}
        if {$qty==0} {
            my Run [db_where [db_delete shop_basket_lines] -expr {public_id=:l AND buyer=:b}] $params
        } else {
            set v [my get-variant [dict get $line variant_id]]
            if {$qty>[dict get $v stock]} {fail 409 "Review the available quantity."}
            my SetLine $line $qty [dict get $v unit_amount]
        }
        return $key
    }
    method cart {} {
        set q [db_select [db_table shop_basket_lines -as c] -expr {c.public_id AS line_id,c.quantity,c.seen_amount,c.revision AS line_revision,v.public_id AS variant_id,v.seller_id,v.label,v.stock,v.unit_amount,v.active,v.revision AS variant_revision,v.weight_g,v.length_mm,v.width_mm,v.height_mm,p.seller_name,p.title,p.ship_from,p.revision AS product_revision}]
        set q [db_join $q [db_table shop_variants -as v] -expr {v.public_id=c.variant_id}]
        set q [db_join $q [db_table shop_listings -as p] -expr {p.public_id=v.product_id}]
        set q [db_order_by [db_where $q -expr {c.buyer=:b}] -expr {c.id ASC}]
        set groups {}; set subtotal 0
        foreach line [dict get [my Run [db_limit $q 12] [dict create b $buyer]] rows] {
            set seller [dict get $line seller_id]
            set group [dict getdef $groups $seller [dict create seller_id $seller seller_name [dict get $line seller_name] subtotal 0 lines {}]]
            dict set line available [expr {[dict get $line active] && [dict get $line stock]>=[dict get $line quantity]}]
            dict set line price_changed [expr {[dict get $line seen_amount]!=[dict get $line unit_amount]}]
            dict set line amount [expr {[dict get $line unit_amount]*[dict get $line quantity]}]
            dict incr group subtotal [dict get $line amount]
            incr subtotal [dict get $line amount]
            dict lappend group lines $line
            dict set groups $seller $group
        }
        return [dict create groups [dict values $groups] subtotal $subtotal currency usd checkout_mode [dict getdef $settings checkout_mode single_seller]]
    }
    method Address {fields} {
        set selected [dict getdef $fields saved_address {}]
        if {$selected ne {}} {return [my service address_book resolve shipping $selected]}
        my service address_book normalize $fields
    }
    method review-checkout {selection {destination {}} {choices {}}} {
        set cart [my cart]
        set groups [dict get $cart groups]
        if {$selection eq {} && [llength $groups]==1} {set selection [dict get [lindex $groups 0] seller_id]}
        if {$selection eq {} && [dict get $cart checkout_mode] eq "combined"} {set selection *}
        if {$selection eq "*" && [dict get $cart checkout_mode] ne "combined"} {fail 422 "Choose a seller to check out."}
        set state [expr {$destination eq {} ? "needs_destination" : "ready"}]
        set address {}
        if {$destination ne {}} {
            set address [my Address $destination]
            set sellers [lmap group $groups {dict get $group seller_id}]
            set tables [my DeliveryTables $sellers [dict get $address country]]
        }
        if {[catch {dict size $choices} count] || $count>12} {fail 422 "Choose delivery services again."}
        set accepted {}
        set selected {}; set terms {}; set subtotal 0; set delivery 0
        foreach group $groups {
            set seller [dict get $group seller_id]
            if {$selection ne "*" && $selection ne $seller} continue
            if {[dict getdef $settings seller_directory {}] ne {} &&
                [dict getdef [my Directory $seller] selling_paused 1]} {set state stock_changed}
            set amount [dict get $group subtotal]
            incr subtotal $amount
            foreach line [dict get $group lines] {
                if {![dict get $line available]} {set state stock_changed}
                lappend terms [lmap k {line_id line_revision quantity variant_revision product_revision unit_amount} {dict get $line $k}]
            }
            if {$address ne {}} {
                set quote [my DeliveryOptions $tables $seller $address [parcel_metrics $group]]
                set options [dict get $quote options]
                if {![llength $options]} {
                    dict set group delivery_missing 1
                    if {$state eq "ready"} {
                        set state [expr {[dict get $quote configured] ? "delivery_unavailable" : "delivery_unconfigured"}]
                    }
                } else {
                    set chosen [lindex $options 0]
                    if {[dict exists $choices $seller]} {
                        set chosen {}
                        foreach option $options {
                            if {[dict get $option service] eq [dict get $choices $seller]} {set chosen $option; break}
                        }
                        if {$chosen eq {}} {
                            if {$state eq "ready"} {set state delivery_choice_changed}
                            set chosen [lindex $options 0]
                        }
                    }
                    set fee [dict get $chosen delivery_fee]
                    set group [dict merge $group [dict remove $chosen rank terms]]
                    dict set group options [lmap option $options {dict remove $option rank terms}]
                    dict set group has_choices [expr {[llength $options]>1}]
                    dict set accepted $seller [dict get $chosen service]
                    incr delivery $fee
                    lappend terms [dict get $chosen terms]
                }
            }
            lappend selected $group
        }
        if {![llength $selected]} {set state [expr {[llength $groups] ? "choose_seller" : "empty"}]}
        set total [expr {$subtotal+$delivery}]
        if {$total>99999999} {set state amount_too_large}
        if {![my service payments availability] && $state eq "ready"} {set state payments_unavailable}
        set token {}
        if {$state eq "ready"} {
            set values [lmap k [lsort [dict keys $address]] {list $k [dict get $address $k]}]
            set digest [::thashlib::sha256 -hex [encoding convertto utf-8 [list $buyer $selection $terms $values [dict getdef $destination saved_address {}] $total]]]
            set token "$selection/$digest"
        }
        return [dict create state $state selection $selection groups $selected subtotal $subtotal delivery_fee $delivery total $total currency usd review_token $token destination $address delivery_choices $accepted]
    }
    method reserve-checkout {token destination} {
        if {![regexp {^([^/]{1,128})/([0-9a-f]{64})$} $token -> selection digest]} {fail 422 "Review the order before paying."}
        my LockBasket
        set previous [my One shop_purchases {buyer=:b AND review_token=:t} [dict create b $buyer t $token]]
        if {$previous ne {}} {
            return [my Reservation $previous]
        }
        set review [my review-checkout $selection $destination [dict getdef $destination delivery_choices {}]]
        if {[dict get $review state] ne "ready" || [dict get $review review_token] ne $token} {fail 409 "Your items or delivery terms changed. Review checkout again."}
        set order [id order]
        foreach group [dict get $review groups] {
            foreach line [dict get $group lines] {
                set qty [dict get $line quantity]
                set q [db_values [db_update shop_variants] [dict create stock [db_expr {stock-:qty}] revision [db_expr {revision+1}]] -expressions]
                set q [db_where $q -expr {public_id=:v AND revision=:r AND stock>=:qty AND active=1}]
                if {![dict get [my Run $q [dict create v [dict get $line variant_id] r [dict get $line variant_revision] qty $qty]] rowcount]} {fail 409 "Availability changed. Review the cart."}
                my Insert shop_purchase_lines [dict merge [dict filter $line key variant_id seller_id title ship_from label quantity unit_amount] [dict create order_id $order]]
                my Run [db_where [db_delete shop_basket_lines] -expr {public_id=:l AND buyer=:b}] [dict create l [dict get $line line_id] b $buyer]
            }
            my Insert shop_delivery_groups [dict merge [dict filter $group key seller_id seller_name method subtotal delivery_fee] [dict create order_id $order]]
        }
        set hold {}
        if {[dict getdef $settings expire_reservations false]} {lappend hold 1800}
        set checkout [my service payments order_checkout [dict get $review total] usd {*}$hold]
        set address [dict get $review destination]
        set delivery [my service address_book format $address]
        if {[dict getdef $settings encrypt_delivery false]} {
            set delivery [::ttrek::web::user::seal $store $delivery [list shop.delivery $buyer $order]]
        }
        set row [dict merge [dict filter $review key subtotal delivery_fee total currency] [dict create public_id $order buyer $buyer review_token $token support_id [{*}$broker support_id shop_purchases -prefix ORD] state pending checkout_id [dict get $checkout id] checkout_url [dict get $checkout checkout_url] delivery $delivery encrypted [expr {[dict getdef $settings encrypt_delivery false] ? 1 : 0}] created_at [clock seconds]]]
        my Insert shop_purchases $row
        if {[dict getdef $destination saved_address {}] eq {} && [dict getdef $destination save_address 0] eq "1"} {my service address_book remember $address $csrfToken}
        my Reservation $row
    }
    method Reservation {row} {
        dict create order_id [dict get $row public_id] checkout_url [expr {[dict get $row state] eq "pending" ? [dict get $row checkout_url] : [my url /orders/[dict get $row public_id]]}]
    }
    method List {q params key page limit} {
        set page [integer $page 1 10000]; set limit [integer $limit 1 40]
        set q [db_offset [db_limit $q [expr {$limit+1}]] [expr {($page-1)*$limit}]]
        set result [dict get [my Run $q $params] rows]
        dict create $key [lrange $result 0 $limit-1] next_page [expr {[llength $result]>$limit ? $page+1 : {}}]
    }
    method list-orders {{page 1} {limit 20}} {
        set q [db_where [db_select shop_purchases -columns {public_id support_id state created_at subtotal delivery_fee currency total}] -expr {buyer=:buyer}]
        my List [db_order_by $q -expr {id DESC}] [dict create buyer $buyer] orders $page $limit
    }
    method list-shipments {{page 1} {limit 20}} {
        set seller [my Seller]
        set q [db_select [db_table shop_parcels -as s] -expr {s.public_id,s.revision,s.state,s.order_id,p.support_id,p.currency,g.subtotal,g.delivery_fee,g.subtotal+g.delivery_fee AS total}]
        set q [db_join $q [db_table shop_purchases -as p] -expr {p.public_id=s.order_id}]
        set q [db_join $q [db_table shop_delivery_groups -as g] -expr {g.order_id=s.order_id AND g.seller_id=s.seller_id}]
        set q [db_where $q -expr {s.seller_id=:seller}]
        my List [db_order_by $q -expr {s.id DESC}] [dict create seller $seller] shipments $page $limit
    }
    method Rows {table order {seller {}}} {
        set q [db_where [db_select $table] -expr {order_id=:o}]
        set p [dict create o $order]
        if {$seller ne {}} {set q [db_where $q -expr {seller_id=:s}]; dict set p s $seller}
        dict get [my Run [db_limit [db_order_by $q -expr {id ASC}] 12] $p] rows
    }
    method Lines {order {seller {}}} {
        set lines {}
        foreach line [my Rows shop_purchase_lines $order $seller] {
            dict set line amount [expr {[dict get $line unit_amount]*[dict get $line quantity]}]
            lappend lines $line
        }
        return $lines
    }
    method Delivery {row} {
        set value [dict get $row delivery]
        if {[dict getdef $row encrypted 0]} {
            return [::ttrek::web::user::unseal $store $value [list shop.delivery [dict get $row buyer] [dict get $row public_id]]]
        }
        return $value
    }
    method order-counts {} {
        if {![my service accounts has_permission shop.manage]} {fail 403 "Shop administration access required."}
        set counts {pending 0 paid 0 canceled 0}
        set q [db_group_by [db_select shop_purchases -expr {state, COUNT(*) AS n}] -expr state]
        foreach row [dict get [my Run [db_limit $q 3]] rows] {dict set counts [dict get $row state] [dict get $row n]}
        return $counts
    }
    method get-order {order} {
        set r [my One shop_purchases {public_id=:o AND buyer=:b} [dict create o $order b $buyer]]
        if {$r eq {}} {fail 404 "Order not found."}
        dict set r delivery [my Delivery $r]
        dict set r groups [my Rows shop_delivery_groups $order]
        dict set r lines [my Lines $order]
        dict set r shipments [my Rows shop_parcels $order]
        dict remove $r review_token checkout_id
    }
    method get-shipment {id} {
        set seller [my Seller]
        set r [my One shop_parcels {public_id=:id AND seller_id=:s} [dict create id $id s $seller]]
        if {$r eq {}} {fail 404 "Shipment not found."}
        set order [dict get $r order_id]
        set parent [my One shop_purchases {public_id=:o} [dict create o $order]]
        dict set parent delivery [my Delivery $parent]
        dict merge $r [dict filter $parent key support_id delivery currency] [lindex [my Rows shop_delivery_groups $order $seller] 0] [dict create public_id $id lines [my Lines $order $seller]]
    }
    method dispatch-shipment {id revision {tracking {}}} {
        set seller [my Seller]
        set revision [integer $revision 1 2147483646]
        if {![my Update shop_parcels [dict create state dispatched tracking [short_text $tracking 120 true] revision [expr {$revision+1}]] {public_id=:id AND seller_id=:s AND revision=:r AND state='placed'} [dict create id $id s $seller r $revision]]} {fail 409 "Reload the shipment before dispatching."}
        return [expr {$revision+1}]
    }
    method close-reservation {order} {
        if {[dict get $order state] ne "pending"} {return}
        set checkout [dict get $order checkout_id]
        set status [my service payments close_checkout $checkout]
        if {$status in {canceled succeeded}} {my settle $checkout $status}
    }
    method cancel-order {id} {
        set order [my One shop_purchases {public_id=:id AND buyer=:b} [dict create id $id b $buyer]]
        if {$order eq {}} {fail 404 "Order not found."}
        my close-reservation $order
        return [my get-order $id]
    }
    # Called only by trusted verified settlement or the result of payments close_checkout.
    method settle {checkout status} {
        set params [dict create c $checkout b $buyer]
        set row [my One shop_purchases {checkout_id=:c AND buyer=:b} $params]
        if {$row eq {} || [dict get $row state] ne "pending"} {return}
        set state [dict get {succeeded paid canceled canceled} $status]
        if {![my Update shop_purchases [dict create state $state] {checkout_id=:c AND buyer=:b AND state='pending'} $params]} {return}
        set order [dict get $row public_id]
        if {$state eq "paid"} {
            foreach group [my Rows shop_delivery_groups $order] {
                my Insert shop_parcels [dict create public_id [id shipment] order_id $order seller_id [dict get $group seller_id] state placed revision 1]
            }
        } else {
            foreach line [my Rows shop_purchase_lines $order] {
                set q [db_values [db_update shop_variants] [dict create stock [db_expr {stock+:qty}] revision [db_expr {revision+1}]] -expressions]
                my Run [db_where $q -expr {public_id=:v}] [dict create qty [dict get $line quantity] v [dict get $line variant_id]]
            }
        }
    }
}
