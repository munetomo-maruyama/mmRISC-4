`timescale 1ns/1ps
//---------------------------------------------------------------------------
// M4_MDU : mmRISC-4's multi-cycle multiply / divide unit (P1 S1.3, the x0
//          port): mulh, mulhsu, mulhu, div(u)(w), rem(u)(w), clmul, clmulh,
//          clmulr. mul / mulw are M4_X0's pipelined multiplier
//
// mmRISC-2's CORE_MDU (mmRISC-3's OOO_MDUP) did each step in a cycle of
// 100 MHz or less: its start, its skip of the divide's leading steps (a clz,
// an add and a 128-bit shift in one cycle) and its last step with the sign
// (a compare, a subtract and a negate) do not fit 8.7 ns. Here every cycle
// has at most one carry chain of 64 bits (128 for mulh's sum) and a few LUT
// levels:
//
//   start   the operands (registers outside) prepared: the word forms
//           extended, the signs, the magnitudes (one negate)
//   mulh    the four 32 x 32 products of the magnitudes (2 cycles:
//           M4_MUL32), the middle sum, the 128-bit sum, the sign:
//           result the high half (7 cycles from start to done)
//   div     the dividend's leading zeros counted, then shifted out (those
//           steps' quotient bits are 0), then one restoring step a cycle
//           (a 65-bit subtract), then the signs: 64 - clz(|a|) + 4 cycles.
//           A word form runs on the extended operands (at most 32 steps).
//           Division by zero answers at once (all ones, the dividend);
//           the overflow (min / -1) needs nothing: |min| / 1 = 2**63
//   clmul   16 bits of b a cycle (4 cycles), as CORE_MDU
//
// One operation at a time; done is held until ack. kill drops it.
// op is CORE_DEC's mdu_op: funct3, bit 3 for Zbc.
//---------------------------------------------------------------------------
module M4_MDU (
    input  logic        clk,
    input  logic        rst_n,
    input  logic        start,        // a, b, op, word valid (registers outside)
    input  logic        kill,
    input  logic [3:0]  op,
    input  logic        word,
    input  logic [63:0] a,
    input  logic [63:0] b,
    output logic        done,         // held until ack
    input  logic        ack,
    output logic [63:0] result
);

    typedef enum logic [3:0] {S_IDLE, S_M1, S_M2, S_M3, S_M4, S_M5, S_DZ, S_DS, S_DIV, S_DF, S_CLM, S_DONE} st_t;
    st_t st;

    // ---- start: what the operation reads
    logic        as, bs, an, bn;
    logic [63:0] ap, bp;
    always_comb begin
        // signed operands: mulh (1) a, b; mulhsu (2) a; div / rem (4, 6) a, b
        as = op[2:0] == 3'd1 || op[2:0] == 3'd2 || op[2:0] == 3'd4 || op[2:0] == 3'd6;
        bs = op[2:0] == 3'd1 || op[2:0] == 3'd4 || op[2:0] == 3'd6;
        ap = !word ? a : as ? {{32{a[31]}}, a[31:0]} : {32'd0, a[31:0]};
        bp = !word ? b : bs ? {{32{b[31]}}, b[31:0]} : {32'd0, b[31:0]};
        an = as && ap[63];
        bn = bs && bp[63];
    end

    logic [2:0]   o;              // op[2:0]
    logic         w;
    logic [63:0]  ma, mb;         // the magnitudes
    logic         neg, rneg;
    // mulh
    logic [63:0]  q_ll, q_lh, q_hl, q_hh;          // the products (M4_MUL32: two stages, S_M1 and S_M2)
    logic [127:0] base;                            // {q_hh, q_ll}, less 1 when the result is negated
    logic [64:0]  mid;
    logic [127:0] prod;
    // div
    logic [6:0]   lz, cnt;
    logic [63:0]  qa;             // the dividend's bits left at the top, the quotient's at the bottom
    logic [63:0]  rem;
    // clmul
    logic [127:0] cacc, ca;
    logic [63:0]  cb;

    function automatic logic [6:0] clz64(input logic [63:0] v);
        logic [6:0] n;
        n = 7'd64;
        for (int i = 0; i < 64; i++) if (v[i]) n = 7'(63 - i);
        return n;
    endfunction

    // a restoring step
    logic [64:0] rs, df;
    logic        ge;
    always_comb begin
        rs = {rem, qa[63]};
        df = rs - {1'b0, mb};
        ge = !df[64];                  // (rs < 2 |b|: the difference never reaches bit 64)
    end
    // clmul: 16 bits of b
    logic [127:0] cstep;
    always_comb begin
        cstep = cacc;
        for (int j = 0; j < 16; j++) if (cb[j]) cstep = cstep ^ (ca << j);
    end

    M4_MUL32 u_ll (.clk(clk), .a(ma[31:0]),  .b(mb[31:0]),  .p(q_ll));
    M4_MUL32 u_lh (.clk(clk), .a(ma[31:0]),  .b(mb[63:32]), .p(q_lh));
    M4_MUL32 u_hl (.clk(clk), .a(ma[63:32]), .b(mb[31:0]),  .p(q_hl));
    M4_MUL32 u_hh (.clk(clk), .a(ma[63:32]), .b(mb[63:32]), .p(q_hh));

    assign done = st == S_DONE;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) st <= S_IDLE;
        else if (kill) st <= S_IDLE;
        else case (st)
            S_IDLE: if (start) st <= op[3] ? S_CLM : !op[2] ? S_M1 : (bp == 64'd0) ? S_DONE : S_DZ;
            S_M1:   st <= S_M2;
            S_M2:   st <= S_M3;
            S_M3:   st <= S_M4;
            S_M4:   st <= S_M5;
            S_M5:   st <= S_DONE;
            S_DZ:   st <= S_DS;
            S_DS:   st <= (lz == 7'd64) ? S_DF : S_DIV;
            S_DIV:  if (cnt == 7'd1) st <= S_DF;
            S_DF:   st <= S_DONE;
            S_CLM:  if (cnt == 7'd1) st <= S_DONE;
            S_DONE: if (ack) st <= S_IDLE;
            default: st <= S_IDLE;
        endcase
    end

    always_ff @(posedge clk) begin
        case (st)
            S_IDLE: if (start) begin
                o <= op[2:0]; w <= word;
                ma <= an ? 64'd0 - ap : ap;
                mb <= bn ? 64'd0 - bp : bp;
                neg  <= (an ^ bn) && !(op[2] && bp == 64'd0);   // the quotient's (mulh's) sign
                rneg <= an;                                       // the remainder's
                // division by zero: all ones, the dividend
                result <= op[1] ? ap : ~64'd0;
                cacc <= '0; ca <= {64'd0, a}; cb <= b; cnt <= 7'd4;
            end
            // mulh: the products (2 stages), the middle, the sum, the sign
            // (ma, mb do not move: the multipliers run freely; q_* are read in S_M3)
            S_M1: ;
            S_M2: ;
            S_M3: begin
                mid  <= {1'b0, q_lh} + {1'b0, q_hl};
                base <= {q_hh, q_ll} - 128'(neg);
            end
            S_M4: prod <= base + {31'd0, mid, 32'd0};
            // -P = ~(P - 1): no carry after the sum (ASAP7: a zero test of 64 bits, then an add)
            S_M5: result <= neg ? ~prod[127:64] : prod[127:64];
            // div: count, shift, steps, signs
            S_DZ: lz <= clz64(ma);
            S_DS: begin
                qa  <= ma << lz[5:0];
                rem <= '0;
                cnt <= 7'd64 - lz;
            end
            S_DIV: begin
                rem <= ge ? df[63:0] : rs[63:0];
                qa  <= {qa[62:0], ge};
                cnt <= cnt - 7'd1;
            end
            S_DF: begin
                logic [63:0] q, r, x;
                q = (lz == 7'd64) ? 64'd0 : qa;            // (a dividend of 0: no step)
                r = (lz == 7'd64) ? 64'd0 : rem;
                q = neg  ? 64'd0 - q : q;
                r = rneg ? 64'd0 - r : r;
                x = o[1] ? r : q;
                result <= w ? {{32{x[31]}}, x[31:0]} : x;
            end
            S_CLM: begin
                cacc <= cstep;
                ca   <= ca << 16;
                cb   <= cb >> 16;
                cnt  <= cnt - 7'd1;
                if (cnt == 7'd1)
                    case (o[1:0])
                        2'd1:    result <= cstep[63:0];        // clmul
                        2'd3:    result <= cstep[127:64];      // clmulh
                        default: result <= cstep[126:63];      // clmulr
                    endcase
            end
            S_DONE: ;
            default: ;
        endcase
        // division by zero: the result was set at the start (a word form: its extension)
        if (st == S_IDLE && start && !op[3] && op[2] && bp == 64'd0 && word)
            result <= op[1] ? {{32{ap[31]}}, ap[31:0]} : ~64'd0;
    end

endmodule : M4_MDU
