#!/usr/bin/env python3
# summary.py <outdir> <top> <period_ps> <synth_s> <sta_s> : run_asap7.sh's summary.txt
import re, sys, collections
o, top, per, ts, tt = sys.argv[1:6]
per = float(per)

def paths(f):
    try: t = open(f).read()
    except OSError: return []
    out = []
    for p in t.split('Startpoint: ')[1:]:
        sp = p.split()[0]
        ep = re.search(r'Endpoint: (\S+)', p).group(1)
        sl = re.search(r'(-?[\d.]+)\s+slack', p)
        cells = re.findall(r'^\s+(?:\d+\s+)?(?:[\d.]+\s+)*[\d.]+\s+[\d.]+\s+[\^v]\s+(\S+)\s+\((\S+)\)', p.split('data arrival time')[0], re.M)
        insts = [c for c in cells if not c[1].startswith('net')]
        # the logic depth: the gates between the launch and the capture (pins come in pairs: in, out)
        outs = [c for c in insts if re.search(r'/(Y|QN|Q|CON|SN|RD\d+_\d+)$', c[0])]
        out.append((float(sl.group(1)) if sl else 0.0, sp, ep, max(len(outs) - 1, 0)))
    return out

def short(n):
    return re.sub(r'\\', '', n)

st = open(o + '/stat.txt').read()
area = re.search(r'Chip area for (?:top )?module.*?:\s*([\d.]+)', st)
ncell = re.findall(r'^\s+(\d+)\s+\S+\s+cells$', st, re.M)
ff = sum(int(n) for n, c in re.findall(r'^\s+(\d+)\s+\S+\s+(DFF\S+)', st, re.M))
sram = open(o + '/sram.txt').read().strip().splitlines()
import os
placed = os.path.exists(o + '/stages.txt')
print('top %s  period %.0f ps (%.0f MHz)  ASAP7 RVT TT, ' % (top, per, 1e6 / per) + ('placed and sized (OpenROAD)' if placed else 'yosys + OpenSTA'))
print(open(o + '/stages.txt').read() + 'time %s s' % tt if placed else 'synthesis %s s, STA %s s' % (ts, tt))
if not placed: print('cells %s, area %s um2, flip-flops %d, %s' % (ncell[-1] if ncell else '?', area.group(1) if area else '?', ff, sram[-1] if sram else '0 SRAM shapes'))
if not placed: print('buffer trees: ' + open(o + '/buf.txt').read().strip())
# every endpoint that misses the period, by register (the 20000 worst at most)
def key(e):
    e = re.sub(r'\$_\w+_$', '', e.split('/')[0].replace('\\', ''))
    return re.sub(r'\[\d+\]', '[]', e)
ends = [(float(a), b) for b, a in re.findall(r'^(\S+) .*?\s(-?[\d.]+) \((?:VIOLATED|MET)\)\s*$', open(o + '/ends.rpt').read(), re.M)]
bad = [(s, key(e)) for s, e in ends if s < 0]
near = [(s, key(e)) for s, e in ends if s < 0.2 * per]
print('endpoints over the period: %d, total %.1f ns' % (len(bad), sum(s for s, e in bad) / 1000))
g = collections.defaultdict(list)
for s, e in near: g[e].append(s)
print('  the tightest registers (slack under 20 %% of the period; the worst %d endpoints read): worst slack, endpoints, name' % len(ends))
for e, v in sorted(g.items(), key=lambda x: min(x[1]))[:60]:
    print('  %8.1f %5d  %s' % (min(v), len(v), e))
for name, f in (('all paths', 'paths.rpt'), ('reg2reg', 'reg2reg.rpt')):
    p = paths(o + '/' + f)
    if not p:
        print('%s: none' % name); continue
    w = p[0]
    print('%s: worst slack %.1f ps -> fmax %.0f MHz (%.0f ps), %d gates deep' % (name, w[0], 1e6 / (per - w[0]), per - w[0], w[3]))
    print('  %d worst endpoints (one path each): slack depth start -> end' % len(p))
    for s, a, b, d in p[:20]:
        print('  %8.1f %3d  %s -> %s' % (s, d, short(a), short(b)))
    c = collections.Counter(re.sub(r'\[\d+\]|_\d+_?$|\d+$', '', short(b).split('/')[0]) for s, a, b, d in p if s < 0)
    if c:
        print('  failing endpoints of these by name: ' + ', '.join('%s %d' % kv for kv in c.most_common(12)))
