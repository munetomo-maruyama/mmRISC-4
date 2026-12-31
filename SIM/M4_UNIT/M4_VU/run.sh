#!/bin/bash
# run.sh [seed] : random test of M4_VU: M4_VSEQ and its lanes (Verilator)
#   NL=<lanes> (default 2), SEQ=<file>, PERM=<file>: another copy of M4_VSEQ.sv, M4_VPERM.sv, OBJ=<dir>
#   QB=1: built quickly, without the C++ compiler's optimization (the bug injection: 1 minute, not 3)
cd "$(dirname "$0")"
R=../../../RTL/CPU/M4; N=${NL:-2}; O=${OBJ:-obj_dir_nl$N}
verilator --binary --timing -O3 -Wno-fatal -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -GNL=$N ${QB:+-MAKEFLAGS "OPT_FAST=-O0 OPT_SLOW=-O0 OPT_GLOBAL=-O0"} --top-module tb_M4_VU --Mdir $O -o tb \
    $R/M4_VLANE/M4_VLANE.sv ${SEQ:-$R/M4_VSEQ/M4_VSEQ.sv} ${PERM:-$R/M4_VPERM/M4_VPERM.sv} $R/M4_VU/M4_VU.sv tb_M4_VU.sv -j 8 > $O.log 2>&1 || { grep -A6 Error $O.log | head -40; exit 1; }
$O/tb +verilator+seed+${1:-1}
