`timescale 1ns/1ps
//---------------------------------------------------------------------------
// M4_VLANE : one 64-bit lane of mmRISC-4's vector unit (P2 V1.1; Plan/P2.md 2.4, 8.1;
//            P0's prototype, Plan/P0_J.md 2.13, changed)
//
// VLEN 256 with 2 lanes: a vector register is 2 words of 64 bits in each lane, a word's
// address {register, beat}. The lane is a pipe that never stops: M4_VSEQ issues a µop only
// when its operands will be there and nothing collides (the rules below), once for all lanes,
// so the lanes can lie far from it and from each other.
//
//   R        the µop's register; the VRF read, the write of this cycle bypassed
//   X1, X2   the ALU (SEW 8 .. 64), 2 cycles: X1 takes W's result over its operand (a
//            dependent µop 2 cycles later), adds and does the shift's bits; X2 the shift's
//            bytes, min / max, merge, the logic, the compare's bits
//   Q, M1 .. M4  the multiplier, 8 DSPs: Q the operands as read, put into form (P2 V3); M1 AREG / BREG,
//            M2 MREG, M3 PREG, M4 the products as 2 rows, added to the accumulator. mul / macc / nmsac at
//            SEW 8 (8 products), 16 (4) and 32 (2 elements, the low 32 bits); qdot / qdotu (vd's 32-bit
//            elements += the dot product of 4 int8): 8 MACs a cycle. No instruction makes qdot in P2
//   N        what is made of a sum of twice the width (P2 V3): its half, rounded, saturated
//   W        the result written, one port for all
//
//   What widens and narrows, the high halves, the shifts that round (P2 V3; Plan/P2.md 8.6) all go through the
//   multiplier's pipe; in_sew is there the width of its sums, w:
//     Q     a half (a quarter, an eighth) of the vector's beat, any lane's (in_h1, in_h2), extended to w
//     WMUL, WMACC   op2 * op1 (+ the accumulator)
//     WADD, WSUB    op2 +- op1 * 1;  EXT  op1 * 1
//     MULH, SMUL    the lane's elements of n bits half by half, sums of 2n = w; N takes the high half (from
//                   bit n - 1 on, rounded)
//     SHR, SSHR     op2 >> op1: op2 * 2^(16 - amount) by digits of 16 bits, put together in M4 without a carry;
//                   the bits that fall out, whole there, round. SHR: N takes n = w / 2 bits (saturated), which go to the
//                   lane where they belong. SSHR at SEW 8: as MULH, half by half
//     SEW 64        in passes, one a cycle, each taking the sum of the one before from W: mul al * bl, + al * bh
//                   << 32, + ah * bl << 32; mulh al * bl, >> 32 + al * bh, + ah * bl, >> 32 + ah * bh
//
//   The VRF is 2 banks by the word address's bit 0 (LUT RAM, 3 reads and 1 write each): the
//   memory side (s_* a store's read on the third port, l_* a load's write) uses the bank
//   that the arithmetic leaves free. Writes have byte enables, so an element not enabled
//   keeps its value without the old one being read.
//
//   The accumulator (in_ac: it is vd itself): not needed in R. An older write to it is taken as
//   it passes W, up to M5, so dependent macc's go one a cycle.
//
// The issuer's rules, times counted from the cycles in which µops are given (in_v):
//   a source written by an ALU µop at t:     an ALU µop from t + 2 on, a multiplier's from t + 3
//          ... by a multiplier µop at t:     an ALU µop from t + 5 on, a multiplier's from t + 6
//          ... by one that ends in N at t:   a cycle later than these (MULH, but SEW 64; SHR; SSHR at SEW 8; SMUL's last)
//          the accumulator with in_ac:       from t + 1 on (without in_ac: as any source)
//   an ALU µop not at t + 3 of a multiplier µop (W); if it writes the same word, from t + 4 on. With N: t + 4, t + 5;
//       and no other multiplier µop at t + 1
//   the passes of an element one after the other
//   s_v at t + 5 of the ALU µop that wrote the word at the earliest (t + 8 of a multiplier's, t + 9 with N), and not
//       a cycle after a µop that reads its accumulator from that bank
//   l_v not at t + 4 of an ALU µop (t + 7 of a multiplier's, t + 8 with N) that writes the same bank; a µop that
//       reads the word: in the same cycle as l_v or later (R is a cycle after in_v)
//---------------------------------------------------------------------------
module M4_VLANE #(
    parameter int AW = 6,                     // the words: 32 registers of 2 beats
    parameter int TW = 4,                     // a tag carried along
    parameter int HW = 2                      // a word of 32 bits of the vector's beat
)(
    input  logic          clk,
    input  logic          rst_n,

    input  logic          in_v,
    input  logic [6:0]    in_op,
    input  logic [1:0]    in_sew,             // 0: 8, 1: 16, 2: 32, 3: 64
    input  logic [1:0]    in_es,              // the size of the elements written (in_en)
    input  logic [14:0]   in_f,               // the multiplier's form (f_t below)
    input  logic [HW-1:0] in_h1,              // the word that op1, op2 are taken from
    input  logic [HW-1:0] in_h2,
    input  logic [1:0]    vxrm,               // (does not change while the lane works)
    input  logic [AW-1:0] in_vd,
    input  logic [AW-1:0] in_vs1,
    input  logic [AW-1:0] in_vs2,
    input  logic [AW-1:0] in_vs3,             // the accumulator
    input  logic          in_ac,              // it is vd
    input  logic          in_sx,              // op1 is in_x (replicated to SEW), not vs1
    input  logic [63:0]   in_x,
    input  logic [7:0]    in_en,              // the elements written (element i of the lane: bit i)
    input  logic [7:0]    in_m,               // by element: merge's choice of op1; adc's carry, sbc's borrow
    input  logic [TW-1:0] in_t,

    output logic          w_v,                // a µop done, its write in this cycle
    output logic [AW-1:0] w_vd,
    output logic [7:0]    w_be,
    output logic [63:0]   w_d,
    output logic [7:0]    w_c,                // the compare's bits, by element (nothing written then; bits that are no element: any)
    output logic [TW-1:0] w_t,
    output logic          w_sat,              // an element written was saturated

    // between the lanes: the operands in Q, this lane's and the whole beat's; what N makes of 32 bits, and
    // what this lane gets
    output logic [63:0]   q1_o,
    output logic [63:0]   q2_o,
    input  logic [32*2**HW-1:0] q1_i,
    input  logic [32*2**HW-1:0] q2_i,
    output logic [31:0]   n_o,
    output logic [3:0]    ns_o,               // saturated, by byte
    input  logic [63:0]   n_i,
    input  logic [7:0]    ns_i,

    // the memory side
    input  logic          s_v,
    input  logic [AW-1:0] s_a,
    output logic [63:0]   s_d,                // a cycle after s_v
    input  logic          l_v,
    input  logic [AW-1:0] l_a,
    input  logic [7:0]    l_be,
    input  logic [63:0]   l_d
);
    // the µops (op1: vs1 or x; op2: vs2). [4]: the multiplier; [5]: a compare; [6]: P2 V3's
    localparam logic [6:0] ADD = 7'd0, SUB = 7'd1, RSUB = 7'd2, AND = 7'd3, OR = 7'd4, XOR = 7'd5,
                           MINU = 7'd6, MIN = 7'd7, MAXU = 7'd8, MAX = 7'd9,
                           SLL = 7'd10, SRL = 7'd11, SRA = 7'd12, MERGE = 7'd13, ADC = 7'd14, SBC = 7'd15,
                           MUL = 7'd16, MACC = 7'd17, NMSAC = 7'd18, QDOT = 7'd19, QDOTU = 7'd20,
                           CEQ = 7'd32, CNE = 7'd33, CLTU = 7'd34, CLT = 7'd35, CLEU = 7'd36, CLE = 7'd37,
                           CGTU = 7'd38, CGT = 7'd39, CADC = 7'd40, CSBC = 7'd41,
                           SADDU = 7'd64, SADD = 7'd65, SSUBU = 7'd66, SSUB = 7'd67, AADDU = 7'd68, AADD = 7'd69, ASUBU = 7'd70, ASUB = 7'd71,
                           WMUL = 7'd80, WMACC = 7'd81, WADD = 7'd82, WSUB = 7'd83, EXT = 7'd84, MULH = 7'd85, SMUL = 7'd86, SHR = 7'd87, SSHR = 7'd88;
    typedef struct packed {
        logic [1:0] hm;                       // the lane's upper (lower) half is not written
        logic       clip;                     // SHR: saturated to n bits, rounded (else cut)
        logic [1:0] b1;                       // op1's quarter or eighth: the place in its word of 32 bits
        logic [1:0] e1;                       // op1 is extended from w / 2 (0), w / 4, w / 8
        logic       w2, w1;                   // op2, op1 are extended (else the lane's own 64 bits)
        logic       s2, s1;                   // they are signed
        logic       x64, lq;                  // SEW 64 in passes; the last pass (1 without passes)
        logic [1:0] q;                        // the pass
    } f_t;

    // byte k ends (begins) an element of SEW s
    function automatic logic etop(input int k, input logic [1:0] s);
        case (s)                               // a table (k is a constant): no arithmetic on s
            2'd0:    return 1'b1;
            2'd1:    return k % 2 == 1;
            2'd2:    return k % 4 == 3;
            default: return k == 7;
        endcase
    endfunction
    function automatic logic ebot(input int k, input logic [1:0] s);
        return k == 0 ? 1'b1 : etop(k - 1, s);
    endfunction
    function automatic logic etop1(input int k, input logic [3:0] s);      // (SEW one-hot)
        return s[0] | (s[1] && k % 2 == 1) | (s[2] && k % 4 == 3) | (k == 7);
    endfunction
    // a bit an element, spread to its bytes
    function automatic logic [7:0] en_b(input logic [7:0] en, input logic [1:0] s);
        logic [7:0] r;
        for (int k = 0; k < 8; k++) r[k] = en[k >> s];
        return r;
    endfunction
    // the add of SEW s on one carry chain, a separator bit above each byte: in an element 1 + 0, the
    // carry goes on; at its end n + n: the sum bit is the element's carry out, and n the carry into the
    // next one. {the first element's carry, y, x}, made a stage ahead from the carries by element
    function automatic logic [16:0] seps(input logic [7:0] ci, input logic [1:0] s);
        logic [16:0] r;
        logic [7:0]  cb;
        cb = en_b(ci, s);                      // byte k: its element's carry in
        for (int k = 0; k < 8; k++) begin
            r[k]     = etop(k, s) ? (k < 7 && cb[(k + 1) % 8]) : 1'b1;
            r[8 + k] = etop(k, s) ? (k < 7 && cb[(k + 1) % 8]) : 1'b0;
        end
        r[16] = cb[0];
        return r;
    endfunction
    function automatic logic [71:0] seg_add(input logic [63:0] a, input logic [63:0] b, input logic [16:0] sp);
        logic [72:0] x, y, z;
        x[0] = sp[16]; y[0] = sp[16];
        for (int k = 0; k < 8; k++) begin
            x[9*k + 1 +: 8] = a[8*k +: 8];
            y[9*k + 1 +: 8] = b[8*k +: 8];
            x[9*k + 9]      = sp[k];
            y[9*k + 9]      = sp[8 + k];
        end
        z = x + y;
        return z[72:1];
    endfunction
    function automatic logic [63:0] seg_sum(input logic [71:0] z);
        logic [63:0] r;
        for (int k = 0; k < 8; k++) r[8*k +: 8] = z[9*k +: 8];
        return r;
    endfunction
    function automatic logic [63:0] rev(input logic [63:0] a);
        logic [63:0] r;
        for (int i = 0; i < 64; i++) r[i] = a[63 - i];
        return r;
    endfunction

    function automatic logic acc(input logic [6:0] op);
        return op == MACC || op == NMSAC || op == QDOT || op == QDOTU || op == WMACC;
    endfunction

    //-----------------------------------------------------------------------
    // R
    //-----------------------------------------------------------------------
    // (keep: these are the same in all lanes, and bit 0 of the words is mostly the same: one register for
    // all of them would reach over the VRFs of every lane)
    (* keep = "true" *) logic          r_v, r_sx, r_ac;
    (* keep = "true" *) logic [6:0]    r_op;
    (* keep = "true" *) logic [AW-1:0] r_vd, r_vs1, r_vs2, r_vs3;
    (* keep = "true" *) logic [1:0]    r_sew, r_es;
    f_t            r_f;
    logic [HW-1:0] r_h1, r_h2;
    logic [63:0]   r_x;
    logic [7:0]    r_en, r_m;
    logic [TW-1:0] r_t;
    always_ff @(posedge clk or negedge rst_n) if (!rst_n) r_v <= 1'b0; else r_v <= in_v;
    always_ff @(posedge clk) begin
        r_op <= in_op; r_sew <= in_sew; r_vd <= in_vd; r_vs1 <= in_vs1; r_vs2 <= in_vs2; r_vs3 <= in_vs3; r_ac <= in_ac;
        r_sx <= in_sx; r_x <= in_x; r_en <= in_en; r_m <= in_m; r_t <= in_t;
        r_es <= in_es; r_f <= f_t'(in_f); r_h1 <= in_h1; r_h2 <= in_h2;
    end
    // made a stage ahead: what is written into W at the end of this cycle (n_*) and will be read past the VRF, by byte
    logic          n_v;
    logic [2:0]    rm;                         // vxrm: to odd, to even, up (a register: it changes with nothing here)
    always_ff @(posedge clk) rm <= {vxrm == 2'd3, vxrm == 2'd1, vxrm == 2'd0};
    logic [AW-1:0] n_vd;
    logic [7:0]    n_be;
    logic [7:0]    r_f1, r_f2, r_f3;
    logic          r_mul, r_mac;               // the multiplier's; it reads an accumulator
    logic [1:0]    r_a3;                       // it is in bank b
    always_ff @(posedge clk) begin
        for (int k = 0; k < 8; k++) begin
            r_f1[k] <= n_v && n_be[k] && n_vd == in_vs1;
            r_f2[k] <= n_v && n_be[k] && n_vd == in_vs2;
            r_f3[k] <= n_v && n_be[k] && n_vd == in_vs3;
        end
        r_mul <= in_op[4];
        r_mac <= acc(in_op) && in_f[1:0] == 2'd0;           // (a later pass goes on from the one before)
        r_a3  <= {2{in_v && acc(in_op) && in_f[1:0] == 2'd0}} & {in_vs3[0], !in_vs3[0]};
    end

    // the VRF: a RAM a byte of a bank
    logic [63:0] rd1 [2], rd2 [2], rd3 [2];
    for (genvar b = 0; b < 2; b++) begin : g_bk
        logic          we;
        logic [AW-2:0] wa, a3;
        logic [7:0]    be;
        logic [63:0]   wd;
        logic          mine;
        assign mine = w_v && w_vd[0] == 1'(b);
        assign we   = mine || (l_v && l_a[0] == 1'(b));
        assign wa   = mine ? w_vd[AW-1:1] : l_a[AW-1:1];
        assign be   = mine ? w_be : l_be;
        assign wd   = mine ? w_d : l_d;
        assign a3   = r_a3[b] ? r_vs3[AW-1:1] : s_a[AW-1:1];
        for (genvar k = 0; k < 8; k++) begin : g_by
            (* ram_style = "distributed" *) logic [7:0] m [2**(AW-1)];
            initial for (int i = 0; i < 2**(AW-1); i++) m[i] = '0;
            always_ff @(posedge clk) if (we && be[k]) m[wa] <= wd[8*k +: 8];
            assign rd1[b][8*k +: 8] = m[r_vs1[AW-1:1]];
            assign rd2[b][8*k +: 8] = m[r_vs2[AW-1:1]];
            assign rd3[b][8*k +: 8] = m[a3];
        end
    end
    always_ff @(posedge clk) s_d <= rd3[s_a[0]];

    logic [63:0] op1, op2, op3;
    always_comb begin
        op1 = rd1[r_vs1[0]]; op2 = rd2[r_vs2[0]]; op3 = rd3[r_vs3[0]];
        for (int k = 0; k < 8; k++) begin
            if (r_f1[k]) op1[8*k +: 8] = w_d[8*k +: 8];
            if (r_f2[k]) op2[8*k +: 8] = w_d[8*k +: 8];
            if (r_f3[k]) op3[8*k +: 8] = w_d[8*k +: 8];
        end
        if (r_sx) op1 = r_x;
    end

    //-----------------------------------------------------------------------
    // X1: the add, the shift by 0 to 7 bits
    //-----------------------------------------------------------------------
    logic          x_v, y_v;                   // an ALU µop in X1, X2
    logic [AW-1:0] x_vd, y_vd;
    logic [7:0]    x_be, y_be;
    logic [TW-1:0] x_t, y_t;
    logic [5:1]    m_v;                        // a multiplier µop in Q, M1 .. M4
    logic [AW-1:0] m_vd [6];
    logic [7:0]    m_be [6];
    logic          m_n [6];                    // it ends in N
    logic          m_w;                        // its sum goes to W
    logic          nn_v;                       // N
    logic [AW-1:0] nn_vd;
    logic [7:0]    nn_be;
    logic [TW-1:0] nn_t;

    // what is written into W at the end of this cycle: X1 of the µop in R takes it (x_f1, x_f2)
    always_comb begin
        m_w  = m_v[5] && !m_n[5];
        n_v  = y_v | m_w | nn_v;
        n_vd = nn_v ? nn_vd : m_w ? m_vd[5] : y_vd;
        n_be = nn_v ? nn_be : m_w ? m_be[5] : y_be;
    end

    logic [63:0] x_a, x_b;
    (* keep = "true" *) logic [7:0] x_f1, x_f2;    // W's result over the operand, by byte
    logic [16:0] x_sp;
    logic [3:0]  x_sw;                         // SEW one-hot
    logic        x_na, x_nb, x_l, x_sgn, x_sra;    // the add's operands inverted; a left shift
    // X2's selects, made in R
    typedef struct packed {
        logic sum, land, lor, lxor, mm, mg, sh;    // the result
        logic sat, avg, sub;                       // (P2 V3) the sum saturated; its half, rounded; op2 - op1
        logic min, sgn;                            // min / max: the smaller; signed
        logic cq, cc, cs, ci;                      // compares: equal, the carry, signed less; inverted
        logic l;
    } sel_t;
    sel_t        x_s, y_s;
    logic [7:0]  x_m, y_m;                     // merge's choice, by byte
    logic [2:0]  x_sm;                         // the shift amount's bits 5:3 that count
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin x_v <= 1'b0; y_v <= 1'b0; end
        else        begin x_v <= r_v && !r_mul; y_v <= x_v; end
    end
    always_ff @(posedge clk) begin
        logic sb, sr;                          // op2 - op1, op1 - op2
        sr = r_op == RSUB || r_op == CGTU || r_op == CGT || r_op == CLEU || r_op == CLE;
        sb = r_op == SUB || r_op == MINU || r_op == MIN || r_op == MAXU || r_op == MAX || r_op == SBC ||
             r_op == SSUBU || r_op == SSUB || r_op == ASUBU || r_op == ASUB || r_op == CLTU || r_op == CLT || r_op == CSBC;
        x_vd <= r_vd; x_t <= r_t; x_be <= r_op[5] ? 8'd0 : en_b(r_en, r_es);
        x_a  <= op1; x_b <= op2;
        for (int k = 0; k < 8; k++) begin
            x_f1[k] <= n_v && n_be[k] && n_vd == r_vs1 && !r_sx;
            x_f2[k] <= n_v && n_be[k] && n_vd == r_vs2;
        end
        x_na <= sb; x_nb <= sr;
        x_sp <= seps((r_op == ADC || r_op == CADC) ? r_m : (r_op == SBC || r_op == CSBC) ? ~r_m : {8{sb || sr}}, r_sew);
        x_sw <= 4'b0001 << r_sew;
        x_l  <= r_op == SLL; x_sra <= r_op == SRA;
        x_sm <= {r_sew == 2'd3, r_sew[1], r_sew != 2'd0};
        x_m  <= en_b(r_m, r_sew);
        x_s.sum  <= r_op == ADD || r_op == SUB || r_op == RSUB || r_op == ADC || r_op == SBC;
        x_s.sat  <= r_op == SADDU || r_op == SADD || r_op == SSUBU || r_op == SSUB;
        x_s.avg  <= r_op == AADDU || r_op == AADD || r_op == ASUBU || r_op == ASUB;
        x_s.sub  <= r_op == SSUBU || r_op == SSUB || r_op == ASUBU || r_op == ASUB;
        x_s.land <= r_op == AND; x_s.lor <= r_op == OR; x_s.lxor <= r_op == XOR;
        x_s.mm   <= r_op == MINU || r_op == MIN || r_op == MAXU || r_op == MAX;
        x_s.min  <= r_op == MINU || r_op == MIN;
        x_s.sgn  <= r_op == MIN || r_op == MAX || r_op == CLT || r_op == CLE || r_op == CGT ||
                    r_op == SADD || r_op == SSUB || r_op == AADD || r_op == ASUB;
        x_s.mg   <= r_op == MERGE;
        x_s.sh   <= r_op == SLL || r_op == SRL || r_op == SRA;
        x_s.l    <= r_op == SLL;
        x_s.cq   <= r_op == CEQ || r_op == CNE;
        x_s.cc   <= r_op == CADC || r_op == CSBC;
        x_s.cs   <= r_op == CLTU || r_op == CLT || r_op == CLEU || r_op == CLE || r_op == CGTU || r_op == CGT;
        x_s.ci   <= r_op == CNE || r_op == CLEU || r_op == CLE || r_op == CSBC;
    end

    logic [63:0] a, b;                         // op1, op2
    always_comb
        for (int k = 0; k < 8; k++) begin
            a[8*k +: 8] = x_f1[k] ? w_d[8*k +: 8] : x_a[8*k +: 8];
            b[8*k +: 8] = x_f2[k] ? w_d[8*k +: 8] : x_b[8*k +: 8];
        end
    // the shift, always to the right: for a left shift the lane's bits (and so its elements) reversed
    logic [63:0] sh1;                          // shifted by the amount's bits 2:0
    logic [7:0]  shs;                          // by byte: what is shifted in
    logic [7:0][2:0] shq;                      // by byte: the bytes to go
    always_comb begin
        logic [63:0] d;
        logic [7:0]  am [8];                   // byte k's element's amount (its lowest byte)
        logic [7:0]  sg;
        d = x_l ? rev(b) : b;
        for (int k = 0; k < 8; k++) begin
            am[k] = (a[8*k +: 8] & {8{x_sw[0]}}) | (a[16*(k/2) +: 8] & {8{x_sw[1]}}) |
                    (a[32*(k/4) +: 8] & {8{x_sw[2]}}) | (a[7:0] & {8{x_sw[3]}});
        end
        for (int k = 0; k < 8; k++)
            sg[k] = x_sra & ((b[8*k + 7] & x_sw[0]) | (b[16*(k/2) + 15] & x_sw[1]) | (b[32*(k/4) + 31] & x_sw[2]) | (b[63] & x_sw[3]));
        for (int k = 0; k < 8; k++) begin
            logic [7:0]  h, q;
            logic        t;
            t = (x_sw[0]) | (x_sw[1] && k % 2 == 1) | (x_sw[2] && k % 4 == 3) | (k == 7);
            q = x_l ? am[7 - k] : am[k];
            h = t ? {8{sg[k]}} : d[(8*k + 8) % 64 +: 8];
            sh1[8*k +: 8] = 8'({h, d[8*k +: 8]} >> q[2:0]);
            shs[k] = sg[k];
            shq[k] = q[5:3] & x_sm;
        end
    end

    //-----------------------------------------------------------------------
    // X2: the shift by bytes, the selects
    //-----------------------------------------------------------------------
    logic [63:0] y_a, y_b, y_sh;
    logic [71:0] y_z;
    logic [7:0]  y_ss;
    logic [7:0][2:0] y_q;
    logic [3:0]  y_sw;
    always_ff @(posedge clk) begin
        y_vd <= x_vd; y_be <= x_be; y_t <= x_t; y_s <= x_s; y_m <= x_m; y_sw <= x_sw;
        y_a <= a; y_b <= b; y_sh <= sh1; y_ss <= shs; y_q <= shq;
        y_z <= seg_add(a ^ {64{x_na}}, b ^ {64{x_nb}}, x_sp);
    end
    logic [63:0] ares;
    logic [7:0]  acmp;
    logic        asat;
    always_comb begin
        logic [63:0] s0, s1, s2, sum, hv, av;
        logic [7:0]  lt, eq, eqe, p, ltb, sg, rr, tp;
        // the bytes: 1, 2, 4 places down, within the element (the amounts are 0 where they would leave a smaller one)
        for (int k = 0; k < 8; k++) begin
            logic i1;                          // the byte 1 above (below: 2) is in the element
            i1 = (y_sw[1] && k % 2 == 0) || (y_sw[2] && k % 4 != 3) || (y_sw[3] && k != 7);
            s0[8*k +: 8] = !y_q[k][0] ? y_sh[8*k +: 8] : (i1 ? y_sh[(8*k + 8) % 64 +: 8] : {8{y_ss[k]}});
        end
        for (int k = 0; k < 8; k++) begin
            logic i2;
            i2 = (y_sw[2] && k % 4 < 2) || (y_sw[3] && k < 6);
            s1[8*k +: 8] = !y_q[k][1] ? s0[8*k +: 8] : (i2 ? s0[(8*k + 16) % 64 +: 8] : {8{y_ss[k]}});
        end
        for (int k = 0; k < 8; k++)
            s2[8*k +: 8] = !y_q[k][2] ? s1[8*k +: 8] : (k < 4 ? s1[(8*k + 32) % 64 +: 8] : {8{y_ss[k]}});
        if (y_s.l) s2 = rev(s2);
        // op2 < op1 (after op1 - op2: op1 < op2), at each byte as if it ended an element
        sum = seg_sum(y_z);
        for (int k = 0; k < 8; k++) begin
            logic sa, sb;
            sa = y_a[8*k + 7]; sb = y_b[8*k + 7];
            ltb[k] = !y_z[9*k + 8];
            lt[k]  = (y_s.sgn && (sa ^ sb)) ? !ltb[k] : ltb[k];
            eq[k]  = y_a[8*k +: 8] == y_b[8*k +: 8];
            // the sum's bit above its top one, for the half; is it out of range? (op1's sign as it is added)
            tp[k]  = y_s.sgn ? sb ^ sa ^ y_s.sub ^ !ltb[k] : y_s.sub ^ !ltb[k];
            if (y_s.sat) lt[k] = y_s.sgn ? (sb ~^ (sa ^ y_s.sub)) & (sum[8*k + 7] ^ sb) : y_s.sub ^ !ltb[k];
        end
        // the half: 1 down, the bit that falls out rounds
        for (int k = 0; k < 8; k++) begin
            logic t;
            t = (y_sw[0]) | (y_sw[1] && k % 2 == 1) | (y_sw[2] && k % 4 == 3) | (k == 7);
            hv[8*k +: 8] = {t ? tp[k] : sum[(8*k + 8) % 64], sum[8*k + 1 +: 7]};
        end
        rr = '0;
        for (int e = 0; e < 8; e++) begin
            logic v0, v1;
            v0 = (sum[8*e] & y_sw[0]) | (sum[16*(e%4)] & y_sw[1]) | (sum[32*(e%2)] & y_sw[2]) | (sum[0] & y_sw[3]);
            v1 = (sum[8*e + 1] & y_sw[0]) | (sum[16*(e%4) + 1] & y_sw[1]) | (sum[32*(e%2) + 1] & y_sw[2]) | (sum[1] & y_sw[3]);
            rr[e] = v0 & (rm[0] | (rm[1] & v1) | (rm[2] & !v1));
        end
        av = seg_sum(seg_add(hv, 64'd0, seps(rr, {y_sw[3] | y_sw[2], y_sw[3] | y_sw[1]})));
        // spread from the element's last byte; min / max and merge: op1 there
        for (int k = 0; k < 8; k++) begin
            p[k]   = (lt[k] & y_sw[0]) | (lt[2*(k/2) + 1] & y_sw[1]) | (lt[4*(k/4) + 3] & y_sw[2]) | (lt[7] & y_sw[3]);
            sg[k]  = (y_b[8*k + 7] & y_sw[0]) | (y_b[16*(k/2) + 15] & y_sw[1]) | (y_b[32*(k/4) + 31] & y_sw[2]) | (y_b[63] & y_sw[3]);
            p[k]   = y_s.mg ? y_m[k] : (p[k] ~^ !y_s.min);
        end
        asat = y_s.sat && |(p & y_be);
        for (int k = 0; k < 8; k++)
            ares[8*k +: 8] = (sum[8*k +: 8] & {8{y_s.sum | (y_s.sat & !p[k])}}) | (av[8*k +: 8] & {8{y_s.avg}}) |
                             // out of range: all ones, 0; the largest or the smallest signed one, as op2's sign says
                             ({y_s.sgn ? sg[k] ^ !etop1(k, y_sw) : !y_s.sub, {7{y_s.sgn ? !sg[k] : !y_s.sub}}} & {8{y_s.sat & p[k]}}) |
                             (s2[8*k +: 8] & {8{y_s.sh}}) |
                             (y_a[8*k +: 8] & y_b[8*k +: 8] & {8{y_s.land | y_s.lor}}) | ((y_a[8*k +: 8] ^ y_b[8*k +: 8]) & {8{y_s.lxor | y_s.lor}}) |
                             (y_a[8*k +: 8] & {8{(y_s.mm | y_s.mg) &  p[k]}}) | (y_b[8*k +: 8] & {8{(y_s.mm | y_s.mg) & !p[k]}});
        // the compare's bits: element e's from its last byte
        for (int e = 0; e < 8; e++) begin
            logic q, l, c;
            q = (eq[e] & y_sw[0]) | (e < 4 && (&eq[2*(e%4) +: 2]) & y_sw[1]) | (e < 2 && (&eq[4*(e%2) +: 4]) & y_sw[2]) | (e < 1 && (&eq) & y_sw[3]);
            l = (lt[e] & y_sw[0]) | (e < 4 && lt[2*(e%4) + 1] & y_sw[1]) | (e < 2 && lt[4*(e%2) + 3] & y_sw[2]) | (e < 1 && lt[7] & y_sw[3]);
            c = (!ltb[e] & y_sw[0]) | (e < 4 && !ltb[2*(e%4) + 1] & y_sw[1]) | (e < 2 && !ltb[4*(e%2) + 3] & y_sw[2]) | (e < 1 && !ltb[7] & y_sw[3]);
            acmp[e] = ((q & y_s.cq) | (l & y_s.cs) | (c & y_s.cc)) ^ y_s.ci;
        end
    end

    //-----------------------------------------------------------------------
    // Q: the multiplier's operands as read, put into form
    //-----------------------------------------------------------------------
    logic [6:0]    q_op;
    logic [1:0]    q_sew;                      // (qdot: 32)
    logic          q_dot;
    f_t            q_f;
    logic [HW-1:0] q_h1, q_h2;
    logic          q_mb, q_mh, q_mw, q_m64, q_sh, q_one;   // products of bytes, 16 bits, 32 bits, 32 bits whole; digits to shift; op1 * 1
    logic [63:0]   q_1, q_2;
    always_ff @(posedge clk) begin
        logic       q, p64;
        logic [1:0] w;
        q   = r_op == QDOT || r_op == QDOTU;
        p64 = r_f.x64 && (r_op == MUL || r_op == MACC || r_op == NMSAC) && r_f.q != 2'd0;     // << 32
        w   = p64 ? 2'd2 : r_sew;
        q_1 <= op1; q_2 <= op2;
        q_op <= r_op; q_dot <= q; q_sew <= q ? 2'd2 : w; q_f <= r_f; q_h1 <= r_h1; q_h2 <= r_h2;
        q_sh  <= r_op == SHR || r_op == SSHR;
        q_mb  <= q || w == 2'd0;
        q_mh  <= !q && w == 2'd1;
        q_mw  <= !q && w[1];
        q_m64 <= !q && w == 2'd3;
        q_one <= r_op == WADD || r_op == WSUB || r_op == EXT;
    end
    assign q1_o = q_1;
    assign q2_o = q_2;
    // 32 bits as elements of w from ones of half the size; q32: they are the upper half (a pass)
    function automatic logic [63:0] wext(input logic [31:0] h, input logic sg, input logic [1:0] w, input logic up);
        logic [63:0] r;
        r = '0;
        case (w)
            2'd1:    for (int e = 0; e < 4; e++) r[16*e +: 16] = {{8{sg & h[8*e + 7]}}, h[8*e +: 8]};
            2'd2:    for (int e = 0; e < 2; e++) r[32*e +: 32] = {{16{sg & h[16*e + 15]}}, h[16*e +: 16]};
            default: r = {{32{sg & h[31]}}, h};
        endcase
        return up ? {h, 32'd0} : r;
    endfunction
    logic signed [17:0] ma_n [8], mb_n [8];    // the DSPs' operands: product d of the lane
    logic [63:0] c_n;                          // the accumulator
    logic [2:0]  sq_n;                         // the shift's whole digits: by element of 32 bits; bit 5 of a 64-bit one's
    logic [63:0]   m_c [6];                    // the accumulator, down the pipe
    logic          m_a1;                       // ... read from the VRF for this one
    always_comb begin
        logic        up;
        logic [31:0] h1, h2;
        logic [15:0] g1;
        logic [7:0]  y1;
        logic [63:0] o1, o2, o3, rc;
        up = q_f.x64 && q_mw && !q_m64;
        h1 = q1_i[32*q_h1 +: 32]; h2 = q2_i[32*q_h2 +: 32];
        g1 = h1[16*q_f.b1[1] +: 16]; y1 = q_f.b1[0] ? g1[15:8] : g1[7:0];
        o1 = wext(h1, q_f.s1, q_sew, up);
        if (q_f.e1 == 2'd1) begin              // a quarter: 8 to 32, 16 to 64
            o1 = {{48{q_f.s1 & g1[15]}}, g1};
            if (!q_m64) o1 = {{24{q_f.s1 & g1[15]}}, g1[15:8], {24{q_f.s1 & g1[7]}}, g1[7:0]};
        end
        if (q_f.e1 == 2'd2) o1 = {{56{q_f.s1 & y1[7]}}, y1};
        if (!q_f.w1) o1 = q_1;
        o2 = q_f.w2 ? wext(h2, q_f.s2, q_sew, up) : q_2;
        // products
        o3 = q_one ? {15'd0, q_mh, 15'd0, q_mh | (q_mw & !q_m64), 15'd0, q_mh, 16'd1} : o2;
        for (int d = 0; d < 8; d++) begin
            ma_n[d] = {{10{(q_op != QDOTU) & o3[8*d + 7]}}, o3[8*d +: 8]} & {18{q_mb}};
            mb_n[d] = {{10{(q_op != QDOTU) & o1[8*d + 7]}}, o1[8*d +: 8]} & {18{q_mb}};
            if (d % 2 == 0) begin              // SEW 16; the digits to shift, signed where an element ends
                logic e;
                e = q_mh || (d % 4 == 2 && !q_m64) || d == 6;
                ma_n[d] |= {{2{q_sh & q_f.s2 & e & o3[8*d + 15]}}, o3[8*d +: 16] & {16{q_mh | q_sh}}};
                mb_n[d] |= {2'b00, o1[8*d +: 16] & {16{q_mh & !q_sh}}};
            end
            if (d % 4 != 3) begin              // SEW 32: al * bl, al * bh, ah * bl
                ma_n[d] |= {2'b00, o3[32*(d/4) + (d % 4 == 2 ? 16 : 0) +: 16] & {16{q_mw & !q_sh}}};
                mb_n[d] |= {2'b00, o1[32*(d/4) + (d % 4 == 1 ? 16 : 0) +: 16] & {16{q_mw & !q_sh}}};
            end
        end
        // 32 * 32, all 64 bits: ah * bh too, and the signs (extended above: bit 32)
        if (q_m64 && !q_sh) begin
            ma_n[2][17:16] = {2{o3[32]}}; ma_n[3] = {{2{o3[32]}}, o3[31:16]};
            mb_n[1][17:16] = {2{o1[32]}}; mb_n[3] = {{2{o1[32]}}, o1[31:16]};
        end
        // the shift: digit i * 2^(16 - its element's amount % 16)
        for (int i = 0; i < 4; i++) begin
            logic [3:0] a;
            a = q_mh ? o1[16*i +: 4] : q_m64 ? o1[3:0] : o1[32*(i/2) +: 4];
            if (q_op == SSHR && q_f.w1) a[3] = 1'b0;            // (SEW 8)
            if (q_sh) for (int j = 0; j < 17; j++) mb_n[2*i][j] = a == 4'(16 - j) && (j != 0);
        end
        if (q_sh) for (int i = 0; i < 4; i++) begin mb_n[2*i][17] = 1'b0; mb_n[2*i + 1] = '0; end
        sq_n = {o1[36], o1[5], o1[4]};
        // the accumulator: op2 for an addition; SMUL: the half that rounds
        rc = '0;
        if (|rm[1:0])
            case (q_sew)
                2'd1:    for (int e = 0; e < 4; e++) rc[16*e + 6]  = 1'b1;
                2'd2:    for (int e = 0; e < 2; e++) rc[32*e + 14] = 1'b1;
                default: rc[q_f.x64 ? 62 : 30] = 1'b1;
            endcase
        c_n = (m_c[1] & {64{m_a1}}) | (o2 & {64{q_op == WADD || q_op == WSUB}}) | (rc & {64{q_op == SMUL}});
    end

    //-----------------------------------------------------------------------
    // M1 .. M4: the multiplier
    //-----------------------------------------------------------------------
    logic signed [17:0] ma [8], mb [8];        // AREG / BREG
    logic [35:0]        mp [8];                // PREG
    always_ff @(posedge clk) begin ma <= ma_n; mb <= mb_n; end
`ifdef M4_ASIC
    // Booth's digits of 2 bits: 9 rows and the row of their +1's, carry-save adders to 2 rows; added in M3
    function automatic logic [71:0] mul_cs(input logic signed [17:0] x, input logic signed [17:0] y);
        logic [35:0] r [10];
        logic [35:0] q [10];
        logic [18:0] yy;
        int n, m;
        yy = {y, 1'b0};
        r[9] = '0;
        for (int i = 0; i < 9; i++) begin
            logic [2:0]  g;
            logic [35:0] t;
            g = yy[2*i +: 3];
            t = ({36{g[1] ^ g[0]}} & 36'(x)) | ({36{(g == 3'b011) || (g == 3'b100)}} & (36'(x) << 1));
            r[i] = (t ^ {36{g[2]}}) << (2*i);
            r[9][2*i] = g[2];
        end
        n = 10;
        for (int l = 0; l < 5; l++) begin      // 10, 7, 5, 4, 3, 2
            m = 0;
            for (int i = 0; i < 10; i++) q[i] = '0;
            for (int i = 0; i < 4; i++)
                if (3*i + 2 < n) begin
                    q[m]   = r[3*i] ^ r[3*i+1] ^ r[3*i+2];
                    q[m+1] = ((r[3*i] & r[3*i+1]) | (r[3*i] & r[3*i+2]) | (r[3*i+1] & r[3*i+2])) << 1;
                    m = m + 2;
                end
                else if (3*i < n) begin
                    q[m] = r[3*i]; m = m + 1;
                    if (3*i + 1 < n) begin q[m] = r[3*i+1]; m = m + 1; end
                end
            r = q; n = m;
        end
        return {r[1], r[0]};
    endfunction
    for (genvar d = 0; d < 8; d++) begin : g_mu
        logic [71:0] mm;
        always_ff @(posedge clk) begin
            mm    <= mul_cs(ma[d], mb[d]);
            mp[d] <= mm[71:36] + mm[35:0];
        end
    end
`else
    for (genvar d = 0; d < 8; d++) begin : g_mu
        logic signed [35:0] mm;                // MREG
        always_ff @(posedge clk) begin
            mm    <= ma[d] * mb[d];
            mp[d] <= mm;
        end
    end
`endif
    // the µops alongside
    typedef struct packed {
        logic       neg, dot, sh, m64;         // products subtracted; qdot; a shift; sums of 64 bits
        logic       cont, c32;                 // the accumulator is the pass's before; its upper half
        logic       hi, sm, clip, s2, x64, own;// N: the high half; from bit n - 1 on; saturated; signed; SEW 64; for this lane
        logic       rnd;                       // the shift rounds
        logic [1:0] q;
    } mk_t;
    mk_t           m_k [6];
    logic [1:0]    m_sew [6];
    logic          m_ac [6];
    logic [TW-1:0] m_t [6];
    logic [2:0]    m_sq [6];
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) m_v <= '0;
        else        m_v <= {m_v[4:1], r_v & r_mul};
    end
    always_ff @(posedge clk) begin
        logic [7:0] b;
        b = en_b(r_en, r_es);
        m_sew[1] <= '0; m_sq[1] <= '0;         // (q_sew, sq_n)
        m_vd[1] <= r_vd; m_be[1] <= r_f.lq ? b & ~{{4{r_f.hm[1]}}, {4{r_f.hm[0]}}} : 8'd0; m_t[1] <= r_t;
        m_n[1]  <= r_op == SHR || (r_op == SSHR && r_f.w1) || (r_op == MULH && !r_f.x64) || (r_op == SMUL && r_f.lq);
        m_ac[1] <= r_ac && r_mac;
        m_c[1]  <= op3; m_a1 <= r_mac;
        m_k[1].neg  <= r_op == NMSAC || r_op == WSUB;
        m_k[1].dot  <= r_op == QDOT || r_op == QDOTU;
        m_k[1].sh   <= r_op == SHR || r_op == SSHR;
        m_k[1].m64  <= r_sew == 2'd3 && !(r_f.x64 && (r_op == MUL || r_op == MACC || r_op == NMSAC) && r_f.q != 2'd0);
        m_k[1].cont <= r_f.x64 && r_f.q != 2'd0;
        m_k[1].c32  <= r_f.x64 && r_f.q[0] && (r_op == MULH || r_op == SMUL);
        m_k[1].hi   <= r_op == MULH; m_k[1].sm <= r_op == SMUL; m_k[1].clip <= r_f.clip; m_k[1].s2 <= r_f.s2;
        m_k[1].x64  <= r_f.x64; m_k[1].own <= r_op != SHR; m_k[1].q <= r_f.q;
        m_k[1].rnd  <= r_op == SSHR || r_f.clip;
        for (int j = 2; j <= 5; j++) begin
            m_k[j] <= m_k[j-1]; m_sew[j] <= j == 2 ? q_sew : m_sew[j-1]; m_vd[j] <= m_vd[j-1]; m_be[j] <= m_be[j-1];
            m_t[j] <= m_t[j-1]; m_ac[j] <= m_ac[j-1]; m_n[j] <= m_n[j-1]; m_sq[j] <= j == 2 ? sq_n : m_sq[j-1];
            for (int k = 0; k < 8; k++)        // an older write to the accumulator
                m_c[j][8*k +: 8] <= (m_ac[j-1] && w_v && w_be[k] && w_vd == m_vd[j-1]) ? w_d[8*k +: 8] : j == 2 ? c_n[8*k +: 8] : m_c[j-1][8*k +: 8];
        end
    end
    // M4: the products as 2 rows; 2 bits above 64 for the passes
    // the shift: digit i's product is what stays of it, above what goes into the digit below
    logic [63:0] shv;
    logic [3:0]  shr;                          // by element: the one that rounds
    always_comb begin
        logic [15:0] hi [4], lo [4];
        logic [3:0]  sg, lt, lz, hz;
        logic [1:0]  q;
        logic        q0, q1;
        for (int i = 0; i < 4; i++) begin
            hi[i] = mp[2*i][31:16]; lo[i] = mp[2*i][15:0]; sg[i] = mp[2*i][35];
            // (an amount of whole digits: the bit that fell out last is the digit below's top one)
            lt[i] = lo[i][15] | (i > 0 && hi[(i + 3) % 4][15]); lz[i] = |lo[i][14:0]; hz[i] = |hi[i][14:0] | (|lo[i]);
        end
        q  = m_sq[4][1:0]; q0 = m_sq[4][0]; q1 = m_sq[4][2];
        shr = '0;
        if (m_k[4].m64) begin
            shv[15:0]  = (q == 2'd0 ? hi[0] | lo[1] : 16'd0) | (q == 2'd1 ? hi[1] | lo[2] : 16'd0) | (q == 2'd2 ? hi[2] | lo[3] : 16'd0) | (q == 2'd3 ? hi[3] : 16'd0);
            shv[31:16] = (q == 2'd0 ? hi[1] | lo[2] : 16'd0) | (q == 2'd1 ? hi[2] | lo[3] : 16'd0) | (q == 2'd2 ? hi[3] : 16'd0) | (q == 2'd3 ? {16{sg[3]}} : 16'd0);
            shv[47:32] = (q == 2'd0 ? hi[2] | lo[3] : 16'd0) | (q == 2'd1 ? hi[3] : 16'd0) | (q[1] ? {16{sg[3]}} : 16'd0);
            shv[63:48] = q == 2'd0 ? hi[3] : {16{sg[3]}};
            shr[0] = rnd(q == 2'd0 ? lo[0][15] : lt[q], lz[q] | (q == 2'd1 & hz[0]) | (q == 2'd2 & (hz[1] | hz[0] | hi[0][15])) | (q == 2'd3 & (hz[2] | hz[1] | hi[1][15] | hz[0] | hi[0][15])), shv[0], rm);
        end else if (m_sew[4][1]) begin
            shv = {q1 ? {16{sg[3]}} : hi[3], q1 ? hi[3] : hi[2] | lo[3], q0 ? {16{sg[1]}} : hi[1], q0 ? hi[1] : hi[0] | lo[1]};
            shr[0] = rnd(q0 ? lt[1] : lo[0][15], q0 ? lz[1] | hz[0] : lz[0], shv[0], rm);
            shr[1] = rnd(q1 ? lt[3] : lo[2][15], q1 ? lz[3] | hz[2] : lz[2], shv[32], rm);
        end else begin
            shv = {hi[3], hi[2], hi[1], hi[0]};
            for (int i = 0; i < 4; i++) shr[i] = rnd(lo[i][15], lz[i], hi[i][0], rm);
        end
        shr &= {4{m_k[4].rnd}};
    end
    // the highest bit that fell out, were there others, the lowest that stays
    function automatic logic rnd(input logic g, input logic s, input logic l, input logic [2:0] rm);
        return (g & rm[0]) | (g & (s | l) & rm[1]) | ((g | s) & !l & rm[2]);
    endfunction
    logic [65:0] ps, pc;
    always_ff @(posedge clk) begin
        ps <= '0; pc <= '0;
        if (m_k[4].sh) ps <= {2'b00, shv};
        else if (m_k[4].dot) begin
            for (int e = 0; e < 2; e++) begin
                logic [31:0] p0, p1, p2, p3, u, v;
                p0 = mp[4*e][31:0]; p1 = mp[4*e + 1][31:0]; p2 = mp[4*e + 2][31:0]; p3 = mp[4*e + 3][31:0];
                u = p0 ^ p1 ^ p2;
                v = ((p0 & p1) | (p0 & p2) | (p1 & p2)) << 1;
                ps[32*e +: 32] <= u ^ v ^ p3;
                pc[32*e +: 32] <= ((u & v) | (u & p3) | (v & p3)) << 1;
            end
        end else case (m_sew[4])
            2'd0:    for (int d = 0; d < 8; d++) ps[8*d +: 8]   <= mp[d][7:0];
            2'd1:    for (int e = 0; e < 4; e++) ps[16*e +: 16] <= mp[2*e][15:0];
            2'd2:    for (int e = 0; e < 2; e++) begin
                logic [31:0] p0, p1, p2;
                p0 = mp[4*e][31:0]; p1 = {mp[4*e + 1][15:0], 16'd0}; p2 = {mp[4*e + 2][15:0], 16'd0};
                ps[32*e +: 32] <= p0 ^ p1 ^ p2;
                pc[32*e +: 32] <= ((p0 & p1) | (p0 & p2) | (p1 & p2)) << 1;
            end
            default: begin
                logic [65:0] p0, p1, p2;
                p0 = {mp[3][33:0], mp[0][31:0]}; p1 = {{14{mp[1][35]}}, mp[1], 16'd0}; p2 = {{14{mp[2][35]}}, mp[2], 16'd0};
                ps <= p0 ^ p1 ^ p2;
                pc <= ((p0 & p1) | (p0 & p2) | (p1 & p2)) << 1;
            end
        endcase
    end
    // ... + accumulator, or accumulator - rows: + ~ps + 1 + ~pc + 1, one 1 as the add's carry in, one in the
    // empty lowest bit of the carries' row
    logic        m5_n, m5_hi, m5_cx;
    logic [7:0]  m5_b, m5_f;                   // a byte begins an element; W's result is the accumulator
    logic [16:0] m5_sp;
    logic [1:0]  w_x;                          // the 2 bits above w_d
    always_ff @(posedge clk) begin
        m5_n  <= m_k[4].neg;
        m5_sp <= seps(m_k[4].sh ? {4'd0, shr} : {8{m_k[4].neg}}, m_sew[4]);
        m5_hi <= m_k[4].c32; m5_cx <= m_k[4].cont;
        for (int k = 0; k < 8; k++) begin
            m5_b[k] <= ebot(k, m_sew[4]);
            m5_f[k] <= (m_ac[4] && n_v && n_be[k] && n_vd == m_vd[4]) || (m_k[4].cont && !m_k[4].c32);
        end
    end
    logic [65:0] mres;
    always_comb begin
        logic [65:0] c, s, t, u, v;
        logic [71:0] z;
        for (int k = 0; k < 8; k++) c[8*k +: 8] = m5_f[k] ? w_d[8*k +: 8] : m_c[5][8*k +: 8];
        c[65:64] = m5_cx ? w_x : 2'd0;
        if (m5_hi) c = {{32{w_x[1]}}, w_x, w_d[63:32]};
        s = ps ^ {66{m5_n}}; t = pc ^ {66{m5_n}};
        u = c ^ s ^ t;
        v = ((c & s) | (c & t) | (s & t));
        v = {v[64:0], 1'b0};
        for (int k = 0; k < 8; k++) if (m5_b[k]) v[8*k] = m5_n;
        z = seg_add(u[63:0], v[63:0], m5_sp);
        mres = {u[65:64] + v[65:64] + 2'(z[71]), seg_sum(z)};
    end

    //-----------------------------------------------------------------------
    // N: sums of w = 2n bits to n
    //-----------------------------------------------------------------------
    logic [63:0]   nr;
    mk_t           nk;
    logic [1:0]    nw;
    logic          nz, nb;                     // SMUL at SEW 64: the bits below are 0; the lowest one that stays
    always_ff @(posedge clk or negedge rst_n) if (!rst_n) nn_v <= 1'b0; else nn_v <= m_v[5] && m_n[5];
    always_ff @(posedge clk) begin
        nr <= mres[63:0]; nk <= m_k[5]; nw <= m_sew[5]; nn_vd <= m_vd[5]; nn_be <= m_be[5]; nn_t <= m_t[5];
        // (with pass 1 here the sum of pass 0 is in W, with pass 3 that of 2)
        if (m_k[5].q == 2'd1) nz <= w_d[31:0] == 32'd0;
        if (m_k[5].q == 2'd3) begin nz <= nz && w_d[30:0] == 31'd0; nb <= w_d[31]; end
    end
    // the lowest bit after rounding: to even, a half more was added, 0 if nothing is left below; to odd
    function automatic logic odd(input logic b, input logic z, input logic [2:0] rm);
        return (b & !(rm[1] & z)) | (rm[2] & !z);
    endfunction
    logic [63:0] nres;
    logic [7:0]  nsat;
    always_comb begin
        logic [31:0] r;
        logic [3:0]  o;                        // out of range, by byte
        r = '0; o = '0;
        case (nw)
            2'd1:    for (int e = 0; e < 4; e++) begin
                logic [15:0] p; logic [7:0] q; logic s, x;
                p = nr[16*e +: 16];
                s = p[15];
                q = nk.hi ? p[15:8] : nk.sm ? {p[14:8], odd(p[7], p[6:0] == '0, rm)} : p[7:0];
                x = nk.sm ? p[15] ^ p[14] : nk.clip & (nk.s2 ? !(&p[15:7]) & (|p[15:7]) : |p[15:8]);
                if (x) q = {nk.s2 ? s & !nk.sm : 1'b1, {7{!(nk.s2 & s) | nk.sm}}};
                r[8*e +: 8] = q; o[e] = x;
            end
            2'd2:    for (int e = 0; e < 2; e++) begin
                logic [31:0] p; logic [15:0] q; logic s, x;
                p = nr[32*e +: 32];
                s = p[31];
                q = nk.hi ? p[31:16] : nk.sm ? {p[30:16], odd(p[15], p[14:0] == '0, rm)} : p[15:0];
                x = nk.sm ? p[31] ^ p[30] : nk.clip & (nk.s2 ? !(&p[31:15]) & (|p[31:15]) : |p[31:16]);
                if (x) q = {nk.s2 ? s & !nk.sm : 1'b1, {15{!(nk.s2 & s) | nk.sm}}};
                r[16*e +: 16] = q; o[2*e +: 2] = {2{x}};
            end
            default: begin
                logic [63:0] p; logic [31:0] q; logic s, x;
                p = nr;
                s = p[63];
                q = nk.hi ? p[63:32] : nk.sm ? {p[62:32], odd(p[31], p[30:0] == '0, rm)} : p[31:0];
                x = nk.sm ? p[63] ^ p[62] : nk.clip & (nk.s2 ? !(&p[63:31]) & (|p[63:31]) : |p[63:32]);
                if (x) q = {nk.s2 ? s & !nk.sm : 1'b1, {31{!(nk.s2 & s) | nk.sm}}};
                r = q; o = {4{x}};
            end
        endcase
        n_o = r; ns_o = o;
    end
    always_comb begin
        nres = nk.own ? {n_o, n_o} : n_i;
        nsat = nk.own ? {ns_o, ns_o} : ns_i;
        if (nk.x64) begin
            nres = (nr[63] ^ nr[62]) ? {1'b0, {63{1'b1}}} : {nr[62:0], odd(nb, nz, rm)};
            nsat = {8{nr[63] ^ nr[62]}};
        end
    end

    //-----------------------------------------------------------------------
    // W
    //-----------------------------------------------------------------------
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin w_v <= 1'b0; w_sat <= 1'b0; end
        else        begin w_v <= n_v; w_sat <= nn_v ? |(nsat & nn_be) : y_v && asat; end
    end
    always_ff @(posedge clk) begin
        w_vd <= n_vd;
        w_be <= n_be;
        w_t  <= nn_v ? nn_t : m_w ? m_t[5] : y_t;
        w_c  <= acmp;
        w_d  <= nn_v ? nres : m_w ? mres[63:0] : ares;
        w_x  <= mres[65:64];
    end
    // synthesis translate_off
    always_ff @(posedge clk) if (rst_n) begin
        if (2'(y_v) + 2'(m_w) + 2'(nn_v) > 2'd1) $error("M4_VLANE: two results reach W together");
        if (m_v[5] && m_k[5].cont && !w_v) $error("M4_VLANE: a pass without the one before it");
        if (l_v && w_v && |w_be && w_vd[0] == l_a[0]) $error("M4_VLANE: a load's write and W's in one bank");
        if (s_v && r_v && r_mac && r_vs3[0] == s_a[0]) $error("M4_VLANE: a store's read and the accumulator's in one bank");
    end
    // synthesis translate_on
endmodule : M4_VLANE
