//---------------------------------------------------------------------------
// XC7_SCHED : OOC_SCHED with three pins, for comparing Vivado and openXC7
//             on the same netlist
//
// OOC_SCHED has ~240 ports. Vivado out of context leaves them unplaced, but
// nextpnr-xilinx places a real chip with I/O buffers. So both tools get this
// top instead: the inputs come from a 64-bit LFSR (each input bit the XOR of
// two LFSR bits, one LUT level before OOC_SCHED's input registers), the
// outputs are XORed into one register (a tree with a register in the
// middle), and only clk, rst_n and the one output are pins. The paths that
// count stay inside OOC_SCHED.
//---------------------------------------------------------------------------
module XC7_SCHED (
    input  logic clk,
    input  logic rst_n,
    output logic o
);
    localparam int NQA = 3, EA = 10, EM = 12, W = 3, TAGW = 7, LATW = 3;
    localparam int N = NQA*EA + EM, IDXW = $clog2(N), NP = NQA + 2, QW = $clog2(NQA + 1);
    // input bits in the order of OOC_SCHED's ports
    localparam int IW = 5*W + W*QW + W*LATW + 3*W*TAGW + 1 + IDXW + 1 + N;
    localparam int OW = W*IDXW + (NQA + 1) + NP + NP*IDXW + N;

    logic [63:0]   lfsr;
    logic [IW-1:0] in;
    logic [OW-1:0] out;
    logic [15:0]   mid;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) lfsr <= 64'h1;
        else        lfsr <= {lfsr[62:0], lfsr[63] ^ lfsr[62] ^ lfsr[60] ^ lfsr[59]};
    end
    always_comb begin
        for (int b = 0; b < IW; b++) in[b] = lfsr[b % 64] ^ lfsr[(b * 7 + 13) % 64];
    end

    OOC_SCHED u_ooc (
        .clk     (clk),
        .rst_n   (rst_n),
        .i_d_v   (in[0*W +: W]),
        .i_d_ld  (in[1*W +: W]),
        .i_d_s1v (in[2*W +: W]),
        .i_d_s2v (in[3*W +: W]),
        .i_d_dv  (in[4*W +: W]),
        .i_d_q   (in[5*W +: W*QW]),
        .i_d_lat (in[5*W + W*QW +: W*LATW]),
        .i_d_s1  (in[5*W + W*QW + W*LATW +: W*TAGW]),
        .i_d_s2  (in[5*W + W*QW + W*LATW + W*TAGW +: W*TAGW]),
        .i_d_d   (in[5*W + W*QW + W*LATW + 2*W*TAGW +: W*TAGW]),
        .i_k_v   (in[5*W + W*QW + W*LATW + 3*W*TAGW]),
        .i_k_idx (in[5*W + W*QW + W*LATW + 3*W*TAGW + 1 +: IDXW]),
        .i_refill(in[5*W + W*QW + W*LATW + 3*W*TAGW + 1 + IDXW]),
        .i_fl    (in[5*W + W*QW + W*LATW + 3*W*TAGW + 2 + IDXW +: N]),
        .o_d_idx (out[0 +: W*IDXW]),
        .o_q_ok  (out[W*IDXW +: NQA + 1]),
        .o_g_v   (out[W*IDXW + NQA + 1 +: NP]),
        .o_g_idx (out[W*IDXW + NQA + 1 + NP +: NP*IDXW]),
        .o_g_oh  (out[W*IDXW + NQA + 1 + NP + NP*IDXW +: N])
    );

    // XOR the outputs: 16 groups into registers, then one register
    always_ff @(posedge clk) begin
        for (int g = 0; g < 16; g++) begin
            logic x; x = 1'b0;
            for (int b = g; b < OW; b += 16) x ^= out[b];
            mid[g] <= x;
        end
        o <= ^mid;
    end
endmodule
