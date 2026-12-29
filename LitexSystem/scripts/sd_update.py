#!/usr/bin/env python3
#---------------------------------------------------------------------------
# sd_update.py : new boot files on the SD card's first partition, from Linux on the board (P1 8.36)
#
#   python3 LitexSystem/scripts/sd_update.py <folder for the old files> [log]
#
# Run with the LiteX workspace's Python (pyserial), build/linux/'s files copied to the TFTP server's mm4/. BusyBox by
# TFTP (mm4/mm4linux.json). The card gets both systems: boot.json, which the BIOS boots by itself after a reset, is
# Debian's (sdcard_debian/, the root on the second partition); `sdcardboot boot_initrd.json` is BusyBox's. Files
# whose md5 differs are fetched onto the card under other names and their md5 compared. Only if all are right, the
# old ones go into the folder (made new, nothing is deleted) and the new ones take their names. Read again after a
# new mount, md5; reboot.
#---------------------------------------------------------------------------
import hashlib, os, re, shutil, sys
from board_linux import Board
if len(sys.argv) < 2 or not re.fullmatch(r"[\w.-]+", sys.argv[1]): sys.exit("usage: sd_update.py <folder for the old files> [log]")
OLD = sys.argv[1]
LINUX = os.path.join(os.path.dirname(os.path.abspath(__file__)), "../build/linux")
FILES = {"Image": ("Image",) * 2, "fw_jump.bin": ("fw_jump.bin",) * 2, "fw_jump_initrd.bin": ("fw_jump_initrd.bin",) * 2,
         "initrd.cpio.gz": ("initrd.cpio.gz",) * 2, "boot_initrd.json": ("sdcard_debian/boot_initrd.json", "boot_initrd.json"),
         "boot.json": ("sdcard_debian/boot.json", "boot_debian.json")}     # on the card: (in build/linux, by TFTP)
md5 = lambda p: hashlib.md5(open(p, "rb").read()).hexdigest().encode()
for n in ("boot.json", "boot_initrd.json"): shutil.copy(os.path.join(LINUX, FILES[n][0]), "/srv/tftp/mm4/" + FILES[n][1])
SUM = {n: md5(os.path.join(LINUX, l)) for n, (l, r) in FILES.items()}
for n, (l, r) in FILES.items():
    if SUM[n] != md5("/srv/tftp/mm4/" + r): sys.exit("the TFTP server's %s is not build/linux/%s" % (r, l))
B = Board(sys.argv[2] if len(sys.argv) > 2 else "sd_update.log")
B.check("BIOS at litex>", B.to_bios())
up = B.boot("mm4/mm4linux.json"); B.check("Linux by TFTP", up)
if up:
    B.dhcp()
    b = B.sh("mkdir -p /mnt/p1; mount -t vfat /dev/mmcblk0p1 /mnt/p1 && cd /mnt/p1 && df . && ls -la && [ ! -e %s ] && echo READY=1" % OLD, 60)
    ok = b"\nREADY=1" in b; B.check("the card's first partition mounted, no folder %s yet" % OLD, ok)
    if ok:
        b = B.sh("md5sum %s" % " ".join(FILES), 120)
        new = [n for n in FILES if SUM[n] + b"  " + n.encode() not in b]; good = True
        B.note("to be written: " + (" ".join(new) or "nothing"))
        for n in new:
            b = B.sh("tftp -g -r mm4/%s -l %s.new %s; sync; md5sum %s.new" % (FILES[n][1], n, B.server, n), 400)
            good = good and SUM[n] in b
        B.check("the new files on the card under other names, md5 right", good)
        if good and new:
            b = B.sh("mkdir %s && for f in %s; do if [ -e $f ]; then mv $f %s/; fi && mv $f.new $f || echo MOVE-FAILED; done; sync; echo DONE=1" % (OLD, " ".join(new), OLD), 60)
            B.check("the old files into %s, the new ones in their place" % OLD, b"\nDONE=1" in b and b"\nMOVE-FAILED" not in b)
        B.sh("cd /; umount /mnt/p1; echo 3 > /proc/sys/vm/drop_caches; mount -o ro -t vfat /dev/mmcblk0p1 /mnt/p1; ls -la /mnt/p1 /mnt/p1/%s" % OLD, 60)
        b = B.sh("cd /mnt/p1; md5sum %s; cd /" % " ".join(FILES), 120)
        B.check("the card's files after a new mount, md5 right", all(SUM[n] + b"  " + n.encode() in b for n in FILES))
        B.sh("umount /mnt/p1; sync; dmesg | grep -i -E 'mmc.*(err|timeout)|I/O error|fat.*error'")
    B.reboot()
B.end("SD UPDATE RESULT")
