#!/bin/bash
#---------------------------------------------------------------------------
# run_dbg.sh : the triggers and debug (P1 S3.4) on M4_CPU in lock-step with Spike
#              -> ../results/dbg.txt
#
#   ./run_dbg.sh [n]    dir/*.S to their exit with code 0 (seeds 1 to 4, the memory without any wait
#                       and 0 to 40 cycles late), then under a debugger (../dbgmodel.h) that halts the
#                       hart every 60, 300, 1500 cycles or so with everything on (-dbgf 15; dir/*.S also
#                       without what changes their result: a step with mstatus.MIE set, for ebrk.S the
#                       EBREAKs taken by the debugger; to their exit with code 0): dir/*.S,
#                       ../plat's and ../vm's directed ones without the interrupts', riscv-tests' rv64mi, rv64si, rv64ua, rv64ui, rv64uf and rv64ud programs, and n random programs (default 15) of
#                       ../priv (interrupts), ../vm (Sv39), ../plat (PMP) and ../fp (fp and fx: the FPRs, S4.3) each, on the design's L2 and
#                       the small one. Built before: ../build_core.sh cpu (and cpu16, by ../run_cpu.sh),
#                       and those suites' programs (their build.sh)
#                       (with interrupts from outside, -dbgf 7: the bit left out sets mstatus.MIE for a step,
#                       which a program's handler does not expect: it would be entered twice)
#   FAST=1: stops at the first failure, one seed (mutate_dbg.py)
#---------------------------------------------------------------------------
cd "$(dirname "$0")"
N=${1:-15}
[ -n "$NOBUILD" ] || ./build.sh || exit 1
B=${BIN:-../obj/cpu/VM4_CPU}; B2=${BIN2:-../obj/cpu16/VM4_CPU}
[ -n "$BIN" ] || ../fresh.sh $B $B2 || exit 1
T=$(mktemp -d)
one() { # name, bench, options, file
    $2 +verilator+rand+reset+2 $3 -v $4 > $T/o.$1 2>&1
    if ! grep -q "PASS  $5" $T/o.$1; then echo "FAIL $2 $3 $4"; sed -n 2,40p $T/o.$1; [ -z "$FAST" ] || exit 255; fi
}
export -f one; export T FAST
SEEDS="1 2 3 4"; [ -z "$FAST" ] || SEEDS=1
{
for s in $SEEDS; do for m in 0 40; do for f in work/dir-*.elf ../priv/work/rv64mi-p-breakpoint.elf; do
    echo "a-$(basename $f .elf)-$s-$m@$B@-seed $s -mwait $m@$f@exit 0"
done; done; done
for s in $SEEDS; do for d in 60 300 1500; do for m in 0 40; do
    b=$B; [ $((s % 2)) = 0 ] && b=$B2
    for f in work/dir-*.elf; do
        echo "b-$(basename $f .elf)-$s-$d-$m@$b@-seed $s -dbg $d -dbgf 15 -mwait $m -hang 100000 -max 20000000@$f@"
        k=7; [ $f = work/dir-ebrk.elf ] && k=6
        echo "b-$(basename $f .elf)-$s-$d-$m-7@$b@-seed $s -dbg $d -dbgf $k -mwait $m -hang 100000 -max 20000000@$f@exit 0"
    done
done; done; done
# the directed ones of PMP (entries locked) and Sv39, WFI, stores that miss
for f in work/d-wfi.elf work/d-sq.elf ../plat/work/dir-pmpx.elf ../plat/work/dir-acc.elf ../vm/work/dir-vm.elf ../vm/work/dir-vma.elf ../vm/work/dir-vmx.elf; do
    echo "b-$(basename $f .elf)@$B@-seed 7 -dbg 200 -dbgf 6 -mwait 0 -hang 100000 -max 20000000@$f@exit 0"
    [ -n "$FAST" ] || echo "b-$(basename $f .elf)-2@$B2@-seed 8 -dbg 1000 -dbgf 6 -mwait 40 -hang 100000 -max 20000000@$f@exit 0"
done
for f in ../priv/work/rv64{mi,si,ua,ui}-p-*.elf ../fp/work/rv64u{f,d}-p-*.elf; do
    echo "b-$(basename $f .elf)@$B@-seed 5 -dbg 100 -dbgf 15 -mwait 0 -hang 100000 -max 20000000@$f@"
    [ -n "$FAST" ] || echo "b-$(basename $f .elf)-2@$B2@-seed 6 -dbg 400 -dbgf 15 -mwait 40 -hang 100000 -max 20000000@$f@"
done
for i in $(seq 1 $N); do
    for f in ../priv/work/sy-$i.elf ../plat/work/pm-$i.elf ../vm/work/vr-$i.elf ../fp/work/f{p,x}-$i.elf; do
        [ -e $f ] || { echo "$f missing" >&2; continue; }
        n=$(basename $f .elf)
        echo "c-$n-a@$B@-seed $i -irq 1000 -dbg 400 -dbgf 7 -mwait 0 -hang 100000 -max 20000000 -exit pass@$f@"
        [ -n "$FAST" ] || echo "c-$n-b@$B2@-seed $((i + 50)) -dbg 1500 -dbgf 15 -mwait 40 -hang 100000 -max 20000000 -exit pass@$f@"
    done
done
} > $T/list
xargs -P ${J:-6} -d '\n' -I{} bash -c 'IFS=@ read a b c d e <<< "{}"; one "$a" "$b" "$c" "$d" "$e"' < $T/list > $T/fails 2> $T/err
R=${OUT:-../results/dbg.txt}
{ echo "programs run: $(wc -l < $T/list), failures: $(grep -c ^FAIL $T/fails)"
  for k in "a:triggers and ebreak, no debugger" "b:directed and riscv-tests, a debugger" "c:random programs, a debugger"; do
    cat /dev/null $T/o.${k%%:*}-* | awk -v k="${k##*:}" '/ uops / {n += $5; y += $9} / debugger: / {h += $2; s += $4; r += $6; m += $9; e += $12; t += $14; z += $16}
        END {printf "%-40s %d instructions, %d cycles; %d halts, %d steps, %d register and %d memory accesses, %d EBREAKs, %d triggers, %d halts at the reset\n", k, n, y, h, s, r, m, e, t, z}'
  done
  cat $T/fails; } > $R
head -${LINES_:-14} $R | cut -c1-260
F=$(grep -c ^FAIL $T/fails); rm -r $T
[ $F = 0 ]
