`timescale 1ns/1ps
//---------------------------------------------------------------------------
// M4_EXU : mmRISC-4's integer register file, bypass and ALUs
//          (P0 prototype, loop 2; Plan/P0_J.md 2.10)
//
// Stages RF and EX of the 3 ALU ports and the reads of the 2 memory ports
// (Doc/TARGET_SPEC_J.md 4.2, 4.3):
//
//   RF   the register file read at the source tags (registered by the issue
//        stage), the RF-stage bypass, the EX-stage bypass's selection, the
//        operation decoded; all into registers
//   EX   a one-hot 5-to-1 mux (r_ex of the 3 ALUs, the load result, the
//        operand register) -> ALU -> r_ex
//
// The loop that must close in one cycle is
//
//   r_ex -> EX's mux (2 LUT levels) -> M4_ALU (adder: carry chain; rotation:
//   3 levels; the last level 1) -> r_ex
//
// A result is written into the register file a cycle after it is in r_ex
// (from r_ex, so that the write's fan-out, 3 copies of the file, is not in
// the loop). How a source gets its value, with T the cycle a result is in r_ex
// (the producer in EX at T - 1):
//   consumer in EX at T        EX's mux takes r_ex (selected in RF at T - 1)
//   consumer in RF at T        the RF-stage bypass takes r_ex (being written)
//   consumer in RF at T + 1    the register file
//
// Write ports (4): w = 0..2 the ALUs' r_ex, w = 3 the load result. ALU 0's
// write also carries the results from outside (x0_*: multiply, divide,
// system, the slow ALU), in a cycle in which ALU 0's own µop writes nothing
// (the scheduler's business). The load result and x0 are announced a cycle
// ahead (ld_nv / ld_nt, x0_nv / x0_nt), as the scheduler knows them. An x0
// µop goes through ALU 0's RF and EX writing nothing; its operands leave
// after EX's mux (x0_op, P1 S1.3).
//
// Read ports (9): r = 2p + k for ALU p's source k, then 6 the load's base,
// 7 the store's base, 8 the store's data. The memory ports' operands leave
// after EX's mux (mop, combinational in EX: the AGU is M4_LDP's).
//
// The register file: one bank per write port (LUT RAM, NREG = 64 + NH),
// XOR-based (LaForest and Steffan, FPGA 2012): a register's value is the XOR
// of the banks at it, so a read is the banks' reads and one XOR; write port w
// writes into its bank its value XOR the other banks at that register (read
// in the cycle of the write, from the write group).
// The v1 had a live value table (LVT, FFs, as mmRISC-3's OOO_PRF2): its 96:1
// lookup in front of the bank select made the RF stage 7 LUT levels, 61.6 MHz
// in openXC7 (P0_J.md 2.10). The read ports are in groups of 3, and every
// group, and the write group (the 3 other write ports' registers), has its
// own copy of the banks and its own registers of the write addresses (a copy
// of a bank with 3 reads and one write is one RAM64M per bit). Register 0 is not special: whoever reads
// x0 has use = 0 and its constant (0).
//
// Jumps (P1 S1.2): a µop with rf_jmp writes rf_link (pc + its length, from
// the issue stage) through the ALU's extra, the ALU's own units off; its adder
// still adds the operands, so a jalr (a = rs1, b = its offset) has its target
// in br_s at EX + 1 (a jal's sum is not used). Conditional branches compare
// with rf_br on ports 0 .. NBR-1 as before.
//
// The ports are packed arrays (Verilator 5.020 does not re-evaluate logic fed
// by an element of an unpacked input array that a bench writes).
//---------------------------------------------------------------------------
module M4_EXU #(
    parameter int NREG = 96,
    parameter int TAGW = 7,
    parameter int NA   = 3,        // ALU ports
    parameter int NBR  = 2,        // ALU ports 0 .. NBR-1 also compare branches
    parameter int NM   = 3         // memory reads: load base, store base, store data
) (
    input  logic                    clk,
    input  logic                    rst_n,

    // ---- RF stage, ALU ports (registered by the issue stage)
    input  logic [NA-1:0]           rf_v,
    input  logic [NA-1:0][5:0]      rf_op,   // mmRISC-3's OOO_ALU encoding
    input  logic [NA-1:0]           rf_word,
    input  logic [NA-1:0]           rf_uw,
    input  logic [NA-1:0][1:0]      rf_shift,
    input  logic [NA-1:0]           rf_wr,
    input  logic [NA-1:0][TAGW-1:0] rf_dst,
    input  logic [NA-1:0]           rf_br,
    input  logic [NA-1:0][2:0]      rf_brop,
    input  logic [NA-1:0]           rf_jmp,          // jal / jalr: the result is rf_link
    input  logic [NA-1:0][63:0]     rf_link,
    input  logic [NA-1:0][1:0]      rf_use,          // the source is a register
    input  logic [NA-1:0][1:0][TAGW-1:0] rf_src,
    input  logic [NA-1:0][1:0][63:0] rf_const,       // what a source not in use takes (imm, pc, 0)
    // ---- RF stage, memory reads
    input  logic [NM-1:0]           rf_muse,
    input  logic [NM-1:0][TAGW-1:0] rf_msrc,
    input  logic [NM-1:0][63:0]     rf_mconst,

    // ---- the load result: announced a cycle ahead, then registered data
    input  logic                    ld_nv,
    input  logic [TAGW-1:0]         ld_nt,
    input  logic                    ld_v,
    input  logic [TAGW-1:0]         ld_t,
    input  logic [63:0]             ld_d,
    // ---- results from outside on ALU 0's write: announced, then data (in EX)
    input  logic                    x0_nv,
    input  logic [TAGW-1:0]         x0_nt,
    input  logic [63:0]             x0_d,

    // ---- EX: the memory ports' operands after the bypass
    output logic [NM-1:0][63:0]     mop,
    // ---- EX: ALU 0's operands after the bypass (the x0 port's: a µop that
    //      writes nothing here, its unit takes them)
    output logic [1:0][63:0]        x0_op,
    // ---- r_ex: the ALU ports' results
    output logic [NA-1:0]           r_v,
    output logic [NA-1:0][TAGW-1:0] r_t,
    output logic [NA-1:0][63:0]     r_d,
    // ---- EX + 1: branches
    output logic [NA-1:0]           br_v,
    output logic [NA-1:0]           br_take,
    output logic [NA-1:0][63:0]     br_s             // EX + 1: the adder's sum (a jalr's target)
);

    localparam int NW = NA + 1;            // write ports
    localparam int NR = 2*NA + NM;         // read ports
    localparam int NG = (NR + 2) / 3;      // groups of 3 read ports
        localparam int NH = NREG - 64;
    localparam int HW = (NH > 1) ? $clog2(NH) : 1;
    localparam int NS = NW + 1;            // EX's mux: the write ports' values + the operand register

    initial begin
        assert (NREG > 64 && NREG <= 128 && (NH & (NH - 1)) == 0) else $error("M4_EXU: NREG = 64 + 2**k");
        assert (TAGW == $clog2(NREG)) else $error("M4_EXU: TAGW");
    end

    localparam logic [5:0] ALU_ADD  = 6'd0,  ALU_SUB  = 6'd1,  ALU_SLL  = 6'd2,  ALU_SLT  = 6'd3,
                           ALU_SLTU = 6'd4,  ALU_XOR  = 6'd5,  ALU_SRL  = 6'd6,  ALU_SRA  = 6'd7,
                           ALU_OR   = 6'd8,  ALU_AND  = 6'd9,  ALU_ANDN = 6'd10, ALU_ORN  = 6'd11,
                           ALU_XNOR = 6'd12, ALU_SEXTB= 6'd22, ALU_SEXTH= 6'd23, ALU_ZEXTH= 6'd24,
                           ALU_CZEQZ= 6'd27, ALU_CZNEZ= 6'd28, ALU_BEXT = 6'd32;

    //-----------------------------------------------------------------------
    // the read ports, flattened
    //-----------------------------------------------------------------------
    logic            ru [NR];
    logic [TAGW-1:0] rs [NR];
    logic [63:0]     rc [NR];
    for (genvar r = 0; r < NR; r++) begin : g_rport
        if (r < 2*NA) begin : g_alu_src
            assign ru[r] = rf_v[r/2] & rf_use[r/2][r%2];
            assign rs[r] = rf_src[r/2][r%2];
            assign rc[r] = rf_const[r/2][r%2];
        end else begin : g_mem_src
            assign ru[r] = rf_muse[r - 2*NA];
            assign rs[r] = rf_msrc[r - 2*NA];
            assign rc[r] = rf_mconst[r - 2*NA];
        end
    end

    //-----------------------------------------------------------------------
    // the writes: what goes into r_ex / the load register at the end of this
    // cycle (nw_*), and what is in them now and written at its end (w_*)
    //-----------------------------------------------------------------------
    logic [NA-1:0]   ex_v, ex_wr, ex_br;
    logic [TAGW-1:0] ex_dst [NA];
    logic [2:0]      ex_brop [NA];
    logic            x0q_v;                // x0 data arrives in this cycle
    logic [TAGW-1:0] x0q_t;

    logic [NW-1:0]   nw_v;
    logic [TAGW-1:0] nw_t [NW];
    always_comb begin
        for (int p = 0; p < NA; p++) begin
            nw_v[p] = ex_v[p] & ex_wr[p];
            nw_t[p] = ex_dst[p];
        end
        if (x0q_v) begin nw_v[0] = 1'b1; nw_t[0] = x0q_t; end
        nw_v[NA] = ld_nv;
        nw_t[NA] = ld_nt;
    end

    logic [NW-1:0]   w_v;                  // = r_v, ld_v
    logic [TAGW-1:0] w_t [NW];
    logic [63:0]     w_d [NW];
    always_comb begin
        for (int p = 0; p < NA; p++) begin
            w_v[p] = r_v[p]; w_t[p] = r_t[p]; w_d[p] = r_d[p];
        end
        w_v[NA] = ld_v; w_t[NA] = ld_t; w_d[NA] = ld_d;
    end

    // the write addresses: a copy per group of read ports and one for the
    // write group (the reads that make the written values), and in each group
    // a copy per bank (Vivado run 19: one address bit drove 588 pins of the
    // LUT RAMs). wg_t[g][b]: the addresses bank b of group g uses; in a read
    // group only its own write port's ([b]), in the write group all.
    // In the FPGA a read group has a copy of the address and of the arrays per read port (RC; Vivado
    // makes the arrays so anyhow): one bit still drove 588 pins and was run 29's worst path, all wire.
`ifdef M4_ASIC
    localparam int RC = 1;                 // (one register file with 3 read ports)
`else
    localparam int RC = 3;
`endif
    // After a reset every register is written (P1 S5): a register's value is the XOR of the banks only if
    // the copies of a bank agree, and a memory's contents are whatever they were, or differ when a reset cuts
    // into a write (it reaches the copies' v_q at different times). First every bank at each register (the
    // copies get the same word, whatever it is), then bank 0 alone, with ALU 0's result, 0 while nothing
    // runs: the value 0. 2 x NREG cycles; M4_RENAME lets nothing in until then
    logic            ini, ini2;
    logic [TAGW-1:0] ini_t;
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin ini <= 1'b1; ini2 <= 1'b0; ini_t <= '0; end
        else if (ini) begin
            ini_t <= ini_t + TAGW'(1);
            if (ini_t == TAGW'(NREG - 1)) begin ini_t <= '0; ini2 <= 1'b1; ini <= !ini2; end
        end
    logic [NW-1:0]           nw_vp;
    logic [NW-1:0][TAGW-1:0] nw_tp;
    assign nw_vp = ini ? {{NW-1{!ini2}}, 1'b1} : nw_v;
    always_comb for (int w = 0; w < NW; w++) nw_tp[w] = ini ? ini_t : nw_t[w];
    logic [NW-1:0]           wg_v [NG + 1];
    logic [NW-1:0][TAGW-1:0] wg_t [NG + 1][NW][RC];
    for (genvar g = 0; g <= NG; g++) begin : g_wa
        (* keep = "true" *) logic [NW-1:0]           v_q;
        always_ff @(posedge clk or negedge rst_n)
            if (!rst_n) v_q <= '0;
            else        v_q <= nw_vp;
        assign wg_v[g] = v_q;
        for (genvar b = 0; b < NW; b++) begin : g_b
            if (g < NG) begin : g_rg
                for (genvar c = 0; c < RC; c++) begin : g_c
                    (* keep = "true" *) logic [TAGW-1:0] t_q;
                    always_ff @(posedge clk) t_q <= nw_tp[b];
                    assign wg_t[g][b][c] = (NW*TAGW)'(t_q) << (b*TAGW);
                end
            end else begin : g_wg
                (* keep = "true" *) logic [NW-1:0][TAGW-1:0] t_q;
                always_ff @(posedge clk) t_q <= nw_tp;
                for (genvar c = 0; c < RC; c++) begin : g_c
                    assign wg_t[g][b][c] = t_q;
                end
            end
        end
    end

    //-----------------------------------------------------------------------
    // the register file (XOR-based: a register's value is the XOR of the
    // banks; write port w writes into its bank the value XOR the other
    // banks at that register, read in the write group NG)
    //-----------------------------------------------------------------------
`ifndef SYNTHESIS
    logic ini_q;
    always_ff @(posedge clk) begin
        ini_q <= rst_n && ini && ini2;
        if (rst_n && ini_q) assert (w_d[0] == '0) else $error("M4_EXU: a register not 0 after a reset");
    end
`endif
    logic [63:0] rb [NR][NW];              // read port r, bank w
    logic [63:0] wb [NW][NW];              // the write group: bank b read at write port w's register
    logic [63:0] wdat [NW];
    always_comb begin
        for (int w = 0; w < NW; w++) begin
            wdat[w] = w_d[w];
            for (int b = 0; b < NW; b++) if (b != w) wdat[w] = wdat[w] ^ wb[b][w];
        end
    end

    for (genvar g = 0; g <= NG; g++) begin : g_grp
        for (genvar w = 0; w < NW; w++) begin : g_bank
          for (genvar c = 0; c < (g < NG ? RC : 1); c++) begin : g_c
            (* ram_style = "distributed" *) logic [63:0] mem_l [64];
            (* ram_style = "distributed" *) logic [63:0] mem_h [NH];
            always_ff @(posedge clk) begin
                if (wg_v[g][w] && !wg_t[g][w][c][w][TAGW-1]) mem_l[wg_t[g][w][c][w][5:0]]   <= wdat[w];
                if (wg_v[g][w] &&  wg_t[g][w][c][w][TAGW-1]) mem_h[wg_t[g][w][c][w][HW-1:0]] <= wdat[w];
            end
            if (g < NG) begin : g_rgrp
                for (genvar j = 0; j < 3; j++) begin : g_rd
                    if (3*g + j < NR && c == j % RC) begin : g_on
                        assign rb[3*g + j][w] = rs[3*g + j][TAGW-1] ? mem_h[rs[3*g + j][HW-1:0]]
                                                                    : mem_l[rs[3*g + j][5:0]];
                    end
                end
            end else begin : g_wgrp
                for (genvar k = 0; k < NW; k++) begin : g_rd
                    if (k != w) begin : g_on
                        assign wb[w][k] = wg_t[NG][w][0][k][TAGW-1] ? mem_h[wg_t[NG][w][0][k][HW-1:0]]
                                                                  : mem_l[wg_t[NG][w][0][k][5:0]];
                    end else begin : g_off
                        assign wb[w][k] = '0;
                    end
                end
            end
          end
        end
    end

    //-----------------------------------------------------------------------
    // RF stage: the read, the RF-stage bypass, EX's selection
    //-----------------------------------------------------------------------
    logic [63:0]   opv [NR];
    logic [NS-1:0] seln [NR];               // EX's mux: write ports 0..NW-1, then the operand
    always_comb begin
        for (int r = 0; r < NR; r++) begin
            logic [63:0] x;
            logic [NW-1:0] hit;
            x = '0;
            for (int w = 0; w < NW; w++) x = x ^ rb[r][w];
            for (int w = 0; w < NW; w++) hit[w] = w_v[w] & (w_t[w] == rs[r]);
            // one-hot (a register has one writer at a time)
            opv[r] = ru[r] ? ({64{~|hit}} & x) : rc[r];
            for (int w = 0; w < NW; w++) opv[r] = opv[r] | ({64{ru[r] & hit[w]}} & w_d[w]);
            for (int w = 0; w < NW; w++)
                seln[r][w] = ru[r] & nw_v[w] & (nw_t[w] == rs[r]);
            seln[r][NW] = ~(|seln[r][NW-1:0]);
        end
    end

    logic [63:0]   opq [NR];
    always_ff @(posedge clk) opq <= opv;

    // EX's selection in 4 copies, one per 16 bits (a single copy drove 64
    // loads, 1.8 ns of route in Vivado), and r_ex in a copy of its own for
    // EX's mux (r_d also goes to the RF-stage bypass and the writes)
    localparam int NQ = 4;
    logic [NR-1:0][NS-1:0] seln_p;
    always_comb for (int r = 0; r < NR; r++) seln_p[r] = seln[r];
    logic [NR-1:0][NS-1:0] selq [NQ];
    for (genvar c = 0; c < NQ; c++) begin : g_selq
        (* keep = "true" *) logic [NR-1:0][NS-1:0] q;
        always_ff @(posedge clk) q <= seln_p;
        assign selq[c] = q;
    end
    // (r_dx: the 6 ALU operands; r_d: the 3 memory operands)
    (* keep = "true" *) logic [NA-1:0][63:0] r_dx;
    logic [63:0] wx_d [NW], wm_d [NW];
    always_comb begin
        for (int p = 0; p < NA; p++) begin wx_d[p] = r_dx[p]; wm_d[p] = r_d[p]; end
        wx_d[NA] = ld_d; wm_d[NA] = ld_d;
    end

    // EX's mux (one-hot AND-OR)
    logic [63:0] xv  [NR];
    always_comb begin
        for (int r = 0; r < NR; r++)
            for (int b = 0; b < 64; b++) begin
                xv[r][b] = selq[b/16][r][NW] & opq[r][b];
                for (int w = 0; w < NW; w++)
                    xv[r][b] = xv[r][b] | (selq[b/16][r][w] & (r < 2*NA ? wx_d[w][b] : wm_d[w][b]));
            end
    end
    for (genvar m = 0; m < NM; m++) begin : g_mop
        assign mop[m] = xv[2*NA + m];
    end
    assign x0_op[0] = xv[0];
    assign x0_op[1] = xv[1];

    //-----------------------------------------------------------------------
    // the ALU ports
    //-----------------------------------------------------------------------
    logic [63:0] r_dn [NA];
    for (genvar p = 0; p < NA; p++) begin : g_alu
        // RF: the operation decoded (as mmRISC-3's OOO_EXU2)
        logic        wn;
        logic [5:0]  op, nsh;
        logic [63:0] m_n;
        always_comb begin
            op  = rf_op[p];
            wn  = rf_v[p] & rf_wr[p] & ~rf_jmp[p];  // (a jump: its units off, the link by extra)
            nsh = rf_word[p] ? {1'b0, rf_const[p][1][4:0]} : rf_const[p][1][5:0];
            case (op)
                ALU_SLL:          m_n = (rf_word[p] ? 64'hFFFF_FFFF : ~64'd0) & (~64'd0 << nsh);
                ALU_SRL, ALU_SRA: m_n = (rf_word[p] ? 64'hFFFF_FFFF : ~64'd0) >> nsh;
                ALU_BEXT:         m_n = 64'd1;
                default:          m_n = 64'd0;
            endcase
            if (!wn) m_n = 64'd0;
        end
        logic c_inv, c_uw, c_gadd, c_gaddh, c_glog, c_gcz;
        logic [1:0]  c_ash;
        logic [2:0]  c_lop;
        logic [5:0]  c_amt;
        logic [63:0] c_m, c_x;
        logic c_gaddw, c_f63, c_f31, c_gslw, c_gslt, c_gsltu, c_gzh, c_gsb, c_gsxh, c_czn;
        always_ff @(posedge clk) begin
            c_inv   <= rf_br[p] || op == ALU_SUB || op == ALU_SLT || op == ALU_SLTU;
            c_uw    <= rf_uw[p];
            c_ash   <= rf_shift[p];
            c_gadd  <= wn && (op == ALU_ADD || op == ALU_SUB);
            c_gaddh <= wn && (op == ALU_ADD || op == ALU_SUB) && !rf_word[p];
            c_gaddw <= wn && (op == ALU_ADD || op == ALU_SUB) && rf_word[p];
            c_glog  <= wn && (op == ALU_XOR || op == ALU_OR || op == ALU_AND || op == ALU_ANDN || op == ALU_ORN || op == ALU_XNOR);
            c_lop   <= op == ALU_XOR ? 3'd0 : op == ALU_OR ? 3'd1 : op == ALU_AND ? 3'd2 :
                       op == ALU_ANDN ? 3'd3 : op == ALU_ORN ? 3'd4 : 3'd5;
            c_m     <= m_n;
            c_f63   <= wn && op == ALU_SRA && !rf_word[p];
            c_f31   <= wn && rf_word[p] && (op == ALU_SRA || (op == ALU_SRL && nsh == 6'd0));
            c_gslw  <= wn && op == ALU_SLL && rf_word[p];
            c_amt   <= op == ALU_SLL ? 6'd0 - nsh : nsh;
            c_gslt  <= wn && op == ALU_SLT;
            c_gsltu <= wn && op == ALU_SLTU;
            c_gzh   <= wn && op == ALU_ZEXTH;
            c_gsb   <= wn && op == ALU_SEXTB;
            c_gsxh  <= wn && op == ALU_SEXTH;
            c_gcz   <= wn && (op == ALU_CZEQZ || op == ALU_CZNEZ);
            c_czn   <= op == ALU_CZNEZ;
            c_x     <= (rf_v[p] & rf_wr[p] & rf_jmp[p]) ? rf_link[p] : 64'd0;
            ex_wr[p]   <= rf_wr[p];
            ex_dst[p]  <= rf_dst[p];
            ex_br[p]   <= rf_br[p] && (p < NBR);
            ex_brop[p] <= rf_brop[p];
        end
        always_ff @(posedge clk or negedge rst_n)
            if (!rst_n) ex_v[p] <= 1'b0;
            else        ex_v[p] <= rf_v[p];

        // EX
        logic [63:0] extra;
        /* verilator lint_off UNUSEDSIGNAL */
        logic [63:0] sum;
        /* verilator lint_on UNUSEDSIGNAL */
        logic        c_eq, c_lt, c_ltu;
        if (p == 0) begin : g_x0
            assign extra = (x0q_v ? x0_d : 64'd0) | c_x;
        end else begin : g_nx
            assign extra = c_x;
        end
        M4_ALU u_alu
            (.a(xv[2*p]), .b(xv[2*p + 1]), .inv(c_inv), .a_uw(c_uw), .a_shift(c_ash),
             .g_add(c_gadd), .g_addh(c_gaddh), .g_addw(c_gaddw), .g_log(c_glog), .lop(c_lop),
             .m(c_m), .fill63(c_f63), .fill31(c_f31), .g_slw(c_gslw), .amt(c_amt), .g_slt(c_gslt),
             .g_sltu(c_gsltu), .g_zh(c_gzh), .g_sb(c_gsb), .g_sxh(c_gsxh), .g_cz(c_gcz), .cz_n(c_czn),
             .extra(extra), .result(r_dn[p]), .sum(sum), .c_eq(c_eq), .c_lt(c_lt), .c_ltu(c_ltu));

        // EX + 1: a branch, from the flags
        logic       fl_eq, fl_lt, fl_ltu;
        logic [2:0] fl_op;
        always_ff @(posedge clk) begin
            fl_eq <= c_eq; fl_lt <= c_lt; fl_ltu <= c_ltu; fl_op <= ex_brop[p];
            br_s[p] <= sum;
        end
        always_ff @(posedge clk or negedge rst_n)
            if (!rst_n) br_v[p] <= 1'b0;
            else        br_v[p] <= ex_v[p] & ex_br[p];
        always_comb begin
            case (fl_op)
                3'b000:  br_take[p] = fl_eq;
                3'b001:  br_take[p] = !fl_eq;
                3'b100:  br_take[p] = fl_lt;
                3'b101:  br_take[p] = !fl_lt;
                3'b110:  br_take[p] = fl_ltu;
                3'b111:  br_take[p] = !fl_ltu;
                default: br_take[p] = 1'b0;
            endcase
        end
    end

    // r_ex
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            r_v <= '0; x0q_v <= 1'b0;
        end else begin
            r_v <= nw_v[NA-1:0]; x0q_v <= x0_nv;
        end
    end
    logic [NA-1:0][TAGW-1:0] r_tn;
    logic [NA-1:0][63:0]     r_dp;
    always_comb for (int p = 0; p < NA; p++) begin r_tn[p] = nw_t[p]; r_dp[p] = r_dn[p]; end
    always_ff @(posedge clk) begin
        r_t   <= r_tn;
        r_d   <= r_dp;
        r_dx  <= r_dp;
        x0q_t <= x0_nt;
    end

endmodule
