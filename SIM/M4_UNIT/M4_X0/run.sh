#!/bin/bash
# M4_X0 with M4_MDU and M4_MUL32: the FPGA's form of the multiplier, then the ASIC's
cd "$(dirname "$0")"
R=${M4_RTL:-../../../RTL/CPU/M4}
rc=0
for d in fpga asic; do
  D=; [ $d = asic ] && D=-DM4_ASIC
  verilator --binary --timing --assert -Wno-fatal -Wno-lint -Wno-style $D --top-module tb_M4_X0 -Mdir obj_dir_$d -o tb \
    $R/M4_PKG/M4_PKG.sv $R/M4_MUL32/M4_MUL32.sv $R/M4_MDU/M4_MDU.sv $R/M4_X0/M4_X0.sv tb_M4_X0.sv > obj_dir_$d.log 2>&1 \
    || { echo "$d: build failed"; tail -20 obj_dir_$d.log; exit 1; }
  echo -n "$d: "; ./obj_dir_$d/tb | grep -v finish | tee obj_dir_$d.out; grep -q PASS obj_dir_$d.out || rc=1
  rm -f obj_dir_$d.out
done
exit $rc
