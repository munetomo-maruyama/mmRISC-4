`timescale 1ns/1ps
//---------------------------------------------------------------------------
// M4_FPC : mmRISC-4's floating-point side (P1 S4.2; Plan/P1_J.md 8.32): the FP
//          queue, the FP register file with its bypass, M4_FPU, the flags
//
// Apart from the integer scheduler: none of its entries is in M4_SCHED's
// dependency matrix. The shortest latency here is 3, so tags compared with
// ready bits are quick enough, and nothing here is taken back (what a load
// brings is announced when it is there), so an entry leaves at its grant.
//
//   queue    3 banks of EB entries. A group's FP µops go to different banks, each to the
//            bank's lowest free entry (d_ps, d_pay: M4_CORE's steering). An age matrix over all
//            of them, two grants: port A M4_FMA's operations, port B the others (M4_FMSC,
//            M4_FDS, the stores' data)
//
//   grant g  | RF g + 1             | t = g + 2, operands in registers
//            | registers, bypass    | A: M4_FMA t .. t + 5 (out in t + 5), written in t + 6
//            |                      | B: M4_FMSC t .. t + 2, written in t + 3
//
//   So a consumer of A's is granted at g + 6 at the earliest, of B's at g + 3 (taking the
//   result from the unit's last stage in its RF). An FP load's data (l_*, a register a cycle
//   after M4_LDP's output) are written in that cycle, their consumer granted in the next.
//
//   between the register files: a µop has a half in ALU queue 0 or in the memory queue, and
//   a half here:
//     integer to FP    the integer half brings the operand (i_*) into ifd, by this queue's
//                      entry; the half here waits for it (iw)
//     FP to integer    the half here writes fid, by queue 0's entry, and says so (x0_*, two cycles
//                      before it is there to be read); the integer half then writes the register
//     an FP store      the half here writes fsd, by the store queue's entry, and says so (x1_*);
//                      the store goes (a second time) with its data
//
//   a divide: one at a time (dsb from its grant on); its result takes a place in M4_FMA. When
//   it is there, port A is held for a cycle, once (hla), so that a free place comes
//
//   kill     a restore or a flush drops the younger ones at every stage, up to the write
//   flags    by ROB index, a memory a port (fla, flb), written with the result, read and ORed at
//            commit (c_*), in CORE_CSR's fcsr two cycles later
//---------------------------------------------------------------------------
module M4_FPC
    import M4_PKG::*;
#(
    parameter int W    = 3,
    parameter int EB   = 6,                      // entries a bank
    parameter int TAGW = 6,                      // 64 registers
    parameter int RW   = 6,
    parameter int SQI  = 4,                      // the store queue's index
    parameter int IDXW = 6,                      // M4_SCHED's entries
    parameter int EF   = W*EB,
    parameter int FIW  = $clog2(EF)
)(
    input  logic                     clk,
    input  logic                     rst_n,

    // ---- dispatch: the bank's µop (its slot chosen by d_ps, from registers)
    input  logic                     d_tk,       // the group is taken (late)
    input  logic [W-1:0][W-1:0]      d_ps,       // bank b takes slot k's
    input  logic [W-1:0]             d_wr,       // slot k writes an FP register (any µop, a load too)
    input  logic [W-1:0][TAGW-1:0]   d_dst,
    input  logic [W-1:0][2:0]        d_use,
    input  logic [W-1:0][2:0][TAGW-1:0] d_src,
    input  logic [W-1:0][4:0]        d_op,
    input  logic [W-1:0][1:0]        d_fmt,
    input  logic [W-1:0][1:0]        d_dfmt,
    input  logic [W-1:0][2:0]        d_rm,
    input  logic [W-1:0]             d_isg,
    input  logic [W-1:0]             d_iw,
    input  logic [W-1:0][1:0]        d_fk,
    input  logic [W-1:0]             d_st,       // a store's data
    input  logic [W-1:0][4:0]        d_li,       // fli's constant
    input  logic [W-1:0][RW-1:0]     d_rob,
    input  logic [W-1:0][SQI-1:0]    d_sq,
    input  logic [W-1:0][IDXW-1:0]   d_ix,       // the other half's entry
    output logic [W-1:0][FIW-1:0]    d_idx,      // bank b's entry
    output logic [W-1:0]             b_f1,       // (register) bank b has room
    output logic [2:0]               b_lt,       // (register) their order by room, as M4_SCHED's q_lt

    // ---- the integer operand
    input  logic                     i_v,
    input  logic [FIW-1:0]           i_idx,
    input  logic [63:0]              i_d,
    // ---- an FP load's data, NaN boxed (registers)
    input  logic                     l_v,
    input  logic [TAGW-1:0]          l_t,
    input  logic [TAGW-1:0]          l_tn,       // l_t of the next cycle
    input  logic [63:0]              l_d,
    // ---- to M4_SCHED: an entry's value is coming; and the values
    output logic                     x0_v,
    output logic [IDXW-1:0]          x0_idx,
    output logic                     x1_v,
    output logic [IDXW-1:0]          x1_idx,
    input  logic [2:0]               fi_a,       // queue 0's entry
    output logic [63:0]              fi_d,
    input  logic [SQI-1:0]           sd_a,
    output logic [63:0]              sd_d,

    // ---- completion (registers): M4_FMA's, M4_FMSC's
    output logic [1:0]               c_v,
    output logic [1:0][RW-1:0]       c_rob,
    // ---- commit
    input  logic [W-1:0]             cmt_v,
    input  logic [W-1:0]             cmt_wf,     // writes an FP register
    input  logic [W-1:0][1:0]        cmt_ff,
    input  logic [RW-1:0]            cmt_p,      // the first one's ROB index
    output logic                     ff_we,
    output logic [4:0]               ff_set,
    output logic                     ff_dirty,
    // ---- a restore, a flush
    input  logic                     kv,
    input  logic [RW-1:0]            kr,
    input  logic [RW-1:0]            knb,
    input  logic                     kf
`ifdef M4_TRACE
    ,
    output logic [2:0]               tr_wv,      // the register file's writes
    output logic [2:0][TAGW-1:0]     tr_wt,
    output logic [2:0][63:0]         tr_wd
`endif
);
    localparam int NREG = 1 << TAGW;
    typedef struct packed {
        logic [4:0]             op;
        logic [1:0]             fmt, dfmt;
        logic [2:0]             rm;
        logic                   isg, iw;
        logic [1:0]             fk;
        logic                   st;
        logic                   wr;
        logic [TAGW-1:0]        dst;
        logic [2:0]             use_;
        logic [2:0][TAGW-1:0]   src;             // (fli: the constant in src[0])
        logic [RW-1:0]          rob;
        logic [SQI-1:0]         sq;
        logic [IDXW-1:0]        ix;
    } fq_t;

    //-----------------------------------------------------------------------
    // the kill
    //-----------------------------------------------------------------------
    logic           rp_v, rp_f;                  // the last cycle's
    logic [RW-1:0]  rp_r, rp_nb;
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin rp_v <= 1'b0; rp_f <= 1'b0; end
        else        begin rp_v <= kv; rp_f <= kf; end
    always_ff @(posedge clk) begin rp_r <= kr; rp_nb <= knb; end
    function automatic logic kn(input logic [RW-1:0] r);           // dropped now
        return kf || (kv && (r - kr - RW'(1)) < knb);
    endfunction
    function automatic logic yk(input logic [RW-1:0] r);           // or granted in the kill's cycle
        return kn(r) || rp_f || (rp_v && (r - rp_r - RW'(1)) < rp_nb);
    endfunction

    //-----------------------------------------------------------------------
    // the queue
    //-----------------------------------------------------------------------
    fq_t  [EF-1:0]    q;
    logic [EF-1:0]    v, iw, pa, ds, rq;         // waits for the integer operand; port A's; a divide; ready
    logic [EF-1:0][2:0] rs;                      // the sources there
    logic [EF-1:0][EF-1:0] O;                    // O[i][j]: j older than i
    logic [EF-1:0]    gnta, gntb, lo, al;        // al: written now, if the group is taken
    logic             dsb, hla;
    logic [NREG-1:0]  rt;                        // registers whose value is there (or on its way as seen from here)
    logic [2:0]       wv;                        // the wakes
    logic [2:0][TAGW-1:0] wt;

    always_comb begin
        logic [EF-1:0] ra, rb;
        ra = rq & pa & {EF{~hla}};
        rb = rq & ~pa & ~(ds & {EF{dsb}});
        for (int i = 0; i < EF; i++) begin
            gnta[i] = ra[i] & ~(|(O[i] & ra));
            gntb[i] = rb[i] & ~(|(O[i] & rb));
        end
    end

    // each bank's lowest free entry
    always_comb begin
        for (int b = 0; b < W; b++) begin
            logic seen;
            seen = 1'b0; d_idx[b] = '0;
            for (int e = 0; e < EB; e++) begin
                lo[b*EB + e] = ~v[b*EB + e] & ~seen;
                if (lo[b*EB + e]) d_idx[b] = d_idx[b] | FIW'(b*EB + e);
                seen = seen | ~v[b*EB + e];
            end
            for (int e = 0; e < EB; e++) al[b*EB + e] = lo[b*EB + e] & (|d_ps[b]);
        end
    end

    // the slots' sources: there, or being announced now; not an older µop's of the group
    logic [W-1:0][2:0] srdy;
    always_comb
        for (int k = 0; k < W; k++)
            for (int s = 0; s < 3; s++) begin
                logic r;
                r = rt[d_src[k][s]];
                for (int w = 0; w < 3; w++) r = r | (wv[w] && wt[w] == d_src[k][s]);
                for (int m = 0; m < k; m++) if (d_wr[m] && d_dst[m] == d_src[k][s]) r = 1'b0;
                srdy[k][s] = r | ~d_use[k][s];
            end
    // the banks' new entries
    fq_t  [W-1:0]        nq;
    logic [W-1:0][2:0]   nrs;
    logic [W-1:0]        niw, npa, nds;
    logic [W-1:0][W-1:0] older;                  // older[b][c]: bank c's new µop is older than bank b's
    always_comb begin
        for (int b = 0; b < W; b++) begin
            nq[b] = '0; nrs[b] = '0; niw[b] = 1'b0; npa[b] = 1'b0; nds[b] = 1'b0; older[b] = '0;
            for (int k = 0; k < W; k++) begin
                fq_t e;
                e = '{op: d_op[k], fmt: d_fmt[k], dfmt: d_dfmt[k], rm: d_rm[k], isg: d_isg[k], iw: d_iw[k], fk: d_fk[k], st: d_st[k],
                      wr: d_wr[k], dst: d_dst[k], use_: d_use[k], src: d_src[k], rob: d_rob[k], sq: d_sq[k], ix: d_ix[k]};
                if (d_op[k] == FO_LI && !d_st[k]) e.src[0] = TAGW'(d_li[k]);
                if (d_ps[b][k]) begin
                    nq[b]  = nq[b] | e;
                    nrs[b] = nrs[b] | srdy[k];
                    niw[b] = niw[b] | (d_fk[k] == FK_IF);
                    npa[b] = npa[b] | (!d_st[k] && fo_fma(d_op[k]));
                    nds[b] = nds[b] | (!d_st[k] && fo_fds(d_op[k]));
                    for (int c = 0; c < W; c++) older[b][c] = older[b][c] | (|(d_ps[c] & W'((1 << k) - 1)));
                end
            end
        end
    end

    logic [EF-1:0]      v_n, rq_n;
    logic [EF-1:0][2:0] rs_n;
    always_comb begin
        for (int i = 0; i < EF; i++) begin
            v_n[i] = v[i] & ~gnta[i] & ~gntb[i] & ~kn(q[i].rob);
            for (int s = 0; s < 3; s++) begin
                rs_n[i][s] = rs[i][s];
                for (int w = 0; w < 3; w++) if (wv[w] && wt[w] == q[i].src[s]) rs_n[i][s] = 1'b1;
            end
            rq_n[i] = v_n[i] & (&rs_n[i]) & ~(iw[i] & ~(i_v && i_idx == FIW'(i)));
        end
    end
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            v <= '0; rq <= '0; b_f1 <= '1; b_lt <= '0;
        end else begin
            logic [W-1:0][$clog2(EB+1)-1:0] n;
            v  <= v_n | (al & {EF{d_tk}});
            rq <= rq_n;                          // (a new entry a cycle later: v is not set yet)
            for (int b = 0; b < W; b++) begin
                logic f0, f1;
                f0 = 1'b0; f1 = 1'b0;
                for (int e = 0; e < EB; e++) begin
                    f0 = f0 | ~v_n[b*EB + e];
                    f1 = f1 | (~v_n[b*EB + e] & ~al[b*EB + e]);
                end
                b_f1[b] <= d_tk ? f1 : f0;
                n[b] = $bits(n[b])'($countones(v[b*EB +: EB]));
            end
            b_lt <= {n[2] < n[1], n[2] < n[0], n[1] < n[0]};
        end
    always_ff @(posedge clk)
        for (int b = 0; b < W; b++)
            for (int e = 0; e < EB; e++) begin
                if (al[b*EB + e]) begin          // (without the decision: a free entry may be written)
                    q[b*EB + e]  <= nq[b];
                    rs[b*EB + e] <= nrs[b];
                    iw[b*EB + e] <= niw[b];
                    pa[b*EB + e] <= npa[b];
                    ds[b*EB + e] <= nds[b];
                end else begin
                    rs[b*EB + e] <= rs_n[b*EB + e];
                    if (i_v && i_idx == FIW'(b*EB + e)) iw[b*EB + e] <= 1'b0;
                end
                for (int c = 0; c < W; c++)
                    for (int f = 0; f < EB; f++)
                        if (al[b*EB + e])       O[b*EB + e][c*EB + f] <= v[c*EB + f] | (al[c*EB + f] & older[b][c]);
                        else if (al[c*EB + f])  O[b*EB + e][c*EB + f] <= 1'b0;
            end
    // the registers: a new destination has no value (it is free until the group is taken: no decision
    // here), a wake says it has
    logic [NREG-1:0] rt_n;
    always_comb begin
        rt_n = rt;
        for (int w = 0; w < 3; w++) if (wv[w]) rt_n[wt[w]] = 1'b1;
        for (int k = 0; k < W; k++) if (d_wr[k]) rt_n[d_dst[k]] = 1'b0;
    end
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) rt <= '1;
        else        rt <= rt_n;

    //-----------------------------------------------------------------------
    // the grants' payloads: RF
    //-----------------------------------------------------------------------
    fq_t            ga, gb, fa, fb;
    logic [FIW-1:0] gai, gbi, fai, fbi;
    logic           fa_v, fb_v, fb_ds;
    always_comb begin
        ga = '0; gb = '0; gai = '0; gbi = '0;
        for (int i = 0; i < EF; i++) begin
            if (gnta[i]) begin ga = ga | q[i]; gai = gai | FIW'(i); end
            if (gntb[i]) begin gb = gb | q[i]; gbi = gbi | FIW'(i); end
        end
    end
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin fa_v <= 1'b0; fb_v <= 1'b0; end
        else        begin fa_v <= |gnta; fb_v <= |gntb; end
    always_ff @(posedge clk) begin
        fa <= ga; fb <= gb; fai <= gai; fbi <= gbi;
        fb_ds <= |(gntb & ds);
    end

    // the register file: 3 writes (M4_FMA's, M4_FMSC's, a load's), 5 reads, XOR-based as M4_EXU's:
    // a register is the XOR of the 3 banks; 2 copies for the reads, one for the writes. What a write
    // needs of the other banks is read a cycle before it (w_tn), out of the write's own cycle: the
    // tags are known by then, and no other port writes that register in the cycle between (a
    // register given out again takes longer to be written; checked below)
    localparam int NW = 3, NR = 5;
    logic [NW-1:0]           w_v;
    logic [NW-1:0][TAGW-1:0] w_t, w_tn;
    logic [NW-1:0][63:0]     w_d, wx;
    logic [NW-1:0]           ini_w;              // after a reset (below)
    logic [NR-1:0][TAGW-1:0] ra;
    logic [NR-1:0][NW-1:0][63:0] rb;
    logic [NW-1:0][NW-1:0][63:0] wb;             // bank b at write port w's register, read a cycle before
    assign ra = {fb.src[1], fb.src[0], fa.src[2], fa.src[1], fa.src[0]};
    always_comb
        for (int w = 0; w < NW; w++) begin
            wx[w] = w == 0 && ini_w[0] ? 64'd0 : w_d[w];      // (M4_FMA's output is not 0 after a reset)
            for (int b = 0; b < NW; b++) if (b != w) wx[w] = wx[w] ^ wb[b][w];
        end
    // the write addresses: registers of their own (= w_t) for each copy, in the FPGA for each read
    // port of a copy with its array (Vivado run 29: one bit drove 762 pins; M4_EXU's RC)
`ifdef M4_ASIC
    localparam int RC = 1;
`else
    localparam int RC = 3;
`endif
    // after a reset every register written, so that the copies agree, then 0 in it (M4_EXU's ini): the
    // addresses here, the writes a cycle later (ini_w), as w_tn's
    logic                    ini, ini2;
    logic [TAGW-1:0]         ini_t;
    logic [NW-1:0][TAGW-1:0] w_ta;
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin ini <= 1'b1; ini2 <= 1'b0; ini_t <= '0; ini_w <= '0; end
        else begin
            ini_w <= {{NW-1{ini && !ini2}}, ini};
            if (ini) begin
                ini_t <= ini_t + TAGW'(1);
                if (ini_t == TAGW'(NREG - 1)) begin ini_t <= '0; ini2 <= 1'b1; ini <= !ini2; end
            end
        end
    always_comb for (int w = 0; w < NW; w++) w_ta[w] = ini ? ini_t : w_tn[w];
    for (genvar g = 0; g < 3; g++) begin : g_cp
        for (genvar b = 0; b < NW; b++) begin : g_bk
          for (genvar c = 0; c < (g < 2 ? RC : 1); c++) if (3*g + c < NR || g == 2) begin : g_c
            (* keep = "true" *) logic [TAGW-1:0] wa;
            always_ff @(posedge clk) wa <= w_ta[b];
            (* ram_style = "distributed" *) logic [63:0] mem [NREG];
            always_ff @(posedge clk) if (w_v[b] || ini_w[b]) mem[wa] <= wx[b];
            if (g < 2) begin : g_rd
                for (genvar j = 0; j < 3; j++) if (3*g + j < NR && c == j % RC) begin : g_on
                    assign rb[3*g + j][b] = mem[ra[3*g + j]];
                end
            end else begin : g_wr
                for (genvar w = 0; w < NW; w++) begin : g_w
                    if (w == b) begin : g_own
                        always_ff @(posedge clk) wb[b][w] <= 64'd0;       // (its own bank: not looked at)
                    end else begin : g_oth
                        always_ff @(posedge clk) wb[b][w] <= mem[w_ta[w]];
`ifndef SYNTHESIS
                        always_ff @(posedge clk) if (rst_n && w_v[w])
                            assert (wb[b][w] == mem[w_t[w]]) else $error("M4_FPC: bank %0d changed under write %0d", b, w);
`endif
                    end
                end
            end
          end
        end
    end

    //-----------------------------------------------------------------------
    // the units, and who is in them
    //-----------------------------------------------------------------------
    typedef struct packed {
        logic            wr, fi;                 // writes an FP register; its result goes to fid
        logic [TAGW-1:0] dst;
        logic [RW-1:0]   rob;
        logic [IDXW-1:0] ix;
    } tg_t;
    logic [6:0]     av;                          // av[i]: the µop at t + i is there
    tg_t  [6:0]     at;
    logic [3:0]     bv;
    tg_t  [3:0]     bt;
    logic           fma_v, msc_v, ds_v, ds_kill, ds_busy, ds_rdy, ds_go, hls;
    tg_t            dt;                          // the divide's
    logic           dk;
    logic [63:0]    fma_d, fma_q, msc_d, msc_q;
    logic [4:0]     fma_qfl, msc_qfl;
    fq_t            ua, ub;
    logic [2:0][63:0] oa;
    logic [1:0][63:0] ob;

    // the operands: what the last stages give now, what is written now, the registers
    logic [NR-1:0][63:0] op;
    always_comb
        for (int r = 0; r < NR; r++) begin
            logic [63:0] x;
            logic [4:0]  h;
            x    = rb[r][0] ^ rb[r][1] ^ rb[r][2];
            h[0] = av[5] && at[5].wr && at[5].dst == ra[r];
            h[1] = bv[2] && bt[2].wr && bt[2].dst == ra[r];
            for (int w = 0; w < NW; w++) h[2 + w] = w_v[w] && w_t[w] == ra[r];
            op[r] = ({64{~|h}} & x) | ({64{h[0]}} & fma_d) | ({64{h[1]}} & msc_d)
                  | ({64{h[2]}} & w_d[0]) | ({64{h[3]}} & w_d[1]) | ({64{h[4]}} & w_d[2]);
        end
    (* ram_style = "distributed" *) logic [63:0] ifd [EF];
    (* ram_style = "distributed" *) logic [63:0] fid [8];
    (* ram_style = "distributed" *) logic [63:0] fsd [1 << SQI];
    always_ff @(posedge clk) begin
        if (i_v)            ifd[i_idx]        <= i_d;
        if (bv[3] && bt[3].fi) fid[bt[3].ix[2:0]] <= msc_q;
        if (ub.st)          fsd[ub.sq]        <= ob[1];             // (its µop dropped: nobody reads it before it is written again)
    end
    assign fi_d = fid[fi_a];
    assign sd_d = fsd[sd_a];

    always_ff @(posedge clk) begin
        ua <= fa; ub <= fb;
        ub.st <= fb_v && fb.st;
        oa[0] <= fa.fk == FK_IF ? ifd[fai] : op[0];
        oa[1] <= op[1];
        oa[2] <= op[2];
        ob[0] <= fb.fk == FK_IF ? ifd[fbi] : fb.use_[0] ? op[3] : 64'(fb.src[0]);
        ob[1] <= op[4];
    end

    M4_FPU u_fpu (
        .clk(clk), .rst_n(rst_n),
        .fma_v(fma_v), .in_op(ua.op), .in_fmt(ua.fmt), .in_dfmt(ua.dfmt), .in_rm(ua.rm), .in_isg(ua.isg), .in_iw(ua.iw),
        .in_a(oa[0]), .in_b(oa[1]), .in_c(oa[2]),
        .msc_v(msc_v), .ds_v(ds_v), .bx_op(ub.op), .bx_fmt(ub.fmt), .bx_rm(ub.rm), .bx_isg(ub.isg), .bx_iw(ub.iw),
        .bx_a(ob[0]), .bx_b(ob[1]),
        .ds_kill(ds_kill), .ds_busy(ds_busy), .ds_rdy(ds_rdy), .ds_go(ds_go),
        /* verilator lint_off PINCONNECTEMPTY */
        .fma_dv(), .fma_dfl(), .fma_qv(), .msc_dv(), .msc_dfl(), .msc_qv(),
        /* verilator lint_on PINCONNECTEMPTY */
        .fma_d(fma_d), .fma_q(fma_q), .fma_qfl(fma_qfl),
        .msc_d(msc_d), .msc_q(msc_q), .msc_qfl(msc_qfl)
    );

    assign fma_v = av[0];
    assign msc_v = bv[0];
    assign dk      = dsb && kn(dt.rob);
    assign ds_kill = dk;
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin av <= '0; bv <= '0; ds_v <= 1'b0; dsb <= 1'b0; ds_go <= 1'b0; hla <= 1'b0; hls <= 1'b0; end
        else begin
            av[0] <= fa_v && !yk(fa.rob);
            for (int i = 0; i < 6; i++) av[i+1] <= av[i] && !kn(at[i].rob);
            if (ds_go && !dk) av[2] <= 1'b1;             // (in the place of t + 1: free, as fma_v was 0)
            // (a register: it goes to all of M4_FMA's second stage. No M4_FMA operation in the cycle before)
            ds_go <= ds_rdy && !fma_v && !ds_go && !dk;
            bv[0] <= fb_v && !fb.st && !fb_ds && !yk(fb.rob);
            for (int i = 0; i < 3; i++) bv[i+1] <= bv[i] && !kn(bt[i].rob);
            // the divide: busy from its grant to its place in M4_FMA, or its kill (in RF: yk)
            ds_v  <= fb_v && fb_ds && !yk(fb.rob);
            if (|(gntb & ds))                              dsb <= 1'b1;
            else if (fb_v && fb_ds)                        dsb <= !yk(fb.rob);
            else if (ds_go || dk)                          dsb <= 1'b0;
            hla <= ds_rdy && fma_v && !hls;
            hls <= ds_rdy && !ds_go && !dk;
        end
    always_ff @(posedge clk) begin
        at[0] <= '{wr: fa.wr, fi: 1'b0, dst: fa.dst, rob: fa.rob, ix: fa.ix};
        for (int i = 0; i < 6; i++) at[i+1] <= at[i];
        if (ds_go) at[2] <= dt;
        bt[0] <= '{wr: fb.wr, fi: fb.fk == FK_FI, dst: fb.dst, rob: fb.rob, ix: fb.ix};
        for (int i = 0; i < 3; i++) bt[i+1] <= bt[i];
        if (fb_v && fb_ds) dt <= '{wr: fb.wr, fi: 1'b0, dst: fb.dst, rob: fb.rob, ix: fb.ix};
    end

    // the wakes: seen by the selection a cycle later
    assign wv = {l_v, bv[0] && bt[0].wr, av[3] && at[3].wr};
    assign wt = {l_t, bt[0].dst, at[3].dst};
    // the writes
    assign w_v = {l_v, bv[3] && bt[3].wr, av[6] && at[6].wr};
    assign w_t = {l_t, bt[3].dst, at[6].dst};
    assign w_tn = {l_tn, bt[2].dst, at[5].dst};
    assign w_d = {l_d, msc_q, fma_q};
    // the other halves
    assign x0_v   = bv[1] && bt[1].fi;
    assign x0_idx = bt[1].ix;
    assign x1_v   = fb_v && fb.st;
    assign x1_idx = fb.ix;
    // completion: the result and the flags are written in the next cycle, before the µop can commit
    // (FP to integer: by its integer half)
    assign c_v   = {bv[2] && !bt[2].fi, av[5]};
    assign c_rob = {bt[2].rob, at[5].rob};

    //-----------------------------------------------------------------------
    // the flags
    //-----------------------------------------------------------------------
    (* ram_style = "distributed" *) logic [4:0] fla [1 << RW];
    (* ram_style = "distributed" *) logic [4:0] flb [1 << RW];
    logic [W-1:0][4:0] cf;
    logic              cd;
    always_ff @(posedge clk) begin
        if (av[6]) fla[at[6].rob] <= fma_qfl;
        if (bv[3]) flb[bt[3].rob] <= msc_qfl;
        for (int k = 0; k < W; k++) begin
            logic [RW-1:0] a;
            a = cmt_p + RW'(k);
            cf[k] <= ({5{cmt_v[k] & cmt_ff[k][0]}} & fla[a]) | ({5{cmt_v[k] & cmt_ff[k][1]}} & flb[a]);
        end
        ff_set <= cf[0] | cf[1] | cf[2];
    end
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin cd <= 1'b0; ff_we <= 1'b0; ff_dirty <= 1'b0; end
        else begin
            cd       <= |(cmt_v & cmt_wf);
            ff_we    <= |cf;
            ff_dirty <= cd || (|cf);
        end

`ifdef M4_TRACE
    assign tr_wv = w_v;
    assign tr_wt = w_t;
    assign tr_wd = w_d;
`endif

`ifdef M4_FDEBUG
    int fcyc = 0;
    always_ff @(posedge clk) begin
        fcyc <= fcyc + 1;
        if (d_tk) for (int b = 0; b < W; b++) if (|d_ps[b]) $display("%0d FD b%0d e%0d op %0d rob %0d ix %0d sq %0d st %b fk %0d wr %b dst %0d use %b src %0d %0d %0d rs %b", fcyc, b, d_idx[b],
            nq[b].op, nq[b].rob, nq[b].ix, nq[b].sq, nq[b].st, nq[b].fk, nq[b].wr, nq[b].dst, nq[b].use_, nq[b].src[0], nq[b].src[1], nq[b].src[2], nrs[b]);
        if (|gnta) $display("%0d GA rob %0d", fcyc, ga.rob);
        if (|gntb) $display("%0d GB rob %0d st %b", fcyc, gb.rob, gb.st);
        for (int w = 0; w < 3; w++) if (w_v[w]) $display("%0d FW%0d t %0d d %h", fcyc, w, w_t[w], w_d[w]);
        if (|c_v) $display("%0d FC %b rob %0d %0d", fcyc, c_v, c_rob[0], c_rob[1]);
        if (x0_v || x1_v) $display("%0d FX %b %0d %0d", fcyc, {x1_v, x0_v}, x0_idx, x1_idx);
        if (kv || kf) $display("%0d FK %b%b r %0d nb %0d", fcyc, kv, kf, kr, knb);
        if (ds_v || ds_rdy || ds_go || dk) $display("%0d DS v %b rdy %b go %b kill %b hla %b rob %0d dsb %b", fcyc, ds_v, ds_rdy, ds_go, dk, hla, dt.rob, dsb);
    end
`endif
`ifndef SYNTHESIS
    always_ff @(posedge clk) if (rst_n) begin
        if (ds_v && ds_busy)              $error("M4_FPC: a divide given to M4_FDS while it is busy");
        if (ds_go && av[1])               $error("M4_FPC: a divide's result in a place that is taken");
        if (d_tk) for (int b = 0; b < W; b++) begin
            if ((|d_ps[b]) && !(|lo[b*EB +: EB])) $error("M4_FPC: dispatch into a full bank");
            if (!$onehot0(d_ps[b]))       $error("M4_FPC: two uops into a bank");
        end
    end
`endif
endmodule : M4_FPC
