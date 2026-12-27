#!/bin/bash
# run.sh [seed] : M4_RENAME's random test (Verilator): the integer registers' form, then the FP registers' (P1 S4.2)
#   FORM=0 or FORM=1: one of the two; OBJ, M4_RTL: the bug injection
cd "$(dirname "$0")"
R=${M4_RTL:-../../../RTL/CPU/M4}; r=0
for f in ${FORM:-0 1}; do
    O=${OBJ:+${OBJ}_n_}obj_dir_$f
    verilator --binary --timing -Wno-fatal -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC --top-module tb_M4_RENAME -GFP=$f \
        -Mdir $O -o tb $R/M4_RENAME/M4_RENAME.sv tb_M4_RENAME.sv -j 8 > $O.log 2>&1 || { tail -30 $O.log; exit 1; }
    $(realpath $O)/tb +verilator+seed+${1:-1} | tee ${O}_out.log
    grep -q "^PASS" ${O}_out.log || r=1
done
exit $r
