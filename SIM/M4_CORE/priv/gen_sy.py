#!/usr/bin/env python3
#---------------------------------------------------------------------------
# gen_sy.py : random programs for the privileged part (Plan/P1.md S3.1), ending at
# the symbol `pass` as s1's (tb_core -exit pass), with the bench's interrupts (-irq n)
#
#   ./gen_sy.py <seed> <n> > prog.S
#
# A loop of n instructions run 4 to 8 times, in M, S and U: the CSRs read and written (at a
# level without the right: illegal instructions), ecall (its handler goes back at a level
# chosen by a counter), ebreak, illegal words, misaligned loads, stores, LR / SC / AMOs,
# Zcb's and Zimop's neighbours (reserved), cbo.zero, the fences, sfence.vma, wfi, mret and sret out of place, device loads and stores
# (twice or never, if an interrupt were taken at the wrong moment), among ALU, divide and memory
# uops; and forward branches on the data over all of these (killed when mispredicted).
# Two handlers: M's (x28, x29), S's for what is delegated (x30, x31): they read the trap's CSRs
# and step over the instruction, or clear SSIP for an interrupt.
# Kept: x20 (the buffer), x21 (the device), x26 (the handler's counter), x27 (the loop).
#---------------------------------------------------------------------------
import random, sys
seed, n = int(sys.argv[1]), int(sys.argv[2])
DEV = 0.45 if seed % 4 == 0 else 0.05             # every fourth program: mostly device accesses
r = random.Random(seed * 7919 + 17)
R = [5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 22, 23, 24, 25]
x = lambda: 'x%d' % r.choice(R)
out, lab = [], 0
def e(s): out.append('    ' + s)

def alu():
    k = r.random()
    if k < 0.75: e('%s %s, %s, %s' % (r.choice(['add', 'sub', 'xor', 'or', 'and', 'sltu', 'addw', 'sh2add']), x(), x(), x()))
    else:        e('%s %s, %s, %s' % (r.choice(['mul', 'div', 'remu', 'sll', 'mulhu']), x(), x(), x()))

def csr():
    k = r.random()
    op = r.choice(['csrrw', 'csrrs', 'csrrc'])
    d = r.choice([x(), x(), 'x0'])
    if k < 0.30: e('%s %s, %s, %s' % (op, d, r.choice(['mscratch', 'sscratch', 'mepc', 'sepc', 'mtval', 'stval']), r.choice([x(), x(), 'x0'])))
    elif k < 0.45: e('%si %s, %s, %d' % (op, d, r.choice(['mscratch', 'sscratch']), r.randrange(32)))
    elif k < 0.60:                           # mstatus: MIE, SIE, MPIE, SPIE, SPP, MPP, SUM, MXR, TVM, TW (not TSR: S's handler returns by sret)
        e('li x5, %d' % (r.getrandbits(23) & 0x3c19aa)); e('%s %s, %s, x5' % (r.choice(['csrrs', 'csrrs', 'csrrc']), d, r.choice(['mstatus', 'mstatus', 'sstatus'])))
    elif k < 0.70: e('li x5, %d' % (r.getrandbits(12) & 0xaaa | 0x800)); e('csrrw %s, mie, x5' % d)
    elif k < 0.74: e('csrrs %s, %s, %s' % (d, r.choice(['mip', 'sip']), 'x0')); e('csrrsi x0, %s, 2' % r.choice(['mip', 'sip']))
    elif k < 0.80: e('li x5, %d' % (r.getrandbits(16) & 0xb0ff)); e('csrrw %s, medeleg, x5' % d)
    elif k < 0.85: e('li x5, %d' % (r.getrandbits(12) & 0x222)); e('csrrw %s, mideleg, x5' % d)
    elif k < 0.90: e('csrrwi %s, %s, %d' % (d, r.choice(['mcounteren', 'scounteren']), r.randrange(8)))
    elif k < 0.94: e('li x5, %d' % r.choice([0, 0x80])); e('csrrw %s, %s, x5' % (d, r.choice(['menvcfg', 'senvcfg'])))
    else: e('csrrs %s, %s, x0' % (d, r.choice(['cycle', 'instret', 'minstret', 'time', 'misa', 'mhartid', 'satp', 'mvendorid', '0x5c0', '0x306', 'mconfigptr'])))

def mem(mis):
    sz = r.choice([0, 1, 2, 3])
    off = r.randrange(0, 1024) & ~((1 << sz) - 1)
    if mis and sz: off += r.randrange(1, 1 << sz)
    if r.random() < 0.5: e('%s %s, %d(x20)' % (['lb', 'lhu', 'lw', 'ld'][sz], x(), off))
    else:                e('%s %s, %d(x20)' % (['sb', 'sh', 'sw', 'sd'][sz], x(), off))

def atom():
    w = r.choice(['w', 'd'])
    a = r.randrange(0, 64) * 8 + (r.randrange(1, 8) if r.random() < 0.3 else 0)
    e('addi x6, x20, %d' % a)
    k = r.random()
    if k < 0.2:   e('lr.%s %s, (x6)' % (w, x()))
    elif k < 0.4: e('sc.%s %s, %s, (x6)' % (w, x(), x()))
    else:         e('amo%s.%s %s, %s, (x6)' % (r.choice(['add', 'swap', 'max', 'xor']), w, x(), x()))

def dev():
    sz = r.choice([0, 1, 2, 3]); off = r.randrange(0, 256) & ~((1 << sz) - 1)
    if r.random() < 0.1 and sz: off += 1
    if r.random() < 0.6: e('%s %s, %d(x21)' % (['lb', 'lh', 'lwu', 'ld'][sz], x(), off))
    else:                e('%s %s, %d(x21)' % (['sb', 'sh', 'sw', 'sd'][sz], x(), off))

def one(cut=False):
    if r.random() < DEV - 0.05: return dev()
    k = r.random()
    if   k < 0.34: alu()
    elif k < 0.46: mem(False)
    elif k < 0.52: mem(True)
    elif k < 0.70: csr()
    elif k < 0.75: e('ecall')
    elif k < 0.78: e(r.choice(['ebreak', 'c.ebreak', 'c.ebreak']))
    elif k < 0.82: e(r.choice(['.word 0xffffffff', '.half 0', '.word 0x0000000b', '.word 0x00007053', '.half 0x6101 & 0xe003', '.word 0x02000053', '.word 0x00052007', '.half 0x8c40', '.half 0x9c79', '.half 0x6401', '.half 0x6881', '.half 0x6081', '.word 0x81c0c2f3', '.word 0x8000c2f3', '.word 0xb1c0c2f3']))
    elif k < 0.87: atom()
    elif k < 0.89: e('addi x6, x20, %d' % (r.randrange(0, 16) * 64 + r.randrange(0, 8))); e('cbo.zero (x6)')
    elif k < 0.91: e(r.choice(['fence', 'fence.i', 'sfence.vma', 'sfence.vma x5, x6']))
    elif k < 0.92: e('wfi')
    elif k < 0.94: e('csrr %s, %s' % (x(), r.choice(['mcause', 'scause'])))
    elif k < 0.99: dev()
    else: e('nop')

def ret():                                   # an mret / sret whose target is the next instruction
    global lab
    lab += 1
    m = r.choice(['m', 's'])
    e('la x5, 90f')
    e('csrw %sepc, x5' % m); e('%sret' % m)  # (illegal where it is not allowed: stepped over)
    out.append('90:')

print('''
    .section .text.init
    .globl _start, pass
_start:
    la x5, mh
    csrw mtvec, x5
    la x5, sh
    csrw stvec, x5
    li x5, -1
    csrw pmpaddr0, x5
    li x5, 0x1f
    csrw pmpcfg0, x5''')
for i in R: print('    li x%d, %d' % (i, r.choice([0, 1, -1, r.getrandbits(64) - 2**63, r.getrandbits(12)])))
for i in (1, 2, 3, 4, 28, 29, 30, 31): print('    li x%d, 0' % i)
print('    la x20, buf\n    li x21, 0x11000000\n    li x26, %d\n    li x27, %d' % (r.getrandbits(30), r.randrange(4, 9)))
print('    li x5, 0x%x\n    csrw mie, x5' % (r.getrandbits(12) & 0xaaa | 0x800))
for i in range(n):
    k = r.random()
    if k < 0.10:
        lab += 1
        e('%s %s, %s, 80f' % (r.choice(['beq', 'bne', 'blt', 'bgeu']), x(), x()))
        for _ in range(r.randrange(1, 5)): one()
        out.append('80:')
    elif k < 0.12: ret()
    elif k < 0.14:                           # a slow branch, what is behind it runs on a wrong path
        e('div x7, x8, x9'); e('div x7, x7, x10'); e('%s x7, x0, 80f' % r.choice(['beq', 'bne', 'bge']))
        for _ in range(r.randrange(2, 8)): one()
        out.append('80:')
    else: one()
print('loop:')
print('\n'.join(out))
print('''    addi x27, x27, -1
    beqz x27, pass
    j loop
pass:
    j pass

    .balign 4
mh: csrr x28, mcause
    csrr x29, mtval
    csrr x29, mstatus
    bltz x28, 2f
    addi x28, x28, -8                        # an ecall: the level it goes back to by a counter
    sltiu x28, x28, 4
    beqz x28, 1f
    srli x28, x26, 3
    add x26, x26, x28
    addi x26, x26, 1
    li x29, 0x1800
    csrc mstatus, x29
    andi x28, x26, 3
    li x29, 2
    beq x28, x29, 1f
    slli x28, x28, 11
    csrs mstatus, x28
1:  csrr x28, mepc
    lhu x29, 0(x28)
    andi x29, x29, 3
    addi x29, x29, -3
    seqz x29, x29
    slli x29, x29, 1
    add x28, x28, x29
    addi x28, x28, 2
    csrw mepc, x28
    mret
2:  csrci mip, 2
    mret

    .balign 4
sh: csrr x30, scause
    csrr x31, stval
    csrr x31, sstatus
    bltz x30, 2f
    csrr x30, sepc
    lhu x31, 0(x30)
    andi x31, x31, 3
    addi x31, x31, -3
    seqz x31, x31
    slli x31, x31, 1
    add x30, x30, x31
    addi x30, x30, 2
    csrw sepc, x30
    sret
2:  csrci sip, 2
    sret

    .section .tohost
    .globl tohost
tohost: .dword 0
    .data
    .balign 64
buf: .fill 256, 8, 0x8123456789abcdef
''')
