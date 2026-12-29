`timescale 1ns/1ps
//---------------------------------------------------------------------------
// tb_M4_EXU : random test of M4_EXU (register file, bypass, ALUs)
//
// The bench plays the scheduler and the renamer: every cycle it issues up to
// NA ALU µops (operations of M4_ALU, branches on ports 0 .. NBR-1), the three
// memory reads, load results (announced a cycle ahead) and results from
// outside on ALU 0's write (x0, in cycles when ALU 0's µop writes nothing).
// A source is a register whose value is ready for the µop's EX (back to back
// from an ALU, from the load register in its cycle); a destination is a
// register of the port's bank (tag = {bank, 6 bits}) nobody has read or written for a few cycles (renaming);
// after the reset x1 .. x31's registers read as 0. Jumps
// (rf_jmp, any port) write rf_link and give a + b in br_s at EX + 1. The
// reference computes every result when the µop is issued; checked: r_ex (tag
// and data), the memory operands in EX, the branch decisions, the jumps' sums.
//---------------------------------------------------------------------------
module tb_M4_EXU;
    localparam int NREG = 256, TAGW = 8, NA = 3, NBR = 2, NM = 3;
    localparam int NCYC = 200000;

    logic clk = 0, rst_n = 0;
    always #5 clk = ~clk;

    logic [NA-1:0]   rf_v, rf_word, rf_uw, rf_wr, rf_br;
    logic [NA-1:0][5:0]      rf_op;
    logic [NA-1:0][1:0]      rf_shift;
    logic [NA-1:0][TAGW-1:0] rf_dst;
    logic [NA-1:0][2:0]      rf_brop;
    logic [NA-1:0][1:0]      rf_use;
    logic [NA-1:0][1:0][TAGW-1:0] rf_src;
    logic [NA-1:0][1:0][63:0] rf_const;
    logic [NM-1:0]   rf_muse;
    logic [NM-1:0][TAGW-1:0] rf_msrc;
    logic [NM-1:0][63:0]     rf_mconst;
    logic            ld_nv, ld_v, x0_nv;
    logic [TAGW-1:0] ld_nt, ld_t, x0_nt;
    logic [63:0]     ld_d, x0_d;
    logic [NM-1:0][63:0]     mop;
    logic [1:0][63:0]        x0_op;              // (ALU 0's operands, as its results check them)
    logic [NA-1:0]   r_v, br_v, br_take, rf_jmp;
    logic [NA-1:0][63:0]     rf_link, br_s;
    logic [NA-1:0][TAGW-1:0] r_t;
    logic [NA-1:0][63:0]     r_d;

    M4_EXU #(.TAGW(TAGW), .NA(NA), .NBR(NBR), .NM(NM)) dut (.*);

    // operations (mmRISC-3's OOO_ALU encoding)
    localparam logic [5:0] ADD = 0, SUB = 1, SLL = 2, SLT = 3, SLTU = 4, XOR_ = 5, SRL = 6, SRA = 7,
                           OR_ = 8, AND_ = 9, ANDN = 10, ORN = 11, XNOR_ = 12, SEXTB = 22, SEXTH = 23,
                           ZEXTH = 24, CZEQZ = 27, CZNEZ = 28, BEXT = 32;
    logic [5:0] ops [19] = '{ADD, SUB, SLL, SLT, SLTU, XOR_, SRL, SRA, OR_, AND_, ANDN, ORN, XNOR_,
                             SEXTB, SEXTH, ZEXTH, CZEQZ, CZNEZ, BEXT};

    function automatic logic [63:0] sx32(logic [31:0] x); return {{32{x[31]}}, x}; endfunction

    function automatic logic [63:0] ref_alu(logic [5:0] op, logic word, logic uw, logic [1:0] sh,
                                            logic [63:0] a, logic [63:0] b);
        logic [63:0] as, r;
        logic [5:0]  n;
        n = word ? {1'b0, b[4:0]} : b[5:0];
        case (op)
            ADD:   begin as = (uw ? {32'd0, a[31:0]} : a) << sh; r = as + b; if (word) r = sx32(r[31:0]); end
            SUB:   begin r = a - b; if (word) r = sx32(r[31:0]); end
            SLL:   r = word ? sx32(a[31:0] << n) : a << n;
            SRL:   r = word ? sx32(a[31:0] >> n) : a >> n;
            SRA:   begin
                       logic signed [63:0] sa;
                       logic signed [31:0] sw;
                       sa = a; sw = a[31:0];
                       sa = sa >>> n; sw = sw >>> n;
                       r = word ? sx32(sw) : sa;
                   end
            SLT:   r = {63'd0, $signed(a) < $signed(b)};
            SLTU:  r = {63'd0, a < b};
            XOR_:  r = a ^ b;
            OR_:   r = a | b;
            AND_:  r = a & b;
            ANDN:  r = a & ~b;
            ORN:   r = a | ~b;
            XNOR_: r = ~(a ^ b);
            SEXTB: r = {{56{a[7]}}, a[7:0]};
            SEXTH: r = {{48{a[15]}}, a[15:0]};
            ZEXTH: r = {48'd0, a[15:0]};
            CZEQZ: r = (b == 0) ? 64'd0 : a;
            CZNEZ: r = (b != 0) ? 64'd0 : a;
            BEXT:  r = {63'd0, a[n]};
            default: r = 'x;
        endcase
        return r;
    endfunction

    function automatic logic ref_br(logic [2:0] f, logic [63:0] a, logic [63:0] b);
        case (f)
            3'b000: return a == b;
            3'b001: return a != b;
            3'b100: return $signed(a) < $signed(b);
            3'b101: return $signed(a) >= $signed(b);
            3'b110: return a < b;
            3'b111: return a >= b;
            default: return 1'b0;
        endcase
    endfunction

    // the reference: a register's value, the first EX cycle that can use it,
    // the last cycle anybody named it
    logic [63:0] val   [NREG];
    longint      avail [NREG];
    longint      last  [NREG];

    // expectations, by the cycle they are checked in
    typedef struct { logic v; logic [TAGW-1:0] t; logic [63:0] d; } res_t;
    res_t   e_r  [longint][NA];
    logic   e_bv [longint][NA];
    logic   e_bt [longint][NA];
    logic   e_jv [longint][NA];
    logic [63:0] e_js [longint][NA];
    logic [63:0] e_m [longint][NM];
    logic        e_mu[longint][NM];
    int          e_ms[longint][NM];
    string       e_os[longint][NA];
    longint      e_ma[longint][NM];
    // load / x0 data to drive a cycle after the announcement
    logic        ld_pend, x0_pend;
    logic [TAGW-1:0] ld_pt;
    logic [63:0] ld_pd, x0_pd;

    longint cyc = 0;
    int errors = 0, n_alu = 0, n_br = 0, n_jmp = 0, n_ld = 0, n_x0 = 0, n_byp = 0;
    bit used [NREG];

    // (a mark of the registers named in this cycle; plain loops, as the
    // bench's arrays are read in place)
    int cand [NREG];
    int ncand;
    function int pick_src(longint ex);
        ncand = 0;
        for (int i = 1; i < NREG; i++) if (avail[i] <= ex) begin cand[ncand] = i; ncand++; end
        if (ncand == 0) return -1;
        return cand[$urandom_range(0, ncand - 1)];
    endfunction
    function int pick_dst(longint now, int bank);       // bank 0: the load's, 1 + p: ALU p's
        ncand = 0;
        for (int i = 64 * bank + (bank == 0); i < 64 * bank + (bank == 0 ? 64 : 32); i++) if (!used[i] && now - last[i] > 4) begin cand[ncand] = i; ncand++; end
        if (ncand == 0) return -1;
        return cand[$urandom_range(0, ncand - 1)];
    endfunction
    function automatic logic [63:0] rnd64();
        case ($urandom_range(0, 5))
            0: return 64'd0;
            1: return ~64'd0;
            2: return {$urandom, $urandom} & 64'hFFFF;
            3: return {32'hFFFF_FFFF, $urandom};
            4: return {$urandom, 32'd0} | 64'h8000_0000;
            default: return {$urandom, $urandom};
        endcase
    endfunction

    initial begin
        for (int i = 0; i < NREG; i++) begin avail[i] = 64'h7FFF_FFFF_FFFF_FFFF; last[i] = -100; end
        for (int a = 0; a < 31; a++) begin avail[64 * (a % 3 + 1) + a / 3] = 0; val[64 * (a % 3 + 1) + a / 3] = 0; end
        for (longint c = 0; c < 2; c++) begin           // (the entries of the first two cycles: random otherwise)
            for (int p = 0; p < NA; p++) begin e_r[c][p].v = 0; e_bv[c][p] = 0; e_jv[c][p] = 0; end
            for (int m = 0; m < NM; m++) begin e_mu[c][m] = 0; e_m[c][m] = 0; end
        end
        rf_v = '0; rf_muse = '0; ld_nv = 0; ld_v = 0; x0_nv = 0; ld_pend = 0; x0_pend = 0;
        rf_op = '0; rf_shift = '0; rf_dst = '0; rf_brop = '0; rf_use = '0; rf_src = '0; rf_const = '0;
        rf_word = 0; rf_uw = 0; rf_wr = 0; rf_br = 0;
        rf_msrc = '0; rf_mconst = '0;
        ld_nt = 0; ld_t = 0; ld_d = 0; x0_nt = 0; x0_d = 0;
        repeat (3) @(posedge clk);
        rst_n = 1;
        repeat (40) @(posedge clk);          // (the register file written: M4_EXU's ini)

        for (cyc = 0; cyc < NCYC; cyc++) begin
            @(posedge clk); #1;
            foreach (used[i]) used[i] = 0;
            // ---- the data of what was announced in the last cycle
            ld_v = ld_pend; ld_t = ld_pt; ld_d = ld_pend ? ld_pd : {$urandom, $urandom};
            x0_d = x0_pend ? x0_pd : {$urandom, $urandom};
            ld_pend = 0; x0_pend = 0;

            for (int p = 0; p < NA; p++) begin
                e_r[cyc + 2][p].v = 0; e_r[cyc + 2][p].t = 0; e_r[cyc + 2][p].d = 0;
                e_bv[cyc + 2][p] = 0; e_bt[cyc + 2][p] = 0; e_jv[cyc + 2][p] = 0;
            end
            // a load result, announced now, in the load register in cyc + 1 (first:
            // a µop of this cycle may take it in its EX by the bypass)
            ld_nv = 0; ld_nt = $urandom;
            if ($urandom_range(0, 1) == 0 || cyc < 30) begin
                int d;
                d = pick_dst(cyc, 0);
                if (d >= 0) begin
                    ld_nv = 1; ld_nt = TAGW'(d); used[d] = 1; last[d] = cyc;
                    ld_pend = 1; ld_pt = TAGW'(d); ld_pd = rnd64();
                    val[d] = ld_pd; avail[d] = cyc + 1;
                    n_ld++;
                end
            end

            // ---- ALU µops (RF in cyc, EX in cyc + 1)
            for (int p = 0; p < NA; p++) begin
                int kind, s [2];
                logic [63:0] a, b;
                logic [5:0]  op;
                rf_v[p] = 0; rf_wr[p] = 0; rf_br[p] = 0; rf_word[p] = 0; rf_uw[p] = 0; rf_shift[p] = 0;
                rf_jmp[p] = 0; rf_link[p] = rnd64();
                rf_use[p] = 0; rf_op[p] = $urandom; rf_dst[p] = $urandom;
                rf_const[p][0] = rnd64(); rf_const[p][1] = rnd64();
                rf_src[p][0] = $urandom; rf_src[p][1] = $urandom;
                kind = $urandom_range(0, 9);           // 0: none, 1: branch, 9: a jump, else an operation
                if (cyc < 30) kind = 0;
                if (kind == 0) continue;
                if (kind == 1 && p >= NBR) kind = 2;
                rf_v[p] = 1;
                op = ops[$urandom_range(0, 18)];          // (a branch: any; c_inv from rf_br)
                rf_op[p] = op;
                if (kind == 1) begin rf_br[p] = 1; rf_brop[p] = 3'($urandom_range(0, 7)); end
                if (kind == 9) begin rf_jmp[p] = 1; op = ADD; rf_op[p] = ADD; end
                if (op == ADD || op == SUB) rf_word[p] = ($urandom_range(0, 3) == 0) && kind != 1;
                if (op == SLL || op == SRL || op == SRA) rf_word[p] = $urandom_range(0, 1);
                if (op == ADD && !rf_word[p]) begin
                    rf_uw[p] = ($urandom_range(0, 3) == 0);
                    rf_shift[p] = ($urandom_range(0, 1) == 0) ? 2'd0 : 2'($urandom_range(1, 3));
                end
                if (kind == 1 || kind == 9) begin rf_word[p] = 0; rf_uw[p] = 0; rf_shift[p] = 0; end   // (a branch compares a, b; a jump adds them)
                for (int k = 0; k < 2; k++) begin
                    s[k] = -1;
                    if (k == 1 && (op == SLL || op == SRL || op == SRA || op == BEXT)) begin
                        rf_const[p][1] = {$urandom, 26'd0, 6'($urandom_range(0, 63))};
                        continue;
                    end
                    if ($urandom_range(0, 9) < 8) s[k] = pick_src(cyc + 1);
                    if (s[k] >= 0) begin
                        rf_use[p][k] = 1; rf_src[p][k] = TAGW'(s[k]); used[s[k]] = 1; last[s[k]] = cyc;
                        if (avail[s[k]] == cyc + 1) n_byp++;
                    end
                end
                a = rf_use[p][0] ? val[s[0]] : rf_const[p][0];
                b = rf_use[p][1] ? val[s[1]] : rf_const[p][1];
                if (kind == 1) begin
                    e_bv[cyc + 2][p] = 1; e_bt[cyc + 2][p] = ref_br(rf_brop[p], a, b); n_br++;
                end else if (kind == 9) begin
                    e_js[cyc + 2][p] = a + b; e_jv[cyc + 2][p] = 1; n_jmp++;
                    if ($urandom_range(0, 3) != 0) begin               // (a jump to x0 writes nothing)
                        rf_wr[p] = 1;
                        e_r[cyc + 2][p].d = rf_link[p];
                        e_os[cyc + 2][p] = $sformatf("jump link %h a %h b %h", rf_link[p], a, b);
                    end
                end else begin
                    rf_wr[p] = 1; n_alu++;
                    // (the destination is chosen below, after every source of the cycle)
                    e_r[cyc + 2][p].d = ref_alu(op, rf_word[p], rf_uw[p], rf_shift[p], a, b);
                    e_os[cyc + 2][p] = $sformatf("op %0d w %b uw %b sh %0d a %h b %h", op, rf_word[p], rf_uw[p], rf_shift[p], a, b);
                end
            end
            // memory reads
            for (int m = 0; m < NM; m++) begin
                int s;
                rf_muse[m] = 0; rf_mconst[m] = rnd64(); rf_msrc[m] = $urandom;
                s = ($urandom_range(0, 3) != 0 && cyc >= 30) ? pick_src(cyc + 1) : -1;
                if (s >= 0) begin rf_muse[m] = 1; rf_msrc[m] = TAGW'(s); used[s] = 1; last[s] = cyc; end
                e_mu[cyc + 1][m] = 1; e_ms[cyc + 1][m] = s; e_ma[cyc + 1][m] = (s >= 0) ? avail[s] : -1;
                e_m[cyc + 1][m] = rf_muse[m] ? val[s] : rf_mconst[m];
            end
            // destinations
            for (int p = 0; p < NA; p++) begin
                if (rf_wr[p]) begin
                    int d;
                    d = pick_dst(cyc, p + 1);
                    if (d < 0) begin rf_wr[p] = 0; e_r[cyc + 2][p].v = 0; continue; end
                    rf_dst[p] = TAGW'(d); used[d] = 1; last[d] = cyc;
                    val[d] = e_r[cyc + 2][p].d; avail[d] = cyc + 2;
                    e_r[cyc + 2][p].v = 1; e_r[cyc + 2][p].t = TAGW'(d);
                end
            end
            // a result from outside on ALU 0's write (its data in cyc + 1, with ALU 0's EX)
            x0_nv = 0; x0_nt = $urandom;
            if (!(rf_v[0] && rf_wr[0]) && $urandom_range(0, 3) == 0) begin
                int d;
                d = pick_dst(cyc, 1);
                if (d >= 0) begin
                    x0_nv = 1; x0_nt = TAGW'(d); used[d] = 1; last[d] = cyc;
                    x0_pend = 1; x0_pd = rnd64();
                    val[d] = x0_pd; avail[d] = cyc + 2;
                    e_r[cyc + 2][0].v = 1; e_r[cyc + 2][0].t = TAGW'(d); e_r[cyc + 2][0].d = x0_pd;
                    n_x0++;
                end
            end
            // ---- checks of this cycle (after the inputs, as mop sees ld_d)
            #1;
            for (int p = 0; p < NA; p++) begin
                logic ev;
                ev = e_r.exists(cyc) ? e_r[cyc][p].v : 1'b0;
                if (r_v[p] !== ev || (ev && (r_t[p] !== e_r[cyc][p].t || r_d[p] !== e_r[cyc][p].d))) begin
                    errors++;
                    if (errors <= 10)
                        $display("ERROR %0d: port %0d r_v %b r_t %0d r_d %h, expected %b %0d %h %s", cyc, p,
                                 r_v[p], r_t[p], r_d[p], ev, ev ? e_r[cyc][p].t : 0, ev ? e_r[cyc][p].d : 0, e_os.exists(cyc) ? e_os[cyc][p] : "");
                end
                if (e_jv.exists(cyc) && e_jv[cyc][p] && br_s[p] !== e_js[cyc][p]) begin
                    errors++;
                    if (errors <= 10) $display("ERROR %0d: port %0d jump sum %h, expected %h", cyc, p, br_s[p], e_js[cyc][p]);
                end
                ev = e_bv.exists(cyc) ? e_bv[cyc][p] : 1'b0;
                if (br_v[p] !== ev || (ev && br_take[p] !== e_bt[cyc][p])) begin
                    errors++;
                    if (errors <= 10) $display("ERROR %0d: port %0d branch %b %b, expected %b %b", cyc, p,
                                               br_v[p], br_take[p], ev, ev ? e_bt[cyc][p] : 0);
                end
            end
            if (e_mu.exists(cyc))
                for (int m = 0; m < NM; m++)
                    if (mop[m] !== e_m[cyc][m]) begin
                        errors++;
                        if (errors <= 10) $display("ERROR %0d: mop %0d %h, expected %h (src %0d avail %0d)", cyc, m, mop[m], e_m[cyc][m], e_ms[cyc][m], e_ma[cyc][m]);
                    end
            e_r.delete(cyc); e_jv.delete(cyc); e_js.delete(cyc); e_bv.delete(cyc); e_bt.delete(cyc); e_m.delete(cyc); e_mu.delete(cyc);
        end
        $display("cycles %0d  ALU %0d  branches %0d  jumps %0d  loads %0d  x0 %0d  back-to-back sources %0d",
                 NCYC, n_alu, n_br, n_jmp, n_ld, n_x0, n_byp);
        if (errors == 0) $display("PASS");
        else             $display("FAIL: %0d errors", errors);
        if (errors != 0) $fatal(1);          // (the exit code: the bug injection reads it)
        $finish;
    end
endmodule

