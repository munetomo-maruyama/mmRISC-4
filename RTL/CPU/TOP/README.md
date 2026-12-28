# RTL/CPU/TOP

[日本語](README_J.md)

mmRISC-4 as one block for a SoC (S5 of P1, `Plan/P1.md` 8.34). The ports are those of mmRISC-3's `CPU_TOP`. LiteX's wrapper is `LitexSystem/cpu/mmrisc4`.

| Part | What it is |
|---|---|
| `DBG_TOP` (`RTL/CPU/DBG`) | JTAG / cJTAG, DTM, DM |
| `M4_CPU` (`RTL/CPU/M4`) | the core, I$, D$, L2, CLINT, PLIC. It starts at `RESET_VECTOR` out of its reset |
| the DMA port and the arbiter | the SoC's DMA (an AXI4-Lite slave) and the DM's memory accesses, one at a time into `M4_CPU`'s `bm_*` port |
| the buses | the L2's memory port as an AXI4 master, the uncached port (`u_*`) as an AXI4-Lite master |
| after a reset | what was under way on a bus is brought to its end (below) |

**What the SoC must do**
- The core fetches from 0x8000_0000 up only, so the boot ROM must be there.
- The L2 has no error input: the SoC must answer every address, and at once (the core reads speculatively).

**The DMA port**: its accesses go through the D$, coherent with the core. A read is one access of 8 bytes; a write is cut by its strobes into pieces of 8, 4, 2 and 1 bytes. From 4 GB on the answer is SLVERR. Data read after learning of a transfer's end must be read behind a `fence` with I, or a trap.

**A reset of the CPU alone** (nSRST, the debugger's ndmreset) does not reset the SoC's side, so the rest of an access under way would be taken for the next one's. `CPU_TOP` drops the rest of a read, sends the rest of a write without strobes, takes the answer, and only then lets the next access out.

**Tests**: `SIM/TOP` (the DMA port, resets in the middle of accesses), `SIM/OCD/run_ocd.sh top` (OpenOCD), `SIM/STRESS` (memory and DMA traffic), `LitexSystem/sim` (LiteX's BIOS).

**Parameters**: `L2_SIZE`, `CLINT_TICK_DIV` (the cycles of a step of mtime, 1), `RESET_VECTOR` (0xc000_0000).
