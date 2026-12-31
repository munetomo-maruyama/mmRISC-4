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
    ("& {in_vs3[0], !in_vs3[0]};", "& 2'b11;", 'a store takes the accumulator\'s address'),
    ("r_f1[k] <= n_v && n_be[k] && n_vd == in_vs1;", "r_f1[k] <= 1'b0;", 'R: op1 without W\'s bypass'),
    ("r_f2[k] <= n_v && n_be[k] && n_vd == in_vs2;", "r_f2[k] <= n_v && n_vd == in_vs2;", 'R: the bypass of bytes not written'),
    ("r_f3[k] <= n_v && n_be[k] && n_vd == in_vs3;", "r_f3[k] <= 1'b0;", 'R: the accumulator without W\'s bypass'),
    ("x_f1[k] <= n_v && n_be[k] && n_vd == r_vs1 && !r_sx;", "x_f1[k] <= n_v && n_be[k] && n_vd == r_vs1;", 'X1: W over the scalar'),
    ("x_f2[k] <= n_v && n_be[k] && n_vd == r_vs2;", "x_f2[k] <= n_v && n_vd == r_vs2;", 'X1: the bypass of bytes not written'),
    ("x_f2[k] <= n_v && n_be[k] && n_vd == r_vs2;", "x_f2[k] <= y_v && n_be[k] && n_vd == r_vs2;", 'X1: no bypass of a product'),
    ("if (r_sx) op1 = r_x;", "if (r_sx && !r_f1[7]) op1 = r_x;", 'R: W over the scalar'),
    ("m_w ? m_be[5] : y_be;", "y_be;", 'the multiplier\'s bytes'),
    # the ALU
    ("sr = r_op == RSUB || r_op == CGTU", "sr = r_op == CGTU", 'rsub'),
    ("(r_op == SBC || r_op == CSBC) ? ~r_m", "(r_op == SBC || r_op == CSBC) ? r_m", 'the borrow in'),
    ("(r_op == ADC || r_op == CADC) ? r_m", "(r_op == ADC) ? r_m", 'vmadc without a carry in'),
    ("x_be <= r_op[5] ? 8'd0 : en_b(r_en, r_es);", "x_be <= en_b(r_en, r_es);", 'a compare writes the VRF'),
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
    ("r_op == CLT || r_op == CLE || r_op == CGT ||\n                    r_op == SADD", "r_op == CLT || r_op == CLE ||\n                    r_op == SADD", 'vmsgt unsigned'),
    ("x_s.ci   <= r_op == CNE || r_op == CLEU || r_op == CLE || r_op == CSBC;", "x_s.ci   <= r_op == CNE || r_op == CLEU || r_op == CLE;", 'vmsbc: no inversion'),
    ("x_s.min  <= r_op == MINU || r_op == MIN;", "x_s.min  <= r_op == MINU;", 'min gives the larger'),
    ("p[k]   = y_s.mg ? y_m[k] :", "p[k]   = y_s.mg ? y_m[k & 6] :", 'merge at SEW 8'),
    ("(e < 1 && (&eq) & y_sw[3])", "(e < 1 && (&eq[7:1]) & y_sw[3])", 'SEW 64: equal without the lowest byte'),
    ("(e < 2 && !ltb[4*(e%2) + 3] & y_sw[2])", "(e < 2 && !ltb[4*(e%2) + 1] & y_sw[2])", 'SEW 32: the carry out of the lower half'),
    # the multiplier
    ("mb_n[d] = {{10{(q_op != QDOTU) &", "mb_n[d] = {{10{", 'qdotu signed'),
    ("(d % 4 == 1 ? 16 : 0)", "(d % 4 == 2 ? 16 : 0)", 'SEW 32: the cross products'),
    ("if (d % 2 == 0) begin              // SEW 16", "if (d % 4 == 0) begin              // SEW 16", 'SEW 16: elements 1 and 3'),
    ("mm    <= ma[d] * mb[d];", "mm    <= $unsigned(ma[d]) * $unsigned(mb[d]);", 'DSPs: unsigned'),
    ("{36{(g == 3'b011) || (g == 3'b100)}}", "{36{(g == 3'b011)}}", 'Booth: -2 times', 'asic'),
    ("r[9][2*i] = g[2];", "r[9][2*i] = g[2] && i != 7;", 'Booth: a +1 lost', 'asic'),
    ("for (int l = 0; l < 5; l++) begin      // 10", "for (int l = 0; l < 4; l++) begin      // 10", 'Booth: a level of adders short', 'asic'),
    ("m_a1 <= r_mac;", "m_a1 <= 1'b1;", 'mul adds the old value'),
    ("q_sew <= q ? 2'd2 : w;", "q_sew <= w;", 'qdot at the SEW given'),
    ("(m_ac[j-1] && w_v && w_be[k] && w_vd == m_vd[j-1])", "(m_ac[j-1] && w_v && w_be[k] && w_vd == m_vd[j-1] && j != 3)", 'an accumulator missed in M2'),
    ("(m_ac[j-1] && w_v && w_be[k] && w_vd == m_vd[j-1])", "(w_v && w_be[k] && w_vd == m_vd[j-1])", 'an accumulator that is not vd overwritten'),
    ("m5_f[k] <= (m_ac[4] && n_v && n_be[k] && n_vd == m_vd[4]) ||", "m5_f[k] <=", 'the accumulator straight from W'),
    ("m_ac[1] <= r_ac && r_mac;", "m_ac[1] <= r_ac;", 'mul with an accumulator from W'),
    ("pc[32*e +: 32] <= ((u & v) | (u & p3) | (v & p3)) << 1;", "pc[32*e +: 32] <= ((u & v) | (u & p3)) << 1;", 'qdot: a carry lost'),
    ("m5_n  <= m_k[4].neg;", "m5_n  <= 1'b0;", 'nmsac adds'),
    ("if (m5_b[k]) v[8*k] = m5_n;", "if (k == 0) v[8*k] = m5_n;", 'the carries\' row runs into the next element'),
    (": {8{m_k[4].neg}}, m_sew[4]);", ": 8'd0, m_sew[4]);", 'nmsac: a 1 short'),
    # P2 V3: the ALU's saturation and halves
    ("({y_s.sgn ? sg[k] ^ !etop1(k, y_sw) : !y_s.sub, {7", "({y_s.sgn ? sg[k] : !y_s.sub, {7", 'sadd: the wrong bound'),
    ("y_s.sgn ? (sb ~^ (sa ^ y_s.sub)) &", "y_s.sgn ? (sb ~^ sa) &", 'ssub: out of range seen as for sadd'),
    ("asat = y_s.sat && |(p & y_be);", "asat = y_s.sat && |p;", 'vxsat from an element that is not enabled'),
    ("asat = y_s.sat && |(p & y_be);", "asat = |(p & y_be);", 'vxsat from what does not saturate'),
    ("tp[k]  = y_s.sgn ? sb ^ sa ^ y_s.sub ^ !ltb[k]", "tp[k]  = y_s.sgn ? sum[8*k + 7]", 'aadd: the bit above the sum'),
    ("(rm[1] & v1)", "rm[1]", 'aadd: to even as up'),
    ("(rm[2] & !v1)", "rm[2]", 'aadd: to odd as up'),
    ("rm <= {vxrm == 2'd3, vxrm == 2'd1, vxrm == 2'd0};", "rm <= {vxrm == 2'd3, vxrm == 2'd0, vxrm == 2'd1};", 'vxrm: up and to even'),
    # ... the operands across the lanes
    ("if (q_f.e1 == 2'd2) o1 = {{56{q_f.s1 & y1[7]}}, y1};", "if (q_f.e1 == 2'd2) o1 = {56'd0, y1};", 'vsext.vf8 without a sign'),
    ("o1 = {{24{q_f.s1 & g1[15]}}, g1[15:8],", "o1 = {24'd0, g1[15:8],", 'vsext.vf4, the second element'),
    ("g1 = h1[16*q_f.b1[1] +: 16];", "g1 = h1[15:0];", 'the quarter of the half'),
    ("h2 = q2_i[32*q_h2 +: 32];", "h2 = q2_i[32*q_h1 +: 32];", 'vs2 with vs1\'s place'),
    ("{15'd0, q_mh, 15'd0, q_mh | (q_mw & !q_m64), 15'd0, q_mh, 16'd1}", "{15'd0, q_mh, 15'd0, q_mh, 15'd0, q_mh, 16'd1}", 'vwadd to SEW 32: the upper element'),
    ("(o2 & {64{q_op == WADD || q_op == WSUB}})", "(o2 & {64{q_op == WADD}})", 'vwsub without vs2'),
    ("|| r_op == WSUB;", ";", 'vwsub adds'),
    ("ma_n[2][17:16] = {2{o3[32]}};", "ma_n[2][17:16] = 2'b00;", '32 * 32: the sign of the middle product'),
    ("p1 = {{14{mp[1][35]}}, mp[1], 16'd0}", "p1 = {14'd0, mp[1], 16'd0}", '32 * 32: the middle product extended'),
    # ... the high halves, SEW 64
    ("c[65:64] = m5_cx ? w_x : 2'd0;", "c[65:64] = 2'd0;", 'the bits above 64 between the passes'),
    ("c = {{32{w_x[1]}}, w_x, w_d[63:32]};", "c = {{32{1'b0}}, w_x, w_d[63:32]};", 'the pass\'s sign'),
    ("if (m_k[5].q == 2'd1) nz <= w_d[31:0] == 32'd0;", "if (m_k[5].q == 2'd1) nz <= 1'b1;", 'smul, SEW 64: the bits below'),
    ("nz && w_d[30:0] == 31'd0;", "w_d[30:0] == 31'd0;", 'smul, SEW 64: those of the first pass'),
    ("w   = p64 ? 2'd2 : r_sew;", "w   = r_sew;", 'mul, SEW 64: the upper passes'),
    ("default: rc[q_f.x64 ? 62 : 30] = 1'b1;", "default: rc[30] = 1'b1;", 'smul, SEW 64: the half'),
    ("r_f.lq ? b & ~{{4{r_f.hm[1]}}, {4{r_f.hm[0]}}} : 8'd0;", "b & ~{{4{r_f.hm[1]}}, {4{r_f.hm[0]}}};", 'a pass that is not the last writes'),
    # ... the shifts
    ("a == 4'(16 - j) && (j != 0)", "a == 4'(16 - j) && (j > 1)", 'a shift by 15 bits'),
    ("if (q_op == SSHR && q_f.w1) a[3] = 1'b0;", "", 'vssrl, SEW 8: bit 3 of the amount'),
    ("sq_n = {o1[36], o1[5], o1[4]};", "sq_n = {o1[36], o1[4], o1[4]};", 'SEW 64: bit 5 of the amount'),
    ("sq_n = {o1[36], o1[5], o1[4]};", "sq_n = {o1[4], o1[5], o1[4]};", 'SEW 32: the second element\'s amount'),
    ("ma_n[d] |= {{2{q_sh & q_f.s2 & e & o3[8*d + 15]}},", "ma_n[d] |= {{2{q_sh & q_f.s2 & o3[8*d + 15]}},", 'a digit inside an element signed'),
    ("(q == 2'd2 & (hz[1] | hz[0] | hi[0][15]))", "(q == 2'd2 & (hz[1] | hz[0]))", 'SEW 64: a bit that fell out not seen'),
    ("return (g & rm[0]) | (g & (s | l) & rm[1])", "return (g & rm[0]) | (g & l & rm[1])", 'a shift to even: the bits below the half'),
    # ... N
    ("n_be = nn_v ? nn_be :", "n_be = nn_v ? '1 :", 'N\'s bytes'),
    ("nk.clip & (nk.s2 ? !(&p[15:7]) & (|p[15:7]) : |p[15:8])", "nk.clip & (nk.s2 ? !(&p[15:7]) & (|p[15:7]) : 1'b0)", 'vnclipu to SEW 8 does not saturate'),
    ("nk.clip & (nk.s2 ? !(&p[31:15]) & (|p[31:15])", "nk.clip & (nk.s2 ? !(&p[31:16]) & (|p[31:16])", 'vnclip to SEW 16: a value just too large'),
    ("w_sat <= nn_v ? |(nsat & nn_be)", "w_sat <= nn_v ? |nsat", 'vxsat from an element of N\'s not enabled'),
    ("nres = nk.own ? {n_o, n_o} : n_i;", "nres = {n_o, n_o};", 'a narrow result from this lane alone'),
    ("nres = (nr[63] ^ nr[62]) ? {1'b0, {63{1'b1}}} :", "nres = 1'b0 ? {1'b0, {63{1'b1}}} :", 'smul, SEW 64: does not saturate'),
    # W
    ("m_w ? m_t[5] : y_t;", "y_t;", 'the multiplier\'s tag'),
    ("w_v <= n_v;", "w_v <= y_v | m_w & |n_be | nn_v;", 'a product without enabled elements not reported'),
]
def run(i):
    a, b, w = MUT[i][:3]
    d = os.path.join(H, 'obj_dir_m%d' % i); shutil.rmtree(d, ignore_errors=True); os.makedirs(d)
    if S.count(a) != 1: shutil.rmtree(d); return i, 'NOT APPLIED %d' % S.count(a), w
    open(d + '/M4_VLANE.sv', 'w').write(S.replace(a, b))
    r = subprocess.run([os.path.join(H, 'run.sh'), '1'], capture_output=True, text=True, timeout=900,
                       env=dict(os.environ, RTL=d + '/M4_VLANE.sv', OBJ=d + '/obj', ASIC='1' if len(MUT[i]) > 3 and MUT[i][3] == 'asic' else ''))
    o = r.stdout + r.stderr
    s = 'detected' if r.returncode and ('ERROR cyc' in o or 'M4_VLANE: ' in o) else 'BUILD' if 'uops' not in o else 'NOT DETECTED'
    shutil.rmtree(d, ignore_errors=True)
    return i, s, w
L_ = [int(x) for x in sys.argv[1:]] or list(range(len(MUT)))
with ThreadPoolExecutor(int(os.environ.get('J', '4'))) as ex: res = sorted(ex.map(run, L_))
out = '\n'.join('%2d %-12s %s' % r for r in res)
out += '\n%d of %d detected\n' % (sum(s == 'detected' for _, s, _ in res), len(res))
print(out, end='')
if len(sys.argv) == 1: open(os.path.join(H, 'results.txt'), 'w').write(out)
