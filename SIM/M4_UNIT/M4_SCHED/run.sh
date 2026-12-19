#!/bin/bash
# run.sh : M4_SCHED random test (Verilator). ./run.sh [seed [core]]   core: M4_CORE's KD 5, LLAT 3, SHADOW 3
cd "$(dirname "$0")"
G=""; O=${OBJ:+${OBJ}_s_}obj_dir      # (OBJ, M4_RTL: the bug injection)
[ "$2" = core ] && { G="-GKD=5 -GLLAT=3 -GSHADOW=3"; O=${O}_core; }
verilator --binary --timing -Wno-fatal -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC --top-module tb_M4_SCHED $G \
    -Mdir $O -o tb ${SCHED:-${M4_RTL:-../../../RTL/CPU/M4}/M4_SCHED/M4_SCHED.sv} tb_M4_SCHED.sv -j 8 > $O.log 2>&1 || { cat $O.log; exit 1; }
$(realpath $O)/tb +verilator+seed+${1:-1}
