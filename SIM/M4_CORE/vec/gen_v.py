#!/usr/bin/env python3
#---------------------------------------------------------------------------
# gen_v.py : random programs of vector instructions (P2 V1.3; Plan/P2.md 8.3), ending at the symbol `pass`
#
#   ./gen_v.py <kind> <seed> <n> > prog.S
#     vi   a loop of n pieces run 3 to 6 times: vset* of every kind (vsetvli, vsetivli, vsetvl; AVL from registers,
#          x0, constants; reserved vtypes), the integer instructions of V1 (ALU, compares, carries, merges, moves,
#          multiplies up to SEW 32), masked or not, vmv.x.s into scalar chains and branches, scalar operands from
#          loads, multiplies and divides, runs of long ones (LMUL 8: the queue of M4_VFE fills), forward branches on
#          data over vector instructions (mispredicted ones), the vector CSRs, fences, cbo.zero, atomics
#     vx   the same with illegal ones: registers not aligned to LMUL, v0 written under a mask, a mask inside a
#          source, forms that do not exist, vill, vstart not 0, writes of read-only CSRs, mstatus.VS off for a while
#
# The handler steps over an instruction that trapped, and returns from an interrupt (run with -irq). What vtype holds is
# known here at every place (a branch's target starts with a vsetvli): multiplies at SEW 64 (not there before V3) are
# not made. Registers: x5 .. x15 data, x20 a buffer, x27 the loop count, x28 x29 for a piece, x30 x31 the handler's
#---------------------------------------------------------------------------
import random, sys

kind, seed, n = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
R = random.Random(kind + str(seed))
ILL = kind == 'vx'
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
MUL = ['vmul', 'vmacc', 'vnmsac', 'vmadd', 'vnmsub']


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


def vins():
    k = R.random()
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
    if k < .90 or (sew == 3 and not vill): return 'vmv.x.s %s, v%d' % (R.choice(D + ['x0']), R.randint(0, 31))
    op = R.choice(MUL); f = form('vx')
    if op == 'vmul': return 'vmul.v%s v%d, v%d, %s%s' % (f, vd, reg(), src(f), m)
    return '%s.v%s v%d, %s, v%d%s' % (op, f, vd, src(f), reg(), m)


def odd():                                    # instructions that are not there
    f6, f3, vm, vs2 = R.choice([(0b000010, 3, 1, None), (0b000011, 0, 1, None), (0b000100, 3, 1, None), (0b000101, 3, 1, None),
        (0b000110, 3, 1, None), (0b000111, 3, 1, None), (0b011010, 3, 1, None), (0b011011, 3, 1, None), (0b011110, 0, 1, None),
        (0b011111, 0, 1, None), (0b010000, 0, 1, None), (0b010000, 4, 1, None), (0b010000, 3, 1, None), (0b010010, 0, 1, None), (0b010010, 3, 0, None),
        (0b010011, 3, 1, None), (0b010111, 0, 1, 3), (0b010111, 4, 1, 8), (0b010111, 3, 1, 1), (0b010000, 6, 1, 4), (0b010000, 6, 0, 0),
        (0b010000, 2, 0, None), (0b101100, 2, 1, None), (0b101100, 6, 1, None), (0b000001, 3, 1, None), (0b100111, 3, 0, None), (0b100111, 3, 1, None)])
    vs1 = R.choice(D)[1:] if f3 >= 4 else reg()
    if f6 == 0b010000 and f3 == 2: vs1 = 0
    if f6 == 0b100111: vs1 = R.choice([2, 4, 5, 6, 8, 9, 31]) if vm else R.choice([0, 1, 3, 7])
    if f6 == 0b101100 and f3 == 6 and False: return
    p('.word 0x%08x # odd' % (0x57 | f6 << 26 | vm << 25 | (reg() if vs2 is None else vs2) << 20 | int(vs1) << 15 | f3 << 12 | R.randint(0, 31) << 7))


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
# every element of every register: vl from 32 down to 1 over 4 groups of 8
p('li x27, 32\nli x28, 0x9E3779B97F4A7C15\n9:\nvsetvli x0, x27, e64, m8, tu, mu')
for i, v in enumerate((0, 8, 16, 24)): p('mul x5, x5, x28\naddi x5, x5, %d\nvmv.v.x v%d, x5' % (2 * i + 1, v))
p('addi x27, x27, -1\nbnez x27, 9b')
p('li x28, 0xA88\ncsrw mie, x28\ncsrsi mstatus, 8')
p('li x27, %d\nloop:' % R.randint(3, 6))
vset(True)
for _ in range(n): piece()
p('addi x27, x27, -1\nbeqz x27, 8f\nj loop\n8:')
p('csrci mstatus, 8\nli x28, 0x600\ncsrs mstatus, x28\nfence\ncsrr x5, vl\ncsrr x6, vtype\ncsrr x7, vstart\ncsrr x8, vcsr\ncsrr x9, mstatus\nfence\nfence')
p('.globl pass\npass: j pass')
p('.align 2\nhandler:\ncsrr x31, mcause\nbltz x31, 1f\ncsrr x31, mepc\naddi x31, x31, 4\ncsrw mepc, x31\n%s\n1: mret' % R.choice(['', 'csrr x31, mtval', 'csrr x31, mstatus']))
p('.section .tohost,"aw"\n.align 6\n.globl tohost\ntohost: .dword 0\n.align 6\n.globl fromhost\nfromhost: .dword 0')
p('.data\n.align 6\nbuf:')
for _ in range(256): p('.dword 0x%x' % R.getrandbits(64))
print('\n'.join(out))
