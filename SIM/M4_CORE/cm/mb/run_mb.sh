#!/bin/bash
#---------------------------------------------------------------------------
# run_mb.sh : mb.S's programs on M4_CPU in lock-step with Spike: the cycles of the first
# pass (memory) and of the second (L2) -> results/mb.txt     OBJ=<dir> another build
#---------------------------------------------------------------------------
cd "$(dirname "$0")"
OBJ=${OBJ:-$PWD/../../obj/cpu}
CC=${CC:-/opt/riscv/bin/riscv64-unknown-elf-gcc}
mkdir -p work ../../results
N=("" sum copy set chase rnd code)
for k in 1 2 3 4 5 6; do
    $CC -nostdlib -nostartfiles -DK=$k -march=rv64gc -mabi=lp64 -T ../../s1/link.ld mb.S -o work/$k.elf || exit 1
    c=()
    for r in "p0 p1" "p1 p2"; do
        set -- $r
        c+=("$($OBJ/VM4_CPU -seed 1 -mwait ${MWAIT:-20} -exit pass -max 10000000 -from $1 -to $2 work/$k.elf | sed -n 's/.*FAIL.*/FAIL/p;s/.* to p[12]: \([0-9]*\) cycles.*/\1/p' | head -1)")
    done
    printf "%-6s first pass %7s cycles, second %7s\n" ${N[$k]} ${c[0]} ${c[1]}
done | tee ${OUT:-../../results/mb.txt}
