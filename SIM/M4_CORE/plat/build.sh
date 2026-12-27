#!/bin/bash
#---------------------------------------------------------------------------
# build.sh : PMP, the platform's devices, the PMU (P1 S3.3) -> work/
#
#   ./build.sh        ARCH=<riscv-arch-test> (default ~/RISCV/...), PMP=<how many random> (default 50)
#
#   PMP_*    riscv-arch-test's PMP tests, built as its signature ELFs on ../vm/act/ (grain 4 KB).
#            Left out: what the core does not have (NA4 with this grain; F and D until S4, Sv32 /
#            48 / 57, Svadu, Zicbom / p), and cfg_A_tor_zero: it stores at address 0, which Spike
#            keeps for its debugger (an access fault there whatever PMP says)
#   dir-*    dir/*.S: directed
#   pm-*     random programs under Sv39 with PMP (../vm/gen_vm.py <seed> 150 pmp)
#---------------------------------------------------------------------------
cd "$(dirname "$0")"
A=${ARCH:-$HOME/RISCV/riscv-arch-test}
CC=${CC:-/opt/riscv/bin/riscv64-unknown-elf-gcc}
M=rv64imafdc_zicsr_zifencei_zicboz_zba_zbb_zbc_zbs_zicond_zfh
rm -rf work; mkdir -p work
FIT=" I Sm S U Zca Zcb Zicntr Zicsr Zaamo Zalrsc Sv39 Zicboz "
fits() { python3 -I -c "
import ast, sys
fit = set('$FIT'.split())
sys.exit(0 if all((set(e) & fit) if isinstance(e, list) else (e in fit) for e in ast.literal_eval(sys.argv[1])) else 1)" "$(grep -m1 "REQUIRED_EXTENSIONS:" $1 | sed 's/.*: //')"; }
for f in $A/tests/priv/PMP/*.S; do
    n=$(basename $f .S)
    grep -q "#   PMP_NA4_SUPPORTED: true\|#   MXLEN: 32" $f && continue
    [ $n = PMP_Sm_cfg_A_tor_zero-00 ] && continue
    fits $f || continue
    m=$(grep -m1 "# MARCH:" $f | sed 's/.*: //; s/\${XLEN}/64/; s/_sv[a-z0-9]*//g')
    $CC -I ../vm/act -I $A/tests/env -T ../vm/act/link.ld -O0 -mcmodel=medany -nostdlib -mno-relax -march=$m -mabi=lp64 -DSIGNATURE -DXLEN=64 -DTEST_FLEN=0 "-DTEST_FILE=\"$n\"" \
        -Wl,--defsym=__stack_size=128 $f -o work/$n.elf 2> work/$n.log && rm work/$n.log || echo "$n: not built"
done
for f in dir/*.S; do [ -e $f ] || continue; $CC -nostdlib -nostartfiles -march=$M -mabi=lp64 -T ../s1/link.ld $f -o work/dir-$(basename $f .S).elf || exit 1; done
for s in $(seq 1 ${PMP:-50}); do
    ../vm/gen_vm.py $s 150 pmp > work/pm-$s.S && $CC -nostdlib -nostartfiles -march=$M -mabi=lp64 -T ../s1/link.ld \
        -Wl,--section-start=.tabs=0x80100000,--section-start=.code=0x80200000,--section-start=.win=0x81000000 work/pm-$s.S -o work/pm-$s.elf || exit 1
done
echo "plat: $(ls work/*.elf | wc -l) programs ($(for k in PMP dir- pm-; do ls work/$k*.elf 2> /dev/null | wc -l; done | tr '\n' ' '): arch-test PMP, directed, random)"
