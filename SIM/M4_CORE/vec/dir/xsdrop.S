# a vmv.x.s on a mispredicted path, its value dropped while the entry of the scheduler that waited for it already
# holds another half that waits (for a vmv.x.s or a value of the FP side): that one must not be woken (mutate_vec.py 17, 18)
# TRY n: long vector instructions, committed, keep the unit busy, so that the vmv.x.s behind them stays in it
# while the branch (n cycles later) turns out mispredicted; the right path has 6 halves that wait for a slow fdiv.
.macro TRY n
srli x10, x6, 12                # a bit nobody can predict
xor x6, x6, x10
slli x10, x6, 25
xor x6, x6, x10
srli x10, x6, 27
xor x6, x6, x10
mul x11, x6, x5
srli x11, x11, 63
fcvt.d.l f3, x6
vsetvli x8, x0, e8, m8, ta, ma
vadd.vv v8, v8, v16
vadd.vv v8, v8, v16
vadd.vv v8, v8, v16
vadd.vx v8, v8, x9
.rept \n
addi x11, x11, 1
.endr
.rept \n
addi x11, x11, -1
.endr
beqz x11, 1f
vmv.x.s x12, v8
xor x7, x7, x12
1:
fdiv.d f4, f3, f2
fdiv.d f4, f4, f2
fmv.x.d x13, f4
fmv.x.d x14, f4
fmv.x.d x15, f4
fmv.x.d x16, f4
fmv.x.d x17, f4
fmv.x.d x18, f4
add x7, x7, x13
xor x7, x7, x14
add x7, x7, x15
xor x7, x7, x16
add x7, x7, x17
xor x7, x7, x18
.endm
.section .text.init
.globl _start
_start:
la x28, handler
csrw mtvec, x28
li x28, 0x2200
csrs mstatus, x28
li x28, 0xA88
csrw mie, x28
csrsi mstatus, 8
li x5, 0x9E3779B97F4A7C15
li x6, 0x123456789ABCDEF1
li x9, 3
fmv.d.x f1, x6
fcvt.d.l f2, x9
fcvt.d.l f1, x6
vsetivli x0, 4, e64, m1, ta, ma
vmv.v.x v1, x5
vmv.v.x v2, x6
vmv.v.x v3, x9
vsetivli x0, 16, e8, m8, ta, ma
vmv.v.x v8, x5
vmv.v.x v16, x6
li x27, 12
loop:
.irp n, 0, 2, 4, 6, 8, 10, 12, 14, 16, 18, 20, 22, 24, 26, 28, 30
TRY \n
.endr
addi x27, x27, -1
beqz x27, 8f
j loop
8:
csrci mstatus, 8
fence
csrr x5, vl
fence
.globl pass
pass: j pass
.align 2
handler:
csrr x31, mcause
bltz x31, 1f
csrr x31, mepc
addi x31, x31, 4
csrw mepc, x31
1: mret
.section .tohost,"aw"
.align 6
.globl tohost
tohost: .dword 0
.align 6
.globl fromhost
fromhost: .dword 0
