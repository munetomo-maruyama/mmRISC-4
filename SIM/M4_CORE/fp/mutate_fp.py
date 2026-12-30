#!/usr/bin/env python3
#---------------------------------------------------------------------------
# mutate_fp.py : bug injection into floating point's part of the core (Plan/P1.md 8.32): M4_FPC, the wiring in
# M4_CORE, M4_SCHED's d_fw, the decoding, the second renaming
#
#   ./mutate_fp.py [n ...]     -> ../results/mutate_fp.txt
#
# One textual change of a copy of RTL/CPU (M4 and CORE) each, then run_fp.sh's random programs with one seed on
# it, to the first failure. The units themselves: SIM/M4_UNIT/M4_FPU/mutate.py.
#
# Not in the list, as no program can tell: the kill of a dropped uop in M4_FMA's and M4_FMSC's pipes, in RF before them,
# and of a dropped load's write (nothing is dispatched for 10 cycles after a restore or a flush, measured; a dropped uop is
# through after 8, so its register, its ROB entry and its queue entry are not in use again yet); hla, the place made
# for a divide (without it the divide waits until the ROB is full and M4_FMA idle: slower only)
#---------------------------------------------------------------------------
import os, shutil, subprocess, sys
from concurrent.futures import ThreadPoolExecutor
HERE = os.path.dirname(os.path.abspath(__file__))
RTL = os.path.normpath(os.path.join(HERE, '../../../RTL/CPU'))
F, C, Q, D, N, X, B = ['M4/M4_%s/M4_%s.sv' % (x, x) for x in ('FPC', 'CORE', 'SCHED', 'DECODE', 'RENAME', 'SYS', 'ROB')]
I, P = 'CORE/CORE_DEC/CORE_DEC.sv', 'M4/M4_PKG/M4_PKG.sv'
MUT = [
    # M4_FPC: the queue
    (F, "ini_w <= {{NW-1{ini && !ini2}}, ini};", "ini_w <= '0;", 'the register file not written after a reset (its XOR copies disagree)'),
    (F, "return kf || (kv && (r - kr - RW'(1)) < knb);", "return kf;", 'a restore drops nothing here'),
    (F, "return kf || (kv && (r - kr - RW'(1)) < knb);", "return kv && (r - kr - RW'(1)) < knb;", 'a flush drops nothing here'),
    (F, "return kn(r) || rp_f || (rp_v && (r - rp_r - RW'(1)) < rp_nb);", "return kn(r);", "a grant in the restore's cycle stays"),
    (F, "v_n[i] = v[i] & ~gnta[i] & ~gntb[i] & ~kn(q[i].rob);", "v_n[i] = v[i] & ~gnta[i] & ~gntb[i];", 'dropped entries stay in the queue'),
    (F, "rb = rq & ~pa & ~(ds & {EF{dsb}});", "rb = rq & ~pa;", 'a second divide goes'),
    (F, "gnta[i] = ra[i] & ~(|(O[i] & ra));", "gnta[i] = ra[i] & ~(|(O[i] & ra & EF'(16'hffff)));", 'port A: the age of the last two entries not looked at'),
    (F, "gntb[i] = rb[i] & ~(|(O[i] & rb));", "gntb[i] = rb[i] & ~(|(O[i] & rb & EF'(16'hffff)));", 'port B: the same'),
    (F, "r = r | (wv[w] && wt[w] == d_src[k][s]);", "r = r;", 'a wake in the dispatch cycle lost'),
    (F, "if (d_wr[m] && d_dst[m] == d_src[k][s]) r = 1'b0;", "if (1'b0) r = 1'b0;", 'an older slot\'s result taken as there'),
    (F, "srdy[k][s] = r | ~d_use[k][s];", "srdy[k][s] = r;", 'waits for a source that is not used'),
    (F, "niw[b] = niw[b] | (d_fk[k] == FK_IF);", "niw[b] = 1'b0;", 'the integer operand not waited for'),
    (F, "& ~(iw[i] & ~(i_v && i_idx == FIW'(i)));", "& ~(iw[i] & ~i_v);", 'any integer operand is this one'),
    (F, "if (i_v && i_idx == FIW'(b*EB + e)) iw[b*EB + e] <= 1'b0;", "", 'the integer operand is there for a cycle only'),
    (F, "(al[c*EB + f] & older[b][c]);", "1'b0;", 'no age within a group'),
    (F, "else if (al[c*EB + f])  O[b*EB + e][c*EB + f] <= 1'b0;", "", "an entry's old age stays with the new uop"),
    (F, "if (wv[w]) rt_n[wt[w]] = 1'b1;", "if (wv[w] && w != 2) rt_n[wt[w]] = 1'b1;", "a load's register never ready"),
    (F, "if (d_wr[k]) rt_n[d_dst[k]] = 1'b0;", "if (d_wr[k] && k != 1) rt_n[d_dst[k]] = 1'b0;", "slot 1's destination ready at once"),
    (F, "b_f1[b] <= d_tk ? f1 : f0;", "b_f1[b] <= f0;", 'the room as before this dispatch'),
    # the operands
    (F, "h[0] = av[5] && at[5].wr && at[5].dst == ra[r];", "h[0] = 1'b0;", "M4_FMA's last stage not bypassed"),
    (F, "h[1] = bv[2] && bt[2].wr && bt[2].dst == ra[r];", "h[1] = 1'b0;", "M4_FMSC's last stage not bypassed"),
    (F, "h[2 + w] = w_v[w] && w_t[w] == ra[r];", "h[2 + w] = 1'b0;", 'what is being written not bypassed'),
    (F, "oa[0] <= fa.fk == FK_IF ? ifd[fai] : op[0];", "oa[0] <= op[0];", 'fcvt from an integer: an FP register'),
    (F, "ob[0] <= fb.fk == FK_IF ? ifd[fbi] : fb.use_[0]", "ob[0] <= fb.use_[0]", 'fmv from an integer: no operand'),
    (F, "fb.use_[0] ? op[3] : 64'(fb.src[0]);", "op[3];", "fli: a register's value"),
    (F, "if (b != w) wx[w] = wx[w] ^ wb[b][w];", "if (b != w && b != 2) wx[w] = wx[w] ^ wb[b][w];", "the registers: the load's bank left out of a write"),
    (F, "assign w_tn = {l_tn, bt[2].dst, at[5].dst};", "assign w_tn = {l_t, bt[2].dst, at[5].dst};", "a load's write: the banks of the register before"),
    # the pipes
    (F, "if (ds_go && !dk) av[2] <= 1'b1;", "if (ds_go && !dk) av[1] <= 1'b1;", "a divide's result a cycle late"),
    (F, "ds_go <= ds_rdy && !fma_v && !ds_go && !dk;", "ds_go <= ds_rdy && !ds_go && !dk;", 'a divide into a place that is taken'),
    (F, "assign dk      = dsb && kn(dt.rob);", "assign dk      = 1'b0;", 'a dropped divide goes on'),
    (F, "ds_v  <= fb_v && fb_ds && !yk(fb.rob);", "ds_v  <= fb_v && fb_ds;", 'a divide dropped in RF goes on'),
    (F, "else if (fb_v && fb_ds)                        dsb <= !yk(fb.rob);", "", 'a divide dropped in RF: busy for ever'),
    # wakes, writes, completion
    (F, "assign wv = {l_v, bv[0] && bt[0].wr, av[3] && at[3].wr};", "assign wv = {l_v, bv[0] && bt[0].wr, av[2] && at[2].wr};", "M4_FMA's wake a cycle early (the tag's not)"),
    (F, "assign wt = {l_t, bt[0].dst, at[3].dst};", "assign wt = {l_t, bt[1].dst, at[3].dst};", "M4_FMSC's wake: another tag"),
    (F, "assign x0_v   = bv[1] && bt[1].fi;", "assign x0_v   = bv[0] && bt[0].fi;", 'FP to integer: announced a cycle early'),
    (F, "assign x0_idx = bt[1].ix;", "assign x0_idx = bt[2].ix;", 'FP to integer: another entry announced'),
    (F, "assign x1_v   = fb_v && fb.st;", "assign x1_v   = 1'b0;", "a store's data never announced"),
    (F, "assign c_v   = {bv[2] && !bt[2].fi, av[5]};", "assign c_v   = {bv[2], av[5]};", 'FP to integer: done before its integer half'),
    (F, "assign c_rob = {bt[2].rob, at[5].rob};", "assign c_rob = {bt[1].rob, at[5].rob};", "M4_FMSC's completion: another uop's"),
    (F, "if (bv[3] && bt[3].fi) fid[bt[3].ix[2:0]] <= msc_q;", "if (bv[3] && bt[3].fi) fid[bt[2].ix[2:0]] <= msc_q;", 'FP to integer: the value to another entry'),
    (F, "fsd[ub.sq]        <= ob[1];", "fsd[fb.sq]        <= ob[1];", "a store's data to another entry"),
    # the flags
    (F, "if (av[6]) fla[at[6].rob] <= fma_qfl;", "if (av[6]) fla[at[5].rob] <= fma_qfl;", "M4_FMA's flags: another uop's"),
    (F, "if (bv[3]) flb[bt[3].rob] <= msc_qfl;", "if (bv[3] && !bt[3].fi) flb[bt[3].rob] <= msc_qfl;", "FP to integer: no flags"),
    (F, "a = cmt_p + RW'(k);", "a = cmt_p;", "every slot: the first one's flags"),
    (F, "ff_set <= cf[0] | cf[1] | cf[2];", "ff_set <= cf[0] | cf[1];", "the third slot's flags lost"),
    (F, "ff_dirty <= cd || (|cf);", "ff_dirty <= |cf;", 'FS not dirty by a register written'),
    (F, "ff_dirty <= cd || (|cf);", "ff_dirty <= cd;", 'FS not dirty by flags'),
    # M4_CORE
    (C, "fst_ps[b] = fst_q.ps[b] & ds_v;", "fst_ps[b] = fst_q.ps[b];", 'an empty DS after a restore put into the queue'),
    (C, "ok = ok && (!(|fst_q.ps[b]) || fq_f1[b]);", "ok = ok;", 'dispatch into a full bank'),
    (C, "d_fw[k]  = dp[k].fst || dp[k].fk == FK_FI ||", "d_fw[k]  = dp[k].fk == FK_FI ||", "a store does not wait for its FP data"),
    (C, "d_fw[k]  = dp[k].fst || dp[k].fk == FK_FI ||", "d_fw[k]  = dp[k].fst ||", 'FP to integer: the value not waited for'),
    (C, "ex0_fv <= rf_v[0] && rf0_fk == FK_IF && rf0_ok && !k_v;", "ex0_fv <= rf_v[0] && rf0_fk == FK_IF && rf0_ok;", 'integer to FP: an operand of a load that missed'),
    (C, "if_v   <= ex0_fv && !k_v;", "if_v   <= ex0_fv;", 'integer to FP: the same a cycle later'),
    (C, "rf0_xk != X_NONE || rf0_fk == FK_IF ||", "rf0_xk != X_NONE ||", 'integer to FP: done by the integer half'),
    (C, "fl_v <= o_v && o_ok && (|o_tag.fs) && !(flush || rp_f || o_rk);", "fl_v <= o_v && (|o_tag.fs) && !(flush || rp_f || o_rk);", "a load's data written although it missed"),
    (C, "{16{!o_tag.fs[1]}}, 16'd0}", "{16{1'b0}}, 16'd0}", 'flh: boxed as a single'),
    (C, "lr.size & {2{lr.fp}}", "lr.size", 'integer loads taken as FP ones'),
    (C, "{sd_d & {64{sr.fp}}, 128'd0}", "{sd_d, 128'd0}", "an integer store ORed with FP data"),
    (C, "{!(fo_fma(dp[k].fop) || fo_fds(dp[k].fop)), fo_fma(dp[k].fop) || fo_fds(dp[k].fop)}", "{!fo_fma(dp[k].fop), fo_fma(dp[k].fop)}", "a divide's flags read from M4_FMSC's"),
    (C, "disp_old[k]   = fds_wr[k] ? TAGW'(fds_old[k]) : ds_old[k];", "disp_old[k]   = ds_old[k];", 'the FP register freed: another'),
    (C, ".cmt_wr(cmt_v & cmt_wr & cmt_fp),", ".cmt_wr(cmt_v & cmt_wr),", 'integer writes committed into the FP map'),
    (C, ".cmt_wr(cmt_v & cmt_wr & ~cmt_fp),", ".cmt_wr(cmt_v & cmt_wr),", 'FP writes committed into the integer map'),
    (C, ".free_ok(free_ok), .adv_ok(ffree_ok), .one_o", ".free_ok(free_ok), .adv_ok(1'b1), .one_o", 'the integer renaming goes on without FP registers'),
    (C, ".cmt_v(cmt_v & ~{W{flush}}), .cmt_wf", ".cmt_v(3'b111), .cmt_wf", 'flags of what does not commit'),
    # M4_SCHED, M4_RENAME, M4_SYS, the decoding
    (Q, "| (fw[i] & (i < EA || (i >= MB && SPLIT", "| (fw[i] & ((i >= MB && SPLIT", 'queue 0 does not wait for the FP side'),
    (Q, "& ~allocd[MB + e] & ~fw[MB + e];", "& ~allocd[MB + e];", "an FP store's first grant taken as with its data"),
    (N, "localparam int A0  = FP ? 0 : 1;", "localparam int A0  = 1;", "f0 not in the checkpoints"),
    (N, "if (!FP) rat_n[0] = '0;", "rat_n[0] = '0;", 'f0 not renamed'),
    (X, "assign fs_off = fs == 2'b00;", "assign fs_off = 1'b0;", 'FS off: FP goes on'),
    (X, ".fs_dirty(ff_dirty)", ".fs_dirty(1'b0)", 'FS never dirty'),
    (D, "l_fp_rm == 3'd5 || l_fp_rm == 3'd6 ||", "l_fp_rm == 3'd5 ||", 'the static mode 6 taken'),
    (D, "(l_fp_rm == 3'd7 && frm >= 3'd5)", "(l_fp_rm == 3'd7 && frm == 3'd7)", 'frm 5 and 6 taken'),
    (D, "u.fp_rm = l_fp_rm == 3'd7 ? frm : l_fp_rm;", "u.fp_rm = l_fp_rm;", 'the dynamic mode not resolved'),
    (I, "rs2[1:0] == insn[26:25]) illegal", "1'b0) illegal", 'fcvt from a format to itself'),
    (I, "if ((rs2[4:1] != 4'd0) || (funct3 != 3'b000)) illegal = 1'b1;", "if (funct3 != 3'b000) illegal = 1'b1;", 'fmv.x with an rs2'),
]

def run(i, m):
    f, old, new, desc = m
    src = open(os.path.join(RTL, f)).read()
    if src.count(old) != 1:
        return i, 'NOT APPLIED', desc
    d = os.path.join(HERE, '../obj/mf%d' % i)
    shutil.rmtree(d, ignore_errors=True)
    for k in ('M4', 'CORE'): shutil.copytree(os.path.join(RTL, k), os.path.join(d, k))
    open(os.path.join(d, f), 'w').write(src.replace(old, new))
    env = dict(os.environ, M4_RTL=os.path.join(d, 'M4'), CORE_RTL=os.path.join(d, 'CORE'), OBJ=os.path.join(d, 'obj'))
    b = [os.path.join(HERE, '../build_core.sh'), 'cpu']
    if subprocess.run(b, env=env, capture_output=True).returncode and subprocess.run(b, env=env, capture_output=True).returncode:
        return i, 'BUILD FAILED', desc
    env.update(BIN=os.path.join(d, 'obj/VM4_CPU'), NOBUILD='1', J='2', FAST='1', OUT=os.path.join(d, 'out.txt'))
    r = subprocess.run([os.path.join(HERE, 'run_fp.sh')], env=env, capture_output=True, text=True, timeout=3000)
    n = [l for l in r.stdout.split('\n') if l.startswith('programs run')]
    shutil.rmtree(d, ignore_errors=True)
    return i, 'DETECTED' if r.returncode else 'NOT DETECTED', desc

if __name__ == '__main__':
    subprocess.run([os.path.join(HERE, 'build.sh'), os.environ.get('NP', '60')], check=True, capture_output=True)
    sel = [int(x) for x in sys.argv[1:]] or range(len(MUT))
    with ThreadPoolExecutor(max_workers=4) as ex:
        res = []
        for r in ex.map(lambda i: run(i, MUT[i]), sel): res.append(r); print('%2d %-13s %s' % r, flush=True)
    det = sum(1 for r in res if r[1] == 'DETECTED')
    out = '\n'.join(['%2d %-13s %s' % r for r in res] + ['%d mutations, %d detected' % (len(res), det)]) + '\n'
    if not sys.argv[1:]:
        open(os.path.join(HERE, '../results/mutate_fp.txt'), 'w').write(out)
    print(out.split('\n')[-2])
    sys.exit(0 if det == len(res) else 1)
