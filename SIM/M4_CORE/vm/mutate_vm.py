#!/usr/bin/env python3
#---------------------------------------------------------------------------
# mutate_vm.py : bug injection into Sv39 (Plan/P1.md S3.2): M4_MMU, the TLBs in M4_LDP and
# M4_FETCH, the faults, the stores that wait for their page, what goes into M4_SER
#
#   ./mutate_vm.py [n ...]     -> ../results/mutate_vm.txt
#
# One textual change of a copy of RTL/CPU/M4 each, then run_vm.sh with one seed on it (FAST=1).
# Not here, they change no value: an entry not put into the L2 TLB, the release after an answer
# later (a load is released by others too), the data side not first; since S3.3 o_tlbm beside a serial
# unit's result (o_ok: the core does not look at it), and M mode's fetch through the
# ITLB without a lock (M4_MMU gives the page of the same address).
#---------------------------------------------------------------------------
import os, shutil, subprocess, sys
from concurrent.futures import ThreadPoolExecutor
HERE = os.path.dirname(os.path.abspath(__file__))
RTL = os.path.normpath(os.path.join(HERE, '../../../RTL/CPU/M4'))
C, S, D = 'M4_CORE/M4_CORE.sv', 'M4_SER/M4_SER.sv', 'M4_DECODE/M4_DECODE.sv'
M, L, F, I, P, X = 'M4_MMU/M4_MMU.sv', 'M4_LDP/M4_LDP.sv', 'M4_FETCH/M4_FETCH.sv', 'M4_IMISS/M4_IMISS.sv', 'M4_PKG/M4_PKG.sv', 'M4_DMISS/M4_DMISS.sv'
MUT = [
    # the walk
    (M, "pbad = !pte[0] || (pte[2]", "pbad = (pte[2]", 'walk: V not looked at'),
    (M, "(pte[2] && !pte[1]) ||", "", 'walk: W without R taken'),
    (M, "pte[63:54] != '0 ||", "", 'walk: the reserved bits not looked at'),
    (M, "(pte[7:6] != 2'd0 || pte[4] || lvl == 2'd0)", "(pte[4] || lvl == 2'd0)", 'walk: a pointer with A or D'),
    (M, "(pte[7:6] != 2'd0 || pte[4] || lvl == 2'd0)", "(pte[7:6] != 2'd0 || lvl == 2'd0)", 'walk: a pointer with U'),
    (M, "|| pte[4] || lvl == 2'd0)", "|| pte[4])", 'walk: a pointer at level 0'),
    (M, "mis = pte[27:10] != '0;", "mis = 1'b0;", 'walk: a 1 GB page not aligned'),
    (M, "mis = pte[18:10] != '0;", "mis = 1'b0;", 'walk: a 2 MB page not aligned'),
    (M, "pp[8:0]  = vpn[20:12];", "", "walk: a 2 MB page's first 4 KB"),
    (M, "pp[17:0] = vpn[29:12];", "pp[17:9] = vpn[29:21];", "walk: a 1 GB page's 2 MB"),
    (M, "lok = !pbad && leaf && !mis && pte[6];", "lok = !pbad && leaf && !mis;", 'walk: A not looked at'),
    (M, "pte[2] && pte[7], pte[1]", "pte[2], pte[1]", 'walk: D not looked at'),
    (M, "none = pg[43:PPNW] != '0 || nomem", "none = nomem", 'walk: a page beyond 40 bits'),
    (M, "M_PT:   a_perm <= 7'b0000100;", "M_PT:   a_perm <= 7'd0;", 'walk: a table outside memory a page fault'),
    (M, "tbad = none || dev || pm_deny[0];", "tbad = none || pm_deny[0];", 'walk: a table outside memory read'),
    (M, "2'd1:    ix = vpn[29:21];", "2'd1:    ix = vpn[20:12];", "walk: level 1's index"),
    (M, "pg <= satp_ppn; end", "pg <= satp_ppn & ~44'd1; end", 'walk: another root'),
    # the L2 TLB
    (M, "assign hw[w] = vq[w] && eq", "assign hw[w] = eq", 'L2 TLB: the valid bit'),
    (M, "eq[w][EW-1 -: TW] == vpn[VA-1 -: TW]", "eq[w][EW-2 -: TW-1] == vpn[VA-2 -: TW-1]", 'L2 TLB: a tag bit'),
    (M, "eq[w][EW-1 -: TW] == vpn[VA-1 -: TW]", "eq[w][EW-1 -: TW-2] == vpn[VA-1 -: TW-2]", 'L2 TLB: two tag bits'),
    (M, "if (!fk) v <= '0;", "if (1'b0) v <= '0;", 'L2 TLB: sfence.vma does not empty it'),
    (M, "h_perm = h_perm | eq[w][6:0];", "h_perm = h_perm | eq[w][6:0] | 7'd4;", 'L2 TLB: every page writable'),
    # the DTLB, the checks
    (P, "ok = (um ? p[0] : (!p[0] || (sum && !f)))", "ok = (um ? 1'b1 : (!p[0] || (sum && !f)))", "check: U mode on S's pages"),
    (P, "(!p[0] || (sum && !f))", "1'b1", 'check: S on a user page without SUM'),
    (P, "(!p[0] || (sum && !f))", "!p[0]", 'check: SUM not looked at'),
    (P, "(p[1] || (mxr && p[3]))", "p[1]", 'check: MXR not looked at'),
    (P, "f ? p[3] : s ? p[2]", "f ? p[1] : s ? p[2]", 'check: a fetch by R'),
    (P, "s ? p[2] : (p[1]", "s ? p[1] : (p[1]", 'check: a store by R'),
    (P, "(ok && (f ? p[6] : s ? p[5] : p[4]))", "1'b0", 'check: the access faults not looked at'),
    (L, "if (tlb_fl)      t_v <= '0;\n            else if", "if", 'DTLB: sfence.vma does not empty it'),
    (L, "a_flt = (|a_nc) ? a_nc : a_flt", "a_flt = a_flt", 'a load: not canonical, translated all the same'),
    (L, "fcov = |(ss & b_cov & q_tv);", "fcov = |(ss & b_cov);", 'forwarding from a store whose page is not there'),
    (L, "if (sqa_v)   q_tv[sqa_idx]  <= 1'b0;", "", "a store's page: the last store's still there"),
    (L, "b_tlbh <= in_v | (~(|a_nc) & (bare | (a_hit & ~(|a_flt))));", "b_tlbh <= ~(|a_nc) & (bare | (a_hit & ~(|a_flt)));", "a serial unit's result looked up in the DTLB"),
    (C, "assign d_mm     = (priv == 2'b11 ? epriv : priv) == 2'b11;", "assign d_mm     = priv == 2'b11;", 'MPRV not looked at'),
    (C, "d_um <= satp[63] && (priv == 2'b11 ? epriv : priv) == 2'b00;", "d_um <= satp[63] && priv == 2'b00;", "MPRV: always S's rights"),
    (C, "assign f_mm     = priv == 2'b11;", "assign f_mm     = priv == 2'b11 && !satp[63];", 'M mode fetches translated'),
    (C, "f_um <= satp[63] && priv == 2'b00;", "f_um <= 1'b0;", "fetch: U with S's rights"),
    # the questions
    (C, "da_v <= !tlb_fl && !da_done && (da_v || ((al_v || as_v) && !(|da_w)));", "da_v <= !tlb_fl && !da_done && (da_v || al_v || as_v);", 'a page asked for that has just been written (twice in the DTLB)'),
    (C, "da_v <= !tlb_fl && !da_done && (da_v || ((al_v || as_v) && !(|da_w)));", "da_v <= !tlb_fl && !da_done && (da_v || (al_v && !(|da_w)));", "a store's page never asked for"),
    (C, "if (!da_v) da_vpn <=", "da_vpn <=", 'the question changes while it is open'),
    (C, "al_v ? o_va[VA-1:12] : sc_va[VA-1:12];", "sc_va[VA-1:12];", "a load's question with the store's page"),
    # the stores
    (C, "assign sw_nc = va_nc(sw_va[63:32], d_sv);", "assign sw_nc = 2'b00;", 'a store: not canonical'),
    (C, "sc_tm   <= d_tr && !(|sw_nc) && !s_hit && (sw_at ? ser_tr : !sw_ma);", "sc_tm   <= 1'b0;", 'a store that misses the DTLB done'),
    (C, "sc_tm   <= d_tr && !(|sw_nc) && !s_hit && (sw_at ? ser_tr : !sw_ma);", "sc_tm   <= d_tr && !(|sw_nc) && !s_hit && !sw_ma && !sw_at;", 'an atomic that misses the DTLB done'),
    (C, "if (sqt_v) sq_pn[sc_idx] <= sc_ppn;", "if (sqt_v && !d_tr) sq_pn[sc_idx] <= sc_ppn;", "a store's page not written"),
    (C, "assign sqt_v = sc_vv && !sc_at && !sc_tm && !sc_vt;", "assign sqt_v = sc_vv && !sc_tm && !sc_vt;", "an atomic's page into the store queue"),
    (C, "if (sqf[i]) sqw[i] <= 1'b0;\n                else if", "if", 'a dropped store looked up again'),
    (C, "sw_va <= rt_vt ? {vt_vpn, 12'd0} : rt_ser ? se_tv : sq_va[rt_i];", "sw_va <= rt_vt ? {vt_vpn, 12'd0} : sq_va[rt_i];", "again: an atomic with a store's address"),
    (C, "sw_rob <= rt_vt ? vt_rob : rt_ser ? fi_rob : sq_rob[rt_i];", "sw_rob <= fi_rob;", 'again: another ROB entry'),
    (C, "rt_ser <= ser_tw;", "rt_ser <= 1'b0;", 'again: never an atomic'),
    (C, "assign rt_go = rt_r && !se_v &&", "assign rt_go = rt_r &&", 'again: over a store in the pipe'),
    (C, ".sqw_v(sw_v && !sw_at && !sw_rt)", ".sqw_v(sw_v && !sw_at)", 'again: the store queue written'),
    (C, "cmp_v[NA+2] = sc_v && !sc_tm;", "cmp_v[NA+2] = sc_v;", 'a store completes without its page'),
    (C, "cmp_cause[NA+2] = sc_tg ? 5'd26 : sc_ma ? 5'd6 : sc_flt[1] ? 5'd7 : 5'd15;", "cmp_cause[NA+2] = sc_tg ? 5'd26 : sc_ma ? 5'd6 : 5'd15;", "a store's access fault a page fault"),
    (C, "cmp_cause[NA+2] = sc_tg ? 5'd26 : sc_ma ? 5'd6 : sc_flt[1] ? 5'd7 : 5'd15;", "cmp_cause[NA+2] = sc_tg ? 5'd26 : sc_flt[1] ? 5'd7 : sc_flt[0] ? 5'd15 : 5'd6;", 'a store: the page fault before misaligned'),
    # the loads
    (C, "o_x <= l2_ma || l2_tg || (|l2_flt);", "o_x <= l2_ma || l2_tg || l2_flt[0];", "a load's access fault"),
    (C, "lc_c <= o_tg ? 5'd25 : o_ma ? 5'd4 : o_flt[1] ? 5'd5 : 5'd13;", "lc_c <= o_tg ? 5'd25 : o_flt[1] ? 5'd5 : o_flt[0] ? 5'd13 : 5'd4;", 'a load: the page fault before misaligned'),
    (C, "5'd4, 5'd5, 5'd13, 5'd25: t_addr = tl_a;", "5'd4, 5'd5, 5'd25: t_addr = tl_a;", "mtval of a load's page fault"),
    (C, "(!ts_x || (sc_rob - head_rob) < (ts_r - head_rob))", "1'b1", 'mtval: of the last store that faulted'),
    (C, "ns = sc_v && !sc_tm && sc_x && !(flush || yr(sc_rob))", "ns = sc_v && !sc_tm && sc_x", 'mtval: a dropped store'),
    # M4_SER
    (S, "if (st == S_OPND && m_v)     s_tw <= m_tr && s_tr;", "if (st == S_OPND && m_v)     s_tw <= 1'b0;", 'serial: an atomic does not wait for its page'),
    (S, "at_pa[PAW-1:12] <= r_ppn;", "", 'serial: an atomic with its virtual page'),
    (S, "(at_op == AT_LR ? 5'd13 : 5'd15)", "5'd15", "serial: an LR's page fault a store's"),
    (S, "s_flt[0] ? (at_op == AT_LR ? 5'd13 : 5'd15)", "(|s_flt) ? (at_op == AT_LR ? 5'd13 : 5'd15)", 'serial: an access fault a page fault'),
    (C, "assign sw_ld = sw_at && at_ld;", "assign sw_ld = 1'b0;", "an LR with a store's right"),
    # the fetch
    (F, "if (tl_fl) tl_vv_n = '0;", "", 'ITLB: sfence.vma does not empty it'),
    (F, "== f3_ppn && !f3_flt[0];", "== f3_ppn;", 'fetch: a fault with instructions'),
    (F, "(tf_v && tf_i == 5'(i) ? tf_m : tl_vv[i] && tl_vpn[i] == pc_q[VA-1:12])", "(tl_vv[i] && tl_vpn[i] == pc_q[VA-1:12])", 'ITLB: compared without the entry written now'),
    (F, "tl_vpn[i] == pc_q[VA-1:12]);", "tl_vpn[i] == f2_pc[VA-1:12]);", "ITLB: compared with F2's page"),
    (F, "| f3_flt[0]);", ");", 'fetch: a fault is a miss of the I$'),
    (I, "a <= ma; iv <= miss_pc[11+IXB:12];", "a <= {1'b0, miss_pc[VA-1:6]}; iv <= miss_pc[11+IXB:12];", 'I$: the line at the virtual address'),
    (I, "assign rt_idx    = st == I_INV ? vi : {iv, a[11:6]};", "assign rt_idx    = st == I_INV ? vi : a[12:6];", "I$: the tag's set by the physical bit 12"),
    (I, "st <= live && miss_v ? I_DONE : I_GAP;", "st <= I_IDLE;", 'ITLB: written, no miss_done'),
    (F, "if (!missing) begin miss_pc", "begin miss_pc", "fetch: a miss does not keep its address"),
    (D, "s_ff[k]    = {3{x == 3'd0}} &", "s_ff[k]    = 3'b000 &", 'decode: a fetch fault lost'),
    (D, "{30'd0, d1_ff[k][2:1]}", "{30'd0, d1_ff[k][1], d1_ff[k][1]}", 'decode: mtval of the second half'),
    (C, "dp[k].ff ? (dp[k].inst[0] ? 5'd1 : 5'd12)", "dp[k].ff ? 5'd12", "a fetch's access fault a page fault"),
    (C, "a = trap_pc + (VA-1)'(td_i[1]);", "a = trap_pc;", "mtval: a fetch's always the pc"),
    # the table's reads
    (X, "assign at_done = x_at && ph == A_END && !x_pt && !x_eb;", "assign at_done = x_at && ph == A_END && !x_eb;", "M4_MMU's read answers an atomic"),
    (X, "(a_op == AT_LR || a_op == AT_PT) ? A_END : A_NEW;", "a_op == AT_LR ? A_END : A_NEW;", "M4_MMU's read writes"),
    (X, "(!pt_v && eb_we) ? AT_DW : AT_PT;", "(!pt_v && eb_we) ? AT_DW : AT_LR;", "M4_MMU's read makes a reservation"),
    (X, "a_w <= at_s && at_w;", "a_w <= at_w;", "M4_MMU's read as a word"),
]

def run(i, m):
    f, old, new, desc = m
    src = open(os.path.join(RTL, f)).read()
    if src.count(old) != 1:
        return i, 'NOT APPLIED', desc
    d = os.path.join(HERE, '../obj/mv%d' % i)
    shutil.rmtree(d, ignore_errors=True)
    shutil.copytree(RTL, os.path.join(d, 'M4'))
    open(os.path.join(d, 'M4', f), 'w').write(src.replace(old, new))
    env = dict(os.environ, M4_RTL=os.path.join(d, 'M4'), OBJ=os.path.join(d, 'obj'))
    b = [os.path.join(HERE, '../build_core.sh'), 'cpu']
    if subprocess.run(b, env=env, capture_output=True).returncode and subprocess.run(b, env=env, capture_output=True).returncode:
        return i, 'BUILD FAILED', desc
    env.update(BIN=os.path.join(d, 'obj/VM4_CPU'), NOBUILD='1', J='2', FAST='1', OUT=os.path.join(d, 'out.txt'))
    r = subprocess.run([os.path.join(HERE, 'run_vm.sh')], env=env, capture_output=True, text=True, timeout=3000)
    n = [l for l in r.stdout.split('\n') if l.startswith('programs run')]
    shutil.rmtree(d, ignore_errors=True)
    return i, 'DETECTED' if r.returncode else 'NOT DETECTED', desc + ' (%s)' % (n[0] if n else '?')

if __name__ == '__main__':
    subprocess.run([os.path.join(HERE, 'build.sh')], env=dict(os.environ, SV=os.environ.get('SV', '50')), check=True, capture_output=True)
    sel = [int(x) for x in sys.argv[1:]] or range(len(MUT))
    with ThreadPoolExecutor(max_workers=4) as ex:
        res = sorted(ex.map(lambda i: run(i, MUT[i]), sel))
    det = sum(1 for r in res if r[1] == 'DETECTED')
    out = '\n'.join(['%2d %-13s %s' % r for r in res] + ['%d mutations, %d detected' % (len(res), det)]) + '\n'
    if not sys.argv[1:]:
        open(os.path.join(HERE, '../results/mutate_vm.txt'), 'w').write(out)
    print(out, end='')
    sys.exit(0 if det == len(res) else 1)
