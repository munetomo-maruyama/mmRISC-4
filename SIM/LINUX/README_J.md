# SIM/LINUX: ベンチで Linux(P1 S3.5、S4.3)

[English](README.md)

`SIM/M4_CORE` の `tb_core`(`M4_CPU`)で、Spike と 1 命令ごとに照合しながら Linux をシェルまで起動し、いくつかのコマンドを実行して電源を切る。mmRISC-3 の `SIM/LINUX` が元。結果は `results.txt`、経緯は `Plan/P1_J.md` 8.29、I$ を 64 KB にしてからは 8.30、FP を使うユーザランドは 8.33。

## イメージ

`./build.sh` が `work/linux.elf` を作る。ベンチと Spike が、テストと同じように読み込む 1 つの ELF。

| アドレス | 中身 | 出所 |
|---|---|---|
| 0x8000_0000 | OpenSBI の `fw_jump`、`bench.dts` を内蔵 | mmRISC-2 の OpenSBI(3593a5f)とそのパッチ |
| 0x8020_0000 | カーネル | mmRISC-2 のもの(litex-hub/linux 7.2.0-rc2)とそのボードの設定に、SBI コンソールを足したもの |
| 0x8200_0000 | initramfs | BusyBox 1.36.1、FP のテスト `overlay/fpt.c`、`overlay/` |
| 0x8240_0000 | Linux へのデバイスツリー | OpenSBI が内蔵のものをコピーする |

- **FP を使うユーザランド**(S4.3 から。それまでは `rv64imac` / `lp64`): BusyBox と `fpt` を `rv64gc` / `lp64d` で静的に作る。`fpt` は、プロセスの切り替え(システムコールとタイマ)、`fork`、シグナルをまたいだ FP レジスタと `fcsr`、数学ライブラリ、丸めとフラグ、境界をまたぐ FP のアクセス、半精度を調べる。`run_linux.sh` は `FPT PASS` を求める。
- **カーネル**は S3.5 と同じ(`CONFIG_FPU`)。デバイスツリーに F、D、Zfh、Zfa を加えた。OpenSBI は `rv64gc` で作る(境界をまたぐ FP のロードとストアを代行する)。
- `bench.dts` は、PMP の粒度 4 KB、`mtime` の 100 MHz(毎サイクル 1 進む)が mmRISC-3 と違う。HZ は 100 なので、ティックは 100 万サイクルごと。
- コンソールは HTIF(`tohost`)。OpenSBI の SBI コンソールを通る。
- 最後の `poweroff` は HTIF の終了になる。ベンチは終了コードとコンソールの出力を Spike と比べる。

リポジトリの外に、mmRISC-2 のリポジトリ(カーネルと OpenSBI のソース)、BusyBox のソース、ビルド用のディレクトリ(`~/mmrisc4_linux`)が要る。場所は `build.sh` の先頭の変数で変えられる。

## 実行

```bash
./build.sh
./run_linux.sh
```

`run_linux.sh` は、メモリの遅れ、乱数の seed、L2 の大きさが違う 3 通りを同時に流す。1 通りだけのときは次のとおり(毎秒 5 万サイクルほど)。

```bash
../M4_CORE/obj/cpu/VM4_CPU +verilator+rand+reset+2 -v -console -progress 5000000 -hang 3000000 -max 1000000000 work/linux.elf
```

- `-console`: コンソールの文字を、出たときに表示する。
- `-progress n`: n サイクルごとに 1 行。
- `-hang`: WFI で次のティックを待てる長さにする。

Spike だけなら 1 分もかからない。`./run_linux.sh spike`。
