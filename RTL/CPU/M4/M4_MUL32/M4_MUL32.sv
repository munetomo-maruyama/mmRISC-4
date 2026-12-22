`timescale 1ns/1ps
//---------------------------------------------------------------------------
// M4_MUL32 : an unsigned 32 x 32 multiplier in two stages (M4_X0's mul,
//            M4_MDU's mulh); p is a * b of two cycles before, its low OW bits
//
// The rule of 2026-12-22 (Plan/P1.md 8.18): what the FPGA gives as a macro is
// written with the stages silicon needs, the work of each stage visible.
//
//   FPGA (default)  the product, then a register: Vivado moves it into the
//                   DSPs (MREG, PREG). Written so, the first stage holds the
//                   whole multiplier in any other flow (ASAP7: 1.0 ns)
//   M4_ASIC         stage 1 the partial products and a carry-save tree
//                   (32 rows to 2: 8 levels of full adders), stage 2 the
//                   carry-propagate add
// Both give the same value in the same cycle (SIM/M4_UNIT/M4_MUL32).
//---------------------------------------------------------------------------
module M4_MUL32 #(
    parameter int OW = 64
)(
    input  logic          clk,
    input  logic [31:0]   a,
    input  logic [31:0]   b,
    output logic [OW-1:0] p
);
`ifdef M4_ASIC
    // rows by level: 32, 22, 15, 10, 7, 5, 4, 3, 2
    logic [OW-1:0] s_n, c_n, s_q, c_q;
    always_comb begin
        logic [OW-1:0] r [32];
        logic [OW-1:0] t [32];
        int n, m;
        for (int i = 0; i < 32; i++) begin
            r[i] = b[i] ? (OW'(a) << i) : '0;
            t[i] = '0;
        end
        n = 32;
        for (int l = 0; l < 8; l++) begin
            m = 0;
            for (int i = 0; i < 32; i++) t[i] = '0;
            for (int i = 0; i < 11; i++)
                if (3*i + 2 < n) begin
                    t[m]   = r[3*i] ^ r[3*i+1] ^ r[3*i+2];
                    t[m+1] = ((r[3*i] & r[3*i+1]) | (r[3*i] & r[3*i+2]) | (r[3*i+1] & r[3*i+2])) << 1;
                    m = m + 2;
                end
                else if (3*i < n) begin
                    t[m] = r[3*i]; m = m + 1;
                    if (3*i + 1 < n) begin t[m] = r[3*i+1]; m = m + 1; end
                end
            r = t; n = m;
        end
        s_n = r[0]; c_n = r[1];
    end
    always_ff @(posedge clk) begin
        s_q <= s_n; c_q <= c_n;
        p   <= s_q + c_q;
    end
`else
    logic [OW-1:0] m;
    always_ff @(posedge clk) begin
        m <= OW'(a * b);
        p <= m;
    end
`endif
endmodule : M4_MUL32
