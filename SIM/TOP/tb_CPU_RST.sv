//---------------------------------------------------------------------------
// tb_CPU_RST.sv : the CPU reset alone (rst_n: the board's nSRST; ndmreset goes the same way) while its
//                 buses are busy (P1 S5, RTL/CPU/TOP), Verilator only (--timing)
//
// CPU_TOP (an L2 of 16 KB) runs rst_prog.S. Its two buses' slaves, here, are not reset with it, as a SoC's are not:
// they take what comes at random times, answer late, keep an answer until it is taken, and finish a
// burst they have begun. rst_n goes low at random times, for 3 to 40 cycles. After each reset the
// program must run again (at least one round before the next one) and find every word it wrote.
// PASS when it does after all of +resets (30), no slave has seen a burst cut short or a word
// or answer too many, and resets have hit an open read, write and device access (else the test is void).
//---------------------------------------------------------------------------
`timescale 1ns/1ps
module tb_CPU_RST;
    localparam int PAW = 40;
    logic clk = 1'b0;
    always #5 clk = ~clk;
    logic rst_dbg_n = 1'b1, rst_n = 1'b1;

    logic [PAW-1:0] awaddr, araddr, l_awaddr, l_araddr;
    logic [7:0]     wstrb, l_wstrb;
    logic           awvalid, awready, wlast, wvalid, wready, bvalid, bready, arvalid, arready, rlast, rvalid, rready;
    logic           l_awvalid, l_awready, l_wvalid, l_wready, l_bvalid, l_bready, l_arvalid, l_arready, l_rvalid, l_rready;
    logic [63:0]    wdata, rdata, l_wdata, l_rdata;
    /* verilator lint_off PINCONNECTEMPTY */
    CPU_TOP #(.RESET_VECTOR(64'h8000_0000), .L2_SIZE(16384)) u_top
        (.clk(clk), .rst_dbg_n(rst_dbg_n), .rst_n(rst_n), .ndmreset(), .irq_src('0),
         .jtag_tck(1'b0), .jtag_tms_i(1'b1), .jtag_tms_o(), .jtag_tms_oe(), .jtag_tdi(1'b0), .jtag_tdo(), .jtag_tdo_oe(),
         .jtag_trst_n(1'b1), .cjtag_en(1'b0), .cjtag_online(), .dbg_auth_en(1'b0), .dbg_auth_key(32'h0),
         .dbg_halted(), .dbg_running(), .dbg_dmactive(),
         .m_axi4_awid(), .m_axi4_awaddr(awaddr), .m_axi4_awlen(), .m_axi4_awsize(),
         .m_axi4_awburst(), .m_axi4_awvalid(awvalid), .m_axi4_awready(awready), .m_axi4_wdata(wdata),
         .m_axi4_wstrb(wstrb), .m_axi4_wlast(wlast), .m_axi4_wvalid(wvalid), .m_axi4_wready(wready),
         .m_axi4_bresp(2'd0), .m_axi4_bvalid(bvalid), .m_axi4_bready(bready), .m_axi4_arid(),
         .m_axi4_araddr(araddr), .m_axi4_arlen(), .m_axi4_arsize(), .m_axi4_arburst(),
         .m_axi4_arvalid(arvalid), .m_axi4_arready(arready), .m_axi4_rdata(rdata), .m_axi4_rresp(2'd0),
         .m_axi4_rlast(rlast), .m_axi4_rvalid(rvalid), .m_axi4_rready(rready),
         .m_axil_awaddr(l_awaddr), .m_axil_awvalid(l_awvalid), .m_axil_awready(l_awready), .m_axil_wdata(l_wdata),
         .m_axil_wstrb(l_wstrb), .m_axil_wvalid(l_wvalid), .m_axil_wready(l_wready), .m_axil_bresp(2'd0),
         .m_axil_bvalid(l_bvalid), .m_axil_bready(l_bready), .m_axil_araddr(l_araddr), .m_axil_arvalid(l_arvalid),
         .m_axil_arready(l_arready), .m_axil_rdata(l_rdata), .m_axil_rresp(2'd0), .m_axil_rvalid(l_rvalid),
         .m_axil_rready(l_rready),
         .s_dma_awaddr('0), .s_dma_awvalid(1'b0), .s_dma_awready(), .s_dma_wdata('0),
         .s_dma_wstrb('0), .s_dma_wvalid(1'b0), .s_dma_wready(), .s_dma_bresp(),
         .s_dma_bvalid(), .s_dma_bready(1'b0), .s_dma_araddr('0), .s_dma_arvalid(1'b0),
         .s_dma_arready(), .s_dma_rdata(), .s_dma_rresp(), .s_dma_rvalid(), .s_dma_rready(1'b0));
    /* verilator lint_on PINCONNECTEMPTY */

    // ---- the slaves: never reset; ready and the answers at random
    int fails = 0;
    task automatic bad(input string s); $display("[tb_CPU_RST] FAIL at %0t: %s", $time, s); fails++; endtask
    logic [63:0] mem [16384], dev [8];
    logic        rd = 0, wr = 0, lw = 0, lwd = 0, lr = 0;
    int          rk = 0, rt = 0, wk = 0, bt = 0, lt = 0;
    logic [16:3] ra = '0, wa = '0;
    logic [2:0]  la = '0;
    logic [3:0]  g = '0;                      // this cycle's readiness
    assign arready = !rd && g[0];
    assign rvalid  = rd && rt == 0;
    assign rdata   = mem[ra + 14'(rk)];
    assign rlast   = rk == 7;
    assign awready = !wr && g[1];
    assign wready  = wr && wk < 8 && g[2];
    assign bvalid  = wr && wk == 8 && bt == 0;
    assign l_awready = !lw && !lwd && !lr && g[0];
    assign l_wready  = lw && !lwd && g[1];
    assign l_bvalid  = lwd && lt == 0;
    assign l_arready = !lw && !lwd && !lr && g[2];
    assign l_rvalid  = lr && lt == 0;
    assign l_rdata   = dev[la];
    always_ff @(posedge clk) begin
        g <= 4'($urandom);
        if (rt > 0) rt <= rt - 1;
        if (bt > 0) bt <= bt - 1;
        if (lt > 0) lt <= lt - 1;
        if (arvalid && arready) begin rd <= 1; rk <= 0; ra <= araddr[16:3]; rt <= $urandom_range(60, 0); if (araddr[PAW-1:17] != 23'(40'h8000_0000 >> 17)) ra <= '0; end
        if (rvalid && rready) begin rk <= rk + 1; if (rlast) rd <= 0; else rt <= ($urandom % 4 == 0) ? 3 : 0; end
        if (awvalid && awready) begin wr <= 1; wk <= 0; wa <= awaddr[16:3]; if (awaddr[PAW-1:17] != 23'(40'h8000_0000 >> 17)) bad("a write elsewhere"); end
        if (wvalid && wready) begin
            for (int b = 0; b < 8; b++) if (wstrb[b]) mem[wa + 14'(wk)][8*b +: 8] <= wdata[8*b +: 8];
            if (wlast != (wk == 7)) bad("wlast");
            wk <= wk + 1; bt <= $urandom_range(40, 0);
        end
        if (wvalid && !wr) bad("a word without its address");
        if (bvalid && bready) wr <= 0;
        if (l_awvalid && l_awready) begin lw <= 1; la <= l_awaddr[5:3]; end
        if (l_wvalid && l_wready) begin
            for (int b = 0; b < 8; b++) if (l_wstrb[b]) dev[la][8*b +: 8] <= l_wdata[8*b +: 8];
            lwd <= 1; lt <= $urandom_range(30, 0);
        end
        if (l_wvalid && lwd) bad("a device's word sent again");
        if (l_bvalid && l_bready) begin lw <= 0; lwd <= 0; end
        if (l_arvalid && l_arready) begin lr <= 1; la <= l_araddr[5:3]; lt <= $urandom_range(30, 0); end
        if (l_rvalid && l_rready) lr <= 0;
    end

    initial begin
        logic [63:0] img [0:255];
        int nr, hr = 0, hw = 0, hl = 0, t;
        if (!$value$plusargs("resets=%d", nr)) nr = 30;
        for (int i = 0; i < 256; i++) img[i] = 64'h0;
        $readmemh("rst_prog.hex", img);
        #1;
        for (int i = 0; i < 256; i++) mem[i] = img[i];
        for (int i = 0; i < 8; i++) dev[i] = '0;
        rst_dbg_n = 0; rst_n = 0; #100; rst_dbg_n = 1; #100; rst_n = 1;
        for (int k = 0; k <= nr; k++) begin
            @(posedge clk);
            for (t = 0; t < 60000 && !(dev[0] == 64'd1 && !lwd); t++) begin @(posedge clk); if (dev[1] != 0) break; end
            if (dev[1] != 0) begin bad($sformatf("reset %0d: a wrong word at 0x%0h", k, dev[1])); break; end
            if (t == 60000)  begin bad($sformatf("reset %0d: no round in %0d cycles", k, t)); break; end
            if (k == nr) break;
            repeat ($urandom_range(3000, 0)) @(posedge clk);
            // a third of the resets each at an open read, write, device access
            for (t = 0; t < 5000 && !(k % 3 == 0 ? rd && (rk > 0) : k % 3 == 1 ? wr && (wk < 8) : lw || lr); t++) @(posedge clk);
            #1 rst_n = 0;
            if (rd) hr++;
            if (wr) hw++;
            if (lw || lr) hl++;
            repeat ($urandom_range(40, 3)) @(posedge clk);
            #1 rst_n = 1;
            repeat (300) @(posedge clk);
            wait (!lw && !lr); dev[0] = '0;       // (the program starts again after some 1,000 cycles)
        end
        $display("[tb_CPU_RST] %0d resets, on an open read %0d, write %0d, device access %0d", nr, hr, hw, hl);
        if (nr >= 30 && (hr < 5 || hw < 5 || hl < 5)) bad("too few resets on open accesses");
        $display("[tb_CPU_RST] %s (%0d failures)", fails == 0 ? "PASS" : "FAIL", fails);
        $finish;
    end
endmodule
