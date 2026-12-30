#!/usr/bin/env python3
# mutate.py : bug injection into M4_SYS (one textual change of a copy each; run.sh must FAIL)
#   ./mutate.py [n ...]   -> results.txt (all)
import os, shutil, subprocess, sys
from concurrent.futures import ThreadPoolExecutor
H = os.path.dirname(os.path.abspath(__file__))
CPU = os.path.normpath(os.path.join(H, '../../../RTL/CPU'))
S, R, P = 'M4/M4_SYS/M4_SYS.sv', 'CORE/CORE_CSR/CORE_CSR.sv', 'M4/M4_PMP/M4_PMP.sv'
MUT = [
    ('M4/M4_SYS/M4_SYS.sv', "(vs == 2'b00 && !dm) || (wants && a[11])", "(wants && a[11])", 'a vector CSR with VS off'),
    ('M4/M4_SYS/M4_SYS.sv', "(vs == 2'b00 && !dm) || (wants && a[11])", "(vs == 2'b00 && !dm)", 'vl written'),
    ('M4/M4_SYS/M4_SYS.sv', "&& op != Y_WFI && op != Y_VSET;", "&& op != Y_WFI;", 'fetched again after vsetvl (time only)'),
    (S, "!ex_exists || ex_dn ||", "!ex_exists ||", 'a CSR of a higher level allowed'),
    (S, "|| (wants && ex_ro) ||", "||", 'a read-only CSR written'),
    (S, "(fs == 2'b00 && !dm && (a == 12'h001", "(1'b0 && !dm && (a == 12'h001", 'the FP CSRs with FS off'),
    (S, "Y_MRET:  ill = priv != PM;", "Y_MRET:  ill = priv == PU;", 'mret in S'),
    (S, "Y_SRET:  ill = priv == PU || (priv == PS && tsr);", "Y_SRET:  ill = priv == PU;", 'sret with TSR'),
    (S, "Y_WFI:   ill = priv != PM && (tw || priv == PU);", "Y_WFI:   ill = priv == PU;", 'wfi with TW'),
    (S, "Y_SFENCE: ill = priv == PU || (priv == PS && tvm);", "Y_SFENCE: ill = priv == PU;", 'sfence.vma with TVM'),
    (S, "assign wr_en   = st == S_WR && !r_ill && op == Y_CSR && wants && !isv;", "assign wr_en   = st == S_WR && !r_ill && op == Y_CSR && !isv;", 'csrrs x0 writes'),
    (S, "assign wr_en   = st == S_WR && !r_ill && op", "assign wr_en   = st == S_WR && op", 'an illegal access writes'),
    (S, "wants <= x_inst[13:12] == 2'b01 || x_inst[19:15] != 5'd0;", "wants <= x_inst[19:15] != 5'd0;", 'csrrw with x0 does not write'),
    (S, "src   <= x_inst[14] ? {59'd0, x_inst[19:15]} : x_src;", "src   <= x_src;", 'the immediate forms use rs1'),
    (S, "2'b10:   wdata <= r_m | src;", "2'b10:   wdata <= r_q | src;", 'mip: the PLIC\'s line copied into SEIP'),
    (S, "2'b11:   wdata <= r_m & ~src;", "2'b11:   wdata <= r_m & src;", 'csrrc'),
    (S, "S_WFI:  if (wake) st <= S_END;", "S_WFI:  st <= S_END;", 'wfi does not wait'),
    (S, "S_WFI:  if (wake) st <= S_END;", "S_WFI:  if (irq_req) st <= S_END;", 'wfi waits for an interrupt that is taken'),
    (S, "(op != Y_CSR || wants) && op != Y_WFI &&", "op != Y_CSR && op != Y_WFI &&", 'a CSR write does not fetch again'),
    (S, "(a == 12'h180 || (", "(1'b0 || (", 'satp written, the TLBs kept'),
    (S, "|| (a[11:8] == 4'h3 && a[7:4] >= 4'hA && a[7:4] != 4'hF)", "", 'PMP written, the TLBs kept'),
    (S, "op == Y_SRET ? sret64[VA-1:1] : x_next;", "op == Y_SRET ? mret64[VA-1:1] : x_next;", 'sret to mepc'),
    (S, "te_c <= t_int ? t_icode : t_tr ? 5'd3 : t_cause;", "te_c <= t_tr ? 5'd3 : t_cause;", 'an interrupt\'s cause'),
    (S, "if (!t_int && t_v)", "if (t_v)", 'an interrupt with a tval'),
    (S, "5'd2:    te_tv <= {32'd0, t_inst};", "5'd2:    te_tv <= 64'd0;", 'no tval for an illegal instruction'),
    (S, "5'd3:    te_tv <= {{(64-VA){t_pc[VA-1]}}, t_pc, 1'b0};", "5'd3:    te_tv <= {{(64-VA){1'b0}}, t_pc, 1'b0};", 'an ebreak\'s tval not sign-extended'),
    (S, "(irq_req && !stp)) && !t_v && !te_v && !tq_v &&", "(irq_req && !stp)) &&", 'an interrupt offered right after a trap'),
    (S, "&& !(x_v && !x_done);", ";", 'an interrupt offered during a system uop'),
    (S, "irq_code <= irq_cs;", "irq_code <= 5'd7;", 'the interrupt\'s cause'),
    (S, "ir_skip <= a == 12'hB02 || (r_q[2] && !wdata[2]);", "ir_skip <= (r_q[2] && !wdata[2]);", 'minstret: its writer counted'),
    (S, "ir_skip <= a == 12'hB02 || (r_q[2] && !wdata[2]);", "ir_skip <= a == 12'hB02;", 'mcountinhibit: its writer counted under the new bit'),
    (S, "ir_frc  <= a == 12'h320 && !r_q[2] && wdata[2];", "ir_frc  <= 1'b0;", 'mcountinhibit: its writer not counted'),
    (S, "cn <= dm ? 2'd0 : 2'(cmt_v[0]) + 2'(cmt_v[1]) + 2'(cmt_v[2]);", "cn <= dm ? 2'd0 : 2'(cmt_v[0]) + 2'(cmt_v[1]);", 'the third commit not counted'),
    (S, "(priv == PS || s_cbze)", "1'b1", 'cbo.zero in U with senvcfg off'),
    (S, ".trap_en(te_v)", ".trap_en(te_v && te_i)", 'an exception does not enter'),
    (R, "assign trap_to_s = deleg & (priv_r != PRIV_M);", "assign trap_to_s = deleg;", 'a trap in M delegated'),
    (R, "mstatus_spp  <= (priv_r == PRIV_S);", "mstatus_spp  <= 1'b1;", 'SPP after a trap from U'),
    (R, "if (mstatus_mpp != PRIV_M) mstatus_mprv <= 1'b0;", "", 'mret keeps MPRV'),
    (R, "wr_cfg_base == (i / 8) * 8 && !pmp_locked(i);", "wr_cfg_base == (i / 8) * 8;", 'a locked pmpcfg written'),
    (R, "pmp_awe[i] <= wr_addr_idx == i && !pmp_locked(i) &&", "pmp_awe[i] <= wr_addr_idx == i &&", 'a locked pmpaddr written'),
    (R, "&& pmp_locked(i + 1) && pmpcfg[i + 1][4:3] == 2'b01);", "&& 1'b0);", 'a pmpaddr below a locked TOR entry written'),
    (R, "h = a[7:4] - 4'hB;", "h = a[7:4] - 4'hA;", 'the number of a pmpaddr'),
    (R, "rd_g[4] <= hpm_rd_hit ? hpm_rdata : pmp_rdata;", "rd_g[4] <= pmp_rdata;", 'the event counters read 0'),
    (R, "stip_cmp <= (mtime >= stimecmp);", "stip_cmp <= (mtime > stimecmp);", 'Sstc: a tick late'),
    (P, "lt[i]  = big[i] || pg < a[i][10 +: PB];", "lt[i]  = pg < a[i][10 +: PB];", 'PMP: a bound beyond 2^40 cut off'),
    (P, "pg < a[i][10 +: PB];", "pg <= a[i][10 +: PB];", 'PMP: TOR holds its upper bound'),
    (P, "2'd1:    hit[i] = lt[i] && (i == 0 || !lt[(i + N - 1) % N]);", "2'd1:    hit[i] = lt[i];", 'PMP: TOR without its lower bound'),
    (P, "2'd3:    hit[i] = ((a[i] ^ 44'(pg)) & ~k[i]) == '0;", "2'd3:    hit[i] = a[i] == 44'(pg);", 'PMP: NAPOT one page only'),
    (P, "first[i] = first[i] && !hit[j];", "first[i] = first[i];", 'PMP: every entry that matches decides'),
    (P, "deny = {3{!m}};", "deny = '0;", 'PMP: no entry matches: allowed below M'),
    (P, "deny = {3{!m}};", "deny = '1;", 'PMP: no entry matches: denied in M'),
    (P, "{3{!m || cfg[i][7]}}", "{3{!m}}", 'PMP: M mode not checked by a locked entry'),
    (P, "{3{!m || cfg[i][7]}}", "3'b111", 'PMP: M mode checked by an entry not locked'),
    (R, "if (pmpcfg[i][7]) pmp_lock_out = 1'b1;", "if (pmpcfg[i][7:4] == 4'h9) pmp_lock_out = 1'b1;", 'PMP: a lock not seen by the TLBs'),
    (R, "pmpaddr[rd_addr_idx] | PMP_GN : pmpaddr[rd_addr_idx] & ~PMP_GL", "pmpaddr[rd_addr_idx] | PMP_GN : pmpaddr[rd_addr_idx]", 'pmpaddr: the grain read back in OFF and TOR'),
    (R, "wr_data[8*(i%8)+3] | (PMP_G > 0 && wr_data[8*(i%8)+4])", "wr_data[8*(i%8)+3]", 'NA4 written as it is'),
    (R, "wr_data[8*(i%8)+1] & wr_data[8*(i%8)], wr_data", "wr_data[8*(i%8)+1], wr_data", 'pmpcfg: W without R kept'),
]
def run(i):
    f, a, b, w = MUT[i]
    d = os.path.join(H, 'obj_m%d' % i); shutil.rmtree(d, ignore_errors=True)
    shutil.copytree(os.path.join(CPU, 'M4/M4_SYS'), d + '/M4/M4_SYS'); shutil.copytree(os.path.join(CPU, 'M4/M4_PMP'), d + '/M4/M4_PMP'); shutil.copytree(os.path.join(CPU, 'M4/M4_PKG'), d + '/M4/M4_PKG')
    shutil.copytree(os.path.join(CPU, 'CORE/CORE_CSR'), d + '/CORE/CORE_CSR')
    t = open(os.path.join(d, f)).read()
    if t.count(a) != 1: return i, 'NOT APPLIED', w
    open(os.path.join(d, f), 'w').write(t.replace(a, b))
    r = subprocess.run([os.path.join(H, 'run.sh'), '1', '300000'], capture_output=True, text=True, timeout=900,
                       env=dict(os.environ, M4_RTL=d + '/M4', CORE_RTL=d + '/CORE', OBJ=d + '/obj'))
    o = r.stdout.split()
    res = 'NOT DETECTED' if 'PASS' in o else 'DETECTED' if 'M4_SYS:' in o else 'BUILD FAILED'
    shutil.rmtree(d, ignore_errors=True)
    return i, res, w
if __name__ == '__main__':
    ids = [int(x) for x in sys.argv[1:]] or range(len(MUT))
    with ThreadPoolExecutor(4) as e: res = sorted(e.map(run, ids))
    out = ''.join('%2d %-13s %s\n' % r for r in res) + '%d mutations, %d detected\n' % (len(res), sum(r[1] == 'DETECTED' for r in res))
    if not sys.argv[1:]: open(os.path.join(H, 'results.txt'), 'w').write(out)
    print(out, end='')
