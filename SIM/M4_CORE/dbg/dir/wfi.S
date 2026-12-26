#---------------------------------------------------------------------------
# wfi.S : WFI under a debugger (P1 S3.4): nothing is enabled in mie, so that only a halt or a step ends
#         it (run_dbg.sh runs it with a debugger alone). 40 of them, in M, then the exit
#---------------------------------------------------------------------------
    .section .text.init
    .globl _start
_start:
    csrw    mie, zero
    li      t0, 40
1:  wfi
    addi    t0, t0, -1
    bnez    t0, 1b
    li      a0, 1
    la      t1, tohost
    sd      a0, 0(t1)
2:  j       2b

    .section .tohost, "aw", @progbits
    .balign 8
    .globl tohost
tohost: .dword 0
    .globl fromhost
fromhost: .dword 0
