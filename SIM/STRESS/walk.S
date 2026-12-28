# walk.S : PROG=walk's try (walk.c, LitexSystem/docs/BRINGUP.md 52)
#
#   uint64_t walk_try(uint64_t *b, uint64_t d, uint64_t *x, uint64_t z)
#
# z: the sum of the evictions' loads; b's address takes it (as 0): the load goes after them, or is
# tried again after them (a load's dependents are woken before its data, and replayed).
# A chain of d multiplies (0 to 63, into a sled); a store of its result to x and a load of x
# (it finds the store without its data, waits, and is replayed at its commit: a flush of
# everything younger, as soon as the chain ends); a younger load (b) of a page not in the
# DTLB whose last level's entry is (often) out of the D$ and the L2. The load of b and its
# walk go at once; the chain moves the flush across the walk, so that for some d it falls in
# the last level's read (from memory): the walker waits in S_DROP for it, and the load of b,
# fetched again, asks for the walk in that time. The ask is dropped, and the walk's end must
# be an event (tb_STRESS checks it), or the load waits for whatever comes next.
    .option norvc
    .text
    .globl walk_try
    .align 3
walk_try:
    and     t6, a3, zero
    add     a0, a0, t6              # b after the evictions
    li      t4, 3
    li      t5, 5
    li      t2, 63
    sub     t2, t2, a1
    slli    t2, t2, 2
    la      t3, 1f
    add     t3, t3, t2
    jr      t3
1:  .rept   63
    mul     t4, t4, t5
    .endr
    nop
    sd      t4, 0(a2)               # its data at the chain's end
    ld      t0, 0(a2)               # waits for it: replayed at its commit
    ld      a0, 0(a0)               # the younger load: a walk
    fence
    add     a0, a0, t0
    sub     a0, a0, t0
    ret
