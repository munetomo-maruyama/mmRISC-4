`timescale 1ns/1ps
//---------------------------------------------------------------------------
// M4_MMU : the L2 TLB and Sv39's page table walker (P1 S3.2; the walk's rules from
//          mmRISC-3's OOO_PTW), behind the DTLB (M4_LDP) and the ITLB (M4_FETCH)
//
// One question at a time, each side holding its own (d_v, i_v) until it is answered
// (d_done, i_done; the data side first). It may be for a µop on a wrong path: the
// answer is an entry like any other.
//   M_RD, M_CK   the L2 TLB: 512 entries, 4 ways of 128 sets, a block RAM a way, the
//                valid bits in flip-flops. There: answered (4 cycles after the question)
//   M_REQ        an entry of the tables read through the D$ (pt_*, M4_DMISS: as an LR,
//                without the reservation): the tables are cached and see every store
//                written into the D$; an sfence.vma waits for the store queue
//   M_PTE        looked at: a leaf, the next level, or a fault
//   M_ANS        the answer; a leaf goes into the L2 TLB as well
//
// An entry maps 4 KB: of a larger page the 4 KB asked for (the L1 TLBs compare one
//   size; a walk of a larger page is short, its entries in the D$)
// perm (M4_PKG's tlb_chk reads it): {AF, X, W, R, U} of the leaf. No A or D bit is set
//   (Svade): a leaf with A 0 is a fault, one with D 0 has no W. A page fault is an entry
//   with nothing allowed, an access fault in the walk (an entry of the tables outside the
//   cacheable memory) one with W and not R, which no leaf has; AF: the leaf's page is
//   beyond PAW bits, an access fault for who may access it. Neither fault goes into the
//   L2 TLB; the L1's stays until the next sfence.vma, which the specification asks for
//   after a change of the tables
// A page fault, as Spike's walk: not valid, W without R, a bit of 63:54 (no Svnapot, no
//   Svpbmt), a pointer with D, A or U, no leaf at level 0, a large page not aligned, A 0
//
// fl (sfence.vma, a write of satp: whatever their operands, and no ASID is compared):
//   the L2 TLB emptied, the walk given up (a read still out is waited for: M_DROP); who
//   still asks is answered from the new tables
//---------------------------------------------------------------------------
module M4_MMU
    import M4_PKG::*;
#(
    parameter int PAW  = 40,
    parameter int WAYS = 4,
    parameter int SETS = 128
)(
    input  logic               clk,
    input  logic               rst_n,
    input  logic [43:0]        satp_ppn,
    input  logic               fl,
    // the questions, held until answered
    input  logic               d_v,
    input  logic [VA-1:12]     d_vpn,
    output logic               d_done,
    input  logic               i_v,
    input  logic [VA-1:12]     i_vpn,
    output logic               i_done,
    // the answer (with d_done or i_done)
    output logic [PAW-1:12]    a_ppn,
    output logic [4:0]         a_perm,
    // an entry of the tables, read through the D$ (held until pt_done)
    output logic               pt_v,
    output logic [PAW-1:3]     pt_pa,
    input  logic               pt_done,
    input  logic [63:0]        pt_q,
    // events (a pulse each)
    output logic               ev_miss,          // a question the L2 TLB does not answer
    output logic               ev_pt             // an entry of the tables read
);
    localparam int WI = $clog2(WAYS), SI = $clog2(SETS), PPNW = PAW - 12, TW = VA - 12 - SI;
    localparam int EW = TW + PPNW + 5;

    typedef enum logic [2:0] { M_IDLE, M_RD, M_CK, M_REQ, M_PTE, M_ANS, M_DROP } st_t;
    st_t              st;
    logic             r_d;                       // the data side's
    logic [VA-1:12]   vpn;
    logic [1:0]       lvl;
    logic [43:0]      tbl;
    logic             wlk, ok;                   // walked; a leaf (for the L2 TLB)

    //-----------------------------------------------------------------------
    // the L2 TLB
    //-----------------------------------------------------------------------
    logic [WAYS-1:0][SETS-1:0] v;
    logic [WAYS-1:0]           vq, hw;
    logic [WAYS-1:0][EW-1:0]   eq;
    logic [WI-1:0]             rr;
    logic                      wr;
    logic [PPNW-1:0]           h_ppn;
    logic [4:0]                h_perm;
    assign wr = st == M_ANS && wlk && ok && !fl;
    for (genvar w = 0; w < WAYS; w++) begin : g_w
        (* ram_style = "block" *) logic [EW-1:0] m [SETS];
        always_ff @(posedge clk) begin
            if (wr && rr == WI'(w)) m[vpn[12 +: SI]] <= {vpn[VA-1 -: TW], a_ppn, a_perm};
            eq[w] <= m[vpn[12 +: SI]];
        end
        always_ff @(posedge clk) vq[w] <= v[w][vpn[12 +: SI]];
        assign hw[w] = vq[w] && eq[w][EW-1 -: TW] == vpn[VA-1 -: TW];
    end
    always_comb begin
        h_ppn = '0; h_perm = '0;
        for (int w = 0; w < WAYS; w++) if (hw[w]) begin h_ppn = h_ppn | eq[w][5 +: PPNW]; h_perm = h_perm | eq[w][4:0]; end
    end
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n)  begin v <= '0; rr <= '0; end
        else if (fl) v <= '0;
        else if (wr) begin v[rr][vpn[12 +: SI]] <= 1'b1; rr <= rr + WI'(1); end

    //-----------------------------------------------------------------------
    // the walk
    //-----------------------------------------------------------------------
    logic [8:0]       ix;
    logic [55:0]      ea;                        // the entry's address
    logic             ebad;
    always_comb begin
        case (lvl)
            2'd2:    ix = vpn[38:30];
            2'd1:    ix = vpn[29:21];
            default: ix = vpn[20:12];
        endcase
        ea = {tbl, ix, 3'd0};
        ebad = ea[55:PAW] != '0 || uncached(ea[39:31]);
    end
    assign pt_v  = (st == M_REQ && !ebad) || st == M_DROP;
    assign pt_pa = ea[PAW-1:3];

    /* verilator lint_off UNUSEDSIGNAL */        // (RSW and G mean nothing here)
    logic [63:0]      pte;
    /* verilator lint_on UNUSEDSIGNAL */
    logic             leaf, pbad, mis;
    logic [43:0]      pp;                        // the 4 KB asked for
    always_comb begin
        leaf = pte[1] || pte[3];
        pbad = !pte[0] || (pte[2] && !pte[1]) || pte[63:54] != '0 || (!leaf && (pte[7:6] != 2'd0 || pte[4] || lvl == 2'd0));
        pp   = pte[53:10];
        mis  = 1'b0;
        case (lvl)
            2'd2:    begin mis = pte[27:10] != '0; pp[17:0] = vpn[29:12]; end
            2'd1:    begin mis = pte[18:10] != '0; pp[8:0]  = vpn[20:12]; end
            default: ;
        endcase
    end

    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) st <= M_IDLE;
        else
            case (st)
                M_IDLE:  if ((d_v || i_v) && !fl) st <= M_RD;
                M_RD:    st <= fl ? M_IDLE : M_CK;
                M_CK:    st <= fl ? M_IDLE : (|hw) ? M_ANS : M_REQ;
                M_REQ:   if (ebad) st <= fl ? M_IDLE : M_ANS;
                         else if (pt_done) st <= fl ? M_IDLE : M_PTE;
                         else if (fl) st <= M_DROP;
                M_PTE:   st <= fl ? M_IDLE : (pbad || leaf) ? M_ANS : M_REQ;
                M_DROP:  if (pt_done) st <= M_IDLE;
                default: st <= M_IDLE;           // M_ANS
            endcase
    always_ff @(posedge clk) begin
        case (st)
            M_IDLE: begin r_d <= d_v; vpn <= d_v ? d_vpn : i_vpn; lvl <= 2'd2; tbl <= satp_ppn; wlk <= 1'b0; ok <= 1'b0; end
            M_CK:   begin a_ppn <= h_ppn; a_perm <= h_perm; wlk <= !(|hw); end
            M_REQ:  begin
                pte <= pt_q;
                if (ebad) begin a_ppn <= '0; a_perm <= 5'b00100; end
            end
            M_PTE:  begin
                a_ppn  <= pp[PPNW-1:0];
                ok     <= !pbad && leaf && !mis && pte[6];
                a_perm <= (!pbad && leaf && !mis && pte[6]) ? {pp[43:PPNW] != '0, pte[3], pte[2] && pte[7], pte[1], pte[4]} : 5'd0;
                if (!pbad && !leaf) begin tbl <= pte[53:10]; lvl <= lvl - 2'd1; end
            end
            default: ;
        endcase
    end
    assign d_done  = st == M_ANS && r_d && !fl;
    assign i_done  = st == M_ANS && !r_d && !fl;
    assign ev_miss = st == M_CK && !(|hw) && !fl;
    assign ev_pt   = pt_v && pt_done;

`ifndef SYNTHESIS
    always_ff @(posedge clk) if (rst_n) begin
        if (st == M_CK && !$onehot0(hw)) $error("M4_MMU: a page in two ways of the L2 TLB");
        if ((d_done && (!d_v || d_vpn != vpn)) || (i_done && (!i_v || i_vpn != vpn))) $error("M4_MMU: an answer nobody waits for");
    end
`endif
endmodule
