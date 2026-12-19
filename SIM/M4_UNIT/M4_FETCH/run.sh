#!/bin/bash
# run.sh [seed] : M4_FETCH's random test (Verilator)
cd "$(dirname "$0")"
R=../../../RTL/CPU/M4
verilator --binary --timing -Wno-fatal -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC --top-module tb_M4_FETCH \
    -o tb $R/M4_PKG/M4_PKG.sv $R/M4_FETCH/M4_FETCH.sv tb_M4_FETCH.sv -j 8 > build.log 2>&1 || { tail -30 build.log; exit 1; }
./obj_dir/tb +verilator+seed+${1:-1}
