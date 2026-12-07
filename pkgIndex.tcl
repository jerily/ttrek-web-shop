package ifneeded ttrek-web-shop::manifest 0.1.1 [list apply {{dir} {
    package require ttrek-web-core 0.2.19
    ::ttrek::web::core::register ttrek-web-shop $dir
    package provide ttrek-web-shop::manifest 0.1.1
}} $dir]
package ifneeded ttrek-web-shop 0.1.1 [list source [file join $dir shop.tcl]]
package ifneeded ttrek-web-shop::handler 1.0 [list package require ttrek-web-shop 0.1.1]
