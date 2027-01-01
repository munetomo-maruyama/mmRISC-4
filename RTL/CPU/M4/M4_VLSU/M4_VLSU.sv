`timescale 1ns/1ps
//---------------------------------------------------------------------------
// M4_VLSU : the vector unit's loads and stores (P2 V2; Plan/P2.md 2.3, 8.4)
//
// The memory side of the vector unit: M4_VSEQ's beats of 16 bytes on one side, lines of the L2 on the
// other (16 bytes a cycle, past the D$). It works on committed instructions only.
//
//   MT   a ring of NM: the vector loads and stores from dispatch until the L2 has taken all their
//        lines (fin), in program order:
//          mt   put in (d_*), taken back by a restore or a flush
//          ma   the address known (a_*: M4_VAG): the range of bytes, at most 256 in 2 pages
//          mc   committed
//          pt   the next one of the loads' line maker, of the stores'
//          mh   the oldest unfinished one
//   LM   two line makers, one for loads and one for stores, each in program order. A line of a load
//        waits while an older store that is not finished touches one of its pieces of 16 bytes (whatever
//        page), and for room in LQ; a store waits for all older loads' lines to be asked for, a line of
//        it until its data are in SQ
//   RQ   4 lines in the order of the L2: looked up in the D$ by M4_DMISS (pb_*: written back if dirty,
//        invalidated for a store), then asked of the L2 (v_*). While a store's line has been looked up and
//        the L2 has not taken it, M4_DMISS's read of the same line is held (d_ok 0)
//   LQ   32 pieces of 16 bytes from the L2; then turned by the address's low bits, two pieces put
//        together: beats for M4_VSEQ (lb_*)
//   SQ   the store's beats turned and put together likewise, 16 pieces with their bytes enabled
//   M4_VELS's (P2 V4; e_*), when nothing else is here (its instruction is not in MT): PQ, the pieces of 16 bytes asked
//        for, each a line of RQ. XQ, a load's elements: each piece stays at LQ's head until an element of the
//        next one comes, and is turned for each so that the element is where it belongs in its beat (ew_*).
//        A store's elements are put together in the register behind the turning (s3) until the piece changes
//
// The order with the scalar loads and stores (Plan/P2.md 2.3):
//   - a vector instruction begins when all older stores of the store queue are written into the D$:
//     sqt, the store queue's tail at its dispatch, is the head. No younger store is written before the
//     oldest unfinished vector instruction is done (dr_hold), so the head cannot pass it
//   - a scalar load carries MT's tail at its dispatch (x_mt). It is turned back (x_cf) if an older
//     store of MT, not finished, has its line (x_ln, in M1; x_cf in M2) or no address yet, and goes again after rel
//---------------------------------------------------------------------------
module M4_VLSU #(
    parameter int PAW  = 40,
    parameter int VLEN = 256,
    parameter int NM   = 16,
    parameter int SQW  = 5,                      // a pointer of the store queue (a bit more than its index)
    parameter int CW   = 4,
    parameter int MW   = $clog2(NM) + 1          // a pointer of MT
)(
    input  logic             clk,
    input  logic             rst_n,
    // dispatch, a restore (kv) or a flush (kf), commit
    input  logic             d_v,                // one is put in
    input  logic             d_st,
    input  logic [SQW-1:0]   d_sqt,
    input  logic             d_ck,               // the group has a checkpoint; younger than the instruction
    input  logic [CW-1:0]    d_ckid,
    input  logic             d_cko,
    output logic [MW-1:0]    mt,
    output logic             room_n,             // there will be room for one
    input  logic             kv,
    input  logic [CW-1:0]    kck,
    input  logic             kf,
    input  logic [MW-1:0]    kf_mt,              // the tail then
    input  logic             kq,                 // the cycle after
    input  logic             c_v,                // one has committed
    // the address of the next one (M4_VAG), taken a cycle later (r_*)
    input  logic             a_v,
    input  logic             a_none,             // no element
    input  logic             a_vm,               // not masked
    input  logic [PAW-1:12]  a_p0,               // the first byte's page, the next one's
    input  logic [PAW-1:12]  a_p1,
    input  logic [11:0]      a_off,              // the first byte
    input  logic [7:0]       a_rem,              // the bytes after it
    output logic             a_old,              // it is the oldest unfinished one
    output logic             idle,
    // the store queue; the scalar loads
    input  logic [SQW-1:0]   sq_head,
    input  logic [SQW-1:0]   sq_rd,
    input  logic             sq_tk,              // sq_rd goes on
    output logic             dr_hold,
    input  logic [11:6]      x_ln,
    input  logic [MW-1:0]    x_mt,               // (in M1 as well)
    output logic             x_cf,
    output logic             rel,
    // M4_DMISS
    output logic             pb_v,
    output logic [PAW-1:6]   pb_line,
    output logic             pb_st,
    input  logic             pb_rdy,
    input  logic             pb_done,
    input  logic             rd_v,               // its read of a line
    input  logic [PAW-1:6]   rd_line,
    output logic             d_ok,
    // the L2
    output logic             v_v,
    output logic             v_we,
    output logic [PAW-1:6]   v_line,
    output logic [1:0]       v_b0,
    output logic [1:0]       v_b1,
    output logic             v_full,
    input  logic             v_rdy,
    input  logic             v_wpop,
    output logic [127:0]     v_wd,
    output logic [15:0]      v_wbe,
    input  logic             rv_v,
    input  logic [127:0]     rv_d,
    // M4_VSEQ: a load given to it, looked at a cycle later (its first and last byte of the registers, its address's low bits)
    input  logic             ld_v,
    input  logic [3:0]       ld_r,
    input  logic [7:0]       ld_f,
    input  logic [7:0]       ld_l,
    output logic             lb_v,
    output logic [127:0]     lb_d,
    input  logic             lb_pop,
    input  logic             sb_v,
    input  logic [127:0]     sb_d,
    input  logic [15:0]      sb_be,
    input  logic [3:0]       sb_r,
    input  logic             sb_f,
    input  logic             sb_l,
    input  logic             sb_fe,
    input  logic             sb_fl,
    output logic             sb_rdy,
    // M4_VELS: a piece, a load's element; no more will come; all is done. An element for M4_VSEQ with lb_*
    input  logic             e_on,
    input  logic             e_we,
    input  logic [1:0]       e_sz,
    input  logic             e_v,
    input  logic             e_n,
    input  logic [3:0]       e_r,
    input  logic [5:0]       e_a,
    input  logic [3:0]       e_d,
    input  logic             e_pc,
    input  logic [PAW-1:4]   e_pa,
    output logic             e_rm,
    input  logic             e_fl,
    output logic             e_e,
    output logic             ew_v,
    output logic [5:0]       ew_a,
    output logic [15:0]      ew_t
);
    localparam int MI = MW - 1;
    typedef logic [MW-1:0] mp_t;

    //-----------------------------------------------------------------------
    // MT
    //-----------------------------------------------------------------------
    mp_t             mh, ma, mc, mt_n;
    mp_t [1:0]       pt;
    logic [NM-1:0]   st, kn, fin, vmm;
    logic [SQW-1:0]  sqt [NM];
    logic [11:0]     off [NM];
    logic [7:0]      rem [NM];
    logic [11:6]     ln0 [NM];                   // (off's line: for the compares)
    logic [2:0]      nl  [NM];                   // the lines after it
    logic [4:0]      nc  [NM];                   // the pieces of 16 bytes after the first one
    (* ram_style = "distributed" *) logic [PAW-1:12] p0 [NM];
    (* ram_style = "distributed" *) logic [PAW-1:12] p1 [NM];
    (* ram_style = "distributed" *) logic [MW-1:0]   ckm [2**CW];
    logic            rq_tk, rq_fin;              // the L2 takes a line, an instruction's last
    logic [MI-1:0]   rq_i;
    logic            mh_go;
    logic            r_v, r_none, r_vm;
    logic [PAW-1:12] r_p0, r_p1;
    logic [11:0]     r_off;
    logic [7:0]      r_rem;
    mp_t             ma_n;
    always_ff @(posedge clk) if (d_ck) ckm[d_ckid] <= mt + mp_t'(d_v && d_cko);
    assign mt_n   = kf ? kf_mt : kv ? ckm[kck] : mt + mp_t'(d_v);
    assign mh_go  = mh != mt && fin[mh[MI-1:0]] && pt[0] != mh && pt[1] != mh;     // (both line makers are past it)
    assign room_n = mp_t'(mt_n - mh) < mp_t'(NM);
    assign a_old  = mh == ma && !r_v;
    assign ma_n = ma + mp_t'(r_v);
    always_ff @(posedge clk or negedge rst_n) if (!rst_n) r_v <= 1'b0; else r_v <= a_v;
    always_ff @(posedge clk) begin r_none <= a_none; r_vm <= a_vm; r_p0 <= a_p0; r_p1 <= a_p1; r_off <= a_off; r_rem <= a_rem; end
    assign idle   = mh == mt;
    logic [8:0] a_e;                             // the last byte, from the first one's line on
    assign a_e = {3'd0, r_off[5:0]} + {1'b0, r_rem};
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin mh <= '0; ma <= '0; mc <= '0; mt <= '0; end
        else begin
            mt <= mt_n;
            mh <= mh + mp_t'(mh_go);
            mc <= mc + mp_t'(c_v);
            if (kq) begin ma <= mp_t'(ma_n - mh) > mp_t'(mt - mh) ? mt : ma_n; end
            else ma <= ma_n;
        end
    always_ff @(posedge clk) begin
        for (int i = 0; i < NM; i++) begin
            if (d_v && mt[MI-1:0] == MI'(i)) begin st[i] <= d_st; sqt[i] <= d_sqt; kn[i] <= 1'b0; fin[i] <= 1'b0; end
            else begin
                if (r_v && ma[MI-1:0] == MI'(i)) kn[i] <= 1'b1;
                if ((r_v && r_none && ma[MI-1:0] == MI'(i)) || (rq_fin && rq_i == MI'(i))) fin[i] <= 1'b1;
            end
            if (r_v && ma[MI-1:0] == MI'(i)) begin
                off[i] <= r_off; rem[i] <= r_rem; vmm[i] <= r_vm; ln0[i] <= r_off[11:6]; nl[i] <= a_e[8:6]; nc[i] <= 5'((9'(r_off[3:0]) + 9'(r_rem)) >> 4);
            end
        end
        if (r_v) begin p0[ma[MI-1:0]] <= r_p0; p1[ma[MI-1:0]] <= r_p1; end
    end
    // the release of the scalar loads that wait: a store's address known, its lines written (two cycles long:
    // x_cf is made of what was known a cycle before)
    logic            rel_q, rel_r;
    assign rel = rel_q || rel_r;
    always_ff @(posedge clk or negedge rst_n) if (!rst_n) rel_r <= 1'b0; else rel_r <= rel_q;
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) rel_q <= 1'b0;
        else        rel_q <= (r_v && st[ma[MI-1:0]]) || (rq_fin && st[rq_i]);

    // the store queue's head waits (a register, for the sq_rd of its cycle)
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) dr_hold <= 1'b0;
        else        dr_hold <= mh != mt && sqt[mh[MI-1:0]] == sq_rd + SQW'(sq_tk);

    // a scalar load against the stores: in M1 the lines and which are older (an entry that mh leaves then is
    // finished, and not used again in M2 yet), in M2 which are not finished
    function automatic logic older(input int i, input mp_t p, input mp_t h);     // entry i is before p
        return {1'b0, MI'(MI'(i) - h[MI-1:0])} < mp_t'(p - h);
    endfunction
    logic [NM-1:0] x_m;
    always_ff @(posedge clk) for (int i = 0; i < NM; i++) x_m[i] <= (!kn[i] || 6'(x_ln - ln0[i]) <= 6'(nl[i])) && st[i] && older(i, x_mt, mh);
    assign x_cf = |(x_m & ~fin);

    //-----------------------------------------------------------------------
    // LM: the line makers (0 loads, 1 stores)
    //-----------------------------------------------------------------------
    typedef struct packed { logic we; logic [PAW-1:6] line; logic [1:0] b0, b1; logic full, last; logic [MI-1:0] i; } rq_t;
    logic [1:0]      g_v, g_go, g_ok, g_end;
    rq_t  [1:0]      g_r;
    logic [1:0][2:0] g_n;                        // the pieces of its line
    mp_t  [1:0]      gp;                         // its place in MT
    logic [5:0]      lq_c;                       // LQ's places not promised
    logic [4:0]      sq_c;                       // SQ's pieces not promised
    logic            rq_rm;                      // RQ has room
    for (genvar g = 0; g < 2; g++) begin : g_lm
        logic [12:4]     co, cl;                 // the piece, the last one (from the first page's base)
        logic            f, ff, lf, vm;          // the first line; the first piece's first byte, the last one's last
        logic [PAW-1:12] q0, q1;
        logic [MI-1:0]   gi;
        logic            take, skip, oh, fresh, rdy;
        logic [MI-1:0]   pi;
        logic [12:0]     e;
        assign pi   = pt[g][MI-1:0];
        assign e    = {1'b0, off[pi]} + {5'd0, rem[pi]};
        // the next one: of the other kind, or without an element: past it. The older stores of the store queue
        // are written; for a store, the loads' line maker is past it (and done with what is older)
        assign skip = pt[g] != mc && (st[pi] != 1'(g) || fin[pi]);
        assign rdy  = g == 0 || (mp_t'(pt[0] - mh) > mp_t'(pt[1] - mh) && !(g_v[0] && mp_t'(gp[0] - mh) < mp_t'(pt[1] - mh)));
        // (all of it stays true once it is, until pt goes on: a register)
        logic can;
        always_ff @(posedge clk or negedge rst_n)
            if (!rst_n) can <= 1'b0;
            else        can <= pt[g] != mc && !skip && sqt[pi] == sq_head && rdy && !take;
        assign take = can && (!g_v[g] || (g_go[g] && g_end[g]));
        always_ff @(posedge clk or negedge rst_n)
            if (!rst_n) begin pt[g] <= '0; g_v[g] <= 1'b0; end
            else begin
                pt[g]  <= pt[g] + mp_t'(take || skip);
                g_v[g] <= take || (g_v[g] && !(g_go[g] && g_end[g]));
            end
        always_ff @(posedge clk) begin
            if (take) begin
                co <= {1'b0, off[pi][11:4]}; cl <= e[12:4]; f <= 1'b1; vm <= vmm[pi];
                ff <= off[pi][3:0] == 4'd0; lf <= &e[3:0]; q0 <= p0[pi]; q1 <= p1[pi]; gi <= pi; gp[g] <= pt[g];
            end else if (g_go[g]) begin co <= {co[12:6] + 7'd1, 2'd0}; f <= 1'b0; end
            fresh <= take || g_go[g];            // (oh is not this line's yet)
            oh    <= 1'b0;
            for (int i = 0; i < NM; i++)
                if (st[i] && !fin[i] && older(i, gp[g], mh) &&
                    (8'(co[11:4] - off[i][11:4]) <= 8'(nc[i]) || 8'(off[i][11:4] - co[11:4]) <= 8'(g_n[g] - 3'd1))) oh <= 1'b1;
        end
        assign g_end[g]    = co[12:6] == cl[12:6];
        assign g_r[g].we   = 1'(g);
        assign g_r[g].line = {co[12] ? q1 : q0, co[11:6]};
        assign g_r[g].b0   = co[5:4];
        assign g_r[g].b1   = g_end[g] ? cl[5:4] : 2'd3;
        assign g_r[g].full = g == 1 && vm && co[5:4] == 2'd0 && (!f || ff) && (!g_end[g] || (&cl[5:4] && lf));
        assign g_r[g].last = g_end[g];
        assign g_r[g].i    = gi;
        assign g_n[g]      = 3'(g_r[g].b1 - g_r[g].b0) + 3'd1;
        assign g_ok[g]     = g_v[g] && (g == 0 ? !fresh && !oh && lq_c >= 6'(g_n[g]) : sq_c >= 5'(g_n[g]));
    end
    // (M4_VELS begins cycles after e_on is up; keep: two registers for what it leads to)
    (* keep = "true" *) logic ea_on, eb_on;
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin ea_on <= 1'b0; eb_on <= 1'b0; end
        else        begin ea_on <= e_on; eb_on <= e_on; end
    // PQ: M4_VELS's pieces
    (* ram_style = "distributed" *) logic [PAW-1:4] pq [16];
    logic [4:0]      pqt, pqh;
    logic            pq_go;
    logic [PAW-1:4]  pqd;
    assign pqd   = pq[pqh[3:0]];
    assign pq_go = pqh != pqt && rq_rm && (e_we ? sq_c != 5'd0 : lq_c != 6'd0);
    always_ff @(posedge clk) if (e_pc) pq[pqt[3:0]] <= e_pa;
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin pqt <= '0; pqh <= '0; end
        else        begin pqt <= pqt + 5'(e_pc); pqh <= pqh + 5'(pq_go); end
    assign g_go = {g_ok[1] && rq_rm, g_ok[0] && !g_ok[1] && rq_rm};

    //-----------------------------------------------------------------------
    // RQ
    //-----------------------------------------------------------------------
    rq_t             rq [4];
    logic [2:0]      rt, rp, rd, rh;             // put in, given to M4_DMISS, answered, given to the L2
    rq_t             rn, rhq;
    assign rn     = ea_on ? '{we: e_we, line: pqd[PAW-1:6], b0: pqd[5:4], b1: pqd[5:4], full: 1'b0, last: 1'b0, i: '0} : g_ok[1] ? g_r[1] : g_r[0];
    assign rq_rm  = 3'(rt - rh) != 3'd4;
    assign pb_v   = rp != rt;
    assign pb_line = rq[rp[1:0]].line;
    assign pb_st  = rq[rp[1:0]].we;
    assign rhq    = rq[rh[1:0]];
    assign v_v    = rh != rd;
    assign v_we = rhq.we; assign v_line = rhq.line; assign v_b0 = rhq.b0; assign v_b1 = rhq.b1; assign v_full = rhq.full;
    assign rq_tk  = v_v && v_rdy;
    assign rq_fin = rq_tk && rhq.last;
    assign rq_i   = rhq.i;
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin rt <= '0; rp <= '0; rd <= '0; rh <= '0; end
        else begin
            rt <= rt + 3'((|g_go) || pq_go);
            rp <= rp + 3'(pb_v && pb_rdy);
            rd <= rd + 3'(pb_done);
            rh <= rh + 3'(rq_tk);
        end
    always_ff @(posedge clk) if (rq_rm) rq[rt[1:0]] <= rn;      // (a free place is written again and again until rt goes on)
    // M4_DMISS's read against the stores' lines looked up: compared a cycle ahead (its request is held); without one, free
    logic            w_any, w_ne;
    logic [2:0]      wn;                         // the stores' lines in [rh, rd)
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) wn <= '0;
        else        wn <= wn + 3'(pb_done && rq[rd[1:0]].we) - 3'(rq_tk && rhq.we);
    assign w_any = wn != 3'd0;
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) w_ne <= 1'b0;
        else begin
            w_ne <= rd_v;
            for (int i = 0; i < 4; i++)
                if (rq[i].we && rq[i].line == rd_line && 3'(2'(2'(i) - rh[1:0])) < 3'(rd - rh)) w_ne <= 1'b0;
        end
    assign d_ok = !w_any || w_ne;

    //-----------------------------------------------------------------------
    // LQ, the loads' beats
    //-----------------------------------------------------------------------
    (* ram_style = "distributed" *) logic [127:0] lq [32];
    logic [5:0]      lqt, lqh;
    logic            lq_pop;
    logic            x_pop, x_go;                // (M4_VELS) the head's piece goes; an element is turned
    always_ff @(posedge clk) if (rv_v) lq[lqt[4:0]] <= rv_d;
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin lqt <= '0; lqh <= '0; lq_c <= 6'd32; end
        else begin
            lqt  <= lqt + 6'(rv_v);
            lqh  <= lqh + 6'(lq_pop || x_pop);
            lq_c <= lq_c + 6'(lq_pop || x_pop) - (g_go[0] ? 6'(g_n[0]) : 6'(pq_go && !e_we));
        end
    // the loads given to M4_VSEQ, 4 of them: r; the first piece holds no byte of the beat before it (fk: kept
    // only); the pieces; one more step without a piece for the last beat (fl)
    typedef struct packed { logic [3:0] r; logic fk; logic [4:0] n; logic fl; } ld_t;
    logic            i_v;                        // (the inputs' registers)
    logic [3:0]      i_r;
    logic [7:0]      i_f, i_l;
    always_ff @(posedge clk or negedge rst_n) if (!rst_n) i_v <= 1'b0; else i_v <= ld_v;
    always_ff @(posedge clk) begin i_r <= ld_r; i_f <= ld_f; i_l <= ld_l; end
    ld_t             dq [4];
    ld_t             dn, dh;
    logic [2:0]      dt, dhp;
    always_comb begin
        logic [8:0] a, z;
        a = {1'b0, i_f} + {5'd0, i_r}; z = {1'b0, i_l} + {5'd0, i_r};
        dn.r  = i_r;
        dn.fk = a[8:4] == {1'b0, i_f[7:4]} && i_r != 4'd0;
        dn.n  = z[8:4] - a[8:4] + 5'd1;
        dn.fl = z[8:4] == {1'b0, i_l[7:4]} && i_r != 4'd0;
    end
    always_ff @(posedge clk) if (i_v) dq[dt[1:0]] <= dn;
    assign dh = dq[dhp[1:0]];
    logic [4:0]      dk;                         // the pieces of dh taken
    logic            l_go, l_fl;                 // a step; the one without a piece
    logic [3:0]      lb_c;                       // the beats' places not promised
    assign l_fl   = dk == dh.n;
    assign l_go   = dhp != dt && lb_c != 4'd0 && (l_fl || lqh != lqt);
    assign lq_pop = l_go && !l_fl;
    logic            d_end;
    assign d_end  = l_go && (l_fl || (dk + 5'd1 == dh.n && !dh.fl));
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin dt <= '0; dhp <= '0; dk <= '0; end
        else begin
            dt  <= dt + 3'(i_v);
            dhp <= dhp + 3'(d_end);
            if (l_go) dk <= d_end ? 5'd0 : dk + 5'd1;
        end
    // XQ: M4_VELS's elements. xh: one has used the head's piece
    typedef struct packed { logic n; logic [3:0] r; logic [5:0] a; logic [3:0] d; } xe_t;
    (* ram_style = "distributed" *) logic [$bits(xe_t)-1:0] xq [32];
    logic [5:0]      xt, xp;
    logic            xh;
    xe_t             xe;
    assign xe    = xe_t'(xq[xp[4:0]]);
    assign x_pop = xh && (xp != xt ? xe.n : e_fl);
    assign x_go  = xp != xt && !(xe.n && xh) && lqh != lqt;
    always_ff @(posedge clk) if (e_v) xq[xt[4:0]] <= {e_n, e_r, e_a, e_d};
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin xt <= '0; xp <= '0; xh <= 1'b0; e_rm <= 1'b0; end
        else begin
            xt   <= xt + 6'(e_v); xp <= xp + 6'(x_go);
            xh   <= x_go || (xh && !x_pop);
            e_rm <= 6'(xt - xp) <= 6'd26 && 5'(pqt - pqh) <= 5'd10;      // (5 more may come after it falls)
        end
    logic            x1_v, x2_v;
    logic [5:0]      x1_a, x2_a;
    logic [3:0]      x1_d, x2_d, x3_d;
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin x1_v <= 1'b0; x2_v <= 1'b0; ew_v <= 1'b0; end
        else        begin x1_v <= x_go; x2_v <= x1_v; ew_v <= x2_v; end
    always_ff @(posedge clk) begin x1_a <= xe.a; x2_a <= x1_a; ew_a <= x2_a; x1_d <= xe.d; x2_d <= x1_d; x3_d <= x2_d; end
    assign ew_t = ((16'd1 << (5'd1 << e_sz)) - 16'd1) << x3_d;
    logic [3:0]      l_r;
    assign l_r = ea_on ? xe.r : dh.r;
    // turned: byte p of a piece is byte p - r of a beat (this one's, or for p < r the one before's)
    logic            l1_v, l2_v, l1_k, l2_k;     // (k: kept only)
    logic [3:0]      l1_r, l2_r;
    logic [127:0]    l1_d, l2_d, l3_d;
    function automatic logic [127:0] ror(input logic [127:0] d, input logic [3:0] n);
        logic [127:0] r;
        for (int b = 0; b < 16; b++) r[8*b +: 8] = d[8*4'(4'(b) + n) +: 8];
        return r;
    endfunction
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin l1_v <= 1'b0; l2_v <= 1'b0; end
        else        begin l1_v <= l_go; l2_v <= l1_v; end
    always_ff @(posedge clk) begin
        l1_d <= ror(lq[lqh[4:0]], {l_r[3:2], 2'd0}); l1_r <= l_r; l1_k <= dh.fk && dk == 5'd0;
        l2_d <= ror(l1_d, {2'd0, l1_r[1:0]});         l2_r <= ea_on ? 4'd0 : l1_r; l2_k <= l1_k;
        if (l2_v) l3_d <= l2_d;
    end
    (* ram_style = "distributed" *) logic [127:0] bq [8];
    logic [3:0]      bt, bh;
    logic            b_we;
    assign b_we = (l2_v && !l2_k) || x2_v;
    always_ff @(posedge clk) if (b_we)
        for (int b = 0; b < 16; b++) bq[bt[2:0]][8*b +: 8] <= (l2_r != 4'd0 && {1'b0, 4'(b)} < 5'd16 - {1'b0, l2_r}) ? l3_d[8*b +: 8] : l2_d[8*b +: 8];
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin bt <= '0; bh <= '0; lb_c <= 4'd8; end
        else begin
            bt   <= bt + 4'(b_we);
            bh   <= bh + 4'(lb_pop);
            lb_c <= lb_c - 4'(l_go || x_go) + 4'(lb_pop) + 4'(l2_v && l2_k);
        end
    assign lb_v = bh != bt;
    assign lb_d = bq[bh[2:0]];

    //-----------------------------------------------------------------------
    // SQ, the stores' pieces
    //-----------------------------------------------------------------------
    typedef struct packed { logic [3:0] r; logic f, l, fe, fl; logic [15:0] be; logic [127:0] d; } sb_t;
    (* ram_style = "distributed" *) logic [$bits(sb_t)-1:0] iq [16];
    logic [4:0]      it, ih;
    logic            i_fl, s_go, i_pop;          // the step without a beat; a step
    logic [4:0]      sp_c;                       // SQ's places not promised
    sb_t             ib;
    always_ff @(posedge clk) if (sb_v) iq[it[3:0]] <= {sb_r, sb_f, sb_l, sb_fe, sb_fl, sb_be, sb_d};
    assign ib    = sb_t'(iq[ih[3:0]]);
    assign s_go  = ih != it && sp_c != 5'd0;
    assign i_pop = s_go && (i_fl || !(ib.l && ib.fl));
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin it <= '0; ih <= '0; i_fl <= 1'b0; sb_rdy <= 1'b0; end
        else begin
            it <= it + 5'(sb_v);
            ih <= ih + 5'(i_pop);
            if (s_go) i_fl <= !i_pop;
            sb_rdy <= 5'(it - ih) <= (eb_on ? 5'd7 : 5'd9);       // (6 more may come after it falls; M4_VELS's: 8)
        end
    logic            s1_v, s2_v, s1_k, s2_k, s1_f, s2_f, s1_l, s2_l;
    logic [3:0]      s1_r;
    logic [127:0]    s1_d, s2_d, s3_d;
    logic [15:0]     s1_be, s2_be, s3_be;
    logic [15:0]     s2_s;                       // the piece's bytes that are this beat's (M4_VELS's: all s3's)
    logic            s3_v, s3_e;                 // (M4_VELS) s3 holds a piece; the last one goes
    function automatic logic [15:0] rob(input logic [15:0] d, input logic [3:0] n);
        logic [15:0] r;
        for (int b = 0; b < 16; b++) r[b] = d[4'(4'(b) + n)];
        return r;
    endfunction
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin s1_v <= 1'b0; s2_v <= 1'b0; end
        else        begin s1_v <= s_go; s2_v <= s1_v; end
    // (to the left by r: to the right by 16 - r)
    always_ff @(posedge clk) begin
        s1_d <= ror(ib.d, {2'(-ib.r[3:2]), 2'd0}); s1_be <= rob(ib.be, {2'(-ib.r[3:2]), 2'd0}); s1_r <= ib.r;
        s1_k <= eb_on ? !ib.f : ib.f && ib.fe && !i_fl; s1_f <= ib.f && !i_fl; s1_l <= i_fl;
        s2_d <= ror(s1_d, {{2{|s1_r[1:0]}}, 2'(-s1_r[1:0])}); s2_be <= rob(s1_be, {{2{|s1_r[1:0]}}, 2'(-s1_r[1:0])}); 
        s2_k <= s1_k; s2_f <= s1_f; s2_l <= s1_l;
        for (int p = 0; p < 16; p++) begin
            s2_s[p] <= !eb_on && 4'(p) >= s1_r;
            if (s2_v && (!eb_on || s2_be[p])) s3_d[8*p +: 8] <= s2_d[8*p +: 8];
        end
        if (s2_v) s3_be <= s2_be | (s3_be & {16{eb_on && !s2_f}});
    end
    // byte p of a piece: this beat's for p >= r (none in the step without one), else the one before's (none for the first)
    logic [127:0]    pd;
    logic [15:0]     pe;
    always_comb
        for (int p = 0; p < 16; p++) begin
            pd[8*p +: 8] = s2_s[p] ? s2_d[8*p +: 8] : s3_d[8*p +: 8];
            pe[p]        = s2_s[p] ? s2_be[p] && !s2_l : s3_be[p] && !(s2_f && !eb_on);
        end
    (* ram_style = "distributed" *) logic [143:0] sq [16];
    logic [4:0]      qt, qh;
    logic            q_we;
    assign q_we = eb_on ? (s2_v && s2_f && s3_v) || s3_e : s2_v && !s2_k;
    assign s3_e = e_fl && s3_v && ih == it && !s1_v && !s2_v;
    always_ff @(posedge clk or negedge rst_n) if (!rst_n) s3_v <= 1'b0; else s3_v <= (eb_on && s2_v) || (s3_v && !s3_e);
    // M4_VELS's all done (what the L2 has taken it does in order)
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) e_e <= 1'b0;
        else        e_e <= e_fl && xp == xt && !xh && pqh == pqt && rh == rt && qh == qt && !s3_v && !q_we && !x1_v && !x2_v && !ew_v;
    always_ff @(posedge clk) if (5'(qt - qh) != 5'd16) sq[qt[3:0]] <= {pe, pd};      // (likewise)
    assign {v_wbe, v_wd} = sq[qh[3:0]];
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin qt <= '0; qh <= '0; sp_c <= 5'd16; sq_c <= '0; end
        else begin
            qt   <= qt + 5'(q_we);
            qh   <= qh + 5'(v_wpop);
            sp_c <= sp_c - 5'(s_go) + 5'(v_wpop) + 5'(s2_v && s2_k);
            sq_c <= sq_c + 5'(q_we) - (g_go[1] ? 5'(g_n[1]) : 5'(pq_go && e_we));
        end

`ifndef SYNTHESIS
    always_ff @(posedge clk) if (rst_n) begin
        if (r_v && !kq && ma == mt)                        $error("M4_VLSU: an address without its instruction");
        if (d_v && mp_t'(mt - mh) >= mp_t'(NM))     $error("M4_VLSU: MT is full");
        if (rv_v && 6'(lqt - lqh) >= 6'd32)         $error("M4_VLSU: LQ is full");
        if (lb_pop && !lb_v)                        $error("M4_VLSU: no beat to take");
        if (sb_v && 5'(it - ih) >= 5'd16)           $error("M4_VLSU: no room for a store's beat");
        if (v_wpop && qh == qt)                     $error("M4_VLSU: no piece to write");
        if (e_v && 6'(xt - xp) >= 6'd32)            $error("M4_VLSU: XQ is full");
        if (e_pc && 5'(pqt - pqh) >= 5'd16)         $error("M4_VLSU: PQ is full");
        if (i_v && 3'(dt - dhp) >= 3'd4)           $error("M4_VLSU: a load too many");
        if (mp_t'(mc - mh) > mp_t'(ma - mh) || mp_t'(ma - mh) > mp_t'(NM)) $error("M4_VLSU: the order of the pointers");
    end
`endif
endmodule : M4_VLSU
