# SIM/M4_CORE: the core's test bench, in lock-step with Spike

[日本語](README_J.md)

P1 step S1 (`Plan/P1.md`). This is the C++ side of the test bench of the mmRISC-4 core, built before the core and tested with a stand-in core. It is mmRISC-3's `SIM/CORE` and `SIM/LOCKSTEP`, changed to **3 commits a cycle without fused pairs**. The Verilator bench of the core (`tb_core`) comes with the skeleton.

| File | Content |
|---|---|
| `lockstep.h` / `lockstep.cc` | The checker, as in mmRISC-3. It holds the `Commit` record and the `Lockstep` class (Spike's `processor_t` on a memory of its own), and its rules are in its header |
| `bench.h` / `bench.cc` | The bench: `Memory`, the ELF loader, `Htif`, the commit-trace port (`TraceSlot` → `Commit`), and `Bench` (lock-step, watchdog, architectural memory, result) |
| `standin.cc` | The bench's test: a second Spike as a stand-in core on the bench's memory |
| `build.sh` / `run_standin.sh` | Build `obj/standin`, then run it on riscv-tests and CoreMark → `results/standin.txt` |
| `mutate.py` | Bug injection into the bench and the checker's `tohost` rule → `results/mutate.txt` |

The programs come from the other repositories: riscv-tests from mmRISC-2's `SIM/SIM_CORE/rvtests`, and CoreMark from mmRISC-3's `Plan/trace/work` (g14 -O2 and sf + -flto). Spike is `~/RISCV/toolchain/spike-install` (`SPIKE=` for another).

## The commit-trace port (M4_CORE, simulation only)

There are `TRACE_W` = 3 slots a cycle, in program order with slot 0 the oldest. One instruction goes in each slot, since M4 fuses nothing. The fields of `TraceSlot`:

| Field | Meaning |
|---|---|
| valid | The slot commits an instruction this cycle. The valid slots are a prefix |
| `pc`, `insn` | The address and bits of the instruction (a compressed one in the low 16 bits) |
| `trap`, `cause` | An exception at `pc` (the instruction did not retire); an interrupt has bit 63 of the cause |
| `rd`, `rd_fp`, `rd_val` | The register written (−1 for none; x0 counts as none) and its value |
| `st` | The store: valid, address, data, size (CBO.ZERO: its address, which the bench turns into its 64-byte block) |

The rules of mmRISC-3 hold:
- HTIF answers from the memory side, and loads of `tohost` take the core's value.
- Counter reads take the core's value.
- The ISA is mmRISC-2's `rv64imafdc_zicboz_..._sstc`, as in mmRISC-3. V is added to the reference when the vector unit comes.

A cycle with more than 3 slots fails the run.

## Changes from mmRISC-3

- `TraceSlot`: one instruction a slot. `insn[2]`, `pair`, `wr_first` and `st[2]` are gone, and `to_commits` became `to_commit`.
- `Bench::commit`: at most `TRACE_W` slots a cycle.
- The stand-in commits 0 to 3 slots a cycle, with 3 in half the cycles, and it no longer fuses. Its port mutations are register value, register number, write missing, pc, instruction, store data, store missing, trap cause, slot dropped, slots 0 / 1 swapped and slots 1 / 2 swapped. The first file also checks that a cycle of 4 slots is refused.
- The stand-in detects a trigger's breakpoint the way `lockstep.cc` does: Spike takes it inside `step(1)` and runs the handler's first instruction in the same step. Without this, `rv64mi-p-breakpoint` failed. mmRISC-3's stand-in was last run before its lock-step learned it (2026-11-22).

## Results (2026-12-11)

`./run_standin.sh` runs 175 riscv-tests `-p-` programs (rv64ui / um / ua / uc / uf / ud / uzba / uzbb / uzbc / uzbs / uzicond / mi / si) and the two CoreMark builds, with 11 port mutations each.

| Result | |
|---|---|
| clean and free runs | 177 of 177 pass, with the reference's exit code and console; the memory compares equal |
| slots | 6.08 M, of which 1.43 M cycles carry 3 slots (CoreMark: 3.16 M and 2.86 M slots) |
| port mutations | 1,665 of 1,665 caught |
| exit codes | not 0 only where they are for the reference too: `ma_data`, `amocas_*` |
| polling `tohost` | CoreMark polled a busy `tohost` 14,824 times; the lock-step follows |
| watchdog, a cycle of 4 slots, HTIF alone | pass |

## Bug injection (`mutate.py`)

There are 18 changes, each built and run on 4 riscv-tests and a CoreMark build: **18 of 18 detected** (`results/mutate.txt`). They cover:
- HTIF (8 changes), including the checker's rule that loads of `tohost` take the core's value;
- the port (stores, trap cause, FP f0);
- the bench (the third slot not checked, a cycle of 4 slots accepted);
- the ELF loader, the architectural memory and the watchdog.

mmRISC-3's 5 pair mutations gave way to the port's and the bench's new ones, and 2 strings were matched again to the current code.
