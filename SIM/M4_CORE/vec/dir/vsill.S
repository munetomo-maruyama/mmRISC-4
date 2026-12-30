# mstatus.VS made dirty by a write of a vector CSR alone, SD with only VS dirty, a mask written inside each source
# of a compare (mutate_vec.py 28, 29, 42, 44),
# mtval of an older illegal instruction with an illegal vector one behind it (56)
.macro CMP o
\o v17, v8, v16           # inside vs1: illegal where LMUL reaches it
\o v18, v8, v16
\o v23, v8, v16
\o v16, v8, v16           # its first: allowed
\o v9, v8, v16            # inside vs2
\o v15, v8, v16
\o v8, v8, v16
.endm
.macro LMUL l
vsetvli x7, x0, e16, \l, ta, ma
CMP vmseq.vv
CMP vmslt.vv
CMP vmsleu.vv
CMP vmadc.vv
.endm
.section .text.init
.globl _start
_start:
la x28, handler
csrw mtvec, x28
li x27, 3
li x28, 0x600
csrs mstatus, x28
vsetvli x7, x0, e8, m8, ta, ma
.irp v, 0, 8, 16, 24
vmv.v.x v\v, x27
.endr
loop:
.irp c, vcsr, vxrm, vxsat, vstart
li x28, 0x6600
csrc mstatus, x28
li x28, 0x2200                  # FS, VS: initial
csrs mstatus, x28
csrr x5, mstatus
csrr x5, sstatus
csrwi \c, 0
csrr x6, mstatus                # VS and SD, FS not
csrr x6, sstatus
.endr
li x28, 0x6600
csrc mstatus, x28
li x28, 0x2400                  # VS: clean
csrs mstatus, x28
csrr x5, mstatus
csrr x5, vl                     # (a read leaves it)
csrr x5, mstatus
vsetivli x0, 16, e8, m2, ta, ma
csrr x6, mstatus
LMUL m2
LMUL m4
LMUL m8
# an illegal scalar instruction, or one that traps, held up by a divide, with an illegal vector one behind it:
# mtval must be the older one's (56)
.irp i, 0x00000000, 0xffffffff, 0x0000007f, 0x02a5a02b, 0x00053503
.irp n, 0, 1, 2, 3
li x10, 3
li x11, 1000000007
div x12, x11, x10
div x12, x12, x10
div x12, x12, x10
addi x12, x12, 1
bltz x12, 7f
.rept \n
nop
.endr
.word \i
vadd.vv v1, v2, v3              # LMUL 8: not aligned
vadd.vv v3, v2, v3
7:
.endr
.endr
fence
csrr x5, mstatus
fence
addi x27, x27, -1
beqz x27, 8f
j loop
8:
fence
csrr x5, vl
fence
.globl pass
pass: j pass
.align 2
handler:
csrr x31, mcause
bltz x31, 1f
csrr x31, mtval
csrr x31, mepc
addi x31, x31, 4
csrw mepc, x31
1: mret
.section .tohost,"aw"
.align 6
.globl tohost
tohost: .dword 0
.align 6
.globl fromhost
fromhost: .dword 0
