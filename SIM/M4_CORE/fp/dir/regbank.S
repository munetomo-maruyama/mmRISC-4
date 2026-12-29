# regbank.S : all of x1 .. x31 written by one port, so that one bank of the register file holds them all
# (M4_RENAME, 2026-12-29: a bank a write port): ALU 0's (multiplies, clmul, FP to integer; 32 registers, 1 left:
# one uop at a time goes on) and the load port's (loads, CSR reads, atomics), and from one to the other, with
# branches (one mispredicted now and then) between. Checked by the lock-step; -exit pass.
    .macro ALLMUL op                    # every register by ALU 0, two of them depending on each other
    .irp r, 1,3,5,7,9,11,13,15,17,19,21,23,25,27,29,31
    \op x\r, x\r, x30
    .endr
    .irp r, 2,4,6,8,10,12,14,16,18,20,22,24,26,28,30
    \op x\r, x\r, x31
    .endr
    .endm
    .macro ODD                          # (the products stay odd)
    .irp r, 1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
    ori x\r, x\r, 1
    .endr
    .endm
    .macro ALLLD
    la x31, area
    .irp r, 1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30
    ld x\r, 8*\r(x31)
    .endr
    ld x31, 8*31(x31)
    .endm
    .macro ALLSD                        # (x31 lost)
    la x31, area
    .irp r, 1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30
    sd x\r, 8*\r(x31)
    .endr
    .endm
    .macro BR n                         # data-dependent branches while the bank is full
    andi x0, x0, 0
    bltz x\n, 1f
    mul x\n, x\n, x\n
1:  bgtu x\n, x5, 2f
    mulh x6, x\n, x7
2:
    .endm
    .option arch, +zbc
    .section .text.init, "ax"
    .globl _start, pass
_start:
    li x5, 0x6000
    csrs mstatus, x5
    li x1, 0x9E3779B97F4A7C15
    la x2, area
    li x3, 32
1:  sd x1, 0(x2)
    slli x4, x1, 7
    xor x1, x1, x4
    srli x4, x1, 9
    xor x1, x1, x4
    addi x2, x2, 8
    addi x3, x3, -1
    bnez x3, 1b
    ALLLD
    .rept 12
    ODD
    ALLMUL mul
    BR 9
    BR 10
    ALLMUL mulhu
    mul x3, x3, x4
    mul x4, x3, x4
    add x5, x3, x4
    lla x6, area
    ld x0, 0(x6)
    BR 11
    ALLMUL clmul
    BR 12
    ALLSD
    ALLLD
    csrr x7, mscratch
    csrrw x8, mscratch, x9
    BR 13
    ALLLD
    ALLMUL mul
    fmv.d.x f1, x12
    fmv.x.d x13, f1
    .irp r, 1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
    fmv.x.d x\r, f1
    .endr
    BR 14
    mul x15, x15, x14
    ALLLD
    .endr
    li x5, 1
    la x6, tohost
    sd x5, 0(x6)
pass: j pass
    .section .data
    .balign 64
area: .zero 256
    .section .tohost, "aw"
    .balign 64
    .globl tohost
tohost: .dword 0
