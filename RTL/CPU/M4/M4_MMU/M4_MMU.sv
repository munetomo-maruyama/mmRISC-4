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
//                (first M_PT: may its page be read? PMP as S mode, and the cacheable memory)
//   M_PTE        looked at: a leaf, the next level, or a fault
//   M_PL         what PMP and the memory map say about the page found (pm_*: M4_SYS's M4_PMP)
//   M_ANS        the answer; a leaf goes into the L2 TLB as well
//
// Without translation (P1 S3.3; x_id) the page is the address's own: S and U mode with satp's
//   mode 0, and M mode while an entry of PMP is locked (x_m) use the TLBs for PMP's answer
//   alone: M_PL at once, an entry with X, W and R, not in the L2 TLB. (M mode without a locked
//   entry does not come here: M4_CORE's d_tr, f_tr.)
//
// An entry maps 4 KB: of a larger page the 4 KB asked for (the L1 TLBs compare one
//   size; a walk of a larger page is short, its entries in the D$)
// perm (M4_PKG's tlb_chk reads it): {NX, NW, NR, X, W, R, U}: the leaf's, and what is an access
//   fault all the same: PMP's, a fetch outside the cacheable memory, all beyond 4 GB. No A or D bit is set
//   (Svade): a leaf with A 0 is a fault, one with D 0 has no W. A page fault is an entry
//   with nothing allowed, an access fault in the walk (an entry of the tables outside the
//   cacheable memory, or that PMP does not let S mode read) one with W and not R, which no
//   leaf has. Neither fault goes into the
//   L2 TLB; the L1's stays until the next sfence.vma, which the specification asks for
//   after a change of the tables
// A page fault, as Spike's walk: not valid, W without R, a bit of 63:54 (no Svnapot, no
//   Svpbmt), a pointer with D, A or U, no leaf at level 0, a large page not aligned, A 0
//
// fl (sfence.vma, a write of satp: whatever their operands, and no ASID is compared):
//   the L2 TLB emptied, the walk given up (a read still out is waited for: M_DROP); who
//   still asks is answered from the new tables. With fk (M4_CORE: the L1 TLBs change between
//   M mode's pages and the others') the L2 TLB keeps its entries, which are never M mode's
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
    input  logic               fk,
    input  logic               sv,               // satp's mode is Sv39
    // the questions, held until answered
    input  logic               d_v,
    input  logic [VA-1:12]     d_vpn,
    input  logic               d_m,              // M mode's own (never translated)
    output logic               d_done,
    input  logic               i_v,
    input  logic [VA-1:12]     i_vpn,
    input  logic               i_m,
    output logic               i_done,
    // the answer (with d_done or i_done)
    output logic [PAW-1:12]    a_ppn,
    output logic [6:0]         a_perm,
    // PMP about a page: M4_SYS answers in the cycle
    output logic [PAW-1:12]    pm_pg,
    output logic               pm_m,
    input  logic [2:0]         pm_deny,
    // an entry of the tables, read through the D$ (held until pt_done)
    output logic               pt_v,
    output logic [PAW-1:3]     pt_pa,
    input  logic               pt_done,
    input  logic [63:0]        pt_q,
    // events (a pulse each)
    output logic               ev_i,             // (a level) what is asked is the fetch's
    output logic               ev_wk,            // (a level) the walker works
    output logic               ev_miss,          // a question the L2 TLB does not answer
    output logic               ev_pt             // an entry of the tables read
);
    localparam int WI = $clog2(WAYS), SI = $clog2(SETS), PPNW = PAW - 12, TW = VA - 12 - SI;
    localparam int EW = TW + PPNW + 7;

    typedef enum logic [3:0] { M_IDLE, M_RD, M_CK, M_PT, M_REQ, M_PTE, M_PL, M_ANS, M_DROP } st_t;
    st_t              st;
    logic             r_d;                       // the data side's
    logic [VA-1:12]   vpn;
    logic [1:0]       lvl;
    logic [43:0]      pg;                        // the page looked at: a table's, then the one found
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
    logic [6:0]                h_perm;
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
        for (int w = 0; w < WAYS; w++) if (hw[w]) begin h_ppn = h_ppn | eq[w][7 +: PPNW]; h_perm = h_perm | eq[w][6:0]; end
    end
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n)  begin v <= '0; rr <= '0; end
        else if (fl) begin if (!fk) v <= '0; end
        else if (wr) begin v[rr][vpn[12 +: SI]] <= 1'b1; rr <= rr + WI'(1); end

    //-----------------------------------------------------------------------
    // the walk
    //-----------------------------------------------------------------------
    logic [8:0]       ix;
    logic             none, dev, tbad;           // no memory there; a device's; a table that cannot be read
    always_comb begin
        case (lvl)
            2'd2:    ix = vpn[38:30];
            2'd1:    ix = vpn[29:21];
            default: ix = vpn[20:12];
        endcase
        none = pg[43:PPNW] != '0 || nomem(pg[27:20]);
        dev  = uncached(pg[27:19]);
        tbad = none || dev || pm_deny[0];
    end
    assign pt_v  = st == M_REQ || st == M_DROP;
    assign pt_pa = {pg[PPNW-1:0], ix};
    assign pm_pg = pg[PPNW-1:0];

    /* verilator lint_off UNUSEDSIGNAL */        // (RSW and G mean nothing here)
    logic [63:0]      pte;
    /* verilator lint_on UNUSEDSIGNAL */
    logic             leaf, pbad, mis, lok;      // lok: a leaf to go by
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
        lok = !pbad && leaf && !mis && pte[6];
    end

    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) st <= M_IDLE;
        else
            case (st)
                M_IDLE:  if ((d_v || i_v) && !fl) st <= (!sv || (d_v ? d_m : i_m)) ? M_PL : M_RD;
                M_RD:    st <= fl ? M_IDLE : M_CK;
                M_CK:    st <= fl ? M_IDLE : (|hw) ? M_ANS : M_PT;
                M_PT:    st <= fl ? M_IDLE : tbad ? M_ANS : M_REQ;
                M_REQ:   if (pt_done) st <= fl ? M_IDLE : M_PTE;
                         else if (fl) st <= M_DROP;
                M_PTE:   st <= fl ? M_IDLE : lok ? M_PL : (pbad || leaf) ? M_ANS : M_PT;
                M_PL:    st <= fl ? M_IDLE : M_ANS;
                M_DROP:  if (pt_done) st <= M_IDLE;
                default: st <= M_IDLE;           // M_ANS
            endcase
    always_ff @(posedge clk) begin
        case (st)
            M_IDLE: begin r_d <= d_v; vpn <= d_v ? d_vpn : i_vpn; lvl <= 2'd2; pg <= 44'(d_v ? d_vpn : i_vpn);
                          pm_m <= d_v ? d_m : i_m; a_perm <= 7'b0001110; wlk <= 1'b0; ok <= 1'b0; end
            M_CK:   begin a_ppn <= h_ppn; a_perm <= h_perm; wlk <= !(|hw); pg <= satp_ppn; end
            M_PT:   a_perm <= 7'b0000100;       // (for tbad; otherwise M_PTE writes it again. tbad comes late from the PMP: Vivado run 30)
            M_REQ:  pte <= pt_q;
            M_PTE:  begin
                ok     <= lok;
                a_perm <= lok ? {3'd0, pte[3], pte[2] && pte[7], pte[1], pte[4]} : 7'd0;
                pg     <= leaf ? pp : pte[53:10];
                lvl    <= lvl - 2'd1;
            end
            M_PL:   begin a_ppn <= pg[PPNW-1:0]; a_perm[6:4] <= pm_deny | {none || dev, none, none}; end
            default: ;
        endcase
    end
    assign d_done  = st == M_ANS && r_d && !fl;
    assign i_done  = st == M_ANS && !r_d && !fl;
    assign ev_miss = st == M_CK && !(|hw) && !fl;
    assign ev_i    = !r_d;
    assign ev_wk   = st == M_PT || st == M_REQ || st == M_PTE || st == M_DROP;
    assign ev_pt   = pt_v && pt_done;

`ifndef SYNTHESIS
    always_ff @(posedge clk) if (rst_n) begin
        if (st == M_CK && !$onehot0(hw)) $error("M4_MMU: a page in two ways of the L2 TLB");
        if ((d_done && (!d_v || d_vpn != vpn)) || (i_done && (!i_v || i_vpn != vpn))) $error("M4_MMU: an answer nobody waits for");
    end
`endif
endmodule
