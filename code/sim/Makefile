# Makefile for RTL and Gate Level simulation using Modelsim
# Copyright (c) 2025 Worcester Polytechnic Institute
# Patrick Schaumont and Dillibabu Shanmugam

export PATH := /opt/riscv/bin:$(PATH)

GCC_VERSION := $(shell riscv64-unknown-elf-gcc -dumpversion)
export LD_LIBRARY_PATH := $(LD_LIBRARY_PATH):/opt/riscv/lib/gcc/riscv64-unknown-elf/$(GCC_VERSION)
export LDFLAGS := -fno-use-linker-plugin

PROGRAM ?= helloworld
SW_HEX := ../sw/bin/$(PROGRAM).hex
SW_C_SRCS := $(wildcard sw/*.c)
SW_H_SRCS := $(wildcard sw/*.h)
SW_S_SRCS := $(wildcard sw/*.S)
SW_LD_SRCS := $(wildcard sw/*.ld)

NETLIST:=../syn/syn_output/chip_netlist.v
SDFFILE:="../syn/syn_output/chip_delays.sdf"

CELLS := \
  /opt/libraries/tsmc/tsmc18/digital/Front_End/verilog/tcb018gbwp7t_270a/tcb018gbwp7t.v \
  /opt/libraries/tsmc/tsmc18/digital/Front_End/verilog/tpd018nv_260a/tpd018nv.v

VLOG_ARGS  := -svinputport=compat
VSIM_ARGS  := -t 1ns -voptargs=+acc
VSIM_ARGS += -suppress vsim-3009 -suppress vsim-8683 -suppress vsim-8386 -suppress vsim-3601

FLIST := chip.flist

all:
	@echo "Targets are:(e.g. make <Targets> PROGRAM=addition)"
	@echo "   chip_sim_rtl PROGRAM=<program_name>         Simulate chip-level RTL which is a wrapper on chip"
	@echo "   chip_sim_gtl PROGRAM=<program_name>         Simulate chip-level gate netlist which is a wrapper on chip"
	@echo "   chip_sim_gtl_scan PROGRAM=<program_name>    Simulate to test scan chain on chip module"
	@echo "   map                                         map scan dump binary to corresponding signals "
	@echo "   clean                                       Remove intermediate results"

chip_sim_rtl:
	rm -rf vsim/work
	vlog $(VLOG_ARGS) $(CELLS)
	vlog $(VLOG_ARGS) -f $(FLIST) ../rtl/riscv-dbg/tb/jtag_test_simple.sv tb_chip.sv
	vsim -c +binary="$(realpath $(SW_HEX))" tb_chip $(VSIM_ARGS) -do wave.do

chip_sim_gtl:
	@echo "Compiling netlist for gate level simulation..."
	rm -rf vsim/work
	vlog $(VLOG_ARGS) $(CELLS)
	vlog $(VLOG_ARGS) +define+GATELEVEL +define+OP_ASIC_STUFF $(NETLIST) -f $(FLIST) ../rtl/riscv-dbg/tb/jtag_test_simple.sv tb_chip.sv
	vsim -c work.tb_chip \
             +define+GATELEVEL \
	     +define+OP_ASIC_STUFF \
             +binary="$(realpath $(SW_HEX))" \
             +notimingchecks \
             -sdfnoerror -sdfnowarn \
             -sdfmax /tb_chip/u_chip=$(SDFFILE) \
             $(VSIM_ARGS) \
             -do wave.do

chip_sim_gtl_scan:
	@echo "Compiling scan chain for simulation..."
	rm -rf vsim/work
	vlog $(VLOG_ARGS) $(CELLS)
	vlog $(VLOG_ARGS) +define+GATELEVEL +define+SCANDUMP -f $(FLIST) $(NETLIST) ../rtl/riscv-dbg/tb/jtag_test_simple.sv tb_chip.sv
	vsim -c work.tb_chip \
             +define+GATELEVEL \
	     +define+SCANDUMP \
	     +binary="$(realpath $(SW_HEX))" \
             +notimingchecks \
             -sdfnoerror -sdfnowarn \
             -sdfmax /tb_chip/u_chip=$(SDFFILE) \
             $(VSIM_ARGS) \
             -do wave.do
map: 
	python3 map.py
	python3 parse.py scan_dump.txt parse_out.csv

$(SW_HEX): $(SW_C_SRCS) $(SW_H_SRCS) $(SW_S_SRCS) $(SW_LD_SRCS)
	$(MAKE) -C ../sw/ compile

software: $(SW_HEX)
sw: $(SW_HEX)

.PHONY: top_sim_rtl chip_sim_rtl chip_sim_gtl rtl_sim rtl_sim_batch jtag_sim_batch software sw clean

clean:
	rm -rf transcript work vsim/work outputs reports *.log* *.cmd* *.vcd *.wlf *~ fv *.txt *.csv *.gtkw 

