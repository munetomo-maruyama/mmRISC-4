`timescale 1ns/1ps
//---------------------------------------------------------------------------
// M4_IMISS : the I$'s and the ITLB's miss handler (P1 S2.2), behind
//            M4_FETCH's miss_* and its tables' write ports
//
// One miss at a time, as M4_FETCH asks (miss_v held until miss_done, or
// dropped by a redirect or an override: the line is then filled all the same,
// without a miss_done).
//
//   ITLB   an identity mapping (no translation yet: M mode; S3 puts the page
//          table walker here) into the 32 entries in turn
//   I$     the line from the L2, into the 4 ways in turn (one counter): the
//          way's tag invalid with the request, each 16 bytes (2 words of the
//          L2) written as they are there, then the tag, then miss_done
//
// When the miss that asked is gone, I_GAP waits 4 cycles after the tag: a
// block of the same line may have missed in F3 just before it was written, and
// is answered without filling the line again into another way.
//
// fence.i (P1 S2.3): inv_v, held until inv_done: between two lines, the tags of
// every way invalid, a set a cycle (128). The D$ is written back by then, so a
// line asked for afterwards is the new one; one under way is finished first.
//---------------------------------------------------------------------------
module M4_IMISS #(
    parameter int VA  = 39,
    parameter int PAW = 40
)(
    input  logic             clk,
    input  logic             rst_n,
    input  logic             miss_v,
    input  logic             miss_tlb,
    input  logic [VA-1:1]    miss_pc,
    output logic             miss_done,
    output logic             icf_v,      // 16 bytes of a way
    output logic [1:0]       icf_way,
    output logic [8:0]       icf_addr,
    output logic [127:0]     icf_d,
    output logic             rt_v,       // a tag
    output logic [1:0]       rt_way,
    output logic             rt_all,     // every way
    output logic [6:0]       rt_idx,
    output logic [28:0]      rt_d,
    output logic             tl_v,       // an ITLB entry
    output logic [4:0]       tl_idx,
    output logic [55:0]      tl_d,
    // fence.i
    input  logic             inv_v,
    output logic             inv_done,
    // the L2
    output logic             rd_v,
    output logic [PAW-1:6]   rd_line,
    input  logic             rd_rdy,
    input  logic             r_v,        // its words, in order
    input  logic [63:0]      r_data
);
    typedef enum logic [2:0] { I_IDLE, I_TLB, I_RUN, I_TAG, I_GAP, I_DONE, I_INV } st_t;
    st_t              st;
    logic [VA-1:6]    a;                 // the line (or, for the ITLB, its page)
    logic             live;              // the miss that asked is still there
    logic [1:0]       way;
    logic [4:0]       te;
    logic [2:0]       k;
    logic [1:0]       g;
    logic [6:0]       vi;                // the walk's set
    logic             same;
    assign same = miss_v && !miss_tlb && miss_pc[VA-1:6] == a;
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            st <= I_IDLE; live <= 1'b0; way <= '0; te <= '0; k <= '0; g <= '0; vi <= '0; inv_done <= 1'b0; rd_v <= 1'b0; icf_v <= 1'b0;
        end else begin
            live  <= st == I_IDLE ? 1'b1 : live && miss_v;
            icf_v <= r_v && k[0];
            if (r_v) k <= k + 3'd1;
            case (st)
                I_IDLE: if (inv_v && !inv_done) st <= I_INV;
                        else if (miss_v) st <= miss_tlb ? I_TLB : I_RUN;
                I_TLB:  begin te <= te + 5'd1; st <= I_DONE; end
                I_RUN:  if (r_v && k == 3'd7) st <= I_TAG;
                I_TAG:  if (!icf_v) begin way <= way + 2'd1; g <= '0; st <= live ? I_DONE : I_GAP; end
                I_GAP:  begin g <= g + 2'd1; if (&g) st <= same ? I_DONE : I_IDLE; end
                I_DONE: st <= I_IDLE;
                I_INV:  begin vi <= vi + 7'd1; if (&vi) st <= I_IDLE; end
                default: st <= I_IDLE;
            endcase
            inv_done <= st == I_INV && (&vi);
            if (st == I_IDLE && !(inv_v && !inv_done) && miss_v && !miss_tlb) rd_v <= 1'b1;
            else if (rd_rdy)                         rd_v <= 1'b0;
        end
    always_ff @(posedge clk) begin
        if (st == I_IDLE) a <= miss_pc[VA-1:6];
        if (r_v) icf_d <= {r_data, icf_d[127:64]};                 // (the first word ends up low)
        icf_addr <= {a[12:6], k[2:1]};
    end
    assign icf_way   = way;
    assign miss_done = st == I_DONE && miss_v;
    assign rd_line   = {{(PAW-VA){1'b0}}, a};
    assign rt_v      = (st == I_RUN && rd_v) || (st == I_TAG && !icf_v) || st == I_INV;
    assign rt_all    = st == I_INV;
    assign rt_way    = way;
    assign rt_idx    = st == I_INV ? vi : a[12:6];
    assign rt_d      = {st == I_TAG, 1'b0, a[VA-1:12]};
    assign tl_v      = st == I_TLB;
    assign tl_idx    = te;
    assign tl_d      = {1'b1, a[VA-1:12], 1'b0, a[VA-1:12]};
endmodule
