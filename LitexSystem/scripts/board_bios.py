#!/usr/bin/env python3
#---------------------------------------------------------------------------
# board_bios.py : the BIOS on the board over J13's UART (P1 S5)
#
#   python3 LitexSystem/scripts/board_bios.py [--program] [log]
#
# Run with the LiteX workspace's Python (pyserial). With --program it loads the bitstream first
# (program_nexys_video.sh, J12) and reads the BIOS's start from its first character; without it, it reboots the
# BIOS from its prompt. Then: the CPU's name, the ROM's CRC, the DDR3's calibration and memory test,
# the prompt; a memory test of 16 MB, the memory's speed, the SD card's initialization, DHCP
# and a ping of the server (these two only reported: they need a card and a network).
# BOARD BIOS RESULT : PASS / FAIL at the end.
#---------------------------------------------------------------------------
import glob, os, re, subprocess, sys, time, serial
HERE = os.path.dirname(os.path.abspath(__file__))
ANSI = re.compile(r"\x1b\[[0-9;]*m")
args = [a for a in sys.argv[1:] if a != "--program"]
def find_uart():
    for tty in sorted(glob.glob("/sys/class/tty/ttyUSB*")):
        usb = os.path.realpath(os.path.join(tty, "device", "..", ".."))
        try:
            if open(os.path.join(usb, "product")).read().strip() == "FT232R USB UART":
                return "/dev/" + os.path.basename(tty)
        except OSError:
            pass
    sys.exit("no FT232R (J13) on this VM")
port = serial.Serial(find_uart(), 115200, timeout=0.05)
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
    b = cmd("sdcard_init", 20);                    note("the SD card", "rror" not in b and "ail" not in b and "<TIMEOUT>" not in b)
    b = cmd("eth_dhcp", 30);                       note("DHCP", "Local IP" in b)
    b = cmd("ping 192.168.0.42", 20);              note("ping", "bytes from" in b)
out("\nBOARD BIOS RESULT : %s\n" % ("FAIL" if bad else "PASS"))
sys.exit(bad != 0)
