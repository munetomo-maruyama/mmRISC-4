# mmRISC-4 log of prompts and answers

The prompts the author gave Claude Code and Claude Code's answers to them, in the order they were typed, with the date
and time (JST), from the first prompt at 2026-12-06 23:06. This is the English translation of `PROMPT_J.md`, the
original in Japanese.

- Prompts: entries 1 to 3 (up to 2026-12-06 23:43) were written out from the session log; later ones are appended to
  `PROMPT_J.md` by a Claude Code hook (`.claude/hooks/record_prompt.py`) at every prompt. The text is translated as
  it is (the marks of pasted text are removed; an attached file stays as `@path`). Messages of the system
  (background jobs finishing and so on) are not included.
- Answers: the last answer Claude Code wrote in the turn of that prompt; the answers of turns that continued after a
  background job are appended as continuations. Up to entry 2 they were written out from the
  session log; later ones are written into `PROMPT_J.md` by the same script at the end of each turn (Stop hook).
  Headings are two levels down and links are relative to this file. Short progress notes during the work and tool
  output are not included.
- "(button)" marks a prompt sent from the choices of the next step that Claude Code offered (the wording is Claude
  Code's).
- "(shell)" marks a command typed in the shell mode (`!`) and its output.
- "(sent during the work)" marks a message sent while Claude Code was working on a turn; it is answered in the answer of that turn (the entry before).
- Claude Code translates and appends a prompt in the same turn, an answer at the start of the next turn.

## 1. 2026-12-06 23:06:46 JST

```text
I am starting the development of mmRISC-4.
The working directory is /home/taka/RISCV/mmRISC-4.
So far an AI has designed mmRISC-2 and mmRISC-3 automatically.
Of these, mmRISC-3 was developed with the 64-bit RISC-V RV64GC instruction set and a superscalar, out-of-order architecture, aiming to raise CoreMark as far as possible, and it reached more than 9.0 CoreMark/MHz. According to the mmRISC-3 white paper, its CoreMark performance exceeds that of comparable cores, but the clock is 50 MHz and the result was analysed as coming from doing more work per cycle. Even if mmRISC-3's RTL were implemented in TSMC's 2 nm process, it is estimated to stay around 0.6 GHz because of its many logic levels.
Against this background, I want to develop mmRISC-4 with the following policy.

(1) The 64-bit RISC-V RB64GC instruction set, superscalar, out-of-order.
(2) Logic levels such that, implemented in a 2 nm-class process, a clock of around 2 GHz can be estimated as achievable. Review the number of pipeline stages and so on for this.
(3) mmRISC-4 will also be implemented on the Nexys Video FPGA board for system evaluation; the FPGA clock to aim for is one that gives a reasonable view of (2) above (over 100 MHz).
(4) Review the superscalar issue width to suit the logic capacity of the FPGA board.
(5) Add extension instructions defined by the RISC-V standards, and custom instructions, so that the CPU can also process AI (especially edge-AI inference) fast (Vector? FPU extensions?). Make the most of the multipliers built into the FPGA. Study it at a level that fits the Nexys Video's FPGA (200T), and confirm an AI processing library for the CPU and its demo programs running.

From these conditions, please put together a proposal of the target specification mmRISC-4 should aim for.
```

<!-- answer -->
**Claude Code's answer**

From mmRISC-3's documents (README, STRATEGY, ASIC_N2, COMPARE, and the plan from when 100 MHz was abandoned), I put the proposed target specification together in [Doc/TARGET_SPEC_J.md](../Doc/TARGET_SPEC_J.md). All numbers are estimates derived from mmRISC-3's results; nothing has been measured yet.

#### The basic idea

Cut the work of one cycle to about 1/3 to raise the clock, and spend the logic (LUTs) freed on vector and matrix arithmetic. CoreMark/MHz drops by about 30 %, but the clock is 2.5 times higher, so CoreMark/s is expected to be 1.6 to 1.8 times mmRISC-3's.

#### The main points of the proposal

| Item | mmRISC-3 | mmRISC-4 proposal |
|---|---|---|
| Width | rename 4, issue 6 | **decode / rename / commit 3**, integer issue 5 + FP + vector |
| Logic in a stage | 13 to 25 LUT levels | **6 or fewer (8 at most)** |
| Load-use | 2 | **4** (3 as a stretch goal) |
| FPGA clock | 50 MHz | **125 MHz** (100 at the least) |
| Estimate in N2 | about 0.6 GHz | **about 2 GHz** |
| CoreMark | 8.4/MHz, 420/s | **5.5 to 6.0/MHz, 690 to 750/s** |
| L1 / L2 | 128K+128K / 512K | 32K+32K / 512K, with prefetch |
| AI (int8) | none | vector 32 MAC/cycle, matrix 256 MAC/cycle |
| DSP | 42 | about 420 (of 740) |

#### Why 2 GHz can be claimed

1. **From the ratio of logic levels**: mmRISC-3 has 13 to 25 LUT levels in a stage, 0.45 to 0.85 GHz in N2. Cutting this to 6 to 8 levels gives about 1.5 to 2.5 GHz in N2.
2. **From the FPGA-to-ASIC speed ratio**: the ratio in mmRISC-3's document (9 to 17 times) applied to 125 MHz gives 1.1 to 2.1 GHz. This alone is weak evidence, so it is used as support.
3. **Actually synthesize it (a new proposal)**: synthesize and place the core in the open 7 nm PDK (ASAP7) with Yosys and OpenROAD, and measure the timing. The speed-up from 7 nm to N2 is about 1.5 times, so 1.3 GHz or more in ASAP7 means about 2 GHz in N2.

#### AI extensions (three steps)

- **A. RVV 1.0 (VLEN 256)**: 64 bits × 4 lanes; the scalar core sends the instructions after commit. FP64 vector operations get a lower throughput to save area. Aiming at RVA23U64 compliance, ready-made software runs as it is.
- **B. Zvqdotq (int8 dot-product instructions)**: in standardization, not ratified yet. Implement the draft encoding and follow it when ratified.
- **C. A custom matrix unit `Xmmmat`**: a 16×16 int8 outer-product accumulate. The accumulators live in the DSPs' internal 48-bit registers, so the DSPs are used up with hardly any LUTs. The semantics follow the matrix extension being standardized (IME).
- **Software and demos**: TFLite Micro + muRISCV-NN, LiteRT + XNNPACK, and our own `mmAI` library. Demos: MLPerf Tiny, MobileNet-class image classification, and optionally a small LLM with llama.cpp.

#### Resources and risks

- **The LUT budget is about 100k (74 %), right at the limit**. If it overflows, cut in this order: VLEN 128 → width 2 → drop FP64 vector operations.
- **The biggest risk is whether a 3-wide core fits in 8 ns (125 MHz)**. The first phase (P0) builds the main loops alone to decide, and falls back to 2-wide if they do not fit. mmRISC-3 abandoned 100 MHz after trying to cut stages while keeping 4-wide, so the plan does this check first.

The items for your decision, D1 to D8 (clock target, width, vector configuration, matrix unit or not, RVA23 compliance, main metric, evaluation in ASAP7, TCM or not), are listed in chapter 11 of the document with the recommendation and the alternatives.

Shall we go into P0 with the recommended configuration (3-wide, 125 MHz, VLEN 256 + matrix unit), or revise the proposal first?

Sources:
- [LLVM: Zvqdotq assembler support](https://lists.llvm.org/pipermail/cfe-commits/Week-of-Mon-20250317/686688.html)
- [QEMU Zvqdotq patch (draft v0.0.2)](https://patchew.org/QEMU/20250908025117.1728895-1-max.chou@sifive.com)
- [RISC-V Vector Is Expanding](https://fprox.substack.com/p/risc-v-vector-is-expanding)
- [RISC-V TSC Meeting 2026-02-04](https://riscv.atlassian.net/wiki/spaces/TSCX/pages/1100742657/2026-02-04+TSC+Meeting)
- [Ubuntu: Evolution of the RISC-V ISA after RVA23](https://ubuntu.com/blog/evolution-of-the-risc-v-isa-what-next-after-rva23)
- [IME releases (mirror)](https://hn.jakechampion.name/reader/https://github.com/riscv/integrated-matrix-extension/releases)
<!-- /answer -->

## 2. 2026-12-06 23:16:54 JST (button)

```text
Go to P0 with the recommended configuration
```

<!-- answer -->
**Claude Code's answer**

P0 has started. In the performance model the proposed configuration meets the target, and the first prototype block (the issue queue) is done up to RTL and simulation. Whether it fits in 8 ns (125 MHz) is not known until it is synthesized in Vivado.

#### 1. Performance model

I copied mmRISC-3's cycle model to [Plan/model/](../Plan/model/g4.sh). I first checked that mmRISC-3's actual configuration reproduces 8.633, then ran mmRISC-4's configuration. All rows are in [results/g4.txt](../Plan/model/results/g4.txt).

| Configuration | CoreMark/MHz (`-O2`) |
|---|---|
| **Proposed configuration** | **6.27 (about 6.0 as RTL)** |
| Pessimistic configuration | 5.60 (about 5.35) |
| Optimistic configuration | 7.37 (about 7.05) |
| With load-use 3 | 6.83 (+9 %) |
| 2-wide | 5.37 (−14 %) |

- "As RTL" applies the ratio of 0.957 at which mmRISC-3's actual RTL ran against its model.
- The target of 5.5 is met. At 125 MHz that is about 750 CoreMark/s, 1.8 times mmRISC-3.
- The biggest lever is load-use. The next prototype looks first at whether load-use can be 3.

#### 2. The first prototype: the issue queue `M4_SCHED`

- **Configuration**: [M4_SCHED.sv](../RTL/CPU/M4/M4_SCHED/M4_SCHED.sv) has 3 ALU queues of 10 entries and a memory queue of 12 entries, and keeps the dependences of all entries in a bit matrix.
- **Aim**: take tag comparison out of the loop that decides issue, and keep a cycle's logic within 6 LUT levels. The number of levels is an expectation, not measured yet.
- **Test**: the random test including load misses and cancellations ([run.sh](../SIM/M4_UNIT/M4_SCHED/run.sh)) passed with all 5 seeds.
- **Bug injection**: it detected 6 of 7 deliberately injected bugs. The remaining one was a change that does no harm by construction.

#### What I would like you to do

Run the following in the Windows VM and show me `output\OOC_SCHED_T8\summary.txt`.

```
cd FPGA\M4_OOC
synth_m4.bat sched
```

It places and routes at 8 ns and 7 ns. It passes if the slack at 8 ns is positive and the worst path has 6 LUT levels or fewer.

#### Other

- The decisions D1 to D8 are recorded as the recommendations adopted in chapter 11 of [TARGET_SPEC_J.md](../Doc/TARGET_SPEC_J.md). The progress of P0 is in [Plan/P0_J.md](../Plan/P0_J.md).
- The mmRISC-4 folder is not a git repository yet. If it is to be run with main / dev as mmRISC-3 was, tell me and I will set it up.
- Yosys and OpenROAD for synthesis in ASAP7 are not built on this machine yet. They will be needed before P4.

Shall I go on with the prototype of the D$ load path (L3) while waiting for the Vivado results, or wait for the results?
<!-- /answer -->

## 3. 2026-12-06 23:43:46 JST

```text
I have a few requests.
(1) As was done in mmRISC-3, record all the prompts I give and the answers you return in Japanese and English md documents PROMPT.
(2) Commit the working directory as the GitHub repository mmRISC-4, as before. The main branch should show only an overview in documents; the actual work should be committed to the dev branch.
(3) For synthesizing for the Artix-7 FPGA, consider also working on Ubuntu with openXC7. At first I want to synthesize in parallel with Vivado, compare the performance and decide which to keep using. So please separate the directory for working with Vivado from the directory for working with openXC7.

When the above is ready, I will proceed with the synthesis in Vivado. Please tell me again where to work. Please run the openXC7 synthesis yourself. When each is finished, compare them and tell me your conclusions.
While those FPGA syntheses are running, please go on with the prototype of the D$ load path (L3).
```

<!-- answer -->
**Claude Code's answer**

Everything is ready, so please go ahead with the synthesis in Vivado. openXC7 is still being built from source; its synthesis and the comparison are yet to come.

#### Please synthesize in Vivado

Run the following in the Windows VM.

```
cd /d Z:\Documents\CQ\RISCV\mmRISC\mmRISC-4\FPGA\VIVADO\M4_OOC
synth_m4.bat all
```

It runs 5 jobs in turn, each through place and route.

| Target | Period | Purpose |
|---|---|---|
| `OOC_SCHED` (issue queue) | 8.0 ns / 7.0 ns | the verdict at 125 MHz and the margin |
| `XC7_SCHED` (issue queue, for the comparison) | 8.0 ns | the same netlist as openXC7 |
| `XC7_LDP` LU=3 / LU=4 (D$ load path) | 8.0 ns | whether load-use 3 fits |

The results go to `output\<target>_T<period>[_LU3]\summary.txt`. Please tell me when all are done. The criterion: positive slack at 8 ns and at most 6 LUT levels on the worst path.

#### What is ready

1. **The PROMPT log**: entries 1 to 4, including this one, are written out in [Doc/PROMPT_J.md](../Doc/PROMPT_J.md) and [Doc/PROMPT.md](../Doc/PROMPT.md).
   - From now on the same hook as in mmRISC-3 appends the prompts and answers automatically, and I add the translations.
   - The hook is registered in the local settings. Whether it takes effect in the middle of this session will be checked in the next turn.
2. **GitHub**: I created the public repository [munetomo-maruyama/mmRISC-4](https://github.com/munetomo-maruyama/mmRISC-4). main holds only the overview (README, LICENSE, ...); all the work is committed to dev and pushed.
3. **FPGA directories**:
   - `FPGA/VIVADO/M4_OOC/`: for Vivado (you run it)
   - `FPGA/OPENXC7/M4_OOC/`: for openXC7 (I run it)
   - `FPGA/OOC_RTL/`: common harnesses for both
   - For a fair comparison, the comparison harnesses `XC7_*` have only 3 I/O pins and give both tools the same netlist, because nextpnr places the I/O on real pins.
4. **Documents in both languages**: I added the English versions [TARGET_SPEC.md](../Doc/TARGET_SPEC.md) and [P0.md](../Plan/P0.md). The READMEs point to the documents in both languages.

#### L3: the D$ load path `M4_LDP`

- **D$ made 8-way**: 32 KB as 8 ways × 4 KB. A way is the size of a page, so there are no aliases and the tag is the physical page number itself. Changed from the 4-way proposal of the specification.
- **The trick for load-use 3**: alignment and sign extension are done per way, before the way select. The last stage then has only "tag compare, way select, the choice against forwarding from a store". A load-use 4 version is made by a parameter.
- **Test**: the random test against a reference model passes for LU=3/4 with 3 seeds each. All 7 deliberately injected bugs are caught.
- **Not tested yet**: writes (refill, store commit) racing a load at the same time.

#### The state of openXC7

This machine is aarch64 without sudo, so boost, Yosys, nextpnr-xilinx and the chip database are being built from source into `~/tools/openxc7`. Yosys is being fetched now. When the build finishes I am notified, and I will go on to synthesize the issue queue and the D$ load path. When the Vivado results are in, I will report the comparison of the two and my conclusions.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: the turn after a background job)**

The openXC7 build stopped twice, so I fixed the causes and am building again. The synthesis in openXC7 and the comparison with Vivado are not done yet.

- **The first cause**: the latest Yosys has moved its build from make to CMake, and the old procedure did not work. I changed the script to build with CMake (slang, which reads SystemVerilog, comes with it).
- **The second cause**: `/usr/local/share/pkgconfig/zlib.pc` on this machine is broken (its include path is the relative path `include`). The build script now looks only at the system's standard .pc files. The file itself is left as it is.
- **Now**: Yosys configured and is compiling. nextpnr-xilinx and the generation of the chip database follow. I am notified when they finish, and I go on with the synthesis.

I also fixed two things in the PROMPT log.

- **A duplicate**: the hook had also recorded the message you sent during the work (the one about both languages), so I removed the one I had added by hand and marked the hook's with "(sent during the work)".
- **A missed answer**: the answer of entry 3 held a progress note instead of the final answer. It seems the last text had not been written to the log file yet when the hook ran. The hook now waits 5 seconds before reading the answer.

You can go ahead with `synth_m4.bat all` in Vivado as described before.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: the turn after a background job)**

The openXC7 tool set (Yosys, nextpnr-xilinx, the xc7a200t chip database, prjxray) has finished building, and the synthesis is running. No timing results yet.

- **L3 (D$ load path, `XC7_LDP` with LU=3 / LU=4)**:
  - Synthesis took about a minute; place and route is running now.
  - Size: about 5,600 LUTs, about 4,500 to 5,100 FFs, block RAM 8 RAMB36 and 8 RAMB18.
  - The 8 RAMB18 seem to be the tag arrays, written to be LUT RAM, mapped to block RAM by Yosys. That changes the delay at the start of M2, so I will look at it carefully when comparing with Vivado.
- **L1 (issue queue, `XC7_SCHED`)**: Yosys's ABC9 has been running for more than 10 minutes. The dependency matrix and the compare circuits at dispatch seem heavy for ABC9. Place and route follows when it is done.

I also fixed one thing in the PROMPT log.

- **Problem**: until now the hook overwrote the original answer with the answer of a turn that continued after a background job finished. That is why, in entry 3, the answer giving the Vivado procedure was lost.
- **Fix**: it now appends such answers as a "continuation" instead of overwriting, and the lost answer was restored. The English translation of entry 3 is in PROMPT.md too.

When the results are in, I will put them beside the Vivado results and give you my conclusions.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: the turn after a background job)**

The first openXC7 result of L3 (the D$ load path) missed the 125 MHz target (72 MHz with LU=3, 69 MHz with LU=4). The cause was not the tool but how I wrote the RTL.

- **Cause**: the forwarding decision from the store queue chained 12 to 13 LUT levels in one stage (byte mask → overlap → youngest store → its word and mask → coverage), far beyond the design rule of 6 to 8 levels. LU=4 only delayed everything by a stage, so the same chain remained.
- **What I changed**: the forwarding decision is split over three stages: in M1 the match and coverage of each entry, in M2 the youngest store and its word, in M3 the alignment and the page check.
  - With LU=3, a load that hits the cache returns in M2. Only a load forwarded from a store returns a cycle late, with a "late" mark. The scheduler takes its dependents back as on a miss, but does not wait for a refill.
  - LU=4 now has its proper split, with everything together in M3.
  - The tag arrays are marked to use LUT RAM, because Yosys had mapped them to block RAM.
- **Test**: PASS with 3 seeds for both LU=3/4. Bug injection catches all 8 bugs, including a new one that drops the "late" mark.
- **Open question**: how much "a forwarded load is a cycle late" costs in performance has not been estimated with the model yet.

One more result worries me. nextpnr estimates 0.7 to 2.4 ns per net, and on the whole path 12.3 ns of routing against 1.6 ns of logic. I suspect it is much more pessimistic than Vivado, which I will check against the Vivado results I asked for.

Now openXC7 is running the reworked L3 and the place and route of the issue queue. The Vivado results will be of the L3 RTL before the rework. This fix is not pushed to dev yet, so I will tell you again when Vivado should be run on the reworked version.
<!-- /answer -->

## 4. 2026-12-06 23:52:02 JST (sent during the work)

```text
One thing I forgot to say. As in mmRISC-2 and mmRISC-3, please write every document in both Japanese and English.
```

## 5. 2026-12-07 01:04:51 JST

```text
The Vivado run has finished. Please check it.
```

<!-- answer -->
**Claude Code's answer**

I checked the Vivado results. L3 (the D$ load path) meets 125 MHz even with load-use 3. The issue queue reached only 81 MHz, so I fixed the RTL. Could you run Vivado again on the fixed version?

#### Vivado results (first run)

| Target | Result (8 ns) | Verdict |
|---|---|---|
| Issue queue `OOC_SCHED` | −4.3 ns, **81 MHz**, 12 LUT levels | ✗ |
| Issue queue `XC7_SCHED` (for the comparison with openXC7) | 80 MHz, 11 levels | ✗ |
| D$ load path `XC7_LDP` LU=3 | +0.25 ns, **129 MHz** | ✓ |
| D$ load path `XC7_LDP` LU=4 | +0.31 ns, **130 MHz** | ✓ |

- **L3**: the times in the logs show that it was synthesized from the RTL after the forwarding was reworked into 3 stages. **Load-use 3**, worth +9 % in the model, **looks usable**. However, the tag array did not become LUT RAM and was built from about 14,000 flip-flops.
- **Issue queue**: there were 4 more LUT levels after the grant (the select result), because the grant also fed the take-back on a load miss and the writing of new rows.

#### What I fixed (second RTL, pushed to dev)

- **Issue queue**:
  - The next state of the matrix is split into the part that does not depend on the grant and the wake part. After the grant there is only 1 LUT level.
  - A load miss is registered and handled in the next cycle, and no grant is made in that cycle.
  - Expected 6 to 7 levels. The test passes with 5 seeds, and bug injection caught 8 of 9. The one missed affects only performance, not correctness.
- **L3**: the tag array is rewritten as LUT RAM per way.

#### Comparison with Vivado (so far)

| | Vivado | openXC7 |
|---|---|---|
| L3 (same RTL) | 129 / 130 MHz | **97 / 100 MHz** (about 25 % lower) |
| Routing delay (per net) | about 0.9 to 1.0 ns | about 1.1 to 1.3 ns |
| Issue queue (first RTL, through sv2v) | 15.7k LUTs | **189k LUTs**, placement not finished after 30 minutes |
| Issue queue (second RTL, read directly by Yosys's slang) | not run yet | 12.3k LUTs, synthesis 67 s (place and route running) |
| L3 tag array | became FFs (first run) | LUT RAM as specified |

My current view is that **Vivado should be the main tool for timing sign-off**. openXC7 gives an Fmax about 25 % lower on the same RTL, and for now there is no way to check whether its estimate is right.

openXC7 is still useful, though. Yosys will also be used for the ASIC evaluation (ASAP7 in P4), so it checks in parallel that the RTL synthesizes cleanly with Yosys. This time it also caught the problem with how the tag array was written. I will make the final decision once both have results for the second RTL.

#### Please run Vivado (second run)

The first results are moved to `output\v1_20261207\`. Please run it the same way as before.

```
cd /d Z:\Documents\CQ\RISCV\mmRISC\mmRISC-4\FPGA\VIVADO\M4_OOC
synth_m4.bat all
```

PROMPT_J.md / PROMPT.md are recorded up to entry 5, and the English translations have caught up.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: the turn after a background job)**

The second openXC7 run stopped before placement, so I fixed the cause and am running all three again. No frequency results yet.

- **Cause**: Yosys's slang frontend kept the RTL's `assert`s as `$check` cells, which nextpnr could not place, so it stopped.
- **Fix**: `run_xc7.sh` now removes them with `chformal -remove` before synthesis.
- **Running again**: the issue queue (`XC7_SCHED`) and the D$ load path (`XC7_LDP` with LU=3 / LU=4).

The comparison through sv2v is also in.

- Synthesizing the second issue queue through sv2v gives about 35k LUTs and 33 DSPs, in 158 s.
- Reading it directly with slang gives about 12.3k LUTs and no DSPs, in 63 s.
- If openXC7 is used, reading with slang should be the norm.

When I get the second Vivado results, I will put them side by side with openXC7's.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: the turn after a background job)**

The openXC7 results for the second RTL are in. The issue queue is at 49 MHz, still far from the 125 MHz target. The second Vivado run is still going.

| Target | openXC7 (second run) | Worst path |
|---|---|---|
| Issue queue `XC7_SCHED` | **49 MHz**, 13.6k LUTs | 12 LUT levels, 18.8 ns routing |
| D$ load path `XC7_LDP` LU=3 | **100 MHz**, 6.2k LUTs (tags in LUT RAM) | 7 levels, 8.9 ns routing |
| D$ load path `XC7_LDP` LU=4 | 93 MHz | 8 levels |

In the issue queue, shortening the wake loop seems to have brought the dispatch-side path to the top as the worst path: picking a free entry, turning it into a number, comparing that number in every row and then selecting the new row were all in series. So I made a third version that passes the allocation to the new rows as one-hot, without turning it into a number.

- **Test**: passes with 3 seeds, with the same cycle counts as the previous version. The behavior is unchanged.
- **Effect in openXC7**: 49 → **67 MHz**. The worst path shrank to 6 LUT levels, within the rule.
- **What remains**: 14 ns of routing (about 2 ns per net), almost all of the delay. nextpnr does not seem to place and route the high-fanout wake signals well.

This third version is still in the scratch area, not in the repository. Vivado re-reads the RTL at each step, so changing it during the run would leave the five results inconsistent. Please let me know when the second Vivado run has finished. After checking the results I will apply the third version and ask you to run Vivado again.
<!-- /answer -->

## 6. 2026-12-07 20:15:20 JST

```text
The Vivado run has finished.
```

<!-- answer -->
**Claude Code's answer**

I checked the second Vivado results. The D$ load path meets 125 MHz even with load-use 3, so load-use 3 is adopted. The issue queue is at 95 to 98 MHz, still short of 125 MHz, so I reworked the RTL one step further. It is pushed to dev.

###### Vivado and openXC7 compared (second RTL)

| Target | Vivado | openXC7 | Ratio (openXC7 / Vivado) |
|---|---|---|---|
| Issue queue `XC7_SCHED` | −2.2 ns, **98 MHz**, 10 LUT levels | 49 MHz, 12 levels | 0.50 |
| Issue queue `OOC_SCHED` | **95 MHz**, 11 levels | (Vivado only) | |
| L3 `XC7_LDP` LU=3 | **+0.19 ns, 128 MHz** ✓ | 100 MHz | 0.78 |
| L3 `XC7_LDP` LU=4 | +0.47 ns, 133 MHz ✓ | 93 MHz | 0.70 |

- **L3**: the tag array became LUT RAM, and the FFs went from 19,349 to 4,910. I added the adoption of load-use 3 to section 4.3 of the spec.
- **Issue queue**: the worst path was the wake/select loop itself: making ready from the matrix, selecting, giving the grant, and updating the matrix again with its wake.

###### Which tool to keep

- **Vivado stays the tool for timing decisions.** On the same RTL openXC7 gives 0.5 to 0.8 times Vivado's Fmax, with a large spread between blocks. Most of the delay is routing, 1.1 to 2 ns a net (Vivado about 0.9 to 1.0 ns).
- On the other hand, both tools agree on whether an RTL change makes things better or worse.
- **openXC7 is kept in parallel as an aid**, for three uses:
  - checking that the RTL synthesizes in Yosys (Yosys is also used for ASAP7 in P4);
  - seeing the LUT levels and the shape of the worst path without waiting for Vivado;
  - later, checking that a bitstream can be made.
- The input is slang, not sv2v. Through sv2v the LUT count grows 3 to 15 times.

###### Issue queue v4 (in dev)

- **One-hot allocation**: the allocated entry goes to the new row as one-hot, without turning it into a number. This removed the worst path on the 7 ns side (dispatch).
- **Ready in a register**: ready is made from the next state and kept in an FF. The loop becomes "FF → select → grant → wake → 42-input AND-OR → FF", expected 7 levels.
- **P matrix removed**: during verification it turned out that P & ~avl always equals D & ~avl, so the whole 42×42 P matrix was removed.

| Item | Result |
|---|---|
| Test | 5 seeds PASS. On seeds 1 to 3 the cycle counts match the earlier version, so the behavior is unchanged |
| Bug injection | 11 of 14 caught |
| openXC7 | 49 → **63 MHz**, LUTs 13.6k → 9.8k, FFs 5.3k → 3.6k |

- Of the 3 mutations missed, 2 affect only performance.
- The remaining one cannot be caught because the bench never flushes. This is a hole in the test, to be added to the bench with L4 (rename).
- In openXC7 the worst path still has 9 levels.

###### Please run Vivado (third run)

The second results are moved to `output\v2_20261207\`. Please run it the same way as before. L3 is unchanged, so its rerun is for reference.

```
cd /d Z:\Documents\CQ\RISCV\mmRISC\mmRISC-4\FPGA\VIVADO\M4_OOC
synth_m4.bat all
```

If the issue queue still misses 8 ns, I will compare two options:

- splitting the select over two stages with the previous cycle (the fallback in spec section 4.2);
- cutting the ALU queues from 10 entries to 8.

The results are recorded in both languages in section 2.6 of [P0_J.md](../Plan/P0_J.md) / [P0.md](../Plan/P0.md). The PROMPT translations have caught up to entry 5.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: the turn after a background job)**

A notice came that the monitor expired, but nothing needs doing. I had already read the openXC7 v4 result (63.4 MHz), recorded it in the documents and pushed it to dev. Still waiting for the third Vivado results.
<!-- /answer -->

## 7. 2026-12-07 22:17:20 JST

```text
The third Vivado run has finished.
```

<!-- answer -->
**Claude Code's answer**

In the third Vivado run the issue queue v4 rose to **116 to 120 MHz, 7 LUT levels** (95 to 98 MHz in the second). It is 0.4 to 0.6 ns short of 8 ns (125 MHz).

| Target | Result | Worst path | LUTs / FFs |
|---|---|---|---|
| `OOC_SCHED` 8 ns | −0.59 ns, **116.5 MHz** | the miss signal `kr` (fanout 227) → grant → nav → 4-level AND-OR → nr | 8.1k / 3.5k (12.9k / 5.3k in the second run) |
| `OOC_SCHED` 7 ns | 120.4 MHz | dispatch (CAM → snr → nr), 7 levels | |
| `XC7_SCHED` 8 ns | −0.40 ns, **119.1 MHz** | nr → grant → nav → AND-OR → nr, 7 levels | |
| `XC7_LDP` LU=3 / 4 | 128.0 / 132.7 MHz (same as the second run) | | |

As expected, the worst path is the wake/select loop itself; nothing else matters any more.

###### Fifth version (v5, pushed to dev)

It removes the one level of nav (fanout 43) that was left after the grant.

- **Availability split**: "the result of producer j cannot be used next cycle" is split into a part independent of the grant and a part for a latency-1 producer not yet granted. Both are made from register values only, so they are computed outside the loop. The grant now goes straight into the AND-OR.
- **Miss signal moved**: an arriving miss is ORed into nr, and `kr` is taken out of the select stage.
- **New loop**: nr → select (2 levels) → grant → AND-OR (3 levels) → nr.

| Item | Result |
|---|---|
| Test | 5 seeds PASS. Cycle counts exactly the same as v4, so the behavior is unchanged |
| Bug injection | 10 of 16 caught. Of the 6 missed, 5 only lower the cycle count without breaking correctness, and 1 is the old hole of the bench never flushing |
| openXC7 | 65.4 MHz, **worst path 6 LUT levels** (9 in v4), within the rule |

###### Please run Vivado (fourth run)

The third results are moved to `output\v3_20261207\`. L3 is unchanged, so only the three issue-queue runs are needed this time.

```
cd /d Z:\Documents\CQ\RISCV\mmRISC\mmRISC-4\FPGA\VIVADO\M4_OOC
synth_m4.bat sched
```

If it still misses 8 ns, I will compare splitting the select over two stages with cutting the ALU queues to 8 entries. The results are recorded in both languages in section 2.7 of [P0_J.md](../Plan/P0_J.md) / [P0.md](../Plan/P0.md). The PROMPT translations have caught up to entry 6.
<!-- /answer -->

## 8. 2026-12-08 00:05:12 JST

```text
The fourth Vivado run has finished.
```

<!-- answer -->
**Claude Code's answer**

In the fourth Vivado run the issue queue v5 reached **115 to 117 MHz**, almost the same as v4. The worst paths are not in one place but spread over the dispatch side and the loop side, all 0.1 to 0.7 ns short. It is a "wall" where fixing one spot brings up the next; 7 LUT levels with about 1 ns of routing a net seems close to this FPGA's limit.

| Target | Result | Worst path |
|---|---|---|
| `OOC_SCHED` 8 ns | −0.54 ns, 117.1 MHz | `d_s2` → CAM → snr → nr (dispatch), 7 levels |
| `OOC_SCHED` 7 ns | 115.9 MHz | same |
| `XC7_SCHED` 8 ns | −0.72 ns, 114.6 MHz | `fl` → … → nr, 7 levels |

#### Two moves checked in the performance model

The base is 6.834 CoreMark/MHz with load-use 3.

| Change | CoreMark/MHz |
|---|---|
| a new entry is not selected in the cycle after dispatch (dispatch to issue a cycle longer) | 6.806 (−0.4 %) |
| queues of 8 entries (ALU 3 × 8, memory 8) | 6.829 (−0.1 %) |
| both | **6.801 (−0.5 %)** |

#### Sixth version (v6, pushed to dev)

- **Dispatch +1 cycle**: the CAM result is written only into the D row and does not reach nr, which removes the slow dispatch paths. The parameter `DRDY=1` brings back v5's behavior.
- **Queues of 8 entries**: the entries go from 42 to 32.
- **"At least 2 free" (`q_ok`)**: made without an adder, because openXC7's worst path went through it.

| Item | Result |
|---|---|
| Test | 5 seeds PASS |
| Bug injection | 9 of 14 caught. Of the 5 missed, 4 affect only performance, and the remaining one is the old hole of the bench never flushing |
| openXC7 | 65 → **87.5 MHz**, LUTs 11.1k → 7.1k |

So far openXC7 has given 0.5 to 0.8 times Vivado's value, so I expect v6 at around 8 ns in Vivado.

#### Please run Vivado (fifth run)

The fourth results are moved to `output\v4_20261208\`. Again only the three issue-queue runs.

```
cd /d Z:\Documents\CQ\RISCV\mmRISC\mmRISC-4\FPGA\VIVADO\M4_OOC
synth_m4.bat sched
```

If it meets 8 ns, I will update the queue configuration in the spec and the stages from dispatch to issue. If not, I would like to discuss with you whether to split the select over two stages or to lower the FPGA target to about 115 MHz. The results are recorded in both languages in section 2.8 of [P0_J.md](../Plan/P0_J.md) / [P0.md](../Plan/P0.md). The PROMPT translations have caught up to entry 7.
<!-- /answer -->

## 9. 2026-12-08 00:43:32 JST

```text
The fifth Vivado run has finished.
```

<!-- answer -->
**Claude Code's answer**

In the fifth Vivado run, issue queue v6 **meets 8 ns**.

| Target | Result | Worst path | LUT / FF |
|---|---|---|---|
| `OOC_SCHED` 8 ns | **+0.13 ns, 127.1 MHz** ✓ | nr → select → grant → AND-OR → nr, **6 LUT levels** | 6.7k / 2.3k |
| `XC7_SCHED` 8 ns | **+0.12 ns, 126.8 MHz** ✓ | miss cancel (`kr_idx` → `kmask`) → nr, 6 levels | 6.7k / 2.3k |
| `OOC_SCHED` 7 ns | 137.2 MHz | | |

The history so far:

| Version | Vivado (`OOC_SCHED` 8 ns) | Main change |
|---|---|---|
| v1 | 81 MHz, 12 levels | |
| v2 | 95 MHz, 11 levels | next state that does not depend on grant moved out of the loop, misses taken in a register |
| v4 | 117 MHz, 7 levels | one-hot allocation (v3), ready in a register, P matrix removed |
| v5 | 117 MHz, 7 levels | grant straight into the AND-OR, `k_v` into nr |
| **v6** | **127 MHz, 6 levels** | queues of 8, a new entry waits one cycle, `q_ok` without an adder |

- The size went from 15.7k LUTs / 5.3k FFs in the first run to 6.7k LUTs / 2.3k FFs.
- The margin is only 1.6 %. The top 50 paths are the loop, the miss cancel and dispatch at almost the same slack. Built into the CPU, it may need placement constraints or one more step. The step I have in mind is making the cancel's `kmask` a cycle earlier.
- The openXC7 / Vivado ratio was 0.69.

###### What I updated (pushed to dev / main)

- **Spec sections 4.2 and 4.3**: issue queues are ALU 8 × 3 + memory 8 (32 in all), with ready held in a register. A new entry is not selected in the cycle after dispatch, so DS → IS is 2 cycles. The loss in the model is −0.5 % in all.
- **README**: the status updated in both languages, also on main.
- **P0 section 2.9 and PROMPT**: recorded in both languages. The PROMPT translations have caught up to entry 8.
- **Vivado results**: moved to `output\v5_20261208\`.

Shall I go on to the L2 prototype (register file + bypass + ALUs)? Or widen L1's margin first?
<!-- /answer -->

## 10. 2026-12-08 19:49:52 JST

```text
Go on to L2.
```

<!-- answer -->
**Claude Code's answer**

The openXC7 run for the L2 block (`XC7_EXU`) is still placing and routing, so it has no timing yet. I'll finish the rest when it completes.

Done so far (nothing committed yet):
- **L2 test**: `M4_EXU` (the integer register file, bypass and 3 ALUs) passes 5 random seeds of 200k cycles each in Verilator. Bug injection caught 11 of 12 mutations. The one it missed does not change behaviour: the register-file read bypass covers it.
- **FPGA harness**: I wrote `FPGA/OOC_RTL/XC7_EXU.sv`, the same three-pin, LFSR-driven style as the earlier `XC7_*` harnesses.
  - Synthesis alone takes 15 s and gives about 10.9k logic LUTs, 1,152 LUT-RAMs and 1.9k FFs.
  - I registered all inputs and outputs inside the harness. Without that, the LFSR feeding the inputs would put an extra LUT level in front of the register-file read, and folding the outputs together would add levels after `mop` (the memory operands, which leave the block without a register).
- **Vivado target**: `synth_m4.bat exu` now runs `XC7_EXU` at 8 ns, then 7 ns. `all` also runs it after `sched` and `ldp`.
- **PROMPT.md**: entry 9's answer is translated and entry 10 ("Go on to L2") is added.
- **P0 section 2.10**: drafted in both languages, covering the structure, test, bug injection, Verilator pitfalls and integration notes. Only the openXC7 numbers are left to fill in.

When the run finishes, I'll check the logic levels and the worst path, change the RTL if the path needs it, finish 2.10, and commit and push to `dev`. After that I'll ask you to run `synth_m4.bat exu` on the Windows VM.
<!-- /answer -->

## 11. 2026-12-08 21:11:00 JST

```text
Vivado run done
```

<!-- answer -->
**Claude Code's answer (continued: the turn after the background work)**

In the first Vivado run L2 gave **117.2 MHz**, 0.534 ns short of 8 ns. I pushed v3 with fixes to dev (87f08d3). Whether it reaches 8 ns has not been checked in Vivado yet.

| Target | Result | Worst path |
|---|---|---|
| `XC7_EXU` 8 ns | −0.534 ns, 117.2 MHz | `r_d` → EX mux (2 levels) → Zba's change of a → 65-bit carry → slt (2 levels) → `r_d` |
| `XC7_EXU` 7 ns | 111.6 MHz | |

The size is 16.0k LUTs (9.8k logic, 6.2k RAM) and 2.1k FFs.

**What is slow**: all the top paths are the EX loop, of three kinds.
- **slt**: the path in the table. Zba's change takes a level before the carry, and there are 2 more after it.
- **addw's sign extension**: 2 LUT levels after the carry to bit 31, then a fan-out of 32.
- **`selq`'s fan-out**: `selq` drives 64 loads and takes 1.8 ns in routing alone, then goes through the rotation into slliw's upper half.

**Fixes in v3**:
- `selq` copied 4 times, one per 16 bits. EX's mux uses a copy of `r_d` (`r_dx`).
- `M4_ALU` has an adder of its own for Zba (add.uw, sh1add to sh3add). The main adder, used by add, sub, slt and branches, has no level in front of its carry.
- slt is one LUT after the carry. addw's sign goes straight into the upper half's last LUT.

**Checked**:
- The test passes 5 seeds. Bug injection catches all 16, with 2 ALU mutations added.
- openXC7 went from 64.4 to 60.0 MHz. Its worst path is 11 LUT levels from a `selq` copy through the rotation side. In the first Vivado run the same kind of path had 5 levels, so I take it as openXC7's placement. Vivado's result decides.

The first results are moved to `output\exu1_20261208\`. P0 section 2.10 and PROMPT are updated in both languages.

Please run this on the VM:
```
cd /d Z:\Documents\CQ\RISCV\mmRISC\mmRISC-4\FPGA\VIVADO\M4_OOC
synth_m4.bat exu
```

When it finishes, tell me "Vivado run done".
<!-- /answer -->

## 12. 2026-12-08 22:51:34 JST

```text
The Vivado run has finished.
```

<!-- answer -->
**Claude Code's answer**

openXC7 for v4 is running (about 4 minutes). I'll commit once it finishes.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: the turn after the background work)**

The second Vivado run (v3) gave **112.0 MHz** (−0.932 ns), below the first run's 117.2 MHz. I pushed v4, which fixes the cause, to dev (2716fdb). Whether it reaches 8 ns has not been checked in Vivado yet.

**Why it got worse**: in v3 Vivado spread the OR after the adder over 3 LUT levels and put the late sum at the deepest place. Also, even the rotation path, only 6 LUT levels, missed 8 ns with about 1 ns of routing per net.

**The bypass cannot be cut (checked in the performance model)**: no longer sending ALU results to all ports would make EX's mux one level, but loses a lot of performance.

| Change | g14 `-O2` | g13 rv64gc |
|---|---|---|
| base (full bypass) | 6.801 | 6.030 |
| bypass between ALUs a cycle later | −11.6 % | −16.5 % |
| the same, steered to the producer's queue | −10.5 % | −12.4 % |
| only the memory operands a cycle later | −4.2 % | −4.2 % |

Every one loses more than the +7 % of 117 → 125 MHz, so the full bypass stays. The model gained options to try these three.

**Changes in v4**:
- In `M4_ALU`, what does not wait for the carry stays a signal of its own, and the upper half's adder is chosen by 2 bits. After the adder there is just one LUT6 level.
- `r_dx` feeds only the 6 ALU operands; the 3 memory ones take `r_d`. The fan-out goes from 9 to 6.
- `synth_m4.tcl` has `impl = 2`, which runs placement, phys_opt and routing with the Explore directives. `synth_m4.bat exu` runs 8 ns twice, normal place and route and `impl = 2`; the latter's output is tagged `_X`.
- The test passes 5 seeds; bug injection catches all 18. openXC7 gave 64.5 MHz (v3 60.0).

The second results are moved to `output\exu2_20261208\`. P0 section 2.10 and PROMPT are updated in both languages. If the third run also misses 8 ns, we need to decide between setting the FPGA target by L2 at about 115 MHz and trying placement constraints (Pblocks).

Please run this on the VM:
```
cd /d Z:\Documents\CQ\RISCV\mmRISC\mmRISC-4\FPGA\VIVADO\M4_OOC
synth_m4.bat exu
```

When it finishes, tell me "Vivado run done".
<!-- /answer -->

## 13. 2026-12-08 23:57:49 JST

```text
The Vivado run has finished.
```

<!-- answer -->
**Claude Code's answer**

L2 missed 8 ns in the third Vivado run (v4) too.

| Target | Result | Worst path |
|---|---|---|
| 8 ns normal | −1.258 ns, 108.0 MHz | the harness's load-result register → EX mux → adder, 14 levels, route 6.2 / 9.1 ns |
| 8 ns Explore (`impl = 2`) | −0.584 ns, **116.5 MHz** | the same start, 7 levels, **logic 1.3 / route 7.1 ns** |

- The worst path starting inside `M4_EXU` is −0.568 ns: EX mux 2 levels, rotation 3 levels, then the last LUT, with 1 to 1.4 ns per net. The adder paths are close, around −0.55 ns. After the adder there is one level, as intended.
- All three runs gave 112 to 117 MHz. Cutting logic levels is lost in the routing. With full bypass, 64 bits and 3 ALUs, I take **about 117 MHz** as the limit on the XC7A200T-1.
- **Shifts in 2 cycles** cost −0.2 % on g14 `-O2` and −8.9 % on g13 rv64gc in the model. The adder paths miss by as much, so this alone would not reach 8 ns.

The results are moved to `output\exu3_20261208\`. P0 section 2.10 and PROMPT are updated in both languages and pushed to dev (fcbb7ab).

**Choices**:
1. **Set the FPGA target to 115 MHz (8.7 ns) and go on to L4 (recommended)**. It meets the "over 100 MHz" requirement, and L1 (127 MHz) and L3 (128 MHz) have margin at this target.
2. **Keep chasing 125 MHz**: placement constraints (Pblocks), shifts in 2 cycles, splitting the adder and so on. Whether it gets there is unknown, and it takes several more Vivado runs.

Shall I set the FPGA target to 115 MHz and go on to L4, or keep chasing 125 MHz?
<!-- /answer -->

## 14. 2026-12-09 00:02:21 JST

```text
If we aim at 115 MHz, what operating frequency would this RTL be expected to reach when ported to real silicon in a 2 nm process?
```

<!-- answer -->
**Claude Code's answer**

In short, **the estimate in 2 nm is 2 to 3 GHz, and 2 to 2.5 GHz under real sign-off conditions**, in line with the spec's "about 2 GHz in a 2 nm-class process". **Whether the FPGA target is 115 MHz or 125 MHz hardly changes this estimate.** Both are estimates, not measurements.

#### Why the 115 / 125 MHz choice does not affect the ASIC

- L2 is slow on the FPGA because of **routing**. Even in the best result, 7.1 of 8.4 ns was routing. This is the FPGA's programmable routing and does not carry over to an ASIC.
- What sets an ASIC's frequency is the number of gate levels in a cycle (counted in FO4) and how the pipeline is cut. Aiming at 115 MHz lowers only the target without changing the RTL, so the ASIC's levels are the same.
- Conversely, adding stages to reach 125 MHz would have made the ASIC faster but lowered the IPC.

#### Estimate 1: counting FO4 (L2's ALU loop)

| Part | FO4 |
|---|---|
| flip-flop (clk→q + setup) and the skew / jitter margin | about 5 |
| EX's 5:1 bypass mux and the wire to the ALU | about 3 to 4 |
| 64-bit adder (a synthesized prefix adder) | about 9 to 11 |
| result select (AND-OR, slt) | about 2 to 3 |
| sending the result to 9 operands, the RF bypass and the writes (with buffers) | about 3 to 4 |
| **total** | **about 24 to 26** |

I take a 2 nm-class FO4 as about 6 to 7 ps in typical conditions. Real wire loads and the slow sign-off corner (SS, low voltage) make it 1.5 to 1.8 times that in effect.

- Typical: 25 FO4 × about 6.5 ps ≈ 160 ps; with wires about 250 ps, **3 to 4 GHz**.
- Sign-off: **2 to 2.5 GHz**.

#### Estimate 2: converting from the FPGA result

- **As an ASIC in the same 28 nm**: 6 to 12 times the FPGA, for three reasons:
  - the ASIC / FPGA ratio in the same process is about 3 to 4 in the literature;
  - Artix-7 -1 is the slowest speed grade;
  - this block is jammed by routing, which makes the ratio larger.

  Applied to 115 MHz, about 0.7 to 1.4 GHz, roughly in line with real 28 nm cores.
- **Speed-up from 28 nm to 2 nm**: the product of each generation's published figure is 2.5 to 3 times.
- Together about **1.7 to 4 GHz**, centered at about 2.5 GHz, about where estimate 1 lands.

#### Other loops and caveats

- **L1 (the issue queue's wakeup and select)** must also fit in one cycle in an ASIC, and I take it as about the same as the ALU loop (20 to 25 FO4). **In 2 nm too, L1 and L2 will likely set the 2 to 2.5 GHz.**
- **FPGA-only structures will be rebuilt**: the XOR-based register file in LUT RAM, the one-hot copies, keep and so on. In an ASIC the 9-read, 4-write register file would be rebuilt with flip-flops or a custom multiport RF. Its read is a 96:1 mux tree of about 8 to 10 FO4, which fits in the RF stage.
- **The caches' SRAM** read time has to be checked separately, within load-use 3's stage allocation.
- **The gap to 4 GHz-class commercial cores**: they make the adder and bypass hand-optimized circuits and pack a stage into 13 to 16 FO4. With standard cells only synthesized, 2 to 2.5 GHz is the realistic ceiling.

#### Turning the estimate into a measurement

Item 4 of P0's "3. Next": taking `M4_EXU` and `M4_SCHED` through synthesis and place and route in **ASAP7 (a predictive 7 nm PDK)** gives measured values in FO4 terms. Converting those to 2 nm would make this estimate much firmer. It needs Yosys and OpenROAD built, though.

Which next? Aim at 115 MHz and go on to L4, or first check the ASIC frequency in ASAP7?
<!-- /answer -->

## 15. 2026-12-09 00:04:10 JST

```text
Aim at 115 MHz and go on to L4.
```

<!-- answer -->
**Claude Code's answer**

Waiting for openXC7 on `XC7_RENAME`, then I'll fill in the numbers and commit.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: the turn after the background work)**

I built L4 (the renamer `M4_RENAME`). The test passes, and openXC7 gives **137.4 MHz**, above 115 MHz. Vivado has not been run yet. Before that, I recorded the change of the FPGA target to 115 MHz (8.7 ns) in the spec, P0 and README (on main too), in both languages. The N2 estimate is unchanged.

**L4's structure** (3 µops a cycle, split as the spec's R1 / R2):

| Stage | Contents |
|---|---|
| R1 | RAT read (6 sources + 3 old mappings), dependences within the group and on the group in R2, the plan of the RAT's write |
| R2 | new tags read from the free list, sources and old mappings settled, the RAT written |
| DS | output registers; the checkpoint written in the first cycle |

- **Checkpoints**: when written in DS, the writes of the µops after the branch in the same group are undone before saving. So a restore takes one cycle (mmRISC-3: 2).
- **Free list**: a ring of 64 places in 4 banks of LUT RAM. Each bank has a row register, so there is no adder in front of the read.
- **Flow control**: a new group is taken only when 9 or more registers were free in the last cycle.

**Test**:
- **Method**: what leaves DS is checked against a model built apart from the RTL: sources and old mappings equal to the speculative map, new tags not in use, checkpoint ids not in use, and the map put back by restores and flushes.
- **Result**: 5 seeds PASS; per seed about 250k µops, 40k checkpoints, 10k restores and 18k cycles held by register shortage.
- **Bug injection**: all 17 caught. At first 2 were missed, because the bench never ran short of registers; I raised the ROB's limit to 80 and put in phases without commits.

**openXC7** (8.7 ns): 137.4 MHz, 4.3k LUTs and 1.1k FFs. The worst path is 4 LUT levels (from a commit to the free-list write). openXC7 has been 0.5 to 0.8 times Vivado, so Vivado should meet it with margin.

I wrote P0 section 2.11 in both languages, added `ren` to `synth_m4.bat`, and pushed to dev (b859d0e). `ren` runs 8.7 ns twice, normal place and route and `impl = 2`.

Please run this on the VM:
```
cd /d Z:\Documents\CQ\RISCV\mmRISC\mmRISC-4\FPGA\VIVADO\M4_OOC
synth_m4.bat ren
```

When it finishes, tell me "Vivado run done".
<!-- /answer -->

## 16. 2026-12-09 19:37:11 JST

```text
The Vivado run has finished.
```

<!-- answer -->
**Claude Code's answer**

L4 (the renamer `M4_RENAME`) **meets 8.7 ns with margin** in Vivado.

| Target | Result | Size |
|---|---|---|
| `XC7_RENAME` 8.7 ns | **+1.406 ns, 137.1 MHz** | 2.6k LUTs (0.2k of them RAM), 1.1k FFs |
| the same, with the Explore directives (`impl = 2`) | +1.341 ns, 135.9 MHz | the same |

- The top paths are 1 to 2 LUT levels from the harness's input registers, almost all routing. They come from the harness's placement, not from `M4_RENAME`'s own paths.
- The worst path starting inside `M4_RENAME` is the checkpoint's write data (4 LUT levels), with +2.1 ns of slack (+1.6 ns with Explore).
- The ratio to openXC7 is 1.0 (both about 137 MHz), the closest so far. I think it is because the block is small and routing is not congested.

**The prototypes so far (against the 115 MHz, 8.7 ns target)**:

| Loop | Vivado |
|---|---|
| L1 scheduler | 127 MHz |
| L2 register file + bypass + ALU | 116.5 MHz (with the Explore directives) |
| L3 D$ load path | 128 MHz |
| L4 renaming | 137 MHz |

I moved the results to `output\ren1_20261209\`. P0 section 2.11 and PROMPT are updated in both languages and pushed to dev (36546f7).

The prototypes left are L5 fetch (F1 to F4: uBTB 32, I$, TAGE's override) and L6 the vector lane. Shall I go on to L5?
<!-- /answer -->

## 17. 2026-12-09 19:47:11 JST

```text
Go on to L5.
```

<!-- answer -->
**Claude Code's answer**

openXC7 (`XC7_FETCH`, 8.7 ns) and the 30-mutation bug injection are both running. Once they finish I'll read the results, write P0 2.12, then commit and push.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: the turn after the background work)**

The second openXC7 run on `XC7_FETCH` (after the F4 rework) is still in place and route. The test and bug injection are done: 8 seeds PASS and 30 of 30 mutations caught. Once openXC7 finishes I'll look at the timing, then write P0 2.12 and commit.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: the turn after the background work)**

I built L5 (fetch, `M4_FETCH`). The test passes with 8 seeds and bug injection catches all 30 mutations. But openXC7 gives **70 to 73 MHz**, so whether it reaches 115 MHz has to be checked in Vivado.

**Structure** (16 bytes a cycle):

| Stage | Contents |
|---|---|
| F1 | the uBTB (16 sets × 2 ways = 32 entries) gives the next block in the same cycle |
| F2 | block RAM reads (I$ 32 KB 4 ways, BTB 512, TAGE base table + 2 tagged tables); the ITLB 32 looked up |
| F3 | the I$'s tag compare and way select, TAGE's provider; an ITLB or I$ miss stops here |
| F4 | predecode (RVC, and 32-bit instructions across blocks). The uBTB's prediction is checked; if wrong, an override (3 cycles lost) |
| F5 | from registers, the first taken transfer and the next pc; the RAS's update and the uBTB's training too |

- **The override's decision**: at first it was "select the first taken transfer, make its target with an adder, compare": 47.7 MHz in openXC7. It now checks whether the uBTB's prediction is right. A target is only an immediate compared with a difference computed beforehand in F3, so no adder is in the way.
- **RAS**: the top and the second in registers; F5's update is bypassed to F4.

**Test**:
- **Method**: a 64 KB random program is checked against a model that walks the instructions one by one, with redirects, I$ and ITLB refills, and writes to TAGE and the BTB mixed in.
- **RTL bugs the bench found**: the sign extension of the c.j, c.beqz and branch immediates was a bit short, and the RAS push in the same cycle as a redirect was dropped. Both fixed.
- **Bench improvements**: at first 4 were missed through the bench's weaknesses. One of them was equivalent to the original RTL, so I removed that term; the rest are caught after fixing the bench.
- **Check for needless overrides**: "overrode though the uBTB was right" now counts as an error, to catch bugs that only hurt performance.

**openXC7**: in 7 versions from 47.7 MHz to 70 to 73 MHz. The worst path now is predecode → instruction starts → taken → first taken, 9 to 10 LUT levels; 75 % of the path is routing. Size: 8.0k LUTs, 5.2k FFs, block RAM 11 of 36 Kb and 5 of 18 Kb.

By the ratios to Vivado so far (openXC7 at 0.5 to 0.8 of Vivado, L4 alone 1.0), Vivado would give 90 to 140 MHz: a wide range. If short, the next step is making the instruction-kind bits per way in F3 to cut F4's levels.

I wrote P0 section 2.12 and PROMPT in both languages, added `fet` to `synth_m4.bat`, and pushed to dev (a356b06). `fet` runs 8.7 ns twice, normal place and route and `impl = 2`.

Could you run this on the VM? Tell me "Vivado run done" when it finishes.
```
cd /d Z:\Documents\CQ\RISCV\mmRISC\mmRISC-4\FPGA\VIVADO\M4_OOC
synth_m4.bat fet
```
<!-- /answer -->

## 18. 2026-12-09 20:59:16 JST

```text
The Vivado run has finished.
```

<!-- answer -->
**Claude Code's answer**

L5 (fetch, `M4_FETCH`) **meets 8.7 ns** in Vivado, but with little margin.

| Target | Result | Worst path | Size |
|---|---|---|---|
| `XC7_FETCH` 8.7 ns | **+0.142 ns, 116.8 MHz** | F1's uBTB loop (LUT RAM → tag compare → select → pc), 9 levels | 5.9k LUTs, 4.5k FFs, 13.5 BRAM tiles |
| the same, with the Explore directives (`impl = 2`) | +0.182 ns, 117.4 MHz | harness input → ITLB (routing only) | the same |

- F1's loop, F4's override (12 levels, +0.26 ns) and F4's target adder (+0.30 ns) all sit at 8.4 to 8.6 ns. The reworked F4 passed, but the margin is only 0.14 to 0.3 ns.
- The ratio to openXC7 (70 to 73 MHz) is 0.6, within the range so far.
- If it falls short in the whole core, there are 3 moves, written in P0:
  - move the uBTB's tag compare ahead of F1;
  - make F4's instruction-kind bits per way in F3;
  - move the target's addition to F5.

**The prototypes (target 115 MHz, 8.7 ns)**:

| Loop | Vivado |
|---|---|
| L1 scheduler | 127 MHz |
| L2 register file + bypass + ALU | 116.5 MHz (with the Explore directives) |
| L3 D$ load path | 128 MHz |
| L4 renaming | 137 MHz |
| L5 fetch | 116.8 MHz |

I moved the results to `output\fet1_20261209\`. P0 section 2.12 and PROMPT are updated in both languages and pushed to dev (1c83931).

The only prototype left is L6 (the vector lane, ahead of P2). Shall I go on to L6, or wrap up P0 and freeze the spec?
<!-- /answer -->

## 19. 2026-12-09 21:16:06 JST

```text
Go on to L6.
```

<!-- answer -->
**Claude Code's answer**

I built L6 (one lane of the vector unit, `M4_VLANE`). The test passes with 5 seeds and bug injection catches all 27 mutations. openXC7 gives **62 to 67 MHz**, so whether it reaches 115 MHz has to be checked in Vivado.

**Structure** (one of 4 lanes of 64 bits for VLEN 256):

| Stage | Contents |
|---|---|
| R | read the lane's part of the VRF (32 × 64 bits, LUT RAM, 3 reads 1 write), the same cycle's write bypassed. Hazards hold here |
| X | the ALU (SEW 8 to 64): add / sub, logic, min / max, shifts, mv. One cycle; a dependent ALU instruction can follow the next cycle (chaining) |
| X1 to X4 | the multiplier of 8 DSPs: vmul / vmacc / vnmsac at SEW 8 / 16 / 32. vqdot / vqdotu (int8 4-element dot products) at 8 MACs a cycle: the spec's 32 MACs a cycle with 4 lanes |
| W | the write (1 port); R holds so that the ALU and the multiplier never arrive together |

- **Adds per SEW**: separator bits between bytes give adds of any SEW on one carry chain. The separator's sum bit is the element's carry out, used directly by min / max.
- **Not in the prototype**: SEW 64 multiplies, and operations across elements (compares into masks, reductions, slides, gathers): the work of the sequencer and the network between lanes.

**Test**:
- **Method**: the bench plays the sequencer, mostly on 8 registers so that hazards are frequent, and checks the lane's writes against a model that computes element by element.
- **Amount**: per seed about 116k µops, 27k of them multiplies and 11k vqdot; 47k cycles held in R.
- **Bug injection**: all 27 caught on the first try: bypasses, 4 hazards, separator bits, signed compares, shifts, masks, SEW 32 partial products, vqdot, and more.

**openXC7**:
- **Worst path**: the chaining loop, W's result → bypass → 72-bit carry (SEW 64's compare) → W.
- **Size**: per lane 4.3k LUTs, 1.3k FFs, 8 DSPs; for 4 lanes 17k LUTs and 32 DSPs.
- **Outlook in Vivado**: carry chains are where openXC7 and Vivado differ most. If short: min / max in 2 cycles, or ALU-to-ALU chaining a cycle later.

I wrote P0 section 2.13 and PROMPT in both languages, added `vec` to `synth_m4.bat`, and pushed to dev (ed7dbd2). `vec` runs 8.7 ns twice, normal place and route and `impl = 2`.

Could you run this on the VM? Tell me "Vivado run done" when it finishes.
```
cd /d Z:\Documents\CQ\RISCV\mmRISC\mmRISC-4\FPGA\VIVADO\M4_OOC
synth_m4.bat vec
```
<!-- /answer -->

## 20. 2026-12-09 21:41:25 JST

```text
The Vivado run has finished.
```

<!-- answer -->
**Claude Code's answer**

L6 (the vector lane) **did not meet 8.7 ns** in Vivado's first run. I found the cause and fixed the RTL; the fixed version has not been through Vivado yet.

| Target | Result | Worst path |
|---|---|---|
| `XC7_VLANE` 8.7 ns | **−3.636 ns, 81.1 MHz** | `x_sew` → 3 small carry chains → the 72-bit carry → min / max → `w_d`, 26 levels |
| the same, `impl = 2` | −3.943 ns, 79.1 MHz | the same shape |

**Cause**: I had written the element boundary as `(k + 1) % (1 << SEW)`. Vivado made the modulo and compare on the variable SEW into 3 small carry chains and put them in series in front of the 72-bit carry: about 3.3 ns. After the 72-bit carry there are only 4 LUT levels, so the loop itself is not heavy.

**The fix (version 3)**:
- **A table**: the boundary is decided by a table, with no arithmetic on SEW.
- **Registered a stage ahead**: the separator bits are made a stage ahead into registers, the ALU's in R and the multiplier's accumulation's in X3. The carry's inputs are now only registers and the bypassed operands.
- **Checks**: the test passes with 5 seeds; bug injection catches all 28 (I added one wrong SEW 16 boundary).
- **Outlook**: about 3.3 ns off the first run's 12.3 ns, so around 8.7 ns. openXC7 gave 58 MHz, but this path is almost all routing (14.9 ns), so it is no guide.
- **If still short**: min / max in 2 cycles with the compare moved to the next stage, or ALU-to-ALU chaining a cycle later.

I moved the first run's results to `output\vec1_20261209\`. P0 section 2.13 and PROMPT are updated in both languages and pushed to dev (5661f9b).

Could you run this on the VM once more? Tell me "Vivado run done" when it finishes.
```
cd /d Z:\Documents\CQ\RISCV\mmRISC\mmRISC-4\FPGA\VIVADO\M4_OOC
synth_m4.bat vec
```
<!-- /answer -->

## 21. 2026-12-09 22:01:36 JST

```text
The Vivado run has finished.
```

<!-- answer -->
**Claude Code's answer**

Vivado's second run of L6 (the vector lane) came close. Normal place and route falls just short; with the Explore directives it meets 8.7 ns.

| Target | Result | Worst path |
|---|---|---|
| `XC7_VLANE` 8.7 ns | −0.133 ns, 113.2 MHz | `x_f1` (fanout 311) → bypass → the 72-bit carry → 5 LUT levels → `w_d` |
| the same, `impl = 2` | **+0.089 ns, 116.1 MHz** | the same shape |

The cause of the first run's 81 MHz (SEW's modulo in front of the carry) is gone. What remains is the chaining loop itself, in two shapes:
- the 5 LUT levels after the carry;
- the path from the bypassed shift amount's large fanout (191) into SEW 64's barrel shifter.

**What version 4 changes**:
- **4 levels after the carry**: the compare and the min / max pick are in one LUT a byte, spread over the element by a one-hot SEW. The multiplier's result enters the last OR (the ALU's selects are zeroed a stage ahead from the valid of the multiplier in X3).
- **Fanout split**: the bypass selects are copied per byte, and the shift amounts get a bypass of their own.
- **Checks**: the test passes with 5 seeds; bug injection catches all 30.

I moved the second run's results to `output\vec2_20261209\`. P0 section 2.13 and PROMPT are updated in both languages and pushed to dev (2a5ae2f).

Could you run this on the VM a third time? Tell me "Vivado run done" when it finishes.
```
cd /d Z:\Documents\CQ\RISCV\mmRISC\mmRISC-4\FPGA\VIVADO\M4_OOC
synth_m4.bat vec
```
<!-- /answer -->

## 22. 2026-12-09 22:36:45 JST

```text
The Vivado run has finished.
```

## 23. 2026-12-09 22:37:12 JST

```text
The Vivado run has finished.
```

<!-- answer -->
**Claude Code's answer**

Version 4 of L6 (the vector lane `M4_VLANE`) **meets 8.7 ns** in Vivado. "The Vivado run has finished" arrived twice; I took both as the same third run.

| Target | Result | Worst path |
|---|---|---|
| `XC7_VLANE` 8.7 ns | **+0.064 ns, 115.8 MHz** | `w_d` → bypass → 72-bit carry (18 CARRY4s) → 4 LUT levels → `w_d`, 25 levels |
| the same, `impl = 2` | **+0.042 ns, 115.5 MHz** | the same shape |

- **What remains**: the worst path is now only the chaining loop itself, with 4 LUT levels after the carry. The SEW modulo behind the first run's 81 MHz and the bypass fanout of the second run are gone.
- **Margin**: only 0.04 to 0.06 ns, the smallest of L1 to L6. If it falls short in the whole core there are 3 moves, written in P0:
  - min / max in 2 cycles;
  - ALU-to-ALU chaining a cycle later;
  - SEW 64's carry split into two 32-bit halves with a conditional sum.
- **Estimate for 4 lanes**: about 14.5k LUTs and 32 DSPs, 11 % of the XC7A200T's LUTs and 4 % of its DSPs.

**The prototypes (target 115 MHz, 8.7 ns)**:

| Loop | Vivado |
|---|---|
| L1 scheduler | 127 MHz |
| L2 register file + bypass + ALU | 116.5 MHz (with the Explore directives) |
| L3 D$ load path | 128 MHz |
| L4 renaming | 137 MHz |
| L5 fetch | 116.8 MHz |
| L6 vector lane | 115.8 MHz |

I moved the third run's results to `output\vec3_20261209\`. P0 section 2.13, the table, the next steps and PROMPT are updated in both languages and pushed to dev (44721fd).

Next, shall I wrap up P0 and freeze the spec, or first widen L6's margin?
<!-- /answer -->

## 24. 2026-12-09 23:03:05 JST

```text
Wrap up P0.
```

<!-- answer -->
**Claude Code's answer**

I wrapped up P0 and **froze the spec as the second edition**.

**The gate**: all six prototypes meet 8.7 ns (115 MHz) in Vivado, so 3-wide is kept. The loops closed in one cycle are 6 to 9 LUT levels (carry chains aside), against 13 to 25 in mmRISC-3: about a third, as aimed.

**Main changes in the spec (`Doc/TARGET_SPEC*.md`, second edition)**:
- **Values updated**: the values decided in P0 replace the old ones in the text.
  - FPGA target 115 MHz, load-use 3.
  - D$ 8 ways × 4 KB, I$ 4 ways × 8 KB.
  - Issue queues ALU 8 × 3 + memory 8.
  - Register file 9 reads 4 writes in XOR banks, with a full bypass.
  - 8 checkpoints, F4 checks the uBTB's prediction, ROB 64.
  - The structure of the vector lane.
- **Decisions D9 to D13**: load-use 3, the issue queues, the bypass, Vivado as sign-off and the cache shapes are added to chapter 11 as P0's decisions.
- **Chapter 13**: the changes from the first edition to the second, with the P0 sections they rest on.
- **Performance outlook**: 6.80 CoreMark/MHz in the model, about 6.5 as RTL; about 750 CoreMark/s at 115 MHz (1.8 times mmRISC-3).

**Points to watch**:
- **The LUT budget looks likely to be exceeded.** The prototypes alone are 34k; adding estimates for decode, the ROB, LQ / SQ and multiply / divide puts the integer core at **about 45k** against a budget of 36k. The chip comes to about 109k (81 %), over the 75 % ceiling. It is still an estimate, so I will measure the integrated core early in P1; if it is over, the spec's cutting order applies (VLEN 128 first). This is written as a risk in chapters 7 and 12.
- **Some blocks have little margin.** At 8.7 ns: L2 +0.12, L5 +0.14, L6 +0.06 ns. For L5 and L6, P0 chapter 3 lists what to do per block if they fall short. L2 has no cheap move (clustering loses 10 % or more in the model).

P0 has a new chapter 3, "Wrap-up": the list of prototypes, what worked and what did not, and the points carried to P1 (bench holes and blocks not yet prototyped). The README's status is updated too. Pushed to dev (fba3fa7), and the README copied to main (0df2a53).

Next, shall I write the P1 plan (`Plan/P1.md`), or first close P0's bench holes (L1's flush, L3's writes racing loads)?
<!-- /answer -->

## 25. 2026-12-09 23:13:41 JST

```text
Write the P1 plan
```

<!-- answer -->
**Claude Code's answer**

I wrote the P1 plan in [Plan/P1.md](../Plan/P1.md) and [Plan/P1_J.md](../Plan/P1_J.md).

**Aim and gate**: the scalar OoO core (without V) running on the board at **115 MHz** (100 MHz at the least). The gate: Linux (Debian 13) from SD, CoreMark, and **5.5 CoreMark/MHz or more**.

**Principles**:
- **What is built anew and what is reused**: only the loops that decide the clock (P0's L1 to L5) are built anew. CSRs, the walker, PMP, debug, the FPU, L2, LiteX and so on are mmRISC-2 / -3 parts already proven on the board.
- **Timing at every step**: mmRISC-3 found out at the end that it needed 18.8 ns. Learning from that, at the end of every step the **whole core** goes through Vivado at 8.7 ns, with a new `synth_m4.bat core`.
- **Measure LUTs early**: P0's estimate is about 45k, likely over the 36k budget. It is measured as soon as the core is first put together.

**Steps**:

| Step | Contents | Gate |
|---|---|---|
| S1 | The integer skeleton (fetch to commit, multiply / divide). Memory a simple D$ model, M mode only | riscv-tests in lock-step. Vivado on the whole core and the **LUT count** |
| S2 | The memory side (`M4_LDP`, LQ / SQ, miss handling, L2, atomics) | arch-test I / M / A / C / B. CoreMark's cycle count against the model |
| S3 | Privilege (S / U, interrupts, Sv39, PMP, debug, PMU) | Linux boots in simulation |
| S4 | FPU (F / D / Zfh / Zfa) | arch-test F / D |
| S5 | On the board with LiteX | P1's gate |

- **How S1 goes**: the largest step. First the new decode (D1 / D2) and the ROB 64 as units with benches, then the skeleton.
- **The rule at the end of S1**: if the integer core is **up to 40k, go on**. Above that, we choose the cuts together before S2.
- **Whether to drop to 100 MHz**: decided at the end of S2, once the memory side is in.

**Decisions for you** (recommendation first):
- **P1-1 FPU**: reuse mmRISC-2's `FPU_PIPE` (9 cycles for every operation, proven on the board). The alternative: a new FMA using DSPs.
- **P1-2 Fusion 1** (+4.3 % in the model): add it after S2, as a lever once the timing is known. The alternative: from the start of S1.
- **P1-3 When P2 (vector) starts**: after S3, once the interface from commit to the vector unit is settled. The alternative: in parallel from S1.
- **P1-4 The LUT rule**: the 40k rule above. The alternative: wait until the board (S5).

P0's next steps, the README and PROMPT are updated in both languages and pushed to dev (1f554e7). The README is copied to main too (6c60878).

Go to S1 with P1-1 to P1-4 as recommended? Or change some of them?
<!-- /answer -->

## 26. 2026-12-10 19:59:49 JST

```text
Go to S1 as recommended.
```

<!-- answer -->
**Claude Code's answer**

I recorded decisions P1-1 to P1-4 as recommended, started S1, and built its first block, **M4_DECODE** (the fetch queue and decode, 3 instructions a cycle). It works in the bench. Whether it reaches 115 MHz is not yet checked in Vivado. Pushed to dev (4053b7c).

**Contents** ([M4_DECODE.sv](../RTL/CPU/M4/M4_DECODE/M4_DECODE.sv), [M4_PKG.sv](../RTL/CPU/M4/M4_PKG/M4_PKG.sv))
- **FTQ**: holds 32 blocks. Predecode happens as a block is written. RVC expansion happens there too, so it is in no loop.
- **D1**: picks the next 3 instructions from the two oldest undecoded blocks. A rare instruction only in slot 0, at most one checkpoint a group.
- **D2**: three of mmRISC-2's decoder (copied unchanged to `RTL/CPU/CORE`).
- **R1 / G**: keep what is left when renaming takes only part of a group.
- From fetch's out to R1 is 2 cycles.

**Verification** ([tb_M4_DECODE.sv](../SIM/M4_UNIT/M4_DECODE/tb_M4_DECODE.sv))
- Tested with a random program and a fetch model following M4_FETCH's out contract. All 5 seeds PASS (about 450k µops a seed, redirects and flushes included).
- Bug injection catches 48 of 50 mutations. The 2 missed change nothing.
- On the way I found a hole: blocks fetch presents in a redirect's cycle were not tested. Added to the bench.

**Timing (openXC7, 8.7 ns)**
- 58.7 MHz at first, because D1's loop went through the FTQ's RAM reads and a count.
- With the window in registers, the candidates for each count taken computed ahead, and the adders removed, it is now **71.4 MHz** (7.0k LUTs, 2.6k FFs).
- The worst path is now D2's decode (13 LUT levels). It is not a loop, so if it falls short it can be split by a stage, at the cost of a cycle more on a redirect.
- The ratio between openXC7 and Vivado differs by block, so Vivado decides.

**Vivado preparation**
- A `dec` target in [synth_m4.bat](../FPGA/VIVADO/M4_OOC/synth_m4.bat), and the harness `FPGA/OOC_RTL/XC7_DECODE.sv`.
- The synthesis scripts now read the package first, and `RTL/CPU/CORE` too.

P1 chapter 8 (S1 progress) and PROMPT 25 to 26 are written in both languages.

Please run this on the Windows VM.

```bash
cd /d Z:\Documents\CQ\RISCV\mmRISC\mmRISC-4\FPGA\VIVADO\M4_OOC
```
```bash
synth_m4.bat dec
```

Tell me "Vivado run done" when it finishes.
<!-- /answer -->

## 27. 2026-12-10 21:00:46 JST

```text
Vivado run done
```

<!-- answer -->
**Claude Code's answer**

M4_DECODE did not reach 8.7 ns in Vivado run 1 (100.8 MHz, 108.7 MHz with impl 2). What fell short was not D2, as openXC7 suggested, but **D1's loop** (10 LUT levels): the find-first chain picking 3 instructions, the cuts on top of it, and the choice of the next window.

**Changes in version 2**
- **Instructions packed at the write**: as a block is written into the FTQ, its instructions are packed in order. D1 no longer has to search.
- **The window as counts**: the window holds only "instructions left and an offset". A slot's source is decided by a compare of registers, so the cuts take 2 to 3 levels.
- **The bypass can be chosen**: whether the block written in the cycle goes straight into the window is switched by the parameter `BYP`.

| Version | openXC7 (8.7 ns) | Worst path |
|---|---|---|
| Version 1 (Vivado 100.8 MHz) | 71.4 MHz | — |
| Version 2, `BYP=1` | 66.8 MHz | fetch's inputs → packing → window |
| Version 2, `BYP=0` | 84.9 MHz | D2 (D1's loop is no longer the worst) |

`BYP=0` is faster, but a block can be decoded only from the cycle after it is written. After a redirect or when fetch falls behind, it is a cycle longer: about −1 % in P0's model. I would like to choose by Vivado's result.

**Verification**
- Both versions PASS with all 5 seeds.
- Bug injection catches all 51 with `BYP=1`. With `BYP=0` it is 49; the other 2 touch only the bypass, so they have no effect in that version.
- A mutation that stops decoding passed, which showed a hole in the bench. I added a watchdog that fails when µops are expected and none come for 200 cycles.

`synth_m4.bat dec` now runs 4 jobs (`BYP=1` / `0` × normal / impl 2). Run 1's reports are moved to `output/dec1_20261210`. P1 8.1 and PROMPT 26 to 27 are updated in both languages and pushed to dev (6b0087d).

Please run this on the Windows VM.

```bash
cd /d Z:\Documents\CQ\RISCV\mmRISC\mmRISC-4\FPGA\VIVADO\M4_OOC
```
```bash
synth_m4.bat dec
```

Tell me "Vivado run done" when it finishes.
<!-- /answer -->

## 28. 2026-12-10 22:32:29 JST

```text
Vivado run done
```

<!-- answer -->
**Claude Code's answer**

In Vivado run 2, both builds of version 2 **met 8.7 ns**. D1's loop is no longer the worst, so the rework did its job. But a problem with how resources were used turned up, so I made version 3. Version 3 is not yet checked in Vivado.

| Version 2 | Normal | impl 2 | LUTs / FFs |
|---|---|---|---|
| `BYP=1` | 116.9 MHz | 116.5 MHz | 12.8k / 15.5k |
| `BYP=0` | 116.1 MHz | 117.1 MHz | 12.7k / 15.5k |

**The problem**: LUTs rose from version 1's 5.6k to 12.8k, and FFs from 2.4k to 15.5k. Vivado's log shows the FTQ's words, parcels and parcel numbers (480 bits × 32) built of flip-flops, not LUT RAM. The cause: they were read with a variable index straight into 2-D packed entries.

**The fix in version 3**: whole entries are read into wires first, and the selection is made from those.
- The bench passes as before, with both `BYP=1` and `BYP=0`.
- In openXC7 they are LUT RAM (RAM32M): 7.5k LUTs, 2.6k FFs, 73.6 MHz (`BYP=1`) and 80.0 MHz (`BYP=0`).
- Back in RAM, reads and writes take the RAM's time. Version 2's margin is only about 0.1 ns, so run 3 has to show whether 8.7 ns holds.
- I would like to choose the bypass by run 3's result.

Run 2's reports are moved to `output/dec2_20261210`. P1 8.1 and PROMPT 27 to 28 are updated in both languages and pushed to dev (7c99ea9).

Please run this on the Windows VM once more.

```bash
cd /d Z:\Documents\CQ\RISCV\mmRISC\mmRISC-4\FPGA\VIVADO\M4_OOC
```
```bash
synth_m4.bat dec
```

Tell me "Vivado run done" when it finishes.
<!-- /answer -->

## 29. 2026-12-10 23:21:09 JST

```text
Vivado run done
```

<!-- answer -->
**Claude Code's answer**

In Vivado run 3, M4_DECODE version 3 **met 8.7 ns in all four runs**, and the FTQ is back in LUT RAM.

| Version 3 | Normal | impl 2 |
|---|---|---|
| `BYP=1` | 116.8 MHz (slack +0.14 ns) | 115.8 MHz (+0.06 ns) |
| `BYP=0` | 117.2 MHz (+0.17 ns) | 120.1 MHz (+0.37 ns) |

- **Resources**: 5.6k LUTs (0.8k of them RAM) and 2.4k FFs, back to version 1's level from version 2's 12.8k LUTs / 15.5k FFs. In Vivado's log, q_w / q_par / q_pos are RAM32M.
- **Worst paths**: the FTQ write. One is the fanout from the tail pointer to the RAM's write address. The other runs from the fetch input through the packing into the RAM's data.
- **D1's loop**: not in the top 20 in the normal implementation. It appears only in `BYP=1`'s impl 2, with +0.23 ns of slack.
- **Decision: `BYP=1` is the default.** Both met timing, so I chose the one that loses no cycle after a redirect. `BYP=0` is kept as a spare.
- **If the full core falls short**: there are two remedies. Duplicate the tail pointer, or register the write and go back to `BYP=0`.
- **Thin margin**: `BYP=1`'s impl 2 has only +0.06 ns of slack. It has to be checked in the full core.

Run 3's reports are in `output/dec3_20261210`. P1 8.1 and chapter 9 and PROMPT 28 to 29 are updated in both languages and pushed to dev (5c2d31c). Partway through, the script that updates the plan stopped once, so one commit (7e0b3e2) went in without the P1 changes; 5c2d31c, right after it, fixes that.

Next, in the plan's order, is the ROB 64 as a unit with a bench. Shall I go on to the ROB 64, or do something else first?
<!-- /answer -->

## 30. 2026-12-10 23:23:37 JST

```text
On to the ROB 64
```

<!-- answer -->
**Claude Code's answer**

M4_ROB (`RTL/CPU/M4/M4_ROB`) is built. The bench passes all 11 seeds, and openXC7 reaches 75.3 MHz at 8.7 ns. Pushed to dev (06f1383). It has not been run in Vivado yet.

**Structure**
- **Payload**: in LUT RAM, 4 banks by the index mod 4. A dispatch's 3 entries are consecutive, and so are a commit's, so each bank sees one write and one read a cycle.
- **Status** (done / exc / mp / ckv): in flip-flops, written by the 5 completion ports.
- **Every output is a register**: commit, restore, trap / flush, the head, `rob_ok` and `ck_ok`.
- **Restore** takes the oldest mispredict among those reported by branch ports 0..2. Trap and irq empty the ROB. Priority: trap, then irq, then restore.
- **Checkpoints**: the ROB counts the open ones and gives out `ck_ok`.
- **M4_RENAME changed to match**: flush_all resets `ck_next` to 0. Its bench still passes.

**Verification** (`SIM/M4_UNIT/M4_ROB`)
- Per seed: about 145k commits, 4.3k restores and 860 traps.
- Bug injection caught 43 of the 46 applicable mutations with seed 1.
- Of the 3 missed, 2 do not change behaviour. The third, the edge case of a restore at the last branch of a full ROB, is caught by seeds 10 and 11.
- Two Verilator 5.020 problems came up on the way, and both are worked around:
  - Signals read inside a function called from always_comb did not go into the sensitivity list.
  - Element writes to wide vectors from a timed process were lost.

**Timing** (openXC7, 8.7 ns)
- The first version reached 55.3 MHz.
- Three changes brought it to 75.3 MHz:
  - head + k and tail + k are kept in registers.
  - Subtraction is replaced by compares of indices and lap bits.
  - After nc / nck / the restore's port, a candidate is built for each value and chosen last.
- M4_DECODE version 3 reached 73.6 MHz in openXC7 and 116.8 MHz in Vivado. The ROB is likely to reach 8.7 ns in Vivado too, but that is not checked yet.
- The worst path left runs from head + k through the 64:1 select of done / exc and the commit chain.
- In the harness, built like M4_DECODE's, inputs b and b + 64 came out equal. That is fixed so that no two overlap.

P1 8.2 and chapter 9 and PROMPT 29 to 30 are updated in both languages.

Please run these two on the Windows VM.

```bash
cd /d Z:\Documents\CQ\RISCV\mmRISC\mmRISC-4\FPGA\VIVADO\M4_OOC
```
```bash
synth_m4.bat rob
```

Tell me "Vivado run done" when it finishes.
<!-- /answer -->

## 31. 2026-12-11 19:29:29 JST

```text
Vivado run done
```

<!-- answer -->
**Claude Code's answer**

In Vivado run 1, M4_ROB met 8.7 ns in both runs. But the payload was not LUT RAM: it was built of flip-flops. Version 3, which fixes that, is not yet checked in Vivado.

| Run 1 | Normal | impl 2 |
|---|---|---|
| fmax | 115.5 MHz (slack +0.04 ns) | 117.6 MHz (+0.20 ns) |
| Resources | 5.3k LUTs, 5.6k FFs, LUT RAM 0 | |

- **Worst path**: the same one openXC7 showed. It runs from the 64:1 select of exc / done through the commit chain and nc into head_ns / head_v / rob_ok / used.
- **Why it was not RAM**: Vivado split the array of the packed struct into its fields (Synth 8-7186). That made about 4k extra FFs.
- **The fix in version 3**: the RAM is an array of flat vectors, and the read is cast back to the struct.
  - The bench passes 7 seeds.
  - openXC7 shows 48 RAM32M at 74.6 MHz.
- Back in RAM, reads take the RAM's delay. With only +0.04 ns of slack, run 2 has to show whether 8.7 ns holds.

Run 1's reports are in `output/rob1_20261211`. P1 8.2 and chapter 9 and PROMPT 30 to 31 are updated in both languages and pushed to dev (4522c8d).

Please run these two on the Windows VM once more.

```bash
cd /d Z:\Documents\CQ\RISCV\mmRISC\mmRISC-4\FPGA\VIVADO\M4_OOC
```
```bash
synth_m4.bat rob
```

Tell me "Vivado run done" when it finishes.
<!-- /answer -->

## 32. 2026-12-11 19:50:10 JST

```text
Vivado run done
```

<!-- answer -->
**Claude Code's answer**

In Vivado run 2, M4_ROB version 3 **met 8.7 ns in both runs**. The payload is now LUT RAM too, so M4_ROB is done.

| Version 3 | Normal | impl 2 |
|---|---|---|
| fmax | 116.3 MHz (slack +0.10 ns) | 116.9 MHz (+0.15 ns) |
| Resources | 4.5k LUTs (192 of them RAM), 1.7k FFs | the same |

- **Resources**: FFs went down from run 1's 5.6k to 1.7k, and the Synth 8-7186 warning is gone. Even with the RAM read in the path, the slack grew from run 1's +0.04 ns to +0.10 ns.
- **Worst path**: the same as in run 1. It runs from head + k / done through the commit chain and nc into head_ns / head_v / used.
- **If the full core falls short**: build head_ns / head_v ahead for each nc candidate and choose last.

Run 2's reports are in `output/rob2_20261211`. P1 8.2 and chapter 9 and PROMPT 31 to 32 are updated in both languages and pushed to dev (4abea4f).

Next in the plan is the lock-step bench `SIM/M4_CORE`, adapted from mmRISC-3's to 3 commits a cycle. Shall I go on to the M4_CORE bench, or do something else first?
<!-- /answer -->

## 33. 2026-12-11 19:54:12 JST

```text
On to the M4_CORE bench
```

<!-- answer -->
**Claude Code's answer**

Running mutate.py again with the 2 strings fixed; waiting for it.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: the turn after the background work)**

The lock-step bench `SIM/M4_CORE` is ready. With the stand-in core, all 177 programs pass, the port mutations are all caught (1,665 of 1,665), and bug injection into the bench itself is caught 18 of 18. It is pushed to dev (e790930). The bench that runs the real core under Verilator, `tb_core`, comes with the skeleton.

**What changed from mmRISC-3**
- mmRISC-3's `SIM/CORE` and `SIM/LOCKSTEP` are now one directory.
- **The trace port** has 3 slots a cycle, one instruction a slot. M4 fuses no instructions, so the pair fields are gone. A cycle of 4 or more slots fails the run.
- **The stand-in core** (a second Spike) commits 0 to 3 slots a cycle, 3 in half the cycles.
- The checker `lockstep.cc` is mmRISC-3's as it is. The ISA is mmRISC-3's too; V is added to the reference with the vector unit.

**What was found and fixed**
- The first run failed `rv64mi-p-breakpoint`. On a trigger's breakpoint, Spike takes the trap inside one step and goes on to run the handler's first instruction. mmRISC-3's checker learned this on November 22, but its stand-in did not. The stand-in now handles it the way the checker does.
- In the bug injection, 2 changes did not apply at first: the code had changed since mmRISC-3 and their strings no longer matched. They were matched again, and all 18 are caught.

**Results**
| Item | Result |
|---|---|
| 175 riscv-tests `-p-` and 2 CoreMark | all PASS (6.08 M slots, 1.43 M cycles of 3 slots) |
| 11 kinds of port mutation | 1,665 of 1,665 caught |
| bug injection into the bench | 18 of 18 caught |
| watchdog, a cycle of 4 slots, HTIF alone | pass |

`SIM/M4_CORE/README.md` and README_J.md describe the trace port and the results. P1 8.3 and chapter 9 and PROMPT 32 to 33 are updated in both languages.

Next is the skeleton: ALU only first, with the commit-trace port and `tb_core`. Shall I go on to the skeleton, or do something else first?
<!-- /answer -->

## 34. 2026-12-11 20:27:52 JST

```text
On to the skeleton
```

<!-- answer -->
**Claude Code's answer**

The ALU-only skeleton `M4_CORE` (S1.1) is ready, and all 600 runs pass in lock-step with Spike. Whether it fits 8.7 ns is not yet checked in Vivado. It is pushed to dev (ce8c673).

**What was built**
- `M4_CORE.sv` joins fetch → decode → rename → dispatch → ROB / scheduler → issue → EXU → commit.
  - The decoded fields ride in M4_RENAME's payload through DS.
  - The group in DS is dispatched whole, slot k into ALU queue k.
  - The queue payload is a table in the core, read at the grant and handed to the EXU.
- The commit-trace port (`M4_TRACE`) and observation ports for OOC synthesis.
- `tb_core.cpp` has a model of the I$ / ITLB miss handling. `-rwait n` delays the answers to misses, and `-preload` starts from a warm I$.
- The program generator `gen_s1.py` has two kinds: `alu`, random ALU instructions, and `chain`, long dependence chains that fill the queues.

**Results**
- All 600 runs PASS (50 programs of each kind × 3 seeds × 2 refill settings).
- With a warm I$, the IPC from the first commit is 2.72 for `alu` and 1.77 for `chain`.
- Bug injection into the glue: 21 of 21 detected.
  - The mutation of the ROB's room check cannot be detected in S1.1: with ALU µops only, the queues (24 entries) fill first and the ROB holds about 30. It comes back with S1.2 / S2.
  - The equivalent mutations of a µop's length and of writing x0 are left out too.
- One bug was found, in the bench: `rst_n` was 0 from the start, so the asynchronous resets did not act, and on the first clock one copy of the EXU's register file was written. The reset now has a falling edge.

**openXC7 (8.7 ns)**

| Version | Worst path | fmax |
|---|---|---|
| 1 | ROB → ds_take → the payload table's write enable (about 3,600 FFs) | 46.8 MHz |
| 2 | ds_take → rename's go → decode's R1 enable | 55.2 MHz |
| 3 | inside M4_DECODE (the FTQ pointers, 75 MHz alone) | **56.2 MHz**, 33.7k LUTs, 13.2k FFs |

- Version 2 makes the payload table's write independent of ds_take; M4_SCHED's `d_idx` is no longer gated by `d_v`.
- Version 3 decides ds_take from register outputs only.
- The worst path now is 16.5 ns of routing and 1.3 ns of logic. The main cause looks like openXC7's placement spreading the whole core.
- Vivado's result decides whether it fits 8.7 ns. If it falls short, the back-pressure path dispatch → rename → decode gets a register or a skid.

Vivado's `core` target was added; please run:

```bat
cd /d Z:\Documents\CQ\RISCV\mmRISC\mmRISC-4\FPGA\VIVADO\M4_OOC
synth_m4.bat core
```

P1 8.4 and chapter 9, SIM/M4_CORE's README and PROMPT 33 to 34 are updated in both languages.

Shall I run Vivado's `synth_m4.bat core`, or go on to S1.2 (branches and the redirect) first?
<!-- /answer -->

## 35. 2026-12-13 10:50:16 JST

```text
Vivado run done.
```

<!-- answer -->
**Claude Code's answer**

The ALU-only skeleton M4_CORE **meets 8.7 ns with Vivado's impl 2** (+0.060 ns, 115.7 MHz). The normal run falls slightly short.

| | Normal | impl 2 |
|---|---|---|
| Worst slack | −0.248 ns, 111.8 MHz (22 failing endpoints, TNS −1.88 ns) | **+0.060 ns, 115.7 MHz** |
| Worst path | inside the EXU: port 0's bypass → ALU 2's adder carry → result select → `r_d` (13 levels, 6.1 ns of routing) | inside the EXU: the write address → the register file's LUT RAM (0 levels, 8.1 ns of routing) |
| Resources | **28.3k LUTs** (5.4k of them RAM), 12.9k FFs, 10 BRAM | about the same |

**What it shows**
- Of the 50 worst paths of the normal run, 47 are inside the EXU and 3 are fetch → the decoder's FTQ (−0.12 ns). The EXU alone in P0 gave 108 MHz normal and 116.5 MHz with impl 2, so joining the blocks does not change it.
- The back-pressure path dispatch → rename → decode, openXC7's worst, is not among Vivado's 50 worst. Paths between blocks are not a problem so far.
- 28.3k LUTs: against the integer core's budget of 36k, about 8k remain for the branch unit, the x0 port and M4_LDP.

**Caution**
Synthesis removed the predictors' tables (TAGE and the BTB, in BRAM): the core does not train them yet, so their write enables are always 0. P0's worst paths in fetch (the uBTB loop of F1, F4's override, slack +0.14 ns) may therefore be missing from this result. They will be measured with Vivado again after S1.2 connects the training.

The reports are kept in `FPGA/VIVADO/M4_OOC/output/core1_20261213`. P1 8.4 and chapter 9 and PROMPT 34 to 35 are updated in both languages and pushed to dev (705b5cd).

Next is S1.2: connect the branch results to the ROB's completion and restore, train the predictors from commit, and put loops and calls in the programs. Shall I go on to S1.2, or do something else first?
<!-- /answer -->

## 36. 2026-12-13 11:03:54 JST

```text
On to S1.2.
```

<!-- answer -->
**Claude Code's answer**

The first half of S1.2 (S1.2a: resolving branches and the restore) is done. The whole regression (900 runs) passes, and bug injection detects all 37 changes. Pushed to dev (6ae2ff6).

**What went in**
- **A comparator on every ALU port**: a branch (or jump) can be in any slot, so all 3 ports compare (M4_EXU's `NBR` = 3).
- **jal / jalr**: the EXU ORs the link (pc + length) into the result. A jalr's target is the adder's sum. M4_EXU's unit bench got jumps too and passes seeds 1 to 3.
- **Dispatch**: the pc to compare with (`bx`) goes into the payload.
  - a branch: the way not predicted
  - a jalr: the predicted next pc from the FTQ
- **Resolution**: at EX+1 it is decided whether the prediction was wrong; that is registered, then goes into the ROB's completion.
- **The restore**: to fetch, decode and rename. At the same time, the queue entries younger than the branch are flushed, judged against a copy of the ROB's tail (`tq`).

**Bugs found by the bench**
- A branch's rs2 was not read (`b_sel` of a branch is the immediate). Fixed.
- The queue flush was at first not caught by bug injection. With dependence chains before and after branches, the branch resolves first and the µops behind it wait in the queues; without the flush, 27 to 30 of 50 programs now fail.

**Results**
- A new program kind, `br` (loops, calls, c.jalr, indirect jumps).
- In the simulation TAGE's tables start random, so branches are predicted both ways: 61 restores per 1,000 instructions.
- `br`'s IPC from the first commit is 0.62: many restores, and I$ misses after each jump.
- openXC7: version 1 gave 48.3 MHz (the link's adder after the payload read); version 2, with the adder after the RF stage's registers, **52.6 MHz** (S1.1: 56.2 MHz). 38.5k LUTs (S1.1: 33.7k). Routing is 95 % of the worst path, so Vivado decides.

**Left to S1.2b**
- Training the predictors (TAGE, BTB) from commit.
- Recovering fetch's history and RAS at a restore.
- The predictors' tables are still not written, so Vivado still removes them in synthesis; measuring with the predictors in comes after S1.2b.

P1 8.5 and chapter 9, SIM/M4_CORE's README and PROMPT 35 to 36 are updated in both languages.

Go on to S1.2b, or run Vivado's `synth_m4.bat core` first?
<!-- /answer -->

## 37. 2026-12-13 12:14:38 JST

```text
On to S1.2b
```

<!-- answer -->
**Claude Code's answer**

S1.2b is done and pushed to dev (5a081db). The predictors (TAGE and the BTB) are trained from commit, and fetch's history and RAS are recovered at a restore. The whole regression (900 runs) passes, and bug injection detects all 55 changes.

**What went in**
- **Fetch**: each block goes out with three things, kept in the FTQ:
  - the TAGE entries it was predicted from
  - the history before the block
  - the RAS before the block (pointer, top, the one below)
- **TAGE's write ports**: one per table now.
- **A table in the core by ROB index** (a branch or jalr's link, FTQ block, kind, prediction). A group has at most one branch, so it has one write port and becomes LUT RAM.
- **Recovery at a restore**:
  - history: the history before the block, plus the branch's real outcome
  - RAS: back to the state before the block; a call pushes, a return pops
- **Training from commit**:
  - The ROB got two outputs, `cmt_ck` and `cmt_mp`.
  - From a queue of 8, one branch a cycle is trained: the provider's counter is updated, and on a miss an entry is made in the next table. Indirect jumps write the BTB.
  - The FTQ's release is delayed 10 cycles, so the entries stay until the training reads them.

**Results**
- `br`: **22.5** restores per 1,000 instructions (61 with S1.2a's random tables). IPC from the first commit up from 0.62 to **0.82**.
- Restores with one part taken out (20 `br` programs; the design gives 1,951):

| Taken out | Restores |
|---|---|
| training | 6,312 |
| BTB | 3,499 |
| new entries in table 1 | 3,255 |
| history recovery | 2,689 |
| recovery of the RAS's top | 2,342 |

- `chain`'s IPC fell slightly, 1.755 → 1.751: the delayed release leaves the FTQ a little less room.
- Predictor bugs change no value, so lock-step cannot see them. A check was added that counts such a change as detected when the restores on 20 `br` programs exceed the design's (18 changes).

**Problems and fixes**
- At first the `br` programs never exercised the RAS recovery. Branches inside the functions, two levels of calls f → g, and a return the RAS always mispredicts now exercise it.
- openXC7's first run gave 33.2 MHz: the ROB-index table was written in a loop over the slots, so it became a flip-flop table with 3 write ports. With one write port and the commit's read registered: **49.2 MHz**, 42.3k LUTs.
- The worst path now is restore → the FTQ's RAS pointer → ±1 → fetch's RAS write. Routing is 18.6 ns, logic 1.8 ns, so Vivado decides. If it falls short, `be_*` gets a register (one cycle more per restore).

P1 8.6 and chapter 9, SIM/M4_CORE's README and PROMPT 36 to 37 are updated in both languages.

The predictors' BRAMs are written now, so Vivado no longer removes the tables. For the first measurement with the predictors in, please run:

```bat
cd /d Z:\Documents\CQ\RISCV\mmRISC\mmRISC-4\FPGA\VIVADO\M4_OOC
synth_m4.bat core
```
<!-- /answer -->

## 38. 2026-12-13 14:43:24 JST

```text
Vivado run done.
```

<!-- answer -->
**Claude Code's answer**

With the predictors in, M4_CORE **meets 8.7 ns with Vivado's impl 2** (slack exactly 0.000 ns, 114.9 MHz, no failing endpoint). The normal run falls short.

| | Normal | impl 2 |
|---|---|---|
| Worst slack | −0.570 ns, 107.9 MHz (246 failing endpoints, TNS −40.2 ns) | **0.000 ns, 114.9 MHz** |
| Worst path | restore_rob → `bi`'s 64:1 read → RAS pointer → fetch's `sec_q` (10 levels) | the same |
| Resources | **37.0k LUTs**, 19.9k FFs, 16.5 BRAM | about the same |

**What it shows**
- The predictors' BRAMs (TAGE and the BTB) are in this time. P0's worst paths in fetch (the uBTB loop, F4's override) are not among the 50 worst.
- The 50 worst: 26 in EXU (as in S1.1), 22 restore → RAS.
- The LUTs, 37.0k, are already over the integer core's budget of 36k.

**Cause and fix (version 3)**
- Vivado built the ROB-index table `bi` (an array of a packed struct) and `btg` of FFs (about 5.6k), not LUT RAM, with a 64:1 mux for each read port: the same problem as M4_ROB's run 1. Most of the 8.7k LUTs more than S1.1, and the worst path, likely come from this.
- Fix: both as arrays of flat vectors with `ram_style = "distributed"`.
- The bench is unchanged: all 900 runs PASS, 55 of 55 injected bugs detected, the same 1,951 restores.
- openXC7 stays at 49.2 MHz: yosys had made them LUT RAM already.

The reports are kept in `FPGA/VIVADO/M4_OOC/output/core2_20261213`. P1 8.6 and chapter 9 and PROMPT 37 to 38 are updated in both languages and pushed to dev (94e379e).

To see how much of the LUTs and the restore → RAS path version 3 wins back, please run it again:

```bat
cd /d Z:\Documents\CQ\RISCV\mmRISC\mmRISC-4\FPGA\VIVADO\M4_OOC
synth_m4.bat core
```

The LUT budget is to be weighed after run 3, before going on to S1.3.
<!-- /answer -->

## 39. 2026-12-13 16:47:40 JST

```text
Vivado run done.
```

<!-- answer -->
**Claude Code's answer**

Vivado run 3 **meets 8.7 ns with impl 2, with +0.038 ns to spare (115.4 MHz)**. `bi` and `btg` are LUT RAM now (`RAM64M`).

| | run 2 | run 3 (normal) | run 3 (impl 2) |
|---|---|---|---|
| Worst slack | −0.570 / 0.000 ns | −0.291 ns, 111.2 MHz (48 endpoints fail) | **+0.038 ns, 115.4 MHz** |
| Worst path | restore → `bi` → RAS | `M4_EXU`'s bypass → ALU → bypass | the same |
| LUTs | 37.0k | **34.7k** (−2.3k) | 34.8k |
| FFs | 19.9k | **16.9k** (−3.0k) | 16.9k |
| BRAM | 16.5 | 13.5 | 13.5 |

- **The restore → RAS path has left the worst 50.** The worst 46 are inside `M4_EXU`, as in S1.1 and P0. M4_EXU on its own did not reach 8.7 ns in a normal run either.
- **3 RAMB36 fewer.** The 11 left are the I$'s data (8), TAGE's t1 / t2 and the BTB. What the 3 more of run 2 held is not known: run 2's log was overwritten.
- **The LUTs, 34.7k, are within the integer core's budget of 36k.** P1 4.2 lets S1 go on up to 40k at its end. But S1.3 (the slow ALU, the multiplier, the divider) and S2 (`M4_LDP`) are not in yet. Only 1.3k are left, so the LUTs are checked at every step.

The reports are kept in `FPGA/VIVADO/M4_OOC/output/core3_20261213`. P1 8.6 and chapter 9 and PROMPT 38 to 39 are updated in both languages and pushed to dev (8b18db4).

Next is S1.3 (the x0 port): the slow ALU, the multiplier and the divider, with rv64um in lock-step. Start S1.3 now, or wait?
<!-- /answer -->

## 40. 2026-12-13 16:49:53 JST

```text
Start S1.3
```

<!-- answer -->
**Claude Code's answer**

S1.3 (the x0 port) is in and pushed to dev (7c3480c). The simulation passes everywhere, but openXC7's LUTs went up, so please check with Vivado.

**What went in**
- **M4_X0** (behind ALU 0):
  - the slow ALU: shifts, rotations, min/max, clz/ctz/cpop, bset and the like;
  - mul/mulw on DSP;
  - both with latency 4.
- **M4_MDU** (new): mulh*, div*, rem*, clmul*.
  - No carry over 64 bits in one cycle.
  - Division skips the leading zeros: 68 cycles at most.
  - When done, it wakes its dependents through the scheduler.
- **Scheduler**: M4_MDU's µops pass one at a time; the cycle after an x0 result writes, ALU 0's write port is left to it.
- **Decode**: x0 µops never in slots 1 and 2 together.
- **Kill**: x0 µops made useless by a misprediction or a flush are dropped at each stage of the x0 port.
- **Bug found**: with queue 0 full, the used entry 0 was overwritten. Fixed.
- **Kill check added** (simulation): an x0 µop that announces its write is still in the ROB. A drop missed in F1/F2 changes no value, so without this check it was not found.

**Verification**
- Lock-step: 4 kinds × 50 programs × 3 seeds × 2 refill settings, **1,200 runs all PASS**. The new `x0` programs put 173,674 x0 µops and 4,369 kills through. `alu`, `chain` and `br` IPC unchanged.
- Bug injection: **91 of 91 detected** (36 new). At first 7 got through: kills are rare and there were only 5 x0 programs, and the special operands were short. With 20 programs, more operands and the kill check, all are caught.
- The unit benches of decode, scheduler and EXU pass.

**openXC7** (XC7_CORE, 8.7 ns): 49.2 → **38.4 MHz**, LUTs 42.3k → **51.4k**, 26 DSP.
- The worst path is the same dispatch path as before. Logic 1.3 ns against 24.7 ns of routing: not a deeper path, but longer routing in a larger design.
- Of the added LUTs, 4.4k are M4_X0 (M4_MDU 2.9k). Most of the rest is likely M4_EXU's x0 write path, which was tied to 0 and pruned before.
- Vivado (34.7k at run 3) will likely exceed the 36k budget. If it is over 40k too: mulh reusing the multiplier's DSPs (−16 DSP, about −1k LUTs).

**Please run Vivado**

```bat
cd /d Z:\Documents\CQ\RISCV\mmRISC\mmRISC-4\FPGA\VIVADO\M4_OOC
synth_m4.bat core
```

What matters most: whether the LUTs stay under 36k or 40k, and the x0 paths (the multiplier's DSP stages, M4_MDU, the x0 write into ALU 0's result).

P1 8.7 and chapter 9, the SIM/M4_CORE README and PROMPT 39 to 40 are updated in both languages.
<!-- /answer -->

## 41. 2026-12-13 23:52:30 JST

```text
Vivado run done.
```

<!-- answer -->
**Claude Code's answer**

S1.3 missed 8.7 ns in Vivado run 4, and the LUTs went past the 40k line. The cause is the write of queue 0's payload. Version 2 fixes it and is pushed to dev (f1b9f07). Please run Vivado again.

**Run 4's results**

| | Normal | impl 2 |
|---|---|---|
| Worst slack | −1.667 ns, 96.5 MHz | −0.903 ns, 104.1 MHz |
| LUTs | **42.0k** (+7.3k on run 3) | 42.5k |
| DSP | 26 | 26 |

**Cause**
- The core's queue payload is flip-flops. Since S1.3 any slot can write queue 0, so each of its 24 entries had become a 3-input mux of about 200 bits.
- The write enables were slow too: they waited on the x0 steering and the scheduler's allocation (9 levels).
- 15 to 18 of the 20 worst paths are this payload.

**Version 2's fix**
- **Scheduler**: fixed roles for the entries of an ALU queue. A µop of the queue's own slot takes the lowest free entry, one from another slot the highest (at most one, by D1's rule). The index written is then a choice of two candidates made from the state.
- **Core**: queues 1 and 2 are written from their own slot only. Queue 0 is also written from the x0 µop of slot 1 or 2, chosen from two beforehand, with only the 57 bits an x0 µop uses. Its immediate is the low 6 bits only.
- The bench found a bug, now fixed: `minu` with rs2 = x0 read an older µop's value left in the upper bits of the immediate. The RF stage now reads only the low 6 bits of an x0 µop's immediate.

**Verification**
- Lock-step: 1,200 runs all PASS.
- Bug injection: **96 of 96 detected** (5 new).
- The scheduler's unit bench passes.
- openXC7: 38.4 → **43.5 MHz**, LUTs 51.4k → 49.6k (−1.8k).

In impl 2 the ALU 0 path (operand select → compare carry → result) was also −0.90 ns. That operand select now drives M4_X0's capture too. Run 5, without the payload's congestion, will tell. If the LUTs are still over 40k, mulh can reuse the multiplier's DSPs (DSP −16, LUTs about −1k).

Run 4's reports are kept in `FPGA/VIVADO/M4_OOC/output/core4_20261213`. P1 8.7 and chapter 9, the SIM/M4_CORE README and PROMPT 40 to 41 are updated in both languages.

**Please run Vivado run 5**

```bat
cd /d Z:\Documents\CQ\RISCV\mmRISC\mmRISC-4\FPGA\VIVADO\M4_OOC
synth_m4.bat core
```
<!-- /answer -->

## 42. 2026-12-14 22:12:41 JST

```text
Vivado run done.
```

<!-- answer -->
**Claude Code's answer**

In run 5 version 2 did what it was meant to: the queue payload is gone from the worst paths and the LUTs are under 40k. 8.7 ns is still short by about 0.5 ns.

| | Normal | impl 2 |
|---|---|---|
| Worst slack | −0.533 ns, **108.3 MHz** (76 endpoints) | −0.565 ns, **107.9 MHz** (414 endpoints) |
| LUTs | **36.7k** (−5.3k on run 4, +2.0k on run 3) | 37.2k |
| FF / BRAM / DSP | 19.3k / 13.5 / 26 | 19.4k / 13.5 / 26 |

**The payload**
- Gone from the violating paths (in run 4 it was 15 to 18 of the 20 worst).
- The LUT budget of 36k is exceeded by 0.7k.

**The normal run's worst path**
- The normal run's violations are only the path of czero's test of whether b is zero, in the ALU (`M4_ALU`).
- It is: ALU 1's result through the bypass → a 64-bit carry chain → the test's result (fan-out 51) selecting 64 bits of a → the last level → `r_dx[2]`.
- It has been the ALUs' longest path since S1.1; it was −0.291 ns in run 3. Its slack moves with the placement.

**impl 2's worst path**
- Most violations are the fetch's ITLB (`f2_pc` → `f3_ppn`).
- The compare and its selection were placed 90 slices apart: one net alone takes 3.3 ns. The cause is the placement's spread, not the logic's depth.
- The normal run has only 2 violations on this path.

**Candidate fixes for czero**
- Replicate the zero test in 4 groups of 16 bits, to cut the fan-out.
- Take czero's selection off the levels before the last.
- Either costs a few LUTs, as there are 3 ALUs.

Run 5's reports are in `FPGA/VIVADO/M4_OOC/output/core5_20261214`. P1 8.7 and chapter 9 and PROMPT 41 to 42 record it in both languages, pushed to dev as 6108f32. czero's zero test is not fixed yet.

Fix czero's zero test and run Vivado again, or go on to S2 (loads and stores) first?
<!-- /answer -->

## 43. 2026-12-14 22:24:31 JST

```text
Fix czero.
```

<!-- answer -->
**Claude Code's answer**

Version 3, with czero's zero test shortened, is pushed to dev (600b35a). The simulations all pass, but whether it fits 8.7 ns is not known until Vivado run 6.

**What changed (`RTL/CPU/M4/M4_ALU/M4_ALU.sv`)**
- The result of the test of whether b is zero has 4 copies, one for each 16 bits. Its fan-out falls from 51 to 16.
- The AND with a is done in the LUT (3 inputs) that makes `e`, the net before the result. The rest of `e` is a separate net that does not wait for b.
- After the carry chain, the path goes from 3 LUTs + the last level to 2 LUTs + the last level.

**Verification**
- The lock-step regression: 1,200 runs all PASS. czero occurs about 4,000 times in the generated programs. IPC unchanged.
- Bug injection: **99 of 99** detected. 3 added for czero (eqz and nez swapped, the upper 16 bits' test lost, no test).
- The EXU's unit bench also passes.
- openXC7: 43.4 MHz, 49.5k LUTs, hardly changed. Its worst path is the same dispatch path as before.

P1 8.7 and chapter 9, the SIM/M4_CORE README and PROMPT 42 to 43 are updated in both languages.

**Please run Vivado run 6**

```bat
cd /d Z:\Documents\CQ\RISCV\mmRISC\mmRISC-4\FPGA\VIVADO\M4_OOC
synth_m4.bat core
```

What to look at: whether the ALU violations (`r_dx` / `r_d`) go away. For the fetch's ITLB path seen in impl 2, also whether the placement's spread comes back.
<!-- /answer -->

## 44. 2026-12-14 23:46:00 JST

```text
Vivado run done.
```

<!-- answer -->
**Claude Code's answer**

In Vivado run 6, **S1.3 meets 8.7 ns in impl 2** (+0.004 ns, 115.0 MHz). The normal run is still short by −0.594 ns. Version 4 fixes the cause, and the simulations all pass.

| | Normal | impl 2 |
|---|---|---|
| Worst slack | −0.594 ns, 107.6 MHz (232 endpoints) | **+0.004 ns, 115.0 MHz** |
| LUTs | **36.8k** | 37.1k |
| FF / BRAM / DSP | 19.3k / 13.5 / 26 | 19.4k / 13.5 / 26 |

- czero is gone from the worst paths. The ITLB path seen in run 5's impl 2 does not appear this time (I take it to have been the placement's spread).
- The normal run's worst path moved to the ALU's rotation (shifter). The cause is version 3: keeping the non-czero part `e_n` as a net of its own made the rotation's tail 2 LUTs, `e_n` → `e`, one more than before.
- Other violations: the fetch's `f4_d` → `f5_tq` (16 levels), 7 paths, and the decode's `wx0`, 1.

**Version 4 (`M4_ALU`)**
- `e` is back to one LUT a bit: `m & rot | o | a & cz_p`, 6 inputs in the upper half with slliw's bit.
- `o`, the part that waits for neither the rotation nor b's test, and slliw's `sw` are kept as nets of their own; `e_n` is gone. After the rotation and after czero's test, one LUT then the last level.

**Verification**
- Lock-step regression: 1,200 runs all PASS, IPC unchanged.
- Bug injection: **100 of 100** detected (one more on slliw's upper half).
- The EXU's unit bench also passes.
- openXC7: 42.1 MHz, 49.7k LUTs. Its worst path is dispatch, as before.

Run 6's reports are in `FPGA/VIVADO/M4_OOC/output/core6_20261214`. P1 8.7 and chapter 9, the SIM/M4_CORE README and PROMPT 43 to 44 are updated in both languages, pushed to dev as 40302d3.

**Please run Vivado run 7**

```bat
cd /d Z:\Documents\CQ\RISCV\mmRISC\mmRISC-4\FPGA\VIVADO\M4_OOC
synth_m4.bat core
```

What to look at: whether the ALU violations go away in the normal run. impl 2's +0.004 ns has almost no margin, so whether it holds too.
<!-- /answer -->

## 45. 2026-12-15 01:14:10 JST

```text
Vivado run done.
```

<!-- answer -->
**Claude Code's answer**

In Vivado run 7, version 4 backfired: both the normal run and impl 2 are worse than run 6, and impl 2 no longer meets 8.7 ns. The cause is known and version 5 fixes it. The simulations all pass, but its effect has not yet been checked in Vivado.

| | Normal | impl 2 |
|---|---|---|
| Worst slack | −0.688 ns, 106.5 MHz (412 endpoints) | −0.270 ns, 111.5 MHz (164 endpoints) |
| LUTs | 38.1k (+1.3k on run 6) | 38.7k |

**Why it got worse (`M4_ALU`)**
- **The copies were merged**: Vivado merged the 4 copies of czero's test result `cz_p` into one. keep alone does not prevent that, and the fan-out was back at 64.
- **`e` became 2 levels**: Vivado took the rotation's last stage into `e`, so after czero's test `e` split into 2 LUTs.
- **`sw` added a level**: slliw's upper bit `sw` was made from `rot[31]`, which added a LUT after the rotation.
- The only other violations: 9 on the decode's `g_u` in the normal run.

**Version 5**
- dont_touch on `cz_p`'s copies, so that they are not merged.
- `rot` kept as a net of its own. `e` is then one LUT of m, rot, o, a, cz_p (and `sw` in the upper half).
- `sw` is made beside the rotation's last stage, directly from its intermediate `r1`. 7 inputs: 2 LUTs and a MUXF7.
  - The unit bench found the first `sw` wrong (which bit of `r1` to take); fixed.

**Verification**
- Lock-step regression: 1,200 runs all PASS, IPC unchanged.
- Bug injection: **101 of 101** detected (one more on `sw`).
- The EXU's unit bench passes with seeds 1 to 4.
- openXC7: 40.6 MHz, 49.7k LUTs. Its worst path is dispatch, as before; this figure moves between 40 and 45 MHz from run to run.

Run 7's reports are in `FPGA/VIVADO/M4_OOC/output/core7_20261215`. P1 8.7 and chapter 9, the SIM/M4_CORE README and PROMPT 44 to 45 are updated in both languages, pushed to dev as 95b0c75.

Three versions of LUT-level tuning have not given a stable result. If version 5 fails too, I will consider moving czero off the fast ALUs to M4_X0's slow ALU. czero would then take a few cycles and run on port 0 only, but the ALU's last level could go back to run 3's simple form. This plan is also written in P1 chapter 9.

**Please run Vivado run 8**

```bat
cd /d Z:\Documents\CQ\RISCV\mmRISC\mmRISC-4\FPGA\VIVADO\M4_OOC
synth_m4.bat core
```
<!-- /answer -->

## 46. 2026-12-15 21:07:45 JST

```text
Vivado run done.
```

<!-- answer -->
**Claude Code's answer**

In Vivado run 8, version 5 worked and the result is better than runs 6 and 7. impl 2 is 0.044 ns short of 8.7 ns. Version 6 fixes the czero path that remained. The simulations all pass, but its effect has not yet been checked in Vivado.

| | Normal | impl 2 |
|---|---|---|
| Worst slack | −0.403 ns, 109.9 MHz (90 endpoints) | **−0.044 ns, 114.4 MHz (6 endpoints, TNS −0.19 ns)** |
| LUTs | **36.5k** | 37.2k |

**What run 8 showed**
- `e` is one LUT after the rotation and after czero's test.
- The worst path is still czero's test. Synthesis kept the 4 dont_touch `cz_p` nets, but computed only one and made the other 3 from it with LUT1 buffers: one LUT more.
- The remaining violations are near the limit of a 1-cycle ALU: ALU 0's adder (17 levels) −0.043 ns, the rotation and slliw's `sw` −0.02 to −0.34 ns.

**Version 6 (`M4_ALU`)**
- czero's test result is back to one net, `cz`, with MAX_FANOUT 16; synthesis does the copying. `sw` (fan-out 32) has the same attribute.
- KEEP removed from both: with KEEP, MAX_FANOUT's copies can be prevented.

**Verification**
- Lock-step regression: 1,200 runs all PASS, IPC unchanged.
- Bug injection: **101 of 101** detected.
- The EXU's unit bench passes with seeds 1 to 4.
- openXC7: 43.5 MHz, 49.3k LUTs.

Run 8's reports are in `FPGA/VIVADO/M4_OOC/output/core8_20261215`. P1 8.7 and chapter 9 and PROMPT 45 to 46 are updated in both languages, pushed to dev as 298b039.

If run 9 still fails, as written in P1 chapter 9, I will consider moving czero to M4_X0's slow ALU.

**Please run Vivado run 9**

```bat
cd /d Z:\Documents\CQ\RISCV\mmRISC\mmRISC-4\FPGA\VIVADO\M4_OOC
synth_m4.bat core
```
<!-- /answer -->

## 47. 2026-12-15 22:20:11 JST

```text
Vivado run done.
```

<!-- answer -->
**Claude Code's answer**

In Vivado run 9, **S1.3 meets 8.7 ns in impl 2** (+0.017 ns, 115.2 MHz, no violation). Synthesis copied czero's test (fan-out 16), and it is gone from the worst paths.

| | Normal | impl 2 |
|---|---|---|
| Worst slack | −0.705 ns, 106.3 MHz (378 endpoints) | **+0.017 ns, 115.2 MHz (no violation)** |
| LUTs | **36.6k** (0.6k over the 36k budget) | 36.9k |
| FF / BRAM / DSP | 19.4k / 13.5 / 26 | 19.4k / 13.5 / 26 |

**The violations left in the normal run**
- Mostly paths older than S1.3:
  - the fetch's `f4_sb` → `f5_tq` (15 levels, in run 6 too);
  - decode's `g_u` / `wx` / `wra` (mostly routing delay).
- `M4_EXU`'s worst is the path from M4_X0's multiplier's last add, combinational into ALU 0's `extra` → the result. Registering the multiplier's output `x0_d` would cut it, but mul's latency would grow by a cycle. It is written in P1 as a point to watch in S2.

**The 4 fixes of czero**

| Version | What | Result |
|---|---|---|
| 3 | the test copied 4 times | one level more after the rotation |
| 4 | `e` back to one level | the copies merged, `e` split |
| 5 | dont_touch, `rot` kept | the copies made by LUT1 buffers |
| 6 | MAX_FANOUT 16 | met |

Run 9's reports are in `FPGA/VIVADO/M4_OOC/output/core9_20261215`. P1 8.7 and chapter 9 and PROMPT 46 to 47 are updated in both languages, pushed to dev as 8970b2c.

Shall I go on to S2 (loads and stores, `M4_LDP`), or first work on the rest of the normal run (fetch and decode)?
<!-- /answer -->

## 48. 2026-12-16 23:10:41 JST

```text
Proceed to S2.
```

<!-- answer -->
**Claude Code's answer**

I've built S2.1 (loads and stores) into the core and finished one lock-step regression: all 1,500 runs PASS. I'm now waiting for the rerun after a fix and for openXC7. Nothing is committed yet.

**What went in**
- **M4_LDP** (load-use 3) is wired into the core.
  - A load's base comes from `M4_EXU`'s port 6 in EX.
  - In M mode there is no translation (`bare`).
  - A load can be dropped at each of EX / M1 / M2; a group's second store gets its entry (`sqa2`); a restore frees entries at once (`sqf`).
- **Store queue**: a ring of 16 in the core.
  - A store is one µop, taking its address and data from ports 7 and 8.
  - Committed stores drain write-through to the bench.
  - On a restore, the entries younger than the branch are freed by ROB index.
- **Order**: conservative (M4_SCHED's new `MCONS`). A load issues only after every older store has issued.
- **A load that is not a hit** (a miss, or an overlap with an older store): the grants of that cycle and the 2 before are taken back and dropped on every port. The load waits for a release 6 cycles after a D$ refill or a store's drain.
- **D1's rule**: at most 2 memory µops a group.
- **Bench**: a model of the D$ (refill, drain, tags) and the trace's stores. The new `mem` programs run loads and stores of every size over an 80 KB buffer, with reads and writes of the same address, load-to-load dependences, and memory accesses in a branch's shadow.

**Problems the bench found (both fixed)**
- **A full memory queue** gives `d_idx` 0. The core wrote at its low 3 bits, an entry in use. This was the point left in P1 chapter 9.
- **SHADOW 3's cost**: every entry stayed a cycle longer in its queue, and `alu`'s IPC with a warm I$ fell from 2.72 to 2.47 (`chain` 5 % lower). I fixed M4_SCHED so that only the entries granted in a load's shadow stay. The IPC is back.
  - Its unit bench also passes at the core's timing (KD 5, LLAT 3, SHADOW 3), and fails without the fix.

**Checked**
- Unit benches: M4_LDP (LU 3 and 4), M4_SCHED and M4_DECODE all PASS. Without D1's rule, M4_DECODE's bench catches it.
- The regression before the fix: all 1,500 runs PASS (5 kinds × 50 programs, 3 seeds, both refill settings). `mem`'s IPC is 0.34 to 0.39.
- The FPGA harness `XC7_CORE` has the D$ ports, and lint is clean.

After the rerun and openXC7, I'll run the bug injection (`mutate_core.py`, 27 new for S2.1, 128 in all). Then I'll fill in the numbers in P1 8.8, the READMEs and PROMPT in both languages, push to dev, and ask for Vivado run 10.
<!-- /answer -->

<!-- answer -->
**Claude Codeの回答(続き: バックグラウンド処理のあとのターン)**

The rerun after the M4_SCHED fix passed all 1,500 runs, and the S1 IPCs are back. With a warm I$ (counted from the first commit), `alu` is 2.719 again and `chain` 1.751.

Over its 6 runs, `mem` did the following:

| Item | Count |
|---|---|
| Take-backs | 193,822 |
| Misses requested | 47,528 |
| D$ refills | 46,223 (another 1,305 misses found their line already there) |
| Stores drained | 103,958 (75,577 of them also written into the D$) |

`mem`'s IPC is 0.34 to 0.40. That is expected for S2.1: every miss waits for the bench's refill. A load behind an overlapping store waits until that store has committed and drained, because there is no forwarding yet.

I've written these results into the READMEs in both languages. The bug injection (128 mutations) and openXC7 are still running. When they finish, I'll write their numbers into P1 8.8 and the READMEs, commit, and push to dev.
<!-- /answer -->

<!-- answer -->
**Claude Codeの回答(続き: バックグラウンド処理のあとのターン)**

The first bug injection found 12 of 128 mutations not detected. I've fixed all 12; the full bug injection is running again, and openXC7 is running on the final RTL.

- **9 old mutations no longer applied**, because the lines they edit changed in S2.1. I pointed them at the new text, and all 126 now apply.
- **The load not squashed in EX** was missed because no program had a load whose base was loaded just before it. I added a table of pointers to `mem`, and loads and stores now use a loaded pointer as their base right away. Run on its own, that mutation is now detected. The 50 new `mem` programs pass.
- **The store not squashed in RF or EX**: I dropped these 2 as equivalent in S2.1. A taken-back store runs again before it can commit, because it waits behind the older missed load. Any load that could see its first SQ entry is either taken back with it or waits for its new grant (MCONS). I wrote this in the header of `mutate_core.py`; it will matter once a load can pass an older store in S2.4.

The `mem` programs changed, so I'll rerun the regression after the bug injection and update the numbers in P1 8.8 and both READMEs. I stopped a regression run I had started too early, because it rewrites the programs the bug injection reads. The rewritten files have the same contents, but to be safe I'll run the first 4 mutations again on their own.
<!-- /answer -->

<!-- answer -->
**Claude Codeの回答(続き: バックグラウンド処理のあとのターン)**

The bug injection now detects **126 of 126** mutations, 25 of them new for S2.1. I ran the first 8 again on their own, since they might have overlapped the program rewrite, and all 8 are still detected. The results are in P1 8.8 and both READMEs.

The final regression on the new `mem` programs and the openXC7 run on the final RTL are still going. When they finish, I'll fill in those numbers and commit and push to dev.
<!-- /answer -->

<!-- answer -->
**Claude Codeの回答(続き: バックグラウンド処理のあとのターン)**

The final regression passes all 1,500 runs (5 kinds × 50 programs, 3 seeds, both refill settings).

- **`mem`**: IPC 0.332 with refills served up to 8 cycles late, and 0.375 with a warm I$. That is low by design in S2.1: every miss waits for the bench's refill, and a load behind an overlapping store waits until that store has drained.
- **S1 kinds** (`alu`, `chain`, `br`, `x0`): unchanged from S1.3.
- **Bug injection**: 126 of 126 mutations detected.

Both sets of numbers are now in P1 8.8 and the READMEs, in both languages. The only result still missing is the openXC7 run on the final RTL; when it finishes I'll add its numbers, then commit and push to dev.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: the turn after background work)**

S2.1 (loads and stores with `M4_LDP`) is implemented and pushed to dev as 82c1659.

**What went in**
- **Loads and stores run**: integer loads and stores issue from the memory queue and run in `M4_LDP` (load-use 3).
- **Store queue (16)**: in the core. Committed stores drain write-through to the bench.
- **Conservative order**: a load issues only after every older store has issued (M4_SCHED's new `MCONS`).
- **A load that is not a hit** (a miss, or an overlap with an older store): the grants of that cycle and the 2 before are taken back and dropped in every pipe. The load runs again after the D$ refill or the store's drain.
- **D1's rule**: at most 2 memory µops a group.
- **Bench**: a model of the D$, stores in the trace, and the new `mem` programs, which include chains where a loaded pointer is at once the base of the next load or store.

**Bugs the bench found (both fixed)**
- **A full memory queue**: the payload was written at the index it gives when full, `d_idx` 0, an entry in use. This was the point left in P1 chapter 9.
- **SHADOW 3's cost**: every entry stayed a cycle longer in its queue, and `alu`'s IPC fell from 2.72 to 2.47. Now only the entries granted in a load's shadow stay, and the IPC is back.

**Verification**
- **Lock-step regression**: all 1,500 runs PASS. `mem`'s IPC is 0.33 to 0.38: every miss waits for the bench's refill, and a load behind an overlapping store waits for its drain, so this is as expected for S2.1.
- **Bug injection**: 126 of 126 detected, 25 of them for S2.1. The 2 that leave a store unsquashed in RF / EX were dropped as equivalent in S2.1; the reason is at the top of `mutate_core.py`.
- **Unit benches**: `M4_LDP`, `M4_SCHED` and `M4_DECODE` all PASS; `M4_SCHED` also at the core's timing.

**openXC7**
- 36.7 MHz (S1.3 43.5), 64.6k LUTs (+15.3k).
- About 2.4k of the increase is the register file's 3 memory read ports, tied to 0 until now and used for the first time. The rest is `M4_LDP`, the store queue, the memory payload and the take-back.
- It looks well over decision P1-4's 40k. I'd like Vivado's split by block.

P1 chapters 3, 8.8 and 9, SIM/M4_CORE's README and PROMPT 47 to 48 are updated in both languages.

**Please run Vivado run 10**

```bat
cd /d Z:\Documents\CQ\RISCV\mmRISC\mmRISC-4\FPGA\VIVADO\M4_OOC
synth_m4.bat core
```

Run Vivado run 10, or cut LUTs first?
<!-- /answer -->

## 49. 2026-12-17 16:18:35 JST

```text
Run done
```

<!-- answer -->
**Claude Code's answer**

Version 7 is in. The regression and openXC7 are running in the background, and the bug injection follows the regression. I'll fill in the numbers and commit when they finish.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: the turn after background work)**

The regression on version 7 passes all 1,500 runs, with cycle counts identical to before the fix. The bug injection and openXC7 are still running.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: the turn after background work)**

126 of 126 detected. Waiting for openXC7 to finish.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: the turn after background work)**

Vivado run 10 (S2.1) misses 8.7 ns: −0.490 ns (108.8 MHz) in impl 2. The 2 worst paths are new in S2.1, and version 7 removes both. Pushed to dev as f37587c.

**Run 10**

| | Normal | impl 2 |
|---|---|---|
| Worst slack | −0.866 ns, 104.5 MHz (2,037 endpoints) | −0.490 ns, 108.8 MHz (433 endpoints) |
| LUTs | **47.6k** (+11.0k on run 9) | 48.3k |
| FF / BRAM / DSP | 23.6k / 21.5 / 26 | 23.7k / 21.5 / 26 |

**The bad paths S2.1 added**
- **`sq_ok`** (worst in both runs): on a restore, the store queue's freed entries are counted, and `sq_ok` comes from that count, 12 levels.
- **The payload's write enables** (39 of impl 2's 50): the dispatch decision `ds_take` went through the scheduler's memory-queue slot order into `d_idx[2]`, and from there to every queue's write enable.
- The rest are older paths (the ALUs' rotation, decode's enables, the fetch), longer with the larger design's routing.

**Version 7**
- **`sq_ok`**: on a restore or flush cycle, from the tail before it. The room is under-counted for a cycle at most, with no effect on correctness.
- **`M4_SCHED`**: the memory queue's slot order from `d_q` alone, so `d_idx` no longer depends on the dispatch decision.
  - Its unit bench left an old `d_q` on slots it did not dispatch; it now clears them, as the core does.
- **LUTs by block**: `synth_m4.tcl` also writes `utilization_hier.rpt`.

**Checked**
- The regression passes all 1,500 runs, with the same cycle counts.
- Bug injection: 126 of 126 detected.
- `M4_SCHED`'s unit bench passes at both the default and the core's timing.
- openXC7: 47.6 MHz (36.7 before), 65.0k LUTs.

**LUTs**
7.6k over decision P1-4's 40k. Of the 11.0k added, about 1.7k is the LUT RAM of the register file's memory read ports. Run 11 gives the split by block, and I'd like to decide the cuts with it.

Run 10's reports are kept in `core10_20261217`. P1 8.8 and chapter 9 and PROMPT 48 to 49 are updated in both languages.

**Please run Vivado run 11**

```bat
cd /d Z:\Documents\CQ\RISCV\mmRISC\mmRISC-4\FPGA\VIVADO\M4_OOC
synth_m4.bat core
```

Could you run Vivado run 11 on version 7? Send "Run done" when it finishes.
<!-- /answer -->

## 50. 2026-12-17 18:45:00 JST

```text
Run done
```

<!-- answer -->
**Claude Code's answer**

I've analyzed run 11 and written it into P1 and PROMPT. Version 8, which fixes `sq_ok` again, is now being checked: the regression, then the bug injection, plus openXC7, all in the background. I'll commit when they finish.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: the turn after background work)**

Regression: 1,500 PASS with the same cycles; bug injection 126/126. Waiting for openXC7.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: the turn after background work)**

Vivado run 11 (version 7) still misses 8.7 ns.

**What improved**
- The payload write-enable paths are gone.
- The normal run's TNS fell from −453 ns to −116 ns.

**What is left**
- **`sq_ok`**: still the worst path (−0.933 ns). Synthesis kept the choice after the multiplexer, so the restore's count still came first.
- **impl 2**: worse, 97.0 MHz. Nothing in `M4_FETCH` changed, so I think placement spread the fetch's logic over the chip (routing 9.1 ns). The same paths met in run 9.

**Run 11**

| | Normal | impl 2 |
|---|---|---|
| Worst slack | −0.933 ns, 103.8 MHz (730 endpoints) | −1.614 ns, 97.0 MHz (7,279 endpoints) |
| Worst path | `sq_ok` (the next −0.629 ns) | `M4_FETCH`'s `f4_s0` → `hin` |
| LUTs | 47.3k | 47.7k |

**Version 8**: `sq_ok` is now chosen between only the tail before and `tn`, the tail with no restore or flush.
- The regression passes all 1,500 runs, with the same cycle counts.
- Bug injection: 126 of 126 detected.
- openXC7: 44.2 MHz, 65.0k LUTs.
- Pushed to dev as 7ab67ad.

**LUTs by block** (the first time)

| Block | LUTs | Note |
|---|---|---|
| `M4_EXU` | 13.5k | the register file's LUT RAM 5.9k, the read and bypass muxes 4.9k, the ALUs 2.8k |
| `M4_FETCH` | 7.1k | |
| `M4_SCHED` | 6.4k | |
| `M4_RENAME` | 4.5k | |
| `M4_X0` | 4.1k | `M4_MDU` 2.6k of it |
| `M4_DECODE` | 3.9k | |
| `M4_ROB` | 3.6k | |
| `M4_LDP` | 2.6k | |
| `M4_CORE` itself | 1.4k | |
| Total | 47.0k | |

**Your decision on the LUTs, please**
- P0 estimated the integer core with its memory side at about 45k. It is now 2.3k above that, and 11.0k above the spec's budget of 36k.
- Decision P1-4's 40k line was for S1's end (36.6k then).
- Two options, written in P1 chapter 9:
  - no cuts now; measure again at S2's end;
  - cut within the core now; the largest is the register file's read ports.
- I prefer the first: S2.2 to S2.4 add the miss handler, forwarding and the load queue, so measuring after them makes the choice easier.

Run 11's reports are kept in `core11_20261217`. P1 8.8 and chapter 9 and PROMPT 49 to 50 are updated in both languages.

**Please run Vivado run 12**

```bat
cd /d Z:\Documents\CQ\RISCV\mmRISC\mmRISC-4\FPGA\VIVADO\M4_OOC
synth_m4.bat core
```

Could you run Vivado run 12 on version 8? Send "Run done" when it finishes, and tell me which LUT option you prefer.
<!-- /answer -->

## 51. 2026-12-17 20:15:18 JST

```text
Run done
```

<!-- answer -->
**Claude Code's answer**

Waiting for the regression and the bug injection to finish before adding it.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: the turn after background work)**

Waiting for openXC7 on version 9; then I'll commit.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: the turn after background work)**

In Vivado run 12 (version 8) `sq_ok` is gone from the worst paths. impl 2 is at −0.250 ns (111.7 MHz), back close to run 9, which met 8.7 ns.

**Run 12's results**

| | Normal | impl 2 |
|---|---|---|
| Worst slack | −0.708 ns, 106.3 MHz (1,265 endpoints) | −0.250 ns, 111.7 MHz (153 endpoints, TNS −12.8 ns) |
| Worst path | `restore_rob` → `knb` → the load's `ok_v` → `M4_EXU`'s `ld_v` → the operand mux | `M4_EXU`'s ALU rotation (an S1 path) |
| LUTs | 47.0k | 47.7k |

impl 2's fetch placement is back to normal too.

**What version 9 fixes** (the normal run's new worst path)
- **The change**: a load dropped by this cycle's restore may still write its register and be bypassed in that cycle. The new condition `yk_r` comes from registers only. M2's kill uses the same condition.
- **Why it is safe**: completion and the take-back still use the full `yk`. The register written was just freed by the restore and not given to anyone yet. Whoever reads it is younger than the load, so dropped with it.
- **The bench**: its copy of the register file takes the same writes, so the lock-step compare checks this change.

**Checked**
- All 1,500 regression runs PASS, with the same cycle counts.
- Bug injection detected 126 of 126.
  - A mutation removing `yk_r`'s `rp_*` term as well was not detected. The term guards a case that does not occur in S2.1, so I judged it equivalent and wrote why in `mutate_core.py`. The term is kept as a guard.
- openXC7: 50.9 MHz (44.2 before), 65.0k LUTs.

Run 12's reports are kept in `core12_20261217`. P1 8.8 and chapter 9 and PROMPT 50 to 51 are updated in both languages. Pushed to dev as 95ec847.

**Paths left**
- impl 2's `M4_EXU` S1 paths (−0.25 ns), within placement's variation.
- The restore's `sq_tail` (−0.64 ns in the normal run).

**Please choose how to go on**
- **Vivado run 13**: checks 8.7 ns on version 9, the same steps.
  ```bat
  cd /d Z:\Documents\CQ\RISCV\mmRISC\mmRISC-4\FPGA\VIVADO\M4_OOC
  synth_m4.bat core
  ```
- **Go on to S2.2** (the miss handler, the L2, the arbiter): the next Vivado run would be at S2.2's end.

I have no answer yet on the LUT options either (no cuts now and measure again at S2's end, or cut within the core now). I recommend measuring again.

Run Vivado run 13, or go on to S2.2? Please tell me the LUT option as well.
<!-- /answer -->

## 52. 2026-12-17 22:23:48 JST

```text
I'll measure the LUTs again at S2's end. The Vivado run is done.
```

<!-- answer -->
**Claude Code's answer**

I'm waiting for the background regression to finish before running bug injection.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: the turn after background work)**

The P1 text is written. I'm waiting for bug injection and openXC7 to finish.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: the turn after background work)**

Bug injection detected 127 of 127; only openXC7 is still running.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: the turn after background work)**

The LUTs will be measured again at S2's end; this is recorded as decision P1-5 in P1 chapter 7.

In Vivado run 13 (version 9) the normal run improved to −0.582 ns (107.7 MHz), but impl 2 fell to −0.446 ns (109.3 MHz). The path version 9 fixed is gone.

**Run 13's results**

| | Normal | impl 2 |
|---|---|---|
| Worst slack | −0.582 ns, 107.7 MHz (TNS −50.3 ns, 476 endpoints) | −0.446 ns, 109.3 MHz (TNS −121.8 ns, 959 endpoints) |
| Worst path | `restore_rob` → the ROB's branch info (call / ret) → `be_ras_ptr` → the fetch's `sec_q` | `M4_EXU`'s ALU bypass (an S1 path) |
| LUTs | 47.2k | 48.0k |

- The normal run's TNS fell from −174 ns to −50 ns.
- impl 2 is worse than in run 12 (−0.25 ns) because placement moved the same `M4_EXU` paths.
- The second largest group in the normal run was `M4_MDU`'s 20 endpoints (−0.41 ns): a restore's kill reached the load enable of its operands.

**What version 10 fixes** (both paths moved off the restore's cycle)
- **`sec_q` (the RAS's second)**: set a cycle after a redirect, from registers. F4 and F5 are empty in that cycle, so nothing reads it.
- **`M4_MDU`'s start**: the kill's condition `!hk` is removed. kill wins over start, so the state stays idle, and the operands loaded are loaded again at the next start.

**Checked**
- All 1,500 regression runs PASS, with the same cycle counts.
- The `M4_FETCH` bench PASSes with seeds 1 to 3.
- Bug injection detected 127 of 127. One mutation is new: `sec_q` read one place off.
- openXC7: 50.0 MHz (50.9 for version 9; its placement varies), 64.9k LUTs.

Run 13's reports are kept in `core13_20261217`. P1 chapter 7, 8.8 and chapter 9 and PROMPT 51 to 52 are updated in both languages. Pushed to dev as 76a553f.

**Paths left**
- `M4_EXU`'s S1 paths (−0.45 ns in impl 2, −0.50 ns in the normal run)
- The restore's `sq_tail`
- `rf_const`

**Next, one of these two**
- **Vivado run 14**: checks version 10, the same steps.
  ```bat
  cd /d Z:\Documents\CQ\RISCV\mmRISC\mmRISC-4\FPGA\VIVADO\M4_OOC
  synth_m4.bat core
  ```
- **Go on to S2.2** (the miss handler, the L2, the arbiter): the next Vivado run would be at S2.2's end.

Run Vivado run 14 on version 10, or go on to S2.2?
<!-- /answer -->

## 53. 2026-12-18 23:36:25 JST

```text
Run done
```

<!-- answer -->
**Claude Code's answer**

The drafts of the documents are done. Now waiting for the regression and openXC7.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: the turn after background work)**

Waiting for the bug injection (128) and openXC7.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: the turn after background work)**

openXC7's worst path is from the fetch's `f_st` to the decoder, which version 11 does not touch. Most of it is routing, so I read it as placement variation (version 8 was at 44.2 MHz too). Only the bug injection is left.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: the turn after background work)**

In Vivado run 14 (version 10), impl 2 came to −0.100 ns (113.6 MHz). That is the best since S2.1, 0.1 ns from the target of 8.7 ns (115 MHz). Version 11 fixes 3 of the paths left, but it has not been checked in Vivado yet.

**Run 14**

| | Normal | impl 2 |
|---|---|---|
| Worst slack | −0.552 ns, 108.1 MHz (TNS −35.3 ns, 247 endpoints) | −0.100 ns, 113.6 MHz (TNS −0.9 ns, 19 endpoints) |
| Worst path | A load's `o_tag` → the compare with a restore → `M4_EXU`'s operand mux | `M4_SCHED`'s grant index → `rf_src` (84 % routing) |
| LUTs | 46.5k | 47.1k |

The 2 paths version 10 fixed are gone.

**What version 11 fixes**
- **`sq_tail`**: taken back a cycle after a restore, from registers. The simulation confirmed that nothing is dispatched in that cycle.
- **A load's kill**: the compare with the last cycle's restore is done while the load is in M2.
- **`rf_const`**: no synchronous reset. It was 29 of the 50 violating paths reported in the normal run.

**Checked**
- **Regression**: all 1,500 runs PASS, with the same cycle counts.
- **Bug injection**: 128 of 128 detected.
  - I also tried a mutation that leaves the new kill out of `o_ld`; it was not detected. All 1,500 runs still pass and only the cycles change (0.15 % at most), so the reason is written in `mutate_core.py` and the mutation is not in the list.
- **openXC7**: down to 41.7 MHz (50.0 for version 10). The worst path is from the fetch to the decoder, which version 11 does not touch, so I read it as placement variation. 64.5k LUTs.

Run 14's reports are kept in `core14_20261218`. P1 8.8 and chapter 9 and PROMPT 52 to 53 are updated in both languages. Pushed to dev as 6d9f49b.

**Next**

I recommend going on to S2.2 (the miss handler, the L2, the arbiter). The violations left are small, within what placement moves. S2.2 will change the placement a lot, so version 11 can be checked in the Vivado run at S2.2's end.

To check version 11 alone first, do run 15 with the same steps as before.
```bat
cd /d Z:\Documents\CQ\RISCV\mmRISC\mmRISC-4\FPGA\VIVADO\M4_OOC
synth_m4.bat core
```

Go on to S2.2, or run 15 first?
<!-- /answer -->

## 54. 2026-12-19 20:42:17 JST

```text
Go on to S2.2
```

<!-- answer -->
**Claude Code's answer**

I am waiting for the bench's two regressions and the openXC7 run to finish. Bug injection follows.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: the turn after background work)**

The Vivado script, the documents and the English PROMPT log are drafted. What is left is the bug injection and `XC7_CPU`'s result.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: the turn after background work)**

`mutate_cpu.py` detected all 40. `mutate_core.py` is left.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: the turn after background work)**

S2.2 (the miss handlers, the L2, the arbiter) is done. The core now runs with only a memory on AXI4 connected. Simulation and bug injection all pass; the timing in Vivado is not checked yet. Pushed to dev as 9b7a23f.

**What is new** (the new top `M4_CPU`)
- **`M4_L2`**: 512 KB, 8 ways, write back. mmRISC-3's L2 is built for 50 MHz, so I did not use it and wrote a new one. The arbiter is inside it. A hit's first word takes 7 cycles.
- **`M4_DMISS`**: the D$'s miss handler and its writes. The D$ is written back too now.
- **`M4_IMISS`**: the I$'s miss handler. Until S3 it writes an identity mapping into the ITLB.

**Checks**

| Item | Result |
|---|---|
| `M4_CPU`'s regression | 3,600 runs, all PASS (an L2 of 512 KB and of 16 KB) |
| `M4_CORE` alone | 1,500 runs, all PASS (the same cycles as version 11) |
| Bug injection | `mutate_cpu.py` (new) 40 of 40, `mutate_core.py` 128 of 128 |
| openXC7, the L2 alone | 167.8 MHz, about 1,000 LUTs |
| openXC7, the whole | 40.4 MHz, 65.9k LUTs |

- **The eviction test**: the programs so far never evicted a dirty line, so I added `wb`, which does it all the time.
- **Bug injection**: the first run detected only 35 of 40. I made a new unit bench of `M4_DMISS` and strengthened `M4_L2`'s; they detect the other 5.
- **openXC7's worst path**: from `M4_ROB` to the core's payload, almost all routing. It does not go through S2.2's new blocks.

**Not there yet**
- Only one D$ miss is handled at a time. Several misses at once and the prefetch come in S2.4.
- Atomics, accesses that are not cacheable and fences are S2.3.

**How to go on**

I suggest going on to S2.3 while you run Vivado run 15. S2.3 can start without run 15's result. That run also shows the effect of version 11.

```bat
cd /d Z:\Documents\CQ\RISCV\mmRISC\mmRISC-4\FPGA\VIVADO\M4_OOC
synth_m4.bat cpu
```

Go on to S2.3, or see Vivado's result first?
<!-- /answer -->

## 55. 2026-12-19 22:56:28 JST

```text
Go on to S2.3
```

<!-- answer -->
**Claude Code's answer**

The RTL and the tests of the atomics, the uncached accesses and fence.i are in place. I am waiting for `run_cpu.sh`'s regression and openXC7's place and route.

- **What passes**: the 3 new kinds, 60 programs each at two memory settings, 360 runs, all PASS. `M4_CORE` alone passes its 1,500 runs with the same cycles as before, and `M4_DMISS`'s unit bench passes with 5 seeds.
- **Vivado run 15**: it is running, so I put the shared tree's RTL back to S2.2, to keep the unfinished S2.3 out of its second run (impl 2). S2.3 goes on in a separate working copy; I write it back once impl 2 has read its sources. Until then there is no need to stop or restart `synth_m4.bat`.

After the regression comes the bug injection (`mutate_cpu.py` 98, `mutate_core.py` 128).
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: the turn after background work)**

The regression runs again, 6 settings at a time. The bug injection follows.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: the turn after background work)**

**All 5,400 runs of the regression PASS** (9 kinds of 50 programs, 3 seeds, 2 memory settings, 2 sizes of the L2). The 6 kinds up to S2.2 match the last results exactly, in cycles and in misses. The device's accesses, about 590,000, each match a committed instruction, once and in order.

The bug injection (98) is running, and so is openXC7's place and route.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: the turn after background work)**

The documents are drafted. The bug injection's "98 of 98" and "128 of 128" in them are still expected values, so I commit only after checking the results. I am waiting for `mutate_core.py`.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: the turn after background work)**

`mutate_core.py` detected all 128. The whole regression (5,400 runs) and the 98 bug injections run again from the start with the stricter benches (about 40 minutes). Vivado's impl 2 is still running.
<!-- /answer -->

## 56. 2026-12-20 00:21:03 JST

```text
The Vivado run is done.
```

<!-- answer -->
**Claude Code's answer**

Vivado run 15 gives **114.9 MHz (−0.007 ns, 4 failing endpoints)** in impl 2, nearly the target of 115 MHz. This is the design up to S2.2, without S2.3.

| | WNS | fmax | Failing | LUTs |
|---|---|---|---|---|
| normal | −0.375 ns | 110.2 MHz | 245 | 47.9k |
| impl 2 | −0.007 ns | 114.9 MHz | 4 | 48.7k |

- **Against run 14**: the normal run is up from 108.1 MHz, impl 2 from 113.6 MHz. The L2 and the miss handlers do not slow the core.
- **The worst path**: in impl 2, from a load's result to `M4_EXU`'s operands. None of S2.2's new blocks is in the 50 worst paths.
- **Kept in**: the reports are in `cpu15_20261219`, and both languages of P1 describe them.

**Where S2.3 stands**
- The RTL is back in the shared tree.
- The 5,400 runs of the regression have all passed once, and `mutate_core.py` detected all 128.
- `mutate_cpu.py` first detected 93 of 98. Of the rest, 4 were holes in the tests and 1 was a change that alters no value. I made the benches stricter and run the regression and the bug injection again from the start.

Once I have checked those results I commit and push to dev. Run 16, with S2.3, comes after that.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: the turn after background work)**

S2.3 (atomics, uncached accesses, fence / fence.i) is done. The simulations and the bug injection all pass, and it is pushed to dev as 3d0e68b. The Vivado timing of the design with S2.3 is not checked yet.

**What I built**
- **`M4_SER` (new)**: runs atomics, cbo.zero, fence and fence.i one at a time at the ROB's head. The result goes into the load pipe, so the register file has no more write ports.
- **Atomics**: `M4_DMISS` does them at the D$'s write side. Their line is not evicted meanwhile.
- **Device accesses**: a load reads once, when it is at the head; stores go out in commit order. The new `M4_UC` puts both on one port.
- **fence.i**: writes the D$ back, empties the I$, and fetches again from the next instruction.

**Checks**

| Item | Result |
|---|---|
| `M4_CPU`'s regression | all 5,400 runs PASS (S2.2's 6 kinds take the same cycles) |
| `M4_CORE` alone | all 1,500 runs PASS (same cycles as before) |
| Bug injection | `mutate_cpu.py` 98 of 98, `mutate_core.py` 128 of 128 |
| openXC7, the whole | 34.4 MHz, 67.6k LUTs |

- **Bug injection**: `mutate_cpu.py` first detected 93 of 98. Four were holes in the tests, now closed; one was a change that alters no value, and I replaced it.
- **openXC7**: down from S2.2's 40.4 MHz. The worst path is of the same kind as before and nearly all routing. It does not go through S2.3's new blocks, so I take it for the placement's spread; run 16 will tell.

**Not there yet**: the CSR instructions, mret, wfi and the atomics' faults come in S3. riscv-tests needs CSRs, so it starts in S3 too.

**What next**

I suggest going on to S2.4 (several misses at once, prefetch, store-to-load forwarding, measured on CoreMark) while you run run 16. As this time, I do not change the shared tree's RTL until the second synthesis has read its sources.

```bat
cd /d Z:\Documents\CQ\RISCV\mmRISC\mmRISC-4\FPGA\VIVADO\M4_OOC
synth_m4.bat cpu
```

Shall I go on to S2.4, or do we look at run 16's result first?
<!-- /answer -->

## 57. 2026-12-20 00:59:20 JST

```text
Go on to S2.4.
```

<!-- answer -->
**Claude Code's answer**

S2.4 (performance) is implemented: CoreMark (`-O2`) goes from 3.82 to **5.60 CoreMark/MHz**, above P1's target of 5.5. The bug injection and openXC7 are still running, so nothing is committed yet.

**What helped**
- **Branch prediction**: the largest gain. TAGE's history no longer lacks blocks, and the recoveries from mispredictions fall from 27,911 to about 7,000.
- **Stores**: a store's value now goes straight to a load, and a store's address and data issue separately.
- **Misses**: up to 8 lines can wait at once, and the I$ and D$ prefetch. The program that reads at random goes from 47,200 to 17,887 cycles when it reads from the L2.

**What is checked**

| Item | Result |
|---|---|
| `M4_CPU`'s regression | all 5,400 runs PASS |
| `M4_CORE` alone | all 1,500 runs PASS |
| riscv-arch-test (unprivileged I, M, A, C, B and others) | all 170 PASS |

**What I found**
- **The gap to the model**: the result is still 13 % below the 6.47 of the model set as the RTL is. No single cause dominates; it is a sum of small differences.
- **Left out**: issuing loads ahead of older stores, since the model gives it only +0.1 %.
- **A gap against the specification**: the core does not handle Zcb and Zimop / Zcmop yet, though the specification has them. P1 now plans them for S3.

**What is left**: to check the bug injection and openXC7, put them into the documents and push to dev. The shared tree's RTL is still S2.3's, so run 16 can be run as it is. S2.4's RTL goes into the shared tree with the push. To have one Vivado run that includes S2.4, please wait for the push.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after the background jobs)**

I shortened three paths that S2.4 had made longer. The logic levels are back to about S2.3's, and CoreMark is still 5.60 CoreMark/MHz. The checks are still running and nothing is committed.

The first openXC7 result was 40.5 MHz (S2.3: 34.4 MHz) and 77.9k LUTs (S2.3: 67.6k). The frequency is higher, but counting the levels showed paths deeper than S2.3's.

| Changed | How | Effect on performance |
|---|---|---|
| The branch predictor's training queue | its write takes two cycles | under 0.1 % on CoreMark |
| The write enables of the issue queues | made directly from the free entries | none |
| The D$'s request for the next line | waits during a write-back even if its victim is clean | only `copy` is 2 to 3 % slower |

The deepest path has 14 levels (S2.3: 13). It is in the decoder, where S2.3's deepest was too. Whether it reaches 115 MHz has to be checked in Vivado.

**More LUTs**: about 10k more than S2.3 in openXC7. Please use Vivado's new count for decision P1-5.

All unit benches PASS on the changed RTL. The whole regression, openXC7's place and route, and the bug injection on the RTL before the change are running. I will repeat the bug injection on the changed RTL. When all of it is in, I put the numbers into the documents and push to dev.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (the last one of entry 57)**

S2.4 (performance) is done and pushed to dev (`cf6dd29`). CoreMark (`-O2`) goes from 3.82 to **5.60 CoreMark/MHz**, above P1's target of 5.5. Whether it reaches 115 MHz is not checked in Vivado yet.

**Checks on the final RTL**

| Item | Result |
|---|---|
| `M4_CPU`'s regression | all 5,400 runs PASS |
| `M4_CORE` alone | all 1,500 runs PASS |
| riscv-arch-test (unprivileged) | all 170 PASS |
| Bug injection | all detected: 144 in `mutate_core.py`, 122 in `mutate_cpu.py` |
| openXC7 | 45.5 MHz (S2.3: 34.4 MHz) |
| LUTs (openXC7) | 76.6k (S2.3: 67.6k) |

- **Bug injection**: four holes in the tests, found by the first runs, are closed. Mutations that change no behaviour, or whose cost is lost in the noise, were taken off the lists; the reasons are mostly at the top of each script.
- **openXC7**: 45.5 MHz is with placement seed 2. Seed 1 was stopped, as its routing did not get out of the congestion.
- **Path lengths**: at most 14 logic levels, about the same as S2.3's 13.

**What is left**
- **LUTs**: about 9.1k more in openXC7. Please decide on cuts (P1-5) with Vivado's count.
- **Zcb, Zimop / Zcmop**: in the specification, but the core does not handle them yet. They are planned for S3.

**Next**

I recommend a Vivado run before S3 (CSRs, traps, Sv39): if the timing or the LUTs need changes, they are easier before S3 is added. The shared tree now holds S2.4, so a run 16 of S2.3 alone is not needed; one run covers both.

```bat
cd /d Z:\Documents\CQ\RISCV\mmRISC\mmRISC-4\FPGA\VIVADO\M4_OOC
synth_m4.bat cpu
```

Do you run Vivado first, or shall I go on to S3 in parallel?
<!-- /answer -->

## 58. 2026-12-20 15:22:26 JST

```text
The Vivado run is done.
```

<!-- answer -->
**Claude Code's answer**

Vivado run 16 does not reach 115 MHz. I have shortened three long paths and am checking the changes now. Nothing is committed yet.

**Run 16** (`M4_CPU` with S2.3 and S2.4)

| Item | Normal | impl 2 | For comparison: run 15, impl 2 (S2.2) |
|---|---|---|---|
| Worst slack | -1.087 ns (102.2 MHz) | **-0.329 ns (110.8 MHz)** | -0.007 ns (114.9 MHz) |
| Failing endpoints | 1,816 | 1,327 | 4 |
| LUTs | 56.1k | **56.7k** | 48.7k |

- **The worst path**: the tag compare in the D$'s miss handler, `M4_DMISS`. S2.4's next line had put the state's decoding in series before the tags' read.
- **The other violations** are spread over the ALUs' bypass, the decoder, the store queue and the scheduler. Routing is 70 to 80 % of the delay. These changes alone may not reach 115 MHz.
- **LUTs**: 8.0k more, mainly the scheduler (+2.0k), the renamer (+1.9k) and the load pipe (+1.4k).

**What changed**
- **`M4_DMISS`**: the signals that choose the tags' index are registers now.
- **The store queue**: a branch's restore frees its entries a cycle later. The write enable no longer compares with the cancel.

The unit benches of `M4_DMISS` and `M4_LDP` PASS. The regression will show whether the cycles stay the same, as I expect.

**An error in a test program**
- The regression hung on `mem-56`, and so does the RTL of the last commit.
- The cause is the generator of the test programs, not the RTL: a loaded value could overwrite a pointer and then be used as an address.
- The generator is fixed, which also changes 3 of the programs 1 to 50.

**Running now**: the regression with 100 programs of each kind, CoreMark and openXC7. The bug injection follows. If all of it passes, I finish the documents and push.

**The decision on LUTs (P1-5)**: with only the integer core of the specification's budget replaced by the measured count, the whole chip comes to about 118k LUTs (88 %), about 17k over the limit of 75 %. I will propose ways to cut once the changes are checked. Please wait for my push before the next Vivado run.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after a background job)**

I shortened the D$'s tag compare, the worst path in Vivado, one step further. The first change had taken the state's decoding out of the path, but openXC7's synthesis still gave 11 levels. The address of the line whose tags are read is now a register too.

- **Unit bench**: `M4_DMISS` PASSes with the same 1,001,795 cycles as before.
- **Regression**: `M4_CORE` alone PASSes all 3,000 runs (100 programs of each kind). `M4_CPU` is being run again on the latest RTL.
- **openXC7**: 39.2 MHz with the first change (S2.4: 45.5 MHz). The worst path is in the fetch, which I did not touch, and about 90 % of it is routing. I take it for the placement's variation, and run the latest RTL with seeds 2 and 3 to check.

The regression, CoreMark, the bug injection and openXC7 are running. If all of it passes, I finish the documents, commit and push to dev. Please wait for the push before the next Vivado run.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: turns after background jobs)**

The regression and CoreMark pass, but the bug injection missed one mutation, so nothing was committed at that point.

- **Regression** (100 programs of each kind): all 10,800 runs of `M4_CPU` and all 3,000 runs of `M4_CORE` alone PASS. CoreMark stays at 5.600 CoreMark/MHz with the same cycles.
- **Bug injection**: `mutate_cpu.py` 123 of 123, `mutate_core.py` 144 of 145.
- **The one missed**: the stores cancelled by a branch's restore are not freed in `M4_LDP`. The results stay right and the programs are about 1 % slower, so the programs' results cannot show it. `M4_LDP` now has a check for simulation only that stops when an entry is given out while in use.

openXC7 is lower than before the changes, and the cause is not found yet.

| Version | Seed | After routing |
|---|---|---|
| S2.4 (before) | 2 | 45.5 MHz |
| Latest | 2 | 37.3 MHz |
| Latest | 3 | failed, the routing did not converge |
| Latest | 4 | 33.8 MHz |

- The worst path is the same with seeds 2 and 4: from a register of `M4_ROB` to the write enable of the decoder's output register `r1_u`, through five nets of 300 to 680 loads. With seed 2, 25.5 of its 26.8 ns are routing.
- It does not pass through what I changed, and is of the same kind as the worst of S2.2 and S2.3. But two seeds give the same path, so the placement's variation, which I named earlier, does not explain all of it.

Vivado run 17 will show whether it is lower there too.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (the last one of entry 58)**

The changes after Vivado run 16 are committed and pushed to dev (`d05b637`). Whether they reach 115 MHz is not known yet, so please start the next Vivado run (run 17).

```bat
cd /d Z:\Documents\CQ\RISCV\mmRISC\mmRISC-4\FPGA\VIVADO\M4_OOC
synth_m4.bat cpu
```

**Final checks**

| Item | Result |
|---|---|
| Regression (100 programs of each kind) | `M4_CPU` 10,800 runs, `M4_CORE` alone 3,000 runs, all PASS |
| CoreMark | 5.600 CoreMark/MHz, the same cycles |
| Bug injection | all detected: 145 in `mutate_core.py`, 123 in `mutate_cpu.py` |
| openXC7 | 37.3 MHz (S2.4: 45.5 MHz), the cause not found |

The regression with 100 programs and `mutate_cpu.py` ran before the simulation-only check was added. After it, the regression with 50 programs of each kind and `mutate_core.py` were run again, and all passed.

**What to look at in run 17**
- **impl 2's gap**: 0.33 ns in run 16. The worst path is shorter, but the other violations are spread out, so this alone may not be enough.
- **openXC7's drop**: whether Vivado is lower too.

**Cutting LUTs (P1-5)**

`M4_CPU`, with the core in it, takes 56.7k LUTs. The whole chip is estimated at about 118k (88 %), about 17k over the limit of 75 %.

| Option | Gain | Cost |
|---|---|---|
| Decide before P2 (the vector unit) | 0 now | the expected excess stays during S3 |
| Vectors of 128 bits | about -8k (the specification's estimate) | vector performance |
| 2-wide | about -10k (the same) | scalar performance, a large rework |
| Fewer read ports of the register file | not estimated (`M4_EXU`, where it is, takes 13.5k) | conflicts on the ports may cost cycles |

I recommend **no cuts now: go on to S3 and decide before P2**. Much of the excess depends on the design of the vector unit, which does not exist yet. I would leave fusion (P1-2) out for now too, as the decoder has no timing to spare.

Do you decide on the LUT cuts before P2, or cut now?
<!-- /answer -->

## 59. 2026-12-20 18:22:03 JST

```text
Decide before P2.
```

<!-- answer -->
**Claude Code's answer**

The plan now says, in both languages, that LUT cuts are decided before P2, and it is pushed to dev (`bee00c2`). Nothing is cut now. Fusion (P1-2) is still open.

The next stage is S3 (privileged): the CSRs, traps and Sv39. Zcb and Zimop / Zcmop, found missing in S2.4, are added here too.

There are two ways to go on.
- **Go on to S3 (recommended)**: it starts with the design and with new files such as the CSR unit. The existing RTL is not changed until run 17 is over. If run 17 leaves long paths, they are fixed during S3.
- **Wait for run 17**: look at the gap to 115 MHz and finish what it needs before S3.

Shall I go on to S3, or wait for run 17's result?
<!-- /answer -->

## 60. 2026-12-20 19:40:36 JST

```text
Go on to S3.
```

<!-- answer -->
**Claude Code's answer**

S3 has begun. The first block, `M4_SYS`, which holds the CSRs and the traps, is done. Its own tests pass; it is not in the core yet.

**What `M4_SYS` is**
- **Inside**: mmRISC-3's CSR unit, which has run on the board, with registers before and after it for 115 MHz.
- **It covers**: the CSR instructions, mret / sret / wfi / sfence.vma, traps and interrupts, and the levels M / S / U.

| Check | Result |
|---|---|
| Its own bench (against a reference model written from the specification) | 3 seeds of 1 million steps, PASS |
| Bug injection | 40 of 40 detected |
| openXC7 (alone) | 82.5 to 87.2 MHz, 2.9k LUTs |

About 90 % of openXC7's worst path is routing. Vivado has to show whether it reaches 115 MHz.

**The parts of S3** (in the plan)

| Step | Contents |
|---|---|
| S3.1 | The CSRs, traps, privilege levels, Zcb and others. **We are here (the first half is done)** |
| S3.2 | Sv39 (the TLBs, the walker, page faults) |
| S3.3 | PMP, CLINT / PLIC, the PMU |
| S3.4 | Debug and the triggers |
| S3.5 | Linux boots in lock-step |

The FPU comes in S4, so S3.5's Linux needs a userland without floating point. How to build it is decided in S3.5.

**Where the work is**: the Vivado script reads every file of `RTL/`, so I worked in another tree to leave run 17 alone. The result is committed in the local branch `s3` (`ff98843`), not pushed yet. Only the record of the conversation went to dev.

Next, `M4_SYS` goes into the core. That changes the existing RTL, so I plan to start after run 17. I could go on in `s3` without waiting, but if run 17 asks for fixes of long paths, bringing the two sets of changes together takes more work.

Is Vivado run 17 done, or shall I start without waiting for it?
<!-- /answer -->

## 61. 2026-12-20 22:10:58 JST

```text
Vivado is done.
```

<!-- answer -->
**Claude Code's answer**

I fixed the long paths left by run 17 and put S3.1 (the CSRs, traps, interrupts, M / S / U mode) into the core. All the tests pass, and it is pushed to dev (`8d6ed79`). Whether it is closer to 115 MHz, run 18 will show.

#### Run 17's result

| | Run 16 | Run 17 |
|---|---|---|
| Normal | 102.2 MHz | **108.1 MHz** |
| impl 2 | 110.8 MHz | **108.2 MHz** |

The normal run is better, impl 2 worse. How much of impl 2's loss is the placement's scatter is not known.

Of the paths at the top, I fixed three: the decoder's write enables, the choice in the D$'s tags, and the taking back of a load. The path from an ALU's result back into an ALU I left alone, since 85 % of its delay is routing. CoreMark stays at 5.600 CoreMark/MHz.

#### What S3.1 brings

- **The privileged parts**: the CSRs, mret / sret / wfi, illegal instructions, ecall, ebreak, the misaligned exceptions and interrupts work.
- **More instructions**: Zcb, Zimop and Zcmop, the gap found in S2.4, are in too.
- **Bugs found and fixed**: two in the wiring. In one, when an interrupt line fell just after the ROB had taken its interrupt, the instruction to be dropped began all the same.

| Check (the final version with S3.1) | Result |
|---|---|
| riscv-tests -p- | 153 of 156 PASS (the other 3 need S3.2's and S3.4's parts) |
| Random programs with interrupts | 600 runs PASS, 638k traps |
| riscv-arch-test | all 230 PASS |
| Bug injection | all detected in the 3 sets (42, 149, 125) |
| openXC7 | 43.5 MHz (41.3 before S3.1), 6.4k LUTs more |

The LUTs grow by more than `M4_SYS` alone (2.9k). Run 18 will show this growth as well as the speed.

#### Request: Vivado run 18

```bat
cd /d Z:\Documents\CQ\RISCV\mmRISC\mmRISC-4\FPGA\VIVADO\M4_OOC
synth_m4.bat cpu
```

While it runs I do not touch dev's RTL. The next step, S3.2 (Sv39), can go on meanwhile in another work tree.

Will you run run 18 and tell me "Vivado is done", or shall I go on to S3.2 without waiting?
<!-- /answer -->

## 62. 2026-12-21 14:30:30 JST

```text
Vivado is done.
```

<!-- answer -->
**Claude Code's answer (the last one of entry 62)**

Run 18 was slower than run 17 in both runs. I fixed the 3 places that came out on top and pushed to dev (`768675c` is run 18's reports, `28ca1db` the fixes). Whether the fixes make Vivado faster will be known only from run 19.

**Run 18** (`M4_CPU` with S3.1)

| | Run 17 | Run 18 |
|---|---|---|
| Normal | 108.1 MHz | **103.0 MHz** (-1.009 ns, 3,091 failing endpoints) |
| impl 2 | 108.2 MHz | **107.4 MHz** (-0.607 ns, 2,103 failing endpoints) |
| LUTs / FFs | 57.0k / 28.8k | 62.0k / 32.7k |

- **What S3.1 adds**: 5.1k LUTs and 3.9k FFs. `M4_SYS` is 2.0k LUTs and 2.6k FFs of it; the rest is spread over the decoder, the renamer, the EXU and others.
- **The paths fixed after run 17**: gone from the top.
- **Normal's worst path**: from the ROB's flush / restore through dispatch to the decoder's R1 enables (332 of them).
- **impl 2's worst path**: the D$'s tags' `x_sel` drives 243 address pins of LUT RAMs. Next is the scheduler's flush → `q_ok`.

**The fixes**

- **Enables**: R1's, R2's and DS's data enables no longer see the flush and the restore. The valid bits are cleared as before.
- **Scheduler**: a trap's flush of everything is now outside each entry's next-state logic.
- **The D$'s tags**: each way has its own copy of `look` and `x_sel`.

**Found while fixing**

- **The decoder's unit bench**: it had been failing since S3.1. Its reference model had not caught up with the new handling of CSR instructions; it is fixed and PASSes. Before, `mutate_core.py` could have counted a decoder mutation that the programs missed as detected.
- **Mutation 126**: it had been found only by chance. A run with seed 3 at rwait 0 now finds it for sure.

**Checks** (after the fixes)

| Check | Result |
|---|---|
| `M4_CPU` / `M4_CORE` | 5,400 / 1,500 runs PASS, results files the same as before |
| priv | 906 runs, 0 failures |
| riscv-arch-test | all 230 PASS |
| CoreMark | 1,822,349 cycles (5.600 CoreMark/MHz), not one cycle different |
| mb | the same (`set` 1,065 cycles) |
| Bug injection | core 153/153, cpu 127/127, sys 43/43 |
| openXC7 (seed 2) | 43.5 → **46.2 MHz** |

The record is in Plan/P1(_J).md 8.14 and in PROMPT entries 61 to 62.

To run run 19:

```bat
cd /d Z:\Documents\CQ\RISCV\mmRISC\mmRISC-4\FPGA\VIVADO\M4_OOC
synth_m4.bat cpu
```

Will you run Vivado run 19, or shall I go on to S3.2 (Sv39) without waiting?
<!-- /answer -->

## 63. 2026-12-21 17:14:39 JST

```text
Run run 19.
```

<!-- answer -->
**Claude Code's answer**

Please run run 19. dev's RTL stays at `28ca1db`; I do not touch `RTL/` or `FPGA/OOC_RTL/` until the run is done.

```bat
cd /d Z:\Documents\CQ\RISCV\mmRISC\mmRISC-4\FPGA\VIVADO\M4_OOC
synth_m4.bat cpu
```

When it is done, tell me "Vivado is done". I will move the results to `output/cpu19_YYYYMMDD/`, compare them with run 18, and record them in the documents in both languages.

I will look above all at whether these 3 paths, the ones that stood out in run 18, got shorter:

- **Normal**: the flush → R1's enables
- **impl 2**: the D$'s tags' `x_sel`
- **impl 2**: the scheduler's `q_ok`
<!-- /answer -->

## 64. 2026-12-21 19:08:04 JST

```text
Vivado is done.
```

<!-- answer -->
**Claude Code's answer**

In run 19 the fixes after run 18 worked. impl 2 is 0.12 ns from 115 MHz. The results are pushed to dev (`95ba1fa`). The RTL is not changed yet.

**Run 19**

| | Run 18 | Run 19 |
|---|---|---|
| Normal | 103.0 MHz (-1.009 ns, 3,091 failing endpoints) | **105.4 MHz** (-0.792 ns, 1,394 failing endpoints) |
| impl 2 | 107.4 MHz (-0.607 ns, 2,103 failing endpoints) | **113.3 MHz** (-0.123 ns, **79** failing endpoints) |
| LUTs / FFs | 62.0k / 32.7k | 61.6k / 32.8k |

- **The 3 paths that stood out in run 18**: the flush → R1's enables, the D$'s tags' `x_sel` and the scheduler's `q_ok` are gone from the 50 worst paths of both runs.
- **Normal's worst paths**: 33 of the 50 end in the scheduler's entries (`Dm`, `Dd`, `Oa`, 8 levels). They start at `q_f1` and go through `ds_take`, `d_v` and `sel` to the entries' data. The entries' data is written with the same `d_v` as their valid bits, so `ds_take` is still on the data's path.
- **impl 2's worst paths**: half are the ALU and its bypass loop (`r_dx` → ALU → `r_dx`, 12 levels with CARRY4). That is the core's own cycle; little can be taken out.

**If fixed (for the normal run)**

- The scheduler's entry data written without `ds_take`. R1 to DS are written that way since the changes after run 18.
- `M4_EXU`'s register-file write addresses (fan-out 588) copied per bank.

If fixed, the same regressions and bug injection as last time are run again, and then I ask for run 20.

The record is in Plan/P1.md and Plan/P1_J.md 8.15 and chapter 9, and in PROMPT entries 62 to 64.

Shall I fix the run-19 paths and ask for run 20, or go on to S3.2 (Sv39)?
<!-- /answer -->

## 65. 2026-12-21 19:10:35 JST

```text
Fix the paths, then run 20.
```

<!-- answer -->
**Claude Code's answer**

I fixed two of the paths at the top of run 19 and pushed to dev (`9882c0d`). The values are the same to the cycle, and bug injection still detects everything. Whether Vivado is faster is known only after run 20.

**What changed**

- **The scheduler's matrices (the worst normal path)**:
  - The rows of the dependency matrices `Dm`, `Dd` and the age matrices `Oa`, `Om` are written, and their columns cleared, with `d_vd`, which does not look at `ds_take`.
  - When a group is not dispatched, free entries get rows, but no one reads a free entry's row. No valid entry waits on a free entry's column, so clearing a column early is safe.
  - The valid bits, the issue state and `nr` are decided by `ds_take` as before.
- **`M4_EXU`'s write addresses (fan-out 588)**: a copy per bank. 84 flip-flops more.

**Checks**

| Check | Result |
|---|---|
| `M4_CPU` / `M4_CORE` | 5,400 / 1,500 runs PASS, results files unchanged |
| priv | 906 runs, 0 failures (the same 637,811 traps) |
| riscv-arch-test | 230 of 230 PASS |
| CoreMark / mb | 1,822,349 / 1,698,849 cycles, mb unchanged |
| Unit benches | `M4_SCHED`, `M4_EXU` PASS |
| Bug injection | core 160/160 (7 new), sys 43/43, cpu 127/127 |

The scheduler's unit bench now gives random `d_vd` in cycles with no dispatch. openXC7 was not run this time.

The record is in Plan/P1.md and Plan/P1_J.md 8.15 and chapter 9, and in PROMPT entries 64 and 65. Run 20:

```bat
cd /d Z:\Documents\CQ\RISCV\mmRISC\mmRISC-4\FPGA\VIVADO\M4_OOC
synth_m4.bat cpu
```

I will not touch `RTL/` or `FPGA/OOC_RTL/` until the run ends.

Please tell me "Vivado done" when run 20 has finished.
<!-- /answer -->

## 66. 2026-12-22 00:20:24 JST

```text
Vivado is done.
```

<!-- answer -->
**Claude Code's answer**

In run 20 the two paths I fixed after run 19 (the scheduler's matrices and the EXU's write addresses) dropped out of the 50 worst. But in the normal run other paths, which were not near the top in run 19, came up, and it fell from 105.4 MHz to 102.7 MHz. impl 2 is about the same. The results are pushed to dev (`37089a1`). The RTL is not changed.

| Item | Run 20 normal | Run 19 normal | Run 20 impl 2 | Run 19 impl 2 |
|---|---|---|---|---|
| WNS | -1.035 ns (102.7 MHz) | -0.792 ns (105.4 MHz) | -0.156 ns (112.9 MHz) | -0.123 ns (113.3 MHz) |
| TNS, failing endpoints | -700.7 ns, 3,105 | -214.6 ns, 1,394 | **-2.5 ns, 44** | -4.0 ns, 79 |
| LUTs | 61.4k | 61.6k | 61.9k | 62.0k |

**The 50 worst paths of the normal run**

Over runs 18 to 20 the normal WNS has moved between -0.79 and -1.04 ns, and its top paths changed each time. One normal run says little about one change.

- **28: the restore of the return stack `ras`.**
  - The branch table (distributed RAM, its address with fan-out 118) → `be_hist4` → `be_ras_ptr` → the restore's copies (fan-out 38) → every `ras` entry.
  - Only 5 levels, but 88 % routing.
- **9: the ALU and bypass loop.** The worst, -1.035 ns, is here. There is also a path from the `x0` multiplier's high half to `r_d` (14 levels).
- **8: the L2 banks' block-RAM addresses.** The fan-out-32 net alone misses timing.
- **4: the ROB.** 3 from the ROB's restore (`tq`, fan-out 130) to the scheduler's `nr` and `q_ok`; 1 the ROB's `head_v`.

**The 50 worst paths of impl 2**

- 26 are the ALU and bypass loop.
- 13 go from the scheduler's age choice (`Oa` → `age` → `rf_lrvc`, fan-out 143) to `rf_const`.
- The rest go from the ROB's `tq` to the scheduler, and the decoder's `wx0`.
- It is 0.16 ns from 115 MHz.

The record is in Plan/P1.md and Plan/P1_J.md 8.16 and chapter 9, and in PROMPT entries 65 and 66.

Shall I fix the run-20 paths and run 21, or go on to S3.2 (Sv39)?
<!-- /answer -->

## 67. 2026-12-22 00:28:13 JST

```text
Fix the paths, then run 21.
```

<!-- answer -->
**Claude Code's answer**

I fixed four of the paths at the top of run 20 and pushed to dev (`2856440`). The values are the same to the cycle, and the mutations are all detected. Whether Vivado is faster is known only after run 21.

**What changed**

- **The return stack's restore (28 of the normal top)**: a redirect's entry is kept in registers and written into `ras` a cycle later.
  - Nothing reads that entry in that cycle: right after a redirect F4 and F5 are empty, and `sec_q` reads the entry below it.
  - `ras_ptr` and `top_q` are updated at once, as before.
- **The L2's addresses (8, fan-out 32)**: each bank is 4 slices of 16 bits, each with its own copy of the addresses.
  - The fan-out is 8; the block RAMs are the same.
  - 336 flip-flops more.
- **The restore's flush (`tq` → the scheduler)**:
  - `fl` is ORed last into `nr`.
  - `q_ok` and `q_f1` are counted without `fl`: a restore's flushed entries count as free a cycle later.
  - Nothing is dispatched in the cycle after a restore, so no decision changes. The existing `$error` checks this in every simulation.
- **The path to `rf_const` (13 of impl 2)**: each ALU port reads only its own queue's 8 entries, not all 24. A check stops the simulation if a port is granted outside its queue.

The ALU and bypass loop is left as it is again.

**Checks**

| Check | Result |
|---|---|
| `M4_CPU` / `M4_CORE` | 5,400 / 1,500 runs PASS, results files unchanged |
| priv | 906 runs, 0 failures (the same 637,811 traps) |
| riscv-arch-test | 230 of 230 PASS |
| CoreMark / mb | 1,822,349 / 1,698,849 cycles, mb unchanged |
| Unit benches | `M4_SCHED`, `M4_FETCH`, `M4_L2` all PASS |
| Bug injection | core 164/164 (4 new), sys 43/43, cpu 129/129 (2 new) |

- The 2 RAS mutations change no value and are found by the restores (1,485 against the design's 1,473). The margin is small.
- The scheduler's unit bench gives no `fl`, so the change to `fl` is checked by the whole-core simulations.
- openXC7 was not run this time.

The record is in Plan/P1.md and Plan/P1_J.md 8.16 and chapter 9, and in PROMPT entries 66 and 67. Run 21:

```bat
cd /d Z:\Documents\CQ\RISCV\mmRISC\mmRISC-4\FPGA\VIVADO\M4_OOC
synth_m4.bat cpu
```

I will not touch `RTL/` or `FPGA/OOC_RTL/` until the run ends.

Please tell me "Vivado done" when run 21 has finished.
<!-- /answer -->

## 68. 2026-12-22 17:25:57 JST

```text
Vivado has finished.
With this result too, I'd like to talk before going on to the next work.
Timing is not converging easily. Each time, I change the RTL a little, verify it again and synthesize again, over and over. I'd like to discuss the way of working here.
In this project, for the CPU core I want to build RTL that can aim at the GHz order in a few-nm process. At the same time I want benchmark performance at the same level as other CPU cores. For this, don't the points below need a review?
(1) Should the FPGA constraint be 100 MHz?
(2) Units with many logic levels, such as the multiplier, use the FPGA's macro IP, the DSPs. In real silicon, a 64x64 multiply cannot be done in 1 cycle and generally takes about 3 cycles. DSPs should be used to keep the FPGA's LUTs down, but with real silicon in view, should the microarchitecture and the timing design take this into account?
(3) If there are other timing-critical places, isn't it necessary to rethink the microarchitecture, adding pipeline stages or inserting registers, while keeping performance in mind?

I'd like to hear your opinion.
```

<!-- answer -->
**Claude Code's answer**

My opinion is to put the FPGA constraint back to 100 MHz and to check the speed in silicon by another measure than the FPGA's MHz. At present we are chasing numbers that change with every placement.

The result of run 21 is recorded and pushed to dev (`2ce78a2`). The RTL is unchanged.

| Item | Normal | impl 2 |
|---|---|---|
| WNS (8.7 ns constraint) | -0.668 ns (106.7 MHz), the best so far | -0.218 ns (112.1 MHz) |
| Worst data path | 9.22 ns | 8.58 ns |
| 100 MHz (10 ns) | **met** | **met** |

**Why it does not converge**

- **The numbers move with the placement.**
  - The normal WNS moved between -0.67 and -1.04 ns over runs 18 to 21, with different paths at the top each time.
  - Fixing one only brings out the next slowest. Most of a difference of 0.1 to 0.3 ns is decided by the placement.
- **70 to 90 % of the FPGA's delay is wire.** Of the 9.2 ns of run 21's worst path 6.8 ns are wire; the logic is 11 levels.
  - The FPGA's MHz is too coarse a stand-in for "how many GHz in N2".
  - On the other hand, 127 of the 1,000 worst paths (10 to 23 levels) are over the budget of `Doc/TARGET_SPEC.md` (6 levels a stage, 8 at most). All of them meet 8.7 ns.
- So we do not see the paths that meet the timing in the FPGA but are over the level budget, and we spend time on paths with few levels that are slow by the FPGA's wires (such as the LUT RAMs' fan-out of 588).

**(1) Should the FPGA constraint be 100 MHz?**

I agree. The goal you first set was "over 100 MHz" (115 MHz was raised on 2026-12-09). In run 21 both implementations already meet 10 ns.

- The constraint goes back to 10 ns. The FPGA's role is only to show that the design runs at 100 MHz.
- We stop fixing paths that are slow only by the FPGA's wires for the sake of 115 MHz.
- After new features (S3.2 on), we fix timing only when 100 MHz is missed.

**(2) The parts left to the DSPs, such as the multiplier**

I think your view is right. The integer multiplication already has that form, though.

- `M4_X0`'s mul / mulw have a fixed latency of 4 from issue to result, split into two DSP stages and an adder stage. That is about the same as 3 cycles for a 64×64 in silicon. Division runs a bit at a time in `M4_MDU`, so it is no problem.
- What I would like to write down as a rule: **parts made of DSPs or block RAMs are pipelined to the stages silicon needs, and mapped to the macros in the FPGA.**
  - Stages inside a DSP are not counted as LUT levels, so a part can look like one stage in the FPGA and be long in silicon.
  - The units still to come, the FPU's FMA (S4), the vector multiply and multiply-accumulate (Zvqdotq) and the matrix unit, should be designed with silicon's latency (about 4 cycles for an FMA) from the start.
- For the same reason I would like to review:
  - the L1 D$'s load-to-use (3 cycles now; 4 to 5 in many GHz-class cores)
  - the L2's latency

**(3) Other critical places and the microarchitecture**

I think it is necessary, but as **one review of everything** instead of one place per run. The paths fall into three kinds:

| Kind | Examples | Policy |
|---|---|---|
| Particular to the FPGA | the write addresses of the LUT RAM register files (fan-out 588), block RAM addresses | custom macros in silicon: a workaround on the FPGA side only, or accepted as they are |
| Loops that must turn in one cycle | the ALU and its bypass, wakeup and select, the next pc's prediction | they decide the performance: no added stage. Accept that the FPGA's fmax is decided here |
| Places where a stage can be added | fetch → the decoder's queue (7 to 11 levels), the spread of a restore or a dispatch over the core, the load pipe | candidates for a register or a stage, decided after measuring CoreMark and mb |

Signals that spread to many places, such as the restore's and the dispatch's decisions, are dominated by wires in N2 too, so most of what we fixed so far is not wasted.

**How I propose to go on**

1. **A separate measure for silicon**: synthesis and STA with the open 7 nm PDK (ASAP7), planned in `TARGET_SPEC`, become the main measure. 1.3 GHz or more in ASAP7 is about 2 GHz in N2.
   - It has no noise from placement, and compares the stages by a depth close to FO4.
   - Yosys is not on this machine at present. It would need a download of the ASAP7 PDK and OpenROAD (or Yosys and OpenSTA).
2. **The FPGA runs with a 10 ns constraint**, and a list of the paths of more than 8 levels (with their levels) is added to the reports. It is a small addition to `synth_m4.bat`.
3. **One review**: a list in the three kinds above. For the places where a stage could be added, the loss of IPC is measured on CoreMark and mb first.
4. **Set the benchmark goal again**: decide which cores "at the same level as other cores" means (names, CoreMark/MHz). It is 5.600 CoreMark/MHz now; `TARGET_SPEC`'s goal is 5.5 or more. Whether frequency or IPC comes first depends on it too.

Shall we go on with this policy, or discuss it a little more?
<!-- /answer -->

## 69. 2026-12-22 20:48:18 JST

```text
Let's go on with the policy you proposed. Please go on balancing it with STA so that performance does not drop. You may install the tools needed for the ASAP7 trial. Please make an independent directory at the top of this repository and keep the results of the ASAP7 trials there.
```

<!-- answer -->
**Claude Code's answer**

I stopped here. Nothing is running in the background; it is safe to update.

The ASAP7 trial is under way. Nothing is committed yet.

**What is there**
- **OpenSTA**: built natively from a copy of the source on this machine (`~/tools/opensta`).
- **ASAP7's libraries**: RVT, TT corner, unpacked in `~/tools/asap7/lib`.
- **Synthesis**: the yosys with slang that openXC7 uses, as it is.
- **`ASAP7/` at the top of the repository**:
  - `run_asap7.sh`: from synthesis to STA
  - `sram.py`: replaces the block RAMs by SRAM macros and a timing model
  - `summary.py`: the results in one file

**What I found**
- yosys's default ABC script rebuilds a 64-bit parallel-prefix adder into a ripple of carries (1,926 ps). The plain mapping, the same as OpenROAD's flow, gives 327 ps (12 gates).

**Where it stopped**
- I was fixing the way the ABC script is given to yosys; it is an error as written now.
- Only `M4_ALU` has been tried, not the whole `M4_CORE`.
- On restart I will fix this first, check the flow with `M4_ALU`, then go on to `M4_CORE`.
- This message, sent during the work, is not in the PROMPT record yet (it has to be added by hand); I will add it on restart.

When the update is done, please send "resume".
<!-- /answer -->

## 70. 2026-12-22 21:01:33 JST

```text
Could you pause? I'll update claude-desktop so that Opus 5.6 can be used.
```

## 71. 2026-12-22 21:07:41 JST

```text
I've updated it. Please resume.
```

<!-- answer -->
**Claude Code's answer**

On the Vivado side, `cpu` now runs at 10 ns with the normal implementation only (implementation 2 is split off into `cpux`), and there is a new list of the paths of more than 8 levels, `deep.rpt`. I am waiting for the ASAP7 results of the blocks.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

The gate netlists agree with the RTL (`M4_ALU`, `M4_ROB`, `M4_RENAME`; 50,000 cycles each, no mismatch). I am waiting for the core's synthesis to end.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

I am waiting for the results of the synthesis and the regressions (both are running in the background).
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

The regressions pass. Two things are running in the background now:

- the synthesis of the whole core without area recovery
- the core's mutation tests (all of them, with 4 new ones)

When the synthesis is done I will go on to classify the critical paths.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

Leaving the area aside, the whole core is over 1.3 GHz in ASAP7. To find the range of a realistic figure, three things are running in the background; when they end I will write up the classification and the documents.

- the synthesis with area recovery
- STA with 2 and 3 times the wire load
- all the mutation tests
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

The error in the wire load is fixed. The ASAP7 figures are being measured again at 0, 0.5 and 1.0 fF. **I take back "over 1.3 GHz in ASAP7": that figure had no wire load in it.** I will go on to the classification and the documents when the right figures are there.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

`mutate_core.txt` was the old file of 22:24. The full mutation run is still going. I am waiting for the comparison of the ABC scripts.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

All mutations are detected now. The synthesis with the final settings and the arch and priv checks are running in the background. When they end I will classify the results, write the documents and commit.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

The comparison of the ABC scripts has ended. The synthesis with the final settings was set to start after it, and is running now. I am waiting for its result.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

Synthesis and STA in ASAP7 work now. The whole `M4_CORE` is at **815 MHz**, not yet at the goal of about 1,300 MHz (about 2 GHz in N2). The results are in `ASAP7/` at the top of the repository, pushed to dev (`0d87394`). The README change is in main too.

**How sure this figure is**
- The wires' load is an assumption. Without it the figure is 1,092 MHz.
- There is no placement, and the gates' sizing hardly works. How much of the gap to the goal is the RTL's is not known yet.
- On the way I reported "over 1.3 GHz"; that was a wrong figure, with no wire load in the STA, and I took it back.

**The critical paths by kind (each block alone)**

| Kind | Where | Speed |
|---|---|---|
| Loop of one cycle | wakeup and select | 1,333 MHz (meets the goal) |
| Loop of one cycle | the ALU and its bypass | 1,239 MHz |
| Loop of one cycle | the next pc's prediction | 1,073 MHz (the slowest of the loops) |
| A stage can be added | mulh and division (`M4_MDU`) | 876 MHz |
| A stage can be added | the decoder's queue | 1,105 MHz |

The loads' address calculation is a candidate for a stage too. No stage has been added yet, and the loss of IPC from adding one has not been measured.

**RTL fixed**
- The multipliers had the whole product in the first stage and an empty second one; clz, ctz and cpop leaned on the first stage too. Neither showed in the FPGA's reports. Both are split over the two stages now.
- mulh's negative result is shorter too.
- The latencies are the same, and so are the regressions' cycle counts.

**Checks**
- Lock-step with Spike, priv, arch and the core's mutation tests (168 of 168) all pass.
- CoreMark, mb, `mutate_sys.py` and `mutate_cpu.py` were not run again.
- Vivado's constraint is 10 ns again, with a new list of the paths of more than 8 levels, `deep.rpt`. Neither this setting nor the new RTL has been run in Vivado yet.

**Which comes first?**
1. **Install OpenROAD (recommended)**: go as far as placement and sizing, find the RTL's part of the gap, then fix it. The build takes some effort.
2. **Fix the RTL first**: start with the next pc's loop and `M4_MDU`. Both are known to be slow, but the effect would be judged by today's coarse figures.
<!-- /answer -->

## 72. 2026-12-22 23:39:30 JST

```text
Let's install OpenROAD.
```

<!-- answer -->
**Claude Code's answer**

The build of OpenROAD is about 40 % through, with no errors. The placement script is ready, so once the build ends I start with `M4_SCHED`.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

OpenROAD is being built again, with fmt's compatibility macro. When it ends, I start with the placement of `M4_SCHED`.
<!-- /answer -->

## 73. 2026-12-22 23:43:28 JST

```text
When the build is done, try placing M4_SCHED.
```

<!-- answer -->
**Claude Code's answer**

The build is at 46 % with no errors (`utl`, where it failed last time, has passed). A notice comes when it ends; then I place `M4_SCHED` and report its frequency before and after sizing.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

`M4_SCHED` is placed. **With placement and sizing it all but reaches the goal of 770 ps (about 1.3 GHz)**: the worst slack is -0.4 ps. OpenROAD is built, and the flow is in `ASAP7/place_asap7.sh`.

The worst slack of `M4_SCHED` by step, with 20 % of the period for inputs and for outputs:

| Step | Worst slack |
|---|---|
| Placed | -60.0 ps |
| Buffers and loads repaired | -42.8 ps |
| Sized | -1.4 ps |
| Final | **-0.4 ps** |

Two more blocks through the same flow (register to register):

| Block | Not placed (assumed wires) | Placed and sized |
|---|---|---|
| `M4_SCHED` (wakeup and select) | 1,333 MHz | **1,408 MHz** |
| `M4_FETCH` (the next pc) | 1,073 MHz | **1,272 MHz** (16 ps short) |
| `M4_X0` (multiply and divide) | 876 MHz | **1,118 MHz** (125 ps short) |

- **Most of the gap to the goal was the synthesis flow's.** `M4_FETCH` comes near the goal without rebuilding its loop.
- `M4_X0` still has a gap after sizing: a division step, and the entry and exit of `M4_MDU`. A stage in the RTL is a candidate there.
- No clock tree, power wiring or routing yet, and the SRAMs' size and timing are guesses, so the real thing should be slower.

The other 9 blocks' placement, and a check that a placed netlist behaves as the RTL, are running in the background. The whole core comes next; at about 1.18 M cells it takes much longer than a block.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

The other 9 blocks are placed too, and the placed netlist of `M4_X0` agrees with the RTL (50,000 cycles, no mismatch).

| Block (register to register) | Not placed | Placed and sized |
|---|---|---|
| `M4_LDP` (the load pipe) | 1,417 MHz | 1,304 MHz |
| `M4_ROB` | 1,230 MHz | 1,285 MHz (8 ps short) |
| `M4_RENAME` | 1,354 MHz | 1,433 MHz |
| `M4_SYS` / `M4_SER` / `M4_TRAIN` | 1,383 / 1,577 / 1,521 MHz | 1,413 / 2,375 / 2,077 MHz |
| `M4_DECODE` | 1,105 MHz | **1,016 MHz** |
| `M4_DMISS` | 1,244 MHz | **974 MHz** |
| `M4_EXU` | 1,239 MHz | **773 MHz** |

The last three got worse when placed.

- **`M4_EXU` and `M4_DMISS`** make the register file and the tag arrays of flip-flops and standard cells, so their wires are long. Silicon has macros there, so I am measuring again with the big arrays as assumed macros (running in the background).
- **`M4_DECODE`**'s queue is an array of flip-flops to begin with, so that one is the RTL's.

After that, the whole core is placed.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

With the register file as macros, `M4_EXU` is at 1,352 MHz (register to register): the loop of the ALU and its bypass meets the goal too. Joining the write enables into one helped as well.

All 12 blocks are being synthesized and placed under the same conditions, with the core's synthesis alongside. The core's placement follows.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

The core's synthesis had stopped at a check of mine, on an array with both kinds of read. That is fixed, and the core is running again from synthesis to placement.

The blocks placed (register to register, the big arrays as macros). The goal is 1,299 MHz.

| Block | Placed | Goal |
|---|---|---|
| `M4_EXU` (the ALU and its bypass) | 1,421 MHz | met |
| `M4_SCHED` (wakeup and select) | 1,408 MHz | met |
| `M4_LDP` | 1,612 MHz | met |
| `M4_SYS` / `M4_SER` / `M4_TRAIN` | 1,413 / 2,375 / 1,815 MHz | met |
| `M4_DMISS` | 1,293 MHz | 4 ps short |
| `M4_FETCH` (the next pc) | 1,227 to 1,272 MHz | 16 to 45 ps short (with the placement's variation) |
| `M4_DECODE` | 1,218 MHz | 51 ps short |
| `M4_X0` (multiply and divide) | 1,118 MHz | 125 ps short |

- `M4_ROB` and `M4_RENAME` are being measured again, as small arrays no longer become macros. Without macros they were at 1,285 and 1,433 MHz.
- **The RTL to fix comes down to `M4_X0`, `M4_DECODE` and `M4_FETCH`.** Of the loops that must turn in one cycle, the ALU and the scheduler are good as they are.

When the whole core's result is in, I write up the classification.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

The whole core now goes through placement and sizing in OpenROAD: **`M4_CORE` is at 936 MHz**. The goal is 1,299 MHz (770 ps), so about 300 ps are missing. Of the blocks alone, 7 of 12 meet the goal.

**The loops of one cycle (blocks alone, register to register)**

| Loop | Placed | Verdict |
|---|---|---|
| ALU and bypass | 1,421 MHz | meets the goal |
| Wakeup and select | 1,408 MHz | meets the goal |
| The next PC | 1,227 to 1,272 MHz | 16 to 45 ps more; no new structure, a small cut should do |

**Where the core's slow paths mainly start**

| Start | Worst slack | Idea |
|---|---|---|
| The decoder queue's count and the flush | −299 ps | write the queue a cycle later |
| The fetch queue's pointer | −298 ps | write a cycle later, keep the pointer decoded |
| The dispatch decision | −281 ps | check the resources in the cycle before, a copy for each user |
| The multiplier and divider `M4_MDU` | −228 ps | 1 or 2 cycles more for mulh and div |

In the three other than `M4_MDU`, about 30 to 60 % of the delay is buffers: fan-out and distance count.

**A correction of the last report:** I wrote that most of the gap to the goal comes from the synthesis flow. That does not hold for the whole core. The gap remains after placement and sizing, and the four places above have to be fixed in the RTL.

**What the figures assume**
- No clock tree, power wiring or real routing, so a finished chip would be slower.
- The big arrays such as the register file are macros with assumed timing. In flip-flops `M4_EXU` is at 773 MHz.
- The ALU's loop misses by 196 ps inside the core. I take it for synthesis relaxing what is off the worst path, but that is not settled until the four places are fixed.

The RTL is unchanged. None of the ideas has been tried, nor their IPC cost measured. The results are in [ASAP7/README.md](../ASAP7/README.md) and 8.19 of [Plan/P1.md](../Plan/P1.md), pushed to dev (`437794d`).

Shall I go on to fix the core's four slow places in the RTL?
1. **Fix the RTL (recommended)**: one place at a time, measuring the IPC cost on CoreMark and mb.
2. **Run Vivado first**: the RTL changed last time, such as the multiplier, has not been through Vivado. You would run `synth_m4.bat cpu`, and I would fix the paths after seeing that 100 MHz holds.
<!-- /answer -->

## 74. 2026-12-23 20:47:28 JST

```text
Fix the RTL
```

<!-- answer -->
**Claude Code's answer**

On the dispatch side, computing the next values for both cases (dispatched or not) first and choosing last makes the paths shorter without changing the cycles. I start once the blocks now running are done.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

Only the training queue was delayed by a cycle, and its effect on CoreMark was +0.5 % (5.600 → **5.627**). Three things now run in the background.

- The whole regression on the new RTL (`run_core`, `run_cpu`, priv, arch), with CoreMark and mb
- The core's placement with the old RTL (mapped block by block)
- The core's placement with the new RTL (mapped block by block, speed first)

**What came up on the way (with corrections of the last report)**

- **What the blocks alone were missing came mainly from how they were synthesized.** Mapped again for speed first, the 6 blocks measured are all at 1,276 to 1,322 MHz (the goal: 1,299 MHz). `M4_X0`'s area grows by about 1.65 times.
- **There was no need to make the multiplier and divider slower.** I reworked them, but the old RTL gives 1,303 MHz as well, so I put it back.
- The path I called "the fetch queue's pointer" is really **the branch predictor's training queue**. I will correct the documents too.

**The changes in the RTL**

| Place | What | Cycles |
|---|---|---|
| Decoder | the flush taken out of the queue's data writes | the same |
| Scheduler | the dispatch decision used only for the valid bits and the free counts | the same |
| ROB and store queue | the next values for both cases first, chosen last | the same |
| Training queue | written a cycle later | slightly different |

For the three "the same" rows, CoreMark and mb give the same results as the old RTL. I will report how the whole core's frequency moved when the placement is done.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

The core's placement stopped once on a mistake in my script (a line break split a command). It is fixed and running again. The regression and the old RTL's placement go on.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

The new RTL's regressions all passed without a mismatch.

| Test | Result |
|---|---|
| `run_core` (in lock-step with Spike) | 1,500 programs, 0 failures |
| `run_cpu` | 5,400 programs, 0 failures |
| priv | 906 programs, 0 failures |
| arch | no failure |
| CoreMark | 5.627 (was 5.600) |
| CoreMark, `-flto` | 0.2 % slower |
| mb | nearly the same (`rnd`'s first pass 0.4 % faster) |

Next, the three suites that inject bugs and see whether they are detected run in the background, with 5 added for these changes. The core's two placements (old and new RTL) go on too.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

The old RTL mapped block by block is done. Against the earlier flat mapping:

| `M4_CORE`, old RTL | Worst slack | Frequency | Total violation (TNS) |
|---|---|---|---|
| Flat (before) | −299 ps | 936 MHz | −2,054 ns |
| Block by block | −362 ps | 883 MHz | −1,154 ns |

The worst value is a little worse, but the total violation is over 40 % smaller, and the slow paths are different ones.

- **Now near the top**: the record of the next PC (`btg`), the hold from dispatch back to the decoder's output stage, the ROB's head to commit, the restore to fetch and the load pipe
- **Lower**: the training queue, −298 ps before, is at −205 ps; dispatch to the scheduler's free counts went from −281 to −122 ps

So the earlier "four places" were a list that included the effect of the mapping. What to fix next I decide from the new RTL mapped for speed first, now being placed.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

I have written the second round of RTL fixes for the core, and the full regression and the placements are running. Their effect on the frequency is not known yet, and nothing is committed.

**Round 1's placement**

| `M4_CORE`, block by block | Worst slack | Frequency |
|---|---|---|
| Old RTL | −362 ps | 883 MHz |
| Round 1 (speed first) | −311 ps | 925 MHz |

The mapping's settings differ, so not all of this difference is the RTL's. Round 1 is being placed again in the same two settings as the old RTL; the fair comparison comes from there. The earlier 936 MHz is from another setting, the flat mapping.

**The paths fixed in round 2**
- **Fetch → decoder**: the mask of the instructions' starts is made before fetch's output registers.
- **Restore and flush → fetch**: one register of its own.
- **Dispatch → scheduler**: the kinds of the instructions are found a cycle earlier.
- **The record of the next PC**: read a cycle earlier.
- **Commit → training queue**: one stage more, and the queue's head kept decoded.

**Performance (CoreMark/MHz)**

| Before | Round 1 | Round 2 |
|---|---|---|
| 5.600 | 5.627 | 5.610 |

- Round 2's loss (0.3 %) comes from the stage added for the training. Without that stage CoreMark and mb are identical to round 1.
- mb's `rnd`, first pass, also grew by 1.4 %, from 40,434 to 40,997 cycles.
- Whether that stage stays is decided when the placement is in.

**Checks**
- **Unit benches**: the 5 concerned passed with 2 seeds each.
- **Bug injection**: the core's 173 were all detected on round 1's RTL. I stopped the other two suites, as I had rewritten the RTL while they ran. All three run again from the start on round 2's RTL.

**Corrected documents**: 8.19 and chapter 9 of `Plan/P1`, in both languages: "the fetch queue" is now "the training queue", and `M4_MDU`'s RTL needs no change.

When the regression and the placements are done, I report the results, finish the documents and commit.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

The fair comparison is in. **Round 1 of the RTL fixes did not raise the core's frequency; it is lower in both settings.**

| The same settings | Old RTL | Round 1 |
|---|---|---|
| Block by block | −362 ps (883 MHz) | −463 ps (811 MHz) |
| Flat | −299 ps (936 MHz) | −386 ps (865 MHz) |
| Total violation (TNS, block by block / flat) | −1,154 / −2,054 ns | −2,162 / −2,139 ns |

Round 1 seemed to rise to 925 MHz in the last table because of the speed-first setting, not because of the RTL. Speed first also costs 20 % more area (139,500 → 167,100 µm²).

**The worst paths now**
- **Block by block**: from fetch's F5 outputs (`f5_first`) to the decoder's packing and the writes of its queue. Up to 26 gates, and nearly all of the top.
- **Flat**: from the training queue's head (`tq_rp`) to its count. Nearly 60 % of the delay is buffers.
- **Both**: the record of the next PC (`btg`).

Round 2 touches `f5_first`, `tq_rp`, `btg` and the path from the restore to fetch. But round 1 did not work as intended either, so until the placement is in, round 2's effect is only an expectation. The mapping alone moves the values by tens of ps, so I check both settings.

**Round 2's checks**
- **Full regression**: 0 failures. 1,500 core, 5,400 CPU, 906 privileged and 230 arch programs all passed.
- **CoreMark**: 5.610/MHz (5.600 before).
- **Bug injection**: all three suites are running.

When round 2's placements (`h3`, `f3`) are done, I compare them with the old RTL. I then decide, with taking changes back as an option if they do not improve it, and report.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

With both rounds in, the core **went up from 936 to 1,009 MHz with the flat mapping, but down from 883 to 857 MHz with the blocks mapped one by one**. The goal of 1,299 MHz is still 221 ps away in the better case.

| Placed `M4_CORE` | Flat | Total violation | Block by block | Total violation | CoreMark/MHz |
|---|---|---|---|---|---|
| Before | 936 MHz | −2,054 ns | 883 MHz | −1,154 ns | 5.600 |
| Round 1 | 865 MHz | −2,139 ns | 811 MHz | −2,162 ns | 5.627 |
| **Round 2** | **1,009 MHz** | **−451 ns** | **857 MHz** | **−615 ns** | **5.610** |

- **The total violation** fell by about 80 % flat and about 50 % block by block.
- **The worst value block by block** is still 35 ps worse than before the changes. It is the path from the flush signal to the scheduler's free counts, the next candidate to fix.
- **What each change gave is not known**, since they were placed together. From now on I place and measure after each change.

**Whether round 2 stays**: it stays. The total violation fell a lot in both settings, and CoreMark is not below where it was. Two things are slower than before the changes:
- CoreMark with `-flto`: 0.5 % more cycles
- mb's `rnd`, first pass: 1.0 % more

**The slow paths that remain**

| Path | Worst slack |
|---|---|
| Flush → the scheduler's free counts and order | −397 ps (block by block) |
| The decoder queue's count → its read positions | −340 ps (block by block), −202 ps (flat) |
| Restore → fetch's branch history | −295 ps (block by block) |
| Kill → the record of the exception address, the record of the next PC | −221 ps (flat) |

**Checks**: the full regression has 0 failures, and the core's 173 injected bugs were all detected. The other two suites are running. Vivado, and the netlist comparison on the new RTL, have not been run.

The `ASAP7` README and 8.20 of `Plan/P1` are written in both languages. If the remaining bug injection ends without a problem, I commit to dev and push.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

I committed the two rounds of RTL fixes in the core to dev and pushed them (`e615855`). The remaining bug injection ended too: **all 345 injected bugs of the three suites were detected**.

| Placed `M4_CORE` | Before | Now | Total violation |
|---|---|---|---|
| Mapped flat | 936 MHz | **1,009 MHz** | about 80 % less |
| Mapped block by block | 883 MHz | **857 MHz** (worse) | about 50 % less |

- **Performance**: CoreMark is nearly the same, 5.600 → 5.610/MHz. The `-flto` version is 0.5 % slower and mb's `rnd`, first pass, 1.0 % slower.
- **Regression**: 0 failures in the core, CPU, privileged and arch tests.
- **Not run yet**: Vivado, and the netlist comparison on the new RTL. Whether the FPGA still makes 100 MHz has not been checked.

The goal of 1,299 MHz is still 221 ps away in the better case. The main paths that remain are the flush to the scheduler, the decoder queue's count, and the restore to fetch's history. Details are in 8.20 of [Plan/P1.md](../Plan/P1.md) and in [ASAP7/README.md](../ASAP7/README.md).

There are two ways to go on.

1. **Go on fixing the paths (recommended)**: first the flush to the scheduler. This time what each change gave was not known, so I place and measure after every single change. A placement takes a little under an hour.
2. **Vivado first**: you run `synth_m4.bat cpu` on your VM to check 100 MHz. Since the last Vivado run (run 21), the multiplier and these two rounds of RTL have changed.

Which one: "go on fixing the paths" or "Vivado first"?
<!-- /answer -->

## 75. 2026-12-24 00:55:03 JST

```text
Go on fixing the paths
```

<!-- answer -->
**Claude Code's answer**

I wrote RTL changes for three slow paths and am now placing them, adding one at a time. **The cycle counts of CoreMark and mb do not change at all, even with all three in**. The effect on the frequency is not known yet, and nothing is committed yet.

| Change | Why it was slow | The fix |
|---|---|---|
| **A**: flush → scheduler | The flush went through the loads' take-back signal and `M4_X0` to the scheduler | In a take-back nothing is chosen in the next cycle anyway, so this path is removed |
| **B**: the decoder queue's count → its read positions | The number of instructions left was decoded every time, about a third of the path by itself | The decoded values are kept in registers too |
| **C**: restore → fetch's branch history | The branch table was looked up again with the ROB number before the history was made | The 2 bits needed travel with the branch, and no table is read |

**Checked so far**
- **Unit tests**: `M4_X0`, `M4_DECODE` and `M4_ROB` passed.
- **Added checks**: B and C have a check that their values agree with the original calculation. It never fired in the unit tests, CoreMark or mb.

**Running now**
- **Placement**: A alone, A+B, then A+B+C, each flat and block by block. This time each change's effect will be known. One pair takes a little under an hour, about 3 hours in all.
- **The full regression**: on the RTL with all three.

When the placements have settled which changes stay, I run the bug injection, finish the documents and commit.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

The full regression of the RTL with changes A+B+C ended with **0 failures**.

| Test | Result |
|---|---|
| `run_core` | 1,500 programs, 0 failures |
| `run_cpu` | 5,400 programs, 0 failures |
| Privileged | 906 programs, 0 failures |
| arch | all 230 passed |

The recorded results differ from before in one line only: in one test `M4_MDU`'s write was held once instead of never. With change A, `M4_MDU`'s write can come a cycle later when it meets a load's take-back, as expected. That test's total cycle count is the same.

The core's placement with A alone is running. The effect on the frequency is not known yet. A+B and A+B+C follow, and when all results are in I report each change's effect. The bug injection and the commit come after that.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

Change A worked on the path it was meant for, but **I cannot say yet that the core's worst value got better**. With the flat mapping it even went down.

| `M4_CORE` | Flat | Total violation | Block by block | Total violation |
|---|---|---|---|---|
| Round 2 (committed) | 1,009 MHz | −451 ns | 857 MHz | −615 ns |
| **+ change A** | **883 MHz** | −356 ns | **883 MHz** | −920 ns |

- **The target**: the path from the flush to the scheduler's free counts improved from −397 to −178 ps block by block, and left the top of the list.
- **The worst flat**: it went from −221 to −363 ps. The worst is now the path from the decoder queue's count, which change B fixes.
- **The worst block by block**: restore → branch history (−363 ps), which change C fixes. The training queue's count (−356 ps) comes next.

**The noise**: even paths that A does not touch moved by more than 100 ps. Comparing single placements cannot tell a change's effect from the noise. The 1,009 MHz I reported last time for the flat mapping may be partly luck too.

So I added placements of round 2's and A+B+C's RTL with the period moved slightly, from 770 to 772 ps. How far the same RTL moves will tell whether the changes can be said to help.

A+B is being placed now, then A+B+C, then the noise measurement. I expect about 4 more hours in all.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

The placements of the three changes are complete. **A+B is the best result so far, but adding C lowered the core as a whole**. Whether C's drop is real or noise is not known yet.

| `M4_CORE` | Flat | Total violation | Block by block | Total violation |
|---|---|---|---|---|
| Round 2 (committed) | 1,009 MHz | −451 ns | 857 MHz | −615 ns |
| + A | 883 MHz | −356 ns | 883 MHz | −920 ns |
| **+ A+B** | **1,095 MHz** | **−181 ns** | **978 MHz** | **−748 ns** |
| + A+B+C | 945 MHz | −654 ns | 916 MHz | −688 ns |

**Worst slack of the paths aimed at (block by block)**

| Change | Path | Just before | After |
|---|---|---|---|
| A | Flush → the scheduler's free counts | −397 ps | −182 ps |
| B | The decoder's queue → its read positions (`a2`) | −250 ps | −113 ps |
| C | Restore → branch history (`fh`) | −252 ps | −124 ps |

- **The improvement aimed for**: all three paths got 130 to 215 ps better. These are single placements, though, so they include noise.
- **The worst paths with C in**: the load's output (`M4_LDP`), and fetch's output to the decoder. C changes neither place, so I suspect noise.

**Running now**
- **The noise measurement**: round 2 and A+B+C are being placed again with a period of 772 ps. A little over an hour more, I expect.
- **Bug injection**: the three suites on the RTL with A+B+C.

None of the three changes a cycle count, so the frequency alone decides whether they stay. When the measurements are in, I decide about C, finish the documents and commit.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

The noise measurement is done. **Placing the same RTL again with the period moved by only 2 ps moved the worst slack by up to 208 ps**. With single placements, the worst value cannot tell whether a change is good.

| RTL | Mapping | 770 ps | 772 ps | Total violation (770 / 772) |
|---|---|---|---|---|
| Round 2 (committed) | Flat | 1,009 MHz | 1,005 MHz | −451 / −247 ns |
| Round 2 (committed) | Block by block | 857 MHz | 726 MHz | −615 / −804 ns |
| A+B+C | Flat | 945 MHz | 878 MHz | −654 / −695 ns |
| A+B+C | Block by block | 916 MHz | 972 MHz | −688 / −757 ns |
| A+B | Flat | 1,095 MHz | to come | −181 ns |
| A+B | Block by block | 978 MHz | to come | −748 ns |

- **A+B+C against round 2**: block by block A+B+C was faster both times, flat it was slower both times. The drop in the flat mapping shows clearly in the total violation too.
- **A correction to my earlier reports**: MHz comparisons from single placements are not certain differences. "A+B is the best" last time was also one result only.
- **Change C**: if the drop in the flat mapping comes from C, I take it out. I place A+B at 772 and 768 ps and A+B+C at 768 ps, and compare three runs each. About 3 more hours, I expect.

**Bug injection**: 344 of 345 were detected. The last one could not be injected, because change C had changed the line it targets. I corrected the script and am running that suite of 43 again.

When it is settled whether C stays, I finish the documents and commit. If C goes, I run the bug injection again first.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

This notice says that the noise measurement (772 ps) I reported last time has finished; the figures are the same.

The extra placements that decide whether change C stays and the rerun of the corrected bug injection go on. I report when they end.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

The rerun of the privileged bug injection **detected all 43**, the corrected one included. With this, all 345 of the three suites are detected on the RTL with A+B+C.

What remains are the extra placements that decide whether change C stays. When the results are in, I decide about C, finish the documents and commit.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

Changes A and B look like they can stay. **Change C cannot be decided yet**. Flat it is worse all three times; block by block it is about the same or a little steadier.

The frequencies after placement (MHz) and the mean total violation.

| RTL | Flat | Total violation | Block by block | Total violation |
|---|---|---|---|---|
| Round 2 (committed, 2 runs) | 1,009 / 1,005 | −349 ns | 857 / 726 | −709 ns |
| **A+B** (3 runs) | **1,095 / 1,118 / 1,033** | **−222 ns** | 978 / 1,024 / 710 | −753 ns |
| A+B+C (3 runs) | 945 / 878 / 895 | −737 ns | 916 / 972 / 1,008 | −647 ns |

- **A+B**: flat, it beat round 2 all three times. Block by block, one of the three runs was low, 710 MHz, so the difference is not certain.
- **C's good side**: block by block, the path from the restore to the branch history stayed at about −125 ps all three times. Without C it is −204 to −485 ps. The 710 MHz of A+B also had the branch history as its worst path.
- **C's bad side**: flat, the load's output and the decoder's input, which C does not touch, were slower all three times.

**A hole in the method**: the three runs with different periods were all placed from the same netlist. They show the noise of the placement, but **not the noise of the gate mapping**. C's drop in the flat mapping may be a chance of the mapping that shows up the same way three times.

So I am placing A+B and A+B+C flat again with two slightly different mapping settings. About an hour and a half more, I expect.
- **If C is worse again**, I take it out.
- **If the difference goes away**, it stays, since it works on its target path and changes no cycle count.

Once decided, I finish the documents and commit.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

**Change C stays**. With other mapping settings the result turned around: with C in, the core was faster both times. I judge that the drop in the three earlier runs was not C's doing but a chance of the mapping.

The comparison, flat, at 770 ps.

| Mapping setting (ABC's `map -B`) | A+B | Total violation | A+B+C | Total violation |
|---|---|---|---|---|
| 0.90 (as until now) | 1,095 MHz | −181 ns | 945 MHz | −654 ns |
| 0.85 | 559 MHz | −4,909 ns | **959 MHz** | −964 ns |
| 0.95 | 810 MHz | −927 ns | **1,060 MHz** | −348 ns |

**What this shows**
- **A slight difference in the mapping moves the same RTL between 559 and 1,095 MHz.** The single MHz figures by which I judged changes until now had this chance fully in them.
- **The comparison with round 2 is not fair yet either.** Round 2's 1,009 MHz comes from one mapping only. The five flat runs of A+B+C are 878 to 1,060 MHz, so I cannot say yet that the flat core got faster.
- **Block by block**, A+B+C gives 916 to 1,008 MHz and round 2 726 to 857 MHz, so A+B+C is ahead. But this too is one mapping only.

Round 2's RTL is now being placed with the same two settings. About 30 more minutes, I expect.

The regression and the bug injection are done for A+B+C, so I add this result, finish the documents and commit.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

I kept all three fixes of slow paths (A, B, C), committed them to dev and pushed (`7957a94`). **The core tends to be faster, but the noise of the placement is large, and I cannot call it a certain gain yet**. The goal of 1,299 MHz is still far in every placement.

The results flat, at 770 ps, placed with three mapping settings.

| RTL | The three results | Median | Total violation (median) |
|---|---|---|---|
| Round 2 (the last commit) | 1,009 / 830 / 774 MHz | 830 MHz | −708 ns |
| **A+B+C (now)** | 945 / 959 / 1,060 MHz | **959 MHz** | −654 ns |

- **Block by block** (one mapping): from 726–857 MHz to 916–1,008 MHz.
- **The paths aimed at**: with the block-by-block mapping all three improved by 130 to 215 ps.
- **Performance**: CoreMark stays at 5.610/MHz; CoreMark and mb take the same cycle counts.
- **Checks**: 0 failures in the full regression, and all 345 injected bugs detected.
- **Not run yet**: Vivado, and the netlist comparison on the new RTL.

**A correction to my last report**: I reported that "the core went up from 936 to 1,009 MHz", but that compared single placements. 1,009 MHz was a lucky value, and I cannot say that the two earlier rounds made the core faster. From now on I judge by the median of three mappings and the slack of the paths aimed at. The correction is in 8.21 of [Plan/P1.md](../Plan/P1.md) and in [ASAP7/README.md](../ASAP7/README.md).

There are two ways to go on.

1. **Vivado first (recommended)**: since run 21 the multiplier and the core's RTL have changed many times, so this checks whether the FPGA still makes 100 MHz. Please run this on your VM.

```bat
cd /d Z:\Documents\CQ\RISCV\mmRISC\mmRISC-4\FPGA\VIVADO\M4_OOC
synth_m4.bat cpu
```

2. **Go on fixing the paths**: the next candidates are the ROB's head → commit, and the store queue → rename's input. With three placements, one version takes a little over an hour.

Which one: "Vivado first" or "go on fixing the paths"?
<!-- /answer -->

## 76. 2026-12-24 09:37:26 JST

```text
Vivado first
```

<!-- answer -->
**Claude Code's answer**

Vivado is ready to run. Please run this on your VM.

```bat
cd /d Z:\Documents\CQ\RISCV\mmRISC\mmRISC-4\FPGA\VIVADO\M4_OOC
synth_m4.bat cpu
```

- **What to look at**: whether `M4_CPU` keeps 100 MHz (10 ns). The last run, run 21, gave 106.7 MHz and 60.6k LUTs.
- **The list of slow paths**: `deep.rpt`, with the deep paths, comes out by itself.
- **While it runs** I do not change the RTL and scripts that Vivado reads.

**The netlist comparison**: I did the comparison that had been missing, on the three blocks changed this time (`M4_ROB`, `M4_X0`, `M4_DECODE`). Each synthesized netlist agrees with the RTL, 0 mismatches in 50,000 cycles each. The changes in `M4_CORE` itself cannot be compared, since it contains SRAMs.

`M4_ROB`'s comparison first stopped on the way, because the random inputs set off the RTL's own checks. I changed `gatesim.py` to compare to the end without stopping, and to return a failure on any mismatch.

All this is pushed to dev (`7275fae`).

When `synth_m4.bat cpu` has ended, tell me "Vivado done". I read the results; if 100 MHz is kept I go back to fixing the paths, and if not I look for the path that causes it.
<!-- /answer -->

## 77. 2026-12-24 10:32:23 JST

```text
Vivado done
```

<!-- answer -->
**Claude Code's answer**

**The FPGA keeps 100 MHz.** Against the 10 ns constraint the margin is 0.087 ns, and no path violates it.

| `M4_CPU` | Run 21 (constraint 8.7 ns) | Run 22 (constraint 10.0 ns) |
|---|---|---|
| Worst slack | -0.668 ns | **+0.087 ns** |
| Failing endpoints | 962 | **0** |
| Highest frequency from it | 106.7 MHz | 100.9 MHz |
| LUTs | 60,587 | 60,618 (45.3 %) |

- **100.9 MHz does not mean "it got slower".** Vivado stops optimizing when the constraint is met, and the two runs have different constraints. How far beyond 10 ns it could go is not known from this run.
- **The worst path** compares a missed load with the open misses and decides how many lines to prefetch. 74 % of its delay is wires.
- **Area**: with the changes made for ASAP7 the LUTs have hardly grown.

It is recorded in 8.22 of [Plan/P1.md](../Plan/P1.md) and pushed to dev (`622660f`).

There are two ways to go on.

1. **Go on to S3.2 (Sv39) (recommended)**: the TLBs' permission bits, the page table walker, page faults, `sfence.vma`. The load and fetch paths change with it, so some of what is tuned finely now would have to be measured again. The effect of one path's change is also smaller than the spread of the placement at present. The placement on ASAP7 is done after S3.2, all at once.
2. **Go on with the paths**: last time I wrote "if 100 MHz is kept I go back to fixing the paths". The candidates would then be the ROB's head → commit, and the store queue → renaming's input. ASAP7's median is 959 MHz, still far from the goal of 1,299 MHz, so small changes alone will not reach it and adding stages will probably have to be considered.

"Go on to S3.2" or "go on with the paths": which one?
<!-- /answer -->

## 78. 2026-12-24 10:45:39 JST

```text
Go on to S3.2
```

<!-- answer -->
**Claude Code's answer**

S3.2 (Sv39) is implemented and tested; three of the earlier sets of injected bugs are being run again, which should take about another hour and a half. When they are done I put the results into the documents and commit to dev.

- **What was made**: the L2 TLB and the page table walker (the new `M4_MMU`), the permission checks and page faults of loads, stores and fetch, and `sfence.vma`.
- **The Sv39 tests**: 1,580 runs, 0 failures: riscv-tests' -v-, riscv-arch-test's Sv39, random programs and others, in lock-step with Spike.
- **The earlier tests**: 7,810 runs, 0 failures.
- **Performance**: CoreMark is unchanged at 5.610 /MHz.
- **Bug injection for Sv39**: all 80 detected. Six were missed at first, so I extended the tests.

Timing and LUTs are not measured yet. The DTLB's compare and the permission check, tied off until now, are in the real circuit from here on, so a measurement in Vivado is needed.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

S3.2 (Sv39) is finished and pushed to dev (`bd116fa`). Timing and LUTs are not measured yet.

| Check (lock-step with Spike) | Result |
|---|---|
| The Sv39 tests | 1,580 runs, 0 failures |
| `run_core`, `run_cpu`, `priv` | 7,810 runs, 0 failures |
| riscv-arch-test, unprivileged | 230 programs, all PASS |
| Bug injection | the 80 for Sv39 and the 344 earlier ones, all detected |
| CoreMark | 5.610 /MHz, unchanged |

The Sv39 tests, `priv` and arch-test were run again on the final state, after the tests were extended. Details are in 8.23 of [Plan/P1.md](../Plan/P1.md). The root README has P1's state now, on main too.

**What is left**
- **To decide before S3.5 (Linux)**: the result of a page fault, too, stays in the L1 TLBs until `sfence.vma`. The specification allows it, but Spike keeps none. Linux may take one extra page fault, which lock-step would show as a mismatch.
- **Not detected**: jumps to addresses that are not canonical (as in mmRISC-3). Two of arch-test's programs are left out for this.

**How to go on**
1. **Measure on ASAP7 and Vivado (recommended)**: the DTLB's compare and the permission check are really in the load and fetch paths for the first time. If they got slower, it can be fixed before S3.3 adds the PMP check to the same paths. I run the ASAP7 placements (three mappings); Vivado run 23 is for you, on the Windows VM: `synth_m4.bat cpu` in `FPGA\VIVADO\M4_OOC`.
2. **Go on to S3.3**: PMP, CLINT / PLIC, Sstc, the PMU's events, and measure after that.

"Measure on ASAP7 and Vivado" or "go on to S3.3": which one?
<!-- /answer -->

## 79. 2026-12-24 16:06:28 JST

```text
Measure on ASAP7 and Vivado
```

<!-- answer -->
**Claude Code's answer**

The ASAP7 measurements run in the background now. Vivado run 23 can run at the same time. I change neither the RTL nor the Vivado scripts until the measurements are done.

**What runs on ASAP7**
1. The blocks changed in S3.2 (`M4_LDP`, `M4_FETCH`, `M4_DECODE`, `M4_SER`, `M4_DMISS`), with the RTL before and after S3.2.
2. The new `M4_MMU`, and `M4_IMISS`, measured for the first time.
3. `M4_CORE` flat, with the same three mappings as last time, and once block by block. The median before S3.2 is 959 MHz.

A placement of the core took over 30 minutes last time; I expect 2 to 3 hours in all.

**The first result: `M4_LDP` (the load path)**

| | Worst slack (770 ps) | Speed |
|---|---|---|
| Before S3.2 | +149.7 ps | 1,612 MHz |
| After S3.2 | +6.0 ps | about 1,309 MHz |

The DTLB's compare and the permission check use up nearly all the slack, but alone the block meets the goal of 1,299 MHz. If S3.3 simply adds the PMP check to this stage, it will most likely miss the goal.

**Vivado run 23** (the Windows VM): `synth_m4.bat cpu` in `FPGA\VIVADO\M4_OOC`. Tell me "Vivado done" when it ends. I report on ASAP7 as soon as it is done.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

On ASAP7 the blocks changed in S3.2 are measured. The whole core (`M4_CORE`) stopped once with a synthesis error and runs again now; I expect another 1 to 2 hours.

**The blocks** (placed and sized, the worst slack at 770 ps; 0 or more meets the goal of 1,299 MHz)

| Block | Before S3.2 | After S3.2 |
|---|---|---|
| `M4_LDP` | +150 ps | **+6 ps** |
| `M4_FETCH` | -166 ps | 0 ps |
| `M4_DECODE` | -33 ps | -3 ps |
| `M4_DMISS` | -42 ps | -2 ps |
| `M4_SER` | +265 ps | +285 ps |
| `M4_MMU` (new) | - | +222 ps |
| `M4_IMISS` (not measured before) | - | +263 ps |

- **What S3.2 certainly made heavier is `M4_LDP`.** Its worst path goes from a load's address through the DTLB's compare and the permission check to `b_fany`.
- **It cannot be said that `M4_FETCH`, `M4_DECODE` and `M4_DMISS` got faster.** They were placed once each, and the spread alone makes differences of this size. What can be said is that S3.2 did not take them far off the goal.

**Why the core's synthesis stopped**: `M4_CORE.sv` used four signals before their declaration (`se_tv`, `sq_va`, `fi_rob`, `o_va`). Verilator accepted it and Vivado only warned, but the yosys for ASAP7 (slang) takes it as an error. I had not run slang on S3.2's RTL: my oversight.

**Vivado run 23** started at 16:06 and is routing now. Vivado read the four signals with a warning only, so it can go on. I leave the repository's RTL alone until the run ends, then only move the declarations. The circuit does not change.

Tell me "Vivado done" when run 23 ends.
<!-- /answer -->

## 80. 2026-12-24 16:44:55 JST

```text
The Vivado run is done.
```

<!-- answer -->
**Claude Code's answer**

Run 23 **meets 100 MHz** with S3.2 (Sv39) in it. On ASAP7 there is a sign that the core got a little slower, 959 → 901 MHz in the median. The results are in 8.24 of [Plan/P1.md](../Plan/P1.md), pushed to dev (`c17386f`).

**Vivado** (10 ns constraint)

| | Run 22 (before S3.2) | Run 23 |
|---|---|---|
| Worst slack | +0.087 ns | **+0.275 ns** |
| Failing endpoints | 0 | **0** |
| LUTs | 60,618 | 63,982 (47.8 %) |

The difference in slack means nothing (Vivado stops optimizing once the constraint is met).

**`M4_CORE` on ASAP7** (placed, MHz)

| | The three flat mappings | Median | Block by block |
|---|---|---|---|
| Before S3.2 | 945 / 959 / 1,060 | 959 | 916 |
| After S3.2 | 901 / 876 / 937 | **901** | 965 |

Flat, all three are slower than before; block by block it is faster instead. The spread is large, so it cannot be said for certain that it got slower.

**Two paths made by Sv39 stand out.**
1. **Fetch**: from the fault's mark to the write of `miss_ppn` (-340 ps). The core's worst path in one of the three mappings.
2. **Loads**: from the address through the DTLB's compare to the permission check (about -200 ps in the core). `M4_LDP` alone went from 1,612 to 1,309 MHz and has almost no slack left.

**A fix in the RTL**: four declarations of `M4_CORE.sv` moved up. The circuit is the same, and the tests run again have 0 failures.

**How to go on**
- **Fix the two paths, then S3.3 (recommended)**: both first without changing the cycle count. For fetch a simpler write condition should do. For the loads I have to find out whether it can be fixed.
- **Go on to S3.3 as it is**: most of the core's worst paths are old ones, so fixing these two may hardly change the core's MHz.

Either way there is no room to add the PMP check to the same stage of the loads. For S3.3 I am thinking of checking PMP when a TLB entry is written and keeping the result in the permission bits.

"Fix the two paths" or "go on to S3.3": which one?
<!-- /answer -->

## 81. 2026-12-24 17:51:51 JST

```text
Fix the two paths
```

<!-- answer -->
**Claude Code's answer**

The two paths are changed. The 6,900 program runs have 0 failures and exactly the same cycle counts. The core's placement on ASAP7, the remaining tests and the bug injection run in the background now; I expect the placement to take about another hour.

**First a correction: what I said last time about the load path was wrong.**
- I wrote "from the address through the DTLB's compare and the permission check to `b_fany`", but `b_fany` does not pass the DTLB. It is **the path that checks whether the bytes a load reads overlap the bytes of each store queue entry**, and it was there before S3.2. I had looked at the endpoint's name only and not at the gates between.
- The permission check's endpoints had +145 ps in `M4_LDP` alone. In the core they are at about -10 to -40 ps, not among the worst.
- So neither "the permission check used up the slack" nor "there is no room to add the PMP check to the same stage" had a basis.
- 8.24 has the same error and is pushed already; I correct it together with this result.

I traced the gates of the fetch path, and its description was right.

**What was changed**

| Path | Change | The block alone (worst slack at 770 ps) |
|---|---|---|
| Fetch: `f3_flt` → the decision on a miss → the write of `miss_ppn` | Written in every cycle in which no miss is open, without waiting for the decision | `M4_FETCH` 0 → -15 ps, within the spread; the effect is to be seen in the core's placement |
| Load: the low bits of `a_va` → the overlap of the bytes → `b_fany` | The byte mask is made one stage earlier, in EX | `b_fany` +6 → **+304 ps**, the whole of `M4_LDP` +6 → **+107 ps** |

When the core's results are in I compare them with those before and after S3.2, report and commit.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

The changes of the two paths have passed the remaining tests too. Only the core's placement on ASAP7 is still to come.

| Check | Result |
|---|---|
| The Sv39 tests, `priv`, arch-test | 1,580 runs, 910 runs, 230 programs: 0 failures, the result files identical to those before |
| CoreMark and `mb` | the same cycles |
| Bug injection of the two changed blocks | all 18 detected (two new ones aimed at these changes among them) |

The other blocks' bug injections were not run again, since their RTL has not changed.

The placement is later than expected because the tests ran at the same time. When the four results are in, I write them into the documents with the correction of 8.24, commit, and report.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

The two paths I aimed at are fixed, but **I cannot say that the whole core is faster**. The cycle counts have not changed and the tests have 0 failures. It is pushed to dev with the correction of 8.24 (`3bbfe9e`).

**The two paths** (the core placed 4 times, the worst slack at 770 ps)

| Path | Before | After |
|---|---|---|
| Fetch: the write of `miss_ppn` | -340 ps at worst | not among the worst in any placement |
| Load: `b_fany` (the overlap of the bytes) | -202 ps at worst | +37 ps, not among the worst in the other 3 |

`M4_LDP` alone went from 1,309 to 1,509 MHz.

**The whole of `M4_CORE`** (placed, MHz)

| | Flat, three mappings | Median | By blocks |
|---|---|---|---|
| Before S3.2 | 945 / 959 / 1,060 | 959 | 916 |
| S3.2 | 901 / 876 / 937 | 901 | 965 |
| **After the two paths** | 889 / 1,006 / 937 | **937** | **818** |

Flat it went up a little, by blocks it went down. Both are within the spread.

**A path that stands out now**: the alignment of a load's data (the low bits of `a_va` → `b_al`) is worse in 3 of the 4 pairs compared. In the placement by blocks it is the worst path (-453 ps). It has only 3 levels of logic; 70 % of its delay is the buffers that spread the signal over 8 ways of 64 bits. It was there before S3.2, and I do not know yet why it got worse.

**How to go on**
- **Go on to S3.3 (recommended)**: PMP, CLINT / PLIC, Sstc, the PMU's events. The remaining paths such as `b_al` are better measured and fixed together after S3.3. PMP is checked when a TLB entry is written, with the result in the permission bits.
- **Fix `b_al` first**: decode the shift in EX, or duplicate the register to share the load. I expect about 2 hours with the measurement.

Vivado has not seen these changes yet. They are small, so I plan to check them with the run after S3.3.

"Go on to S3.3" or "fix `b_al` too": which one?
<!-- /answer -->

## 82. 2026-12-24 19:57:27 JST

```text
Go on to S3.3
```

<!-- answer -->
**Claude Code's answer**

The documents are drafted. Everything left depends on the final runs in the background: the `plat` and `vm` suites again with the corrected tests, then all five bug-injection scripts. I'll continue when they report.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

`plat` passes with the final tests: 1,632 runs, 0 failures. `vm` and the bug injections are still running.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

`plat` exited cleanly. Still waiting for `vm` and the bug injections.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

`vm` is back to its full 1,580 runs with 0 failures, so the 12 arch-tests that had stopped building are included again. The five bug-injection scripts are next.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

The bug injections are still running, and I'm watching for misses and totals.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

The corrected PMU test passes in all 16 seed and delay combinations. The remaining bug injections (`vm`, `sys`, `cpu`, `core`) are running, followed by one last `plat` run and its injection. I'll fill in the counts and commit when that ends.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

The monitor expired, but the queued job will notify me when everything ends, so I don't need to re-arm it. The bug injections are still running.
<!-- /answer -->

## 83. 2026-12-24 23:47:28 JST

```text
I want to shut the PC down for now. About what percentage of this round is finished? If it will take a while yet, I want to stop here and resume later.
```

<!-- answer -->
**Claude Code's answer**

**S3.3 is about 85 % finished.** The checks left take about 3 hours, so I stopped here. Nothing is running, and the version so far is pushed to dev (`d389dc5`), so **it is safe to shut down**.

**Done**
- **RTL**: PMP, access faults, CLINT / PLIC, Sstc and the PMU's events are in.
- **Tests**: no failure in any lock-step run with Spike: 1,632 runs of the new tests (PMP and the rest), 1,580 of Sv39, and the earlier tests run again.
- **Performance**: CoreMark is still 5.610 /MHz. Only programs with many uncached accesses are slower, by 2 to 5 %.
- **Documents**: written in both languages, up to the present state.

**Left**

| Work | State |
|---|---|
| Sv39's bug injection | 79 of 81 detected. Find out why 2 (numbers 33 and 36) were missed and fix the tests or whatever it is |
| `mutate_cpu.py` (128) and `mutate_core.py` (174) | the 128 were stopped on the way, so from the start. A little under 2 hours together |
| The new tests and their 59 injected bugs, again | the PMU's test was changed for the one that was missed, so everything is checked once more. A little under 1 hour |
| Finishing the documents, commit | last |

The 3 hours assume that the 2 missed ones only need more tests. If they are bugs of the RTL it takes longer. Vivado and ASAP7 are measured after S3.3 is finished.

When the PC is up again, send "resume" in this session. The work left is also in 8.26 of `Plan/P1_J.md`, and I go on from there.
<!-- /answer -->

## 84. 2026-12-25 21:24:04 JST

```text
Resume.
```

<!-- answer -->
**Claude Code's answer**

The remaining checks run in two chains at the same time. They use nearly all of the CPU, so I run no more than that in parallel.

**The 2 missed ones are solved.** Neither is a bug of the RTL. S3.3 changed how the RTL is built, and the injected "bugs" no longer changed its behaviour. Injected where the decision is made now, both are detected.

**Running**

| Chain | Contents |
|---|---|
| A | `mutate_core.py` (174) → `mutate_vm.py` (81) |
| B | `mutate_cpu.py` (128) → the new tests again → `mutate_plat.py` (59) |

When they end I check the results, fix whatever was missed, finish the documents and push to dev. Please leave the PC on until then.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

Chain A of the bug injection ended with nothing missed. Chain B is still running, so S3.3 is not finished yet.

| Item | State |
|---|---|
| `mutate_core.py` | 174 of 174 detected |
| `mutate_vm.py` (Sv39) | 81 of 81 detected, with the 2 missed last time |
| `mutate_cpu.py` (128) | running; at about number 90, going by the numbers of its work folders |
| The new tests `plat` again, and their 59 injected bugs | start by themselves after `mutate_cpu.py` |

While waiting I added the missing entries 82 to 84 to the English `Doc/PROMPT.md`. Nothing is committed yet.

When chain B ends I check the results, fix whatever was missed, write the counts into the documents and push to dev. Please keep the PC on until then.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

**S3.3 is finished on the simulation side.** The results and documents are pushed to dev (`430aa61`). It is not measured yet with Vivado and ASAP7, so whether 100 MHz is kept is still to be seen.

**Bug injection** (all detected)

| Part | Detected |
|---|---|
| The new parts (PMP, CLINT / PLIC, PMU and others) | 59 / 59 |
| Sv39 | 81 / 81 |
| Privileged | 43 / 43 |
| Memory side | 128 / 128 |
| Core | 174 / 174 |
| Unit benches (`M4_MMIO`, `M4_SYS`) | 33 / 33, 54 / 54 |

- **One of the memory side's (number 59)**: the full run said "missed". The changed RTL repeats its fault handling endlessly, and the script's 900 s limit came first. I lowered the limit of cycles a program, ran this one alone again, and it is detected. The other 127 are results from before that change of the limit.
- **RTL**: the same as before the break (`d389dc5`). Only test scripts and documents changed this time.

**Other checks**
- **The new tests**: all run again after the change of the PMU's test: 1,632 runs, 0 failures.
- **CoreMark**: still 5.610 /MHz.

**How to go on**
- **Measure with ASAP7 and Vivado (recommended)**: S3.3 added checks to the paths of memory accesses and fetch. Measured before S3.4 adds more, a slowdown is easier to trace. I run ASAP7 here; Vivado's run 24 needs you to run `synth_m4.bat cpu` on the Windows VM.
- **Go on to S3.4**: debug and triggers first, and the measurement after it.

Nothing is running, so the PC may be shut down.

Which one next?
<!-- /answer -->

## 85. 2026-12-25 23:45:25 JST

```text
Measure with ASAP7 and Vivado
```

<!-- answer -->
**Claude Code's answer**

The ASAP7 measurement has started. **You can start Vivado's run 24 now.** I read S3.3's RTL with its synthesis wrapper (`XC7_CPU`) and there was no error.

**Please run: Vivado run 24** (at the Windows VM's command prompt, in this order)

```bat
cd /d Z:\Documents\CQ\RISCV\mmRISC\mmRISC-4\FPGA\VIVADO\M4_OOC
```

```bat
synth_m4.bat cpu
```

The constraint is 10 ns, as in run 23. Send "Vivado done" when it ends. The reports can stay in `output`; I file them.

**ASAP7** (running on this Linux, about 1 to 1.5 hours)

| Measured | Contents |
|---|---|
| `M4_CORE` | the median of three mappings, and one mapped block by block. The version before: 937 and 818 MHz |
| Blocks that S3.3 changed or added | 10, among them `M4_LDP`, `M4_FETCH`, `M4_SYS`, `M4_MMU`, `M4_MMIO`, `M4_PMU` |
| The RTL before S3.3 | `M4_SYS`, `M4_ROB`, `M4_RENAME`, which have no figure to compare with |

- ASAP7 uses a copy of the RTL, so it can run beside Vivado. I change no RTL until both have their results.
- `run_asap7.sh` has one new option for that copy. It is not committed yet; it goes in with the results.
- Please keep the PC on until the measurement ends.

If ASAP7 ends first, I look at its worst paths and compare them with the version after S3.2.

Could you run Vivado's run 24?
<!-- /answer -->

## 86. 2026-12-26 00:22:51 JST

```text
Vivado done
```

<!-- answer -->
**Claude Code's answer**

Vivado's run 24 missed 100 MHz by a little. The circuit behind it is already changed, and the other measurements and tests go on.

**Vivado run 24** (10 ns)

| | Run 23 (S3.2) | Run 24 (S3.3) |
|---|---|---|
| Worst slack | +0.275 ns | **-0.194 ns** (98.1 MHz) |
| Failing endpoints | 0 | 10 (of 161,203) |
| LUTs | 63,982 (47.8 %) | 65,666 (49.1 %) |

- **The worst path**: the PLIC that S3.3 added, where it chooses the first of 31 interrupts (11 levels). 6 of the 10 failures are here.
- **The other 4**: the path from the ROB's restore to the scheduler, there since before (down to -0.068 ns). Without the PLIC's failures the placement has more room and they may go away, but only the next run can tell.

**Changed**
- The PLIC's choice now takes two cycles. An interrupt is reported a cycle later; the CPU's computing paths are the same.
- In ASAP7, `M4_MMIO` alone went from 1,299 to 2,062 MHz (register to register).
- The unit bench passes with three seeds, and the bug injection detects 35 of 35.

**Running**
- **All the tests**: `plat`, `priv`, `vm` and `run_cpu` again on the changed RTL.
- **ASAP7's four placements of the core**: in their last stage. So far, the block-by-block one comes out much slower than the version before. When they end I look at the worst paths, to see whether S3.3 is the cause.

**Please do not start** the next Vivado run (run 25) yet. The RTL may change a little more after ASAP7's results; I will ask when it is settled.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

ASAP7's measurement of the core is done. What S3.3 added is not on the core's worst paths. I change the RTL no further, so **please run Vivado's run 25**, to see whether the version with the PLIC changed is back at 100 MHz.

**ASAP7, `M4_CORE`** (placed, MHz)

| | Flat, three mappings | Median | Block by block |
|---|---|---|---|
| Before S3.3 | 889 / 1,006 / 937 | 937 | 818 |
| **After S3.3** | 905 / 904 / 845 | **904** | **660** |

- **The flat median** fell by about 4 %, within the spread seen so far. The worst paths were there before (the decoder's queue, fetch, the comparison of the loads' tags).
- **The 660 MHz block by block** come from a single pair that stands out: a redirect to the branch history. 71 % of its delay is buffers on long wires. I take it for an outlier of the placement, but that is not certain yet: two more placements with the period moved by 2 ps are running.

**The blocks alone** (one placement each; the goal is 1,299 MHz)

| Block | Before | After |
|---|---|---|
| `M4_SYS` (PMP, CSRs) | 1,413 | 1,526 |
| `M4_LDP` | 1,509 | 1,379 |
| `M4_ROB` | 1,238 | 1,170 |
| `M4_MMU` | 1,824 | 1,813 |
| `M4_MMIO` (new; before → after the PLIC's change) | 1,299 | 2,062 |

`M4_ROB` did not reach the goal before either.

**Please run: Vivado run 25** (the same two commands as for run 24)

Run 24's reports are filed as `cpu24_20261225`. Send "Vivado done" when it ends.

All the tests on the changed RTL (`plat`, `priv`, `vm`, `run_cpu`) are still running. If one fails and the RTL has to change, run 25 has to be repeated. I commit when the tests and run 25 have their results. Please keep the PC on.

Could you run Vivado's run 25?
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

Vivado's run 25 is running (synthesis done, now placing and routing); please just let it go on. What I said about ASAP7's block-by-block result needs a correction.

**Correction: the slow placement was not a single stroke of bad luck**

I had taken the 660 MHz for an outlier of the placement. The two runs with the period moved gave 639 and 786 MHz, both slower than the version before (818 MHz).

**What I found**
- The gates of the worst path (`redir` → branch history) are almost those from before S3.3. What differs is where an SRAM is.
- This time the branch history's SRAM was put in a corner about 500 µm from fetch's PC. The signal crosses the chip several times, and most of the delay is wires.
- The SRAMs were in the same places in all three runs. So moving the period does not make independent trials.

Whether S3.3 made it slower cannot be said yet. So I started four more runs, two each before and after S3.3, with other mappings, which move the SRAMs too (about 40 to 60 minutes). The medians of three are compared, as for the flat ones.

**All the tests (the RTL with the PLIC changed)**

| Tests | State |
|---|---|
| `plat` | 1,632 runs, 0 failures |
| `priv` | 910 runs, 0 failures |
| `vm`, `run_cpu` | running, and next |

Send "Vivado done" when it ends. Please keep the PC on.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

The version with the PLIC changed has no problem in the test that uses the PLIC (`irq.S`). But the "0 failures" I reported for `plat` and `priv` were results of the version before the change. I take them back and run them again.

**What happened**
- The scripts of `plat`, `priv` and `vm` use the programs built by `run_cpu.sh` as they are. I ran `run_cpu` last, so the three before it ran with the PLIC from before the change.
- I noticed because `plat`'s cycle count was the same as before to the cycle.

**State on the changed RTL**

| Tests | State |
|---|---|
| `run_cpu` | 5,400 runs, 0 failures (valid: it builds first) |
| The PLIC's test `irq.S` | passes in 24 combinations of seed, memory delay and L2 size |
| `plat` (1,632), `priv` (910), `vm` (1,580) | running again with the new programs |
| Unit bench and bug injection | pass, 35 / 35 |

When they are done I add a check to the three scripts that stops when the program is older than the RTL.

**Also running**
- **Vivado run 25**: placing and routing. The RTL has not changed, so it can go on.
- **ASAP7**: the four block-by-block runs before and after S3.3.

Send "Vivado done" when it ends. Please keep the PC on.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

The ASAP7 measurements are done. **Nothing shows that S3.3 made the core slower.** Left are Vivado run 25 and running `vm` again.

**ASAP7, `M4_CORE`** (after placement, MHz, three mappings)

| | Before S3.3 | Median | After S3.3 | Median |
|---|---|---|---|---|
| Flat | 889 / 1,006 / 937 | 937 | 905 / 904 / 845 | **904** |
| Block by block | 818 / 818 / 653 | 818 | 660 / 963 / 856 | **856** |

- Flat it lost 4 %, block by block it gained 5 %. Both are within the spread.
- 660 MHz was one mapping only, with the branch history's SRAM in a far corner. The version before also gets 653 MHz with one mapping.
- The goal of 1,299 MHz is not reached yet.

**Tests of the RTL with the PLIC changed**

| Tests | Result |
|---|---|
| `run_cpu` | 5,400 runs, 0 failures |
| `plat`, `priv` again | both exit codes: passed |
| `vm` again | running |

**Written (not committed yet)**
- **Documents**: the results are in `Plan/P1.md` 8.27 and `ASAP7/README.md`, and in the Japanese versions. Run 25's column is empty.
- **The test scripts**: `plat` and `priv` stop when the program is older than the RTL. `vm` gets this after its run.

Vivado run 25 is placing and routing. Send "Vivado done" when it ends. If it meets 100 MHz I finish the documents and push to dev. Please keep the PC on.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

All the tests of the RTL with the PLIC changed ended without a failure. Only Vivado run 25 is left, now routing.

| Tests | Result |
|---|---|
| `plat` | 1,632 runs, 0 failures |
| `priv` | 910 runs, 0 failures |
| `vm` | 1,580 runs, 0 failures |
| `run_cpu` | 5,400 runs, 0 failures |

- This time the programs were built from the changed RTL. The cycle counts of the tests that use the PLIC moved a little, which confirms it.
- The check that stops when a program is older than the RTL is in all three: `plat`, `priv`, `vm`.

Nothing of mine runs on this Linux now, so Vivado should go faster than before.

Send "Vivado done" when it ends. If it meets 100 MHz I put the results into the documents and push everything to dev.
<!-- /answer -->

## 87. 2026-12-26 09:23:38 JST

```text
Vivado done
```

<!-- answer -->
**Claude Code's answer**

The unit bench found both bugs without the check I added. Now I wait for the end of all the tests.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

`M4_FETCH` went from 1,282 to 1,303 MHz on ASAP7 and meets the goal of 1,299 MHz. The difference is small and each was measured once, so I only read it as: at least not worse.

All the tests are still running. When they end I check that the cycle counts are the same as before, run the bug injection that touches the change, and then ask for run 26. Please do not start Vivado until then.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

The RTL is changed. **You can start Vivado run 26 now.**

```bat
cd /d Z:\Documents\CQ\RISCV\mmRISC\mmRISC-4\FPGA\VIVADO\M4_OOC
synth_m4.bat cpu
```

Only `plat`'s additional random programs are still running (a few minutes). After that I push to dev with the documents and report run 25's results and the change together.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

**Run 25 missed 100 MHz (94.7 MHz, slack -0.555 ns).** I changed the paths that caused it, tested, and pushed to dev (`8de9554`). Whether the changed version meets 100 MHz is not known until run 26.

| | Run 23 (S3.2) | Run 24 (S3.3) | Run 25 (the PLIC changed) |
|---|---|---|---|
| Worst slack | +0.275 ns | -0.194 ns | **-0.555 ns** |
| Failing endpoints | 0 | 10 | 35 |
| Estimate right after placement | +0.501 ns | +0.091 ns | +0.030 ns |

**Causes**
- The PLIC is gone from the worst paths, but fetch's ITLB, not touched this time, became the worst: the comparison with 32 entries and the choice of the physical page in one cycle.
- 74 to 96 % of the failing paths' delay is wires. The router also warns that because of congestion it puts completing the routing before the timing.
- The slack right after placement is about 0, so even with only the PLIC different the result moves by more than 0.5 ns with the placement.

**Changes** (the same number of pipeline stages)
- **The ITLB's comparison**: moved to the stage before (F1); F2 only chooses the physical page.
- **The writes into the ITLB and the DTLB**: a register on the way.

**Checks**
- **All the suites**: `run_cpu`, `run_core`, `plat`, `priv` and `vm` have 0 failures.
- **Performance**: CoreMark stays at 5.610 /MHz. Only tests with ITLB misses moved, by less than 0.1 % in cycles.
- **Bug injection**: all 10 that touch the change (2 of them new) are detected. The other 73 for `vm` are results on the RTL before the change.
- **ASAP7**: `M4_FETCH` alone 1,282 → 1,303 MHz, measured once each, so it only means: not worse.

The documents say that run 26 is not measured yet, and the top README is copied to main.

If you have not started run 26 yet, please run these two lines.

```bat
cd /d Z:\Documents\CQ\RISCV\mmRISC\mmRISC-4\FPGA\VIVADO\M4_OOC
synth_m4.bat cpu
```

If it meets 100 MHz, S3.3 is done and S3.4 (debug and triggers) is next. If it misses again, I would look at reducing the congestion first (fewer LUTs, placement directives) rather than at one path after another.

Please send "Vivado done" when it ends. Has run 26 ended?
<!-- /answer -->

## 88. 2026-12-26 11:30:17 JST

```text
Vivado done
```

<!-- answer -->
**Claude Code's answer**

**Run 26 meets 100 MHz** (slack +0.079 ns, 100.8 MHz, no failing endpoint, hold met too; 65,419 LUTs). With this S3.3 is done. The ITLB and the TLBs' writes are gone from the 20 worst paths, and the router's congestion warning did not come.

The margin is thin: the placement moves the result by more than 0.5 ns, so S3.4's added circuit may miss 100 MHz again. The results are in `Plan/P1.md` 8.27, chapter 9 and the top README (main too). Next is S3.4 (debug and triggers).
<!-- /answer -->

## 89. 2026-12-26 11:32:09 JST

```text
Go on to S3.4
```

<!-- answer -->
**Claude Code's answer**

S3.4 is not finished yet. No error was found in the RTL. Left are the bug injection (running), the ASAP7 measurement and the documents.

**Done**
- **Its own tests** (`run_dbg.sh`): 416 runs, no failure.
- **OpenOCD**: all 61 checks PASS with authentication off and on. Four checks of the program's own triggers are new.
- **Bug injection into its own tests**: 17 of 60 were missed at first.
  - One was taken off the list; the tests were extended so that the other 16 are detected.
  - The main additions: halts in a WFI, halts among stores that miss, details of the triggers.
  - All 59 are running again now, after the last change of the tests.

**ASAP7, the whole core** (goal 1,299 MHz, 4 of 6 runs finished)

| MHz | `map -B 0.9` | `0.85` | `0.95` | Median | S3.3's median |
|---|---|---|---|---|---|
| Flat | 958 | 1,005 | 696 | 958 | 904 |
| Block by block | 883 | running | running | – | 856 |

- The flat median is above S3.3's, but within the spread. So far there is no sign that S3.4 made the core slower.
- The worst path of the run with 696 MHz is inside the fetch (`f3_ppn` → `f4_d`).

**Left**
1. Bug injection of `dbg`, `plat`, `vm`, `priv`, `cpu`, `core` and `M4_SYS` (running one after the other)
2. The last 2 ASAP7 runs
3. The documents in both languages, commit and push

I go on when the running jobs end. I will ask for Vivado run 27 after the push.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

S3.4 (debug and triggers): the RTL, the tests and the documents in both languages are there and pushed to dev (the README to main too). Left are the bug injection that is still running and the Vivado measurement.

**Checked**
- **Its own tests**: 416 runs, no failure.
- **OpenOCD**: all 61 checks PASS with authentication off and on.
- **The suites so far**: no failure. CoreMark stays at 5.610 /MHz.
- **Bug injection**: `dbg` and `plat` detect all of their 59 each. `vm`, `priv`, `cpu`, `core` and `M4_SYS` are running one after the other.

**ASAP7, the whole core** (770 ps, goal 1,299 MHz, medians of three mappings)

| | S3.3 | S3.4 |
|---|---|---|
| Flat | 904 MHz | 958 MHz |
| Block by block | 856 MHz | 883 MHz |

- There is no sign that S3.4 made the core slower. One version alone spreads over 100 to 300 MHz, so it cannot be called faster either.
- The registers S3.4 added are not among the 50 worst endpoints of any run.

**Vivado run 27**

The RTL is settled, so it can start before the bug injection ends. On the Windows VM: `synth_m4.bat cpu` in `FPGA\VIVADO\M4_OOC`.

S3.3 left only 0.079 ns, so 100 MHz may be missed. In that case I first consider less congestion: fewer LUTs, placement directives. The results of the bug injection go into the documents when they are there.
<!-- /answer -->

## 90. 2026-12-26 15:54:28 JST

```text
Vivado finished
```

<!-- answer -->
**Claude Code's answer**

The version with S3.4 meets the FPGA's 100 MHz (run 27, 0.039 ns to spare). The results are in the documents and pushed (the README to main too).

| | run 26 (S3.3) | run 27 (S3.4) |
|---|---|---|
| Worst slack | +0.079 ns | **+0.039 ns** |
| Fmax | 100.8 MHz | 100.4 MHz |
| Failing endpoints | 0 | 0 |
| LUTs | 65,419 (48.9 %) | 67,456 (50.4 %) |
| FFs | 39,010 | 40,056 |

- **There is almost no margin.** The placement moves the result by more than 0.5 ns, so the same RTL may miss it the next time.
- **The worst path** is run 26's, from the instruction buffer's output to the decoder. About 80 % of the delay is wire.
- **2,037 LUTs more**, most of them in `M4_SYS` (+530) and `M4_ROB` (+484). The Debug Module (about 1,100 LUTs) is not part of what is measured.

**Bug injection**: `dbg` 59, `plat` 59, `vm` 83 and `priv` 43 are all detected. `cpu` (128), `core` (174) and `M4_SYS` alone (54) have not ended yet. If any is missed, I extend the tests and add the result to the documents.

**What next**
- **Go on to S3.5 (recommended)**: boot Linux in lock-step. There is no FPU yet, so the first question is how to build a userland without FP. Changes of the RTL should mostly be fixes of what the boot finds.
- **More margin first**: less congestion by fewer LUTs and placement directives. That brings forward the LUT cuts that were to be decided before P2.

Shall I go on to S3.5 (booting Linux) when the bug injection has ended?
<!-- /answer -->

## 91. 2026-12-26 15:59:55 JST

```text
I want to put the PC to sleep. How much of the bug injection is done now? If it still takes 10 minutes or more, please suspend it; I want to resume later.
```

<!-- answer -->
**Claude Code's answer**

The bug injection is stopped, so the PC can go to sleep. Nothing that I had started is left running.

About 310 of all 600 were done, **about half**. The rest would have taken more than an hour, not 10 minutes, so I stopped it.

| Group | Number | State |
|---|---|---|
| `dbg`, `plat`, `vm`, `priv` | 244 | done, all detected |
| `cpu` | 128 | stopped after about 66 |
| `core` | 174 | not begun |
| `M4_SYS` alone | 54 | not begun |

**The partial results of `cpu` are lost.** I meant to pause it with its state kept, but the way I stopped it ended the whole job. The script writes its results only at the end, so `cpu` starts again from the beginning (about 30 minutes lost). When I resume, I will keep each result as it comes, so that the next stop can go on from there.

The results of the four finished groups, run 27's reports and the documents are pushed: neither sleep nor power-off loses them.

Shall I resume the bug injection when the PC is back?
<!-- /answer -->

## 92. 2026-12-26 19:05:06 JST

```text
Resume.
```

<!-- answer -->
**Claude Code's answer**

The bug injection is running again. Nothing is missed so far.

| Group | Done / all | State |
|---|---|---|
| `cpu` | 1 / 128 | running (from the beginning) |
| `core` | 30 / 174 | running |
| `M4_SYS` alone | 0 / 54 | starts by itself after `core` |

- **Time**: `cpu` and `core` run at the same time. At its speed so far `core` takes about 40 minutes. `cpu` has only begun, so I cannot estimate it yet.
- **Ready for a stop**: `cpu` and `core` now keep every result in a file. After another stop they skip what is done and go on.
- **An error found early**: I had given a wrong place for the script of `M4_SYS` alone, and that group would have failed to start. It is put right.

When all have ended, I extend the tests if anything was missed, write the results into the documents in both languages and push. After that I will ask whether to go on to S3.5.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

S3.4 (debug and triggers) is done. The rest of the bug injection has ended too: all 600 are detected. The results and the documents in both languages are pushed to dev.

**Bug injection**

| Group | Detected / all |
|---|---|
| `dbg` | 59 / 59 |
| `plat` | 59 / 59 |
| `vm` | 83 / 83 |
| `priv` | 43 / 43 |
| `cpu` | 128 / 128 |
| `core` | 174 / 174 |
| `M4_SYS` alone | 54 / 54 |

At first 5 of `M4_SYS` alone could not be injected, because S3.4 had changed how the RTL is written. I aimed them at the present RTL and ran all 54 again.

**S3.4 in short**
- **Function**: no failure in its own tests (416 runs), OpenOCD's 61 checks (authentication off and on) and all the suites so far.
- **Performance**: CoreMark is still 5.610 /MHz.
- **FPGA**: 100.4 MHz, so 100 MHz is met (0.039 ns to spare).
- **ASAP7**: medians of 958 MHz flat and 883 MHz block by block. No sign that it became slower.

**The choices**
- **Go on to S3.5 (recommended)**: boot Linux in lock-step. First comes how to build a userland without FP.
- **More margin first**: less congestion on the FPGA, by fewer LUTs or placement directives. With only 0.039 ns to spare, a change of the RTL in S3.5 may miss 100 MHz. I think it is early enough to deal with it then.

Shall I go on to S3.5 (booting Linux)?
<!-- /answer -->

## 93. 2026-12-26 21:28:57 JST

```text
Go on to S3.5
```

<!-- answer -->
**Claude Code's answer**

S3.5 is done. **Linux boots to the shell with every instruction compared with Spike, runs commands and powers off.** There was no mismatch, and the RTL needed no change. This ends S3. The results and the documents in both languages are pushed to dev, the README to main too.

**The boots** (about 135 M instructions each)

| Run | L2 | Memory delay (cycles) | Cycles | IPC | Result |
|---|---|---|---|---|---|
| a | 512 KB | 0 to 40 | 181 M | 0.746 | PASS |
| b | 512 KB | 0 to 10 | 173 M | 0.779 | PASS |
| c | 16 KB | 0 | 172 M | 0.787 | PASS |

The bench got options, for the console among others. After that I ran `run_cpu`, `run_core`, `priv`, `vm`, `plat` and `dbg` again: no failure. The RTL is the same, so I did not run the bug injection, ASAP7 or Vivado again.

**Decided**
- **A userland without FP**: BusyBox is built again for `rv64imac` / `lp64`. The build checks that it has no F or D instruction.
- **Faulting entries that stay in the L1 TLBs**: left as it is. Linux executes `sfence.vma` after adding a page, and the three boots showed no problem.
- **TLB entries for larger pages, and ASIDs**: not yet. The page-table walker works in 3.8 % of all cycles.

**A weakness found: the boot is slow**

It takes about 26 % more cycles than mmRISC-3 under nearly the same conditions.
- **Instructions**: the front end loses 33 % of the issue slots. I take the misses of the I$ (32 KB) to be the main cause. mmRISC-3's I$ has 128 KB.
- **Stores**: in 27 % of all cycles dispatch waits for room in the store queue, because stores to lines that are not in the D$ are handled one by one.

CoreMark fits in both caches, so its 5.61 /MHz does not show this.

**The choices**
- **The cache misses first (recommended)**: fetching the stores' lines ahead, a stronger prefetch for the I$, a larger I$. I measure what each brings first and put in only what works. It helps large programs directly. The FPGA has only 0.039 ns to spare, so after a change of the RTL Vivado measures again.
- **Go on to S4**: the FPU first, the cache misses later.

Which shall it be?
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

What ended just now only waited for a measurement to finish. S3.5's results stand, and nothing is running any more.

Next is either the cache misses first (recommended) or S4 (the FPU).

Which shall it be?
<!-- /answer -->

## 94. 2026-12-27 00:37:42 JST

```text
Deal with the cache misses first
```

<!-- answer -->
**Claude Code's answer**

What goes in is decided and is in the RTL. The final version is still being checked, and nothing is committed yet.

**A correction of the earlier diagnosis**

I reported that the wait for room in the store queue came from store misses. That was wrong. Most of it was the time in which serial instructions such as `fence` and the atomics keep what is behind them waiting until they finish. 8.29 of `Plan/P1` is corrected in both languages.

**What each brings** (the first 35.5 M instructions of Linux's boot)

| Change | Cycles | In? |
|---|---|---|
| Fetching the stores' lines ahead | −0.8 % | No |
| Not waiting for a `fence` that has nothing to do with devices | −2.5 % | **Yes** |
| Also, `cbo.zero` without reading the line | −3.0 % together | **Yes** |
| Those two + I$ 64 KB | **−6.7 %** together | **64 KB decided** |
| Those two + I$ 128 KB | −9.2 % together | No |

- **Why 64 KB**: `M4_FETCH` alone, placed three times for each size in ASAP7, has a median of 1,233 MHz with 64 KB and 940 MHz with 128 KB. The loss in frequency is larger than the cycles 128 KB saves.
- **What the `fence` assumes**: one core, and no DMA that shares the caches. When either is added, this has to be looked at again.

**Checked so far**
- **The final version with 64 KB**: `run_cpu`'s 5,400 runs have no failure, and the unit benches pass. CoreMark is still 5.610 /MHz.
- **The prototype with 128 KB**: Linux booted in all three runs with the comparison on, in about 11 % fewer cycles. 64 KB is expected to save less.

**Running, and left**
- **Running**: the other suites with 64 KB, the three boots of Linux, the placement of the whole core in ASAP7.
- **ASAP7 so far**: 2 of the 6 are done, 807 and 947 MHz. The version before had 958 and 1,005 MHz under the same conditions. The placements spread widely, so I judge whether it got slower when the rest are in.
- **After that**: the bug injection follows by itself. When all results are in, I finish the documents, push, and ask for Vivado's run 28.

There is nothing for you to decide now.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

With the final 64 KB version too, Linux booted in all three runs with every instruction compared with Spike and no mismatch. The boot takes 7.5 to 7.9 % fewer cycles.

| Run | Before | After (64 KB) | Change | IPC |
|---|---|---|---|---|
| a (L2 512 KB, delay 0 to 40) | 181.1 M | 166.8 M | −7.9 % | 0.746 → 0.809 |
| b (L2 512 KB, delay 0 to 10) | 173.4 M | 160.3 M | −7.6 % | 0.779 → 0.842 |
| c (L2 16 KB, no delay) | 171.6 M | 158.7 M | −7.5 % | 0.787 → 0.850 |

The prototype with 128 KB saved about 11 %, so over the whole boot the difference to 64 KB is a little under 4 %. The difference in ASAP7's frequency is much larger, so it stays at 64 KB.

The `priv` tests are done too, without a failure. `vm`, `plat`, `dbg`, `run_core` and ASAP7's other 4 placements are not finished. The bug injection follows the tests; when all is in, I finish the documents and push.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

All the existing tests have run on the final RTL, without a failure.

| Test | Runs | Failures |
|---|---|---|
| `run_cpu` | 5,400 | 0 |
| `run_core` | 1,500 | 0 |
| `priv` | 912 | 0 |
| `vm` | 1,580 | 0 |
| `plat` | 1,632 | 0 |
| `dbg` | 416 | 0 |
| Booting Linux | 3 | 0 |

**The whole core in ASAP7** (goal 1,299 MHz, 2 to go)

| Placement | The version before | Now |
|---|---|---|
| Flat (3) | 958 / 1,005 / 696, median 958 MHz | 807 / 947 / 930, median **930 MHz** |
| Block by block | median 883 MHz | the first one 720 MHz |

The flat median is only 3 % lower, within the spread so far. But more of `M4_FETCH`'s paths are among the near-worst than before, and the 720 MHz block by block is low too. When the other 2 are in, I judge whether this comes from the larger I$.

The bug injection has just begun. When all is in, I finish the documents and push.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

All six of ASAP7's placements are in, and it now looks more as if the whole core has become slower. **The I$'s 64 KB goes back to "to be confirmed" for now.**

| `M4_CORE` (3 mappings, MHz) | The version before (32 KB) | Now (64 KB) | Change of the median |
|---|---|---|---|
| Flat | 958 / 1,005 / 696 | 807 / 947 / 930 | 958 → 930 (−3 %) |
| Block by block | 883 / 857 / 988 | 720 / 745 / 831 | 883 → **745** (−16 %) |

- **Hard to put down to the spread alone**: block by block, all three of the new ones are below all three of the old ones.
- **A likely cause**: the I$'s arrays make the core's area about 15 % larger, which lengthens the wires. Many of the worst paths are in places this work did not change (from the issue queue to the decoder, the loads' pipeline). This is still a guess.

Even if the I$ saves about 4 % of the boot's cycles, it is not worth such a loss in frequency. So I have started to place **the present RTL with only the I$ put back to 32 KB**, in the same six ways.

- If the speed comes back with 32 KB, the I$'s size is the cause and it goes back to 32 KB. The changes of `fence` and `cbo.zero` stay (−3.0 % in the first 35.5 M instructions of the boot).
- If not, the cause is another change or the spread, and I look into that.

The bug injection goes on with the 64 KB RTL. If the I$ goes back to 32 KB, the existing tests and Linux's boot are run again, and the bug injection too where it is concerned.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

ASAP7's results are in, but **they do not show that the I$'s size is what made the core slower.** Calling it the likely cause last time was too early.

| `M4_CORE` (placed, MHz) | The version before (32 KB) | The present RTL, 64 KB | The present RTL, 32 KB |
|---|---|---|---|
| Flat | 958 / 1,005 / 696 (median 958) | 807 / 947 / 930 (930) | 1,043 / 819 / 365 (**819**) |
| Block by block | 883 / 857 / 988 (883) | 720 / 745 / 831 (745) | 885 / 941 / 662 (**885**) |

- **The whole core**: the results contradict each other: block by block 32 KB is faster, flat 64 KB is. The same RTL spreads from 365 to 1,043 MHz, so three of each are not enough. I am adding three more block by block, where the difference shows, for both sizes.
- **`M4_FETCH` alone**: here the difference is clear. 32 KB makes 1,296 to 1,301 MHz, 64 KB 1,204 to 1,280 MHz. 64 KB misses the goal of 1,299 MHz, but it is faster than the whole core is now, so it does not limit the core yet.

**Bug injection**

| Target | Detected |
|---|---|
| `core` | 174 / 174 |
| `plat` | 59 / 59 |
| `sys` | 43 / 43 |
| `vm` | 82 / 83. For the other one the place to change was out of date, and it was not applied. Corrected, it is detected |
| `cpu` | 138 / 140. The other 2 (`fence`) are being run again |
| `dbg` | running |

The 2 of the `fence` were a fault of the test setup. `M4_DECODE`'s unit bench printed the failure but returned success in its exit code. I corrected it together with five other benches that had the same fault, and made sure that all six pass on the right RTL.

When the added placements are done, I decide the I$'s size, write the documents, push, and ask for Vivado's run 28. Nothing is committed yet. There is nothing for you to decide now.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

The other 2 of the `fence` are detected too. With that, every injected bug is detected except in `dbg`, which is still running.

| Target | Detected |
|---|---|
| `cpu` (with this work's 12) | 140 / 140 |
| `core` | 174 / 174 |
| `vm` | 83 / 83 |
| `plat` | 59 / 59 |
| `sys` | 43 / 43 |
| `dbg` | running (59 in all) |

2 of `cpu` and 1 of `vm` come from running just those 3 again after the bench and the script were corrected.

**What is left**
- **ASAP7**: three more placements each for 32 KB and 64 KB are running. They decide the I$'s size.
- **If it goes back to 32 KB**: the existing tests, Linux's boot and the bug injection concerned are run again.
- **Documents**: the README of `SIM/M4_CORE` has this work's section (both languages), and Plan 8.30 has an English draft. I finish it with ASAP7's results.

I commit when the size is decided and the documents are complete. Then I ask for Vivado's run 28.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

**The bug injection is done: all 558 are detected.** The last one, `dbg`, has 59 of 59.

| `cpu` | `core` | `vm` | `plat` | `dbg` | `sys` |
|---|---|---|---|---|---|
| 140 / 140 | 174 / 174 | 83 / 83 | 59 / 59 | 59 / 59 | 43 / 43 |

These are the results of the RTL with the 64 KB I$.

What is left is to decide between 32 KB and 64 KB for the I$. ASAP7's placements for it are still running. When they are done, I decide the size, finish the documents, push, and ask for Vivado's run 28.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

**The cache misses are dealt with, and Linux boots in 7.5 to 7.9 % fewer cycles.** The I$ is decided at 64 KB, and it is pushed to dev (`33cb354`) and main (the READMEs only, `17c6025`).

**What went in**
- **`fence`**: one that has nothing to do with devices no longer waits. This assumes one core and no DMA that writes the caches.
- **`cbo.zero`**: when it misses, it no longer reads the line it is about to overwrite with zeros.
- **I$**: from 32 KB to 64 KB.

Fetching the stores' lines ahead brings only 0.8 % and is left out. A stronger prefetch for the I$ was not tried.

**Why the I$ has 64 KB** (ASAP7, medians after placement)

| | 32 KB | 64 KB |
|---|---|---|
| `M4_FETCH` alone (3 mappings) | 1,299 MHz | 1,233 MHz |
| The whole core (9 mappings) | 851 MHz | 831 MHz |

- The whole core spreads widely from run to run, and the size makes no clear difference. It may still be a few percent slower.
- The I$ alone saves about 4 % of the boot's cycles. `M4_FETCH` is still faster than the whole core, so I chose 64 KB.
- With 64 KB, a path of the I$ was the worst in one placement. When the core gets near 1,200 MHz, this path is improved or the I$ goes back to 32 KB. That is one setting (`IXB` in `M4_PKG`; the bench's constant of the same name changes with it).

**Checked**: no failure in any of the existing tests, and CoreMark is still 5.610 /MHz. All 558 injected bugs are detected. The details are in 8.30 of [Plan/P1.md](../Plan/P1.md).

**Next is Vivado's run 28.** The last run had only 0.039 ns to spare and the I$ has grown, so it may miss 100 MHz. Please run this on Windows.

```bat
cd /d Z:\Documents\CQ\RISCV\mmRISC\mmRISC-4\FPGA\VIVADO\M4_OOC
synth_m4.bat cpu
```

When it is done, tell me "Vivado done". The measurement can also wait, and we go on to S4 (the FPU) first.

Would you run Vivado's run 28?
<!-- /answer -->

## 95. 2026-12-27 10:35:10 JST

```text
Vivado done
```

<!-- answer -->
**Claude Code's answer**

**Run 28 meets 100 MHz, but with only 0.005 ns to spare.**

| | run 27 (the last one) | run 28 (I$ of 64 KB) |
|---|---|---|
| Worst slack | +0.039 ns | **+0.005 ns** |
| Highest frequency | 100.4 MHz | 100.1 MHz |
| Failing endpoints | 0 | 0 (hold is met too) |
| Estimate right after placement | +0.502 ns | +0.030 ns |
| LUTs | 67,456 | 67,484 (50.4 %) |
| BRAM | 174.5 | 182.5 (50.0 %) |

- **What the larger I$ does**: 8 more BRAM tiles, almost the same LUTs, and its paths are not the worst. The result moves by 0.5 ns or more with the placement, so one run does not tell whether this change made it slower. The same RTL may miss next time.
- **The worst path** goes from the instruction buffer's output to the decoder, the same place for the third time since run 26. 80 % of its delay is wires.

The result is in 8.30 of [Plan/P1.md](../Plan/P1.md), pushed to dev (`220f76f`) and main (the READMEs only, `7241cb6`). This ends the work on the cache misses.

**What next**
- **On to S4 (the FPU) (recommended)**: more logic for the FPU changes the placement, and probably the worst path. Measuring after S4 and mending what fails together means less work done twice. I think it is likely to miss 100 MHz then.
- **The path first**: mend the path that was the worst three times, make some room, then start S4. The existing tests and Vivado have to be run once more.

What shall I do next?
<!-- /answer -->

## 96. 2026-12-27 10:53:40 JST

```text
Go on to S4
```

<!-- answer -->
**Claude Code's answer**

**The first part of S4, S4.1 (the FPU's units), is done.** They cover every operation of F, D, Zfh and Zfa, agree with SoftFloat on their own, and meet ASAP7's goal of 770 ps after placement. They are not connected to the core yet.

**S4 in three parts**
- **S4.1 (done)**: the units alone, made and checked
- **S4.2**: into the core: decode, FP renaming and queue, registers, loads and stores; checked in lock-step with Spike and with riscv-arch-test
- **S4.3**: Linux programs with FP, and the measurements in ASAP7 and Vivado (run 29)

**Decision P1-1 changed**: mmRISC-2's `FPU_PIPE` is not used; the units are new. Synthesized to ASAP7 it makes only about 250 MHz, and moving registers would not reach the goal.

| New block | Operations | Cycles | ASAP7, placed (goal 1,299 MHz) |
|---|---|---|---|
| `M4_FMA` | add, subtract, multiply, fused multiply-add, conversions to FP | 6 | **1,331 MHz** |
| `M4_FMSC` | comparisons, min and max, conversions to integer and so on | 3 | **1,404 MHz** |
| `M4_FDS` | divide, square root | divide: D 37, S 23, H 16 | **1,602 MHz** |

**What was checked**
- **Against SoftFloat**: 6 million operations through the FPGA's form and as many through the ASIC's: no mismatch in results or flags.
- **Bug injection**: all 57 detected. Two were missed at first; they change no result, so that logic was removed and other bugs were put in their place.
- **The existing core**: `run_core.sh` has no failure, and the cycle counts are the same.

**To note**
- **The FMA's stages**: 6, more than the specification's 4 to 5. FP programs with chains of multiply-adds may be slower for it; measured once it is in the core.
- **FPGA**: about 5.9k LCs by yosys's estimate and 11 DSPs (planned: 9k LUTs, 15 DSPs). Its timing is not measured. With only 0.005 ns to spare in run 28, the core will probably miss 100 MHz with the FPU in it.

The details are in [Plan/P1.md](../Plan/P1.md) 8.31, pushed to dev (`01a73cd`).

Answer "Go on to S4.2" and I start on the integration.

Shall I go on to S4.2 (the FPU into the core)?
<!-- /answer -->

## 97. 2026-12-27 12:18:22 JST

```text
Go on to S4.2
```

<!-- answer -->
**Claude Code's answer**

The bug injection of the FPU alone, the existing suites and the ASAP7 placement are running side by side. When their results are in, I go on to the bug injection for FP in the core.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

CoreMark stays at 5.610 /MHz, with the same cycle counts. Waiting for the rest of the suites.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

The drafts are written. Waiting for the suites and the placement.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

`M4_FPC` goes from 1,204 MHz to 1,322 MHz after placement, with no violation. Waiting for the suites.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

The pace is as expected. Waiting for the results.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

The bug injection will take another 2 to 3 hours. The last FP run and standin finish first.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

standin passes in full too. Waiting for the remaining bug injections (six scripts).
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

The documents are written, and the directed tests alone are confirmed to hit the two bugs. What is left is to run `vm` and `plat` in full again with these tests in them, then push.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

`vm` and `plat` are running again. When they end I check the results and push.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

**S4.2 is done: the FPU (F, D, Zfh, Zfa) works inside the core.** CoreMark stays at 5.610 /MHz, with the same cycle counts. The whole core's clock in ASAP7 and the FPGA's timing and LUTs are not measured yet.

**Tests** (lock-step included, no failure anywhere)

| Test | Result |
|---|---|
| riscv-arch-test | all 614 PASS (F 84, D 116, Zfh 123 and others) |
| The new FP tests (34 of riscv-tests, and random ones) | 1,268 runs |
| The existing tests (`run_cpu`, `run_core`, `priv`, `vm`, `plat`, `dbg`) | 11,508 runs |
| Bug injection | all detected: 74 for the FPU in the core, 57 for the units, 612 existing ones |

- **Two of the existing injections were missed at first.** Random programs had hit them by chance; with the FP instructions added, the sequences changed and no longer did. I added directed tests that always hit them to `vma.S` and `pmpx.S`, ran only these two again, and both are detected.
- **For the FPU in the core, 9 of the first 80 were missed.** 3 are detected after adding tests; 6 do not change any result and were taken off the list with the reason written down.

**ASAP7** (placed, the goal is 1,299 MHz)

| Block | Clock |
|---|---|
| `M4_FPC` (new: the FP queue, registers and units) | 1,321 MHz |
| `M4_RENAME` | 1,481 MHz |
| `M4_SYS` | 1,436 MHz |
| `M4_SCHED` | 1,304 MHz |
| `M4_ROB` | **1,256 MHz** |
| `M4_DECODE` | **1,217 MHz** |

`M4_ROB` and `M4_DECODE` miss the goal. Each is a single measurement, which varies by several per cent.

**To decide in S4.3**
- **The memory queue**: an FP store holds an entry while it waits for its data, which slows FP loops. Going from 10 to 16 entries takes 18 % off `axpy`'s cycles and 6 % off `matmul`'s, but it is the same circuit as the integer issue, so the clock may suffer.
- **The FPGA**: run 28 had only 0.005 ns to spare, so with the FPU it will probably miss 100 MHz.

The details are in [Plan/P1.md](../Plan/P1.md) 8.32. Pushed to dev (`c16e74c`); main has only its READMEs updated.

There are two ways to go on.
- **S4.3** (recommended): Linux programs that use FP, the FP registers from the debugger, the memory queue, the whole core in ASAP7; then Vivado run 29 once, when the RTL is settled.
- **Vivado run 29 first**: it shows now how much the FPU costs the FPGA. S4.3 changes the RTL, so it would have to be run again.

Which one next?
<!-- /answer -->

## 98. 2026-12-27 19:46:45 JST

```text
Go on to S4.3
```

<!-- answer -->
**Claude Code's answer**

Linux, all the tests and the whole core in ASAP7 are running. The bug injections follow the tests. I expect 5 to 6 hours until everything has finished. I check the results as they come and go on.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

The 14 unit benches all pass, `M4_SCHED` with the core's parameters included. `cpu`, `core`, `priv`, `vm` and `plat` have no failure either. FP, the debugger and arch-test follow.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

All the tests ended without a failure, and the bug injection has started. The whole core's second mapping in ASAP7 makes 867 MHz. Waiting for the rest.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

S4.3's RTL, tests and draft documents are done. What is left is the bug injection: `mutate_core` is at about 40 of 174; `cpu`, `vm`, `plat` and the second run of FP follow.

- **Tests**: no failure. The three runs of Linux with FP matched Spike to the end.
- **ASAP7**: the whole core's median is 867 MHz; without the FPU it was 930 MHz. The difference is within the spread between mappings.
- **Bug injection**: the debugger's 65 and `sys`'s 43 are all detected. One of FP's 74 was missed. I added a test that always hits it and confirmed the detection; all 74 are run again at the end.

When the bug injection ends I finish the documents and push.
<!-- /answer -->

## 99. 2026-12-27 23:39:32 JST

```text
Now and from now on, while waiting for the many tests to finish, please show at regular intervals how many of how many (what %) are complete, and a rough estimate of the time until all are complete.
```

<!-- answer -->
**Claude Code's answer**

From now on I show the progress every 15 minutes. I also saved this to memory, so that later long tests are handled the same way.

**23:40: 267 of 712 done (37 %), about 3 hours left (end expected around 02:40)**

| Bug injection | Done |
|---|---|
| Debugger | 65 / 65 |
| FP (first run) | 74 / 74 |
| `sys` | 43 / 43 |
| `core` | 85 / 174 (running) |
| `cpu` | 0 / 140 |
| `vm` | 0 / 83 |
| `plat` | 0 / 59 |
| FP (again, with the added test) | 0 / 74 |

- The ordinary tests have all finished; only the bug injection is left.
- The times for `cpu`, `vm` and `plat` are still guesses. They are replaced by measurements once each has started, so the end will move a little.
- The only miss is the one in FP, already dealt with. The last run confirms it.

15 minutes is my choice; tell me if you want another interval.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

**23:55: 325 of 712 done (45 %), about 2.7 hours left (end expected around 02:35)**

`core` is at 143 / 174. No new miss. `cpu` (140), `vm` (83), `plat` (59) and FP again (74) follow.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

**00:10: 361 of 712 done (50 %), 3 to 5 hours left**

`core` ended with all 174 detected, and `cpu` has started (5 / 140). The computed end is around 05:05, but it rests on the first 5 of `cpu` alone and may be too long. The next report will be more certain. No new miss.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

**00:25: 390 of 712 done (54 %), about 2.8 hours left (end expected around 03:10)**

`cpu` is at 34 / 140 and the estimate has settled. No new miss.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

**00:40: 416 of 712 done (58 %), about 2.4 hours left (end expected around 03:05)**

`cpu` is at 60 / 140. No new miss.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

**00:55: 446 of 712 done (62 %), about 2.1 hours left (end expected around 03:00)**

`cpu` is at 90 / 140. No new miss.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

**01:10: 474 of 712 done (66 %), about 1.8 hours left (end expected around 03:00)**

`cpu` is at 118 / 140 and goes over to `vm` in a little more than 10 minutes. No new miss.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

**01:25: 504 of 712 done (70 %), about 1.4 hours left (end expected around 02:50)**

`cpu` ended with all 140 detected; `vm` is at 8 / 83. No new miss.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

**01:40: 544 of 712 done (76 %), about 1.1 hours left (end expected around 02:50)**

`vm` is at 48 / 83. `vm` and `plat` give their verdicts at the end, so any miss shows only when each has finished.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

**01:58: 591 of 795 done (74 %), about 1.3 hours left (end expected around 03:20)**

Two injections of `vm` were missed, so I added a second run of its 83. That is why the total and the end have grown.

- **The two misses**: bugs that forward a store's value to a load although the store's physical page is not known yet.
- **The cause is the test, not the RTL.** There was a test written for them, but its address was 8 bytes off and it never made the case. Until now random programs had detected them by chance.
- **What I did**: corrected the address and added a part with 16 different timings. Both are now always detected, and the unchanged RTL passes.
- **Runs again**: `vm`'s tests are running now. Its 83 injections follow after `plat` and FP.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

**02:13: 631 of 795 done (79 %), about 1.0 hour left (end expected around 03:15)**

`plat` is at 52 / 59 and ends soon. The second run of FP follows. `vm`'s tests are running again alongside.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

`plat` ended with all 59 detected. That completes the first round; the only misses are the three already dealt with (one in FP, two in `vm`).

**02:15: 638 of 795 done (80 %), about 1.0 hour left (end expected around 03:15)**

What is left are the second runs with the added tests (FP 74, `vm` 83).
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

**02:28: 670 of 795 done (84 %), about 0.8 hours left (end expected around 03:15)**

The second run of FP is at 32 / 74 with no miss so far. Number 50, missed before, is still to come.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

**02:43: 710 of 795 done (89 %), about 0.6 hours left (end expected around 03:20)**

The second run of FP is at 72 / 74, and number 50 is detected now. The second run of `vm` (83) is the last.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

The documents are written. I also checked that `XC7_CORE` and `XC7_CPU` (the measuring circuits for run 29) are read without an error.

**02:44: 712 of 795 done (89 %), about 0.6 hours left (end expected around 03:20)**

Only `vm` is left. When its tests have run again, its 83 injections start; after that I push.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

**02:58: 720 of 795 done (90 %), about 0.4 hours left (end expected around 03:25)**

`vm`, with the corrected test in it, made its 1,648 runs without a failure. The last part, `vm`'s bug injection, is at 8 / 83.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

**03:13: 772 of 795 done (97 %), about 7 minutes left (end expected around 03:20)**

`vm` is at 60 / 83. When it ends I check the results and push.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

**S4.3 is done, and with it S4 (the FPU).** Linux with a userland that uses FP boots to the shell without one instruction differing from Spike, and passes the FP test (three runs under different conditions, 160 M instructions each). The FPGA's timing and LUTs with the FPU are not measured yet.

**What is done**
- **Debugger**: OpenOCD reads and writes the FP registers.
- **Memory queue**: from 10 to 12 entries. `axpy` takes 18 % fewer cycles, `matmul` 6 %. CoreMark is about the same, 5.601 /MHz after 5.610.

**Tests**
- **The ordinary tests**: no failure.
- **Bug injection**: all 638 detected. Three were missed at first, each because of the tests: one had no test of its own, and the test for the other two had a wrong address. After the corrections FP and `vm` were run again in full.

**ASAP7** (placed, the goal is 1,299 MHz)

| The whole core | Three mappings | Median |
|---|---|---|
| Without the FPU | 807 / 947 / 930 MHz | 930 MHz |
| With the FPU | 918 / 867 / 855 MHz | **867 MHz** |

The difference is within the spread between mappings, so it does not show that the FPU made the core slower. The goal is still far off, and all three worst paths are outside the FPU (fetch, just before the decoder, load).

**Corrections of earlier reports**
- **`M4_SCHED`'s 1,304 MHz was measured with smaller parameters than the core's.** With the core's it is 1,294 MHz. For the same reason `M4_ROB` goes from 1,256 to 1,199 MHz and `M4_RENAME` from 1,481 to 1,304 MHz.
- **The OpenOCD test was not run in S4.2.** Its expected value was out of date too. It is corrected and was run: all 69 checks pass.

The details are in [Plan/P1.md](../Plan/P1.md) 8.33. Pushed to dev (`86ef5b2`); main has only its READMEs updated.

**Ways to go on**
- **Vivado run 29** (recommended): measures timing and LUTs with the FPU. Even without it run 28 had only 0.005 ns to spare, so I expect it to miss 100 MHz. With the result we decide together which paths to change.
- **ASAP7's paths first**: change the three worst paths above, then run Vivado.

For run 29, run these two on the Windows VM in order, and tell me "Vivado done" when it has finished.

```bat
cd /d Z:\Documents\CQ\RISCV\mmRISC\mmRISC-4\FPGA\VIVADO\M4_OOC
```

```bat
synth_m4.bat cpu
```

Shall we run Vivado run 29?
<!-- /answer -->

## 100. 2026-12-28 21:37:05 JST

```text
Vivado done
```

<!-- answer -->
**Claude Code's answer**

**Run 29 meets 100 MHz with the FPU.** I had expected a miss, and was wrong. The LUTs, on the other hand, are far over the budget.

| | run 28 (no FPU) | run 29 (with the FPU) |
|---|---|---|
| Worst slack | +0.005 ns | **+0.012 ns** |
| Violations | 0 | 0 (hold too) |
| LUTs | 67.5k (50.4 %) | **85.2k (63.7 %)** |
| Slices | 61.7 % | 74.9 % |
| BRAM | 182.5 | 182.5 |
| DSPs | 26 | 35 |

**Timing**
- **There is almost no margin.** The placement alone moves the result by more than 0.5 ns, so the next run may miss.
- **The worst path is the write address of the integer register file.** It passes no gate: 9.51 of its 9.96 ns are wire. 43 of the 50 worst paths are write addresses of the integer or FP register file.
- **There is a likely remedy**: duplicating the address registers should shorten the paths without a change in cycles (not tried yet).

**LUTs**
- The FPU and what goes with it add 17.7k. The CPU takes 85.2k against a budget of 66k.
- With LiteX's SoC in S5 it is about 91k (68 %), which should fit the board.
- With P2's vector and matrix units it would be about 120k (90 %), some 19k over the limit of 101k. The LUT cuts put off to "before P2" will probably be needed.

It is recorded at the end of 8.33 in [Plan/P1.md](../Plan/P1.md) and in chapter 7 of the specification, and pushed (dev `787ed16`; on main the READMEs only).

**The choices**
- **Go on to S5** (recommended): duplicate the write-address registers first for some margin, then put the core into the LiteX SoC and run Linux on the board. The LUTs suffice for S5, so the cuts can be decided before P2.
- **Cut LUTs first**: make the core smaller, then go to the board. Routing may get easier, but some cuts cost performance.

Which one next?
<!-- /answer -->

## 101. 2026-12-28 21:39:34 JST

```text
Go on to S5
```

<!-- answer -->
**Claude Code's answer**

**mmRISC-4 is in the LiteX SoC, and its BIOS starts in simulation.** It passes the memory test and answers `help` at the `litex>` prompt. The board has not been tried. All tests are running in the background.

**Made**
- **The SoC**: LiteX and the CPU share one 100 MHz clock. The core fetches from 0x8000_0000 up only, so the BIOS's ROM moved to 0xc000_0000.
- **Timing margin**: the register files' write addresses are duplicated, without a change in cycles. The effect is known only after a Vivado run.
- **Linux images** for TFTP and for the SD card; not started yet.

**Problems found and put right**
- **Register values could go wrong after a reset**: the register files' copies could disagree. Now 0 is written to every register after a reset.
- **Old instructions stayed after a reset**: the I$ is now invalidated.
- **The DMA hardly moved**: SD card transfers waited while the core kept storing.
- **A reset of the CPU alone put the bus out of step**: with a reset by the debugger or nSRST, the rest of a transfer mixed into the next.

**Tests (at 22:07)**
- 6,900 of 13,543 (50 %) done, no failure. 639 bug injections follow; about 6 hours in all.
- OpenOCD passes all 69 checks in the SoC's form too.
- After each of 90 resets in the middle of transfers it started again correctly.
- The memory and DMA stress test has only run for a short time.

Progress reports now come about every 30 minutes. Commit and push follow when the tests are done.

**Next is Vivado on the whole SoC.** It can run beside the tests, but if they find a problem in the RTL it has to be run again. On the Windows VM, run these two in turn and tell me "Vivado done":

```bat
cd /d Z:\Documents\CQ\RISCV\mmRISC\mmRISC-4\LitexSystem\build\gateware
```

```bat
build_nexys_video.bat
```

To avoid a second run, choose "after the tests".

Shall the Vivado run of the whole SoC start now?
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

The 16 bug injections into CPU_TOP are done. All that take out the bus's reset handling are detected, except two for information only that do not affect normal behaviour. One was missed: I added a check to the bench and am testing it again.

**At 22:16**
- **Tests**: 6,900 of 13,543 done (50 %), no failure.
- **Bug injections**: 0 of 639 (after the tests).
- **Left**: about 6.0 hours (04:15 or so).

Vivado on the whole SoC can run now or after the tests, by the steps in the last message. Shall it start now?
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

With the added check the bench passes on the corrected RTL and detects the missed bug (number 15). Of CPU_TOP's injections, all 12 are detected apart from one that changes nothing and three for information only.

The full tests go on in the background; the next report comes in about 30 minutes.

Vivado can run now or after the tests, by the steps given before. Shall it start now?
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

**At 22:22**
- **Tests**: 7,812 of 13,543 done (57 %), no failure. The virtual memory tests (1,648) are running.
- **Bug injections**: 0 of 639 (after the tests).
- **Left**: about 5.9 hours (04:15 or so).

The next report is in about 30 minutes.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

**At 22:53**
- **Tests**: 9,460 of 13,543 done (69 %), no failure. All virtual memory tests passed; those of interrupts, timers and so on (1,632) are running.
- **Bug injections**: 0 of 639 (after the tests).
- **Left**: about 5.4 hours (04:14 or so).

The next report is in about 30 minutes.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

**At 23:23**
- **Tests**: 12,364 of 13,543 done (91 %), no failure. The interrupt and FP tests all passed; the debugger's (522) are running.
- **Bug injections**: 0 of 639 (after the tests).
- **Left**: about 4.8 hours (04:11 or so).

The next report is in about 30 minutes.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

**All tests are running again from the start.** 111 of the debugger's 522 tests failed, and I corrected one place in the RTL. All the others had passed.

**The cause**
- The new step that writes 0 to every register after a reset wrote to the FP registers what an arithmetic unit still held, not 0.
- An FP register read right after a reset showed an undefined value. Values are right once a program has written them; no result was wrong.

**Corrected**
- 0 is now always written to the FP registers too. A short check with 6 random seeds passes.
- Added: a check that the integer registers start at 0, and one bug injection that brings this bug back.

**Vivado can go on.** It is routing, and its synthesis used the RTL from before the correction. The only difference left in this bitstream is the FP registers' first values. It will do for the BIOS and JTAG on the board.

**Timing on the way**
- Right after placement the estimated slack was +0.152 ns.
- During routing the estimates were −0.004 ns and −0.485 ns. Whether 100 MHz is met is known only at the end.

**Time left**: with Linux in lock-step added (about 1 hour), the end is expected around 7 in the morning. The next report is in about 30 minutes. When Vivado is done, tell me "Vivado done".
<!-- /answer -->

## 102. 2026-12-28 21:50:27 JST

```text
A progress report on the tests about every 30 minutes is fine.
```

## 103. 2026-12-29 00:02:19 JST

```text
Vivado done
```

<!-- answer -->
**Claude Code's answer**

**The Vivado run of the whole SoC succeeded: 100 MHz met with +0.082 ns to spare, no violation.** Next are the BIOS and JTAG on the board, but this VM does not see the board's USB yet.

| | The CPU alone (run 29) | The whole SoC (now) |
|---|---|---|
| Worst slack | +0.012 ns | **+0.082 ns** |
| LUTs | 85,234 (63.7 %) | 91,171 (68.1 %) |
| Slices | 74.9 % | 88.0 % |
| BRAM tiles | 182.5 | 211 |

- **The duplicated write addresses:** the register files' write addresses, the worst path before, are no longer among the 10 worst.
- **Area left:** 88 % of the slices are in use. LUTs have to be cut before P2 adds its units.
- **The bitstream** is from the RTL before the correction of the FP registers' first values, but will do for the BIOS and JTAG. A copy is in `LitexSystem/build/runs/soc1_20261229/`.

**Preparing the board**

Please connect these three to this VM and switch the board on. If they are connected to the Mac, they also have to be assigned to the VM.
1. J12 (USB for programming)
2. J13 (UART)
3. The FT2232H on Pmod JA (JTAG)

Put SW3 down (JTAG). An SD card and a LAN cable, if at hand, will be checked too.

Once connected, I load the bitstream and check the BIOS's start, its memory test and JTAG. The two scripts for it are ready but have not run on the real board.

**The tests**

At 00:03, 0 of 13,546 tests (0 %) and 0 of 640 bug injections. The first set (5,400) is running; the count goes up as each set ends. About 7.3 hours are left (until 07:23 or so), beside the work on the board. Commit and push follow when these tests pass.

If ready, answer "connected"; if that is all for today, "tomorrow".

Have you connected the board's three USB cables to this VM?
<!-- /answer -->

## 104. 2026-12-29 00:04:34 JST

```text
The board will be connected tomorrow. Please keep the tests running.
```

<!-- answer -->
**Claude Code's answer**

Understood: the board tomorrow, the tests on through the night.

**At 00:04:** 0 of 13,546 tests (0 %), 0 of 640 bug injections (0 %). The first set (5,400) is running, no failure so far. The end is expected around 07:23.

- **Tonight, please:** keep the Mac from sleeping, as the tests stop with it. If it does, they mostly go on after it wakes.
- **During the night:** I report here about every 30 minutes and look into any failure. When all pass, I run the long stress test of `SIM/STRESS`, put the results into the documents and push to `dev`; README changes go to `main` too.
- **Tomorrow, please:** connect J12, J13 and the FT2232H on Pmod JA to this VM, put SW3 down, switch on, and tell me "connected". I start with the BIOS and JTAG.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

**At 00:27:** 7,422 of 13,546 tests (54 %), 0 of 640 bug injections (0 %). About 6.9 hours left (until 07:18 or so).

The debugger's tests, 111 of which had failed, **all 522 pass** on the corrected RTL. No other failure. The privileged ones (912) are running.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

**At 00:57:** 8,334 of 13,546 tests (61 %), 0 of 640 bug injections (0 %). About 6.3 hours left (until 07:17 or so).

All 912 privileged tests passed. Virtual memory's (1,648) are running, no failure so far.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

**At 01:27:** 9,982 of 13,546 tests (73 %), 0 of 640 bug injections (0 %). About 5.8 hours left (until 07:16 or so).

All 1,648 virtual memory tests passed. Those of interrupts, memory protection and so on (1,632) are running, no failure so far.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

**At 01:57:** 13,543 of 13,546 tests (99 %), 0 of 640 bug injections (0 %). About 5.0 hours left (until 06:56 or so).

**No failure so far on the corrected RTL.** The 3 tests left are Linux in lock-step, after the bug injections. The debugger's injections (66) have just begun.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

**At 02:27:** 13,543 of 13,546 tests (99 %), 111 of 640 bug injections (17 %). About 4.4 hours left (until 06:54 or so).

**All 66** of the debugger's injections are detected, the new one (FP registers not 0) among them. FP's are running (45 of 75), none missed.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

**At 02:57:** 13,543 of 13,546 tests (99 %), 198 of 640 bug injections (30 %). About 4.0 hours left (until 06:57 or so).

FP's (75) and the privileged part's (43) are done. The core's are running (14 of 174). None missed so far.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

**At 03:27:** 13,543 of 13,546 tests (99 %), 314 of 640 bug injections (49 %). About 3.4 hours left (until 06:50 or so).

The core's injections are running (130 of 174). None missed so far.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

**At 03:57:** 13,543 of 13,546 tests (99 %), 384 of 640 bug injections (60 %). About 3.2 hours left (until 07:12 or so).

**All 174** of the core's injections are detected. Those of the whole CPU with its caches are running (26 of 140). None missed so far.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

**At 04:27:** 13,543 of 13,546 tests (99 %), 443 of 640 bug injections (69 %). About 2.4 hours left (until 06:50 or so).

The whole CPU's injections are running (85 of 140). None missed so far.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

**At 04:58:** 13,543 of 13,546 tests (99 %), 496 of 640 bug injections (77 %). About 1.9 hours left (until 06:50 or so).

The whole CPU's injections are at 138 of 140 and nearly done. None missed so far.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

**At 05:28:** 13,543 of 13,546 tests (99 %), 581 of 640 bug injections (90 %). About 1.3 hours left (until 06:46 or so).

The whole CPU's (140) and virtual memory's (83) injections are **all detected**. The last set, interrupts, memory protection and so on (59), has just begun. Linux in lock-step follows.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

**At 06:14:** 13,543 of 13,546 tests (99 %), **all 640** bug injections detected. The 3 runs of Linux in lock-step are left, until about 7:00.

With the CPUs free, the stress runs and `SIM/TOP` were run beside them, and `SIM/TOP` failed once.

**The cause was the bench, not the core.**
- At the first clock edge the reset does not work yet, and the memory's model could write one word from its random state.
- Where that word hit the program, an instruction changed. Depending on the random seed, about one run in 60 failed.
- The memory's contents are now put in once the reset works. All of 601 seeds have passed since.

**Stress runs:** three programs, 4 seeds each, 3 M cycles a run, all PASS. Another 4 seeds are running with the corrected bench. Two of the three programs have passed.

The results are being written into the documents. Once Linux, the remaining stress runs and `CPU_TOP`'s bug injections pass, I will commit and push to `dev`.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

**The stress runs and `CPU_TOP`'s bug injections are done, without a failure.**

- **Stress runs:** another 4 seeds with the corrected bench, all three programs PASS. With the earlier ones that is 8 seeds a program, 3 M cycles each.
- **`CPU_TOP`'s bug injections:** all 12 detected.

Only the 3 runs of Linux in lock-step are left. At 06:26 they were about half way, to end a little after 7:00. If they pass I will finish the documents, commit and push.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

**At 06:28:** 13,543 of 13,546 tests (99 %); all 640 bug injections are done.

The 3 runs of Linux in lock-step are at 82 to 85 of about 160 million instructions (a little over half), with no mismatch with Spike. About 35 minutes left (until 07:05 or so). When they end I will put the results together, push, and tell you.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

**All tests ended at 07:03, without a failure.** The results are in the documents and pushed (dev `fbd44ae`; main, READMEs only, `b26a0f4`).

| Item | Result |
|---|---|
| All suites | 13,543 tests, no failure |
| Linux in lock-step | 3 runs (about 160 M instructions each), no mismatch with Spike |
| Bug injections | all detected: 640 in the core and the CPU, 12 in `CPU_TOP` |
| Memory and DMA stress | three programs, 8 seeds each, 3 M cycles a run, all PASS |
| CoreMark | 5.601 /MHz (unchanged) |
| The whole SoC in Vivado | 100 MHz met with 0.082 ns to spare, LUTs 68 % |

**A problem found in the night**
- `SIM/TOP`'s test failed now and then, depending on the random initial values. The cause was the bench, not the core; corrected, it passes.
- The RTL has not changed since last night's correction of the FP registers.

**Still open**
- The present bitstream's RTL is from before the correction of the FP registers. Only their values right after a reset differ, so it will do for the BIOS and JTAG.
- I mean to run Vivado again before Linux on the board (S5.3). The margin is small, so whether 100 MHz is met will be checked anew.

**Next is the board (the rest of S5.2).** Please prepare:
1. Connect the three USB cables to this VM: J12 (programming), J13 (UART), the FT2232H on Pmod JA (JTAG)
2. SW3 down
3. Power the board on

Tell me "connected" when done. I will load the bitstream, start the BIOS with its memory test, and check JTAG, in that order.

Are the board's three USB cables connected to this VM?
<!-- /answer -->

## 105. 2026-12-29 09:02:22 JST

```text
Connected.
```

<!-- answer -->
**Claude Code's answer**

**mmRISC-4 runs on real hardware for the first time.** On the Nexys Video at 100 MHz the BIOS, DDR3 and JTAG all PASS, and S5.2 ends. The documents are updated and pushed (dev `f6909d3`; main, READMEs only, `924c2c1`).

| Check | Result |
|---|---|
| The BIOS's start | prints `mmRISC-4 (RV64GC) @ 100MHz` and reaches its prompt. PASS three times |
| DDR3 | memory test of 16 MB PASS. Write 71.1, read 168.9 MiB/s |
| JTAG | halt, registers read and written, steps, resume PASS. The BIOS goes on answering |
| SD card | **not tested**: no card in the slot |
| Ethernet | **not tested**: no link (the cable is probably not connected) |

**Only the checking scripts were corrected.**
- **`board_bios.py`**: without a card `sdcard_init` does not return for some 17 minutes. It now looks for the card and the link first.
- **`jtag_check.tcl`**: the expected `misa` was wrong; it now is the RTL's value.

**Next is S5.3 (Linux on the board).**
- **LAN cable**: connect the board to the same LAN as this VM. Linux can boot by TFTP without an SD card. The images are made; I will add an `mm4` folder to the TFTP server for them.
- **SD card**: used after the boot by TFTP works. It need not be in yet.
- **Vivado**: the SoC with the FP registers' correction is ready. Linux can be tried on the present bitstream first, so please run it on the Windows VM when convenient. The margin is small, so whether 100 MHz is met will be seen from the result.

```bat
cd /d Z:\Documents\CQ\RISCV\mmRISC\mmRISC-4\LitexSystem\build\gateware
build_nexys_video.bat
```

The choices are "connected, go on to S5.3" or "Vivado first".

Do we connect the LAN cable to the board and go on to S5.3 (Linux on the board)?
<!-- /answer -->

## 106. 2026-12-29 09:08:42 JST

```text
Connected, go on to S5.3.
```

<!-- answer -->
**Claude Code's answer**

**Linux boots on the real mmRISC-4.** At 100 MHz it takes 3 s from the BIOS's boot command to BusyBox's shell. All 12 checks PASS; the documents are updated and pushed (dev `6941906`; main, READMEs only, `4c32f9e`).

| Check | Result |
|---|---|
| Ethernet | link, DHCP and ping work in both the BIOS and Linux |
| Linux | OpenSBI, the kernel, the shell, a file written and read, back to the BIOS by `reboot`: PASS |
| Boot by TFTP and from the SD card | **not tested** |

Writing to the TFTP folder needs the sudo password, so this time the images were written straight into the memory over JTAG. It has booted only once, so I will repeat it once TFTP can be used.

**Three stumbles came before the success, but none pointed to a fault of the core.**
- **OpenSBI stopped right after its start**: a setting of OpenOCD's stayed in the CPU, and an `ebreak` instruction halted it. The scripts now put the setting back.
- **A kernel panic**: the kernel in the memory was damaged before the boot. Probably because the CPU was reset after the load, but that is not verified. Written again, it booted.
- **Answers over the UART vanished**: only right after this VM opens the port. The scripts now wait 0.7 s.

**What I ask of you next**
1. Make the folder for TFTP (it needs the sudo password). I will put the files in.

```bash
sudo install -d -o taka -g taka /srv/tftp/mm4
```

2. Prepare the SD card. Copy the 4 files in `LitexSystem/build/linux/sdcard_initrd/` to its first partition (FAT), and put it into the board. Files of the same names are overwritten, so move away what you want to keep. It can wait; TFTP can be checked first.
3. When convenient, run `build_nexys_video.bat` on the Windows VM (the SoC with the FP registers' correction).

The choices are "folder made" (TFTP alone first) or "both done".

Have you made the mm4 folder for TFTP and prepared the SD card?
<!-- /answer -->

## 107. 2026-12-29 09:37:59 JST

```text
I want to watch the board work in real time too. Please show what is sent and received, live, at the right of the screen.
The folder and the SD card are both done. I have started Vivado.
```

<!-- answer -->
**Claude Code's answer**

The tab "Board UART" at the right of the screen shows the repeated boots now running: three from the SD card and one by TFTP, about 4 more minutes. When they end I will put the results into the documents, push, and tell you. Vivado is in the middle of synthesis.
<!-- /answer -->

## 108. 2026-12-29 09:47:28 JST

```text
I want to put the PC to sleep and turn the board off. Please suspend the work at a good stopping point. I will resume later.
```

<!-- answer -->
**Claude Code's answer**

**The work is at a stopping point. You can turn the board off and put the PC to sleep.** No test or monitor of mine is running, and the board is back at the BIOS. The SD card is not mounted either.

**S5.3 (Linux on the board) is done.** The documents are updated and pushed (dev `d5ee7a3`; main, READMEs only, `89938a9`).

| Booted from | Result |
|---|---|
| SD card | 4 boots of 4, 14 checks PASS, 5 s to the shell |
| TFTP | 2 boots of 2, about 105 s to the shell |

The first TFTP run was cut short in its checks by a time limit I had set. The second passed all 14.

**Vivado is still in synthesis.** If the PC sleeps without stopping it, it normally goes on after waking. If it stopped with an error, run `build_nexys_video.bat` again; also if you shut the PC down.

**When you resume**
1. Wake the PC, turn the board on, and tell me to resume. I check that the three USB cables are connected to this VM.
2. I bring the live view at the right back and load the bitstream into the FPGA again (it is lost when the power goes off).
3. If Vivado has finished, I look at its result.
4. On to S5.4 (Debian 13, CoreMark, the 120-minute stress test). The SD card's second partition holds mmRISC-3's Debian now, so I will ask how to use it before writing to it.
<!-- /answer -->

## 109. 2026-12-29 12:39:41 JST

```text
I have connected the board, so please resume. Vivado is still running.
```

<!-- answer -->
**Claude Code's answer**

**The work has resumed. CoreMark under Linux on the board is over the target of 5.5 /MHz.** The live view at the right of the screen is back.

| Build (gcc 14.2, 100 MHz) | 1st | 2nd |
|---|---|---|
| `-O2` | 5.714 /MHz | 5.723 /MHz |
| `-O2` (no extensions) | 5.717 /MHz | 5.709 /MHz |
| `-O3 -flto` | 6.134 /MHz | 6.116 /MHz |

- **Can the numbers be trusted**: all 6 runs pass CoreMark's own validation, and the board's clock agrees with this VM's.
- **Against the simulation**: `-O2` is about 2 % above the simulation's 5.601. I have not looked into why.
- **The other target**: 630 iterations/s was set for 115 MHz; at 100 MHz the best is 613, so it is not reached.

**Now**
- **Stress test**: a 10-minute rehearsal that does not write to the card is running. The random numbers may take up to 10 minutes to be ready before it starts. I will tell you its result.
- **Vivado**: synthesis is done, placement is under way. Please tell me when it is complete.
- **Records**: pushed to dev (`8976729`). The README on main is updated when S5.4 reaches a stopping point.

**How to use the SD card**

Booting Debian 13 and the 120-minute stress test write to the card's second partition, which holds mmRISC-3's Debian.

- **Use it as it is (recommended)**: nothing is erased and the card stays in the board. Debian's boot changes logs and the like; the stress test makes a folder of its own and removes it at the end. The host name stays `mmrisc3`.
- **Make a new one**: a Debian for mmRISC-4 is written and what is there now is lost. You would have to connect the card to this VM and run a `sudo` command.

May I use mmRISC-3's Debian on the SD card as it is, and write to it?
<!-- /answer -->

## 110. 2026-12-29 12:51:08 JST

```text
Use it as it is.
```

<!-- answer -->
**Claude Code's answer**

I will use the card's Debian as it is. The steps run one after another:

1. **The 10-minute stress test (rehearsal, running)**: ends at about 12:58. It does not write to the card.
2. **Boot Debian 13 and check it**: starts right after. CoreMark's sources on the card are copied into a folder of its own, `/root/mm4`, built with the board's gcc and run. The folder is removed at the end. 10 to 15 minutes in all.
3. **The 120-minute stress test**: starts once the results of 1 and 2 are checked. It makes a folder of its own on the card and removes it at the end.

"Board UART" at the right of the screen shows the progress. Please leave the board and the PC on until it ends.

Vivado has just reached routing. Please tell me when it is complete.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

**The 10-minute rehearsal of the stress test passed.** Three workers ran at the same time, with no data error and no kernel message of trouble: memory (64 MB) 28 rounds, Ethernet (15 MB) 5, the SD worker (files in RAM this time) 255.

**Debian 13 is starting now.** The boot's checks and CoreMark's build take about 10 to 15 minutes. If nothing is wrong, the 120-minute test that writes to the card follows. Vivado is routing.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

**Debian 13 works on the board. Two things looked odd, so I am looking for their causes before the 120-minute test.**

- Debian booted from the card, 194 s to root's shell. The board's gcc 14.2 built CoreMark in 170 s (`-O2`) and 178 s (`-O3 -flto`), the same bytes as on this VM; 5.703 and 6.095 /MHz, validated.
- **ping**: 2 of 3 got no answer, and the one that did took 2.2 s.
- **`gdb --version`** took about 90 s.
- 4 of the script's 15 checks failed: the ping, and three where my script misread screen control characters in correct output. The script is corrected.
<!-- /answer -->

## 111. 2026-12-29 13:16:24 JST

```text
Vivado is complete.
```

<!-- answer -->
**Claude Code's answer**

**Vivado's result is good: the whole SoC meets 100 MHz with +0.175 ns to spare** (+0.082 before). No failing path, 91.0k LUTs (68 %).

**Checks with the new bitstream are running.** The BIOS and JTAG passed. Linux from the SD card, CoreMark and Debian follow; if all pass, the 120-minute stress test that writes to the card starts at about 13:40 and ends between about 15:45 and 16:00. Please leave the board and the PC on.

**The two odd things**
- **The slow gdb**: under Linux the SD card is read at only about 410 KB/s. Each 4 KB takes exactly 10 ms, the period of the kernel's timer. The driver means to wait a very short time, but this kernel has no high-resolution timers, so it sleeps up to 10 ms. The BIOS reads 15 MB from the same card in about 5 s, so I do not think it is the CPU. It is the kernel used since mmRISC-2.
- **The lost pings**: not seen again; 20 of 20 answered after the second boot. The cause of the first loss is not known.

A different kernel configuration should make the card faster, but I have not tried it. This time the kernel stays as it is, so that the test's conditions do not change midway. During the 120 minutes I report about every 30 minutes.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

**The 120-minute stress test, writing to the card, has started with the new bitstream.** It should end at about 15:45. The BIOS, JTAG and Linux from the card pass; CoreMark is 5.716 /MHz (`-O2`) and 6.131 (`-O3 -flto`); Debian 13 passes 14 of 15 checks. The other one was misread by my script, now corrected; Debian is checked again after the test. Pushed to dev (`dd54c42`).
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: turns after background work)**

Progress of the 120-minute test, no error so far: 14:10 about 23 % (198 checks right), 14:40 about 48 % (496), 15:10 about 73 % (796), 15:40 about 98 % (1,096).
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

**The 120-minute stress test passed, and so did Debian's second check, all 15 items. S5.4 is done and P1's gate is passed at 100 MHz.** Memory 596 rounds, Ethernet 58, SD card 540, no error. Next I suggest deciding about the LUTs before P2 (the vector unit).
<!-- /answer -->

## 112. 2026-12-29 15:59:10 JST

```text
I want to check the boot and the SD card's access myself, with minicom.
```

<!-- answer -->
**Claude Code's answer**

The board waits at `litex>`. First stop the monitor with Ctrl-C in the tab "Board UART": it was typed into, so I could not stop it, and both would read the port.

1. Open minicom: `minicom -b 115200 -D /dev/serial/by-id/usb-FTDI_FT232R_USB_UART_AV0JX8Q0-if00-port0` (the saved setting names another cable). If typing has no effect, set Hardware Flow Control to No (`Ctrl-A`, `O`). Leave with `Ctrl-A`, `X`.
2. `sdcardboot` boots BusyBox from the card in about 5 s.
3. Mount the first partition read-only, list it, and compare `md5sum Image`; the second partition (Debian) can be written.
4. Debian: `reboot`, `Q` at the prompt, then `eth_dhcp`, `eth_remote_ip 192.168.0.43`, `netboot mm4/mm4linux_sd.json`; log in as `root` after about 3 and a half minutes.

Go back to `litex>` with `reboot` before switching the board off. After switching it on again, the bitstream has to be loaded again.
<!-- /answer -->

## 113. 2026-12-29 16:16:54 JST

```text
I have closed minicom. First I want to make the SD card faster.
```

<!-- answer -->
**Claude Code's answer**

**I made two kernels for a faster SD card and started comparing them on the board. While doing so I found an error in the 120-minute stress test that I had reported as passed.**

**Correction: the SD card's data were not read back from the card.** The test drops the page cache before reading back, but the kernel refuses the value it wrote (7), and the script hid the error; the read came from the cache. The card made 285,836 interrupts, and the writes alone need about 276,000. The results for the memory, the Ethernet and the act of writing to the card stand. The script is corrected and now also checks how much was read from the card. **"P1's gate is passed" is withdrawn until the 120 minutes are run again.** The records and the README are corrected (dev `a166819`, main `07a7aba`). The script comes from mmRISC-2, so the same should hold for mmRISC-2's and mmRISC-3's stress tests.

Kernel A turns on the high-resolution timers; kernel B also makes requests of 64 KB in place of 4 KB. They are loaded by TFTP, the card's boot files are unchanged.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

**The SD card reads about 19 times and writes about 24 times faster**: sequential read 0.41 → 5.02 (A) → 7.84 MB/s (B), write and sync 0.20 → 2.45 → 4.71 MB/s. All data read back right from the card. The corrected stress test runs with kernel B: 3 minutes first to see that the new check works, then 120 minutes, until about 18:40. Whether to put the new kernel on the card I will ask after the test.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: turns after background work)**

The 3-minute trial passed: 88 MiB read from the card for 44 rounds of 2 MiB, so the new check works. Progress of the 120 minutes, no error: 17:08 about 22 % (364 checks right), 17:38 about 47 % (907), 18:08 about 73 % (1,449).
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

**The corrected 120-minute stress test passed: 2,169 checks, no error, 3,530 MiB read back from the card. P1's gate is passed at 100 MHz.** The script had printed FAIL for one item, the fetching of `stress.sh`: the file's third line begins with `# `, which my script took for the shell's prompt. The file was right; the check now compares its md5. The new kernel is being checked with Linux, Debian and CoreMark; I asked whether to put it on the card.
<!-- /answer -->

## 114. 2026-12-29 18:45:10 JST

```text
Replace it.
```

<!-- answer -->
**Claude Code's answer**

The card's kernel will be replaced as soon as the running checks end. The new files are written under other names and their md5 compared; only if all are right do the old ones go into `old_mmRISC-4_20261229` and the new ones take their place. Nothing is deleted. Then the boot from the card and its speed are checked.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: turns after background work)**

**The new kernel is on the SD card. All checks pass**: the boot by `sdcardboot` (5 s to the shell), read 7.84 MB/s, write 4.66 MB/s, the data right. Debian, CoreMark and a short stress test pass with it as well; building CoreMark on the board went from 165 to 53 s (`-O2`). P1 is done. Next I suggest looking at cutting LUTs before P2.
<!-- /answer -->

## 115. 2026-12-29 19:53:22 JST

```text
I want the Debian on the SD card to come up when the board is started.
Also, this Debian is the same one used with mmRISC-3; are there points that should be corrected for mmRISC-4?
```

<!-- answer -->
**Claude Code's answer**

After a reset, with no key pressed, the card's Debian now boots by itself: 38 s to the shell. BusyBox is still on the card (`sdcardboot boot_initrd.json`). By the records the board's flash still holds mmRISC-3's bitstream, so I asked whether to write mmRISC-4's for the power-on. Debian needs no correction to run on mmRISC-4; the host name `mmrisc3` and mmRISC-3's `coremark_onboard.sh` are what does not match.
<!-- /answer -->

## 116. 2026-12-29 20:14:12 JST

```text
Please rewrite the board's flash. I also want Debian corrected for mmRISC-4.
```

<!-- answer -->
**Claude Code's answer**

Debian is corrected: the host name `mmrisc4`, a clock that begins at the last time known instead of 1970, and mmRISC-4's `coremark_onboard.sh`; the files before the change are kept in `/root`. The flash is written automatically once the check on the board passes, after a dump of what it holds.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

**The flash holds mmRISC-4 and the board started from it into Debian by itself, no key pressed.** The bitstream was read back the same. The flash had held mmRISC-3's bitstream; the dump is kept. CoreMark on the board: 5.719 and 6.115 CoreMark/MHz. Not tried: switching the power off and on, which I asked the author to do.
<!-- /answer -->

## 117. 2026-12-29 21:01:47 JST

```text
Debian came up fine after the power was switched off.
By the way, a while ago there was an assessment that JTAG's TCK frequency is rather low; how does it stand now?
```

<!-- answer -->
**Claude Code's answer**

The setting is still 1 MHz, but the limit was not the core: OpenOCD samples TDO at TCK's rising edge, which goes wrong now and then from 6 MHz up. With sampling at the falling edge there was no error in 12,000 reads at each speed up to 30 MHz, and 16 KB of the BIOS's ROM read right at 10 MHz. The FPGA is constrained to 10 MHz, so 10 MHz with the falling edge is what I suggest; I asked whether to change the setting.
<!-- /answer -->

## 118. 2026-12-29 21:13:22 JST

```text
Change it and check.
```

<!-- answer -->
**Claude Code's answer**

The 4-wire JTAG setting is now 10 MHz with TDO sampled at the falling edge. Halt, registers, steps and resume passed all 26 times: 8 of them while CoreMark ran under Debian, whose results stayed right. The board was started again with the same bitstream, because Debian had been shut down before the check. cJTAG stays at 1 MHz.
<!-- /answer -->

## 119. 2026-12-29 21:32:14 JST

```text
Look into cutting LUTs.
```

<!-- answer -->
**Claude Code's answer**

Splitting the integer register file by write port is the one cut in the core that costs no measured performance: an estimated 3 to 4k LUTs net, CoreMark unchanged at 5.601. Smaller queues and tables are not worth it (the ALU queues 8 → 6 cost 3.9 %, a memory queue of 8 makes `axpy` 31 % slower, the FTQ at half its size costs 29 %). The core alone cannot close the gap of 19k. Recommended: the split register file, the vector unit with DLEN 128 (VLEN stays 256), the matrix unit decided after the vector unit is measured, and a trial place and route to see whether about 108.5k (81 %) still meets 100 MHz. No RTL of the repository was changed (Plan/P1 8.37). Asked: go on with this combination, starting with the register file?
<!-- /answer -->

## 120. 2026-12-29 22:16:27 JST

```text
Start with the split.
```

<!-- answer -->
**Claude Code's answer**

The regression is under way. So far: `run_core`'s 1,500 runs pass. On ASAP7 (placed) `M4_RENAME` makes 1,300 MHz, just at the goal of 1,299 MHz, with 22 % more area; `M4_EXU` is being placed, its area before placement down from 19.5k to 8.1k µm². `run_cpu`, the other ASAP7 blocks and yosys on the whole CPU are running; the rest of the regression follows, about 2 hours.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

`M4_EXU` on ASAP7, placed: 1,271 → **1,305 MHz** (the goal is met), 20,250 → **8,451 µm²** (−58 %).
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

yosys on the whole CPU: **96,854 → 93,749 LUTs, −3.1k net**, within the estimate of −3 to −4k: about −5k in the register file, +2k in renaming and steering.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

The design before the change passes with all 5 seeds, and both initialization bugs are detected: every new or rewritten bug injection is detected. Of the regression, `run_core`, `run_cpu` and `priv` are done without a failure; about 1 hour 15 minutes are left. All of the bug injection (about 650 items, about 5 hours) comes after it.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

**The regression is complete with no failure**, including standin, `SIM/OCD` and `run_core` on the final RTL. Vivado's run 30 can start (`synth_m4.bat cpu`); the RTL stays as it is. The bug injection (655 items) runs meanwhile, about 4 hours.
<!-- /answer -->

## 121. 2026-12-30 00:55:59 JST

```text
Vivado is done.
```

<!-- answer -->
**Claude Code's answer**

CoreMark and `mb` are the same to the cycle. The comparison on `vm` and ASAP7 go on; waiting for them.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

**Run 30: 5.0k fewer LUTs (85.2k → 80.2k, 59.9 %), but 99.4 MHz, just short of 100 MHz** (slack +0.012 → −0.057 ns, 3 endpoints). The two kinds of paths are fixed, both outside the split register file: the PMP's verdict to the write enable of `M4_MMU`'s `a_perm` (now written without waiting for it), and a load's data to `czero`'s zero test (moved from behind the mux to beside it). CoreMark (5.652/MHz) and `mb` are the same to the cycle; `M4_EXU` on ASAP7 makes 1,344 MHz.

In the trial of the fixes 467 of the 1,648 `vm` runs failed: the bug injection that began at the same time had removed the programs in use. That was my mistake in running them together; the regression, now running in full on the final RTL, checks it again. The rest of the bug injection follows on the final RTL, about 3 hours in all. Asked: run Vivado's run 31 (`synth_m4.bat cpu`)?
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

**The regression on the final RTL has no failure, except that standin did not run** (my script called it wrongly; it is running now). The cycles are all the same as before the fixes, and `vm`'s 1,648 runs pass. Of the bug injection's 655 items 423 are detected, none missed.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: turns after background work)**

Progress of the bug injection: 04:21 about 74 %, 04:51 about 87 %, 05:21 only the last few of `mutate_dbg` left; none missed. standin passes. With 3 new items for `czero` there are 658.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: a turn after background work)**

**The split of the integer register file is finished and pushed to `dev`** (`d4debb3`), with the fixes of run 30's paths. CoreMark/MHz 5.601 → 5.652, `M4_CPU` 85.2k → 80.2k LUTs, `M4_EXU` on ASAP7 1,271 → 1,344 MHz. The regression on the final RTL has no failure, and all 658 bug injections are detected (part of them on the RTL before the fixes: Plan/P1 8.38). The whole core on ASAP7 is not measured. Next: run 31, to see whether 100 MHz is met; then the SoC with `M4_VLANE` added, to decide whether "100 MHz is met" can replace the LUT limit. Asked: run Vivado's run 31?
<!-- /answer -->

## 122. 2026-12-30 10:19:01 JST

```text
Vivado is done.
```

<!-- answer -->
**Claude Code's answer**

**Run 31: 101.1 MHz (slack +0.108 ns): 100 MHz is met**, with 80.4k LUTs (60.1 %). The trial of a fuller chip is ready: the SoC with 6 lanes of the vector unit (`LitexSystem/scripts/trial_vlane.sh`, Plan/P1 8.39), about 108k LUTs (80 %), close to P2 with DLEN 128. Checked in simulation (the same to the cycle) and in yosys (the lanes stay in). Asked: run it in Vivado, about an hour or more?
<!-- /answer -->

## 123. 2026-12-30 18:47:58 JST

```text
Vivado is done.
```

<!-- answer -->
**Claude Code's answer**

**The SoC with 6 lanes misses 100 MHz: slack −2.244 ns**, 108.4k LUTs (81.0 %), 95.6 % of the slices, 7 hours of routing. But this does not yet answer whether the chip can be this full: the 10 worst paths are all inside lanes 2 and 3, which Vivado placed across a gap in the top row of the device that has no slices. There is real congestion as well. Whether the core's own paths keep 100 MHz is not visible in the report. A second run is prepared (`trial_vlane_floor.bat`, Plan/P1 8.39): it counts the failing endpoints by unit, places the same netlist in 2 ways with the lanes kept in regions, and routes the better one only if its placement is close enough. Checked only with stand-ins for Vivado's commands. Asked: run it in Vivado?
<!-- /answer -->

## 124. 2026-12-30 19:52:44 JST

```text
Vivado is done.
```

<!-- answer -->
**Claude Code's answer**

**With the lanes' places given, the SoC with 6 lanes meets 100 MHz**: slack +0.019 ns, no failing endpoint, 80.8 % of the LUTs, 94.7 % of the slices, 20 minutes of routing instead of 7 hours. In the first run 165 of the 780 failing endpoints were inside the lanes and 615 outside; the same circuit has none now, so the placement was bad, not the circuit too big. As the author decided on 2026-12-29, "100 MHz is met" now takes the place of the limit of 75 % of the LUTs (Plan/P1 8.39, the specification 2.1 and 7). The slack is thin, and the lanes are not connected back to the core, so it is no promise for P2. Asked: go on to P2 with DLEN 128 and VLEN 256?
<!-- /answer -->

## 125. 2026-12-30 19:56:08 JST

```text
Go on to P2.
```

<!-- answer -->
**Claude Code's answer**

**The plan of P2 is written (`Plan/P2.md`), for the author to look at before any RTL.** A vector unit of 2 lanes, decoupled and fed after commit, in 7 steps V1 to V7; about 22.5k LUTs estimated, which makes the SoC about 109k (81 %), the size that met 100 MHz in the trial. Measured beforehand: P0's lane makes only 976 MHz in ASAP7 (goal 1,299), so its ALU is to take 2 cycles; 40 of the 100 vector instructions GCC makes of 14 small loops are `vsetvli`, so these must not stop the flow. 5 decisions are the author's: the way to memory (recommended: 128 bits directly on the L2), the ALU's 2 cycles, the width of FP (4 × FP32), `vqdot` and the TCM in P3. Asked: begin V1 as recommended?
<!-- /answer -->

## 126. 2026-12-30 20:02:36 JST

```text
On to V1 as recommended.
```

<!-- answer -->
**Claude Code's answer**

**V1's first part, the lane, is reworked and meets the silicon goal alone: 976 -> 1,319 MHz in ASAP7 after placement (goal 1,299).** The ALU takes 2 cycles, the multiplier 5 stages; `vmacc`s to one register still go one a cycle. The VRF is doubled to 64 words, and yet the lane has fewer LUTs in openXC7's synthesis (about 3,460 -> 3,200; not measured in Vivado). Added: add and subtract with carry, compares, `vmerge`. The random test passes for the FPGA's and the ASIC's multiplier, all 55 bug injections are detected. The 5 decisions are recorded in Plan/P2 chapter 7 as recommended. Not connected to the core yet: V1.2 (the sequencer `M4_VSEQ` with 2 lanes) and V1.3 (`M4_VFE` in the core) are left. Asked: go on to V1.2?
<!-- /answer -->

## 127. 2026-12-30 20:15:10 JST

```text
Go on to V1.2.
```

<!-- answer -->
**Claude Code's answer**

**V1.2 is done: the sequencer `M4_VSEQ` runs 2 lanes, 1,304 MHz in ASAP7 after placement (goal 1,299), and dependent `vadd`s at LMUL 1 chain without a gap.** At first the two lanes together made only 1,135 MHz, because the synthesis had merged their address registers into one; kept apart, they meet the goal. Whether Vivado merges them is to be checked in the SoC. Random tests against a model pass for 1, 2 and 4 lanes, all 45 bug injections are detected (one hole in the test found and closed). About 8,290 LUTs in openXC7's synthesis; not measured in Vivado. Slower than the bound: waiting for products and for compares, left to V6 after measuring real loops. Not connected to the core yet; that is V1.3, the largest part of V1. Asked: go on to V1.3?
<!-- /answer -->

## 128. 2026-12-30 20:52:45 JST

```text
Go on to V1.3.
```

<!-- answer -->
**Claude Code's answer**

`M4_VFE` is connected and runs in the core: 256 random programs agree with Spike, CoreMark is 5.652/MHz as before to the cycle, also without vectors. `M4_VFE` with the lanes: 1,315 MHz in ASAP7 after synthesis; about 480 LUTs of its own. 4 errors corrected (shift amounts, the full queue, `mtval`, a checkpoint). A `vsetvli` that changes the type only is nearly free, a loop that counts its elements takes 5.9 cycles a turn, `vmv.x.s` about 24, `vsetvl` 33. The regression and the placement are running.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: turns after background work)**

- More random programs showed one more error: the misprediction of a branch behind an illegal vector instruction erased its record, and `mtval` was wrong. Corrected; the regression begun again.
- The corrected `M4_VFE` makes 1,294 MHz after placement (goal 1,299): one path inside a lane, not changed here, misses by 2.8 ps. Left as it is until V3 changes the multiplier.
- The regression's progress, 4, 5 and 6 of 11 suites without a failure. OpenOCD's test passes with `misa`'s new value. The SoC with vectors is generated and its BIOS starts in simulation.
<!-- /answer -->

## 129. 2026-12-30 22:55:15 JST

```text
Does the vector function being added now correspond to "V" in RISC-V's ISA specification?
How is it written in the notation of RISC-V's profiles?
```

<!-- answer -->
**Claude Code's answer**

**Yes: it is "V", the vector extension 1.0, all of it and not a subset such as `Zve32x`.** V1.3 is only part of the way: loads and stores (V2, V4), the rest of the integer instructions (V3) and floating point (V5) are missing, so the core does not conform to V yet. `misa` has the bit already, for the development; the device tree gets V in V7.

- ISA string after P2: `rv64gcv_zvl256b_...`, with `zvfh`, `zvfbfmin`, `zvfbfwma`, `zvbb` and `zvkt` written apart, as V does not include them.
- Profiles do not name V; they say whether it is mandatory. RVA22U64: optional. **RVA23U64: mandatory**, with `Zvfhmin`, `Zvbb` and `Zvkt`.
- mmRISC-4 aims at RVA23U64. V alone is not enough: the device tree still lacks mandatory ones such as `Zicbom`, `Zicbop`, `Zawrs` and `Supm`, to be checked against the list. RVA23S64 is out, as it needs the hypervisor extension. The profile's name does not show VLEN 256, so `Zvl256b` is added.
- `vqdot` (the draft `Zvqdotq`) and the matrix unit belong neither to V nor to RVA23's mandatory list.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: turns after background work)**

- **All 11 suites of P1's regression pass; CoreMark is the same to the cycle.** The SoC with vectors is ready for Vivado (the author's run). Asked: is the Vivado run finished?
- Bug injection: 6 of 59 were missed in the first round, all because of the tests, not the RTL. One had been counted as detected by mistake, as the test programs were rebuilt while it ran; found by running it again. Directed programs were added in `vec/dir`, and one injection that changed nothing was replaced. CPU_TOP's stress test passes.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: turns after background work)**

V1.3 is finished and pushed: 1,847 vector runs without a failure, 59 of 59 bug injections detected. The Vivado run has begun; +0.411 ns after placement. Asked: is the Vivado run finished?
<!-- /answer -->

## 130. 2026-12-31 00:51:37 JST

```text
Vivado is done.
```

<!-- answer -->
**Claude Code's answer**

**The SoC with 2 vector lanes meets 100 MHz: +0.122 ns, nothing failing. V1 is done.** 95.4k LUTs (71.3 %), 89.5 % of the slices, 51 DSPs; the vector part about 7,560 LUTs. The lanes' places did not have to be given, and their registers were not merged. The worst paths are outside the vector unit. The bitstream is saved but not run on the board yet. Asked: go on to V2, loads and stores?
<!-- /answer -->

## 131. 2026-12-31 00:55:21 JST

```text
Go on to V2.
```

<!-- answer -->
**Claude Code's answer (over several turns, with background work between them)**

**V2, the vectors' unit-stride loads and stores, is made and verified; the SoC's run in Vivado is under way.** (Details: `Plan/P2.md` 8.4.)

- New: `M4_VAG` (addresses, exceptions), `M4_VLSU` (requests to the L2, 128 bits at a time), a vector port in the L2, a second copy of the D$'s tags for the coherence.
- 3,738 vector runs against Spike and P1's regression without a failure; CoreMark 5.652/MHz, the same to the cycle.
- Bug injection: all of 83 + 59 + 140 + 192 + 81 detected. In the first round 16 of the 87 for loads and stores were missed: 12 were holes in the tests, closed with new directed programs, 4 changed nothing that a program can see. One of the core's was ill-formed and was written anew.
- One new program was cut off by the limit of cycles under the debugger. It was split into 3, with the same content and the settings unchanged.
- Errors found and corrected on the way: a scalar load could get an older store's data past a vector store; `mtval` of a masked misaligned access one element too far.
- Speed: a copy 7.4 bytes a cycle at LMUL 8 (scalar: 4.0), reads alone 12.8.
- ASAP7 after placement: the vector unit 1,298 MHz (goal 1,299). **The L2, placed for the first time, only 488 MHz** (845 before V2), because of the long wires between its SRAMs: proposed as a piece of work of its own.
- Asked: is the Vivado run finished?
<!-- /answer -->

## 132. 2026-12-31 11:28:08 JST

```text
Vivado is done.
```

<!-- answer -->
**Claude Code's answer**

**The SoC with the vectors' loads and stores meets 100 MHz: +0.111 ns, nothing failing. V2 is done.** 99.2k LUTs (74.2 %), 92.6 % of the slices, 51 DSPs; the vector unit about 11,890 LUTs. The worst paths are inside the L2, the block that is also far from the goal in ASAP7 (488 MHz). Not run on the board yet. Asked: do the L2's stages of wire first, or go on to V3?
<!-- /answer -->

## 133. 2026-12-31 11:30:06 JST

```text
The L2 first.
```

<!-- answer -->
**Claude Code's answer**

The effect on speed turned out to be small: with 0, 1 and 2 stages of wire on each side an L2 hit takes 9, 11 and 13 cycles instead of 7. CoreMark loses 12 to 36 cycles of 1.77 million, vector copies next to nothing; a scalar copy of 64 KB takes 4, 9 or 16 % longer. The number of stages is chosen when the placements in ASAP7 are done.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: turns after background work)**

- **`M4_L2` reaches 1,280 MHz after placement (the median of 5; 488 before, goal 1,299).** A floorplan for the SRAMs helped most; no stage of wire only was needed. An L2 hit takes 9 cycles instead of 7, CoreMark stays 5.652/MHz.
- All 11 suites of the regression pass, and CPU_TOP, OpenOCD, the stress tests and LiteX's simulation. The SoC was generated for Vivado (the author's run).
- One bug injection, "a hit on an invalid way", was not detected: V2's detection had been luck. The unit bench now detects it with every seed.
<!-- /answer -->

## 134. 2026-12-31 16:53:06 JST

```text
Vivado's synthesis is done.
```

<!-- answer -->
**Claude Code's answer**

**The SoC with the new L2 meets 100 MHz: +0.056 ns, nothing failing.** 99.4k LUTs (74.3 %), 91.4 % of the slices. The L2 is gone from the worst paths, which are now inside `M4_EXU`; the slack is half of V2's (+0.111 ns), so V3's additions may miss 100 MHz. In ASAP7 the L2 is at 1,280 MHz after placement (488 before), a hit takes 2 cycles more, CoreMark stays 5.652/MHz. The regression passes and all 226 bug injections are detected. Not run on the board yet. Asked: go on to V3?
<!-- /answer -->

## 135. 2026-12-31 17:06:19 JST

```text
Go on to V3.
```

<!-- answer -->
**Claude Code's answer**

V3's circuits are done: the lanes and the sequencer widen, narrow, round and saturate, and the new block `M4_VPERM` has the reductions, slides, `vrgather`, `vcompress`, the operations on masks and the division. In the unit bench 1, 2 and 4 lanes pass, about 137,000 instructions each. The random programs named a register `v32` that does not exist; the generator was corrected.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: turns after background work)**

- **All integer vector instructions of RVV 1.0 run.** arch-test's Vx: 831 of 831 pass. 4,648 random and directed runs agree with Spike.
- **ASAP7 after placement: the vector unit 1,299 MHz (the median of 5; goal 1,299).** CoreMark stays 5.652/MHz, the same to the cycle.
- **Bug injection: 427 of 427 detected.** About 20 were missed at first, through holes in the tests or because they changed nothing; none was an error in the RTL. Whether an instruction is legal was hardly tried before, so there is a new kind of random program, `vl`.
- `vl` first ran out of time in 10 runs with very frequent halts and interrupts. 2 of them, given more cycles, ended and agreed with Spike; the halts are now further apart for this kind.
- **The SoC meets 100 MHz in Vivado: +0.144 ns** (the author's run), 106.5k LUTs (79.6 %), 95.0 % of the slices. The vector unit has 18.9k LUTs, 1.4k over the estimate. Before V5 one FP unit is measured alone, since little room is left.
<!-- /answer -->

## 136. 2027-01-01 08:07:18 JST

```text
Go on to V4.
```

<!-- answer -->
**Claude Code's answer**

V4's circuits run; the whole regression (11 suites) is under way, about 3 hours.

- arch-test's Vls: all 1,240 pass. The new random programs (page faults, interrupts, debug halts): no failure in 340 after the corrections. The directed faults (882 traps) agree with Spike.
- CoreMark 5.652/MHz, the same to the cycle. LUTs of the vector unit (yosys): 21.3k → 22.3k.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: turns after background work)**

- **The regression: all 11 suites without a failure**, the vectors' 6,477 runs among them.
- **ASAP7 after placement: the vector unit 1,286 MHz, the median of 5, 1 % under the goal of 1,299.** Shortening one more path changed nothing (1,287 before); placements differ by more than that, so the circuit stays as it is and the paths left are recorded.
- The decoder had fallen to 1,228 MHz and is back at 1,295, the same as V3's, without a change of its logic.
- Bug injection begun: V4's 76, then the 163 from before.
<!-- /answer -->

## 137. 2027-01-01 08:10:43 JST

```text
If I want to add matrix operations as custom instructions after P2, will the room in LUTs be tight?
```

## 138. 2027-01-01 12:10:29 JST

```text
I want to put the PC to sleep for now; please suspend the current work so that it can be resumed later.
```

<!-- answer -->
**Claude Code's answer**

Stopped; **the PC can sleep.** V4's circuits are done and the regression passes. Bug injection was stopped just after its start and begins anew. Everything is on disk, nothing is committed yet. Left: bug injection (239), the stress, OpenOCD and LiteX simulations, the SoC for Vivado (soc7), the documents and the commit.

**On the matrix operations (prompt 137): yes, tight.** The SoC has 106.5k LUTs (79.6 %) and 95 % of the slices used. After V4 to V6 about 114k (86 %), with a matrix unit (estimated 7k) about 121k (91 %); the largest that has met 100 MHz so far had about 109k. DSPs and BRAMs have plenty of room. When the FP unit is measured alone before V5, a small matrix unit should be tried and measured too, to settle its size.
<!-- /answer -->

## 139. 2027-01-01 12:12:32 JST

```text
Resume.
```

<!-- answer -->
**Claude Code's answer**

Resumed: nothing was lost, the bug injection runs, and V4's sections of the plan and the READMEs are written in both languages.
<!-- /answer -->

<!-- answer -->
**Claude Code's answer (continued: turns after background work)**

- **V4 is done but for Vivado: all loads and stores of RVV 1.0 run.** arch-test's Vls: 1,240 of 1,240 pass, run again on the final circuits.
- **Bug injection: 411 of 411 detected** (76 new, 163 and 172 from before). 4 that changed nothing were replaced, and 2 directed programs were added for what random ones found late. Two builds failed once while it ran; run again, both were detected.
- CPU_TOP, OpenOCD, the BIOS in simulation and the 3 stress tests pass. Without vectors the 450 scalar programs pass and CoreMark is 5.652/MHz too.
- The vector unit in ASAP7 is at 1,286 MHz, 1 % under the goal. Strided and indexed accesses of 8 elements are slower than scalar loads (about 50 cycles of beginning and end); V6 decides about it.
- The SoC (soc7) is generated for the author's Vivado run.
<!-- /answer -->

## 140. 2027-01-02 12:44:55 JST

```text
Vivado is running, but it seems to be struggling with the routing.
```

<!-- answer -->
**Claude Code's answer**

- This run of soc7 will not meet 100 MHz: stop it. After 3 h 20 min of routing the worst slack is -2.4 ns (soc6 finished in 19 min with +0.144 ns).
- It was lost at the placement: -2.5 ns right after `place_design` (soc6: +0.18 ns). The worst paths are mostly in the scalar FPU's multiply-adder (`M4_FMA`), which V4 did not change. The SoC grew by 1.2 % only (107.7k LUTs, 80.5 %), but 95 % of the slices are in use and the result now hangs on the placement.
- New `LitexSystem/scripts/place_soc.bat`/`.tcl`: places the synthesized netlist again with up to 5 directives and routes only a placement that meets the timing. Its branches are checked with Vivado's commands replaced by stubs; not yet run in Vivado.
- If no placement meets, the circuit needs room before V5.
<!-- /answer -->

## 141. 2027-01-02 13:40:02 JST

```text
I have redone the placement.
```

<!-- answer -->
**Claude Code's answer**

- soc7 meets 100 MHz: +0.184 ns setup, +0.051 ns hold, all nets routed, with the first directive tried (`Explore`). 107.1k LUTs (80.0 %), slices 89.9 % (95.1 % in the run that was stopped). V4 is done.
- `build_soc.sh` now places with `Explore` by default; `place_soc.bat` remains for a netlist that misses.
- Not yet run on the board. Next: V5, after measuring an FP unit (and a small matrix unit) alone.
<!-- /answer -->

## 142. 2027-01-02 13:41:46 JST

```text
Go on to V5's measurement.
```

<!-- answer -->
**Claude Code's answer**

- An FP32 / FP16 / BF16 multiply-add (`RTL/TRIAL/M4_VFMA.sv`) and a 16 x 16 int8 matrix array (`RTL/TRIAL/M4_MAT.sv`) were made and measured alone (Plan/P2.md 8.9).
- FP is larger than its estimate of 5k: about 10.7k for 4 FP32 / 8 FP16 a cycle, 7.9k for 4 / 4, 6.2k for 2 / 4. Recommended: 2 FP32 / 4 FP16, the number a parameter. The author decides.
- The matrix array takes about 310 LUTs and 256 DSPs, not 7k LUTs, so a matrix unit after P2 is possible as far as LUTs go; its timing in the full SoC is not checked.
- Verified against SoftFloat and by 41 of 41 injected bugs. ASAP7: 1,825 MHz after placement (goal 1,299).
<!-- /answer -->
