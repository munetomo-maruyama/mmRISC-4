#!/bin/sh
#---------------------------------------------------------------------------
# coremark_onboard.sh : CoreMark built and run on the board itself, under Debian 13, for mmRISC-4 (P1 8.36)
#
#   sh coremark_onboard.sh [dir]      (default ~/coremark; cloned from EEMBC if it is not there)
#
# Commit d5fad6b and the flags of the builds on the host; the same compiler (Debian's gcc-14 14.2.0-19) makes the
# same bytes, which the md5 shows. Expected at 100 MHz (2026-12-29):
#   mm4_o2       -O2                about 1 minute to build    5.7 CoreMark/MHz
#   mm4_sflto    -O3 ... -flto      about 2 minutes            6.1 CoreMark/MHz
# Each run takes 10 s or more. chrony is stopped for the runs (it bends the clock CoreMark reads), then started.
#---------------------------------------------------------------------------
set -e
MHZ=100
DIR=${1:-$HOME/coremark}
[ -d "$DIR" ] || git clone https://github.com/eembc/coremark.git "$DIR"
cd "$DIR"
git checkout -q d5fad6b
M="-march=rv64imafdc_zicsr_zifencei_zba_zbb_zbs_zicond -mabi=lp64d"
X="-fno-pie -no-pie -fno-stack-protector -static"
SF="-O3 -funroll-all-loops -finline-functions --param max-inline-insns-auto=20 -falign-functions=4 -falign-jumps=4 -falign-loops=4 -flto"
SRC="core_list_join.c core_main.c core_matrix.c core_state.c core_util.c posix/core_portme.c"
build() {   # build <name> <optimization> <md5 of the host's build>
    F="$M $2 $X"
    echo "== $1: gcc $F"
    t0=$(date +%s)
    gcc $F -Iposix -I. -DFLAGS_STR="\"$F\"" -DITERATIONS=0 -DPERFORMANCE_RUN=1 $SRC -lrt -o "$1"
    echo "   built in $(( $(date +%s) - t0 )) s"
    if [ "$(md5sum < "$1" | cut -c1-32)" = "$3" ]; then echo "   the same bytes as the host's build"; else echo "   NOT the host's bytes (another compiler or library?)"; fi
}
build mm4_o2    "-O2" b7365cd48fc1044e9f02e66376dded0b
build mm4_sflto "$SF" 198a2caef2ede2a617ec95740a641c70
/etc/init.d/chrony stop; trap '/etc/init.d/chrony start' EXIT; sleep 5
for b in mm4_o2 mm4_sflto; do
    echo "== ./$b (10 s or more)"
    ./$b | tee /tmp/$b.txt
    awk -v m=$MHZ '/^Iterations\/Sec/ { printf "== %.3f CoreMark/MHz at %d MHz\n", $NF / m, m }' /tmp/$b.txt
done
