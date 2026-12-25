# Data preparation runs after registry authorization. All shop reads use the same
# restricted shop command as a generated handler, even inside writable requests.
proc ::ttrek::web::shop::prepare {name props request context} {
    variable current
    if {![active]} {error "Shop widget requires a request-bound shop reader."}
    set shop [list ::ttrek::web::shop::safe_interp_shop $current read]
    set fields [dict create base [list S [$current url {}]] signed_in [list BOOL [$current authenticated]]]
    set form [$current input]
    if {$name in {add_to_cart cart checkout order shipment delivery_settings} && [$current authenticated]} {dict set fields csrf [list S [$current service csrf issue]]}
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
        delivery_settings {return [dict merge $fields [delivery_settings_fields $shop $props $form]]}
        checkout {
            set selection [dict get $props selection]
            set quoting [expr {[dict exists $form selection] && [dict exists $form csrf]}]
            set destination [expr {$quoting ? $form : {}}]
            if {!$quoting} {
                foreach entry [$current service address_book list shipping] {
                    if {[dict get $entry default_shipping]} {
                        set destination [dict create saved_address [dict get $entry selection]]
                        break
                    }
                }
            }
            set choices [dict getdef $form delivery_choices {}]
            if {[catch {dict size $choices} count] || $count>12} {fail 422 "Choose delivery services again."}
            if {[dict exists $form change_seller] && [dict exists $form change_service]} {
                dict set choices [dict get $form change_seller] [dict get $form change_service]
            }
            set review [{*}$shop review-checkout $selection $destination $choices]
            dict set fields picker [list S [$current service address_book picker shipping $destination]]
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
            if {$name eq "shipments"} {
                dict set fields can_configure [list BOOL [$current service accounts has_permission shop.delivery]]
            }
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
            groups - lines - orders - shipments - options - rules - legacy - variants {
                dict set result $key [list L [lmap item $value {list M [fields $item]}]]
            }
            subtotal - delivery_fee - total - amount - unit_amount - seen_amount {
                dict set result $key [list N $value]
                dict set result ${key}_label [list S [money $value]]
            }
            stock - quantity - unit_count - revision - next_page - page {
                if {$value eq {}} {set value 0}
                dict set result $key [list N $value]
            }
            available - active - price_changed - delivery_missing - has_choices {dict set result $key [list BOOL $value]}
            default {dict set result $key [list S $value]}
        }
    }
    return $result
}

# Form amounts are decimal dollars. Public shop operations take integer cents.
proc ::ttrek::web::shop::amount_input {cents} {
    if {$cents<0} {return {}}
    format "%d.%02d" [expr {$cents/100}] [expr {$cents%100}]
}
proc ::ttrek::web::shop::delivery_settings_fields {shop props form} {
    set owner [dict get $props owner]
    set page [dict get $props page]
    set policy [{*}$shop delivery-settings $owner $page]
    set selected [dict get $props rule]
    set editing [expr {$selected ne {}}]
    if {$selected eq "new"} {set selected {}}
    set rows {}
    set editor {service standard method Standard country {} basis flat fee -1 threshold -1}
    dict for {key rule} [dict get $policy draft] {
        set row [dict remove $rule centres]
        dict set row id $key
        dict set row fee_label [money [dict get $rule fee]]
        if {[dict get $rule threshold] >= 0} {dict set row free_label [money [dict get $rule threshold]]}
        if {[dict exists $rule per_km]} {dict set row per_km_label [money [dict get $rule per_km]]}
        lappend rows $row
        if {$key eq $selected} {set editor $rule}
    }
    if {$selected ne {} && ![dict exists $policy draft $selected]} {fail 404 "Delivery rule not found."}
    set country [dict get $props legacy_country]
    set legacy {}
    if {$country ne {}} {
        set legacy [{*}$shop get-delivery-rate $owner $country]
        if {$legacy eq {}} {fail 404 "Country rate not found."}
    }
    set sampled [expr {[dict getdef $form action {}] eq "preview"}]
    set error [dict get $props error]
    set options {}
    if {$sampled && $error eq {}} {
        set address [dict create country [dict get $form sample_country] state [dict getdef $form sample_region {}] postal_code [dict getdef $form sample_postal {}]]
        set basket [dict create subtotal [dict get $props sample_subtotal]]
        foreach key {weight volume} {
            set value [dict getdef $form sample_$key {}]
            if {$value ne {}} {dict set basket $key $value}
        }
        try {
            set options [{*}$shop preview-delivery $owner [dict getdef $form sample_seller $owner] $address $basket]
        } trap {TTREK DATA 422} message {set error $message}
    }
    set changes [expr {[dict get $policy draft] ne [dict get $policy published]}]
    set data [fields [dict create owner $owner owner_query [::twebserver::encode_uri_component $owner] revision [dict get $policy revision] \
        rules $rows legacy [dict get $policy legacy] options $options next_page [dict get $policy next_page] page $page \
        free_countries [dict get $policy free_countries] error $error]]
    dict set data dirty [list BOOL $changes]
    dict set data editing [list BOOL $editing]
    dict set data sampled [list BOOL $sampled]
    dict set data sample [list M [fields [dict filter $form key sample_*]]]
    dict set editor price [amount_input [dict get $editor fee]]
    dict set editor free_over [amount_input [dict get $editor threshold]]
    dict set editor price_km [amount_input [dict getdef $editor per_km -1]]
    set lines {}
    dict for {code point} [dict getdef $editor centres {}] {lappend lines [join [list $code {*}$point] {, }]}
    dict set editor postal_centres [join $lines "\n"]
    set action [dict getdef $form action {}]
    if {$error ne {} && $action eq "save"} {
        set editor [dict merge $editor [dict filter $form key method country price free_over service region postal basis minimum maximum latitude longitude radius_km price_km postal_centres]]
        dict set data revision [list N [dict get $form revision]]
    }
    dict set data editor [list M [fields $editor]]
    dict set data edited_rule [list S $selected]
    if {$editing} {
        package require ttrek-web-address-book
        set countries [::ttrek::web::address_book::reference countries]
        set current [dict get $editor country]
        if {[regexp {^[A-Z]{2}$} $current] && ![dict exists $countries $current]} {
            dict set countries $current $current
        }
        set options {}
        dict for {code label} $countries {lappend options [list $label $code]}
        dict set data countries [list L [lmap option [lsort -dictionary -index 0 $options] {
            lassign $option label code
            list M [fields [list label $label code $code]]
        }]]
        return [::ttrek::web::core::page_bundle $data ui-blocks]
    }
    if {$legacy ne {}} {
        dict set legacy price [amount_input [dict get $legacy fee]]
        dict set legacy free_over [amount_input [dict get $legacy threshold]]
        if {$error ne {} && $action eq "country_save"} {
            set legacy [dict merge $legacy [dict filter $form key method price free_over revision]]
        }
        dict set data country_rate [list M [fields $legacy]]
    }
    set search [dict get $props search]
    set catalog_page [dict get $props catalog_page]
    set catalog [{*}$shop delivery-catalog $search $catalog_page]
    set variants {}
    foreach v [dict get $catalog variants] {
        dict set v owner_query [::twebserver::encode_uri_component [dict get $v seller_id]]
        lappend variants $v
    }
    set data [dict merge $data [fields [dict create search $search search_query [::twebserver::encode_uri_component $search] variants $variants]]]
    dict set data catalog_page [list N $catalog_page]
    dict set data catalog_next [list N [dict get $catalog next_page]]
    set variant [dict get $props variant]
    if {$variant ne {}} {
        set package [{*}$shop get-variant $variant]
        if {$error ne {} && $action eq "package"} {
            set package [dict merge $package [dict filter $form key weight_g length_mm width_mm height_mm revision]]
        }
        dict set data package [list M [fields $package]]
    }
    return $data
}
