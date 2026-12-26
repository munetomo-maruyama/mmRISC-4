`timescale 1ns/1ps
//---------------------------------------------------------------------------
// M4_UC : the uncached accesses' port (P1 S2.3): a load of the ROB's head
//         (M4_SER's ul_*) or a committed store (M4_DMISS's us_*), never both
//         at a time (the load waits until the store queue is empty). One access
//         at a time (or, S3.4, the debugger's, eb_*, when neither asks), registered out: u_v with the rest held until u_done. The
//         answer (u_rdata: the 8 bytes around the address) is registered too.
//         Behind it: M4_MMIO (the CLINT, the PLIC, the peripherals' bus: S3.3).
//---------------------------------------------------------------------------
module M4_UC #(
    parameter int PAW = 40
)(
    input  logic             clk,
    input  logic             rst_n,
    input  logic             ul_v,
    input  logic [PAW-1:0]   ul_pa,
    input  logic [1:0]       ul_size,
    output logic             ul_done,
    output logic [63:0]      ul_data,
    input  logic             us_v,
    input  logic [PAW-1:3]   us_pa,
    input  logic [7:0]       us_be,
    input  logic [63:0]      us_data,
    output logic             us_done,
    input  logic             eb_v,       // the debugger's (M4_DBM), held until eb_done; a read's 8 bytes on ul_data
    input  logic             eb_we,
    input  logic [PAW-1:0]   eb_pa,
    input  logic [1:0]       eb_size,
    input  logic [7:0]       eb_be,
    input  logic [63:0]      eb_data,
    output logic             eb_done,
    output logic             u_v,
    output logic             u_we,
    output logic [PAW-1:0]   u_addr,     // of the first byte
    output logic [1:0]       u_size,
    output logic [7:0]       u_be,
    output logic [63:0]      u_wdata,
    input  logic             u_done,
    input  logic [63:0]      u_rdata
);
    typedef enum logic [1:0] { U_IDLE, U_RUN, U_END } st_t;
    st_t        st;
    logic [2:0] lo;
    logic [1:0] sz;
    logic       dbg;                     // the access is the debugger's
    // a store's first byte and size, from its bytes (a store is aligned)
    always_comb begin
        lo = '0;
        for (int b = 7; b >= 0; b--) if (us_be[b]) lo = 3'(b);
        case (us_be)
            8'hff:        sz = 2'd3;
            8'h0f, 8'hf0: sz = 2'd2;
            8'h03, 8'h0c, 8'h30, 8'hc0: sz = 2'd1;
            default:      sz = 2'd0;
        endcase
    end
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin st <= U_IDLE; u_v <= 1'b0; ul_done <= 1'b0; us_done <= 1'b0; eb_done <= 1'b0; end
        else begin
            ul_done <= 1'b0; us_done <= 1'b0; eb_done <= 1'b0;
            case (st)
                U_IDLE: if (ul_v || us_v || eb_v) begin st <= U_RUN; u_v <= 1'b1; end
                U_RUN:  if (u_done) begin st <= U_END; u_v <= 1'b0; ul_done <= !u_we && !dbg; us_done <= u_we && !dbg; eb_done <= dbg; end
                default: st <= U_IDLE;           // (the asker's request goes away in this cycle)
            endcase
        end
    always_ff @(posedge clk) begin
        if (st == U_IDLE) begin
            dbg     <= !ul_v && !us_v;
            u_we    <= !ul_v && (us_v || eb_we);
            u_addr  <= ul_v ? ul_pa : us_v ? {us_pa, lo} : eb_pa;
            u_size  <= ul_v ? ul_size : us_v ? sz : eb_size;
            u_be    <= us_v ? us_be : eb_be;
            u_wdata <= us_v ? us_data : eb_data;
        end
        ul_data <= u_rdata;
    end
endmodule
