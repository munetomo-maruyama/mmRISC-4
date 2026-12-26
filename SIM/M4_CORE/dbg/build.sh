#!/bin/bash
#---------------------------------------------------------------------------
# build.sh : the triggers' and debug's programs (P1 S3.4: dir/*.S) -> work/dir-*.elf
#---------------------------------------------------------------------------
cd "$(dirname "$0")"
CC=${CC:-/opt/riscv/bin/riscv64-unknown-elf-gcc}
rm -rf work; mkdir -p work
for f in dir/*.S; do
    $CC -nostdlib -nostartfiles -march=rv64imac_zicsr_zifencei_zicboz_zba_zbb_zbc_zbs_zicond -mabi=lp64 -T ../s1/link.ld $f -o work/dir-$(basename $f .S).elf || exit 1
done
echo "dbg: $(ls work/*.elf | wc -l) programs"
