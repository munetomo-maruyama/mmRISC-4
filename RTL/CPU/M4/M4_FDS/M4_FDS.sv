`timescale 1ns/1ps
//---------------------------------------------------------------------------
// M4_FDS : mmRISC-4's floating-point divide and square root (P1 S4.1;
//          Plan/P1_J.md 8.31), one at a time, D, S and H
//
// Restoring, a digit of 2 bits a cycle: the remainder less 1, 2 and 3 times
// (what the digit takes away) side by side, the largest that is not negative
// kept. Nothing is estimated, so there is no table to be wrong.
//
//   T = 4 R      divide: less  q B      square root: less  q (2 Q + q u)
//
// (Q the root so far, u the weight of the digit being made: Q stays in its
// place and u moves, so both kinds shift the remainder alike.) A register
// holds B or 2 Q + u; twice it and the third are a gate away from it.
//
// The operands are normalized first (a subnormal's leading zeros), then the
// format's bits and 2 more are made: 28, 14 or 7 digits; the remainder says the
// rest. The rounding is M4_FMA's: the result goes in there (inj_*).
//
// In cycle t the operands (in_*, registers, taken when !busy); in t + 33 (D),
// t + 19 (S), t + 12 (H) rdy (a square root: one earlier; a special
// case: t + 2). rdy stays, with inj_* (registers), until ack.
// kill: whatever is in here is dropped.
//---------------------------------------------------------------------------
module M4_FDS
    import M4_PKG::*;
(
    input  logic          clk,
    input  logic          rst_n,
    input  logic          kill,

    input  logic          in_v,
    input  logic          in_sqrt,
    input  logic [1:0]    in_fmt,
    input  logic [2:0]    in_rm,
    input  logic [63:0]   in_a,
    input  logic [63:0]   in_b,
    output logic          busy,

    output logic          rdy,
    input  logic          ack,
    output logic [63:0]   inj_m,
    output logic          inj_st,
    output logic          inj_s,
    output logic signed [12:0] inj_e,
    output logic [1:0]    inj_fmt,
    output logic [2:0]    inj_rm,
    output logic          inj_nan,
    output logic          inj_inf,
    output logic          inj_zero,
    output logic          inj_nv,
    output logic          inj_dz
);
    typedef enum logic [2:0] { D_IDLE, D_NA, D_NB, D_GO, D_IT, D_END, D_RDY } st_t;
    st_t                st;
    logic               sq;
    logic [1:0]         fmt;
    fpv_t               a, b;
    logic [4:0]         cnt;

    // a's leading zeros, then b's (one counter, one shifter: the two change places)
    logic [52:0]        ny;
    logic [5:0]         nz;
    M4_LZC #(.W(53)) u_lzc (.d(a.sig), .n(nz));
    assign ny = a.sig << nz;

    logic signed [12:0] ex;                              // a's exponent, then the result's
    logic [59:0]        t;                               // what the digit is taken from (a root: 54 bits of fraction)
    logic [56:0]        m;                               // B; or 2 Q + u
    logic [56:0]        u;                               // 0; or u
    logic [55:0]        q;

    // the digit
    logic [60:0]        a1, a2, a3, x1, y1, d1, d2, d3;
    logic [59:0]        rn;
    logic [1:0]         dg;
    assign a1 = {4'd0, m};
    assign a2 = {3'd0, {m, 1'b0} & ~{u, 1'b0} | {u[55:0], 2'd0}};       // 2 B; 4 Q + 4 u
    assign a3 = {3'd0, {m, 1'b0} & ~{u, 1'b0} | {u[54:0], 3'd0}};       // 2 B; 4 Q + 8 u: with a1 the third
    assign x1 = {1'b0, t} ^ ~a1 ^ ~a3;
    assign y1 = {(t & ~a1[59:0]) | (t & ~a3[59:0]) | (~a1[59:0] & ~a3[59:0]), 1'b1};
    assign d1 = {1'b0, t} - a1;
    assign d2 = {1'b0, t} - a2;
    assign d3 = x1 + y1 + 61'd1;
    assign dg = !d3[60] ? 2'd3 : !d2[60] ? 2'd2 : !d1[60] ? 2'd1 : 2'd0;
    assign rn = !d3[60] ? d3[59:0] : !d2[60] ? d2[59:0] : !d1[60] ? d1[59:0] : t;

    assign busy = st != D_IDLE;
    assign rdy  = st == D_RDY;

    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) st <= D_IDLE;
        else if (kill) st <= D_IDLE;
        else
            case (st)
                D_IDLE:  if (in_v) st <= D_NA;
                D_NA:    st <= (a.nan || a.inf || a.zero || (sq ? a.s : (b.nan || b.inf || b.zero))) ? D_RDY : sq ? D_GO : D_NB;
                D_NB:    st <= D_GO;
                D_GO:    st <= D_IT;
                D_IT:    if (cnt == 5'd0) st <= D_END;
                D_END:   st <= D_RDY;
                default: if (ack) st <= D_IDLE;
            endcase

    always_ff @(posedge clk) begin
        logic [12:0] e;
        case (st)
            D_IDLE: begin
                sq      <= in_sqrt;
                fmt     <= in_fmt;
                inj_fmt <= in_fmt;
                inj_rm  <= in_rm;
                a       <= fp_unpack(in_a, in_fmt);
                b       <= fp_unpack(in_b, in_fmt);
            end
            D_NA: begin
                a.sig    <= b.sig;
                b.sig    <= ny;
                ex       <= {2'd0, a.ex} - {7'd0, nz};
                inj_s    <= sq ? a.s && a.zero : a.s ^ b.s;
                inj_nan  <= a.nan || (sq ? a.s && !a.zero : b.nan || (a.inf && b.inf) || (a.zero && b.zero));
                inj_nv   <= a.snan || (sq ? a.s && !a.zero && !a.nan
                                          : b.snan || (!a.nan && !b.nan && ((a.inf && b.inf) || (a.zero && b.zero))));
                inj_inf  <= a.inf || (!sq && b.zero);
                inj_dz   <= !sq && b.zero && !a.inf && !a.zero && !a.nan;
                inj_zero <= a.zero || (!sq && b.inf);
            end
            D_NB: begin
                a.sig <= b.sig;
                b.sig <= ny;
                ex    <= ex - {2'd0, b.ex} + {7'd0, nz};
            end
            D_GO: begin
                e   = ex + {2'd0, fp_bias(fmt)};
                // the exponent of the window's bit 164: the first digit's low bit (a root's high bit) is the units'
                ex  <= sq ? {e[12], e[12:1]} + (fmt == FF_D ? 13'd64 : fmt == FF_S ? 13'd92 : 13'd106)
                          : e + (fmt == FF_D ? 13'd65 : fmt == FF_S ? 13'd93 : 13'd107);
                // (a root's operand is in b, a divide's a in a. An odd biased exponent: even)
                t   <= !sq ? {7'd0, a.sig} : ex[0] ? {3'd0, b.sig, 4'd0} : {2'd0, b.sig, 5'd0};
                m   <= !sq ? {4'd0, b.sig} : {3'b001, 54'd0};
                u   <= !sq ? 57'd0 : {3'b001, 54'd0};
                q   <= '0;
                cnt <= fmt == FF_D ? 5'd27 : fmt == FF_S ? 5'd13 : 5'd6;
            end
            D_IT: begin
                q   <= {q[53:0], dg};
                t   <= {rn[57:0], 2'd0};
                m   <= (m & ~u) | ({57{dg[1]}} & {u[54:0], 2'd0}) | ({57{dg[0]}} & {u[55:0], 1'b0}) | (u >> 2);
                u   <= u >> 2;
                cnt <= cnt - 5'd1;
            end
            D_END: begin
                inj_m  <= {8'd0, q};
                inj_st <= t != '0;
                inj_e  <= ex;
            end
            default: ;
        endcase
    end
endmodule : M4_FDS
