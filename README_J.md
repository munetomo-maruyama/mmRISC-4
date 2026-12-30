# mmRISC-4

[English](README.md)

> **Claude Code による設計。** [mmRISC-2](https://github.com/munetomo-maruyama/mmRISC-2)、
> [mmRISC-3](https://github.com/munetomo-maruyama/mmRISC-3) と同様に、仕様書、RTL、検証、スクリプト、日英の文書は
> Anthropic の AI コーディングエージェント [Claude Code](https://claude.com/claude-code) が書く。作者は目標を決め、
> Claude Code が出した案から選び、Vivado と実機を動かす。

mmRISC-3 の後継。**スーパスカラ、アウトオブオーダの 64bit RISC-V CPU(RV64GC + V)** を SystemVerilog で自作する。今回は
**動作周波数**と**エッジ AI の推論**を狙って設計し、**Digilent Nexys Video(XC7A200T-1SBG484C)** で評価する。

mmRISC-3 は 9.13 CoreMark/MHz に達したが、50 MHz で、1 サイクルに多くの仕事をすることで得たもので、そのまま TSMC N2 に移しても
約 0.6 GHz と見積もられた。mmRISC-4 は 1 サイクルの仕事を約 1/3 にして、同じ論理が **2 nm 級のプロセスで約 2 GHz** に届くように
し、浮いた論理をベクトルと行列の演算に回す。

## 目標(P0 の終わりに凍結、2026-12-09)

| 項目 | mmRISC-3(実機) | **mmRISC-4(目標)** |
|---|---|---|
| ISA | RV64GC + B + Zicond | **RV64GC + B + V(RVV 1.0、VLEN 256)**、RVA23U64 を目指す。Zvqdotq(int8 内積、草案)と DSP のカスタム行列ユニット |
| 命令幅 | リネーム 4、6 発行 | **デコード / リネーム / コミット 3**、整数 5 発行 + FP + ベクトル |
| 1 段の論理 | LUT 13〜25 段 | **6 段以下(最大 8)** |
| FPGA のクロック | 50 MHz | **100 MHz**(当初 125、次に 115 MHz。2026-12-22 から、シリコンでの速さは ASAP7 で測る) |
| TSMC N2 での推定 | 約 0.6 GHz | **約 2 GHz** |
| CoreMark(`-O2`) | 8.409 /MHz、420 /秒 | **5.5 /MHz 以上、630 /秒以上**(凍結時のモデル: RTL 換算約 6.5 /MHz、約 750 /秒) |
| AI(int8) | — | ベクトル 32 MAC/サイクル、行列 256 MAC/サイクル |

## 現状

**P0(2026-12-06〜12-09、終了)**: ループの単体試作 6 個がすべて Vivado で 8.7 ns(115 MHz)を満たした。スケジューラ
127 MHz、レジスタファイル + バイパス + ALU 3 本 116.5 MHz、load-use 3 の D$ のロード経路 128 MHz、リネーム 137 MHz、
フェッチ 116.8 MHz、ベクトルのレーン 115.8 MHz で、3 命令幅のまま進む。レジスタファイル + バイパス + ALU のループが FPGA の
配線で決まるため、FPGA の目標は 125 MHz から 115 MHz にした(N2 の見積もりは変わらない)。仕様は `Doc/TARGET_SPEC_J.md` の
第 2 版として凍結(性能モデル: 6.80 CoreMark/MHz、RTL 換算約 6.5)。次は P1、スカラーの OoO コア(`Plan/P1_J.md`)。
タイミングの判定は Vivado、openXC7 は補助。

**P1(進行中、2026-12-27 現在)**: スカラーの OoO コアは整数、メモリ(D$ / I$ / L2)、特権(M / S / U)、仮想記憶(Sv39)、PMP、割り込みコントローラ、デバッグとトリガまで
RTL で動き、全命令を Spike とロックステップで照合している。**Linux もこのシミュレーションでシェルまで起動する**(`SIM/LINUX`、FP を使うユーザランド)。CoreMark は RTL で 5.60 /MHz、100 MHz のボードの Linux で 5.72 /MHz。OpenOCD からも JTAG で操作できる(シミュレーション)。
FPU(F、D、Zfh、Zfa)もコアに入り、riscv-arch-test を通る(`Plan/P1_J.md` 8.32、8.33)。FPU 付きで、Vivado の配置配線で 100 MHz を満たす(余裕は 0.108 ns、80.4k LUT、8.38)。SoC 全体でも Vivado で 100 MHz を満たす(余裕は 0.175 ns、91.0k LUT)。Nexys Video で BIOS が起動して DDR3 のメモリテストを通り、JTAG で OpenOCD がつながり、**Linux も起動した**(`Plan/P1_J.md` 8.34、8.35)。SD カードから 5 秒で起動し、TFTP からも起動する。Debian 13 も動く。メモリ、Ethernet、SD カードを同時に使う 120 分のストレス試験を誤りなしで通り、**P1 の関門を 100 MHz で通過した**(8.36)。

## 文書(dev ブランチ)

| ファイル | 内容 |
|---|---|
| `Doc/TARGET_SPEC_J.md` / `Doc/TARGET_SPEC.md` | 目標仕様(第 2 版、凍結): 周波数、ISA、マイクロアーキテクチャ、AI 拡張、資源、決定事項 |
| `Plan/P0_J.md` / `Plan/P0.md` | P0: 性能モデル、ループの試作、Vivado と openXC7 でのタイミング |
| `Plan/P1_J.md` / `Plan/P1.md` | P1 の計画: スカラーの OoO コア、ステップ S1〜S5 |
| `Plan/P2_J.md` / `Plan/P2.md` | P2 の計画: ベクトルユニット(RVV 1.0)、ステップ V1〜V7 |
| `ASAP7/README_J.md` / `ASAP7/README.md` | オープンな 7 nm PDK でのコアの合成と STA: 流れと結果 |
| `Doc/PROMPT_J.md` / `Doc/PROMPT.md` | 作者が Claude Code に入力したプロンプトと Claude Code の回答のすべて(日本語の原文と英訳) |

## ブランチ

- `main`: この概要のみ(のちにリリース版)
- `dev`: 開発

## ライセンス

Apache License 2.0([`LICENSE`](LICENSE) と [`NOTICE`](NOTICE) を参照)。
