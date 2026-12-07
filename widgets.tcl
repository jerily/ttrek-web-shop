# Data preparation runs after registry authorization. All shop reads use the same
# restricted shop command as a generated handler, even inside writable requests.
proc ::ttrek::web::shop::prepare {name props request context} {
    variable current
    if {![active]} {error "Shop widget requires a request-bound shop reader."}
    set shop [list ::ttrek::web::shop::safe_interp_shop $current read]
    set fields [dict create base [list S [$current url {}]] signed_in [list BOOL [$current authenticated]]]
    set form [$current input]
    if {$name in {add_to_cart cart checkout order shipment} && [$current authenticated]} {dict set fields csrf [list S [$current service csrf issue]]}
    switch -- $name {
        cart_link {
            set summary [{*}$shop cart-summary]
            set style [dict get $props style]
            set badge [dict get $props badge]
            if {$style ni {text icon icon_text} || $badge ni {auto always hidden}} {fail 422 "Choose a supported cart link style and badge."}
            set icon [dict get $props icon]
            if {$style ne "text"} {dict set fields icon_url [list S [::ttrek::web::components::icon $icon]]}
            return [dict merge $fields [fields $summary] [fields $props] [dict create show_badge [list BOOL [expr {$badge eq "always" || ($badge eq "auto" && [dict get $summary unit_count]>0)}]]]]
        }
        add_to_cart {
            set item [{*}$shop get-variant [dict get $props variant]]
            dict set fields max_quantity [list N [expr {min(9999,[dict get $item stock])}]]
            dict set fields login_url [list S [$current login [$current url /cart]]]
            return [dict merge $fields [fields $item]]
        }
        cart {return [dict merge $fields [fields [{*}$shop cart]]]}
        checkout {
            set selection [dict get $props selection]
            set quoting [expr {[dict exists $form selection] && [dict exists $form csrf]}]
            set destination [expr {$quoting ? $form : {}}]
            set review [{*}$shop review-checkout $selection $destination]
            dict set fields picker [list S [$current service address_book_picker shipping $destination]]
            dict set fields delivery_label [list S [expr {[dict get $review destination] eq {} ? {} : [$current service address_book format [dict get $review destination]]}]]
            set hidden {}
            foreach key {saved_address save_address name organization line1 line2 city state postal_code country phone} {
                if {[dict exists $destination $key]} {lappend hidden [list M [dict create name [list S $key] value [list S [dict get $destination $key]]]]}
            }
            dict set fields address_fields [list L $hidden]
            return [dict merge $fields [fields [dict remove $review destination]]]
        }
        orders - recent_orders - shipments - recent_shipments {
            set type [expr {[string match *orders $name] ? "orders" : "shipments"}]
            set page [dict getdef $props page 1]
            set limit [expr {[string match recent_* $name] ? 3 : 20}]
            return [dict merge $fields [fields [{*}$shop list-$type $page $limit]] [dict create page [list N $page]]]
        }
        order - shipment {
            set record [{*}$shop get-$name [dict get $props id]]
            if {$name eq "order" && [dict get $record state] eq "pending"} {
                dict set fields updates_url [list S [$current payment_updates_url]]
            }
            return [dict merge $fields [fields $record]]
        }
    }
}
proc ::ttrek::web::shop::fields {row} {
    set result {}
    dict for {key value} $row {
        switch -- $key {
            groups - lines - orders - shipments {
                dict set result $key [list L [lmap item $value {list M [fields $item]}]]
            }
            subtotal - delivery_fee - total - amount - unit_amount - seen_amount {
                dict set result $key [list N $value]
                dict set result ${key}_label [list S [money $value]]
            }
            stock - quantity - unit_count - revision {dict set result $key [list N $value]}
            available - active - price_changed {dict set result $key [list BOOL $value]}
            default {dict set result $key [list S $value]}
        }
    }
    return $result
}
