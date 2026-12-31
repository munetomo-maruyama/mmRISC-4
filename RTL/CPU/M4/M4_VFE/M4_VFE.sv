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
//   A load or a store (P2 V2): its address comes as a scalar operand. Looked at, it goes to M4_VAG, which
//   finds its pages and completes it (or with an exception: f_*); the entry goes on through this queue as
//   any other to M4_VU, whose beats come from and go to M4_VLSU. That has a table of them, put in at
//   dispatch (mt_m: its tail then, for a flush), and is told of their commits (wp follows cp).
//
//   vl and vtype: v_vl, v_vt are those after the last one looked at; each entry keeps those after
//   it (b_st), so that after a restore or a flush they are read again from the last one left. The
//   entry before the oldest is the last one that went, so there is always one. The tail as it was at
//   each checkpoint is kept (ckt).
//   vstart: loads and stores begin there (M4_VAG, M4_VSEQ), alone. Arithmetic with one that is not 0 is illegal (the specification allows it, and Spike
//   does it), so only a vset* or a load or a store gets past it, which sets it to 0 when it leaves.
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
    parameter int PAW  = 40,
    parameter int SQW  = 5,                      // a pointer of the store queue
    parameter int MW   = 5,                      // ... of M4_VLSU's table
    parameter int NE   = 16
)(
    input  logic             clk,
    input  logic             rst_n,
    // dispatch
    input  logic             d_v,                // the group has one (whether it is taken or not)
    input  logic             d_tk,               // the group is taken
    input  logic [31:7]      d_inst,
    input  logic             d_mem,              // a load or a store
    input  logic             d_st,
    input  logic [SQW-1:0]   d_sqt,              // ... the store queue's tail after the older stores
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
    output logic [4:0]       c_cause,
    output logic [RW-1:0]    c_rob,
    output logic             c_ill,              // an illegal one waits for its trap: the instruction, its place in the ROB
    output logic [31:0]      c_inst,
    output logic [RW-1:0]    c_irob,
    output logic             f_v,                // a load or a store with an exception, likewise: its place, the address
    output logic [RW-1:0]    f_rob,
    output logic [63:0]      f_va,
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
    // the data side's translation, a page looked up (M4_VAG); the store queue, the scalar loads (M4_VLSU)
    input  logic             tr,
    input  logic             sv39,
    input  logic             um,
    input  logic             sum,
    input  logic             mxr,
    input  logic             tlb_fl,
    output logic             vt_v,
    output logic [63:12]     vt_vpn,
    output logic [RW-1:0]    vt_rob,
    input  logic             vt_done,
    input  logic [VA-1:12]   vt_dvpn,
    input  logic [PAW-1:12]  vt_ppn,
    input  logic [6:0]       vt_perm,
    input  logic [SQW-1:0]   sq_head,
    input  logic [SQW-1:0]   sq_rd,
    input  logic             sq_tk,
    output logic             dr_hold,
    output logic [MW-1:0]    mt,
    input  logic [11:6]      x_ln,
    input  logic [MW-1:0]    x_mt,
    output logic             x_cf,
    output logic             rel,
    // M4_DMISS and the L2 (M4_VLSU)
    output logic             pb_v,
    output logic [PAW-1:6]   pb_line,
    output logic             pb_st,
    input  logic             pb_rdy,
    input  logic             pb_done,
    input  logic             rd_v,
    input  logic [PAW-1:6]   rd_line,
    output logic             d_ok,
    output logic             v_v,
    output logic             v_we,
    output logic [PAW-1:6]   v_line,
    output logic [1:0]       v_b0,
    output logic [1:0]       v_b1,
    output logic             v_full,
    input  logic             v_rdy,
    input  logic             v_wpop,
    output logic [127:0]     v_wd,
    output logic [15:0]      v_wbe,
    input  logic             rv_v,
    input  logic [127:0]     rv_d,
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
    typedef struct packed { logic [31:7] i; logic m, st, x; logic [RW-1:0] rob; logic [IDXW-1:0] idx; } ea_t;
    (* ram_style = "distributed" *) logic [$bits(ea_t)-1:0] a_m [NE];
    (* ram_style = "distributed" *) logic [63:0]   x_m [NE];
    (* ram_style = "distributed" *) logic [VW+1:0] v_m [NE];      // an AVL: {more than VLEN, its low bits}
    logic [NE-1:0] xr;                                            // the operand is there
    always_ff @(posedge clk) begin
        if (d_v && q_f1) a_m[tail[EW-1:0]] <= {d_inst, d_mem, d_st, d_x, d_rob, d_idx};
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
    logic          vz, r0_o;                     // vstart is 0; r0 is the oldest one
    logic          g_rdy, n_v;                   // M4_VAG takes one; vl and vstart as it says (n_vl, n_vst)
    logic [VW:0]   n_vl;
    logic [VW-1:0] n_vst, m_i;
    logic          m_b, cl_v, cl_exc;            // (cl_*: the completions of what is no load or store)
    logic [RW-1:0] cl_rob;
    logic          lb_v, lb_pop, sb_v, sb_f, sb_l, sb_fe, sb_fl, sb_rdy;
    logic [127:0]  lb_d, sb_d;
    logic [15:0]   sb_be;
    logic [3:0]    sb_r;
    vst_t          v_s, n_s;                     // the state after the last one; after r0
    logic [VW-1:0] vst;                          // vstart

    always_ff @(posedge clk) if (!r0_v || go) begin r0 <= ea_t'(a_m[ra[EW-1:0]]); r0_e <= ra[EW-1:0]; end

    // what the unit gets
    typedef struct packed {
        logic [5:0]   op;
        logic [1:0]   sew;
        logic [4:0]   vd, vs1, vs2;
        logic         mem, st, sx, im, iz, vm, mad, xs, cfg;    // (im: x is vs1's number, iz: not sign-extended)
        logic [VW:0]  vl;
    } eb_t;
    eb_t           b;
    logic          r_cfg;
    assign r_cfg = &r0.i[14:12] && !r0.m;

    always_comb begin : dec
        logic [2:0]  f3, lm;
        logic [5:0]  f6;
        logic [4:0]  vd, vs1, vs2;
        logic        vm, cmp, al, vv, vx, vi, mb;
        logic [2:0]  fm;                         // the forms it has: {vi, vx, vv}
        logic [1:0]        eew;
        logic signed [4:0] el;
        logic              whole, mask;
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
        // loads and stores: eew the elements' size, el the log2 of the registers used
        eew = '0; el = '0; whole = 1'b0; mask = 1'b0;
        if (r0.m) begin
            eew   = {f3[2] && f3[1], f3[2] && f3[0]};                        // 000 8, 101 16, 110 32, 111 64
            whole = vs2 == 5'b01000; mask = vs2 == 5'b01011;
            el    = $signed({{2{v_s.t[2]}}, v_s.t[2:0]}) + $signed({3'd0, eew}) - $signed({3'd0, v_s.t[4:3]});
            b     = '0;
            b.op = 6'd13; b.sew = eew; b.vd = vd; b.sx = 1'b1; b.vm = vm; b.mem = 1'b1; b.st = r0.st;
            b.vl = whole ? (VW+1)'({r0.i[31:29], 5'd0} + 8'd32) >> eew : mask ? (VW+1)'((v_s.vl + 9'd7) >> 3) : v_s.vl;
            if (whole && (&r0.i[31:29])) b.vl = (VW+1)'(VLEN) >> eew;
            lm   = whole ? r0.i[31:29] : (mask || el <= 0) ? 3'd0 : {el[1:0] == 2'd3, el[1], 1'b1};
            ok   = r0.i[28:26] == 3'd0 && (whole ? vm && (r0.i[31:29] == 3'd0 || r0.i[31:29] == 3'd1 || r0.i[31:29] == 3'd3 || (&r0.i[31:29])) && (!r0.st || f3 == 3'd0)
                                                 : !v_s.vill && r0.i[31:29] == 3'd0 && (mask ? vm && f3 == 3'd0 : vs2 == 5'd0 && el >= -5'sd3 && el <= 5'sd3)) &&
                   (vd[2:0] & lm) == 3'd0 && (vm || r0.st || vd != 5'd0);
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
    assign go = r0_v && !hold && !bad && (!r0.x || xr[r0_e]) && (r_cfg || vz || r0_o) && (!r0.m || g_rdy);
    // (registers: r0 stays the oldest once it is, vstart is written with nothing here, or goes to 0)
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin vz <= 1'b0; r0_o <= 1'b0; end
        else begin
            vz   <= vst == '0;
            r0_o <= r0_v && ip[EW-1:0] == r0_e && !go && !k && !kq;
        end

    (* ram_style = "distributed" *) logic [$bits(eb_t)-1:0] b_m [NE];
    (* ram_style = "distributed" *) logic [IDXW-1:0]        b_x [NE];
    (* ram_style = "distributed" *) logic [$bits(vst_t)-1:0] b_st [NE];
    logic          sv, sv_q;                     // vsetvl's write (or the reset's) into the last entry
    logic [EW-1:0] rl;                           // the last one looked at
    vst_t          s_s;
    assign rl = rp[EW-1:0] - EW'(1);
    // (an illegal one's too: nobody reads them, rp stays at it)
    always_ff @(posedge clk) begin
        if (go) begin b_m[r0_e] <= b; b_x[r0_e] <= r0.idx; end
        if (sv_q)    b_st[rl]   <= v_s;
        else if (go) b_st[r0_e] <= n_s;
    end

    ptr_t tail_n;
    assign tail_n = kf ? cp : kv ? ckt[kck] : tail + ptr_t'(d_v && d_tk);
    logic mt_rm;                                 // M4_VLSU's table has room
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            tail <= '0; cp <= '0; rp <= '0; ra <= '0; r0_v <= 1'b0; kq <= 1'b0; kq2 <= 1'b0; q_f1 <= 1'b0;
            cl_v <= 1'b0; bad <= 1'b0; sv_q <= 1'b1;
        end else begin
            tail <= tail_n;
            q_f1 <= ptr_t'(tail_n - ip) < ptr_t'(NE - 1) && mt_rm;   // (the last one that went keeps its place: b_st)
            cp   <= cp + ptr_t'(cmt_n);
            kq   <= k;
            kq2  <= kq;
            sv_q <= sv;
            cl_v <= go && !hold && (!ok || !(r_cfg || b.xs || b.mem));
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
        cl_rob <= r0.rob;
        cl_exc <= !ok;
        if (go && !ok) begin c_inst <= {r0.i, r0.m ? {1'b0, r0.st, 5'b00111} : 7'b1010111}; c_irob <= r0.rob; end
    end
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n)        v_s <= '{vill: 1'b1, t: '0, vl: '0};
        else if (sv)       v_s <= s_s;
        else if (kq2)      v_s <= vst_t'(b_st[rl]);
        else if (go)       v_s <= n_s;                                // (an illegal one's n_s is v_s)

    //-----------------------------------------------------------------------
    // to the unit
    //-----------------------------------------------------------------------
    eb_t           h;
    logic          h_v, pop, snd;                // the oldest has been looked at; it leaves; it is given
    logic          xs_s, xs_b, xs_dr;            // vmv.x.s given (the oldest); in the unit; its value for nobody
    logic          o_v, o_rdy, vu_e, ls_e;
    logic [VW-1:0] o_vst;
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
            o_vst <= !h.mem ? '0 : n_v ? n_vst : vst;
            if (h.mem && n_v) o.vl <= n_vl;
            o_x <= h.im ? {{59{h.vs1[4] && !h.iz}}, h.vs1} : x_m[ip[EW-1:0]];
        end
        if (!xs_s && !xs_b) fx_idx <= b_x[ip[EW-1:0]];
        if (r_v) x_d <= r_d;
    end
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) idle <= 1'b0;
        else        idle <= ip == tail && !(d_v && d_tk) && !k && !hold && !o_v && !snd && vu_e && ls_e && !sv && !sv_q;

    M4_VU #(.VLEN(VLEN), .NL(NL)) u_vu (
        .clk(clk), .rst_n(rst_n), .in_v(o_v), .in_rdy(o_rdy), .in_op(o.op), .in_sew(o.sew), .in_vd(o.vd), .in_vs1(o.vs1), .in_vs2(o.vs2),
        .in_sx(o.sx), .in_x(o_x), .in_vl(o.vl), .in_vst(o_vst), .in_vm(o.vm), .in_mad(o.mad), .in_xs(o.xs), .in_mem(o.mem), .in_st(o.st), .idle(vu_e), .*, .r_v(r_v), .r_d(r_d));

    //-----------------------------------------------------------------------
    // loads and stores
    //-----------------------------------------------------------------------
    logic            g_c, g_x, g_r, g_old, a_v, a_none, a_vm;         // M4_VAG's completion
    logic [4:0]      g_cz;
    logic [RW-1:0]   g_rob;
    logic [PAW-1:12] a_p0, a_p1;
    logic [11:0]     a_off;
    logic [7:0]      a_rem;
    ptr_t            r0_p, wp;                   // r0's place with the ring's bit; the commits told so far
    logic [NE-1:0]   mm;                         // loads and stores
    (* ram_style = "distributed" *) logic [MW-1:0] mt_m [NE];
    logic            c_mv;
    assign r0_p = ip + ptr_t'(EW'(r0_e - ip[EW-1:0]));
    // (the completions of this queue's own first)
    assign g_r     = !cl_v;
    assign c_v     = cl_v || g_c;
    assign c_rob   = cl_v ? cl_rob : g_rob;
    assign c_exc   = cl_v ? cl_exc : g_x;
    assign c_cause = cl_v ? 5'd2 : g_cz;
    assign c_mv    = wp != cp && mm[wp[EW-1:0]];
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n)        wp <= '0;
        else if (wp != cp) wp <= wp + ptr_t'(1);
    always_ff @(posedge clk) if (d_v && q_f1) begin mt_m[tail[EW-1:0]] <= mt; mm[tail[EW-1:0]] <= d_mem; end
    M4_VAG #(.PAW(PAW), .VLEN(VLEN), .RW(RW), .PW(EW + 1)) u_vag (
        .clk(clk), .rst_n(rst_n), .in_v(go && ok && r0.m), .in_rdy(g_rdy), .in_e(r0_p), .in_rob(r0.rob), .in_st(r0.st), .in_vm(b.vm), .in_sew(b.sew),
        .in_vl(b.vl), .in_vst(vst), .in_x(x_m[r0_e]), .kq(kq), .ip(ip), .tail(tail), .alone(vu_e && !o_v && g_old), .m_i(m_i), .m_b(m_b),
        .tr(tr), .sv(sv39), .um(um), .sum(sum), .mxr(mxr), .tlb_fl(tlb_fl),
        .vt_v(vt_v), .vt_vpn(vt_vpn), .vt_rob(vt_rob), .vt_done(vt_done), .vt_dvpn(vt_dvpn), .vt_ppn(vt_ppn), .vt_perm(vt_perm),
        .a_v(a_v), .a_none(a_none), .a_vm(a_vm), .a_p0(a_p0), .a_p1(a_p1), .a_off(a_off), .a_rem(a_rem),
        .n_v(n_v), .n_vl(n_vl), .n_vst(n_vst), .n_clr(pop && h.mem),
        .c_v(g_c), .c_rdy(g_r), .c_exc(g_x), .c_cause(g_cz), .c_rob(g_rob), .f_v(f_v), .f_rob(f_rob), .f_va(f_va)
    );
    M4_VLSU #(.PAW(PAW), .VLEN(VLEN), .SQW(SQW), .CW(CW), .MW(MW), .NM(2**(MW-1))) u_lsu (
        .clk(clk), .rst_n(rst_n), .d_v(d_v && d_tk && d_mem), .d_st(d_st), .d_sqt(d_sqt), .d_ck(d_ck), .d_ckid(d_ckid), .d_cko(d_cko), .mt(mt), .room_n(mt_rm),
        .kv(kv), .kck(kck), .kf(kf), .kf_mt(cp != tail ? mt_m[cp[EW-1:0]] : mt), .kq(kq), .c_v(c_mv),
        .a_v(a_v), .a_none(a_none), .a_vm(a_vm), .a_p0(a_p0), .a_p1(a_p1), .a_off(a_off), .a_rem(a_rem), .a_old(g_old), .idle(ls_e),
        .sq_head(sq_head), .sq_rd(sq_rd), .sq_tk(sq_tk), .dr_hold(dr_hold), .x_ln(x_ln), .x_mt(x_mt), .x_cf(x_cf), .rel(rel),
        .pb_v(pb_v), .pb_line(pb_line), .pb_st(pb_st), .pb_rdy(pb_rdy), .pb_done(pb_done), .rd_v(rd_v), .rd_line(rd_line), .d_ok(d_ok),
        .v_v(v_v), .v_we(v_we), .v_line(v_line), .v_b0(v_b0), .v_b1(v_b1), .v_full(v_full), .v_rdy(v_rdy), .v_wpop(v_wpop), .v_wd(v_wd), .v_wbe(v_wbe),
        .rv_v(rv_v), .rv_d(rv_d),
        .ld_v(o_v && o_rdy && o.mem && !o.st && {1'b0, o_vst} < o.vl), .ld_r(o_x[3:0]), .ld_f(VW'(o_vst << o.sew)), .ld_l(VW'((o.vl << o.sew) - (VW+1)'(1))),
        .lb_v(lb_v), .lb_d(lb_d), .lb_pop(lb_pop), .sb_v(sb_v), .sb_d(sb_d), .sb_be(sb_be), .sb_r(sb_r), .sb_f(sb_f), .sb_l(sb_l), .sb_fe(sb_fe), .sb_fl(sb_fl), .sb_rdy(sb_rdy)
    );

`ifdef M4_TRACE
    // +vmem: what the vector loads and stores do, cycle by cycle
    int vcyc;
    always_ff @(posedge clk) begin
        vcyc <= rst_n ? vcyc + 1 : 0;
        if ($test$plusargs("vmem") && rst_n && (d_v && d_tk && d_mem || kv || kf || c_mv || a_v || (vt_v && vcyc % 16 == 0) || vt_done || pb_v || v_v || c_v || (pop && h.mem) || x_cf || vcyc % 1024 == 0))
            $display("%0d tail %0d ip %0d cp %0d | d %b st %b kv %b kf %b | go %b r0 %0d m %b ok %b | g1 %b g2 %b t %b s %0d e %0d a %h vt %b %h done %b c %b exc %b rob %0d | a %b none %b off %h rem %h | mh %0d ma %0d mc %0d mt %0d pt %0d %0d fin %b kn %b st %b | pb %b %h %b v %b %b rdy %b wn %0d | pop %b st %b vst %0d vl %0d vu_e %b lq %0d %0d sq %0d %0d sqh %0d %0d hold %b xcf %b | seq fn %0d c %b l %b s %b lk %0d kl %0d vd %0d lb %b dt %0d %0d",
                vcyc, tail, ip, cp, d_v && d_tk && d_mem, d_st, kv, kf, go, r0_e, r0.m, ok, u_vag.g1_v, u_vag.g2_v, u_vag.t_v, u_vag.s, u_vag.t.e, u_vag.t_a, vt_v, {vt_vpn,12'd0}, vt_done, c_v, c_exc, c_rob,
                a_v, a_none, a_off, a_rem, u_lsu.mh, u_lsu.ma, u_lsu.mc, mt, u_lsu.pt[0], u_lsu.pt[1], u_lsu.fin, u_lsu.kn, u_lsu.st, pb_v, pb_line, pb_st, v_v, v_we, v_rdy, u_lsu.wn,
                pop && h.mem, h.st, vst, h.vl, vu_e, u_lsu.lqt, u_lsu.lqh, u_lsu.qt, u_lsu.qh, sq_head, sq_rd, dr_hold, x_cf,
                u_vu.u_seq.fn, u_vu.u_seq.c_v, u_vu.u_seq.l_v, u_vu.u_seq.s_v, u_vu.u_seq.lk, u_vu.u_seq.lc.kl, u_vu.u_seq.lc.vd, lb_v, u_lsu.dt, u_lsu.dhp);
    end
`endif

    //-----------------------------------------------------------------------
    // the CSRs, vsetvl
    //-----------------------------------------------------------------------
    logic [1:0]  vxrm;
    logic        vxsat;
    logic        v_z;                            // a vset*, a load or a store has left: vstart 0 (r0_o is not up before)
    always_ff @(posedge clk or negedge rst_n) if (!rst_n) v_z <= 1'b0; else v_z <= pop && (h.cfg || h.mem);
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
        else if (sv || v_z) vst <= '0;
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
