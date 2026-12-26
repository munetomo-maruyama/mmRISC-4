#!/bin/bash
# fresh.sh <program>... : fails when a program is older than the RTL or the bench (P1 8.27:
#   run_plat.sh, run_priv.sh and run_vm.sh use what ../build_core.sh and ../run_cpu.sh built)
H=$(cd "$(dirname "$0")" && pwd)
for b in "$@"; do
    [ -x $b ] || { echo "$b: not built (./run_cpu.sh)"; exit 1; }
    n=$(find $H/../../RTL/CPU/M4 $H/../../RTL/CPU/CORE $H/*.cpp $H/*.h $H/*.cc -newer $b -name '*.*' -type f 2>/dev/null | head -1)
    [ -z "$n" ] || { echo "$b is older than $n: build it again (./run_cpu.sh)"; exit 1; }
done
