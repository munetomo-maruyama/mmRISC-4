#!/bin/bash
#---------------------------------------------------------------------------
# build_linux.sh : Linux for mmRISC-4 on the Nexys Video (P1 S5, from
#                  mmRISC-3's), into <out>/
#
#   ./LitexSystem/scripts/build_linux.sh [out]     (default LitexSystem/build/linux)
#
# What comes out:
#   fw_jump.bin          OpenSBI (generic, fw_jump) with software/boot/
#                        mmrisc4_nexys.dts built in: the root on the SD
#                        card's second partition (ext4, BusyBox)
#   fw_jump_initrd.bin   the same with the root in an initramfs at
#                        0x8200_0000 (rdinit=/init): no card needed
#   Image                build_kernel.sh's (litex-hub/linux 4929f78c, 7.2.0-rc2,
#                        with a fast SD card); run that first
#   initrd.cpio.gz       mmRISC-2's BusyBox (initrd_bb) with mmRISC-2's
#                        software/rootfs on top (inittab: the mounts, DHCP on
#                        eth0, a shell on the console; the udhcpc script)
#   boot.json            for the SD card's first partition: Image, fw_jump.bin
#   mm4linux.json        for `netboot mm4linux.json`: mm4/initrd.cpio.gz,
#                        mm4/Image, mm4/fw_jump_initrd.bin (the files in the
#                        TFTP server's mm4/)
#   mm4linux_sd.json     for `netboot mm4linux_sd.json`: mm4/Image,
#                        mm4/fw_jump.bin (the kernel by TFTP, the root on the
#                        card)
#   sdcard_initrd/       the card's first partition with the root in an
#                        initramfs: Image, fw_jump_initrd.bin, initrd.cpio.gz,
#                        boot.json (the Mac alone can write it: FAT only)
#   sdcard_ext4/         the card's first partition with the root on its
#                        second partition: Image, fw_jump.bin, boot.json
#   sdcard_debian/       what turns a card of sdcard_initrd/ into one that
#                        boots its second partition (Debian 13): fw_jump.bin, boot.json (sdcard_ext4's) and
#                        boot_initrd.json (sdcard_initrd's boot.json, to go
#                        back by copying it over boot.json)
# The BIOS jumps to the last file of a JSON (fw_jump at 0x8000_0000); OpenSBI
# copies its tree to 0x8240_0000 and jumps to 0x8020_0000, as mmRISC-2's.
#
#   CPU_CLK  the CPU's clock in Hz (default 100000000): the tree's timebase
#   MMRISC2  mmRISC-2's repository (default ../mmRISC-2 beside this one)
#   OPENSBI  OpenSBI's source (default mmRISC-2's LitexRocket/software/opensbi,
#            3593a5f; mmRISC-2's opensbi_patches applied to a copy)
#   KERNEL   the kernel's Image (default ~/mmlitex_build/linux_mm4's; mmRISC-2's
#            software/boot/Image works too, with a slow SD card)
#   INITRD   the BusyBox initramfs (default ~/mmlitex_build/initrd_bb)
#---------------------------------------------------------------------------
set -e
HERE=$(cd "$(dirname "$0")" && pwd)
LITEX_SYSTEM=$(dirname "$HERE")
REPO=$(dirname "$LITEX_SYSTEM")
MMRISC2=${MMRISC2:-$(cd "$REPO/../mmRISC-2" && pwd)}
OPENSBI=${OPENSBI:-$MMRISC2/LitexRocket/software/opensbi}
INITRD=${INITRD:-$HOME/mmlitex_build/initrd_bb}
KERNEL=${KERNEL:-$HOME/mmlitex_build/linux_mm4/arch/riscv/boot/Image}
OUT=${1:-$LITEX_SYSTEM/build/linux}
DTS=$LITEX_SYSTEM/software/boot/mmrisc4_nexys.dts
CPU_CLK=${CPU_CLK:-100000000}
ROOTFS=$MMRISC2/LitexSystem/software/rootfs
export PATH=/opt/riscv/bin:$PATH
X=riscv64-unknown-linux-gnu-
command -v ${X}gcc > /dev/null || { echo "no ${X}gcc"; exit 1; }
for f in "$OPENSBI/Makefile" "$INITRD" "$KERNEL" "$ROOTFS/etc/inittab"; do
    [ -e "$f" ] || { echo "missing: $f"; exit 1; }
done
mkdir -p "$OUT"
W=$(mktemp -d); trap 'rm -rf "$W"' EXIT

echo "== the kernel: $KERNEL"
cp "$KERNEL" "$OUT/Image"

echo "== the initramfs: BusyBox and mmRISC-2's rootfs files"
mkdir -p "$W/ov"
cp -a "$ROOTFS/." "$W/ov/"
( cd "$W/ov" && find . | LC_ALL=C sort | cpio -o -H newc -R 0:0 --quiet ) | gzip -9n > "$W/ov.cpio.gz"
cat "$INITRD" "$W/ov.cpio.gz" > "$OUT/initrd.cpio.gz"
INITRD_END=$(printf '0x%x' $(( 0x82000000 + $(stat -c %s "$OUT/initrd.cpio.gz") )))
[ $(( INITRD_END )) -le $(( 0x82400000 )) ] || { echo "the initramfs runs into the tree at 0x8240_0000"; exit 1; }

echo "== the device trees"
sed -e "s/timebase-frequency = <[0-9]*>/timebase-frequency = <$CPU_CLK>/; /cpu@0 {/,/compatible/s/clock-frequency = <[0-9]*>/clock-frequency = <$CPU_CLK>/" "$DTS" > "$W/sd.dts"
sed -e 's|bootargs = ".*";|bootargs = "console=liteuart0 earlycon=liteuart,0x12004800 swiotlb=noforce rdinit=/init";\n\t\tlinux,initrd-start = <0x82000000>;\n\t\tlinux,initrd-end = <'"$INITRD_END"'>;|' "$W/sd.dts" > "$W/initrd.dts"
grep -q "linux,initrd-end = <$INITRD_END>" "$W/initrd.dts" || { echo "the initrd tree was not made"; exit 1; }
for v in sd initrd; do
    dtc -q -I dts -O dtb -o "$W/$v.dtb" "$W/$v.dts"
    cp "$W/$v.dts" "$OUT/mmrisc4_nexys_$v.dts"
done

echo "== OpenSBI"
cp -r "$OPENSBI" "$W/opensbi"; rm -rf "$W/opensbi/build"
for p in "$MMRISC2"/LitexSystem/software/boot/opensbi_patches/*.patch; do patch -s -p1 -d "$W/opensbi" < "$p"; done
for v in sd initrd; do
    rm -rf "$W/opensbi/build"
    make -C "$W/opensbi" -j"$(nproc)" PLATFORM=generic CROSS_COMPILE=$X \
        FW_FDT_PATH="$W/$v.dtb" FW_JUMP_FDT_ADDR=0x82400000 > "$W/opensbi_$v.log" 2>&1 ||
        { tail -20 "$W/opensbi_$v.log"; exit 1; }
    n=fw_jump.bin; [ $v = initrd ] && n=fw_jump_initrd.bin
    cp "$W/opensbi/build/platform/generic/firmware/fw_jump.bin" "$OUT/$n"
done

echo "== the JSONs"
printf '{\n    "Image":       "0x80200000",\n    "fw_jump.bin": "0x80000000"\n}\n' > "$OUT/boot.json"
printf '{\n    "mm4/initrd.cpio.gz":     "0x82000000",\n    "mm4/Image":              "0x80200000",\n    "mm4/fw_jump_initrd.bin": "0x80000000"\n}\n' > "$OUT/mm4linux.json"
printf '{\n    "mm4/Image":       "0x80200000",\n    "mm4/fw_jump.bin": "0x80000000"\n}\n' > "$OUT/mm4linux_sd.json"

echo "== the SD card's first partition, two ways (copy one directory's files into its root, from the Mac)"
mkdir -p "$OUT/sdcard_initrd" "$OUT/sdcard_ext4"
cp "$OUT/Image" "$OUT/fw_jump_initrd.bin" "$OUT/initrd.cpio.gz" "$OUT/sdcard_initrd/"
printf '{\n    "initrd.cpio.gz":     "0x82000000",\n    "Image":              "0x80200000",\n    "fw_jump_initrd.bin": "0x80000000"\n}\n' > "$OUT/sdcard_initrd/boot.json"
cp "$OUT/Image" "$OUT/fw_jump.bin" "$OUT/boot.json" "$OUT/sdcard_ext4/"
mkdir -p "$OUT/sdcard_debian"
cp "$OUT/fw_jump.bin" "$OUT/boot.json" "$OUT/sdcard_debian/"
cp "$OUT/sdcard_initrd/boot.json" "$OUT/sdcard_debian/boot_initrd.json"

( cd "$OUT" && ls -l Image fw_jump.bin fw_jump_initrd.bin initrd.cpio.gz *.json && md5sum Image fw_jump.bin fw_jump_initrd.bin initrd.cpio.gz )
echo "initramfs 0x82000000-$INITRD_END"
