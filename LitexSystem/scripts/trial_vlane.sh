#!/bin/bash
#---------------------------------------------------------------------------
# trial_vlane.sh : the SoC with N lanes of the vector unit as ballast, to place
#                  and route (P1-5, Plan/P1.md 8.39; FPGA/OOC_RTL/XC7_VLOAD.sv)
#
#   ./LitexSystem/scripts/trial_vlane.sh [N]       (default 6), after build_soc.sh
#
# Makes LitexSystem/build/trial_vlane<N>/ from build/gateware: the same Vivado
# script and constraints, with a copy of M4_CORE.sv that has the lanes. build/gateware
# and RTL/ are not changed. On the Windows VM: build_nexys_video.bat there, then
# trial_vlane_floor.bat (the same netlist with the lanes kept in regions).
#---------------------------------------------------------------------------
set -e
N=${1:-6}
[[ $N =~ ^[1-9][0-9]?$ ]] || { echo "usage: $0 [lanes, 1 to 99]"; exit 1; }
REPO=$(cd "$(dirname "$0")/../.." && pwd)
G=$REPO/LitexSystem/build/gateware
D=$REPO/LitexSystem/build/trial_vlane$N
[ -e "$D" ] && { echo "$D is there already: move it away first"; exit 1; }
mkdir "$D"
cp "$G"/digilent_nexys_video.{v,xdc,tcl} "$G"/digilent_nexys_video_*.init "$G"/build_nexys_video.bat "$REPO"/LitexSystem/scripts/trial_vlane_floor.{tcl,bat} "$D/"
python3 - "$REPO" "$D" "$N" <<'PY'
import sys
repo, d, n = sys.argv[1:]
s = open(repo + '/RTL/CPU/M4/M4_CORE/M4_CORE.sv').read()
end = 'endmodule : M4_CORE'
assert s.count(end) == 1
s = s.replace(end, '    XC7_VLOAD #(.N(%s)) u_vload (.clk(clk), .rst_n(rst_n), .v(o_wv), .d(o_data), .c({o_va[31:0], o_va[63:32]} ^ o_data));\n\n%s' % (n, end))
open(d + '/M4_CORE.sv', 'w').write(s)
t = open(d + '/digilent_nexys_video.tcl').read()
core = '../../../RTL/CPU/M4/M4_CORE/M4_CORE.sv'
assert t.count(core) == 2
t = t.replace(core, 'M4_CORE.sv')
first = 'read_verilog -v {M4_CORE.sv}'
assert t.count(first) == 1
add = ''.join('read_verilog -v {%s}\nset_property file_type SystemVerilog [get_files {%s}]\n' % (f, f)
              for f in ('../../../RTL/CPU/M4/M4_VLANE/M4_VLANE.sv', '../../../FPGA/OOC_RTL/XC7_VLOAD.sv'))
t = t.replace(first, add + first)
# a lane has 8 DSPs, the CPU alone 35: stops after the synthesis if the lanes were optimized away
opt = 'opt_design -directive'
assert t.count('\n' + opt) == 1
t = t.replace('\n' + opt, """
set dsps [llength [get_cells -hierarchical -filter {REF_NAME == DSP48E1}]]
puts "trial_vlane: $dsps DSPs after the synthesis"
if {$dsps < %d} { error "trial_vlane: the lanes are not in the netlist" }
""" % (35 + 8 * int(n)) + opt)
open(d + '/digilent_nexys_video.tcl', 'w').write(t)
PY
echo "$D: $N lanes. Next (Windows VM): build_nexys_video.bat there"
