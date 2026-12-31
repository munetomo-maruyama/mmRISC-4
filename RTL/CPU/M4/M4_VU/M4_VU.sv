`timescale 1ns/1ps
//---------------------------------------------------------------------------
// M4_VU : the vector unit behind its front end: the sequencer and the lanes (P2 V1.2; Plan/P2.md 2.1)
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
    input  logic [5:0]    in_op,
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
    output logic          r_v,
    output logic [63:0]   r_d
);
    localparam int AW = 5 + $clog2(VLEN / (64 * NL));
    logic          o_v [NL], o_ac [NL], o_sx [NL], w_v [NL];
    logic [5:0]    o_op [NL];
    logic [1:0]    o_sew [NL];
    logic [AW-1:0] o_vd [NL], o_vs1 [NL], o_vs2 [NL], o_vs3 [NL], w_vd [NL];
    logic [63:0]   o_x [NL], w_d [NL];
    logic [7:0]    o_en [NL], o_m [NL], w_be [NL], w_c [NL];
    logic [3:0]    o_t [NL], w_t [NL];
    logic          os_v [NL], ol_v [NL];
    logic [AW-1:0] os_a [NL], ol_a [NL];
    logic [63:0]   s_d [NL], ol_d [NL];
    logic [7:0]    ol_be [NL];

    M4_VSEQ #(.VLEN(VLEN), .NL(NL)) u_seq (.w_v(w_v[0]), .w_vd(w_vd[0]), .w_t(w_t[0]), .*);
    for (genvar g = 0; g < NL; g++) begin : g_ln
        M4_VLANE #(.AW(AW), .TW(4)) u_ln (
            .clk(clk), .rst_n(rst_n), .in_v(o_v[g]), .in_op(o_op[g]), .in_sew(o_sew[g]), .in_vd(o_vd[g]), .in_vs1(o_vs1[g]),
            .in_vs2(o_vs2[g]), .in_vs3(o_vs3[g]), .in_ac(o_ac[g]), .in_sx(o_sx[g]), .in_x(o_x[g]), .in_en(o_en[g]), .in_m(o_m[g]),
            .in_t(o_t[g]), .w_v(w_v[g]), .w_vd(w_vd[g]), .w_be(w_be[g]), .w_d(w_d[g]), .w_c(w_c[g]), .w_t(w_t[g]),
            .s_v(os_v[g]), .s_a(os_a[g]), .s_d(s_d[g]), .l_v(ol_v[g]), .l_a(ol_a[g]), .l_be(ol_be[g]), .l_d(ol_d[g]));
    end
endmodule : M4_VU
