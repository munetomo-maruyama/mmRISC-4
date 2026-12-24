#!/usr/bin/env python3
#---------------------------------------------------------------------------
# gatesim.py <top> [period_tag [cycles]] : run_asap7.sh's netlist against the RTL, random inputs
# on every port each cycle, every output compared (Verilator). The cells' models come from the
# Liberty functions (yosys). For blocks without SRAM macros. It checks the flow, not the RTL.
#   ./gatesim.py M4_X0 P770 200000
#---------------------------------------------------------------------------
import os, re, subprocess, sys, glob
os.chdir(os.path.dirname(os.path.abspath(__file__)))
top = sys.argv[1]; tag = sys.argv[2] if len(sys.argv) > 2 else 'P770'; cyc = int(sys.argv[3]) if len(sys.argv) > 3 else 100000
o = 'output/%s_%s' % (top, tag); w = o + '/gatesim'; os.makedirs(w, exist_ok=True)
Y = os.environ.get('YOSYS', os.path.expanduser('~/tools/openxc7/bin/yosys'))
L = os.path.expanduser('~/tools/asap7/lib')
net = open(o + '/netlist.v').read()
used = sorted(set(re.findall(r'^  (\w+_ASAP7_75t_R) ', net, re.M)))
if 'SRAM_' in net: sys.exit('SRAM macros in the netlist: not supported')
cells = w + '/cells.v'
subprocess.check_call([Y, '-q', '-p', ' '.join('read_liberty -ignore_miss_func %s;' % f for f in glob.glob(L + '/*.lib')) +
    ' select ' + ' '.join(used) + '; write_verilog -noattr -selected ' + cells])
net = re.sub(r'\bmodule %s\b' % top, 'module %s_gate' % top, net)
open(w + '/gate.v', 'w').write(net)
ports = re.findall(r'^  (input|output) (?:signed )?(?:\[(\d+):(\d+)\] )?(\\?\S+?) ?;', net[net.index('module %s_gate' % top):], re.M)
d = ['  logic clk = 0;']; pi, po = [], []
names = {p[3] for p in ports}
for io, h, l, n in ports:
    if n == 'clk': continue
    r = '[%s:%s] ' % (h, l) if h else ''
    if io == 'input': d.append('  logic %s%s;' % (r, n)); pi.append((n, int(h or 0) + 1))
    else: d.append('  logic %s%s_r, %s_g;' % (r, n, n)); po.append(n)
ck = '.clk(clk), ' if 'clk' in names else ''
con = lambda s: ck + ', '.join(['.%s(%s)' % (n, n) for n, _ in pi] + ['.%s(%s_%s)' % (n, n, s) for n in po])
rnd = '\n'.join('      %s = %s;' % (n, 'cyc > 4' if n == 'rst_n' else "%d'({%s})" % (b, ', '.join(['$urandom'] * ((b + 31) // 32)))) for n, b in pi)
cmp_ = '\n'.join('      if (%s_r !== %s_g) begin bad++; if (bad < 10) $display("%%0d %s %%h %%h", cyc, %s_r, %s_g); end' % (n, n, n, n, n) for n in po)
open(w + '/tb.sv', 'w').write('''module tb;
  int cyc = 0, bad = 0;
%s
  %s u_r (%s);
  %s_gate u_g (%s);
  initial begin
    for (cyc = 0; cyc < %d; cyc++) begin
%s
      #5;
      if (cyc > 6) begin
%s
      end
      clk = 1; #5; clk = 0;
    end
    $display("%s: %%0d cycles, %%0d mismatches: %%s", cyc, bad, bad == 0 ? "PASS" : "FAIL");
    $finish;
  end
endmodule
''' % ('\n'.join(d), top, con('r'), top, con('g'), cyc, rnd, cmp_, top))
R = '../RTL/CPU'
rtl = [R + '/M4/M4_PKG/M4_PKG.sv'] + glob.glob(R + '/CORE/*/*.sv') + [f for f in glob.glob(R + '/M4/*/*.sv') if 'M4_PKG' not in f]
r = subprocess.run(['verilator', '--binary', '--timing', '-Wno-fatal', '-Wno-lint', '-Wno-style', '--no-assert', '-DSYNTHESIS', '-DM4_ASIC', '--top-module', 'tb', '-Mdir', w + '/obj', '-o', 'tb', '-j', '8'] +
    rtl + [cells, w + '/gate.v', w + '/tb.sv'], capture_output=True, text=True)
if r.returncode: sys.exit((r.stdout + r.stderr)[-3000:])
# (random inputs break the blocks' protocols: the RTL's own $error checks may fire, and do not stop it)
out = subprocess.run([w + '/obj/tb', '+verilator+error+limit+1000000000'], capture_output=True, text=True).stdout.splitlines()
err = [l for l in out if '%Error' in l]
print('\n'.join(l for l in out if '%Error' not in l and l.strip()))
if err: print("(%d messages of the RTL's own checks, the first: %s)" % (len(err), err[0].strip()))
if not any('mismatches: PASS' in l for l in out): sys.exit(1)
