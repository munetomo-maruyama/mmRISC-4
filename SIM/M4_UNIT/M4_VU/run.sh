#!/bin/bash
# run.sh [seed] : random test of M4_VU: M4_VSEQ and its lanes (Verilator)
#   NL=<lanes> (default 2), SEQ=<file>: another copy of M4_VSEQ.sv, OBJ=<dir>
cd "$(dirname "$0")"
R=../../../RTL/CPU/M4; N=${NL:-2}; O=${OBJ:-obj_dir_nl$N}
verilator --binary --timing -O3 -Wno-fatal -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -GNL=$N --top-module tb_M4_VU --Mdir $O -o tb \
    $R/M4_VLANE/M4_VLANE.sv ${SEQ:-$R/M4_VSEQ/M4_VSEQ.sv} $R/M4_VU/M4_VU.sv tb_M4_VU.sv -j 8 > $O.log 2>&1 || { grep -A6 Error $O.log | head -40; exit 1; }
$O/tb +verilator+seed+${1:-1}
