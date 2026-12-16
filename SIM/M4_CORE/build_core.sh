#!/bin/bash
#---------------------------------------------------------------------------
# build_core.sh : the core's bench (tb_core.cpp on M4_CORE)
#
#   ./build_core.sh             -> obj/core/VM4_CORE
#   M4_RTL=<dir> OBJ=<dir>      another copy of RTL/CPU/M4 and where to build
#   VDEF=+define+M4_RANDTAB    TAGE's tables start random (branches predicted both ways at first)
#                               (the bug injection)
#
# Verilator from scratch every time (the shared folder keeps file times to
# one second); what has no reset starts random (--x-initial unique; tb_core
# sets Verilator's random reset).
#---------------------------------------------------------------------------
cd "$(dirname "$0")"
HERE=$(pwd)
R=${M4_RTL:-$(cd ../../RTL/CPU/M4 && pwd)}
C=$(cd ../../RTL/CPU/CORE && pwd)
S=${SPIKE:-$HOME/RISCV/toolchain/spike-install}
O=${OBJ:-$HERE/obj/core}
rm -rf $O; mkdir -p $O
verilator --cc --exe --build -O2 -j 8 -Wno-fatal -Wno-WIDTH -Wno-UNOPTFLAT --x-assign unique --x-initial unique --Mdir $O \
    --top-module M4_CORE +define+M4_TRACE ${VDEF} \
    $R/M4_PKG/M4_PKG.sv $C/CORE_DECOMP/CORE_DECOMP.sv $C/CORE_DEC/CORE_DEC.sv \
    $R/M4_FETCH/M4_FETCH.sv $R/M4_DECODE/M4_DECODE.sv $R/M4_RENAME/M4_RENAME.sv $R/M4_ROB/M4_ROB.sv \
    $R/M4_SCHED/M4_SCHED.sv $R/M4_ALU/M4_ALU.sv $R/M4_EXU/M4_EXU.sv $R/M4_MDU/M4_MDU.sv $R/M4_X0/M4_X0.sv $R/M4_LDP/M4_LDP.sv $R/M4_CORE/M4_CORE.sv \
    $HERE/tb_core.cpp $HERE/bench.cc $HERE/lockstep.cc \
    -CFLAGS "-O2 -std=c++17 -I$HERE -I$S/include -I$S/include/riscv -I$S/include/softfloat -I$S/include/fesvr -Wno-c++20-extensions" \
    -LDFLAGS "-L$S/lib -lriscv -lsoftfloat -ldisasm -lfesvr -Wl,-rpath,$S/lib -lpthread -ldl" > $O/build.log 2>&1
# (Verilator 5.020 sometimes aborts after the link, "attempted to destroy locked Thread Pool": the executable is what counts)
[ -x $O/VM4_CORE ] || { echo "build_core: failed (see $O/build.log)"; exit 1; }
