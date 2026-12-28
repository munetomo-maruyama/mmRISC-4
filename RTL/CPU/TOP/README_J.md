# RTL/CPU/TOP

[English](README.md)

SoC に入れる 1 つのブロックとしての mmRISC-4(P1 の S5、`Plan/P1_J.md` 8.34)。mmRISC-3 の `CPU_TOP` とポートは同じ。LiteX のラッパーは `LitexSystem/cpu/mmrisc4`。

| 部分 | 中身 |
|---|---|
| `DBG_TOP`(`RTL/CPU/DBG`) | JTAG / cJTAG、DTM、DM |
| `M4_CPU`(`RTL/CPU/M4`) | コア、I$、D$、L2、CLINT、PLIC。リセットが解けると `RESET_VECTOR` から始まる |
| DMA ポートと調停 | SoC の DMA(AXI4-Lite スレーブ)と DM のメモリアクセスを、`M4_CPU` の `bm_*` ポートへ 1 つずつ渡す |
| バスの変換 | L2 のメモリポートを AXI4 マスタに、キャッシュしないポート(`u_*`)を AXI4-Lite マスタにする |
| リセットの後始末 | 途中で切れたバスのアクセスを最後まで片づける(下記) |

**SoC 側の条件**
- コアは 0x8000_0000 以上からだけフェッチする。ブート ROM もそこに置く。
- L2 にはエラーの入力がない。何もない番地にも SoC がすぐに答えること(コアは投機的に読む)。

**DMA ポート**: アクセスは D$ を通るので、コアと一貫している。読み出しは 8 バイト 1 回。書き込みはストローブに合わせて 8、4、2、1 バイトに分ける。4 GB 以上は SLVERR。転送の終わりを知った後に読むデータは、`fence`(I を含むもの)かトラップの後で読む。

**CPU だけのリセット**(nSRST、デバッガの ndmreset): SoC 側はリセットされないので、途中だったアクセスの残りが次のアクセスとずれる。`CPU_TOP` は、読み出しの残りを捨て、書き込みの残りをストローブなしで送り、答えを受け取り終えてから次のアクセスを出す。

**テスト**: `SIM/TOP`(DMA ポート、アクセス中のリセット)、`SIM/OCD/run_ocd.sh top`(OpenOCD)、`SIM/STRESS`(メモリと DMA の負荷)、`LitexSystem/sim`(LiteX の BIOS)。

**パラメータ**: `L2_SIZE`、`CLINT_TICK_DIV`(mtime を 1 進めるサイクル数、既定 1)、`RESET_VECTOR`(既定 0xc000_0000)。
