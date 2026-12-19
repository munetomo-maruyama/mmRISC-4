#!/bin/bash
#---------------------------------------------------------------------------
# run_core.sh : the skeleton core (M4_CORE) in lock-step with Spike on S1's
# programs (S2.1: and the memory kind) -> results/core.txt
#
#   (S2.2: M4_CORE alone, the bench refills; M4_CPU: run_cpu.sh, which also
#   runs the kinds that need the D$'s write side: wb, and S2.3's at, uc, fi)
#   ./run_core.sh [n]   n programs of each kind (default 50), seeds 1 to 3,
#                       misses served 0 to 8 cycles late, then a warm I$
#                       (-preload -rwait 0: the queues full)
#---------------------------------------------------------------------------
cd "$(dirname "$0")"
N=${1:-50}
s1/build.sh $N || exit 1
./build_core.sh || exit 1
mkdir -p results
F=0
{
    for o in "-rwait 8" "-rwait 0 -preload"; do
        for sd in 1 2 3; do
            echo "== -seed $sd $o"
            ./obj/core/VM4_CORE -seed $sd $o -exit pass -v $(ls s1/work/*.elf | grep -v '/\(wb\|at\|uc\|fi\)-') || F=1
        done
    done
} > results/core.txt
grep "^tb_core:\|^==" results/core.txt
for k in alu chain br x0 mem; do
    for o in "rwait 8" "preload"; do
        awk -v k=$k -v o="$o" '/^==/ {m = index($0, o) > 0} m && $1 ~ "^"k"-" {i += $5; c += $9; p = 1}
            m && p && /from the first commit/ {sub(/.*from the first commit: /, ""); f += $1; p = 0}
            END {printf "%-6s %-8s %8d instructions %8d cycles  IPC %.3f; from the first commit IPC %.3f\n", k, o, i, c, i / c, i / f}' results/core.txt
    done
done | tee -a results/core.txt
exit $F
