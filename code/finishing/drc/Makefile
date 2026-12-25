# Makefile for DRC
# Copyright (c) 2025 Worcester Polytechnic Institute
# Patrick Schaumont and Dillibabu Shanmugam

drc:
	calibre -drc -hier -turbo 40 deck/CLM18_LM16_LM152_6M.215_5a
	calibre -drc -hier -turbo 40 deck/CLM18_LM16_LM152_6M_ANT.215_5a
	calibre -drc -hier -turbo 40 deck/C18_WIRE_BOND_6M.19_2a
	@echo "---> Layout DRC"
	@python3 drcfilter.py 000_FULLAYOUT.rep
	@echo "---> Antenna DRC"
	@python3 drcfilter.py 000_ANTENNA.rep
	@echo "---> Wirebond DRC"
	@python3 drcfilter.py 000_WIREBOND.rep


clean:
	rm -f DNW.R* M1* M2* M3* M4* M5* M6* MD* MPM* OD* via1* via2* via3* via4* via5* A.R* ESD* HIA* MOM* PO* 000* *~ *.log *.density Calibre*
