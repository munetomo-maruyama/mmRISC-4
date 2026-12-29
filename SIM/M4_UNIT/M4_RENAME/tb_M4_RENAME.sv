`timescale 1ns/1ps
//---------------------------------------------------------------------------
// tb_M4_RENAME : random test of M4_RENAME (Plan/P0_J.md 2.11)
//
// The bench plays the decoded queue (a stream of µops, given as a prefix of
// up to 3), the dispatcher (ds_take, at random), the ROB (commits in order,
// up to 3 a cycle, never past an open checkpoint) and the branch unit (an
// open checkpoint resolved right, in any order, or wrong: restore), and now
// and then flush_all. What leaves DS is checked against a model kept apart
// from the RTL's structure:
//   - a source and an old mapping are the speculative map's (M), applied µop
//     by µop in program order
//   - a new tag is not in use: neither in the committed map (A) nor the new
//     tag of a µop in flight
//   - a checkpoint id is not open
//   - it is in the bank the bench gave the slot (the integer form: r2_bk, r2_hi as M4_CORE's steering
//     gives them, chosen anew in every cycle in R2). In some phases nearly all go to ALU 0's bank,
//     until all of x1 .. x31 may live in it and one uop at a time goes on: something must still move
//   - a restore puts M back to what it was after the branch, a flush to A
//---------------------------------------------------------------------------
module tb_M4_RENAME #(parameter bit FP = 1'b0);  // 1: the FP registers' (P1 S4.2: 3 sources, 64 registers, register 0 as any other)
    localparam int NS = FP ? 3 : 2, NREG = FP ? 64 : 256, TAGW = FP ? 6 : 8, NCK = 16, W = 3, CW = 4;
    localparam int NCYC = 200000;
    localparam int ROBN = 96;            // more than the registers: free_ok must hold R1
    localparam int ROBL = FP ? 60 : 80;

    logic clk = 0, rst_n = 0;
    always #5 clk = ~clk;

    logic [W-1:0]               in_v, in_wr, in_ck;
    logic [W-1:0][NS-1:0][4:0]  in_src;
    logic [W-1:0][4:0]          in_dst;
    logic                       ck_ok, free_ok, adv_ok = 1'b1;   // (adv_ok: the other register file's; at random)
    always @(posedge clk) #1 adv_ok = $urandom % 16 != 0;
    logic [1:0]                 in_take, in_n;
    logic                       in_adv, in_adv_d;
    always @(posedge clk) if (in_take != (in_adv ? in_n : 2'd0)) begin $display("in_take"); $fatal; end
    logic [W-1:0]               ds_v, ds_wr, ds_ck;
    logic [W-1:0][NS-1:0][TAGW-1:0] ds_src;
    logic [W-1:0][TAGW-1:0]     ds_dst, ds_old;
    logic [CW-1:0]              ds_ckid;
    logic                       ds_take, ds_take_d;
    logic [W-1:0][0:0]          in_pay, ds_pay;    // (the payload: carried, not checked here)
    logic [W-1:0]               nx_v;              // the group that enters DS next, its payload
    logic [W-1:0][0:0]          nx_pay;
    logic                       nx_go;
    logic [W-1:0]               nx_ck;
    logic [W-1:0]               x_v;
    logic [W-1:0][0:0]          x_pay;
    logic                       x_go;
    always @(posedge clk) begin                    // (as M4_CORE's steering uses them)
        x_v <= nx_v; x_pay <= nx_pay; x_go <= nx_go && !restore && !flush_all && ready;
    end
    always @(negedge clk) if (x_go && (ds_v !== x_v || (|x_v && ds_pay !== x_pay))) begin
        errors++; if (errors < 10) $display("ERROR: DS is not the group announced (%b %b, %b %b)", ds_v, ds_pay, x_v, x_pay);
    end
    always @(posedge clk) #1 in_pay = 3'($urandom);
    logic [W-1:0]               cmt_wr;
    logic [W-1:0][4:0]          cmt_arch;
    logic [W-1:0][TAGW-1:0]     cmt_new, cmt_old;
    logic                       restore, flush_all;
    logic [CW-1:0]              restore_id;
    logic                       ready;

    logic                       one_o, one_i;
    logic [W-1:0]               in_tk, r2_hi;
    logic [W-1:0][3:0]          r2_bk;
    int                         q_bk [W];          // DS's
    int                         lim [4] = '{2, 2, 1, 1};
    logic                       skew;              // a phase that fills bank 1
    assign one_i = FP ? 1'b0 : one_o;
    // the steering: a bank for each slot of the group in R2, anew in every cycle; at most lim writers a bank
    initial begin r2_bk = '0; r2_hi = '0; end
    always @(posedge clk) begin
        logic [W-1:0] w, nh;
        logic [4*W-1:0] nb;
        int b [W], c [4];
        bit good;
        for (int k = 0; k < W; k++) w[k] = in_adv_d ? in_tk[k] && in_wr[k] && in_dst[k] != 5'd0 : dut.r2_v[k] && dut.r2_wr[k];
        good = 0;
        while (!good) begin
            c = '{0, 0, 0, 0}; good = 1;
            for (int k = 0; k < W; k++) begin
                b[k] = (skew && $urandom % 8 != 0) ? 1 : int'($urandom % 4);
                if (w[k]) begin c[b[k]]++; if (c[b[k]] > lim[b[k]]) good = 0; end
            end
        end
        nb = '0; nh = '0;
        for (int k = 0; k < W; k++) begin
            nb[4 * k + b[k]] = 1'b1;
            for (int m = 0; m < k; m++) if (w[m] && b[m] == b[k]) nh[k] = 1'b1;
        end
        #1 r2_bk = nb; r2_hi = nh;               // (whole: Verilator 5.020 does not see an element written)
    end
    always @(posedge clk) if (nx_go) for (int k = 0; k < W; k++) q_bk[k] <= r2_bk[k][0] ? 0 : r2_bk[k][1] ? 1 : r2_bk[k][2] ? 2 : 3;
    int n_one = 0, idle = 0;
    function automatic int arch0(int a); return (FP || a == 0) ? a : 64 * ((a - 1) % 3 + 1) + (a - 1) / 3; endfunction

    M4_RENAME #(.TAGW(TAGW), .NCK(NCK), .W(W), .NS(NS), .FP(FP)) dut (.*);

    // ---- the decoded stream (a ring)
    localparam int QN = 64;
    logic [4:0] q_src [QN][NS];
    logic [4:0] q_dst [QN];
    logic       q_wr  [QN], q_ck [QN];
    int q_h, q_n;

    // ---- the model
    logic [TAGW-1:0] M [32], A [32];
    logic            busy [NREG];
    // the ROB: µops that left DS, in order
    logic [4:0]      r_arch [ROBN];
    logic [TAGW-1:0] r_new [ROBN], r_old [ROBN];
    logic            r_wr [ROBN], r_ck [ROBN], r_open [ROBN];
    logic [CW-1:0]   r_id [ROBN];
    logic [TAGW-1:0] r_snap [ROBN][32];
    int rob_h, rob_n;
    logic            id_open [NCK];
    int last_id;

    int errors = 0, n_uop = 0, n_wr = 0, n_rest = 0, n_flush = 0, n_cmt = 0, n_ck = 0, n_stall = 0, n_free = 0;

    task automatic gen_uop(int slot);
        int r;
        r = (q_h + q_n) % QN;
        for (int s = 0; s < NS; s++) q_src[r][s] = ($urandom % 4 == 0) ? 5'($urandom % 32) : 5'($urandom % 6);
        q_dst[r] = ($urandom % 4 == 0) ? 5'($urandom % 32) : 5'($urandom % 6);
        q_wr[r]  = $urandom % 10 != 0;
        q_ck[r]  = $urandom % 6 == 0;
        q_n++;
    endtask

    function automatic int rob_idx(int i); return (rob_h + i) % ROBN; endfunction

    // ---- checkpoint ids in use: from the oldest open one to the last given
    function automatic logic ck_room();
        int oldest;
        oldest = -1;
        for (int i = 0; i < rob_n; i++) if (r_open[rob_idx(i)]) begin oldest = int'(r_id[rob_idx(i)]); break; end
        if (oldest < 0) return 1'b1;
        return ((last_id - oldest + NCK) % NCK) + 1 + 3 <= NCK;
    endfunction

    initial begin
        int cyc;
        in_v = '0; in_wr = '0; in_ck = '0; in_src = '0; in_dst = '0; ck_ok = 1'b1;
        ds_take = 1'b0; ds_take_d = 1'b0; cmt_wr = '0; cmt_arch = '0; cmt_new = '0; cmt_old = '0;
        restore = 1'b0; flush_all = 1'b0; restore_id = '0;
        for (int t = 0; t < NREG; t++) busy[t] = 0;
        for (int a = 0; a < 32; a++) begin M[a] = TAGW'(arch0(a)); A[a] = TAGW'(arch0(a)); busy[arch0(a)] = 1; end
        skew = 0;
        for (int i = 0; i < NCK; i++) id_open[i] = 1'b0;
        last_id = NCK - 1;
        q_h = 0; q_n = 0; rob_h = 0; rob_n = 0;
        #22 rst_n = 1;
        while (!ready) @(negedge clk);

        for (cyc = 0; cyc < NCYC; cyc++) begin
            int ncm, rsel, nv, burst;
            @(negedge clk);
            // ---- decide the cycle's inputs
            while (q_n < 6) gen_uop(0);
            nv = ($urandom % 8 == 0) ? int'($urandom % 3) : 3;
            for (int k = 0; k < W; k++) begin
                int r;
                r = (q_h + k) % QN;
                in_v[k]   = k < nv;
                for (int s = 0; s < NS; s++) in_src[k][s] = q_src[r][s];
                in_dst[k] = q_dst[r];
                in_wr[k]  = q_wr[r];
                in_ck[k]  = q_ck[r];
            end
            ck_ok = ck_room();
            // commits: from the ROB's head, never past an open checkpoint
            if (cyc % 2000 == 0) burst = 0;
            skew = !FP && cyc % 16000 >= 8000;
            if (cyc % 2000 < 300) ncm = 0; else ncm = int'($urandom % 4);   // phases without commits
            cmt_wr = '0;
            begin
                int c;
                c = 0;
                for (int k = 0; k < W; k++) begin
                    int i;
                    if (k >= ncm || c >= rob_n) break;
                    i = rob_idx(c);
                    if (r_open[i]) break;
                    cmt_wr[k] = r_wr[i]; cmt_arch[k] = r_arch[i]; cmt_new[k] = r_new[i]; cmt_old[k] = r_old[i];
                    c++;
                end
                ncm = c;
            end
            // branch resolution: one open checkpoint, right or wrong
            restore = 1'b0; flush_all = 1'b0; rsel = -1;
            if ($urandom % 5 == 0) begin
                int cand [ROBN]; int nc;
                nc = 0;
                for (int i = 0; i < rob_n; i++) if (r_open[rob_idx(i)]) begin cand[nc] = i; nc++; end
                if (nc > 0) begin
                    int pick;
                    pick = cand[$urandom % nc];
                    if ($urandom % 3 == 0) begin
                        restore = 1'b1; rsel = pick; restore_id = r_id[rob_idx(pick)];
                    end else begin
                        r_open[rob_idx(pick)] = 1'b0; id_open[r_id[rob_idx(pick)]] = 1'b0;
                    end
                end
            end
            if (!restore && ncm == 0 && $urandom % 400 == 0) flush_all = 1'b1;
            ds_take = !restore && !flush_all && ($urandom % 4 != 0) && rob_n + W <= ROBL;
            // (the data's enables: also in a restore's or a flush's cycle, as M4_CORE's)
            ds_take_d = ds_take || ((restore || flush_all) && $urandom % 2 == 0);
            #1;
            // ---- what happens at the coming edge
            // commits
            for (int k = 0; k < ncm; k++) begin
                int i;
                i = rob_idx(0);
                if (r_wr[i]) begin
                    if (A[r_arch[i]] !== r_old[i]) begin
                        $display("ERROR %0d: bench: commit of x%0d old %0d, A %0d", cyc, r_arch[i], r_old[i], A[r_arch[i]]); errors++;
                    end
                    A[r_arch[i]] = r_new[i];
                    busy[r_old[i]] = 1'b0;
                end
                rob_h = (rob_h + 1) % ROBN; rob_n--; n_cmt++;
            end
            if (restore) begin
                int b;
                b = rsel - ncm;                     // its place after the commits
                for (int i = b + 1; i < rob_n; i++) begin
                    int x;
                    x = rob_idx(i);
                    if (r_wr[x]) busy[r_new[x]] = 1'b0;
                    if (r_open[x]) id_open[r_id[x]] = 1'b0;
                end
                rob_n = b + 1;
                r_open[rob_idx(b)] = 1'b0; id_open[r_id[rob_idx(b)]] = 1'b0;
                for (int a = 0; a < 32; a++) M[a] = r_snap[rob_idx(b)][a];
                last_id = (int'(restore_id) + NCK - 1) % NCK;
                q_n = 0; n_rest++;
            end else if (flush_all) begin
                for (int i = 0; i < rob_n; i++) begin
                    int x;
                    x = rob_idx(i);
                    if (r_wr[x]) busy[r_new[x]] = 1'b0;
                    if (r_open[x]) id_open[r_id[x]] = 1'b0;
                end
                rob_n = 0;
                for (int a = 0; a < 32; a++) M[a] = A[a];
                q_n = 0; n_flush++;
            end else begin
                // the group leaving DS
                if (ds_take && |ds_v) begin
                    begin
                        int c;
                        c = 0;
                        for (int k = 0; k < W; k++) begin
                            int x;
                            x = (pipe_h + c) % PN;
                            for (int s = 0; s < NS; s++) dut_src[k][s] = p_src[x][s];
                            dut_arch[k] = p_dst[x];
                            if (ds_v[k]) c++;
                        end
                        if (c > pipe_n) begin $display("ERROR %0d: DS gives %0d µops, %0d taken", cyc, c, pipe_n); errors++; end
                        pipe_h = (pipe_h + c) % PN; pipe_n -= c;
                    end
                    for (int k = 0; k < W; k++) if (ds_v[k]) begin
                        int x;
                        // the µop is the next one the bench gave R1 (kept in the ROB's slot data by order)
                        x = rob_idx(rob_n);
                        r_arch[x] = dut_arch[k]; r_wr[x] = ds_wr[k]; r_ck[x] = ds_ck[k];
                        for (int s = 0; s < NS; s++)
                            if (ds_src[k][s] !== M[dut_src[k][s]]) begin
                                $display("ERROR %0d: slot %0d src %0d: x%0d -> %0d, expected %0d", cyc, k, s, dut_src[k][s], ds_src[k][s], M[dut_src[k][s]]); errors++;
                            end
                        if (ds_wr[k]) begin
                            if (ds_old[k] !== M[dut_arch[k]]) begin
                                $display("ERROR %0d: slot %0d old of x%0d %0d, expected %0d", cyc, k, dut_arch[k], ds_old[k], M[dut_arch[k]]); errors++;
                            end
                            if (busy[ds_dst[k]]) begin
                                $display("ERROR %0d: slot %0d new tag %0d is in use", cyc, k, ds_dst[k]); errors++;
                            end
                            if (!FP && (int'(ds_dst[k][TAGW-1 -: 2]) != q_bk[k] || (ds_dst[k] >= 64 && ds_dst[k][5]))) begin
                                $display("ERROR %0d: slot %0d new tag %0d, not of bank %0d", cyc, k, ds_dst[k], q_bk[k]); errors++;
                            end
                            busy[ds_dst[k]] = 1'b1;
                            M[dut_arch[k]] = ds_dst[k];
                            r_new[x] = ds_dst[k]; r_old[x] = ds_old[k];
                            n_wr++;
                        end
                        r_open[x] = ds_ck[k];
                        if (ds_ck[k]) begin
                            if (id_open[ds_ckid]) begin
                                $display("ERROR %0d: checkpoint id %0d is open", cyc, ds_ckid); errors++;
                            end
                            id_open[ds_ckid] = 1'b1; r_id[x] = ds_ckid; last_id = int'(ds_ckid);
                            for (int a = 0; a < 32; a++) r_snap[x][a] = M[a];
                            n_ck++;
                        end
                        rob_n++; n_uop++;
                    end
                end else if (|ds_v) n_stall++;
                if (!dut.free_ok && |in_v) n_free++;
                if (one_o && in_adv) n_one++;
                // R1's µops taken: the bench remembers their architectural fields for DS
                for (int k = 0; k < int'(in_take); k++) begin
                    push_pipe(q_h);
                    q_h = (q_h + 1) % QN; q_n--;
                end
            end
            if (restore || flush_all) pipe_n = 0;
            idle = (rob_n > 0 || pipe_n > 0 || in_take != 0) && cyc % 2000 >= 300 ? (ncm > 0 || in_take != 0 || (ds_take && |ds_v) ? 0 : idle + 1) : 0;
            if (rob_n == 0 && pipe_n == 0 && in_take == 0 && |in_v) idle++;
            if (idle > 300) begin $display("ERROR %0d: nothing moves", cyc); errors++; break; end
            if (errors > 20) break;
        end
        if (!FP && n_one < 100) begin $display("ERROR: only %0d uops went on alone", n_one); errors++; end
        if (n_uop < NCYC / 4) begin $display("ERROR: only %0d µops in %0d cycles", n_uop, cyc); errors++; end
        $display("%s: %0d cycles, %0d µops, %0d writes, %0d checkpoints, %0d restores, %0d flushes, %0d commits, %0d stalls, %0d cycles short of registers, %0d uops alone",
                 errors ? "FAIL" : "PASS", cyc, n_uop, n_wr, n_ck, n_rest, n_flush, n_cmt, n_stall, n_free, n_one);
        $finish;
    end

    // ---- the architectural fields of the µops between R1 and the bench (in
    //      order): what R1 took, so that DS's slots can be checked
    localparam int PN = 16;
    logic [4:0] p_src [PN][NS];
    logic [4:0] p_dst [PN];
    int pipe_h = 0, pipe_n = 0;
    task automatic push_pipe(int r);
        int x;
        x = (pipe_h + pipe_n) % PN;
        for (int s = 0; s < NS; s++) p_src[x][s] = q_src[r][s];
        p_dst[x] = q_dst[r];
        pipe_n++;
    endtask
    logic [4:0] dut_src [W][NS];
    logic [4:0] dut_arch [W];
endmodule
