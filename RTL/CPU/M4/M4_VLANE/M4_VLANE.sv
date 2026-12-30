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
//   M1 .. M5 the multiplier, 8 DSPs: M1 the operands (AREG / BREG), M2 MREG, M3 PREG, M4 the
//            products to 2 rows, M5 the accumulation. mul / macc / nmsac at SEW 8 (8 products),
//            16 (4) and 32 (2 elements, the low 32 bits); qdot / qdotu (vd's 32-bit elements +=
//            the dot product of 4 int8): 8 MACs a cycle. No instruction makes qdot in P2
//   W        the result written, one port for both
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
//          the accumulator with in_ac:       from t + 1 on (without in_ac: as any source)
//   an ALU µop not at t + 3 of a multiplier µop (W); if it writes the same word, from t + 4 on
//   s_v at t + 5 of the ALU µop that wrote the word at the earliest (t + 8 of a multiplier's), and not
//       a cycle after a µop that reads its accumulator from that bank
//   l_v not at t + 4 of an ALU µop (t + 7 of a multiplier's) that writes the same bank; a µop that
//       reads the word: in the same cycle as l_v or later (R is a cycle after in_v)
//---------------------------------------------------------------------------
module M4_VLANE #(
    parameter int AW = 6,                     // the words: 32 registers of 2 beats
    parameter int TW = 4                      // a tag carried along
)(
    input  logic          clk,
    input  logic          rst_n,

    input  logic          in_v,
    input  logic [5:0]    in_op,
    input  logic [1:0]    in_sew,             // 0: 8, 1: 16, 2: 32, 3: 64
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

    // the memory side
    input  logic          s_v,
    input  logic [AW-1:0] s_a,
    output logic [63:0]   s_d,                // a cycle after s_v
    input  logic          l_v,
    input  logic [AW-1:0] l_a,
    input  logic [7:0]    l_be,
    input  logic [63:0]   l_d
);
    // the µops (op1: vs1 or x; op2: vs2). [5:4]: 0 the ALU, 1 the multiplier, 2 a compare
    localparam logic [5:0] ADD = 6'd0, SUB = 6'd1, RSUB = 6'd2, AND = 6'd3, OR = 6'd4, XOR = 6'd5,
                           MINU = 6'd6, MIN = 6'd7, MAXU = 6'd8, MAX = 6'd9,
                           SLL = 6'd10, SRL = 6'd11, SRA = 6'd12, MERGE = 6'd13, ADC = 6'd14, SBC = 6'd15,
                           MUL = 6'd16, MACC = 6'd17, NMSAC = 6'd18, QDOT = 6'd19, QDOTU = 6'd20,
                           CEQ = 6'd32, CNE = 6'd33, CLTU = 6'd34, CLT = 6'd35, CLEU = 6'd36, CLE = 6'd37,
                           CGTU = 6'd38, CGT = 6'd39, CADC = 6'd40, CSBC = 6'd41;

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

    //-----------------------------------------------------------------------
    // R
    //-----------------------------------------------------------------------
    // (keep: these are the same in all lanes, and bit 0 of the words is mostly the same: one register for
    // all of them would reach over the VRFs of every lane)
    (* keep = "true" *) logic          r_v, r_sx, r_ac;
    (* keep = "true" *) logic [5:0]    r_op;
    (* keep = "true" *) logic [AW-1:0] r_vd, r_vs1, r_vs2, r_vs3;
    (* keep = "true" *) logic [1:0]    r_sew;
    logic [63:0]   r_x;
    logic [7:0]    r_en, r_m;
    logic [TW-1:0] r_t;
    always_ff @(posedge clk or negedge rst_n) if (!rst_n) r_v <= 1'b0; else r_v <= in_v;
    always_ff @(posedge clk) begin
        r_op <= in_op; r_sew <= in_sew; r_vd <= in_vd; r_vs1 <= in_vs1; r_vs2 <= in_vs2; r_vs3 <= in_vs3; r_ac <= in_ac;
        r_sx <= in_sx; r_x <= in_x; r_en <= in_en; r_m <= in_m; r_t <= in_t;
    end
    // made a stage ahead: what is written into W at the end of this cycle (n_*) and will be read past the VRF, by byte
    logic          n_v;
    logic [AW-1:0] n_vd;
    logic [7:0]    n_be;
    logic [7:0]    r_f1, r_f2, r_f3;
    logic          r_mul, r_mac;               // the multiplier's; it reads an accumulator
    logic [1:0]    r_a3;                       // it is in bank b
    logic          r_ms, r_mb, r_mh, r_mw;     // its operands: signed bytes; bytes, 16 bits, 32 bits
    always_ff @(posedge clk) begin
        for (int k = 0; k < 8; k++) begin
            r_f1[k] <= n_v && n_be[k] && n_vd == in_vs1;
            r_f2[k] <= n_v && n_be[k] && n_vd == in_vs2;
            r_f3[k] <= n_v && n_be[k] && n_vd == in_vs3;
        end
        r_mul <= in_op[4];
        r_mac <= in_op[4] && in_op != MUL;
        r_a3  <= {2{in_v && in_op[4] && in_op != MUL}} & {in_vs3[0], !in_vs3[0]};
        r_ms  <= in_op != QDOTU;
        r_mb  <= in_op == QDOT || in_op == QDOTU || in_sew == 2'd0;
        r_mh  <= !(in_op == QDOT || in_op == QDOTU) && in_sew == 2'd1;
        r_mw  <= !(in_op == QDOT || in_op == QDOTU) && in_sew[1];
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
    logic [5:1]    m_v;                        // a multiplier µop in M1 .. M5
    logic [AW-1:0] m_vd [6];
    logic [7:0]    m_be [6];

    // what is written into W at the end of this cycle: X1 of the µop in R takes it (x_f1, x_f2)
    always_comb begin
        n_v  = y_v | m_v[5];
        n_vd = m_v[5] ? m_vd[5] : y_vd;
        n_be = m_v[5] ? m_be[5] : y_be;
    end

    logic [63:0] x_a, x_b;
    (* keep = "true" *) logic [7:0] x_f1, x_f2;    // W's result over the operand, by byte
    logic [16:0] x_sp;
    logic [3:0]  x_sw;                         // SEW one-hot
    logic        x_na, x_nb, x_l, x_sgn, x_sra;    // the add's operands inverted; a left shift
    // X2's selects, made in R
    typedef struct packed {
        logic sum, land, lor, lxor, mm, mg, sh;    // the result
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
             r_op == CLTU || r_op == CLT || r_op == CSBC;
        x_vd <= r_vd; x_t <= r_t; x_be <= r_op[5] ? 8'd0 : en_b(r_en, r_sew);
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
        x_s.land <= r_op == AND; x_s.lor <= r_op == OR; x_s.lxor <= r_op == XOR;
        x_s.mm   <= r_op == MINU || r_op == MIN || r_op == MAXU || r_op == MAX;
        x_s.min  <= r_op == MINU || r_op == MIN;
        x_s.sgn  <= r_op == MIN || r_op == MAX || r_op == CLT || r_op == CLE || r_op == CGT;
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
    always_comb begin
        logic [63:0] s0, s1, s2, sum;
        logic [7:0]  lt, eq, eqe, p, ltb;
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
        end
        // spread from the element's last byte; min / max and merge: op1 there
        for (int k = 0; k < 8; k++) begin
            p[k]   = (lt[k] & y_sw[0]) | (lt[2*(k/2) + 1] & y_sw[1]) | (lt[4*(k/4) + 3] & y_sw[2]) | (lt[7] & y_sw[3]);
            p[k]   = y_s.mg ? y_m[k] : (p[k] ~^ !y_s.min);
        end
        for (int k = 0; k < 8; k++)
            ares[8*k +: 8] = (sum[8*k +: 8] & {8{y_s.sum}}) | (s2[8*k +: 8] & {8{y_s.sh}}) |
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
    // M1 .. M5: the multiplier
    //-----------------------------------------------------------------------
    // the DSPs' operands, made in R: product d of the lane
    logic signed [17:0] ma_n [8], mb_n [8];
    always_comb
        for (int d = 0; d < 8; d++) begin
            ma_n[d] = {{10{r_ms & op2[8*d + 7]}}, op2[8*d +: 8]} & {18{r_mb}};
            mb_n[d] = {{10{r_ms & op1[8*d + 7]}}, op1[8*d +: 8]} & {18{r_mb}};
            if (d % 2 == 0) begin              // SEW 16
                ma_n[d] |= {2'b00, op2[8*d +: 16] & {16{r_mh}}};
                mb_n[d] |= {2'b00, op1[8*d +: 16] & {16{r_mh}}};
            end
            if (d % 4 != 3) begin              // SEW 32: al * bl, al * bh, ah * bl
                ma_n[d] |= {2'b00, op2[32*(d/4) + (d % 4 == 2 ? 16 : 0) +: 16] & {16{r_mw}}};
                mb_n[d] |= {2'b00, op1[32*(d/4) + (d % 4 == 1 ? 16 : 0) +: 16] & {16{r_mw}}};
            end
        end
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
    logic [5:0]    m_op [6];
    logic [1:0]    m_sew [6];                  // (qdot: 32 from M1 on)
    logic          m_q [6], m_ac [6];
    logic [TW-1:0] m_t [6];
    logic [63:0]   m_c [6];                    // the accumulator
    logic          m_z;                        // there is none: 0 from M2 on
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) m_v <= '0;
        else        m_v <= {m_v[4:1], r_v & r_mul};
    end
    always_ff @(posedge clk) begin
        logic       q;
        logic [1:0] s;
        q = r_op == QDOT || r_op == QDOTU;
        s = q ? 2'd2 : r_sew;
        m_op[1] <= r_op; m_q[1] <= q; m_sew[1] <= s; m_vd[1] <= r_vd; m_be[1] <= en_b(r_en, s); m_t[1] <= r_t;
        m_ac[1] <= r_ac && r_mac;
        m_c[1]  <= op3; m_z <= !r_mac;
        for (int j = 2; j <= 5; j++) begin
            m_op[j] <= m_op[j-1]; m_q[j] <= m_q[j-1]; m_sew[j] <= m_sew[j-1]; m_vd[j] <= m_vd[j-1]; m_be[j] <= m_be[j-1];
            m_t[j] <= m_t[j-1]; m_ac[j] <= m_ac[j-1];
            for (int k = 0; k < 8; k++)        // an older write to the accumulator
                m_c[j][8*k +: 8] <= (m_ac[j-1] && w_v && w_be[k] && w_vd == m_vd[j-1]) ? w_d[8*k +: 8] : m_c[j-1][8*k +: 8] & {8{!(j == 2 && m_z)}};
        end
    end
    // M4: the products to 2 rows
    logic [63:0] ps, pc;
    always_ff @(posedge clk) begin
        ps <= '0; pc <= '0;
        if (m_q[3]) begin
            for (int e = 0; e < 2; e++) begin
                logic [31:0] p0, p1, p2, p3, u, v;
                p0 = mp[4*e][31:0]; p1 = mp[4*e + 1][31:0]; p2 = mp[4*e + 2][31:0]; p3 = mp[4*e + 3][31:0];
                u = p0 ^ p1 ^ p2;
                v = ((p0 & p1) | (p0 & p2) | (p1 & p2)) << 1;
                ps[32*e +: 32] <= u ^ v ^ p3;
                pc[32*e +: 32] <= ((u & v) | (u & p3) | (v & p3)) << 1;
            end
        end else case (m_sew[3])
            2'd0:    for (int d = 0; d < 8; d++) ps[8*d +: 8]   <= mp[d][7:0];
            2'd1:    for (int e = 0; e < 4; e++) ps[16*e +: 16] <= mp[2*e][15:0];
            default: for (int e = 0; e < 2; e++) begin
                logic [31:0] p0, p1, p2;
                p0 = mp[4*e][31:0]; p1 = {mp[4*e + 1][15:0], 16'd0}; p2 = {mp[4*e + 2][15:0], 16'd0};
                ps[32*e +: 32] <= p0 ^ p1 ^ p2;
                pc[32*e +: 32] <= ((p0 & p1) | (p0 & p2) | (p1 & p2)) << 1;
            end
        endcase
    end
    // M5: accumulator + rows, or - rows: + ~ps + 1 + ~pc + 1, one 1 as the add's carry in, one in the
    // empty lowest bit of the carries' row
    logic        m5_n;
    logic [7:0]  m5_b, m5_f;                   // a byte begins an element; W's result is the accumulator
    logic [16:0] m5_sp;
    always_ff @(posedge clk) begin
        m5_n  <= m_op[4] == NMSAC;
        m5_sp <= seps({8{m_op[4] == NMSAC}}, m_sew[4]);
        for (int k = 0; k < 8; k++) begin
            m5_b[k] <= ebot(k, m_sew[4]);
            m5_f[k] <= m_ac[4] && n_v && n_be[k] && n_vd == m_vd[4];
        end
    end
    logic [63:0] ps5, pc5;
    always_ff @(posedge clk) begin ps5 <= ps; pc5 <= pc; end
    logic [63:0] mres;
    always_comb begin
        logic [63:0] c, s, t, u, v;
        for (int k = 0; k < 8; k++) c[8*k +: 8] = m5_f[k] ? w_d[8*k +: 8] : m_c[5][8*k +: 8];
        s = ps5 ^ {64{m5_n}}; t = pc5 ^ {64{m5_n}};
        u = c ^ s ^ t;
        v = ((c & s) | (c & t) | (s & t));
        v = {v[62:0], 1'b0};
        for (int k = 0; k < 8; k++) if (m5_b[k]) v[8*k] = m5_n;
        mres = seg_sum(seg_add(u, v, m5_sp));
    end

    //-----------------------------------------------------------------------
    // W
    //-----------------------------------------------------------------------
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) w_v <= 1'b0;
        else        w_v <= n_v;
    end
    always_ff @(posedge clk) begin
        w_vd <= n_vd;
        w_be <= n_be;
        w_t  <= m_v[5] ? m_t[5] : y_t;
        w_c  <= acmp;
        w_d  <= m_v[5] ? mres : ares;
    end
    // synthesis translate_off
    always_ff @(posedge clk) if (rst_n) begin
        if (y_v && m_v[5]) $error("M4_VLANE: the ALU and the multiplier reach W together");
        if (l_v && w_v && |w_be && w_vd[0] == l_a[0]) $error("M4_VLANE: a load's write and W's in one bank");
        if (s_v && r_v && r_mac && r_vs3[0] == s_a[0]) $error("M4_VLANE: a store's read and the accumulator's in one bank");
    end
    // synthesis translate_on
endmodule : M4_VLANE
