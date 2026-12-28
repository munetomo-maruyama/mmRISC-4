//---------------------------------------------------------------------------
// tb_OCD.sv : OpenOCD with M4_CPU and its debug logic (P1 S3.4, Plan/P1.md 8.28), Verilator only
//             (--timing; after mmRISC-3's SIM/OCD)
//
// OpenOCD (adapter driver remote_bitbang) connects to the DPI-C server in jtag_rbb.cpp, which
// drives JTAG; each pin update is applied every TCK_STEP ns while the system clock runs on its own,
// so the DTM's CDC is exercised with a real debugger. The system:
//
//   DBG_TOP (RTL/CPU/DBG) - M4_CPU's hart_*, reg_*, bm_*
//   M4_CPU's memory (AXI4, lines)  a RAM at 0x8000_0000 (512 KB), a few cycles late
//   M4_CPU's uncached port         a RAM at 0x1200_0000 (4 KB); elsewhere reads give 0
//
// The reset: a power-on reset of the debug logic and of the system; the system reset also by
// OpenOCD's SRST and by the DM (ndmreset, hartreset: rst_bus_n). The RAMs keep what they hold.
//
//   +port=<n>     TCP port (default 44853)
//   +auth=1       authentication on (the key 0xbeefcafe)
//   +sysmhz=<n>   the system clock in MHz (default 50)
//---------------------------------------------------------------------------
`timescale 1ns/1ps
module tb_OCD;
    import "DPI-C" function int rbb_init(input int port);
    import "DPI-C" function int rbb_tick(inout int tck, inout int tms, inout int tdi,
                                         inout int trst_n, inout int srst_n, input int tdo);
    localparam real TCK_STEP = 7.0;     // ns per remote_bitbang command
    localparam int  VA = 39, PAW = 40;

    real  sys_half = 10.0;
    logic clk = 1'b0;
    always begin
        #(sys_half);
        clk = ~clk;
    end

    // ---- resets
    logic [7:0] por = '0;
    logic       rst_dbg_n, rst_sys_n, rst_bus_n;
    always_ff @(posedge clk) if (!(&por)) por <= por + 1'b1;
    assign rst_dbg_n = &por;
    logic jtag_tck = 1'b0, jtag_tms = 1'b1, jtag_tdi = 1'b0, jtag_trst_n = 1'b1, srst_n = 1'b1;
    assign rst_sys_n = rst_dbg_n && srst_n;

    wire         tdo, tdo_oe;
    logic        auth = 1'b0;
    // ---- the buses
    logic           arvalid, arready, rvalid, rready, awvalid, awready, wvalid, wready, wlast, bvalid, bready;
    logic [PAW-1:0] araddr, awaddr, u_addr;
    logic [63:0]    rdata, wdata, u_wdata, u_rdata;
    logic           u_v, u_we, u_done;
    logic [7:0]     u_be, wstrb;
    logic           rlast;
`ifdef VIA_CPU_TOP
    // ---- the debug logic and the core in RTL/CPU/TOP's CPU_TOP (P1 S5). The RAMs stay as they are at a
    //      reset of the core alone, and end what they have begun, as the SoC does
    logic           l_awv, l_wv, l_arv, l_bv, l_rv;
    logic [PAW-1:0] l_aw, l_ar;
    assign rst_bus_n = rst_dbg_n;
    CPU_TOP #(.RESET_VECTOR(64'h8000_0000)) u_top
        (.clk(clk), .rst_dbg_n(rst_dbg_n), .rst_n(rst_sys_n), .ndmreset(), .irq_src('0),
         .jtag_tck(jtag_tck), .jtag_tms_i(jtag_tms), .jtag_tms_o(), .jtag_tms_oe(), .jtag_tdi(jtag_tdi),
         .jtag_tdo(tdo), .jtag_tdo_oe(tdo_oe), .jtag_trst_n(jtag_trst_n), .cjtag_en(1'b0), .cjtag_online(),
         .dbg_auth_en(auth), .dbg_auth_key(32'hbeefcafe), .dbg_halted(), .dbg_running(), .dbg_dmactive(),
         .m_axi4_awid(), .m_axi4_awaddr(awaddr), .m_axi4_awlen(), .m_axi4_awsize(), .m_axi4_awburst(),
         .m_axi4_awvalid(awvalid), .m_axi4_awready(awready), .m_axi4_wdata(wdata), .m_axi4_wstrb(wstrb), .m_axi4_wlast(wlast),
         .m_axi4_wvalid(wvalid), .m_axi4_wready(wready), .m_axi4_bresp(2'd0), .m_axi4_bvalid(bvalid), .m_axi4_bready(bready),
         .m_axi4_arid(), .m_axi4_araddr(araddr), .m_axi4_arlen(), .m_axi4_arsize(), .m_axi4_arburst(),
         .m_axi4_arvalid(arvalid), .m_axi4_arready(arready), .m_axi4_rdata(rdata), .m_axi4_rresp(2'd0), .m_axi4_rlast(rlast),
         .m_axi4_rvalid(rvalid), .m_axi4_rready(rready),
         .m_axil_awaddr(l_aw), .m_axil_awvalid(l_awv), .m_axil_awready(l_awv && l_wv && !l_bv), .m_axil_wdata(u_wdata),
         .m_axil_wstrb(u_be), .m_axil_wvalid(l_wv), .m_axil_wready(l_awv && l_wv && !l_bv), .m_axil_bresp(2'd0),
         .m_axil_bvalid(l_bv), .m_axil_bready(l_br), .m_axil_araddr(l_ar), .m_axil_arvalid(l_arv), .m_axil_arready(!l_rv),
         .m_axil_rdata(u_rdata), .m_axil_rresp(2'd0), .m_axil_rvalid(l_rv), .m_axil_rready(l_rr),
         .s_dma_awaddr('0), .s_dma_awvalid(1'b0), .s_dma_awready(), .s_dma_wdata('0), .s_dma_wstrb('0), .s_dma_wvalid(1'b0),
         .s_dma_wready(), .s_dma_bresp(), .s_dma_bvalid(), .s_dma_bready(1'b0), .s_dma_araddr('0), .s_dma_arvalid(1'b0),
         .s_dma_arready(), .s_dma_rdata(), .s_dma_rresp(), .s_dma_rvalid(), .s_dma_rready(1'b0));
    // the peripheral bus as the uncached port's one-cycle access (below: u_v with u_done a cycle later)
    logic l_br, l_rr;
    assign u_v    = ((l_awv && l_wv && !l_bv) || (l_arv && !l_rv)) && !u_done;
    assign u_we   = l_awv;
    assign u_addr = l_awv ? l_aw : l_ar;
    always_ff @(posedge clk or negedge rst_dbg_n)
        if (!rst_dbg_n) begin l_bv <= 1'b0; l_rv <= 1'b0; end
        else begin
            if (l_awv && l_wv && !l_bv) l_bv <= 1'b1; else if (l_br) l_bv <= 1'b0;
            if (l_arv && !l_rv)         l_rv <= 1'b1; else if (l_rr) l_rv <= 1'b0;
        end
`else
    assign wstrb = 8'hff;
    // ---- the debug logic
    logic        haltreq, resumereq, resethaltreq, halted, running, resumed;
    logic        reg_req, reg_wr, reg_size64, reg_ack, reg_err;
    logic [15:0] reg_regno;
    logic [63:0] reg_wdata, reg_rdata;
    logic        bm_req, bm_wr, bm_ack;
    logic [PAW-1:0] bm_addr;
    logic [1:0]  bm_size;
    logic [63:0] bm_wdata, bm_rdata;
    logic [2:0]  bm_err;
    DBG_TOP #(.ADDR_WIDTH(PAW)) u_dbg
        (.clk(clk), .rst_dbg_n(rst_dbg_n), .rst_n(rst_sys_n), .rst_bus_n(rst_bus_n), .ndmreset(),
         .hart_not_ready(1'b0),
         .jtag_tck(jtag_tck), .jtag_tms_i(jtag_tms), .jtag_tms_o(), .jtag_tms_oe(), .jtag_tdi(jtag_tdi),
         .jtag_tdo(tdo), .jtag_tdo_oe(tdo_oe), .jtag_trst_n(jtag_trst_n), .cjtag_en(1'b0), .cjtag_online(),
         .dbg_auth_en(auth), .dbg_auth_key(32'hbeefcafe), .dbg_dmactive(),
         .hart_haltreq(haltreq), .hart_resumereq(resumereq), .hart_resethaltreq(resethaltreq),
         .hart_halted(halted), .hart_running(running), .hart_resumed(resumed),
         .reg_req(reg_req), .reg_wr(reg_wr), .reg_regno(reg_regno), .reg_size64(reg_size64), .reg_wdata(reg_wdata),
         .reg_ack(reg_ack), .reg_rdata(reg_rdata), .reg_err(reg_err),
         .bm_req(bm_req), .bm_wr(bm_wr), .bm_addr(bm_addr), .bm_size(bm_size), .bm_wdata(bm_wdata),
         .bm_ack(bm_ack), .bm_rdata(bm_rdata), .bm_err(bm_err));

    // ---- the core
    M4_CPU u_cpu
        (.clk(clk), .rst_n(rst_bus_n), .ext_irq('0),
         .m_arvalid(arvalid), .m_arready(arready), .m_araddr(araddr), .m_rvalid(rvalid), .m_rready(rready), .m_rdata(rdata),
         .m_awvalid(awvalid), .m_awready(awready), .m_awaddr(awaddr), .m_wvalid(wvalid), .m_wready(wready),
         .m_wdata(wdata), .m_wlast(wlast), .m_bvalid(bvalid), .m_bready(bready),
         .u_v(u_v), .u_we(u_we), .u_addr(u_addr), .u_size(), .u_be(u_be), .u_wdata(u_wdata), .u_done(u_done), .u_rdata(u_rdata),
         .hart_haltreq(haltreq), .hart_resumereq(resumereq), .hart_resethaltreq(resethaltreq),
         .hart_halted(halted), .hart_running(running), .hart_resumed(resumed),
         .reg_req(reg_req), .reg_wr(reg_wr), .reg_regno(reg_regno), .reg_size64(reg_size64), .reg_wdata(reg_wdata),
         .reg_ack(reg_ack), .reg_rdata(reg_rdata), .reg_err(reg_err),
         .bm_req(bm_req), .bm_wr(bm_wr), .bm_addr(bm_addr), .bm_size(bm_size), .bm_wdata(bm_wdata),
         .bm_ack(bm_ack), .bm_rdata(bm_rdata), .bm_err(bm_err),
         .ev_l2_req(), .ev_l2_miss(), .ev_l2_evict(), .ev_tlb_miss(), .ev_pt(),
         .obs_cmt_v(), .obs_cmt_pc(), .obs_wb_v(), .obs_wb_d());
`endif

    // ---- the RAMs (without CPU_TOP an access under way is dropped by the core's reset)
    logic [63:0] ram [65536];
    logic [63:0] prm [512];
    initial begin
        for (int i = 0; i < 65536; i++) ram[i] = '0;
        for (int i = 0; i < 512; i++) prm[i] = '0;
    end
    logic           rd, aw;
    logic [2:0]     rk, wk, rw;
    logic [18:3]    ra, wa;
    function automatic logic in_ram(input logic [PAW-1:0] a);
        return a[PAW-1:19] == (PAW-19)'(40'h00_8000_0000 >> 19);
    endfunction
    logic rin, win;
    assign arready = !rd;
    assign rvalid  = rd && rw == '0;
    assign rlast   = &rk;
    assign rdata   = rin ? ram[ra + 16'(rk)] : 64'd0;
    assign awready = !aw && !bvalid;
    assign wready  = aw;
    always_ff @(posedge clk or negedge rst_bus_n)
        if (!rst_bus_n) begin rd <= 1'b0; aw <= 1'b0; bvalid <= 1'b0; u_done <= 1'b0; end
        else begin
            if (arvalid && arready) begin rd <= 1'b1; ra <= araddr[18:3]; rin <= in_ram(araddr); rk <= '0; rw <= 3'd7; end
            else if (rd && rw != '0) rw <= rw - 3'd1;
            else if (rvalid && rready) begin rk <= rk + 3'd1; if (&rk) rd <= 1'b0; end
            if (awvalid && awready) begin aw <= 1'b1; wa <= awaddr[18:3]; win <= in_ram(awaddr); wk <= '0; end
            else if (wvalid && wready) begin
                for (int b = 0; b < 8; b++) if (win && wstrb[b]) ram[wa + 16'(wk)][8*b +: 8] <= wdata[8*b +: 8];
                wk <= wk + 3'd1;
                if (wlast) begin aw <= 1'b0; bvalid <= 1'b1; end
            end
            if (bvalid && bready) bvalid <= 1'b0;
            u_done <= u_v && !u_done;
            if (u_v && !u_done && u_we && u_addr[PAW-1:12] == 28'h001_2000)
                for (int b = 0; b < 8; b++) if (u_be[b]) prm[u_addr[11:3]][8*b +: 8] <= u_wdata[8*b +: 8];
            u_rdata <= u_addr[PAW-1:12] == 28'h001_2000 ? prm[u_addr[11:3]] : 64'd0;
        end

`ifdef DUMP_VCD
    initial begin
        $dumpfile("tb_OCD.vcd");
        $dumpvars(0, tb_OCD);
    end
`endif

    initial begin
        int port, au, mhz, st;
        int tck, tms, tdi, trst_n, sr_n;
        if (!$value$plusargs("port=%d", port)) port = 44853;
        if (!$value$plusargs("auth=%d", au)) au = 0;
        if (!$value$plusargs("sysmhz=%d", mhz)) mhz = 50;
        auth     = (au != 0);
        sys_half = 500.0 / mhz;
        $display("[tb_OCD] system clock %0d MHz, authentication %s", mhz, au ? "on" : "off");
        wait (rst_dbg_n === 1'b1);
        #1000;
        if (rbb_init(port) != 0) $finish;
        tck = 0; tms = 1; tdi = 0; trst_n = 1; sr_n = 1;
        forever begin
            st = rbb_tick(tck, tms, tdi, trst_n, sr_n, (tdo === 1'b1) ? 1 : 0);
            if (st == 2) begin
                $display("[tb_OCD] OpenOCD disconnected at %0t", $time);
                $finish;
            end
            jtag_tck    = tck[0];
            jtag_tms    = tms[0];
            jtag_tdi    = tdi[0];
            jtag_trst_n = trst_n[0];
            srst_n      = sr_n[0];
            #(TCK_STEP);
        end
    end
endmodule : tb_OCD
