#!/bin/bash
#---------------------------------------------------------------------------
# run_priv.sh : the privileged part (P1 S3.1) on M4_CPU in lock-step with Spike
# -> ../results/priv.txt
#
#   ./run_priv.sh [n]    riscv-tests' -p- programs (priv/build.sh), to their HTIF exit with code 0,
#                        and n random programs (gen_sy.py, default 50) with interrupts raised
#                        every 40, 300 cycles or so; seeds 1 to 3, the memory 0 to 40 cycles late
#                        and without any wait. Built before: ../build_core.sh cpu (and cpu16)
#
#   FAST=1: stops at the first failure, one seed (mutate_sys.py)
#
# Not yet (XF): the triggers (S3.4)
#---------------------------------------------------------------------------
cd "$(dirname "$0")"
N=${1:-50}
XF="rv64mi-p-breakpoint"
[ -n "$NOBUILD" ] || { SY=$N ./build.sh || exit 1; }
B=${BIN:-../obj/cpu/VM4_CPU}
[ -n "$BIN" ] || ../fresh.sh $B || exit 1
SEEDS="1 2 3"; [ -z "$FAST" ] || SEEDS=1
T=$(mktemp -d)
one() { # name, options, file
    $B $2 -v $3 > $T/o.$1 2>&1
    if ! grep -q "PASS  exit 0" $T/o.$1; then echo "FAIL $2 $3"; sed -n 2,40p $T/o.$1; [ -z "$FAST" ] || exit 255; fi
}
export -f one; export T B FAST
for f in work/rv64*.elf; do
    for x in $XF; do [ "$(basename $f .elf)" = $x ] && continue 2; done
    echo "p-$(basename $f .elf)@-seed 1 -mwait 0 -max 3000000@$f"
    echo "q-$(basename $f .elf)@-seed 2 -mwait 40 -max 3000000@$f"
done > $T/list
for f in work/sy-*.elf; do
    for s in $SEEDS; do for i in 40 300; do for m in 0 40; do
        echo "s-$(basename $f .elf)-$s-$i-$m@-seed $s -irq $i -mwait $m -hang 100000 -max 5000000 -exit pass@$f"
    done; done; done
done >> $T/list
xargs -P ${J:-6} -d '\n' -I{} bash -c 'IFS=@ read a b c <<< "{}"; one "$a" "$b" "$c"' < $T/list > $T/fails 2> $T/err
R=${OUT:-../results/priv.txt}
{ echo "programs run: $(wc -l < $T/list), failures: $(grep -c ^FAIL $T/fails)"
  cat $T/o.s-* | awk '/^    traps/ {t += $2; i += $6} / uops / {n += $5; c += $9} END {printf "the random ones: %d instructions, %d cycles, %d traps, of them %d interrupts\n", n, c, t, i}'
  cat $T/fails; } > $R
head -${LINES_:-12} $R | cut -c1-200
F=$(grep -c ^FAIL $T/fails); rm -r $T
[ $F = 0 ]
