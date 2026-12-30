#!/usr/bin/env python3
#---------------------------------------------------------------------------
# mutate_core.py : bug injection into the skeleton core (M4_CORE: the
# glue of the blocks, Plan/P1.md S1) under tb_core
#
#   ./mutate_core.py [n ...]   (all, or the numbers given)  -> results/mutate_core.txt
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
#
# PERF (S1.2b): the predictors' training and recovery change no value, only
# the predictions. Such a mutation is DETECTED when the run fails or when the
# restores on 20 `br` programs (-rwait 8) are more than the design's (the
# baseline, from obj/core: ./build_core.sh first). Not here: a return's
# pointer not popped at a restore, its top popped (the restore writes the top
# into the slot: the RAS answers the same, one deeper, until it wraps).
#
# S1.3 (the x0 port: M4_X0, M4_MDU, the scheduler's xw / ser / b0, D1's rule)
# runs the `x0` programs too. Not here: the wake of M4_MDU's µops later, its
# completion a cycle early, mul / mulw on M4_MDU, a divide of 0 through the
# steps (each costs cycles, not values). A kill missed in F1 / F2 changes no
# value (the µop writes by restore + 3, before the refill from fetch gives its
# register out again): M4_CORE's check (an x0 µop that announces its write is
# in the ROB) finds it.
#
# S2.1 (loads and stores: M4_LDP, the memory queue, the store queue, the
# take-back) runs the `mem` programs too. Not here: a store taken back but not
# squashed in RF or EX (equivalent in S2.1: it runs again, and writes its entry
# again, before it can commit, since it waits for the older missed load; a load
# that could see the first entry is taken back with it or waits for its grant
# again under MCONS). They matter once a load may pass an older store (S2.4).
# Version 9 (Vivado run 12): yk_r without its rp_* term (a load dropped by a
# restore still written and bypassed a cycle later) is equivalent too: a µop
# dispatched in that cycle may take the freed register, but writes it later
# and its readers wait for that write; and a load in M2 then was in M1 at the
# restore, dropped there by yk. The term is kept as a guard.
# Version 11 (Vivado run 14): that term is now o_rk, a register; in o_wv it is
# the same guard. sqf's !sqf_q matters only for restores in two cycles running,
# which the programs never gave (a check on br, mem and x0): a guard too.
# o_ld without o_rk changes cycles, not values (all 1,500 runs pass): the
# dropped load completes a freed ROB entry (dispatch clears done again), or
# takes grants back and asks for its line for nothing.
# S2.4: not here, a forwarded load's data written although a restore has dropped
# the load (fw_v without yk_r: the register is free, and its next owner writes
# later); and four of the training (of two branches of a block in a cycle, or
# of a cycle and the one before it, the first not trained; a new entry of the
# training queue over another; the FTQ's block freed before its history is
# read): CoreMark moves by 1 % at most, up or down. Those that need M4_CPU's
# memory or CoreMark are at the end of mutate_cpu.py.
# The register file's banks (2026-12-29): not here, the steering of a group in R1 counting the uops that stay
# there (r1_v for in_tk): the ones taken go first, so only the queues' balance and room change, not a value.
#---------------------------------------------------------------------------
import glob, os, shutil, subprocess, sys
import part
from concurrent.futures import ThreadPoolExecutor

HERE = os.path.dirname(os.path.abspath(__file__))
RTL = os.path.normpath(os.path.join(HERE, '../../RTL/CPU/M4'))
PROGS = [os.path.join(HERE, 's1/work/%s-%d.elf' % (k, i)) for k in ('alu', 'chain', 'br') for i in range(1, 6)] + \
        [os.path.join(HERE, 's1/work/x0-%d.elf' % i) for i in range(1, 21)] + \
        [os.path.join(HERE, 's1/work/mem-%d.elf' % i) for i in range(1, 11)]     # (kills are rarer)

MEM2 = [os.path.join(HERE, 's1/work/mem-%d.elf' % i) for i in (1, 2, 3, 30)]
C, E, D, F = 'M4_CORE/M4_CORE.sv', 'M4_EXU/M4_EXU.sv', 'M4_DECODE/M4_DECODE.sv', 'M4_FETCH/M4_FETCH.sv'
X, M, S = 'M4_X0/M4_X0.sv', 'M4_MDU/M4_MDU.sv', 'M4_SCHED/M4_SCHED.sv'
A, R = 'M4_ALU/M4_ALU.sv', 'M4_RENAME/M4_RENAME.sv'
N, B, P = 'M4_TRAIN/M4_TRAIN.sv', 'M4_ROB/M4_ROB.sv', 'M4_LDP/M4_LDP.sv'
UNIT = {D: ['M4_DECODE/run.sh'], S: ['M4_SCHED/run.sh', '1', 'core'], B: ['M4_ROB/run.sh'], P: ['M4_LDP/run.sh'], R: ['M4_RENAME/run.sh'], E: ['M4_EXU/run.sh']}   # tried when the programs find nothing
PERF = 'perf'
BRP = [os.path.join(HERE, 's1/work/br-%d.elf' % i) for i in range(1, 21)]
MUT = [
    (C, "p.s1v = u.use_rs1 && u.rs1 != 5'd0 && u.a_sel == A_RS1 && !u.is_csr;", "p.s1v = u.rs1 != 5'd0 && !u.is_csr;",
     'decode: rs1 read whenever its field is not 0 (lui / auipc)'),
    (C, ": u.use_rs2 && u.rs2 != 5'd0 && (!u.b_sel || u.is_branch || u.cls == C_ST || u.cls == C_AMO);", ": u.rs2 != 5'd0;",
     'decode: rs2 read whenever its field is not 0 (an immediate\'s bits)'),
    (C, "ok = ok && (!st_q.n1[q] || q_f1[q]) && (!st_q.n2[q] || q_ok[q]);", "ok = ok;",
     'dispatch: the queues\' room not checked'),
    (C, "d_lat[k] = d_isld[k] ? 3'(LLAT) : (!d_x0[k] || (dp[k].fk != FK_NONE && dp[k].x0k == X_NONE)) ? 3'd1 :", "d_lat[k] = d_isld[k] ? 3'(LLAT) : (!d_x0[k] || (dp[k].fk != FK_NONE && dp[k].x0k == X_NONE)) ? 3'd0 :",
     'scheduler: ALU latency 0'),
    (C, "d_s1[k]  = ds_src[k][0];", "d_s1[k]  = ds_src[k][1];",
     'scheduler: the wakeup of source 1 on source 2\'s tag'),
    (C, "d_dv[k]  = ds_wr[k];", "d_dv[k]  = 1'b0;",
     'scheduler: no destination: nothing woken'),
    (C, "s.q[k] = pl[k] ? o[n] : 2'd0;", "s.q[k] = 2'd0;",
     'dispatch: every slot to queue 0'),
    (C, ".disp_take(ds_take),", ".disp_take(1'b1),",
     'dispatch: the ROB written when the group is not taken'),
    (C, "e.rob   = disp_rob[k];", "e.rob   = disp_rob[0];",
     'payload: the ROB index of slot 0 for all'),
    (C, "e.src   = ds_src[k];", "e.src   = {ds_src[k][0], ds_src[k][1]};",
     'payload: the sources swapped'),
    (C, "e.shift = dp[k].a_shift;", "e.shift = 2'd0;",
     'payload: no shift of Zba'),
    (C, "e.word  = dp[k].word_op;", "e.word  = 1'b0;",
     'payload: no word ops'),
    (C, "e.uw    = dp[k].a_uw;", "e.uw    = 1'b0;",
     'payload: no .uw'),
    (C, "e.wr    = ds_wr[k];", "e.wr    = 1'b1;",
     'payload: every µop writes'),
    (C, "rf_const[p][0] <= (e.a_sel == A_PC) ? {{(64-VA){e.pc[VA-1]}}, e.pc, 1'b0} : 64'd0;", "rf_const[p][0] <= 64'd0;",
     'issue: auipc without the pc'),
    (C, ": {{32{e.imm[31]}}, e.imm};   // (a branch's rs2 x0: 0)", ": {32'd0, e.imm};",
     'issue: the immediate not sign-extended'),
    (C, "else        rf_v <= g_v[NA-1:0] & ~{NA{k_v}};", "else        rf_v <= g_v[NA-1:0] & ~{NA{k_v}} & 3'b011;",
     'issue: port 2\'s grants lost'),
    (C, "rx_v <= ex_v & ~{NA{k_v}}; end", "rx_v <= rf_v & ~{NA{k_v}}; end",
     'completion: a cycle before the result'),
    (C, "c_rob[p] <= rx_rob[p];", "c_rob[p] <= ex_rob[p];",
     'completion: the ROB index a stage early'),
    (C, "tr_insn[k]  = t_insn[cptr + RW'(k)];", "tr_insn[k]  = t_insn[cptr];",
     'trace: the instruction of slot 0 for all'),
    (E, "nw_vp[w] = nw_v[w] || (ini && w != NA);", "nw_vp[w] = nw_v[w];",
     'EXU: x1 .. x31 not written after a reset'),
    # S1.2: branches and the redirect
    (C, "(!u.b_sel || u.is_branch || u.cls == C_ST || u.cls == C_AMO);", "(!u.b_sel || u.cls == C_ST);",
     'decode: a branch\'s rs2 not read (its b_sel is the immediate)'),
    (C, "else               d_bx[k] = dp[k].pt ? pcl : pci;", "else               d_bx[k] = pci;",
     'dispatch: a branch\'s other way always its target'),
    (C, "pcl = dp[k].pc + (dp[k].rvc ? (VA-1)'(1) : (VA-1)'(2));", "pcl = dp[k].pc + (VA-1)'(2);",
     'dispatch: the next pc of an RVC branch / jalr 4 bytes on (also the training\'s parcel)', PERF),
    (C, "l = rf_lpc[p] + (rf_lrvc[p] ? (VA-1)'(1) : (VA-1)'(2));", "l = rf_lpc[p] + (VA-1)'(2);",
     'issue: the link of c.jal / c.jalr 4 bytes on'),
    (C, "rf_const[p][1] <= e.br ? 64'd0 : (p == 0", "rf_const[p][1] <= (p == 0",
     'issue: a branch against x0 compares with its offset'),
    (C, "rf_jmp[p]      <= e.jmp ||", "rf_jmp[p]      <= e.jr ||",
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
    (C, "e.ck    = ds_ckid;", "e.ck    = ds_ckid + 3'd1;",
     'payload: the next checkpoint id'),
    (C, "fl[i] = restore && ((iq[i].rob - restore_rob - RW'(1)) < knb);",
     "fl[i] = 1'b0;",
     'restore: the queues not flushed'),
    (C, "fl[i] = restore && ((iq[i].rob - restore_rob - RW'(1)) < knb);", "fl[i] = restore && ((iq[i].rob - restore_rob) < knb);",
     'restore: the branch flushed from its queue too (and the youngest kept)'),
    (E, "wn  = rf_v[p] & rf_wr[p] & ~rf_jmp[p];", "wn  = rf_v[p] & rf_wr[p];",
     'EXU: a jump\'s ALU units on (the link ORed with the sum)'),
    (E, "c_x     <= (rf_v[p] & rf_wr[p] & rf_jmp[p]) ? rf_link[p] : 64'd0;", "c_x     <= 64'd0;",
     'EXU: no link'),
    # S1.2b: the predictors' recovery and training (PERF: more restores)
    (C, "be_hist    = restore_hx[0] ? rs_hist : {rs_hist[HL-2:0], restore_hx[1]};", "be_hist    = '0;",
     'recovery: no history', PERF),
    (C, "be_hist    = restore_hx[0] ? rs_hist : {rs_hist[HL-2:0], restore_hx[1]};", "be_hist    = restore_hx[0] ? rs_hist : {rs_hist[HL-2:0], ~restore_hx[1]};",
     'recovery: the branch\'s bit its prediction', PERF),
    (C, "be_ras_ptr = r.call ? rs_rptr + 4'd1 : r.ret ? rs_rptr - 4'd1 : rs_rptr;", "be_ras_ptr = r.call ? rs_rptr : r.ret ? rs_rptr - 4'd1 : rs_rptr;",
     'recovery: a jalr call not pushed', PERF),
    (C, "be_ras_top = r.call ? r.link : r.ret ? rs_rsec : rs_rtop;", "be_ras_top = r.call ? r.link : rs_rtop;",
     'recovery: a return\'s top not popped', PERF),
    (C, "be_ras_top = r.call ? r.link : r.ret ? rs_rsec : rs_rtop;", "be_ras_top = rs_rtop;",
     'recovery: the RAS\'s top as before the block', PERF),
    (C, "assign tq_id = tqe[tq_hp].ftq;", "assign tq_id = tqe[tq_hp + 3'd1].ftq;",
     'training: the FTQ read at another entry', PERF),
    (F, "sec_q <= ras[ras_ptr - 4'd1];", "sec_q <= ras[ras_ptr];",
     'recovery (version 10): the RAS\'s second a cycle after a redirect off by one', PERF),
    # S2.4: the history, M4_TRAIN, its queue, the FTQ's release
    (F, "else if (ovr_q || resume)   fh <= hist;", "else if (resume)   fh <= hist;",
     'fetch: F1\'s history not put right after an override', PERF),
    (F, "else if (f1_go)             fh <= {fh[HL-2:0], p_taken};", "else if (f1_go)             fh <= {fh[HL-2:0], 1'b0};",
     'fetch: F1\'s history without the uBTB\'s bits', PERF),
    (C, "ce[k] <= '{blk: l[22:4], ftq: b.ftq, br: p & {8{b.br}}, tk: p & {8{b.pt ^ bqm[k]}},", "ce[k] <= '{blk: l[22:4], ftq: b.ftq, br: p & {8{b.br}}, tk: p & {8{b.pt}},",
     'training: the outcome the prediction', PERF),
    (C, "l = b.link - (VA-1)'(1);                             // its last parcel", "l = b.link;",
     'training: the parcel after the branch\'s last', PERF),
    (N, "else        tw_v <= {(TNT+1){t5_v}} & we;", "else        tw_v <= '0;", 'training: TAGE not written', PERF),
    (N, "wd[j] = {2'd0, t_g[5][j], nc}; more = 1'b0;", "more = 1'b0;", 'training: no new entry', PERF),
    (N, "wd[j] = {2'd0, t_g[5][j], nc};", "wd[j] = {2'd0, ~t_g[5][j], nc};", 'training: a new entry\'s tag', PERF),
    (N, "wd[0][2*q +: 2] = tk[q] ? (b == 2'd3 ? b : b + 2'd1) : (b == 2'd0 ? b : b - 2'd1);", "wd[0][2*q +: 2] = tk[q] ? (b == 2'd0 ? b : b - 2'd1) : (b == 2'd3 ? b : b + 2'd1);",
     'training: the base\'s counter the wrong way', PERF),
    (N, "t_ix[2][j] <= tg_idx(j, t1_blk[13:4], t1_h);", "t_ix[2][j] <= tg_idx(j, t1_blk[13:4], '0);", 'training: the index without the history', PERF),
    (N, "t5_h[j] <= r2[j][31:24] == t_g[4][j];", "t5_h[j] <= 1'b0;", 'training: the tagged tables never found', PERF),
    (N, "bw_v <= q_take && q_btb;", "bw_v <= 1'b0;", 'training: the BTB not written', PERF),
    (C, "bd    = restore ? restore_pc  : bw_t;", "bd    = bw_t;",
     'training: a mispredicted jalr\'s target its prediction', PERF),
    # ---- S1.3: the x0 port
    (C, "s.q[k] = pl[k] ? o[n] : 2'd0;", "s.q[k] = pl[k] ? o[n] : 2'(k);",
     'x0: not steered to queue 0'),
    (C, "(dp[k].x0k == X_MDU) ? 3'd0 : 3'(LX);", "(dp[k].x0k == X_MDU) ? 3'd0 : 3'(LX - 1);",
     'x0: the fixed latency a cycle short'),
    (C, "(dp[k].x0k == X_MDU) ? 3'd0 : 3'(LX);", "3'(LX);",
     'x0: M4_MDU\'s µops woken at the fixed latency'),
    (C, "d_ser[k] = d_x0[k] && dp[k].x0k == X_MDU;", "d_ser[k] = 1'b0;",
     'x0: M4_MDU\'s µops not one after the other'),
    (C, "d_ew[k]  = ds_wr[k] && (!d_x0[k] || (dp[k].fk != FK_NONE && dp[k].x0k == X_NONE)) && !d_mq[k];", "d_ew[k]  = 1'b0;",
     'x0: queue 0\'s writers not held back (b0)'),
    (C, "rf_wr[p]       <= e.wr && e.xk == X_NONE;", "rf_wr[p]       <= e.wr;",
     'x0: ALU 0 writes for an x0 µop too'),
    (C, "else        begin ex_v <= rf_v & ~{{(NA-1){1'b0}}, rf0_xk != X_NONE || rf0_fk == FK_IF || rf0_fk == FK_VX} & ~{NA{k_v}};", "else        begin ex_v <= rf_v & ~{NA{k_v}};",
     'x0: completed by ALU 0 as well (before its result)'),
    (C, "&& !(rp_v    && (rf_rob[0] - rp_rob      - RW'(1)) < rp_nb);", ";",
     'x0 kill: not in RF for a restore in the grant\'s cycle'),
    (C, "assign rf0_ok = !flush && !rp_f && !(restore && (rf_rob[0] - restore_rob - RW'(1)) < knb)",
     "assign rf0_ok = !flush && !rp_f",
     'x0 kill: not in RF for a restore now'),
    (C, "cmp_v[NA] = xc2_v; cmp_rob[NA] = xc2_rob;", "cmp_v[NA] = xc2_v; cmp_rob[NA] = xc1_rob;",
     'x0: the completion\'s ROB index of the cycle before'),
    (X, "assign cap    = ex_v && !ex_sq && !killed(ex_rob, kv, kr, knb, kf);", "assign cap    = ex_v && !ex_sq;",
     'x0 kill: not at the capture'),
    (X, "assign hk  = h_v && killed(h_rob, kv, kr, knb, kf);", "assign hk  = 1'b0;",
     'x0 kill: not in M4_MDU'),
    (X, "assign f2_n = f1_v && !killed(f1_rob, kv, kr, knb, kf);", "assign f2_n = f1_v;",
     'x0 kill: not in F1'),
    (X, "assign f2_ok = f2_v && !killed(f2_rob, kv, kr, knb, kf);", "assign f2_ok = f2_v;",
     'x0 kill: not in F2'),
    (X, "return f_ || (v_ && (rob - r_ - RW'(1)) < n_);", "return f_ || (v_ && (rob - r_) < n_);",
     'x0 kill: the restoring branch\'s own index taken as younger'),
    (X, "assign go  = h_v && h_ph == 2'd0 && md && !fix_ex;", "assign go  = h_v && h_ph == 2'd0 && md;",
     'x0: M4_MDU\'s write in the X of a fixed-latency µop'),
    (X, "assign b0     = fix_ex || go;", "assign b0     = fix_ex;",
     'x0: b0 not for M4_MDU\'s write'),
    (X, "assign b0     = fix_ex || go;", "assign b0     = go;",
     'x0: b0 not for the fixed-latency writes'),
    (X, "assign ack = h_v && h_ph == 2'd2 && !hk;", "assign ack = h_v && h_ph == 2'd1 && !hk;",
     'x0: M4_MDU\'s write a cycle early'),
    (X, "d_neg   <= ex_op == ALU_SLL || ex_op == ALU_ROL;", "d_neg   <= ex_op == ALU_SLL;",
     'slow ALU: rol rotates right'),
    (X, "if (d_clz) tz = ctz64_1(rev64(d_word ? {a32, 32'hFFFF_FFFF} : xa));", "if (d_clz) tz = ctz64_1(rev64(d_word ? {a32, 32'd0} : xa));",
     'slow ALU: clzw counts past the word'),
    (X, "xr     <= f2_ok ? sres : mres;", "xr     <= mres;",
     'slow ALU: its result lost'),
    (X, "msum = m2_w ? {{32{m2_ll[31]}}, m2_ll[31:0]} : {hi, m2_ll[31:0]};", "msum = m2_w ? {32'd0, m2_ll[31:0]} : {hi, m2_ll[31:0]};",
     'mul: mulw not sign-extended'),
    (X, "hi   = m2_ll[63:32] + m2_lh + m2_hl;", "hi   = m2_ll[63:32] + m2_lh;",
     'mul: a cross product left out'),
    (M, "base <= {q_hh, q_ll} - 128'(neg);", "base <= {q_hh, q_ll};",
     'MDU: mulh\'s negative high half without the 1 taken off before'),
    (X, "for (int i = 7; i >= 0; i--) if (c.nz[i]) sel = 3'(i);", "for (int i = 0; i < 8; i++) if (c.nz[i]) sel = 3'(i);",
     'slow ALU: ctz takes the last byte with a one'),
    (X, "return 7'(6'(c[0]) + 6'(c[1])) + 7'(6'(c[2]) + 6'(c[3]));", "return 7'(6'(c[0]) + 6'(c[1])) + 7'(6'(c[2]));",
     'slow ALU: cpop without the top 16 bits'),
    (X, "{57'd0, ({7{q_cz}} & ctz64_2(q_tz)) |", "{57'd0, ctz64_2(q_tz) |",
     'slow ALU: the counts in every result'),
    ('M4_MUL32/M4_MUL32.sv', "        p <= m;", "        p <= OW'(a * b);",
     'mul: a product a cycle early'),
    (M, "r = rneg ? 64'd0 - r : r;", "r = r;",
     'MDU: the remainder\'s sign'),
    (M, "qa  <= ma << lz[5:0];", "qa  <= ma;",
     'MDU: the dividend not shifted past its leading zeros'),
    (M, "result <= op[1] ? {{32{ap[31]}}, ap[31:0]} : ~64'd0;", "result <= op[1] ? {32'd0, ap[31:0]} : ~64'd0;",
     'MDU: remuw by zero not sign-extended'),
    (M, "default: result <= cstep[126:63];      // clmulr", "default: result <= cstep[127:64];      // clmulr",
     'MDU: clmulr as clmulh'),
    (S, "if (d_ser[k]) cam[k] = cam[k] | (v & ser);", "",
     'scheduler: ser not waited for'),
    (S, "| (b0 & ew[i] & (i < EA));", ";",
     'scheduler: b0 ignored'),
    (S, "wq_n[j] = 1'b1; ta_n[j] = 1'b0;     // (d_lat 0", "wq_n[j] = 1'b0; ta_n[j] = 1'b0;     // (d_lat 0",
     'scheduler: the wake from outside lost'),
    (S, "assign d_hi_ = hi_oh;", "assign d_hi_ = lo_oh;",
     'payload: the second of a queue written at the first\'s entry'),
    (D, "6'd2, 6'd6, 6'd7, 6'd32: slow = !b_sel || (alu_op == 6'd2 && a_uw);", "6'd2, 6'd6, 6'd7, 6'd32: slow = !b_sel;",
     'decode: slli.uw on the fast ALU'),
    (D, "(mdu_op == 4'd0) ? X_MUL : X_MDU;", "X_MUL;",
     'decode: mulh / div on the pipelined multiplier'),
    (C, "e      = x1 ? pay(1) : pay(2);", "e      = pay(1);",
     'payload: the x0 µop of slot 2 with slot 1\'s fields'),
    (C, "e.a_sel = xs.a_sel; e.imm[XIB-1:0] = xs.imm;", "e.a_sel = xs.a_sel;",
     'payload: an x0 µop of slot 1 / 2 without its immediate'),
    (C, "e.br    = 1'b0;     e.jmp  = 1'b0;", "e.jmp  = 1'b0;",
     'payload: an x0 µop of slot 1 / 2 keeps the entry\'s branch bit'),
    (C, "(p == 0 && e.xk != X_NONE) ? {{(64-XIB){1'b0}}, e.imm[XIB-1:0]}", "(p == 0 && e.xk == X_MDU) ? {{(64-XIB){1'b0}}, e.imm[XIB-1:0]}",
     'issue: an x0 µop\'s immediate read whole (its upper bits stale)'),
    (S, "first = ~d_hi[k];", "first = 1'b1;",
     'scheduler: the x0 µop of slot 1 / 2 takes queue 0\'s lowest entry (slot 0\'s)'),
    (D, " & ~(sxx[0] & sxx[1] & sxx[2])", "",
     'decode: x0 µops in slots 1 and 2 (3 into queue 0)'),
    (A, "cz  = g_cz && (cz_n ? b_z : !b_z);", "cz  = g_cz && (cz_n ? !b_z : b_z);",
     'ALU: czero.eqz and czero.nez swapped'),
    (A, "|| (a[i] && cz) ||", "|| (a[i] && (i >= 48 || cz)) ||",
     'ALU: czero\'s upper 16 bits not cleared'),
    (A, "|| (a[i] && cz) ||", "|| (a[i] && g_cz) ||",
     'ALU: czero without its zero test'),
    (A, "|| (i >= 32 && sw);", "|| (i >= 33 && sw);",
     'ALU: slliw\'s bit 32 lost'),
    (A, "2'd2:    sw = g_slw && r1[63];", "2'd2:    sw = g_slw && r1[31];",
     'ALU: slliw\'s upper half from the wrong bit of r1 (a shift by 17 to 31)'),
    # S2.1
    (C, ": u.use_rs2 && u.rs2 != 5'd0 && (!u.b_sel || u.is_branch || u.cls == C_ST || u.cls == C_AMO);",
     ": u.use_rs2 && u.rs2 != 5'd0 && (!u.b_sel || u.is_branch);",
     'decode: a store\'s data not a source (not woken by its producer)'),
    (C, "ok = rob_ok && sq_ok;", "ok = rob_ok;",
     'dispatch: the store queue\'s room not checked'),
    (C, "for (int q = 0; q <= NQA; q++) ok = ok &&", "for (int q = 0; q < NQA; q++) ok = ok &&",
     'dispatch: the memory queue\'s room not checked'),
    (D, " & ~(smm[0] & smm[1] & smm[2])", "",
     'D1: 3 memory µops a group (the memory queue takes 2)'),
    (C, ".MCONS(1'b1)", ".MCONS(1'b0)",
     'scheduler: a load does not wait for the older stores'),
    (S, "cam[k][j] = cam[k][j] | (v[j] & ~isld[j]);", "cam[k][j] = cam[k][j];",
     'scheduler (MCONS): a load does not wait for the stores in the queue'),
    (S, " ||\n                    (MCONS && d_vd[m] && d_q[m] == QW'(NQA) && !d_ld[m] && d_q[k] == QW'(NQA) && d_ld[k])) begin",
     ") begin",
     'scheduler (MCONS): a load does not wait for an older store of its group'),
    (C, "d_lat[k] = d_isld[k] ? 3'(LLAT) :", "d_lat[k] = d_isld[k] ? 3'(LLAT - 1) :",
     'scheduler: a load\'s dependents a cycle early'),
    (C, "mq2 = (d_mq[0] && d_mq[1]) ? mqk[1] : mqk[2];", "mq2 = mqk[2];",
     'memory payload: the second always slot 2\'s'),
    (C, "else        rf_v <= g_v[NA-1:0] & ~{NA{k_v}};", "else        rf_v <= g_v[NA-1:0];",
     'take-back: the ALU grants of its cycle not squashed'),
    (C, "rx_v <= ex_v & ~{NA{k_v}}; end", "rx_v <= ex_v; end",
     'take-back: the ALU µops in EX not squashed (their completion, a branch\'s resolution)'),
    (C, "rf0_xk != X_NONE && rf0_ok && !k_v;", "rf0_xk != X_NONE && rf0_ok;",
     'take-back: an x0 µop in RF not squashed'),
    (C, ".ex_sq(k_v)", ".ex_sq(1'b0)",
     'take-back: an x0 µop in EX captured by M4_X0'),
    (C, ".i_v(lr_v && !k_v && !yk(lr.rob))", ".i_v(lr_v && !yk(lr.rob))",
     'take-back: a load in RF not squashed'),
    (C, ".k_ex(k_v || yk(l_stt[0].rob))", ".k_ex(yk(l_stt[0].rob))",
     'take-back: a load in EX not squashed'),
    (C, "for (int i = 0; i < SQN; i++) lr_old[i] = {1'b0,", "for (int i = 0; i < SQN; i++) lr_old[i] = 1'b0 && {1'b0,",
     'load: the older stores not checked (no o_late)'),
    (C, "sqf[i] = u && (flush || (restore && (sq_rob[i] - restore_rob - RW'(1)) < knb));", "sqf[i] = u && flush;",
     'store queue: a restore\'s younger stores kept'),
    (C, "else if (rp_v) t = sq_tail - SQW'($countones(sqf_q));", "else if (rp_v) t = sq_tail;",
     'store queue (version 11): its tail not taken back a cycle after a restore'),
    (C, ".sqf(sqf_l),", ".sqf('0),",
     'store queue (run 16): a restore\'s stores not freed in M4_LDP'),
    (C, "2'd1:    sw_be <= 8'h03 << se_va[2:0];", "2'd1:    sw_be <= 8'h01 << se_va[2:0];",
     'store: a halfword\'s upper byte lost'),
    (C, "mop[2] << {se_va[2:0], 3'b000};", "mop[2];",
     'store: its data not aligned to its bytes'),
    (C, ".ld_nv(l_nv && l_nt.wr)", ".ld_nv(1'b0)",
     'load: its result not announced (EX\'s bypass not set for it)'),
    (C, "mr_v <= k_v && o_miss && !o_uc;", "mr_v <= 1'b0;",
     'miss: not requested'),
    (C, "disp_st[k]    = dp[k].cls == C_ST;", "disp_st[k]    = 1'b0;",
     'ROB: a store not counted at commit (never drained)'),
    (C, "localparam int RLD = 6;", "localparam int RLD = 1;",
     'release: a cycle late only (a load that looked before the change is not blocked yet)'),
    (S, "assign lrisk = |lgq[KD:KD-SHADOW+1];", "assign lrisk = 1'b0;",
     'scheduler: an entry granted in a load\'s shadow leaves before its take-back'),
    # S2.4: the steering, the checkpoints, the forwarding, the split store, the misses' ring
    (C, "s.n2[0]   = |s.hi;", "s.n2[0]   = 1'b0;", 'steering: 2 x0 uops into queue 0 with room for 1'),
    (C, "s.n2[NQA] = (mm[0] && mm[1]) || (mm[0] && mm[2]) || (mm[1] && mm[2]);", "s.n2[NQA] = 1'b0;", 'steering: 2 memory uops with room for 1'),
    (C, "st_r <= in_adv_d ? steer(in_tk, in_pay, q_lt)", "st_r <= in_adv_d ? steer(nx_v, nx_pay, q_lt)", 'steering: the group before\'s'),
    (B, "ckd_n[cmp_ck[p]] = 1'b1;", "ckd_n[cmp_ck[p] + CW'(1)] = 1'b1;", 'ROB: the next checkpoint freed'),
    (B, "if (|(dv & disp_ck)) ckd_n[ck_head + ck_open[CW-1:0]] = 1'b0;", "", 'ROB: a checkpoint given out already free'),
    (S, "kmask[j] = kr && !k_f && kr_idx", "kmask[j] = kr && kr_idx", 'scheduler: a forwarded load blocked too (done twice)'),
    (P, "cov[i] = ((q_be[i] & a_lm) == a_lm) & q_dv[i];", "cov[i] = ((q_be[i] & a_lm) == a_lm);", 'split store: forwarded before its data is there'),
    (P, "a_lm <= bmask(ex_va[2:0], ex_size);", "a_lm <= bmask(ex_va[2:0], i_size);", "a load's bytes by the next load's size"),
    (S, "conv[e] = SPLIT & freee[MB + e] & ~isld[MB + e] & ~gd[e];", "conv[e] = 1'b0;", 'split store: its data never sent'),
    (S, "dok_n[e] = ~(|(Dd[e] & nst)) & ~(|(Dd[e] & nlg & ~gnt)) & ~allocd[MB + e] & ~fw[MB + e];", "dok_n[e] = ~allocd[MB + e] & ~fw[MB + e];", 'split store: its data taken before it is there'),
    (S, "if (SPLIT && d_vd[m] && d_dv[m] && d_sp[k] && d_s2v[k] && d_d[m] == d_s2[k]) crow[k] = crow[k] | seld[m];", "",
     'split store: its data from the same group not waited for'),
    (C, "sc_v <= swk && !sw_at && sw_d;", "sc_v <= swk && !sw_at;", 'split store: completed on its address'),
    (C, "if (!hit) mr_id = ml_t;", "", 'misses: a new line\'s load waits for another'),
    (C, "if (mlv[i] && ml[i] == mr_pa) begin hit", "if (ml[i] == mr_pa) begin hit", 'misses: a line gone from the ring still found'),
    (C, "assign rl_lv = {dm_soon, ld_q[RLD-1][3]};", "assign rl_lv = {dm_soon, 1'b0};", 'misses: no release for a line'),
    (C, "if (dm_take) ml_r <= ml_r + MQW'(1);", "", 'misses: the same line asked for again'),
    (S, "bid[j] <= k_id;", "bid[j] <= '0;", 'scheduler: every load waits for line 0'),
    (C, "assign sqc_v   = dr_p;", "assign sqc_v   = dr_done;",
     'drain: the entry freed with its D$ write (a load reads the old word)'),
    # after Vivado run 17
    (D, "assign r1_w = (r1_n == 2'd0) || (in_adv && in_n != 2'd0);", "assign r1_w = in_adv && in_n != 2'd0;", 'decode: an empty R1 not filled'),
    (D, "assign r1_w = (r1_n == 2'd0) || (in_adv && in_n != 2'd0);", "assign r1_w = (r1_n == 2'd0) || in_n != 2'd0;", 'decode: R1 moves on without renaming'),
    (D, "r1_u[0] <= in_n[1] ? r1_u[2] : r1_u[1];", "r1_u[0] <= r1_u[1];", 'decode: two taken, one moved up'),
    (D, "if (acc) g_u <= dg;", "if (acc && !r1_w) g_u <= dg;", 'decode: G not written while R1 moves on'),
    # after Vivado run 18
    (C, "ds_take_d = ok;", "ds_take_d = 1'b1;", "rename: DS's data written while the group waits"),
    (R, "assign go_d   = ~(|ds_v) | ds_take_d;", "assign go_d   = ~(|ds_v);", "rename: DS's data not written when the group leaves"),
    (R, "assign adv1_d = go_d & free_ok & adv_ok & ~init_b;", "assign adv1_d = go_d & adv_ok & ~init_b;", "rename: R2's data written while short of registers"),
    (D, "assign r1_wd = (r1_n == 2'd0) || (in_adv_d && in_n != 2'd0);", "assign r1_wd = (r1_n == 2'd0) || in_n != 2'd0;", "decode: R1's data moved without renaming"),
    # after Vivado run 19
    (C, "d_vd[k]  = d_iq[k] || d_mq[k];", "d_vd[k]  = d_iq[k];", "scheduler: the memory queue's matrix rows not written"),
    (C, "d_vd[k]  = d_iq[k] || d_mq[k];", "d_vd[k]  = 1'b1;", "scheduler: the matrices take the empty slots of a dispatched group too"),
    (S, "seld[k][i] = d_vd[k] & inq & (first ? lo_oh[i] : hi_oh[i]);", "seld[k][i] = d_vd[k] & inq & lo_oh[i];",
     "scheduler: a high slot's matrix rows written in the low entry"),
    (S, "Dm_n[i][j] = allocd[i] ? ns[j] : (allocd[j] ? 1'b0 :", "Dm_n[i][j] = allocd[i] ? ns[j] : (allocd[j] & 1'b0 ? 1'b0 :",
     "scheduler: a new entry's column not cleared in the old rows"),
    (S, "Oa_n[q][i][jj] = allocd[q*EA + jj] ? 1'b0 : Oa[q][i][jj];", "Oa_n[q][i][jj] = Oa[q][i][jj];",
     "scheduler: a new ALU entry's column not cleared in the age matrix"),
    (E, "t_q <= nw_tp[w][DW-1:0];", "t_q <= nw_tp[(w + 1) % NW][DW-1:0];",
     "EXU: a read group's bank written at another port's register"),
    (E, "x = rb[r][rs[r][7:6]];", "x = rb[r][rs[r][7:6] == 2'd3 ? 2'd2 : rs[r][7:6]];",
     "EXU: ALU 2's bank never read"),
    # after Vivado run 20
    (F, "if (rw_v)         ras_n[rw_ptr] = rw_top;", "if (1'b0)         ras_n[rw_ptr] = rw_top;",
     'fetch: the restore\'s RAS entry not written', PERF),
    (F, "always_ff @(posedge clk) begin rw_ptr <= be_ras_ptr; rw_top <= be_ras_top; end",
     "always_ff @(posedge clk) begin rw_ptr <= be_ras_ptr + 4'd1; rw_top <= be_ras_top; end",
     'fetch: the restore\'s RAS entry written above the pointer', PERF),
    (C, "return IDXW'(p*EA) + IDXW'(i[EAW-1:0]);", "return IDXW'(i[EAW-1:0]);",
     "RF: every ALU port reads queue 0's payload"),
    (S, "nr_n[i] = nr_n[i] | k_v | fl[i];", "nr_n[i] = nr_n[i] | k_v;",
     "scheduler: a flushed entry may be selected in the next cycle"),
    # after ASAP7's placement (2026-12-23): the decision last, the data's enables without it
    (B, "{W{rob_ok & ~(restore | flush)}};", "{W{1'b1}};",
     'ROB: a waiting group written over entries still in use'),
    (B, "un[1][n] = used + (RW+1)'(nd) - (RW+1)'(n);", "un[1][n] = used - (RW+1)'(n);",
     'ROB: a dispatched group not counted'),
    (S, "q_ok_n[q] = two[d_tk]; q_f1_n[q] = seen[d_tk];", "q_ok_n[q] = two[0]; q_f1_n[q] = seen[0];",
     'scheduler: the room without the group dispatched now'),
    (S, "| (allocd & {N{d_tk}});", "| allocd;",
     'scheduler: entries given to a group that is not taken'),
    (C, ": sq_tail + SQW'(st_n) - h <= SQW'(SQN - 2)) && !ser_n;", ": sq_tail - h <= SQW'(SQN - 2)) && !ser_n;",
     'the store queue\'s room without the group dispatched now'),
    # the register file's banks by write port (2026-12-29)
    (C, "if (nx_go) st_q <= st_r;", "st_q <= st_r;", 'steering: the group in DS steered as the one in R2'),
    (C, "s.sl = pl | xx;", "s.sl = pl;", "steering: an x0 uop's register from the loads' bank"),
    (C, "(xx[k] && xx[m] && d.iwr) |", "(xx[k] && xx[m]) |", "steering: the second register though the first x0 uop writes none"),
    (C, "| (lw[k] && lw[m]);", ";", 'steering: two loads given the same register'),
    (R, "f_d[a[1:0]] = c_t[k];", "f_d[a[1:0]] = c_t[0];", 'free list: the first tag freed for all'),
    (R, "a = tail[AW-1:0] + AW'(f_n);", "a = tail[AW-1:0] + AW'(k);", 'free list: a hole where a commit frees nothing of the bank'),
    (R, "c_al[b][k] <= cmt_wr[k] && cmt_new[k][TAGW-1 -: 2] == 2'(b);", "c_al[b][k] <= cmt_wr[k] && cmt_old[k][TAGW-1 -: 2] == 2'(b);", "free list: the committed head moved by the old mapping's bank"),
    (R, "head_n = flush ? chead_n : restore_h;", "head_n = flush ? chead : restore_h;", 'free list: a flush without the commits of the cycle before'),
    (R, "rb_n[b] = rb[b] + RWD'(p < n);", "rb_n[b] = rb[b] + RWD'(2'(b) < n);", 'free list: the row of the RAM not at the head moved'),
    (R, "ds_dst[k][TAGW-1 -: 2] == 2'(b))) h[b]", "1'b1)) h[b]", "checkpoint: every bank's head moved by every uop"),
    (R, "ok    <= !init && PW'(tail - head) >= PW'(3 * POP);", "ok    <= !init;", 'free list: given out though empty'),
    (R, "tk = tk & in_v[k] & ~(one_i && k != 0) &".replace('tk = tk', 'tk      = tk'), "tk      = tk & in_v[k] &", 'a whole group with one register left'),
    (R, "r2_e <= !(|r2_v) && !adv1;", "r2_e <= 1'b1;", 'one uop alone, with another in R2'),
    (R, "assign one_o   = FP ? 1'b0 : !(&b_ok) && (&b_ge1) && r2_e;", "assign one_o   = 1'b0;", 'all registers in one bank: nothing goes on'),
    (E, "nw_tp[w] = (ini && w != NA) ? {1'b0, ini_t} : nw_t[w][5:0];", "nw_tp[w] = nw_t[w][5:0];", 'EXU: one register alone written after a reset'),
    # after Vivado run 30: czero's zero test beside EX's mux
    (E, "op_nz[p] = |opq[2*p + 1];", "op_nz[p] = 1'b0;", "EXU: czero's test without the operand from the register file"),
    (E, "wx_nz[w] = |wx_d[w];", "wx_nz[w] = (w != NW-1) & |wx_d[w];", "EXU: czero's test without the last bypass"),
    (E, "wx_nz[w] = |wx_d[w];", "wx_nz[w] = (w != 0) & |wx_d[w];", "EXU: czero's test without ALU 0's bypass"),
]


BASE = None                                     # the design's restores on BRP


def restores(exe):
    r = subprocess.run([exe, '-exit', 'pass', '-rwait', '8', '-v'] + BRP, capture_output=True, text=True, timeout=900)
    n = sum(int(l.split('restores ')[1].split(',')[0]) for l in r.stdout.splitlines() if 'restores ' in l)
    return r.returncode, n


def run(i, m):
    f, old, new, desc = m[:4]
    perf = len(m) > 4 and m[4] == PERF
    src = open(os.path.join(RTL, f)).read()
    if src.count(old) != 1:
        return i, 'NOT APPLIED', desc
    d = os.path.join(HERE, 'obj/mc%d' % i)
    shutil.rmtree(d, ignore_errors=True)
    shutil.copytree(RTL, os.path.join(d, 'M4'))
    open(os.path.join(d, 'M4', f), 'w').write(src.replace(old, new))
    env = dict(os.environ, M4_RTL=os.path.join(d, 'M4'), OBJ=os.path.join(d, 'obj'))
    # (a second try: Verilator 5.020 sometimes fails beside other builds)
    if subprocess.run([os.path.join(HERE, 'build_core.sh')], env=env, capture_output=True).returncode and \
       subprocess.run([os.path.join(HERE, 'build_core.sh')], env=env, capture_output=True).returncode:
        return i, 'BUILD FAILED', desc
    try:
        rc = 0
        for o in (['-rwait', '8'], ['-rwait', '0', '-preload']):   # misses served late; a warm I$ (the queues full)
            rc |= subprocess.run([os.path.join(d, 'obj/VM4_CORE'), '-exit', 'pass'] + o + PROGS,
                                 capture_output=True, timeout=900).returncode
        if not rc and not perf:                      # another seed, and a program with more lines asked for
            rc = subprocess.run([os.path.join(d, 'obj/VM4_CORE'), '-exit', 'pass', '-seed', '2', '-rwait', '0'] + MEM2,
                                capture_output=True, timeout=900).returncode
            rc |= subprocess.run([os.path.join(d, 'obj/VM4_CORE'), '-exit', 'pass', '-rwait', '8'] + MEM2,
                                 capture_output=True, timeout=900).returncode
            rc |= subprocess.run([os.path.join(d, 'obj/VM4_CORE'), '-exit', 'pass', '-seed', '3', '-rwait', '0'] + MEM2,
                                 capture_output=True, timeout=900).returncode   # (126 after Vivado run 18)
            for sd in range(4, 9):                   # (130 depends on the random initial values: found by 5 or 6
                if rc: break                         # seeds of 8, which ones changes with every change of the RTL)
                rc |= subprocess.run([os.path.join(d, 'obj/VM4_CORE'), '-exit', 'pass', '-seed', str(sd), '-rwait', '0'] + MEM2,
                                     capture_output=True, timeout=900).returncode
        if perf and not rc:
            rc, n = restores(os.path.join(d, 'obj/VM4_CORE'))
            desc += ' (restores %d, the design %d)' % (n, BASE)
            rc |= n > BASE
    except subprocess.TimeoutExpired:
        return i, 'NOT DETECTED', desc + ' (the run did not end)'
    if not rc and not perf and f in UNIT:
        u = UNIT[f]
        g = dict(env, GEN='-GNCK=16') if f == B else env
        r = subprocess.run([os.path.join(HERE, '../M4_UNIT', u[0])] + u[1:], env=g, capture_output=True, text=True, timeout=1800)
        rc = r.returncode or 'PASS' not in r.stdout.split()
        if rc:
            desc += ' [the unit bench]'
    shutil.rmtree(d, ignore_errors=True)
    return i, 'DETECTED' if rc else 'NOT DETECTED', desc


if __name__ == '__main__':
    os.makedirs(os.path.join(HERE, 'results'), exist_ok=True)
    rc, BASE = restores(os.path.join(HERE, 'obj/core/VM4_CORE'))
    if rc:
        sys.exit('the design fails on the br programs')
    run = part.keep(run, __file__, RTL)              # (PART=<file>: goes on after a stop)
    with ThreadPoolExecutor(max_workers=4) as ex:
        res = sorted(ex.map(lambda i: run(i, MUT[i]), [int(x) for x in sys.argv[1:]] or range(len(MUT))))
    lines = ['%2d %-13s %s' % r for r in res]
    det = sum(1 for r in res if r[1] == 'DETECTED')
    lines.append('%d mutations, %d detected' % (len(res), det))
    out = '\n'.join(lines) + '\n'
    if not sys.argv[1:]:
        open(os.path.join(HERE, 'results/mutate_core.txt'), 'w').write(out)
    print(out, end='')
    sys.exit(0 if det == len(res) else 1)
