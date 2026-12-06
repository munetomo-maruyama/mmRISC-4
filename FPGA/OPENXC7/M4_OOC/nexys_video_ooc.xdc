# nexys_video_ooc.xdc : the three pins of the XC7_* harnesses on the Nexys Video
# (clock R4 100 MHz oscillator, CPU_RESET button G4, LED0 T14)
set_property -dict { PACKAGE_PIN R4  IOSTANDARD LVCMOS33 } [get_ports clk]
set_property -dict { PACKAGE_PIN G4  IOSTANDARD LVCMOS15 } [get_ports rst_n]
set_property -dict { PACKAGE_PIN T14 IOSTANDARD LVCMOS25 } [get_ports o]
