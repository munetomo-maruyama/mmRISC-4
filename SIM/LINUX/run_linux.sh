#!/bin/bash
#---------------------------------------------------------------------------
# run_linux.sh : work/linux.elf (./build.sh) on M4_CPU in lock-step with Spike, to the poweroff (P1 S3.5)
#
#   ./run_linux.sh         three runs at the same time (about an hour) -> results.txt, work/run_*.log:
#                          a  L2 512 KB, memory 0 to 40 cycles late, seed 1
#                          b  L2 512 KB, 0 to 10 cycles late, seed 2
#                          c  L2 16 KB, no delay, seed 3
#   ./run_linux.sh spike   on Spike alone -> work/spike.log
# Built before: ../M4_CORE/build_core.sh cpu, and cpu16 (../M4_CORE/run_cpu.sh). The benches are copied,
# so that they can be built again while this runs.
#---------------------------------------------------------------------------
cd "$(dirname "$0")"
[ -f work/linux.elf ] || { echo "run_linux: no work/linux.elf (./build.sh)"; exit 1; }
if [ "$1" = spike ]; then
    S=${SPIKE:-$HOME/RISCV/toolchain/spike-install}
    LD_LIBRARY_PATH=$S/lib timeout 600 $S/bin/spike -p1 -m0x80000000:0x4000000 --pmpregions=8 --pmpgranularity=4096 \
        --isa=rv64imafdc_zfa_zfh_zcb_zcmop_zimop_zicboz_zicntr_zicond_zicsr_zifencei_zihintntl_zihintpause_zihpm_zba_zbb_zbc_zbs_smcntrpmf_sscofpmf_sstc \
        work/linux.elf < /dev/null > work/spike.log 2>&1
    r=$?; tail -3 work/spike.log; echo "spike: exit $r"; exit $r
fi
B=../M4_CORE/obj/cpu/VM4_CPU; B2=../M4_CORE/obj/cpu16/VM4_CPU
../M4_CORE/fresh.sh $B $B2 || exit 1
cp $B work/bench512; cp $B2 work/bench16; cd work
run() { # name, bench, seed, -mwait
    ./$2 +verilator+rand+reset+2 -v -console -progress 5000000 -hang 3000000 -max 1000000000 -seed $3 -mwait $4 linux.elf > run_$1.log 2>&1
}
run a bench512 1 40 & run b bench512 2 10 & run c bench16 3 0 & wait
f=0
{ for x in a b c; do
      echo "$x: $(grep -a '^linux.elf  *\(PASS\|FAIL\)' run_$x.log || { echo 'no result'; })"
      grep -a '^    traps\|^    cycles with' run_$x.log
  done; } > ../results.txt
for x in a b c; do grep -aq '^linux.elf  *PASS  exit 0' run_$x.log && grep -aq '^# L1 done' run_$x.log && grep -aq '^FPT PASS' run_$x.log || { echo "run_linux: $x FAILED (work/run_$x.log)"; f=1; }; done
cat ../results.txt; [ $f = 0 ] && echo "run_linux: PASS"
exit $f
