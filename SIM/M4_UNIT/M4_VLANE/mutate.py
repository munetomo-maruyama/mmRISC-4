#!/usr/bin/env python3
# mutate.py : bug injection into M4_VLANE (one textual change of a copy each; run.sh must FAIL)
#   ./mutate.py [n ...]   -> results.txt (all)
import os, shutil, subprocess, sys
from concurrent.futures import ThreadPoolExecutor
H = os.path.dirname(os.path.abspath(__file__))
S = open(os.path.join(H, '../../../RTL/CPU/M4/M4_VLANE/M4_VLANE.sv')).read()
MUT = [
    # the carry chain
    ("2'd2:    return k % 4 == 3;", "2'd2:    return k % 2 == 1;", 'SEW 32 ends at 16 bits'),
    ("r[k]     = etop(k, s) ? (k < 7 && cb[(k + 1) % 8]) : 1'b1;", "r[k]     = etop(k, s) ? 1'b0 : 1'b1;", 'the carry into the elements above the first'),
    ("r[16] = cb[0];", "r[16] = 1'b0;", 'the carry into the first element'),
    ("for (int k = 0; k < 8; k++) r[k] = en[k >> s];", "for (int k = 0; k < 8; k++) r[k] = en[(k >> s) & 3];", 'elements 4 to 7 enabled as 0 to 3'),
    # the VRF and its bypasses
    ("if (we && be[k]) m[wa]", "if (we && (be[k] || k == 5)) m[wa]", 'a byte written without its enable'),
    ("assign wa   = mine ? w_vd[AW-1:1] : l_a[AW-1:1];", "assign wa   = l_v ? l_a[AW-1:1] : w_vd[AW-1:1];", 'a load takes the other bank\'s write address'),
    ("assign a3   = (r_v && r_mac && r_vs3[0] == 1'(b)) ?", "assign a3   = (r_v && r_mac) ?", 'a store takes the accumulator\'s address'),
    ("r_f1[k] <= n_v && n_be[k] && n_vd == in_vs1;", "r_f1[k] <= 1'b0;", 'R: op1 without W\'s bypass'),
    ("r_f2[k] <= n_v && n_be[k] && n_vd == in_vs2;", "r_f2[k] <= n_v && n_vd == in_vs2;", 'R: the bypass of bytes not written'),
    ("r_f3[k] <= n_v && n_be[k] && n_vd == in_vs3;", "r_f3[k] <= 1'b0;", 'R: the accumulator without W\'s bypass'),
    ("x_f1[k] <= n_v && n_be[k] && n_vd == r_vs1 && !r_sx;", "x_f1[k] <= n_v && n_be[k] && n_vd == r_vs1;", 'X1: W over the scalar'),
    ("x_f2[k] <= n_v && n_be[k] && n_vd == r_vs2;", "x_f2[k] <= n_v && n_vd == r_vs2;", 'X1: the bypass of bytes not written'),
    ("x_f2[k] <= n_v && n_be[k] && n_vd == r_vs2;", "x_f2[k] <= y_v && n_be[k] && n_vd == r_vs2;", 'X1: no bypass of a product'),
    ("if (r_sx) op1 = r_x;", "if (r_sx && !r_f1[7]) op1 = r_x;", 'R: W over the scalar'),
    ("n_be = m_v[5] ? m_be[5] : y_be;", "n_be = y_be;", 'the multiplier\'s bytes'),
    # the ALU
    ("sr = r_op == RSUB || r_op == CGTU", "sr = r_op == CGTU", 'rsub'),
    ("(r_op == SBC || r_op == CSBC) ? ~r_m", "(r_op == SBC || r_op == CSBC) ? r_m", 'the borrow in'),
    ("(r_op == ADC || r_op == CADC) ? r_m", "(r_op == ADC) ? r_m", 'vmadc without a carry in'),
    ("x_be <= r_op[5] ? 8'd0 : en_b(r_en, r_sew);", "x_be <= en_b(r_en, r_sew);", 'a compare writes the VRF'),
    ("x_sm <= {r_sew == 2'd3, r_sew[1], r_sew != 2'd0};", "x_sm <= {r_sew[1], r_sew[1], r_sew != 2'd0};", 'SEW 32: 6 bits of the shift amount'),
    ("x_sm <= {r_sew == 2'd3, r_sew[1], r_sew != 2'd0};", "x_sm <= {r_sew == 2'd3, r_sew == 2'd2, r_sew != 2'd0};", 'SEW 64: bit 4 of the shift amount'),
    ("d = x_l ? rev(b) : b;", "d = b;", 'a left shift not reversed'),
    ("q = x_l ? am[7 - k] : am[k];", "q = am[k];", 'a left shift: another element\'s amount'),
    ("sg[k] = x_sra &", "sg[k] = ", 'srl shifts the sign in'),
    ("(b[16*(k/2) + 15] & x_sw[1])", "(b[16*(k/2) + 7] & x_sw[1])", 'SEW 16: the low byte\'s sign'),
    ("t = (x_sw[0]) | (x_sw[1] && k % 2 == 1) | (x_sw[2] && k % 4 == 3) | (k == 7);", "t = (x_sw[0]) | (x_sw[1] && k % 2 == 1) | (k == 7);", 'SEW 32: the next element\'s bits shifted in'),
    ("i1 = (y_sw[1] && k % 2 == 0) || (y_sw[2] && k % 4 != 3) || (y_sw[3] && k != 7);", "i1 = 1'b1;", 'the shift by 1 byte leaves the element'),
    ("i2 = (y_sw[2] && k % 4 < 2) || (y_sw[3] && k < 6);", "i2 = k < 6;", 'the shift by 2 bytes leaves the element'),
    ("if (y_s.l) s2 = rev(s2);", "if (y_s.l && !y_sw[0]) s2 = rev(s2);", 'SEW 8: a left shift not turned back'),
    ("lt[k]  = (y_s.sgn && (sa ^ sb)) ? !ltb[k] : ltb[k];", "lt[k]  = ltb[k];", 'signed compares'),
    ("x_s.sgn  <= r_op == MIN || r_op == MAX || r_op == CLT || r_op == CLE || r_op == CGT;", "x_s.sgn  <= r_op == MIN || r_op == MAX || r_op == CLT || r_op == CLE;", 'vmsgt unsigned'),
    ("x_s.ci   <= r_op == CNE || r_op == CLEU || r_op == CLE || r_op == CSBC;", "x_s.ci   <= r_op == CNE || r_op == CLEU || r_op == CLE;", 'vmsbc: no inversion'),
    ("x_s.min  <= r_op == MINU || r_op == MIN;", "x_s.min  <= r_op == MINU;", 'min gives the larger'),
    ("p[k]   = y_s.mg ? y_m[k] :", "p[k]   = y_s.mg ? y_m[k & 6] :", 'merge at SEW 8'),
    ("(e < 1 && (&eq) & y_sw[3])", "(e < 1 && (&eq[7:1]) & y_sw[3])", 'SEW 64: equal without the lowest byte'),
    ("(e < 2 && !ltb[4*(e%2) + 3] & y_sw[2])", "(e < 2 && !ltb[4*(e%2) + 1] & y_sw[2])", 'SEW 32: the carry out of the lower half'),
    # the multiplier
    ("r_ms  <= in_op != QDOTU;", "r_ms  <= 1'b1;", 'qdotu signed'),
    ("(d % 4 == 1 ? 16 : 0)", "(d % 4 == 2 ? 16 : 0)", 'SEW 32: the cross products'),
    ("if (d % 2 == 0) begin              // SEW 16", "if (d % 4 == 0) begin              // SEW 16", 'SEW 16: elements 1 and 3'),
    ("mm    <= ma[d] * mb[d];", "mm    <= $unsigned(ma[d]) * $unsigned(mb[d]);", 'DSPs: unsigned'),
    ("{36{(g == 3'b011) || (g == 3'b100)}}", "{36{(g == 3'b011)}}", 'Booth: -2 times', 'asic'),
    ("r[9][2*i] = g[2];", "r[9][2*i] = g[2] && i != 7;", 'Booth: a +1 lost', 'asic'),
    ("for (int l = 0; l < 5; l++) begin      // 10", "for (int l = 0; l < 4; l++) begin      // 10", 'Booth: a level of adders short', 'asic'),
    ("m_c[1]  <= r_mac ? op3 : '0;", "m_c[1]  <= op3;", 'mul adds the old value'),
    ("s = q ? 2'd2 : r_sew;", "s = r_sew;", 'qdot at the SEW given'),
    ("(m_ac[j-1] && w_v && w_be[k] && w_vd == m_vd[j-1])", "(m_ac[j-1] && w_v && w_be[k] && w_vd == m_vd[j-1] && j != 3)", 'an accumulator missed in M2'),
    ("(m_ac[j-1] && w_v && w_be[k] && w_vd == m_vd[j-1])", "(w_v && w_be[k] && w_vd == m_vd[j-1])", 'an accumulator that is not vd overwritten'),
    ("m5_f[k] <= m_ac[4] && n_v && n_be[k] && n_vd == m_vd[4];", "m5_f[k] <= 1'b0;", 'the accumulator straight from W'),
    ("m_ac[1] <= r_ac && r_mac;", "m_ac[1] <= r_ac;", 'mul with an accumulator from W'),
    ("pc[32*e +: 32] <= ((u & v) | (u & p3) | (v & p3)) << 1;", "pc[32*e +: 32] <= ((u & v) | (u & p3)) << 1;", 'qdot: a carry lost'),
    ("m5_n  <= m_op[4] == NMSAC;", "m5_n  <= 1'b0;", 'nmsac adds'),
    ("if (m5_b[k]) v[8*k] = m5_n;", "if (k == 0) v[8*k] = m5_n;", 'the carries\' row runs into the next element'),
    ("m5_sp <= seps({8{m_op[4] == NMSAC}}, m_sew[4]);", "m5_sp <= seps(8'd0, m_sew[4]);", 'nmsac: a 1 short'),
    # W
    ("w_t  <= m_v[5] ? m_t[5] : y_t;", "w_t  <= y_t;", 'the multiplier\'s tag'),
    ("else        w_v <= n_v;", "else        w_v <= y_v | m_v[5] & |n_be;", 'a product without enabled elements not reported'),
]
def run(i):
    a, b, w = MUT[i][:3]
    d = os.path.join(H, 'obj_dir_m%d' % i); shutil.rmtree(d, ignore_errors=True); os.makedirs(d)
    if S.count(a) != 1: shutil.rmtree(d); return i, 'NOT APPLIED %d' % S.count(a), w
    open(d + '/M4_VLANE.sv', 'w').write(S.replace(a, b))
    r = subprocess.run([os.path.join(H, 'run.sh'), '1'], capture_output=True, text=True, timeout=900,
                       env=dict(os.environ, RTL=d + '/M4_VLANE.sv', OBJ=d + '/obj', ASIC='1' if len(MUT[i]) > 3 else ''))
    o = r.stdout + r.stderr
    s = 'BUILD' if 'uops' not in o else 'detected' if r.returncode and 'ERROR' in o else 'NOT DETECTED'
    shutil.rmtree(d, ignore_errors=True)
    return i, s, w
L_ = [int(x) for x in sys.argv[1:]] or list(range(len(MUT)))
with ThreadPoolExecutor(4) as ex: res = sorted(ex.map(run, L_))
out = '\n'.join('%2d %-12s %s' % r for r in res)
out += '\n%d of %d detected\n' % (sum(s == 'detected' for _, s, _ in res), len(res))
print(out, end='')
if len(sys.argv) == 1: open(os.path.join(H, 'results.txt'), 'w').write(out)
