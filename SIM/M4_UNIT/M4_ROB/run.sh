#!/bin/bash
# run.sh [seed] : M4_ROB's random test (Verilator)
cd "$(dirname "$0")"
R=../../../RTL/CPU/M4
verilator --binary --timing -Wno-fatal -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC --top-module tb_M4_ROB ${GEN} \
    -o tb $R/M4_ROB/M4_ROB.sv tb_M4_ROB.sv -j 8 > build.log 2>&1 || { tail -30 build.log; exit 1; }
./obj_dir/tb +verilator+seed+${1:-1}
