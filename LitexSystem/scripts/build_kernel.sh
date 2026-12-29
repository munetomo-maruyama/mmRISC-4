#!/bin/bash
#---------------------------------------------------------------------------
# build_kernel.sh : mmRISC-4's kernel for the board (P1 8.36), about 3 minutes
#
#   ./LitexSystem/scripts/build_kernel.sh [tree]      (default ~/mmlitex_build/linux_mm4)
#
# litex-hub/linux 4929f78c (7.2.0-rc2) with mmRISC-2's software/boot/linux.config and two changes that
# make the SD card about 20 times faster:
#   CONFIG_HIGH_RES_TIMERS=y                the driver's waits of 5 us last 5 us, not until the next 10 ms tick
#   software/linux/litex_mmc_64k.patch      64 KB a request, not 4 KB
# The tree is made from LINUX's commit if it is not there; build_linux.sh takes its Image.
#   LINUX    a clone with the commit (default ~/mmlitex_build/linux; only read)
#   MMRISC2  mmRISC-2's repository (default ../mmRISC-2 beside this one)
#---------------------------------------------------------------------------
set -e
LITEX_SYSTEM=$(cd "$(dirname "$0")/.." && pwd)
MMRISC2=${MMRISC2:-$(cd "$LITEX_SYSTEM/../../mmRISC-2" && pwd)}
LINUX=${LINUX:-$HOME/mmlitex_build/linux}
TREE=${1:-$HOME/mmlitex_build/linux_mm4}
export PATH=/opt/riscv/bin:$PATH ARCH=riscv CROSS_COMPILE=riscv64-unknown-linux-gnu-
if [ ! -e "$TREE" ]; then
    mkdir -p "$TREE"
    git -C "$LINUX" archive 4929f78c004ecab9b68bb41018a3d11749dcea62 | tar x -C "$TREE"
    patch -p1 -d "$TREE" < "$LITEX_SYSTEM/software/linux/litex_mmc_64k.patch"
fi
cd "$TREE"
grep -q SD_MAX_REQ_SIZE drivers/mmc/host/litex_mmc.c || { echo "$TREE is there without the patch"; exit 1; }
cp "$MMRISC2/LitexSystem/software/boot/linux.config" .config
./scripts/config -e HIGH_RES_TIMERS
make -s olddefconfig
make -j"$(nproc)" Image | tail -3
ls -l arch/riscv/boot/Image; md5sum arch/riscv/boot/Image
