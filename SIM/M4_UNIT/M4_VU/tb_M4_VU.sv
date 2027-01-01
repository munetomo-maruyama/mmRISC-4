`timescale 1ns/1ps
//---------------------------------------------------------------------------
// tb_M4_VU : random test of the sequencer with its lanes, M4_VU (P2 V1.2; Plan/P2.md 8.2)
//
// Random instructions as M4_VFE will give them: every operation, SEW, LMUL 1/8 .. 8, vl 0 ..
// VLMAX (often all, a beat or a few elements), now and then a vstart, masked or not, registers
// aligned to LMUL and mostly few of them. A model runs each on 32 registers of VLEN bits,
// element by element. After every 1 to 12 instructions the unit runs empty and all registers,
// the copy of v0 and vmv.x.s's results must be the model's.
//
// Loads and stores (P2 V2) among them: a load's beats come from the bench (M4_VLSU's part), at once or
// with gaps; a store's beats, their bytes enabled and what goes with them must be the model's as of then,
// the bench's room for them now and then gone.
//
// At the end the cycles of short sequences (what chaining costs), against the numbers expected.
//---------------------------------------------------------------------------
module tb_M4_VU;
    parameter  int NL = 2;
    localparam int VLEN = 256, NBAT = 20000;
    localparam int BR = VLEN / (64 * NL), NW = 32 * BR;

    logic clk = 0, rst_n = 0;
    always #5 clk = ~clk;

    logic        in_v = 0, in_rdy, in_sx = 0, in_vm = 1, in_mad = 0, in_xs = 0, idle, r_v;
    logic [6:0]  in_op = 0;
    logic [5:0]  in_fx = 0;
    logic [1:0]  vxrm = 0;
    logic        v_sat, sat_m = 0, sat_d = 0;
    always @(negedge clk) if (v_sat) sat_d = 1;
    logic [1:0]  in_sew = 0;
    logic [4:0]  in_vd = 0, in_vs1 = 0, in_vs2 = 0;
    logic [63:0] in_x = 0, r_d;
    logic [8:0]  in_vl = 0;
    logic [7:0]  in_vst = 0;
    localparam int BB = 8 * NL, LB = $clog2(BB);
    logic          in_mem = 0, in_st = 0, lb_v = 0, lb_pop, sb_rdy = 0, sb_v, sb_f, sb_l, sb_fe, sb_fl;
    logic [8*BB-1:0] lb_d = 0, sb_d;
    logic [BB-1:0] sb_be;
    logic [LB-1:0] sb_r;
    logic [$clog2(VLEN)-1:0] m_i = 0;          // (M4_VAG's look at v0: vec/mutate_vec.py)
    logic          m_b;
    M4_VU #(.VLEN(VLEN), .NL(NL)) dut (.xr_v(1'b0), .xr_s(1'b0), .xr_a('0), .xr_t('0), .xr_r('0), .xr_f(1'b0), .ew_v(1'b0), .ew_a('0), .ew_t('0), .*);      // (M4_VELS's: the programs)

    typedef struct { logic [8*BB-1:0] d; logic [BB-1:0] be; logic [LB-1:0] r; logic f, l, fe, fl; } sb_t;
    logic [8*BB-1:0] lq [$];                   // the loads' beats to come
    sb_t           sq [$];                     // the stores' expected
    int            slow = 0;                   // gaps on the memory side
    always @(posedge clk) if (lb_pop) begin
        if (!lb_v) err("a beat taken that is not there");
        void'(lq.pop_front());
    end
    always @(negedge clk) begin
        lb_v   <= lq.size() > 0 && ($urandom_range(0, 99) >= slow);
        lb_d   <= lq.size() > 0 ? lq[0] : 'x;
        sb_rdy <= $urandom_range(0, 99) >= slow;
    end
    logic [3:0]    rh = 0;                     // sb_rdy as it was: a beat is asked for only with it, and comes 4 cycles later
    always @(posedge clk) rh <= {rh[2:0], sb_rdy};
    always @(negedge clk) if (sb_v && !rh[3]) err("a store's beat without room for it");
    always @(negedge clk) if (sb_v) begin
        if (sq.size() == 0) err("a store's beat not expected");
        else begin
            sb_t e;
            logic [8*BB-1:0] mm;
            e = sq.pop_front();
            for (int b = 0; b < BB; b++) mm[8*b +: 8] = {8{e.be[b]}};
            if (sb_be !== e.be || ((sb_d ^ e.d) & mm) !== '0) err($sformatf("a store's beat: %h %b, expected %h %b", sb_d, sb_be, e.d, e.be));
            if (sb_f !== e.f || sb_l !== e.l || sb_r !== e.r || (sb_f && sb_fe !== e.fe) || (sb_l && sb_fl !== e.fl)) err("a store's beat: first, last, the address");
        end
    end

    logic [VLEN-1:0] D [32];                   // the lanes' registers
    for (genvar g = 0; g < NL; g++) for (genvar w = 0; w < NW; w++) for (genvar b = 0; b < 8; b++)
        assign D[w / BR][64*NL*(w % BR) + 64*g + 8*b +: 8] = dut.g_ln[g].u_ln.g_bk[w % 2].g_by[b].m[w / 2];

    localparam logic [6:0] ADD = 7'd0, SUB = 7'd1, RSUB = 7'd2, AND = 7'd3, OR = 7'd4, XOR = 7'd5,
                           MINU = 7'd6, MIN = 7'd7, MAXU = 7'd8, MAX = 7'd9,
                           SLL = 7'd10, SRL = 7'd11, SRA = 7'd12, MERGE = 7'd13, ADC = 7'd14, SBC = 7'd15,
                           MUL = 7'd16, MACC = 7'd17, NMSAC = 7'd18,
                           CEQ = 7'd32, CNE = 7'd33, CLTU = 7'd34, CLT = 7'd35, CLEU = 7'd36, CLE = 7'd37,
                           CGTU = 7'd38, CGT = 7'd39, CADC = 7'd40, CSBC = 7'd41,
                           SADDU = 7'd64, SADD = 7'd65, SSUBU = 7'd66, SSUB = 7'd67, AADDU = 7'd68, AADD = 7'd69, ASUBU = 7'd70, ASUB = 7'd71,
                           WMUL = 7'd80, WMACC = 7'd81, WADD = 7'd82, WSUB = 7'd83, EXT = 7'd84, MULH = 7'd85, SMUL = 7'd86, SHR = 7'd87, SSHR = 7'd88;
    localparam int NOP = 46;
    logic [6:0] ops [NOP] = '{ADD, SUB, RSUB, AND, OR, XOR, MINU, MIN, MAXU, MAX, SLL, SRL, SRA, MERGE, ADC, SBC, MUL, MACC, NMSAC,
                              CEQ, CNE, CLTU, CLT, CLEU, CLE, CGTU, CGT, CADC, CSBC, SADDU, SADD, SSUBU, SSUB, AADDU, AADD, ASUBU, ASUB,
                              WMUL, WMACC, WADD, WSUB, EXT, MULH, SMUL, SHR, SSHR};
    function automatic logic isw(logic [6:0] op); return op >= WMUL && op <= EXT; endfunction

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
    function automatic big clp(big v, int n, logic sg);
        big hi = sg ? (big'(1) <<< (n - 1)) - 1 : (big'(1) <<< n) - 1, lo = sg ? -(big'(1) <<< (n - 1)) : big'(0);
        return v > hi ? hi : v < lo ? lo : v;
    endfunction
    // P2 V3's: in_sew the elements' size, for what widens and narrows the smaller one
    task automatic model3();
        int n = 8 << in_sew, w = 2 * n, dn;
        logic [VLEN-1:0] v0 = M[0];
        logic s1 = in_fx[3], s2 = in_fx[4];
        dn = isw(in_op) ? w : n;
        for (int i = in_vst; i < in_vl; i++) begin
            longint unsigned a, b;
            big x, y, v, t;
            logic [VLEN-1:0] mm;
            if (!in_vm && !v0[i]) continue;
            a = in_sx ? in_x & (n == 64 ? '1 : (64'd1 << n) - 1) : rd(in_vs1, n, i);
            x = ex(a, n, s1);
            v = 0; t = 0;
            if (in_op == SHR) y = ex(rd(in_vs2, w, i), w, s2);
            else if (isw(in_op)) y = in_fx[0] ? ex(rd(in_vs2, w, i), w, 0) : ex(rd(in_vs2, n, i), n, s2);
            else y = ex(rd(in_vs2, n, i), n, s2);
            case (in_op)
                WMUL:  v = x * y;
                WMACC: v = x * y + ex(rd(in_vd, w, i), w, 0);
                WADD:  v = y + x;
                WSUB:  v = y - x;
                EXT:   v = ex(rd(in_vs1, n >> in_fx[2:1], i), n >> in_fx[2:1], s1);
                MULH:  v = (x * y) >>> n;
                SMUL:  begin t = rnd(x * y, n - 1); v = clp(t, n, 1'b1); if (v != t) sat_m = 1; end
                SHR:   if (in_fx[5]) begin t = rnd(y, int'(a & 64'(w - 1))); v = clp(t, n, s2); if (v != t) sat_m = 1; end else v = y >>> int'(a & 64'(w - 1));
                SSHR:  v = rnd(y, int'(a & 64'(n - 1)));
                default: begin
                    logic sg;
                    sg = in_op[0]; x = ex(a, n, sg); y = ex(rd(in_vs2, n, i), n, sg);
                    v = in_op[1] ? y - x : y + x;
                    if (in_op[2]) v = rnd(v, 1);
                    else begin t = v; v = clp(t, n, sg); if (v != t) sat_m = 1; end
                end
            endcase
            mm = VLEN'(dn == 64 ? 64'hFFFF_FFFF_FFFF_FFFF : (64'd1 << dn) - 1) << ((i * dn) % VLEN);
            M[in_vd + i * dn / VLEN] = (M[in_vd + i * dn / VLEN] & ~mm) | ((VLEN'(v[63:0]) << ((i * dn) % VLEN)) & mm);
        end
    endtask

    logic [VLEN-1:0] M [32];
    logic [63:0]     rq [$];
    int  n_pm = 0, n_gh = 0, n_sat = 0, mempc = 0, n_mem = 0, n_ins = 0, n_err = 0, n_cmp = 0, n_msk = 0, n_xs = 0, n_run = 0, cyc = 0;
    always @(posedge clk) cyc <= cyc + 1;

    function automatic void err(string s);
        n_err++;
        if (n_err <= 10) $display("ERROR cyc %0d (instruction %0d): %s", cyc, n_ins, s);
    endfunction
    // element i of a group of registers
    function automatic longint unsigned rd(int r, int n, int i);
        logic [VLEN-1:0] t;
        t = M[(r + i * n / VLEN) % 32] >> ((i * n) % VLEN);
        return (n == 64) ? t[63:0] : t[63:0] & ((64'd1 << n) - 1);
    endfunction
    function automatic longint sx(longint unsigned v, int n);
        return (n == 64) ? longint'(v) : longint'(v << (64 - n)) >>> (64 - n);
    endfunction

    // M4_VPERM's (in_op 96 up)
    localparam logic [6:0] REDU = 7'd96, WREDU = 7'd104, WRED = 7'd105, SUP = 7'd106, SDN = 7'd107, S1UP = 7'd108, S1DN = 7'd109, GATH = 7'd110, GA16 = 7'd111,
                           COMP = 7'd112, MLOG = 7'd113, SBF = 7'd114, SOF = 7'd115, SIF = 7'd116, IOTA = 7'd117, CPOP = 7'd118, FIRST = 7'd119, DIVU = 7'd120, DIV = 7'd121,
                           REMU = 7'd122, REM = 7'd123;
    task automatic wr(int r, int n, int i, longint unsigned v);
        logic [VLEN-1:0] mm;
        mm = VLEN'(n == 64 ? 64'hFFFF_FFFF_FFFF_FFFF : (64'd1 << n) - 1) << ((i * n) % VLEN);
        M[r + i * n / VLEN] = (M[r + i * n / VLEN] & ~mm) | ((VLEN'(v) << ((i * n) % VLEN)) & mm);
    endtask
    task automatic modelp();
        int n = 8 << in_sew, w, c;
        int vlmax = (32 << 3 >> (6 - in_fx[5:3])) / (n / 8);
        logic [VLEN-1:0] v0 = M[0], a, b, o;
        longint unsigned r, x, y;
        logic f;
        if (in_op <= WRED) begin
            if (in_vl == 0) return;
            w = in_op >= WREDU ? 2 * n : n;
            r = rd(in_vs1, w, 0);
            for (int i = 0; i < in_vl; i++) if (in_vm || v0[i]) begin
                x = rd(in_vs2, n, i);
                if (in_op == WRED) x = sx(x, n);
                case (in_op - REDU)
                    1: r &= x;
                    2: r |= x;
                    3: r ^= x;
                    4: if (x < r) r = x;
                    5: if (sx(x, n) < sx(r, n)) r = x;
                    6: if (x > r) r = x;
                    7: if (sx(x, n) > sx(r, n)) r = x;
                    default: r += x;
                endcase
                if (w != 64) r &= (64'd1 << w) - 1;
            end
            wr(in_vd, w, 0, r);
        end else if (in_op == MLOG) begin
            a = M[in_vs2]; b = M[in_vs1];
            case (in_fx[2:0])
                0: o = a & ~b;
                1: o = a & b;
                2: o = a | b;
                3: o = a ^ b;
                4: o = a | ~b;
                5: o = ~(a & b);
                6: o = ~(a | b);
                default: o = ~(a ^ b);
            endcase
            for (int i = 0; i < in_vl; i++) M[in_vd][i] = o[i];
        end else if (in_op >= SBF && in_op <= SIF) begin
            f = 0; a = M[in_vs2];
            for (int i = 0; i < in_vl; i++) if (in_vm || v0[i]) begin
                M[in_vd][i] = in_op == SBF ? !f && !a[i] : in_op == SIF ? !f : !f && a[i];
                f |= a[i];
            end
        end else if (in_op == CPOP || in_op == FIRST) begin
            c = 0; r = '1; a = M[in_vs2];
            for (int i = 0; i < in_vl; i++) if ((in_vm || v0[i]) && a[i]) begin c++; if (&r) r = 64'(i); end
            rq.push_back(in_op == CPOP ? 64'(c) : r);
        end else if (in_op == COMP) begin
            c = 0; a = M[in_vs1];
            for (int i = 0; i < in_vl; i++) if (a[i]) begin wr(in_vd, n, c, rd(in_vs2, n, i)); c++; end
        end else if (in_op == IOTA) begin
            c = 0; a = M[in_vs2];
            for (int i = 0; i < in_vl; i++) if (in_vm || v0[i]) begin wr(in_vd, n, i, in_fx[0] ? 64'(i) : 64'(c)); c += int'(a[i]); end
        end else begin
            longint p, q;
            logic [VLEN-1:0] Q [32];
            Q = M;
            for (int i = 0; i < in_vl; i++) if (in_vm || v0[i]) begin
                x = rd(in_vs2, n, i); y = in_sx ? in_x & (n == 64 ? '1 : (64'd1 << n) - 1) : rd(in_vs1, n, i);
                case (in_op)
                    SUP:  if (64'(i) >= in_x) r = rd(in_vs2, n, i - int'(in_x)); else continue;
                    SDN:  r = in_x < 64'(vlmax) && i + int'(in_x) < vlmax ? rd(in_vs2, n, i + int'(in_x)) : 0;
                    S1UP: r = i == 0 ? in_x : rd(in_vs2, n, i - 1);
                    S1DN: r = i == in_vl - 1 ? in_x : rd(in_vs2, n, i + 1);
                    GATH: begin y = in_sx ? in_x : y; r = y < 64'(vlmax) ? rd(in_vs2, n, int'(y)) : 0; if (y < 64'(vlmax)) n_gh++; end
                    GA16: begin y = rd(in_vs1, 16, i); r = y < 64'(vlmax) ? rd(in_vs2, n, int'(y)) : 0; end
                    DIVU: r = y == 0 ? '1 : x / y;
                    REMU: r = y == 0 ? x : x % y;
                    DIV:  begin p = sx(x, n); q = sx(y, n); if (y == 0) r = '1; else if (q == -1) r = -p; else begin p = p / q; r = p; end end
                    default: begin p = sx(x, n); q = sx(y, n); if (y == 0) r = x; else if (q == -1) r = 0; else begin p = p % q; r = p; end end
                endcase
                begin
                    logic [VLEN-1:0] t [32];
                    t = M; M = Q; wr(in_vd, n, i, r); Q = M; M = t;     // (what is read stays as it was)
                end
            end
            M = Q;
        end
    endtask

    task automatic model();
        int n = 8 << in_sew;
        longint unsigned msk = (n == 64) ? '1 : (64'd1 << n) - 1;
        logic [VLEN-1:0] v0 = M[0], md = M[in_vd];
        logic km = in_op == MERGE || in_op == ADC || in_op == SBC || in_op == CADC || in_op == CSBC;
        if (in_mem) begin
            int nb = n / 8, a0 = in_vst * nb, a1 = in_vl * nb - 1, r0 = int'(in_x[LB-1:0]);
            if (in_vst >= in_vl) return;
            for (int k = a0 / BB; k <= a1 / BB; k++) begin
                logic [8*BB-1:0] d;
                logic [BB-1:0]   be;
                sb_t             e;
                for (int j = 0; j < 2 * NL; j++) d[32*j +: 32] = $urandom;
                for (int b = 0; b < BB; b++) begin
                    int y = k * BB + b;
                    be[b] = y >= a0 && y <= a1 && (in_vm || v0[y / nb]);
                    if (in_st) d[8*b +: 8] = M[(in_vd + y * 8 / VLEN) % 32][(y * 8) % VLEN +: 8];
                    else if (be[b]) M[in_vd + y * 8 / VLEN][(y * 8) % VLEN +: 8] = d[8*b +: 8];
                end
                e.d = d; e.be = be; e.r = LB'(r0); e.f = k == a0 / BB; e.l = k == a1 / BB;
                e.fe = a0 % BB + r0 >= BB; e.fl = a1 % BB + r0 >= BB;
                if (in_st) sq.push_back(e); else lq.push_back(d);
            end
            return;
        end
        if (in_op[6:5] == 2'b11) begin modelp(); return; end
        if (in_op[6]) begin model3(); return; end
        if (in_xs) begin rq.push_back(64'(sx(rd(in_vs2, n, 0), n))); return; end
        for (int i = in_vst; i < in_vl; i++) begin
            longint unsigned a, b, c, v, t;
            logic [64:0] w;
            logic k, mi;
            int   s;
            if (!in_vm && !km && !v0[i]) continue;
            mi = in_vm ? in_op == MERGE : v0[i];
            a = in_sx ? in_x & msk : rd(in_vs1, n, i); b = rd(in_vs2, n, i); c = rd(in_vd, n, i);
            if (in_mad && in_op[4] && in_op != MUL) begin t = b; b = c; c = t; end
            if (in_mad && in_op == MUL) b = c;                  // (not an instruction; the bench gives none)
            s = int'(a % n); v = 0; k = 0;
            case (in_op)
                ADD:   v = b + a;
                SUB:   v = b - a;
                RSUB:  v = a - b;
                ADC:   v = b + a + 64'(mi);
                SBC:   v = b - a - 64'(mi);
                AND:   v = b & a;
                OR:    v = b | a;
                XOR:   v = b ^ a;
                MINU:  v = (b < a) ? b : a;
                MAXU:  v = (b < a) ? a : b;
                MIN:   v = (sx(b, n) < sx(a, n)) ? b : a;
                MAX:   v = (sx(b, n) < sx(a, n)) ? a : b;
                SLL:   v = b << s;
                SRL:   v = b >> s;
                SRA:   v = longint'(sx(b, n) >>> s);
                MERGE: v = mi ? a : b;
                MUL:   v = b * a;
                MACC:  v = c + b * a;
                NMSAC: v = c - b * a;
                CEQ:   k = b == a;
                CNE:   k = b != a;
                CLTU:  k = b < a;
                CLT:   k = sx(b, n) < sx(a, n);
                CLEU:  k = b <= a;
                CLE:   k = sx(b, n) <= sx(a, n);
                CGTU:  k = b > a;
                CGT:   k = sx(b, n) > sx(a, n);
                CADC:  begin w = 65'(b) + 65'(a) + 65'(mi); k = w[n]; end
                CSBC:  k = 65'(b) < 65'(a) + 65'(mi);
                default: ;
            endcase
            if (in_op[5]) md[i] = k;
            else begin
                logic [VLEN-1:0] mm;
                mm = VLEN'(msk) << ((i * n) % VLEN);
                M[in_vd + i * n / VLEN] = (M[in_vd + i * n / VLEN] & ~mm) | ((VLEN'(v) << ((i * n) % VLEN)) & mm);
            end
        end
        if (in_op[5]) M[in_vd] = md;
    endtask

    // drive what is in in_* until it is taken
    task automatic send();
        if ($test$plusargs("tr")) $display("%0d %0d: op %0d fx %b sew %0d vl %0d vst %0d vd %0d vs1 %0d vs2 %0d sx %b x %h vm %b mad %b mem %b st %b", cyc, n_ins, in_op, in_fx, in_sew, in_vl, in_vst, in_vd, in_vs1, in_vs2, in_sx, in_x, in_vm, in_mad, in_mem, in_st);
        in_v = 1;
        while (!in_rdy) @(negedge clk);
        model();
        n_ins++;
        @(negedge clk);
        in_v = 0;
    endtask
    task automatic drain();
        while (!idle) @(negedge clk);
    endtask

    function automatic logic [4:0] reg_(int l);            // aligned to l registers
        int r;
        r = ($urandom_range(0, 9) == 0) ? $urandom_range(0, 31) : (l > 2) ? $urandom_range(0, 31) : $urandom_range(0, 5);
        return 5'(r / l * l);
    endfunction

    // register r (of l registers) inside vd's group of d, not as its last part
    function automatic logic bado(int vd, int d, int r, int l, logic frac);
        return r < vd + d && r + l > vd && (frac || r != vd + d - l);
    endfunction
    task automatic make3(int l, logic frac);
        int d, l1;
        logic s;
        in_fx = '0;
        s = 1'($urandom); in_fx[3] = s; in_fx[4] = (in_op == WMUL || in_op == WMACC || in_op == MULH) ? 1'($urandom) : s;
        d = frac ? 1 : 2 * l;
        if (in_op == SMUL) in_fx[4:3] = 2'b11;
        if (in_op == EXT) begin in_sx = 0; in_fx[2:1] = 2'($urandom_range(0, in_sew)); end
        if (in_op == SHR || in_op == SSHR) begin in_fx[3] = 0; in_fx[5] = 1'($urandom); end
        if (in_op == WADD || in_op == WSUB) in_fx[0] = 1'($urandom);
        l1 = l >> in_fx[2:1];
        if (l1 == 0) begin l1 = 1; if (in_op == EXT) frac = 1; end
        if (isw(in_op)) begin
            do begin
                in_vd = reg_(d); in_vs1 = reg_(l1); in_vs2 = reg_(in_fx[0] ? d : l);
                if ($urandom_range(0, 3) == 0 && !frac) in_vs1 = 5'(in_vd + d - l1);
            end while ((!in_vm && in_vd == 5'd0) || (!in_sx && bado(in_vd, d, in_vs1, l1, frac)) || (!in_fx[0] && in_op != EXT && bado(in_vd, d, in_vs2, l, frac)));
        end else if (in_op == SHR) begin
            do begin in_vd = reg_(l); in_vs1 = reg_(l); in_vs2 = reg_(d); if ($urandom_range(0, 3) == 0) in_vs2 = 5'(in_vd / d * d); end
            while ((!in_vm && in_vd == 5'd0) || (in_vd != in_vs2 && in_vd / d * d == in_vs2));
        end
    endtask

    // an instruction before the one made: it prepares a register of it
    task automatic first(logic [6:0] op, int sew, int vl, int r, longint unsigned x);
        logic [6:0] o = in_op; logic [1:0] s = in_sew; logic [8:0] v = in_vl; logic [4:0] d = in_vd, a = in_vs1, b = in_vs2;
        logic [63:0] y = in_x; logic sx_ = in_sx, m = in_vm, xs = in_xs; logic [5:0] f = in_fx;
        set(op, sew, vl, r, 0, r); in_sx = 1; in_x = x;
        send();
        in_op = o; in_sew = s; in_vl = v; in_vd = d; in_vs1 = a; in_vs2 = b; in_x = y; in_sx = sx_; in_vm = m; in_xs = xs; in_fx = f;
    endtask
    task automatic makep(int lm, int l, int vlmax);
        int k, l2, n;
        n = 8 << in_sew; l2 = 1;
        in_mad = 0; in_xs = 0; in_vst = 0; in_sx = 0;
        do begin
            in_op = 7'd96 + 7'($urandom_range(0, 27));
            if ($urandom_range(0, 1) == 0) in_op = 7'd106 + 7'($urandom_range(0, 17));
            k = lm + 1 - int'(in_sew);
        end while ((in_op >= WREDU && in_op <= WRED && in_sew == 3) || (in_op == GA16 && (k < -3 || k > 3)));
        if (in_op == GA16) l2 = k > 0 ? 1 << k : 1; else l2 = l;
        in_fx = {3'(lm + 3), 3'($urandom)};
        in_xs = in_op == CPOP || in_op == FIRST;
        in_sx = (in_op >= SUP && in_op <= S1DN) || ((in_op == GATH || in_op >= DIVU) && $urandom_range(0, 1) == 0);
        in_vm = in_op == COMP || in_op == MLOG || $urandom_range(0, 1) == 0;
        for (int t = 0; ; t++) begin
            in_vd = reg_(l); in_vs2 = reg_(l); in_vs1 = reg_(l2);
            if (in_op <= WRED) begin in_vd = reg_(1); in_vs1 = reg_(1); break; end
            if (in_op >= MLOG && in_op <= SIF) begin in_vd = reg_(1); in_vs1 = reg_(1); in_vs2 = reg_(1); end
            if (in_op == IOTA || in_xs) in_vs2 = reg_(1);
            if (in_op == COMP) in_vs1 = reg_(1);
            if (!in_vm && !in_xs && in_vd == 0) continue;
            if ((in_op == SUP || in_op == S1UP || in_op == GATH || in_op == GA16 || in_op == COMP || (in_op >= SBF && in_op <= SIF)) && in_vd == in_vs2) continue;
            if (in_op == GATH && !in_sx && in_vd == in_vs1) continue;
            if (in_op == GA16 && in_vs1 < in_vd + l && in_vd < in_vs1 + l2) continue;
            if (in_op == COMP && in_vs1 >= in_vd && in_vs1 < in_vd + l) continue;
            if (in_op == IOTA && !in_fx[0] && in_vs2 >= in_vd && in_vs2 < in_vd + l) continue;
            break;
        end
        if (in_op >= SUP && in_op <= GA16 && $urandom_range(0, 7) != 0) in_x = 64'($urandom_range(0, $urandom_range(0, 1) ? 5 : vlmax + 1));
        if (in_op >= DIVU && $urandom_range(0, 3) == 0) in_x = 64'(longint'($urandom_range(0, 2)) - 1);
        // indices in range, few bits in a mask, special operands of the division
        if (in_op == GATH && !in_sx && $urandom_range(0, 7) != 0) first(AND, in_sew, in_vl, in_vs1, longint'(vlmax) * ($urandom_range(0, 3) == 0 ? 2 : 1) - 1);
        if (in_op == GA16 && $urandom_range(0, 7) != 0) first(AND, 1, in_vl, in_vs1, longint'(vlmax) * ($urandom_range(0, 3) == 0 ? 2 : 1) - 1);
        if (((in_op >= SBF && in_op <= SIF) || in_op == FIRST) && $urandom_range(0, 3) != 0) begin
            first(MERGE, 3, 4, in_vs2, 0);
            if ($urandom_range(0, 3) != 0) first(MERGE, 3, $urandom_range(1, 4), in_vs2, 64'd1 << $urandom_range(0, 63));
        end
        if (in_op >= DIVU && $urandom_range(0, 3) == 0) first(MERGE, in_sew, $urandom_range(0, int'(in_vl)), in_vs2, 64'd1 << (n - 1));
        if (in_op >= DIVU && !in_sx && $urandom_range(0, 2) == 0) first(MERGE, in_sew, $urandom_range(0, int'(in_vl)), in_vs1, longint'($urandom_range(0, 4)) - 2);
        // indices that are in range but for one bit far above
        if ((in_op == GATH && !in_sx && in_sew != 0 || in_op == GA16) && $urandom_range(0, 3) == 0)
            first(MERGE, in_op == GA16 ? 1 : in_sew, $urandom_range(0, int'(in_vl)), in_vs1, (64'd1 << $urandom_range(5, in_op == GA16 ? 15 : n - 1)) | 64'($urandom_range(0, 3)));
        // the ends of the ranges alone: a minimum, a maximum of nothing else
        if (in_op >= 7'd100 && in_op <= 7'd103 && $urandom_range(0, 2) == 0) begin
            longint unsigned v;
            v = $urandom_range(0, 1) == 0 ? 64'd1 << (n - 1) : (64'd1 << (n - 1)) - 1;
            if ($urandom_range(0, 3) == 0) v = $urandom_range(0, 1) == 0 ? '0 : '1;
            first(MERGE, in_sew, in_vl, in_vs2, v); first(MERGE, in_sew, 1, in_vs1, v);
        end
        n_pm++;
    endtask

    task automatic make();
        int lm, l, vlmax, n, p;
        in_op  = ops[$urandom_range(0, NOP - 1)];
        in_sew = 2'($urandom);
        if (isw(in_op) || in_op == SHR) in_sew = 2'($urandom_range(0, 2));
        n  = 8 << in_sew;
        lm = ($urandom_range(0, 1) == 0) ? 0 : $urandom_range(0, 6) - 3;      // log2 LMUL
        if (lm < 0 && (n << -lm) > 64) lm = 0;                                // SEW <= 64 * LMUL
        if ((isw(in_op) || in_op == SHR) && lm == 3) lm = 2;
        l  = lm > 0 ? 1 << lm : 1;
        vlmax = lm < 0 ? (VLEN / n) >> -lm : (VLEN / n) << lm;
        p = $urandom_range(0, 9);
        in_vl  = 9'(p < 4 ? vlmax : p < 5 ? 0 : p < 7 ? $urandom_range(0, vlmax < 9 ? vlmax : 9) : $urandom_range(0, vlmax));
        in_vst = ($urandom_range(0, 15) == 0) ? 8'($urandom_range(0, vlmax - 1)) : 8'd0;
        in_x   = {$urandom, $urandom};
        if ($urandom_range(0, 1) == 0) in_x = 64'(longint'($urandom_range(0, 32)) - 16);
        else if ($urandom_range(0, 3) == 0) in_x = 64'd1 << $urandom_range(0, 63);
        in_sx  = $urandom_range(0, 2) == 0;
        in_vm  = $urandom_range(0, 2) != 0;
        if (in_op == ADC || in_op == SBC) in_vm = 0;
        in_mad = (in_op == MACC || in_op == NMSAC) && $urandom_range(0, 1) == 0;
        in_xs  = 0;
        in_vs1 = reg_(l); in_vs2 = reg_(l);
        if ($urandom_range(0, 7) == 0) in_vs2 = in_vs1;
        in_vd  = in_op[5] ? 5'($urandom_range(0, 1) == 0 ? 0 : $urandom_range(0, 7)) : reg_(l);
        // vd of a compare over a source group: only its lowest register; a masked result not over v0
        if (in_op[5] && l > 1) begin
            if (!in_sx && in_vd / l * l == in_vs1 && in_vd != in_vs1) in_vd = in_vs1;
            if (in_vd / l * l == in_vs2 && in_vd != in_vs2) in_vd = in_vs2;
            if (!in_sx && in_vd / l * l == in_vs1 && in_vd != in_vs1) in_vd = in_vs1;
        end
        if (!in_op[5] && !in_vm && in_vd == 5'd0) in_vd = 5'(l);
        in_fx = '0;
        if (in_op[6]) make3(l, lm < 0);
        if ($urandom_range(0, 99) < 12) makep(lm, l, vlmax);
        else
        if ($urandom_range(0, 19) == 0) begin                                 // vmv.x.s
            in_op = MERGE; in_xs = 1; in_sx = 0; in_vm = 1; in_mad = 0; in_vs2 = 5'($urandom_range(0, 7)); n_xs++;
        end
        in_mem = 0; in_st = 0;
        if ($urandom_range(0, 99) < mempc) begin                              // a load, a store
            in_op = MERGE; in_fx = '0;
            in_mem = 1; in_st = $urandom_range(0, 1) == 0; in_xs = 0; in_mad = 0; in_sx = 1;
            in_vd = reg_(l); if (!in_st && !in_vm && in_vd == 5'd0) in_vd = 5'(l);
            n_mem++;
        end
        if (in_op[6:5] == 2'b01 && !in_mem) n_cmp++;
        if (!in_vm) n_msk++;
    endtask

    always @(negedge clk) if (r_v) begin
        if (rq.size() == 0) err("vmv.x.s: a result not expected");
        else begin
            logic [63:0] e;
            e = rq.pop_front();
            if (r_d !== e) err($sformatf("vmv.x.s: %h, expected %h", r_d, e));
        end
    end

    // cycles from the first instruction taken until the unit is empty, less those of one alone: what the n - 1 others cost
    int t0, t1;
    task automatic set(logic [6:0] op, int sew, int vl, int vd, int vs1, int vs2, logic vm = 1);
        in_op = op; in_sew = 2'(sew); in_vl = 9'(vl); in_vst = 0; in_vd = 5'(vd); in_vs1 = 5'(vs1); in_vs2 = 5'(vs2); in_vm = vm;
        in_sx = 0; in_mad = 0; in_xs = 0; in_mem = 0; in_st = 0; in_fx = '0;
    endtask
    task automatic seq(string nm, logic [6:0] a, logic [6:0] b, int sew, int vl, int kind, int want, int tail);
        int t, x;
        drain(); @(negedge clk);
        t = cyc;
        for (int i = 0; i < 32; i++) begin
            case (kind)
                0: set(i % 2 ? b : a, sew, vl, 8 + (i + 1) % 8, 8 + i % 8, 8 + i % 8);          // each uses the one before
                1: set(i % 2 ? b : a, sew, vl, 8 + i % 8, 16, 17);                              // independent
                2: set(a, sew, vl, 8, 16, 17);                                                  // accumulates in v8
                6: set(a, sew, vl, 8 + i % 8, 8 + i % 8, 8 + i % 8);                            // on its own register
                4, 5: begin                                                                      // M4_VPERM's, LMUL 1, 8
                    set(a, sew, vl, 8, 16, 24); in_fx = {kind == 4 ? 3'd3 : 3'd6, 3'd1};
                    in_x = 64'd1; in_sx = (a >= SUP && a <= S1DN) || (a == GATH && b != GATH); in_xs = a == CPOP || a == FIRST;
                end
                default: if (i % 2) set(b, sew, vl, 9, 16, 17, 0); else set(a, sew, vl, 0, 16, 17);     // a compare to v0, a masked µop
            endcase
            send();
        end
        drain();
        x = cyc - t - tail;
        $display("  %-44s %6.2f cycles an instruction", nm, real'(x) / 32);
        if (want >= 0 && x != want) err($sformatf("%s: %0d cycles for 32, expected %0d", nm, x, want));
    endtask

    initial begin
        for (int i = 0; i < 32; i++) M[i] = '0;
        #22 rst_n = 1;
        @(negedge clk);
        // something in every register
        for (int i = 0; i < 128; i++) begin
            set(MERGE, 3, 4, i % 32, 0, 0); in_sx = 1; in_x = {$urandom, $urandom};
            in_vst = 8'(i / 32); send();
        end
        for (int t = 0; t < NBAT && n_err < 10; t++) begin
            int len, gap;
            len = $urandom_range(1, 12);
            slow = ($urandom_range(0, 1) == 0) ? 0 : $urandom_range(0, 90); mempc = ($urandom_range(0, 3) == 0) ? 0 : 50;
            gap = $urandom_range(0, 3) == 0 ? 60 : 0;
            for (int i = 0; i < len; i++) begin
                make(); send();
                while ($urandom_range(0, 99) < gap) @(negedge clk);
            end
            drain();
            for (int r = 0; r < 32; r++) if (D[r] !== M[r]) err($sformatf("v%0d = %h, expected %h (the last: op %0d sew %0d vl %0d vd %0d vm %b)", r, D[r], M[r], in_op, in_sew, in_vl, in_vd, in_vm));
            if (dut.u_seq.vm0 !== M[0]) err("the copy of v0");
            if (sq.size() != 0 || lq.size() != 0) err("beats of loads or stores left");
            if (rq.size() != 0) err("vmv.x.s: a result never came");
            if (sat_m !== sat_d) err($sformatf("vxsat %b, expected %b", sat_d, sat_m));
            if (sat_m) n_sat++;
            sat_m = 0; sat_d = 0;
            if ($urandom_range(0, 3) == 0) vxrm = 2'($urandom);
        end
        slow = 0;
        // rare in the above: v0's upper half from the multiplier (vstart), its lower half from the ALU
        // right after, then the upper half as a mask
        for (int t = 0; t < 50; t++) begin
            for (int i = 1; i < 32; i++) begin set(MERGE, 3, 4, i, 0, 0); in_sx = 1; in_x = {$urandom, $urandom}; in_vst = 8'($urandom_range(0, 3)); send(); end
            set(MUL, 0, 32, 0, 5, 6); in_vst = 8'd16; send();
            set(ADD, 0, 16, 0, 7, 9); send();
            set(ADD, 0, 256, 8, 16, 24, 0); in_vst = 8'd128; send();
            drain();
            for (int i = 0; i < 32; i++) if (D[i] !== M[i]) err($sformatf("v0 from both: v%0d = %h, expected %h", i, D[i], M[i]));
        end
        $display("%0d instructions (compares %0d, masked %0d, vmv.x.s %0d, loads and stores %0d; M4_VPERM's %0d; runs with vxsat set %0d), %0d cycles", n_ins, n_cmp, n_msk, n_xs, n_mem, n_pm, n_sat, cyc);
        if (n_err == 0) begin
            $display("cycles, NL = %0d:", NL);
            seq("vadd -> vadd, vl 32 bytes (LMUL 1)",  ADD, ADD, 2, 8,  0, NL == 2 ? 64 : -1, 14);
            seq("vadd -> vadd, vl 16 bytes",           ADD, ADD, 2, 4,  0, NL == 2 ? 63 : -1, 14);
            seq("vadd, independent, vl 32 bytes",      ADD, ADD, 2, 8,  1, NL == 2 ? 64 : -1, 14);
            seq("vadd, independent, vl 16 bytes",      ADD, ADD, 2, 4,  1, NL == 2 ? 32 : -1, 14);
            seq("vmul -> vadd -> vmul, vl 32 bytes",   MUL, ADD, 2, 8,  0, NL == 2 ? 127 : -1, 14);
            seq("vmul, vadd, independent, vl 32 bytes",MUL, ADD, 2, 8,  1, NL == 2 ? 96 : -1, 14);
            seq("vmacc into one register, 32 bytes",   MACC, MACC, 2, 8,  2, NL == 2 ? 64 : -1, 14);
            seq("vmacc into one register, 16 bytes",   MACC, MACC, 2, 4,  2, NL == 2 ? 32 : -1, 14);
            seq("vwmacc into one register, 32 bytes",  WMACC, WMACC, 0, 16, 2, NL == 2 ? 64 : -1, 14);
            seq("vmul SEW 64, independent, 32 bytes",  MUL, MUL, 3, 4,  1, NL == 2 ? 192 : -1, 14);
            seq("vmulh SEW 32, independent, 32 bytes", MULH, MULH, 2, 8,  1, NL == 2 ? 128 : -1, 14);
            seq("vnsra to SEW 8, independent, 16 bytes", SHR, SHR, 0, 16,  1, NL == 2 ? 64 : -1, 14);
            seq("vmslt v0, vadd masked, vl 32 bytes",  CLT, ADD, 2, 8,  3, NL == 2 ? 160 : -1, 14);
            seq("vmulh SEW 32 of its own register, 32 bytes", MULH, MULH, 2, 8,  6, NL == 2 ? 128 : -1, 14);
            // M4_VPERM's: 32 bytes (LMUL 1), 256 (LMUL 8)
            for (int q = 4; q < 6; q++) begin
                int n; string g;
                n = q == 4 ? 32 : 256; g = q == 4 ? "LMUL 1" : "LMUL 8";
                seq({"vredsum, SEW 32, ", g},      7'd96, 7'd96, 2, n / 4, q, NL != 2 ? -1 : 32 * (q == 4 ? 26 : 54) - 1, 14);
                seq({"vredsum, SEW 8, ", g},       7'd96, 7'd96, 0, n, q, NL != 2 ? -1 : 32 * (q == 4 ? 30 : 58) - 1, 14);
                seq({"vwredsum, SEW 8, ", g},      WRED, WRED, 0, n, q, NL != 2 ? -1 : 32 * (q == 4 ? 32 : 88) - 1, 14);
                seq({"vslidedown.vi 1, SEW 32, ", g}, SDN, SDN, 2, n / 4, q, NL != 2 ? -1 : 32 * (q == 4 ? 15 : 29) - 1, 14);
                seq({"vslide1up, SEW 32, ", g},    S1UP, S1UP, 2, n / 4, q, NL != 2 ? -1 : 32 * (q == 4 ? 15 : 29) - 1, 14);
                seq({"vrgather.vv, SEW 8, ", g},   GATH, GATH, 0, n, q, NL != 2 ? -1 : 32 * (q == 4 ? 18 : 284) - 1, 14);
                seq({"vrgather.vi, SEW 8, ", g},   GATH, SUP, 0, n, q, NL != 2 ? -1 : 32 * (q == 4 ? 14 : 28) - 1, 14);
                seq({"vcompress, SEW 32, ", g},    COMP, COMP, 2, n / 4, q, NL != 2 ? -1 : 32 * (q == 4 ? 21 : 77) - 1, 14);
                seq({"viota, SEW 32, ", g},        IOTA, IOTA, 2, n / 4, q, NL != 2 ? -1 : 32 * (q == 4 ? 15 : 29) - 1, 14);
                seq({"vmand.mm, ", g},             MLOG, MLOG, 0, n, q, NL != 2 ? -1 : 32 * (q == 4 ? 14 : 17) - 1, 14);
                seq({"vcpop.m, ", g},              CPOP, CPOP, 0, n, q, NL != 2 ? -1 : 32 * (q == 4 ? 16 : 31) - 1, 14);
                seq({"vdiv, SEW 8, ", g},          DIV, DIV, 0, n, q, NL != 2 ? -1 : 32 * (q == 4 ? 66 : 402) - 1, 14);
                seq({"vdiv, SEW 32, ", g},         DIV, DIV, 2, n / 4, q, NL != 2 ? -1 : 32 * (q == 4 ? 162 : 1170) - 1, 14);
                seq({"vdiv, SEW 64, ", g},         DIV, DIV, 3, n / 8, q, NL != 2 ? -1 : 32 * (q == 4 ? 290 : 2194) - 1, 14);
            end
            // vle, vadd, vse of 256 and 32 bytes (LMUL 8, 1), again and again, their data always there
            for (int q = 0; q < 2; q++) begin
                int t, n;
                n = q ? 32 : 256;
                drain(); @(negedge clk); t = cyc;
                for (int i = 0; i < 16; i++) begin
                    set(ADD, 0, n, 8, 0, 0);    in_mem = 1; in_x = 0; send();
                    set(ADD, 0, n, 16, 8, 8);   send();
                    set(ADD, 0, n, 16, 0, 0);   in_mem = 1; in_st = 1; in_x = 0; send();
                end
                drain();
                $display("  vle, vadd, vse, %3d bytes                     %6.2f cycles a turn", n, real'(cyc - t) / 16);
            end
            for (int r = 0; r < 32; r++) if (D[r] !== M[r]) err($sformatf("after the sequences: v%0d", r));
        end
        if (n_ins < NBAT * 5) err("too few");
        if (n_err == 0) $display("PASS"); else $display("FAIL: %0d errors", n_err);
        if (n_err != 0) $fatal(1);
        $finish;
    end
    initial begin #60000000 $display("ERROR the unit hangs"); $fatal(1); end
endmodule
