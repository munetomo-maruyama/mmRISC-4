#---------------------------------------------------------------------------
# pmpx.S : PMP on the fetch at a page's edge, and on machine mode (P1 S3.3; after
# mmRISC-3's, whose grain was 4 bytes: here 4 KB), in lock-step.
#
# Entry 0 is a page (NAPOT) without X, entry 1 everything. A 32-bit instruction
# (addi a0, a0, 1) and an ECALL, in U mode, then in S mode:
#   A  over two pages, the second denied: an access fault, tval its pc + 2
#   B  the same, the first denied: tval its pc
#   C  the first page's last whole instruction, the second denied: it runs, the next faults
#   D  another page denied: it runs, then ECALL
# Then pmpaddr0 alone written between two loads of a page: the TLB must not keep the answer.
# Then entry 0 locked, without W (so M mode is checked too, for good): M's store there faults
# (7), its load does not; a write of the entry changes nothing; with MPRV and MPP = U the
# same; then a page that M may run and U
# not, U right after M; then entry 2 TOR locked: pmpaddr1, its lower bound, is locked with it.
# The M-mode handler sums mcause, mtval and mepc and goes on at s9.
#---------------------------------------------------------------------------
    .equ NAPOT, 3 << 3
    .equ RWX, 7

    .macro CASE mode, target, deny
    csrw    pmpcfg0, zero
    la      t0, \deny                   # a page: ones below the size's bit
    srli    t0, t0, 2
    ori     t0, t0, 0x1ff
    csrw    pmpaddr0, t0
    li      t0, -1
    csrw    pmpaddr1, t0
    li      t0, NAPOT | 3 | ((NAPOT | RWX) << 8)
    csrw    pmpcfg0, t0
    li      t0, 3 << 11
    csrc    mstatus, t0
    li      t0, \mode << 11
    csrs    mstatus, t0
    la      t0, \target
    csrw    mepc, t0
    la      s9, 1f                      # where the handler goes on
    li      a0, 0
    mret
1:  slli    s2, s2, 3
    add     s2, s2, a0
    .endm

    .section .text.init
    .globl _start
_start:
    .option push
    .option norvc
    la      t0, trap
    csrw    mtvec, t0
    li      s2, 0
    li      s3, 0
    li      s4, 0
    li      s5, 0
    .irp mode, 0, 1
    CASE    \mode, pgA + 4094, pgA + 4096
    CASE    \mode, pgA + 4094, pgA
    CASE    \mode, pgA + 4090, pgA + 4096
    CASE    \mode, pgA + 4094, pgA + 8192
    .endr

    # ---- pmpaddr0 alone written, no pmpcfg and no sfence.vma after it: entry 0 (no rights) goes from
    # a page to pgD, whose page M's load has just used with MPRV and MPP = U, and away again
    csrw    pmpcfg0, zero
    li      t0, -1
    csrw    pmpaddr1, t0
    la      t2, pgA
    srli    t2, t2, 2
    ori     t2, t2, 0x1ff
    csrw    pmpaddr0, t2
    li      t0, NAPOT | ((NAPOT | RWX) << 8)
    csrw    pmpcfg0, t0
    la      s0, pgD
    srli    t3, s0, 2
    ori     t3, t3, 0x1ff
    li      t0, 3 << 11
    csrc    mstatus, t0
    li      t0, 1 << 17
    csrs    mstatus, t0
    la      s9, 1f
    ld      t1, 0(s0)
    csrw    pmpaddr0, t3
    ld      t1, 0(s0)                   # denied
    addi    s2, s2, 1
1:  li      t0, 3 << 11                 # (the trap left MPP M)
    csrc    mstatus, t0
    la      s9, 1f
    csrw    pmpaddr0, t2
    ld      t1, 0(s0)                   # allowed again
    addi    s2, s2, 1
1:  li      t0, 1 << 17
    csrc    mstatus, t0

    # ---- machine mode: entry 0 locked on a page of data, R alone
    csrw    pmpcfg0, zero
    la      s0, pgD
    ld      t1, 0(s0)                   # (in the TLB, before)
    srli    t0, s0, 2
    ori     t0, t0, 0x1ff
    csrw    pmpaddr0, t0
    li      t0, 0x80 | NAPOT | 1 | ((NAPOT | RWX) << 8)
    csrw    pmpcfg0, t0
    .macro TRY op:vararg
    la      s9, 1f
    \op
1:  addi    s2, s2, 1
    .endm
    TRY     ld t1, 8(s0)
    TRY     sd t1, 8(s0)
    TRY     sd t1, -8(s0)
    li      t2, 4088
    add     t2, t2, s0
    TRY     sd t1, 0(t2)
    TRY     sd t1, 8(t2)
    li      t2, 4094
    add     t2, t2, s0
    TRY     sd t1, 0(t2)                # over its end
    TRY     amoadd.d t1, t1, (s0)
    TRY     lr.d t1, (s0)
    TRY     jr s0
    csrw    pmpaddr0, zero              # (locked: nothing)
    csrr    a0, pmpaddr0
    add     s2, s2, a0
    csrci   pmpcfg0, 0x1f
    csrr    a0, pmpcfg0
    add     s2, s2, a0
    TRY     sd t1, 16(s0)
    li      t0, 3 << 11                 # MPRV, MPP U
    csrc    mstatus, t0
    li      t0, 1 << 17
    csrs    mstatus, t0
    TRY     ld t1, 8(s0)
    li      t0, 1 << 17
    csrs    mstatus, t0                 # (a trap leaves MPP M)
    li      t0, 3 << 11
    csrc    mstatus, t0
    TRY     sd t1, 8(s0)
    li      t0, 1 << 17
    csrc    mstatus, t0

    # ---- M mode runs a page (entry 1, not locked, without X, does not bind it), with MPRV and MPP = U;
    # U goes there next: denied (the ITLB must not keep M's page: the data side does not change then)
    li      t0, 0x1f00
    csrc    pmpcfg0, t0
    la      s1, pgB
    srli    t0, s1, 2
    ori     t0, t0, 0x1ff
    csrw    pmpaddr1, t0
    li      t0, -1
    csrw    pmpaddr2, t0
    li      t0, ((NAPOT | 3) << 8) | ((NAPOT | RWX) << 16)
    csrw    pmpcfg0, t0
    li      t0, 3 << 11
    csrc    mstatus, t0
    li      t0, 1 << 17
    csrs    mstatus, t0
    ld      t1, 0(s1)                   # (as U's)
    jalr    s1
    csrw    mepc, s1
    la      ra, 1f
    la      s9, 1f
    mret
1:  addi    s2, s2, 1

    # ---- TOR locked: the bound below it too
    la      t0, pgD + 4096
    srli    t0, t0, 2
    csrw    pmpcfg0, zero               # (entry 1 off; 0 stays)
    csrw    pmpaddr1, t0
    la      t0, pgD + 8192
    srli    t0, t0, 2
    csrw    pmpaddr2, t0
    li      t0, (0x80 | (1 << 3) | 2 | 1) << 16
    csrw    pmpcfg0, t0
    csrw    pmpaddr1, zero
    csrr    a0, pmpaddr1
    add     s2, s2, a0
    csrw    pmpaddr2, zero
    csrr    a0, pmpaddr2
    add     s2, s2, a0
    li      t1, 4096
    add     t1, t1, s0
    TRY     sd t2, 0(t1)
    TRY     ld t2, 0(t1)
    TRY     jr t1
    li      t2, 4096
    add     t1, t1, t2
    TRY     ld t2, 0(t1)                # after it: no entry, M mode may

    la      t0, sig
    sd      s2, 0(t0)
    sd      s3, 8(t0)
    sd      s4, 16(t0)
    sd      s5, 24(t0)
    li      t0, 1
    la      t1, tohost
    sd      t0, 0(t1)
9:  j       9b

    .balign 4
trap:
    csrr    t5, mcause
    add     s3, s3, t5
    csrr    t6, mtval
    add     s4, s4, t6
    csrr    t6, mepc
    add     s5, s5, t6
    jr      s9                          # (in M mode: the next case)

    .balign 4096
pgA:
    .skip   4090, 0
    .2byte  0x0513                      # addi a0, a0, 1: whole in the page
    .2byte  0x0015
    .2byte  0x0513                      # ... over the edge
    .2byte  0x0015
    ecall
    .balign 4096
    .zero   4096
pgB:
    ret
    .balign 4096
    .option pop

    .section .tohost, "aw", @progbits
    .balign 8
    .globl tohost
tohost: .dword 0
    .globl fromhost
fromhost: .dword 0
    .section .data
    .balign 4096
    .zero   4096
pgD:    .zero 12288
sig:    .zero 32
