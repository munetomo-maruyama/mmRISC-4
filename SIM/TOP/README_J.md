# SIM/TOP: CPU_TOP のテスト

[English](README.md)

| ファイル | 中身 |
|---|---|
| `run_top.sh` | 下の 2 つのベンチを並べて流す(`ONLY=<ベンチ>` で片方だけ) |
| `tb_CPU_TOP.sv`、`dma_prog.S` | DMA ポートと D$: コアがダーティにした語の読み出し、ストローブで分けた書き込み、デバイス、SLVERR(13 項目) |
| `tb_CPU_RST.sv`、`rst_prog.S` | バスのアクセスの途中で CPU だけをリセットする。バスの相手はリセットされない。リセット後にプログラムが動き直し、書いた語をすべて読めれば合格(シード 3 つ × 30 回) |
| `mutate_top.py` | `CPU_TOP` へのバグ注入 |
| `AXI4_RAM.sv`、`AXIL_RAM.sv` | メモリのモデル |

結果は `Plan/P1_J.md` 8.34。
