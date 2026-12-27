`timescale 1ns/1ps
//---------------------------------------------------------------------------
// M4_FMUL : a 53 x 53 multiplier up to rows still to be added (P1 S4.1):
//           a * b = s + c + t, of two cycles before (the operands' registers are
//           in here). No carry leaves bit 105 in any row (they add up to the
//           product itself, not modulo 2^106); a = 0 makes every row 0
//
//   FPGA (default)  DSPs: a in 24 + 24 + 5 bits, b in 17 + 17 + 17 + 2; the 12
//                   products lie side by side in 6 rows, two levels of carry-
//                   save adders make them 3
//   M4_ASIC         b in 27 digits of 2 bits, each 0, 1, 2 or 3 times a (3 a is
//                   made before the registers): 27 rows, all positive, 7
//                   levels of carry-save adders to 2; t = 0
//---------------------------------------------------------------------------
module M4_FMUL (
    input  logic          clk,
    input  logic [52:0]   a_i,
    input  logic [52:0]   b_i,
    output logic [105:0]  s,
    output logic [105:0]  c,
    output logic [105:0]  t
);
    localparam int W = 106;
`ifdef M4_ASIC
    logic [52:0]  a;
    logic [54:0]  a3;
    logic [26:0]  b1, b2, b3;                            // the digits, decoded
    always_ff @(posedge clk) begin
        a  <= a_i;
        a3 <= {2'd0, a_i} + {1'b0, a_i, 1'b0};
        for (int i = 0; i < 27; i++) begin
            logic [1:0] d;
            d = 2'({1'b0, b_i} >> (2 * i));
            b1[i] <= d == 2'd1; b2[i] <= d == 2'd2; b3[i] <= d == 2'd3;
        end
    end
    logic [W-1:0] s_n, c_n;
    always_comb begin
        logic [W-1:0] r [27];
        logic [W-1:0] q [27];
        int n, m;
        for (int i = 0; i < 27; i++)
            r[i] = W'({55{b1[i]}} & {2'd0, a} | {55{b2[i]}} & {1'b0, a, 1'b0} | {55{b3[i]}} & a3) << (2 * i);
        n = 27;
        for (int l = 0; l < 7; l++) begin                // 27, 18, 12, 8, 6, 4, 3, 2
            m = 0;
            for (int i = 0; i < 27; i++) q[i] = '0;
            for (int i = 0; i < 9; i++)
                if (3*i + 2 < n) begin
                    q[m]   = r[3*i] ^ r[3*i+1] ^ r[3*i+2];
                    q[m+1] = ((r[3*i] & r[3*i+1]) | (r[3*i] & r[3*i+2]) | (r[3*i+1] & r[3*i+2])) << 1;
                    m = m + 2;
                end
                else if (3*i < n) begin
                    q[m] = r[3*i]; m = m + 1;
                    if (3*i + 1 < n) begin q[m] = r[3*i+1]; m = m + 1; end
                end
            r = q; n = m;
        end
        s_n = r[0]; c_n = r[1];
    end
    always_ff @(posedge clk) begin s <= s_n; c <= c_n; end
    assign t = '0;
`else
    logic [52:0] a, b;
    always_ff @(posedge clk) begin a <= a_i; b <= b_i; end
    logic [40:0] p00, p01, p02, p10, p11, p12;
    logic [21:0] p20, p21, p22;
    logic [25:0] p03, p13;
    logic [6:0]  p23;
    assign p00 = a[23:0]  * b[16:0];  assign p01 = a[23:0]  * b[33:17]; assign p02 = a[23:0]  * b[50:34]; assign p03 = a[23:0]  * b[52:51];
    assign p10 = a[47:24] * b[16:0];  assign p11 = a[47:24] * b[33:17]; assign p12 = a[47:24] * b[50:34]; assign p13 = a[47:24] * b[52:51];
    assign p20 = a[52:48] * b[16:0];  assign p21 = a[52:48] * b[33:17]; assign p22 = a[52:48] * b[50:34]; assign p23 = a[52:48] * b[52:51];
    logic [W-1:0] r0, r1, r2, r3, r4, r5, s1, c1, s2, c2, s3, c3;
    assign r0 = {2'd0, p22, p11, p00};                   // 82, 41, 0
    assign r1 = {p23, p12, p01, 17'd0};                  // 99, 58, 17
    assign r2 = {5'd0, p13, p02, 34'd0};                 // 75, 34
    assign r3 = {19'd0, p21, p10, 24'd0};                // 65, 24
    assign r4 = {36'd0, p20, 48'd0};                     // 48
    assign r5 = {29'd0, p03, 51'd0};                     // 51
    assign s1 = r0 ^ r1 ^ r2;  assign c1 = ((r0 & r1) | (r0 & r2) | (r1 & r2)) << 1;
    assign s2 = r3 ^ r4 ^ r5;  assign c2 = ((r3 & r4) | (r3 & r5) | (r4 & r5)) << 1;
    assign s3 = s1 ^ c1 ^ s2;  assign c3 = ((s1 & c1) | (s1 & s2) | (c1 & s2)) << 1;
    always_ff @(posedge clk) begin s <= s3; c <= c3; t <= c2; end
`endif
endmodule : M4_FMUL
