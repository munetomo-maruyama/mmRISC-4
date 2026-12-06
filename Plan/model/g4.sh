#!/bin/bash
#---------------------------------------------------------------------------
# g4.sh : P0 of mmRISC-4 -- the cycle model of mmRISC-3 (copied from
# mmRISC-3/Plan/model) run with the mmRISC-4 configuration of
# Doc/TARGET_SPEC_J.md 4, one lever at a time
#
#   ./g4.sh         -> results/g4.txt
#
# Columns: CoreMark/MHz of g14 -O2, g14 sf + -flto, g13 -O2 Zba / Zbb,
# g13 -O2 rv64gc (the traces of mmRISC-3, work/*.bin are links to them).
# mmRISC-3's RTL ran at 0.957 of its model (8.261 / 8.633, simulation).
#
# Stage mapping (model parameter: mmRISC-3 -> mmRISC-4):
#   fe_depth    F0 F1 F2 -> 3        F1 F2 F3 F4 -> 4
#   override_at 2 (F2)              3 (F4)
#   dec_depth   D1a D1b D2 -> 3     D1 D2 R1 R2 -> 4
#   redirect    3                   4 (follows dec_depth as in mmRISC-3's g50.sh)
#   iss_to_ex   IS->RR EX 2         2 (RF, EX)
#   lat_load    2                   4 (EX M1 M2 M3)
#   lat_mul     2                   3 (DSP, pipelined)
#---------------------------------------------------------------------------
cd "$(dirname "$0")"
mkdir -p work results
[ -n "$NOBUILD" ] || g++ -O2 -std=c++17 -Wall -o work/model model.cpp || exit 1

# mmRISC-3 as built (mmRISC-3/Plan/model/g50.sh, row "80")
B3="ubtb=8 rob=24 iq=10 lq=8 sq=8 ckpt=6 fb=16 fuse_2src=1 fuse_1w=1 alu_split=2 redirect=3 mdu_busy=2 st_data_issue=1 dec_depth=3 mul_wb=2 fusion=0"
A3="iq=24 rob=48 lq=16 sq=16 ckpt=12 mul_wb=0 pred=M ubtb=96 ub_sets=32 ub_rr=1 alu_split=0 w=4 ck_max=2"
R3="$B3 $A3 alu=4 lsu=2 issue_w=6 dec_w=6 fetch_bytes=32 st_lsu0=1 p0_ops=2 p0_opx=3 mul_wb=2 iq_bank=4 regs=80"

# mmRISC-4, the proposal (TARGET_SPEC_J.md 4.2, 4.3)
#  3 decoded / renamed / committed, 16-byte fetch
#  ports: 3 ALU (ALU0 takes MUL / DIV / system), load + store (lsu=2, stores on LSU0 only), 5 issues
#  distributed queues: 3 ALU queues of 10, a memory queue of 12
#  ROB 64, LQ / SQ 16, 8 checkpoints (one a cycle), 96 integer registers
#  TAGE M, uBTB 32; stores split (address / data) with the wait table of mmRISC-3
P4="w=3 dec_w=3 fetch_bytes=16 fb=16 alu=3 lsu=2 st_lsu0=1 issue_w=5 mul_shared=1 p0_ops=1 mdu_busy=0
    iqd=3 iq=10 iql=12 rob=64 lq=16 sq=16 ckpt=8 ck_max=1 regs=96
    pred=M ubtb=32 st_data_issue=0 ld_rp=1 sd_lag=1 ld_wt=64 fusion=0
    fe_depth=4 override_at=3 dec_depth=4 redirect=4 iss_to_ex=2
    lat_alu=1 lat_load=4 lat_mul=3 lat_div=20"
P4=$(echo $P4)

n=0
rm -f work/g4.*
cm() { timeout 900 ./work/model ooo work/$1.bin "${@:2}" | sed -n 's/.*CoreMark\/MHz \([0-9.]*\).*/\1/p'; }
row() {
    local l=$1; shift; n=$((n+1))
    {
        cm g14-o2-zbsc "$@" > work/g4.$n.a & cm g14-sflto-zbsc "$@" > work/g4.$n.b &
        cm g13-o2-zb "$@" > work/g4.$n.c & cm g13-o2-gc "$@" > work/g4.$n.d &
        wait
        printf "| %-62s | %6s | %6s | %6s | %6s |\n" "$l" "$(cat work/g4.$n.a)" "$(cat work/g4.$n.b)" "$(cat work/g4.$n.c)" "$(cat work/g4.$n.d)" > work/g4.$n.t
    } &
    [ $((n % 2)) = 0 ] && wait
}
txt() { n=$((n+1)); wait; echo "| **$1** | | | | |" > work/g4.$n.t; }
{
txt "reference"
row "mmRISC-3 as built (model; RTL 8.261, board 8.409)"     $R3
row "mmRISC-3 with load-use 4"                              $R3 lat_load=4
txt "mmRISC-4"
row "**the proposal (P4)**"                                  $P4
txt "load-use"
row "load-use 3"                                            $P4 lat_load=3
row "load-use 5"                                            $P4 lat_load=5
txt "width and ports"
row "2-wide (2 ALU queues, 4 issues)"                       $P4 w=2 dec_w=2 alu=2 iqd=2 issue_w=4
row "4-wide (4 ALU queues, 6 issues)"                       $P4 w=4 dec_w=4 alu=4 iqd=4 issue_w=6
row "one LSU port for loads and stores (4 issues)"          $P4 lsu=1 issue_w=4
row "2 ALUs + load + store (4 issues)"                      $P4 alu=2 iqd=2 issue_w=4
row "32-byte fetch"                                         $P4 fetch_bytes=32
txt "queues and window"
row "ALU queues of 8, memory queue 8"                       $P4 iq=8 iql=8
row "ALU queues of 12, memory queue 16"                     $P4 iq=12 iql=16
row "unified queue 32"                                      $P4 iqd=0 iq=32
row "ROB 96, 128 registers"                                 $P4 rob=96 regs=128
row "ROB 48, 80 registers"                                  $P4 rob=48 regs=80
row "12 checkpoints, two a cycle"                           $P4 ckpt=12 ck_max=2
txt "pipeline depth"
row "fetch a stage more (F5), override at F5"               $P4 fe_depth=5 override_at=4
row "decode / rename a stage more"                          $P4 dec_depth=5 redirect=5
row "select to EX 3 cycles (RF 2 stages)"                   $P4 iss_to_ex=3
row "multiply 4"                                            $P4 lat_mul=4
txt "predictor and fusion"
row "TAGE S"                                                $P4 pred=S
row "TAGE L"                                                $P4 pred=L
row "uBTB 16"                                               $P4 ubtb=16
row "fusion 1 (lui / auipc pairs, address + load)"          $P4 fusion=1
txt "combined"
row "pessimistic: load-use 5, F5, decode +1, RF 2 stages"   $P4 lat_load=5 fe_depth=5 override_at=4 dec_depth=5 redirect=5 iss_to_ex=3
row "optimistic: load-use 3, ROB 96, 32-byte fetch, fusion 1" $P4 lat_load=3 rob=96 regs=128 fetch_bytes=32 fusion=1
row "2-wide fallback, load-use 4"                           $P4 w=2 dec_w=2 alu=2 iqd=2 issue_w=4
row "2-wide fallback, load-use 3, fusion 1"                 $P4 w=2 dec_w=2 alu=2 iqd=2 issue_w=4 lat_load=3 fusion=1
wait
{
    echo "| configuration | -O2 | max | g13 | rv64gc |"
    echo "|---|---|---|---|---|"
    for i in $(seq 1 $n); do cat work/g4.$i.t; done
} | tee results/g4.txt
}
