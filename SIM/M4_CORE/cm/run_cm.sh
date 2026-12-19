#!/bin/bash
#---------------------------------------------------------------------------
# run_cm.sh : CoreMark on M4_CPU in lock-step with Spike (P1 S2.4): the cycles of
# its timed part (start_time to stop_time, 10 iterations) -> results/cm.txt
#   ./cm/run_cm.sh           OBJ=<dir> another build; TR=<dir> mmRISC-3's ELFs
#---------------------------------------------------------------------------
cd "$(dirname "$0")"
OBJ=${OBJ:-$PWD/../obj/cpu}
TR=${TR:-../../../../mmRISC-3/Plan/trace/work}
mkdir -p work ../results
for p in g14-o2-zbsc g14-sflto-zbsc; do
    [ -f work/$p.elf ] || ./nocsr.py $TR/$p.elf work/$p.elf || exit 1
done
for p in g14-o2-zbsc g14-sflto-zbsc; do
    $OBJ/VM4_CPU -seed 1 -mwait ${MWAIT:-0} -v -max 100000000 -hang 20000 -from start_time -to stop_time -iter 10 -bypc work/$p.bypc work/$p.elf > work/$p.log &
done
wait
cat work/*-zbsc.log | tee ${OUT:-../results/cm.txt}
