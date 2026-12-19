# mb.S : the memory side's small programs (P1 S2.4), one by -DK=<n>; each does its work twice:
# p0 .. p1 from memory (the first time), p1 .. p2 again (the data or the code in the L2)
#   1 sum     64 KB read, 8 loads a line        4 chase  a chain of 1024 lines in a random order
#   2 copy    32 KB to another 32 KB            5 rnd    2048 loads of random lines, independent
#   3 set     8 KB written (in the D$ the 2nd time)   6 code  48 KB of straight code
    .section .text.init
    .globl _start, pass, p0, p1, p2
_start:
    la   s0, buf
    li   s1, 2
#if K == 4
    # next(i) = (i * 5 + 1) mod 1024: every line once
    li   t0, 0
    li   t3, 1024
1:  slli t1, t0, 2
    add  t1, t1, t0
    addi t1, t1, 1
    andi t1, t1, 1023
    slli t1, t1, 6
    add  t1, t1, s0
    slli t2, t0, 6
    add  t2, t2, s0
    sd   t1, 0(t2)
    addi t0, t0, 1
    bne  t0, t3, 1b
    li   t0, 0                       # out of the D$ again: 64 KB elsewhere
    la   t1, buf2
1:  ld   t2, 0(t1)
    addi t1, t1, 64
    addi t0, t0, 1
    bne  t0, t3, 1b
#endif
p0: nop
again:
#if K == 1
    mv   t0, s0
    li   t1, 65536
    add  t1, t1, t0
1:  ld   a0, 0(t0)
    ld   a1, 8(t0)
    ld   a2, 16(t0)
    ld   a3, 24(t0)
    add  a4, a4, a0
    add  a5, a5, a1
    add  a6, a6, a2
    add  a7, a7, a3
    addi t0, t0, 32
    bne  t0, t1, 1b
#elif K == 2
    mv   t0, s0
    la   t2, buf2
    li   t1, 32768
    add  t1, t1, t0
1:  ld   a0, 0(t0)
    ld   a1, 8(t0)
    ld   a2, 16(t0)
    ld   a3, 24(t0)
    sd   a0, 0(t2)
    sd   a1, 8(t2)
    sd   a2, 16(t2)
    sd   a3, 24(t2)
    addi t0, t0, 32
    addi t2, t2, 32
    bne  t0, t1, 1b
#elif K == 3
    mv   t0, s0
    li   t1, 8192
    add  t1, t1, t0
1:  sd   a0, 0(t0)
    sd   a0, 8(t0)
    sd   a0, 16(t0)
    sd   a0, 24(t0)
    addi t0, t0, 32
    bne  t0, t1, 1b
#elif K == 4
    mv   t0, s0
    li   t1, 1024
1:  ld   t0, 0(t0)
    addi t1, t1, -1
    bnez t1, 1b
#elif K == 5
    li   t0, 1
    li   t1, 2048
    li   t2, 25173
    li   t3, 13849
    li   t4, 0x1ffc0
1:  mulw t0, t0, t2
    addw t0, t0, t3
    and  t5, t0, t4
    add  t5, t5, s0
    ld   a0, 0(t5)
    add  a1, a1, a0
    addi t1, t1, -1
    bnez t1, 1b
#elif K == 6
    .option push
    .option norvc
    .rept 12288
    addi a0, a0, 1
    .endr
    .option pop
#endif
    addi s1, s1, -1
    li   t0, 1
    bne  s1, t0, p2
p1: nop
    j    again
p2: nop
pass:
    j    pass
    .section .tohost, "aw", @progbits
    .align 6
    .globl tohost
tohost: .dword 0
    .align 6
    .globl fromhost
fromhost: .dword 0
    .data
    .align 6
buf: .fill 131072, 1, 1
buf2: .fill 65536, 1, 2
