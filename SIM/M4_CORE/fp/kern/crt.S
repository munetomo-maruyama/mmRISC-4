    .section .text.init, "ax"
    .globl _start, pass
_start:
    la sp, stack
    li t0, 0x6000
    csrs mstatus, t0
    call kern
pass:
    j pass
    .bss
    .balign 16
    .space 4096
stack:
    .section .tohost, "aw"
    .balign 64
    .globl tohost, fromhost
tohost: .dword 0
fromhost: .dword 0
