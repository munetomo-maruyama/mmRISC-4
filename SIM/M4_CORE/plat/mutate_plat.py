#!/usr/bin/env python3
#---------------------------------------------------------------------------
# mutate_plat.py : bug injection into S3.3 (Plan/P1.md): PMP's answers in the TLBs, the memory
# map's access faults, the wiring of the CLINT and the PLIC, the PMU's events
#
#   ./mutate_plat.py [n ...]     -> ../results/mutate_plat.txt
#
# One textual change of a copy of RTL/CPU/M4 each, then run_plat.sh with one seed on it (FAST=1).
# M4_PMP and the PMP registers: ../../M4_UNIT/M4_SYS/mutate.py; the CLINT and the PLIC: ../../M4_UNIT/M4_MMIO/mutate.py
#---------------------------------------------------------------------------
import os, shutil, subprocess, sys
from concurrent.futures import ThreadPoolExecutor
HERE = os.path.dirname(os.path.abspath(__file__))
RTL = os.path.normpath(os.path.join(HERE, '../../../RTL/CPU/M4'))
C, S, D = 'M4_CORE/M4_CORE.sv', 'M4_SER/M4_SER.sv', 'M4_DECODE/M4_DECODE.sv'
M, L, F, I, P, X = 'M4_MMU/M4_MMU.sv', 'M4_LDP/M4_LDP.sv', 'M4_FETCH/M4_FETCH.sv', 'M4_IMISS/M4_IMISS.sv', 'M4_PKG/M4_PKG.sv', 'M4_DMISS/M4_DMISS.sv'
Y, Q, U = 'M4_SYS/M4_SYS.sv', 'M4_CPU/M4_CPU.sv', 'M4_PMU/M4_PMU.sv'
MUT = [
    # PMP's answer in the TLBs
    (M, "a_perm[6:4] <= pm_deny | {none || dev, none, none};", "a_perm[6:4] <= {none || dev, none, none};", 'the leaf: PMP not asked'),
    (M, "a_perm[6:4] <= pm_deny | {none || dev, none, none};", "a_perm[6:4] <= pm_deny | {none, none, none};", "a fetch of a device's page"),
    (M, "a_perm[6:4] <= pm_deny | {none || dev, none, none};", "a_perm[6:4] <= pm_deny | {dev, 2'b00};", 'a page beyond the memory'),
    (M, "tbad = none || dev || pm_deny[0];", "tbad = none || dev;", "the walk: PMP not asked"),
    (M, "tbad = none || dev || pm_deny[0];", "tbad = none || dev || (|pm_deny[1:0]);", "the walk: PMP's W wanted"),
    (M, "(!sv || (d_v ? d_m : i_m)) ? M_PL", "(!sv) ? M_PL", "M mode's pages translated"),
    (M, "(!sv || (d_v ? d_m : i_m)) ? M_PL", "(d_v ? d_m : i_m) ? M_PL", 'mode 0 of satp: walked'),
    (M, "pm_m <= d_v ? d_m : i_m;", "pm_m <= 1'b0;", 'PMP: M mode as another'),
    (M, "pm_m <= d_v ? d_m : i_m;", "pm_m <= d_v ? d_m : 1'b0;", "PMP: M mode's fetch as another's"),
    (M, "pm_m <= d_v ? d_m : i_m;", "pm_m <= 1'b1;", 'PMP: every mode as M'),
    (M, "a_perm <= 7'b0001110; wlk", "a_perm <= 7'b0001010; wlk", 'without translation: no W'),
    (M, "M_IDLE: begin r_d <= d_v; vpn <= d_v ? d_vpn : i_vpn; lvl <= 2'd2; pg <= 44'(d_v ? d_vpn : i_vpn);", "M_IDLE: begin r_d <= d_v; vpn <= d_v ? d_vpn : i_vpn; lvl <= 2'd2; pg <= 44'(d_vpn);", "without translation: the fetch gets the data's page"),
    (M, "assign wr = st == M_ANS && wlk && ok && !fl;", "assign wr = st == M_ANS && !fl;", 'the pages without translation into the L2 TLB'),
    (M, "eq[w][7 +: PPNW]; h_perm = h_perm | eq[w][6:0];", "eq[w][7 +: PPNW]; h_perm = h_perm | 7'(eq[w][3:0]);", 'the L2 TLB forgets U and PMP'),
    (M, "eq[w][7 +: PPNW]; h_perm = h_perm | eq[w][6:0];", "eq[w][7 +: PPNW]; h_perm = h_perm | 7'(eq[w][4:0]);", 'the L2 TLB forgets PMP'),
    (P, "s ? p[5] : p[4]", "s ? p[4] : p[4]", "check: a store by PMP's R"),
    (P, "(f ? p[6] : s", "(f ? p[4] : s", "check: a fetch by PMP's R"),
    (P, "return {w || (ok &&", "return {w || (", 'check: PMP before the page fault'),
    (P, "return pa != 8'd0;", "return 1'b0;", 'beyond 4 GB is memory'),
    # what goes through the TLBs
    (C, "assign d_nx     = !d_mm || lock;", "assign d_nx     = !d_mm;", "a lock: M mode's data not checked"),
    (C, "assign f_nx     = (!f_mm || lock) && !dbg_m;", "assign f_nx     = !f_mm && !dbg_m;", "a lock: M mode's fetch not checked"),
    (C, "assign d_nx     = !d_mm || lock;", "assign d_nx     = (!d_mm && satp[63]) || lock;", 'mode 0 of satp: the data not checked'),
    (C, "assign f_nx     = (!f_mm || lock) && !dbg_m;", "assign f_nx     = ((!f_mm && satp[63]) || lock) && !dbg_m;", 'mode 0 of satp: the fetch not checked'),
    (C, "tlb_cx <= (d_nx && d_hm != d_mm) || (f_nx && f_hm != f_mm);", "tlb_cx <= (f_nx && f_hm != f_mm);", "the DTLB: M mode's pages left for the others"),
    (C, "tlb_cx <= (d_nx && d_hm != d_mm) || (f_nx && f_hm != f_mm);", "tlb_cx <= (d_nx && d_hm != d_mm);", "the ITLB: M mode's pages left for the others"),
    (C, "d_um <= satp[63] && (priv", "d_um <= (priv", "without translation: U refused by the entry's U"),
    (C, "f_um <= satp[63] && priv", "f_um <= priv", "without translation: U's fetch refused by the entry's U"),
    (C, "d_sv <= satp[63] && !d_mm;", "d_sv <= satp[63];", 'an address of M mode taken as canonical or not'),
    (C, "d_sv <= satp[63] && !d_mm;", "d_sv <= !d_mm;", 'mode 0 of satp: an address taken as canonical or not'),
    (Y, "(a[11:8] == 4'h3 && a[7:4] >= 4'hA && a[7:4] != 4'hF)", "1'b0", 'PMP written: the TLBs kept'),
    (Y, "a[7:4] >= 4'hA && a[7:4] != 4'hF", "a[7:4] >= 4'hB && a[7:4] != 4'hF", 'pmpcfg written: the TLBs kept'),
    (Y, "a[7:4] >= 4'hA && a[7:4] != 4'hF", "a[7:4] == 4'hA", 'pmpaddr written: the TLBs kept'),
    # the addresses, the memory map
    (C, "{|a, 1'b0};", "{1'b0, |a};", 'beyond the memory: a page fault'),
    (C, "assign l1_nc = va_nc(l1_va[63:32], d_sv);", "assign l1_nc = va_nc(l1_va[63:32], d_sv) & 2'b01;", 'a load beyond the memory'),
    (C, "assign sw_nc = va_nc(sw_va[63:32], d_sv);", "assign sw_nc = va_nc(sw_va[63:32], d_sv) & 2'b01;", 'a store beyond the memory'),
    (S, "|| (|s_flt) || uncached(at_pa[39:31]);", "|| (|s_flt);", 'an atomic at a device'),
    (S, "s_flt <= m_flt;", "s_flt <= 2'b00;", 'an atomic beyond the memory'),
    (F, "flt_n = !tr ? {2{uncached({1'b0, f2_pc[38:31]}) && !dbg}} :", "flt_n = !tr ? 2'b00 :", "M mode's fetch from a device"),
    # the CLINT, the PLIC, their bus (the values: ../M4_UNIT/M4_MMIO)
    (Q, ".irq_m_soft(irqs[0]), .irq_m_timer(irqs[1])", ".irq_m_soft(irqs[1]), .irq_m_timer(irqs[0])", 'the timer and msip crossed'),
    (Q, "assign irqs = {p_se, p_me, p_mt, p_ms} | sim_irq;", "assign irqs = {p_me, p_se, p_mt, p_ms} | sim_irq;", "the PLIC's contexts crossed"),
    (Q, ".mtime(mtime), .ev_mem", ".mtime(64'd0), .ev_mem", 'time stands still'),
    (Q, ".ext_irq(ext_irq),", ".ext_irq(31'd0),", 'no source at the PLIC'),
    (Q, ".c_v(c_v), .c_we(u_we)", ".c_v(c_v), .c_we(1'b0)", 'the CLINT and the PLIC not written'),
    # the PMU
    (U, "ev[2]  <= pop(cmt_v);", "ev[2]  <= EVW'(|cmt_v);", 'PMU: instructions, one a cycle'),
    (U, "ev[3]  <= EVW'(ld_n);", "ev[3]  <= EVW'(st_n);", 'PMU: loads'),
    (U, "ev[4]  <= EVW'(st_n);", "ev[4]  <= EVW'(|st_n);", 'PMU: stores, one a cycle'),
    (U, "ev[5]  <= pop(br);", "ev[5]  <= pop(mp);", 'PMU: branches'),
    (U, "ev[6]  <= pop(mp);", "ev[6]  <= '0;", 'PMU: mispredictions'),
    (U, "ev[8]  <= EVW'(m[1]);", "ev[8]  <= EVW'(m[0]);", 'PMU: the D$ and the I$'),
    (U, "ev[10] <= EVW'(m[4] && !m[5]);", "ev[10] <= EVW'(m[1]);", 'PMU: L2 TLB misses'),
    (U, "ev[12] <= rn ? '0 : EVW'(W) - off;", "ev[12] <= EVW'(W) - off;", 'PMU: slots counted twice in recovery'),
    (U, "ev[17] <= rn ? '0 : off - use_n;", "ev[17] <= '0;", "PMU: the back end's slots"),
    (U, "ev[15] <= EVW'(fl && tr);", "ev[15] <= EVW'(fl && !tr);", 'PMU: exceptions'),
    (U, "ev[16] <= EVW'(fl && !tr);", "ev[16] <= EVW'(fl && tr);", 'PMU: interrupts'),
    (U, "ev[30] <= EVW'(!hv);", "ev[30] <= EVW'(1);", 'PMU: the ROB empty, always'),
    (U, "ev[13] <= EVW'(k);", "ev[13] <= '0;", 'PMU: take-backs'),
    (U, "ev[11] <= EVW'(hv && cmt_v == '0 && hm);", "ev[11] <= EVW'(hv && hm && !hm);", 'PMU: the head waits on memory'),
    (Y, ".hpm_ev(hpm_ev)", ".hpm_ev('0)", 'PMU: no event at the counters'),
    (C, ".br(bqb), .mp(bqb & bqm)", ".br(bqv), .mp(bqm)", 'PMU: a CSR access as a branch'),
]

def run(i, m):
    f, old, new, desc = m
    src = open(os.path.join(RTL, f)).read()
    if src.count(old) != 1:
        return i, 'NOT APPLIED', desc
    d = os.path.join(HERE, '../obj/ml%d' % i)
    shutil.rmtree(d, ignore_errors=True)
    shutil.copytree(RTL, os.path.join(d, 'M4'))
    open(os.path.join(d, 'M4', f), 'w').write(src.replace(old, new))
    env = dict(os.environ, M4_RTL=os.path.join(d, 'M4'), OBJ=os.path.join(d, 'obj'))
    b = [os.path.join(HERE, '../build_core.sh'), 'cpu']
    if subprocess.run(b, env=env, capture_output=True).returncode and subprocess.run(b, env=env, capture_output=True).returncode:
        return i, 'BUILD FAILED', desc
    env.update(BIN=os.path.join(d, 'obj/VM4_CPU'), NOBUILD='1', J='2', FAST='1', OUT=os.path.join(d, 'out.txt'))
    r = subprocess.run([os.path.join(HERE, 'run_plat.sh')], env=env, capture_output=True, text=True, timeout=3000)
    n = [l for l in r.stdout.split('\n') if l.startswith('programs run')]
    shutil.rmtree(d, ignore_errors=True)
    return i, 'DETECTED' if r.returncode else 'NOT DETECTED', desc + ' (%s)' % (n[0] if n else '?')

if __name__ == '__main__':
    subprocess.run([os.path.join(HERE, 'build.sh')], env=dict(os.environ, PMP=os.environ.get('PMP', '40')), check=True, capture_output=True)
    sel = [int(x) for x in sys.argv[1:]] or range(len(MUT))
    with ThreadPoolExecutor(max_workers=4) as ex:
        res = sorted(ex.map(lambda i: run(i, MUT[i]), sel))
    det = sum(1 for r in res if r[1] == 'DETECTED')
    out = '\n'.join(['%2d %-13s %s' % r for r in res] + ['%d mutations, %d detected' % (len(res), det)]) + '\n'
    if not sys.argv[1:]:
        open(os.path.join(HERE, '../results/mutate_plat.txt'), 'w').write(out)
    print(out, end='')
    sys.exit(0 if det == len(res) else 1)
