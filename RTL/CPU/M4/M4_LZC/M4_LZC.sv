`timescale 1ns/1ps
//---------------------------------------------------------------------------
// M4_LZC : the leading zeros of a W-bit value, as a tree (P1 S4.1)
//
// Pairs of halves, log2(W) levels: a loop over the bits is a chain of W gates
// in yosys (mmRISC-2's FPU_PIPE in ASAP7: 131 gates). n is 2^NW - 1 for 0
//---------------------------------------------------------------------------
module M4_LZC #(
    parameter int W  = 64,
    parameter int NW = $clog2(W)
)(
    input  logic [W-1:0]  d,
    output logic [NW-1:0] n
);
    localparam int N = 1 << NW;
    // the nodes of level l: N >> l of them, node 0 at the top bits
    for (genvar l = 0; l <= NW; l++) begin : g_l
        logic [(N >> l)-1:0]         v;
        logic [(N >> l)-1:0][NW-1:0] c;
    end
    for (genvar i = 0; i < N; i++) begin : g_in
        if (i < W) assign g_l[0].v[i] = d[W-1-i];
        else       assign g_l[0].v[i] = 1'b0;
        assign g_l[0].c[i] = '0;
    end
    for (genvar l = 1; l <= NW; l++) begin : g_t
        for (genvar i = 0; i < (N >> l); i++) begin : g_n
            assign g_l[l].v[i] = g_l[l-1].v[2*i] || g_l[l-1].v[2*i+1];
            assign g_l[l].c[i] = g_l[l-1].v[2*i] ? g_l[l-1].c[2*i] : (g_l[l-1].c[2*i+1] | NW'(1 << (l-1)));
        end
    end
    assign n = g_l[NW].c[0];
endmodule : M4_LZC
