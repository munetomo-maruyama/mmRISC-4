# ASAP7: the core in an open 7 nm PDK

[日本語](README_J.md)

The measure of the CPU's speed in silicon since 2026-12-22 (`Doc/TARGET_SPEC.md` 2, `Plan/P1.md` 8.18): mmRISC-4's RTL synthesized to ASAP7's cells and timed. The FPGA only has to run at 100 MHz. The specification takes about 1.3 GHz here (770 ps) as about 2 GHz in N2.

```bash
./run_asap7.sh M4_SCHED 770             # one block; default: M4_CORE 770
WIRE=0.5 STA_ONLY=1 ./run_asap7.sh M4_CORE 770   # the timing again with another wire load
./gatesim.py M4_X0 P770 100000          # the netlist against the RTL, random inputs
```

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

## How far to trust it

- **There is no placement and hardly any gate sizing.** The gates of the slow paths are nearly all of size x1 with fan-outs of 5 to 9. A real flow sizes and buffers them after placement, so with a wire load these figures are pessimistic.
- **The wires are a guess**, and the result depends on it: the core is 1,092 MHz without them and 815 MHz at 1 fF a load. Long wires across the core are not in the model at all, which is optimistic.
- **ABC's script moves a block by 10 to 20 %.** Six were tried on three blocks. The one in use was the best for `M4_FETCH` (1,073 MHz; the others 990 to 1,058). Others gave more for `M4_SCHED` (up to 1,469 MHz against 1,333) and `M4_X0` (895 against 876).
- The SRAMs' timing is a guess too.
- In a design that misses the target, ABC relaxes every path to the slowest one. A register's slack inside `M4_CORE` is therefore a lower bound; use a block's own run for that block.
- So: compare versions of the RTL and blocks with each other. Do not read a figure as the chip's frequency.
- `gatesim.py` compared the netlists of `M4_ALU`, `M4_ROB`, `M4_RENAME`, `M4_X0` and `M4_SYS` with the RTL (30,000 to 100,000 cycles of random inputs): no mismatch. It does not handle blocks with SRAMs, nor `M4_SCHED`'s array ports.

## Results: 2026-12-22, 770 ps, 1.0 fF a load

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
| ASAP7 libraries (RVT, TT, NLDM) | `~/tools/asap7/lib` | OpenROAD-flow-scripts, `flow/platforms/asap7/lib/NLDM`, unpacked |

`YOSYS`, `STA` and `ASAP7_LIB` point to others.
