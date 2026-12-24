//---------------------------------------------------------------------------
// XC7_LDP : M4_LDP with three pins, for Vivado and openXC7 alike (as
//           XC7_SCHED): every input from a 64-bit LFSR (one LUT level before
//           M4_LDP's own input registers or write ports), the outputs XORed
//           into one register. LU = 3 or 4.
//---------------------------------------------------------------------------
module XC7_LDP #(
    parameter int LU = 3
)(
    input  logic clk,
    input  logic rst_n,
    output logic o
);
    localparam int PAW = 40, VPNW = 27, PPNW = 28, SQN = 16, TAGW = 8;
    // input bits in the order below
    localparam int IW = 1 + 64 + 12 + 2 + 1 + SQN + TAGW            // load
                      + 1 + 3 + 9 + 8 + 64                          // cw
                      + 1 + 3 + 6 + PPNW + 1                        // tw
                      + 1 + 5 + VPNW + PPNW + 1                     // tlbw
                      + 1 + 4 + 1 + 4 + (PAW - 3) + 8 + 64 + 1 + 4; // sq
    localparam int OW = 6 + 64 + PAW + TAGW + 3 + 64 + TAGW + 3 + PPNW + 7;

    logic [63:0]   lfsr;
    logic [IW-1:0] in;
    logic [OW-1:0] out;
    logic [15:0]   mid;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) lfsr <= 64'h1;
        else        lfsr <= {lfsr[62:0], lfsr[63] ^ lfsr[62] ^ lfsr[60] ^ lfsr[59]};
    end
    always_comb for (int b = 0; b < IW; b++) in[b] = lfsr[b % 64] ^ lfsr[(b * 7 + 13) % 64];

    // slices of in
    localparam int A0 = 0;                      // i_v
    localparam int A1 = A0 + 1;                 // i_base 64
    localparam int A2 = A1 + 64;                // i_imm 12
    localparam int A3 = A2 + 12;                // i_size 2
    localparam int A4 = A3 + 2;                 // i_sgn
    localparam int A5 = A4 + 1;                 // i_sqold 16
    localparam int A6 = A5 + SQN;               // i_tag 8
    localparam int B0 = A6 + TAGW;              // cw_v
    localparam int B1 = B0 + 1;                 // cw_way 3
    localparam int B2 = B1 + 3;                 // cw_addr 9
    localparam int B3 = B2 + 9;                 // cw_be 8
    localparam int B4 = B3 + 8;                 // cw_data 64
    localparam int C0 = B4 + 64;                // tw_v
    localparam int C1 = C0 + 1;                 // tw_way 3
    localparam int C2 = C1 + 3;                 // tw_set 6
    localparam int C3 = C2 + 6;                 // tw_ppn
    localparam int C4 = C3 + PPNW;              // tw_valid
    localparam int D0 = C4 + 1;                 // tlbw_v
    localparam int D1 = D0 + 1;                 // tlbw_idx 5
    localparam int D2 = D1 + 5;                 // tlbw_vpn
    localparam int D3 = D2 + VPNW;              // tlbw_ppn
    localparam int D4 = D3 + PPNW;              // tlbw_valid
    localparam int E0 = D4 + 1;                 // sqa_v
    localparam int E1 = E0 + 1;                 // sqa_idx 4
    localparam int E2 = E1 + 4;                 // sqw_v
    localparam int E3 = E2 + 1;                 // sqw_idx 4
    localparam int E4 = E3 + 4;                 // sqw_pa 37
    localparam int E5 = E4 + (PAW - 3);         // sqw_be 8
    localparam int E6 = E5 + 8;                 // sqw_data 64
    localparam int E7 = E6 + 64;                // sqc_v
    localparam int E8 = E7 + 1;                 // sqc_idx 4

    M4_LDP #(.LU(LU)) u_ldp (
        .clk(clk), .rst_n(rst_n),
        .i_v(in[A0]), .i_base(in[A1 +: 64]), .i_imm(in[A2 +: 12]), .i_size(in[A3 +: 2]), .i_sgn(in[A4]),
        .in_v(1'b0), .in_l(1'b0), .in_d(64'd0), .in_tag('0),
        .i_sqold(in[A5 +: SQN]), .i_tag(in[A6 +: TAGW]),
        .o_v(out[0]), .o_ok(out[1]), .o_miss(out[2]), .o_rp(out[3]), .o_tlbm(out[4]), .o_late(out[5]),
        .o_data(out[6 +: 64]), .o_pa(out[70 +: PAW]), .o_tag(out[70 + PAW +: TAGW]),
        .o2_v(out[70 + PAW + TAGW]), .o2_ok(out[71 + PAW + TAGW]), .o2_rp(out[72 + PAW + TAGW]),
        .o2_data(out[73 + PAW + TAGW +: 64]), .o2_tag(out[137 + PAW + TAGW +: TAGW]),
        .cw_v(in[B0]), .cw_way(in[B1 +: 3]), .cw_addr(in[B2 +: 9]), .cw_be(in[B3 +: 8]), .cw_data(in[B4 +: 64]),
        .tw_v(in[C0]), .tw_way(in[C1 +: 3]), .tw_set(in[C2 +: 6]), .tw_ppn(in[C3 +: PPNW]), .tw_valid(in[C4]),
        .tlbw_v(in[D0]), .tlbw_idx(in[D1 +: 5]), .tlbw_vpn(in[D2 +: VPNW]), .tlbw_ppn(in[D3 +: PPNW]), .tlbw_valid(in[D4]), .tlbw_perm(in[A1 +: 7]), .tlb_fl(in[A2]),
        .bare(in[A2 + 1]), .um(in[A2 + 2]), .sum(in[A2 + 3]), .mxr(in[A2 + 4]), .a_nc(in[A2 + 5 +: 2]), .b_flt(out[145 + PAW + TAGW +: 2]),
        .s_vpn(in[A1 + 8 +: VPNW]), .s_hit(out[147 + PAW + TAGW]), .s_ppn(out[148 + PAW + TAGW +: PPNW]), .s_perm(out[148 + PAW + TAGW + PPNW +: 7]),
        .sqt_v(in[A2 + 6]), .sqt_idx(in[E3 +: 4]), .sqt_ppn(in[E4 + 9 +: PPNW]),
        .sqa_v(in[E0]), .sqa_idx(in[E1 +: 4]), .sqw_v(in[E2]), .sqw_idx(in[E3 +: 4]), .sqw_pa(in[E4 +: 9]),
        .sqw_be(in[E5 +: 8]), .sqw_data(in[E6 +: 64]), .sqw_dv(1'b1), .sqc_v(in[E7]), .sqc_idx(in[E8 +: 4])
    );

    always_ff @(posedge clk) begin
        for (int g = 0; g < 16; g++) begin
            logic x; x = 1'b0;
            for (int b = g; b < OW; b += 16) x ^= out[b];
            mid[g] <= x;
        end
        o <= ^mid;
    end
endmodule
