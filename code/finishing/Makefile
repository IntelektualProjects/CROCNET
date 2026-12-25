# Makefile for Chip Finishing: dummy metal+od/po fill, DRC, LVS
# Copyright (c) 2025 Worcester Polytechnic Institute
# Patrick Schaumont and Dillibabu Shanmugam

PROJECTID = crocdesign

all:
	@echo "Targets are: "
	@echo "    sr       - insert sealring"
	@echo "    dm       - insert dummy metal and od"
	@echo "    dr       - run DRC"
	@echo "    lv       - run LVS"
	@echo "    to       - prepare tapeout submission"
	@echo "    clean    - remove intermediate results"
	@echo " "
	@echo "--> Project ID" $(PROJECTID)
	@echo " "

sealring/chip_sr.gds: ../layout/out/chip.gds
	cd sealring; python3 ./merge.py; cd ..

sr: sealring/chip_sr.gds

dummy/finish.gds: sealring/chip_sr.gds
	cd dummy; make; cd ..

dm: dummy/finish.gds

drc/000_FULLAYOUT.rep: dummy/finish.gds
	cd drc; make drc; cd ..

dr: drc/000_FULLAYOUT.rep

lvs/lvs.rep: ../layout/out/chip.gds
	cd lvs; make lvs; cd ..

lv: lvs/lvs.rep

to: dummy/finish.gds drc/000_FULLAYOUT.rep
	cp dummy/finish.gds tapeout/$(PROJECTID).gds
	cp drc/000_FULLAYOUT.rep tapeout/main_summary.rep
	cp drc/000_ANTENNA.rep tapeout/antenna_summary.rep
	cp drc/000_WIREBOND.rep tapeout/wirebond_summary.rep
	sha1sum tapeout/* >tapeout/sha1sum.txt

clean:
	rm -f sealring/chip_sr.gds
	cd dummy; make clean; cd ..
	cd drc; make clean; cd ..
	cd lvs; make clean; cd ..
	rm -f *~ tapeout/*
