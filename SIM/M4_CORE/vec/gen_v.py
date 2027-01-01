#!/usr/bin/env python3
#---------------------------------------------------------------------------
# gen_v.py : random programs of vector instructions (P2 V1.3; Plan/P2.md 8.3), ending at the symbol `pass`
#
#   ./gen_v.py <kind> <seed> <n> > prog.S
#     vi   a loop of n pieces run 3 to 6 times: vset* of every kind (vsetvli, vsetivli, vsetvl; AVL from registers,
#          x0, constants; reserved vtypes), the integer instructions of V1 and V3 (ALU, compares, carries, merges, moves,
#          multiplies, fixed point, what widens and narrows, reductions, permutations, masks, division), masked or not, vmv.x.s into scalar chains and branches, scalar operands from
#          loads, multiplies and divides, runs of long ones (LMUL 8: the queue of M4_VFE fills), forward branches on
#          data over vector instructions (mispredicted ones), the vector CSRs, fences, cbo.zero, atomics
#     vx   the same with illegal ones: registers not aligned to LMUL, v0 written under a mask, a mask inside a
#          source, forms that do not exist, vill, vstart not 0, writes of read-only CSRs, mstatus.VS off for a while
#     vm   loads and stores (P2 V2): unit stride, masks, whole registers, masked or not, some not aligned, vstart not 0
#          now and then, among scalar ones of all kinds and atomics on the same places (around the ends of a few pages
#          mostly), and the arithmetic of vi
#     vp   the same under Sv39 (M mode with MPRV, MPP = U): 16 pages of a window, each with any permission, two may
#          be the same memory; PMP takes one away now and then; their entries are written anew all the time (by scalar and by vector stores), and the
#          handler repairs the one that faulted and goes again
#     vl   legal or not (P2 V3): any encoding of the integer instructions, with groups of registers that lie over each
#          other in part or are not aligned, under every vtype; the loads' and stores' too (P2 V4)
#     ve   the loads and stores by elements (P2 V4): strided, indexed, segments, and vle<w>ff.v, as in vm among the others
#     vf   the same as in vp, under Sv39 and the PMP: they fault on the way, the handler repairs the page and they go on
#          from vstart (or with the vl that is left)
#
# The handler steps over an instruction that trapped, and returns from an interrupt (run with -irq). What vtype holds is
# known here at every place (a branch's target starts with a vsetvli). Registers: x5 .. x15 data, x20 a buffer, x27 the loop count, x28 x29 for a piece, x30 x31 the handler's
#---------------------------------------------------------------------------
import random, sys

kind, seed, n = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
R = random.Random(kind + str(seed))
ILL = kind == 'vx'
PG = kind in ('vp', 'vf')
MEM = kind in ('vm', 'vp', 've', 'vf')
ELS = kind in ('ve', 'vf')
NP = 16                               # the window's pages (x20)
D = ['x%d' % i for i in range(5, 16)]
out = []
p = out.append
lab = 0
sew, lm, vill = 3, 0, False           # log2 of SEW / 8, of LMUL
vson = True

V3 = {  # funct6: the forms it has {vv, vx, vi}
    'vadd': 'vxi', 'vsub': 'vx', 'vrsub': 'xi', 'vminu': 'vx', 'vmin': 'vx', 'vmaxu': 'vx', 'vmax': 'vx',
    'vand': 'vxi', 'vor': 'vxi', 'vxor': 'vxi', 'vsll': 'vxi', 'vsrl': 'vxi', 'vsra': 'vxi'}
CMP = {'vmseq': 'vxi', 'vmsne': 'vxi', 'vmsltu': 'vx', 'vmslt': 'vx', 'vmsleu': 'vxi', 'vmsle': 'vxi', 'vmsgtu': 'xi', 'vmsgt': 'xi'}
MUL = ['vmul', 'vmacc', 'vnmsac', 'vmadd', 'vnmsub', 'vmulh', 'vmulhu', 'vmulhsu', 'vsmul']
# P2 V3.1
FIX = {'vsaddu': 'vxi', 'vsadd': 'vxi', 'vssubu': 'vx', 'vssub': 'vx', 'vaaddu': 'vx', 'vaadd': 'vx', 'vasubu': 'vx', 'vasub': 'vx', 'vssrl': 'vxi', 'vssra': 'vxi'}
WID = ['vwaddu.v', 'vwadd.v', 'vwsubu.v', 'vwsub.v', 'vwaddu.w', 'vwadd.w', 'vwsubu.w', 'vwsub.w',
       'vwmulu.v', 'vwmulsu.v', 'vwmul.v', 'vwmaccu.v', 'vwmacc.v', 'vwmaccsu.v', 'vwmaccus.v', 'vwmaccu.v', 'vwmacc.v']
NAR = ['vnsrl.w', 'vnsra.w', 'vnclipu.w', 'vnclip.w']


def vtype(s, l, ta=0, ma=0): return (ma << 7) | (ta << 6) | (s << 3) | (l & 7)


def legal(s, l): return s <= 3 + min(l, 0) and l != -4 and -3 <= l <= 3 and s <= 3


def val():
    k = R.random()
    if k < .3: return R.randint(-20, 300)
    if k < .5: return R.choice([0, -1, 1, 1 << 63, (1 << 63) - 1, 0x80, 0x7f, 0x8000, 0x7fff, 0x80000000, 0x7fffffff, 256, 257, 512, 1 << 32])
    return R.getrandbits(64)


def vset(force=False):
    global sew, lm, vill
    s, l = R.randint(0, 3), R.randint(-3, 3)
    if force or R.random() < (.93 if ILL else .985):
        while not legal(s, l): s, l = R.randint(0, 3), R.randint(-3, 3)
        t = vtype(s, l, R.randint(0, 1), R.randint(0, 1))
        bad = False
    else:
        t = R.choice([vtype(s, -4), vtype(R.randint(4, 7), 0), vtype(3, -1), vtype(2, -2), vtype(1, -3), vtype(3, -3), vtype(s, 0) | 0x100, vtype(3, 1) | 0x200])
        ss, ll = t >> 3 & 7, (t & 7) - 8 * (t >> 2 & 1)
        bad = t >> 8 or not legal(ss, ll)
        s, l = ss, ll
    rd = 'x0' if R.random() < .5 else R.choice(D)
    k = R.random()
    if k < .25:                                                 # vsetivli
        p('.word 0x%08x # vsetivli' % (0xC0000057 | (t & 0x3ff) << 20 | R.randint(0, 31) << 15 | 7 << 12 | int(rd[1:]) << 7))
    elif k < .85:
        r1 = 'x0' if R.random() < .25 else R.choice(D)
        if r1 != 'x0' and R.random() < .6: p('li %s, %d' % (r1, R.choice([R.randint(0, 40), R.randint(0, 300), val()])))
        p('.word 0x%08x # vsetvli %s, %s' % (0x57 | (t & 0x7ff) << 20 | int(r1[1:]) << 15 | 7 << 12 | int(rd[1:]) << 7, rd, r1))
    else:
        r1 = 'x0' if R.random() < .25 else R.choice(D)
        p('li x28, %d' % (t if R.random() < .9 or not bad else (1 << 63) | t))
        p('vsetvl %s, %s, x28' % (rd, r1))
    if vson: sew, lm, vill = s, l, bool(bad)


def reg(g=None):
    l = max(lm, 0) if g is None else g
    if ILL and R.random() < .04: return R.randint(0, 31)
    return R.randrange(0, 32 >> l) << l


def mask(): return ', v0.t' if R.random() < .4 else ''


def form(fs): return R.choice(fs)


def src(f, vv='v%d', x='%s', i='%d'):
    return vv % reg() if f == 'v' else R.choice(D) if f == 'x' else '%d' % R.randint(-16, 15)


def over(d, dn, s, sn, frac):                 # s inside d's group, not as its last part
    return s < d + dn and s + sn > d and (frac or s != d + dn - sn)


def v31(m):                                   # widening, narrowing, extension (P2 V3.1)
    l = 1 << max(lm, 0)
    any_ = ILL and R.random() < .1
    k = R.random()
    if k < .55:                               # widening
        if (sew == 3 or lm == 3) and not any_: return None
        op = R.choice(WID); f = 'x' if op == 'vwmaccus.v' else form('vx')
        D2 = min(2 * l, 8) if lm >= 0 else 1
        for _ in range(999):
            vd = R.randrange(0, 32, D2); a = reg(); b = reg()
            if op[-1] == 'w': a = R.randrange(0, 32, D2)
            if R.random() < .2 and lm >= 0:
                if op[-1] != 'w': a = (vd + D2 - l) % 32
                if R.random() < .5: b = (vd + D2 - l) % 32
            if any_ or not ((m and vd == 0) or (op[-1] != 'w' and over(vd, D2, a, l, lm < 0)) or (f == 'v' and over(vd, D2, b, l, lm < 0))): break
        x = 'v%d' % b if f == 'v' else R.choice(D)
        if 'macc' in op: return '%s%s v%d, %s, v%d%s' % (op, f, vd, x, a, m)
        return '%s%s v%d, v%d, %s%s' % (op, f, vd, a, x, m)
    if k < .85:                               # narrowing
        if (sew == 3 or lm == 3) and not any_: return None
        op = R.choice(NAR); f = form('vxi')
        D2 = min(2 * l, 8) if lm >= 0 else 1
        for _ in range(999):
            vd = reg(); a = R.randrange(0, 32, D2); b = reg()
            if R.random() < .3: vd = a
            if any_ or not ((m and vd == 0) or (vd != a and a <= vd < a + D2)): break
        return '%s%s v%d, v%d, %s%s' % (op, f, vd, a, 'v%d' % b if f == 'v' else R.choice(D) if f == 'x' else R.randint(0, 31), m)
    e = R.randint(1, 3)
    if (sew < e or lm - e < -3) and not any_: return None
    s = 1 << max(lm - e, 0)
    for _ in range(999):
        vd = reg(); a = R.randrange(0, 32, s)
        if R.random() < .3 and lm - e >= 0: a = (vd + l - s) % 32
        if any_ or not ((m and vd == 0) or over(vd, l, a, s, lm - e < 0)): break
    return 'v%sext.vf%d v%d, v%d%s' % (R.choice('zs'), 1 << e, vd, a, m)


RED = ['vredsum', 'vredand', 'vredor', 'vredxor', 'vredminu', 'vredmin', 'vredmaxu', 'vredmax', 'vredsum', 'vwredsumu', 'vwredsum']


def v32(m):                                   # M4_VPERM's (P2 V3.2)
    l = 1 << max(lm, 0)
    any_ = ILL and R.random() < .1
    k = R.random()
    one = lambda: R.randint(0, 31)
    nov = lambda: R.randrange(l if m else 0, 32, l)       # vd of what is not a reduction
    vl = 32 << max(lm, -3) if lm >= 0 else 32 >> -lm      # VLMAX in bytes
    n = max(vl >> sew, 1)
    if k < .20:
        op = R.choice(RED)
        if op[1] == 'w' and sew == 3 and not any_: return None
        return '%s.vs v%d, v%d, v%d%s' % (op, one(), reg(), one(), m)
    if k < .42:                               # slides, by a few elements mostly
        op = R.choice(['vslideup', 'vslidedown', 'vslide1up', 'vslide1down']); f = form('xi') if op[6] in 'ud' else 'x'
        vd = nov(); a = reg()
        while op[-1] == 'p' and a == vd and not any_: a = reg(); vd = nov()
        if f == 'i': return '%s.vi v%d, v%d, %d%s' % (op, vd, a, R.choice([R.randint(0, 31), R.randint(0, 3), R.randint(0, 3)]), m)
        r = R.choice(D)
        if op[6] in 'ud' and R.random() < .7: p('li %s, %d' % (r, R.choice([R.randint(0, n + 1), n - 1, n, R.randint(0, 4), 1 << 32, -1])))
        return '%s.vx v%d, v%d, %s%s' % (op, vd, a, r, m)
    if k < .62:                               # vrgather: indices in range mostly
        f = form('vvxie')
        vd = nov(); a = reg(); b = reg()
        if f == 'e':
            e = lm + 1 - sew
            if (e < -3 or e > 3) and not any_: return None
            g = 1 << min(max(e, 0), 3)
            for _ in range(999):
                vd = nov(); a = reg(); b = R.randrange(0, 32, g)
                if any_ or (vd != a and (b + g <= vd or vd + l <= b)): break
            return 'vrgatherei16.vv v%d, v%d, v%d%s' % (vd, a, b, m)
        while vd in (a, b if f == 'v' else -1) and not any_: vd = nov(); a = reg(); b = reg()
        if f == 'v' and R.random() < .8 and b != 0:
            if R.random() < .4: p('vid.v v%d' % b)
            else: p('li x28, %d\nvand.vx v%d, v%d, x28' % (n * R.choice([1, 1, 2]) - 1, b, reg()))
            if R.random() < .3: p('vrsub.vi v%d, v%d, %d' % (b, b, R.randint(0, 15)))
        if f == 'x' and R.random() < .7: r = R.choice(D); p('li %s, %d' % (r, R.randint(0, n))); return 'vrgather.vx v%d, v%d, %s%s' % (vd, a, r, m)
        return 'vrgather.v%s v%d, v%d, %s%s' % (f, vd, a, 'v%d' % b if f == 'v' else R.choice(D) if f == 'x' else R.randint(0, 31), m)
    if k < .67:
        for _ in range(999):
            vd = reg(); a = reg(); b = one()
            if any_ or (vd != a and not vd <= b < vd + l): break
        return 'vcompress.vm v%d, v%d, v%d' % (vd, a, b)
    if k < .76: return '%s.mm v%d, v%d, v%d' % (R.choice(['vmand', 'vmnand', 'vmandn', 'vmxor', 'vmor', 'vmnor', 'vmorn', 'vmxnor']), R.choice([0, one()]), one(), one())
    if k < .82:
        vd = R.randint(1 if m else 0, 31); a = one()
        while a == vd and not any_: a = one()
        return '%s.m v%d, v%d%s' % (R.choice(['vmsbf', 'vmsif', 'vmsof']), vd, a, m)
    if k < .87: return 'vid.v v%d%s' % (nov(), m)
    if k < .90:
        for _ in range(999):
            vd = nov(); a = one()
            if any_ or not vd <= a < vd + l: break
        return 'viota.m v%d, v%d%s' % (vd, a, m)
    if k < .94: return '%s.m %s, v%d%s' % (R.choice(['vcpop', 'vfirst']), R.choice(D + ['x0']), one(), m)
    op = R.choice(['vdivu', 'vdiv', 'vremu', 'vrem']); f = form('vx')
    return '%s.v%s v%d, v%d, %s%s' % (op, f, nov(), reg(), src(f), m)


def vins():
    k = R.random()
    if R.random() < .3 and not vill:
        r = v32(mask())
        if r: return r
    if R.random() < .38 and not vill:
        r = v31(mask()) if R.random() < .6 else None
        if r: return r
        m = mask(); vd = reg()
        if m and vd == 0: vd = 1 << max(lm, 0)
        op = R.choice(list(FIX)); f = form(FIX[op]); s = src(f)
        if op in ('vssrl', 'vssra') and f == 'i': s = str(R.randint(0, 31))
        return '%s.v%s v%d, v%d, %s%s' % (op, f, vd, reg(), s, m)
    m = mask()
    vd = reg()
    if m and vd == 0 and not (ILL and R.random() < .1): vd = max(1 << max(lm, 0), 1)
    if k < .42:
        op = R.choice(list(V3)); f = form(V3[op]); s = src(f)
        if op in ('vsll', 'vsrl', 'vsra') and f == 'i': s = str(R.randint(0, 31))
        return '%s.v%s v%d, v%d, %s%s' % (op, f, vd, reg(), s, m)
    if k < .60:
        op = R.choice(list(CMP)); f = form(CMP[op])
        a = reg(); s = src(f); b = int(s[1:]) if f == 'v' else -1
        d = R.choice([0, a, R.randint(0, 31), R.randint(0, 31)])
        if not (ILL and R.random() < .1):
            g = 1 << max(lm, 0)
            for _ in range(99):
                if (d == a or not a <= d < a + g) and (b < 0 or d == b or not b <= d < b + g): break
                d = R.randint(0, 31)
        return '%s.v%s v%d, v%d, %s%s' % (op, f, d, a, s, m)
    if k < .70:
        op = R.choice(['vadc', 'vsbc', 'vmerge', 'vmadc', 'vmsbc']); f = form('vx' if op in ('vsbc', 'vmsbc') else 'vxi')
        a = reg(); s = src(f); b = int(s[1:]) if f == 'v' else -1
        if op[1] == 'm' and op != 'vmerge':
            d = R.choice([0, a, R.randint(0, 31)]); g = 1 << max(lm, 0)
            for _ in range(99):
                if (d == a or not a <= d < a + g) and (b < 0 or d == b or not b <= d < b + g): break
                d = R.randint(0, 31)
            c = R.random() < .6
            return '%s.v%s%s v%d, v%d, %s%s' % (op, f, 'm' if c else '', d, a, s, ', v0' if c else '')
        if vd == 0: vd = 1 << max(lm, 0)
        return '%s.v%sm v%d, v%d, %s, v0' % (op, f, vd, a, s)
    if k < .78:
        f = form('vxi'); return 'vmv.v.%s v%d, %s' % (f, reg(), src(f))
    if k < .81: return 'vmv.s.x v%d, %s' % (R.randint(0, 31), R.choice(D))
    if k < .84:
        g = R.randint(0, 3); return 'vmv%dr.v v%d, v%d' % (1 << g, reg(g), reg(g))
    if k < .88: return 'vmv.x.s %s, v%d' % (R.choice(D + ['x0']), R.randint(0, 31))
    op = R.choice(MUL); f = form('vx')
    if op[-1] in 'lhu' or op == 'vmulhsu': return '%s.v%s v%d, v%d, %s%s' % (op, f, vd, reg(), src(f), m)
    return '%s.v%s v%d, %s, v%d%s' % (op, f, vd, src(f), reg(), m)


def addr(al):                                 # x28: a place in the window, a multiple of 1 << al mostly
    k = R.random()
    if k < .35:                               # a page's end
        o = R.choice([1, 1, 1, 2, 5]) * 4096 + R.randint(-40, 8) * 8
    elif k < .80:                             # a few lines, everything meets there
        o = R.randint(0, 48) * 8
    elif k < .93:                             # the same lines of the D$'s sets, other tags
        o = R.randrange(NP) * 4096 % (NP * 4096 - 4096) + R.randint(0, 24) * 8
    else: o = R.randrange(0, NP * 4096 - 4096) & ~7      # (up to 0x7f8 more, and 256 bytes: the handler knows no page after the last)
    if al < 3 and R.random() < .6: o += R.randrange(0, 8) >> al << al
    if al and R.random() < .02: o += R.randint(1, 7)
    k = R.random()
    if k < .5: p('li x28, %d\nadd x28, x28, x20' % o)
    else:                                     # known late
        a = R.choice(D)
        p('andi x28, %s, %d' % (a, R.choice([0xf8, 0x78, 0x1f8]) if k < .8 else 0x40))
        if k > .9: p('mul x28, x28, x28\nandi x28, x28, 0x7f8')
        p('li x29, %d\nadd x28, x28, x29\nadd x28, x28, x20' % (o & ~7 if al == 3 else o))


def vmem():
    k = R.random()
    st = R.random() < .5
    if k < .16:                               # whole registers
        g = R.randint(0, 3); e = 0 if st else R.randint(0, 3)
        addr(e)
        p('vs%dr.v v%d, (x28)' % (1 << g, R.randrange(0, 32 >> g) << g) if st else 'vl%dre%d.v v%d, (x28)' % (1 << g, 8 << e, R.randrange(0, 32 >> g) << g))
        return
    if vill: return
    if k < .24:
        addr(0); p('v%sm.v v%d, (x28)' % ('s' if st else 'l', R.randint(0, 31)))
        return
    e = R.choice([e for e in range(4) if -3 <= lm + e - sew <= 3])
    l = max(lm + e - sew, 0)
    m = mask()
    vd = R.randrange(0, 32 >> l) << l
    if m and vd == 0 and not st: vd = 1 << l
    if R.random() < .04: p('csrwi vstart, %d' % R.choice([1, 2, 5, 31]))
    addr(e)
    p('v%se%d.v v%d, (x28)%s' % ('s' if st else 'l', 8 << e, vd, m))


def velem():                                  # by elements (P2 V4): strided, indexed, segments; vle<w>ff
    if vill: return
    st = R.random() < .45
    how = R.choice(['str', 'str', 'idx', 'idx', 'seg', 'ff'])
    if how == 'ff': st = False
    e = R.choice([e for e in range(4) if -3 <= lm + e - sew <= 3])        # the width: the indices' for 'idx'
    el = lm + e - sew
    d, dl = (sew, max(lm, 0)) if how == 'idx' else (e, max(el, 0))
    nf = R.randint(1, 8 >> dl)
    if how in ('str', 'idx', 'ff') and R.random() < .6: nf = 1
    if how == 'seg': nf = max(nf, 2)
    if nf << dl > 8: return
    m = mask()
    def grp(): return R.randrange(0, 33 - (nf << dl), 1 << dl)
    vd = grp()
    while m and vd == 0 and not st: vd = grp()
    al = 0 if R.random() < .03 else d
    top = NP * 4096 - 512
    if how == 'str':
        n = max(1 << max(5 + lm - sew, 0), 1)                              # VLMAX
        big = (top - 4096) // n
        s = R.choice([0, 1, -1, nf, -nf, nf + 1, 2, 3, 8, -8]) << d if R.random() < .6 else R.choice([64, -64, 72, 256, 1024, 4096, -4096, 4104, R.randint(-600, 600), R.randint(-90, 90)])
        s = max(-big, min(big, s)) >> al << al
        lo, hi = (-s * n if s < 0 else 0), top - (s * n if s > 0 else 0)
        o = R.randint(lo, max(lo, hi))
        if R.random() < .4: o = max(lo, min(hi, R.choice([1, 1, 2, 5]) * 4096 + R.randint(-64, 8) * 8))
        if R.random() < .3: o = max(lo, min(hi, R.randint(0, 48) * 8))
        o = o >> al << al
        if s == 0 and R.random() < .5: st2 = 'x0'
        else: p('li x29, %d' % s); st2 = 'x29'
        a = R.choice(D)
        if R.random() < .7: p('li x28, %d\nadd x28, x28, x20' % o)
        else: p('li x28, %d\nadd x28, x28, x20\nxor x28, x28, %s\nmul x30, x28, x28\nxor x28, x28, %s' % (o, a, a))
    elif how == 'idx':
        il = max(el, 0)
        for _ in range(20):
            vs2 = R.randrange(0, 32 >> il) << il
            if R.random() < .3: vs2 = vd >> il << il
            if R.random() < .1: vs2 = (vd + (1 << dl) - (1 << il)) % 32
            ov = vs2 < vd + (nf << dl) and vd < vs2 + (1 << il)
            if vs2 % (1 << il) == 0 and (st or not ov or (nf == 1 and (e == d or (e > d and vs2 == vd) or (e < d and el >= 0 and vd < vs2 and vs2 + (1 << il) == vd + (1 << dl))))): break
        else: return
        mk = R.choice([0xf8, 0x1f8, 0x7f8, 0x3ff8, 0x38, 0xff, 0x1007, 0x3f]) & min((1 << (8 << e)) - 1, 0x3fff) >> al << al
        t = 'm%d' % (1 << el) if el >= 0 else 'mf%d' % (1 << -el)
        u = 'm%d' % (1 << lm) if lm >= 0 else 'mf%d' % (1 << -lm)
        p('li x29, %d\nvsetvli x0, x0, e%d, %s, ta, ma\nvand.vx v%d, v%d, x29\nvsetvli x0, x0, e%d, %s, ta, ma' % (mk, 8 << e, t, vs2, R.choice([vs2, vs2, R.randrange(0, 32 >> il) << il]), 8 << sew, u))
        p('li x28, %d\nadd x28, x28, x20' % (R.choice([0, 4096, 4000, 8184, 12280, R.randrange(0, top - 0x4000)]) >> al << al))
    else: addr(al)
    if R.random() < .04: p('csrwi vstart, %d' % R.choice([1, 2, 5, 31]))
    c = 's' if st else 'l'
    sg = 'seg%d' % nf if nf > 1 else ''
    if how == 'str': p('v%ss%se%d.v v%d, (x28), %s%s' % (c, sg, 8 << e, vd, st2, m))
    elif how == 'idx': p('v%s%sx%sei%d.v v%d, (x28), v%d%s' % (c, R.choice('uo'), sg, 8 << e, vd, vs2, m))
    elif how == 'seg': p('v%s%se%d.v v%d, (x28)%s' % (c, sg, 8 << e, vd, m))
    else:
        p('vl%se%dff.v v%d, (x28)%s' % (sg, 8 << e, vd, m))
        if R.random() < .3: p('csrr %s, vl' % R.choice(D))


def smem():
    k = R.random()
    a = R.choice(D)
    if k < .45: s = R.randint(0, 3); addr(s); p('%s %s, 0(x28)' % (R.choice([('lb', 'lbu'), ('lh', 'lhu'), ('lw', 'lwu'), ('ld', 'ld')][s]), a))
    elif k < .85: s = R.randint(0, 3); addr(s); p('s%s %s, 0(x28)' % ('bhwd'[s], a))
    elif k < .90: addr(3); p('fld f%d, 0(x28)' % R.randint(0, 7))
    elif k < .95: addr(3); p('fsd f%d, 0(x28)' % R.randint(0, 7))
    elif k < .98: addr(3); p('amo%s.d %s, %s, (x28)' % (R.choice(['add', 'swap', 'xor']), a, R.choice(D)))
    else: addr(3); p('cbo.zero (x28)')


def pte():
    i = R.randrange(NP)
    pg = '(buf + %d)' % (4096 * (i if R.random() < .7 else R.randrange(NP)))
    f = R.choice([0xd7] * 5 + [0xd3, 0xd9, 0xd6, 0x97, 0x57, 0xc7, 0x17])     # R only, X only, V, A, D missing, not U's
    p('la x28, pt0 + %d\nla x29, %s\nsrli x29, x29, 2\nori x29, x29, 0x%x' % (8 * i, pg, f))
    if R.random() < .6: p('sd x29, 0(x28)\nsfence.vma')
    else:
        global sew, lm, vill
        p('vsetivli x0, 1, e64, m1, ta, ma\nvmv.s.x v%d, x29\nvse64.v v%d, (x28)\nsfence.vma%s' % ((R.randint(0, 31),) * 2 + (R.choice(['', ' x0, x0']),)))
        sew, lm, vill = 3, 0, False


def odd():                                    # instructions that are not there
    f6, f3, vm, vs2 = R.choice([(0b000010, 3, 1, None), (0b000011, 0, 1, None), (0b000100, 3, 1, None), (0b000101, 3, 1, None),
        (0b000110, 3, 1, None), (0b000111, 3, 1, None), (0b011010, 3, 1, None), (0b011011, 3, 1, None), (0b011110, 0, 1, None),
        (0b011111, 0, 1, None), (0b010000, 0, 1, None), (0b010000, 4, 1, None), (0b010000, 3, 1, None), (0b010010, 0, 1, None), (0b010010, 3, 0, None),
        (0b010011, 3, 1, None), (0b010111, 0, 1, 3), (0b010111, 4, 1, 8), (0b010111, 3, 1, 1), (0b010000, 6, 1, 4), (0b010000, 6, 0, 0),
        (0b010000, 2, 0, None), (0b010000, 2, 1, None), (0b101100, 2, 1, None), (0b101100, 6, 1, None), (0b000001, 3, 1, None), (0b100111, 3, 0, None), (0b100111, 3, 1, None),
        (0b100010, 3, 1, None), (0b100011, 3, 1, None), (0b110000, 3, 1, None), (0b111000, 3, 1, None), (0b111001, 2, 1, None), (0b111001, 6, 1, None),
        (0b111110, 2, 1, None), (0b010010, 6, 1, None), (0b010010, 2, 1, None), (0b110110, 3, 1, None),
        (0b001110, 2, 1, None), (0b001111, 2, 1, None), (0b001111, 0, 1, None), (0b001100, 2, 1, None), (0b010111, 2, 0, 5), (0b011001, 2, 0, 5), (0b011101, 6, 1, 5),
        (0b010100, 2, 1, 3), (0b010100, 6, 1, 3), (0b000000, 6, 1, None), (0b110001, 4, 1, None), (0b100000, 3, 1, None), (0b001101, 2, 1, None)])
    vs1 = R.choice(D)[1:] if f3 >= 4 else reg()
    if f6 == 0b010000 and f3 == 2: vs1 = 0 if not vm else R.choice([1, 15, 18, 24, 31])
    if f6 == 0b010100 and f3 == 2: vs1 = R.choice([0, 4, 7, 9, 17, 18, 31])
    if f6 == 0b100111: vs1 = R.choice([2, 4, 5, 6, 8, 9, 31]) if vm else R.choice([0, 1, 3, 7])
    if f6 == 0b010010 and f3 == 2: vs1 = R.choice([0, 1, 8, 9, 18, 31])
    p('.word 0x%08x # odd' % (0x57 | f6 << 26 | vm << 25 | (reg() if vs2 is None else vs2) << 20 | int(vs1) << 15 | f3 << 12 | R.randint(0, 31) << 7))


def rawm():                                   # any encoding of a load or a store: with vl 0, or the whole registers'
    vset(True)
    p('vsetivli x0, 0, e%d, %s, ta, ma' % (8 << sew, 'm%d' % (1 << lm) if lm >= 0 else 'mf%d' % (1 << -lm)))
    for _ in range(20):
        w = R.choice([0, 5, 6, 7])
        mop = R.randrange(4)
        g = max(R.choice([lm, lm + R.choice([0, 1, 2, 3]) - sew, 0]), 0) % 4
        vd = R.randrange(0, 32 >> g) << g if R.random() < .9 else R.randrange(32)
        vs2 = (vd + R.choice([0, 0, 1, 2, 3, 4, 6, 7, 8, 12, -1, -2, -4, -8])) % 32 if R.random() < .6 else R.randrange(0, 32 >> g) << g
        if mop == 0: vs2 = R.choice([0, 0, 0, 8, 11, 16, 16, R.randrange(32)])
        nf = R.choice([0, 0, 0, 1, 1, 2, 3, 7, R.randrange(8)])
        p('.word 0x%08x' % ((0x27 if R.random() < .35 else 0x07) | nf << 29 | (R.random() < .02) << 28 | mop << 26 | (R.random() < .6) << 25 | vs2 << 20 | 20 << 15 | w << 12 | vd << 7))


def raws():                                   # any encoding (vl)
    if R.random() < .3: return rawm()
    vset(True)
    if R.random() < .7: p('vsetivli x0, %d, e%d, %s, ta, ma' % (R.randint(1, 9), 8 << sew, 'm%d' % (1 << lm) if lm >= 0 else 'mf%d' % (1 << -lm)))
    for _ in range(20):
        f3 = R.choice([0, 0, 2, 2, 2, 3, 4, 6, 6])
        f6 = R.randrange(64) if R.random() < .7 else R.choice([16, 18, 20, 39] if f3 in (2, 3) else [14, 12, 48, 49])
        g = max(R.choice([lm, lm, lm, lm + 1, lm - 1]), 0) % 4
        def r(): return R.randrange(0, 32 >> g) << g
        vd = r()
        def s(): return r() if R.random() < .5 else (vd + R.choice([0, 0, 1, 2, 3, 4, 6, 7, 8, -1, -2, -4, -8])) % 32
        vs1, vs2 = s(), s()
        if R.random() < .15: vd = R.randrange(32)
        if R.random() < .08: vs2 = 0
        if R.random() < .08: vs1 = R.randrange(32)
        if f3 >= 4: vs1 = int(R.choice(D)[1:])
        elif f3 == 2 and f6 in (16, 18, 20) and R.random() < .9: vs1 = R.choice({16: [0, 16, 17], 18: [2, 3, 4, 5, 6, 7], 20: [1, 2, 3, 16, 17]}[f6])
        elif f3 == 3 and f6 == 39 and R.random() < .9: vs1 = R.choice([0, 1, 3, 7])
        if f3 == 0 and f6 == 14 and R.random() < .6:                       # vrgatherei16: the indices' group and vd's
            l, e = max(lm, 0), max(min(lm + 1 - sew, 3), 0)
            vd = R.randrange(0, 32 >> l) << l
            vs1 = ((vd + R.randrange(1 << l)) >> e << e) if R.random() < .7 else (R.randrange(0, 32 >> e) << e)
            vs2 = R.randrange(0, 32 >> l) << l
        if f3 == 2 and f6 == 16: vd = int(R.choice(D)[1:])                 # (vd is an x register)
        p('.word 0x%08x' % (0x57 | f6 << 26 | (R.random() < .6) << 25 | vs2 << 20 | vs1 << 15 | f3 << 12 | vd << 7))


def scalar():
    a, b, c = R.choice(D), R.choice(D), R.choice(D)
    k = R.random()
    if k < .5: p('%s %s, %s, %s' % (R.choice(['add', 'sub', 'xor', 'sh1add', 'and', 'or', 'sltu']), a, b, c))
    elif k < .6: p('%s %s, %s, %s' % (R.choice(['mul', 'sll', 'max', 'rol']), a, b, c))
    elif k < .65: p('%s %s, %s, %s' % (R.choice(['div', 'remu', 'divw']), a, b, c))
    elif k < .75: p('andi x28, %s, 0x7f8\nadd x28, x28, x20\nld %s, 0(x28)' % (b, a))
    elif k < .83: p('andi x28, %s, 0x7f8\nadd x28, x28, x20\nsd %s, 0(x28)' % (b, a))
    elif k < .88: p('li %s, %d' % (a, val()))
    elif k < .92: p('fmv.d.x f%d, %s' % (R.randint(0, 7), a))
    elif k < .96: p('fmv.x.d %s, f%d' % (a, R.randint(0, 7)))
    else: p('fadd.d f%d, f%d, f%d' % tuple(R.randint(0, 7) for _ in range(3)))


def csr():
    k = R.random()
    d = R.choice(D)
    if k < .5: p('csrr %s, %s' % (d, R.choice(['vl', 'vtype', 'vlenb', 'vstart', 'vxsat', 'vxrm', 'vcsr', 'fcsr', 'mstatus', 'sstatus'])))
    elif k < .75: p('%s %s, %s, %s' % (R.choice(['csrrw', 'csrrs', 'csrrc']), d, R.choice(['vxsat', 'vxrm', 'vcsr']), R.choice(D)))
    elif k < .8: p('%s vcsr, %d' % (R.choice(['csrwi', 'csrsi', 'csrci']), R.randint(0, 7)))
    elif k < .9: p('fence')
    elif k < .93: p('cbo.zero (x20)')
    elif k < .96: p('amoadd.d %s, %s, (x20)' % (d, R.choice(D)))
    elif ILL: p('%s %s, %s' % (R.choice(['csrw', 'csrs']), R.choice(['vl', 'vtype', 'vlenb']), d))
    else: p('fence.i')


def piece(depth=0):
    global lab, vson
    if kind == 'vl': return raws()
    if MEM and R.random() < .62:
        k = R.random()
        if PG and k < .06: return pte()
        if PG and k < .075: return p('la x28, buf + %d\nsrli x28, x28, 2\nori x28, x28, 0x1ff\nli x29, 0x%x\ncsrw pmpaddr0, x28\ncsrw pmpcfg0, x29' % (4096 * R.randrange(NP), 0x1f18 | R.choice([0, 1, 3, 4, 7])))
        if PG and k < .09: return p('li x28, 0x80000\n%s mstatus, x28' % R.choice(['csrs', 'csrc']))
        for _ in range(R.choice([1, 1, 1, 2, 3, 8 if k < .2 else 2])): (smem if R.random() > .6 else velem if R.random() < (.75 if ELS else .12) else vmem)()
        return
    k = R.random()
    if k < .16: vset()
    elif k < .56:
        for _ in range(R.choice([1, 1, 2, 3])): p(vins())
    elif k < .74:
        for _ in range(R.randint(1, 3)): scalar()
    elif k < .79: csr()
    elif k < .84:                             # a value of a vector register, used at once
        a = R.choice(D)
        if vill: return
        p('vmv.x.s %s, v%d' % (a, R.randint(0, 31)))
        p(R.choice(['add %s, %s, %s' % (R.choice(D), a, R.choice(D)), 'vadd.vx v%d, v%d, %s' % (reg(), reg(), a),
                    'andi x28, %s, 0x7f8\nadd x28, x28, x20\nld %s, 0(x28)' % (a, R.choice(D))]))
    elif k < .87 and not depth:               # a run of long ones: the queue fills
        vset(True)
        for _ in range(R.randint(12, 30)): p(vins())
    elif k < .97 and not depth:               # a branch on data
        lab += 1; l = lab
        a = R.choice(D)
        if R.random() < .5 and not vill: p('vmv.x.s %s, v%d' % (a, R.randint(0, 31)))
        if R.random() < .3: p('mul %s, %s, %s' % (a, a, R.choice(D)))
        p('andi x28, %s, %d' % (a, R.choice([1, 1, 2, 3, 4])))
        p('%s x28, %df' % (R.choice(['beqz', 'bnez']), l))
        for _ in range(R.randint(1, 6)): piece(1)
        p('%d:' % l)
        vset(True)
    elif ILL:
        j = R.random()
        if j < .5: odd()
        elif j < .8: p('csrwi vstart, %d' % R.choice([0, 1, 5, 31]))
        elif not depth:
            p('li x28, 0x600\ncsrc mstatus, x28'); vson = False
            for _ in range(R.randint(1, 5)): piece(1)
            p('li x28, 0x%x\ncsrs mstatus, x28' % R.choice([0x200, 0x400, 0x600])); vson = True
            vset(True)
    else: p(vins())


p('.section .text.init\n.globl _start\n.option norvc\n_start:' if R.random() < .3 else '.section .text.init\n.globl _start\n_start:')
p('la x28, handler\ncsrw mtvec, x28\nli x28, 0x%x\ncsrs mstatus, x28' % (0x2000 | R.choice([0x200, 0x400, 0x600])))
for i, r in enumerate(D): p('li %s, %d' % (r, val()))
for i in range(8): p('fmv.d.x f%d, %s' % (i, D[i]))
p('la x20, buf')
if PG:
    p('li x28, -1\ncsrw pmpaddr1, x28\nli x28, 0x1f00\ncsrw pmpcfg0, x28')
    p('la x28, pt2\nsrli x28, x28, 12\nli x29, 8 << 60\nor x28, x28, x29\ncsrw satp, x28\nsfence.vma')
    p('la x28, buf\nla x29, pt0\nli x27, %d\n7: srli x5, x28, 2\nori x5, x5, 0xd7\nsd x5, 0(x29)\nsd x5, 1024(x29)' % NP)
    p('li x5, 4096\nadd x28, x28, x5\naddi x29, x29, 8\naddi x27, x27, -1\nbnez x27, 7b')
    p('la x28, pt1\nsrli x28, x28, 2\nori x28, x28, 1\nla x29, pt2\nsd x28, 8(x29)\nli x28, 0x200000df\nsd x28, 16(x29)')
    p('la x28, pt0\nsrli x28, x28, 2\nori x28, x28, 1\nla x29, pt1\nsd x28, 0(x29)')
    p('li x28, 0x1800\ncsrc mstatus, x28\nli x28, 0x20000\ncsrs mstatus, x28\nsfence.vma\nli x20, 0x40000000')
# every element of every register: vl from 32 down to 1 over 4 groups of 8
p('li x27, 32\nli x28, 0x9E3779B97F4A7C15\n9:\nvsetvli x0, x27, e64, m8, tu, mu')
for i, v in enumerate((0, 8, 16, 24)): p('mul x5, x5, x28\naddi x5, x5, %d\nvmv.v.x v%d, x5' % (2 * i + 1, v))
p('addi x27, x27, -1\nbnez x27, 9b')
p('li x28, 0xA88\ncsrw mie, x28\ncsrsi mstatus, 8')
p('li x27, %d\nloop:' % (1 if kind == 'vl' else R.randint(3, 6)))
vset(True)
for _ in range(n): piece()
if MEM:                                       # the hot part read again by scalars, more by vectors
    vset(True)
    p('mv x28, x20\nli x29, 100\n6: ld x5, 0(x28)\nxor x6, x6, x5\naddi x28, x28, 8\naddi x29, x29, -1\nbnez x29, 6b')
    p('mv x28, x20\nli x29, 28\n6: vl8re8.v v8, (x28)\nvadd.vv v0, v0, v8\naddi x28, x28, 256\naddi x29, x29, -1\nbnez x29, 6b')
p('addi x27, x27, -1\nbeqz x27, 8f\nj loop\n8:')
p('csrci mstatus, 8\nli x28, 0x600\ncsrs mstatus, x28\nfence\ncsrr x5, vl\ncsrr x6, vtype\ncsrr x7, vstart\ncsrr x8, vcsr\ncsrr x9, mstatus\nfence\nfence')
p('.globl pass\npass: j pass')
if PG: p('.align 2\nhandler:\ncsrr x31, mcause\nbltz x31, 1f\nandi x31, x31, 5\naddi x31, x31, -5\nbeqz x31, 2f\ncsrr x31, mepc\naddi x31, x31, 4\ncsrw mepc, x31\n1: mret\n'
         '2: csrwi pmpcfg0, 0\nli x31, 0x1f00\ncsrw pmpcfg0, x31\ncsrr x31, mtval\nsrli x31, x31, 12\nandi x31, x31, 15\nla x30, pt0\nsh3add x30, x31, x30\nld x31, 1024(x30)\nsd x31, 0(x30)\nsfence.vma\nmret')
else: p('.align 2\nhandler:\ncsrr x31, mcause\nbltz x31, 1f\ncsrr x31, mepc\naddi x31, x31, 4\ncsrw mepc, x31\n%s\n1: mret' % R.choice(['', 'csrr x31, mtval', 'csrr x31, mstatus']))
p('.section .tohost,"aw"\n.align 6\n.globl tohost\ntohost: .dword 0\n.align 6\n.globl fromhost\nfromhost: .dword 0')
p('.data\n.align %d\nbuf:' % (12 if MEM else 6))
for _ in range(NP * 512 if MEM else 256): p('.dword 0x%x' % R.getrandbits(64))
if MEM: p('.zero 4096')
if PG: p('.align 12\npt2: .zero 4096\npt1: .zero 4096\npt0: .zero 4096')
print('\n'.join(out))
