#---------------------------------------------------------------------------
# test_ocd.tcl : OpenOCD test sequence for tb_OCD
#   openocd -f openocd_sim.cfg -f test_ocd.tcl   (AUTH=1: authdata first)
# (P1 S3.4; from mmRISC-3's SIM/OCD: misa, no stall recorder; S4.3: the FPRs; added: memory
#  while the hart runs, a bad address, the CLINT, a step into a trap)
#
# The hart is M4_CPU. After the power-on reset it runs
# whatever the RAM holds (nothing: it traps around), so the test halts it,
# puts a small loop into the RAM and debugs that:
#
#   0x80001000  addi a0, a0, 1
#   0x80001004  addi a1, a1, 2
#   0x80001008  j    0x80001000
#
#   0x80001100  addi a0, a0, 1           (a second one, for the triggers)
#   0x80001104  sd   a0, 0(a2)
#   0x80001108  ld   a1, 0(a2)
#   0x8000110c  j    0x80001100
#
# The core has no program buffer (progbufsize=0). OpenOCD probes a few CSRs
# the core does not have (vlenb, mtopi), and when the abstract command
# answers "no such register" it tries the program buffer and prints "Unable
# to insert program into progbuf". That is harmless: it then takes them as
# absent (no vector unit, no AIA). The triggers (Sdtrig, 4 of type 2) are
# there: a hardware breakpoint and watchpoints are set on the second loop.
#---------------------------------------------------------------------------
set errors 0
proc chk {name exp act} {
    global errors
    if {$exp != $act} {
        echo "\[FAIL\] $name : expected=$exp actual=$act"
        incr errors
    } else {
        echo "\[ OK \] $name = $act"
    }
}

if {[info exists env(AUTH)] && $env(AUTH) == 1} {
    init
    riscv authdata_write 0xbeefcafe
    echo "authdata written"
    # re-examine after authentication
    riscv.cpu arp_examine
} else {
    init
}

halt
chk "state after halt" "halted" [riscv.cpu curstate]

# registers
reg a0 0x0123456789abcdef
chk "reg a0" "0x0123456789abcdef" [lindex [reg a0] 2]
reg s11 0xfedcba9876543210
chk "reg s11" "0xfedcba9876543210" [lindex [reg s11] 2]
chk "misa" "0x800000000014112d" [lindex [reg misa] 2]
chk "mhartid" "0x0" [format 0x%x [lindex [reg mhartid] 2]]
reg pc 0x80001000
chk "pc (dpc)" "0x0000000080001000" [lindex [reg pc] 2]
# memory bus (0x8000_0000)
mww 0x80000000 0xdeadbeef
mwd 0x80000008 0x1122334455667788
mwh 0x80000010 0xa5a5
mwb 0x80000013 0x5a
chk "mdw 0x80000000" "0xdeadbeef" [format 0x%08x [read_memory 0x80000000 32 1]]
chk "mdd 0x80000008" "0x1122334455667788" [format 0x%016x [read_memory 0x80000008 64 1]]
chk "mdh 0x80000010" "0xa5a5" [format 0x%04x [read_memory 0x80000010 16 1]]
chk "mdb 0x80000013" "0x5a" [format 0x%02x [read_memory 0x80000013 8 1]]

# block write / read (256 words)
set data {}
for {set i 0} {$i < 256} {incr i} { lappend data [format 0x%x [expr {($i * 0x01010101) ^ 0xc0ffee00}]] }
write_memory 0x80002000 32 $data
set rd {}
foreach v [read_memory 0x80002000 32 256] { lappend rd [format 0x%x $v] }
if {$rd == $data} { echo "\[ OK \] block 256 words" } else { echo "\[FAIL\] block 256 words"; incr errors }

# peripheral bus (0x1200_0000)
mwd 0x12000100 0x0badf00d0badf00d
mww 0x12000108 0x13579bdf
chk "periph mdd" "0x0badf00d0badf00d" [format 0x%016x [read_memory 0x12000100 64 1]]
chk "periph mdw" "0x13579bdf" [format 0x%08x [read_memory 0x12000108 32 1]]

# load_image / verify_image
set f [open $::env(IMAGE) wb]
for {set i 0} {$i < 4096} {incr i} { puts -nonewline $f [format %c [expr {($i * 7 + 3) & 0xff}]] }
close $f
load_image $::env(IMAGE) 0x80004000 bin
if {[catch {verify_image $::env(IMAGE) 0x80004000 bin} err]} {
    echo "\[FAIL\] verify_image : $err"
    incr errors
} else {
    echo "\[ OK \] load_image / verify_image 4KiB"
}

# a program: step through it
mww 0x80001000 0x00150513
mww 0x80001004 0x00258593
mww 0x80001008 0xff9ff06f
reg pc 0x80001000
reg a0 0
reg a1 0
# the FPRs (S4.3), mstatus.FS off after the reset: OpenOCD turns it on for the access and puts it back; it writes
# them at the step and reads them after it. The core goes through x1 (ra), which must stay
reg ra 0x5555666677778888
set fv 0x3ff0000000000001
foreach r {ft0 fa0 fs1 fs11 ft11} { reg $r $fv; incr fv 0x1111 }
step
chk "pc after step 1" "0x0000000080001004" [lindex [reg pc] 2]
chk "a0 after step 1" "0x0000000000000001" [lindex [reg a0] 2]
step
chk "pc after step 2" "0x0000000080001008" [lindex [reg pc] 2]
chk "a1 after step 2" "0x0000000000000002" [lindex [reg a1] 2]
step
chk "pc after step 3" "0x0000000080001000" [lindex [reg pc] 2]
set fv 0x3ff0000000000001
foreach r {ft0 fa0 fs1 fs11 ft11} { chk "reg $r" [format 0x%016x $fv] [lindex [reg $r] 2]; incr fv 0x1111 }
chk "ra after the FPRs" "0x5555666677778888" [lindex [reg ra] 2]

# an FP instruction between the debugger's accesses: fadd.d fa0, ft0, ft11 (1.5 + 2.25)
reg mstatus 0x2000
reg ft0 0x3ff8000000000000
reg ft11 0x4002000000000000
mww 0x80001300 0x03f07553
reg pc 0x80001300
step
chk "fa0 = 1.5 + 2.25" "0x400e000000000000" [lindex [reg fa0] 2]
chk "mstatus.FS dirty" "3" [expr {([lindex [reg mstatus] 2] >> 13) & 3}]
reg mstatus 0
reg pc 0x80001000

# a software breakpoint (EBREAK written through the data cache, which the
# instruction cache has to see)
bp 0x80001004 4
resume
wait_halt 2000
chk "state at breakpoint" "halted" [riscv.cpu curstate]
chk "pc at breakpoint" "0x0000000080001004" [lindex [reg pc] 2]
chk "a0 at breakpoint" "0x0000000000000002" [lindex [reg a0] 2]
resume
wait_halt 2000
chk "pc at breakpoint again" "0x0000000080001004" [lindex [reg pc] 2]
chk "a0 at breakpoint again" "0x0000000000000003" [lindex [reg a0] 2]
chk "a1 at breakpoint again" "0x0000000000000004" [lindex [reg a1] 2]
rbp 0x80001004
chk "instruction back after rbp" "0x00258593" [format 0x%08x [read_memory 0x80001004 32 1]]

# hardware breakpoint (a trigger: the instruction is not touched)
bp 0x80001008 4 hw
chk "instruction under a hw breakpoint" "0xff9ff06f" [format 0x%08x [read_memory 0x80001008 32 1]]
reg a0 0
reg pc 0x80001000
resume
wait_halt 2000
chk "pc at hw breakpoint" "0x0000000080001008" [lindex [reg pc] 2]
chk "dcsr.cause trigger" "2" [expr {([lindex [reg dcsr] 2] >> 6) & 7}]
chk "a0 at hw breakpoint" "0x0000000000000001" [lindex [reg a0] 2]
resume
wait_halt 2000
chk "pc at hw breakpoint again" "0x0000000080001008" [lindex [reg pc] 2]
chk "a0 at hw breakpoint again" "0x0000000000000002" [lindex [reg a0] 2]
rbp 0x80001008

# a trigger of the debugger that is not hit, and one of the program's (action 0) that is: the program's
# breakpoint, not a halt. Its handler: a jump to itself
mww 0x80001200 0x0000006f
bp 0x80001240 4 hw
reg mtvec 0x80001200
reg tselect 1
reg tdata2 0x80001004
reg tdata1 0x2000000000000044
reg tcontrol 8
reg mie 0
reg mstatus 0x1808
reg pc 0x80001000
resume
sleep 20
chk "the program's breakpoint is not a halt" "running" [riscv.cpu curstate]
halt
chk "pc in the handler" "0x0000000080001200" [lindex [reg pc] 2]
chk "mcause (breakpoint)" "0x3" [format 0x%x [lindex [reg mcause] 2]]
chk "mepc at the program's trigger" "0x80001004" [format 0x%x [lindex [reg mepc] 2]]
reg tselect 1
reg tdata1 0
reg mstatus 0x1800
rbp 0x80001240

# watchpoints: a store, then a load. The hart halts in front of the access
mww 0x80001100 0x00150513
mww 0x80001104 0x00a63023
mww 0x80001108 0x00063583
mww 0x8000110c 0xff5ff06f
mwd 0x80003000 0
reg pc 0x80001100
reg a0 0
reg a1 0
reg a2 0x80003000
wp 0x80003000 8 w
resume
wait_halt 2000
chk "pc at the store watchpoint" "0x0000000080001104" [lindex [reg pc] 2]
chk "dcsr.cause trigger (store)" "2" [expr {([lindex [reg dcsr] 2] >> 6) & 7}]
chk "the store did not happen" "0x0000000000000000" [format 0x%016x [read_memory 0x80003000 64 1]]
resume
wait_halt 2000
chk "pc at the store watchpoint again" "0x0000000080001104" [lindex [reg pc] 2]
chk "the first store happened" "0x0000000000000001" [format 0x%016x [read_memory 0x80003000 64 1]]
rwp 0x80003000
wp 0x80003000 8 r
resume
wait_halt 2000
chk "pc at the load watchpoint" "0x0000000080001108" [lindex [reg pc] 2]
chk "a1 still the load before (memory has 2)" "0x0000000000000001" [lindex [reg a1] 2]
chk "the store before it happened" "0x0000000000000002" [format 0x%016x [read_memory 0x80003000 64 1]]
# (that store's line is dirty in the D$, not in the L2 or memory: the debugger reads it through the D$)
rwp 0x80003000

# memory while the hart runs: the second loop stores a0 and loads it back
reg pc 0x80001100
reg a0 0
reg a2 0x80003000
resume
sleep 50
set v1 [read_memory 0x80003000 64 1]
sleep 50
set v2 [read_memory 0x80003000 64 1]
if {$v2 > $v1 && $v1 > 0} { echo "\[ OK \] memory while running: $v1, then $v2" } else { echo "\[FAIL\] memory while running: $v1, then $v2"; incr errors }
write_memory 0x80003100 64 0x1234567890abcdef
chk "a write while running" "0x1234567890abcdef" [format 0x%016x [read_memory 0x80003100 64 1]]
chk "still running" "running" [riscv.cpu curstate]
halt

# an address with nothing behind it: an error, not a hang
if {[catch {read_memory 0x100000000 32 1} err]} { echo "\[ OK \] a bad address: an error" } else { echo "\[FAIL\] a bad address: no error"; incr errors }
chk "memory after the error" "0xdeadbeef" [format 0x%08x [read_memory 0x80000000 32 1]]

# the CLINT through the debugger: mtimecmp written and read, mtime going on
write_memory 0x02004000 64 0x00ffffffffffffff
chk "mtimecmp" "0x00ffffffffffffff" [format 0x%016x [read_memory 0x02004000 64 1]]
set t1 [read_memory 0x0200bff8 64 1]
set t2 [read_memory 0x0200bff8 64 1]
if {$t2 > $t1} { echo "\[ OK \] mtime goes on" } else { echo "\[FAIL\] mtime: $t1, then $t2"; incr errors }

# a step into a trap: an ecall in machine mode, the handler's first instruction next
mww 0x80001200 0x00000073
reg mtvec 0x80001000
reg pc 0x80001200
step
chk "pc after a step into a trap" "0x0000000080001000" [lindex [reg pc] 2]
chk "mcause" "0xb" [format 0x%x [lindex [reg mcause] 2]]
chk "mepc" "0x80001200" [format 0x%x [lindex [reg mepc] 2]]

halt
reg pc 0x80001000

# free run
resume
sleep 100
chk "state after resume" "running" [riscv.cpu curstate]
halt
set a0 [lindex [reg a0] 2]
if {$a0 > 3} { echo "\[ OK \] the loop ran: a0 = $a0" } else { echo "\[FAIL\] the loop did not run: a0 = $a0"; incr errors }
chk "dcsr.cause haltreq" "3" [expr {([lindex [reg dcsr] 2] >> 6) & 7}]

# reset halt : the core stops before its first instruction
reset halt
chk "state after reset halt" "halted" [riscv.cpu curstate]
chk "pc after reset" "0x0000000080000000" [lindex [reg pc] 2]
# OpenOCD holds haltreq over the reset (cause 3); resethaltreq would be 5
set cause [expr {([lindex [reg dcsr] 2] >> 6) & 7}]
if {$cause == 3 || $cause == 5} { echo "\[ OK \] dcsr.cause after reset = $cause" } else { echo "\[FAIL\] dcsr.cause after reset = $cause"; incr errors }
mww 0x80000000 0xdeadbeef
chk "RAM after reset halt" "0xdeadbeef" [format 0x%08x [read_memory 0x80000000 32 1]]
reg pc 0x80001000
resume

if {$errors == 0} {
    echo "OPENOCD TEST RESULT : PASS"
} else {
    echo "OPENOCD TEST RESULT : FAIL ($errors errors)"
}
shutdown
