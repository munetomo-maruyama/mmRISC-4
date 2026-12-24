#!/bin/bash
#---------------------------------------------------------------------------
# build.sh : the programs under Sv39 (P1 S3.2) -> work/
#
#   ./build.sh        RVTESTS=<riscv-tests>, ARCH=<riscv-arch-test> (default ~/RISCV/...)
#
#   v-*      riscv-tests' -v- (env/v: a small kernel that maps the test's pages at the faults and
#            takes them away again), the unprivileged ones without F and D
#   dir-*    dir/*.S: mmRISC-3's directed tests (vm.S the data side, vmx.S the fetch), vma.S
#   Sv*      riscv-arch-test's Sv, Svade, Svbare for Sv39, built as its signature ELFs on act/
#            (mmRISC-3's). Left out: Sv32 / 48 / 57, what the core does not have (Zicbom / p),
#            and Sv_sv39_canonical_*: a jump to an address that is not canonical (the pc has 39
#            bits: its epc and tval are not Spike's, which keeps the whole address)
#   vr-*     random programs (gen_vm.py), SV=<how many> (default 50)
#---------------------------------------------------------------------------
cd "$(dirname "$0")"
T=${RVTESTS:-$HOME/RISCV/riscv-tests}
A=${ARCH:-$HOME/RISCV/riscv-arch-test}
CC=${CC:-/opt/riscv/bin/riscv64-unknown-elf-gcc}
M=rv64imac_zicsr_zifencei_zicboz_zba_zbb_zbc_zbs_zicond
rm -rf work; mkdir -p work
sed "s/fssr x0/.word 0x00301073/" $T/env/v/vm.c > work/vm.c             # (fssr x0: the assembler wants F for it)
for d in ui um ua uc uzba uzbb uzbc uzbs uzicond; do
    for f in $T/isa/rv64$d/*.S; do
        n=v-rv64$d-$(basename $f .S)
        case $n in *-amocas*|v-rv64ui-ma_data) continue;; esac       # (as priv/build.sh)
        e=$(echo $n | md5sum | cut -c 1-7)
        echo "$CC -march=$M -mabi=lp64 -static -mcmodel=medany -fvisibility=hidden -nostdlib -nostartfiles -DENTROPY=0x$e -std=gnu99 -O2 -w \
            -I$T/env/v -I$T/isa/macros/scalar -T$T/env/v/link.ld $T/env/v/entry.S work/vm.c $T/env/v/string.c $f -o work/$n.elf 2> work/$n.log && rm work/$n.log || echo $n: not built"
    done
done | xargs -P 8 -d '\n' -I{} bash -c '{}'
for f in dir/*.S; do $CC -nostdlib -nostartfiles -march=$M -mabi=lp64 -T ../s1/link.ld $f -o work/dir-$(basename $f .S).elf || exit 1; done
FIT=" I Sm S U Zca Zicntr Zicsr Zaamo Zalrsc Sv39 Svade Svbare Zicboz "
fits() { python3 -I -c "
import ast, sys
fit = set('$FIT'.split())
sys.exit(0 if all((set(e) & fit) if isinstance(e, list) else (e in fit) for e in ast.literal_eval(sys.argv[1])) else 1)" "$(grep -m1 "REQUIRED_EXTENSIONS:" $1 | sed 's/.*: //')"; }
for f in $A/tests/priv/{Sv,Svade,Svbare}/*.S; do
    n=$(basename $f .S)
    case $n in Sv_sv39_canonical_*) continue;; esac
    fits $f || continue
    m=$(grep -m1 "# MARCH:" $f | sed 's/.*: //; s/\${XLEN}/64/; s/_sv[a-z0-9]*//g')
    $CC -I act -I $A/tests/env -T act/link.ld -O0 -mcmodel=medany -nostdlib -mno-relax -march=$m -mabi=lp64 -DSIGNATURE -DXLEN=64 -DTEST_FLEN=0 -DNO_ACCESS_FAULT_ADDRESS "-DTEST_FILE=\"$n\"" \
        -Wl,--defsym=__stack_size=128 $f -o work/$n.elf 2> work/$n.log && rm work/$n.log || echo "$n: not built"
done
for s in $(seq 1 ${SV:-50}); do
    ./gen_vm.py $s 150 > work/vr-$s.S && $CC -nostdlib -nostartfiles -march=$M -mabi=lp64 -T ../s1/link.ld \
        -Wl,--section-start=.tabs=0x80100000,--section-start=.code=0x80200000,--section-start=.win=0x81000000 work/vr-$s.S -o work/vr-$s.elf || exit 1
done
echo "vm: $(ls work/*.elf | wc -l) programs ($(for k in v- dir- Sv vr-; do ls work/$k*.elf | wc -l; done | tr '\n' ' '): -v-, directed, arch-test, random)"
