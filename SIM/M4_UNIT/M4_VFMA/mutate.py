#!/usr/bin/env python3
# mutate.py : bugs put into the trials M4_VFMA and M4_MAT one by one; each bench must find them (1 to 2 minutes)
import os, subprocess, sys, tempfile
from concurrent.futures import ThreadPoolExecutor
H = os.path.dirname(os.path.abspath(__file__)); T = H + '/../../../RTL/TRIAL/'
F = [("f4_st || |sf[LI-3:0]", "|sf[LI-3:0]"), ("f3_st <= f2_st", "f3_st <= 1'b0"), ("f2_st <= |al_x[P-1:0]", "f2_st <= |al_x[P-1:1]"),
     ("!f3_st}} & WW'(f3_w1)", "1'b1}} & WW'(f3_w1)"), ("f5_tz && !(f5_o && inc_u)", "f5_tz"), ("f5_gu, f5_r)", "f5_gu, 1'b0)"),
     ("f1_s > EW'(WW)", "f1_s > EW'(WW+1)"), ("|| (pinf && f1_z.inf && sub && !anan)", ""), ("f1_y.snan || f1_z.snan", "f1_y.snan"),
     ("{3{!z.ex[4]}}", "3'b111"), ("? f4_c.rm == 3'b010 : f4_s", "? f4_c.rm == 3'b011 : f4_s"), ("neg ? f3_c.zs : f3_c.ps", "f3_c.ps"),
     ("&& &f5_f;", "&& &f5_f[P-2:1];"), ("&& !f1_i) || z_far", "&& !f1_i)"), ("f5_rm == 3'd5 && nx", "1'b0"), ("f2_c.sps <= pinf ? f1_ps : f1_zs", "f2_c.sps <= f1_ps"),
     ("{WW{fb}} & MB", "{WW{fb}} & MH"), ("e[0] || ez}", "e[0]}"),
     # to an integer
     ("f2_c.far <= z_far", "f2_c.far <= 1'b0"), ("inc ^ (f5_toi & f5_s)", "inc"), ("^ {DW{f4_s}}", "^ {DW{1'b0}}"), ("(f4_c.toi & sf[LI-1])", "1'b0"), ("(f4_c.toi & sf[LI-2])", "1'b0"),
     ("f5_ob && (f5_o0 || inc)", "f5_ob && f5_o0"), ("f5_ob || (f5_o1 && inc)", "f5_ob"), ("f5_ob || f5_o0 || inc :", "f5_ob || f5_o0 :"), ("f5_ob && f5_o1 && inc)", "1'b0)"),
     ("(f5_s && !f5_nan)", "f5_s"), ("nx && !iov", "nx"), ("f4_c.far || f4_c.nan || f4_c.inf", "f4_c.far || f4_c.nan"), ("bias(in_fx) + EW'(DW)", "bias(2'd0) + EW'(DW)"), ("in_fd != FH && !in_toi", "in_fd != FH")]
A = [("!in_ua & in_a", "in_a"), ("k < i; k++) d[k]", "k < i - 1; k++) d[k]"), ("d[i-1];", "d[0];"), ("? 7'b0010000", "? 7'b0100000"), ("(c[1] ? 7'b0000101", "(1'b0 ? 7'b0000101"),
     (": 7'b0100000;", ": 7'b0000000;"), ("c <= rc[i];", "c <= {1'b0, rc[i][0]};"), ("N/4 * rd_q + j", "N/4 * rd_q + (j ^ 1)"), ("if (!rst_n) rd <= 1'b0;\n        else        rd <= rd_v", "if (!rst_n) rd <= 1'b0;\n        else        rd <= 1'b0")]
L = [('M4_VFMA', a) for a in F] + [('M4_MAT', a) for a in A]
def run(k):
    b, (x, y) = L[k]; t = open(T + b + '.sv').read()
    if x not in t: return 'NOT FOUND IN THE SOURCE'
    with tempfile.TemporaryDirectory() as d:
        open(d + '/r.sv', 'w').write(t.replace(x, y, 1))
        r = subprocess.run([H + '/../' + b + '/run.sh', '1000000'], env=dict(os.environ, RTL=d + '/r.sv', OBJ=d + '/o', FORM='fpga', SEEDS='1'), capture_output=True, text=True)
        return 'detected' if r.returncode == 1 and 'ERROR' in r.stdout else 'NOT DETECTED' if r.returncode == 0 else 'BUILD'
with ThreadPoolExecutor(int(os.environ.get('JOBS', 5))) as p: R = list(p.map(run, range(len(L))))
with open(H + '/results.txt', 'w') as f:
    for k, r in enumerate(R):
        s = f'{k:3d} {L[k][0]:8s} {r:13s} {L[k][1][0]!r} -> {L[k][1][1]!r}'; f.write(s + '\n')
        if r != 'detected': print(s)
    s = f"{R.count('detected')} of {len(R)} detected"; f.write(s + '\n'); print(s)
