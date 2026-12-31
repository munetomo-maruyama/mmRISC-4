//---------------------------------------------------------------------------
// XC7_L2 : M4_L2 alone (512 KB, 8 ways; P1 S2.2) with three pins, for Vivado
//          and openXC7 alike (as XC7_CPU).
//---------------------------------------------------------------------------
module XC7_L2 (
    input  logic clk,
    input  logic rst_n,
    output logic o
);
    localparam int IW = 423, OW = 359;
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

    M4_L2 u_l2 (
        .clk(clk), .rst_n(rst_n),
        .i_v(inq[0]), .i_line(inq[1 +: 34]), .d_v(inq[35]), .d_line(inq[36 +: 34]),
        .w_v(inq[70]), .w_line(inq[71 +: 34]), .w_data(inq[105 +: 64]), .m_arready(inq[169]),
        .m_rvalid(inq[170]), .m_rdata(inq[171 +: 64]), .m_awready(inq[235]), .m_wready(inq[236]),
        .m_bvalid(inq[237]), .i_rdy(out[0]), .d_rdy(out[1]), .w_word(out[2 +: 3]),
        .w_done(out[5]), .r_v(out[6]), .r_d(out[7]), .r_word(out[8 +: 3]),
        .r_data(out[11 +: 64]), .ev_req(out[75]), .ev_miss(out[76]), .ev_evict(out[77]),
        .m_arvalid(out[78]), .m_araddr(out[79 +: 40]), .m_rready(out[119]), .m_awvalid(out[120]),
        .m_awaddr(out[121 +: 40]), .m_wvalid(out[161]), .m_wdata(out[162 +: 64]), .m_wlast(out[226]),
        .m_bready(out[227]),
        // (the vector unit's 128 bits: P2 V2)
        .v_v(inq[238]), .v_we(inq[239]), .v_line(inq[240 +: 34]), .v_b0(inq[274 +: 2]), .v_b1(inq[276 +: 2]), .v_full(inq[278]),
        .v_wd(inq[279 +: 128]), .v_wbe(inq[407 +: 16]), .v_rdy(out[228]), .v_wpop(out[229]), .rv_v(out[230]), .rv_d(out[231 +: 128])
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
