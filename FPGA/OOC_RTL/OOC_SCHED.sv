//---------------------------------------------------------------------------
    // (the core's later ports, P1 S1.3 to S2.4: not used in this P0 harness)
    logic [2:0]      d_ser = '0, d_ew = '0, d_hi = '0, d_sp = '0;
    logic            b0 = 1'b0, xw_v = 1'b0, k_f = 1'b0, k_ln = 1'b0;
    logic [4:0]      xw_idx = '0;
    logic [2:0]      k_id = '0;
    logic [1:0]      rf_v = '0;
    logic [1:0][2:0] rf_id = '0;
    /* verilator lint_off UNUSEDSIGNAL */
    logic            g_sd, g_s2;
    logic [3:0]      q_f1;
    logic [2:0]      q_lt;
    /* verilator lint_on UNUSEDSIGNAL */
// OOC_SCHED : M4_SCHED between flip-flops, for Vivado out of context
//
// Every input and output goes through a register, so the paths that count
// are register to register, as in the core: the scheduler's own loop
// (pending matrix -> ready -> select -> wake) and dispatch (registered
// inputs -> CAM against the entries -> new rows).
// Flat packed ports (OOC tops with unpacked array ports are awkward).
//---------------------------------------------------------------------------
module OOC_SCHED #(
    parameter int NQA = 3, EA = 8, EM = 8, W = 3, TAGW = 7, LATW = 3,
    parameter int KD = 4, LLAT = 4, SHADOW = 2,
    parameter int N = NQA*EA + EM, IDXW = $clog2(N), NP = NQA + 2, QW = $clog2(NQA + 1)
)(
    input  logic                 clk,
    input  logic                 rst_n,
    input  logic [W-1:0]         i_d_v, i_d_ld, i_d_s1v, i_d_s2v, i_d_dv,
    input  logic [W*QW-1:0]      i_d_q,
    input  logic [W*LATW-1:0]    i_d_lat,
    input  logic [W*TAGW-1:0]    i_d_s1, i_d_s2, i_d_d,
    output logic [W*IDXW-1:0]    o_d_idx,
    output logic [NQA:0]         o_q_ok,
    output logic [NP-1:0]        o_g_v,
    output logic [NP*IDXW-1:0]   o_g_idx,
    output logic [N-1:0]         o_g_oh,
    input  logic                 i_k_v,
    input  logic [IDXW-1:0]      i_k_idx,
    input  logic                 i_refill,
    input  logic [N-1:0]         i_fl
);
    logic [W-1:0]    d_v, d_ld, d_s1v, d_s2v, d_dv;
    logic [W-1:0]    d_vd;
    assign d_vd = d_v;
    logic [QW-1:0]   d_q [W];
    logic [LATW-1:0] d_lat [W];
    logic [TAGW-1:0] d_s1 [W], d_s2 [W], d_d [W];
    logic [IDXW-1:0] d_idx [W];
    logic [N-1:0]    d_lo, d_hi_;                // (not observed: d_idx)
    logic [NQA:0]    q_ok;
    logic [NP-1:0]   g_v;
    logic [IDXW-1:0] g_idx [NP];
    logic [N-1:0]    g_oh, fl;
    logic            k_v, refill;
    logic [IDXW-1:0] k_idx;

    always_ff @(posedge clk) begin
        d_v <= i_d_v; d_ld <= i_d_ld; d_s1v <= i_d_s1v; d_s2v <= i_d_s2v; d_dv <= i_d_dv;
        for (int k = 0; k < W; k++) begin
            d_q[k]   <= i_d_q[k*QW +: QW];
            d_lat[k] <= i_d_lat[k*LATW +: LATW];
            d_s1[k]  <= i_d_s1[k*TAGW +: TAGW];
            d_s2[k]  <= i_d_s2[k*TAGW +: TAGW];
            d_d[k]   <= i_d_d[k*TAGW +: TAGW];
            o_d_idx[k*IDXW +: IDXW] <= d_idx[k];
        end
        k_v <= i_k_v; k_idx <= i_k_idx; refill <= i_refill; fl <= i_fl;
        o_q_ok <= q_ok;
        o_g_v  <= g_v;
        o_g_oh <= g_oh;
        for (int p = 0; p < NP; p++) o_g_idx[p*IDXW +: IDXW] <= g_idx[p];
    end

    M4_SCHED #(.NQA(NQA), .EA(EA), .EM(EM), .W(W), .TAGW(TAGW), .LATW(LATW),
               .KD(KD), .LLAT(LLAT), .SHADOW(SHADOW)) u_sched (.*);
endmodule
