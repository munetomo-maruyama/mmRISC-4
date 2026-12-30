`timescale 1ns/1ps
//---------------------------------------------------------------------------
// M4_ROB : mmRISC-4's reorder buffer, 64 µops, 3 in and 3 committed a cycle
//          (P1 step S1; Plan/P1_J.md 2, Doc/TARGET_SPEC_J.md 4.2; after
//          mmRISC-3's OOO_ROB)
//
//   payload  what commit needs and nothing changes after dispatch: pc, the
//            architectural destination with its new and old physical
//            registers, load / store / non-speculative, length, FTQ block
//            and whether the µop is its block's last. In LUT RAM, 4 banks by
//            the index modulo 4: a dispatch's 3 entries and the commit's are
//            consecutive, so a bank has one write and one read a cycle.
//            The 4 banks read head .. head + 3 (the 4th for the next head)
//   status   done, exception and cause, mispredicted (mp), holds a
//            checkpoint (ckv): flip-flops, written by the NCMP completion
//            ports
//
// Every output to the rest of the core is a register (the 115 MHz rule:
// no path from one block's logic through the ROB into another's):
//
//   commit   from the head, up to 3 µops done without an exception, in
//            order; decided in a cycle, given out (cmt_*) the next. rel_n:
//            FTQ blocks finished (the µop is its block's last, or a
//            mispredicted branch, whose younger part of the block is gone)
//   restore  of the mispredicted branches reported in a cycle (ports
//            0 .. NBR-1, with their checkpoint, FTQ block and target) the
//            oldest one in the ROB; at the edge the tail is cut to just
//            after it, and restore_* go out. A misprediction of an entry no
//            longer in the ROB is ignored
//   trap     an exception at the head: at the edge the ROB empties, and
//            trap / flush go out (flush_all for the core). irq takes an
//            interrupt before the head the same way (nothing commits).
//            Order: trap, irq, then restore
//
// In the cycle restore or flush is out the dispatch group is a flushed one
// (renaming drops it at that edge): it is not written. Completions of
// flushed µops may come until then (the units drop theirs on restore /
// flush): they hit entries outside the ROB, cleared when given out again.
//
// Checkpoints: renaming gives ids in a ring; the ROB counts the open ones:
// + one dispatched, - those resolved as predicted, from the oldest on, up to 2
// a cycle (ckd: a bit an id; P1 S2.4. Until then - one committed: 8 checkpoints
// held the window to some 30 uops), and on a restore those older than the branch's
// (its own id is given out again); a flush resets (renaming starts at 0 again).
// ck_ok (to renaming): room for the one taken now and the 2 that may be in R2 / DS.
//
// Timing (8.7 ns): head + k, tail + k and head + n - 1 are registers; "in
// the ROB" and "older" are compares of indices and laps, not subtractions;
// what follows the late decisions (commits nc, checkpoints freed nck,
// the restore's port) is computed for each value beside them and chosen
// last. The restoring branch's status is set without the trap / irq term
// (the ROB empties then anyway).
//
// head_ns: the head is a non-speculative µop (CSR, AMO, system: run at the
// head only). It says nothing of done: once issued the µop is gone from its
// queue.
//---------------------------------------------------------------------------
module M4_ROB #(
    parameter int VA   = 39,
    parameter int W    = 3,                      // dispatched and committed a cycle
    parameter int NROB = 64,                     // a power of 2
    parameter int RW   = $clog2(NROB),
    parameter int TAGW = 7,
    parameter int NCK  = 8,
    parameter int CW   = $clog2(NCK),
    parameter int NCMP = 5,                      // completion ports
    parameter int NBR  = 3,                      // ports 0 .. NBR-1 resolve branches
    parameter int FW   = 5                       // FTQ index
)(
    input  logic                         clk,
    input  logic                         rst_n,

    // ---- dispatch (a prefix of the slots)
    output logic                         rob_ok,     // 3 entries free
    input  logic [W-1:0]                 disp_v,
    input  logic                         disp_take,  // the group is dispatched (late); without it nothing counts
    input  logic [W-1:0][VA-1:1]         disp_pc,
    input  logic [W-1:0]                 disp_wr,
    input  logic [W-1:0][4:0]            disp_arch,
    input  logic [W-1:0][TAGW-1:0]       disp_new,
    input  logic [W-1:0][TAGW-1:0]       disp_old,
    input  logic [W-1:0]                 disp_ld,
    input  logic [W-1:0]                 disp_st,
    input  logic [W-1:0]                 disp_ns,
    input  logic [W-1:0]                 disp_fp,    // P1 S4.2: disp_arch is an FP register
    input  logic [W-1:0][1:0]            disp_ff,    // ... it gives FP flags: {M4_FMSC's, M4_FMA's}
    input  logic [W-1:0]                 disp_vc,    // P2 V1.3: it is in M4_VFE's queue
    input  logic [W-1:0][2:0]            disp_len,   // halfwords (1 .. 4)
    input  logic [W-1:0][FW-1:0]         disp_ftq,
    input  logic [W-1:0]                 disp_blast, // the block's last µop
    input  logic [W-1:0]                 disp_ck,    // holds a checkpoint
    input  logic [W-1:0]                 disp_exc,   // an exception known at decode (traps at the head)
    input  logic [W-1:0][4:0]            disp_cause,
    output logic [W-1:0][RW-1:0]         disp_rob,

    // ---- completion
    input  logic [NCMP-1:0]              cmp_v,
    input  logic [NCMP-1:0][RW-1:0]      cmp_rob,
    input  logic [NCMP-1:0]              cmp_exc,
    input  logic [NCMP-1:0][4:0]         cmp_cause,
    input  logic [NBR-1:0]               cmp_br,     // a µop with a checkpoint (with cmp_v)
    input  logic [NBR-1:0]               cmp_mp,     // a mispredicted branch (with cmp_v)
    input  logic [NBR-1:0][CW-1:0]       cmp_ck,
    input  logic [NBR-1:0][FW-1:0]       cmp_ftq,
    input  logic [NBR-1:0][VA-1:1]       cmp_tgt,
    input  logic [NBR-1:0][1:0]          cmp_hx,     // how the history goes on after it (M4_CORE's; only passed on)

    // ---- the head
    input  logic                         irq,        // take an interrupt before the head now
    input  logic                         one,        // commit the head alone (a step), or trap; then
    output logic                         stop,       //   nothing more: the core takes the next head as an interrupt (a register)
    output logic                         head_v,
    output logic [RW-1:0]                head_rob,
    output logic                         head_ns,
    output logic                         head_m,     // a load or a store (for the PMU)

    // ---- commit (registered)
    output logic [W-1:0]                 cmt_v,
    output logic [W-1:0]                 cmt_wr,
    output logic [W-1:0]                 cmt_fp,
    output logic [W-1:0][1:0]            cmt_ff,
    output logic [W-1:0][4:0]            cmt_arch,
    output logic [W-1:0][TAGW-1:0]       cmt_new,
    output logic [W-1:0][TAGW-1:0]       cmt_old,
    output logic [W-1:0][VA-1:1]         cmt_pc,
    output logic [W-1:0]                 cmt_ck,     // with its checkpoint (a branch or jalr predicted right)
    output logic [W-1:0]                 cmt_mp,     // the restoring branch (mispredicted)
    output logic [1:0]                   cmt_ld_n,
    output logic [1:0]                   cmt_st_n,
    output logic [1:0]                   cmt_vc_n,
    output logic [1:0]                   rel_n,      // FTQ blocks finished

    // ---- recovery (registered)
    output logic                         restore,
    output logic [RW-1:0]                restore_rob,
    output logic [CW-1:0]                restore_ck,
    output logic [FW-1:0]                restore_ftq,
    output logic [VA-1:1]                restore_pc,
    output logic [1:0]                   restore_hx,
    output logic                         redir,      // restore or flush, a register of its own (for fetch)
    output logic                         flush,      // flush_all: a trap or an interrupt
    output logic                         trap,
    output logic [4:0]                   trap_cause,
    output logic [VA-1:1]                trap_pc,    // the head's (an interrupt's too)
    output logic                         ck_ok
);
    localparam int NB = 4, HB = NROB / NB, HW = $clog2(HB);
    typedef logic [RW:0] ptr_t;                  // {lap, index}

    ptr_t head, tail;

    //-----------------------------------------------------------------------
    // payload
    //-----------------------------------------------------------------------
    typedef struct packed {
        logic [VA-1:1]   pc;
        logic            wr, fp;
        logic [1:0]      ff;
        logic [4:0]      arch;
        logic [TAGW-1:0] nw, od;
        logic            ld, st, ns, vc;
        logic [2:0]      len;
        logic [FW-1:0]   ftq;
        logic            blast;
    } pay_t;

    logic [W-1:0] dv;                            // written now
    logic         dt;
    assign dt = disp_take & ~(restore | flush);
    assign dv = disp_v & {W{dt}};
    // the payload's and the status' enables: without the decision, by the room alone (the entries at
    // tail are free then; the group writes them again in its last cycle).
    // Not after a restore: rob_ok is the new tail's then, ti still the old one's
    logic [W-1:0] dw;
    assign dw = disp_v & {W{rob_ok & ~(restore | flush)}};

    // tail + k, head + k (registers: no adder before the status muxes) and the count
    logic [NB-1:0][RW-1:0] ti, hi;
    logic [RW:0]           used;
    always_comb for (int k = 0; k < W; k++) disp_rob[k] = ti[k];

    pay_t [NB-1:0] hp;                           // the payloads of head .. head + 3
    pay_t [NB-1:0] bq;                           // bank b's read
    logic [NB-1:0]           bwe;                // bank b's write: the slot whose entry falls in it
    logic [NB-1:0][HW-1:0]   bwa, bra;
    pay_t [NB-1:0]           bwd;
    always_comb begin
        for (int b = 0; b < NB; b++) begin
            logic [1:0] o;
            bwe[b] = 1'b0; bwa[b] = '0; bwd[b] = '0;
            for (int k = 0; k < W; k++)
                if (ti[k][1:0] == 2'(b)) begin bwe[b] = dw[k]; bwa[b] = ti[k][RW-1:2]; bwd[b] = {disp_pc[k], disp_wr[k], disp_fp[k], disp_ff[k], disp_arch[k], disp_new[k], disp_old[k], disp_ld[k], disp_st[k],
                                                                    disp_ns[k], disp_vc[k], disp_len[k], disp_ftq[k], disp_blast[k]}; end
            o      = 2'(b) - head[1:0];          // this bank holds head + o
            bra[b] = hi[o][RW-1:2];
        end
    end
    for (genvar b = 0; b < NB; b++) begin : g_bank
        // (a flat vector: Vivado split an array of the struct into its fields and made flip-flops)
        (* ram_style = "distributed" *) logic [$bits(pay_t)-1:0] mem [HB];
        always_ff @(posedge clk) if (bwe[b]) mem[bwa[b]] <= bwd[b];
        assign bq[b] = pay_t'(mem[bra[b]]);
    end
    always_comb for (int k = 0; k < NB; k++) hp[k] = bq[2'(head[1:0] + 2'(k))];

    //-----------------------------------------------------------------------
    // status
    //-----------------------------------------------------------------------
    logic [NROB-1:0] done, exc, mp, ckv;
    logic [4:0]      cause [NROB];

    // in the ROB: an entry whose distance from the head is below the count

    //-----------------------------------------------------------------------
    // commit
    //-----------------------------------------------------------------------
    logic [W-1:0] has, c;
    logic [1:0]   nc;
    logic         trp;                           // an exception at the head
    always_comb begin
        for (int k = 0; k < W; k++) has[k] = (RW+1)'(k) < used;
        for (int k = 0; k < W; k++)
            c[k] = (k == 0 ? !irq : c[k-1] && !one) && has[k] && done[hi[k]] && !exc[hi[k]];
        nc  = c[2] ? 2'd3 : c[1] ? 2'd2 : c[0] ? 2'd1 : 2'd0;   // c is a prefix
        trp = has[0] && exc[hi[0]];             // (an exception at completion comes with done)
    end

    //-----------------------------------------------------------------------
    // restore: the oldest mispredicted branch reported now that is in the ROB
    //-----------------------------------------------------------------------
    // No subtraction: an index is on the head's lap if at or above the
    // head; in the ROB if [head, tail) holds it (the laps equal) or it is
    // outside [tail, head) (the laps differ); of two, the one on the head's
    // lap is older, or the lower if both are on the same lap
    logic [NBR-1:0]           bm, bw;
    logic [NBR-1:0]           win;
    always_comb begin
        for (int p = 0; p < NBR; p++) begin
            logic lt;
            bw[p] = cmp_rob[p] >= head[RW-1:0];
            lt    = cmp_rob[p] <  tail[RW-1:0];
            bm[p] = cmp_v[p] && cmp_mp[p] && ((head[RW] == tail[RW]) ? (bw[p] && lt) : (bw[p] || lt));
        end
        for (int p = 0; p < NBR; p++) begin
            win[p] = bm[p];
            for (int q = 0; q < NBR; q++)
                if (q != p && bm[q] && ((bw[q] != bw[p]) ? bw[q] : (cmp_rob[q] < cmp_rob[p] || (cmp_rob[q] == cmp_rob[p] && q < p))))
                    win[p] = 1'b0;
        end
    end
    logic rs;                                    // a restore at this edge
    assign rs = |bm && !trp && !irq;

    //-----------------------------------------------------------------------
    // pointers, checkpoints, registered outputs
    //-----------------------------------------------------------------------
    // The arithmetic is done beside the late decisions (the commit count nc,
    // the checkpoints freed nck, the restore's port): a candidate for
    // each, chosen last
    logic [W-1:0]  cck;                          // committed with a checkpoint (a branch, for the training)
    logic [1:0]    nck, nd;
    logic [NCK-1:0] ckd, ckd_n;                  // resolved as predicted, by id
    logic [CW-1:0] ck_head;
    logic [CW:0]   ck_open;
    logic [RW:0]   rr_x;                         // the restoring branch as a pointer
    ptr_t          head_n, tail_n;
    logic [NB-1:0][RW-1:0] hi_n, ti_n;
    logic [3:0][RW-1:0]    hb, hb_n;             // head + n - 1 (registers)
    logic [RW:0]   used_n;
    logic          ok_n, ckok_n;                 // rob_ok, ck_ok next
    logic [CW-1:0] ck_head_n;
    logic [CW:0]   ck_open_n;
    always_comb begin
        ptr_t [6:0]        hm;                   // head + m
        logic [6:0][RW-1:0] hx;                  // head + m - 1
        ptr_t [5:0]        tm;                   // tail + m
        // (each for nothing dispatched and for the group, the decision dt choosing last)
        logic [1:0][3:0][RW:0] un;               // used + dispatched - nc, per nc
        logic [1:0][3:0]   uo;                   // its rob_ok
        logic [NBR-1:0][RW:0]  ub [4];           // after a restore at port p, per nc
        logic [NBR-1:0]        bo [4];           // its rob_ok
        logic [NBR-1:0][RW:0]  bp;               // port p's branch as a pointer
        logic [1:0][3:0][CW:0] cn;               // ck_open + dispatched - nck, per nck
        logic [NBR-1:0][3:0][CW-1:0] cx;         // after a restore at port p: open, per nck
        logic [3:0][CW-1:0] ch;                  // ck_head + nck, per nck
        nd  = 2'(disp_v[0]) + 2'(disp_v[1]) + 2'(disp_v[2]);
        for (int k = 0; k < W; k++) cck[k] = c[k] && ckv[hi[k]];
        nck = (ck_open != '0 && ckd[ck_head]) ? ((ck_open >= (CW+1)'(2) && ckd[ck_head + CW'(1)]) ? 2'd2 : 2'd1) : 2'd0;
        // set by its completion; cleared when the id is given out (a branch that was flushed may
        // still complete: its id is not open, or not yet given out again)
        ckd_n = ckd;
        for (int p = 0; p < NBR; p++) if (cmp_v[p] && cmp_br[p] && !cmp_mp[p]) ckd_n[cmp_ck[p]] = 1'b1;
        if (|(dv & disp_ck)) ckd_n[ck_head + ck_open[CW-1:0]] = 1'b0;
        for (int m = 0; m < 7; m++) hm[m] = head + (RW+1)'(m);
        for (int m = 0; m < 7; m++) hx[m] = head[RW-1:0] + RW'(m) - RW'(1);
        for (int m = 0; m < 6; m++) tm[m] = tail + (RW+1)'(m);
        for (int n = 0; n < 4; n++) begin
            un[0][n] = used - (RW+1)'(n);
            un[1][n] = used + (RW+1)'(nd) - (RW+1)'(n);
            for (int t = 0; t < 2; t++) uo[t][n] = un[t][n] <= (RW+1)'(NROB - W);
        end
        for (int p = 0; p < NBR; p++) begin
            bp[p] = {(cmp_rob[p] >= head[RW-1:0]) ? head[RW] : ~head[RW], cmp_rob[p]};
            // the branch stays and nc commit: at least 1 left (the branch was not done), so 0 means 64
            for (int n = 0; n < 4; n++) begin
                logic [RW-1:0] e;
                e        = cmp_rob[p] - hb[n];
                ub[n][p] = {e == '0, e};
                bo[n][p] = ub[n][p] <= (RW+1)'(NROB - W);
            end
            for (int n = 0; n < 4; n++) cx[p][n] = cmp_ck[p] - ck_head - CW'(n);
        end
        for (int n = 0; n < 4; n++) begin
            cn[0][n] = ck_open - (CW+1)'(n);
            cn[1][n] = ck_open + (CW+1)'(|(disp_v & disp_ck)) - (CW+1)'(n);
        end

        head_n    = hm[nc];
        for (int n = 0; n < 4; n++) ch[n] = ck_head + CW'(n);
        ck_head_n = ch[nck];
        for (int k = 0; k < NB; k++) hi_n[k] = hm[2'(nc) + 3'(k)][RW-1:0];
        for (int n = 0; n < 4; n++) hb_n[n] = hx[2'(nc) + 3'(n)];
        // (after a restore or flush, dispatch waits a cycle, which sets ti from the new tail)
        for (int k = 0; k < NB; k++) ti_n[k] = dt ? tm[3'(nd) + 3'(k)][RW-1:0] : tm[k][RW-1:0];
        rr_x = '0;
        for (int p = 0; p < NBR; p++) if (win[p]) rr_x = bp[p];
        if (trp || irq) begin
            tail_n = head; used_n = '0; ck_open_n = '0; ck_head_n = '0;
            ok_n = 1'b1; ckok_n = 1'b1;
        end else if (rs) begin
            // just after the branch, on the head's lap or the next
            tail_n = rr_x + (RW+1)'(1);
            used_n = '0; ckok_n = 1'b0; ck_open_n = '0; ok_n = 1'b0;
            for (int p = 0; p < NBR; p++) if (win[p]) begin
                used_n    = ub[nc][p];
                ok_n      = bo[nc][p];
                ckok_n    = cx[p][nck] <= CW'(NCK - 3);
                ck_open_n = (CW+1)'(cx[p][nck]);
            end
        end else begin
            tail_n    = dt ? tm[nd] : tail;
            used_n    = un[dt][nc];
            ok_n      = uo[dt][nc];
            ck_open_n = cn[dt][nck];
            ckok_n    = cn[dt][nck] <= (CW+1)'(NCK - 3);
        end
    end

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            head <= '0; tail <= '0; ck_head <= '0; ck_open <= '0; ckd <= '0; used <= '0;
            for (int k = 0; k < NB; k++) begin hi[k] <= RW'(k); ti[k] <= RW'(k); hb[k] <= RW'(k) - RW'(1); end
            rob_ok <= 1'b0; ck_ok <= 1'b0; head_v <= 1'b0; head_ns <= 1'b0; head_m <= 1'b0; head_rob <= '0;
            cmt_v <= '0; cmt_ck <= '0; cmt_mp <= '0; rel_n <= '0; cmt_ld_n <= '0; cmt_st_n <= '0; cmt_vc_n <= '0;
            restore <= 1'b0; flush <= 1'b0; trap <= 1'b0; redir <= 1'b0; stop <= 1'b0;
        end else begin
            head    <= head_n;                   // (nothing commits in a trap or interrupt)
            tail    <= tail_n;
            hi      <= hi_n;
            hb      <= hb_n;
            ti      <= ti_n;
            used    <= used_n;
            ck_head <= ck_head_n;
            ck_open <= ck_open_n;
            ckd     <= ckd_n;
            rob_ok  <= ok_n;
            ck_ok   <= ckok_n;
            // the next head
            head_rob <= head_n[RW-1:0];
            head_v   <= used_n != '0;
            // (all committed: the new head is dispatched now, not yet in the RAM)
            head_ns  <= used_n != '0 && !(trp || irq)
                     && (((RW+1)'(nc) == used) ? disp_ns[0] : hp[nc].ns);
            head_m   <= ((RW+1)'(nc) == used) ? disp_ld[0] || disp_st[0] : hp[nc].ld || hp[nc].st;
            // commit
            cmt_v    <= c;
            cmt_ck   <= cck;
            for (int k = 0; k < W; k++) cmt_mp[k] <= c[k] && mp[hi[k]];
            rel_n    <= 2'(c[0] && (hp[0].blast || mp[hi[0]])) + 2'(c[1] && (hp[1].blast || mp[hi[1]]))
                      + 2'(c[2] && (hp[2].blast || mp[hi[2]]));
            cmt_ld_n <= 2'(c[0] && hp[0].ld) + 2'(c[1] && hp[1].ld) + 2'(c[2] && hp[2].ld);
            cmt_st_n <= 2'(c[0] && hp[0].st) + 2'(c[1] && hp[1].st) + 2'(c[2] && hp[2].st);
            cmt_vc_n <= 2'(c[0] && hp[0].vc) + 2'(c[1] && hp[1].vc) + 2'(c[2] && hp[2].vc);
            // recovery
            restore <= rs;
            redir   <= rs || trp || irq;
            flush   <= trp || irq;
            trap    <= trp && !irq;
            stop    <= one && (stop || c[0] || trp);
        end
    end
    always_ff @(posedge clk) begin
        for (int k = 0; k < W; k++) begin
            cmt_wr[k]   <= hp[k].wr;
            cmt_fp[k]   <= hp[k].fp;
            cmt_ff[k]   <= hp[k].ff;
            cmt_arch[k] <= hp[k].arch;
            cmt_new[k]  <= hp[k].nw;
            cmt_old[k]  <= hp[k].od;
            cmt_pc[k]   <= hp[k].pc;
        end
        for (int p = 0; p < NBR; p++) if (win[p]) begin
            restore_rob <= cmp_rob[p]; restore_ck <= cmp_ck[p]; restore_ftq <= cmp_ftq[p]; restore_pc <= cmp_tgt[p]; restore_hx <= cmp_hx[p];
        end
        trap_cause <= cause[hi[0]];
        trap_pc    <= hp[0].pc;
    end

    //-----------------------------------------------------------------------
    // status writes: given out cleared, completions set
    //-----------------------------------------------------------------------
    for (genvar i = 0; i < NROB; i++) begin : g_ent
        logic         nw;
        logic [1:0]   sl;                        // the slot that writes it
        always_comb begin
            nw = 1'b0; sl = '0;
            for (int k = 0; k < W; k++)
                if (dw[k] && ti[k] == RW'(i)) begin nw = 1'b1; sl = 2'(k); end
        end
        always_ff @(posedge clk) begin
            if (nw) begin
                done[i]  <= 1'b0;                 // (an exception at decode needs no done: exc alone traps)
                exc[i]   <= disp_exc[sl];
                cause[i] <= disp_cause[sl];
                mp[i]    <= 1'b0;
                ckv[i]   <= disp_ck[sl];
            end else begin
                for (int p = 0; p < NCMP; p++)
                    if (cmp_v[p] && cmp_rob[p] == RW'(i)) begin
                        done[i] <= 1'b1;
                        if (cmp_exc[p]) begin exc[i] <= 1'b1; cause[i] <= cmp_cause[p]; end
                    end
                // the restoring branch: its block ends with it, its checkpoint is free
                // (without rs: in a trap or interrupt the ROB empties, and the
                // status is set again at dispatch)
                for (int p = 0; p < NBR; p++)
                    if (win[p] && cmp_rob[p] == RW'(i)) begin mp[i] <= 1'b1; ckv[i] <= 1'b0; end
            end
        end
    end

    // synthesis translate_off
    always @(posedge clk) if (rst_n) begin
        if (|dv && (RW+1)'(NROB) - used < (RW+1)'(2'(dv[0]) + 2'(dv[1]) + 2'(dv[2])))
            $error("M4_ROB: dispatch into a full ROB");
        if (ck_open > (CW+1)'(NCK)) $error("M4_ROB: more than NCK checkpoints open");
    end
    // synthesis translate_on
endmodule
