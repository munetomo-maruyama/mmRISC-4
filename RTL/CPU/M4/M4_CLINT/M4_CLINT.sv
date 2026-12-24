`timescale 1ns/1ps
//---------------------------------------------------------------------------
// M4_CLINT : the software interrupt and the timer of the hart (P1 S3.3; mmRISC-3's
//            CPU_CLINT for one hart)
//
//   0x0000   msip      32 bits, bit 0 is the software interrupt
//   0x4000   mtimecmp  64 bits
//   0xBFF8   mtime     64 bits, a step every TICK cycles
//
// Combinational read; a write in the cycle of we. The timer's interrupt is a register
//---------------------------------------------------------------------------
module M4_CLINT #(
    parameter int TICK = 1
)(
    input  logic          clk,
    input  logic          rst_n,
    input  logic          we,
    input  logic [15:3]   a,
    input  logic [7:0]    be,
    input  logic [63:0]   d,
    output logic [63:0]   q,
    output logic          msip,
    output logic          timer,
    output logic [63:0]   mtime
);
    logic [63:0] cmp;
    logic [31:0] tick;
    logic        h_s, h_c, h_t;
    assign h_s = a == 13'(16'h0000 >> 3);
    assign h_c = a == 13'(16'h4000 >> 3);
    assign h_t = a == 13'(16'hBFF8 >> 3);
    assign q   = ({64{h_s}} & 64'(msip)) | ({64{h_c}} & cmp) | ({64{h_t}} & mtime);
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            msip <= 1'b0; timer <= 1'b0; cmp <= '1; mtime <= '0; tick <= '0;
        end else begin
            timer <= mtime >= cmp;
            if (tick == 32'(TICK - 1)) begin tick <= '0; mtime <= mtime + 64'd1; end
            else tick <= tick + 32'd1;
            if (we && h_s && be[0]) msip <= d[0];
            for (int b = 0; b < 8; b++) begin
                if (we && h_c && be[b]) cmp[8*b +: 8]   <= d[8*b +: 8];
                if (we && h_t && be[b]) mtime[8*b +: 8] <= d[8*b +: 8];
            end
        end
endmodule
