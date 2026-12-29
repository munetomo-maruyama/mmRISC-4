#!/usr/bin/env python3
#---------------------------------------------------------------------------
# board_shell.py : commands on Linux on the board, from this VM over J13's UART (P1 S5.4; from mmRISC-3's)
#
#   python3 LitexSystem/scripts/board_shell.py <log> [--boot[=what]] "<command>[@@seconds]" ...
#   what: sdcard (default), or a json of the TFTP server, e.g. mm4/mm4linux_sd.json: the kernel by TFTP, the
#         root (Debian) on the SD card's second partition; root logs in
#
# Run with the LiteX workspace's Python (pyserial). Without --boot it uses the shell it finds. Then each command in
# turn, waiting for the shell's prompt again (30 s, or the seconds after @@). The board is left at the shell.
#---------------------------------------------------------------------------
import sys
from board_linux import Board, PROMPT
args = sys.argv[1:]
if not args: sys.exit("usage: board_shell.py <log> [--boot[=what]] <command>[@@seconds] ...")
B = Board(args.pop(0))
boot = [a for a in args if a.startswith("--boot")]
if boot:
    if not B.to_bios(): sys.exit("no litex>")
    if not B.boot(boot[0].partition("=")[2] or "sdcard"): sys.exit("Linux did not reach its shell")
else:
    B.port.reset_input_buffer(); B.send("\x15\r")
    if B.wait_for(PROMPT, 5)[0] is None: sys.exit("no shell on the board (--boot starts Linux)")
done, lost = 0, []
for c in args:
    if c in boot: continue
    line, _, sec = c.partition("@@")
    B.send(line + "\r")
    if B.wait_for(PROMPT, float(sec or 30))[0]: done += 1
    else: lost.append(line)
B.note("came back: %d, no prompt: %d %s" % (done, len(lost), lost))
sys.exit(1 if lost else 0)
