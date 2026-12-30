`timescale 1ns/1ps
//---------------------------------------------------------------------------
// tb_M4_ROB : M4_ROB against a model kept apart (Verilator, random)
//
// The bench plays dispatch (random groups, checkpoints in renaming's ring
// order while ck_ok; one is free again once its branch is done as predicted
// and all the older ones are, up to 2 a cycle), the units (each µop done after a random delay on a
// random port, branches on ports 0 .. NBR-1, some mispredicted, some with an
// exception; a non-speculative µop only once head_ns names it), interrupts
// and single steps. In the cycle a restore or flush is out it also sends a
// flushed group (to be ignored) and late completions of flushed µops,
// mispredicted ones too.
//
// Each cycle the model decides what the ROB must do with the same inputs
// (commit, trap, interrupt, the oldest misprediction) and the outputs of
// the next cycle are compared with it: commits and their payload, rel_n,
// loads / stores, restore and its fields, flush / trap, the head, rob_ok,
// ck_ok; disp_rob in every cycle. A watchdog fails if nothing commits for
// 300 cycles with µops in the ROB.
//---------------------------------------------------------------------------
module tb_M4_ROB;
    parameter  int NCK = 8;                      // (the core: 16)
    localparam int VA = 39, W = 3, NROB = 64, RW = 6, TAGW = 7, CW = $clog2(NCK), NCMP = 5, NBR = 3, FW = 5;
    localparam int NCYC = 200000;

    logic clk = 0, rst_n = 0;
    always #5 clk = ~clk;

    logic                         rob_ok;
    logic [W-1:0]                 disp_v;
    logic                         disp_take, redir;
    always @(posedge clk) if (rst_n && redir !== (restore || flush)) begin $display("redir"); $fatal; end
    logic [W-1:0][VA-1:1]         disp_pc;
    logic [W-1:0]                 disp_wr;
    logic [W-1:0][4:0]            disp_arch;
    logic [W-1:0][TAGW-1:0]       disp_new, disp_old;
    logic [W-1:0]                 disp_ld, disp_st, disp_ns, disp_vc, disp_fp;
    logic [W-1:0][1:0]            disp_ff, cmt_ff;     // (P1 S4.2: carried; here made of the new tag's bits)
    logic [W-1:0]                 cmt_fp;
    always_comb for (int k = 0; k < W; k++) begin disp_fp[k] = disp_new[k][3]; disp_ff[k] = disp_new[k][2:1]; end
    logic [W-1:0][2:0]            disp_len;
    logic [W-1:0][FW-1:0]         disp_ftq;
    logic [W-1:0]                 disp_blast, disp_ck, disp_exc;
    logic [W-1:0][4:0]            disp_cause;
    logic [W-1:0][RW-1:0]         disp_rob;
    logic [NCMP-1:0]              cmp_v, cmp_exc;
    logic [NCMP-1:0][RW-1:0]      cmp_rob;
    logic [NCMP-1:0][4:0]         cmp_cause;
    logic [NBR-1:0]               cmp_br, cmp_mp;
    logic [NBR-1:0][CW-1:0]       cmp_ck;
    logic [NBR-1:0][FW-1:0]       cmp_ftq;
    logic [NBR-1:0][VA-1:1]       cmp_tgt;
    logic [NBR-1:0][1:0]          cmp_hx;        // (here: the target's low bits)
    logic [1:0]                   restore_hx;
    always_comb for (int p = 0; p < NBR; p++) cmp_hx[p] = cmp_tgt[p][2:1];
    logic                         irq, one, stop, head_v, head_ns, head_m;
    logic [RW-1:0]                head_rob;
    logic [W-1:0]                 cmt_v, cmt_wr;
    logic [W-1:0][4:0]            cmt_arch;
    logic [W-1:0][TAGW-1:0]       cmt_new, cmt_old;
    logic [W-1:0][VA-1:1]         cmt_pc;
    logic [W-1:0]                 cmt_ck, cmt_mp;
    logic [1:0]                   cmt_ld_n, cmt_st_n, cmt_vc_n, rel_n;
    logic                         restore, flush, trap, ck_ok;
    logic [RW-1:0]                restore_rob;
    logic [CW-1:0]                restore_ck;
    logic [FW-1:0]                restore_ftq;
    logic [VA-1:1]                restore_pc, trap_pc;
    logic [4:0]                   trap_cause;

    M4_ROB #(.NCK(NCK), .CW(CW)) dut (.*);

    logic [W-1:0]           t_v, t_wr, t_ld, t_st, t_ns, t_vc, t_blast, t_ck, t_exc;
    logic [W-1:0][VA-1:1]   t_pc;
    logic [W-1:0][4:0]      t_arch, t_cause;
    logic [W-1:0][TAGW-1:0] t_new, t_old;
    logic [W-1:0][2:0]      t_len;
    logic [W-1:0][FW-1:0]   t_ftq;

    // ---- the model
    typedef struct packed {
        int             seq, idx;
        logic [VA-1:1]  pc;
        logic           wr;
        logic [4:0]     arch;
        logic [TAGW-1:0] nw, od;
        logic           ld, st, ns, vc, blast, ck;
        logic [2:0]     len;
        logic [FW-1:0]  ftq;
        logic [CW-1:0]  ckid;
        logic           done, exc, mp, ckv, issued;
        logic [4:0]     cause;
        int             due;
        logic           wmp;                     // will mispredict
        logic [VA-1:1]  tgt;
    } ent_t;
    ent_t rob [$];
    int   hidx = 0;                              // the head's index
    int   seq = 0;
    logic [CW-1:0] ck_next = '0;
    logic [CW-1:0] cko [$];                      // the checkpoints open, oldest first
    logic          ckr [NCK];                    // ... and resolved as predicted
    int            n_cko = 0;

    // stale: flushed µops whose completion may still come in the cycle the flush is out
    ent_t stale [$];

    // expected outputs of the next cycle
    logic [W-1:0]          e_cv;
    ent_t                  e_c [W];
    int                    e_rel, e_ld, e_st, e_vc;
    logic                  e_rs, e_fl, e_tr;
    int                    e_rrob;
    logic [CW-1:0]         e_rck;
    logic [FW-1:0]         e_rftq;
    logic [VA-1:1]         e_rpc, e_tpc;
    logic [4:0]            e_tcause;
    logic                  e_hv, e_hns, e_hm, e_rok, e_ckok;
    int                    e_hrob;

    int cyc = 0, n_err = 0, n_cmt = 0, n_rs = 0, n_tr = 0, n_irq = 0, n_mp = 0, n_stale = 0, n_staledisp = 0, n_ns = 0;
    int n_c3 = 0, n_multi = 0, n_ckfull = 0;
    int n_full = 0, n_ckno = 0, n_one = 0, n_exc3 = 0, last_cmt = 0;

    task automatic err(string s);
        $display("ERROR cyc %0d: %s", cyc, s); n_err++;
        if (n_err > 20) $finish;
    endtask

    function automatic int open_ck();
        return cko.size();
    endfunction

    task automatic check_out();
        if (cmt_v !== e_cv) err($sformatf("cmt_v %b, expected %b", cmt_v, e_cv));
        for (int k = 0; k < W; k++) if (e_cv[k]) begin
            if (cmt_pc[k] !== e_c[k].pc) err($sformatf("cmt_pc[%0d] %h, expected %h", k, cmt_pc[k], e_c[k].pc));
            if (cmt_fp[k] !== e_c[k].nw[3] || cmt_ff[k] !== e_c[k].nw[2:1]) err($sformatf("cmt_fp / cmt_ff[%0d]", k));
            if (cmt_wr[k] !== e_c[k].wr || cmt_arch[k] !== e_c[k].arch || cmt_new[k] !== e_c[k].nw || cmt_old[k] !== e_c[k].od)
                err($sformatf("cmt[%0d] wr / arch / new / old (seq %0d)", k, e_c[k].seq));
            if (cmt_ck[k] !== e_c[k].ckv || cmt_mp[k] !== e_c[k].mp)
                err($sformatf("cmt[%0d] ck %b mp %b, expected %b %b (seq %0d)", k, cmt_ck[k], cmt_mp[k], e_c[k].ckv, e_c[k].mp, e_c[k].seq));
        end
        if (rel_n !== 2'(e_rel)) err($sformatf("rel_n %0d, expected %0d", rel_n, e_rel));
        if (cmt_ld_n !== 2'(e_ld) || cmt_st_n !== 2'(e_st) || cmt_vc_n !== 2'(e_vc)) err("cmt_ld_n / cmt_st_n / cmt_vc_n");
        if (restore !== e_rs) err($sformatf("restore %b, expected %b", restore, e_rs));
        if (e_rs && (restore_rob !== RW'(e_rrob) || restore_ck !== e_rck || restore_ftq !== e_rftq || restore_pc !== e_rpc || restore_hx !== e_rpc[2:1]))
            err($sformatf("restore fields: rob %0d (%0d) ck %0d (%0d)", restore_rob, e_rrob, restore_ck, e_rck));
        if (flush !== e_fl) err($sformatf("flush %b, expected %b", flush, e_fl));
        if (trap !== e_tr) err($sformatf("trap %b, expected %b", trap, e_tr));
        if (e_tr && (trap_cause !== e_tcause || trap_pc !== e_tpc)) err("trap cause / pc");
        if (head_v !== e_hv) err($sformatf("head_v %b, expected %b", head_v, e_hv));
        if (e_hv && head_rob !== RW'(e_hrob)) err($sformatf("head_rob %0d, expected %0d", head_rob, e_hrob));
        if (e_hv && head_ns !== e_hns) err($sformatf("head_ns %b, expected %b", head_ns, e_hns));
        if (e_hv && head_m !== e_hm) err($sformatf("head_m %b, expected %b", head_m, e_hm));
        if (rob_ok !== e_rok) err($sformatf("rob_ok %b, expected %b (%0d in)", rob_ok, e_rok, rob.size()));
        if (ck_ok !== e_ckok) err($sformatf("ck_ok %b, expected %b (%0d open)", ck_ok, e_ckok, open_ck()));
    endtask

    initial begin
        for (int i = 0; i < NCK; i++) ckr[i] = 0;
        disp_v = '0; cmp_v = '0; cmp_mp = '0; cmp_br = '0; irq = 0; one = 0;
        e_cv = '0; e_rel = 0; e_ld = 0; e_st = 0; e_vc = 0; e_rs = 0; e_fl = 0; e_tr = 0; e_hv = 0; e_hns = 0; e_hm = 0; e_rok = 1; e_ckok = 1;
        #22 rst_n = 1;
        @(negedge clk);
        for (cyc = 1; cyc <= NCYC; cyc++) begin
            ent_t           dg [W];              // dispatched now
            int             nd, pi;
            logic [NCMP-1:0] used_p;
            int             cps [NCMP];          // the model entry (position) completed on each port, -1: stale / none
            ent_t           cpe [NCMP];
            logic           rsn;                 // a restore or flush is out: dispatch ignored
            @(negedge clk);
            check_out();
            rsn = restore || flush;

            // ---- inputs: interrupt, step
            irq = ($urandom % 1500 == 0);
            one = ($urandom % 50 == 0);
            if (irq) n_irq++;
            if (one) n_one++;

            // ---- dispatch
            disp_v = '0; disp_ck = '0; disp_exc = '0; nd = 0; disp_take = 1;
            t_v = '0; t_ck = '0; t_exc = '0;
            if (rsn || (rob_ok && $urandom % 5 != 0)) begin
                int n;
                logic ck_used;
                n = $urandom_range(0, 3);
                ck_used = 0;
                for (int k = 0; k < n; k++) begin
                    ent_t e;
                    e = '0;
                    e.pc = {$urandom, $urandom}; e.wr = $urandom % 5 != 0; e.arch = $urandom; e.nw = $urandom; e.od = $urandom;
                    e.ld = $urandom % 5 == 0; e.st = !e.ld && $urandom % 8 == 0; e.ns = $urandom % 40 == 0; e.vc = $urandom % 4 == 0;
                    e.len = ($urandom % 2) ? 3'd2 : 3'd1; e.ftq = $urandom; e.blast = $urandom % 3 == 0;
                    e.ck = !ck_used && ck_ok && $urandom % 5 == 0;
                    if (e.ck) begin ck_used = 1; e.ckid = ck_next; end
                    if (!e.ck && !ck_ok && $urandom % 5 == 0) n_ckno++;
                    e.exc = $urandom % 300 == 0; e.cause = $urandom;
                    e.done = e.exc; e.ckv = e.ck;
                    e.wmp = e.ck && $urandom % ((rob.size() + k >= NROB - 6) ? 2 : 6) == 0;   // (more often near full: restores that leave it near full) e.tgt = {$urandom, $urandom};
                    e.due = cyc + 1 + $urandom_range(0, 12) + (($urandom % 20 == 0) ? 40 : 0);
                    // (whole vectors: Verilator 5.020 missed element writes of wide vectors from a timed process)
                    t_v[k] = 1; t_pc[k] = e.pc; t_wr[k] = e.wr; t_arch[k] = e.arch; t_new[k] = e.nw;
                    t_old[k] = e.od; t_ld[k] = e.ld; t_st[k] = e.st; t_ns[k] = e.ns; t_vc[k] = e.vc; t_len[k] = e.len;
                    t_ftq[k] = e.ftq; t_blast[k] = e.blast; t_ck[k] = e.ck; t_exc[k] = e.exc; t_cause[k] = e.cause;
                    disp_v = t_v; disp_pc = t_pc; disp_wr = t_wr; disp_arch = t_arch; disp_new = t_new; disp_old = t_old;
                    disp_ld = t_ld; disp_st = t_st; disp_ns = t_ns; disp_vc = t_vc; disp_len = t_len; disp_ftq = t_ftq; disp_blast = t_blast;
                    disp_ck = t_ck; disp_exc = t_exc; disp_cause = t_cause;
                    if (!rsn) begin
                        if (disp_rob[k] !== RW'((hidx + rob.size() + k) % NROB))
                            err($sformatf("disp_rob[%0d] %0d, expected %0d", k, disp_rob[k], (hidx + rob.size() + k) % NROB));
                        e.idx = (hidx + rob.size() + k) % NROB;
                        e.seq = seq++;
                        if (e.ck) ck_next = ck_next + 1'b1;
                        dg[nd++] = e;
                    end
                end
                if (rsn && n > 0) n_staledisp++;
            end else begin
                if (!rob_ok) n_full++;
                // a group that waits: offered, not taken
                disp_take = 0;
                disp_v = W'((1 << $urandom_range(0, 3)) - 1);
                for (int k = 0; k < W; k++) begin
                    disp_pc[k] = {$urandom, $urandom}; disp_arch[k] = $urandom; disp_new[k] = $urandom; disp_old[k] = $urandom;
                    disp_ftq[k] = $urandom; disp_cause[k] = $urandom;
                end
                disp_wr = $urandom; disp_ld = $urandom; disp_st = $urandom; disp_ns = $urandom; disp_vc = $urandom; disp_blast = $urandom;
                disp_exc = $urandom; disp_ck = W'(1 << $urandom_range(0, 2)) & disp_v;
            end

            // ---- completions: due µops of the ROB, on random ports
            cmp_v = '0; cmp_exc = '0; cmp_mp = '0; cmp_br = '0; used_p = '0;
            for (int p = 0; p < NCMP; p++) cps[p] = -1;
            foreach (rob[i]) begin
                ent_t e;
                e = rob[i];
                if (!e.issued && !e.done && e.due <= cyc && (!e.ns || (head_v && head_ns && head_rob == RW'(e.idx) && i == 0))) begin
                    int p;
                    p = e.ck ? $urandom_range(0, NBR - 1) : $urandom_range(0, NCMP - 1);
                    if (!used_p[p] && $urandom % 4 != 0) begin
                        used_p[p] = 1; cps[p] = i;
                        cmp_v[p] = 1; cmp_rob[p] = RW'(e.idx);
                        cmp_exc[p] = !e.wmp && $urandom % 400 == 0; cmp_cause[p] = $urandom;
                        if (p < NBR) begin
                            cmp_br[p] = e.ck; cmp_mp[p] = e.wmp; cmp_ck[p] = e.ckid; cmp_ftq[p] = e.ftq; cmp_tgt[p] = e.tgt;
                        end
                        if (e.ns) n_ns++;
                    end
                end
            end
            // late completions of flushed µops, in the cycle the flush is out
            if (rsn) begin
                foreach (stale[j]) begin
                    int p;
                    p = $urandom_range(0, NBR - 1);
                    if (!used_p[p] && $urandom % 2 == 0) begin
                        used_p[p] = 1; cmp_v[p] = 1; cmp_rob[p] = RW'(stale[j].idx); cmp_exc[p] = $urandom % 4 == 0;
                        cmp_cause[p] = $urandom; cmp_mp[p] = $urandom % 2; cmp_br[p] = stale[j].ck; cmp_ck[p] = stale[j].ck ? stale[j].ckid : $urandom; cmp_ftq[p] = $urandom;
                        cmp_tgt[p] = {$urandom, $urandom};
                        n_stale++;
                    end
                end
            end
            stale = {};
            for (int p = 0; p < NCMP; p++) if (cps[p] >= 0) cpe[p] = rob[cps[p]];

            // ---- the model's decision for this cycle
            begin
                logic [W-1:0] c;
                logic         trp;
                int           nc, win;
                c = '0;
                for (int k = 0; k < W; k++) begin
                    logic prev;
                    prev = (k == 0) ? !irq : (c[k-1] && !one);
                    c[k] = prev && k < rob.size() && rob[k].done && !rob[k].exc;
                end
                nc = int'(c[0]) + int'(c[1]) + int'(c[2]);
                trp = rob.size() > 0 && rob[0].done && rob[0].exc;
                // the oldest mispredicted one, among the ROB's
                win = -1;
                begin int nm = 0; for (int p = 0; p < NBR; p++) if (cps[p] >= 0 && cmp_mp[p]) nm++; if (nm > 1) n_multi++; end
                for (int p = 0; p < NBR; p++) if (cps[p] >= 0 && cmp_mp[p] && (win < 0 || cps[p] < cps[win])) win = p;
                // expected outputs
                e_cv = c; e_rel = 0; e_ld = 0; e_st = 0; e_vc = 0;
                for (int k = 0; k < W; k++) if (c[k]) begin
                    e_c[k] = rob[k];
                    if (rob[k].blast || rob[k].mp) e_rel++;
                    if (rob[k].ld) e_ld++;
                    if (rob[k].st) e_st++;
                    if (rob[k].vc) e_vc++;
                end
                e_fl = trp || irq;
                e_tr = trp && !irq;
                if (trp) begin e_tcause = rob[0].cause; e_tpc = rob[0].pc; end
                e_rs = win >= 0 && !trp && !irq;
                if (trp) n_tr++;
                if (e_rs) begin
                    e_rrob = cmp_rob[win]; e_rck = cmp_ck[win]; e_rftq = cmp_ftq[win]; e_rpc = cmp_tgt[win];
                    n_rs++;
                end
                if (nc > 0) begin n_cmt += nc; last_cmt = cyc; end
                if (nc == 3) n_c3++;
                if (!ck_ok) n_ckfull++;
                if (c == '0 && one) ;
                // ---- the checkpoints: the resolved ones at the head freed (2 a cycle), then this cycle's
                for (int k = 0; k < 2; k++) if (cko.size() > 0 && ckr[cko[0]]) begin
                    void'(cko.pop_front()); n_cko++;
                end else break;
                for (int p = 0; p < NBR; p++) if (cps[p] >= 0 && cmp_br[p] && !cmp_mp[p]) ckr[cmp_ck[p]] = 1;
                if (trp || irq) cko = {};
                else if (e_rs) begin
                    while (cko.size() > 0 && cko[$] != cmp_ck[win]) void'(cko.pop_back());
                    if (cko.size() == 0) err("the model: the restoring checkpoint not open");
                    void'(cko.pop_back());
                end else for (int k = 0; k < nd; k++) if (dg[k].ck) begin cko.push_back(dg[k].ckid); ckr[dg[k].ckid] = 0; end
                // ---- the model's next state
                if (trp || irq) begin
                    foreach (rob[i]) stale.push_back(rob[i]);
                    rob = {};
                    ck_next = '0;
                end else begin
                    int bpos;
                    bpos = (e_rs) ? cps[win] : -1;
                    // completions (before the commits shift positions)
                    for (int p = 0; p < NCMP; p++) if (cps[p] >= 0) begin
                        rob[cps[p]].done = 1;
                        if (cmp_exc[p]) begin rob[cps[p]].exc = 1; rob[cps[p]].cause = cmp_cause[p]; n_exc3++; end
                    end
                    if (e_rs) begin
                        rob[bpos].mp = 1; rob[bpos].ckv = 0; rob[bpos].wmp = 0;
                        for (int i = rob.size() - 1; i > bpos; i--) begin stale.push_back(rob[i]); rob.delete(i); end
                        ck_next = cmp_ck[win];
                        n_mp++;
                    end else begin
                        for (int k = 0; k < nd; k++) rob.push_back(dg[k]);
                    end
                    for (int k = 0; k < nc; k++) void'(rob.pop_front());
                    hidx = (hidx + nc) % NROB;
                end
                // the next cycle's head, room, checkpoints
                e_hv = rob.size() > 0;
                e_hrob = hidx;
                e_hns = e_hv && rob[0].ns;
                e_hm  = e_hv && (rob[0].ld || rob[0].st);
                e_rok = NROB - rob.size() >= W;
                e_ckok = open_ck() + 3 <= NCK;
            end
            // mispredicted branches whose completion was taken without a restore: never again
            foreach (rob[i]) if (rob[i].done) rob[i].issued = 1;
            if (rob.size() > 0 && cyc - last_cmt > 300) begin err("nothing committed for 300 cycles"); last_cmt = cyc; end
        end
        $display("%0d commits, %0d restores, %0d traps, %0d interrupts, %0d steps, %0d late completions, %0d flushed groups, %0d non-speculative, %0d full, %0d cycles without a checkpoint, %0d exceptions at completion, %0d cycles of 3 commits, %0d cycles of 2+ mispredictions, %0d cycles with ck_ok low, %0d checkpoints freed",
                 n_cmt, n_rs, n_tr, n_irq, n_one, n_stale, n_staledisp, n_ns, n_full, n_ckno, n_exc3, n_c3, n_multi, n_ckfull, n_cko);
        if (n_err == 0) $display("PASS"); else $display("FAIL (%0d errors)", n_err);
        $finish;
    end
endmodule
