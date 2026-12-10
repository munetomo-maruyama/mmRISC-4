#!/bin/bash
#---------------------------------------------------------------------------
# run_xc7.sh : one P0 harness of mmRISC-4 through openXC7 (yosys +
#              nextpnr-xilinx), the counterpart of ../../VIVADO/M4_OOC
#
#   ./run_xc7.sh [top [period_ns [NAME=value ...]]]   default XC7_SCHED 8.0
#   SEED=n ./run_xc7.sh ...                           nextpnr's placement seed (default 1)
#
# The SystemVerilog is read by yosys's slang frontend (read_slang), or with
# FE=sv2v converted by sv2v first (yosys's own reader takes only part of
# SystemVerilog; the sv2v route gave 12 times Vivado's LUTs on M4_SCHED,
# 2026-12-07). STOP=synth: synthesis only. Output in
# output/<top>_T<period>[_<generics>][_sv2v][_S<seed>]/:
#   top.v (sv2v), synth.log, top.json, pnr.log, routed.json, top.fasm,
#   timing.txt (nextpnr's critical paths), summary.txt
# Tools: ~/tools/openxc7 (build.sh there), sv2v ~/RISCV/sv2v/bin.
#---------------------------------------------------------------------------
set -e
cd "$(dirname "$0")"
X=$HOME/tools/openxc7
SV2V=${SV2V:-$HOME/RISCV/sv2v/bin/sv2v}
TOP=${1:-XC7_SCHED}; PER=${2:-8.0}; SEED=${SEED:-1}
shift 2 2>/dev/null || shift $#
FREQ=$(python3 -c "print(1000.0/$PER)")
TAG=${TOP}_T${PER}
FE=${FE:-slang}
CHP=""; GSL=""
for g in "$@"; do TAG=${TAG}_${g/=/}; CHP="$CHP chparam -set ${g%%=*} ${g#*=} $TOP;"; GSL="$GSL -G $g"; done
[ "$FE" = sv2v ] && TAG=${TAG}_sv2v
[ "$SEED" != 1 ] && TAG=${TAG}_S${SEED}
O=output/$TAG; mkdir -p $O
RTL=../../../RTL/CPU/M4

t0=$(date +%s)
if [ "$FE" = sv2v ]; then
  $SV2V $RTL/M4_PKG/M4_PKG.sv $RTL/../CORE/*/*.sv $(ls $RTL/*/*.sv | grep -v M4_PKG) ../../OOC_RTL/*.sv > $O/top.v
  READ="read_verilog $O/top.v;$CHP"
else
  # the RTL's assertions become $check cells, which nextpnr cannot place
  READ="read_slang $RTL/M4_PKG/M4_PKG.sv $RTL/../CORE/*/*.sv $(ls $RTL/*/*.sv | grep -v M4_PKG | tr '\n' ' ') ../../OOC_RTL/*.sv --top $TOP $GSL; chformal -remove;"
fi
$X/bin/yosys -q -l $O/synth.log -p "$READ synth_xilinx -flatten -abc9 -arch xc7 -top $TOP; tee -o $O/stat.txt stat; write_json $O/top.json"
t1=$(date +%s)
if [ "${STOP:-}" = synth ]; then grep -E "^ +[0-9]+ +(LUT|FD|CARRY|MUXF|RAM|DSP)" $O/stat.txt; echo "synthesis $((t1-t0)) s"; exit 0; fi
$X/bin/nextpnr-xilinx --chipdb $X/chipdb/xc7a200tsbg484-1.bin --xdc nexys_video_ooc.xdc \
    --json $O/top.json --write $O/routed.json --fasm $O/top.fasm \
    --freq $FREQ --seed $SEED --timing-allow-fail --log $O/pnr.log > /dev/null 2>&1 || true
t2=$(date +%s)
{
  echo "top $TOP $*  frontend $FE  period $PER ns (target $FREQ MHz)  seed $SEED  openXC7 (yosys + nextpnr-xilinx), xc7a200tsbg484-1"
  echo "time: synthesis $((t1-t0)) s, place and route $((t2-t1)) s"
  grep -E "Max frequency for clock" $O/pnr.log | tail -2
  echo "--- yosys cells"
  grep -E "LUT[1-6]|FD[CPRS]E|RAM|CARRY4|MUXF[78]|DSP48|RAMB" $O/stat.txt | sed 's/^ *//' | sort | uniq
  echo "--- nextpnr utilization"
  sed -n '/Device utilisation/,/^Info: Placed/p' $O/pnr.log | grep -E "SLICE_LUTX|SLICE_FFX|CARRY4|RAMB|DSP|BUFG" | sed 's/^Info: *//'
} > $O/summary.txt
# the critical path report
sed -n '/Critical path report for clock/,/^Info: Max frequency/p' $O/pnr.log > $O/timing.txt || true
cat $O/summary.txt
