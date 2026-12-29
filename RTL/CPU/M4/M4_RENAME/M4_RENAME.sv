`timescale 1ns/1ps
//---------------------------------------------------------------------------
// M4_RENAME : mmRISC-4's register renaming, 3 µops a cycle
//             (P0 prototype, loop 4; Plan/P0_J.md 2.11)
//
// Stages (Doc/TARGET_SPEC_J.md 4.3), after mmRISC-3's OOO_RENAME2 (4 wide,
// everything in R1):
//
//   R1  (the decoded queue's registers, in_*) the RAT read of the 6 sources
//       and 3 old mappings; the dependences within the group and on the group
//       in R2 (as one-hot selections); the plan of the RAT's write (one-hot
//       a register); the free list's offsets. Into R2's registers when R1
//       moves on (adv1)
//   R2  the free list read (the new tags), the sources and old mappings
//       chosen (the RAT's value, a tag of the group in DS, or a tag of this
//       group), the RAT written at the end of the cycle (in every cycle the
//       group is in R2: the same values again while it waits)
//   DS  the output registers (ds_*), taken whole by ds_take. In the group's
//       first cycle in DS the checkpoint is written: the RAT as it is then
//       (after the group), with the µops of the group younger than the
//       checkpoint undone (their old mappings), and the free list's head
//       after the checkpoint's µop. So a restore is one cycle
//
// The loop that closes in a cycle is R2's: the free lists' heads and rows,
// the reads, the choice by the slot's bank, the RAT's next state, the heads'
// adders. The pipeline moves on with go = ~ds_v | ds_take (R2 -> DS), and
// R1 -> R2 with adv1 = go and registers to spare and no restore / flush / init.
//
//   RAT         32 x TAGW in flip-flops, 9 reads in R1, its writes in R2
//   registers   the integer ones are in 4 banks, one a write port of M4_EXU (P2 S0, 2026-12-29;
//               until then 96 in one, each port with a copy of all): a tag is {bank, 6 bits}, bank
//               0 the loads' (and M4_SER's) with 64, banks 1 .. 3 ALU 0 .. 2's with 32. So the port
//               that will write a uop's result is known before its tag is taken: M4_CORE's
//               steering a cycle earlier, into registers beside R2's (r2_bk, r2_hi)
//   free lists  M4_FREE, a ring of tags a bank (the FP registers: one bank, one ring), 4 LUT RAMs
//               each, a row register a RAM (no adder in front of the read)
//   commit      up to 3 old mappings back at the tails (the integer ones a cycle later, from registers); the
//               committed RAT (arat, flip-flops) and heads (chead, in M4_FREE) for flush_all, which
//               comes in a cycle without a commit
//   checkpoints NCK in LUT RAM (one write, one read): the RAT (31 x TAGW) and
//               the heads. One a group: a second µop that asks for one, and
//               what follows it, waits for the next cycle; and none while
//               ck_ok is low (the controller keeps the open ones below NCK,
//               counting the 2 that can be in R2 / DS). The ids go out in a
//               ring; a restore gives its own id out next (its branch is
//               resolved, the younger ones are gone); flush_all starts
//               them at 0 again
//
// A group waits in R1 unless every bank had registers free in the last cycle for 3 groups (free_ok:
// the groups in R2 and R1 and a cycle's lag): 3 x the most a group takes of it. All 31 registers can
// come to live in one ALU's bank, with 1 left: then (no bank empty, R2 empty) one uop at a time goes
// on (one_o), so nothing locks up. The tables are not
// valid after a reset until init has written the free lists (16 cycles) and M4_EXU and M4_FPC
// their register files (P1 S5): 208 cycles.
// x0 maps to tag 0 forever and is never written. After a reset x1 .. x31 are spread over the ALUs' banks
// (arch0), whose first 11 registers M4_EXU sets to 0.
//
// The FP registers (P1 S4.2): a second one of these beside the integer one, with FP = 1 (register 0
// is as any other), NS = 3 sources, one bank of 64 (32 free tags in a ring of 64 places). The
// two take the same groups in the same cycles: adv_ok is the other one's free_ok, one_i the integer one's one_o; a µop writes
// in one of them only.
//---------------------------------------------------------------------------
module M4_RENAME #(
    parameter int TAGW = 8,                       // {bank, 6 bits}; the FP registers': 6
    parameter int NCK  = 8,
    parameter int W    = 3,
    parameter int NS   = 2,                       // sources a µop
    parameter bit FP   = 1'b0,                    // register 0 is a register
    parameter int PAYW = 1,                       // the payload carried beside the µops (M4_CORE: the decoded fields)
    parameter int CW   = $clog2(NCK)
)(
    input  logic                       clk,
    input  logic                       rst_n,

    // ---- R1: the decoded queue's registers, valid as a prefix
    input  logic [W-1:0]               in_v,
    input  logic [W-1:0][NS-1:0][4:0]  in_src,    // architectural
    input  logic [W-1:0]               in_wr,     // writes in_dst (x0: nothing happens)
    input  logic [W-1:0][4:0]          in_dst,
    input  logic [W-1:0]               in_ck,     // a checkpoint after this µop
    input  logic                       ck_ok,     // a checkpoint may be taken
    output logic                       free_ok,   // physical registers for what R1 and R2 may take
    output logic                       one_o,     // ... for one uop only (a bank runs short; FP: never)
    input  logic                       one_i,
    input  logic                       adv_ok,    // ... in the other register file
    output logic [W-1:0]               in_tk,     // the uops that go on, if R1 does (early, as in_n)
    output logic [1:0]                 in_take,   // µops taken at this edge, 0 .. 3
    output logic [1:0]                 in_n,      // ... if R1 moves on: early, from R1 and ck_ok
    output logic                       in_adv,    // R1 moves on: late (in_take = in_adv ? in_n : 0)
    output logic                       in_adv_d,  // ... unless a restore or a flush comes (R1's data)
    input  logic [W-1:0][PAYW-1:0]     in_pay,    // carried to ds_pay unchanged

    // ---- R2 (registers of M4_CORE's, the integer form): a slot's bank, one-hot; the bank's second tag
    input  logic [W-1:0][3:0]          r2_bk,
    input  logic [W-1:0]               r2_hi,

    // ---- DS
    output logic [W-1:0]               ds_v,
    output logic [W-1:0][NS-1:0][TAGW-1:0] ds_src,
    output logic [W-1:0]               ds_wr,
    output logic [W-1:0][TAGW-1:0]     ds_dst,
    output logic [W-1:0][TAGW-1:0]     ds_old,    // for the ROB: back to the free list at its commit
    output logic [W-1:0]               ds_ck,
    output logic [CW-1:0]              ds_ckid,   // the group's checkpoint id
    output logic [W-1:0][PAYW-1:0]     ds_pay,
    input  logic                       ds_take,   // the group in DS leaves at this edge
    input  logic                       ds_take_d, // ... unless a restore or a flush comes (the data's enables)
    output logic [W-1:0]               nx_v,      // the group in R2 (it enters DS at this edge with nx_go,
    output logic [W-1:0][PAYW-1:0]     nx_pay,    //  unless a restore or a flush empties DS)
    output logic [W-1:0]               nx_ck,
    output logic                       nx_go,

    // ---- commit, in order
    input  logic [W-1:0]               cmt_wr,
    input  logic [W-1:0][4:0]          cmt_arch,
    input  logic [W-1:0][TAGW-1:0]     cmt_new,
    input  logic [W-1:0][TAGW-1:0]     cmt_old,

    // ---- recovery
    input  logic                       restore,
    input  logic [CW-1:0]              restore_id,
    input  logic                       flush_all,

    output logic                       ready      // init done
);
    localparam int NB  = FP ? 1 : 4;               // banks
    localparam int PW  = 7;                        // pointers (a bank of 32: 6, 0 above)
    localparam int A0  = FP ? 0 : 1;               // the first register that is renamed
    localparam int CKW = (32 - A0) * TAGW + NB * PW;

    initial begin
        assert (W == 3) else $error("M4_RENAME: W = 3");
        assert (TAGW == (FP ? 6 : 8)) else $error("M4_RENAME: TAGW");
    end

    // the mapping after a reset
    function automatic logic [TAGW-1:0] arch0(input int a);
        return (FP || a == 0) ? TAGW'(a) : TAGW'(64 * ((a - 1) % 3 + 1) + (a - 1) / 3);
    endfunction

    function automatic logic [CW-1:0] cinc(input logic [CW-1:0] a);
        return a == CW'(NCK - 1) ? '0 : a + 1'b1;
    endfunction

    //-----------------------------------------------------------------------
    // state
    //-----------------------------------------------------------------------
    logic [7:0]      init;
    logic            init_b;                       // (a register)
    assign ready  = !init_b;

    logic [TAGW-1:0] rat  [32];
    logic [TAGW-1:0] arat [32];
    logic [NB-1:0][PW-1:0] head;                   // the free lists' heads
    logic [CW-1:0]   ck_next;

    // R2's registers
    logic [W-1:0]               r2_v, r2_wr, r2_ck;
    logic [W-1:0][4:0]          r2_adst;
    logic [W-1:0][1:0]          r2_off;
    logic [W-1:0][NS-1:0][TAGW-1:0] r2_rv;
    logic [W-1:0][TAGW-1:0]     r2_ro;
    logic [W-1:0][NS-1:0][W-1:0] r2_sg, r2_sp;      // a source: this group's slot m / DS's slot j
    logic [W-1:0][W-1:0]        r2_og, r2_op;      // an old mapping: the same
    logic [31:0][W-1:0]         r2_ws;             // the RAT's write: the slot that writes a register
    logic [CW-1:0]              r2_ckid;
    logic [W-1:0][PAYW-1:0]     r2_pay;

    // DS's private registers
    logic [W-1:0][4:0]          ds_adst;
    logic [NB-1:0][PW-1:0]      ds_h0;             // the head before the group
    logic                       ds_new;            // the group's first cycle in DS

    //-----------------------------------------------------------------------
    // R1
    //-----------------------------------------------------------------------
    logic [W-1:0] take, wr1;
    always_comb begin
        logic tk, seen;
        tk = 1'b1; seen = 1'b0;
        for (int k = 0; k < W; k++) begin
            tk      = tk & in_v[k] & ~(one_i && k != 0) & ~(in_ck[k] & (seen | ~ck_ok));
            take[k] = tk;
            seen    = seen | (tk & in_ck[k]);
            wr1[k]  = tk & in_wr[k] & (FP || in_dst[k] != 5'd0);
        end
    end

    // the RAT's reads and the selections (the latest writer wins: this
    // group's slots before k, then the group in R2)
    logic [W-1:0][NS-1:0][TAGW-1:0] rv_n;
    logic [W-1:0][TAGW-1:0]      ro_n;
    logic [W-1:0][NS-1:0][W-1:0] sg_n, sp_n;
    logic [W-1:0][W-1:0]         og_n, op_n;
    logic [W-1:0]                r2w;              // the group in R2 writes
    assign r2w = r2_v & r2_wr;

    function automatic logic [2*W-1:0] pick(input logic [4:0] a, input int k,
                                            input logic [W-1:0] w1, input logic [W-1:0][4:0] d1,
                                            input logic [W-1:0] w2, input logic [W-1:0][4:0] d2);
        logic [W-1:0] g, p;
        logic         hit;
        g = '0; p = '0; hit = 1'b0;
        for (int m = W - 1; m >= 0; m--)
            if (m < k && !hit && w1[m] && d1[m] == a) begin g[m] = 1'b1; hit = 1'b1; end
        for (int j = W - 1; j >= 0; j--)
            if (!hit && w2[j] && d2[j] == a) begin p[j] = 1'b1; hit = 1'b1; end
        return {p, g};
    endfunction

    always_comb begin
        for (int k = 0; k < W; k++) begin
            for (int s = 0; s < NS; s++) begin
                rv_n[k][s] = rat[in_src[k][s]];
                {sp_n[k][s], sg_n[k][s]} = pick(in_src[k][s], k, wr1, in_dst, r2w, r2_adst);
            end
            ro_n[k] = rat[in_dst[k]];
            {op_n[k], og_n[k]} = pick(in_dst[k], k, wr1, in_dst, r2w, r2_adst);
        end
    end

    // the RAT's write: the latest slot that writes a register; the offsets
    logic [31:0][W-1:0] ws_n;
    logic [W-1:0][1:0]  off_n;
    always_comb begin
        for (int a = 0; a < 32; a++) begin
            logic hit;
            ws_n[a] = '0; hit = 1'b0;
            for (int k = W - 1; k >= 0; k--)
                if (!hit && wr1[k] && in_dst[k] == 5'(a)) begin ws_n[a][k] = 1'b1; hit = 1'b1; end
        end
        off_n[0] = 2'd0;
        for (int k = 1; k < W; k++) off_n[k] = off_n[k-1] + 2'(wr1[k-1]);
    end

    logic go, adv1, go_d, adv1_d;
    assign go   = ~(|ds_v) | ds_take;
    assign adv1 = go & free_ok & adv_ok & ~init_b & ~restore & ~flush_all;
    // the data's enables: as go and adv1, without the restore and the flush, which empty R2 and DS
    // (and R1) through their valid bits (Vivado run 18: the flush -> ds_take -> go -> adv1 -> R1's enables)
    assign go_d   = ~(|ds_v) | ds_take_d;
    assign adv1_d = go_d & free_ok & adv_ok & ~init_b;
    assign nx_go = go_d; assign nx_v = r2_v; assign nx_pay = r2_pay; assign nx_ck = r2_ck;
    assign in_adv_d = adv1_d; assign in_tk = take;
    always_comb begin
        in_n = 2'd0;
        for (int k = 0; k < W; k++) in_n = in_n + 2'(take[k]);
        in_take = adv1 ? in_n : 2'd0;
    end
    assign in_adv = adv1;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n)                    r2_v <= '0;
        else if (restore || flush_all) r2_v <= '0;
        else if (adv1)                 r2_v <= take;
        else if (go)                   r2_v <= '0;
    end
    always_ff @(posedge clk) begin
        if (adv1_d) begin
            r2_wr   <= wr1;
            r2_ck   <= take & in_ck;
            r2_adst <= in_dst;
            r2_off  <= off_n;
            r2_rv   <= rv_n;
            r2_ro   <= ro_n;
            r2_sg   <= sg_n;
            r2_sp   <= sp_n;
            r2_og   <= og_n;
            r2_op   <= op_n;
            r2_ws   <= ws_n;
            r2_ckid <= ck_next;
            r2_pay  <= in_pay;
        end
    end

    //-----------------------------------------------------------------------
    // R2: the free list's read, the choices
    //-----------------------------------------------------------------------
    logic [NB-1:0][2:0][5:0]     top;              // each bank's next tags
    logic [NB-1:0][1:0]          n2;               // ... how many the group in R2 takes
    logic [NB-1:0]               b_ok, b_ge1;
    logic [W-1:0][NB-1:0]        bk;               // a slot's bank
    logic [W-1:0][1:0]           nth;
    logic [W-1:0][TAGW-1:0]      tag;
    logic [W-1:0][NS-1:0][TAGW-1:0] src_n;
    logic [W-1:0][TAGW-1:0]      old_n;
    always_comb begin
        n2 = '0;
        for (int k = 0; k < W; k++) begin
            bk[k]  = FP ? NB'(1) : NB'(r2_bk[k]);
            nth[k] = FP ? r2_off[k] : {1'b0, r2_hi[k]};
            tag[k] = '0;
            for (int b = 0; b < NB; b++) begin
                tag[k] = tag[k] | ({TAGW{bk[k][b]}} & TAGW'({2'(b), top[b][nth[k]]}));
                n2[b]  = n2[b] + 2'(r2w[k] & bk[k][b]);
            end
        end
        for (int k = 0; k < W; k++) begin
            for (int s = 0; s < NS; s++) begin
                src_n[k][s] = (|{r2_sg[k][s], r2_sp[k][s]}) ? '0 : r2_rv[k][s];
                for (int m = 0; m < W; m++)
                    src_n[k][s] = src_n[k][s] | ({TAGW{r2_sg[k][s][m]}} & tag[m]) | ({TAGW{r2_sp[k][s][m]}} & ds_dst[m]);
            end
            old_n[k] = (|{r2_og[k], r2_op[k]}) ? '0 : r2_ro[k];
            for (int m = 0; m < W; m++)
                old_n[k] = old_n[k] | ({TAGW{r2_og[k][m]}} & tag[m]) | ({TAGW{r2_op[k][m]}} & ds_dst[m]);
        end
    end

    //-----------------------------------------------------------------------
    // DS
    //-----------------------------------------------------------------------
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            ds_v   <= '0;
            ds_new <= 1'b0;
        end else if (restore || flush_all) begin
            ds_v   <= '0;
            ds_new <= 1'b0;
        end else begin
            if (go) ds_v <= r2_v;
            ds_new <= go & (|r2_v);
        end
    end
    always_ff @(posedge clk) begin
        if (go_d) begin
            ds_src  <= src_n;
            ds_old  <= old_n;
            ds_dst  <= tag;
            ds_wr   <= r2_wr;
            ds_ck   <= r2_ck;
            ds_ckid <= r2_ckid;
            ds_adst <= r2_adst;
            ds_pay  <= r2_pay;
            ds_h0   <= head;
        end
    end

    // the checkpoint, in the group's first cycle in DS
    logic           ck_we;
    logic [CKW-1:0] ck_wd;
    always_comb begin
        logic [W-1:0] young;
        logic [NB-1:0][PW-1:0] h;
        logic seen;
        young = '0; seen = 1'b0; h = ds_h0;
        for (int k = 0; k < W; k++) begin
            for (int b = 0; b < NB; b++)            // up to the checkpoint's µop
                if (!seen && ds_wr[k] && (FP || ds_dst[k][TAGW-1 -: 2] == 2'(b))) h[b] = h[b] + 1'b1;
            if (seen) young[k] = ds_v[k] & ds_wr[k];
            if (ds_v[k] && ds_ck[k]) seen = 1'b1;
        end
        ck_we = ds_new & seen;
        for (int a = A0; a < 32; a++) begin
            logic [TAGW-1:0] v;
            logic hit;
            v = rat[a]; hit = 1'b0;
            for (int k = 0; k < W; k++)           // the oldest younger µop's old mapping
                if (!hit && young[k] && ds_adst[k] == 5'(a)) begin v = ds_old[k]; hit = 1'b1; end
            ck_wd[(a - A0) * TAGW +: TAGW] = v;
        end
        ck_wd[(32 - A0) * TAGW +: NB * PW] = h;
    end
    (* ram_style = "distributed" *) logic [CKW-1:0] ckm [NCK];
    always_ff @(posedge clk) if (ck_we) ckm[ds_ckid] <= ck_wd;
    logic [CKW-1:0] ck_rd;
    assign ck_rd = ckm[restore_id];

    //-----------------------------------------------------------------------
    // the free lists. What a commit takes and gives back, by bank
    //-----------------------------------------------------------------------
    logic [NB-1:0][W-1:0] c_al, c_fr;
    logic [W-1:0][5:0]    c_t;
    if (FP) begin : g_now                          // (32 free tags only, no bank to find: in the same cycle)
        assign c_al[0] = cmt_wr;
        assign c_fr[0] = cmt_wr;
        always_comb for (int k = 0; k < W; k++) c_t[k] = cmt_old[k][5:0];
    end else begin : g_reg
        always_ff @(posedge clk or negedge rst_n)
            if (!rst_n) begin c_al <= '0; c_fr <= '0; end
            else
                for (int b = 0; b < NB; b++)
                    for (int k = 0; k < W; k++) begin
                        c_al[b][k] <= cmt_wr[k] && cmt_new[k][TAGW-1 -: 2] == 2'(b);
                        c_fr[b][k] <= cmt_wr[k] && cmt_old[k][TAGW-1 -: 2] == 2'(b);
                    end
        always_ff @(posedge clk) for (int k = 0; k < W; k++) c_t[k] <= cmt_old[k][5:0];
    end
    for (genvar b = 0; b < NB; b++) begin : g_free
        // {places, the most a group takes, the first free tag, how many} after arch0's 31 registers
        localparam int N   = (FP || b == 0) ? 64 : 32;
        localparam int POP = FP ? 3 : b < 2 ? 2 : 1;
        localparam int FI  = FP ? 32 : b == 0 ? 1 : b == 1 ? 11 : 10;
        localparam int CN  = FP ? 32 : b == 0 ? 63 : 32 - FI;
        localparam int AW  = $clog2(N);
        logic [POP-1:0][AW-1:0] t;
        logic [AW:0]            h;
        logic [W-1:0][AW-1:0]   ct;
        always_comb begin
            top[b] = '0;
            for (int j = 0; j < POP; j++) top[b][j] = 6'(t[j]);
            for (int k = 0; k < W; k++) ct[k] = c_t[k][AW-1:0];
        end
        assign head[b] = PW'(h);
        M4_FREE #(.N(N), .POP(POP), .FIRST(FI), .CNT(CN)) u_free (
            .clk(clk), .rst_n(rst_n), .init(init_b), .init_c(init[7:4] == 4'd0 ? init[3:0] : 4'd15),
            .t(t), .go(go), .n(n2[b]), .head(h),
            .restore(restore), .restore_h(ck_rd[(32 - A0) * TAGW + b * PW +: AW + 1]), .flush(flush_all),
            .c_al(c_al[b]), .c_fr(c_fr[b]), .c_t(ct), .ok(b_ok[b]), .ge1(b_ge1[b]));
    end
    // one uop alone (R2 empty now and in the next cycle: the heads as ge1 saw them)
    logic r2_e;                                    // R2 was empty in the last cycle, and nothing went in
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) r2_e <= 1'b0;
        else        r2_e <= !(|r2_v) && !adv1;
    assign one_o   = FP ? 1'b0 : !(&b_ok) && (&b_ge1) && r2_e;
    assign free_ok = (&b_ok) || one_o;

    //-----------------------------------------------------------------------
    // the clocked state (next states as whole arrays)
    //-----------------------------------------------------------------------
    logic [TAGW-1:0] rat_n [32], arat_n [32];
    always_comb begin
        // the RAT
        rat_n = rat;
        if (flush_all)
            rat_n = arat;
        else if (restore)
            for (int a = A0; a < 32; a++) rat_n[a] = ck_rd[(a - A0) * TAGW +: TAGW];
        else
            for (int a = A0; a < 32; a++) begin
                logic [TAGW-1:0] v;
                v = '0;
                for (int k = 0; k < W; k++) v = v | ({TAGW{r2_ws[a][k] & r2_v[k]}} & tag[k]);
                if (|(r2_ws[a] & r2_v)) rat_n[a] = v;
            end
        if (!FP) rat_n[0] = '0;
        // the committed RAT
        arat_n = arat;
        for (int k = 0; k < W; k++) if (cmt_wr[k]) arat_n[cmt_arch[k]] = cmt_new[k];
    end

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            init    <= 8'd0; init_b <= 1'b1;
            ck_next <= '0;
            for (int a = 0; a < 32; a++) begin
                rat[a]  <= arch0(a);
                arat[a] <= arch0(a);
            end
        end else begin
            if (init_b) init <= init + 8'd1;
            init_b  <= init_b && init != 8'd207;
            rat     <= rat_n;
            arat    <= arat_n;
            if (flush_all)                      ck_next <= '0;          // none open (M4_ROB counts from 0)
            else if (restore)                   ck_next <= restore_id;
            else if (adv1 && |(take & in_ck))   ck_next <= cinc(ck_next);
        end
    end

endmodule

//---------------------------------------------------------------------------
// M4_FREE : a bank's free list: a ring of N places in 4 LUT RAMs, place p in RAM p % 4. The next
// POP tags are read at the head; pushes (the commits' old mappings) at the tail. A restore or a
// flush puts the head back: the tags given out since are still in their places.
// After init: CNT tags, (FIRST + place) % N
//---------------------------------------------------------------------------
module M4_FREE #(
    parameter int N     = 64,
    parameter int POP   = 3,                      // the most a group takes
    parameter int FIRST = 32,
    parameter int CNT   = 32,
    parameter int AW    = $clog2(N),
    parameter int PW    = AW + 1,                 // pointers (N free is not 0)
    parameter int W     = 3
)(
    input  logic                       clk,
    input  logic                       rst_n,
    input  logic                       init,      // the ring is written, from init_c = 0
    input  logic [3:0]                 init_c,
    output logic [POP-1:0][AW-1:0]     t,         // the next tags
    input  logic                       go,        // n of them taken
    input  logic [1:0]                 n,
    output logic [PW-1:0]              head,
    input  logic                       restore,
    input  logic [PW-1:0]              restore_h,
    input  logic                       flush,
    input  logic [W-1:0]               c_al,      // the commits: a tag of this bank given out,
    input  logic [W-1:0]               c_fr,      // ... one back
    input  logic [W-1:0][AW-1:0]       c_t,
    output logic                       ok,        // room for 3 groups; at least one (registers)
    output logic                       ge1
);
    localparam int RWD = AW - 2;                   // rows
    logic [PW-1:0]       tail, chead, chead_n, head_n;
    logic [3:0][RWD-1:0] rb, rb_n;                 // a RAM's row of the next place
    logic [3:0]          f_w;
    logic [3:0][RWD-1:0] f_r;
    logic [3:0][AW-1:0]  f_d, top;
    logic [1:0]          f_n, a_n;

    for (genvar i = 0; i < 4; i++) begin : g_ram
        (* ram_style = "distributed" *) logic [AW-1:0] mem [N / 4];
        always_ff @(posedge clk) if (f_w[i]) mem[f_r[i]] <= f_d[i];
        assign top[i] = mem[rb[i]];
    end
    always_comb begin
        logic [1:0] p;
        for (int j = 0; j < POP; j++) begin
            p    = head[1:0] + 2'(j);
            t[j] = top[p];
        end
    end

    always_comb begin
        logic [AW-1:0] a;
        f_w = '0; f_r = '0; f_d = '0; f_n = 2'd0; a_n = 2'd0;
        for (int k = 0; k < W; k++) begin
            a = tail[AW-1:0] + AW'(f_n);
            if (c_fr[k]) begin
                f_w[a[1:0]] = 1'b1;
                f_r[a[1:0]] = a[AW-1:2];
                f_d[a[1:0]] = c_t[k];
                f_n = f_n + 2'd1;
            end
            a_n = a_n + 2'(c_al[k]);
        end
        if (init)
            for (int i = 0; i < 4; i++) begin
                f_w[i] = int'(init_c) < N / 4;
                f_r[i] = init_c[RWD-1:0];
                f_d[i] = AW'(FIRST + 4 * int'(init_c) + i);
            end
    end

    function automatic logic [RWD-1:0] row_of(input logic [PW-1:0] h, input int b);
        return h[AW-1:2] + RWD'(b < int'(h[1:0]));
    endfunction
    assign chead_n = chead + PW'(a_n);
    always_comb begin
        logic [1:0] p;
        head_n = head; rb_n = rb;
        if (flush || restore) begin
            head_n = flush ? chead_n : restore_h;
            for (int b = 0; b < 4; b++) rb_n[b] = row_of(head_n, b);
        end else if (go) begin
            head_n = head + PW'(n);
            for (int b = 0; b < 4; b++) begin
                p = 2'(b) - head[1:0];
                rb_n[b] = rb[b] + RWD'(p < n);
            end
        end
    end
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            head <= '0; tail <= PW'(CNT); chead <= '0; rb <= '0; ok <= 1'b0; ge1 <= 1'b0;
        end else begin
            head  <= head_n;
            rb    <= rb_n;
            tail  <= init ? tail : tail + PW'(f_n);
            chead <= chead_n;
            ok    <= !init && PW'(tail - head) >= PW'(3 * POP);
            ge1   <= !init && tail != head;
        end
endmodule
