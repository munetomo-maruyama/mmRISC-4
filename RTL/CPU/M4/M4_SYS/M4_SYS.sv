`timescale 1ns/1ps
//---------------------------------------------------------------------------
// M4_SYS : the CSRs, the system instructions and the trap entry (P1 S3.1)
//
// mmRISC-3's CORE_CSR (RTL/CPU/CORE) holds the state: the CSRs, the level, the
//   counters, the delegation and the interrupts' choice. It answers in the
//   cycle it is asked, which is too long beside anything else at 115 MHz, so
//   it stands between registers here. All that uses it is rare and runs alone
//   at the ROB's head: the cycles this takes are not seen.
//
// A system µop (x_v, from M4_SER: at the ROB's head, nothing before it left, the
//   next not dispatched; held until x_done):
//     S_CK   its rights are checked; CORE_CSR reads its CSR (two cycles)
//     S_RD   the value read, into registers
//     S_OP   the value to write (csrrs / csrrc) from what was read
//     S_WR   written; mret, sret: the level and mstatus changed
//     S_END  x_done, with x_q (rd's value), or x_exc (an illegal instruction; nothing
//            was written), or x_rf: what follows is fetched again, from x_pc (after a
//            CSR write, sfence.vma, mret or sret)
//   wfi waits in S_WFI for an interrupt pending and enabled in mie (whatever mstatus
//   says); it is done at once then, and the interrupt is taken before the next µop
//
// A trap (t_v: the ROB's trap or an interrupt it took; a pulse, registers):
//     t + 1  CORE_CSR's trap entry; its vector, registered
//     t + 2  v_v, v_pc: fetch goes on there
//   Until v_v the core keeps fetch stopped. mtval: an illegal instruction's bits (t_inst),
//   the address of the others that have one (t_addr), an ebreak's pc, else 0
//
// irq: an interrupt to take (a register); the core's ROB takes it between two µops,
//   not while a µop here has begun (x_v). irq_code goes with it: the cause at the cycle of
//   t_v is t_icode, which the core took with irq (the level of a line may change)
//
// The counters: instret counts cmt_n a cycle late. An instruction that writes minstret does
//   not count itself; one that writes mcountinhibit counts under the old bit (as Spike
//   does, and mmRISC-3's OOO_CSRU, from which this comes)
//
// PMP (S3.3): the entries are CORE_CSR's; M4_PMP says here what may be done with one page
//   (pm_*, M4_MMU's question, combinational between its registers). lock: an entry is locked, so
//   machine mode's accesses are checked too. A write of a PMP register empties the TLBs
//
// Not yet: debug and the triggers (their CSRs exist: their ports are tied here)
//---------------------------------------------------------------------------
module M4_SYS
    import M4_PKG::*;
#(
    parameter logic [63:0] HART_ID = 64'd0,
    parameter logic [63:0] MISA = (64'd2 << 62) | 64'h14_1105      // I M A C S U (F, D: S4)
)(
    input  logic             clk,
    input  logic             rst_n,
    // a system µop at the ROB's head (held until x_done)
    input  logic             x_v,
    input  logic [2:0]       x_op,               // Y_*
    input  logic [31:0]      x_inst,
    input  logic [63:0]      x_src,              // rs1 (with x_v)
    input  logic [VA-1:1]    x_next,             // the pc after it
    output logic             x_done,             // a pulse; the rest with it
    output logic [63:0]      x_q,
    output logic             x_exc,              // an illegal instruction
    output logic             x_rf,               // fetch again, from x_pc
    output logic [VA-1:1]    x_pc,
    output logic             x_tlb,              // an sfence.vma done, satp or PMP written: the TLBs emptied
    // a trap
    input  logic             t_v,
    input  logic             t_int,
    input  logic [4:0]       t_cause,            // an exception's
    input  logic [4:0]       t_icode,            // an interrupt's
    input  logic [VA-1:1]    t_pc,
    input  logic [31:0]      t_inst,
    input  logic [63:0]      t_addr,
    output logic             v_v,
    output logic [VA-1:1]    v_pc,
    // interrupts
    input  logic             irq_m_soft,
    input  logic             irq_m_timer,
    input  logic             irq_m_ext,
    input  logic             irq_s_ext,
    input  logic [63:0]      mtime,
    output logic             irq,
    output logic [4:0]       irq_code,
    // the commits; the counters' events (M4_PMU)
    input  logic [2:0]       cmt_v,
    input  logic [30:0][3:0] hpm_ev,
    // the state (registers)
    output logic [1:0]       priv,
    output logic [63:0]      satp,
    output logic             sum,
    output logic             mxr,
    output logic             mprv,
    output logic [1:0]       mpp,
    output logic             cbze,               // cbo.zero is allowed at this level
    // PMP: a page, asked in machine mode or not
    output logic             lock,
    input  logic [39:12]     pm_pg,
    input  logic             pm_m,
    output logic [2:0]       pm_deny             // {fetch, store, load}
);
    localparam int PMPN = 8, TRG = 4, NEV = 31, EVW = 4;
    localparam logic [1:0] PU = 2'b00, PS = 2'b01, PM = 2'b11;

    typedef enum logic [2:0] { S_IDLE, S_CK, S_RD, S_OP, S_WR, S_WFI, S_END } st_t;
    st_t          st;

    // the µop's registers
    logic [2:0]   op;
    logic [31:0]  inst;
    logic [63:0]  src;
    logic [11:0]  a;
    logic         imm, wants;
    assign a = inst[31:20];

    //-----------------------------------------------------------------------
    // CORE_CSR and what it says
    //-----------------------------------------------------------------------
    logic [63:0]  rd_data, rmw_data, tvec64, mret64, sret64;
    logic         ex_exists, ex_ro, ex_dn, tvm, tw, tsr, m_cbze, s_cbze, irq_req, irq_any;
    logic [4:0]   irq_cs;
    logic [1:0]   fs;
    logic         wr_en, mret_en, sret_en;
    logic [63:0]  wdata;
    logic         te_v, te_i;
    logic [4:0]   te_c;
    logic [VA-1:1] te_pc;
    logic [63:0]  te_tv;
    logic [3:0]   ir_inc;
    logic         ir_force;

    //-----------------------------------------------------------------------
    // the µop
    //-----------------------------------------------------------------------
    logic         ill, r_ill, wake;
    logic [63:0]  r_q, r_m;
    always_comb begin
        case (op)
            Y_CSR:   ill = !ex_exists || ex_dn || (wants && ex_ro) ||
                           (fs == 2'b00 && (a == 12'h001 || a == 12'h002 || a == 12'h003));
            Y_MRET:  ill = priv != PM;
            Y_SRET:  ill = priv == PU || (priv == PS && tsr);
            Y_WFI:   ill = priv != PM && (tw || priv == PU);       // (in U at once: a time limit of 0)
            Y_SFENCE: ill = priv == PU || (priv == PS && tvm);
            default: ill = 1'b0;
        endcase
    end
    assign wr_en   = st == S_WR && !r_ill && op == Y_CSR && wants;
    assign mret_en = st == S_WR && !r_ill && op == Y_MRET;
    assign sret_en = st == S_WR && !r_ill && op == Y_SRET;

    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            st <= S_IDLE; x_done <= 1'b0; x_exc <= 1'b0; x_rf <= 1'b0; x_tlb <= 1'b0; wake <= 1'b0;
        end else begin
            x_done <= 1'b0; x_exc <= 1'b0; x_rf <= 1'b0; x_tlb <= 1'b0;
            wake   <= irq_any;
            case (st)
                S_IDLE: if (x_v && !x_done) st <= S_CK;
                S_CK:   st <= S_RD;
                S_RD:   st <= S_OP;
                S_OP:   st <= S_WR;
                S_WR:   st <= (op == Y_WFI && !r_ill) ? S_WFI : S_END;
                S_WFI:  if (wake) st <= S_END;
                default: begin                                     // S_END
                    st     <= S_IDLE;
                    x_done <= 1'b1;
                    x_exc  <= r_ill;
                    x_rf   <= !r_ill && (op != Y_CSR || wants) && op != Y_WFI;
                    x_tlb  <= !r_ill && (op == Y_SFENCE || (op == Y_CSR && wants && (a == 12'h180 || (a[11:8] == 4'h3 && a[7:4] >= 4'hA && a[7:4] != 4'hF))));
                end
            endcase
        end
    always_ff @(posedge clk) begin
        if (st == S_IDLE) begin
            op    <= x_op; inst <= x_inst; imm <= x_inst[14];
            wants <= x_inst[13:12] == 2'b01 || x_inst[19:15] != 5'd0;
            src   <= x_inst[14] ? {59'd0, x_inst[19:15]} : x_src;
        end
        if (st == S_CK) r_ill <= ill;
        if (st == S_RD) begin r_q <= rd_data; r_m <= rmw_data; end
        if (st == S_OP)
            case (inst[13:12])
                2'b10:   wdata <= r_m | src;
                2'b11:   wdata <= r_m & ~src;
                default: wdata <= src;
            endcase
        // (the returns' targets as they were before the write: mepc and sepc do not change in it)
        x_q  <= r_q;
        x_pc <= op == Y_MRET ? mret64[VA-1:1] : op == Y_SRET ? sret64[VA-1:1] : x_next;
    end

    //-----------------------------------------------------------------------
    // the trap
    //-----------------------------------------------------------------------
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin te_v <= 1'b0; v_v <= 1'b0; end
        else        begin te_v <= t_v;  v_v <= te_v; end
    always_ff @(posedge clk) begin
        te_i  <= t_int; te_c <= t_int ? t_icode : t_cause; te_pc <= t_pc;
        te_tv <= 64'd0;
        if (!t_int)
            case (t_cause)
                5'd2:    te_tv <= {32'd0, t_inst};
                5'd3:    te_tv <= {{(64-VA){t_pc[VA-1]}}, t_pc, 1'b0};
                5'd0, 5'd1, 5'd4, 5'd5, 5'd6, 5'd7, 5'd12, 5'd13, 5'd15: te_tv <= t_addr;
                default: ;
            endcase
        v_pc  <= tvec64[VA-1:1];
    end

    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) irq <= 1'b0;
        // (after a trap or a write, not before CORE_CSR's state has answered)
        else        irq <= irq_req && !t_v && !te_v && !(x_v && !x_done);
    always_ff @(posedge clk) irq_code <= irq_cs;

    //-----------------------------------------------------------------------
    // the retired instructions
    //-----------------------------------------------------------------------
    logic [1:0] cn;
    logic       ir_skip, ir_frc;
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin cn <= 2'd0; ir_skip <= 1'b0; ir_frc <= 1'b0; end
        else begin
            cn <= 2'(cmt_v[0]) + 2'(cmt_v[1]) + 2'(cmt_v[2]);
            if (wr_en && (a == 12'hB02 || a == 12'h320)) begin
                ir_skip <= a == 12'hB02 || (r_q[2] && !wdata[2]);
                ir_frc  <= a == 12'h320 && !r_q[2] && wdata[2];
            end else if (cn != 2'd0) begin ir_skip <= 1'b0; ir_frc <= 1'b0; end
        end
    assign ir_inc   = (ir_skip && cn != 2'd0) ? 4'(cn) - 4'd1 : 4'(cn);
    assign ir_force = ir_frc;

    always_ff @(posedge clk) cbze <= priv == PM || (m_cbze && (priv == PS || s_cbze));

    logic [PMPN-1:0][7:0]   pmpc;
    /* verilator lint_off UNUSEDSIGNAL */
    logic [PMPN-1:0][63:0]  pmpa, pmpk;
    /* verilator lint_on UNUSEDSIGNAL */
    logic [PMPN-1:0][53:10] pma, pmk;
    always_comb for (int i = 0; i < PMPN; i++) begin pma[i] = pmpa[i][53:10]; pmk[i] = pmpk[i][53:10]; end
    M4_PMP #(.N(PMPN), .PAW(40)) u_pmp (.cfg(pmpc), .a(pma), .k(pmk), .m(pm_m), .pg(pm_pg), .deny(pm_deny));

    /* verilator lint_off PINCONNECTEMPTY */
    CORE_CSR #(.HART_ID(HART_ID), .MISA(MISA), .PMP_ENTRIES(PMPN), .PMP_CSRS(16), .PMP_G(10), .TRIGGERS(TRG),
               .HPM_COUNTERS(2), .HPM_EVENTS(NEV), .HPM_EVW(EVW)) u_csr (
        .clk(clk), .rst_n(rst_n),
        .rd_addr(a), .rd_data(rd_data), .rmw_data(rmw_data), .rd_exists(), .rd_readonly(),
        .ex_addr(a), .ex_exists(ex_exists), .ex_readonly(ex_ro), .ex_denied(ex_dn),
        .wr_en(wr_en), .wr_addr(a), .wr_data(wdata),
        .trap_en(te_v), .trap_int(te_i), .trap_cause(te_c),
        .trap_epc({{(64-VA){te_pc[VA-1]}}, te_pc, 1'b0}), .trap_tval(te_tv), .trap_vector(tvec64), .trap_to_s(),
        .mret_en(mret_en), .sret_en(sret_en), .mret_target(mret64), .sret_target(sret64),
        .irq_m_soft(irq_m_soft), .irq_m_timer(irq_m_timer), .irq_m_ext(irq_m_ext), .irq_s_ext(irq_s_ext),
        .mtime(mtime), .irq_req(irq_req), .irq_cause(irq_cs), .irq_any(irq_any),
        .priv(priv), .satp_out(satp), .mstatus_sum_out(sum), .mstatus_mxr_out(mxr),
        .mstatus_mprv_out(mprv), .mstatus_mpp_out(mpp), .mstatus_tvm_out(tvm), .mstatus_tw_out(tw),
        .mstatus_tsr_out(tsr), .menvcfg_cbze_out(m_cbze), .senvcfg_cbze_out(s_cbze),
        .pmpcfg_out(pmpc), .pmpaddr_out(pmpa), .pmpmask_out(pmpk), .pmp_lock_out(lock),
        .instret_inc(ir_inc), .instret_force(ir_force), .hpm_ev(hpm_ev),
        .fflags_we(1'b0), .fflags_set(5'd0), .fs_dirty(1'b0), .frm_out(), .fs_out(fs),
        .dbg_access(1'b0), .dbg_mode(1'b0), .dbg_enter(1'b0), .dbg_cause(3'd0), .dbg_pc(64'd0), .dbg_resume(1'b0),
        .dcsr_step(), .dcsr_ebreakm(), .dcsr_ebreaks(), .dcsr_ebreaku(), .dpc_out(),
        .trig_cfg(), .trig_addr(), .tcontrol_mte(), .trig_a0_ok(), .trig_fired('0)
    );
    /* verilator lint_on PINCONNECTEMPTY */

`ifndef SYNTHESIS
    always_ff @(posedge clk) if (rst_n) begin
        if (t_v && st != S_IDLE) $error("M4_SYS: a trap while a system uop runs");
        if (t_v && te_v)         $error("M4_SYS: two traps in a row");
    end
`endif
endmodule
