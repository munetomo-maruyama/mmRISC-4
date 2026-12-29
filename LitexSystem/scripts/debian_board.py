#!/usr/bin/env python3
#---------------------------------------------------------------------------
# debian_board.py : Debian 13 on the board, from this VM over J13's UART (P1 S5.4)
#
#   [BOOT=auto] python3 LitexSystem/scripts/debian_board.py [log]     auto: the BIOS boots the card by itself
#
# Run with the LiteX workspace's Python (pyserial). The kernel by TFTP (mm4/mm4linux_sd.json), the root on the SD
# card's second partition (mmRISC-3's build_debian.sh). root logs in (no password on the console); the release, gcc,
# git, the memory and swap, the network and the services are checked, then CoreMark is built with the board's gcc in
# /root/mm4 from the copy of EEMBC's sources in /root/coremark (mmRISC-3's coremark_onboard.sh put it there), the
# md5 compared with the same build on this VM, and run with chrony stopped (it bends the clock CoreMark reads).
# At the end /root/mm4 is removed and the board reboots to litex>.
#---------------------------------------------------------------------------
import os, re, sys, time
from board_linux import Board, MHZ
B = Board(sys.argv[1] if len(sys.argv) > 1 else "debian_board.log")
B.check("BIOS at litex>", B.to_bios())
t0 = time.time(); up = B.boot(os.environ.get("BOOT", "mm4/mm4linux_sd.json"))
B.check("Debian to root's shell (%.0f s from the boot command)" % (time.time() - t0), up)
summary = []
M = "-march=rv64imafdc_zicsr_zifencei_zba_zbb_zbs_zicond -mabi=lp64d"
X = "-fno-pie -no-pie -fno-stack-protector -static"
SF = ("-O3 -funroll-all-loops -finline-functions --param max-inline-insns-auto=20 -falign-functions=4 "
      "-falign-jumps=4 -falign-loops=4 -flto")
SRC = "core_list_join.c core_main.c core_matrix.c core_state.c core_util.c posix/core_portme.c"
BUILDS = [("coremark_o2", "-O2", b"b7365cd48fc1044e9f02e66376dded0b"), ("coremark_sflto", SF, b"198a2caef2ede2a617ec95740a641c70")]
if up:
    B.check("Debian 13", re.search(rb"\n13\.\d", B.sh("cat /etc/debian_version")) is not None)
    B.sh("uname -a; cat /proc/cpuinfo; uptime")
    b = B.sh("free -m; cat /proc/mounts | head -3; df -h /")
    B.check("memory and swap", re.search(rb"Mem:\s+4\d\d", b) and re.search(rb"Swap:\s+511", b))
    B.check("the root on the card (ext4, rw)", re.search(rb" / ext4 rw", b))
    B.check("gcc 14.2", b"14.2" in B.sh("gcc --version | head -1; git --version; gdb --version | head -1", 200))
    B.sh("ip -4 -br addr; ping -c 2 " + B.server, 60)          # the first ones may wait for the address resolution
    B.check("ping this VM, 20 of 20", b" 0% packet loss" in B.sh("ping -c 20 -i 0.5 " + B.server, 60))
    B.check("sshd and chronyd run", all(x in B.sh("ps -e -o comm | sort | uniq -c | sort -rn | head -40; date") for x in (b"sshd", b"chronyd")))
    b = B.sh("ls /root /root/coremark; cd /root/coremark && git --no-pager log -1 --format=%h && git status --short | head -5", 60)
    B.check("CoreMark's sources, commit d5fad6b", b"\nd5fad6b" in b)
    B.sh("mkdir /root/mm4 && git -C /root/coremark archive d5fad6b | tar x -C /root/mm4 && cd /root/mm4 && ls", 120)
    for n, o, md5 in BUILDS:
        f = "%s %s %s" % (M, o, X)
        B.sh("F='%s'" % f)
        t = time.time()
        b = B.sh("gcc $F -Iposix -I. -DFLAGS_STR=\"\\\"$F\\\"\" -DITERATIONS=0 -DPERFORMANCE_RUN=1 %s -lrt -o %s; md5sum %s" % (SRC, n, n), 900)
        B.check("%s built on the board in %.0f s, the same bytes as on this VM" % (n, time.time() - t), md5 in b)
    B.sh("/etc/init.d/chrony stop; sleep 5; cat /proc/loadavg", 60)
    for n, _, _ in BUILDS:
        b = B.sh("./" + n, 300)
        m = re.search(rb"Iterations/Sec\s*:\s*([0-9.]+)", b); cm = float(m.group(1)) if m else 0.0
        summary.append("%-16s %9.3f iterations/s %6.3f CoreMark/MHz" % (n, cm, cm / MHZ))
        B.check("%s: validated, %.3f CoreMark/MHz" % (n, cm / MHZ), m and b"Correct operation validated" in b)
    B.sh("cd /root && rm -r /root/mm4; /etc/init.d/chrony start; cat /proc/interrupts", 60)
    B.check("no trouble in the kernel's messages", re.search(rb"\nTROUBLE=0", B.sh("dmesg | grep -i -E 'warning|oops|bug:|call trace|segfault|unhandled|ext4.*error|mmc.*error'; echo TROUBLE=$(dmesg | grep -c -i -E 'warning|oops|bug:|call trace|segfault|unhandled|ext4.*error|mmc.*error')")))
    B.reboot()
B.end("DEBIAN BOARD RESULT", summary)
