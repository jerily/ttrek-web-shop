package require Tcl 9.1
package require ttrek-web-shop::manifest 0.2.3
package require tpersist
package require thashlib
package require ksuid
namespace eval ::ttrek::web::shop {
    variable root [file dirname [file normalize [info script]]]
    variable reads {order-counts cart-summary product-summaries list-products get-product get-delivery-rate delivery-settings delivery-catalog preview-delivery get-variant cart review-checkout list-orders get-order list-shipments get-shipment}
    variable writes {add-item set-quantity reserve-checkout cancel-order dispatch-shipment save-product save-variant set-delivery-rate remove-delivery-rate save-delivery-rule remove-delivery-rule publish-delivery-rules discard-delivery-draft set-variant-package}
}
# App handlers use shop operations for these records. Only the request-bound shop
# session receives the underlying broker. Inspect the same table nodes as persist.
proc ::ttrek::web::shop::app_data {broker operation args} {
    variable privateTables
    if {![info exists privateTables]} {
        variable root
        set schema [::tpersist::db_read_schema [file join $root sql shop.json]]
        set privateTables [lmap table [dict get $schema tables] {dict get $table name}]
    }
    set names {}
    switch -- $operation {
        db_tables {
            set visible {}
            foreach name [{*}$broker $operation {*}$args] {
                if {$name ni $privateTables} {lappend visible $name}
            }
            return $visible
        }
        db_execute {
            set query [lindex $args 0]
            lappend names [dict get $query table name]
            foreach join [dict getdef $query joins {}] {lappend names [dict get $join table name]}
        }
        db_increment - support_id {lappend names [lindex $args 0]}
    }
    foreach name $names {
        if {[string tolower $name] in $privateTables} {fail 403 "Use the shop command to access shop records."}
    }
    tailcall {*}$broker $operation {*}$args
}
proc ::ttrek::web::shop::mount {args} {
    variable root
    set options [::ttrek::web::core::options {-prefix /shop} {*}$args]
    set prefix [dict get $options -prefix]
    set manifest [::ttrek::web::core::manifest ttrek-web-shop]
    set plan [::ttrek::web::core::route_plan $manifest $prefix {}]
    set routes {}
    foreach decl [dict get $manifest routes] route [dict get $plan routes] {
        lappend routes [dict merge $decl $route]
    }
    dict create root $root routes $routes stylesheets [dict create [string trimright $prefix /]/_assets/shop.css [list ::ttrek::web::shop::stylesheet]]
}
proc ::ttrek::web::shop::stylesheet {request context params} {
    variable root
    ::ttrek::web::core::response 200 [expr {[dict get $request method] eq "GET" ? [::ttrek::web::core::read_text [file join $root assets shop.css]] : {}}] text/css
}
proc ::ttrek::web::shop::fail {code message} {throw [list TTREK DATA $code] $message}
proc ::ttrek::web::shop::integer {value minimum maximum} {
    if {![string is entier -strict $value] || $value < $minimum || $value > $maximum} {fail 422 "Expected a number from $minimum to $maximum."}
    expr {$value + 0}
}
proc ::ttrek::web::shop::short_text {value max {allowEmpty false}} {
    set value [string trim $value]
    if {(!$allowEmpty && $value eq {}) || [string length $value] > $max} {fail 422 "Check the length of the submitted text."}
    return $value
}
proc ::ttrek::web::shop::id {kind} {return "${kind}_[::ksuid::generate_ksuid]"}
proc ::ttrek::web::shop::money {amount} {format {$%d.%02d} [expr {$amount/100}] [expr {$amount%100}]}
proc ::ttrek::web::shop::safe_interp_shop {session mode operation args} {
    variable reads
    variable writes
    if {$operation ni $reads && $operation ni $writes} {fail 422 "Unknown shop operation."}
    if {$mode ne "write" && $operation in $writes} {fail 403 "This request can only read the shop."}
    $session call $operation {*}$args
}
# The command and its widget readers borrow the caller's transaction for precisely one request.
proc ::ttrek::web::shop::within {session script} {
    variable current
    set previous [expr {[info exists current] ? $current : {}}]
    set current $session
    try {
        set result [uplevel 1 $script]
        $session check
        return $result
    } finally {set current $previous}
}
proc ::ttrek::web::shop::active {} {
    variable current
    expr {[info exists current] && $current ne {}}
}
proc ::ttrek::web::shop::render_widgets {transaction render} {
    if {[active]} {return [{*}$render]}
    {*}$transaction [list ::ttrek::web::shop::render_layout $render]
}

proc ::ttrek::web::shop::render_layout {render commands mounts settings user store persist} {
    set session [Request new $persist $commands $mounts $settings {method GET} $user $store]
    try {dict create statusCode 200 fields [within $session $render]} finally {$session destroy}
}

source [file join $::ttrek::web::shop::root commerce.tcl]
source [file join $::ttrek::web::shop::root delivery.tcl]
source [file join $::ttrek::web::shop::root widgets.tcl]
package provide ttrek-web-shop::handler 1.0
package provide ttrek-web-shop 0.2.3

# Entry point for the host's verified paymentSettled delivery, inside its transaction.
proc ::ttrek::web::shop::settled {broker buyer checkout} {
    set session [Request new $broker {} {} {} {} $buyer]
    try {$session settle $checkout succeeded} finally {$session destroy}
}

# Only the trusted scheduler receives pending checkout IDs and their verified owners.
proc ::ttrek::web::shop::expired_reservations {broker cursor} {
    set q [::tpersist::db_select shop_purchases -columns {id public_id buyer checkout_id state}]
    set q [::tpersist::db_where $q -expr {state='pending' AND created_at<=:cutoff AND id>:cursor}]
    set q [::tpersist::db_limit [::tpersist::db_order_by $q -expr {id ASC}] 40]
    dict get [{*}$broker db_execute $q -params [dict create cutoff [expr {[clock seconds]-1800}] cursor $cursor]] rows
}
