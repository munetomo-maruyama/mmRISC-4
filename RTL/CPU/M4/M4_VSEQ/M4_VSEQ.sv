`timescale 1ns/1ps
//---------------------------------------------------------------------------
// M4_VSEQ : the vector unit's sequencer (P2 V1.2; Plan/P2.md 2.1, 8.2)
//
// Takes the instructions in program order, each with its own vl, SEW and scalar operand, and
// gives the NL lanes (M4_VLANE) a beat of 8 * NL bytes in a cycle, the same µop to all lanes.
// Nothing after it waits: a beat goes only when M4_VLANE's rules (at its head) hold.
//
//   F   2 instructions waiting, with what the beats need worked out before (first and last
//       beat, the bytes of these two)
//   S   the instruction being cut into beats; the hazards against the beats of the last 5
//       cycles (h). No gap between instructions
//   E   the elements enabled and the mask's bits, from the copy of v0 held here
//   O   the lanes' inputs, a register for each lane. A beat in S at s is at the lane at s + 2,
//       and the ALU's result at w_* at s + 6, the multiplier's at s + 9
//
//   v0's copy (vm0): written from the lanes' results. A beat that uses the mask waits until the
//   writes to v0 before it are in the copy (c0).
//   Compares write a bit an element: the bits are gathered here (cb, for up to 64 * NL elements,
//   a word of a mask register), those of enabled elements known since E (ca). Two µops of the
//   ALU bring them into vd: vd &= ~ca right after the beats, vd |= cb & ca when the bits are
//   there, 6 cycles after the last beat. So bits of elements not enabled keep their values. More
//   than 64 * NL elements: again for the next word. The next instruction waits for the second.
//   vmv.x.s (in_xs): vs2's element 0, sign extended, at r_*, in order.
//
// The front end (M4_VFE) has checked everything: registers aligned to LMUL, SEW, vl <= VLMAX.
// LMUL is not needed here: the number of beats comes from vl.
//---------------------------------------------------------------------------
module M4_VSEQ #(
    parameter int VLEN = 256,
    parameter int NL   = 2,                              // the lanes
    parameter int AW   = 5 + $clog2(VLEN / (64 * NL))    // a lane's words: {register, beat}
)(
    input  logic          clk,
    input  logic          rst_n,

    input  logic          in_v,
    output logic          in_rdy,
    input  logic [5:0]    in_op,              // M4_VLANE's
    input  logic [1:0]    in_sew,
    input  logic [4:0]    in_vd,
    input  logic [4:0]    in_vs1,
    input  logic [4:0]    in_vs2,
    input  logic          in_sx,              // op1 is in_x (its low SEW bits)
    input  logic [63:0]   in_x,
    input  logic [$clog2(VLEN):0]   in_vl,
    input  logic [$clog2(VLEN)-1:0] in_vst,   // vstart
    input  logic          in_vm,              // 1: not masked
    input  logic          in_mad,             // MACC, NMSAC: vd * op1 + vs2 (vmadd, vnmsub)
    input  logic          in_xs,              // vmv.x.s (with MERGE)
    output logic          idle,               // nothing here nor in the lanes

    output logic          r_v,                // vmv.x.s's result
    output logic [63:0]   r_d,

    // the lanes (their registers, one of each for each lane, must not be merged: keep)
    (* keep = "true" *) output logic          o_v   [NL],
    (* keep = "true" *) output logic [5:0]    o_op  [NL],
    (* keep = "true" *) output logic [1:0]    o_sew [NL],
    (* keep = "true" *) output logic [AW-1:0] o_vd  [NL],
    (* keep = "true" *) output logic [AW-1:0] o_vs1 [NL],
    (* keep = "true" *) output logic [AW-1:0] o_vs2 [NL],
    (* keep = "true" *) output logic [AW-1:0] o_vs3 [NL],
    (* keep = "true" *) output logic          o_ac  [NL],
    (* keep = "true" *) output logic          o_sx  [NL],
    (* keep = "true" *) output logic [63:0]   o_x   [NL],
    (* keep = "true" *) output logic [7:0]    o_en  [NL],
    (* keep = "true" *) output logic [7:0]    o_m   [NL],
    (* keep = "true" *) output logic [3:0]    o_t   [NL],
    input  logic          w_v,                // (lane 0's: all lanes' are the same)
    input  logic [AW-1:0] w_vd,
    input  logic [3:0]    w_t,
    input  logic [7:0]    w_be  [NL],
    input  logic [63:0]   w_d   [NL],
    input  logic [7:0]    w_c   [NL]
);
    localparam int BB = 8 * NL;               // bytes a beat
    localparam int LB = $clog2(BB);
    localparam int VW = $clog2(VLEN);         // vl <= VLEN (SEW 8, LMUL 8); as many bytes a group
    localparam int KW = VW - LB;              // the beats of a group of 8 registers
    localparam int BW = AW - 5;               // the beats of a register
    localparam int MW = 64 * NL;              // a word of a mask register
    localparam logic [5:0] AND = 6'd3, OR = 6'd4, MERGE = 6'd13, ADC = 6'd14, SBC = 6'd15, MUL = 6'd16, CADC = 6'd40, CSBC = 6'd41;

    typedef struct packed {
        logic [5:0]    op;
        logic [1:0]    sew;
        logic [4:0]    vd, vs1, vs2, vs3;     // vd * op1 + vs2: turned already
        logic          ac, sx, xs;
        logic [63:0]   x;                     // over all elements
        logic [KW-1:0] k0, kl;                // the first beat, the last
        logic [BB-1:0] tf, tl;                // their bytes in the body
        logic          u1, u2, u3;            // registers read
        logic          wr, mul, cmp;
        logic          m0;                    // v0 is used:
        logic          men, mm, m1;           //   as the mask; as op1's choice or the carry; all ones instead
    } ins_t;

    //-----------------------------------------------------------------------
    // F
    //-----------------------------------------------------------------------
    ins_t d;
    always_comb begin
        logic [VW:0]   evl, el1;
        logic [VW-1:0] est;
        logic          none, km;
        d     = '0;
        evl   = (VW+1)'(in_vl << in_sew);
        el1   = evl - 1'b1;
        est   = VW'(in_vst << in_sew);
        none  = in_xs || {1'b0, in_vst} >= in_vl;     // one beat that writes nothing
        km    = in_op == MERGE || in_op == ADC || in_op == SBC || in_op == CADC || in_op == CSBC;
        d.op  = in_op; d.sew = in_sew; d.vd = in_vd; d.vs1 = in_vs1;
        d.mul = in_op[4]; d.cmp = in_op[5];
        d.vs2 = (in_mad && in_op[4]) ? in_vd : in_vs2;
        d.vs3 = (in_mad && in_op[4]) ? in_vs2 : in_vd;
        d.ac  = !in_mad;
        d.sx  = in_sx; d.xs = in_xs;
        case (in_sew)
            2'd0:    d.x = {8{in_x[7:0]}};
            2'd1:    d.x = {4{in_x[15:0]}};
            2'd2:    d.x = {2{in_x[31:0]}};
            default: d.x = in_x;
        endcase
        d.k0  = none ? '0 : est[VW-1:LB];
        d.kl  = none ? '0 : el1[VW-1:LB];
        for (int b = 0; b < BB; b++) begin
            d.tf[b] = LB'(b) >= est[LB-1:0];
            d.tl[b] = !none && LB'(b) <= el1[LB-1:0];
        end
        d.wr  = !in_op[5] && !in_xs;
        d.m0  = !in_vm;
        d.men = !in_vm && !km;
        d.mm  = !in_vm && km;
        d.m1  = in_vm && in_op == MERGE && !in_xs;
        d.u1  = !in_sx && !in_xs;
        d.u2  = !d.m1;
        d.u3  = in_op[4] && in_op != MUL && in_mad;   // (as vd it needs no wait)
    end
    ins_t       f [2];
    logic [1:0] fn;                           // how many
    logic       pop;
    assign in_rdy = fn != 2'd2;
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) fn <= 2'd0;
        else        fn <= fn + 2'(in_v && in_rdy) - 2'(pop);
    end
    always_ff @(posedge clk) begin
        if (pop || fn == 2'd0) f[0] <= (fn == 2'd2) ? f[1] : d;
        if (fn == 2'd1 && !pop) f[1] <= d;
    end

    //-----------------------------------------------------------------------
    // S
    //-----------------------------------------------------------------------
    typedef enum logic [1:0] {P_BEAT, P_AND, P_OR} ph_t;
    logic          c_v;
    ins_t          c;
    ph_t           ph;
    logic [KW-1:0] k;
    logic          kend, gend, gbeg;          // the last beat; the last (first) of a word of the mask
    logic [AW-1:0] a1, a2, a3, ad, am;        // the words
    logic          u1, u2, u3, wr, mul;
    logic          go, hz;
    logic [2:0]    cw;                        // cycles until the compare's bits are here
    logic [3:0]    c0;                        // ... until vm0 is up to date
    typedef struct packed { logic v, mul; logic [AW-1:0] a; } h_t;
    h_t            h [6];                     // h[i]: the beat given i cycles ago

    function automatic logic [AW-1:0] wd(input logic [4:0] r, input logic [KW-1:0] i);
        return (AW'(r) << BW) | AW'(i);      // (registers are aligned to LMUL)
    endfunction
    // the word of a mask register that beat i's elements belong to
    function automatic logic [KW-1:0] mw(input logic [KW-1:0] i, input logic [1:0] s);
        return i >> (3 + 3'(s));
    endfunction
    // beat i's place in that word: its first element / the elements of a beat
    function automatic logic [5:0] mi(input logic [KW-1:0] i, input logic [1:0] s);
        case (s)
            2'd0:    return 6'(i) & 6'd7;
            2'd1:    return 6'(i) & 6'd15;
            2'd2:    return 6'(i) & 6'd31;
            default: return 6'(i);
        endcase
    endfunction
    always_comb begin
        kend = k == c.kl;
        case (c.sew)
            2'd0:    gend = kend || (&k[2:0]);
            2'd1:    gend = kend || (&(6'(k) | 6'h30));
            2'd2:    gend = kend || (&(6'(k) | 6'h20));
            default: gend = kend;
        endcase
        gbeg = k == c.k0 || mi(k, c.sew) == 6'd0;
        am = wd(c.vd, mw(k, c.sew));
        a1 = wd(c.vs1, k);
        a2 = ph == P_BEAT ? wd(c.vs2, k) : am;
        a3 = wd(c.vs3, k);
        ad = ph == P_BEAT ? wd(c.vd, k) : am;
        u1 = ph == P_BEAT && c.u1;
        u2 = ph != P_BEAT || c.u2;
        u3 = ph == P_BEAT && c.u3;
        wr = ph != P_BEAT || c.wr;
        mul = c.mul;                          // (a compare is none)
        hz = 1'b0;
        for (int i = 1; i <= 5; i++)
            if (h[i].v && ((u1 && h[i].a == a1) || (u2 && h[i].a == a2) || (u3 && h[i].a == a3)) &&
                (h[i].mul ? (i <= 4 || mul) : (i <= 1 || (i <= 2 && mul)))) hz = 1'b1;
        if (!mul && h[3].v && h[3].mul) hz = 1'b1;                                         // W at the same time
        for (int i = 1; i <= 3; i++) if (!mul && wr && h[i].v && h[i].mul && h[i].a == ad) hz = 1'b1;
        if (c.m0 && ph == P_BEAT && c0 != 4'd0) hz = 1'b1;
        if (ph == P_OR && (cw != 3'd0 || (c.vd == 5'd0 && c0 != 4'd0))) hz = 1'b1;
        go  = c_v && !hz;
        pop = fn != 2'd0 && (!c_v || (go && kend && (!c.cmp || ph == P_OR)));
    end
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            c_v <= 1'b0; ph <= P_BEAT; cw <= '0; c0 <= '0;
            for (int i = 1; i <= 5; i++) begin h[i].v <= 1'b0; h[i].mul <= 1'b0; end
        end
        else begin
            if (pop) c_v <= 1'b1;
            else if (go && kend && (!c.cmp || ph == P_OR)) c_v <= 1'b0;
            if (go && c.cmp)
                case (ph)
                    P_BEAT:  if (gend) ph <= P_AND;
                    P_AND:   ph <= P_OR;
                    default: ph <= P_BEAT;
                endcase
            if (go && ph == P_BEAT) cw <= 3'd5; else if (cw != 3'd0) cw <= cw - 1'b1;
            if (go && ph == P_BEAT && c.wr && ad[AW-1:BW] == 5'd0 && (mul || c0 <= 4'd6)) c0 <= mul ? 4'd8 : 4'd5;
            else if (c0 != 4'd0) c0 <= c0 - 1'b1;
            h[1].v <= go && wr; h[1].mul <= mul;
            for (int i = 2; i <= 5; i++) begin h[i].v <= h[i-1].v; h[i].mul <= h[i-1].mul; end
        end
    end
    always_ff @(posedge clk) begin
        if (pop) begin c <= f[0]; k <= f[0].k0; end
        else if (go && (c.cmp ? ph == P_OR : 1'b1)) k <= k + 1'b1;
        else if (go && ph == P_BEAT && !gend) k <= k + 1'b1;
        h[1].a <= ad;
        for (int i = 2; i <= 5; i++) h[i].a <= h[i-1].a;
    end
    assign h[0] = '0;

    //-----------------------------------------------------------------------
    // E
    //-----------------------------------------------------------------------
    logic          e_v, e_ac, e_sx, e_xs, e_men, e_mm, e_m1, e_cmp, e_gb, e_and, e_or, e_v0;
    logic [5:0]    e_op;
    logic [1:0]    e_sew;
    logic [AW-1:0] e_d, e_1, e_2, e_3;
    logic [63:0]   e_x;
    logic [KW-1:0] e_k;
    logic [BB-1:0] e_t;                       // the bytes in the body
    always_ff @(posedge clk or negedge rst_n) if (!rst_n) e_v <= 1'b0; else e_v <= go;
    always_ff @(posedge clk) begin
        e_and <= ph == P_AND; e_or <= ph == P_OR; e_v0 <= c.vd == 5'd0;
        e_op  <= ph == P_AND ? AND : ph == P_OR ? OR : c.op;
        e_sew <= c.sew;
        e_d <= ad; e_1 <= a1; e_2 <= a2; e_3 <= a3; e_x <= c.x; e_k <= k;
        e_ac <= c.ac; e_sx <= c.sx || ph != P_BEAT; e_xs <= c.xs;
        e_men <= c.men; e_mm <= c.mm; e_m1 <= c.m1;
        e_cmp <= c.cmp && ph == P_BEAT; e_gb <= gbeg;
        e_t  <= (k == c.k0 ? c.tf : '1) & (kend ? c.tl : '1);
    end
    logic [VLEN-1:0] vm0;                     // v0
    logic [MW-1:0]   cb, ca;                  // the compare's bits; the elements enabled
    logic [BB-1:0]   mb, en, m;               // by element of the beat
    always_comb begin
        logic [VLEN-1:0] t;
        t = '0;
        case (e_sew)                          // the beat's bits of v0
            2'd0:    for (int i = 0; i < 2**KW; i++) if (e_k == KW'(i)) t[BB-1:0] |= vm0[BB*i +: BB];
            2'd1:    for (int i = 0; i < 2**KW; i++) if (e_k == KW'(i)) t[BB-1:0] |= BB'(vm0[BB/2*i +: BB/2]);
            2'd2:    for (int i = 0; i < 2**KW; i++) if (e_k == KW'(i)) t[BB-1:0] |= BB'(vm0[BB/4*i +: BB/4]);
            default: for (int i = 0; i < 2**KW; i++) if (e_k == KW'(i)) t[BB-1:0] |= BB'(vm0[BB/8*i +: BB/8]);
        endcase
        mb = t[BB-1:0];
        en = '0;
        for (int i = 0; i < BB; i++) if ((i << e_sew) < BB) en[i] = e_t[(i << e_sew) % BB] && (!e_men || mb[i]);
        m  = e_m1 ? '1 : e_mm ? mb : '0;
    end
    always_ff @(posedge clk) begin
        for (int g = 0; g < NL; g++) begin
            logic [63:0] x;
            o_op[g] <= e_op; o_vd[g] <= e_d; o_vs1[g] <= e_1; o_vs2[g] <= e_2; o_vs3[g] <= e_3;
            o_ac[g] <= e_ac; o_sx[g] <= e_sx;
            o_t[g]  <= {e_sew, e_xs, e_and || e_or};
            // AND's and OR's operand: this lane's part of the mask register's word
            x = e_and ? ~ca[64*g +: 64] : cb[64*g +: 64] & ca[64*g +: 64];
            o_x[g]   <= (e_and || e_or) ? x : e_x;
            o_sew[g] <= (e_and || e_or) ? 2'd0 : e_sew;
            o_en[g]  <= (e_and || e_or) ? 8'hFF : 8'(en >> ((8 * g) >> e_sew));
            o_m[g]   <= 8'(m >> ((8 * g) >> e_sew));
        end
    end
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) for (int g = 0; g < NL; g++) o_v[g] <= 1'b0;
        else        for (int g = 0; g < NL; g++) o_v[g] <= e_v;

    // the compare's bits: put in by element. The beat's place travels along: with O, R, X1, X2, W
    typedef struct packed { logic v; logic [1:0] sew; logic [5:0] i; } p_t;
    p_t p [6];
    always_comb p[0] = '{e_v && e_cmp, e_sew, mi(e_k, e_sew)};
    always_ff @(posedge clk) for (int i = 1; i <= 5; i++) p[i] <= p[i-1];
    logic [BB-1:0] wc;                        // the lanes' bits side by side
    always_comb begin
        wc = '0;
        for (int g = 0; g < NL; g++)
            for (int e = 0; e < 8; e++) if (((e + 1) << p[5].sew) <= 8) wc[(((8 * g) >> p[5].sew) + e) % BB] = w_c[g][e];
    end
    always_ff @(posedge clk)
        for (int j = 0; j < MW; j++) begin
            // the element's beat within the word, and its place in the beat
            for (int s = 0; s < 4; s++) if (s < 1 + LB) begin
                int n; n = BB >> s;
                if (n > 0) begin
                    if (e_v && e_cmp && e_sew == 2'(s)) begin
                        if (mi(e_k, e_sew) == 6'(j / n)) ca[j] <= en[j % n];
                        else if (e_gb) ca[j] <= 1'b0;
                    end
                    if (p[5].v && p[5].sew == 2'(s) && p[5].i == 6'(j / n)) cb[j] <= wc[j % n];
                end
            end
        end

    // v0's copy
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) vm0 <= '0;
        else begin
            for (int g = 0; g < NL; g++)
                for (int b = 0; b < 8; b++)
                    for (int w = 0; w < VLEN / MW; w++)
                        if (w_v && !w_t[0] && w_vd == AW'(w) && w_be[g][b]) vm0[MW*w + 64*g + 8*b +: 8] <= w_d[g][8*b +: 8];
            for (int w = 0; w < VLEN / MW; w++)
                if (e_v && e_or && e_d == AW'(w)) vm0[MW*w +: MW] <= (vm0[MW*w +: MW] & ~ca) | (cb & ca);
        end
    end

    // vmv.x.s
    always_ff @(posedge clk or negedge rst_n) if (!rst_n) r_v <= 1'b0; else r_v <= w_v && w_t[1];
    always_ff @(posedge clk)
        case (w_t[3:2])
            2'd0:    r_d <= {{56{w_d[0][7]}},  w_d[0][7:0]};
            2'd1:    r_d <= {{48{w_d[0][15]}}, w_d[0][15:0]};
            2'd2:    r_d <= {{32{w_d[0][31]}}, w_d[0][31:0]};
            default: r_d <= w_d[0];
        endcase

    // (a beat in S at s is in the VRF, or at r_*, at s + 10 at the latest)
    logic [9:0] fl;
    always_ff @(posedge clk or negedge rst_n) if (!rst_n) fl <= '0; else fl <= {fl[8:0], go};
    assign idle = !c_v && fn == 2'd0 && fl == '0;
endmodule : M4_VSEQ
