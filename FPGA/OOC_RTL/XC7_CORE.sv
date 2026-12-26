//---------------------------------------------------------------------------
// XC7_CORE : M4_CORE (P1 S1: M4_FETCH, M4_DECODE, M4_RENAME, M4_ROB,
//            M4_SCHED, M4_EXU, M4_X0 and the glue; S2.1: M4_LDP, the store
//            queue) with three pins, for Vivado and openXC7 alike (as
//            XC7_ROB): the refill inputs (I$, its tags, the ITLB, miss_done;
//            the D$'s words and tags, dm_done, dr_take, dr_done) from a 64-bit LFSR
//            through a register, the outputs (the misses, the observation
//            ports, the drain) registered and XORed into one pin.
//---------------------------------------------------------------------------
module XC7_CORE (
    input  logic clk,
    input  logic rst_n,
    output logic o
);
    localparam int VA = 39;
    localparam int I0 = 0,       I1 = I0 + 1,   I2 = I1 + 1,   I3 = I2 + 2,   I4 = I3 + 9,   I5 = I4 + 128,
                   I6 = I5 + 1,  I7 = I6 + 2,   I8 = I7 + 7,   I9 = I8 + 29,  IA = I9 + 1,   IB = IA + 5,
                   IC = IB + 56, ID = IC + 1,   IE = ID + 1,   IF = IE + 3,   IG = IF + 9,   IH = IG + 8,
                   II = IH + 64, IJ = II + 1,   IK = IJ + 1,   IL = IK + 3,   IM = IL + 6,   IN = IM + 28,
                   IP = IN + 2, IQ = IP + 133, IR = IQ + 2, IS = IR + 68, IT = IS + 39, IU = IT + 43, IW = IU + 87;       // (S2.3: the serial unit's answers; S3.1: interrupts, mtime; S3.2: M4_MMU's; S3.3: PMP, events)
    localparam int O0 = 0,       O1 = O0 + 1,   O2 = O1 + 1,   O3 = O2 + (VA-1), O4 = O3 + 3, O5 = O4 + 3*(VA-1),
                   O6 = O5 + 3,  O7 = O6 + 3*64, O8 = O7 + 1,   O9 = O8 + 34,  OA = O9 + 1,   OB = OA + 37,
                   OC = OB + 8,  OD = OC + 64, OE = OD + 160, OF = OE + 101 + 8, OW = OF + 102;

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

    M4_CORE u_core (
        .clk(clk), .rst_n(rst_n),
        .irq_m_soft(inq[IR]), .irq_m_timer(inq[IR+1]), .irq_m_ext(inq[IR+2]), .irq_s_ext(inq[IR+3]), .mtime(inq[IR+4 +: 64]),
        .hart_haltreq(inq[IU]), .hart_resethaltreq(inq[IU+1]), .hart_resumereq(inq[IU+2]), .reg_req(inq[IU+3]), .reg_wr(inq[IU+4]),
        .reg_size64(inq[IU+5]), .reg_regno(inq[IU+6 +: 16]), .reg_wdata(inq[IU+22 +: 64]), .dbg_mem_wr(inq[IU+86]),
        .hart_halted(out[OF]), .hart_running(out[OF+1]), .hart_resumed(out[OF+2]), .reg_ack(out[OF+3]), .reg_err(out[OF+4]),
        .dbg_m(out[OF+5]), .reg_rdata(out[OF+6 +: 64]), .dbg_i(out[OF+70 +: 32]),
        .miss_v(out[O0]), .miss_tlb(out[O1]), .miss_pc(out[O2 +: VA-1]), .miss_done(inq[I0]),
        .icf_v(inq[I1]), .icf_way(inq[I2 +: 2]), .icf_addr(inq[I3 +: 9]), .icf_d(inq[I4 +: 128]),
        .rt_v(inq[I5]), .rt_way(inq[I6 +: 2]), .rt_all(inq[IP]), .rt_idx(inq[I7 +: 7]), .rt_d(inq[I8 +: 29]),
        .tl_v(inq[I9]), .tl_idx(inq[IA +: 5]), .tl_d({inq[IT +: 2], inq[IS +: 5], inq[IB +: 56]}), .miss_ppn(out[OE +: 28]),
        .satp_ppn(out[OE+28 +: 44]), .tlb_fl(out[OE+72]), .da_v(out[OE+73]), .da_vpn(out[OE+74 +: 27]),
        .da_done(inq[IS+5]), .da_ppn(inq[IS+6 +: 28]), .da_perm({inq[IT+2 +: 2], inq[IS+34 +: 5]}),
        .satp_sv(out[OE+101]), .tlb_fk(out[OE+102]), .d_hm(out[OE+103]), .f_hm(out[OE+104]), .pm_deny(out[OE+105 +: 3]), .pm_pg(inq[IT+4 +: 28]), .pm_m(inq[IT+32]), .ev_mem(inq[IT+33 +: 7]),
        .dm_v(out[O7]), .dm_pa(out[O8 +: 34]), .dm_done(inq[IC]), .dm_take(inq[IQ]), .dm_soon(inq[IQ+1]),
        .dcw_v(inq[ID]), .dcw_way(inq[IE +: 3]), .dcw_addr(inq[IF +: 9]), .dcw_be(inq[IG +: 8]), .dcw_data(inq[IH +: 64]),
        .dtw_v(inq[II]), .dtw_valid(inq[IJ]), .dtw_way(inq[IK +: 3]), .dtw_set(inq[IL +: 6]), .dtw_ppn(inq[IM +: 28]),
        .dr_v(out[O9]), .dr_pa(out[OA +: 37]), .dr_be(out[OB +: 8]), .dr_data(out[OC +: 64]), .dr_take(inq[IN]), .dr_done(inq[IN+1]),
        .at_done(inq[IP+1]), .at_q(inq[IP+2 +: 64]), .cl_done(inq[IP+66]), .iv_done(inq[IP+67]), .ul_done(inq[IP+68]), .ul_data(inq[IP+69 +: 64]),
        .at_v(out[OD]), .at_op(out[OD+1 +: 4]), .at_w(out[OD+5]), .at_pa(out[OD+6 +: 37]), .at_be(out[OD+43 +: 8]), .at_data(out[OD+51 +: 64]),
        .cl_v(out[OD+115]), .iv_v(out[OD+116]), .ul_v(out[OD+117]), .ul_pa(out[OD+118 +: 40]), .ul_size(out[OD+158 +: 2]),
        .obs_cmt_v(out[O3 +: 3]), .obs_cmt_pc(out[O4 +: 3*(VA-1)]), .obs_wb_v(out[O5 +: 3]), .obs_wb_d(out[O6 +: 3*64])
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
