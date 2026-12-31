#!/usr/bin/env python3
#---------------------------------------------------------------------------
# mutate_cpu.py : bug injection into the memory side (M4_L2, M4_DMISS,
# M4_IMISS, the core's drain; Plan/P1.md S2.2) and S2.3's serial unit (M4_SER,
# the atomics and the walk in M4_DMISS, the uncached accesses, fence.i)
#
#   ./mutate_cpu.py [n ...]   (all, or the numbers given)  -> results/mutate_cpu.txt
#
# As mutate_core.py (one textual change of a copy of RTL/CPU/M4 each), on
# M4_CPU with a 16 KB L2: the `wb`, `at`, `uc` and `fi` programs, some `mem` and `br` ones, the
# memory 0 to 40 cycles late and without any wait. A mutation of M4_L2 or
# M4_DMISS that the programs do not find is tried on its unit bench
# (SIM/M4_UNIT/M4_L2: a reset half way, the lines just used; M4_DMISS: races
# between a store and the eviction of its line, an L2 that answers at once).
# PERF: no value changes; DETECTED when the cycles on the same programs are more
# than the design's by 0.5 % (or the run fails).
# MB (S2.4): the same on cm/mb's programs (cm/mb/run_mb.sh first), from memory 20 cycles away;
# CM the same on CoreMark (cm/run_cm.sh first).
# (a program slower by 0.5 %, not the sum). A mutation may be several changes: tuples.
# Every line of the result is to be read: grep NOT.
# Not here: an uncached load that also sets dm_v (dm_pa stays: a stale line is
# asked for, a little time), F_CE left without waiting (the walk is done again), an invalid way of the L2 not taken first (it costs a little), the
# turn between a load's and a store's line (a guard), M4_IMISS's answer after
# I_GAP whatever the miss (fetch asks again); the next line of the I$ across a
# page (no translation yet: S3); sq_e in M4_SER, and !p_v && !dr_v in
# at_take (S2.4: the committed stores reach M4_DMISS one right behind the other, so !x_v
# alone keeps an atomic behind them; nothing changes with both taken out).
#---------------------------------------------------------------------------
import os, re, shutil, subprocess, sys
import part
from concurrent.futures import ThreadPoolExecutor

HERE = os.path.dirname(os.path.abspath(__file__))
RTL = os.path.normpath(os.path.join(HERE, '../../RTL/CPU/M4'))
PROGS = [os.path.join(HERE, 's1/work/%s-%d.elf' % (k, i)) for k, n in (('wb', 20), ('mem', 5), ('br', 3), ('at', 12), ('uc', 12), ('fi', 12)) for i in range(1, n + 1)]
L, D, I, C = 'M4_L2/M4_L2.sv', 'M4_DMISS/M4_DMISS.sv', 'M4_IMISS/M4_IMISS.sv', 'M4_CORE/M4_CORE.sv'
S, U, P, Q, F, G = 'M4_SER/M4_SER.sv', 'M4_UC/M4_UC.sv', 'M4_LDP/M4_LDP.sv', 'M4_DECODE/M4_DECODE.sv', 'M4_FETCH/M4_FETCH.sv', 'M4_PKG/M4_PKG.sv'
UNIT = {L: 'M4_L2', D: 'M4_DMISS', Q: 'M4_DECODE'}
N = 'M4_TRAIN/M4_TRAIN.sv'
PERF, MB, CM = 'perf', 'mb', 'cm'
MBP = [os.path.join(HERE, 'cm/mb/work/%d.elf' % i) for i in range(1, 7)]
CMP = [os.path.join(HERE, 'cm/work/g14-%s-zbsc.elf' % p) for p in ('o2', 'sflto')]
MUT = [
    # the L2
    (L, "hv[w] <= tq[w][TW+1] && tq[w][TW-1:0] == ct;", "hv[w] <= tq[w][TW-1:0] == ct;", 'L2: a hit on an invalid way'),
    (L, "hv[w] <= tq[w][TW+1] && tq[w][TW-1:0] == ct;", "hv[w] <= tq[w][TW+1] && tq[w][TW-1:1] == ct[TW-1:1];", 'L2: a bit of the tag not compared'),
    (L, "assign vd = !hit && dv[vic];", "assign vd = 1'b0;", 'L2: no victim written out'),
    (L, "assign vd = !hit && dv[vic];", "assign vd = !hit && tq[vic][TW+1];", 'L2: clean victims written out too', PERF),
    (L, "tw = '0; tw_vd = 1'b1; tw_di = !(so[S_FW] && !wr);", "tw = '0; tw_vd = 1'b1; tw_di = 1'b0;", 'L2: a line written stays clean'),
    (L, "tw = '0; tw_vd = 1'b1; tw_di = !(so[S_FW] && !wr);", "tw = '0; tw_vd = 1'b1; tw_di = 1'b1;", 'L2: a fill is dirty', PERF),
    (L, "(so[S_DEC] && !hit && !(eb_v && (!nr || vd)))", "(so[S_DEC] && !hit && !(eb_v && vd))", 'L2: a read from memory beside the write out'),
    (L, "(so[S_DEC] && !hit && !(eb_v && (!nr || vd)))", "(so[S_DEC] && !hit && !(eb_v && !nr))", 'L2: a dirty victim into a full evict buffer'),
    (L, "eb_a <= {vt, cur[6 +: SI]};", "eb_a <= cur;", 'L2: the victim written to the new line\'s address'),
    (L, "S_WAIT: if (go) st_n = vd ? S_COPY : (cv && nr) ? S_VW : S_FW;", "S_WAIT: if (go) st_n = (cv && nr) ? S_VW : S_FW;", 'L2: the victim not copied after a wait'),
    (L, "if (m_bvalid && m_bready) eb_v <= 1'b0;", "if (m_wvalid && m_wready && m_wlast) eb_v <= 1'b0;", 'L2: the evict buffer free before the write\'s answer'),
    (L, "we0[b] <= (f_beat && cnt[1:0] == 2'(b))", "we0[b] <= (f_beat && cnt[1:0] == 2'(b) && cnt != 3'd7)", 'L2: the last word not written'),
    (L, ".d(ps_w[PB][0]), .q(sw[l]));", ".d(ps_w[PB-1][0]), .q(sw[l]));", 'L2: the bank chosen a cycle early'),
    (L, "assign p_n = so[S_INIT] ? '0 : used(pq, way);", "assign p_n = '0;", 'L2: the PLRU bits not kept', PERF),
    (L, "if (so[S_INIT])                     begin tw = '1;", "if (so[S_INIT])                     begin tw = 8'h7f;", 'L2: a way not cleared by the walk'),
    (L, "r_d    <= ps_v[PB+1] ? ps_s[PB+1] : src;", "r_d    <= src;", 'L2: the port of a hit\'s words from the request in hand'),
    # the D$'s miss handler
    (D, "assign ev_go = (d_clr && f_vv && dq[f_way]) || (st == F_CV && !e_on) || (st == F_PD && f_hit && dq[f_way]) || (n_go && n_dty);", "assign ev_go = (st == F_CV && !e_on);", 'D$: no dirty line written out'),
    (D, "assign ev_go = (d_clr && f_vv && dq[f_way]) || (st == F_CV && !e_on) || (st == F_PD && f_hit && dq[f_way]) || (n_go && n_dty);", "assign ev_go = (d_clr && f_vv) || (st == F_CV && !e_on) || (st == F_PD && f_hit) || (n_go && n_vv);", 'D$: clean victims written out too', PERF),
    (D, "dm[(d_clr || c_clr || n_go) ? tw_set : x_pa[6 +: SI]] <= !(d_clr || c_clr || n_go);", "dm[(d_clr || c_clr || n_go) ? tw_set : x_pa[6 +: SI]] <= !c_clr;", 'D$: the dirty bit not cleared', PERF),
    (D, "if ((d_clr || c_clr || n_go) ? tw_way == WI'(w) : (w_go && x_way == WI'(w)))", "if ((d_clr || c_clr || n_go) ? tw_way == WI'(w) : (w_go && x_way == WI'(w) && x_be[0]))", 'D$: a store without its low byte leaves the line clean'),
    (D, "assign pick    = st == F_IDLE && !e_on && !a_lock && !pb_need && (ld_v || x_miss);", "assign pick    = st == F_IDLE && !a_lock && (ld_v || x_miss);", 'D$: the next line before the write out is done'),
    (D, "|| (st == F_TAG && !cw_f);", "|| st == F_TAG;", 'D$: the tag valid in the cycle of the last word\'s write'),
    (D, "assign x_lk    = (x_sel ? !x_uc && !x_end : p_go && !p_uc) && !look && !tw_v && st != F_INIT;", "assign x_lk    = (x_sel ? !x_uc && !x_end : p_go && !p_uc) && !tw_v && st != F_INIT;", 'D$: the store\'s look-up with the line\'s address'),
    (D, "assign x_lk    = (x_sel ? !x_uc && !x_end : p_go && !p_uc) && !look && !tw_v && st != F_INIT;", "assign x_lk    = (x_sel ? !x_uc && !x_end : p_go && !p_uc) && !look && st != F_INIT;", 'D$: the store\'s look-up beside a tag\'s write'),
    (D, "assign x_wr    = x_hit && !x_at && !rr_v;", "assign x_wr    = x_hit && !x_at;", 'D$: a store beside a fill\'s word'),
    (D, "cw_be   <= (rr_v || ph == A_ZERO) ? 8'hff : x_be;", "cw_be   <= 8'hff;", 'D$: a store writes the whole word'),
    (D, "assign tw_valid = st == F_TAG;", "assign tw_valid = 1'b1;", 'D$: the victim\'s way valid during the fill'),
    (D, "nw[st == F_INIT ? ini : f_line[6 +: SI]] <= st == F_INIT ? '0 : f_way + WI'(1);", "nw[st == F_INIT ? ini : f_line[6 +: SI]] <= '0;", 'D$: always way 0 filled', PERF),
    (D, "{f_vt, f_line[6 +: SI]}; e_way", "f_line; e_way", 'D$: the victim written to the new line\'s address'),
    (D, "else if (e_q && e_kq == 3'd7)               wr_v <= 1'b1;", "else if (ev_go)                             wr_v <= 1'b1;", 'D$: the write out before its words are in the buffer'),
    (D, "if (cw_v) for (int b = 0; b < 8; b++) if (cw_be[b]) vm[", "if (cw_v && cw_be == 8'hff) for (int b = 0; b < 8; b++) if (cw_be[b]) vm[", 'D$: the copy of the data without the partial stores'),
    (D, "assign ld_done = st == F_DONE && f_ld;", "assign ld_done = st == F_DONE;", 'D$: a store\'s line answered as the load\'s', PERF),
    (D, "{f_line[6 +: SI], f_k}", "{f_line[6 +: SI], ~f_k}", 'D$: the fill\'s words in reverse'),
    # the I$'s
    (I, "else if (i_r) icf_d <= {r_data, icf_d[127:64]};", "else if (i_r) icf_d <= {icf_d[63:0], r_data};", 'I$: the two words swapped'),
    (I, "icf_addr <= {iv, a[11:6], k[2:1]};", "icf_addr <= {iv, a[11:6], 2'(k[2:1] + 2'd1)};", 'I$: the 16 bytes one place off'),
    (I, "assign rt_d      = {st == I_TAG, a[PAW-1:12]};", "assign rt_d      = {1'b1, a[PAW-1:12]};", 'I$: the way valid during the fill'),
    # the core's drain
    (C, "assign dr_v    = sq_rd != sq_cmt && !dr_hold;", "assign dr_v    = sq_rd != sq_tail && !dr_hold;", 'drain: a store not committed'),
    (C, "assign dr_data = sq_data[sq_rd[SQW-2:0]];", "assign dr_data = sq_data[sq_head[SQW-2:0]];", 'drain: the data of the oldest, not the next'),
    (C, "dr_p    <= dr_done;", "dr_p    <= dr_v && dr_take;", 'drain: the entry freed when taken'),
    # S2.3: the atomics at the D$
    (D, "assign a_go   = x_at && ph == A_LK && x_hit && st == F_IDLE && !e_on;", "assign a_go   = x_at && ph == A_LK && x_hit && !e_on;", 'atomic: beside a line in hand'),
    (D, "assign a_go   = x_at && ph == A_LK && x_hit && st == F_IDLE && !e_on;", "assign a_go   = x_at && ph == A_LK && x_hit && st == F_IDLE;", 'atomic: beside a write out'),
    (D, "assign pick    = st == F_IDLE && !e_on && !a_lock && !pb_need && (ld_v || x_miss);", "assign pick    = st == F_IDLE && !e_on && (ld_v || x_miss);", 'atomic: a line picked meanwhile'),
    (D, "A_RD:   ph <= A_OLD;", "A_RD:   ph <= A_NEW;", 'atomic: the old value not taken'),
    (D, "A_OLD:  ph <= (a_op == AT_LR || a_op == AT_PT) ? A_END : A_NEW;", "A_OLD:  ph <= A_NEW;", 'LR: writes'),
    (D, "!(rs_v && rs_a == a_a)", "!rs_v", 'SC: the address of the reservation not compared'),
    (D, "!(rs_v && rs_a == a_a)", "!(rs_a == a_a)", 'SC: succeeds without a reservation'),
    (D, "assign a_a    = {x_pa, !x_be[0]};", "assign a_a    = {x_pa, 1'b0};", 'SC: the upper word as the lower'),
    (D, "else if (ph == A_END && a_op == AT_SC)  rs_v <= 1'b0;", "else if (ph == A_END && a_op == AT_SC && !a_sc1) rs_v <= 1'b0;", 'SC: a failed one keeps the reservation'),
    (D, "else if (ph == A_END && a_op == AT_SC)  rs_v <= 1'b0;", "else if (ph == A_END && a_op == AT_SC && a_sc1) rs_v <= 1'b0;", 'SC: a done one keeps the reservation'),
    (D, "{63'd0, a_sc1} : a_o;", "{63'd0, !a_sc1} : a_o;", 'SC: 0 and 1 swapped'),
    (D, "{{32{vq[31]}}, vq[31:0]}", "{32'd0, vq[31:0]}", 'AMO: a word not sign-extended'),
    (D, "a_w ? {2{a_n[31:0]}} : a_n;", "a_n;", 'AMO: the upper word not written'),
    (D, "begin a_k <= a_k + 3'd1; if (&a_k) ph <= A_END; end", "begin a_k <= a_k + 3'd1; if (a_k == 3'd6) ph <= A_END; end", 'cbo.zero: 7 words'),
    (D, "ph == A_ZERO ? a_k : x_pa[5:3]", "x_pa[5:3]", 'cbo.zero: one word'),
    (D, "(rr_v || ph == A_ZERO) ? 8'hff : x_be;", "rr_v ? 8'hff : x_be;", 'cbo.zero: a word\'s bytes only'),
    (D, "assign w_go    = x_wr || a_wr;", "assign w_go    = x_wr || (a_wr && ph != A_ZERO);", 'cbo.zero: the line stays clean, not written'),
    (D, "(w_go && x_way == WI'(w))", "(x_wr && x_way == WI'(w))", 'atomic: the line stays clean'),
    (G, "lt = (a[63] != b[63]) ? ((op == AT_MIN || op == AT_MAX) ? a[63] : b[63]) : a[62:0] < b[62:0];", "lt = (a[63] != b[63]) ? a[63] : a[62:0] < b[62:0];", 'AMO: minu / maxu signed'),
    (G, "AT_MIN, AT_MINU: return lt ? a : b;", "AT_MIN, AT_MINU: return lt ? b : a;", 'AMO: min is max'),
    # an uncached store
    (D, "x_uc <= p_go && p_uc;", "x_uc <= 1'b0;", 'device: a store into the D$ too'),
    (D, "assign x_end   = x_wr || (x_uc && us_done) ||", "assign x_end   = x_wr || x_uc ||", 'device: the next store before the answer'),
    (D, "st_done <= x_wr || (x_uc && us_done); end", "st_done <= x_wr || (x_uc && us_v); end", 'device: a store done before the answer'),
    (U, "for (int b = 7; b >= 0; b--) if (us_be[b]) lo = 3'(b);", "for (int b = 0; b < 8; b++) if (us_be[b]) lo = 3'(b);", 'device: a store\'s address its last byte'),
    (U, "u_we    <= !ul_v && (us_v || eb_we);", "u_we    <= us_v && !ul_v && us_be[0];", 'device: a store of upper bytes a read'),
    # the walk of fence.i
    (D, "F_CW:   if (c_any) st_n = F_CV;", "F_CW:   if (1'b0) st_n = F_CV;", 'fence.i: no dirty line written out'),
    (D, "else if (&f_line[6 +: SI]) st_n = F_CE;", "else if (f_line[6 +: SI] == SI'(62)) st_n = F_CE;", 'fence.i: the last set not walked'),
    (D, "cl_done <= st == F_CE && !e_on;", "cl_done <= st == F_CE;", 'fence.i: the last write out not waited for (answer)'),
    (D, "F_CV:   if (!e_on) st_n = F_CS;", "F_CV:   if (!e_on) begin st_n = &f_line[6 +: SI] ? F_CE : F_CS; end", 'fence.i: one dirty way of the last set'),
    (D, "if (tg[w][TW] && dq[w]) begin c_any", "if (dq[w]) begin c_any", 'fence.i: invalid ways written out'),
    (D, "if (st == F_CW) f_vt <= tg[f_way][TW-1:0];", "if (st == F_CW) f_vt <= f_line[PAW-1:12];", 'fence.i: written out to a wrong address'),
    (D, "st_n == F_CS || st_n == F_CW || ns_n == N_LOOK", "st_n == F_CS || ns_n == N_LOOK", 'fence.i: the tags of another line in F_CW'),
    # fence.i in the I$
    (I, "assign rt_all    = st == I_INV;", "assign rt_all    = 1'b0;", 'fence.i: one way of the I$ only'),
    (I, "if (&vi) st <= I_IDLE; end", "if (vi == (6+IXB)'(-2)) st <= I_IDLE; end", 'fence.i: the last set of the I$ stays'),
    (I, "assign rt_idx    = st == I_INV ? vi : {iv, a[11:6]};", "assign rt_idx    = {iv, a[11:6]};", 'fence.i: one set of the I$ only'),
    (F, "(rt_all || rt_way == 2'(w))", "(rt_way == 2'(w))", 'fence.i: the I$ without rt_all'),
    # the serial unit
    (S, "go   = st == S_HEAD && hq && sq_e", "go   = st == S_HEAD && sq_e", 'serial: not at the head'),
    (S, "hq   <= head_v && head_rob == s_rob &&", "hq   <= head_v &&", 'serial: whatever is at the head'),
    (S, "if (kv || kf) begin st <= S_IDLE;", "if (kf) begin st <= S_IDLE;", 'serial: a restore does not kill it'),
    (S, "if (iv_done) begin iv_v <= 1'b0; st <= S_FI; end", "if (iv_done) begin iv_v <= 1'b0; st <= S_IN; end", 'fence.i: what was fetched behind it stays'),
    (S, "if (cl_done) begin cl_v <= 1'b0; iv_v <= 1'b1; st <= S_IV; end", "if (cl_done) begin cl_v <= 1'b0; st <= S_FI; end", 'fence.i: the I$ not emptied'),
    (S, "cl_v <= s_fi;", "cl_v <= 1'b0; if (s_fi) begin iv_v <= 1'b1; st <= S_IV; end", 'fence.i: the D$ not written back'),
    (C, "assign ser_n   = (ds_take && ds_ser) || (ser_b && !ser_d && !restore && !flush);", "assign ser_n   = 1'b0;", 'serial: the dispatch goes on'),
    (C, "assign ser_n   = (ds_take && ds_ser) || (ser_b && !ser_d && !restore && !flush);", "assign ser_n   = (ds_take && ds_ser) || (ser_b && !ser_d && !flush);", 'serial: the dispatch blocked after a restore'),
    (C, "sq_e    <= h == c;", "sq_e    <= h == sq_cmt;", 'serial: the stores committed in this cycle not seen'),
    (Q, "w_rare = w_rare | {w_rare[6:0], rlast};", "w_rare = w_rare | {w_rare[6:0], 1'b0};", 'decode: a uop beside a rare one of the block before'),
    (Q, "w_rare = w_rare | {w_rare[6:0], rlast};", "w_rare = w_rare | {7'd0, rlast};", 'decode: a uop beside a rare one'),
    # the uncached loads
    (S, "(!u_v || (u_rob - head_rob) < (u_r - head_rob));", "!u_v;", 'device: an older load does not take the place'),
    (S, "assign u_kl  = kf || (kv && (u_r - kr - RW'(1)) < knb);", "assign u_kl  = kf;", 'device: a load of a wrong path stays'),
    (S, "uhq   <= u_v && !u_bsy && head_v && head_rob == u_r && !u_kl;", "uhq   <= u_v && !u_bsy && !u_kl;", 'device: a load not at the head'),
    (S, "u_go  = uhq && sq_e && !u_bsy", "u_go  = uhq && !u_bsy", 'device: a load before the stores before it'),
    (S, "u_rel <= u_al || u_end;", "u_rel <= u_al;", 'device: no release for the loads not kept'),
    (S, "assign in_l = u_rdy && l1_v && l1_rob == u_r;", "assign in_l = u_rdy && l1_v;", 'device: the value to another load'),
    (S, "assign u_end = lo_v && u_rdy && lo_rob == u_r;", "assign u_end = lo_v && u_rdy;", 'device: freed by another load'),
    (S, "{{56{u_sg & s[7]}},  s[7:0]}", "{56'd0, s[7:0]}", 'device: lb as lbu'),
    (S, "s = u_w >> {ul_pa[2:0], 3'b000};", "s = u_w >> {ul_pa[2], 5'b00000};", 'device: a byte of the wrong place'),
    (C, "o_miss && o_uc), .u_rob", "o_miss), .u_rob", 'device: every missing load taken for one'),
    (P, "b_tgv <= tgv & ~{WAYS{in_v | in_l}};", "b_tgv <= tgv;", 'load pipe: a hit beside the value from outside'),
    # S2.4: the line beside another's fill, a store a cycle, the L2's words 4 cycles apart, the I$'s next line
    (D, "assign n_dty   = n_vv && dq[n_way];", "assign n_dty   = 1'b0;", 'next line: its dirty victim lost'),
    (D, "{n_vt, n_line[6 +: SI]}", "{f_vt, n_line[6 +: SI]}", 'next line: the victim written to another address'),
    (D, "&& n_line[6 +: SI] != f_line[6 +: SI] && !n_wt;", "&& !n_wt;", 'next line: of the same set as the fill'),
    (D, "&& n_line[6 +: SI] != f_line[6 +: SI] && !n_wt;", "&& n_line[6 +: SI] != f_line[6 +: SI];", 'next line: its victim beside another write out'),
    (D, "ns == N_DEC && st == F_RUN && !n_hit &&", "ns == N_DEC && st == F_RUN &&", 'next line: fetched though it is there'),
    (D, "F_DONE: st_n = ns == N_NONE ? F_IDLE : ns == N_ASK ? F_RUN : F_NW;", "F_DONE: st_n = F_IDLE;", 'next line: forgotten'),
    (D, "assign n_pick  = st == F_RUN && !pb_need && !f_z && !rd_v && ns == N_NONE && (ld_v || x_nm);", "assign n_pick  = 1'b0;", 'next line: never beside a fill', MB),
    (D, "assign x_nm    = x_miss && x_pa[PAW-1:6] != f_line && !(x_at && a_op == AT_ZERO);", "assign x_nm    = x_miss && !(x_at && a_op == AT_ZERO);", 'next line: the line being filled, for a store', MB),
    (D, "f_ld <= n_ld; f_way <= n_way;", "f_ld <= n_ld;", 'next line: into the way of the one before'),
    (D, "(x_v && !x_end && !(x_sel && !look && !tw_v && !x_at)) ||", "(x_v && !x_end) ||", 'store: the next not looked up beside a write', MB),
    (D, "assign p_go    = p_v && (!x_v || x_end);", "assign p_go    = p_v;", 'store: the next over the one in hand'),
    (D, "if (p_go)         begin x_pa <= p_pa;  x_be <= p_be;", "if (p_go)         begin x_pa <= p_pa;  x_be <= dr_be;", 'store: another one\'s bytes'),
    (D, "assign ld_soon = st == F_RUN && r_v && f_ld && f_k == 3'd6;", "assign ld_soon = 1'b0;", 'fill: no early release', MB),
    (D, "assign ld_soon = st == F_RUN && r_v && f_ld && f_k == 3'd6;", "assign ld_soon = st == F_RUN && r_v && f_ld && f_k == 3'd1;", 'fill: the early release too early', MB),
    (L, "(cnt != '0 || pe);", "1'b1;", 'L2: a line from memory right behind another\'s words'),
    (I, "assign b_hit = b_v && ma == b_line && !dbg;", "assign b_hit = 1'b0;", 'I$: the next line never used', MB),
    (I, "assign b_hit = b_v && ma == b_line && !dbg;", "assign b_hit = b_v && ma[PAW-1:7] == b_line[PAW-1:7] && !dbg;", 'I$: the buffer\'s line for its neighbour'),
    (I, "assign b_wr  = st == I_BUF && (mk || b_n[3:1] > {1'b0, k[2:1]});", "assign b_wr  = st == I_BUF;", 'I$: the buffer\'s words before they are there'),
    (I, "if (rlast) begin o_0 <= o_n[1] ? o_1 : b_go; o_1 <= b_go; end", "if (rlast) begin o_0 <= b_go; o_1 <= b_go; end", 'I$: the second request\'s owner forgotten'),
    (I, "if ((b_wr && !mk && (&k[2:1])) || st == I_INV) b_v <= 1'b0;", "if (b_wr && !mk && (&k[2:1])) b_v <= 1'b0;", 'fence.i: the buffer keeps its line'),
    # the core's side of it: the misses' ring and its stream, measured on mb
    (C, "(pf_st && !(&mr_pa[11:6])) ? 2'd2 : 2'd0;", "2'd0;", 'stream: no prefetch', MB),
    (C, "dm_v <= (ml_n + (MQW+1)'(mr_go) - (MQW+1)'(dm_take)) != '0;", "dm_v <= (ml_n + (MQW+1)'(mr_go) - (MQW+1)'(dm_take)) != '0 && mlv == '0;", 'misses: a line at a time', MB),
    # of the core, found only on M4_CPU with CoreMark or mb
    (N, "wd[j][3*q +: 3] = tk[q] ? (k == 3'd7 ? k : k + 3'd1) : (k == 3'd0 ? k : k - 3'd1);", 'wd[j][3*q +: 3] = k;', 'training: a tagged counter not moved', CM),
    (C, 'rl_q[2] <= rl_q[1] || (swk && sw_2);', 'rl_q[2] <= rl_q[1];', 'split store: no release when its data comes', CM),
    (C, 'ml_w <= (mr_v && mr_f) || (ml_w && !dm_done);', "ml_w <= 1'b0;", 'misses: one turned away by a full ring never released', MB),
    # after Vivado run 17
    (D, "|| (p_go && (x_sel || look || tw_v));", "|| p_go;", 'store: the next one looked up a second time', MB),
    (D, "&& !(x_sel && !look && !tw_v && !x_at)) ||", "&& !(x_sel && !look && !tw_v)) ||", 'an atomic: its line not looked up all the time'),
    # after Vivado run 18
    (D, "x_sel_w <= {WAYS{x_sel_n}};", "x_sel_w <= {WAYS{x_sel}};", "the tags' copy of x_sel a cycle late", MB),
    (D, "look_w <= {WAYS{look_n}};", "look_w <= {WAYS{look}};", "the tags' copy of look a cycle late"),
    # after Vivado run 20
    (L, "always_ff @(posedge clk) begin q1 <= dm[ra]; bq[2*h + l/4][16*(l % 4) +: 16] <= q1; end",
     "always_ff @(posedge clk) begin q1 <= dm[ra]; bq[2*h + l/4][16*((l ^ 1) % 4) +: 16] <= q1; end",
     'L2: a slice\'s data read into another slice'),
    (L, "if (we && be[1]) dm[ra][15:8]",
     "if (we && be[1] && l % 4 != 3) dm[ra][15:8]",
     'L2: the top slice never written'),
    (L, "assign c = {a0,", "assign c = {a0 & ~AW'(l == 7),", "L2: a lane's address without its low bit"),
    (L, "{16{~sv & sw}}", "{16{1'b0}}", "L2: the D$'s words not taken"),
    (L, "if (so[S_INIT]) cur[6 +: SI] <= ini;", "", 'L2: the walk clears one set only'),
    # P1 8.30: cbo.zero's line not read, the larger I$, fences without a device
    (D, "assign z_v  = st == F_RUN && f_z && !(e_on && !e_k[3] && e_k[2:0] <= f_k);", "assign z_v  = st == F_RUN && f_z;", 'cbo.zero: zeros over the victim not read yet'),
    (D, "a_k <= x_zf ? 3'd7 : 3'd0;", "a_k <= 3'd7;", 'cbo.zero: one word of a line that is there'),
    (D, "if (at_take)              x_zf <= 1'b0;", "if (1'b0)                 x_zf <= 1'b0;", 'cbo.zero: the one after a line of zeros too short'),
    (D, "if ((d_clr && !f_z) || n_go) rd_v <= 1'b1;", "if (d_clr || n_go) rd_v <= 1'b1;", 'cbo.zero: its line read all the same'),
    (D, "&& !(x_at && a_op == AT_ZERO);", ";", 'cbo.zero: its line read beside another fill'),
    (D, "assign n_pick  = st == F_RUN && !pb_need && !f_z && !rd_v", "assign n_pick  = st == F_RUN && !pb_need && !rd_v", 'cbo.zero: another line asked for beside it'),
    (D, "cw_data <= z_v ? 64'd0 : r_v ? r_data", "cw_data <= rr_v ? r_data", 'cbo.zero: what the L2 last gave'),
    (D, "f_z <= pick && !pick_ld && x_at && a_op == AT_ZERO;", "f_z <= pick && !pick_ld && x_at;", 'atomic: its line zeroed'),
    (D, "f_z <= pick && !pick_ld && x_at && a_op == AT_ZERO;", "f_z <= pick && x_at && a_op == AT_ZERO;", 'cbo.zero: a load\'s line zeroed beside it'),
    (I, "iv <= miss_pc[11+IXB:12];", "iv <= IXB'(miss_pc[12]);", 'I$: filled into another set (two bits of the index)'),
    (Q, "assign fe = fe0 && (|{xi[27:26], xi[23:22]});", "assign fe = fe0 && (|xi[27:26]);", 'fence: a device after it not seen'),
    (Q, "assign fe = fe0 && (|{xi[27:26], xi[23:22]});", "assign fe = fe0;", 'fence: one of memory alone waits too'),
]


def mb(exe, cm=False):
    r = subprocess.run([exe] + (['-mwait', '0', '-max', '100000000', '-hang', '20000'] + CMP if cm else ['-exit', 'pass', '-mwait', '20', '-max', '10000000'] + MBP), capture_output=True, text=True, timeout=900)
    return r.returncode, [int(x) for x in re.findall(r'(\d+) cycles', r.stdout)]


def cycles(exe, perf=False):
    # (-max: the design's longest program takes 132k cycles; a mutant that goes round in its trap handler
    # would run to 4M in each program and into the timeout)
    rc, n = 0, 0
    for o in (['-mwait', '40'], ['-mwait', '0']):
        r = subprocess.run([exe, '-exit', 'pass', '-max', '400000'] + o + PROGS, capture_output=True, text=True, timeout=900)
        rc |= r.returncode
        n += sum(int(x) for x in re.findall(r'(\d+) cycles', r.stdout))
    return rc, n


def run(i, m):
    f, old, new, desc = m[:4]
    perf = len(m) > 4
    sub = list(zip(f, old, new)) if isinstance(f, tuple) else [(f, old, new)]
    f = sub[-1][0]
    if any(open(os.path.join(RTL, a)).read().count(b) != 1 for a, b, c in sub):
        return i, 'NOT APPLIED', desc
    d = os.path.join(HERE, 'obj/mp%d' % i)
    shutil.rmtree(d, ignore_errors=True)
    shutil.copytree(RTL, os.path.join(d, 'M4'))
    for a, b, c in sub:
        src = open(os.path.join(d, 'M4', a)).read()
        open(os.path.join(d, 'M4', a), 'w').write(src.replace(b, c))
    env = dict(os.environ, M4_RTL=os.path.join(d, 'M4'), OBJ=os.path.join(d, 'obj'), L2='16384')
    b = [os.path.join(HERE, 'build_core.sh'), 'cpu']
    if subprocess.run(b, env=env, capture_output=True).returncode and subprocess.run(b, env=env, capture_output=True).returncode:
        return i, 'BUILD FAILED', desc
    try:
        rc, n = cycles(os.path.join(d, 'obj/VM4_CPU'))
    except subprocess.TimeoutExpired:
        return i, 'NOT DETECTED', desc + ' (the run did not end)'
    if perf and not rc:
        desc += ' (cycles %d, the design %d)' % (n, BASE)
        rc = n > BASE * 1.005
        if not rc and m[4] in (MB, CM):
            rc, n = mb(os.path.join(d, 'obj/VM4_CPU'), m[4] == CM)
            desc += ' (%s: cycles %s, the design %s)' % (m[4], n, MBASE[m[4]])
            rc |= any(a > b * 1.005 for a, b in zip(n, MBASE[m[4]]))
    if not rc and f in UNIT:
        rc = subprocess.run([os.path.join(HERE, '../M4_UNIT', UNIT[f], 'run.sh')], env=env, capture_output=True, timeout=900).returncode
        if rc:
            desc += ' [the unit bench]'
    shutil.rmtree(d, ignore_errors=True)
    return i, 'DETECTED' if rc else 'NOT DETECTED', desc


if __name__ == '__main__':
    os.makedirs(os.path.join(HERE, 'results'), exist_ok=True)
    rc, BASE = cycles(os.path.join(HERE, 'obj/cpu16/VM4_CPU'))
    if rc:
        sys.exit('the design fails (./run_cpu.sh first)')
    MBASE = {}
    for k in (MB, CM):
        rc, MBASE[k] = mb(os.path.join(HERE, 'obj/cpu16/VM4_CPU'), k == CM)
        if rc:
            sys.exit('the design fails on ' + k)
    sel = [int(x) for x in sys.argv[1:]] or range(len(MUT))
    run = part.keep(run, __file__, RTL)              # (PART=<file>: goes on after a stop)
    with ThreadPoolExecutor(max_workers=4) as ex:
        res = sorted(ex.map(lambda i: run(i, MUT[i]), sel))
    lines = ['%2d %-13s %s' % r for r in res]
    det = sum(1 for r in res if r[1] == 'DETECTED')
    lines.append('%d mutations, %d detected' % (len(res), det))
    out = '\n'.join(lines) + '\n'
    if not sys.argv[1:]:
        open(os.path.join(HERE, 'results/mutate_cpu.txt'), 'w').write(out)
    print(out, end='')
    sys.exit(0 if det == len(res) else 1)
