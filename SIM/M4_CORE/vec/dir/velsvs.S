# the loads and stores by elements and vle<w>ff.v (P2 V4): mstatus.VS after each alone (also after one that is illegal or faults),
# vstart after an illegal one; vle<w>ff.v with mispredicted branches behind it while it waits for an older instruction
.macro VS insn:vararg
csrc mstatus, t2
csrs mstatus, t3
\insn
csrr s2, mstatus
csrr s3, vstart
csrwi vstart, 0
csrr s2, mstatus
.endm
.section .text.init
.globl _start
_start:
la t0, handler
csrw mtvec, t0
li t2, 0x600
li t3, 0x400                    # clean
csrs mstatus, t3
la a0, buf
li a1, 64
addi a2, a0, 2
vsetivli x0, 8, e32, m1, ta, ma
vid.v v2
vsll.vi v2, v2, 3
vlse32.v v1, (a0), a1
fence
VS nop
VS vlse32.v v1, (a0), a1
VS vsse32.v v1, (a0), a1
VS vluxei32.v v1, (a0), v2
VS vsuxei32.v v1, (a0), v2
VS vlseg2e32.v v4, (a0)
VS vsseg2e32.v v4, (a0)
VS vlseg2e32ff.v v4, (a0)
VS vle32ff.v v4, (a0)
VS vlse32.v v1, (a2), a1
VS vsse32.v v1, (a2), a1
.macro ILL insn:vararg
VS \insn
csrwi vstart, 3
\insn
csrr s3, vstart
csrwi vstart, 0
.endm
ILL .word 0xfab560a7            # vlseg8e32.v: past v31? (v1 .. v8: legal); stride
ILL .word 0xfab56ea7            # v29 .. v36
ILL .word 0x0ab57027 | 1 << 28  # mew
vsetivli x0, 8, e32, m2, ta, ma
ILL .word 0x0ab560a7            # vd not aligned
ILL .word 0x0ab560a7 & ~(1 << 25)
# the branches
li s0, 200
li s4, 0x12345
li s5, 77
1:
vsetivli x0, 16, e32, m2, ta, ma
div s6, s4, s5                  # the load is not the oldest for long
div s6, s6, s5
andi s7, s4, 60
add s7, s7, a0
andi s8, s4, 1
li t0, 4096 * 4 - 32
add s7, s7, t0
srli t1, s4, 3
xor s4, s4, t1
slli t1, s4, 7
xor s4, s4, t1
andi s9, s4, 1
andi s10, s4, 2
vle32ff.v v4, (s7)              # misaligned now and then at its end: see s11
beqz s9, 2f
addi s11, s11, 1
vadd.vi v6, v4, 1
2:
beqz s10, 3f
addi s11, s11, 3
vle32ff.v v8, (s7)
3:
vle32ff.v v10, (s7)
csrr s2, vl
vadd.vv v12, v4, v10
addi s0, s0, -1
bnez s0, 1b
# the same with a page behind it that is not there: each one looks at its elements first
la t0, pt2
srli t0, t0, 12
li t1, 8 << 60
or t0, t0, t1
li t1, -1
csrw pmpaddr0, t1
li t1, 0x1f
csrw pmpcfg0, t1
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
sd t0, 0(t1)
sfence.vma
li a3, 0x40000000 + 4096 - 64
li t0, 0x1800
csrc mstatus, t0
li t0, 0x20000
csrs mstatus, t0
li s0, 400
4:
vsetivli x0, 16, e32, m2, ta, ma
div s6, s4, s5
div s6, s6, s5
srli t1, s4, 3
xor s4, s4, t1
slli t1, s4, 7
xor s4, s4, t1
andi s7, s4, 60
add s7, s7, a3
andi s9, s4, 1
andi s10, s4, 2
vle32ff.v v4, (s7)
beqz s9, 5f
addi s11, s11, 1
vadd.vi v6, v4, 1
5:
beqz s10, 6f
addi s11, s11, 3
vle32ff.v v8, (a3)
6:
csrr s2, vl
vadd.vv v12, v4, v8
addi s0, s0, -1
bnez s0, 4b
li t0, 0x20000
csrc mstatus, t0
fence
.globl pass
pass: j pass
.align 2
handler:
csrr s4, mcause
csrr s5, mtval
csrr t6, mstatus
csrr t6, mepc
addi t6, t6, 4
csrw mepc, t6
mret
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
.rept 4096
.dword 0x0123456789abcdef * (. - buf + 9)
.endr
