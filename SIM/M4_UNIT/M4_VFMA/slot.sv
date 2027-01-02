`timescale 1ns/1ps
// one slot of 32 bits: an FP32 result, or two FP16 ones; here of two units side by side
module slot (
    input  logic        clk, rst_n, in_v, in_two,
    input  logic [1:0]  in_fx, in_fz, in_fd,
    input  logic        in_one, in_noz, in_int, in_isg, in_np, in_nz, in_toi,
    input  logic [1:0]  in_iw,
    input  logic [2:0]  in_rm,
    input  logic [31:0] in_a, in_b, in_c,
    output logic        out_dv,
    output logic [31:0] out_d,
    output logic [4:0]  out_fl0, out_fl1
);
    logic [31:0] d0; logic [15:0] d1; logic v1; logic two [6];
    always_ff @(posedge clk) begin two[0] <= in_two; for (int i = 1; i < 6; i++) two[i] <= two[i-1]; end
    M4_VFMA #(.WIDE(1)) u0 (.clk, .rst_n, .in_v, .in_fx, .in_fz, .in_fd, .in_one, .in_noz, .in_int, .in_isg, .in_toi, .in_iw, .in_np, .in_nz, .in_rm,
        .in_a(in_two && in_int ? {{16{in_isg & in_a[15]}}, in_a[15:0]} : in_a), .in_b, .in_c, .out_dv, .out_d(d0), .out_dfl(out_fl0));
    M4_VFMA #(.WIDE(0)) u1 (.clk, .rst_n, .in_v(in_v & in_two), .in_fx, .in_fz, .in_fd, .in_one, .in_noz, .in_int, .in_isg, .in_toi, .in_iw, .in_np, .in_nz, .in_rm,
        .in_a(in_a[31:16]), .in_b(in_b[31:16]), .in_c(in_c[31:16]), .out_dv(v1), .out_d(d1), .out_dfl(out_fl1));
    assign out_d = two[4] ? {d1, d0[15:0]} : d0;
endmodule
