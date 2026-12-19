#!/bin/bash
# run.sh [seed] : M4_ROB's random test (Verilator)
cd "$(dirname "$0")"
R=${M4_RTL:-../../../RTL/CPU/M4}; O=${OBJ:+${OBJ}_r_}obj_dir      # (OBJ, M4_RTL: the bug injection)
verilator --binary --timing -Wno-fatal -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC --top-module tb_M4_ROB ${GEN} \
    -Mdir $O -o tb $R/M4_ROB/M4_ROB.sv tb_M4_ROB.sv -j 8 > $O.log 2>&1 || { tail -30 $O.log; exit 1; }
$(realpath $O)/tb +verilator+seed+${1:-1}
