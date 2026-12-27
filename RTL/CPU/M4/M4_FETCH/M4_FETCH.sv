`timescale 1ns/1ps
//---------------------------------------------------------------------------
// M4_FETCH : mmRISC-4's front end F1 .. F4 (and F5 from registers), blocks of 16 bytes
//            (P0 prototype, loop 5; Plan/P0_J.md 2.12). The override in F4
//            costs 3 cycles (F1 .. F3 squashed)
//
//   F1  pc_q, the block fetched now; the uBTB (16 sets x 2 ways, LUT RAM)
//       gives the next one in the cycle (0 bubbles). A redirect, F4's
//       override and a miss's resume come from registers, into the last LUT
//       of pc_q's next value. The BRAMs' addresses are F1's pc (from
//       registers), registered by the BRAMs at the end of F1. The ITLB (32
//       entries, flip-flops): F1's page compared with each entry's
//   F2  the BRAMs read (with their output registers): the I$'s data (4 ways
//       x 1024 x 128) and tags (4 ways x 256; M4_PKG's IXB), the BTB (512, the targets of
//       indirect jumps), TAGE (a base table and 3 tagged ones, a block an
//       entry, a counter a parcel); the ITLB's PPN chosen by F1's
//       comparison, registered
//   F3  the I$'s tags compared, the way chosen; TAGE's provider for each
//       parcel; the BTB's tag; an I$ or ITLB miss stops fetch there (F1 waits
//       at its pc until miss_done)
//   F4  the parcels predecoded (RVC; a 32-bit instruction across two blocks:
//       its first half kept), each transfer's taken (jal / c.j; a branch by
//       TAGE; a return by the RAS; another indirect jump by the BTB), and the
//       uBTB's prediction checked against them: an override when it is wrong
//       (F2 .. F4 squashed, F1 at the right pc the cycle after). The block
//       goes out registered (out_*); the history and the half move here
//   F5  (from registers) the first taken transfer's end and target: the
//       block's out_end / out_taken / out_next, the override's pc, the RAS's
//       push or pop (bypassed to F4's block), the uBTB's training
//
// No stall inside: F1 starts a block only with fq_ok (the fetch queue has
// room for the blocks in flight). The I$ is virtually indexed (bits 13:6;
// 13:12 are above the page: an alias of an instruction line is harmless,
// fence.i invalidates all of it). The tables are written from outside: tw_*
// (TAGE, a write port a table) and bw_* (BTB), the core's training from commit
// (P1 S1.2b); rf_* and rt_* (I$ refill), tl_* (ITLB). The uBTB trains itself.
//
// For the training and the recovery each block goes out with what it was
// predicted from and the state before it (out_*, into the FTQ):
//   out_hist           the history before its own bit
//   out_rptr / rtop / rsec   the RAS before its own push or pop (F5)
//
// TAGE's index uses the global history (a bit a block: ended by a taken
// transfer) of every block before this one (P1 S2.4): F1's copy (fh) takes the
// uBTB's bit as the next block starts, and F4's history after an override.
//---------------------------------------------------------------------------
module M4_FETCH
    import M4_PKG::*;
#(
    parameter int HL = THL,                  // global history
    parameter logic [38:1] RESET_PC = '0
)(
    input  logic               clk,
    input  logic               rst_n,

    // back end (registers)
    input  logic               dbg,          // debug mode: any address is memory (M4_IMISS makes the lines)
    input  logic               be_redirect,
    input  logic [VA-1:1]      be_pc,
    input  logic [HL-1:0]      be_hist,
    input  logic [3:0]         be_ras_ptr,
    input  logic [VA-1:1]      be_ras_top,
    input  logic               fq_ok,        // the fetch queue can take the blocks in flight

    // the block (registered)
    output logic               out_v,
    output logic [VA-1:1]      out_pc,
    output logic [127:0]       out_data,
    output logic [7:0]         out_st,       // an instruction of the block starts at this parcel (up to its end; parcel 0
                                             // with out_hin; not a first half at parcel 7: the next block's)
    output logic               out_hin,      // parcel 0 is the second half of the last block's parcel 7
    output logic [2:0]         out_end,      // the block's last parcel
    output logic               out_taken,
    output logic [VA-1:1]      out_next,
    output logic [HL-1:0]      out_hist,     // the history before it: it was predicted with it
    output logic               out_ovr,      // it overrode the uBTB
    output logic [3:0]         out_rptr,     // the RAS before its push / pop
    output logic [VA-1:1]      out_rtop,
    output logic [VA-1:1]      out_rsec,
    output logic [1:0]         out_flt,      // no instructions (zeros): its page may not be fetched ([0]; [1]: an access fault)

    // misses
    output logic               miss_v,
    output logic               miss_tlb,     // ITLB, else I$
    output logic [VA-1:1]      miss_pc,
    output logic [27:0]        miss_ppn,     // an I$ miss's page
    input  logic               miss_done,

    // the tables' writes
    input  logic [TNT:0]       tw_v,         // a table each: 0 base, 1 .. 3 tagged
    input  logic [TNT:0][9:0]  tw_idx,
    input  logic [TNT:0][TEW-1:0] tw_d,      // base: 8 x 2 bits; tagged: {u 2, tag 8, 8 x 3 bits}
    input  logic               bw_v,
    input  logic [8:0]         bw_idx,
    input  logic [51:0]        bw_d,         // {v, tag 10, off 3, target 38}
    input  logic               rf_v,
    input  logic [1:0]         rf_way,
    input  logic [7+IXB:0]     rf_addr,      // va[11+IXB:4]
    input  logic [127:0]       rf_d,
    input  logic               rt_v,
    input  logic [1:0]         rt_way,
    input  logic               rt_all,       // every way (fence.i's walk)
    input  logic [5+IXB:0]     rt_idx,       // va[11+IXB:6]
    input  logic [28:0]        rt_d,         // {v, ppn 28}
    input  logic               tl_v,
    input  logic [4:0]         tl_idx,
    input  logic [62:0]        tl_d,         // {perm 7, v, vpn 27, ppn 28}
    // Sv39 (P1 S3.2; registers): through the ITLB (translated, or PMP's answer there: S3.3; else the page
    // is the address's, and only the cacheable memory may be fetched from), U mode; the ITLB emptied
    input  logic               tr,
    input  logic               um,
    input  logic               tl_fl
);
    localparam int PW = VA - 1;              // pc[VA-1:1]
    localparam int BW = VA - 4;              // the block's address pc[VA-1:4]

    //-----------------------------------------------------------------------
    // F1: pc and the uBTB
    //-----------------------------------------------------------------------
    logic [VA-1:1] pc_q;
    (* keep = "true" *) logic [3:0] pi_q;     // pc_q's set, for the uBTB's RAM alone
    logic [HL-1:0] hist;                       // the speculative global history (F4)
    logic [HL-1:0] fh;                         // ... as of F1: with the uBTB's bits of the blocks before it
    logic [VA-1:1] ras_top;

    logic          ovr_q, miss_q, missing, resume;
    logic [VA-1:1] ovr_pc;

    // the uBTB: a way {tag 10, off 3, ret 1}, act, target; the order of a set
    logic [1:0]    u_we;                       // F5's writes
    logic [3:0]    u_wi;
    logic [13:0]   u_wt;
    logic          u_wa;
    logic [1:0]    u_wact;                     // the act bits written (a way: clear)
    logic [VA-1:1] u_wd;
    logic          u_wb, u_wbv;                // the set's order bit
    logic [1:0]    r_act, r_ret, hit;
    logic [9:0]    r_tag [2];
    logic [2:0]    r_off [2];
    logic [VA-1:1] r_tgt [2];
    logic [9:0]    q_tag [2];
    logic [2:0]    q_off [2];
    logic [1:0]    q_v, q_s, s_we;             // q_s: the way was right since it was filled or last wrong
    logic          s_wd;
    for (genvar w = 0; w < 2; w++) begin : g_uw
        (* ram_style = "distributed" *) logic [13:0]   p_t [16];
        (* ram_style = "distributed" *) logic          p_a [16];
        (* ram_style = "distributed" *) logic [VA-1:1] p_d [16];
        (* ram_style = "distributed" *) logic [13:0]   q_t [16];   // the update's copy
        (* ram_style = "distributed" *) logic          q_a [16];
        (* ram_style = "distributed" *) logic          q_st [16];
        initial for (int i = 0; i < 16; i++) begin p_t[i] = '0; p_a[i] = 1'b0; p_d[i] = '0; q_t[i] = '0; q_a[i] = 1'b0; q_st[i] = 1'b0; end
        always_ff @(posedge clk) begin
            if (u_we[w]) begin p_t[u_wi] <= u_wt; q_t[u_wi] <= u_wt; p_d[u_wi] <= u_wd; end
            if (u_we[w] || u_wact[w]) begin p_a[u_wi] <= u_wa & u_we[w]; q_a[u_wi] <= u_wa & u_we[w]; end
        end
        always_ff @(posedge clk) if (s_we[w]) q_st[u_wi] <= s_wd;
        assign q_s[w] = q_st[u_wi];
        assign {r_tag[w], r_off[w], r_ret[w]} = p_t[pi_q];
        assign r_act[w] = p_a[pi_q];
        assign r_tgt[w] = p_d[pi_q];
        /* verilator lint_off UNUSEDSIGNAL */
        logic qr;
        /* verilator lint_on UNUSEDSIGNAL */
        assign {q_tag[w], q_off[w], qr} = q_t[u_wi];
        assign q_v[w] = q_a[u_wi];
    end
    (* ram_style = "distributed" *) logic p_b [16];                  // way 0 before way 1
    (* ram_style = "distributed" *) logic q_rr [16];                 // the next way to fill
    initial for (int i = 0; i < 16; i++) begin p_b[i] = 1'b0; q_rr[i] = 1'b0; end
    logic b, w_rr;
    assign b    = p_b[pi_q];
    assign w_rr = q_rr[u_wi];

    logic [1:0]    sel;
    logic          p_taken;
    logic [2:0]    p_off;
    logic [VA-1:1] p_next;
    always_comb begin
        logic [VA-1:1] t, seq;
        logic [9:0] ptag;
        ptag = pc_q[17:8];                     // (beside the set's pc[7:4]; until S2.4 [23:14]: blocks 256 bytes apart hit each other's)
        for (int w = 0; w < 2; w++)
            hit[w] = r_act[w] && r_tag[w] == ptag && r_off[w] >= pc_q[3:1];
        sel[0] = hit[0] && !(hit[1] && !b);
        sel[1] = hit[1] && !(hit[0] &&  b);
        p_taken = |hit;
        p_off = sel[0] ? r_off[0] : r_off[1];
        t   = ({PW{sel[0] & ~r_ret[0]}} & r_tgt[0]) | ({PW{sel[1] & ~r_ret[1]}} & r_tgt[1])
            | ({PW{|(sel & r_ret)}} & ras_top);
        seq = {pc_q[VA-1:4] + BW'(1), 3'd0};
        p_next = p_taken ? t : seq;
    end
    // F1 starts pc_q's block (f1_go) when the queue has room and fetch is not
    // waiting for a miss, unless pc_q is replaced this cycle
    logic f1_go;
    assign f1_go = fq_ok & ~missing & ~be_redirect & ~ovr_q & ~resume;
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            pc_q <= RESET_PC; pi_q <= RESET_PC[7:4];
        end else if (be_redirect) begin
            pc_q <= be_pc;    pi_q <= be_pc[7:4];
        end else if (ovr_q) begin
            pc_q <= ovr_pc;   pi_q <= ovr_pc[7:4];
        end else if (resume) begin
            pc_q <= miss_pc;  pi_q <= miss_pc[7:4];
        end else if (f1_go) begin
            pc_q <= p_next;   pi_q <= p_next[7:4];
        end
    end
    // the history for the block in F1 (P1 S2.4): each block's bit goes in as the uBTB
    // predicts it, so that the same path always reads the same entries of TAGE. (Until
    // then F4's history was used, short of the blocks between, 0 to 3 of them by what
    // held fetch back: CoreMark's mispredictions were 9 times the model's.) An override or
    // a miss takes F4's, where every block before this one has its right bit by then
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n)                 fh <= '0;
        else if (be_redirect)       fh <= be_hist;
        else if (ovr_q || resume)   fh <= hist;
        else if (f1_go)             fh <= {fh[HL-2:0], p_taken};

    // F1 -> F2
    logic          f2_v;
    logic [VA-1:1] f2_pc, f2_pn;
    logic [1:0]    f2_ps;
    logic          f2_pt;
    logic [2:0]    f2_po;
    logic [HL-1:0] f2_h;
    logic          kill;                       // F2 .. F4 squashed (from registers)
    logic          f3_miss;                    // F3's block misses the ITLB or the I$
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) f2_v <= 1'b0;
        else        f2_v <= f1_go;
    end
    always_ff @(posedge clk) begin
        f2_pc <= pc_q; f2_pn <= p_next; f2_ps <= sel; f2_pt <= p_taken; f2_po <= p_off; f2_h <= fh;
    end

    //-----------------------------------------------------------------------
    // the BRAMs: addresses from F1's registers, read in F2, output registers
    //-----------------------------------------------------------------------
    logic [8:0]  a_btb;
    logic [7+IXB:0] a_dat;
    logic [5+IXB:0] a_tag;
    logic [9:0]  a_t0, a_tg [1:TNT];
    always_comb begin
        a_dat = pc_q[11+IXB:4];
        a_tag = pc_q[11+IXB:6];
        a_btb = pc_q[12:4];
        a_t0  = pc_q[13:4];
        for (int j = 1; j <= TNT; j++) a_tg[j] = tg_idx(j, pc_q[13:4], fh);
    end
    logic [127:0] d_q [4];
    logic [28:0]  t_q [4];
    for (genvar w = 0; w < 4; w++) begin : g_icw
        (* ram_style = "block" *) logic [127:0] dm [256 << IXB];
        (* ram_style = "block" *) logic [28:0]  tm [64 << IXB];
        initial begin for (int i = 0; i < (256 << IXB); i++) dm[i] = '0; for (int i = 0; i < (64 << IXB); i++) tm[i] = '0; end
        logic [127:0] d1;
        logic [28:0]  t1;
        always_ff @(posedge clk) begin
            if (rf_v && rf_way == 2'(w)) dm[rf_addr] <= rf_d;
            d1 <= dm[a_dat];
            d_q[w] <= d1;
        end
        always_ff @(posedge clk) begin
            if (rt_v && (rt_all || rt_way == 2'(w))) tm[rt_idx] <= rt_d;
            t1 <= tm[a_tag];
            t_q[w] <= t1;
        end
    end
    (* ram_style = "block" *) logic [51:0] bm [512];
    (* ram_style = "block" *) logic [15:0] t0m [1024];
    initial begin
        for (int i = 0; i < 512; i++) bm[i] = '0;
        for (int i = 0; i < 1024; i++) t0m[i] = '0;
`ifdef M4_RANDTAB
        // simulation only: random counters and tags to start from, so that branches are
        // predicted both ways before the training settles (the BTB stays empty: its
        // targets would send fetch outside the program)
        for (int i = 0; i < 1024; i++) t0m[i] = 16'($urandom);
`endif
    end
    logic [51:0] b1, b_q;
    logic [15:0] e01, e0_q;
    logic [TEW-1:0] e_q [1:TNT];
    always_ff @(posedge clk) begin
        if (bw_v) bm[bw_idx] <= bw_d;
        b1 <= bm[a_btb]; b_q <= b1;
    end
    always_ff @(posedge clk) begin
        if (tw_v[0]) t0m[tw_idx[0]] <= tw_d[0][15:0];
        e01 <= t0m[a_t0]; e0_q <= e01;
    end
    for (genvar j = 1; j <= TNT; j++) begin : g_tt
        (* ram_style = "block" *) logic [TEW-1:0] tm [1024];
        logic [TEW-1:0] e1;
        initial begin
            for (int i = 0; i < 1024; i++) tm[i] = '0;
`ifdef M4_RANDTAB
            for (int i = 0; i < 1024; i++) tm[i] = TEW'({$urandom, $urandom});
`endif
        end
        always_ff @(posedge clk) begin
            if (tw_v[j]) tm[tw_idx[j]] <= tw_d[j];
            e1 <= tm[a_tg[j]]; e_q[j] <= e1;
        end
    end

    //-----------------------------------------------------------------------
    // F1, F2: the ITLB. The comparison is F1's, from pc_q, the choice of the PPN F2's
    // (P1 8.27: both in F2 were Vivado run 25's worst path). An entry comes in a cycle
    // after M4_IMISS gives it (tf_*): the resume reads it later still, and a block that
    // looked before it is within M4_IMISS's I_GAP
    //-----------------------------------------------------------------------
    logic          tf_v;
    logic [4:0]    tf_i;
    logic [62:0]   tf_d;
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) tf_v <= 1'b0;
        else        tf_v <= tl_v;
    always_ff @(posedge clk) begin tf_i <= tl_idx; tf_d <= tl_d; end
    logic [31:0]   tl_vv;
    logic [26:0]   tl_vpn [32];
    logic [27:0]   tl_ppn [32];
    logic [31:0]   tl_vv_n;
    logic [26:0]   tl_vpn_n [32];
    logic [27:0]   tl_ppn_n [32];
    logic [6:0]    tl_perm [32], tl_perm_n [32];
    always_comb begin
        tl_vv_n = tl_vv; tl_vpn_n = tl_vpn; tl_ppn_n = tl_ppn; tl_perm_n = tl_perm;
        if (tf_v) begin
            tl_vv_n[tf_i]   = tf_d[55];
            tl_vpn_n[tf_i]  = tf_d[54:28];
            tl_ppn_n[tf_i]  = tf_d[27:0];
            tl_perm_n[tf_i] = tf_d[62:56];
        end
        if (tl_fl) tl_vv_n = '0;
    end
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) tl_vv <= '0;
        else        tl_vv <= tl_vv_n;
    end
    always_ff @(posedge clk) begin tl_vpn <= tl_vpn_n; tl_ppn <= tl_ppn_n; tl_perm <= tl_perm_n; end

    // F1: the entry that has pc_q's page when F2 reads it (one written now: by what comes in)
    logic [31:0]   f2_m;
    logic          tf_m;
    assign tf_m = tf_d[55] && tf_d[54:28] == pc_q[VA-1:12];
    always_ff @(posedge clk)
        for (int i = 0; i < 32; i++)
            f2_m[i] <= !tl_fl && (tf_v && tf_i == 5'(i) ? tf_m : tl_vv[i] && tl_vpn[i] == pc_q[VA-1:12]);

    logic [27:0]   ppn_n;
    logic          thit_n;
    logic [1:0]    flt_n, f3_flt, f4_flt;       // {an access fault, a fault}
    always_comb begin
        logic [6:0] pm;
        ppn_n = {28{!tr}} & 28'(f2_pc[VA-1:12]); thit_n = !tr; pm = '0;
        for (int i = 0; i < 32; i++)
            if (tr && f2_m[i]) begin ppn_n = ppn_n | tl_ppn[i]; pm = pm | tl_perm[i]; thit_n = 1'b1; end
        flt_n = tlb_chk(pm, 1'b1, 1'b0, um, 1'b0, 1'b0);
        flt_n = !tr ? {2{uncached({1'b0, f2_pc[38:31]}) && !dbg}} : thit_n ? {flt_n[1], |flt_n} : 2'b00;
    end
`ifndef SYNTHESIS
    always_ff @(posedge clk) begin
        int n;
        n = 0;
        for (int i = 0; i < 32; i++) if (tl_vv[i] && tl_vpn[i] == f2_pc[VA-1:12]) n++;
        if (rst_n && f2_v && tr && n > 1) $error("M4_FETCH: a page twice in the ITLB");
        for (int i = 0; i < 32; i++)
            if (rst_n && f2_v && f2_m[i] != (tl_vv[i] && tl_vpn[i] == f2_pc[VA-1:12])) $error("M4_FETCH: F1's comparison is not the ITLB's");
        if (rst_n && tl_v && tl_fl) $error("M4_FETCH: an ITLB entry while it is emptied");
    end
`endif

    // F2 -> F3
    logic          f3_v, f3_thit;
    logic [VA-1:1] f3_pc, f3_pn;
    logic [1:0]    f3_ps;
    logic          f3_pt;
    logic [2:0]    f3_po;
    logic [HL-1:0] f3_h;
    logic [27:0]   f3_ppn;
    logic [7:0]    f3_g [1:TNT];               // the tags its entries should have
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) f3_v <= 1'b0;
        else        f3_v <= f2_v & ~kill;
    end
    always_ff @(posedge clk) begin
        f3_pc <= f2_pc; f3_pn <= f2_pn; f3_ps <= f2_ps; f3_pt <= f2_pt; f3_po <= f2_po; f3_h <= f2_h;
        f3_ppn <= ppn_n; f3_thit <= thit_n; f3_flt <= flt_n;
        for (int j = 1; j <= TNT; j++) f3_g[j] <= tg_tag(j, f2_pc[21:14], f2_h);
    end

    //-----------------------------------------------------------------------
    // F3: the I$'s hit and way, TAGE's provider, the BTB's tag
    //-----------------------------------------------------------------------
    logic [3:0]   wh;
    logic         ihit;
    logic [127:0] dsel;
    logic [7:0]   tk_n;
    logic         bhit_n;
    always_comb begin
        logic [TNT:1] th;
        for (int w = 0; w < 4; w++) wh[w] = t_q[w][28] && t_q[w][27:0] == f3_ppn && !f3_flt[0];     // (a fault: a block of zeros)
        ihit = |wh;
        dsel = '0;
        for (int w = 0; w < 4; w++) dsel = dsel | ({128{wh[w]}} & d_q[w]);
        for (int j = 1; j <= TNT; j++) th[j] = e_q[j][31:24] == f3_g[j];
        for (int p = 0; p < 8; p++) begin
            tk_n[p] = e0_q[2*p + 1];
            for (int j = 1; j <= TNT; j++) if (th[j]) tk_n[p] = e_q[j][3*p + 2];      // the longest history's
        end
        bhit_n = b_q[51] && b_q[50:41] == f3_pc[22:13];
    end
    assign f3_miss = f3_v & ~kill & ~((f3_thit & ihit) | f3_flt[0]);

    // F3 -> F4
    logic          f4_v;
    logic [VA-1:1] f4_pc, f4_pn;
    logic [1:0]    f4_ps;
    logic [HL-1:0] f4_h;
    logic [127:0]  f4_d;
    logic [7:0]    f4_tk;
    logic          f4_bh;
    logic [2:0]    f4_boff;
    logic [VA-1:1] f4_btgt;
    logic          f4_pt, f4_seq, f4_beq;      // predicted taken; pn is the next block; pn is the BTB's target
    logic [7:0]    f4_lt, f4_oh;               // parcels before the predicted one; the predicted one
    logic [7:0]    f4_sb, f4_s0;               // parcels before the block's start; its start
    logic [VA-1:1] f4_D [9];                   // pn - (the block's parcel 0 + j - 1)
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) f4_v <= 1'b0;
        else        f4_v <= f3_v & ~f3_miss & ~kill;
    end
    always_ff @(posedge clk) begin
        f4_pc <= f3_pc; f4_pn <= f3_pn; f4_ps <= f3_ps; f4_h <= f3_h;
        f4_d <= dsel; f4_tk <= tk_n; f4_bh <= bhit_n; f4_boff <= b_q[40:38]; f4_btgt <= b_q[37:0];
        f4_pt <= f3_pt; f4_flt <= f3_flt;
        f4_seq <= f3_pn == {f3_pc[VA-1:4] + BW'(1), 3'd0};
        f4_beq <= f3_pn == b_q[37:0];
        for (int q = 0; q < 8; q++) begin f4_lt[q] <= 3'(q) < f3_po; f4_oh[q] <= 3'(q) == f3_po; end
        for (int q = 0; q < 8; q++) begin f4_sb[q] <= 3'(q) < f3_pc[3:1]; f4_s0[q] <= 3'(q) == f3_pc[3:1]; end
        for (int j = 0; j < 9; j++) f4_D[j] <= f3_pn - ({f3_pc[VA-1:4], 3'd0} + PW'(j) - PW'(1));
    end

    //-----------------------------------------------------------------------
    // F4: predecode and the check of the uBTB's prediction
    //
    // The override does not look for the first taken transfer and compare its
    // target: it checks the uBTB's prediction (taken at parcel po to pn, or
    // not taken) against what the parcels say, so that the priority and the
    // adders stay off its path:
    //   - no transfer before po is taken, the one at po is, and its target is
    //     pn: a direct one by its immediate against D (pn - its address, from
    //     F3), a return by the RAS's top, another indirect jump by the BTB
    //   - or, not predicted taken: none is taken and pn is the next block
    // The first taken transfer is registered for F5, which makes the next pc,
    // the RAS's push or pop and the uBTB's training from registers.
    //-----------------------------------------------------------------------
    logic          hin;                        // the last block ended with a first half at parcel 7
    logic [15:0]   hpar;                       // that half
    logic [3:0]    ras_ptr;
    logic [VA-1:1] ras [16];
    logic [VA-1:1] ras_top4;                   // the top for F4's block (F5's push or pop bypassed)
    logic          rs_eq;                      // ras_top4 == pn

    logic [7:0]    st, is32, v16, v32, taken, first, mq, call, ret;   // mq: the target checked (not a return's)
    logic          hin_e, ok, d_cross;
    logic [7:0]    st_o;                       // the starts for the decoder
    logic [VA-1:1] tq [8];
    always_comb begin
        logic [15:0]   par [8];
        logic [VA-1:1] base;
        for (int p = 0; p < 8; p++) par[p] = f4_d[16*p +: 16];
        base  = {f4_pc[VA-1:4], 3'd0};
        hin_e = hin && f4_s0[0];
        for (int p = 0; p < 8; p++) is32[p] = par[p][1:0] == 2'b11;
        // where instructions start
        for (int p = 0; p < 8; p++) begin
            if (f4_sb[p])      st[p] = 1'b0;
            else if (f4_s0[p]) st[p] = ~hin_e;
            else               st[p] = ~st[p-1] | ~is32[p-1];   // not a second half
        end
        for (int q = 0; q < 8; q++) begin
            logic [15:0] c, lo;
            logic [31:0] i;
            logic j16, b16, r16, n16, l16, j32, b32, r32, n32, l32, jr, jalr;
            logic t16, t32, m16, m32;
            logic [VA-1:1] im16, im32, a16, a32;
            c  = par[q];
            lo = (q >= 1) ? par[q-1] : hpar;
            i  = {c, lo};
            // a 16-bit instruction at q
            j16 = c[1:0] == 2'b01 && c[15:13] == 3'b101;                                  // c.j
            b16 = c[1:0] == 2'b01 && c[15:14] == 2'b11;                                   // c.beqz / c.bnez
            jr  = c[1:0] == 2'b10 && c[15:13] == 3'b100 && c[6:2] == 5'd0 && c[11:7] != 5'd0;
            l16 = jr && c[12];                                                            // c.jalr
            r16 = jr && !c[12] && (c[11:7] == 5'd1 || c[11:7] == 5'd5);                  // c.jr ra / t0
            n16 = jr && !r16;
            im16 = j16 ? PW'({{28{c[12]}}, c[8], c[10:9], c[6], c[7], c[2], c[11], c[5:3]})
                       : PW'({{31{c[12]}}, c[6:5], c[2], c[11:10], c[4:3]});
            // a 32-bit instruction ending at q
            jalr = i[6:0] == 7'b1100111 && i[14:12] == 3'd0;
            j32 = i[6:0] == 7'b1101111;
            b32 = i[6:0] == 7'b1100011;
            l32 = (j32 || jalr) && (i[11:7] == 5'd1 || i[11:7] == 5'd5);
            r32 = jalr && !l32 && (i[19:15] == 5'd1 || i[19:15] == 5'd5);
            n32 = jalr && !r32;
            im32 = j32 ? PW'({{19{i[31]}}, i[19:12], i[20], i[30:21]})
                       : PW'({{27{i[31]}}, i[7], i[30:25], i[11:8]});
            // which, taken, and the check of the target against pn
            v16[q] = st[q] & ~is32[q];
            v32[q] = (q >= 1) ? st[q-1] & is32[q-1] : hin_e;
            t16 = j16 | (b16 & f4_tk[q]) | r16 | (n16 & f4_bh & f4_boff == 3'(q));
            t32 = j32 | (b32 & f4_tk[q]) | r32 | (n32 & f4_bh & f4_boff == 3'(q));
            m16 = (j16 | b16) ? im16 == f4_D[q+1] : f4_beq;   // a return's: rs_eq, below
            m32 = (j32 | b32) ? im32 == f4_D[q]   : f4_beq;
            taken[q] = (v16[q] & t16) | (v32[q] & t32);
            mq[q]    = v16[q] ? m16 : m32;
            call[q]  = v16[q] ? l16 : l32;
            ret[q]   = v16[q] ? r16 : r32;
            // the target, for F5
            a16 = base + PW'(q) + im16;
            a32 = base + PW'(q) - PW'(1) + im32;
            tq[q] = (v16[q] ? r16 : r32) ? ras_top4 : (v16[q] ? n16 : n32) ? f4_btgt : v16[q] ? a16 : a32;
        end
        begin
            logic seen;
            seen = 1'b0;
            for (int q = 0; q < 8; q++) begin
                st_o[q]  = !seen && (st[q] || (q == 0 && hin_e)) && !(q == 7 && is32[7]);
                first[q] = !seen && taken[q];
                seen = seen | taken[q];
            end
        end
        // rs_eq (the RAS's top, late: F5's bypass) comes in at the last level
        ok = f4_pt ? (~|(taken & f4_lt) & (|(f4_oh & taken & mq & ~ret) | (rs_eq & |(f4_oh & taken & ret))))
                   : (~|taken & f4_seq);
        d_cross = ~|taken & st[7] & is32[7];
    end
    logic f4_ok, ovr;
    assign kill  = be_redirect | ovr_q | miss_q;
    assign f4_ok = f4_v & ~kill;
    assign ovr   = f4_ok & ~ok;

    // F4 -> F5; the block out (its end, taken and next pc from F5's registers)
    logic          f5_v;
    logic [VA-1:1] f5_pc;
    logic [VA-1:4] f5_inc;                     // the next block
    logic [7:0]    f5_first;
    logic          f5_call, f5_ret;            // F4's first transfer is a call, a return
    logic [VA-1:1] f5_tq [8];
    logic [1:0]    f5_ps;
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            f5_v <= 1'b0; f5_call <= 1'b0; f5_ret <= 1'b0; ovr_q <= 1'b0; hin <= 1'b0; hist <= '0;
        end else begin
            f5_v  <= f4_ok;
            f5_call <= f4_ok & |(first & call);
            f5_ret  <= f4_ok & |(first & ret);
            ovr_q <= ovr;
            if (be_redirect) begin
                hin <= 1'b0; hist <= be_hist;
            end else if (f4_ok) begin
                hin <= d_cross;
                hist <= {hist[HL-2:0], |taken};
            end
        end
    end
    always_ff @(posedge clk) begin
        f5_pc <= f4_pc; f5_inc <= f4_pc[VA-1:4] + BW'(1); f5_first <= first; f5_tq <= tq; f5_ps <= f4_ps;
        out_pc <= f4_pc; out_data <= f4_d; out_st <= st_o; out_hin <= hin_e; out_hist <= f4_h; out_flt <= f4_flt;
        if (f4_ok) hpar <= f4_d[127:112];
    end

    //-----------------------------------------------------------------------
    // F5: the next pc, the RAS, the uBTB's training (from registers)
    //-----------------------------------------------------------------------
    logic          d_taken, d_call, d_ret;
    logic [2:0]    q_end;
    logic [VA-1:1] d_next, d_ra;
    always_comb begin
        d_taken = |f5_first;
        d_call  = f5_call;
        d_ret   = f5_ret;
        q_end = 3'd7;
        d_next = '0;
        for (int q = 7; q >= 0; q--) if (f5_first[q]) q_end = 3'(q);
        for (int q = 0; q < 8; q++) d_next = d_next | ({PW{f5_first[q]}} & f5_tq[q]);
        if (!d_taken) d_next = {f5_inc, 3'd0};
        d_ra = (q_end == 3'd7) ? {f5_inc, 3'd0} : {f5_pc[VA-1:4], q_end + 3'd1};
    end
    assign out_v     = f5_v;
    assign out_end   = q_end;
    assign out_taken = d_taken;
    assign out_next  = d_next;
    assign out_ovr   = ovr_q;
    assign ovr_pc    = d_next;

    // the RAS (flip-flops): F5's push or pop, then the back end's restore.
    // The restore's entry is written a cycle later, from registers (rw_*): Vivado
    // run 20's normal top paths were restore_rob -> the ROB's branch info ->
    // be_ras_ptr -> the decoded write of all 16 entries. Nothing reads that entry
    // in the cycle between: F4 and F5 are empty after a redirect (no d_call, no
    // d_ret), and sec_q reads ras[ras_ptr - 1] then, not ras[ras_ptr]. A second
    // redirect in that cycle is written a cycle after the first.
    logic          rw_v;
    logic [3:0]    rw_ptr;
    logic [VA-1:1] rw_top;
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) rw_v <= 1'b0;
        else        rw_v <= be_redirect;
    always_ff @(posedge clk) begin rw_ptr <= be_ras_ptr; rw_top <= be_ras_top; end
    logic [VA-1:1] ras_n [16];
    always_comb begin
        ras_n = ras;
        if (rw_v)         ras_n[rw_ptr] = rw_top;            // (the last cycle's redirect)
        if (d_call)       ras_n[ras_ptr + 4'd1] = d_ra;      // (never in the cycle after a redirect)
    end
    initial for (int i = 0; i < 16; i++) ras[i] = '0;
    always_ff @(posedge clk) ras <= ras_n;
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n)           ras_ptr <= '0;
        else if (be_redirect) ras_ptr <= be_ras_ptr;
        else if (d_call)      ras_ptr <= ras_ptr + 4'd1;
        else if (d_ret)       ras_ptr <= ras_ptr - 4'd1;
    end
    // the top and the one below it, in registers, so that F4 sees them with
    // one mux: F5's push (d_ra), pop (sec_q) or neither (top_q)
    // A redirect sets sec_q a cycle later, from the registers (ras and ras_ptr are
    // then ras_n and be_ras_ptr): Vivado run 13's worst path was restore_rob -> the
    // ROB's branch info (call / ret) -> be_ras_ptr -> ras_n[be_ras_ptr - 1] -> sec_q.
    // Nothing reads sec_q in that cycle: F4 and F5 are empty after a redirect (no
    // d_call / d_ret, no F4 prediction); a second redirect then wins.
    logic [VA-1:1] top_q, sec_q;
    logic          rd_q;
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) rd_q <= 1'b0;
        else        rd_q <= be_redirect;
    always_ff @(posedge clk) begin
        if (be_redirect) begin
            top_q <= be_ras_top;
        end else if (rd_q) begin
            sec_q <= ras[ras_ptr - 4'd1];
        end else if (d_call) begin
            top_q <= d_ra;  sec_q <= top_q;
        end else if (d_ret) begin
            top_q <= sec_q; sec_q <= ras[ras_ptr - 4'd2];
        end
    end
    initial begin top_q = '0; sec_q = '0; end
    assign ras_top  = top_q;
    // the RAS as the block in F5 finds it (the older blocks' pushes and pops done)
    assign out_rptr = ras_ptr;
    assign out_rtop = top_q;
    assign out_rsec = sec_q;
    assign ras_top4 = d_call ? d_ra : d_ret ? sec_q : top_q;
    // d_ra == pn without d_ra: the upper bits against the block's (or the next
    // block's), the parcel against q_end + 1
    logic ra_eq;
    assign ra_eq    = f5_first[7] ? f4_pn == {f5_inc, 3'd0}
                                  : f4_pn[VA-1:4] == f5_pc[VA-1:4] && f4_pn[3:1] == q_end + 3'd1;
    assign rs_eq    = d_call ? ra_eq : d_ret ? sec_q == f4_pn : top_q == f4_pn;

    //-----------------------------------------------------------------------
    // misses: F3 stops fetch, F1 waits at the block's pc until miss_done
    //-----------------------------------------------------------------------
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            miss_q <= 1'b0; missing <= 1'b0; resume <= 1'b0; miss_v <= 1'b0;
        end else begin
            miss_q  <= f3_miss;
            resume  <= missing & miss_done & ~be_redirect & ~ovr_q;
            if (be_redirect || ovr_q)    begin missing <= 1'b0; miss_v <= 1'b0; end
            else if (f3_miss)            begin missing <= 1'b1; miss_v <= 1'b1; end
            else if (missing && miss_done) begin missing <= 1'b0; miss_v <= 1'b0; end
        end
    end
    // (taken in every cycle until a miss is there: f3_miss is F3's last signal, and as the enable of
    // these it had the longest way of the core on ASAP7, P1 8.25. They mean something with miss_v)
    always_ff @(posedge clk) if (!missing) begin miss_pc <= f3_pc; miss_tlb <= ~f3_thit; miss_ppn <= f3_ppn; end
`ifndef SYNTHESIS
    always_ff @(posedge clk) if (rst_n && f3_miss && missing) $error("M4_FETCH: a miss while one is open");
`endif

    // the uBTB trained by an overriding block, in F5. The way that predicted wrongly goes,
    // but one that was right since it was filled (or since it was last wrong) gets a second
    // chance (P1 S2.4): a loop's branch stays over its exit
    always_comb begin
        logic [1:0] m;
        u_wi = f5_pc[7:4];
        u_wt = {f5_pc[17:8], q_end, d_ret};
        u_wd = d_next;
        u_wa = 1'b1;
        for (int w = 0; w < 2; w++) m[w] = q_v[w] && q_tag[w] == f5_pc[17:8] && q_off[w] == q_end;
        u_we = '0; u_wact = '0;
        if (ovr_q) begin
            if (d_taken) begin
                if (m[0])      u_we[0] = 1'b1;
                else if (m[1]) u_we[1] = 1'b1;
                else           u_we[w_rr] = 1'b1;
            end
            u_wact = f5_ps & ~u_we & ~q_s;     // the way that predicted wrongly: cleared
        end
        // a right prediction sets a way's bit; a wrong one or a fill clears it
        s_we = (f5_v ? f5_ps : 2'b00) | u_we;
        s_wd = ~ovr_q;
        // the order: way 0 first if its parcel is not after way 1's
        u_wbv = |u_we;
        u_wb  = (u_we[0] ? q_end : q_off[0]) <= (u_we[1] ? q_end : q_off[1]);
    end
    always_ff @(posedge clk) begin
        if (u_wbv) begin p_b[u_wi] <= u_wb; q_rr[u_wi] <= ~w_rr; end
    end

endmodule
