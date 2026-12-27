#!/usr/bin/env python3
#---------------------------------------------------------------------------
# gen_s1.py : S1's test programs (Plan/P1.md S1): random programs ending at
# the symbol `pass` (a jump to itself; tb_core -exit pass). Every register
# is set first (li), so that the lock-step compares every value from the
# start. After mmRISC-3's SIM/CORE/b2/gen_b2.py.
#
#   ./gen_s1.py <kind> <seed> <n> > prog.S
#     alu    (S1.1) n random instructions of M4_ALU's operations (the fast
#            ALU): add / sub / slt(u) / logic / Zba / shifts by an
#            immediate / bexti / sext / zext.h / czero, lui, auipc, li; the
#            assembler compresses what it can. Chains on a few registers
#            (back-to-back dependences) and runs of independent ones
#     chain  (S1.1) the same, mostly long chains on one or two registers:
#            1 µop a cycle at most, so the front end gets ahead, the
#            queues and the ROB fill and dispatch stalls
#     br     (S1.2) a loop of n instructions run 8 to 24 times: forward
#            branches on random registers (taken or not by the data) and on
#            the loop counter, inner loops, calls (jal / jalr with ra or t0,
#            returned by ret / jr t0; f calls g, directly or through a
#            register: two levels on the RAS; both with data branches; f calls
#            k, which returns 4 bytes on, over an instruction: a return the RAS
#            mispredicts), indirect jumps (la; jr), runs of ALU
#            instructions; around some branches a chain of 8 to 24 µops on one
#            register before and after it: the branch resolves early, and the
#            chain behind it waits in the queues when it is mispredicted (their
#            flush). x1 (ra), x5 (t0), x6 (t1), x26 (inner count) and
#            x27 (the loop count) are kept for these
#     x0     (S1.3) a loop of n instructions run 4 to 12 times: the x0 port's
#            operations (the slow ALU: shifts by a register, slli.uw,
#            rotations, clz / ctz / cpop, orc.b, rev8, min / max, Zbs;
#            mul*, div*, rem*, clmul*) among ALU ones: chains through them
#            (an x0 result used by the next µop, x0 after x0), runs of x0
#            µops (queue 0 full, M4_MDU one at a time, its write against the
#            pipelined ones'), special operands (0, -1, the minimum, small:
#            division by zero, the overflow, short and long divides), and
#            forward branches on the data with divides and multiplies behind
#            them (killed when mispredicted). x27 is the loop count
#     mem    (S2.1) a loop of n instructions run 4 to 12 times over a buffer
#            of 80 KB of random data (more than the D$: lines evicted and
#            refilled): loads and stores of every size off 4 bases (x20 ..
#            x23, 16 KB apart: the same sets; moved on at each pass), offsets
#            from a small range (the same words again: a load behind a store
#            to it, partly or wholly; a store over a load's line), runs of
#            memory µops (D1: 2 a group), chains through loads (a loaded
#            index masked and added to a base, then loaded from: a load
#            behind a load), pointers loaded from a table (x24) and used at
#            once as a load's or a store's base (granted in the loaded one's
#            shadow: squashed when it misses), ALU and x0 µops on loaded
#            values, and branches on loaded data with memory µops behind them
#            (killed when mispredicted). x20 .. x24 and x27 (the loop count)
#            are kept
#     wb     (S2.2) a loop of n instructions run 4 to 10 times over lines that
#            share 4 sets of the D$: 40 lines a set, 4 KB apart (they share a
#            set of a small L2 too), so that lines, dirty or not, are evicted
#            all the time: loads and stores through pointers from a table
#            (x24, moved on at each pass) and through indices made from loaded
#            data, copies of a line to another, lines filled by stores (with a
#            load of the same line or of another of its set between), a store
#            and a load of 2 lines of a set, branches on loaded data with
#            memory µops behind them. At the end every word of the lines is
#            read (what a write out lost or mixed up is seen). x20 .. x24 and
#            x27 are kept
#     at     (S2.3) the wb kind's lines, with atomics: AMOs (word, double) beside
#            loads and stores of the same words, LR / SC pairs (which succeed),
#            an SC elsewhere, a second SC, one long after its LR; cbo.zero;
#            fences; atomics behind branches on their results or on loaded
#            data. At the end every word of the lines is read
#     uc     (S2.3) a device at 0x1100_0000 (x25; every read gives a new value):
#            loads and stores of every size, alone, in runs, chained, behind
#            mispredicted branches, behind long chains (younger ones ready
#            first), among cached ones, atomics and fences; characters to
#            tohost, which is polled
#     fi     (S2.3) code that changes itself: a word in one of 12 functions, or
#            just behind the fence.i, stored over (an ALU instruction, a jump or
#            a branch over the next one), fence.i, then run; dirty lines around;
#            (S2.4) a line that is in the next line's buffer (M4_IMISS), by code
#            in the page's last line (it asks for no next line itself)
#     These three end at tohost (then at pass, as the rest)
#---------------------------------------------------------------------------
import random, sys

WBS, WBL = 4, 40                         # the wb kind's sets, lines a set
NPTR = 64                                # the mem kind's pointer table
R3 = ['add', 'sub', 'slt', 'sltu', 'xor', 'or', 'and', 'addw', 'subw',
      'sh1add', 'sh2add', 'sh3add', 'add.uw', 'sh1add.uw', 'sh2add.uw', 'sh3add.uw',
      'andn', 'orn', 'xnor', 'czero.eqz', 'czero.nez']
RI = [('addi', 12), ('slti', 12), ('sltiu', 12), ('xori', 12), ('ori', 12), ('andi', 12), ('addiw', 12)]
SH = [('slli', 6), ('srli', 6), ('srai', 6), ('slliw', 5), ('srliw', 5), ('sraiw', 5), ('bexti', 6)]
R2 = ['sext.b', 'sext.h', 'zext.h', 'mv', 'neg', 'not']
# the x0 port's (S1.3)
XS3 = ['sll', 'srl', 'sra', 'sllw', 'srlw', 'sraw', 'rol', 'ror', 'rolw', 'rorw',
       'min', 'max', 'minu', 'maxu', 'bset', 'bclr', 'binv', 'bext']
XSI = [('slli.uw', 6), ('rori', 6), ('roriw', 5), ('bseti', 6), ('bclri', 6), ('binvi', 6)]
XS2 = ['clz', 'ctz', 'cpop', 'clzw', 'ctzw', 'cpopw', 'orc.b', 'rev8']
XM  = ['mul', 'mulw']
XD  = ['mulh', 'mulhsu', 'mulhu', 'div', 'divu', 'rem', 'remu', 'divw', 'divuw', 'remw', 'remuw',
       'clmul', 'clmulh', 'clmulr']
SPECIAL = [0, -1, 1, -(1 << 63), (1 << 63) - 1, -(1 << 31), (1 << 31) - 1, 0xFFFFFFFF, 7, -7, 3,
           1 << 32, -(1 << 32)]          # (the last two: a word of 0)


def x0op(rnd, d, a, b, w=(0.45, 0.25, 0.30)):
    k = rnd.random()
    if k < w[0]:                                       # the slow ALU
        c = rnd.random()
        if c < 0.55:
            return '%s %s, %s, %s' % (rnd.choice(XS3), d, a, b)
        if c < 0.8:
            op, n = rnd.choice(XSI)
            return '%s %s, %s, %d' % (op, d, a, rnd.randint(0, (1 << n) - 1))
        return '%s %s, %s' % (rnd.choice(XS2), d, a)
    if k < w[0] + w[1]:
        return '%s %s, %s, %s' % (rnd.choice(XM), d, a, b)
    return '%s %s, %s, %s' % (rnd.choice(XD), d, a, b)


def alu(rnd, regs, few=None):
    pick = lambda: rnd.choice(few) if few and rnd.random() < 0.7 else rnd.choice(regs)
    d, a, b = pick(), pick(), pick()
    k = rnd.random()
    if k < 0.40:
        return '%s %s, %s, %s' % (rnd.choice(R3), d, a, b)
    if k < 0.60:
        op, w = rnd.choice(RI)
        return '%s %s, %s, %d' % (op, d, a, rnd.randint(-(1 << (w - 1)), (1 << (w - 1)) - 1))
    if k < 0.75:
        op, w = rnd.choice(SH)
        return '%s %s, %s, %d' % (op, d, a, rnd.randint(0, (1 << w) - 1))
    if k < 0.85:
        return '%s %s, %s' % (rnd.choice(R2), d, a)
    if k < 0.92:
        return 'lui %s, %d' % (d, rnd.randint(0, (1 << 20) - 1))
    if k < 0.96:
        return 'auipc %s, %d' % (d, rnd.randint(0, (1 << 20) - 1))
    return 'li %s, %d' % (d, rnd.randint(-32, 31))       # c.li


S23_SETS = [5, 6, 33, 60]


def s23(kind, rnd, regs, n, out):
    bases = ['x20', 'x21', 'x22', 'x23']
    keep = set(bases) | {'x24', 'x25', 'x26', 'x27', 'x1'}
    free = [r for r in regs if r not in keep and r != 'x0']
    lab = [0]
    def new():
        lab[0] += 1
        return 'M%d' % lab[0]
    LD = [('lb', 1), ('lbu', 1), ('lh', 2), ('lhu', 2), ('lw', 4), ('lwu', 4), ('ld', 8)]
    ST = [('sb', 1), ('sh', 2), ('sw', 4), ('sd', 8)]
    BR = ['beq', 'bne', 'blt', 'bge', 'bltu', 'bgeu']
    AMO = ['amoswap', 'amoadd', 'amoxor', 'amoand', 'amoor', 'amomin', 'amomax', 'amominu', 'amomaxu']
    def ld(b, d=None, r=64):
        op, z = rnd.choice(LD)
        return '    %s %s, %d(%s)' % (op, d or rnd.choice(free), rnd.randrange(r // z) * z, b)
    def st(b, r=64):
        op, z = rnd.choice(ST)
        return '    %s %s, %d(%s)' % (op, rnd.choice(regs), rnd.randrange(r // z) * z, b)
    def ptr(r):
        return ['    ld %s, %d(x24)' % (r, 8 * rnd.randrange(128))]
    def some(p, k, no=()):                                  # loads, stores of p's line, ALU µops
        o = []
        for _ in range(k):
            c = rnd.random()
            o.append(ld(p, rnd.choice([x for x in free if x != p and x not in no])) if c < 0.3 else st(p) if c < 0.6
                     else '    ' + alu(rnd, [x for x in free if x != p and x not in no]))
        return o
    def amo(p, q, t):                                      # an atomic (or more) on a word of p's line; q: its address
        z = rnd.choice(['w', 'd'])
        o = ['    addi %s, %s, %d' % (q, p, rnd.randrange(64 // (4 if z == 'w' else 8)) * (4 if z == 'w' else 8))]
        sfx = rnd.choice(['', '', '.aq', '.rl', '.aqrl'])
        d = rnd.choice([t, t, t, 'x0'])
        c = rnd.random()
        if c < 0.55:
            o.append('    %s.%s%s %s, %s, (%s)' % (rnd.choice(AMO), z, sfx, d, rnd.choice(regs), q))
        elif c < 0.85:                                     # LR .. SC
            o.append('    lr.%s %s, (%s)' % (z, t, q))
            if rnd.random() < 0.3:
                o += some(p, rnd.randint(1, 4), (q,))
            elif rnd.random() < 0.5:
                o.append('    addi %s, %s, 1' % (t, t))
            e = rnd.random()
            if e < 0.15:                                   # elsewhere: fails
                o += ['    xori %s, %s, 8' % (q, q)]
            elif e < 0.2:
                o += ['    sc.%s %s, %s, (%s)' % (z, rnd.choice([x for x in free if x not in (p, q, t)]), t, q)] 
            o.append('    sc.%s%s %s, %s, (%s)' % (z, rnd.choice(['', '.rl']), rnd.choice(['x0', t]), rnd.choice(regs), q))
        elif c < 0.92:                                     # an SC alone
            o.append('    sc.%s %s, %s, (%s)' % (z, t, rnd.choice(regs), q))
        else:
            o.append('    cbo.zero (%s)' % q)
        return o
    FEN = ['fence', 'fence rw, w', 'fence r, r', 'fence.tso', '.word 0x0100000f']
    for b, x in zip(bases, S23_SETS):
        out.append('    la %s, buf + %d' % (b, 64 * x))
    out += ['    la x24, ptr', '    li x25, 0x11000000', '    la x26, tohost', '    li x27, %d' % rnd.randint(4, 8), 'loop:']
    i = 0
    nfn = 12
    nnl, nlr = 0, []
    def enc():                                             # an instruction to store over another
        a, b = (int(rnd.choice(free)[1:]) for _ in range(2))
        c = rnd.random()
        if c < 0.5:                                        # addi, xori, andi, ori
            return (rnd.randrange(4096) << 20) | (b << 15) | (rnd.choice([0, 4, 6, 7]) << 12) | (a << 7) | 0x13
        if c < 0.7:                                        # add, sub, xor
            return (rnd.choice([0, 0x20]) << 25) | (int(rnd.choice(free)[1:]) << 20) | (b << 15) | (a << 7) | 0x33
        if c < 0.85:
            return 0x0080006F                              # j .+8
        return 0x00000463 | (rnd.choice([0, 1, 4, 5]) << 12) | (a << 15) | (b << 20)    # b?? .+8
    while i < n:
        k = rnd.random()
        p, q, t, u = rnd.sample(free, 4)
        o = ptr(p)
        if kind == 'at':
            if k < 0.45:                                   # atomics among accesses of the same line
                o += some(p, rnd.randint(0, 4))
                for _ in range(rnd.randint(1, 3)):
                    o += amo(p, q, t)
                    o += some(p, rnd.randint(0, 4))
            elif k < 0.65:                                 # behind a branch on an atomic's result or on loaded data
                l = new()
                o += amo(p, q, t) if rnd.random() < 0.5 else [ld(p, t)]
                o.append('    %s %s, %s, %s' % (rnd.choice(BR), t, rnd.choice(free), l))
                o += some(p, rnd.randint(0, 2)) + amo(p, q, t) + some(p, rnd.randint(0, 2))
                o.append(l + ':')
            elif k < 0.75:                                 # lines zeroed, read, written
                o += ptr(q)
                o += ['    cbo.zero (%s)' % q, ld(q, t), st(q), '    cbo.zero (%s)' % p, st(p), ld(p, u)]
            elif k < 0.85:                                 # a lock taken and left
                l = new()
                o += ['    addi %s, %s, %d' % (q, p, 8 * rnd.randrange(8)), l + ':', '    lr.d %s, (%s)' % (t, q),
                      '    addi %s, %s, %d' % (t, t, rnd.randint(1, 9)), '    sc.d %s, %s, (%s)' % (u, t, q), '    bnez %s, %s' % (u, l)]
            elif k < 0.95:
                o += some(p, rnd.randint(1, 5)) + ['    ' + rnd.choice(FEN)] + some(p, rnd.randint(1, 5))
            else:                                          # a chain to an atomic's address
                o += ['    andi %s, %s, 56' % (q, t), '    add %s, %s, %s' % (q, p, q), '    amoadd.d %s, %s, (%s)' % (t, u, q),
                      '    andi %s, %s, 56' % (q, t), '    add %s, %s, %s' % (q, p, q), '    amoswap.w %s, %s, (%s)' % (u, t, q)]
        elif kind == 'uc':
            if k < 0.35:                                   # a run, among cached accesses
                for _ in range(rnd.randint(1, 8)):
                    c = rnd.random()
                    o += [ld('x25', rnd.choice([t, u]), 2048)] if c < 0.35 else [st('x25', 2048)] if c < 0.65 else some(p, 1)
            elif k < 0.55:                                 # behind a branch (on a device's value, on loaded data)
                l = new()
                o += [ld('x25', t, 2048) if rnd.random() < 0.5 else ld(p, t)]
                o.append('    %s %s, %s, %s' % (rnd.choice(BR), t, rnd.choice(free), l))
                for _ in range(rnd.randint(1, 5)):
                    o += [ld('x25', t, 2048)] if rnd.random() < 0.5 else [st('x25', 2048)] if rnd.random() < 0.6 else some(p, 1)
                o.append(l + ':')
            elif k < 0.75:                                 # an older one's address late: the younger ones ask first
                o += [ld(p, t)] + ['    div %s, %s, %s' % (t, t, u)] * rnd.randint(0, 1)
                o += ['    andi %s, %s, 0x7f8' % (t, t), '    add %s, %s, x25' % (t, t),
                      '    %s %s, 0(%s)' % (rnd.choice(['ld', 'lw', 'lbu']), u, t)]
                for _ in range(rnd.randint(1, 4)):
                    o.append(ld('x25', q, 2048))
            elif k < 0.85:
                o += [st('x25', 2048)] + amo(p, q, t) + [ld('x25', u, 2048), '    ' + rnd.choice(FEN), st('x25', 2048)]
            elif k < 0.93:                                 # the same word stored and loaded: the store goes first
                w = 8 * rnd.randrange(256)
                o += ['    sd %s, %d(x25)' % (t, w), '    ld %s, %d(x25)' % (u, w), '    sw %s, %d(x25)' % (u, w), '    lw %s, %d(x25)' % (q, w + 4)]
            else:                                          # a character, then tohost polled
                l = new()
                o += ['    li %s, %d' % (q, (0x0101 << 48) | rnd.randint(33, 126)), '    sd %s, 0(x26)' % q,
                      l + ':', '    ld %s, 0(x26)' % t, '    bnez %s, %s' % (t, l)]
        else:
            o += some(p, rnd.randint(0, 6))
            if k < 0.35:                                   # the instructions behind the fence.i
                l = new()
                o += ['    la %s, %s' % (q, l), '    li %s, %d' % (t, enc()), '    sw %s, %d(%s)' % (t, 4 * rnd.randrange(3), q)]
                o += some(p, rnd.randint(0, 3))
                o += ['    fence.i', '    .balign 4', '    .option push', '    .option norvc', l + ':']
                o += ['    addi %s, %s, %d' % (rnd.choice(free), rnd.choice(free), rnd.randint(-99, 99)) for _ in range(5)]
                o += ['    .option pop']
            elif k < 0.8:                                  # functions
                for _ in range(rnd.randint(1, 4)):
                    o += ['    la %s, fn%d' % (q, rnd.randrange(nfn)), '    li %s, %d' % (t, enc()),
                          '    sw %s, %d(%s)' % (t, 4 * rnd.randrange(20), q)]
                o += ['    fence.i']
                for _ in range(rnd.randint(1, 3)):
                    o += ['    call fn%d' % rnd.randrange(nfn)]
            elif k < 0.9 and nnl < 3:                      # a line asked for ahead, stored over while it is in the buffer
                a, b = (int(rnd.choice(free)[1:]) for _ in range(2))      # addi a, b, the loop's count: another each time
                o += ['    li %s, %d' % (t, (b << 15) | (a << 7) | 0x13), '    slli %s, x27, 20' % q, '    add %s, %s, %s' % (t, t, q),
                      '    la %s, nl%d' % (q, nnl), '    j np%d' % nnl, 'nb%d:' % nnl]
                nlr.append((q, t)); nnl += 1
            else:                                          # twice; behind a branch
                l = new()
                o += ['    fence.i', '    beq %s, %s, %s' % (t, u, l), '    fence.i', st(p), l + ':', '    fence.i']
        out += o
        i += len(o)
    out += ['    addi x24, x24, %d' % (8 * rnd.randint(1, 60)), '    addi x27, x27, -1', '    beqz x27, done', '    j loop', 'done:']
    for b in bases:                                        # every word of the lines
        l = new()
        out += ['    mv x5, %s' % b, '    li x6, %d' % WBL, '    lui x7, 1', l + ':']
        out += ['    ld x%d, %d(x5)' % (8 + w, 8 * w) for w in range(8)]
        out += ['    add x5, x5, x7', '    addi x6, x6, -1', '    bnez x6, ' + l]
    out += ['    li x5, 1', '    sd x5, 0(x26)', '    j pass']
    if kind == 'fi':
        for f in range(nfn):
            if f == nfn - 1:                               # the last one in the I$'s last set (up to 32 KB a way: P1 8.30)
                out += ['    .balign 32768', 'fnt:', '    .org fnt + 32704']
            out += ['    .balign 4', '    .option push', '    .option norvc'] + ['    nop'] * rnd.randrange(4) + ['fn%d:' % f]
            out += ['    ' + alu(rnd, [x for x in free]) for _ in range(0)]
            out += ['    xori %s, %s, %d' % (rnd.choice(free), rnd.choice(free), rnd.randint(-999, 999)) for _ in range(22)]
            out += ['    ret', '    .option pop']
        for f, (q, t) in enumerate(nlr):                   # np: asks for nl; the page's last line stores over nl
            out += ['    .balign 4096', '    .option push', '    .option norvc', 'np%d:' % f, '    j nq%d' % f] + ['    nop'] * 15 + ['nl%d:' % f]
            out += ['    addi %s, %s, %d' % (rnd.choice(free), rnd.choice(free), rnd.randint(-99, 99)) for _ in range(5)] + ['    j nb%d' % f]
            out += ['    .org np%d + 4032' % f, 'nq%d:' % f, '    sw %s, %d(%s)' % (t, 4 * rnd.randrange(3), q), '    fence.i', '    bnez %s, nl%d' % (t, f), '    j .']
            # (not yet predicted, the branch keeps fetch in this line until fence.i is done)
            out += ['    nop'] * 12 + ['    .option pop']


def main():
    kind, seed, n = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
    rnd = random.Random(seed)
    out = ['    .section .text.init', '    .globl _start', '_start:']
    for r in range(1, 32):
        out.append('    li x%d, %d' % (r, rnd.getrandbits(64) - (1 << 63)))
    regs = ['x%d' % i for i in range(32)]
    if kind == 'alu':
        i = 0
        while i < n:
            few = rnd.sample(['x8', 'x9', 'x10', 'x11', 'x12', 'x13', 'x14', 'x15'], 3) if rnd.random() < 0.5 else None
            for _ in range(rnd.randint(4, 40)):
                out.append('    ' + alu(rnd, regs, few))
                i += 1
    elif kind == 'chain':
        i = 0
        while i < n:
            few = rnd.sample(['x8', 'x9', 'x10', 'x11', 'x12', 'x13', 'x14', 'x15'], rnd.choice([1, 1, 2]))
            for _ in range(rnd.randint(20, 120)):
                d = alu(rnd, regs, few)
                if rnd.random() < 0.85:          # rd and rs1 on the chain
                    op, rest = d.split(' ', 1)
                    a = [x.strip() for x in rest.split(',')]
                    if op not in ('lui', 'auipc', 'li'):
                        a[0] = rnd.choice(few); a[1] = rnd.choice(few)
                    d = '%s %s' % (op, ', '.join(a))
                out.append('    ' + d)
                i += 1
    elif kind == 'br':
        keep = {'x1', 'x5', 'x6', 'x26', 'x27'}
        free = [r for r in regs if r not in keep]
        lab = [0]
        def new():
            lab[0] += 1
            return 'L%d' % lab[0]
        def alus(k):
            return ['    ' + alu(rnd, free) for _ in range(k)]
        def chain(k, r):                                   # k µops in a chain on register r
            return ['    %s %s, %s, %s' % (rnd.choice(['add', 'xor', 'sub', 'or']), r, r, rnd.choice(free))
                    for _ in range(k)]
        BR = ['beq', 'bne', 'blt', 'bge', 'bltu', 'bgeu']
        nf = rnd.randint(2, 4)
        out.append('    li x27, %d' % rnd.randint(8, 24))
        out.append('loop:')
        out += ['    la x6, f0', '    c.jalr x6']            # (at least one RVC call: its link pc + 2)
        i = 0
        while i < n:
            k = rnd.random()
            if k < 0.30:                                   # forward branch on the data
                cr = rnd.choice(free[1:])
                l = new(); a, b = rnd.choice([r for r in free if r != cr]), rnd.choice([r for r in free if r != cr])
                long = rnd.random() < 0.5
                if long:                                   # the chain goes on behind the branch
                    out += chain(rnd.randint(8, 24), cr)
                if rnd.random() < 0.3:
                    c = [r for r in ['x8', 'x9', 'x10', 'x11', 'x12', 'x13', 'x14', 'x15'] if r != cr]
                    out.append('    %s %s, %s' % (rnd.choice(['beqz', 'bnez']), rnd.choice(c), l))
                else:
                    out.append('    %s %s, %s, %s' % (rnd.choice(BR), a, b, l))
                body = chain(rnd.randint(8, 24), cr) if long else alus(rnd.randint(0, 6))
                out += body; out.append(l + ':'); i += 1 + len(body)
            elif k < 0.40:                                 # forward branch on the loop count
                l = new(); t = rnd.choice(['x8', 'x9', 'x10', 'x11', 'x12', 'x13', 'x14', 'x15'])   # (RVC: c.beqz / c.bnez)
                out.append('    andi %s, x27, %d' % (t, rnd.choice([1, 2, 3, 4])))
                out.append('    %s %s, %s' % (rnd.choice(['beqz', 'bnez']), t, l))
                body = alus(rnd.randint(1, 4)); out += body; out.append(l + ':'); i += 2 + len(body)
            elif k < 0.48:                                 # inner loop
                l = new()
                out.append('    li x26, %d' % rnd.randint(1, 6))
                out.append(l + ':')
                body = alus(rnd.randint(1, 5)); out += body
                out.append('    addi x26, x26, -1')
                out.append('    bnez x26, %s' % l); i += 3 + len(body)
            elif k < 0.60:                                 # call
                fi = rnd.randrange(nf); c = rnd.random()
                if c < 0.4:   out.append('    jal ra, f%d' % fi)
                elif c < 0.6: out += ['    la x6, f%d' % fi, '    jalr ra, x6']
                elif c < 0.75: out += ['    la x6, f%d' % fi, '    c.jalr x6']
                else:         out.append('    jal t0, g%d' % fi)
                i += 2
            elif k < 0.68:                                 # indirect jump forward
                l = new()
                out += ['    la x6, %s' % l, '    jr x6']
                out += alus(rnd.randint(0, 3)); out.append(l + ':'); i += 3
            else:
                body = alus(rnd.randint(2, 8)); out += body; i += len(body)
        out += ['    addi x27, x27, -1', '    bnez x27, loop']
    elif kind == 'x0':
        keep = {'x27'}
        free = [r for r in regs if r not in keep]
        few8 = ['x8', 'x9', 'x10', 'x11', 'x12', 'x13', 'x14', 'x15']
        lab = [0]
        def new():
            lab[0] += 1
            return 'L%d' % lab[0]
        out.append('    li x27, %d' % rnd.randint(4, 12))
        out.append('loop:')
        BR = ['beq', 'bne', 'blt', 'bge', 'bltu', 'bgeu']
        i = 0
        while i < n:
            k = rnd.random()
            if k < 0.25:                                   # a mix, x0 one in three
                for _ in range(rnd.randint(4, 20)):
                    if rnd.random() < 0.35:
                        out.append('    ' + x0op(rnd, rnd.choice(free), rnd.choice(regs), rnd.choice(regs)))
                    else:
                        out.append('    ' + alu(rnd, free))
                    i += 1
            elif k < 0.45:                                 # a chain through x0 and ALU µops
                r = rnd.choice(few8)
                for _ in range(rnd.randint(4, 16)):
                    if rnd.random() < 0.6:
                        out.append('    ' + x0op(rnd, r, r, rnd.choice(regs)))
                    else:
                        out.append('    %s %s, %s, %s' % (rnd.choice(['add', 'xor', 'sub', 'or']), r, r, rnd.choice(regs)))
                    i += 1
            elif k < 0.60:                                 # a run of x0 µops (independent or not)
                for _ in range(rnd.randint(3, 12)):
                    out.append('    ' + x0op(rnd, rnd.choice(few8), rnd.choice(few8 + free), rnd.choice(few8 + free),
                                             rnd.choice([(0.45, 0.25, 0.30), (0.0, 0.5, 0.5), (0.5, 0.5, 0.0)])))
                    i += 1
            elif k < 0.72:                                 # special operands
                a, b = rnd.sample(few8, 2)
                out.append('    li %s, %d' % (a, rnd.choice(SPECIAL)))
                out.append('    li %s, %d' % (b, rnd.choice(SPECIAL)))
                for _ in range(rnd.randint(1, 4)):
                    out.append('    ' + x0op(rnd, rnd.choice(free), a, b, (0.4, 0.2, 0.4)))
                i += 4
            else:                                          # a branch on the data, x0 µops behind it
                l = new(); a, b = rnd.choice(free), rnd.choice(free)
                if rnd.random() < 0.5:                     # resolved late: a chain before it
                    r = rnd.choice(few8)
                    for _ in range(rnd.randint(2, 10)):
                        out.append('    %s %s, %s, %s' % (rnd.choice(['add', 'xor', 'mul']), r, r, rnd.choice(free)))
                    a = r
                out.append('    %s %s, %s, %s' % (rnd.choice(BR), a, b, l))
                for _ in range(rnd.randint(1, 8)):
                    out.append('    ' + (x0op(rnd, rnd.choice(free), rnd.choice(regs), rnd.choice(regs), (0.3, 0.3, 0.4))
                                         if rnd.random() < 0.6 else alu(rnd, free)))
                    i += 1
                out.append(l + ':'); i += 1
        out += ['    addi x27, x27, -1', '    bnez x27, loop']
    elif kind == 'mem':
        keep = {'x20', 'x21', 'x22', 'x23', 'x24', 'x27'}
        free = [r for r in regs if r not in keep and r != 'x0']
        bases = ['x20', 'x21', 'x22', 'x23']
        lab = [0]
        def new():
            lab[0] += 1
            return 'L%d' % lab[0]
        LD = [('lb', 1), ('lbu', 1), ('lh', 2), ('lhu', 2), ('lw', 4), ('lwu', 4), ('ld', 8)]
        ST = [('sb', 1), ('sh', 2), ('sw', 4), ('sd', 8)]
        BR = ['beq', 'bne', 'blt', 'bge', 'bltu', 'bgeu']
        def off(z, wide=False):
            r = 2040 if wide else 96
            return rnd.randint(-r // z, r // z - 1) * z
        def ld(d=None, b=None, o=None):
            op, z = rnd.choice(LD)
            b = b or rnd.choice(bases)
            if d is None:                                  # (not over its own pointer: it may be used again)
                d = rnd.choice(free)
                if d == b: d = free[(free.index(d) + 1) % len(free)]
            return '    %s %s, %d(%s)' % (op, d, off(z, rnd.random() < 0.2) if o is None else o // z * z, b)
        def st(b=None, o=None):
            op, z = rnd.choice(ST)
            b = b or rnd.choice(bases)
            return '    %s %s, %d(%s)' % (op, rnd.choice(regs), off(z, rnd.random() < 0.2) if o is None else o // z * z, b)
        for k, b in enumerate(bases):
            out.append('    la %s, buf + %d' % (b, 0x800 + 0x4000 * k + 8 * rnd.randrange(64)))
        out.append('    la x24, ptr')
        out.append('    li x27, %d' % rnd.randint(4, 12))
        out.append('loop:')
        i = 0
        while i < n:
            k = rnd.random()
            if k < 0.08:                                   # a pointer, used at once (no µop between)
                r = rnd.choice(free)
                out.append('    ld %s, %d(x24)' % (r, 8 * rnd.randrange(NPTR)))
                for _ in range(rnd.randint(1, 3)):
                    out.append(ld(None, r, rnd.randrange(-256, 256)) if rnd.random() < 0.5 else st(r, rnd.randrange(-256, 256)))
                i += 3
            elif k < 0.25:                                 # a mix of loads, stores and ALU µops
                for _ in range(rnd.randint(4, 20)):
                    c = rnd.random()
                    out.append(ld() if c < 0.35 else st() if c < 0.6 else '    ' + alu(rnd, free))
                    i += 1
            elif k < 0.40:                                 # a run of memory µops
                for _ in range(rnd.randint(3, 12)):
                    out.append(ld() if rnd.random() < 0.55 else st())
                    i += 1
            elif k < 0.55:                                 # a store, then loads of its bytes (some, all, more)
                b = rnd.choice(bases); o = off(8)
                out.append(st(b, o + rnd.randrange(8)))
                for _ in range(rnd.randint(0, 3)):
                    out.append('    ' + alu(rnd, free))
                for _ in range(rnd.randint(1, 3)):
                    out.append(ld(None, b, o + rnd.randrange(8)))
                i += 5
            elif k < 0.70:                                 # a chain through loads: index, mask, add, load
                r = rnd.choice(free); b = rnd.choice(bases)
                for _ in range(rnd.randint(1, 4)):
                    out.append(ld(r, b))
                    out.append('    andi %s, %s, %d' % (r, r, rnd.choice([0x7f8, 0x3f8, 0xf8])))
                    out.append('    add %s, %s, %s' % (r, r, b))
                    out.append(ld(rnd.choice(free), r, rnd.randrange(-256, 256)) if rnd.random() < 0.5
                               else st(r, rnd.randrange(-256, 256)))
                    i += 4
            elif k < 0.82:                                 # ALU and x0 µops on loaded values
                r = rnd.choice(free)
                out.append(ld(r))
                for _ in range(rnd.randint(1, 6)):
                    out.append('    ' + (x0op(rnd, r, r, rnd.choice(regs)) if rnd.random() < 0.4 else
                                         '%s %s, %s, %s' % (rnd.choice(['add', 'xor', 'sub', 'or']), r, r, rnd.choice(regs))))
                    i += 1
                if rnd.random() < 0.5:                     # and stored
                    op, z = rnd.choice(ST)
                    out.append('    %s %s, %d(%s)' % (op, r, off(z), rnd.choice(bases)))
                i += 1
            else:                                          # a branch on loaded data, memory µops behind it
                l = new(); a = rnd.choice(free)
                out.append(ld(a))
                out.append('    %s %s, %s, %s' % (rnd.choice(BR), a, rnd.choice(free), l))
                for _ in range(rnd.randint(1, 8)):
                    c = rnd.random()
                    out.append(ld() if c < 0.4 else st() if c < 0.7 else '    ' + alu(rnd, free))
                    i += 1
                out.append(l + ':'); i += 2
        for b in bases:
            out.append('    addi %s, %s, %d' % (b, b, rnd.choice([8, 64, 520, 1032])))
        out += ['    addi x27, x27, -1', '    bnez x27, loop']
    elif kind == 'wb':
        keep = {'x20', 'x21', 'x22', 'x23', 'x24', 'x27'}
        free = [r for r in regs if r not in keep and r != 'x0']
        bases = ['x20', 'x21', 'x22', 'x23']
        lab = [0]
        def new():
            lab[0] += 1
            return 'L%d' % lab[0]
        LD = [('lb', 1), ('lbu', 1), ('lh', 2), ('lhu', 2), ('lw', 4), ('lwu', 4), ('ld', 8)]
        ST = [('sb', 1), ('sh', 2), ('sw', 4), ('sd', 8)]
        BR = ['beq', 'bne', 'blt', 'bge', 'bltu', 'bgeu']
        sets = rnd.sample(range(64), WBS)
        def ld(b, d=None):
            op, z = rnd.choice(LD)
            return '    %s %s, %d(%s)' % (op, d or rnd.choice(free), rnd.randrange(64 // z) * z, b)
        def st(b):
            op, z = rnd.choice(ST + [('sd', 8)] * 3)
            return '    %s %s, %d(%s)' % (op, rnd.choice(regs), rnd.randrange(64 // z) * z, b)
        def ptr(r):                                        # a line into r: from the table, or by an index from data
            if rnd.random() < 0.6:
                return ['    ld %s, %d(x24)' % (r, 8 * rnd.randrange(128))]
            return ['    andi %s, %s, 31' % (r, rnd.choice(free)), '    slli %s, %s, 12' % (r, r),
                    '    add %s, %s, %s' % (r, r, rnd.choice(bases))]
        for b, x in zip(bases, sets):
            out.append('    la %s, buf + %d' % (b, 64 * x))
        out.append('    la x24, ptr')
        out.append('    li x27, %d' % rnd.randint(4, 10))
        out.append('loop:')
        i = 0
        while i < n:
            k = rnd.random()
            p, q, t = rnd.sample(free, 3)
            if k < 0.30:                                   # a line or two, a few accesses each
                o = ptr(p) + ptr(q)
                for _ in range(rnd.randint(2, 8)):
                    b = rnd.choice([p, q])
                    o.append(ld(b, t) if rnd.random() < 0.5 else st(b))
            elif k < 0.45:                                 # a line copied to another
                o = ptr(p) + ptr(q)
                for w in range(8):
                    o += ['    ld %s, %d(%s)' % (t, 8 * w, p), '    sd %s, %d(%s)' % (t, 8 * w, q)]
            elif k < 0.60:                                 # a line filled by stores, a load between
                o = ptr(p) + ptr(q)
                c = rnd.randrange(8)
                for w in range(8):
                    o.append('    sd %s, %d(%s)' % (rnd.choice(regs), 8 * w, p))
                    if w == c:
                        o.append(ld(rnd.choice([p, q]), t))
            elif k < 0.80:                                 # one store a line, many lines
                o = []
                for _ in range(rnd.randint(3, 10)):
                    o += ptr(p)
                    o.append(st(p))
                    if rnd.random() < 0.3:
                        o.append(ld(p, t))
            else:                                          # a branch on loaded data, memory µops behind it
                l = new()
                o = ptr(p) + [ld(p, t), '    %s %s, %s, %s' % (rnd.choice(BR), t, rnd.choice(free), l)]
                for _ in range(rnd.randint(1, 6)):
                    c = rnd.random()
                    o.append(ld(p, t) if c < 0.3 else st(p) if c < 0.7 else '    ' + alu(rnd, [x for x in free if x != p]))
                o.append(l + ':')
            out += o; i += len(o)
        out += ['    addi x24, x24, %d' % (8 * rnd.randint(1, 60)), '    addi x27, x27, -1', '    bnez x27, loop']
        for b in bases:                                    # every word of the lines
            l = new()
            out += ['    mv x5, %s' % b, '    li x6, %d' % WBL, '    lui x7, 1', l + ':']
            out += ['    ld x%d, %d(x5)' % (8 + w, 8 * w) for w in range(8)]
            out += ['    add x5, x5, x7', '    addi x6, x6, -1', '    bnez x6, ' + l]
    elif kind in ('at', 'uc', 'fi'):
        s23(kind, rnd, regs, n, out)
    else:
        sys.exit('unknown kind ' + kind)
    out += ['pass:', '    j pass']
    if kind == 'mem':
        out += ['', '    .section .data', '    .align 6', 'buf:']
        for _ in range(80 * 1024 // 32):
            out.append('    .dword ' + ', '.join('0x%016x' % rnd.getrandbits(64) for _ in range(4)))
        out.append('ptr:')                                 # (out of the bases' reach: never stored to)
        for _ in range(NPTR):
            out.append('    .dword buf + %d' % (0x800 + 8 * rnd.randrange((80 * 1024 - 0x1000) // 8)))
    if kind in ('wb', 'at', 'uc', 'fi'):
        if kind != 'wb':
            sets = S23_SETS
        out += ['', '    .section .data', '    .align 12', 'buf:']
        for _ in range(WBL * 4096 // 32):
            out.append('    .dword ' + ', '.join('0x%016x' % rnd.getrandbits(64) for _ in range(4)))
        out.append('ptr:')
        for _ in range(128 + 60 * 10):
            out.append('    .dword buf + %d' % (4096 * rnd.randrange(WBL) + 64 * rnd.choice(sets)))
    if kind == 'br':
        def fbody(fi, inner):                              # a function: ALU runs, data branches, a call of g
            o = []
            for _ in range(rnd.randint(1, 4)):
                c = rnd.random()
                if c < 0.4:
                    l = new()
                    o.append('    %s %s, %s, %s' % (rnd.choice(BR), rnd.choice(free), rnd.choice(free), l))
                    o += alus(rnd.randint(0, 4)); o.append(l + ':')
                elif c < 0.5 and inner:
                    o.append('    jal t0, g%d' % rnd.randrange(nf))
                elif c < 0.6 and inner:                    # through a register: a jalr call (the BTB)
                    o += ['    la x6, g%d' % rnd.randrange(nf), '    jalr t0, x6']
                elif c < 0.7 and inner:                    # k returns 4 bytes on: the RAS mispredicts
                    r = rnd.choice(free)
                    o += ['    jal t0, k%d' % rnd.randrange(nf), '    .option push', '    .option norvc',
                          '    addi %s, %s, 1' % (r, r), '    .option pop']
                else:
                    o += alus(rnd.randint(1, 4))
            return o
        for fi in range(nf):
            out.append('f%d:' % fi); out += fbody(fi, True); out.append('    ret')
            out.append('g%d:' % fi); out += fbody(fi, False); out.append('    jr t0')
            out.append('k%d:' % fi); out += alus(rnd.randint(0, 3)); out += ['    addi t0, t0, 4', '    jr t0']
    out += ['',
            '    .section .tohost, "aw", @progbits', '    .align 6',
            '    .globl tohost', 'tohost: .dword 0', '    .align 6', '    .globl fromhost', 'fromhost: .dword 0']
    print('\n'.join(out))


main()
