#---------------------------------------------------------------------------
# place_soc.tcl : other placements of a synthesized SoC (Plan/P2.md 8.8)
#
# With the slices 95 % full the result hangs on the placement: soc7's netlist
# missed by 2.5 ns after place_design where soc6's, 1.2 % smaller, met by 0.18,
# on a path neither had changed. Run in LitexSystem/build/gateware after the
# synthesis of build_nexys_video.bat (digilent_nexys_video_synth.dcp); nothing
# is synthesized again.
#   1. places the netlist with one directive after the other
#   2. a placement that meets ROUTE_AT is routed at once; the first one that
#      meets after routing gets the bitstream, and the script ends
#   3. if none meets ROUTE_AT, the best is routed, unless it misses by more
#      than LIMIT
# (TRY leaves out Explore, build_soc.sh's default since soc7, which met with it)
# Results: place/<directive>*; of the one that met also the usual file names
#---------------------------------------------------------------------------
set N        digilent_nexys_video
set ROUTE_AT 0.0
set LIMIT    -0.25
set TRY      {ExtraTimingOpt ExtraNetDelay_high ExtraPostPlacementOpt AltSpreadLogic_medium ExtraNetDelay_low}
file mkdir place

proc wns {} { return [get_property SLACK [get_timing_paths -setup -max_paths 1 -nworst 1]] }
proc whs {} { return [get_property SLACK [get_timing_paths -hold  -max_paths 1 -nworst 1]] }

proc say {t} {
    set t "[clock format [clock seconds] -format %H:%M] $t"
    puts "place_soc: $t"
    set f [open place/summary.txt a]
    puts $f $t
    close $f
}

proc ps_place {d} {
    open_checkpoint place/opt.dcp
    place_design -directive $d
    set a [wns]
    phys_opt_design -directive AggressiveExplore
    write_checkpoint -force place/$d.dcp
    report_utilization -file place/${d}_utilization_place.rpt
    report_utilization -hierarchical -file place/${d}_utilization_hierarchical_place.rpt
    report_timing -setup -max_paths 30 -path_type summary -file place/${d}_timing_place.rpt
    set s [wns]
    say "$d placed: $a ns after place_design, $s after phys_opt_design"
    catch {close_project}
    return $s
}

# 1 if it meets after routing
proc ps_route {d} {
    global N
    open_checkpoint place/$d.dcp
    route_design -directive AggressiveExplore
    phys_opt_design -directive AggressiveExplore
    write_checkpoint -force place/${d}_route.dcp
    report_timing_summary -datasheet -max_paths 10 -file place/${d}_timing.rpt
    report_route_status -file place/${d}_route_status.rpt
    set s [wns]
    set h [whs]
    say "$d routed: setup $s ns, hold $h ns"
    set ok [expr {$s >= 0 && $h >= 0}]
    if {$ok} {
        report_drc -file ${N}_drc.rpt
        report_power -file ${N}_power.rpt
        set_property BITSTREAM.CONFIG.SPI_BUSWIDTH 4 [current_design]
        write_bitstream -force $N.bit
        write_cfgmem -force -format bin -interface spix4 -size 16 -loadbit "up 0x0 $N.bit" -file $N.bin
        file copy -force place/${d}_timing.rpt                         ${N}_timing.rpt
        file copy -force place/${d}_route_status.rpt                   ${N}_route_status.rpt
        file copy -force place/${d}_utilization_place.rpt              ${N}_utilization_place.rpt
        file copy -force place/${d}_utilization_hierarchical_place.rpt ${N}_utilization_hierarchical_place.rpt
        say "$d: bitstream written, $N.bit"
    }
    catch {close_project}
    return $ok
}

open_checkpoint ${N}_synth.dcp
opt_design -directive default
set_property CLOCK_DEDICATED_ROUTE FALSE [get_nets -of_objects [get_pins mmrisc_jtag_tck_ibuf/O]]
set_property CLOCK_DEDICATED_ROUTE FALSE [get_nets -of_objects [get_pins mmrisc_jtag_tms_iobuf/O]]
write_checkpoint -force place/opt.dcp
catch {close_project}

set best ""
set routed 0
set met 0
foreach d $TRY {
    if {[catch {ps_place $d} s]} { say "$d: $s"; catch {close_project}; continue }
    if {$best eq "" || $s > $bs} { set best $d; set bs $s }
    if {$s < $ROUTE_AT} continue
    set routed 1
    if {[catch {ps_route $d} ok]} { say "$d: $ok"; catch {close_project}; continue }
    if {$ok} { set met 1; break }
}
if {!$met && !$routed && $best ne ""} {
    if {$bs < $LIMIT} {
        say "the best placement ($best) misses by $bs ns: not routed"
    } elseif {[catch {ps_route $best} met]} {
        say "$best: $met"
        catch {close_project}
        set met 0
    }
}
if {!$met} { say "no placement met the timing: no bitstream"; exit 1 }
exit 0
