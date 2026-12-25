namespace eval ::ttrek::web::shop {}

proc ::ttrek::web::shop::postal_key {value} {
    string toupper [string map {" " "" "-" ""} [string trim $value]]
}

proc ::ttrek::web::shop::coordinate {value limit} {
    if {![regexp {^-?[0-9]{1,3}(\.[0-9]{1,8})?$} $value] || abs(double($value)) > $limit} {
        fail 422 "Enter latitude and longitude in decimal degrees."
    }
    return $value
}

proc ::ttrek::web::shop::delivery_rule {input} {
    set rule [dict create service [string tolower [dict getdef $input service standard]] \
        method [short_text [dict getdef $input method {}] 80] \
        country [string toupper [dict getdef $input country *]] \
        region [string toupper [short_text [dict getdef $input region {}] 100 true]] \
        postal [postal_key [dict getdef $input postal {}]] basis [dict getdef $input basis flat]]
    dict with rule {
        if {![regexp {^[a-z][a-z0-9_-]{0,39}$} $service]} {fail 422 "Choose a service code using letters, digits, hyphens or underscores."}
        if {$country ne "*" && ![regexp {^[A-Z]{2}$} $country]} {fail 422 "Choose a two-letter country or * for worldwide delivery."}
        if {$postal ne {} && ![regexp {^[A-Z0-9]{1,20}\*?$} $postal]} {fail 422 "Enter a postal code or end a postal prefix with *."}
        if {$country eq "*" && ($region ne {} || $postal ne {} || $basis eq "distance")} {fail 422 "Choose a country for local delivery."}
        if {$basis ni {flat weight volume distance}} {fail 422 "Choose a supported pricing basis."}
    }
    dict set rule fee [integer [dict getdef $input fee {}] 0 99999999]
    dict set rule threshold [integer [dict getdef $input threshold -1] -1 99999999]
    if {$basis in {weight volume}} {
        set minimum [integer [dict getdef $input minimum 0] 0 999999999]
        set maximum [integer [dict getdef $input maximum 999999999] $minimum 999999999]
        dict set rule minimum $minimum
        dict set rule maximum $maximum
    }
    if {$basis eq "distance"} {
        foreach {key limit} {latitude 90 longitude 180} {
            dict set rule $key [coordinate [dict getdef $input $key {}] $limit]
        }
        dict set rule radius_km [integer [dict getdef $input radius_km {}] 1 20000]
        dict set rule per_km [integer [dict getdef $input per_km {}] 0 99999999]
        set centres {}
        foreach line [split [dict getdef $input postal_centres {}] "\n"] {
            if {[string trim $line] eq {}} continue
            set parts [lmap part [split $line ,] {string trim $part}]
            lassign $parts code lat lon
            set code [postal_key $code]
            if {[llength $parts]!=3 || ![regexp {^[A-Z0-9]{1,20}$} $code] || [dict exists $centres $code]} {
                fail 422 "Use one unique postal code, latitude and longitude per line, separated by commas."
            }
            dict set centres $code [list [coordinate $lat 90] [coordinate $lon 180]]
        }
        if {![dict size $centres]} {fail 422 "Enter a postal centre for distance pricing."}
        dict set rule centres $centres
    }
    return $rule
}

# One service has at most one applicable price at a given geographic specificity.
proc ::ttrek::web::shop::check_bands {rules} {
    set zones {}
    dict for {key rule} $rules {
        set zone [lmap field {service country region postal} {dict get $rule $field}]
        foreach other [dict getdef $zones $zone {}] {
            set basis [dict get $rule basis]
            if {$basis in {weight volume} && $basis eq [dict get $other basis] &&
                ([dict get $rule maximum] < [dict get $other minimum] ||
                 [dict get $other maximum] < [dict get $rule minimum])} continue
            fail 422 "Overlapping rules for the same service and area. Change the service, area or band."
        }
        dict lappend zones $zone $rule
    }
}

proc ::ttrek::web::shop::distance_km {lat1 lon1 lat2 lon2} {
    set rad [expr {acos(-1)/180}]
    set a [expr {sin(($lat2-$lat1)*$rad/2)**2 +
        cos($lat1*$rad)*cos($lat2*$rad)*sin(($lon2-$lon1)*$rad/2)**2}]
    expr {12742 * asin(sqrt(min(1.0,max(0.0,$a))))}
}

proc ::ttrek::web::shop::parcel_metrics {group} {
    set weight 0
    set volume 0
    set weighed 1
    set measured 1
    foreach line [dict get $group lines] {
        set qty [dict get $line quantity]
        if {![dict get $line weight_g]} {set weighed 0}
        incr weight [expr {$qty*[dict get $line weight_g]}]
        set size [expr {[dict get $line length_mm]*[dict get $line width_mm]*[dict get $line height_mm]}]
        if {!$size} {set measured 0}
        incr volume [expr {$qty*$size}]
    }
    dict create subtotal [dict get $group subtotal] weight [expr {$weighed ? $weight : -1}] \
        volume [expr {$measured ? ($volume+999)/1000 : -1}]
}

# A successful match returns its fee and geographic specificity. Longer prefixes win.
proc ::ttrek::web::shop::match_delivery {rule address parcel} {
    dict with rule {}
    if {$country ne "*" && $country ne [dict get $address country]} {return {}}
    if {$region ne {} && $region ne [string toupper [string trim [dict getdef $address state {}]]]} {return {}}
    set code [postal_key [dict getdef $address postal_code {}]]
    if {$postal ne {} && ![string match $postal $code]} {return {}}
    switch -- $basis {
        weight - volume {
            set value [dict get $parcel $basis]
            if {$value < $minimum || $value > $maximum} {return {}}
        }
        distance {
            if {![dict exists $centres $code]} {return {}}
            set km [distance_km $latitude $longitude {*}[dict get $centres $code]]
            if {$km > $radius_km} {return {}}
            incr fee [expr {round($km*$per_km)}]
        }
    }
    if {$threshold>=0 && [dict get $parcel subtotal]>=$threshold} {set fee 0}
    set specificity [expr {($country ne "*") + 2*($region ne {})}]
    if {$postal ne {}} {
        incr specificity [expr {4*[string length [string trimright $postal *]] + 4 + 128*([string index $postal end] ne "*")}]
    }
    list $specificity $fee [expr {$basis eq "distance" ? [format %.1f $km] : {}}]
}

oo::define ::ttrek::web::shop::Request {
    method DeliveryAdmin {} {
        if {![my service accounts has_permission shop.delivery]} {fail 403 "Delivery settings access required."}
    }
    method Policy {owner} {
        set row [my One shop_delivery_policies {owner=:o} [dict create o $owner]]
        if {$row eq {}} {return [dict create owner $owner revision 0 published_revision 0 published {} draft {}]}
        return $row
    }
    method delivery-settings {{owner *} {page 1}} {
        my DeliveryAdmin
        set owner [short_text $owner 128]
        set page [integer $page 1 10000]
        set q [db_where [db_select shop_delivery_rates] -expr {owner=:o}]
        set q [db_offset [db_limit [db_order_by $q -expr {country ASC}] 21] [expr {20*($page-1)}]]
        set rows [dict get [my Run $q [dict create o $owner]] rows]
        dict merge [my Policy $owner] [dict create legacy [lrange $rows 0 19] next_page [expr {[llength $rows]>20 ? $page+1 : 0}] \
            free_countries [dict getdef $settings free_delivery_countries {}]]
    }
    method remove-delivery-rate {owner country revision} {
        my DeliveryAdmin
        set q [db_where [db_delete shop_delivery_rates] -expr {owner=:o AND country=:c AND revision=:rev}]
        set result [my Run $q [dict create o $owner c [string toupper $country] rev [integer $revision 1 2147483647]]]
        if {![dict get $result rowcount]} {fail 409 "Reload the country rate before removing it."}
    }
    method SavePolicy {owner revision changes} {
        dict set changes revision [expr {$revision+1}]
        if {$revision == 0} {
            set row [dict merge {published_revision 0 published {} draft {}} $changes [list owner $owner]]
            set q [db_values [db_insert shop_delivery_policies] $row]
            set count [dict get [my Run [db_on_conflict $q owner {}]] rowcount]
        } else {
            set count [my Update shop_delivery_policies $changes {owner=:o AND revision=:rev} [dict create o $owner rev $revision]]
        }
        if {!$count} {fail 409 "Delivery settings changed. Reload the page before saving."}
        return [dict get $changes revision]
    }
    method Draft {owner revision} {
        my DeliveryAdmin
        set row [my Policy [short_text $owner 128]]
        if {[integer $revision 0 2147483646] != [dict get $row revision]} {fail 409 "Reload the delivery settings before editing."}
        return $row
    }
    method save-delivery-rule {owner id revision input} {
        set policy [my Draft $owner $revision]
        set rules [dict get $policy draft]
        if {$id eq {}} {
            if {[dict size $rules]>=64} {fail 422 "A delivery policy can contain up to 64 rules."}
            set id [id rate]
        } elseif {![dict exists $rules $id]} {fail 404 "Delivery rule not found."}
        dict set rules $id [delivery_rule $input]
        check_bands $rules
        if {[string length [encoding convertto utf-8 $rules]] > 60000} {fail 422 "The delivery rules exceed the storage limit."}
        set rev [my SavePolicy [dict get $policy owner] $revision [dict create draft $rules]]
        dict create rule $id revision $rev
    }
    method remove-delivery-rule {owner id revision} {
        set policy [my Draft $owner $revision]
        if {![dict exists $policy draft $id]} {fail 404 "Delivery rule not found."}
        my SavePolicy [dict get $policy owner] $revision [dict create draft [dict remove [dict get $policy draft] $id]]
    }
    method publish-delivery-rules {owner revision} {
        set row [my Draft $owner $revision]
        my SavePolicy [dict get $row owner] $revision [dict create published [dict get $row draft] published_revision [expr {$revision+1}]]
    }
    method discard-delivery-draft {owner revision} {
        set row [my Draft $owner $revision]
        my SavePolicy [dict get $row owner] $revision [dict create draft [dict get $row published]]
    }
    method delivery-catalog {{search {}} {page 1}} {
        my DeliveryAdmin
        set params {}
        set q [db_select [db_table shop_variants -as v] -expr {v.public_id,v.label,v.seller_id,p.seller_name,p.title}]
        set q [db_join $q [db_table shop_listings -as p] -expr {p.public_id=v.product_id}]
        set q [db_where $q -expr {v.active=1}]
        set search [short_text $search 100 true]
        if {$search ne {}} {
            set q [db_where $q -expr {p.title LIKE :term OR p.seller_name LIKE :term OR v.label LIKE :term}]
            dict set params term "%$search%"
        }
        set page [integer $page 1 10000]
        set q [db_offset [db_limit [db_order_by $q -expr {p.title ASC,v.id ASC}] 11] [expr {10*($page-1)}]]
        set rows [dict get [my Run $q $params] rows]
        dict create variants [lrange $rows 0 9] next_page [expr {[llength $rows]>10 ? $page+1 : 0}]
    }
    method set-variant-package {variant revision package} {
        set params [dict create v $variant rev [integer $revision 1 2147483646]]
        set condition {public_id=:v AND revision=:rev}
        if {![my service accounts has_permission shop.delivery]} {
            dict set params seller [my Seller]
            append condition { AND seller_id=:seller}
        }
        set values [dict create revision [expr {$revision+1}]]
        foreach field {weight_g length_mm width_mm height_mm} {
            dict set values $field [integer [dict getdef $package $field 0] 0 999999]
        }
        set dims [lmap k {length_mm width_mm height_mm} {expr {[dict get $values $k]>0}}]
        if {0 in $dims && 1 in $dims} {fail 422 "Enter all three packed dimensions or leave all three empty."}
        if {![my Update shop_variants $values $condition $params]} {fail 409 "Reload the variant before saving package measurements."}
        return [dict get $values revision]
    }
    # Load both owner scopes once for the selected cart, including multi-seller checkout.
    method DeliveryTables {sellers country {previewOwner {}}} {
        set owners [lsort -unique [list * {*}$sellers]]
        set clause [db_in [db_col owner] [lmap owner $owners {db_value $owner}]]
        set columns {owner published_revision published}
        if {$previewOwner ne {}} {lappend columns draft}
        set q [db_where [db_select shop_delivery_policies -columns $columns] $clause]
        set tables {}
        foreach row [dict get [my Run [db_limit $q 13]] rows] {
            set owner [dict get $row owner]
            set view [expr {$owner eq $previewOwner ? "draft" : "published"}]
            dict set tables $owner rules [dict get $row $view]
            dict set tables $owner revision [dict get $row published_revision]
        }
        set q [db_where [db_select shop_delivery_rates] $clause]
        set local [db_where $q -expr {country=:country}]
        foreach row [dict get [my Run [db_limit $local 13] [dict create country $country]] rows] {
            dict set tables [dict get $row owner] legacy $row
        }
        set q [db_where [db_select shop_delivery_rates -columns owner] $clause]
        foreach row [dict get [my Run [db_limit [db_group_by $q -expr owner] 13]] rows] {
            dict set tables [dict get $row owner] configured 1
        }
        return $tables
    }
    method DeliveryOptions {tables seller address parcel} {
        set options {}
        set configured 0
        set country [dict get $address country]
        foreach scope [lsort -unique [list * $seller]] {
            set legacy [dict getdef $tables $scope legacy {}]
            set rules [dict getdef $tables $scope rules {}]
            if {[dict size $rules] || [dict exists $tables $scope configured]} {set configured 1}
            if {$legacy ne {}} {
                dict set rules legacy [dict merge $legacy {service standard basis flat region {} postal {}}]
            }
            dict for {id rule} $rules {
                set match [match_delivery $rule $address $parcel]
                if {$match eq {}} continue
                lassign $match specific fee km
                set service [dict get $rule service]
                set rank [expr {1024*($scope ne "*")+2*$specific+($id ne "legacy")}]
                if {[dict exists $options $service] && $rank <= [dict get $options $service rank]} continue
                if {$id eq "legacy"} {
                    set terms [list $seller [dict get $legacy id] [dict get $legacy revision] $fee]
                } else {
                    set terms [list $seller $id [dict get $tables $scope revision] $service $fee]
                }
                dict set options $service [dict create service $service method [dict get $rule method] delivery_fee $fee terms $terms rank $rank]
                if {$km ne {}} {dict set options $service distance_km $km}
            }
        }
        if {![dict size $options] && $country in [dict getdef $settings free_delivery_countries {}]} {
            dict set options standard [dict create service standard method Standard delivery_fee 0 terms [list $seller default 0 0] rank 0]
        }
        set ordered {}
        foreach service [lsort [dict keys $options]] {lappend ordered [dict get $options $service]}
        # Tcl's stable sort retains service-code order for equal prices.
        set pairs [lmap option $ordered {list [dict get $option delivery_fee] $option}]
        dict create options [lmap pair [lsort -integer -index 0 $pairs] {lindex $pair 1}] configured $configured
    }
    method preview-delivery {owner seller address parcel} {
        my DeliveryAdmin
        if {$owner ne "*" || $seller eq {}} {set seller $owner}
        set country [string toupper [dict getdef $address country {}]]
        if {![regexp {^[A-Z]{2}$} $country]} {fail 422 "Enter a destination country code."}
        dict set address country $country
        set sample [dict create subtotal [integer [dict getdef $parcel subtotal 0] 0 99999999]]
        foreach key {weight volume} {dict set sample $key [integer [dict getdef $parcel $key -1] -1 999999999]}
        set tables [my DeliveryTables [list $seller] $country $owner]
        set quote [my DeliveryOptions $tables $seller $address $sample]
        lmap option [dict get $quote options] {dict remove $option rank terms}
    }
}
