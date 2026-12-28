#!/bin/bash
#---------------------------------------------------------------------------
# run_top.sh : CPU_TOP's tests (P1 S5, RTL/CPU/TOP): tb_CPU_TOP, its DMA port against the D$ (from
#              mmRISC-3); tb_CPU_RST, the CPU reset alone while its buses are busy
#
#   ./run_top.sh       build and run; PASS or FAIL at the end
#   ONLY=<bench>: one of them.  SEEDS=<n>: tb_CPU_RST's seeds, 30 resets each (3)
# Logs: obj/<bench>/build.log, sim.log.   TOP=<file>: another CPU_TOP.sv, OBJ=<dir> (mutate_top.py)
#---------------------------------------------------------------------------
cd "$(dirname "$0")"
HERE=$(pwd)
CC=${CC:-/opt/riscv/bin/riscv64-unknown-elf-gcc}
OBJCOPY=${OBJCOPY:-/opt/riscv/bin/riscv64-unknown-elf-objcopy}
T=$(cd ../../RTL/CPU && pwd)
O=${OBJ:-$HERE/obj}
SRC="$T/M4/M4_PKG/M4_PKG.sv $(ls $T/CORE/*/*.sv) $(ls $T/M4/*/*.sv | grep -v 'M4_PKG\|M4_VLANE') $(ls $T/DBG/*/*.sv) ${TOP:-$T/TOP/CPU_TOP.sv}"
one() {     # <bench> <program>
    local W=$O/$1
    rm -rf $W; mkdir -p $W/v
    $CC -nostdlib -nostartfiles -march=rv64gc -mabi=lp64 -Wl,-Ttext=0x80000000 $2.S -o $W/$2.elf && $OBJCOPY -O binary $W/$2.elf $W/$2.bin || return 1
    python3 -c "
b = open('$W/$2.bin', 'rb').read(); b += bytes(-len(b) % 8)
open('$W/$2.hex', 'w').write(''.join('%016x\n' % int.from_bytes(b[i:i+8], 'little') for i in range(0, len(b), 8)))"
    verilator --binary --timing -j ${BJ:-2} -O2 --unroll-count 256 --top-module $1 --Mdir $W/v -Wno-fatal -Wno-WIDTH -Wno-UNOPTFLAT \
        $SRC AXI4_RAM.sv AXIL_RAM.sv $1.sv > $W/build.log 2>&1
    [ -x $W/v/V$1 ] || { echo "run_top: $1: build failed (see $W/build.log)"; return 1; }
    local k n=1; [ $1 = tb_CPU_RST ] && n=${SEEDS:-3}
    for k in $(seq $n); do (cd $W && timeout 300 ./v/V$1 +verilator+rand+reset+2 +verilator+seed+$k > sim$k.log 2>&1) & done; wait
    cat $(for k in $(seq $n); do echo $W/sim$k.log; done) > $W/sim.log
    [ $(grep -c "\] PASS" $W/sim.log) = $n ] && ! grep -q FAIL $W/sim.log && touch $W/pass
}
ONLY=${ONLY:-tb_CPU_TOP tb_CPU_RST}
for b in $ONLY; do one $b $([ $b = tb_CPU_TOP ] && echo dma_prog || echo rst_prog) & done; wait
for b in $ONLY; do grep "^\[" $O/$b/sim.log 2>/dev/null; done
for b in $ONLY; do [ -e $O/$b/pass ] || { echo "run_top: FAIL"; exit 1; }; done
echo "run_top: PASS"
