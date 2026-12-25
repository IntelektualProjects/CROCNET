# Innovus script for 64-pin 2x2mm chip
# Copyright (C) 2025 Worcester Polytechnic Institute
# Patrick Schaumont and Dillibabu Shanmugam

if {![info exists ::env(TOP)] } {
   puts "Error: missing TOP"
   exit(0)
}
if {![info exists ::env(CHIPIO_PADFRAME)] } {
   puts "Error: missing CHIPIO_PADFRAME"
   exit(0)
}
if {![info exists ::env(QUANTUS_LAYERMAP)] } {
   puts "Error: missing QUANTUS_LAYERMAP"
   exit(0)
}
if {![info exists ::env(STREAMOUT_MAP)] } {
   puts "Error: missing STREAMOUT_MAP"
   exit(0)
}
if {![info exists ::env(SYN_TCL_SETUP)] } {
   puts "Error: missing SYN_TCL_SETUP"
   exit(0)
}

set top [getenv TOP]

set_db init_power_nets    VDD 
set_db init_ground_nets   VSS

source [getenv SYN_TCL_SETUP]

set_db design_process_node 180

set chip_io_specs [getenv CHIPIO_PADFRAME]
read_io_file $chip_io_specs 
#---------floorplan------------
create_floorplan \
	-stdcell_density_size 1 0.6 60 60 60 60 \
	-flip f \
	-floorplan_origin llcorner \
	-core_margins_by io

connect_global_net VSS -type tie_lo
connect_global_net VSS -type pg_pin -pin_base_name VSS -all -auto_tie

connect_global_net VDD -type tie_hi
connect_global_net VDD -type pg_pin -pin_base_name VDD -all -auto_tie


add_rings -around user_defined \
    -type core_rings \
	-follow core \
    -nets {VDD VSS} \
    -center 0 \
    -offset 8 \
    -width 4.75 \
    -spacing 3 \
    -layer {bottom METAL5 top METAL5 right METAL6 left METAL6}

add_rings -around user_defined \
    -type core_rings \
	-follow core \
    -nets {VDD VSS} \
    -center 0 \
    -offset 8 \
    -width 4.75 \
    -spacing 3 \
    -layer {bottom METAL3 top METAL3 right METAL4 left METAL4}

route_special \
    -connect {pad_pin} \
	-pad_pin_target {ring} \
	-pad_ring_layer 2 \
    -nets {VDD VSS} \
    -allow_layer_change 1 \
    -pad_pin_layer_range {METAL1 METAL6} 

add_stripes \
	-layer METAL5 \
	-direction horizontal \
	-width 4.75 \
	-spacing 3 \
	-start_offset 25 \
	-set_to_set_distance 70 \
	-snap_wire_center_to_grid grid \
	-area_blockage {{1800 1110 1850 1170} \
						{115 1110 180 1170} \
						{115 900 180 960}} \
	-nets {VDD VSS}

add_stripes \
	-layer METAL6 \
	-direction vertical \
	-width 4.75 \
	-spacing 3 \
	-start_offset 70 \
	-set_to_set_distance 70 \
	-nets {VDD VSS}

add_stripes \
        -layer METAL3 \
        -direction horizontal \
        -width 4.75 \
        -spacing 3 \
        -start_offset 70 \
        -set_to_set_distance 1300 \
        -nets {VDD VSS}

add_stripes \
        -layer METAL4 \
        -direction vertical \
        -width 4.75 \
        -spacing 3 \
        -start_offset 70 \
        -set_to_set_distance 1300 \
        -nets {VDD VSS}

add_stripes \
        -layer METAL2 \
        -direction vertical \
        -width 4.75 \
        -spacing 3 \
        -start_offset 70 \
        -set_to_set_distance 400 \
        -nets {VDD VSS}	
	

route_special \
	-connect {core_pin}  \
	-core_pin_layer {1 3 4} \
	-nets {VSS VDD} 

proc update_power_vias_for_drc {} {
  # this fixes several UTM40K.E2 violations
  set long_sets {
	  {217.84 1821.84 222.59 1826.59}
	  {225.59 1829.59 230.34 1834.34}
	  {217.84 135.09 222.59 139.84}
	  {225.59 127.34 230.34 132.09}
  }
  set single_sets {
	  {135.09 1821.84 139.84 1826.59}
	  {127.34 1829.59 132.09 1834.34}
	  {1825.2 1821.84 1829.95 1826.59}
	  {1832.95 1829.59 1837.7 1834.34}
	  {127.34 127.34 132.09 132.09}
	  {135.09 135.09 139.84 139.84}
	  {1825.2 135.09 1829.95 139.84}
	  {1832.95 127.34 1837.7 132.09}
	  {1793.265 1171.665 1798.015 1176.415}
	  {1793.265 1160.465 1798.015 1165.215}
	  {181.585 1171.665 186.335 1176.415}
	  {181.585 1160.465 186.335 1165.215}
  }
  set increment 70
  set num_long_sets 23
  set num_single_sets 1
  foreach coords $long_sets {
    lassign $coords x1 y1 x2 y2
    for {set i 0} {$i < $num_long_sets} {incr i} {
        set cur_x1 [expr {$x1 + $i * $increment}]
        set cur_x2 [expr {$x2 + $i * $increment}]
        update_power_vias -delete_vias 1 -area "{$cur_x1 $y1 $cur_x2 $y2}"
        update_power_vias -add_vias 1 -area "{$cur_x1 $y1 $cur_x2 $y2}" -via_columns 6 -via_rows 5
    }
  }
  foreach coords $single_sets {
    lassign $coords x1 y1 x2 y2
    update_power_vias -delete_vias 1 -area "{$x1 $y1 $x2 $y2}"
    update_power_vias -add_vias 1 -area "{$x1 $y1 $x2 $y2}" -via_columns 6 -via_rows 5
  }
}

update_power_vias_for_drc

check_timing
time_design -pre_place -report_prefix preplace -report_dir reports/STA

add_well_taps -cell_interval 50 -cell TAPCELLBWP7T

foreach inst_obj [get_db insts] {
      set cell_obj [get_db $inst_obj .base_cell]
      if { [get_db $cell_obj .name] == "PAD50LAU_TRL"} {
         set_db $inst_obj .place_status fixed
      }
}
#-----------placement-----------
source ./pg_keepout.tcl
set_db place_global_clock_power_driven true
set_db place_global_clock_power_driven_effort high
set_db place_global_activity_power_driven true
set_db place_global_activity_power_driven_effort high
set_db place_detail_use_check_drc true
set_db design_bottom_routing_layer 1
set_db design_top_routing_layer 4

check_design -type place -out_file reports/design_placement_check.txt
set_multi_cpu_usage -local_cpu 20
place_opt_design -report_dir reports/STA

set_db add_tieoffs_cells { TIEHBWP7T TIELBWP7T }
set_db add_tieoffs_max_distance 50
add_tieoffs

delete_assigns -add_buffer
reorder_scan 
write_db out/scan_order
#-----CTS----
time_design -pre_cts -report_dir reports/STA
set_db cts_inverter_cells {CKND0BWP7T CKND10BWP7T CKND12BWP7T CKND1BWP7T CKND2BWP7T CKND3BWP7T CKND4BWP7T CKND6BWP7T CKND8BWP7T}
set_db cts_buffer_cells {CKBD0BWP7T CKBD10BWP7T CKBD12BWP7T CKBD1BWP7T CKBD2BWP7T CKBD3BWP7T CKBD4BWP7T CKBD6BWP7T CKBD8BWP7T}
set_db cts_update_io_latency false

clock_design
report_clock_trees -summary -out_file reports/report_clock_trees.rpt
report_skew_groups  -summary -out_file reports/report_ccopt_skew_groups.rpt

set_interactive_constraint_modes [all_constraint_modes -active]
reset_clock_tree_latency [all_clocks]
set_propagated_clock [all_clocks]
set_interactive_constraint_modes []

opt_design -post_cts        -report_dir reports/STA
time_design -post_cts       -report_dir reports/STA
opt_design -post_cts -hold -report_dir reports/STA
time_design -post_cts -hold -report_dir reports/STA
#----------route------------
assign_io_pins
check_drc
delete_routes -regular_wire_with_drc
route_design
check_drc
route_eco -fix_drc -layer_range 2:6
check_drc

fix_drc_with_patch -layer_range 2:6
set_route_attributes -nets clk -preferred_extra_space_tracks 2 
set_db route_design_detail_use_multi_cut_via_effort medium
set_db route_design_with_timing_driven 1 
set_db route_design_with_si_driven 1 
route_design

check_antenna
set_db route_design_detail_fix_antenna true
set_db route_design_antenna_cell_name "ANTENNABWP7T"
set_db route_design_antenna_diode_insertion true

route_global_detail
check_antenna

set_db extract_rc_engine post_route
set_db extract_rc_effort_level medium
set_db delaycal_enable_si true
set_db timing_analysis_type ocv

opt_design -post_route -setup -hold -report_dir reports/STA

delete_routes -net VDDPST
delete_routes -net VSSPST

set_db add_fillers_cells {FILL64BWP7T FILL32BWP7T FILL16BWP7T FILL8BWP7T FILL4BWP7T FILL2BWP7T FILL1BWP7T}
add_fillers

check_drc           -out_file reports/check_drc.rpt
check_connectivity  -out_file reports/check_connectivity.rpt

set_db extract_rc_engine post_route
set_db extract_rc_effort_level signoff
set_db extract_rc_coupled true
#----------rc extract-------
set quantusLayerMap [getenv QUANTUS_LAYERMAP]
set_db extract_rc_lef_tech_file_map $quantusLayerMap
extract_rc

write_parasitics -rc_corner default_emulate_rc_corner -spef_file out/design_default_rc.spef
write_db out/final_route.db

set streamout_map [getenv STREAMOUT_MAP]

if {![info exists ::env(MERGEGDS)] } {
	write_stream out/${top}.gds
} else {
	set mergegds [getenv MERGEGDS]
	write_stream out/${top}.gds -map_file $streamout_map -merge $mergegds -unit 1000
}

exit
