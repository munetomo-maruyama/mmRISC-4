# a masked load or store that is not aligned: its elements are looked at one after the other (P2 V2, M4_VAG)
#   - those before vstart are not looked at
#   - while a branch behind it, mispredicted, comes back at any time of the look: no element is left out or taken for another
.section .text.init
.globl _start
_start:
la t0, handler
csrw mtvec, t0
li t0, 0x2200
csrs mstatus, t0
la a0, buf + 1
vsetivli x0, 16, e16, m1, ta, ma
vmv.v.i v2, 3
vsetivli x0, 1, e64, m1, ta, ma
li t0, 0x0007
vmv.s.x v0, t0
vsetivli x0, 16, e16, m1, ta, ma
csrwi vstart, 3                 # no active one from 3 on: no exception
vse16.v v2, (a0), v0.t
csrwi vstart, 3
vle16.v v4, (a0), v0.t
csrwi vstart, 2                 # 2 is active
vse16.v v2, (a0), v0.t
csrw vstart, x0
li s0, 0                        # the length of the chain before the branch
li s3, 0x1234567
2:
li s4, 6
1:
# the mask: one element, another one each time
slli t0, s3, 13
xor s3, s3, t0
srli t0, s3, 7
xor s3, s3, t0
slli t0, s3, 17
xor s3, s3, t0
andi t1, s3, 15
li t0, 1
sll t0, t0, t1
vsetivli x0, 1, e64, m1, ta, ma
vmv.s.x v0, t0
vsetivli x0, 16, e16, m1, ta, ma
srli t2, s3, 9
la t3, chain
sub t3, t3, s0
fence
vse16.v v2, (a0), v0.t
jr t3
.option push
.option norvc
.rept 40
xori t2, t2, 1
.endr
.option pop
chain:
andi t2, t2, 1
beqz t2, 3f                     # (either way: mispredicted half the time)
addi s5, s5, 1
vadd.vi v6, v6, 1
3:
addi s4, s4, -1
bnez s4, 1b
addi s0, s0, 4
li t0, 164
bne s0, t0, 2b
fence
.globl pass
pass: j pass
.align 2
handler:
csrr s1, mcause
bltz s1, 1f
csrr s2, mtval
csrr t6, mepc
addi t6, t6, 4
csrw mepc, t6
1: mret
.align 6
buf: .zero 64
.section .tohost,"aw"
.align 6
.globl tohost
tohost: .dword 0
.align 6
.globl fromhost
fromhost: .dword 0
