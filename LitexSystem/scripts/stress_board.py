#!/usr/bin/env python3
#---------------------------------------------------------------------------
# stress_board.py : the long stress test under Linux on the board, from this VM over J13's UART
#                   (P1's gate, S5.4; from mmRISC-3's)
#
#   python3 LitexSystem/scripts/stress_board.py [minutes [log [sd|nosd]]]      (default 120, stress_board.log, sd)
#   BOOT=<json of the TFTP server>: that BusyBox instead of the card's own
#
# Run with the LiteX workspace's Python (pyserial). BusyBox in its initramfs from the SD card, its DHCP lease, then:
#   telnetd -l /bin/sh   a shell over the network, to look in if the console goes silent
#   /mnt/sd              the card's second partition (ext4), for the SD worker's files, stress.mm4/ (removed at the
#                        end); with nosd the card is not written: the SD worker's files are in RAM
#   stress.sh            software/linux/stress.sh, on the TFTP server as mm4/stress.sh: three workers at once, each checking its data:
#                        net (Image, 15 MB, by TFTP, md5), sd (2 MB of random data written, synced, the page cache
#                        dropped, read back, md5), mem (64 MB in /tmp, md5); a line every 10 minutes
# After 15 minutes without a character from the console the board is looked into by telnet. At the end the counts,
# /proc/interrupts, reboot to litex>. Prints STRESS BOARD RESULT : PASS / FAIL.
#---------------------------------------------------------------------------
import hashlib, os, re, socket, sys, time
from board_linux import Board, PROMPT
HERE = os.path.dirname(os.path.abspath(__file__))
MINUTES = int(sys.argv[1]) if len(sys.argv) > 1 else 120
CARD    = (sys.argv[3] if len(sys.argv) > 3 else "sd") == "sd"
B = Board(sys.argv[2] if len(sys.argv) > 2 else "stress_board.log")
ip, silences = None, 0
def telnet_look():
    global silences
    silences += 1
    B.note("console silent for 15 minutes: looking in by telnet (%d)" % silences)
    try:
        s = socket.create_connection((ip, 23), timeout=10); s.settimeout(1.0); time.sleep(1)
        s.sendall(b"echo TELNET-OK; tail -5 /root/stress.log; uptime; cat /proc/interrupts; dmesg | tail -15\r\n")
        got = b""; t = time.time()
        while time.time() - t < 8:
            try: d = s.recv(4096)
            except socket.timeout: continue
            if not d: break
            got += d
        s.close()
        B.out(b"---- telnet ----\n" + bytes(c for c in got if c < 0xf0).replace(b"\r", b"") + b"\n---- end ----\n")
    except OSError as e: B.out(("---- telnet failed: %s ----\n" % e).encode())

B.note("start, %d minutes, the SD worker %s" % (MINUTES, "on the card" if CARD else "in RAM"))
B.check("BIOS at litex>", B.to_bios())
up = B.boot(os.environ.get("BOOT", "sdcard"))
B.check("Linux to the shell", up)
if up:
    ip = B.dhcp(); B.check("DHCP", ip is not None)
    B.sh("telnetd -l /bin/sh && echo telnetd started")
    where = "/tmp/stress.sd"
    if CARD:
        b = B.sh("mkdir -p /mnt/sd && mount -t ext4 /dev/mmcblk0p2 /mnt/sd && df /mnt/sd", 120)
        ok = re.search(rb"\n/dev/mmcblk0p2\s+\d+", b) is not None       # df's line, not the echo
        B.check("the card's second partition mounted", ok)
        if ok: where = "/mnt/sd/stress.mm4"
    b = B.sh("tftp -g -r mm4/stress.sh -l /root/stress.sh %s && md5sum /root/stress.sh" % B.server, 60)
    B.check("stress.sh fetched, md5 right", hashlib.md5(open(os.path.join(HERE, "../software/linux/stress.sh"), "rb").read()).hexdigest().encode() in b)
    t0 = time.time()
    B.send("STRESS_SD=%s sh /root/stress.sh %s %d\r" % (where, B.server, MINUTES))
    # stress.sh may first wait up to 10 minutes for the random generator
    p, b = B.wait_for([b"=== PASS ===", b"=== FAILED", b"Kernel panic"], MINUTES * 60 + 1800, silent=900, on_silent=telnet_look)
    B.send("\r"); B.wait_for(PROMPT, 120)     # the first prompt may have been read with the PASS line
    B.note("stress.sh ended after %.1f minutes" % ((time.time() - t0) / 60))
    res = re.findall(rb"^(net|sd |mem) (\d+) (\d+) (\d+)\s*$", b, re.M)
    B.check("stress.sh PASS: " + ", ".join("%s %s of %s" % (w.decode().strip(), ok.decode(), i.decode()) for w, i, ok, _ in res),
            p == b"=== PASS ===" and len(res) == 3 and all(ng == b"0" and int(i) > 0 for _, i, _, ng in res))
    if CARD:        # the SD worker's 2 MB a round must have come back from the card, not from the page cache
        m = re.search(rb"=== read from the SD card: (\d+) MiB", b); r = int(m.group(1)) if m else 0
        n = sum(int(i) for w, i, _, _ in res if w == b"sd ")
        B.check("read from the card: %d MiB for %d rounds of 2 MiB" % (r, n), n > 0 and r >= 2 * n)
    B.check("the console stayed alive (no silence of 15 minutes)", silences == 0)
    B.sh("grep -c ' OK' /root/stress.log; grep -c ' NG' /root/stress.log; tail -3 /root/stress.log; uptime; cat /proc/interrupts; dmesg | tail", 60)
    if where.startswith("/mnt"): B.sh("rmdir /mnt/sd/stress.mm4; sync; umount /mnt/sd; sync", 300)
    B.reboot()
B.end("STRESS BOARD RESULT")
