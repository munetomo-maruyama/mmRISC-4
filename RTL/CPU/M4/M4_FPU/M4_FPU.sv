`timescale 1ns/1ps
//---------------------------------------------------------------------------
// M4_FPU : mmRISC-4's scalar floating-point units side by side (P1 S4.1;
//          Plan/P1_J.md 8.31): F, D, Zfh and Zfa
//
//   M4_FMA    add, sub, mul, fused; conversions to an FP format; 6 stages
//   M4_FMSC   everything else but the divide; 3 stages
//   M4_FDS    divide, square root; one at a time; rounded in M4_FMA
//
// Two sets of operands from registers (P1 S4.2: until then one): M4_FMA's (in_*), and M4_FMSC's and
// M4_FDS's (bx_*), each unit its own valid. A divide's result waits (ds_rdy) until ds_go, given in a cycle when
// the cycle before had no fma_v: it enters M4_FMA in the place of F2 and is
// in fma_d four cycles later. The core plans the write, so it says when.
//---------------------------------------------------------------------------
module M4_FPU
    import M4_PKG::*;
(
    input  logic          clk,
    input  logic          rst_n,

    input  logic          fma_v,
    input  logic [4:0]    in_op,      // FO_*
    input  logic [1:0]    in_fmt,     // the operands' format
    input  logic [1:0]    in_dfmt,    // the result's (conversions; else the same)
    input  logic [2:0]    in_rm,      // never 7
    input  logic          in_isg,
    input  logic          in_iw,
    input  logic [63:0]   in_a,
    input  logic [63:0]   in_b,
    input  logic [63:0]   in_c,

    input  logic          msc_v,
    input  logic          ds_v,       // (when !ds_busy)
    input  logic [4:0]    bx_op,
    input  logic [1:0]    bx_fmt,
    input  logic [2:0]    bx_rm,
    input  logic          bx_isg,
    input  logic          bx_iw,
    input  logic [63:0]   bx_a,
    input  logic [63:0]   bx_b,

    input  logic          ds_kill,
    output logic          ds_busy,
    output logic          ds_rdy,
    input  logic          ds_go,

    // ---- the results: d in the last stage (combinational), q registers a cycle later
    output logic          fma_dv,
    output logic [63:0]   fma_d,
    output logic [4:0]    fma_dfl,
    output logic          fma_qv,
    output logic [63:0]   fma_q,
    output logic [4:0]    fma_qfl,
    output logic          msc_dv,
    output logic [63:0]   msc_d,
    output logic [4:0]    msc_dfl,
    output logic          msc_qv,
    output logic [63:0]   msc_q,
    output logic [4:0]    msc_qfl
);
    logic [63:0]        inj_m;
    logic               inj_st, inj_s, inj_nan, inj_inf, inj_zero, inj_nv, inj_dz;
    logic signed [12:0] inj_e;
    logic [1:0]         inj_fmt;
    logic [2:0]         inj_rm;

    M4_FMA u_fma (.clk(clk), .rst_n(rst_n), .in_v(fma_v), .in_op(in_op), .in_fmt(in_fmt), .in_dfmt(in_dfmt), .in_rm(in_rm),
        .in_isg(in_isg), .in_iw(in_iw), .in_a(in_a), .in_b(in_b), .in_c(in_c),
        .inj_v(ds_go), .inj_m(inj_m), .inj_st(inj_st), .inj_s(inj_s), .inj_e(inj_e), .inj_fmt(inj_fmt), .inj_rm(inj_rm),
        .inj_nan(inj_nan), .inj_inf(inj_inf), .inj_zero(inj_zero), .inj_nv(inj_nv), .inj_dz(inj_dz),
        .out_dv(fma_dv), .out_d(fma_d), .out_dfl(fma_dfl), .out_v(fma_qv), .out_q(fma_q), .out_fl(fma_qfl));

    M4_FMSC u_msc (.clk(clk), .rst_n(rst_n), .in_v(msc_v), .in_op(bx_op), .in_fmt(bx_fmt), .in_rm(bx_rm),
        .in_isg(bx_isg), .in_iw(bx_iw), .in_a(bx_a), .in_b(bx_b),
        .out_dv(msc_dv), .out_d(msc_d), .out_dfl(msc_dfl), .out_v(msc_qv), .out_q(msc_q), .out_fl(msc_qfl));

    M4_FDS u_fds (.clk(clk), .rst_n(rst_n), .kill(ds_kill), .in_v(ds_v), .in_sqrt(bx_op == FO_SQRT), .in_fmt(bx_fmt), .in_rm(bx_rm),
        .in_a(bx_a), .in_b(bx_b), .busy(ds_busy), .rdy(ds_rdy), .ack(ds_go),
        .inj_m(inj_m), .inj_st(inj_st), .inj_s(inj_s), .inj_e(inj_e), .inj_fmt(inj_fmt), .inj_rm(inj_rm),
        .inj_nan(inj_nan), .inj_inf(inj_inf), .inj_zero(inj_zero), .inj_nv(inj_nv), .inj_dz(inj_dz));
endmodule : M4_FPU
