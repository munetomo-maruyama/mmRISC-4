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
//   a store    the oldest committed one (dr_*), taken into x_*: X1 its line
//              looked up, X2 written into the D$ if there (cw_*, registered;
//              st_done in the cycle of cw_v: the core frees its entry a cycle
//              later), its line dirty; else x_miss asks for the line and the
//              look-up is repeated every cycle until it hits. One every 2
//              cycles. A refill's word goes first.
//   a line     for a load (ld_v, held until ld_done) or the store, in turn when
//              both ask, one at a time, after the write out before it:
//     F_LOOK   the tags (the store's look-up waits). There already: F_DONE
//     F_DEC    the way's tag invalid; its dirty bit read and cleared; the L2
//              asked (rd_v)
//     F_RUN    the 8 words, as they come, through cw_*
//     F_TAG    the tag valid, a cycle after the last word's write (a load that
//              sees the tag in M1 read its way in EX, the cycle before)
//     F_DONE   ld_done for a load's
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
//     A_END  at_done, at_q: the old value, an SC's 0 (done) or 1 (not)
//   The reservation: LR sets it to its address; an SC succeeds if it is set to
//   the SC's own, and clears it (nothing else does: one hart, Spike's rule).
//   An SC without it ends at once.
//
// An uncached store (a device's) does not look at the D$: us_* until us_done,
// then st_done (no cw_v): in order with the others.
//
// fence.i (cl_v until cl_done): with nothing else in hand, the sets walked, every
// dirty line written out as a victim is; the lines stay, clean.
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
    // fence.i: every dirty line written out, held until cl_done
    input  logic             cl_v,
    output logic             cl_done,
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
    typedef enum logic [3:0] { F_INIT, F_IDLE, F_LOOK, F_DEC, F_RUN, F_TAG, F_DONE, F_CS, F_CW, F_CV, F_CE } st_t;
    st_t              st;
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

    // the store in hand
    logic             x_v, x_hit, x_miss, x_wr;
    logic [PAW-1:3]   x_pa;
    logic [7:0]       x_be;
    logic [63:0]      x_d;
    logic [WI-1:0]    x_way;
    logic             x_at, x_uc;        // an atomic (or zero); uncached
    typedef enum logic [2:0] { A_LK, A_RD, A_OLD, A_NEW, A_WR, A_ZERO, A_END } at_t;
    at_t              ph;
    logic [2:0]       a_k;
    logic [63:0]      a_o, a_n, a_wd;    // the old value, the new one, at its place
    logic             a_go, a_lock, a_wr, w_go;

    //-----------------------------------------------------------------------
    // the copy of the tags: one read port
    //-----------------------------------------------------------------------
    logic             look;              // the port is the line's
    logic [63:0]      vq;                // the copy of the data, read
    logic [PAW-1:6]   kl;                // the line looked up
    logic [WAYS-1:0][TW:0] tg;
    logic [WAYS-1:0]  kh;
    logic [WI-1:0]    kw;
    assign look = st == F_LOOK || st == F_CS || st == F_CW;
    assign kl   = look ? f_line : x_pa[PAW-1:6];
    for (genvar w = 0; w < WAYS; w++) begin : g_tag
        (* ram_style = "distributed" *) logic [TW:0] tm [SETS];
        always_ff @(posedge clk)
            if (st == F_INIT || (tw_v && tw_way == WI'(w)))
                tm[st == F_INIT ? ini : f_line[6 +: SI]] <= {tw_valid, f_line[PAW-1:12]};
        assign tg[w] = tm[kl[6 +: SI]];
        assign kh[w] = tg[w][TW] && tg[w][TW-1:0] == kl[PAW-1:12];
    end
    always_comb begin
        kw = '0;
        for (int w = 0; w < WAYS; w++) if (kh[w]) kw = kw | WI'(w);
    end
    // the next way of each set
    (* ram_style = "distributed" *) logic [WI-1:0] nw [SETS];
    logic [WI-1:0]    vw;
    assign vw = nw[f_line[6 +: SI]];
    always_ff @(posedge clk)
        if (st == F_INIT || st == F_TAG) nw[st == F_INIT ? ini : f_line[6 +: SI]] <= st == F_INIT ? '0 : f_way + WI'(1);

    // the dirty bits: set by a store's write, cleared in F_DEC (never both)
    logic [WAYS-1:0]  dq;
    logic             d_clr, c_clr;      // a victim's, the walk's
    for (genvar w = 0; w < WAYS; w++) begin : g_dty
        (* ram_style = "distributed" *) logic dm [SETS];
        always_ff @(posedge clk)
            if ((d_clr || c_clr) ? f_way == WI'(w) : (w_go && x_way == WI'(w)))
                dm[(d_clr || c_clr) ? f_line[6 +: SI] : x_pa[6 +: SI]] <= !(d_clr || c_clr);
        assign dq[w] = dm[f_line[6 +: SI]];
    end
    assign d_clr = st == F_DEC && !f_hit;

    //-----------------------------------------------------------------------
    // the store
    //-----------------------------------------------------------------------
    logic x_lk;                          // looked up in this cycle, for the next one
    logic x_end;                         // what is in hand ends
    logic sim_uc;
`ifdef M4_TRACE
    assign sim_uc = dr_pa[PAW-1:6] == sim_uc_line;
`else
    assign sim_uc = 1'b0;
`endif
    assign x_wr    = x_hit && !x_at && !r_v;
    assign w_go    = x_wr || a_wr;
    assign x_lk    = x_v && !x_uc && !x_end && !look && !tw_v && st != F_INIT;
    assign x_end   = x_wr || (x_uc && us_done) || (x_at && ph == A_END);
    assign dr_take = dr_v && (!x_v || x_end);
    logic at_take;                       // (the store queue is empty: dr_v is 0)
    assign at_take = at_v && !x_v && !dr_v;
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin x_v <= 1'b0; x_hit <= 1'b0; x_miss <= 1'b0; x_at <= 1'b0; x_uc <= 1'b0; us_v <= 1'b0; end
        else begin
            x_v    <= dr_take || at_take || (x_v && !x_end);
            if (dr_take || at_take) begin x_at <= !dr_take; x_uc <= dr_take && (uncached(dr_pa[39:31]) || sim_uc); end
            us_v   <= dr_take ? uncached(dr_pa[39:31]) || sim_uc : us_v && !us_done;
            x_hit  <= x_lk && (|kh);
            x_miss <= x_lk && !(|kh);
        end
    always_ff @(posedge clk) begin
        if (dr_take)      begin x_pa <= dr_pa; x_be <= dr_be; x_d <= dr_data; end
        else if (at_take) begin x_pa <= at_pa; x_be <= at_be; x_d <= at_data; end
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
                // (at_op, at_w stay until at_done)
                A_LK:   if (x_v && x_at && at_op == AT_SC && !(rs_v && rs_a == a_a)) ph <= A_END;
                        else if (a_go) ph <= at_op == AT_ZERO ? A_ZERO : at_op == AT_SC ? A_NEW : A_RD;
                A_RD:   ph <= A_OLD;
                A_OLD:  ph <= at_op == AT_LR ? A_END : A_NEW;
                A_NEW:  ph <= A_WR;
                A_WR:   ph <= A_END;
                A_ZERO: begin a_k <= a_k + 3'd1; if (&a_k) ph <= A_END; end
                default: ph <= A_LK;     // A_END
            endcase
            if (ph == A_END && at_op == AT_LR)      rs_v <= 1'b1;
            else if (ph == A_END && at_op == AT_SC) rs_v <= 1'b0;
        end
    always_ff @(posedge clk) begin
        a_sc1 <= ph == A_LK;             // (A_END straight from A_LK)
        if (ph == A_END && at_op == AT_LR) rs_a <= a_a;
        if (ph == A_OLD) a_o <= at_w ? (x_be[0] ? {{32{vq[31]}}, vq[31:0]} : {{32{vq[63]}}, vq[63:32]}) : vq;
        a_n <= at_op == AT_SC ? a_b : amo_calc(at_op, a_o, a_b);
    end
    assign a_b     = at_w ? (x_be[0] ? {{32{x_d[31]}}, x_d[31:0]} : {{32{x_d[63]}}, x_d[63:32]}) : x_d;
    assign a_wd    = ph == A_ZERO ? 64'd0 : at_w ? {2{a_n[31:0]}} : a_n;
    assign at_done = x_at && ph == A_END;
    assign at_q    = at_op == AT_SC ? {63'd0, a_sc1} : a_o;

    //-----------------------------------------------------------------------
    // the line
    //-----------------------------------------------------------------------
    logic pick, pick_ld, ev_go, cl_go, c_any;
    assign cl_go   = st == F_IDLE && !pick && !e_on && !x_v && cl_v && !cl_done;
    assign pick    = st == F_IDLE && !e_on && !a_lock && (ld_v || x_miss);
    assign pick_ld = ld_v && !(x_miss && last);
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            st <= F_INIT; ini <= '0; cl_done <= 1'b0; last <= 1'b0; f_k <= '0; rd_v <= 1'b0;
        end else begin
            case (st)
                F_INIT: begin ini <= ini + SI'(1); if (&ini) st <= F_IDLE; end
                F_IDLE: if (pick) begin st <= F_LOOK; last <= pick_ld; end
                        else if (cl_go) st <= F_CS;
                F_LOOK: st <= F_DEC;
                F_DEC:  st <= f_hit ? F_DONE : F_RUN;
                F_RUN:  if (r_v) begin f_k <= f_k + 3'd1; if (f_k == 3'd7) st <= F_TAG; end
                // (the last word is in cw_* in this cycle: the tag a cycle after it)
                F_TAG:  if (!cw_v) st <= F_DONE;
                F_DONE: st <= F_IDLE;
                // the walk: a set's dirty ways, one after the other; the last one's write out waited for
                F_CS:   st <= F_CW;
                F_CW:   if (c_any) st <= F_CV; else if (&f_line[6 +: SI]) st <= F_CE; else st <= F_CS;
                F_CV:   if (!e_on) st <= F_CS;
                F_CE:   if (!e_on) st <= F_IDLE;
                default: st <= F_IDLE;
            endcase
            cl_done <= st == F_CE && !e_on;
            if (d_clr)       rd_v <= 1'b1;
            else if (rd_rdy) rd_v <= 1'b0;
        end
    always_ff @(posedge clk) begin
        if (st == F_IDLE) begin f_line <= cl_go ? '0 : pick_ld ? ld_line : x_pa[PAW-1:6]; f_ld <= pick_ld; end
        if (st == F_CS) begin c_any <= 1'b0; for (int w = WAYS - 1; w >= 0; w--) if (tg[w][TW] && dq[w]) begin c_any <= 1'b1; f_way <= WI'(w); end end
        if (st == F_CW) begin f_vt <= tg[f_way][TW-1:0]; if (!c_any) f_line[6 +: SI] <= f_line[6 +: SI] + SI'(1); end
        if (st == F_LOOK) begin
            f_hit <= |kh; f_way <= vw;
            f_vv  <= tg[vw][TW]; f_vt <= tg[vw][TW-1:0];
        end
    end
    assign c_clr   = st == F_CV && !e_on;
    assign rd_line = f_line;
    assign ld_done = st == F_DONE && f_ld;
    // the tags' writes: the victim's way invalid, the line's valid
    assign tw_v     = d_clr || (st == F_TAG && !cw_v);
    assign tw_valid = st == F_TAG;
    assign tw_way   = f_way;
    assign tw_set   = f_line[6 +: SI];
    assign tw_ppn   = f_line[PAW-1:12];

    //-----------------------------------------------------------------------
    // the D$'s data write: a fill's word, else the store (registered)
    //-----------------------------------------------------------------------
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin cw_v <= 1'b0; st_done <= 1'b0; end
        else begin cw_v <= r_v || w_go; st_done <= x_wr || (x_uc && us_done); end
    always_ff @(posedge clk) begin
        cw_way  <= r_v ? f_way : x_way;
        cw_addr <= r_v ? {f_line[6 +: SI], f_k} : {x_pa[11:6], ph == A_ZERO ? a_k : x_pa[5:3]};
        cw_be   <= (r_v || ph == A_ZERO) ? 8'hff : x_be;
        cw_data <= r_v ? r_data : x_at ? a_wd : x_d;
    end

    //-----------------------------------------------------------------------
    // a dirty victim's write out
    //-----------------------------------------------------------------------
    logic [3:0]       e_k;               // words asked of the copy
    logic             e_q;               // one asked last cycle
    logic [2:0]       e_kq;
    logic [PAW-1:6]   e_line;
    logic [WI-1:0]    e_way;
    assign ev_go = (d_clr && f_vv && dq[f_way]) || c_clr;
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
        if (ev_go) begin e_line <= {f_vt, f_line[6 +: SI]}; e_way <= f_way; end
    end

`ifndef SYNTHESIS
    // a victim's word is read before the fill writes over it
    always_ff @(posedge clk)
        if (rst_n && r_v && e_on && !e_k[3] && e_way == f_way && f_k >= e_k[2:0])
            $error("M4_DMISS: the fill's word %0d before the victim's is read (%0d)", f_k, e_k);
    always_ff @(posedge clk)
        if (rst_n && r_v && st != F_RUN) $error("M4_DMISS: a word with no fill");
    always_ff @(posedge clk)
        if (rst_n && a_lock && ph != A_END && (st != F_IDLE || e_on || !(|kh))) $error("M4_DMISS: an atomic's line not held");
`endif
endmodule
