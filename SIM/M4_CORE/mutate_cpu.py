#!/usr/bin/env python3
#---------------------------------------------------------------------------
# mutate_cpu.py : bug injection into the memory side (M4_L2, M4_DMISS,
# M4_IMISS, the core's drain; Plan/P1.md S2.2)
#
#   ./mutate_cpu.py [n ...]   (all, or the numbers given)  -> results/mutate_cpu.txt
#
# As mutate_core.py (one textual change of a copy of RTL/CPU/M4 each), on
# M4_CPU with a 16 KB L2: the `wb` programs, some `mem` and `br` ones, the
# memory 0 to 40 cycles late and without any wait. A mutation of M4_L2 or
# M4_DMISS that the programs do not find is tried on its unit bench
# (SIM/M4_UNIT/M4_L2: a reset half way, the lines just used; M4_DMISS: races
# between a store and the eviction of its line, an L2 that answers at once).
# PERF: no value changes; DETECTED when the cycles on the same programs are more
# than the design's by 0.5 % (or the run fails).
# Every line of the result is to be read: grep NOT.
# Not here: an invalid way of the L2 not taken first (it costs a little), the
# turn between a load's and a store's line (a guard), M4_IMISS's answer after
# I_GAP whatever the miss (fetch asks again).
#---------------------------------------------------------------------------
import os, re, shutil, subprocess, sys
from concurrent.futures import ThreadPoolExecutor

HERE = os.path.dirname(os.path.abspath(__file__))
RTL = os.path.normpath(os.path.join(HERE, '../../RTL/CPU/M4'))
PROGS = [os.path.join(HERE, 's1/work/%s-%d.elf' % (k, i)) for k, n in (('wb', 20), ('mem', 5), ('br', 3)) for i in range(1, n + 1)]
L, D, I, C = 'M4_L2/M4_L2.sv', 'M4_DMISS/M4_DMISS.sv', 'M4_IMISS/M4_IMISS.sv', 'M4_CORE/M4_CORE.sv'
UNIT = {L: 'M4_L2', D: 'M4_DMISS'}
PERF = 'perf'
MUT = [
    # the L2
    (L, "hv[w] <= tq[w][TW+1] && tq[w][TW-1:0] == cur[PAW-1 -: TW];", "hv[w] <= tq[w][TW-1:0] == cur[PAW-1 -: TW];", 'L2: a hit on an invalid way'),
    (L, "hv[w] <= tq[w][TW+1] && tq[w][TW-1:0] == cur[PAW-1 -: TW];", "hv[w] <= tq[w][TW+1] && tq[w][TW-1:1] == cur[PAW-1 -: TW-1];", 'L2: a bit of the tag not compared'),
    (L, "assign vd = !hit && tq[vic][TW+1] && tq[vic][TW];", "assign vd = 1'b0;", 'L2: no victim written out'),
    (L, "assign vd = !hit && tq[vic][TW+1] && tq[vic][TW];", "assign vd = !hit && tq[vic][TW+1];", 'L2: clean victims written out too', PERF),
    (L, "tw = '0; tw_vd = 1'b1; tw_di = wr;", "tw = '0; tw_vd = 1'b1; tw_di = 1'b0;", 'L2: a line written stays clean'),
    (L, "tw = '0; tw_vd = 1'b1; tw_di = wr;", "tw = '0; tw_vd = 1'b1; tw_di = 1'b1;", 'L2: a fill is dirty', PERF),
    (L, "(st == S_DEC && !hit && !(eb_v && (!wr || vd)))", "(st == S_DEC && !hit && !(eb_v && vd))", 'L2: a read from memory beside the write out'),
    (L, "(st == S_DEC && !hit && !(eb_v && (!wr || vd)))", "(st == S_DEC && !hit && !(eb_v && !wr))", 'L2: a dirty victim into a full evict buffer'),
    (L, "eb_a <= {tq[vic][TW-1:0], cur[6 +: SI]};", "eb_a <= cur;", 'L2: the victim written to the new line\'s address'),
    (L, "S_WAIT: if (go) st <= vd ? S_COPY : S_FW;", "S_WAIT: if (go) st <= S_FW;", 'L2: the victim not copied after a wait'),
    (L, "if (m_bvalid && m_bready) eb_v <= 1'b0;", "if (m_wvalid && m_wready && m_wlast) eb_v <= 1'b0;", 'L2: the evict buffer free before the write\'s answer'),
    (L, "for (int b = 0; b < 4; b++) we[b] <= f_beat && cnt[1:0] == 2'(b);", "for (int b = 0; b < 4; b++) we[b] <= f_beat && cnt[1:0] == 2'(b) && cnt != 3'd7;", 'L2: the last word not written'),
    (L, "assign bw = bq[ps_w[2][1:0]];", "assign bw = bq[ps_w[1][1:0]];", 'L2: the bank chosen a cycle early'),
    (L, "assign p_n = st == S_INIT ? '0 : used(pq, way);", "assign p_n = '0;", 'L2: the PLRU bits not kept', PERF),
    (L, "if (st == S_INIT)                     begin tw = '1;", "if (st == S_INIT)                     begin tw = 8'h7f;", 'L2: a way not cleared by the walk'),
    (L, "r_d    <= (ps_v[2] && !ps_e[2]) ? ps_s[2] : src;", "r_d    <= src;", 'L2: the port of a hit\'s words from the request in hand'),
    # the D$'s miss handler
    (D, "assign ev_go = d_clr && f_vv && dq[f_way];", "assign ev_go = 1'b0;", 'D$: no dirty line written out'),
    (D, "assign ev_go = d_clr && f_vv && dq[f_way];", "assign ev_go = d_clr && f_vv;", 'D$: clean victims written out too', PERF),
    (D, "dm[d_clr ? f_line[6 +: SI] : x_pa[6 +: SI]] <= !d_clr;", "dm[d_clr ? f_line[6 +: SI] : x_pa[6 +: SI]] <= 1'b1;", 'D$: the dirty bit not cleared', PERF),
    (D, "if (d_clr ? f_way == WI'(w) : (x_wr && x_way == WI'(w)))", "if (d_clr ? f_way == WI'(w) : (x_wr && x_way == WI'(w) && x_be[0]))", 'D$: a store without its low byte leaves the line clean'),
    (D, "assign pick    = st == F_IDLE && !e_on && (ld_v || x_miss);", "assign pick    = st == F_IDLE && (ld_v || x_miss);", 'D$: the next line before the write out is done'),
    (D, "assign tw_v     = d_clr || (st == F_TAG && !cw_v);", "assign tw_v     = d_clr || st == F_TAG;", 'D$: the tag valid in the cycle of the last word\'s write'),
    (D, "assign x_lk    = x_v && !x_wr && !look && !tw_v && st != F_INIT;", "assign x_lk    = x_v && !x_wr && !tw_v && st != F_INIT;", 'D$: the store\'s look-up with the line\'s address'),
    (D, "assign x_lk    = x_v && !x_wr && !look && !tw_v && st != F_INIT;", "assign x_lk    = x_v && !x_wr && !look && st != F_INIT;", 'D$: the store\'s look-up beside a tag\'s write'),
    (D, "assign x_wr    = x_hit && !r_v;", "assign x_wr    = x_hit;", 'D$: a store beside a fill\'s word'),
    (D, "cw_be   <= r_v ? 8'hff : x_be;", "cw_be   <= 8'hff;", 'D$: a store writes the whole word'),
    (D, "assign tw_valid = st == F_TAG;", "assign tw_valid = 1'b1;", 'D$: the victim\'s way valid during the fill'),
    (D, "nw[st == F_INIT ? ini : f_line[6 +: SI]] <= st == F_INIT ? '0 : f_way + WI'(1);", "nw[st == F_INIT ? ini : f_line[6 +: SI]] <= '0;", 'D$: always way 0 filled', PERF),
    (D, "if (ev_go) begin e_line <= {f_vt, f_line[6 +: SI]};", "if (ev_go) begin e_line <= f_line;", 'D$: the victim written to the new line\'s address'),
    (D, "else if (e_q && e_kq == 3'd7)               wr_v <= 1'b1;", "else if (ev_go)                             wr_v <= 1'b1;", 'D$: the write out before its words are in the buffer'),
    (D, "if (cw_v) for (int b = 0; b < 8; b++) if (cw_be[b]) vm[", "if (cw_v && cw_be == 8'hff) for (int b = 0; b < 8; b++) if (cw_be[b]) vm[", 'D$: the copy of the data without the partial stores'),
    (D, "assign ld_done = st == F_DONE && f_ld;", "assign ld_done = st == F_DONE;", 'D$: a store\'s line answered as the load\'s', PERF),
    (D, "{f_line[6 +: SI], f_k}", "{f_line[6 +: SI], ~f_k}", 'D$: the fill\'s words in reverse'),
    # the I$'s
    (I, "if (r_v) icf_d <= {r_data, icf_d[127:64]};", "if (r_v) icf_d <= {icf_d[63:0], r_data};", 'I$: the two words swapped'),
    (I, "icf_addr <= {a[12:6], k[2:1]};", "icf_addr <= {a[12:6], 2'(k[2:1] + 2'd1)};", 'I$: the 16 bytes one place off'),
    (I, "assign rt_d      = {st == I_TAG, 1'b0, a[VA-1:12]};", "assign rt_d      = {1'b1, 1'b0, a[VA-1:12]};", 'I$: the way valid during the fill'),
    (I, "te <= te + 5'd1; st <= I_DONE;", "te <= te + 5'd1; st <= I_IDLE;", 'ITLB: no miss_done'),
    # the core's drain
    (C, "assign dr_v    = sq_rd != sq_cmt;", "assign dr_v    = sq_rd != sq_tail;", 'drain: a store not committed'),
    (C, "assign dr_data = sq_data[sq_rd[SQW-2:0]];", "assign dr_data = sq_data[sq_head[SQW-2:0]];", 'drain: the data of the oldest, not the next'),
    (C, "dr_p    <= dr_done;", "dr_p    <= dr_v && dr_take;", 'drain: the entry freed when taken'),
]


def cycles(exe, perf=False):
    rc, n = 0, 0
    for o in (['-mwait', '40'], ['-mwait', '0']):
        r = subprocess.run([exe, '-exit', 'pass'] + o + PROGS, capture_output=True, text=True, timeout=900)
        rc |= r.returncode
        n += sum(int(x) for x in re.findall(r'(\d+) cycles', r.stdout))
    return rc, n


def run(i, m):
    f, old, new, desc = m[:4]
    perf = len(m) > 4
    src = open(os.path.join(RTL, f)).read()
    if src.count(old) != 1:
        return i, 'NOT APPLIED', desc
    d = os.path.join(HERE, 'obj/mp%d' % i)
    shutil.rmtree(d, ignore_errors=True)
    shutil.copytree(RTL, os.path.join(d, 'M4'))
    open(os.path.join(d, 'M4', f), 'w').write(src.replace(old, new))
    env = dict(os.environ, M4_RTL=os.path.join(d, 'M4'), OBJ=os.path.join(d, 'obj'), L2='16384')
    b = [os.path.join(HERE, 'build_core.sh'), 'cpu']
    if subprocess.run(b, env=env, capture_output=True).returncode and subprocess.run(b, env=env, capture_output=True).returncode:
        return i, 'BUILD FAILED', desc
    try:
        rc, n = cycles(os.path.join(d, 'obj/VM4_CPU'))
    except subprocess.TimeoutExpired:
        return i, 'NOT DETECTED', desc + ' (the run did not end)'
    if perf and not rc:
        desc += ' (cycles %d, the design %d)' % (n, BASE)
        rc = n > BASE * 1.005
    if not rc and f in UNIT:
        rc = subprocess.run([os.path.join(HERE, '../M4_UNIT', UNIT[f], 'run.sh')], env=env, capture_output=True, timeout=900).returncode
        if rc:
            desc += ' [the unit bench]'
    shutil.rmtree(d, ignore_errors=True)
    return i, 'DETECTED' if rc else 'NOT DETECTED', desc


if __name__ == '__main__':
    os.makedirs(os.path.join(HERE, 'results'), exist_ok=True)
    rc, BASE = cycles(os.path.join(HERE, 'obj/cpu16/VM4_CPU'))
    if rc:
        sys.exit('the design fails (./run_cpu.sh first)')
    sel = [int(x) for x in sys.argv[1:]] or range(len(MUT))
    with ThreadPoolExecutor(max_workers=4) as ex:
        res = sorted(ex.map(lambda i: run(i, MUT[i]), sel))
    lines = ['%2d %-13s %s' % r for r in res]
    det = sum(1 for r in res if r[1] == 'DETECTED')
    lines.append('%d mutations, %d detected' % (len(res), det))
    out = '\n'.join(lines) + '\n'
    if not sys.argv[1:]:
        open(os.path.join(HERE, 'results/mutate_cpu.txt'), 'w').write(out)
    print(out, end='')
    sys.exit(0 if det == len(res) else 1)
