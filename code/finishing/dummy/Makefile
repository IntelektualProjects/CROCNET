# Makefile for dummy insertion
# Copyright (c) 2025 Worcester Polytechnic Institute
# Patrick Schaumont and Dillibabu Shanmugam

dummy:
	calibre -drc -hier -turbo 40 Dummy_Metal_Calibre_0.18um.214a
	calibre -drc -hier -turbo 40 Dummy_OD_PO_Calibre_0.18um.215_2a
	calibredrv -a layout filemerge -append \
			-topcell "chip_sr" \
			-in ../sealring/chip_sr.gds \
			-in DM.gds \
			-in DOD.gds \
			-out finish.gds

clean:
	rm -f finish.gds DOD* DM* *~
