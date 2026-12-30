//---------------------------------------------------------------------------
// XC7_VLOAD : N lanes of the vector unit (M4_VLANE) as ballast inside M4_CORE,
//             to see how full the chip can be and still meet 100 MHz (P1-5,
//             Plan/P1.md 8.39). LitexSystem/scripts/trial_vlane.sh puts it into
//             a copy of M4_CORE.sv; the CPU of the repository does not have it.
//             (8.39's numbers are of P0's lane, at 6e68d61; since P2 V1.1 the lane is larger)
//
// The lanes' data and µops are bits of the load pipe's output and address, taken
// through a register of each lane; the results end in one bit a lane, kept by
// KEEP (for yosys) and DONT_TOUCH (Vivado). Nothing goes back to the core: it runs as without them.
// It is the lanes' LUTs, DSPs and nets, not a vector unit: the sequencer, the
// way to and from memory and the floating point are not here.
//---------------------------------------------------------------------------
module XC7_VLOAD #(
    parameter int N = 6
) (
    input  logic        clk,
    input  logic        rst_n,
    input  logic        v,
    input  logic [63:0] d,                    // the lanes' data
    input  logic [63:0] c                     // their µops
);
    for (genvar g = 0; g < N; g++) begin : g_l
        (* keep = "true", dont_touch = "true" *) XC7_VLOAD1 u_l (.clk(clk), .rst_n(rst_n), .v(v),
            .d({d, d} >> (7 * g)), .c({c, c} >> (5 * g)));
    end
endmodule : XC7_VLOAD

module XC7_VLOAD1 (
    input  logic        clk,
    input  logic        rst_n,
    input  logic        v,
    input  logic [63:0] d,
    input  logic [63:0] c
);
    logic        q_v, w_v;
    logic [63:0] q_d, q_c, w_d, w_q, s_d;
    logic [5:0]  w_vd;
    logic [7:0]  w_be, w_c, m;
    logic [3:0]  w_t;
    (* keep = "true", dont_touch = "true" *) logic o;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) q_v <= 1'b0;
        else        q_v <= v;
    end
    always_ff @(posedge clk) begin
        q_d <= d;
        q_c <= c;
        w_q <= w_d ^ {s_d[60:0], s_d[63:61]} ^ {38'd0, w_t, w_c, w_be, w_vd};
        for (int k = 0; k < 8; k++) m[k] <= ^w_q[8*k +: 8];
        o <= ^m ^ w_v;
    end
    // (µops that M4_VSEQ would never give so: the lane's assertions do not hold here)
    M4_VLANE u_vl (.clk(clk), .rst_n(rst_n), .in_v(q_v), .in_op(q_c[5:0]), .in_sew(q_c[7:6]), .in_vd(q_c[13:8]),
                   .in_vs1(q_c[19:14]), .in_vs2(q_c[25:20]), .in_vs3(q_c[31:26]), .in_ac(q_c[32]), .in_sx(q_c[33]), .in_x(q_d),
                   .in_en(q_c[41:34]), .in_m(q_c[49:42]), .in_t(q_c[53:50]),
                   .w_v(w_v), .w_vd(w_vd), .w_be(w_be), .w_d(w_d), .w_c(w_c), .w_t(w_t),
                   .s_v(q_c[54]), .s_a(q_c[60:55]), .s_d(s_d),
                   .l_v(q_c[61]), .l_a(q_c[57:52]), .l_be(q_d[15:8]), .l_d({q_d[31:0], q_d[63:32]}));
endmodule : XC7_VLOAD1
