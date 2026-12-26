#!/bin/bash
#---------------------------------------------------------------------------
# build.sh : the Linux image of the simulation bench (P1 S3.5; from mmRISC-3's SIM/LINUX)
#
#   ./build.sh        -> work/linux.elf (and work/linux.dtb, work/initrd.cpio.gz)
#
# One ELF that SIM/M4_CORE's tb_core (M4_CPU, in lock-step with Spike) and Spike itself load as a test:
#   0x8000_0000  OpenSBI fw_jump (generic, FW_PIC=n: tohost / fromhost are absolute) with bench.dts
#                built in; it copies the tree to 0x8240_0000 for Linux
#   0x8020_0000  the kernel: mmRISC-2's (litex-hub/linux 7.2.0-rc2) and its board's configuration, with
#                the SBI console added. CONFIG_FPU stays on: the kernel leaves the FPU alone when the
#                device tree names no F and D
#   0x8200_0000  the initramfs: BusyBox built here for rv64imac / lp64 (static; the toolchain's C library
#                of that ABI), since the core has no FPU until S4; then overlay/ (inittab runs l1.sh: an
#                interactive ash on a few commands, then poweroff, HTIF's exit)
# Checked: no F or D instruction in BusyBox.
#
# The sources, outside this repository:
#   MMRISC2  mmRISC-2's repository (its kernel source, OpenSBI 3593a5f with its patches, linux.config)
#   BBSRC    BusyBox 1.36.1's source, BBCONF its configuration (mmRISC-2's)
#   BUILD    the build directories (about 400 MB: local disk)
#---------------------------------------------------------------------------
set -e
cd "$(dirname "$0")"
H=$(pwd); W=$H/work; mkdir -p $W
MMRISC2=${MMRISC2:-$(cd $H/../../.. && pwd)/mmRISC-2}
LINUX=${LINUX:-$MMRISC2/LitexRocket/software/linux}
OPENSBI=${OPENSBI:-$MMRISC2/LitexRocket/software/opensbi}
BBSRC=${BBSRC:-$HOME/mmlitex_build/busybox-1.36.1}
BBCONF=${BBCONF:-$HOME/mmlitex_build/busybox-1.36.1-rv64gc.config}
BUILD=${BUILD:-$HOME/mmrisc4_linux}
X=/opt/riscv/bin/riscv64-unknown-linux-gnu-
E=/opt/riscv/bin/riscv64-unknown-elf-
KB=$BUILD/kbuild; BB=$BUILD/busybox
mkdir -p $KB

# ---- the kernel
{ cat $MMRISC2/LitexSystem/software/boot/linux.config
  echo CONFIG_NONPORTABLE=y; echo CONFIG_HVC_RISCV_SBI=y; echo CONFIG_SERIAL_EARLYCON_RISCV_SBI=y; } > $W/kernel.config
if ! cmp -s $W/kernel.config $KB/.config.in; then
    cp $W/kernel.config $KB/.config; make -C $LINUX O=$KB ARCH=riscv CROSS_COMPILE=$X olddefconfig > $W/kernel.log 2>&1
    cp $W/kernel.config $KB/.config.in
fi
echo "== the kernel"
make -C $LINUX O=$KB ARCH=riscv CROSS_COMPILE=$X -j$(nproc) Image >> $W/kernel.log 2>&1 || { tail -20 $W/kernel.log; exit 1; }
cp $KB/arch/riscv/boot/Image $W/Image

# ---- BusyBox without F and D
echo "== BusyBox"
M="-march=rv64imac_zicsr_zifencei_zba_zbb_zbs -mabi=lp64"
if [ ! -x $BB/busybox ]; then
    rm -rf $BB; cp -r $BBSRC $BB; make -C $BB mrproper > $W/busybox.log 2>&1
    sed -e "s|^CONFIG_CROSS_COMPILER_PREFIX=.*|CONFIG_CROSS_COMPILER_PREFIX=\"$X\"|" \
        -e "s|^CONFIG_EXTRA_CFLAGS=.*|CONFIG_EXTRA_CFLAGS=\"$M\"|" -e "s|^CONFIG_EXTRA_LDFLAGS=.*|CONFIG_EXTRA_LDFLAGS=\"$M\"|" $BBCONF > $BB/.config
    (yes "" | make -C $BB oldconfig) >> $W/busybox.log 2>&1 || true
    make -C $BB -j$(nproc) busybox >> $W/busybox.log 2>&1 || { tail -20 $W/busybox.log; exit 1; }
fi
n=$(${X}objdump -d $BB/busybox | grep -cP '\t(c\.)?f(l|s)[wd](sp)?\t|\tf[a-z]+\.[sd]|\tf(cvt|mv|sgnj|class)|\t(fr|fs)(csr|rm|flags)' || true)
[ "$n" = 0 ] || { echo "BusyBox has $n F or D instructions"; exit 1; }

# ---- the initramfs
echo "== the initramfs"
gcc -O2 -o $W/gen_init_cpio $LINUX/usr/gen_init_cpio.c
{ for d in bin sbin dev etc proc sys tmp usr usr/bin usr/sbin; do echo "dir /$d 755 0 0"; done
  echo "dir /root 700 0 0"
  echo "nod /dev/console 600 0 0 c 5 1"
  echo "file /bin/busybox $BB/busybox 755 0 0"
  echo "slink /bin/sh busybox 777 0 0"
  echo "slink /init bin/busybox 777 0 0"
  echo "file /etc/inittab $H/overlay/inittab 644 0 0"
  echo "file /root/l1.sh $H/overlay/l1.sh 755 0 0"; } > $W/initrd.txt
$W/gen_init_cpio $W/initrd.txt | gzip -9n > $W/initrd.cpio.gz

# ---- the device tree: the initramfs's end
end=$(printf '0x%x' $(( 0x82000000 + $(stat -c %s $W/initrd.cpio.gz) )))
[ $((end)) -le $((0x82400000)) ] || { echo "the initramfs runs into the tree at 0x8240_0000"; exit 1; }
sed "s/<INITRD_END>/<$end>/" $H/bench.dts > $W/linux.dts
dtc -q -I dts -O dtb -o $W/linux.dtb $W/linux.dts

# ---- OpenSBI: a copy with mmRISC-2's patches, linked at 0x8000_0000
echo "== OpenSBI"
rm -rf $W/opensbi; cp -r $OPENSBI $W/opensbi; rm -rf $W/opensbi/build
for p in $MMRISC2/LitexSystem/software/boot/opensbi_patches/*.patch; do patch -s -p1 -d $W/opensbi < $p; done
make -C $W/opensbi -j$(nproc) PLATFORM=generic CROSS_COMPILE=$X FW_PIC=n FW_TEXT_START=0x80000000 \
    PLATFORM_RISCV_ISA=rv64imac_zicsr_zifencei PLATFORM_RISCV_ABI=lp64 \
    FW_FDT_PATH=$W/linux.dtb FW_JUMP_ADDR=0x80200000 FW_JUMP_FDT_ADDR=0x82400000 > $W/opensbi.log 2>&1 || { tail -20 $W/opensbi.log; exit 1; }
F=$W/opensbi/build/platform/generic/firmware
th=$(${E}nm $F/fw_jump.elf | awk '$3 == "tohost" { print "0x" $1 }')
fh=$(${E}nm $F/fw_jump.elf | awk '$3 == "fromhost" { print "0x" $1 }')
[ -n "$th" ] && [ -n "$fh" ] || { echo "OpenSBI has no tohost / fromhost"; exit 1; }
cp $F/fw_jump.bin $W/fw_jump.bin; cp $F/fw_jump.elf $W/fw_jump.elf

# ---- one ELF
cat > $W/image.S <<EOF
    .section .sbi, "ax"
    .incbin "$W/fw_jump.bin"
    .section .kernel, "ax"
    .incbin "$W/Image"
    .section .initrd, "a"
    .incbin "$W/initrd.cpio.gz"
EOF
cat > $W/image.ld <<EOF
OUTPUT_ARCH(riscv)
ENTRY(_start)
PHDRS { sbi PT_LOAD; kernel PT_LOAD; initrd PT_LOAD; }
SECTIONS {
    . = 0x80000000; .sbi    : { _start = .; *(.sbi) } :sbi
    . = 0x80200000; .kernel : { *(.kernel) } :kernel
    . = 0x82000000; .initrd : { *(.initrd) } :initrd
}
EOF
${E}as -march=rv64gc -o $W/image.o $W/image.S
${E}ld -T $W/image.ld --defsym=tohost=$th --defsym=fromhost=$fh -o $W/linux.elf $W/image.o
echo "work/linux.elf: OpenSBI $(stat -c %s $W/fw_jump.bin), kernel $(stat -c %s $W/Image), initramfs $(stat -c %s $W/initrd.cpio.gz) bytes; tohost $th, fromhost $fh"
