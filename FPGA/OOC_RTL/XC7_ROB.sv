//---------------------------------------------------------------------------
// XC7_ROB : M4_ROB (P1 S1: the reorder buffer, 64 µops, 3 in / 3 out) with
//           three pins, for Vivado and openXC7 alike (as XC7_RENAME): every
//           input from a 64-bit LFSR through a register (in the core:
//           renaming's DS registers, the units' completion registers, the
//           trap unit's), every output registered (they are registers in
//           M4_ROB already, but for disp_rob / rob_ok) and XORed into one pin.
//---------------------------------------------------------------------------
module XC7_ROB (
    input  logic clk,
    input  logic rst_n,
    output logic o
);
    localparam int VA = 39, W = 3, RW = 6, TAGW = 7, CW = 4, NCMP = 5, NBR = 3, FW = 5;
    // inputs
    localparam int I0 = 0,               I1 = I0 + W,            I2 = I1 + W*(VA-1),  I3 = I2 + W,
                   I4 = I3 + W*5,        I5 = I4 + W*TAGW,       I6 = I5 + W*TAGW,    I7 = I6 + W,
                   I8 = I7 + W,          I9 = I8 + W,            IA = I9 + W*3,       IB = IA + W*FW,
                   IC = IB + W,          ID = IC + W,            IE = ID + W,         IF = IE + W*5,
                   J0 = IF + NCMP,       J1 = J0 + NCMP*RW,      J2 = J1 + NCMP,      J3 = J2 + NCMP*5,
                   J4 = J3 + NBR,        J5 = J4 + NBR*CW,       J6 = J5 + NBR*FW,    J7 = J6 + NBR*(VA-1),
                   J8 = J7 + 1,          J9 = J8 + 1,          IW = J9 + NBR;
    // outputs
    localparam int O0 = 0,               O1 = O0 + 1,            O2 = O1 + W*RW,      O3 = O2 + 1,
                   O4 = O3 + RW,         O5 = O4 + 1,            O6 = O5 + W,         O7 = O6 + W,
                   O8 = O7 + W*5,        O9 = O8 + W*TAGW,       OA = O9 + W*TAGW,    OB = OA + W*(VA-1),
                   OC = OB + 2,          OD = OC + 2,            OE = OD + 2,         OF = OE + 1,
                   P0 = OF + RW,         P1 = P0 + CW,           P2 = P1 + FW,        P3 = P2 + (VA-1),
                   P4 = P3 + 1,          P5 = P4 + 1,            P6 = P5 + 5,         P7 = P6 + (VA-1),
                   OW = P7 + 3;

    logic [63:0]   lfsr;
    logic [IW-1:0] in, inq;
    logic [OW-1:0] out, outq;
    logic [15:0]   mid;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) lfsr <= 64'h1;
        else        lfsr <= {lfsr[62:0], lfsr[63] ^ lfsr[62] ^ lfsr[60] ^ lfsr[59]};
    end
    always_comb for (int b = 0; b < IW; b++) in[b] = lfsr[b % 64] ^ lfsr[(b % 64 + 1 + b / 64) % 64];   // distinct pairs: no two inputs equal
    always_ff @(posedge clk) inq <= in;

    M4_ROB #(.NCK(16), .CW(CW)) u_rob (
        .clk(clk), .rst_n(rst_n),
        .rob_ok(out[O0]), .disp_v(inq[I0 +: W]), .disp_pc(inq[I1 +: W*(VA-1)]), .disp_wr(inq[I2 +: W]),
        .disp_arch(inq[I3 +: W*5]), .disp_new(inq[I4 +: W*TAGW]), .disp_old(inq[I5 +: W*TAGW]),
        .disp_ld(inq[I6 +: W]), .disp_st(inq[I7 +: W]), .disp_ns(inq[I8 +: W]), .disp_fp(inq[I4 +: W]), .disp_ff(inq[I5 +: 2*W]), .cmt_fp(), .cmt_ff(), .disp_len(inq[I9 +: W*3]),
        .disp_ftq(inq[IA +: W*FW]), .disp_blast(inq[IB +: W]), .disp_ck(inq[IC +: W]), .disp_exc(inq[ID +: W]),
        .disp_cause(inq[IE +: W*5]), .disp_rob(out[O1 +: W*RW]),
        .cmp_v(inq[IF +: NCMP]), .cmp_rob(inq[J0 +: NCMP*RW]), .cmp_exc(inq[J1 +: NCMP]), .cmp_cause(inq[J2 +: NCMP*5]),
        .cmp_br(inq[J9 +: NBR]), .cmt_ck(), .cmt_mp(),
        .cmp_mp(inq[J3 +: NBR]), .cmp_ck(inq[J4 +: NBR*CW]), .cmp_ftq(inq[J5 +: NBR*FW]), .cmp_tgt(inq[J6 +: NBR*(VA-1)]),
        .irq(inq[J7]), .one(inq[J8]),
        .head_v(out[O2]), .head_rob(out[O3 +: RW]), .head_ns(out[O4]),
        .cmt_v(out[O5 +: W]), .cmt_wr(out[O6 +: W]), .cmt_arch(out[O7 +: W*5]), .cmt_new(out[O8 +: W*TAGW]),
        .cmt_old(out[O9 +: W*TAGW]), .cmt_pc(out[OA +: W*(VA-1)]), .cmt_ld_n(out[OB +: 2]), .cmt_st_n(out[OC +: 2]),
        .rel_n(out[OD +: 2]),
        .restore(out[OE]), .restore_rob(out[OF +: RW]), .restore_ck(out[P0 +: CW]), .restore_ftq(out[P1 +: FW]),
        .restore_pc(out[P2 +: VA-1]), .flush(out[P3]), .trap(out[P4]), .trap_cause(out[P5 +: 5]),
        .trap_pc(out[P6 +: VA-1]), .ck_ok(out[P7]), .head_m(out[P7+1]), .stop(out[P7+2])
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
