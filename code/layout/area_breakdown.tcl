# area_breakdown.tcl : area report for a flattened netlist, grouped by instance-name prefix
# usage (in innovus -stylus after read_db): source area_breakdown.tcl

# --- what kind of cell is it (by library cell name) ---
proc cell_kind {c} {
  if {[string match FILL*    $c]} {return "physical: fillers"}
  if {[string match TAPCELL* $c]} {return "physical: well taps"}
  if {[string match ANTENNA* $c]} {return "physical: antenna diodes"}
  if {[regexp {^P[A-Z0-9]+} $c] && ![regexp {^PRO} $c]} {return "IO pads + pad fillers"}
  return "logic"
}
proc is_seq {c} { return [regexp {^(SDF|EDF|DF|LH|LN)} $c] }

# --- which block it belongs to (by instance name; first match wins) ---
set groups {
  "eth: TX buffer (eth_sram)"   *i_user_eth_i_top_i_buf_i_tx_mem*
  "eth: RX buffer (eth_sram)"   *i_user_eth_i_top_i_buf_i_rx_mem*
  "eth: buffer control"         *i_user_eth_i_top_i_buf*
  "eth: ethernet_tx"            *i_user_eth_i_top_i_tx*
  "eth: ethernet_rx"            *i_user_eth_i_top_i_rx*
  "eth: eth_regs"               *i_user_eth_i_top_i_regs*
  "eth: rmii"                   *i_user_eth_i_top_i_rmii*
  "eth: other"                  *i_user_eth*
  "croc: CPU core"              *i_core_wrap*
  "croc: SRAM"                  *sram*
  "croc: rest of SoC"           *i_croc_soc*
}

array set A {}; array set N {}; array set S {}; array set T {}
foreach i [get_db insts] {
  set c [get_db $i .base_cell.name]
  set a [get_db $i .base_cell.area]
  set k [cell_kind $c]
  if {$k eq "logic"} {
    set g "added by Innovus (clock tree, buffers, tie cells)"
    set n [get_db $i .name]
    foreach {lbl pat} $groups { if {[string match $pat $n]} { set g $lbl; break } }
    set k $g
    if {![info exists T($c)]} { set T($c) 0 }
    set T($c) [expr {$T($c) + $a}]
  }
  foreach arr {A N S} { if {![info exists ${arr}($k)]} { set ${arr}($k) 0 } }
  set A($k) [expr {$A($k) + $a}]; incr N($k)
  if {[is_seq $c]} { incr S($k) }
}

# --- placeable core area = sum of the standard-cell rows ---
set core 0
catch { foreach r [get_db rows] { lassign [join [get_db $r .rect]] x1 y1 x2 y2; set core [expr {$core + ($x2-$x1)*($y2-$y1)}] } }

set logic 0; set eth 0
foreach k [array names A] {
  if {![string match physical* $k] && $k ne "IO pads + pad fillers"} { set logic [expr {$logic + $A($k)}] }
  if {[string match eth:* $k]} { set eth [expr {$eth + $A($k)}] }
}

set f [open reports/area_breakdown.rpt w]
puts $f [format "%-52s %10s %10s %14s %8s" Group Cells Flops "Area (um^2)" "% logic"]
puts $f [string repeat - 98]
foreach k [lsort [array names A]] {
  set pct [expr {[string match physical* $k] || $k eq "IO pads + pad fillers" ? "" : [format %.1f [expr {100.0*$A($k)/$logic}]]}]
  puts $f [format "%-52s %10d %10d %14.1f %8s" $k $N($k) $S($k) $A($k) $pct]
}
puts $f [string repeat - 98]
puts $f [format "Logic cells total            : %12.1f um^2" $logic]
puts $f [format "  of which Ethernet port     : %12.1f um^2  (%.1f %%)" $eth [expr {100.0*$eth/$logic}]]
if {$core > 0} {
  puts $f [format "Core (placeable rows)        : %12.1f um^2" $core]
  puts $f [format "Utilization (logic / core)   : %12.1f %%" [expr {100.0*$logic/$core}]]
}
puts $f "\nTop 15 logic cell types by area:"
set rows {}; foreach c [array names T] { lappend rows [list $c $T($c)] }
foreach r [lrange [lsort -real -decreasing -index 1 $rows] 0 14] { puts $f [format "  %-24s %12.1f um^2" {*}$r] }
close $f
puts "wrote reports/area_breakdown.rpt"
