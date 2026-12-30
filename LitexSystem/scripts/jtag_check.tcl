#---------------------------------------------------------------------------
# jtag_check.tcl : the debug port of the LiteX SoC, on the board (P1 S5; from mmRISC-3's)
#
#   openocd -f openocd/nexys_jtag.cfg  -f scripts/jtag_check.tcl -c shutdown  (SW3 down)
#   openocd -f openocd/nexys_cjtag.cfg -f scripts/jtag_check.tcl -c shutdown  (SW3 up)
#
# From LitexSystem/. The adapter is the external FT2232H ("Dual RS232") on Pmod JA, not the board's
# own USB-JTAG (J12). It can run whatever the CPU is doing, and leaves it running: it halts, looks,
# steps three instructions, writes a register and puts it back, and resumes. Nothing in memory is
# written. JTAG CHECK RESULT : PASS at the end.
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
proc regval {name} { return [lindex [reg $name] 2] }

halt
chk "state after halt" "halted" [riscv.cpu curstate]

set dcsr [regval dcsr]
set prv  [expr {$dcsr & 3}]
echo "pc      = [regval pc]"
echo "dcsr    = $dcsr (cause [expr {($dcsr >> 6) & 7}], privilege [lindex {U S ? M} $prv])"
echo "mstatus = [regval mstatus]"
echo "satp    = [regval satp]"

# misa: RV64 IMAFDC, V, S, U (as SIM/OCD/test_ocd.tcl; bitstreams before P2 V1.3, soc1 and soc2, have no V: 14112d)
chk "misa" "0x800000000034112d" [regval misa]
chk "dcsr.xdebugver" "4" [expr {($dcsr >> 28) & 15}]

# The identifier of the SoC, one character per 32 bit word in the CSR space:
# a read through the system bus and the peripheral bus of the CPU.
set id ""
if {[catch {read_memory 0x12002000 32 64} words]} {
    echo "read of the identifier failed: $words"
    set words {}
}
foreach w $words {
    if {$w == 0} break
    append id [format %c $w]
}
echo "identifier : $id"
if {[string match "LiteX SoC on Nexys Video*" $id]} {
    echo "\[ OK \] identifier through the system bus"
} else {
    echo "\[FAIL\] identifier through the system bus"
    incr errors
}

# a register, written and put back
set a0 [regval a0]
reg a0 0x0123456789abcdef
chk "a0 written" "0x0123456789abcdef" [regval a0]
reg a0 $a0
chk "a0 back" $a0 [regval a0]

# three single steps: dcsr.cause 4, and the pc moves
for {set i 1} {$i <= 3} {incr i} {
    set pc0 [regval pc]
    step
    set pc1 [regval pc]
    chk "step $i : dcsr.cause" "4" [expr {([regval dcsr] >> 6) & 7}]
    if {$pc1 != $pc0} {
        echo "\[ OK \] step $i : pc $pc0 -> $pc1"
    } else {
        echo "\[FAIL\] step $i : pc stays at $pc0"
        incr errors
    }
}

# dcsr.ebreakm / s / u back to 0: OpenOCD sets them when it connects, and an ebreak would then halt the CPU
# instead of trapping (OpenSBI tries one at its start, to look for semihosting)
riscv set_ebreakm off
riscv set_ebreaks off
riscv set_ebreaku off
resume
sleep 100
chk "state after resume" "running" [riscv.cpu curstate]

if {$errors == 0} {
    echo "JTAG CHECK RESULT : PASS"
} else {
    echo "JTAG CHECK RESULT : FAIL ($errors errors)"
}
