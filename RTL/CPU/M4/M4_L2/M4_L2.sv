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
//       S_HIT    read, hit: the 8 words asked, one a cycle (c3 the first): c4 the
//                registers at the block RAMs, c5 the block RAMs, c6 their output
//                registers, c7 the half of the 4 banks chosen (rv_* in c8), c8 the
//                word: the first one on r_* in c9, then one a cycle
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
    st_t              st, st_n;
    logic [9:0]       so;                // the same, a bit a state (what follows from a state is to be quick: it goes to the tags)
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
        if (!so[S_IDLE]) gnt = 4'b1000;                          // (the successor's look-up)
        ln = ({(PAW-6){gnt[0]}} & i_line) | ({(PAW-6){gnt[1]}} & d_line) | ({(PAW-6){gnt[2]}} & w_line) | ({(PAW-6){gnt[3]}} & v_line);
    end
    assign take = so[S_IDLE] && (|req);
    assign {d_rdy, i_rdy} = gnt[1:0] & {2{so[S_IDLE]}};
    assign v_rdy = (so[S_IDLE] && gnt[3] && v_v) || nx_t;

    //-----------------------------------------------------------------------
    // the tags {valid, dirty, tag} and the PLRU trees, block RAM
    //-----------------------------------------------------------------------
    logic [SI-1:0]    ini;               // the walk after reset: cur a cycle behind it (its last set: inl)
    logic             inl;
    logic [WAYS-1:0]  tw;                // a tag's write, a bit a way
    logic             tw_vd, tw_di;
    logic [SI-1:0]    ci;                // the set in hand, the walk's too
    logic [WAYS-1:0][TW+1:0] tq;         // (packed: else yosys takes it for a memory)
    assign ci = cur[6 +: SI];
    for (genvar w = 0; w < WAYS; w++) begin : g_tag
        (* ram_style = "block" *) logic [TW+1:0] tm [SETS];
        always_ff @(posedge clk) if (tw[w]) tm[ci] <= {tw_vd, tw_di, cur[PAW-1 -: TW]};
        always_ff @(posedge clk) if (so[S_IDLE] || nx_go) tq[w] <= tm[ln[6 +: SI]];
    end
    logic [WAYS-2:0]  pq, p_n;
    logic             pw;
    (* ram_style = "block" *) logic [WAYS-2:0] pm [SETS];
    always_ff @(posedge clk) if (pw) pm[ci] <= p_n;
    always_ff @(posedge clk) if (so[S_IDLE] || nx_go) pq <= pm[ln[6 +: SI]];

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
    logic [WAYS-1:0]  hv, dv;            // the ways that hit; the dirty ones
    logic             hit;
    logic [WI-1:0]    vic, hw, wy;
    logic [TW-1:0]    ct;              // the tag looked for: cur's, or the successor's
    always_ff @(posedge clk) begin
        logic [WI-1:0] v;
        v = oldest(pq);
        for (int w = WAYS - 1; w >= 0; w--) if (!tq[w][TW+1]) v = WI'(w);
        vic <= v;
        for (int w = 0; w < WAYS; w++) hv[w] <= tq[w][TW+1] && tq[w][TW-1:0] == ct;
        for (int w = 0; w < WAYS; w++) dv[w] <= tq[w][TW+1] && tq[w][TW];
        if (so[S_IDLE] || nx_go) ct <= ln[PAW-1 -: TW];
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
    assign vd = !hit && dv[vic];
    logic             mr_go, rd_on, f_beat, f_last;
    // a read that misses needs the memory; a dirty victim the buffer
    logic             go;                // a miss goes on (c2, or after S_WAIT)
    logic             nr;                // nothing to read from memory
    assign nr    = wr || (cv && vw && full);
    assign go    = (so[S_DEC] && !hit && !(eb_v && (!nr || vd))) || (so[S_WAIT] && !eb_v);
    assign mr_go = go && !nr;
    assign rd_on = so[S_HIT] || so[S_COPY];                   // a word (a beat) asked this cycle
    assign v_wpop = so[S_VW];
    assign ve    = cv && (so[S_HIT] || so[S_VW]) && vb == vl;
    assign nx_go = cv && (so[S_HIT] || so[S_VW]) && nx == 2'd0 && v_v && !(vf && vn);
    assign nx_t  = (ve || so[S_NX]) && nx == 2'd2 && hit && !(|req[2:0]);
    assign f_beat = so[S_FW] && (wr || (m_rvalid && m_rready)); // a word written
    assign f_last = f_beat && cnt == 3'd7;
    // (a dirty victim's words are asked by then; a line's first word on r_* at least 4 cycles
    // after the last one of the line before it: M4_DMISS asks for the next one early, P1 S2.4)
    logic [1:0]       r_q;
    localparam int    PB = 3;  // the read pipe's stage where the words are at the choice of the bank
    logic [PB+1:0]    ps_v, ps_e, ps_s, ps_x;                       // the read pipe: valid, a victim's, its port, a vector's
    logic             pe;                // the pipe empty, r_* quiet (a register: a cycle late; no word is asked in S_FW)
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) pe <= 1'b0;
        else        pe <= !(rd_on || (|ps_v) || r_v || r_q[0]);
    assign m_rready = so[S_FW] && !wr && (cnt != '0 || pe);
    always_comb begin
        st_n = st;
        case (st)
            S_INIT: if (inl) st_n = S_IDLE;
            S_IDLE: if (take) st_n = S_CMP;
            S_CMP:  st_n = S_DEC;
            S_DEC:  st_n = hit ? (wr ? S_FW : (cv && vw) ? S_VW : S_HIT) : !go ? S_WAIT : vd ? S_COPY : (cv && nr) ? S_VW : S_FW;
            S_WAIT: if (go) st_n = vd ? S_COPY : (cv && nr) ? S_VW : S_FW;
            S_HIT, S_VW, S_NX:
                    if (!cv) begin if (cnt == 3'd7) st_n = S_IDLE; end
                    else if (nx_t) st_n = v_we ? S_VW : S_HIT;
                    else if (ve || so[S_NX]) st_n = ((nx == 2'd1 || nx_go) && !(|req[2:0])) ? S_NX : S_IDLE;
            S_COPY: if (cnt == 3'd7) st_n = (cv && nr) ? S_VW : S_FW;
            S_FW:   if (f_last) st_n = !cv ? S_IDLE : vw ? S_VW : S_HIT;
            default: st_n = S_IDLE;
        endcase
    end
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            st <= S_INIT; so <= 10'd1 << S_INIT; inl <= 1'b0; ini <= '0; last <= '0; cnt <= '0; nx <= '0;
        end else begin
            st <= st_n; so <= 10'd1 << st_n; inl <= &ini;
            if (so[S_INIT]) ini <= ini + SI'(1);
            if (take) last <= gnt[0] ? 2'd0 : gnt[1] ? 2'd1 : gnt[2] ? 2'd2 : 2'd3;
            nx <= (so[S_IDLE] || nx_t) ? 2'd0 : (nx_go || nx == 2'd1) ? nx + 2'd1 : nx;
            if ((rd_on && !(so[S_HIT] && cv)) || f_beat) cnt <= cnt + 3'd1;      // (8 words: 0 again after them)
        end
    always_ff @(posedge clk) begin
        if (so[S_IDLE]) begin cur <= ln; wr <= gnt[2]; src <= gnt[1]; cv <= gnt[3]; end
        if (nx_t) cur <= v_line;
        if (so[S_INIT]) cur[6 +: SI] <= ini;
        if (so[S_DEC]) way <= wy; else if (nx_t) way <= hw;
        if (so[S_IDLE] || nx_t) begin vw <= v_we; full <= v_full; vb <= v_b0; vl <= v_b1; vf <= 1'b1; end
        else if (cv && (so[S_HIT] || so[S_VW])) begin vb <= vb + 2'd1; vf <= 1'b0; end
        if (so[S_IDLE] || nx_t || so[S_FW]) vn <= 1'b0; else if (go) vn <= 1'b1;
    end

    // the tag's write: the walk; a dirty line that hits or came (dirty); a fill's end (clean)
    always_comb begin
        tw = '0; tw_vd = 1'b1; tw_di = !(so[S_FW] && !wr);
        if (so[S_INIT])                     begin tw = '1; tw_vd = 1'b0; tw_di = 1'b0; end
        else if (f_last || (so[S_VW] && vf)) tw[way] = 1'b1;
    end
    // the tree: at the fill's or the write's end, and at a read hit's first word
    assign pw  = so[S_INIT] || f_last || (so[S_HIT] && !cv && cnt == 3'd0) || (cv && (so[S_HIT] || so[S_VW]) && vf);
    assign p_n = so[S_INIT] ? '0 : used(pq, way);

    //-----------------------------------------------------------------------
    // the data: 4 banks by the word's low 2 bits; the address {way, set, word[2]}
    //-----------------------------------------------------------------------
    // Each bank in 4 slices of 16 bits, each with its own copy of the addresses
    // (Vivado run 20: a bank's address register drove its 32 block RAMs, fan-out 32
    // across the die, the net alone over the period)
    localparam int AW = WI + SI + 1;
    // What the arrays get, reads and writes alike (so their order stays), in 8 lanes of 16 bits, each with the
    // block RAMs of 2 banks: first the data as it comes and the address, then the data chosen, in registers at
    // the block RAMs. (After P2 V2: 512 KB are about 0.8 mm across in 7 nm, Plan/P2.md 8.5.) The copies are in
    // M4_L2_R, so that no tool makes them one
    logic               ab;              // the address's low bit
    assign ab = (cv && (so[S_HIT] || so[S_VW])) ? vb[1] : cnt[2];
    logic [AW-1:0]      a0;
    logic [3:0]         we0;
    logic [15:0]        be0;
    logic [127:0]       v0;
    logic [63:0]        w0, m0;
    always_ff @(posedge clk) begin
        a0  <= {way, cur[6 +: SI], ab};
        for (int b = 0; b < 4; b++) we0[b] <= (f_beat && cnt[1:0] == 2'(b)) || (so[S_VW] && vb[0] == 1'(b / 2));
        be0 <= v_wbe;
        v0  <= v_wd;
        w0  <= w_data;
        m0  <= m_rdata;
    end
    logic [3:0][63:0]   bq;
    localparam int LW = AW + 2 + 2 + 16; // a lane's: the address, its 2 banks' we, 2 bytes, the data
    for (genvar l = 0; l < 8; l++) begin : g_ln
        logic           sv, sw;          // the vector's, the D$'s
        M4_L2_R #(2) u_s (.clk(clk), .d({so[S_VW], wr}), .q({sv, sw}));
        logic [LW-1:0]  c;
        assign c = {a0, we0[2 + l/4], we0[l/4], be0[2*l +: 2] | {2{~sv}},
                       (v0[16*l +: 16] & {16{sv}}) | (w0[16*(l % 4) +: 16] & {16{~sv & sw}}) | (m0[16*(l % 4) +: 16] & {16{~sv & ~sw}})};
        for (genvar h = 0; h < 2; h++) begin : g_h
            logic [AW-1:0] ra;
            logic          we;
            logic [1:0]    be;
            logic [15:0]   wd, q1;
            M4_L2_R #(LW - 1) u_a (.clk(clk), .d({c[20 +: AW], c[18 + h], c[17:0]}), .q({ra, we, be, wd}));
            (* ram_style = "block" *) logic [15:0] dm [2**AW];
            always_ff @(posedge clk) begin
                if (we && be[0]) dm[ra][7:0]  <= wd[7:0];
                if (we && be[1]) dm[ra][15:8] <= wd[15:8];
            end
            always_ff @(posedge clk) begin q1 <= dm[ra]; bq[2*h + l/4][16*(l % 4) +: 16] <= q1; end
        end
    end
    // the read pipe beside it: stage k is k + 1 cycles after the word was asked. PB: the 4 banks' words are at
    // the first choice; PB + 1: 128 bits (hq: the vector unit's answer); then r_*, or a victim's word (r_data too)
    logic [PB+1:0][2:0] ps_w;
    logic [7:0]         sh;              // the half: a copy for each 16 bits
    logic [3:0]         sw, sp;          // the word in it; r_data takes the pipe's
    for (genvar l = 0; l < 8; l++) begin : g_sh M4_L2_R #(1) u_s (.clk(clk), .d(ps_w[PB-1][1]), .q(sh[l])); end
    for (genvar l = 0; l < 4; l++) begin : g_sw M4_L2_R #(1) u_s (.clk(clk), .d(ps_w[PB][0]), .q(sw[l])); M4_L2_R #(1) u_p (.clk(clk), .d(ps_v[PB]), .q(sp[l])); end
    logic [127:0]       hq;
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) ps_v <= '0;
        else        ps_v <= {ps_v[PB:0], rd_on};
    always_ff @(posedge clk) begin
        ps_x <= {ps_x[PB:0], cv && so[S_HIT]};
        ps_e <= {ps_e[PB:0], so[S_COPY]};
        ps_s <= {ps_s[PB:0], src};
        ps_w <= {ps_w[PB:0], (cv && so[S_HIT]) ? {vb, 1'b0} : cnt};
        for (int i = 0; i < 8; i++) hq[16*i +: 16] <= sh[i] ? bq[2 + i/4][16*(i % 4) +: 16] : bq[i/4][16*(i % 4) +: 16];
    end
    assign w_word = cnt;
    assign w_done = wr && f_last;
    // the words out: a hit's from the pipe, a fill's as they come (never both: m_rready waits until the pipe
    // is empty; what is written for w_* or v_* does not come out). A victim's goes on to the evict buffer
    logic             e_we;
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin r_v <= 1'b0; r_q <= '0; e_we <= 1'b0; end
        else begin
            r_q  <= {r_q[0], r_v};
            r_v  <= (ps_v[PB+1] && !ps_e[PB+1] && !ps_x[PB+1]) || (f_beat && !wr && !cv);
            e_we <= ps_v[PB+1] && ps_e[PB+1];
        end
    always_ff @(posedge clk) begin
        r_d    <= ps_v[PB+1] ? ps_s[PB+1] : src;
        r_word <= ps_v[PB+1] ? ps_w[PB+1] : cnt;
        for (int i = 0; i < 4; i++) r_data[16*i +: 16] <= sp[i] ? (sw[i] ? hq[64 + 16*i +: 16] : hq[16*i +: 16]) : m_rdata[16*i +: 16];
    end
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) rv_v <= 1'b0;
        else        rv_v <= ps_v[PB] && ps_x[PB];
    assign rv_d = hq;

    //-----------------------------------------------------------------------
    // the evict buffer and its write out
    //-----------------------------------------------------------------------
    (* ram_style = "distributed" *) logic [63:0] eb [8];
    logic [PAW-1:6]   eb_a;
    logic [3:0]       e_n;               // words in it
    logic [3:0]       e_w;               // words sent
    logic             evg;               // a victim goes: the cycle after (its first word comes later still)
    logic [TW-1:0]    vt;
    always_ff @(posedge clk) begin
        if (e_we) eb[r_word] <= r_data;
        if (so[S_DEC]) vt <= tq[vic][TW-1:0];
        if (evg) eb_a <= {vt, cur[6 +: SI]};
    end
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            eb_v <= 1'b0; e_n <= '0; e_w <= '0; m_awvalid <= 1'b0; evg <= 1'b0;
        end else begin
            evg <= go && vd;
            if (evg) begin
                eb_v <= 1'b1; e_n <= '0; e_w <= '0; m_awvalid <= 1'b1;
            end else begin
                if (e_we) e_n <= e_n + 4'd1;
                if (m_awvalid && m_awready) m_awvalid <= 1'b0;
                if (m_bvalid && m_bready) eb_v <= 1'b0;
                if (m_wvalid && m_wready) e_w <= e_w + 4'd1;
            end
        end
    assign m_wvalid = eb_v && !m_awvalid && e_w != e_n;             // (each word after the address)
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
    assign ev_miss  = so[S_DEC] && !hit;
    assign ev_evict = go && vd;
endmodule

// registers that are to stay as many as they are written (copies near what they drive)
module M4_L2_R #(parameter int W = 1) (input logic clk, input logic [W-1:0] d, output logic [W-1:0] q);
    (* keep = "true" *) logic [W-1:0] r;
    always_ff @(posedge clk) r <= d;
    assign q = r;
endmodule
