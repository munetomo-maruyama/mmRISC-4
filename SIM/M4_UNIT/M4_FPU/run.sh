#!/bin/bash
# run.sh : M4_FPU against Berkeley SoftFloat (its RISCV specialization, SOFTFLOAT/build/SF_BUILD/softfloat.a)
#   ./run.sh [seed [operations]]     the FPGA's multiplier, then M4_ASIC's, side by side (4 seeds each)
#   FORM=fpga or FORM=asic           one of the two alone
#   M4_RTL=<dir> OBJ=<dir>           another copy of RTL/CPU/M4, where to build (the bug injection)
cd "$(dirname "$0")"
R=${M4_RTL:-$(cd ../../../RTL/CPU/M4 && pwd)}
D=${OBJ:-$PWD/obj_dir}_fpu
SF=${SOFTFLOAT:-$HOME/RISCV/berkeley-softfloat-3}; SB=$SF/build/${SF_BUILD:-Linux-aarch64-RISCV-GCC}
[ -f $SB/softfloat.a ] || { echo "SoftFloat not built: $SB/softfloat.a"; exit 1; }
one() {   # one <name> <verilator option> <seed> <operations>
  rm -rf ${D}_$1; mkdir -p ${D}_$1
  verilator --cc --exe --build --assert -O3 -j 4 $2 -Wno-fatal -Wno-WIDTH --x-assign unique --x-initial unique --Mdir ${D}_$1 \
    --top-module M4_FPU $R/M4_PKG/M4_PKG.sv $R/M4_LZC/M4_LZC.sv $R/M4_INC/M4_INC.sv $R/M4_FMUL/M4_FMUL.sv $R/M4_FMA/M4_FMA.sv $R/M4_FMSC/M4_FMSC.sv $R/M4_FDS/M4_FDS.sv \
    $R/M4_FPU/M4_FPU.sv $PWD/tb_M4_FPU.cpp -CFLAGS "-O2 -std=c++17 -I$SF/source/include -I$SB" -LDFLAGS "$SB/softfloat.a" > ${D}_$1/build.log 2>&1
  [ -x ${D}_$1/VM4_FPU ] || { grep -m 20 -i error ${D}_$1/build.log; return 1; }
  local p= r=0
  for k in 0 1 2 3; do ${D}_$1/VM4_FPU $(($3 * 10 + k)) $4 > ${D}_$1/out$k.txt & p="$p $!"; done
  for q in $p; do wait $q || r=1; done
  sed "s/^/$1: /" ${D}_$1/out?.txt | grep -v -m 40 '^$'
  return $r
}
rc=0; P=
for f in ${FORM:-fpga asic}; do
  o=; [ $f = asic ] && o=-DM4_ASIC
  one $f "$o" ${1:-1} ${2:-3000000} & P="$P $!"
done
for q in $P; do wait $q || rc=1; done
[ $rc = 0 ] && echo PASS || echo FAIL
exit $rc
