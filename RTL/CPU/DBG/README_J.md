# RTL/CPU/DBG

[English](README.md)

mmRISC-4のDebug Moduleと、そこまでの経路(P1 S3.4、`Plan/P1_J.md` 8.28。RISC-V Debug Specification 1.0)。4つのブロックは
mmRISC-2 Rev.02のもので、mmRISC-3経由で持ってきた。回路は**変えていない**(`DBG_DM`の宣言を1つ、使う前に移した。
yosysのため)。違うのはラッパーだけ。

```
DBG_TOP
├─ DBG_CJTAG   cJTAG(IEEE 1149.7 OScan1)かJTAG: TAPのピン
├─ DBG_DTM     TAP: IDCODE、dtmcs、dmi、BYPASS [TCK]
├─ DBG_CDC     TCKからシステムクロックへ(DBG_SYNC、DBG_RST_SYNC。4相ハンドシェイク)
└─ DBG_DM      Debug Moduleのレジスタ、抽象コマンド(Access Register、Access Memory)、SBA、
               認証、haltsum0、resethaltreq、hartreset、ndmreset [clk]
               -> ハート: M4_CPUのhart_*、reg_*(M4_SYS、M4_DBG)、bm_*(M4_DBM)
```

| ブロック | 何か |
|---|---|
| `DBG_CJTAG` | cJTAGのOScan1の受信。JTAGは素通し(`cjtag_en` 0) |
| `DBG_DTM` | JTAGのTAPとDTMのレジスタ。DMIのアクセスをCDCへ |
| `DBG_CDC` | 同期化、リセットの同期化、TCKとシステムクロックの間のDMIのハンドシェイク |
| `DBG_DM` | Debug Module: ハート1つ、datacount 4、プログラムバッファなし、abstractauto、Access Register、Access MemoryとSBA(40ビットの物理アドレス、8〜64ビット)、認証 |
| `DBG_TOP` | 4つをつなぐ。リセット: `rst_dbg_n`(デバッグロジックの)、`jtag_trst_n`(TAPの)、`rst_n`(システムの。ndmresetとhartresetと合わせてM4_CPUの`rst_bus_n`になる)。mmRISC-3のものから、止まりの記録器のポートを除いた。IDCODE 0x46d6d001 |

ハートの側はコアにある: `RTL/CPU/M4/M4_SYS`(停止、ステップ、EBREAK、トリガ)、`M4_DBG`(整数とFPのレジスタ、再開)、
`M4_DBM`(メモリ)。

- **リセットはライトバックのキャッシュを空にする**(D$、L2)。プログラムは`reset halt`の後にロードする、前ではなく。
- テスト: `SIM/OCD`(OpenOCDをremote_bitbangで)。ハートの側は`SIM/M4_CORE/dbg`でロックステップで(`tb_core -dbg`)。
