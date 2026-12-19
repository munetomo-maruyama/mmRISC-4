#!/bin/bash
# run.sh : M4_DMISS random test (Verilator, tb_M4_DMISS.cpp)
#   ./run.sh [seed [cycles]]
#   M4_RTL=<dir> OBJ=<dir>      another copy of RTL/CPU/M4, where to build (the bug injection)
cd "$(dirname "$0")"
R=${M4_RTL:-$(cd ../../../RTL/CPU/M4 && pwd)}
D=${OBJ:-$PWD/obj_dir}_dmiss
rm -rf $D; mkdir -p $D
verilator --cc --exe --build --assert -O2 -j 4 -Wno-fatal -Wno-WIDTH --x-assign unique --x-initial unique --Mdir $D \
    --top-module M4_DMISS $R/M4_PKG/M4_PKG.sv $R/M4_DMISS/M4_DMISS.sv $PWD/tb_M4_DMISS.cpp -CFLAGS "-O2 -std=c++17" > $D/build.log 2>&1
[ -x $D/VM4_DMISS ] || { cat $D/build.log; exit 1; }
$D/VM4_DMISS ${1:-1} ${2:-1000000}
