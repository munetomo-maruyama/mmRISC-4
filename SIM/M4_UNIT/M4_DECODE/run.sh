#!/bin/bash
# run.sh [seed] : M4_DECODE's random test (Verilator); GEN=-GBYP=0 for D1 without the write bypass
cd "$(dirname "$0")"
R=../../../RTL/CPU
verilator --binary --timing -Wno-fatal -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC --top-module tb_M4_DECODE ${GEN} \
    -o tb $R/M4/M4_PKG/M4_PKG.sv $R/CORE/CORE_DECOMP/CORE_DECOMP.sv $R/CORE/CORE_DEC/CORE_DEC.sv \
    $R/M4/M4_DECODE/M4_DECODE.sv tb_M4_DECODE.sv -j 8 > build.log 2>&1 || { tail -30 build.log; exit 1; }
./obj_dir/tb +verilator+seed+${1:-1}
