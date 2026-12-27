//---------------------------------------------------------------------------
// XC7_SYS : M4_SYS alone (the CSRs, system µops, traps; P1 S3.1) with three pins, for
//           Vivado and openXC7 alike (as XC7_CPU).
//---------------------------------------------------------------------------
module XC7_SYS (
    input  logic clk,
    input  logic rst_n,
    output logic o
);
    localparam int IW = 355 + 124 + 29 + 5, OW = 223 + 4 + 273;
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

    M4_SYS u_sys (
        .clk(clk), .rst_n(rst_n),
        .x_v(inq[0 +: 1]), .x_op(inq[1 +: 3]), .x_inst(inq[4 +: 32]), .x_src(inq[36 +: 64]),
        .x_next(inq[100 +: 38]), .t_v(inq[138 +: 1]), .t_int(inq[139 +: 1]), .t_cause(inq[140 +: 5]),
        .t_icode(inq[145 +: 5]), .t_pc(inq[150 +: 38]), .t_inst(inq[188 +: 32]), .t_addr(inq[220 +: 64]),
        .irq_m_soft(inq[284 +: 1]), .irq_m_timer(inq[285 +: 1]), .irq_m_ext(inq[286 +: 1]), .irq_s_ext(inq[287 +: 1]),
        .mtime(inq[288 +: 64]), .cmt_v(inq[352 +: 3]), .ff_we(inq[4]), .ff_set(inq[5 +: 5]), .ff_dirty(inq[10]), .frm(), .fs_off(), .hpm_ev(inq[355 +: 124]), .pm_pg(inq[479 +: 28]), .pm_m(inq[507]), .x_done(out[0 +: 1]), .x_q(out[1 +: 64]),
        .x_exc(out[65 +: 1]), .x_rf(out[66 +: 1]), .x_pc(out[67 +: 38]), .x_tlb(out[105 +: 1]),
        .v_v(out[106 +: 1]), .v_pc(out[107 +: 38]), .irq(out[145 +: 1]), .irq_code(out[146 +: 5]),
        .priv(out[151 +: 2]), .satp(out[153 +: 64]), .sum(out[217 +: 1]), .mxr(out[218 +: 1]),
        .mprv(out[219 +: 1]), .mpp(out[220 +: 2]), .cbze(out[222 +: 1]), .lock(out[223]), .pm_deny(out[224 +: 3]),
        .t_hlt(inq[508]), .d_halt(inq[509]), .d_rhalt(inq[510]), .d_run(inq[511]), .d_res(inq[512]), .irq_h(out[227]),
        .tg_x(out[228 +: 4]), .tg_l(out[232 +: 4]), .tg_s(out[236 +: 4]), .tg_a(out[240 +: 256]), .d_end(out[496]), .d_ok(out[497]),
        .dm(out[498]), .one(out[499])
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
