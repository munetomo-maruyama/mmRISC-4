#!/usr/bin/env python3
#---------------------------------------------------------------------------
# gen_vm.py : random programs under Sv39 (Plan/P1.md S3.2), ending at the symbol `pass`
# (tb_core -exit pass), with the bench's interrupts (-irq n)
#
#   ./gen_vm.py <seed> <n> [pmp] > prog.S    (build.sh gives the sections their addresses)
#
# A loop of n steps run 4 to 7 times, in M (with and without MPRV), S and U. Memory:
#   0x8000_0000  the start, the handlers, the tables (at 0x8010_0000): a 2 MB page, S's
#   0x8020_0000  the loop, S's 4 KB pages; 0x8040_0000 the same pages again as U's: the M
#                handler puts the pc into the one of the level it goes back to.
#                0x8080_0000 the same again, a 2 MB page to read them (S's handler)
#   0x8100_0000  the window: PAGES pages of 4 KB (more than the DTLB has), each mapped to any
#                page of the same range (synonyms) with any permission; in M without MPRV, or
#                with satp 0, the addresses are the physical ones, and are memory too
#   0x8120_0000  two 2 MB pages of any permission
#   0x1100_0000  two pages of the devices
# Two roots, which differ in the window's tables. Steps: loads and stores everywhere,
#   misaligned ones, LR / SC / AMOs, cbo.zero; an entry of the tables written anew, then
#   sfence.vma; an entry of the loop's pages made invalid (V, X or A), then sfence.vma: the M
#   handler repairs it at the fetch page fault; satp written (either root, or 0), with
#   sfence.vma or without; mstatus (SUM, MXR, MPRV, MPP...), medeleg; ecall, mret, sret; a chain
#   of jumps over 36 pages (more than the ITLB has); chunks laid across the pages' ends; branches on
#   the data over all of these.
# Not here: what would depend on how long a TLB keeps an entry (a table changed and used
#   without sfence.vma: TVM stays 0; no interrupt's handler uses the window).
# With pmp (P1 S3.3, ../plat): PMP's entries written at random among the steps, with no sfence.vma.
#   Entries 0 to 4 on the window, the large pages, the window's tables, the devices (NAPOT, 1 and 2
#   TOR as well; any low bits, bounds beyond the memory); every other program locks some (M mode is
#   checked then). 5 and 6 on pages of the loop, to be read always; these and 3 (a walk's) are never
#   locked: the M handler takes them away at a fetch access fault (not delegated). 7: everything.
#   U runs with satp 0 too.
# Kept: x20 (the window), x21 (the devices), x26, x27 as gen_sy.py's; x1 the chain's
#   return, x2, x3, x28, x29 the M handler's, x4, x30, x31 S's.
#---------------------------------------------------------------------------
import random, sys
seed, n = int(sys.argv[1]), int(sys.argv[2])
PMP = len(sys.argv) > 3
r = random.Random(seed * 104729 + 5)
PAGES = 48
WIN, BIG, DEV = 0x81000000, 0x81200000, 0x11000000
R = [5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 22, 23, 24, 25]
x = lambda: 'x%d' % r.choice(R)
out = []
def e(s): out.append('    ' + s)
hot = [r.randrange(PAGES) for _ in range(6)] if seed % 2 else list(range(PAGES))   # odd seeds: a few pages mostly

def flags():
    f = 0xcf | (r.getrandbits(1) << 4) | (r.getrandbits(3) << 7 & 0x300) | (r.getrandbits(1) << 5)     # V R W X A D; U, RSW, G
    k = r.random()
    if   k < 0.07: f &= ~1
    elif k < 0.12: f &= ~0x40
    elif k < 0.20: f &= ~0x80
    elif k < 0.28: f &= ~4
    elif k < 0.33: f &= ~6
    elif k < 0.35: f &= ~2
    elif k < 0.37: f |= 1 << r.randrange(54, 64)
    elif k < 0.38: f &= ~0xe                          # a pointer at level 0 (or to a table that is none: A, D set)
    return f
def pte4():
    pa = WIN + 4096 * r.randrange(PAGES)
    if r.random() < 0.03: pa |= 1 << r.randrange(40, 56)
    return (pa >> 12 << 10) | flags()
def pte2m():
    pa = r.choice([0x81200000, 0x81400000])
    if r.random() < 0.05: pa += 4096 << r.randrange(9)
    return (pa >> 12 << 10) | flags()

def addr(sz, mis):
    k = r.random()
    if k < 0.85: a = WIN + 4096 * (r.choice(hot) if r.random() < 0.7 else r.randrange(PAGES)) + (r.randrange(0, 256) if r.random() < 0.5 else r.randrange(4096))
    else:        a = BIG + r.randrange(0x400000)
    a &= ~((1 << sz) - 1)
    if mis and sz: a += r.randrange(1, 1 << sz)
    return a
def ld(sz): return r.choice([['lb', 'lbu'], ['lh', 'lhu'], ['lw', 'lwu'], ['ld']][sz])
rf = random.Random(seed * 7919 + 5)                   # FP (P1 S4.2), of its own numbers: the rest as before
f_ = lambda: 'f%d' % rf.randrange(12)
def mem(mis):
    sz = r.choice([0, 1, 2, 3, 3]); b = 'x%d' % r.choice(R)
    e('li %s, 0x%x' % (b, addr(sz, mis)))
    for _ in range(r.choice([1, 1, 2, 4])):
        o = r.randrange(-8, 8) * 8
        if sz and rf.random() < 0.3:                  # an FP load or store, now and then an operation for its data or on it
            if rf.random() < 0.4: e(rf.choice(['fadd.d', 'fmul.d', 'fsgnjx.d', 'fdiv.d']) + ' %s, %s, %s' % (f_(), f_(), f_()))
            e('%s %s, %d(%s)' % (rf.choice(['fl', 'fl', 'fs']) + 'bhwd'[sz], f_(), o, b))
            if rf.random() < 0.3: e('fmv.x.d x7, %s' % f_())
            continue
        if r.random() < 0.55: e('%s %s, %d(%s)' % (ld(sz), r.choice([y for y in R if 'x%d' % y != b]) and x() if False else 'x%d' % r.choice([y for y in R if 'x%d' % y != b]), o, b))
        else:                 e('%s %s, %d(%s)' % (['sb', 'sh', 'sw', 'sd'][sz], x(), o, b))
def atom():
    w = r.choice(['w', 'd']); sz = 3 if w == 'd' else 2
    e('li x6, 0x%x' % addr(sz, r.random() < 0.15))
    k = r.random()
    if   k < 0.15: e('lr.%s %s, (x6)' % (w, x()))
    elif k < 0.25: e('sc.%s %s, %s, (x6)' % (w, x(), x()))
    elif k < 0.40: e('lr.%s x7, (x6)' % w); e('add x7, x7, x8'); e('sc.%s x7, x7, (x6)' % w)
    else:          e('amo%s.%s %s, %s, (x6)' % (r.choice(['add', 'swap', 'max', 'xor']), w, x(), x()))
def sfence(va):
    k = r.random()
    if k < 0.5: e('sfence.vma x7, x0')
    elif k < 0.6: e('sfence.vma x7, x0'); e('sfence.vma')
    else: e('sfence.vma')
def pte():                                            # an entry of the window's tables
    if r.random() < 0.85:
        i = r.choice(hot) if r.random() < 0.7 else r.randrange(PAGES)
        a, v, va = '%s + %d' % (r.choice(['0x80104000', '0x80108000']), 8 * i), pte4(), WIN + 4096 * i
    else:
        i = r.randrange(2)
        a, v, va = '%s + %d' % (r.choice(['0x80102000', '0x80106000']), 8 * (9 + i)), pte2m(), BIG + (i << 21)
    e('li x5, %s' % a); e('li x6, 0x%x' % v); e('li x7, 0x%x' % va)
    e('sd x6, 0(x5)'); sfence(va)
def cpte():                                           # a page of the loop, not this one, made invalid
    m = r.choice([1, 8, 0x40, 0x49])
    out.append('    .balign 64')
    e('auipc x5, 0'); e('srli x5, x5, 12'); e('xori x5, x5, %d' % r.randrange(1, 16)); e('andi x5, x5, 15')
    e('slli x5, x5, 3'); e('li x6, 0x%x' % (0x80110000 + 4096 * r.randrange(2))); e('add x5, x5, x6')
    e('ld x7, 0(x5)'); e('andi x7, x7, %d' % ~m); e('sd x7, 0(x5)'); e('sfence.vma')
def satp():
    k = r.random()
    v = 0 if k < 0.12 else (8 << 60) | (r.getrandbits(16) << 44) | (0x80100 if r.random() < 0.6 else 0x80101)
    e('li x5, 0x%x' % v); e('csrw satp, x5')
    if r.random() < 0.5: e('sfence.vma')
def csr():
    op = r.choice(['csrrw', 'csrrs', 'csrrc']); d = r.choice([x(), 'x0']); k = r.random()
    if   k < 0.55: e('li x5, %d' % (r.getrandbits(22) & 0x2e19aa)); e('%s %s, %s, x5' % (r.choice(['csrrs', 'csrrs', 'csrrc']), d, r.choice(['mstatus', 'mstatus', 'mstatus', 'sstatus'])))
    elif k < 0.70: e('li x5, %d' % (r.getrandbits(16) & (0xa0fd if PMP else 0xa0ff))); e('csrrw %s, medeleg, x5' % d)
    elif k < 0.78: e('li x5, %d' % (r.getrandbits(12) & 0x222)); e('csrrw %s, mideleg, x5' % d)
    elif k < 0.84: e('li x5, %d' % (r.getrandbits(12) & 0xaaa | 0x800)); e('csrrw %s, mie, x5' % d)
    elif k < 0.88: e('csrrsi x0, %s, 2' % r.choice(['mip', 'sip']))
    else:          e('csrr %s, %s' % (x(), r.choice(['mtval', 'stval', 'mcause', 'scause', 'mepc', 'sepc', 'satp', 'mstatus', 'sstatus'])))
def napot(a, lg):                                      # pmpaddr of 2^lg bytes at a, any bits below the grain
    v = (a >> 2) & ~((1 << (lg - 2)) - 1) | ((1 << (lg - 3)) - 1)
    return v & ~0x1ff | r.getrandbits(9)
def winpa(): return WIN + 4096 * (r.choice(hot) if r.random() < 0.7 else r.randrange(PAGES))
def pmpa(i):
    k = r.random()
    if i in (1, 2) and k < 0.6:                       # a bound for TOR
        a = (winpa() >> 2) + r.getrandbits(10)
        return a | 1 << r.randrange(38, 54) if i == 2 and r.random() < 0.1 else a
    if i == 3 and k < 0.4: return napot(r.choice([0x80104000, 0x80108000, 0x80102000]), 12)
    if i == 4 and k < 0.3: return napot(DEV, r.choice([12, 13]))
    if i >= 5: return napot(0x80200000 + 4096 * r.randrange(16), r.choice([12, 12, 13]))
    if k > 0.95: return napot(WIN, 12) | 1 << r.randrange(38, 54)          # beyond the memory: matches nothing
    if k > 0.85: return napot(r.choice([0x81200000, 0x81400000]), r.choice([12, 20, 21, 22]))
    return napot(winpa(), r.choice([12, 12, 12, 13, 14, 16, 18]))
def pmpc(i):
    p = r.choice([7, 7, 0, 1, 3, 4, 5, 5, 6, 2])
    if i >= 5: p = r.choice([1, 1, 3, 5, 7])
    m = r.choice([0, 8, 8, 0x18]) if i in (1, 2) else r.choice([0, 0x18, 0x18, 0x10])
    lk = 0x80 if i in (0, 1, 2, 4) and seed % 2 and r.random() < 0.06 else 0
    return p | m | lk
def pmp():
    i = r.randrange(7); k = r.random()
    if k < 0.35: e('li x5, 0x%x' % pmpa(i)); e('csrw pmpaddr%d, x5' % i)
    elif k < 0.75:
        e('li x5, 0x%x' % (0xff << 8 * i)); e('csrc pmpcfg0, x5')
        e('li x5, 0x%x' % (pmpc(i) << 8 * i)); e('csrrs %s, pmpcfg0, x5' % x())
    elif k < 0.9:
        e('li x5, 0x%x' % (0x1f << 56 | sum(pmpc(j) << 8 * j for j in range(7)))); e('csrrw %s, pmpcfg0, x5' % x())
    else: e('csrr %s, %s' % (x(), r.choice(['pmpaddr%d' % r.randrange(9), 'pmpaddr%d' % r.randrange(8), 'pmpcfg0', 'pmpcfg2'])))
def alu():
    k = r.random()
    if k < 0.8: e('%s %s, %s, %s' % (r.choice(['add', 'sub', 'xor', 'or', 'and', 'sltu', 'addw', 'sh2add']), x(), x(), x()))
    else:       e('%s %s, %s, %s' % (r.choice(['mul', 'div', 'remu', 'sll']), x(), x(), x()))
def dev():
    sz = r.choice([0, 1, 2, 3]); off = r.randrange(0, 256) & ~((1 << sz) - 1)
    if sz and rf.random() < 0.2: e('%s %s, %d(x21)' % (rf.choice(['fl', 'fs']) + 'bhwd'[sz], f_(), off)); return
    if r.random() < 0.6: e('%s %s, %d(x21)' % (ld(sz), x(), off))
    else:                e('%s %s, %d(x21)' % (['sb', 'sh', 'sw', 'sd'][sz], x(), off))
def one():
    if PMP and r.random() < 0.06: return pmp()
    k = r.random()
    if   k < 0.20: alu()
    elif k < 0.58: mem(False)
    elif k < 0.62: mem(True)
    elif k < 0.70: atom()
    elif k < 0.72: e('li x6, 0x%x' % addr(0, False)); e('cbo.zero (x6)')
    elif k < 0.78: csr()
    elif k < 0.85: pte()
    elif k < 0.87: cpte()
    elif k < 0.895: satp()
    elif k < 0.935: e('ecall')
    elif k < 0.95: e(r.choice(['fence', 'fence.i', 'sfence.vma', 'ebreak', '.word 0xffffffff', 'wfi']))
    elif k < 0.96: e('jal x1, chain')
    else: dev()

head = '''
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
    csrw pmpcfg0, x5
    csrwi menvcfg, 0
    li x5, 0x80
    csrw menvcfg, x5
    csrw senvcfg, x5'''
if PMP:                                               # entry 7 has everything, 0 to 6 their first values
    a, b = head.split('    li x5, -1\n')
    b = b[b.index('    csrwi menvcfg'):]
    head = a + ''.join('    li x5, 0x%x\n    csrw pmpaddr%d, x5\n' % (-1 & (1 << 64) - 1 if i == 7 else pmpa(i), i) for i in range(8)) + \
        '    li x5, 0x%x\n    csrw pmpcfg0, x5\n' % (0x1f << 56 | sum((pmpc(j) & 0x7f) << 8 * j for j in range(7))) + b
print(head)
for i in R: print('    li x%d, %d' % (i, r.choice([0, 1, -1, r.getrandbits(64) - 2**63, r.getrandbits(12)])))
for i in (1, 2, 3, 4, 28, 29, 30, 31): print('    li x%d, 0' % i)
print('    li x5, 0x6000\n    csrs mstatus, x5')
for i in range(12): print('    %s f%d, x%d' % (rf.choice(['fmv.d.x', 'fcvt.d.l', 'fcvt.s.l']), i, rf.choice(R)))
print('    li x20, 0x%x\n    li x21, 0x%x\n    li x26, %d\n    li x27, %d' % (WIN, DEV, r.getrandbits(30), r.randrange(4, 8)))
body = '''    li x5, 0x%x
    csrw mie, x5
    li x5, (8 << 60) | 0x80100
    csrw satp, x5
    sfence.vma
    li x5, 0x80200000
    jr x5
pass:
    j pass

    # the M handler: back into the loop's page of the level it goes to
    .balign 4
mh: csrr x28, mcause
    bltz x28, 2f
    beqz x27, pass
    csrr x3, mepc
    slli x3, x3, 43
    srli x3, x3, 43
    addi x29, x28, -12
    beqz x29, 3f
    li x2, 0x80200000                        # over the instruction (read where it is)
    add x2, x2, x3
    lhu x29, 0(x2)
    andi x29, x29, 3
    addi x29, x29, -3
    seqz x29, x29
    slli x29, x29, 1
    add x3, x3, x29
    addi x3, x3, 2
    csrr x29, mtval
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
1:  li x2, 0x80200000
    csrr x29, mstatus
    srli x29, x29, 11
    andi x29, x29, 3
    bnez x29, 4f
    li x2, 0x80400000
    csrr x28, satp
    bnez x28, 4f
    li x28, (8 << 60) | 0x80100
    csrw satp, x28
4:  add x3, x3, x2
    csrw mepc, x3
    mret
2:  csrci mip, 2
    mret
3:  csrr x28, mtval                          # a fetch page fault: the page of the level's, valid again
    srli x28, x28, 12
    andi x28, x28, 511
    slli x28, x28, 3
    li x2, 0x80110000
    add x2, x2, x28
    csrr x29, mstatus
    srli x29, x29, 11
    andi x29, x29, 3
    seqz x29, x29
    slli x29, x29, 12
    add x2, x2, x29
    ld x28, 0(x2)
    ori x28, x28, 0x49
    sd x28, 0(x2)
    sfence.vma
    j 1b

    .balign 4
sh: csrr x30, scause
    csrr x31, stval
    bltz x30, 2f
    csrr x30, sepc
    slli x4, x30, 43
    srli x4, x4, 43
    csrr x31, satp
    li x30, 0x80200000
    beqz x31, 1f
    li x30, 0x80800000
1:  add x4, x4, x30
    lhu x31, 0(x4)
    csrr x30, sepc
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
''' % (r.getrandbits(12) & 0xaaa | 0x800)
if PMP:
    # a fetch access fault: entries 5, 6 and 3 (a walk) off; U with satp 0: the loop where it is
    body = body.replace('''    addi x29, x28, -12
''', '''    addi x29, x28, -1
    bnez x29, 5f
    li x29, 0x1f1f001f000000
    csrc pmpcfg0, x29
    j 1f
5:  addi x29, x28, -12
''').replace('''    li x2, 0x80400000
    csrr x28, satp
    bnez x28, 4f
    li x28, (8 << 60) | 0x80100
    csrw satp, x28
''', '''    csrr x28, satp
    beqz x28, 4f
    li x2, 0x80400000
''')
print(body)

lab = 0
for i in range(n):
    k = r.random()
    if i % 20 == 10 or k < 0.02:             # on to the end of the next page
        lab += 1
        out.append('    j 7f\n    .balign 4096\n    .skip %d\n7:' % (4096 - 2 * r.randrange(1, 40)))
    if k < 0.12:
        e('%s %s, %s, 80f' % (r.choice(['beq', 'bne', 'blt', 'bgeu']), x(), x()))
        for _ in range(r.randrange(1, 5)): one()
        out.append('80:')
    elif k < 0.15:
        e('la x5, 90f'); w = r.choice('ms')
        if w == 's': e('li x6, 0x100'); e('csrs sstatus, x6')
        e('csrw %sepc, x5' % w); e('%sret' % w)
        out.append('90:')
    elif k < 0.19:                           # a slow branch, what is behind it runs on a wrong path
        e('div x7, x8, x9'); e('div x7, x7, x10'); e('%s x7, x0, 80f' % r.choice(['beq', 'bne', 'bge']))
        for _ in range(r.randrange(2, 8)): one()
        out.append('80:')
    else: one()
print('    .section .code, "ax"\nloop:')
print('\n'.join(out))
print('''    addi x27, x27, -1
    beqz x27, 1f
    j loop
1:  ecall                                    # (the M handler: x27 is 0)
    j 1b
    .balign 4096
chain:''')
for i in range(36): print('    j 1f\n    .balign 4096\n    .skip %d\n1:' % (64 * r.randrange(1, 60)))
print('    ret\n    .balign 4096')

# the tables
def tab(a, m): return '\n    .org 0x%x\n' % (a - 0x80100000) + '\n'.join('    .org 0x%x\n    .dword 0x%x' % (a - 0x80100000 + 8 * i, m[i]) for i in sorted(m))
P = lambda a: (a >> 12 << 10) | 1
L = lambda a, f: (a >> 12 << 10) | f
print('    .section .tabs, "aw"')
T = {}
for root, l1, dt in ((0x80100000, 0x80102000, 0x80104000), (0x80101000, 0x80106000, 0x80108000)):
    T[root] = {0: P(0x8010a000), 2: P(l1)}
    T[l1] = {0: L(0x80000000, 0xef), 1: P(0x80110000), 2: P(0x80111000), 4: L(0x80200000, 0xc3), 8: P(dt), 9: pte2m(), 10: pte2m()}
    T[dt] = {i: pte4() for i in range(PAGES)}
T[0x8010a000] = {0x11000000 >> 21: P(0x8010b000)}
T[0x8010b000] = {0: L(DEV, 0xc7 | r.getrandbits(1) << 4), 1: L(DEV, 0xc7 | r.getrandbits(1) << 4)}
T[0x80110000] = {i: L(0x80200000 + 4096 * i, 0x4b) for i in range(512)}
T[0x80111000] = {i: L(0x80200000 + 4096 * i, 0x5b) for i in range(512)}
for a in sorted(T): print(tab(a, T[a]))
print('''    .section .win, "aw"
    .fill %d, 8, 0x8123456789abcdef''' % (512 * PAGES))
