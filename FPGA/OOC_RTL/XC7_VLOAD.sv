//---------------------------------------------------------------------------
// XC7_VLOAD : N lanes of the vector unit (M4_VLANE) as ballast inside M4_CORE,
//             to see how full the chip can be and still meet 100 MHz (P1-5,
//             Plan/P1.md 8.39). LitexSystem/scripts/trial_vlane.sh puts it into
//             a copy of M4_CORE.sv; the CPU of the repository does not have it.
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
    logic        q_v, rdy, w_v;
    logic [63:0] q_d, w_d, w_q;
    logic [30:0] q_c;                         // op, sew, vd, vs1, vs2, sx, en
    logic [4:0]  w_vd;
    logic [7:0]  m;
    (* keep = "true", dont_touch = "true" *) logic o;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n)   q_v <= 1'b0;
        else if (rdy) q_v <= v;
    end
    always_ff @(posedge clk) begin
        if (rdy) begin
            q_d <= d;
            q_c <= c[30:0];
        end
        w_q <= w_d ^ {59'd0, w_vd};
        for (int k = 0; k < 8; k++) m[k] <= ^w_q[8*k +: 8];
        o <= ^m ^ w_v;
    end
    M4_VLANE u_vl (.clk(clk), .rst_n(rst_n), .in_v(q_v), .in_op(q_c[30:26]), .in_sew(q_c[25:24]), .in_vd(q_c[23:19]),
                   .in_vs1(q_c[18:14]), .in_vs2(q_c[13:9]), .in_sx(q_c[8]), .in_x(q_d), .in_en(q_c[7:0]), .in_rdy(rdy),
                   .w_v(w_v), .w_vd(w_vd), .w_d(w_d));
endmodule : XC7_VLOAD1
