`timescale 1ns/1ps
//---------------------------------------------------------------------------
// M4_DBM : the debugger's memory accesses (P1 S3.4): the Debug Module's bus master interface
//          (bm_*: Access Memory, the system bus access), one at a time, by physical address, the
//          hart halted or running
//
//   the cacheable memory   through the D$'s write side (M4_DMISS's eb_*): what the debugger reads is
//                          what the core has written, what it writes the core's loads see
//   from 4 GB on           an error (2: a bad address)
//   the rest, a device     M4_UC, when neither a load nor a store of the core's asks
//   The I$ sees a write after the next resume (M4_DBG) or fence.i
//---------------------------------------------------------------------------
module M4_DBM
    import M4_PKG::*;
#(
    parameter int PAW = 40
)(
    input  logic             clk,
    input  logic             rst_n,
    input  logic             bm_req,             // a pulse
    input  logic             bm_wr,
    input  logic [PAW-1:0]   bm_addr,
    input  logic [1:0]       bm_size,
    input  logic [63:0]      bm_wdata,           // (its low bytes)
    output logic             bm_ack,             // a pulse
    output logic [63:0]      bm_rdata,
    output logic [2:0]       bm_err,
    output logic             mem_wr,             // a pulse: written
    // M4_DMISS, M4_UC
    output logic             ec_v,
    input  logic             ec_done,
    input  logic [63:0]      ec_q,
    output logic             eu_v,
    input  logic             eu_done,
    input  logic [63:0]      eu_q,
    output logic             e_we,
    output logic [PAW-1:0]   e_pa,
    output logic [1:0]       e_size,
    output logic [7:0]       e_be,
    output logic [63:0]      e_data              // at its place in the 8 bytes
);
    logic        go, sh;
    logic [63:0] q;
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin go <= 1'b0; sh <= 1'b0; ec_v <= 1'b0; eu_v <= 1'b0; bm_ack <= 1'b0; mem_wr <= 1'b0; end
        else begin
            go     <= bm_req;
            ec_v   <= (go && !uncached(e_pa[39:31])) || (ec_v && !ec_done);
            eu_v   <= (go && uncached(e_pa[39:31]) && !nomem(e_pa[39:32])) || (eu_v && !eu_done);
            sh     <= (ec_v && ec_done) || (eu_v && eu_done) || (go && nomem(e_pa[39:32]));
            bm_ack <= sh;
            mem_wr <= sh && e_we;
        end
    always_ff @(posedge clk) begin
        if (bm_req) begin
            e_we <= bm_wr; e_pa <= bm_addr; e_size <= bm_size;
            e_be <= (bm_size == 2'd3 ? 8'hff : bm_size == 2'd2 ? 8'h0f : bm_size == 2'd1 ? 8'h03 : 8'h01) << bm_addr[2:0];
            e_data <= bm_wdata << {bm_addr[2:0], 3'b000};
        end
        q        <= ec_v ? ec_q : eu_q;
        bm_rdata <= q >> {e_pa[2:0], 3'b000};
        bm_err   <= nomem(e_pa[39:32]) ? 3'd2 : 3'd0;
    end
endmodule
