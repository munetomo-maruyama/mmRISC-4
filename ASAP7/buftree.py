#!/usr/bin/env python3
#---------------------------------------------------------------------------
# buftree.py <in.json> <out.json> <top> : buffer trees on the nets ABC does not see
#
# ABC buffers the nets its gates drive, but not those that start at a flip-flop, an SRAM or an
# input (a fan-out of 8,487 was left on one flip-flop). Each such net with more sinks than its
# driver should carry gets a balanced tree: 12 sinks a leaf (BUFx4), 12 branches a node (BUFx8).
# Not timing-driven: a placed design would hang the critical sinks nearer the root.
# Left alone: clk, rst_n (false path) and the constants.
#---------------------------------------------------------------------------
import json, sys, collections
src, dst, top = sys.argv[1:4]
LEAF = 12
j = json.load(open(src)); m = j['modules'][top]
OUT = {'Y', 'Q', 'QN', 'H', 'L', 'CON', 'SN'}
def is_out(t, p): return p.startswith('RD') if t.startswith(('SRAM_', 'RF_')) else p in OUT
sinks, drv, nxt = collections.defaultdict(list), {}, 2
for n, c in m['cells'].items():
    for p, b in c['connections'].items():
        for i, x in enumerate(b):
            if isinstance(x, str): continue
            nxt = max(nxt, x + 1)
            if is_out(c['type'], p): drv[x] = c['type']
            else: sinks[x].append((c['connections'], p, i))
for v in list(m['netnames'].values()) + list(m['ports'].values()):
    for x in v['bits']:
        if not isinstance(x, str): nxt = max(nxt, x + 1)
skip = set()
for p in ('clk', 'rst_n'):
    if p in m['ports']: skip |= set(m['ports'][p]['bits'])
nb = ntree = 0; big = []
def buf(a, y, cell):
    global nb
    m['cells']['fobuf_%d' % nb] = {'hide_name': 0, 'type': cell, 'parameters': {}, 'attributes': {},
        'port_directions': {'A': 'input', 'Y': 'output'}, 'connections': {'A': [a], 'Y': [y]}}
    nb += 1
    return m['cells']['fobuf_%d' % (nb - 1)]['connections']
for net, s in list(sinks.items()):
    t = drv.get(net, 'port')
    if net in skip or t.startswith('TIE') or not (t == 'port' or t.startswith(('DFF', 'SRAM_', 'RF_'))): continue
    root = 4 if t.startswith('DFFASR') else LEAF       # (the x1 flip-flop with reset is weak)
    if len(s) <= root: continue
    ntree += 1; big.append(len(s)); level = 0
    while len(s) > root:
        k = (len(s) + LEAF - 1) // LEAF; up = []
        for g in range(k):
            y = nxt; nxt += 1
            for c, p, i in s[g::k]: c[p][i] = y
            up.append((buf(net, y, 'BUFx4_ASAP7_75t_R' if level == 0 else 'BUFx8_ASAP7_75t_R'), 'A', 0))
        s = up; level += 1
json.dump(j, open(dst, 'w'))
big.sort(reverse=True)
print('%d trees, %d buffers; the largest fan-outs: %s' % (ntree, nb, ' '.join(map(str, big[:10]))))
