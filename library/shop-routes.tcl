namespace eval ::app {}
proc ::app::shop_page {slot {properties {}}} {
    set plan [widget collect [list shop/$slot $properties shop_body]]
    render shop-page.jinja {} -widgets $plan
}
proc ::app::shop_cart {request params user} {shop_page cart}
proc ::app::shop_checkout {request params user} {shop_page checkout [dict create selection [dict getdef $request input query selection {}]]}
proc ::app::shop_review {request params user} {
    set form [dict get $request input body]
    if {![csrf verify [dict get $form csrf]]} {return [respond 403 {Submit the form again.}]}
    shop_page checkout [dict create selection [dict get $form selection]]
}
proc ::app::shop_reserve {request params user} {
    set form [dict get $request input body]
    set result [shop reserve-checkout [dict get $form review_token] $form [dict get $form csrf]]
    redirect [dict get $result checkout_url]
}
proc ::app::shop_add {request params user} {
    set form [dict get $request input body]
    shop add-item [dict get $form variant] [dict get $form quantity] [dict get $form csrf]
    redirect [dict get [shop cart-summary] cart_url]
}
proc ::app::shop_quantity {request params user} {
    set form [dict get $request input body]
    shop set-quantity [dict get $params line] [dict get $form quantity] [dict get $form csrf]
    redirect [dict get [shop cart-summary] cart_url]
}
proc ::app::shop_orders {request params user} {shop_page orders [dict create page [dict getdef $request input query page 1]]}
proc ::app::shop_order {request params user} {shop_page order [dict create id [dict get $params id]]}
proc ::app::shop_cancel {request params user} {
    shop cancel-order [dict get $params id] [dict get $request input body csrf]
    redirect "[string trimright [dict get $::app::mount_paths ttrek-web-shop] /]/orders/[urlencode [dict get $params id]]"
}
proc ::app::shop_shipments {request params user} {shop_page shipments [dict create page [dict getdef $request input query page 1]]}
proc ::app::shop_shipment {request params user} {shop_page shipment [dict create id [dict get $params id]]}
proc ::app::shop_dispatch {request params user} {
    set form [dict get $request input body]
    shop dispatch-shipment [dict get $params id] [dict get $form revision] [dict getdef $form tracking {}] [dict get $form csrf]
    redirect "[string trimright [dict get $::app::mount_paths ttrek-web-shop] /]/shipments/[urlencode [dict get $params id]]"
}

proc ::app::shop_delivery_settings {request params user} {
    shop_page delivery_settings [dict filter [dict getdef $request input query {}] key owner rule legacy_country variant page search catalog_page]
}
proc ::app::shop_usd_cents {amount {empty -1}} {
    if {$amount eq {}} {return $empty}
    if {![regexp {^([0-9]{1,6})(?:\.([0-9]{1,2}))?$} $amount -> dollars cents]} {
        throw {TTREK DATA 422} "Enter a USD amount with up to two decimal places."
    }
    expr {100*[scan $dollars %d]+[scan [string range "${cents}00" 0 1] %d]}
}
proc ::app::shop_delivery_update {request params user} {
    set form [dict get $request input body]
    set csrfToken [dict get $form csrf]
    if {![csrf verify $csrfToken]} {return [respond 403 {Submit the form again.}]}
    set owner [dict get $form owner]
    set action [dict get $form action]
    set required [dict getdef {save {price country method revision} remove {rule revision} publish revision discard revision
        preview sample_country country_save {country price method revision} country_remove {country revision} package {variant revision}} $action {}]
    foreach field $required {
        if {![dict exists $form $field]} {return [respond 422 {A required delivery field is missing.}]}
    }
    set props [dict create owner $owner]
    set revision [dict getdef $form revision 0]
    try {
        switch -- $action {
            save {
                dict set props rule [dict getdef $form rule {}]
                set rule $form
                dict set rule fee [shop_usd_cents [dict get $form price]]
                dict set rule threshold [shop_usd_cents [dict getdef $form free_over {}]]
                if {[dict getdef $form basis flat] eq "distance"} {
                    dict set rule per_km [shop_usd_cents [dict getdef $form price_km {}] 0]
                }
                foreach k {minimum maximum} {
                    if {[dict getdef $rule $k {}] eq {}} {dict unset rule $k}
                }
                shop save-delivery-rule $owner [dict get $props rule] $revision $rule $csrfToken
            }
            remove {shop remove-delivery-rule $owner [dict get $form rule] $revision $csrfToken}
            publish {shop publish-delivery-rules $owner $revision $csrfToken}
            discard {shop discard-delivery-draft $owner $revision $csrfToken}
            preview {
                dict set props sample_subtotal [shop_usd_cents [dict getdef $form sample_price {}] 0]
                return [shop_page delivery_settings $props]
            }
            country_save {
                set fee [shop_usd_cents [dict get $form price]]
                set threshold [shop_usd_cents [dict getdef $form free_over {}]]
                shop set-delivery-rate $owner [dict get $form country] [dict get $form method] $fee $threshold $revision $csrfToken
            }
            country_remove {shop remove-delivery-rate $owner [dict get $form country] $revision $csrfToken}
            package {
                set package {}
                foreach k {weight_g length_mm width_mm height_mm} {
                    set value [dict getdef $form $k {}]
                    dict set package $k [expr {$value eq {} ? 0 : $value}]
                }
                shop set-variant-package [dict get $form variant] $revision $package $csrfToken
            }
            default {return [respond 422 {Choose a delivery settings action.}]}
        }
    } trap {TTREK DATA 422} message {
        dict set props error $message
        if {$action eq "save" && [dict get $props rule] eq {}} {dict set props rule new}
        if {$action eq "country_save"} {dict set props legacy_country [dict get $form country]}
        if {$action eq "package"} {dict set props variant [dict get $form variant]}
        return [shop_page delivery_settings $props]
    }
    set base [string trimright [dict get $::app::mount_paths ttrek-web-shop] /]
    set url "$base/delivery/settings?owner=[urlencode $owner]"
    if {$action eq "package"} {append url "&variant=[urlencode [dict get $form variant]]#shop-catalog"}
    if {$action eq "country_save"} {append url "&legacy_country=[urlencode [dict get $form country]]#shop-country"}
    redirect $url
}
