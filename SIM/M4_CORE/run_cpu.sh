#!/bin/bash
#---------------------------------------------------------------------------
# run_cpu.sh : M4_CPU (the core, its miss handlers, the L2; P1 S2.2) in
# lock-step with Spike on S1's programs, S2.3's (atomics, uncached accesses,
# fence.i) too -> results/cpu.txt
#
#   ./run_cpu.sh [n]    n programs of each kind (default 50), seeds 1 to 3, the
#                       memory 0 to 40 cycles late and without any wait, with
#                       the design's L2 (512 KB) and a small one (16 KB: half
#                       the D$, evictions all the time)
#---------------------------------------------------------------------------
cd "$(dirname "$0")"
N=${1:-50}
s1/build.sh $N || exit 1
OBJ=$PWD/obj/cpu ./build_core.sh cpu || exit 1
L2=16384 OBJ=$PWD/obj/cpu16 ./build_core.sh cpu || exit 1
mkdir -p results
F=0
# the 12 settings, 6 at a time, then one file in order
T=$(mktemp -d)
for c in cpu cpu16; do for m in 40 0; do for sd in 1 2 3; do echo $c $m $sd; done; done; done > $T/list
xargs -P 6 -L 1 sh -c '{ echo "== $1 -seed $3 -mwait $2"
    ./obj/$1/VM4_CPU -seed $3 -mwait $2 -exit pass -v s1/work/*.elf || touch $0/fail; } > $0/$1-$2-$3' $T < $T/list
[ -e $T/fail ] && F=1
while read c m sd; do cat $T/$c-$m-$sd; done < $T/list > results/cpu.txt
rm -r $T
grep "^tb_core:\|^==" results/cpu.txt
for k in alu chain br x0 mem wb at uc fi; do
    for c in cpu cpu16; do
        for m in 40 0; do
            awk -v k=$k -v c=$c -v m=$m '/^==/ {on = $2 == c && $6 == m} on && $1 ~ "^"k"-" {i += $5; c0 += $9; p = 1}
                on && p && /from the first commit/ {l = $0; sub(/.*from the first commit: /, "", l); split(l, a, " "); f += a[1];
                    l = $0; sub(/.*L2 requests /, "", l); split(l, a, /[^0-9]+/); q += a[1]; s += a[2]; e += a[3]; w += a[5]; p = 0}
                END {printf "%-6s %-6s -mwait %-3s %8d instructions  from the first commit %8d cycles, IPC %.3f; L2 requests %d, misses %d, dirty victims %d\n", k, c, m, i, f, i / f, q, s, e}' results/cpu.txt
        done
    done
done | tee -a results/cpu.txt
exit $F
