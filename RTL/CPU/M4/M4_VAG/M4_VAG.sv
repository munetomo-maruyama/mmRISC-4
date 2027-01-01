`timescale 1ns/1ps
//---------------------------------------------------------------------------
// M4_VAG : the addresses of the vector loads and stores, before they commit (P2 V2; Plan/P2.md 8.4)
//
// M4_VFE gives each one here when it has looked at it (in_*): unit stride, whole registers or a mask,
// so its bytes are one range, at most 256 in 2 pages.
//
//   G1   its first byte (vstart counted), how many bytes
//   G2   the last one's offset, the second page
//   T    the pages, one a cycle, from a TLB of 4 entries of its own, filled from the DTLB through the
//        store pipe's second look-up (vt_*; M4_MMU asked if it is not there either)
//   then its entry of M4_VLSU's table (a_*) and its completion in the ROB (c_*, held until c_rdy)
//
// An exception (misaligned elements, a page or access fault; a device is one too, there are no uncached
// vector accesses): with its address (f_*) until the flush; nothing is taken after it. A fault in the
// second page is reported with vstart as it was and nothing done (the specification allows it: all of the
// instruction is done again).
//   Masked, only an active element makes one. The mask is known when all before it is done: so with an
//   exception possible it waits until it is the oldest, with the unit empty (alone), and looks at its
//   elements one after the other (W, S1, S2). If none faults, what is behind the page's end or before the
//   next one's is left out (n_*: vl and vstart for M4_VSEQ).
//   vle<w>ff.v (P2 V4): as a load. If an exception is possible it looks at its elements likewise, masked or not; one
//   that faults and is not element 0 makes vl shorter (fr_vl) instead
//---------------------------------------------------------------------------
module M4_VAG
    import M4_PKG::*;
#(
    parameter int PAW  = 40,
    parameter int VLEN = 256,
    parameter int RW   = 6,
    parameter int PW   = 5                       // a pointer of M4_VFE's queue
)(
    input  logic             clk,
    input  logic             rst_n,
    // from M4_VFE
    input  logic             in_v,
    output logic             in_rdy,
    input  logic [PW-1:0]    in_e,
    input  logic [RW-1:0]    in_rob,
    input  logic             in_st,
    input  logic             in_vm,
    input  logic             in_ff,              // vle<w>ff.v
    input  logic [1:0]       in_sew,
    input  logic [$clog2(VLEN):0]   in_vl,
    input  logic [$clog2(VLEN)-1:0] in_vst,
    input  logic [63:0]      in_x,
    // the cycle after a restore or a flush; the queue's oldest and tail
    input  logic             kq,
    input  logic [PW-1:0]    ip,
    input  logic [PW-1:0]    tail,
    input  logic             alone,              // the unit is empty but for the oldest instruction
    output logic [$clog2(VLEN)-1:0] m_i,         // v0's bit, 2 cycles later
    input  logic             m_b,
    // how the data side is translated (M4_CORE's registers)
    input  logic             tr,
    input  logic             sv,
    input  logic             um,
    input  logic             sum,
    input  logic             mxr,
    input  logic             tlb_fl,
    output logic             vt_v,               // a page asked for, held until vt_done
    output logic [63:12]     vt_vpn,
    output logic [RW-1:0]    vt_rob,
    input  logic             vt_done,
    input  logic [VA-1:12]   vt_dvpn,            // (the page answered)
    input  logic [PAW-1:12]  vt_ppn,
    input  logic [6:0]       vt_perm,
    // a page for M4_VELS (P2 V4), when nothing is here: held until pg_ok, then it with its fault
    input  logic             pg_v,
    input  logic             pg_st,
    input  logic [63:12]     pg_vpn,
    output logic             pg_ok,
    output logic [PAW-1:12]  pg_ppn,
    output logic [1:0]       pg_flt,
    // vle<w>ff.v: it is done, and vl after it
    output logic             fr_v,
    output logic [$clog2(VLEN):0] fr_vl,
    // M4_VLSU's table
    output logic             a_v,
    output logic             a_none,
    output logic             a_vm,
    output logic [PAW-1:12]  a_p0,
    output logic [PAW-1:12]  a_p1,
    output logic [11:0]      a_off,
    output logic [7:0]       a_rem,
    // vl and vstart for M4_VSEQ, if they are others, until n_clr
    output logic             n_v,
    output logic [$clog2(VLEN):0]   n_vl,
    output logic [$clog2(VLEN)-1:0] n_vst,
    input  logic             n_clr,
    // the completion; the exception
    output logic             c_v,
    input  logic             c_rdy,
    output logic             c_exc,
    output logic [4:0]       c_cause,
    output logic [RW-1:0]    c_rob,
    output logic             f_v,
    output logic [RW-1:0]    f_rob,
    output logic [63:0]      f_va
);
    localparam int VW = $clog2(VLEN);
    typedef struct packed { logic [PW-1:0] e; logic [RW-1:0] rob; logic st, vm, ff; logic [1:0] sew; logic [VW:0] vl; logic [VW-1:0] vst; logic none; } id_t;
    function automatic logic gone(input logic [PW-1:0] e, input logic [PW-1:0] i, input logic [PW-1:0] t);    // dropped
        return PW'(e - i) >= PW'(t - i);
    endfunction
    logic            hold;                       // nothing moves
    assign hold = kq;                            // (in the restore's own cycle M4_VFE still gives one: it may stay)

    //-----------------------------------------------------------------------
    // G1, G2
    //-----------------------------------------------------------------------
    logic            g1_v, g2_v, g2_go, t_go, t_v;
    id_t             g1, g2, t;
    logic [63:0]     g1_x, g2_a, t_a;
    logic [VW-1:0]   g1_s;                       // vstart's bytes
    logic [VW-1:0]   g1_n, g2_n;                 // the bytes after the first one
    assign in_rdy = !g1_v;                       // (one in two cycles: M4_VFE's go does not wait for what T does)
    assign g2_go  = !g2_v || t_go;
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin g1_v <= 1'b0; g2_v <= 1'b0; end
        else if (kq) begin
            if (gone(g1.e, ip, tail)) g1_v <= 1'b0;
            if (gone(g2.e, ip, tail)) g2_v <= 1'b0;
        end else begin
            g1_v <= in_v || (g1_v && !g2_go);
            g2_v <= g1_v || (g2_v && !t_go);
        end
    always_ff @(posedge clk) if (!hold) begin
        if (in_rdy) begin
            g1   <= '{e: in_e, rob: in_rob, st: in_st, vm: in_vm, ff: in_ff, sew: in_sew, vl: in_vl, vst: in_vst, none: {1'b0, in_vst} >= in_vl};
            g1_x <= in_x;
            g1_s <= VW'(in_vst << in_sew);
            g1_n <= VW'((in_vl - {1'b0, in_vst}) << in_sew) - VW'(1);
        end
        if (g2_go) begin
            g2 <= g1; g2_a <= g1_x + 64'(g1_s); g2_n <= g1_n;
        end
    end

    //-----------------------------------------------------------------------
    // T
    //-----------------------------------------------------------------------
    logic [VW-1:0]   t_n;
    logic            t_cr, t_ma, pg;             // it goes on in a second page; misaligned; the page looked up
    logic [63:12]    t_p1;                       // the second page
    logic [1:0]      flt0, flt1;                 // {an access fault, a page fault}
    logic [PAW-1:12] pp0, pp1;
    typedef enum logic [3:0] { T_LK, T_AN, T_W, T_S0, T_S1, T_S2, T_S3, T_F } ts_t;
    ts_t             s;
    // the 4 entries
    logic [3:0]      ev;
    logic [1:0]      en;
    logic [VA-1:12]  evp [4];
    logic [PAW-1:12] epp [4];
    logic [6:0]      epm [4];
    logic [63:12]    lp;                         // the page looked up (a register)
    logic            pg_a, pg_q;                 // M4_VELS's is taken into it; is in it
    logic [3:0]      eh;
    logic [PAW-1:12] l_pp;
    logic [6:0]      l_pm;
    logic [1:0]      l_nc, l_ft;
    logic            l_ok;
    assign l_nc = sv ? {1'b0, !(&lp[63:VA-1]) && (|lp[63:VA-1])} : {|lp[63:32], 1'b0};      // (as M4_CORE's va_nc)
    always_comb begin
        l_pp = '0; l_pm = '0;
        for (int i = 0; i < 4; i++) begin
            eh[i] = ev[i] && evp[i] == lp[VA-1:12];
            if (eh[i]) begin l_pp = l_pp | epp[i]; l_pm = l_pm | epm[i]; end
        end
        if (!tr) l_pp = lp[PAW-1:12];
        l_ft = tr ? tlb_chk(l_pm, 1'b0, pg_q ? pg_st : t.st, um, sum, mxr) : 2'd0;
        if (uncached(l_pp[39:31])) l_ft = l_ft == 2'b00 ? 2'b10 : l_ft;
        if (|l_nc) l_ft = l_nc;
        l_ok = !tr || (|eh) || (|l_nc);
    end
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin pg_a <= 1'b0; pg_q <= 1'b0; end
        else        begin pg_a <= pg_v && !pg_ok; pg_q <= pg_a && !pg_ok; end
    assign pg_ok  = pg_q && l_ok; assign pg_ppn = l_pp; assign pg_flt = l_ft;
    assign vt_v   = (pg_q || (t_v && s == T_LK && !t.none && !hold)) && !l_ok && !vt_done;
    assign vt_vpn = lp; assign vt_rob = t.rob;
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n)      begin ev <= '0; en <= '0; end
        else if (tlb_fl) ev <= '0;
        else if (vt_done) begin
            for (int i = 0; i < 4; i++) if (ev[i] && evp[i] == vt_dvpn) ev[i] <= 1'b0;   // (never twice)
            ev[en] <= 1'b1; en <= en + 2'd1;
        end
    always_ff @(posedge clk) if (vt_done) begin evp[en] <= vt_dvpn; epp[en] <= vt_ppn; epm[en] <= vt_perm; end

    // the outcome (T_AN): exceptions possible; for a masked one by the elements
    logic            x_any;
    logic [VW:0]     i;                          // the element
    logic [12:0]     ea;                         // its address in the first page (or, with bit 12, the second)
    logic            i_x;                        // it would fault
    logic [1:0]      i_f;
    logic            xq;                         // (T_S3) it does, being active; its address, its fault
    logic [12:0]     eq;
    logic [1:0]      fq;
    logic [VW:0]     c0;                         // the elements in the first page
    logic [63:0]     fa;
    logic [PW-1:0]   n_e, c_e;                   // whose n_vl it is, whose completion
    logic [VW:0]     iq;                         // (T_S3) the element
    logic            fh, fs;                     // vle<w>ff.v ends at iq (T_F); now
    logic            ans, bad;                   // the end: without, with an exception
    assign x_any = !t.none && (t_ma || (|flt0) || (t_cr && (|flt1)));
    assign m_i   = i[VW-1:0];
    assign ea    = {1'b0, t_a[11:0]} + 13'(VW'(i - {1'b0, t.vst}) << t.sew);
    assign i_f   = ea[12] ? flt1 : flt0;
    assign i_x   = t_ma || (|i_f);
    assign c0    = (VW+1)'((13'h1000 - {1'b0, t_a[11:0]}) >> t.sew);
    assign ans   = t_v && !hold && (!c_v || c_rdy) && ((s == T_AN && !x_any) || s == T_F);       // (f_v: neither)
    assign bad   = t_v && !hold && !f_v && (!c_v || c_rdy) && ((s == T_AN && x_any && t.vm && !t.ff) || (s == T_S3 && xq && !fs));
    assign fs    = t.ff && iq != '0;
    assign fr_v  = ans && t.ff;
    assign fr_vl = fh ? iq : t.vl;
    assign t_go  = !t_v || ans;                  // (T takes the next one)
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin t_v <= 1'b0; s <= T_LK; pg <= 1'b0; f_v <= 1'b0; n_v <= 1'b0; c_v <= 1'b0; end
        else begin
            if (n_clr || (kq && gone(n_e, ip, tail))) n_v <= 1'b0;
            if (c_rdy || (kq && gone(c_e, ip, tail))) c_v <= 1'b0;
            if (kq) begin
                if (gone(t.e, ip, tail)) begin t_v <= 1'b0; s <= T_LK; pg <= 1'b0; f_v <= 1'b0; end
            end else begin
                if (t_go) begin t_v <= g2_v; s <= T_LK; pg <= 1'b0; end
                else if (!f_v)
                    case (s)
                        T_LK: if (t.none) s <= T_AN;
                              else if (l_ok) begin pg <= 1'b1; if (pg || !t_cr) s <= T_AN; end
                        T_AN: if (x_any && (!t.vm || t.ff)) s <= T_W;
                        T_W:  if (alone && ip == t.e) s <= T_S0;
                        T_S0: s <= T_S1;
                        T_S1: s <= T_S2;                                    // (v0's bit is read)
                        T_S2: s <= T_S3;
                        T_S3: if (xq ? fs : i == t.vl) s <= T_F; else if (!xq) s <= T_S0;
                        default: ;
                    endcase
                if (ans || bad) c_v <= 1'b1;
                if (bad) f_v <= 1'b1;
                if (ans && s == T_F) n_v <= 1'b1;
            end
        end
    always_ff @(posedge clk) begin
        if (t_go && !hold) begin
            t <= g2; t_a <= g2_a; t_n <= g2_n; lp <= pg_a ? pg_vpn : g2_a[63:12];
            t_cr <= ({1'b0, g2_a[11:0]} + 13'(g2_n)) > 13'hfff;
            t_p1 <= g2_a[63:12] + 52'd1;
            t_ma <= (g2.sew[0] && g2_a[0] && !g2.sew[1]) || (g2.sew == 2'd2 && (|g2_a[1:0])) || (g2.sew == 2'd3 && (|g2_a[2:0]));
        end
        if (s == T_LK && !(t_go && !hold)) begin
            if (l_ok && !hold) lp <= t_p1;
            if (!pg) begin pp0 <= l_pp; flt0 <= l_ft; end
            else     begin pp1 <= l_pp; flt1 <= l_ft; end
        end
        if (s == T_W)  i <= {1'b0, t.vst};
        if (!hold && s == T_S3) fh <= xq; else if (s == T_LK) fh <= 1'b0;
        if (s == T_S2 && !hold) begin i <= i + (VW+1)'(1); xq <= (m_b || t.vm) && i_x; iq <= i; eq <= ea; fq <= i_f; end
        if (!c_v || c_rdy) begin
            logic [1:0] fl;
            fl = s == T_S3 ? fq : (|flt0) ? flt0 : flt1;
            c_rob   <= t.rob; c_e <= t.e; c_exc <= bad;
            c_cause <= t_ma ? (t.st ? 5'd6 : 5'd4) : fl[1] ? (t.st ? 5'd7 : 5'd5) : (t.st ? 5'd15 : 5'd13);
        end
        if (bad) begin f_rob <= t.rob; f_va <= fa; end
        if (ans && s == T_F) begin
            n_vl <= t.vl; n_vst <= t.vst; n_e <= t.e;
            if (t_ma || (|flt0 && (!t_cr || |flt1 || fh))) begin n_vl <= '0; n_vst <= '0; end
            else if (|flt0) n_vst <= t.vst + VW'(c0);
            else if (t_cr)  n_vl  <= {1'b0, t.vst} + c0;
        end
    end
    // the address of the exception: the element's, or the first byte that faults
    assign fa = s == T_S3 ? {eq[12] ? t_p1 : t_a[63:12], eq[11:0]} : (t_ma || (|flt0)) ? t_a : {t_p1, 12'd0};

    // the table's entry. (T_F: a page that nobody reads is left out)
    always_comb begin
        a_v    = ans || bad;                     // (a bad one's entry goes with the flush)
        a_vm   = t.vm;
        a_p0   = pp0; a_p1 = pp1;
        a_off  = t_a[11:0]; a_rem = t_n;
        a_none = t.none || bad;
        if (s == T_F) begin
            if (t_ma || (|flt0 && (!t_cr || |flt1 || fh))) a_none = 1'b1;
            else if (|flt0) begin a_p0 = pp1; a_off = 12'd0; a_rem = t_n - 8'(13'h1000 - {1'b0, t_a[11:0]}); end
            else            a_rem = 8'(12'hfff - t_a[11:0]);
        end
    end
endmodule : M4_VAG
