`timescale 1ns/1ps
//---------------------------------------------------------------------------
// M4_VELS : the vector loads and stores that go element by element (P2 V4; Plan/P2.md 8.8): strided, indexed, segments
//
// Such an instruction is a system µop of M4_SER (Y_VELS): it begins as the ROB's head, with the vector unit and the
// store queue empty and nothing behind it dispatched, so an element that faults finds all before it done and nothing
// after it (vstart says which one it was). M4_SER brings rs1 (x) and rs2 (y), and holds st until done.
//
//   D    is it legal? (registers for each step: 6 cycles, most of them before st)
//   0    the element i, its field f; its index, from a beat of vs2 kept here (ib)
//   1    the segment's address: rs1 and the index, or the last one's and the stride
//   2    the field's address; v0's bit
//   3    is it aligned, is it in the page that is kept (cp)?
//   4    another page comes from M4_VAG's TLB (pg_*); the exceptions. Then it is given on, from registers:
//          to M4_VLSU the piece of 16 bytes (pc_*), if it is not the last one's: elements beside each other in
//          memory are one access
//          a load:  where it is in the piece and in the VRF (el_*); M4_VLSU turns the piece and M4_VSEQ writes it
//          a store: the read of the VRF (xr_*), whose data M4_VSEQ gives to M4_VLSU, turned and put together there
//   All of them go on together (adv). An element that is masked, or before vstart, goes through and does nothing.
//   The end: when M4_VLSU has finished (ls_e).
//
// A segment load that ends early at a fault (vlseg<n>e<w>ff.v) makes vl shorter (wl, nvl); not so its first element.
//---------------------------------------------------------------------------
module M4_VELS #(
    parameter int PAW  = 40,
    parameter int VLEN = 256,
    parameter int AW   = 6                       // a beat of the VRF: {register, beat}
)(
    input  logic             clk,
    input  logic             rst_n,
    input  logic             st,
    input  logic [31:0]      inst,
    input  logic [63:0]      x,
    input  logic [63:0]      y,
    input  logic             vill,               // vtype, vl, vstart
    input  logic [1:0]       vsew,
    input  logic [2:0]       vlmul,
    input  logic [$clog2(VLEN):0]   vl,
    input  logic [$clog2(VLEN)-1:0] vst,
    output logic             done,               // (a cycle) with
    output logic             exc,                // ... an exception: illegal, or at tv
    output logic             ill,
    output logic [4:0]       cause,
    output logic [63:0]      tv,
    output logic             wl,                 // ... vl gets nvl
    output logic [$clog2(VLEN):0]   nvl,
    output logic [$clog2(VLEN)-1:0] nvst,        // ... vstart, if there is an exception that is not illegal
    output logic [$clog2(VLEN)-1:0] m_i,         // v0's bit, 2 cycles later
    input  logic             m_b,
    // a page (M4_VAG's TLB)
    output logic             pg_v,               // until pg_ok
    output logic [63:12]     pg_vpn,
    input  logic             pg_ok,
    input  logic [PAW-1:12]  pg_ppn,
    input  logic [1:0]       pg_flt,             // {an access fault, a page fault}
    // M4_VSEQ: a beat read; sent on to M4_VLSU (xr_s), or in rd 4 cycles later
    output logic             xr_v,
    output logic             xr_s,
    output logic [AW-1:0]    xr_a,
    output logic [15:0]      xr_t,
    output logic [3:0]       xr_r,
    output logic             xr_f,
    input  logic             sb_rdy,
    input  logic [127:0]     rd,
    // M4_VLSU
    output logic             on,                 // (a register)
    output logic             we,
    output logic [1:0]       sz,                 // the elements' size
    output logic             el_v,
    output logic             el_n,               // it is in a new piece
    output logic [3:0]       el_r,               // the piece turned right by this
    output logic [AW-1:0]    el_a,
    output logic [3:0]       el_d,               // its first byte in the beat
    output logic             pc_v,
    output logic [PAW-1:4]   pc_pa,
    input  logic             rm,                 // room for 3 more
    output logic             fl,                 // no more will come
    input  logic             ls_e                // (with fl) all done
);
    localparam int VW = $clog2(VLEN);

    //-----------------------------------------------------------------------
    // the instruction (inst and the state stay as they are: a register for each step)
    //-----------------------------------------------------------------------
    logic               idx, sd, ff, vm, ok;
    logic [2:0]         nf;
    logic [4:0]         vd, vs2;
    logic [1:0]         iz, gd, gi;              // the index's size; the registers of a field, of the indices (log2)
    logic signed [4:0]  lm, el, dl;
    logic [5:0]         nr, ve, ie;              // the registers of all fields; the first one after them, after the indices
    logic               nr_x;                    // more than 8
    logic [63:0]        step;
    logic [VW-1:0]      last;
    assign idx = inst[26]; assign sd = inst[27:26] == 2'b10; assign ff = inst[27:26] == 2'b00 && inst[24]; assign nf = inst[31:29];
    assign vm  = inst[25]; assign vs2 = inst[24:20]; assign vd = inst[11:7]; assign we = inst[5];
    assign lm  = $signed({{2{vlmul[2]}}, vlmul});
    always_ff @(posedge clk) begin
        logic       ov, sp;
        logic [2:0] md, mi;
        iz   <= {inst[14] && inst[13], inst[14] && inst[12]};
        el   <= lm + $signed({3'd0, inst[14] && inst[13], inst[14] && inst[12]}) - $signed({3'd0, vsew});
        sz   <= idx ? vsew : iz;
        dl   <= idx ? lm : el;
        gd   <= dl <= 0 ? 2'd0 : dl[1:0]; gi <= el <= 0 ? 2'd0 : el[1:0];
        nr   <= 6'({3'd0, nf} + 6'd1) << gd;
        nr_x <= (gd == 2'd1 && nf[2]) || (gd == 2'd2 && (|nf[2:1])) || (gd == 2'd3 && (|nf));
        ve   <= {1'b0, vd} + nr; ie <= {1'b0, vs2} + (6'd1 << gi);
        // the indices in what is loaded: the same place, or the end of a wider one's group
        ov = {1'b0, vs2} < ve && {1'b0, vd} < ie;
        sp = nf == 3'd0 && (iz == sz || (iz > sz && vd == vs2) || (iz < sz && el >= 0 && vd < vs2 && ie == ve));
        md = {&gd, gd[1], |gd}; mi = {&gi, gi[1], |gi};
        ok   <= !vill && el >= -5'sd3 && el <= 5'sd3 && !nr_x && ve <= 6'd32 && (vd[2:0] & md) == 3'd0 && (!idx || (vs2[2:0] & mi) == 3'd0) &&
                (we || ((vm || vd != 5'd0) && (!idx || !ov || sp)));
        step <= sd ? y : 64'(7'({4'd0, nf} + 7'd1) << sz);
        last <= VW'(vl - 1'b1);
    end

    //-----------------------------------------------------------------------
    // the states
    //-----------------------------------------------------------------------
    typedef enum logic [2:0] {E_IDLE, E_DEC, E_RUN, E_PG, E_FL, E_WT, E_END} es_t;
    es_t             s;
    logic [3:0]      n;                          // cycles
    logic            flt, bad;                   // an element faults; illegal
    logic            run, v1, v2, v3, v4, adv, iss;  // more to come; the stages; they go on; stage 4's is given on
    logic            xs;                         // a store's element is read
    logic            ixr;                        // a beat of indices is wanted
    logic            hit, mis, a3, a4, stop, rdy;
    always_ff @(posedge clk or negedge rst_n) if (!rst_n) on <= 1'b0; else on <= st && !done;
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin s <= E_IDLE; n <= '0; end
        else begin
            n <= n + 4'd1;
            case (s)
                E_IDLE: begin n <= '0; if (st) s <= E_DEC; end
                E_DEC:  if (n == 4'd2) begin n <= '0; s <= !ok ? E_END : {1'b0, vst} >= vl ? E_WT : E_RUN; end
                E_RUN:  begin
                    n <= '0;
                    if (stop || !(run || v1 || v2 || v3 || v4)) s <= E_FL;
                    else if (v4 && a4 && !hit) s <= E_PG;
                end
                E_PG:   if (pg_ok) s <= E_RUN;
                E_FL:   begin if (fl) n <= '0; if (fl && ls_e) s <= E_WT; end          // (a store's last data are on their way)
                E_WT:   if (n[2]) s <= E_END;                                          // (the last element is written)
                default: s <= E_IDLE;
            endcase
        end
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) fl <= 1'b0; else fl <= s == E_FL && (fl || n == (we ? 4'd8 : 4'd0));
    assign bad = !ok;

    //-----------------------------------------------------------------------
    // 0
    //-----------------------------------------------------------------------
    logic [VW-1:0]   i0, i1, i2, i3, i4, of;
    logic [2:0]      f0;
    logic [5:0]      o0, o1, o2;                 // the field's place in the segment
    logic [AW-1:0]   b0;                         // ... its first beat of the VRF, from vd's
    logic            ib_v, fz, go0, px1, f1, a2, a2_q, lv1;
    logic [127:0]    ib;
    logic [4:0]      iw;                         // a beat of indices on its way
    logic [VW-1:0]   ip;                         // the index's place
    logic [63:0]     q1, iv;
    logic [AW-1:0]   d1, d2, d3, d4;
    logic [3:0]      p1, p2, p3, p4;
    assign of  = i0 << sz;
    assign ip  = i0 << iz;
    assign fz  = f0 == nf;
    assign go0 = run && (!idx || ib_v);
    assign m_i = adv ? i0 : i1;
    always_comb begin
        logic [7:0]  t0;
        logic [15:0] t1;
        logic [31:0] t2;
        t0 = ib[8*ip[3:0] +: 8]; t1 = ib[16*ip[3:1] +: 16]; t2 = ib[32*ip[3:2] +: 32];
        case (iz)
            2'd0:    iv = 64'(t0);
            2'd1:    iv = 64'(t1);
            2'd2:    iv = 64'(t2);
            default: iv = {ib[64*ip[3] + 32 +: 32], t2};
        endcase
    end
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin run <= 1'b0; v1 <= 1'b0; v2 <= 1'b0; v3 <= 1'b0; v4 <= 1'b0; ib_v <= 1'b0; iw <= '0; end
        else begin
            iw <= {iw[3:0], ixr && !xs};
            if (iw[4]) ib_v <= 1'b1;
            if (s == E_DEC) begin run <= n == 4'd2; ib_v <= 1'b0; end
            else if (adv) begin
                v1 <= go0; v2 <= v1; v3 <= v2; v4 <= v3;
                if (go0 && fz) begin
                    if (i0 == last) run <= 1'b0;
                    if (((ip[3:0] + (4'd1 << iz)) & 4'hf) == 4'd0) ib_v <= 1'b0;
                end
            end
            if (stop) begin run <= 1'b0; v1 <= 1'b0; v2 <= 1'b0; v3 <= 1'b0; v4 <= 1'b0; end
        end
    always_ff @(posedge clk) begin
        if (iw[4]) ib <= rd;
        if (s == E_DEC) begin i0 <= '0; f0 <= '0; o0 <= '0; b0 <= '0; end
        else if (adv && go0) begin
            f0 <= fz ? 3'd0 : f0 + 3'd1; o0 <= fz ? 6'd0 : o0 + (6'd1 << sz); b0 <= fz ? '0 : b0 + (AW'(2) << gd);
            if (fz) i0 <= i0 + 1'b1;
        end
        if (adv) begin
            i1 <= i0; o1 <= o0; f1 <= f0 == 3'd0; px1 <= idx || i0 == '0; lv1 <= i0 >= vst;
            q1 <= idx ? iv : i0 == '0 ? 64'd0 : step;
            d1 <= {vd, 1'b0} + b0 + AW'(of[VW-1:4]); p1 <= of[3:0];
        end
    end

    //-----------------------------------------------------------------------
    // 1, 2
    //-----------------------------------------------------------------------
    logic [63:0]     sb, va;                     // the segment's address, the field's
    logic            lv2, fr2;
    assign a2 = lv2 && (vm || (fr2 ? m_b : a2_q));      // (m_b is there in stage 2's first cycle)
    always_ff @(posedge clk) begin
        fr2 <= adv; if (fr2) a2_q <= m_b;
        if (adv) begin
            if (v1 && f1) sb <= (px1 ? x : sb) + q1;
            i2 <= i1; o2 <= o1; lv2 <= lv1; d2 <= d1; p2 <= p1;
            i3 <= i2; a3 <= a2; d3 <= d2; p3 <= p2; va <= sb + 64'(o2);
        end
    end

    //-----------------------------------------------------------------------
    // 3, 4
    //-----------------------------------------------------------------------
    logic            cp_v, np, nw;               // the page kept; another one since the last piece; a new piece
    logic [63:0]     vb;
    logic [63:12]    cp;
    logic [PAW-1:12] cq;
    logic [1:0]      cf;
    logic [11:4]     lp;                         // the last piece
    logic [3:0]      rr;
    assign stop = s == E_RUN && v4 && a4 && (mis || (hit && (|cf)));
    assign iss  = s == E_RUN && v4 && a4 && !mis && hit && !(|cf) && rdy;
    assign adv  = s == E_RUN && (!v4 || !a4 || iss);
    assign nw   = np || vb[11:4] != lp;
    assign rr   = vb[3:0] - p4;
    always_ff @(posedge clk or negedge rst_n) if (!rst_n) pg_v <= 1'b0; else pg_v <= s == E_PG && !pg_ok;
    assign pg_vpn = vb[63:12];
    assign xs   = iss && we;
    assign ixr  = s == E_RUN && run && idx && !ib_v && iw == '0;
    always_ff @(posedge clk) begin
        rdy <= rm && (!we || sb_rdy);
        if (adv) begin
            hit <= cp_v && va[63:12] == cp;
            mis <= (sz[0] && va[0] && !sz[1]) || (sz == 2'd2 && (|va[1:0])) || (sz == 2'd3 && (|va[2:0]));
            i4 <= i3; a4 <= a3; d4 <= d3; p4 <= p3; vb <= va;
        end
        if (s == E_DEC) begin cp_v <= 1'b0; np <= 1'b1; flt <= 1'b0; end
        else begin
            if (pg_v && pg_ok) begin cp_v <= 1'b1; np <= 1'b1; hit <= 1'b1; end
            else if (iss)      np <= 1'b0;
            if (stop) flt <= 1'b1;
        end
        if (pg_v) begin cp <= vb[63:12]; cq <= pg_ppn; cf <= pg_flt; end
        if (iss) lp <= vb[11:4];
        if (stop) begin
            nvst  <= i4; tv <= vb;
            cause <= mis ? (we ? 5'd6 : 5'd4) : cf[1] ? (we ? 5'd7 : 5'd5) : (we ? 5'd15 : 5'd13);
        end else if (s == E_DEC) nvst <= '0;
        // given on
        el_a  <= d4;
        xr_a  <= xs ? d4 : {vs2, 1'b0} + AW'(ip[VW-1:4]);
        xr_r  <= rr; xr_f <= nw;
        xr_t  <= ((16'd1 << (5'd1 << sz)) - 16'd1) << p4;
        pc_pa <= {cq, vb[11:4]};
    end
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin xr_v <= 1'b0; xr_s <= 1'b0; el_v <= 1'b0; pc_v <= 1'b0; end
        else        begin xr_v <= xs || ixr; xr_s <= xs; el_v <= iss && !we; pc_v <= iss && nw; end
    assign el_n = xr_f; assign el_r = xr_r;
    always_ff @(posedge clk) el_d <= p4;

    // the end
    logic sh;                                    // vl is made shorter: no exception
    assign sh    = ff && flt && nvst != '0;
    assign done  = s == E_END;
    assign ill   = bad;
    assign exc   = bad || (flt && !sh);
    assign wl    = done && !bad && sh;
    assign nvl   = {1'b0, nvst};
endmodule : M4_VELS
