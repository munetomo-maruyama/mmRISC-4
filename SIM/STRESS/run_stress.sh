#!/bin/bash
#---------------------------------------------------------------------------
# run_stress.sh : tb_STRESS, CPU_TOP with the core's memory traffic and DMA at
#                 once, a hang counted (P1 S5, Plan/P1.md 8.34; from mmRISC-3)
#
#   ./run_stress.sh [plusargs ...]        build if the sources changed, run once
#       e.g. +seed=3 +cycles=50000000 +dma=0
#   SEEDS="1 2 3 ..." ./run_stress.sh     one run a seed, in parallel (JOBS, default 4),
#                                         a line each, logs in obj/<PROG><TICKS>/seed<n>.log
#   TICKS=40 ./run_stress.sh ...          the timer's interrupt every 40 CLINT ticks (4,000 cycles;
#                                         default 200: 20,000)
#   PROG=vm ./run_stress.sh ...           the program in S mode with Sv39 (vm.c): page
#                                         walks, 4 KB pages, region A read through an alias
#   PROG=walk ./run_stress.sh ...         vm.c's S mode with walk.c instead: a walk cancelled
#                                         by a flush, the load fetched again asking for it in
#                                         the walker's dropped state (mmRISC-3's hang on the board)
# PASS or FAIL at the end. The build is hashed (the shared folder's file times
# are of one second, so make's are not trusted).
#---------------------------------------------------------------------------
cd "$(dirname "$0")"
CC=${CC:-/opt/riscv/bin/riscv64-unknown-elf-gcc}
OBJCOPY=${OBJCOPY:-/opt/riscv/bin/riscv64-unknown-elf-objcopy}
T=$(cd ../../RTL/CPU && pwd)
O=obj/${PROG:-m}${TICKS:-200}; mkdir -p $O
SRC="$T/M4/M4_PKG/M4_PKG.sv $(ls $T/CORE/*/*.sv) $(ls $T/M4/*/*.sv | grep -v 'M4_PKG\|M4_VLANE') $(ls $T/DBG/*/*.sv) $T/TOP/CPU_TOP.sv"
TB="MEM_LAT.sv ../TOP/AXIL_RAM.sv tb_STRESS.sv"
PROG=${PROG:-m}
if [ "$PROG" = vm ]; then PSRC="crt_vm.S trap.S vm.c stress_prog.c"; PDEF=-DVM
elif [ "$PROG" = walk ]; then PSRC="crt_vm.S trap.S vm.c walk.c walk.S"; PDEF=-DVM
else PSRC="crt.S trap.S stress_prog.c"; PDEF=; fi
PSRC="$PSRC $O/code.c"; python3 gen_code.py $O/code.c || exit 1   # the code footprint
TICKS=${TICKS:-200}
H=$(cat $SRC $TB $PSRC gen_code.py link.ld "$0" | md5sum | cut -d' ' -f1)$PROG$TICKS
if [ "$(cat $O/hash 2>/dev/null)" != "$H" ] || [ ! -x $O/Vtb_STRESS ]; then
    $CC -O2 -march=rv64gc_zicboz -mabi=lp64d -mcmodel=medany -fno-tree-loop-distribute-patterns -nostdlib -nostartfiles -T link.ld \
        $PDEF -DTICKS=$TICKS $PSRC -o $O/stress_prog.elf || exit 1
    $OBJCOPY -O binary $O/stress_prog.elf $O/stress_prog.bin || exit 1
    python3 -c "
b = open('$O/stress_prog.bin', 'rb').read(); b += bytes(-len(b) % 8)
open('$O/stress_prog.hex', 'w').write(''.join('%016x\n' % int.from_bytes(b[i:i+8], 'little') for i in range(0, len(b), 8)))"
    verilator --binary --timing -j ${BJ:-4} -O2 --unroll-count 256 --top-module tb_STRESS --Mdir $O -Wno-fatal -Wno-WIDTH -Wno-UNOPTFLAT \
        $SRC $TB > $O/build.log 2>&1 || { echo "run_stress: build failed (see $O/build.log)"; exit 1; }
    echo "$H" > $O/hash
fi
if [ -n "$SEEDS" ]; then
    fail=0
    for s in $SEEDS; do
        while [ "$(jobs -rp | wc -l)" -ge "${JOBS:-4}" ]; do wait -n; done
        ( cd $O && ./Vtb_STRESS +verilator+rand+reset+2 +seed=$s +ticks=$TICKS "$@" > seed$s.log 2>&1 ) &
    done
    wait
    for s in $SEEDS; do
        echo "seed $s: $(grep -E 'cycles: rounds|FAIL' $O/seed$s.log | head -2 | tr '\n' ' ') $(tail -1 $O/seed$s.log)"
        grep -q "\] PASS" $O/seed$s.log || fail=1
    done
    [ $fail = 0 ] && echo "run_stress: PASS" || echo "run_stress: FAIL"
else
    (cd $O && ./Vtb_STRESS +verilator+rand+reset+2 +ticks=$TICKS "$@") | tee $O/sim.log
    grep -q "\] PASS" $O/sim.log
fi
