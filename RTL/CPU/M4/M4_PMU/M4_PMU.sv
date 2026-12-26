`timescale 1ns/1ps
//---------------------------------------------------------------------------
// M4_PMU : the events of the performance counters (P1 S3.3), a count each a cycle
//
// The numbers are mmRISC-3's where the event is there (mhpmevent's low bits):
//    0  nothing                             16  interrupts taken
//    1  cycles                              17  slots lost by the back end
//    2  instructions retired                18  requests to the L2 (reads and written-back lines)
//    3  loads retired                       19  ... that miss
//    4  stores retired                      20  slots used
//    5  branches, indirect jumps retired    21  slots lost to recovery
//    6  ... mispredicted                    22  uops retired (no fusion yet: as 2)
//    7  lines read for the I$               23  dispatch waits for the ROB
//    8  lines read for the D$               24  ... a queue of the scheduler
//    9  L2 TLB misses of the fetch          25  ... the store queue
//   10  ... of the loads and stores         26  renaming waits for physical registers
//   11  the head waits, a load or a store   27  the walker works for a load or a store
//   12  slots lost by the front end         28  ... for the fetch
//   13  take-backs (a load not a hit)       29  renaming waits for a checkpoint
//   14  the head waits, another uop         30  the ROB empty
//   15  exceptions taken
// (5 and 6: retired ones, mmRISC-3's are those resolved. An atomic, a CSR access and the like
//  that waits at the head is 14's.)
//
// The W slots a cycle are dispatch's, each of one class: used; in recovery (from a
// restore, a trap or a serial uop's new fetch, until something is dispatched again) the
// others; else those with a uop that stays are the back end's, the empty ones the front
// end's: 12 + 17 + 20 + 21 = W a cycle.
//
// Timing: every input goes into a register here, the counts into another (ev), and
// CORE_CSR has one more: a count comes 3 cycles after the event at the counter. The commits
// skip the first (they are registers of M4_ROB; 5 and 6 of the training's), so that two reads of a counter hold what
// is between them (a CSR access runs at the head, alone).
//---------------------------------------------------------------------------
module M4_PMU #(
    parameter int W   = 3,
    parameter int NEV = 31,
    parameter int EVW = 4
)(
    input  logic                     clk,
    input  logic                     rst_n,
    // the commits, the head
    input  logic [W-1:0]             cmt_v,
    input  logic [1:0]               ld_n,
    input  logic [1:0]               st_n,
    input  logic [W-1:0]             br,         // a branch or an indirect jump retired (a cycle after its cmt_v)
    input  logic [W-1:0]             mp,         // ... mispredicted
    input  logic                     head_v,
    input  logic                     head_m,     // the head is a load or a store
    // dispatch, renaming
    input  logic [W-1:0]             ds_v,
    input  logic                     ds_ok,      // room for the group
    input  logic                     rob_ok,
    input  logic                     sq_ok,
    input  logic                     r1_v,       // something to rename
    input  logic                     free_ok,
    input  logic                     ck_ok,
    // recovery
    input  logic                     restore,
    input  logic                     flush,      // a trap or an interrupt ...
    input  logic                     trap,       // ... an exception
    input  logic                     v_v,        // the fetch starts again at a vector, after a serial uop
    input  logic                     kv,         // a take-back
    // the memory system's: {the walker works, for the fetch, L2 TLB miss, L2 miss, L2 request, a line for the D$, for the I$}
    input  logic [6:0]               mem,
    input  logic                     dbg,        // debug mode: no event but the cycles
    output logic [NEV-1:0][EVW-1:0]  ev
);
    function automatic logic [EVW-1:0] pop(input logic [W-1:0] v);
        pop = '0;
        for (int k = 0; k < W; k++) pop = pop + EVW'(v[k]);
    endfunction
    logic [W-1:0]   dv;
    logic           dk, ro, so, rv, fo, co, rs, fl, tr, k, hv, hm, rec, rn, go;
    logic [6:0]     m;
    logic [EVW-1:0] off, use_n;                  // slots with a uop, used
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            dv <= '0; dk <= 1'b0; ro <= 1'b0; so <= 1'b0; rv <= 1'b0; fo <= 1'b0; co <= 1'b0; rs <= 1'b0; fl <= 1'b0; tr <= 1'b0;
            k <= 1'b0; hv <= 1'b0; hm <= 1'b0; m <= '0; rec <= 1'b0;
        end else begin
            dv <= ds_v; dk <= ds_ok; ro <= rob_ok; so <= sq_ok; rv <= r1_v; fo <= free_ok; co <= ck_ok;
            rs <= restore || v_v; fl <= flush; tr <= trap; k <= kv; hv <= head_v; hm <= head_m; m <= mem;
            rec <= rs || fl || (rec && !go);
        end
    assign go    = dk && (|dv) && !rs && !fl;
    assign rn    = rec || rs || fl;
    assign off   = pop(dv);
    assign use_n = go ? off : '0;
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) ev <= '0;
        else begin
            ev     <= '0;
            ev[1]  <= EVW'(1);
            ev[2]  <= pop(cmt_v);
            ev[3]  <= EVW'(ld_n);
            ev[4]  <= EVW'(st_n);
            ev[5]  <= pop(br);
            ev[6]  <= pop(mp);
            ev[7]  <= EVW'(m[0]);
            ev[8]  <= EVW'(m[1]);
            ev[9]  <= EVW'(m[4] && m[5]);
            ev[10] <= EVW'(m[4] && !m[5]);
            ev[11] <= EVW'(hv && cmt_v == '0 && hm);
            ev[12] <= rn ? '0 : EVW'(W) - off;
            ev[13] <= EVW'(k);
            ev[14] <= EVW'(hv && cmt_v == '0 && !hm);
            ev[15] <= EVW'(fl && tr);
            ev[16] <= EVW'(fl && !tr);
            ev[17] <= rn ? '0 : off - use_n;
            ev[18] <= EVW'(m[2]);
            ev[19] <= EVW'(m[3]);
            ev[20] <= use_n;
            ev[21] <= rn ? EVW'(W) - use_n : '0;
            ev[22] <= pop(cmt_v);
            ev[23] <= EVW'((|dv) && !rn && !ro);
            ev[24] <= EVW'((|dv) && !rn && ro && so && !dk);
            ev[25] <= EVW'((|dv) && !rn && ro && !so);
            ev[26] <= EVW'(rv && !rn && !fo);
            ev[27] <= EVW'(m[6] && !m[5]);
            ev[28] <= EVW'(m[6] && m[5]);
            ev[29] <= EVW'(rv && !rn && fo && !co);
            ev[30] <= EVW'(!hv);
            if (dbg) for (int i = 2; i < NEV; i++) ev[i] <= '0;
        end
endmodule
