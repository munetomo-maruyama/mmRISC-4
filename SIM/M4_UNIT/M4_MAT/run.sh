#!/bin/bash
# run.sh : the matrix unit's trial (RTL/TRIAL/M4_MAT.sv): with DSP48E1s (yosys's model of them) and M4_ASIC's form
#   ./run.sh                   RTL=<file> OBJ=<dir>: another copy of it (mutate.py)
cd "$(dirname "$0")"; V=${RTL:-../../../RTL/TRIAL/M4_MAT.sv}; O=${OBJ:-obj_dir}; P=$PWD
Y=${CELLS:-$HOME/tools/openxc7/src/yosys/techlibs/xilinx/cells_sim.v}
one() {
  local D=${O}_$1 x= p= r=0; rm -rf $D; mkdir -p $D
  if [ $1 = fpga ]; then x=$D/dsp48e1.v; (echo '`timescale 1ns/1ps'; awk '/^module DSP48E1 /{p=1} p{print} p&&/^endmodule/{exit}' $Y) > $x; fi
  verilator --cc --exe --build -O3 -j 3 $2 -Wno-fatal -Wno-WIDTH --Mdir $D --top-module M4_MAT $V $x $P/tb_M4_MAT.cpp -CFLAGS "-O2 -std=c++17" > $D/build.log 2>&1
  [ -x $D/VM4_MAT ] || { grep -m 9 -i error $D/build.log; return 2; }
  for s in 1 2; do $D/VM4_MAT $s $3 > $D/o$s & p="$p $!"; done
  for q in $p; do wait $q || r=1; done
  sed "s/^/$1: /" $D/o? | head -12; return $r
}
rc=0; P2=
for f in ${FORM:-fpga asic}; do one $f "$([ $f = asic ] && echo -DM4_ASIC)" $([ $f = asic ] && echo 600 || echo 100) & P2="$P2 $!"; done
for q in $P2; do wait $q || rc=$?; done
[ $rc = 0 ] && echo PASS || echo FAIL; exit $rc
