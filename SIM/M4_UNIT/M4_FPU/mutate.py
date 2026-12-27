#!/usr/bin/env python3
# mutate.py : bug injection into M4_FMA, M4_FMUL, M4_FDS, M4_FMSC and their helpers (one textual change of a copy each; run.sh must FAIL)
#   ./mutate.py [n ...]   -> results.txt (all)
import os, shutil, subprocess, sys
from concurrent.futures import ThreadPoolExecutor
H = os.path.dirname(os.path.abspath(__file__))
R = os.path.normpath(os.path.join(H, '../../../RTL/CPU/M4'))
N = ['PKG', 'LZC', 'INC', 'FMUL', 'FMA', 'FMSC', 'FDS', 'FPU']
P, Z, I, U, A, M, D, T = ['M4_%s/M4_%s.sv' % (x, x) for x in N]
MUT = [
    # the package
    (P, "r.nan  = !box || (ones && !fz);", "r.nan  = (ones && !fz);", 'a value not boxed is no NaN'),
    (P, "r.ex   = {e[10:1], e[0] || ez};", "r.ex   = e;", 'a subnormal\'s exponent 0'),
    (P, "r.snan = box && ones && !fz && !fr[51];", "r.snan = box && ones && !fz;", 'a quiet NaN signals'),
    (P, "3'b000:  return g && (r || l);", "3'b000:  return g;", 'nearest even: ties away'),
    (P, "3'b100:  return g;", "3'b100:  return g && (r || l);", 'nearest away: ties to even'),
    (P, "3'b010:  return s && (g || r);", "3'b010:  return s && g;", 'down: the sticky part lost'),
    # the helpers
    (I, "if (i >= (1 << (l-1))) assign", "if (i > (1 << (l-1))) assign", 'the incrementer: a bit left out of the chain'),
    (U, "assign c2 = ((r3 & r4) | (r3 & r5) | (r4 & r5)) << 1;", "assign c2 = ((r3 & r4) | (r3 & r5)) << 1;", 'DSPs: a carry lost', 'fpga'),
    (U, "assign p22 = a[52:48] * b[50:34];", "assign p22 = a[51:48] * b[50:34];", 'DSPs: a\'s top bit lost', 'fpga'),
    (U, "a3 <= {2'd0, a_i} + {1'b0, a_i, 1'b0};", "a3 <= {2'd0, a_i} ^ {1'b0, a_i, 1'b0};", 'three times a without carries', 'asic'),
    (U, "b2[i] <= d == 2'd2;", "b2[i] <= d == 2'd2 && i != 13;", 'a digit of 2 lost', 'asic'),
    # M4_FMA
    (A, "k1 = i_one ? 13'd58 :", "k1 = i_one ? 13'd59 :", 'add: z a place too low'),
    (A, "assign iv_n = in_isg && iv[63];", "assign iv_n = iv[63];", 'an unsigned integer taken as negative'),
    (A, "{{32{in_isg && in_a[31]}}, in_a[31:0]}", "{{32{in_a[31]}}, in_a[31:0]}", 'uint32 sign extended'),
    (A, "(in_op == FO_NMSUB || in_op == FO_NMADD);", "(in_op == FO_NMADD);", 'fnmsub: the product\'s sign'),
    (A, "f1_s[7:0] > 8'd165) ? 8'd165 : f1_s[7:0];", "f1_s[7:0] > 8'd165) ? 8'd217 : f1_s[7:0];", 'z far below: the sticky bit lost'),
    (A, "assign z_far  = f1_s[12];", "assign z_far  = 1'b0;", 'z far above: the product\'s exponent'),
    (A, "(p_zero && !f1_fi) || z_far ?", "z_far ?", 'a zero product keeps its exponent'),
    (A, "(f1_x.zero && f1_y.inf) || ", "", '0 x infinity'),
    (A, "(pinf && f1_z.inf && sub && !anan)", "(pinf && f1_z.inf && sub)", 'NV of infinity less infinity with a NaN'),
    (A, "f2_st <= |al_x[52:0];", "f2_st <= |al_x[52:1];", 'the last sticky bit'),
    (A, "f2_st <= inj_st;", "f2_st <= 1'b0;", 'a divide without its remainder'),
    (A, "(in_v && !i_fi) ? ua.sig", "!i_fi ? ua.sig", 'an injection adds an old product'),
    (A, "? i == 0 : l[12:0] == 13'(i);", "? i == 0 : l[12:0] == 13'(i + 1);", 'the shift\'s limit one off'),
    (A, "({WW{!neg && f3_c.sub && !f3_st}} & WW'(f3_w1)) |", "({WW{!neg && f3_c.sub}} & WW'(f3_w1)) |", 'a difference with a sticky part: 1 too many'),
    (A, "f3_w1 <= lo1;", "f3_w1 <= lo0;", 'a difference 1 too small'),
    (A, "? f4_c.rm == 3'b010 : f4_s;", "? 1'b0 : f4_s;", 'an exact zero rounded down: + 0'),
    (A, "f4_c.fmt != FF_D && |sf[138:110], ", "1'b0, ", 'S: a part of the sticky bits'),
    (A, "f4_c.fmt == FF_H || &sf[152:140], ", "1'b1, ", 'tiny after rounding: ones not looked at'),
    (A, "tiny  = f5_tz && !(&f5_o && inc_u);", "tiny  = f5_tz;", 'tiny before rounding'),
    (A, "ovf   = ov0 || (ov1 && inc);", "ovf   = ov0;", 'an overflow by the rounding'),
    (A, "(f4_c.rm == 3'b011 && !sgn);", "f4_c.rm == 3'b011;", 'overflow upwards of a negative'),
    (A, "f4_c.fmt == FF_S ? {23'd0, {29{1'b1}}}", "f4_c.fmt == FF_S ? {24'd0, {28{1'b1}}}", 'S: the increment does not reach'),
    (A, "f4_c.nan ? {f4_c.nv, 4'd0}", "f4_c.nan ? {1'b1, 4'd0}", 'NV for every NaN'),
    # M4_FDS
    (D, "assign a3 = {3'd0, {m, 1'b0} & ~{u, 1'b0} | {u[54:0], 3'd0}};", "assign a3 = a2;", 'root: the third multiple'),
    (D, "| (u >> 2);", "| (u >> 1);", 'root: the digit\'s own weight'),
    (D, "cnt <= fmt == FF_D ? 5'd27", "cnt <= fmt == FF_D ? 5'd26", 'D: a digit less'),
    (D, "inj_st <= t != '0;", "inj_st <= t[59:3] != '0;", 'a small remainder lost'),
    (D, "(sq ? a.s && !a.zero : b.nan", "(sq ? a.s : b.nan", 'the root of -0'),
    (D, "inj_dz   <= !sq && b.zero && !a.inf", "inj_dz   <= !sq && b.zero", 'infinity / 0: DZ'),
    (D, "else if (kill) st <= D_IDLE;", "else if (kill && st != D_IT) st <= D_IDLE;", 'a kill while dividing'),
    (D, "default: if (ack) st <= D_IDLE;", "default: if (ack || t[0]) st <= D_IDLE;", 'a result that does not wait'),
    (D, "ex    <= ex - {2'd0, b.ex} + {7'd0, nz};", "ex    <= ex - {2'd0, b.ex};", 'a subnormal divisor'),
    # M4_FMSC
    (M, "far  = g1_sh[12] || g1_a.inf || g1_a.nan;", "far  = g1_sh[12];", 'infinity and NaN in H and S to integer'),
    (M, "g1_sh[6:0] > 7'd75) && !far) ? 7'd75", "g1_sh[6:0] > 7'd75) && !far) ? 7'd127", 'to integer: tiny values exact'),
    (M, "eq   = (g1_a.zero && g1_b.zero) ||", "eq   =", '-0 and +0 not equal'),
    (M, "(eq || lt)};         g2_fl[4] <= snan;", "(eq || lt)};         g2_fl[4] <= nan;", 'fleq signals for a quiet NaN'),
    (M, "if (nan) x = fp_pack", "if (g1_a.nan) x = fp_pack", 'fminm: b\'s NaN'),
    (M, "f == FF_H && i == 5'd2)", "f == FF_H && i == 5'd0)", 'fli.h 2^-16'),
    (M, "msk[i] = !g1_n[12] && (g1_n[11:0] > 12'(i));", "msk[i] = !g1_n[12] && (g1_n[11:0] >= 12'(i));", 'fround: the units\' place'),
    (M, "out_dfl = {4'd0, nx && g2_nx};", "out_dfl = {4'd0, nx};", 'fround: NX'),
    (M, "g2_rm  <= g1_mod ? 3'b001 : g1_rm;", "g2_rm  <= g1_rm;", 'fcvtmod: rounded'),
    (M, "(m_hi && (g1_sh < -13'sd20", "(m_hi && (g1_sh < -13'sd19", 'fcvtmod: the last place that counts'),
    (M, "2'b11:   ovf = g2_s ? mag[63] && (|mag[62:0] || inc) : ", "2'b11:   ovf = g2_s ? mag[63] : ", 'the least int64 overflows'),
    (M, "2'b01:   ovf = g2_s ? |mag || inc : &mag && inc;", "2'b01:   ovf = g2_s ? |mag : &mag && inc;", 'uint64: -0.6 rounded to -1'),
    (M, "x[8] = g1_a.snan;", "x[8] = g1_a.nan;", 'fclass: both NaN bits'),
]
MUT.append((Z, "g_l[l-1].v[2*i] ? g_l[l-1].c[2*i] :", "(g_l[l-1].v[2*i] && l != 3) ? g_l[l-1].c[2*i] :", 'the leading zeros: one level looks at the wrong half'))
def run(i):
    f, a, b, w = MUT[i][:4]
    d = os.path.join(H, 'obj_dir_m%d' % i); shutil.rmtree(d, ignore_errors=True)
    for n in N: shutil.copytree(os.path.join(R, 'M4_' + n), os.path.join(d, 'M4_' + n))
    p = os.path.join(d, f); t = open(p).read()
    if t.count(a) != 1: return i, 'NOT APPLIED %d' % t.count(a), w
    open(p, 'w').write(t.replace(a, b))
    r = subprocess.run([os.path.join(H, 'run.sh'), '1', '400000'], capture_output=True, text=True, timeout=900,
                       env=dict(os.environ, M4_RTL=d, OBJ=d + '/obj', FORM=MUT[i][4] if len(MUT[i]) > 4 else 'asic'))
    o = r.stdout + r.stderr
    s = 'BUILD' if 'seed' not in o else 'detected' if r.returncode and 'ERROR' in o else 'NOT DETECTED'
    shutil.rmtree(d, ignore_errors=True)
    return i, s, w
L_ = [int(x) for x in sys.argv[1:]] or list(range(len(MUT)))
with ThreadPoolExecutor(3) as ex: res = sorted(ex.map(run, L_))
out = '\n'.join('%2d %-12s %s: %s' % (i, s, os.path.basename(MUT[i][0]), w) for i, s, w in res)
out += '\n%d of %d detected\n' % (sum(s == 'detected' for _, s, _ in res), len(res))
print(out, end='')
if len(sys.argv) == 1: open(os.path.join(H, 'results.txt'), 'w').write(out)
