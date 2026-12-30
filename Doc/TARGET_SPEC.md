# mmRISC-4 target specification (second edition, frozen)

[日本語](TARGET_SPEC_J.md)

- Date: 2026-12-06. A proposal written by Claude Code from the author's policy (1) to (5). **The same day the author
  adopted all the recommendations of chapter 11 (P0 started).**
- **Second edition: frozen on 2026-12-09 at the end of P0.** The values P0's prototypes and performance model changed
  are replaced in the text and listed in chapter 13 (`Plan/P0.md` chapter 3). The first edition's reasoning is kept.
  From here on, a change to this spec is recorded as a decision in chapter 11.
- mmRISC-3's documents used as the basis: `../mmRISC-3/README.md`, `Doc/STRATEGY.md`, `Doc/ASIC_N2.md`,
  `Doc/COMPARE.md`.

---

## 0. Summary

| Item | mmRISC-3 (result) | **mmRISC-4 (proposal)** |
|---|---|---|
| ISA | RV64GC + B + Zicond and others | **RV64GC + B + V (RVV 1.0)**, aiming at RVA23U64 compliance. For AI, Zvqdotq (int8 dot product, draft) and custom instructions of a DSP matrix unit |
| Width | fetch 32 B, rename / commit 4, issue 6 | **fetch 16 B, decode / rename / commit 3, integer issue 5 + FP + vector** |
| Pipeline | about 12 integer stages, 13 to 25 LUT levels a stage | **about 14 integer stages, 6 LUT levels or fewer a stage (8 at most)** |
| Load-use | 2 | **3** (adopted in P0; 4 for loads forwarded from a store) |
| L1 / L2 | 128 KB + 128 KB / 512 KB | **64 KB (I) + 32 KB (D) / 512 KB** (I$: D14, 2026-12-27), hardware prefetch |
| CPU clock on the FPGA | 50 MHz | **100 MHz** (first 125 MHz, 115 MHz from 2026-12-09, 100 MHz since 2026-12-22; chapter 2) |
| Estimate in N2 | about 0.6 GHz | **about 2 GHz** (shown by the ratio of logic levels and by synthesis in an open 7 nm PDK) |
| CoreMark | 8.409 /MHz, 420 /s (`-O2`) | **about 6.5 /MHz as RTL, about 750 /s (`-O2`, 115 MHz)** (target 5.5 or more); about 13,000 in N2 |
| AI (int8) | none (scalar only) | **vector 32 MAC/cycle, matrix unit 256 MAC/cycle** (3.7 / 29 GMAC/s at 115 MHz) |
| DSP | 42 / 740 | **about 400 / 740** |

In a sentence: **cut the work of a cycle to a third to raise the clock, and spend the logic freed on vectors and
matrices**. With less work per cycle, CoreMark/MHz drops by about 30 %, but the clock is 2.5 times higher, so
CoreMark/s is 1.6 to 1.8 times higher.

---

## 1. Lessons from mmRISC-3

1. **The clock was set by the loops packed into one cycle**: wakeup + select (24 entries, 6 selects), load-use 2,
   bypass + one-cycle ALU. The critical paths have 13 to 25 LUT levels, and **86 to 88 % of the delay is routing**
   (`ASIC_N2.md` 4).
2. It was congested at **86.6 % of the LUTs and 95.2 % of the slices**. Congestion lengthens the routing delay further.
   The 100 MHz plan (abandoned on 2026-11-05) took 75 % as the ceiling.
3. **The direct reason 100 MHz was abandoned**: the 4-wide `OOO_CPU` took about 18.8 ns against a 10 ns target
   (`Plan/OOC.md` 28.26). So "cutting stages while keeping the width" does not get there; **the width must shrink so
   that what is inside the loops gets smaller**.
4. For reference: NaxRiscv (RV64, OoO, decode 2) runs at 137 MHz on an Artix-7 **-3**, roughly 100 to 110 MHz on a
   -1. 125 MHz for a 2- to 3-wide OoO core is "a challenge, but a grounded one".
5. Assets to reuse: the Spike lockstep verification, the performance model (`Plan/model`), the LiteX SoC and the Linux
   boot procedure, MMU / CSR / debug / PMU, and what was learned bringing up the board.

---

## 2. The frequency target: 2 GHz in N2 and 125 MHz on the FPGA

**Change (2026-12-09)**: the FPGA target is now **115 MHz** (8.7 ns). L2 (register file + bypass + 3 ALUs) stayed at 112 to 117 MHz in Vivado, with over 80 % of the worst path in the FPGA's routing (`Plan/P0.md` 2.10). Cutting the bypass loses 4 to 16 % in the model. The RTL's stages do not change, so the N2 estimate (set by the logic levels of a stage) does not change. The text below about 125 MHz is kept as the first target.

**Change (2026-12-22, the author's decision)**: the FPGA target is **100 MHz** (10 ns), and the CPU's speed in silicon is measured by synthesis and STA in ASAP7 (`ASAP7/`; the goal is about 1.3 GHz). At 115 MHz most of the misses came from the FPGA's placement and routing (`Plan/P1.md` 8.17, 8.18). **A unit made of DSPs or block RAMs has the stages silicon needs** (an FMA about 4 cycles; the integer multiply has 4 from issue to result), with each stage's work visible in the RTL. Figures at 115 MHz elsewhere in this document are from before this change; at 100 MHz a figure per second is 0.87 times.

### 2.1 From the logic levels (the main argument)

mmRISC-3 has 13 to 25 LUT levels a stage, 0.45 to 0.85 GHz in N2 (0.6 GHz in the middle). By the same estimate,
**cutting a stage's logic to about a third, 6 to 8 LUT levels, gives about 1.5 to 2.5 GHz in N2, almost 2 GHz in the
middle**. As design rules:

| Rule | Value |
|---|---|
| LUT levels a stage | **6 or fewer as the standard, 8 at most** (a carry chain counts one level per 4 bits) |
| Block RAM / DSP | **always use the output registers** (BRAM's DOB_REG, DSP's MREG / PREG). At most 4 LUT levels in the stage after a read |
| LUT RAM | at most 4 LUT levels after the read |
| Fanout | control signals over 32 are replicated. Reset is synchronous and not on the datapath |
| Fill of the chip | **100 MHz is met** (changed on 2026-12-30 from "70 to 75 % of the LUTs, 85 % or less of the slices"; met with 81 % and 95 %, `Plan/P1.md` 8.39). Pblocks for the main blocks |

### 2.2 From the FPGA-to-ASIC ratio (support)

The FPGA-to-N2 ratio of `ASIC_N2.md` (9 to 17 times) applied to 125 MHz gives **1.1 to 2.1 GHz**. The upper end of the
ratio tends to come with "congested designs dominated by routing", so the upper side can be expected for a less
congested mmRISC-4, but this alone is weak ground for claiming 2 GHz.

### 2.3 Check it by actual synthesis (proposal)

The FPGA numbers alone are not convincing enough, so **the core is synthesized and placed with Yosys + OpenROAD in the
open predictive 7 nm PDK (ASAP7)** and its frequency measured by STA (SRAMs as macros or black boxes). The product of
TSMC's published figures from 7 nm to N2 is about 1.5 (N7→N5 1.15 × N5→N3E 1.18 × N3E→N2 1.125), so **1.3 GHz or more
in ASAP7 means about 2 GHz in N2**. The OpenLane experience of mmRISC-2-GF180MCU applies directly.

### 2.4 Clocks on the FPGA

| Block | Clock |
|---|---|
| CPU core, L1, FPU, vector, matrix unit | **100 MHz** (since 2026-12-22) |
| L2 | 100 MHz (the same as the CPU; an island at half of it if it does not close) |
| LiteX `sys` (DDR3-800, peripherals) | 100 MHz (as in mmRISC-3) |
| Between the CPU and LiteX | AXI clock-domain crossing |

---

## 3. ISA

| Group | Contents |
|---|---|
| Base | RV64IMAFDC, Zicsr, Zifencei, M / S / U, Sv39 (Sv48 optional), PMP, debug (JTAG / cJTAG) |
| Bit manipulation and others | Zba, Zbb, Zbs, Zicond, Zcb, Zfa, Zfh (scalar FP16), Zihintpause, Zihintntl, Zimop / Zcmop |
| Cache operations | Zicbom, Zicboz, **Zicbop (prefetch instructions, useful for streaming AI data)** |
| Counters | Zicntr, Zihpm, Sscofpmf, Sstc |
| **Vector** | **V (RVV 1.0, VLEN = 256)**, Zvfh (FP16), Zvfbfmin / Zvfbfwma (BF16), Zvbb, Zvkt |
| **AI extension (standard draft)** | **Zvqdotq** (4-element int8 dot product accumulated into int32: `vqdot` / `vqdotu` / `vqdotsu` / `vqdotus`). Not ratified as of 2026 and being renamed Zvdot4a8i, so **implement the draft encoding and follow it at ratification** |
| **AI extension (custom)** | `Xmmmat`: outer-product accumulate with the DSP matrix unit (5.3). Custom opcode space custom-0 / custom-1 |
| Profile | **Aim at RVA23U64 compliance** (Ubuntu 25.10 and later require RVA23). RVA23S64's H (hypervisor) is not included |

**Why V in full**: a subset such as Zve32x is enough for AI, but V is what RVA23 and ready-made software (GCC / LLVM
auto-vectorization, Linux, XNNPACK, llama.cpp) run on as they are. To keep the area down, **FP64 vector operations get
a low throughput of 1 element/cycle**, and the width goes to int8 / 16 / 32 and FP16 / BF16 / FP32.

---

## 4. Scalar microarchitecture

### 4.1 Why 3-wide

- mmRISC-3's OoO part is about 66k LUTs (estimate). To give about 30k to the vector and matrix units, the OoO integer
  core must fit in **about 35 to 40k LUTs**.
- The size of the loops goes roughly with the square of the width (rename dependence checks, wakeup tags, bypass,
  register file ports). 4 → 3 is about 0.56 times.
- The same width as commercial 2 GHz-class cores (XuanTie C910: 3-issue, 12 stages, 2.5 GHz in 12 nm; SiFive P550:
  3-wide, 13 stages, about 2.4 GHz in 7 nm).
- Alternative: **2-wide** (margin in LUTs and frequency, CoreMark/MHz about −10 %). If the P0 prototypes of 3-wide do
  not fit in 8 ns, go to 2.
- **P0 result (2026-12-09)**: all the prototypes of 3-wide meet 8.7 ns (115 MHz) in Vivado, so **3-wide is kept**.

### 4.2 Configuration

| Item | Proposal | mmRISC-3 |
|---|---|---|
| Fetch | **16 B/cycle** (up to 8 parcels with RVC) (`M4_FETCH`) | 32 B |
| Decode / rename / dispatch / commit | **3** | 4 |
| Issue ports | **integer 5**: ALU + branch × 2, ALU + multiply (DSP, 3 cycles) + divide, load, store (address and data). **FP 2**: FMA, others. **Vector** to the vector unit's queue | 6 |
| Issue queues | **distributed by port: ALU 8 × 3, memory 8 (32 in all)** (P0 result, 2026-12-08: 10 × 3 + 12 missed 8 ns; −0.1 % in the model; the RTL has 12 for memory, `Plan/P1.md` 8.33), selected with a dependency matrix (a bit matrix, no tag CAM) and an age matrix | unified 24 |
| Wakeup + select | 1 cycle (keeps back-to-back issue of one-cycle ALU ops). Loads wake speculatively assuming a hit, with replay. Ready is kept in a register; an entry is not selected in the cycle after its dispatch (DS → IS 2 cycles, −0.4 % in the model). The prototype `M4_SCHED` v6 reaches 127 MHz in Vivado (`Plan/P0.md` 2.9) | 1 cycle |
| ROB / LQ / SQ | **64 / 16 / 16** | 48 / 16 / 16 |
| Physical registers | integer 160 (64 for loads, 32 × 3 for the ALUs; `Plan/P1.md` 8.38; 96 in P0), FP 64 (vector in chapter 5) | 80 |
| Rename | 3 a cycle over R1 / R2; a free list of 4 LUT RAM banks; **8 checkpoints** in LUT RAM, one a group, restored in one cycle (`M4_RENAME`, 137 MHz) | 4 a cycle, 12 checkpoints |
| Register file | integer **9 reads** (6 ALU, 3 memory operands), **4 writes** (3 ALUs + load). A destination is allocated from **its write port's bank**, and a read chooses the bank by the tag's top 2 bits (`Plan/P1.md` 8.38; XOR banks in P0). **Full bypass between the 3 ALUs** (one-hot, decided in RF) (`M4_EXU`, 116.5 MHz) | 10 reads, 6 writes |
| Branch prediction | uBTB 32 (16 sets × 2 ways in LUT RAM; small loops without bubbles), TAGE (a base + 2 tagged tables, in BRAM), BTB 512 (indirect jumps), RAS 16 (top two in registers), FTQ 32. **F4 checks the uBTB's prediction** and overrides when wrong (`M4_FETCH`, 116.8 MHz) | uBTB 96, TAGE-M, BTB 256 |
| Branch misprediction | about 13 cycles | about 10 |
| Fusion | simple pairs such as LUI+ADDI, AUIPC+JALR (in decode) | none |

### 4.3 Pipeline (integer)

| Stage | Work |
|---|---|
| F1 | next pc, uBTB |
| F2 | block RAM read of I$ / BTB / TAGE, ITLB |
| F3 | tag compare, way select |
| F4 | predecode, the check of the uBTB's prediction (TAGE / BTB / RAS) and the override, into the fetch queue. (F5, beside D1, from registers: the first taken transfer, the RAS update, the uBTB's training) |
| D1 | instruction extraction, RVC expansion (3 instructions) |
| D2 | decode, simple fusion |
| R1 | RAT read, dependences within the group |
| R2 | free list, checkpoints, RAT write |
| DS | write into the issue queues, ROB, LQ / SQ |
| IS | wakeup + select |
| RF | register file read |
| EX | bypass, ALU, branch resolution (address generation for loads / stores) |
| M1, M2 | D$ (load-use 3): **M1** BRAM read, alignment per way (8 aligners), DTLB, tags (LUT RAM), store-queue search; **M2** tag == PPN, way select, the choice against forwarding (`M4_LDP`, 128 MHz) |
| WB / CM | write back, commit 3 |

Load-use 4 (EX→M1→M2→M3→use). If M2 and M3 can be one stage, 3; measured in P0. **P0 result (2026-12-07): the LU = 3 prototype `M4_LDP` reaches 128 MHz in Vivado (meets 8 ns), so load-use 3 is adopted** (only loads forwarded from a store come a cycle later; `Plan/P0.md` 2.6).

### 4.4 FPU

New units (`Plan/P1.md` 8.31): the FMA as a pipeline of **6 stages** with DSPs (4 to 5 were planned; 6 meet ASAP7's
770 ps), divide and square root iterative, 2 bits a cycle. F, D, Zfh and Zfa. The FP queue has 3 banks of 6 entries and issues 2 a cycle; 64 physical FP registers (8.32). Whether the FMA shares parts with the vector unit is decided in P2 (not prototyped in P0).

---

## 5. Extensions for AI

### 5.1 Policy

In edge-AI inference, **int8 matrix multiplication and convolution are more than 90 % of the computation**. So in three
steps:

| Step | What | For |
|---|---|---|
| A | **RVV 1.0** (VLEN 256) | the base that ready-made libraries and compilers use as they are |
| B | **Zvqdotq** (4-element int8 dot product) | 32 MACs in one instruction; the inner loops of int8 convolution and fully connected layers |
| C | **`Xmmmat`: the DSP matrix unit** | uses up the DSPs, with hardly any LUTs |

### 5.2 Vector unit (steps A, B)

| Item | Proposal |
|---|---|
| VLEN / DLEN | **a start with 256 / 128** (D3, `Plan/P2.md`). First proposed: 256 / 256 (alternatives: 128 / 128 for fewer LUTs, 512 / 256 for fewer instructions) |
| Organization | **64 bits × 4 lanes**, in order; the scalar core **sends instructions after commit** (decoupled, the same idea as Berkeley's Saturn). Scalar register values are read at dispatch and sent with them |
| Vector registers | 32 × 256 bits, split by lane (32 × 64 bits a lane), 3 reads 1 write in LUT RAM |
| Chaining | yes: ALU → ALU back to back (W's result bypassed), multiply / MAC 4 cycles (X1 to X4); load → operation → store overlap |
| Units | int8 to int64 ALU, multiply / MAC (DSP), FP16 / BF16 / FP32 FMA at full width, FP64 at 1 element/cycle. A lane (`M4_VLANE`, 115.8 MHz): a 1-cycle ALU of SEW 8 to 64 on one segmented carry chain, 8 DSPs for multiply / MAC (SEW 8 / 16 / 32) and `vqdot` (8 MACs). `vqdot` is 4 lanes × 8 = **32 MAC/cycle** |
| Vector load / store | directly to the L2, 256 bits wide, coherent with the D$ (the D$ line written back / invalidated). Unit stride once a cycle, strided and indexed by element |
| Optional: vector TCM | 128 KB for weights and activations, without waiting for DDR3 (about 29 block RAM tiles) |
| DSP | about 130 (int multiply 32, FP32 FMA 8 lanes, int8 dot product 32 to 64) |
| LUT | **about 22k** (estimate; the 4 integer lanes measured 3.6k each, 14.5k) |

### 5.3 Matrix unit `Xmmmat` (step C)

- **A 16 × 16 int8 outer-product accumulate array = 256 MAC/cycle**: 128 DSPs with the technique of packing two int8
  into the DSP48E1's 25 × 18 multiplier, 256 without.
- **The accumulators are the DSPs' internal 48-bit P registers** (output stationary). No LUTs or flip-flops for the
  accumulators, so about 6 to 8k LUTs. This is the point of "use the DSPs to the full, not the LUTs".
- Example instructions (custom, vector registers as operands):
  - `mm.zero acc` — clear the accumulators
  - `mm.opacc vs1, vs2` — add the outer product of the 16 int8 of vs1 and the 16 int8 of vs2 to the 16 × 16
    accumulators (256 MACs in one instruction)
  - `mm.read vd, acc, row` — one row of the accumulators (16 × int32 = 512 bits, in two) into vector registers
  - `mm.requant vd, vs, ...` — int32 → int8 requantization (multiplier, shift, zero point, saturation) in one
    instruction
- RISC-V's matrix extensions (IME / VME / AME) are not ratified as of 2026; IME uses the vector registers. **The
  semantics follow IME**, so that the standard encoding can be adopted when ratified.
- Alternative: drop step C and make DLEN 512 instead (64 MAC/cycle).

### 5.4 Compute estimate (125 MHz, int8)

(The first target's 125 MHz figures; at 115 MHz, 0.92 times.)

| Configuration | MAC/cycle | GMAC/s | GOPS |
|---|---|---|---|
| Scalar only | about 1 | 0.1 | 0.25 |
| Vector (`vmacc`) | 16 | 2 | 4 |
| Vector (`vqdot`) | 32 | 4 | 8 |
| **Matrix unit** | **256** | **32** | **64** |

DDR3 is 16 bits at 800 MT/s, 1.6 GB/s at most, so the matrix unit pays off for **models whose weights fit in the
512 KB L2 (and the optional TCM)** (MLPerf Tiny, small MobileNet variants). Large models (LLMs) are bound by memory
bandwidth, and the vector unit is enough for them.

---

## 6. Memory system

| Item | Proposal | Reason |
|---|---|---|
| I$ | **64 KB, 4 ways × 16 KB** (D14, 2026-12-27; 32 KB until then, `M4_FETCH`): 128-bit rows, the tag the PPN; the index's bits 13 and 12 are virtual (a synonym only makes a second copy in a read-only cache; fence.i invalidates the whole I$) | a size readable in 2 to 3 cycles at 2 GHz class; block RAM goes to AI |
| D$ | 32 KB, **8 ways (4 KB a way = a page: VIPT without synonyms, the tag is the PPN; changed in P0)**, write back, 1 load + 1 store port (2 loads by banking optional), 8 MSHRs | |
| L2 | 512 KB, 8 ways, 256 bits wide, three requesters: scalar D$ / I$ and vector | holds the AI weights |
| Prefetch | stride in the L1D, next line + stream in the L2 | AI and memcpy-like code |
| MMU | Sv39, ITLB / DTLB 32 each, L2 TLB 512, hardware page walk | |
| DDR3 | LiteDRAM, 512 MiB, DDR3-800 (as in mmRISC-3) | |

---

## 7. FPGA resource budget (XC7A200T-1)

134,600 LUTs, 365 BRAM tiles, 740 DSPs. The LUT ceiling was 75 % (about 101k), the target 70 % (about 94k); **on 2026-12-30 "100 MHz is met" took their place** (`Plan/P1.md` 8.39).

| Part | LUT | BRAM tiles | DSP |
|---|---|---|---|
| LiteX SoC + Ethernet | 5.5k | 20 | 0 |
| L1 / L2 caches, bus, debug, MMIO | 13k | 155 (L2 about 125) | 0 |
| CSR, MMU, PTW, PMP | 8k | 5 | 0 |
| Integer OoO core (3-wide), multiply / divide | **36k** (P0: about 45k, see below) | 25 (predictors, ROB) | 16 |
| Scalar FPU (D, F, Zfh) | 9k | 0 | 15 |
| Vector unit | **22k** | 8 (TCM apart) | 130 |
| Matrix unit `Xmmmat` | 7k | 0 | 256 |
| **Total** | **about 100k (74 %)** | **about 213 (58 %)**, about 242 with the TCM | **about 417 (56 %)** |

**P0's measurements (2026-12-09)**: the prototypes alone add up to 34k LUTs (L1 6.7k, L2 14.6k, L3 4.1k, L4 2.6k,
L5 5.9k). With decode, the ROB, LQ / SQ and multiply / divide (about 11k, estimated) the integer core comes to
**about 45k, 9k over**, and the total to about 109k (81 %), over the ceiling. The vector unit's 4 integer lanes are
14.5k, inside its 22k. The integrated core of P1 gives the real number; the cutting order below applies.

**Measured in P1 (2026-12-28, run 29)**: the L1 / L2, CSR, MMU, integer core and FPU part takes **85.2k**, against a budget of 66k. With the SoC, the vector and the matrix unit it comes to about 120k (90 %), some 19k over the limit (`Plan/P1.md` 8.33). With the integer register file split: **80.4k** (run 31, 2026-12-30, `Plan/P1.md` 8.38).

The budget is right at the ceiling. If it overflows, in this order: ① VLEN / DLEN 128, −8k; ② width 2, −10k; ③ drop
FP64 vectors, like Zve64f (giving up RVA23).

---

## 8. Performance targets

| Metric | Target | Basis of the estimate |
|---|---|---|
| CPU clock on the FPGA | **100 MHz** (first 125, then 115) | chapter 2; every P0 prototype meets it alone |
| Estimate in N2 | **about 2 GHz** (1.3 GHz or more in ASAP7) | chapter 2 |
| CoreMark/MHz (`-O2`) | **5.5 or more** (stretch goal 6.0) | from mmRISC-3's 8.4: width 4→3 −8 %, issue 6→5 −2 %, load-use 2→4 −20 %, misprediction +3 −6 %, smaller caches −1 % ≈ 5.7. **P0's model (2026-12-06): 6.27, about 6.0 as RTL, pessimistic 5.35, 6.5 with load-use 3** (`Plan/P0.md` 1). **At the freeze: 6.80 (load-use 3, queues 8 × 3 + 8, DS → IS 2 cycles), about 6.5 as RTL** |
| CoreMark/s | **630 or more** (1.5 times mmRISC-3) | 5.5 × 115; at the freeze about 750 (6.5 × 115) |
| CoreMark in N2 | about 11,000 (mmRISC-3 about 5,000) | 5.5 × 2,000 |
| MLPerf Tiny (int8, 4 benchmarks) | against scalar only, 10 times or more with the vector unit, 30 times or more with the matrix unit | from the MAC counts of 5.4, allowing for memory and pre / post processing |
| Linux | Debian 13 riscv64 boots from the SD card in J3 and runs with a kernel with RVV enabled (6.5 or later) | |

Note that **CoreMark/MHz is no longer the main target**. The main targets are "a frequency that can be argued" and
"AI inference time", and CoreMark is compared as CoreMark/s.

---

## 9. Software and demos

| Layer | Proposal |
|---|---|
| Toolchain | GCC 14 / 15 (RVV 1.0 auto-vectorization and intrinsics). Zvqdotq through LLVM's experimental support or assembler macros |
| Bare-metal AI | **TensorFlow Lite Micro + muRISCV-NN** (CMSIS-NN ported to RVV), with `vqdot` / `Xmmmat` kernels added |
| Linux AI | **LiteRT (TFLite) + XNNPACK** (has RVV kernels). ONNX Runtime optional |
| Our own library | **`mmAI`**: int8 GEMM, convolution, depthwise, pooling, requantization with RVV / `vqdot` / `Xmmmat`, plugged in both as TFLM kernels and as XNNPACK microkernels |
| Demo 1 | **MLPerf Tiny** (keyword spotting DS-CNN, Visual Wake Words, ResNet-8 image classification, anomaly detection) on bare metal and Linux, timed three ways: scalar / vector / matrix |
| Demo 2 | **MobileNetV2-class image classification** on Linux. Images from SD or Ethernet, results on UART or HDMI out (the Nexys Video's HDMI) |
| Demo 3 (optional) | **A small LLM with llama.cpp** (100M to a few hundred million parameters, int8). A few tokens a second expected with the DDR3 bandwidth |
| Verification | riscv-arch-test (including V), lockstep with Spike (RVV supported; Zvqdotq added by us) |

---

## 10. Order of work (proposal)

| Phase | Contents | Gate |
|---|---|---|
| P0 | Freeze the specification. Predict CoreMark/MHz with mmRISC-3's performance model set to 3-wide, load-use 3 / 4, misprediction 13. **Prototypes alone at 8 ns**: issue queue (dependency matrix, 12 entries), register file + bypass, D$ M1 to M3, rename 3, fetch F1 to F4. **Done 2026-12-09**: these and a vector lane meet 8.7 ns (115 MHz) in Vivado; 3-wide kept (`Plan/P0.md`) | all prototypes meet 8 ns; otherwise 2-wide |
| P1 | The scalar OoO core (without V) at 115 MHz. Spike lockstep, Linux on LiteX | Linux and CoreMark on the board |
| P2 | The vector unit (RVV 1.0), Zvfh / BF16. arch-test, RVV under Linux | RVV auto-vectorized code runs on the board |
| P3 | Zvqdotq, `Xmmmat`, `mmAI`, demos | the MLPerf Tiny and image classification demos |
| P4 | Synthesis and STA in ASAP7, the N2 estimate, the white paper | the ground for 2 GHz |

Parts of P2 and P3 (the vector unit alone and the `mmAI` software) can go on in parallel with P1.

---

## 11. Decisions

**On 2026-12-06 the author adopted all the recommendations and decided to go into P0.** The "recommended" column below
is the decision. **D9 to D13 were decided in P0, and the spec frozen on 2026-12-09.**

| # | Item | Decision (recommended) | Alternatives (not taken) |
|---|---|---|---|
| D1 | CPU clock target on the FPGA | **100 MHz** (since 2026-12-22; 125, then 115 in P0) | fixed 100 MHz (synchronous with LiteX, easier) / 150 MHz (assumes 2-wide) |
| D2 | Width | **3** (2 if it does not fit in 8 ns in P0) | start with 2 |
| D3 | Vector configuration | **a start with VLEN 256 / DLEN 128, the number of lanes a parameter** (from 2026-12-29; first DLEN 256. `Plan/P2.md`) | 128 / 128 (saves LUTs), 512 / 256 |
| D4 | Extensions for AI | **Zvqdotq (draft) + DSP matrix unit** | standard RVV only / no matrix unit, DLEN 512 |
| D5 | Profile | **RVA23U64 compliance (V in full, no H)** | a Zve subset for area |
| D6 | Main metrics | **the ground for the frequency in N2 + AI inference time; CoreMark per second** | keep CoreMark/MHz as a main target |
| D7 | ASIC estimate | **actual synthesis with ASAP7 + OpenROAD** | literature ratios only, as in mmRISC-3 |
| D8 | Vector TCM | include (128 KB) | none (L2 only) |
| D9 | Load-use (P0, 2026-12-07) | **3** (alignment per way in M1; loads forwarded from a store a cycle later) | 4 |
| D10 | Issue queues (P0, 2026-12-08) | **ALU 8 × 3 + memory 8, dependency matrix, ready in a register, DS → IS 2 cycles** | 10 × 3 + 12 (missed 8 ns) |
| D11 | Bypass (P0, 2026-12-08) | **full bypass between the 3 ALUs** | clustering (−10 to −16 % in the model) |
| D12 | Timing sign-off (P0, 2026-12-07) | **Vivado**; openXC7 (Yosys + slang) kept in parallel to check synthesis in Yosys and the shape of paths | openXC7 only (0.5 to 1.0 times Vivado's Fmax, too wide a spread) |
| D13 | Cache shapes (P0) | **D$ 8 ways × 4 KB (VIPT, tag = PPN); I$ 4 ways × 8 KB** | 4-way D$, 8-way I$ |
| D14 | The I$'s size (P1, 2026-12-27) | **64 KB, 4 ways × 16 KB** (32 KB before; `Plan/P1.md` 8.30) | 32 KB (Linux's boot takes about 4 % more cycles; `M4_FETCH` alone 1,299 MHz against 1,233, the whole core without a clear difference), 128 KB (about 3 % fewer cycles than 64 KB, but `M4_FETCH` slows to 940 MHz in ASAP7) |

---

## 12. Risks

| Risk | Effect | Countermeasure |
|---|---|---|
| 3-wide does not fit in 8 ns | lower frequency or width | decide early with the P0 prototypes; switch to 2-wide. **P0: cleared at 8.7 ns** |
| **Thin margins once integrated** (P0: L2 +0.12, L5 +0.14, L6 +0.06 ns at 8.7 ns) | the whole core below 115 MHz | Pblocks per block; the fallback per loop in `Plan/P0.md` chapter 3; 100 MHz at the least |
| **The integer core over its LUT budget** (P0: about 45k against 36k) | over 75 % in all, more routing delay | measure in P1; the cutting order of chapter 7 |
| LUTs over 75 % | more routing delay, below 125 MHz | the cutting order of chapter 7; Pblocks |
| CoreMark/MHz below 5.5 with load-use 4 and a deep pipeline | the CoreMark/s target missed | stronger predictors, load speculation, shorter store forwarding. Even then mmRISC-3 is expected to be beaten per second |
| A full RVV 1.0 is big (segments, indexed, masks, vrgather in particular) | schedule | slow instructions at 1 element/cycle, microcode-like; performance concentrated on the instructions the AI kernels use |
| The Zvqdotq / matrix extension specifications change | encoding changes | keep the encodings in one table of the decoder; semantics following IME |
| DDR3 bandwidth (1.6 GB/s) | units idle on large models | main demos with models that fit in the L2 / TCM; prefetch |
| ASAP7 is a predictive PDK, not N2 | error in the estimate | give a range; synthesize mmRISC-3 the same way and show the ratio (the ratio of two cores through the same flow has a smaller error) |

---

## 13. Changes in P0 (the freeze, 2026-12-09)

| Item | First edition | Frozen (second edition) | Ground (`Plan/P0.md`) |
|---|---|---|---|
| FPGA clock | 125 MHz (8 ns) | **115 MHz (8.7 ns)** | 2.10: L2 stays at 112 to 117 MHz, over 80 % routing |
| Load-use | 4 (3 as a stretch) | **3** | 2.3, 2.6: `M4_LDP` 128 MHz |
| D$ | 4 ways | **8 ways × 4 KB, VIPT, tag = PPN** | 2.3 |
| I$ | 8 ways | **4 ways × 8 KB** | 2.12 |
| Issue queues | 12 entries | **ALU 8 × 3 + memory 8**, ready in a register, DS → IS 2 cycles (−0.5 %) | 2.8, 2.9: `M4_SCHED` v6 127 MHz |
| Register file | 8 reads, 4 writes | **9 reads, 4 writes, a bank a write port (XOR in P0); full bypass** | 2.10: `M4_EXU` 116.5 MHz (XOR), `Plan/P1.md` 8.38 |
| Rename | (not specified) | **8 checkpoints, one-cycle restore** | 2.11: `M4_RENAME` 137 MHz |
| Fetch | 16 to 32 B, override at F4 | **16 B; F4 checks the uBTB's prediction**; BTB 512 | 2.12: `M4_FETCH` 116.8 MHz |
| Vector lane | (not specified) | **1-cycle ALU with chaining, 8 DSPs a lane, `vqdot` 8 MACs a lane** | 2.13: `M4_VLANE` 115.8 MHz |
| ROB | 64 to 96 | **64** | 1.2: 96 gives +0.6 % |
| CoreMark/MHz | 5.7 (estimate) | **6.80 model, about 6.5 as RTL** | 1, 2.8 |
| Integer core LUTs | 36k | **about 45k (estimate from the prototypes)** | 3 |

---

## References

- mmRISC-3: `README.md`, `Doc/STRATEGY.md`, `Doc/ASIC_N2.md`, `Doc/COMPARE.md`, `Plan/STRATEGY_100MHz.md`
- Status of Zvqdotq: LLVM's experimental support (https://lists.llvm.org/pipermail/cfe-commits/Week-of-Mon-20250317/686688.html), the QEMU patches (not ratified, draft v0.0.2, https://patchew.org/QEMU/20250908025117.1728895-1-max.chou@sifive.com), the renaming to Zvdot4a8i (https://fprox.substack.com/p/risc-v-vector-is-expanding)
- Status of the matrix extensions: the releases of the IME specification repository (a version for the committee approval vote in May 2026), the minutes of the RISC-V TSC of 2026-02-04 (https://riscv.atlassian.net/wiki/spaces/TSCX/pages/1100742657/2026-02-04+TSC+Meeting), Ubuntu's article on what comes after RVA23 (https://ubuntu.com/blog/evolution-of-the-risc-v-isa-what-next-after-rva23)
