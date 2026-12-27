`timescale 1ns/1ps
//---------------------------------------------------------------------------
// tb_M4_VLANE : random test of M4_VLANE (Plan/P0_J.md 2.13)
//
// The bench plays the sequencer: a µop now and then (ALU and multiplier, SEW
// 8 .. 64, .vv and .vx, random enables), mostly on 8 registers so that the
// hazards come often. A model runs each µop when the lane takes it, element
// by element on its own copy of the registers, and keeps the write it
// expects; each write of the lane must be the oldest expected one to its
// register, with its data. At the end every expected write must have come.
//---------------------------------------------------------------------------
module tb_M4_VLANE;
    localparam int NCYC = 200000;

    logic clk = 0, rst_n = 0;
    always #5 clk = ~clk;

    logic        in_v, in_sx, in_rdy, w_v;
    logic [4:0]  in_op, in_vd, in_vs1, in_vs2, w_vd;
    logic [1:0]  in_sew;
    logic [63:0] in_x, w_d;
    logic [7:0]  in_en;

    M4_VLANE dut (.*);

    localparam logic [4:0] ADD = 5'd0, SUB = 5'd1, RSUB = 5'd2, AND = 5'd3, OR = 5'd4, XOR = 5'd5,
                           MINU = 5'd6, MIN = 5'd7, MAXU = 5'd8, MAX = 5'd9,
                           SLL = 5'd10, SRL = 5'd11, SRA = 5'd12, MV = 5'd13,
                           MUL = 5'd16, MACC = 5'd17, NMSAC = 5'd18, QDOT = 5'd19, QDOTU = 5'd20;

    logic [63:0] M [32];
    // the expected writes, oldest first
    logic [4:0]  ex_vd [$];
    logic [63:0] ex_d [$];
    int n_uop = 0, n_wr = 0, n_err = 0, n_stall = 0, n_mul = 0, n_q = 0;
    int cyc = 0;

    function automatic void err(string s);
        n_err++;
        if (n_err <= 10) $display("ERROR cyc %0d: %s", cyc, s);
    endfunction

    // element e of SEW n bits
    function automatic longint unsigned el(logic [63:0] v, int n, int e);
        return (n == 64) ? v : (v >> (n * e)) & ((64'd1 << n) - 1);
    endfunction
    function automatic longint sx(longint unsigned v, int n);
        return (n == 64) ? longint'(v) : longint'(v << (64 - n)) >>> (64 - n);
    endfunction

    function automatic logic [63:0] model(logic [4:0] op, logic [1:0] sew, logic [63:0] a, logic [63:0] b, logic [63:0] c, logic [7:0] en);
        logic [63:0] r = '0;
        int n = (op == QDOT || op == QDOTU) ? 32 : 8 << sew;
        longint unsigned msk = (n == 64) ? '1 : (64'd1 << n) - 1;
        for (int e = 0; e < 64 / n; e++) begin
            longint unsigned ae = el(a, n, e), be = el(b, n, e), ce = el(c, n, e), v;
            int s = int'(ae % n);
            case (op)
                ADD:   v = be + ae;
                SUB:   v = be - ae;
                RSUB:  v = ae - be;
                AND:   v = be & ae;
                OR:    v = be | ae;
                XOR:   v = be ^ ae;
                MINU:  v = (be < ae) ? be : ae;
                MAXU:  v = (be < ae) ? ae : be;
                MIN:   v = (sx(be, n) < sx(ae, n)) ? be : ae;
                MAX:   v = (sx(be, n) < sx(ae, n)) ? ae : be;
                SLL:   v = be << s;
                SRL:   v = be >> s;
                SRA:   v = longint'(sx(be, n) >>> s);
                MV:    v = ae;
                MUL:   v = be * ae;
                MACC:  v = ce + be * ae;
                NMSAC: v = ce - be * ae;
                QDOT, QDOTU: begin
                    v = ce;
                    for (int k = 0; k < 4; k++) begin
                        longint p, q;
                        p = longint'(el(b, 8, 4 * e + k)); q = longint'(el(a, 8, 4 * e + k));
                        if (op == QDOT) begin p = sx(p, 8); q = sx(q, 8); end
                        v += p * q;
                    end
                end
                default: v = 0;
            endcase
            if (!en[e]) v = ce;
            v &= msk;
            r |= (n == 64) ? v : v << (n * e);
        end
        return r;
    endfunction

    task automatic issue();
        logic [4:0] ops [19] = '{ADD, SUB, RSUB, AND, OR, XOR, MINU, MIN, MAXU, MAX, SLL, SRL, SRA, MV, MUL, MACC, NMSAC, QDOT, QDOTU};
        logic [4:0] op;
        logic [1:0] sew;
        logic [63:0] x, a;
        int n, r;
        r = $urandom_range(0, 99);
        op = (r < 10) ? MV : ops[$urandom_range(0, 18)];
        sew = 2'($urandom);
        if (op[4] && sew == 2'd3) sew = 2'($urandom_range(0, 2));     // no SEW 64 in the multiplier
        n = 8 << sew;
        // the scalar, replicated to SEW
        x = {$urandom, $urandom};
        if ($urandom_range(0, 3) == 0) x = 64'($urandom_range(0, 9));
        if (n < 64) begin
            logic [63:0] y = '0;
            for (int e = 0; e < 64 / n; e++) y |= (x & ((64'd1 << n) - 1)) << (n * e);
            x = y;
        end
        in_v = 1; in_op = op; in_sew = sew; in_x = x;
        in_sx = (op == MV) ? ($urandom_range(0, 1) == 0) : ($urandom_range(0, 3) == 0);
        in_vd  = 5'(($urandom_range(0, 9) == 0) ? $urandom_range(0, 31) : $urandom_range(0, 7));
        in_vs1 = 5'(($urandom_range(0, 9) == 0) ? $urandom_range(0, 31) : $urandom_range(0, 7));
        in_vs2 = 5'(($urandom_range(0, 9) == 0) ? $urandom_range(0, 31) : $urandom_range(0, 7));
        in_en  = ($urandom_range(0, 2) == 0) ? 8'($urandom) : 8'hFF;
        // the model runs it now (taken at this edge)
        a = in_sx ? in_x : M[in_vs1];
        ex_vd.push_back(in_vd);
        ex_d.push_back(model(op, sew, a, M[in_vs2], M[in_vd], in_en));
        M[in_vd] = ex_d[$];
        n_uop++;
        if (op[4]) n_mul++;
        if (op == QDOT || op == QDOTU) n_q++;
    endtask

    task automatic check_w();
        int i;
        for (i = 0; i < ex_vd.size(); i++) if (ex_vd[i] == w_vd) break;
        if (i == ex_vd.size()) begin err($sformatf("write to v%0d not expected", w_vd)); return; end
        if (w_d !== ex_d[i]) err($sformatf("v%0d = %h, expected %h", w_vd, w_d, ex_d[i]));
        ex_vd.delete(i); ex_d.delete(i);
        n_wr++;
    endtask

    initial begin
        for (int i = 0; i < 32; i++) M[i] = '0;
        in_v = 0; in_op = '0; in_sew = '0; in_vd = '0; in_vs1 = '0; in_vs2 = '0; in_sx = 0; in_x = '0; in_en = '0;
        #22 rst_n = 1;
        for (cyc = 0; cyc < NCYC + 50; cyc++) begin
            @(negedge clk);
            if (w_v) check_w();
            if (!in_rdy) n_stall++;
            in_v = 0;
            if (in_rdy && cyc < NCYC && $urandom_range(0, 99) < ((cyc / 5000) % 2 ? 95 : 60)) issue();
        end
        if (ex_vd.size() != 0) err($sformatf("%0d writes never came", ex_vd.size()));
        $display("uops %0d (multiplier %0d, vqdot %0d), writes %0d, cycles held in R %0d", n_uop, n_mul, n_q, n_wr, n_stall);
        if (n_uop < NCYC / 3) err("too few µops");
        if (n_err == 0) $display("PASS"); else $display("FAIL: %0d errors", n_err);
        if (n_err != 0) $fatal(1);          // (the exit code: the bug injection reads it)
        $finish;
    end
endmodule
