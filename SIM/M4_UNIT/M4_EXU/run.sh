#!/bin/bash
# run.sh : M4_EXU random test (Verilator). ./run.sh [seed]
cd "$(dirname "$0")"
verilator --binary --timing -Wno-fatal -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC --top-module tb_M4_EXU \
    -o tb ../../../RTL/CPU/M4/M4_ALU/M4_ALU.sv ../../../RTL/CPU/M4/M4_EXU/M4_EXU.sv tb_M4_EXU.sv -j 8 > build.log 2>&1 || { cat build.log; exit 1; }
./obj_dir/tb +verilator+seed+${1:-1}
