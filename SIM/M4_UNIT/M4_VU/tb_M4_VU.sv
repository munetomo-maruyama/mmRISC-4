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
    logic [5:0]  in_op = 0;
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
    M4_VU #(.VLEN(VLEN), .NL(NL)) dut (.*);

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

    localparam logic [5:0] ADD = 6'd0, SUB = 6'd1, RSUB = 6'd2, AND = 6'd3, OR = 6'd4, XOR = 6'd5,
                           MINU = 6'd6, MIN = 6'd7, MAXU = 6'd8, MAX = 6'd9,
                           SLL = 6'd10, SRL = 6'd11, SRA = 6'd12, MERGE = 6'd13, ADC = 6'd14, SBC = 6'd15,
                           MUL = 6'd16, MACC = 6'd17, NMSAC = 6'd18,
                           CEQ = 6'd32, CNE = 6'd33, CLTU = 6'd34, CLT = 6'd35, CLEU = 6'd36, CLE = 6'd37,
                           CGTU = 6'd38, CGT = 6'd39, CADC = 6'd40, CSBC = 6'd41;
    localparam int NOP = 29;
    logic [5:0] ops [NOP] = '{ADD, SUB, RSUB, AND, OR, XOR, MINU, MIN, MAXU, MAX, SLL, SRL, SRA, MERGE, ADC, SBC, MUL, MACC, NMSAC,
                              CEQ, CNE, CLTU, CLT, CLEU, CLE, CGTU, CGT, CADC, CSBC};

    logic [VLEN-1:0] M [32];
    logic [63:0]     rq [$];
    int  mempc = 0, n_mem = 0, n_ins = 0, n_err = 0, n_cmp = 0, n_msk = 0, n_xs = 0, n_run = 0, cyc = 0;
    always @(posedge clk) cyc <= cyc + 1;

    function automatic void err(string s);
        n_err++;
        if (n_err <= 10) $display("ERROR cyc %0d: %s", cyc, s);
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

    task automatic make();
        int lm, l, vlmax, n, p;
        in_op  = ops[$urandom_range(0, NOP - 1)];
        in_sew = 2'($urandom);
        if (in_op[4] && in_sew == 2'd3) in_sew = 2'($urandom_range(0, 2));
        n  = 8 << in_sew;
        lm = ($urandom_range(0, 1) == 0) ? 0 : $urandom_range(0, 6) - 3;      // log2 LMUL
        if (lm < 0 && (n << -lm) > 64) lm = 0;                                // SEW <= 64 * LMUL
        l  = lm > 0 ? 1 << lm : 1;
        vlmax = lm < 0 ? (VLEN / n) >> -lm : (VLEN / n) << lm;
        p = $urandom_range(0, 9);
        in_vl  = 9'(p < 4 ? vlmax : p < 5 ? 0 : p < 7 ? $urandom_range(0, vlmax < 9 ? vlmax : 9) : $urandom_range(0, vlmax));
        in_vst = ($urandom_range(0, 15) == 0) ? 8'($urandom_range(0, vlmax - 1)) : 8'd0;
        in_x   = {$urandom, $urandom};
        if ($urandom_range(0, 1) == 0) in_x = 64'(longint'($urandom_range(0, 32)) - 16);
        in_sx  = $urandom_range(0, 2) == 0;
        in_vm  = $urandom_range(0, 2) != 0;
        if (in_op == ADC || in_op == SBC) in_vm = 0;
        in_mad = in_op[4] && in_op != MUL && $urandom_range(0, 1) == 0;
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
        if ($urandom_range(0, 19) == 0) begin                                 // vmv.x.s
            in_op = MERGE; in_xs = 1; in_sx = 0; in_vm = 1; in_mad = 0; in_vs2 = 5'($urandom_range(0, 7)); n_xs++;
        end
        in_mem = 0; in_st = 0;
        if ($urandom_range(0, 99) < mempc) begin                              // a load, a store
            in_mem = 1; in_st = $urandom_range(0, 1) == 0; in_xs = 0; in_mad = 0; in_sx = 1;
            in_vd = reg_(l); if (!in_st && !in_vm && in_vd == 5'd0) in_vd = 5'(l);
            n_mem++;
        end
        if (in_op[5] && !in_mem) n_cmp++;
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
    task automatic set(logic [5:0] op, int sew, int vl, int vd, int vs1, int vs2, logic vm = 1);
        in_op = op; in_sew = 2'(sew); in_vl = 9'(vl); in_vst = 0; in_vd = 5'(vd); in_vs1 = 5'(vs1); in_vs2 = 5'(vs2); in_vm = vm;
        in_sx = 0; in_mad = 0; in_xs = 0; in_mem = 0; in_st = 0;
    endtask
    task automatic seq(string nm, logic [5:0] a, logic [5:0] b, int sew, int vl, int kind, int want, int tail);
        int t, x;
        drain(); @(negedge clk);
        t = cyc;
        for (int i = 0; i < 32; i++) begin
            case (kind)
                0: set(i % 2 ? b : a, sew, vl, 8 + (i + 1) % 8, 8 + i % 8, 8 + i % 8);          // each uses the one before
                1: set(i % 2 ? b : a, sew, vl, 8 + i % 8, 16, 17);                              // independent
                2: set(a, sew, vl, 8, 16, 17);                                                  // accumulates in v8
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
        $display("%0d instructions (compares %0d, masked %0d, vmv.x.s %0d, loads and stores %0d), %0d cycles", n_ins, n_cmp, n_msk, n_xs, n_mem, cyc);
        if (n_err == 0) begin
            $display("cycles, NL = %0d:", NL);
            seq("vadd -> vadd, vl 32 bytes (LMUL 1)",  ADD, ADD, 2, 8,  0, NL == 2 ? 64 : -1, 12);
            seq("vadd -> vadd, vl 16 bytes",           ADD, ADD, 2, 4,  0, NL == 2 ? 63 : -1, 12);
            seq("vadd, independent, vl 32 bytes",      ADD, ADD, 2, 8,  1, NL == 2 ? 64 : -1, 12);
            seq("vadd, independent, vl 16 bytes",      ADD, ADD, 2, 4,  1, NL == 2 ? 32 : -1, 12);
            seq("vmul -> vadd -> vmul, vl 32 bytes",   MUL, ADD, 2, 8,  0, NL == 2 ? 127 : -1, 12);
            seq("vmul, vadd, independent, vl 32 bytes",MUL, ADD, 2, 8,  1, NL == 2 ? 96 : -1, 12);
            seq("vmacc into one register, 32 bytes",   MACC, MACC, 2, 8,  2, NL == 2 ? 64 : -1, 12);
            seq("vmacc into one register, 16 bytes",   MACC, MACC, 2, 4,  2, NL == 2 ? 32 : -1, 12);
            seq("vmslt v0, vadd masked, vl 32 bytes",  CLT, ADD, 2, 8,  3, NL == 2 ? 160 : -1, 12);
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
    initial begin #400000000 $display("ERROR the unit hangs"); $fatal(1); end
endmodule
