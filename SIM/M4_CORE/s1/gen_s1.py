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
    else:
        sys.exit('unknown kind ' + kind)
    out += ['pass:', '    j pass', '',
            '    .section .tohost, "aw", @progbits', '    .align 6',
            '    .globl tohost', 'tohost: .dword 0', '    .align 6', '    .globl fromhost', 'fromhost: .dword 0']
    print('\n'.join(out))


main()
