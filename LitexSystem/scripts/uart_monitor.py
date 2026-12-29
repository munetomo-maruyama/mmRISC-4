#!/usr/bin/env python3
#---------------------------------------------------------------------------
# uart_monitor.py : the board's UART (J13) live on a terminal, shared with the scripts (P1 S5.3)
#
#   python3 LitexSystem/scripts/uart_monitor.py [log]        (Ctrl-C ends it)
#
# Run with the LiteX workspace's Python (pyserial). It keeps the port open and passes everything on to a
# pseudo terminal, /tmp/mmrisc4_uart, which board_bios.py and linux_check.py use while it is there. On the screen:
# what the board sends as it is, what is sent to the board as a yellow >>> line. The log gets both, with the time.
#---------------------------------------------------------------------------
import glob, os, pty, select, signal, sys, time, tty, serial
LINK = "/tmp/mmrisc4_uart"
def find_uart():
    for t in sorted(glob.glob("/sys/class/tty/ttyUSB*")):
        usb = os.path.realpath(os.path.join(t, "device", "..", ".."))
        try:
            if open(os.path.join(usb, "product")).read().strip() == "FT232R USB UART": return "/dev/" + os.path.basename(t)
        except OSError: pass
    return None
def running():   # another monitor: its pseudo terminal's number may since have gone to someone else, so ask for the process
    for p in glob.glob("/proc/[0-9]*/cmdline"):
        try: c = open(p, "rb").read().split(b"\0")
        except OSError: continue
        if int(p.split("/")[2]) != os.getpid() and b"python" in c[0] and any(x.endswith(b"uart_monitor.py") for x in c[1:3]): return True
    return False
if running(): sys.exit("another monitor is running")
for n in (signal.SIGHUP, signal.SIGTERM): signal.signal(n, lambda *_: sys.exit(0))      # the tab closed: LINK goes too
master, slave = pty.openpty()            # the slave stays open here, so the master never sees a hangup
tty.setraw(slave)
os.set_blocking(master, False)
if os.path.islink(LINK): os.unlink(LINK)
os.symlink(os.ttyname(slave), LINK)
log = open(sys.argv[1], "ab", buffering=0) if len(sys.argv) > 1 else None
port = None
def show(b): os.write(1, b)
def tell(s): show(("\r\n\x1b[36m--- %s %s\x1b[0m\r\n" % (time.strftime("%H:%M:%S"), s)).encode())
def note(d, b):
    if log: log.write(("%s %s %r\n" % (time.strftime("%H:%M:%S"), d, b)).encode())
tell("UART monitor. Board: white, sent to the board: yellow >>>")
try:
    while True:
        if port is None:
            dev = find_uart()
            if dev is None: time.sleep(0.5); continue
            try: port = serial.Serial(dev, 115200, timeout=0)
            except (OSError, serial.SerialException): time.sleep(0.5); continue
            tell("connected to " + dev)
        r, _, _ = select.select([port.fileno(), master], [], [], 1)
        try:
            if port.fileno() in r:
                b = port.read(4096)
                show(b); note("<", b)
                try: os.write(master, b)
                except BlockingIOError: pass      # nobody reads: the screen has it
            if master in r:
                b = os.read(master, 4096); port.write(b); note(">", b)
                t = b.replace(b"\x15", b"").replace(b"\r", b"").decode("latin-1")
                show(("\r\n\x1b[33m>>> %s\x1b[0m\r\n" % (t if t else "(Enter)")).encode())
        except (OSError, serial.SerialException):
            tell("the UART is gone (board off, or unplugged)"); port = None
except KeyboardInterrupt:
    pass
finally:
    if os.path.islink(LINK): os.unlink(LINK)
    print()
