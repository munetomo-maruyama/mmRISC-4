# the order of scalar and vector accesses to one place (P2 V2)
#   1  a scalar store, a vector store over it, a scalar load: not the scalar store's data (also with those late), nor the
#      D$'s, nor memory's
#   2  whole lines stored twice, one right behind the other, not in the L2 yet: a line must not be there twice
#   3  12 lines of one set of a 16 KB L2 with 8 ways, stored whole, in any order: now and then a line's victim is the
#      one asked for next
.section .text.init
.globl _start
_start:
la t0, handler
csrw mtvec, t0
li t0, 0x2200
csrs mstatus, t0
la a0, buf
li s0, 0
li s1, 0x123456789
li s2, 7
.macro NEXT                     # another value, another place
addi s1, s1, 0x35
slli t0, s1, 7
xor s1, s1, t0
addi s0, s0, 1
andi t1, s0, 255
slli t1, t1, 3
add a1, a0, t1
.endm
li s3, 40
1:
vsetivli x0, 16, e8, m1, ta, ma
.irp n, 0, 1, 2, 3, 4, 6, 8, 11, 15, 20
NEXT
vmv.v.x v2, s1
sd s1, 0(a1)
vse8.v v2, (a1)
.rept \n
addi s4, s4, 1
.endr
ld t2, 0(a1)
add s5, s5, t2
lbu t3, 5(a1)
NEXT
vmul.vx v3, v2, s1              # the store waits
div t4, s1, s2                  # and the scalar one's data
sw t4, 4(a1)
vse8.v v3, (a1)
.rept \n
addi s4, s4, 1
.endr
lw t2, 4(a1)
lhu t3, 6(a1)
add s5, s5, t2
.endr
addi s3, s3, -1
bnez s3, 1b
# 2
li s3, 3
2:
li s0, 0
la a1, big
3:
vsetvli t0, x0, e8, m2, ta, ma
vmv.v.x v2, s0
vadd.vi v4, v2, 5
vse8.v v2, (a1)
vse8.v v4, (a1)
addi a2, a1, 64
vse8.v v4, (a2)
vse8.v v2, (a2)
vsetvli t0, x0, e8, m4, ta, ma
vmv.v.x v8, s0
vse8.v v8, (a1)
vse8.v v8, (a1)
vsetivli x0, 9, e8, m2, ta, ma
vse8.v v4, (a1)
addi a1, a1, 128
addi s0, s0, 3
li t1, 128 * 3
bne s0, t1, 3b
la a1, big
li t1, 2048
4:
ld t2, 0(a1)
addi a1, a1, 8
addi t1, t1, -1
bnez t1, 4b
addi s3, s3, -1
bnez s3, 2b
# 3
vsetvli t0, x0, e8, m2, ta, ma
li s0, 0x1234567
li s3, 200
li s6, 12
5:
.irp r, a2, a3, a4, a5
slli t0, s0, 13
xor s0, s0, t0
srli t0, s0, 7
xor s0, s0, t0
slli t0, s0, 17
xor s0, s0, t0
srli t1, s0, 40
remu t1, t1, s6
slli t1, t1, 11
la a1, big
add \r, a1, t1
.endr
vmv.v.x v2, s0
vadd.vi v4, v2, 1
vadd.vi v6, v2, 2
fence
vse8.v v2, (a2)
vse8.v v4, (a3)
vse8.v v6, (a4)
vse8.v v2, (a5)
fence
.irp r, a2, a3, a4, a5
vle8.v v8, (\r)
vmv.x.s t2, v8
.endr
addi s3, s3, -1
bnez s3, 5b
la a1, big
li t1, 12
li t6, 2048
6:
vle8.v v8, (a1)
fence
vmv.x.s t2, v8
add a1, a1, t6
addi t1, t1, -1
bnez t1, 6b
fence
.globl pass
pass: j pass
.align 2
handler:
csrr s7, mcause
bltz s7, 1f
csrr t6, mepc
addi t6, t6, 4
csrw mepc, t6
1: mret
.section .tohost,"aw"
.align 6
.globl tohost
tohost: .dword 0
.align 6
.globl fromhost
fromhost: .dword 0
.data
.align 6
buf: .zero 4096
big: .zero 24576
