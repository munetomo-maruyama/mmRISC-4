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
// D[i][j] = 1: entry i reads the result of entry j (set at dispatch by
// comparing the sources with the destinations of the valid entries, a CAM
// outside the loop, and with those of the older µops of the same group).
// avl[j]: j's result can be used by a µop selected in this cycle. A µop of
// latency L granted in cycle t wakes its column so that a dependent can be
// granted in cycle t + L (L = 1: back to back, from the grant itself;
// L >= 2: from a registered count, a short path).
//
// Readiness is registered: nr[i] = 1 when entry i cannot be selected in this
// cycle (~v | iss | blk | some D[i][j] with j not available), computed from
// the next state. The loop that must close in one cycle
// (Doc/TARGET_SPEC_J.md 4.2) is then
//
//   nr (flop) = not ready (a miss of the last cycle folded in)
//             -> oldest ready of the queue (age matrix)     2 LUT levels
//             -> grant -> nr_next[i] = ... | |(D[i] & nlg & ~gnt)   3 (AND-OR)
//   (nlg[j]: a latency-1 producer not yet available, from the state only)
//
// History (all on 2026-12-07; the cycle counts of the test are unchanged):
//   v2  after Vivado v1 (81 MHz, 11 to 14 levels): a miss is registered and
//       acted on a cycle later (kr), with no grant in that cycle, so the
//       grant never feeds the take-back; the memory queue's age matrix holds
//       only older entries of the same kind, so its select is an ALU
//       queue's; a pending matrix P with P_next = early & ~(keep & wake).
//   v3  one-hot allocation: no encoder / decoder between the free-entry
//       search and the new rows.
//   v4  after Vivado v2 (95 to 98 MHz, P -> |P -> grant -> wake -> P):
//       readiness registered as nr; P removed (P & ~avl was always D & ~avl,
//       since avl falls only on a re-arm or a new allocation, which restore
//       or clear the column); a new entry takes nr from its slot (snr: the
//       CAM and the older µops of its group), and the old entries' nr is
//       written from the registered state only, so that no dispatch path
//       runs through it.
//   v5  after Vivado v3 (116 to 120 MHz, 7 levels: nr -> grant -> nav ->
//       AND-OR -> nr, and kr with a fanout of 227 at the start): the
//       availability split into a state-only part and the latency-1 part, so
//       that the grant enters the AND-OR tree directly; k_v folded into nr.
//   v6  after Vivado v4 (115 to 117 MHz; the worst paths spread over the
//       dispatch, CAM -> snr -> nr, and the loop): a new entry is not
//       selected in the cycle after dispatch (DRDY = 0; the model: -0.4 %),
//       and queues of 8 (ALU 3 x 8, memory 8; the model: -0.1 %).
//
// Loads wake speculatively (assuming a hit). The hit / miss is known KD
// cycles after the load's grant: on a miss (k_v, k_idx in cycle T) every
// entry granted in cycles T-SHADOW+1 .. T is taken back in cycle T+1 (the
// datapath squashes the same µops), no grant is made in T+1, their columns
// and the load's are armed again from D, and the load waits for a refill
// (blk, any refill releases all). An entry leaves when it is granted, awake and old
// enough not to be taken back: SHADOW cycles, a load KD + 1. Only a grant that
// follows a load's by KD - SHADOW + 1 .. KD cycles can be taken back (rk, set at
// the grant): the others leave at 2 (P1 S2.1: with SHADOW 3, every entry a cycle
// longer cost the core 9 % of its IPC on independent ALU µops).
//
// Dispatch: up to W µops a cycle, at most 2 into one queue (the steering's
// contract with q_ok: a queue with q_ok has at least 2 free entries). ALU
// queue: a µop takes the lowest free entry, or with d_hi the highest (at most one
// of each a queue: the core's steering, P1 S2.4; the second is the x0 port's);
// so an entry is a 2:1 choice from the state, not on the other slots' queues. The memory queue: the first µop the lowest, the
// second the highest.
//
// fl: entries flushed (a mispredicted branch's younger µops, from outside).
//
// k_f (P1 S2.4, a forwarded load: its result is late, not missing): in the cycle after
// k_v the load itself is left alone, only the grants of the shadow are taken back; they
// can go again in the cycle after that, and the core has the result by then.
//
// k_ln (P1 S2.4): in the cycle after k_v, the load missed and waits for line k_id: only
// that line's release (rf_v / rf_id, two ports) lets it go; refill releases the others.
//
// MCONS (P1 S2.1, the core's conservative memory order): a load waits for
// every store in the memory queue (all older: an entry is younger than the
// valid ones) and the older stores of its group, as for producers: a store's
// column wakes at its latency (d_lat 1: the load's grant a cycle after the
// store's at the earliest), and is armed again when the store is taken back.
//
// SPLIT (P1 S2.4): a store's address does not wait for its data (d_s2). With d_sp, s2's
// producers go into a row of their own (Dd), and the store is granted on its address; the
// loads that wait for it go on. dok: its data is there as well (s2's producers available):
// then that one grant is all (g_sd). Else the entry stays once the grant is final (conv):
// Dd becomes its row, and it is granted again, address and data both (g_sd, g_s2); its
// column stays awake, also when that grant is taken back.
//
// The x0 port (P1 S1.3), queue 0:
//   - d_lat = 0: a µop woken from outside (M4_MDU's, of no fixed latency):
//     xw_v / xw_idx in cycle C - 1 make its dependents selectable in C + 1,
//     as a latency-2 grant in C - 1 does (its wq set). Its entry stays until
//     then (it leaves when awake)
//   - d_ser: the µop waits for every valid entry with ser, as for a producer
//     (M4_MDU does one at a time: the next starts after the last's wake)
//   - d_fw (P1 S4.2): a µop whose value comes from the FP side (an FP to integer µop in
//     queue 0, an FP store's data): not selected, for a store not a second time and not as
//     if its data were there, until fx_v / fx_idx names its entry (selected 2 cycles later at
//     the earliest)
//   - b0 (from registers): no entry of queue 0 with ew (it writes in EX: the
//     ALU's own result) is selected in the next cycle: ALU 0's write port is
//     an x0 result's then
//---------------------------------------------------------------------------
module M4_SCHED #(
    parameter int NQA    = 3,      // ALU queues
    parameter int EA     = 8,      // entries per ALU queue
    parameter int EM     = 8,      // entries of the memory queue
    parameter int W      = 3,      // dispatch width
    parameter int TAGW   = 7,      // physical register tag bits
    parameter int LATW   = 3,      // latency field (1 .. 2**LATW-1)
    parameter int KD     = 4,      // load grant -> hit / miss known (cycles)
    parameter int LLAT   = 4,      // load-use latency (a load's wake latency)
    parameter int SHADOW = 2,      // grants taken back on a miss: those of fewer cycles before
    parameter bit DRDY   = 1'b0,   // 1: a new entry may be selected in the cycle after dispatch (snr)
    parameter bit MCONS  = 1'b0,   // 1: a load waits for the older stores' grants
    parameter bit SPLIT  = 1'b0,   // 1: stores with d_sp are granted on the address alone
    // derived
    parameter int N      = NQA*EA + EM,
    parameter int IDXW   = $clog2(N),
    parameter int NP     = NQA + 2,
    parameter int QW     = $clog2(NQA + 1)
)(
    input  logic                 clk,
    input  logic                 rst_n,
    // dispatch
    input  logic [W-1:0]         d_vd,        // the slots with a µop for a queue: the enables of all an entry holds
                                              // but its valid bit (a free entry may be written: Vivado run 19, ASAP7)
    input  logic                 d_tk,        // the dispatch decision (late): the group is taken
    input  logic [QW-1:0]        d_q   [W],
    input  logic [W-1:0]         d_hi,        // an ALU queue: takes its highest free entry, not its lowest
    input  logic [W-1:0]         d_ld,        // memory queue: 1 load port, 0 store port
    input  logic [LATW-1:0]      d_lat [W],   // wake latency (loads: LLAT)
    input  logic [W-1:0]         d_s1v,
    input  logic [TAGW-1:0]      d_s1  [W],
    input  logic [W-1:0]         d_s2v,
    input  logic [TAGW-1:0]      d_s2  [W],
    input  logic [W-1:0]         d_dv,
    input  logic [TAGW-1:0]      d_d   [W],
    input  logic [W-1:0]         d_ser,       // waits for every valid entry with ser (x0: M4_MDU's)
    input  logic [W-1:0]         d_ew,        // writes its own result in EX (b0 holds it back)
    input  logic [W-1:0]         d_sp,        // a store whose data may come later (SPLIT)
    input  logic [W-1:0]         d_fw,        // waits for the FP side (queue 0; the memory queue's stores)
    output logic [IDXW-1:0]      d_idx [W],   // the entry each µop takes (if dispatched: not gated by d_tk)
    output logic [N-1:0]         d_lo,        // each queue's lowest and highest free entry, one-hot, from the
    output logic [N-1:0]         d_hi_,       // state alone (the enables of the core's payload write)
    output logic [NQA:0]         q_ok,        // registered: at least 2 free entries
    output logic [NQA:0]         q_f1,        // registered: at least 1
    input  logic [NQA-1:0][2:0]  q_add,       // uops on their way to each ALU queue (for q_lt: registers)
    output logic [2:0]           q_lt,        // registered: queue 1 has more room than 0, 2 than 0, 2 than 1
    // grants
    output logic [NP-1:0]        g_v,
    output logic [IDXW-1:0]      g_idx [NP],
    output logic [N-1:0]         g_oh,        // all grants, one-hot over the entries
    output logic                 g_sd,        // the store granted has its data
    output logic                 g_s2,        // ... and it is its second grant
    // load miss and refill
    input  logic                 k_v,
    input  logic [IDXW-1:0]      k_idx,
    input  logic                 k_f,         // a cycle after k_v: the load has its result all the same
    input  logic                 k_ln,        // a cycle after k_v: it waits for line k_id
    input  logic [2:0]           k_id,
    input  logic                 refill,      // releases the loads that wait for no line
    input  logic [1:0]           rf_v,        // ... for line rf_id
    input  logic [1:0][2:0]      rf_id,
    // flush: some entries (a restore), all of them (a trap)
    input  logic [N-1:0]         fl,
    input  logic                 fa,
    // the x0 port (queue 0)
    input  logic                 b0,          // no ew entry of queue 0 selected next cycle
    input  logic                 xw_v,        // an entry of d_lat 0 woken: its dependents in 2 cycles
    input  logic [IDXW-1:0]      xw_idx,
    // the FP side (P2 V1.3: [2]: the vector unit) has a value for an entry with d_fw
    input  logic [2:0]           fx_v,
    input  logic [2:0][IDXW-1:0] fx_idx
);

    localparam int MB = NQA*EA;    // first entry of the memory queue

    initial begin
        assert (SHADOW >= KD - LLAT + 1) else $error("M4_SCHED: SHADOW too small");
        assert (LLAT >= 2) else $error("M4_SCHED: loads wake from the counter");
        assert (EM >= EA) else $error("M4_SCHED: the free-entry loops run to EM");
    end

    //-----------------------------------------------------------------------
    // state
    //-----------------------------------------------------------------------
    logic [N-1:0]      v, iss, avl, blk, isld, dvld, lat1, wq, ta, ser, ew, fw;
    logic [N-1:0]      Dm [N];          // dependency matrix, row = consumer
    logic [LATW-1:0]   cnt [N];         // wake count for latency >= 3
    logic [LATW-1:0]   latr [N];
    logic [2:0]        age [N];         // cycles since the grant (saturating)
    logic [N-1:0]      Dd [EM];         // SPLIT: the rows of the stores' data
    logic [EM-1:0]     sd, dok, gd;     // waits for (or was granted with) its data alone; the data is there; the last grant had it
    logic [EM-1:0]     sd_n, dok_n, gd_n, conv;
    logic [N-1:0]      Dd_n [EM];
    logic [N-1:0]      rk;              // granted where a load's miss can take it back
    logic [KD:1]       lgq;             // lgq[d]: a load granted d cycles ago
    logic              lrisk;
    localparam int     SAFE = (SHADOW < 2) ? SHADOW : 2;
    assign lrisk = |lgq[KD:KD-SHADOW+1];
    logic [TAGW-1:0]   dtag [N];
    logic [EA-1:0]     Oa [NQA][EA];    // Oa[q][i][j]: j older than i
    logic [EM-1:0]     Om [EM];         // Om[i][j]: j older than i and of the same kind
    logic              kr;              // a miss of the last cycle
    logic [IDXW-1:0]   kr_idx;
    logic [IDXW-1:0]   aidx [W];        // only for d_idx: inside, the one-hot seld
    logic [N-1:0]      seld [W];        // seld[k][i]: slot k takes entry i, if the group is dispatched
    logic [N-1:0]      allocd;          // entries allocated if the group is dispatched
    logic [N-1:0]      nr;              // not ready: ~v | iss | blk | (|P[i]), registered

    //-----------------------------------------------------------------------
    // ready and select
    //-----------------------------------------------------------------------
    logic [N-1:0] rdy, gnt;
    always_comb begin
        for (int i = 0; i < N; i++)
            rdy[i] = ~nr[i];             // (kr is folded into nr)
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
        g_sd = |(gnt[MB +: EM] & ~isld[MB +: EM] & (dok | sd)) | ~SPLIT;
        g_s2 = |(gnt[MB +: EM] & ~isld[MB +: EM] & sd) & SPLIT;
    end

    //-----------------------------------------------------------------------
    // wake, take back, leave
    //-----------------------------------------------------------------------
    logic [N-1:0] bln, rls;             // waits for a line; released now
    logic [2:0]   bid [N];
    logic [N-1:0] wake, unis, rearm, freee, kmask;
    always_comb begin
        kmask = '0;
        // (a load is in the memory queue: the ALU queues' entries do not see k_f. Vivado run 17:
        // o2_ok -> kmask -> freee -> an ALU queue's q_f1)
        for (int j = MB; j < N; j++) kmask[j] = kr && !k_f && kr_idx == IDXW'(j);
        for (int j = 0; j < N; j++) begin
            wake[j]  = (gnt[j] & lat1[j]) | wq[j];
            unis[j]  = kr & ((iss[j] & (age[j] <= 3'(SHADOW))) | kmask[j]);
            rls[j]   = bln[j] ? (rf_v[0] && rf_id[0] == bid[j]) || (rf_v[1] && rf_id[1] == bid[j]) : refill;
            rearm[j] = unis[j] & ~(j >= MB && SPLIT && sd[(j - MB) & (2**$clog2(EM) - 1)]);
            freee[j] = v[j] & iss[j] & avl[j] & ~unis[j]
                     & (age[j] >= (isld[j] ? 3'(KD + 1) : rk[j] ? 3'(SHADOW) : 3'(SAFE)));
        end
        // (a store granted on its address alone stays, for its data)
        for (int e = 0; e < EM; e++) begin
            conv[e] = SPLIT & freee[MB + e] & ~isld[MB + e] & ~gd[e];
            if (conv[e]) freee[MB + e] = 1'b0;
        end
    end

    logic [N-1:0] avl_n;
    always_comb begin
        for (int j = 0; j < N; j++)
            avl_n[j] = (rearm[j] | allocd[j]) ? 1'b0 : (avl[j] | wake[j]);
    end

    //-----------------------------------------------------------------------
    // allocation
    //-----------------------------------------------------------------------
    // one-hot allocation (third version, 2026-12-07): the lowest and the
    // highest free entry of each queue as one-hot vectors, no encoder and
    // decoder on the way to the new rows
    logic [N-1:0] lo_oh, hi_oh;
    logic [IDXW-1:0] lo_i [NQA+1], hi_i [NQA+1];
    always_comb begin
        for (int q = 0; q <= NQA; q++) begin
            int b, n;
            logic seen;
            b = (q < NQA) ? q*EA : MB;
            n = (q < NQA) ? EA : EM;
            seen = 1'b0;
            for (int e = 0; e < EM; e++)
                if (e < n) begin lo_oh[b + e] = ~v[b + e] & ~seen; seen = seen | ~v[b + e]; end
            seen = 1'b0;
            for (int e = EM - 1; e >= 0; e--)
                if (e < n) begin hi_oh[b + e] = ~v[b + e] & ~seen; seen = seen | ~v[b + e]; end
        end
        allocd = '0;
        for (int k = 0; k < W; k++) begin
            logic first;
            if (d_q[k] == QW'(NQA)) begin              // the memory queue: in slot order
                // (a slot not dispatched
                // must not name the memory queue: the core's d_q is NQA only for a load
                // or a store in DS)
                first = 1'b1;
                for (int m = 0; m < k; m++)
                    if (d_q[m] == d_q[k]) first = 1'b0;
            end else
                first = ~d_hi[k];                       // ALU queues: one low, one high
            for (int i = 0; i < N; i++) begin
                logic inq;
                inq = (i >= MB) ? (d_q[k] == QW'(NQA)) : (d_q[k] == QW'(i / EA));
                seld[k][i] = d_vd[k] & inq & (first ? lo_oh[i] : hi_oh[i]);
            end
            allocd = allocd | seld[k];
            // d_idx: the entry slot k takes if it is dispatched, without d_tk (each queue's
            // lowest / highest free index from the state, then the slot's mux). The core writes its
            // payload by d_lo / d_hi_ (S2.4); d_idx is for the traces and the bench
            aidx[k] = '0;
            for (int q = 0; q <= NQA; q++)
                if (d_q[k] == QW'(q)) aidx[k] = first ? lo_i[q] : hi_i[q];
        end
    end
    // each queue's lowest / highest free entry as an index
    always_comb
        for (int q = 0; q <= NQA; q++) begin
            int b, n;
            b = (q < NQA) ? q*EA : MB;
            n = (q < NQA) ? EA : EM;
            lo_i[q] = '0; hi_i[q] = '0;
            for (int e = 0; e < EM; e++)
                if (e < n) begin
                    if (lo_oh[b + e]) lo_i[q] = lo_i[q] | IDXW'(b + e);
                    if (hi_oh[b + e]) hi_i[q] = hi_i[q] | IDXW'(b + e);
                end
        end
    always_comb for (int k = 0; k < W; k++) d_idx[k] = aidx[k];
    assign d_lo  = lo_oh;
    assign d_hi_ = hi_oh;

    // the new rows: CAM against the valid entries, then the older µops of the group
    // snr[k]: slot k's µop is not ready in the next cycle (a producer not yet
    // awake, or an older µop of the group), computed per slot from the CAM so
    // that the dispatch path to nr is CAM -> OR tree -> slot select
    logic [N-1:0] nrow [W];
    logic [N-1:0] cam  [W];
    logic [N-1:0] crow [W];             // SPLIT: the data's row
    logic [W-1:0] intra, snr;
    always_comb begin
        for (int k = 0; k < W; k++) begin
            for (int j = 0; j < N; j++)
                cam[k][j] = v[j] & dvld[j] &
                            ((d_s1v[k] && dtag[j] == d_s1[k]) || (d_s2v[k] && !(SPLIT && d_sp[k]) && dtag[j] == d_s2[k]));
            for (int j = 0; j < N; j++)
                crow[k][j] = SPLIT & d_sp[k] & d_s2v[k] & v[j] & dvld[j] & (dtag[j] == d_s2[k]);
            for (int m = 0; m < k; m++)
                if (SPLIT && d_vd[m] && d_dv[m] && d_sp[k] && d_s2v[k] && d_d[m] == d_s2[k]) crow[k] = crow[k] | seld[m];
            if (d_ser[k]) cam[k] = cam[k] | (v & ser);
            if (MCONS && d_q[k] == QW'(NQA) && d_ld[k])
                for (int j = MB; j < N; j++) cam[k][j] = cam[k][j] | (v[j] & ~isld[j]);
            nrow[k]  = cam[k];
            intra[k] = 1'b0;
            for (int m = 0; m < k; m++)
                if ((d_vd[m] && d_dv[m] &&
                     ((d_s1v[k] && d_d[m] == d_s1[k]) || (d_s2v[k] && !(SPLIT && d_sp[k]) && d_d[m] == d_s2[k]))) ||
                    (d_vd[m] && d_ser[m] && d_ser[k]) ||
                    (MCONS && d_vd[m] && d_q[m] == QW'(NQA) && !d_ld[m] && d_q[k] == QW'(NQA) && d_ld[k])) begin
                    nrow[k]  = nrow[k] | seld[m];
                    intra[k] = 1'b1;
                end
            snr[k] = intra[k] | (|(cam[k] & ~(avl & ~rearm)));
        end
    end

    //-----------------------------------------------------------------------
    // next state (computed here, registered below as whole arrays)
    //-----------------------------------------------------------------------
    logic [N-1:0]    v_n, iss_n, blk_n, isld_n, dvld_n, lat1_n, wq_n, ta_n, ser_n, ew_n, fw_n;
    logic [N-1:0]    Dm_n [N];
    logic [N-1:0]    nr_n, nst, nlg;    // j not available next cycle: nst | (nlg & ~gnt)
    logic [LATW-1:0] cnt_n [N], latr_n [N];
    logic [2:0]      age_n [N];
    logic [N-1:0]    rk_n;
    logic [TAGW-1:0] dtag_n [N];
    logic [EA-1:0]   Oa_n [NQA][EA];
    logic [EM-1:0]   Om_n [EM];
    logic [NQA:0]    q_ok_n, q_f1_n;
    logic [N-1:0]    vq_n [2];          // v_n without the restore's flush (q_ok, q_f1): nothing dispatched, the group
    logic [EM-1:0]   om_row;
    logic [EA-1:0]   oa_row;

    always_comb begin
        v_n  = ((v & ~freee) & ~fl) | (allocd & {N{d_tk}});
        vq_n[0] = v & ~freee;
        vq_n[1] = (v & ~freee) | allocd;
        // dependency matrix: a new row from the CAM and the group, a new
        // entry's column cleared in the old rows. Both by seld / allocd, without
        // the dispatch decision: a free entry's row is read by nothing (its nr is
        // 1, and the real allocation writes the row again), and a free entry's
        // column holds nothing a valid row waits for (an entry leaves after its
        // wake; a restore takes its consumers too), so the column may be cleared
        // early (Vivado run 19: q_f1 -> ds_take -> d_v -> sel -> Dm, Dd, Oa)
        for (int i = 0; i < N; i++) begin
            logic [N-1:0] ns;
            ns = '0;
            for (int k = 0; k < W; k++)
                if (seld[k][i]) ns = ns | nrow[k];
            for (int j = 0; j < N; j++)
                Dm_n[i][j] = allocd[i] ? ns[j] : (allocd[j] ? 1'b0 :
                             (i >= MB && conv[(i - MB) & (2**$clog2(EM) - 1)]) ? Dd[(i - MB) & (2**$clog2(EM) - 1)][j] : Dm[i][j]);
        end
        for (int e = 0; e < EM; e++) begin
            logic [N-1:0] ns;
            ns = '0;
            for (int k = 0; k < W; k++)
                if (seld[k][MB + e]) ns = ns | crow[k];
            for (int j = 0; j < N; j++)
                Dd_n[e][j] = SPLIT & (allocd[MB + e] ? ns[j] : (allocd[j] ? 1'b0 : Dd[e][j]));
            sd_n[e] = ~allocd[MB + e] & (sd[e] | conv[e]);
            gd_n[e] = gnt[MB + e] ? (dok[e] | sd[e]) : gd[e];
        end
        // per entry
        for (int j = 0; j < N; j++) begin
            cnt_n[j] = cnt[j];
            if (rearm[j]) begin
                wq_n[j] = 1'b0; ta_n[j] = 1'b0;
            end else if (xw_v && xw_idx == IDXW'(j)) begin
                wq_n[j] = 1'b1; ta_n[j] = 1'b0;     // (d_lat 0: woken from outside, after its grant)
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
            iss_n[j] = (unis[j] | (j >= MB && conv[(j - MB) & (2**$clog2(EM) - 1)])) ? 1'b0 : (iss[j] | gnt[j]);
            rk_n[j] = gnt[j] ? lrisk : rk[j];
            if (gnt[j])                         age_n[j] = 3'd1;
            else if (iss[j] && age[j] != 3'd7)  age_n[j] = age[j] + 3'd1;
            else                                age_n[j] = age[j];
            blk_n[j]  = kmask[j] ? 1'b1 : (rls[j] ? 1'b0 : blk[j]);
            isld_n[j] = isld[j]; dvld_n[j] = dvld[j]; dtag_n[j] = dtag[j]; ser_n[j] = ser[j]; ew_n[j] = ew[j];
            fw_n[j]   = fw[j] & ~(fx_v[0] && fx_idx[0] == IDXW'(j)) & ~(fx_v[1] && fx_idx[1] == IDXW'(j)) & ~(fx_v[2] && fx_idx[2] == IDXW'(j));
            latr_n[j] = latr[j]; lat1_n[j] = lat1[j];
        end
        // new entries (by seld: before the decision, as Dm above. What a free entry holds is masked
        // by v, by nr or by the grant)
        for (int i = 0; i < N; i++) begin
            for (int k = 0; k < W; k++) begin
                if (seld[k][i]) begin
                    iss_n[i]  = 1'b0;
                    blk_n[i]  = 1'b0;
                    wq_n[i]   = 1'b0;
                    ta_n[i]   = 1'b0;
                    age_n[i]  = 3'd0;
                    isld_n[i] = (d_q[k] == QW'(NQA)) & d_ld[k];
                    dvld_n[i] = d_dv[k];
                    dtag_n[i] = d_d[k];
                    ser_n[i]  = d_ser[k];
                    ew_n[i]   = d_ew[k];
                    fw_n[i]   = d_fw[k];
                    latr_n[i] = d_lat[k];
                    lat1_n[i] = (d_lat[k] == LATW'(1));
                end
            end
        end
        // age matrices: a new entry is younger than every valid one and the
        // older µops of its group; it leaves the old rows (seld / allocd, as Dm:
        // a free entry's row is not read, its column is masked by rdy)
        for (int q = 0; q < NQA; q++)
            for (int i = 0; i < EA; i++)
                for (int jj = 0; jj < EA; jj++)
                    Oa_n[q][i][jj] = allocd[q*EA + jj] ? 1'b0 : Oa[q][i][jj];
        for (int i = 0; i < EM; i++)
            for (int jj = 0; jj < EM; jj++)
                Om_n[i][jj] = allocd[MB + jj] ? 1'b0 : Om[i][jj];
        for (int k = 0; k < W; k++) begin
            // the new row of the age matrix (computed for every slot, written if it allocates)
            for (int jj = 0; jj < EM; jj++) om_row[jj] = v[MB + jj] & (isld[MB + jj] == d_ld[k]);
            for (int m = 0; m < k; m++)
                if (d_vd[m] && d_q[m] == d_q[k] && d_ld[m] == d_ld[k]) om_row = om_row | seld[m][MB +: EM];
            oa_row = '0;
            for (int q = 0; q < NQA; q++)
                if (d_q[k] == QW'(q)) oa_row = v[q*EA +: EA];
            for (int m = 0; m < k; m++)
                if (d_vd[m] && d_q[m] == d_q[k] && d_q[k] != QW'(NQA))
                    for (int q = 0; q < NQA; q++)
                        if (d_q[k] == QW'(q)) oa_row = oa_row | seld[m][q*EA +: EA];
            for (int i = 0; i < EM; i++)
                if (seld[k][MB + i]) Om_n[i] = om_row;
            for (int q = 0; q < NQA; q++)
                for (int i = 0; i < EA; i++)
                    if (seld[k][q*EA + i]) Oa_n[q][i] = oa_row;
        end
        // not ready next cycle. An old entry: written from the registered state
        // only (not from the next-state muxes above, which also carry the new
        // rows), so that no dispatch path runs through it; the wake enters
        // through the grant alone. A new entry: from its slot's snr.
        // j not available next cycle = rearm | ~(avl | wake), wake = gnt & lat1 | wq,
        // split into nst (whatever the grant: state only, beside the loop) and
        // nlg & gnt-not (a latency-1 producer not yet granted), so that the
        // grant goes straight into the AND-OR tree. A miss arriving now (k_v)
        // makes every entry not ready next cycle (no kr in the select).
        for (int j = 0; j < N; j++) begin
            nst[j] = rearm[j] | (~avl[j] & ~wq[j] & ~lat1[j]);
            nlg[j] = ~rearm[j] & ~avl[j] & ~wq[j] & lat1[j];
        end
        for (int i = 0; i < N; i++) begin
            nr_n[i] = ~v[i] | freee[i]
                    | (~unis[i] & (iss[i] | gnt[i]))
                    | kmask[i] | (~rls[i] & blk[i])
                    | (|(Dm[i] & nst))
                    | (|(Dm[i] & nlg & ~gnt))
                    | (fw[i] & (i < EA || (i >= MB && SPLIT && sd[(i - MB) & (2**$clog2(EM) - 1)])))
                    | (b0 & ew[i] & (i < EA));          // (queue 0: an x0 result on ALU 0's write)
            if (allocd[i]) begin                       // (free: not ready anyway if the group is not taken)
                // DRDY = 0 (v6): a new entry waits one cycle, its D row
                // registered, so that no dispatch path (CAM) reaches nr
                nr_n[i] = ~DRDY;
                if (DRDY)
                    for (int k = 0; k < W; k++)
                        if (seld[k][i]) nr_n[i] = nr_n[i] | snr[k];
            end
            // (a restore's flush last: no allocation in a restore's cycle. Vivado run 20:
            // restore_rob -> knb -> fl -> the OR tree -> nr)
            nr_n[i] = nr_n[i] | k_v | fl[i];
        end
        // the stores' data there next cycle, as nr's (a store not selected for other reasons: no matter)
        for (int e = 0; e < EM; e++)
            dok_n[e] = ~(|(Dd[e] & nst)) & ~(|(Dd[e] & nlg & ~gnt)) & ~allocd[MB + e] & ~fw[MB + e];
        // at least 2 free entries next cycle (a pair of free bits: no adder). Without the
        // restore's flush (vq_n): its entries count as free a cycle later. Nothing is
        // dispatched in the cycle after a restore, so no decision sees the difference
        // (Vivado run 20: restore_rob -> knb -> fl -> v_n -> q_ok, q_f1)
        q_ok_n = '0; q_f1_n = '0;
        for (int q = 0; q <= NQA; q++) begin
            logic [1:0] seen, two;                         // (both, the decision choosing last)
            seen = '0; two = '0;
            for (int t = 0; t < 2; t++)
                for (int e = 0; e < EM; e++)
                    if (e < ((q < NQA) ? EA : EM)) begin
                        two[t]  = two[t]  | (seen[t] & ~vq_n[t][((q < NQA) ? q*EA : MB) + e]);
                        seen[t] = seen[t] | ~vq_n[t][((q < NQA) ? q*EA : MB) + e];
                    end
            q_ok_n[q] = two[d_tk]; q_f1_n[q] = seen[d_tk];
        end
    end

    always_ff @(posedge clk)
        for (int j = 0; j < N; j++) if (kmask[j]) begin bln[j] <= k_ln && j >= MB; bid[j] <= k_id; end
    logic [NQA-1:0][$clog2(EA+1):0] qn;          // the ALU queues' valid entries, and what is on its way
    always_comb for (int q = 0; q < NQA; q++) qn[q] = $bits(qn[q])'($countones(v[q*EA +: EA])) + $bits(qn[q])'(q_add[q]);

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            nr <= '1;
            v <= '0; iss <= '0; avl <= '0; blk <= '0; isld <= '0; dvld <= '0; ser <= '0; ew <= '0; fw <= '0;
            lat1 <= '0; wq <= '0; ta <= '0;
            Dm <= '{default: '0}; Dd <= '{default: '0}; sd <= '0; dok <= '0; gd <= '0;
            cnt <= '{default: '0}; latr <= '{default: '0}; age <= '{default: '0}; dtag <= '{default: '0};
            Oa <= '{default: '{default: '0}}; Om <= '{default: '0};
            q_ok <= '1; q_f1 <= '1; q_lt <= '0;
            kr <= 1'b0; kr_idx <= '0;
            rk <= '0; lgq <= '0;
        end else begin
            kr <= k_v; kr_idx <= k_idx;
            rk <= rk_n; lgq <= {lgq[KD-1:1], g_v[NQA]};
            v <= v_n; iss <= iss_n; avl <= avl_n; blk <= blk_n; isld <= isld_n; dvld <= dvld_n; ser <= ser_n; ew <= ew_n; fw <= fw_n;
            lat1 <= lat1_n; wq <= wq_n; ta <= ta_n;
            Dm <= Dm_n; nr <= nr_n;
            if (SPLIT) begin Dd <= Dd_n; sd <= sd_n; dok <= dok_n; gd <= gd_n; end
            cnt <= cnt_n; latr <= latr_n; age <= age_n; dtag <= dtag_n;
            Oa <= Oa_n; Om <= Om_n;
            q_ok <= q_ok_n; q_f1 <= q_f1_n;
            // (fa: as a reset, beside the next-state logic; nothing is allocated then. Vivado run 18:
            // the queues' flush -> v_n -> q_ok)
            if (fa) begin v <= '0; nr <= '1; q_ok <= '1; q_f1 <= '1; end
            // (from the state, not from the next one: a cycle behind, for the steering's choice only)
            q_lt <= {qn[2] < qn[1], qn[2] < qn[0], qn[1] < qn[0]};
        end
    end

endmodule
