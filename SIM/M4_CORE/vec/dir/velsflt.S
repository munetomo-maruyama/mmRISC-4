# the loads and stores by elements and vle<w>ff.v (P2 V4) with an element that faults on the way: vstart, vl, what the elements
# before it did, the cause and the address. Pages (Sv39, MPRV, U): 0 there, 1 not valid, 2 taken away by the PMP, 3 there,
# 4 only to be read. Also devices, addresses that are not canonical, faults of elements masked out or before vstart
.macro SHOW                     # what is left, then vstart 0
csrr s4, vstart
csrr s5, vl
csrwi vstart, 0
.endm
.macro TRY insn:vararg          # in all ways: as it is, masked, from element 2 on
\insn
SHOW
\insn, v0.t
SHOW
csrwi vstart, 2
\insn
SHOW
csrwi vstart, 3
\insn, v0.t
SHOW
.endm
.macro FF insn:vararg           # it shortens vl: set anew
\insn
SHOW
vsetvli x0, s2, e32, m1, ta, ma
\insn, v0.t
SHOW
vsetvli x0, s2, e32, m1, ta, ma
csrwi vstart, 1
\insn
SHOW
vsetvli x0, s2, e32, m1, ta, ma
.endm
.section .text.init
.globl _start
_start:
la t0, handler
csrw mtvec, t0
li t0, 0x2600
csrs mstatus, t0
la t0, buf + 8192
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
sd t0, 0(t1)
add t0, t0, t2
add t0, t0, t2
sd t0, 16(t1)
add t0, t0, t2
sd t0, 24(t1)
add t0, t0, t2
xori t0, t0, 4
sd t0, 32(t1)
                                # page 5: a device
li t0, (0x10000000 >> 2) | 0xd7
sd t0, 40(t1)
sfence.vma
li s2, 8
vsetivli x0, 8, e32, m1, ta, ma
vid.v v1
vsll.vi v1, v1, 2
li t0, 0xba
vmv.s.x v0, t0
li t0, 0x1800
csrc mstatus, t0
li t0, 0x20000
csrs mstatus, t0
li s0, 2
li s6, 0x40000000
li s7, 4096
1:
.irp pg, 1, 2, 3, 4, 5
.irp el, 0, 1, 4, 6
li a0, 0x40000000 + \pg * 4096 - 8 * \el
li a1, 8
TRY vlse32.v v4, (a0), a1
TRY vsse32.v v4, (a0), a1
li a0, 0x40000000 + \pg * 4096 - 4 * \el
TRY vluxei32.v v5, (a0), v1
TRY vsoxei32.v v5, (a0), v1
FF vle32ff.v v6, (a0)
li a0, 0x40000000 + \pg * 4096 - 12 * \el - 4
TRY vlseg3e32.v v8, (a0)
TRY vsseg3e32.v v8, (a0)
FF vlseg3e32ff.v v12, (a0)
.endr
.endr
# from the good page 3 down to the PMP's; from 4 to 3: a store's first elements fault, then none would
li a0, 0x40003008
li a1, -4
TRY vlse32.v v4, (a0), a1
TRY vsse32.v v4, (a0), a1
li a0, 0x40004008
TRY vsse32.v v4, (a0), a1
# misaligned from the third on: the index
vmv.s.x v2, x0
vadd.vi v2, v1, 0
li t0, 2
vmv.v.i v3, 0
vslideup.vi v3, v1, 1
vslide1down.vx v3, v3, t0
li a0, 0x40000100
TRY vluxei32.v v5, (a0), v3
TRY vsuxei32.v v5, (a0), v3
# not canonical, at once and from an element on
li a0, 0x8040000000
TRY vlse32.v v4, (a0), a1
li a0, 0x4000000000 - 8
li a1, 4
TRY vsse32.v v4, (a0), a1
FF vle32ff.v v6, (a0)
# the same page many times and others between: strides of a page
li a0, 0x40000010
li a1, 0x3000
vsetivli x0, 2, e32, m1, ta, ma
vlse32.v v4, (a0), a1
SHOW
vsse32.v v4, (a0), a1
SHOW
vsetivli x0, 8, e32, m1, ta, ma
vlse32.v v7, (a0), x0
SHOW
vsse32.v v7, (a0), x0
SHOW
# vl after a load that was cut short is seen by the next ones; two in a row
li a0, 0x40001000 - 20
vle32ff.v v6, (a0)
vadd.vi v7, v6, 1
vle32ff.v v8, (a0)
csrr s5, vl
vsetvli s5, x0, e32, m1, ta, ma
vle32ff.v v9, (a0)
bnez s5, 2f
vle32ff.v v10, (a0)
2:
vsetvli x0, x0, e16, mf2, ta, ma
csrr s5, vl
vadd.vi v11, v9, 1
vsetivli x0, 8, e32, m1, ta, ma
addi s0, s0, -1
beqz s0, 3f
j 1b
3:
li t0, 0x20000
csrc mstatus, t0
fence
.globl pass
pass: j pass
.align 2
handler:
csrr s1, mcause
csrr s3, mtval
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
buf:
.rept 2560
.dword 0x0123456789abcdef * (. - buf + 9)
.endr
