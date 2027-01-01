`timescale 1ns/1ps
//---------------------------------------------------------------------------
// M4_SER : what runs at the ROB head alone (P1 S2.3)
//
// The serial µops: LR, SC, the AMOs, cbo.zero, fence, fence.i. D1 gives each a
//   group of its own, and nothing is dispatched after it (the core's ser_b)
//   until it is done, so it is here alone: one register for it.
//     d_*   at dispatch: what it is
//     m_v   its address and data, through the memory queue as a store's (in
//           the core's store pipe registers; a fence has none)
//   It waits until it is the ROB's head and the store queue is empty (the
//   stores before it written into the D$ or answered by their device), then
//     fence            is done
//     atomics, zero    go to the D$'s write side (at_*, M4_DMISS)
//     fence.i          the D$ written back (cl_*), the I$ emptied (iv_*), then
//                      c_fi: completed as a mispredicted jump to the pc after
//                      it, so that what was fetched behind it is dropped
//     the system µops  go to M4_SYS (x_*, P1 S3.1; a CSR's rs1 came as an atomic's data),
//                      then in_v for rd (it completes nothing), and c_fi with c_mp: whether
//                      what follows is fetched again
//   An atomic's or cbo.zero's page (P1 S3.2) comes from the core's store pipe a cycle
//   after its address (r_*); if its look-up missed the DTLB, the core looks it up again (tw_v,
//   with c_tv, c_rob) until it is there. It does not begin before that (s_tw)
//   An atomic or cbo.zero outside the cacheable memory is an access fault (P1 S3.3): no device does one
//   An exception (a misaligned atomic, cbo.zero without the right, what M4_SYS says): c_exc,
//   the cause and mtval; nothing was done. act: from the cycle it began until its commit (also
//   a device's load's): no interrupt is taken then; hold: an interrupt waits, nothing begins
//   Done (not those with c_fi): in_v, a result through the load pipe (M4_LDP's M2), as
//   a load's hit: the register written, the µop completed. Nothing else is in
//   the load pipe then.
//
// An uncached load (a device's): it runs through the load pipe as any, and is
//   taken back (the core's k_v) when its address shows what it is: u_req. The
//   oldest such load is kept here. At the ROB's head, the store queue empty,
//   the device is read once (ul_*); then a release (u_rel) lets the load run
//   again, and in M1 it takes the value (in_l). A release after that too, for
//   the ones not kept.
//
// The kill: a restore drops the serial µop (it is younger than every branch) and
// an uncached load younger than the branch; a flush both. Neither has begun
// then: what has begun is the ROB's head.
//---------------------------------------------------------------------------
module M4_SER
    import M4_PKG::*;
#(
    parameter int PAW  = 40,
    parameter int RW   = 6,
    parameter int LTW  = 8,                      // the load pipe's tag
    parameter int CW   = 3,
    parameter int FW   = 5
)(
    input  logic             clk,
    input  logic             rst_n,
    // dispatch
    input  logic             d_v,
    input  logic             d_mem,              // an atomic or cbo.zero (its operands come later)
    input  logic             d_fi,               // fence.i (else, without d_mem, fence)
    input  logic             d_ve,               // it waits until the vector unit is empty (P2 V1.3)
    input  logic             v_e,                // the vector unit is empty
    input  logic             d_sy,               // a system µop (M4_SYS's)
    input  logic [2:0]       d_yop,
    input  logic [31:0]      d_inst,
    input  logic [3:0]       d_op,
    input  logic             d_w,                // a word
    input  logic [RW-1:0]    d_rob,
    input  logic [LTW-1:0]   d_tag,
    input  logic [VA-1:1]    d_next,             // the pc after it
    input  logic [CW-1:0]    d_ck,
    input  logic [FW-1:0]    d_ftq,
    // the operands, as a store's
    input  logic             m_v,
    input  logic             m_ma,               // misaligned
    input  logic [63:0]      m_va,
    input  logic [PAW-1:3]   m_pa,
    input  logic [7:0]       m_be,
    input  logic [63:0]      m_data,
    input  logic             m_tr,               // through the DTLB: its page comes on r_*
    input  logic [1:0]       m_tg,               // a trigger is on its address: {for stores, for loads} (P1 S3.4)
    input  logic [1:0]       m_flt,              // its address is none ({an access fault, a page fault})
    input  logic             r_v,
    input  logic             r_tm,               // not yet: a miss of the DTLB
    input  logic [1:0]       r_flt,              // {an access fault, a page fault}
    input  logic [PAW-1:12]  r_ppn,
    output logic             tw_v,               // to be looked up again
    output logic             s_tr,               // the µop here has an address
    // the ROB's head; the store queue empty (registers)
    input  logic             head_v,
    input  logic [RW-1:0]    head_rob,
    input  logic             sq_e,
    // a restore, a flush
    input  logic             kv,
    input  logic [RW-1:0]    kr,
    input  logic [RW-1:0]    knb,
    input  logic             kf,
    // the atomics: M4_DMISS
    output logic             at_v,               // until at_done
    output logic [3:0]       at_op,
    output logic             at_w,
    output logic [PAW-1:3]   at_pa,
    output logic [7:0]       at_be,
    output logic [63:0]      at_data,
    input  logic             at_done,
    input  logic [63:0]      at_q,               // (with at_done) the old value, or an SC's 0 / 1
    // the system µops: M4_SYS (rs1 in at_data)
    output logic             x_v,                // until x_done (vsetvl's, Y_VELS's rs1 in c_tv, rs2 in at_data)
    output logic [2:0]       x_op,
    output logic [31:0]      x_inst,
    input  logic             x_done,
    input  logic [63:0]      x_q,
    input  logic             x_exc,
    input  logic             x_rf,
    input  logic [VA-1:1]    x_pc,
    input  logic [4:0]       x_cause,            // (Y_VELS: M4_VELS's; its address, or an illegal one)
    input  logic             x_ill,
    input  logic [63:0]      x_tv,
    input  logic             cbze,               // cbo.zero is allowed
    // interrupts
    input  logic             hold,
    input  logic             cmt,                // a commit
    output logic             act,
    // an exception
    output logic             c_exc,
    output logic [4:0]       c_cause,
    output logic [63:0]      c_tv,
    // fence.i
    output logic             cl_v,               // the D$ written back, until cl_done
    input  logic             cl_done,
    output logic             iv_v,               // the I$ emptied, until iv_done
    input  logic             iv_done,
    output logic             c_fi,
    output logic             c_mp,               // fetched again, from c_next
    output logic [RW-1:0]    c_rob,
    output logic [VA-1:1]    c_next,
    output logic [VA-1:1]    c_nx,               // the pc after it
    output logic [CW-1:0]    c_ck,
    output logic [FW-1:0]    c_ftq,
    // the uncached loads
    input  logic             u_req,
    input  logic [RW-1:0]    u_rob,
    input  logic [PAW-1:0]   u_pa,
    input  logic [1:0]       u_size,
    input  logic             u_sgn,
    input  logic             l1_v,               // the load in M1
    input  logic [RW-1:0]    l1_rob,
    input  logic             lo_v,               // a load's result written
    input  logic [RW-1:0]    lo_rob,
    output logic             u_rel,
    output logic             ul_v,               // until ul_done
    output logic [PAW-1:0]   ul_pa,
    output logic [1:0]       ul_size,
    input  logic             ul_done,
    input  logic [63:0]      ul_data,            // the 8 bytes around it
    // into the load pipe
    output logic             in_v,
    output logic             in_l,
    output logic [63:0]      in_d,
    output logic [LTW-1:0]   in_tag,
    output logic             done                // the dispatch may go on (2 cycles after in_v)
);
    //-----------------------------------------------------------------------
    // the serial µop
    //-----------------------------------------------------------------------
    typedef enum logic [3:0] { S_IDLE, S_OPND, S_HEAD, S_AT, S_CL, S_IV, S_SYS, S_IN, S_FI, S_EX } st_t;
    st_t            st;
    logic           s_fi, s_mem, s_sy, s_ma, hq, d1, go, u_go, s_zb;
    logic           s_tg;                        // a trigger fires: before every other exception but its own right
    logic           s_ve;
    logic           s_tw, s_x;                   // waits for its page; an exception
    logic [1:0]     s_flt;
    assign s_tr = s_mem && !s_sy;
    assign s_x  = s_zb || s_tg || s_ma || (|s_flt) || uncached(at_pa[39:31]);
    assign s_zb = at_op == AT_ZERO && !cbze;
    // (not in a flush's cycle: the line may have fallen right after the ROB took its interrupt)
    assign go   = st == S_HEAD && hq && sq_e && !hold && !kf && !s_tw && (!s_ve || v_e);
    logic [RW-1:0]  s_rob;
    logic [63:0]    s_q;
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            st <= S_IDLE; hq <= 1'b0; at_v <= 1'b0; cl_v <= 1'b0; iv_v <= 1'b0; d1 <= 1'b0; done <= 1'b0; x_v <= 1'b0; act <= 1'b0; s_tw <= 1'b0; tw_v <= 1'b0;
        end else begin
            // (a cycle behind the head: sq_e then counts the stores committed with it)
            hq   <= head_v && head_rob == s_rob && (st == S_HEAD || st == S_OPND);
            act  <= (act && !cmt && !kf) || go || u_go;
            d1   <= in_v && !(s_sy && c_mp);     // (fetched again: the restore lets the dispatch go on)
            done <= d1;
            case (st)
                S_IDLE: if (d_v) st <= d_mem ? S_OPND : S_HEAD;
                S_OPND: if (m_v) st <= S_HEAD;
                S_HEAD: if (go) begin
                            st   <= s_sy ? S_SYS : s_mem ? (s_x ? S_EX : S_AT) : s_fi ? S_CL : S_IN;
                            x_v  <= s_sy;
                            at_v <= s_mem && !s_sy && !s_x;
                            cl_v <= s_fi;
                        end
                S_SYS:  if (x_done) begin x_v <= 1'b0; st <= x_exc ? S_EX : S_IN; end
                S_IN:   st <= s_sy ? S_FI : S_IDLE;
                S_AT:   if (at_done) begin at_v <= 1'b0; st <= S_IN; end
                S_CL:   if (cl_done) begin cl_v <= 1'b0; iv_v <= 1'b1; st <= S_IV; end
                S_IV:   if (iv_done) begin iv_v <= 1'b0; st <= S_FI; end
                default: st <= S_IDLE;                                   // S_FI, S_EX
            endcase
            if (st == S_OPND && m_v)     s_tw <= m_tr && s_tr;
            else if (r_v && !r_tm)       s_tw <= 1'b0;
            tw_v <= st == S_HEAD && s_tw && ((r_v && r_tm) || (tw_v && !r_v));
            if (kv || kf) begin st <= S_IDLE; hq <= 1'b0; tw_v <= 1'b0; s_tw <= 1'b0; end
        end
    always_ff @(posedge clk) begin
        if (st == S_IDLE) begin
            s_mem <= d_mem; s_fi <= d_fi; s_rob <= d_rob; at_op <= d_op; at_w <= d_w; in_tag <= d_tag;
            s_ve <= d_ve; s_sy <= d_sy; x_op <= d_yop; x_inst <= d_inst; c_mp <= d_fi; c_next <= d_next; c_nx <= d_next; c_ck <= d_ck; c_ftq <= d_ftq;
        end
        if (st == S_OPND) begin c_tv <= m_va; s_ma <= m_ma && at_op != AT_ZERO && !s_sy; at_pa <= m_pa; at_be <= m_be; at_data <= m_data; s_flt <= m_flt;
            s_tg <= !s_sy && ((m_tg[1] && at_op != AT_LR) || (m_tg[0] && at_op != AT_SC && at_op != AT_ZERO)); end
        if (st == S_HEAD && s_tw && r_v && !r_tm) begin at_pa[PAW-1:12] <= r_ppn; s_flt <= r_flt; end
        s_q <= at_done ? at_q : x_done ? x_q : 64'd0;
        if (x_done) begin c_mp <= x_rf; c_next <= x_pc; end
        if (st == S_HEAD) c_cause <= (s_sy || s_zb) ? 5'd2 : s_tg ? (at_op == AT_LR ? 5'd25 : (at_op == AT_SC || at_op == AT_ZERO) ? 5'd26 : 5'd27) : s_ma ? (at_op == AT_LR ? 5'd4 : 5'd6) :
                                     s_flt[0] ? (at_op == AT_LR ? 5'd13 : 5'd15) : (at_op == AT_LR ? 5'd5 : 5'd7);
        if (st == S_HEAD && ((s_sy && x_op != Y_VSET && x_op != Y_VELS) || s_zb)) c_tv <= {32'd0, x_inst};
        if (st == S_SYS && x_done && x_op == Y_VELS) begin c_cause <= x_cause; if (x_exc) c_tv <= x_ill ? {32'd0, x_inst} : x_tv; end
    end
    assign in_v  = st == S_IN;
    assign c_fi  = st == S_FI;
    assign c_exc = st == S_EX;
    assign c_rob = s_rob;

    //-----------------------------------------------------------------------
    // the uncached load
    //-----------------------------------------------------------------------
    logic           u_v, u_bsy, u_rdy, uhq, u_al, u_new;
    logic [RW-1:0]  u_r;
    logic           u_sg;
    logic [63:0]    u_w, u_d;
    // (its age against the ROB's head: an older one takes the place of one not begun)
    assign u_new = u_req && !u_bsy && (!u_v || (u_rob - head_rob) < (u_r - head_rob));
    logic u_kl, u_end;
    assign u_kl  = kf || (kv && (u_r - kr - RW'(1)) < knb);
    assign u_go  = uhq && sq_e && !u_bsy && !hold && !kf;
    assign u_end = lo_v && u_rdy && lo_rob == u_r;
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin u_v <= 1'b0; u_bsy <= 1'b0; u_rdy <= 1'b0; uhq <= 1'b0; ul_v <= 1'b0; u_al <= 1'b0; u_rel <= 1'b0; end
        else begin
            uhq   <= u_v && !u_bsy && head_v && head_rob == u_r && !u_kl;
            u_al  <= ul_v && ul_done;
            u_rel <= u_al || u_end;
            if (u_new)                         u_v <= 1'b1;
            else if (u_end || (u_v && u_kl))   u_v <= 1'b0;
            if (u_go) begin u_bsy <= 1'b1; ul_v <= 1'b1; end
            else begin
                if (ul_done) ul_v  <= 1'b0;
                if (u_end)   u_bsy <= 1'b0;
            end
            if (u_al)       u_rdy <= 1'b1;
            else if (u_end) u_rdy <= 1'b0;
        end
    always_ff @(posedge clk) begin
        logic [63:0] s;
        if (u_new) begin u_r <= u_rob; ul_pa <= u_pa; ul_size <= u_size; u_sg <= u_sgn; end
        if (ul_done) u_w <= ul_data;
        s = u_w >> {ul_pa[2:0], 3'b000};
        if (u_al)
            case (ul_size)
                2'd0:    u_d <= {{56{u_sg & s[7]}},  s[7:0]};
                2'd1:    u_d <= {{48{u_sg & s[15]}}, s[15:0]};
                2'd2:    u_d <= {{32{u_sg & s[31]}}, s[31:0]};
                default: u_d <= s;
            endcase
    end
    assign in_l = u_rdy && l1_v && l1_rob == u_r;
    assign in_d = u_rdy ? u_d : s_q;             // (never both: a serial µop has no load before it left)

`ifndef SYNTHESIS
    always_ff @(posedge clk) if (rst_n) begin
        if (d_v && st != S_IDLE)             $error("M4_SER: a serial uop dispatched behind another");
        if (in_v && (l1_v || u_v))           $error("M4_SER: a result into the load pipe in use");
        if ((kv || kf) && st >= S_AT)        $error("M4_SER: killed after it began");
        if (u_kl && u_bsy)                   $error("M4_SER: an uncached load killed after it began");
    end
`endif
endmodule
