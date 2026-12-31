`timescale 1ns/1ps
//---------------------------------------------------------------------------
// M4_LDP : mmRISC-4's load pipe with the L1 D$ hit path (P0 prototype, loop 3)
//
// D$ 32 KB, 8 ways of 4 KB (= a page): virtually indexed with the page
// offset only, physically tagged, the tag is the physical page number
// (PA[PAW-1:12]): no synonyms, and the tag compare needs no index bits.
// 64-byte lines, 64 sets; the data array is 8 blocks of 512 x 64 bits
// (one RAMB36 a way), read all 8 ways at once. Tags in LUT RAM, one a way.
//
// Store-to-load forwarding is split over three stages so that no stage
// chains "byte mask -> overlap -> youngest -> its word -> coverage"
// (13 LUT levels in the first version, 2026-12-07):
//   S1  per store queue entry: the page offset matches and the bytes
//       overlap (sm), the store covers the load's bytes (cov)
//   S2  the youngest older match (age matrix), its word and page taken
//   S3  the word aligned, the page checked
//
// Stages (LU = load-use, issue to dependent issue):
//
//   LU = 3:
//   EX  AGU base + imm; the low bits address the block RAMs directly
//   M1  block RAM out (no output register), each way's word aligned and
//       extended; DTLB (fully associative CAM) -> PPN; the 8 tags; S1
//   M2  tag == PPN for the 8 ways -> way select: the result of a load
//       without a forwarding store (o_*); S2
//   M3  S3: the result of a load with a forwarding store (o2_*), a cycle
//       late: at M2 such a load reports o_late (the scheduler takes its
//       dependents back as on a miss, without waiting for a refill)
//
//   LU = 4:
//   EX  AGU
//   M1  block RAM (its output register); DTLB, tags, S1
//   M2  each way's word aligned; S2
//   M3  tag compare, way select, S3, the result (o_*; o_late and o2_* never)
//
// Results: o_ok (data valid: a hit, or a store covering all the bytes),
// o_miss (no forwarding store, no hit: a refill is needed), o_rp (replay:
// a store overlaps but does not cover, or its page differs), o_tlbm (DTLB
// miss), o_late (LU 3: the outcome comes on o2_* the next cycle).
//
// Write ports (from outside, as the core's store commit and refill would):
// cw_* writes bytes of one 64-bit word of a way; tw_* writes a tag; tlbw_*
// an entry of the DTLB; the store queue: sqa_* allocates an entry (it is
// younger than every valid one), sqw_* gives its address, mask and data,
// sqc_* frees it.
//
// For the core (P1 S2.1; the defaults keep the unit bench's behaviour):
//   EXB = 1   the base comes in EX (i_bex: M4_EXU's memory operand after
//             EX's bypass mux), the rest of the load from RF as before
//   bare      no translation (M mode): the page number is the address's,
//             never a DTLB miss
//   k_ex / k_m1 / k_m2   the load in EX / M1 / M2 does not go on (a restore,
//             a flush, the take-back after a miss: the core's decision on
//             st_tag, the tag of each stage)
//   n_v / n_tag  M2's load, announced a cycle before its result (o_*):
//             M4_EXU's ld_nv / ld_nt (whatever its outcome)
//   sqa2_*    a second allocation in the same cycle, younger than sqa_*
//   sqf       entries freed at once (a restore's younger stores)
//   in_v      (P1 S2.3) a result from outside (in_d, in_tag), put into M2 as a
//             hit while no load is in M1: an atomic's or a fence's
//   in_l      the load in M1 takes in_d for the D$'s word: an uncached load's
//
// Sv39 (P1 S3.2): the DTLB's entries have a permission (tlbw_perm: M4_PKG's tlb_chk), a
// size of 4 KB whatever the page's; tlb_fl empties it. A load whose access is not allowed,
// or whose address is none (a_nc, in M1: not canonical, or beyond the memory without translation), has none of the outcomes above: b_flt
// (in M2: {an access fault, a page fault}) says so and the core completes it with the
// exception. A second look-up port for the stores (s_*, combinational; the check is the
// core's). A store's page is written a cycle after the rest of its address (sqt_*), or
// much later if its look-up missed: q_tv says that it is there, no load is forwarded
// before that. (A load's S1 compares page offsets alone; its page is needed in S2)
//---------------------------------------------------------------------------
module M4_LDP
    import M4_PKG::*;
#(
    parameter int LU    = 3,       // 3 or 4
    parameter int WAYS  = 8,
    parameter int SETS  = 64,      // 64-byte lines: 4 KB a way
    parameter int PAW   = 40,      // physical address bits
    parameter int VAW   = 39,      // Sv39
    parameter int TLBN  = 32,
    parameter int SQN   = 16,
    parameter int TAGW  = 8,       // a tag carried along (destination register etc.)
    parameter bit EXB   = 1'b0,    // 1: the base comes in EX (i_bex)
    // derived
    parameter int PPNW  = PAW - 12,
    parameter int VPNW  = VAW - 12,
    parameter int WI    = $clog2(WAYS),
    parameter int SI    = $clog2(SETS),
    parameter int TI    = $clog2(TLBN),
    parameter int QI    = $clog2(SQN)
)(
    input  logic             clk,
    input  logic             rst_n,
    // a load from the register read stage (registered here: EX starts at these flip-flops)
    input  logic             i_v,
    input  logic [63:0]      i_base,
    input  logic [11:0]      i_imm,
    input  logic [1:0]       i_size,     // 0 byte, 1 half, 2 word, 3 double
    input  logic             i_sgn,      // sign-extend
    input  logic [SQN-1:0]   i_sqold,    // the store queue entries older than the load
    input  logic [TAGW-1:0]  i_tag,
    input  logic [63:0]      i_bex,      // EXB: the base, in EX
    output logic [63:0]      x_va,       // the address, in EX
    input  logic             bare,       // the DTLB not used: the page is the address's
    input  logic             um,         // translated as U mode's, mstatus.SUM, MXR (registers)
    input  logic             sum,
    input  logic             mxr,
    input  logic [1:0]       a_nc,       // M1's address is none: {an access fault, a page fault}
    output logic [1:0]       b_flt,      // M2's load faults
    input  logic             b_cf,       // M2's load waits for a vector store (P2 V2): no hit, no miss, nothing forwarded
    // the loads of each stage, and their kill
    output logic [2:0]       st_v,       // EX, M1, M2
    output logic [2:0][TAGW-1:0] st_tag,
    input  logic             k_ex,
    input  logic             k_m1,
    input  logic             k_m2,
    input  logic             in_v,
    input  logic             in_l,
    input  logic [63:0]      in_d,
    input  logic [TAGW-1:0]  in_tag,
    output logic             n_v,
    output logic [TAGW-1:0]  n_tag,
    // result
    output logic             o_v,
    output logic             o_ok,
    output logic             o_miss,
    output logic             o_rp,
    output logic             o_tlbm,
    output logic             o_late,
    output logic [63:0]      o_data,
    output logic [PAW-1:0]   o_pa,
    output logic [TAGW-1:0]  o_tag,
    // the late result of a forwarded load (LU 3)
    output logic             o2_v,
    output logic             o2_ok,
    output logic             o2_rp,
    output logic [63:0]      o2_data,
    output logic [TAGW-1:0]  o2_tag,
    // D$ data and tags
    input  logic             cw_v,
    input  logic [WI-1:0]    cw_way,
    input  logic [8:0]       cw_addr,    // set and word: PA[11:3]
    input  logic [7:0]       cw_be,
    input  logic [63:0]      cw_data,
    input  logic             tw_v,
    input  logic [WI-1:0]    tw_way,
    input  logic [SI-1:0]    tw_set,
    input  logic [PPNW-1:0]  tw_ppn,
    input  logic             tw_valid,
    // DTLB (4 KB an entry)
    input  logic             tlb_fl,
    input  logic             tlbw_v,
    input  logic [TI-1:0]    tlbw_idx,
    input  logic [VPNW-1:0]  tlbw_vpn,
    input  logic [PPNW-1:0]  tlbw_ppn,
    input  logic             tlbw_valid,
    input  logic [6:0]       tlbw_perm,
    input  logic [VPNW-1:0]  s_vpn,      // the stores' look-up
    output logic             s_hit,
    output logic [PPNW-1:0]  s_ppn,
    output logic [6:0]       s_perm,
    // store queue
    input  logic             sqa_v,
    input  logic [QI-1:0]    sqa_idx,
    input  logic             sqa2_v,
    input  logic [QI-1:0]    sqa2_idx,
    input  logic [SQN-1:0]   sqf,
    input  logic             sqw_v,
    input  logic [QI-1:0]    sqw_idx,
    input  logic [11:3]      sqw_pa,
    input  logic [7:0]       sqw_be,
    input  logic [63:0]      sqw_data,
    input  logic             sqw_dv,     // with its data (P1 S2.4: else the address alone, the data in a later sqw_*)
    input  logic             sqt_v,      // its page (sqw_pa: the page's offset alone is used)
    input  logic [QI-1:0]    sqt_idx,
    input  logic [PPNW-1:0]  sqt_ppn,
    input  logic             sqc_v,
    input  logic [QI-1:0]    sqc_idx
);
    initial assert (LU == 3 || LU == 4) else $error("M4_LDP: LU must be 3 or 4");

    //-----------------------------------------------------------------------
    // helpers
    //-----------------------------------------------------------------------
    function automatic logic [63:0] align(input logic [63:0] w, input logic [2:0] off,
                                          input logic [1:0] size, input logic sgn);
        logic [63:0] s;
        s = w >> {off, 3'b000};
        case (size)
            2'd0:    align = {{56{sgn & s[7]}},  s[7:0]};
            2'd1:    align = {{48{sgn & s[15]}}, s[15:0]};
            2'd2:    align = {{32{sgn & s[31]}}, s[31:0]};
            default: align = s;
        endcase
    endfunction
    function automatic logic [7:0] bmask(input logic [2:0] off, input logic [1:0] size);
        logic [7:0] m;
        case (size)
            2'd0:    m = 8'h01;
            2'd1:    m = 8'h03;
            2'd2:    m = 8'h0f;
            default: m = 8'hff;
        endcase
        bmask = m << off;
    endfunction

    //-----------------------------------------------------------------------
    // state: tags, DTLB, store queue
    //-----------------------------------------------------------------------
    logic [SETS-1:0]  tagv [WAYS];
    logic [VPNW-1:0]  t_vpn [TLBN];
    logic [PPNW-1:0]  t_ppn [TLBN];
    logic [TLBN-1:0]  t_v;
    logic [6:0]       t_perm [TLBN];
    logic [SQN-1:0]   q_v, q_av;           // allocated, address valid
    logic [SQN-1:0]   q_tv;                // its page is there
    logic [SQN-1:0]   q_dv;                // (with q_av) its data too: a load it overlaps replays before that
    logic [PAW-1:3]   q_pa [SQN];
    logic [7:0]       q_be [SQN];
    logic [63:0]      q_d  [SQN];
    logic [SQN-1:0]   q_y  [SQN];          // q_y[i][j]: j younger than i

    //-----------------------------------------------------------------------
    // EX: registered inputs, AGU
    //-----------------------------------------------------------------------
    logic             ex_v, ex_sgn;
    logic [63:0]      ex_base;
    logic [11:0]      ex_imm;
    logic [1:0]       ex_size;
    logic [SQN-1:0]   ex_sqold;
    logic [TAGW-1:0]  ex_tag;
    logic [63:0]      ex_va;
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) ex_v <= 1'b0;
        else        ex_v <= i_v;
    end
    always_ff @(posedge clk) begin
        ex_base <= i_base; ex_imm <= i_imm; ex_size <= i_size; ex_sgn <= i_sgn;
        ex_sqold <= i_sqold; ex_tag <= i_tag;
    end
    assign x_va  = ex_va;
    assign ex_va = (EXB ? i_bex : ex_base) + {{52{ex_imm[11]}}, ex_imm};

    //-----------------------------------------------------------------------
    // data blocks: read at the end of EX with the AGU's low bits;
    // rd is valid in M1 (LU 3) or M2 (LU 4, the output register)
    //-----------------------------------------------------------------------
    logic [63:0] rd [WAYS];
    for (genvar w = 0; w < WAYS; w++) begin : g_way
        (* ram_style = "block" *) logic [63:0] mem [512];
        always_ff @(posedge clk) begin
            if (cw_v && cw_way == WI'(w))
                for (int b = 0; b < 8; b++)
                    if (cw_be[b]) mem[cw_addr][b*8 +: 8] <= cw_data[b*8 +: 8];
        end
        logic [63:0] q;
        always_ff @(posedge clk) q <= mem[ex_va[11:3]];
        if (LU == 4) begin : g_reg
            logic [63:0] q2;
            always_ff @(posedge clk) q2 <= q;     // the block RAM's output register
            assign rd[w] = q2;
        end else begin : g_noreg
            assign rd[w] = q;
        end
    end

    //-----------------------------------------------------------------------
    // M1: DTLB, tags, S1 (and, LU 3, the alignment of each way)
    //-----------------------------------------------------------------------
    logic             a_v, a_sgn;
    logic [VAW-1:0]   a_va;
    logic [1:0]       a_size;
    logic [SQN-1:0]   a_sqold;
    logic [TAGW-1:0]  a_tag;
    logic [7:0]       a_lm;                // its bytes, made in EX from the adder's low bits (P1 8.25)
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) a_v <= 1'b0;
        else        a_v <= ex_v & ~k_ex;
    end
    always_ff @(posedge clk) begin
        a_va <= ex_va[VAW-1:0]; a_size <= ex_size; a_sgn <= ex_sgn; a_sqold <= ex_sqold; a_tag <= ex_tag;
        a_lm <= bmask(ex_va[2:0], ex_size);
    end

    // DTLB
    logic [TLBN-1:0] th;
    logic [PPNW-1:0] tppn;
    logic [6:0]      tprm;
    logic [1:0]      a_flt;
    logic            a_tr, a_hit;         // translated; its page is there
    always_comb begin
        tppn = '0; tprm = '0;
        for (int i = 0; i < TLBN; i++) begin
            th[i] = t_v[i] & (t_vpn[i] == a_va[VAW-1:12]);
            if (th[i]) begin tppn = tppn | t_ppn[i]; tprm = tprm | t_perm[i]; end
        end
        if (bare) tppn = PPNW'(a_va[VAW-1:12]);
        a_tr  = ~bare & ~in_v;
        a_hit = |th;
        a_flt = tlb_chk(tprm, 1'b0, 1'b0, um, sum, mxr);
        a_flt = (|a_nc) ? a_nc : a_flt & {2{a_hit & ~bare}};
    end
    always_comb begin
        logic h;
        s_hit = 1'b0; s_ppn = '0; s_perm = '0;
        for (int i = 0; i < TLBN; i++) begin
            h = t_v[i] & (t_vpn[i] == s_vpn);
            s_hit = s_hit | h;
            if (h) begin s_ppn = s_ppn | t_ppn[i]; s_perm = s_perm | t_perm[i]; end
        end
    end

    // tags of the set: one LUT RAM a way (a 2-D array became 14k flip-flops in
    // Vivado, 2026-12-07)
    logic [PPNW-1:0] tg  [WAYS];
    logic [WAYS-1:0] tgv;
    for (genvar w = 0; w < WAYS; w++) begin : g_tag
        (* ram_style = "distributed" *) logic [PPNW-1:0] tm [SETS];
        always_ff @(posedge clk) if (tw_v && tw_way == WI'(w)) tm[tw_set] <= tw_ppn;
        assign tg[w]  = tm[a_va[11:6]];
        assign tgv[w] = tagv[w][a_va[11:6]];
    end

    // S1: the entries whose page offset matches and whose bytes overlap; which cover
    logic [SQN-1:0] sm, cov;
    always_comb begin
        for (int i = 0; i < SQN; i++) begin
            sm[i]  = q_v[i] & q_av[i] & a_sqold[i] & (q_pa[i][11:3] == a_va[11:3]) & (|(q_be[i] & a_lm));
            cov[i] = ((q_be[i] & a_lm) == a_lm) & q_dv[i];
        end
    end

    // each way's word aligned, in M1 (LU 3) or M2 (LU 4)
    logic [63:0] al [WAYS];

    //-----------------------------------------------------------------------
    // M2: S2 (and, LU 3, the tag compare and the result without forwarding;
    // LU 4, the alignment of each way)
    //-----------------------------------------------------------------------
    logic             b_v, b_sgn, b_tlbh, b_tm, b_fany;      // b_tlbh: translated and allowed; b_tm: the DTLB's miss
    logic [VAW-1:0]   b_va;
    logic [1:0]       b_size;
    logic [TAGW-1:0]  b_tag;
    logic [PPNW-1:0]  b_tg [WAYS];
    logic [WAYS-1:0]  b_tgv;
    logic [PPNW-1:0]  b_ppn;
    logic [SQN-1:0]   b_sm, b_cov;
    logic             b_in;                // in_d's, a hit
    logic [63:0]      b_ind;               // (0 without it: one more way of the select)
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) b_v <= 1'b0;
        else        b_v <= (a_v & ~k_m1) | in_v;
    end
    always_ff @(posedge clk) begin
        b_va <= a_va; b_size <= a_size; b_sgn <= a_sgn; b_tag <= in_v ? in_tag : a_tag;
        b_tg <= tg; b_tgv <= tgv & ~{WAYS{in_v | in_l}};
        b_in <= in_v | in_l; b_ind <= (in_v | in_l) ? in_d : 64'd0;
        b_tlbh <= in_v | (~(|a_nc) & (bare | (a_hit & ~(|a_flt)))); b_ppn <= tppn;
        b_tm <= a_tr & ~a_hit & ~(|a_nc); b_flt <= a_flt & {2{~in_v}};
        b_sm <= sm; b_cov <= cov; b_fany <= (|sm) & ~in_v;
    end

    // the stages' loads; M2's announced (n_*) and killed (bk_v: what goes on)
    logic bk_v;
    assign bk_v = b_v & ~k_m2;
    assign st_v = {b_v, a_v, ex_v};
    assign st_tag = {b_tag, a_tag, ex_tag};
    assign n_v = bk_v;
    assign n_tag = b_tag;

    // S2: the youngest older match, its word and page, whether it covers
    logic [SQN-1:0]  ss;
    logic [63:0]     fw;
    logic [PPNW-1:0] fppn;
    logic            fcov;
    always_comb begin
        fw = '0; fppn = '0;
        for (int i = 0; i < SQN; i++) begin
            ss[i] = b_sm[i] & ~(|(b_sm & q_y[i]));
            if (ss[i]) begin
                fw   = fw   | q_d[i];
                fppn = fppn | q_pa[i][PAW-1:12];
            end
        end
        fcov = |(ss & b_cov & q_tv);
    end

    // the tag compare and way select (M2 for LU 3, M3 for LU 4)
    logic [WAYS-1:0] hw;
    logic [63:0]     hd;
    logic            hit;

    //-----------------------------------------------------------------------
    // M3: S3 (and, LU 4, the tag compare and the result)
    //-----------------------------------------------------------------------
    logic             c_v, c_sgn, c_tlbh, c_tm, c_fany, c_fcov;
    logic [VAW-1:0]   c_va;
    logic [1:0]       c_size;
    logic [TAGW-1:0]  c_tag;
    logic [PPNW-1:0]  c_ppn, c_fppn;
    logic [63:0]      c_fw;
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) c_v <= 1'b0;
        else        c_v <= bk_v;
    end
    always_ff @(posedge clk) begin
        c_va <= b_va; c_size <= b_size; c_sgn <= b_sgn; c_tag <= b_tag;
        c_tlbh <= b_tlbh; c_tm <= b_tm; c_ppn <= b_ppn;
        c_fany <= b_fany; c_fcov <= fcov; c_fw <= fw; c_fppn <= fppn;
    end
    logic [63:0] fd;
    logic        pam;
    always_comb begin
        fd  = align(c_fw, c_va[2:0], c_size, c_sgn);
        pam = (c_fppn == c_ppn);
    end

    if (LU == 3) begin : g_lu3
        // align in M1, compare in M2
        logic [63:0] b_al [WAYS];
        always_comb for (int w = 0; w < WAYS; w++) al[w] = align(rd[w], a_va[2:0], a_size, a_sgn);
        always_ff @(posedge clk) b_al <= al;
        always_comb begin
            hd = b_ind;
            for (int w = 0; w < WAYS; w++) begin
                hw[w] = b_tgv[w] & (b_tg[w] == b_ppn);
                if (hw[w]) hd = hd | b_al[w];
            end
            hit = (|hw) | b_in;
        end
        // the result of M2; a forwarding store makes it late
        always_ff @(posedge clk or negedge rst_n) begin
            if (!rst_n) begin
                o_v <= 1'b0; o_ok <= 1'b0; o_miss <= 1'b0; o_rp <= 1'b0; o_tlbm <= 1'b0; o_late <= 1'b0;
            end else begin
                o_v    <= bk_v;
                o_tlbm <= bk_v & b_tm;
                o_late <= bk_v &  b_tlbh &  b_fany & ~b_cf;
                o_ok   <= bk_v &  b_tlbh & ~b_fany &  hit & ~(b_cf & ~b_in);
                o_miss <= bk_v &  b_tlbh & ~b_fany & ~hit & ~b_cf;
                o_rp   <= 1'b0;
            end
        end
        always_ff @(posedge clk) begin
            o_data <= hd;
            o_pa   <= {b_ppn, b_va[11:0]};
            o_tag  <= b_tag;
        end
        // the late result of M3
        always_ff @(posedge clk or negedge rst_n) begin
            if (!rst_n) begin
                o2_v <= 1'b0; o2_ok <= 1'b0; o2_rp <= 1'b0;
            end else begin
                o2_v  <= c_v & c_tlbh & c_fany;
                o2_ok <= c_v & c_tlbh & c_fany &  (c_fcov & pam);
                o2_rp <= c_v & c_tlbh & c_fany & ~(c_fcov & pam);
            end
        end
        always_ff @(posedge clk) begin
            o2_data <= fd;
            o2_tag  <= c_tag;
        end
    end else begin : g_lu4
        // align in M2, compare in M3
        logic [63:0]     c_al [WAYS];
        logic [PPNW-1:0] c_tg [WAYS];
        logic [WAYS-1:0] c_tgv;
        always_comb for (int w = 0; w < WAYS; w++) al[w] = align(rd[w], b_va[2:0], b_size, b_sgn);
        always_ff @(posedge clk) begin
            c_al <= al; c_tg <= b_tg; c_tgv <= b_tgv;
        end
        always_comb begin
            hd = '0;
            for (int w = 0; w < WAYS; w++) begin
                hw[w] = c_tgv[w] & (c_tg[w] == c_ppn);
                if (hw[w]) hd = hd | c_al[w];
            end
            hit = |hw;
        end
        always_ff @(posedge clk or negedge rst_n) begin
            if (!rst_n) begin
                o_v <= 1'b0; o_ok <= 1'b0; o_miss <= 1'b0; o_rp <= 1'b0; o_tlbm <= 1'b0; o_late <= 1'b0;
            end else begin
                o_v    <= c_v;
                o_tlbm <= c_v & c_tm;
                o_rp   <= c_v &  c_tlbh &  c_fany & ~(c_fcov & pam);
                o_ok   <= c_v &  c_tlbh & (c_fany ? (c_fcov & pam) : hit);
                o_miss <= c_v &  c_tlbh & ~c_fany & ~hit;
                o_late <= 1'b0;
            end
        end
        always_ff @(posedge clk) begin
            o_data <= c_fany ? fd : hd;
            o_pa   <= {c_ppn, c_va[11:0]};
            o_tag  <= c_tag;
        end
        assign o2_v = 1'b0; assign o2_ok = 1'b0; assign o2_rp = 1'b0;
        assign o2_data = '0; assign o2_tag = '0;
    end

    //-----------------------------------------------------------------------
    // writes: tags, DTLB, store queue
    //-----------------------------------------------------------------------
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            for (int w = 0; w < WAYS; w++) tagv[w] <= '0;
            t_v <= '0; q_v <= '0; q_av <= '0;
            for (int i = 0; i < SQN; i++) q_y[i] <= '0;
        end else begin
            if (tw_v) tagv[tw_way][tw_set] <= tw_valid;
            if (tlb_fl)      t_v <= '0;
            else if (tlbw_v) t_v[tlbw_idx] <= tlbw_valid;
            if (sqa_v) begin
                q_v[sqa_idx]  <= 1'b1;
                q_av[sqa_idx] <= 1'b0;
                q_y[sqa_idx]  <= '0;
                for (int i = 0; i < SQN; i++) if (q_v[i]) q_y[i][sqa_idx] <= 1'b1;
            end
            if (sqa2_v) begin
                q_v[sqa2_idx]  <= 1'b1;
                q_av[sqa2_idx] <= 1'b0;
                q_y[sqa2_idx]  <= '0;
                for (int i = 0; i < SQN; i++) if (q_v[i] || (sqa_v && sqa_idx == QI'(i))) q_y[i][sqa2_idx] <= 1'b1;
            end
            if (sqw_v) q_av[sqw_idx] <= 1'b1;
            if (sqc_v) begin
                q_v[sqc_idx]  <= 1'b0;
                for (int i = 0; i < SQN; i++) q_y[i][sqc_idx] <= 1'b0;
            end
            for (int j = 0; j < SQN; j++)
                if (sqf[j]) begin
                    q_v[j] <= 1'b0;
                    for (int i = 0; i < SQN; i++) q_y[i][j] <= 1'b0;
                end
        end
    end
    always_ff @(posedge clk) begin
        if (tlbw_v) begin t_vpn[tlbw_idx] <= tlbw_vpn; t_ppn[tlbw_idx] <= tlbw_ppn; t_perm[tlbw_idx] <= tlbw_perm; end
        if (sqw_v)  begin q_pa[sqw_idx][11:3] <= sqw_pa; q_be[sqw_idx] <= sqw_be; q_d[sqw_idx] <= sqw_data; q_dv[sqw_idx] <= sqw_dv; end
        if (sqt_v)  q_pa[sqt_idx][PAW-1:12] <= sqt_ppn;
        if (sqt_v)   q_tv[sqt_idx]  <= 1'b1;
        if (sqa_v)   q_tv[sqa_idx]  <= 1'b0;
        if (sqa2_v)  q_tv[sqa2_idx] <= 1'b0;
    end

`ifndef SYNTHESIS
    // an entry is free when it is given out: else q_y[i][i] is set and no load is ever forwarded its store
    always_ff @(posedge clk) if (rst_n) begin
        if (sqa_v  && q_v[sqa_idx])  $error("M4_LDP: the store queue's entry %0d given out while in use", sqa_idx);
        if (a_v && a_tr && !$onehot0(th)) $error("M4_LDP: a page twice in the DTLB");
        if (sqa2_v && q_v[sqa2_idx]) $error("M4_LDP: the store queue's entry %0d given out while in use (the second)", sqa2_idx);
    end
`endif

endmodule
