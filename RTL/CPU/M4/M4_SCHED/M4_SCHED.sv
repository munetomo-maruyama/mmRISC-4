`timescale 1ns/1ps
//---------------------------------------------------------------------------
// M4_SCHED : mmRISC-4's integer scheduler (P0 prototype, loop 1)
//
// Distributed issue queues with one dependency matrix over all of them
// (no tag CAM in the wakeup loop) and an age matrix per queue:
//
//   queues 0 .. NQA-1   ALU queues of EA entries, one grant each
//                       (queue 0 also takes MUL / DIV / system: the steering's business)
//   queue  NQA          memory queue of EM entries, two grants: the oldest
//                       ready load (port NQA) and the oldest ready store (port NQA+1)
//
//   global entry index: queue q, entry e -> q*EA + e;  memory: NQA*EA + e
//
// The loop that must close in one cycle (Doc/TARGET_SPEC_J.md 4.2):
//
//   P (registered pending matrix) -> ready = ~|P[i]        3 LUT levels
//                                 -> oldest ready (age)     2
//                                 -> grant -> P & ~wake     1
//
// Second version (2026-12-07, after Vivado gave 11 to 14 levels and 81 MHz):
// nothing but the wake may depend on the grant in the next state of P. The
// part of P's next state that does not depend on this cycle's grants (new
// rows, cleared and re-armed columns, P & ~avl) is computed beside the loop
// as `early`, and P_next = early & ~(keep & wake): one LUT after the wake.
// A miss is registered and acted on a cycle later (k_v_r); in that cycle no
// grant is made, so the grant never feeds the take-back. The age matrix of
// the memory queue holds only older entries of the same kind (load / store),
// so its select is the same as an ALU queue's.
//
// D[i][j] = 1: entry i reads the result of entry j (set at dispatch by
// comparing the sources with the destinations of the valid entries, a CAM
// outside the loop, and with those of the older µops of the same group).
// P[i][j] = D[i][j] & ~avl[j]: still waiting. avl[j]: j's result can be used
// by a µop selected in this cycle. A µop of latency L granted in cycle t
// wakes its column so that a dependent can be granted in cycle t + L
// (L = 1: back to back, from the grant itself; L >= 2: from a registered
// count, a short path).
//
// Loads wake speculatively (assuming a hit). The hit / miss is known KD
// cycles after the load's grant: on a miss (k_v, k_idx in cycle T) every
// entry granted in cycles T-SHADOW+1 .. T is taken back in cycle T+1 (the
// datapath squashes the same µops), no grant is made in T+1, their columns
// and the load's are armed again from D, and the load waits for a refill
// (blk, any refill releases all). An entry leaves when it is granted, awake and old
// enough not to be taken back: SHADOW cycles, a load KD + 1.
//
// Dispatch: up to W µops a cycle, at most 2 into one queue (the steering's
// contract with q_ok: a queue with q_ok has at least 2 free entries). In a
// queue the first µop takes the lowest free entry, the second the highest.
//
// fl: entries flushed (a mispredicted branch's younger µops, from outside).
//---------------------------------------------------------------------------
module M4_SCHED #(
    parameter int NQA    = 3,      // ALU queues
    parameter int EA     = 10,     // entries per ALU queue
    parameter int EM     = 12,     // entries of the memory queue
    parameter int W      = 3,      // dispatch width
    parameter int TAGW   = 7,      // physical register tag bits
    parameter int LATW   = 3,      // latency field (1 .. 2**LATW-1)
    parameter int KD     = 4,      // load grant -> hit / miss known (cycles)
    parameter int LLAT   = 4,      // load-use latency (a load's wake latency)
    parameter int SHADOW = 2,      // grants taken back on a miss: those of fewer cycles before
    // derived
    parameter int N      = NQA*EA + EM,
    parameter int IDXW   = $clog2(N),
    parameter int NP     = NQA + 2,
    parameter int QW     = $clog2(NQA + 1)
)(
    input  logic                 clk,
    input  logic                 rst_n,
    // dispatch
    input  logic [W-1:0]         d_v,
    input  logic [QW-1:0]        d_q   [W],
    input  logic [W-1:0]         d_ld,        // memory queue: 1 load port, 0 store port
    input  logic [LATW-1:0]      d_lat [W],   // wake latency (loads: LLAT)
    input  logic [W-1:0]         d_s1v,
    input  logic [TAGW-1:0]      d_s1  [W],
    input  logic [W-1:0]         d_s2v,
    input  logic [TAGW-1:0]      d_s2  [W],
    input  logic [W-1:0]         d_dv,
    input  logic [TAGW-1:0]      d_d   [W],
    output logic [IDXW-1:0]      d_idx [W],   // the entry each µop took
    output logic [NQA:0]         q_ok,        // registered: at least 2 free entries
    // grants
    output logic [NP-1:0]        g_v,
    output logic [IDXW-1:0]      g_idx [NP],
    output logic [N-1:0]         g_oh,        // all grants, one-hot over the entries
    // load miss and refill
    input  logic                 k_v,
    input  logic [IDXW-1:0]      k_idx,
    input  logic                 refill,
    // flush
    input  logic [N-1:0]         fl
);

    localparam int MB = NQA*EA;    // first entry of the memory queue

    initial begin
        assert (SHADOW >= KD - LLAT + 1) else $error("M4_SCHED: SHADOW too small");
        assert (LLAT >= 2) else $error("M4_SCHED: loads wake from the counter");
    end

    //-----------------------------------------------------------------------
    // state
    //-----------------------------------------------------------------------
    logic [N-1:0]      v, iss, avl, blk, isld, dvld, lat1, wq, ta;
    logic [N-1:0]      Dm [N];          // dependency matrix, row = consumer
    logic [N-1:0]      Pm [N];          // pending matrix
    logic [LATW-1:0]   cnt [N];         // wake count for latency >= 3
    logic [LATW-1:0]   latr [N];
    logic [2:0]        age [N];         // cycles since the grant (saturating)
    logic [TAGW-1:0]   dtag [N];
    logic [EA-1:0]     Oa [NQA][EA];    // Oa[q][i][j]: j older than i
    logic [EM-1:0]     Om [EM];         // Om[i][j]: j older than i and of the same kind
    logic              kr;              // a miss of the last cycle
    logic [IDXW-1:0]   kr_idx;
    logic [N-1:0]      alloc;           // entries allocated in this cycle
    logic [IDXW-1:0]   aidx [W];
    logic [W-1:0]      a_v;

    //-----------------------------------------------------------------------
    // ready and select
    //-----------------------------------------------------------------------
    logic [N-1:0] rdy, gnt;
    always_comb begin
        for (int i = 0; i < N; i++)
            rdy[i] = v[i] & ~iss[i] & ~blk[i] & ~kr & ~(|Pm[i]);
    end

    always_comb begin
        gnt = '0;
        for (int q = 0; q < NQA; q++) begin
            for (int i = 0; i < EA; i++)
                gnt[q*EA + i] = rdy[q*EA + i] & ~(|(Oa[q][i] & rdy[q*EA +: EA]));
        end
        for (int i = 0; i < EM; i++)
            gnt[MB + i] = rdy[MB + i] & ~(|(Om[i] & rdy[MB +: EM]));
    end
    assign g_oh = gnt;

    // grant outputs (one-hot to index by OR, no priority: one grant per port)
    always_comb begin
        for (int p = 0; p < NP; p++) begin
            g_v[p]   = 1'b0;
            g_idx[p] = '0;
        end
        for (int q = 0; q < NQA; q++)
            for (int i = 0; i < EA; i++)
                if (gnt[q*EA + i]) begin
                    g_v[q]   = 1'b1;
                    g_idx[q] = g_idx[q] | IDXW'(q*EA + i);
                end
        for (int i = 0; i < EM; i++)
            if (gnt[MB + i]) begin
                if (isld[MB + i]) begin
                    g_v[NQA]     = 1'b1;
                    g_idx[NQA]   = g_idx[NQA] | IDXW'(MB + i);
                end else begin
                    g_v[NQA+1]   = 1'b1;
                    g_idx[NQA+1] = g_idx[NQA+1] | IDXW'(MB + i);
                end
            end
    end

    //-----------------------------------------------------------------------
    // wake, take back, leave
    //-----------------------------------------------------------------------
    logic [N-1:0] wake, unis, rearm, freee, kmask;
    always_comb begin
        kmask = '0;
        if (kr) kmask[kr_idx] = 1'b1;
        for (int j = 0; j < N; j++) begin
            wake[j]  = (gnt[j] & lat1[j]) | wq[j];
            unis[j]  = kr & ((iss[j] & (age[j] <= 3'(SHADOW))) | kmask[j]);
            rearm[j] = unis[j];
            freee[j] = v[j] & iss[j] & avl[j] & ~unis[j]
                     & (age[j] >= (isld[j] ? 3'(KD + 1) : 3'(SHADOW)));
        end
    end

    logic [N-1:0] avl_n;
    always_comb begin
        for (int j = 0; j < N; j++)
            avl_n[j] = (rearm[j] | alloc[j]) ? 1'b0 : (avl[j] | wake[j]);
    end

    //-----------------------------------------------------------------------
    // allocation
    //-----------------------------------------------------------------------
    always_comb begin
        alloc = '0;
        for (int k = 0; k < W; k++) begin
            logic first;
            logic [IDXW-1:0] lo, hi;
            first = 1'b1;
            for (int m = 0; m < k; m++)
                if (d_v[m] && d_q[m] == d_q[k]) first = 1'b0;
            lo = '0; hi = '0;
            if (d_q[k] == QW'(NQA)) begin
                for (int e = EM-1; e >= 0; e--) if (!v[MB + e]) lo = IDXW'(MB + e);
                for (int e = 0; e < EM; e++)    if (!v[MB + e]) hi = IDXW'(MB + e);
            end else begin
                for (int q = 0; q < NQA; q++)
                    if (d_q[k] == QW'(q)) begin
                        for (int e = EA-1; e >= 0; e--) if (!v[q*EA + e]) lo = IDXW'(q*EA + e);
                        for (int e = 0; e < EA; e++)    if (!v[q*EA + e]) hi = IDXW'(q*EA + e);
                    end
            end
            aidx[k] = first ? lo : hi;
            a_v[k]  = d_v[k];
            if (d_v[k]) alloc[aidx[k]] = 1'b1;
        end
    end
    always_comb for (int k = 0; k < W; k++) d_idx[k] = aidx[k];

    // the new rows: CAM against the valid entries, then the older µops of the group
    logic [N-1:0] nrow [W];
    always_comb begin
        for (int k = 0; k < W; k++) begin
            for (int j = 0; j < N; j++)
                nrow[k][j] = v[j] & dvld[j] &
                             ((d_s1v[k] && dtag[j] == d_s1[k]) || (d_s2v[k] && dtag[j] == d_s2[k]));
            for (int m = 0; m < k; m++)
                if (d_v[m] && d_dv[m] &&
                    ((d_s1v[k] && d_d[m] == d_s1[k]) || (d_s2v[k] && d_d[m] == d_s2[k])))
                    nrow[k][aidx[m]] = 1'b1;
        end
    end

    //-----------------------------------------------------------------------
    // next state (computed here, registered below as whole arrays)
    //-----------------------------------------------------------------------
    logic [N-1:0]    v_n, iss_n, blk_n, isld_n, dvld_n, lat1_n, wq_n, ta_n;
    logic [N-1:0]    Dm_n [N], Pm_n [N];
    logic [LATW-1:0] cnt_n [N], latr_n [N];
    logic [2:0]      age_n [N];
    logic [TAGW-1:0] dtag_n [N];
    logic [EA-1:0]   Oa_n [NQA][EA];
    logic [EM-1:0]   Om_n [EM];
    logic [NQA:0]    q_ok_n;
    logic [EM-1:0]   om_row;
    logic [EA-1:0]   oa_row;

    always_comb begin
        v_n = ((v & ~freee) & ~fl) | alloc;
        // matrices. Without this cycle's grants (beside the loop): a new row
        // (its CAM bits, less the producers already awake and not re-armed or
        // new), a new entry's column cleared in the old rows, a re-armed column
        // restored from D, else P & ~avl (a producer that woke in the cycle a
        // consumer was written is cleared here a cycle later). Then the wake:
        // P_next = early & ~(keep & wake), keep = an old row, a column neither
        // new nor re-armed.
        for (int i = 0; i < N; i++) begin
            logic [N-1:0] ns;
            logic         na;
            ns = '0; na = 1'b0;
            for (int k = 0; k < W; k++)
                if (a_v[k] && aidx[k] == IDXW'(i)) begin ns = nrow[k]; na = 1'b1; end
            for (int j = 0; j < N; j++) begin
                logic early, keep;
                if (na) begin
                    Dm_n[i][j] = ns[j];
                    early      = ns[j] & ~(avl[j] & ~rearm[j] & ~alloc[j]);
                    keep       = 1'b0;
                end else if (alloc[j]) begin
                    Dm_n[i][j] = 1'b0;
                    early      = 1'b0;
                    keep       = 1'b0;
                end else if (rearm[j]) begin
                    Dm_n[i][j] = Dm[i][j];
                    early      = Dm[i][j];
                    keep       = 1'b0;
                end else begin
                    Dm_n[i][j] = Dm[i][j];
                    early      = Pm[i][j] & ~avl[j];
                    keep       = 1'b1;
                end
                Pm_n[i][j] = early & ~(keep & wake[j]);
            end
        end
        // per entry
        for (int j = 0; j < N; j++) begin
            cnt_n[j] = cnt[j];
            if (rearm[j]) begin
                wq_n[j] = 1'b0; ta_n[j] = 1'b0;
            end else if (gnt[j]) begin
                wq_n[j]  = (latr[j] == LATW'(2));
                ta_n[j]  = (latr[j] >  LATW'(2));
                cnt_n[j] = latr[j] - LATW'(3);
            end else if (ta[j]) begin
                wq_n[j]  = (cnt[j] == '0);
                ta_n[j]  = (cnt[j] != '0);
                cnt_n[j] = cnt[j] - LATW'(1);
            end else begin
                wq_n[j] = 1'b0; ta_n[j] = 1'b0;
            end
            iss_n[j] = unis[j] ? 1'b0 : (iss[j] | gnt[j]);
            if (gnt[j])                         age_n[j] = 3'd1;
            else if (iss[j] && age[j] != 3'd7)  age_n[j] = age[j] + 3'd1;
            else                                age_n[j] = age[j];
            blk_n[j]  = kmask[j] ? 1'b1 : (refill ? 1'b0 : blk[j]);
            isld_n[j] = isld[j]; dvld_n[j] = dvld[j]; dtag_n[j] = dtag[j];
            latr_n[j] = latr[j]; lat1_n[j] = lat1[j];
        end
        // new entries
        for (int k = 0; k < W; k++) begin
            if (a_v[k]) begin
                iss_n[aidx[k]]  = 1'b0;
                blk_n[aidx[k]]  = 1'b0;
                wq_n[aidx[k]]   = 1'b0;
                ta_n[aidx[k]]   = 1'b0;
                age_n[aidx[k]]  = 3'd0;
                isld_n[aidx[k]] = (d_q[k] == QW'(NQA)) & d_ld[k];
                dvld_n[aidx[k]] = d_dv[k];
                dtag_n[aidx[k]] = d_d[k];
                latr_n[aidx[k]] = d_lat[k];
                lat1_n[aidx[k]] = (d_lat[k] == LATW'(1));
            end
        end
        // age matrices: a new entry is younger than every valid one and the
        // older µops of its group; it leaves the old rows
        for (int q = 0; q < NQA; q++)
            for (int i = 0; i < EA; i++)
                for (int jj = 0; jj < EA; jj++)
                    Oa_n[q][i][jj] = alloc[q*EA + jj] ? 1'b0 : Oa[q][i][jj];
        for (int i = 0; i < EM; i++)
            for (int jj = 0; jj < EM; jj++)
                Om_n[i][jj] = alloc[MB + jj] ? 1'b0 : Om[i][jj];
        for (int k = 0; k < W; k++) begin
            // the new row of the age matrix (computed for every slot, written if it allocates)
            for (int jj = 0; jj < EM; jj++) om_row[jj] = v[MB + jj] & (isld[MB + jj] == d_ld[k]);
            for (int m = 0; m < k; m++)
                if (d_v[m] && d_q[m] == d_q[k] && d_ld[m] == d_ld[k]) om_row[aidx[m] - IDXW'(MB)] = 1'b1;
            oa_row = '0;
            for (int q = 0; q < NQA; q++)
                if (d_q[k] == QW'(q)) oa_row = v[q*EA +: EA];
            for (int m = 0; m < k; m++)
                if (d_v[m] && d_q[m] == d_q[k] && d_q[k] != QW'(NQA))
                    for (int q = 0; q < NQA; q++)
                        if (d_q[k] == QW'(q)) oa_row[aidx[m] - IDXW'(q*EA)] = 1'b1;
            if (a_v[k]) begin
                if (d_q[k] == QW'(NQA)) Om_n[aidx[k] - IDXW'(MB)] = om_row;
                else
                    for (int q = 0; q < NQA; q++)
                        if (d_q[k] == QW'(q)) Oa_n[q][aidx[k] - IDXW'(q*EA)] = oa_row;
            end
        end
        // at least 2 free entries next cycle
        q_ok_n = '0;
        for (int q = 0; q <= NQA; q++) begin
            int c; c = 0;
            if (q < NQA) begin
                for (int e = 0; e < EA; e++) c += v_n[q*EA + e] ? 0 : 1;
            end else begin
                for (int e = 0; e < EM; e++) c += v_n[MB + e] ? 0 : 1;
            end
            q_ok_n[q] = (c >= 2);
        end
    end

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            v <= '0; iss <= '0; avl <= '0; blk <= '0; isld <= '0; dvld <= '0;
            lat1 <= '0; wq <= '0; ta <= '0;
            Dm <= '{default: '0}; Pm <= '{default: '0};
            cnt <= '{default: '0}; latr <= '{default: '0}; age <= '{default: '0}; dtag <= '{default: '0};
            Oa <= '{default: '{default: '0}}; Om <= '{default: '0};
            q_ok <= '1;
            kr <= 1'b0; kr_idx <= '0;
        end else begin
            kr <= k_v; kr_idx <= k_idx;
            v <= v_n; iss <= iss_n; avl <= avl_n; blk <= blk_n; isld <= isld_n; dvld <= dvld_n;
            lat1 <= lat1_n; wq <= wq_n; ta <= ta_n;
            Dm <= Dm_n; Pm <= Pm_n;
            cnt <= cnt_n; latr <= latr_n; age <= age_n; dtag <= dtag_n;
            Oa <= Oa_n; Om <= Om_n;
            q_ok <= q_ok_n;
        end
    end

endmodule
