#---------------------------------------------------------------------------
# synth_m4.tcl : one P0 block of mmRISC-4 alone in Vivado, out of context
#                (xc7a200tsbg484-1, the Nexys Video's part)
#
#   cd FPGA/VIVADO/M4_OOC
#   vivado -mode batch -source synth_m4.tcl -tclargs [top [period [impl [generics...]]]]
#
#     top       OOC_SCHED / XC7_SCHED / XC7_LDP / XC7_EXU / XC7_RENAME / XC7_FETCH / XC7_VLANE / XC7_DECODE (XC7_*: the same netlists as ../../OPENXC7)   (default OOC_SCHED)
#     period    clock period in ns              (default 8.0: 125 MHz)
#     impl      1 = also place and route        (default 1)
#               2 = and with the Explore directives (place ExtraTimingOpt,
#                   phys_opt AggressiveExplore, route AggressiveExplore)
#     generics  NAME=value ... e.g. EA=12 EM=16
#
# Outputs in ./output/<top>_T<period>[_<generics>]/ :
#   utilization_synth.rpt, utilization.rpt, utilization_hier.rpt (by block), timing_summary.rpt,
#   timing_reg2reg.rpt (the 50 worst register-to-register paths),
#   levels.rpt (logic levels of the 1000 worst paths), summary.txt,
#   deep.rpt (the endpoints with more than 8 levels among the 20000 worst, whether they meet
#   the clock or not: counts by register, then the paths)
#
# The rule of Doc/TARGET_SPEC_J.md 2.1: at most 6 LUT levels (8 at worst)
# a stage. summary.txt gives WNS, LUT / FF / LUTRAM / BRAM / DSP and the
# levels and the logic / route split of the worst path.
#---------------------------------------------------------------------------

set part   xc7a200tsbg484-1
set m4     ../../../RTL/CPU/M4

set top    [expr {[llength $argv] > 0 ? [lindex $argv 0] : "OOC_SCHED"}]
set period [expr {[llength $argv] > 1 ? [lindex $argv 1] : 8.0}]
set impl   [expr {[llength $argv] > 2 ? [lindex $argv 2] : 1}]
set gens   {}
# cmd.exe splits NAME=value at "=": put such pairs back together
set rest [lrange $argv 3 end]
for {set k 0} {$k < [llength $rest]} {incr k} {
    set g [lindex $rest $k]
    if {[string first "=" $g] < 0 && $k + 1 < [llength $rest]} { incr k; set g "$g=[lindex $rest $k]" }
    lappend gens $g
}

set tag "${top}_T[format %g $period]"
if {$impl == 2} { append tag "_X" }
foreach g $gens { append tag "_[string map {= {}} $g]" }
set outdir ./output/$tag
file mkdir $outdir
puts "INFO: $top $gens, clock period $period ns, place and route: $impl"

set_part $part
# the package first; mmRISC-2's decoder (RTL/CPU/CORE) for M4_DECODE
read_verilog -sv [concat $m4/M4_PKG/M4_PKG.sv [lsearch -all -inline -not [glob $m4/*/*.sv] *M4_PKG.sv] [glob ../../../RTL/CPU/CORE/*/*.sv] [glob ../../OOC_RTL/*.sv] [glob ../../../RTL/TRIAL/*.sv]]

set gargs {}
foreach g $gens { lappend gargs -generic $g }
synth_design -top $top -part $part -mode out_of_context -flatten_hierarchy rebuilt {*}$gargs

create_clock -name clk -period $period [get_ports clk]
set_false_path -from [get_ports rst_n]
# the harness registers every port: keep the ports out of the paths that count
set_input_delay  -clock clk 0.0 [get_ports -filter {DIRECTION == IN && NAME != clk}]
set_output_delay -clock clk 0.0 [get_ports -filter {DIRECTION == OUT}]

report_utilization -file $outdir/utilization_synth.rpt
if {$impl} {
    opt_design
    if {$impl == 2} {
        place_design -directive ExtraTimingOpt
        phys_opt_design -directive AggressiveExplore
        route_design -directive AggressiveExplore
        phys_opt_design -directive AggressiveExplore
    } else {
        place_design
        phys_opt_design
        route_design
    }
    report_utilization -file $outdir/utilization.rpt
}
# the LUTs by block (run 11 on)
report_utilization -hierarchical -hierarchical_depth 3 -file $outdir/utilization_hier.rpt
report_timing_summary -max_paths 20 -file $outdir/timing_summary.rpt
set r2r [get_timing_paths -from [all_registers] -to [all_registers] -max_paths 1000 -nworst 1 -setup]
report_timing -of_objects [lrange $r2r 0 49] -file $outdir/timing_reg2reg.rpt
report_design_analysis -logic_level_distribution -of_timing_paths $r2r -file $outdir/levels.rpt

# the paths over the budget of 8 levels, by slack met or not (Plan/P1.md 8.18: the FPGA has to
# keep 100 MHz only; this list is what the stages' review reads)
set f [open $outdir/deep.rpt w]
array set cnt {}; array set maxl {}; set rows {}
foreach p [get_timing_paths -from [all_registers] -to [all_registers] -max_paths 20000 -nworst 1 -setup] {
    set l [get_property LOGIC_LEVELS $p]
    if {$l <= 8} { continue }
    set e [get_property ENDPOINT_PIN $p]
    # the register's name without its indices
    regsub -all {\[[0-9]+\]} $e {[]} k
    if {![info exists cnt($k)]} { set cnt($k) 0; set maxl($k) 0 }
    incr cnt($k); if {$l > $maxl($k)} { set maxl($k) $l }
    lappend rows [list $l [get_property SLACK $p] [get_property STARTPOINT_PIN $p] $e]
}
puts $f "[llength $rows] endpoints over 8 levels among the 20000 worst: the most levels, endpoints, register"
set g {}
foreach k [array names cnt] { lappend g [list $maxl($k) $cnt($k) $k] }
foreach x [lsort -integer -decreasing -index 0 $g] { puts $f [format "%4d %6d  %s" {*}$x] }
puts $f "\nthe 500 deepest: levels slack start -> end"
foreach x [lrange [lsort -integer -decreasing -index 0 $rows] 0 499] { puts $f [format "%4d %8.3f  %s -> %s" {*}$x] }
close $f

# summary
set f [open $outdir/summary.txt w]
puts $f "top $top  generics {$gens}  period $period ns  impl $impl  part $part"
set p0 [lindex $r2r 0]
if {$p0 ne ""} {
    set slack [get_property SLACK $p0]
    set lvl   [get_property LOGIC_LEVELS $p0]
    set dly   [get_property DATAPATH_DELAY $p0]
    set ldly  [get_property DATAPATH_LOGIC_DELAY $p0]
    set ndly  [get_property DATAPATH_NET_DELAY $p0]
    puts $f [format "worst reg2reg: slack %.3f ns  data path %.3f ns (logic %.3f, route %.3f)  levels %d" $slack $dly $ldly $ndly $lvl]
    puts $f "  from [get_property STARTPOINT_PIN $p0]"
    puts $f "  to   [get_property ENDPOINT_PIN $p0]"
    puts $f "fmax (reg2reg) [format %.1f [expr {1000.0 / ($period - $slack)}]] MHz"
}
# the 20 worst endpoints with their levels
puts $f "20 worst paths: slack levels endpoint"
foreach p [lrange $r2r 0 19] {
    puts $f [format "  %7.3f %3d  %s" [get_property SLACK $p] [get_property LOGIC_LEVELS $p] [get_property ENDPOINT_PIN $p]]
}
set u [report_utilization -return_string]
foreach key {"Slice LUTs" "LUT as Logic" "LUT as Memory" "Slice Registers" "Block RAM Tile" "DSPs"} {
    foreach line [split $u "\n"] {
        if {[string match "*| $key *" $line]} { puts $f [string trim $line]; break }
    }
}
close $f
puts "INFO: summary in $outdir/summary.txt"
