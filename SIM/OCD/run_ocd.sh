#!/bin/bash
#---------------------------------------------------------------------------
# run_ocd.sh : OpenOCD with M4_CPU and its debug logic (P1 S3.4) -> results.txt
#
#   ./run_ocd.sh          build tb_OCD, run it with OpenOCD (test_ocd.tcl), and beside it again with
#                         authentication on (AUTH=1); PASS when both pass
#   ./run_ocd.sh build    the build alone
#   ./run_ocd.sh top      the same through RTL/CPU/TOP's CPU_TOP (P1 S5: its arbiter between the DM's memory
#                         accesses and the DMA port, its buses) -> results_top.txt; "top build": the build
#   OPENOCD=<path>        OpenOCD (riscv-openocd; default: openocd)
#   PORT=<n>              remote_bitbang's port (44853; the second run's is the next one)
#
# Logs in obj: build.log, sim0.log / openocd0.log, sim1.log / openocd1.log (authentication on).
#   M4_RTL=<dir> OBJ=<dir> OUT=<file>: another copy of RTL/CPU/M4 (../M4_CORE/dbg/mutate_dbg.py)
#---------------------------------------------------------------------------
cd "$(dirname "$0")"
HERE=$(pwd)
R=${M4_RTL:-$(cd ../../RTL/CPU/M4 && pwd)}; C=$(cd ../../RTL/CPU/CORE && pwd); D=$(cd ../../RTL/CPU/DBG && pwd)
OPENOCD=${OPENOCD:-openocd}
PORT=${PORT:-44853}
VIA=""
if [ "$1" = top ]; then
    VIA="+define+VIA_CPU_TOP $(cd ../../RTL/CPU/TOP && pwd)/CPU_TOP.sv"; OBJ=${OBJ:-$HERE/obj_top}; OUT=${OUT:-results_top.txt}; shift
fi
O=${OBJ:-$HERE/obj}
rm -rf $O; mkdir -p $O
verilator --binary --timing -j ${BJ:-8} -O2 --top-module tb_OCD --Mdir $O -Wno-fatal -Wno-WIDTH -Wno-UNOPTFLAT --unroll-count 256 \
    $R/M4_PKG/M4_PKG.sv $C/*/*.sv $(ls $R/*/*.sv | grep -v "M4_PKG\|M4_VLANE") $D/*/*.sv $VIA \
    $HERE/tb_OCD.sv $HERE/jtag_rbb.cpp > $O/build.log 2>&1
[ -x $O/Vtb_OCD ] || { echo "run_ocd: build failed (see $O/build.log)"; exit 1; }
[ "$1" = build ] && exit 0
one() {
    $O/Vtb_OCD +port=$((PORT + $1)) +auth=$1 > $O/sim$1.log 2>&1 &
    local sim=$!
    sleep 2
    AUTH=$1 IMAGE=$O/image$1.bin timeout 600 $OPENOCD -f openocd_sim.cfg -c "remote_bitbang port $((PORT + $1)); gdb_port disabled; tcl_port disabled; telnet_port disabled" -f test_ocd.tcl > $O/openocd$1.log 2>&1
    kill $sim 2>/dev/null; wait $sim 2>/dev/null
    local n="authentication $([ $1 = 1 ] && echo on || echo off)"
    if grep -q "OPENOCD TEST RESULT : PASS" $O/openocd$1.log; then echo "run_ocd: $n: PASS ($(grep -c '\[ OK \]' $O/openocd$1.log) checks)"
    else echo "run_ocd: $n: FAIL (see $O/openocd$1.log)"; fi
}
(one 0 & one 1 & wait) | sort > ${OUT:-results.txt}
cat ${OUT:-results.txt}
[ $(grep -c ": PASS" ${OUT:-results.txt}) = 2 ]
