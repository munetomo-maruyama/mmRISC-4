# SIM/STRESS: メモリアクセスと DMA を同時に受ける CPU_TOP

[English](README.md)

mmRISC-3 の `SIM/STRESS` を mmRISC-4 の `CPU_TOP` に合わせたもの(P1 の S5)。自分のメモリアクセスを自分で確かめるプログラムを動かし、同時に DMA ポートで読み書きする。

| 部分 | 中身 |
|---|---|
| `MEM_LAT.sv` | 0x8000_0000 の 8 MB のメモリ。遅延はランダムで、ボードの DDR3 に近い |
| `stress_prog.c`(`PROG=m`) | M-mode。キャッシュより大きい領域、アトミック、`cbo.zero`、FP の保存と復元、キャッシュしない読み出し、ポインタたどり、大きなコード、タイマー割り込み |
| `vm.c`(`PROG=vm`) | 同じものを Sv39 の S-mode で。別名のページからも読む |
| `walk.c`、`walk.S`(`PROG=walk`) | 取り消されるページウォーク(mmRISC-3 がボードで止まった原因) |
| DMA(`tb_STRESS.sv`) | 領域 A を読み、領域 B と C に書き、読み戻して確認する |

次のときに FAIL になる: プログラムか DMA が誤った値を見た、進みが `+hang` サイクル止まった、3,000 サイクル 1 命令もコミットしなかった。

```bash
SEEDS="1 2 3 4" PROG=vm ./run_stress.sh +cycles=3000000
```

`TICKS=40` で割り込みの間隔を縮める。`+dma=0` で DMA を止める。結果は `Plan/P1_J.md` 8.34。
