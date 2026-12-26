#!/usr/bin/env python3
# mutate.py : bug injection into M4_CLINT, M4_PLIC, M4_MMIO (one textual change of a copy each; run.sh must FAIL)
#   ./mutate.py [n ...]   -> results.txt (all)
import os, shutil, subprocess, sys
from concurrent.futures import ThreadPoolExecutor
H = os.path.dirname(os.path.abspath(__file__))
R = os.path.normpath(os.path.join(H, '../../../RTL/CPU/M4'))
C, L, M = ['M4_%s/M4_%s.sv' % (x, x) for x in ('CLINT', 'PLIC', 'MMIO')]
MUT = [
    (C, "timer <= mtime >= cmp;", "timer <= mtime > cmp;", 'the timer a step late'),
    (C, "timer <= mtime >= cmp;", "timer <= mtime == cmp;", 'the timer for one step only'),
    (C, "cmp <= '1; mtime", "cmp <= '0; mtime", 'mtimecmp 0 after a reset'),
    (C, "if (tick == 32'(TICK - 1))", "if (tick == 32'(TICK))", 'mtime too slow'),
    (C, "if (we && h_s && be[0])", "if (we && h_s)", 'msip written by another byte'),
    (C, "if (we && h_c && be[b])", "if (we && h_c)", 'mtimecmp: the bytes not looked at'),
    (C, "if (we && h_t && be[b])", "if (1'b0)", 'mtime not writable'),
    (C, "({64{h_s}} & 64'(msip)) |", "", 'msip reads 0'),
    (C, "13'(16'hBFF8 >> 3);", "13'(16'hBFF0 >> 3);", 'mtime at another address'),
    (L, "assign w    = hf ? d[63:32] : d[31:0];", "assign w    = d[31:0];", 'a write to an odd word takes the low half'),
    (L, "assign wr   = we && (hf ? be[4] : be[0]);", "assign wr   = we;", 'a write of other bytes'),
    (L, "assign c    = h_en ? a[7] : a[12];", "assign c    = a[12];", 'the enables of context 1'),
    (L, "for (int i = 1; i <= NS; i++) if (s == 5'(i)) r = r | 32'(pr[i]);", "for (int i = 1; i < NS; i++) if (s == 5'(i)) r = r | 32'(pr[i]);", 'the last priority reads 0'),
    (L, "pr[i] > th[x]", "pr[i] >= th[x]", 'the threshold itself goes through'),
    (L, "if (pend[i] && en[x][i] &&", "if (pend[i] &&", 'a source not enabled'),
    (L, "if (i >= 1 && i <= NS) if (pend[i]", "if (i >= 1 && i < NS) if (pend[i]", 'the last source never'),
    (L, "ti[k] = tp[2*k + 1] > tp[2*k] ?", "ti[k] = tp[2*k + 1] >= tp[2*k] ?", 'equal priorities: the higher number'),
    (L, "tp[k] = tp[2*k + 1] > tp[2*k] ? tp[2*k + 1] : tp[2*k];", "tp[k] = tp[2*k];", 'the highest priority lost'),
    (L, "if (src[i] && rdy[i])", "if (src[i])", 'the gateway does not wait for the completion'),
    (L, "begin pend[i] <= 1'b1; rdy[i] <= 1'b0; end", "begin pend[i] <= 1'b1; end", 'the gateway never closes'),
    (L, "if (rd && h_cx && a[2:0] == 3'd4 && best[c] == 5'(i)) pend[i] <= 1'b0;", "if (rd && h_cx && best[c] == 5'(i)) pend[i] <= 1'b0;", 'a read of the threshold claims'),
    (L, "a[2:0] == 3'd4 && best[c] == 5'(i)) pend[i] <= 1'b0;", "a[2:0] == 3'd4 && best[0] == 5'(i)) pend[i] <= 1'b0;", 'context 1 claims what is context 0\'s'),
    (L, "a[2:0] == 3'd4 && best[c] == 5'(i)) pend[i] <= 1'b0;", "1'b0) pend[i] <= 1'b0;", 'a claim leaves it pending'),
    (L, "w == 32'(i) && en[c][i]) rdy", "w == 32'(i)) rdy", 'a completion of a source not enabled'),
    (L, "if (wr && h_cx && hf && w == 32'(i)", "if (wr && h_cx && hf && w[4:0] == 5'(i)", 'a completion: 5 bits of it'),
    (L, "if (wr && h_en) en[c]", "if (wr && h_en) en[0]", 'the enables of context 1 written into 0'),
    (L, "assign irq = {|best[1], |best[0]};", "assign irq = {|best[0], |best[1]};", 'the contexts crossed'),
    (L, "ti[k] = {3'(k - M), mi[x][k - M]};", "ti[k] = {3'(k - M), 2'd0};", 'the tree\'s registers: the low bits of the number lost'),
    (L, "mp <= mp_n; mi <= mi_n;", "mp <= mp_n; if (we) mi <= mi_n;", 'the tree\'s registers: a number not of its priority'),
    (M, "X_IN:    st <= X_END;", "X_IN:    st <= c_we ? X_IDLE : X_END;", 'a write never done'),
    (M, "if (st == X_IN)   rq   <= r_cl ? cq : pq;", "if (st == X_IN)   rq   <= cq;", 'the PLIC reads as the CLINT'),
    (M, ".we(st == X_IN && r_cl && c_we)", ".we(st == X_IN && c_we)", 'the CLINT takes the PLIC\'s writes'),
    (M, "(h_cl || h_pl) ? X_IN : X_OUT", "h_cl ? X_IN : X_OUT", 'the PLIC\'s accesses go outside'),
    (M, "assign h_pl = c_addr[PAW-1:22] ==", "assign h_pl = PAW'(c_addr[31:22]) ==", 'the PLIC seen above 4 GB'),
    (M, "assign c_rdata = st == X_OUT ? u_rdata : rq;", "assign c_rdata = rq;", 'the data from outside lost'),
]
def run(i):
    f, a, b, w = MUT[i]
    d = os.path.join(H, 'obj_m%d' % i); shutil.rmtree(d, ignore_errors=True)
    for x in (C, L, M): shutil.copytree(os.path.join(R, os.path.dirname(x)), os.path.join(d, os.path.dirname(x)))
    p = os.path.join(d, f); t = open(p).read()
    if t.count(a) != 1: return i, 'NOT APPLIED', w
    open(p, 'w').write(t.replace(a, b))
    r = subprocess.run([os.path.join(H, 'run.sh'), '1', '200000'], capture_output=True, text=True, timeout=900, env=dict(os.environ, M4_RTL=d, OBJ=d + '/obj'))
    o = r.stdout + r.stderr
    s = 'detected' if 'FAIL' in o else 'NOT DETECTED' if 'PASS' in o else 'BUILD'
    shutil.rmtree(d, ignore_errors=True)
    return i, s, w
L_ = [int(x) for x in sys.argv[1:]] or list(range(len(MUT)))
with ThreadPoolExecutor(4) as ex: res = sorted(ex.map(run, L_))
out = '\n'.join('%2d %-12s %s: %s' % (i, s, os.path.basename(MUT[i][0]), w) for i, s, w in res)
out += '\n%d of %d detected\n' % (sum(s == 'detected' for _, s, _ in res), len(res))
print(out, end='')
if len(sys.argv) == 1: open(os.path.join(H, 'results.txt'), 'w').write(out)
