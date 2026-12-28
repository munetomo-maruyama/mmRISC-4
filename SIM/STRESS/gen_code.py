#!/usr/bin/env python3
# gen_code.py : tb_STRESS's code footprint (LitexSystem/docs/BRINGUP.md 49): 1,024 functions of
# straight-line arithmetic, about 256 KB, twice the I$ (128 KB), called one an iteration through a
# table (code_f), so the core's fetch misses in the I$ and the ITLB as a kernel's does, its fills
# competing with the D$'s and the DMA for the L2. Written to the file named by argv[1].
import sys, random
random.seed(1)
N = 1024
out = ["#include <stdint.h>"]
for i in range(N):
    body = []
    for k in range(7):
        c1 = random.getrandbits(32) | 1
        s = random.randrange(1, 63)
        body.append(f"    x ^= 0x{c1:x}UL; x = (x << {s}) | (x >> {64 - s}); x += 0x{random.getrandbits(31):x}UL * (x >> 7);")
    out.append(f"static uint64_t f{i}(uint64_t x)\n{{\n" + "\n".join(body) + "\n    return x;\n}")
out.append("uint64_t (*const code_f[%d])(uint64_t) = {" % N + ", ".join(f"f{i}" for i in range(N)) + "};")
open(sys.argv[1], "w").write("\n".join(out) + "\n")
