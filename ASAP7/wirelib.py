#!/usr/bin/env python3
# wirelib.py <in.lib> <out.lib> <fF> : a Liberty file with <fF> more on every input pin, a wire
# load by fan-out (ASAP7's libraries have no wire-load model). 1 fF is about 8 um of wire a
# sink at ASAP7's 0.13 fF/um; ABC's mapping and OpenSTA then see the same load
import re, sys
src, dst, w = sys.argv[1], sys.argv[2], float(sys.argv[3])
pat = re.compile(r'^(\s*(?:rise_|fall_)?capacitance\s*:\s*)([\d.eE+-]+)(\s*;.*)$')
rng = re.compile(r'^(\s*(?:rise|fall)_capacitance_range\s*\(\s*)([\d.eE+-]+)\s*,\s*([\d.eE+-]+)(\s*\)\s*;.*)$')
with open(dst, 'w') as f:
    for l in open(src):
        m = pat.match(l.rstrip('\n'))
        if m and float(m.group(2)) > 0:
            l = '%s%.5f%s\n' % (m.group(1), float(m.group(2)) + w, m.group(3))
        # OpenSTA takes the range's values over rise_ / fall_capacitance: without these the load is
        # not there at all (found 2026-12-22: 1, 2 and 3 fF gave the same slacks)
        m = rng.match(l.rstrip('\n'))
        if m: l = '%s%.5f, %.5f%s\n' % (m.group(1), float(m.group(2)) + w, float(m.group(3)) + w, m.group(4))
        f.write(l)
