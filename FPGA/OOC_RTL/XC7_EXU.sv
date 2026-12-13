//---------------------------------------------------------------------------
// XC7_EXU : M4_EXU (L2: register file + bypass + 3 ALUs) with three pins, for
//           Vivado and openXC7 alike (as XC7_SCHED / XC7_LDP). Every input
//           comes from a 64-bit LFSR through a register (in M4 the RF-stage
//           inputs are the issue stage's registers, the load / x0 results
//           registers too), and every output is registered before it is
//           XORed into one pin (mop is combinational: the register after it
//           stands for the AGU's input).
//---------------------------------------------------------------------------
module XC7_EXU #(
    parameter int NREG = 96
)(
    input  logic clk,
    input  logic rst_n,
    output logic o
);
    localparam int TAGW = 7, NA = 3, NM = 3;
    localparam int PA = 1 + 6 + 1 + 1 + 2 + 1 + TAGW + 1 + 3 + 2 + 2 * TAGW + 128; // one ALU port
    localparam int PM = 1 + TAGW + 64;                                             // one memory read
    localparam int IW = NA * PA + NM * PM + (1 + TAGW + 1 + TAGW + 64) + (1 + TAGW + 64);
    localparam int OW = NM * 64 + NA + NA * TAGW + NA * 64 + 2 * NA;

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

    logic [NA-1:0]                  rf_v, rf_word, rf_uw, rf_wr, rf_br;
    logic [NA-1:0][5:0]             rf_op;
    logic [NA-1:0][1:0]             rf_shift, rf_use;
    logic [NA-1:0][TAGW-1:0]        rf_dst;
    logic [NA-1:0][2:0]             rf_brop;
    logic [NA-1:0][1:0][TAGW-1:0]   rf_src;
    logic [NA-1:0][1:0][63:0]       rf_const;
    logic [NM-1:0]                  rf_muse;
    logic [NM-1:0][TAGW-1:0]        rf_msrc;
    logic [NM-1:0][63:0]            rf_mconst;
    localparam int L0 = NA * PA + NM * PM;
    localparam int X0 = L0 + 1 + TAGW + 1 + TAGW + 64;

    for (genvar p = 0; p < NA; p++) begin : g_a
        localparam int B = p * PA;
        assign rf_v[p]     = inq[B];
        assign rf_op[p]    = inq[B + 1 +: 6];
        assign rf_word[p]  = inq[B + 7];
        assign rf_uw[p]    = inq[B + 8];
        assign rf_shift[p] = inq[B + 9 +: 2];
        assign rf_wr[p]    = inq[B + 11];
        assign rf_dst[p]   = inq[B + 12 +: TAGW];
        assign rf_br[p]    = inq[B + 12 + TAGW];
        assign rf_brop[p]  = inq[B + 13 + TAGW +: 3];
        assign rf_use[p]   = inq[B + 16 + TAGW +: 2];
        assign rf_src[p]   = inq[B + 18 + TAGW +: 2 * TAGW];
        assign rf_const[p] = inq[B + 18 + 3 * TAGW +: 128];
    end
    for (genvar m = 0; m < NM; m++) begin : g_m
        localparam int B = NA * PA + m * PM;
        assign rf_muse[m]   = inq[B];
        assign rf_msrc[m]   = inq[B + 1 +: TAGW];
        assign rf_mconst[m] = inq[B + 1 + TAGW +: 64];
    end

    M4_EXU #(.NREG(NREG), .TAGW(TAGW), .NA(NA), .NM(NM)) u_exu (
        .clk(clk), .rst_n(rst_n),
        .rf_v(rf_v), .rf_op(rf_op), .rf_word(rf_word), .rf_uw(rf_uw), .rf_shift(rf_shift),
        .rf_wr(rf_wr), .rf_dst(rf_dst), .rf_br(rf_br), .rf_brop(rf_brop), .rf_jmp('0), .rf_link('0),
        .rf_use(rf_use), .rf_src(rf_src), .rf_const(rf_const),
        .rf_muse(rf_muse), .rf_msrc(rf_msrc), .rf_mconst(rf_mconst),
        .ld_nv(inq[L0]), .ld_nt(inq[L0 + 1 +: TAGW]), .ld_v(inq[L0 + 1 + TAGW]),
        .ld_t(inq[L0 + 2 + TAGW +: TAGW]), .ld_d(inq[L0 + 2 + 2 * TAGW +: 64]),
        .x0_nv(inq[X0]), .x0_nt(inq[X0 + 1 +: TAGW]), .x0_d(inq[X0 + 1 + TAGW +: 64]),
        .mop(out[0 +: NM * 64]),
        .r_v(out[NM * 64 +: NA]), .r_t(out[NM * 64 + NA +: NA * TAGW]),
        .r_d(out[NM * 64 + NA + NA * TAGW +: NA * 64]),
        .br_v(out[NM * 64 + NA + NA * TAGW + NA * 64 +: NA]),
        .br_take(out[NM * 64 + 2 * NA + NA * TAGW + NA * 64 +: NA]), .br_s()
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
