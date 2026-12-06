#!/bin/bash
# run.sh : M4_LDP random test (Verilator). ./run.sh [LU [seed]]   LU 3 (default) or 4
cd "$(dirname "$0")"
LU=${1:-3}
verilator --binary --timing -Wno-fatal -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC --top-module tb_M4_LDP -GLU=$LU \
    -Mdir obj_dir_lu$LU -o tb ../../../RTL/CPU/M4/M4_LDP/M4_LDP.sv tb_M4_LDP.sv -j 8 > build.log 2>&1 || { cat build.log; exit 1; }
./obj_dir_lu$LU/tb +verilator+seed+${2:-1}
