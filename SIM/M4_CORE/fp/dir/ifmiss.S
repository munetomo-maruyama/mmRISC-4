# ifmiss.S : integer to FP (fcvt, fmv) behind a load that misses, 0 to 3 ALU uops between: the operand must be
# the value brought by the miss, not what was there when the load was taken back (mutate_fp.py 50, 51:
# the random programs hit them by chance only). Checked by the lock-step; -exit pass.
    .macro PAT n, op, f1, f2
    ld x10, 0(x8)
    .rept \n
    addi x10, x10, 1
    .endr
    \op \f1, x10
    ld x11, 64(x8)
    xor x12, x12, x11
    .rept \n
    addi x11, x11, 3
    .endr
    \op \f2, x11
    fadd.d f10, \f1, \f2
    fmv.x.d x13, f10
    add x14, x14, x13
    addi x8, x8, 128
    .endm
    .section .text.init, "ax"
    .globl _start, pass
_start:
    li x5, 0x6000
    csrs mstatus, x5
    la x8, area                 # values into it, then out of the D$ by reading 256 KB behind it
    li x6, 1024                 # 64 KB, a line each
    li x7, 0x123456789
1:  sd x7, 0(x8)
    addi x7, x7, 77
    slli x9, x7, 13
    xor x7, x7, x9
    addi x8, x8, 64
    addi x6, x6, -1
    bnez x6, 1b
    li x6, 4096
2:  ld x9, 0(x8)
    addi x8, x8, 64
    addi x6, x6, -1
    bnez x6, 2b
    la x8, area
    li x6, 64                   # 16 lines a round
3:  PAT 0, fcvt.d.l, f0, f1
    PAT 1, fcvt.d.l, f2, f3
    PAT 2, fmv.d.x,  f4, f5
    PAT 3, fcvt.d.l, f6, f7
    PAT 1, fmv.d.x,  f8, f9
    PAT 0, fcvt.s.l, f0, f1
    PAT 2, fcvt.d.w, f2, f3
    PAT 1, fcvt.d.lu, f4, f5
    addi x6, x6, -1
    bnez x6, 3b
    li x5, 1
    la x6, tohost
    sd x5, 0(x6)
pass: j pass
    .section .tohost, "aw"
    .balign 64
    .globl tohost
tohost: .dword 0
    .globl fromhost
fromhost: .dword 0
    .data
    .balign 64
area:
