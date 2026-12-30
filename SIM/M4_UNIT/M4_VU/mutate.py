#!/usr/bin/env python3
# mutate.py : bug injection into M4_VSEQ (one textual change of a copy each; run.sh must FAIL)
#   ./mutate.py [n ...]   -> results.txt (all)
import os, shutil, subprocess, sys
from concurrent.futures import ThreadPoolExecutor
H = os.path.dirname(os.path.abspath(__file__))
S = open(os.path.join(H, '../../../RTL/CPU/M4/M4_VSEQ/M4_VSEQ.sv')).read()
MUT = [
    # F
    ("none  = in_xs || {1'b0, in_vst} >= in_vl;", "none  = in_xs || {1'b0, in_vst} > in_vl;", 'vstart = vl writes'),
    ("d.tf[b] = LB'(b) >= est[LB-1:0];", "d.tf[b] = 1'b1;", 'elements before vstart in its beat'),
    ("d.k0  = none ? '0 : est[VW-1:LB];", "d.k0  = '0;", 'vstart: the beats before it'),
    ("LB'(b) <= el1[LB-1:0];", "LB'(b) < el1[LB-1:0] || el1[LB-1:0] == '1;", 'vl: the last element'),
    ("d.vs2 = (in_mad && in_op[4]) ? in_vd : in_vs2;", "d.vs2 = in_vs2;", 'vmadd: the factor'),
    ("d.vs3 = (in_mad && in_op[4]) ? in_vs2 : in_vd;", "d.vs3 = in_vd;", 'vmadd: the addend'),
    ("2'd1:    d.x = {4{in_x[15:0]}};", "2'd1:    d.x = {2{in_x[31:0]}};", 'the scalar at SEW 16'),
    ("d.men = !in_vm && !km;", "d.men = !in_vm;", 'vmerge, vadc masked'),
    ("d.m1  = in_vm && in_op == MERGE && !in_xs;", "d.m1  = in_vm && in_op == MERGE;", 'vmv.x.s gives vs1'),
    ("d.u1  = !in_sx && !in_xs;", "d.u1  = 1'b0;", 'no hazard on vs1'),
    ("d.u2  = !d.m1;", "d.u2  = 1'b0;", 'no hazard on vs2'),
    ("d.u3  = in_op[4] && in_op != MUL && in_mad;", "d.u3  = 1'b0;", 'no hazard on vmadd\'s addend'),
    ("if (fn == 2'd1 && !pop) f[1] <= d;", "if (fn == 2'd1) f[0] <= d;", 'an instruction lost in F'),
    # S
    ("2'd0:    gend = kend || (&k[2:0]);", "2'd0:    gend = kend;", 'more than 128 compares: one word'),
    ("gbeg = k == c.k0 || mi(k, c.sew) == 6'd0;", "gbeg = k == c.k0;", 'the second word: the first one\'s enables left'),
    ("return i >> (3 + 3'(s));", "return '0;", 'the second word written to the first'),
    ("(h[i].mul ? (i <= 4 || mul)", "(h[i].mul ? (i <= 3 || mul)", 'the ALU takes a product a cycle early'),
    ("(h[i].mul ? (i <= 4 || mul)", "(h[i].mul ? (i <= 4)", 'the multiplier takes a product a cycle early'),
    ("(i <= 1 || (i <= 2 && mul))", "(i <= 1)", 'the multiplier takes a sum a cycle early'),
    ("(i <= 1 || (i <= 2 && mul))", "(mul && i <= 2)", 'the ALU takes a sum a cycle early'),
    ("(i <= 1 || (i <= 2 && mul))", "(i <= 2)", 'chaining a cycle late (cycles only)'),
    ("if (!mul && h[3].v && h[3].mul) hz = 1'b1;", "", 'two results in W'),
    ("for (int i = 1; i <= 3; i++) if (!mul && wr", "for (int i = 1; i <= 2; i++) if (!mul && wr && 1'b0", 'the ALU overtakes a product to the same register'),
    ("if (c.m0 && ph == P_BEAT && c0 != 4'd0) hz = 1'b1;", "if (c.m0 && ph == P_BEAT && c0 > 4'd1) hz = 1'b1;", 'the mask read a cycle early'),
    ("if (ph == P_OR && (cw != 3'd0 ||", "if (ph == P_OR && (cw > 3'd1 ||", 'the compare\'s bits read a cycle early'),
    ("(c.vd == 5'd0 && c0 != 4'd0)", "1'b0", 'a compare to v0 overtakes a product in the copy'),
    ("(mul || c0 <= 4'd6)", "1'b1", 'a sum to v0 forgets the product before it'),
    ("c0 <= mul ? 4'd8 : 4'd5;", "c0 <= 4'd5;", 'v0 from the multiplier'),
    ("u2 = ph != P_BEAT || c.u2;", "u2 = ph == P_BEAT && c.u2;", 'no hazard on vd of a compare'),
    ("wr = ph != P_BEAT || c.wr;", "wr = ph == P_BEAT && c.wr;", 'the mask\'s write not seen by those after it'),
    ("h[1].v <= go && wr;", "h[1].v <= c_v && wr;", 'a beat held up counted as given (cycles only)'),
    # E
    ("e_t  <= (k == c.k0 ? c.tf : '1) & (kend ? c.tl : '1);", "e_t  <= c.tf & (kend ? c.tl : '1);", 'vstart\'s bytes left out in every beat'),
    ("(!e_men || mb[i])", "1'b1", 'masks ignored'),
    ("m  = e_m1 ? '1 : e_mm ? mb : '0;", "m  = e_m1 ? '1 : mb;", 'a carry in without one'),
    ("o_en[g]  <= (e_and || e_or) ? 8'hFF : 8'(en >> ((8 * g) >> e_sew));", "o_en[g]  <= (e_and || e_or) ? 8'hFF : 8'(en);", 'lane 1 enabled as lane 0'),
    ("o_m[g]   <= 8'(m >> ((8 * g) >> e_sew));", "o_m[g]   <= 8'(m >> (8 * g));", 'lane 1\'s mask bits at SEW 16 up'),
    ("2'd2:    for (int i = 0; i < 2**KW; i++) if (e_k == KW'(i)) t[BB-1:0] |= BB'(vm0[BB/4*i +: BB/4]);", "2'd2:    for (int i = 0; i < 2**KW; i++) if (e_k == KW'(i)) t[BB-1:0] |= BB'(vm0[BB/4*(i%8) +: BB/4]);", 'SEW 32, LMUL 8: the mask of the upper registers'),
    ("x = e_and ? ~ca[64*g +: 64] :", "x = e_and ? '0 :", 'bits of elements not enabled cleared'),
    ("cb[64*g +: 64] & ca[64*g +: 64];", "cb[64*g +: 64];", 'old bits of other compares written'),
    ("(((8 * g) >> p[5].sew) + e) % BB", "((8 * g) + e) % BB", 'lane 1\'s compares at SEW 16 up'),
    ("else if (e_gb) ca[j] <= 1'b0;", "", 'the enables of the compare before'),
    ("if (w_v && !w_t[0] && w_vd == AW'(w)", "if (w_v && w_vd == AW'(w)", 'a mask\'s two steps seen in the copy'),
    ("(vm0[MW*w +: MW] & ~ca) | (cb & ca);", "(cb & ca);", 'the copy: bits of elements not enabled'),
    # vmv.x.s, idle
    ("2'd1:    r_d <= {{48{w_d[0][15]}}, w_d[0][15:0]};", "2'd1:    r_d <= {48'd0, w_d[0][15:0]};", 'vmv.x.s: the sign at SEW 16'),
    ("fl <= {fl[8:0], go};", "fl <= {6'd0, fl[2:0], go};", 'idle too early'),
]
def run(i):
    a, b, w = MUT[i]
    d = os.path.join(H, 'obj_dir_m%d' % i); shutil.rmtree(d, ignore_errors=True); os.makedirs(d)
    if S.count(a) != 1: shutil.rmtree(d); return i, 'NOT APPLIED %d' % S.count(a), w
    open(d + '/M4_VSEQ.sv', 'w').write(S.replace(a, b))
    r = subprocess.run([os.path.join(H, 'run.sh'), '1'], capture_output=True, text=True, timeout=900,
                       env=dict(os.environ, SEQ=d + '/M4_VSEQ.sv', OBJ=d + '/obj', NL='2'))
    o = r.stdout + r.stderr
    s = 'detected' if r.returncode and ('ERROR' in o or 'M4_VLANE: ' in o) else 'BUILD' if 'instructions' not in o else 'NOT DETECTED'
    shutil.rmtree(d, ignore_errors=True)
    return i, s, w
L_ = [int(x) for x in sys.argv[1:]] or list(range(len(MUT)))
with ThreadPoolExecutor(6) as ex: res = sorted(ex.map(run, L_))
out = '\n'.join('%2d %-12s %s' % r for r in res)
out += '\n%d of %d detected\n' % (sum(s == 'detected' for _, s, _ in res), len(res))
print(out, end='')
if len(sys.argv) == 1: open(os.path.join(H, 'results.txt'), 'w').write(out)
