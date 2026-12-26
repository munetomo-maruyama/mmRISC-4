#---------------------------------------------------------------------------
# sq.S : stores that miss, one after the other, under a debugger (P1 S3.4): halted, the stores before
#        the halt are written (../dbgmodel.h reads the last one's bytes first). run_dbg.sh runs it with
#        a debugger alone
#---------------------------------------------------------------------------
    .section .text.init
    .globl _start
_start:
    csrw    mie, zero
    la      s0, buf
    li      s1, 256                     # 1,024 lines, one store in each
    li      a1, 0x1234
    li      a2, 0x02004000              # mtimecmp: the 4 stores that miss before it, then it
1:  sd      a1, 0(s0)
    sd      a1, 64(s0)
    sd      a1, 128(s0)
    sd      a1, 192(s0)
    sd      a1, 0(a2)
    addi    s0, s0, 256
    addi    a1, a1, 1
    addi    s1, s1, -1
    bnez    s1, 1b
    li      a0, 1
    la      t1, tohost
    sd      a0, 0(t1)
2:  j       2b

    .section .tohost, "aw", @progbits
    .balign 64
    .globl tohost
tohost: .dword 0
    .globl fromhost
fromhost: .dword 0

    .section .data
    .balign 64
buf:    .fill 8192, 8, 0
