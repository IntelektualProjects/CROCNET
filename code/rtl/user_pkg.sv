// Copyright 2024 ETH Zurich and University of Bologna.
// Solderpad Hardware License, Version 0.51, see LICENSE for details.
// SPDX-License-Identifier: SHL-0.51
//
// Authors:
// - Philippe Sauter <phsauter@iis.ee.ethz.ch>
//
// ECE574: added the Ethernet port (croc_eth) as user subordinate 1.

`include "register_interface/typedef.svh"
`include "obi/typedef.svh"

package user_pkg;

  ////////////////////////////////
  // User Manager Address maps //
  ///////////////////////////////

  // None


  /////////////////////////////////////
  // User Subordinate Address maps ////
  /////////////////////////////////////

  localparam int unsigned NumUserDomainSubordinates = 1;

  // Ethernet port: 4 KB window at 0x2000_2000
  //   0x000-0x063 registers, 0x400-0x5FF TX buffer, 0x600-0x7FF RX buffer
  // Must match ETH_BASE_ADDR in sw/ethloop/eth.h
  localparam bit [31:0] UserEthAddrOffset   = croc_pkg::UserBaseAddr + 32'h0000_2000; // 32'h2000_2000
  localparam bit [31:0] UserEthAddrRange    = 32'h0000_1000;          // every subordinate has at least 4KB

  localparam int unsigned NumDemuxSbrRules  = NumUserDomainSubordinates; // number of address rules in the decoder
  localparam int unsigned NumDemuxSbr       = NumDemuxSbrRules + 1; // additional OBI error, used for signal arrays

  // Enum for bus indices
  typedef enum int {
    UserError = 0,
    UserEth   = 1
  } user_demux_outputs_e;

  // Address rules given to address decoder
  localparam croc_pkg::addr_map_rule_t [NumDemuxSbrRules-1:0] user_addr_map = '{
    '{ idx: UserEth, start_addr: UserEthAddrOffset, end_addr: UserEthAddrOffset + UserEthAddrRange }
  };

endpackage
