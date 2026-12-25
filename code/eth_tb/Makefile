# =============================================================================
# Ethernet port testbenches -- run from this folder
# -----------------------------------------------------------------------------
#   make                     run every testbench (block level, then system)
#   make tb_rmii             run one testbench
#   make tb_rmii WAVES=1     ...and write tb_rmii.vcd (open with gtkwave, or
#                            use SIM=questa GUI=1 for the ModelSim wave window)
#   make BUF=512             run everything with 512 B buffers instead of 256
#   make SIM=questa          use Questa/ModelSim (the class server) instead of
#                            Verilator (the WSL tools container)
#   make tb_rmii SIM=questa GUI=1   open ModelSim with all signals in the wave window
#   make clean
#
# Where the RTL comes from:
#   RTL    : ../rtl/ethernet if it exists (the WPI180D flow), else ../rtl
#   TCSRAM : the flow's ../rtl/tc_sram.sv if it exists, else the copy here
# Override either on the command line, e.g.  make RTL=/path/to/ethernet
# =============================================================================
.RECIPEPREFIX = >

SIM    ?= verilator
BUF    ?= 256
WAVES  ?= 0
GUI    ?= 0
RTL    ?= $(firstword $(wildcard ../rtl/ethernet) ../rtl)
TCSRAM ?= $(RTL)/eth_sram.sv

BLOCK  := tb_crc32_d8 tb_rmii tb_ethernet_rx tb_ethernet_tx tb_eth_buf tb_eth_regs
SYSTEM := tb_eth_top
ALL    := $(BLOCK) $(SYSTEM)

# RTL files each testbench needs (the DUT and what it instantiates)
FILES_tb_crc32_d8    := $(RTL)/crc32_d8.sv
FILES_tb_rmii        := $(RTL)/rmii.sv
FILES_tb_ethernet_rx := $(RTL)/crc32_d8.sv $(RTL)/ethernet_rx.sv
FILES_tb_ethernet_tx := $(RTL)/crc32_d8.sv $(RTL)/ethernet_tx.sv
FILES_tb_eth_buf     := $(TCSRAM) $(RTL)/eth_buf.sv
FILES_tb_eth_regs    := $(RTL)/eth_regs.sv
FILES_tb_eth_top     := $(TCSRAM) $(addprefix $(RTL)/,crc32_d8.sv rmii.sv ethernet_rx.sv \
                          ethernet_tx.sv eth_buf.sv eth_regs.sv eth_top.sv croc_eth.sv)

.PHONY: all block system clean $(ALL)
all: block system
block: $(BLOCK)
system: $(SYSTEM)

ifeq ($(SIM),questa)
# ------------------------------------------------------------------ Questa
VSIM_DO := $(if $(filter 1,$(GUI)),"add wave -r /*; run -all","run -all; quit -f")
VSIM_C  := $(if $(filter 1,$(GUI)),,-c)
$(ALL):
> @rm -rf work_$@ && vlib work_$@ > /dev/null
> @vlog -sv -work work_$@ tb_eth_pkg.sv $(FILES_$@) $@.sv > build_$@.log 2>&1 \
>   || { echo "$@: BUILD FAILED"; grep -E "Error" build_$@.log | head; exit 1; }
> @vsim $(VSIM_C) -work work_$@ -gBUF=$(BUF) -voptargs=+acc $@ $(if $(filter 1,$(WAVES)),+vcd) \
>   -do $(VSIM_DO) > run_$@.log 2>&1; grep -F "***" run_$@.log || echo "$@: no result (see run_$@.log)"
else
# ------------------------------------------------------------------ Verilator
VFLAGS := --binary --timing -Wno-fatal -Wno-lint -Wno-style -GBUF=$(BUF) \
          $(if $(filter 1,$(WAVES)),--trace)
$(ALL):
> @verilator $(VFLAGS) --top-module $@ tb_eth_pkg.sv $(FILES_$@) $@.sv \
>   --Mdir obj_$@ -o $@ > build_$@.log 2>&1 || { echo "$@: BUILD FAILED"; grep -E "%Error" build_$@.log | head; exit 1; }
> @./obj_$@/$@ $(if $(filter 1,$(WAVES)),+vcd) > run_$@.log 2>&1; grep -F "***" run_$@.log || echo "$@: no result (see run_$@.log)"
endif

clean:
> rm -rf obj_* work_* build_*.log run_*.log *.vcd transcript vsim.wlf modelsim.ini
