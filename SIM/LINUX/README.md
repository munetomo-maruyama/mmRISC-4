# SIM/LINUX: Linux on the bench (P1 S3.5)

[日本語](README_J.md)

Linux boots to the shell on `SIM/M4_CORE`'s `tb_core` (`M4_CPU`), every instruction compared with Spike, runs a few commands and powers off. It comes from mmRISC-3's `SIM/LINUX`. The results are in `results.txt`, the story in `Plan/P1.md` 8.29 and, since the I$ has 64 KB, 8.30.

## The image

`./build.sh` makes `work/linux.elf`, one ELF that the bench and Spike load as they load a test.

| Address | What | From |
|---|---|---|
| 0x8000_0000 | OpenSBI's `fw_jump` with `bench.dts` built in | mmRISC-2's OpenSBI (3593a5f) and its patches |
| 0x8020_0000 | the kernel | mmRISC-2's (litex-hub/linux 7.2.0-rc2) and its board's configuration, with the SBI console added |
| 0x8200_0000 | the initramfs | **BusyBox 1.36.1 built again without FP**, and `overlay/` |
| 0x8240_0000 | the device tree for Linux | OpenSBI copies the one built in |

- **A userland without FP**: the FPU comes in S4 (in the core since S4.2; Linux uses it from S4.3), so BusyBox is built statically for `rv64imac` / `lp64` (the ABI that passes arguments in integer registers). The toolchain has the C library of this ABI. `build.sh` disassembles BusyBox and checks that it has no F or D instruction.
- **The kernel keeps `CONFIG_FPU`.** The device tree names no F and D, so the kernel leaves the FPU alone. The same kernel serves in S4.
- `bench.dts` differs from mmRISC-3's in the instruction set (no F and D), PMP's grain of 4 KB, and `mtime` at 100 MHz (one step a cycle). HZ is 100, so a tick is 1M cycles.
- The console is HTIF (`tohost`), through OpenSBI's SBI console.
- The last `poweroff` becomes HTIF's exit. The bench compares the exit code and the console's output with Spike's.

Outside this repository it needs mmRISC-2's repository (the sources of the kernel and OpenSBI), BusyBox's source, and a build directory (`~/mmrisc4_linux`). The variables at the top of `build.sh` change the places.

## Running it

```bash
./build.sh
./run_linux.sh
```

`run_linux.sh` runs three variants at the same time, with different memory delays, random seeds and L2 sizes. A single one (about 50,000 cycles a second):

```bash
../M4_CORE/obj/cpu/VM4_CPU +verilator+rand+reset+2 -v -console -progress 5000000 -hang 3000000 -max 1000000000 work/linux.elf
```

- `-console` prints the console's characters as they come.
- `-progress n` prints a line every n cycles.
- `-hang` is long enough to wait in WFI for the next tick.

On Spike alone it takes less than a minute: `./run_linux.sh spike`.
