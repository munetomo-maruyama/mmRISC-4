#---------------------------------------------------------------------------
# jtag_load.tcl : Linux's images into the main RAM over JTAG (P1 S5.3), when there is no TFTP or card
#
#   openocd -f openocd/nexys_jtag.cfg -f scripts/jtag_load.tcl -c shutdown      (from LitexSystem/)
#
# With the BIOS at litex>. Then `boot 0x80000000`, or linux_check.py <log> memory. The addresses are
# mm4linux.json's. About 2 minutes. To check the memory: the BIOS's `crc <address> <length>`.
#---------------------------------------------------------------------------
# the speed the loads were tried at on the board; faster than 3 MHz gains nothing (USB)
adapter speed 6000
halt
foreach {f a} {initrd.cpio.gz 0x82000000 fw_jump_initrd.bin 0x80000000 Image 0x80200000} {
    load_image build/linux/$f $a bin
}
# dcsr.ebreakm / s / u back to 0: OpenOCD sets them when it connects, and an ebreak would then halt the CPU
# instead of trapping (OpenSBI tries one at its start, to look for semihosting)
riscv set_ebreakm off
riscv set_ebreaks off
riscv set_ebreaku off
resume
