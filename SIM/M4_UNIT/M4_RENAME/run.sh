#!/bin/bash
# run.sh [seed] : M4_RENAME's random test (Verilator)
cd "$(dirname "$0")"
R=../../../RTL/CPU/M4
verilator --binary --timing -Wno-fatal -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC --top-module tb_M4_RENAME \
    -o tb $R/M4_RENAME/M4_RENAME.sv tb_M4_RENAME.sv -j 8 > build.log 2>&1 || { tail -30 build.log; exit 1; }
./obj_dir/tb +verilator+seed+${1:-1}
