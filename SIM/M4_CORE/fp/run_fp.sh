#!/bin/bash
#---------------------------------------------------------------------------
# run_fp.sh : floating point (P1 S4.2) on M4_CPU in lock-step with Spike -> ../results/fp.txt
#
#   ./run_fp.sh [n]     riscv-tests' FP programs, the directed ones (dir/) and n random ones of each kind (build.sh, default 100):
#                       the memory 0 to 40 cycles late and without any wait, two seeds; those of the fx
#                       kind with interrupts raised every 40 or 300 cycles or so. Built before: ../build_core.sh cpu
#
#   FAST=1: stops at the first failure, one seed, no riscv-tests (the bug injection); BIN, OUT, NOBUILD: as priv/run_priv.sh
#---------------------------------------------------------------------------
cd "$(dirname "$0")"
[ -n "$NOBUILD" ] || ./build.sh ${1:-100} || exit 1
B=${BIN:-../obj/cpu/VM4_CPU}
[ -n "$BIN" ] || ../fresh.sh $B || exit 1
T=$(mktemp -d)
SEEDS="1 2"; [ -z "$FAST" ] || SEEDS=1
{
    [ -n "$FAST" ] || for f in work/rv64*.elf; do echo "p-$(basename $f .elf)@-seed 1 -mwait 0@$f"; echo "q-$(basename $f .elf)@-seed 2 -mwait 40@$f"; done
    for f in work/d-*.elf; do for s in $SEEDS; do for m in 0 40; do echo "d-$(basename $f .elf)-$s-$m@-seed $s -mwait $m -exit pass@$f"; done; done; done
    for f in $(ls work/f[px]-*.elf | sort -t- -k3n); do
        n=$(basename $f .elf)
        for s in $SEEDS; do for m in 0 40; do
            case $n in fp-*) echo "s-$n-$s-$m@-seed $s -mwait $m -exit pass@$f";;
                       *)    for i in 40 300; do echo "s-$n-$s-$m-$i@-seed $s -mwait $m -irq $i -hang 100000 -exit pass@$f"; done;; esac
        done; done
    done
} > $T/list
one() {
    $B $2 -max 3000000 -v $3 > $T/o.$1 2>&1
    if ! grep -q "PASS  exit 0" $T/o.$1; then echo "FAIL $2 $3"; sed -n 2,40p $T/o.$1; [ -z "$FAST" ] || exit 255; fi
}
export -f one; export T B FAST
xargs -P ${J:-6} -d '\n' -I{} bash -c 'IFS=@ read a b c <<< "{}"; one "$a" "$b" "$c"' < $T/list > $T/fails 2> $T/err
R=${OUT:-../results/fp.txt}
{ echo "programs run: $(wc -l < $T/list), failures: $(grep -c ^FAIL $T/fails)"
  for k in fp fx; do cat $T/o.s-$k-* | awk -v k=$k '/^    traps/ {t += $2; i += $6} / uops / {n += $5; c += $9} END {printf "%s: %d instructions, %d cycles, %d traps, of them %d interrupts\n", k, n, c, t, i}'; done
  cat $T/fails; } > $R
head -${LINES_:-12} $R | cut -c1-200
F=$(grep -c ^FAIL $T/fails); rm -r $T
[ $F = 0 ]
