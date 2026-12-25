# Genus Synthesis
# Copyright (c) 2025 Worcester Polytechnic Institute
# Patrick Schaumont and Dillibabu Shanmugam

set_db design_process_node 180

if {![info exists ::env(TIMINGLIBS)] } {
     puts "Error: missing TIMINGLIBS" 
     exit(0)
} 
if {![info exists ::env(LEF)]} {
    puts "Error: missing LEF"
    exit 0
}
if {![info exists ::env(QRC)]} {
    puts "Error: missing QRC"
    exit 0
}
if {![info exists ::env(RTLFLIST)]} {
    puts "Error: missing RTLFLIST"
    exit 0
}

read_libs [getenv TIMINGLIBS]

set lefList [getenv LEF]
read_physical -lef $lefList

set qrc [getenv QRC]
read_qrc $qrc

set rtlflist [getenv RTLFLIST]

set_db init_hdl_search_path ../rtl/
read_hdl -language sv -f $rtlflist

if {![info exists ::env(TOP)] } {
  set top "default"
} else {
    set top [getenv TOP]
}

elaborate $top
check_design -unresolved

if {![info exists ::env(SDC)] } {
    puts "Error: missing SDC" 
    exit(0)
} 
read_sdc [getenv SDC]

set_db [get_db insts IO_*] .dont_touch true

suspend

set_db syn_generic_effort low
set_db syn_map_effort low
set_db syn_opt_effort low

syn_generic
syn_map
ungroup -flatten -all
syn_opt

report_timing > reports/${top}_report_timing.rpt
report_power  > reports/${top}_report_power.rpt
report_area   > reports/${top}_report_area.rpt
report_qor    > reports/${top}_report_qor.rpt

set outputnetlist     ../syn/syn_output/${top}_netlist.v
set outputconstraints ../syn/syn_output/${top}_constraints.sdc
set outputdelays      ../syn/syn_output/${top}_delays.sdf
set outputdb	      ../syn/syn_output/db/${top}
write_hdl > $outputnetlist
write_sdc > $outputconstraints
write_sdf -timescale ns -nonegchecks -recrem split -edges check_edge  -setuphold split > $outputdelays
write_design \
    -base_name $outputdb \
    -innovus \
    -db
exit
 
