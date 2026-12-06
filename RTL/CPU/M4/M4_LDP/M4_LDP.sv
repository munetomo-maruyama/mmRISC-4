`timescale 1ns/1ps
//---------------------------------------------------------------------------
// M4_LDP : mmRISC-4's load pipe with the L1 D$ hit path (P0 prototype, loop 3)
//
// D$ 32 KB, 8 ways of 4 KB (= a page): virtually indexed with the page
// offset only, physically tagged, the tag is the physical page number
// (PA[PAW-1:12]): no synonyms, and the tag compare needs no index bits.
// 64-byte lines, 64 sets; the data array is 8 blocks of 512 x 64 bits
// (one RAMB36 a way), read all 8 ways at once.
//
// Stages (LU = load-use, issue to dependent issue):
//
//   LU = 3:
//   EX  AGU base + imm; the low bits address the block RAMs directly
//   M1  block RAM out (no output register); each way's word aligned and
//       extended; DTLB (fully associative CAM) -> PPN; the 8 tags read
//       (LUT RAM); store queue searched by the page offset (youngest older
//       store that overlaps, by an age matrix), its word and mask taken
//   M2  tag == PPN for the 8 ways -> way select; the forwarded word aligned;
//       the forwarding store's page checked; the result
//   -> o_* registered (the bypass takes them as M2's result)
//
//   LU = 4: a register after the block RAMs (DOB_REG); the alignment and the
//       M1 work one stage later (M1 RAM, M2 align / TLB / tags / SQ, M3 select)
//
// Results: o_ok (data valid: a hit, or a store covering all the bytes),
// o_miss (no forwarding store, no hit: a refill is needed), o_rp (replay:
// a store overlaps but does not cover, or its page differs), o_tlbm (DTLB
// miss). The data is meaningful with o_ok only.
//
// Write ports (from outside, as the core's store commit and refill would):
// cw_* writes bytes of one 64-bit word of a way; tw_* writes a tag; tlbw_*
// an entry of the DTLB; the store queue: sqa_* allocates an entry (it is
// younger than every valid one), sqw_* gives its address, mask and data,
// sqc_* frees it.
//---------------------------------------------------------------------------
module M4_LDP #(
    parameter int LU    = 3,       // 3 or 4
    parameter int WAYS  = 8,
    parameter int SETS  = 64,      // 64-byte lines: 4 KB a way
    parameter int PAW   = 40,      // physical address bits
    parameter int VAW   = 39,      // Sv39
    parameter int TLBN  = 32,
    parameter int SQN   = 16,
    parameter int TAGW  = 8,       // a tag carried along (destination register etc.)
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
    // result
    output logic             o_v,
    output logic             o_ok,
    output logic             o_miss,
    output logic             o_rp,
    output logic             o_tlbm,
    output logic [63:0]      o_data,
    output logic [PAW-1:0]   o_pa,
    output logic [TAGW-1:0]  o_tag,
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
    // DTLB (4 KB pages in this prototype)
    input  logic             tlbw_v,
    input  logic [TI-1:0]    tlbw_idx,
    input  logic [VPNW-1:0]  tlbw_vpn,
    input  logic [PPNW-1:0]  tlbw_ppn,
    input  logic             tlbw_valid,
    // store queue
    input  logic             sqa_v,
    input  logic [QI-1:0]    sqa_idx,
    input  logic             sqw_v,
    input  logic [QI-1:0]    sqw_idx,
    input  logic [PAW-1:3]   sqw_pa,
    input  logic [7:0]       sqw_be,
    input  logic [63:0]      sqw_data,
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
    // state: data blocks, tags, DTLB, store queue
    //-----------------------------------------------------------------------
    logic [PPNW-1:0]  tagm [WAYS][SETS];
    logic [SETS-1:0]  tagv [WAYS];
    logic [VPNW-1:0]  t_vpn [TLBN];
    logic [PPNW-1:0]  t_ppn [TLBN];
    logic [TLBN-1:0]  t_v;
    logic [SQN-1:0]   q_v, q_av;           // allocated, address valid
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
    assign ex_va = ex_base + {{52{ex_imm[11]}}, ex_imm};

    //-----------------------------------------------------------------------
    // data blocks: read at the end of EX with the AGU's low bits
    //-----------------------------------------------------------------------
    logic [63:0] rd   [WAYS];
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
    // M1 (LU 4: M2): registered EX state; align, DTLB, tags, store queue
    //-----------------------------------------------------------------------
    logic             a_v, a_sgn;
    logic [VAW-1:0]   a_va;
    logic [1:0]       a_size;
    logic [SQN-1:0]   a_sqold;
    logic [TAGW-1:0]  a_tag;
    if (LU == 4) begin : g_a4
        logic             p_v, p_sgn;
        logic [VAW-1:0]   p_va;
        logic [1:0]       p_size;
        logic [SQN-1:0]   p_sqold;
        logic [TAGW-1:0]  p_tag;
        always_ff @(posedge clk or negedge rst_n) begin
            if (!rst_n) begin p_v <= 1'b0; a_v <= 1'b0; end
            else        begin p_v <= ex_v; a_v <= p_v; end
        end
        always_ff @(posedge clk) begin
            p_va <= ex_va[VAW-1:0]; p_size <= ex_size; p_sgn <= ex_sgn; p_sqold <= ex_sqold; p_tag <= ex_tag;
            a_va <= p_va; a_size <= p_size; a_sgn <= p_sgn; a_sqold <= p_sqold; a_tag <= p_tag;
        end
    end else begin : g_a3
        always_ff @(posedge clk or negedge rst_n) begin
            if (!rst_n) a_v <= 1'b0;
            else        a_v <= ex_v;
        end
        always_ff @(posedge clk) begin
            a_va <= ex_va[VAW-1:0]; a_size <= ex_size; a_sgn <= ex_sgn; a_sqold <= ex_sqold; a_tag <= ex_tag;
        end
    end

    // each way's word aligned
    logic [63:0] al [WAYS];
    always_comb for (int w = 0; w < WAYS; w++) al[w] = align(rd[w], a_va[2:0], a_size, a_sgn);

    // DTLB
    logic [TLBN-1:0] th;
    logic [PPNW-1:0] tppn;
    always_comb begin
        tppn = '0;
        for (int i = 0; i < TLBN; i++) begin
            th[i] = t_v[i] & (t_vpn[i] == a_va[VAW-1:12]);
            if (th[i]) tppn = tppn | t_ppn[i];
        end
    end

    // tags of the set
    logic [PPNW-1:0] tg  [WAYS];
    logic [WAYS-1:0] tgv;
    always_comb for (int w = 0; w < WAYS; w++) begin
        tg[w]  = tagm[w][a_va[11:6]];
        tgv[w] = tagv[w][a_va[11:6]];
    end

    // store queue: the youngest older store whose bytes overlap, by the page offset
    logic [7:0]     lm;
    logic [SQN-1:0] sm, ss;
    logic [63:0]    fw;
    logic [7:0]     fbe;
    logic [PPNW-1:0] fppn;
    always_comb begin
        lm = bmask(a_va[2:0], a_size);
        for (int i = 0; i < SQN; i++)
            sm[i] = q_v[i] & q_av[i] & a_sqold[i] & (q_pa[i][11:3] == a_va[11:3]) & (|(q_be[i] & lm));
        fw = '0; fbe = '0; fppn = '0;
        for (int i = 0; i < SQN; i++) begin
            ss[i] = sm[i] & ~(|(sm & q_y[i]));
            if (ss[i]) begin
                fw   = fw   | q_d[i];
                fbe  = fbe  | q_be[i];
                fppn = fppn | q_pa[i][PAW-1:12];
            end
        end
    end

    //-----------------------------------------------------------------------
    // M2 (LU 4: M3): tag compare, way select, forwarding, result
    //-----------------------------------------------------------------------
    logic             b_v, b_sgn, b_tlbh, b_fany, b_fcov;
    logic [VAW-1:0]   b_va;
    logic [1:0]       b_size;
    logic [TAGW-1:0]  b_tag;
    logic [63:0]      b_al [WAYS];
    logic [PPNW-1:0]  b_tg [WAYS];
    logic [WAYS-1:0]  b_tgv;
    logic [PPNW-1:0]  b_ppn, b_fppn;
    logic [63:0]      b_fw;
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) b_v <= 1'b0;
        else        b_v <= a_v;
    end
    always_ff @(posedge clk) begin
        b_va <= a_va; b_size <= a_size; b_sgn <= a_sgn; b_tag <= a_tag;
        b_al <= al; b_tg <= tg; b_tgv <= tgv;
        b_tlbh <= |th; b_ppn <= tppn;
        b_fany <= |sm; b_fcov <= ((fbe & lm) == lm); b_fw <= fw; b_fppn <= fppn;
    end

    logic [WAYS-1:0] hw;
    logic [63:0]     hd, fd;
    logic            hit, pam;
    always_comb begin
        hd = '0;
        for (int w = 0; w < WAYS; w++) begin
            hw[w] = b_tgv[w] & (b_tg[w] == b_ppn);
            if (hw[w]) hd = hd | b_al[w];
        end
        hit = |hw;
        fd  = align(b_fw, b_va[2:0], b_size, b_sgn);
        pam = (b_fppn == b_ppn);
    end

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            o_v <= 1'b0; o_ok <= 1'b0; o_miss <= 1'b0; o_rp <= 1'b0; o_tlbm <= 1'b0;
        end else begin
            o_v    <= b_v;
            o_tlbm <= b_v & ~b_tlbh;
            o_rp   <= b_v &  b_tlbh &  b_fany & ~(b_fcov & pam);
            o_ok   <= b_v &  b_tlbh & (b_fany ? (b_fcov & pam) : hit);
            o_miss <= b_v &  b_tlbh & ~b_fany & ~hit;
        end
    end
    always_ff @(posedge clk) begin
        o_data <= b_fany ? fd : hd;
        o_pa   <= {b_ppn, b_va[11:0]};
        o_tag  <= b_tag;
    end

    //-----------------------------------------------------------------------
    // writes: tags, DTLB, store queue
    //-----------------------------------------------------------------------
    always_ff @(posedge clk) begin
        if (tw_v) tagm[tw_way][tw_set] <= tw_ppn;
    end
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            for (int w = 0; w < WAYS; w++) tagv[w] <= '0;
            t_v <= '0; q_v <= '0; q_av <= '0;
            for (int i = 0; i < SQN; i++) q_y[i] <= '0;
        end else begin
            if (tw_v) tagv[tw_way][tw_set] <= tw_valid;
            if (tlbw_v) t_v[tlbw_idx] <= tlbw_valid;
            if (sqa_v) begin
                q_v[sqa_idx]  <= 1'b1;
                q_av[sqa_idx] <= 1'b0;
                q_y[sqa_idx]  <= '0;
                for (int i = 0; i < SQN; i++) if (q_v[i]) q_y[i][sqa_idx] <= 1'b1;
            end
            if (sqw_v) q_av[sqw_idx] <= 1'b1;
            if (sqc_v) begin
                q_v[sqc_idx]  <= 1'b0;
                for (int i = 0; i < SQN; i++) q_y[i][sqc_idx] <= 1'b0;
            end
        end
    end
    always_ff @(posedge clk) begin
        if (tlbw_v) begin t_vpn[tlbw_idx] <= tlbw_vpn; t_ppn[tlbw_idx] <= tlbw_ppn; end
        if (sqw_v)  begin q_pa[sqw_idx] <= sqw_pa; q_be[sqw_idx] <= sqw_be; q_d[sqw_idx] <= sqw_data; end
    end

endmodule
