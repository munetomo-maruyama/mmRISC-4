# a masked load or store in two pages that both fault, each with another cause (P2 V2): the cause and the address are
# the first active element's. Pages (Sv39, MPRV, U): 0 not valid, 1 taken away by the PMP, 2 not valid, 3 there, 4 not valid
# Also: only elements of the good page active (the rest is left out), an address that is not canonical
.macro TR mask, insn:vararg
li t0, \mask
vmv.s.x v0, t0
\insn
.endm
.section .text.init
.globl _start
_start:
la t0, handler
csrw mtvec, t0
li t0, 0x2600
csrs mstatus, t0
la t0, buf + 4096
srli t0, t0, 2
ori t0, t0, 0x1ff
csrw pmpaddr0, t0
li t0, -1
csrw pmpaddr1, t0
li t0, 0x1f18
csrw pmpcfg0, t0
la t0, pt2
srli t0, t0, 12
li t1, 8 << 60
or t0, t0, t1
csrw satp, t0
la t0, pt1
srli t0, t0, 2
ori t0, t0, 1
la t1, pt2
sd t0, 8(t1)
la t0, pt0
srli t0, t0, 2
ori t0, t0, 1
la t1, pt1
sd t0, 0(t1)
la t0, buf
srli t0, t0, 2
ori t0, t0, 0xd7
la t1, pt0
li t2, 1024
add t0, t0, t2
sd t0, 8(t1)
add t0, t0, t2
add t0, t0, t2
sd t0, 24(t1)
sfence.vma
vsetivli x0, 4, e32, m1, ta, ma
vmv.v.i v2, 3
li a0, 0x40000ff8               # pages 0, 1
li a1, 0x40001ff8               # pages 1, 2
li a2, 0x40002ff8               # pages 2, 3
li t0, 0x1800
csrc mstatus, t0
li t0, 0x20000
csrs mstatus, t0
li a3, 0x40003ff8               # pages 3, 4
li a4, 0x8040003000             # page 3 but for bit 39
li s0, 3
1:
TR 4, vle32.v v4, (a0), v0.t
TR 8, vse32.v v2, (a0), v0.t
TR 2, vle32.v v4, (a0), v0.t
TR 15, vse32.v v2, (a0), v0.t
TR 4, vle32.v v4, (a1), v0.t
TR 8, vse32.v v2, (a1), v0.t
TR 2, vle32.v v4, (a1), v0.t
TR 15, vse32.v v2, (a1), v0.t
TR 12, vse32.v v2, (a2), v0.t
TR 12, vle32.v v4, (a2), v0.t
TR 6, vle32.v v4, (a2), v0.t
TR 0, vse32.v v2, (a0), v0.t
vle32.v v4, (a0)
vse32.v v2, (a1)
vle32.v v4, (a4)
vse32.v v2, (a4)
vsetivli x0, 16, e32, m2, ta, ma
vmv.v.i v2, 5
TR 3, vse32.v v2, (a3), v0.t
TR 1, vle32.v v4, (a3), v0.t
TR 2, vse32.v v2, (a3), v0.t
TR 3, vle32.v v6, (a3), v0.t
TR 7, vle32.v v6, (a3), v0.t
vmv.x.s t0, v4
vmv.x.s t0, v6
vsetivli x0, 4, e32, m1, ta, ma
addi s0, s0, -1
bnez s0, 1b
li t0, 0x20000
csrc mstatus, t0
fence
.globl pass
pass: j pass
.align 2
handler:
csrr s1, mcause
csrr s2, mtval
csrr t6, mepc
addi t6, t6, 4
csrw mepc, t6
mret                            # (MPP is U again, MPRV as it was)
.section .tohost,"aw"
.globl tohost
.align 6
tohost: .dword 0
.align 6
.globl fromhost
fromhost: .dword 0
.align 12
pt2: .zero 4096
pt1: .zero 4096
pt0: .zero 4096
buf: .zero 16384
