# SIM/STRESS: CPU_TOP under memory traffic and DMA at once

[日本語](README_J.md)

mmRISC-3's `SIM/STRESS`, adapted to mmRISC-4's `CPU_TOP` (S5 of P1). Programs that check their own memory accesses run while the bench reads and writes through the DMA port.

| Part | What it is |
|---|---|
| `MEM_LAT.sv` | 8 MB of memory at 0x8000_0000 with random latency, near the board's DDR3 |
| `stress_prog.c` (`PROG=m`) | M mode: regions larger than the caches, atomics, `cbo.zero`, FP save and restore, uncached reads, pointer chasing, much code, timer interrupts |
| `vm.c` (`PROG=vm`) | the same in S mode with Sv39, read through alias pages too |
| `walk.c`, `walk.S` (`PROG=walk`) | cancelled page walks (what hung mmRISC-3 on its board) |
| the DMA (`tb_STRESS.sv`) | reads region A, writes regions B and C, reads back and checks |

FAIL when the program or the DMA sees a wrong value, when progress stops for `+hang` cycles, or when no instruction commits for 3,000 cycles.

```bash
SEEDS="1 2 3 4" PROG=vm ./run_stress.sh +cycles=3000000
```

`TICKS=40` shortens the interrupts' interval; `+dma=0` stops the DMA. Results: `Plan/P1.md` 8.34.
