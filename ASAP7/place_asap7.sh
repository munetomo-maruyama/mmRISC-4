#!/bin/bash
#---------------------------------------------------------------------------
# place_asap7.sh : run_asap7.sh's netlist placed, sized and buffered (OpenROAD), then timed
#   ./place_asap7.sh [top [period_ps [tag]]]     after ./run_asap7.sh with the same arguments
#
#   floorplan (UTIL %, default 50), the pins on the edges, the SRAMs (sramlef.py) by the macro
#   placer (or where FLOOR=<file.tcl> says, floor/); ABC's and buftree.py's buffers taken out; global placement, timing driven;
#   repair_design (slew, load, fan-out), repair_timing (sizes, buffers, pin swaps), the
#   detailed placement, repair_timing again. The wires' R and C from the placement
#   (ASAP7's setRC.tcl values, estimate_parasitics -placement).
# Not here: a clock tree (the clock is ideal), power stripes, routing. TT corner, 0.7 V, RVT.
# Output: output/<top>_P<period>[_<tag>]/place/ : summary.txt, paths.rpt, reg2reg.rpt, stages.txt
#---------------------------------------------------------------------------
set -e
cd "$(dirname "$0")"
TOP=${1:-M4_CORE}; PER=${2:-770}; TAG=${3:+_$3}
OR=${OPENROAD:-$HOME/tools/openroad/build/src/openroad}
PF=${ASAP7_PLATFORM:-$HOME/OpenROAD/OpenROAD-flow-scripts/flow/platforms/asap7}
L=${ASAP7_LIB:-$HOME/tools/asap7/lib}
I=output/${TOP}_P${PER}${TAG}; O=$I/place${PTAG:+_$PTAG}; mkdir -p $O
python3 sramlef.py $I/sram.lib $O/sram.lef
cat > $O/place.tcl <<TCL
set t0 [clock seconds]
proc stage {n} {
  global t0 f
  puts \$f [format "%-10s %5d s  worst slack %8.1f ps  tns %9.1f ns  cells %d  area %.0f um2" \$n [expr [clock seconds] - \$t0] \
    [sta::time_sta_ui [sta::worst_slack_cmd max]] [expr [sta::time_sta_ui [sta::total_negative_slack_cmd max]] / 1000] \
    [llength [[ord::get_db_block] getInsts]] [expr [rsz::design_area] * 1e12]]
  flush \$f
}
set f [open $O/stages.txt w]
read_lef $PF/lef/asap7_tech_1x_201209.lef
read_lef $PF/lef/asap7sc7p5t_28_R_1x_220121a.lef
read_lef $O/sram.lef
foreach l [glob $L/*.lib] { read_liberty \$l }
read_liberty $I/sram.lib
read_verilog $I/netlist.v
link_design $TOP
if {[llength [get_ports -quiet clk]]} {
  create_clock -name clk -period $PER [get_ports clk]
  set ins [lsearch -all -inline -not -exact [all_inputs] [get_ports clk]]
} else {
  create_clock -name clk -period $PER
  set ins [all_inputs]
}
set_input_delay  [expr $PER * 0.2] -clock clk \$ins
set_output_delay [expr $PER * 0.2] -clock clk [all_outputs]
set_load 1.0 [all_outputs]
catch { set_false_path -from [get_ports rst_n] }
set_max_fanout 16 [current_design]
set_dont_use {*x1p*_ASAP7* *xp*_ASAP7* SDF* ICG*}
if {[string length "$FLOOR"]} {
  source $FLOOR
  initialize_floorplan -die_area \$fl_die -core_area [list 1 1 [expr [lindex \$fl_die 2] - 1] [expr [lindex \$fl_die 3] - 1]] -site asap7sc7p5t
  foreach e \$fl_pins { lappend fl_ex -exclude \$e:* }
} else {
  initialize_floorplan -utilization ${UTIL:-50} -aspect_ratio 1 -core_space 1 -site asap7sc7p5t
  set fl_ex {}
}
source $PF/openRoad/make_tracks.tcl
source $PF/setRC.tcl
stage netlist
remove_buffers
set nmac 0
foreach i [[ord::get_db_block] getInsts] { if {[\$i isBlock]} { incr nmac } }
if {\$nmac > 0} {
  if {[string length "$FLOOR"]} {
    foreach m \$fl_mac { place_macro -macro_name [lindex \$m 0] -location [lrange \$m 1 2] -orientation R0 }
  } else { rtl_macro_placer -halo_width 1 -halo_height 1 -target_util 0.6 -report_directory $O/mpl }
  cut_rows -halo_width_x 0.5 -halo_width_y 0.5      ;# (no rows under the SRAMs)
}
place_pins -hor_layers M4 -ver_layers M5 {*}\$fl_ex
global_placement -skip_io -density ${DENS:-0.6}
place_pins -hor_layers M4 -ver_layers M5 {*}\$fl_ex
global_placement -density ${DENS:-0.6} -timing_driven
estimate_parasitics -placement
stage placed
buffer_ports
repair_design
estimate_parasitics -placement
stage repaired
repair_timing -setup -repair_tns ${RTNS:-0}
stage sized
set_placement_padding -global -left 0 -right 0
detailed_placement -max_displacement {1000 200}
optimize_mirroring
estimate_parasitics -placement
stage legal
repair_timing -setup -repair_tns ${RTNS:-0}
detailed_placement -max_displacement {1000 200}
estimate_parasitics -placement
stage final
close \$f
report_checks -path_delay max -group_path_count 50 -endpoint_path_count 1 -fields {fanout cap slew} -digits 1 > $O/paths.rpt
catch { report_checks -path_delay max -from [all_registers -clock_pins] -to [all_registers -data_pins] -group_path_count 50 -endpoint_path_count 1 -fields {fanout cap} -digits 1 > $O/reg2reg.rpt }
report_checks -path_delay max -group_path_count 20000 -endpoint_path_count 1 -format end -digits 1 > $O/ends.rpt
report_cell_usage
write_verilog $O/netlist.v
write_db $O/placed.odb
exit
TCL
t1=$(date +%s)
$OR -no_init -no_splash -threads ${THREADS:-4} -exit $O/place.tcl > $O/place.log 2>&1 || { tail -5 $O/place.log; exit 1; }
t2=$(date +%s)
cp $I/sram.txt $O/sram.txt; : > $O/stat.txt
python3 summary.py $O $TOP $PER 0 $((t2-t1)) > $O/summary.txt
cat $O/stages.txt; grep "^all\|^reg2reg" $O/summary.txt
