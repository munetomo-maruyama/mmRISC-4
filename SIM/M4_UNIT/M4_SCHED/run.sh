#!/bin/bash
# run.sh : M4_SCHED random test (Verilator). ./run.sh [seed]
cd "$(dirname "$0")"
verilator --binary --timing -Wno-fatal -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC --top-module tb_M4_SCHED \
    -o tb ../../../RTL/CPU/M4/M4_SCHED/M4_SCHED.sv tb_M4_SCHED.sv -j 8 > build.log 2>&1 || { cat build.log; exit 1; }
./obj_dir/tb +verilator+seed+${1:-0}
