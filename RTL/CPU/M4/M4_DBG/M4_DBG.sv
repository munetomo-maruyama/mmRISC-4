`timescale 1ns/1ps
//---------------------------------------------------------------------------
// M4_DBG : the hart's side of debug (P1 S3.4): what answers the Debug Module (RTL/CPU/DBG's
//          DBG_DM, its hart_* and reg_*) for the core. The halts and the way into and out of
//          debug mode are M4_SYS's; here are the register accesses and the resume
//
// Halted (dm, and the stores committed before it written: sq_e), the core is empty and its fetch
//   held. What is needed then runs with what is there already:
//     a CSR   M4_SYS runs a CSR instruction made here (x_*, beside M4_SER's, idle now), with the
//             debugger's rights
//     a GPR   the core runs one instruction from DBG_PC and an ebreak: csrw dscratch0, xN or
//             csrr xN, dscratch0 (run_i: M4_IMISS makes the line of it), and dscratch0 is the
//             CSR above. Before it the I$ is emptied (iv_v: 128 cycles), so that the line is
//             asked for again
//     an FPR  (P1 S4.3) the same with three instructions, x1 the way between: read, csrw dscratch0,
//             x1; fmv.x.d x1, fN; csrrw x1, dscratch0, x1. Written, csrrw x1, dscratch0, x1;
//             fmv.d.x fN, x1; csrrw x1, dscratch0, x1. (A write makes mstatus.FS dirty.)
//     32 bits a write keeps the upper half: read, then written
//   The resume: the I$ emptied (it may hold debug mode's lines), after a debugger's write to
//   memory (mem_wr) the D$ written back first, so that a software breakpoint is fetched; then
//   d_res. dscratch0 is not the debugger's to use (hartinfo says so)
// An error: no such register, an FPR with mstatus.FS off (the debugger turns it on first: x1 must
//   not be left changed), a write of a read-only one, the hart running
//---------------------------------------------------------------------------
module M4_DBG
    import M4_PKG::*;
(
    input  logic             clk,
    input  logic             rst_n,
    // the Debug Module
    input  logic             hart_resumereq,     // a pulse
    output logic             hart_halted,
    output logic             hart_running,
    output logic             hart_resumed,       // a pulse
    input  logic             reg_req,            // a pulse
    input  logic             reg_wr,
    input  logic [15:0]      reg_regno,
    input  logic             reg_size64,
    input  logic [63:0]      reg_wdata,
    output logic             reg_ack,            // a pulse
    output logic [63:0]      reg_rdata,
    output logic             reg_err,
    input  logic             mem_wr,             // a pulse: the debugger wrote memory
    // M4_SYS
    input  logic             dm,
    output logic             d_run,
    output logic             d_res,
    input  logic             d_end,
    input  logic             d_ok,
    output logic             x_v,                // a CSR instruction, until x_done
    output logic [31:0]      x_inst,
    output logic [63:0]      x_src,
    input  logic             x_done,
    input  logic [63:0]      x_q,
    input  logic             x_exc,
    input  logic             fs_off,             // mstatus.FS is off
    // the core
    input  logic             sq_e,               // no committed store left
    output logic             cl_v,               // the D$ written back, until cl_done
    input  logic             cl_done,
    output logic             iv_v,               // the I$ emptied, until iv_done
    input  logic             iv_done,
    output logic [2:0][31:0] run_i               // ebreaks after them
);
    localparam logic [11:0] DS0 = 12'h7B2;
    typedef enum logic [3:0] { D_IDLE, D_CRD, D_CWR, D_GIV, D_GRUN, D_CL, D_IV, D_RES, D_ACK } st_t;
    st_t         st;
    logic        wr, s64, gpr, fpr, gw, mw;      // gpr: a GPR or an FPR; gw: the sequence writes it
    logic        bad;
    assign bad = !hart_halted || reg_regno >= 16'h1040 || (reg_regno >= 16'h1020 && fs_off);
    logic [11:0] csr;
    logic [4:0]  rn;
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            st <= D_IDLE; hart_halted <= 1'b0; hart_resumed <= 1'b0; reg_ack <= 1'b0; mw <= 1'b0;
            d_run <= 1'b0; d_res <= 1'b0; x_v <= 1'b0; cl_v <= 1'b0; iv_v <= 1'b0;
        end else begin
            hart_halted  <= dm && !d_res && (hart_halted || sq_e);
            hart_resumed <= d_res;
            reg_ack <= 1'b0; d_run <= 1'b0; d_res <= 1'b0;
            mw <= mem_wr || (mw && !(st == D_CL && cl_done));
            case (st)
                D_IDLE:
                    if (reg_req) begin
                        if (bad) st <= D_ACK;
                        else if (reg_regno[12] && !(reg_wr && reg_size64)) begin st <= D_GIV; iv_v <= 1'b1; end
                        else begin st <= (reg_wr && reg_size64) ? D_CWR : D_CRD; x_v <= 1'b1; end
                    end else if (hart_resumereq && hart_halted) begin
                        st <= mw ? D_CL : D_IV; cl_v <= mw; iv_v <= !mw;
                    end
                // a CSR read, or dscratch0 after a GPR's sequence
                D_CRD:  if (x_done) begin
                            x_v <= wr && !x_exc;
                            st  <= (wr && !x_exc) ? D_CWR : D_ACK;
                        end
                // a CSR written, or dscratch0 before a GPR's sequence
                D_CWR:  if (x_done) begin
                            x_v  <= 1'b0;
                            st   <= gpr ? D_GIV : D_ACK;
                            iv_v <= gpr;
                        end
                        else x_v <= 1'b1;
                D_GIV:  if (iv_done) begin iv_v <= 1'b0; d_run <= 1'b1; st <= D_GRUN; end
                D_GRUN: if (d_end) begin
                            st  <= (gw || !d_ok) ? D_ACK : D_CRD;
                            x_v <= !gw && d_ok;
                        end
                D_CL:   if (cl_done) begin cl_v <= 1'b0; iv_v <= 1'b1; st <= D_IV; end
                D_IV:   if (iv_done) begin iv_v <= 1'b0; d_res <= 1'b1; st <= D_RES; end
                D_RES:  st <= D_IDLE;
                default: begin reg_ack <= 1'b1; st <= D_IDLE; end          // D_ACK
            endcase
        end
    always_ff @(posedge clk) begin
        if (st == D_IDLE) begin
            wr <= reg_wr; s64 <= reg_size64; gpr <= reg_regno[12]; fpr <= reg_regno[5]; rn <= reg_regno[4:0];
            csr <= reg_regno[12] ? DS0 : reg_regno[11:0];
            gw <= reg_wr && reg_size64;
            if (reg_req) begin
                reg_rdata <= reg_wdata;
                reg_err   <= bad;
            end
        end
        if (st == D_CRD && x_done) begin
            if (!wr)       reg_rdata <= x_q;
            else if (!s64) reg_rdata[63:32] <= x_q[63:32];
            gw <= 1'b1;
        end
        if ((st == D_CRD || st == D_CWR) && x_done) reg_err <= x_exc;
        if (st == D_GRUN && d_end) reg_err <= !d_ok;
    end
    assign hart_running = !hart_halted;
    assign x_src  = reg_rdata;
    // csrrw x0, csr, x1 (its rs1's value is x_src) or csrrs x0, csr, x0
    assign x_inst = {csr, st == D_CWR ? {5'd1, 3'b001} : {5'd0, 3'b010}, 5'd0, 7'h73};
    // csrrs xN, dscratch0, x0 or csrrw x0, dscratch0, xN
    // for an FPR: x1 and dscratch0 exchanged, or x1 put into it; fmv.d.x fN, x1 or fmv.x.d x1, fN; exchanged
    localparam logic [31:0] EBRK = 32'h0010_0073, XCHG = {DS0, 5'd1, 3'b001, 5'd1, 7'h73};
    always_comb
        if (fpr) begin
            run_i[0] = gw ? XCHG : {DS0, 5'd1, 3'b001, 5'd0, 7'h73};
            run_i[1] = gw ? {7'b1111001, 5'd0, 5'd1, 3'b000, rn, 7'h53} : {7'b1110001, 5'd0, rn, 3'b000, 5'd1, 7'h53};
            run_i[2] = XCHG;
        end else begin
            run_i[0] = gw ? {DS0, 5'd0, 3'b010, rn, 7'h73} : {DS0, rn, 3'b001, 5'd0, 7'h73};
            run_i[1] = EBRK;
            run_i[2] = EBRK;
        end
endmodule
