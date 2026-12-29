//---------------------------------------------------------------------------
// XC7_RENAME : M4_RENAME (L4: renaming, 3 µops a cycle) with three pins, for
//              Vivado and openXC7 alike (as XC7_EXU): every input from a
//              64-bit LFSR through a register (in M4 they are the decoded
//              queue's, the dispatcher's, the ROB's and the branch unit's
//              registers), every output registered (in_take goes back to the
//              decoded queue in the cycle) and XORed into one pin.
//---------------------------------------------------------------------------
module XC7_RENAME (
    input  logic clk,
    input  logic rst_n,
    output logic o
);
    localparam int TAGW = 8, NCK = 16, W = 3, CW = 4;
    localparam int IW = W + 2*W*5 + W + W*5 + W + 1 + 1 + W + W*5 + 2*W*TAGW + 1 + CW + 1 + 5*W;
    localparam int OW = 2 + W + 2*W*TAGW + W + 2*W*TAGW + W + CW + 2;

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

    localparam int A0 = 0;                    // in_v
    localparam int A1 = A0 + W;               // in_src
    localparam int A2 = A1 + 2*W*5;           // in_wr
    localparam int A3 = A2 + W;               // in_dst
    localparam int A4 = A3 + W*5;             // in_ck
    localparam int A5 = A4 + W;               // ck_ok
    localparam int A6 = A5 + 1;               // ds_take
    localparam int A7 = A6 + 1;               // cmt_wr
    localparam int A8 = A7 + W;               // cmt_arch
    localparam int A9 = A8 + W*5;             // cmt_new
    localparam int AA = A9 + W*TAGW;          // cmt_old
    localparam int AB = AA + W*TAGW;          // restore
    localparam int AC = AB + 1;               // restore_id
    localparam int AD = AC + CW;              // flush_all
    localparam int AE = AD + 1;               // r2_bk, r2_hi (M4_CORE's steering: registers)

    localparam int B1 = 2, B2 = B1 + W, B3 = B2 + 2*W*TAGW, B4 = B3 + W, B5 = B4 + W*TAGW,
                   B6 = B5 + W*TAGW, B7 = B6 + W, B8 = B7 + CW;

    logic one;
    M4_RENAME #(.TAGW(TAGW), .NCK(NCK), .W(W)) u_ren (
        .clk(clk), .rst_n(rst_n),
        .in_v(inq[A0 +: W]), .in_src(inq[A1 +: 2*W*5]), .in_wr(inq[A2 +: W]), .in_dst(inq[A3 +: W*5]),
        .in_ck(inq[A4 +: W]), .ck_ok(inq[A5]), .free_ok(out[OW-1]), .adv_ok(1'b1), .one_o(one), .one_i(one), .in_tk(), .r2_bk(inq[AE +: 4*W]), .r2_hi(inq[AE + 4*W +: W]), .nx_ck(), .in_take(out[0 +: 2]), .in_n(), .in_adv(), .in_adv_d(), .in_pay('0), .ds_pay(), .nx_v(), .nx_pay(), .nx_go(),
        .ds_v(out[B1 +: W]), .ds_src(out[B2 +: 2*W*TAGW]), .ds_wr(out[B3 +: W]), .ds_dst(out[B4 +: W*TAGW]),
        .ds_old(out[B5 +: W*TAGW]), .ds_ck(out[B6 +: W]), .ds_ckid(out[B7 +: CW]), .ds_take(inq[A6]), .ds_take_d(inq[A6]),
        .cmt_wr(inq[A7 +: W]), .cmt_arch(inq[A8 +: W*5]), .cmt_new(inq[A9 +: W*TAGW]), .cmt_old(inq[AA +: W*TAGW]),
        .restore(inq[AB]), .restore_id(inq[AC +: CW]), .flush_all(inq[AD]),
        .ready(out[B8])
    );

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
