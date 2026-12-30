`timescale 1ns/1ps
//---------------------------------------------------------------------------
// tb_M4_VLANE : random test of M4_VLANE (P2 V1.1; Plan/P2.md 8.1)
//
// The bench plays M4_VSEQ: it makes a random µop (every operation, SEW 8 .. 64, .vv and .vx,
// random enables), mostly on 8 words so that the hazards come often, and gives it in the first
// cycle that the rules at the head of M4_VLANE.sv allow: the shortest distances are what is
// tested. Beside it loads and stores on the bank left free, held back by the same rules.
//
// A model runs each µop when it is given, element by element on its own copy of the words, and
// notes the write (word, bytes, data, the compare's bits, the tag) for the very cycle in which it
// must come; no write may come in another. A store's data are compared with the model's word. At
// the end every word is read back.
//---------------------------------------------------------------------------
module tb_M4_VLANE;
    localparam int NCYC = 200000, AW = 6, TW = 4, NW = 2**AW;

    logic clk = 0, rst_n = 0;
    always #5 clk = ~clk;

    logic          in_v = 0, in_ac = 0, in_sx = 0, w_v, s_v = 0, l_v = 0;
    logic [5:0]    in_op = 0;
    logic [AW-1:0] in_vd = 0, in_vs1 = 0, in_vs2 = 0, in_vs3 = 0, w_vd, s_a = 0, l_a = 0;
    logic [1:0]    in_sew = 0;
    logic [63:0]   in_x = 0, w_d, s_d, l_d = 0;
    logic [7:0]    in_en = 0, in_m = 0, w_be, w_c, l_be = 0;
    logic [TW-1:0] in_t = 0, w_t;

    M4_VLANE #(.AW(AW), .TW(TW)) dut (.*);

    localparam logic [5:0] ADD = 6'd0, SUB = 6'd1, RSUB = 6'd2, AND = 6'd3, OR = 6'd4, XOR = 6'd5,
                           MINU = 6'd6, MIN = 6'd7, MAXU = 6'd8, MAX = 6'd9,
                           SLL = 6'd10, SRL = 6'd11, SRA = 6'd12, MERGE = 6'd13, ADC = 6'd14, SBC = 6'd15,
                           MUL = 6'd16, MACC = 6'd17, NMSAC = 6'd18, QDOT = 6'd19, QDOTU = 6'd20,
                           CEQ = 6'd32, CNE = 6'd33, CLTU = 6'd34, CLT = 6'd35, CLEU = 6'd36, CLE = 6'd37,
                           CGTU = 6'd38, CGT = 6'd39, CADC = 6'd40, CSBC = 6'd41;
    localparam int NOP = 31;
    logic [5:0] ops [NOP] = '{ADD, SUB, RSUB, AND, OR, XOR, MINU, MIN, MAXU, MAX, SLL, SRL, SRA, MERGE, ADC, SBC, MUL, MACC, NMSAC, QDOT, QDOTU,
                              CEQ, CNE, CLTU, CLT, CLEU, CLE, CGTU, CGT, CADC, CSBC};

    logic [63:0] M [NW];
    typedef struct packed { logic v; logic [AW-1:0] a; logic [7:0] be; logic [63:0] d; logic [7:0] c; logic [TW-1:0] t; logic [7:0] cm; } ex_t;
    ex_t ex [int];                             // by cycle
    int  t_alu [NW], t_mul [NW], t_ld [NW], t_rd [NW];    // when each word was last given to be written, and (t_rd) read
    int  w_at [int];                           // the W cycles taken: the bank, 2 for none written
    int  n_uop = 0, n_err = 0, n_mul = 0, n_ld = 0, n_st = 0, n_chain = 0, n_acc = 0;
    int  cyc = 0;

    function automatic void err(string s);
        n_err++;
        if (n_err <= 10) $display("ERROR cyc %0d: %s", cyc, s);
    endfunction
    function automatic longint unsigned el(logic [63:0] v, int n, int e);
        return (n == 64) ? v : (v >> (n * e)) & ((64'd1 << n) - 1);
    endfunction
    function automatic longint sx(longint unsigned v, int n);
        return (n == 64) ? longint'(v) : longint'(v << (64 - n)) >>> (64 - n);
    endfunction
    function automatic logic isq(logic [5:0] op); return op == QDOT || op == QDOTU; endfunction

    // the result (disabled elements: any), the bytes written, the compare's bits
    function automatic void model(input logic [5:0] op, input logic [1:0] sew, input logic [63:0] a, b, c, input logic [7:0] en, m,
                                  output logic [63:0] r, output logic [7:0] be, cb);
        int n = isq(op) ? 32 : 8 << sew;
        longint unsigned msk = (n == 64) ? '1 : (64'd1 << n) - 1;
        r = '0; be = '0; cb = '0;
        for (int e = 0; e < 64 / n; e++) begin
            longint unsigned ae = el(a, n, e), be_ = el(b, n, e), ce = el(c, n, e), v;
            logic [64:0] w;
            logic        k;
            int s = int'(ae % n);
            v = 0; k = 0;
            case (op)
                ADD:   v = be_ + ae;
                SUB:   v = be_ - ae;
                RSUB:  v = ae - be_;
                ADC:   v = be_ + ae + 64'(m[e]);
                SBC:   v = be_ - ae - 64'(m[e]);
                AND:   v = be_ & ae;
                OR:    v = be_ | ae;
                XOR:   v = be_ ^ ae;
                MINU:  v = (be_ < ae) ? be_ : ae;
                MAXU:  v = (be_ < ae) ? ae : be_;
                MIN:   v = (sx(be_, n) < sx(ae, n)) ? be_ : ae;
                MAX:   v = (sx(be_, n) < sx(ae, n)) ? ae : be_;
                SLL:   v = be_ << s;
                SRL:   v = be_ >> s;
                SRA:   v = longint'(sx(be_, n) >>> s);
                MERGE: v = m[e] ? ae : be_;
                MUL:   v = be_ * ae;
                MACC:  v = ce + be_ * ae;
                NMSAC: v = ce - be_ * ae;
                QDOT, QDOTU: begin
                    v = ce;
                    for (int k = 0; k < 4; k++) begin
                        longint p, q;
                        p = longint'(el(b, 8, 4 * e + k)); q = longint'(el(a, 8, 4 * e + k));
                        if (op == QDOT) begin p = sx(p, 8); q = sx(q, 8); end
                        v += p * q;
                    end
                end
                CEQ:   k = be_ == ae;
                CNE:   k = be_ != ae;
                CLTU:  k = be_ < ae;
                CLT:   k = sx(be_, n) < sx(ae, n);
                CLEU:  k = be_ <= ae;
                CLE:   k = sx(be_, n) <= sx(ae, n);
                CGTU:  k = be_ > ae;
                CGT:   k = sx(be_, n) > sx(ae, n);
                CADC:  begin w = 65'(be_) + 65'(ae) + 65'(m[e]); k = w[n]; end
                CSBC:  k = 65'(be_) < 65'(ae) + 65'(m[e]);
                default: ;
            endcase
            cb[e] = k;
            v &= msk;
            r |= (n == 64) ? v : v << (n * e);
            if (en[e] && !op[5]) for (int i = 0; i < n / 8; i++) be[e * n / 8 + i] = 1'b1;
        end
    endfunction

    // the µop waiting to be given
    logic          p_v = 0, p_sx, p_ac;
    logic [5:0]    p_op;
    logic [1:0]    p_sew;
    logic [AW-1:0] p_vd, p_vs1, p_vs2, p_vs3, last = 0;
    logic [63:0]   p_x;
    logic [7:0]    p_en, p_m;

    function automatic logic [AW-1:0] word(); return AW'(($urandom_range(0, 9) == 0) ? $urandom_range(0, NW - 1) : $urandom_range(0, 7)); endfunction

    task automatic make();
        int n;
        p_v = 1;
        p_op = ops[$urandom_range(0, NOP - 1)];
        if ($urandom_range(0, 9) == 0) p_op = MACC;
        p_sew = 2'($urandom);
        if (p_op[5:4] == 2'd1 && p_sew == 2'd3) p_sew = 2'($urandom_range(0, 2));     // no SEW 64 in the multiplier
        n = 8 << p_sew;
        p_x = {$urandom, $urandom};
        if ($urandom_range(0, 3) == 0) p_x = 64'($urandom_range(0, 9));
        if (n < 64) begin
            logic [63:0] y = '0;
            for (int e = 0; e < 64 / n; e++) y |= (p_x & ((64'd1 << n) - 1)) << (n * e);
            p_x = y;
        end
        p_sx = $urandom_range(0, 3) == 0;
        p_vd = word(); p_vs1 = word(); p_vs2 = word();
        if ($urandom_range(0, 7) == 0) p_vs2 = p_vs1;                 // equal operands
        p_ac = $urandom_range(0, 3) != 0;
        if (p_ac && $urandom_range(0, 1) == 0) p_vd = last;            // the accumulation goes on
        p_vs3 = p_ac ? p_vd : word();
        if (p_op[5:4] == 2'd1) last = p_vd;
        p_en = ($urandom_range(0, 2) == 0) ? 8'($urandom) : 8'hFF;
        p_m  = 8'($urandom);
    endtask

    // a source may be read by a µop given now
    function automatic logic src_ok(logic [AW-1:0] a, logic mul);
        return cyc >= t_alu[a] + (mul ? 3 : 2) && cyc >= t_mul[a] + (mul ? 6 : 5) && cyc >= t_ld[a];
    endfunction
    function automatic logic can();
        logic mul, mac, wr;
        mul = p_op[4]; mac = mul && p_op != MUL; wr = !p_op[5];
        if (!p_sx && !src_ok(p_vs1, mul)) return 0;
        if (!src_ok(p_vs2, mul)) return 0;
        if (mac && !(p_ac ? cyc >= t_ld[p_vd] && cyc > t_alu[p_vd] && cyc > t_mul[p_vd] : src_ok(p_vs3, 1))) return 0;
        if (!mul && w_at.exists(cyc + 4)) return 0;
        if (!mul && wr && cyc < t_mul[p_vd] + 4) return 0;
        return 1;
    endfunction

    task automatic give();
        logic mul;
        logic [63:0] r;
        logic [7:0]  be, cb;
        ex_t e;
        mul = p_op[4];
        in_v = 1; in_op = p_op; in_sew = p_sew; in_vd = p_vd; in_vs1 = p_vs1; in_vs2 = p_vs2; in_vs3 = p_vs3; in_ac = p_ac;
        in_sx = p_sx; in_x = p_x; in_en = p_en; in_m = p_m; in_t = TW'($urandom);
        model(p_op, p_sew, p_sx ? p_x : M[p_vs1], M[p_vs2], M[p_vs3], p_en, p_m, r, be, cb);
        if (!mul && ((!p_sx && cyc == t_alu[p_vs1] + 2) || cyc == t_alu[p_vs2] + 2)) n_chain++;
        if (mul && p_op != MUL && p_ac && cyc < t_mul[p_vd] + 6) n_acc++;
        for (int k = 0; k < 8; k++) if (be[k]) M[p_vd][8*k +: 8] = r[8*k +: 8];
        e = '{1'b1, p_vd, be, r, cb, in_t, p_op[5] ? 8'((1 << (8 >> p_sew)) - 1) : 8'd0};
        ex[cyc + (mul ? 7 : 4)] = e;
        w_at[cyc + (mul ? 7 : 4)] = int'(p_vd[0]);
        if (!p_op[5]) begin if (mul) t_mul[p_vd] = cyc; else t_alu[p_vd] = cyc; end
        // a load may write a source from the cycle after R on, an accumulator's likewise
        if (!p_sx) t_rd[p_vs1] = cyc + 1;
        t_rd[p_vs2] = cyc + 1; if (mul && p_op != MUL) t_rd[p_vs3] = cyc + 1;
        p_v = 0; n_uop++;
        if (mul) n_mul++;
    endtask

    logic          q_s = 0;
    logic [63:0]   q_sd;
    logic          r_mac = 0;                  // what is in R in this cycle, read by its accumulator
    logic          r_bk = 0;

    initial begin
        for (int i = 0; i < NW; i++) begin M[i] = '0; t_alu[i] = -99; t_mul[i] = -99; t_ld[i] = -99; t_rd[i] = -99; end
        #22 rst_n = 1;
        for (cyc = 0; cyc < NCYC + 20 + NW; cyc++) begin
            logic g_mac, g_bk;
            @(negedge clk);
            // the outputs of this cycle
            if (ex.exists(cyc)) begin
                ex_t e;
                e = ex[cyc];
                if (!w_v) err("no write");
                else begin
                    if (w_be !== e.be || w_t !== e.t) err($sformatf("bytes %b tag %0d, expected %b %0d", w_be, w_t, e.be, e.t));
                    if (|e.be && w_vd !== e.a) err($sformatf("word %0d, expected %0d", w_vd, e.a));
                    for (int k = 0; k < 8; k++) if (e.be[k] && w_d[8*k +: 8] !== e.d[8*k +: 8]) begin err($sformatf("word %0d = %h, expected %h (%b)", w_vd, w_d, e.d, e.be)); break; end
                    if (((w_c ^ e.c) & e.cm) !== 8'd0) err($sformatf("compare %b, expected %b", w_c, e.c));
                end
                ex.delete(cyc);
            end
            else if (w_v) err("a write not expected");
            if (q_s && s_d !== q_sd) err($sformatf("a store reads %h, expected %h", s_d, q_sd));
            // new inputs
            in_v = 0; s_v = 0; l_v = 0; q_s = 0; g_mac = 0; g_bk = 0;
            if (cyc < NCYC) begin
                logic [AW-1:0] a;
                if (!p_v && $urandom_range(0, 99) < ((cyc / 5000) % 2 ? 98 : 60)) make();
                // a load first (a µop in the same cycle may read it)
                a = word();
                if ($urandom_range(0, 3) == 0 && cyc >= t_alu[a] + 5 && cyc >= t_mul[a] + 8 && cyc > t_rd[a] && !(w_at.exists(cyc) && w_at[cyc] == int'(a[0]))) begin
                    l_v = 1; l_a = a; l_be = ($urandom_range(0, 1) == 0) ? 8'hFF : 8'($urandom); l_d = {$urandom, $urandom};
                    t_ld[a] = cyc; n_ld++;
                end
                a = word();
                if ($urandom_range(0, 3) == 0 && cyc >= t_alu[a] + 5 && cyc >= t_mul[a] + 8 && !(r_mac && r_bk == a[0])) begin
                    s_v = 1; s_a = a; q_s = 1; q_sd = M[a]; n_st++;    // (before this cycle's load, before a µop given now)
                end
                if (l_v) for (int k = 0; k < 8; k++) if (l_be[k]) M[l_a][8*k +: 8] = l_d[8*k +: 8];
                if (p_v && can()) begin g_mac = p_op[4] && p_op != MUL; g_bk = p_vs3[0]; give(); end
            end
            else if (cyc >= NCYC + 20) begin s_v = 1; s_a = AW'(cyc - NCYC - 20); q_s = 1; q_sd = M[s_a]; end
            r_mac = g_mac; r_bk = g_bk;
        end
        if (ex.num() != 0) err($sformatf("%0d writes never came", ex.num()));
        $display("uops %0d (multiplier %0d), loads %0d, stores %0d, ALU operands 2 cycles after: %0d, accumulators within 6: %0d", n_uop, n_mul, n_ld, n_st, n_chain, n_acc);
        if (n_uop < NCYC / 4 || n_chain < 1000 || n_acc < 500) err("too few");
        if (n_err == 0) $display("PASS"); else $display("FAIL: %0d errors", n_err);
        if (n_err != 0) $fatal(1);          // (the exit code: the bug injection reads it)
        $finish;
    end
endmodule
