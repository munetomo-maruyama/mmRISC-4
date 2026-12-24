#!/bin/bash
# run.sh : M4_SYS random test (Verilator, tb_M4_SYS.cpp)
#   ./run.sh [seed [steps]]
#   M4_RTL=<dir> CORE_RTL=<dir> OBJ=<dir>   other copies of RTL/CPU/M4, RTL/CPU/CORE; where to build
cd "$(dirname "$0")"
R=${M4_RTL:-$(cd ../../../RTL/CPU/M4 && pwd)}
C=${CORE_RTL:-$(cd ../../../RTL/CPU/CORE && pwd)}
O=${OBJ:-$PWD/obj_dir}
rm -rf $O; mkdir -p $O
verilator --cc --exe --build -O2 -j 4 -Wno-fatal -Wno-WIDTH --x-assign unique --x-initial unique --Mdir $O \
    --top-module M4_SYS $R/M4_PKG/M4_PKG.sv $C/CORE_CSR/CORE_CSR.sv $R/M4_PMP/M4_PMP.sv $R/M4_SYS/M4_SYS.sv $PWD/tb_M4_SYS.cpp \
    -CFLAGS "-O2 -std=c++17" > $O/build.log 2>&1
[ -x $O/VM4_SYS ] || { cat $O/build.log; exit 1; }
$O/VM4_SYS ${1:-1} ${2:-400000}
