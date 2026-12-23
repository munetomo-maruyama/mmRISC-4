#!/usr/bin/env python3
#---------------------------------------------------------------------------
# sram.py : the ASAP7 trial's SRAM macros (run_asap7.sh's step between the two
#           yosys runs)
#
#   sram.py <in.json> <out.json> <out.lib> <top>
#
# Every memory ($mem_v2) the RTL marks ram_style = "block" (a block RAM on the
# FPGA) is replaced by one black box SRAM_<words>x<width>_<r>r<w>w, its ports
# bit by bit (CLK, RA<p>_<i>, RD<p>_<i>, RE<p>, WA<p>_<i>, WD<p>_<i>, WE<p>_<i>), and
# a Liberty cell for each shape is written to out.lib. The timing is a fixed guess
# for a small 7 nm SRAM (no ASAP7 SRAM compiler exists): a registered read gives its
# data T_CQ after the clock, a read not registered (none in the RTL now) T_RD after
# its address; every input needs T_SU before the clock. Other memories (LUT RAM)
# are left to yosys (flip-flops), except with RF_MIN=<bits> in the environment: those of at
# least so many bits, 32 words or more and at most 4 read ports become register-file macros RF_<words>x<width>_<r>r<w>w (a chip has them
# as macros; in flip-flops M4_EXU's register file is 0.5 M cells and its wires the worst path).
# Guessed too: a read T_RF after its address (or the clock), T_SURF before the clock
#---------------------------------------------------------------------------
import json, os, sys

T_CQ, T_RD, T_SU, T_HD = 250.0, 250.0, 50.0, 10.0      # ps
T_RF, T_SURF = 150.0, 30.0
RF_MIN = int(os.environ.get('RF_MIN', '0'))
C_IN = 1.0                                              # fF, an input pin's load

src, dst, lib, top = sys.argv[1:5]
j = json.load(open(src))
shapes = {}

def num(v):
    return int(v, 2) if isinstance(v, str) else int(v)

def convert(m):
    # what drives a write enable's bit: the 64 bits of `if (c) mem[a] <= d` are 64 bits of a mux of ones
    # and zeros by c, the same function each
    muxes = {}
    for c in m['cells'].values():
        if c['type'] == '$mux':
            k = c['connections']
            for i, y in enumerate(k['Y']): muxes[y] = (k['A'][i], k['B'][i], k['S'][0])
    def same(b, depth=0):
        if b in muxes and depth < 50:
            return ('mux',) + tuple(same(x, depth + 1) for x in muxes[b])
        return b

    new_cells = {}
    for name, c in list(m['cells'].items()):
        if c['type'] != '$mem_v2':
            continue
        p = c['parameters']; k = c['connections']
        rf = c.get('attributes', {}).get('ram_style', '') not in ('block', '"block"')
        if rf and not (RF_MIN and num(p['SIZE']) >= 32 and num(p['SIZE']) * num(p['WIDTH']) >= RF_MIN and num(p['WR_PORTS']) and num(p['RD_PORTS']) <= 4):
            continue                       # (more read ports: a queue read whole, flip-flops in a chip too)
        words, width, abits = num(p['SIZE']), num(p['WIDTH']), num(p['ABITS'])
        nr, nw = num(p['RD_PORTS']), num(p['WR_PORTS'])
        rclk = p['RD_CLK_ENABLE']; rclk = [int(b) for b in reversed(rclk)] if isinstance(rclk, str) else [rclk]
        sync = all(rclk[:nr]) if nr else True
        if nr and any(rclk[:nr]) and not sync:
            if not rf: sys.exit(name + ': reads of both kinds')
            continue                       # (registered and direct reads in one array: flip-flops)
        t = ('RF' if rf else 'SRAM') + '_%dx%d_%dr%dw%s' % (words, width, nr, nw, '' if sync else '_a')
        # one write enable a port when all its bits have the same (no byte writes)
        one = all(len(set(same(b) for b in k['WR_EN'][q*width:(q+1)*width])) == 1 for q in range(nw))
        if not one: t += '_m'
        shapes[t] = (abits, width, nr, nw, sync, one)
        conn = {'CLK': (k['RD_CLK'][:1] if nr and sync else k['WR_CLK'][:1])}
        for q in range(nr):
            for i in range(abits): conn['RA%d_%d' % (q, i)] = [k['RD_ADDR'][q*abits + i]]
            for i in range(width): conn['RD%d_%d' % (q, i)] = [k['RD_DATA'][q*width + i]]
            conn['RE%d' % q] = [k['RD_EN'][q]]
        for q in range(nw):
            for i in range(abits): conn['WA%d_%d' % (q, i)] = [k['WR_ADDR'][q*abits + i]]
            for i in range(width):
                conn['WD%d_%d' % (q, i)] = [k['WR_DATA'][q*width + i]]
                if i == 0 or not one: conn['WE%d_%d' % (q, i)] = [k['WR_EN'][q*width + i]]
        dirs = {n: ('output' if n.startswith('RD') else 'input') for n in conn}
        del m['cells'][name]
        new_cells[name] = {'hide_name': c.get('hide_name', 0), 'type': t, 'parameters': {}, 'attributes': {},
                           'port_directions': dirs, 'connections': conn}
        print('%-60s -> %s' % (name[-60:], t))
    m['cells'].update(new_cells)

# (every module: with HIER=1 the core's blocks are kept apart)
for m in list(j['modules'].values()): convert(m)

def pins(s):
    abits, width, nr, nw, sync, one = s
    o = ['CLK']
    for q in range(nr):
        o += ['RA%d_%d' % (q, i) for i in range(abits)] + ['RD%d_%d' % (q, i) for i in range(width)] + ['RE%d' % q]
    for q in range(nw):
        o += ['WA%d_%d' % (q, i) for i in range(abits)] + ['WD%d_%d' % (q, i) for i in range(width)] + ['WE%d_%d' % (q, i) for i in range(1 if one else width)]
    return o

for t, s in shapes.items():
    ports = {n: {'direction': 'output' if n.startswith('RD') else 'input', 'bits': [1000000 + i]} for i, n in enumerate(pins(s))}
    j['modules'][t] = {'attributes': {'blackbox': '00000000000000000000000000000001'}, 'ports': ports, 'cells': {}, 'netnames': {}}
json.dump(j, open(dst, 'w'))

def table(v):
    return 'values ("%.1f") ;' % v
with open(lib, 'w') as f:
    f.write('library (m4_sram) {\n  delay_model : table_lookup ;\n  time_unit : "1ps" ;\n  voltage_unit : "1V" ;\n'
            '  current_unit : "1mA" ;\n  capacitive_load_unit (1, ff) ;\n  pulling_resistance_unit : "1kohm" ;\n'
            '  nom_voltage : 0.7 ;\n  nom_temperature : 25 ;\n  nom_process : 1 ;\n'
            '  default_max_transition : 320 ;\n  input_threshold_pct_rise : 50 ;\n  input_threshold_pct_fall : 50 ;\n'
            '  output_threshold_pct_rise : 50 ;\n  output_threshold_pct_fall : 50 ;\n  slew_lower_threshold_pct_rise : 10 ;\n'
            '  slew_lower_threshold_pct_fall : 10 ;\n  slew_upper_threshold_pct_rise : 90 ;\n  slew_upper_threshold_pct_fall : 90 ;\n'
            '  operating_conditions (tt) { process : 1 ; voltage : 0.7 ; temperature : 25 ; }\n  default_operating_conditions : tt ;\n')
    for t, s in shapes.items():
        abits, width, nr, nw, sync, one = s
        rf = t.startswith('RF_')
        cq, rd, su = (T_RF, T_RF, T_SURF) if rf else (T_CQ, T_RD, T_SU)
        f.write('  cell (%s) {\n    is_macro_cell : true ;\n    dont_touch : true ;\n    area : %d ;\n' % (t, (1 << abits) * width * nr // 8 + 1))
        f.write('    pin (CLK) { direction : input ; clock : true ; capacitance : %.1f ; }\n' % C_IN)
        for n in pins(s)[1:]:
            if n.startswith('RD'):
                q = n[2:].split('_')[0]
                if sync:
                    arc = '      timing () { related_pin : "CLK" ; timing_type : rising_edge ;\n' \
                          '        cell_rise (scalar) { %s } cell_fall (scalar) { %s }\n' \
                          '        rise_transition (scalar) { values ("20.0") ; } fall_transition (scalar) { values ("20.0") ; } }\n' % (table(cq), table(cq))
                else:
                    arc = ''.join('      timing () { related_pin : "RA%s_%d" ;\n        cell_rise (scalar) { %s } cell_fall (scalar) { %s }\n'
                                  '        rise_transition (scalar) { values ("20.0") ; } fall_transition (scalar) { values ("20.0") ; } }\n'
                                  % (q, i, table(rd), table(rd)) for i in range(abits))
                f.write('    pin (%s) { direction : output ; max_capacitance : 200 ;\n%s    }\n' % (n, arc))
            else:
                if not sync and n.startswith('RA'):
                    f.write('    pin (%s) { direction : input ; capacitance : %.1f ; }\n' % (n, C_IN))
                    continue
                f.write('    pin (%s) { direction : input ; capacitance : %.1f ;\n' % (n, C_IN) +
                        '      timing () { related_pin : "CLK" ; timing_type : setup_rising ;\n'
                        '        rise_constraint (scalar) { %s } fall_constraint (scalar) { %s } }\n' % (table(su), table(su)) +
                        '      timing () { related_pin : "CLK" ; timing_type : hold_rising ;\n'
                        '        rise_constraint (scalar) { %s } fall_constraint (scalar) { %s } }\n    }\n' % (table(T_HD), table(T_HD)))
        f.write('  }\n')
    f.write('}\n')
print('%d SRAM shapes' % len(shapes))
