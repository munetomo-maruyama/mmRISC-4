`timescale 1ns/1ps
//---------------------------------------------------------------------------
// M4_MAT : an outer-product accumulator for int8 (the trial of Xmmmat; Plan/P2.md 8.9,
//          Doc/TARGET_SPEC.md 5.3)
//
// N x N accumulators of 32 bits; a step (in_v) adds a[i] * b[j] to accumulator (i, j), N * N
// products a cycle. One DSP each, which also holds the accumulator: P. What would take LUTs goes
// through the DSPs' own wires: b down a column from B to B (BCIN), a register a row, and so the
// whole row i works i cycles later (its a and its control through shift registers); the result
// down the column from P to P (PCIN), all rows at a time, the last one comes out.
//
//   in_first  the step begins a sum (the old one dropped)
//   rd_v      all rows one down; not within N + 3 cycles after the last step (its user's care)
//   out_d     a quarter (rd_q) of the last row: N * 8 bits, a cycle after rd_q; a row's words are
//             there from the 2nd cycle after its rd_v on. The last row needs no rd_v
//---------------------------------------------------------------------------
module M4_MAT #(
    parameter int N = 16
)(
    input  logic           clk,
    input  logic           rst_n,
    input  logic           in_v,
    input  logic           in_first,
    input  logic           in_ua,             // a (b) unsigned
    input  logic           in_ub,
    input  logic [8*N-1:0] in_a,
    input  logic [8*N-1:0] in_b,
    input  logic           rd_v,
    input  logic [1:0]     rd_q,
    output logic [8*N-1:0] out_d
);
    // row i's a and control, i cycles late. st: first, step
    logic [8:0]  ra [N];                       // into AREG
    logic [1:0]  rc [N];
    for (genvar i = 0; i < N; i++) begin : g_sk
        logic [10:0] w;
        assign w = {in_first, in_v, !in_ua & in_a[8*i + 7], in_a[8*i +: 8]};
        if (i == 0) begin : g_0
            assign {rc[i], ra[i]} = w;
        end else begin : g_d
            (* srl_style = "srl_reg" *) logic [10:0] d [i];
            always_ff @(posedge clk) begin
                d[0] <= w;
                for (int k = 1; k < i; k++) d[k] <= d[k-1];
            end
            assign {rc[i], ra[i]} = d[i-1];
        end
    end
    logic        rd;
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) rd <= 1'b0;
        else        rd <= rd_v;

    logic [31:0] last [N];
`ifdef M4_ASIC
    logic [N-1:0][N-1:0][8:0]  bq;
    logic [N-1:0][8:0]         aq;
    logic [N-1:0][N-1:0][16:0] m;
    logic [N-1:0][N-1:0][31:0] p;
    logic [N-1:0][1:0]         c1, c2;
    logic               rd2;
    always_ff @(posedge clk) begin
        rd2 <= rd;
        for (int i = 0; i < N; i++) begin
            aq[i] <= ra[i]; c1[i] <= rc[i]; c2[i] <= c1[i];
            for (int j = 0; j < N; j++) begin
                bq[i][j] <= i == 0 ? {!in_ub & in_b[8*j + 7], in_b[8*j +: 8]} : bq[(i + N - 1) % N][j];
                m[i][j]  <= 17'($signed(aq[i]) * $signed(bq[i][j]));
                if (c2[i][0] || rd2)
                    p[i][j] <= rd2 ? (i == 0 ? 32'd0 : p[(i + N - 1) % N][j]) : (c2[i][1] ? 32'd0 : p[i][j]) + {{15{m[i][j][16]}}, m[i][j]};
            end
        end
    end
    always_comb for (int j = 0; j < N; j++) last[j] = p[N-1][j];
`else
    for (genvar j = 0; j < N; j++) begin : g_c
        logic [17:0] bc [N+1];
        logic [47:0] pc [N+1];
        assign bc[0] = '0; assign pc[0] = '0;
        for (genvar i = 0; i < N; i++) begin : g_r
            logic [47:0] p;
            logic [1:0]  c;                    // (with AREG)
            logic [6:0]  op;
            always_ff @(posedge clk) c <= rc[i];
            // the register in the DSP: Z = P, 0 or PCIN; X and Y = the product or 0
            assign op = rd ? 7'b0010000 : c[0] ? (c[1] ? 7'b0000101 : 7'b0100101) : 7'b0100000;
            DSP48E1 #(.AREG(1), .ACASCREG(1), .BREG(1), .BCASCREG(1), .B_INPUT(i == 0 ? "DIRECT" : "CASCADE"), .CREG(1), .DREG(0), .ADREG(0),
                      .MREG(1), .PREG(1), .OPMODEREG(1), .ALUMODEREG(0), .CARRYINREG(0), .CARRYINSELREG(0), .INMODEREG(0), .USE_DPORT("FALSE"), .USE_MULT("DYNAMIC"))
            u (.CLK(clk), .A({{21{ra[i][8]}}, ra[i]}), .B(i == 0 ? {{10{!in_ub & in_b[8*j + 7]}}, in_b[8*j +: 8]} : 18'd0), .BCIN(bc[i]), .BCOUT(bc[i+1]), .ACIN(30'd0), .ACOUT(),
               .C(48'd0), .D(25'd0), .PCIN(pc[i]), .PCOUT(pc[i+1]), .P(p), .OPMODE(op), .ALUMODE(4'd0), .INMODE(5'd0), .CARRYIN(1'b0), .CARRYINSEL(3'd0),
               .CARRYCASCIN(1'b0), .MULTSIGNIN(1'b0), .CARRYCASCOUT(), .MULTSIGNOUT(), .CARRYOUT(), .OVERFLOW(), .UNDERFLOW(), .PATTERNDETECT(), .PATTERNBDETECT(),
               .CEA1(1'b0), .CEA2(1'b1), .CEB1(1'b0), .CEB2(1'b1), .CEAD(1'b0), .CEALUMODE(1'b0), .CEC(1'b0), .CECARRYIN(1'b0), .CECTRL(1'b1), .CED(1'b0), .CEINMODE(1'b0), .CEM(1'b1), .CEP(1'b1),
               .RSTA(1'b0), .RSTALLCARRYIN(1'b0), .RSTALUMODE(1'b0), .RSTB(1'b0), .RSTC(1'b0), .RSTCTRL(1'b0), .RSTD(1'b0), .RSTINMODE(1'b0), .RSTM(1'b0), .RSTP(1'b0));
            if (i == N-1) assign last[j] = p[31:0];
        end
    end
`endif
    always_ff @(posedge clk)
        for (int j = 0; j < N / 4; j++) out_d[32*j +: 32] <= last[N/4 * rd_q + j];
endmodule : M4_MAT
