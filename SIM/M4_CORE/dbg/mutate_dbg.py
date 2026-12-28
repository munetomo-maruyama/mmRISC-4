#!/usr/bin/env python3
#---------------------------------------------------------------------------
# mutate_dbg.py : bug injection into S3.4 (Plan/P1.md 8.28): the triggers and debug mode
#
#   ./mutate_dbg.py [n ...]     -> ../results/mutate_dbg.txt
#
# One textual change of a copy of RTL/CPU/M4 each, then run_dbg.sh with one seed on it (FAST=1), or
# (OCD) ../../OCD/run_ocd.sh. ../priv, ../vm and
# ../plat's programs are to be built before
#---------------------------------------------------------------------------
import os, shutil, subprocess, sys
from concurrent.futures import ThreadPoolExecutor
HERE = os.path.dirname(os.path.abspath(__file__))
RTL = os.path.normpath(os.path.join(HERE, '../../../RTL/CPU/M4'))
C, S, Y, R = 'M4_CORE/M4_CORE.sv', 'M4_SER/M4_SER.sv', 'M4_SYS/M4_SYS.sv', 'M4_ROB/M4_ROB.sv'
G, B, I, X, F, U = 'M4_DBG/M4_DBG.sv', 'M4_DBM/M4_DBM.sv', 'M4_IMISS/M4_IMISS.sv', 'M4_DMISS/M4_DMISS.sv', 'M4_FETCH/M4_FETCH.sv', 'M4_UC/M4_UC.sv'
P = 'M4_FPC/M4_FPC.sv'
MUT = [
    # after a reset (S5): read by the debugger before a program writes it
    (P, "wx[w] = w == 0 && ini_w[0] ? 64'd0 : w_d[w];", "wx[w] = w_d[w];", 'the FP registers not 0'),
    # the triggers: where they are compared
    (C, "if (tg_x[i] && tg_a[i][VA-1:1] == d.pc)", "if (i != 3 && tg_x[i] && tg_a[i][VA-1:1] == d.pc)", 'execute: trigger 3 not compared'),
    (C, "if (tg_x[i] && tg_a[i][VA-1:1] == d.pc)", "if (tg_x[i] && tg_a[i][VA-1:2] == d.pc[VA-1:2])", 'execute: bit 1 not compared'),
    (C, "disp_exc[k]   = dp[k].cls == C_NONE || d_xt[k];", "disp_exc[k]   = dp[k].cls == C_NONE || (d_xt[k] && k != 1);", 'execute: not for the second of a group'),
    (C, "disp_cause[k] = d_xt[k] ? 5'd24 : dp[k].ff", "disp_cause[k] = (d_xt[k] && !dp[k].ebreak) ? 5'd24 : dp[k].ff", 'execute: after an ebreak'),
    (C, "if (tg_l[i] && tg_a[i] == l1_va) l1_tg", "if (tg_l[i] && tg_a[i][63:1] == l1_va[63:1]) l1_tg", 'load: bit 0 not compared'),
    (C, "l2_tg <= l1_tg && !in_v && !fw_v;", "l2_tg <= l1_tg;", 'load: asked for an address that is not its own'),
    (C, "o_x <= l2_ma || l2_tg || (|l2_flt);", "o_x <= l2_ma || (|l2_flt);", 'load: no exception'),
    (C, "lc_c <= o_tg ? 5'd25 : o_ma ? 5'd4 :", "lc_c <= o_ma ? 5'd4 : o_tg ? 5'd25 :", 'load: after misaligned'),
    (C, "if (tg_a[i] == sw_va) sw_tg = sw_tg | {tg_s[i], tg_l[i]};", "if (tg_a[i] == sw_va) sw_tg = sw_tg | {tg_l[i], tg_s[i]};", 'store: the enables of loads'),
    (C, "assign sc_x  = sc_ma || (|sc_flt) || sc_tg;", "assign sc_x  = sc_ma || (|sc_flt);", 'store: no exception'),
    (C, "cmp_cause[NA+2] = sc_tg ? 5'd26 : sc_ma ? 5'd6 :", "cmp_cause[NA+2] = sc_ma ? 5'd6 : sc_tg ? 5'd26 :", 'store: after misaligned'),
    (S, "(m_tg[1] && at_op != AT_LR)", "m_tg[1]", 'an LR on a store trigger'),
    (S, "(m_tg[0] && at_op != AT_SC && at_op != AT_ZERO)", "(m_tg[0] && at_op != AT_ZERO)", 'an SC on a load trigger'),
    (S, "assign s_x  = s_zb || s_tg ||", "assign s_x  = s_zb ||", 'atomics: no exception'),
    (S, "at_op == AT_LR ? 5'd25 : (at_op == AT_SC", "at_op == AT_LR ? 5'd26 : (at_op == AT_SC", "an LR's cause as a store's"),
    (C, "5'd4, 5'd5, 5'd13, 5'd25: t_addr = tl_a;", "5'd4, 5'd5, 5'd13: t_addr = tl_a;", 'load: mtval'),
    # the triggers: M4_SYS
    (Y, "|| (tq_v && !act1);", "|| (tq_v && !act1 && tm[3:1] == 3'd0);", 'a breakpoint of trigger 0 alone'),
    (Y, "assign act1 = |(tm & t_act);", "assign act1 = |t_act;", "action 1 of a trigger that does not match", 'OCD'),
    (Y, "assign act1 = |(tm & t_act);", "assign act1 = 1'b0;", 'action 1 as a breakpoint'),
    (Y, "fired <= !tq_v ? '0 : act1 ? tm & t_act : tm;", "fired <= '0;", 'no hit bit'),
    (Y, "tm[i] = (tq_k == 2'd0 ? tg_x[i] :", "tm[i] = (tq_k == 2'd0 ? 1'b1 :", 'the second look: the enable for execute'),
    (Y, "(c[6] || a0_ok);", "1'b1;", 'tcontrol.mte not asked'),
    (Y, "en = !dm && (priv == PM ? c[5] : priv == PS ? c[4] : c[3])", "en = !dm && (priv == PM ? c[5] : priv == PS ? c[3] : c[4])", "S's and U's enables exchanged"),
    (Y, "tg_x[i]  <= en && c[2] && !tadr[64*i] && ", "tg_x[i]  <= en && c[2] && ", 'execute: an odd address'),
    (Y, " && (&tadr[64*i+VA-1 +: 65-VA] || !(|tadr[64*i+VA-1 +: 65-VA]));", ";", 'execute: an address that is not canonical'),
    # halts, steps, ebreaks
    (Y, "assign want = d_halt || rh_p;", "assign want = d_halt;", 'no halt after the reset'),
    (Y, "rh_p  <= rh_1 ? d_rhalt : rh_p && !de_v;", "rh_p  <= d_rhalt;", 'halted at the reset for ever'),
    (Y, "irq   <= (want || (irq_req && !stp))", "irq   <= (want || irq_req)", 'an interrupt in a step'),
    (Y, "wake   <= irq_any || want || stp;", "wake   <= irq_any || want;", 'a step over a wfi'),
    (Y, "wake   <= irq_any || want || stp;", "wake   <= irq_any || stp;", 'a halt in a wfi'),
    (Y, "rh_p ? 3'd5 : (stp && !d_halt) ? 3'd4 : 3'd3;", "rh_p ? 3'd5 : 3'd3;", "a step's cause"),
    (Y, "rh_p ? 3'd5 : (stp && !d_halt) ? 3'd4 : 3'd3;", "(stp && !d_halt) ? 3'd4 : 3'd3;", "the reset halt's cause"),
    (Y, "(t_tr ? 3'd2 : 3'd1)", "3'd1", "a trigger's cause"),
    (Y, "t_cause == 5'd3 && eb_on;", "t_cause == 5'd3 && d_ebm;", "an ebreak by ebreakm at every level"),
    (Y, "stp   <= d_res ? d_step : stp && !de_v;", "stp   <= d_res ? d_step : stp;", 'a step after it ended'),
    (R, "stop    <= one && (stop || c[0] || trp);", "stop    <= one && (stop || c[0]);", "a step's trap does not stop"),
    (R, "stop    <= one && (stop || c[0] || trp);", "stop    <= one && c[0];", 'the stop for one cycle only'),
    (C, "t_hlt <= irq_h || rob_stop;", "t_hlt <= irq_h;", "a step's end taken as an interrupt"),
    (C, "|| rob_stop) && head_v;", ") && head_v;", "a step's end not taken"),
    # debug mode
    (Y, "cn <= dm ? 2'd0 :", "cn <=", 'instret counts in debug mode'),
    (Y, "(dm && !run && !d_run);", "(dm && !run && !d_run && de_v);", 'fetch goes on while halted'),
    (Y, "v_pc  <= d_res ? dpc[VA-1:1] :", "v_pc  <= d_res ? te_pc :", 'a resume where it halted, not at dpc'),
    (Y, "fs == 2'b00 && !dm &&", "fs == 2'b00 &&", 'fcsr with FS off, in debug mode'),
    (G, "if (bad) st <= D_ACK;", "if (!hart_halted || (reg_regno >= 16'h1020 && fs_off)) st <= D_ACK;", 'a register past the FPRs runs'),
    (G, "reg_err   <= bad;", "reg_err   <= !hart_halted;", 'no error past the FPRs'),
    (G, "if ((st == D_CRD || st == D_CWR) && x_done) reg_err <= x_exc;", "", "no error from a CSR"),
    (G, "else if (!s64) reg_rdata[63:32] <= x_q[63:32];", "", 'a write of 32 bits: the upper half'),
    (G, "st <= D_GIV; iv_v <= 1'b1; end", "st <= D_GRUN; d_run <= 1'b1; end", 'the I$ not emptied before an instruction'),
    (G, "mw <= mem_wr || (mw && !(st == D_CL && cl_done));", "mw <= 1'b0;", 'a resume without the D$ written out', 'OCD'),
    (G, "hart_halted  <= dm && !d_res && (hart_halted || sq_e);", "hart_halted  <= dm && !d_res;", 'halted before the stores are done'),
    (I, "icf_d <= {32'h0010_0073, dbg_i};", "icf_d <= {32'h0000_0013, dbg_i};", 'no ebreak after three instructions'),
    (F, " && !dbg}} : thit_n", "}} : thit_n", 'debug mode: the fetch refused'),
    (C, "assign f_nx     = (!f_mm || lock) && !dbg_m;", "assign f_nx     = !f_mm || lock;", 'debug mode: the fetch translated'),
    # memory
    (B, "? 8'h0f : bm_size", "? 8'hff : bm_size", 'a write of 4 bytes writes 8'),
    (B, "e_data <= bm_wdata << {bm_addr[2:0], 3'b000};", "e_data <= bm_wdata;", "a write's data not moved"),
    (B, "bm_rdata <= q >> {e_pa[2:0], 3'b000};", "bm_rdata <= q;", "a read's data not moved"),
    (B, "mem_wr <= sh && e_we;", "mem_wr <= 1'b0;", 'a write of memory not told to M4_DBG', 'OCD'),
    (X, "assign at_done = x_at && ph == A_END && !x_pt && !x_eb;", "assign at_done = x_at && ph == A_END && !x_pt;", "the debugger's access ends an atomic"),
    (X, "(!pt_v && eb_we) ? AT_DW : AT_PT;", "AT_PT;", "the debugger's write as a read"),
    # the FPRs (S4.3)
    (G, "|| (reg_regno >= 16'h1020 && fs_off);", ";", 'an FPR with FS off: tried, x1 changed'),
    (G, "fpr <= reg_regno[5];", "fpr <= 1'b0;", 'an FPR taken as a GPR'),
    (G, "run_i[2] = XCHG;", "run_i[2] = EBRK;", 'an FPR: x1 not put back'),
    (G, "run_i[0] = gw ? XCHG :", "run_i[0] = gw ? {DS0, 5'd0, 3'b010, 5'd1, 7'h73} :", 'an FPR written: x1 lost'),
    (G, "{7'b1110001, 5'd0, rn, 3'b000, 5'd1, 7'h53}", "{7'b1110000, 5'd0, rn, 3'b000, 5'd1, 7'h53}", 'an FPR read as a single'),
    (G, "{7'b1111001, 5'd0, 5'd1, 3'b000, rn, 7'h53}", "{7'b1111000, 5'd0, 5'd1, 3'b000, rn, 7'h53}", 'an FPR written as a single'),
]

def run(i, m):
    f, old, new, desc = m[:4]
    src = open(os.path.join(RTL, f)).read()
    if src.count(old) != 1:
        return i, 'NOT APPLIED', desc
    d = os.path.join(HERE, '../obj/mg%d' % i)
    shutil.rmtree(d, ignore_errors=True)
    shutil.copytree(RTL, os.path.join(d, 'M4'))
    open(os.path.join(d, 'M4', f), 'w').write(src.replace(old, new))
    env = dict(os.environ, M4_RTL=os.path.join(d, 'M4'), OBJ=os.path.join(d, 'obj'))
    if m[4:]:                                    # (a software breakpoint: OpenOCD's test)
        env.update(PORT=str(45100 + 2 * i), OUT=os.path.join(d, 'out.txt'))
        r = subprocess.run([os.path.join(HERE, '../../OCD/run_ocd.sh')], env=env, capture_output=True, text=True, timeout=1500)
        ok = r.stdout.count('run_ocd: authentication') == 2
        shutil.rmtree(d, ignore_errors=True)
        return i, 'BUILD FAILED' if not ok else 'DETECTED' if r.returncode else 'NOT DETECTED', desc + ' (OpenOCD)'
    b = [os.path.join(HERE, '../build_core.sh'), 'cpu']
    if subprocess.run(b, env=env, capture_output=True).returncode and subprocess.run(b, env=env, capture_output=True).returncode:
        return i, 'BUILD FAILED', desc
    env.update(BIN=os.path.join(d, 'obj/VM4_CPU'), BIN2=os.path.join(d, 'obj/VM4_CPU'), NOBUILD='1', J='2', FAST='1', OUT=os.path.join(d, 'out.txt'))
    r = subprocess.run([os.path.join(HERE, 'run_dbg.sh'), '2'], env=env, capture_output=True, text=True, timeout=3000)
    n = [l for l in r.stdout.split('\n') if l.startswith('programs run')]
    shutil.rmtree(d, ignore_errors=True)
    return i, 'DETECTED' if r.returncode else 'NOT DETECTED', desc + ' (%s)' % (n[0] if n else '?')

if __name__ == '__main__':
    subprocess.run([os.path.join(HERE, 'build.sh')], check=True, capture_output=True)
    sel = [int(x) for x in sys.argv[1:]] or range(len(MUT))
    with ThreadPoolExecutor(max_workers=4) as ex:
        res = sorted(ex.map(lambda i: run(i, MUT[i]), sel))
    det = sum(1 for r in res if r[1] == 'DETECTED')
    out = '\n'.join(['%2d %-13s %s' % r for r in res] + ['%d mutations, %d detected' % (len(res), det)]) + '\n'
    if not sys.argv[1:]:
        open(os.path.join(HERE, '../results/mutate_dbg.txt'), 'w').write(out)
    print(out, end='')
    sys.exit(0 if det == len(res) else 1)
