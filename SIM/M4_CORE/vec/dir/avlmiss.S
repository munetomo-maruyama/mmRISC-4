# avlmiss.S : a vsetvli whose AVL, and a vadd.vx whose operand, come from a load that misses, 0 to 3 ALU uops
# between: not what was there when the load was taken back (mutate_vec.py 51, 52)
.macro PAT n
ld x10, 0(x8)
.rept \n
addi x10, x10, 1
.endr
vsetvli x11, x10, e8, m1, ta, ma
vadd.vx v1, v1, x10
add x12, x12, x11
ld x13, 64(x8)
.rept \n
addi x13, x13, 3
.endr
vsetvli x0, x13, e8, m1, tu, ma
vadd.vi v2, v2, 1
vmv.x.s x14, v2
add x12, x12, x14
csrr x15, vl
addi x8, x8, 128
.endm
.section .text.init
.globl _start
_start:
li x28, 0x600
csrs mstatus, x28
vsetvli x7, x0, e8, m8, ta, ma
.irp v, 0, 8, 16, 24
vmv.v.x v\v, x7
.endr
la x8, buf
li x27, 32
loop:
PAT 0
PAT 1
PAT 2
PAT 3
addi x27, x27, -1
bnez x27, loop
fence
csrr x5, vl
fence
.globl pass
pass: j pass
.section .tohost,"aw"
.align 6
.globl tohost
tohost: .dword 0
.align 6
.globl fromhost
fromhost: .dword 0
.data
.align 6
buf:
.set i, 1
.rept 260
.dword (i * 7) % 29
.fill 7, 8, 5
.set i, i + 1
.endr
