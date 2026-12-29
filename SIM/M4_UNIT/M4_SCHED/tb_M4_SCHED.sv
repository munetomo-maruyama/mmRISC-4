//---------------------------------------------------------------------------
// tb_M4_SCHED : random test of M4_SCHED (Verilator --binary)
//
// A random stream of µops (ALU latency 1, MUL latency 3 on queue 0, loads
// latency LLAT, stores) with sources taken from recent destinations. Loads
// miss at random on their first grant: the bench sends the miss KD cycles
// after the grant and a refill some cycles later. It keeps its own record
// of grants, takes back the same grants as the scheduler on a miss, and
// checks every grant once it can no longer be taken back:
//   - the port is the µop's (its queue; load / store port)
//   - each producer has a final grant at least its latency before
//   - a store (SPLIT): its first grant after s1's producer, and after s2's with
//     g_sd; without it a second one follows (g_s2), then with g_sd
//   - a missed load only after the release it waits for: its line's, or refill
//   - each µop has exactly one final grant; at the end all are granted
//     (a load whose data came late (k_f, P1 S2.4) keeps its grant)
//     and the scheduler is empty
//---------------------------------------------------------------------------
`timescale 1ns/1ps
module tb_M4_SCHED;
    localparam int NQA = 3, EA = 8, EM = 12, W = 3, TAGW = 7, LATW = 3;
    parameter int KD = 4, LLAT = 4, SHADOW = 2;     // (the core: -GKD=5 -GLLAT=3 -GSHADOW=3)
    localparam int N = NQA*EA + EM, IDXW = $clog2(N), NP = NQA + 2, QW = $clog2(NQA + 1);
    localparam int NUOP = 100000;

    logic clk = 0, rst_n = 0;
    always #5 clk = ~clk;

    logic [W-1:0]    d_hi;
    logic [W-1:0]    d_v, d_ld, d_s1v, d_s2v, d_dv;
    logic            d_tk;
    assign d_tk = |d_v;
    logic [W-1:0]    d_vd;                       // d_v, or (no group dispatched) slots that were not
    logic [QW-1:0]   d_q [W];
    logic [LATW-1:0] d_lat [W];
    logic [TAGW-1:0] d_s1 [W], d_s2 [W], d_d [W];
    logic [IDXW-1:0] d_idx [W];
    logic [N-1:0]    d_lo, d_hi_;
    logic [NQA:0]    q_ok, q_f1;
    logic [2:0][2:0] q_add = '0;                 // (what is on its way to the ALU queues: at random)
    logic [2:0]      q_lt, q_ltx;
    logic [NP-1:0]   g_v;
    logic [IDXW-1:0] g_idx [NP];
    logic [N-1:0]    g_oh, fl;
    logic            fa = 1'b0;                  // (no flush here: M4_CORE's runs)
    logic            k_v, refill, k_f = 1'b0, k_ln = 1'b0;
    logic [2:0]      k_id = '0;
    logic [1:0]      rf_v = '0;
    logic [1:0][2:0] rf_id = '0;
    logic [W-1:0]    d_sp;
    logic            g_sd, g_s2;
    logic [IDXW-1:0] k_idx;
    // the x0 port's (P1 S1.3): not used here (SIM/M4_CORE's lock-step covers them)
    logic [W-1:0]    d_ser = '0, d_ew = '0;
    logic            b0 = 1'b0, xw_v = 1'b0;
    logic [IDXW-1:0] xw_idx = '0;
    // what waits for the FP side (P1 S4.2): some of queue 0's and of the stores that may be split
    logic [W-1:0]    d_fw = '0;
    logic [1:0]      fx_v = '0;
    logic [1:0][IDXW-1:0] fx_idx = '0;
    int  u_fw [NUOP];           // -1: none; -2: waits; else the cycle of its value's announcement
    int  n_fw = 0;

    M4_SCHED #(.NQA(NQA), .EA(EA), .EM(EM), .W(W), .TAGW(TAGW), .LATW(LATW),
               .KD(KD), .LLAT(LLAT), .SHADOW(SHADOW), .SPLIT(1'b1)) dut (.*);

    // µop records
    int  u_q [NUOP], u_ld [NUOP], u_lat [NUOP], u_pr1 [NUOP], u_pr2 [NUOP];
    int  u_fin [NUOP];          // final grant cycle (-1 none)
    int  u_try [NUOP];          // grants so far (loads miss on the first)
    int  ent2u [N];             // entry -> µop
    int  u_kill [NUOP];         // 1: missed, waiting for a refill; 2: refilled
    int  u_rcyc [NUOP];         // the refill after its miss
    int  u_ln [NUOP];           // the line it waits for (-1: none)
    bit  u_adr [NUOP];          // a store granted on its address alone
    int  n_split = 0, kln = -1;
    // grant log
    typedef struct { int u; int cyc; int port; bit void_; bit sd; bit s2; } grant_t;
    grant_t glog [$];
    // pending misses: cycle, entry, µop, grant cycle
    typedef struct { int cyc; int idx; int u; int gcyc; bit f; } kill_t;
    kill_t kq [$];
    int nogrant_at = -1;        // a miss is acted on a cycle later: no grant then
    // tags
    int tag_u [1 << TAGW];      // producer µop of the tag (-1: none)
    int tag_t [1 << TAGW];      // the cycle the tag was last given
    int recent [$];             // recent destination tags
    int next_tag = 0;

    int n_late = 0, n_one = 0, kf = 0, cyc = 0, nd = 0, nfin = 0, errors = 0, nkill = 0, nvoid = 0;
    int ngrant [NP];

    function automatic int pick_src();
        if (recent.size() == 0 || $urandom_range(0, 9) == 0) return -1;
        return recent[$urandom_range(0, recent.size() - 1)];
    endfunction

    task automatic finalize(int upto);
        while (glog.size() > 0 && glog[0].cyc <= upto) begin
            grant_t g = glog.pop_front();
            if (g.void_) continue;
            if (u_fin[g.u] >= 0) begin
                $display("ERROR %0d: uop %0d granted twice (cycles %0d, %0d)", cyc, g.u, u_fin[g.u], g.cyc); errors++;
            end
            if (g.port == NQA + 1 && g.s2 != u_adr[g.u]) begin $display("ERROR %0d: store %0d: g_s2 %b", cyc, g.u, g.s2); errors++; end
            if (g.sd && u_fw[g.u] != -1 && (u_fw[g.u] < 0 || u_fw[g.u] + 2 > g.cyc)) begin
                $display("ERROR %0d: uop %0d granted at %0d, its FP value announced at %0d", cyc, g.u, g.cyc, u_fw[g.u]); errors++;
            end
            if (g.sd) begin u_fin[g.u] = g.cyc; nfin++; end
            else begin u_adr[g.u] = 1; n_split++; end
            // a missed load only after its refill
            if (u_kill[g.u] != 0 && !(u_kill[g.u] == 2 && g.cyc > u_rcyc[g.u])) begin
                $display("ERROR %0d: missed load %0d granted at %0d, refill at %0d", cyc, g.u, g.cyc, u_rcyc[g.u]); errors++;
            end
            // port
            begin
                int want = (u_q[g.u] < NQA) ? u_q[g.u] : (u_ld[g.u] ? NQA : NQA + 1);
                if (g.port != want) begin
                    $display("ERROR %0d: uop %0d on port %0d, wants %0d", cyc, g.u, g.port, want); errors++;
                end
            end
            for (int s = 0; s < 2; s++) begin
                int p = (s == 0) ? u_pr1[g.u] : u_pr2[g.u];
                if (p < 0 || (s == 1 && !g.sd)) continue;
                if (u_fin[p] < 0) begin
                    $display("ERROR %0d: uop %0d granted at %0d before its producer %0d", cyc, g.u, g.cyc, p); errors++;
                end else if (u_fin[p] + u_lat[p] > g.cyc) begin
                    $display("ERROR %0d: uop %0d granted at %0d, producer %0d at %0d latency %0d",
                             cyc, g.u, g.cyc, p, u_fin[p], u_lat[p]); errors++;
                end
            end
        end
    endtask

    initial begin
        for (int t = 0; t < (1 << TAGW); t++) begin tag_u[t] = -1; tag_t[t] = -1000; end
        for (int i = 0; i < NP; i++) ngrant[i] = 0;
        d_v = '0; d_ld = '0; d_sp = '0; d_s1v = '0; d_s2v = '0; d_dv = '0; fl = '0; k_v = 0; k_idx = '0; refill = 0;
        for (int k = 0; k < W; k++) begin d_q[k] = '0; d_lat[k] = '0; d_s1[k] = '0; d_s2[k] = '0; d_d[k] = '0; end
        repeat (3) @(posedge clk);
        rst_n = 1;
        while (nd < NUOP || nfin < NUOP) begin
            int perq [NQA+1];
            bit lo [NQA+1];                    // an ALU queue's lowest free entry is given
            int ud [W];
            @(negedge clk);
            cyc++;
            if (cyc > NUOP * 20) begin $display("ERROR: timeout (dispatched %0d, final %0d)", nd, nfin); errors++; break; end
            // miss and refill for this cycle
            k_v = 0; refill = 0; k_f = kf != 0;
            k_ln = kln >= 0; k_id = 3'(kln); kln = -1;
            kf = 0;
            if (cyc > 3 && q_lt !== q_ltx) begin $display("ERROR %0d: q_lt %b, expected %b", cyc, q_lt, q_ltx); errors++; end
            begin
                int n [3];
                logic [8:0] add9;
                add9 = 9'($urandom) & 9'o333; q_add = add9;
                for (int q = 0; q < 3; q++) n[q] = $countones(dut.v[q*EA +: EA]) + int'(3'(add9 >> (3 * q)));
                q_ltx = {n[2] < n[1], n[2] < n[0], n[1] < n[0]};
            end
            if (kq.size() > 0 && kq[0].cyc == cyc) begin
                kill_t k = kq.pop_front();
                k_v = 1; k_idx = IDXW'(k.idx); nkill++;
                nogrant_at = cyc + 1;
                if (k.f) begin kf = 1; n_late++; end
                else begin u_kill[k.u] = 1; u_ln[k.u] = $urandom_range(0, 1) ? $urandom_range(0, 7) : -1; kln = u_ln[k.u]; end
            end
            refill = $urandom_range(0, 7) == 0;
            rf_v = 2'($urandom) & 2'($urandom); rf_id = 6'($urandom);
            for (int e = NQA*EA; e < N; e++) begin
                int u; u = ent2u[e];
                if (u < nd && u_kill[u] == 1 && (u_ln[u] < 0 ? refill : (rf_v[0] && int'(rf_id[0]) == u_ln[u]) || (rf_v[1] && int'(rf_id[1]) == u_ln[u])))
                    begin u_kill[u] = 2; u_rcyc[u] = cyc; end
            end
            // the FP side: a value for an entry of queue 0, for a store
            fx_v = '0;
            for (int i = 0; i < 2; i++) begin
                int e; e = i == 0 ? $urandom_range(0, EA - 1) : NQA*EA + $urandom_range(0, EM - 1);
                fx_idx[i] = IDXW'(e);
                if (dut.v[e] && ent2u[e] < nd && u_fw[ent2u[e]] == -2) begin fx_v[i] = 1; u_fw[ent2u[e]] = cyc; n_fw++; end
            end
            // dispatch
            for (int q = 0; q <= NQA; q++) begin perq[q] = 0; lo[q] = 0; end
            d_v = '0; d_hi = '0;
            for (int k = 0; k < W; k++) begin
                int q, kind, s1, s2;
                ud[k] = -1;
                d_q[k] = '0;                          // (a slot not dispatched names no memory queue, as the core's)
                if (nd >= NUOP || $urandom_range(0, 3) == 0) continue;
                kind = $urandom_range(0, 9);          // 0-4 ALU, 5 MUL, 6-7 load, 8-9 store
                q = (kind <= 4) ? $urandom_range(0, NQA - 1) : (kind == 5) ? 0 : NQA;
                if (!q_f1[q] || (!q_ok[q] && perq[q] >= 1) || perq[q] >= 2) continue;
                if (!q_ok[q]) n_one++;
                // (an ALU queue: one takes the lowest entry, one the highest, in any order)
                if (q < NQA) begin
                    d_hi[k] = perq[q] == 0 ? $urandom_range(0, 1) : lo[q];
                    if (!d_hi[k]) lo[q] = 1;
                end
                perq[q]++;
                ud[k] = nd;
                u_q[nd] = q; u_ld[nd] = (kind == 6 || kind == 7); u_fin[nd] = -1; u_try[nd] = 0; u_kill[nd] = 0; u_ln[nd] = -1; u_adr[nd] = 0; u_rcyc[nd] = -1;
                u_lat[nd] = (kind == 5) ? 3 : (kind == 6 || kind == 7) ? LLAT : 1;
                s1 = pick_src(); s2 = (kind == 6 || kind == 7) ? -1 : pick_src();
                d_v[k] = 1; d_q[k] = QW'(q); d_ld[k] = u_ld[nd]; d_lat[k] = LATW'(u_lat[nd]);
                d_s1v[k] = (s1 >= 0); d_s1[k] = TAGW'(s1 < 0 ? 0 : s1);
                d_s2v[k] = (s2 >= 0); d_s2[k] = TAGW'(s2 < 0 ? 0 : s2);
                u_pr1[nd] = (s1 >= 0) ? tag_u[s1] : -1;
                u_pr2[nd] = (s2 >= 0) ? tag_u[s2] : -1;
                d_dv[k] = (kind <= 7);
                d_sp[k] = (kind > 7) && $urandom_range(0, 7) != 0;
                d_fw[k] = (d_sp[k] || (kind <= 4 && q == 0)) && $urandom_range(0, 3) == 0;
                u_fw[nd] = d_fw[k] ? -2 : -1;
                if (kind <= 7) begin
                    // a tag whose producer is long finished (or never given)
                    int t, tries; tries = 0;
                    do begin
                        t = next_tag; next_tag = (next_tag + 1) % (1 << TAGW); tries++;
                    end while (tries < (1 << TAGW) && tag_u[t] >= 0 &&
                               !(u_fin[tag_u[t]] >= 0 && u_fin[tag_u[t]] + 40 < cyc));
                    d_d[k] = TAGW'(t);
                    tag_u[t] = nd; tag_t[t] = cyc;
                    recent.push_back(t);
                    if (recent.size() > 12) void'(recent.pop_front());
                end else d_d[k] = '0;
                nd++;
            end
            // d_vd: as d_v if a group is dispatched; if not, the core's slots that were not
            // dispatched (their rows and columns written in free entries: Vivado run 19)
            d_vd = d_v;
            for (int k = 0; k < W; k++) if (!d_v[k]) d_fw[k] = $urandom_range(0, 1);
            if (d_v == '0 && $urandom_range(0, 1) == 0)
                for (int k = 0; k < W; k++) begin
                    d_vd[k] = $urandom_range(0, 1);
                    if (!d_vd[k]) continue;
                    d_q[k] = QW'($urandom_range(0, NQA)); d_ld[k] = $urandom_range(0, 1); d_hi[k] = $urandom_range(0, 1);
                    d_s1v[k] = $urandom_range(0, 1); d_s1[k] = TAGW'($urandom);
                    d_s2v[k] = $urandom_range(0, 1); d_s2[k] = TAGW'($urandom);
                    d_dv[k] = $urandom_range(0, 1);  d_d[k]  = TAGW'($urandom); d_sp[k] = $urandom_range(0, 1);
                end
            // a destination given in this cycle was read by a later slot of the group: fine
            #1;
            // record the allocations and the grants of this cycle (before the edge)
            for (int k = 0; k < W; k++) if (d_v[k]) ent2u[d_idx[k]] = ud[k];
            // the one-hot of the core's payload write: the entry d_idx names
            for (int k = 0; k < W; k++) if (d_v[k]) begin
                int b, e; logic hi; logic [N-1:0] oh, m;
                b  = d_q[k] == QW'(NQA) ? NQA*EA : int'(d_q[k])*EA;
                e  = d_q[k] == QW'(NQA) ? EM : EA;
                hi = d_hi[k];
                if (d_q[k] == QW'(NQA)) begin hi = 0; for (int m_ = 0; m_ < k; m_++) if (d_v[m_] && d_q[m_] == d_q[k]) hi = 1; end
                m  = ((N'(1) << e) - 1'b1) << b;
                oh = (hi ? d_hi_ : d_lo) & m;
                if (oh != (N'(1) << d_idx[k])) begin
                    $display("ERROR %0d: slot %0d: entry %0d, one-hot %b", cyc, k, d_idx[k], oh); errors++;
                end
            end
            if (cyc == nogrant_at && g_v != '0) begin
                $display("ERROR %0d: a grant in the cycle after a miss", cyc); errors++;
            end
            for (int p = 0; p < NP; p++) begin
                if (g_v[p]) begin
                    grant_t g; int u;
                    u = ent2u[g_idx[p]];
                    g.u = u; g.cyc = cyc; g.port = p; g.void_ = 0; g.sd = p != NQA + 1 || g_sd; g.s2 = g_s2;
                    glog.push_back(g);
                    ngrant[p]++;
                    u_try[u]++;
                    if (u_ld[u] && u_try[u] == 1 && $urandom_range(0, 3) == 0) begin
                        kill_t kk; kk.cyc = cyc + KD; kk.idx = g_idx[p]; kk.u = u; kk.gcyc = cyc; kk.f = $urandom_range(0, 2) == 0;
                        kq.push_back(kk);
                    end
                end
            end
            // a miss takes back: this cycle's grants, those of fewer than SHADOW cycles, the load's
            if (k_v) begin
                foreach (glog[i]) begin
                    if (!glog[i].void_ && (glog[i].cyc > cyc - SHADOW || kf == 0 && ent2u[k_idx] == glog[i].u &&
                                           glog[i].cyc == cyc - KD)) begin
                        glog[i].void_ = 1; nvoid++;
                        // a voided load's pending miss goes too (it will be granted again)
                        for (int j = kq.size() - 1; j >= 0; j--)
                            if (kq[j].u == glog[i].u && kq[j].gcyc == glog[i].cyc) begin
                                kq.delete(j); u_try[glog[i].u] = 0;
                            end
                    end
                end
            end
            finalize(cyc - (KD + 1));
        end
        repeat (10) @(posedge clk);
        finalize(cyc + 100);
        if (dut.v != '0) begin $display("ERROR: scheduler not empty at the end: %b", dut.v); errors++; end
        for (int u = 0; u < nd; u++) if (u_fin[u] < 0) begin
            $display("ERROR: uop %0d never granted", u); errors++; if (errors > 20) break;
        end
        $display("uops %0d  cycles %0d  uops/cycle %.3f  misses %0d (late %0d)  grants taken back %0d  into a queue's last entry %0d  stores granted twice %0d",
                 nd, cyc, real'(nd) / real'(cyc), nkill, n_late, nvoid, n_one, n_split);
        $display("grants per port: ALU0 %0d ALU1 %0d ALU2 %0d LD %0d ST %0d",
                 ngrant[0], ngrant[1], ngrant[2], ngrant[3], ngrant[4]);
        if (errors == 0) $display("PASS"); else $display("FAIL: %0d errors", errors);
        if (errors != 0) $fatal(1);          // (the exit code: the bug injection reads it)
        $finish;
    end
endmodule
