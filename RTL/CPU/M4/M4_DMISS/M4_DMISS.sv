`timescale 1ns/1ps
//---------------------------------------------------------------------------
// M4_DMISS : the D$'s miss handler and its write side (P1 S2.2; after
//            mmRISC-3's OOO_DMISS2). The D$ (32 KB, 8 ways of 4 KB, 64 sets,
//            in M4_LDP) is written back: its data and tag write ports are
//            driven from here alone.
//
// It keeps a copy of the tags as it writes them (LUT RAM, one read port:
// the store's look-up or the line in hand), a dirty bit a line, the next
// way to fill of each set (in turn: a line just filled stays for the next 7
// fills of its set), and a copy of the data (8 block RAMs, the way part of
// the address: no mux), read for the write out of a dirty line; M4_LDP's
// arrays have no port left for it (64 bits wide, the load's read and one write).
//
//   a store    the oldest committed one (dr_*), taken into p_*: X1 its line
//              looked up (as the one before it is written), X2 (x_*) written into
//              the D$ if there (cw_*, registered; st_done in the cycle of cw_v:
//              the core frees its entry a cycle later), its line dirty; else
//              x_miss asks for the line and the look-up is repeated every cycle
//              until it hits. One a cycle (P1 S2.4). A refill's word goes first
//              (the store held back by it looks its line up again).
//   a line     for a load (ld_v, held until ld_take; ld_done, in order, once it is
//              there) or the store, in turn when both ask, after the write out
//              before it:
//     F_LOOK   the tags (the store's look-up waits). There already: F_DONE
//     F_DEC    the way's tag invalid; its dirty bit read and cleared; the L2
//              asked (rd_v)
//     F_RUN    the 8 words, as they come, through cw_*
//     F_TAG    the tag valid, a cycle after the last word's write (a load that
//              sees the tag in M1 read its way in EX, the cycle before)
//     F_DONE   ld_done for a load's
//   the next   (P1 S2.4) beside F_RUN, once the L2 has taken the line's request:
//   line       the next one taken (n_*), looked up (N_LOOK), and, if it is a miss in
//              another set, its way's tag invalid, the victim written out if
//              dirty, the L2 asked (N_DEC: in F_RUN alone); the L2 takes it when
//              it has read the line before. After F_DONE it goes on in F_RUN; if
//              not asked for by then, from F_LOOK on, after the write out (F_NW)
//   ld_soon    the 7th word of a load's line: a load granted from the release
//              this makes finds the line if its last word comes at once
//   the write  of a dirty victim, beside the fill: its 8 words from the copy
//   out        (read before the fill's first word can be written: the L2
//              answers 7 cycles after the request at the earliest; asserted
//              below) into a buffer, then the L2 takes them (wr_*). The next
//              line is not asked for before that: the L2 has the dirty line
//              before the D$ can ask for it again
//
// No store writes a line on its way out: X2's hit (x_hit) is looked up
// again every cycle, and never true in F_DEC (the port was the line's in
// F_LOOK) or the cycle after it (a tag's write makes it wait).
//
// An atomic, cbo.zero (P1 S2.3; at_*, from M4_SER: at the ROB head, the store
// queue empty) takes the store's place: its line found or fetched as a
// store's, then, while no line is in hand and none is picked (so the line
// stays), its word is read from the copy of the data, and the new one written
// through cw_*:
//     A_LK   looked up, until it hits, the line machine idle and no write out
//     A_RD   the copy read; A_OLD the word taken; A_NEW computed; A_WR written
//            (LR: not); A_ZERO 8 words of 0 instead of these
//     cbo.zero's line, when it is not there, is not read (P1 8.30; f_z): F_RUN writes its 8 words with
//            zeros of its own (z_v, behind the victim's read), and A_ZERO the last one again (x_zf),
//            which makes the line dirty
//     A_END  at_done, at_q: the old value, an SC's 0 (done) or 1 (not)
//   The reservation: LR sets it to its address; an SC succeeds if it is set to
//   the SC's own, and clears it (nothing else does: one hart, Spike's rule).
//   An SC without it ends at once.
//   The debugger's access of 8 bytes or some of them (P1 S3.4; eb_*, held until eb_done) likewise: a
//   read as M4_MMU's, a write as an SC that needs no reservation and leaves it.
//   M4_MMU's read of an entry of the page tables (P1 S3.2; pt_*, held until pt_done) goes the
//   same way as an LR, without the reservation (x_pt). It may come while committed stores
//   wait behind it: it only needs the store's place empty.
//
// An uncached store (a device's) does not look at the D$: us_* until us_done,
// then st_done (no cw_v): in order with the others.
//
// fence.i (cl_v until cl_done): with nothing else in hand, the sets walked, every
// dirty line written out as a victim is; the lines stay, clean.
//
// The vector unit's lines (P2 V2; pb_*, from M4_VLSU, which reads and writes the L2 itself): each is
// looked up in a copy of the tags of its own (one a cycle: Q1 the tags, Q2 the answer, pb_done, in
// order). Not there, or for a read (pb_st 0) there and clean: done. Else (pb_need), or if the line is just
// being filled or written out, the line machine does it, between two lines:
//     F_PL   looked up again; F_PD its tag invalid for a write, its write out begun if it is dirty (then
//            clean); F_PW until the L2 has it: done
//   After pb_done of a line to be written M4_VLSU keeps this handler's reads of it (rd_*) from the L2
//   until its own write is there. No store writes the line meanwhile (M4_CORE holds them back)
//
// After reset the copy of the tags is walked (64 cycles); M4_LDP's valid bits
// are flip-flops.
//---------------------------------------------------------------------------
module M4_DMISS
    import M4_PKG::*;
#(
    parameter int PAW  = 40,
    parameter int WAYS = 8,
    parameter int SETS = 64,
    parameter int WI   = $clog2(WAYS),
    parameter int SI   = $clog2(SETS),
    parameter int TW   = PAW - 12
)(
    input  logic             clk,
    input  logic             rst_n,
    // a load's miss
    input  logic             ld_v,
    input  logic [PAW-1:6]   ld_line,
    output logic             ld_take,
    output logic             ld_soon,
    output logic             ld_done,
    // the oldest committed store
    input  logic             dr_v,
    input  logic [PAW-1:3]   dr_pa,
    input  logic [7:0]       dr_be,
    input  logic [63:0]      dr_data,
    output logic             dr_take,    // taken from the store queue
    output logic             st_done,    // written (in order, one for each taken)
    // an atomic or cbo.zero (M4_SER), held until at_done
    input  logic             at_v,
    input  logic [3:0]       at_op,
    input  logic             at_w,
    input  logic [PAW-1:3]   at_pa,
    input  logic [7:0]       at_be,
    input  logic [63:0]      at_data,    // at its place in the 8 bytes
    output logic             at_done,
    output logic [63:0]      at_q,
    // an entry of the page tables (M4_MMU), held until pt_done
    input  logic             pt_v,
    input  logic [PAW-1:3]   pt_pa,
    output logic             pt_done,
    output logic [63:0]      pt_q,
    // the debugger's access (M4_DBM), held until eb_done
    input  logic             eb_v,
    input  logic             eb_we,
    input  logic [PAW-1:3]   eb_pa,
    input  logic [7:0]       eb_be,
    input  logic [63:0]      eb_data,
    output logic             eb_done,    // (its read: pt_q)
    // fence.i: every dirty line written out, held until cl_done
    input  logic             cl_v,
    output logic             cl_done,
    // the vector unit's lines
    input  logic             pb_v,
    input  logic [PAW-1:6]   pb_line,
    input  logic             pb_st,
    output logic             pb_rdy,
    output logic             pb_done,
    // an uncached store
    output logic             us_v,
    output logic [PAW-1:3]   us_pa,
    output logic [7:0]       us_be,
    output logic [63:0]      us_data,
    input  logic             us_done,
`ifdef M4_TRACE
    input  logic [PAW-1:6]   sim_uc_line, // (simulation) the bench's tohost: not cached
`endif
    // the D$'s write ports (M4_LDP's cw_*, tw_*)
    output logic             cw_v,
    output logic [WI-1:0]    cw_way,
    output logic [8:0]       cw_addr,
    output logic [7:0]       cw_be,
    output logic [63:0]      cw_data,
    output logic             tw_v,
    output logic             tw_valid,
    output logic [WI-1:0]    tw_way,
    output logic [SI-1:0]    tw_set,
    output logic [TW-1:0]    tw_ppn,
    // the L2: a line read, a dirty line
    output logic             rd_v,
    output logic [PAW-1:6]   rd_line,
    input  logic             rd_rdy,
    input  logic             r_v,        // its words, in order
    input  logic [63:0]      r_data,
    output logic             wr_v,
    output logic [PAW-1:6]   wr_line,
    input  logic [2:0]       wr_word,
    output logic [63:0]      wr_data,
    input  logic             wr_done     // its last word is read
);
    //-----------------------------------------------------------------------
    // the line in hand
    //-----------------------------------------------------------------------
    typedef enum logic [3:0] { F_INIT, F_IDLE, F_LOOK, F_DEC, F_RUN, F_TAG, F_DONE, F_NW, F_CS, F_CW, F_CV, F_CE, F_PL, F_PD, F_PW } st_t;
    st_t              st, st_n;
    logic [PAW-1:6]   f_line;
    logic             f_ld;              // a load's
    logic             last;              // the last one was a load's
    logic [2:0]       f_k;               // the fill's words
    logic [SI-1:0]    ini;
    logic             f_hit;             // (F_DEC) there already
    logic [WI-1:0]    f_way;
    logic             f_vv;              // the victim is valid
    logic [TW-1:0]    f_vt;              // its tag
    logic             e_on;              // a write out: from F_DEC to the L2's last word

    // the next line (N_ASK: the L2 asked)
    typedef enum logic [2:0] { N_NONE, N_LOOK, N_DEC, N_ASK, N_SLOW } nt_t;
    nt_t              ns, ns_n;
    logic [PAW-1:6]   n_line;
    logic             n_ld, n_hit, n_vv;
    logic [WI-1:0]    n_way;
    logic [TW-1:0]    n_vt;
    logic             n_pick, n_go, n_wt, n_dty;
    logic [PAW-1:6]   e_line;            // the line being written out

    // the next store
    logic             p_v, p_go, x_sel;
    logic [PAW-1:3]   p_pa;
    logic [7:0]       p_be;
    logic [63:0]      p_d;
    // the store in hand
    logic             x_v, x_hit, x_miss, x_wr;
    logic [PAW-1:3]   x_pa;
    logic [7:0]       x_be;
    logic [63:0]      x_d;
    logic [WI-1:0]    x_way;
    logic             x_at, x_uc;        // an atomic (or zero); uncached
    logic             x_pt, x_eb;        // (x_at) M4_MMU's read, the debugger's access
    logic [3:0]       a_op;
    logic             a_w;
    typedef enum logic [2:0] { A_LK, A_RD, A_OLD, A_NEW, A_WR, A_ZERO, A_END } at_t;
    at_t              ph;
    logic [2:0]       a_k;
    logic [63:0]      a_o, a_n, a_wd;    // the old value, the new one, at its place
    logic f_z, x_zf;                     // cbo.zero: the line in hand is its, not read; it came so
    logic z_v, rr_v;                     // a word of zeros for it; a fill's word, from the L2 or so
    logic             a_go, a_lock, a_wr, w_go;

    //-----------------------------------------------------------------------
    // the copy of the tags: one read port
    //-----------------------------------------------------------------------
    logic             look;              // the port is the line's
    logic             x_end;             // the store in hand ends
    logic             at_take;           // an atomic taken (the store queue is empty: dr_v is 0), or M4_MMU's read
    logic [63:0]      vq;                // the copy of the data, read
    logic [PAW-1:6]   kl;                // the line looked up
    logic [WAYS-1:0][TW:0] tg;
    logic [WAYS-1:0]  kh;
    logic [WI-1:0]    kw;
    logic [PAW-1:6]   l_line, f_line_n, n_line_n;   // the line looked up for the line machine
    // registers, from the next states (st_n, ns_n) and the next lines: the line's look-up starts
    // from flip-flops (Vivado run 16: ns -> nl -> look -> kl -> the tags -> x_hit). The next line
    // (n_line) is looked up beside F_RUN and F_TAG alone, the line in hand never then
    logic look_n, x_sel_n;
    assign look_n = st_n == F_LOOK || st_n == F_PL || st_n == F_CS || st_n == F_CW || ns_n == N_LOOK || ns_n == N_DEC;  // (N_DEC: no store looked up beside it)
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) look <= 1'b0;
        else        look <= look_n;
    always_ff @(posedge clk) l_line <= (st == F_RUN || st == F_TAG) ? n_line_n : f_line_n;
    assign kl   = look ? l_line : x_sel ? x_pa[PAW-1:6] : p_pa[PAW-1:6];
    // the next store's, when the one in hand can be written now (or none is), a register: the one in
    // hand's if it came in without a look-up or stays; after each of its look-ups the next one's
    // again, as if it hit (so a store a cycle goes on after a wait), but for an atomic. (Vivado run
    // 17: x_v, x_hit -> the choice -> kl -> the tags -> f_hit)
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) x_sel <= 1'b0;
        else        x_sel <= x_sel_n;
    assign x_sel_n = at_take || (x_v && !x_end && !(x_sel && !look && !tw_v && !x_at)) || (p_go && (x_sel || look || tw_v));
    // a copy of look and x_sel for each way's index (Vivado run 18: x_sel -> 243 address pins of the
    // tags -> x_hit); the other users take the one above
    (* dont_touch = "true" *) logic [WAYS-1:0] look_w, x_sel_w;
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin look_w <= '0; x_sel_w <= '0; end
        else        begin look_w <= {WAYS{look_n}}; x_sel_w <= {WAYS{x_sel_n}}; end
    for (genvar w = 0; w < WAYS; w++) begin : g_tag
        (* ram_style = "distributed" *) logic [TW:0] tm [SETS];
        always_ff @(posedge clk)
            if (st == F_INIT || (tw_v && tw_way == WI'(w)))
                tm[st == F_INIT ? ini : tw_set] <= {tw_valid, f_line[PAW-1:12]};
        logic [PAW-1:6] klw;
        assign klw   = look_w[w] ? l_line : x_sel_w[w] ? x_pa[PAW-1:6] : p_pa[PAW-1:6];   // (= kl)
        assign tg[w] = tm[klw[6 +: SI]];
        assign kh[w] = tg[w][TW] && tg[w][TW-1:0] == klw[PAW-1:12];
    end
    always_comb begin
        kw = '0;
        for (int w = 0; w < WAYS; w++) if (kh[w]) kw = kw | WI'(w);
    end
    //-----------------------------------------------------------------------
    // the vector unit's lines
    //-----------------------------------------------------------------------
    logic             q1_v, q1_st, q2_v, q2_h, q2_st, pb_need, pb_go, pb_in, q2_b, pb_f;
    logic [PAW-1:6]   q1_line, q2_line;
    logic [WAYS-1:0]  qh, dq2;
    for (genvar w = 0; w < WAYS; w++) begin : g_tag2
        (* ram_style = "distributed" *) logic [TW:0] tm [SETS];
        logic [TW:0] q;
        always_ff @(posedge clk)
            if (st == F_INIT || (tw_v && tw_way == WI'(w)))
                tm[st == F_INIT ? ini : tw_set] <= {tw_valid, f_line[PAW-1:12]};
        assign q     = tm[q1_line[6 +: SI]];
        assign qh[w] = q[TW] && q[TW-1:0] == q1_line[PAW-1:12] && (q1_st || dq2[w]);   // (a read: only a dirty one matters)
    end
    // Q2: the line is in hand, the next one, or on its way out
    assign q2_b    = (st != F_IDLE && f_line == q2_line) || (ns != N_NONE && n_line == q2_line) || (e_on && e_line == q2_line);
    assign pb_f    = st == F_PW && !e_on;
    assign pb_done = (q2_v && !pb_need && !q2_h && !q2_b) || pb_f;
    assign pb_in   = q1_v && (!q2_v || pb_done);
    assign pb_rdy  = (!q1_v || pb_in) && st != F_INIT;
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin q1_v <= 1'b0; q2_v <= 1'b0; pb_need <= 1'b0; end
        else begin
            q1_v    <= (pb_v && st != F_INIT) || (q1_v && !pb_in);
            q2_v    <= pb_in || (q2_v && !pb_done);
            pb_need <= q2_v && !pb_done;
        end
    always_ff @(posedge clk) begin
        if (pb_rdy) begin q1_line <= pb_line; q1_st <= pb_st; end
        if (pb_in)  begin q2_line <= q1_line; q2_st <= q1_st; q2_h <= |qh; end
    end
    // the next way of each set
    (* ram_style = "distributed" *) logic [WI-1:0] nw [SETS];
    logic [WI-1:0]    vw;
    assign vw = nw[kl[6 +: SI]];
    always_ff @(posedge clk)
        if (st == F_INIT || st == F_TAG) nw[st == F_INIT ? ini : f_line[6 +: SI]] <= st == F_INIT ? '0 : f_way + WI'(1);

    // the dirty bits: set by a store's write, cleared in F_DEC (never both)
    logic [WAYS-1:0]  dq;
    logic             d_clr, c_clr;      // a victim's, the walk's or a vector line's
    for (genvar w = 0; w < WAYS; w++) begin : g_dty
        (* ram_style = "distributed" *) logic dm [SETS];
        always_ff @(posedge clk)
            if ((d_clr || c_clr || n_go) ? tw_way == WI'(w) : (w_go && x_way == WI'(w)))
                dm[(d_clr || c_clr || n_go) ? tw_set : x_pa[6 +: SI]] <= !(d_clr || c_clr || n_go);
        assign dq[w] = dm[ns == N_DEC ? n_line[6 +: SI] : f_line[6 +: SI]];
        assign dq2[w] = dm[q1_line[6 +: SI]];
    end
    assign d_clr = st == F_DEC && !f_hit;

    //-----------------------------------------------------------------------
    // the store
    //-----------------------------------------------------------------------
    logic x_lk;                          // looked up in this cycle, for the next one
    logic sim_uc;
`ifdef M4_TRACE
    assign sim_uc = p_pa[PAW-1:6] == sim_uc_line;
`else
    assign sim_uc = 1'b0;
`endif
    assign x_wr    = x_hit && !x_at && !rr_v;
    assign w_go    = x_wr || a_wr;
    logic p_uc;
    assign p_uc    = uncached(p_pa[39:31]) || sim_uc;
    assign x_lk    = (x_sel ? !x_uc && !x_end : p_go && !p_uc) && !look && !tw_v && st != F_INIT;
    assign x_end   = x_wr || (x_uc && us_done) || (x_at && ph == A_END);
    assign p_go    = p_v && (!x_v || x_end);        // into x_*
    // the debugger's port is the SoC's DMA's too (P1 S5): while it waits no store more comes in, or a core
    // that goes on storing (a memset) kept it out for as long. One access, then stores again (M4_DBM takes
    // a few cycles between two)
    logic at_s;                          // an atomic, the stores before it all in
    assign at_s    = at_v && !dr_v;
    assign dr_take = dr_v && (!p_v || p_go) && !(eb_v && !(x_v && x_eb));
    assign at_take = (at_s || pt_v || eb_v) && !x_v && !p_v;
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin p_v <= 1'b0; x_v <= 1'b0; x_hit <= 1'b0; x_miss <= 1'b0; x_at <= 1'b0; x_uc <= 1'b0; x_pt <= 1'b0; x_eb <= 1'b0; us_v <= 1'b0; end
        else begin
            p_v    <= dr_take || (p_v && !p_go);
            x_v    <= p_go || at_take || (x_v && !x_end);
            if (p_go || at_take) begin x_at <= !p_go; x_uc <= p_go && p_uc; x_pt <= !p_go && !at_s && pt_v; x_eb <= !p_go && !at_s && !pt_v; end
            us_v   <= p_go ? p_uc : us_v && !us_done;
            x_hit  <= x_lk && (|kh);
            x_miss <= x_lk && !(|kh);
        end
    always_ff @(posedge clk) begin
        if (dr_take)      begin p_pa <= dr_pa; p_be <= dr_be; p_d <= dr_data; end
        if (p_go)         begin x_pa <= p_pa;  x_be <= p_be;  x_d <= p_d;     end
        else if (at_take) begin x_pa <= at_s ? at_pa : pt_v ? pt_pa : eb_pa; x_be <= at_s ? at_be : eb_be; x_d <= at_s ? at_data : eb_data;
                                a_op <= at_s ? at_op : (!pt_v && eb_we) ? AT_DW : AT_PT; a_w <= at_s && at_w; end
        x_way <= kw;                     // (the same one every cycle while the line stays)
    end
    assign us_pa = x_pa; assign us_be = x_be; assign us_data = x_d;

    //-----------------------------------------------------------------------
    // an atomic, cbo.zero
    //-----------------------------------------------------------------------
    logic             rs_v, a_sc1;       // the reservation; an SC without it
    logic [PAW-1:2]   rs_a, a_a;
    logic [63:0]      a_b;               // rs2
    assign a_a    = {x_pa, !x_be[0]};
    assign a_go   = x_at && ph == A_LK && x_hit && st == F_IDLE && !e_on;
    assign a_lock = x_at && (ph != A_LK || a_go);
    assign a_wr   = x_at && (ph == A_WR || ph == A_ZERO);
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin ph <= A_LK; rs_v <= 1'b0; a_k <= '0; end
        else begin
            case (ph)
                A_LK:   if (x_v && x_at && a_op == AT_SC && !(rs_v && rs_a == a_a)) ph <= A_END;
                        else if (a_go) begin
                            a_k <= x_zf ? 3'd7 : 3'd0;
                            ph  <= a_op == AT_ZERO ? A_ZERO : (a_op == AT_SC || a_op == AT_DW) ? A_NEW : A_RD;
                        end
                A_RD:   ph <= A_OLD;
                A_OLD:  ph <= (a_op == AT_LR || a_op == AT_PT) ? A_END : A_NEW;
                A_NEW:  ph <= A_WR;
                A_WR:   ph <= A_END;
                A_ZERO: begin a_k <= a_k + 3'd1; if (&a_k) ph <= A_END; end
                default: ph <= A_LK;     // A_END
            endcase
            if (ph == A_END && a_op == AT_LR)       rs_v <= 1'b1;
            else if (ph == A_END && a_op == AT_SC)  rs_v <= 1'b0;
        end
    always_ff @(posedge clk) begin
        a_sc1 <= ph == A_LK;             // (A_END straight from A_LK)
        if (ph == A_END && a_op == AT_LR) rs_a <= a_a;
        if (ph == A_OLD) a_o <= a_w ? (x_be[0] ? {{32{vq[31]}}, vq[31:0]} : {{32{vq[63]}}, vq[63:32]}) : vq;
        a_n <= (a_op == AT_SC || a_op == AT_DW) ? a_b : amo_calc(a_op, a_o, a_b);
    end
    assign a_b     = a_w ? (x_be[0] ? {{32{x_d[31]}}, x_d[31:0]} : {{32{x_d[63]}}, x_d[63:32]}) : x_d;
    assign a_wd    = ph == A_ZERO ? 64'd0 : a_w ? {2{a_n[31:0]}} : a_n;
    assign at_done = x_at && ph == A_END && !x_pt && !x_eb;
    assign pt_done = x_at && ph == A_END && x_pt;
    assign eb_done = x_at && ph == A_END && x_eb;
    assign pt_q    = a_o;
    assign at_q    = at_op == AT_SC ? {63'd0, a_sc1} : a_o;

    //-----------------------------------------------------------------------
    // the line
    //-----------------------------------------------------------------------
    logic cw_f;                          // cw_* is a fill's
    logic pick, pick_ld, ev_go, cl_go, c_any, x_nm;
    // the next line: in F_RUN, the line's own request taken; not the store's if it waits for this line
    // (not cbo.zero's: nothing to read ahead)
    assign x_nm    = x_miss && x_pa[PAW-1:6] != f_line && !(x_at && a_op == AT_ZERO);
    assign n_pick  = st == F_RUN && !pb_need && !f_z && !rd_v && ns == N_NONE && (ld_v || x_nm);
    assign n_dty   = n_vv && dq[n_way];
    assign n_wt    = e_on;                                      // after the write out under way (not n_dty's: dq -> tw_v -> M4_LDP's tags)
    assign n_go    = ns == N_DEC && st == F_RUN && !n_hit && n_line[6 +: SI] != f_line[6 +: SI] && !n_wt;
    assign ld_take = (pick && pick_ld) || (n_pick && pick_ld);
    assign ld_soon = st == F_RUN && r_v && f_ld && f_k == 3'd6;
    assign cl_go   = st == F_IDLE && !pick && !e_on && !x_v && !p_v && cl_v && !cl_done && !pb_need;
    assign pick    = st == F_IDLE && !e_on && !a_lock && !pb_need && (ld_v || x_miss);
    assign pb_go   = st == F_IDLE && !e_on && !a_lock && pb_need;
    assign pick_ld = ld_v && !((st == F_RUN ? x_nm : x_miss) && last);
    always_comb begin
        st_n = st; ns_n = ns;
        case (st)
            F_INIT: if (&ini) st_n = F_IDLE;
            F_IDLE: if (pb_go) st_n = F_PL; else if (pick) st_n = F_LOOK; else if (cl_go) st_n = F_CS;
            F_LOOK: st_n = F_DEC;
            F_DEC:  st_n = f_hit ? F_DONE : F_RUN;
            F_RUN:  if (rr_v && f_k == 3'd7) st_n = F_TAG;
            // (the last word is in cw_* in this cycle: the tag a cycle after it)
            // (not for a store's: the next line's first word may come 4 cycles after the last)
            F_TAG:  if (!cw_f) st_n = F_DONE;
            F_DONE: st_n = ns == N_NONE ? F_IDLE : ns == N_ASK ? F_RUN : F_NW;
            F_NW:   if (!e_on) st_n = F_LOOK;
            // the walk: a set's dirty ways, one after the other; the last one's write out waited for
            F_CS:   st_n = F_CW;
            F_CW:   if (c_any) st_n = F_CV; else if (&f_line[6 +: SI]) st_n = F_CE; else st_n = F_CS;
            F_CV:   if (!e_on) st_n = F_CS;
            F_CE:   if (!e_on) st_n = F_IDLE;
            F_PL:   st_n = F_PD;
            F_PD:   st_n = F_PW;
            F_PW:   if (!e_on) st_n = F_IDLE;
            default: st_n = F_IDLE;
        endcase
        case (ns)
            N_NONE: if (n_pick) ns_n = N_LOOK;
            N_LOOK: ns_n = N_DEC;
            N_DEC:  if (n_go) ns_n = N_ASK;
                    else if (!(n_wt && st == F_RUN) || n_hit) ns_n = N_SLOW;
            default: ;
        endcase
        if (st == F_DONE) ns_n = N_NONE;
    end
    always_comb begin
        f_line_n = f_line; n_line_n = n_line;
        if (st == F_IDLE) f_line_n = pb_go ? q2_line : cl_go ? '0 : pick_ld ? ld_line : x_pa[PAW-1:6];
        if (st == F_DONE && ns != N_NONE) f_line_n = n_line;
        if (st == F_CW && !c_any) f_line_n[6 +: SI] = f_line[6 +: SI] + SI'(1);
        if (ns == N_NONE) n_line_n = pick_ld ? ld_line : x_pa[PAW-1:6];
    end
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            st <= F_INIT; ns <= N_NONE; ini <= '0; cl_done <= 1'b0; last <= 1'b0; f_k <= '0; rd_v <= 1'b0;
        end else begin
            st <= st_n; ns <= ns_n;
            if (st == F_INIT) ini <= ini + SI'(1);
            if (pick || n_pick) last <= pick_ld;
            if (st == F_RUN && rr_v) f_k <= f_k + 3'd1;
            cl_done <= st == F_CE && !e_on;
            if ((d_clr && !f_z) || n_go) rd_v <= 1'b1;
            else if (rd_rdy) rd_v <= 1'b0;
        end
    always_ff @(posedge clk) begin
        f_line <= f_line_n; n_line <= n_line_n;
        if (st == F_IDLE) f_ld <= pick_ld;
        if (st == F_DONE && ns != N_NONE) begin f_ld <= n_ld; f_way <= n_way; end
        if (ns == N_NONE) n_ld <= pick_ld;
        if (ns == N_LOOK) begin n_hit <= |kh; n_way <= vw; n_vv <= tg[vw][TW]; n_vt <= tg[vw][TW-1:0]; end
        if (d_clr || n_go) rd_line <= n_go ? n_line : f_line;
        if (st == F_CS) begin c_any <= 1'b0; for (int w = WAYS - 1; w >= 0; w--) if (tg[w][TW] && dq[w]) begin c_any <= 1'b1; f_way <= WI'(w); end end
        if (st == F_CW) f_vt <= tg[f_way][TW-1:0];
        if (st == F_PL) begin f_hit <= |kh; f_way <= kw; f_vt <= f_line[PAW-1:12]; end
        if (st == F_LOOK) begin
            f_hit <= |kh; f_way <= vw;
            f_vv  <= tg[vw][TW]; f_vt <= tg[vw][TW-1:0];
        end
    end
    assign c_clr   = (st == F_CV && !e_on) || (st == F_PD && f_hit);
    assign ld_done = st == F_DONE && f_ld;
    // the tags' writes: the victim's way invalid, the line's valid
    assign tw_v     = d_clr || n_go || (st == F_PD && f_hit && q2_st) || (st == F_TAG && !cw_f);
    assign tw_valid = st == F_TAG;
    assign tw_way   = n_go ? n_way : f_way;
    assign tw_set   = n_go ? n_line[6 +: SI] : f_line[6 +: SI];
    assign tw_ppn   = f_line[PAW-1:12];

    //-----------------------------------------------------------------------
    // the D$'s data write: a fill's word, else the store (registered)
    //-----------------------------------------------------------------------
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin cw_v <= 1'b0; st_done <= 1'b0; end
        else begin cw_v <= rr_v || w_go; st_done <= x_wr || (x_uc && us_done); end
    always_ff @(posedge clk) begin
        cw_f    <= rr_v;
        cw_way  <= rr_v ? f_way : x_way;
        cw_addr <= rr_v ? {f_line[6 +: SI], f_k} : {x_pa[11:6], ph == A_ZERO ? a_k : x_pa[5:3]};
        cw_be   <= (rr_v || ph == A_ZERO) ? 8'hff : x_be;
        cw_data <= z_v ? 64'd0 : r_v ? r_data : x_at ? a_wd : x_d;
    end

    //-----------------------------------------------------------------------
    // a dirty victim's write out
    //-----------------------------------------------------------------------
    logic [3:0]       e_k;               // words asked of the copy
    // a cbo.zero's line in hand: a word of zeros a cycle, behind the victim's words as they are read
    assign z_v  = st == F_RUN && f_z && !(e_on && !e_k[3] && e_k[2:0] <= f_k);
    assign rr_v = r_v || z_v;            // (never both: nothing is asked of the L2 beside it)
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin f_z <= 1'b0; x_zf <= 1'b0; end
        else begin
            if (st == F_IDLE)         f_z <= pick && !pick_ld && x_at && a_op == AT_ZERO;
            else if (st == F_DONE)    f_z <= 1'b0;
            if (at_take)              x_zf <= 1'b0;
            else if (st == F_TAG && f_z) x_zf <= 1'b1;
        end
    logic             e_q;               // one asked last cycle
    logic [2:0]       e_kq;
    logic [WI-1:0]    e_way;
    assign ev_go = (d_clr && f_vv && dq[f_way]) || (st == F_CV && !e_on) || (st == F_PD && f_hit && dq[f_way]) || (n_go && n_dty);
    (* ram_style = "block" *) logic [63:0] vm [WAYS*SETS*8];       // the copy of the data
    always_ff @(posedge clk)
        if (cw_v) for (int b = 0; b < 8; b++) if (cw_be[b]) vm[{cw_way, cw_addr}][b*8 +: 8] <= cw_data[b*8 +: 8];
    always_ff @(posedge clk) vq <= vm[ph == A_RD ? {x_way, x_pa[11:3]} : {e_way, e_line[6 +: SI], e_k[2:0]}];   // (never both)
    (* ram_style = "distributed" *) logic [63:0] eb [8];
    always_ff @(posedge clk) if (e_q) eb[e_kq] <= vq;
    assign wr_data = eb[wr_word];
    assign wr_line = e_line;
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin e_on <= 1'b0; e_k <= '0; e_q <= 1'b0; wr_v <= 1'b0; end
        else begin
            e_q <= e_on && !e_k[3];
            if (ev_go) begin e_on <= 1'b1; e_k <= '0; end
            else begin
                if (e_on && !e_k[3]) e_k <= e_k + 4'd1;
                if (wr_done)         e_on <= 1'b0;
            end
            // all 8 in the buffer by the time the L2 has taken the request
            if (wr_done)                                wr_v <= 1'b0;
            else if (e_q && e_kq == 3'd7)               wr_v <= 1'b1;
        end
    always_ff @(posedge clk) begin
        e_kq <= e_k[2:0];
        if (ev_go) begin e_line <= n_go ? {n_vt, n_line[6 +: SI]} : {f_vt, f_line[6 +: SI]}; e_way <= tw_way; end
    end

`ifndef SYNTHESIS
    // a victim's word is read before the fill writes over it
    always_ff @(posedge clk)
        if (rst_n && rr_v && e_on && !e_k[3] && e_way == f_way && e_line[6 +: SI] == f_line[6 +: SI] && f_k >= e_k[2:0])
            $error("M4_DMISS: the fill's word %0d before the victim's is read (%0d)", f_k, e_k);
    always_ff @(posedge clk)
        if (rst_n && r_v && (st != F_RUN || f_z)) $error("M4_DMISS: a word with no fill");
    always_ff @(posedge clk)
        if (rst_n && look && l_line != (ns == N_LOOK || ns == N_DEC ? n_line : f_line)) $error("M4_DMISS: another line looked up");
    always_ff @(posedge clk)
        if (rst_n && a_lock && ph != A_END && (st != F_IDLE || e_on || !(|kh))) $error("M4_DMISS: an atomic's line not held");
`endif
endmodule
