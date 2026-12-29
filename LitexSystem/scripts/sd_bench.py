#!/usr/bin/env python3
#---------------------------------------------------------------------------
# sd_bench.py : the SD card's speed under Linux on the board, from this VM over J13's UART (P1 S5.5)
#
#   python3 LitexSystem/scripts/sd_bench.py [log [what [MB]]]
#   what: sdcard (default: the card's own boot_initrd.json) or a json of the TFTP server (mm4/...), a BusyBox initramfs
#
# Run with the LiteX workspace's Python (pyserial). Page cache dropped before each read: MB (default 8) read from the
# second partition in 1 MB and in 4 KB pieces; the kernel's Image on the first partition read, its md5 compared;
# MB of random data written to the second partition (ext4, sdbench.mm4, removed at the end), synced, read back, md5.
#---------------------------------------------------------------------------
import hashlib, os, re, sys
from board_linux import Board
HERE = os.path.dirname(os.path.abspath(__file__))
B = Board(sys.argv[1] if len(sys.argv) > 1 else "sd_bench.log")
WHAT = sys.argv[2] if len(sys.argv) > 2 else "sdcard"
MB = int(sys.argv[3]) if len(sys.argv) > 3 else 8
IMAGE = hashlib.md5(open(os.path.join(HERE, "../build/linux/sdcard_initrd/Image"), "rb").read()).hexdigest().encode()
rows = []
def timed(name, cmd, mb):
    b = B.sh("sync; echo 3 > /proc/sys/vm/drop_caches; time sh -c '%s'" % cmd, 300)
    m = re.search(rb"real\s+(\d+)m\s*([0-9.]+)s", b); s = int(m.group(1)) * 60 + float(m.group(2)) if m else 0
    u = re.search(rb"sys\s+(\d+)m\s*([0-9.]+)s", b); u = int(u.group(1)) * 60 + float(u.group(2)) if u else 0
    rows.append("%-34s %6.1f MB in %6.2f s : %6.2f MB/s (sys %.2f s)" % (name, mb, s, mb / s if s else 0, u)); return b
B.check("BIOS at litex>", B.to_bios())
up = B.boot(WHAT); B.check("Linux to the shell: " + WHAT, up)
if up:
    B.sh("uname -a; dmesg | grep -i -E 'mmc|hrtimer|high res'; cat /sys/kernel/debug/mmc0/ios; cat /sys/block/mmcblk0/queue/max_sectors_kb; grep -i resolution /proc/timer_list | head -2")
    B.sh("mkdir -p /mnt/p1 /mnt/p2; mount -o ro /dev/mmcblk0p1 /mnt/p1; mount -t ext4 /dev/mmcblk0p2 /mnt/p2; df /mnt/p1 /mnt/p2", 60)
    B.sh("echo 4 > /proc/sys/vm/drop_caches")      # no "drop_caches: 3" on the console from now on
    n = 1048576 / 1e6
    timed("read, 1 MB pieces", "dd if=/dev/mmcblk0p2 of=/dev/null bs=1M count=%d" % MB, MB * n)
    timed("read, 4 KB pieces, random places", "i=0; while [ $i -lt 256 ]; do dd if=/dev/mmcblk0p2 of=/dev/null bs=4k count=1 skip=$((i*997)) 2>/dev/null; i=$((i+1)); done", 256 * 4096 / 1e6)
    b = timed("Image of the FAT partition, md5", "md5sum /mnt/p1/Image", 15.46)
    B.check("Image's md5", IMAGE in b)
    B.sh("dd if=/dev/urandom of=/tmp/r bs=1M count=%d; md5sum /tmp/r" % MB, 60)
    timed("write to ext4, and sync", "cp /tmp/r /mnt/p2/sdbench.mm4; sync", MB * n)
    b = timed("read it back, md5", "md5sum /tmp/r /mnt/p2/sdbench.mm4", MB * n)
    m = re.findall(rb"([0-9a-f]{32})  /", b); B.check("the same data back from the card", len(m) == 2 and m[0] == m[1])
    B.sh("rm /mnt/p2/sdbench.mm4 /tmp/r; sync; umount /mnt/p1 /mnt/p2; cat /proc/interrupts | head -6", 60)
    B.check("no errors of the card", re.search(rb"\nERRORS=0", B.sh("dmesg | grep -i -E 'mmc.*(err|timeout)|I/O error|ext4.*error'; echo ERRORS=$(dmesg | grep -c -i -E 'mmc.*(err|timeout)|I/O error|ext4.*error')")))
    B.reboot()
B.end("SD BENCH RESULT", rows)
