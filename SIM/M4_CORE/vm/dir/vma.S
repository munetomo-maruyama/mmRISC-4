#---------------------------------------------------------------------------
# vma.S : Sv39 for stores and atomics (P1 S3.2), in lock-step: what vm.S does not have
#   the order of the exceptions (misaligned first, then an access fault or a page fault), an LR's
#   (4 / 5 / 13) and an SC's, AMO's, cbo.zero's (6 / 7 / 15); an SC without a reservation faults as well;
#   addresses that are not canonical, the upper half (a page at the top); MXR for an LR;
#   a store and a load of the same word right after it, by two addresses of the page (forwarding
#   by the physical page), with the DTLB emptied before; stores to many pages at once (more
#   than the DTLB has), read again; two addresses that differ in bit 38 alone, or in the lowest bits
#   of the L2 TLB's tag; a pointer at level 0
#   to a table with a page there; a load of a page while an older store to another page, at the same
#   offset, waits for its page in an entry of the store queue that held the first page (not
#   forwarded); stores, some of them looked up again, that wait for the D$ while an atomic waits
#   for its page; a store that faults, dropped by a branch 0 to 31 cycles later, before another that faults
# Pages at VA k * 4 KB: 0 pg0 RWAD, 1 pg1 R A, 2 pg0 X A, 3 not valid, 4 beyond 40 bits RWAD,
#   5 pg1 RW A (D 0), 6 pg0 RWAD again, 7 a pointer to a table (l0n: its entry 7 pg1 RWAD);
#   0xffff_ffc0_0000_6000 pg1 RWAD; 0x0020_0000 a table outside memory;
#   0xffff_ffff_ffff_f000 pg1 RWAD; 0x4000_0000 + k * 4 KB: 64 pages of a table of their own
# The M handler sums mcause and mtval and steps over the access.
#---------------------------------------------------------------------------
    .equ RWAD, 0xc7
    .macro PTE tab, idx, pa, fl
    la      t0, \tab
    la      t1, \pa
    srli    t1, t1, 12
    slli    t1, t1, 10
    ori     t1, t1, \fl
    li      t2, 8 * \idx
    add     t0, t0, t2
    sd      t1, 0(t0)
    .endm
    .macro ALL                          # every access that may fault, at a1
    ld      a6, 0(a1)
    sd      a6, 0(a1)
    lr.d    a6, (a1)
    sc.d    a6, a5, (a1)
    amoadd.d a6, a5, (a1)
    amoswap.w a6, a5, (a1)
    sb      a5, 7(a1)
    lbu     a6, 7(a1)
    cbo.zero (a1)
    ld      a6, 0(a1)
    addi    a2, a1, 4                   # misaligned
    ld      a6, 0(a2)
    sd      a5, 0(a2)
    lr.d    a6, (a2)
    sc.d    a6, a5, (a2)
    amoadd.d a6, a5, (a2)
    cbo.zero (a2)
    .endm

    .section .text.init
    .globl _start
_start:
    .option norvc
    la      t0, trap
    csrw    mtvec, t0
    li      t0, -1
    srli    t0, t0, 10
    csrw    pmpaddr0, t0
    li      t0, 0x1f
    csrw    pmpcfg0, t0
    li      t0, 0x80                    # cbo.zero
    csrw    menvcfg, t0
    csrw    senvcfg, t0
    li      s3, 0
    li      s4, 0
    li      s5, 0
    PTE     root, 0, l1, 1
    PTE     root, 1, l1c, 1
    PTE     root, 511, l1h, 1
    PTE     root, 256, l1n, 1
    PTE     l1n, 0, l0n, 1
    PTE     l0n, 6, pg1, RWAD
    PTE     l0n, 7, pg1, RWAD
    PTE     l0, 7, l0n, 1
    li      t1, (0x80000000 >> 12) << 10 | 0xcf
    la      t0, root
    sd      t1, 16(t0)
    PTE     l1, 0, l0, 1
    li      t1, (0x40000000 >> 12) << 10 | 1
    la      t0, l1
    sd      t1, 8(t0)
    PTE     l1h, 511, l0h, 1
    PTE     l0h, 511, pg1, RWAD
    PTE     l0, 0, pg0, RWAD
    PTE     l0, 1, pg1, 0x43
    PTE     l0, 2, pg0, 0x49
    li      t1, 1 << 38 | RWAD
    la      t0, l0
    sd      t1, 32(t0)
    PTE     l0, 5, pg1, 0x47
    PTE     l0, 6, pg0, RWAD
    PTE     l1c, 0, l0c, 1
    la      t0, l0c                     # 64 pages from many on
    la      t1, many
    srli    t1, t1, 2
    ori     t1, t1, RWAD
    li      t2, 64
1:  sd      t1, 0(t0)
    addi    t0, t0, 8
    addi    t1, t1, 1024
    addi    t2, t2, -1
    bnez    t2, 1b
    PTE     l0c, 64, pg0, RWAD
    PTE     l0c, 128, pg1, RWAD
    PTE     l0c, 256, l0h, RWAD
    la      t0, root
    srli    t0, t0, 12
    li      t1, 8
    slli    t1, t1, 60
    or      t0, t0, t1
    csrw    satp, t0
    sfence.vma
    li      t0, 3 << 11
    csrc    mstatus, t0
    li      t0, 1 << 11
    csrs    mstatus, t0
    la      t0, s_code
    csrw    mepc, t0
    mret

s_code:
    li      a5, 0x1234567
    li      a1, 0x0000
    ALL
    li      a1, 0x1000
    ALL
    li      a1, 0x2000
    ALL
    li      t0, 1 << 19                 # MXR
    csrs    sstatus, t0
    ALL
    csrc    sstatus, t0
    li      a1, 0x3000
    ALL
    li      a1, 0x4000
    ALL
    li      a1, 0x5000
    ALL
    li      a1, 0x00200000              # a table outside memory
    ALL
    li      a1, 0xfffffffffffff000      # the top
    ALL
    li      a1, 0xffffffbfffffe000      # not canonical: bit 38 alone 0
    ALL
    li      a1, 0x7000                  # a pointer at level 0
    ld      a6, 0(a1)
    sd      a6, 0(a1)
    li      a1, 0x0000004000000000      # bit 38 alone 1
    ALL
    li      a1, 0x8000000000000000      # bit 63
    ALL
    li      a1, 0x0100000000006000
    ALL
    # a store, then a load of the word by the page's other address
    li      a1, 0x0000
    li      a2, 0x6000
    li      t3, 50
2:  sfence.vma
    sd      t3, 0x40(a1)
    ld      a6, 0x40(a2)
    sw      a6, 0x44(a2)
    ld      a7, 0x40(a1)
    ld      a6, 0x40(a2)
    addi    t3, t3, -1
    bnez    t3, 2b
    # 64 pages written, 3 times, and read again
    li      t3, 3
3:  li      a1, 0x40000000
    li      t4, 64
4:  sd      t4, 0x80(a1)
    sd      t3, 0x88(a1)
    li      t5, 4096
    add     a1, a1, t5
    addi    t4, t4, -1
    bnez    t4, 4b
    li      a1, 0x40000000
    li      t4, 64
5:  ld      a6, 0x80(a1)
    ld      a7, 0x88(a1)
    add     a1, a1, t5
    addi    t4, t4, -1
    bnez    t4, 5b
    addi    t3, t3, -1
    bnez    t3, 3b
    # two addresses that differ in bit 38 alone
    li      a1, 0x6000
    li      a2, 0xffffffc000006000
    li      t3, 0x111
    li      t4, 0x222
    sfence.vma
    sd      t3, 0x50(a1)
    sd      t4, 0x50(a2)
    ld      a6, 0x50(a1)
    ld      a7, 0x50(a2)
    sfence.vma
    ld      a7, 0x50(a2)
    ld      a6, 0x50(a1)
    # two addresses that differ in bit 19 or 20 alone: one set of the L2 TLB (128 sets), the tag's lowest
    # bits (and bit 18: another set)
    li      a1, 0x40000ff8              # (64 pages: 0; 64 pg0, 128 pg1, 256 l0h, whose last entry is not 0)
    .irp    k, 64, 128, 256
    li      a2, 0x40000ff8 + \k * 4096
    li      t3, 0x333
    sfence.vma
    sd      t3, 0(a1)
    fence
    ld      a7, 0(a2)
    ld      a6, 0(a1)
    sfence.vma
    ld      a6, 0(a2)
    fence
    ld      a7, 0(a1)
    .endr
    # an entry of the store queue that held the load's page
    li      a1, 0x40000000              # (the same offset in the page as a3's)
    li      a3, 0x40020000
    li      t6, 20
6:  li      t3, 16
    fence
7:  sd      t3, 0x60(a1)
    addi    t3, t3, -1
    bnez    t3, 7b
    sfence.vma
    ld      a6, 0x60(a1)
    ld      a7, 0x68(a1)
    div     t4, a6, t6
    sd      t6, 0x60(a3)                # its page not in the DTLB
    ld      a6, 0x60(a1)
    ld      a7, 0x60(a3)
    addi    t6, t6, -1
    bnez    t6, 6b
    # ... the store after the load's page is there, the load 0 to 15 cycles later
    li      t6, 0x700
    .set    k, 0
    .rept 16
    li      t3, 16
    fence
1:  sd      t3, 0x60(a1)
    addi    t3, t3, -1
    bnez    t3, 1b
    sfence.vma
    ld      a6, 0x60(a1)
    and     t4, a6, zero
    add     s8, a3, t4
    add     s9, a1, t4
    sd      t6, 0x60(s8)
    .rept k
    add     s9, s9, zero
    .endr
    ld      a6, 0x60(s9)
    ld      a7, 0x60(a3)
    addi    t6, t6, 1
    .set    k, k + 1
    .endr
    # stores that wait for the D$, an atomic that waits for its page
    li      t6, 8
    li      a1, 0x40000400
    li      t5, 4096
8:  li      a2, 0x40000000              # (their pages in the L2 TLB, not in the DTLB: 64 others since)
    li      t4, 64
9:  ld      a6, 0(a2)
    add     a2, a2, t5
    addi    t4, t4, -1
    bnez    t4, 9b
    mv      a2, a1
    .rept 7
    sd      t6, 0(a2)
    add     a2, a2, t5
    .endr
    amoadd.d a6, t6, (a2)
    sfence.vma
    mv      a2, a1
    .rept 8
    ld      a6, 0(a2)
    add     a2, a2, t5
    .endr
    addi    a1, a1, 64
    addi    t6, t6, -1
    bnez    t6, 8b
    # ... a store looked up again behind stores that wait for the D$, then an atomic that is
    li      t6, 12
    li      a1, 0x40000500              # page 0: in the DTLB; 1 and 2: in the L2 TLB alone
    .set    k, 0
    .rept 12
    li      a2, 0x40000000
    li      t4, 64
1:  ld      a6, 0(a2)
    add     a2, a2, t5
    addi    t4, t4, -1
    bnez    t4, 1b
    li      a2, 0x40000000
    ld      a6, 0(a2)
    add     a2, a1, t5
    add     a3, a2, t5
    li      t4, 0
    fence
    sd      t6, 0(a1)
    sd      t6, 64(a1)
    sd      t6, 128(a1)
    sd      t6, 192(a1)
    sd      t6, 256(a1)
    sd      t6, 320(a1)
    sd      t6, 384(a1)
    sd      t6, 448(a1)
    sd      t6, 512(a1)
    sd      t6, 576(a1)
    sd      t6, 0(a2)
    .rept 3 * k                         # (the atomic's address later and later)
    add     t4, t4, zero
    .endr
    add     a3, a3, t4
    amoadd.d a6, t6, (a3)
    ld      a6, 0(a2)
    ld      a7, 0(a3)
    addi    a1, a1, 128
    addi    t6, t6, -1
    .set    k, k + 1
    .endr
    # a store that faults on a wrong path, then one that faults
    li      a1, 0x1000
    ld      a6, 0(a1)
    .set    k, 0
    .rept 32
    li      t3, 1
    .rept k
    addi    t3, t3, 1
    .endr
    bnez    t3, 1f
    sd      a5, 8(a1)
    sd      a5, 16(a1)
1:  nop
    nop
    nop
    nop
    nop
    sd      a5, 24(a1)
    li      t3, 1                       # (the same, had the branch been predicted taken)
    .rept k
    addi    t3, t3, 1
    .endr
    beqz    t3, 1f
    nop
    nop
    nop
    nop
    nop
    sd      a5, 32(a1)
    j       2f
1:  sd      a5, 40(a1)
    sd      a5, 48(a1)
2:
    .set    k, k + 1
    .endr
    # (and with the store's address ready from 12 cycles before the branch on, behind 0 to 5 nops)
    .set    n, 0
    .rept 6
    .set    k, 0
    .rept 14
    .rept n
    nop
    .endr
    mv      t4, a1
    li      t3, 1
    .rept 12
    addi    t3, t3, 1
    .endr
    .rept k
    addi    t4, t4, 1
    .endr
    addi    t4, t4, -k
    bnez    t3, 1f
    sd      a5, 56(t4)
1:  nop
    nop
    nop
    nop
    nop
    sd      a5, 64(a1)
    .set    k, k + 1
    .endr
    .set    n, n + 1
    .endr
    ecall
    j       .

    .balign 4
trap:
    csrr    s6, mcause
    li      s7, 9
    beq     s6, s7, 1f
    add     s3, s3, s6
    csrr    s7, mtval
    add     s4, s4, s7
    addi    s5, s5, 1
    csrr    s7, mepc
    addi    s7, s7, 4
    csrw    mepc, s7
    mret
1:  csrw    satp, zero
    li      t0, 1
    la      t1, tohost
    sd      t0, 0(t1)
9:  j       9b

    .section .tohost, "aw", @progbits
    .balign 8
    .globl tohost
tohost: .dword 0
    .globl fromhost
fromhost: .dword 0
    .section .data
    .balign 4096
root:   .zero 4096
l1:     .zero 4096
l1h:    .zero 4096
l1c:    .zero 4096
l0:     .zero 4096
l1n:    .zero 4096
l0n:    .zero 4096
l0h:    .zero 4096
l0c:    .zero 4096
pg0:    .zero 4096
pg1:    .zero 4096
many:   .zero 4096 * 64
