@echo off
REM synth_m4.bat : the P0 blocks of mmRISC-4 in Vivado, out of context
REM (see synth_m4.tcl and Plan/P0_J.md)
REM
REM   synth_m4.bat sched       M4_SCHED at 8.0 ns (125 MHz), then 7.0 ns for the margin,
REM                            then XC7_SCHED at 8.0 ns (the same netlist as ../../OPENXC7)
REM   synth_m4.bat sched8      M4_SCHED at 8.0 ns only
REM   synth_m4.bat cmp         XC7_SCHED at 8.0 ns only (the comparison with openXC7)
REM   synth_m4.bat ldp         M4_LDP (the D$ load path) at 8.0 ns, load-use 3 and 4 (XC7_LDP)
REM   synth_m4.bat exu         M4_EXU (L2: register file + bypass + 3 ALUs, XC7_EXU) at 8.0 ns, then 8.0 ns
REM                            with the Explore directives (impl 2)
REM   synth_m4.bat ren         M4_RENAME (L4: renaming, XC7_RENAME) at 8.7 ns (115 MHz), normal and impl 2
REM   synth_m4.bat fet         M4_FETCH (L5: fetch F1 .. F4, XC7_FETCH) at 8.7 ns, normal and impl 2
REM   synth_m4.bat vec         M4_VLANE (L6: a vector lane, XC7_VLANE) at 8.7 ns, normal and impl 2
REM   synth_m4.bat dec         M4_DECODE (P1 S1: FTQ, D1, D2, R1, XC7_DECODE) at 8.7 ns, normal and impl 2,
REM                            with D1's write bypass (BYP=1) and without (BYP=0)
REM   synth_m4.bat rob         M4_ROB (P1 S1: the reorder buffer, 64 entries, XC7_ROB) at 8.7 ns, normal and impl 2
REM   synth_m4.bat core        M4_CORE (P1 S1.1: the skeleton, ALU only, XC7_CORE) at 8.7 ns, normal and impl 2
REM   synth_m4.bat cpu         M4_CPU (P1 S2.2, S2.3: the core, its miss handlers, the 512 KB L2, the uncached port, XC7_CPU) at 10.0 ns (100 MHz), normal
REM   synth_m4.bat cpux        the same with the Explore directives (impl 2), if cpu misses 10.0 ns
REM   synth_m4.bat l2          M4_L2 alone (XC7_L2) at 8.7 ns, normal
REM   synth_m4.bat v5          P2 V5's trials (RTL/TRIAL): M4_VFMA for FP32 and for FP16 alone, M4_MAT of 16 x 16, at 10.0 ns, normal
REM   synth_m4.bat all         sched, then ldp, then exu, then ren, then fet, then vec
REM   synth_m4.bat schedbig    M4_SCHED with queues of 12 / 16 at 8.0 ns (the model's alternative)
REM   synth_m4.bat <top> [period [impl [NAME=value ...]]]   one run
REM
REM vivado is itself a batch file: "call" it, or this file ends after the first run
if not exist output mkdir output
if /i "%~1"=="sched"    goto :sched
if /i "%~1"=="sched8"   goto :sched8
if /i "%~1"=="schedbig" goto :schedbig
if /i "%~1"=="cmp"      goto :cmp
if /i "%~1"=="ldp"      goto :ldp
if /i "%~1"=="exu"      goto :exu
if /i "%~1"=="ren"      goto :ren
if /i "%~1"=="fet"      goto :fet
if /i "%~1"=="vec"      goto :vec
if /i "%~1"=="dec"      goto :dec
if /i "%~1"=="rob"      goto :rob
if /i "%~1"=="core"     goto :core
if /i "%~1"=="cpu"      goto :cpu
if /i "%~1"=="cpux"     goto :cpux
if /i "%~1"=="l2"       goto :l2
if /i "%~1"=="v5"       goto :v5
if /i "%~1"=="all"      goto :all
if not "%~1"=="" (
    call vivado -mode batch -source synth_m4.tcl -log output\vivado_%~1.log -journal output\vivado_%~1.jou -tclargs %*
    goto :done
)
echo usage: synth_m4.bat all / sched / sched8 / cmp / ldp / exu / ren / fet / vec / dec / rob / core / cpu / cpux / l2 / schedbig / ^<top^> [period [impl [generics]]]
goto :done

:all
:sched
call vivado -mode batch -source synth_m4.tcl -log output\vivado_sched_T8.log -journal output\vivado_sched_T8.jou -tclargs OOC_SCHED 8.0 1
call vivado -mode batch -source synth_m4.tcl -log output\vivado_sched_T7.log -journal output\vivado_sched_T7.jou -tclargs OOC_SCHED 7.0 1
:cmp
call vivado -mode batch -source synth_m4.tcl -log output\vivado_xc7sched_T8.log -journal output\vivado_xc7sched_T8.jou -tclargs XC7_SCHED 8.0 1
if /i not "%~1"=="all" goto :done
:ldp
call vivado -mode batch -source synth_m4.tcl -log output\vivado_ldp3_T8.log -journal output\vivado_ldp3_T8.jou -tclargs XC7_LDP 8.0 1 LU=3
call vivado -mode batch -source synth_m4.tcl -log output\vivado_ldp4_T8.log -journal output\vivado_ldp4_T8.jou -tclargs XC7_LDP 8.0 1 LU=4
if /i not "%~1"=="all" goto :done
:exu
call vivado -mode batch -source synth_m4.tcl -log output\vivado_exu_T8.log -journal output\vivado_exu_T8.jou -tclargs XC7_EXU 8.0 1
call vivado -mode batch -source synth_m4.tcl -log output\vivado_exu_T8X.log -journal output\vivado_exu_T8X.jou -tclargs XC7_EXU 8.0 2
if /i not "%~1"=="all" goto :done
:ren
call vivado -mode batch -source synth_m4.tcl -log output\vivado_ren_T87.log -journal output\vivado_ren_T87.jou -tclargs XC7_RENAME 8.7 1
call vivado -mode batch -source synth_m4.tcl -log output\vivado_ren_T87X.log -journal output\vivado_ren_T87X.jou -tclargs XC7_RENAME 8.7 2
if /i not "%~1"=="all" goto :done
:fet
call vivado -mode batch -source synth_m4.tcl -log output\vivado_fet_T87.log -journal output\vivado_fet_T87.jou -tclargs XC7_FETCH 8.7 1
call vivado -mode batch -source synth_m4.tcl -log output\vivado_fet_T87X.log -journal output\vivado_fet_T87X.jou -tclargs XC7_FETCH 8.7 2
if /i not "%~1"=="all" goto :done
:vec
call vivado -mode batch -source synth_m4.tcl -log output\vivado_vec_T87.log -journal output\vivado_vec_T87.jou -tclargs XC7_VLANE 8.7 1
call vivado -mode batch -source synth_m4.tcl -log output\vivado_vec_T87X.log -journal output\vivado_vec_T87X.jou -tclargs XC7_VLANE 8.7 2
goto :done

:dec
call vivado -mode batch -source synth_m4.tcl -log output\vivado_dec_T87.log -journal output\vivado_dec_T87.jou -tclargs XC7_DECODE 8.7 1 BYP=1
call vivado -mode batch -source synth_m4.tcl -log output\vivado_dec_T87X.log -journal output\vivado_dec_T87X.jou -tclargs XC7_DECODE 8.7 2 BYP=1
call vivado -mode batch -source synth_m4.tcl -log output\vivado_dec0_T87.log -journal output\vivado_dec0_T87.jou -tclargs XC7_DECODE 8.7 1 BYP=0
call vivado -mode batch -source synth_m4.tcl -log output\vivado_dec0_T87X.log -journal output\vivado_dec0_T87X.jou -tclargs XC7_DECODE 8.7 2 BYP=0
goto :done

:core
call vivado -mode batch -source synth_m4.tcl -log output\vivado_core_T87.log -journal output\vivado_core_T87.jou -tclargs XC7_CORE 8.7 1
call vivado -mode batch -source synth_m4.tcl -log output\vivado_core_T87X.log -journal output\vivado_core_T87X.jou -tclargs XC7_CORE 8.7 2
goto :done

:cpu
call vivado -mode batch -source synth_m4.tcl -log output\vivado_cpu_T10.log -journal output\vivado_cpu_T10.jou -tclargs XC7_CPU 10.0 1
goto :done

:cpux
call vivado -mode batch -source synth_m4.tcl -log output\vivado_cpu_T10X.log -journal output\vivado_cpu_T10X.jou -tclargs XC7_CPU 10.0 2
goto :done

:l2
call vivado -mode batch -source synth_m4.tcl -log output\vivado_l2_T87.log -journal output\vivado_l2_T87.jou -tclargs XC7_L2 8.7 1
goto :done

:v5
call vivado -mode batch -source synth_m4.tcl -log output\vivado_vfma1_T10.log -journal output\vivado_vfma1_T10.jou -tclargs M4_VFMA 10.0 1 WIDE=1
call vivado -mode batch -source synth_m4.tcl -log output\vivado_vfma0_T10.log -journal output\vivado_vfma0_T10.jou -tclargs M4_VFMA 10.0 1 WIDE=0
call vivado -mode batch -source synth_m4.tcl -log output\vivado_mat_T10.log -journal output\vivado_mat_T10.jou -tclargs M4_MAT 10.0 1
goto :done

:rob
call vivado -mode batch -source synth_m4.tcl -log output\vivado_rob_T87.log -journal output\vivado_rob_T87.jou -tclargs XC7_ROB 8.7 1
call vivado -mode batch -source synth_m4.tcl -log output\vivado_rob_T87X.log -journal output\vivado_rob_T87X.jou -tclargs XC7_ROB 8.7 2
goto :done

:sched8
call vivado -mode batch -source synth_m4.tcl -log output\vivado_sched_T8.log -journal output\vivado_sched_T8.jou -tclargs OOC_SCHED 8.0 1
goto :done

:schedbig
call vivado -mode batch -source synth_m4.tcl -log output\vivado_schedbig_T8.log -journal output\vivado_schedbig_T8.jou -tclargs OOC_SCHED 8.0 1 EA=12 EM=16
goto :done

:done
