// rvmodel_macros.h : riscv-arch-test on M4_CPU (P1 S2.4): no trap handler, no
// console; the end is a write to tohost (tb_core compares every commit with Spike)
#ifndef _RVMODEL_MACROS_H
#define _RVMODEL_MACROS_H
#define RVMODEL_DATA_SECTION \
        .pushsection .tohost,"aw",@progbits; .balign 64;    \
        .balign 8; .global tohost; tohost: .dword 0;         \
        .balign 8; .global fromhost; fromhost: .dword 0; .balign 64; \
        .popsection
#define RVMODEL_HALT_PASS  li x1, 1; la t0, tohost; 9: sd x1, 0(t0); j 9b;
#define RVMODEL_HALT_FAIL  li x1, 3; la t0, tohost; 9: sd x1, 0(t0); j 9b;
// the FP and the vector state on (P1 S4.2, P2 V3)
#define RVMODEL_BOOT  li t0, 0x6600; csrs mstatus, t0;
#define RVMODEL_IO_WRITE_STR(_R1, _R2, _R3, _STR_PTR)
#define RVMODEL_INTERRUPT_LATENCY 10
#define RVMODEL_TIMER_INT_SOON_DELAY 100
#endif
