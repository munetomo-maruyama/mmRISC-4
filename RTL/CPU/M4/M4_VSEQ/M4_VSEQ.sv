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
// Loads and stores (P2 V2): S has three places, one instruction in each, that go on side by side: the
// arithmetic (c), a load (lc: its beats, aligned by M4_VLSU, written through the lanes' l_*), a store (sc: read
// through s_*, to M4_VLSU as sb_*). F's first one goes into its place in order, when that is free. Each
// knows which of the other two are older (oa, ol, os); a beat waits while an older one still has to
//   write a word that it reads or writes, or read a word that it writes
// (what is left of an instruction is a range of words: its beats go upwards), and for the lanes'
// rules (h, now the last 7 cycles). So a store follows the arithmetic that follows a load, a beat behind.
// lb_*: a load's beats, in order; sb_rdy: room for all that may be on its way (5 beats).
//
// What widens and narrows, and what takes passes (P2 V3, Plan/P2.md 8.6): the beats are counted at the wider of the
// two sizes, so each is one step of the lanes: k is the beat of the wide side, and an operand of half the size
// (a quarter, an eighth) is at beat k >> r1 (r2; vd: rd), of which each lane takes the word that its elements are in
// (o_h1, o_h2). A beat of an instruction with passes stays for np + 1 cycles, one pass after the other: only the
// first one waits for anything.
//
// What M4_VPERM does (in_op 96 up): it leaves F when all before it are done and nothing is on its way in the lanes, and
// the next one waits until it is done. Its reads go the way of a store's, its writes that of a load's.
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
    input  logic [6:0]    in_op,              // M4_VLANE's
    input  logic [5:0]    in_fx,              // {SHR saturates and rounds; vs2, op1 signed; EXT from a quarter (1), an eighth (2); vs2 is wide already}; M4_VPERM's
    input  logic [1:0]    in_sew,             // (what widens, narrows: the smaller size)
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
    input  logic          in_mem,             // a load, or a store (in_st) of in_vd; in_sew its elements' size,
    input  logic          in_st,              // in_x its address (the low bits are used)
    output logic          idle,               // nothing here nor in the lanes
    input  logic [$clog2(VLEN)-1:0] m_i,      // a bit of v0, a cycle later (M4_VAG)
    output logic          m_b,

    // the memory side (M4_VLSU)
    input  logic          lb_v,
    input  logic [64*NL-1:0] lb_d,
    output logic          lb_pop,
    input  logic          sb_rdy,
    output logic          sb_v,
    output logic [64*NL-1:0] sb_d,
    output logic [8*NL-1:0]  sb_be,
    output logic [$clog2(8*NL)-1:0] sb_r,     // the address's low bits
    output logic          sb_f,               // the first beat, the last
    output logic          sb_l,
    output logic          sb_fe,              // (first) its bytes are all in the next piece of memory; (last) one more piece
    output logic          sb_fl,

    output logic          r_v,                // vmv.x.s's result
    output logic [63:0]   r_d,

    // M4_VELS (P2 V4), with nothing else here: a beat read, for M4_VLSU (xr_s; its bytes xr_t, turned by xr_r) or on
    // sb_d alone 4 cycles later; lb_d's bytes ew_t written
    input  logic          xr_v,
    input  logic          xr_s,
    input  logic [AW-1:0] xr_a,
    input  logic [8*NL-1:0] xr_t,
    input  logic [$clog2(8*NL)-1:0] xr_r,
    input  logic          xr_f,
    input  logic          ew_v,
    input  logic [AW-1:0] ew_a,
    input  logic [8*NL-1:0] ew_t,

    // M4_VPERM
    output logic          pm_st,
    output logic [4:0]    pm_op,
    output logic [5:0]    pm_fx,
    output logic [1:0]    pm_sew,
    output logic [4:0]    pm_vd,
    output logic [4:0]    pm_vs1,
    output logic [4:0]    pm_vs2,
    output logic          pm_sx,
    output logic [63:0]   pm_x,
    output logic [$clog2(VLEN)-$clog2(8*NL)-1:0] pm_kl,
    output logic [8*NL-1:0] pm_tl,
    output logic          pm_m,
    input  logic          pm_busy,
    input  logic          pr_v,
    input  logic [AW-1:0] pr_a,
    input  logic [$clog2(VLEN)-$clog2(8*NL)-1:0] pr_k,
    input  logic [1:0]    pr_sew,
    input  logic [8*NL-1:0] pr_t,
    input  logic          pr_m,
    input  logic          pw_v,
    input  logic [AW-1:0] pw_a,
    input  logic [$clog2(VLEN)-$clog2(8*NL)-1:0] pw_k,
    input  logic [1:0]    pw_sew,
    input  logic [8*NL-1:0] pw_t,
    input  logic          pw_m,
    input  logic [64*NL-1:0] pw_d,
    input  logic          px_e,
    input  logic [63:0]   px_d,

    // the lanes (their registers, one of each for each lane, must not be merged: keep)
    (* keep = "true" *) output logic          o_v   [NL],
    (* keep = "true" *) output logic [6:0]    o_op  [NL],
    (* keep = "true" *) output logic [1:0]    o_sew [NL],
    (* keep = "true" *) output logic [1:0]    o_es  [NL],
    (* keep = "true" *) output logic [14:0]   o_f   [NL],
    (* keep = "true" *) output logic [$clog2(2*NL)-1:0] o_h1 [NL],
    (* keep = "true" *) output logic [$clog2(2*NL)-1:0] o_h2 [NL],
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
    (* keep = "true" *) output logic          os_v  [NL],
    (* keep = "true" *) output logic [AW-1:0] os_a  [NL],
    input  logic [63:0]   s_d   [NL],
    (* keep = "true" *) output logic          ol_v  [NL],
    (* keep = "true" *) output logic [AW-1:0] ol_a  [NL],
    (* keep = "true" *) output logic [7:0]    ol_be [NL],
    (* keep = "true" *) output logic [63:0]   ol_d  [NL],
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
    localparam int HW = $clog2(2 * NL);       // a word of 32 bits of a beat
    localparam logic [6:0] AND = 7'd3, OR = 7'd4, MERGE = 7'd13, ADC = 7'd14, SBC = 7'd15, MUL = 7'd16, MACC = 7'd17, NMSAC = 7'd18, CADC = 7'd40, CSBC = 7'd41,
                           WMUL = 7'd80, WMACC = 7'd81, EXT = 7'd84, MULH = 7'd85, SMUL = 7'd86, SHR = 7'd87, SSHR = 7'd88;
    typedef struct packed {                   // M4_VLANE's in_f
        logic [1:0] hm; logic clip; logic [1:0] b1, e1; logic w2, w1, s2, s1, x64, lq; logic [1:0] q;
    } f_t;

    typedef struct packed {
        logic [6:0]    op;
        logic [1:0]    sew, es;               // the lanes' (the wider one of two); of what is written
        logic [1:0]    r1;                    // vs1's beat: k >> r1
        logic          r2, rd;                // vs2's, vd's: k >> 1
        logic [1:0]    np;                    // the passes, less one
        logic          hv, nc, acc;           // two passes, half of each lane's elements each; ends in N; reads the accumulator
        f_t            f;
        logic [4:0]    vd, vs1, vs2, vs3;     // vd * op1 + vs2: turned already
        logic          ac, sx, xs;
        logic [63:0]   x;                     // over all elements
        logic [KW-1:0] k0, kl;                // the first beat, the last
        logic [KW-1:0] kl1, kl2, kld;         // ... as vs1's, vs2's, vd's beat
        logic [BB-1:0] tf, tl;                // their bytes in the body
        logic          u1, u2, u3;            // registers read
        logic          wr, mul, cmp;
        logic          m0;                    // v0 is used:
        logic          mem, st, none;         // a load or a store; without an element
        logic [LB-1:0] r;                     //   its address's low bits
        logic          fe, fl;                //   sb_fe, sb_fl
        logic          men, mm, m1;           //   as the mask; as op1's choice or the carry; all ones instead
        logic          pm;                    // M4_VPERM's
        logic [5:0]    fx;
    } ins_t;

    //-----------------------------------------------------------------------
    // F
    //-----------------------------------------------------------------------
    ins_t d;
    always_comb begin
        logic [VW:0]   evl, el1;
        logic [VW-1:0] est;
        logic          none, km, wide, shr, x64;
        d     = '0;
        wide  = in_op >= WMUL && in_op <= EXT; shr = in_op == SHR;
        x64   = in_sew == 2'd3 && (in_op == MUL || in_op == MACC || in_op == NMSAC || in_op == MULH || in_op == SMUL);
        d.hv  = in_sew != 2'd3 && (in_op == MULH || in_op == SMUL) || in_op == SSHR && in_sew == 2'd0;
        d.np  = d.hv ? 2'd1 : !x64 ? 2'd0 : (in_op == MULH || in_op == SMUL) ? 2'd3 : 2'd2;
        d.nc  = shr || d.hv || in_op == SMUL;
        d.acc = in_op[6:4] == 3'd1 && in_op != MUL || in_op == WMACC;
        d.r1  = wide ? 2'd1 + in_fx[2:1] : 2'(shr);
        d.r2  = wide && !in_fx[0];
        d.rd  = shr;
        d.pm  = in_op[6:5] == 2'b11; d.fx = in_fx;
        // (M4_VPERM: by the elements read; what works on bits: as if of SEW 8, 8 * NL bits a beat)
        d.es  = d.pm && in_op[4:0] >= 5'd17 && in_op[4:0] <= 5'd23 && in_op[4:0] != 5'd21 ? 2'd0 : in_sew + 2'(wide);
        d.f   = '{hm: 2'd0, clip: in_fx[5], b1: 2'd0, e1: in_fx[2:1], w2: d.r2 || d.hv || x64, w1: wide || shr || d.hv || x64,
                  s2: in_fx[4], s1: in_fx[3], x64: x64, lq: 1'b1, q: 2'd0};
        evl   = (VW+1)'(in_vl << d.es);
        el1   = evl - 1'b1;
        est   = VW'(in_vst << d.es);
        none  = (in_xs && !d.pm) || {1'b0, in_vst} >= in_vl;     // one beat that writes nothing
        km    = in_op == MERGE || in_op == ADC || in_op == SBC || in_op == CADC || in_op == CSBC;
        d.op  = in_op; d.sew = in_sew + 2'(wide || shr || d.hv); d.vd = in_vd; d.vs1 = in_vs1;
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
        if (d.pm && (in_op[4:0] == 5'd10 || in_op[4:0] == 5'd11 || in_op[4:1] == 4'd7)) d.x = in_x;      // (an offset, an index)
        // (a source of twice the size: twice as many beats)
        d.k0  = none ? '0 : shr ? est[LB-1 +: KW] : est[VW-1:LB];
        d.kl  = none ? '0 : shr ? el1[LB-1 +: KW] : el1[VW-1:LB];
        d.kl1 = d.kl >> d.r1; d.kl2 = d.kl >> d.r2; d.kld = d.kl >> d.rd;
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
        d.mem = in_mem; d.st = in_st; d.none = {1'b0, in_vst} >= in_vl;
        d.r   = in_x[LB-1:0];
        d.fe  = ({1'b0, est[LB-1:0]} + {1'b0, in_x[LB-1:0]}) >= (LB+1)'(BB);
        d.fl  = ({1'b0, el1[LB-1:0]} + {1'b0, in_x[LB-1:0]}) >= (LB+1)'(BB);
        d.u3  = in_op[4] && in_op != MUL && in_mad;   // (as vd it needs no wait)
    end
    ins_t       f [2], f0;                    // a ring: what leaves moves a pointer only
    logic       frp, fwp;
    logic [1:0] fn;                           // how many
    assign f0 = f[frp];
    logic       pop;
    assign in_rdy = fn != 2'd2;
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin fn <= 2'd0; frp <= 1'b0; fwp <= 1'b0; end
        else begin
            fn  <= fn + 2'(in_v && in_rdy) - 2'(pop);
            frp <= frp ^ pop;
            fwp <= fwp ^ (in_v && in_rdy);
        end
    end
    always_ff @(posedge clk) if (in_rdy) f[fwp] <= d;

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
    typedef struct packed { logic v, mul, n, u, ac, a3; logic [AW-1:0] a; } h_t;
    h_t            h [9];                     // h[i]: the beat given i cycles ago (v: it writes a; u: there was one; ac: it reads
                                              // an accumulator from bank a3; mul, n: a multiplier's; it ends in N)
    logic [1:0]    pq;                        // the pass
    logic          p0, pl;                    // the first, the last
    logic [KW-1:0] k1, k2, kd;                // vs1's beat, vs2's, vd's
    // the load's place, the store's; who is older
    logic          l_v, s_v, lgo, sgo, l_end, s_end, c_end, col, cos, loa, los, soa, sol;
    ins_t          lc, sc;
    logic [KW-1:0] lk, sk;
    logic [AW-1:0] la, sa;                    // the words of their beats
    logic          qz;
    logic          mhz;                       // the arithmetic's beat waits for one of them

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
        p0 = pq == 2'd0; pl = pq == c.np;
        k1 = k >> c.r1; k2 = c.r2 ? k >> 1 : k; kd = c.rd ? k >> 1 : k;
        case (c.sew)
            2'd0:    gend = kend || (&k[2:0]);
            2'd1:    gend = kend || (&(6'(k) | 6'h30));
            2'd2:    gend = kend || (&(6'(k) | 6'h20));
            default: gend = kend;
        endcase
        gbeg = k == c.k0 || mi(k, c.sew) == 6'd0;
        am = wd(c.vd, mw(k, c.sew));
        a1 = wd(c.vs1, k1);
        a2 = ph == P_BEAT ? wd(c.vs2, k2) : am;
        a3 = wd(c.vs3, k);
        ad = ph == P_BEAT ? wd(c.vd, kd) : am;
        u1 = ph == P_BEAT && c.u1;
        u2 = ph != P_BEAT || c.u2;
        u3 = ph == P_BEAT && c.u3;
        wr = ph != P_BEAT || c.wr;
        mul = c.mul;                          // (a compare is none)
        hz = 1'b0;
        for (int i = 1; i <= 6; i++)
            if (h[i].v && ((u1 && h[i].a == a1) || (u2 && h[i].a == a2) || (u3 && h[i].a == a3)) &&
                (h[i].n ? (i <= 5 || mul) : h[i].mul ? (i <= 4 || (i <= 5 && mul)) : (i <= 1 || (i <= 2 && mul)))) hz = 1'b1;
        // W at the same time
        if (!mul && ((h[3].u && h[3].mul && !h[3].n) || (h[4].u && h[4].n))) hz = 1'b1;
        if (mul && !(c.nc && (c.hv || c.np == 2'd0)) && h[1].u && h[1].n) hz = 1'b1;
        for (int i = 1; i <= 4; i++) if (!mul && wr && h[i].v && (h[i].n || (h[i].mul && i <= 3)) && h[i].a == ad) hz = 1'b1;
        if (c.m0 && ph == P_BEAT && c0 != 4'd0) hz = 1'b1;
        if (ph == P_OR && (cw != 3'd0 || (c.vd == 5'd0 && c0 != 4'd0))) hz = 1'b1;
        go  = c_v && (!p0 || (!hz && !mhz));      // (a pass follows at once)
        c_end = go && kend && pl && (!c.cmp || ph == P_OR);
        pop = fn != 2'd0 && !pm_busy && (f0.pm ? (f0.none && !f0.xs) || (qz && !c_v && !l_v && !s_v) : !f0.mem ? !c_v || c_end : f0.none || (f0.st ? !s_v || s_end : !l_v || l_end));
    end

    //-----------------------------------------------------------------------
    // S: the load's place, the store's
    //-----------------------------------------------------------------------
    // word w is one of register r's group's words i to e
    function automatic logic in_g(input logic [AW-1:0] w, input logic [4:0] r, input logic [KW-1:0] i, input logic [KW-1:0] e);
        return w >= wd(r, i) && w <= wd(r, e);
    endfunction
    function automatic logic [4:0] rg(input logic [AW-1:0] w);
        return w[AW-1:BW];
    endfunction
    always_comb begin
        logic x, y;
        la = wd(lc.vd, lk);
        sa = wd(sc.vd, sk);
        // the arithmetic's beat: an older load still to write what it reads or writes, or v0 (a load of v0 begins there);
        // an older load or store that still reads what it writes: the store's data, their mask
        mhz = 1'b0;
        if (col && ((u1 && in_g(a1, lc.vd, lk, lc.kl)) || (u2 && in_g(a2, lc.vd, lk, lc.kl)) || (u3 && in_g(a3, lc.vd, lk, lc.kl)) ||
                    (wr && in_g(ad, lc.vd, lk, lc.kl)) || (c.m0 && ph == P_BEAT && lc.vd == 5'd0) || (wr && lc.m0 && rg(ad) == 5'd0))) mhz = 1'b1;
        if (cos && wr && (in_g(ad, sc.vd, sk, sc.kl) || (sc.m0 && rg(ad) == 5'd0))) mhz = 1'b1;

        // the load's
        x = !lb_v;
        if (loa && ((c.wr && in_g(la, c.vd, kd, c.kld)) || (c.cmp && rg(la) == c.vd) || (c.u1 && in_g(la, c.vs1, k1, c.kl1)) ||
                    (c.u2 && in_g(la, c.vs2, k2, c.kl2)) || (c.u3 && in_g(la, c.vs3, k, c.kl)) || (c.m0 && rg(la) == 5'd0) ||
                    (lc.m0 && (c.wr || c.cmp) && c.vd == 5'd0))) x = 1'b1;
        if (los && (in_g(la, sc.vd, sk, sc.kl) || (sc.m0 && rg(la) == 5'd0))) x = 1'b1;
        for (int i = 1; i <= 8; i++) if (h[i].v && h[i].a == la && (h[i].n || (h[i].mul && i <= 7) || i <= 4)) x = 1'b1;
        if ((h[4].u && !h[4].mul && h[4].a[0] == la[0]) || (h[7].u && h[7].mul && !h[7].n && h[7].a[0] == la[0]) ||
            (h[8].u && h[8].n && h[8].a[0] == la[0])) x = 1'b1;   // the bank's write port
        if (lc.m0 && c0 != 4'd0) x = 1'b1;
        lgo   = l_v && !x;
        l_end = lgo && lk == lc.kl;

        // the store's
        y = !sb_rdy;
        if (soa && ((c.wr && in_g(sa, c.vd, kd, c.kld)) || (c.cmp && rg(sa) == c.vd) || (sc.m0 && (c.wr || c.cmp) && c.vd == 5'd0))) y = 1'b1;
        if (sol && (in_g(sa, lc.vd, lk, lc.kl) || (sc.m0 && lc.vd == 5'd0))) y = 1'b1;
        for (int i = 1; i <= 8; i++) if (h[i].v && h[i].a == sa && (h[i].n || (h[i].mul && i <= 7) || i <= 4)) y = 1'b1;
        if (h[1].ac && h[1].a3 == sa[0]) y = 1'b1;                                                             // the read port
        if (sc.m0 && c0 != 4'd0) y = 1'b1;
        sgo   = s_v && !y;
        s_end = sgo && sk == sc.kl;
    end
    assign lb_pop = lgo || ew_v;
    logic pop_a, pop_l, pop_s;
    assign pop_a = pop && !f0.mem && !f0.pm;
    assign pm_st = pop && f0.pm && !(f0.none && !f0.xs);
    assign pm_op = f0.op[4:0]; assign pm_fx = f0.fx; assign pm_sew = f0.sew; assign pm_vd = f0.vd; assign pm_vs1 = f0.vs1; assign pm_vs2 = f0.vs2;
    assign pm_sx = f0.sx; assign pm_x = f0.x; assign pm_kl = f0.kl; assign pm_tl = f0.tl; assign pm_m = f0.m0;
    // nothing on its way (a cycle ago; what has begun since is still in S)
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) qz <= 1'b0;
        else begin
            qz <= !c_v && !l_v && !s_v && c0 == 4'd0;
            for (int i = 1; i <= 8; i++) if (h[i].v && (h[i].n || (h[i].mul && i <= 7) || i <= 4)) qz <= 1'b0;
        end
    assign pop_l = pop && f0.mem && !f0.none && !f0.st;
    assign pop_s = pop && f0.mem && !f0.none && f0.st;
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin l_v <= 1'b0; s_v <= 1'b0; {col, cos, loa, los, soa, sol} <= '0; end
        else begin
            l_v <= pop_l || (l_v && !l_end);
            s_v <= pop_s || (s_v && !s_end);
            col <= (pop_a ? l_v : col) && !l_end;
            cos <= (pop_a ? s_v : cos) && !s_end;
            loa <= (pop_l ? c_v : loa) && !c_end;
            los <= (pop_l ? s_v : los) && !s_end;
            soa <= (pop_s ? c_v : soa) && !c_end;
            sol <= (pop_s ? l_v : sol) && !l_end;
        end
    always_ff @(posedge clk) begin
        // (a free place takes what is first, whatever it is: l_v, s_v say)
        if (!l_v || l_end) begin lc <= f0; lk <= f0.k0; end else if (lgo) lk <= lk + 1'b1;
        if (!s_v || s_end) begin sc <= f0; sk <= f0.k0; end else if (sgo) sk <= sk + 1'b1;
    end
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            c_v <= 1'b0; ph <= P_BEAT; cw <= '0; c0 <= '0; pq <= '0;
            for (int i = 1; i <= 8; i++) begin h[i].v <= 1'b0; h[i].mul <= 1'b0; h[i].n <= 1'b0; h[i].u <= 1'b0; h[i].ac <= 1'b0; end
        end
        else begin
            if (pop_a) c_v <= 1'b1;
            else if (c_end) c_v <= 1'b0;
            if (go) pq <= pl ? 2'd0 : pq + 1'b1;
            if (go && c.cmp)
                case (ph)
                    P_BEAT:  if (gend) ph <= P_AND;
                    P_AND:   ph <= P_OR;
                    default: ph <= P_BEAT;
                endcase
            if (go && ph == P_BEAT) cw <= 3'd5; else if (cw != 3'd0) cw <= cw - 1'b1;
            if (go && ph == P_BEAT && c.wr && ad[AW-1:BW] == 5'd0 && (mul || c0 <= 4'd6)) c0 <= c.nc ? 4'd9 : mul ? 4'd8 : 4'd5;
            else if (c0 != 4'd0) c0 <= c0 - 1'b1;
            h[1].v <= go && wr && (pl || c.hv); h[1].mul <= mul; h[1].n <= c.nc && (pl || c.hv); h[1].u <= go; h[1].ac <= go && c.acc && p0;
            for (int i = 2; i <= 8; i++) begin h[i].v <= h[i-1].v; h[i].mul <= h[i-1].mul; h[i].n <= h[i-1].n; h[i].u <= h[i-1].u; h[i].ac <= h[i-1].ac; end
        end
    end
    always_ff @(posedge clk) begin
        if (!c_v || c_end) begin c <= f0; k <= f0.k0; end
        else if (go && pl && (c.cmp ? ph == P_OR : 1'b1)) k <= k + 1'b1;
        else if (go && c.cmp && ph == P_BEAT && !gend) k <= k + 1'b1;
        h[1].a <= ad; h[1].a3 <= a3[0];
        for (int i = 2; i <= 8; i++) begin h[i].a <= h[i-1].a; h[i].a3 <= h[i-1].a3; end
    end
    assign h[0] = '0;

    //-----------------------------------------------------------------------
    // E
    //-----------------------------------------------------------------------
    logic          e_v, e_ac, e_sx, e_xs, e_men, e_mm, e_m1, e_cmp, e_gb, e_and, e_or, e_v0;
    logic [6:0]    e_op;
    logic [1:0]    e_sew, e_es, e_r1, e_np, e_pq;
    logic          e_hv, e_mh;
    f_t            e_f;
    logic [KW-1:0] e_kd;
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
        e_es <= c.es; e_r1 <= c.r1; e_np <= c.np; e_pq <= pq; e_hv <= c.hv; e_f <= c.f; e_kd <= kd; e_mh <= c.op == MULH || c.op == SMUL;
        // (vd's beat; of a narrow one a half for each of the wide one's)
        e_t  <= (kd == (c.rd ? c.k0 >> 1 : c.k0) ? c.tf : '1) & (kd == c.kld ? c.tl : '1) & (!c.rd ? '1 : k[0] ? {{BB/2{1'b1}}, {BB/2{1'b0}}} : {{BB/2{1'b0}}, {BB/2{1'b1}}});
    end
    logic [VLEN-1:0] vm0;                     // v0
    logic [MW-1:0]   cb, ca;                  // the compare's bits; the elements enabled
    logic [BB-1:0]   mb, en, m;               // by element of the beat
    // the bits of v0 of beat i's elements
    function automatic logic [BB-1:0] mbits(input logic [VLEN-1:0] v, input logic [KW-1:0] k, input logic [1:0] sw);
        logic [BB-1:0] t;
        t = '0;
        case (sw)
            2'd0:    for (int i = 0; i < 2**KW; i++) if (k == KW'(i)) t |= v[BB*i +: BB];
            2'd1:    for (int i = 0; i < 2**KW; i++) if (k == KW'(i)) t |= BB'(v[BB/2*i +: BB/2]);
            2'd2:    for (int i = 0; i < 2**KW; i++) if (k == KW'(i)) t |= BB'(v[BB/4*i +: BB/4]);
            default: for (int i = 0; i < 2**KW; i++) if (k == KW'(i)) t |= BB'(v[BB/8*i +: BB/8]);
        endcase
        return t;
    endfunction
    always_comb begin
        mb = mbits(vm0, e_kd, e_es);
        en = '0;
        for (int i = 0; i < BB; i++) if ((i << e_es) < BB) en[i] = e_t[(i << e_es) % BB] && (!e_men || mb[i]);
        m  = e_m1 ? '1 : e_mm ? mb : '0;
    end
    // the pass's operands; each lane's words
    f_t            f_n [NL];
    logic [HW-1:0] h1_n [NL], h2_n [NL];
    always_comb
        for (int g = 0; g < NL; g++) begin
            logic [HW+2:0] y;                 // the lane's place in the beat, counted in its pieces of vs1's
            f_n[g] = e_f;
            h1_n[g] = HW'(e_k[0] * NL + g);
            h2_n[g] = h1_n[g];
            y = '0;
            if (e_f.e1 == 2'd1) begin y = (HW+3)'(e_k[1:0] * NL + g); h1_n[g] = y[HW:1];   f_n[g].b1 = {y[0], 1'b0}; end
            if (e_f.e1 == 2'd2) begin y = (HW+3)'(e_k[2:0] * NL + g); h1_n[g] = y[HW+1:2]; f_n[g].b1 = y[1:0]; end
            if (e_hv) begin
                h1_n[g] = HW'(2 * g) | HW'(e_pq[0]); h2_n[g] = h1_n[g];
                f_n[g].hm = e_pq[0] ? 2'b01 : 2'b10;
            end
            if (e_f.x64) begin
                h1_n[g] = HW'(2 * g) | HW'(e_pq[0]); h2_n[g] = HW'(2 * g) | HW'(e_pq[1]);
                f_n[g].s1 = e_f.s1 && e_pq[0] && e_mh; f_n[g].s2 = e_f.s2 && e_pq[1] && e_mh;
                f_n[g].q = e_pq; f_n[g].lq = e_pq == e_np;
            end
        end
    always_ff @(posedge clk) begin
        for (int g = 0; g < NL; g++) begin
            logic [63:0] x;
            o_f[g] <= f_n[g]; o_h1[g] <= h1_n[g]; o_h2[g] <= h2_n[g];
            o_es[g] <= (e_and || e_or) ? 2'd0 : e_es;
            o_op[g] <= e_op; o_vd[g] <= e_d; o_vs1[g] <= e_1; o_vs2[g] <= e_2; o_vs3[g] <= e_3;
            o_ac[g] <= e_ac; o_sx[g] <= e_sx;
            o_t[g]  <= {e_sew, e_xs, e_and || e_or};
            // AND's and OR's operand: this lane's part of the mask register's word
            x = e_and ? ~ca[64*g +: 64] : cb[64*g +: 64] & ca[64*g +: 64];
            o_x[g]   <= (e_and || e_or) ? x : e_x;
            o_sew[g] <= (e_and || e_or) ? 2'd0 : e_sew;
            o_en[g]  <= (e_and || e_or) ? 8'hFF : 8'(en >> ((8 * g) >> e_es));
            o_m[g]   <= 8'(m >> ((8 * g) >> e_sew));
        end
    end
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) for (int g = 0; g < NL; g++) o_v[g] <= 1'b0;
        else        for (int g = 0; g < NL; g++) o_v[g] <= e_v;

    // the load's beat and the store's: the bytes enabled
    logic          le_v, le_m, se_m;
    logic          pmq;                       // the write port is M4_VPERM's: a cycle after pm_busy (it writes later, and no load begins sooner)
    always_ff @(posedge clk) pmq <= pm_busy;
    logic [1:0]    le_sew, se_sew;
    logic [KW-1:0] le_k, se_k;
    logic [AW-1:0] le_a, se_a;
    logic [BB-1:0] le_t, se_t, le_be, se_be;
    logic [64*NL-1:0] le_d;
    typedef struct packed { logic f, l, fe, fl; logic [LB-1:0] r; } sq_t;
    sq_t           se_q, sq [2:4];
    logic [4:1]    sv;                        // the store's beats: E, O, the lanes' read, their output
    logic          pv;                        // M4_VPERM's: E
    logic [BB-1:0] sbe [2:4];
    function automatic logic [BB-1:0] ben(input logic [BB-1:0] t, input logic m, input logic [BB-1:0] b, input logic [1:0] sw);
        logic [BB-1:0] q;
        for (int i = 0; i < BB; i++) q[i] = t[i] && (!m || b[i >> sw]);
        return q;
    endfunction
    assign le_be = ben(le_t, le_m, mbits(vm0, le_k, le_sew), le_sew);
    assign se_be = ben(se_t, se_m, mbits(vm0, se_k, se_sew), se_sew);
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            le_v <= 1'b0; sv <= '0; pv <= 1'b0;
            for (int g = 0; g < NL; g++) begin ol_v[g] <= 1'b0; os_v[g] <= 1'b0; end
        end else begin
            le_v <= lgo || pw_v || ew_v; sv <= {sv[3:1], sgo || (xr_v && xr_s)}; pv <= pr_v || xr_v;
            for (int g = 0; g < NL; g++) begin ol_v[g] <= le_v; os_v[g] <= sv[1] || pv; end
        end
    always_ff @(posedge clk) begin
        le_a <= la; le_k <= lk; le_sew <= lc.sew; le_m <= lc.m0; le_d <= lb_d;
        le_t <= (lk == lc.k0 ? lc.tf : '1) & (lk == lc.kl ? lc.tl : '1);
        if (pmq) begin le_a <= pw_a; le_k <= pw_k; le_sew <= pw_sew; le_m <= pw_m; le_d <= pw_d; le_t <= pw_t; end
        if (ew_v) begin le_a <= ew_a; le_m <= 1'b0; le_t <= ew_t; end
        se_a <= sa; se_k <= sk; se_sew <= sc.sew; se_m <= sc.m0;
        se_t <= (sk == sc.k0 ? sc.tf : '1) & (sk == sc.kl ? sc.tl : '1);
        if (pr_v) begin se_a <= pr_a; se_k <= pr_k; se_sew <= pr_sew; se_m <= pr_m; se_t <= pr_t; end
        if (xr_v) begin se_a <= xr_a; se_m <= 1'b0; se_t <= xr_t; end
        se_q <= '{f: sk == sc.k0, l: sk == sc.kl, fe: sc.fe, fl: sc.fl, r: sc.r};
        if (xr_v) se_q <= '{f: xr_f, l: 1'b0, fe: 1'b0, fl: 1'b0, r: xr_r};
        sq[2] <= se_q; sq[3] <= sq[2]; sq[4] <= sq[3];
        sbe[2] <= se_be; sbe[3] <= sbe[2]; sbe[4] <= sbe[3];
        for (int g = 0; g < NL; g++) begin
            ol_a[g] <= le_a; ol_be[g] <= le_be[8*g +: 8]; ol_d[g] <= le_d[64*g +: 64];
            os_a[g] <= se_a;
            sb_d[64*g +: 64] <= s_d[g];
        end
    end
    assign sb_v = sv[4]; assign sb_be = sbe[4]; assign sb_r = sq[4].r;
    assign sb_f = sq[4].f; assign sb_l = sq[4].l; assign sb_fe = sq[4].fe; assign sb_fl = sq[4].fl;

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
                if (le_v && le_a == AW'(w)) for (int b = 0; b < BB; b++) if (le_be[b]) vm0[MW*w + 8*b +: 8] <= le_d[8*b +: 8];
            for (int w = 0; w < VLEN / MW; w++)
                if (e_v && e_or && e_d == AW'(w)) vm0[MW*w +: MW] <= (vm0[MW*w +: MW] & ~ca) | (cb & ca);
        end
    end

    always_ff @(posedge clk) m_b <= vm0[m_i];

    // vmv.x.s; vcpop.m, vfirst.m
    logic px_q;
    always_ff @(posedge clk or negedge rst_n) if (!rst_n) px_q <= 1'b0; else px_q <= px_e;
    always_ff @(posedge clk or negedge rst_n) if (!rst_n) r_v <= 1'b0; else r_v <= (w_v && w_t[1]) || px_q;
    always_ff @(posedge clk)
        if (px_q) r_d <= px_d;
        else case (w_t[3:2])
            2'd0:    r_d <= {{56{w_d[0][7]}},  w_d[0][7:0]};
            2'd1:    r_d <= {{48{w_d[0][15]}}, w_d[0][15:0]};
            2'd2:    r_d <= {{32{w_d[0][31]}}, w_d[0][31:0]};
            default: r_d <= w_d[0];
        endcase

    // (a beat in S at s is in the VRF, or at r_*, or in vxsat, at s + 12 at the latest)
    logic [11:0] fl;
    always_ff @(posedge clk or negedge rst_n) if (!rst_n) fl <= '0; else fl <= {fl[10:0], go || lgo || sgo || pm_busy};
    assign idle = !c_v && !l_v && !s_v && fn == 2'd0 && fl == '0 && !pm_busy;
endmodule : M4_VSEQ
