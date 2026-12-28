#!/usr/bin/env python3
# mutate_top.py : bugs put into CPU_TOP one at a time; run_top.sh must fail with each (P1 S5)
#   ./mutate_top.py [number ...]    (0-based; all without one); 2 at a time (JOBS)
import os, subprocess, sys
from concurrent.futures import ThreadPoolExecutor
H = os.path.dirname(os.path.abspath(__file__)); SRC = H + '/../../RTL/CPU/TOP/CPU_TOP.sv'
A, B = 'tb_CPU_TOP', 'tb_CPU_RST'
M = [
    (A, "if (w_left[i]) p_lo = 3'(i);", "if (w_left[i]) p_lo = 3'd0;", 'DMA: a write in pieces always from byte 0'),
    (A, "bm_wdata = w_data >> {p_lo, 3'd0};", "bm_wdata = w_data;", 'DMA: a piece not moved down'),
    (A, "if ((w_left & ~p_mask) == 8'd0) begin", "if (1'b1) begin", 'DMA: a write ends after one piece'),
    (A, "s_dma_rresp <= bm_err != 3'd0 ? 2'b10 : 2'b00;", "s_dma_rresp <= 2'b00;", 'DMA: an error not told'),
    (A, "if (s_dma_wstrb == 8'd0) begin s_dma_bvalid", "if (1'b0) begin s_dma_bvalid", 'DMA: a write without a strobe goes on'),
    (A, "bm_addr = {w_word, 3'd0}; bm_size = 2'd3;", "bm_addr = {w_word, 3'd0}; bm_size = 2'd2;", None),
    (B, "rd_kill <= rd_o && (rd_kill || !rst_bus_n);", "rd_kill <= 1'b0;", 'a reset at an open read: its words taken'),
    (B, "wr_kill <= wr_o && (wr_kill || !rst_bus_n);", "wr_kill <= 1'b0;", 'a reset at an open write: its burst not ended'),
    (B, "assign m_axi4_wvalid  = wr_kill ? !wr_n[3] : c_wv;", "assign m_axi4_wvalid  = c_wv;", 'the rest of the words not sent'),
    (B, "wr_kill ? wr_n[2:0] == 3'd7 : c_wl", "wr_kill ? 1'b0 : c_wl", 'the last word not marked'),
    (B, "assign m_axi4_bready  = wr_kill ? wr_n[3] : c_br;", "assign m_axi4_bready  = c_br;", "the old write's answer not taken"),
    (B, "assign m_axi4_arvalid = c_arv && !rd_kill;", "assign m_axi4_arvalid = c_arv;", None),
    (B, "u_kill <= p_st != P_IDLE && p_st != P_END && (u_kill || !rst_bus_n);", "u_kill <= 1'b0;", None),
    (B, "        if (!rst_dbg_n) begin\n            p_st <= P_IDLE;", "        if (!rst_bus_n) begin\n            p_st <= P_IDLE;", 'a reset at a device access: the bus left with it'),
    (B, "assign m_axi4_rready  = !q_n[1];", "assign m_axi4_rready  = 1'b1;", None),
    (B, "if (m_axil_wready)  m_axil_wvalid  <= 1'b0;", "", 'a device write sent for ever'),
]
def one(i):
    b, old, new, name = M[i]
    s = open(SRC).read(); O = '%s/obj/m%02d' % (H, i); os.makedirs(O, exist_ok=True)
    if s.count(old) != 1: return '%2d NOT APPLIED  %s' % (i, name)
    open(O + '/CPU_TOP.sv', 'w').write(s.replace(old, new))
    r = subprocess.run([H + '/run_top.sh'], env=dict(os.environ, TOP=O + '/CPU_TOP.sv', OBJ=O, ONLY=b, BJ='2'), capture_output=True, text=True)
    if 'build failed' in r.stdout: return '%2d BUILD FAILED  %s' % (i, name)
    got = 'NOT DETECTED' if 'run_top: PASS' in r.stdout else 'DETECTED'
    if name is None: return '%2d %s (information only)  %s' % (i, got.lower(), old)
    return '%2d %s  %s' % (i, got, name)
L = [int(a) for a in sys.argv[1:]] or range(len(M))
with ThreadPoolExecutor(int(os.environ.get('JOBS', 2))) as p:
    bad = 0
    for l in p.map(one, L): print(l, flush=True); bad += 'NOT ' in l or 'BUILD' in l
print('mutate_top: %s' % ('FAIL (%d)' % bad if bad else 'all detected'))
