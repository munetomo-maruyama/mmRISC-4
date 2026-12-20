#!/bin/bash
#---------------------------------------------------------------------------
# build.sh : S1's test programs (gen_s1.py) -> s1/work/<kind>-<seed>.elf
#
#   ./build.sh [n]      n programs of each kind (default 10)
#---------------------------------------------------------------------------
cd "$(dirname "$0")"
N=${1:-10}
CC=${CC:-/opt/riscv/bin/riscv64-unknown-elf-gcc}
mkdir -p work
rm -f work/*-[0-9]*.S work/*-[0-9]*.elf          # (no program of an earlier, larger n: the runs take all that is there)
for kind in ${KINDS:-alu chain br x0 mem wb at uc fi}; do
    for s in $(seq 1 $N); do
        ./gen_s1.py $kind $s $([ $kind = chain ] && echo 1500 || ([ $kind = br ] && echo 150 || ([ $kind = x0 ] && echo 120 || ([ $kind = mem ] || [ $kind = wb ] && echo 200 || echo 400)))) > work/$kind-$s.S || exit 1
        $CC -nostdlib -nostartfiles -march=rv64gc_zba_zbb_zbc_zbs_zicond_zicboz -mabi=lp64 -T link.ld work/$kind-$s.S -o work/$kind-$s.elf || exit 1
    done
done
