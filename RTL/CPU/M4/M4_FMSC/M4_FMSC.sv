`timescale 1ns/1ps
//---------------------------------------------------------------------------
// M4_FMSC : the floating-point operations that do not round to a format (P1
//           S4.1; Plan/P1_J.md 8.31): sign injection, min / max, comparisons,
//           fclass, moves, FP to integer; Zfa's fli, fminm / fmaxm, fleq /
//           fltq, fround / froundnx, fcvtmod.w.d. D, S and H
//
// One a cycle, 3 stages: the operands in registers in t (in_*), the result
// in out_d in t + 2 (combinational), in out_q in t + 3. Whether it goes to an
// integer or an FP register the user knows from the operation.
//
//   G1  the operands taken apart and compared (sign and magnitude); the
//       shift's amount
//   G2  FP to integer: 64 bits before the point, 64 after. fround: ones below
//       the units' place of the value as it is packed. The others: the result
//   G3  one adder: the rounding (and the negation) of an integer; fround's
//       increment, which carries into the exponent by itself; the range
//---------------------------------------------------------------------------
module M4_FMSC
    import M4_PKG::*;
(
    input  logic          clk,
    input  logic          rst_n,

    input  logic          in_v,
    input  logic [4:0]    in_op,
    input  logic [1:0]    in_fmt,
    input  logic [2:0]    in_rm,      // never 7
    input  logic          in_isg,     // to an integer: signed, 64 bits
    input  logic          in_iw,
    input  logic [63:0]   in_a,       // (fmv to FP: the integer; fli: the index)
    input  logic [63:0]   in_b,

    output logic          out_dv,
    output logic [63:0]   out_d,
    output logic [4:0]    out_dfl,    // NV DZ OF UF NX
    output logic          out_v,
    output logic [63:0]   out_q,
    output logic [4:0]    out_fl
);
    //-----------------------------------------------------------------------
    // G1
    //-----------------------------------------------------------------------
    fpv_t               ua, ub;
    logic [63:0]        ca, cb;                          // as packed at the top bits (not boxed: the canonical NaN)
    assign ua = fp_unpack(in_a, in_fmt);
    assign ub = fp_unpack(in_b, in_fmt);
    function automatic logic [63:0] top(input logic [63:0] v, input logic [1:0] f);
        case (f)
            FF_D:    return v;
            FF_S:    return {&v[63:32] ? v[31:0] : 32'h7fc0_0000, 32'd0};
            default: return {&v[63:16] ? v[15:0] : 16'h7e00, 48'd0};
        endcase
    endfunction
    function automatic logic [63:0] untop(input logic [63:0] v, input logic [1:0] f);
        case (f)
            FF_D:    return v;
            FF_S:    return {32'hffff_ffff, v[63:32]};
            default: return {48'hffff_ffff_ffff, v[63:48]};
        endcase
    endfunction
    assign ca = top(in_a, in_fmt);
    assign cb = top(in_b, in_fmt);

    logic               g1_v, g1_isg, g1_iw, g1_lt, g1_eq, g1_mod;
    logic [4:0]         g1_op;
    logic [1:0]         g1_fmt;
    logic [2:0]         g1_rm;
    fpv_t               g1_a, g1_b;
    logic [63:0]        g1_ca, g1_cb;
    logic [31:0]        g1_i;                            // (moves: the raw low bits)
    logic signed [12:0] g1_sh;                           // 63 less the exponent
    logic signed [12:0] g1_n;                            // the bits below the units' place, in g1_ca
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) g1_v <= 1'b0;
        else        g1_v <= in_v;
    always_ff @(posedge clk) begin
        g1_op  <= in_op;  g1_fmt <= in_fmt; g1_rm <= in_rm; g1_isg <= in_isg; g1_iw <= in_iw;
        g1_mod <= in_op == FO_CVTMOD;
        g1_a   <= ua;     g1_b   <= ub;
        g1_ca  <= ca;     g1_cb  <= cb;
        g1_i   <= in_a[31:0];
        g1_lt  <= ca[62:0] < cb[62:0];
        g1_eq  <= ca[62:0] == cb[62:0];
        g1_sh  <= 13'd63 + {2'd0, fp_bias(in_fmt)} - {2'd0, ua.ex};
        g1_n   <= (in_fmt == FF_D ? 13'd1075 : in_fmt == FF_S ? 13'd182 : 13'd73) - {2'd0, ua.ex};   // bias + 52, 55, 58
    end

    //-----------------------------------------------------------------------
    // G2
    //-----------------------------------------------------------------------
    // fli.*: the sign, the exponent, the two first bits of the fraction
    function automatic logic [63:0] fli(input logic [4:0] i, input logic [1:0] f);
        logic signed [5:0] e;
        logic [1:0]        m;
        m = 2'd0;
        case (i)
            5'd2:  e = -6'sd16;
            5'd3:  e = -6'sd15;
            5'd4:  e = -6'sd8;
            5'd5:  e = -6'sd7;
            5'd6:  e = -6'sd4;
            5'd7:  e = -6'sd3;
            5'd8, 5'd9, 5'd10, 5'd11:   begin e = -6'sd2; m = i[1:0]; end
            5'd12, 5'd13, 5'd14, 5'd15: begin e = -6'sd1; m = i[1:0]; end
            5'd16, 5'd17, 5'd18, 5'd19: begin e = 6'sd0;  m = i[1:0]; end
            5'd20: e = 6'sd1;
            5'd21: begin e = 6'sd1; m = 2'd1; end
            5'd22: begin e = 6'sd1; m = 2'd2; end
            5'd23: e = 6'sd2;
            5'd24: e = 6'sd3;
            5'd25: e = 6'sd4;
            5'd26: e = 6'sd7;
            5'd27: e = 6'sd8;
            5'd28: e = 6'sd15;
            5'd29: e = 6'sd16;
            default: e = 6'sd0;                          // 0: -1
        endcase
        if (i == 5'd1)  return fp_pack(f, 1'b0, 11'd1, 52'd0);
        if (i == 5'd30) return fp_pack(f, 1'b0, 11'h7ff, 52'd0);
        if (i == 5'd31) return fp_pack(f, 1'b0, 11'h7ff, {1'b1, 51'd0});
        if (f == FF_H && i == 5'd2)  return fp_pack(f, 1'b0, 11'd0, {2'b01, 50'd0});     // 2^-16, 2^-15: subnormal in H
        if (f == FF_H && i == 5'd3)  return fp_pack(f, 1'b0, 11'd0, {2'b10, 50'd0});
        return fp_pack(f, i == 5'd0, fp_bias(f) + {{5{e[5]}}, e}, {m, 50'd0});           // (2^16 in H: its infinity)
    endfunction

    logic               lt, eq, nan, snan, tb, far;
    logic [63:0]        msk;
    logic [127:0]       sx;
    logic               m_hi;                            // fcvtmod of 2^64 on: its low 32 bits
    logic [6:0]         sh;
    always_comb begin
        nan  = g1_a.nan || g1_b.nan;
        snan = g1_a.snan || g1_b.snan;
        eq   = (g1_a.zero && g1_b.zero) || (g1_a.s == g1_b.s && g1_eq);
        // (min and max: -0 below +0)
        lt   = g1_a.s != g1_b.s ? g1_a.s : g1_a.s ? !g1_lt && !g1_eq : g1_lt;
        tb   = (g1_op == FO_MIN || g1_op == FO_MINM) ? !lt : lt;
        far  = g1_sh[12] || g1_a.inf || g1_a.nan;        // 2^64 and on, infinity, NaN
        m_hi = far && g1_mod;
        sh   = m_hi ? 7'(g1_sh + 13'd21) : ((|g1_sh[11:7] || g1_sh[6:0] > 7'd75) && !far) ? 7'd75 : g1_sh[6:0];     // (75: all of it below the half)
        sx   = (m_hi ? {g1_a.sig[31:0], 96'd0} : {g1_a.sig, 75'd0}) >> sh;
        for (int i = 0; i < 64; i++) msk[i] = !g1_n[12] && (g1_n[11:0] > 12'(i));
    end

    logic               g2_v, g2_i, g2_r, g2_isg, g2_iw, g2_mod, g2_far, g2_s, g2_g, g2_st, g2_l, g2_lt1, g2_neg;
    logic [1:0]         g2_fmt;
    logic [2:0]         g2_rm;
    logic [4:0]         g2_fl;
    logic [63:0]        g2_x, g2_iv, g2_msk;
    logic               g2_nan, g2_nx;
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) g2_v <= 1'b0;
        else        g2_v <= g1_v;
    always_ff @(posedge clk) begin
        logic [63:0] x, z;
        logic        r;
        x = '0;
        z = 64'd0;
        g2_fl <= 5'd0;
        r     = g1_op == FO_ROUND || g1_op == FO_ROUNDNX;
        case (g1_op)
            FO_SGNJ:  z = {g1_cb[63], g1_ca[62:0]};
            FO_SGNJN: z = {!g1_cb[63], g1_ca[62:0]};
            FO_SGNJX: z = {g1_ca[63] ^ g1_cb[63], g1_ca[62:0]};
            default:  z = tb ? g1_cb : g1_ca;
        endcase
        x = untop(z, g1_fmt);
        case (g1_op)
            FO_MIN, FO_MAX: begin
                if (g1_a.nan && g1_b.nan) x = fp_pack(g1_fmt, 1'b0, 11'h7ff, {1'b1, 51'd0});
                else if (g1_a.nan)        x = untop(g1_cb, g1_fmt);
                else if (g1_b.nan)        x = untop(g1_ca, g1_fmt);
                g2_fl[4] <= snan;
            end
            FO_MINM, FO_MAXM: begin
                if (nan) x = fp_pack(g1_fmt, 1'b0, 11'h7ff, {1'b1, 51'd0});
                g2_fl[4] <= snan;
            end
            FO_EQ:         begin x = {63'd0, !nan && eq};                 g2_fl[4] <= snan; end
            FO_LT:         begin x = {63'd0, !nan && !eq && lt};          g2_fl[4] <= nan;  end
            FO_LE:         begin x = {63'd0, !nan && (eq || lt)};         g2_fl[4] <= nan;  end
            FO_LTQ:        begin x = {63'd0, !nan && !eq && lt};          g2_fl[4] <= snan; end
            FO_LEQ:        begin x = {63'd0, !nan && (eq || lt)};         g2_fl[4] <= snan; end
            FO_CLASS: begin
                x    = 64'd0;
                x[0] = g1_a.inf && g1_a.s;
                x[1] = !g1_a.nan && !g1_a.inf && g1_a.sig[52] && g1_a.s;
                x[2] = !g1_a.nan && !g1_a.zero && !g1_a.sig[52] && g1_a.s;
                x[3] = g1_a.zero && g1_a.s;
                x[4] = g1_a.zero && !g1_a.s;
                x[5] = !g1_a.nan && !g1_a.zero && !g1_a.sig[52] && !g1_a.s;
                x[6] = !g1_a.nan && !g1_a.inf && g1_a.sig[52] && !g1_a.s;
                x[7] = g1_a.inf && !g1_a.s;
                x[8] = g1_a.snan;
                x[9] = g1_a.nan && !g1_a.snan;
            end
            FO_MVXF: x = g1_fmt == FF_D ? g1_ca : g1_fmt == FF_S ? {{32{g1_i[31]}}, g1_i} : {{48{g1_i[15]}}, g1_i[15:0]};
            FO_MVFX: x = g1_fmt == FF_D ? g1_ca : g1_fmt == FF_S ? {32'hffff_ffff, g1_i} : {48'hffff_ffff_ffff, g1_i[15:0]};
            FO_LI:   x = fli(g1_i[4:0], g1_fmt);
            default: ;
        endcase
        g2_x   <= x;
        // FP to integer, and fround
        g2_i   <= g1_op == FO_CVTIF || g1_mod;
        g2_r   <= r;
        g2_nx  <= g1_op == FO_ROUNDNX;
        g2_mod <= g1_mod;
        g2_isg <= g1_isg || g1_mod; g2_iw <= g1_iw && !g1_mod;
        g2_rm  <= g1_mod ? 3'b001 : g1_rm; g2_fmt <= g1_fmt;
        g2_s   <= g1_a.s;
        g2_nan <= g1_a.nan;
        if (r && g1_a.nan) begin g2_x <= fp_pack(g1_fmt, 1'b0, 11'h7ff, {1'b1, 51'd0}); g2_fl[4] <= g1_a.snan; end
        g2_far <= far;
        g2_neg <= g1_a.s && !r;
        // (an integer below zero: ~ here, + 1 with the rounding)
        g2_iv  <= (r ? {1'b0, g1_ca[62:0]} | msk : (m_hi && (g1_sh < -13'sd20 || g1_a.nan || g1_a.inf)) ? 64'd0 : sx[127:64]) ^ {64{g1_a.s && !r}};
        g2_msk <= msk;
        g2_l   <= sx[64];
        g2_g   <= sx[63] && !far;
        g2_st  <= |sx[62:0] && !far;
        g2_lt1 <= g1_sh > 13'sd63;                       // below 1
    end

    //-----------------------------------------------------------------------
    // G3
    //-----------------------------------------------------------------------
    logic               inc, nx, ovf;
    logic [63:0]        sum, mag;
    M4_INC #(.W(64)) u_inc (.d(g2_iv), .inc(g2_neg ^ inc), .q(sum));
    always_comb begin
        inc = fp_inc(g2_rm, g2_s, g2_l, g2_g, g2_st);
        nx  = g2_g || g2_st;
        mag = g2_iv ^ {64{g2_neg}};
        // the range: the magnitude before the increment, and the increment
        case ({g2_isg, g2_iw})
            2'b11:   ovf = g2_s ? mag[63] && (|mag[62:0] || inc) : mag[63] || (&mag[62:0] && inc);
            2'b10:   ovf = g2_s ? |mag[63:32] || (mag[31] && (|mag[30:0] || inc)) : |mag[63:31] || (&mag[30:0] && inc);
            2'b01:   ovf = g2_s ? |mag || inc : &mag && inc;
            default: ovf = g2_s ? |mag || inc : |mag[63:32] || (&mag[31:0] && inc);
        endcase
        ovf     = ovf || g2_far;
        out_d   = g2_x;
        out_dfl = g2_fl;
        if (g2_i) begin
            out_dfl = ovf ? 5'b10000 : {4'd0, nx};
            if (ovf && !g2_mod) begin
                out_d = (g2_s && !g2_nan) ? (g2_isg ? 64'h8000_0000_0000_0000 : 64'd0) : {!g2_isg, {63{1'b1}}};
                if (!g2_iw) out_d = (g2_s && !g2_nan) ? (g2_isg ? 64'hffff_ffff_8000_0000 : 64'd0) : (g2_isg ? 64'h7fff_ffff : {64{1'b1}});
            end
            else out_d = g2_iw ? sum : {{32{sum[31]}}, sum[31:0]};
        end
        else if (g2_r && !g2_nan) begin
            if (g2_lt1) out_d = fp_pack(g2_fmt, g2_s, inc ? fp_bias(g2_fmt) : 11'd0, 52'd0);
            else        out_d = untop({g2_s, sum[62:0] & ~g2_msk[62:0]}, g2_fmt);
            out_dfl = {4'd0, nx && g2_nx};
        end
        out_dv = g2_v;
    end
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) out_v <= 1'b0;
        else        out_v <= out_dv;
    always_ff @(posedge clk) begin
        out_q  <= out_d;
        out_fl <= out_dfl;
    end
endmodule : M4_FMSC
