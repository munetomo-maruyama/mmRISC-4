//---------------------------------------------------------------------------
// walk.c : tb_STRESS's program for PROG=walk (LitexSystem/docs/BRINGUP.md 52):
//          a walk cancelled by a flush, and the load fetched again asking for
//          it while the walker waits for the cancelled walk's read (S_DROP)
//
// In S mode with Sv39 (vm.c's tables: 0x8000_0000 - 0x807f_ffff in 4 KB pages, the
// last level's entries at 0x8070_2000 + 8 x the page). Each try (walk.S's walk_try):
//   - b: a word of region W (0x8050_0000 - 0x8067_ffff, 384 pages), holding its own
//     address; the tries go through the 48 lines of their last-level entries in turn, a
//     page of the line's 8 each time, so the page is not in the DTLB of 64 (a page every
//     384 tries) and its entry's line is not the one the last try's walk brought in
//   - that line taken out of the D$ (8 ways, a random victim) and the L2 (4 ways) by 26
//     loads 128 KB apart (both sets' index), 39 lines in turn (often enough: the D$'s
//     victim is random)
//   - d = the try's number mod 64: the multiplies before the store whose load flushes
// The board's freezes (BRINGUP 51): a flush, then within 46 cycles a load of the kernel
// asks for a walk and is dropped; no walk's end comes, and it waits (S mode, interrupts
// masked) until a halt. Here other events nearly always come in time (a fill, a store's
// data), so tb_STRESS checks the event itself: after an ask dropped, the walker back to
// idle with no answer is an event for the LSU (OOO_PTW's ended); else a failure.
//---------------------------------------------------------------------------
#include <stdint.h>

#define PERI    ((volatile uint64_t *)0x12000000UL)
#define W_BASE  0x80500000UL
#define W_PAGES 384
#define PT_L0   0x80702000UL

extern uint64_t walk_try(volatile uint64_t *b, uint64_t d, volatile uint64_t *x, uint64_t z);

static void fail(uint64_t a, uint64_t got)
{
    PERI[2] = got;
    PERI[1] = a;
    for (;;) ;
}

int main(void)
{
    for (uint64_t p = 0; p < W_PAGES; p++)
        for (uint64_t o = 0; o < 4096; o += 512) *(volatile uint64_t *)(W_BASE + 4096 * p + o) = W_BASE + 4096 * p + o;
    for (uint64_t n = 0;; n++) {
        uint64_t li = n % (W_PAGES / 8), m = n / (W_PAGES / 8);       // the entry's line; the line's visit
        uint64_t p = 8 * li + (m & 7), o = 512 * ((m >> 3) & 7);
        uint64_t b = W_BASE + 4096 * p + o;
        uint64_t line = (PT_L0 + 8 * ((b - 0x80000000UL) >> 12)) & 0x1ffc0;    // the entry's line: its L2 set
        uint64_t s = 0, x[1];
        for (uint64_t j = 0; j < 26; j++)                   // 128 KB x 1 .. 39: below region W
            s += *(volatile uint64_t *)(0x80000000UL + 0x20000UL * (1 + (26 * m + j) % 39) + line);
        uint64_t got = walk_try((volatile uint64_t *)b, n & 63, x, s);
        if (got != b) fail(b, got);
        if ((n & 255) == 255) PERI[0] = 0x200000 + n;
    }
}
