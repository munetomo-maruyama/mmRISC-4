`timescale 1ns/1ps
//---------------------------------------------------------------------------
// M4_PLIC : the platform's interrupt controller (P1 S3.3; mmRISC-3's CPU_PLIC): sources
//           1 .. NS, two contexts, M mode (0) and S mode (1) of the hart
//
//   0x000000 + 4*s          the priority of source s (PB bits)
//   0x001000                pending, a bit a source (read only)
//   0x002000 + 0x80*c       enabled in context c, a bit a source
//   0x200000 + 0x1000*c     the context's threshold
//   0x200004 + 0x1000*c     claim (read), complete (write)
//
// A register is 32 bits, in the half of the 8 bytes its address says. A claim is a read (rd)
//   whose address is the register's own: a wider one that covers it claims nothing
// A source's gateway is the level kind: the line sets pending, a claim clears it, and it is
//   not set again before the completion
// Who a context would get, the highest priority above its threshold and of equal ones the
//   lowest number, is a tree of comparisons (none: 0) in two cycles: the threshold and the first
//   two rounds into registers (mp, mi: 8 are left), the other three into best; irq and a claim
//   take it from there (in one cycle: 11 LUT levels, Vivado run 24's worst path, Plan/P1.md 8.27).
//   An access is made 3 cycles after the last one at the earliest (M4_MMIO: X_END, X_IDLE), so
//   a claim sees what the one before left
//---------------------------------------------------------------------------
module M4_PLIC #(
    parameter int NS = 31,                       // up to 31
    parameter int PB = 3
)(
    input  logic          clk,
    input  logic          rst_n,
    input  logic          rd,                    // a read, a write: a cycle each
    input  logic          we,
    input  logic [21:0]   a,
    input  logic [7:0]    be,
    input  logic [63:0]   d,
    output logic [63:0]   q,                     // (with the address)
    input  logic [NS:1]   src,
    output logic [1:0]    irq
);
    localparam int L = 32;                       // the tree's leaves
    localparam int M = 8;                        // its nodes that are registers: M .. 2M-1
    logic [NS:1][PB-1:0] pr;
    logic [NS:1]         pend, rdy;              // rdy: the gateway lets the next one through
    logic [1:0][NS:1]    en;
    logic [1:0][PB-1:0]  th;
    logic [1:0][4:0]     best;
    logic [31:0]         r, w;
    logic                hf, h_pr, h_pd, h_en, h_cx, c, wr;
    logic [4:0]          s;
    assign hf   = a[2];
    assign s    = a[6:2];
    assign h_pr = a[21:7] == '0;
    assign h_pd = a[21:2] == 20'(22'h1000 >> 2);
    assign h_en = a[21:8] == 14'(22'h2000 >> 8) && a[6:2] == '0;
    assign h_cx = a[21:13] == 9'(22'h200000 >> 13) && a[11:3] == '0;
    assign c    = h_en ? a[7] : a[12];
    assign w    = hf ? d[63:32] : d[31:0];
    assign wr   = we && (hf ? be[4] : be[0]);
    always_comb begin
        r = '0;
        if (h_pr) begin for (int i = 1; i <= NS; i++) if (s == 5'(i)) r = r | 32'(pr[i]); end
        else if (h_pd)      r[NS:1] = pend;
        else if (h_en)      r[NS:1] = en[c];
        else if (h_cx)      r = hf ? 32'(best[c]) : 32'(th[c]);
        q = hf ? {r, 32'd0} : {32'd0, r};
    end

    logic [1:0][4:0]             best_n;
    logic [1:0][M-1:0][PB-1:0]   mp, mp_n;       // the priority, the low bits of the number
    logic [1:0][M-1:0][1:0]      mi, mi_n;
    always_comb
        for (int x = 0; x < 2; x++) begin
            logic [2*L-1:1][PB-1:0] tp;
            logic [2*L-1:1][4:0]    ti;
            tp = '0; ti = '0;
            for (int i = 0; i < L; i++) begin
                ti[L + i] = 5'(i);
                if (i >= 1 && i <= NS) if (pend[i] && en[x][i] && pr[i] > th[x]) tp[L + i] = pr[i];
            end
            for (int k = L - 1; k >= 1; k--) begin                 // (equal: the left one's, the lower number)
                tp[k] = tp[2*k + 1] > tp[2*k] ? tp[2*k + 1] : tp[2*k];
                ti[k] = tp[2*k + 1] > tp[2*k] ? ti[2*k + 1] : ti[2*k];
                if (k >= M && k < 2*M) begin                       // into the registers; the rounds after go on from them
                    mp_n[x][k - M] = tp[k];     mi_n[x][k - M] = ti[k][1:0];
                    tp[k] = mp[x][k - M];       ti[k] = {3'(k - M), mi[x][k - M]};
                end
            end
            best_n[x] = ti[1];
        end
    assign irq = {|best[1], |best[0]};

    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            pr <= '0; pend <= '0; rdy <= '1; en <= '0; th <= '0; best <= '0; mp <= '0; mi <= '0;
        end else begin
            best <= best_n; mp <= mp_n; mi <= mi_n;
            for (int i = 1; i <= NS; i++) begin
                if (src[i] && rdy[i]) begin pend[i] <= 1'b1; rdy[i] <= 1'b0; end
                if (rd && h_cx && a[2:0] == 3'd4 && best[c] == 5'(i)) pend[i] <= 1'b0;
                if (wr && h_cx && hf && w == 32'(i) && en[c][i]) rdy[i] <= 1'b1;
                if (wr && h_pr && s == 5'(i)) pr[i] <= w[PB-1:0];
            end
            if (wr && h_en) en[c] <= w[NS:1];
            if (wr && h_cx && !hf) th[c] <= w[PB-1:0];
        end
endmodule
