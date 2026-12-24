`timescale 1ns/1ps
//---------------------------------------------------------------------------
// M4_PMP : physical memory protection of one 4 KB page (P1 S3.3), combinational
//
// The grain is 4 KB (CORE_CSR's PMP_G 10: pmpaddr's low 10 bits are no part of an address,
//   NA4 does not exist), so an entry covers the whole of a page or none of it, and one
//   answer holds for every access to the page: M4_MMU asks when it makes a TLB entry and
//   keeps the answer in it. No load, store or fetch has a check of its own.
// The lowest entry that matches decides. In machine mode (m) it does so only if it is
//   locked; no entry: machine mode alone may
// An entry beyond the PAW bits of an address: TOR's bound is above every page, NAPOT's
//   region matches only if its mask covers those bits
//---------------------------------------------------------------------------
module M4_PMP #(
    parameter int N   = 8,
    parameter int PAW = 40
)(
    input  logic [N-1:0][7:0]   cfg,
    input  logic [N-1:0][53:10] a,           // pmpaddr
    input  logic [N-1:0][53:10] k,           // ... the bits inside a NAPOT region: 1
    input  logic                m,           // an access of machine mode
    input  logic [PAW-1:12]     pg,
    output logic [2:0]          deny         // {fetch, store, load}
);
    localparam int PB = PAW - 12;
    logic [N-1:0] lt, hit, first;
    logic [N-1:0] big;
    always_comb begin
        deny = {3{!m}};
        for (int i = 0; i < N; i++) begin
            big[i] = a[i][53:10+PB] != '0;
            lt[i]  = big[i] || pg < a[i][10 +: PB];
        end
        for (int i = 0; i < N; i++) begin
            case (cfg[i][4:3])
                2'd1:    hit[i] = lt[i] && (i == 0 || !lt[(i + N - 1) % N]);
                2'd3:    hit[i] = ((a[i] ^ 44'(pg)) & ~k[i]) == '0;
                default: hit[i] = 1'b0;
            endcase
            first[i] = hit[i];
            for (int j = 0; j < i; j++) first[i] = first[i] && !hit[j];
        end
        if (|hit) deny = '0;
        for (int i = 0; i < N; i++) if (first[i]) deny = deny | (~cfg[i][2:0] & {3{!m || cfg[i][7]}});
    end
endmodule
