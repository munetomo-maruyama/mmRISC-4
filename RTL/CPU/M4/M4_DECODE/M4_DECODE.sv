`timescale 1ns/1ps
//---------------------------------------------------------------------------
// M4_DECODE : mmRISC-4's fetch queue and decode, 3 instructions a cycle
//             (P1 step S1; Plan/P1_J.md 2, Doc/TARGET_SPEC_J.md 4.3 D1 D2)
//
//   FTQ  NF blocks (32) in a ring, written from M4_FETCH's out_* (the cycle
//        after F4). An entry lives from fetch to the commit of its last
//        instruction (rel_n): the block's instructions packed in order
//        (k = 0 .. n-1: word, first parcel, parcel number, rare (decoded in
//        slot 0 only, OOO_RARE's rule), ck (a branch or a jalr: takes a
//        checkpoint)). RVC instructions are expanded here (CORE_DECOMP a
//        parcel, from M4_FETCH's registers: beside every loop). The block's
//        pc, taken and next pc stay for the branch unit (rq_*); the history it
//        was predicted with for the training (tq_*, read after commit: the
//        core holds rel_n back for it); the same and the RAS before it for a
//        restore at one of its branches (rs_*, at rd_ftq). A 32-bit instruction across two
//        blocks belongs to the second: its word is {parcel 0, the first
//        block's parcel 7}, its pc the first block's parcel 7 (hbase). A
//        block with no instruction of its own (only such a first half) is
//        not written
//   D1   from the two oldest undecoded blocks (dh, dh + 1: the window, in
//        registers as counts left) the next 3 instructions, in order: a rare
//        one only in slot 0, and at most one ck a group (M4_RENAME takes one
//        checkpoint a group: a second would wait there anyway); not an x0
//        µop in all 3 slots (P1 S1.3: the core sends a group's x0 µops to
//        queue 0, which takes 2; S2.4: whatever their slots); not a memory
//        µop in all 3 slots (P1 S2.1: the memory queue takes 2 a group). x0 is
//        predecoded from the (expanded) word, a superset of D2's C_X0. Their words,
//        pcs and FTQ ids into d1_*. Up to 2 blocks finished a cycle. BYP: the
//        window may take the block written in the cycle (else from the FTQ
//        only, a cycle later)
//        A block whose page may not be fetched (f_flt, P1 S3.2) is zeros: its first
//        instruction carries the fault (q_ff, u.ff), what is behind it never gets to commit
//   D2   each word (expanded already) decoded (CORE_DEC),
//        into the group register R1 (r1_*: M4_RENAME's in_*), or into G when
//        R1 is not taken whole. R1 takes a prefix (in_n, with in_adv,
//        late from renaming): what is left moves to the front. D1 and D2 wait while G
//        is full (a register: no late signal in their enables)
//
// fq_ok (to M4_FETCH): room for the blocks in F1 .. F4 and out.
// Recovery: rd_v keeps the FTQ up to rd_ftq (the redirecting branch's
// block) and empties decode; flush empties the FTQ too.
//---------------------------------------------------------------------------
module M4_DECODE
    import M4_PKG::*;
#(
    parameter int HL = THL,                      // global history
    parameter int NF = 32,                       // FTQ entries
    parameter bit BYP = 1'b1,                    // D1 may take the block written in the cycle
    parameter bit VEC = 1'b1,                    // the vector instructions are there (P2 V1.3)
    parameter int FW = $clog2(NF)
)(
    input  logic                clk,
    input  logic                rst_n,

    // ---- M4_FETCH's out_*
    input  logic                f_v,
    input  logic [VA-1:1]       f_pc,
    input  logic [127:0]        f_data,
    input  logic [7:0]          f_st,            // the block's instructions' starts, the block's end applied
    input  logic                f_hin,
    input  logic                f_taken,
    input  logic [VA-1:1]       f_next,
    input  logic [HL-1:0]       f_hist,
    input  logic [3:0]          f_rptr,
    input  logic [VA-1:1]       f_rtop,
    input  logic [VA-1:1]       f_rsec,
    input  logic [1:0]          f_flt,           // not fetched: {an access fault, a fault}
    output logic                fq_ok,

    // ---- recovery, release
    input  logic                rd_v,
    input  logic [FW-1:0]       rd_ftq,
    input  logic                flush,
    input  logic [1:0]          rel_n,           // blocks released at the head

    // ---- FTQ read (the branch unit)
    input  logic [FW-1:0]       rq_id,
    output logic [VA-1:4]       rq_base,
    output logic                rq_taken,
    output logic [VA-1:1]       rq_next,

    // ---- FTQ read (the restore's block, rd_ftq): the history and the RAS before it
    output logic [HL-1:0]       rs_hist,
    output logic [3:0]          rs_rptr,
    output logic [VA-1:1]       rs_rtop,
    output logic [VA-1:1]       rs_rsec,

    // ---- FTQ read (the training): what the block was predicted from
    input  logic [FW-1:0]       tq_id,
    output logic [HL-1:0]       tq_hist,
    output logic [FW-1:0]       q_head,          // the oldest block not released

    // ---- R1 (M4_RENAME's in_*)
    output logic [2:0]          r1_v,            // a prefix
    output uop_t [2:0]          r1_u,
    input  logic [1:0]          in_n,            // taken at this edge with in_adv (early)
    input  logic                in_adv,          // (late)
    input  logic                in_adv_d,        // in_adv unless a restore or a flush comes (R1's data)

    // ---- the FP state (P1 S4.2: registers; a write of them fetches again what is behind it)
    input  logic                fs_off,          // mstatus.FS is Off
    input  logic [2:0]          frm,
    input  logic                vs_off           // mstatus.VS is Off (P2 V1.3)
);

    //-----------------------------------------------------------------------
    // predecode of a first parcel
    //-----------------------------------------------------------------------
    function automatic logic rarep(input logic [15:0] p);   // OOO_RARE
        logic r32;
        case (p[6:2])
            5'b01011, 5'b00011, 5'b11100: r32 = 1'b1;          // AMO, MISC-MEM, SYSTEM
            default:                      r32 = 1'b0;
        endcase
        return (p[1:0] == 2'b11) ? r32 : (p == 16'h9002);       // c.ebreak
    endfunction
    // may be an x0 µop (D2's C_X0 with X_ALUR / X_MUL / X_MDU): a superset, so that
    // D1's rule holds whatever D2 decides (czero, sext.b / .h are taken too: rare)
    function automatic logic x0p(input logic [31:0] w);
        logic [6:0] f7;
        logic [5:0] i6;
        logic [2:0] f3;
        f7 = w[31:25]; i6 = w[31:26]; f3 = w[14:12];
        case (w[6:0])
            7'b0110011, 7'b0111011:                                  // OP, OP-32
                return f7 == 7'b0000001 || f7 == 7'b0000101 ||
                       ((f3 == 3'b001 || f3 == 3'b101) && f7 != 7'b0000111);
            7'b0010011, 7'b0011011:                                  // OP-IMM, OP-IMM-32
                return (f3 == 3'b001 && i6 != 6'b000000) ||
                       (f3 == 3'b101 && i6 != 6'b000000 && i6 != 6'b010000 && i6 != 6'b010010);
            7'b1010011: return w[31];                                // OP-FP from or to an integer register (P1 S4.2;
                                                                     // and fli): a half of it goes to queue 0
            default: return 1'b0;
        endcase
    endfunction
    // may be a memory µop (a load, a store, an AMO; integer or FP: P1 S2.1, at
    // most 2 a group into the memory queue), from the (expanded) word
    function automatic logic vmp(input logic [31:0] w);     // a vector load or store (P2 V2): the FP ones' opcodes, other widths
        return VEC && w[6] == 1'b0 && w[4:0] == 5'b00111 && (w[14:12] == 3'd0 || (w[14] && w[13:12] != 2'd0));
    endfunction
    function automatic logic mp(input logic [31:0] w);
        return !vmp(w) && (w[6:0] == 7'b0000011 || w[6:0] == 7'b0100011 || w[6:0] == 7'b0000111 ||
               w[6:0] == 7'b0100111 || w[6:0] == 7'b0101111);
    endfunction
    // a vector instruction (P2 V1.3): at most one a group (into M4_VFE); vsetvl is a system µop, rare
    function automatic logic vcp(input logic [31:0] w);
        return VEC && (w[6:0] == 7'b1010111 || vmp(w));
    endfunction
    // the vector loads and stores that go by elements (P2 V4): strided, indexed, segments. System µops too (M4_VELS)
    function automatic logic velp(input logic [31:0] w);
        return vmp(w) && !w[28] && (w[27:26] != 2'b00 || (w[31:29] != 3'd0 && (w[24:20] == 5'd0 || (w[24:20] == 5'b10000 && !w[5]))));
    endfunction
    function automatic logic vslp(input logic [31:0] w);
        return (vmp(w) && (|{w[31:29], w[27:26]})) || VEC &&       // (velp, and the whole registers' of more than one)
                w[6:0] == 7'b1010111 && w[14:12] == 3'b111 && w[31:30] == 2'b10;
    endfunction
    function automatic logic ckp(input logic [15:0] p);     // a branch or a jalr
        if (p[1:0] == 2'b11) return p[6:0] == 7'b1100011 || p[6:0] == 7'b1100111;
        return (p[1:0] == 2'b01 && p[15:14] == 2'b11) ||                        // c.beqz, c.bnez
               (p[1:0] == 2'b10 && p[15:13] == 3'b100 && p[11:7] != 5'd0 && p[6:2] == 5'd0);   // c.jr, c.jalr
    endfunction

    //-----------------------------------------------------------------------
    // FTQ
    //
    // An entry holds its block's instructions packed in order (k = 0 .. n-1:
    // the k-th start), so that D1 needs no search: the starts left are a
    // count and an offset
    //-----------------------------------------------------------------------
    logic [FW:0]   head, dh, tail;               // a bit more: full is not empty
    // (whole entries in and out: the arrays are LUT RAM, read at a0 / a1)
    logic [255:0]  q_w    [NF];                 // the instruction words, RVC ones expanded
    logic [127:0]  q_par  [NF];                 // the first parcels (an RVC instruction's own bits)
    logic [23:0]   q_pos  [NF];                 // the parcels they start at
    logic [7:0]    q_rvc  [NF];
    logic [7:0]    q_cill [NF];                 // a reserved RVC encoding
    logic [3:0]    q_n    [NF];                 // how many (1 .. 8)
    logic [7:0]    q_rare [NF];
    logic [7:0]    q_ck   [NF];
    logic [7:0]    q_x0   [NF];                 // may be an x0 µop
    logic [7:0]    q_mm   [NF];                 // may be a memory µop
    logic [7:0]    q_vv   [NF];                 // a vector instruction
    logic [1:0]    q_ff   [NF];                 // a fault of its fetch
    logic          q_hin  [NF];                 // instruction 0 begins in the block before
    logic          q_tk   [NF];
    logic [VA-1:4] q_base [NF];
    logic [VA-1:4] q_hbase[NF];
    logic [VA-1:1] q_next [NF];
    logic [HL-1:0] q_hist [NF];
    logic [3:0]    q_rptr [NF];
    logic [VA-1:1] q_rtop [NF];
    logic [VA-1:1] q_rsec [NF];

    // the block as written
    logic [15:0]  hpar;                          // the last block's parcel 7
    logic [7:0]   w_vm;                          // the starts, by parcel
    logic [7:0][31:0] w_w, w_x;                  // by start: the word; by parcel: expanded
    logic [7:0][15:0] w_par;
    logic [7:0][2:0]  w_pos;
    logic [7:0]   w_rare, w_ck, w_x0, w_mm, w_vv, w_rvc, w_cill, w_xi;
    logic [3:0]   w_n;
    logic         wr, wr0;                       // written; the same unless a redirect or a flush comes
    logic         rlast;                         // the block before has a rare one (registered)
    logic         rany;
    for (genvar p = 0; p < 8; p++) begin : g_x
        CORE_DECOMP u_decomp (.insn_c(f_data[16*p +: 16]), .insn(w_x[p]), .illegal(w_xi[p]));
    end
    always_comb begin
        logic [15:0] par [9];
        logic [15:0] fp;
        logic [7:0][31:0] pw, pz;                // (pz: as they come: a vector instruction has no RVC form)
        logic [7:0][15:0] pp;
        logic [7:0]  pr, pc, px, pm, pn, pv, pi;
        logic [2:0]  rk;
        for (int p = 0; p < 8; p++) par[p] = f_data[16*p +: 16];
        par[8] = 16'h0;
        // (by M4_FETCH, before its registers: what is after the end, a first half at parcel 7. ASAP7:
        // f5_first -> f_end -> the mask -> the packing -> q_*)
        w_vm = f_st;
        for (int p = 0; p < 8; p++) begin        // by parcel
            pv[p] = par[p][1:0] != 2'b11;
            pi[p] = w_xi[p];
            pw[p] = pv[p] ? w_x[p] : {par[p+1], par[p]};
            pp[p] = par[p];
            fp = (p == 0 && f_hin) ? hpar : par[p];
            pr[p] = rarep(fp);
            pc[p] = ckp(fp);
            pz[p] = {(p == 0 && f_hin) ? par[0] : par[p+1], fp};
        end
        if (f_hin) begin pw[0] = {par[0], hpar}; pv[0] = 1'b0; end
        for (int p = 0; p < 8; p++) begin
            pn[p] = vcp(pz[p]); px[p] = x0p(pw[p]) || pn[p]; pm[p] = mp(pw[p]);
            pr[p] = pr[p] || vslp(pz[p]);
        end
        // packed by start
        w_w = '0; w_par = '0; w_pos = '0; w_rare = '0; w_ck = '0; w_x0 = '0; w_mm = '0; w_vv = '0; w_rvc = '0; w_cill = '0;
        rk = '0;
        for (int p = 0; p < 8; p++) begin
            for (int k = 0; k < 8; k++) begin
                if (w_vm[p] && rk == 3'(k)) begin
                    w_w[k] = pw[p]; w_par[k] = pp[p]; w_pos[k] = 3'(p);
                    w_rare[k] = pr[p]; w_ck[k] = pc[p]; w_x0[k] = px[p]; w_mm[k] = pm[p]; w_vv[k] = pn[p]; w_rvc[k] = pv[p]; w_cill[k] = pi[p];
                end
            end
            rk = rk + 3'(w_vm[p]);
        end
        w_n = 4'($countones(w_vm));
        // a rare one goes alone (P1 S2.3: fence, fence.i, atomics; the rest is dispatched after
        // it): the one after it starts a group too, as it would if it were rare itself. Across
        // blocks: the first one after a block with a rare one anywhere (it only costs a cut)
        rany   = |(w_vm & pr);
        w_rare = w_rare | {w_rare[6:0], rlast};
    end
    assign wr0 = f_v & (|w_vm);
    assign wr  = wr0 & ~rd_v & ~flush;
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n)  rlast <= 1'b0;
        else if (wr) rlast <= rany;

    // the data with f_v alone: the entry at tail is free whenever a block comes (fq_ok), and counts
    // only once tail has moved. The kill reached some 3,000 enables (ASAP7: u_x0.kf -> q_*)
    always_ff @(posedge clk) begin
        if (f_v) begin
            q_w[tail[FW-1:0]]     <= w_w;
            q_par[tail[FW-1:0]]   <= w_par;
            q_pos[tail[FW-1:0]]   <= w_pos;
            q_rvc[tail[FW-1:0]]   <= w_rvc;
            q_cill[tail[FW-1:0]]  <= w_cill;
            q_n[tail[FW-1:0]]     <= w_n;
            q_rare[tail[FW-1:0]]  <= w_rare;
            q_ck[tail[FW-1:0]]    <= w_ck;
            q_x0[tail[FW-1:0]]    <= w_x0;
            q_mm[tail[FW-1:0]]    <= w_mm;
            q_vv[tail[FW-1:0]]    <= w_vv;
            q_hin[tail[FW-1:0]]   <= f_hin;
            q_ff[tail[FW-1:0]]    <= f_flt;
            q_tk[tail[FW-1:0]]    <= f_taken;
            q_base[tail[FW-1:0]]  <= f_pc[VA-1:4];
            q_hbase[tail[FW-1:0]] <= f_pc[VA-1:4] - (VA-4)'(1);
            q_next[tail[FW-1:0]]  <= f_next;
            q_hist[tail[FW-1:0]]  <= f_hist;
            q_rptr[tail[FW-1:0]]  <= f_rptr;
            q_rtop[tail[FW-1:0]]  <= f_rtop;
            q_rsec[tail[FW-1:0]]  <= f_rsec;
        end
        if (f_v && !rd_v && !flush) hpar <= f_data[127:112];
    end
    assign rq_base  = q_base[rq_id];
    assign rq_taken = q_tk[rq_id];
    assign rq_next  = q_next[rq_id];
    assign rs_hist  = q_hist[rd_ftq];
    assign rs_rptr  = q_rptr[rd_ftq];
    assign rs_rtop  = q_rtop[rd_ftq];
    assign rs_rsec  = q_rsec[rd_ftq];
    assign tq_hist  = q_hist[tq_id];
    assign q_head   = head[FW-1:0];

    //-----------------------------------------------------------------------
    // D1: the next 3 instructions of the two oldest undecoded blocks
    //
    // The loop that closes in a cycle is D1's: how many go, which blocks are
    // finished, the next window. So the window (blocks dh and dh + 1: how
    // many instructions left, their rare and ck bits shifted to the next
    // one, block dh's offset) is in registers, and its next value is chosen
    // by the count taken among 4 candidates made beside the cuts, from the
    // window, from the FTQ's entries dh + 2 / dh + 3 (read at registered
    // addresses, a2 / a3) or from the block written in the cycle. The words,
    // pcs and the rest come from the FTQ at a0 / a1 (registered too), beside
    // the loop
    //-----------------------------------------------------------------------
    logic          acc;                          // D1 and D2 may move (G is empty)
    logic [FW-1:0] a0, a1, a2, a3;               // dh .. dh + 3
    logic [FW:0]   nd;                           // undecoded blocks (tail - dh)
    logic [1:0][3:0] wn;                         // instructions left (0: no block)
    // the same decoded, registers too: wg[b][i]: wn[b] > i; wo[b][i]: wn[b] == i. The cuts start from
    // these (ASAP7: 4 gates and 5 buffers to decode wn, a third of the loop wn -> nt -> a0 .. a3)
    logic [1:0][3:0] wg, wo;
    logic [1:0][7:0] wra, wck, wx0, wmm, wvv;              // rare, ck, x0, from the next one
    logic [2:0]    wof;                          // block dh's instructions already gone

    logic [2:0]    sv, sb, srr, scc, sxx, smm, svv;        // per slot: there, from block dh + 1, rare, ck, x0
    logic [2:0][2:0] si;                         // its index in its entry
    logic [2:0]    sl;                           // the block's last
    logic [2:0]    ok;
    logic [1:0]    nt;                           // how many go: 0 .. 3
    always_comb begin
        for (int j = 0; j < 3; j++) begin
            // from block dh
            sv[j] = wg[0][j]; sb[j] = ~wg[0][j];
            srr[j] = wg[0][j] & wra[0][j]; scc[j] = wg[0][j] & wck[0][j];
            sxx[j] = wg[0][j] & wx0[0][j]; smm[j] = wg[0][j] & wmm[0][j]; svv[j] = wg[0][j] & wvv[0][j];
            si[j] = {3{wg[0][j]}} & (wof + 3'(j)); sl[j] = wo[0][j+1];
            // or, with i left there, instruction j - i of block dh + 1
            for (int i = 0; i <= j; i++) begin
                sv[j]  = sv[j]  | (wo[0][i] & wg[1][j-i]);
                srr[j] = srr[j] | (wo[0][i] & wra[1][j-i]); scc[j] = scc[j] | (wo[0][i] & wck[1][j-i]);
                sxx[j] = sxx[j] | (wo[0][i] & wx0[1][j-i]); smm[j] = smm[j] | (wo[0][i] & wmm[1][j-i]);
                svv[j] = svv[j] | (wo[0][i] & wvv[1][j-i]);
                si[j]  = si[j]  | ({3{wo[0][i]}} & 3'(j - i));
                sl[j]  = sl[j]  | (wo[0][i] & wo[1][j-i+1]);
            end
        end
        ok[0] = sv[0];
        ok[1] = ok[0] & sv[1] & ~srr[1] & ~(scc[0] & scc[1]) & ~(svv[0] & svv[1]);
        ok[2] = ok[1] & sv[2] & ~srr[2] & ~((scc[0] | scc[1]) & scc[2]) & ~(sxx[0] & sxx[1] & sxx[2]) & ~(smm[0] & smm[1] & smm[2]) & ~((svv[0] | svv[1]) & svv[2]);
        nt = !acc ? 2'd0 : ok[2] ? 2'd3 : ok[1] ? 2'd2 : ok[0] ? 2'd1 : 2'd0;   // ok is a prefix
    end

    // the selected words, pcs, ids
    logic [2:0]               s_v, s_blast, s_pt, s_rvc, s_cill;
    logic [2:0][31:0]         s_w;
    logic [2:0][15:0]         s_par;
    logic [2:0][VA-1:1]       s_pc;
    logic [2:0][FW-1:0]       s_ftq;
    logic [1:0][7:0][31:0] e_w;                  // entries a0, a1 as read
    logic [1:0][7:0][15:0] e_par;
    logic [1:0][7:0][2:0]  e_pos;
    logic [1:0][7:0]       e_rvc, e_cill;
    logic [1:0]            e_hin, e_tk;
    logic [1:0][1:0]       e_ff;
    logic [2:0][2:0]       s_ff, d1_ff;          // {of its second half, an access fault, a fault}
    logic [1:0][VA-1:4]    e_base, e_hbase;
    assign e_w     = {q_w[a1],     q_w[a0]};
    assign e_par   = {q_par[a1],   q_par[a0]};
    assign e_pos   = {q_pos[a1],   q_pos[a0]};
    assign e_rvc   = {q_rvc[a1],   q_rvc[a0]};
    assign e_cill  = {q_cill[a1],  q_cill[a0]};
    assign e_hin   = {q_hin[a1],   q_hin[a0]};
    assign e_ff    = {q_ff[a1],    q_ff[a0]};
    assign e_tk    = {q_tk[a1],    q_tk[a0]};
    assign e_base  = {q_base[a1],  q_base[a0]};
    assign e_hbase = {q_hbase[a1], q_hbase[a0]};
    always_comb begin
        for (int k = 0; k < 3; k++) begin
            logic       b;
            logic [2:0] x;
            b = sb[k];
            x = si[k];
            s_v[k]     = ok[k];
            s_ftq[k]   = b ? a1 : a0;
            s_w[k]     = e_w[b][x];
            s_par[k]   = e_par[b][x];
            s_rvc[k]   = e_rvc[b][x];
            s_cill[k]  = e_cill[b][x];
            s_pc[k]    = (x == 3'd0 && e_hin[b]) ? {e_hbase[b], 3'd7} : {e_base[b], e_pos[b][x]};
            s_ff[k]    = {3{x == 3'd0}} & {e_hin[b], e_ff[b]};
            s_blast[k] = sl[k];
            s_pt[k]    = sl[k] & e_tk[b];
        end
    end

    // the window's next value, for each count taken t (beside the cuts,
    // which choose among them last): block dh' + j is o = dh' + j - dh: the
    // window's block o (what is left of it), the FTQ's entry dh + o
    // (o = 2, 3) or the block written now (tail = dh + o)
    logic [3:0]            ndg, nde;             // nd > o, nd == o (o = 0 .. 3)
    for (genvar o = 0; o < 4; o++) begin : g_nd
        assign ndg[o] = nd >  (FW+1)'(o);
        assign nde[o] = nd == (FW+1)'(o);
    end
    logic [3:0][1:0]       adv_c;
    logic [3:0][1:0][3:0]  nn_c, ng_c, no_c;     // (wn, wg, wo)
    logic [3:0][1:0][7:0]  nra_c, nck_c, nx0_c, nmm_c, nvv_c;
    logic [3:0][2:0]       nof_c;
    always_comb begin
        for (int t = 0; t < 4; t++) begin
            logic       d0, d1;
            logic [3:0] u;                       // gone from block dh + 1
            d0 = 1'b0; d1 = 1'b0; u = 4'd0;
            for (int i = 1; i <= t; i++) begin
                d0 = d0 | wo[0][i];
                u  = u | ({4{wo[0][i]}} & 4'(t - i));
                for (int m = 1; m <= t - i; m++) d1 = d1 | (wo[0][i] & wo[1][m]);
            end
            adv_c[t] = {d1, d0 & ~d1};
            nof_c[t] = 3'd0;
            for (int j = 0; j < 2; j++) begin
                logic [2:0] o;
                o = 3'(adv_c[t]) + 3'(j);
                if (o == 3'd0 && wg[0][0]) begin
                    nn_c[t][j] = wn[0] - 4'(t); nra_c[t][j] = wra[0] >> t; nck_c[t][j] = wck[0] >> t; nx0_c[t][j] = wx0[0] >> t; nmm_c[t][j] = wmm[0] >> t; nvv_c[t][j] = wvv[0] >> t;
                    nof_c[t] = wof + 3'(t);
                end else if (o == 3'd1 && wg[1][0]) begin
                    nn_c[t][j] = wn[1] - u; nra_c[t][j] = wra[1] >> u; nck_c[t][j] = wck[1] >> u; nx0_c[t][j] = wx0[1] >> u; nmm_c[t][j] = wmm[1] >> u; nvv_c[t][j] = wvv[1] >> u;
                    if (j == 0) nof_c[t] = u[2:0];
                end else if ((o >= 3'd2 || !BYP) && o < 3'd4 && ndg[o[1:0]]) begin   // in the FTQ
                    // (without BYP a block comes into the window from the FTQ only)
                    case (o[1:0])
                        2'd0:    begin nn_c[t][j] = q_n[a0]; nra_c[t][j] = q_rare[a0]; nck_c[t][j] = q_ck[a0]; nx0_c[t][j] = q_x0[a0]; nmm_c[t][j] = q_mm[a0]; nvv_c[t][j] = q_vv[a0]; end
                        2'd1:    begin nn_c[t][j] = q_n[a1]; nra_c[t][j] = q_rare[a1]; nck_c[t][j] = q_ck[a1]; nx0_c[t][j] = q_x0[a1]; nmm_c[t][j] = q_mm[a1]; nvv_c[t][j] = q_vv[a1]; end
                        2'd2:    begin nn_c[t][j] = q_n[a2]; nra_c[t][j] = q_rare[a2]; nck_c[t][j] = q_ck[a2]; nx0_c[t][j] = q_x0[a2]; nmm_c[t][j] = q_mm[a2]; nvv_c[t][j] = q_vv[a2]; end
                        default: begin nn_c[t][j] = q_n[a3]; nra_c[t][j] = q_rare[a3]; nck_c[t][j] = q_ck[a3]; nx0_c[t][j] = q_x0[a3]; nmm_c[t][j] = q_mm[a3]; nvv_c[t][j] = q_vv[a3]; end
                    endcase
                end else begin                   // written now, or nothing
                    nn_c[t][j]  = (BYP && wr0 && o < 3'd4 && nde[o[1:0]]) ? w_n : 4'd0;
                    nra_c[t][j] = BYP ? w_rare : 8'h0; nck_c[t][j] = BYP ? w_ck : 8'h0; nx0_c[t][j] = BYP ? w_x0 : 8'h0; nmm_c[t][j] = BYP ? w_mm : 8'h0; nvv_c[t][j] = BYP ? w_vv : 8'h0;
                end
                for (int i = 0; i < 4; i++) begin
                    ng_c[t][j][i] = nn_c[t][j] > 4'(i);
                    no_c[t][j][i] = nn_c[t][j] == 4'(i);
                end
            end
        end
    end
    logic [1:0]       adv;
    assign adv = adv_c[nt];

    logic [2:0]          d1_v, d1_blast, d1_pt, d1_rvc, d1_cill;
    logic [2:0][31:0]    d1_w;
    logic [2:0][15:0]    d1_par;
    logic [2:0][VA-1:1]  d1_pc;
    logic [2:0][FW-1:0]  d1_ftq;
    logic                fl;
    logic [FW:0]         rdp;                    // the redirect's block, as a pointer
    assign fl  = rd_v | flush;
    assign rdp = {rd_ftq < head[FW-1:0] ? ~head[FW] : head[FW], rd_ftq};

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            head <= '0; dh <= '0; tail <= '0; nd <= '0; wn <= '0; wg <= '0; wo <= {2{4'd1}}; d1_v <= '0; fq_ok <= 1'b0;
            a0 <= FW'(0); a1 <= FW'(1); a2 <= FW'(2); a3 <= FW'(3);
        end else begin
            head <= head + (FW+1)'(rel_n);
            if (fl) begin
                logic [FW:0] p;
                p = flush ? head + (FW+1)'(rel_n) : rdp + (FW+1)'(1);
                tail <= p; dh <= p; nd <= '0; wn <= '0; wg <= '0; wo <= {2{4'd1}};
                a0 <= p[FW-1:0]; a1 <= p[FW-1:0] + FW'(1); a2 <= p[FW-1:0] + FW'(2); a3 <= p[FW-1:0] + FW'(3);
            end else begin
                if (wr0) tail <= tail + (FW+1)'(1);
                wn <= nn_c[nt]; wg <= ng_c[nt]; wo <= no_c[nt];
                // the sums beside the loop, adv choosing among them last
                case (adv)
                    2'd1:    begin dh <= dh + (FW+1)'(1); nd <= nd + (FW+1)'(wr0) - (FW+1)'(1); end
                    2'd2:    begin dh <= dh + (FW+1)'(2); nd <= nd + (FW+1)'(wr0) - (FW+1)'(2); end
                    default: nd <= nd + (FW+1)'(wr0);
                endcase
                case (adv)
                    2'd1:    begin a0 <= a1; a1 <= a2; a2 <= a3; a3 <= a3 + FW'(1); end
                    2'd2:    begin a0 <= a2; a1 <= a3; a2 <= a3 + FW'(1); a3 <= a3 + FW'(2); end
                    default: ;
                endcase
            end
            if (fl)       d1_v <= '0;
            else if (acc) d1_v <= s_v;
            // room for F1 .. F4, out and this cycle's write
            fq_ok <= (FW+1)'(NF) - (tail - head) >= (FW+1)'(7);
        end
    end
    always_ff @(posedge clk) begin
        wra <= nra_c[nt]; wck <= nck_c[nt]; wx0 <= nx0_c[nt]; wmm <= nmm_c[nt]; wvv <= nvv_c[nt]; wof <= nof_c[nt];
    end
    always_ff @(posedge clk) begin
        if (acc) begin
            d1_w <= s_w; d1_par <= s_par; d1_rvc <= s_rvc; d1_cill <= s_cill; d1_pc <= s_pc; d1_ftq <= s_ftq; d1_blast <= s_blast; d1_pt <= s_pt; d1_ff <= s_ff;
        end
    end

    //-----------------------------------------------------------------------
    // D2: expand, decode (mmRISC-3's OOO_DEC for 3 slots)
    //-----------------------------------------------------------------------
    localparam logic [4:0] CMD_LOAD = 5'd0, CMD_STORE = 5'd1;
    uop_t [2:0] dg;
    for (genvar k = 0; k < 3; k++) begin : g_slot
        localparam bit S0 = (k == 0);
        logic [31:0] xi;
        logic        c_ill, rvc;
        assign rvc   = d1_rvc[k];
        assign c_ill = d1_cill[k];
        assign xi    = d1_w[k];

        logic        d_ill, we_rd, is_mdu, is_load, is_store, fe, fe0, fei, cbo, ecall, ebreak, mret, sret, wfi;
        logic        is_fp_load, is_fp_store, use_rs1, use_rs2, a_uw, b_sel, word_op, is_branch, is_jal, is_jalr;
        logic        mem_signed, l_sfence, l_csr, l_csr_imm_sel, l_csr_wr, l_csr_rd, l_fp, l_fp_ar, l_fp_we_rd;
        logic [1:0]  l_fp_fmt, l_fp_dfmt;
        logic        l_fp_int_signed, l_fp_int_w;
        logic [11:0] l_csr_addr;
        logic [1:0]  l_csr_op, a_shift, a_sel, mem_size;
        logic [4:0]  l_fp_op, l_mem_cmd, d_rd, rs1, rs2;
        logic [2:0]  l_fp_rm, l_use_fs, br_op;
        logic [3:0]  mdu_op;
        logic [5:0]  alu_op;
        logic [63:0] d_imm;
        /* verilator lint_off PINCONNECTEMPTY */
        CORE_DEC u_dec
            (.insn(xi),
             .rs1(rs1), .rs2(rs2), .rd(d_rd), .use_rs1(use_rs1), .use_rs2(use_rs2), .we_rd(we_rd),
             .imm(d_imm), .alu_op(alu_op), .a_uw(a_uw), .a_shift(a_shift), .a_sel(a_sel), .b_sel(b_sel),
             .word_op(word_op),
             .is_branch(is_branch), .is_jal(is_jal), .is_jalr(is_jalr), .br_op(br_op),
             .is_mdu(is_mdu), .mdu_op(mdu_op),
             .is_load(is_load), .is_store(is_store), .mem_cmd(l_mem_cmd), .mem_size(mem_size), .mem_signed(mem_signed),
             .is_fence(fe0), .is_fence_i(fei), .is_cbo_zero(cbo), .is_ecall(ecall), .is_ebreak(ebreak),
             .is_mret(mret), .is_sret(sret), .is_sfence(l_sfence), .is_wfi(wfi), .illegal(d_ill),
             .is_fp(l_fp), .fp_arith(l_fp_ar), .fp_op(l_fp_op), .fp_fmt(l_fp_fmt), .fp_dfmt(l_fp_dfmt), .fp_rm(l_fp_rm),
             .use_fs1(l_use_fs[0]), .use_fs2(l_use_fs[1]), .use_fs3(l_use_fs[2]), .fp_we_rd(l_fp_we_rd),
             .fp_int_signed(l_fp_int_signed), .fp_int_w(l_fp_int_w), .is_fp_load(is_fp_load), .is_fp_store(is_fp_store),
             .is_csr(l_csr), .csr_addr(l_csr_addr), .csr_op(l_csr_op), .csr_imm_sel(l_csr_imm_sel),
             .csr_wr(l_csr_wr), .csr_rd(l_csr_rd));
        /* verilator lint_on PINCONNECTEMPTY */
        /* verilator lint_off UNUSEDSIGNAL */
        logic [63:0] imm_full;
        /* verilator lint_on UNUSEDSIGNAL */
        assign imm_full = d_imm;
        // a fence without a device (I, O) before or after it does nothing here: one hart, and nobody else
        // sees the order of its memory accesses (P1 8.30; a second hart would). The board's DMA through the
        // D$ (S5, CPU_TOP) does not need it either: its masters tell the end of a transfer by a register or an
        // interrupt, and what is read after that is behind a fence with I (Linux's readl) or a trap.
        // The others wait at the ROB's head (M4_SER)
        assign fe = fe0 && (|{xi[27:26], xi[23:22]});
        // FP: illegal with FS Off, and with a rounding mode that is none (5, 6; or 7 with such an frm).
        // CORE_DEC's rm is 0 for the operations that do not round; fcvtmod's is 1
        logic f_ill;
        assign f_ill = l_fp && (fs_off || (l_fp_ar && (l_fp_rm == 3'd5 || l_fp_rm == 3'd6 || (l_fp_rm == 3'd7 && frm >= 3'd5))));

        // vectors (P2 V1.3): what the scalar side needs of them; whether one is legal otherwise M4_VFE says.
        //   vset*: rd by an ALU (VLMAX, or a constant AVL's), or the x0 port's minu (rs1 the AVL)
        logic       vc, vm, v_ill, v_cfg, v_sl, v_el, v_sy, v_x, v_xs, v_alu;
        logic [2:0] vf3;
        logic [4:0] v_lg;
        logic [8:0] v_max, v_imm;
        assign vm    = vmp(xi);                  // (a load or a store: the half reads its address)
        assign vc    = VEC && (xi[6:0] == 7'b1010111 || vm);
        assign vf3   = xi[14:12];
        assign v_cfg = vc && !vm && vf3 == 3'd7;
        assign v_sl  = v_cfg && xi[31:30] == 2'b10;
        assign v_el  = velp(xi);
        assign v_sy  = v_sl || v_el;
        assign v_ill = vs_off || (v_el && !S0) || (!vm && (vf3 == 3'd1 || vf3 == 3'd5)) || (v_sl && (xi[29:25] != 5'd0 || !S0));   // (OPFVV, OPFVF: V5)
        assign v_x   = (vm && !v_el) || vf3 == 3'd4 || vf3 == 3'd6 || (v_cfg && !xi[31] && xi[19:15] != 5'd0);
        assign v_alu = v_cfg && !v_x && !v_sl;
        assign v_xs  = !vm && vf3 == 3'd2 && xi[31:26] == 6'b010000 && (xi[19:15] == 5'd0 || xi[19:16] == 4'b1000);    // (vcpop.m, vfirst.m)
        assign v_lg  = vt_lg(xi[27:20], xi[31] ? {1'b0, xi[29:28]} : xi[30:28]);
        assign v_max = v_lg[4] ? 9'd0 : 9'd1 << v_lg[3:0];
        assign v_imm = (xi[31] && 9'(xi[19:15]) < v_max) ? 9'(xi[19:15]) : v_max;

        // the slow ALU's operations (what M4_ALU does not do: P1 S1.3, the x0 port):
        // shifts by a register and slli.uw, rotations, min / max, clz / ctz / cpop,
        // orc.b, rev8, bset / bclr / binv, bext by a register
        logic slow;
        always_comb
            case (alu_op)
                6'd2, 6'd6, 6'd7, 6'd32: slow = !b_sel || (alu_op == 6'd2 && a_uw);   // sll srl sra bext
                6'd13, 6'd14, 6'd15, 6'd16, 6'd17, 6'd18, 6'd19, 6'd20, 6'd21,
                6'd25, 6'd26, 6'd29, 6'd30, 6'd31: slow = 1'b1;
                default: slow = 1'b0;
            endcase

        always_comb begin
            logic ill, ld, st, amo, sysm;
            uop_t u;
            ill  = d1_ff[k][0] || d_ill || (rvc && c_ill) || f_ill;
            ld   = is_load  && !is_store && l_mem_cmd == CMD_LOAD;
            st   = is_store && !is_load  && l_mem_cmd == CMD_STORE;
            amo  = is_load && (is_store || l_mem_cmd != CMD_LOAD);
            sysm = l_csr || fe || fei || mret || sret || wfi || l_sfence;
            u = '0;
            u.pc      = d1_pc[k];
            u.ftq     = d1_ftq[k];
            u.blast   = d1_blast[k];
            u.pt      = d1_pt[k];
            u.rvc     = rvc;
            u.inst    = d1_ff[k][0] ? {30'd0, d1_ff[k][2:1]} : rvc ? {16'h0, d1_par[k]} : d1_w[k];
            u.ill     = ill;
            u.ff      = d1_ff[k][0];
            if (ill || ecall || ebreak)          u.cls = C_NONE;
            else if (cbo || amo)                 u.cls = C_AMO;
            else if (S0 && l_csr && !l_csr_imm_sel) u.cls = C_AMO;       // (rs1 comes as an atomic's data: P1 S3.1)
            else if (ld)                         u.cls = C_LD;
            else if (st)                         u.cls = C_ST;
            else if (is_branch || is_jal || is_jalr) u.cls = C_BR;
            else if (is_mdu || sysm || slow)     u.cls = C_X0;
            else if (l_fp)                       u.cls = C_FP;
            else                                 u.cls = C_ALU;
            // (P1 S4.2: from or to an integer register: the half in ALU queue 0; M4_CORE's dsp_t.fk)
            if (u.cls == C_FP && (use_rs1 || we_rd)) u.cls = C_X0;
            u.x0k     = (u.cls != C_X0 || sysm || l_fp) ? X_NONE : !is_mdu ? X_ALUR :
                        (mdu_op == 4'd0) ? X_MUL : X_MDU;
            u.ck      = !ill && (is_branch || is_jalr || (S0 && sysm && !fe));   // (the fences' and M4_SYS's: what is after may be fetched again)
            u.nonspec = S0 && !ill && (sysm || amo || cbo);
            u.rd      = (we_rd && !ill) ? d_rd : 5'd0;
            u.rs1 = rs1; u.rs2 = (S0 && l_csr) ? rs1 : rs2; u.use_rs1 = use_rs1; u.use_rs2 = use_rs2;
            u.imm     = imm_full[31:0];
            u.alu_op = alu_op; u.a_uw = a_uw; u.a_shift = a_shift; u.a_sel = a_sel; u.b_sel = b_sel;
            u.word_op = word_op;
            u.is_branch = is_branch; u.is_jal = is_jal; u.is_jalr = is_jalr; u.br_op = br_op;
            u.mdu_op  = mdu_op;
            u.mem_cmd = S0 ? l_mem_cmd : {4'd0, is_store};
            u.mem_size = mem_size; u.mem_signed = mem_signed;
            // the rare classes' fields: slot 0 only (D1 puts them nowhere else)
            u.sys         = (S0 && !d1_ff[k][0]) ? {wfi, sret, mret, ebreak, ecall, cbo, fei, fe} : '0;
            u.is_sfence   = S0 && l_sfence;
            u.is_csr      = S0 && l_csr;
            u.csr_addr    = S0 ? l_csr_addr : '0;
            u.csr_op      = S0 ? l_csr_op : '0;
            u.csr_imm_sel = S0 && l_csr_imm_sel;
            u.csr_wr      = S0 && l_csr_wr;
            u.csr_rd      = S0 && l_csr_rd;
            u.is_fp = l_fp; u.fp_op = l_fp_op; u.fp_fmt = l_fp_fmt; u.fp_dfmt = l_fp_dfmt; u.fp_rm = l_fp_rm == 3'd7 ? frm : l_fp_rm; u.use_fs = l_use_fs;
            u.rs3 = xi[31:27]; u.frd = xi[11:7]; u.fp_we_rd = l_fp_we_rd;
            u.fp_int_signed = l_fp_int_signed; u.fp_int_w = l_fp_int_w;
            if (vc) begin
                u.ill = d1_ff[k][0] || v_ill;
                u.cls = u.ill ? C_NONE : v_sy ? C_AMO : v_alu ? C_ALU : C_X0;
                u.x0k = (!u.ill && v_cfg && v_x) ? X_ALUR : X_NONE;
                u.ck  = !u.ill && v_sy; u.nonspec = !u.ill && v_sy;
                u.rd  = (!u.ill && (v_cfg || v_xs)) ? xi[11:7] : 5'd0;
                u.use_rs1 = v_x || v_sy; u.use_rs2 = v_sl || (v_el && xi[27:26] == 2'b10);
                u.imm = v_sy ? 32'd0 : 32'(v_imm);
                u.alu_op = v_x ? 6'd14 : 6'd0; u.a_sel = v_alu ? A_ZERO : A_RS1; u.b_sel = 1'b1;      // (minu; add)
                u.a_uw = 1'b0; u.a_shift = 2'd0; u.word_op = 1'b0;
                u.mem_size = 2'd3; u.mem_cmd = '0;
                u.is_fp = 1'b0; u.fp_we_rd = 1'b0; u.use_fs = '0;
                u.vc  = !u.ill && !v_sy; u.vsl = !u.ill && v_sl; u.vel = !u.ill && v_el;
                u.vk  = (u.ill || v_sy) ? FK_NONE : v_x ? FK_VX : v_xs ? FK_XV : FK_NONE;
            end
            dg[k] = u;
        end
    end

    //-----------------------------------------------------------------------
    // R1 and G
    //-----------------------------------------------------------------------
    logic [2:0]  g_v;
    uop_t [2:0]  g_u;
    logic [1:0]  r1_n;                           // |r1_v, as a count
    assign acc = ~|g_v;
    // the late in_adv is R1's enable only, what goes in is chosen by registers and in_n
    // (Vivado run 17: the steering's st_q -> ds_take -> go -> adv1 -> in_take -> R1's and G's enables)
    logic        r1_w, all;
    assign all  = in_n == r1_n;                  // (also when R1 is empty)
    assign r1_w = (r1_n == 2'd0) || (in_adv && in_n != 2'd0);
    // (R1's data: also in a restore's or a flush's cycle, which empties R1 through r1_v. Vivado run 18)
    logic        r1_wd;
    assign r1_wd = (r1_n == 2'd0) || (in_adv_d && in_n != 2'd0);

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            r1_v <= '0; g_v <= '0; r1_n <= '0;
        end else if (fl) begin
            r1_v <= '0; g_v <= '0; r1_n <= '0;
        end else if (r1_w && all) begin          // R1 empties: G, else D2
            if (|g_v) begin r1_v <= g_v;  r1_n <= 2'(g_v[0]) + 2'(g_v[1]) + 2'(g_v[2]); g_v <= '0; end
            else      begin r1_v <= d1_v; r1_n <= 2'(d1_v[0]) + 2'(d1_v[1]) + 2'(d1_v[2]); end
        end else begin                           // a part (or nothing) taken: the rest to the front
            if (r1_w) begin
                r1_v <= r1_v >> in_n;
                r1_n <= r1_n - in_n;
            end
            if (acc) g_v <= d1_v;
        end
    end
    always_ff @(posedge clk) begin
        if (r1_wd)
            if (all) r1_u <= (|g_v) ? g_u : dg;
            else begin
                r1_u[0] <= in_n[1] ? r1_u[2] : r1_u[1];
                r1_u[1] <= r1_u[2];
            end
        if (acc) g_u <= dg;                      // (whether it is needed or not: g_v says)
    end

`ifndef SYNTHESIS
    always_ff @(posedge clk)
        if (rst_n)
            for (int b = 0; b < 2; b++)
                for (int i = 0; i < 4; i++)
                    if (wg[b][i] != (wn[b] > 4'(i)) || wo[b][i] != (wn[b] == 4'(i))) $error("M4_DECODE: wg / wo");
    always_ff @(posedge clk) if (rst_n && f_v && (tail - head) == (FW+1)'(NF))
        $error("M4_DECODE: the FTQ overflows");
    always_ff @(posedge clk) if (rst_n && !fl && in_n > r1_n)
        $error("M4_DECODE: more taken than in R1");
`endif

endmodule : M4_DECODE
