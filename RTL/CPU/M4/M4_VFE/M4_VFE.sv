`timescale 1ns/1ps
//---------------------------------------------------------------------------
// M4_VFE : the front end of the vector unit (P2 V1.3; Plan/P2.md 2.2, 8.3)
//
// A queue of NE vector instructions in program order (a ring of 5-bit pointers). M4_DECODE puts at
// most one in a group; it goes in at dispatch, beside its place in the ROB:
//
//     tail  put in           d_*
//     rp    looked at        in order, one a cycle: legal?; vl and vtype after it; what the unit
//                            shall do. Then it completes in the ROB (c_*), with an exception if it
//                            is illegal (vtype, vstart, the registers' numbers; what the
//                            instruction alone says is illegal is found here too)
//     cp    committed        cmt_n, counted by the ROB
//     ip    given to M4_VU   what has committed. A vset* goes no further than here
//
//   A scalar operand (.vx, a vsetvli's AVL) is read by a half in ALU queue 0 (M4_CORE's FK_VX) and
//   written here a cycle after its EX (i_*). An instruction does not complete before that.
//   vset* complete by their other half (rd: an ALU's constant, or the x0 port's minu).
//
//   vmv.x.s goes to the unit when all before it have (they have committed, so nothing is undone
//   there); its result wakes the half in ALU queue 0 that writes rd (fx_*, x_d: FK_XV). It leaves the
//   queue when it has committed. If it is dropped before, a result to come is thrown away (xs_dr).
//
//   vl and vtype: v_vl, v_vt are those after the last one looked at; each entry keeps those after
//   it (b_st), so that after a restore or a flush they are read again from the last one left. The
//   entry before the oldest is the last one that went, so there is always one. The tail as it was at
//   each checkpoint is kept (ckt).
//   vstart: arithmetic with one that is not 0 is illegal (the specification allows it, and Spike
//   does it), so only a vset* gets past it, which sets it to 0 when it leaves.
//
//   The CSRs vstart, vxrm, vxsat, vl, vtype and vsetvl (its vtype is in a register): M4_SYS's, at the
//   ROB's head with nothing here (idle).
//---------------------------------------------------------------------------
module M4_VFE
    import M4_PKG::*;
#(
    parameter int VLEN = 256,
    parameter int NL   = 2,
    parameter int RW   = 6,
    parameter int CW   = 4,                      // a checkpoint's number
    parameter int IDXW = 6,                      // an entry of the scheduler
    parameter int NE   = 16
)(
    input  logic             clk,
    input  logic             rst_n,
    // dispatch
    input  logic             d_v,                // the group has one (whether it is taken or not)
    input  logic             d_tk,               // the group is taken
    input  logic [31:7]      d_inst,
    input  logic             d_x,                // a half brings its operand
    input  logic [RW-1:0]    d_rob,
    input  logic [IDXW-1:0]  d_idx,              // the half that waits for vmv.x.s's value
    input  logic             d_ck,               // the group has a checkpoint: its number,
    input  logic [CW-1:0]    d_ckid,
    input  logic             d_cko,              // ... it is younger than the vector instruction
    output logic [3:0]       d_e,                // the entry
    output logic             q_f1,               // room for one (a register)
    // the operand
    input  logic             i_v,
    input  logic [3:0]       i_e,
    input  logic [63:0]      i_d,
    // the completion; the illegal one (nothing after it is looked at)
    output logic             c_v,
    output logic             c_exc,
    output logic [RW-1:0]    c_rob,
    output logic             c_ill,              // an illegal one waits for its trap: the instruction, its place in the ROB
    output logic [31:0]      c_inst,
    output logic [RW-1:0]    c_irob,
    // commit, restore, flush
    input  logic [1:0]       cmt_n,
    input  logic             kv,
    input  logic [CW-1:0]    kck,
    input  logic             kf,
    // vmv.x.s's value for its half
    output logic             fx_v,
    output logic [IDXW-1:0]  fx_idx,
    output logic [63:0]      x_d,
    // the CSRs and vsetvl (M4_SYS)
    input  logic             s_vs,               // vsetvl, not a CSR
    input  logic [31:7]      s_inst,
    input  logic [63:0]      s_a,                // vsetvl's rs1; rs2
    input  logic [63:0]      s_b,
    output logic [63:0]      s_q,                // the CSR's value, vsetvl's vl (a cycle after s_*)
    input  logic             s_we,
    input  logic [63:0]      s_d,
    output logic             idle                // nothing here nor in the unit (a register)
);
    localparam int EW = $clog2(NE);
    localparam int VW = $clog2(VLEN);
    typedef logic [EW:0] ptr_t;
    typedef struct packed { logic vill; logic [7:0] t; logic [VW:0] vl; } vst_t;     // vtype and vl

    ptr_t tail, cp, ip, rp, ra;
    logic kq, kq2, hold;                         // the cycles after a restore or a flush
    logic k;
    logic bad;                                   // an illegal one was met: wait for the flush
    assign k    = kv || kf;
    assign hold = kq || kq2;
    assign d_e  = tail[EW-1:0];
    assign c_ill = bad;

    //-----------------------------------------------------------------------
    // the entries as dispatched, and their operands
    //-----------------------------------------------------------------------
    typedef struct packed { logic [31:7] i; logic x; logic [RW-1:0] rob; logic [IDXW-1:0] idx; } ea_t;
    (* ram_style = "distributed" *) logic [$bits(ea_t)-1:0] a_m [NE];
    (* ram_style = "distributed" *) logic [63:0]   x_m [NE];
    (* ram_style = "distributed" *) logic [VW+1:0] v_m [NE];      // an AVL: {more than VLEN, its low bits}
    logic [NE-1:0] xr;                                            // the operand is there
    always_ff @(posedge clk) begin
        if (d_v && q_f1) a_m[tail[EW-1:0]] <= {d_inst, d_x, d_rob, d_idx};
        if (i_v) begin x_m[i_e[EW-1:0]] <= i_d; v_m[i_e[EW-1:0]] <= {|i_d[63:VW+1], i_d[VW:0]}; end
        for (int i = 0; i < NE; i++)
            if (d_v && q_f1 && tail[EW-1:0] == EW'(i)) xr[i] <= 1'b0;
            else if (i_v && i_e[EW-1:0] == EW'(i)) xr[i] <= 1'b1;
    end

    // the tail at each checkpoint, with what is older than it
    (* ram_style = "distributed" *) logic [EW:0] ckt [2**CW];
    always_ff @(posedge clk) if (d_ck) ckt[d_ckid] <= tail + ptr_t'(d_v && d_cko);

    //-----------------------------------------------------------------------
    // the look at them: read (r0), then decided
    //-----------------------------------------------------------------------
    logic          r0_v, go, ok;
    ea_t           r0;
    logic [EW-1:0] r0_e;
    vst_t          v_s, n_s;                     // the state after the last one; after r0
    logic [VW-1:0] vst;                          // vstart

    always_ff @(posedge clk) if (!r0_v || go) begin r0 <= ea_t'(a_m[ra[EW-1:0]]); r0_e <= ra[EW-1:0]; end

    // what the unit gets
    typedef struct packed {
        logic [5:0]   op;
        logic [1:0]   sew;
        logic [4:0]   vd, vs1, vs2;
        logic         sx, im, iz, vm, mad, xs, cfg;    // (im: x is vs1's number, iz: not sign-extended)
        logic [VW:0]  vl;
    } eb_t;
    eb_t           b;
    logic          r_cfg;
    assign r_cfg = &r0.i[14:12];

    always_comb begin : dec
        logic [2:0]  f3, lm;
        logic [5:0]  f6;
        logic [4:0]  vd, vs1, vs2;
        logic        vm, cmp, al, vv, vx, vi, mb;
        logic [2:0]  fm;                         // the forms it has: {vi, vx, vv}
        vd = r0.i[11:7]; f3 = r0.i[14:12]; vs1 = r0.i[19:15]; vs2 = r0.i[24:20]; vm = r0.i[25]; f6 = r0.i[31:26];
        vv = f3 == 3'd0 || f3 == 3'd2; vx = f3 == 3'd4 || f3 == 3'd6; vi = f3 == 3'd3;
        lm = v_s.t[2] ? 3'd0 : {&v_s.t[1:0], v_s.t[1], |v_s.t[1:0]};         // LMUL 8, 4, 2: the bits that must be 0
        b = '0;
        b.sew = v_s.t[4:3]; b.vd = vd; b.vs1 = vs1; b.vs2 = vs2; b.sx = !vv; b.im = vi; b.vm = vm; b.vl = v_s.vl;
        b.op  = 6'd0; fm = 3'b000; cmp = 1'b0;
        mb = 1'b1;                               // it writes a register under the mask: not v0 itself
        al = 1'b1;                               // its registers are groups
        if (!f3[1] || vi)                        // OPIVV, OPIVX, OPIVI
            case (f6)
                6'b000000: begin b.op = 6'd0;  fm = 3'b111; end              // vadd
                6'b000010: begin b.op = 6'd1;  fm = 3'b011; end              // vsub
                6'b000011: begin b.op = 6'd2;  fm = 3'b110; end              // vrsub
                6'b000100: begin b.op = 6'd6;  fm = 3'b011; end              // vminu
                6'b000101: begin b.op = 6'd7;  fm = 3'b011; end              // vmin
                6'b000110: begin b.op = 6'd8;  fm = 3'b011; end              // vmaxu
                6'b000111: begin b.op = 6'd9;  fm = 3'b011; end              // vmax
                6'b001001: begin b.op = 6'd3;  fm = 3'b111; end              // vand
                6'b001010: begin b.op = 6'd4;  fm = 3'b111; end              // vor
                6'b001011: begin b.op = 6'd5;  fm = 3'b111; end              // vxor
                6'b010000: begin b.op = 6'd14; fm = {3{!vm}}; end            // vadc
                6'b010010: begin b.op = 6'd15; fm = {1'b0, {2{!vm}}}; end    // vsbc
                6'b010001: begin b.op = 6'd40; fm = 3'b111; cmp = 1'b1; end  // vmadc
                6'b010011: begin b.op = 6'd41; fm = 3'b011; cmp = 1'b1; end  // vmsbc
                6'b010111: begin b.op = 6'd13; fm = {3{!vm || vs2 == 5'd0}}; end   // vmerge, vmv.v.*
                6'b011000, 6'b011001, 6'b011100, 6'b011101:                  // vmseq, vmsne, vmsleu, vmsle
                           begin b.op = {3'b100, f6[2:0]}; fm = 3'b111; cmp = 1'b1; end
                6'b011010, 6'b011011:                                        // vmsltu, vmslt
                           begin b.op = {3'b100, f6[2:0]}; fm = 3'b011; cmp = 1'b1; end
                6'b011110, 6'b011111:                                        // vmsgtu, vmsgt
                           begin b.op = {3'b100, f6[2:0]}; fm = 3'b110; cmp = 1'b1; end
                6'b100101: begin b.op = 6'd10; fm = 3'b111; end              // vsll
                6'b101000: begin b.op = 6'd11; fm = 3'b111; end              // vsrl
                6'b101001: begin b.op = 6'd12; fm = 3'b111; end              // vsra
                6'b100111: begin                                             // vmv<n>r.v: bytes, whatever vtype says
                    b.op = 6'd13; b.sx = 1'b0; b.vs1 = vs2; b.sew = 2'd0;
                    b.vl = (VW+1)'({vs1[2:0], 5'd0}) + (VW+1)'(VLEN / 8);
                    lm   = vs1[2:0];
                    fm   = {vm && vs1[4:3] == 2'd0 && (vs1[2:0] == 3'd0 || vs1[2:0] == 3'd1 || vs1[2:0] == 3'd3 || vs1[2:0] == 3'd7), 2'b00};
                end
                default: ;
            endcase
        else                                     // OPMVV, OPMVX
            case (f6)
                6'b100101: begin b.op = 6'd16; fm = 3'b011; end              // vmul
                6'b101001: begin b.op = 6'd17; fm = 3'b011; b.mad = 1'b1; end   // vmadd
                6'b101011: begin b.op = 6'd18; fm = 3'b011; b.mad = 1'b1; end   // vnmsub
                6'b101101: begin b.op = 6'd17; fm = 3'b011; end              // vmacc
                6'b101111: begin b.op = 6'd18; fm = 3'b011; end              // vnmsac
                6'b010000: begin                                             // vmv.x.s, vmv.s.x
                    b.op = 6'd13; al = 1'b0;
                    b.xs = vv;
                    b.vl = (VW+1)'(|v_s.vl);
                    fm   = {1'b0, vm && vs2 == 5'd0, vm && vs1 == 5'd0};
                end
                default: ;
            endcase
        b.iz = b.op == 6'd10 || b.op == 6'd11 || b.op == 6'd12;             // the shifts
        if (cmp) mb = 1'b0;
        ok = !v_s.vill && vst == '0 && ((vv && fm[0]) || (vx && fm[1]) || (vi && fm[2]));
        if (!vm && mb && vd == 5'd0) ok = 1'b0;
        if (b.op[4] && v_s.t[4:3] == 2'd3) ok = 1'b0;                        // (no multiplier for SEW 64 before V3)
        if (al) begin
            // what is written is a group too, or a mask: then not inside a source, but for its first register
            if ((vs2[2:0] & lm) != 3'd0) ok = 1'b0;
            if ((vs1[2:0] & lm) != 3'd0 && vv) ok = 1'b0;
            if ((vd[2:0] & lm) != 3'd0 && !cmp) ok = 1'b0;
            if (cmp && vd != vs2 && (vd & ~{2'd0, lm}) == vs2) ok = 1'b0;
            if (cmp && vv && vd != vs1 && (vd & ~{2'd0, lm}) == vs1) ok = 1'b0;
        end
        if (r_cfg) ok = 1'b1;
        b.cfg = r_cfg;
        if (r_cfg) b.xs = 1'b0;
    end

    // vsetvli, vsetivli
    function automatic vst_t vset(input logic vill, input logic [7:0] t, input logic [VW:0] vmax, input logic r1, input logic rd,
                                  input logic big, input logic [VW:0] avl, input logic [VW:0] vl);
        vst_t        r;
        logic [VW:0] a;
        a      = r1 ? avl : vl;                  // (rs1 x0, rd x0: vl as it is, if it fits)
        r.vill = vill;
        r.t    = vill ? 8'd0 : t;
        r.vl   = (r1 ? big : rd) || a > vmax ? vmax : a;
        return r;
    endfunction
    always_comb begin : cfg
        logic [4:0] g;                           // {vill, log2 of VLMAX}
        logic       ii;
        logic [VW+1:0] v;
        ii  = r0.i[31];                          // vsetivli
        g   = vt_lg(r0.i[27:20], ii ? 3'({1'b0, r0.i[29:28]}) : r0.i[30:28]);
        v   = v_m[r0_e];
        n_s = v_s;
        if (r_cfg)
            n_s = vset(g[4], r0.i[27:20], g[4] ? '0 : (VW+1)'(1) << g[3:0], ii || r0.i[19:15] != 5'd0, r0.i[11:7] != 5'd0,
                       !ii && v[VW+1], ii ? (VW+1)'(r0.i[19:15]) : v[VW:0], v_s.vl);
    end

    // it goes when its operand is there. With vstart not 0, one older may still set it to 0 (a vset*)
    assign go = r0_v && !hold && !bad && (!r0.x || xr[r0_e]) && (r_cfg || vst == '0 || ip[EW-1:0] == r0_e);

    (* ram_style = "distributed" *) logic [$bits(eb_t)-1:0] b_m [NE];
    (* ram_style = "distributed" *) logic [IDXW-1:0]        b_x [NE];
    (* ram_style = "distributed" *) logic [$bits(vst_t)-1:0] b_st [NE];
    logic          sv, sv_q;                     // vsetvl's write (or the reset's) into the last entry
    logic [EW-1:0] rl;                           // the last one looked at
    vst_t          s_s;
    assign rl = rp[EW-1:0] - EW'(1);
    always_ff @(posedge clk) begin
        if (go && ok) begin b_m[r0_e] <= b; b_x[r0_e] <= r0.idx; end
        if (sv_q)          b_st[rl]   <= v_s;
        else if (go && ok) b_st[r0_e] <= n_s;
    end

    ptr_t tail_n;
    assign tail_n = kf ? cp : kv ? ckt[kck] : tail + ptr_t'(d_v && d_tk);
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            tail <= '0; cp <= '0; rp <= '0; ra <= '0; r0_v <= 1'b0; kq <= 1'b0; kq2 <= 1'b0; q_f1 <= 1'b0;
            c_v <= 1'b0; bad <= 1'b0; sv_q <= 1'b1;
        end else begin
            tail <= tail_n;
            q_f1 <= ptr_t'(tail_n - ip) < ptr_t'(NE - 1);        // (the last one that went keeps its place: b_st)
            cp   <= cp + ptr_t'(cmt_n);
            kq   <= k;
            kq2  <= kq;
            sv_q <= sv;
            c_v  <= go && !hold && (!ok || !(r_cfg || b.xs));
            // a restore, a flush: what is read is dropped; a cycle later rp is taken back if it is
            // past the tail, then the state read
            if (k)       r0_v <= 1'b0;
            else if (!r0_v || go) r0_v <= !hold && ra != tail;
            if (kq) begin
                if (ptr_t'(rp - ip) > ptr_t'(tail - ip)) rp <= tail;
            end else if (go && ok) rp <= rp + ptr_t'(1);
            if (kq2)     ra <= rp;
            else if ((!r0_v || go) && !k && !hold && ra != tail) ra <= ra + ptr_t'(1);
            // (rp stays at the illegal one: a restore that leaves it there leaves bad too, or its trap could
            // come while c_ill is not up)
            if (kq)      bad <= bad && ptr_t'(rp - ip) < ptr_t'(tail - ip);
            else if (go && !ok) bad <= 1'b1;
        end
    always_ff @(posedge clk) begin
        c_rob <= r0.rob;
        c_exc <= !ok;
        if (go && !ok) begin c_inst <= {r0.i, 7'b1010111}; c_irob <= r0.rob; end
    end
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n)        v_s <= '{vill: 1'b1, t: '0, vl: '0};
        else if (sv)       v_s <= s_s;
        else if (kq2)      v_s <= vst_t'(b_st[rl]);
        else if (go && ok) v_s <= n_s;

    //-----------------------------------------------------------------------
    // to the unit
    //-----------------------------------------------------------------------
    eb_t           h;
    logic          h_v, pop, snd;                // the oldest has been looked at; it leaves; it is given
    logic          xs_s, xs_b, xs_dr;            // vmv.x.s given (the oldest); in the unit; its value for nobody
    logic          o_v, o_rdy, vu_e;
    eb_t           o;
    logic [63:0]   o_x;
    logic          r_v;
    logic [63:0]   r_d;
    assign h   = eb_t'(b_m[ip[EW-1:0]]);
    assign h_v = ip != rp && !hold;
    always_comb begin
        pop = 1'b0; snd = 1'b0;
        if (h_v && ip != cp) begin               // committed
            snd = !h.cfg && !h.xs;
            pop = h.cfg || h.xs || !o_v || o_rdy;
        end else if (h_v && h.xs && !xs_s && !xs_b) snd = 1'b1;
        if (o_v && !o_rdy) snd = 1'b0;
    end
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin ip <= '0; o_v <= 1'b0; xs_s <= 1'b0; xs_b <= 1'b0; xs_dr <= 1'b0; fx_v <= 1'b0; end
        else begin
            ip  <= ip + ptr_t'(pop);
            // (one that is killed in this cycle or was in the last may still be given: its value goes to nobody)
            o_v <= snd || (o_v && !o_rdy);
            if (snd && h.xs)                  begin xs_s <= 1'b1; xs_b <= 1'b1; end
            else if (r_v)                     xs_b <= 1'b0;
            if (pop && h.xs)                  xs_s <= 1'b0;
            if (r_v)                          xs_dr <= 1'b0;
            if (kq && ip == tail) begin
                xs_s  <= 1'b0;
                xs_dr <= xs_b && !r_v;
            end
            fx_v <= r_v && !xs_dr && !(kq && ip == tail);
        end
    always_ff @(posedge clk) begin
        if (!o_v || o_rdy) begin                 // (whether it is given or not: o_v says)
            o   <= h;
            o_x <= h.im ? {{59{h.vs1[4] && !h.iz}}, h.vs1} : x_m[ip[EW-1:0]];
        end
        if (!xs_s && !xs_b) fx_idx <= b_x[ip[EW-1:0]];
        if (r_v) x_d <= r_d;
    end
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) idle <= 1'b0;
        else        idle <= ip == tail && !(d_v && d_tk) && !k && !hold && !o_v && !snd && vu_e && !sv && !sv_q;

    M4_VU #(.VLEN(VLEN), .NL(NL)) u_vu (
        .clk(clk), .rst_n(rst_n), .in_v(o_v), .in_rdy(o_rdy), .in_op(o.op), .in_sew(o.sew), .in_vd(o.vd), .in_vs1(o.vs1), .in_vs2(o.vs2),
        .in_sx(o.sx), .in_x(o_x), .in_vl(o.vl), .in_vst('0), .in_vm(o.vm), .in_mad(o.mad), .in_xs(o.xs), .idle(vu_e), .r_v(r_v), .r_d(r_d));

    //-----------------------------------------------------------------------
    // the CSRs, vsetvl
    //-----------------------------------------------------------------------
    logic [1:0]  vxrm;
    logic        vxsat;
    logic [7:0]  sa;
    assign sa = s_inst[27:20];                   // (the CSR's number: 008, 009, 00A, 00F, C20 .. C22)
    logic [4:0]  s_g;                            // (vsetvl's operands are there before s_vs, and stay)
    logic [7:0]  s_t;
    logic        s_big;
    logic [VW:0] s_al, s_mx;
    always_ff @(posedge clk) begin
        s_g <= vt_lg(s_b[7:0], {3{|s_b[63:8]}}); s_t <= s_b[7:0]; s_big <= |s_a[63:VW+1]; s_al <= s_a[VW:0];
    end
    assign s_mx = s_g[4] ? '0 : (VW+1)'(1) << s_g[3:0];
    assign s_s  = vset(s_g[4], s_t, s_mx, s_inst[19:15] != 5'd0, s_inst[11:7] != 5'd0, s_big, s_al, v_s.vl);
    assign sv = s_we && s_vs;
    always_ff @(posedge clk)
        if (s_vs) s_q <= 64'(s_s.vl);
        else
            case (sa)
                8'h08:   s_q <= 64'(vst);
                8'h09:   s_q <= 64'(vxsat);
                8'h0A:   s_q <= 64'(vxrm);
                8'h0F:   s_q <= 64'({vxrm, vxsat});
                8'h20:   s_q <= 64'(v_s.vl);
                8'h21:   s_q <= {v_s.vill, 55'd0, v_s.t};
                default: s_q <= 64'(VLEN / 8);
            endcase
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin vst <= '0; vxrm <= '0; vxsat <= 1'b0; end
        else if (sv || (pop && h.cfg)) vst <= '0;
        else if (s_we)
            case (sa)
                8'h08:   vst   <= s_d[VW-1:0];
                8'h09:   vxsat <= s_d[0];
                8'h0A:   vxrm  <= s_d[1:0];
                8'h0F:   {vxrm, vxsat} <= s_d[2:0];
                default: ;
            endcase

`ifndef SYNTHESIS
    always_ff @(posedge clk) if (rst_n) begin
        if (d_v && d_tk && ptr_t'(tail - ip) >= ptr_t'(NE - 1)) $error("M4_VFE: dispatch into a full queue");
        if (ptr_t'(cp - ip) > ptr_t'(tail - ip))            $error("M4_VFE: more committed than dispatched");
        if (s_we && !idle)                                  $error("M4_VFE: vector state written, not idle");
        if (r_v && !xs_b)                                   $error("M4_VFE: a result nobody asked for");
    end
`endif
endmodule : M4_VFE
