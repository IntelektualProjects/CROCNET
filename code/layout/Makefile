# Makefile for layout
# Copyright (c) 2025 Worcester Polytechnic Institute
# Patrick Schaumont and Dillibabu Shanmugam

TOP=chip

STD_CELL_GDS=/opt/libraries/tsmc/tsmc18/digital/Back_End/gds/tcb018gbwp7t_270a/tcb018gbwp7t.gds
IO_CELL_GDS=/opt/libraries/tsmc/tsmc18/digital/Back_End/gds/tpd018nv_280a/mt_2/6lm/tpd018nv.gds
BOND_CELL_GDS=/opt/libraries/tsmc/tsmc18/digital/Back_End/gds/tpb018v_190a/cup/6lm/tpb018v.gds

CHIPIO_PADFRAME=../chip/pad_ring.io

QRC=/opt/libraries/tsmc/tsmc18/Cadence/RC_extraction/cm018g_1p6m_4x1u_mim5_40k_typical/qrcTechFile

QUANTUS_LAYERMAP=../stdcelllib/tsmc180.layermap
STREAMOUT_MAPFILE=../stdcelllib/streamOut.tsmc.map

STD_CELL_SPI=/opt/libraries/tsmc/tsmc18/digital/Back_End/spice/tcb018gbwp7t_270a/tcb018gbwp7t_270a.spi
IO_CELL_SPI=/opt/libraries/tsmc/tsmc18/digital/Back_End/spice/tpd018nv_270a/tpd018nv_1_2.spi

info:
	@echo "Targets are"
	@echo "  layout  - place and route with innovus"
	@echo "  lvsprep - convert netlist to Spice for LVS"
	@echo "  save    - backup current run and drc to ../results" 
	@echo "  clean   - remove intermeduate results"
	@echo " "
	@echo "Design configuration"
	@echo "Standard Cell GDS:     $(STD_CELL_GDS)"
	@echo "IO Cell GDS:           $(IO_CELL_GDS)"
	@echo "Bond Cell GDS:         $(BOND_CELL_GDS)"
	@echo "QRC:                   $(QRC)"
	@echo "Standard Cell Spice:   $(STD_CELL_SPI)"
	@echo "IO Cell Spice:         $(IO_CELL_SPI)"

layout:
	TOP=$(TOP) \
	MERGEGDS='$(STD_CELL_GDS) $(IO_CELL_GDS) $(BOND_CELL_GDS)' \
	CHIPIO_PADFRAME=$(CHIPIO_PADFRAME) \
	SYN_TCL_SETUP=../syn/syn_output/db/chip.invs_setup.tcl \
	QUANTUS_LAYERMAP=$(QUANTUS_LAYERMAP) \
	STREAMOUT_MAP=$(STREAMOUT_MAPFILE) \
	innovus -stylus -no_gui -files run_innovus.tcl

lvsprep:
	STD_CELL_SPI=$(STD_CELL_SPI) \
	IO_CELL_SPI=$(IO_CELL_SPI) \
	innovus -stylus -no_gui -files run_lvsprep.tcl

results_dir := ../results
timestamp := $(shell date +"%Y%m%d_%H%M%S")
run_dir := $(results_dir)/run_$(timestamp)

save:
	@mkdir -p $(run_dir)/
	@rsync -a ./ $(run_dir)/
	@rsync -a ../finishing $(run_dir)/
	@echo "Saved results to: $(run_dir)"

clean:
	rm -rf mp_data* *.gds innovus.cmd* innovus.log* out reports pin* addRing.log* fp_details.txt *.rpt* rc_model.bin streamOut.map qrc*.log 
	rm -rf *~ .~
