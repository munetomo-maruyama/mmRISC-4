# no vector access to a device (P2 V2): an access fault, cause 5 or 7, the address of its first byte, nothing asked
# (Spike lets it through: run without it, checked here). Masked with no active element there: none
.macro TR cause, val, insn:vararg
li s1, 0
li s2, 0
\insn
li t0, \cause
bne s1, t0, bad
li t0, \val
bne s2, t0, bad
.endm
.section .text.init
.globl _start
_start:
la t0, handler
csrw mtvec, t0
li t0, 0x2200
csrs mstatus, t0
li a0, 0x0200bff8               # mtime
li a1, 0x11000000               # the bench's device
li a2, 0x7ffffff0               # the last bytes before the memory
vsetivli x0, 4, e64, m2, ta, ma
vmv.v.i v2, 3
TR 5, 0x0200bff8, vle64.v v4, (a0)
TR 7, 0x11000000, vse64.v v2, (a1)
TR 5, 0x7ffffff0, vle64.v v4, (a2)
TR 7, 0x7ffffff0, vs1r.v v2, (a2)
vmv.v.i v0, 0
TR 0, 0, vle64.v v4, (a0), v0.t
TR 0, 0, vse64.v v2, (a1), v0.t
li t0, 8
vmv.s.x v0, t0
TR 5, 0x0200c010, vle64.v v4, (a0), v0.t
li t0, 12                       # only the elements in the memory: they go
vmv.s.x v0, t0
la t1, _start
ld t2, 8(t1)
TR 0, 0, vle64.v v4, (a2), v0.t
la t4, buf
vse64.v v4, (t4)
ld t3, 16(t4)                  # element 2: the memory's first word
ld t2, 0(t1)
bne t2, t3, bad
fence
.globl pass
pass: j pass
bad: wfi
j bad
.align 2
handler:
csrr s1, mcause
csrr s2, mtval
csrr t6, mepc
addi t6, t6, 4
csrw mepc, t6
mret
.align 6
buf: .zero 64
.section .tohost,"aw"
.globl tohost
tohost: .dword 0
.globl fromhost
fromhost: .dword 0
