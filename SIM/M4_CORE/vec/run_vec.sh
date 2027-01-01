#!/bin/bash
#---------------------------------------------------------------------------
# run_vec.sh : vectors (P2 V1.3) on M4_CPU in lock-step with Spike, the vector registers compared whenever the vector
# unit is empty -> ../results/vec.txt
#
#   ./run_vec.sh [n]    dir's programs and n random programs of each kind (gen_v.py, default 100): the memory 0 to 40 cycles late and
#                       without any wait, two seeds, without and with interrupts, and under a
#                       debugger that halts the hart every 300 cycles or so (as dbg/run_dbg.sh; the first 10 every 100, 20 s each; vl's, which divides a lot, and ve's and vf's every 1,000). Built before: ../build_core.sh cpu
#
#   KIND=mp: only these kinds (and dir's). FAST=1: stops at the first failure, one seed (the bug injection); BIN, OUT, NOBUILD: as priv/run_priv.sh
#---------------------------------------------------------------------------
cd "$(dirname "$0")"
[ -n "$NOBUILD" ] || ./build.sh ${1:-100} || exit 1
B=${BIN:-../obj/cpu/VM4_CPU}
[ -n "$BIN" ] || ../fresh.sh $B || exit 1
T=$(mktemp -d)
SEEDS="1 2"; [ -z "$FAST" ] || SEEDS=1
for f in $(ls work/d-*.elf) $(ls work/v[${KIND:-ixlmpef}]-*.elf | sort -t- -k2n); do
    n=$(basename $f .elf)
    for s in $SEEDS; do for m in 0 40; do for i in 0 60; do echo "$n-$s-$m-$i@-seed $s -mwait $m $([ $i = 0 ] || echo -irq $i)@$f"; done; done; done
    [[ $n == d-nols* ]] && continue
    echo "$n-g@-seed 3 -mwait 20 -dbg 300 -dbgf 7@$f"
    [ -n "$FAST" ] || [[ $n == d-* ]] || [ ${n#*-} -gt 10 ] || echo "$n-gi@-seed 4 -mwait 0 -dbg $(case $n in v[mp]*) echo 250 -irq 200;; v[lef]*) echo 1000 -irq 600;; *) echo 100 -irq 200;; esac) -dbgf 7@$f"
done > $T/list
one() {
    $B $2 $([[ $1 == d-nols* ]] && echo -nols) -hang 20000 -max 3000000 -exit pass -v $3 > $T/o.$1 2>&1
    if ! grep -q "PASS  exit 0" $T/o.$1; then echo "FAIL $2 $3"; sed -n 1,40p $T/o.$1; [ -z "$FAST" ] || exit 255; fi
}
export -f one; export T B FAST
xargs -P ${J:-6} -d '\n' -I{} bash -c 'IFS=@ read a b c <<< "{}"; one "$a" "$b" "$c"' < $T/list > $T/fails 2> $T/err
R=${OUT:-../results/vec.txt}
{ echo "programs run: $(wc -l < $T/list), failures: $(grep -c ^FAIL $T/fails)"
  for k in d vi vx vl vm vp ve vf; do cat $T/o.$k-* | awk -v k=$k '/^    traps/ {t += $2; i += $6} / uops / {n += $5; c += $9} match($0, /vector instructions [0-9]+, their registers compared [0-9]+/) {split(substr($0, RSTART, RLENGTH), q, /[ ,]+/); v += q[3]; w += q[7]} END {printf "%s: %d instructions, %d of them vector ones, the registers compared %d times, %d cycles, %d traps, of them %d interrupts\n", k, n, v, w, c, t, i}'; done
  cat $T/fails; } > $R
head -${LINES_:-12} $R | cut -c1-300
F=$(grep -c ^FAIL $T/fails); rm -r $T
[ $F = 0 ]
