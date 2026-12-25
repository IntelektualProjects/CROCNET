# Constraints for Croc Synthesis on TSMC 180
# Copyright (c) 2025 Worcester Polytechnic Institute
# Patrick Schaumont and Dillibabu Shanmugam

if {![info exists ::env(CLOCKPERIOD)] } {
  set TCK_SYS 20.0
} else {
  set TCK_SYS [getenv CLOCKPERIOD]
}

set CROC            i_croc_soc/i_croc
set USER            i_croc_soc/i_user
set IBEX            $CROC/i_core_wrap.i_ibex
set JTAG            $CROC/i_dmi_jtag


set_load    [expr 2 * 5.0 + 5.0]  [all_outputs]   ;# 2 × 5pF pad + 5pF trace
set_driving_cell [all_inputs]   -lib_cell PDDW0812SCDG    -pin C
set_driving_cell [all_outputs]  -lib_cell PDDW0812SCDG    -pin PAD
set top_0 clk_i
set top_4 ref_clk_i
set left_0 jtag_tck_i
set top_1 rst_ni
set right_0 ro_clk
set right_1 ro_rst_n

create_clock -name clk_sys -period $TCK_SYS [get_ports top_0]

set TCK_JTG 20.0
create_clock -name clk_jtg -period $TCK_JTG [get_ports left_0]

set TCK_RTC 20.0
create_clock -name clk_rtc -period $TCK_RTC [get_ports top_4]

set TCK_RO_CLK 20.0
create_clock -name clk_ro -period $TCK_RO_CLK [get_ports right_0]


set_clock_groups -asynchronous -allow_paths -name clk_groups_async \
     -group {clk_rtc} \
     -group {clk_jtg} \
     -group {clk_sys} \
     -group {clk_ro}

set_clock_uncertainty 0.1 [all_clocks]
set_clock_transition  0.25 [all_clocks]


set JTAG_ASYNC_REQ [get_nets i_croc_soc_i_croc_i_dmi_jtag_i_dmi_cdc_i_cdc_req_async_req]
set JTAG_ASYNC_RSP [get_nets i_croc_soc_i_croc_i_dmi_jtag_i_dmi_cdc_i_cdc_req_async_ack]

set_false_path -hold                  -through $JTAG_ASYNC_REQ
set_max_delay  [expr $TCK_SYS * 0.35] -through $JTAG_ASYNC_REQ -ignore_clock_latency

set_false_path -hold                  -through $JTAG_ASYNC_RSP
set_max_delay  [expr $TCK_SYS * 0.35] -through $JTAG_ASYNC_RSP -ignore_clock_latency


set_input_delay -max [expr $TCK_JTG * 0.10] [get_ports top_1]
set_false_path  -hold -from [get_ports top_1]
set_max_delay  $TCK_SYS  -from [get_ports top_1]


set left_3 jtag_tdi_i
set left_2 jtag_tms_i
set bottom_0 jtag_tdo_o
set left_1 jtag_trst_ni
set_input_delay  -min -add_delay -clock clk_jtg [expr $TCK_JTG * 0.10] [get_ports {left_3 left_2}]
set_input_delay  -max -add_delay -clock clk_jtg [expr $TCK_JTG * 0.50] [get_ports {left_3 left_2}]

set_output_delay -min -add_delay -clock clk_jtg [expr $TCK_JTG * 0.10 / 2.0] [get_ports bottom_0]
set_output_delay -max -add_delay -clock clk_jtg [expr $TCK_JTG * 0.50 / 2.0] [get_ports bottom_0]

set_input_delay  -max [expr $TCK_JTG * 0.10] [get_ports left_1]
set_false_path  -hold  -from [get_ports left_1]
set_max_delay    $TCK_JTG  -from [get_ports left_1]

#-----------UART ---------
set left_4 uart_rx_i
set bottom_1 uart_tx_o

set_input_delay  -min -add_delay -clock clk_sys [ expr $TCK_SYS * 0.10 ] [get_ports left_4]
set_input_delay  -max -add_delay -clock clk_sys [ expr $TCK_SYS * 0.30 ] [get_ports left_4]
set_output_delay -min -add_delay -clock clk_sys [ expr $TCK_SYS * 0.10 ] [get_ports bottom_1]
set_output_delay -max -add_delay -clock clk_sys [ expr $TCK_SYS * 0.30 ] [get_ports bottom_1]
#--------RO------------------
set_input_delay \
  -clock   clk_ro \
  -max     [expr $TCK_RO_CLK * 0.10] \
  [get_ports right_1]

set_false_path \
  -from    [get_ports right_1] \
  -to      [get_clocks clk_ro]

set_max_delay \
  -from    [get_ports right_1] \
  -to      [get_clocks clk_ro] \
  $TCK_RO_CLK


