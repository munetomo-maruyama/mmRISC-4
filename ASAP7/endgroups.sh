#!/bin/bash
# endgroups.sh <run dir> [n] : for the n tightest register groups of a placed run (place_asap7.sh),
# where the worst path of each starts, its gates, buffers and the share of the buffers' delay
cd "$(dirname "$0")"
D=$1; N=${2:-30}; O=$D/place
OR=${OPENROAD:-$HOME/tools/openroad/build/src/openroad}
python3 - $O $N <<'PY'
import re, sys
o, n = sys.argv[1], int(sys.argv[2]); seen = {}
for l in open(o + '/ends.rpt'):
    m = re.match(r'(\S+)/(\S+) .*?(-?[\d.]+) \((?:VIOLATED|MET)\)', l)
    if not m: continue
    k = re.sub(r'\[\d+\]', '[]', re.sub(r'\$_\w+_$', '', m.group(1).replace('\\', '')))
    if k not in seen and len(seen) < n: seen[k] = (m.group(1), m.group(2))
t = open(o + '/place.tcl').read()
head = t[:t.index('initialize_floorplan')]
sdc = head[head.index('if {[llength [get_ports'):]
libs = '\n'.join(l for l in head.splitlines() if 'read_liberty' in l)
rc = re.search(r'source \S+setRC.tcl', t).group(0)
s = libs + '\nread_db %s/placed.odb\n' % o + sdc + rc + '\nestimate_parasitics -placement\n'
for k, (i, p) in seen.items():
    s += 'puts {@@ %s}\nreport_checks -path_delay max -to [get_pins {%s/%s}] -digits 1\n' % (k, re.sub(r'\\?[\[\]$]', '*', i), p)
open(o + '/groups.tcl', 'w').write(s + 'exit\n')
PY
$OR -no_init -no_splash -exit $O/groups.tcl > $O/groups.log 2>&1
python3 - $O <<'PY' | tee $O/groups.txt
import re, sys
t = open(sys.argv[1] + '/groups.log').read()
print('%-34s %8s %5s %7s %6s  %s' % ('end', 'slack', 'gates', 'buffers', 'in buf', 'start'))
for b in t.split('@@ ')[1:]:
    k = b.split('\n')[0]; s = re.search(r'Startpoint: (\S+)', b)
    if not s: print(k, '?'); continue
    c = re.findall(r'^\s*([\d.]+)\s+([\d.]+) [v^] \S+/\w+ \((\w+)\)', b, re.M)
    g = [x for x in c if not x[2].startswith('DFF')]
    bu = [float(x[0]) for x in g if x[2].startswith('BUF')]
    print('%-34s %8s %5d %7d %5.0f%%  %s' % (k, re.search(r'(-?[\d.]+)\s+slack', b).group(1), len(g) - len(bu), len(bu),
          100 * sum(bu) / max(1, float(re.search(r'([\d.]+)\s+data arrival', b).group(1))), re.sub(r'\$_\w+', '', s.group(1).replace('\\', ''))))
PY
