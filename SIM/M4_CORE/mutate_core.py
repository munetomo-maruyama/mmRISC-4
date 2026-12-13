#!/usr/bin/env python3
#---------------------------------------------------------------------------
# mutate_core.py : bug injection into the skeleton core (M4_CORE: the
# glue of the blocks, Plan/P1.md S1) under tb_core
#
#   ./mutate_core.py       -> results/mutate_core.txt
#
# Each mutation is one textual change of a copy of RTL/CPU/M4 (it must
# match exactly once, or it is reported NOT APPLIED); tb_core is built on
# the copy (build_core.sh with M4_RTL) and run on S1's programs (s1/work,
# s1/build.sh first). A mutation is DETECTED when the run fails. Every line
# of the result is to be read: grep NOT.
# Not here: the ROB's room at dispatch (ALU µops only: the queues, 24
# entries, fill first and the ROB holds at most about 30), a µop's length
# (seen at branches and traps), x0 written (its reads take 0 anyway):
# equivalent in S1.1, they come with S1.2 / S2. S1.2: the FTQ's read for a
# jalr's prediction (a wrong one costs restores, not values); the tail copy at
# a restore (until the next dispatch, the entries it would add are flushed
# already).
#---------------------------------------------------------------------------
import glob, os, shutil, subprocess, sys
from concurrent.futures import ThreadPoolExecutor

HERE = os.path.dirname(os.path.abspath(__file__))
RTL = os.path.normpath(os.path.join(HERE, '../../RTL/CPU/M4'))
PROGS = [os.path.join(HERE, 's1/work/%s-%d.elf' % (k, i)) for k in ('alu', 'chain', 'br') for i in range(1, 6)]

C, E = 'M4_CORE/M4_CORE.sv', 'M4_EXU/M4_EXU.sv'
MUT = [
    (C, "p.s1v = u.use_rs1 && u.rs1 != 5'd0 && u.a_sel == A_RS1;", "p.s1v = u.rs1 != 5'd0;",
     'decode: rs1 read whenever its field is not 0 (lui / auipc)'),
    (C, "p.s2v = u.use_rs2 && u.rs2 != 5'd0 && (!u.b_sel || u.is_branch);", "p.s2v = u.rs2 != 5'd0;",
     'decode: rs2 read whenever its field is not 0 (an immediate\'s bits)'),
    (C, "ok = rob_ok && !restore && !flush && (&q_ok[NQA-1:0]);", "ok = rob_ok && !restore && !flush;",
     'dispatch: the queues\' room not checked'),
    (C, "d_lat[k] = 3'd1;", "d_lat[k] = 3'd0;",
     'scheduler: ALU latency 0'),
    (C, "d_s1[k]  = ds_src[k][0];", "d_s1[k]  = ds_src[k][1];",
     'scheduler: the wakeup of source 1 on source 2\'s tag'),
    (C, "d_dv[k]  = ds_wr[k];", "d_dv[k]  = 1'b0;",
     'scheduler: no destination: nothing woken'),
    (C, "d_q[k]   = QW'(k);", "d_q[k]   = QW'(0);",
     'dispatch: every slot to queue 0'),
    (C, "disp_v[k]     = ds_v[k] && ds_take;", "disp_v[k]     = ds_v[k];",
     'dispatch: the ROB written when the group is not taken'),
    (C, "iq[d_idx[k]].rob   <= disp_rob[k];", "iq[d_idx[k]].rob   <= disp_rob[0];",
     'payload: the ROB index of slot 0 for all'),
    (C, "iq[d_idx[k]].src   <= ds_src[k];", "iq[d_idx[k]].src   <= {ds_src[k][0], ds_src[k][1]};",
     'payload: the sources swapped'),
    (C, "iq[d_idx[k]].shift <= dp[k].a_shift;", "iq[d_idx[k]].shift <= 2'd0;",
     'payload: no shift of Zba'),
    (C, "iq[d_idx[k]].word  <= dp[k].word_op;", "iq[d_idx[k]].word  <= 1'b0;",
     'payload: no word ops'),
    (C, "iq[d_idx[k]].uw    <= dp[k].a_uw;", "iq[d_idx[k]].uw    <= 1'b0;",
     'payload: no .uw'),
    (C, "iq[d_idx[k]].wr    <= ds_wr[k];", "iq[d_idx[k]].wr    <= 1'b1;",
     'payload: every µop writes'),
    (C, "rf_const[p][0] <= (e.a_sel == A_PC) ? {{(64-VA){e.pc[VA-1]}}, e.pc, 1'b0} : 64'd0;", "rf_const[p][0] <= 64'd0;",
     'issue: auipc without the pc'),
    (C, "rf_const[p][1] <= e.br ? 64'd0 : {{32{e.imm[31]}}, e.imm};", "rf_const[p][1] <= e.br ? 64'd0 : {32'd0, e.imm};",
     'issue: the immediate not sign-extended'),
    (C, "else        rf_v <= g_v[NA-1:0];", "else        rf_v <= g_v[NA-1:0] & 3'b011;",
     'issue: port 2\'s grants lost'),
    (C, "else        begin ex_v <= rf_v; rx_v <= ex_v; end", "else        begin ex_v <= rf_v; rx_v <= rf_v; end",
     'completion: a cycle before the result'),
    (C, "c_rob[p] <= rx_rob[p];", "c_rob[p] <= ex_rob[p];",
     'completion: the ROB index a stage early'),
    (C, "tr_insn[k]  = t_insn[cptr + RW'(k)];", "tr_insn[k]  = t_insn[cptr];",
     'trace: the instruction of slot 0 for all'),
    (E, "                for (int i = 0; i < 64; i++) mem_l[i] = '0;\n", "",
     'EXU: the register file\'s banks start random (the XOR copies disagree)'),
    # S1.2: branches and the redirect
    (C, "(!u.b_sel || u.is_branch);", "!u.b_sel;",
     'decode: a branch\'s rs2 not read (its b_sel is the immediate)'),
    (C, "else               d_bx[k] = dp[k].pt ? pcl : pci;", "else               d_bx[k] = pci;",
     'dispatch: a branch\'s other way always its target'),
    (C, "pcl = dp[k].pc + (dp[k].rvc ? (VA-1)'(1) : (VA-1)'(2));", "pcl = dp[k].pc + (VA-1)'(2);",
     'dispatch: the next pc of an RVC branch / jalr 4 bytes on'),
    (C, "l = rf_lpc[p] + (rf_lrvc[p] ? (VA-1)'(1) : (VA-1)'(2));", "l = rf_lpc[p] + (VA-1)'(2);",
     'issue: the link of c.jal / c.jalr 4 bytes on'),
    (C, "rf_const[p][1] <= e.br ? 64'd0 : {{32{e.imm[31]}}, e.imm};", "rf_const[p][1] <= {{32{e.imm[31]}}, e.imm};",
     'issue: a branch against x0 compares with its offset'),
    (C, "rf_jmp[p]      <= e.jmp;", "rf_jmp[p]      <= e.jr;",
     'issue: jal not a jump (its link from the ALU)'),
    (C, "c_mp[p] <= rx_v[p] && (rx_bi[p].br ? (br_take[p] != rx_bi[p].pt)", "c_mp[p] <= rx_v[p] && (rx_bi[p].br ? br_take[p]",
     'resolution: a branch mispredicted when taken'),
    (C, ": rx_bi[p].jr && (br_s[p][VA-1:1] != rx_bi[p].bx));", ": 1'b0);",
     'resolution: a jalr never mispredicted'),
    (C, "c_tgt[p] <= rx_bi[p].jr ? br_s[p][VA-1:1] : rx_bi[p].bx;", "c_tgt[p] <= rx_bi[p].bx;",
     'resolution: a jalr\'s target its prediction'),
    (C, "c_ck[p]  <= rx_bi[p].ck;", "c_ck[p]  <= '0;",
     'resolution: the checkpoint 0'),
    (C, "c_ftq[p] <= rx_bi[p].ftq;", "c_ftq[p] <= '0;",
     'resolution: the FTQ block 0'),
    (C, "iq[d_idx[k]].ck    <= ds_ckid;", "iq[d_idx[k]].ck    <= ds_ckid + 3'd1;",
     'payload: the next checkpoint id'),
    (C, "for (int i = 0; i < NIA; i++) fl[i] = restore && ((iq[i].rob - restore_rob - RW'(1)) < nb);",
     "for (int i = 0; i < NIA; i++) fl[i] = 1'b0;",
     'restore: the queues not flushed'),
    (C, "((iq[i].rob - restore_rob - RW'(1)) < nb);", "((iq[i].rob - restore_rob) < nb);",
     'restore: the branch flushed from its queue too (and the youngest kept)'),
    (E, "wn  = rf_v[p] & rf_wr[p] & ~rf_jmp[p];", "wn  = rf_v[p] & rf_wr[p];",
     'EXU: a jump\'s ALU units on (the link ORed with the sum)'),
    (E, "c_x     <= (rf_v[p] & rf_wr[p] & rf_jmp[p]) ? rf_link[p] : 64'd0;", "c_x     <= 64'd0;",
     'EXU: no link'),
]


def run(i, m):
    f, old, new, desc = m
    src = open(os.path.join(RTL, f)).read()
    if src.count(old) != 1:
        return i, 'NOT APPLIED', desc
    d = os.path.join(HERE, 'obj/mc%d' % i)
    shutil.rmtree(d, ignore_errors=True)
    shutil.copytree(RTL, os.path.join(d, 'M4'))
    open(os.path.join(d, 'M4', f), 'w').write(src.replace(old, new))
    env = dict(os.environ, M4_RTL=os.path.join(d, 'M4'), OBJ=os.path.join(d, 'obj'))
    if subprocess.run([os.path.join(HERE, 'build_core.sh')], env=env, capture_output=True).returncode:
        return i, 'BUILD FAILED', desc
    try:
        rc = 0
        for o in (['-rwait', '8'], ['-rwait', '0', '-preload']):   # misses served late; a warm I$ (the queues full)
            rc |= subprocess.run([os.path.join(d, 'obj/VM4_CORE'), '-exit', 'pass'] + o + PROGS,
                                 capture_output=True, timeout=900).returncode
    except subprocess.TimeoutExpired:
        return i, 'NOT DETECTED', desc + ' (the run did not end)'
    shutil.rmtree(d, ignore_errors=True)
    return i, 'DETECTED' if rc else 'NOT DETECTED', desc


if __name__ == '__main__':
    os.makedirs(os.path.join(HERE, 'results'), exist_ok=True)
    with ThreadPoolExecutor(max_workers=4) as ex:
        res = sorted(ex.map(lambda a: run(*a), enumerate(MUT)))
    lines = ['%2d %-13s %s' % r for r in res]
    det = sum(1 for r in res if r[1] == 'DETECTED')
    lines.append('%d mutations, %d detected' % (len(MUT), det))
    out = '\n'.join(lines) + '\n'
    open(os.path.join(HERE, 'results/mutate_core.txt'), 'w').write(out)
    print(out, end='')
    sys.exit(0 if det == len(MUT) else 1)
