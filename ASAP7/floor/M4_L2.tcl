# M4_L2.tcl : where the 512 KB L2's SRAMs lie (place_asap7.sh with FLOOR=floor/M4_L2.tcl), in um
#
#   16 data SRAMs above, 8 columns of 2: a column is a lane of 16 bits (g_ln[l]: g_h[0], bank l/4, below; g_h[1],
#   bank l/4 + 2, above). Lanes l and l + 4, of which r_* takes one, side by side
#   the tags and the PLRU bits in the middle of the strip below, the control between them; the pins on the lower
#   edge, the core's side
set fl_die  {0 0 880 584}
set fl_pins {top left right}                 ;# no pins there
set fl_x 6
foreach l {0 4 1 5 2 6 3 7} {
  foreach h {0 1} { lappend fl_mac [list "g_ln\\\[$l\\\].g_h\\\[$h\\\].dm" $fl_x [expr 156 + $h * 214]] }
  set fl_x [expr $fl_x + 108.5]
}
foreach w {0 1 2 3 4 5 6 7} x {336 336 374 374 474 474 512 512} y {8 80 8 80 8 80 8 80} { lappend fl_mac [list "g_tag\\\[$w\\\].tm" $x $y] }
lappend fl_mac [list pm 432 110]
