#!/bin/bash
#---------------------------------------------------------------------------
# s24.sh : P1 S2.4 -- the model set as the RTL is (M4_CPU, its caches always
# hit), and one lever at a time -> results/s24.txt   (build: as g4.sh)
#   the RTL's own number: SIM/M4_CORE/cm/run_cm.sh
# Columns: CoreMark/MHz of g14 -O2, g14 sf + -flto
#---------------------------------------------------------------------------
cd "$(dirname "$0")"
P="w=3 dec_w=3 fetch_bytes=16 fb=16 alu=3 lsu=2 st_lsu0=1 issue_w=5 mul_shared=1 p0_ops=1 mdu_busy=0 iqd=3 iq=8 iql=10 rob=64 lq=64 sq=16 ckpt=16 ck_max=1 ck_jal=0 regs=96 pred=M ubtb=32 fusion=0
   fe_depth=4 override_at=3 dec_depth=4 redirect=4 iss_to_ex=2 lat_alu=1 lat_load=3 lat_mul=4 lat_div=20 sd_lag=1 sa_lag=1 cmp_lag=3 drdy=1 x0_slot=1 hold_a=2 hold_l=5 dec_block=2 steer=2 fw_x=5 ld_rp=0 mem_cons=1 st_data_issue=0"
r() { l=$1; shift; printf "%-62s" "$l"; for t in g14-o2-zbsc g14-sflto-zbsc; do printf " %s" "$(./work/model ooo work/$t.bin $P "$@" | sed -n 's/.*CoreMark\/MHz \([0-9.]*\).*/\1/p')"; done; echo; }
{
r "as the RTL"
r "a store waits for its data (S2.3's way)"              st_data_issue=1
r "loads go ahead of older stores' addresses"            mem_cons=0
r "the memory queue 8"                                   iql=8
r "the ALU queues 10"                                    iq=10
r "a forwarded load as fast as a hit"                    fw_x=0
r "8 checkpoints"                                        ckpt=8
} | tee results/s24.txt
