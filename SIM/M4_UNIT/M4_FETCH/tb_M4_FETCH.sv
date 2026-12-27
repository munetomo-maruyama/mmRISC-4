`timescale 1ns/1ps
//---------------------------------------------------------------------------
// tb_M4_FETCH : random test of M4_FETCH (Plan/P0_J.md 2.12)
//
// A program of 64 KB is made at random (16- and 32-bit instructions; branches,
// jal, calls, returns and indirect jumps aimed at instructions of the
// program), outside it the memory reads c.nop. The bench plays the back end
// (redirects to an instruction with a random history and RAS top, the fetch
// queue's room at random), the refills (the ITLB, then the I$ line: its tag
// invalidated, the 4 rows written, the tag written) and the tables' writes
// (TAGE and the BTB, half of them aimed at blocks and jumps just seen, so
// that they hit), and invalidates I$ lines and ITLB entries now and then.
//
// Every block that comes out is checked against a model that walks the
// block's instructions one by one with byte addresses:
//   - the block is the one the model expects (the last one's next, or the
//     redirect's pc), its data the memory's
//   - its history is the model's: a bit of every block before it
//   - where instructions start, the half from the last block, the last
//     parcel, taken and the next pc as the model decides with TAGE and the
//     BTB as they were when the block read them (the writes of the last
//     cycles undone) and with its own RAS
//   - an override only when the uBTB's prediction was wrong
//---------------------------------------------------------------------------
module tb_M4_FETCH;
    localparam int VA = 39, HL = 80;
    localparam int TL [4] = '{0, 10, 30, 80};  // the history bits of TAGE's tables
    localparam int NCYC = 200000;
    localparam longint BASE = 64'h3A_5600_0000;
    localparam int IMG = 65536;                // bytes
    localparam int NP = IMG / 2;

    logic clk = 0, rst_n = 0;
    always #5 clk = ~clk;

    logic               be_redirect;
    logic [VA-1:1]      be_pc;
    logic [HL-1:0]      be_hist;
    logic [3:0]         be_ras_ptr;
    logic [VA-1:1]      be_ras_top;
    logic               fq_ok;
    logic               out_v, out_hin, out_taken, out_ovr;
    logic [VA-1:1]      out_pc, out_next;
    logic [127:0]       out_data;
    logic [7:0]         out_st;
    logic [2:0]         out_end;
    logic [HL-1:0]      out_hist;
    /* verilator lint_off UNUSEDSIGNAL */
    logic [3:0]         out_rptr;
    logic [VA-1:1]      out_rtop, out_rsec;
    /* verilator lint_on UNUSEDSIGNAL */
    logic               miss_v, miss_tlb, miss_done;
    logic [VA-1:1]      miss_pc;
    logic [3:0]         tw_v;  logic [3:0][9:0] tw_idx;  logic [3:0][33:0] tw_d;   // (whole vectors written)
    logic               bw_v;  logic [8:0] bw_idx; logic [51:0] bw_d;
    logic               rf_v;  logic [1:0] rf_way; logic [7+M4_PKG::IXB:0] rf_addr; logic [127:0] rf_d;
    logic               rt_all = 1'b0;
    logic               rt_v;  logic [1:0] rt_way; logic [5+M4_PKG::IXB:0] rt_idx;  logic [28:0] rt_d;
    logic               tl_v;  logic [4:0] tl_idx; logic [62:0] tl_d;
    // (P1 S3.2) translated, as S mode's; each ITLB entry with a permission
    logic               tr = 1'b1, um = 1'b0, tl_fl = 1'b0, dbg = 1'b0;
    logic [1:0]         out_flt;
    logic [27:0]        miss_ppn;

    M4_FETCH #(.HL(HL), .RESET_PC(38'(BASE >> 1))) dut (.*);

    //-----------------------------------------------------------------------
    // the program
    //-----------------------------------------------------------------------
    logic [15:0] img [NP];
    bit          isst [NP];
    int          starts [$];
    int          sidx [NP];                   // the index in starts of a start

    function automatic logic [15:0] par_at(longint a);   // a: byte address
        longint o = a - BASE;
        if (o >= 0 && o < IMG) return img[o / 2];
        return 16'h0001;                      // c.nop
    endfunction

    // a start within +-range bytes of byte offset o (the program's)
    function automatic int pick_tgt(int o, int range);
        int i0 = sidx[o / 2], k, t, n;
        n = starts.size();
        for (int tries = 0; tries < 50; tries++) begin
            k = $urandom_range(0, 2 * (range / 3)) - range / 3;
            t = i0 + k;
            if (t < 0) t = 0;
            if (t >= n) t = n - 1;
            if ((starts[t] - o) < range && (o - starts[t]) <= range) return starts[t];
        end
        return o;
    endfunction

    function automatic logic [4:0] lnk();      // a link register: ra or t0
        return ($urandom_range(0, 3) == 0) ? 5'd5 : 5'd1;
    endfunction
    function automatic logic [4:0] rnd_reg();
        int r;
        do r = $urandom_range(0, 31); while (r == 1 || r == 5);
        return 5'(r);
    endfunction

    task automatic make_program();
        int o = 0, sz [NP];
        // the sizes
        while (o < IMG - 4) begin
            isst[o / 2] = 1; sidx[o / 2] = starts.size(); starts.push_back(o);
            sz[o / 2] = ($urandom_range(0, 1) == 0) ? 2 : 4;
            o += sz[o / 2];
        end
        isst[o / 2] = 1; sidx[o / 2] = starts.size(); starts.push_back(o); sz[o / 2] = 4;   // the last: jal x0, back to the start
        for (int p = 0; p < NP; p++) if (!isst[p]) sidx[p] = (p > 0) ? sidx[p - 1] : 0;
        // the instructions
        foreach (starts[n]) begin
            int s = starts[n], r = $urandom_range(0, 99), t;
            logic [31:0] i;
            logic [15:0] c;
            longint d;
            if (n == starts.size() - 1) begin
                d = -longint'(s);
                i = {d[20], d[10:1], d[11], d[19:12], 5'd0, 7'b1101111};
                img[s / 2] = i[15:0]; img[s / 2 + 1] = i[31:16];
            end else if (sz[s / 2] == 2) begin
                if (r < 66) c = {3'b000, 11'($urandom), 2'b01};                   // c.addi
                else if (r < 84) begin                                               // c.beqz / c.bnez
                    t = pick_tgt(s, 254); d = t - s;
                    c = {2'b11, 1'($urandom), d[8], d[4:3], 3'($urandom), d[7:6], d[2:1], d[5], 2'b01};
                end else if (r < 92) begin                                           // c.j
                    t = pick_tgt(s, 2046); d = t - s;
                    c = {3'b101, d[11], d[4], d[9:8], d[10], d[6], d[7], d[3:1], d[5], 2'b01};
                end else if (r < 95) c = {4'b1000, lnk(), 5'd0, 2'b10};              // ret (c.jr ra / t0)
                else if (r < 97) c = {4'b1001, rnd_reg() | 5'd2, 5'd0, 2'b10};       // c.jalr: a call
                else c = {4'b1000, rnd_reg() | 5'd2, 5'd0, 2'b10};                   // c.jr
                img[s / 2] = c;
            end else begin
                if (r < 66) i = {17'($urandom), 3'b000, 5'($urandom), 7'b0010011};   // addi
                else if (r < 84) begin                                               // a branch
                    t = pick_tgt(s, 4094); d = t - s;
                    i = {d[12], d[10:5], 5'($urandom), 5'($urandom), 3'($urandom % 2), d[4:1], d[11], 7'b1100011};
                end else if (r < 90) begin                                           // jal x0
                    t = pick_tgt(s, 65536); d = t - s;
                    i = {d[20], d[10:1], d[11], d[19:12], 5'd0, 7'b1101111};
                end else if (r < 94) begin                                           // jal ra: a call
                    t = pick_tgt(s, 65536); d = t - s;
                    i = {d[20], d[10:1], d[11], d[19:12], lnk(), 7'b1101111};
                end else if (r < 96) i = {12'd0, lnk(), 3'b000, 5'd0, 7'b1100111};   // ret
                else if (r < 98) i = {12'($urandom), rnd_reg(), 3'b000, lnk(), 7'b1100111};  // jalr ra / t0: a call
                else i = {12'($urandom), rnd_reg(), 3'b000, 5'd0, 7'b1100111};       // jalr x0
                img[s / 2] = i[15:0]; img[s / 2 + 1] = i[31:16];
            end
        end
    endtask

    //-----------------------------------------------------------------------
    // the tables (as written), and the log of the last writes
    //-----------------------------------------------------------------------
    logic [33:0] T [4][1024];
    logic [51:0] B [512];
    localparam int LN = 64;
    int          lg_cyc [LN], lg_tbl [LN], lg_idx [LN];   // lg_tbl: 0..3 TAGE, 4 BTB
    logic [51:0] lg_old [LN];
    int          lg_n = 0;
    int          cyc = 0;

    function automatic logic [51:0] tbl_at(int tb, int idx, int rcyc);
        logic [51:0] v = (tb == 4) ? B[idx] : 52'(T[tb][idx]);
        for (int k = 1; k <= LN && k <= lg_n; k++) begin
            int e = (lg_n - k) % LN;
            if (lg_cyc[e] < rcyc) break;
            if (lg_tbl[e] == tb && lg_idx[e] == idx) v = lg_old[e];
        end
        return v;
    endfunction

    //-----------------------------------------------------------------------
    // the model
    //-----------------------------------------------------------------------
    longint      exp_pc;
    bit          m_hin;
    logic [15:0] m_hpar;
    logic [HL-1:0] m_h [$];                    // the histories since the last redirect
    longint      m_ras [16];
    int          m_ptr;

    // the last blocks and jumps seen, for aimed writes
    longint      rb_pc [16]; logic [HL-1:0] rb_h [16]; int rb_n = 0;
    longint      rj_pc [16]; int rj_off [16]; int rj_n = 0;

    int n_blk = 0, n_err = 0, n_ovr = 0, n_mi = 0, n_mt = 0, n_hin = 0, n_ret = 0, n_btb = 0;
    // the uBTB's prediction of the block now in F5 (sampled in F4, through the hierarchy)
    logic [VA-1:1] s_pn; logic s_pt; logic [7:0] s_oh;
    int n_t [4] = '{0, 0, 0, 0}, n_red = 0, n_call = 0;

    // the index and the tag of table j (its TL[j] bits of history folded)
    function automatic logic [9:0] ix(int j, longint pc, logic [HL-1:0] h);
        logic [9:0] f = pc[13:4];
        for (int i = 0; i < TL[j]; i++) f[i % 10] ^= h[i];
        return f;
    endfunction
    function automatic logic [7:0] tag(int j, longint pc, logic [HL-1:0] h);
        logic [7:0] f = pc[21:14];
        for (int i = 0; i < TL[j]; i++) f[i % 8] ^= h[i];
        return f;
    endfunction

    function automatic void err(string s);
        n_err++;
        if (n_err <= 10) $display("ERROR cyc %0d blk %0d: %s", cyc, n_blk, s);
    endfunction

    task automatic check_block();
        longint pc = longint'(out_pc) << 1, base, a, tgt, ra;
        logic [15:0] par [8];
        logic [7:0]  st;
        logic [31:0] i;
        logic [33:0] e [4];
        logic [51:0] bt;
        int start, p, last, rc, prov;
        bit hin, taken, call, ret, m_cross, hok;
        longint next;
        logic [HL-1:0] h;

        base  = pc & ~longint'(15);
        start = int'((pc >> 1) & 7);
        for (int q = 0; q < 8; q++) par[q] = par_at(base + 2 * q);
        if (pc != exp_pc) begin err($sformatf("pc %h, expected %h", pc, exp_pc)); exp_pc = pc; end
        for (int q = 0; q < 8; q++)
            if (out_data[16*q +: 16] !== par[q]) begin err($sformatf("data parcel %0d of %h", q, base)); break; end
        h = out_hist;
        hok = m_h[m_h.size() - 1] == h;
        if (!hok) err("history");

        // the tables as read (the edge 4 cycles before out)
        rc = cyc - 4;
        for (int j = 0; j < 4; j++) e[j] = 34'(tbl_at(j, int'(ix(j, pc, h)), rc));
        bt = tbl_at(4, int'(pc[12:4]), rc);

        // where instructions start
        hin = m_hin && start == 0;
        st = '0;
        p = hin ? 1 : start;
        while (p < 8) begin
            st[p] = 1;
            p += (par[p][1:0] == 2'b11) ? 2 : 1;
        end
        // the instructions in order, to the first taken transfer
        taken = 0; call = 0; ret = 0; last = 7; next = base + 16; ra = 0; prov = -1;
        p = hin ? -1 : start;
        while (p < 8 && !taken) begin
            bit is32, br, jmp, ind, lnk, rt;
            longint ia, d;
            int lp;
            br = 0; jmp = 0; ind = 0; lnk = 0; rt = 0; d = 0;
            if (p == -1) begin i = {par[0], m_hpar}; is32 = 1; ia = base - 2; end
            else if (par[p][1:0] != 2'b11) begin i = {16'd0, par[p]}; is32 = 0; ia = base + 2 * p; end
            else if (p == 7) break;                    // a first half: for the next block
            else begin i = {par[p + 1], par[p]}; is32 = 1; ia = base + 2 * p; end
            lp = is32 ? p + 1 : p;
            if (!is32) begin
                logic [15:0] c = i[15:0];
                if (c[1:0] == 2'b01 && c[15:13] == 3'b101) begin
                    jmp = 1; d = {{52{c[12]}}, c[12], c[8], c[10:9], c[6], c[7], c[2], c[11], c[5:3], 1'b0};
                end else if (c[1:0] == 2'b01 && c[15:14] == 2'b11) begin
                    br = 1; d = {{55{c[12]}}, c[12], c[6:5], c[2], c[11:10], c[4:3], 1'b0};
                end else if (c[1:0] == 2'b10 && c[15:12] == 4'b1000 && c[11:7] != 0 && c[6:2] == 0) begin
                    ind = 1; rt = (c[11:7] == 1 || c[11:7] == 5);
                end else if (c[1:0] == 2'b10 && c[15:12] == 4'b1001 && c[11:7] != 0 && c[6:2] == 0) begin
                    ind = 1; lnk = 1;
                end
            end else begin
                if (i[6:0] == 7'b1101111) begin
                    jmp = 1; lnk = (i[11:7] == 1 || i[11:7] == 5);
                    d = {{43{i[31]}}, i[31], i[19:12], i[20], i[30:21], 1'b0};
                end else if (i[6:0] == 7'b1100011) begin
                    br = 1; d = {{51{i[31]}}, i[31], i[7], i[30:25], i[11:8], 1'b0};
                end else if (i[6:0] == 7'b1100111 && i[14:12] == 0) begin
                    ind = 1; lnk = (i[11:7] == 1 || i[11:7] == 5);
                    rt = !lnk && (i[19:15] == 1 || i[19:15] == 5);
                end
            end
            if (jmp) begin taken = 1; tgt = ia + d; end
            else if (br) begin
                // TAGE: the longest table that hits, else the base table
                prov = 0; taken = e[0][2 * lp + 1];
                for (int j = 1; j < 4; j++) if (e[j][31:24] == tag(j, pc, h)) begin prov = j; taken = e[j][3 * lp + 2]; end
                tgt = ia + d;
            end else if (ind && rt) begin taken = 1; tgt = m_ras[m_ptr]; end
            else if (ind) begin
                if (!lnk && rj_n >= 0) begin rj_pc[rj_n % 16] = pc; rj_off[rj_n % 16] = lp; rj_n++; end
                if (bt[51] && bt[50:41] == pc[22:13] && int'(bt[40:38]) == lp) begin
                    taken = 1; tgt = longint'(bt[37:0]) << 1; n_btb++;
                end
            end
            if (taken) begin
                last = lp; next = tgt & ((longint'(1) << VA) - 2);
                call = lnk; ret = rt; ra = ia + (is32 ? 4 : 2);
                if (br) n_t[prov]++;
            end
            p = lp + 1;
        end
        m_cross = !taken && st[7] && par[7][1:0] == 2'b11;

        begin                                    // (what the decoder takes: up to the end, no first half at parcel 7)
            logic [7:0] so;
            so = (st | 8'(hin)) & (8'hFF >> (7 - last));
            if (par[7][1:0] == 2'b11) so[7] = 1'b0;
            if (out_st !== so) err($sformatf("st %b, expected %b (pc %h)", out_st, so, pc));
        end
        if (out_hin !== hin)      err("hin");
        if (out_end !== 3'(last)) err($sformatf("end %0d, expected %0d (pc %h)", out_end, last, pc));
        if (out_taken !== taken)  err($sformatf("taken %b, expected %b (pc %h)", out_taken, taken, pc));
        if ((longint'(out_next) << 1) != next) err($sformatf("next %h, expected %h (pc %h, inst %h)", longint'(out_next) << 1, next, pc, i));

        // the model moves on
        if (call) begin m_ptr = (m_ptr + 1) % 16; m_ras[m_ptr] = ra; n_call++; end
        else if (ret) begin m_ptr = (m_ptr + 15) % 16; n_ret++; end
        m_h.push_back({m_h[m_h.size() - 1][HL-2:0], taken});
        if (m_h.size() > 8) void'(m_h.pop_front());
        m_hin = m_cross; m_hpar = par[7];
        if (hin) n_hin++;
        if (out_ovr) n_ovr++;
        // an override only when the uBTB was wrong (taken, its parcel, its target)
        if (out_ovr && s_pn == out_next && s_pt == taken && (!taken || s_oh == (8'd1 << last)))
            err($sformatf("needless override (pc %h)", pc));
        rb_pc[rb_n % 16] = pc; rb_h[rb_n % 16] = h; rb_n++;
        exp_pc = next;
        n_blk++;
    endtask

    //-----------------------------------------------------------------------
    // the refills
    //-----------------------------------------------------------------------
    function automatic logic [27:0] ppn_of(longint a);
        return {1'b0, 27'(a >> 12) ^ 27'((BASE >> 12) + 3)};   // the program's page 3: PPN 0 (an ITLB miss reads 0)
    endfunction
    int     rs_st = 0, rs_w = 0;               // 0 idle, 1 waiting, 2.. the I$'s steps
    longint rs_a;
    bit     rs_tlb;
    int     rs_way;

    task automatic refill();
        tl_v = 0; rt_v = 0; rf_v = 0; miss_done = 0;
        case (rs_st)
            0: if (miss_v) begin rs_a = longint'(miss_pc) << 1; rs_tlb = miss_tlb; rs_w = $urandom_range(1, 8); rs_st = 1; end
            1: if (rs_w > 0) rs_w--;
               else if (rs_tlb) begin
                   tl_v = 1; tl_idx = 5'($urandom); tl_d = {7'b0001010, 1'b1, 27'(rs_a >> 12), ppn_of(rs_a)};
                   for (int i = 0; i < 32; i++) if (dut.tl_vv[i] && dut.tl_vpn[i] == 27'(rs_a >> 12)) tl_idx = 5'(i);   // (never twice: M4_IMISS)
                   rs_st = 7; n_mt++;
               end else begin
                   rs_way = $urandom_range(0, 3);
                   rt_v = 1; rt_way = 2'(rs_way); rt_idx = (6+M4_PKG::IXB)'(rs_a >> 6); rt_d = {1'b0, ppn_of(rs_a)};
                   rs_st = 2; n_mi++;
               end
            2, 3, 4, 5: begin
                   longint la = (rs_a & ~longint'(63)) + 16 * (rs_st - 2);
                   rf_v = 1; rf_way = 2'(rs_way); rf_addr = (8+M4_PKG::IXB)'(la >> 4);
                   for (int q = 0; q < 8; q++) rf_d[16*q +: 16] = par_at(la + 2 * q);
                   rs_st++;
               end
            6: begin
                   rt_v = 1; rt_way = 2'(rs_way); rt_idx = (6+M4_PKG::IXB)'(rs_a >> 6); rt_d = {1'b1, ppn_of(rs_a)};
                   rs_st = 7;
               end
            7: begin
                   if (miss_v && (longint'(miss_pc) << 1) == rs_a) miss_done = 1;
                   rs_st = 0;
               end
        endcase
        // invalidations now and then, when not refilling
        if (rs_st == 0 && !miss_v) begin
            if ($urandom_range(0, 299) == 0) begin rt_v = 1; rt_way = 2'($urandom); rt_idx = (6+M4_PKG::IXB)'($urandom); rt_d = {1'b0, ppn_of(BASE + 4096 * $urandom_range(0, 15))}; end
            if ($urandom_range(0, 499) == 0) begin tl_v = 1; tl_idx = 5'($urandom); tl_d = {7'd0, 1'b0, 27'((BASE >> 12) + $urandom_range(0, 15)), 28'($urandom)}; end
        end
    endtask

    //-----------------------------------------------------------------------
    // the tables' writes
    //-----------------------------------------------------------------------
    task automatic log_w(int tb, int idx, logic [51:0] old);
        int e = lg_n % LN;
        lg_cyc[e] = cyc; lg_tbl[e] = tb; lg_idx[e] = idx; lg_old[e] = old; lg_n++;
    endtask

    task automatic tables();
        tw_v = 0; bw_v = 0;
        if ($urandom_range(0, 3) == 0) begin
            int r = $urandom_range(0, 3), tb, idx;
            logic [33:0] d;
            d = {$urandom, $urandom};
            if (r < 2 && rb_n > 0) begin                 // aimed at a block just seen
                int k = (rb_n - 1 - $urandom_range(0, 3)) % 16;
                longint a; logic [HL-1:0] h;
                if (k < 0) k = 0;
                a = rb_pc[k]; h = rb_h[k];
                tb = $urandom_range(1, 3);
                idx = int'(ix(tb, a, h));
                d[31:24] = tag(tb, a, h);
            end else begin
                tb = $urandom_range(0, 3); idx = $urandom_range(0, 1023);
                if (tb == 0) d[33:16] = '0;
            end
            log_w(tb, idx, 52'(T[tb][idx]));
            T[tb][idx] = d;
            tw_v = 4'b0001 << tb; tw_idx = {4{10'(idx)}}; tw_d = {4{d}};
        end
        if ($urandom_range(0, 7) == 0) begin
            int idx;
            logic [51:0] d;
            longint t = BASE + starts[$urandom_range(0, starts.size() - 1)];
            if ($urandom_range(0, 1) == 0 && rj_n > 0) begin   // aimed at an indirect jump just seen
                int k = (rj_n - 1) % 16;
                idx = int'(rj_pc[k][12:4]);
                d = {1'b1, rj_pc[k][22:13], 3'(rj_off[k]), 38'(t >> 1)};
            end else begin
                idx = $urandom_range(0, 511);
                d = {1'($urandom), 10'($urandom), 3'($urandom), 38'(t >> 1)};
            end
            log_w(4, idx, B[idx]);
            B[idx] = d;
            bw_v = 1; bw_idx = 9'(idx); bw_d = d;
        end
    endtask

    //-----------------------------------------------------------------------
    // the run
    //-----------------------------------------------------------------------
    initial begin
        for (int t = 0; t < 4; t++) for (int i = 0; i < 1024; i++) T[t][i] = '0;
        for (int i = 0; i < 512; i++) B[i] = '0;
        for (int i = 0; i < 16; i++) m_ras[i] = 0;
        m_ptr = 0; m_hin = 0; m_hpar = '0; m_h.push_back('0);
        exp_pc = BASE;
        make_program();
        be_redirect = 0; be_pc = '0; be_hist = '0; be_ras_ptr = '0; be_ras_top = '0; fq_ok = 0;
        miss_done = 0; tw_v = 0; bw_v = 0; rf_v = 0; rt_v = 0; tl_v = 0;
        tw_idx = 0; tw_d = 0; bw_idx = 0; bw_d = 0; rf_way = 0; rf_addr = 0; rf_d = 0;
        rt_way = 0; rt_idx = 0; rt_d = 0; tl_idx = 0; tl_d = 0;
        #22 rst_n = 1;
        for (cyc = 0; cyc < NCYC; cyc++) begin
            @(negedge clk);
            if (out_v) check_block();
            s_pn = dut.f4_pn; s_pt = dut.f4_pt; s_oh = dut.f4_oh;
            fq_ok = $urandom_range(0, 99) < 85;
            be_redirect = 0;
            if ($urandom_range(0, 149) == 0) begin
                longint t = BASE + starts[$urandom_range(0, starts.size() - 1)];
                be_redirect = 1; be_pc = 38'(t >> 1);
                be_hist = {$urandom, $urandom, $urandom};
                be_ras_ptr = 4'($urandom);
                be_ras_top = 38'((BASE + starts[$urandom_range(0, starts.size() - 1)]) >> 1);
                exp_pc = t; m_hin = 0;
                m_h.delete(); m_h.push_back(be_hist);
                m_ptr = be_ras_ptr; m_ras[m_ptr] = longint'(be_ras_top) << 1;
                n_red++;
            end
            refill();
            tables();
        end
        $display("blocks %0d, redirects %0d, overrides %0d, I$ refills %0d, ITLB refills %0d, halves %0d, calls %0d, returns %0d, BTB %0d, TAGE base/t1/t2/t3 %0d/%0d/%0d/%0d",
                 n_blk, n_red, n_ovr, n_mi, n_mt, n_hin, n_call, n_ret, n_btb, n_t[0], n_t[1], n_t[2], n_t[3]);
        if (n_blk < NCYC / 8) err("too few blocks");
        if (n_err == 0) $display("PASS"); else $display("FAIL: %0d errors", n_err);
        if (n_err != 0) $fatal(1);          // (the exit code: the bug injection reads it)
        $finish;
    end
endmodule
