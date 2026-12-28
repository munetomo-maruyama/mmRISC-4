//---------------------------------------------------------------------------
// MEM_LAT.sv : an AXI4 memory with random latency, for tb_STRESS (a model,
//              not for synthesis; Verilator --timing)
//
//   - INCR bursts of 64-bit beats, WSTRB, one read and one write transaction
//     at a time (ready held low while one is in progress)
//   - before the first beat of a read, LAT_MIN to LAT_MAX cycles (the board's
//     DDR3 through LiteDRAM and the crossing answers in 16 to 21 cycles and
//     more, LitexSystem/docs/BRINGUP.md 27); between beats, a gap of 0 to
//     GAP_MAX cycles; the write's response after 1 to LAT_MIN cycles
//   - [BASE_ADDR, BASE_ADDR + DEPTH*8): outside it reads 0 and DECERR
//   - the random numbers from a seed (SEED), so a run can be repeated
//---------------------------------------------------------------------------
`timescale 1ns/1ps
module MEM_LAT
    #(
        parameter int ID_WIDTH   = 4,
        parameter int ADDR_WIDTH = 40,
        parameter int DEPTH      = 1 << 20,              // words
        parameter logic [ADDR_WIDTH-1:0] BASE_ADDR = 40'h00_8000_0000,
        parameter int LAT_MIN    = 12,
        parameter int LAT_MAX    = 40,
        parameter int GAP_MAX    = 2
    )
    (
        input  logic                  clk,
        input  logic                  rst_n,
        input  logic [31:0]           seed,
        input  logic [ID_WIDTH-1:0]   awid,
        input  logic [ADDR_WIDTH-1:0] awaddr,
        input  logic [7:0]            awlen,
        input  logic [2:0]            awsize,
        input  logic [1:0]            awburst,
        input  logic                  awvalid,
        output logic                  awready,
        input  logic [63:0]           wdata,
        input  logic [7:0]            wstrb,
        input  logic                  wlast,
        input  logic                  wvalid,
        output logic                  wready,
        output logic [ID_WIDTH-1:0]   bid,
        output logic [1:0]            bresp,
        output logic                  bvalid,
        input  logic                  bready,
        input  logic [ID_WIDTH-1:0]   arid,
        input  logic [ADDR_WIDTH-1:0] araddr,
        input  logic [7:0]            arlen,
        input  logic [2:0]            arsize,
        input  logic [1:0]            arburst,
        input  logic                  arvalid,
        output logic                  arready,
        output logic [ID_WIDTH-1:0]   rid,
        output logic [63:0]           rdata,
        output logic [1:0]            rresp,
        output logic                  rlast,
        output logic                  rvalid,
        input  logic                  rready
    );
    logic [63:0] mem [0:DEPTH-1];
    int unsigned rng_r, rng_w;       // one generator a path (each driven by its own block)
    function automatic int unsigned rnd_r(input int unsigned n);   // 0 .. n-1
        rng_r = rng_r * 32'd1664525 + 32'd1013904223;
        return n == 0 ? 0 : (rng_r >> 8) % n;
    endfunction
    function automatic int unsigned rnd_w(input int unsigned n);
        rng_w = rng_w * 32'd22695477 + 32'd1;
        return n == 0 ? 0 : (rng_w >> 8) % n;
    endfunction
    function automatic logic in_range(input logic [ADDR_WIDTH-1:0] a);
        return a >= BASE_ADDR && a < BASE_ADDR + ADDR_WIDTH'(DEPTH) * 8;
    endfunction
    function automatic int unsigned idx(input logic [ADDR_WIDTH-1:0] a);
        return int'((a - BASE_ADDR) >> 3);
    endfunction

    // ---- reads
    logic [ADDR_WIDTH-1:0] r_a;
    logic [8:0]            r_left;
    int                    r_wait;
    logic                  r_busy, r_err;
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            rng_r = seed | 32'd1; r_busy <= 1'b0; rvalid <= 1'b0; arready <= 1'b0;
        end else begin
            arready <= !r_busy && !arready;
            if (arvalid && arready) begin
                r_busy <= 1'b1; arready <= 1'b0; r_a <= araddr; r_left <= {1'b0, arlen} + 9'd1; rid <= arid;
                r_wait <= LAT_MIN + rnd_r(LAT_MAX - LAT_MIN + 1);
                r_err  <= !in_range(araddr) || !in_range(araddr + 40'({arlen, 3'b000}));
            end else if (r_busy) begin
                if (rvalid && rready) begin
                    rvalid <= 1'b0;
                    r_a <= r_a + 8; r_left <= r_left - 9'd1;
                    if (r_left == 9'd1) r_busy <= 1'b0;
                    else r_wait <= rnd_r(GAP_MAX + 1);
                end else if (!rvalid) begin
                    if (r_wait > 0) r_wait <= r_wait - 1;
                    else begin
                        rvalid <= 1'b1;
                        rdata  <= in_range(r_a) ? mem[idx(r_a)] : 64'd0;
                        rresp  <= r_err ? 2'b11 : 2'b00;
                        rlast  <= r_left == 9'd1;
                    end
                end
            end
        end
    end

    // ---- writes
    logic [ADDR_WIDTH-1:0] w_a;
    logic                  w_busy, w_err, w_data;
    int                    w_wait;
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            rng_w = seed ^ 32'h5a5a_1234; w_busy <= 1'b0; w_data <= 1'b0; awready <= 1'b0; wready <= 1'b0; bvalid <= 1'b0;
        end else begin
            awready <= !w_busy && !awready;
            if (awvalid && awready) begin
                w_busy <= 1'b1; awready <= 1'b0; w_a <= awaddr; bid <= awid; w_data <= 1'b1; wready <= 1'b1;
                w_err <= 1'b0;
            end
            if (w_data && wvalid && wready) begin
                if (in_range(w_a)) begin
                    for (int b = 0; b < 8; b++) if (wstrb[b]) mem[idx(w_a)][8*b +: 8] <= wdata[8*b +: 8];
                end else w_err <= 1'b1;
                w_a <= w_a + 8;
                if (wlast) begin w_data <= 1'b0; wready <= 1'b0; w_wait <= 1 + rnd_w(LAT_MIN); end
            end
            if (w_busy && !w_data && !bvalid) begin
                if (w_wait > 0) w_wait <= w_wait - 1;
                else begin bvalid <= 1'b1; bresp <= w_err ? 2'b11 : 2'b00; end
            end
            if (bvalid && bready) begin bvalid <= 1'b0; w_busy <= 1'b0; end
        end
    end
endmodule : MEM_LAT
