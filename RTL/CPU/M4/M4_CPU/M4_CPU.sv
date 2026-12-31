`timescale 1ns/1ps
//---------------------------------------------------------------------------
// M4_CPU : mmRISC-4's core with its memory side (P1 S2.2): M4_CORE, the miss
//          handlers of the I$ / ITLB (M4_IMISS) and of the D$ (M4_DMISS: the
//          D$ written back), the L2 with the arbiter in front of it (M4_L2).
//          Memory on AXI4 (64 bits, bursts of 8 words, one read and one
//          write at a time). S3.2: M4_MMU, the L2 TLB and Sv39's walker, which reads
//          the tables through M4_DMISS.
//          S2.3: atomics, fence / fence.i (M4_SER in the core), uncached
//          accesses (outside 0x8000_0000 .. 0xffff_ffff) on a port of
//          their own (u_*: M4_UC), one at a time, in program order. S3.3: the CLINT and
//          the PLIC are on it (M4_MMIO), what is not theirs goes outside.
//---------------------------------------------------------------------------
module M4_CPU
    import M4_PKG::*;
#(
    parameter logic [VA-1:1] RESET_PC = 38'h4000_0000,    // 0x8000_0000
    parameter int PAW     = 40,
    parameter int L2_SIZE = 512 * 1024,
    parameter int L2_WAYS = 8,
    parameter int NVL     = 2,                    // the vector unit's lanes (0: no vectors; P2 V1.3)
    parameter int TICK    = 1                     // the cycles of a step of mtime
)(
    input  logic               clk,
    input  logic               rst_n,
    // ---- memory (AXI4: INCR, 8 beats of 8 bytes, every byte written)
    output logic               m_arvalid,
    input  logic               m_arready,
    output logic [PAW-1:0]     m_araddr,
    input  logic               m_rvalid,
    output logic               m_rready,
    input  logic [63:0]        m_rdata,
    output logic               m_awvalid,
    input  logic               m_awready,
    output logic [PAW-1:0]     m_awaddr,
    output logic               m_wvalid,
    input  logic               m_wready,
    output logic [63:0]        m_wdata,
    output logic               m_wlast,
    input  logic               m_bvalid,
    output logic               m_bready,
    // ---- the uncached accesses: held until u_done (with it, a read's 8 bytes around the address)
    output logic               u_v,
    output logic               u_we,
    output logic [PAW-1:0]     u_addr,
    output logic [1:0]         u_size,
    output logic [7:0]         u_be,
    output logic [63:0]        u_wdata,
    input  logic               u_done,
    input  logic [63:0]        u_rdata,
    // ---- the platform's interrupts, the PLIC's sources 1 .. 31 (levels, registers of this clock)
    input  logic [31:1]        ext_irq,
    // ---- debug (P1 S3.4): the Debug Module (RTL/CPU/DBG) outside
    input  logic               hart_haltreq,
    input  logic               hart_resethaltreq,
    input  logic               hart_resumereq,       // a pulse
    output logic               hart_halted,
    output logic               hart_running,
    output logic               hart_resumed,         // a pulse
    input  logic               reg_req,              // a pulse
    input  logic               reg_wr,
    input  logic [15:0]        reg_regno,
    input  logic               reg_size64,
    input  logic [63:0]        reg_wdata,
    output logic               reg_ack,              // a pulse
    output logic [63:0]        reg_rdata,
    output logic               reg_err,
    input  logic               bm_req,               // a pulse
    input  logic               bm_wr,
    input  logic [PAW-1:0]     bm_addr,
    input  logic [1:0]         bm_size,
    input  logic [63:0]        bm_wdata,
    output logic               bm_ack,               // a pulse
    output logic [63:0]        bm_rdata,
    output logic [2:0]         bm_err,
    // ---- events (the PMU's: S3)
    output logic               ev_l2_req,
    output logic               ev_l2_miss,
    output logic               ev_l2_evict,
    output logic               ev_tlb_miss,      // a page the L2 TLB does not have; an entry of the tables read (S3.2)
    output logic               ev_pt,
    // ---- observation (M4_CORE's)
    output logic [2:0]         obs_cmt_v,
    output logic [2:0][VA-1:1] obs_cmt_pc,
    output logic [2:0]         obs_wb_v,
    output logic [2:0][63:0]   obs_wb_d
`ifdef M4_TRACE
    ,
    input  logic [39:6]        sim_uc_line,   // the bench's tohost: not cached
    input  logic [3:0]         sim_irq,       // the bench's interrupts beside the CLINT's and the PLIC's: {S ext., M ext., M timer, M soft.}
    // ---- the commit-trace port (3 slots, program order, a prefix)
    output logic [2:0]         tr_v,
    output logic [2:0][63:0]   tr_pc,
    output logic [2:0][31:0]   tr_insn,
    output logic [2:0]         tr_trap,
    output logic [2:0][63:0]   tr_cause,
    output logic [2:0]         tr_wr,
    output logic [2:0]         tr_fp,
    output logic [2:0][4:0]    tr_rd,
    output logic [2:0][63:0]   tr_val,
    output logic [2:0]         tr_st,         // a store: its address, data (low bytes), size
    output logic [2:0][63:0]   tr_st_addr,
    output logic [2:0][63:0]   tr_st_data,
    output logic [2:0][1:0]    tr_st_size,
    output logic               tr_kv,         // a take-back (a load not a hit)
    output logic               tr_dmiss,      // a miss requested
    output logic               tr_restore,    // a misprediction's restore (counted by the bench)
    output logic               tr_train,      // a training (TAGE or the BTB)
    output logic [1:0]         tr_tdrop,      // branches not trained (the queue full)
    output logic               tr_xcap,       // an x0 µop into M4_X0
    output logic               tr_xmdu,       // ... into M4_MDU
    output logic [2:0]         tr_xkill,      // x0 µops dropped (a restore or flush)
    output logic               tr_xwait,      // M4_MDU's write held back by a fixed-latency µop
    output logic               tr_vv,         // the vector registers after the tr_vn-th vector instruction (P2 V1.3): taken
    output logic [31:0]        tr_vn,         // when the vector unit is empty after some
    output logic [31:0][255:0] tr_vrf
`endif
);
    logic               miss_v, miss_tlb, miss_done;
    logic [VA-1:1]      miss_pc;
    logic               icf_v, rt_v, tl_v;
    logic [1:0]         icf_way, rt_way;
    logic               rt_all;
    logic               at_v, at_w, at_done, cl_v, cl_done, iv_v, iv_done, ul_v, ul_done, us_v, us_done;
    logic [3:0]         at_op;
    logic [39:3]        at_pa, us_pa;
    logic [7:0]         at_be, us_be;
    logic [63:0]        at_data, at_q, ul_data, us_data;
    logic [39:0]        ul_pa;
    logic [1:0]         ul_size;
    logic [7+IXB:0]     icf_addr;
    logic [127:0]       icf_d;
    logic [5+IXB:0]     rt_idx;
    logic [28:0]        rt_d;
    logic [4:0]         tl_idx;
    logic [62:0]        tl_d;
    logic [39:12]       miss_ppn, tl_ppn;
    logic [43:0]        satp_ppn;
    logic               satp_sv, tlb_fk, d_hm, f_hm, pm_m;
    logic [39:12]       pm_pg;
    logic [2:0]         pm_deny;
    logic               tlb_fl, da_v, da_done, iw_v, iw_done, pt_v, pt_done;
    logic [VA-1:12]     da_vpn, iw_vpn;
    logic [6:0]         tl_perm;
    logic [39:3]        pt_pa;
    logic [63:0]        pt_q;
    logic               dm_v, dm_take, dm_done, dm_soon;
    logic [39:6]        dm_pa;
    logic               dcw_v, dtw_v, dtw_valid;
    logic [2:0]         dcw_way, dtw_way;
    logic [8:0]         dcw_addr;
    logic [7:0]         dcw_be;
    logic [63:0]        dcw_data;
    logic [5:0]         dtw_set;
    logic [27:0]        dtw_ppn;
    logic               dr_v, dr_take, dr_done;
    logic [39:3]        dr_pa;
    logic [7:0]         dr_be;
    logic [63:0]        dr_data;

    logic [3:0]         irqs;                     // {S external, M external, M timer, M software}
    logic [63:0]        mtime;
    logic               c_v, c_done, p_ms, p_mt, p_me, p_se;
    logic [63:0]        c_rdata;
`ifdef M4_TRACE
    assign irqs = {p_se, p_me, p_mt, p_ms} | sim_irq;
`else
    assign irqs = {p_se, p_me, p_mt, p_ms};
`endif

    logic               ev_ti, ev_wk, i_v, i_rdy, d_v, d_rdy;
    // the vector unit's loads and stores (P2 V2)
    logic               pb_v, pb_st, pb_rdy, pb_done, d_ok, v_v, v_we, v_full, v_rdy, v_wpop, rv_v;
    logic [39:6]        pb_line, v_line, d_line;
    logic [1:0]         v_b0, v_b1;
    logic [127:0]       v_wd, rv_d;
    logic [15:0]        v_wbe;
    logic [6:0]         ev_mem;
    assign ev_mem = {ev_wk, ev_ti, ev_tlb_miss, ev_l2_miss, ev_l2_req, d_v && d_rdy, i_v && i_rdy};

    logic               dbg_m, dbg_mem_wr;       // debug mode; the debugger wrote memory
    logic [2:0][31:0]   dbg_i;                   // the instructions to run in it
    M4_CORE #(.RESET_PC(RESET_PC), .NVL(NVL)) u_core (
        .clk(clk), .rst_n(rst_n),
        .miss_v(miss_v), .miss_tlb(miss_tlb), .miss_pc(miss_pc), .miss_ppn(miss_ppn), .miss_done(miss_done),
        .icf_v(icf_v), .icf_way(icf_way), .icf_addr(icf_addr), .icf_d(icf_d),
        .rt_v(rt_v), .rt_way(rt_way), .rt_all(rt_all), .rt_idx(rt_idx), .rt_d(rt_d), .tl_v(tl_v), .tl_idx(tl_idx), .tl_d(tl_d),
        .satp_sv(satp_sv), .satp_ppn(satp_ppn), .tlb_fl(tlb_fl), .tlb_fk(tlb_fk), .d_hm(d_hm), .f_hm(f_hm), .pm_pg(pm_pg), .pm_m(pm_m), .pm_deny(pm_deny), .da_v(da_v), .da_vpn(da_vpn), .da_done(da_done), .da_ppn(tl_ppn), .da_perm(tl_perm),
        .dm_v(dm_v), .dm_pa(dm_pa), .dm_take(dm_take), .dm_done(dm_done), .dm_soon(dm_soon),
        .dcw_v(dcw_v), .dcw_way(dcw_way), .dcw_addr(dcw_addr), .dcw_be(dcw_be), .dcw_data(dcw_data),
        .dtw_v(dtw_v), .dtw_valid(dtw_valid), .dtw_way(dtw_way), .dtw_set(dtw_set), .dtw_ppn(dtw_ppn),
        .dr_v(dr_v), .dr_pa(dr_pa), .dr_be(dr_be), .dr_data(dr_data), .dr_take(dr_take), .dr_done(dr_done),
        .at_v(at_v), .at_op(at_op), .at_w(at_w), .at_pa(at_pa), .at_be(at_be), .at_data(at_data), .at_done(at_done), .at_q(at_q),
        .cl_v(cl_v), .cl_done(cl_done), .iv_v(iv_v), .iv_done(iv_done),
        .ul_v(ul_v), .ul_pa(ul_pa), .ul_size(ul_size), .ul_done(ul_done), .ul_data(ul_data),
        .pb_v(pb_v), .pb_line(pb_line), .pb_st(pb_st), .pb_rdy(pb_rdy), .pb_done(pb_done), .rd_v(d_v), .rd_line(d_line), .d_ok(d_ok),
        .vq_v(v_v), .v_we(v_we), .v_line(v_line), .v_b0(v_b0), .v_b1(v_b1), .v_full(v_full), .v_rdy(v_rdy), .v_wpop(v_wpop), .v_wd(v_wd), .v_wbe(v_wbe),
        .rv_v(rv_v), .rv_d(rv_d),
        .irq_m_soft(irqs[0]), .irq_m_timer(irqs[1]), .irq_m_ext(irqs[2]), .irq_s_ext(irqs[3]), .mtime(mtime), .ev_mem(ev_mem),
        .hart_haltreq(hart_haltreq), .hart_resethaltreq(hart_resethaltreq), .hart_resumereq(hart_resumereq),
        .hart_halted(hart_halted), .hart_running(hart_running), .hart_resumed(hart_resumed),
        .reg_req(reg_req), .reg_wr(reg_wr), .reg_regno(reg_regno), .reg_size64(reg_size64), .reg_wdata(reg_wdata),
        .reg_ack(reg_ack), .reg_rdata(reg_rdata), .reg_err(reg_err), .dbg_mem_wr(dbg_mem_wr), .dbg_m(dbg_m), .dbg_i(dbg_i),
        .obs_cmt_v(obs_cmt_v), .obs_cmt_pc(obs_cmt_pc), .obs_wb_v(obs_wb_v), .obs_wb_d(obs_wb_d)
`ifdef M4_TRACE
        ,
        .sim_uc_line(sim_uc_line),
        .tr_v(tr_v), .tr_pc(tr_pc), .tr_insn(tr_insn), .tr_trap(tr_trap), .tr_cause(tr_cause), .tr_wr(tr_wr), .tr_fp(tr_fp),
        .tr_rd(tr_rd), .tr_val(tr_val), .tr_st(tr_st), .tr_st_addr(tr_st_addr), .tr_st_data(tr_st_data), .tr_st_size(tr_st_size),
        .tr_kv(tr_kv), .tr_dmiss(tr_dmiss), .tr_restore(tr_restore), .tr_train(tr_train), .tr_tdrop(tr_tdrop), .tr_xcap(tr_xcap),
        .tr_xmdu(tr_xmdu), .tr_xkill(tr_xkill), .tr_xwait(tr_xwait),
        .tr_vv(tr_vv), .tr_vn(tr_vn), .tr_vrf(tr_vrf)
`endif
    );

    // the debugger's memory accesses
    logic               ec_v, ec_done, eu_v, eu_done, e_we;
    logic [PAW-1:0]     e_pa;
    logic [1:0]         e_size;
    logic [7:0]         e_be;
    logic [63:0]        e_data;
    M4_DBM #(.PAW(PAW)) u_dbm (
        .clk(clk), .rst_n(rst_n),
        .bm_req(bm_req), .bm_wr(bm_wr), .bm_addr(bm_addr), .bm_size(bm_size), .bm_wdata(bm_wdata),
        .bm_ack(bm_ack), .bm_rdata(bm_rdata), .bm_err(bm_err), .mem_wr(dbg_mem_wr),
        .ec_v(ec_v), .ec_done(ec_done), .ec_q(pt_q), .eu_v(eu_v), .eu_done(eu_done), .eu_q(ul_data),
        .e_we(e_we), .e_pa(e_pa), .e_size(e_size), .e_be(e_be), .e_data(e_data)
    );
    logic               w_v, w_done, r_v, r_d;
    logic [PAW-1:6]     i_line, w_line;
    logic [2:0]         w_word;
    logic [63:0]        w_data, r_data;
    /* verilator lint_off UNUSEDSIGNAL */
    logic [2:0]         r_word;                   // (both take the words in order)
    /* verilator lint_on UNUSEDSIGNAL */
    M4_IMISS #(.VA(VA), .PAW(PAW)) u_imiss (
        .clk(clk), .rst_n(rst_n),
        .miss_v(miss_v), .miss_tlb(miss_tlb), .miss_pc(miss_pc), .miss_ppn(miss_ppn), .miss_done(miss_done),
        .icf_v(icf_v), .icf_way(icf_way), .icf_addr(icf_addr), .icf_d(icf_d),
        .rt_v(rt_v), .rt_way(rt_way), .rt_all(rt_all), .rt_idx(rt_idx), .rt_d(rt_d), .tl_v(tl_v), .tl_idx(tl_idx), .tl_d(tl_d),
        .iw_v(iw_v), .iw_vpn(iw_vpn), .iw_done(iw_done), .iw_ppn(tl_ppn), .iw_perm(tl_perm),
        .dbg(dbg_m), .dbg_i(dbg_i), .inv_v(iv_v), .inv_done(iv_done),
        .rd_v(i_v), .rd_line(i_line), .rd_rdy(i_rdy), .r_v(r_v && !r_d), .r_data(r_data)
    );
    M4_MMU #(.PAW(PAW)) u_mmu (
        .clk(clk), .rst_n(rst_n), .sv(satp_sv), .satp_ppn(satp_ppn), .fl(tlb_fl), .fk(tlb_fk),
        .d_v(da_v), .d_vpn(da_vpn), .d_m(d_hm), .d_done(da_done), .i_v(iw_v), .i_vpn(iw_vpn), .i_m(f_hm), .i_done(iw_done),
        .a_ppn(tl_ppn), .a_perm(tl_perm), .pm_pg(pm_pg), .pm_m(pm_m), .pm_deny(pm_deny), .pt_v(pt_v), .pt_pa(pt_pa), .pt_done(pt_done), .pt_q(pt_q),
        .ev_i(ev_ti), .ev_wk(ev_wk), .ev_miss(ev_tlb_miss), .ev_pt(ev_pt)
    );
    M4_DMISS #(.PAW(PAW)) u_dmiss (
        .clk(clk), .rst_n(rst_n),
        .ld_v(dm_v), .ld_line(dm_pa), .ld_take(dm_take), .ld_done(dm_done), .ld_soon(dm_soon),
        .dr_v(dr_v), .dr_pa(dr_pa), .dr_be(dr_be), .dr_data(dr_data), .dr_take(dr_take), .st_done(dr_done),
        .at_v(at_v), .at_op(at_op), .at_w(at_w), .at_pa(at_pa), .at_be(at_be), .at_data(at_data), .at_done(at_done), .at_q(at_q),
        .pt_v(pt_v), .pt_pa(pt_pa), .pt_done(pt_done), .pt_q(pt_q),
        .eb_v(ec_v), .eb_we(e_we), .eb_pa(e_pa[PAW-1:3]), .eb_be(e_be), .eb_data(e_data), .eb_done(ec_done),
        .pb_v(pb_v), .pb_line(pb_line), .pb_st(pb_st), .pb_rdy(pb_rdy), .pb_done(pb_done),
        .cl_v(cl_v), .cl_done(cl_done), .us_v(us_v), .us_pa(us_pa), .us_be(us_be), .us_data(us_data), .us_done(us_done),
`ifdef M4_TRACE
        .sim_uc_line(sim_uc_line),
`endif
        .cw_v(dcw_v), .cw_way(dcw_way), .cw_addr(dcw_addr), .cw_be(dcw_be), .cw_data(dcw_data),
        .tw_v(dtw_v), .tw_valid(dtw_valid), .tw_way(dtw_way), .tw_set(dtw_set), .tw_ppn(dtw_ppn),
        .rd_v(d_v), .rd_line(d_line), .rd_rdy(d_rdy), .r_v(r_v && r_d), .r_data(r_data),
        .wr_v(w_v), .wr_line(w_line), .wr_word(w_word), .wr_data(w_data), .wr_done(w_done)
    );
    M4_UC #(.PAW(PAW)) u_uc (
        .clk(clk), .rst_n(rst_n),
        .ul_v(ul_v), .ul_pa(ul_pa), .ul_size(ul_size), .ul_done(ul_done), .ul_data(ul_data),
        .us_v(us_v), .us_pa(us_pa), .us_be(us_be), .us_data(us_data), .us_done(us_done),
        .eb_v(eu_v), .eb_we(e_we), .eb_pa(e_pa), .eb_size(e_size), .eb_be(e_be), .eb_data(e_data), .eb_done(eu_done),
        .u_v(c_v), .u_we(u_we), .u_addr(u_addr), .u_size(u_size), .u_be(u_be), .u_wdata(u_wdata), .u_done(c_done), .u_rdata(c_rdata)
    );
    M4_MMIO #(.PAW(PAW), .TICK(TICK)) u_mmio (
        .clk(clk), .rst_n(rst_n),
        .c_v(c_v), .c_we(u_we), .c_addr(u_addr), .c_be(u_be), .c_wdata(u_wdata), .c_done(c_done), .c_rdata(c_rdata),
        .u_v(u_v), .u_done(u_done), .u_rdata(u_rdata), .ext_irq(ext_irq),
        .irq_m_soft(p_ms), .irq_m_timer(p_mt), .irq_m_ext(p_me), .irq_s_ext(p_se), .mtime(mtime)
    );
    logic               l2_drdy;                  // (its grant without a request held back)
    assign d_rdy = l2_drdy && d_ok;
    M4_L2 #(.PAW(PAW), .SIZE(L2_SIZE), .WAYS(L2_WAYS)) u_l2 (
        .clk(clk), .rst_n(rst_n),
        .i_v(i_v), .i_line(i_line), .i_rdy(i_rdy), .d_v(d_v && d_ok), .d_line(d_line), .d_rdy(l2_drdy),
        .v_v(v_v), .v_we(v_we), .v_line(v_line), .v_b0(v_b0), .v_b1(v_b1), .v_full(v_full), .v_rdy(v_rdy), .v_wpop(v_wpop), .v_wd(v_wd), .v_wbe(v_wbe),
        .rv_v(rv_v), .rv_d(rv_d),
        .w_v(w_v), .w_line(w_line), .w_word(w_word), .w_data(w_data), .w_done(w_done),
        .r_v(r_v), .r_d(r_d), .r_word(r_word), .r_data(r_data),
        .ev_req(ev_l2_req), .ev_miss(ev_l2_miss), .ev_evict(ev_l2_evict),
        .m_arvalid(m_arvalid), .m_arready(m_arready), .m_araddr(m_araddr),
        .m_rvalid(m_rvalid), .m_rready(m_rready), .m_rdata(m_rdata),
        .m_awvalid(m_awvalid), .m_awready(m_awready), .m_awaddr(m_awaddr),
        .m_wvalid(m_wvalid), .m_wready(m_wready), .m_wdata(m_wdata), .m_wlast(m_wlast),
        .m_bvalid(m_bvalid), .m_bready(m_bready)
    );
endmodule
