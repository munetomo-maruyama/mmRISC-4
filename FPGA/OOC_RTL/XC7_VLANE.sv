//---------------------------------------------------------------------------
// XC7_VLANE : M4_VLANE (L6: one 64-bit lane of the vector unit, 8 DSPs) with
//             three pins, for Vivado and openXC7 alike (as XC7_FETCH): every
//             input from a 64-bit LFSR through a register (in M4 they are the
//             sequencer's), every output registered and XORed into one pin.
//---------------------------------------------------------------------------
module XC7_VLANE (
    input  logic clk,
    input  logic rst_n,
    output logic o
);
    localparam int IW = 1 + 6 + 2 + 4*6 + 1 + 1 + 64 + 8 + 8 + 4 + 1 + 6 + 1 + 6 + 8 + 64;
    localparam int OW = 1 + 6 + 8 + 64 + 8 + 4 + 64;

    logic [63:0]   lfsr;
    logic [IW-1:0] in, inq;
    logic [OW-1:0] out, outq;
    logic [15:0]   mid;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) lfsr <= 64'h1;
        else        lfsr <= {lfsr[62:0], lfsr[63] ^ lfsr[62] ^ lfsr[60] ^ lfsr[59]};
    end
    always_comb for (int b = 0; b < IW; b++) in[b] = lfsr[b % 64] ^ lfsr[(b * 7 + 13) % 64];
    always_ff @(posedge clk) inq <= in;

    logic        in_v, in_sx, in_ac, w_v, s_v, l_v;
    logic [5:0]  in_op, in_vd, in_vs1, in_vs2, in_vs3, w_vd, s_a, l_a;
    logic [1:0]  in_sew;
    logic [63:0] in_x, w_d, s_d, l_d;
    logic [7:0]  in_en, in_m, w_be, w_c, l_be;
    logic [3:0]  in_t, w_t;
    assign {in_v, in_op, in_sew, in_vd, in_vs1, in_vs2, in_vs3, in_ac, in_sx, in_x, in_en, in_m, in_t, s_v, s_a, l_v, l_a, l_be, l_d} = inq;
    assign out = {w_v, w_vd, w_be, w_d, w_c, w_t, s_d};

    M4_VLANE u_vl (.*);

    always_ff @(posedge clk) begin
        outq <= out;
        for (int g = 0; g < 16; g++) begin
            logic x; x = 1'b0;
            for (int b = g; b < OW; b += 16) x ^= outq[b];
            mid[g] <= x;
        end
        o <= ^mid;
    end
endmodule
