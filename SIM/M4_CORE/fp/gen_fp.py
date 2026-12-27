#!/usr/bin/env python3
#---------------------------------------------------------------------------
# gen_fp.py : S4.2's test programs (Plan/P1.md 8.32): random programs with floating
# point, ending at the symbol `pass` as ../s1/gen_s1.py's.
#
#   ./gen_fp.py <kind> <seed> <n> > prog.S
#     fp   a loop of n instructions run 3 to 9 times: F, D, Zfh and Zfa operations with every
#          rounding mode, on a few registers (chains) or many, on values of a table (the special
#          ones of the three formats, NaN boxed or not); FP loads and stores of the three sizes beside
#          integer ones at the same few addresses (forwarded, partly covered); moves and conversions
#          to and from the integer registers, compares with branches on them (mispredicted: the
#          FP queue and the units are cleared of what is younger); divides beside runs of adds;
#          reads and writes of fflags, frm, fcsr
#     fx   the same with more CSR instructions and with traps: mstatus.FS off, initial, clean (what follows
#          is illegal, or makes it dirty), frm 5 to 7 (dynamic rounding illegal), reserved static modes, reserved
#          encodings, misaligned FP loads and stores. The handler goes on after the instruction, with FS on.
#          Interrupts are on (tb_core -irq)
#
# x5, x6: scratch; x8, x9: the table, the memory they share; x10 .. x25: data; x27: the loop; x28 .. x31: the handler
#---------------------------------------------------------------------------
import random
import sys

kind, seed, n = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
rnd = random.Random(seed * 1000003 + {'fp': 0, 'fx': 1}[kind])
P = print
SUF = {0: 's', 1: 'd', 2: 'h'}
RM = ['rne', 'rtz', 'rdn', 'rup', 'rmm']
SP = {
    's': [0, 0x80000000, 0x3f800000, 0xbf800000, 0x7f800000, 0xff800000, 0x7fc00000, 0x7f800001, 0xffbfffff, 1, 0x80000001, 0x007fffff, 0x00800000,
          0x7f7fffff, 0x4f000000, 0xcf000000, 0x5f000000, 0xdf000000, 0x4effffff, 0x33800000, 0x3f000000, 0x3fc00000, 0x40200000, 0x477fe000, 0x33000001],
    'd': [0, 1 << 63, 0x3ff0 << 48, 0xbff0 << 48, 0x7ff0 << 48, 0xfff0 << 48, 0x7ff8 << 48, (0x7ff0 << 48) + 1, 1, (1 << 63) + 1, (1 << 52) - 1, 1 << 52,
          0x7fefffffffffffff, 0x41e0000000000000, 0xc1e0000000000000, 0x43e0000000000000, 0xc3e0000000000000, 0x3fe0000000000000, 0x3ff8000000000000,
          0x47efffffe0000000, 0x47efffffefffffff, 0x47effffff0000000, 0x36a0000000000000, 0x3690000000000000, 0x3810000000000000, 0x41dfffffffc00000],
    'h': [0, 0x8000, 0x3c00, 0xbc00, 0x7c00, 0xfc00, 0x7e00, 0x7c01, 1, 0x8001, 0x3ff, 0x400, 0x7bff, 0x3800, 0x3e00, 0x4100, 0x7800],
}


def val():
    f = rnd.choice('sssdddh')
    v = rnd.choice(SP[f]) if rnd.random() < 0.5 else None
    if v is None:                                # ordinary numbers of near exponents, sometimes any bits
        b, e, m = {'s': (31, 23, 127), 'd': (63, 52, 1023), 'h': (15, 10, 15)}[f]
        v = rnd.getrandbits(b + 1) if rnd.random() < 0.2 else \
            (rnd.getrandbits(1) << b) | ((m + rnd.randint(-4, 6)) << e) | (rnd.getrandbits(e) if rnd.random() < 0.7 else rnd.getrandbits(3) << (e - 3))
    if f == 's' and rnd.random() < 0.93: v |= 0xffffffff << 32
    if f == 'h' and rnd.random() < 0.93: v |= 0xffffffffffff << 16
    return v


X = ['x%d' % i for i in range(10, 26)]
F = ['f%d' % i for i in range(32)]
few = rnd.sample(F, rnd.randint(3, 8))
FMTW = rnd.choice([(5, 5, 2), (1, 8, 1), (8, 1, 1), (2, 2, 6)])


def fr(): return rnd.choice(few if rnd.random() < 0.6 else F)
def xr(): return rnd.choice(X)
def fmt(): return rnd.choices('sdh', FMTW)[0]
def rm(): return '' if rnd.random() < 0.6 else ', ' + rnd.choice(RM)


def arith(w=None):
    f = fmt()
    k = rnd.random()
    if k < 0.40: return 'f%s.%s %s, %s, %s%s' % (rnd.choice(['add', 'sub', 'mul']), f, fr(), fr(), fr(), rm())
    if k < 0.65: return 'f%s.%s %s, %s, %s, %s%s' % (rnd.choice(['madd', 'msub', 'nmadd', 'nmsub']), f, fr(), fr(), fr(), fr(), rm())
    if k < 0.69: return 'fdiv.%s %s, %s, %s%s' % (f, fr(), fr(), fr(), rm())
    if k < 0.72: return 'fsqrt.%s %s, %s%s' % (f, fr(), fr(), rm())
    if k < 0.80: return 'f%s.%s %s, %s, %s' % (rnd.choice(['sgnj', 'sgnjn', 'sgnjx', 'min', 'max', 'minm', 'maxm']), f, fr(), fr(), fr())
    if k < 0.88:
        g = rnd.choice([x for x in 'sdh' if x != f])
        ex = {('s', 'h'), ('d', 's'), ('d', 'h')}                                        # (exact: the assembler takes no mode)
        return 'fcvt.%s.%s %s, %s%s' % (f, g, fr(), fr(), '' if (f, g) in ex else rm())
    if k < 0.94: return 'fround%s.%s %s, %s%s' % (rnd.choice(['', 'nx']), f, fr(), fr(), rm())
    return 'fli.%s %s, %s' % (f, fr(), rnd.choice(['-1.0', 'min', '0.00390625', '0.25', '0.5', '0.75', '1.0', '1.5', '2.0', '3.0', '8.0', '128.0', 'inf', 'nan']))


def cross():
    f = fmt()
    k = rnd.random()
    if k < 0.25: return 'f%s.%s %s, %s, %s' % (rnd.choice(['eq', 'lt', 'le', 'leq', 'ltq']), f, xr(), fr(), fr())
    if k < 0.32: return 'fclass.%s %s, %s' % (f, xr(), fr())
    if k < 0.55: return 'fcvt.%s.%s %s, %s%s' % (rnd.choice(['w', 'wu', 'l', 'lu']), f, rnd.choice(X + ['x0']), fr(), rm() or ', rtz')
    if k < 0.60: return 'fcvtmod.w.d %s, %s, rtz' % (xr(), fr())
    if k < 0.80:
        i = rnd.choice(['w', 'wu', 'l', 'lu'])
        return 'fcvt.%s.%s %s, %s%s' % (f, i, fr(), rnd.choice(X + ['x0']), '' if f == 'd' and i[0] == 'w' else rm())
    m = {'s': 'w', 'd': 'd', 'h': 'h'}[f]
    if k < 0.90: return 'fmv.x.%s %s, %s' % (m, xr(), fr())
    return 'fmv.%s.x %s, %s' % (m, fr(), xr())


HOT = rnd.randint(2, 12)


def mem(mis=False):
    f = fmt()
    z = {'s': 4, 'd': 8, 'h': 2}[f]
    k = rnd.random()
    if mis: return 'f%s%s %s, %d(x9)' % (rnd.choice('ls'), {'s': 'w', 'd': 'd', 'h': 'h'}[f], fr(), rnd.randrange(64) * 8 + rnd.randrange(1, z))
    off = lambda z: (rnd.randrange(HOT) * 8 if rnd.random() < 0.7 else rnd.randrange(256) * 8) + rnd.randrange(8 // z) * z
    if k < 0.30: return 'f%s %s, %d(x8)' % ({'s': 'lw', 'd': 'ld', 'h': 'lh'}[f], fr(), rnd.randrange(255) * 8)        # the table
    if k < 0.52: return 'f%s %s, %d(x9)' % ({'s': 'lw', 'd': 'ld', 'h': 'lh'}[f], fr(), off(z))
    if k < 0.80: return 'f%s %s, %d(x9)' % ({'s': 'sw', 'd': 'sd', 'h': 'sh'}[f], fr(), off(z))
    z, l = rnd.choice([(1, 'lbu'), (2, 'lh'), (4, 'lw'), (4, 'lwu'), (8, 'ld'), (1, 'sb'), (2, 'sh'), (4, 'sw'), (8, 'sd')])
    return '%s %s, %d(x9)' % (l, 'x0' if l[0] == 's' and rnd.random() < 0.2 else xr(), off(z))


def alu():
    k = rnd.random()
    if k < 0.6: return '%s %s, %s, %s' % (rnd.choice(['add', 'sub', 'xor', 'and', 'or', 'sltu', 'addw']), xr(), xr(), xr())
    if k < 0.8: return '%s %s, %s, %d' % (rnd.choice(['addi', 'xori', 'andi']), xr(), xr(), rnd.randrange(-2048, 2048))
    if k < 0.9: return '%s %s, %s, %s' % (rnd.choice(['mul', 'sll', 'srl', 'rol', 'min']), xr(), xr(), xr())
    return '%s %s, %s, %d' % (rnd.choice(['slli', 'srai']), xr(), xr(), rnd.randrange(64))


def csr():
    k = rnd.random()
    if k < 0.4: return rnd.choice(['frflags %s', 'frcsr %s', 'frrm %s', 'csrr %s, mstatus']) % xr()
    if k < 0.6: return 'fsflagsi %d' % rnd.randrange(32)
    if k < 0.75: return 'csrrci %s, fflags, %d' % (xr(), rnd.randrange(32))
    if k < 0.9: return 'fsrmi %d' % rnd.randrange(5)
    return 'li x5, %d\n    fscsr %s, x5' % (rnd.randrange(5) << 5 | rnd.randrange(32), xr())


def trap():
    k = rnd.random()
    if k < 0.40:
        fs = rnd.randrange(3)
        return 'li x5, 0x6000\n    csrc mstatus, x5' + ('' if fs == 0 else '\n    li x5, 0x%x\n    csrs mstatus, x5' % (fs << 13)) \
            + ('\n    csrr %s, mstatus' % xr() if rnd.random() < 0.5 else '')
    if k < 0.48:                                 # a flag and nothing else after FS initial or clean: dirty
        f = fmt()
        return 'fsflagsi 0\n    li x5, 0x6000\n    csrc mstatus, x5\n    li x5, 0x%x\n    csrs mstatus, x5\n    %s\n    csrr %s, mstatus' % (rnd.randint(1, 2) << 13,
            rnd.choice(['flt.%s %s, %s, %s' % (f, xr(), fr(), fr()), 'fcvt.w.%s %s, %s, rtz' % (f, xr(), fr())]), xr())
    if k < 0.60: return 'fsrmi %d' % rnd.randrange(5, 8)
    if k < 0.66:                                 # one source, any rs2: most of them reserved
        return '.insn r 0x53, %d, 0x%x, x%d, x%d, x%d' % (rnd.choice([0, 0, 1, 7]), rnd.choice([0x70, 0x71, 0x72, 0x78, 0x79, 0x7a, 0x60, 0x61, 0x62, 0x68, 0x69, 0x6a,
                                                          0x20, 0x21, 0x22, 0x2c, 0x2d, 0x2e]), rnd.randrange(10, 26), rnd.randrange(10, 26), rnd.choice([0, 1, 2, 3, 4, 5, 8, 9, 16, rnd.randrange(32)]))
    if k < 0.75:
        return '.insn r 0x53, %d, %d, %s, %s, %s' % (rnd.randrange(8), rnd.choice([0x00, 0x01, 0x02, 0x08, 0x2c, 0x10, 0x11, 0x14, 0x20, 0x21, 0x22, 0x50, 0x51, 0x60, 0x61, 0x68,
                                                     0x70, 0x71, 0x78, 0x79, 0x7a, 0x03, 0x30, 0x23]), fr(), fr(), fr())
    if k < 0.80: return '.insn r4 0x%x, %d, %d, %s, %s, %s, %s' % (rnd.choice([0x43, 0x47, 0x4b, 0x4f]), rnd.randrange(8), rnd.randrange(4), fr(), fr(), fr(), fr())
    return mem(True)


out = []
i = lab = 0
while i < n:
    k = rnd.random()
    if k < 0.10:                                 # a branch on a compare, over a few
        m = rnd.randint(1, 8)
        x = xr()
        f = fmt()
        out.append('f%s.%s %s, %s, %s' % (rnd.choice(['lt', 'le', 'eq']), f, x, fr(), fr()))
        if rnd.random() < 0.4: x = xr()          # ... or on any data
        out.append('%s %s, L%d' % (rnd.choice(['beqz', 'bnez', 'bltz', 'bgez']), x, lab))
        for _ in range(m): out.append(rnd.choice([arith, arith, cross, mem, alu])())
        out.append('L%d:' % lab)
        lab += 1; i += m + 2
    elif k < 0.13:                               # a divide beside a run of adds that need nothing of it
        out.append('fdiv.%s f31, f30, f29' % fmt())
        for _ in range(rnd.randint(4, 24)): out.append('fadd.d f%d, f%d, f%d' % (rnd.randrange(16), rnd.randrange(16, 28), rnd.randrange(16, 28))); i += 1
        i += 1
    elif k < 0.16:                               # a chain
        a = fr()
        for _ in range(rnd.randint(4, 14)): out.append('%s.d %s, %s, %s' % (rnd.choice(['fadd', 'fsgnjx', 'fmul']), a, a, fr())); i += 1
    elif k < (0.18 if kind == 'fp' else 0.21): out.append(csr()); i += 1
    elif kind == 'fx' and k < 0.25: out.append(trap()); i += 1
    else:
        out.append(rnd.choices([arith, cross, mem, alu], (45, 17, 28, 10))[0]()); i += 1

P('    .section .text.init, "ax"\n    .globl _start\n_start:')
P('    la x5, handler\n    csrw mtvec, x5\n    li x5, 0x6000\n    csrs mstatus, x5')
if kind == 'fx': P('    li x5, 0xaaa\n    csrw mie, x5\n    csrsi mstatus, 8')
P('    la x8, table\n    la x9, shared')
for j, x in enumerate(X): P('    ld %s, %d(x8)' % (x, 8 * rnd.randrange(255)))
for f in F: P('    fld %s, %d(x8)' % (f, 8 * rnd.randrange(255)))
P('    li x27, %d' % rnd.randint(3, 9))
P('loop:')
for l in out: P('    ' + l if l[-1] != ':' else l)
P('    addi x27, x27, -1\n    beqz x27, last\n    j loop\nlast:')
P('    li x5, 0x6000\n    csrs mstatus, x5\n    csrr x5, fcsr')
for j, f in enumerate(F): P('    fsd %s, %d(x9)' % (f, 8 * j))
P('    .globl pass\npass:\n    j pass')
# the handler: on after the instruction (its length from its bits), FS on, a usual rounding mode
P('''    .balign 4
handler:
    csrr x30, mcause
    csrr x31, mtval
    bltz x30, 3f
    csrr x28, mepc
    lhu x29, 0(x28)
    andi x29, x29, 3
    addi x28, x28, 2
    addi x29, x29, -3
    bnez x29, 1f
    addi x28, x28, 2
1:  csrw mepc, x28
    li x29, 0x6000
    csrs mstatus, x29''')
if kind == 'fx': P('    csrr x29, fcsr\n    srli x29, x29, 5\n    sltiu x29, x29, 5\n    bnez x29, 2f\n    fsrmi %d\n2:' % rnd.randrange(5))
P('3:  mret')
P('    .data\n    .balign 64\ntable:')
for _ in range(256): P('    .dword 0x%x' % val())
P('shared:')
for _ in range(260): P('    .dword 0x%x' % val())
P('    .section .tohost, "aw"\n    .balign 64\n    .globl tohost\ntohost: .dword 0\n    .globl fromhost\nfromhost: .dword 0')
