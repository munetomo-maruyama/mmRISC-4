//---------------------------------------------------------------------------
// XC7_CPU : M4_CPU (P1 S2.3: M4_CORE, M4_IMISS, M4_DMISS, M4_L2, M4_UC; S3.3: M4_MMIO, the interrupts' sources; S3.4: M4_DBG, M4_DBM) with three
//           pins, for Vivado and openXC7 alike (as XC7_CORE): the memory's
//           and the devices' answers from a 64-bit LFSR through a register, the outputs
//           registered and XORed into one pin.
//---------------------------------------------------------------------------
module XC7_CPU (
    input  logic clk,
    input  logic rst_n,
    output logic o
);
    localparam int IW = 69 + 65 + 31 + 194, OW = 465 + 116 + 2 + 137;     // (S3.4: the Debug Module's ports)
    logic [63:0]   lfsr;
    logic [IW-1:0] in, inq;
    logic [OW-1:0] out, outq;
    logic [15:0]   mid;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) lfsr <= 64'h1;
        else        lfsr <= {lfsr[62:0], lfsr[63] ^ lfsr[62] ^ lfsr[60] ^ lfsr[59]};
    end
    always_comb for (int b = 0; b < IW; b++) in[b] = lfsr[b % 64] ^ lfsr[(b % 64 + 1 + b / 64) % 64];
    always_ff @(posedge clk) inq <= in;

    M4_CPU u_cpu (
        .clk(clk), .rst_n(rst_n),
        .ext_irq(inq[134 +: 31]),
        .m_arready(inq[0]), .m_rvalid(inq[1]), .m_rdata(inq[2 +: 64]), .m_awready(inq[66]),
        .m_wready(inq[67]), .m_bvalid(inq[68]), .m_arvalid(out[0]), .m_araddr(out[1 +: 40]),
        .m_rready(out[41]), .m_awvalid(out[42]), .m_awaddr(out[43 +: 40]), .m_wvalid(out[83]),
        .m_wdata(out[84 +: 64]), .m_wlast(out[148]), .m_bready(out[149]), .ev_l2_req(out[150]),
        .u_done(inq[69]), .u_rdata(inq[70 +: 64]), .u_v(out[465]), .u_we(out[466]), .u_addr(out[467 +: 40]),
        .u_size(out[507 +: 2]), .u_be(out[509 +: 8]), .u_wdata(out[517 +: 64]),
        .hart_haltreq(inq[165]), .hart_resethaltreq(inq[166]), .hart_resumereq(inq[167]), .reg_req(inq[168]), .reg_wr(inq[169]),
        .reg_size64(inq[170]), .reg_regno(inq[171 +: 16]), .reg_wdata(inq[187 +: 64]), .bm_req(inq[251]), .bm_wr(inq[252]),
        .bm_size(inq[253 +: 2]), .bm_addr(inq[255 +: 40]), .bm_wdata(inq[295 +: 64]),
        .hart_halted(out[583]), .hart_running(out[584]), .hart_resumed(out[585]), .reg_ack(out[586]), .reg_err(out[587]), .bm_ack(out[588]),
        .bm_err(out[589 +: 3]), .reg_rdata(out[592 +: 64]), .bm_rdata(out[656 +: 64]),
        .ev_l2_miss(out[151]), .ev_l2_evict(out[152]), .ev_tlb_miss(out[581]), .ev_pt(out[582]), .obs_cmt_v(out[153 +: 3]), .obs_cmt_pc(out[156 +: 114]),
        .obs_wb_v(out[270 +: 3]), .obs_wb_d(out[273 +: 192])
    );

    always_ff @(posedge clk) begin
        outq <= out;
        for (int g = 0; g < 16; g++) begin
            logic x; x = 1'b0;
            for (int b = g; b < OW; b += 16) x ^= outq[b];
            mid[g] <= x;
        end
        o <= ^mid;
    end
endmodule
