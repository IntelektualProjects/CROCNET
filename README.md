# CROCNET
A 100 Mbps full-duplex Ethernet MAC for the [Croc](https://github.com/pulp-platform/croc) RISC-V SoC, built as the final project for ECE 574 Advanced Digital Design at WPI (Fall 2026, Prof. Schaumont) and taken through the class TSMC 180 nm flow (2 × 2 mm die).
 
Made by Shreyas Potnuru and Jerson Suarez

# Functionality
- Sends and receives raw Ethernet frames (EtherType 0x88B5) over an RMII PHY interface
- 50 MHz clock shared with the SoC, 2 bits per clock = 100 Mbps line rate
- CRC-32 generation and checking, padding, preamble/SFD, 96-bit inter-frame gap
- Filters received frames by destination and source MAC
- 256-byte TX and RX buffers, memory-mapped on Croc's OBI bus at `0x2000_2000`
- Status counters and interrupts (TX done, RX done, RX overflow, TX error)
- The CPU copies payloads in and out of the buffers itself (no DMA)
# Repository Architecture
```
code/
  rtl/ethernet/    the Ethernet port (crc32_d8, rmii, ethernet_tx, ethernet_rx,
                   eth_buf, eth_sram, eth_regs, eth_top, croc_eth)
  rtl/             Croc files changed for integration (user_pkg, user_domain,
                   croc_soc, chip)
  eth_tb/          block and system-level testbenches, Makefile, mutation test
  sw/ethloop/      loopback test program and header-only driver (eth.h)
  sim/ syn/ layout/ finishing/   class flow: simulation, Genus, Innovus, Calibre
doc/               final report and presentation slides
```
## Pins
 
| Signal  | Pad       |
|---------|-----------|
| TXD0    | bottom_9  |
| TXD1    | bottom_10 |
| TX_EN   | right_8   |
| RXD0    | right_9   |
| RXD1    | right_10  |
| CRS_DV  | right_11  |
 
REF_CLK is the system clock (top_0).

## Results (TSMC 180 nm, 50 MHz)
 
| | |
|---|---|
| Ethernet port area | 0.427 mm² (24.6% of chip logic; the buffers are 94% of it) |
| Timing | met at 50 MHz (+1.13 ns setup slack post-synthesis) |
| Chip power (post-layout, vectorless) | 164.8 mW |
 
## Notes
 
- PDK files, netlists, GDS and other tool outputs are scrubbed from this repo.
- The class flow scripts come from the WPI180DF26 Croc reference flow
- Buffer size is a parameter (`BufBytes`). 256 B and 512 B were tested.
 
