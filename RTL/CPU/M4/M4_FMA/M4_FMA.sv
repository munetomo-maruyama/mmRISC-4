`timescale 1ns/1ps
//---------------------------------------------------------------------------
// M4_FMA : mmRISC-4's floating-point multiply-add (P1 S4.1; Plan/P1_J.md 8.31)
//
// add, sub, mul and the four fused forms, in D, S and H; every FP to FP
// conversion and integer to FP; and the rounding of M4_FDS's quotients and
// roots (inj_*). One a cycle, 6 stages, the same latency for all: the
// operands in registers in cycle t (in_*), the result in out_d in t + 5
// (combinational, for a bypass) and in the registers out_q in t + 6.
//
//   F1  the operands taken apart (M4_PKG's fp_unpack), x * y + z chosen: y = 1
//       for add, sub and the conversions; the exponents' sums; an integer's
//       magnitude
//   F2  the multiplier's tree (M4_FMUL); z shifted to its place in the
//       window; the special cases
//   F3  the sum and the sum + 1
//   F4  the one of them (or the complement) that is the magnitude; its leading
//       zeros, no more than the format's least exponent allows (a one put
//       there: lim)
//   F5  the shift; whether to round up
//   F6  the increment over fraction and exponent, the overflow, packed
//
// The window, 165 bits: the product (106 bits) at 108 .. 3; z, shifted s >= 0
// from 164 .. 112. So with z far above, the product stands 3 bits below its last
// one and only makes the sticky part, whatever its size there; what of z goes
// below bit 0 is al_st. Subnormal operands are not normalized: the product
// then still has 53 bits from its first one on, or z covers it.
// e_top is the exponent (biased, the result's format) of bit 164. A result
// with e_top < 1 has its first one at least 56 bits lower: sticky only.
//
// The subtraction: w0 = P + ~Z. Negative: Z - P = ~w0. Else P - Z = w0 + 1, or w0
// and a sticky bit when some of Z was below bit 0.
//
// Tininess after rounding, as the ISA says: tiny unless rounding with an
// unbounded exponent reaches the least normal number.
//---------------------------------------------------------------------------
module M4_FMA
    import M4_PKG::*;
(
    input  logic          clk,
    input  logic          rst_n,

    input  logic          in_v,
    input  logic [4:0]    in_op,      // FO_ADD .. FO_NMADD without DIV and SQRT, FO_CVTFF, FO_CVTFI
    input  logic [1:0]    in_fmt,     // the operands' format
    input  logic [1:0]    in_dfmt,    // the result's (in_fmt but for the conversions)
    input  logic [2:0]    in_rm,      // never 7 (the dynamic mode put in before)
    input  logic          in_isg,     // from an integer: signed, 64 bits
    input  logic          in_iw,
    input  logic [63:0]   in_a,
    input  logic [63:0]   in_b,
    input  logic [63:0]   in_c,

    // ---- M4_FDS's result, taken into F3 in a cycle in which F2 has no operation (the user's care);
    //      in out_d four cycles later
    input  logic          inj_v,
    input  logic [63:0]   inj_m,      // at the window's bits 108 .. 45
    input  logic          inj_st,
    input  logic          inj_s,
    input  logic signed [12:0] inj_e, // the exponent of bit 164
    input  logic [1:0]    inj_fmt,
    input  logic [2:0]    inj_rm,
    input  logic          inj_nan,    // a special result instead: NaN, infinity, zero
    input  logic          inj_inf,
    input  logic          inj_zero,
    input  logic          inj_nv,
    input  logic          inj_dz,

    output logic          out_dv,
    output logic [63:0]   out_d,
    output logic [4:0]    out_dfl,    // NV DZ OF UF NX
    output logic          out_v,
    output logic [63:0]   out_q,
    output logic [4:0]    out_fl
);
    localparam int WW = 165;

    //-----------------------------------------------------------------------
    // F1
    //-----------------------------------------------------------------------
    fpv_t        ua, ub, uc;
    assign ua = fp_unpack(in_a, in_fmt);
    assign ub = fp_unpack(in_b, in_fmt);
    assign uc = fp_unpack(in_c, in_fmt);

    logic               i_as, i_ff, i_fi, i_one, i_fma;
    assign i_as  = in_op == FO_ADD || in_op == FO_SUB;
    assign i_ff  = in_op == FO_CVTFF;
    assign i_fi  = in_op == FO_CVTFI;
    assign i_one = i_as || i_ff || i_fi;                 // y = 1
    assign i_fma = in_op >= FO_MADD && in_op <= FO_NMADD;

    logic [63:0]        iv;
    logic               iv_n;
    assign iv   = in_iw ? in_a : {{32{in_isg && in_a[31]}}, in_a[31:0]};
    assign iv_n = in_isg && iv[63];

    logic               f1_v;
    logic [1:0]         f1_fmt;
    logic [2:0]         f1_rm;
    logic               f1_fi, f1_ps, f1_zs;
    fpv_t               f1_x, f1_y, f1_z;
    logic signed [12:0] f1_ep;          // the product's exponent (bit 107), biased as the operands
    logic signed [12:0] f1_s;           // z's shift
    logic [12:0]        f1_k;           // bit 107 to bit 164, the change of bias
    logic [63:0]        f1_i;
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) f1_v <= 1'b0;
        else        f1_v <= in_v;
    always_ff @(posedge clk) begin
        fpv_t        x, y, z;
        logic        zn;
        logic [12:0] ex, ey, ez, k0, k1, s0, c0, s1, c1, s2, c2;
        x = ua;
        if (i_fi) x = '0;                                // the integer comes in beside
        y = ub;
        if (i_one) begin y = '0; y.sig = {1'b1, 52'd0}; end
        z = i_as ? ub : uc;
        zn = in_op == FO_SUB || in_op == FO_MSUB || in_op == FO_NMADD;
        f1_ps <= i_fi ? iv_n : x.s ^ y.s ^ (in_op == FO_NMSUB || in_op == FO_NMADD);
        f1_zs <= (i_as || i_fma) ? z.s ^ zn : i_fi ? iv_n : x.s ^ y.s;       // (no z: a zero of the product's sign)
        if (!(i_as || i_fma)) begin z = '0; z.zero = 1'b1; z.ex = 11'd1; end
        // f1_ep = x + y - bias, f1_s = f1_ep + 57 - z: carry-save, one carry chain each
        ex = {2'd0, x.ex}; ey = i_one ? 13'd0 : {2'd0, y.ex}; ez = ~{2'd0, z.ex};
        k0 = i_one ? 13'd0 : -{2'd0, fp_bias(in_fmt)};
        k1 = i_one ? 13'd58 : 13'd58 - {2'd0, fp_bias(in_fmt)};
        s0 = ex ^ ey ^ k0; c0 = {(ex[11:0] & ey[11:0]) | (ex[11:0] & k0[11:0]) | (ey[11:0] & k0[11:0]), 1'b0};
        s1 = ex ^ ey ^ ez; c1 = {(ex[11:0] & ey[11:0]) | (ex[11:0] & ez[11:0]) | (ey[11:0] & ez[11:0]), 1'b0};
        s2 = s1 ^ c1 ^ k1; c2 = {(s1[11:0] & c1[11:0]) | (s1[11:0] & k1[11:0]) | (c1[11:0] & k1[11:0]), 1'b0};
        f1_ep <= s0 + c0;
        f1_s  <= s2 + c2;
        f1_k  <= i_fi ? 13'd119 + {2'd0, fp_bias(in_dfmt)}
                      : 13'd57 + (i_ff ? {2'd0, fp_bias(in_dfmt)} - {2'd0, fp_bias(in_fmt)} : 13'd0);
        f1_i  <= i_fi ? (iv_n ? ~iv + 64'd1 : iv) : 64'd0;
        f1_x  <= x; f1_y <= y; f1_z <= z;
        f1_fi <= i_fi; f1_fmt <= in_dfmt; f1_rm <= in_rm;
    end

    //-----------------------------------------------------------------------
    // F2
    //-----------------------------------------------------------------------
    logic [105:0]       m_s, m_c, m_t;                   // registers
    // (its operands' registers are F1's. No operation: 0, for an injection then adds nothing)
    M4_FMUL u_mul (.clk(clk), .a_i((in_v && !i_fi) ? ua.sig : 53'd0), .b_i(i_one ? {1'b1, 52'd0} : ub.sig), .s(m_s), .c(m_c), .t(m_t));

    typedef struct packed {
        logic [1:0] fmt;
        logic [2:0] rm;
        logic       ps, zs, sub;
        logic       nan, inf, zero, nv, dz;              // a special result, its flags
        logic       sps;                                 // an infinity's or a special zero's sign
    } ctl_t;

    logic               p_zero, z_far;
    logic [7:0]         sh;
    logic [WW+52:0]     al_x;
    assign p_zero = f1_x.zero || f1_y.zero;
    assign z_far  = f1_s[12];                            // z above the window's place for it (or 0, with a product under every format's range: 1 is right too)
    assign sh     = (p_zero || f1_s[12]) ? 8'd0 : (|f1_s[11:8] || f1_s[7:0] > 8'd165) ? 8'd165 : f1_s[7:0];     // (165: all of z below bit 0)
    assign al_x   = {f1_z.sig, 165'd0} >> sh;

    logic               f2_v, f2_st;
    ctl_t               f2_c;
    logic [WW-1:0]      f2_al;                           // (complemented for a subtraction)
    logic signed [12:0] f2_et;
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) f2_v <= 1'b0;
        else        f2_v <= f1_v || inj_v;
    always_ff @(posedge clk) begin
        logic        sub, pinf, bad, anan;
        ctl_t        c;
        sub  = f1_ps != f1_zs;
        pinf = f1_x.inf || f1_y.inf;
        anan = f1_x.nan || f1_y.nan || f1_z.nan;
        bad  = (f1_x.inf && f1_y.zero) || (f1_x.zero && f1_y.inf) || (pinf && f1_z.inf && sub && !anan);
        c      = '0;
        c.fmt  = f1_fmt; c.rm = f1_rm; c.ps = f1_ps; c.zs = f1_zs; c.sub = sub;
        c.nan  = anan || bad;
        c.nv   = bad || f1_x.snan || f1_y.snan || f1_z.snan;
        c.inf  = pinf || f1_z.inf;
        c.sps  = pinf ? f1_ps : f1_zs;
        f2_al <= (al_x[WW+52:53] | {56'd0, f1_i, 45'd0}) ^ {WW{sub}};
        f2_st <= |al_x[52:0];
        f2_et <= (p_zero && !f1_fi) || z_far ? {2'd0, f1_z.ex} : f1_ep + f1_k;
        if (inj_v) begin
            c      = '0;
            c.fmt  = inj_fmt; c.rm = inj_rm; c.ps = inj_s; c.zs = inj_s;
            c.nan  = inj_nan; c.inf = inj_inf; c.zero = inj_zero; c.nv = inj_nv; c.dz = inj_dz; c.sps = inj_s;
            f2_al <= {56'd0, inj_m, 45'd0};
            f2_st <= inj_st;
            f2_et <= inj_e;
        end
        f2_c <= c;
    end

    //-----------------------------------------------------------------------
    // F3
    //-----------------------------------------------------------------------
    logic               f3_v, f3_st;
    ctl_t               f3_c;
    logic [WW:0]        f3_w0;
    logic [108:0]       f3_w1;
    logic [WW-1:0]      f3_lim;
    logic signed [12:0] f3_et;
    // The product and z's part below bit 109 go through the carry chains; above, where only z is, z or
    // z + 1. (Both parts below are under 2^109: one carry at most.) The sum + 1 is for a difference that is
    // not negative: its upper part is 0, and is not made
    logic [108:0]       lo0, lo1;
    logic               ca0, ca1;                        // (ca1 not used)
    logic [WW-109:0]    hi0, hi1;
    logic [109:0]       a_s, a_c;
    always_comb begin
        logic [108:0] r0, r1, r2, r3, s1;
        logic [109:0] c1;
        r0 = {m_s, 3'd0};
        r1 = {m_c, 3'd0};
        r2 = {m_t, 3'd0};
        r3 = f2_al[108:0];
        s1 = r0 ^ r1 ^ r3;
        c1 = {(r0 & r1) | (r0 & r3) | (r1 & r3), 1'b0};
`ifdef M4_ASIC
        a_s = {1'b0, s1}; a_c = c1;                      // (r2 is 0)
`else
        a_s = {1'b0, s1} ^ c1 ^ {1'b0, r2};
        a_c = {(s1 & c1[108:0]) | (s1 & r2) | (c1[108:0] & r2), 1'b0};
`endif
    end
    assign {ca0, lo0} = a_s + a_c;
    logic               lsb1;                            // (the + 1's carry-in, dropped)
    assign {ca1, lo1, lsb1} = {a_s, 1'b1} + {a_c, 1'b1};
    assign hi0 = {f2_c.sub, f2_al[WW-1:109]};
    M4_INC #(.W(WW-108)) u_hi (.d(hi0), .inc(1'b1), .q(hi1));
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) f3_v <= 1'b0;
        else        f3_v <= f2_v;
    always_ff @(posedge clk) begin
        logic [12:0] l;
        f3_w0 <= {ca0 ? hi1 : hi0, lo0};
        f3_w1 <= lo1;
        l      = f2_et - 13'd1;                          // the most the result may be shifted
        for (int i = 0; i < WW; i++) f3_lim[WW-1-i] <= (f2_et[12] || f2_et == 13'd0) ? i == 0 : l[12:0] == 13'(i);
        f3_et <= (f2_et[12] || f2_et == 13'd0) ? 13'd1 : f2_et;
        f3_st <= f2_st;
        f3_c  <= f2_c;
    end

    //-----------------------------------------------------------------------
    // F4
    //-----------------------------------------------------------------------
    logic               neg;
    logic [WW-1:0]      mag;
    logic [7:0]         lz;
    assign neg = f3_w0[WW];
    assign mag = ({WW{neg}} & ~f3_w0[WW-1:0]) |
                 ({WW{!neg && f3_c.sub && !f3_st}} & WW'(f3_w1)) |
                 ({WW{!neg && !(f3_c.sub && !f3_st)}} & f3_w0[WW-1:0]);
    M4_LZC #(.W(WW)) u_lzc (.d(mag | f3_lim), .n(lz));

    logic               f4_v, f4_st, f4_z, f4_s;
    ctl_t               f4_c;
    logic [WW-1:0]      f4_m;
    logic [7:0]         f4_n;
    logic signed [12:0] f4_et;
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) f4_v <= 1'b0;
        else        f4_v <= f3_v;
    always_ff @(posedge clk) begin
        f4_m  <= mag;
        f4_n  <= lz;
        f4_z  <= mag == '0 && !f3_st;
        f4_s  <= neg ? f3_c.zs : f3_c.ps;
        f4_st <= f3_st;
        f4_et <= f3_et;
        f4_c  <= f3_c;
    end

    //-----------------------------------------------------------------------
    // F5
    //-----------------------------------------------------------------------
    logic [WW-1:0]      sf;
    logic               sgn, sp, toinf;
    assign sf    = f4_m << f4_n;
    assign sgn   = (f4_z && f4_c.sub) ? f4_c.rm == 3'b010 : f4_s;
    assign sp    = f4_c.nan || f4_c.inf || f4_c.zero || f4_z;
    assign toinf = f4_c.rm == 3'b000 || f4_c.rm == 3'b100 || (f4_c.rm == 3'b010 && sgn) || (f4_c.rm == 3'b011 && !sgn);

    logic               f5_v, f5_l, f5_g, f5_gu, f5_tz, f5_s, f5_sp;
    logic [2:0]         f5_t;                            // bits set: below D's, S's, H's place, less the narrower one's
    logic [2:0]         f5_o;                            // all ones: the same way
    logic [2:0]         f5_rm;
    logic [1:0]         f5_fmt;
    logic [12:0]        f5_e;
    logic [51:0]        f5_f;
    logic [63:0]        f5_alt;                          // a special result, or what an overflow gives
    logic [4:0]         f5_afl;
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) f5_v <= 1'b0;
        else        f5_v <= f4_v;
    always_ff @(posedge clk) begin
        f5_e    <= sf[WW-1] ? f4_et - {5'd0, f4_n} : 13'd0;
        // ones below the last bit: the increment goes in at bit 0 for every format
        f5_f    <= sf[163:112] | (f4_c.fmt == FF_D ? 52'd0 : f4_c.fmt == FF_S ? {23'd0, {29{1'b1}}} : {10'd0, {42{1'b1}}});
        f5_l    <= f4_c.fmt == FF_D ? sf[112] : f4_c.fmt == FF_S ? sf[141] : sf[154];
        f5_g    <= f4_c.fmt == FF_D ? sf[111] : f4_c.fmt == FF_S ? sf[140] : sf[153];
        f5_gu   <= f4_c.fmt == FF_D ? sf[110] : f4_c.fmt == FF_S ? sf[139] : sf[152];
        f5_t    <= {f4_c.fmt == FF_H && |sf[151:139], f4_c.fmt != FF_D && |sf[138:110], |sf[109:0] || f4_st};
        f5_o    <= {f4_c.fmt != FF_D || &sf[139:111], f4_c.fmt == FF_H || &sf[152:140], &sf[163:153]};
        f5_tz   <= !sf[WW-1];
        f5_s    <= sgn;
        f5_sp   <= sp;
        f5_rm   <= f4_c.rm;
        f5_fmt  <= f4_c.fmt;
        f5_afl  <= f4_c.nan ? {f4_c.nv, 4'd0} : f4_c.inf ? {1'b0, f4_c.dz, 3'd0} : sp ? 5'd0 : 5'b00101;
        f5_alt  <= f4_c.nan ? fp_pack(f4_c.fmt, 1'b0, 11'h7ff, {1'b1, 51'd0}) :
                   f4_c.inf ? fp_pack(f4_c.fmt, f4_c.sps, 11'h7ff, 52'd0) :
                   sp       ? fp_pack(f4_c.fmt, f4_c.zero ? f4_c.sps : sgn, 11'd0, 52'd0) :
                   toinf    ? fp_pack(f4_c.fmt, sgn, 11'h7ff, 52'd0) : fp_pack(f4_c.fmt, sgn, 11'h7fe, {52{1'b1}});
    end

    //-----------------------------------------------------------------------
    // F6
    //-----------------------------------------------------------------------
    logic [64:0]        ef;
    logic               ru, inc, inc_u, tiny, ov0, ov1, ovf;
    M4_INC #(.W(65)) u_inc (.d({f5_e, f5_f}), .inc(inc), .q(ef));
    always_comb begin
        ru    = |f5_t;
        inc   = fp_inc(f5_rm, f5_s, f5_l, f5_g, f5_gu || ru);
        inc_u = fp_inc(f5_rm, f5_s, 1'b1, f5_gu, ru);    // (its last bit is one of f5_o)
        tiny  = f5_tz && !(&f5_o && inc_u);
        // too large as it is; or with the increment
        ov0   = f5_fmt == FF_D ? |f5_e[12:11] || &f5_e[10:0] : f5_fmt == FF_S ? |f5_e[12:8] || &f5_e[7:0] : |f5_e[12:5] || &f5_e[4:0];
        ov1   = (f5_fmt == FF_D ? &f5_e[10:1] : f5_fmt == FF_S ? &f5_e[7:1] : &f5_e[4:1]) && &f5_f;
        ovf   = ov0 || (ov1 && inc);
        out_d   = (f5_sp || ovf) ? f5_alt : fp_pack(f5_fmt, f5_s, ef[62:52], ef[51:0]);
        out_dfl = (f5_sp || ovf) ? f5_afl : {3'd0, tiny && (f5_g || f5_gu || ru), f5_g || f5_gu || ru};
        out_dv  = f5_v;
    end
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) out_v <= 1'b0;
        else        out_v <= out_dv;
    always_ff @(posedge clk) begin
        out_q  <= out_d;
        out_fl <= out_dfl;
    end
endmodule : M4_FMA
