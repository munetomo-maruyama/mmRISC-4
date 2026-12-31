`timescale 1ns/1ps
//---------------------------------------------------------------------------
// M4_L2 : mmRISC-4's L2 cache and the arbiter in front of it (P1 S2.2)
//
// 512 KB, 8 ways, 64-byte lines, write back, write allocate, not inclusive.
// New (mmRISC-3's CPU_L2 read its 4 ways beside the tags and chose a word in
// the cycle of the compare: good for 50 MHz): here the tags first, then the
// data of the chosen way alone, with every block RAM between registers. The
// data is 4 banks (a 64-bit word each, 16K deep: the way is part of the
// address, no mux of the ways), so that a 256-bit port for the vector unit
// (P2) reads the same arrays.
//
// Requests: whole lines only, by 3 ports, one taken at a time, in turn:
//   i_*   the I$'s line read (M4_IMISS)
//   d_*   the D$'s line read (M4_DMISS)
//   w_*   the D$'s dirty line (M4_DMISS): w_v means that all its 8 words
//         are there; w_word asks for one (answered in the same cycle)
// A read is held until its *_rdy, the dirty line until w_done. A read is answered on r_*, 8 words in order
// from the line's base, for the port r_d tells (0 the I$, 1 the D$); no
// ready: whoever asks takes them as they come (4 cycles or more between two lines).
//
//   v_*   the vector unit's (M4_VLSU, P2 V2): some of a line's 4 beats of 16 bytes, v_b0 to v_b1, read
//         (rv_*, in order, no ready) or written (v_wd, v_wbe: a beat in each cycle of v_wpop, all there
//         when it asks). Held until v_rdy. v_full: all 64 bytes are written, so a miss reads no memory
//
//   c0  S_IDLE   a request taken; the tags and the PLRU bits read
//   c1  S_CMP    the 8 tags compared; the victim's way
//   c2  S_DEC    the way encoded; what to do
//       S_HIT    read, hit: the 8 words asked, one a cycle (c3 the first):
//                c4 the block RAMs, c5 their output registers, c6 the bank
//                chosen: the first word on r_* in c7, then one a cycle
//       S_WAIT   a miss that needs the memory, or a dirty victim, waits until
//                the evict buffer is empty
//       S_COPY   a dirty victim's 8 words into the evict buffer (the read of
//                the new line from memory goes out meanwhile)
//       S_FILL   the line from memory, into the arrays and to r_* as it comes
//                (a dirty line of the D$, wr: its words written, on a miss too: no read)
//       S_VW     a vector write's beats; S_HIT its read's. A miss first fills the line (S_FW)
//       S_NX     the next vector request is still being looked up
//   A vector request's successor is looked up (nx) beside its beats, from the first one on: if it hits,
//   and no other port asks, its beats follow without a gap (lines of 3 beats or more). If not it is taken
//   as any other. (A write's tag is written with its first beat, so what is looked up later sees it.)
//
// The evict buffer is written out by an engine of its own beside the next
// requests. A line in it is no longer in the arrays: a read of it misses, and
// waits for the write out's answer (S_WAIT), so memory has it before it is
// read back.
//
// After reset the tags are walked (a set a cycle): no request is taken before.
// Memory: AXI4, 64 bits, bursts of 8 from the line's base. Error answers are
// not looked at yet (S3: the access faults).
//---------------------------------------------------------------------------
module M4_L2 #(
    parameter int PAW   = 40,
    parameter int SIZE  = 512 * 1024,
    parameter int WAYS  = 8,
    // derived
    parameter int SETS  = SIZE / (WAYS * 64),
    parameter int SI    = $clog2(SETS),
    parameter int WI    = $clog2(WAYS),
    parameter int TW    = PAW - 6 - SI
)(
    input  logic             clk,
    input  logic             rst_n,
    // the I$'s line
    input  logic             i_v,
    input  logic [PAW-1:6]   i_line,
    output logic             i_rdy,
    // the D$'s line
    input  logic             d_v,
    input  logic [PAW-1:6]   d_line,
    output logic             d_rdy,
    // the D$'s dirty line
    input  logic             w_v,
    input  logic [PAW-1:6]   w_line,
    output logic [2:0]       w_word,
    input  logic [63:0]      w_data,     // w_word's, in the same cycle
    output logic             w_done,     // its last word is read: w_v falls
    // the vector unit's
    input  logic             v_v,
    input  logic             v_we,
    input  logic [PAW-1:6]   v_line,
    input  logic [1:0]       v_b0,
    input  logic [1:0]       v_b1,
    input  logic             v_full,
    output logic             v_rdy,
    output logic             v_wpop,
    input  logic [127:0]     v_wd,
    input  logic [15:0]      v_wbe,
    output logic             rv_v,
    output logic [127:0]     rv_d,
    // the lines read
    output logic             r_v,
    output logic             r_d,
    output logic [2:0]       r_word,
    output logic [63:0]      r_data,
    // events (the PMU's)
    output logic             ev_req,
    output logic             ev_miss,
    output logic             ev_evict,
    // memory (AXI4)
    output logic             m_arvalid,
    input  logic             m_arready,
    output logic [PAW-1:0]   m_araddr,
    input  logic             m_rvalid,
    output logic             m_rready,
    input  logic [63:0]      m_rdata,
    output logic             m_awvalid,
    input  logic             m_awready,
    output logic [PAW-1:0]   m_awaddr,
    output logic             m_wvalid,
    input  logic             m_wready,
    output logic [63:0]      m_wdata,
    output logic             m_wlast,
    input  logic             m_bvalid,
    output logic             m_bready
);
    typedef enum logic [3:0] { S_INIT, S_IDLE, S_CMP, S_DEC, S_HIT, S_WAIT, S_COPY, S_FW, S_VW, S_NX } st_t;
    st_t              st;
    logic             wr;                // the request: the D$'s dirty line
    logic             src;               // a read's port
    logic [PAW-1:6]   cur;
    logic             cv, vw, full;      // the vector unit's; it writes; the whole line
    logic [1:0]       vb, vl;            // ... its beat, its last one
    logic             vf;                // ... its first beat (S_HIT, S_VW)
    logic             vn;                // ... S_VW on a miss, nothing read
    logic             ve;                // ... its last beat
    logic [1:0]       nx;                // its successor: 1 the tags read, 2 looked up
    logic             nx_go, nx_t;       // ... begins; is taken
    logic [1:0]       last;              // the port served last: 0 i, 1 d, 2 w, 3 v
    logic [2:0]       cnt;               // the words done (S_HIT, S_COPY: asked; S_FW: written)
    logic             eb_v;              // the evict buffer holds a line
    logic [WI-1:0]    way;

    //-----------------------------------------------------------------------
    // c0: the arbiter (in turn after the last one served)
    //-----------------------------------------------------------------------
    logic [3:0]       req, gnt;
    logic             take;
    logic [PAW-1:6]   ln;
    assign req = {v_v, w_v, d_v, i_v};
    always_comb begin
        case (last)
            2'd0:    gnt = req[1] ? 4'b0010 : req[2] ? 4'b0100 : req[3] ? 4'b1000 : {3'b0, req[0]};
            2'd1:    gnt = req[2] ? 4'b0100 : req[3] ? 4'b1000 : req[0] ? 4'b0001 : {2'b0, req[1], 1'b0};
            2'd2:    gnt = req[3] ? 4'b1000 : req[0] ? 4'b0001 : req[1] ? 4'b0010 : {1'b0, req[2], 2'b0};
            default: gnt = req[0] ? 4'b0001 : req[1] ? 4'b0010 : req[2] ? 4'b0100 : {req[3], 3'b0};
        endcase
        if (st != S_IDLE) gnt = 4'b1000;                          // (the successor's look-up)
        ln = ({(PAW-6){gnt[0]}} & i_line) | ({(PAW-6){gnt[1]}} & d_line) | ({(PAW-6){gnt[2]}} & w_line) | ({(PAW-6){gnt[3]}} & v_line);
    end
    assign take = st == S_IDLE && (|req);
    assign {d_rdy, i_rdy} = gnt[1:0] & {2{st == S_IDLE}};
    assign v_rdy = (st == S_IDLE && gnt[3] && v_v) || nx_t;

    //-----------------------------------------------------------------------
    // the tags {valid, dirty, tag} and the PLRU trees, block RAM
    //-----------------------------------------------------------------------
    logic [SI-1:0]    ini;
    logic [WAYS-1:0]  tw;                // a tag's write, a bit a way
    logic             tw_vd, tw_di;
    logic [SI-1:0]    ci;                // the set in hand, or the walk's
    logic [WAYS-1:0][TW+1:0] tq;         // (packed: else yosys takes it for a memory)
    assign ci = st == S_INIT ? ini : cur[6 +: SI];
    for (genvar w = 0; w < WAYS; w++) begin : g_tag
        (* ram_style = "block" *) logic [TW+1:0] tm [SETS];
        always_ff @(posedge clk) if (tw[w]) tm[ci] <= {tw_vd, tw_di, cur[PAW-1 -: TW]};
        always_ff @(posedge clk) if (st == S_IDLE || nx_go) tq[w] <= tm[ln[6 +: SI]];
    end
    logic [WAYS-2:0]  pq, p_n;
    logic             pw;
    (* ram_style = "block" *) logic [WAYS-2:0] pm [SETS];
    always_ff @(posedge clk) if (pw) pm[ci] <= p_n;
    always_ff @(posedge clk) if (st == S_IDLE || nx_go) pq <= pm[ln[6 +: SI]];

    // the way the tree points at (a bit: 1 = the right half is older)
    function automatic logic [WI-1:0] oldest(input logic [WAYS-2:0] t);
        int n; logic [WI-1:0] w;
        n = 0; w = '0;
        for (int l = 0; l < WI; l++) begin w[WI-1-l] = t[n]; n = 2*n + 1 + 32'(t[n]); end
        oldest = w;
    endfunction
    // after a use of way a: every node on its path points away from it
    function automatic logic [WAYS-2:0] used(input logic [WAYS-2:0] t, input logic [WI-1:0] a);
        int n; logic [WAYS-2:0] r;
        n = 0; r = t;
        for (int l = 0; l < WI; l++) begin r[n] = ~a[WI-1-l]; n = 2*n + 1 + 32'(a[WI-1-l]); end
        used = r;
    endfunction

    //-----------------------------------------------------------------------
    // c1: the compare, the victim (an invalid way, else the tree's)
    //-----------------------------------------------------------------------
    logic [WAYS-1:0]  hv;
    logic             hit;
    logic [WI-1:0]    vic, hw, wy;
    logic [TW-1:0]    ct;              // the tag looked for: cur's, or the successor's
    always_ff @(posedge clk) begin
        logic [WI-1:0] v;
        v = oldest(pq);
        for (int w = WAYS - 1; w >= 0; w--) if (!tq[w][TW+1]) v = WI'(w);
        vic <= v;
        for (int w = 0; w < WAYS; w++) hv[w] <= tq[w][TW+1] && tq[w][TW-1:0] == ct;
        if (st == S_IDLE || nx_go) ct <= ln[PAW-1 -: TW];
    end

    //-----------------------------------------------------------------------
    // c2: the way, what to do
    //-----------------------------------------------------------------------
    assign hit = |hv;
    always_comb begin
        hw = '0;
        for (int w = 0; w < WAYS; w++) if (hv[w]) hw = hw | WI'(w);
        wy = hit ? hw : vic;
    end
    logic             vd;                // the victim dirty (c2 on: the tags' outputs stay until the next request)
    assign vd = !hit && tq[vic][TW+1] && tq[vic][TW];
    logic             mr_go, rd_on, f_beat, f_last;
    // a read that misses needs the memory; a dirty victim the buffer
    logic             go;                // a miss goes on (c2, or after S_WAIT)
    logic             nr;                // nothing to read from memory
    assign nr    = wr || (cv && vw && full);
    assign go    = (st == S_DEC && !hit && !(eb_v && (!nr || vd))) || (st == S_WAIT && !eb_v);
    assign mr_go = go && !nr;
    assign rd_on = st == S_HIT || st == S_COPY;                   // a word (a beat) asked this cycle
    assign v_wpop = st == S_VW;
    assign ve    = cv && (st == S_HIT || st == S_VW) && vb == vl;
    assign nx_go = cv && (st == S_HIT || st == S_VW) && nx == 2'd0 && v_v && !(vf && vn);
    assign nx_t  = (ve || st == S_NX) && nx == 2'd2 && hit && !(|req[2:0]);
    assign f_beat = st == S_FW && (wr || (m_rvalid && m_rready)); // a word written
    assign f_last = f_beat && cnt == 3'd7;
    // (a dirty victim's words are asked by then; a line's first word on r_* at least 4 cycles
    // after the last one of the line before it: M4_DMISS asks for the next one early, P1 S2.4)
    logic [1:0]       r_q;
    logic [2:0]       ps_v, ps_e, ps_s, ps_x;                       // the read pipe: valid, a victim's, its port, a vector's
    assign m_rready = st == S_FW && !wr && (cnt != '0 || !(r_v || (|r_q) || (|ps_v)));
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            st <= S_INIT; ini <= '0; last <= '0; cnt <= '0; nx <= '0;
        end else begin
            case (st)
                S_INIT: begin ini <= ini + SI'(1); if (&ini) st <= S_IDLE; end
                S_IDLE: if (take) begin
                            st <= S_CMP;
                            last <= gnt[0] ? 2'd0 : gnt[1] ? 2'd1 : gnt[2] ? 2'd2 : 2'd3;
                        end
                S_CMP:  st <= S_DEC;
                S_DEC:  st <= hit ? (wr ? S_FW : (cv && vw) ? S_VW : S_HIT) : !go ? S_WAIT : vd ? S_COPY : (cv && nr) ? S_VW : S_FW;
                S_WAIT: if (go) st <= vd ? S_COPY : (cv && nr) ? S_VW : S_FW;
                S_HIT, S_VW, S_NX:
                        if (!cv) begin if (cnt == 3'd7) st <= S_IDLE; end
                        else if (nx_t) st <= v_we ? S_VW : S_HIT;
                        else if (ve || st == S_NX) st <= ((nx == 2'd1 || nx_go) && !(|req[2:0])) ? S_NX : S_IDLE;
                S_COPY: if (cnt == 3'd7) st <= (cv && nr) ? S_VW : S_FW;
                S_FW:   if (f_last) st <= !cv ? S_IDLE : vw ? S_VW : S_HIT;
                default: st <= S_IDLE;
            endcase
            nx <= (st == S_IDLE || nx_t) ? 2'd0 : (nx_go || nx == 2'd1) ? nx + 2'd1 : nx;
            if ((rd_on && !(st == S_HIT && cv)) || f_beat) cnt <= cnt + 3'd1;      // (8 words: 0 again after them)
        end
    always_ff @(posedge clk) begin
        if (st == S_IDLE) begin cur <= ln; wr <= gnt[2]; src <= gnt[1]; cv <= gnt[3]; end
        if (nx_t) cur <= v_line;
        if (st == S_DEC) way <= wy; else if (nx_t) way <= hw;
        if (st == S_IDLE || nx_t) begin vw <= v_we; full <= v_full; vb <= v_b0; vl <= v_b1; vf <= 1'b1; end
        else if (cv && (st == S_HIT || st == S_VW)) begin vb <= vb + 2'd1; vf <= 1'b0; end
        if (st == S_IDLE || nx_t || st == S_FW) vn <= 1'b0; else if (go) vn <= 1'b1;
    end

    // the tag's write: the walk; a dirty line that hits or came (dirty); a fill's end (clean)
    always_comb begin
        tw = '0; tw_vd = 1'b1; tw_di = !(st == S_FW && !wr);
        if (st == S_INIT)                     begin tw = '1; tw_vd = 1'b0; tw_di = 1'b0; end
        else if (f_last || (st == S_VW && vf)) tw[way] = 1'b1;
    end
    // the tree: at the fill's or the write's end, and at a read hit's first word
    assign pw  = st == S_INIT || f_last || (st == S_HIT && !cv && cnt == 3'd0) || (cv && (st == S_HIT || st == S_VW) && vf);
    assign p_n = st == S_INIT ? '0 : used(pq, way);

    //-----------------------------------------------------------------------
    // the data: 4 banks by the word's low 2 bits; the address {way, set, word[2]}
    //-----------------------------------------------------------------------
    // Each bank in 4 slices of 16 bits, each with its own copy of the addresses
    // (Vivado run 20: a bank's address register drove its 32 block RAMs, fan-out 32
    // across the die, the net alone over the period)
    localparam int AW = WI + SI + 1;
    (* keep = "true" *) logic [3:0][3:0][AW-1:0] ra, wa;           // (a copy a bank and slice)
    logic [3:0]         we;
    logic [3:0][7:0]    wbe;
    logic               ab;              // the address's low bit
    assign ab = (cv && (st == S_HIT || st == S_VW)) ? vb[1] : cnt[2];
    (* keep = "true" *) logic [3:0][63:0]   wd;
    logic [3:0][63:0]   bq;
    for (genvar b = 0; b < 4; b++) begin : g_bank
        for (genvar c = 0; c < 4; c++) begin : g_sl
            (* ram_style = "block" *) logic [15:0] dm [2**AW];
            logic [15:0] q1;
            always_ff @(posedge clk) begin
                if (we[b] && wbe[b][2*c])     dm[wa[b][c]][7:0]  <= wd[b][c*16 +: 8];
                if (we[b] && wbe[b][2*c + 1]) dm[wa[b][c]][15:8] <= wd[b][c*16 + 8 +: 8];
            end
            always_ff @(posedge clk) begin q1 <= dm[ra[b][c]]; bq[b][c*16 +: 16] <= q1; end
        end
    end
    // the read pipe: p1 the address registers, p2 the block RAMs, p3 their
    // output registers, then r_* (a read) or the evict buffer (a victim)
    logic [2:0][2:0]  ps_w;
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) ps_v <= '0;
        else        ps_v <= {ps_v[1:0], rd_on};
    always_ff @(posedge clk) begin
        ra   <= {16{way, cur[6 +: SI], ab}};
        ps_x <= {ps_x[1:0], cv && st == S_HIT};
        ps_e <= {ps_e[1:0], st == S_COPY};
        ps_s <= {ps_s[1:0], src};
        ps_w <= {ps_w[1:0], (cv && st == S_HIT) ? {vb, 1'b0} : cnt};
        for (int b = 0; b < 4; b++) begin
            we[b]  <= (f_beat && cnt[1:0] == 2'(b)) || (st == S_VW && vb[0] == 1'(b / 2));
            wbe[b] <= st == S_VW ? v_wbe[8 * (b % 2) +: 8] : 8'hff;
            wd[b]  <= st == S_VW ? v_wd[64 * (b % 2) +: 64] : wr ? w_data : m_rdata;
        end
        wa   <= {16{way, cur[6 +: SI], ab}};
    end
    assign w_word = cnt;
    assign w_done = wr && f_last;
    // the words out: a hit's from the pipe, a fill's as they come (never both:
    // a fill begins 3 cycles or more after the last request's words were asked,
    // and its first beat later still)
    logic [63:0] bw;
    assign bw = bq[ps_w[2][1:0]];
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin r_v <= 1'b0; r_q <= '0; end
        else begin  r_q <= {r_q[0], r_v}; r_v <= (ps_v[2] && !ps_e[2] && !ps_x[2]) || (f_beat && !wr && !cv); end
    always_ff @(posedge clk) begin
        r_d    <= (ps_v[2] && !ps_e[2]) ? ps_s[2] : src;
        r_word <= (ps_v[2] && !ps_e[2]) ? ps_w[2] : cnt;
        r_data <= (ps_v[2] && !ps_e[2]) ? bw : m_rdata;
    end

    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) rv_v <= 1'b0;
        else        rv_v <= ps_v[2] && ps_x[2];
    always_ff @(posedge clk) rv_d <= ps_w[2][1] ? bq[3:2] : bq[1:0];

    //-----------------------------------------------------------------------
    // the evict buffer and its write out
    //-----------------------------------------------------------------------
    (* ram_style = "distributed" *) logic [63:0] eb [8];
    logic [PAW-1:6]   eb_a;
    logic [3:0]       e_n;               // words in it
    logic [3:0]       e_w;               // words sent
    logic             e_we;
    assign e_we  = ps_v[2] && ps_e[2];
    always_ff @(posedge clk) begin
        if (e_we) eb[ps_w[2]] <= bw;
        if (go && vd) eb_a <= {tq[vic][TW-1:0], cur[6 +: SI]};
    end
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            eb_v <= 1'b0; e_n <= '0; e_w <= '0; m_awvalid <= 1'b0;
        end else begin
            if (go && vd) begin
                eb_v <= 1'b1; e_n <= '0; e_w <= '0; m_awvalid <= 1'b1;
            end else begin
                if (e_we) e_n <= e_n + 4'd1;
                if (m_awvalid && m_awready) m_awvalid <= 1'b0;
                if (m_bvalid && m_bready) eb_v <= 1'b0;
                if (m_wvalid && m_wready) e_w <= e_w + 4'd1;
            end
        end
    assign m_wvalid = eb_v && !m_awvalid && e_w < e_n;             // (each word after the address)
    assign m_wdata  = eb[e_w[2:0]];
    assign m_wlast  = e_w[2:0] == 3'd7;
    assign m_bready = e_w[3];
    assign m_awaddr = {eb_a, 6'd0};

    // the read from memory
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n)                          m_arvalid <= 1'b0;
        else if (mr_go)                      m_arvalid <= 1'b1;
        else if (m_arready)                  m_arvalid <= 1'b0;
    assign m_araddr = {cur, 6'd0};

    assign ev_req   = take || nx_t;
    assign ev_miss  = st == S_DEC && !hit;
    assign ev_evict = go && vd;
endmodule
