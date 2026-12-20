#!/bin/bash
#---------------------------------------------------------------------------
# build.sh : riscv-tests' -p- programs (P1 S3.1: M, S and U mode, bare) -> work/
#
#   ./build.sh        RVTESTS=<riscv-tests> (default ~/RISCV/riscv-tests), CC=<gcc>
#---------------------------------------------------------------------------
cd "$(dirname "$0")"
T=${RVTESTS:-$HOME/RISCV/riscv-tests}
CC=${CC:-$(ls /opt/riscv/bin/riscv64-unknown-elf-gcc)}
rm -rf work; mkdir -p work
for d in ui um ua uc uzba uzbb uzbc uzbs uzicond mi si mzicbo; do
    s=$T/isa/rv64$d
    for f in $s/*.S; do
        n=rv64$d-p-$(basename $f .S)
        case $n in
            # the FPU's (S4); Zacas; misaligned accesses done in hardware (they trap here)
            *-amocas*|rv64ui-p-ma_data) continue;;
            # Svinval, Svadu, Smrnmi and the like: not implemented
            *-svadu|*-svinval|*-svnapot|rv64mi-p-zicntr-x) continue;;
        esac
        $CC -march=rv64imac_zicsr_zifencei_zicboz_zba_zbb_zbc_zbs_zicond -mabi=lp64 -static -mcmodel=medany -fvisibility=hidden \
            -nostdlib -nostartfiles -I$T/env/p -I$T/isa/macros/scalar -T$T/env/p/link.ld $f -o work/$n.elf 2> work/$n.log \
            && rm work/$n.log || echo "$n: not built"
    done
done
ls work/*.elf | wc -l
# the random ones (gen_sy.py), SY=<how many> (default 50)
for s in $(seq 1 ${SY:-50}); do
    ./gen_sy.py $s 300 > work/sy-$s.S && $CC -nostdlib -nostartfiles -march=rv64imafdc_zicsr_zifencei_zba_zbb_zbc_zbs_zicond_zicboz -mabi=lp64 \
        -T ../s1/link.ld work/sy-$s.S -o work/sy-$s.elf || exit 1
done
