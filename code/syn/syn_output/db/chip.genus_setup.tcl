################################################################################
#
# Genus(TM) Synthesis Solution setup file
# Created by Genus(TM) Synthesis Solution 21.19-s055_1
#   on 12/11/2026 02:50:37
#
# This file can only be run in Genus Common UI mode.
#
################################################################################


# This script is intended for use with Genus(TM) Synthesis Solution version 21.19-s055_1


# Remove Existing Design
################################################################################
if {[::legacy::find -design design:chip] ne ""} {
  puts "** A design with the same name is already loaded. It will be removed. **"
  delete_obj design:chip
}


# To allow user-readonly attributes
################################################################################
::legacy::set_attribute -quiet force_tui_is_remote 1 /


# Libraries
################################################################################
::legacy::set_attribute library {/opt/libraries/tsmc/tsmc18/digital/Front_End/timing_power_noise/NLDM/tcb018gbwp7t_270a/tcb018gbwp7ttc.lib /opt/libraries/tsmc/tsmc18/digital/Front_End/timing_power_noise/NLDM/tpd018nv_280a/tpd018nvtc.lib} /

::legacy::set_attribute lef_library {/opt/libraries/tsmc/tsmc18/digital/Back_End/lef/tcb018gbwp7t_270a/lef/tcb018gbwp7t_6lm.lef /opt/libraries/tsmc/tsmc18/digital/Back_End/lef/tpd018nv_280a/mt_2/6lm/lef/tpd018nv_6lm.lef /opt/libraries/tsmc/tsmc18/digital/Back_End/lef/tpd018nv_280a/mt_2/6lm/lef/antenna_6lm.lef /opt/libraries/tsmc/tsmc18/digital/Back_End/lef/tpb018v_190a/cup/6lm/lef/tpb018v_6lm.lef} /
::legacy::set_attribute qrc_tech_file /opt/libraries/tsmc/tsmc18/Cadence/RC_extraction/cm018g_1p6m_4x1u_mim5_40k_typical/qrcTechFile /


# Design
################################################################################
read_netlist -top chip ../syn/syn_output/db/chip.v
read_metric -id current ../syn/syn_output/db/chip.metrics.json

phys::read_script ../syn/syn_output/db/chip.g
puts "\n** Restoration Completed **\n"


# Data Integrity Check
################################################################################
# program version
if {"[string_representation [::legacy::get_attribute program_version /]]" != "21.19-s055_1"} {
   mesg_send [::legacy::find -message /messages/PHYS/PHYS-91] "golden program_version: 21.19-s055_1  current program_version: [string_representation [::legacy::get_attribute program_version /]]"
}
# license
if {"[string_representation [::legacy::get_attribute startup_license /]]" != "Genus_Synthesis"} {
   mesg_send [::legacy::find -message /messages/PHYS/PHYS-91] "golden license: Genus_Synthesis  current license: [string_representation [::legacy::get_attribute startup_license /]]"
}
# slack
set _slk_ [::legacy::get_attribute slack design:chip]
if {[regexp {^-?[0-9.]+$} $_slk_]} {
  set _slk_ [format %.1f $_slk_]
}
if {$_slk_ != "1125.8"} {
   mesg_send [::legacy::find -message /messages/PHYS/PHYS-92] "golden slack: 1125.8,  current slack: $_slk_"
}
unset _slk_
# multi-mode slack
# tns
set _tns_ [::legacy::get_attribute tns design:chip]
if {[regexp {^-?[0-9.]+$} $_tns_]} {
  set _tns_ [format %.0f $_tns_]
}
if {$_tns_ != "0"} {
   mesg_send [::legacy::find -message /messages/PHYS/PHYS-92] "golden tns: 0,  current tns: $_tns_"
}
unset _tns_
# cell area
set _cell_area_ [::legacy::get_attribute cell_area design:chip]
if {[regexp {^-?[0-9.]+$} $_cell_area_]} {
  set _cell_area_ [format %.0f $_cell_area_]
}
if {$_cell_area_ != "1863657"} {
   mesg_send [::legacy::find -message /messages/PHYS/PHYS-92] "golden cell area: 1863657,  current cell area: $_cell_area_"
}
unset _cell_area_
# net area
set _net_area_ [::legacy::get_attribute net_area design:chip]
if {[regexp {^-?[0-9.]+$} $_net_area_]} {
  set _net_area_ [format %.0f $_net_area_]
}
if {$_net_area_ != "592300"} {
   mesg_send [::legacy::find -message /messages/PHYS/PHYS-92] "golden net area: 592300,  current net area: $_net_area_"
}
unset _net_area_
