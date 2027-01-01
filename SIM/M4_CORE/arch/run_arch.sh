#!/bin/bash
#---------------------------------------------------------------------------
# run_arch.sh : riscv-arch-test's unprivileged RV64 tests (I M A F D C B, Zfh, Zfa, Zcb, Zicond, Zicboz,
# Zifencei, Zimop, Zcmop) on M4_CPU in lock-step with Spike (P1 S2.4) -> results/arch.txt, arch_vx.txt, arch_vls.txt
#   ./arch/run_arch.sh [extension ...]     OBJ=<dir> another build
#   ./arch/run_arch.sh Vx                  the vector integer instructions (P2 V3): the suite brings no
#              sources for them, its generator makes them here from its test plans -> work/gen (1.1 GB; kept)
#   ./arch/run_arch.sh Vls                 the vector loads and stores (P2 V4), made the same way
#
# The suite (ARCH, riscv/riscv-arch-test: the version with tests/rv64i) is built as for a
# core with no M-mode CSRs (its RVI20U64 configuration: no trap handler). Its own
# check is left out: tb_core compares every commit with Spike, the signature's stores
# and the memory at the end with them. A newer assembler than /opt/riscv's is needed
# (2.43 fills the suite's alignments with zeros, not nops). Not here:
# Zicclsm (misaligned accesses trap: S3), the privileged ones (S3).
#---------------------------------------------------------------------------
cd "$(dirname "$0")"
export OBJ=${OBJ:-$PWD/../obj/cpu}
export ARCH=${ARCH:-$HOME/RISCV/riscv-arch-test}
export CC=${CC:-$HOME/RISCV/toolchain/xpack-riscv-none-elf-gcc-15.2.0-1/bin/riscv-none-elf-gcc}
E=${*:-I M Zmmul Zaamo Zalrsc Zca Zcb Zba Zbb Zbc Zbs Zicond Zicboz Zifencei Zimop Zcmop F D Zfh Zfhmin Zfa Zcd}
mkdir -p work ../results
one() {
    t=$1; n=$(basename $t .S)
    m=$(sed -n 's/^# MARCH: //p' $t); m=${m/rv64if_/rv64ifd_}; m=${m/_zvfh/_zfh}    # (D is there: FLEN is 64)
    b=lp64; case $n in V*) m=rv64gcv; b=lp64d;; esac
    if $CC -nostdlib -nostartfiles -mcmodel=medany -mabi=$b -march=$m -D_SAIL_MACROS_H -DTEST_FLEN=64 -DUDB_VLEN=256 -DUDB_ELEN=64 -DUDB_SEW_MIN=8 "-DTEST_FILE=\"$n\"" \
        -I. -I$ARCH/tests/env -T $ARCH/config/spike/spike-RVI20U64/link.ld $t -o work/$n.elf > work/$n.log 2>&1
    then
        r=$(for s in "1 0" "2 20"; do
            set -- $s; $OBJ/VM4_CPU -seed $1 -mwait $2 -hang 50000 -max 20000000 -v work/$n.elf > work/$n.$1.log 2>&1 && echo ok || echo FAIL; done)
        case $n in V*) rm -f work/$n.elf;; esac
        case "$r" in *FAIL*) echo "FAIL $n";; *) echo "PASS $n $(sed -n 's/.*exit 0 *\([0-9]*\) insns.*/\1/p' work/$n.1.log)";; esac
    else echo "BUILD $n"; fi
}
export -f one
F=0; R=arch; T=$ARCH/tests/rv64i
if [ "$E" = Vx ] || [ "$E" = Vls ]; then
    R=arch_${E,,}; T=work/gen/rv64i; E="${E}8 ${E}16 ${E}32 ${E}64"
    [ -d $T/${E##* } ] || PYTHONDONTWRITEBYTECODE=1 PYTHONPATH=$ARCH/generators/testgen/src python3 -m testgen.cli -o work/gen -e ${E// /,} -j 8 $ARCH/testplans || exit 1
fi
for e in $E; do
    ls $T/$e/*.S | xargs -P ${J:-8} -I{} bash -c 'one {}' | sort > work/$e.txt
    echo "$e: $(wc -l < work/$e.txt) tests, $(grep -c ^PASS work/$e.txt) pass, $(awk '{n += $3} END {print n + 0}' work/$e.txt) instructions"
    grep -v ^PASS work/$e.txt && F=1
done | tee ../results/$R.txt
grep -q "FAIL\|BUILD" ../results/$R.txt && exit 1
exit 0
