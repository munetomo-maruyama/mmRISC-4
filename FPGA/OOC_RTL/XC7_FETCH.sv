//---------------------------------------------------------------------------
// XC7_FETCH : M4_FETCH (L5: fetch F1 .. F4, 16 bytes a cycle) with three pins,
//             for Vivado and openXC7 alike (as XC7_RENAME): every input from a
//             64-bit LFSR through a register (in M4 they are the back end's,
//             the refill's and the predictors' training registers), every
//             output registered (M4_FETCH's are already) and XORed into one pin.
//---------------------------------------------------------------------------
module XC7_FETCH (
    input  logic clk,
    input  logic rst_n,
    output logic o
);
    localparam int VA = 39, HL = 80;
    localparam int IW = 1 + 38 + HL + 4 + 38 + 1 + 1 + (4+40+136) + (1+9+52) + (1+2+9+128) + (1+2+7+29) + (1+5+63+3) + 1;
    localparam int OW = 1 + 38 + 128 + 8 + 1 + 3 + 1 + 38 + HL + 1 + 1 + 1 + 38 + 4 + 38 + 38 + 30;

    logic [63:0]   lfsr;
    logic [IW-1:0] in, inq;
    logic [OW-1:0] out, outq;
    logic [15:0]   mid;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) lfsr <= 64'h1;
        else        lfsr <= {lfsr[62:0], lfsr[63] ^ lfsr[62] ^ lfsr[60] ^ lfsr[59]};
    end
    always_comb for (int b = 0; b < IW; b++) in[b] = lfsr[b % 64] ^ lfsr[(b * 7 + 13) % 64];
    always_ff @(posedge clk) inq <= in;

    logic               be_redirect, fq_ok, miss_done;
    logic [VA-1:1]      be_pc, be_ras_top;
    logic [HL-1:0]      be_hist;
    logic [3:0]         be_ras_ptr;
    logic [3:0]         tw_v;  logic [3:0][9:0] tw_idx;  logic [3:0][33:0] tw_d;
    logic               bw_v;  logic [8:0] bw_idx; logic [51:0] bw_d;
    logic               rf_v;  logic [1:0] rf_way; logic [8:0] rf_addr; logic [127:0] rf_d;
    logic               rt_all;
    assign rt_all = 1'b0;
    logic               rt_v;  logic [1:0] rt_way; logic [6:0] rt_idx;  logic [28:0] rt_d;
    logic               tl_v;  logic [4:0] tl_idx; logic [62:0] tl_d;
    logic               tr, um, tl_fl, dbg;
    logic [1:0]         out_flt;
    logic [27:0]        miss_ppn;
    assign {be_redirect, be_pc, be_hist, be_ras_ptr, be_ras_top, fq_ok, miss_done,
            tw_v, tw_idx, tw_d, bw_v, bw_idx, bw_d, rf_v, rf_way, rf_addr, rf_d,
            rt_v, rt_way, rt_idx, rt_d, tl_v, tl_idx, tl_d, tr, um, tl_fl, dbg} = inq;

    logic               out_v, out_hin, out_taken, out_ovr, miss_v, miss_tlb;
    logic [VA-1:1]      out_pc, out_next, miss_pc;
    logic [127:0]       out_data;
    logic [7:0]         out_st;
    logic [2:0]         out_end;
    logic [HL-1:0]      out_hist;
    logic [3:0]         out_rptr;
    logic [VA-1:1]      out_rtop, out_rsec;
    assign out = {out_v, out_pc, out_data, out_st, out_hin, out_end, out_taken, out_next, out_hist,
                  out_ovr, miss_v, miss_tlb, miss_pc, out_rptr, out_rtop, out_rsec, out_flt, miss_ppn};

    M4_FETCH #(.HL(HL)) u_fe (.*);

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
