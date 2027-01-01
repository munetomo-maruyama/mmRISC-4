#!/bin/bash
#---------------------------------------------------------------------------
# build_core.sh : the core's bench (tb_core.cpp on M4_CORE)
#
#   ./build_core.sh             -> obj/core/VM4_CORE
#   ./build_core.sh cpu         -> obj/cpu/VM4_CPU: the core with its miss handlers and the L2
#                               (S2.2); L2=<bytes> a smaller L2 (default 512 KB), L2W=<ways>
#   NVL=<lanes>                 the vector unit's lanes (P2 V1.3; default 2, 0: no vectors)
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
C=${CORE_RTL:-$(cd ../../RTL/CPU/CORE && pwd)}
S=${SPIKE:-$HOME/RISCV/toolchain/spike-install}
T=M4_CORE; D=core; X=
[ "$1" = cpu ] && { T=M4_CPU; D=cpu; X="-GL2_SIZE=${L2:-524288} -GL2_WAYS=${L2W:-8}"; DEF=-DM4_CPU; }
V=${NVL:-2}; X="$X -GNVL=$V"; DEF="$DEF -DM4_NVL=$V"
O=${OBJ:-$HERE/obj/$D}
rm -rf $O; mkdir -p $O
verilator --cc --exe --build -O2 -j 8 -Wno-fatal --unroll-count 256 -Wno-WIDTH -Wno-UNOPTFLAT --x-assign unique --x-initial unique --Mdir $O \
    --top-module $T $X +define+M4_TRACE ${VDEF} \
    $R/M4_PKG/M4_PKG.sv $C/CORE_DECOMP/CORE_DECOMP.sv $C/CORE_DEC/CORE_DEC.sv \
    $R/M4_FETCH/M4_FETCH.sv $R/M4_DECODE/M4_DECODE.sv $R/M4_RENAME/M4_RENAME.sv $R/M4_ROB/M4_ROB.sv \
    $R/M4_SCHED/M4_SCHED.sv $R/M4_ALU/M4_ALU.sv $R/M4_EXU/M4_EXU.sv $R/M4_MUL32/M4_MUL32.sv $R/M4_MDU/M4_MDU.sv $R/M4_X0/M4_X0.sv $R/M4_LDP/M4_LDP.sv $R/M4_SER/M4_SER.sv $R/M4_TRAIN/M4_TRAIN.sv $C/CORE_CSR/CORE_CSR.sv $R/M4_PMP/M4_PMP.sv $R/M4_PMU/M4_PMU.sv $R/M4_SYS/M4_SYS.sv $R/M4_DBG/M4_DBG.sv $R/M4_LZC/M4_LZC.sv $R/M4_INC/M4_INC.sv $R/M4_FMUL/M4_FMUL.sv $R/M4_FMA/M4_FMA.sv $R/M4_FMSC/M4_FMSC.sv $R/M4_FDS/M4_FDS.sv $R/M4_FPU/M4_FPU.sv $R/M4_FPC/M4_FPC.sv $R/M4_VLANE/M4_VLANE.sv $R/M4_VSEQ/M4_VSEQ.sv $R/M4_VPERM/M4_VPERM.sv $R/M4_VELS/M4_VELS.sv $R/M4_VU/M4_VU.sv $R/M4_VAG/M4_VAG.sv $R/M4_VLSU/M4_VLSU.sv $R/M4_VFE/M4_VFE.sv $R/M4_CORE/M4_CORE.sv \
    $([ $T = M4_CPU ] && ls $R/M4_IMISS/M4_IMISS.sv $R/M4_DMISS/M4_DMISS.sv $R/M4_L2/M4_L2.sv $R/M4_MMU/M4_MMU.sv $R/M4_UC/M4_UC.sv $R/M4_DBM/M4_DBM.sv $R/M4_CLINT/M4_CLINT.sv $R/M4_PLIC/M4_PLIC.sv $R/M4_MMIO/M4_MMIO.sv $R/M4_CPU/M4_CPU.sv) \
    $HERE/tb_core.cpp $HERE/bench.cc $HERE/lockstep.cc \
    -CFLAGS "$DEF -O2 -std=c++17 -I$HERE -I$S/include -I$S/include/riscv -I$S/include/softfloat -I$S/include/fesvr -Wno-c++20-extensions" \
    -LDFLAGS "-L$S/lib -lriscv -lsoftfloat -ldisasm -lfesvr -Wl,-rpath,$S/lib -lpthread -ldl" > $O/build.log 2>&1
# (Verilator 5.020 sometimes aborts after the link, "attempted to destroy locked Thread Pool": the executable is what counts)
[ -x $O/V$T ] || { echo "build_core: failed (see $O/build.log)"; exit 1; }
