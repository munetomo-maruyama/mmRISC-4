#!/bin/bash
# run.sh : M4_SCHED random test (Verilator). ./run.sh [seed [core]]   core: M4_CORE's KD 5, LLAT 3, SHADOW 3
cd "$(dirname "$0")"
G=""; O=obj_dir
[ "$2" = core ] && { G="-GKD=5 -GLLAT=3 -GSHADOW=3"; O=obj_dir_core; }
verilator --binary --timing -Wno-fatal -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC --top-module tb_M4_SCHED $G \
    -Mdir $O -o tb ${SCHED:-../../../RTL/CPU/M4/M4_SCHED/M4_SCHED.sv} tb_M4_SCHED.sv -j 8 > build.log 2>&1 || { cat build.log; exit 1; }
./$O/tb +verilator+seed+${1:-1}
