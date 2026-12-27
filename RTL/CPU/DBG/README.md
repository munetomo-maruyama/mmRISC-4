# RTL/CPU/DBG

[日本語](README_J.md)

The Debug Module of mmRISC-4 and what leads to it (P1 S3.4, `Plan/P1.md` 8.28; RISC-V Debug Specification 1.0). The four
blocks are mmRISC-2 Rev.02's, taken by way of mmRISC-3 with their logic **unchanged** (in `DBG_DM` one declaration
is moved before its first use, for yosys); only the wrapper differs.

```
DBG_TOP
├─ DBG_CJTAG   cJTAG (IEEE 1149.7 OScan1) or JTAG: the TAP's pins
├─ DBG_DTM     the TAP: IDCODE, dtmcs, dmi, BYPASS [TCK]
├─ DBG_CDC     TCK to the system clock (DBG_SYNC, DBG_RST_SYNC; a 4-phase handshake)
└─ DBG_DM      the Debug Module's registers, abstract commands (Access Register, Access Memory), SBA,
               authentication, haltsum0, resethaltreq, hartreset, ndmreset [clk]
               -> the hart: M4_CPU's hart_*, reg_* (M4_SYS, M4_DBG), bm_* (M4_DBM)
```

| Block | What it is |
|---|---|
| `DBG_CJTAG` | cJTAG's OScan1 receiver; JTAG passes through (`cjtag_en` 0) |
| `DBG_DTM` | The JTAG TAP and the DTM's registers; a DMI access to the CDC |
| `DBG_CDC` | The synchronizers, the reset synchronizers, the DMI's handshake between TCK and the system clock |
| `DBG_DM` | The Debug Module: 1 hart, datacount 4, no program buffer, abstractauto, Access Register, Access Memory and SBA (40-bit physical addresses, 8 to 64 bits), authentication |
| `DBG_TOP` | The four wired together, with the resets: `rst_dbg_n` (the debug logic's), `jtag_trst_n` (the TAP's), `rst_n` (the system's; with ndmreset and hartreset it makes `rst_bus_n`, M4_CPU's). As mmRISC-3's without its stall recorder's port. IDCODE 0x46d6d001 |

The hart's side is in the core: `RTL/CPU/M4/M4_SYS` (halts, steps, EBREAK, triggers), `M4_DBG` (integer and FP registers, the resume),
`M4_DBM` (memory).

- **A reset empties the write-back caches** (the D$, the L2). Load a program after `reset halt`, not before.
- Tests: `SIM/OCD` (OpenOCD by remote_bitbang); the hart's side in lock-step in `SIM/M4_CORE/dbg` (`tb_core -dbg`).
