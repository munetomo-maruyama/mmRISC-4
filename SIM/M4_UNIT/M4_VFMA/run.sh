#!/bin/bash
# run.sh : the vector FMA's trial (RTL/TRIAL/M4_VFMA.sv, one FP32 or two FP16 a slot) against Berkeley SoftFloat
#   ./run.sh [operations]      the FPGA's multiplier and M4_ASIC's, 4 seeds each
#   RTL=<file> OBJ=<dir> SEEDS="1"     another copy of it (mutate.py)
cd "$(dirname "$0")"; M=../../../RTL/CPU/M4
V=${RTL:-../../../RTL/TRIAL/M4_VFMA.sv}; O=${OBJ:-obj_dir}; P=$PWD
SF=${SOFTFLOAT:-$HOME/RISCV/berkeley-softfloat-3}; SB=$SF/build/${SF_BUILD:-Linux-aarch64-RISCV-GCC}
one() {
  local D=${O}_$1 p= r=0; rm -rf $D; mkdir -p $D
  verilator --cc --exe --build --assert -O3 -j 3 $2 -Wno-fatal -Wno-WIDTH --x-assign unique --x-initial unique --Mdir $D --top-module slot \
    $M/M4_PKG/M4_PKG.sv $M/M4_LZC/M4_LZC.sv $M/M4_INC/M4_INC.sv $V slot.sv $P/tb_M4_VFMA.cpp -CFLAGS "-O2 -std=c++17 -I$SF/source/include -I$SB" -LDFLAGS $SB/softfloat.a > $D/build.log 2>&1
  [ -x $D/Vslot ] || { grep -m 9 -i error $D/build.log; return 2; }
  for s in ${SEEDS:-1 2 3 4}; do $D/Vslot $s $3 > $D/o$s & p="$p $!"; done
  for q in $p; do wait $q || r=1; done
  sed "s/^/$1: /" $D/o? | head -12; return $r
}
P2=; rc=0
for f in ${FORM:-fpga asic}; do one $f "$([ $f = asic ] && echo -DM4_ASIC)" ${1:-1000000} & P2="$P2 $!"; done
for q in $P2; do wait $q || rc=$?; done
[ $rc = 0 ] && echo PASS || echo FAIL; exit $rc
