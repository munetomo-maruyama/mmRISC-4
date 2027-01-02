# LitexSystem: the LiteX SoC on the Nexys Video

[日本語](README_J.md)

mmRISC-3's `LitexSystem`, adapted to mmRISC-4 (S5 of P1, `Plan/P1.md` 8.34). LiteX itself is mmRISC-2's workspace (`../mmRISC-2/LitexRocket`).

| Address | What is there |
|---|---|
| 0x0200_0000 / 0x0c00_0000 | CLINT / PLIC (inside the CPU) |
| 0x1200_0000 | LiteX's CSRs (UART, timer, SD, Ethernet) |
| 0x3000_0000 | the Ethernet buffers |
| 0x7000_0000 | SRAM (the BIOS's data and stack) |
| 0x8000_0000 | DDR3, 512 MiB |
| 0xc000_0000 | the BIOS's ROM: here because the core fetches from 0x8000_0000 up only |

LiteX and the CPU both run at 100 MHz.

**Use**

1. Make the SoC (on Linux), into `build/gateware`.
```bash
./LitexSystem/scripts/build_soc.sh
```
2. Vivado (the Windows VM): run `build_nexys_video.bat` in `build\gateware`.
3. Load the bitstream into the FPGA (J12 connected to this VM).
```bash
./LitexSystem/scripts/program_nexys_video.sh
```

Two scripts check the board from this VM (both PASS on 2026-12-29). `board_bios.py` needs pyserial.

| Script | What it checks |
|---|---|
| `scripts/board_bios.py [--program]` | over J13's UART: the BIOS's start, the DDR3's memory test, its speed. The SD card, the Ethernet's link, DHCP and ping are only reported |
| `scripts/uart_monitor.py [log]` | shows the UART live, both directions. Run it first in a terminal of its own; the other scripts then use the port through it |
| `scripts/coremark_board.py`, `scripts/debian_board.py`, `scripts/stress_board.py`, `scripts/sd_bench.py`, `scripts/board_shell.py` | under Linux on the board: CoreMark, checks of Debian, the SD card's speed, the long stress test (memory, Ethernet and SD card at once), any command. Their common part is `board_linux.py`. By default `stress_board.py` writes to the card's second partition (`nosd`: it does not) |
| `scripts/trial_vlane.sh [N]` | makes `build/trial_vlane<N>`: the SoC with N lanes of the vector unit added (6 if not given), to place and route as a trial (`Plan/P1.md` 8.39) |
| `scripts/trial_vlane_floor.bat`, `.tcl` | the second step of that trial, run in `build/trial_vlane<N>` on the Windows VM: reports on the first run, then places the same netlist with the lanes kept in regions and routes the better placement |
| `scripts/place_soc.bat`, `.tcl` | other placements of a SoC already synthesized, run in `build\gateware` on the Windows VM (`build_soc.sh` copies them there): tries one placement directive after the other, routes only a placement that meets 100 MHz and writes its bitstream. Progress: `place\summary.txt` |
| `scripts/sd_update.py <folder for the old files>` | puts `build/linux`'s new boot files on the card's first partition, from Linux on the board. The old files are kept in the folder |
| `sdcardboot` / `sdcardboot boot_initrd.json` | the BIOS's commands: the card's Debian (what boots by itself after a reset when no key is pressed) / the card's BusyBox |
| `software/linux/debian_mm4.sh`, `coremark_onboard.sh` | makes mmRISC-3's Debian mmRISC-4's (run on the board) / CoreMark built and run on the board |
| `scripts/jtag_check.tcl` | over Pmod JA's JTAG: halt, registers, the SoC's identifier, steps, resume |

4. Make the Linux images, into `build/linux`.
```bash
./LitexSystem/scripts/build_kernel.sh
./LitexSystem/scripts/build_linux.sh
```

5. Linux on the board, with the BIOS at `litex>`. `linux_check.py` boots it and checks it, then reboots to the BIOS.

| Where the images come from | What to give `scripts/linux_check.py <log>` |
|---|---|
| TFTP, `mm4/` on this VM's server (`build/linux`'s files) | `mm4/mm4linux.json`; with the root on the SD card `mm4/mm4linux_sd.json` (the latter not tried yet) |
| the SD card | `sdcard`, with `build/linux/sdcard_initrd/`'s files on its first partition |
| JTAG, without either: `openocd -f openocd/nexys_jtag.cfg -f scripts/jtag_load.tcl -c shutdown` from `LitexSystem/` (1 to 2 minutes) | `memory`. A reset of the board or the CPU after the load damages the images: check them with the BIOS's `crc` |

| File | What it is |
|---|---|
| `cpu/mmrisc4/` | LiteX's CPU definition (`core.py`) and the BIOS's start code |
| `sim/run_sim.sh` | the SoC and its BIOS in Verilator |
| `software/boot/mmrisc4_nexys.dts` | Linux's device tree |
| `openocd/` | OpenOCD's configurations (Pmod JA, IDCODE 0x46d6d001) |
