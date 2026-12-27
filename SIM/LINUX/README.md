# SIM/LINUX: Linux on the bench (P1 S3.5, S4.3)

[日本語](README_J.md)

Linux boots to the shell on `SIM/M4_CORE`'s `tb_core` (`M4_CPU`), every instruction compared with Spike, runs a few commands and powers off. It comes from mmRISC-3's `SIM/LINUX`. The results are in `results.txt`, the story in `Plan/P1.md` 8.29 8.30 (the I$ of 64 KB) and 8.33 (a userland with FP).

## The image

`./build.sh` makes `work/linux.elf`, one ELF that the bench and Spike load as they load a test.

| Address | What | From |
|---|---|---|
| 0x8000_0000 | OpenSBI's `fw_jump` with `bench.dts` built in | mmRISC-2's OpenSBI (3593a5f) and its patches |
| 0x8020_0000 | the kernel | mmRISC-2's (litex-hub/linux 7.2.0-rc2) and its board's configuration, with the SBI console added |
| 0x8200_0000 | the initramfs | BusyBox 1.36.1, the FP test `overlay/fpt.c`, and `overlay/` |
| 0x8240_0000 | the device tree for Linux | OpenSBI copies the one built in |

- **A userland with FP** (since S4.3; before, `rv64imac` / `lp64`): BusyBox and `fpt` are built statically for `rv64gc` / `lp64d`. `fpt` checks the FP registers and `fcsr` over process switches (by a system call and by the timer), `fork` and signals, the maths library, rounding and flags, FP accesses over a word's end, and half precision. `run_linux.sh` needs its `FPT PASS`.
- **The kernel** is the one of S3.5 (`CONFIG_FPU`). The device tree names F, D, Zfh and Zfa now. OpenSBI is built for `rv64gc`: it does the FP loads and stores that are not aligned.
- `bench.dts` differs from mmRISC-3's in PMP's grain of 4 KB, and `mtime` at 100 MHz (one step a cycle). HZ is 100, so a tick is 1M cycles.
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
