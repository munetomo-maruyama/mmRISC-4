#---------------------------------------------------------------------------
# trial_vlane_floor.tcl : the second step of trial_vlane.sh (Plan/P1.md 8.39)
#
# In the first run Vivado spread 2 of the 6 lanes over both sides of the places
# in the top row of the XC7A200T that have no slices (X52 to X113 of Y0-49 and
# of Y200-249). Run in LitexSystem/build/trial_vlane<N>/ after its first run:
#   1. reports on the first run: failing endpoints by unit, where units lie
#   2. places the same netlist twice, with the lanes kept in regions:
#        mid : all lanes in the 3 middle rows of clock regions
#        cor : the lanes in the 4 corners, none across a gap
#   3. routes the better one, unless its placement misses by more than LIMIT
# No bitstream. Results: floor/
#---------------------------------------------------------------------------
set LIMIT -0.5
set VL    CPU_TOP/u_cpu/u_core/u_vload
file mkdir floor

# the unit a pin or cell belongs to
proc unit {n} {
    if {[regexp {^CPU_TOP/u_cpu/u_core/u_vload/g_l\[(\d+)\]} $n - g]} { return "lane $g" }
    if {[regexp {^CPU_TOP/u_cpu/(u_core/u_\w+|u_\w+)/} $n - u]}       { return $u }
    if {[regexp {^CPU_TOP/} $n]}                                       { return CPU_TOP }
    return SoC
}

proc wns {} { return [get_property SLACK [get_timing_paths -setup -max_paths 1 -nworst 1]] }

# failing endpoints by unit, the worst paths outside the lanes, cells by place
proc tv_report {name} {
    set f [open floor/$name.txt w]
    puts $f "$name: worst slack [wns] ns"
    set paths [get_timing_paths -setup -max_paths 5000 -nworst 1 -slack_lesser_than 0]
    puts $f "\nfailing endpoints: [llength $paths]\n\nfrom -> to, endpoints, worst slack, total"
    set core {}
    foreach p $paths {
        set s [get_property SLACK $p]
        set a [get_property STARTPOINT_PIN $p]
        set b [get_property ENDPOINT_PIN $p]
        set k "[unit $a] -> [unit $b]"
        if {![info exists n($k)]} { set n($k) 0; set w($k) 0.0; set t($k) 0.0 }
        incr n($k)
        set t($k) [expr {$t($k) + $s}]
        if {$s < $w($k)} { set w($k) $s }
        if {![string match "*lane*" $k]} { lappend core [list $s $a $b] }
    }
    set rows {}
    foreach k [array names n] { lappend rows [list $k $n($k) $w($k) $t($k)] }
    foreach r [lsort -real -index 2 $rows] { puts $f [format "%-40s %6d %8.3f %10.3f" {*}$r] }
    puts $f "\nfailing endpoints outside the lanes: [llength $core]; the worst 30:"
    foreach r [lrange [lsort -real -index 0 $core] 0 29] { puts $f [join $r "  "] }
    # cells by place: rows of clock regions, and the two sides of the gaps
    set cells [get_cells -hierarchical -filter {IS_PRIMITIVE && LOC =~ SLICE_*}]
    foreach c [get_property NAME $cells] l [get_property LOC $cells] {
        if {![regexp {^SLICE_X(\d+)Y(\d+)$} $l - x y]} continue
        set u [unit $c]
        set seen($u) 1
        incr q($u,[expr {$y / 50}],[expr {$x >= 82}])
    }
    puts $f "\ncells in slices by clock region row (left/right); rows 0 and 4 have no slices in X52-X113"
    foreach u [lsort [array names seen]] {
        set o [format "%-20s" $u]
        for {set y 0} {$y < 5} {incr y} {
            foreach x {0 1} { if {![info exists q($u,$y,$x)]} { set q($u,$y,$x) 0 } }
            append o [format " %6d/%-6d" $q($u,$y,0) $q($u,$y,1)]
        }
        puts $f $o
    }
    close $f
    puts "trial_vlane_floor: floor/$name.txt written, worst slack [wns] ns"
}

proc lanes_in {name cells region} {
    if {[llength $cells] == 0} { error "trial_vlane_floor: no cells for $name" }
    create_pblock $name
    add_cells_to_pblock [get_pblocks $name] $cells
    resize_pblock [get_pblocks $name] -add $region
}

proc tv_place {name} {
    global VL
    open_checkpoint digilent_nexys_video_synth.dcp
    opt_design -directive default
    set_property CLOCK_DEDICATED_ROUTE FALSE [get_nets -of_objects [get_pins mmrisc_jtag_tck_ibuf/O]]
    set_property CLOCK_DEDICATED_ROUTE FALSE [get_nets -of_objects [get_pins mmrisc_jtag_tms_iobuf/O]]
    if {$name eq "mid"} {
        lanes_in pb_lanes [get_cells $VL] CLOCKREGION_X0Y1:CLOCKREGION_X1Y3
    } else {
        set corner {X0Y4 X1Y4 X0Y0 X1Y0}
        for {set g 0} {[llength [get_cells -quiet "$VL/g_l\[$g\].u_l"]] == 1} {incr g} {
            set r [lindex $corner [expr {$g % 4}]]
            lanes_in pb_lane$g [get_cells "$VL/g_l\[$g\].u_l"] CLOCKREGION_$r:CLOCKREGION_$r
        }
        if {$g == 0} { error "trial_vlane_floor: no lanes found" }
    }
    place_design -directive ExtraTimingOpt
    phys_opt_design -directive AggressiveExplore
    write_checkpoint -force floor/${name}_place.dcp
    report_utilization -file floor/${name}_utilization_place.rpt
    tv_report ${name}_place
    set s [wns]
    catch {close_project}
    return $s
}

# 1. the first run
open_checkpoint digilent_nexys_video_route.dcp
tv_report first_route
catch {report_design_analysis -congestion -file floor/first_congestion.rpt}
catch {close_project}

# 2. two placements
set best ""
foreach v {mid cor} {
    if {[catch {tv_place $v} s]} {
        puts "trial_vlane_floor: $v: $s"
        catch {close_project}
        continue
    }
    puts "trial_vlane_floor: $v placed, worst slack $s ns"
    if {$best eq "" || $s > $bs} { set best $v; set bs $s }
}
if {$best eq ""} { error "trial_vlane_floor: neither placement was made" }

# 3. the better one routed
if {$bs < $LIMIT} {
    puts "trial_vlane_floor: the better placement ($best) misses by $bs ns: not routed"
} else {
    open_checkpoint floor/${best}_place.dcp
    route_design -directive AggressiveExplore
    phys_opt_design -directive AggressiveExplore
    write_checkpoint -force floor/${best}_route.dcp
    tv_report ${best}_route
    report_route_status -file floor/${best}_route_status.rpt
    catch {report_design_analysis -congestion -file floor/${best}_congestion.rpt}
    report_timing_summary -max_paths 20 -file floor/${best}_timing.rpt
    puts "trial_vlane_floor: $best routed, worst slack [wns] ns"
}
quit
