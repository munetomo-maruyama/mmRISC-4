`timescale 1ns/1ps
//---------------------------------------------------------------------------
// M4_VU : the vector unit behind its front end: the sequencer, the lanes and M4_VPERM (P2 V1.2; Plan/P2.md 2.1)
//         The memory side (lb_*, sb_*: P2 V2) is M4_VSEQ's
//---------------------------------------------------------------------------
module M4_VU #(
    parameter int VLEN = 256,
    parameter int NL   = 2
)(
    input  logic          clk,
    input  logic          rst_n,
    input  logic          in_v,               // M4_VSEQ's
    output logic          in_rdy,
    input  logic [6:0]    in_op,
    input  logic [5:0]    in_fx,
    input  logic [1:0]    vxrm,
    output logic          v_sat,              // an element was saturated
    input  logic [1:0]    in_sew,
    input  logic [4:0]    in_vd,
    input  logic [4:0]    in_vs1,
    input  logic [4:0]    in_vs2,
    input  logic          in_sx,
    input  logic [63:0]   in_x,
    input  logic [$clog2(VLEN):0]   in_vl,
    input  logic [$clog2(VLEN)-1:0] in_vst,
    input  logic          in_vm,
    input  logic          in_mad,
    input  logic          in_xs,
    input  logic          in_mem,
    input  logic          in_st,
    output logic          idle,
    input  logic [$clog2(VLEN)-1:0] m_i,
    output logic          m_b,
    input  logic          lb_v,
    input  logic [64*NL-1:0] lb_d,
    output logic          lb_pop,
    input  logic          sb_rdy,
    output logic          sb_v,
    output logic [64*NL-1:0] sb_d,
    output logic [8*NL-1:0]  sb_be,
    output logic [$clog2(8*NL)-1:0] sb_r,
    output logic          sb_f,
    output logic          sb_l,
    output logic          sb_fe,
    output logic          sb_fl,
    input  logic          xr_v,               // M4_VELS's (P2 V4)
    input  logic          xr_s,
    input  logic [4+$clog2(VLEN/(64*NL)):0] xr_a,
    input  logic [8*NL-1:0] xr_t,
    input  logic [$clog2(8*NL)-1:0] xr_r,
    input  logic          xr_f,
    input  logic          ew_v,
    input  logic [4+$clog2(VLEN/(64*NL)):0] ew_a,
    input  logic [8*NL-1:0] ew_t,
    output logic          r_v,
    output logic [63:0]   r_d
);
    localparam int AW = 5 + $clog2(VLEN / (64 * NL));
    logic          o_v [NL], o_ac [NL], o_sx [NL], w_v [NL];
    logic [6:0]    o_op [NL];
    logic [1:0]    o_sew [NL], o_es [NL];
    logic [14:0]   o_f [NL];
    localparam int HW = $clog2(2 * NL);
    logic [HW-1:0] o_h1 [NL], o_h2 [NL];
    logic [64*NL-1:0] q1, q2;                 // the operands of a beat, for all lanes
    logic [32*NL-1:0] n_o;                    // what the lanes narrow
    logic [4*NL-1:0]  ns_o;
    logic [NL-1:0]    ws;
    always_ff @(posedge clk or negedge rst_n) if (!rst_n) v_sat <= 1'b0; else v_sat <= |ws;
    logic [AW-1:0] o_vd [NL], o_vs1 [NL], o_vs2 [NL], o_vs3 [NL], w_vd [NL];
    logic [63:0]   o_x [NL], w_d [NL];
    logic [7:0]    o_en [NL], o_m [NL], w_be [NL], w_c [NL];
    logic [3:0]    o_t [NL], w_t [NL];
    logic          os_v [NL], ol_v [NL];
    logic [AW-1:0] os_a [NL], ol_a [NL];
    logic [63:0]   s_d [NL], ol_d [NL];
    logic [7:0]    ol_be [NL];

    localparam int KW = $clog2(VLEN) - $clog2(8*NL);
    logic          pm_st, pm_sx, pm_m, pm_busy, pr_v, pr_m, pw_v, pw_m, px_e;
    logic [4:0]    pm_op, pm_vd, pm_vs1, pm_vs2;
    logic [5:0]    pm_fx;
    logic [1:0]    pm_sew, pr_sew, pw_sew;
    logic [63:0]   pm_x, px_d;
    logic [KW-1:0] pm_kl, pr_k, pw_k;
    logic [8*NL-1:0] pm_tl, pr_t, pw_t;
    logic [AW-1:0] pr_a, pw_a;
    logic [64*NL-1:0] pw_d;
    M4_VPERM #(.VLEN(VLEN), .NL(NL)) u_pm (
        .clk(clk), .rst_n(rst_n), .st(pm_st), .i_op(pm_op), .i_fx(pm_fx), .i_sew(pm_sew), .i_vd(pm_vd), .i_vs1(pm_vs1), .i_vs2(pm_vs2), .i_sx(pm_sx), .i_x(pm_x),
        .i_kl(pm_kl), .i_tl(pm_tl), .i_m(pm_m), .busy(pm_busy), .rd(sb_d), .en(sb_be), .*);

    M4_VSEQ #(.VLEN(VLEN), .NL(NL)) u_seq (.w_v(w_v[0]), .w_vd(w_vd[0]), .w_t(w_t[0]), .*);
    for (genvar g = 0; g < NL; g++) begin : g_ln
        // the narrow beat's halves come from the lanes one after the other: words 2g and 2g + 1 of it
        logic [63:0] n_i;
        logic [7:0]  ns_i;
        for (genvar j = 0; j < 2; j++) begin : g_h
            assign n_i[32*j +: 32] = n_o[32*((2*g + j) % NL) +: 32];
            assign ns_i[4*j +: 4]  = ns_o[4*((2*g + j) % NL) +: 4];
        end
        M4_VLANE #(.AW(AW), .TW(4), .HW(HW)) u_ln (
            .in_es(o_es[g]), .in_f(o_f[g]), .in_h1(o_h1[g]), .in_h2(o_h2[g]), .vxrm(vxrm), .w_sat(ws[g]),
            .q1_o(q1[64*g +: 64]), .q2_o(q2[64*g +: 64]), .q1_i(q1), .q2_i(q2), .n_o(n_o[32*g +: 32]), .ns_o(ns_o[4*g +: 4]), .n_i(n_i), .ns_i(ns_i),
            .clk(clk), .rst_n(rst_n), .in_v(o_v[g]), .in_op(o_op[g]), .in_sew(o_sew[g]), .in_vd(o_vd[g]), .in_vs1(o_vs1[g]),
            .in_vs2(o_vs2[g]), .in_vs3(o_vs3[g]), .in_ac(o_ac[g]), .in_sx(o_sx[g]), .in_x(o_x[g]), .in_en(o_en[g]), .in_m(o_m[g]),
            .in_t(o_t[g]), .w_v(w_v[g]), .w_vd(w_vd[g]), .w_be(w_be[g]), .w_d(w_d[g]), .w_c(w_c[g]), .w_t(w_t[g]),
            .s_v(os_v[g]), .s_a(os_a[g]), .s_d(s_d[g]), .l_v(ol_v[g]), .l_a(ol_a[g]), .l_be(ol_be[g]), .l_d(ol_d[g]));
    end
endmodule : M4_VU
