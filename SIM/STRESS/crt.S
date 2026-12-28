# crt.S : tb_STRESS's start: a stack, the FPU on (mstatus.FS), the machine timer's
# interrupt (trap.S), main
    .section .text.init
    .globl _start
_start:
    li      t0, 0x2000              # mstatus.FS = initial
    csrs    mstatus, t0
    li      sp, 0x80100000
    la      t0, trap_m
    csrw    mtvec, t0
    call    timer_next
    li      t0, 0x80                # mie.MTIE
    csrs    mie, t0
    csrsi   mstatus, 8              # mstatus.MIE
    call    main
1:  j       1b
