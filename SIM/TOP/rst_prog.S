# rst_prog.S : the core's side of tb_CPU_RST (SIM/TOP): from every reset on, marks in the uncached
# device's words, and in lines that share their sets (4 of each of 24 pages: 24 for the D$'s 8 ways,
# and the L2's, 16 KB in this bench), so that they go to memory and come back; all read back.
# A wrong word: its address into the device's word 1, and stop. Word 0 counts the rounds; what the
# boot before left there is not looked at
    .section .text.init
    .globl _start
_start:
    li      s0, 0x12000000          # the device
    li      s1, 0x80004000
    li      s2, 0x8001c000
    li      s5, 4096 - 256
    csrr    s3, mcycle
    li      s4, 0                   # rounds
1:  addi    s3, s3, 0x5a5
    addi    s4, s4, 1
    mv      t0, s1
2:  xor     t1, t0, s3
    sd      t1, 0(t0)
    sd      t0, 8(t0)
    sd      s3, 56(t0)
    andi    t2, t0, 0xff            # a device's word now and then, written and read back
    bnez    t2, 3f
    sd      t1, 16(s0)
    ld      t3, 16(s0)
    addi    a0, s0, 16
    bne     t3, t1, 9f
    sw      s3, 28(s0)
    lwu     t3, 28(s0)
    slli    t4, s3, 32
    srli    t4, t4, 32
    addi    a0, s0, 28
    bne     t3, t4, 9f
3:  addi    t0, t0, 64
    andi    t2, t0, 0xff
    bnez    t2, 2b
    add     t0, t0, s5
    bne     t0, s2, 2b
    mv      t0, s1
4:  xor     t1, t0, s3
    ld      t2, 0(t0)
    mv      a0, t0
    bne     t2, t1, 9f
    ld      t2, 8(t0)
    bne     t2, t0, 9f
    ld      t2, 56(t0)
    bne     t2, s3, 9f
    addi    t0, t0, 64
    andi    t2, t0, 0xff
    bnez    t2, 4b
    add     t0, t0, s5
    bne     t0, s2, 4b
    sd      s4, 0(s0)
    j       1b
9:  sd      a0, 8(s0)
    j       9b
