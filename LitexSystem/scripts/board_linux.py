#---------------------------------------------------------------------------
# board_linux.py : what coremark_board.py, stress_board.py and board_shell.py share (P1 S5.4):
#                  the UART (uart_monitor.py's when it runs), the log, the BIOS, Linux's boot to a shell
#---------------------------------------------------------------------------
import glob, os, re, subprocess, sys, time, serial
MHZ    = 100
ANSI   = re.compile(rb"\x1b\[[0-9;?]*[A-Za-z]")
PROMPT = re.compile(rb"\n[^\n]*[#$] (\[ *\d+\.\d+\] [^\n]*\n)*$")       # the kernel's messages may follow it
LOGIN  = re.compile(rb"\n[^\n]*login: $")

def server():       # this VM, the TFTP server (its address comes from the router's DHCP)
    r = subprocess.run("ip -4 route get 1.1.1.1", shell=True, capture_output=True, text=True).stdout
    return re.search(r"src (\S+)", r).group(1)
def find_uart():
    if os.path.exists("/tmp/mmrisc4_uart"): return "/tmp/mmrisc4_uart"
    for t in sorted(glob.glob("/sys/class/tty/ttyUSB*")):
        usb = os.path.realpath(os.path.join(t, "device", "..", ".."))
        try:
            if open(os.path.join(usb, "product")).read().strip() == "FT232R USB UART": return "/dev/" + os.path.basename(t)
        except OSError: pass
    sys.exit("no FT232R (J13) on this VM")

class Board:
    def __init__(self, log):
        self.port = serial.Serial(find_uart(), 115200, timeout=0.05)
        time.sleep(0.7)     # what goes over the FT232R right after its opening is often lost on this VM
        self.log = open(log, "w"); self.results = []; self.server = server()
    def out(self, b):
        s = b.decode("latin-1"); sys.stdout.write(s); sys.stdout.flush(); self.log.write(s); self.log.flush()
    def note(self, s): self.out(("\n#### %s %s\n" % (time.strftime("%H:%M:%S"), s)).encode())
    def check(self, name, ok):
        self.results.append((name, bool(ok))); self.note(("PASS " if ok else "FAIL ") + name)
    def send(self, s): self.port.write(s.encode())
    def wait_for(self, pats, seconds, react=None, silent=None, on_silent=None):
        if isinstance(pats, (bytes, re.Pattern)): pats = [pats]
        buf = b""; end = time.time() + seconds; last = time.time()
        while time.time() < end:
            d = self.port.read(256)
            if d:
                self.out(d); buf += d; last = time.time()
                for k, v in list((react or {}).items()):
                    if k in buf: self.port.write(v); react.pop(k)
                plain = ANSI.sub(b"", buf).replace(b"\r", b"")
                for p in pats:
                    if (p.search(plain) if isinstance(p, re.Pattern) else p in plain): return p, plain
            elif silent and time.time() - last > silent:
                on_silent(); last = time.time()
        return None, ANSI.sub(b"", buf).replace(b"\r", b"")
    def sh(self, line, seconds=30):
        self.send(line + "\r")
        p, b = self.wait_for(PROMPT, seconds)
        if p is None: self.note("no prompt after: " + line)
        return b
    def to_bios(self):      # from the BIOS, or from a shell by reboot
        self.port.reset_input_buffer(); self.send("\x15\r")
        p, _ = self.wait_for([b"litex>"], 5)
        if p: return True
        self.send("\x15\rreboot\r")
        p, _ = self.wait_for(b"litex>", 180, react={b"Press Q or ESC": b"Q"})
        return p is not None
    def boot(self, what="sdcard"):      # from litex>; root logs in. "sdcard": BusyBox from the card; "auto": the
        # BIOS's own boot after a reset, no key pressed (the card's boot.json, Debian); else a json of the TFTP server
        if what == "sdcard": self.send("sdcardboot boot_initrd.json\r")
        elif what == "auto": self.send("reboot\r")
        else:
            for c in ("eth_dhcp", "eth_remote_ip " + self.server): self.send(c + "\r"); self.wait_for(b"litex>", 20)
            self.send("netboot " + what + "\r")
        p, b = self.wait_for([PROMPT, LOGIN, b"Kernel panic", b"litex>"], 600)
        if p is LOGIN: self.send("root\r"); p, _ = self.wait_for(PROMPT, 60)
        if p is PROMPT: time.sleep(3); self.port.reset_input_buffer()
        return p is PROMPT
    def dhcp(self):         # BusyBox's root: the address, waited for
        b = self.sh("ifconfig eth0 | grep 'inet addr' || udhcpc -i eth0 -n -q -s /usr/share/udhcpc/default.script; ifconfig eth0", 60)
        m = re.search(rb"inet addr:([0-9.]+)", b)
        return m.group(1).decode() if m else None
    def reboot(self):
        self.send("reboot\r")
        p, _ = self.wait_for(b"litex>", 180, react={b"Press Q or ESC": b"Q"})
        self.check("reboot back to the BIOS", p is not None)
    def end(self, title, lines=()):
        self.note("summary")
        for s in lines: self.out((s + "\n").encode())
        for n, ok in self.results: self.out(("  %s  %s\n" % ("PASS" if ok else "FAIL", n)).encode())
        ok = bool(self.results) and all(ok for _, ok in self.results)
        self.out(("%s : %s\n" % (title, "PASS" if ok else "FAIL")).encode())
        sys.exit(0 if ok else 1)
