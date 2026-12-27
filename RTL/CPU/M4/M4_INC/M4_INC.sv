`timescale 1ns/1ps
//---------------------------------------------------------------------------
// M4_INC : d + 1 where inc, as a tree (P1 S4.1): bit i turns when every bit
//          below it is one. inc comes in at the last gate but one, so it may be
//          late; an adder with a carry-in would take it at its first
//---------------------------------------------------------------------------
module M4_INC #(
    parameter int W = 64
)(
    input  logic [W-1:0] d,
    input  logic         inc,
    output logic [W-1:0] q
);
    localparam int L = $clog2(W);
    for (genvar l = 0; l <= L; l++) begin : g_l
        logic [W-1:0] p;                                 // the 2^l bits from i down (or all there are) are ones
        if (l == 0) assign p = d;
        else for (genvar i = 0; i < W; i++) begin : g_b
            if (i >= (1 << (l-1))) assign p[i] = g_l[l-1].p[i] && g_l[l-1].p[i - (1 << (l-1))];
            else                   assign p[i] = g_l[l-1].p[i];
        end
    end
    assign q = d ^ ({g_l[L].p[W-2:0], 1'b1} & {W{inc}});
endmodule : M4_INC
