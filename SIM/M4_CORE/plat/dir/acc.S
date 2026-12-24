#---------------------------------------------------------------------------
# acc.S : access faults of the memory map, without translation (P1 S3.3), in lock-step.
#
# Cacheable memory 0x8000_0000 .. 0xffff_ffff, devices below, nothing from 4 GB on:
#   loads, stores, atomics, cbo.zero, jumps at 4 GB, 6 GB and near 2^38 (the low bits a cacheable
#   address): 5, 7, 1; atomics, cbo.zero and jumps at a device (5, 7, 1), loads and stores there
#   (none); in M mode, in M mode with MPRV and MPP = U, in S and U mode with satp 0 (PMP open),
#   then in M mode with satp set (it means nothing there), and in S mode by Sv39, 1 GB pages, the
#   same addresses, and one whose table is beyond the memory (5, 7). (A table at a device is an access
#   fault too: not here, Spike's bench reads the device.)
#   Beyond 2^40 (the low bits a cacheable address), loads, stores and atomics alone: not canonical by Sv39 (13, 15).
# The handler (M) sums mcause, mtval, mepc and goes on 4 bytes after a load, a store, an atomic; at ra
# after a jump; at s9 after an ECALL.
#---------------------------------------------------------------------------
    .equ DEV, 0x11000100

    .macro ALL
    lb      t1, 0(a0)
    sb      t1, 0(a0)
    ld      t1, 8(a0)
    sd      t1, 8(a0)
    .endm
    .macro ATOMS
    amoadd.w t1, t2, (a0)
    amoswap.d t1, t2, (a0)
    lr.w    t1, (a0)
    lr.d    t1, (a0)
    sc.d    t1, t2, (a0)
    cbo.zero (a0)
    .endm

    .section .text.init
    .globl _start
_start:
    .option push
    .option norvc
    la      t0, trap
    csrw    mtvec, t0
    li      t0, -1
    csrw    pmpaddr0, t0
    li      t0, 0x1f
    csrw    pmpcfg0, t0
    li      t0, 0x80
    csrw    menvcfg, t0
    csrw    senvcfg, t0
    li      s2, 0
    li      s3, 0
    li      s4, 0
    li      s5, 0
    li      s6, 0
    call    body                        # M mode
    li      t0, 1 << 17                 # MPRV, MPP U: the data as U's (set again by the handler)
    mv      s6, t0
    csrs    mstatus, t0
    li      t0, 3 << 11
    csrc    mstatus, t0
    call    body
    li      s6, 0
    li      t0, 1 << 17
    csrc    mstatus, t0
    .irp mode, 1, 0
    li      t0, 3 << 11
    csrc    mstatus, t0
    li      t0, \mode << 11
    csrs    mstatus, t0
    la      t0, lower
    csrw    mepc, t0
    la      s9, 1f
    mret
1:
    .endr
    # ---- by Sv39: slots of 1 GB, identical
    la      t0, root
    la      t1, slots
1:  ld      t2, 0(t1)
    bltz    t2, 2f
    slli    t3, t2, 3
    add     t3, t3, t0
    slli    t2, t2, 28
    ori     t2, t2, 0xcf                # D A X W R V
    sd      t2, 0(t3)
    addi    t1, t1, 8
    j       1b
2:  li      t2, (0x100000000 >> 2) | 1  # a pointer: a table beyond the memory
    sd      t2, 5*8(t0)
    srli    t0, t0, 12
    li      t1, 8 << 60
    or      t0, t0, t1
    csrw    satp, t0
    sfence.vma
    call    body                        # M mode, satp set
    li      t0, 3 << 11
    csrc    mstatus, t0
    li      t0, 1 << 11
    csrs    mstatus, t0
    la      t0, lowtr
    csrw    mepc, t0
    la      s9, 1f
    mret
1:  csrw    satp, zero

    la      t0, sig
    sd      s2, 0(t0)
    sd      s3, 8(t0)
    sd      s4, 16(t0)
    sd      s5, 24(t0)
    li      t0, 1
    la      t1, tohost
    sd      t0, 0(t1)
9:  j       9b

lower:
    call    body
    ecall

lowtr:
    call    body
    li      a0, 5 << 30
    ALL
    ATOMS
    ecall

body:
    mv      s8, ra
    la      s7, addrs
1:  ld      a0, 0(s7)
    beqz    a0, 2f
    ALL
    ATOMS
    jalr    ra, 0(a0)
    add     s2, s2, t1
    addi    s7, s7, 8
    andi    t3, s7, 8                   # (a wrong path: a branch hard to know)
    beqz    t3, 1b
    ld      a0, 0(s7)
    beqz    a0, 2f
    j       1b
2:  la      s7, far
3:  ld      a0, 0(s7)
    beqz    a0, 4f
    ALL
    ATOMS
    addi    s7, s7, 8
    j       3b
4:  li      a0, DEV
    ALL
    ATOMS
    jalr    ra, 0(a0)
    mv      ra, s8
    ret

    .balign 4
trap:
    csrr    t5, mcause
    slli    s3, s3, 1
    add     s3, s3, t5
    csrr    t6, mtval
    add     s4, s4, t6
    csrr    t6, mepc
    add     s5, s5, t6
    li      t4, 1
    beq     t5, t4, 1f
    li      t4, 8
    beq     t5, t4, 2f
    li      t4, 9
    beq     t5, t4, 2f
    addi    t6, t6, 4
    csrw    mepc, t6
    j       3f
1:  csrw    mepc, ra
3:  beqz    s6, 4f                      # MPRV's part: back in M by a jump, MPP U again
    csrr    t6, mepc
    li      t5, 3 << 11
    csrc    mstatus, t5
    jr      t6
4:  mret
2:  jr      s9
    .option pop

    .section .tohost, "aw", @progbits
    .balign 8
    .globl tohost
tohost: .dword 0
    .globl fromhost
fromhost: .dword 0
    .section .data
    .balign 64
addrs:  .dword 0x100000000, 0x180001000, 0x4000000000 - 4096, 0x3f80001000, 0
far:    .dword 0x10080001000, 0x4000000080001000, 0x8000000080001000, 0
slots:  .dword 0, 2, 4, 6, 254, 255, -1
sig:    .zero 32
    .balign 4096
root:   .zero 4096
