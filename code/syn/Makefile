# Makefile for synthesis and scan chain insertion
# Copyright (c) 2025 Worcester Polytechnic Institute
# Patrick Schaumont and Dillibabu Shanmugam

TOP=chip
CHIPCLK_NS=20.0 
RTLFLIST=sv.flist

STD_CELL_LIB=/opt/libraries/tsmc/tsmc18/digital/Front_End/timing_power_noise/NLDM/tcb018gbwp7t_270a/tcb018gbwp7ttc.lib
IO_LIB=/opt/libraries/tsmc/tsmc18/digital/Front_End/timing_power_noise/NLDM/tpd018nv_280a/tpd018nvtc.lib

SDC=../constraints/constraints_clk.sdc

CELL_LEF=/opt/libraries/tsmc/tsmc18/digital/Back_End/lef/tcb018gbwp7t_270a/lef/tcb018gbwp7t_6lm.lef
IO_LEF=/opt/libraries/tsmc/tsmc18/digital/Back_End/lef/tpd018nv_280a/mt_2/6lm/lef/tpd018nv_6lm.lef
BOND_LEF=/opt/libraries/tsmc/tsmc18/digital/Back_End/lef/tpb018v_190a/cup/6lm/lef/tpb018v_6lm.lef
IO_ANTENNA_LEF=/opt/libraries/tsmc/tsmc18/digital/Back_End/lef/tpd018nv_280a/mt_2/6lm/lef/antenna_6lm.lef

QRC=/opt/libraries/tsmc/tsmc18/Cadence/RC_extraction/cm018g_1p6m_4x1u_mim5_40k_typical/qrcTechFile

all:
	@echo "Targets are:"
	@echo "   syn:     Logic synthesis and physical database generation"
	@echo "   syn_dft: Logic synthesis with scanchain and physical database generation"
	@echo "   clean:   Remove intermediate results"

syn:
	TOP=$(TOP) \
	CLOCKPERIOD=$(CHIPCLK_NS) \
	RTLFLIST=$(RTLFLIST) \
	TIMINGLIBS='$(STD_CELL_LIB) $(IO_LIB)' \
	SDC=$(SDC) \
	LEF='$(CELL_LEF) $(IO_LEF) $(IO_ANTENNA_LEF) $(BOND_LEF)' \
        QRC=$(QRC) \
	genus -f run_genus.tcl

syn_dft:
	TOP=$(TOP) \
	CLOCKPERIOD=$(CHIPCLK_NS) \
	RTLFLIST=$(RTLFLIST) \
	TIMINGLIBS='$(STD_CELL_LIB) $(IO_LIB)' \
	SDC=$(SDC) \
	LEF='$(CELL_LEF) $(IO_LEF) $(IO_ANTENNA_LEF) $(BOND_LEF)' \
        QRC=$(QRC) \
	genus -f run_genus_dft.tcl

clean:
	rm -rf  syn_output *AllScanChains transcript work outputs reports wave.do genus.log* genus.cmd* *.vcd *.wlf *~ fv



