# SIM/M4_CORE: the core's test bench, in lock-step with Spike

[日本語](README_J.md)

P1 step S1 (`Plan/P1.md`). This is the C++ side of the test bench of the mmRISC-4 core, built before the core and tested with a stand-in core. It is mmRISC-3's `SIM/CORE` and `SIM/LOCKSTEP`, changed to **3 commits a cycle without fused pairs**. The Verilator bench of the core (`tb_core`) runs the skeleton `M4_CORE` from S1.1 on (below).

| File | Content |
|---|---|
| `lockstep.h` / `lockstep.cc` | The checker, as in mmRISC-3. It holds the `Commit` record and the `Lockstep` class (Spike's `processor_t` on a memory of its own), and its rules are in its header |
| `bench.h` / `bench.cc` | The bench: `Memory`, the ELF loader, `Htif`, the commit-trace port (`TraceSlot` → `Commit`), and `Bench` (lock-step, watchdog, architectural memory, result) |
| `standin.cc` | The bench's test: a second Spike as a stand-in core on the bench's memory |
| `build.sh` / `run_standin.sh` | Build `obj/standin`, then run it on riscv-tests and CoreMark → `results/standin.txt` |
| `mutate.py` | Bug injection into the bench and the checker's `tohost` rule → `results/mutate.txt` |
| `tb_core.cpp` / `build_core.sh` | The core (`RTL/CPU/M4/M4_CORE`) under Verilator on the bench, with models of the I$ / ITLB miss handler and of the D$ (S2.1) → `obj/core/VM4_CORE` |
| `run_core.sh` | S1's programs on the core in lock-step, 3 seeds, two refill settings → `results/core.txt` |
| `mutate_core.py` | Bug injection into the core's glue → `results/mutate_core.txt` |
| `run_cpu.sh` | The same for S2.2's `M4_CPU` (the core, its miss handlers, the L2) → `results/cpu.txt` |
| `mutate_cpu.py` | Bug injection into the miss handlers, the L2 and S2.3's serial unit → `results/mutate_cpu.txt` |
| `cm/` | S2.4's performance runs: `run_cm.sh` (CoreMark → `results/cm.txt`), `nocsr.py` (replaces the CSR instructions), `mb/run_mb.sh` (6 small memory programs → `results/mb.txt`) |
| `arch/run_arch.sh` | riscv-arch-test's unprivileged tests in lock-step (S2.4) → `results/arch.txt`. `arch/run_arch.sh Vx`: the vectors' integer instructions (P2 V3) → `results/arch_vx.txt`. `Vls`: the vector loads and stores (P2 V4) → `results/arch_vls.txt` |
| `s1/` | S1's random programs: `gen_s1.py` (kinds `alu`, `chain`, `br`, `x0`, `mem`, `wb`, `at`, `uc`, `fi`), `build.sh`, `link.ld`; the programs in `s1/work` |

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

## The core: `tb_core` (S1.1, 2026-12-11)

`tb_core` runs `M4_CORE` (the skeleton: ALU µops only in S1.1, `Plan/P1.md` 8.4) on the bench, its trace port (`ifdef M4_TRACE`) in lock-step with Spike at every instruction.

- **The I$ and the ITLB** are refilled by a model of the miss handler on the bench's memory, as in `M4_FETCH`'s unit bench. A miss is served 0 to n cycles later (`-rwait n`, 8 by default). An ITLB miss writes an identity mapping into a random entry. An I$ miss invalidates a random way of the set, writes the line's 4 parts of 16 bytes, then its tag, then `miss_done`. With `-preload`, a miss also writes every later line of its page up to the program's end, so that straight-line programs run from a warm I$.
- **The programs** (`s1/gen_s1.py`) set every register with `li`, then run random instructions of `M4_ALU`'s operations, and end at `pass: j pass` (`-exit pass`: the run passes when that instruction commits).
  - `alu`: 400 instructions with chains on a few registers and runs of independent ones.
  - `chain`: 1,500 instructions, mostly long chains on one or two registers, so that the queues fill and dispatch stalls (with `-preload`).
  - The assembler compresses what it can.
- **The reset** gives the asynchronous resets their falling edge before the first clock edge (`rst_n` 1, then 0). With `rst_n` 0 from the start, `M4_EXU`'s write-address registers kept their random start through the first edge and wrote into one copy of the register file.

`./run_core.sh` (50 programs of each kind, seeds 1 to 3, `-rwait 8` then `-rwait 0 -preload`): **600 runs pass**.

| Kind | Refills | Instructions | IPC | IPC from the first commit |
|---|---|---|---|---|
| `alu` | `-rwait 8` | 98,835 | 0.839 | 0.886 |
| `alu` | `-preload` | 98,835 | 1.311 | 2.720 |
| `chain` | `-rwait 8` | 267,486 | 0.863 | 0.881 |
| `chain` | `-preload` | 267,486 | 1.256 | 1.770 |

Without `-preload`, every line misses: the front end limits the IPC. With it, a group of 3 is dispatched almost every cycle after the first commit (`-preload`'s page takes about 250 cycles before it).

`./mutate_core.py`: 21 changes to `M4_CORE` and `M4_EXU`, each run on 5 `alu` and 5 `chain` programs with both refill settings. **21 of 21 detected** (`results/mutate_core.txt`). They cover:
- the decode of the sources;
- the dispatch: the queues' room, the queue of a slot, the ROB written without the group;
- the scheduler's inputs: latency, wakeup tags, the destination;
- the payload of the queues (ROB index, sources, Zba shift, word ops, `.uw`, the write);
- the issue (the pc of `auipc`, the immediate's sign, a port's grants);
- the completion (a cycle early, the ROB index of the wrong stage);
- the trace;
- the register file's start.

Not in the list, because they are equivalent in S1.1:
- the ROB's room at dispatch: with ALU µops only, the queues (24 entries) fill first and the ROB holds at most about 30;
- a µop's length: seen only at branches and traps;
- x0 written: its reads take 0 anyway.

They come back with S1.2 / S2.

## Branches: `br` (S1.2a, 2026-12-13)

`M4_CORE` now resolves branches and jumps and restores on a misprediction (`Plan/P1.md` 8.5).

- **The program kind `br`**: a loop of 150 instructions, run 8 to 24 times (counter x27). Inside the loop:
  - forward branches on random registers (all six conditions, `c.beqz` / `c.bnez`) and on the loop count;
  - inner loops (counter x26);
  - calls: `jal ra`, `la` + `jalr ra`, `c.jalr`, and `jal t0` returned by `jr t0`, to functions after `pass:`;
  - indirect jumps (`la` + `jr`);
  - around half of the data branches, a chain of 8 to 24 µops on one register before and after it. The branch resolves early, and the chain behind it waits in the queues when it is mispredicted. This is what tests the queues' flush.
  - x1, x5, x6, x26 and x27 are kept for these.
- **`M4_RANDTAB`** (set by `build_core.sh`, simulation only): TAGE's tables start random, so branches are predicted both ways until S1.2b trains them. The BTB stays empty: its targets would send fetch outside the program.
- **The trace port's `tr_restore`**: `-v` prints the number of restores.

`./run_core.sh`: **900 runs pass** (50 programs of each kind, seeds 1 to 3, both refill settings). `br` makes 73,157 restores in 1,196,814 instructions (61 per 1,000).

| Kind | Refills | Instructions | IPC | IPC from the first commit |
|---|---|---|---|---|
| `br` | `-rwait 8` | 598,407 | 0.619 | 0.623 |
| `br` | `-preload` | 598,407 | 0.599 | 0.616 |

`alu` and `chain` are unchanged. `br`'s IPC is low because of the restores (random predictions) and the I$ misses after each jump outside the warm lines.

`./mutate_core.py` now also runs 5 `br` programs: **37 of 37 detected**. The 16 new ones cover:
- a branch's rs2 not read, and a branch against x0 compared with its offset;
- `bx` at dispatch (always the target; the next pc of RVC 4 bytes on);
- the link of c.jal / c.jalr, jal's link from the ALU, no link, the ALU's units on for a jump;
- the resolution (taken taken as mispredicted, jalr never mispredicted, jalr's target its prediction, the checkpoint, the FTQ block, the next checkpoint's id);
- the queues' flush (none; the branch flushed too and the youngest kept).

Left out because they are equivalent: the FTQ read at slot 0's block (a wrong jalr prediction costs restores, not values), and the tail copy at a restore (until the next dispatch, the entries it would add are flushed already).

The bench found one bug: a branch's rs2 was not read (`M4_DECODE`'s `b_sel` for a branch is the immediate). The flush was at first not detected, because a mispredicted branch resolved after the µops behind it. The chains around branches fixed that: without the flush, 27 to 30 of 50 programs fail.

## The predictors' training and recovery (S1.2b, 2026-12-13)

`M4_CORE` now trains TAGE and the BTB from commit and recovers fetch's history and RAS at a restore (`Plan/P1.md` 8.6). TAGE's tables start at 0, as BRAM does. `M4_RANDTAB` (random tables to start from) is now an option: `VDEF=+define+M4_RANDTAB ./build_core.sh`.

- **`br` programs**:
  - functions now have data branches;
  - f calls g directly or through a register (`la` + `jalr t0`): two levels on the RAS;
  - f calls k, which returns 4 bytes on, over a 4-byte instruction: a return the RAS always mispredicts, so the recovery must pop;
  - the loop-count branches use x8 .. x15 (`c.beqz` / `c.bnez`).
- **`-v`** prints the restores, the trainings (TAGE or BTB writes) and the branches not trained (the training queue full).

`./run_core.sh`: **900 runs pass**; with `M4_RANDTAB`, 450 more. `br`: 29,291 restores in 1,299,696 instructions (**22.5 per 1,000**), no branch left untrained.

| Kind | Refills | Instructions | IPC | IPC from the first commit |
|---|---|---|---|---|
| `br` | `-rwait 8` | 649,848 | 0.815 | 0.822 |
| `br` | `-preload` | 649,848 | 0.784 | 0.811 |
| `chain` | `-preload` | 267,486 | 1.246 | 1.751 |

`chain` with a warm I$ lost a little (1.755 before), because the FTQ's release is delayed 10 cycles for the training.

`./mutate_core.py`: **55 of 55 detected**. The 18 new ones are on the predictors and change no value. Such a mutation (`PERF` in the list) counts as detected when the run fails or when the restores on 20 `br` programs (`-rwait 8`) exceed the design's (1,951). They cover:
- the recovery: no history, the branch's bit its prediction, a jalr call not pushed, a return's top not popped, the RAS's top as before the block, the history of F1 (in the FTQ or in fetch);
- the training: the outcome its prediction, TAGE not written, no new entry in table 1 or 2, the base's counter the wrong way, a new entry's tag, table 2's index without the fold, the parcel after the branch's last, the FTQ read at another entry, the BTB not written, a mispredicted jalr's target its prediction;
- the RVC next pc mutation of S1.2a, which also moves the training's parcel.

Left out: a return's pointer not popped at a restore when its top is popped. The restore writes that top into the slot, so the RAS answers the same, one deeper, until it wraps.

A failed build of a mutation is tried once more: Verilator 5.020 sometimes fails when four builds run at once.

## The x0 port: `x0` (S1.3, 2026-12-13)

`M4_CORE` now runs the slow ALU, the multiplier and `M4_MDU` behind ALU 0 (`M4_X0`, `Plan/P1.md` 8.7).

- **`x0` programs** (`s1/build.sh`, 120 a seed; `-march` now with Zbc and Zicond):
  - a loop of 4 to 12 iterations (x27 counts);
  - mixes of x0 µops and ALU µops, chains through both;
  - runs of x0 µops (queue 0 full, `M4_MDU` busy), special operands (0, −1, the most negative, 1, word boundaries), division by zero and the overflow;
  - data branches with x0 µops behind them, so that restores kill them on the way.
- **`-v`** also prints the x0 µops captured (and how many went to `M4_MDU`), the ones killed (a restore or flush in RF, at the capture, in the two stages, in `M4_MDU`) and the cycles `M4_MDU`'s write waited for a fixed-latency µop.

- **A check** (simulation, in `M4_CORE`): an x0 µop that announces its write (X − 1) is in the ROB. A kill missed in F1 / F2 changes no value (the register is given out again only after the refill from fetch), so only this check finds it.

`./run_core.sh`: **1,200 runs pass** (4 kinds). `x0`, over its 6 runs: 173,674 x0 µops (49,350 to `M4_MDU`), 4,369 killed, 6,866 cycles of `M4_MDU`'s write held.

| Kind | Refills | Instructions | IPC | IPC from the first commit |
|---|---|---|---|---|
| `x0` | `-rwait 8` | 200,202 | 0.347 | 0.351 |
| `x0` | `-preload` | 200,202 | 0.349 | 0.365 |

`./mutate_core.py` now also runs 20 `x0` programs (kills are rare on 5): **91 of 91 detected** (version 2 of the payload's write, after Vivado run 4: **96 of 96**, 5 more on the x0 µop's payload and `M4_SCHED`'s fixed roles; the bench found an x0 µop with rs2 = x0 reading an older µop's upper immediate bits; after Vivado run 5, czero's zero test in 4 copies: **99 of 99**, 3 more on czero in `M4_ALU`; after Vivado run 6, `M4_ALU`'s e in one LUT: **100 of 100**, one more on slliw's upper half; version 5: **101 of 101**, one more on `sw`'s bit of `r1`). The 36 new ones cover the steering, the latencies, `ser` / `b0` / the outside wake, ALU 0's write and completion for an x0 µop, the kill in each stage, `M4_MDU`'s write timing, the slow ALU, mulw and the cross products, mulh / rem / div, clmulr, the full queue's `d_idx`, decode's classes and D1's rule. Left out: `M4_MDU`'s µops woken later, its completion a cycle early, mul / mulw on `M4_MDU`, a divide by 0 through the steps (cycles, not values).

The bench found one bug: with 2 x0 µops a group, queue 0 can be full while a group waits, and the payload was written at `d_idx` 0, an entry in use (`M4_SCHED` now gives `MB`, and the core writes nothing there).

## Loads and stores: `mem` (S2.1, 2026-12-16)

`M4_CORE` now runs loads and stores through `M4_LDP` (the D$, load-use 3) with a store queue of 16 (`Plan/P1.md` 8.8). The D$ is refilled by the bench, as the I$ is.

- **The D$'s model** (`Dcache` in `tb_core.cpp`, with the core's tags):
  - A miss (`dm_v`, one line at a time) is served 0 to n cycles later (`-rwait`). A line already there (refilled for an earlier miss) only gets `dm_done`. Otherwise a random way: its tag invalid, 2 cycles, its 8 words, its tag valid, `dm_done`.
  - The committed stores drain (`dr_v`) when no refill is under way, acked 0 to n cycles later (`-dwait n`, 2 by default). The bench's memory is written, and the D$'s word in the same cycle if the line is there.
- **`mem` programs** (`s1/build.sh`, 200 a seed):
  - a loop of 4 to 12 iterations over a buffer of 80 KB of random data (more than the D$'s 32 KB);
  - loads and stores of every size off 4 bases (x20 .. x23, 16 KB apart: the same sets; moved on at each pass), from a small range of offsets, so that the same words come again: a load behind a store to some, all or more of its bytes, a store over a load's line;
  - runs of memory µops (D1: 2 a group), chains through loads (a loaded index masked and added to a base, then loaded from), ALU and x0 µops on loaded values;
  - pointers loaded from a table (x24) and used at once as a load's or a store's base: granted in the loaded one's shadow, squashed when it misses;
  - branches on loaded data with memory µops behind them, killed when mispredicted.
- **The trace port** now has the store of each slot (`tr_st*`), from the core's copy of the store queue, and the loads' values in its register shadow.
- **`-v`** also prints the take-backs, the misses requested, the D$ refills (and the misses whose line was there already) and the stores drained (and how many were written into the D$).

`./run_core.sh`: **1,500 runs pass** (5 kinds, 50 programs each, seeds 1 to 3, both refill settings). `mem`, over its 6 runs: 189,232 take-backs, 46,980 misses requested, 45,778 D$ refills (1,202 more misses found their line there already), 104,684 stores drained (73,967 also into the D$). `alu`, `chain`, `br` and `x0` are as in S1.3.

| Kind | Refills | Instructions | IPC | IPC from the first commit |
|---|---|---|---|---|
| `mem` | `-rwait 8` | 272,415 | 0.332 | 0.335 |
| `mem` | `-preload` | 272,415 | 0.375 | 0.390 |

`mem`'s IPC is low by design in S2.1: every miss waits for the bench's refill, and a load behind an overlapping store waits until the store has committed and drained (no forwarding yet).

`./mutate_core.py` now also runs 10 `mem` programs: **126 of 126 detected**. The 25 new ones: a store's data as a source, the store queue's and the memory queue's room, D1's rule, `MCONS` (off, the queue's stores, the group's), a load's latency, the full queue's payload index, the take-back's squash (the ALU grants, the ALU µops in EX, an x0 µop in RF and at the capture, a load in RF and in EX), a load's older stores, a restore's younger stores, a store's mask and alignment, `ld_nv`, the miss request, the ROB's store count, the release's delay, the shadow (`rk`), the drain's free a cycle late. 9 earlier ones were re-pointed at the new lines. The load in EX was found only once the programs had pointer chains. Left out: a store taken back but not squashed in RF or EX (equivalent in S2.1: it runs again, and writes its entry again, before it can commit, since it waits for the older missed load; a load that could see the first entry is taken back with it or waits for its grant again under `MCONS`).

The bench found two bugs:
- A full memory queue gives `d_idx` 0 (as a full ALU queue did before S1.3), and the core wrote the payload at the index's low 3 bits: memory entry 0, in use. The core now writes only at an index inside the memory queue.
- With the core's shadow (SHADOW 3, against 2 in S1), every entry stayed a cycle longer and the IPC of `alu` with a warm I$ fell from 2.72 to 2.47. `M4_SCHED` now keeps only the entries granted in a load's shadow (`rk`); the others leave at 2, and the IPC is back.

## The miss handlers and the L2: `M4_CPU` and `wb` (S2.2, 2026-12-19)

`./build_core.sh cpu` builds the same `tb_core.cpp` on the top `M4_CPU` (the core, `M4_IMISS`, `M4_DMISS`, `M4_L2`) into `obj/cpu/VM4_CPU`. `L2=<bytes>` and `L2W=<ways>` change the L2's size. The build on `M4_CORE` alone stays; `run_core.sh` and `mutate_core.py` use it.

- **The memory's model** (`Axi`): AXI4, 64 bits, bursts of 8 words.
  - Ready at random. The first word comes 0 to n cycles late (`-mwait n`, 40 by default; 0: no wait at all), with gaps between the words. A write reaches the memory only with its answer.
  - It checks that a burst is 8 words from the line's base, where `wlast` is, and that no line is read while it is being written out.
- **`wb` programs**: 40 lines, 4 KB apart, in each of 4 sets of the D$. They share a set of a small L2 too, so lines, dirty or not, are evicted all the time.
  - Loads and stores through pointers from a table and through indices made from loaded values, lines copied, lines filled by stores alone, one store a line over many lines, branches on loaded data with memory µops behind them.
  - At the end every word of the 160 lines is read: the lock-step finds a word lost or mixed up by a write out.
- **`-v`** prints the L2's requests, misses and dirty victims, and the lines read from and written to the memory.

`./run_cpu.sh`: **all 3,600 runs PASS** (6 kinds of 50 programs, seeds 1 to 3, `-mwait 40` and `0`, an L2 of 512 KB and of 16 KB). IPC from the first commit:

| Kind | Instructions | 512 KB, `-mwait 40` | 512 KB, `-mwait 0` | 16 KB, `-mwait 40` | 16 KB, `-mwait 0` |
|---|---|---|---|---|---|
| `alu` | 98,835 | 0.378 | 0.713 | 0.366 | 0.713 |
| `chain` | 267,486 | 0.382 | 0.720 | 0.376 | 0.720 |
| `br` | 649,848 | 0.725 | 0.803 | 0.723 | 0.803 |
| `x0` | 200,202 | 0.319 | 0.345 | 0.316 | 0.345 |
| `mem` | 272,415 | 0.182 | 0.335 | 0.183 | 0.335 |
| `wb` | 530,463 | 0.185 | 0.252 | 0.155 | 0.239 |

`alu` and `chain` are straight-line programs: every line of instructions misses in the L2 too.

Two unit benches (both `./run.sh [seed [cycles]]`):

- `SIM/M4_UNIT/M4_L2`: the three ports ask at random, checked against a reference memory. It is reset once half way (old tags must not hit), and the last 2 lines used in a set must not be evicted.
- `SIM/M4_UNIT/M4_DMISS`: the bench is the core, the D$'s arrays and the L2. Half of the stores go to lines in the D$, so they race with the eviction of their line. The L2 sometimes takes a dirty line at once.

`./mutate_cpu.py`: **40 of 40 detected**, in the L2, the D$'s and the I$'s miss handlers and the stores' drain. The programs do not find 5 of them; the unit benches do (`[the unit bench]` in `results/mutate_cpu.txt`). What is left out is in the script's header. `./mutate_core.py`: 128 of 128. Both use `s1/work`: do not run them beside `run_core.sh` or `run_cpu.sh`.

## Atomics, uncached accesses, fence.i: `at`, `uc`, `fi` (S2.3, 2026-12-20)

These run on `M4_CPU` only (`run_cpu.sh`). `run_core.sh` leaves them out: `M4_CORE` alone has nothing that answers an atomic.

- **`at` programs**: `wb`'s lines, with AMOs (word and double, some into x0) beside loads and stores of the same words; LR / SC pairs, an SC to another address, two SCs after one LR; cbo.zero; fences; locks; atomics behind branches on an atomic's result or on loaded data. Every word is read at the end.
- **`uc` programs**: a device at `0x1100_0000` (x25) with loads and stores of every size: in runs, behind mispredicted branches, with an older load's address late so that younger loads ask first, among cached accesses, atomics and fences. Characters go to `tohost`, which is polled.
- **`fi` programs**: an instruction in one of 12 functions, or just behind the fence.i, is stored over (an ALU instruction, a jump or a branch), then fence.i, then it runs.
- **The device's model** (`Uc` in `tb_core.cpp`):
  - Each read gives a new random value, 0 to n / 2 cycles late. The reference takes the core's value.
  - What reaches the device must be what commits, in order: the kind, the size, the data, a store's address. A load done twice, too early or on a wrong path is seen. The register's sign extension is checked here, since the reference takes it from the core.
  - `tohost`'s line is not cached in simulation (`sim_uc_line`), so a program that polls it sees HTIF's answer.
- **`-v`** also prints the reads and writes of the device.

`./run_cpu.sh` (now 6 settings at a time): **all 5,400 runs PASS** (9 kinds). S2.2's 6 kinds take the same cycles. IPC from the first commit of the new ones:

| Kind | Instructions | 512 KB, `-mwait 40` | 512 KB, `-mwait 0` | 16 KB, `-mwait 40` | 16 KB, `-mwait 0` |
|---|---|---|---|---|---|
| `at` | 637,428 | 0.142 | 0.170 | 0.128 | 0.166 |
| `uc` | 642,103 | 0.103 | 0.158 | 0.098 | 0.157 |
| `fi` | 1,277,460 | 0.093 | 0.098 | 0.091 | 0.098 |

`uc` polls `tohost`, so its instruction count depends on the timing (641,991 with `-mwait 40`).

`SIM/M4_UNIT/M4_DMISS` now also asks for atomics, cbo.zero, device stores and fence.i's walk, beside the loads' misses. One of its 3 sets is always the last one, where the walk ends.

`./mutate_cpu.py`: **98 of 98 detected** (58 new). They cover the atomics, the device's stores and loads, the walk, the I$'s invalidation, the serial unit and the decoder's groups. The first run left 5: one changed no value and was replaced, and 4 showed holes in the benches, now closed (the sign extension of a device's load, the last set of the walk twice, an SC to the word beside the LR's).

## Performance and riscv-arch-test (S2.4, 2026-12-20)

- **CoreMark** (`cm/run_cm.sh`): the ELFs of mmRISC-3's traces on `M4_CPU`. There are no CSRs yet, so `nocsr.py` turns the CSR instructions into `li rd, 0`. The result is **5.600 CoreMark/MHz** (`-O2`); `Plan/P1.md` 8.11 has the steps.
- **New options of `tb_core`**:
  - `-from symbol -to symbol`: the cycles between the two. With `-iter n` also CoreMark/MHz.
  - `-console`: HTIF's characters printed as they come. `-progress n`: a line every n cycles. `-nols`: without Spike's comparison (P1 S3.5, for `SIM/LINUX`).
  - `-bypc file`: writes, for each pc, the cycles spent waiting for that instruction to commit.
- **`cm/mb`**: reads in order, a copy, writes in order, pointers followed, reads at random, long straight code. It prints the cycles of the first pass (from memory) and the second (from the L2).
- **riscv-arch-test** (`arch/run_arch.sh`): **all 230 tests PASS** (since S3.1: I, M, Zmmul, Zaamo, Zalrsc, Zca, Zcb, Zba, Zbb, Zbc, Zbs, Zicond, Zicboz, Zifencei, Zimop, Zcmop).
  - The suite is in `~/RISCV/riscv-arch-test` (`ARCH=` for another place), built for a core without CSRs.
  - The suite's own check is not used: every instruction is compared with Spike.
  - The assembler in `/opt/riscv` (2.43) fills the alignment gaps with zeros, so xPack's GCC 15.2 builds the tests (`CC=` for another one).
- **`M4_CORE` alone**: the bench fills one D$ line at a time and gives `dm_take` as it starts. Several misses at once are tested on `M4_CPU`.

**All 1,500 runs** of `./run_core.sh` and **all 5,400 runs** of `./run_cpu.sh` PASS. The cycles differ from S2.3's (`results/`).

`fi` has one new pattern: a line fetched ahead, still in `M4_IMISS`'s buffer, is stored over, then comes fence.i, then the line runs.

**Bug injection**: `mutate_core.py` **164 of 164 detected**, `mutate_cpu.py` **129 of 129 detected** (after the changes that followed Vivado run 20). What was left out, and why, is at the top of each script.

- Both scripts take numbers to run only those mutations (for example `./mutate_cpu.py 98 99`).
- `mutate_cpu.py` has a new kind, `MB`: mutations that only cost time, found by the cycles of each `cm/mb` program (run `cm/mb/run_mb.sh` first). `CM` does the same with CoreMark (run `cm/run_cm.sh` first).
- `mutate_core.py` also tries the mutations of the scheduler, the ROB and `M4_LDP` that the programs do not find on their unit benches.

## The privileged part: `priv` (S3.1, 2026-12-21)

- **`priv/build.sh`** builds riscv-tests' -p- programs (156) and the random ones; **`priv/run_priv.sh [n]`** runs them on `M4_CPU` (`results/priv.txt`).
- **`priv/gen_sy.py`**: random programs in M, S and U: CSRs (with and without the right), ecall, ebreak, illegal and reserved words, misaligned accesses, atomics, fences, wfi, mret and sret out of place, device accesses, all of these on wrong paths too. Two handlers, M's and S's, read the trap's CSRs and go on.
- **`tb_core -irq n`**: raises one of the four interrupt lines every n cycles or so, in every other 4,096 cycles, and drops them at random; one in four is up for 1 to 3 cycles only. Every fourth program is mostly device accesses. Without the pauses a program with more interrupts than its handler can take would not end. The DUT decides when an interrupt is taken and Spike follows.
- **Result**: 906 runs, all PASS: 153 -p- programs twice, 50 random programs with 3 seeds, 2 rates of interrupts (40, 300) and 2 memories. 637,811 traps, of them 235,988 interrupts. Left out: `rv64mi-p-breakpoint` (S3.4). Since S3.2 `rv64si-p-dirty` and `rv64si-p-icache-alias` run too: 910 runs, all PASS.
- **Bug injection** (`priv/mutate_sys.py`, the wiring; `M4_SYS` itself has its own in `SIM/M4_UNIT/M4_SYS`): **43 of 43 detected**.
- The reference's ISA has Zcb, Zimop and Zcmop now, and no F and D (until S4).
- `mutate_core.py` now tries a missed mutation with another seed and one more `mem` program, and on the decoder's own bench: after the changes for Vivado run 17 four had been missed.

## Virtual memory: `vm` (S3.2, 2026-12-24)

- **`vm/build.sh`** builds the programs and **`vm/run_vm.sh [n]`** runs them on `M4_CPU` (`results/vm.txt`). Run `./run_cpu.sh` first (it builds the benches `cpu` and `cpu16`).
  - riscv-tests' -v-, 131 (a small kernel maps a page at each fault and takes pages away again)
  - `vm/dir`: mmRISC-3's `vm.S` (the data side; its PMP part was left out until S3.3) and `vmx.S` (fetch), and the new `vma.S` (the order of the exceptions of stores and atomics, addresses that are not canonical, stores to more pages than the DTLB has, a store whose page is not known yet beside loads and atomics, stores that fault on a wrong path)
  - the 56 programs for Sv39 of riscv-arch-test's Sv, Svade and Svbare (`vm/act` is mmRISC-3's configuration without F and D)
- **`vm/gen_vm.py`**: random programs in M (with and without MPRV), S and U. A window of 48 pages is mapped with any permission to any physical page (synonyms too). The programs change the tables, switch `satp`, make pages of their own code invalid, and have instructions across two pages and jumps over 36 pages. They avoid everything whose result depends on how long a TLB keeps an entry.
- **Result**: 1,580 runs, all PASS.
- **Bug injection** (`vm/mutate_vm.py`): **80 of 80 detected** (`results/mutate_vm.txt`). Six were missed at first; `vma.S` now has their cases. Numbers as arguments run only those mutations. After S3.2 `mutate_core.py` has 173 mutations, `mutate_cpu.py` 128 (one of the ITLB's moved to `mutate_vm.py`) and `mutate_sys.py` 43, all detected. The changes of two paths after that (`Plan/P1.md` 8.25) added one mutation each to `mutate_vm.py` and `mutate_core.py`, both detected (81 and 174 now). `Plan/P1.md` 8.27 added two for the ITLB (83).
- `tb_core -v` also prints the exceptions by cause, the L2 TLB's misses and the entries of the tables read.
- A change in the checker: when an interrupt comes just before an instruction whose fetch faulted, the word is not compared.

## PMP, access faults, CLINT / PLIC, PMU: `plat` (S3.3, 2026-12-24)

- **`plat/build.sh`** builds the programs and **`plat/run_plat.sh [n]`** runs them on `M4_CPU` (`results/plat.txt`). Run `./run_cpu.sh` first (it builds the benches `cpu` and `cpu16`).
  - riscv-arch-test's PMP, 76 programs (configured for a grain of 4 KB)
  - `plat/dir`: `pmpx.S` (PMP at a page's edge, locks for M mode), `acc.S` (the memory map's access faults: without translation, by Sv39, with a table outside the memory), `pmu.S` (the events, `mcounteren`, Smcntrpmf, LCOFI), `irq.S` (CLINT, PLIC, WFI, `time`, Sstc)
  - 60 random ones: `vm/gen_vm.py <seed> <n> pmp`, which change the translation and the PMP at the same time
- **Result**: 1,632 runs, all PASS.
- **Bug injection** (`plat/mutate_plat.py`): 59 of 59 detected. Eight were missed at first; `pmpx.S`, `acc.S` and `pmu.S` now have their cases.
- The other bug injections on S3.3's RTL: `mutate_sys.py` 43/43, `mutate_vm.py` 81/81, `mutate_cpu.py` 128/128 (number 59 run again alone), `mutate_core.py` 174/174 (`Plan/P1.md` 8.26).
- Changes in the bench: the CLINT and the PLIC do not show on the port outside. A 32-bit store to 0x1100_0000 drives the PLIC's sources (bit s is source s). Spike's PMP has the grain of 4 KB too.
- The PMP part of `vm.S`, left out in S3.2, is back.

## Debug and the triggers: `dbg` (S3.4, 2026-12-26)

- **`dbg/build.sh`** builds the programs and **`dbg/run_dbg.sh [n]`** runs them on `M4_CPU` (`results/dbg.txt`). Before it: `./run_cpu.sh`, and the `build.sh` of `priv`, `plat` and `vm`.
  - Without a debugger: `dbg/dir`'s `trig.S` (the triggers: M and S mode, `lr`, `sc`, AMOs, `cbo.zero`, `tcontrol`, hit) and `ebrk.S`, and riscv-tests' `rv64mi-p-breakpoint`
  - With a debugger (`tb_core -dbg <interval> -dbgf <features>`, the model is `dbgmodel.h`): the two above, `wfi.S` (halts and steps in a WFI), `sq.S` (halts among stores that miss), 5 directed programs of `plat` and `vm`, riscv-tests' mi / si / ua / ui, and n random programs (default 15) of `priv`, `plat` and `vm` each
- **The debugger's model** halts the core every 60 to 1,500 cycles, reads and writes registers and memory, puts them back, and resumes or steps 1 to 3 instructions. It also uses halts by `ebreak`, triggers of its own, and the halt right after the reset. The program must do what it does without a debugger.
- **Result**: 416 runs, all PASS.
- **Bug injection** (`dbg/mutate_dbg.py`): 17 of the first 60 were missed. One (the line of debug mode's instruction buffer) was taken off the list, the tests got cases for the others: now **59 of 59 detected** (`results/mutate_dbg.txt`). Three need a software breakpoint or a trigger of the program's own and are checked with `SIM/OCD/run_ocd.sh`.
- **`SIM/OCD/run_ocd.sh`** connects the real OpenOCD by JTAG (remote_bitbang) to `DBG_TOP` + `M4_CPU`: 61 checks of registers, memory, steps, breakpoints, watchpoints, memory while the core runs, the program's own triggers, and `reset halt`. PASS with authentication off and on (`SIM/OCD/results.txt`).
- The other bug injections on S3.4's RTL: `mutate_plat.py` 59/59, `mutate_vm.py` 83/83, `mutate_sys.py` 43/43, `mutate_cpu.py` 128/128, `mutate_core.py` 174/174, `M4_UNIT/M4_SYS/mutate.py` 54/54.
- **A long bug injection can be stopped** (`part.py`): `PART=obj/part_cpu.txt ./mutate_cpu.py` keeps every result, and the same command goes on where it was; if the script or the RTL has changed, from the beginning. `mutate_core.py` likewise.
- `rv64mi-p-breakpoint` is in `priv` now too.

## The cache misses Linux showed (2026-12-27, `Plan/P1.md` 8.30)

- **The I$'s index bits above the page** are `M4_PKG`'s `IXB`. `tb_core.cpp` has the same constant: change both.
- **`fi`**: the last function now sits in the I$'s last set, where fence.i's walk ends.
- **`M4_UNIT/M4_DECODE`**: fences with random `pred` and `succ`. Without I and O bits they must come out as a no-op of the ALU's.
- **`M4_UNIT/M4_DMISS`**: the line of a `cbo.zero` that misses must not be read from the L2, and its zeros are checked.
- **The suites on this RTL**: `run_cpu` 5,400, `run_core` 1,500, `priv` 912, `vm` 1,580, `plat` 1,632, `dbg` 416 runs, no failure. Run `dbg` alone: it uses the programs of `priv`, `vm` and `plat`, and fails while they are being built.
- **Six unit benches printed FAIL but returned exit code 0** (`M4_DECODE`, `M4_FETCH`, `M4_VLANE`, `M4_SCHED`, `M4_EXU`, `M4_X0`'s bench; `M4_X0`'s `run.sh` read the text and was right). The bug injection reads the exit code, so two mutations of the fence counted as missed. The benches now end with `$fatal`, and all six pass on the design.
- **Bug injection**: `mutate_cpu.py` **140 of 140** (12 new: `cbo.zero` 8, the I$'s index 2, the fence 2), `mutate_core.py` 174/174, `mutate_sys.py` 43/43, `mutate_plat.py` 59/59, `mutate_vm.py` 83/83, `mutate_dbg.py` 59/59. Numbers 138 and 139 of `mutate_cpu.py` (the exit code above) and 71 of `mutate_vm.py` (its text no longer matched the RTL) were run again alone after the correction, and their lines in `results/` replaced.

## Floating point: `fp` (S4.2, 2026-12-27, `Plan/P1.md` 8.32)

- **`fp/build.sh [n]`** builds the programs and **`fp/run_fp.sh [n]`** runs them on `M4_CPU` (`results/fp.txt`). Before it: `./build_core.sh cpu`.
  - riscv-tests' 34 programs of `rv64uf`, `ud` and `uzfh`
  - n random programs of each kind from `fp/gen_fp.py` (default 100): `fp` has FP operations, loads, stores and conversions; `fx` adds traps, interrupts, `FS` off and reserved rounding modes
- **`fp/kern/run_kern.sh`**: cycles and IPC of 8 FP loops (`results/kern.txt`).
- **Result**: 1,268 runs, all PASS.
- **Bug injection** (`fp/mutate_fp.py`): **74 of 74** (`results/mutate_fp.txt`). 3 were missed at first and are detected with the instructions added to `gen_fp.py`; 6 that change no result were taken off, with the reasons at the head of the script.
- **The reference's ISA** has F, D, Zfh and Zfa now. An FP load from a device takes the DUT's value, like an integer one; only its NaN boxing is checked.
- **`arch/run_arch.sh`** has F, D, Zfh, Zfhmin, Zfa and Zcd too: 614 tests in all, all PASS.
- **`vm`** has the `-v-` forms of riscv-tests' FP programs, and FP loads and stores in its random programs. `priv`'s -p- programs are built with F and D (`rv64mi-p-csr`, built without F, fails on a core whose `misa` has it).
- **The existing suites on this RTL**: `run_cpu` 5,400, `run_core` 1,500, `priv` 912, `vm` 1,648, `plat` 1,632, `dbg` 416 runs, no failure.
- **The existing bug injections**: `mutate_core.py` 174/174, `mutate_cpu.py` 140/140, `mutate_vm.py` 83/83, `mutate_plat.py` 59/59, `mutate_dbg.py` 59/59, `mutate_sys.py` 43/43. Number 19 of `mutate_vm.py` and 31 of `mutate_plat.py` were missed at first; directed tests for them were added to `vm/dir/vma.S` and `plat/dir/pmpx.S`, only these two were run again, and their lines in `results/` replaced.
- **`standin`**: the PMP grain of the Spike that stands in for the core is now the core's (`rv64mi-p-pmpaddr` failed).

## S4.3 (2026-12-27, `Plan/P1.md` 8.33)

- **`dbg`**: the debugger's model (`dbgmodel.h`) reads and writes the FP registers too, and checks for the error when `FS` is Off. With the FP programs added: 522 runs, all PASS. It needs `fp/build.sh` before it as well.
- **`SIM/OCD/run_ocd.sh`**: 69 checks, with FP registers read and written and an FP instruction stepped. PASS with authentication off and on. The expected `misa` has F and D now (the test was not run in S4.2 and had the old value).
- **`fp/dir/ifmiss.S`** (new): hands the value of a load that missed straight to FP. Added because number 50 of `mutate_fp.py` was missed (random programs had hit it by chance). `run_fp.sh`: 1,272 runs, all PASS.
- **The other tests**: `run_cpu` 5,400, `run_core` 1,500, `priv` 912, `vm` 1,648, `plat` 1,632, arch-test's 614, the unit benches, standin: no failure.
- **Bug injection**: `mutate_dbg` 65, `mutate_fp` 74, `mutate_core` 174, `mutate_cpu` 140, `mutate_vm` 83, `mutate_plat` 59 and `mutate_sys` 43: all 638 detected. 31 and 32 of `mutate_vm.py` were missed at first: the part of `vm/dir/vma.S` written for them had a wrong address. It is corrected, and all were run again.

## The integer register file split (2026-12-30, `Plan/P1.md` 8.38)

- **`fp/dir/regbank.S`** (new): all of x1 to x31 in one bank. `run_fp.sh` has 1,276 runs now.
- **`mutate_core.py`** has 192 items: 15 for the banks and 3 for `czero`'s zero test are new. Items of `M4_RENAME` and `M4_EXU` that the programs miss go on to the unit bench.
- **`M4_UNIT/M4_EXU`**: random initial values, and x1 to x31 checked after a reset. It takes `OBJ` and `M4_RTL` too.
- **Do not run `vm/run_vm.sh` and `vm/mutate_vm.py` at the same time.** `build.sh` removes `vm/work` and makes it again, so the other's programs are gone and count as failures (467 runs on 2026-12-30).
- The regression's and the bug injection's results are in `Plan/P1.md` 8.38.

## Vectors: `vec` (P2 V1.3, 2026-12-30, `Plan/P2.md` 8.3)

- **`vec/build.sh [n]`** builds the programs and **`vec/run_vec.sh [n]`** runs them on `M4_CPU` (`results/vec.txt`). Before it: `./build_core.sh cpu`.
  - n random programs of each kind from `vec/gen_v.py` (default 100): `vi` has `vset*`, integer operations, compares, masks and `vmv.x.s`; `vx` adds traps, interrupts, VS off, illegal instructions and `vtype`s, and the CSRs
  - Some runs have a debugger that halts the hart about every 300 cycles. Those with a halt every 100 take about 20 s each, so only the first 10 programs of each kind have them
  - `vec/dir/*.S`, written by hand: `xsdrop` (a dropped `vmv.x.s`), `vsill` (VS, SD, illegal compares, `mtval`), `avlmiss` (an AVL from a load that missed)
- **What is compared**: `vl`, `vtype` and so on through CSR reads; the 32 vector registers all together, when the vector unit is empty and the number of instructions equals Spike's.
- **`NVL=<n> ./build_core.sh cpu`**: the number of lanes (default 2; 0: no vectors).
- **Bug injection** (`vec/mutate_vec.py`): **59 of 59 detected**. 6 were missed at first. 5 are detected with directed programs (`vec/dir`): the value of a dropped `vmv.x.s` that wakes another µop, a compare's destination inside `vs1`, VS dirty and SD, `mtval` of an older illegal instruction. The other one changed nothing in the behaviour and was replaced; with a program for a `vsetvli` whose AVL comes from a load that missed, it is detected too. None of them was an error in the RTL.
- 16 injections of the other scripts no longer applied, their text in the RTL having changed, and were corrected (`mutate_core.py` 7, `fp/mutate_fp.py` 3, `priv/mutate_sys.py` 3, `M4_UNIT/M4_SYS/mutate.py` 3). Run again, all 16 are detected. `M4_SYS`'s has 3 new ones, for the vector CSRs and `vsetvl`.

### Loads and stores (P2 V2, 2026-12-31, `Plan/P2.md` 8.4)

- **2 more kinds in `gen_v.py`**: `vm`, scalar and vector loads and stores on the same places; `vp`, the same under Sv39 and the PMP, with page faults. `KIND=mp vec/run_vec.sh` runs these two only.
- When a vector load or store traps, what Spike had written before (registers, `vstart`, memory) is put back before the comparison.
- **New in `vec/dir`**: `nols_dev` (devices are access faults; Spike lets them through, so it judges by itself, not compared), `smc` (runs instructions written by a vector store), `twocause` (faults in 2 pages), `masklook` (mispredictions while the elements are looked at one by one), `vlslegal1` to `3` (legal or not, under every `vtype`; `vlslegal.inc`), `vsorder` (the order of scalars and vectors, evictions in the L2)
- **Bug injection `vec/mutate_vls.py`** (an L2 of 16 KB; `results/mutate_vls.txt`). Do not run it together with `vec/run_vec.sh` or `vec/mutate_vec.py`: each of them makes `vec/work` again.
- `+vmem` prints what the vector unit's memory side does.

### The rest of the integer instructions (P2 V3, 2027-01-01, `Plan/P2.md` 8.6, 8.7)

- **`gen_v.py`**: the random programs have V3's instructions too (widening and narrowing, fixed point, reductions, permutations, masks, division).
- **A new kind `vl`** tries any encoding, with many registers that are not aligned and groups that overlap in part, and compares with Spike whether each is legal. `KIND=l vec/run_vec.sh` runs this kind only.
- **`arch/run_arch.sh Vx`**: riscv-arch-test's 831 tests of the vectors' integer instructions. The suite has no sources for them; its own generator makes them from its test plans in `arch/work/gen` (about 1.1 GB, not in git; used again the next time). About an hour. `J=` sets how many run at once.
- **Bug injection**: `vec/mutate_vec.py` 80 and `vec/mutate_vls.py` 83, all detected; `MJ=` sets how many run at once. The unit benches: `M4_UNIT/M4_VLANE` 92 and `M4_UNIT/M4_VU` 172 (`M4_VSEQ` and `M4_VPERM`), all detected.

### The rest of the loads and stores (P2 V4, 2027-01-01, `Plan/P2.md` 8.8)

- **2 more kinds in `gen_v.py`**: `ve`, strided, indexed and segment accesses and `vle<w>ff.v` among the others; `vf`, the same under Sv39 and the PMP, with page faults on the way and a restart from `vstart`. `vl` tries the loads' and stores' encodings too. `KIND=ef vec/run_vec.sh` runs these two only.
- When one that goes by elements traps (`velem` in `lockstep.cc`), Spike's state is not put back: the elements before the fault are done and `vstart` is its number. The other vector loads and stores are put back as before.
- **`vec/dir/velsflt.S`**: faults on the way in every kind, at every place around a boundary.
- `vec/dir/velslong.S`, `velsvs.S`: what random programs hardly find (`vill`, addresses not canonical, `mstatus.VS`, `vstart` after an illegal one and others).
- **`arch/run_arch.sh Vls`**: riscv-arch-test's 1,240 tests of the vector loads and stores, made by its generator like `Vx`. About 5 minutes.
- **Bug injection `vec/mutate_els.py`**: 76, all detected (results in `results/mutate_els.txt`). Not at the same time as the other scripts in `vec`.
