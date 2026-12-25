# Netlist Extraction from Innovus Database
# Copyright (C) 2025 Worcester Polytechnic Institute
# Patrick Schaumont and Dillibabu Shanmugam

if {![info exists ::env(STD_CELL_SPI)] } {
   puts "Error: missing STD_CELL_SPI"
   exit(0)
}
if {![info exists ::env(IO_CELL_SPI)] } {
   puts "Error: missing IO_CELL_SPI"
   exit(0)
}

read_db out/final_route.db

write_netlist \
        -exclude_leaf_cells \
	-phys \
	-flatten_bus \
	-exclude_insts_of_cells {TAPCELLBWP7T FILL64BWP7T FILL32BWP7T FILL16BWP7T FILL8BWP7T FILL4BWP7T FILL2BWP7T FILL1BWP7T PFILLER20 PFILLER10 PFILLER5 PFILLER1 PFILLER05 PFILLER0005 PCORNER PAD50LAU_TRL} \
	./out/lvs_source_netlist.v

v2lvs -log ./reports/v2lvs.log \
	-v ./out/lvs_source_netlist.v \
    -lsp [getenv STD_CELL_SPI] \
	-s [getenv STD_CELL_SPI] \
    -lsp [getenv IO_CELL_SPI] \
	-s [getenv IO_CELL_SPI] \
	-s0 VSS \
	-s1 VDD \
	-o ./out/lvs_source_netlist.spi

exit
