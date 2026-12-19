`timescale 1ns/1ps
//---------------------------------------------------------------------------
// M4_TRAIN : the training of M4_FETCH's TAGE and BTB from commit (P1 S2.4)
//
// The committed branches and indirect jumps, a block at a time from the core's
// queue (q_*, taken with q_take), with the history the block was
// predicted with (the FTQ's). TAGE's entries are read again here, from a copy of the
// tables (block RAMs written beside M4_FETCH's, with the same tw_*), so that an
// update starts from what the ones before it wrote. (S1.2b wrote back the entries
// as read at the prediction: with some 15 blocks in flight most updates were
// made from old ones, and the FTQ had to keep 80 bits a block for it.)
//
//   T0  q_* taken, unless the same block (by the table's index) is in T1 .. T4: it
//       would read its entries before they are written
//   T1  the indices and the tags (the history folded: M4_PKG's, as M4_FETCH's)
//   T2  the copies read (T3: their output registers)
//   T4  the tables that hit
//   T5  the update, into tw_* (written at the end of the cycle after)
//
// A block at a time: q_br has a bit a parcel where a branch of the block ended (those
// committed together or close to each other: the core's queue gathers them), q_tk
// the taken one. The block has one entry a table, so they are one update. (One branch
// at a time needed 5 cycles for each of the 3 branches a block of CoreMark's state
// machine has, and what the queue had to drop was often a loop's exit: 6 % of the
// cycles came and went with the queue's depth.)
//
// The update, as Seznec's TAGE with an entry a block (Plan/model/bp.cpp, the same rule):
//   - the provider (the longest history that hits, else the base table): its
//     counters for the branches' parcels; its useful count u down when it was wrong
//     and the next one that hits (the alternate) right, up the other way round
//   - on a misprediction, a new entry in the first longer table whose entry
//     there has u = 0 (those passed over: u down): the branches weakly their way,
//     the other parcels as the provider has them
//---------------------------------------------------------------------------
module M4_TRAIN
    import M4_PKG::*;
(
    input  logic                  clk,
    input  logic                  rst_n,
    input  logic                  q_v,
    input  logic [22:4]           q_blk,         // the block's address (what the tables use of it)
    input  logic [7:0]            q_br, q_tk,    // a branch's last parcel; it was taken
    input  logic                  q_btb,         // an indirect jump for the BTB,
    input  logic [2:0]            q_off,         //  its last parcel and its target
    input  logic [VA-1:1]         q_tgt,
    input  logic [THL-1:0]        q_hist,
    output logic                  q_take,
    // M4_FETCH's tables' writes (registers)
    output logic [TNT:0]          tw_v,
    output logic [TNT:0][9:0]     tw_idx,
    output logic [TNT:0][TEW-1:0] tw_d,
    output logic                  bw_v,
    output logic [8:0]            bw_idx,
    output logic [51:0]           bw_d
);
    logic [4:1]           t_v;                   // a block in T1 .. T4
    logic [4:1][9:0]      t_b;                   // its index
    logic                 t5_v;
    logic [5:1][7:0]      t_tk, t_br;
    logic                 same;
    always_comb begin
        same = 1'b0;
        for (int s = 1; s <= 4; s++) same = same | (t_v[s] && t_b[s] == q_blk[13:4]);
    end
    assign q_take = q_v && !same;
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin t_v <= '0; t5_v <= 1'b0; bw_v <= 1'b0; end
        else begin
            t_v  <= {t_v[3:1], q_take && (|q_br)};
            t5_v <= t_v[4];
            bw_v <= q_take && q_btb;
        end
    // T0: the queue's head
    logic [21:4]     t1_blk;
    logic [THL-1:0]  t1_h;
    always_ff @(posedge clk) begin
        t_b    <= {t_b[3:1], q_blk[13:4]};
        t_tk   <= {t_tk[4:1], q_tk};
        t_br   <= {t_br[4:1], q_br};
        t1_blk <= q_blk[21:4];
        t1_h   <= q_hist;
        bw_idx <= q_blk[12:4];
        bw_d   <= {1'b1, q_blk[22:13], q_off, q_tgt};
    end
    // T1: the indices and the tags; T2, T3: the copies read
    logic [5:2][TNT:0][9:0] t_ix;
    logic [5:2][TNT:1][7:0] t_g;
    logic [TNT:0][TEW-1:0]  r1, r2, t5_e;
    logic [TNT:1]           t5_h;
    always_ff @(posedge clk) begin
        for (int j = 0; j <= TNT; j++) t_ix[2][j] <= tg_idx(j, t1_blk[13:4], t1_h);
        for (int j = 1; j <= TNT; j++) t_g[2][j]  <= tg_tag(j, t1_blk[21:14], t1_h);
        t_ix[5:3] <= t_ix[4:2]; t_g[5:3] <= t_g[4:2];
    end
    (* ram_style = "block" *) logic [15:0] c0 [1024];
    initial for (int i = 0; i < 1024; i++) c0[i] = '0;
    always_ff @(posedge clk) begin
        if (tw_v[0]) c0[tw_idx[0]] <= tw_d[0][15:0];
        r1[0] <= TEW'(c0[t_ix[2][0]]);
        r2[0] <= r1[0];
    end
    for (genvar j = 1; j <= TNT; j++) begin : g_c
        (* ram_style = "block" *) logic [TEW-1:0] cm [1024];
        initial for (int i = 0; i < 1024; i++) cm[i] = '0;
        always_ff @(posedge clk) begin
            if (tw_v[j]) cm[tw_idx[j]] <= tw_d[j];
            r1[j] <= cm[t_ix[2][j]];
            r2[j] <= r1[j];
        end
    end
    // T4: the tables that hit
    always_ff @(posedge clk) begin
        t5_e <= r2;
        for (int j = 1; j <= TNT; j++) t5_h[j] <= r2[j][31:24] == t_g[4][j];
    end

    // T5: the update
    logic [TNT:0]          we;
    logic [TNT:0][TEW-1:0] wd;
    always_comb begin
        logic              wrong, more, ud, uu;
        logic [7:0]        br, tk, pr, alt;      // the provider's and the alternate's predictions
        logic [TNT:0]      pv;                   // the provider
        logic [TNT:0][7:0][2:0] c;               // the counters, of the base table made 3 bits (weak)
        logic [7:0][2:0]   pc, nc;
        br = t_br[5]; tk = t_tk[5];
        for (int q = 0; q < 8; q++) begin
            c[0][q] = t5_e[0][2*q + 1] ? 3'd4 : 3'd3;
            for (int j = 1; j <= TNT; j++) c[j][q] = t5_e[j][3*q +: 3];
        end
        // from the base table up
        pv = (TNT+1)'(1); pc = c[0];
        for (int q = 0; q < 8; q++) pr[q] = c[0][q][2];
        alt = pr;
        for (int j = 1; j <= TNT; j++)
            if (t5_h[j]) begin
                alt = pr; pv = (TNT+1)'(1) << j; pc = c[j];
                for (int q = 0; q < 8; q++) pr[q] = c[j][q][2];
            end
        wrong = |(br & (pr ^ tk));
        ud    = |(br & (pr ^ alt) & (pr ^ tk));
        uu    = |(br & (pr ^ alt));
        for (int q = 0; q < 8; q++) nc[q] = !br[q] ? pc[q] : tk[q] ? 3'd4 : 3'd3;       // a new entry's
        we = '0;
        wd[0] = t5_e[0];
        for (int q = 0; q < 8; q++) begin
            logic [1:0] b;
            b = t5_e[0][2*q +: 2];
            if (br[q]) wd[0][2*q +: 2] = tk[q] ? (b == 2'd3 ? b : b + 2'd1) : (b == 2'd0 ? b : b - 2'd1);
        end
        we[0] = pv[0];
        more  = pv[0] & wrong;                   // a new entry still to place
        for (int j = 1; j <= TNT; j++) begin
            logic [1:0] u;
            logic [2:0] k;
            u = t5_e[j][33:32];
            wd[j] = t5_e[j];
            if (pv[j]) begin
                we[j] = 1'b1;
                for (int q = 0; q < 8; q++) begin
                    k = c[j][q];
                    if (br[q]) wd[j][3*q +: 3] = tk[q] ? (k == 3'd7 ? k : k + 3'd1) : (k == 3'd0 ? k : k - 3'd1);
                end
                if (ud)      wd[j][33:32] = u == 2'd0 ? u : u - 2'd1;
                else if (uu) wd[j][33:32] = u == 2'd3 ? u : u + 2'd1;
                more = wrong;
            end else if (more) begin
                we[j] = 1'b1;
                if (u != 2'd0) wd[j][33:32] = u - 2'd1;
                else begin wd[j] = {2'd0, t_g[5][j], nc}; more = 1'b0; end
            end
        end
    end
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) tw_v <= '0;
        else        tw_v <= {(TNT+1){t5_v}} & we;
    always_ff @(posedge clk) begin tw_d <= wd; tw_idx <= t_ix[5]; end
endmodule
