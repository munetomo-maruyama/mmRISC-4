#!/usr/bin/env python3
#---------------------------------------------------------------------------
# linux_check.py : Linux on the board, from this VM over J13's UART
#                  (P1 S5.3; from mmRISC-3's)
#
#   python3 LitexSystem/scripts/linux_check.py [log [what]]
#   what: mm4/mm4linux.json     (default) by TFTP, the root in an initramfs
#         mm4/mm4linux_sd.json  the kernel by TFTP, the root on the SD card's second partition
#         sdcard                all from the card: the BIOS's sdcardboot of its boot_initrd.json
#         memory                already in the memory (jtag_load.tcl): the BIOS's boot 0x80000000
#
# Run with the LiteX workspace's Python (pyserial), minicom closed. From
# litex> (reached by reboot / Q at the serial boot, or CPU RESET if asked):
# eth_dhcp and netboot <json> (or sdcardboot), then OpenSBI's banner, Linux's
# boot to BusyBox's shell, and on it: uname, /proc/cpuinfo, free, the
# interrupts, the network (udhcpc's address, ping the TFTP server), the SD
# card (its partitions, the first one mounted read-only and listed), the
# kernel's messages about the LiteX devices; then reboot (LiteX's SoC
# controller) and Q at the serial boot, so the BIOS is left at litex>.
# Prints LINUX CHECK RESULT : PASS / FAIL.
#---------------------------------------------------------------------------
import glob, os, re, subprocess, sys, time, serial

ANSI = re.compile(rb"\x1b\[[0-9;?]*[A-Za-z]")
LOG  = sys.argv[1] if len(sys.argv) > 1 else "linux_check.log"
JSON = sys.argv[2] if len(sys.argv) > 2 else "mm4/mm4linux.json"
# this VM, the TFTP server (its address comes from the router's DHCP)
SERVER = subprocess.run("ip -4 route get 1.1.1.1", shell=True, capture_output=True, text=True).stdout
SERVER = re.search(r"src (\S+)", SERVER).group(1)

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
log = open(LOG, "w")
results = []
def out(b):
    s = b.decode("latin-1"); sys.stdout.write(s); sys.stdout.flush(); log.write(s); log.flush()
def note(s):
    out(("\n#### " + s + "\n").encode())
def wait_for(pats, seconds, react=None):
    if isinstance(pats, (bytes, re.Pattern)): pats = [pats]
    buf = b""; end = time.time() + seconds
    while time.time() < end:
        d = port.read(256)
        if d:
            out(d); buf += d
            if react:
                for k, v in list(react.items()):
                    if k in buf:
                        port.write(v); react.pop(k)
            plain = ANSI.sub(b"", buf)
            for p in pats:
                if (p.search(plain) if isinstance(p, re.Pattern) else p in plain):
                    return p, plain
    return None, ANSI.sub(b"", buf)
def check(name, ok):
    results.append((name, ok)); note(("PASS " if ok else "FAIL ") + name)

PROMPT = re.compile(rb"\n[^\n]*[#$] $")          # BusyBox ash: "/ # " or "~ # "
def sh(line, seconds=20):
    port.write(line.encode() + b"\r")
    p, b = wait_for(PROMPT, seconds)
    return b

def to_bios():
    port.reset_input_buffer(); port.write(b"\x15\r")
    p, _ = wait_for([b"litex>"], 5)
    if p: return True
    if JSON == "memory" and not results:        # a reboot's memory test would write over what was loaded
        note("no answer from the BIOS"); sys.exit(1)
    port.write(b"\x15\rreboot\r")
    p, _ = wait_for(b"litex>", 40, react={b"Press Q or ESC": b"Q"})
    if p: return True
    note("press CPU RESET on the board (60 s)")
    p, _ = wait_for(b"litex>", 60, react={b"Press Q or ESC": b"Q"})
    return p is not None

note("start"); check("BIOS at litex>", to_bios())
t0 = time.time()
if JSON == "sdcard":
    port.write(b"sdcardboot boot_initrd.json\r")
elif JSON == "memory":
    port.write(b"boot 0x80000000\r")
else:
    port.write(b"eth_dhcp\r"); wait_for(b"litex>", 20)
    port.write(("eth_remote_ip " + SERVER + "\r").encode()); wait_for(b"litex>", 5)
    port.write(("netboot " + JSON + "\r").encode())
# one wait for the whole boot (a wait per message would read past the next one)
p, b = wait_for([PROMPT, b"Kernel panic", b"litex>"], 900)
check("the BIOS loads " + JSON + " and lifts off", b"Liftoff!" in b or b"Executing booted program" in b)
check("OpenSBI's banner", b"OpenSBI v" in b)
check("Linux starts", b"Linux version" in b)
check("BusyBox's shell (%.0f s from the boot command)" % (time.time() - t0), p is PROMPT)
if p is PROMPT:
    time.sleep(3); port.reset_input_buffer()
    b = sh("uname -a");                   check("uname: riscv64", b"riscv64" in b)
    b = sh("cat /proc/cpuinfo");          check("cpuinfo: rv64 with the extensions, sv39", b"rv64imafdc" in b and b"sv39" in b)
    b = sh("free");                       check("free: about 512 MiB", re.search(rb"Mem:\s+(4[6-9]\d|5[01]\d)\d{3}\s", b) is not None)
    sh("cat /proc/interrupts")
    sh("dmesg | grep -i -E 'litex|liteeth|mmc|liteuart|clocksource|sbi|riscv:' | head -40")
    sh("sleep 5; ifconfig eth0", 30)
    b = sh("ping " + SERVER, 30);        check("ping the TFTP server", b"is alive" in b)   # this BusyBox's ping has no -c
    b = sh("ls /dev/mmcblk*"); card = b"mmcblk0p1" in b and b"No such" not in b
    if not card and JSON != "sdcard": note("NOT TESTED the SD card (none seen)")
    else:
        b = sh("ls -l /dev/mmcblk*");         check("the SD card's block devices", b"mmcblk0" in b)
        b = sh("mkdir -p /mnt; mount -o ro /dev/mmcblk0p1 /mnt && ls -l /mnt && md5sum /mnt/*.json /mnt/Image /mnt/fw_jump*.bin /mnt/initrd.cpio.gz 2>/dev/null; umount /mnt", 60)
        check("the card's first partition mounted and read", b"boot.json" in b)
    # where the root is comes from the kernel's command line (the tree in
    # fw_jump: build_linux.sh), not from how the files were loaded
    on_card = b"root=/dev/mmcblk0p2" in sh("cat /proc/cmdline")
    b = sh("cat /proc/mounts")
    if on_card:
        check("the root on the card's second partition (ext4, rw)",
              re.search(rb"(/dev/root|/dev/mmcblk0p2) / ext4 rw", b) is not None)
    else:
        check("the root in the initramfs", re.search(rb"rootfs / rootfs rw", b) is not None)
        # what the card's root partition holds (not checked)
        if card: sh("mount -o ro /dev/mmcblk0p2 /mnt && ls /mnt && ls /mnt/bin | head -5 && cat /mnt/etc/inittab | head -3; umount /mnt", 60)
    b = sh("echo mmrisc4 > /root/written && sync && cat /root/written && rm /root/written")
    check("a file written and read back on the root", b.count(b"mmrisc4") >= 2)
    port.write(b"reboot\r")
    p, b = wait_for(b"litex>", 90, react={b"Press Q or ESC": b"Q"})
    check("reboot back to the BIOS", p is not None)
else:
    to_bios()

note("summary")
for n, ok in results: out(("  %s  %s\n" % ("PASS" if ok else "FAIL", n)).encode())
out(("LINUX CHECK RESULT : %s\n" % ("PASS" if all(ok for _, ok in results) else "FAIL")).encode())
