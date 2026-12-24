`timescale 1ns/1ps
//---------------------------------------------------------------------------
// tb_M4_LDP : random test of M4_LDP (Verilator --binary, -GLU=3 or 4)
//
// The bench keeps a reference: memory (64-bit words by physical address), the
// D$ contents (which line is in which way), the DTLB, the store queue. It
// fills lines (refill: 8 words and the tag), allocates stores in order with
// random addresses, masks and data, commits the oldest (into the D$ if the
// line is there, always into memory) and issues random loads. For each load
// it predicts the outcome exactly -- DTLB miss / replay (the youngest older
// overlapping store does not cover the bytes, or is in another page with the
// same offset) / data from that store / hit / miss -- and the data, and
// checks them against the pipe's result.
// Simplification: writes (refill, commit, store queue) only when no load is
// in the pipe, so the races of a write with a load in flight are not tested.
//---------------------------------------------------------------------------
module tb_M4_LDP;
    parameter int LU = 3;
    localparam int WAYS = 8, SETS = 64, PAW = 40, VAW = 39, TLBN = 32, SQN = 16, TAGW = 8;
    localparam int PPNW = PAW - 12, VPNW = VAW - 12;
    localparam int NLOAD = 200000, NPAGE = 8;

    logic clk = 0, rst_n = 0;
    always #5 clk = ~clk;

    logic i_v, i_sgn; logic [63:0] i_base; logic [11:0] i_imm; logic [1:0] i_size;
    logic [SQN-1:0] i_sqold; logic [TAGW-1:0] i_tag;
    logic o_v, o_ok, o_miss, o_rp, o_tlbm, o_late; logic [63:0] o_data; logic [PAW-1:0] o_pa; logic [TAGW-1:0] o_tag;
    logic o2_v, o2_ok, o2_rp; logic [63:0] o2_data; logic [TAGW-1:0] o2_tag;
    logic cw_v; logic [2:0] cw_way; logic [8:0] cw_addr; logic [7:0] cw_be; logic [63:0] cw_data;
    logic tw_v, tw_valid; logic [2:0] tw_way; logic [5:0] tw_set; logic [PPNW-1:0] tw_ppn;
    logic tlbw_v, tlbw_valid; logic [4:0] tlbw_idx; logic [VPNW-1:0] tlbw_vpn; logic [PPNW-1:0] tlbw_ppn;
    logic sqa_v, sqw_v, sqc_v; logic [3:0] sqa_idx, sqw_idx, sqc_idx; logic [11:3] sqw_pa;
    // P1 S3.2: the permissions, the stores' look-up, a store's page a cycle or more after its address
    logic um = 1'b0, sum = 1'b0, mxr = 1'b0, tlb_fl = 1'b0; logic [1:0] a_nc, b_flt, fltq; logic [6:0] tlbw_perm;
    logic [VPNW-1:0] s_vpn = '0; logic s_hit; logic [PPNW-1:0] s_ppn; logic [6:0] s_perm;
    logic sqt_v = 1'b0; logic [3:0] sqt_idx; logic [PPNW-1:0] sqt_ppn;
    logic [6:0] pperm [8];
    // (S3.3: {an access fault, a page fault}; here: the top two bits differ, another bit)
    assign a_nc = {r_va1[63] != r_va1[62], r_va1[63] == r_va1[62] && !(&r_va1[63:38]) && (|r_va1[63:38])};
    logic [63:0] r_va1;
    always_ff @(posedge clk) begin r_va1 <= x_va; fltq <= b_flt; end
    logic [7:0] sqw_be; logic [63:0] sqw_data; logic sqw_dv = 1'b1;
    // the core's ports (P1 S2.1), unused here
    logic [63:0] i_bex = '0; logic bare = 1'b0; logic k_ex = 1'b0, k_m1 = 1'b0, k_m2 = 1'b0;
    logic [2:0] st_v; logic [2:0][TAGW-1:0] st_tag; logic n_v; logic [TAGW-1:0] n_tag;
    logic sqa2_v = 1'b0; logic [3:0] sqa2_idx = '0; logic [SQN-1:0] sqf = '0;

    logic in_v = 1'b0, in_l = 1'b0;                // (P1 S2.3: the core's, tested there)
    logic [63:0] in_d = '0;
    logic [$bits(i_tag)-1:0] in_tag = '0;
    logic [63:0] x_va, r_va; logic r_v = 1'b0;   // (P1 S3.1: the address in EX, for the misaligned ones)
    M4_LDP #(.LU(LU)) dut (.*);
    always_ff @(posedge clk) begin
        r_v <= i_v && rst_n; r_va <= i_base + {{52{i_imm[11]}}, i_imm};
        if (r_v && x_va !== r_va) begin $display("x_va %h, not %h", x_va, r_va); $fatal; end
    end

    // reference
    longint unsigned mem [longint unsigned];      // by PA >> 3
    logic [VPNW-1:0] pv [NPAGE];
    logic [PPNW-1:0] pp [NPAGE];
    bit              pmapped [NPAGE];
    bit              lv [WAYS][SETS];
    logic [PPNW-1:0] lt [WAYS][SETS];
    // store queue: in order, head .. tail
    bit              sv [SQN];
    logic [PAW-1:3]  spa [SQN];
    logic [7:0]      sbe [SQN];
    logic [63:0]     sd  [SQN];
    int sq_head = 0, sq_cnt = 0;
    // expected results
    typedef struct { int kind; longint unsigned data; int tag; bit fw; } exp_t;   // kind 0 ok 1 miss 2 rp 3 tlbm 4 page fault 5 access fault; fw: through a forwarding store
    exp_t eq [$], lq [$];
    int nlate = 0;
    bit sdv [SQN] = '{default: 1'b1};           // the store's data is there
    bit stv [SQN] = '{default: 1'b1};           // its page is there
    int errors = 0, nload = 0, nk [6], cyc = 0, inflight = 0;

    function automatic longint unsigned memrd(longint unsigned w);
        if (mem.exists(w)) return mem[w];
        return {w[31:0] * 32'h9e3779b1, w[31:0] ^ 32'h5bd1e995};
    endfunction

    // a load of a page of this permission {NX, NW, NR (PMP: S3.3), X, W, R, U}: 0 allowed, 4 a page fault, 5 an access fault
    function automatic int fault(logic [6:0] p);
        if (p[2] && !p[1]) return 5;                                    // the walk's access fault
        if (um ? !p[0] : (p[0] && !sum)) return 4;
        if (!p[1] && !(mxr && p[3])) return 4;
        return p[4] ? 5 : 0;
    endfunction

    task automatic idle();
        i_v = 0; cw_v = 0; tw_v = 0; tlbw_v = 0; sqa_v = 0; sqw_v = 0; sqc_v = 0; sqt_v = 0;
    endtask

    task automatic tick();
        @(posedge clk); #1; cyc++;
        // the late results first (LU 3): they belong to loads reported late a cycle before
        if (o2_v) begin
            exp_t e;
            if (lq.size() == 0) begin $display("ERROR %0d: late result without a late load", cyc); errors++; end
            else begin
                int k;
                e = lq.pop_front();
                k = o2_rp ? 2 : o2_ok ? 0 : -1;
                if ((o2_ok + o2_rp) != 1) begin $display("ERROR %0d: late result not ok or replay", cyc); errors++; end
                else if (k != e.kind) begin $display("ERROR %0d: late load tag %0d outcome %0d, expected %0d", cyc, o2_tag, k, e.kind); errors++; end
                else if (k == 0 && o2_data != e.data) begin $display("ERROR %0d: late load tag %0d data %h, expected %h", cyc, o2_tag, o2_data, e.data); errors++; end
                if (o2_tag != TAGW'(e.tag)) begin $display("ERROR: late tag order"); errors++; end
            end
        end else if (lq.size() > 0 && lq[0].tag >= 0) begin
            // a late load must come exactly a cycle after its report
            $display("ERROR %0d: late load tag %0d without its result", cyc, lq[0].tag); errors++;
            void'(lq.pop_front());
        end
        if (o_v) begin
            exp_t e;
            if (eq.size() == 0) begin $display("ERROR: result without a load"); errors++; end
            else begin
                int k;
                e = eq.pop_front();
                if (o_tag != TAGW'(e.tag)) begin $display("ERROR: tag order"); errors++; end
                if (LU == 3 && e.fw && e.kind < 3) begin
                    if (!o_late || (o_ok + o_miss + o_rp + o_tlbm) != 0) begin
                        $display("ERROR %0d: load tag %0d through a store not reported late (late %b ok %b miss %b rp %b tlbm %b)",
                                 cyc, o_tag, o_late, o_ok, o_miss, o_rp, o_tlbm); errors++;
                    end
                    lq.push_back(e); nlate++;
                end else begin
                    k = o_tlbm ? 3 : o_rp ? 2 : o_miss ? 1 : o_ok ? 0 : (LU == 3 && fltq[1]) ? 5 : (LU == 3 && fltq[0]) ? 4 : -1;
                    if (LU == 4 && e.kind > 3 && k < 0) k = e.kind;          // (b_flt comes with M2, a cycle before o_* of LU 3 alone)
                    if (o_late || (o_ok + o_miss + o_rp + o_tlbm + (k > 3)) != 1 || (LU == 3 && (k > 3) != (|fltq))) begin
                        $display("ERROR %0d: not exactly one outcome (late %b ok %b miss %b rp %b tlbm %b)", cyc, o_late, o_ok, o_miss, o_rp, o_tlbm); errors++;
                    end else if (k != e.kind) begin
                        $display("ERROR %0d: load tag %0d outcome %0d, expected %0d", cyc, o_tag, k, e.kind); errors++;
                    end else if (k == 0 && o_data != e.data) begin
                        $display("ERROR %0d: load tag %0d data %h, expected %h", cyc, o_tag, o_data, e.data); errors++;
                    end
                end
            end
        end
        if (errors > 20) begin $display("FAIL: too many errors"); $finish; end
    endtask

    // a refill of the line of PA into a way (all 8 words, then the tag)
    task automatic refill(logic [PPNW-1:0] ppn, int set, int way);
        for (int k = 0; k < 8; k++) begin
            idle(); cw_v = 1; cw_way = 3'(way); cw_addr = {6'(set), 3'(k)}; cw_be = 8'hff;
            cw_data = memrd({ppn, 6'(set), 3'(k)});
            tick();
        end
        idle(); tw_v = 1; tw_way = 3'(way); tw_set = 6'(set); tw_ppn = ppn; tw_valid = 1;
        tick();
        lv[way][set] = 1; lt[way][set] = ppn;
    endtask

    function automatic int line_way(logic [PPNW-1:0] ppn, int set);
        for (int w = 0; w < WAYS; w++) if (lv[w][set] && lt[w][set] == ppn) return w;
        return -1;
    endfunction

    function automatic logic [7:0] bm(logic [2:0] off, logic [1:0] size);
        logic [7:0] m; m = (size == 0) ? 8'h01 : (size == 1) ? 8'h03 : (size == 2) ? 8'h0f : 8'hff;
        return m << off;
    endfunction

    function automatic logic [63:0] aln(logic [63:0] w, logic [2:0] off, logic [1:0] size, logic sgn);
        logic [63:0] s; s = w >> (8 * off);
        case (size)
            0: return {{56{sgn & s[7]}},  s[7:0]};
            1: return {{48{sgn & s[15]}}, s[15:0]};
            2: return {{32{sgn & s[31]}}, s[31:0]};
            default: return s;
        endcase
    endfunction

    initial begin
        nk[0] = 0; nk[1] = 0; nk[2] = 0; nk[3] = 0; nk[4] = 0; nk[5] = 0;
        idle(); i_base = 0; i_imm = 0; i_size = 0; i_sgn = 0; i_sqold = 0; i_tag = 0;
        repeat (3) @(posedge clk); rst_n = 1; #1;
        // pages: 7 in the DTLB, 1 not; two pages share a PPN's low bits? no: distinct PPNs
        for (int p = 0; p < NPAGE; p++) begin
            pv[p] = VPNW'({$urandom, $urandom}); pp[p] = PPNW'({$urandom, $urandom});
            pmapped[p] = (p != NPAGE - 1);
            // the last two: any permission; the others: allowed however um, sum and mxr are, mostly
            pperm[p] = p < 5 ? {2'($urandom), 5'b01111} : 7'($urandom);
            if (pmapped[p]) begin
                idle(); tlbw_v = 1; tlbw_idx = 5'(p * 3 + 1); tlbw_vpn = pv[p]; tlbw_ppn = pp[p]; tlbw_valid = 1; tlbw_perm = pperm[p];
                tick();
            end
        end
        while (nload < NLOAD) begin
            int act;
            act = $urandom_range(0, 99);
            if (act < 70 || inflight > 0 && act < 95) begin
                // a load (or a bubble)
                idle();
                if ($urandom_range(0, 3) != 0) begin
                    int p, nold; logic [11:0] off; logic [1:0] size; logic [63:0] va; exp_t e;
                    p = $urandom_range(0, NPAGE - 1);
                    size = 2'($urandom_range(0, 3));
                    // often the words the stores use
                    off = ($urandom_range(0, 1) && sq_cnt > 0) ? {spa[(sq_head + $urandom_range(0, sq_cnt - 1)) % SQN][11:3], 3'b0}
                                                              : 12'($urandom);
                    off = off & ~((12'd1 << size) - 12'd1);
                    va = {25'b0, pv[p], off};
                    i_v = 1; i_size = size; i_sgn = $urandom_range(0, 1); i_imm = 12'($urandom);
                    i_base = va - {{52{i_imm[11]}}, i_imm};
                    i_tag = TAGW'(nload);
                    // sometimes the load is older than the youngest stores of the queue
                    nold = sq_cnt;
                    if (sq_cnt > 0 && $urandom_range(0, 3) == 0) nold = sq_cnt - $urandom_range(1, (sq_cnt < 3) ? sq_cnt : 3);
                    i_sqold = '0;
                    for (int k = 0; k < nold; k++) i_sqold[(sq_head + k) % SQN] = 1;
                    // expected
                    e.tag = nload; e.data = 0; e.fw = 0;
                    va[63:39] = {25{va[38]}};
                    if ($urandom_range(0, 63) == 0) begin int b; b = $urandom_range(39, 63); va[b] ^= 1'b1; e.kind = b > 61 ? 5 : 4; end    // not canonical, or nothing there
                    else if (!pmapped[p]) e.kind = 3;
                    else if (fault(pperm[p]) != 0) e.kind = fault(pperm[p]);
                    else e.kind = 0;
                    i_base = va - {{52{i_imm[11]}}, i_imm};
                    if (e.kind == 0) begin
                        logic [PAW-1:0] pa; logic [7:0] lm; int ys; logic [63:0] w;
                        pa = {pp[p], off}; lm = bm(off[2:0], size);
                        ys = -1;
                        for (int k = 0; k < nold; k++) begin
                            int q; q = (sq_head + k) % SQN;
                            if (spa[q][11:3] == off[11:3] && (sbe[q] & lm) != 0) ys = q;   // youngest last
                        end
                        if (ys >= 0) begin
                            e.fw = 1;
                            if (sdv[ys] && stv[ys] && (sbe[ys] & lm) == lm && spa[ys][PAW-1:12] == pp[p]) begin
                                e.kind = 0; e.data = aln(sd[ys], off[2:0], size, i_sgn);
                            end else e.kind = 2;
                        end else if (line_way(pp[p], off[11:6]) >= 0) begin
                            w = memrd(pa[PAW-1:3]);
                            e.kind = 0; e.data = aln(w, off[2:0], size, i_sgn);
                        end else e.kind = 1;
                    end
                    eq.push_back(e); nk[e.kind]++; nload++;
                end
                tick();
                inflight = eq.size() + lq.size();
            end else if (inflight == 0) begin
                // maintenance, with no load in the pipe
                act = $urandom_range(0, 9);
                if (act < 4 && sq_cnt < SQN) begin
                    // a new store, address and data in the next cycle
                    int q, p; logic [2:0] o; logic [1:0] size;
                    q = (sq_head + sq_cnt) % SQN; sq_cnt++;
                    idle(); sqa_v = 1; sqa_idx = 4'(q); tick();
                    p = $urandom_range(0, NPAGE - 2);
                    size = 2'($urandom_range(0, 3)); o = 3'($urandom) & ~3'((1 << size) - 1);
                    spa[q] = {pp[p], 9'($urandom)};
                    // sometimes the same page offset in another page (an alias for the search)
                    if ($urandom_range(0, 7) == 0) spa[q][PAW-1:12] = pp[(p + 1) % (NPAGE - 1)];
                    sbe[q] = bm(o, size); sd[q] = {$urandom, $urandom};
                    // (some without their data yet, P1 S2.4: it comes below)
                    sdv[q] = $urandom_range(0, 3) != 0;
                    idle(); sqw_v = 1; sqw_idx = 4'(q); sqw_pa = spa[q][11:3]; sqw_be = sbe[q]; sqw_dv = sdv[q];
                    sqw_data = sdv[q] ? sd[q] : {$urandom, $urandom}; tick();
                    stv[q] = $urandom_range(0, 3) != 0;
                    idle(); sqt_v = stv[q]; sqt_idx = 4'(q); sqt_ppn = spa[q][PAW-1:12]; tick();
                end else if (act < 7 && sq_cnt > 0 && !stv[sq_head]) begin
                    for (int q = 0; q < SQN; q++) if (!stv[q]) begin
                        stv[q] = 1;
                        idle(); sqt_v = 1; sqt_idx = 4'(q); sqt_ppn = spa[q][PAW-1:12]; tick();
                    end
                end else if (act < 7 && sq_cnt > 0 && !sdv[sq_head]) begin
                    for (int q = 0; q < SQN; q++) if (!sdv[q]) begin
                        sdv[q] = 1;
                        idle(); sqw_v = 1; sqw_idx = 4'(q); sqw_pa = spa[q][11:3]; sqw_be = sbe[q]; sqw_dv = 1; sqw_data = sd[q]; tick();
                    end
                end else if (act < 7 && sq_cnt > 0) begin
                    // commit the oldest: into the D$ if the line is there, into memory
                    int q, w; longint unsigned m;
                    q = sq_head;
                    w = line_way(spa[q][PAW-1:12], spa[q][11:6]);
                    m = memrd(spa[q]);
                    for (int b = 0; b < 8; b++) if (sbe[q][b]) m[b*8 +: 8] = sd[q][b*8 +: 8];
                    mem[spa[q]] = m;
                    if (w >= 0) begin
                        idle(); cw_v = 1; cw_way = 3'(w); cw_addr = spa[q][11:3]; cw_be = sbe[q]; cw_data = sd[q]; tick();
                    end
                    idle(); sqc_v = 1; sqc_idx = 4'(q); tick();
                    sq_head = (sq_head + 1) % SQN; sq_cnt--;
                end else if (act == 9 && $urandom_range(0, 7) == 0) begin
                    // the mode; the stores' look-up; now and then every entry emptied and written again
                    um = $urandom; sum = $urandom; mxr = $urandom;
                    for (int p = 0; p < NPAGE; p++) begin
                        idle(); s_vpn = pv[p]; #1;
                        if (s_hit != pmapped[p] || (s_hit && (s_ppn != pp[p] || s_perm != pperm[p]))) begin $display("ERROR %0d: the stores' look-up", cyc); errors++; end
                    end
                    if ($urandom_range(0, 7) == 0) begin
                        tlb_fl = 1; tick(); tlb_fl = 0;
                        for (int p = 0; p < NPAGE; p++) if (pmapped[p]) begin
                            s_vpn = pv[p]; #1; if (s_hit) begin $display("ERROR %0d: an entry after a flush", cyc); errors++; end
                            if (p > 4) pperm[p] = 7'($urandom);
                            tlbw_v = 1; tlbw_idx = 5'(p * 3 + 1); tlbw_vpn = pv[p]; tlbw_ppn = pp[p]; tlbw_valid = 1; tlbw_perm = pperm[p]; tick();
                        end
                    end
                    idle(); tick();
                end else if (act == 7) begin
                    // invalidate a line, or switch a page's DTLB entry off / on
                    if ($urandom_range(0, 1)) begin
                        int w, set; w = $urandom_range(0, WAYS - 1); set = $urandom_range(0, SETS - 1);
                        idle(); tw_v = 1; tw_way = 3'(w); tw_set = 6'(set); tw_ppn = lt[w][set]; tw_valid = 0; tick();
                        lv[w][set] = 0;
                    end else begin
                        // a page is switched off rarely and back on soon
                        int p; p = $urandom_range(0, NPAGE - 2);
                        if (pmapped[p] && $urandom_range(0, 3) != 0) p = -1;
                        if (p < 0) begin idle(); tick(); continue; end
                        pmapped[p] = !pmapped[p];
                        idle(); tlbw_v = 1; tlbw_idx = 5'(p * 3 + 1); tlbw_vpn = pv[p]; tlbw_ppn = pp[p]; tlbw_valid = pmapped[p]; tlbw_perm = pperm[p]; tick();
                    end
                end else begin
                    // fill a line of a mapped page (replacing a random way)
                    int p, set, w;
                    p = $urandom_range(0, NPAGE - 2); set = $urandom_range(0, SETS - 1);
                    if (line_way(pp[p], set) < 0) begin
                        w = $urandom_range(0, WAYS - 1);
                        refill(pp[p], set, w);
                    end
                end
            end else begin
                idle(); tick(); inflight = eq.size() + lq.size();
            end
        end
        idle(); repeat (8) tick();
        if (eq.size() + lq.size() != 0) begin $display("ERROR: %0d loads without a result", eq.size() + lq.size()); errors++; end
        $display("LU %0d: loads %0d  ok %0d  miss %0d  replay %0d  tlb miss %0d  page fault %0d  access fault %0d  late %0d  cycles %0d", LU, nload, nk[0], nk[1], nk[2], nk[3], nk[4], nk[5], nlate, cyc);
        if (errors == 0) $display("PASS"); else $display("FAIL: %0d errors", errors);
        $finish;
    end
endmodule
