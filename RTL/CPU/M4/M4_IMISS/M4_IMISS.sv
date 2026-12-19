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
//   next   (P1 S2.4) with the L2's answer to a line under way, the next line of the
//   line   same page is asked for into a buffer (bf, b_*), not into the I$: the L2 sends
//          it after the line. A miss of the buffer's line is written from there
//          (I_BUF), as its words come if they are still on the way, and the one after
//          it is asked for. A miss of another line goes to the L2 at once; its words
//          come after the buffer's (own: whose the next words are, in order)
//
// When the miss that asked is gone, I_GAP waits 4 cycles after the tag: a
// block of the same line may have missed in F3 just before it was written, and
// is answered without filling the line again into another way.
//
// fence.i (P1 S2.3): inv_v, held until inv_done: between two lines, the tags of
// every way invalid, a set a cycle (128). The D$ is written back by then, so a
// line asked for afterwards is the new one; one under way is finished first (the
// buffer's too, then the buffer is emptied).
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
    typedef enum logic [2:0] { I_IDLE, I_TLB, I_RUN, I_TAG, I_GAP, I_DONE, I_INV, I_BUF } st_t;
    st_t              st;
    logic [VA-1:6]    a;                 // the line (or, for the ITLB, its page)
    logic             live;              // the miss that asked is still there
    logic [1:0]       way;
    logic [4:0]       te;
    logic [2:0]       k;
    logic [1:0]       g;
    logic [6:0]       vi;                // the walk's set
    logic             same;
    // the next line's buffer
    logic             b_v, b_w;          // it holds (or will hold) b_line; words still to come
    logic [VA-1:6]    b_line;
    logic [3:0]       b_n;               // its words there
    (* ram_style = "distributed" *) logic [63:0] bf0 [4], bf1 [4];
    logic             nx;                // a next line to be asked for
    logic [VA-1:6]    nx_line;
    logic             rd_b;              // the request out is the buffer's
    logic [1:0]       o_n;               // requests out (the L2 has or will have them): at most 2
    logic             o_0, o_1;          // ... the buffer's (o_0: the older)
    logic             m_go, b_go, b_r, i_r, b_hit, b_wr, rlast;
    logic [2:0]       rk;                // the words of the request being answered
    assign b_hit = b_v && miss_pc[VA-1:6] == b_line;
    assign m_go  = st == I_IDLE && !(inv_v && !inv_done) && miss_v && !miss_tlb && !b_hit && !rd_v;
    assign b_go  = nx && !rd_v && !b_w && !o_n[1] && st != I_BUF && !(st == I_IDLE && miss_v) && !inv_v;
    assign b_r   = r_v && o_0;           // a word for the buffer
    assign i_r   = r_v && !o_0;          // ... for the I$
    assign rlast = r_v && (&rk);
    assign b_wr  = st == I_BUF && b_n[3:1] > {1'b0, k[2:1]};
    always_ff @(posedge clk) begin
        if (b_r && !rk[0]) bf0[rk[2:1]] <= r_data;
        if (b_r &&  rk[0]) bf1[rk[2:1]] <= r_data;
        if (b_go) b_line <= nx_line;
        if (st != I_IDLE) nx_line <= a + (VA-6)'(1);               // (nx is set in I_RUN or I_BUF)
    end
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            b_v <= 1'b0; b_w <= 1'b0; b_n <= '0; nx <= 1'b0; rd_b <= 1'b0; o_n <= '0; o_0 <= 1'b0; o_1 <= 1'b0; rk <= '0;
        end else begin
            if (r_v) rk <= rk + 3'd1;
            // the order of the answers
            o_n <= o_n + 2'(m_go || b_go) - 2'(rlast);
            if (rlast) begin o_0 <= o_n[1] ? o_1 : b_go; o_1 <= b_go; end
            else if (m_go || b_go) begin if (o_n == '0) o_0 <= b_go; else o_1 <= b_go; end
            if (m_go || b_go) rd_b <= b_go;
            // the buffer: filled after a request, emptied by its line's move or the walk
            if (b_go) begin b_v <= 1'b1; b_w <= 1'b1; b_n <= '0; end
            else begin
                if (b_r) b_n <= b_n + 4'd1;
                if (b_r && (&rk)) b_w <= 1'b0;
                if ((b_wr && (&k[2:1])) || st == I_INV) b_v <= 1'b0;
            end
            // a line under way (asked for, or from the buffer): the next one of its page
            if (st == I_INV || b_go) nx <= 1'b0;
            else if ((st == I_RUN && rd_v && !rd_b && rd_rdy) || (b_wr && (&k[2:1]))) nx <= !(&a[11:6]);
        end
    assign same = miss_v && !miss_tlb && miss_pc[VA-1:6] == a;
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            st <= I_IDLE; live <= 1'b0; way <= '0; te <= '0; k <= '0; g <= '0; vi <= '0; inv_done <= 1'b0; rd_v <= 1'b0; icf_v <= 1'b0;
        end else begin
            live  <= st == I_IDLE ? 1'b1 : live && miss_v;
            icf_v <= (i_r && k[0]) || b_wr;
            if (b_wr) k <= k + 3'd2;
            else if (i_r) k <= k + 3'd1;
            case (st)
                I_IDLE: if (inv_v && !inv_done) begin if (o_n == '0) st <= I_INV; end
                        else if (miss_v && miss_tlb) st <= I_TLB;
                        else if (miss_v && b_hit) st <= I_BUF;
                        else if (m_go) st <= I_RUN;                // (a request of the buffer's not yet taken goes first)
                I_BUF:  if (b_wr && (&k[2:1])) st <= I_TAG;
                I_TLB:  begin te <= te + 5'd1; st <= I_DONE; end
                I_RUN:  if (i_r && k == 3'd7) st <= I_TAG;
                I_TAG:  if (!icf_v) begin way <= way + 2'd1; g <= '0; st <= live ? I_DONE : I_GAP; end
                I_GAP:  begin g <= g + 2'd1; if (&g) st <= same ? I_DONE : I_IDLE; end
                I_DONE: st <= I_IDLE;
                I_INV:  begin vi <= vi + 7'd1; if (&vi) st <= I_IDLE; end
                default: st <= I_IDLE;
            endcase
            inv_done <= st == I_INV && (&vi);
            if (m_go || b_go) rd_v <= 1'b1;
            else if (rd_rdy)  rd_v <= 1'b0;
        end
    always_ff @(posedge clk) begin
        if (st == I_IDLE) a <= miss_pc[VA-1:6];
        if (b_wr)     icf_d <= {bf1[k[2:1]], bf0[k[2:1]]};
        else if (i_r) icf_d <= {r_data, icf_d[127:64]};            // (the first word ends up low)
        icf_addr <= {a[12:6], k[2:1]};
    end
    assign icf_way   = way;
    assign miss_done = st == I_DONE && miss_v;
    assign rd_line   = {{(PAW-VA){1'b0}}, rd_b ? b_line : a};
    assign rt_v      = (st == I_RUN && rd_v && !rd_b) || (st == I_BUF && k == '0) || (st == I_TAG && !icf_v) || st == I_INV;
    assign rt_all    = st == I_INV;
    assign rt_way    = way;
    assign rt_idx    = st == I_INV ? vi : a[12:6];
    assign rt_d      = {st == I_TAG, 1'b0, a[VA-1:12]};
    assign tl_v      = st == I_TLB;
    assign tl_idx    = te;
    assign tl_d      = {1'b1, a[VA-1:12], 1'b0, a[VA-1:12]};
endmodule
