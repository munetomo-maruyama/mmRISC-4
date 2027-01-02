#!/bin/bash
#---------------------------------------------------------------------------
# build_soc.sh : the LiteX SoC around mmRISC-4 on the Nexys Video (P1 S5,
#                Plan/P1.md 8.34), from mmRISC-3's: LiteX's own target (through
#                nexys_video_target.py), the CPU cpu/mmrisc4 (RTL/CPU/TOP's
#                CPU_TOP), 512 MiB of DDR3 at DDR3-800, the microSD card (J3),
#                Ethernet (RGMII, RTL8211E) with DHCP, the UART (J13), the debug
#                port on Pmod JA
#
#   ./LitexSystem/scripts/build_soc.sh [extra litex arguments]
#
# Settings (the environment's):
#   SYS_CLK    LiteX's clock and the CPU's, 100e6
#   CPU_CLK    a clock of its own for the CPU, its buses crossed in core.py (for
#              a bitstream that misses 100 MHz; the device tree must follow:
#              build_linux.sh's CPU_CLK). Not set: one clock, no crossings
#   REMOTE_IP  the TFTP server, 192.168.0.42 (or eth_remote_ip at the prompt)
#   SYNTH_DIR, OPT_DIR, PLACE_DIR, ROUTE_DIR  Vivado's directives; the default is
#              what FPGA/VIVADO/M4_OOC's runs of the CPU alone met 100 MHz with,
#              but for the placement: Explore (soc7, Plan/P2.md 8.8). If it misses,
#              place_soc.bat tries others without synthesizing again
#
# What comes out, in LitexSystem/build/ (not in git):
#   gateware/digilent_nexys_video.v / .xdc / .tcl  the SoC and its Vivado script
#   gateware/build_nexys_video.bat                 the Windows side's run
#   software/bios/bios.bin, csr.json, csr.csv      the BIOS and the map
#
# The map: SRAM 0x7000_0000, CSRs 0x1200_0000, the Ethernet buffers 0x3000_0000,
# main RAM 0x8000_0000, the BIOS's ROM 0xc000_0000 (core.py says why there).
# --with-sdcard: the PHY without LiteSDCard's card reset (nexys_video_target.py),
# its registers in the I/O blocks, its DMA on the CPU's DMA bus, coherent.
# --cpu-jtag pmoda: SW3 cJTAG, SW2 authentication, LD0-LD3 its status, LD4-LD7
# the LED chaser. --l2-size 0: no L2 of LiteX's (the CPU has its own).
# The LiteX workspace and its environment are mmRISC-2's; LiteX finds
# --cpu-type mmrisc4 by running from LitexSystem/cpu.
#---------------------------------------------------------------------------
set -e
HERE=$(cd "$(dirname "$0")" && pwd)
LITEX_SYSTEM=$(dirname "$HERE")
REPO=$(dirname "$LITEX_SYSTEM")
LITEX_HOME=${LITEX_HOME:-$(cd "$REPO/../mmRISC-2/LitexRocket" 2>/dev/null && pwd)}
LITEX_WS="$LITEX_HOME/litex_ws"
VENV="$LITEX_HOME/.venv"
BUILD=${BUILD:-$LITEX_SYSTEM/build}

[ -d "$VENV" ]     || { echo "no venv at $VENV (mmRISC-2/LitexSystem/scripts/setup_litex.sh)"; exit 1; }
[ -d "$LITEX_WS" ] || { echo "no LiteX workspace at $LITEX_WS"; exit 1; }
source "$VENV/bin/activate"
export PATH=/opt/riscv/bin:$PATH

cd "$LITEX_SYSTEM/cpu"
python3 "$HERE/nexys_video_target.py" \
    --build --no-compile-gateware \
    --cpu-type mmrisc4 \
    --sys-clk-freq "${SYS_CLK:-100e6}" \
    ${CPU_CLK:+--cpu-clk-freq "$CPU_CLK"} \
    --with-sdcard \
    --with-ethernet --eth-dhcp \
    --remote-ip "${REMOTE_IP:-192.168.0.42}" \
    --cpu-jtag pmoda \
    --l2-size 0 \
    --vivado-synth-directive "${SYNTH_DIR:-default}" \
    --vivado-opt-directive "${OPT_DIR:-default}" \
    --vivado-place-directive "${PLACE_DIR:-Explore}" \
    --vivado-post-place-phys-opt-directive AggressiveExplore \
    --vivado-route-directive "${ROUTE_DIR:-AggressiveExplore}" \
    --vivado-post-route-phys-opt-directive AggressiveExplore \
    --output-dir "$BUILD" \
    "$@"

G="$BUILD/gateware"
TCL="$G/digilent_nexys_video.tcl"
# Vivado runs on the other VM: every absolute path (this repository, LiteX's workspace) made relative to the gateware directory
if [ -f "$TCL" ]; then
    python3 - "$TCL" "$REPO" "$LITEX_HOME" <<'PY'
import sys, os
tcl = sys.argv[1]
gw  = os.path.dirname(os.path.realpath(tcl))
text = open(tcl).read()
for root in sorted({os.path.realpath(p) for p in sys.argv[2:]}, key=len, reverse=True):
    n = text.count(root)
    text = text.replace(root, os.path.relpath(root, gw))
    print(f"  {n} absolute paths under {root} made relative")
open(tcl, "w").write(text)
PY
fi
XDC="$G/digilent_nexys_video.xdc"
if [ -f "$XDC" ] && grep -q "sdcard_clk" "$XDC" && ! grep -q "IOB TRUE.*sdcard" "$XDC"; then
    # (a newline first: LiteX's XDC ends without one)
    cat >> "$XDC" <<'EOF2'

# SD card PHY registers in the I/O blocks (build_soc.sh)
set_property IOB TRUE [get_ports {sdcard_clk sdcard_cmd {sdcard_data[*]}}]
EOF2
    echo "  SD card registers put in the I/O blocks"
fi
cp "$HERE/build_nexys_video.bat" "$HERE/place_soc.bat" "$HERE/place_soc.tcl" "$HERE/program_nexys_video.bat" "$HERE/program_nexys_video.tcl" "$G/"
echo ""
echo "SoC built in $BUILD"
echo "  next (Windows VM): gateware\\build_nexys_video.bat"
