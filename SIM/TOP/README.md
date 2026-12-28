# SIM/TOP: CPU_TOP's tests

[日本語](README_J.md)

| File | What it is |
|---|---|
| `run_top.sh` | runs the two benches below side by side (`ONLY=<bench>`: one of them) |
| `tb_CPU_TOP.sv`, `dma_prog.S` | the DMA port and the D$: a word the core made dirty, writes cut by their strobes, a device, SLVERR (13 checks) |
| `tb_CPU_RST.sv`, `rst_prog.S` | the CPU alone reset in the middle of bus accesses; the other side of the buses is not reset. PASS when the program runs again after each reset and reads back every word it wrote (3 seeds, 30 resets each) |
| `mutate_top.py` | bugs put into `CPU_TOP` |
| `AXI4_RAM.sv`, `AXIL_RAM.sv` | memory models |

Results: `Plan/P1.md` 8.34.
