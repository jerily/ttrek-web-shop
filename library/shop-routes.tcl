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
