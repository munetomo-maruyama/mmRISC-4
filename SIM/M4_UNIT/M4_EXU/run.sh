#!/bin/bash
# run.sh : M4_EXU random test (Verilator). ./run.sh [seed]
#   OBJ, M4_RTL: the bug injection; the registers start at random values (+verilator+rand+reset+2)
cd "$(dirname "$0")"
R=${M4_RTL:-../../../RTL/CPU/M4}; O=${OBJ:+${OBJ}_e_}obj_dir; L=${OBJ:+${OBJ}_e_}build.log
verilator --binary --timing -Wno-fatal -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC --x-initial unique --top-module tb_M4_EXU -Mdir $O \
    -o tb $R/M4_ALU/M4_ALU.sv $R/M4_EXU/M4_EXU.sv tb_M4_EXU.sv -j 8 > $L 2>&1 || { cat $L; exit 1; }
$(realpath $O)/tb +verilator+rand+reset+2 +verilator+seed+${1:-1}
