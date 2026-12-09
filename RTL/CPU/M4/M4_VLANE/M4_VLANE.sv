`timescale 1ns/1ps
//---------------------------------------------------------------------------
// M4_VLANE : one 64-bit lane of mmRISC-4's vector unit
//            (P0 prototype, loop 6; Plan/P0_J.md 2.13; Doc/TARGET_SPEC 5.2)
//
// VLEN 256 is 4 lanes of 64 bits; a lane holds 64 bits of each of the 32
// vector registers (LUT RAM, 3 reads and 1 write) and runs the µops the
// sequencer gives it in order:
//   R   the µop's register (in_* taken when in_rdy); the VRF read at vs1,
//       vs2 and vd (the old value, for an accumulation or the elements not
//       enabled), the write of this cycle bypassed. The hazards are checked
//       here: R holds while a source is not ready
//   X   the ALU (SEW 8 .. 64): add, sub, rsub, and, or, xor, minu, min, maxu,
//       max, sll, srl, sra, mv; its operands bypass the result in W, so a
//       dependent ALU µop follows the next cycle (chaining). One cycle
//   X1 .. X4  the multiplier: 8 DSPs a lane (AREG / BREG at the end of R,
//       MREG, PREG), then the products put together (X3) and the
//       accumulation (X4). vmul / vmacc / vnmsac at SEW 8 (8 products), 16
//       (4) and 32 (2 elements, 3 partial products each, the low 32 bits);
//       vqdot / vqdotu (Zvqdotq: vd's 32-bit elements += the dot product of
//       4 int8 of vs2 and vs1): 8 products, 8 MACs a cycle
//   W   the result written (one port: the ALU's and the multiplier's never
//       meet, R holds an ALU µop that would)
//
// The sequencer gives per µop: the scalar of a .vx form already replicated
// to SEW (in_x, with in_sx), and the enabled elements of the lane (in_en: the
// mask v0 and vl together; element i of the lane is bit i, for SEW 16 bits
// 3:0, for SEW 32 bits 1:0, for SEW 64 bit 0). An element not enabled keeps
// vd's old value (mask- and tail-undisturbed).
//
// Hazards held in R: a source written by a multiplier µop in X1 .. X4 (its
// result comes through W, bypassed to R); for a multiplier µop, a source
// written by the ALU µop in X (the DSP takes its operands at the end of R,
// past the bypass in X); an ALU µop while a multiplier µop is in X3 (both
// would reach W together) or writes its vd in X1 / X2 (it would write after).
//---------------------------------------------------------------------------
module M4_VLANE (
    input  logic        clk,
    input  logic        rst_n,

    input  logic        in_v,
    input  logic [4:0]  in_op,
    input  logic [1:0]  in_sew,               // 0: 8, 1: 16, 2: 32, 3: 64
    input  logic [4:0]  in_vd,
    input  logic [4:0]  in_vs1,
    input  logic [4:0]  in_vs2,
    input  logic        in_sx,                // op1 is in_x, not vs1
    input  logic [63:0] in_x,
    input  logic [7:0]  in_en,
    output logic        in_rdy,

    output logic        w_v,                  // the write of this cycle
    output logic [4:0]  w_vd,
    output logic [63:0] w_d
);
    // the µops (op1: vs1 or x; op2: vs2)
    localparam logic [4:0] ADD = 5'd0, SUB = 5'd1, RSUB = 5'd2, AND = 5'd3, OR = 5'd4, XOR = 5'd5,
                           MINU = 5'd6, MIN = 5'd7, MAXU = 5'd8, MAX = 5'd9,
                           SLL = 5'd10, SRL = 5'd11, SRA = 5'd12, MV = 5'd13,
                           MUL = 5'd16, MACC = 5'd17, NMSAC = 5'd18, QDOT = 5'd19, QDOTU = 5'd20;

    // byte k ends an element of SEW s
    function automatic logic etop(input int k, input logic [1:0] s);
        case (s)                               // a table (k is a constant): no arithmetic on s
            2'd0:    return 1'b1;
            2'd1:    return k % 2 == 1;
            2'd2:    return k % 4 == 3;
            default: return k == 7;
        endcase
    endfunction
    // the separators of seg_add, made a stage ahead (registered): {x, y} a byte
    function automatic logic [15:0] seps(input logic sub, input logic [1:0] s);
        logic [15:0] r;
        for (int k = 0; k < 8; k++) begin
            r[k]     = etop(k, s) ? sub : 1'b1;
            r[8 + k] = etop(k, s) ? sub : 1'b0;
        end
        return r;
    endfunction
    // the enables by byte
    function automatic logic [7:0] en_b(input logic [7:0] en, input logic [1:0] s);
        logic [7:0] r;
        for (int k = 0; k < 8; k++) r[k] = en[k >> s];
        return r;
    endfunction
    // the add of SEW s on one carry chain: a separator bit between bytes
    // passes the carry (1 + 0) or, at an element's end, stops it (0 + 0) or
    // makes the next element's carry in (1 + 1, a subtraction); its sum bit is
    // the element's carry out
    function automatic logic [71:0] seg_add(input logic [63:0] a, input logic [63:0] b, input logic sub, input logic [15:0] sp);
        logic [71:0] x, y;
        for (int k = 0; k < 8; k++) begin
            x[9*k +: 8] = a[8*k +: 8];
            y[9*k +: 8] = sub ? ~b[8*k +: 8] : b[8*k +: 8];
            x[9*k + 8]  = sp[k];
            y[9*k + 8]  = sp[8 + k];
        end
        return x + y + 72'(sub);
    endfunction
    function automatic logic [63:0] seg_sum(input logic [71:0] z);
        logic [63:0] r;
        for (int k = 0; k < 8; k++) r[8*k +: 8] = z[9*k +: 8];
        return r;
    endfunction

    //-----------------------------------------------------------------------
    // R
    //-----------------------------------------------------------------------
    logic        r_v, r_sx;
    logic [4:0]  r_op, r_vd, r_vs1, r_vs2;
    logic [1:0]  r_sew;
    logic [63:0] r_x;
    logic [7:0]  r_en;
    logic        stall, go;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n)      r_v <= 1'b0;
        else if (in_rdy) r_v <= in_v;
    end
    always_ff @(posedge clk) begin
        if (in_rdy) begin
            r_op <= in_op; r_sew <= in_sew; r_vd <= in_vd; r_vs1 <= in_vs1; r_vs2 <= in_vs2;
            r_sx <= in_sx; r_x <= in_x; r_en <= in_en;
        end
    end
    assign go     = r_v & ~stall;
    assign in_rdy = ~r_v | ~stall;

    // the VRF slice
    logic [63:0] vrf [32];
    initial for (int i = 0; i < 32; i++) vrf[i] = '0;
    always_ff @(posedge clk) if (w_v) vrf[w_vd] <= w_d;
    logic [63:0] op1, op2, vdo;
    always_comb begin
        op1 = (w_v && w_vd == r_vs1) ? w_d : vrf[r_vs1];
        op2 = (w_v && w_vd == r_vs2) ? w_d : vrf[r_vs2];
        vdo = (w_v && w_vd == r_vd)  ? w_d : vrf[r_vd];
        if (r_sx) op1 = r_x;
    end

    // the pipe's µops, for the hazards
    logic        x_v;                          // an ALU µop in X
    logic [4:0]  x_vd;
    logic [4:1]  m_v;                          // a multiplier µop in X1 .. X4
    logic [4:0]  m_vd [5];
    always_comb begin
        logic        r_mul, u1, u2, u3;
        logic [7:0]  ena;
        r_mul = r_op[4];
        ena   = en_b(r_en, (r_op == QDOT || r_op == QDOTU) ? 2'd2 : r_sew);
        u1 = ~r_sx;
        u2 = r_op != MV;
        u3 = r_op == MACC || r_op == NMSAC || r_op == QDOT || r_op == QDOTU || ~&ena;
        stall = 1'b0;
        for (int j = 1; j <= 4; j++)
            if (m_v[j] && ((u1 && m_vd[j] == r_vs1) || (u2 && m_vd[j] == r_vs2) || (u3 && m_vd[j] == r_vd))) stall = 1'b1;
        if (r_mul && x_v && ((u1 && x_vd == r_vs1) || (u2 && x_vd == r_vs2) || (u3 && x_vd == r_vd))) stall = 1'b1;
        if (!r_mul && m_v[3]) stall = 1'b1;
        if (!r_mul && ((m_v[1] && m_vd[1] == r_vd) || (m_v[2] && m_vd[2] == r_vd))) stall = 1'b1;
    end

    //-----------------------------------------------------------------------
    // X: the ALU
    //-----------------------------------------------------------------------
    logic [4:0]  x_op;
    logic [1:0]  x_sew;
    logic [63:0] x_a, x_b, x_c;
    // take W's result (the ALU µop that was in X): a copy a byte (the fanout),
    // and one more for the shift amounts
    (* keep = "true" *) logic [7:0] x_f1, x_f2, x_f3, x_fs;
    // the result's select, decoded in R: sum, and, or, xor, min / max, shift, op1
    logic        x_ssum, x_sand, x_sor, x_sxor, x_smm, x_ssh, x_smv, x_smin;
    logic [7:0]  x_eb, x_ce;                   // the enabled bytes; the others (vd's old value). 0 when the multiplier writes
    logic        x_sgn;                        // min / max signed
    logic [3:0]  x_sw;                         // SEW one-hot
    logic        x_sub, x_rsub;
    logic [15:0] x_sp;                         // seg_add's separators
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) x_v <= 1'b0;
        else        x_v <= go & ~r_op[4];
    end
    always_ff @(posedge clk) begin
        x_op <= r_op; x_sew <= r_sew; x_vd <= r_vd;
        x_a <= op1; x_b <= op2; x_c <= vdo;
        x_f1 <= {8{x_v && x_vd == r_vs1 && !r_sx}};
        x_fs <= {8{x_v && x_vd == r_vs1 && !r_sx}};
        x_f2 <= {8{x_v && x_vd == r_vs2}};
        x_f3 <= {8{x_v && x_vd == r_vd}};
        x_ssum <= r_op == ADD || r_op == SUB || r_op == RSUB;
        x_sand <= r_op == AND; x_sor <= r_op == OR; x_sxor <= r_op == XOR;
        x_smm  <= r_op == MINU || r_op == MIN || r_op == MAXU || r_op == MAX;
        x_smin <= r_op == MINU || r_op == MIN;
        x_ssh  <= r_op == SLL || r_op == SRL || r_op == SRA;
        x_smv  <= r_op == MV;
        // the multiplier's µop in X3 now writes W when this one is in X: then
        // the ALU's result is 0 and W takes the OR of both
        x_eb   <= en_b(r_en, r_sew) & {8{~m_v[3]}};
        x_ce   <= ~en_b(r_en, r_sew) & {8{~m_v[3]}};
        x_sgn  <= r_op == MIN || r_op == MAX;
        x_sw   <= 4'b0001 << r_sew;
        x_sub  <= r_op != ADD;
        x_rsub <= r_op == RSUB;
        x_sp   <= seps(r_op != ADD, r_sew);
    end
    logic [63:0] ares;
    always_comb begin
        logic [63:0] a, b, c, sh, sum;
        logic [71:0] z;
        logic [7:0]  lt, pb;
        logic        sub;
        logic [63:0] as;                       // op1 for the shift amounts
        for (int k = 0; k < 8; k++) begin
            a[8*k +: 8]  = x_f1[k] ? w_d[8*k +: 8] : x_a[8*k +: 8];   // op1
            b[8*k +: 8]  = x_f2[k] ? w_d[8*k +: 8] : x_b[8*k +: 8];   // op2
            c[8*k +: 8]  = x_f3[k] ? w_d[8*k +: 8] : x_c[8*k +: 8];   // vd's old value
            as[8*k +: 8] = x_fs[k] ? w_d[8*k +: 8] : x_a[8*k +: 8];
        end
        // add, sub, rsub, and the compare of min / max (op2 - op1)
        sub = x_sub;
        z   = x_rsub ? seg_add(a, b, 1'b1, x_sp) : seg_add(b, a, sub, x_sp);
        sum = seg_sum(z);
        for (int k = 0; k < 8; k++) begin      // take op2? (op2 < op1 for min), at each byte as if it ended an element
            logic ltu, sb, sa;
            ltu = ~z[9*k + 8];
            sb  = b[8*k + 7]; sa = a[8*k + 7];
            lt[k] = x_smin ~^ (x_sgn ? ((sb ^ sa) ? sb : ltu) : ltu);
        end
        for (int k = 0; k < 8; k++)            // spread from the element's last byte
            pb[k] = |(x_sw & {lt[k | 7], lt[k | 3], lt[k | 1], lt[k]});
        // shifts: op2 by op1's low bits, per element
        case (x_sew)
            2'd0: for (int e = 0; e < 8; e++) begin
                logic [7:0] v; logic [2:0] s; v = b[8*e +: 8]; s = as[8*e +: 3];
                sh[8*e +: 8] = (x_op == SLL) ? v << s : (x_op == SRA) ? 8'($signed(v) >>> s) : v >> s;
            end
            2'd1: for (int e = 0; e < 4; e++) begin
                logic [15:0] v; logic [3:0] s; v = b[16*e +: 16]; s = as[16*e +: 4];
                sh[16*e +: 16] = (x_op == SLL) ? v << s : (x_op == SRA) ? 16'($signed(v) >>> s) : v >> s;
            end
            2'd2: for (int e = 0; e < 2; e++) begin
                logic [31:0] v; logic [4:0] s; v = b[32*e +: 32]; s = as[32*e +: 5];
                sh[32*e +: 32] = (x_op == SLL) ? v << s : (x_op == SRA) ? 32'($signed(v) >>> s) : v >> s;
            end
            default: begin
                logic [5:0] s; s = as[5:0];
                sh = (x_op == SLL) ? b << s : (x_op == SRA) ? 64'($signed(b) >>> s) : b >> s;
            end
        endcase
        // one AND-OR a byte: the result, or vd's old value where not enabled
        for (int k = 0; k < 8; k++) begin
            logic e, sa, sb;
            e  = x_eb[k];
            sa = e & (x_smv | (x_smm & ~pb[k]));
            sb = e & x_smm & pb[k];
            ares[8*k +: 8] = ({8{e & x_ssum}} & sum[8*k +: 8]) | ({8{e & x_sand}} & (a[8*k +: 8] & b[8*k +: 8]))
                           | ({8{e & x_sor}} & (a[8*k +: 8] | b[8*k +: 8])) | ({8{e & x_sxor}} & (a[8*k +: 8] ^ b[8*k +: 8]))
                           | ({8{e & x_ssh}} & sh[8*k +: 8]) | ({8{sa}} & a[8*k +: 8]) | ({8{sb}} & b[8*k +: 8])
                           | ({8{x_ce[k]}} & c[8*k +: 8]);
        end
    end

    //-----------------------------------------------------------------------
    // X1 .. X4: the multiplier
    //-----------------------------------------------------------------------
    // the DSPs' operands, made in R: product d of the lane
    logic signed [17:0] ma_n [8], mb_n [8];
    always_comb begin
        for (int d = 0; d < 8; d++) begin ma_n[d] = '0; mb_n[d] = '0; end
        if (r_op == QDOT || r_op == QDOTU || r_sew == 2'd0) begin
            for (int d = 0; d < 8; d++) begin
                logic sg;
                sg = (r_op != QDOTU);
                ma_n[d] = {{10{sg & op2[8*d + 7]}}, op2[8*d +: 8]};
                mb_n[d] = {{10{sg & op1[8*d + 7]}}, op1[8*d +: 8]};
            end
        end else if (r_sew == 2'd1) begin
            for (int e = 0; e < 4; e++) begin
                ma_n[2*e] = {2'b00, op2[16*e +: 16]};
                mb_n[2*e] = {2'b00, op1[16*e +: 16]};
            end
        end else begin                         // SEW 32: al * bl, al * bh, ah * bl
            for (int e = 0; e < 2; e++) begin
                ma_n[4*e]     = {2'b00, op2[32*e +: 16]};      mb_n[4*e]     = {2'b00, op1[32*e +: 16]};
                ma_n[4*e + 1] = {2'b00, op2[32*e +: 16]};      mb_n[4*e + 1] = {2'b00, op1[32*e + 16 +: 16]};
                ma_n[4*e + 2] = {2'b00, op2[32*e + 16 +: 16]}; mb_n[4*e + 2] = {2'b00, op1[32*e +: 16]};
            end
        end
    end
    logic signed [17:0] ma [8], mb [8];        // AREG / BREG
    logic signed [35:0] mm [8], mp [8];        // MREG / PREG
    always_ff @(posedge clk) begin
        ma <= ma_n; mb <= mb_n;
        for (int d = 0; d < 8; d++) begin
            mm[d] <= ma[d] * mb[d];
            mp[d] <= mm[d];
        end
    end
    // the µops alongside
    logic [4:0]  m_op [5];
    logic [1:0]  m_sew [5];
    logic [7:0]  m_en [5];
    logic [63:0] m_c [5];                      // vd's old value
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) m_v <= '0;
        else        m_v <= {m_v[3:1], go & r_op[4]};
    end
    always_ff @(posedge clk) begin
        m_op[1] <= r_op; m_sew[1] <= r_sew; m_vd[1] <= r_vd; m_en[1] <= r_en; m_c[1] <= vdo;
        for (int j = 2; j <= 4; j++) begin
            m_op[j] <= m_op[j-1]; m_sew[j] <= m_sew[j-1]; m_vd[j] <= m_vd[j-1]; m_en[j] <= m_en[j-1]; m_c[j] <= m_c[j-1];
        end
    end
    // X3: the products put together
    logic [63:0] prod_n, prod;
    always_comb begin
        if (m_op[3] == QDOT || m_op[3] == QDOTU) begin
            for (int e = 0; e < 2; e++)
                prod_n[32*e +: 32] = mp[4*e][31:0] + mp[4*e + 1][31:0] + mp[4*e + 2][31:0] + mp[4*e + 3][31:0];
        end else case (m_sew[3])
            2'd0:    for (int d = 0; d < 8; d++) prod_n[8*d +: 8] = mp[d][7:0];
            2'd1:    for (int e = 0; e < 4; e++) prod_n[16*e +: 16] = mp[2*e][15:0];
            default: for (int e = 0; e < 2; e++)
                         prod_n[32*e +: 32] = mp[4*e][31:0] + {mp[4*e + 1][15:0] + mp[4*e + 2][15:0], 16'd0};
        endcase
    end
    logic [15:0] m4_sp;                        // X4's separators
    always_ff @(posedge clk) begin
        prod  <= prod_n;
        m4_sp <= seps(m_op[3] == NMSAC, (m_op[3] == QDOT || m_op[3] == QDOTU) ? 2'd2 : m_sew[3]);
    end
    // X4: the accumulation
    logic [63:0] mres;
    always_comb begin
        logic [1:0] s;
        logic [7:0] eb;
        logic       q;
        q = m_op[4] == QDOT || m_op[4] == QDOTU;
        s = q ? 2'd2 : m_sew[4];
        mres = (m_op[4] == MUL) ? prod : seg_sum(seg_add(m_c[4], prod, m_op[4] == NMSAC, m4_sp));
        eb = en_b(m_en[4], s);
        for (int k = 0; k < 8; k++) if (!eb[k]) mres[8*k +: 8] = m_c[4][8*k +: 8];
    end

    //-----------------------------------------------------------------------
    // W
    //-----------------------------------------------------------------------
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) w_v <= 1'b0;
        else        w_v <= x_v | m_v[4];
    end
    always_ff @(posedge clk) begin
        w_vd <= m_v[4] ? m_vd[4] : x_vd;
        w_d  <= ares | ({64{m_v[4]}} & mres);   // ares is 0 when m_v[4]
    end
    // synthesis translate_off
    always_ff @(posedge clk) if (rst_n && x_v && m_v[4]) $error("M4_VLANE: the ALU and the multiplier reach W together");
    // synthesis translate_on

endmodule
