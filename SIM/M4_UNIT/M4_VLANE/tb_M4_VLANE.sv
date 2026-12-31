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
// must come; no write may come in another. What takes passes (P2 V3) is one µop here, its passes given one
// after the other as M4_VSEQ does; the bench also stands for the lane next to it (oth, and n_i). A store's data are compared with the model's word. At
// the end every word is read back.
//---------------------------------------------------------------------------
module tb_M4_VLANE;
    localparam int NCYC = 200000, AW = 6, TW = 4, NW = 2**AW;

    logic clk = 0, rst_n = 0;
    always #5 clk = ~clk;

    logic          in_v = 0, in_ac = 0, in_sx = 0, w_v, s_v = 0, l_v = 0;
    logic [6:0]    in_op = 0;
    logic [1:0]    in_es = 0, vxrm = 0, in_h1 = 0, in_h2 = 0;
    logic [14:0]   in_f = 0;
    logic          w_sat;
    logic [63:0]   q1_o, q2_o, n_i;
    logic [127:0]  q1_i, q2_i;
    logic [31:0]   n_o;
    logic [3:0]    ns_o;
    logic [7:0]    ns_i;
    // the lane next to this one, played: its operands are these, turned; its half of a narrowed word
    function automatic logic [63:0] oth(logic [63:0] v); return {v[30:0], v[63:31]} ^ 64'h8000_0F0F_1234_80FF; endfunction
    assign q1_i = {oth(q1_o), q1_o};
    assign q2_i = {oth(q2_o), q2_o};
    assign n_i  = {n_o ^ 32'hA5A5_0FF0, n_o};
    assign ns_i = {4'd0, ns_o};
    logic [AW-1:0] in_vd = 0, in_vs1 = 0, in_vs2 = 0, in_vs3 = 0, w_vd, s_a = 0, l_a = 0;
    logic [1:0]    in_sew = 0;
    logic [63:0]   in_x = 0, w_d, s_d, l_d = 0;
    logic [7:0]    in_en = 0, in_m = 0, w_be, w_c, l_be = 0;
    logic [TW-1:0] in_t = 0, w_t;

    M4_VLANE #(.AW(AW), .TW(TW)) dut (.*);

    localparam logic [6:0] ADD = 7'd0, SUB = 7'd1, RSUB = 7'd2, AND = 7'd3, OR = 7'd4, XOR = 7'd5,
                           MINU = 7'd6, MIN = 7'd7, MAXU = 7'd8, MAX = 7'd9,
                           SLL = 7'd10, SRL = 7'd11, SRA = 7'd12, MERGE = 7'd13, ADC = 7'd14, SBC = 7'd15,
                           MUL = 7'd16, MACC = 7'd17, NMSAC = 7'd18, QDOT = 7'd19, QDOTU = 7'd20,
                           CEQ = 7'd32, CNE = 7'd33, CLTU = 7'd34, CLT = 7'd35, CLEU = 7'd36, CLE = 7'd37,
                           CGTU = 7'd38, CGT = 7'd39, CADC = 7'd40, CSBC = 7'd41,
                           SADDU = 7'd64, SADD = 7'd65, SSUBU = 7'd66, SSUB = 7'd67, AADDU = 7'd68, AADD = 7'd69, ASUBU = 7'd70, ASUB = 7'd71,
                           WMUL = 7'd80, WMACC = 7'd81, WADD = 7'd82, WSUB = 7'd83, EXT = 7'd84, MULH = 7'd85, SMUL = 7'd86, SHR = 7'd87, SSHR = 7'd88;
    localparam int NOP = 48;
    logic [6:0] ops [NOP] = '{ADD, SUB, RSUB, AND, OR, XOR, MINU, MIN, MAXU, MAX, SLL, SRL, SRA, MERGE, ADC, SBC, MUL, MACC, NMSAC, QDOT, QDOTU,
                              CEQ, CNE, CLTU, CLT, CLEU, CLE, CGTU, CGT, CADC, CSBC, SADDU, SADD, SSUBU, SSUB, AADDU, AADD, ASUBU, ASUB,
                              WMUL, WMACC, WADD, WSUB, EXT, MULH, SMUL, SHR, SSHR};
    typedef struct packed {
        logic [1:0] hm; logic clip; logic [1:0] b1, e1; logic w2, w1, s2, s1, x64, lq; logic [1:0] q;
    } f_t;

    logic [63:0] M [NW];
    typedef struct packed { logic v; logic [AW-1:0] a; logic [7:0] be; logic [63:0] d; logic [7:0] c; logic [TW-1:0] t; logic [7:0] cm; logic sat; logic [6:0] op; logic [1:0] sew; } ex_t;
    ex_t ex_v [int];                             // by cycle
    int  t_w [NW], t_ld [NW], t_rd [NW];     // when each word is written by W, by a load; and read
    int  w_at [int];                           // the W cycles taken: the bank, 2 for none written
    int  n_uop = 0, n_err = 0, n_mul = 0, n_ld = 0, n_st = 0, n_chain = 0, n_acc = 0;
    int  cyc = 0;

    function automatic void err(string s);
        n_err++;
        if (n_err <= 10) $display("ERROR cyc %0d: %s%s", cyc, s, ex_v.exists(cyc) ? $sformatf(" (op %0d, sew %0d)", ex_v[cyc].op, ex_v[cyc].sew) : "");
    endfunction
    function automatic longint unsigned el(logic [63:0] v, int n, int e);
        return (n == 64) ? v : (v >> (n * e)) & ((64'd1 << n) - 1);
    endfunction
    function automatic longint sx(longint unsigned v, int n);
        return (n == 64) ? longint'(v) : longint'(v << (64 - n)) >>> (64 - n);
    endfunction
    function automatic logic isq(logic [6:0] op); return op == QDOT || op == QDOTU; endfunction

    typedef logic signed [131:0] big;
    function automatic big ex(longint unsigned v, int n, logic sg); return sg ? big'(sx(v, n)) : big'({68'd0, v}); endfunction
    // v / 2^d, rounded as vxrm says
    function automatic big rnd(big v, int d);
        big l = v >>> d, r = v - (l <<< d);
        if (d == 0) return v;
        case (vxrm)
            2'd0:    return l + big'(r >= (big'(1) <<< (d - 1)));
            2'd1:    return l + big'(r > (big'(1) <<< (d - 1)) || (r == (big'(1) <<< (d - 1)) && l[0]));
            2'd2:    return l;
            default: return l | big'(r != 0);
        endcase
    endfunction
    function automatic big clp(big v, int n, logic sg, output logic o);
        big hi = sg ? (big'(1) <<< (n - 1)) - 1 : (big'(1) <<< n) - 1, lo = sg ? -(big'(1) <<< (n - 1)) : big'(0);
        o = v > hi || v < lo;
        return v > hi ? hi : v < lo ? lo : v;
    endfunction
    // P2 V3's. n: the elements' size for what widens and SHR the smaller one (sew), else as sew
    function automatic void model3(input logic [6:0] op, input logic [1:0] sew, input f_t f, input logic [1:0] h1, h2, input logic [63:0] a, b, c, input logic [7:0] en,
                                   output logic [63:0] r, output logic [7:0] be, output logic [7:0] sat);
        int n = 8 << sew, w = 2 * n, dn;
        logic [127:0] ba = {oth(a), a}, bb = {oth(b), b};
        logic [31:0]  ha = ba[32*h1 +: 32], hb = bb[32*h2 +: 32];
        logic [7:0]   os = '0;
        r = '0; be = '0; sat = '0;
        dn = (op >= WMUL && op <= EXT) ? w : n;
        if (op == SHR) begin
            logic [31:0] q;
            q = '0;
            for (int e = 0; e < 32 / n; e++) begin
                big v; logic o; int s;
                o = 0;
                s = int'((f.w1 ? el(64'(ha), n, e) : el(a, w, e)) & 64'(w - 1));
                v = ex(el(b, w, e), w, f.s2);
                if (f.clip) v = clp(rnd(v, s), n, f.s2, o); else begin v = v >>> s; o = 0; end
                q |= 32'(v & ((big'(1) <<< n) - 1)) << (n * e);
                for (int i = 0; i < n / 8; i++) os[e * n / 8 + i] = o;
            end
            r = {q ^ 32'hA5A5_0FF0, q};
        end else
            for (int e = 0; e < 64 / dn; e++) begin
                big v, x, y; logic o;
                o = 0; v = 0;
                x = ex(el(a, n, e), n, f.s1); y = ex(el(b, n, e), n, f.s2);
                case (op)
                    WMUL, WMACC, WADD, WSUB, EXT: begin
                        x = ex(el(64'(ha), n, e), n, f.s1);
                        if (f.e1 != 0) x = ex(el(f.e1 == 2 ? 64'(ha[8*f.b1 +: 8]) : 64'(ha[16*f.b1[1] +: 16]), w >> (f.e1 + 1), e), w >> (f.e1 + 1), f.s1);
                        y = f.w2 ? ex(el(64'(hb), n, e), n, f.s2) : ex(el(b, w, e), w, 1'b0);
                        case (op) WMUL: v = x * y; WMACC: v = x * y + ex(el(c, w, e), w, 1'b0); WADD: v = y + x; WSUB: v = y - x; default: v = x; endcase
                    end
                    MULH:  v = (x * y) >>> n;
                    SMUL:  v = clp(rnd(x * y, n - 1), n, 1'b1, o);
                    SSHR:  v = rnd(y, int'(el(a, n, e) & 64'(n - 1)));
                    SADDU: v = clp(ex(el(b, n, e), n, 0) + ex(el(a, n, e), n, 0), n, 0, o);
                    SADD:  v = clp(ex(el(b, n, e), n, 1) + ex(el(a, n, e), n, 1), n, 1, o);
                    SSUBU: v = clp(ex(el(b, n, e), n, 0) - ex(el(a, n, e), n, 0), n, 0, o);
                    SSUB:  v = clp(ex(el(b, n, e), n, 1) - ex(el(a, n, e), n, 1), n, 1, o);
                    AADDU: v = rnd(ex(el(b, n, e), n, 0) + ex(el(a, n, e), n, 0), 1);
                    AADD:  v = rnd(ex(el(b, n, e), n, 1) + ex(el(a, n, e), n, 1), 1);
                    ASUBU: v = rnd(ex(el(b, n, e), n, 0) - ex(el(a, n, e), n, 0), 1);
                    default: v = rnd(ex(el(b, n, e), n, 1) - ex(el(a, n, e), n, 1), 1);
                endcase
                r |= 64'(v & ((big'(1) <<< dn) - 1)) << (dn * e % 64);
                for (int i = 0; i < dn / 8; i++) os[e * dn / 8 + i] = o;
            end
        for (int k = 0; k < 8; k++) be[k] = en[k * 8 / dn];
        sat = os & be;
    endfunction

    // the result (disabled elements: any), the bytes written, the compare's bits
    function automatic void model(input logic [6:0] op, input logic [1:0] sew, input logic [63:0] a, b, c, input logic [7:0] en, m,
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
    logic [6:0]    p_op;
    f_t            p_f;
    logic [1:0]    p_h1, p_h2;
    int            p_n = 0, p_i = 0;           // its passes, less one; the one to give
    logic          p_nc;                       // it ends in N
    logic [1:0]    p_sew;
    logic [AW-1:0] p_vd, p_vs1, p_vs2, p_vs3, last = 0;
    logic [63:0]   p_x;
    logic [7:0]    p_en, p_m;

    // the ends of the ranges and what rounds to even, among random elements
    function automatic logic [63:0] spc();
        logic [63:0] r;
        int n = 8 << $urandom_range(0, 3);
        r = {$urandom, $urandom};
        for (int e = 0; e < 64 / n; e++) begin
            logic [63:0] v;
            case ($urandom_range(0, 7))
                0, 1:    v = 64'd1 << (n - 1);
                2:       v = (64'd1 << (n - 1)) - 1;
                3:       v = '1;
                4:       v = 64'd1 << $urandom_range(0, n - 1);
                5:       v = '0;
                default: v = r >> (n * e);
            endcase
            v &= (n == 64) ? '1 : (64'd1 << n) - 1;
            r = (r & ~(((n == 64) ? '1 : (64'd1 << n) - 1) << (n * e))) | (v << (n * e));
        end
        return r;
    endfunction

    function automatic logic [AW-1:0] word(); return AW'(($urandom_range(0, 9) == 0) ? $urandom_range(0, NW - 1) : $urandom_range(0, 7)); endfunction

    task automatic make();
        int n;
        p_v = 1;
        p_op = ops[$urandom_range(0, NOP - 1)];
        if ($urandom_range(0, 9) == 0) p_op = MACC;
        p_sew = 2'($urandom);
        if (isq(p_op)) p_sew = 2'($urandom_range(0, 2));
        if ((p_op >= WMUL && p_op <= EXT) || p_op == SHR) p_sew = 2'($urandom_range(0, 2));
        // the form
        p_f = '0; p_f.lq = 1; p_h1 = 2'($urandom); p_h2 = 2'($urandom); p_n = 0; p_i = 0; p_nc = 0;
        p_f.s1 = 1'($urandom); p_f.s2 = 1'($urandom);
        case (p_op)
            WMUL, WMACC: begin p_f.w1 = 1; p_f.w2 = 1; end
            WADD, WSUB:  begin p_f.w1 = 1; p_f.w2 = 1'($urandom); p_f.s2 = p_f.s1; end
            EXT:   begin p_f.w1 = 1; p_f.e1 = 2'($urandom_range(0, p_sew)); p_f.b1 = 2'($urandom); end
            SHR:   begin p_f.w1 = 1'($urandom); p_f.s1 = 0; p_f.clip = 1'($urandom); p_nc = 1; end
            MULH:  begin p_n = p_sew == 3 ? 3 : 1; p_nc = p_sew != 3; end
            SMUL:  begin p_n = p_sew == 3 ? 3 : 1; p_nc = 1; p_f.s1 = 1; p_f.s2 = 1; end
            SSHR:  begin p_n = p_sew == 0; p_nc = p_sew == 0; end
            MUL, MACC, NMSAC: p_n = p_sew == 3 ? 2 : 0;
            default: ;
        endcase
        n = 8 << p_sew;
        p_x = {$urandom, $urandom};
        if ($urandom_range(0, 3) == 0) p_x = 64'($urandom_range(0, 9));
        else if ($urandom_range(0, 3) == 0) p_x = spc();
        if (n < 64) begin
            logic [63:0] y = '0;
            for (int e = 0; e < 64 / n; e++) y |= (p_x & ((64'd1 << n) - 1)) << (n * e);
            p_x = y;
        end
        p_sx = $urandom_range(0, 3) == 0;
        p_vd = word(); p_vs1 = word(); p_vs2 = word();
        if ($urandom_range(0, 7) == 0) p_vs2 = p_vs1;                 // equal operands
        // SMUL at SEW 64: a power of 2 by anything (the bits that round), also two small
        // ones (only the lowest bits left), the lowest value by itself (saturates)
        if (p_op == SMUL && p_sew == 2'd3 && $urandom_range(0, 1) == 0) begin
            p_sx = 1; p_x = 64'd1 << $urandom_range(0, 63);
            if ($urandom_range(0, 1) == 0) for (int i = 0; i < 8; i++) if (M[i] == 64'd1 << 63) begin p_vs2 = AW'(i); p_x = M[i]; end
                                                                      else if (M[i] == 64'd4) begin p_vs2 = AW'(i); p_x = 64'd1 << $urandom_range(0, 40); end
        end
        // SSHR at SEW 64: one bit alone falls out, just below the half or lower, or by whole digits
        if (p_op == SSHR && p_sew == 2'd3 && $urandom_range(0, 1) == 0)
            for (int i = 0; i < 8; i++) if ($countones(M[i]) == 1) begin
                p_vs2 = AW'(i); p_sx = 1; p_x = 64'($clog2(M[i]) + $urandom_range(1, 3));
                if ($urandom_range(0, 1) == 0) p_x = 64'(($clog2(M[i]) / 16 + $urandom_range(1, 3)) * 16);
                if ($urandom_range(0, 1) == 0) break;
            end
        p_ac = $urandom_range(0, 3) != 0;
        if (p_ac && $urandom_range(0, 1) == 0) p_vd = last;            // the accumulation goes on
        p_vs3 = p_ac ? p_vd : word();
        if (p_op[5:4] == 2'd1) last = p_vd;
        p_en = ($urandom_range(0, 2) == 0) ? 8'($urandom) : 8'hFF;
        p_m  = 8'($urandom);
    endtask

    // a source may be read by a µop given now
    function automatic logic src_ok(logic [AW-1:0] a, logic mul);
        return cyc + (mul ? 1 : 2) >= t_w[a] && cyc >= t_ld[a];
    endfunction
    function automatic logic rda(logic [6:0] op); return op == MACC || op == NMSAC || op == QDOT || op == QDOTU || op == WMACC; endfunction
    function automatic logic can();
        logic mul, mac, wr;
        mul = p_op[4]; mac = rda(p_op); wr = !p_op[5];
        if (!p_sx && !src_ok(p_vs1, mul)) return 0;
        if (!src_ok(p_vs2, mul)) return 0;
        if (mac && !(p_ac ? cyc >= t_ld[p_vd] && cyc + 6 >= t_w[p_vd] : src_ok(p_vs3, 1))) return 0;
        if (!mul && w_at.exists(cyc + 4)) return 0;
        if (mul && !(p_nc && p_n == 0) && w_at.exists(cyc + 7)) return 0;
        if (wr && cyc + (mul ? 7 : 4) <= t_w[p_vd]) return 0;
        return 1;
    endfunction

    // one µop, or a pass of it
    logic [63:0] g_r;
    logic [7:0]  g_be, g_cb;
    logic [7:0]  g_sat;
    task automatic give();
        logic mul, half, last, nc;
        logic [63:0] a;
        ex_t e;
        int  wt;
        f_t  f;
        mul = p_op[4]; f = p_f;
        in_v = 1; in_op = p_op; in_sew = p_sew; in_es = p_sew; in_vd = p_vd; in_vs1 = p_vs1; in_vs2 = p_vs2; in_vs3 = p_vs3; in_ac = p_ac;
        in_sx = p_sx; in_x = p_x; in_en = p_en; in_m = p_m; in_t = TW'($urandom); in_h1 = p_h1; in_h2 = p_h2;
        if (p_op >= WMUL && p_op <= EXT) begin in_sew = p_sew + 1; in_es = in_sew; end
        if (p_op == SHR) in_sew = p_sew + 1;
        if (isq(p_op)) in_es = 2'd2;
        half = (p_op == MULH || p_op == SMUL || p_op == SSHR) && p_n == 1;
        last = p_i == p_n;
        if (half) begin in_sew = p_sew + 1; f.w1 = 1; f.w2 = 1; f.hm = p_i ? 2'b01 : 2'b10; in_h1 = 2'(p_i); in_h2 = 2'(p_i); if (p_op == SSHR) f.s1 = 0; end
        if (p_n > 1) begin                     // SEW 64: al, bl first; mul's other two are the crossed ones
            logic h1, h2;
            h1 = p_i == 1 || p_i == 3; h2 = p_i >= 2;
            f.x64 = 1; f.w1 = 1; f.w2 = 1; f.q = 2'(p_i); in_h1 = 2'(h1); in_h2 = 2'(h2); f.lq = last;
            f.s1 = p_f.s1 & h1; f.s2 = p_f.s2 & h2;
            if (p_op != MULH && p_op != SMUL) begin f.s1 = 0; f.s2 = 0; end
        end
        in_f = f;
        if (p_i == 0) begin
            g_cb = '0; g_sat = '0;
            a = p_sx ? p_x : M[p_vs1];
            if (p_op[6]) model3(p_op, p_sew, p_f, p_h1, p_h2, a, M[p_vs2], M[p_vs3], p_en, g_r, g_be, g_sat);
            else model(p_op, p_sew, a, M[p_vs2], M[p_vs3], p_en, p_m, g_r, g_be, g_cb);
            if (!mul && ((!p_sx && cyc + 2 == t_w[p_vs1]) || cyc + 2 == t_w[p_vs2])) n_chain++;
            if (rda(p_op) && p_ac && cyc + 1 < t_w[p_vd]) n_acc++;
        end
        nc = p_nc && (half || last);
        wt = cyc + (nc ? 8 : mul ? 7 : 4);
        e = '{1'b1, p_vd, half ? g_be & (p_i ? 8'hF0 : 8'h0F) : last ? g_be : 8'd0, g_r, g_cb, in_t, p_op[5] ? 8'((1 << (8 >> p_sew)) - 1) : 8'd0, 1'b0, p_op, p_sew};
        e.sat = |(g_sat & e.be);
        if (ex_v.exists(wt)) err("the bench: two at W");
        ex_v[wt] = e;
        w_at[wt] = int'(p_vd[0]);
        // a load may write a source from the cycle after R on, an accumulator's likewise
        if (!p_sx) t_rd[p_vs1] = cyc + 1;
        t_rd[p_vs2] = cyc + 1; if (rda(p_op) && p_i == 0) t_rd[p_vs3] = cyc + 1;
        if (!last) begin p_i++; return; end
        for (int k = 0; k < 8; k++) if (g_be[k]) M[p_vd][8*k +: 8] = g_r[8*k +: 8];
        if (!p_op[5]) t_w[p_vd] = wt;
        p_v = 0; p_i = 0; n_uop++;
        if (mul) n_mul++;
        if (|g_sat) n_sat++;
    endtask
    int   n_sat = 0;

    logic          q_s = 0;
    logic [63:0]   q_sd;
    logic          r_mac = 0;                  // what is in R in this cycle, read by its accumulator
    logic          r_bk = 0;

    initial begin
        for (int i = 0; i < NW; i++) begin M[i] = '0; t_w[i] = -99; t_ld[i] = -99; t_rd[i] = -99; end
        #22 rst_n = 1;
        for (cyc = 0; cyc < NCYC + 20 + NW; cyc++) begin
            logic g_mac, g_bk;
            @(negedge clk);
            // the outputs of this cycle
            if (ex_v.exists(cyc)) begin
                ex_t e;
                e = ex_v[cyc];
                if (!w_v) err("no write");
                else begin
                    if (w_be !== e.be || w_t !== e.t) err($sformatf("bytes %b tag %0d, expected %b %0d", w_be, w_t, e.be, e.t));
                    if (|e.be && w_vd !== e.a) err($sformatf("word %0d, expected %0d", w_vd, e.a));
                    for (int k = 0; k < 8; k++) if (e.be[k] && w_d[8*k +: 8] !== e.d[8*k +: 8]) begin err($sformatf("word %0d = %h, expected %h (%b)", w_vd, w_d, e.d, e.be)); break; end
                    if (w_sat !== e.sat) err($sformatf("saturated %b, expected %b, be %b", w_sat, e.sat, e.be));
                    if (((w_c ^ e.c) & e.cm) !== 8'd0) err($sformatf("compare %b, expected %b", w_c, e.c));
                end
                ex_v.delete(cyc);
            end
            else if (w_v) err("a write not expected");
            else if (w_sat) err("saturated, without a write");
            if (q_s && s_d !== q_sd) err($sformatf("a store reads %h, expected %h", s_d, q_sd));
            // new inputs
            in_v = 0; s_v = 0; l_v = 0; q_s = 0; g_mac = 0; g_bk = 0;
            if (cyc < NCYC) begin
                logic [AW-1:0] a;
                if (cyc % 3000 == 2999) vxrm = 2'($urandom);
                if (!p_v && cyc % 3000 < 2980 && $urandom_range(0, 99) < ((cyc / 5000) % 2 ? 98 : 60)) make();
                // a load first (a µop in the same cycle may read it)
                a = word();
                if ($urandom_range(0, 3) == 0 && cyc > t_w[a] && cyc > t_rd[a] && !(w_at.exists(cyc) && w_at[cyc] == int'(a[0]))) begin
                    l_v = 1; l_a = a; l_be = ($urandom_range(0, 1) == 0) ? 8'hFF : 8'($urandom); l_d = ($urandom_range(0, 1) == 0) ? spc() : {$urandom, $urandom};
                    if ($urandom_range(0, 7) == 0) begin l_be = 8'hFF; l_d = 64'd1 << ($urandom_range(0, 2) == 0 ? 63 : $urandom_range(0, 1) == 0 ? 2 : $urandom_range(0, 62)); end
                    t_ld[a] = cyc; n_ld++;
                end
                a = word();
                if ($urandom_range(0, 3) == 0 && cyc > t_w[a] && !(r_mac && r_bk == a[0])) begin
                    s_v = 1; s_a = a; q_s = 1; q_sd = M[a]; n_st++;    // (before this cycle's load, before a µop given now)
                end
                if (l_v) for (int k = 0; k < 8; k++) if (l_be[k]) M[l_a][8*k +: 8] = l_d[8*k +: 8];
                if (p_v && (p_i != 0 ? 1'b1 : cyc % 3000 < 2985 && can())) begin g_mac = rda(p_op); g_bk = p_vs3[0]; give(); end
            end
            else if (cyc >= NCYC + 20) begin s_v = 1; s_a = AW'(cyc - NCYC - 20); q_s = 1; q_sd = M[s_a]; end
            r_mac = g_mac; r_bk = g_bk;
        end
        if (ex_v.num() != 0) err($sformatf("%0d writes never came", ex_v.num()));
        $display("uops %0d (multiplier %0d), loads %0d, stores %0d, ALU operands 2 cycles after: %0d, accumulators within 6: %0d, saturated: %0d", n_uop, n_mul, n_ld, n_st, n_chain, n_acc, n_sat);
        if (n_uop < NCYC / 4 || n_chain < 1000 || n_acc < 500) err("too few");
        if (n_err == 0) $display("PASS"); else $display("FAIL: %0d errors", n_err);
        if (n_err != 0) $fatal(1);          // (the exit code: the bug injection reads it)
        $finish;
    end
endmodule
