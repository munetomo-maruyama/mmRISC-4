#!/bin/bash
#---------------------------------------------------------------------------
# build.sh : the vector test programs (P2 V1.3) -> work/<kind>-<seed>.elf
#   ./build.sh [n]      n random programs of each kind of gen_v.py (default 100); dir's -> work/d-<name>.elf
#---------------------------------------------------------------------------
cd "$(dirname "$0")"
N=${1:-100}
export CC=${CCV:-$HOME/RISCV/toolchain/xpack-riscv-none-elf-gcc-15.2.0-1/bin/riscv-none-elf-gcc}
mkdir -p work
rm -f work/v[ixlmpef]-[0-9]*.S work/v[ixlmpef]-[0-9]*.elf work/d-*.elf
for f in dir/*.S; do
    $CC -nostdlib -nostartfiles -march=rv64gcv_zba_zbb_zbs_zicond_zicboz_zifencei -mabi=lp64d -T ../s1/link.ld $f -o work/d-$(basename $f .S).elf || exit 1
done
one() {
    python3 gen_v.py $1 $2 ${3} > work/$1-$2.S && $CC -nostdlib -nostartfiles -march=rv64gcv_zba_zbb_zbs_zicond_zicboz_zifencei -mabi=lp64d -T ../s1/link.ld work/$1-$2.S -o work/$1-$2.elf 2> work/$1-$2.log ||
        { echo "$1-$2: not built"; head -5 work/$1-$2.log; exit 255; }
    rm -f work/$1-$2.log
}
export -f one
for k in ${KINDS:-vi vx vl vm vp ve vf}; do for s in $(seq 1 $N); do echo $k $s 150; done; done | xargs -P 8 -L 1 bash -c 'one $0 $1 $2'
