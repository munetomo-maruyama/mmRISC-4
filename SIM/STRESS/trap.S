# trap.S : tb_STRESS's machine trap handler and timer (both programs): the timer's
# interrupt is counted in the peripheral RAM's word 4 and the next set TICKS ticks on
# (run_stress.sh's TICKS, default 200; CLINT_TICK_DIV 100: 20,000 cycles); an exception
# stops the program with mcause and mepc in the report words 2 and 1.
# The interrupt is taken as Linux takes one (LitexSystem/docs/BRINGUP.md 49, where the
# board's stuck loads were in add_interrupt_randomness): every register and mepc saved
# into a frame (pt_regs: epc at 0, x1..x31 at 8..248), the next of 64 frames a page apart
# at the page offset 0xc10 (region K, 0x8068_0000: a kernel stack each); the frame's
# address published in a slot (irq_regs, 0x8019_0408); then the pointer loaded back and
# a load through it (ld a4,0(a5); beqz a4; ld ra,0(a4)), checked against mepc; and
# everything restored from the frame (ret_from_exception).
#ifndef TICKS
#define TICKS 200
#endif
    .text
    .globl timer_next
timer_next:                         # (t0, t1)
    li      t0, 0x0200bff8
    ld      t1, 0(t0)
    addi    t1, t1, TICKS
    li      t0, 0x02004000
    sd      t1, 0(t0)
    ret

    .globl trap_m
    .align  4
trap_m:
    csrw    mscratch, t0
    addi    sp, sp, -16
    sd      t1, 0(sp)
    csrr    t0, mcause
    bgez    t0, 9f                  # an exception: stop
    li      t0, 0x80190400          # [0] the frames' count, [8] irq_regs
    ld      t1, 0(t0)
    addi    t1, t1, 1
    sd      t1, 0(t0)
    andi    t1, t1, 63
    slli    t1, t1, 12
    li      t0, 0x80680c10
    add     t0, t0, t1              # t0: this interrupt's frame
    csrr    t1, mepc
    sd      t1, 0(t0)
    sd      x1, 8(t0)
    addi    t1, sp, 16
    sd      t1, 16(t0)
    sd      x3, 24(t0)
    sd      x4, 32(t0)
    csrr    t1, mscratch
    sd      t1, 40(t0)
    ld      t1, 0(sp)
    sd      t1, 48(t0)
    sd      x7, 56(t0)
    sd      x8, 64(t0)
    sd      x9, 72(t0)
    sd      x10, 80(t0)
    sd      x11, 88(t0)
    sd      x12, 96(t0)
    sd      x13, 104(t0)
    sd      x14, 112(t0)
    sd      x15, 120(t0)
    sd      x16, 128(t0)
    sd      x17, 136(t0)
    sd      x18, 144(t0)
    sd      x19, 152(t0)
    sd      x20, 160(t0)
    sd      x21, 168(t0)
    sd      x22, 176(t0)
    sd      x23, 184(t0)
    sd      x24, 192(t0)
    sd      x25, 200(t0)
    sd      x26, 208(t0)
    sd      x27, 216(t0)
    sd      x28, 224(t0)
    sd      x29, 232(t0)
    sd      x30, 240(t0)
    sd      x31, 248(t0)
    li      t1, 0x80190408
    sd      t0, 0(t1)               # irq_regs = the frame
    # add_interrupt_randomness: the frame's address loaded, then its epc through it
    li      a5, 0x80190408
    ld      a4, 0(a5)
    beqz    a4, 1f
    ld      ra, 0(a4)
    csrr    a5, mepc
    bne     ra, a5, 7f
1:  li      t0, 0x12000020
    ld      t1, 0(t0)
    addi    t1, t1, 1
    sd      t1, 0(t0)
    call    timer_next
    li      t0, 0x80190408
    ld      t0, 0(t0)               # the frame again, from irq_regs
    ld      x1, 8(t0)
    ld      x3, 24(t0)
    ld      x4, 32(t0)
    ld      x7, 56(t0)
    ld      x8, 64(t0)
    ld      x9, 72(t0)
    ld      x10, 80(t0)
    ld      x11, 88(t0)
    ld      x12, 96(t0)
    ld      x13, 104(t0)
    ld      x14, 112(t0)
    ld      x15, 120(t0)
    ld      x16, 128(t0)
    ld      x17, 136(t0)
    ld      x18, 144(t0)
    ld      x19, 152(t0)
    ld      x20, 160(t0)
    ld      x21, 168(t0)
    ld      x22, 176(t0)
    ld      x23, 184(t0)
    ld      x24, 192(t0)
    ld      x25, 200(t0)
    ld      x26, 208(t0)
    ld      x27, 216(t0)
    ld      x28, 224(t0)
    ld      x29, 232(t0)
    ld      x30, 240(t0)
    ld      x31, 248(t0)
    ld      x2, 16(t0)
    ld      x6, 48(t0)
    ld      x5, 40(t0)
    mret
7:  li      t0, 0x12000000          # the epc through the frame was wrong: words 1 and 2
    sd      ra, 16(t0)
    sd      a4, 8(t0)
2:  j       2b
9:  li      t0, 0x12000000
    csrr    t1, mcause
    sd      t1, 16(t0)
    csrr    t1, mepc
    li      ra, 1
    slli    ra, ra, 63
    or      t1, t1, ra
    sd      t1, 8(t0)
3:  j       3b
