# LitexSystem: Nexys Video の LiteX SoC

[English](README.md)

mmRISC-3 の `LitexSystem` を mmRISC-4 に合わせたもの(P1 の S5、`Plan/P1_J.md` 8.34)。LiteX は mmRISC-2 の作業場所(`../mmRISC-2/LitexRocket`)を使う。

| 番地 | 中身 |
|---|---|
| 0x0200_0000 / 0x0c00_0000 | CLINT / PLIC(CPU の中) |
| 0x1200_0000 | LiteX の CSR(UART、タイマー、SD、Ethernet) |
| 0x3000_0000 | Ethernet のバッファ |
| 0x7000_0000 | SRAM(BIOS のデータとスタック) |
| 0x8000_0000 | DDR3、512 MiB |
| 0xc000_0000 | BIOS の ROM。コアは 0x8000_0000 以上からだけフェッチするので、ここに置く |

クロックは LiteX も CPU も 100 MHz。

**使い方**

1. SoC を作る(Linux 側)。`build/gateware` ができる。
```bash
./LitexSystem/scripts/build_soc.sh
```
2. Vivado(Windows の VM)。`build\gateware` で `build_nexys_video.bat` を実行する。
3. ビットストリームを FPGA に書く(J12 をこの VM につなぐ)。
```bash
./LitexSystem/scripts/program_nexys_video.sh
```

ボードの確認は、この VM から次の 2 本で行う(2026-12-29 にどちらも PASS)。`board_bios.py` には pyserial が要る。

| スクリプト | 内容 |
|---|---|
| `scripts/board_bios.py [--program]` | J13 の UART で BIOS の起動、DDR3 のメモリテスト、速度。SD カード、Ethernet のリンク、DHCP、ping は結果を示すだけ |
| `scripts/uart_monitor.py [ログ]` | UART の送受信をその場で表示する。別の端末で先に動かしておくと、ほかのスクリプトはこれを通してポートを使う |
| `scripts/coremark_board.py`、`scripts/debian_board.py`、`scripts/stress_board.py`、`scripts/sd_bench.py`、`scripts/board_shell.py` | ボードの Linux で CoreMark、Debian の確認、SD カードの速度、長時間のストレス試験(メモリ、Ethernet、SD を同時に)、任意のコマンド。共通部分は `board_linux.py`。`stress_board.py` は既定でカードの第 2 パーティションに書く(`nosd` で書かない) |
| `scripts/trial_vlane.sh [N]` | ベクトルのレーンを N 本(既定 6)足した SoC の、配置配線の試しを `build/trial_vlane<N>` に作る(`Plan/P1_J.md` 8.39) |
| `scripts/trial_vlane_floor.bat`、`.tcl` | その試しの 2 段目。Windows VM の `build/trial_vlane<N>` で動かす。1 回目の結果を調べ、同じネットリストをレーンの置き場所を指定して配置し、良いほうを配線する |
| `scripts/place_soc.bat`、`.tcl` | 合成済みの SoC の配置だけをやり直す。Windows VM の `build\gateware` で動かす(`build_soc.sh` がコピーする)。配置の指示を順に試し、配置の時点で 100 MHz を満たしたものだけを配線して、ビットストリームを作る。経過は `place\summary.txt` |
| `scripts/sd_update.py <古いファイルのフォルダ>` | カードの第 1 パーティションの起動ファイルを、ボードの Linux から `build/linux` の新しいものに替える。前のファイルはフォルダに残す |
| `sdcardboot` / `sdcardboot boot_initrd.json` | BIOS のコマンド。カードの Debian(リセットの後にキーを押さなければ、これが自動で起動する)/ カードの BusyBox |
| `software/linux/debian_mm4.sh`、`coremark_onboard.sh` | mmRISC-3 の Debian を mmRISC-4 用に直す(ボードで実行)/ ボードで CoreMark をビルドして実行 |
| `scripts/jtag_check.tcl` | Pmod JA の JTAG で停止、レジスタ、SoC の識別子、ステップ、再開 |

4. Linux のイメージを作る。`build/linux` ができる。
```bash
./LitexSystem/scripts/build_kernel.sh
./LitexSystem/scripts/build_linux.sh
```

5. ボードで Linux を動かす(BIOS は `litex>` の状態)。`linux_check.py` が起動と確認を行い、`reboot` で BIOS に戻す。

| イメージの場所 | `scripts/linux_check.py <ログ>` に渡すもの |
|---|---|
| TFTP。この VM のサーバーの `mm4/`(`build/linux` のファイル) | `mm4/mm4linux.json`。ルートが SD カードなら `mm4/mm4linux_sd.json`(後者はまだ試していない) |
| SD カード | `sdcard`。第 1 パーティションに `build/linux/sdcard_initrd/` のファイルを置く |
| どちらもないとき JTAG。`LitexSystem/` で `openocd -f openocd/nexys_jtag.cfg -f scripts/jtag_load.tcl -c shutdown`(1〜2 分) | `memory`。書いた後にボードや CPU をリセットするとイメージが壊れるので、BIOS の `crc` で確かめる |

| ファイル | 中身 |
|---|---|
| `cpu/mmrisc4/` | LiteX の CPU の定義(`core.py`)と BIOS の起動コード |
| `sim/run_sim.sh` | SoC と BIOS を Verilator で動かす |
| `software/boot/mmrisc4_nexys.dts` | Linux のデバイスツリー |
| `openocd/` | OpenOCD の設定(Pmod JA、IDCODE 0x46d6d001) |
