#!/usr/bin/env python3
#---------------------------------------------------------------------------
# mutate_els.py : bug injection into the vector loads and stores by elements and vle<w>ff.v (P2 V4; Plan/P2.md 8.8):
# M4_VELS, what is for it in M4_VLSU, M4_VSEQ, M4_VAG, M4_VFE, M4_SER, M4_DECODE, M4_CORE
#
#   ./mutate_els.py [n ...]     -> ../results/mutate_els.txt      PART=<file>: goes on where it was stopped (part.py)
#
# As mutate_vls.py, with the kinds ve, vf and vl of gen_v.py and dir's.
# Not in the list, since nothing changes: EMUL under 1/8 (no legal vtype has it), M4_VELS's look at sb_rdy and its limit in
# M4_VLSU (a store's pieces fill PQ first), M4_DECODE's v_ill for it past decoder 0 (it is rare: alone).
#---------------------------------------------------------------------------
import os, sys, subprocess
from concurrent.futures import ThreadPoolExecutor
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path[:0] = [HERE, os.path.join(HERE, '..')]
import part, mutate_vec as mv
RTL = mv.RTL
E, G, U, Q, V, S, D, C = ['M4/M4_%s/M4_%s.sv' % (x, x) for x in ('VELS', 'VAG', 'VLSU', 'VSEQ', 'VFE', 'SER', 'DECODE', 'CORE')]
MUT = [
    # M4_VELS: legality
    (E, "last <= VW'(vl - 1'b1);", "last <= VW'(vl);", 'an element past vl'),
    (E, "el >= -5'sd3 && el <= 5'sd3 &&", "el >= -5'sd3 &&", 'EMUL over 8'),
    (E, "!nr_x && ", "", 'more than 8 registers'),
    (E, "ve <= 6'd32 && ", "", 'registers past v31'),
    (E, "(vd[2:0] & md) == 3'd0 && ", "", 'vd not aligned'),
    (E, "(!idx || (vs2[2:0] & mi) == 3'd0) &&", "", 'the indices not aligned'),
    (E, "((vm || vd != 5'd0) && ", "(", 'v0 loaded under a mask'),
    (E, "(!idx || !ov || sp)", "1'b1", 'the indices in what is loaded'),
    (E, "sp = nf == 3'd0 && (", "sp = (", '... of a segment'),
    (E, "(iz > sz && vd == vs2)", "(iz > sz)", '... indices wider than the data'),
    (E, "(iz < sz && el >= 0 && vd", "(iz < sz && vd", '... indices of less than a register'),
    (E, "vd < vs2 && ie == ve)", "vd < vs2)", '... indices not at the end'),
    (E, "ok   <= !vill && ", "ok   <= ", 'vill'),
    # ... the elements
    (E, "lv1 <= i0 >= vst;", "lv1 <= 1'b1;", 'the elements before vstart done again'),
    (E, "assign m_i = adv ? i0 : i1;", "assign m_i = i0;", "another element's mask bit after a stop"),
    (E, "if (fr2) a2_q <= m_b;", "a2_q <= m_b;", 'the mask bit not kept'),
    (E, "sz   <= idx ? vsew : iz;", "sz   <= iz;", "indexed: data of the indices' width"),
    (E, "step <= sd ? y :", "step <= sd ? {32'd0, y[31:0]} :", 'a negative stride'),
    (E, "64'(7'({4'd0, nf} + 7'd1) << sz);", "64'(7'd1 << sz);", "a segment's length"),
    (E, "px1 <= idx || i0 == '0;", "px1 <= i0 == '0;", 'the indices added up'),
    (E, "if (v1 && f1) sb", "if (v1) sb", 'the stride at each field'),
    (E, "b0 + (AW'(2) << gd);", "b0 + AW'(2);", "a field's registers with LMUL over 1"),
    (E, "if (((ip[3:0] + (4'd1 << iz)) & 4'hf) == 4'd0) ib_v <= 1'b0;", "", 'the next beat of indices not read'),
    (E, "assign fz  = f0 == nf;", "assign fz  = f0 == nf || (|f0[2:1]);", 'not more than 3 fields'),
    # ... the exceptions
    (E, "stop = s == E_RUN && v4 && a4 && (mis ||", "stop = s == E_RUN && v4 && a4 && (1'b0 ||", 'misaligned not seen'),
    (E, "assign stop = s == E_RUN && v4 && a4 &&", "assign stop = s == E_RUN && v4 &&", 'an element masked out faults'),
    (E, "hit <= cp_v && va[63:12] == cp;", "hit <= cp_v && va[38:12] == cp[38:12];", 'an address that is none in the page kept'),
    (E, "hit <= cp_v && va[63:12] == cp;", "hit <= va[63:12] == cp;", "the last instruction's page"),
    (E, "nvst  <= i4;", "nvst  <= i4 + 1'b1;", 'vstart one too many'),
    (E, "tv <= vb;", "tv <= va;", "the next one's address"),
    (E, "cf[1] ? (we ? 5'd7 : 5'd5) :", "cf[0] ? (we ? 5'd15 : 5'd13) :", 'both faults: the other cause'),
    (E, "mis ? (we ? 5'd6 : 5'd4)", "mis ? 5'd4", 'the cause of a misaligned store'),
    (E, "assign sh    = ff && flt && nvst != '0;", "assign sh    = ff && flt;", "vlseg<n>e<w>ff.v: the first element's fault left out"),
    (E, "assign sh    = ff && flt && nvst != '0;", "assign sh    = 1'b0;", 'vlseg<n>e<w>ff.v traps'),
    # ... the pieces, the end
    (E, "assign nw   = np || vb[11:4] != lp;", "assign nw   = vb[11:4] != lp;", 'the same place in another page taken for the last piece'),
    (E, "assign rr   = vb[3:0] - p4;", "assign rr   = vb[3:0];", 'an element not turned to its place'),
    (E, "{1'b0, vst} >= vl ? E_WT", "1'b0 ? E_WT", 'vl 0'),
    (E, "ixr && !xs}", "ixr}", "a store's element taken for indices"),
    (E, "rdy <= rm && (!we || sb_rdy);", "rdy <= !we || sb_rdy;", 'no room for a piece'),
    (E, "(we ? 4'd8 : 4'd0)", "4'd0", "a store's end before its last elements have come"),
    # M4_VLSU
    (U, "assign x_go  = xp != xt && !(xe.n && xh) &&", "assign x_go  = xp != xt &&", 'an element of the next piece from the last'),
    (U, "assign x_pop = xh && (xp != xt ? xe.n : e_fl);", "assign x_pop = xh && xp != xt && xe.n;", 'the last piece stays'),
    (U, "l2_r <= ea_on ? 4'd0 : l1_r;", "l2_r <= l1_r;", "an element's bytes from two pieces"),
    (U, "eb_on && !s2_f}}", "eb_on && s2_f}}", "a store's elements not put together"),
    (U, "if (s2_v && (!eb_on || s2_be[p])) s3_d", "if (s2_v) s3_d", "a store's element over the others"),
    (U, "assign s3_e = e_fl && s3_v && ih == it && !s1_v && !s2_v;", "assign s3_e = e_fl && s3_v && !s2_v;", "a store's last piece before the last elements"),
    (U, "e_e <= e_fl && xp == xt && !xh && pqh == pqt && rh == rt && qh == qt &&", "e_e <= e_fl && xp == xt && !xh &&", 'the end before the stores are written'),
    (U, "(e_we ? sq_c != 5'd0 : lq_c != 6'd0)", "(e_we || lq_c != 6'd0)", "a store's piece asked for before its data"),
    (U, "(s2_v && s2_f && s3_v) ||", "(s2_v && s2_f) ||", 'a piece written before the first element'),
    (U, "6'(xt - xp) <= 6'd26 && 5'(pqt - pqh) <= 5'd10;", "6'(xt - xp) <= 6'd26;", 'more pieces than there is room for'),
    # M4_VSEQ
    (Q, "if (ew_v) begin le_a <= ew_a; le_m <= 1'b0; le_t <= ew_t; end", "if (ew_v) begin le_a <= ew_a; le_m <= 1'b0; end", 'the whole beat written'),
    (Q, "if (xr_v) begin se_a <= xr_a; se_m <= 1'b0; se_t <= xr_t; end", "if (xr_v) begin se_a <= xr_a; se_m <= 1'b0; end", "a store's whole beat written"),
    # M4_VAG: M4_VELS's pages, vle<w>ff.v
    (G, "pg_q ? pg_st : t.st", "t.st", "a store's page that may only be read"),
    (G, "assign fs    = t.ff && iq != '0;", "assign fs    = t.ff;", "vle<w>ff.v: the first element's fault left out"),
    (G, "assign fs    = t.ff && iq != '0;", "assign fs    = 1'b0;", 'vle<w>ff.v traps'),
    (G, "assign fr_vl = fh ? iq : t.vl;", "assign fr_vl = t.vl;", 'vle<w>ff.v: vl as it was'),
    (G, "(m_b || t.vm) && i_x;", "i_x;", 'vle<w>ff.v: an element masked out ends it'),
    (G, "else if (s == T_LK) fh <= 1'b0;", "", "vle<w>ff.v: the last one's end"),
    # M4_VFE
    (V, "if (ff && ok) n_s.vl = ff_vl;", "", 'vle<w>ff.v: vl not taken'),
    (V, "(r0_f ? ff_r : g_rdy)", "(r0_f || g_rdy)", 'vle<w>ff.v not waited for'),
    (V, "if (!(ptr_t'(rp - ip) < ptr_t'(tail - ip))) begin ff_w", "if (1'b0) begin ff_w", 'vle<w>ff.v dropped: still waited for'),
    (V, "if (!(ptr_t'(rp - ip) < ptr_t'(tail - ip))) begin ff_w", "if (1'b1) begin ff_w", 'vle<w>ff.v given twice after a restore'),
    (V, "&& !ff_w && !hold && !bad && xr[r0_e]", "&& !ff_w && !hold && !bad", "vle<w>ff.v: its address not waited for"),
    (V, "else if (e_wl)     v_s.vl <= e_vl;", "", 'vlseg<n>e<w>ff.v: vl not taken'),
    (V, "sv_q <= sv || e_wl;", "sv_q <= sv;", "vlseg<n>e<w>ff.v's vl not kept for a restore"),
    (V, "if (!e_ill) vst <= e_exc ? e_vst : '0;", "if (!e_ill) vst <= '0;", 'vstart not written'),
    (V, "if (!e_ill) vst <= e_exc ? e_vst : '0;", "vst <= e_exc ? e_vst : '0;", 'vstart of an illegal one'),
    (V, "if (!e_ill) vst <= e_exc ? e_vst : '0;", "if (e_exc && !e_ill) vst <= e_vst;", 'vstart not set to 0'),
    # M4_SER, M4_DECODE, M4_CORE
    (S, "c_cause <= x_cause; ", "", 'the cause'),
    (S, "c_tv <= x_ill ? {32'd0, x_inst} : x_tv;", "c_tv <= x_tv;", 'mtval of an illegal one'),
    (S, "x_op != Y_VSET && x_op != Y_VELS)", "x_op != Y_VSET)", 'rs1 lost'),
    (D, "(w[24:20] == 5'b10000 && !w[5])", "w[24:20] == 5'b10000", "a segment store with a load's form"),
    (D, "|| (v_el && xi[27:26] == 2'b10);", ";", 'the stride not waited for'),
    (D, "(vmp(w) && (|{w[31:29], w[27:26]})) ||", "", 'not alone in its group'),
    (C, "x_v && x_op != Y_VELS) || b_xv", "x_v) || b_xv", 'M4_SYS does it too'),
    (C, "cmt_vc_n != 2'd0 || ve_done)", "cmt_vc_n != 2'd0)", 'mstatus.VS not set'),
]
mv.ENV, mv.TAG = {'L2': '16384', 'KIND': 'efl'}, 'me'
run = part.keep(lambda i, m: mv.run_(i, m), os.path.abspath(__file__), RTL)

if __name__ == '__main__':
    subprocess.run([os.path.join(HERE, 'build.sh'), os.environ.get('NP', '40')], check=True, capture_output=True)
    sel = [int(x) for x in sys.argv[1:]] or range(len(MUT))
    with ThreadPoolExecutor(max_workers=int(os.environ.get('MJ', '4'))) as ex:
        res = []
        for r in ex.map(lambda i: run(i, MUT[i]), sel): res.append(r); print('%2d %-13s %s' % tuple(r), flush=True)
    det = sum(1 for r in res if r[1] == 'DETECTED')
    out = '\n'.join(['%2d %-13s %s' % tuple(r) for r in res] + ['%d mutations, %d detected' % (len(res), det)]) + '\n'
    if not sys.argv[1:]: open(os.path.join(HERE, '../results/mutate_els.txt'), 'w').write(out)
    print(out.split('\n')[-2])
    sys.exit(0 if det == len(res) else 1)
