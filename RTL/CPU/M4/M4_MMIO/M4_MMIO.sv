`timescale 1ns/1ps
//---------------------------------------------------------------------------
// M4_MMIO : what is behind the uncached accesses' port (P1 S3.3): the CLINT, the PLIC,
//           the peripherals' bus outside
//
//   0x0200_0000  64 KB   M4_CLINT
//   0x0C00_0000  4 MB    M4_PLIC
//   the rest             u_*, held until u_done
//
// One access at a time, as M4_UC gives it (c_v held until c_done; its registers):
//   X_IDLE  where it goes
//   X_IN    the CLINT or the PLIC: read into c_rdata, written
//   X_END   c_done
//   X_OUT   u_v, until u_done, which is c_done
//---------------------------------------------------------------------------
module M4_MMIO #(
    parameter int PAW  = 40,
    parameter int TICK = 1,
    parameter int NS   = 31
)(
    input  logic             clk,
    input  logic             rst_n,
    input  logic             c_v,
    input  logic             c_we,
    input  logic [PAW-1:0]   c_addr,
    input  logic [7:0]       c_be,
    input  logic [63:0]      c_wdata,
    output logic             c_done,
    output logic [63:0]      c_rdata,
    output logic             u_v,
    input  logic             u_done,
    input  logic [63:0]      u_rdata,
    input  logic [NS:1]      ext_irq,
    output logic             irq_m_soft,
    output logic             irq_m_timer,
    output logic             irq_m_ext,
    output logic             irq_s_ext,
    output logic [63:0]      mtime
);
    typedef enum logic [1:0] { X_IDLE, X_IN, X_END, X_OUT } st_t;
    st_t         st;
    logic        h_cl, h_pl, r_cl;
    logic [63:0] cq, pq, rq;
    assign h_cl = c_addr[PAW-1:16] == (PAW-16)'(40'h0200_0000 >> 16);
    assign h_pl = c_addr[PAW-1:22] == (PAW-22)'(40'h0C00_0000 >> 22);
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) st <= X_IDLE;
        else
            case (st)
                X_IDLE:  if (c_v) st <= (h_cl || h_pl) ? X_IN : X_OUT;
                X_IN:    st <= X_END;
                X_OUT:   if (u_done) st <= X_IDLE;
                default: st <= X_IDLE;
            endcase
    always_ff @(posedge clk) begin
        if (st == X_IDLE) r_cl <= h_cl;
        if (st == X_IN)   rq   <= r_cl ? cq : pq;
    end
    assign u_v     = st == X_OUT;
    assign c_done  = st == X_END || (st == X_OUT && u_done);
    assign c_rdata = st == X_OUT ? u_rdata : rq;

    logic [1:0] pirq;
    M4_CLINT #(.TICK(TICK)) u_clint (
        .clk(clk), .rst_n(rst_n), .we(st == X_IN && r_cl && c_we), .a(c_addr[15:3]), .be(c_be), .d(c_wdata), .q(cq),
        .msip(irq_m_soft), .timer(irq_m_timer), .mtime(mtime));
    M4_PLIC #(.NS(NS)) u_plic (
        .clk(clk), .rst_n(rst_n), .rd(st == X_IN && !r_cl && !c_we), .we(st == X_IN && !r_cl && c_we), .a(c_addr[21:0]),
        .be(c_be), .d(c_wdata), .q(pq), .src(ext_irq), .irq(pirq));
    assign irq_m_ext = pirq[0];
    assign irq_s_ext = pirq[1];
endmodule
