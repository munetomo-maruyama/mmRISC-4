# mmRISC-4

[日本語](README_J.md)

> **Designed by Claude Code.** As in [mmRISC-2](https://github.com/munetomo-maruyama/mmRISC-2) and
> [mmRISC-3](https://github.com/munetomo-maruyama/mmRISC-3), the specifications, the RTL, the verification, the
> scripts and the documents in two languages are written by [Claude Code](https://claude.com/claude-code),
> Anthropic's AI coding agent. The author sets the goals, chooses among the options it proposes, and runs Vivado and
> the board.

The successor of mmRISC-3: a home-made **superscalar out-of-order 64-bit RISC-V CPU (RV64GC + V)** in SystemVerilog,
designed this time for **clock frequency** and **edge-AI inference**, evaluated on a **Digilent Nexys Video
(XC7A200T-1SBG484C)**.

mmRISC-3 reached 9.13 CoreMark/MHz, but at 50 MHz, by doing much work in each cycle; moved to TSMC N2 as it is, its
logic is estimated at only about 0.6 GHz. mmRISC-4 cuts the work of a cycle to about a third, so that the same logic
would reach about **2 GHz in a 2 nm-class process**, and spends the logic freed on vector and matrix arithmetic.

## Targets (frozen at the end of P0, 2026-12-09)

| Item | mmRISC-3 (board) | **mmRISC-4 (target)** |
|---|---|---|
| ISA | RV64GC + B + Zicond | **RV64GC + B + V (RVV 1.0, VLEN 256)**, aiming at RVA23U64; Zvqdotq (int8 dot product, draft) and a custom DSP matrix unit |
| Width | rename 4, issue 6 | **decode / rename / commit 3**, integer issue 5 + FP + vector |
| Logic in a stage | 13 to 25 LUT levels | **6 or fewer (8 at most)** |
| FPGA clock | 50 MHz | **100 MHz** (first 125, then 115 MHz; since 2026-12-22 the speed in silicon is measured in ASAP7) |
| Estimate in TSMC N2 | about 0.6 GHz | **about 2 GHz** |
| CoreMark (`-O2`) | 8.409 /MHz, 420 /s | **5.5 or more /MHz, 630 or more /s** (model at the freeze: about 6.5 /MHz as RTL, about 750 /s) |
| AI (int8) | — | vector 32 MAC/cycle, matrix 256 MAC/cycle |

## Status

**P0 (2026-12-06 to 12-09, finished)**: all six loop prototypes meet 8.7 ns (115 MHz) in Vivado alone — the
scheduler 127 MHz, the register file + bypass + 3 ALUs 116.5 MHz, the D$ load path with load-use 3 128 MHz, the
renamer 137 MHz, fetch 116.8 MHz, a vector lane 115.8 MHz — so 3-wide is kept. The FPGA target went from 125 to
115 MHz because the register file + bypass + ALU loop is bound by FPGA routing; the N2 estimate does not change. The
spec is frozen as the second edition of `Doc/TARGET_SPEC.md` (performance model: 6.80 CoreMark/MHz, about 6.5 as RTL).
Next: P1, the scalar OoO core (`Plan/P1.md`). Vivado decides timing; openXC7 is an aid.

**P1 (under way, as of 2026-12-27)**: the scalar out-of-order core runs in RTL with its integer part, memory side (D$ / I$
/ L2), privileged part (M / S / U), virtual memory (Sv39), PMP, the interrupt controllers, debug and triggers, every instruction compared
with Spike in lock-step. **Linux boots to the shell in this simulation** (`SIM/LINUX`, a userland that uses FP). CoreMark is 5.60 /MHz in RTL, 5.72 /MHz under Linux on the 100 MHz board. OpenOCD controls it by JTAG (in simulation).
The FPU (F, D, Zfh, Zfa) is in the core too and passes riscv-arch-test (`Plan/P1.md` 8.32, 8.33). With the FPU it meets 100 MHz placed and routed in Vivado (slack 0.108 ns, 80.4k LUTs: 8.38). The whole SoC meets 100 MHz in Vivado too (slack 0.175 ns, 91.0k LUTs), and on the Nexys Video its BIOS starts and passes the DDR3 memory test, OpenOCD works over JTAG, and **Linux boots** (`Plan/P1.md` 8.34, 8.35). It boots from the SD card in 5 s, and by TFTP. Debian 13 runs too. The 120-minute stress test of memory, Ethernet and SD card at once ends without an error: **P1's gate is passed at 100 MHz** (8.36).

## Documents (on the dev branch)

| File | Contents |
|---|---|
| `Doc/TARGET_SPEC.md` / `Doc/TARGET_SPEC_J.md` | The target specification (second edition, frozen): frequency, ISA, microarchitecture, AI extensions, resources, decisions |
| `Plan/P0.md` / `Plan/P0_J.md` | P0: the performance model, the loop prototypes, their timing in Vivado and openXC7 |
| `Plan/P1.md` / `Plan/P1_J.md` | P1 plan: the scalar OoO core, steps S1 to S5 |
| `Plan/P2.md` / `Plan/P2_J.md` | P2 plan: the vector unit (RVV 1.0), steps V1 to V7 |
| `ASAP7/README.md` / `ASAP7/README_J.md` | The core synthesized and timed in an open 7 nm PDK: the flow and the results |
| `Doc/PROMPT_J.md` / `Doc/PROMPT.md` | Every prompt of the author to Claude Code and Claude Code's answer (Japanese original and English translation) |

## Branches

- `main`: this overview only (and later the releases)
- `dev`: development

## License

Apache License 2.0 (see [`LICENSE`](LICENSE) and [`NOTICE`](NOTICE)).
