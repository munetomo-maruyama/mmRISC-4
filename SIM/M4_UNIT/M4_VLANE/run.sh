#!/bin/bash
# run.sh [seed] : M4_VLANE's random test (Verilator). ASIC=1: the multiplier of the ASIC (M4_ASIC)
#   RTL=<file>: another copy of M4_VLANE.sv, OBJ=<dir>
cd "$(dirname "$0")"
R=${RTL:-../../../RTL/CPU/M4/M4_VLANE/M4_VLANE.sv}; O=${OBJ:-obj_dir${ASIC:+_asic}}
verilator --binary --timing -Wno-fatal -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC ${ASIC:+-DM4_ASIC} --top-module tb_M4_VLANE \
    --Mdir $O -o tb $R tb_M4_VLANE.sv -j 8 > $O.log 2>&1 || { tail -30 $O.log; exit 1; }
$O/tb +verilator+seed+${1:-1}
