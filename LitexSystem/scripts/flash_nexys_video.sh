#!/bin/bash
#---------------------------------------------------------------------------
# flash_nexys_video.sh : write a bitstream to the Nexys Video's Quad-SPI
#                        flash (S25FL256S, "s25fl256xxxxxx0") over J12 from
#                        this Linux VM with openFPGALoader, so that the FPGA
#                        loads it at power-on (mmRISC-3's LitexSystem/docs/BRINGUP.md 69)
#
#   ./LitexSystem/scripts/flash_nexys_video.sh [bitstream] [backup]
#       (default LitexSystem/build/gateware/digilent_nexys_video.bit;
#        backup: a file to dump the flash's first 16 MiB into first)
#
# openFPGALoader loads its SPI-over-JTAG bridge into the FPGA (the running
# design is lost), erases and writes the flash from address 0, reads it back
# (--verify), then resets the FPGA, which then loads the flash's bitstream
# when the mode jumper JP4 is on QSPI (Reference Manual 2.2). Erasing,
# writing and reading back 9.3 MiB take about 22 minutes, the dump 7.
# The bitstream must be made for this flash: build's sets SPI_BUSWIDTH 4
# (Quad-SPI; the board ships with the flash's quad bit set) and leaves the
# configuration clock at its default, so the FPGA reads the 9.3 MiB in
# several seconds at power-on.
# J12 is found as in program_nexys_video.sh (by its product name and USB
# bus / device numbers). program_nexys_video.sh still loads a bitstream into
# the FPGA alone (volatile) for trying one without touching the flash.
#---------------------------------------------------------------------------
set -e
HERE=$(cd "$(dirname "$0")" && pwd)
LITEX_SYSTEM=$(dirname "$HERE")
BIT=${1:-$LITEX_SYSTEM/build/gateware/digilent_nexys_video.bit}
BAK=${2:-}
[ -f "$BIT" ] || { echo "no bitstream: $BIT"; exit 1; }
BUSDEV=""
for d in /sys/bus/usb/devices/*; do
    [ "$(cat "$d/idVendor" 2>/dev/null)" = 0403 ] && [ "$(cat "$d/idProduct" 2>/dev/null)" = 6010 ] &&
    [ "$(cat "$d/product" 2>/dev/null)" = "Digilent USB Device" ] && BUSDEV="$(cat "$d/busnum"):$(cat "$d/devnum")"
done
[ -n "$BUSDEV" ] || { echo "J12 (Digilent USB Device, 0403:6010) is not connected to this VM (Parallels: Devices > USB)"; exit 1; }
echo "flash_nexys_video.sh: $BIT ($(md5sum < "$BIT" | cut -c1-32))"
if [ -n "$BAK" ]; then
    echo "flash_nexys_video.sh: the flash's first 16 MiB to $BAK first"
    openFPGALoader -b nexysVideo --busdev-num "$BUSDEV" --dump-flash --file-size 16777216 "$BAK"
fi
openFPGALoader -b nexysVideo --busdev-num "$BUSDEV" -f --verify "$BIT"
echo "flash_nexys_video.sh: written and verified; the FPGA now loads it at power-on (JP4 on QSPI)"
