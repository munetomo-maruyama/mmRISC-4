# crt_vm.S : tb_STRESS's start for PROG=vm: a stack, the machine timer's interrupt
# (trap.S; taken from S mode whatever mstatus.MIE), then vm.c's setup_vm (into S mode)
    .section .text.init
    .globl _start
_start:
    li      t0, 0x2000              # mstatus.FS = initial
    csrs    mstatus, t0
    li      sp, 0x80100000
    call    timer_next
    li      t0, 0x80                # mie.MTIE
    csrs    mie, t0
    call    setup_vm
1:  j       1b
