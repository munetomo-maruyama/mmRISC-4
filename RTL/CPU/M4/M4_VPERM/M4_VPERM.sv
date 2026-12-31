`timescale 1ns/1ps
//---------------------------------------------------------------------------
// M4_VPERM : the vector operations whose elements do not stay in their lanes (P2 V3; Plan/P2.md 8.7)
//
// Reductions, slides, vrgather, vcompress, what works on mask registers bit by bit, viota and vid; and the
// division. M4_VSEQ gives it an instruction when all before it are done, and nothing goes on beside it, so there are
// no hazards here: it reads and writes the VRF by the lanes' port for stores and the one for loads, a beat a cycle.
//
//   G   makes the slots, one a cycle: for each beat k first what it needs besides (pre: mask bits, indices, the
//       old vd), then its main ones. P: the slot's read, to M4_VSEQ
//   T   4 cycles later: the beat read (rd) and the bytes enabled of it (en: body, v0). Kept in S, MR (a mask, the
//       divisors, a reduction's scalar) or as indices (ix)
//   B   the crossbar's select for each byte is known. Counts over the mask bits (C) are made here
//   X   the crossbar's output; put together in D, a byte from X, from the one before (Y), or as it was
//   W   D is written (pw_*)
//
//   slides       a beat of vd is made of two beats of vs2 that follow each other, turned by the offset's low bits.
//                A beat a cycle. slide1*: the scalar is an element before vs2's first or after the last one used
//   vrgather     for each beat of indices all beats of vs2 pass by: each byte takes its own when it comes
//   vcompress    an element of vs2 a cycle; the others: 16 mask bits a cycle, viota and vid 4 elements a cycle
//   reductions   64 bits a cycle by U, an adder of 2 cycles: so two sums side by side, put together
//                in the end, then folded, then the scalar
//   division     64 bits at a time, a bit of the quotient a cycle; U makes the operands positive and gives the sign
//---------------------------------------------------------------------------
module M4_VPERM #(
    parameter int VLEN = 256,
    parameter int NL   = 2,
    parameter int AW   = 5 + $clog2(VLEN / (64 * NL)),
    parameter int BB   = 8 * NL,
    parameter int LB   = $clog2(BB),
    parameter int VW   = $clog2(VLEN),
    parameter int KW   = VW - LB
)(
    input  logic             clk,
    input  logic             rst_n,
    input  logic             st,                 // an instruction:
    input  logic [4:0]       i_op,
    input  logic [5:0]       i_fx,               // {log2 of VLMAX in bytes, less 2; the mask operation, 1: vid}
    input  logic [1:0]       i_sew,
    input  logic [4:0]       i_vd,
    input  logic [4:0]       i_vs1,
    input  logic [4:0]       i_vs2,
    input  logic             i_sx,
    input  logic [63:0]      i_x,                // an offset, an index; or over all elements
    input  logic [KW-1:0]    i_kl,               // the last beat; the bytes of it (what counts mask bits: SEW 8's)
    input  logic [BB-1:0]    i_tl,
    input  logic             i_m,                // masked
    output logic             busy,               // (until the cycle after its last pw_v or px_v)
    // a read: rd, en 4 cycles later
    output logic             pr_v,
    output logic [AW-1:0]    pr_a,
    output logic [KW-1:0]    pr_k,
    output logic [1:0]       pr_sew,
    output logic [BB-1:0]    pr_t,
    output logic             pr_m,
    input  logic [8*BB-1:0]  rd,
    input  logic [BB-1:0]    en,
    // a write
    output logic             pw_v,
    output logic [AW-1:0]    pw_a,
    output logic [KW-1:0]    pw_k,
    output logic [1:0]       pw_sew,
    output logic [BB-1:0]    pw_t,
    output logic             pw_m,
    output logic [8*BB-1:0]  pw_d,
    // vcpop.m's, vfirst.m's result
    output logic             px_e,                // ... comes in the next cycle
    output logic [63:0]      px_d
);
    localparam int BW = AW - 5;
    localparam int MW = 8 * BB;
    localparam logic [4:0] WREDU = 5'd8, WRED = 5'd9, SUP = 5'd10, SDN = 5'd11, S1UP = 5'd12, S1DN = 5'd13, GATH = 5'd14, GA16 = 5'd15, COMP = 5'd16, MLOG = 5'd17,
                           SBF = 5'd18, SOF = 5'd19, SIF = 5'd20, IOTA = 5'd21, CPOP = 5'd22, FIRST = 5'd23, DIVU = 5'd24, DIV = 5'd25, REMU = 5'd26, REM = 5'd27;
    typedef logic [KW:0]          k_t;
    typedef logic signed [KW+1:0] j_t;           // a beat of vs2, or one before or after it

    //-----------------------------------------------------------------------
    // the instruction
    //-----------------------------------------------------------------------
    logic [4:0]    op, vd, vs1, vs2;
    logic [2:0]    fn, lv;
    logic [1:0]    sew, ms;                      // ms: of the mask bits' elements (SEW 8 for what makes no elements)
    logic          sx, mk, vid;
    logic [63:0]   x;
    logic [KW-1:0] kl;
    logic [BB-1:0] tl;
    logic          red, wid, sl, up, ga, ga16, co, ml, sb, io, cp, fi, dv;
    logic [2:0]    ph;                           // prepared (2 cycles), it runs
    always_ff @(posedge clk) if (!busy) begin    // (st comes with its last cycle: st is late)
        op <= i_op; {lv, fn} <= i_fx; sew <= i_sew; vd <= i_vd; vs1 <= i_vs1; vs2 <= i_vs2; sx <= i_sx; x <= i_x; kl <= i_kl; tl <= i_tl; mk <= i_m;
        red <= i_op <= WRED; wid <= i_op == WREDU || i_op == WRED;
        sl  <= i_op >= SUP && i_op <= S1DN; up <= i_op == SUP || i_op == S1UP;
        ga  <= i_op == GATH || i_op == GA16; ga16 <= i_op == GA16; co <= i_op == COMP; ml <= i_op == MLOG;
        sb  <= i_op == SBF || i_op == SOF || i_op == SIF; io <= i_op == IOTA; cp <= i_op == CPOP; fi <= i_op == FIRST; dv <= i_op >= DIVU;
        ms  <= (i_op >= SBF && i_op <= SIF) || i_op == CPOP || i_op == FIRST ? 2'd0 : i_sew;
        vid <= i_op == IOTA && i_fx[0];
    end
    // (used before their place below)
    logic [LB-1:0] r_n;                          // (r, a cycle earlier)
    logic [KW:0]   xk;
    logic [BB-1:0] xt;
    logic [1:0]    us;                           // U's SEW
    // the beat's place in its word of a mask register: the word, the first of the word
    function automatic logic [KW-1:0] mw(input logic [KW-1:0] i, input logic [1:0] s);
        return i >> (3 + 3'(s));
    endfunction
    function automatic logic mz(input logic [KW-1:0] i, input logic [1:0] s);
        case (s)
            2'd0:    return (6'(i) & 6'd7)  == 6'd0;
            2'd1:    return (6'(i) & 6'd15) == 6'd0;
            2'd2:    return (6'(i) & 6'd31) == 6'd0;
            default: return i == '0;
        endcase
    endfunction

    // slides: byte b of vd's group is byte b + o of vs2's, o = 16 q + r; slideup: from byte lo on
    // scalar indices; the last beat of VLMAX
    logic [VW:0]   so;                           // the offset in bytes; VLMAX or more: as many as LMUL 8 has
    j_t            q;
    logic [LB-1:0] r;
    logic          two;                          // r is not 0: two beats of vs2 for one
    logic [KW:0]   lo_k;
    logic [BB-1:0] lo_t;                         // slideup: beat lo_k's bytes from the offset on
    logic [KW-1:0] jl, js;                       // the last beat of vs2's group; a scalar index's
    logic          xo;                           // ... is VLMAX or more
    logic [LB-1:0] xe;                           // ... in its beat
    always_ff @(posedge clk) begin
        logic [VW+3:0] b;
        logic [VW+1:0] o;
        logic [VW-1:0] xb;
        b  = (VW+4)'(x[VW-1:0]) << sew;
        so <= (op == S1UP || op == S1DN) ? (VW+1)'(1) << sew : (|x[63:VW] || |b[VW+3:VW]) ? (VW+1)'(1) << VW : {1'b0, b[VW-1:0]};
        o  = up ? -(VW+2)'(so) : (VW+2)'(so);
        q  <= o[VW+1:LB]; r <= o[LB-1:0]; two <= |o[LB-1:0];
        lo_k <= op == SUP ? so[VW:LB] : '0;
        for (int i = 0; i < BB; i++) lo_t[i] <= op != SUP || LB'(i) >= so[LB-1:0];
        for (int i = 0; i < KW; i++) jl[i] <= 4'(lv) + 4'd2 > 4'(LB + i);
        xb = VW'(x[VW-1:0] << sew);
        js <= xb[VW-1:LB]; xe <= x[LB-1:0];
        xo <= |x[63:VW];
        for (int i = 0; i < VW; i++) if (x[i] && 4'(i) + 4'(sew) >= 4'(lv) + 4'd2) xo <= 1'b1;
    end

    //-----------------------------------------------------------------------
    // G, P
    //-----------------------------------------------------------------------
    typedef struct packed {
        logic          v;
        logic          lm, ls, lo, li;           // rd to MR, S, D (the old vd), ix
        logic          mn, fs, ls_k, last;       // a main slot; the beat's first, its last, the last one of all
        logic [KW:0]   k;
        logic [KW+1:0] j;                        // vs2's beat
        logic [LB-1:0] e;                        // ... or the element, the part of the beat
    } tg_t;
    logic          run, pre;
    k_t            k, kn, ke;                    // ke: the last
    localparam int NW = LB > KW ? LB : KW;
    logic [NW-1:0] m, ml_n;                      // the main slot of the beat; its last one
    logic [1:0]    pc, pn;                       // the pre slot; how many
    logic          np;                           // the next beat needs pre slots
    logic          dgo, dwt;                     // division: the next beat's operands may come; wait for that
    tg_t           g;
    logic [AW-1:0] ga_a;
    tg_t           tq [5];                       // tq[0]: P, [4]: T
    function automatic logic [AW-1:0] wd(input logic [4:0] i, input logic [KW-1:0] b);
        return (AW'(i) << BW) | AW'(b);
    endfunction
    function automatic logic need(input logic [KW-1:0] i);
        return ml || (ga && !sx) || (dv && !sx) || (red && i == '0) || ((sb || cp || fi || co || (io && !vid)) && mz(i, ms));
    endfunction
    always_ff @(posedge clk) begin
        ke <= ml ? k_t'(kl >> 3) : k_t'(kl) + k_t'(sl && |r_n);
        pn <= ml ? 2'd1 : sb ? 2'd2 : (ga16 && sew == 2'd0) ? 2'd1 : 2'd0;
        case (1'b1)
            ga:      ml_n <= sx ? '0 : NW'(jl);
            co:      ml_n <= NW'((BB >> sew) - 1);
            io:      ml_n <= NW'(((BB >> sew) + 3) / 4 - 1);
            red:     ml_n <= NW'(wid ? 2 * NL - 1 : NL - 1);
            default: ml_n <= '0;
        endcase
    end
    always_comb begin logic [LB-1:0] t; t = so[LB-1:0]; r_n = up ? -t : t; end
    assign kn = k + 1'b1;
    always_comb begin
        logic bl;
        g = '0; ga_a = wd(vs2, k[KW-1:0]);
        bl = m == ml_n;
        g.v = run && !dwt; g.k = k; g.e = LB'(m); g.j = j_t'(k);
        if (pre) begin
            case (1'b1)
                ga:      begin
                    ga_a = wd(vs1, !ga16 || sew == 2'd1 ? k[KW-1:0] : sew == 2'd0 ? {k[KW-2:0], pc[0]} : sew == 2'd2 ? k[KW-1:0] >> 1 : k[KW-1:0] >> 2);
                    g.li = 1'b1; g.e = LB'(pc);
                end
                co:      begin ga_a = wd(vs1, mw(k[KW-1:0], sew)); g.lm = 1'b1; end
                ml:      begin ga_a = wd(pc[0] ? vs1 : vs2, k[KW-1:0]); g.lm = !pc[0]; g.ls = pc[0]; end
                sb:      begin ga_a = wd(pc[1] ? vd : vs2, mw(k[KW-1:0], 2'd0)); g.lm = pc == 2'd0; g.ls = pc[1]; end
                red:     begin ga_a = wd(vs1, '0); g.lm = 1'b1; end
                dv:      begin ga_a = wd(vs1, k[KW-1:0]); g.lm = 1'b1; end
                default: begin ga_a = wd(vs2, mw(k[KW-1:0], ms)); g.lm = 1'b1; end
            endcase
        end else begin
            g.mn = 1'b1; g.fs = m == '0; g.ls_k = bl; g.last = bl && k == ke;
            g.ls = m == '0 && !sb;
            if (sl) begin g.j = j_t'(k) + q; ga_a = wd(vs2, g.j[KW-1:0]); end
            if (ga) begin g.ls = 1'b1; g.j = j_t'(sx ? js : KW'(m)); ga_a = wd(vs2, sx ? js : KW'(m)); end
            if (ml) begin g.ls = 1'b0; g.lo = 1'b1; ga_a = wd(vd, k[KW-1:0]); end
        end
        np = need(kn[KW-1:0]);
    end
    logic fin;
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin busy <= 1'b0; ph <= '0; run <= 1'b0; pre <= 1'b0; dwt <= 1'b0; for (int i = 0; i <= 4; i++) tq[i].v <= 1'b0; end
        else begin
            busy <= st || (busy && !fin);
            ph   <= {ph[1:0], st};
            tq[0].v <= g.v;
            for (int i = 1; i <= 4; i++) tq[i].v <= tq[i-1].v;
            if (ph[2]) begin run <= 1'b1; pre <= need('0); dwt <= 1'b0; end
            else if (dwt) dwt <= !dgo;
            else if (run) begin
                if (pre) pre <= pc != pn;
                else if (m == ml_n) begin
                    run <= k != ke; pre <= np; dwt <= dv && k != ke;
                end
            end
        end
    always_ff @(posedge clk) begin
        if (ph[2]) begin k <= '0; m <= '0; pc <= '0; end
        else if (run && !dwt) begin
            if (pre) pc <= pc == pn ? 2'd0 : pc + 1'b1;
            else if (m == ml_n) begin m <= '0; k <= kn; end
            else m <= m + 1'b1;
        end
        tq[0].lm <= g.lm; tq[0].ls <= g.ls; tq[0].lo <= g.lo; tq[0].li <= g.li; tq[0].mn <= g.mn; tq[0].fs <= g.fs; tq[0].ls_k <= g.ls_k; tq[0].last <= g.last;
        tq[0].k <= g.k; tq[0].j <= g.j; tq[0].e <= g.e;
        for (int i = 1; i <= 4; i++) begin
            tq[i].lm <= tq[i-1].lm; tq[i].ls <= tq[i-1].ls; tq[i].lo <= tq[i-1].lo; tq[i].li <= tq[i-1].li; tq[i].mn <= tq[i-1].mn;
            tq[i].fs <= tq[i-1].fs; tq[i].ls_k <= tq[i-1].ls_k; tq[i].last <= tq[i-1].last; tq[i].k <= tq[i-1].k; tq[i].j <= tq[i-1].j; tq[i].e <= tq[i-1].e;
        end
        pr_a <= ga_a; pr_t <= k[KW-1:0] == kl ? tl : '1;
    end
    assign pr_v = tq[0].v; assign pr_k = tq[0].k[KW-1:0]; assign pr_sew = ms; assign pr_m = mk && (red || sb || cp || fi || io);

    //-----------------------------------------------------------------------
    // T
    //-----------------------------------------------------------------------
    tg_t           t;
    assign t = tq[4];
    logic [MW-1:0] S, MR;
    logic [BB-1:0] zb, xi;                       // slides: this byte of rd is past VLMAX; is the scalar's
    logic [7:0]    xr [8];                       // x over all elements, by byte
    for (genvar i = 0; i < 8; i++) assign xr[i] = x[8*i +: 8];
    // mask operations: vs2 op vs1, both perhaps inverted
    logic          ia, ib, o_and, o_or;
    logic [MW-1:0] bm;                           // the bits up to vl
    always_ff @(posedge clk) begin
        ia <= fn == 3'd5 || fn == 3'd6; ib <= fn == 3'd0 || fn[2];
        o_and <= fn == 3'd0 || fn == 3'd1 || fn == 3'd6; o_or <= fn == 3'd2 || fn == 3'd4 || fn == 3'd5;
        for (int c = 0; c < 8; c++) begin
            logic [KW+3:0] n;
            n = {tq[3].k, 3'(c)};
            bm[BB*c +: BB] <= n < (KW+4)'(kl) ? '1 : n == (KW+4)'(kl) ? tl : '0;
        end
        for (int i = 0; i < BB; i++) begin
            // the byte's place in the group; the scalar comes before the first (slide1up), or as the last one used
            // (slide1down: its element's place + 1 is the last one of vd's that is written)
            zb[i] <= tq[3].j[KW+1] || tq[3].j[KW] || (tq[3].j[KW-1:0] & ~jl) != '0 || (4'(LB) > 4'(lv) + 4'd2 && (LB'(i) >> (4'(lv) + 4'd2)) != '0);
            xi[i] <= 1'b0;
            if (op == S1UP) xi[i] <= tq[3].j[KW+1];
            if (op == S1DN) xi[i] <= (KW+2)'(tq[3].j) == (KW+2)'(xk) && xt[i];
        end
    end
    // slide1down: the bytes of the element after vd's last one, as vs2's: the body's end, one element on
    always_ff @(posedge clk) begin
        logic [BB-1:0] a;
        a = tl;                                  // (whole elements, from byte 0 on)
        case (sew)
            2'd0:    xt <= {a[BB-2:0], 1'b1} & ~a;
            2'd1:    xt <= {a[BB-3:0], 2'b11} & ~a;
            2'd2:    xt <= {a[BB-5:0], 4'b1111} & ~a;
            default: xt <= (BB'({a, 8'hFF})) & ~a;
        endcase
        xk <= k_t'(kl) + k_t'(tl[BB-1]);
        if (tl[BB-1]) xt <= BB'((16'd1 << (1 << sew)) - 16'd1);
    end
    always_ff @(posedge clk) begin
        if (ph[1] && dv && sx) MR <= {NL{x}};
        else if (t.v && t.lm) MR <= rd ^ {MW{ml && ia}};
        if (t.v && t.ls)
            for (int i = 0; i < BB; i++) S[8*i +: 8] <= xi[i] ? xr[i % 8] : zb[i] && sl ? 8'd0 : rd[8*i +: 8] ^ {8{ml && ib}};
    end
    logic [MW-1:0] mlr;
    assign mlr = (((o_and ? MR & S : o_or ? MR | S : MR ^ S) & bm) | (rd & ~bm));

    // indices, for each byte of vd: vs2's byte (ix), and that it lies past 256 bytes (ixo). An element's low 8 bits and
    // whether one above is set, by SEW; those of 16 bits: all of the beat are of vd's half, or a half, a quarter of it is
    logic [7:0]    ix [BB];
    logic [BB-1:0] ixo;
    always_ff @(posedge clk) begin
        logic [7:0]    v0 [BB], v1 [BB/2], v2 [BB/4], v3 [BB/8];
        logic [BB-1:0] nz, h0;
        logic [BB/2-1:0] h1;
        logic [BB/4-1:0] h2;
        logic [BB/8-1:0] h3;
        for (int i = 0; i < BB; i++) nz[i] = |rd[8*i +: 8];
        for (int e = 0; e < BB; e++) begin
            v0[e] = ga16 ? rd[16*(e % (BB/2)) +: 8] : rd[8*e +: 8]; h0[e] = ga16 & nz[2*(e % (BB/2)) + 1];
        end
        for (int e = 0; e < BB/2; e++) begin v1[e] = rd[16*e +: 8]; h1[e] = nz[2*e + 1]; end
        for (int e = 0; e < BB/4; e++) begin
            v2[e] = !ga16 ? rd[32*e +: 8] : t.k[0] ? rd[16*(BB/4 + e) +: 8] : rd[16*e +: 8];
            h2[e] = !ga16 ? |nz[4*e + 1 +: 3] : t.k[0] ? nz[2*(BB/4 + e) + 1] : nz[2*e + 1];
        end
        for (int e = 0; e < BB/8; e++) begin
            v3[e] = !ga16 ? rd[64*e +: 8] : rd[16*(int'(t.k[1:0])*(BB/8) + e) +: 8];
            h3[e] = !ga16 ? |nz[8*e + 1 +: 7] : nz[2*(int'(t.k[1:0])*(BB/8) + e) + 1];
        end
        for (int i = 0; i < BB; i++)
            if (t.v && t.li && !(ga16 && sew == 2'd0 && t.e[0] != (i >= BB / 2)))
                case (sew)
                    2'd0:    begin ix[i] <= v0[i];                          ixo[i] <= h0[i]; end
                    2'd1:    begin ix[i] <= {v1[i/2][6:0], 1'(i)};          ixo[i] <= h1[i/2] | v1[i/2][7]; end
                    2'd2:    begin ix[i] <= {v2[i/4][5:0], 2'(i)};          ixo[i] <= h2[i/4] | (|v2[i/4][7:6]); end
                    default: begin ix[i] <= {v3[i/8][4:0], 3'(i)};          ixo[i] <= h3[i/8] | (|v3[i/8][7:5]); end
                endcase
    end

    // the bits of a mask for beat k's elements, those enabled
    logic [BB-1:0] C, ce;
    logic [BB-1:0] ck, ek;
    always_comb begin
        logic [BB-1:0] ch;                       // the BB bits of MR that hold them
        ck = '0; ek = '0;
        ch = MR[BB*int'(3'(t.k >> ms)) +: BB];
        case (ms)
            2'd0:    ck = ch;
            2'd1:    ck = BB'(ch[BB/2*int'(t.k[0]) +: BB/2]);
            2'd2:    ck = BB'(ch[BB/4*int'(t.k[1:0]) +: BB/4]);
            default: ck = BB'(ch[BB/8*int'(t.k[2:0]) +: BB/8]);
        endcase
        for (int i = 0; i < BB; i++) if ((i << ms) < BB) ek[i] = en[(i << ms) % BB];
    end

    //-----------------------------------------------------------------------
    // B
    //-----------------------------------------------------------------------
    tg_t           b, c;                         // the slot in B, in X
    logic [LB-1:0] se [BB];
    logic [BB-1:0] hit;
    always_ff @(posedge clk or negedge rst_n) if (!rst_n) begin b.v <= 1'b0; c.v <= 1'b0; end else begin b.v <= t.v && t.mn; c.v <= b.v; end
    always_ff @(posedge clk) begin
        {b.lm, b.ls, b.lo, b.li, b.mn, b.fs, b.ls_k, b.last, b.k, b.j, b.e} <= {t.lm, t.ls, t.lo, t.li, t.mn, t.fs, t.ls_k, t.last, t.k, t.j, t.e};
        {c.lm, c.ls, c.lo, c.li, c.mn, c.fs, c.ls_k, c.last, c.k, c.j, c.e} <= {b.lm, b.ls, b.lo, b.li, b.mn, b.fs, b.ls_k, b.last, b.k, b.j, b.e};
        for (int i = 0; i < BB; i++) C[i] <= vid ? (i << ms) < BB : ck[i] & ek[i];     // (vid: an element's number, whatever the mask)
        ce <= ek;
        for (int i = 0; i < BB; i++) begin
            logic          o;                    // past VLMAX in the first beat
            logic [LB-1:0] w;                    // the byte in the element
            w = LB'(i) & LB'((1 << sew) - 1);
            o = 1'b0;
            for (int j = 2; j < LB; j++) if (ix[i][j] && 4'(j) >= 4'(lv) + 4'd2) o = 1'b1;
            se[i]  <= sl ? LB'(i) + r : co || sx ? LB'((co ? t.e : xe) << sew) | w : ix[i][LB-1:0];
            hit[i] <= sx ? !xo : !ixo[i] && !o && ix[i][LB +: KW] == t.j[KW-1:0];
        end
    end
    // the counts: elements taken so far; the first one is found
    logic [VW:0]   n;
    logic          fd;
    logic [VW-1:0] fp;
    logic [LB:0]   pop, pop_q;
    logic [BB-1:0] lw;                           // no bit set below this one
    logic [LB-1:0] f1;
    logic [3:0]    c4;                           // viota: this slot's 4 elements
    logic          tk;                           // vcompress: this slot's element is taken
    logic [LB-1:0] nl, nm;                       // vd's element in its beat; the beat's last one
    logic [KW-1:0] nk;                           // its beat
    always_comb begin
        pop = '0; lw = '0; f1 = '0;
        for (int i = 0; i < BB / 8; i++) begin
            logic [2:0] p0, p1;
            p0 = (3'(C[8*i]) + 3'(C[8*i + 1])) + (3'(C[8*i + 2]) + 3'(C[8*i + 3]));
            p1 = (3'(C[8*i + 4]) + 3'(C[8*i + 5])) + (3'(C[8*i + 6]) + 3'(C[8*i + 7]));
            pop += (LB+1)'(4'(p0) + 4'(p1));
        end
        for (int i = 0; i < BB; i++) begin logic a; a = 1'b0; for (int j = 0; j < i; j++) a |= C[j]; lw[i] = !a; end
        for (int i = 0; i < BB; i++) if (C[i] && lw[i]) f1 |= LB'(i);
        c4 = '0;
        for (int i = 0; i < (BB + 3) / 4; i++) if (b.e == LB'(i)) c4 |= 4'(C >> (4 * i));
        tk = C[b.e];
        nm = LB'((BB >> sew) - 1);
        nl = n[LB-1:0] & nm;
        nk = KW'(n >> (3'(LB) - 3'(sew)));
    end
    // X's registers besides the crossbar's
    logic [7:0]    v4 [4];
    logic [BB-1:0] sr, sc;                       // vmsbf ...: the bits, those written
    logic [BB-1:0] cx;                           // the byte is taken from X
    logic          cw;                           // vcompress: vd's beat is full
    logic [KW-1:0] cwk;
    logic [LB-1:0] cwn;                          // the elements in it, if it is not
    always_ff @(posedge clk) begin
        logic [VW:0] a;
        a = n;
        pop_q <= pop;
        if (ph[2]) begin n <= '0; fd <= 1'b0; end
        else if (c.v && cp) n <= n + (VW+1)'(pop_q);
        else if (b.v) begin
            if (co) n <= n + (VW+1)'(tk);
            if (io) n <= n + (VW+1)'(3'(c4[0]) + 3'(c4[1]) + 3'(c4[2]) + 3'(c4[3]));
            if (sb || fi) begin fd <= fd || |C; if (!fd) fp <= VW'({b.k[KW-1:0], f1}); end
        end
        v4[0] <= 8'(n); v4[1] <= 8'(n + (VW+1)'(c4[0])); v4[2] <= 8'(n + (VW+1)'(2'(c4[0]) + 2'(c4[1]))); v4[3] <= 8'(n + (VW+1)'(2'(c4[0]) + 2'(c4[1]) + 2'(c4[2])));
        sr <= fd ? '0 : op == SBF ? lw & ~C : op == SIF ? lw : lw & C;
        sc <= ce;
        for (int i = 0; i < BB; i++) cx[i] <= co ? tk && LB'(i >> sew) == nl : hit[i];
        cw  <= co && tk && nl == nm;
        cwk <= nk;
        cwn <= nl + LB'(tk);
    end

    //-----------------------------------------------------------------------
    // X, D
    //-----------------------------------------------------------------------
    logic [MW-1:0] X, Y, D;
    logic [MW-1:0] O;                            // what does not come from the crossbar
    logic [BB-1:0] oe;                           // ... goes to these bytes of D
    logic          sw;                           // the instruction's results come through O
    logic [BB-1:0] hi;                           // slides: the byte comes from the later beat
    logic [63:0]   ur;                           // U's result
    logic          u_w;                          // it goes to D: part u_h (all of them: a reduction's)
    logic          u_l;                          // ... and D is written
    logic [LB-1:0] u_h;
    logic [KW-1:0] dk;
    always_ff @(posedge clk) begin
        logic [BB-1:0] sv;                       // vmsbf ...: the beat's bits, the old ones where nothing is written
        sv = S[BB*int'(c.k[2:0]) +: BB];
        sv = (sr & sc) | (sv & ~sc);
        sw <= !(sl || ga || co);
        for (int i = 0; i < BB; i++) hi[i] <= !sl || !two || {1'b0, LB'(i)} + {1'b0, r} >= (LB+1)'(BB);
        for (int i = 0; i < BB; i++) X[8*i +: 8] <= S[8*se[i] +: 8];
        Y <= X;
        for (int i = 0; i < BB; i++) begin
            logic [7:0] v;
            v = (i & ((1 << sew) - 1)) == 0 ? v4[(i >> sew) % 4] : 8'd0;
            O[8*i +: 8] <= ml ? mlr[8*i +: 8] : red || dv ? ur[8*(i % 8) +: 8] : io ? v : sv[8*(i % (BB/8)) +: 8];
            oe[i] <= (ml && t.v && t.lo) || (u_w && (red || u_h == LB'(i / 8))) ||
                     (c.v && io && LB'(i >> (3'd2 + 3'(sew))) == c.e) || (c.v && sb && c.k[2:0] == 3'(i / (BB/8)));
            // (vrgather: 0 first, then what is found)
            if (sw ? oe[i] : c.v && (sl || cx[i] || (ga && c.fs)))
                D[8*i +: 8] <= sw ? O[8*i +: 8] : !sl && !cx[i] ? 8'd0 : hi[i] ? X[8*i +: 8] : Y[8*i +: 8];
        end
    end

    //-----------------------------------------------------------------------
    // W
    //-----------------------------------------------------------------------
    logic          w_v, w_l;                     // D will be written; the instruction's last cycle
    logic [KW-1:0] w_k;
    logic [BB-1:0] w_t;
    always_comb begin
        k_t s;
        s   = c.k - k_t'(two);
        w_v = 1'b0; w_l = c.v && c.last; w_k = c.k[KW-1:0]; w_t = '1;
        case (1'b1)
            sl:      begin
                w_v = c.v && !(two && c.k == '0); w_k = s[KW-1:0];
                w_t = (w_k == kl ? tl : '1) & (s > lo_k ? '1 : s == lo_k ? lo_t : '0);
            end
            ga, io:  begin w_v = c.v && c.ls_k; w_t = w_k == kl ? tl : '1; end
            co:      begin
                w_v = c.v && (cw || (c.last && cwn != '0)); w_k = cwk;
                for (int i = 0; i < BB; i++) w_t[i] = cw || LB'(i >> sew) < cwn;
            end
            ml:      begin w_v = t.v && t.mn; w_l = w_v && t.last; w_k = t.k[KW-1:0]; end
            sb:      begin
                w_v = c.v && (&c.k[2:0] || c.last); w_k = c.k[KW-1:0] >> 3;
                for (int i = 0; i < BB; i++) w_t[i] = 3'(i / (BB/8)) <= c.k[2:0];
            end
            red:     begin w_v = u_l; w_l = u_l; w_k = '0; for (int i = 0; i < BB; i++) w_t[i] = i < (1 << us); end
            dv:      begin w_v = u_l; w_l = u_l && dk == kl; w_k = dk; w_t = dk == kl ? tl : '1; end
            default: ;
        endcase
    end
    logic          q_v, q_l;                     // ... through O: a cycle later
    logic [KW-1:0] q_k;
    logic [BB-1:0] q_t;
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin pw_v <= 1'b0; fin <= 1'b0; q_v <= 1'b0; q_l <= 1'b0; end
        else begin
            q_v  <= w_v && sw; q_l <= w_l && sw;
            pw_v <= sw ? q_v : w_v; fin <= sw ? q_l : w_l;
        end
    always_ff @(posedge clk) begin
        q_k <= w_k; q_t <= w_t;
        pw_a <= wd(vd, sw ? q_k : w_k); pw_k <= sw ? q_k : w_k; pw_t <= sw ? q_t : w_t;
        px_d <= cp ? 64'(n) : fd ? 64'(fp) : '1;
    end
    assign px_e = q_l && (cp || fi);
    assign pw_d = D; assign pw_sew = sew; assign pw_m = mk && (sl || ga || io || dv);

    //-----------------------------------------------------------------------
    // U: 64 bits in 2 cycles; its operands
    //-----------------------------------------------------------------------
    function automatic logic ebot(input int i, input logic [1:0] s);
        return (i & ((1 << s) - 1)) == 0;
    endfunction
    function automatic logic etop(input int i, input logic [1:0] s);
        return ((i + 1) & ((1 << s) - 1)) == 0;
    endfunction
    // a + b by elements, with a carry in for each: the carry between two bytes goes on through a bit of its own, or a new
    // one begins there. {the carry out of byte 7, byte 7, the carry into it, byte 6 ...}
    function automatic logic [72:0] sadd(input logic [63:0] a, input logic [63:0] y, input logic [7:0] ci, input logic [1:0] s);
        logic [72:0] p, z;
        p = '0; z = '0;
        for (int i = 0; i < 8; i++) begin
            p[9*i] = ebot(i, s) ? ci[i] : 1'b1; z[9*i] = ebot(i, s) & ci[i];
            p[9*i + 1 +: 8] = a[8*i +: 8]; z[9*i + 1 +: 8] = y[8*i +: 8];
        end
        return p + z;
    endfunction
    // what the element's top byte has, over the element
    function automatic logic [7:0] ov(input logic [7:0] a, input logic [1:0] s);
        case (s)
            2'd0:    return a;
            2'd1:    return {{2{a[7]}}, {2{a[5]}}, {2{a[3]}}, {2{a[1]}}};
            2'd2:    return {{4{a[7]}}, {4{a[3]}}};
            default: return {8{a[7]}};
        endcase
    endfunction
    function automatic logic [7:0] tops(input logic [63:0] a);
        for (int i = 0; i < 8; i++) tops[i] = a[8*i + 7];
    endfunction

    logic          r_mm, r_max, r_sg;
    logic [2:0]    r_f;                          // 0: the sum, 1: a (min, max), 2: and, 3: or, 4: xor
    logic [63:0]   id;                           // the operation's neutral element
    always_ff @(posedge clk) begin
        us <= sew + 2'(wid);
        r_f <= !red ? 3'd0 : op[4:2] == 3'b001 ? 3'd1 : op[4:2] == 3'b000 && op[1:0] != 2'd0 ? 3'd1 + 3'(op[1:0]) : 3'd0;
        r_mm <= red && op[4:2] == 3'b001; r_max <= op[1]; r_sg <= op[0];
        for (int i = 0; i < 8; i++)
            id[8*i +: 8] <= op == 5'd1 || op == 5'd4 ? 8'hFF : op == 5'd5 ? {!etop(i, sew), 7'h7F} : op == 5'd7 ? {etop(i, sew), 7'd0} : 8'd0;
    end
    // H: the 64 bits that go in: a part of S (for a widening sum half of it, extended), of MR, a quotient, a remainder
    logic [63:0]   H, a1, b1;
    logic [7:0]    he, hs, ci;
    logic [BB-1:0] en_b;
    logic          h_v, h_f0, h_f1, h_l, u1_l, u2_l;     // a reduction's: there is one, the first, the second, the last; in U's stages
    logic          f1_v, f2_v;                           // a fold in U's stages
    logic [2:0]    fo;                                   // ... what comes next: 1: 32 bits down, 2: 16, 3: 8, 4: the scalar, 5: done
    logic [1:0]    dh;                                   // the part divided
    logic [7:0]    ds;                                   // cycles since the first dividend went to H
    logic          dr;                                   // ... it runs
    logic          dp;                                   // a beat waits
    logic          dq1;                                  // ... U's result of the part du, beat dk, is there
    logic [1:0]    du;
    logic          d_h1, d_h2, d_p0;                     // H gets a dividend, a divisor, a quotient (remainder)
    logic          d_p1;                                 // ... holds a result
    logic [63:0]   DQ, DR, DV;
    logic          sgd, rem;
    logic [7:0]    n1 [2], n2 [2], nr, nr1, vz, vzo;     // the parts' dividend, divisor are negative; the result will be; the divisor's bytes, elements are 0
    logic [KW-1:0] pk;
    always_ff @(posedge clk) begin
        logic [63:0] p, w;
        logic [31:0] s;
        logic [7:0]  y;
        logic [3:0]  z;
        logic [LB-1:0] h;                        // the part
        h = !red ? LB'(dh) : wid ? b.e >> 1 : b.e;
        p = d_h2 ? MR[64*(int'(h) % NL) +: 64] : S[64*(int'(h) % NL) +: 64];
        y = en_b[8*(int'(h) % NL) +: 8];
        s = b.e[0] ? p[63:32] : p[31:0]; z = b.e[0] ? y[7:4] : y[3:0];
        case (sew)
            2'd0:    for (int i = 0; i < 4; i++) w[16*i +: 16] = {{8{s[8*i + 7] & op[0]}}, s[8*i +: 8]};
            2'd1:    for (int i = 0; i < 2; i++) w[32*i +: 32] = {{16{s[16*i + 15] & op[0]}}, s[16*i +: 16]};
            default: w = {{32{s[31] & op[0]}}, s};
        endcase
        if (wid)
            case (sew)
                2'd0:    for (int i = 0; i < 4; i++) y[2*i +: 2] = {2{z[i]}};
                2'd1:    y = {{4{z[2]}}, {4{z[0]}}};
                default: y = {8{z[0]}};
            endcase
        H  <= d_p0 ? (rem ? DR : DQ) : wid ? w : p;
        he <= y;
        en_b <= en;
        h_f0 <= b.fs && b.k == '0; h_f1 <= h_f0; h_l <= b.last;
    end
    always_comb begin
        hs = ov(tops(H), us) & {8{sgd}};
        if (d_p1) hs = nr;
    end
    logic [63:0] up_r;                           // U's result a cycle before
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin h_v <= 1'b0; u1_l <= 1'b0; u2_l <= 1'b0; f1_v <= 1'b0; f2_v <= 1'b0; end
        else begin
            h_v  <= b.v && red;
            u1_l <= h_v && h_l; u2_l <= u1_l;
            f1_v <= u2_l || (f2_v && fo != 3'd5); f2_v <= f1_v;
        end
    always_ff @(posedge clk) begin
        logic [63:0] y;
        up_r <= ur;
        if (u2_l) fo <= us == 2'd3 ? 3'd4 : 3'd1;
        else if (f2_v) fo <= fo == 3'd4 ? 3'd5 : (fo == 3'd1 && us == 2'd2) || (fo == 3'd2 && us == 2'd1) || fo == 3'd3 ? 3'd4 : fo + 1'b1;
        ci <= {8{r_mm}};
        if (red) begin
            a1 <= (u2_l || f2_v || (h_v && !h_f0 && !h_f1)) ? ur : id;
            for (int i = 0; i < 8; i++) y[8*i +: 8] = h_v && he[i] ? H[8*i +: 8] : id[8*i +: 8];
            if (u2_l) y = up_r;
            if (f2_v) case (fo)
                3'd1:    y = {32'd0, ur[63:32]};
                3'd2:    y = {48'd0, ur[31:16]};
                3'd3:    y = {56'd0, ur[15:8]};
                default: y = MR[63:0];
            endcase
            b1 <= y ^ {64{r_mm}};                // (min, max: a - b)
        end else begin
            a1 <= '0;
            for (int i = 0; i < 8; i++) b1[8*i +: 8] <= H[8*i +: 8] ^ {8{hs[i]}};
            ci <= hs;
        end
    end
    logic [63:0]   a2, b2, z2;
    logic [7:0]    g2;                           // by the element's top byte: a >= b
    always_ff @(posedge clk) begin
        logic [72:0] z;
        z = sadd(a1, b1, ci, us);
        for (int i = 0; i < 8; i++) begin
            z2[8*i +: 8] <= z[9*i + 1 +: 8];
            case (r_f[1:0])
                2'd2:    a2[8*i +: 8] <= a1[8*i +: 8] & b1[8*i +: 8];
                2'd3:    a2[8*i +: 8] <= a1[8*i +: 8] | b1[8*i +: 8];
                2'd0:    a2[8*i +: 8] <= a1[8*i +: 8] ^ b1[8*i +: 8];
                default: a2[8*i +: 8] <= a1[8*i +: 8];
            endcase
            // (the carry out of byte i: into the bit after it, where a new one begins)
            g2[i] <= (r_sg && a1[8*i + 7] == b1[8*i + 7]) ? !a1[8*i + 7] : z[9*i + 9];
        end
        b2 <= ~b1;                               // (used by min, max only)
    end
    always_comb begin
        logic [7:0] s;
        s = ov(g2 ^ {8{r_max}}, us) & {8{r_mm}};
        for (int i = 0; i < 8; i++) ur[8*i +: 8] = s[i] ? b2[8*i +: 8] : r_f == 3'd0 ? z2[8*i +: 8] : a2[8*i +: 8];
    end
    assign u_w = red ? f2_v && fo == 3'd5 : dq1;
    assign u_l = red ? u_w : dq1 && du == 2'(NL - 1);
    assign u_h = LB'(du);

    //-----------------------------------------------------------------------
    // the division: a bit of the quotient in 2 cycles, D (the add's operands) and E (what the sum says); two parts of the
    // beat turn by turn, so 64 bits a cycle in a round of 8 + 2 * SEW cycles; the parts of a beat in rounds of 2
    //   ds   0, 1        H: the dividends of both parts            (their signs are off in ur 3 cycles later)
    //        2, 3        the divisors: in ur in 5, 6; D holds the first part in even cycles from 6 on
    //        6 + 2 SEW   H: the first part's result; 3 cycles later in ur with its sign
    //-----------------------------------------------------------------------
    logic [63:0]   EQ, EV, ES, rs, rx, qs;
    logic [71:0]   EZ;                           // by byte: the carry out, the difference
    logic [7:0]    et, dc;                       // the remainder's bit above the element; the divisor goes in, by element
    logic          rnd;                          // which 2 parts
    logic [3:0]    uh;                           // SEW, one-hot
    always_ff @(posedge clk) uh <= 4'd1 << us;
    logic [7:0]    de;                           // the last ds of a round
    logic [2:0]    dq_p, dq_h;                   // it is in U's stages; which part
    logic [KW-1:0] dk0;
    logic          du_r;
    logic          rl;                           // the last round of the beat
    assign dh   = {rnd, ds[0]};
    assign d_h1 = dr && ds[7:1] == '0; assign d_h2 = dr && ds[7:1] == 7'd1;
    assign rl   = NL <= 2 || rnd;
    always_comb begin
        rs = DR << 1; qs = EQ << 1;
        // (at an element's lowest bit the dividend's top one)
        rs[0]  = (DQ[7]  & uh[0]) | (DQ[15] & uh[1]) | (DQ[31] & uh[2]) | (DQ[63] & uh[3]);
        rs[8]  = uh[0] ? DQ[15] : DR[7];
        rs[16] = (DQ[23] & uh[0]) | (DQ[31] & uh[1]) | (DR[15] & (uh[2] | uh[3]));
        rs[24] = uh[0] ? DQ[31] : DR[23];
        rs[32] = (DQ[39] & uh[0]) | (DQ[47] & uh[1]) | (DQ[63] & uh[2]) | (DR[31] & uh[3]);
        rs[40] = uh[0] ? DQ[47] : DR[39];
        rs[48] = (DQ[55] & uh[0]) | (DQ[63] & uh[1]) | (DR[47] & (uh[2] | uh[3]));
        rs[56] = uh[0] ? DQ[63] : DR[55];
        for (int i = 0; i < 8; i++) dc[i] = EZ[9*i + 8] | et[i];
        dc = ov(dc, us);
        for (int i = 0; i < 8; i++) begin
            rx[8*i +: 8] = dc[i] ? EZ[9*i +: 8] : ES[8*i +: 8];
            if (ebot(i, us)) qs[8*i] = dc[i];
        end
    end
    assign dgo = dv && dr && ds == 8'd3 && rl;
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin dr <= 1'b0; dp <= 1'b0; d_p0 <= 1'b0; d_p1 <= 1'b0; dq_p <= '0; end
        else begin
            if (b.v && dv) dp <= 1'b1;
            else if (dp && (!dr || (ds == de && rl))) dp <= 1'b0;
            if (!dr) dr <= dp; else if (ds == de && rl) dr <= dp;
            d_p0 <= dr && ds >= de - 8'd2 && ds != de;                          // (the next two: 6, 7 + 2 SEW)
            d_p1 <= d_p0; dq_p <= {dq_p[1:0], d_p0 && (NL > 1 || !ds[0])};
        end
    assign dq1 = dq_p[2];
    always_ff @(posedge clk) begin
        logic [72:0] z;
        sgd <= op[0] && dv; rem <= op[1];
        de  <= 8'd7 + (8'd16 << us);
        if (!dr) begin ds <= '0; rnd <= 1'b0; if (dp) dk0 <= pk; end
        else if (ds == de) begin ds <= '0; rnd <= !rl; if (rl) dk0 <= pk; end
        else ds <= ds + 1'b1;
        if (b.v) pk <= b.k[KW-1:0];
        if (ds == 8'd1 || ds == 8'd2) n1[!ds[0]] <= hs;
        if (ds == 8'd3 || ds == 8'd4) n2[!ds[0]] <= hs;
        // D
        DQ <= ds == 8'd3 || ds == 8'd4 ? ur : ds == 8'd5 || ds == 8'd6 ? EQ : qs;
        DR <= ds >= 8'd3 && ds <= 8'd6 ? '0 : rx;
        DV <= ds == 8'd5 || ds == 8'd6 ? ur : EV;
        // E
        z  = sadd(rs, ~DV, 8'hFF, us);
        for (int i = 0; i < 8; i++) EZ[9*i +: 9] <= z[9*i + 1 +: 9];
        ES <= rs; EQ <= DQ; EV <= DV; et <= tops(DR);
        // the sign, of the part that was in D 3 cycles before
        for (int i = 0; i < 8; i++) vz[i] <= DV[8*i +: 8] == 8'd0;
        nr1 <= rem ? n1[!ds[0]] : (n1[!ds[0]] ^ n2[!ds[0]]) & ~vzo;
        nr  <= nr1;
        dq_h <= {dq_h[1:0], ds[0]};
        if (d_p0) begin du_r <= rnd; dk <= dk0; end
    end
    assign du = {du_r, dq_h[2]};
    always_comb
        case (us)
            2'd0:    vzo = vz;
            2'd1:    for (int i = 0; i < 4; i++) vzo[2*i +: 2] = {2{&vz[2*i +: 2]}};
            2'd2:    for (int i = 0; i < 2; i++) vzo[4*i +: 4] = {4{&vz[4*i +: 4]}};
            default: vzo = {8{&vz}};
        endcase
endmodule : M4_VPERM
