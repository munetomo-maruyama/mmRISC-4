# the vector loads and stores: legal or not (P2 V2, M4_VFE), every vtype, width, some registers, masked or not; whole registers.
# vlslegal1.S to 3.S include it, each with a part of the vtypes (FROM, TO); 3 has the whole registers and the queue too
.macro VL op, w, vd, vm, hi=0       # hi: nf, mew, mop, and lumop (vs2's place) in bits 31:26, 24:20
.word \op | (\vd << 7) | (\w << 12) | (10 << 15) | (\vm << 25) | \hi
.endm
.section .text.init
.globl _start
_start:
la t0, handler
csrw mtvec, t0
li t0, 0x2200
csrs mstatus, t0
la a0, buf
li s0, FROM                     # vtype: 0 to 63, 4 to 31 mod 8 is reserved
1:
li t1, 3
vsetvl t0, t1, s0
csrr s3, vtype
.irp w, 0, 5, 6, 7
.irp vm, 0, 1
.irp vd, 0, 1, 2, 4, 6, 8
VL 0x07, \w, \vd, \vm
VL 0x27, \w, \vd, \vm
.endr
.endr
.endr
VL 0x07, 0, 1, 1, 0xb << 20     # vlm.v
VL 0x27, 0, 1, 1, 0xb << 20
VL 0x07, 0, 1, 0, 0xb << 20     # masked: none
VL 0x07, 5, 1, 1, 0xb << 20     # its width is 8
addi s0, s0, 1
li t0, TO
bne s0, t0, 1b
#if TO == 64
# whole registers, under any vtype, also vill
.irp nf, 0, 1, 2, 3, 7
.irp w, 0, 5, 6, 7
.irp vd, 0, 2, 4, 8
VL 0x07, \w, \vd, 1, (8 << 20) | (\nf << 29)
VL 0x27, \w, \vd, 1, (8 << 20) | (\nf << 29)
VL 0x07, \w, \vd, 0, (8 << 20) | (\nf << 29)
.endr
fence
.endr
.endr
# many bytes of loads behind long operations: M4_VLSU's queue of what the L2 gave fills
vsetvli t0, x0, e8, m8, ta, ma
li s0, 4
2:
vle8.v v8, (a0)
vle8.v v16, (a0)
.rept 5
vmacc.vv v24, v8, v16
.endr
vle8.v v8, (a0)
vle8.v v16, (a0)
vle8.v v8, (a0)
vle8.v v16, (a0)
vle8.v v24, (a0)
vse8.v v24, (a0)
addi s0, s0, -1
bnez s0, 2b
fence
#endif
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
buf:
.rept 16
.dword 0x0123456789abcdef, 0x1032547698badcfe, 0xfedcba9876543210, 0x5a5aa5a5c3c33c3c
.endr
.section .tohost,"aw"
.align 6
.globl tohost
tohost: .dword 0
.align 6
.globl fromhost
fromhost: .dword 0
