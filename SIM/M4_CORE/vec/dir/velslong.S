# the loads and stores by elements (P2 V4): under a vtype that is none; an address that differs from the page kept only in
# the bits above the canonical ones; long ones whose every element is in another piece of memory not in the caches (M4_VLSU's
# and M4_VELS's queues fill)
.section .text.init
.globl _start
_start:
la t0, handler
csrw mtvec, t0
li t0, 0x2200
csrs mstatus, t0
la a0, buf
li a1, 64
li a2, 48
li s1, 1 << 40
# vill
li t0, 0xff
vsetvl x0, t0, t0
vlse8.v v1, (a0), a1
vsse8.v v1, (a0), a1
vluxei8.v v1, (a0), v2
vlseg2e8.v v2, (a0)
vle8ff.v v1, (a0)
# narrow indices inside what is loaded: only at its end
vsetivli x0, 0, e32, m4, ta, ma
.word 0x06450207                # vluxei8.v v4, (a0), v4
.word 0x06550207                # vluxei8.v v4, (a0), v5
.word 0x06650207                # vluxei8.v v4, (a0), v6
.word 0x06750207                # vluxei8.v v4, (a0), v7
vsetivli x0, 0, e16, m8, ta, ma
.word 0x06850407                # vluxei8.v v8, (a0), v8
.word 0x06c50407                # vluxei8.v v8, (a0), v12
.word 0x06a50407                # vluxei8.v v8, (a0), v10
# 1 << 39 and more on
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
vsetivli x0, 4, e32, m1, ta, ma
li a3, 0x40000000
li a4, 1 << 39
li t0, 0x1800
csrc mstatus, t0
li t0, 0x20000
csrs mstatus, t0
vlse32.v v1, (a3), a4
csrr s2, vstart
csrwi vstart, 0
slli a4, a4, 1
vsse32.v v1, (a3), a4
csrr s2, vstart
csrwi vstart, 0
li t0, 0x20000
csrc mstatus, t0
li t0, 0x1800
csrs mstatus, t0
# long ones
.macro LONG op:vararg
\op
add a0, a0, s3
.endm
li s0, 3
1:
la a0, buf
li s3, 256 * 64
vsetvli t0, x0, e8, m8, ta, ma
LONG vlse8.v v8, (a0), a1
LONG vsse8.v v8, (a0), a1
li s3, 256 * 48
LONG vlse8.v v16, (a0), a2
LONG vsse8.v v16, (a0), a2
vadd.vv v8, v8, v16
li s3, 128 * 64
vsetvli t0, x0, e16, m8, ta, ma
LONG vsse16.v v8, (a0), a1
LONG vlse16.v v24, (a0), a1
li s3, 64 * 64
vsetvli t0, x0, e64, m4, ta, ma
LONG vlsseg2e64.v v16, (a0), a1
LONG vssseg2e64.v v16, (a0), a1
LONG vsseg2e64.v v8, (a0)
LONG vlseg2e64.v v8, (a0)
addi s0, s0, -1
bnez s0, 1b
# what was written
la a0, buf
li t1, 88 * 256 / 64
2: vl8re8.v v0, (a0)
vxor.vv v8, v8, v0
addi a0, a0, 256
addi t1, t1, -1
bnez t1, 2b
fence
.globl pass
pass: j pass
.align 2
handler:
csrr s4, mcause
csrr s5, mtval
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
.rept 12288
.dword 0x0123456789abcdef * (. - buf + 9)
.endr
