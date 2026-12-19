#!/usr/bin/env python3
#---------------------------------------------------------------------------
# nocsr.py : an ELF for the core before it has CSRs (P1 S2.4): every Zicsr
# instruction of its executable segments becomes `li rd, 0` (or a nop), found
# with objdump. CoreMark uses them only in its start-up and its timer, whose
# values are not needed: tb_core takes the time from the commits (-from / -to).
#   ./nocsr.py in.elf out.elf
#---------------------------------------------------------------------------
import os, re, struct, subprocess, sys
OD = os.environ.get('OBJDUMP', '/opt/riscv/bin/riscv64-unknown-elf-objdump')
b = bytearray(open(sys.argv[1], 'rb').read())
phoff, = struct.unpack_from('<Q', b, 32)
phsz, phn = struct.unpack_from('<HH', b, 54)
seg = [struct.unpack_from('<IIQQQQQQ', b, phoff + i * phsz) for i in range(phn)]
n = 0
for l in subprocess.run([OD, '-d', sys.argv[1]], capture_output=True, text=True, check=True).stdout.split('\n'):
    m = re.match(r'\s*([0-9a-f]+):\s+([0-9a-f]{8})\s', l)
    if not m:
        continue
    a, w = int(m[1], 16), int(m[2], 16)
    if w & 0x7f == 0x73 and w >> 12 & 3:            # csrrw / s / c (i)
        for t, f, off, va, pa, fs, ms, al in seg:
            if t == 1 and va <= a < va + fs:
                struct.pack_into('<I', b, off + a - va, (w & 0xf80) | 0x13)
                n += 1
open(sys.argv[2], 'wb').write(b)
print('%s: %d CSR instructions replaced' % (sys.argv[2], n))
