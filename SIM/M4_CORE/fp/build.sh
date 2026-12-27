#!/bin/bash
#---------------------------------------------------------------------------
# build.sh : the FP programs (P1 S4.2) -> work/ : riscv-tests' rv64uf, rv64ud, rv64uzfh (-p-),
# the directed ones of dir/ (d-*), and N of each kind of gen_fp.py
#
#   ./build.sh [N]    (default 100)   RVTESTS=<riscv-tests> (default ~/RISCV/riscv-tests), CC=<gcc>
#---------------------------------------------------------------------------
cd "$(dirname "$0")"
export T=${RVTESTS:-$HOME/RISCV/riscv-tests} CC=${CC:-/opt/riscv/bin/riscv64-unknown-elf-gcc}
rm -rf work; mkdir -p work
export M=rv64gc_zba_zbb_zbs_zfh_zfa
for d in uf ud uzfh; do for f in $T/isa/rv64$d/*.S; do echo work/rv64$d-p-$(basename $f .S).elf $f; done; done |
    xargs -P 8 -L1 bash -c '$CC -march=$M -mabi=lp64 -static -mcmodel=medany -fvisibility=hidden -nostdlib -nostartfiles \
        -I$T/env/p -I$T/isa/macros/scalar -T$T/env/p/link.ld $1 -o $0' || exit 1
for f in dir/*.S; do $CC -nostdlib -nostartfiles -march=$M -mabi=lp64 -T ../s1/link.ld $f -o work/d-$(basename $f .S).elf || exit 1; done
for k in fp fx; do for s in $(seq 1 ${1:-100}); do echo $k $s; done; done |
    xargs -P 8 -L1 bash -c './gen_fp.py $0 $1 400 > work/$0-$1.S && $CC -nostdlib -nostartfiles -march=$M -mabi=lp64 -T ../s1/link.ld work/$0-$1.S -o work/$0-$1.elf' || exit 1
ls work/*.elf | wc -l
