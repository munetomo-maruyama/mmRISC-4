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
// The triggers (S3.4; Sdtrig, 4 of type 2, exact address, before the instruction): the core compares
//   (tg_*: which are on at this level for execute, load, store, and their addresses: registers, which
//   change only by a system µop, a trap or debug mode, each of which fetches again) and gives the ROB
//   a cause of its own: 24 execute, 25 load, 26 store, 27 an AMO. Here, a cycle later than the other
//   traps, the address is compared once more to know which one it was: action 0 a breakpoint
//   (cause 3, mtval the address), action 1 debug mode. Its hit bit is set
//
// Debug mode (S3.4): halted, fetch is held (v_v stays up) and nothing is in the core. dm is in debug
//   mode, from
//     a halt    d_halt, d_rhalt (once after the reset), taken before the ROB's head as an interrupt
//               is (irq with irq_h), before any interrupt
//     a step    dcsr.step at the resume: the ROB commits one µop (one), or traps, and then stops
//               before the next (the core takes it at once: t_hlt)
//     ebreak    with dcsr.ebreakm / s / u for the level; a trigger of action 1
//   to d_res (M4_DBG's), which fetches at dpc. In between, d_run lets the core run M4_DBG's
//   instructions from DBG_PC, until the first trap (t_v), which only ends them (d_end). No interrupt
//   in debug mode or in a step; what runs there is not counted
//---------------------------------------------------------------------------
module M4_SYS
    import M4_PKG::*;
#(
    parameter logic [63:0] HART_ID = 64'd0,
    parameter bit          VEC  = 1'b1,                                   // the vector unit is there (P2 V1.3)
    parameter logic [63:0] MISA = (64'd2 << 62) | 64'h14_112D | (64'(VEC) << 21)      // I M A F D C S U V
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
    input  logic             t_hlt,              // (with t_int) not an interrupt: a halt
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
    output logic             irq_h,              // ... it is a halt
    output logic [4:0]       irq_code,
    // the triggers
    output logic [3:0]       tg_x,               // execute, load, store: on now
    output logic [3:0]       tg_l,
    output logic [3:0]       tg_s,
    output logic [3:0][63:0] tg_a,
    // debug mode (M4_DBG)
    input  logic             d_halt,             // a level
    input  logic             d_rhalt,            // a halt after the reset
    input  logic             d_run,              // a pulse: run from DBG_PC
    input  logic             d_res,              // a pulse: leave debug mode
    output logic             d_end,              // a pulse: what ran has ended ...
    output logic             d_ok,               // ... with its ebreak
    output logic             dm,
    output logic             one,                // commit one, then stop (a step)
    // the commits; the counters' events (M4_PMU)
    input  logic [2:0]       cmt_v,
    input  logic             ff_we,              // (P1 S4.2) flags of the FP µops committed; an FP register written
    input  logic [4:0]       ff_set,
    input  logic             ff_dirty,
    output logic [2:0]       frm,
    output logic             fs_off,
    // the vector unit's state (P2 V1.3: M4_VFE): its CSRs and vsetvl; a vector instruction committed
    output logic             v_vs,               // vsetvl (else a CSR), of inst, held until x_done
    output logic [31:7]      v_inst,
    input  logic [63:0]      v_q,                // (a cycle later)
    output logic             v_we,
    output logic [63:0]      v_d,
    input  logic             v_dirty,
    output logic             vs_off,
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

    logic         stp, want, rh_1, rh_p, eb_on;  // a step; a halt wanted; after the reset; an ebreak halts
    logic         tq_v, de_v, run;   // a trigger's second look; debug mode entered, left, running
    logic         t_tr, te_d;                    // a trigger's trap; no trap: debug mode
    logic [2:0]   de_c;
    logic [3:0]   tm, t_act, fired;
    logic         act1;
    logic [1:0]   tq_k;
    logic [31:0]  tcfg;
    logic [255:0] tadr;
    logic         d_step, d_ebm, d_ebs, d_ebu, a0_ok;
    logic [63:0]  dpc;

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
    logic [1:0]   fs, vs;
    logic         isv, vw;                       // a CSR of M4_VFE's, or vsetvl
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
            Y_CSR:   ill = isv ? (vs == 2'b00 && !dm) || (wants && a[11]) :
                           !ex_exists || ex_dn || (wants && ex_ro) ||
                           (fs == 2'b00 && !dm && (a == 12'h001 || a == 12'h002 || a == 12'h003));
            Y_MRET:  ill = priv != PM;
            Y_SRET:  ill = priv == PU || (priv == PS && tsr);
            Y_WFI:   ill = priv != PM && (tw || priv == PU);       // (in U at once: a time limit of 0)
            Y_SFENCE: ill = priv == PU || (priv == PS && tvm);
            default: ill = 1'b0;
        endcase
    end
    // vstart, vxsat, vxrm, vcsr; vl, vtype, vlenb. After a vsetvl nothing is fetched again (vtype is used in M4_VFE
    // alone, where nothing younger is yet)
    assign isv     = VEC && (a == 12'h008 || a == 12'h009 || a == 12'h00A || a == 12'h00F || a == 12'hC20 || a == 12'hC21 || a == 12'hC22);
    assign vw      = op == Y_VSET || (op == Y_CSR && isv);
    assign v_vs    = op == Y_VSET;
    assign v_inst  = inst[31:7];
    assign v_we    = st == S_WR && !r_ill && (op == Y_VSET || (op == Y_CSR && isv && wants));
    assign v_d     = wdata;
    assign wr_en   = st == S_WR && !r_ill && op == Y_CSR && wants && !isv;
    assign mret_en = st == S_WR && !r_ill && op == Y_MRET;
    assign sret_en = st == S_WR && !r_ill && op == Y_SRET;

    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            st <= S_IDLE; x_done <= 1'b0; x_exc <= 1'b0; x_rf <= 1'b0; x_tlb <= 1'b0; wake <= 1'b0;
        end else begin
            x_done <= 1'b0; x_exc <= 1'b0; x_rf <= 1'b0; x_tlb <= 1'b0;
            wake   <= irq_any || want || stp;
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
                    x_rf   <= !r_ill && (op != Y_CSR || wants) && op != Y_WFI && op != Y_VSET;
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
        if (st == S_RD) begin r_q <= vw ? v_q : rd_data; r_m <= vw ? v_q : rmw_data; end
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
        if (!rst_n) begin te_v <= 1'b0; v_v <= 1'b0; tq_v <= 1'b0; de_v <= 1'b0; end
        else begin
            te_v <= (t_v && !dm && !t_tr && !te_d) || (tq_v && !act1);
            de_v <= (t_v && !dm && te_d) || (tq_v && act1);
            tq_v <= t_v && !dm && t_tr;
            // (halted: up until d_run or d_res; after a trap in debug mode a cycle later, as after any)
            v_v  <= te_v || de_v || d_res || (dm && !run && !d_run);
        end
    assign t_tr = !t_int && t_cause[4:3] == 2'b11;
    assign te_d = t_int ? t_hlt : t_cause == 5'd3 && eb_on;
    always_comb for (int i = 0; i < TRG; i++)
        tm[i] = (tq_k == 2'd0 ? tg_x[i] : (tq_k[0] && tg_l[i]) || (tq_k[1] && tg_s[i])) && tg_a[i] == te_tv;
    assign act1 = |(tm & t_act);
    always_ff @(posedge clk) begin
        if (t_v) begin
            te_i <= t_int; te_c <= t_int ? t_icode : t_tr ? 5'd3 : t_cause; te_pc <= t_pc; tq_k <= t_cause[1:0];
            de_c <= !t_int ? (t_tr ? 3'd2 : 3'd1) : rh_p ? 3'd5 : (stp && !d_halt) ? 3'd4 : 3'd3;
        end
        if (!tq_v) te_tv <= 64'd0;
        if (!t_int && t_v)
            case (t_cause)
                5'd2:    te_tv <= {32'd0, t_inst};
                5'd3:    te_tv <= {{(64-VA){t_pc[VA-1]}}, t_pc, 1'b0};
                5'd0, 5'd1, 5'd4, 5'd5, 5'd6, 5'd7, 5'd12, 5'd13, 5'd15, 5'd24, 5'd25, 5'd26, 5'd27: te_tv <= t_addr;
                default: ;
            endcase
        v_pc  <= d_res ? dpc[VA-1:1] : (dm || de_v) ? DBG_PC : tvec64[VA-1:1];
    end

    //-----------------------------------------------------------------------
    // debug mode, the halts, the triggers' enables
    //-----------------------------------------------------------------------
    assign want = d_halt || rh_p;
    assign one  = stp;
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            dm <= 1'b0; stp <= 1'b0; run <= 1'b0; rh_1 <= 1'b1; rh_p <= 1'b0; d_end <= 1'b0; d_ok <= 1'b0; fired <= '0;
            tg_x <= '0; tg_l <= '0; tg_s <= '0; t_act <= '0; eb_on <= 1'b0;
        end else begin
            rh_1  <= 1'b0;
            rh_p  <= rh_1 ? d_rhalt : rh_p && !de_v;
            dm    <= de_v || (dm && !d_res);
            stp   <= d_res ? d_step : stp && !de_v;
            run   <= d_run || (run && !t_v);
            d_end <= t_v && dm;
            d_ok  <= !t_int && t_cause == 5'd3;
            fired <= !tq_v ? '0 : act1 ? tm & t_act : tm;
            eb_on <= priv == PM ? d_ebm : priv == PS ? d_ebs : d_ebu;
            for (int i = 0; i < TRG; i++) begin
                // tcfg: {dmode, action, m, s, u, execute, store, load}
                logic [6:0] c;
                logic       en;
                c  = tcfg[8*i +: 7];
                en = !dm && (priv == PM ? c[5] : priv == PS ? c[4] : c[3]) && (c[6] || a0_ok);
                tg_x[i]  <= en && c[2] && !tadr[64*i] && (&tadr[64*i+VA-1 +: 65-VA] || !(|tadr[64*i+VA-1 +: 65-VA]));
                tg_s[i]  <= en && c[1];
                tg_l[i]  <= en && c[0];
                t_act[i] <= c[6];
            end
        end
    assign tg_a = tadr;
    assign fs_off = fs == 2'b00;
    assign vs_off = vs == 2'b00;

    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin irq <= 1'b0; irq_h <= 1'b0; end
        // (after a trap or a write, not before CORE_CSR's state has answered)
        else begin
            irq   <= (want || (irq_req && !stp)) && !t_v && !te_v && !tq_v && !de_v && !dm && !(x_v && !x_done);
            irq_h <= want;
        end
    always_ff @(posedge clk) irq_code <= irq_cs;

    //-----------------------------------------------------------------------
    // the retired instructions
    //-----------------------------------------------------------------------
    logic [1:0] cn;
    logic       ir_skip, ir_frc;
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin cn <= 2'd0; ir_skip <= 1'b0; ir_frc <= 1'b0; end
        else begin
            cn <= dm ? 2'd0 : 2'(cmt_v[0]) + 2'(cmt_v[1]) + 2'(cmt_v[2]);
            if (wr_en && !dm && (a == 12'hB02 || a == 12'h320)) begin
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
    CORE_CSR #(.HART_ID(HART_ID), .MISA(MISA), .VEC(VEC), .PMP_ENTRIES(PMPN), .PMP_CSRS(16), .PMP_G(10), .TRIGGERS(TRG),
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
        .fflags_we(ff_we), .fflags_set(ff_set), .fs_dirty(ff_dirty), .frm_out(frm), .fs_out(fs), .vs_dirty(v_dirty || v_we), .vs_out(vs),
        .dbg_access(1'b0), .dbg_mode(dm), .dbg_enter(de_v), .dbg_cause(de_c), .dbg_pc({{(64-VA){te_pc[VA-1]}}, te_pc, 1'b0}), .dbg_resume(d_res),
        .dcsr_step(d_step), .dcsr_ebreakm(d_ebm), .dcsr_ebreaks(d_ebs), .dcsr_ebreaku(d_ebu), .dpc_out(dpc),
        .trig_cfg(tcfg), .trig_addr(tadr), .tcontrol_mte(), .trig_a0_ok(a0_ok), .trig_fired(fired)
    );
    /* verilator lint_on PINCONNECTEMPTY */

`ifndef SYNTHESIS
    always_ff @(posedge clk) if (rst_n) begin
        if (t_v && st != S_IDLE) $error("M4_SYS: a trap while a system uop runs");
        if (t_v && (te_v || tq_v || de_v)) $error("M4_SYS: two traps in a row");
        if (tq_v && tm == '0)    $error("M4_SYS: a trigger's trap, and none matches");
        if ((d_run || d_res) && (!dm || run)) $error("M4_SYS: a run or a resume, not halted");
    end
`endif
endmodule
