#!/usr/bin/env python3
#---------------------------------------------------------------------------
# mutate_vls.py : bug injection into the vector loads and stores (P2 V2; Plan/P2.md 8.4): M4_VAG, M4_VLSU, what is new
# for them in M4_VFE, M4_CORE, M4_LDP, M4_DMISS and M4_L2
#
#   ./mutate_vls.py [n ...]     -> ../results/mutate_vls.txt      PART=<file>: goes on where it was stopped (part.py)
#
# As mutate_vec.py, with a 16 KB L2 and the kinds vm and vp of gen_v.py (loads and stores, bare and under Sv39) and dir's.
# M4_L2's and M4_DMISS's that the programs do not find: their unit benches. The sequencer's: SIM/M4_UNIT/M4_VU.
# Not in the list, since nothing the program can see changes: M4_VAG's c_v kept for a dropped instruction (its ROB entry is not used
# again so soon); M4_VFE's vl of vl8r (a simulator has the bits anyway, a synthesizer might not); M4_LDP's ~b_cf in o_late
# (M4_CORE's o_cfq blocks the data) and in o_miss (a line fetched early: the load goes again, the vector store takes the line away).
#---------------------------------------------------------------------------
import os, sys, subprocess
from concurrent.futures import ThreadPoolExecutor
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path[:0] = [HERE, os.path.join(HERE, '..')]
import part, mutate_vec as mv
RTL = mv.RTL
G, U, V, C, P, D, L = ['M4/M4_%s/M4_%s.sv' % (x, x) for x in ('VAG', 'VLSU', 'VFE', 'CORE', 'LDP', 'DMISS', 'L2')]
MUT = [
    # M4_VAG: the addresses, the exceptions
    (G, "assign i_x   = t_ma || (|i_f);", "assign i_x   = |i_f;", 'a masked access: misaligned not seen'),
    (G, "t_ma ? (t.st ? 5'd6 : 5'd4)", "t_ma ? 5'd4", 'the cause of a misaligned store'),
    (G, "fl = s == T_S3 ? fq :", "fl =", "a masked access: the first page's cause for the second's"),
    (G, "{eq[12] ? t_p1 : t_a[63:12], eq[11:0]}", "{t_a[63:12], eq[11:0]}", "a masked access: the address of a fault in the second page"),
    (G, "(t_ma || (|flt0)) ? t_a : {t_p1, 12'd0};", "t_a;", 'the address of a fault in the second page'),
    (G, "> 13'hfff;", "> 13'h1000;", 'one byte in the second page not seen'),
    (G, "xq <= m_b && i_x;", "xq <= i_x;", 'an element masked out faults'),
    (G, "assign m_i   = i[VW-1:0];", "assign m_i   = i[VW-1:0] + VW'(1);", "the next element's mask bit"),
    (G, "if (s == T_S2 && !hold) begin", "if (s == T_S2) begin", 'an element skipped when a restore holds the look at the mask'),
    (G, "else if (tlb_fl) ev <= '0;", "", 'the 4 entries not cleared'),
    (G, "tlb_chk(l_pm, 1'b0, t.st,", "tlb_chk(l_pm, 1'b0, 1'b0,", 'a store to a page that may only be read'),
    (G, "if (uncached(l_pp[39:31])) l_ft = l_ft == 2'b00 ? 2'b10 : l_ft;", "", 'devices not refused'),
    (G, "if (|l_nc) l_ft = l_nc;", "", 'an address that is none'),
    (G, "if (s == T_W)  i <= {1'b0, t.vst};", "if (s == T_W)  i <= '0;", 'the elements before vstart looked at'),
    (G, "else if (t_cr)  n_vl  <= {1'b0, t.vst} + c0;", "", 'the second page left out, vl as it was'),
    (G, "n_vst <= t.vst + VW'(c0);", "n_vst <= t.vst;", 'the first page left out, vstart as it was'),
    (G, "if (gone(t.e, ip, tail)) begin t_v", "if (1'b0) begin t_v", 'one that was dropped goes on'),
    (G, "if (alone && ip == t.e) s <= T_S1;", "if (ip == t.e) s <= T_S1;", 'the mask read before v0 is written'),
    (G, "else            a_rem = 8'(12'hfff - t_a[11:0]);", "", 'the page left out read all the same'),
    (G, "begin a_p0 = pp1; a_off = 12'd0;", "begin a_off = 12'd0;", 'the first page for the second'),
    (G, "none: {1'b0, in_vst} >= in_vl}", "none: 1'b0}", 'vl 0'),
    (G, "g1_s <= VW'(in_vst << in_sew);", "g1_s <= '0;", "vstart's bytes not in the address"),
    (G, "if (n_clr || (kq && gone(n_e, ip, tail))) n_v <= 1'b0;", "if (kq && gone(n_e, ip, tail)) n_v <= 1'b0;", "the next one's vl too"),
    # M4_VLSU: the table, the order with the scalars and among the vector ones
    (U, "kf ? kf_mt : kv ? ckm[kck] :", "kf ? kf_mt :", 'a restore drops nothing from the table'),
    (U, "ckm[d_ckid] <= mt + mp_t'(d_v && d_cko);", "ckm[d_ckid] <= mt;", "a checkpoint without the older one of its group"),
    (U, "? mt : ma_n; end", "? ma_n : ma_n; end", 'the addresses known past the tail after a restore'),
    (U, "dr_hold <= mh != mt && sqt[mh[MI-1:0]] == sq_rd + SQW'(sq_tk);", "dr_hold <= 1'b0;", 'a younger scalar store written first'),
    (U, "(!kn[i] || 6'(x_ln - ln0[i]) <= 6'(nl[i]))", "(kn[i] && 6'(x_ln - ln0[i]) <= 6'(nl[i]))", 'a scalar load passes a store whose address is not known'),
    (U, "6'(x_ln - ln0[i]) <= 6'(nl[i])", "6'(x_ln - ln0[i]) <= 6'd0", "a scalar load against a store's first line only"),
    (U, "&& st[i] && older(i, x_mt, mh);", "&& st[i];", 'a scalar load waits for younger stores too'),
    (U, "assign rel = rel_q || rel_r;", "assign rel = 1'b0;", 'the scalar loads that wait not told'),
    (U, "assign rdy  = g == 0 || (", "assign rdy  = 1'b1 || (", 'a store overtakes an older vector load'),
    (U, " && !(g_v[0] && mp_t'(gp[0] - mh) < mp_t'(pt[1] - mh)))", ")", "a store beside the older load's last lines"),
    (U, "8'(co[11:4] - off[i][11:4]) <= 8'(nc[i])", "8'(co[11:4] - off[i][11:4]) < 8'(nc[i])", "a load passes a store's last 16 bytes"),
    (U, "8'(off[i][11:4] - co[11:4]) <= 8'(g_n[g] - 3'd1)", "1'b0", 'a load passes a store that begins inside its line'),
    (U, "&& sqt[pi] == sq_head && rdy", "&& rdy", 'an older scalar store not waited for'),
    (U, "g == 1 && vm && co[5:4]", "g == 1 && co[5:4]", 'a masked store of a line: memory not read'),
    (U, "(&cl[5:4] && lf));", "(&cl[5:4]));", "a store that ends inside a line's last 16 bytes: memory not read"),
    (U, "(!f || ff) &&", "", "a store that begins inside a line's first 16 bytes: memory not read"),
    (U, "{co[12] ? q1 : q0, co[11:6]}", "{q0, co[11:6]}", 'the second page'),
    (U, "assign d_ok = !w_any || w_ne;", "assign d_ok = 1'b1;", 'the D$ reads a line before the store is in the L2'),
    (U, "!oh && lq_c >= 6'(g_n[g])", "!oh", 'LQ: more than it holds'),
    (U, ": sq_c >= 5'(g_n[g]));", ": 1'b1);", 'a store asks before its data are there'),
    (U, "|| (rq_fin && rq_i == MI'(i))) fin[i]", ") fin[i]", 'one with elements never finished'),
    (U, "(r_v && r_none && ma[MI-1:0] == MI'(i)) ||", "", 'one without elements never finished'),
    # ... the turning
    (U, "dn.fk = a[8:4] == {1'b0, i_f[7:4]} && i_r != 4'd0;", "dn.fk = 1'b0;", "a load's first piece holds no byte of a beat before"),
    (U, "dn.fl = z[8:4] == {1'b0, i_l[7:4]} && i_r != 4'd0;", "dn.fl = 1'b0;", "a load's last beat without its own piece"),
    (U, "< 5'd16 - {1'b0, l2_r}", "<= 5'd16 - {1'b0, l2_r}", 'a byte of the piece before'),
    (U, "s1_k <= ib.f && ib.fe && !i_fl;", "s1_k <= 1'b0;", "a store's first beat ends in its first piece"),
    (U, "s3_be[p] && !s2_f;", "s3_be[p];", 'bytes of the store before'),
    (U, "s2_be[p] && !s2_l :", "s2_be[p] :", "a store's last beat written twice"),
    (U, "sb_rdy <= 5'(it - ih) <= 5'd9;", "sb_rdy <= 5'(it - ih) <= 5'd15;", 'the stores\' beats: more than there is room for'),
    (U, "i_pop = s_go && (i_fl || !(ib.l && ib.fl));", "i_pop = s_go;", "a store's last bytes in one more piece"),
    # M4_VFE
    (V, "el >= -5'sd3 && el <= 5'sd3", "1'b1", 'EMUL out of range'),
    (V, "(mask || el <= 0) ? 3'd0 :", "mask ? 3'd0 :", 'EMUL under 1: registers aligned'),
    (V, "(VW+1)'((v_s.vl + 9'd7) >> 3)", "(VW+1)'(v_s.vl >> 3)", 'vlm, vsm: the last bits'),
    (V, "(vm || r0.st || vd != 5'd0);", "1'b1;", 'a masked load into v0'),
    (V, "(!r0.st || f3 == 3'd0)", "1'b1", 'vs1r with elements of 2 bytes'),
    (V, "(!ok || !(r_cfg || b.xs || b.mem));", "(!ok || !(r_cfg || b.xs));", 'a load completed before its address is looked at'),
    (V, "&& (!r0.m || g_rdy);", ";", 'M4_VAG not asked'),
    (V, "if (h.mem && n_v) o.vl <= n_vl;", "", "the sequencer with vl as it was"),
    (V, "!h.mem ? '0 : n_v ? n_vst : vst;", "!h.mem ? '0 : vst;", 'the sequencer with vstart as it was'),
    (V, "!h.mem ? '0 : n_v ? n_vst : vst;", "'0;", "a load's vstart"),
    (V, ".kf_mt(cp != tail ? mt_m[cp[EW-1:0]] : mt)", ".kf_mt(mt)", 'a flush drops nothing from the table'),
    (V, "&& {1'b0, o_vst} < o.vl)", ")", 'a load without elements waits for data'),
    (V, "v_z <= pop && (h.cfg || h.mem);", "v_z <= pop && h.cfg;", 'vstart not 0 after a load'),
    # the core and M4_LDP: the scalar loads that wait
    (C, "o2_ok && !o_ucq && !o_cfq;", "o2_ok && !o_ucq;", "a store's data forwarded past a younger vector store"),
    (P, "& ~b_fany &  hit & ~(b_cf & ~b_in);", "& ~b_fany &  hit;", 'a hit in the D$ before the vector store'),
    (C, "sq_rd != sq_cmt && !dr_hold;", "sq_rd != sq_cmt;", 'the store queue does not wait'),
    # M4_DMISS: the vector unit's lines
    (D, "(q1_st || dq2[w]);", "1'b0;", 'no line found in the D$'),
    (D, "(q1_st || dq2[w]);", "q1_st;", 'a read past a dirty line of the D$'),
    (D, "|| (st == F_PD && f_hit && q2_st)", "", 'a line written by the vector unit stays in the D$'),
    (D, "|| (st == F_PD && f_hit && dq[f_way])", "", 'a dirty line not written out for the vector unit'),
    (D, "assign q2_b    = (st != F_IDLE && f_line == q2_line) || (ns != N_NONE && n_line == q2_line) || (e_on && e_line == q2_line);", "assign q2_b    = 1'b0;", 'a line that is being filled or written out'),
    (D, "(e_on && e_line == q2_line);", "1'b0;", 'a line that is being written out'),
    (D, "assign pb_f    = st == F_PW && !e_on;", "assign pb_f    = st == F_PW;", 'done before the L2 has the dirty line'),
    # M4_L2: the vector unit's port
    (L, "wbe[b] <= st == S_VW ? v_wbe[8 * (b % 2) +: 8] : 8'hff;", "wbe[b] <= 8'hff;", 'L2: the bytes enabled'),
    (L, "assign nr    = wr || (cv && vw && full);", "assign nr    = wr || (cv && vw);", 'L2: a miss of part of a line: memory not read'),
    (L, "nx == 2'd2 && hit && !(|req[2:0]);", "nx == 2'd2 && !(|req[2:0]);", 'L2: the successor hits always'),
    (L, "|| (st == S_VW && vf)) tw[way] = 1'b1;", ") tw[way] = 1'b1;", 'L2: a line the vector unit writes stays clean'),
    (L, "v_v && !(vf && vn);", "v_v;", 'L2: the successor looked up before a miss has its tag'),
    (L, "rv_d <= ps_w[2][1] ? bq[3:2] : bq[1:0];", "rv_d <= bq[1:0];", 'L2: the upper half of the words'),
    (L, "if (nx_t) cur <= v_line;", "", "L2: the successor's line"),
]
mv.ENV, mv.TAG = {'L2': '16384', 'KIND': 'mp'}, 'ml'
UNIT = {D: 'M4_DMISS', L: 'M4_L2'}

run = part.keep(lambda i, m: mv.run_(i, m, UNIT.get(m[0])), os.path.abspath(__file__), RTL)

if __name__ == '__main__':
    subprocess.run([os.path.join(HERE, 'build.sh'), os.environ.get('NP', '40')], check=True, capture_output=True)
    sel = [int(x) for x in sys.argv[1:]] or range(len(MUT))
    with ThreadPoolExecutor(max_workers=4) as ex:
        res = []
        for r in ex.map(lambda i: run(i, MUT[i]), sel): res.append(r); print('%2d %-13s %s' % tuple(r), flush=True)
    det = sum(1 for r in res if r[1] == 'DETECTED')
    out = '\n'.join(['%2d %-13s %s' % tuple(r) for r in res] + ['%d mutations, %d detected' % (len(res), det)]) + '\n'
    if not sys.argv[1:]: open(os.path.join(HERE, '../results/mutate_vls.txt'), 'w').write(out)
    print(out.split('\n')[-2])
    sys.exit(0 if det == len(res) else 1)
