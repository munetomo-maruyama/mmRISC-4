//---------------------------------------------------------------------------
// vm.c : tb_STRESS's program in S mode with Sv39 (PROG=vm in run_stress.sh), as
//        Linux runs: page walks through the D$'s miss handler, and lines under
//        another set of the D$'s virtual index (synonyms)
//
// In M mode it builds the page tables at 0x8070_0000 and enters stress_prog.c's
// main in S mode (mret):
//   0x0000_0000 - 0x3fff_ffff  a 1 GB page (the peripheral RAM at 0x1200_0000)
//   0x8000_0000 - 0x807f_ffff  itself, 4 KB pages (2,048: the DTLB holds 64)
//   0x9000_1000 + o            region A's o (0x8020_0000 + o), 4 KB pages: an alias
//                              whose bits 13:12 differ by one from the line's own
// PMP region 0 lets S mode reach everything; menvcfg.CBZE for cbo.zero; traps go to
// M mode (trap.S: the timer's interrupt counted, an exception stops the program).
//---------------------------------------------------------------------------
#include <stdint.h>

#define PT_BASE  0x80700000UL
#define PERI     ((volatile uint64_t *)0x12000000UL)
#define PTE_V 1
#define PTE_R 2
#define PTE_W 4
#define PTE_X 8
#define PTE_A 64
#define PTE_D 128
#define LEAF (PTE_V | PTE_R | PTE_W | PTE_X | PTE_A | PTE_D)

extern int main(void);
extern void trap_m(void);

static uint64_t *table(int n) { return (uint64_t *)(PT_BASE + 4096UL * n); }
static uint64_t pte(uint64_t pa, uint64_t f) { return ((pa >> 12) << 10) | f; }

void setup_vm(void)
{
    for (int n = 0; n < 8; n++) for (int i = 0; i < 512; i++) table(n)[i] = 0;
    uint64_t *root = table(0), *l1 = table(1);
    root[0] = pte(0x00000000UL, LEAF);                          // 1 GB: devices
    root[2] = pte((uint64_t)l1, PTE_V);                         // 0x8000_0000 - 0xbfff_ffff
    for (int t = 0; t < 4; t++) {                               // 0x8000_0000 - 0x807f_ffff, itself
        uint64_t *l0 = table(2 + t);
        l1[t] = pte((uint64_t)l0, PTE_V);
        for (int i = 0; i < 512; i++) l0[i] = pte(0x80000000UL + 0x200000UL * t + 4096UL * i, LEAF);
    }
    uint64_t *al = table(6);                                    // 0x9000_0000 - 0x901f_ffff
    l1[(0x90000000UL >> 21) & 511] = pte((uint64_t)al, PTE_V);
    for (int i = 1; i < 512; i++) al[i] = pte(0x80200000UL + 4096UL * (i - 1), LEAF);
    __asm__ volatile(
        "csrw pmpaddr0, %0\n csrw pmpcfg0, %1\n"
        "csrs menvcfg, %2\n"
        "csrw mtvec, %3\n"
        "csrw satp, %4\n sfence.vma\n"
        "li t0, 0x1800\n csrc mstatus, t0\n li t0, 0x0800\n csrs mstatus, t0\n"   // MPP = S
        "li t0, 0x2000\n csrs mstatus, t0\n"                                        // FS
        "csrw mepc, %5\n mret\n"
        : : "r"(~0UL >> 10), "r"(0x1fUL), "r"(1UL << 7), "r"((uint64_t)trap_m),
            "r"((8UL << 60) | (PT_BASE >> 12)), "r"((uint64_t)main) : "t0", "memory");
}

