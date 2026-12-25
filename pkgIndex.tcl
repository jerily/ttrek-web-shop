package ifneeded ttrek-web-shop::manifest 0.2.3 [list apply {{dir} {
    package require ttrek-web-core 0.3.3
    ::ttrek::web::core::register ttrek-web-shop $dir
    package provide ttrek-web-shop::manifest 0.2.3
}} $dir]
package ifneeded ttrek-web-shop 0.2.3 [list source [file join $dir shop.tcl]]
package ifneeded ttrek-web-shop::handler 1.0 [list package require ttrek-web-shop 0.2.3]
