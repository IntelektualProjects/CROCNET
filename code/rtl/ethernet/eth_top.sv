// =============================================================================
// eth_top.sv  --  100 Mbps full-duplex RMII Ethernet port for Croc
// -----------------------------------------------------------------------------
// A memory-mapped coprocessor (like CORDIC): one OBI subordinate port, its own
// 512 B TX + 512 B RX buffers (eth_buf, built with the flow's tc_sram).
//
//     CPU ──OBI──► eth_regs ── irq_o ──► core
//                  │  registers  │ buffer window (0x400 / 0x600)
//                  │             ▼
//                  │         eth_buf ── TX buffer 512 B ──words──► ethernet_tx ─┐
//                  │                └── RX buffer 512 B ◄──bytes── ethernet_rx │
//                  │                                                    ▲      │
//                  └────── go / len / MACs / status ────────────────────┘      │
//                                                     rmii ◄─────dibits────────┘
//                                     TXD[1:0] TX_EN   RXD[1:0] CRS_DV (RX_ER)
//
// TX and RX are independent, so the port is full duplex. Everything runs on
// clk_i (one 50 MHz oscillator for the chip and the PHY): no clock crossing.
// =============================================================================
module eth_top #(
  parameter int unsigned IdW      = 1,            // subordinate-port ID width
  parameter int unsigned BufBytes = 512           // size of EACH buffer (TX and RX); max 512
) (
  input  logic           clk_i,
  input  logic           rst_ni,

  // ---------------- RMII pins
  output logic [1:0]     rmii_txd_o,
  output logic           rmii_tx_en_o,
  input  logic [1:0]     rmii_rxd_i,
  input  logic           rmii_crs_dv_i,
  input  logic           rmii_rx_er_i,    // optional PHY pin: tie to 0 if not connected

  // ---------------- OBI subordinate (CPU -> registers)
  input  logic           obi_req_i,
  output logic           obi_gnt_o,
  input  logic [31:0]    obi_addr_i,
  input  logic           obi_we_i,
  input  logic [3:0]     obi_be_i,
  input  logic [31:0]    obi_wdata_i,
  input  logic [IdW-1:0] obi_aid_i,
  output logic           obi_rvalid_o,
  output logic [31:0]    obi_rdata_o,
  output logic [IdW-1:0] obi_rid_o,
  output logic           obi_err_o,

  // ---------------- Interrupt
  output logic           irq_o
);

  // rmii <-> MAC dibit streams
  logic [1:0]  tx_dibit, rx_dibit;
  logic        tx_en, rx_vld, rx_er, rx_eof;

  // configuration
  logic [47:0] own_mac, peer_mac;
  logic [15:0] ethertype;

  // RX
  logic        rx_en, rx_valid;
  logic        rx_wr;
  logic [8:0]  rx_idx;
  logic [7:0]  rx_byte;
  logic        rx_commit;
  logic [9:0]  rx_commit_len;
  logic        rx_drop_crc, rx_drop_filter, rx_drop_ovf, rx_drop_len, rx_drop_err;

  // TX
  logic        tx_go, tx_busy, tx_done, tx_ok, tx_err;

  // CPU <-> buffers
  logic        buf_req, buf_we;
  logic [9:2]  buf_addr;
  logic [31:0] buf_wdata, buf_rdata;
  logic [3:0]  buf_be;
  logic [9:0]  tx_len;
  logic [31:0] tx_word;
  logic        tx_word_valid, tx_word_pop;

  // ---------------------------------------------------------------- pins
  rmii i_rmii (
    .clk         ( clk_i          ),
    .rst_n       ( rst_ni         ),
    .rmii_txd    ( rmii_txd_o     ),
    .rmii_tx_en  ( rmii_tx_en_o   ),
    .rmii_rxd    ( rmii_rxd_i     ),
    .rmii_crs_dv ( rmii_crs_dv_i  ),
    .rmii_rx_err ( rmii_rx_er_i   ),
    .tx_data     ( tx_dibit       ),
    .tx_en       ( tx_en          ),
    .rx_valid    ( rx_vld         ),
    .rx_data     ( rx_dibit       ),
    .rx_err      ( rx_er          ),
    .rx_eof      ( rx_eof         )
  );

  // ---------------------------------------------------------------- receive
  ethernet_rx #(.buffer(BufBytes)) i_rx (
    .clk             ( clk_i             ),
    .rst_n           ( rst_ni            ),
    .rx_valid        ( rx_vld            ),
    .rx_data         ( rx_dibit          ),
    .rx_err          ( rx_er             ),
    .rx_eof          ( rx_eof            ),
    .rx_enable       ( rx_en             ),
    .chip_mac_addr   ( own_mac           ),
    .source_mac_addr ( peer_mac          ),
    .ethertype       ( ethertype         ),
    .full_buffer     ( rx_valid          ),   // CPU still owns the RX buffer
    .wr_o            ( rx_wr             ),
    .wr_idx          ( rx_idx            ),
    .wr_byte         ( rx_byte           ),
    .commit_o        ( rx_commit         ),
    .commit_len_o    ( rx_commit_len     ),
    .drop_crc_o      ( rx_drop_crc       ),
    .drop_filter_o   ( rx_drop_filter    ),
    .drop_ovf_o      ( rx_drop_ovf       ),
    .drop_len_o      ( rx_drop_len       ),
    .drop_err_o      ( rx_drop_err       )
  );

  // ---------------------------------------------------------------- transmit
  ethernet_tx #(.BufBytes(BufBytes)) i_tx (
    .clk_i, .rst_ni,
    .go_i         ( tx_go         ), .len_i        ( tx_len        ),
    .own_mac_i    ( own_mac       ), .peer_mac_i   ( peer_mac      ), .ethertype_i ( ethertype ),
    .busy_o       ( tx_busy       ), .done_o       ( tx_done       ),
    .ok_o         ( tx_ok         ), .err_o        ( tx_err        ),
    .word_i       ( tx_word       ), .word_valid_i ( tx_word_valid ), .word_pop_o  ( tx_word_pop ),
    .tx_dibit_o   ( tx_dibit      ), .tx_en_o      ( tx_en         )
  );

  // ---------------------------------------------------------------- buffers
  eth_buf #(.BufBytes(BufBytes)) i_buf (
    .clk_i, .rst_ni,
    .tx_busy_i       ( tx_busy       ), .rx_valid_i      ( rx_valid      ),
    .cpu_req_i       ( buf_req       ), .cpu_we_i        ( buf_we        ),
    .cpu_addr_i      ( buf_addr      ), .cpu_wdata_i     ( buf_wdata     ),
    .cpu_be_i        ( buf_be        ), .cpu_rdata_o     ( buf_rdata     ),
    .rx_wr_i         ( rx_wr         ), .rx_idx_i        ( rx_idx        ),
    .rx_byte_i       ( rx_byte       ),
    .tx_start_i      ( tx_go         ), .tx_word_o       ( tx_word       ),
    .tx_word_valid_o ( tx_word_valid ), .tx_word_pop_i   ( tx_word_pop   )
  );

  // ---------------------------------------------------------------- registers
  eth_regs #(.IdW(IdW)) i_regs (
    .clk_i, .rst_ni,
    .obi_req_i, .obi_gnt_o, .obi_addr_i, .obi_we_i, .obi_be_i, .obi_wdata_i, .obi_aid_i,
    .obi_rvalid_o, .obi_rdata_o, .obi_rid_o, .obi_err_o,
    .own_mac_o        ( own_mac        ), .peer_mac_o      ( peer_mac      ),
    .ethertype_o      ( ethertype      ),
    .rx_en_o          ( rx_en          ), .rx_valid_o      ( rx_valid      ),
    .rx_commit_i      ( rx_commit      ), .rx_commit_len_i ( rx_commit_len ),
    .rx_drop_crc_i    ( rx_drop_crc    ), .rx_drop_filter_i( rx_drop_filter),
    .rx_drop_ovf_i    ( rx_drop_ovf    ), .rx_drop_len_i   ( rx_drop_len   ),
    .rx_drop_err_i    ( rx_drop_err    ),
    .tx_go_o          ( tx_go          ), .tx_len_o        ( tx_len        ),
    .tx_busy_i        ( tx_busy        ), .tx_done_i       ( tx_done       ),
    .tx_ok_i          ( tx_ok          ), .tx_err_i        ( tx_err        ),
    .buf_req_o        ( buf_req        ), .buf_we_o        ( buf_we        ),
    .buf_addr_o       ( buf_addr       ), .buf_wdata_o     ( buf_wdata     ),
    .buf_be_o         ( buf_be         ), .buf_rdata_i     ( buf_rdata     ),
    .irq_o
  );

endmodule
