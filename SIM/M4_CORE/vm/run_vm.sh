#!/bin/bash
#---------------------------------------------------------------------------
# run_vm.sh : Sv39 (P1 S3.2) on M4_CPU in lock-step with Spike -> ../results/vm.txt
#
#   ./run_vm.sh [n]     build.sh's programs with n random ones (default 50): these with an interrupt
#                       every 60, 600 cycles or so, seeds 1 to 3, on the design's L2 and the small
#                       one; all with the memory 0 to 40 cycles late and without any wait.
#                       Built before: ../build_core.sh cpu (and cpu16, by ../run_cpu.sh)
#   FAST=1: stops at the first failure, one seed, one L2 (mutate_vm.py)
#---------------------------------------------------------------------------
cd "$(dirname "$0")"
N=${1:-50}
[ -n "$NOBUILD" ] || SV=$N ./build.sh || exit 1
B=${BIN:-../obj/cpu/VM4_CPU}; B2=${BIN2:-../obj/cpu16/VM4_CPU}
[ -n "$BIN" ] || ../fresh.sh $B $B2 || exit 1
SEEDS="1 2 3"; BS="$B $B2"; [ -z "$FAST" ] || { SEEDS=1; BS=$B; }
T=$(mktemp -d)
one() { # name, bench, options, file
    $2 $3 -v $4 > $T/o.$1 2>&1
    if ! grep -q "PASS  exit 0" $T/o.$1; then echo "FAIL $2 $3 $4"; sed -n 2,40p $T/o.$1; [ -z "$FAST" ] || exit 255; fi
}
export -f one; export T FAST
for f in work/dir-*.elf work/Sv*.elf work/v-*.elf; do
    n=$(basename $f .elf)
    echo "p-$n@$B@-seed 1 -mwait 0 -max 5000000@$f"
    [ -n "$FAST" ] || echo "q-$n@$B2@-seed 2 -mwait 40 -max 5000000@$f"
done > $T/list
for f in work/vr-*.elf; do
    for s in $SEEDS; do for i in 60 600; do for m in 0 40; do for b in $BS; do
        echo "s-$(basename $f .elf)-$s-$i-$m-$(basename $(dirname $b))@$b@-seed $s -irq $i -mwait $m -hang 100000 -max 5000000 -exit pass@$f"
    done; done; done; done
done >> $T/list
[ -z "$FAST" ] || { grep "@work/[dS]" $T/list; grep "@work/vr" $T/list; grep "@work/v-" $T/list; } > $T/l2 && [ -s $T/l2 ] && mv $T/l2 $T/list
xargs -P ${J:-6} -d '\n' -I{} bash -c 'IFS=@ read a b c d <<< "{}"; one "$a" "$b" "$c" "$d"' < $T/list > $T/fails 2> $T/err
R=${OUT:-../results/vm.txt}
{ echo "programs run: $(wc -l < $T/list), failures: $(grep -c ^FAIL $T/fails)"
  for k in "p-v-|q-v-:riscv-tests -v-" "p-dir|q-dir:directed" "p-Sv|q-Sv:riscv-arch-test Sv" "s-:random"; do
    cat /dev/null $(ls $T/o.* | grep -E "/o\.(${k%%:*})") | awk -v k="${k##*:}" '/^    traps/ {t += $2; i += $6; for (j = 9; j <= NF; j++) {split($j, a, ":"); c[a[1]] += a[2]}} / uops / {n += $5; y += $9}
        {if (match($0, /L2 TLB misses [0-9]+/)) {m += substr($0, RSTART + 14, RLENGTH - 14)} if (match($0, /tables read [0-9]+/)) e += substr($0, RSTART + 12, RLENGTH - 12)}
        END {printf "%-22s %d instructions, %d cycles; L2 TLB misses %d, entries of the tables read %d; interrupts %d, exceptions %d:", k, n, y, m, e, i, t - i; for (j = 0; j < 16; j++) if (c[j]) printf " %d:%d", j, c[j]; print ""}'
  done
  cat $T/fails; } > $R
head -${LINES_:-14} $R | cut -c1-260
F=$(grep -c ^FAIL $T/fails); rm -r $T
[ $F = 0 ]
