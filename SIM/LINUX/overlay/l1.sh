#!/bin/sh
# SIM/LINUX/overlay/l1.sh : P1 S3.5 (from mmRISC-3), S4.3: awk's and fpt.c's floating point, run by inittab in
# place of the console's shell. An interactive ash shows its prompt and runs a
# few commands (from a pipe: the bench types nothing), then the board is
# powered off: OpenSBI's system reset is HTIF's exit, so the run ends as a
# test does and the lock-step reference's exit code is compared.
cd /root
printf '%s\n' 'uname -a' 'cat /proc/cpuinfo' 'ls /' 'free' \
    "awk 'BEGIN { x = 2; printf \"awk %.10f %g\\n\", sqrt(x) * 3.5, exp(1) }'" '/root/fpt' 'echo L1 done' | /bin/ash -i
poweroff -f
