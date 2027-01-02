`timescale 1ns/1ps
//---------------------------------------------------------------------------
// M4_VFMA : a multiply-add of mmRISC-4's vector unit (P2 V5's trial; Plan/P2.md 8.9):
//           M4_FMA's way (P1 S4.1) in the width of FP32 (WIDE = 1: FP32, FP16, BF16)
//           or of FP16 alone (WIDE = 0)
//
// +-(a * b) +- c, rounded once; add (one: b = 1), multiply (noz: no c), every conversion
// between the formats, integers of DW bits (or fewer, extended by the user) to FP. x and y
// (fx), z (fz) and the result (fd) each in its own format: the widening forms too. One a
// cycle, 6 stages: the operands in registers in t (in_*), the result in out_d in t + 5
// (combinational), for W's register.
//
//   F1  the operands taken apart; the exponents' sums, in the result's bias; an
//       integer's magnitude
//   F2  the multiplier: 2 rows; z shifted to its place in the window; the special cases
//   F3  the sum and the sum + 1
//   F4  the one of them (or the complement) that is the magnitude; its leading zeros,
//       no more than the result's least exponent allows
//   F5  the shift; what rounds
//   F6  the increment, the overflow, packed
//
// The window, WW = 3 P + 6 bits for P bits of significand: the product at 2 P + 2 .. 3; z
// shifted s >= 0 from the top down. et: the exponent (the result's bias) of the top bit.
//---------------------------------------------------------------------------
module M4_VFMA
    import M4_PKG::*;
#(
    parameter int WIDE = 1,
    parameter int DW   = WIDE ? 32 : 16
)(
    input  logic          clk,
    input  logic          rst_n,
    input  logic          in_v,
    input  logic [1:0]    in_fx,      // a's and b's format: 0 FP32, 1 BF16, 2 FP16 (WIDE = 0: not used)
    input  logic [1:0]    in_fz,      // c's
    input  logic [1:0]    in_fd,      // the result's
    input  logic          in_one,     // b = 1
    input  logic          in_noz,     // no c
    input  logic          in_int,     // a is an integer (with in_one, in_noz)
    input  logic          in_isg,     // signed
    input  logic          in_toi,     // a to an integer (with in_one, in_noz): of 8, 16, 32 bits (in_iw), saturated
    input  logic [1:0]    in_iw,
    input  logic          in_np,      // the product negated
    input  logic          in_nz,      // c negated
    input  logic [2:0]    in_rm,      // the ISA's; 5: to odd
    input  logic [DW-1:0] in_a,       // a narrow value: in the low bits
    input  logic [DW-1:0] in_b,
    input  logic [DW-1:0] in_c,
    output logic          out_dv,
    output logic [DW-1:0] out_d,
    output logic [4:0]    out_dfl     // NV DZ OF UF NX
);
    localparam int P  = WIDE ? 24 : 11;
    localparam int EB = WIDE ? 8 : 5;
    localparam int EW = WIDE ? 11 : 8;          // exponents' sums, signed
    localparam int WW = 3 * P + 6;
    localparam int NW = $clog2(WW);
    localparam logic [1:0] FS = 2'd0, FB = 2'd1, FH = 2'd2;

    typedef struct packed {
        logic          s, zero, inf, nan, snan;
        logic [EB-1:0] ex;
        logic [P-1:0]  sig;
    } v_t;
    function automatic v_t unpack(input logic [DW-1:0] v, input logic [1:0] f);
        v_t            r;
        logic [EB-1:0] e;
        logic [P-2:0]  fr;
        logic          ones, ez, fz;
        logic [31:0]   w;
        w = 32'(v);
        if (WIDE != 0) begin
            r.s  = f == FS ? w[31] : w[15];
            e    = EB'(f == FS ? w[30:23] : f == FB ? w[14:7] : {3'd0, w[14:10]});
            fr   = (P-1)'(f == FS ? w[22:0] : f == FB ? {w[6:0], 16'd0} : {w[9:0], 13'd0});
            ones = &e[4:0] && (f == FH || &e[EB-1 -: 3]);
        end else begin
            r.s = w[15]; e = EB'(w[14:10]); fr = (P-1)'(w[9:0]); ones = &e;
        end
        ez     = e == '0;
        fz     = fr == '0;
        r.zero = ez && fz;
        r.inf  = ones && fz;
        r.nan  = ones && !fz;
        r.snan = ones && !fz && !fr[P-2];
        r.ex   = {e[EB-1:1], e[0] || ez};
        r.sig  = {!ez, fr};
        return r;
    endfunction
    function automatic logic [EW-1:0] bias(input logic [1:0] f);
        return (WIDE == 0 || f == FH) ? EW'(15) : EW'(127);
    endfunction
    function automatic logic [DW-1:0] pack(input logic [1:0] f, input logic s, input logic [EB-1:0] e, input logic [P-2:0] fr);
        logic [31:0] r;
        if (WIDE == 0) r = {16'd0, s, 5'(e), fr[P-2 -: 10]};
        else           r = f == FS ? 32'({s, 8'(e), fr}) : f == FB ? {16'd0, s, 8'(e), fr[P-2 -: 7]} : {16'd0, s, e[4:0], fr[P-2 -: 10]};
        return DW'(r);
    endfunction

    //-----------------------------------------------------------------------
    // F1
    //-----------------------------------------------------------------------
    v_t                   ua, ub, uc;
    assign ua = unpack(in_a, in_fx);
    assign ub = unpack(in_b, in_fx);
    assign uc = unpack(in_c, in_fz);

    logic                 f1_v, f1_i, f1_ps, f1_zs;
    logic                 f1_toi, f1_isg;
    logic [1:0]           f1_fd, f1_iw;
    logic [2:0]           f1_rm;
    v_t                   f1_x, f1_y, f1_z;
    logic signed [EW-1:0] f1_ep, f1_s;
    logic [DW-1:0]        f1_m;
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) f1_v <= 1'b0;
        else        f1_v <= in_v;
    always_ff @(posedge clk) begin
        v_t            x, y, z;
        logic          n;
        logic [EW-1:0] ex, ey, ez, k0, k1, s0, c0, s1, c1, s2, c2;
        x = ua; y = ub; z = uc;
        n = in_isg && in_a[DW-1];
        if (in_int || in_toi) begin x = '0; x.ex[0] = 1'b1; end
        if (in_one) begin y = '0; y.sig[P-1] = 1'b1; end
        f1_ps <= in_int ? n : in_toi ? ua.s : x.s ^ y.s ^ in_np;
        f1_zs <= in_noz ? (in_int ? n : in_toi ? ua.s : x.s ^ y.s ^ in_np) : z.s ^ in_nz;
        if (in_noz) begin z = '0; z.zero = 1'b1; z.ex[0] = 1'b1; end
        if (in_toi) z = ua;                              // the value in z's place, its units at a fixed bit
        // the product's exponent in the result's bias: x + y - 2 bias(fx) + bias(fd). z: FP16 in FP32's
        // bias is + 112, which changes the upper bits only
        ex = in_toi ? '0 : EW'(x.ex); ey = in_one ? '0 : EW'(y.ex);
        ez = EW'(z.ex);
        if (WIDE != 0 && in_fz == FH && in_fd != FH && !in_toi) ez = EW'({z.ex[4], {3{!z.ex[4]}}, z.ex[3:0]});
        k0 = bias(in_fd) - bias(in_fx) - (in_one ? '0 : bias(in_fx));
        k1 = in_toi ? bias(in_fx) + EW'(DW) : k0 + EW'(P + 5);
        ez = ~ez;
        s0 = ex ^ ey ^ k0; c0 = EW'({(ex & ey) | (ex & k0) | (ey & k0), 1'b0});
        s1 = ex ^ ey ^ ez; c1 = EW'({(ex & ey) | (ex & ez) | (ey & ez), 1'b0});
        s2 = s1 ^ c1 ^ k1; c2 = EW'({(s1 & c1) | (s1 & k1) | (c1 & k1), 1'b0});
        f1_ep <= in_int ? bias(in_fd) + EW'(DW - 2) : s0 + c0;
        f1_s  <= in_int ? '0 : s2 + c2;
        f1_m  <= in_int ? (n ? -in_a : in_a) : '0;
        f1_x  <= x; f1_y <= y;
        z.ex = EB'(~ez); f1_z <= z;
        f1_toi <= in_toi; f1_isg <= in_isg; f1_iw <= in_iw;
        f1_i  <= in_int; f1_fd <= in_fd; f1_rm <= in_rm;
    end

    //-----------------------------------------------------------------------
    // F2
    //-----------------------------------------------------------------------
    logic [2*P-1:0]       m_s, m_c;
`ifdef M4_ASIC
    // the digits of b, 2 bits each: 0, 1, 2, 3 times a; 12 (6) rows, carry-save adders to 2
    localparam int ND = (P + 1) / 2;
    logic [P+1:0]         a3;
    logic [ND-1:0]        b1, b2, b3;
    always_ff @(posedge clk) begin
        logic [P-1:0] a;
        logic [P:0]   b;
        a = (in_int || in_toi) ? '0 : ua.sig;
        b = in_one ? {2'b01, {(P-1){1'b0}}} : {1'b0, ub.sig};
        a3 <= {2'd0, a} + {1'b0, a, 1'b0};
        for (int i = 0; i < ND; i++) begin
            b1[i] <= b[2*i +: 2] == 2'd1; b2[i] <= b[2*i +: 2] == 2'd2; b3[i] <= b[2*i +: 2] == 2'd3;
        end
    end
    logic [2*P-1:0]       s_n, c_n;
    always_comb begin
        logic [2*P-1:0] r [ND];
        logic [2*P-1:0] q [ND];
        int n, m;
        for (int i = 0; i < ND; i++)
            r[i] = (2*P)'({(P+2){b1[i]}} & {2'd0, f1_x.sig} | {(P+2){b2[i]}} & {1'b0, f1_x.sig, 1'b0} | {(P+2){b3[i]}} & a3) << (2 * i);
        n = ND;
        for (int l = 0; l < 5; l++) begin                // 12, 8, 6, 4, 3, 2
            m = 0;
            for (int i = 0; i < ND; i++) q[i] = '0;
            if (n > 2) begin
                for (int i = 0; i < ND / 3; i++)
                    if (3*i + 2 < n) begin
                        q[m]   = r[3*i] ^ r[3*i+1] ^ r[3*i+2];
                        q[m+1] = ((r[3*i] & r[3*i+1]) | (r[3*i] & r[3*i+2]) | (r[3*i+1] & r[3*i+2])) << 1;
                        m = m + 2;
                    end
                for (int i = 3 * (n / 3); i < n; i++) begin q[m] = r[i]; m = m + 1; end
                r = q; n = m;
            end
        end
        s_n = r[0]; c_n = r[1];
    end
    always_ff @(posedge clk) begin m_s <= s_n; m_c <= c_n; end
`else
    // DSPs: a * b's 17 bits, a * the rest (FP16: one)
    (* keep = "true" *) logic [P-1:0] ma, mb;            // (AREG, BREG)
    always_ff @(posedge clk) begin
        ma <= (in_int || in_toi) ? '0 : ua.sig;
        mb <= in_one ? {1'b1, {(P-1){1'b0}}} : ub.sig;
    end
    if (WIDE != 0) begin : g_m2
        logic [40:0] p0;
        logic [30:0] p1;
        always_ff @(posedge clk) begin p0 <= ma * mb[16:0]; p1 <= ma * mb[P-1:17]; end
        assign m_s = (2*P)'(p0);
        assign m_c = (2*P)'({p1, 17'd0});
    end else begin : g_m1
        always_ff @(posedge clk) m_s <= ma * mb;
        assign m_c = '0;
    end
`endif

    typedef struct packed {
        logic [1:0] fmt;
        logic [2:0] rm;
        logic       ps, zs, sub;
        logic       nan, inf, nv;
        logic       sps;                                 // an infinity's sign
        logic       toi, isg, far;                       // to an integer; 2^DW or more
        logic [1:0] iw;
    } ctl_t;
    logic                 p_zero, z_far;
    logic [NW-1:0]        sh;
    logic [WW+P-1:0]      al_x;
    assign p_zero = f1_x.zero || f1_y.zero;
    assign z_far  = f1_s[EW-1];
    assign sh     = ((p_zero && !f1_toi) || z_far) ? '0 : (f1_s > EW'(WW)) ? NW'(WW) : f1_s[NW-1:0];
    assign al_x   = {f1_z.sig, {WW{1'b0}}} >> sh;

    logic                 f2_v, f2_st;
    ctl_t                 f2_c;
    logic [WW-1:0]        f2_al;
    logic signed [EW-1:0] f2_et;
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) f2_v <= 1'b0;
        else        f2_v <= f1_v;
    always_ff @(posedge clk) begin
        logic sub, pinf, bad, anan;
        sub  = f1_ps != f1_zs;
        pinf = f1_x.inf || f1_y.inf;
        anan = f1_x.nan || f1_y.nan || f1_z.nan;
        bad  = (f1_x.inf && f1_y.zero) || (f1_x.zero && f1_y.inf) || (pinf && f1_z.inf && sub && !anan);
        f2_c.fmt <= f1_fd; f2_c.rm <= f1_rm; f2_c.ps <= f1_ps; f2_c.zs <= f1_zs; f2_c.sub <= sub;
        f2_c.nan <= anan || bad;
        f2_c.nv  <= bad || f1_x.snan || f1_y.snan || f1_z.snan;
        f2_c.inf <= pinf || f1_z.inf;
        f2_c.sps <= pinf ? f1_ps : f1_zs;
        f2_c.toi <= f1_toi; f2_c.isg <= f1_isg; f2_c.iw <= f1_iw; f2_c.far <= z_far;
        f2_al <= (al_x[WW+P-1:P] | WW'({f1_m, {(2*P+3-DW){1'b0}}})) ^ {WW{sub}};
        f2_st <= |al_x[P-1:0];
        f2_et <= f1_toi ? EW'(1) : ((p_zero && !f1_i) || z_far) ? EW'(f1_z.ex) : f1_ep + EW'(P + 4);
    end

    //-----------------------------------------------------------------------
    // F3: the product and z's part below bit LO through the carry chains; above, z or z + 1
    //-----------------------------------------------------------------------
    localparam int LO = 2 * P + 3;
    logic                 f3_v, f3_st;
    ctl_t                 f3_c;
    logic [WW:0]          f3_w0;
    logic [LO-1:0]        f3_w1;
    logic [WW-1:0]        f3_lim;
    logic signed [EW-1:0] f3_et;
    logic [LO-1:0]        lo0, lo1;
    logic                 ca0, ca1, lsb1;
    logic [WW-LO:0]       hi0, hi1;
    logic [LO-1:0]        a_s;
    logic [LO:0]          a_c;
    always_comb begin
        logic [LO-1:0] r0, r1, r3;
        r0 = {m_s, 3'd0}; r1 = {m_c, 3'd0}; r3 = f2_al[LO-1:0];
        a_s = r0 ^ r1 ^ r3;
        a_c = {(r0 & r1) | (r0 & r3) | (r1 & r3), 1'b0};
    end
    assign {ca0, lo0}       = {1'b0, a_s} + a_c;
    assign {ca1, lo1, lsb1} = {1'b0, a_s, 1'b1} + {a_c, 1'b1};
    assign hi0 = {f2_c.sub, f2_al[WW-1:LO]};
    M4_INC #(.W(WW-LO+1)) u_hi (.d(hi0), .inc(1'b1), .q(hi1));
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) f3_v <= 1'b0;
        else        f3_v <= f2_v;
    always_ff @(posedge clk) begin
        logic [EW-1:0] l;
        logic          lo;
        lo = f2_et[EW-1] || f2_et == '0;
        f3_w0 <= {ca0 ? hi1 : hi0, lo0};
        f3_w1 <= lo1;
        l      = f2_et - EW'(1);                         // the most the result may be shifted
        for (int i = 0; i < WW; i++) f3_lim[WW-1-i] <= lo ? i == 0 : l == EW'(i);
        f3_et <= lo ? EW'(1) : f2_et;
        f3_st <= f2_st;
        f3_c  <= f2_c;
    end

    //-----------------------------------------------------------------------
    // F4
    //-----------------------------------------------------------------------
    logic                 neg;
    logic [WW-1:0]        mag;
    logic [NW-1:0]        lz;
    assign neg = f3_w0[WW];
    assign mag = ({WW{neg}} & ~f3_w0[WW-1:0]) |
                 ({WW{!neg && f3_c.sub && !f3_st}} & WW'(f3_w1)) |
                 ({WW{!neg && !(f3_c.sub && !f3_st)}} & f3_w0[WW-1:0]);
    M4_LZC #(.W(WW)) u_lzc (.d(mag | f3_lim), .n(lz));

    logic                 f4_v, f4_st, f4_z, f4_s;
    ctl_t                 f4_c;
    logic [WW-1:0]        f4_m;
    logic [NW-1:0]        f4_n;
    logic signed [EW-1:0] f4_et;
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
    localparam int LS = WW - P;                          // the last bit's place: FP32's (FP16's in WIDE = 0)
    localparam int LH = WW - 11, LB = WW - 8, LI = WW - DW;
    localparam logic [WW-1:0] ONE = 1;
    localparam logic [WW-1:0] MH = (ONE << (LH-2)) - ONE, MB = (ONE << (LB-2)) - ONE, MS = (ONE << (LS-2)) - ONE;      // below FP16's (BF16's) 3rd bit under the last
    logic [WW-1:0]        sf;
    logic                 sgn, sp, toinf, fs, fh, fb;
    assign sf    = f4_m << f4_n;
    assign sgn   = (f4_z && f4_c.sub) ? f4_c.rm == 3'b010 : f4_s;
    assign sp    = f4_c.nan || f4_c.inf || f4_z;
    assign toinf = f4_c.rm == 3'b000 || f4_c.rm == 3'b100 || (f4_c.rm == 3'b010 && sgn) || (f4_c.rm == 3'b011 && !sgn);
    assign fs    = !f4_c.toi && (WIDE == 0 || f4_c.fmt == FS);
    assign fh    = !f4_c.toi && WIDE != 0 && f4_c.fmt == FH;
    assign fb    = !f4_c.toi && WIDE != 0 && f4_c.fmt == FB;

    logic                 f5_v, f5_l, f5_g, f5_gu, f5_r, f5_o, f5_tz, f5_s, f5_sp;
    function automatic logic sel(input logic [1:0] w, input logic a, input logic b, input logic c);
        return w == 2'd0 ? a : w == 2'd1 ? b : c;
    endfunction
    logic                 f5_toi, f5_isg, f5_nan, f5_m;
    logic                 f5_ob, f5_oh, f5_o1, f5_o0;      // an integer's: its top bit, ones above it, all ones (any) below
    logic [1:0]           f5_iw;
    logic [2:0]           f5_rm;
    logic [1:0]           f5_fmt;
    logic [EW-1:0]        f5_e;
    logic [P-2:0]         f5_f;
    logic [DW-1:0]        f5_alt;
    logic [4:0]           f5_afl;
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) f5_v <= 1'b0;
        else        f5_v <= f4_v;
    always_ff @(posedge clk) begin
        logic [P-2:0] low;                               // ones below the last bit
        low = '0;
        if (fh) low = (P-1)'({(LH-LS > 0 ? LH-LS : 1){1'b1}});
        if (fb) low = (P-1)'({(LB-LS > 0 ? LB-LS : 1){1'b1}});
        {f5_m, f5_e[EB-1:0], f5_f} <= sf[WW-1 -: DW] ^ {DW{f4_s}};
        if (!f4_c.toi) f5_f <= sf[WW-2 -: P-1] | low;
        if (!f4_c.toi) f5_e  <= sf[WW-1] ? f4_et - EW'(f4_n) : '0;
        f5_l  <= (fs & sf[LS])   | (fh & sf[LH])   | (fb & sf[LB])   | (f4_c.toi & sf[LI]);
        f5_g  <= (fs & sf[LS-1]) | (fh & sf[LH-1]) | (fb & sf[LB-1]) | (f4_c.toi & sf[LI-1]);
        f5_gu <= (fs & sf[LS-2]) | (fh & sf[LH-2]) | (fb & sf[LB-2]) | (f4_c.toi & sf[LI-2]);
        f5_r  <= f4_st || |sf[LI-3:0] || |(sf & ({WW{!f4_c.toi}} & MS | {WW{fh | fb}} & MH | {WW{fb}} & MB));
        f5_o  <= fs ? &sf[WW-2:LS-1] : fh ? &sf[WW-2:LH-1] : &sf[WW-2:LB-1];
        f5_toi <= f4_c.toi; f5_isg <= f4_c.isg; f5_iw <= f4_c.iw; f5_nan <= f4_c.nan;
        f5_ob <= sel(f4_c.iw, sf[WW-DW+7], sf[WW-DW+15], sf[WW-1]);
        f5_oh <= f4_c.far || f4_c.nan || f4_c.inf || sel(f4_c.iw, |sf[WW-1:WW-DW+8], DW > 16 && |(sf[WW-1:WW-DW] >> 16), 1'b0);
        f5_o1 <= &sf[WW-DW+6:WW-DW] && (f4_c.iw == 2'd0 || &sf[WW-DW+14:WW-DW+7]) && (!f4_c.iw[1] || &sf[WW-2:WW-DW+15-(DW<32?1:0)]);
        f5_o0 <= |sf[WW-DW+6:WW-DW] || (f4_c.iw != 2'd0 && |sf[WW-DW+14:WW-DW+7]) || (f4_c.iw[1] && |sf[WW-2:WW-DW+15-(DW<32?1:0)]);
        f5_tz <= !sf[WW-1];
        f5_s  <= sgn; f5_sp <= sp; f5_rm <= f4_c.rm; f5_fmt <= f4_c.fmt;
        f5_afl <= f4_c.nan ? {f4_c.nv, 4'd0} : sp ? 5'd0 : 5'b00101;
        f5_alt <= f4_c.nan ? pack(f4_c.fmt, 1'b0, '1, {1'b1, {(P-2){1'b0}}}) :
                  f4_c.inf ? pack(f4_c.fmt, f4_c.sps, '1, '0) :
                  sp       ? pack(f4_c.fmt, sgn, '0, '0) :
                  toinf    ? pack(f4_c.fmt, sgn, '1, '0) : pack(f4_c.fmt, sgn, {{(EB-1){1'b1}}, 1'b0}, '1);
    end

    //-----------------------------------------------------------------------
    // F6
    //-----------------------------------------------------------------------
    logic [DW-1:0]        ef;
    logic                 inc, inc_u, tiny, ov0, ov1, ovf, nx, fh6;
    M4_INC #(.W(DW)) u_inc (.d({f5_m, f5_e[EB-1:0], f5_f}), .inc(inc ^ (f5_toi & f5_s)), .q(ef));
    logic                 iov;
    logic [DW-1:0]        isat;
    always_comb begin
        iov = f5_oh || (f5_isg ? (f5_s ? f5_ob && (f5_o0 || inc) : f5_ob || (f5_o1 && inc))
                               : (f5_s ? f5_ob || f5_o0 || inc : f5_ob && f5_o1 && inc));
        // the largest (NaN too) or the least
        for (int i = 0; i < DW; i++)
            isat[i] = (f5_s && !f5_nan) ? f5_isg && i == (f5_iw == 2'd0 ? 7 : f5_iw == 2'd1 ? 15 : 31)
                                        : !(f5_isg && i == (f5_iw == 2'd0 ? 7 : f5_iw == 2'd1 ? 15 : 31));
    end
    always_comb begin
        logic [P-2:0] fr;
        fh6   = WIDE != 0 && f5_fmt == FH;
        nx    = f5_g || f5_gu || f5_r;
        inc   = fp_inc(f5_rm, f5_s, f5_l, f5_g, f5_gu || f5_r);
        inc_u = fp_inc(f5_rm, f5_s, 1'b1, f5_gu, f5_r);
        tiny  = f5_tz && !(f5_o && inc_u);
        ov0   = fh6 ? |f5_e[EW-1:5] || &f5_e[4:0] : |f5_e[EW-1:EB] || &f5_e[EB-1:0];
        ov1   = (fh6 ? &f5_e[4:1] : &f5_e[EB-1:1]) && &f5_f;
        ovf   = ov0 || (ov1 && inc);
        fr    = ef[P-2:0];
        if (f5_rm == 3'd5 && nx) fr = fr | (P-1)'(1 << (!(WIDE != 0) ? 0 : fh6 ? LH-LS : f5_fmt == FB ? LB-LS : 0));
        out_d   = (f5_sp || ovf) ? f5_alt : pack(f5_fmt, f5_s, ef[P-1 +: EB], fr);
        out_dfl = (f5_sp || ovf) ? f5_afl : {3'd0, tiny && nx, nx};
        if (f5_toi) begin out_d = iov ? isat : ef; out_dfl = {iov, 3'd0, nx && !iov}; end
        out_dv  = f5_v;
    end
endmodule : M4_VFMA
