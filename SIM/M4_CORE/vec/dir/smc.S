# code written by vector stores, then fence.i (P2 V2): what the D$ and the I$ held of it must go
.section .text.init
.globl _start
_start:
li t0, 0x2200
csrs mstatus, t0
la a0, f1
la a1, f2
la a2, code
li s0, 40
li s2, 0
1:
vsetivli x0, 16, e32, m2, ta, ma
vle32.v v4, (a0)
vse32.v v4, (a2)
fence.i
jalr a2
add s2, s2, a3
lw t1, 0(a2)                    # (into the D$)
sw t1, 0(a2)
vle32.v v6, (a1)
vse32.v v6, (a2)
fence.i
jalr a2
add s2, s2, a3
lw t1, 4(a2)
xor s2, s2, t1
addi s0, s0, -1
bnez s0, 1b
fence
.globl pass
pass: j pass
.align 6
f1: .rept 8
addi a3, a3, 1
xori a3, a3, 5
.endr
.align 6
f2: .rept 8
addi a3, a3, 7
slli a3, a3, 1
.endr
.align 6
code: .rept 16
.word 0x00000013
.endr
ret
.section .tohost,"aw"
.globl tohost
tohost: .dword 0
.globl fromhost
fromhost: .dword 0
