#!/bin/bash
# run.sh : M4_MMIO with M4_CLINT and M4_PLIC, random test against a model (Verilator, tb_M4_MMIO.cpp)
#   ./run.sh [seed [accesses]]
#   M4_RTL=<dir> OBJ=<dir>   another copy of RTL/CPU/M4; where to build
cd "$(dirname "$0")"
R=${M4_RTL:-$(cd ../../../RTL/CPU/M4 && pwd)}
O=${OBJ:-$PWD/obj_dir}
rm -rf $O; mkdir -p $O
verilator --cc --exe --build -O2 -j 4 -Wno-fatal -Wno-WIDTH -GTICK=${TICK:-3} --x-assign unique --x-initial unique --Mdir $O \
    --top-module M4_MMIO $R/M4_CLINT/M4_CLINT.sv $R/M4_PLIC/M4_PLIC.sv $R/M4_MMIO/M4_MMIO.sv $PWD/tb_M4_MMIO.cpp \
    -CFLAGS "-O2 -std=c++17 -DTICK=${TICK:-3}" > $O/build.log 2>&1
[ -x $O/VM4_MMIO ] || { cat $O/build.log; exit 1; }
$O/VM4_MMIO ${1:-1} ${2:-300000}
