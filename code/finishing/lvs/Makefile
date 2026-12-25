# Makefile for lvs
# Copyright (c) 2025 Worcester Polytechnic Institute
# Patrick Schaumont and Dillibabu Shanmugam

lvs:
	python3 ./addpins.py
	calibre -lvs -hier -turbo 40 -spice layout_netlist.spi calibre.lvs


clean:
	rm -rf _* svdb*  rm *.results *.summary *report *.ext *.spi *.v query_results *.tcl
	rm -rf Calibre* *.svf *.log *.sp *.db *.sum *.rep runset *.shorts
	rm -f *gds *~


