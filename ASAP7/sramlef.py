#!/usr/bin/env python3
# sramlef.py <sram.lib> <sram.lef> : a LEF outline for each SRAM of sram.py, for the placement.
# The size is a guess: 0.08 um2 a bit with the periphery (ASAP7's 6T cell is 0.027 um2; one read
# and one write port), twice as high as wide, the pins on M4 along both vertical edges
import re, sys, math
AREA, PITCH, X, Y = 0.08, 0.096, 0.054, 0.270        # (sites 0.054 wide, rows 0.270 high)
lib = open(sys.argv[1]).read()
out = ['VERSION 5.7 ;', 'BUSBITCHARS "[]" ;', 'DIVIDERCHAR "/" ;']
for m in re.finditer(r'  cell \(((?:SRAM|RF)_(\d+)x(\d+)_(\d+)r(\d+)w\w*)\) \{(.*?)\n  \}\n', lib, re.S):
    name, bits, body = m.group(1), int(m.group(2)) * int(m.group(3)), m.group(6)
    A = AREA * (int(m.group(4)) + int(m.group(5))) / 2          # (each port a word line and bit lines more)
    pins = re.findall(r'    pin \((\w+)\) \{ direction : (\w+)', body)
    h = max(math.sqrt(2 * bits * A), (len(pins) // 2 + 4) * PITCH)
    h = math.ceil(h / Y) * Y; w = math.ceil(bits * A / h / X) * X
    out += ['MACRO %s' % name, '  FOREIGN %s 0 0 ;' % name, '  SYMMETRY X Y ;', '  SIZE %.3f BY %.3f ;' % (w, h), '  CLASS BLOCK ;']
    n = (len(pins) + 1) // 2; step = int(h / PITCH / (n + 1)) * PITCH
    for i, (p, d) in enumerate(pins):
        y = step * (i // 2 + 1); x = 0 if i % 2 == 0 else w - 0.024
        out += ['  PIN %s' % p, '    DIRECTION %s ;' % d.upper(), '    USE %s ;' % ('CLOCK' if p == 'CLK' else 'SIGNAL'), '    PORT',
                '      LAYER M4 ;', '      RECT %.3f %.3f %.3f %.3f ;' % (x, y, x + 0.024, y + 0.024), '    END', '  END %s' % p]
    out += ['  OBS'] + ['    LAYER %s ;\n    RECT 0 0 %.3f %.3f ;' % (l, w, h) for l in ('M1', 'M2', 'M3')] + ['  END', 'END %s' % name]
open(sys.argv[2], 'w').write('\n'.join(out + ['END LIBRARY', '']))
