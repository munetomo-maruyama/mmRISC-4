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
#---------------------------------------------------------------------------
import random, sys

R3 = ['add', 'sub', 'slt', 'sltu', 'xor', 'or', 'and', 'addw', 'subw',
      'sh1add', 'sh2add', 'sh3add', 'add.uw', 'sh1add.uw', 'sh2add.uw', 'sh3add.uw',
      'andn', 'orn', 'xnor', 'czero.eqz', 'czero.nez']
RI = [('addi', 12), ('slti', 12), ('sltiu', 12), ('xori', 12), ('ori', 12), ('andi', 12), ('addiw', 12)]
SH = [('slli', 6), ('srli', 6), ('srai', 6), ('slliw', 5), ('srliw', 5), ('sraiw', 5), ('bexti', 6)]
R2 = ['sext.b', 'sext.h', 'zext.h', 'mv', 'neg', 'not']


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
    else:
        sys.exit('unknown kind ' + kind)
    out += ['pass:', '    j pass']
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
