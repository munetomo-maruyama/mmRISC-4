#!/bin/sh
#---------------------------------------------------------------------------
# debian_mm4.sh : mmRISC-3's Debian 13 (its build_debian.sh) made mmRISC-4's; run by root on the board, more
#                 than once does no harm (P1 8.36)
#
#   busybox tftp -g -r mm4/debian_mm4.sh -l /tmp/debian_mm4.sh <server> && sh /tmp/debian_mm4.sh <server>
#
# - the host name mmrisc3 -> mmrisc4
# - chronyd -s: the board has no RTC, so the clock begins in 1970; with -s it begins at the time of chrony's drift
#   file (written when chronyd stops and about once an hour) until the network gives the right one
# - /root/coremark_onboard.sh: mmRISC-4's
# The files before the change are kept in /root as <name>.mmRISC-3.
#---------------------------------------------------------------------------
set -e
SERVER=${1:?usage: sh debian_mm4.sh <TFTP server>}
keep() { [ -e "$2" ] || cp -p "$1" "$2"; }
busybox tftp -g -r mm4/coremark_onboard.sh -l /tmp/coremark_onboard.sh "$SERVER"
sh -n /tmp/coremark_onboard.sh; grep -q "mmRISC-4" /tmp/coremark_onboard.sh

keep /etc/hostname /root/hostname.mmRISC-3; keep /etc/hosts /root/hosts.mmRISC-3
sed -i 's/^mmrisc3$/mmrisc4/' /etc/hostname
sed -i '/^127\.0\.1\.1/s/mmrisc3/mmrisc4/' /etc/hosts
hostname "$(cat /etc/hostname)"

keep /etc/default/chrony /root/chrony.mmRISC-3
sed -i 's/^DAEMON_OPTS="-F 1"$/DAEMON_OPTS="-F 1 -s"/' /etc/default/chrony

keep /root/coremark_onboard.sh /root/coremark_onboard.sh.mmRISC-3
cp /tmp/coremark_onboard.sh /root/coremark_onboard.sh
sync
echo "== now"; cat /etc/hostname /etc/hosts; grep DAEMON_OPTS /etc/default/chrony; md5sum /root/coremark_onboard.sh; ls -la /root
