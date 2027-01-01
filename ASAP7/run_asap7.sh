#!/bin/bash
#---------------------------------------------------------------------------
# run_asap7.sh : one block of mmRISC-4 synthesized to the open 7 nm PDK ASAP7
#                (yosys) and timed by OpenSTA, without placement
#
#   ./run_asap7.sh [top [period_ps [tag]]]     default M4_CORE 770
#   STA_ONLY=1 ./run_asap7.sh ...               the timing again on the same netlist
#
# The flow (Doc/TARGET_SPEC.md 2, Plan/P1.md 8.18):
#   1. yosys (slang frontend): read, elaborate, flatten, memories found
#   2. sram.py: each block-RAM memory -> one SRAM black box with a timing guess
#   3. yosys: the rest (LUT RAM -> flip-flops, Booth multipliers, Han-Carlson adders),
#      DFFs to ASAP7's,
#      abc with the delay target (the period - 170 ps), tie cells;
#      buftree.py: buffer trees on the flip-flops', SRAMs' and inputs' nets -> netlist.v
#      (ABC's script: the plain map of OpenROAD's flow; yosys's own script for -D made a
#      64-bit prefix adder a ripple chain, 1,926 ps against 327 ps)
#   4. OpenSTA: clock period_ps on clk, inputs and outputs at 20 % of the period
# RF_MIN=<bits>: LUT-RAM arrays of at least so many bits as register-file macros (sram.py); 1024 with
#   the placement (place_asap7.sh)
# HIER=1: M4_CORE's blocks mapped one by one, flattened after (below)
# PARAM="NAME=value ...": the top's parameters. Default: the core's, where they are not the module's own
#   defaults (below; from 2026-12-27 on. Before, the modules' defaults: M4_SCHED with a memory queue of 8
#   entries, without SPLIT and MCONS, M4_ROB with 5 completion ports and so on). PARAM=- : none
# Library: ASAP7 7.5-track RVT, TT corner (0.7 V, 25 C), NLDM;
# WIRE=<fF> a sink added to the input pins as the wires' load (default 1.0; WIRE=0 none).
# ~1.3 GHz here is taken as ~2 GHz in N2 (Doc/TARGET_SPEC.md 2).
# Output: output/<top>_P<period>[_<tag>]/ : summary.txt, paths.rpt, stat.txt,
#         sram.txt (and the netlist and logs, not committed)
# Tools: yosys with slang (~/tools/openxc7), OpenSTA (~/tools/opensta),
#        ASAP7's libraries unpacked in ~/tools/asap7/lib (README.md)
#---------------------------------------------------------------------------
set -e
cd "$(dirname "$0")"
TOP=${1:-M4_CORE}; PER=${2:-770}; TAG=${3:+_$3}
Y=${YOSYS:-$HOME/tools/openxc7/bin/yosys}
STA=${STA:-$HOME/tools/opensta/src/app/sta}
L=${ASAP7_LIB:-$HOME/tools/asap7/lib}
# ABC's target: the period less the flip-flop (clock to Q, set-up) and its net's buffers
AD=${ABC_D:-$((PER - 170))}
O=output/${TOP}_P${PER}${TAG}; mkdir -p $O
R=${M4_RTL:-../RTL/CPU/M4}; C=${CORE_RTL:-../RTL/CPU/CORE}      # (another copy of the RTL)
# the libraries with the wire load WIRE (fF a sink) on the input pins
WIRE=${WIRE:-1.0}
LW=${L}_w$WIRE
if [ ! -e $LW/done ]; then
  mkdir -p $LW; for f in $L/*.lib; do python3 wirelib.py $f $LW/$(basename $f) $WIRE; done; touch $LW/done
fi
L=$LW
LIBS="$L/asap7sc7p5t_SIMPLE_RVT_TT_nldm_211120.lib $L/asap7sc7p5t_INVBUF_RVT_TT_nldm_220122.lib $L/asap7sc7p5t_AO_RVT_TT_nldm_211120.lib $L/asap7sc7p5t_OA_RVT_TT_nldm_211120.lib"
SEQ=$L/asap7sc7p5t_SEQ_RVT_TT_nldm_220123.lib
DU="-dont_use *x1p*_ASAP7* -dont_use *xp*_ASAP7* -dont_use SDF* -dont_use ICG*"
ABCLIB=""; for f in $LIBS; do ABCLIB="$ABCLIB -liberty $f"; done

# HIER=1: the core's blocks mapped each on its own, flattened after ABC. ABC relaxes every path of
# what it maps to the slowest one (area recovery): in one flat core, all blocks to the worst block's
KEEP=; UNKEEP=; KH=
if [ -n "$HIER" ]; then
  KH=--keep-hierarchy; KEEP="setattr -mod -set keep_hierarchy 1"
  for b in FETCH DECODE RENAME ROB SCHED LDP SER SYS EXU X0 TRAIN FPC FMA FMSC FDS VLANE VSEQ VPERM VELS VFE L2_R; do KEEP="$KEEP M4_$b*"; done
  KEEP="$KEEP;"; UNKEEP="setattr -mod -unset keep_hierarchy *; flatten;"
fi

# the core's parameters (M4_CORE.sv)
em=$(sed -n 's/.*EA = 8, EM = \([0-9]*\),.*/\1/p' $R/M4_CORE/M4_CORE.sv)
case $TOP in
  M4_SCHED)  DP="EM=$em KD=5 LLAT=3 SHADOW=3 MCONS=1 SPLIT=1 TAGW=8";;
  M4_ROB)    DP="NCK=16 NCMP=9 TAGW=8";;
  M4_RENAME) DP="NCK=16 PAYW=190";;
  M4_EXU)    DP="NBR=3";;
  M4_X0)     DP="IDXW=6 TAGW=8";;
  M4_LDP)    DP="EXB=1 TAGW=23";;
  M4_SER)    DP="LTW=23 CW=4";;
  *)         DP=;;
esac
PG=; for p in $([ "$PARAM" = - ] || echo ${PARAM:-$DP}); do PG="$PG -G $p"; done
t0=$(date +%s)
if [ -z "$STA_ONLY" ]; then      # (STA_ONLY=1: time the netlist that is there)
# 1: read and flatten; the memories kept whole
$Y -q -l $O/yosys1.log -p "read_slang $KH $PG -DM4_ASIC $R/M4_PKG/M4_PKG.sv $C/*/*.sv $(ls $R/*/*.sv | grep -v M4_PKG | tr '\n' ' ') --top $TOP; \
  chformal -remove; hierarchy -top $TOP; proc; $KEEP flatten; opt -fast; \
  setattr -unset ram_style a:ram_style=distributed; memory -nomap; opt -fast; write_json $O/s1.json"
# 2: the SRAMs
python3 sram.py $O/s1.json $O/s2.json $O/sram.lib $TOP > $O/sram.txt
# 3: the gates (idx.il: new names not those of step 1; rename -wire: a flip-flop named by its net)
echo 'autoidx 100000000' > $O/idx.il
# ABC: one of six scripts tried under the wires' load (2026-12-22, README.md: the best for M4_FETCH,
# none is the best everywhere). With area recovery
# (the default of map): where the slowest path misses the target ABC relaxes the others to it, so
# a register's slack in a design that misses is a lower bound; a block alone shows its own.
# ABC_TEXT="cmd;cmd" (@D the target): another script; "map -r": no area recovery
# FAST=1 (or, with HIER, the blocks' names: "X0 DECODE"): map -r, the area 1.4 to 1.7 times
ABC_TEXT=${ABC_TEXT:-strash;dch;map -B 0.9 -D @D;topo;buffer -c -N 8;upsize -D @D;dnsize -D @D;stime -p}
echo "$ABC_TEXT" | tr ';' '\n' | sed "s/@D/$AD/g" > $O/abc.script
sed 's/^map -B/map -r -B/' $O/abc.script > $O/abc_fast.script
ABC="abc -script $O/abc.script -D $AD $ABCLIB $DU"; ABCF="abc -script $O/abc_fast.script -D $AD $ABCLIB $DU"
if [ -n "$HIER" ]; then
  A=; for b in $FAST; do A="$A $ABCF M4_$b*;"; done; ABC="$A select -clear; select * $(for b in $FAST; do printf 'M4_%s* %%d ' $b; done); $ABC; select -clear"
elif [ -n "$FAST" ]; then ABC=$ABCF; fi
$Y -q -l $O/yosys2.log -p "read_rtlil $O/idx.il; read_json $O/s2.json; hierarchy -top $TOP; \
  opt -fast; wreduce; peepopt; opt_clean; booth; alumacc; share; opt; maccmap -unmap; opt; memory_map; opt -full; \
  techmap -map +/techmap.v -map +/choices/han-carlson.v; opt -fast; \
  dfflegalize -cell \$_DFF_P_ 01 -cell \$_DFF_PN0_ 01 -cell \$_DFF_PN1_ 01; \
  opt_clean; rename -wire; dfflibmap -liberty $SEQ $DU; opt; \
  $ABC; $UNKEEP opt_clean; \
  setundef -zero; hilomap -singleton -hicell TIEHIx1_ASAP7_75t_R H -locell TIELOx1_ASAP7_75t_R L; \
  opt_clean -purge; \
  write_json $O/s3.json"
python3 buftree.py $O/s3.json $O/s4.json $TOP > $O/buf.txt
$Y -q -l $O/yosys3.log -p "read_json $O/s4.json; \
  tee -q -o $O/stat.txt stat $ABCLIB -liberty $SEQ; \
  write_verilog -noattr -noexpr -nohex -nodec $O/netlist.v"
rm -f $O/s[1-4].json
fi
t1=$(date +%s)
# 4: the timing
cat > $O/sta.tcl <<TCL
foreach f {$LIBS $SEQ $O/sram.lib} { read_liberty \$f }
read_verilog $O/netlist.v
link_design $TOP
if {[llength [get_ports -quiet clk]]} {
  create_clock -name clk -period $PER [get_ports clk]
  set ins [lsearch -all -inline -not -exact [all_inputs] [get_ports clk]]
} else {                      ;# (no flip-flop: M4_ALU)
  create_clock -name clk -period $PER
  set ins [all_inputs]
}
set_input_delay  [expr $PER * 0.2] -clock clk \$ins
set_output_delay [expr $PER * 0.2] -clock clk [all_outputs]
set_load 1.0 [all_outputs]
catch { set_false_path -from [get_ports rst_n] }
report_checks -path_delay max -group_path_count 50 -endpoint_path_count 1 -fields {fanout cap slew} -digits 1 > $O/paths.rpt
catch { report_checks -path_delay max -from [all_registers -clock_pins] -to [all_registers -data_pins] -group_path_count 50 -endpoint_path_count 1 -fields {fanout} -digits 1 > $O/reg2reg.rpt }
report_checks -path_delay max -group_path_count 20000 -endpoint_path_count 1 -format end -digits 1 > $O/ends.rpt
report_wns > $O/wns.txt
report_tns >> $O/wns.txt
report_worst_slack -max >> $O/wns.txt
exit
TCL
$STA -no_init -exit $O/sta.tcl > $O/sta.log 2>&1 || true
t2=$(date +%s)
python3 summary.py $O $TOP $PER $((t1-t0)) $((t2-t1)) > $O/summary.txt
cat $O/summary.txt
