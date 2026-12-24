#!/bin/bash
# run.sh : M4_LDP random test (Verilator). ./run.sh [LU [seed]]   LU 3 (default) or 4
cd "$(dirname "$0")"
LU=${1:-3}; O=${OBJ:+${OBJ}_l_}obj_dir_lu$LU      # (OBJ, M4_RTL: the bug injection)
verilator --binary --timing -Wno-fatal -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC --top-module tb_M4_LDP -GLU=$LU \
    -Mdir $O -o tb ${M4_RTL:-../../../RTL/CPU/M4}/M4_PKG/M4_PKG.sv ${M4_RTL:-../../../RTL/CPU/M4}/M4_LDP/M4_LDP.sv tb_M4_LDP.sv -j 8 > $O.log 2>&1 || { cat $O.log; exit 1; }
$(realpath $O)/tb +verilator+seed+${2:-1}
