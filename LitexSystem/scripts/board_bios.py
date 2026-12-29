#!/usr/bin/env python3
#---------------------------------------------------------------------------
# board_bios.py : the BIOS on the board over J13's UART (P1 S5)
#
#   python3 LitexSystem/scripts/board_bios.py [--program] [log]
#
# Run with the LiteX workspace's Python (pyserial). With --program it loads the bitstream first
# (program_nexys_video.sh, J12) and reads the BIOS's start from its first character; without it, it reboots the
# BIOS from its prompt. Then: the CPU's name, the ROM's CRC, the DDR3's calibration and memory test,
# the prompt; a memory test of 16 MB, the memory's speed, the SD card's initialization, the
# Ethernet's link, DHCP and a ping of this VM (these only reported: they need a card and a cable).
# BOARD BIOS RESULT : PASS / FAIL at the end.
#---------------------------------------------------------------------------
import glob, os, re, subprocess, sys, time, serial
HERE = os.path.dirname(os.path.abspath(__file__))
ANSI = re.compile(r"\x1b\[[0-9;]*m")
args = [a for a in sys.argv[1:] if a != "--program"]
def find_uart():
    if os.path.exists("/tmp/mmrisc4_uart"): return "/tmp/mmrisc4_uart"     # uart_monitor.py shares the port
    for tty in sorted(glob.glob("/sys/class/tty/ttyUSB*")):
        usb = os.path.realpath(os.path.join(tty, "device", "..", ".."))
        try:
            if open(os.path.join(usb, "product")).read().strip() == "FT232R USB UART":
                return "/dev/" + os.path.basename(tty)
        except OSError:
            pass
    sys.exit("no FT232R (J13) on this VM")
port = serial.Serial(find_uart(), 115200, timeout=0.05)
time.sleep(0.7)     # what goes over the FT232R right after its opening is often lost on this VM
log = open(args[0] if args else "board_bios.log", "w")
bad = 0
def out(s): sys.stdout.write(s); sys.stdout.flush(); log.write(s); log.flush()
def wait(pat, seconds, react=None):
    buf, end = "", time.time() + seconds
    while time.time() < end:
        d = port.read(512).decode("latin-1")
        if d:
            out(d); buf += d
            if react and react[0] in buf: port.write(react[1]); react = None
            if pat in ANSI.sub("", buf): return ANSI.sub("", buf)
    return ANSI.sub("", buf) + "<TIMEOUT>"
def check(name, ok):
    global bad
    out("\n#### %s %s\n" % ("PASS" if ok else "FAIL", name)); bad += not ok
def note(name, ok): out("\n#### %s %s\n" % ("ok  " if ok else "NOT ", name))
def cmd(line, seconds=10):
    port.write(line.encode() + b"\r"); time.sleep(0.2)
    return wait("litex>", seconds)

port.reset_input_buffer()
if "--program" in sys.argv:
    p = subprocess.Popen([HERE + "/program_nexys_video.sh"], stdout=subprocess.DEVNULL)
else:
    port.write(b"\x15\rreboot\r"); p = None
b = wait("litex>", 180, ("Press Q or ESC", b"Q"))
if p and p.wait() != 0: check("the bitstream loaded", False)
check("the CPU's name", "mmRISC-4" in b)
check("the BIOS's CRC", "BIOS CRC passed" in b)
check("the DDR3's memory test", "Memtest OK" in b)
check("the prompt", "<TIMEOUT>" not in b)
if "<TIMEOUT>" not in b:
    b = cmd("mem_test 0x81000000 0x1000000", 120); check("mem_test, 16 MB", "Memtest OK" in b)
    b = cmd("mem_speed 0x81000000 0x1000000", 60); check("mem_speed", "Read speed" in b)
    # without a card sdcard_init tries for some 17 minutes (1000 times the command's 1 s)
    b = cmd("sdcard_detect", 5)
    if "SDCard inserted" in b:
        b = cmd("sdcard_init", 20);                note("the SD card", "Initialize SDCard: OK" in b)
    else: note("the SD card (none in the slot: sdcard_init not run)", False)
    # register 1 of the Ethernet PHY, bit 2: the link (latched low: read twice)
    cmd("mdio_read 0 1", 5); b = cmd("mdio_read 0 1", 5)
    m = re.search(r"0x01 0x([0-9a-f]{4})", b)
    if m and int(m.group(1), 16) & 4:
        b = cmd("eth_dhcp", 30);                   note("DHCP", "Local IP" in b and "no offer" not in b)
        me = subprocess.run("ip -4 route get 1.1.1.1", shell=True, capture_output=True, text=True).stdout
        me = re.search(r"src (\S+)", me)           # this VM's address (it changes with the router's DHCP)
        if me: b = cmd("ping " + me.group(1), 20); note("ping of this VM", "bytes from" in b)
    else: note("Ethernet (no link, is the cable in? DHCP and ping not run)", False)
out("\nBOARD BIOS RESULT : %s\n" % ("FAIL" if bad else "PASS"))
sys.exit(bad != 0)
