#!/usr/bin/env python3
#---------------------------------------------------------------------------
# coremark_board.py : CoreMark under Linux on the board, from this VM over J13's UART (P1 S5.4; from mmRISC-3's)
#
#   python3 LitexSystem/scripts/coremark_board.py [log [binary ...]]
#
# Run with the LiteX workspace's Python (pyserial). From litex>: BusyBox in its initramfs from the SD card
# (BOOT=mm4/mm4linux.json: by TFTP), its DHCP lease; each binary is fetched from this VM's TFTP server into /tmp
# (RAM; the card is not written), its md5 compared, and run on a quiet system: CoreMark picks a count for 10 s or
# more; "Correct operation validated" and Iterations/Sec are read, CoreMark/MHz at 100 MHz. Then reboot to litex>.
#   mm3/coremark_o2_zbsc     mmRISC-3's build_coremark.sh: gcc 14.2 -O2, rv64imafdc_zba_zbb_zbs_zicond
#   mm3/coremark_sflto_zbsc  the same compiler, -O3 ... -flto
#   mm3/coremark_o2          the same, -O2 for plain rv64gc
#   ROUNDS=<n>               all of them n times (default 1)
#---------------------------------------------------------------------------
import hashlib, os, re, sys, time
from board_linux import Board, MHZ
B = Board(sys.argv[1] if len(sys.argv) > 1 else "coremark_board.log")
BINS = sys.argv[2:] or ["mm3/coremark_o2_zbsc", "mm3/coremark_sflto_zbsc", "mm3/coremark_o2"]
B.check("BIOS at litex>", B.to_bios())
up = B.boot(os.environ.get("BOOT", "sdcard"))
B.check("Linux to the shell", up)
summary = []
if up:
    B.check("DHCP", B.dhcp() is not None)
    B.sh("uname -a; cat /proc/loadavg; free")
    for f in BINS:
        n = os.path.basename(f)
        b = B.sh("cd /tmp && tftp -g -r %s -l %s %s && chmod 755 %s && md5sum %s" % (f, n, B.server, n, n), 300)
        B.check(n + " fetched, md5 right", hashlib.md5(open("/srv/tftp/" + f, "rb").read()).hexdigest().encode() in b)
    for r in range(int(os.environ.get("ROUNDS", "1"))):
        for f in BINS:
            n = os.path.basename(f)
            b = B.sh("./" + n, 300)
            m = re.search(rb"Iterations/Sec\s*:\s*([0-9.]+)", b); t = re.search(rb"Total time \(secs\)\s*:\s*([0-9.]+)", b)
            cm = float(m.group(1)) if m else 0.0
            ok = m is not None and b"Correct operation validated" in b
            summary.append("%-20s %9.3f iterations/s %6.3f CoreMark/MHz  %s (%s s)" % (n, cm, cm / MHZ, "validated" if ok else "NOT validated", t.group(1).decode() if t else "?"))
            B.check("%s: validated, %.3f CoreMark/MHz" % (n, cm / MHZ), ok)
    B.sh("cat /proc/loadavg; cat /proc/interrupts; dmesg | tail -5")
    B.reboot()
B.end("COREMARK BOARD RESULT", summary)
