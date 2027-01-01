`timescale 1ns/1ps
//---------------------------------------------------------------------------
// M4_CORE : mmRISC-4's core (P1 step S1, Plan/P1_J.md 3)
//
// S1.1, the skeleton with ALU µops only:
//
//   M4_FETCH   F1 .. F4 (the I$ and ITLB refilled from outside: the bench's
//              model, as in M4_FETCH's unit bench; the predictors not trained)
//   M4_DECODE  FTQ, D1, D2, R1
//   M4_RENAME  R1, R2, DS; the decoded fields ride along as its payload (dsp_t)
//   dispatch   the group in DS taken whole when the ROB has room for 3 and
//              each queue it goes to has room (S1: slot k -> ALU queue k; since
//              S2.4 the emptiest queues first, steer)
//   M4_ROB     64 entries, commit 3
//   M4_SCHED   3 ALU queues of 8 (the memory queue from S2.1 on); the payload of
//              an entry kept here, written at dispatch, read at the grant
//   issue      the grant's payload registered: M4_EXU's RF stage inputs
//   M4_EXU     RF, EX, r_ex; the ROB's completion at r_ex (a µop's own valid
//              and ROB index carried beside it: r_v is a write only)
//
// S1.2, branches and the redirect: a branch, jal or jalr goes to its slot's
// ALU queue like any µop (the decoder puts at most one checkpoint, a branch or
// a jalr, in a group, and every ALU port compares: M4_EXU's NBR = 3).
//   - jal / jalr write their link (pc + length) through M4_EXU's rf_link; a
//     jalr's target is the ALU's sum (rs1 + offset, br_s) at EX + 1
//   - at dispatch the payload takes bx: a branch's other way (pc + length if
//     predicted taken, else pc + offset), a jalr's predicted next pc (its
//     block's next from the FTQ, rq_*, if it ended a taken block, else pc +
//     length). A jal is never resolved (predecode's target is right)
//   - resolved at EX + 1 (r_ex): a branch mispredicted when its outcome is not
//     pt, the target then bx; a jalr when its target is not bx. Registered,
//     then the ROB's completion (every µop completes a cycle after r_ex)
//   - the ROB's restore (a register) goes to fetch (be_redirect), decode (rd_v)
//     and renaming, and flushes the queues' entries younger than the branch
//     (against the tail before the restore: the head may have passed it)
//
// S1.2b, the predictors' training and recovery:
//   - a table by ROB index (one write: at most one branch / jalr a group) keeps
//     a branch's link (pc + length), FTQ block, kind and prediction; its
//     target table takes the predicted target at dispatch, the right one at
//     a restore (a restoring jalr)
//   - at a restore, fetch gets the history before the branch's block (the
//     FTQ's rs_hist) and the branch's outcome, and the RAS before the block
//     (rs_rptr / rtop / rsec) with the jalr's push (a call) or pop (a return)
//   - at commit (the ROB's cmt_ck / cmt_mp), the branches and the indirect
//     jumps (not returns) go into a queue of 8 (3 a cycle; dropped when it is
//     full; read at commit, registered), one a cycle out to the training: TAGE's entries the block was
//     predicted from updated, the BTB written for an indirect jump (S2.4:
//     M4_TRAIN, a block at a time, from its own copy of the tables; the FTQ's
//     release waits only until the block's history is read)
// The ALU ops are M4_ALU's (add / sub / slt(u) / logic / Zba / shifts by an
// immediate / bexti / sext / zext.h / czero).
//
// S1.3, the x0 port (M4_X0 behind ALU 0): the slow ALU (register shifts,
// slli.uw, rotations, min / max, clz / ctz / cpop, rev8, orc.b, bset / bclr /
// binv, bext), mul / mulw (pipelined), and M4_MDU (mulh*, div*, rem*, clmul*)
//   - dispatch: an x0 µop goes to queue 0 (D1 never puts x0 µops in both slots
//     1 and 2: at most 2 a queue; S2.4: 2 x0 µops in any slots); the slow ALU and mul wake at latency 4,
//     M4_MDU's µops from outside (d_lat 0, xw_*), one after the other (d_ser)
//   - issue: through ALU 0's RF and EX writing nothing there (rf_wr 0, no
//     completion of its own); M4_X0 takes its operands after EX's mux
//   - the result on ALU 0's write port (x0_*), queue 0's µops that write in
//     EX held back from that grant (b0); the completion on the ROB's port 3,
//     two cycles after the data as ALU 0's
//   - the kill: an x0 µop younger than a restoring branch (or any at a
//     flush) is dropped in RF / EX here, then in M4_X0, up to its write
//
// S2.1, loads and stores (M4_LDP, LU 3), the memory queue, a store queue:
//   - dispatch: loads and stores (integer) to the memory queue (D1: at most 2
//     a group); conservative order (M4_SCHED's MCONS): a load waits for the
//     grants of every older store, a store at latency 1. A store takes a
//     store queue entry (SQ, 16, a ring: head, committed, tail) at dispatch,
//     a load the tail as it is (sqt: its first younger store); a group's 2
//     stores the next 2 (M4_LDP's sqa / sqa2)
//   - a store: one µop, its base and data on M4_EXU's ports 7 and 8 (RF,
//     EX: address and data in EX), into the SQ at EX + 1 (M4_LDP's sqw and
//     the core's copy), completed at EX + 2 (the ROB's port 5). S2.4: granted on
//     its address alone if its data is not there yet, and again for the data
//   - a load: its base on port 6 in EX (M4_LDP's EXB), the rest from RF; the
//     older stores (i_sqold) from the ring [head, sqt); its result 5 cycles
//     after the grant (o_*: KD 5, LLAT 3, SHADOW 3), announced from M2 (ld_nv),
//     on M4_EXU's load write port, completed a cycle later (port 4)
//   - not a hit (a miss, or o_late: an older store overlaps; S2.4: its data,
//     if it covers the load, is written a cycle later, else the load replays): the scheduler's take-back (k_v): the grants of
//     that cycle and the 2 before are squashed in the datapath (the issue
//     registers, RF -> EX, EX -> r_ex of every port, M4_X0's capture, the
//     load pipe's EX, the store pipe) and the load waits (blk) for a release:
//     a refill done or a store drained, 6 cycles late (a load that looked
//     before the change is blocked by then)
//   - a miss: a ring of 8 lines (S2.1 to S2.3: one register), dm_*; the D$ is
//     refilled from outside (M4_LDP's cw / tw ports), dm_done frees the oldest, its
//     loads released by its place in the ring; a stream's next 2 lines as well
//   - commit: the ROB's cmt_st_n moves the committed pointer; the oldest
//     committed store drains (dr_*; S2.2: taken by dr_take, written into the
//     D$ in the cycle of dr_done, in order) and is freed a cycle after
//     dr_done (a load's D$ read then sees the write)
//   - a restore frees the SQ entries younger than the branch (by ROB index,
//     M4_LDP's sqf), a flush every uncommitted one; the loads and stores in
//     the pipes younger than it are dropped at every stage
//   - in M mode the physical address is the virtual (S3.3: so it is with satp's mode 0, but through
//     the TLBs, as M mode's while an entry of PMP is locked)
//
// S2.3, atomics, fences, uncached accesses (M4_SER):
//   - a serial µop (an atomic, cbo.zero, fence, fence.i) is alone in its group
//     and nothing is dispatched after it until it is done (ser_b, in sq_ok). An
//     atomic goes through the memory queue and the store pipe for its operands,
//     into M4_SER instead of the SQ; a fence goes straight there
//   - its result comes through the load pipe (M4_LDP's in_*), fence.i's
//     completion on ALU 0's port as a mispredicted jump to the next pc: the
//     restore drops what was fetched behind it (so it takes a checkpoint)
//   - an uncached load is a miss (the D$ never holds its line) that asks M4_SER,
//     not the miss register; an uncached store drains as any (M4_DMISS)
//
// S3.2, Sv39 (M4_MMU: the L2 TLB and the walker, in M4_CPU):
//   - registers say how the data side and the fetch are translated (d_tr, d_um; f_tr, f_um):
//     they change only by a system µop or a trap, with nothing in the pipes
//   - a load looks its page up in M1. Not in the DTLB: taken back as a miss is, and da_* asks
//     M4_MMU, one page at a time; every answer releases the waiting loads (rl), so
//     one whose question was dropped asks again. Questions of look-ups made before the answer was
//     written (da_w) are dropped too: no page is ever twice in the DTLB
//   - a store looks its page up at EX + 1 (sw_*); at EX + 2 (sc_*) the page goes into the SQ and
//     the store completes. Not in the DTLB: a store with its data waits in the SQ (sqw), and is
//     looked up again (rt_*) through the store pipe when that has no store, after each answer,
//     until its page is there; an atomic the same way from M4_SER (tw_v)
//   - a fault is an exception at completion (4 / 5 / 13, 6 / 7 / 15; misaligned first, as Spike),
//     its address kept for mtval with the misaligned ones'; of a fetch, at decode (u.ff: 1 / 12)
//   - sfence.vma and a write of satp empty all three TLBs (x_tlb), then fetch starts again
//
// S3.3, PMP and the memory map (M4_MMU, M4_SYS's M4_PMP):
//   - PMP's grain is a page: its answer is made with a TLB entry and kept there. What it applies
//     to goes through the TLBs: S and U mode always (with satp's mode 0 the page is the address's:
//     M4_MMU), M mode while an entry is locked. M mode otherwise as before, without a TLB
//   - the L1 TLBs hold either M mode's pages or the others' (d_hm, f_hm); when the one is needed and
//     the other there, they are emptied (tlb_cx: M4_MMU's L2 TLB, never M mode's, keeps its own)
//   - without translation an address from 4 GB on is an access fault (l1_nc, sw_nc; M4_FETCH), as is a
//     fetch, or an atomic, outside the cacheable memory
//
// P2 V2, vector loads and stores (M4_VAG, M4_VLSU, in M4_VFE; the order with the scalar ones is in M4_VLSU's head):
//   - a page that M4_VAG does not have is looked up through the store pipe as a store that waits (rt_vt)
//   - the drain stops (dr_hold) at the first store younger than an unfinished vector load or store
//   - a load carries the tail of M4_VLSU's table (vmt). In M2 an older vector store in its way (v_cf) turns it
//     back as a miss, with nothing asked; v_rel is one more release
//
// S3.4, the triggers and debug (M4_SYS, M4_DBG):
//   - an execute trigger is compared with the group's pcs as it enters DS (d_xt): an exception at
//     dispatch; a load's in M1, a store's at EX + 1, an atomic's in M4_SER: at their completion, before
//     the misaligned and the page's. The causes 24 .. 27 are the ROB's and M4_SYS's alone
//   - a halt is taken before the ROB's head as an interrupt is; in a step the ROB stops by itself
//     (rob_stop) after one commit or trap, and the next head is taken at once
//   - halted, fetch is held by v_v; M4_DBG's instructions run from DBG_PC with nothing else there, and
//     are not traced
//
// S4.2, floating point (M4_FPC: the FP queue, registers and units; Plan/P1_J.md 8.32):
//   - renaming by a second M4_RENAME (FP: 64 registers, 3 sources) in step with the integer one; the
//     ROB keeps one destination a µop, of either (disp_fp)
//   - dispatch: an FP µop into M4_FPC's queue, a group's to different banks (fst_q, as st_q). One from or
//     to an integer register also into ALU queue 0, as an x0 µop does (dsp_t.fk; iqp_t.fk): FK_IF's
//     half there reads the operand and gives it to M4_FPC in EX + 1 (if_*); FK_FI's waits there for the value
//     (M4_SCHED's d_fw), then writes it as a jump writes its link
//   - an FP load is a load whose tag says so (ltag_t.fs): not written into the integer registers, but,
//     boxed, a cycle later into M4_FPC's (fl_*). An FP store goes on its address; its data come
//     through M4_FPC (sd_*), for its second grant (d_fw again)
//   - the flags and FS: at commit, from M4_FPC (ff_*); decode takes frm and FS from M4_SYS's registers,
//     whose writes fetch again what is behind them
//
// The commit-trace port (`ifdef M4_TRACE, simulation only: SIM/M4_CORE's
// TraceSlot): the ROB's commits a cycle after its cmt_* (the value written
// from a shadow of the register file, written as M4_EXU writes it).
//---------------------------------------------------------------------------
module M4_CORE
    import M4_PKG::*;
#(
    parameter logic [VA-1:1] RESET_PC = 38'h4000_0000,    // 0x8000_0000
    parameter int            NVL      = 2                 // the vector unit's lanes (P2 V1.3; 0: no vectors)
)(
    input  logic               clk,
    input  logic               rst_n,

    // ---- I$ / ITLB misses, refilled from outside (M4_FETCH's ports)
    output logic               miss_v,
    output logic               miss_tlb,
    output logic [VA-1:1]      miss_pc,
    output logic [39:12]       miss_ppn,
    input  logic               miss_done,
    input  logic               icf_v,         // (M4_FETCH's rf_*)
    input  logic [1:0]         icf_way,
    input  logic [7+IXB:0]     icf_addr,
    input  logic [127:0]       icf_d,
    input  logic               rt_v,
    input  logic [1:0]         rt_way,
    input  logic               rt_all,
    input  logic [5+IXB:0]     rt_idx,
    input  logic [28:0]        rt_d,
    input  logic               tl_v,
    input  logic [4:0]         tl_idx,
    input  logic [62:0]        tl_d,

    // ---- Sv39 (P1 S3.2: M4_MMU): the tables' root, the TLBs emptied, the DTLB's question
    output logic               satp_sv,       // its mode is Sv39
    output logic [43:0]        satp_ppn,
    output logic               tlb_fl,
    output logic               tlb_fk,        // ... but not the L2 TLB
    output logic               d_hm,          // the DTLB, the ITLB hold M mode's pages
    output logic               f_hm,
    input  logic [39:12]       pm_pg,         // PMP about a page (S3.3: M4_SYS)
    input  logic               pm_m,
    output logic [2:0]         pm_deny,
    output logic               da_v,          // until da_done
    output logic [VA-1:12]     da_vpn,
    input  logic               da_done,
    input  logic [39:12]       da_ppn,
    input  logic [6:0]         da_perm,

    // ---- the D$ (P1 S2.1): a load's miss, refilled from outside (M4_LDP's
    //      cw / tw ports); the committed stores drained (S2.2: M4_DMISS)
    output logic               dm_v,          // a miss: the line, until dm_done
    output logic [39:6]        dm_pa,
    input  logic               dm_take,       // asked for (the next one may show)
    input  logic               dm_done,       // one (in order) is there
    input  logic               dm_soon,       // one will be in 3 cycles at the earliest: the waiting loads try
    input  logic               dcw_v,         // a word of a way (refill, a drained store)
    input  logic [2:0]         dcw_way,
    input  logic [8:0]         dcw_addr,
    input  logic [7:0]         dcw_be,
    input  logic [63:0]        dcw_data,
    input  logic               dtw_v,         // a tag
    input  logic               dtw_valid,
    input  logic [2:0]         dtw_way,
    input  logic [5:0]         dtw_set,
    input  logic [27:0]        dtw_ppn,
    output logic               dr_v,          // the oldest committed store not yet taken
    output logic [39:3]        dr_pa,
    output logic [7:0]         dr_be,
    output logic [63:0]        dr_data,
    input  logic               dr_take,       // taken
    input  logic               dr_done,       // one taken (in order) is written: its D$ word in this cycle

    // ---- the serial µops (P1 S2.3, M4_SER): the atomics (M4_DMISS); fence.i: the D$
    //      written back, the I$ emptied (M4_IMISS); the uncached loads (M4_UC)
    output logic               at_v,
    output logic [3:0]         at_op,
    output logic               at_w,
    output logic [39:3]        at_pa,
    output logic [7:0]         at_be,
    output logic [63:0]        at_data,
    input  logic               at_done,
    input  logic [63:0]        at_q,
    output logic               cl_v,
    input  logic               cl_done,
    output logic               iv_v,
    input  logic               iv_done,
    output logic               ul_v,
    output logic [39:0]        ul_pa,
    output logic [1:0]         ul_size,
    input  logic               ul_done,
    input  logic [63:0]        ul_data,

    // ---- the vector unit's loads and stores (P2 V2: M4_VLSU): the D$ looked up (M4_DMISS), the L2
    output logic               pb_v,
    output logic [39:6]        pb_line,
    output logic               pb_st,
    input  logic               pb_rdy,
    input  logic               pb_done,
    input  logic               rd_v,          // M4_DMISS's read of a line; it may go to the L2
    input  logic [39:6]        rd_line,
    output logic               d_ok,
    output logic               vq_v,          // (M4_L2's v_v)
    output logic               v_we,
    output logic [39:6]        v_line,
    output logic [1:0]         v_b0,
    output logic [1:0]         v_b1,
    output logic               v_full,
    input  logic               v_rdy,
    input  logic               v_wpop,
    output logic [127:0]       v_wd,
    output logic [15:0]        v_wbe,
    input  logic               rv_v,
    input  logic [127:0]       rv_d,

    // ---- interrupts, the time (P1 S3.1: M4_SYS)
    input  logic               irq_m_soft,
    input  logic               irq_m_timer,
    input  logic               irq_m_ext,
    input  logic               irq_s_ext,
    input  logic [63:0]        mtime,
    input  logic [6:0]         ev_mem,        // the memory system's events (M4_PMU)

    // ---- debug (P1 S3.4: M4_DBG, M4_SYS): the Debug Module's, the instruction to run (M4_IMISS)
    input  logic               hart_haltreq,
    input  logic               hart_resethaltreq,
    input  logic               hart_resumereq,
    output logic               hart_halted,
    output logic               hart_running,
    output logic               hart_resumed,
    input  logic               reg_req,
    input  logic               reg_wr,
    input  logic [15:0]        reg_regno,
    input  logic               reg_size64,
    input  logic [63:0]        reg_wdata,
    output logic               reg_ack,
    output logic [63:0]        reg_rdata,
    output logic               reg_err,
    input  logic               dbg_mem_wr,    // the debugger wrote memory (M4_DBM)
    output logic               dbg_m,         // debug mode
    output logic [2:0][31:0]   dbg_i,

    // ---- observation (registers of M4_ROB and M4_EXU): the commits and the
    //      values written; nothing else leaves the core before S2's memory, so
    //      the OOC harness (XC7_CORE) takes them to keep the back end
    output logic [2:0]         obs_cmt_v,
    output logic [2:0][VA-1:1] obs_cmt_pc,
    output logic [2:0]         obs_wb_v,
    output logic [2:0][63:0]   obs_wb_d
`ifdef M4_TRACE
    ,
    input  logic [39:6]        sim_uc_line,   // the bench's tohost: not cached
    // ---- the commit-trace port (3 slots, program order, a prefix)
    output logic [2:0]         tr_v,
    output logic [2:0][63:0]   tr_pc,
    output logic [2:0][31:0]   tr_insn,
    output logic [2:0]         tr_trap,
    output logic [2:0][63:0]   tr_cause,
    output logic [2:0]         tr_wr,
    output logic [2:0]         tr_fp,         // ... an FP register
    output logic [2:0][4:0]    tr_rd,
    output logic [2:0][63:0]   tr_val,
    output logic [2:0]         tr_st,         // a store: its address, data (low bytes), size
    output logic [2:0][63:0]   tr_st_addr,
    output logic [2:0][63:0]   tr_st_data,
    output logic [2:0][1:0]    tr_st_size,
    output logic               tr_kv,         // a take-back (a load not a hit)
    output logic               tr_dmiss,      // a miss requested
    output logic               tr_restore,    // a misprediction's restore (counted by the bench)
    output logic               tr_train,      // a training (TAGE or the BTB)
    output logic [1:0]         tr_tdrop,      // branches not trained (the queue full)
    output logic               tr_xcap,       // an x0 µop into M4_X0
    output logic               tr_xmdu,       // ... into M4_MDU
    output logic [2:0]         tr_xkill,      // x0 µops dropped (a restore or flush)
    output logic               tr_xwait,      // M4_MDU's write held back by a fixed-latency µop
    output logic               tr_vv,         // the vector registers after the tr_vn-th vector instruction (P2 V1.3): taken
    output logic [31:0]        tr_vn,         // when the vector unit is empty after some
    output logic [31:0][255:0] tr_vrf
`endif
);
    localparam bit VEC = NVL != 0;
    localparam int W = 3, HL = THL, NF = 32, FW = 5, TAGW = 8, FTW = 6, NCK = 16, CW = 4;
    localparam int NROB = 64, RW = 6, NCMP = 8 + int'(VEC), NBR = 3;
    localparam int PAW = 40, SQN = 16, SQW = 5;      // the store queue (a ring: SQW-bit pointers)
    localparam int KD = 5, LLAT = 3, SHADOW = 3;     // M4_LDP's LU 3: hit / miss known 5 cycles after the grant
    localparam int NQA = 3, EA = 8, EM = 12, NS = NQA*EA + EM, IDXW = $clog2(NS), NP = NQA + 2, QW = $clog2(NQA + 1);
    localparam int NA = 3;
    localparam int LX = 4;                          // the x0 port's fixed latency (M4_X0)

    //-----------------------------------------------------------------------
    // fetch
    //-----------------------------------------------------------------------
    logic               f_v, f_hin, f_taken, f_ovr, fq_ok;
    logic [VA-1:1]      f_pc, f_next;
    logic [127:0]       f_data;
    logic [7:0]         f_st;
    logic [HL-1:0]      f_hist;
    logic [3:0]         f_rptr;
    logic [VA-1:1]      f_rtop, f_rsec;
    // the recovery (from the restore's registers) and the training's writes (registers)
    logic [HL-1:0]      be_hist;
    logic [3:0]         be_ras_ptr;
    logic [VA-1:1]      be_ras_top;
    logic [TNT:0]       tw_v;
    logic [TNT:0][9:0]  tw_idx;
    logic [TNT:0][TEW-1:0] tw_d;
    logic               bw_v;
    logic [8:0]         bw_idx;
    logic [51:0]        bw_d;

    // the back end's redirect (registers): a restore or a flush
    logic               restore, flush, trap, redir;       // redir: restore or flush, for fetch
    logic [RW-1:0]      restore_rob;
    logic [CW-1:0]      restore_ck;
    logic [FW-1:0]      restore_ftq;
    logic [VA-1:1]      restore_pc;
    logic [4:0]         trap_cause;
    logic [VA-1:1]      trap_pc;
    logic               v_v;                      // M4_SYS: the trap's vector
    logic [VA-1:1]      v_pc;
    logic [1:0]         priv;
    logic               irq_h, rob_stop, stp;     // ... it is a halt; a step
    logic [3:0]         tg_x, tg_l, tg_s;         // the triggers on for execute, load, store
    logic [3:0][63:0]   tg_a;
    logic               irq_t;                    // an interrupt taken before the ROB's head (below)
    logic               f_tr, f_um;               // Sv39: the fetch is translated, in U mode
    logic [1:0]         f_flt;

    M4_FETCH #(.HL(HL), .RESET_PC(RESET_PC)) u_fetch (
        .clk(clk), .rst_n(rst_n),
        // (a trap: what is fetched is dropped at flush, the vector comes 2 cycles later; until then
        // fetch runs at the last one, and nothing of that gets to decode: F1 .. F4 and out)
        .dbg(dbg_m), .be_redirect(redir || v_v), .be_pc(restore ? restore_pc : v_pc),
        .be_hist(be_hist), .be_ras_ptr(be_ras_ptr), .be_ras_top(be_ras_top), .fq_ok(fq_ok),
        .out_v(f_v), .out_pc(f_pc), .out_data(f_data), .out_st(f_st), .out_hin(f_hin), /* verilator lint_off PINCONNECTEMPTY */ .out_end(), /* verilator lint_on PINCONNECTEMPTY */
        .out_taken(f_taken), .out_next(f_next), .out_hist(f_hist), .out_ovr(f_ovr),
        .out_rptr(f_rptr), .out_rtop(f_rtop), .out_rsec(f_rsec),
        .miss_v(miss_v), .miss_tlb(miss_tlb), .miss_pc(miss_pc), .miss_ppn(miss_ppn), .miss_done(miss_done), .out_flt(f_flt),
        .tr(f_tr), .um(f_um), .tl_fl(tlb_fl),
        .tw_v(tw_v), .tw_idx(tw_idx), .tw_d(tw_d), .bw_v(bw_v), .bw_idx(bw_idx), .bw_d(bw_d),
        .rf_v(icf_v), .rf_way(icf_way), .rf_addr(icf_addr), .rf_d(icf_d),
        .rt_v(rt_v), .rt_way(rt_way), .rt_all(rt_all), .rt_idx(rt_idx), .rt_d(rt_d),
        .tl_v(tl_v), .tl_idx(tl_idx), .tl_d(tl_d)
    );

    logic               fs_off, vs_off;           // the FP state, the vector state (M4_SYS)
    logic [2:0]         frm;

    //-----------------------------------------------------------------------
    // decode
    //-----------------------------------------------------------------------
    logic [W-1:0]       r1_v;
    uop_t [W-1:0]       r1_u;
    logic [1:0]         in_n;
    logic               in_adv, in_adv_d;
    logic [1:0]         rel_n, rel_d;             // the ROB's, and held back for the training
    logic [FW-1:0]      q_head;
    logic [HL-1:0]      rs_hist, tq_hist;
    logic [3:0]         rs_rptr;
    logic [VA-1:1]      rs_rtop, rs_rsec;
    logic [FW-1:0]      tq_id;
    /* verilator lint_off UNUSEDSIGNAL */
    logic [VA-1:4]      rq_base;
    logic               rq_taken;
    /* verilator lint_on UNUSEDSIGNAL */
    logic [VA-1:1]      rq_next, rq_nq;            // (read for the group in R2; in DS)
    logic [FW-1:0]      rq_id;

    M4_DECODE #(.HL(HL), .NF(NF), .VEC(VEC)) u_dec (
        .clk(clk), .rst_n(rst_n),
        .f_v(f_v), .f_pc(f_pc), .f_data(f_data), .f_st(f_st), .f_hin(f_hin),
        .f_taken(f_taken), .f_next(f_next), .f_hist(f_hist), .fq_ok(fq_ok),
        .f_rptr(f_rptr), .f_rtop(f_rtop), .f_rsec(f_rsec), .f_flt(f_flt),
        .rd_v(restore), .rd_ftq(restore_ftq), .flush(flush), .rel_n(rel_d),
        .rs_hist(rs_hist), .rs_rptr(rs_rptr), .rs_rtop(rs_rtop), .rs_rsec(rs_rsec),
        .tq_id(tq_id), .tq_hist(tq_hist), .q_head(q_head),
        .rq_id(rq_id), .rq_base(rq_base), .rq_taken(rq_taken), .rq_next(rq_next),
        .r1_v(r1_v), .r1_u(r1_u), .in_n(in_n), .in_adv(in_adv), .in_adv_d(in_adv_d), .fs_off(fs_off), .frm(frm), .vs_off(vs_off)
    );

    //-----------------------------------------------------------------------
    // rename (the decoded fields as its payload)
    //-----------------------------------------------------------------------
    localparam int PAYW = $bits(dsp_t);
    logic [W-1:0][1:0][4:0]      in_src;
    logic [W-1:0][2:0][4:0]      in_fsrc;
    logic [W-1:0]                in_wr, in_ck, in_fwr;
    logic [W-1:0][4:0]           in_fdst;
    logic [W-1:0][4:0]           in_dst;
    logic [W-1:0][PAYW-1:0]      in_pay;
    always_comb
        for (int k = 0; k < W; k++) begin
            dsp_t p;
            uop_t u;
            u = r1_u[k];
            in_src[k][0] = u.rs1;
            in_src[k][1] = u.rs2;
            in_wr[k]     = u.rd != 5'd0;
            in_dst[k]    = u.rd;
            in_ck[k]     = u.ck;
            in_fsrc[k]   = {u.rs3, u.rs2, u.rs1};
            in_fwr[k]    = u.fp_we_rd && !u.ill;
            in_fdst[k]   = u.frd;
            p.pc = u.pc; p.ftq = u.ftq; p.blast = u.blast; p.pt = u.pt; p.rvc = u.rvc; p.inst = u.inst;
            p.ill = u.ill; p.ff = u.ff; p.cls = u.cls; p.x0k = u.x0k; p.mdu_op = u.mdu_op; p.nonspec = u.nonspec; p.rd = in_fwr[k] ? u.frd : u.rd;
            // (a CSR instruction: rs1 as an atomic's data, the decoder's rs2; its base x0, offset 0)
            p.s1v = u.use_rs1 && u.rs1 != 5'd0 && u.a_sel == A_RS1 && !u.is_csr;
            p.s2v = u.is_csr ? !u.csr_imm_sel && u.rs2 != 5'd0 : u.use_rs2 && u.rs2 != 5'd0 && (!u.b_sel || u.is_branch || u.cls == C_ST || u.cls == C_AMO);   // (a branch's b_sel is the
                                                                            //  immediate: its target; a store's: its offset)
            p.a_sel = u.a_sel; p.imm = u.is_csr ? 32'd0 : u.imm; p.alu_op = u.alu_op; p.a_uw = u.a_uw; p.a_shift = u.a_shift;
            p.word_op = u.word_op; p.is_branch = u.is_branch; p.is_jal = u.is_jal; p.is_jalr = u.is_jalr;
            p.br_op = u.br_op;
            p.call = u.is_jalr && (u.rd == 5'd1 || u.rd == 5'd5);
            p.ret  = u.is_jalr && !p.call && (u.rs1 == 5'd1 || u.rs1 == 5'd5);
            p.mem_size = u.is_csr ? 2'd3 : u.mem_size; p.mem_signed = u.mem_signed;
            p.at_op = u.sys[2] ? AT_ZERO : u.mem_cmd[3:0]; p.fence = u.sys[0]; p.fencei = u.sys[1];
            p.ecall = u.sys[3]; p.ebreak = u.sys[4];
            p.sy  = !u.ill && (u.is_csr || u.is_sfence || u.vsl || u.vel || (|u.sys[7:5]));
            p.yop = u.vsl ? Y_VSET : u.vel ? Y_VELS : u.is_csr ? Y_CSR : u.is_sfence ? Y_SFENCE : u.sys[5] ? Y_MRET : u.sys[6] ? Y_SRET : Y_WFI;
            p.fwr = in_fwr[k];
            p.iwr = in_wr[k];
            p.fst = u.is_fp && u.cls == C_ST;
            p.fld = u.is_fp && u.cls == C_LD;
            p.vc  = u.vc;
            p.fk  = VEC && u.vk != FK_NONE ? u.vk : !(u.is_fp && u.cls == C_X0) ? FK_NONE : u.rd != 5'd0 || !u.fp_we_rd ? FK_FI : FK_IF;
            p.fq  = p.fst || p.fk == FK_IF || p.fk == FK_FI || u.cls == C_FP;
            p.fop = u.fp_op; p.ffmt = u.fp_fmt; p.fdfmt = u.fp_dfmt; p.frm = u.fp_rm; p.fuse = u.use_fs;
            p.fisg = u.fp_int_signed; p.fiw = u.fp_int_w;
            in_pay[k] = p;
        end

    logic [W-1:0]                ds_v, ds_wr, ds_ck;
    logic [W-1:0][1:0][TAGW-1:0] ds_src;
    logic [W-1:0][TAGW-1:0]      ds_dst, ds_old;
    logic [CW-1:0]               ds_ckid;
    logic [W-1:0][PAYW-1:0]      ds_pay;
    logic                        ds_take, ds_take_d, ck_ok, nx_go, free_ok, one;
    logic [W-1:0]                nx_v, nx_ck;
    logic [W-1:0][PAYW-1:0]      nx_pay;
    logic [W-1:0]                cmt_v, cmt_wr;
    logic [W-1:0][4:0]           cmt_arch;
    logic [W-1:0][TAGW-1:0]      cmt_new, cmt_old;
    logic [W-1:0][VA-1:1]        cmt_pc;
    logic [W-1:0]                cmt_ck, cmt_mp;
    /* verilator lint_off UNUSEDSIGNAL */
    logic                        ren_ready, fren_ready;
    logic [W-1:0]                fds_v, fds_ck, fnx_v, fnx_ck;   // (as the integer one's)
    logic [CW-1:0]               fds_ckid;
    logic [W-1:0][0:0]           fds_pay, fnx_pay;
    logic                        fnx_go, fin_adv, fin_adv_d;
    logic [1:0]                  fin_n;
    /* verilator lint_on UNUSEDSIGNAL */

    logic [W-1:0][2:0][FTW-1:0]  fds_src;
    logic [W-1:0]                fds_wr, cmt_fp;
    logic [W-1:0][1:0]           cmt_ff;
    logic [W-1:0][FTW-1:0]       fds_dst, fds_old, cmt_fnew, cmt_fold;
    logic                        ffree_ok;
    logic [W-1:0]                in_tk;
    logic [W-1:0][3:0]           r2_bk;            // the group in R2: a slot's register bank, one-hot (the steering, below)
    logic [W-1:0]                r2_hi;            // ... the second of the group from that bank
    M4_RENAME #(.TAGW(TAGW), .NCK(NCK), .W(W), .PAYW(PAYW)) u_ren (
        .clk(clk), .rst_n(rst_n),
        .in_v(r1_v), .in_src(in_src), .in_wr(in_wr), .in_dst(in_dst), .in_ck(in_ck), .ck_ok(ck_ok), .free_ok(free_ok), .adv_ok(ffree_ok), .one_o(one), .one_i(one), .in_tk(in_tk), .r2_bk(r2_bk), .r2_hi(r2_hi),
        /* verilator lint_off PINCONNECTEMPTY */
        .in_take(),
        /* verilator lint_on PINCONNECTEMPTY */
        .in_n(in_n), .in_adv(in_adv), .in_adv_d(in_adv_d), .in_pay(in_pay),
        .ds_v(ds_v), .ds_src(ds_src), .ds_wr(ds_wr), .ds_dst(ds_dst), .ds_old(ds_old), .ds_ck(ds_ck),
        .ds_ckid(ds_ckid), .ds_pay(ds_pay), .ds_take(ds_take), .ds_take_d(ds_take_d), .nx_v(nx_v), .nx_ck(nx_ck), .nx_pay(nx_pay), .nx_go(nx_go),
        .cmt_wr(cmt_v & cmt_wr & ~cmt_fp), .cmt_arch(cmt_arch), .cmt_new(cmt_new), .cmt_old(cmt_old),
        .restore(restore), .restore_id(restore_ck), .flush_all(flush),
        .ready(ren_ready)
    );
    // the FP registers' (P1 S4.2): the same groups in the same cycles
    always_comb for (int k = 0; k < W; k++) begin cmt_fnew[k] = cmt_new[k][FTW-1:0]; cmt_fold[k] = cmt_old[k][FTW-1:0]; end
    M4_RENAME #(.TAGW(FTW), .NCK(NCK), .W(W), .PAYW(1), .NS(3), .FP(1'b1)) u_fren (
        .clk(clk), .rst_n(rst_n),
        .in_v(r1_v), .in_src(in_fsrc), .in_wr(in_fwr), .in_dst(in_fdst), .in_ck(in_ck), .ck_ok(ck_ok), .free_ok(ffree_ok), .adv_ok(free_ok), .one_i(one), .r2_bk('0), .r2_hi('0),
        /* verilator lint_off PINCONNECTEMPTY */
        .one_o(), .in_tk(),
        .in_take(),
        /* verilator lint_on PINCONNECTEMPTY */
        .in_n(fin_n), .in_adv(fin_adv), .in_adv_d(fin_adv_d), .in_pay('0),
        .ds_v(fds_v), .ds_src(fds_src), .ds_wr(fds_wr), .ds_dst(fds_dst), .ds_old(fds_old), .ds_ck(fds_ck),
        .ds_ckid(fds_ckid), .ds_pay(fds_pay), .ds_take(ds_take), .ds_take_d(ds_take_d), .nx_v(fnx_v), .nx_ck(fnx_ck), .nx_pay(fnx_pay), .nx_go(fnx_go),
        .cmt_wr(cmt_v & cmt_wr & cmt_fp), .cmt_arch(cmt_arch), .cmt_new(cmt_fnew), .cmt_old(cmt_fold),
        .restore(restore), .restore_id(restore_ck), .flush_all(flush),
        .ready(fren_ready)
    );
`ifndef SYNTHESIS
    always_ff @(posedge clk) if (rst_n) begin
        if (fds_v != ds_v || fnx_go != nx_go || fin_adv != in_adv || (|ds_v && fds_ckid != ds_ckid)) $error("M4_CORE: the two renamings are not in step");
        if (|(ds_v & ds_wr & fds_wr)) $error("M4_CORE: a uop writes both register files");
    end
`endif

    //-----------------------------------------------------------------------
    // dispatch: the group in DS, whole
    //-----------------------------------------------------------------------
    dsp_t [W-1:0]        dp;
    logic [W-1:0]        d_iq;                   // goes to an ALU queue
    logic [W-1:0]        d_mq, d_isld, d_isst;   // goes to the memory queue: a load, a store (or an atomic)
    logic [W-1:0]        d_isat;                 // (slot 0 only)
    logic                ds_ser;                 // a serial µop, in slot 0 alone
    logic [NQA:0]        q_ok, q_f1;             // a queue has 2 free entries, 1 (registers)
    logic [2:0]          q_lt;                   // the ALU queues' order by room (registers)

    // the steering (P1 S2.4): the ALU queue of each of the group's uops, so also the port that writes
    // its result and the bank its register comes from (M4_RENAME, 2026-12-29: chosen for the group
    // that goes into R2, again while it waits there, and fixed in DS):
    //   - an x0 uop (at most 2 a group, D1's rule): queue 0; the second at its other end (hi)
    //   - the others, in order, one a queue, the emptiest first (by the queues' room 2 cycles
    //     ago, less what was in DS and R2 for them then: q_add); with an x0 uop in the group, queues 1 and 2 only
    // so a queue takes at most 2, and ALU queue q's port takes slot ps[q]'s (a 3:1 mux of the
    // group before the queues, not one at each of the 24 entries). The group waits for the
    // entries it needs (n1: 1, n2: 2), not for 2 in every queue. Until S2.4 slot k's went to
    // queue k: 8 % of the cycles in the model. Loads and M4_SER's uops write through the load port
    typedef struct packed {
        logic [W-1:0][1:0]     q;
        logic [W-1:0]          hi;
        logic [NQA-1:0][W-1:0] ps;
        logic [NQA:0]          n1, n2;
        logic [W-1:0]          sl;               // the result by an ALU port (q's); else the load port
        logic [W-1:0]          rh;               // the bank's second register of the group
    } st_t;
    st_t st_q, st_r;                             // the group's in DS, in R2
    function automatic st_t steer(input logic [W-1:0] v, input logic [W-1:0][PAYW-1:0] y, input logic [2:0] lt);
        st_t        s;
        logic [2:0] pl, xx, mm, lw;
        logic [1:0] o [3];
        logic [1:0] n;
        dsp_t       d;
        for (int k = 0; k < W; k++) begin
            d     = dsp_t'(y[k]);
            pl[k] = v[k] && (d.cls == C_ALU || d.cls == C_BR);
            xx[k] = v[k] && d.cls == C_X0 && (d.x0k != X_NONE || d.fk != FK_NONE);
            mm[k] = v[k] && (d.cls == C_LD || d.cls == C_ST || d.cls == C_AMO);
            lw[k] = v[k] && d.iwr && !pl[k] && !xx[k];
        end
        // the order (lt: 1 before 0, 2 before 0, 2 before 1)
        if (|xx) begin o[0] = lt[2] ? 2'd2 : 2'd1; o[1] = lt[2] ? 2'd1 : 2'd2; o[2] = 2'd0; end
        else begin
            o[0] = (!lt[0] && !lt[1]) ? 2'd0 : (lt[2] ? 2'd2 : 2'd1);
            o[2] = (lt[0] && lt[1]) ? 2'd0 : (lt[2] ? 2'd1 : 2'd2);
            o[1] = 2'd3 - o[0] - o[2];
        end
        s = '0; n = '0;
        for (int k = 0; k < W; k++) begin
            s.q[k] = pl[k] ? o[n] : 2'd0;
            if (pl[k]) n = n + 2'd1;
            s.hi[k] = xx[k] && (|(xx & 3'((1 << k) - 1)));
            for (int q = 0; q < NQA; q++) s.ps[q][k] = (pl[k] || (xx[k] && !s.hi[k])) && s.q[k] == 2'(q);
        end
        for (int q = 0; q < NQA; q++) s.n1[q] = |s.ps[q];
        s.n1[NQA] = |mm;
        s.sl = pl | xx;
        // queue 0 takes two only with two x0 uops; the first of them may write nothing
        for (int k = 0; k < W; k++) begin
            s.rh[k] = 1'b0;
            for (int m = 0; m < k; m++) begin
                d = dsp_t'(y[m]);
                s.rh[k] = s.rh[k] | (xx[k] && xx[m] && d.iwr) | (lw[k] && lw[m]);
            end
        end
        s.n2[0]   = |s.hi;
        s.n2[NQA] = (mm[0] && mm[1]) || (mm[0] && mm[2]) || (mm[1] && mm[2]);
        return s;
    endfunction
    always_ff @(posedge clk) begin
        st_r <= in_adv_d ? steer(in_tk, in_pay, q_lt) : steer(nx_v, nx_pay, q_lt);
        if (nx_go) st_q <= st_r;
    end
    assign r2_hi = st_r.rh;
    always_comb
        for (int k = 0; k < W; k++)
            for (int b = 0; b < 4; b++) r2_bk[k][b] = b == 0 ? !st_r.sl[k] : st_r.sl[k] && st_r.q[k] == 2'(b - 1);
    // the uops in DS and in R2 by ALU queue: without them the choice, now 2 cycles before the queue
    // sees the group, would send group after group to the same ones (CoreMark 5.599 -> 5.652)
    logic [NQA-1:0][2:0] q_add;
    always_comb
        for (int q = 0; q < NQA; q++) begin
            q_add[q] = (|nx_v) ? 3'(st_r.n1[q]) + 3'(st_r.n2[q]) : 3'd0;
            if (|ds_v) q_add[q] = q_add[q] + 3'(st_q.n1[q]) + 3'(st_q.n2[q]);
        end
    // the FP queue's banks (P1 S4.2), in the same way: the group's FP uops in order, one a bank, the emptiest first
    typedef struct packed {
        logic [W-1:0][W-1:0]   ps;               // bank b takes slot k's
        logic [W-1:0][1:0]     b;                // slot k's bank
    } fst_t;
    fst_t       fst_q;
    logic [2:0] fq_lt;
    logic [W-1:0] fq_f1;
    function automatic fst_t fsteer(input logic [W-1:0] v, input logic [W-1:0][PAYW-1:0] y, input logic [2:0] lt);
        fst_t       s;
        logic [1:0] o [3];
        logic [1:0] n;
        dsp_t       d;
        o[0] = (!lt[0] && !lt[1]) ? 2'd0 : (lt[2] ? 2'd2 : 2'd1);
        o[2] = (lt[0] && lt[1]) ? 2'd0 : (lt[2] ? 2'd1 : 2'd2);
        o[1] = 2'd3 - o[0] - o[2];
        s = '0; n = '0;
        for (int k = 0; k < W; k++) begin
            d = dsp_t'(y[k]);
            if (v[k] && d.fq) begin
                s.b[k] = o[n];
                for (int b = 0; b < W; b++) s.ps[b][k] = o[n] == 2'(b);
                n = n + 2'd1;
            end
        end
        return s;
    endfunction
    always_ff @(posedge clk) fst_q <= nx_go ? fsteer(nx_v, nx_pay, fq_lt) : fsteer(ds_v, ds_pay, fq_lt);
    // what each of the group's uops is, from registers too: found in the cycle before, as the
    // steering (ASAP7: ds_v -> the classes -> the scheduler's enables)
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            d_iq <= '0; d_mq <= '0; d_isld <= '0; d_isst <= '0; d_isat <= '0; d_isv <= '0; ds_ser <= 1'b0; rq_nq <= '0;
        end else if (restore || flush) begin      // (as ds_v)
            d_iq <= '0; d_mq <= '0; d_isld <= '0; d_isst <= '0; d_isat <= '0; d_isv <= '0; ds_ser <= 1'b0;
        end else if (nx_go) begin
            dsp_t d;
            for (int k = 0; k < W; k++) begin
                d = dsp_t'(nx_pay[k]);
                d_iq[k]   <= nx_v[k] && (d.cls == C_ALU || d.cls == C_BR || (d.cls == C_X0 && (d.x0k != X_NONE || d.fk != FK_NONE)));   // (system: S3)
                d_isv[k]  <= VEC && nx_v[k] && d.vc;
                d_isld[k] <= nx_v[k] && d.cls == C_LD;
                d_isst[k] <= nx_v[k] && d.cls == C_ST;
                d_isat[k] <= nx_v[k] && d.cls == C_AMO && k == 0;
                d_mq[k]   <= nx_v[k] && (d.cls == C_LD || d.cls == C_ST || (d.cls == C_AMO && k == 0));
            end
            d = dsp_t'(nx_pay[0]);
            ds_ser <= nx_v[0] && (d.cls == C_AMO || d.fence || d.fencei || d.sy);
            rq_nq  <= rq_next;
        end
    logic [W-1:0]        d_isv;                  // the group's vector instruction (at most one), for M4_VFE
    logic                vq_f1;                  // M4_VFE has room for one (a register)
    logic                sq_ok;                  // the SQ has room for 2 (a register)
    logic                rob_ok;
    logic [W-1:0][RW-1:0] disp_rob;
    always_comb begin
        logic ok;
        for (int k = 0; k < W; k++) begin
            dp[k]   = dsp_t'(ds_pay[k]);
        end
        // registers only (the ROB's, the scheduler's, the redirect): ds_take goes on through
        // M4_RENAME's go / adv1 (in_adv) to M4_DECODE's R1, so what the group needs of the
        // queues is a register too (st_q; the slots' classes here were openXC7's 46.8 MHz)
        ok = rob_ok && sq_ok;
        for (int q = 0; q <= NQA; q++) ok = ok && (!st_q.n1[q] || q_f1[q]) && (!st_q.n2[q] || q_ok[q]);
        for (int b = 0; b < W; b++) ok = ok && (!(|fst_q.ps[b]) || fq_f1[b]);
        ok = ok && (!(|d_isv) || vq_f1);
        ds_take_d = ok;                          // (the data's enables in M4_RENAME, M4_DECODE: Vivado run 18)
        ds_take   = ok && !restore && !flush;
    end

    // the execute triggers: the pcs of the group that enters DS (each trigger's address is even and canonical)
    logic [W-1:0]        d_xt;
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) d_xt <= '0;
        else if (nx_go)
            for (int k = 0; k < W; k++) begin
                dsp_t d;
                d = dsp_t'(nx_pay[k]);
                d_xt[k] <= 1'b0;
                for (int i = 0; i < 4; i++) if (tg_x[i] && tg_a[i][VA-1:1] == d.pc) d_xt[k] <= 1'b1;
            end

    // the checkpoint's block (at most one in a group): its predicted next pc, read a cycle before DS
    always_comb begin
        dsp_t n0, n1, n2;
        n0 = dsp_t'(nx_pay[0]); n1 = dsp_t'(nx_pay[1]); n2 = dsp_t'(nx_pay[2]);
        rq_id = nx_ck[0] ? n0.ftq : nx_ck[1] ? n1.ftq : n2.ftq;
    end
    logic [W-1:0][VA-1:1] d_bx, d_pcl;
    always_comb begin
        for (int k = 0; k < W; k++) begin
            logic [VA-1:1] pcl, pci;
            pcl = dp[k].pc + (dp[k].rvc ? (VA-1)'(1) : (VA-1)'(2));
            pci = dp[k].pc + (VA-1)'({{32{dp[k].imm[31]}}, dp[k].imm[31:1]});
            d_pcl[k] = pcl;
            if (dp[k].is_jalr) d_bx[k] = dp[k].pt ? rq_nq : pcl;
            else               d_bx[k] = dp[k].pt ? pcl : pci;
        end
    end

    // the ROB's dispatch
    logic [W-1:0]               disp_v, disp_ld, disp_st, disp_ns, disp_blast, disp_exc;
    logic [W-1:0][VA-1:1]       disp_pc;
    logic [W-1:0][4:0]          disp_arch, disp_cause;
    logic [W-1:0][2:0]          disp_len;
    logic [W-1:0][FW-1:0]       disp_ftq;
    logic [W-1:0]               disp_wr, disp_fp;
    logic [W-1:0][1:0]          disp_ff;
    logic [W-1:0][TAGW-1:0]     disp_new, disp_old;
    always_comb
        for (int k = 0; k < W; k++) begin
            disp_v[k]     = ds_v[k] && ds_take;
            disp_pc[k]    = dp[k].pc;
            disp_arch[k]  = dp[k].rd;
            disp_ld[k]    = dp[k].cls == C_LD;
            disp_st[k]    = dp[k].cls == C_ST;
            disp_ns[k]    = dp[k].nonspec;
            disp_wr[k]    = ds_wr[k] || fds_wr[k];
            disp_fp[k]    = fds_wr[k];
            disp_new[k]   = fds_wr[k] ? TAGW'(fds_dst[k]) : ds_dst[k];
            disp_old[k]   = fds_wr[k] ? TAGW'(fds_old[k]) : ds_old[k];
            disp_ff[k]    = {2{dp[k].fq && !dp[k].fst}} & {!(fo_fma(dp[k].fop) || fo_fds(dp[k].fop)), fo_fma(dp[k].fop) || fo_fds(dp[k].fop)};
            disp_len[k]   = dp[k].rvc ? 3'd2 : 3'd4;
            disp_ftq[k]   = dp[k].ftq;
            disp_blast[k] = dp[k].blast;
            disp_exc[k]   = dp[k].cls == C_NONE || d_xt[k];
            // (the level: M4_SYS's register. It changes only with nothing dispatched behind)
            disp_cause[k] = d_xt[k] ? 5'd24 : dp[k].ff ? (dp[k].inst[0] ? 5'd1 : 5'd12) : dp[k].ecall ? {3'b010, priv} : dp[k].ebreak ? 5'd3 : 5'd2;
        end

    logic [RW-1:0]              cq;               // the head as the commits move it: the ROB index of cmt_*'s first

    //-----------------------------------------------------------------------
    // the ROB
    //-----------------------------------------------------------------------
    logic [NCMP-1:0]            cmp_v, cmp_exc;
    logic [NCMP-1:0][RW-1:0]    cmp_rob;
    logic [NCMP-1:0][4:0]       cmp_cause;
    logic [NBR-1:0]             cmp_mp;
    logic [NA-1:0]              c_br;             // (below: the resolution's)
    logic [NBR-1:0][CW-1:0]     cmp_ck;
    logic [NBR-1:0][FW-1:0]     cmp_ftq;
    logic [NBR-1:0][VA-1:1]     cmp_tgt;
    logic [NBR-1:0][1:0]        c_hx;             // {the history's new bit, no new bit} if it restores
    logic [1:0]                 restore_hx;
    /* verilator lint_off UNUSEDSIGNAL */
    logic                       head_v, head_ns, head_m;
    logic [RW-1:0]              head_rob;
    logic [1:0]                 cmt_ld_n, cmt_st_n, cmt_vc_n;
    /* verilator lint_on UNUSEDSIGNAL */

    M4_ROB #(.VA(VA), .W(W), .NROB(NROB), .TAGW(TAGW), .NCK(NCK), .NCMP(NCMP), .NBR(NBR), .FW(FW)) u_rob (
        .clk(clk), .rst_n(rst_n),
        .rob_ok(rob_ok), .disp_v(ds_v), .disp_take(ds_take), .disp_pc(disp_pc), .disp_wr(disp_wr), .disp_fp(disp_fp), .disp_ff(disp_ff), .disp_vc(d_isv), .disp_arch(disp_arch),
        .disp_new(disp_new), .disp_old(disp_old), .disp_ld(disp_ld), .disp_st(disp_st), .disp_ns(disp_ns),
        .disp_len(disp_len), .disp_ftq(disp_ftq), .disp_blast(disp_blast), .disp_ck(ds_ck),
        .disp_exc(disp_exc), .disp_cause(disp_cause), .disp_rob(disp_rob),
        .cmp_v(cmp_v), .cmp_rob(cmp_rob), .cmp_exc(cmp_exc), .cmp_cause(cmp_cause),
        .cmp_br(c_br), .cmp_mp(cmp_mp), .cmp_ck(cmp_ck), .cmp_ftq(cmp_ftq), .cmp_tgt(cmp_tgt),
        .irq(irq_t), .one(stp), .stop(rob_stop),
        .head_v(head_v), .head_rob(head_rob), .head_ns(head_ns), .head_m(head_m),
        .cmt_v(cmt_v), .cmt_wr(cmt_wr), .cmt_fp(cmt_fp), .cmt_ff(cmt_ff), .cmt_arch(cmt_arch), .cmt_new(cmt_new), .cmt_old(cmt_old),
        .cmt_pc(cmt_pc), .cmt_ck(cmt_ck), .cmt_mp(cmt_mp), .cmt_ld_n(cmt_ld_n), .cmt_st_n(cmt_st_n), .cmt_vc_n(cmt_vc_n), .rel_n(rel_n),
        .restore(restore), .redir(redir), .restore_rob(restore_rob), .restore_ck(restore_ck), .restore_ftq(restore_ftq),
        .restore_pc(restore_pc), .cmp_hx(c_hx), .restore_hx(restore_hx), .flush(flush), .trap(trap), .trap_cause(trap_cause), .trap_pc(trap_pc),
        .ck_ok(ck_ok)
    );

    //-----------------------------------------------------------------------
    // the scheduler and the payload of its entries
    //-----------------------------------------------------------------------
    logic [W-1:0]        d_sp;
    logic                g_sd, g_s2;                 // the store's grant: with its data; the second one
    logic [W-1:0]        d_vd, d_ld, d_s1v, d_s2v, d_dv, d_ser, d_ew, d_x0, d_fw;
    logic [2:0]          fx_v;                       // M4_FPC ([2]: M4_VFE) has a value for an entry (d_fw)
    logic [2:0][IDXW-1:0] fx_idx;
    logic [QW-1:0]       d_q   [W];
    logic [2:0]          d_lat [W];
    logic [TAGW-1:0]     d_s1  [W], d_s2 [W], d_d [W];
    logic [IDXW-1:0]     d_idx [W];
    logic [NQA*EA+EM-1:0] q_lo, q_hi;           // each queue's lowest / highest free entry, one-hot
    logic [NP-1:0]       g_v;
    logic [IDXW-1:0]     g_idx [NP];
    /* verilator lint_off UNUSEDSIGNAL */
    logic [NS-1:0]       g_oh;
    /* verilator lint_on UNUSEDSIGNAL */
    logic [NS-1:0]       fl;
    logic                x_b0, x_wv;                 // M4_X0's: the write slot, M4_MDU's wake
    logic [IDXW-1:0]     x_widx;
    always_comb
        for (int k = 0; k < W; k++) begin
            d_x0[k]  = dp[k].cls == C_X0;
            d_vd[k]  = d_iq[k] || d_mq[k];
            d_q[k]   = d_mq[k] ? QW'(NQA) : st_q.q[k];
            d_ld[k]  = d_isld[k];
            d_lat[k] = d_isld[k] ? 3'(LLAT) : (!d_x0[k] || (dp[k].fk != FK_NONE && dp[k].x0k == X_NONE)) ? 3'd1 : (dp[k].x0k == X_MDU) ? 3'd0 : 3'(LX);
            d_sp[k]  = d_isst[k] && !d_isat[k];        // (an atomic: both at once, for M4_SER)
            d_ser[k] = d_x0[k] && dp[k].x0k == X_MDU;
            d_ew[k]  = ds_wr[k] && (!d_x0[k] || (dp[k].fk != FK_NONE && dp[k].x0k == X_NONE)) && !d_mq[k];
            d_fw[k]  = dp[k].fst || dp[k].fk == FK_FI || dp[k].fk == FK_XV;
            d_s1v[k] = dp[k].s1v;
            d_s1[k]  = ds_src[k][0];
            d_s2v[k] = dp[k].s2v;
            d_s2[k]  = ds_src[k][1];
            d_dv[k]  = ds_wr[k];
            d_d[k]   = ds_dst[k];
        end

    logic                k_v, rl;                // a load not a hit (the take-back); the release
    logic                mr_v, mr_f;             // (a cycle later) a miss; its line not in the ring, the ring full
    logic [2:0]          mr_id;                  // ... its line's number
    logic [1:0]          rl_lv;                  // the release of the loads that wait for a line
    logic [1:0][2:0]     rl_li;
    logic                fw_ok;                  // ... and a store's data is its result (a cycle later)
    logic [IDXW-1:0]     k_idx;
    M4_SCHED #(.NQA(NQA), .EA(EA), .EM(EM), .W(W), .TAGW(TAGW), .KD(KD), .LLAT(LLAT), .SHADOW(SHADOW),
               .MCONS(1'b1), .SPLIT(1'b1)) u_sch (
        .clk(clk), .rst_n(rst_n),
        .d_vd(d_vd), .d_tk(ds_take), .d_q(d_q), .d_hi(st_q.hi), .d_ld(d_ld), .d_lat(d_lat), .d_s1v(d_s1v), .d_s1(d_s1), .d_s2v(d_s2v), .d_s2(d_s2),
        .d_dv(d_dv), .d_d(d_d), .d_ser(d_ser), .d_ew(d_ew), .d_sp(d_sp), .d_fw(d_fw), .d_idx(d_idx), .d_lo(q_lo), .d_hi_(q_hi), .q_ok(q_ok), .q_f1(q_f1), .q_add(q_add), .q_lt(q_lt),
        .g_v(g_v), .g_idx(g_idx), .g_oh(g_oh), .g_sd(g_sd), .g_s2(g_s2),
        .k_v(k_v), .k_idx(k_idx), .k_f(fw_ok), .k_ln(mr_v && !mr_f), .k_id(mr_id), .refill(rl), .rf_v(rl_lv), .rf_id(rl_li), .fl(fl), .fa(flush),
        .b0(x_b0), .xw_v(x_wv), .xw_idx(x_widx), .fx_v(fx_v), .fx_idx(fx_idx)
    );

    logic [3:0]          vq_e;                       // M4_VFE's entry for the group's vector instruction
    // the payload of an ALU queue's entry: what the RF stage needs; written
    // whether or not the group is taken (an entry not taken stays free): the
    // enable of some 3,600 flip-flops kept off the dispatch decision (ds_take:
    // the ROB's and the queues' room), 7.8 ns of routing in openXC7
    localparam int FEB = 6, FQW = $clog2(W*FEB);     // M4_FPC's queue: entries a bank
    logic [W-1:0][FQW-1:0] fq_idx;
    typedef struct packed {
        logic [5:0]          op;
        logic                word, uw;
        logic [1:0]          shift;
        logic                wr;
        logic [TAGW-1:0]     dst;
        logic [1:0]          use_;
        logic [1:0][TAGW-1:0] src;
        logic [1:0]          a_sel;
        logic [VA-1:1]       pc;
        logic [31:0]         imm;
        logic [RW-1:0]       rob;
        logic                br, jmp, jr, pt, rvc;
        logic [2:0]          brop;
        logic [VA-1:1]       bx;
        logic [CW-1:0]       ck;
        logic [FW-1:0]       ftq;
        logic [1:0]          xk;                  // the x0 port's unit (X_NONE: not x0)
        logic [3:0]          mop;                 // M4_MDU's op
        logic [2:0]          fk;                  // FK_*, the FP queue's entry (S4.2), or M4_VFE's (P2 V1.3)
        logic [FQW-1:0]      fi;
    } iqp_t;
    localparam int NIA = NQA*EA;
    localparam int XIB = VEC ? 9 : 6;             // an x0 uop's immediate: a shift amount, a bit index; vsetvli's VLMAX (2 .. 256)
    iqp_t iq [NIA];
    // who writes an entry: a µop that is not x0, or the group's first x0 µop, by the
    // steering's one-hot per queue (st_q.ps, a register: pq); queue 0's also from the group's
    // second x0 µop (st_q.hi; M4_SCHED gives it the queue's highest free entry), with
    // only the fields an x0 µop uses. (Vivado run 4: one write of any slot into any entry
    // made queue 0's 24 entries a 3:1 mux of all fields, 7k LUTs more and the worst paths; here
    // the mux is once a queue, before the entries.) Its immediate is a shift amount or
    // a bit index: imm[5:0] (the slow ALU reads xb[5:0] for those); the RF stage reads only
    // imm[5:0] of an x0 µop (an R-type with rs2 x0 reads its immediate: 0).
    typedef struct packed {
        logic [5:0]           op;
        logic                 word, uw;
        logic [1:0]           shift;
        logic                 wr;
        logic [TAGW-1:0]      dst;
        logic [1:0]           use_;
        logic [1:0][TAGW-1:0] src;
        logic [1:0]           a_sel;
        logic [XIB-1:0]       imm;
        logic [RW-1:0]        rob;
        logic [1:0]           xk;
        logic [3:0]           mop;
        logic [2:0]           fk;
        logic [FQW-1:0]       fi;
    } iqx_t;
    function automatic iqp_t pay(int k);       // slot k's payload
        iqp_t e;
        e.op    = dp[k].alu_op;
        e.word  = dp[k].word_op;
        e.uw    = dp[k].a_uw;
        e.shift = dp[k].a_shift;
        e.wr    = ds_wr[k];
        e.dst   = ds_dst[k];
        e.use_  = {dp[k].s2v, dp[k].s1v};
        e.src   = ds_src[k];
        e.a_sel = dp[k].a_sel;
        e.pc    = dp[k].pc;
        e.imm   = dp[k].imm;
        e.rob   = disp_rob[k];
        e.br    = dp[k].is_branch;
        e.jmp   = dp[k].is_jal || dp[k].is_jalr;
        e.jr    = dp[k].is_jalr;
        e.pt    = dp[k].pt;
        e.rvc   = dp[k].rvc;
        e.brop  = dp[k].br_op;
        e.bx    = d_bx[k];
        e.ck    = ds_ckid;
        e.ftq   = dp[k].ftq;
        e.xk    = dp[k].cls == C_X0 ? dp[k].x0k : X_NONE;
        e.mop   = dp[k].mdu_op;
        e.fk    = dp[k].fk;
        e.fi    = (dp[k].fk == FK_VX) ? FQW'(vq_e) : fq_idx[fst_q.b[k]];
        return e;
    endfunction
    logic            xs_v, x1;                 // the group has a second x0 µop (x1: in slot 1)
    iqx_t            xs;
    always_comb begin
        iqp_t e;
        x1     = st_q.hi[1];
        e      = x1 ? pay(1) : pay(2);
        xs_v   = |st_q.hi;
        xs     = '{op: e.op, word: e.word, uw: e.uw, shift: e.shift, wr: e.wr, dst: e.dst, use_: e.use_,
                   src: e.src, a_sel: e.a_sel, imm: e.imm[XIB-1:0], rob: e.rob, xk: e.xk, mop: e.mop, fk: e.fk, fi: e.fi};
    end
    iqp_t [NQA-1:0] pq;                          // the payload of each queue's port
    always_comb
        for (int q = 0; q < NQA; q++) begin
            pq[q] = '0;
            for (int k = 0; k < W; k++) if (st_q.ps[q][k]) pq[q] = pq[q] | pay(k);
        end
    // the enables from registers alone (S2.4): M4_SCHED's lowest (the port's) and highest (the
    // second x0 µop's) free entry, which are the d_idx of the slots if the group is taken
    always_ff @(posedge clk)
        for (int i = 0; i < NIA; i++) begin
            int q;
            q = i / EA;
            if ((|st_q.ps[q]) && q_lo[i])
                iq[i] <= pq[q];
            else if (q == 0 && xs_v && q_hi[i]) begin
                iqp_t e;                         // (the fields an x0 uop has no use for: as they are)
                e = iq[i];
                e.op    = xs.op;    e.word = xs.word; e.uw  = xs.uw;  e.shift = xs.shift;
                e.wr    = xs.wr;    e.dst  = xs.dst;  e.use_ = xs.use_; e.src = xs.src;
                e.a_sel = xs.a_sel; e.imm[XIB-1:0] = xs.imm; e.rob = xs.rob;
                e.br    = 1'b0;     e.jmp  = 1'b0;    e.jr  = 1'b0;
                e.xk    = xs.xk;    e.mop  = xs.mop;  e.fk  = xs.fk;  e.fi  = xs.fi;
                iq[i] <= e;
            end
        end

    // the memory queue's entry (its global index NIA + e): a load's or a store's; written
    // whether or not the group is taken, as the ALU queues' (d_idx: a free entry)
    typedef struct packed {
        logic [1:0]           size;
        logic                 sgn;
        logic [11:0]          imm;
        logic                 wr;
        logic [TAGW-1:0]      dst;
        logic [1:0]           use_;               // base, data (a store's)
        logic [1:0][TAGW-1:0] src;
        logic [RW-1:0]        rob;
        logic [SQW-1:0]       sqt;                // a store's entry; a load's first younger store
        logic                 at;                 // an atomic: to M4_SER
        logic                 fp;                 // an FP load (dst an FP register), an FP store
        logic [VMW-1:0]       vmt;                // the tail of M4_VLSU's table after the older vector instructions (P2 V2)
    } mqp_t;
    mqp_t mq [EM];
    function automatic logic [$clog2(EM)-1:0] mqi(input logic [IDXW-1:0] i);
        return $clog2(EM)'(i - IDXW'(NIA));
    endfunction

    // the flush of the queues on a restore: the entries younger than the branch,
    // against the tail before the restore (tq: the ROB's tail after the last
    // dispatch; no dispatch in a restore's cycle)
    logic [RW-1:0] tq;
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n)                    tq <= '0;
        else if (restore)              tq <= restore_rob + RW'(1);
        else if (flush)                tq <= '0;               // (used again only after a dispatch)
        else if (ds_take && (|ds_v))   tq <= disp_rob[0] + RW'(32'(ds_v[0]) + 32'(ds_v[1]) + 32'(ds_v[2]));
    logic [RW-1:0] knb;
    always_comb begin
        knb = tq - restore_rob - RW'(1);                       // how many are younger
        fl = '0;
        for (int i = 0; i < NIA; i++) fl[i] = restore && ((iq[i].rob - restore_rob - RW'(1)) < knb);   // (a flush: fa)
        for (int e = 0; e < EM; e++)  fl[NIA + e] = restore && ((mq[e].rob - restore_rob - RW'(1)) < knb);
    end

    //-----------------------------------------------------------------------
    // the memory queue's payload and the store queue (P1 S2.1)
    //-----------------------------------------------------------------------
    // the store queue: head (the oldest, drained next once committed), committed, tail
    // (S2.2: and the next one to drain, sq_rd: from the head on, up to the committed)
    logic [SQW-1:0]       sq_head, sq_rd, sq_cmt, sq_tail;
    localparam int VMW = 5;                      // a pointer of M4_VLSU's table (16 vector loads and stores)
    logic [VMW-1:0]        v_mt;                  // its tail
    logic [W-1:0][VMW-1:0] d_vmt;                 // ... after the group's older one
    logic                  dr_hold, v_cf, v_rel;  // the drain waits for a vector load or store; a load for a vector store; some go again
    always_comb
        for (int k = 0; k < W; k++) begin
            d_vmt[k] = v_mt;
            for (int j = 0; j < k; j++) if (d_isv[j] && !dp[j].inst[6]) d_vmt[k] = v_mt + VMW'(1);
        end
    logic [W-1:0][SQW-1:0] d_sqt;                 // each slot's: the tail after the group's older stores
    always_comb begin
        logic [SQW-1:0] t;
        t = sq_tail;
        for (int k = 0; k < W; k++) begin
            d_sqt[k] = t;
            t = t + SQW'(d_isst[k]);
        end
    end
    // the first of the group's loads and stores to the lowest free entry, the second to the highest
    // (as M4_SCHED's slot order); the enables from registers alone
    mqp_t [W-1:0] mqk;
    mqp_t         mq1, mq2;
    always_comb begin
        for (int k = 0; k < W; k++)
            mqk[k] = '{size: dp[k].mem_size, sgn: dp[k].mem_signed, imm: dp[k].imm[11:0], wr: ds_wr[k],
                       dst: fds_wr[k] ? TAGW'(fds_dst[k]) : ds_dst[k], use_: {dp[k].s2v, dp[k].s1v}, src: ds_src[k], rob: disp_rob[k],
                       sqt: d_sqt[k], at: d_isat[k], fp: dp[k].fld || dp[k].fst, vmt: d_vmt[k]};
        mq1 = d_mq[0] ? mqk[0] : d_mq[1] ? mqk[1] : mqk[2];
        mq2 = (d_mq[0] && d_mq[1]) ? mqk[1] : mqk[2];
    end
    always_ff @(posedge clk)
        for (int e = 0; e < EM; e++)
            if      (st_q.n1[NQA] && q_lo[NIA + e]) mq[e] <= mq1;
            else if (st_q.n2[NQA] && q_hi[NIA + e]) mq[e] <= mq2;
    // the core's copy of the entries (the drain's data, the trace), each one's ROB index (the restore)
    logic [11:3]          sq_pa   [SQN];          // (a store's page comes a cycle later: S3.2)
    logic [PAW-1:12]      sq_pn   [SQN];
    logic [7:0]           sq_be   [SQN];
    logic [63:0]          sq_data [SQN];
    logic [RW-1:0]        sq_rob  [SQN];
    logic                 sqa_v, sqa2_v;
    logic                 rp_v, rp_f;             // the last cycle's restore, flush (below)
    logic [RW-1:0]        rp_rob, rp_nb;
    logic [SQN-1:0]       sqf, sqf_q;             // freed by a restore / flush; by the last cycle's restore
    logic [SQN-1:0]       sqf_l;                  // sqf a cycle later, for M4_LDP's entries: nothing is dispatched
                                                  // by then, and the loads left in M1 are older than what it frees
                                                  // (Vivado run 16: restore_rob -> knb -> sqf -> q_y)
    logic                 sw_v;                   // the store pipe's EX + 1 (below)
    logic [SQW-1:0]       sw_idx;
    logic [PAW-1:3]       sw_pa;                  // (untranslated)
    logic                 sw_rt;                  // a second look-up of the DTLB, no write (S3.2)
    logic                 sqt_v;                  // EX + 2: its page
    logic [SQW-2:0]       sc_idx;
    logic [PAW-1:12]      sc_ppn;
    logic [7:0]           sw_be;
    logic [63:0]          sw_data;
    logic                 ser_b, ser_n, ser_d;    // a serial µop dispatched, not done; done (M4_SER)
    logic                 sq_e;                   // the store queue has nothing committed left
    logic                 sqc_v, dr_p;            // a drained store freed (a cycle after its write)
    logic [1:0]           cst_n;
    logic [1:0]           st_n;                   // the group's stores (at most 2)
    assign st_n   = 2'(d_isst[0]) + 2'(d_isst[1]) + 2'(d_isst[2]);
    assign sqa_v  = ds_take && (|d_isst);
    assign sqa2_v = ds_take && (d_isst[0] + d_isst[1] + d_isst[2]) == 2'd2;
    always_comb begin
        sqf = '0;
        for (int i = 0; i < SQN; i++) begin
            logic u;                              // committed .. tail: not committed
            u = ((4'(i) - sq_cmt[SQW-2:0]) < 4'(sq_tail - sq_cmt) || (sq_tail - sq_cmt) == SQW'(SQN))
                && !sqf_q[i];                     // (freed already, sq_tail not yet back)
            sqf[i] = u && (flush || (restore && (sq_rob[i] - restore_rob - RW'(1)) < knb));
        end
    end
    always_ff @(posedge clk) begin
        for (int k = 0; k < W; k++) if (ds_take && d_isst[k]) sq_rob[d_sqt[k][SQW-2:0]] <= disp_rob[k];
        if (sqt_v) sq_pn[sc_idx] <= sc_ppn;
        if (sw_v && !sw_rt) begin
            sq_pa[sw_idx[SQW-2:0]] <= sw_pa[11:3]; sq_be[sw_idx[SQW-2:0]] <= sw_be; sq_data[sw_idx[SQW-2:0]] <= sw_data;
        end
    end
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            sq_head <= '0; sq_rd <= '0; sq_cmt <= '0; sq_tail <= '0; sq_ok <= 1'b1; dr_p <= 1'b0; sqf_q <= '0; sqf_l <= '0; ser_b <= 1'b0; sq_e <= 1'b1;
        end else begin
            logic [SQW-1:0] h, c, t, tn;
            h  = sq_head + SQW'(sqc_v);
            c  = sq_cmt + SQW'(cst_n);
            tn = sq_tail + SQW'(sqa_v) + SQW'(sqa2_v);  // (no restore, no flush)
            // a restore takes sq_tail back a cycle later, from sqf's register: nothing is
            // dispatched in that cycle (the rename's output is empty after a restore), and
            // sqf leaves out what is freed already, so a second restore then counts only its
            // own (Vivado runs 12 to 14: restore_rob -> knb -> sqf -> popcount -> sq_tail)
            if (flush)     t = c;
            else if (rp_v) t = sq_tail - SQW'($countones(sqf_q));
            else           t = tn;
            sqf_q <= (restore && !flush) ? sqf : '0;
            sqf_l <= sqf;
            sq_head <= h; sq_cmt <= c; sq_tail <= t;
            // (on a restore or flush from the tail before it: never more than after, so the
            // room is at most under-counted for a cycle. Vivado run 10: restore_rob -> knb ->
            // sqf -> popcount -> t -> sq_ok was the worst path; run 11: still, with t's mux
            // written after the choice, so the choice is made between tn and sq_tail alone)
            // (the room beside the dispatch decision, which chooses last)
            sq_ok   <= ((restore || flush || !ds_take) ? sq_tail - h <= SQW'(SQN - 2)
                                                       : sq_tail + SQW'(st_n) - h <= SQW'(SQN - 2)) && !ser_n;
            ser_b   <= ser_n;
            sq_e    <= h == c;
            sq_rd   <= sq_rd + SQW'(dr_v && dr_take);
            dr_p    <= dr_done;
        end
    assign ser_n   = (ds_take && ds_ser) || (ser_b && !ser_d && !restore && !flush);
    assign cst_n   = cmt_st_n;
    assign sqc_v   = dr_p;
    assign dr_v    = sq_rd != sq_cmt && !dr_hold;
    assign dr_pa   = {sq_pn[sq_rd[SQW-2:0]], sq_pa[sq_rd[SQW-2:0]]};
    assign dr_be   = sq_be[sq_rd[SQW-2:0]];
    assign dr_data = sq_data[sq_rd[SQW-2:0]];

    //-----------------------------------------------------------------------
    // issue: the grants' payload into M4_EXU's RF stage registers
    //-----------------------------------------------------------------------
    logic [2:0]                    rf0_fk;            // port 0's FK_*; its value from the FP side, from M4_VFE
    logic [63:0]                   fi_d, vx_d;
    logic [NA-1:0]                 rf_v, rf_word, rf_uw, rf_wr, rf_br, rf_jmp;
    logic [NA-1:0][63:0]           rf_link;
    logic [NA-1:0][VA-1:1]         rf_lpc;
    logic [NA-1:0]                 rf_lrvc;
    // a jump's link, pc + length: added after the RF stage's registers (M4_EXU registers it
    // into EX), not after the payload's 24:1 read (openXC7: 56.2 -> 48.3 MHz with it there)
    always_comb
        for (int p = 0; p < NA; p++) begin
            logic [VA-1:1] l;
            l = rf_lpc[p] + (rf_lrvc[p] ? (VA-1)'(1) : (VA-1)'(2));
            rf_link[p] = (p == 0 && rf0_fk == FK_FI) ? fi_d : (VEC && p == 0 && rf0_fk == FK_XV) ? vx_d : {{(64-VA){l[VA-1]}}, l, 1'b0};
        end
    // the resolution's fields beside a µop: RF -> EX -> r_ex
    typedef struct packed {
        logic                br, jr, pt;
        logic [VA-1:1]       bx;
        logic [CW-1:0]       ck;
        logic [FW-1:0]       ftq;
    } bri_t;
    bri_t [NA-1:0]                 rf_bi, ex_bi, rx_bi;
    logic [NA-1:0][5:0]            rf_op;
    logic [NA-1:0][1:0]            rf_shift, rf_use;
    logic [NA-1:0][TAGW-1:0]       rf_dst;
    logic [NA-1:0][2:0]            rf_brop;
    logic [NA-1:0][1:0][TAGW-1:0]  rf_src;
    // (no synchronous reset from its zeros: Vivado run 14: the grant's index -> a_sel's read
    // -> 38 reset pins; as data it costs no more levels and a FF's D needs less set-up)
    (* extract_reset = "no" *) logic [NA-1:0][1:0][63:0] rf_const;
    logic [NA-1:0][RW-1:0]         rf_rob, ex_rob, rx_rob;
    logic [NA-1:0]                 ex_v, rx_v;
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) rf_v <= '0;
        else        rf_v <= g_v[NA-1:0] & ~{NA{k_v}};           // (k_v: the take-back's grants squashed)
    // port p reads its own queue's 8 entries only (g_idx[p] = p*EA + i): an 8:1 mux, not
    // one over all of iq (Vivado run 20, impl 2: the age choice -> the grant's index,
    // fan-out 143 -> rf_const)
    localparam int EAW = $clog2(EA);
    function automatic logic [IDXW-1:0] gq(input int p, input logic [IDXW-1:0] i);
        return IDXW'(p*EA) + IDXW'(i[EAW-1:0]);
    endfunction
    always_ff @(posedge clk)
        for (int p = 0; p < NA; p++) begin
            iqp_t e;
            e = iq[gq(p, g_idx[p])];
            rf_op[p]       <= e.jmp ? 6'd0 : e.op;          // (a jump: add, ALU_ADD)
            rf_word[p]     <= e.word;
            rf_uw[p]       <= e.uw;
            rf_shift[p]    <= e.shift;
            rf_wr[p]       <= e.wr && e.xk == X_NONE;   // (x0: written by M4_X0)
            rf_dst[p]      <= e.dst;
            rf_use[p]      <= e.use_;
            rf_src[p]      <= e.src;
            rf_const[p][0] <= (e.a_sel == A_PC) ? {{(64-VA){e.pc[VA-1]}}, e.pc, 1'b0} : 64'd0;
            rf_const[p][1] <= e.br ? 64'd0 : (p == 0 && e.xk != X_NONE) ? {{(64-XIB){1'b0}}, e.imm[XIB-1:0]}   // (x0: imm[5:0] only, but for vsetvli)
                                           : {{32{e.imm[31]}}, e.imm};   // (a branch's rs2 x0: 0)
            rf_br[p]       <= e.br;
            rf_brop[p]     <= e.brop;
            rf_jmp[p]      <= e.jmp || (p == 0 && (e.fk == FK_FI || (VEC && e.fk == FK_XV)));   // (FP to integer: the value as a link)
            rf_lpc[p]      <= e.pc;
            rf_lrvc[p]     <= e.rvc;
            rf_rob[p]      <= e.rob;
            rf_bi[p]       <= '{br: e.br, jr: e.jr, pt: e.pt, bx: e.bx, ck: e.ck, ftq: e.ftq};
        end
    // port 0: an x0 µop's own fields (RF, then EX)
    logic [1:0]        rf0_xk, ex0_xk;
    logic [3:0]        rf0_mop, ex0_mop;
    logic              rf0_xwr, ex0_xwr, ex0_xv, ex0_word, ex0_uw;
    logic [IDXW-1:0]   rf0_idx, ex0_idx;
    logic [5:0]        ex0_op;
    logic [TAGW-1:0]   ex0_dst;
    // integer to FP: the operand out of EX, to M4_FPC a cycle later
    logic [FQW-1:0]    rf0_fi, ex0_fi, if_idx;
    logic              ex0_fv, if_v, ex0_vv, iv_x;      // (iv_x: to M4_VFE)
    logic [63:0]       if_d;
    logic [1:0][63:0]  x0_op;
    always_ff @(posedge clk) begin
        iqp_t e;
        e = iq[gq(0, g_idx[0])];
        rf0_xk  <= e.xk;
        rf0_fk  <= e.fk;    rf0_fi <= e.fi;    ex0_fi <= rf0_fi;
        if_idx  <= ex0_fi;  if_d   <= x0_op[0];
        rf0_mop <= e.mop;
        rf0_xwr <= e.wr;
        rf0_idx <= g_idx[0];
        ex0_xk  <= rf0_xk;  ex0_mop <= rf0_mop; ex0_xwr <= rf0_xwr; ex0_idx <= rf0_idx;
        ex0_op  <= rf_op[0]; ex0_word <= rf_word[0]; ex0_uw <= rf_uw[0]; ex0_dst <= rf_dst[0];
    end
    // the kill in RF: a restore now, or in the cycle of the grant (rp_*), or a flush
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin rp_v <= 1'b0; rp_f <= 1'b0; end
        else        begin rp_v <= restore; rp_f <= flush; end
    always_ff @(posedge clk) begin rp_rob <= restore_rob; rp_nb <= knb; end
    logic          rf0_ok;
    assign rf0_ok = !flush && !rp_f && !(restore && (rf_rob[0] - restore_rob - RW'(1)) < knb)
                                    && !(rp_v    && (rf_rob[0] - rp_rob      - RW'(1)) < rp_nb);
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin ex0_xv <= 1'b0; ex0_fv <= 1'b0; if_v <= 1'b0; ex0_vv <= 1'b0; iv_x <= 1'b0; end
        else begin
            ex0_xv <= rf_v[0] && rf0_xk != X_NONE && rf0_ok && !k_v;
            ex0_fv <= rf_v[0] && rf0_fk == FK_IF && rf0_ok && !k_v;
            if_v   <= ex0_fv && !k_v;
            ex0_vv <= VEC && rf_v[0] && rf0_fk == FK_VX && rf0_ok && !k_v;
            iv_x   <= ex0_vv && !k_v;
        end

    //-----------------------------------------------------------------------
    // the memory pipes' RF and EX (P1 S2.1)
    //-----------------------------------------------------------------------
    // dropped: younger than a restoring branch (now, or the cycle before: a grant
    // of the restore's cycle), or a flush (now or the cycle before)
    function automatic logic yk(input logic [RW-1:0] r);
        return flush || rp_f || (restore && (r - restore_rob - RW'(1)) < knb)
                             || (rp_v    && (r - rp_rob      - RW'(1)) < rp_nb);
    endfunction
    // the same without this cycle's restore (registers only): for what a dropped
    // load may still do in the restore's cycle, as it is dropped a cycle later by
    // rp_*: M2's kill (its announcement) and the register file's write / bypass. Its
    // register is freed by the restore but not yet given again, and whoever reads it
    // is younger, so dropped too. (Vivado run 12: restore_rob -> knb -> ok_v -> M4_EXU's
    // ld_v -> the operand mux was the normal run's worst path)
    function automatic logic yk_r(input logic [RW-1:0] r);
        return flush || rp_f || (rp_v && (r - rp_rob - RW'(1)) < rp_nb);
    endfunction
    function automatic logic misal(input logic [1:0] size, input logic [2:0] a);
        return |(a & {&size, size[1], |size});
    endfunction
    // the load: RF (the grant's payload registered), then M4_LDP from EX on;
    // its tag through M4_LDP: the entry (k_idx), the ROB index, the write
    typedef struct packed {
        logic [IDXW-1:0] idx;
        logic [RW-1:0]   rob;
        logic            wr;
        logic [1:0]      fs;                      // an FP load's size (1 half, 2 single, 3 double; 0: none)
        logic [TAGW-1:0] dst;
    } ltag_t;
    localparam int LTW = $bits(ltag_t);
    logic            lr_v;
    mqp_t            lr;
    logic [IDXW-1:0] lr_idx;
    logic [SQN-1:0]  lr_old;                      // the older stores: the ring [head, sqt)
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) lr_v <= 1'b0;
        else        lr_v <= g_v[NQA] && !k_v;
    always_ff @(posedge clk) begin lr <= mq[mqi(g_idx[NQA])]; lr_idx <= g_idx[NQA]; end
    always_comb
        for (int i = 0; i < SQN; i++) lr_old[i] = {1'b0, 4'(i) - sq_head[SQW-2:0]} < (lr.sqt - sq_head);
    // the store: RF, EX (address and data from M4_EXU's ports 7 and 8), EX + 1 (sw: into
    // the SQ), EX + 2 (sc: its completion)
    logic            sr_v, se_v, sc_v, swk, sw_at;
    logic            sr_d, se_d, sw_d, sr_2, se_2, sw_2;  // with its data; its second grant, for the data (P1 S2.4)
    mqp_t            sr, se;
    logic [RW-1:0]   sw_rob, sc_rob;
    logic [1:0]      sw_tg;                       // a trigger is on its address: {for stores, for loads} (P1 S3.4)
    logic            sc_tg;
    logic            sw_ma, sc_ma;                // misaligned (P1 S3.1): an exception at its completion
    logic [63:0]     sw_va, sc_va;
    // (declared here for the second look-up below: slang takes no use before the declaration)
    (* ram_style = "distributed" *) logic [63:0] sq_va [SQN];   // the stores' virtual addresses
    logic [63:0]     o_va;                        // a load's, at M4_LDP's output
    logic [63:0]     se_tv;                       // M4_SER: its µop's address
    logic [RW-1:0]   fi_rob;                      // ... and its ROB entry
    // the DTLB for the stores (P1 S3.2)
    logic            d_tr, d_um, sum, mxr;        // the data side is translated, in U mode; mstatus.SUM, MXR
    logic            d_sv;                        // ... by Sv39 (else d_tr is for PMP alone)
    logic            s_hit, sw_ld;                // sw_ld: an LR
    logic [1:0]      sw_nc;                       // its address is none: {an access fault, a page fault}
    logic [PAW-1:12] s_ppn;
    logic [6:0]      s_perm;
    logic [1:0]      s_flt, sc_flt;               // {an access fault, a page fault}
    logic            sc_vv, sc_at, sc_tm, sc_x;   // any of the pipe's; an atomic; a miss; an exception
    logic            ser_tr, ser_tw;              // M4_SER: its µop has an address; to be looked up again
    logic            rt_go, rt_r, rt_b1, rt_b2, rt_ser;
    logic            rt_vt, sw_vt, sc_vt, vt_v, vt_done;  // for M4_VAG (P2 V2)
    logic [63:12]    vt_vpn;
    logic [RW-1:0]   vt_rob;
    logic [6:0]      sc_perm;
    logic [SQW-2:0]  rt_i;
    logic [SQN-1:0]  sqw;                         // the stores with their data that wait for their page
    logic            at_ld;
    logic [1:0]      da_w;                        // the DTLB was written 1, 2 cycles ago
    logic            as_v, al_v;                  // the questions: a store's, a load's
    logic [63:0]     se_va;
    logic [2:0][63:0] mop;                        // M4_EXU's memory operands in EX: load base, store base, data
    assign se_va = mop[1] + {{52{se.imm[11]}}, se.imm};
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin sr_v <= 1'b0; se_v <= 1'b0; sw_v <= 1'b0; sc_v <= 1'b0; sc_vv <= 1'b0; end
        else begin
            sr_v <= g_v[NQA+1] && !k_v;
            se_v <= sr_v && !k_v && !yk(sr.rob);
            sw_v <= (se_v && !k_v && !yk(se.rob)) || rt_go;
            sc_v <= swk && !sw_at && sw_d;
            sc_vv <= swk;
        end
    assign swk = sw_v && !yk(sw_rob);
    always_ff @(posedge clk) begin
        sr <= mq[mqi(g_idx[NQA+1])];
        se <= sr;
        sr_d <= g_sd; se_d <= sr_d; sw_d <= se_d;
        sr_2 <= g_s2; se_2 <= sr_2; sw_2 <= se_2;
        sw_idx <= se.sqt; sw_rob <= se.rob; sw_at <= se.at;
        sw_pa  <= se_va[PAW-1:3];
        case (se.size)
            2'd0:    sw_be <= 8'h01 << se_va[2:0];
            2'd1:    sw_be <= 8'h03 << se_va[2:0];
            2'd2:    sw_be <= 8'h0f << se_va[2:0];
            default: sw_be <= 8'hff;
        endcase
        // (8 bytes are aligned, or not written. vsetvl's rs2, S0's data, beside any rs1 as the address: P2 V1.3)
        sw_data <= (&se.size) ? mop[2] : mop[2] << {se_va[2:0], 3'b000};
        sw_va   <= se_va;
        sw_ma   <= misal(se.size, se_va[2:0]);
        sw_rt   <= rt_go; sw_vt <= rt_go && rt_vt; sc_vt <= sw_vt; sc_perm <= s_perm;
        if (rt_go) begin                         // (a second look-up: what it needs)
            sw_va <= rt_vt ? {vt_vpn, 12'd0} : rt_ser ? se_tv : sq_va[rt_i]; sw_rob <= rt_vt ? vt_rob : rt_ser ? fi_rob : sq_rob[rt_i];
            sw_idx <= {1'b0, rt_i}; sw_at <= rt_ser && !rt_vt; sw_d <= !rt_vt; sw_2 <= 1'b0; sw_ma <= 1'b0;
        end
        sc_ma   <= sw_ma; sc_tg <= sw_tg[1];
        sc_rob  <= sw_rob;
        sc_va   <= sw_va; sc_idx <= sw_idx[SQW-2:0]; sc_at <= sw_at;
        sc_ppn  <= d_tr ? s_ppn : PAW'(sw_va[PAW-1:0]) >> 12;
        sc_tm   <= d_tr && !(|sw_nc) && !s_hit && (sw_at ? ser_tr : !sw_ma);
        sc_flt  <= (|sw_nc) ? sw_nc : s_flt & {2{s_hit && d_tr}};
    end
    // the stores' look-up of the DTLB (P1 S3.2): in EX + 1 from sw_va, checked, its outcome in sc_*
    // no such address (P1 S3.3): not canonical, or, without translation, beyond the memory
    function automatic logic [1:0] va_nc(input logic [63:VA-7] a, input logic t);
        return t ? {1'b0, !(&a[63:VA-1]) && (|a[63:VA-1])} : {|a, 1'b0};
    endfunction
    assign sw_nc = va_nc(sw_va[63:32], d_sv);
    assign sw_ld = sw_at && at_ld;
    assign s_flt = tlb_chk(s_perm, 1'b0, !sw_ld, d_um, sum, mxr);
    assign sqt_v = sc_vv && !sc_at && !sc_tm && !sc_vt;
    assign vt_done = sc_vv && sc_vt && !sc_tm;
    assign sc_x  = sc_ma || (|sc_flt) || sc_tg;
    always_comb begin
        sw_tg = '0;
        for (int i = 0; i < 4; i++) if (tg_a[i] == sw_va) sw_tg = sw_tg | {tg_s[i], tg_l[i]};
    end
    // the stores that wait: their addresses, and the next one to be looked up again, when no
    // question is open (its answer may be theirs) and the last one has come through
    always_ff @(posedge clk) if (sw_v && !sw_rt) sq_va[sw_idx[SQW-2:0]] <= sw_va;
    logic rt_on;                                  // it still waits
    assign rt_on = rt_vt ? vt_v : rt_ser ? ser_tw : sqw[rt_i];
    assign rt_go = rt_r && !se_v && rt_on;
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin sqw <= '0; rt_r <= 1'b0; rt_b1 <= 1'b0; rt_b2 <= 1'b0; end
        else begin
            for (int i = 0; i < SQN; i++)
                if (sqf[i]) sqw[i] <= 1'b0;
                else if (sc_v && sc_idx == 4'(i)) sqw[i] <= sc_tm;
            rt_b1 <= rt_go; rt_b2 <= rt_b1;
            rt_r  <= rt_r ? !rt_go && rt_on
                          : (ser_tw || vt_v || (|sqw)) && !rt_b1 && !rt_b2 && !da_v && !(|da_w);
        end
    always_ff @(posedge clk)
        if (!rt_r) begin
            rt_ser <= ser_tw; rt_vt <= !ser_tw && !(|sqw);
            for (int i = SQN - 1; i >= 0; i--) if (sqw[i]) rt_i <= 4'(i);
        end
    // the question to M4_MMU
    assign as_v = sc_vv && sc_tm;
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin da_v <= 1'b0; da_w <= '0; end
        else begin
            da_w <= {da_w[0], da_done};
            da_v <= !tlb_fl && !da_done && (da_v || ((al_v || as_v) && !(|da_w)));
        end
    always_ff @(posedge clk) if (!da_v) da_vpn <= al_v ? o_va[VA-1:12] : sc_va[VA-1:12];
    // the DTLB's copy of the page asked for: M4_MMU answers two cycles after da_v or later, so it
    // is there by then (P1 8.27: 32 entries far from da_vpn, wires alone missed 10 ns in Vivado run 25)
    logic [VA-1:12] da_vq;
    always_ff @(posedge clk) da_vq <= da_vpn;
`ifndef SYNTHESIS
    always_ff @(posedge clk) if (rst_n && da_done && da_vq != da_vpn) $error("M4_CORE: the DTLB's page");
`endif
    logic [4:0] dt_i;                             // the DTLB's entries, in turn
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n)       dt_i <= '0;
        else if (da_done) dt_i <= dt_i + 5'd1;
    // the load pipe
    logic            o_v, o_ok, o_miss, o_late;
    logic [63:0]     o_data;
    ltag_t           o_tag, l_nt;
    logic            l_nv;
    logic [2:0]      l_stv;
    ltag_t [2:0]     l_stt;
    logic            ok_v;                        // its result, not dropped
    logic            lc_v;                        // its completion (a cycle later)
    logic [RW-1:0]   lc_rob;
    logic            in_v, in_l;                  // M4_SER's results into it
    logic [63:0]     in_d;
    ltag_t           in_tag;
    /* verilator lint_off UNUSEDSIGNAL */
    logic            o_rp, o_tlbm, o2_v, o2_rp;
    logic [PAW-1:0]  o_pa;
    /* verilator lint_on UNUSEDSIGNAL */
    logic            o2_ok;
    logic [63:0]     o2_data;
    ltag_t           o2_tag;
    // a forwarded load (P1 S2.4): known as late at o_late (the take-back), a store's data on o2_* a
    // cycle later (T + 1). It goes back into M2 as a hit: M1 is empty in T + 1 (the grants of T - 2
    // .. T + 1 squashed or not made), so its result comes at T + 3, for a grant of T + 2 (the first
    // after the take-back) two cycles later. Not a device's: its store goes first, then it asks
    logic [63:0]     le_va, l1_va, l2_va;         // its address beside it (EX, M1, M2, the output), misaligned
    logic            l1_tg, l2_tg, o_tg;          // a trigger on it (P1 S3.4)
    always_comb begin
        l1_tg = 1'b0;
        for (int i = 0; i < 4; i++) if (tg_l[i] && tg_a[i] == l1_va) l1_tg = 1'b1;
    end
    logic            l1_ma, l2_ma, o_ma;
    logic            o_x;                         // (l1_nc: as sw_nc) an exception: misaligned, or its page's
    logic [1:0]      l1_nc, l2_flt, o_flt;
    assign l1_nc = va_nc(l1_va[63:32], d_sv);
    logic            o_cf, o_cfq;                     // it waits for a vector store (v_cf): nothing of it (P2 V2)
    always_ff @(posedge clk) begin o_cf <= v_cf; o_cfq <= o_cf; end
    logic            fw_v, o_ucq, k_q;                // k_q: not dropped by then
    assign fw_ok = o2_ok && !o_ucq && !o_cfq;
    assign fw_v  = k_q && fw_ok && !yk_r(o2_tag.rob);
    // (sqw_v without this cycle's restore or flush: the entry of a store dropped now is written, freed
    // a cycle later and empty when given again. Vivado run 16: knb -> swk -> q_dv)
    M4_LDP #(.LU(3), .PAW(PAW), .SQN(SQN), .TAGW(LTW), .EXB(1'b1)) u_ldp (
        .clk(clk), .rst_n(rst_n),
        .i_v(lr_v && !k_v && !yk(lr.rob)), .i_base(64'd0), .i_imm(lr.imm), .i_size(lr.size), .i_sgn(lr.sgn),
        .i_sqold(lr_old), .i_tag({lr_idx, lr.rob, lr.wr, lr.size & {2{lr.fp}}, lr.dst}), .i_bex(mop[0]), .x_va(le_va), .bare(!d_tr), .um(d_um), .sum(sum), .mxr(mxr), .a_nc(l1_nc), .b_flt(l2_flt), .b_cf(v_cf),
        .st_v(l_stv), .st_tag(l_stt), .k_ex(k_v || yk(l_stt[0].rob)), .k_m1(yk(l_stt[1].rob)), .k_m2(yk_r(l_stt[2].rob)),
        .in_v(in_v || fw_v), .in_l(in_l), .in_d(fw_v ? o2_data : in_d), .in_tag(fw_v ? o2_tag : in_tag),
        .n_v(l_nv), .n_tag(l_nt),
        .o_v(o_v), .o_ok(o_ok), .o_miss(o_miss), .o_rp(o_rp), .o_tlbm(o_tlbm), .o_late(o_late),
        .o_data(o_data), .o_pa(o_pa), .o_tag(o_tag),
        .o2_v(o2_v), .o2_ok(o2_ok), .o2_rp(o2_rp), .o2_data(o2_data), .o2_tag(o2_tag),
        .cw_v(dcw_v), .cw_way(dcw_way), .cw_addr(dcw_addr), .cw_be(dcw_be), .cw_data(dcw_data),
        .tw_v(dtw_v), .tw_way(dtw_way), .tw_set(dtw_set), .tw_ppn(dtw_ppn), .tw_valid(dtw_valid),
        .tlb_fl(tlb_fl), .tlbw_v(da_done), .tlbw_idx(dt_i), .tlbw_vpn(da_vq), .tlbw_ppn(da_ppn), .tlbw_valid(1'b1), .tlbw_perm(da_perm),
        .s_vpn(sw_va[VA-1:12]), .s_hit(s_hit), .s_ppn(s_ppn), .s_perm(s_perm),
        .sqa_v(sqa_v), .sqa_idx(sq_tail[SQW-2:0]), .sqa2_v(sqa2_v), .sqa2_idx(sq_tail[SQW-2:0] + 4'd1), .sqf(sqf_l),
        .sqw_v(sw_v && !sw_at && !sw_rt), .sqw_idx(sw_idx[SQW-2:0]), .sqw_pa(sw_pa[11:3]), .sqw_be(sw_be), .sqw_data(sw_data), .sqw_dv(sw_d),
        .sqt_v(sqt_v), .sqt_idx(sc_idx), .sqt_ppn(sc_ppn),
        .sqc_v(sqc_v), .sqc_idx(sq_head[SQW-2:0])
    );
    // the outcome: a hit (or a covering store: never, S2.1's o_late replays) is
    // written and completes; anything else is the take-back (k_v) and the miss
    // register's request
    // the last cycle's restore against the load now at the output, compared while it
    // was in M2 (o_tag is st_tag[2] a cycle later): yk's and yk_r's rp_* term, a
    // register (Vivado run 14: o_tag -> that compare -> ld_v -> M4_EXU's operand mux)
    logic o_rk, o_ld, o_wv;
    always_ff @(posedge clk) o_rk <= restore && (l_stt[2].rob - restore_rob - RW'(1)) < knb;
    assign o_ld  = o_v && !(flush || rp_f || o_rk || (restore && (o_tag.rob - restore_rob - RW'(1)) < knb));
    assign o_wv  = o_v && o_ok && o_tag.wr && !(flush || rp_f || o_rk);      // (yk_r: its write, its bypass)
    // an FP load's result, NaN boxed (P1 S4.2): registers, then written into M4_FPC's
    logic            fl_v;
    logic [FTW-1:0]  fl_t;
    logic [63:0]     fl_d;
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) fl_v <= 1'b0;
        else        fl_v <= o_v && o_ok && (|o_tag.fs) && !(flush || rp_f || o_rk);
    always_ff @(posedge clk) begin
        fl_t <= o_tag.dst[FTW-1:0];
        fl_d <= o_data | {{32{!o_tag.fs[1] || !o_tag.fs[0]}}, {16{!o_tag.fs[1]}}, 16'd0};
    end
    // (a misaligned load is done, with an exception; what it wakes is younger, and dropped by the trap)
    assign ok_v  = o_ld && (o_ok || o_x);
    // (without this cycle's restore: the load dropped now takes back the grants of its shadow all
    // the same, and they go again; its entry is freed by fl now, and nothing enters the queues in
    // the next cycle. Vivado run 17: restore_rob -> o_ld -> k_v -> nr)
    assign k_v   = o_v && !o_ok && !o_x && !(flush || rp_f || o_rk);
    assign al_v  = k_v && o_tlbm;                // (S3.2) its page asked for
    assign k_idx = o_tag.idx;
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) lc_v <= 1'b0;
        else        lc_v <= ok_v && o_tag.idx != '1;             // (M4_SYS's result: completed by fi_v)
    logic       lc_x;
    logic [4:0] lc_c;
    always_ff @(posedge clk) begin lc_rob <= o_tag.rob; lc_x <= o_x; lc_c <= o_tg ? 5'd25 : o_ma ? 5'd4 : o_flt[1] ? 5'd5 : 5'd13; end
    // an uncached load: never in the D$, so a miss here; M4_SER's, not the miss register's
    logic o_uc, u_rel;
`ifdef M4_TRACE
    assign o_uc = uncached(o_pa[39:31]) || o_pa[PAW-1:6] == sim_uc_line;
`else
    assign o_uc = uncached(o_pa[39:31]);
`endif
    always_ff @(posedge clk) o_ucq <= o_uc;
    always_ff @(posedge clk or negedge rst_n) if (!rst_n) k_q <= 1'b0; else k_q <= k_v;
    logic [1:0] o_sz, l2_sz;
    logic       o_sg, l2_sg, l1_sg, le_sg;
    logic [VMW-1:0] le_mt, l1_mt;
    always_ff @(posedge clk) begin le_mt <= lr.vmt; l1_mt <= le_mt; end
    logic [1:0] l1_sz, le_sz;                     // its size and sign beside it: EX, M1, M2, the output
    always_ff @(posedge clk) begin
        l1_va <= le_va; l2_va <= l1_va; o_va <= l2_va;
        l1_ma <= misal(le_sz, le_va[2:0]);
        l2_ma <= l1_ma && !in_v && !fw_v;         // (these go into M2 with M1 empty)
        l2_tg <= l1_tg && !in_v && !fw_v;
        o_ma  <= l2_ma; o_flt <= l2_flt; o_tg <= l2_tg; o_x <= l2_ma || l2_tg || (|l2_flt);
        le_sz <= lr.size; l1_sz <= le_sz; l2_sz <= l1_sz; o_sz <= l2_sz;
        le_sg <= lr.sgn;  l1_sg <= le_sg; l2_sg <= l1_sg; o_sg <= l2_sg;
    end
    logic          fi_v;                          // fence.i's completion
    logic [VA-1:1] fi_next, fi_nx;                // where fetch goes on; the pc after it
    logic [CW-1:0] fi_ck;
    logic [FW-1:0] fi_ftq;
    logic          fi_mp;                         // ... and what is after it is fetched again
    logic          x_v, x_done, x_exc, x_rf, cbze;    // M4_SYS
    logic [2:0]    x_op;
    logic [31:0]   x_inst;
    logic [63:0]   x_q;
    logic          ve_done, ve_exc, ve_ill;       // M4_VELS (P2 V4), for M4_SER as M4_SYS
    logic [4:0]    ve_c;
    logic [63:0]   ve_tv;
    logic [VA-1:1] x_pc;
    logic          irq, ser_act;
    logic [4:0]    irq_code, t_icode;
    logic          se_x;                          // M4_SER: the µop at the head has an exception
    logic [4:0]    se_c;
    // what waits until the vector unit is empty (P2 V1.3): the fences, cbo.zero, the atomics (V2), vsetvl, sfence.vma and
    // satp (V2: the tables may be written by vector stores), and the CSRs of its state and fcsr's (vector FP's flags: V5)
    logic          d_sve, v_e;
    always_comb begin
        logic [11:0] a;
        a = dp[0].inst[31:20];
        d_sve = VEC && (dp[0].sy ? dp[0].yop == Y_VSET || dp[0].yop == Y_VELS || dp[0].yop == Y_SFENCE || (dp[0].yop == Y_CSR && (a[11:4] == 8'h00 || a[11:2] == 10'h308 || a == 12'h180))
                                 : 1'b1);
    end
    logic          s_clv, s_ivv, b_clv, b_ivv, b_xv;  // M4_SER's, M4_DBG's (never both)
    logic [31:0]   b_xi;
    logic [63:0]   b_xs;
    assign cl_v = s_clv || b_clv;
    assign iv_v = s_ivv || b_ivv;
    M4_SER #(.PAW(PAW), .RW(RW), .LTW(LTW), .CW(CW), .FW(FW)) u_ser (
        .clk(clk), .rst_n(rst_n),
        .d_v(ds_take && ds_ser), .d_mem(d_isat[0]), .d_fi(dp[0].fencei), .d_ve(d_sve), .v_e(v_e), .d_sy(dp[0].sy), .d_yop(dp[0].yop), .d_inst(dp[0].inst), .d_op(dp[0].at_op), .d_w(dp[0].mem_size == 2'd2),
        .d_rob(disp_rob[0]), .d_tag({{IDXW{dp[0].sy}}, disp_rob[0], ds_wr[0], 2'd0, ds_dst[0]}), .d_next(d_pcl[0]), .d_ck(ds_ckid), .d_ftq(dp[0].ftq),
        .m_v(swk && sw_at && !sw_rt), .m_ma(sw_ma), .m_tg(sw_tg), .m_va(sw_va), .m_pa(sw_pa), .m_be(sw_be), .m_data(sw_data),
        .m_tr(d_tr), .m_flt(sw_nc), .r_v(sc_vv && sc_at), .r_tm(sc_tm), .r_flt(sc_flt), .r_ppn(sc_ppn), .tw_v(ser_tw), .s_tr(ser_tr),
        .head_v(head_v), .head_rob(head_rob), .sq_e(sq_e), .kv(restore), .kr(restore_rob), .knb(knb), .kf(flush),
        .at_v(at_v), .at_op(at_op), .at_w(at_w), .at_pa(at_pa), .at_be(at_be), .at_data(at_data), .at_done(at_done), .at_q(at_q),
        .cl_v(s_clv), .cl_done(cl_done), .iv_v(s_ivv), .iv_done(iv_done),
        .x_v(x_v), .x_op(x_op), .x_inst(x_inst), .x_done(x_done || ve_done), .x_q(x_q), .x_exc(ve_done ? ve_exc : x_exc), .x_rf(x_rf && !ve_done), .x_pc(x_pc), .cbze(cbze),
        .x_cause(ve_ill ? 5'd2 : ve_c), .x_ill(ve_ill), .x_tv(ve_tv),
        .hold(irq), .cmt(|cmt_v), .act(ser_act), .c_exc(se_x), .c_cause(se_c), .c_tv(se_tv),
        .c_fi(fi_v), .c_mp(fi_mp), .c_rob(fi_rob), .c_next(fi_next), .c_nx(fi_nx), .c_ck(fi_ck), .c_ftq(fi_ftq),
        .u_req(o_ld && !o_ok && !o_x && o_miss && o_uc), .u_rob(o_tag.rob), .u_pa(o_pa), .u_size(o_sz), .u_sgn(o_sg),
        .l1_v(l_stv[1]), .l1_rob(l_stt[1].rob), .lo_v(ok_v), .lo_rob(o_tag.rob), .u_rel(u_rel),
        .ul_v(ul_v), .ul_pa(ul_pa), .ul_size(ul_size), .ul_done(ul_done), .ul_data(ul_data),
        .in_v(in_v), .in_l(in_l), .in_d(in_d), .in_tag(in_tag), .done(ser_d)
    );
    //-----------------------------------------------------------------------
    // the system (P1 S3.1): M4_SYS, the interrupts, what a trap needs
    //-----------------------------------------------------------------------
    // An interrupt is taken before the ROB's head. With irq up M4_SER begins nothing (hold), and
    // what began before (an atomic, a device's load, a CSR write) is seen in ser_act from the
    // next cycle on, until it has committed
    // (rob_stop: the end of a step. Nothing of the new head can have begun)
    assign irq_t = ((irq && !ser_act) || rob_stop) && head_v;
    logic t_hlt;
    always_ff @(posedge clk) begin t_icode <= irq_code; t_hlt <= irq_h || rob_stop; end
    // mtval: of the illegal instructions the first in order, of the misaligned loads and stores the
    // oldest, each kind on its own: the trap's cause says which one is the head's
    logic          td_v, tl_x, ts_x;
    logic [RW-1:0] td_r, tl_r, ts_r;
    logic [31:0]   td_i;
    logic [63:0]   tl_a, ts_a;
    logic          td_k, tl_k, ts_k;              // dropped now
    function automatic logic yr(input logic [RW-1:0] r);
        return restore && (r - restore_rob - RW'(1)) < knb;
    endfunction
    assign td_k = yr(td_r); assign tl_k = yr(tl_r); assign ts_k = yr(ts_r);
    logic          nl, ns;
    // (one dropped in this cycle needs no look: what is younger than it is dropped too)
    assign nl = ok_v && o_x && (!tl_x || (o_tag.rob - head_rob) < (tl_r - head_rob));
    assign ns = sc_v && !sc_tm && sc_x && !(flush || yr(sc_rob)) && (!ts_x || (sc_rob - head_rob) < (ts_r - head_rob));
    logic [W-1:0]  dill;
    always_comb for (int k = 0; k < W; k++) dill[k] = disp_v[k] && dp[k].ill;
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n)     begin td_v <= 1'b0; tl_x <= 1'b0; ts_x <= 1'b0; end
        else if (flush) begin td_v <= 1'b0; tl_x <= 1'b0; ts_x <= 1'b0; end
        else begin
            td_v <= (td_v && !td_k) || (|dill) || se_x;      // (se_x: td_i stays until the trap)
            tl_x <= (tl_x && !tl_k) || nl;
            ts_x <= (ts_x && !ts_k) || ns;
        end
    always_ff @(posedge clk) begin
        if (!td_v) begin
            td_r <= dill[0] ? disp_rob[0] : dill[1] ? disp_rob[1] : disp_rob[2];
            td_i <= dill[0] ? dp[0].inst  : dill[1] ? dp[1].inst  : dp[2].inst;
        end
        if (nl) begin tl_r <= o_tag.rob; tl_a <= o_va; end
        if (ns) begin ts_r <= sc_rob; ts_a <= sc_va; end
        // (a serial one: at the head, nothing behind it)
        if (se_x) begin td_i <= se_tv[31:0]; tl_a <= se_tv; ts_a <= se_tv; end
    end
    /* verilator lint_off UNUSEDSIGNAL */        // (ASID: not compared)
    logic [63:0]   satp;
    /* verilator lint_on UNUSEDSIGNAL */
    logic          mprv;
    logic [1:0]    mpp, epriv;
    logic          x_tlb, tlb_cx, lock;           // emptied by an instruction; by a change between M mode's and the others'
    logic          d_mm, d_nx, f_mm, f_nx;        // checked as M mode's; through the TLB
    assign satp_ppn = satp[43:0];
    assign satp_sv  = satp[63];
    assign tlb_fl   = x_tlb || tlb_cx;
    assign tlb_fk   = !x_tlb;
    assign d_mm     = (priv == 2'b11 ? epriv : priv) == 2'b11;
    assign f_mm     = priv == 2'b11;
    assign d_nx     = !d_mm || lock;
    assign f_nx     = (!f_mm || lock) && !dbg_m;
    assign epriv    = mprv ? mpp : priv;          // (MPRV: in M mode alone)
    assign at_ld    = at_op == AT_LR;
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            d_tr <= 1'b0; d_um <= 1'b0; f_tr <= 1'b0; f_um <= 1'b0; d_sv <= 1'b0;
            d_hm <= 1'b0; f_hm <= 1'b0; tlb_cx <= 1'b0;
        end else begin
            d_tr <= d_nx;
            d_sv <= satp[63] && !d_mm;
            d_um <= satp[63] && (priv == 2'b11 ? epriv : priv) == 2'b00;     // (the entries without translation: not U's)
            f_tr <= f_nx;
            f_um <= satp[63] && priv == 2'b00;
            if (d_nx) d_hm <= d_mm;
            if (f_nx) f_hm <= f_mm;
            tlb_cx <= (d_nx && d_hm != d_mm) || (f_nx && f_hm != f_mm);
        end
    // where the head's exception was: a fetch's at its pc, or at its second half's
    logic [63:0]   t_addr;
    always_comb begin
        logic [VA-1:1] a;
        a = trap_pc + (VA-1)'(td_i[1]);
        case (trap_cause)
            5'd1, 5'd12:       t_addr = {{(64-VA){a[VA-1]}}, a, 1'b0};
            5'd24:             t_addr = {{(64-VA){trap_pc[VA-1]}}, trap_pc, 1'b0};
            5'd4, 5'd5, 5'd13, 5'd25: t_addr = tl_a;
            default:           t_addr = ts_a;
        endcase
        if (vm_x && vm_r == cq && trap_cause != 5'd1 && trap_cause != 5'd12) t_addr = vm_a;
    end
    logic [30:0][3:0] hpm_ev;
    // the vector side (P2 V1.3: M4_VFE)
    logic          vs_vs, vs_we;                  // M4_SYS: vsetvl, a CSR of it
    logic [31:7]   vs_inst;
    logic [63:0]   vs_q, vs_d;
    logic          vm_x;                          // a vector load or store with an exception is there (P2 V2): its place, the address
    logic [RW-1:0] vm_r;
    logic [63:0]   vm_a;
    logic [4:0]    vf_c;
    logic          vf_v, vf_exc, vf_x;            // its completion; an illegal one is there: its instruction, its place
    logic [RW-1:0] vf_rob, vf_xr;
    logic [31:0]   vf_i;
    logic          ff_we, ff_dirty;               // the FP flags of what has committed; an FP register written
    logic [4:0]    ff_set;
    logic          b_run, b_res, b_end, b_ok;
    M4_DBG u_dbg (
        .clk(clk), .rst_n(rst_n),
        .hart_resumereq(hart_resumereq), .hart_halted(hart_halted), .hart_running(hart_running), .hart_resumed(hart_resumed),
        .reg_req(reg_req), .reg_wr(reg_wr), .reg_regno(reg_regno), .reg_size64(reg_size64), .reg_wdata(reg_wdata),
        .reg_ack(reg_ack), .reg_rdata(reg_rdata), .reg_err(reg_err), .mem_wr(dbg_mem_wr),
        .dm(dbg_m), .d_run(b_run), .d_res(b_res), .d_end(b_end), .d_ok(b_ok),
        .x_v(b_xv), .x_inst(b_xi), .x_src(b_xs), .x_done(x_done), .x_q(x_q), .x_exc(x_exc), .fs_off(fs_off),
        .sq_e(sq_e && v_e), .cl_v(b_clv), .cl_done(cl_done), .iv_v(b_ivv), .iv_done(iv_done), .run_i(dbg_i)
    );
    M4_SYS #(.VEC(VEC)) u_sys (
        .clk(clk), .rst_n(rst_n),
        .x_v((x_v && x_op != Y_VELS) || b_xv), .x_op(b_xv ? Y_CSR : x_op), .x_inst(b_xv ? b_xi : x_inst), .x_src(b_xv ? b_xs : at_data), .x_next(fi_nx), .x_done(x_done), .x_q(x_q),
        .x_exc(x_exc), .x_rf(x_rf), .x_pc(x_pc), .x_tlb(x_tlb),
        .t_v(flush), .t_int(!trap), .t_cause(trap_cause), .t_icode(t_icode), .t_hlt(t_hlt), .t_pc(trap_pc),
        .t_inst((vf_x && vf_xr == cq) ? vf_i : td_i), .t_addr(t_addr), .v_v(v_v), .v_pc(v_pc),
        .irq_m_soft(irq_m_soft), .irq_m_timer(irq_m_timer), .irq_m_ext(irq_m_ext), .irq_s_ext(irq_s_ext), .mtime(mtime),
        .irq(irq), .irq_h(irq_h), .irq_code(irq_code), .tg_x(tg_x), .tg_l(tg_l), .tg_s(tg_s), .tg_a(tg_a),
        .d_halt(hart_haltreq), .d_rhalt(hart_resethaltreq), .d_run(b_run), .d_res(b_res), .d_end(b_end), .d_ok(b_ok), .dm(dbg_m), .one(stp),
        .cmt_v(cmt_v), .ff_we(ff_we), .ff_set(ff_set), .ff_dirty(ff_dirty), .frm(frm), .fs_off(fs_off), .hpm_ev(hpm_ev),
        .v_vs(vs_vs), .v_inst(vs_inst), .v_q(vs_q), .v_we(vs_we), .v_d(vs_d), .v_dirty(cmt_vc_n != 2'd0 || ve_done), .vs_off(vs_off),
        .priv(priv), .satp(satp), .sum(sum), .mxr(mxr), .mprv(mprv), .mpp(mpp), .cbze(cbze),
        .lock(lock), .pm_pg(pm_pg), .pm_m(pm_m), .pm_deny(pm_deny)
    );
    // the misses' lines (P1 S2.4: until then one at a time): a ring of MQN, each line once,
    // asked for in order (dm_take), there in order (dm_done). A miss is put in a register
    // (mr_*), then compared with the ring; one that finds it full waits for a release and
    // asks again, as one whose line has just gone from it.
    // A new line 1 to 3 after the last new one (the same page): a stream, its next 2 lines
    // asked for as well (pf_*; through mr_* when no miss is there, only with 2 free places
    // left for the loads); a line there already costs the miss handler 3 cycles
    localparam int MQN = 8, MQW = $clog2(MQN);
    logic [PAW-1:6]   ml [MQN];
    logic [MQN-1:0]   mlv;
    logic [MQW-1:0]   ml_h, ml_r, ml_t;           // there next, asked for next, free
    logic [MQW:0]     ml_n;                       // not asked for yet
    logic             mr_go, ml_w;                // a new line; a miss turned away by a full ring
    logic [PAW-1:6]   mr_pa, lm;                  // the last new line of a load
    logic             mr_p, pf_st;                // a prefetch's line in mr_pa; a stream
    logic [1:0]       pf_n;                       // the lines still to ask for
    logic [PAW-1:6]   pf_pa;
    logic [5:0]       pf_df;
    logic             ml_rm;                      // 2 free places at least
    assign ml_rm = !mlv[ml_t] && !mlv[ml_t + MQW'(1)] && !mlv[ml_t + MQW'(2)];
    assign pf_df = mr_pa[11:6] - lm[11:6];
    assign pf_st = mr_pa[PAW-1:12] == lm[PAW-1:12] && mr_pa[11:6] > lm[11:6] && pf_df <= 6'd3;
    always_comb begin
        logic hit;
        hit = 1'b0; mr_id = '0;
        for (int i = 0; i < MQN; i++) if (mlv[i] && ml[i] == mr_pa) begin hit = 1'b1; mr_id = mr_id | 3'(i); end
        if (!hit) mr_id = ml_t;
        mr_go = (mr_v || (mr_p && ml_rm)) && !hit && !mlv[ml_t];
        mr_f  = !hit && mlv[ml_t];
    end
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin mr_v <= 1'b0; mlv <= '0; ml_h <= '0; ml_r <= '0; ml_t <= '0; ml_n <= '0; dm_v <= 1'b0; ml_w <= 1'b0; mr_p <= 1'b0; pf_n <= '0; end
        else begin
            mr_v <= k_v && o_miss && !o_uc;
            mr_p <= !(k_v && o_miss && !o_uc) && pf_n != '0;
            if (mr_v && mr_go)                                  pf_n <= (pf_st && !(&mr_pa[11:6])) ? 2'd2 : 2'd0;
            else if (!(k_v && o_miss && !o_uc) && pf_n != '0)   pf_n <= (&pf_pa[11:6]) ? 2'd0 : pf_n - 2'd1;
            if (dm_done) begin mlv[ml_h] <= 1'b0; ml_h <= ml_h + MQW'(1); end
            if (mr_go)   begin mlv[ml_t] <= 1'b1; ml_t <= ml_t + MQW'(1); end
            ml_w <= (mr_v && mr_f) || (ml_w && !dm_done);
            if (dm_take) ml_r <= ml_r + MQW'(1);
            ml_n <= ml_n + (MQW+1)'(mr_go) - (MQW+1)'(dm_take);
            dm_v <= (ml_n + (MQW+1)'(mr_go) - (MQW+1)'(dm_take)) != '0;
        end
    always_ff @(posedge clk) begin
        mr_pa <= (k_v && o_miss && !o_uc) ? o_pa[PAW-1:6] : pf_pa;
        if (mr_v && mr_go) begin lm <= mr_pa; pf_pa <= mr_pa + (PAW-6)'(1); end
        else if (!(k_v && o_miss && !o_uc) && pf_n != '0) pf_pa <= pf_pa + (PAW-6)'(1);
        if (mr_go) ml[ml_t] <= mr_pa;
    end
    assign dm_pa = ml[ml_r];
    // the release: a refill done or a store drained, RLD cycles late (a load whose
    // look-up came before the change is blocked by then: blk is set 2 cycles after
    // its k_v, its look-up 3 before)
    localparam int RLD = 6;
    logic [RLD-1:0] rl_q;
    logic [RLD-1:0][3:0] ld_q;                    // a line's, for the loads that wait for it
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin rl_q <= '0; ld_q <= '0; end
        else begin
            rl_q    <= {rl_q[RLD-2:0], (dm_done && ml_w) || sqc_v || u_rel || da_done || v_rel};
            ld_q    <= {ld_q[RLD-2:0], {dm_done, ml_h}};
            rl_q[2] <= rl_q[1] || (swk && sw_2);     // (a store's data, P1 S2.4: the look-up is in M1, not EX: 4 cycles late)
        end
    assign rl = rl_q[RLD-1];
    assign rl_lv = {dm_soon, ld_q[RLD-1][3]};
    assign rl_li = {ml_h, ld_q[RLD-1][2:0]};

    //-----------------------------------------------------------------------
    // execute
    //-----------------------------------------------------------------------
    /* verilator lint_off UNUSEDSIGNAL */
    logic [NA-1:0]             br_v;
    logic [NA-1:0][63:0]       br_s;
    /* verilator lint_on UNUSEDSIGNAL */
    logic [NA-1:0]             br_take;
    logic [NA-1:0]             r_v;
    logic [NA-1:0][TAGW-1:0]   r_t;
    logic [NA-1:0][63:0]       r_d;
    logic                      x0_nv, x_cv;
    logic [TAGW-1:0]           x0_nt;
    logic [63:0]               x0_d;
    logic [RW-1:0]             x_crob;

    logic [63:0]               sd_d;             // an FP store's data (M4_FPC)
    M4_EXU #(.TAGW(TAGW), .NA(NA), .NBR(NA)) u_exu (
        .clk(clk), .rst_n(rst_n),
        .rf_v(rf_v), .rf_op(rf_op), .rf_word(rf_word), .rf_uw(rf_uw), .rf_shift(rf_shift), .rf_wr(rf_wr),
        .rf_dst(rf_dst), .rf_br(rf_br), .rf_brop(rf_brop), .rf_jmp(rf_jmp), .rf_link(rf_link), .rf_use(rf_use), .rf_src(rf_src), .rf_const(rf_const),
        .rf_muse({sr.use_[1], sr.use_[0], lr.use_[0]}), .rf_msrc({sr.src[1], sr.src[0], lr.src[0]}), .rf_mconst({sd_d & {64{sr.fp}}, 128'd0}),
        .ld_nv(l_nv && l_nt.wr), .ld_nt(l_nt.dst), .ld_v(o_wv), .ld_t(o_tag.dst), .ld_d(o_data),
        .x0_nv(x0_nv), .x0_nt(x0_nt), .x0_d(x0_d),
        .mop(mop), .x0_op(x0_op), .r_v(r_v), .r_t(r_t), .r_d(r_d), .br_v(br_v), .br_take(br_take), .br_s(br_s)
    );

    M4_X0 #(.TAGW(TAGW), .RW(RW), .IDXW(IDXW)) u_x0 (
        .clk(clk), .rst_n(rst_n),
        .ex_v(ex0_xv), .ex_sq(k_v), .ex_k(ex0_xk), .ex_op(ex0_op), .ex_word(ex0_word), .ex_uw(ex0_uw), .ex_mop(ex0_mop),
        .ex_wr(ex0_xwr), .ex_dst(ex0_dst), .ex_rob(ex_rob[0]), .ex_idx(ex0_idx), .ex_ab(x0_op),
        .kv(restore), .kr(restore_rob), .knb(knb), .kf(flush),
        .b0(x_b0), .xw_v(x_wv), .xw_idx(x_widx),
        .x0_nv(x0_nv), .x0_nt(x0_nt), .x0_d(x0_d), .c_v(x_cv), .c_rob(x_crob)
    );

    //-----------------------------------------------------------------------
    // the FP side (P1 S4.2)
    //-----------------------------------------------------------------------
    logic [W-1:0][4:0]         f_op, f_li;
    logic [W-1:0][1:0]         f_fmt, f_dfmt, f_fk;        // (FK_IF, FK_FI: 2 bits)
    logic [W-1:0][2:0]         f_rm, f_use;
    logic [W-1:0]              f_sg, f_iw, f_fst;
    logic [W-1:0][SQW-2:0]     f_sq;
    logic [W-1:0][IDXW-1:0]    f_ix;
    logic [1:0]                fc_v;
    logic [1:0][RW-1:0]        fc_rob;
    logic [W-1:0][W-1:0]       fst_ps;           // (fst_q stays when a restore empties DS)
    always_comb for (int b = 0; b < W; b++) fst_ps[b] = fst_q.ps[b] & ds_v;
`ifdef M4_TRACE
    logic [2:0]          ft_v;
    logic [2:0][FTW-1:0] ft_t;
    logic [2:0][63:0]    ft_d;
`endif
    always_comb
        for (int k = 0; k < W; k++) begin
            f_op[k] = dp[k].fop; f_li[k] = dp[k].inst[19:15]; f_fmt[k] = dp[k].ffmt; f_dfmt[k] = dp[k].fdfmt; f_fk[k] = dp[k].fk[1:0];
            f_rm[k] = dp[k].frm; f_use[k] = dp[k].fuse; f_sg[k] = dp[k].fisg; f_iw[k] = dp[k].fiw; f_fst[k] = dp[k].fst;
            f_sq[k] = d_sqt[k][SQW-2:0]; f_ix[k] = d_idx[k];
        end
    M4_FPC #(.W(W), .EB(FEB), .TAGW(FTW), .RW(RW), .SQI(SQW-1), .IDXW(IDXW)) u_fpc (
        .clk(clk), .rst_n(rst_n),
        .d_tk(ds_take), .d_ps(fst_ps), .d_wr(ds_v & fds_wr), .d_dst(fds_dst), .d_use(f_use), .d_src(fds_src),
        .d_op(f_op), .d_fmt(f_fmt), .d_dfmt(f_dfmt), .d_rm(f_rm), .d_isg(f_sg), .d_iw(f_iw), .d_fk(f_fk), .d_st(f_fst), .d_li(f_li),
        .d_rob(disp_rob), .d_sq(f_sq), .d_ix(f_ix), .d_idx(fq_idx), .b_f1(fq_f1), .b_lt(fq_lt),
        .i_v(if_v), .i_idx(if_idx), .i_d(if_d), .l_v(fl_v), .l_t(fl_t), .l_tn(o_tag.dst[FTW-1:0]), .l_d(fl_d),
        .x0_v(fx_v[0]), .x0_idx(fx_idx[0]), .x1_v(fx_v[1]), .x1_idx(fx_idx[1]),
        .fi_a(rf0_idx[2:0]), .fi_d(fi_d), .sd_a(sr.sqt[SQW-2:0]), .sd_d(sd_d),
        .c_v(fc_v), .c_rob(fc_rob),
        .cmt_v(cmt_v & ~{W{flush}}), .cmt_wf(cmt_wr & cmt_fp), .cmt_ff(cmt_ff), .cmt_p(cq), .ff_we(ff_we), .ff_set(ff_set), .ff_dirty(ff_dirty),
        .kv(restore), .kr(restore_rob), .knb(knb), .kf(flush)
`ifdef M4_TRACE
        , .tr_wv(ft_v), .tr_wt(ft_t), .tr_wd(ft_d)
`endif
    );

    //-----------------------------------------------------------------------
    // the vector side (P2 V1.3): the queue of the vector instructions, vl and vtype, the unit behind it
    //-----------------------------------------------------------------------
    if (VEC) begin : g_vec
        logic [31:7]     vi;
        logic            vx, vo, vm, vs;
        logic [SQW-1:0]  vq;
        logic [RW-1:0]   vr;
        logic [IDXW-1:0] vj;
        always_comb begin
            vi = '0; vx = 1'b0; vr = '0; vj = '0; vm = 1'b0; vs = 1'b0; vq = '0;
            for (int k = 0; k < W; k++) if (d_isv[k]) begin
                vi = vi | dp[k].inst[31:7]; vx = vx | (dp[k].fk == FK_VX); vr = vr | disp_rob[k]; vj = vj | d_idx[k];
                vm = vm | !dp[k].inst[6]; vs = vs | dp[k].inst[5]; vq = vq | d_sqt[k];
            end
            // the checkpoint of the group is a younger uop's
            vo = (d_isv[0] && |(ds_v[2:1] & ds_ck[2:1])) || (d_isv[1] && ds_v[2] && ds_ck[2]);
        end
        M4_VFE #(.NL(NVL), .RW(RW), .CW(CW), .IDXW(IDXW), .PAW(PAW), .SQW(SQW), .MW(VMW)) u_vfe (
            .clk(clk), .rst_n(rst_n),
            .d_v(|d_isv), .d_tk(ds_take), .d_inst(vi), .d_mem(vm), .d_st(vs), .d_sqt(vq), .d_x(vx), .d_rob(vr), .d_idx(vj), .d_ck(|(ds_v & ds_ck)), .d_ckid(ds_ckid), .d_cko(vo),
            .d_e(vq_e), .q_f1(vq_f1), .i_v(iv_x), .i_e(if_idx[3:0]), .i_d(if_d),
            .c_v(vf_v), .c_exc(vf_exc), .c_cause(vf_c), .c_rob(vf_rob), .c_ill(vf_x), .c_inst(vf_i), .c_irob(vf_xr), .f_v(vm_x), .f_rob(vm_r), .f_va(vm_a),
            .tr(d_tr), .sv39(d_sv), .um(d_um), .sum(sum), .mxr(mxr), .tlb_fl(tlb_fl), .vt_v(vt_v), .vt_vpn(vt_vpn), .vt_rob(vt_rob),
            .vt_done(vt_done), .vt_dvpn(sc_va[VA-1:12]), .vt_ppn(sc_ppn), .vt_perm(sc_perm),
            .sq_head(sq_head), .sq_rd(sq_rd), .sq_tk(dr_v && dr_take), .dr_hold(dr_hold), .mt(v_mt), .x_ln(l1_va[11:6]), .x_mt(l1_mt), .x_cf(v_cf), .rel(v_rel),
            .pb_v(pb_v), .pb_line(pb_line), .pb_st(pb_st), .pb_rdy(pb_rdy), .pb_done(pb_done), .rd_v(rd_v), .rd_line(rd_line), .d_ok(d_ok),
            .v_v(vq_v), .v_we(v_we), .v_line(v_line), .v_b0(v_b0), .v_b1(v_b1), .v_full(v_full), .v_rdy(v_rdy), .v_wpop(v_wpop), .v_wd(v_wd), .v_wbe(v_wbe),
            .rv_v(rv_v), .rv_d(rv_d),
            .cmt_n(cmt_vc_n), .kv(restore), .kck(restore_ck), .kf(flush),
            .fx_v(fx_v[2]), .fx_idx(fx_idx[2]), .x_d(vx_d),
            .s_vs(vs_vs), .s_inst(vs_inst), .s_a(se_tv), .s_b(at_data), .s_q(vs_q), .s_we(vs_we), .s_d(vs_d), .idle(v_e),
            .e_st(x_v && x_op == Y_VELS), .e_inst(x_inst), .e_done(ve_done), .e_exc(ve_exc), .e_ill(ve_ill), .e_cause(ve_c), .e_tv(ve_tv)
        );
`ifdef M4_TRACE
        logic [31:0] vnc;                         // the vector instructions committed
        always_ff @(posedge clk or negedge rst_n)
            if (!rst_n) begin vnc <= '0; tr_vn <= '0; tr_vv <= 1'b0; end
            else begin
                vnc   <= vnc + 32'(cmt_vc_n) + 32'(ve_done && !ve_exc);
                tr_vv <= v_e && vnc != tr_vn;
                if (v_e) tr_vn <= vnc;
            end
        // (a beat's word: {register, beat}; its bit 0 the bank)
        for (genvar g = 0; g < NVL; g++) begin : g_tg
            for (genvar b = 0; b < 256 / 64 / NVL; b++) begin : g_tb
                for (genvar k = 0; k < 8; k++) begin : g_tk
                    localparam int NB = 256 / 64 / NVL;
                    always_ff @(posedge clk) if (v_e && vnc != tr_vn)
                        for (int r = 0; r < 32; r++)
                            tr_vrf[r][64*(b*NVL + g) + 8*k +: 8] <= u_vfe.u_vu.g_ln[g].u_ln.g_bk[b % 2].g_by[k].m[(r*NB + b) / 2];
                end
            end
        end
`endif
    end else begin : g_vec
        assign vq_e = '0; assign vq_f1 = 1'b1; assign vf_v = 1'b0; assign vf_exc = 1'b0; assign vf_rob = '0; assign vf_i = '0; assign vf_xr = '0;
        assign fx_v[2] = 1'b0; assign fx_idx[2] = '0; assign vx_d = '0; assign vs_q = '0; assign v_e = 1'b1; assign vf_x = 1'b0;
        assign ve_done = 1'b0; assign ve_exc = 1'b0; assign ve_ill = 1'b0; assign ve_c = '0; assign ve_tv = '0;
        assign vf_c = '0; assign vm_x = 1'b0; assign vm_r = '0; assign vm_a = '0; assign vt_v = 1'b0; assign vt_vpn = '0; assign vt_rob = '0;
        assign dr_hold = 1'b0; assign v_mt = '0; assign v_cf = 1'b0; assign v_rel = 1'b0; assign d_ok = 1'b1;
        assign pb_v = 1'b0; assign pb_line = '0; assign pb_st = 1'b0; assign vq_v = 1'b0; assign v_we = 1'b0; assign v_line = '0;
        assign v_b0 = '0; assign v_b1 = '0; assign v_full = 1'b0; assign v_wd = '0; assign v_wbe = '0;
`ifdef M4_TRACE
        assign tr_vv = 1'b0; assign tr_vn = '0; assign tr_vrf = '0;
`endif
    end

    assign obs_cmt_v = cmt_v;
    assign obs_cmt_pc = cmt_pc;
    assign obs_wb_v = r_v;
    assign obs_wb_d = r_d;

    // a µop's own valid and ROB index beside it: RF -> EX -> r_ex
    // (an x0 µop completes from M4_X0, not here)
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin ex_v <= '0; rx_v <= '0; end
        else        begin ex_v <= rf_v & ~{{(NA-1){1'b0}}, rf0_xk != X_NONE || rf0_fk == FK_IF || rf0_fk == FK_VX} & ~{NA{k_v}}; rx_v <= ex_v & ~{NA{k_v}}; end
    always_ff @(posedge clk) begin ex_rob <= rf_rob; rx_rob <= ex_rob; ex_bi <= rf_bi; rx_bi <= ex_bi; end

    // the resolution at r_ex (EX + 1), registered: the completion a cycle later
    logic [NA-1:0]             c_v, c_mp;
    logic [NA-1:0][RW-1:0]     c_rob;
    logic [NA-1:0][CW-1:0]     c_ck;
    logic [NA-1:0][FW-1:0]     c_ftq;
    logic [NA-1:0][VA-1:1]     c_tgt;
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin c_v <= '0; c_mp <= '0; end
        else
            for (int p = 0; p < NA; p++) begin
                c_v[p]  <= rx_v[p];
                c_mp[p] <= rx_v[p] && (rx_bi[p].br ? (br_take[p] != rx_bi[p].pt)
                                                   : rx_bi[p].jr && (br_s[p][VA-1:1] != rx_bi[p].bx));
                // (fence.i: nothing else is in the ALUs then)
                if (p == 0 && fi_v) begin c_v[p] <= 1'b1; c_mp[p] <= fi_mp; end
            end
    always_ff @(posedge clk)
        for (int p = 0; p < NA; p++) begin
            c_rob[p] <= rx_rob[p];
            c_ck[p]  <= rx_bi[p].ck;
            c_br[p]  <= rx_bi[p].br || rx_bi[p].jr;
            c_ftq[p] <= rx_bi[p].ftq;
            c_tgt[p] <= rx_bi[p].jr ? br_s[p][VA-1:1] : rx_bi[p].bx;
            // (a branch predicted taken: bx is the next instruction's address. For be_hist, below)
            c_hx[p]  <= {rx_bi[p].jr | ~rx_bi[p].pt, rx_bi[p].br && rx_bi[p].pt && rx_bi[p].bx[3:1] != 3'd0};
            if (p == 0 && fi_v) begin c_rob[p] <= fi_rob; c_ck[p] <= fi_ck; c_ftq[p] <= fi_ftq; c_tgt[p] <= fi_next; c_br[p] <= 1'b1; c_hx[p] <= 2'b10; end
        end
    // the x0 port's completion: two cycles after its data (X), as ALU 0's
    logic          xc1_v, xc2_v;
    logic [RW-1:0] xc1_rob, xc2_rob;
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin xc1_v <= 1'b0; xc2_v <= 1'b0; end
        else        begin xc1_v <= x_cv; xc2_v <= xc1_v; end
    always_ff @(posedge clk) begin xc1_rob <= x_crob; xc2_rob <= xc1_rob; end
`ifndef SYNTHESIS
    always_ff @(posedge clk) if (rst_n) begin
        if (fw_v && (in_v || in_l || l_stv[1])) $error("M4_CORE: a forwarded load's result into M2 beside another (%b %b %b)", in_v, in_l, l_stv[1]);
        if (ds_take && (|ds_v) && (rp_v || rp_f)) $error("M4_CORE: a dispatch right after a restore or a flush");
        if (ds_ser && |ds_v[W-1:1])  $error("M4_CORE: a serial uop not alone in its group");
        for (int p = 0; p < NA; p++)
            if (g_v[p] && gq(p, g_idx[p]) != g_idx[p]) $error("M4_CORE: ALU port %0d granted outside its queue", p);
        if (fi_v && |rx_v)          $error("M4_CORE: fence.i completes beside an ALU uop");
    end
    // the kill's check: an x0 µop that announces its write (X - 1, the kill's
    // last stage) is still in the ROB (the ROB's state of this cycle: a
    // restore or flush now is the kill's own)
    always_ff @(posedge clk) begin
        logic [RW-1:0] r;
        r = u_x0.f2_ok ? u_x0.f2_rob : u_x0.h_rob;
        if (rst_n && (u_x0.f2_ok || u_x0.ack) && (RW+1)'(RW'(r - u_rob.head[RW-1:0])) >= u_rob.used)
            $error("M4_CORE: the x0 µop of ROB entry %0d writes, not in the ROB", r);
    end
`endif
    always_comb begin
        cmp_v = '0; cmp_rob = '0; cmp_exc = '0; cmp_cause = '0;
        for (int p = 0; p < NA; p++) begin cmp_v[p] = c_v[p]; cmp_rob[p] = c_rob[p]; end
        cmp_v[NA] = xc2_v; cmp_rob[NA] = xc2_rob;
        cmp_v[NA+1] = lc_v; cmp_rob[NA+1] = lc_rob;          // a load
        cmp_exc[NA+1] = lc_x; cmp_cause[NA+1] = lc_c;
        cmp_v[NA+2] = sc_v && !sc_tm; cmp_rob[NA+2] = sc_rob;          // a store
        cmp_exc[NA+2] = sc_x; cmp_cause[NA+2] = sc_tg ? 5'd26 : sc_ma ? 5'd6 : sc_flt[1] ? 5'd7 : 5'd15;
        if (se_x) begin                                      // (a serial µop's: no store is in the pipe then)
            cmp_v[NA+2] = 1'b1; cmp_rob[NA+2] = fi_rob; cmp_exc[NA+2] = 1'b1; cmp_cause[NA+2] = se_c;
        end
        for (int i = 0; i < 2; i++) begin cmp_v[NA+3+i] = fc_v[i]; cmp_rob[NA+3+i] = fc_rob[i]; end    // M4_FPC's
        if (VEC) begin cmp_v[NCMP-1] = vf_v; cmp_rob[NCMP-1] = vf_rob; cmp_exc[NCMP-1] = vf_exc; cmp_cause[NCMP-1] = vf_c; end   // M4_VFE's
        cmp_mp = c_mp; cmp_ck = c_ck; cmp_ftq = c_ftq; cmp_tgt = c_tgt;
    end

    //-----------------------------------------------------------------------
    // the predictors: recovery at a restore, training from commit
    //-----------------------------------------------------------------------
    typedef struct packed {
        logic [VA-1:1] link;                      // pc + length (its last parcel + 1)
        logic [FW-1:0] ftq;
        logic          br, jr, call, ret, pt;
    } bi_t;
    // one write port each (LUT RAM): the group's checkpoint slot chosen first. Flat
    // vectors: an array of a packed struct became flip-flops in Vivado, with a 64:1
    // mux a read port (core run 2: 5.6k FFs, the worst path restore -> the RAS)
    localparam int BIW = $bits(bi_t);
    (* ram_style = "distributed" *) logic [BIW-1:0] bi  [NROB];   // by ROB index: a branch / jalr's (one a group)
    (* ram_style = "distributed" *) logic [VA-1:1]  btg [NROB];   // its target: predicted, the right one at a restore
    logic          bw_ck;
    logic [RW-1:0] bw_a, ba;
    bi_t           bw_e;
    logic [VA-1:1] bw_t, bd;
    always_comb begin
        int k;
        k = ds_ck[0] ? 0 : ds_ck[1] ? 1 : 2;
        bw_ck = ds_take && |(ds_v & ds_ck);
        bw_a  = disp_rob[k];
        bw_e  = '{link: d_pcl[k], ftq: dp[k].ftq, br: dp[k].is_branch, jr: dp[k].is_jalr,
                  call: dp[k].call, ret: dp[k].ret, pt: dp[k].pt};
        bw_t  = d_bx[k];
        ba    = restore ? restore_rob : bw_a;     // (no dispatch in a restore's cycle)
        bd    = restore ? restore_pc  : bw_t;
    end
    always_ff @(posedge clk) begin
        if (bw_ck) bi[bw_a] <= BIW'(bw_e);
        if (bw_ck || restore) btg[ba] <= bd;
    end

`ifndef SYNTHESIS
    always_ff @(posedge clk) begin
        bi_t r;
        r = bi_t'(bi[restore_rob]);
        if (rst_n && restore && (restore_hx[0] != (r.br && r.pt && r.link[3:1] != 3'd0) || (!restore_hx[0] && restore_hx[1] != (r.jr | ~r.pt))))
            $error("M4_CORE: restore_hx");
    end
`endif
    // the recovery: the history before the branch's block and its outcome; the RAS
    // before the block with the jalr's push or pop
    always_comb begin
        bi_t r;
        r = bi_t'(bi[restore_rob]);
        be_hist = '0; be_ras_ptr = '0; be_ras_top = '0;          // (a trap: from nothing)
        if (restore) begin
            // (a mispredicted branch: not pt.) Not taken, and not its block's end: the rest of the
            // block is fetched again with the history it would have had, no bit in between
            // (both bits from the branch itself, through the ROB: not from bi. ASAP7: restore_rob -> bi -> be_hist -> fh)
            be_hist    = restore_hx[0] ? rs_hist : {rs_hist[HL-2:0], restore_hx[1]};
            be_ras_ptr = r.call ? rs_rptr + 4'd1 : r.ret ? rs_rptr - 4'd1 : rs_rptr;
            be_ras_top = r.call ? r.link : r.ret ? rs_rsec : rs_rtop;
        end
    end

    // the FTQ's release held back for the training: a block goes once the commits of its cycle
    // are in the queue (four registers, then rel_c) and its history has been read from the FTQ
    // (at tq_id, an entry of the queue a cycle: tq_hn still to read). (Held until the block was
    // trained, at 1 in 5 cycles for a block that repeats, the FTQ was full and fetch waited)
    localparam int NTQ = 8, TQW = $clog2(NTQ);
    logic [TQW:0]  tq_n;                          // the training queue's entries
    logic [TQW:0]  tq_hn;                         // ... whose history is not read yet
    logic [1:0]    rel_q, rel_q2, rel_q3, rel_q4;
    logic [FW:0]   rel_c;
    always_comb begin
        rel_d = rel_c >= (FW+1)'(2) ? 2'd2 : 2'(rel_c);
        if (tq_hn != '0) begin
            if (tq_id == q_head)               rel_d = 2'd0;
            else if (tq_id == q_head + FW'(1) && rel_d == 2'd2) rel_d = 2'd1;
        end
        if (flush) rel_d = 2'd0;                                 // (the FTQ emptied)
    end
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n)     begin rel_q <= '0; rel_q2 <= '0; rel_q3 <= '0; rel_q4 <= '0; rel_c <= '0; end
        else if (flush) begin rel_q <= '0; rel_q2 <= '0; rel_q3 <= '0; rel_q4 <= '0; rel_c <= '0; end
        else            begin rel_q <= rel_n; rel_q2 <= rel_q; rel_q3 <= rel_q2; rel_q4 <= rel_q3; rel_c <= rel_c + (FW+1)'(rel_q4) - (FW+1)'(rel_d); end

    // commit: the head as a pointer (it moves by commits only); the branches and the
    // indirect jumps (not returns) into the training queue
    typedef struct packed {
        logic [22:4]   blk;                       // the block's address, as far as the tables use it
        logic [FW-1:0] ftq;
        logic [7:0]    br, tk;                    // by parcel: a branch ended there, it was taken
        logic          btb;                       // an indirect jump, its last parcel and target
        logic [2:0]    off;
        logic [VA-1:1] tgt;
    } te_t;
    // (read at commit, registered: bq, bt; what of it is trained, registered: ce / cpush; then into the queue)
    te_t  [W-1:0]   ce;
    logic [W-1:0]   cpush;
    logic [W-1:0][BIW-1:0]  bq;
    logic [W-1:0][VA-1:1]   bt;
    logic [W-1:0]   bqv, bqm;                     // a branch or jalr committed; mispredicted
    always_ff @(posedge clk) begin
        for (int k = 0; k < W; k++) begin
            bq[k] <= bi[cq + RW'(k)];
            bt[k] <= btg[cq + RW'(k)];
        end
        bqm <= cmt_mp;
    end
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) bqv <= '0;
        else        bqv <= cmt_v & (cmt_ck | cmt_mp) & {W{!flush}};
    // the PMU's events (M4_PMU); a serial uop that has a checkpoint too is no branch
    logic [W-1:0]   bqb;
    always_comb for (int k = 0; k < W; k++) begin
        bi_t b;
        b      = bi_t'(bq[k]);
        bqb[k] = bqv[k] && (b.br || b.jr);
    end
    M4_PMU #(.W(W)) u_pmu (
        .clk(clk), .rst_n(rst_n),
        .cmt_v(cmt_v), .ld_n(cmt_ld_n), .st_n(cmt_st_n), .br(bqb), .mp(bqb & bqm), .head_v(head_v), .head_m(head_m),
        .ds_v(ds_v), .ds_ok(ds_take_d), .rob_ok(rob_ok), .sq_ok(sq_ok), .r1_v(|r1_v), .free_ok(free_ok), .ck_ok(ck_ok),
        .restore(restore), .flush(flush), .trap(trap), .v_v(v_v), .kv(k_v), .mem(ev_mem), .dbg(dbg_m), .ev(hpm_ev)
    );
    always_ff @(posedge clk)
        for (int k = 0; k < W; k++) begin
            bi_t b;
            logic [VA-1:1] l;
            logic [7:0]    p;
            b = bi_t'(bq[k]);
            l = b.link - (VA-1)'(1);                             // its last parcel
            p = 8'd1 << l[3:1];
            ce[k] <= '{blk: l[22:4], ftq: b.ftq, br: p & {8{b.br}}, tk: p & {8{b.pt ^ bqm[k]}},
                       btb: b.jr & ~b.ret, off: l[3:1], tgt: bt[k]};
        end
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) cpush <= '0;
        else
            for (int k = 0; k < W; k++) begin
                bi_t b;
                b = bi_t'(bq[k]);
                cpush[k] <= bqv[k] && (b.br || (b.jr && !b.ret)) && !flush;
            end
    // (S2.4, in two steps: the three one after the other in a cycle were 20 levels in openXC7)
    // first the cycle's own: those of one block (neighbours: they are in order) into one entry, the
    // entries packed to the front
    te_t  [W-1:0]   cm, cm_n;
    logic [W-1:0]   cmv, cmv_n;
    always_comb begin
        logic j1, j2, j20;
        te_t [W-1:0] g;
        logic [W-1:0] gv;
        j1  = cpush[0] && cpush[1] && ce[0].ftq == ce[1].ftq;
        j2  = cpush[1] && cpush[2] && ce[1].ftq == ce[2].ftq;
        j20 = cpush[0] && cpush[2] && !cpush[1] && ce[0].ftq == ce[2].ftq;
        // g[k]: the block that ends with k (its last branch's target, every branch's bits)
        g = ce;
        g[1].br = ce[1].br | (ce[0].br & {8{j1}});
        g[1].tk = ce[1].tk | (ce[0].tk & {8{j1}});
        g[2].br = ce[2].br | (ce[1].br & {8{j2}}) | (ce[0].br & {8{(j2 && j1) || j20}});
        g[2].tk = ce[2].tk | (ce[1].tk & {8{j2}}) | (ce[0].tk & {8{(j2 && j1) || j20}});
        gv = {cpush[2], cpush[1] && !j2, cpush[0] && !j1 && !j20};
        cm_n[0] = gv[0] ? g[0] : gv[1] ? g[1] : g[2];
        cm_n[1] = (gv[0] && gv[1]) ? g[1] : g[2];
        cm_n[2] = g[2];
        cmv_n   = {&gv, (gv[0] && gv[1]) || (gv[0] && gv[2]) || (gv[1] && gv[2]), |gv};
    end
    always_ff @(posedge clk) cm <= cm_n;
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) cmv <= '0;
        else        cmv <= cmv_n & {W{!flush}};
    // then the queue, an entry a block: the first goes into the newest entry if that has its block
    // (unless it may be being taken; M4_TRAIN keeps two entries of a block apart). In two steps
    // (ASAP7: tq_wp -> tqe[tq_lp].ftq -> the join -> the counts and the writes): first the places
    // (tq_a: entries given out; tl_ftq: the newest one's block), a cycle later the entries written
    // and counted (tq_n, tq_hn)
    te_t [NTQ-1:0]  tqe;
    logic [TQW-1:0] tq_rp, tq_hp;
    logic [NTQ-1:0] tq_w1, tq_l1, tq_r1;          // the next free entry, the newest one, the head, one-hot
    logic [TQW:0]   tq_a;
    logic [FW-1:0]  tl_ftq;
    logic [1:0]     tq_drop, tq_np, tq_nq;        // (dropped: counted by the bench); the new entries; a cycle later
    logic           t0_v, tq_j;
    logic [W-1:0]   cn, ck_;                      // a new entry; it has room
    assign tq_l1 = {tq_w1[0], tq_w1[NTQ-1:1]};
    assign tq_j  = cmv[0] && tq_a > (TQW+1)'(1) && tl_ftq == cm[0].ftq;
    assign cn    = {cmv[2:1], cmv[0] && !tq_j};
    always_comb begin
        ck_[0] = cn[0] && !tq_a[TQW];
        ck_[1] = cn[1] && (cn[0] ? tq_a < (TQW+1)'(NTQ-1) : !tq_a[TQW]);
        ck_[2] = cn[2] && (cn[0] ? tq_a < (TQW+1)'(NTQ-2) : tq_a < (TQW+1)'(NTQ-1));
        tq_np  = 2'(ck_[0]) + 2'(ck_[1]) + 2'(ck_[2]);
    end
    // the write: per entry, joined or from which of the three
    function automatic logic [NTQ-1:0] tq_rot(input logic [NTQ-1:0] v, input logic [1:0] n);
        logic [2*NTQ-1:0] d;
        d = {v, v} << n;
        return d[2*NTQ-1:NTQ];
    endfunction
    te_t  [W-1:0]        cw;
    logic [NTQ-1:0]      tw_j;
    logic [W-1:0][NTQ-1:0] tw_e;
    always_ff @(posedge clk) begin
        cw <= cm;
        if (ck_[2]) tl_ftq <= cm[2].ftq; else if (ck_[1]) tl_ftq <= cm[1].ftq; else if (ck_[0]) tl_ftq <= cm[0].ftq;
        for (int e = 0; e < NTQ; e++) begin
            if (tw_j[e]) begin
                tqe[e].br  <= tqe[e].br | cw[0].br;
                tqe[e].tk  <= tqe[e].tk | cw[0].tk;
                tqe[e].btb <= cw[0].btb; tqe[e].off <= cw[0].off; tqe[e].tgt <= cw[0].tgt;
            end
            for (int k = 0; k < W; k++) if (tw_e[k][e]) tqe[e] <= cw[k];
        end
    end
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            cq <= '0; tq_rp <= '0; tq_hp <= '0; tq_w1 <= NTQ'(1); tq_r1 <= NTQ'(1); tq_a <= '0; tq_n <= '0; tq_hn <= '0; tq_drop <= '0;
            tq_nq <= '0; tw_j <= '0; tw_e <= '0;
        end else begin
            cq <= cq + RW'(32'(cmt_v[0]) + 32'(cmt_v[1]) + 32'(cmt_v[2]));
            tq_drop <= 2'($countones(cn)) - tq_np;
            if (flush) begin
                tq_rp <= '0; tq_hp <= '0; tq_w1 <= NTQ'(1); tq_r1 <= NTQ'(1); tq_a <= '0; tq_n <= '0; tq_hn <= '0;
                tq_nq <= '0; tw_j <= '0; tw_e <= '0;
            end else begin
                tw_j    <= tq_l1 & {NTQ{tq_j}};
                tw_e[0] <= tq_w1 & {NTQ{ck_[0]}};
                tw_e[1] <= tq_rot(tq_w1, 2'(cn[0])) & {NTQ{ck_[1]}};
                tw_e[2] <= tq_rot(tq_w1, 2'(cn[0]) + 2'd1) & {NTQ{ck_[2]}};
                tq_nq <= tq_np;
                tq_w1 <= tq_rot(tq_w1, tq_np);
                if (t0_v) begin tq_rp <= tq_rp + TQW'(1); tq_r1 <= {tq_r1[NTQ-2:0], tq_r1[NTQ-1]}; end
                // (t0_v is late: both sums, then the choice)
                tq_a  <= t0_v ? tq_a + (TQW+1)'(tq_np) - (TQW+1)'(1) : tq_a + (TQW+1)'(tq_np);
                tq_n  <= t0_v ? tq_n + (TQW+1)'(tq_nq) - (TQW+1)'(1) : tq_n + (TQW+1)'(tq_nq);
                tq_hp <= tq_hp + TQW'(tq_hn != '0);
                tq_hn <= tq_hn + (TQW+1)'(tq_nq) - (TQW+1)'(tq_hn != '0);
            end
        end

    // the queue's head trained (M4_TRAIN), with the history its block was predicted with
    (* ram_style = "distributed" *) logic [HL-1:0] tqh [NTQ];
    always_ff @(posedge clk) if (tq_hn != '0) tqh[tq_hp] <= tq_hist;
    te_t           t0_e;
    always_comb begin
        t0_e = '0;
        for (int e = 0; e < NTQ; e++) t0_e = t0_e | (tqe[e] & {$bits(te_t){tq_r1[e]}});
    end
    assign tq_id = tqe[tq_hp].ftq;
    M4_TRAIN u_train (
        .clk(clk), .rst_n(rst_n),
        .q_v(tq_n != tq_hn && !flush), .q_blk(t0_e.blk), .q_br(t0_e.br), .q_tk(t0_e.tk & t0_e.br),
        .q_btb(t0_e.btb), .q_off(t0_e.off), .q_tgt(t0_e.tgt), .q_hist(tqh[tq_rp]), .q_take(t0_v),
        .tw_v(tw_v), .tw_idx(tw_idx), .tw_d(tw_d), .bw_v(bw_v), .bw_idx(bw_idx), .bw_d(bw_d)
    );

`ifdef M4_PIPE
    always_ff @(posedge clk) if ($test$plusargs("sch")) begin
        for (int k = 0; k < W; k++) if (disp_v[k]) $display("%0d DS%0d pc %h rob %0d idx %0d", pcyc, k, {dp[k].pc, 1'b0}, disp_rob[k], d_idx[k]);
        for (int p = 0; p < NP; p++) if (g_v[p]) $display("%0d G%0d idx %0d rob %0d", pcyc, p, g_idx[p], p < NQA ? iq[g_idx[p]].rob : mq[mqi(g_idx[p])].rob);
        $display("%0d SCH v %b iss %b avl %b nr %b b0 %b q_ok %b k_v %b restore %b", pcyc, u_sch.v, u_sch.iss, u_sch.avl, u_sch.nr, x_b0, q_ok, k_v, restore);
    end
`endif

`ifdef M4_SDEBUG
    int scyc = 0;
    always_ff @(posedge clk) begin
        scyc <= scyc + 1;
        if ($test$plusargs("sys") && (flush || v_v || irq || (|ds_v && !ds_take && scyc % 64 == 0) || ser_act))
            $display("%0d flush %b trap %b c %0d tpc %h v_v %b vpc %h irq %b irq_t %b act %b ser %0d hq %b sq_e %b head %b %0d srob %0d ser_b %b ds %b r1 %b sys %0d u %b%b priv %0d",
                scyc, flush, trap, trap_cause, {trap_pc,1'b0}, v_v, {v_pc,1'b0}, irq, irq_t, ser_act, u_ser.st, u_ser.hq, sq_e, head_v, head_rob, u_ser.s_rob, ser_b, ds_v, r1_v, u_sys.st, u_ser.u_v, u_ser.u_bsy, priv);
    end
`endif

`ifdef M4_MDEBUG
    int mcyc = 0;
    always_ff @(posedge clk) begin
        mcyc <= mcyc + 1;
        for (int k = 0; k < W; k++)
            if (disp_v[k] && d_mq[k]) $display("%0d DS%0d pc %h rob %0d idx %0d ld %b sqt %0d", mcyc, k, {dp[k].pc, 1'b0},
                                               disp_rob[k], d_idx[k], d_isld[k], d_sqt[k]);
        if (g_v[NQA])   $display("%0d GL idx %0d rob %0d", mcyc, g_idx[NQA], mq[mqi(g_idx[NQA])].rob);
        if (g_v[NQA+1]) $display("%0d GS idx %0d rob %0d", mcyc, g_idx[NQA+1], mq[mqi(g_idx[NQA+1])].rob);
        if (o_v) $display("%0d O rob %0d idx %0d ok %b miss %b late %b pa %h yk %b", mcyc, o_tag.rob, o_tag.idx, o_ok, o_miss, o_late, o_pa, !o_ld);
        if (swk) $display("%0d SW idx %0d pa %h be %b", mcyc, sw_idx, {sw_pa, 3'b0}, sw_be);
        if (dm_done || sqc_v || rl) $display("%0d dm_done %b sqc %b rl %b", mcyc, dm_done, sqc_v, rl);
        if (mr_v || dm_take || dm_done || dm_soon) $display("%0d ML miss %b new %b id %0d full %b take %b soon %b done %b head %0d", mcyc, mr_v, mr_go, mr_id, mr_f, dm_take, dm_soon, dm_done, ml_h);
        if (k_v) $display("%0d KV blk %b v %b nr %b", mcyc, u_sch.blk[31:24], u_sch.v[31:24], u_sch.nr[31:24]);
    end
`endif

`ifdef M4_TRACE
    //-----------------------------------------------------------------------
    // the commit-trace port (simulation only)
    //-----------------------------------------------------------------------
    logic [63:0] shadow [1 << TAGW];                  // the register file as M4_EXU writes it
    logic [63:0] fshadow [64];                   // and M4_FPC
    initial for (int i = 0; i < 64; i++) fshadow[i] = 64'd0;
    always_ff @(posedge clk) for (int p = 0; p < 3; p++) if (ft_v[p]) fshadow[ft_t[p]] <= ft_d[p];
    logic [31:0] t_insn [NROB];                  // the instruction of a ROB entry
    logic [RW-1:0] cptr;                         // the head (it moves by commits only)
    initial for (int i = 0; i < (1 << TAGW); i++) shadow[i] = 64'd0;
    logic          t_isst [NROB];                // a store
    logic [63:0]   t_sva [SQN], t_sd [SQN];      // an SQ entry's address and data (low bytes), size
    logic [1:0]    t_ssz [SQN];
    logic [63:0]   sw_va64, sw_d0;
    logic [1:0]    sw_sz;
    always_ff @(posedge clk) begin
        for (int p = 0; p < NA; p++) if (r_v[p]) shadow[r_t[p]] <= r_d[p];
        if (o_wv) shadow[o_tag.dst] <= o_data;
        for (int k = 0; k < W; k++) if (disp_v[k]) begin t_insn[disp_rob[k]] <= dp[k].inst; t_isst[disp_rob[k]] <= disp_st[k]; end
        sw_va64 <= se_va; sw_d0 <= mop[2]; sw_sz <= se.size;
        if (swk && !sw_rt) begin t_sva[sw_idx[SQW-2:0]] <= sw_va64; t_sd[sw_idx[SQW-2:0]] <= sw_d0; t_ssz[sw_idx[SQW-2:0]] <= sw_sz; end
    end
    assign tr_kv    = k_v;
`ifdef M4_PIPE
    // a line a commit: the pc, the cycles of its dispatch, (last) grant, completion and commit, the
    // instruction: as the model's OOO_TL (Plan/model/ooo.h), to compare them
    int pcyc = 0, pf;
    int p_ds [NROB], p_gr [NROB], p_cp [NROB];
    initial pf = $fopen("pipe.txt", "w");
    always_ff @(posedge clk) begin
        pcyc <= pcyc + 1;
        for (int k = 0; k < W; k++) if (disp_v[k]) begin p_ds[disp_rob[k]] <= pcyc; p_gr[disp_rob[k]] <= 0; end
        for (int p = 0; p < NP; p++)
            if (g_v[p] && !k_v) p_gr[p < NQA ? iq[g_idx[p]].rob : mq[mqi(g_idx[p])].rob] <= pcyc;
        for (int c = 0; c < NCMP; c++) if (cmp_v[c]) p_cp[cmp_rob[c]] <= pcyc;
        for (int k = 0; k < W; k++)
            if (cmt_v[k]) $fwrite(pf, "%h %0d %0d %0d %0d %h\n", {cmt_pc[k], 1'b0}, p_ds[cptr + RW'(k)], p_gr[cptr + RW'(k)], p_cp[cptr + RW'(k)], pcyc, t_insn[cptr + RW'(k)]);
        // and where dispatch loses its cycles
        if (restore) s_mp <= 1; else if (ds_take && (|ds_v)) s_mp <= 0;
        if (ds_take && (|ds_v)) s_n[int'(ds_v[0]) + int'(ds_v[1]) + int'(ds_v[2])]++;
        else if (|ds_v) begin
            if (!rob_ok) s_s[0]++;
            else if (!sq_ok) s_s[1]++;
            else if (st_q.n2[3] ? !q_ok[3] : st_q.n1[3] && !q_f1[3]) s_s[2]++;
            else if (!ds_take && !restore && !flush) begin s_s[3]++; for (int q = 0; q < 3; q++) if (st_q.n2[q] ? !q_ok[q] : st_q.n1[q] && !q_f1[q]) s_q[q]++; end
            else s_s[4]++;
        end
        else if (s_mp) s_s[5]++;
        else if (!u_ren.free_ok) s_s[6]++;
        else if (|r1_v && !ck_ok) s_s[7]++;
        else s_s[8]++;
        if (s_mp && !(|ds_v)) ; else begin
            // the front end alone: blocks, overrides, misses; D1 empty; the ends of D1's groups
            if (u_fetch.f5_v) s_f[0]++;
            if (u_fetch.ovr_q) s_f[1]++;
            if (u_fetch.missing) s_f[2]++;
            if (!u_fetch.fq_ok) s_f[3]++;
            if (u_dec.acc && u_dec.nt == 0) s_f[4]++;
            if (!u_dec.acc) s_f[5]++;
            if (u_dec.acc && u_dec.nt != 0) begin
                if (u_dec.ok[2]) s_g[0]++;
                else if (!u_dec.sv[2] && !(u_dec.ok[0] && u_dec.sv[1] && !u_dec.ok[1])) s_g[1]++;   // the window is short
                else s_g[2]++;                                                                        // a rule cut it
            end
        end
    end
    always_ff @(posedge clk) for (int k = 0; k < W; k++) if (cmt_v[k] && cmt_ck[k] === cmt_ck[k] && cmt_mp[k] && $test$plusargs("mp")) $display("MP %h", {cmt_pc[k], 1'b0});
    int s_n [4], s_s [9], s_q [3], s_f [6], s_g [3]; bit s_mp = 0;
    final $display("dispatch-fe: blocks %0d, overrides %0d, missing %0d, FTQ full %0d, D1 empty %0d, waits %0d; groups of 3 %0d, window short %0d, cut %0d",
                   s_f[0], s_f[1], s_f[2], s_f[3], s_f[4], s_f[5], s_g[0], s_g[1], s_g[2]);
    final $display("dispatch: groups of 1 / 2 / 3: %0d %0d %0d; held: ROB %0d, SQ %0d, memory queue %0d, ALU queues %0d (%0d %0d %0d), restore %0d; empty: after a restore %0d, registers %0d, checkpoints %0d, front end %0d",
                   s_n[1], s_n[2], s_n[3], s_s[0], s_s[1], s_s[2], s_s[3], s_q[0], s_q[1], s_q[2], s_s[4], s_s[5], s_s[6], s_s[7], s_s[8]);
`endif
    assign tr_dmiss = mr_go;
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) cptr <= '0;
        else        cptr <= cptr + RW'(32'(cmt_v[0]) + 32'(cmt_v[1]) + 32'(cmt_v[2]));
    assign tr_restore = restore;
    assign tr_train   = |tw_v || bw_v;
    assign tr_tdrop   = tq_drop;
    assign tr_xcap    = u_x0.cap;
    assign tr_xmdu    = u_x0.h_st;
    assign tr_xkill   = 3'(rf_v[0] && rf0_xk != X_NONE && !rf0_ok) + 3'(u_x0.ex_v && !u_x0.ex_sq && !u_x0.cap) + 3'(u_x0.f1_v && !u_x0.f2_n)
                      + 3'(u_x0.f2_v && !u_x0.f2_ok) + 3'(u_x0.hk);
    assign tr_xwait   = u_x0.h_v && u_x0.h_ph == 2'd0 && u_x0.md && !u_x0.hk && u_x0.fix_ex;
    // debug mode and what enters it are not traced
    logic tr_d;
    always_comb begin
        logic [1:0] k;
        k = trap_cause[1:0];
        tr_d = !trap ? t_hlt : trap_cause == 5'd3 && u_sys.eb_on;
        if (trap && trap_cause[4:3] == 2'b11)
            for (int i = 0; i < 4; i++)
                if (tg_a[i] == t_addr && u_sys.t_act[i] && (k == 2'd0 ? tg_x[i] : (k[0] && tg_l[i]) || (k[1] && tg_s[i]))) tr_d = 1'b1;
    end
    always_comb
        for (int k = 0; k < W; k++) begin
            tr_v[k]     = (cmt_v[k] || (k == 0 && flush && !tr_d)) && !dbg_m;
            tr_pc[k]    = flush && k == 0 ? {{(64-VA){trap_pc[VA-1]}}, trap_pc, 1'b0}
                                         : {{(64-VA){cmt_pc[k][VA-1]}}, cmt_pc[k], 1'b0};
            tr_insn[k]  = t_insn[cptr + RW'(k)];
            tr_trap[k]  = flush && k == 0;
            tr_cause[k] = trap ? (trap_cause[4:3] == 2'b11 ? 64'd3 : 64'(trap_cause)) : {1'b1, 63'(t_icode)};
            tr_wr[k]    = cmt_wr[k] && !(flush && k == 0);
            tr_rd[k]    = cmt_arch[k];
            tr_fp[k]    = cmt_fp[k];
            tr_val[k]   = cmt_fp[k] ? fshadow[cmt_new[k][FTW-1:0]] : shadow[cmt_new[k]];
        end
    // an atomic's store (one at a time: its record stays until after its commit)
    logic          ta_v, ta_f;                   // it stores; it is fence / LR / a failed SC
    logic [RW-1:0] ta_rob;
    logic [63:0]   ta_a, ta_d;
    logic [1:0]    ta_sz;
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) ta_v <= 1'b0;
        else if (at_done) begin
            logic [63:0] b;
            b = !at_w ? at_data : at_be[0] ? {{32{at_data[31]}}, at_data[31:0]} : {{32{at_data[63]}}, at_data[63:32]};
            ta_v   <= !(at_op == AT_LR || (at_op == AT_SC && at_q[0]));
            ta_rob <= u_ser.s_rob;
            ta_a   <= {se_tv[63:3], !at_be[0] && at_op != AT_ZERO, 2'b00};
            ta_d   <= at_op == AT_ZERO ? 64'd0 : at_op == AT_SC ? b : amo_calc(at_op, at_q, b);
            ta_sz  <= at_op == AT_ZERO ? 2'd0 : at_w ? 2'd2 : 2'd3;
        end else if (ta_f) ta_v <= 1'b0;
    always_comb begin
        ta_f = 1'b0;
        for (int k = 0; k < W; k++) if (cmt_v[k] && ta_v && (cptr + RW'(k)) == ta_rob) ta_f = 1'b1;
    end
    always_comb begin
        logic [SQW-1:0] q;
        q = sq_cmt;
        for (int k = 0; k < W; k++) begin
            tr_st[k]      = cmt_v[k] && t_isst[cptr + RW'(k)] && !(flush && k == 0);
            tr_st_addr[k] = t_sva[q[SQW-2:0]];
            tr_st_size[k] = t_ssz[q[SQW-2:0]];
            tr_st_data[k] = t_sd[q[SQW-2:0]] & ((t_ssz[q[SQW-2:0]] == 2'd3) ? ~64'd0 : ((64'd1 << (8 << t_ssz[q[SQW-2:0]])) - 64'd1));
            q = q + SQW'(tr_st[k]);
            if (cmt_v[k] && ta_v && (cptr + RW'(k)) == ta_rob) begin
                tr_st[k] = 1'b1; tr_st_addr[k] = ta_a; tr_st_size[k] = ta_sz;
                tr_st_data[k] = ta_sz == 2'd3 ? ta_d : ta_sz == 2'd2 ? {32'd0, ta_d[31:0]} : 64'd0;
            end
        end
    end
`endif

endmodule : M4_CORE
