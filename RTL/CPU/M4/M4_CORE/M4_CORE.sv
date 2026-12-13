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
//              each queue it goes to has room (slot k -> ALU queue k: at most
//              one µop a queue, so q_ok's 2 free entries are enough)
//   M4_ROB     64 entries, commit 3
//   M4_SCHED   3 ALU queues of 8 (the memory queue unused); the payload of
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
//     FTQ's rs_ghist) and the branch's outcome, and the RAS before the block
//     (rs_rptr / rtop / rsec) with the jalr's push (a call) or pop (a return)
//   - at commit (the ROB's cmt_ck / cmt_mp), the branches and the indirect
//     jumps (not returns) go into a queue of 8 (3 a cycle; dropped when it is
//     full; read at commit, registered), one a cycle out to the training: TAGE's entries the block was
//     predicted from (the FTQ's tq_*) updated and written back (the provider's
//     counter; on a misprediction a new entry in the next table: base -> 1,
//     1 -> 2), the BTB written for an indirect jump. The FTQ's release (rel_n)
//     is delayed 10 cycles, so that a block's entry outlives its training
// The ALU ops are M4_ALU's (add / sub / slt(u) / logic / Zba / shifts by an
// immediate / bexti / sext / zext.h / czero).
//
// S1.3, the x0 port (M4_X0 behind ALU 0): the slow ALU (register shifts,
// slli.uw, rotations, min / max, clz / ctz / cpop, rev8, orc.b, bset / bclr /
// binv, bext), mul / mulw (pipelined), and M4_MDU (mulh*, div*, rem*, clmul*)
//   - dispatch: an x0 µop goes to queue 0 (D1 never puts x0 µops in both slots
//     1 and 2: at most 2 a queue); the slow ALU and mul wake at latency 4,
//     M4_MDU's µops from outside (d_lat 0, xw_*), one after the other (d_ser)
//   - issue: through ALU 0's RF and EX writing nothing there (rf_wr 0, no
//     completion of its own); M4_X0 takes its operands after EX's mux
//   - the result on ALU 0's write port (x0_*), queue 0's µops that write in
//     EX held back from that grant (b0); the completion on the ROB's port 3,
//     two cycles after the data as ALU 0's
//   - the kill: an x0 µop younger than a restoring branch (or any at a
//     flush) is dropped in RF / EX here, then in M4_X0, up to its write
//
// The commit-trace port (`ifdef M4_TRACE, simulation only: SIM/M4_CORE's
// TraceSlot): the ROB's commits a cycle after its cmt_* (the value written
// from a shadow of the register file, written as M4_EXU writes it).
//---------------------------------------------------------------------------
module M4_CORE
    import M4_PKG::*;
#(
    parameter logic [VA-1:1] RESET_PC = 38'h4000_0000     // 0x8000_0000
)(
    input  logic               clk,
    input  logic               rst_n,

    // ---- I$ / ITLB misses, refilled from outside (M4_FETCH's ports)
    output logic               miss_v,
    output logic               miss_tlb,
    output logic [VA-1:1]      miss_pc,
    input  logic               miss_done,
    input  logic               icf_v,         // (M4_FETCH's rf_*)
    input  logic [1:0]         icf_way,
    input  logic [8:0]         icf_addr,
    input  logic [127:0]       icf_d,
    input  logic               rt_v,
    input  logic [1:0]         rt_way,
    input  logic [6:0]         rt_idx,
    input  logic [28:0]        rt_d,
    input  logic               tl_v,
    input  logic [4:0]         tl_idx,
    input  logic [55:0]        tl_d,

    // ---- observation (registers of M4_ROB and M4_EXU): the commits and the
    //      values written; nothing else leaves the core before S2's memory, so
    //      the OOC harness (XC7_CORE) takes them to keep the back end
    output logic [2:0]         obs_cmt_v,
    output logic [2:0][VA-1:1] obs_cmt_pc,
    output logic [2:0]         obs_wb_v,
    output logic [2:0][63:0]   obs_wb_d
`ifdef M4_TRACE
    ,
    // ---- the commit-trace port (3 slots, program order, a prefix)
    output logic [2:0]         tr_v,
    output logic [2:0][63:0]   tr_pc,
    output logic [2:0][31:0]   tr_insn,
    output logic [2:0]         tr_trap,
    output logic [2:0][63:0]   tr_cause,
    output logic [2:0]         tr_wr,
    output logic [2:0][4:0]    tr_rd,
    output logic [2:0][63:0]   tr_val,
    output logic               tr_restore,    // a misprediction's restore (counted by the bench)
    output logic               tr_train,      // a training (TAGE or the BTB)
    output logic [1:0]         tr_tdrop,      // branches not trained (the queue full)
    output logic               tr_xcap,       // an x0 µop into M4_X0
    output logic               tr_xmdu,       // ... into M4_MDU
    output logic [2:0]         tr_xkill,      // x0 µops dropped (a restore or flush)
    output logic               tr_xwait       // M4_MDU's write held back by a fixed-latency µop
`endif
);
    localparam int W = 3, HL = 40, NF = 32, FW = 5, NREG = 96, TAGW = 7, NCK = 8, CW = 3;
    localparam int NROB = 64, RW = 6, NCMP = 5, NBR = 3;
    localparam int NQA = 3, EA = 8, EM = 8, NS = NQA*EA + EM, IDXW = $clog2(NS), NP = NQA + 2, QW = $clog2(NQA + 1);
    localparam int NA = 3;
    localparam int LX = 4;                          // the x0 port's fixed latency (M4_X0)

    //-----------------------------------------------------------------------
    // fetch
    //-----------------------------------------------------------------------
    logic               f_v, f_hin, f_taken, f_ovr, fq_ok;
    logic [VA-1:1]      f_pc, f_next;
    logic [127:0]       f_data;
    logic [7:0]         f_st;
    logic [2:0]         f_end;
    logic [HL-1:0]      f_hist, f_ghist;
    logic [15:0]        f_e0;
    logic [31:0]        f_e1, f_e2;
    logic [3:0]         f_rptr;
    logic [VA-1:1]      f_rtop, f_rsec;
    // the recovery (from the restore's registers) and the training's writes (registers)
    logic [HL-1:0]      be_hist;
    logic [3:0]         be_ras_ptr;
    logic [VA-1:1]      be_ras_top;
    logic [2:0]         tw_v;
    logic [2:0][9:0]    tw_idx;
    logic [2:0][31:0]   tw_d;
    logic               bw_v;
    logic [8:0]         bw_idx;
    logic [51:0]        bw_d;

    // the back end's redirect (registers): a restore or a flush
    logic               restore, flush, trap;
    logic [RW-1:0]      restore_rob;
    logic [CW-1:0]      restore_ck;
    logic [FW-1:0]      restore_ftq;
    logic [VA-1:1]      restore_pc;
    logic [4:0]         trap_cause;
    logic [VA-1:1]      trap_pc;

    M4_FETCH #(.VA(VA), .HL(HL), .RESET_PC(RESET_PC)) u_fetch (
        .clk(clk), .rst_n(rst_n),
        .be_redirect(restore || flush), .be_pc(restore ? restore_pc : RESET_PC),   // (the trap vector: S3)
        .be_hist(be_hist), .be_ras_ptr(be_ras_ptr), .be_ras_top(be_ras_top), .fq_ok(fq_ok),
        .out_v(f_v), .out_pc(f_pc), .out_data(f_data), .out_st(f_st), .out_hin(f_hin), .out_end(f_end),
        .out_taken(f_taken), .out_next(f_next), .out_hist(f_hist), .out_ovr(f_ovr),
        .out_ghist(f_ghist), .out_e0(f_e0), .out_e1(f_e1), .out_e2(f_e2), .out_rptr(f_rptr), .out_rtop(f_rtop), .out_rsec(f_rsec),
        .miss_v(miss_v), .miss_tlb(miss_tlb), .miss_pc(miss_pc), .miss_done(miss_done),
        .tw_v(tw_v), .tw_idx(tw_idx), .tw_d(tw_d), .bw_v(bw_v), .bw_idx(bw_idx), .bw_d(bw_d),
        .rf_v(icf_v), .rf_way(icf_way), .rf_addr(icf_addr), .rf_d(icf_d),
        .rt_v(rt_v), .rt_way(rt_way), .rt_idx(rt_idx), .rt_d(rt_d),
        .tl_v(tl_v), .tl_idx(tl_idx), .tl_d(tl_d)
    );

    //-----------------------------------------------------------------------
    // decode
    //-----------------------------------------------------------------------
    logic [W-1:0]       r1_v;
    uop_t [W-1:0]       r1_u;
    logic [1:0]         in_take;
    logic [1:0]         rel_n, rel_d;             // the ROB's, and delayed for the training
    logic [HL-1:0]      rs_ghist, tq_hist;
    logic [3:0]         rs_rptr;
    logic [VA-1:1]      rs_rtop, rs_rsec;
    logic [FW-1:0]      tq_id;
    logic [15:0]        tq_e0;
    logic [31:0]        tq_e1, tq_e2;
    /* verilator lint_off UNUSEDSIGNAL */
    logic [VA-1:4]      rq_base;
    logic               rq_taken;
    logic [HL-1:0]      rq_hist;
    /* verilator lint_on UNUSEDSIGNAL */
    logic [VA-1:1]      rq_next;
    logic [FW-1:0]      rq_id;

    M4_DECODE #(.HL(HL), .NF(NF)) u_dec (
        .clk(clk), .rst_n(rst_n),
        .f_v(f_v), .f_pc(f_pc), .f_data(f_data), .f_st(f_st), .f_hin(f_hin), .f_end(f_end),
        .f_taken(f_taken), .f_next(f_next), .f_hist(f_hist), .fq_ok(fq_ok),
        .f_ghist(f_ghist), .f_e0(f_e0), .f_e1(f_e1), .f_e2(f_e2), .f_rptr(f_rptr), .f_rtop(f_rtop), .f_rsec(f_rsec),
        .rd_v(restore), .rd_ftq(restore_ftq), .flush(flush), .rel_n(rel_d),
        .rs_ghist(rs_ghist), .rs_rptr(rs_rptr), .rs_rtop(rs_rtop), .rs_rsec(rs_rsec),
        .tq_id(tq_id), .tq_hist(tq_hist), .tq_e0(tq_e0), .tq_e1(tq_e1), .tq_e2(tq_e2),
        .rq_id(rq_id), .rq_base(rq_base), .rq_taken(rq_taken), .rq_next(rq_next), .rq_hist(rq_hist),
        .r1_v(r1_v), .r1_u(r1_u), .in_take(in_take)
    );

    //-----------------------------------------------------------------------
    // rename (the decoded fields as its payload)
    //-----------------------------------------------------------------------
    localparam int PAYW = $bits(dsp_t);
    logic [W-1:0][1:0][4:0]      in_src;
    logic [W-1:0]                in_wr, in_ck;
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
            p.pc = u.pc; p.ftq = u.ftq; p.blast = u.blast; p.pt = u.pt; p.rvc = u.rvc; p.inst = u.inst;
            p.ill = u.ill; p.cls = u.cls; p.x0k = u.x0k; p.mdu_op = u.mdu_op; p.nonspec = u.nonspec; p.rd = u.rd;
            p.s1v = u.use_rs1 && u.rs1 != 5'd0 && u.a_sel == A_RS1;
            p.s2v = u.use_rs2 && u.rs2 != 5'd0 && (!u.b_sel || u.is_branch);   // (a branch's b_sel is the immediate: its target)
            p.a_sel = u.a_sel; p.imm = u.imm; p.alu_op = u.alu_op; p.a_uw = u.a_uw; p.a_shift = u.a_shift;
            p.word_op = u.word_op; p.is_branch = u.is_branch; p.is_jal = u.is_jal; p.is_jalr = u.is_jalr;
            p.br_op = u.br_op;
            p.call = u.is_jalr && (u.rd == 5'd1 || u.rd == 5'd5);
            p.ret  = u.is_jalr && !p.call && (u.rs1 == 5'd1 || u.rs1 == 5'd5);
            in_pay[k] = p;
        end

    logic [W-1:0]                ds_v, ds_wr, ds_ck;
    logic [W-1:0][1:0][TAGW-1:0] ds_src;
    logic [W-1:0][TAGW-1:0]      ds_dst, ds_old;
    logic [CW-1:0]               ds_ckid;
    logic [W-1:0][PAYW-1:0]      ds_pay;
    logic                        ds_take, ck_ok;
    logic [W-1:0]                cmt_v, cmt_wr;
    logic [W-1:0][4:0]           cmt_arch;
    logic [W-1:0][TAGW-1:0]      cmt_new, cmt_old;
    logic [W-1:0][VA-1:1]        cmt_pc;
    logic [W-1:0]                cmt_ck, cmt_mp;
    /* verilator lint_off UNUSEDSIGNAL */
    logic                        ren_ready;
    /* verilator lint_on UNUSEDSIGNAL */

    M4_RENAME #(.NREG(NREG), .TAGW(TAGW), .NCK(NCK), .W(W), .PAYW(PAYW)) u_ren (
        .clk(clk), .rst_n(rst_n),
        .in_v(r1_v), .in_src(in_src), .in_wr(in_wr), .in_dst(in_dst), .in_ck(in_ck), .ck_ok(ck_ok),
        .in_take(in_take), .in_pay(in_pay),
        .ds_v(ds_v), .ds_src(ds_src), .ds_wr(ds_wr), .ds_dst(ds_dst), .ds_old(ds_old), .ds_ck(ds_ck),
        .ds_ckid(ds_ckid), .ds_pay(ds_pay), .ds_take(ds_take),
        .cmt_wr(cmt_v & cmt_wr), .cmt_arch(cmt_arch), .cmt_new(cmt_new), .cmt_old(cmt_old),
        .restore(restore), .restore_id(restore_ck), .flush_all(flush),
        .ready(ren_ready)
    );

    //-----------------------------------------------------------------------
    // dispatch: the group in DS, whole
    //-----------------------------------------------------------------------
    dsp_t [W-1:0]        dp;
    logic [W-1:0]        d_iq;                   // goes to an ALU queue
    logic [NQA:0]        q_ok;
    logic                rob_ok;
    logic [W-1:0][RW-1:0] disp_rob;
    always_comb begin
        logic ok;
        for (int k = 0; k < W; k++) begin
            dp[k]   = dsp_t'(ds_pay[k]);
            d_iq[k] = ds_v[k] && (dp[k].cls == C_ALU || dp[k].cls == C_BR ||
                                  (dp[k].cls == C_X0 && dp[k].x0k != X_NONE));   // (system: S3)
        end
        // registers only (the ROB's, the scheduler's, the redirect): ds_take goes on through
        // M4_RENAME's go / adv1 / in_take to M4_DECODE's R1, so it waits for no slot's class;
        // every ALU queue's room is asked for (openXC7: 46.8 -> 55.2 MHz with the payload's
        // enable, this the next path)
        ok = rob_ok && !restore && !flush && (&q_ok[NQA-1:0]);
        ds_take = ok;
    end

    // the checkpoint's block (at most one in a group): its predicted next pc
    logic [W-1:0][VA-1:1] d_bx, d_pcl;
    always_comb begin
        rq_id = ds_ck[0] ? dp[0].ftq : ds_ck[1] ? dp[1].ftq : dp[2].ftq;
        for (int k = 0; k < W; k++) begin
            logic [VA-1:1] pcl, pci;
            pcl = dp[k].pc + (dp[k].rvc ? (VA-1)'(1) : (VA-1)'(2));
            pci = dp[k].pc + (VA-1)'({{32{dp[k].imm[31]}}, dp[k].imm[31:1]});
            d_pcl[k] = pcl;
            if (dp[k].is_jalr) d_bx[k] = dp[k].pt ? rq_next : pcl;
            else               d_bx[k] = dp[k].pt ? pcl : pci;
        end
    end

    // the ROB's dispatch
    logic [W-1:0]               disp_v, disp_ld, disp_st, disp_ns, disp_blast, disp_exc;
    logic [W-1:0][VA-1:1]       disp_pc;
    logic [W-1:0][4:0]          disp_arch, disp_cause;
    logic [W-1:0][2:0]          disp_len;
    logic [W-1:0][FW-1:0]       disp_ftq;
    always_comb
        for (int k = 0; k < W; k++) begin
            disp_v[k]     = ds_v[k] && ds_take;
            disp_pc[k]    = dp[k].pc;
            disp_arch[k]  = dp[k].rd;
            disp_ld[k]    = 1'b0;
            disp_st[k]    = 1'b0;
            disp_ns[k]    = dp[k].nonspec;
            disp_len[k]   = dp[k].rvc ? 3'd2 : 3'd4;
            disp_ftq[k]   = dp[k].ftq;
            disp_blast[k] = dp[k].blast;
            disp_exc[k]   = dp[k].cls == C_NONE;         // (illegal, ecall, ebreak: S3)
            disp_cause[k] = 5'd2;
        end

    //-----------------------------------------------------------------------
    // the ROB
    //-----------------------------------------------------------------------
    logic [NCMP-1:0]            cmp_v, cmp_exc;
    logic [NCMP-1:0][RW-1:0]    cmp_rob;
    logic [NCMP-1:0][4:0]       cmp_cause;
    logic [NBR-1:0]             cmp_mp;
    logic [NBR-1:0][CW-1:0]     cmp_ck;
    logic [NBR-1:0][FW-1:0]     cmp_ftq;
    logic [NBR-1:0][VA-1:1]     cmp_tgt;
    /* verilator lint_off UNUSEDSIGNAL */
    logic                       head_v, head_ns;
    logic [RW-1:0]              head_rob;
    logic [1:0]                 cmt_ld_n, cmt_st_n;
    /* verilator lint_on UNUSEDSIGNAL */

    M4_ROB #(.VA(VA), .W(W), .NROB(NROB), .TAGW(TAGW), .NCK(NCK), .NCMP(NCMP), .NBR(NBR), .FW(FW)) u_rob (
        .clk(clk), .rst_n(rst_n),
        .rob_ok(rob_ok), .disp_v(disp_v), .disp_pc(disp_pc), .disp_wr(ds_wr), .disp_arch(disp_arch),
        .disp_new(ds_dst), .disp_old(ds_old), .disp_ld(disp_ld), .disp_st(disp_st), .disp_ns(disp_ns),
        .disp_len(disp_len), .disp_ftq(disp_ftq), .disp_blast(disp_blast), .disp_ck(ds_ck),
        .disp_exc(disp_exc), .disp_cause(disp_cause), .disp_rob(disp_rob),
        .cmp_v(cmp_v), .cmp_rob(cmp_rob), .cmp_exc(cmp_exc), .cmp_cause(cmp_cause),
        .cmp_mp(cmp_mp), .cmp_ck(cmp_ck), .cmp_ftq(cmp_ftq), .cmp_tgt(cmp_tgt),
        .irq(1'b0), .one(1'b0),
        .head_v(head_v), .head_rob(head_rob), .head_ns(head_ns),
        .cmt_v(cmt_v), .cmt_wr(cmt_wr), .cmt_arch(cmt_arch), .cmt_new(cmt_new), .cmt_old(cmt_old),
        .cmt_pc(cmt_pc), .cmt_ck(cmt_ck), .cmt_mp(cmt_mp), .cmt_ld_n(cmt_ld_n), .cmt_st_n(cmt_st_n), .rel_n(rel_n),
        .restore(restore), .restore_rob(restore_rob), .restore_ck(restore_ck), .restore_ftq(restore_ftq),
        .restore_pc(restore_pc), .flush(flush), .trap(trap), .trap_cause(trap_cause), .trap_pc(trap_pc),
        .ck_ok(ck_ok)
    );

    //-----------------------------------------------------------------------
    // the scheduler and the payload of its entries
    //-----------------------------------------------------------------------
    logic [W-1:0]        d_v, d_ld, d_s1v, d_s2v, d_dv, d_ser, d_ew, d_x0;
    logic [QW-1:0]       d_q   [W];
    logic [2:0]          d_lat [W];
    logic [TAGW-1:0]     d_s1  [W], d_s2 [W], d_d [W];
    logic [IDXW-1:0]     d_idx [W];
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
            d_v[k]   = d_iq[k] && ds_take;
            d_q[k]   = d_x0[k] ? QW'(0) : QW'(k);           // (x0: queue 0)
            d_ld[k]  = 1'b0;
            d_lat[k] = !d_x0[k] ? 3'd1 : (dp[k].x0k == X_MDU) ? 3'd0 : 3'(LX);
            d_ser[k] = d_x0[k] && dp[k].x0k == X_MDU;
            d_ew[k]  = ds_wr[k] && !d_x0[k];
            d_s1v[k] = dp[k].s1v;
            d_s1[k]  = ds_src[k][0];
            d_s2v[k] = dp[k].s2v;
            d_s2[k]  = ds_src[k][1];
            d_dv[k]  = ds_wr[k];
            d_d[k]   = ds_dst[k];
        end

    M4_SCHED #(.NQA(NQA), .EA(EA), .EM(EM), .W(W), .TAGW(TAGW)) u_sch (
        .clk(clk), .rst_n(rst_n),
        .d_v(d_v), .d_q(d_q), .d_ld(d_ld), .d_lat(d_lat), .d_s1v(d_s1v), .d_s1(d_s1), .d_s2v(d_s2v), .d_s2(d_s2),
        .d_dv(d_dv), .d_d(d_d), .d_ser(d_ser), .d_ew(d_ew), .d_idx(d_idx), .q_ok(q_ok),
        .g_v(g_v), .g_idx(g_idx), .g_oh(g_oh),
        .k_v(1'b0), .k_idx('0), .refill(1'b0), .fl(fl),
        .b0(x_b0), .xw_v(x_wv), .xw_idx(x_widx)
    );

    // the payload of an ALU queue's entry: what the RF stage needs; written
    // whether or not the group is taken (an entry not taken stays free): the
    // enable of some 3,600 flip-flops kept off the dispatch decision (ds_take:
    // the ROB's and the queues' room), 7.8 ns of routing in openXC7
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
    } iqp_t;
    localparam int NIA = NQA*EA;
    iqp_t iq [NIA];
    // who writes an entry (Vivado run 4: one write of any slot into any queue
    // made queue 0's 24 entries a 3:1 mux of all fields, 7k LUTs more and the
    // worst paths): queue q's entries from slot q; queue 0's also from the x0
    // µop of slot 1 or 2 (D1: at most one; M4_SCHED gives it queue 0's highest
    // free entry), with only the fields an x0 µop uses, muxed from registers
    // first. Its immediate is a shift amount or a bit index: imm[5:0] (the
    // slow ALU reads xb[5:0] for those); the RF stage reads only imm[5:0] of
    // an x0 µop (an R-type with rs2 x0 reads its immediate: 0).
    typedef struct packed {
        logic [5:0]           op;
        logic                 word, uw;
        logic [1:0]           shift;
        logic                 wr;
        logic [TAGW-1:0]      dst;
        logic [1:0]           use_;
        logic [1:0][TAGW-1:0] src;
        logic [1:0]           a_sel;
        logic [5:0]           imm;
        logic [RW-1:0]        rob;
        logic [1:0]           xk;
        logic [3:0]           mop;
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
        return e;
    endfunction
    logic            xs_v, x1;                 // slot 1 or 2 has an x0 µop for queue 0 (x1: slot 1's)
    logic [IDXW-1:0] xs_idx;
    iqx_t            xs;
    always_comb begin
        iqp_t e;
        x1     = d_iq[1] && d_x0[1];
        e      = x1 ? pay(1) : pay(2);
        xs_v   = x1 || (d_iq[2] && d_x0[2]);
        xs_idx = x1 ? d_idx[1] : d_idx[2];
        xs     = '{op: e.op, word: e.word, uw: e.uw, shift: e.shift, wr: e.wr, dst: e.dst, use_: e.use_,
                   src: e.src, a_sel: e.a_sel, imm: e.imm[5:0], rob: e.rob, xk: e.xk, mop: e.mop};
    end
    always_ff @(posedge clk)
        for (int i = 0; i < NIA; i++) begin
            int q;
            q = i / EA;
            if (d_iq[q] && !(q != 0 && d_x0[q]) && d_idx[q] == IDXW'(i))
                iq[i] <= pay(q);
            else if (q == 0 && xs_v && xs_idx == IDXW'(i)) begin
                iq[i].op    <= xs.op;    iq[i].word <= xs.word; iq[i].uw  <= xs.uw;  iq[i].shift <= xs.shift;
                iq[i].wr    <= xs.wr;    iq[i].dst  <= xs.dst;  iq[i].use_ <= xs.use_; iq[i].src <= xs.src;
                iq[i].a_sel <= xs.a_sel; iq[i].imm[5:0] <= xs.imm; iq[i].rob <= xs.rob;
                iq[i].br    <= 1'b0;     iq[i].jmp  <= 1'b0;    iq[i].jr  <= 1'b0;
                iq[i].xk    <= xs.xk;    iq[i].mop  <= xs.mop;
            end
        end

    // the flush of the queues on a restore: the entries younger than the branch,
    // against the tail before the restore (tq: the ROB's tail after the last
    // dispatch; no dispatch in a restore's cycle)
    logic [RW-1:0] tq;
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n)                    tq <= '0;
        else if (restore)              tq <= restore_rob + RW'(1);
        else if (flush)                tq <= '0;               // (traps: S3)
        else if (ds_take && (|ds_v))   tq <= disp_rob[0] + RW'(32'(ds_v[0]) + 32'(ds_v[1]) + 32'(ds_v[2]));
    logic [RW-1:0] knb;
    always_comb begin
        knb = tq - restore_rob - RW'(1);                       // how many are younger
        fl = '0;
        for (int i = 0; i < NIA; i++) fl[i] = restore && ((iq[i].rob - restore_rob - RW'(1)) < knb);
    end

    //-----------------------------------------------------------------------
    // issue: the grants' payload into M4_EXU's RF stage registers
    //-----------------------------------------------------------------------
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
            rf_link[p] = {{(64-VA){l[VA-1]}}, l, 1'b0};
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
    logic [NA-1:0][1:0][63:0]      rf_const;
    logic [NA-1:0][RW-1:0]         rf_rob, ex_rob, rx_rob;
    logic [NA-1:0]                 ex_v, rx_v;
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) rf_v <= '0;
        else        rf_v <= g_v[NA-1:0];
    always_ff @(posedge clk)
        for (int p = 0; p < NA; p++) begin
            iqp_t e;
            e = iq[g_idx[p]];
            rf_op[p]       <= e.jmp ? 6'd0 : e.op;          // (a jump: add, ALU_ADD)
            rf_word[p]     <= e.word;
            rf_uw[p]       <= e.uw;
            rf_shift[p]    <= e.shift;
            rf_wr[p]       <= e.wr && e.xk == X_NONE;   // (x0: written by M4_X0)
            rf_dst[p]      <= e.dst;
            rf_use[p]      <= e.use_;
            rf_src[p]      <= e.src;
            rf_const[p][0] <= (e.a_sel == A_PC) ? {{(64-VA){e.pc[VA-1]}}, e.pc, 1'b0} : 64'd0;
            rf_const[p][1] <= e.br ? 64'd0 : (p == 0 && e.xk != X_NONE) ? {58'd0, e.imm[5:0]}   // (x0: imm[5:0] only)
                                           : {{32{e.imm[31]}}, e.imm};   // (a branch's rs2 x0: 0)
            rf_br[p]       <= e.br;
            rf_brop[p]     <= e.brop;
            rf_jmp[p]      <= e.jmp;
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
    always_ff @(posedge clk) begin
        iqp_t e;
        e = iq[g_idx[0]];
        rf0_xk  <= e.xk;
        rf0_mop <= e.mop;
        rf0_xwr <= e.wr;
        rf0_idx <= g_idx[0];
        ex0_xk  <= rf0_xk;  ex0_mop <= rf0_mop; ex0_xwr <= rf0_xwr; ex0_idx <= rf0_idx;
        ex0_op  <= rf_op[0]; ex0_word <= rf_word[0]; ex0_uw <= rf_uw[0]; ex0_dst <= rf_dst[0];
    end
    // the kill in RF: a restore now, or in the cycle of the grant (rp_*), or a flush
    logic          rp_v, rp_f;
    logic [RW-1:0] rp_rob, rp_nb;
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin rp_v <= 1'b0; rp_f <= 1'b0; end
        else        begin rp_v <= restore; rp_f <= flush; end
    always_ff @(posedge clk) begin rp_rob <= restore_rob; rp_nb <= knb; end
    logic          rf0_ok;
    assign rf0_ok = !flush && !rp_f && !(restore && (rf_rob[0] - restore_rob - RW'(1)) < knb)
                                    && !(rp_v    && (rf_rob[0] - rp_rob      - RW'(1)) < rp_nb);
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) ex0_xv <= 1'b0;
        else        ex0_xv <= rf_v[0] && rf0_xk != X_NONE && rf0_ok;

    //-----------------------------------------------------------------------
    // execute
    //-----------------------------------------------------------------------
    /* verilator lint_off UNUSEDSIGNAL */
    logic [2:0][63:0]          mop;
    logic [NA-1:0]             br_v;
    logic [NA-1:0][63:0]       br_s;
    /* verilator lint_on UNUSEDSIGNAL */
    logic [NA-1:0]             br_take;
    logic [NA-1:0]             r_v;
    logic [NA-1:0][TAGW-1:0]   r_t;
    logic [NA-1:0][63:0]       r_d;
    logic [1:0][63:0]          x0_op;
    logic                      x0_nv, x_cv;
    logic [TAGW-1:0]           x0_nt;
    logic [63:0]               x0_d;
    logic [RW-1:0]             x_crob;

    M4_EXU #(.NREG(NREG), .TAGW(TAGW), .NA(NA), .NBR(NA)) u_exu (
        .clk(clk), .rst_n(rst_n),
        .rf_v(rf_v), .rf_op(rf_op), .rf_word(rf_word), .rf_uw(rf_uw), .rf_shift(rf_shift), .rf_wr(rf_wr),
        .rf_dst(rf_dst), .rf_br(rf_br), .rf_brop(rf_brop), .rf_jmp(rf_jmp), .rf_link(rf_link), .rf_use(rf_use), .rf_src(rf_src), .rf_const(rf_const),
        .rf_muse('0), .rf_msrc('0), .rf_mconst('0),
        .ld_nv(1'b0), .ld_nt('0), .ld_v(1'b0), .ld_t('0), .ld_d('0),
        .x0_nv(x0_nv), .x0_nt(x0_nt), .x0_d(x0_d),
        .mop(mop), .x0_op(x0_op), .r_v(r_v), .r_t(r_t), .r_d(r_d), .br_v(br_v), .br_take(br_take), .br_s(br_s)
    );

    M4_X0 #(.TAGW(TAGW), .RW(RW), .IDXW(IDXW)) u_x0 (
        .clk(clk), .rst_n(rst_n),
        .ex_v(ex0_xv), .ex_k(ex0_xk), .ex_op(ex0_op), .ex_word(ex0_word), .ex_uw(ex0_uw), .ex_mop(ex0_mop),
        .ex_wr(ex0_xwr), .ex_dst(ex0_dst), .ex_rob(ex_rob[0]), .ex_idx(ex0_idx), .ex_ab(x0_op),
        .kv(restore), .kr(restore_rob), .knb(knb), .kf(flush),
        .b0(x_b0), .xw_v(x_wv), .xw_idx(x_widx),
        .x0_nv(x0_nv), .x0_nt(x0_nt), .x0_d(x0_d), .c_v(x_cv), .c_rob(x_crob)
    );

    assign obs_cmt_v = cmt_v;
    assign obs_cmt_pc = cmt_pc;
    assign obs_wb_v = r_v;
    assign obs_wb_d = r_d;

    // a µop's own valid and ROB index beside it: RF -> EX -> r_ex
    // (an x0 µop completes from M4_X0, not here)
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin ex_v <= '0; rx_v <= '0; end
        else        begin ex_v <= rf_v & ~{{(NA-1){1'b0}}, rf0_xk != X_NONE}; rx_v <= ex_v; end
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
            end
    always_ff @(posedge clk)
        for (int p = 0; p < NA; p++) begin
            c_rob[p] <= rx_rob[p];
            c_ck[p]  <= rx_bi[p].ck;
            c_ftq[p] <= rx_bi[p].ftq;
            c_tgt[p] <= rx_bi[p].jr ? br_s[p][VA-1:1] : rx_bi[p].bx;
        end
    // the x0 port's completion: two cycles after its data (X), as ALU 0's
    logic          xc1_v, xc2_v;
    logic [RW-1:0] xc1_rob, xc2_rob;
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin xc1_v <= 1'b0; xc2_v <= 1'b0; end
        else        begin xc1_v <= x_cv; xc2_v <= xc1_v; end
    always_ff @(posedge clk) begin xc1_rob <= x_crob; xc2_rob <= xc1_rob; end
`ifndef SYNTHESIS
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

    // the recovery: the history before the branch's block and its outcome; the RAS
    // before the block with the jalr's push or pop
    always_comb begin
        bi_t r;
        r = bi_t'(bi[restore_rob]);
        be_hist = '0; be_ras_ptr = '0; be_ras_top = '0;          // (a flush: S3)
        if (restore) begin
            be_hist    = {rs_ghist[HL-2:0], r.jr | ~r.pt};       // (a mispredicted branch: not pt)
            be_ras_ptr = r.call ? rs_rptr + 4'd1 : r.ret ? rs_rptr - 4'd1 : rs_rptr;
            be_ras_top = r.call ? r.link : r.ret ? rs_rsec : rs_rtop;
        end
    end

    // the FTQ's release delayed DREL cycles: a block's entry outlives its training
    // (the commit's register, the queue's 8, the read). A flush empties the FTQ: what is pending goes
    localparam int DREL = 10;
    logic [DREL-1:0][1:0] rel_q;
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n)     rel_q <= '0;
        else if (flush) rel_q <= '0;
        else            rel_q <= {rel_q[DREL-2:0], rel_n};
    assign rel_d = flush ? rel_n : rel_q[DREL-1];

    // commit: the head as a pointer (it moves by commits only); the branches and the
    // indirect jumps (not returns) into the training queue
    typedef struct packed {
        logic [VA-1:1] link;
        logic [FW-1:0] ftq;
        logic          br, btb, tk;
        logic [VA-1:1] tgt;
    } te_t;
    localparam int NTQ = 8;
    // (read at commit, registered: ce / cpush, then into the queue)
    logic [RW-1:0]  cq;
    te_t  [W-1:0]   ce;
    logic [W-1:0]   cpush;
    always_ff @(posedge clk)
        for (int k = 0; k < W; k++) begin
            bi_t b;
            b = bi_t'(bi[cq + RW'(k)]);
            ce[k] <= '{link: b.link, ftq: b.ftq, br: b.br, btb: b.jr & ~b.ret, tk: b.jr | (b.pt ^ cmt_mp[k]),
                       tgt: btg[cq + RW'(k)]};
        end
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) cpush <= '0;
        else
            for (int k = 0; k < W; k++) begin
                bi_t b;
                b = bi_t'(bi[cq + RW'(k)]);
                cpush[k] <= cmt_v[k] && (cmt_ck[k] || cmt_mp[k]) && (b.br || (b.jr && !b.ret)) && !flush;
            end
    te_t           tqe [NTQ];
    logic [2:0]    tq_rp, tq_wp;
    logic [3:0]    tq_n;
    logic [1:0]    tq_drop;                       // (counted by the bench)
    logic          t0_v;
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            cq <= '0; tq_rp <= '0; tq_wp <= '0; tq_n <= '0; tq_drop <= '0;
        end else begin
            logic [3:0] n;
            logic [2:0] w;
            cq <= cq + RW'(32'(cmt_v[0]) + 32'(cmt_v[1]) + 32'(cmt_v[2]));
            n = tq_n; w = tq_wp; tq_drop <= '0;
            for (int k = 0; k < W; k++)
                if (cpush[k]) begin
                    if (n < 4'(NTQ)) begin n = n + 4'd1; w = w + 3'd1; end
                    else tq_drop <= tq_drop + 2'd1;
                end
            if (flush) begin tq_rp <= '0; tq_wp <= '0; tq_n <= '0; end
            else begin
                tq_wp <= w;
                tq_rp <= tq_rp + 3'(t0_v);
                tq_n  <= n - 4'(t0_v);
            end
        end
    always_ff @(posedge clk) begin
        logic [3:0] n;
        logic [2:0] w;
        n = tq_n; w = tq_wp;
        for (int k = 0; k < W; k++)
            if (cpush[k] && n < 4'(NTQ)) begin tqe[w] <= ce[k]; n = n + 4'd1; w = w + 3'd1; end
    end

    // T0: the queue's head, with what its block was predicted from (the FTQ)
    function automatic logic [9:0] fold10(input logic [HL-1:0] h);
        logic [9:0] f; f = '0;
        for (int i = 0; i < HL; i += 10) f ^= h[i +: 10];
        return f;
    endfunction
    function automatic logic [7:0] fold8(input logic [HL-1:0] h);
        logic [7:0] f; f = '0;
        for (int i = 0; i < HL; i += 8) f ^= h[i +: 8];
        return f;
    endfunction
    assign t0_v  = tq_n != '0 && !flush;
    assign tq_id = tqe[tq_rp].ftq;
    logic          t1_v, t1_br, t1_btb, t1_tk;
    logic [VA-1:1] t1_end, t1_tgt;
    logic [HL-1:0] t1_h;
    logic [15:0]   t1_e0;
    logic [31:0]   t1_e1, t1_e2;
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) t1_v <= 1'b0;
        else        t1_v <= t0_v;
    always_ff @(posedge clk) begin
        te_t e;
        e = tqe[tq_rp];
        t1_end <= e.link - (VA-1)'(1);            // the last parcel: its block and parcel predicted it
        t1_br <= e.br; t1_btb <= e.btb; t1_tk <= e.tk; t1_tgt <= e.tgt;
        t1_h <= tq_hist; t1_e0 <= tq_e0; t1_e1 <= tq_e1; t1_e2 <= tq_e2;
    end

    // T1: TAGE's update (the provider's counter; a new entry in the next table on a
    // misprediction), the BTB's write; registered into fetch's write ports
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin tw_v <= '0; bw_v <= 1'b0; end
        else begin
            logic [2:0]  p;
            logic [7:0]  g1, g2;
            logic        h1, h2;
            logic [1:0]  c0;
            logic [2:0]  c1;
            logic [2:0]  we;
            p  = t1_end[3:1];
            g1 = t1_end[21:14] ^ t1_h[7:0];
            g2 = t1_end[21:14] ^ fold8(t1_h);
            h1 = t1_e1[31:24] == g1;
            h2 = t1_e2[31:24] == g2;
            c0 = 2'(t1_e0 >> (2*p));
            c1 = 3'(t1_e1 >> (3*p));
            // the provider's table; the next one too on a misprediction (none after 2)
            if (h2)      we = 3'b100;
            else if (h1) we = (c1[2] != t1_tk) ? 3'b110 : 3'b010;
            else         we = (c0[1] != t1_tk) ? 3'b011 : 3'b001;
            tw_v  <= {3{t1_v && t1_br}} & we;
            bw_v  <= t1_v && t1_btb;
        end
    always_ff @(posedge clk) begin
        logic [9:0] b0;
        b0 = t1_end[13:4];
        tw_idx[0] <= b0;
        tw_idx[1] <= b0 ^ t1_h[9:0];
        tw_idx[2] <= b0 ^ fold10(t1_h);
        bw_idx    <= t1_end[12:4];
        bw_d      <= {1'b1, t1_end[22:13], t1_end[3:1], t1_tgt};
    end
    // (the entries' data: the same update as above, without the enables)
    always_ff @(posedge clk) begin
        logic [2:0]  p;
        logic [7:0]  g1, g2;
        logic        h1, h2;
        logic [1:0]  c0;
        logic [2:0]  c1, c2, wk;
        logic [15:0] n0;
        logic [31:0] n1, n2;
        p  = t1_end[3:1];
        g1 = t1_end[21:14] ^ t1_h[7:0];
        g2 = t1_end[21:14] ^ fold8(t1_h);
        h1 = t1_e1[31:24] == g1;
        h2 = t1_e2[31:24] == g2;
        c0 = 2'(t1_e0 >> (2*p));
        c1 = 3'(t1_e1 >> (3*p));
        c2 = 3'(t1_e2 >> (3*p));
        wk = t1_tk ? 3'd4 : 3'd3;
        n0 = t1_e0; n1 = t1_e1; n2 = t1_e2;
        for (int q = 0; q < 8; q++) if (3'(q) == p) begin
            n0[2*q +: 2] = t1_tk ? (c0 == 2'd3 ? c0 : c0 + 2'd1) : (c0 == 2'd0 ? c0 : c0 - 2'd1);
            n1[3*q +: 3] = t1_tk ? (c1 == 3'd7 ? c1 : c1 + 3'd1) : (c1 == 3'd0 ? c1 : c1 - 3'd1);
            n2[3*q +: 3] = t1_tk ? (c2 == 3'd7 ? c2 : c2 + 3'd1) : (c2 == 3'd0 ? c2 : c2 - 3'd1);
        end
        if (!h2 && h1 && c1[2] != t1_tk) begin
            n2 = {g2, t1_e1[23:0]};
            for (int q = 0; q < 8; q++) if (3'(q) == p) n2[3*q +: 3] = wk;
        end
        if (!h2 && !h1 && c0[1] != t1_tk) begin
            n1[31:24] = g1;
            for (int q = 0; q < 8; q++) n1[3*q +: 3] = (3'(q) == p) ? wk : (t1_e0[2*q + 1] ? 3'd4 : 3'd3);
        end
        tw_d[0] <= {16'd0, n0};
        tw_d[1] <= n1;
        tw_d[2] <= n2;
    end

`ifdef M4_DEBUG
    int cyc = 0;
    always_ff @(posedge clk) begin
        cyc <= cyc + 1;
        for (int k = 0; k < W; k++)
            if (disp_v[k]) $display("%0d DS%0d pc %h rob %0d idx %0d dst %0d src %0d/%0d use %b%b wr %b", cyc, k, {dp[k].pc, 1'b0},
                                    disp_rob[k], d_idx[k], ds_dst[k], ds_src[k][0], ds_src[k][1], dp[k].s2v, dp[k].s1v, ds_wr[k]);
        for (int p = 0; p < NA; p++)
            if (g_v[p]) $display("%0d G%0d idx %0d rob %0d", cyc, p, g_idx[p], iq[g_idx[p]].rob);
        for (int p = 0; p < NA; p++)
            if (r_v[p]) $display("%0d R%0d t %0d d %h", cyc, p, r_t[p], r_d[p]);
        for (int p = 0; p < NA; p++)
            if (rf_v[p]) $display("%0d RF%0d src %0d/%0d use %b opv %h %h", cyc, p, rf_src[p][0], rf_src[p][1], rf_use[p],
                                  u_exu.opv[2*p], u_exu.opv[2*p+1]);
        for (int p = 0; p < NA; p++)
            if (ex_v[p]) $display("%0d EX%0d a %h b %h", cyc, p, u_exu.xv[2*p], u_exu.xv[2*p+1]);
        $display("%0d SCH v %b iss %b avl %b nr %b fl %b rst %b b0 %b xw %b/%0d", cyc, u_sch.v[7:0], u_sch.iss[7:0], u_sch.avl[7:0], u_sch.nr[7:0], fl[7:0], restore, x_b0, x_wv, x_widx);
    end
`endif

`ifdef M4_TRACE
    //-----------------------------------------------------------------------
    // the commit-trace port (simulation only)
    //-----------------------------------------------------------------------
    logic [63:0] shadow [NREG];                  // the register file as M4_EXU writes it
    logic [31:0] t_insn [NROB];                  // the instruction of a ROB entry
    logic [RW-1:0] cptr;                         // the head (it moves by commits only)
    initial for (int i = 0; i < NREG; i++) shadow[i] = 64'd0;
    always_ff @(posedge clk) begin
        for (int p = 0; p < NA; p++) if (r_v[p]) shadow[r_t[p]] <= r_d[p];
        for (int k = 0; k < W; k++) if (disp_v[k]) t_insn[disp_rob[k]] <= dp[k].inst;
    end
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) cptr <= '0;
        else        cptr <= cptr + RW'(32'(cmt_v[0]) + 32'(cmt_v[1]) + 32'(cmt_v[2]));
    assign tr_restore = restore;
    assign tr_train   = |tw_v || bw_v;
    assign tr_tdrop   = tq_drop;
    assign tr_xcap    = u_x0.cap;
    assign tr_xmdu    = u_x0.h_st;
    assign tr_xkill   = 3'(rf_v[0] && rf0_xk != X_NONE && !rf0_ok) + 3'(u_x0.ex_v && !u_x0.cap) + 3'(u_x0.f1_v && !u_x0.f2_n)
                      + 3'(u_x0.f2_v && !u_x0.f2_ok) + 3'(u_x0.hk);
    assign tr_xwait   = u_x0.h_v && u_x0.h_ph == 2'd0 && u_x0.md && !u_x0.hk && u_x0.fix_ex;
    always_comb
        for (int k = 0; k < W; k++) begin
            tr_v[k]     = cmt_v[k] || (k == 0 && trap);
            tr_pc[k]    = trap && k == 0 ? {{(64-VA){trap_pc[VA-1]}}, trap_pc, 1'b0}
                                         : {{(64-VA){cmt_pc[k][VA-1]}}, cmt_pc[k], 1'b0};
            tr_insn[k]  = t_insn[cptr + RW'(k)];
            tr_trap[k]  = trap && k == 0;
            tr_cause[k] = 64'(trap_cause);
            tr_wr[k]    = cmt_wr[k] && !(trap && k == 0);
            tr_rd[k]    = cmt_arch[k];
            tr_val[k]   = shadow[cmt_new[k]];
        end
`endif

endmodule : M4_CORE
