//---------------------------------------------------------------------------
// XC7_DECODE : M4_DECODE (P1 S1: the FTQ, D1, D2 and R1) with three pins, for
//              Vivado and openXC7 alike (as XC7_RENAME): every input from a
//              64-bit LFSR through a register (in the core: M4_FETCH's out_*
//              registers, the branch unit's and commit's; in_take comes late
//              from M4_RENAME, which this understates), every output
//              registered and XORed into one pin.
//---------------------------------------------------------------------------
module XC7_DECODE
    import M4_PKG::*;
#(
    parameter bit BYP = 1'b1
)(
    input  logic clk,
    input  logic rst_n,
    output logic o
);
    localparam int HL = 80, UW = $bits(uop_t);
    localparam int IW = 1 + (VA-1) + 128 + 8 + 1 + 3 + 1 + (VA-1) + HL + 1 + 5 + 1 + 2 + 5 + 2
                     + 4 + 2*(VA-1) + 5;
    localparam int OW = 1 + (VA-4) + 1 + (VA-1) + 5 + 3 + 3*UW + HL + 4 + 2*(VA-1) + HL;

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

    localparam int A1 = 1, A2 = A1 + (VA-1), A3 = A2 + 128, A4 = A3 + 8, A5 = A4 + 1, A6 = A5 + 3, A7 = A6 + 1,
                   A8 = A7 + (VA-1), A9 = A8 + HL, AA = A9 + 1, AB = AA + 5, AC = AB + 1, AD = AC + 2, AE = AD + 5,
                   AF = AE + 2, AK = AF + 4, AL = AK + (VA-1), AM = AL + (VA-1);
    localparam int B1 = 1, B2 = B1 + (VA-4), B3 = B2 + 1, B4 = B3 + (VA-1), B5 = B4 + 5, B6 = B5 + 3,
                   B7 = B6 + 3*UW, B8 = B7 + HL, B9 = B8 + 4, BA = B9 + (VA-1), BB = BA + (VA-1);

    M4_DECODE #(.HL(HL), .BYP(BYP)) u_dec (
        .clk(clk), .rst_n(rst_n),
        .f_v(inq[0]), .f_pc(inq[A1 +: VA-1]), .f_data(inq[A2 +: 128]), .f_st(inq[A3 +: 8]), .f_hin(inq[A4]),
        .f_taken(inq[A6]), .f_next(inq[A7 +: VA-1]), .f_hist(inq[A8 +: HL]),
        .fq_ok(out[0]),
        .rd_v(inq[A9]), .rd_ftq(inq[AA +: 5]), .flush(inq[AB]), .rel_n(inq[AC +: 2]),
        .rq_id(inq[AD +: 5]), .rq_base(out[B1 +: VA-4]), .rq_taken(out[B2]), .rq_next(out[B3 +: VA-1]),
        .q_head(out[B4 +: 5]),
        .r1_v(out[B5 +: 3]), .r1_u(out[B6 +: 3*UW]), .in_n(inq[AE +: 2]), .in_adv(1'b1), .in_adv_d(1'b1),
        .f_rptr(inq[AF +: 4]), .f_rtop(inq[AK +: VA-1]), .f_rsec(inq[AL +: VA-1]), .f_flt(inq[AM +: 2]), .fs_off(inq[A2]), .frm(inq[A2 + 1 +: 3]),
        .rs_hist(out[B7 +: HL]), .rs_rptr(out[B8 +: 4]), .rs_rtop(out[B9 +: VA-1]), .rs_rsec(out[BA +: VA-1]),
        .tq_id(inq[AM +: 5]), .tq_hist(out[BB +: HL])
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
