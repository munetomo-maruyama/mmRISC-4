#!/bin/bash
# run.sh : M4_L2 random test (Verilator, tb_M4_L2.cpp)
#   ./run.sh [seed [cycles]]    three sizes: 16 KB (8 ways), 8 KB (4 ways), 512 KB (the design)
#   M4_RTL=<dir> OBJ=<dir>      another copy of RTL/CPU/M4, where to build (the bug injection)
cd "$(dirname "$0")"
R=${M4_RTL:-$(cd ../../../RTL/CPU/M4 && pwd)}
O=${OBJ:-$PWD/obj_dir}
F=0
for c in "16384 8" "8192 4" "524288 8"; do
    set -- $c "${@:1}"; S=$1; W=$2; shift 2
    D=${O}_$S
    rm -rf $D; mkdir -p $D
    verilator --cc --exe --build -O2 -j 4 -Wno-fatal -Wno-WIDTH --x-assign unique --x-initial unique --Mdir $D \
        --top-module M4_L2 -GSIZE=$S -GWAYS=$W $R/M4_L2/M4_L2.sv $PWD/tb_M4_L2.cpp \
        -CFLAGS "-O2 -std=c++17 -DSIZE=$S -DWAYS=$W" > $D/build.log 2>&1
    [ -x $D/VM4_L2 ] || { cat $D/build.log; exit 1; }
    $D/VM4_L2 ${1:-1} ${2:-400000} || F=1
done
exit $F
