// =============================================================================
// croc_eth.sv  --  Croc wrapper: OBI structs <-> eth_top's flat ports
// -----------------------------------------------------------------------------
// One bus connection, like CORDIC/mmreg: the CPU reads/writes the port's
// registers and buffers through the user-domain subordinate bus.
//
// In rtl/user_domain.sv:
//
//   croc_eth #(
//     .obi_req_t ( sbr_obi_req_t ),
//     .obi_rsp_t ( sbr_obi_rsp_t )
//   ) i_eth (
//     .clk_i, .rst_ni,
//     .obi_req_i ( user_eth_obi_req ),
//     .obi_rsp_o ( user_eth_obi_rsp ),
//     ...RMII pins..., .irq_o ( eth_irq )
//   );
// =============================================================================
module croc_eth #(
  parameter type         obi_req_t = logic,
  parameter type         obi_rsp_t = logic,
  parameter int unsigned IdW       = 1,
  parameter int unsigned BufBytes  = 512        // size of EACH buffer (TX and RX)
) (
  input  logic       clk_i,
  input  logic       rst_ni,
  input  obi_req_t   obi_req_i,
  output obi_rsp_t   obi_rsp_o,
  // RMII pins
  input  logic [1:0] rmii_rxd_i,
  input  logic       rmii_crs_dv_i,
  input  logic       rmii_rx_er_i,
  output logic [1:0] rmii_txd_o,
  output logic       rmii_tx_en_o,
  // interrupt
  output logic       irq_o
);

  logic           gnt, rvalid, err;
  logic [31:0]    rdata;
  logic [IdW-1:0] rid;

  eth_top #(.IdW(IdW), .BufBytes(BufBytes)) i_top (
    .clk_i, .rst_ni,
    .rmii_rxd_i, .rmii_crs_dv_i, .rmii_rx_er_i, .rmii_txd_o, .rmii_tx_en_o,
    .obi_req_i    ( obi_req_i.req     ),
    .obi_gnt_o    ( gnt               ),
    .obi_addr_i   ( obi_req_i.a.addr  ),
    .obi_we_i     ( obi_req_i.a.we    ),
    .obi_be_i     ( obi_req_i.a.be    ),
    .obi_wdata_i  ( obi_req_i.a.wdata ),
    .obi_aid_i    ( obi_req_i.a.aid   ),
    .obi_rvalid_o ( rvalid            ),
    .obi_rdata_o  ( rdata             ),
    .obi_rid_o    ( rid               ),
    .obi_err_o    ( err               ),
    .irq_o
  );

  assign obi_rsp_o.gnt          = gnt;
  assign obi_rsp_o.rvalid       = rvalid;
  assign obi_rsp_o.r.rdata      = rdata;
  assign obi_rsp_o.r.rid        = rid;
  assign obi_rsp_o.r.err        = err;
  assign obi_rsp_o.r.r_optional = '0;

endmodule
