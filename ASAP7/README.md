# ASAP7: the core in an open 7 nm PDK

[日本語](README_J.md)

The measure of the CPU's speed in silicon since 2026-12-22 (`Doc/TARGET_SPEC.md` 2, `Plan/P1.md` 8.18): mmRISC-4's RTL synthesized to ASAP7's cells and timed. The FPGA only has to run at 100 MHz. The specification takes about 1.3 GHz here (770 ps) as about 2 GHz in N2.

```bash
./run_asap7.sh M4_SCHED 770             # one block; default: M4_CORE 770
WIRE=0.5 STA_ONLY=1 ./run_asap7.sh M4_CORE 770   # the timing again with another wire load
./gatesim.py M4_X0 P770 100000          # the netlist against the RTL, random inputs
```

## Placed and sized (the main result since 2026-12-23)

```bash
RF_MIN=1024 ./run_asap7.sh   M4_CORE 770 rf      # synthesis, the big arrays as macros (about 7 minutes)
RF_MIN=1024 ./place_asap7.sh M4_CORE 770 rf      # placement, sizing, buffers (30 minutes; a block 1 to 5)
./endgroups.sh output/M4_CORE_P770_rf 45         # where the worst path of each register group starts
```

The goal is 1,299 MHz (770 ps). MHz, register to register unless said:

| Block | Not placed, 1 fF a load | **Placed and sized** | ... with inputs and outputs at 20 % |
|---|---|---|---|
| `M4_SER` | 1,577 | 2,375 MHz | 1,979 MHz |
| `M4_TRAIN` | 1,521 | 1,815 MHz | 1,815 MHz |
| `M4_LDP` | 1,472 | 1,612 MHz | 1,612 MHz |
| `M4_RENAME` | 1,354 | 1,433 MHz | 1,366 MHz |
| **`M4_EXU`** | 1,292 | **1,421 MHz** | 1,292 MHz |
| `M4_SYS` | 1,383 | 1,413 MHz | 1,413 MHz |
| **`M4_SCHED`** | 1,333 | **1,408 MHz** | 1,298 MHz |
| `M4_DMISS` | 1,160 | 1,293 MHz | 1,232 MHz |
| `M4_ROB` | 1,230 | 1,285 MHz | 1,285 MHz |
| **`M4_FETCH`** | 1,074 | **1,227 MHz** | 1,181 MHz |
| `M4_DECODE` | 1,040 | 1,218 MHz | 1,142 MHz |
| `M4_X0` | 876 | 1,118 MHz | 1,118 MHz |
| **`M4_CORE`** | 823 | **936 MHz** | 936 MHz |

- `place_asap7.sh` (OpenROAD): the pins and the SRAMs placed, a timing-driven global placement, buffers for slew and load, sizes, the detailed placement. The wires' R and C come from the placement.
- **Not in it**: a clock tree (the clock is ideal), power stripes, routing. A finished chip would be slower.
- **`RF_MIN=1024`**: LUT-RAM arrays of 1,024 bits or more, with 32 words or more and at most 4 read ports, are register-file macros, as in a chip. Their timing is a guess (150 ps to read, 30 ps set-up). In flip-flops, `M4_EXU`'s register file made 0.56 M cells, and the block fell to 773 MHz by its wires (`M4_DMISS` 974, `M4_DECODE` 1,016).
- The same block moves by a few percent from run to run: `M4_FETCH` gave 1,272 and 1,227 MHz.
- `M4_CORE` is mapped as one flat design, so ABC relaxes what is not on its slowest path. The ALU's loop shows -196 ps in the core and +66 ps in `M4_EXU` alone.
- The public ASAP7 results of OpenROAD-flow-scripts use the fastest corner (FF, 0.77 V) by default; here it is TT, 0.70 V. They do not compare directly.
- The placed netlist of `M4_X0` agrees with the RTL (`gatesim.py`, 50,000 cycles).

### The core after the RTL changes of 2026-12-23 (`Plan/P1.md` 8.20)

The same RTL is mapped in two ways, since the mapping alone moves the result by tens of ps. Placed, register to register:

| `M4_CORE` | Flat | TNS | Block by block (`HIER=1`) | TNS |
|---|---|---|---|---|
| before (`rf`, `h0`) | 936 MHz (-299 ps) | -2,054 ns | 883 MHz (-362 ps) | -1,154 ns |
| after round 1 (`f2`, `h2`) | 865 MHz (-386 ps) | -2,139 ns | 811 MHz (-463 ps) | -2,162 ns |
| **after round 2** (`f3`, `h3`) | **1,009 MHz** (-221 ps) | **-451 ns** | **857 MHz** (-397 ps) | **-615 ns** |

- **Flat: better in all respects**, the area too (137.7k µm² against 140.6k). **Block by block: the total violation is about half, but the worst path is 35 ps worse** than before. Its 3 worst groups are the ROB's `flush` to the scheduler's free counts and its order.
- Options of `run_asap7.sh`: `HIER=1` maps the core's blocks (and the vector unit's lanes and sequencer) one by one and flattens after ABC, so a block's paths are not relaxed to the core's worst; nothing is optimized or buffered across blocks before placement. `FAST=1` maps for speed alone (ABC `map -r`), with `HIER` also for named blocks (`FAST="X0 DECODE"`). `M4_RTL=<dir>` takes another copy of the RTL (`CORE_RTL=<dir>` of `RTL/CPU/CORE`).
- `h1` (round 1, `HIER=1` with `FAST` on every block): 925 MHz at 167.1k µm². It has no counterpart with the old RTL, so it is not in the table.

### How much one placement says: the spread (2026-12-24, `Plan/P1.md` 8.21)

Three more changes (A, B, C) were placed one at a time, and the same RTL again and again. MHz, placed, register to register:

| `M4_CORE`, flat, 770 ps | `map -B 0.9` | `0.85` | `0.95` | Median |
|---|---|---|---|---|
| round 2 (`f3`, `f3b85`, `f3b95`) | 1,009 | 830 | 774 | 830 |
| + A + B (`f5`, ...) | 1,095 | 559 | 810 | 810 |
| **+ A + B + C** (`f6`, ...) | 945 | 959 | 1,060 | **959** |

| `M4_CORE`, one mapping, the period moved | 770 ps | 772 ps | 768 ps |
|---|---|---|---|
| Block by block: round 2 (`h3`, `h3n`) | 857 | 726 | - |
| Block by block: + A (`h4`) | 883 | - | - |
| Block by block: + A + B (`h5`, `h5n`, `h5m`) | 978 | 1,024 | 710 |
| **Block by block: + A + B + C** (`h6`, `h6n`, `h6m`) | 916 | 972 | 1,008 |
| Flat: round 2 (`f3`, `f3n`) | 1,009 | 1,005 | - |
| Flat: + A (`f4`) | 883 | - | - |
| Flat: + A + B (`f5`, `f5n`, `f5m`) | 1,095 | 1,118 | 1,033 |
| Flat: + A + B + C (`f6`, `f6n`, `f6m`) | 945 | 878 | 895 |

- **One placement does not rank two versions of the RTL.** A slightly different mapping moved the same RTL between 559 and 1,095 MHz; a period 2 ps away moved the worst slack by up to 389 ps. The figures of the section above (936, 865, 1,009 MHz and the block-by-block ones) are single runs and carry this spread: round 2's 1,009 MHz was a lucky one.
- Moving the period repeats the **placement** only: the netlist is the same. Another `-B` in ABC's `map` gives another netlist. The same netlist also puts the macros (SRAMs) in the same places (seen on 2026-12-26): slowness that comes from a macro's place stays with another period, so check it with another `-B`.
- To compare two versions: the same three mappings each, then the median, and the slack of the register groups that the change is about.

```bash
ABC_TEXT="strash;dch;map -B 0.85 -D @D;topo;buffer -c -N 8;upsize -D @D;dnsize -D @D;stime -p" RF_MIN=1024 ./run_asap7.sh M4_CORE 770 f6b85
```

### After Sv39 (S3.2) (2026-12-24, `Plan/P1.md` 8.24, 8.25)

| `M4_CORE`, 770 ps, MHz | `map -B 0.9` | `0.85` | `0.95` | Median | Block by block |
|---|---|---|---|---|---|
| Before S3.2 (`f6`, `f6b85`, `f6b95`, `h6`) | 945 | 959 | 1,060 | 959 | 916 |
| **After S3.2** (`s32`, `s32b85`, `s32b95`, `s32h`) | 901 | 876 | 937 | **901** | 965 |
| **After the changes of two paths** (`s34`, `s34b85`, `s34b95`, `s34h`) | 889 | 1,006 | 937 | **937** | 818 |
| **After S3.3** (`s33`, `s33b85`, `s33b95`, `s33h`, `Plan/P1.md` 8.27) | 905 | 904 | 845 | **904** | the table below |
| **After S3.4** (`s36`, `s36b85`, `s36b95`, `Plan/P1.md` 8.28) | 958 | 1,005 | 696 | **958** | the table below |
| **With the cache misses dealt with, I$ 64 KB** (`s37`, `s37b85`, `s37b95`, `Plan/P1.md` 8.30) | 807 | 947 | 930 | **930** | the table below |
| The same RTL, I$ 32 KB (`x32`, `x32b85`, `x32b95`) | 1,043 | 819 | 365 | **819** | the table below |

**Block by block with three mappings too** (2026-12-26):

| `HIER=1`, MHz | `map -B 0.9` | `0.85` | `0.95` | Median |
|---|---|---|---|---|
| Before S3.3 (`s34h`, `s34hb85`, `s34hb95`) | 818 | 818 | 653 | **818** |
| After S3.3 (`s33h`, `s33hb85`, `s33hb95`) | 660 | 963 | 856 | **856** |
| After S3.4 (`s36h`, `s36hb85`, `s36hb95`) | 883 | 857 | 988 | **883** |
| I$ 64 KB (`s37h`, `s37hb85`, `s37hb95`) | 720 | 745 | 831 | 745 |
| The same RTL, I$ 32 KB (`x32h`, `x32hb85`, `x32hb95`) | 885 | 941 | 662 | 885 |

**The I$'s size** (2026-12-27, `Plan/P1.md` 8.30). Three more mappings were placed for each size:

| `HIER=1`, MHz | `0.8` (`b80`) | `0.85` | `0.875` (`b87`) | `0.9` | `0.925` (`b92`) | `0.95` | Median of 6 |
|---|---|---|---|---|---|---|---|
| I$ 32 KB (`x32h…`) | 989 | 941 | 851 | 885 | 807 | 662 | **868** |
| I$ 64 KB (`s37h…`) | 666 | 745 | 910 | 720 | 877 | 831 | **788** |

| `M4_FETCH` alone, MHz | `0.9` | `0.85` | `0.95` | Median |
|---|---|---|---|---|
| 32 KB (`s36`, `x32b85`, `x32b95`) | 1,301 | 1,296 | 1,299 | **1,299** |
| 64 KB (`x64`, `x64b85`, `x64b95`) | 1,204 | 1,280 | 1,233 | **1,233** |
| 128 KB (`s37`, `s37b85`, `s37b95`) | 940 | 1,166 | 863 | **940** |

`s37` is 128 KB for `M4_FETCH`, but 64 KB for `M4_CORE`. The block shows the size's cost; in the core the spread hides it. **Three mappings are not enough to tell versions of the core apart by 10 or 20 %.**

The blocks alone were placed once each before (`_s0`) and after (`_s32`), in the same way. `M4_LDP` went from 1,612 to 1,309 MHz, and to 1,509 MHz with its path changed. The paths aimed at are gone, but the core's differences are within the spread. The new `M4_MMU` makes 1,824 MHz, and `M4_IMISS`, measured for the first time, 1,974 MHz.

**The blocks alone, mapped for speed (`FAST=1`, `_r`)**, all with the RTL before the changes of 8.20:

| Block | Before (`_rf`) | For speed (`_r`) |
|---|---|---|
| `M4_EXU` | 1,421 MHz | 1,328 MHz |
| `M4_DMISS` | 1,293 MHz | 1,322 MHz |
| `M4_X0` | 1,118 MHz | 1,303 MHz |
| `M4_SCHED` | 1,408 MHz | 1,303 MHz |
| `M4_FETCH` | 1,227 MHz | 1,291 MHz |
| `M4_DECODE` | 1,218 MHz | 1,276 MHz |

So these blocks are within 14 ps of the goal by themselves, or meet it. `M4_X0`'s area grows by about 1.65 times. For the blocks that already met the goal, mapping for speed gives no more.

### The FPU's units (S4.1, 2026-12-27, `Plan/P1.md` 8.31)

The blocks alone, 770 ps, one mapping. They are not in the core yet.

| Block | First version (`_f1`), synthesized | Now (`_f2`; `M4_FMA`: `_f3`), synthesized | **Now, placed** |
|---|---|---|---|
| `M4_FMA` | 1,006 MHz | 1,206 MHz | **1,331 MHz** |
| `M4_FMSC` | 1,160 MHz | 1,178 MHz | **1,404 MHz** |
| `M4_FDS` | 1,155 MHz | 1,423 MHz | **1,602 MHz** |

For comparison: mmRISC-2's `FPU_PIPE` makes about 250 MHz, synthesized (`FPU_PIPE_P770_mm3`).

### The core's blocks with the FPU (S4.2, 2026-12-27, `Plan/P1.md` 8.32)

770 ps, one mapping, placed; 20 % of the period at inputs and outputs. The whole core is in the next section.

| Block | Output | Speed |
|---|---|---|
| `M4_FPC` (the FP queue, the registers, `M4_FPU`; `HIER=1`) | `_s42b` → **`_s42c`** | 1,088 → **1,321 MHz** |
| `M4_DECODE` | `_s42a` | 1,217 MHz |
| `M4_ROB` | `_s42b` | 1,256 MHz |
| `M4_SCHED` | `_s42a` | 1,304 MHz |
| `M4_SYS` | `_s42b` | 1,436 MHz |
| `M4_RENAME` | `_s42b` | 1,481 MHz |

### After S4.3 (2026-12-27, `Plan/P1.md` 8.33)

**From here on a block alone is synthesized with the core's parameters** (`PARAM` in `run_asap7.sh`). Before, it had the module's defaults: `M4_SCHED`, `M4_ROB`, `M4_RENAME`, `M4_EXU`, `M4_X0`, `M4_LDP` and `M4_SER` were smaller than in the core, or of another form. These seven blocks' figures in the tables above are of that condition.

| `M4_CORE` (placed), MHz | `map -B 0.9` | `0.85` | `0.95` | Median |
|---|---|---|---|---|
| With the FPU (`s43`, `s43b85`, `s43b95`) | 918 | 867 | 855 | **867** |

| Block, placed, 20 % at inputs and outputs | Output | Speed |
|---|---|---|
| `M4_SCHED`, memory queue 10 | `_s43m10`, `_s43m10b85`, `_s43m10b95` | 1,292 / 1,297 / 1,296 MHz |
| `M4_SCHED`, memory queue 12 (adopted) | `_s43m12`, `_s43m12b85`, `_s43m12b95` | 1,287 / 1,294 / 1,294 MHz |
| `M4_ROB` | `_s43` | **1,199 MHz** |
| `M4_RENAME` | `_s43` | 1,304 MHz |
| `M4_EXU` | `_s43` | 1,271 MHz |
| `M4_X0` | `_s43` | **1,113 MHz** |
| `M4_LDP` | `_s43` | 1,358 MHz |
| `M4_SER` | `_s43` | 1,922 MHz |
| `M4_DBG` | `_s43` | 2,469 MHz |

### After the split of the integer register file (2026-12-30, `Plan/P1.md` 8.38)

| Block, placed, 20 % at inputs and outputs | Output | Speed |
|---|---|---|
| `M4_EXU` | `_sp` | 1,305 MHz |
| `M4_EXU`, `czero`'s zero test moved | `_sp2` | 1,344 MHz |
| `M4_RENAME` | `_sp` | 1,300 MHz |
| `M4_SCHED` | `_sp` | 1,295 MHz |
| `M4_ROB` | `_sp` | 1,297 MHz |

Each is of one mapping. The whole core is not measured.

### The vectors' loads and stores, the L2 (2026-12-31, `Plan/P2.md` 8.4)

- `HIER=1 ./run_asap7.sh M4_VFE 770 v2` (without `RF_MIN`): without `HIER=1` registers of the 2 lanes and the sequencer that hold the same value are merged, and it looks slower than it is. `M4_LDP`, `M4_DMISS`, `M4_DECODE`, `M4_L2`: `RF_MIN=1024`, for the synthesis and the placement.
- After placement: `M4_VFE` (the whole vector unit) 1,298, `M4_LDP` 1,493, `M4_DMISS` 1,299, `M4_DECODE` 1,294 MHz.
- **`M4_L2` 488 MHz (845 MHz before V2)**. The figure after synthesis (1,489 MHz) has nothing of the long wires between the SRAMs of 512 KB.

### The L2's floorplan (2026-12-31, `Plan/P2.md` 8.5)

With `FLOOR=<file>`, `place_asap7.sh` puts the SRAMs where the file says instead of leaving them to the macro placer (`floor/M4_L2.tcl`). `DENS` is the density, `PTAG` names the output (`place_<PTAG>`).

```bash
HIER=1 RF_MIN=1024 ./run_asap7.sh M4_L2 770 l2b
```

```bash
FLOOR=floor/M4_L2.tcl DENS=0.6 PTAG=d60 RF_MIN=1024 ./place_asap7.sh M4_L2 770 l2b
```

| After placement, density 0.5 / 0.55 / 0.6 / 0.65 / 0.7 | Output | MHz | Median |
|---|---|---|---|
| V2's `M4_L2` (the same floorplan, only the SRAMs' names differ) | `_v2` | 1,140 / 1,182 / 1,128 / 1,093 / 1,154 | 1,140 |
| **`M4_L2` now** | `_l2b` | 1,151 / 1,468 / 1,287 / 1,280 / 1,189 | **1,280** |

`M4_L2` is synthesized with `HIER=1`; otherwise the copies of registers in `M4_L2_R` are merged into one.

### The vector unit of V3 (2027-01-01, `Plan/P2.md` 8.7)

`HIER=1 ./run_asap7.sh M4_VFE 770 v3` and `RF_MIN=1024 ./run_asap7.sh M4_DECODE 770 v3`, placed at several densities (`_v3/place_d<density>`).

| After placement, density 0.5 / 0.55 / 0.6 / 0.65 / 0.7 | MHz | Median |
|---|---|---|
| **`M4_VFE`** (with `M4_VPERM`) | 1,299 / 1,294 / 1,304 / 1,309 / 1,295 | **1,299** |
| `M4_DECODE` (0.5 / 0.6 / 0.7) | 1,295 / 1,276 / 1,288 | 1,288 |

### V4's vector unit (2027-01-01, `Plan/P2.md` 8.8)

`HIER=1 ./run_asap7.sh M4_VFE 770 v46` and `RF_MIN=1024 ./run_asap7.sh M4_DECODE 770 v47`, placed at several densities (`place_d<density>`).

| After placement, density 0.5 / 0.55 / 0.6 / 0.65 / 0.7 | MHz | Median |
|---|---|---|
| **`M4_VFE`** (with `M4_VELS`) | 1,268 / 1,233 / 1,299 / 1,299 / 1,286 | **1,286** |
| `M4_DECODE` | 1,301 / 1,295 / 1,292 / 1,298 / 1,290 | 1,295 |
| `M4_DECODE`, V3 (`_v3`, now 5 points) | 1,295 / 1,313 / 1,276 / 1,306 / 1,288 | 1,295 |

## The flow

| Step | Tool | What |
|---|---|---|
| 1 | yosys + slang | the RTL with `M4_ASIC` (`M4_MUL32`'s carry-save form), flattened |
| 2 | `sram.py` | block-RAM arrays → SRAM black boxes, with a **guessed** timing model: clock to data 250 ps, set-up 50 ps |
| 3 | yosys + ABC | Booth multipliers, Han-Carlson adders, mapping to the RVT cells |
| 4 | `buftree.py` | buffer trees on the nets of flip-flops, SRAMs and inputs, which ABC leaves alone (one net had 8,487 loads) |
| 5 | OpenSTA | TT corner, 0.7 V, 25 °C; inputs and outputs at 20 % of the period |

`wirelib.py` adds the wires' load to every input pin (`WIRE`, 1.0 fF by default, about 8 µm of wire a load), since ASAP7 has no wire-load model.

Each run is in `output/<top>_P<period>[_<tag>]/`. `summary.txt` comes first; `paths.rpt` and `reg2reg.rpt` have the 50 worst paths.

## How far to trust the figures without placement

- **There is no placement and hardly any gate sizing.** The gates of the slow paths are nearly all of size x1 with fan-outs of 5 to 9. A real flow sizes and buffers them after placement, so with a wire load these figures are pessimistic.
- **The wires are a guess**, and the result depends on it: the core is 1,092 MHz without them and 815 MHz at 1 fF a load. Long wires across the core are not in the model at all, which is optimistic.
- **ABC's script moves a block by 10 to 20 %.** Six were tried on three blocks. The one in use was the best for `M4_FETCH` (1,073 MHz; the others 990 to 1,058). Others gave more for `M4_SCHED` (up to 1,469 MHz against 1,333) and `M4_X0` (895 against 876).
- The SRAMs' timing is a guess too.
- In a design that misses the target, ABC relaxes every path to the slowest one. A register's slack inside `M4_CORE` is therefore a lower bound; use a block's own run for that block.
- So: compare versions of the RTL and blocks with each other. Do not read a figure as the chip's frequency.
- `gatesim.py` compared the netlists of `M4_ALU`, `M4_ROB`, `M4_RENAME`, `M4_X0` and `M4_SYS` with the RTL (30,000 to 100,000 cycles of random inputs): no mismatch. `M4_ROB`, `M4_X0` and `M4_DECODE` again with the RTL of 2026-12-24 (`_v21`, 50,000 cycles): none. It does not handle blocks with SRAMs, nor `M4_SCHED`'s array ports.

## Results without placement: 2026-12-22, 770 ps, 1.0 fF a load

| Block | Register to register | With inputs and outputs at 20 % |
|---|---|---|
| `M4_SER` | 1,577 MHz | 1,577 MHz |
| `M4_TRAIN` | 1,521 MHz | 1,521 MHz |
| `M4_LDP` | 1,417 MHz | 1,417 MHz |
| `M4_SYS` | 1,383 MHz | 1,383 MHz |
| `M4_RENAME` | 1,354 MHz | 1,213 MHz |
| **`M4_SCHED`** | **1,333 MHz** | 1,222 MHz |
| `M4_DMISS` | 1,244 MHz | 1,152 MHz |
| **`M4_EXU`** | **1,239 MHz** | 1,066 MHz |
| `M4_ROB` | 1,230 MHz | 1,202 MHz |
| `M4_DECODE` | 1,105 MHz | 1,028 MHz |
| **`M4_FETCH`** | **1,073 MHz** | 1,073 MHz |
| `M4_X0` | 876 MHz | 841 MHz |
| **`M4_CORE`** (all of them) | **815 MHz** | 815 MHz |

In bold: the core and the blocks with a loop that has to stay one cycle. `M4_CORE` at other wire loads: 935 MHz at 0.5 fF, 1,092 MHz at 0 fF. It has 1.18 M cells and 112k flip-flops.

## Tools

| Tool | Where | From |
|---|---|---|
| yosys with slang | `~/tools/openxc7` | the openXC7 tool chain (`FPGA/OPENXC7`) |
| OpenSTA 2.6.2 | `~/tools/opensta` | built from OpenROAD's `src/sta` |
| OpenROAD (without its GUI) | `~/tools/openroad` | built from the OpenROAD source on this machine; with fmt 9 it needs `-DFMT_DEPRECATED_OSTREAM` |
| ASAP7 libraries (RVT, TT, NLDM) | `~/tools/asap7/lib` | OpenROAD-flow-scripts, `flow/platforms/asap7/lib/NLDM`, unpacked |

The LEF files, the tracks and the wires' R and C are read from OpenROAD-flow-scripts (`ASAP7_PLATFORM`). `YOSYS`, `STA`, `OPENROAD` and `ASAP7_LIB` point to others.

## The trials before V5 (2027-01-02, `Plan/P2.md` 8.9)

After placement, register to register, MHz. To measure a circuit of `RTL/TRIAL/`, put it into a copy of `RTL/CPU/M4` and give that as `M4_RTL=`.

| Density | 0.5 | 0.55 | 0.6 | 0.65 | 0.7 | Median |
|---|---|---|---|---|---|---|
| `M4_VFMA`, `WIDE=1` (`_ts`) | 1,725 | 1,833 | 1,804 | 1,825 | 1,844 | **1,825** |
| `M4_VFMA`, `WIDE=0` (`_th`) | 2,208 | 2,224 | 2,216 | 2,217 | 2,236 | **2,217** |

Not placed: `M4_MAT` of 8 × 8 (`_m8`) 1,292; the shared form `M4_VFMA2` (`_f2`), not used, 1,330. `_fs` and `_fh`: before the conversions to integers were added.
