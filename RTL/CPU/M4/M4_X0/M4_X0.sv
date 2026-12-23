`timescale 1ns/1ps
//---------------------------------------------------------------------------
// M4_X0 : mmRISC-4's x0 port (P1 S1.3; Plan/P0_J.md 2.10, Doc/TARGET_SPEC_J.md
//         4.2): the slow ALU, the pipelined multiplier and M4_MDU behind
//         ALU 0
//
// An x0 µop is issued from queue 0 and goes through ALU 0's RF and EX
// writing nothing there; its operands leave EX's mux (M4_EXU x0_op) and are
// registered here (the capture, at the end of EX). Its result is written
// through ALU 0's write port (M4_EXU x0_*): announced in X - 1 (x0_nv,
// x0_nt), the data in X (x0_d, ORed into ALU 0's result), in r_ex in X + 1.
// With t the grant (RF t + 1, EX t + 2):
//
//   fixed latency (the scheduler's wake: d_lat = LX = 4, X = t + 5)
//     slow ALU   t + 3 stage 1 (mmRISC-3's OOO_ALUR: the rotation and its
//                mask, the counts' first half, the bit operations, the comparison) from
//                the captured operands; t + 4 stage 2 (the counts' second
//                half, the AND-OR, the word form) into xr; x0_d = xr
//     mul, mulw  t + 3 and t + 4 the products (a_lo b_lo, and the low
//                halves of a_lo b_hi, a_hi b_lo: M4_MUL32, two stages); in X the
//                sum of the high half (a 32-bit add of 3) or mulw's sign
//                extension, combinational into x0_d
//   M4_MDU (d_lat = 0: woken from outside, xw_*): started in t + 3; when it
//     is done (S) the write is planned: X = S + 3. The scheduler gets the
//     wake in S (its dependents selectable in S + 2 = X - 1, in RF in X,
//     taking the write's bypass); ack and xr in S + 2
//
// ALU 0's write port in X: queue 0's own µops that write in EX are held back
// from the grant in X - 2 (b0, in X - 3: from registers). A fixed-latency µop
// in EX in C has its X in C + 3, so b0 = that µop | M4_MDU's plan; M4_MDU
// does not plan its write in a cycle in which a fixed-latency µop is in EX
// (they would share X).
//
// The kill: a µop younger than a restoring branch (kv: the restore, kr its
// ROB index, knb how many were younger then) or any at a flush (kf) is
// dropped at every stage, up to its write's announcement (X - 1): a late
// write would hit a physical register given out again, a late wake a queue
// entry given out again. (Its completion and write after X - 1 come a few
// cycles after the restore: the ROB's entries and the registers are not
// given out again so soon.) The µop in RF when a restore comes is caught by
// the core (the capture's ex_sq).
//
// Completion: c_v / c_rob in X (the core registers it twice, as ALU 0's).
//---------------------------------------------------------------------------
module M4_X0
    import M4_PKG::*;
#(
    parameter int TAGW = 7,
    parameter int RW   = 6,
    parameter int IDXW = 5
)(
    input  logic                clk,
    input  logic                rst_n,

    // ---- EX of ALU 0: an x0 µop (its fields registered; the operands after EX's mux)
    input  logic                ex_v,       // (a register)
    input  logic                ex_sq,      // squashed by a load's take-back (late: the capture's valid bits only)
    input  logic [1:0]          ex_k,       // X_ALUR, X_MUL, X_MDU
    input  logic [5:0]          ex_op,      // the slow ALU's (CORE_DEC's alu_op)
    input  logic                ex_word,
    input  logic                ex_uw,
    input  logic [3:0]          ex_mop,     // M4_MDU's (CORE_DEC's mdu_op)
    input  logic                ex_wr,
    input  logic [TAGW-1:0]     ex_dst,
    input  logic [RW-1:0]       ex_rob,
    input  logic [IDXW-1:0]     ex_idx,     // its queue entry (M4_MDU's wake)
    input  logic [1:0][63:0]    ex_ab,

    // ---- the kill (registers): a restore, a flush
    input  logic                kv,
    input  logic [RW-1:0]       kr,
    input  logic [RW-1:0]       knb,
    input  logic                kf,

    // ---- the scheduler
    output logic                b0,
    output logic                xw_v,
    output logic [IDXW-1:0]     xw_idx,

    // ---- ALU 0's write (M4_EXU x0_*)
    output logic                x0_nv,
    output logic [TAGW-1:0]     x0_nt,
    output logic [63:0]         x0_d,

    // ---- completion, in X
    output logic                c_v,
    output logic [RW-1:0]       c_rob
);

    localparam logic [5:0] ALU_SLL  = 6'd2,  ALU_SRL  = 6'd6,  ALU_SRA  = 6'd7,  ALU_MIN  = 6'd13,
                           ALU_MINU = 6'd14, ALU_MAX  = 6'd15, ALU_MAXU = 6'd16, ALU_ROL  = 6'd17,
                           ALU_ROR  = 6'd18, ALU_CLZ  = 6'd19, ALU_CTZ  = 6'd20, ALU_CPOP = 6'd21,
                           ALU_ORCB = 6'd25, ALU_REV8 = 6'd26, ALU_BSET = 6'd29, ALU_BCLR = 6'd30,
                           ALU_BINV = 6'd31, ALU_BEXT = 6'd32;

    function automatic logic killed(input logic [RW-1:0] rob, input logic v_, input logic [RW-1:0] r_,
                                    input logic [RW-1:0] n_, input logic f_);
        return f_ || (v_ && (rob - r_ - RW'(1)) < n_);
    endfunction

    //-----------------------------------------------------------------------
    // the capture (end of EX)
    //-----------------------------------------------------------------------
    logic            cap, fix_ex;
    assign cap    = ex_v && !ex_sq && !killed(ex_rob, kv, kr, knb, kf);
    assign fix_ex = ex_v && (ex_k == X_ALUR || ex_k == X_MUL);   // (registers: b0)
    // (without ex_sq: with a take-back nothing is ready in the next cycle whatever b0 says, and at worst
    // M4_MDU's plan goes a cycle later. ASAP7: flush -> k_v -> ex_v -> b0, go -> the scheduler's nr, cnt, ta)

    logic [63:0]     xa, xb;
    // (a squashed µop's too: nothing reads them then)
    always_ff @(posedge clk) if (ex_v) begin xa <= ex_ab[0]; xb <= ex_ab[1]; end

    //-----------------------------------------------------------------------
    // the fixed-latency pipeline: F1 (t + 3), F2 (t + 4), X (t + 5)
    //-----------------------------------------------------------------------
    logic            f1_v, f1_mul, f1_wr, f2_v, f2_mul, f2_wr, f2_ok, f2_n;
    logic [TAGW-1:0] f1_dst, f2_dst;
    logic [RW-1:0]   f1_rob, f2_rob;
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin f1_v <= 1'b0; f2_v <= 1'b0; end
        else begin
            f1_v <= cap && (ex_k == X_ALUR || ex_k == X_MUL);
            f2_v <= f2_n;
        end
    assign f2_n = f1_v && !killed(f1_rob, kv, kr, knb, kf);
    always_ff @(posedge clk) begin
        f1_mul <= ex_k == X_MUL; f1_wr <= ex_wr; f1_dst <= ex_dst; f1_rob <= ex_rob;
        f2_mul <= f1_mul;        f2_wr <= f1_wr; f2_dst <= f1_dst; f2_rob <= f1_rob;
    end
    assign f2_ok = f2_v && !killed(f2_rob, kv, kr, knb, kf);

    // ---- the slow ALU (mmRISC-3's OOO_ALUR, its stage 1 from the captured operands)
    function automatic logic [63:0] rev64(input logic [63:0] x);
        for (int i = 0; i < 64; i++) rev64[i] = x[63-i];
    endfunction
    // the counts in two halves, one a stage (ASAP7, 2026-12-22: whole in stage 1 they were
    // the core's worst path, 1.19 ns, with stage 2 nearly empty)
    typedef struct packed { logic [7:0] nz; logic [7:0][2:0] bz; } ctz_t;
    function automatic ctz_t ctz64_1(input logic [63:0] x);          // by byte: any one, the first one
        for (int i = 0; i < 8; i++) begin
            ctz64_1.nz[i] = |x[8*i +: 8];
            ctz64_1.bz[i] = 3'd0;
            for (int j = 7; j >= 0; j--) if (x[8*i+j]) ctz64_1.bz[i] = 3'(j);
        end
    endfunction
    function automatic logic [6:0] ctz64_2(input ctz_t c);
        logic [2:0] sel;
        sel = 3'd0;
        for (int i = 7; i >= 0; i--) if (c.nz[i]) sel = 3'(i);
        return (c.nz == 8'd0) ? 7'd64 : {1'b0, sel, c.bz[sel]};
    endfunction
    function automatic logic [3:0][4:0] pop64_1(input logic [63:0] x);   // the ones of each 16 bits
        logic [2:0] p4  [16];
        logic [3:0] p8  [8];
        for (int i = 0; i < 16; i++)
            p4[i] = 3'(x[4*i]) + 3'(x[4*i+1]) + 3'(x[4*i+2]) + 3'(x[4*i+3]);
        for (int i = 0; i < 8; i++) p8[i]  = 4'(p4[2*i])  + 4'(p4[2*i+1]);
        for (int i = 0; i < 4; i++) pop64_1[i] = 5'(p8[2*i])  + 5'(p8[2*i+1]);
    endfunction
    function automatic logic [6:0] pop64_2(input logic [3:0][4:0] c);
        return 7'(6'(c[0]) + 6'(c[1])) + 7'(6'(c[2]) + 6'(c[3]));
    endfunction

    // the operation, decoded at the capture
    (* max_fanout = 16 *) logic d_uw, d_word, d_left, d_rot, d_right, d_sra, d_bext, d_mm;
    (* max_fanout = 16 *) logic d_clz, d_ctz, d_pop, d_orcb, d_rev8, d_bset, d_bclr, d_binv;
    logic d_sgn, d_lpick, d_neg;
    always_ff @(posedge clk) begin
        d_uw    <= ex_uw;
        d_word  <= ex_word;
        d_left  <= ex_op == ALU_SLL;
        d_rot   <= ex_op == ALU_ROL || ex_op == ALU_ROR;
        d_right <= ex_op == ALU_SRL || ex_op == ALU_SRA;
        d_sra   <= ex_op == ALU_SRA;
        d_bext  <= ex_op == ALU_BEXT;
        d_mm    <= ex_op == ALU_MIN || ex_op == ALU_MINU || ex_op == ALU_MAX || ex_op == ALU_MAXU;
        d_clz   <= ex_op == ALU_CLZ;
        d_ctz   <= ex_op == ALU_CTZ;
        d_pop   <= ex_op == ALU_CPOP;
        d_orcb  <= ex_op == ALU_ORCB;
        d_rev8  <= ex_op == ALU_REV8;
        d_bset  <= ex_op == ALU_BSET;
        d_bclr  <= ex_op == ALU_BCLR;
        d_binv  <= ex_op == ALU_BINV;
        d_sgn   <= ex_op == ALU_MIN || ex_op == ALU_MAX;
        d_lpick <= ex_op == ALU_MIN || ex_op == ALU_MINU;
        d_neg   <= ex_op == ALU_SLL || ex_op == ALU_ROL;
    end

    // stage 1 (F1)
    logic [31:0] a32;
    logic [5:0]  n, amt;
    logic [63:0] sx, r0, r1, rot, mask, bm, other, orc, rv8;
    ctz_t        tz;
    logic [3:0][4:0] pc;
    logic        fill, lt;
    always_comb begin
        a32 = xa[31:0];
        n   = d_word ? {1'b0, xb[4:0]} : xb[5:0];
        amt = d_neg ? 6'd0 - n : n;
        if (d_rot && d_word)        sx = {a32, a32};
        else if (d_uw)              sx = {32'd0, a32};
        else if (d_word && d_sra)   sx = {{32{a32[31]}}, a32};
        else if (d_word && d_right) sx = {32'd0, a32};
        else                        sx = xa;
        case (amt[1:0])
            2'd1:    r0 = {sx[0],    sx[63:1]};
            2'd2:    r0 = {sx[1:0],  sx[63:2]};
            2'd3:    r0 = {sx[2:0],  sx[63:3]};
            default: r0 = sx;
        endcase
        case (amt[3:2])
            2'd1:    r1 = {r0[3:0],  r0[63:4]};
            2'd2:    r1 = {r0[7:0],  r0[63:8]};
            2'd3:    r1 = {r0[11:0], r0[63:12]};
            default: r1 = r0;
        endcase
        case (amt[5:4])
            2'd1:    rot = {r1[15:0], r1[63:16]};
            2'd2:    rot = {r1[31:0], r1[63:32]};
            2'd3:    rot = {r1[47:0], r1[63:48]};
            default: rot = r1;
        endcase
        mask = 64'd0;
        if (d_rot)   mask = ~64'd0;
        if (d_left)  mask = ~64'd0 << n;
        if (d_right) mask = ~64'd0 >> n;
        if (d_bext)  mask = 64'd1;
        fill = d_sra && sx[63];
        // the counts: clz is ctz of the reversed operand (a word form puts its
        // half where the count sees it, with ones behind it)
        if (d_clz) tz = ctz64_1(rev64(d_word ? {a32, 32'hFFFF_FFFF} : xa));
        else       tz = ctz64_1(d_word ? {32'hFFFF_FFFF, a32} : xa);
        pc = pop64_1(d_word ? {32'd0, a32} : xa);
        for (int i = 0; i < 8; i++) begin
            orc[8*i +: 8] = {8{|xa[8*i +: 8]}};
            rv8[8*i +: 8] = xa[8*(7-i) +: 8];
        end
        bm = 64'd1 << xb[5:0];
        other = ({64{d_orcb}} & orc) | ({64{d_rev8}} & rv8) |
                ({64{d_bset}} & (xa | bm)) | ({64{d_bclr}} & (xa & ~bm)) | ({64{d_binv}} & (xa ^ bm));
        lt = {xa[63] ^ d_sgn, xa[62:0]} < {xb[63] ^ d_sgn, xb[62:0]};
    end
    logic [63:0] q_rot, q_mask, q_other, q_a, q_b, sres;
    logic        q_fill, q_mm, q_pa, q_word, q_cz, q_pop;
    ctz_t        q_tz;
    logic [3:0][4:0] q_pc;
    always_ff @(posedge clk) begin
        q_rot   <= rot;
        q_mask  <= mask;
        q_fill  <= fill;
        q_other <= other;
        q_a     <= xa;
        q_b     <= xb;
        q_mm    <= d_mm;
        q_pa    <= d_lpick ? lt : !lt;
        q_word  <= d_word;
        q_cz    <= d_clz || d_ctz;
        q_pop   <= d_pop;
        q_tz    <= tz;
        q_pc    <= pc;
    end
    // stage 2 (F2)
    always_comb begin
        logic [63:0] r;
        r = (q_mask & q_rot) | ({64{q_fill}} & ~q_mask) | q_other |
            {57'd0, ({7{q_cz}} & ctz64_2(q_tz)) | ({7{q_pop}} & pop64_2(q_pc))} |
            ({64{q_mm && q_pa}} & q_a) | ({64{q_mm && !q_pa}} & q_b);
        sres = q_word ? {{32{r[31]}}, r[31:0]} : r;
    end

    // ---- the multiplier: the products in F1, F2 (DSP: the captured operands as
    //      its input registers, two stages); the sum in X
    logic [63:0] m2_ll;
    logic [31:0] m2_lh, m2_hl;
    logic        m1_w, m2_w;
    M4_MUL32 #(.OW(64)) u_ll (.clk(clk), .a(xa[31:0]),  .b(xb[31:0]),  .p(m2_ll));
    M4_MUL32 #(.OW(32)) u_lh (.clk(clk), .a(xa[31:0]),  .b(xb[63:32]), .p(m2_lh));
    M4_MUL32 #(.OW(32)) u_hl (.clk(clk), .a(xa[63:32]), .b(xb[31:0]),  .p(m2_hl));
    always_ff @(posedge clk) begin m1_w <= d_word; m2_w <= m1_w; end
    logic [63:0] msum;
    always_comb begin
        logic [31:0] hi;
        hi   = m2_ll[63:32] + m2_lh + m2_hl;
        msum = m2_w ? {{32{m2_ll[31]}}, m2_ll[31:0]} : {hi, m2_ll[31:0]};
    end

    //-----------------------------------------------------------------------
    // M4_MDU: the µop held from its start to its write (h_*); its write planned
    // when it is done (go, S), then S + 1, S + 2 (ack), X = S + 3
    //-----------------------------------------------------------------------
    logic            h_v, h_st, h_wr, hk, go, md, ack;
    logic [1:0]      h_ph;
    logic [TAGW-1:0] h_dst;
    logic [RW-1:0]   h_rob;
    logic [IDXW-1:0] h_idx;
    logic [3:0]      h_op;
    logic            h_w;
    logic [63:0]     mres;
    assign hk  = h_v && killed(h_rob, kv, kr, knb, kf);
    assign go  = h_v && h_ph == 2'd0 && md && !fix_ex;   // (killed now: hk wins below; its entry leaves the queue in this cycle)
    assign ack = h_v && h_ph == 2'd2 && !hk;
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin h_v <= 1'b0; h_st <= 1'b0; h_ph <= '0; end
        else begin
            h_st <= cap && ex_k == X_MDU;
            if (cap && ex_k == X_MDU) begin h_v <= 1'b1; h_ph <= 2'd0; end
            else if (hk || ack)       begin h_v <= 1'b0; h_ph <= 2'd0; end
            else if (go)              h_ph <= 2'd1;
            else if (h_ph == 2'd1)    h_ph <= 2'd2;
        end
    always_ff @(posedge clk)
        if (cap && ex_k == X_MDU) begin
            h_dst <= ex_dst; h_rob <= ex_rob; h_idx <= ex_idx; h_wr <= ex_wr; h_op <= ex_mop; h_w <= ex_word;
        end

    // start without !hk: M4_MDU's kill wins over start (its state stays idle), and
    // the operands it loads then are loaded again at the next start. Vivado run 13:
    // restore_rob -> knb -> hk -> start -> the load enable of ca / cacc (20 endpoints)
    M4_MDU u_mdu (
        .clk(clk), .rst_n(rst_n), .start(h_st), .kill(hk), .op(h_op), .word(h_w),
        .a(xa), .b(xb), .done(md), .ack(ack), .result(mres)
    );

    //-----------------------------------------------------------------------
    // the write: announced in X - 1 (F2 or M4_MDU's S + 2), the data in X
    //-----------------------------------------------------------------------
    assign b0     = fix_ex || go;
    assign xw_v   = go;
    assign xw_idx = h_idx;

    logic [63:0]   xr;
    logic          xq_v, xq_mul;
    logic [RW-1:0] xq_rob;
    always_comb begin
        x0_nv = (f2_ok && f2_wr) || (ack && h_wr);
        x0_nt = f2_ok ? f2_dst : h_dst;
    end
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) xq_v <= 1'b0;
        else        xq_v <= f2_ok || ack;
    always_ff @(posedge clk) begin
        xr     <= f2_ok ? sres : mres;
        xq_mul <= f2_ok && f2_mul;
        xq_rob <= f2_ok ? f2_rob : h_rob;
    end
    assign x0_d  = xq_mul ? msum : xr;
    assign c_v   = xq_v;
    assign c_rob = xq_rob;

`ifndef SYNTHESIS
    always_ff @(posedge clk) if (rst_n && f2_ok && ack) $error("M4_X0: two writes in one X");
    always_ff @(posedge clk) if (rst_n && cap && ex_k == X_MDU && h_v) $error("M4_X0: M4_MDU busy");
`endif

endmodule : M4_X0
