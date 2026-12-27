#!/bin/bash
# run_kern.sh : the FP loops of kern.c on M4_CPU, in lock-step with Spike: cycles and IPC -> ../../results/kern.txt
#   BIN=<another VM4_CPU>, OUT=<another result file>
cd "$(dirname "$0")"
B=${BIN:-../../obj/cpu/VM4_CPU}; CC=${CC:-/opt/riscv/bin/riscv64-unknown-elf-gcc}
W=$(mktemp -d); K=(axpy dot matmul fir nbody stencil max poly); p=
for k in ${!K[@]}; do
    $CC -O3 -march=rv64gc_zba_zbb_zbs_zfh -mabi=lp64d -mcmodel=medany -ffp-contract=fast -fno-tree-vectorize -nostdlib -nostartfiles -DK=$k -T ../../s1/link.ld crt.S kern.c -o $W/${K[$k]}.elf || exit 1
done
for k in ${K[@]}; do $B -seed 1 -mwait 0 -exit pass -max 3000000 -v $W/$k.elf > $W/$k.txt & done; wait
for k in ${K[@]}; do awk -v k=$k '/ uops / {r = $2; n = $5} /from the first commit/ {sub(/.*from the first commit: /, ""); printf "%-8s %s %7d instructions %7d cycles  IPC %.3f\n", k, r, n, $1, n / $1}' $W/$k.txt; done | tee ${OUT:-../../results/kern.txt}
