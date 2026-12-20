#!/bin/bash
# run.sh [seed] : M4_DECODE's random test (Verilator); GEN=-GBYP=0 for D1 without the write bypass
cd "$(dirname "$0")"
R=../../../RTL/CPU; M=${M4_RTL:-$R/M4}; O=${OBJ:+${OBJ}_d_}obj_dir      # (OBJ, M4_RTL: the bug injection)
verilator --binary --timing -Wno-fatal -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC --top-module tb_M4_DECODE ${GEN} \
    -Mdir $O -o tb $M/M4_PKG/M4_PKG.sv $R/CORE/CORE_DECOMP/CORE_DECOMP.sv $R/CORE/CORE_DEC/CORE_DEC.sv \
    $M/M4_DECODE/M4_DECODE.sv tb_M4_DECODE.sv -j 8 > $O.log 2>&1 || { tail -30 $O.log; exit 1; }
$O/tb +verilator+seed+${1:-1}
