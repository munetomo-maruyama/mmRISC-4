//---------------------------------------------------------------------------
// XC7_VLANE : M4_VLANE (L6: one 64-bit lane of the vector unit, 8 DSPs) with
//             three pins, for Vivado and openXC7 alike (as XC7_FETCH): every
//             input from a 64-bit LFSR through a register (in M4 they are the
//             sequencer's), every output registered (in_rdy goes back to the
//             sequencer in the cycle) and XORed into one pin.
//---------------------------------------------------------------------------
module XC7_VLANE (
    input  logic clk,
    input  logic rst_n,
    output logic o
);
    localparam int IW = 1 + 5 + 2 + 5 + 5 + 5 + 1 + 64 + 8;
    localparam int OW = 1 + 1 + 5 + 64;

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

    logic        in_v, in_sx, in_rdy, w_v;
    logic [4:0]  in_op, in_vd, in_vs1, in_vs2, w_vd;
    logic [1:0]  in_sew;
    logic [63:0] in_x, w_d;
    logic [7:0]  in_en;
    assign {in_v, in_op, in_sew, in_vd, in_vs1, in_vs2, in_sx, in_x, in_en} = inq;
    assign out = {in_rdy, w_v, w_vd, w_d};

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
