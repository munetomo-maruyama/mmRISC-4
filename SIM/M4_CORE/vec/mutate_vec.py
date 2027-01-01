#!/usr/bin/env python3
#---------------------------------------------------------------------------
# mutate_vec.py : bug injection into the vector side's front end (P2 V1.3; Plan/P2.md 8.3): M4_VFE, its wiring in M4_CORE,
# the decoding, M4_SYS, M4_SER, CORE_CSR
#
#   ./mutate_vec.py [n ...]     -> ../results/mutate_vec.txt      PART=<file>: goes on where it was stopped (part.py)
#
# One textual change of a copy of RTL/CPU (M4 and CORE) each, then run_vec.sh's random programs with one seed on
# it, to the first failure. The sequencer and the lanes: SIM/M4_UNIT/M4_VU, M4_VLANE.
# Left out: rf0_ok taken off FK_VX's operand (M4_CORE): a killed half writes its operand 1 to 3 cycles after the
# restore, long before the entry is used again, and an entry begins without its operand (xr): nothing changes.
#---------------------------------------------------------------------------
import os, shutil, subprocess, sys
from concurrent.futures import ThreadPoolExecutor
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, '..'))
import part
RTL = os.path.normpath(os.path.join(HERE, '../../../RTL/CPU'))
V, C, Q, D, X, B, S = ['M4/M4_%s/M4_%s.sv' % (x, x) for x in ('VFE', 'CORE', 'SCHED', 'DECODE', 'SYS', 'ROB', 'SER')]
P, R = 'M4/M4_PKG/M4_PKG.sv', 'CORE/CORE_CSR/CORE_CSR.sv'
MUT = [
    # M4_VFE: the ring, restores and flushes
    (V, "assign tail_n = kf ? cp : kv ? ckt[kck]", "assign tail_n = kf ? cp : kv ? tail", 'a restore drops nothing'),
    (V, "assign tail_n = kf ? cp : kv", "assign tail_n = kv", 'a flush drops nothing'),
    (V, "tail + ptr_t'(d_v && d_cko);", "tail;", "a checkpoint's tail without the older one of its group"),
    (V, "tail + ptr_t'(d_v && d_cko);", "tail + ptr_t'(d_v);", "a checkpoint's tail with the younger one of its group"),
    (V, "< ptr_t'(NE - 1) && mt_rm;", "< ptr_t'(NE + 1) && mt_rm;", 'one too many in the queue'),
    (V, "if (ptr_t'(rp - ip) > ptr_t'(tail - ip)) rp <= tail;", "rp <= rp;", 'what was looked at of the dropped ones stays'),
    (V, "else if (kq2)      v_s <= vst_t'(b_st[rl]);\n", "\n", 'vl and vtype not taken back'),
    (V, "if (sv_q)    b_st[rl]   <= v_s;\n        else if", "if", "vsetvl's state not kept for a restore"),
    (V, "else if (go && !ok) bad <= 1'b1;", "", 'after an illegal one: it goes on'),
    (V, "bad <= bad && ptr_t'(rp - ip) < ptr_t'(tail - ip);", "bad <= bad;", 'an illegal one of a wrong path is not forgotten'),
    (V, "bad <= bad && ptr_t'(rp - ip) < ptr_t'(tail - ip);", "bad <= 1'b0;", 'an illegal one forgotten at the restore of a younger branch'),
    # the operands, the commit
    (V, "(!r0.x || xr[r0_e])", "1'b1", 'the operand not waited for'),
    (V, "if (d_v && q_f1 && tail[EW-1:0] == EW'(i)) xr[i] <= 1'b0;\n            else if", "if", 'an operand of the entry before taken for there'),
    (V, "if (h_v && ip != cp) begin", "if (h_v) begin", 'given before it has committed'),
    (V, "|i_d[63:VW+1]", "1'b0", 'a large AVL cut off'),
    (V, "{{59{h.vs1[4] && !h.iz}}, h.vs1}", "{{59{h.vs1[4]}}, h.vs1}", "a shift's constant sign-extended"),
    (V, "{{59{h.vs1[4] && !h.iz}}, h.vs1}", "{59'd0, h.vs1}", 'a constant not sign-extended'),
    # vmv.x.s
    (V, "xs_dr <= xs_b && !r_v;", "xs_dr <= 1'b0;", 'the value of a dropped vmv.x.s goes to the next'),
    (V, "fx_v <= r_v && !xs_dr && !(kq && ip == tail);", "fx_v <= r_v;", 'the half woken for a dropped one'),
    (V, "h.xs && !xs_s && !xs_b)", "h.xs && !xs_s)", 'the next vmv.x.s given while a dropped one is in the unit'),
    (V, "p.b0 ? (VW+1)'(|v_s.vl) :", "p.b0 ? (VW+1)'(1) :", 'vmv.s.x writes at vl 0'),
    # legality
    (V, "&& !v_s.vill && vst == '0;", "&& vst == '0;", 'vill not looked at'),
    (V, "&& !v_s.vill && vst == '0;", "&& !v_s.vill;", 'vstart not looked at'),
    (V, "(r_cfg || vz || r0_o)", "1'b1", 'vstart looked at before an older vset* has set it to 0'),
    (V, "ok = p.ok && !(p.v0 && p.nm) &&", "ok = p.ok &&", 'v0 written under a mask'),
    (V, "if (p.k2 && (vs2[2:0] & (p.n || p.ww ? lw : lm)) != 3'd0) ok = 1'b0;", "", 'vs2 not aligned'),
    (V, "if (p.k1 && !p.sx && (vs1[2:0] & lm)", "if (p.k1 && (vs1[2:0] & lm)", "a scalar's number taken for a register group"),
    (V, "if (p.kd && !p.cmp && (vd", "if (p.kd && (vd", 'a mask register has to be aligned'),
    (V, "if (p.cmp && vd != vs2 && (vd & ~{2'd0, lm}) == vs2) ok = 1'b0;", "", 'a mask inside vs2'),
    (V, "if (p.cmp && !p.sx && vd != vs1 && (vd & ~{2'd0, lm}) == vs1) ok = 1'b0;", "", 'a mask inside vs1'),
    (V, "lm = v_s.t[2] ? 3'd0 :", "lm = 1'b0 ? 3'd0 :", 'a fraction of LMUL taken for a group'),
    (V, "fm = {3{!vm || vs2 == 5'd0}};", "fm = 3'b111;", 'vmv.v.* with a vs2'),
    (V, "b.sew = p.mvr ? 2'd0 :", "b.sew =", 'vmv<n>r.v: elements of SEW'),
    # ... of what widens and narrows, extensions, M4_VPERM's (P2 V3)
    (V, "if ((p.w || p.n || p.wr) && v_s.t[4:3] == 2'd3) ok = 1'b0;", "if ((p.w || p.n) && v_s.t[4:3] == 2'd3) ok = 1'b0;", 'vwredsum at SEW 64'),
    (V, "if ((p.w || p.n) && v_s.t[2:0] == 3'd3) ok = 1'b0;", "", 'twice LMUL 8'),
    (V, "(p.n || p.ww ? lw : lm)", "(p.n ? lw : lm)", 'vwadd.wv: vs2 not aligned to twice LMUL'),
    (V, "(vd[2:0] & (p.w ? lw : lm))", "(vd[2:0] & lm)", 'a wide vd not aligned to twice LMUL'),
    (V, "if (p.w && !p.ww && (vs2 & ~{2'd0, lw}) == vd && (fr || (vs2[2:0] & lw) == 3'd0)) ok = 1'b0;", "", 'vs2 as the lower half of a wide vd'),
    (V, "(vs1 & ~{2'd0, lw}) == vd && (fr || (vs1[2:0] & lw) == 3'd0)", "(vs1 & ~{2'd0, lw}) == vd", 'vs1 as the upper half refused'),
    (V, "if (p.n && vd != vs2 && (vd & ~{2'd0, lw}) == vs2) ok = 1'b0;", "", 'a narrow vd as the upper half of vs2'),
    (V, "if (v_s.t[4:3] < p.e || ll < -4'sd3) ok = 1'b0;", "if (ll < -4'sd3) ok = 1'b0;", 'vzext: a source of less than 8 bits'),
    (V, "if ((vs2[2:0] & le) != 3'd0) ok = 1'b0;", "", 'vzext: vs2 not aligned'),
    (V, "(ll[3] || (vs2[2:0] & lm) != (lm & ~le))", "1'b1", 'vzext: the last part of vd refused'),
    (V, "if ((p.nd2 && vd == vs2) || (p.nd1 && vd == vs1)) ok = 1'b0;", "if (p.nd1 && vd == vs1) ok = 1'b0;", 'vslideup over its source'),
    (V, "if ((p.nd2 && vd == vs2) || (p.nd1 && vd == vs1)) ok = 1'b0;", "if (p.nd2 && vd == vs2) ok = 1'b0;", 'vrgather over its indices'),
    (V, "if (p.o1 && (vs1 & ~{2'd0, lm}) == vd) ok = 1'b0;", "", 'vcompress over its mask'),
    (V, "if (p.o2 && (vs2 & ~{2'd0, lm}) == vd) ok = 1'b0;", "", 'viota over its mask'),
    (V, "(lg < -5'sd3 || lg > 5'sd3 ||", "(lg < -5'sd3 ||", 'vrgatherei16: indices of LMUL 16'),
    (V, "|| (vd & ~{2'd0, l6}) == vs1)) ok", ")) ok", 'vrgatherei16: vd inside the indices'),
    (V, "|| (vs1 & ~{2'd0, lm}) == vd || (vd & ~{2'd0, l6})", "|| (vd & ~{2'd0, l6})", 'vrgatherei16: the indices inside vd'),
    (V, "b.vl  = p.mvr ? (VW+1)'({vs1[2:0], 5'd0}) + (VW+1)'(VLEN / 8) : p.b0 ?", "b.vl  = p.mvr ? (VW+1)'({vs1[2:0], 5'd0}) + (VW+1)'(VLEN / 8) : p.b0 || p.xs ?", 'vcpop.m of one element'),
    (V, "b.fx[5:3] = v_s.t[2:0] + 3'd3;", "b.fx[5:3] = {1'b0, v_s.t[1:0]} + 3'd3;", 'M4_VPERM: a fraction of LMUL'),
    (D, "(xi[19:15] == 5'd0 || xi[19:16] == 4'b1000)", "(xi[19:15] == 5'd0 || xi[19:15] == 5'd16)", 'vfirst.m gives no value'),
    (V, "else if (v_sat) vxsat <= 1'b1;", "else if (1'b0) vxsat <= 1'b1;", 'vxsat not set'),
    # vset*, the CSRs
    (V, "(r1 ? big : rd) || a > vmax", "(r1 && big) || a > vmax", 'rs1 x0: vl kept'),
    (V, "r.vill = vill;", "r.vill = 1'b0;", 'vill never set'),
    (V, "r.t    = vill ? 8'd0 : t;", "r.t    = t;", 'vtype kept when it is illegal'),
    (V, "else if (sv || v_z) begin vst <= '0; if", "else if (sv || v_z) begin if", 'vstart not set to 0'),
    (V, "&& vu_e && ls_e && !sv", "&& ls_e && !sv", 'the unit not waited for'),
    (P, "|| (t[2] && t[4:3] >= t[1:0]);", "|| (t[2] && t[4:3] > t[1:0]);", 'SEW over LMUL * 64 taken'),
    (X, "isv ? (vs == 2'b00 && !dm) || (wants && a[11]) :", "isv ? (wants && a[11]) :", 'the vector CSRs with VS off'),
    (X, "isv ? (vs == 2'b00 && !dm) || (wants && a[11]) :", "isv ? (vs == 2'b00 && !dm) :", 'vl written by a CSR instruction'),
    (X, ".vs_dirty(v_dirty || v_we)", ".vs_dirty(v_we)", 'a vector instruction does not make VS dirty'),
    (X, ".vs_dirty(v_dirty || v_we)", ".vs_dirty(v_dirty)", 'a vector CSR write does not make VS dirty'),
    (X, "assign vs_off = vs == 2'b00;", "assign vs_off = 1'b0;", 'VS off: vectors go on'),
    (R, "|| (mstatus_vs == 2'b11);", ";", 'SD without VS'),
    (S, "(!s_ve || v_e);", "1'b1;", 'a CSR of the vector state does not wait'),
    # the decoding, M4_CORE
    (D, "~(scc[0] & scc[1]) & ~(svv[0] & svv[1]);", "~(scc[0] & scc[1]);", 'two in a group'),
    (D, "& ~((svv[0] | svv[1]) & svv[2]);", ";", 'two in a group, the third slot'),
    (D, "(xi[31] && 9'(xi[19:15]) < v_max) ?", "xi[31] ?", "vsetivli: rd not limited to VLMAX"),
    (D, "u.use_rs1 = v_x || v_sy;", "u.use_rs1 = v_sy || v_cfg;", "a scalar operand not waited for"),
    (C, "|| dp[k].fk == FK_XV;", ";", "vmv.x.s's half does not wait for the value"),
    (C, "rf0_fk == FK_VX && rf0_ok && !k_v;", "rf0_fk == FK_VX && rf0_ok;", 'an operand of a load that missed'),
    (C, "iv_x   <= ex0_vv && !k_v;", "iv_x   <= ex0_vv;", 'the same a cycle later'),
    (C, "rf0_fk == FK_IF || rf0_fk == FK_VX}", "rf0_fk == FK_IF}", 'done by the operand\'s half'),
    (C, "ok = ok && (!(|d_isv) || vq_f1);", "", 'the full queue not looked at'),
    (C, "(vf_x && vf_xr == cq) ? vf_i : td_i", "td_i", "mtval of an illegal one"),
    (C, "(vf_x && vf_xr == cq) ? vf_i : td_i", "vf_x ? vf_i : td_i", "mtval: of an older instruction's trap"),
    (C, "{{(64-XIB){1'b0}}, e.imm[XIB-1:0]}", "{58'd0, e.imm[5:0]}", 'VLMAX cut to 6 bits'),
    (B, "2'(c[0] && hp[0].vc) + 2'(c[1] && hp[1].vc) + 2'(c[2] && hp[2].vc);", "2'(c[0] && hp[0].vc) + 2'(c[1] && hp[1].vc);", 'the third commit not counted'),
]

ENV, TAG = {}, 'mv'                    # (mutate_vls.py's)
def run_(i, m, unit=None):
    f, old, new, desc = m
    src = open(os.path.join(RTL, f)).read()
    if src.count(old) != 1:
        return i, 'NOT APPLIED', desc
    d = os.path.join(HERE, '../obj/%s%d' % (TAG, i))
    shutil.rmtree(d, ignore_errors=True)
    for k in ('M4', 'CORE'): shutil.copytree(os.path.join(RTL, k), os.path.join(d, k))
    open(os.path.join(d, f), 'w').write(src.replace(old, new))
    env = dict(os.environ, M4_RTL=os.path.join(d, 'M4'), CORE_RTL=os.path.join(d, 'CORE'), OBJ=os.path.join(d, 'obj'), **ENV)
    b = [os.path.join(HERE, '../build_core.sh'), 'cpu']
    if subprocess.run(b, env=env, capture_output=True).returncode and subprocess.run(b, env=env, capture_output=True).returncode:
        return i, 'BUILD FAILED', desc
    env.update(BIN=os.path.join(d, 'obj/VM4_CPU'), NOBUILD='1', J='2', FAST='1', OUT=os.path.join(d, 'out.txt'))
    r = subprocess.run([os.path.join(HERE, 'run_vec.sh')], env=env, capture_output=True, text=True, timeout=3000)
    n = [l for l in r.stdout.split('\n') if l.startswith('programs run')]
    rc = r.returncode
    if not rc and unit:
        rc = subprocess.run([os.path.join(HERE, '../../M4_UNIT', unit, 'run.sh')], env=env, capture_output=True, timeout=900).returncode
        if rc: desc += ' [the unit bench]'
    shutil.rmtree(d, ignore_errors=True)
    return i, 'DETECTED' if rc else 'NOT DETECTED', desc

run = part.keep(run_, os.path.abspath(__file__), RTL)

if __name__ == '__main__':
    subprocess.run([os.path.join(HERE, 'build.sh'), os.environ.get('NP', '40')], check=True, capture_output=True)
    sel = [int(x) for x in sys.argv[1:]] or range(len(MUT))
    with ThreadPoolExecutor(max_workers=int(os.environ.get('MJ', '4'))) as ex:
        res = []
        for r in ex.map(lambda i: run(i, MUT[i]), sel): res.append(r); print('%2d %-13s %s' % r, flush=True)
    det = sum(1 for r in res if r[1] == 'DETECTED')
    out = '\n'.join(['%2d %-13s %s' % r for r in res] + ['%d mutations, %d detected' % (len(res), det)]) + '\n'
    if not sys.argv[1:]:
        open(os.path.join(HERE, '../results/mutate_vec.txt'), 'w').write(out)
    print(out.split('\n')[-2])
    sys.exit(0 if det == len(res) else 1)
