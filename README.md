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

## Targets (proposal, 2026-12-06)

| Item | mmRISC-3 (board) | **mmRISC-4 (target)** |
|---|---|---|
| ISA | RV64GC + B + Zicond | **RV64GC + B + V (RVV 1.0, VLEN 256)**, aiming at RVA23U64; Zvqdotq (int8 dot product, draft) and a custom DSP matrix unit |
| Width | rename 4, issue 6 | **decode / rename / commit 3**, integer issue 5 + FP + vector |
| Logic in a stage | 13 to 25 LUT levels | **6 or fewer (8 at most)** |
| FPGA clock | 50 MHz | **115 MHz** (100 MHz at the least; first 125 MHz) |
| Estimate in TSMC N2 | about 0.6 GHz | **about 2 GHz** |
| CoreMark (`-O2`) | 8.409 /MHz, 420 /s | **5.5 or more /MHz, 630 or more /s** |
| AI (int8) | — | vector 32 MAC/cycle, matrix 256 MAC/cycle |

## Status

**P0 (from 2026-12-06)**: the specification is frozen with the recommended options; the performance model predicts
6.27 CoreMark/MHz (about 6.0 as RTL), 6.80 with load-use 3. Of the loop prototypes, the scheduler (127 MHz) and the D$
load path (128 MHz with load-use 3) meet 8 ns in Vivado. The register file + bypass + 3 ALUs stays at 112 to 117 MHz
(mostly FPGA routing), so the FPGA target is now 115 MHz (2026-12-09); the N2 estimate does not change. Next: the
renamer. Vivado decides timing; openXC7 is an aid.

## Documents (on the dev branch)

| File | Contents |
|---|---|
| `Doc/TARGET_SPEC.md` / `Doc/TARGET_SPEC_J.md` | The target specification: frequency, ISA, microarchitecture, AI extensions, resources, decisions |
| `Plan/P0.md` / `Plan/P0_J.md` | P0: the performance model, the loop prototypes, their timing in Vivado and openXC7 |
| `Doc/PROMPT_J.md` / `Doc/PROMPT.md` | Every prompt of the author to Claude Code and Claude Code's answer (Japanese original and English translation) |

## Branches

- `main`: this overview only (and later the releases)
- `dev`: development

## License

Apache License 2.0 (see [`LICENSE`](LICENSE) and [`NOTICE`](NOTICE)).
