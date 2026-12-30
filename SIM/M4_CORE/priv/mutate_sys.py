#!/usr/bin/env python3
#---------------------------------------------------------------------------
# mutate_sys.py : bug injection into the wiring of the privileged part (Plan/P1.md S3.1):
# traps, interrupts, the system uops in M4_SER, misaligned accesses, what the decoder says
#
#   ./mutate_sys.py [n ...]     -> ../results/mutate_sys.txt
#
# One textual change of a copy of RTL/CPU/M4 each, then run_priv.sh with one seed on it (the -p- programs
# and the random ones, with interrupts). M4_SYS itself: SIM/M4_UNIT/M4_SYS/mutate.py.
# Not here, they change no value: a system uop's result completing it once more (its ROB entry is
# not given out again by then), a misaligned load that misses also taken back (it traps), act
# kept after an exception (until the handler's first commit), the dispatch let go before a refetch
# (the restore drops what came).
#---------------------------------------------------------------------------
import os, shutil, subprocess, sys
from concurrent.futures import ThreadPoolExecutor
HERE = os.path.dirname(os.path.abspath(__file__))
RTL = os.path.normpath(os.path.join(HERE, '../../../RTL/CPU/M4'))
C, S, D = 'M4_CORE/M4_CORE.sv', 'M4_SER/M4_SER.sv', 'M4_DECODE/M4_DECODE.sv'
Q = 'M4_SCHED/M4_SCHED.sv'
MUT = [
    (C, "dp[k].ecall ? {3'b010, priv} :", "dp[k].ecall ? 5'd11 :", 'ecall: always from M'),
    (C, ": dp[k].ebreak ? 5'd3 : 5'd2;", ": 5'd2;", 'ebreak: an illegal instruction'),
    (C, "assign irq_t = ((irq && !ser_act) || rob_stop) && head_v;", "assign irq_t = (irq || rob_stop) && head_v;", 'an interrupt although the uop at the head has begun'),
    (C, "assign irq_t = ((irq && !ser_act) || rob_stop) && head_v;", "assign irq_t = (irq && !ser_act) || rob_stop;", 'an interrupt with the ROB empty'),
    (C, "always_ff @(posedge clk) begin t_icode <= irq_code; t_hlt <= irq_h || rob_stop; end", "assign t_icode = irq_code; always_ff @(posedge clk) t_hlt <= irq_h || rob_stop;", "the interrupt's cause a cycle later"),
    (C, ".be_redirect(redir || v_v)", ".be_redirect(redir)", 'the vector not fetched'),
    (C, ".fl(fl), .fa(flush),", ".fl(fl), .fa(1'b0),", 'a trap leaves the queues (fa: Vivado run 18)'),
    (Q, "if (fa) begin v <= '0; nr <= '1;", "if (fa) begin nr <= '1;", "a trap: the queues' entries stay valid"),
    (Q, "if (fa) begin v <= '0; nr <= '1;", "if (fa) begin v <= '0;", "a trap: the queues' entries left ready"),
    (C, "if (flush)     t = c;", "if (1'b0)      t = c;", 'a trap leaves the store queue'),
    (C, "cmp_exc[NA+1] = lc_x;", "cmp_exc[NA+1] = 1'b0;", 'a misaligned load: no exception'),
    (C, "cmp_exc[NA+2] = sc_x;", "cmp_exc[NA+2] = 1'b0;", 'a misaligned store: no exception'),
    (C, "return |(a & {&size, size[1], |size});", "return |(a & {&size, size[1], 1'b0});", 'misaligned: bit 0 not looked at'),
    (C, "return |(a & {&size, size[1], |size});", "return |(a & {size[1], size[1], |size});", 'misaligned: a word as a double'),
    (C, "assign ok_v  = o_ld && (o_ok || o_x);", "assign ok_v  = o_ld && o_ok;", 'a misaligned load that misses: not done'),
    (C, "l2_ma <= l1_ma && !in_v && !fw_v;", "l2_ma <= l1_ma;", "misaligned: M1's on a result put into M2"),
    (C, "(!tl_x || (o_tag.rob - head_rob) < (tl_r - head_rob))", "1'b1", 'mtval: of the last misaligned load'),
    (C, "(!ts_x || (sc_rob - head_rob) < (ts_r - head_rob))", "1'b1", 'mtval: of the last misaligned store'),
    (C, "tl_x <= (tl_x && !tl_k) || nl;", "tl_x <= tl_x || nl;", 'mtval: a dropped load stays'),
    (C, "ts_x <= (ts_x && !ts_k) || ns;", "ts_x <= ts_x || ns;", 'mtval: a dropped store stays'),
    (C, "td_v <= (td_v && !td_k) ||", "td_v <= td_v ||", 'mtval: a dropped illegal instruction stays'),
    (C, "|| (|dill) || se_x;", "|| (|dill);", "mtval: a serial illegal instruction's written over"),
    (C, "dill[0] ? dp[0].inst  : dill[1] ? dp[1].inst  : dp[2].inst;", "dp[0].inst;", "mtval: slot 0's"),
    (C, ".t_addr(t_addr)", ".t_addr(ts_a)", "mtval: a load's from the store's"),
    (C, "c_mp[p] <= fi_mp; end", "c_mp[p] <= 1'b0; end", 'what follows a CSR write is not fetched again'),
    (C, "c_tgt[p] <= fi_next; c_br[p] <= 1'b1;", "c_tgt[p] <= fi_next;", "a CSR read's checkpoint not freed"),
    (C, "disp_exc[k]   = dp[k].cls == C_NONE || d_xt[k];", "disp_exc[k]   = (dp[k].cls == C_NONE && !dp[k].ecall) || d_xt[k];", 'ecall hangs'),
    (C, "p.s2v = u.is_csr ? !u.csr_imm_sel && u.rs2 != 5'd0 :", "p.s2v = u.is_csr ? 1'b0 :", "a CSR write without rs1"),
    (D, "u.rs2 = (S0 && l_csr) ? rs1 : rs2;", "u.rs2 = rs2;", "a CSR write with rs2's register"),
    (D, "|| f_ill;", ";", 'FP instructions with FS off not illegal'),
    (S, "&& sq_e && !u_bsy && !hold && !kf;", "&& sq_e && !u_bsy && !kf;", "a device's load begins although an interrupt waits"),
    (S, "S_HEAD && hq && sq_e && !hold && !kf && !s_tw &&", "S_HEAD && hq && sq_e && !kf && !s_tw &&", 'a serial uop begins although an interrupt waits'),
    (S, "S_HEAD && hq && sq_e && !hold && !kf && !s_tw &&", "S_HEAD && hq && sq_e && !hold && !s_tw &&", 'a serial uop begins in the cycle of the flush'),
    (S, "&& sq_e && !u_bsy && !hold && !kf;", "&& sq_e && !u_bsy && !hold;", "a device's load begins in the cycle of the flush"),
    (S, "act  <= (act && !cmt && !kf) || go || u_go;", "act  <= (act && !cmt && !kf) || go;", "act: not for a device's load"),
    (S, "act  <= (act && !cmt && !kf) || go || u_go;", "act  <= (act && !cmt && !kf && st != S_IN && st != S_FI) || go || u_go;", 'act: down before the commit'),
    (S, "s_mem ? (s_x ? S_EX : S_AT)", "s_mem ? (s_zb ? S_EX : S_AT)", 'a misaligned atomic goes to the D$'),
    (S, "s_mem ? (s_x ? S_EX : S_AT)", "s_mem ? (s_ma ? S_EX : S_AT)", 'cbo.zero without the right'),
    (S, "s_ma ? (at_op == AT_LR ? 5'd4 : 5'd6)", "s_ma ? 5'd6", "a misaligned LR: a store's cause"),
    (S, "st <= x_exc ? S_EX : S_IN;", "st <= S_IN;", 'an illegal CSR access done'),
    (S, "c_mp <= x_rf; c_next <= x_pc;", "c_mp <= x_rf;", 'mret goes to the next instruction'),
    (S, "if (st == S_HEAD && ((s_sy && x_op != Y_VSET) || s_zb)) c_tv", "if (st == S_HEAD && s_sy && x_op != Y_VSET) c_tv", "mtval: cbo.zero's address"),
    (S, "s_q <= at_done ? at_q : x_done ? x_q : 64'd0;", "s_q <= at_done ? at_q : 64'd0;", "a CSR's value lost"),
]

def run(i, m):
    f, old, new, desc = m
    src = open(os.path.join(RTL, f)).read()
    if src.count(old) != 1:
        return i, 'NOT APPLIED', desc
    d = os.path.join(HERE, '../obj/ms%d' % i)
    shutil.rmtree(d, ignore_errors=True)
    shutil.copytree(RTL, os.path.join(d, 'M4'))
    open(os.path.join(d, 'M4', f), 'w').write(src.replace(old, new))
    env = dict(os.environ, M4_RTL=os.path.join(d, 'M4'), OBJ=os.path.join(d, 'obj'))
    b = [os.path.join(HERE, '../build_core.sh'), 'cpu']
    if subprocess.run(b, env=env, capture_output=True).returncode and subprocess.run(b, env=env, capture_output=True).returncode:
        return i, 'BUILD FAILED', desc
    env.update(BIN=os.path.join(d, 'obj/VM4_CPU'), NOBUILD='1', J='2', FAST='1', OUT=os.path.join(d, 'out.txt'))
    r = subprocess.run([os.path.join(HERE, 'run_priv.sh')], env=env, capture_output=True, text=True, timeout=3000)
    n = [l for l in r.stdout.split('\n') if l.startswith('programs run')]
    shutil.rmtree(d, ignore_errors=True)
    return i, 'DETECTED' if r.returncode else 'NOT DETECTED', desc + ' (%s)' % (n[0] if n else '?')

if __name__ == '__main__':
    subprocess.run([os.path.join(HERE, 'build.sh')], env=dict(os.environ, SY=os.environ.get('SY', '50')), check=True, capture_output=True)
    sel = [int(x) for x in sys.argv[1:]] or range(len(MUT))
    with ThreadPoolExecutor(max_workers=4) as ex:
        res = sorted(ex.map(lambda i: run(i, MUT[i]), sel))
    det = sum(1 for r in res if r[1] == 'DETECTED')
    out = '\n'.join(['%2d %-13s %s' % r for r in res] + ['%d mutations, %d detected' % (len(res), det)]) + '\n'
    if not sys.argv[1:]:
        open(os.path.join(HERE, '../results/mutate_sys.txt'), 'w').write(out)
    print(out, end='')
    sys.exit(0 if det == len(res) else 1)
