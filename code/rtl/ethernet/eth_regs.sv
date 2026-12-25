// =============================================================================
// eth_regs.sv  --  OBI subordinate: the Ethernet port's control/status registers
// -----------------------------------------------------------------------------
// This is the only block the CPU talks to. Every load/store the CVE2 core does
// to 0x2000_1000 .. 0x2000_1FFF arrives here as an OBI request.
//
// Register map (offset from 0x2000_1000):
//
//   0x000 CTRL         RW  [1] RX_EN   [8] CNT_CLR (write 1 = clear counters)
//   0x004 STATUS       RO  [0] TX_BUSY [1] RX_VALID
//   0x008 IRQ_STATUS   W1C [0] TX_DONE [1] RX_DONE [2] RX_OVERFLOW [3] TX_ERR
//   0x00C IRQ_EN       RW  same bits; irq_o = |(IRQ_STATUS & IRQ_EN)
//   0x010 OWN_MAC_LO   RW  MAC[31:0]       \  our MAC. MAC[47:40] is the first
//   0x014 OWN_MAC_HI   RW  [15:0] MAC[47:32] / byte on the wire
//   0x018 PEER_MAC_LO  RW                  \  the one MAC we talk to
//   0x01C PEER_MAC_HI  RW                  /
//   0x02C TX_LEN       RW  [9:0] payload bytes to send (0..512)
//   0x030 TX_CMD       W   [0] GO (ignored while TX_BUSY)
//   0x034 RX_LEN       RO  [9:0] payload bytes received (valid while RX_VALID)
//   0x038 RX_CMD       W   [0] POP (give RX_BUF back to the hardware)
//   0x03C ETHERTYPE    RW  [15:0], reset 0x88B5 (used for TX and the RX filter)
//   0x040 RX_OK_CNT    RO  \
//   0x044 RX_CRC_CNT   RO   |  16-bit saturating event counters
//   0x048 RX_FILT_CNT  RO   |  (see eth_rx.sv for what each one means)
//   0x04C RX_OVF_CNT   RO   |
//   0x050 RX_LEN_CNT   RO   |
//   0x054 RX_ERR_CNT   RO   |
//   0x05C TX_OK_CNT    RO   |
//   0x060 TX_ERR_CNT   RO  /   frames aborted (cannot happen with eth_buf; kept for compatibility)
//   0x058 ID           RO  0xE574_0001 (lets firmware check the block is there)
//   0x400-0x5FF TX_BUF RW  payload to send, byte k at +0x400+k (CPU owns it while TX_BUSY = 0)
//   0x600-0x7FF RX_BUF RO  received payload, byte k at +0x600+k (CPU owns it while RX_VALID = 1)
//
// The buffers are in eth_buf; this block passes buffer accesses through to it.
//
// OBI handshake used here (the simplest legal one):
//   * gnt = req: every request is accepted in the clock it is made
//   * the response (rvalid + rdata) comes exactly one clock later, also for
//     writes (OBI requires a response for every request)
// =============================================================================
module eth_regs #(
  parameter int unsigned IdW = 1          // OBI transaction ID width (from Croc's config)
) (
  input  logic           clk_i,
  input  logic           rst_ni,

  // ---------------- OBI subordinate port (flat signals; croc_eth.sv adapts the structs)
  input  logic           obi_req_i,       // master wants a transfer
  output logic           obi_gnt_o,       // we accept it
  input  logic [31:0]    obi_addr_i,
  input  logic           obi_we_i,        // 1 = write, 0 = read
  input  logic [3:0]     obi_be_i,        // byte enables (sb/sh/sw)
  input  logic [31:0]    obi_wdata_i,
  input  logic [IdW-1:0] obi_aid_i,
  output logic           obi_rvalid_o,    // response valid
  output logic [31:0]    obi_rdata_o,
  output logic [IdW-1:0] obi_rid_o,
  output logic           obi_err_o,

  // ---------------- Shared configuration
  output logic [47:0]    own_mac_o,
  output logic [47:0]    peer_mac_o,
  output logic [15:0]    ethertype_o,

  // ---------------- RX control / status
  output logic           rx_en_o,
  output logic           rx_valid_o,      // CPU owns RX_BUF
  input  logic           rx_commit_i,     // eth_rx stored a good frame
  input  logic [9:0]     rx_commit_len_i,
  input  logic           rx_drop_crc_i,
  input  logic           rx_drop_filter_i,
  input  logic           rx_drop_ovf_i,
  input  logic           rx_drop_len_i,
  input  logic           rx_drop_err_i,

  // ---------------- TX control / status
  output logic           tx_go_o,         // 1-clock pulse to eth_tx
  output logic [9:0]     tx_len_o,
  input  logic           tx_busy_i,       // ethernet_tx is sending
  input  logic           tx_done_i,       // ethernet_tx finished (frame + gap)
  input  logic           tx_ok_i,         // ...and the frame went out complete
  input  logic           tx_err_i,        // ...or it was aborted

  // ---------------- CPU port into the buffers (eth_buf)
  output logic           buf_req_o,
  output logic           buf_we_o,
  output logic [9:2]     buf_addr_o,      // [9] = 0 TX buffer, 1 RX buffer
  output logic [31:0]    buf_wdata_o,
  output logic [3:0]     buf_be_o,
  input  logic [31:0]    buf_rdata_i,     // valid the clock after buf_req_o

  // ---------------- Interrupt to the core
  output logic           irq_o
);

  // ---------------------------------------------------------------------------
  // Register offsets
  // ---------------------------------------------------------------------------
  localparam logic [11:0] CTRL     = 12'h000, STATUS   = 12'h004, IRQ_STATUS = 12'h008,
                          IRQ_EN   = 12'h00C, OWN_LO   = 12'h010, OWN_HI     = 12'h014,
                          PEER_LO  = 12'h018, PEER_HI  = 12'h01C, TX_LEN     = 12'h02C,
                          TX_CMD   = 12'h030, RX_LEN   = 12'h034, RX_CMD     = 12'h038,
                          ETYPE    = 12'h03C, CNT_OK   = 12'h040, CNT_CRC    = 12'h044,
                          CNT_FILT = 12'h048, CNT_OVF  = 12'h04C, CNT_LEN    = 12'h050,
                          CNT_ERR  = 12'h054, ID       = 12'h058, CNT_TX     = 12'h05C,
                          CNT_TXE  = 12'h060;
  localparam logic [31:0] IdValue  = 32'hE574_0001;

  // ---------------------------------------------------------------------------
  // Register storage
  // ---------------------------------------------------------------------------
  logic        rx_en_q;
  logic [47:0] own_mac_q, peer_mac_q;
  logic [15:0] ethertype_q;
  logic        rx_valid_q;
  logic [9:0]  rx_len_q, tx_len_q;
  logic [3:0]  irq_status_q, irq_en_q;
  logic [15:0] cnt_ok_q, cnt_crc_q, cnt_filt_q, cnt_ovf_q, cnt_len_q, cnt_err_q, cnt_tx_q, cnt_txe_q;

  // ---------------------------------------------------------------------------
  // Decode the request
  // ---------------------------------------------------------------------------
  logic [11:0] off;          // offset inside our 4 KB window
  logic        wr, rd, is_buf;
  assign off    = obi_addr_i[11:0];
  assign wr     = obi_req_i &  obi_we_i;
  assign rd     = obi_req_i & ~obi_we_i;
  assign is_buf = (off[11:10] == 2'b01);     // 0x400 .. 0x7FF = the two buffers

  assign obi_gnt_o = obi_req_i;              // always ready

  // Write only the bytes whose byte-enable is set
  function automatic logic [31:0] wmask32(input logic [31:0] old, input logic [31:0] nw,
                                          input logic [3:0] be);
    for (int b = 0; b < 4; b++) if (be[b]) old[8*b +: 8] = nw[8*b +: 8];
    return old;
  endfunction
  function automatic logic [15:0] wmask16(input logic [15:0] old, input logic [15:0] nw,
                                          input logic [1:0] be);
    for (int b = 0; b < 2; b++) if (be[b]) old[8*b +: 8] = nw[8*b +: 8];
    return old;
  endfunction
  // Counter +1 that sticks at the maximum instead of wrapping to 0
  function automatic logic [15:0] sat_inc(input logic [15:0] c);
    return (c == 16'hFFFF) ? c : c + 16'd1;
  endfunction

  logic cnt_clr;
  assign cnt_clr = wr && (off == CTRL) && obi_be_i[1] && obi_wdata_i[8];

  // GO is a pulse; ignored if a frame is already going out
  assign tx_go_o = wr && (off == TX_CMD) && obi_be_i[0] && obi_wdata_i[0] && !tx_busy_i;

  // ---------------------------------------------------------------------------
  // CPU writes + hardware events
  // ---------------------------------------------------------------------------
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      rx_en_q      <= 1'b0;
      own_mac_q    <= '0;
      peer_mac_q   <= '0;
      ethertype_q  <= 16'h88B5;
      rx_valid_q   <= 1'b0;
      rx_len_q     <= '0;
      tx_len_q     <= '0;
      irq_status_q <= '0;
      irq_en_q     <= '0;
      cnt_ok_q  <= '0; cnt_crc_q <= '0; cnt_filt_q <= '0; cnt_ovf_q <= '0;
      cnt_len_q <= '0; cnt_err_q <= '0; cnt_tx_q   <= '0; cnt_txe_q <= '0;
    end else begin
      // ---------------- CPU register writes
      if (wr && !is_buf) begin
        unique case (off)
          CTRL:       if (obi_be_i[0]) rx_en_q <= obi_wdata_i[1];
          IRQ_STATUS: if (obi_be_i[0]) irq_status_q <= irq_status_q & ~obi_wdata_i[3:0]; // W1C
          IRQ_EN:     if (obi_be_i[0]) irq_en_q <= obi_wdata_i[3:0];
          OWN_LO:     own_mac_q[31:0]   <= wmask32(own_mac_q[31:0],  obi_wdata_i, obi_be_i);
          OWN_HI:     own_mac_q[47:32]  <= wmask16(own_mac_q[47:32],  obi_wdata_i[15:0], obi_be_i[1:0]);
          PEER_LO:    peer_mac_q[31:0]  <= wmask32(peer_mac_q[31:0], obi_wdata_i, obi_be_i);
          PEER_HI:    peer_mac_q[47:32] <= wmask16(peer_mac_q[47:32], obi_wdata_i[15:0], obi_be_i[1:0]);
          ETYPE:      ethertype_q       <= wmask16(ethertype_q,       obi_wdata_i[15:0], obi_be_i[1:0]);
          TX_LEN: begin
            if (obi_be_i[0]) tx_len_q[7:0] <= obi_wdata_i[7:0];
            if (obi_be_i[1]) tx_len_q[9:8] <= obi_wdata_i[9:8];
          end
          RX_CMD:     if (obi_be_i[0] && obi_wdata_i[0]) rx_valid_q <= 1'b0;   // POP
          default: ;
        endcase
      end

      // ---------------- Events from the state machines
      // (commit only happens while rx_valid_q = 0, so it never collides with POP)
      if (rx_commit_i) begin
        rx_valid_q      <= 1'b1;
        rx_len_q        <= rx_commit_len_i;
        irq_status_q[1] <= 1'b1;
      end
      if (rx_drop_ovf_i) irq_status_q[2] <= 1'b1;
      if (tx_done_i)     irq_status_q[0] <= 1'b1;
      if (tx_err_i)      irq_status_q[3] <= 1'b1;

      // ---------------- Counters
      if (cnt_clr) begin
        cnt_ok_q  <= '0; cnt_crc_q <= '0; cnt_filt_q <= '0; cnt_ovf_q <= '0;
        cnt_len_q <= '0; cnt_err_q <= '0; cnt_tx_q   <= '0; cnt_txe_q <= '0;
      end else begin
        if (rx_commit_i)      cnt_ok_q   <= sat_inc(cnt_ok_q);
        if (rx_drop_crc_i)    cnt_crc_q  <= sat_inc(cnt_crc_q);
        if (rx_drop_filter_i) cnt_filt_q <= sat_inc(cnt_filt_q);
        if (rx_drop_ovf_i)    cnt_ovf_q  <= sat_inc(cnt_ovf_q);
        if (rx_drop_len_i)    cnt_len_q  <= sat_inc(cnt_len_q);
        if (rx_drop_err_i)    cnt_err_q  <= sat_inc(cnt_err_q);
        if (tx_ok_i)          cnt_tx_q   <= sat_inc(cnt_tx_q);
        if (tx_err_i)         cnt_txe_q  <= sat_inc(cnt_txe_q);
      end
    end
  end

  // ---------------------------------------------------------------------------
  // Buffer window: pass the access to eth_buf (it checks who owns which buffer)
  // ---------------------------------------------------------------------------
  assign buf_req_o   = obi_req_i && is_buf;
  assign buf_we_o    = obi_we_i;
  assign buf_addr_o  = off[9:2];
  assign buf_wdata_o = obi_wdata_i;
  assign buf_be_o    = obi_be_i;

  // ---------------------------------------------------------------------------
  // Read mux + response one clock later
  // ---------------------------------------------------------------------------
  logic [31:0]    reg_rdata, reg_rdata_q;
  logic           rvalid_q, buf_sel_q;
  logic [IdW-1:0] rid_q;

  always_comb begin
    unique case (off)
      CTRL:       reg_rdata = {30'h0, rx_en_q, 1'b0};
      STATUS:     reg_rdata = {30'h0, rx_valid_q, tx_busy_i};
      IRQ_STATUS: reg_rdata = {28'h0, irq_status_q};
      IRQ_EN:     reg_rdata = {28'h0, irq_en_q};
      OWN_LO:     reg_rdata = own_mac_q[31:0];
      OWN_HI:     reg_rdata = {16'h0, own_mac_q[47:32]};
      PEER_LO:    reg_rdata = peer_mac_q[31:0];
      PEER_HI:    reg_rdata = {16'h0, peer_mac_q[47:32]};
      TX_LEN:     reg_rdata = {22'h0, tx_len_q};
      RX_LEN:     reg_rdata = {22'h0, rx_len_q};
      ETYPE:      reg_rdata = {16'h0, ethertype_q};
      CNT_OK:     reg_rdata = {16'h0, cnt_ok_q};
      CNT_CRC:    reg_rdata = {16'h0, cnt_crc_q};
      CNT_FILT:   reg_rdata = {16'h0, cnt_filt_q};
      CNT_OVF:    reg_rdata = {16'h0, cnt_ovf_q};
      CNT_LEN:    reg_rdata = {16'h0, cnt_len_q};
      CNT_ERR:    reg_rdata = {16'h0, cnt_err_q};
      CNT_TX:     reg_rdata = {16'h0, cnt_tx_q};
      CNT_TXE:    reg_rdata = {16'h0, cnt_txe_q};
      ID:         reg_rdata = IdValue;
      default:    reg_rdata = 32'h0;
    endcase
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      rvalid_q    <= 1'b0;
      buf_sel_q   <= 1'b0;
      rid_q       <= '0;
      reg_rdata_q <= '0;
    end else begin
      rvalid_q    <= obi_req_i;                         // one response per request
      buf_sel_q   <= buf_req_o && !obi_we_i;            // this response comes from a buffer
      rid_q       <= obi_aid_i;
      reg_rdata_q <= (rd && !is_buf) ? reg_rdata : 32'h0;
    end
  end

  assign obi_rvalid_o = rvalid_q;
  assign obi_rid_o    = rid_q;
  assign obi_err_o    = 1'b0;
  assign obi_rdata_o  = buf_sel_q ? buf_rdata_i : reg_rdata_q;

  // ---------------------------------------------------------------------------
  // Outputs
  // ---------------------------------------------------------------------------
  assign own_mac_o   = own_mac_q;
  assign peer_mac_o  = peer_mac_q;
  assign ethertype_o = ethertype_q;
  assign rx_en_o     = rx_en_q;
  assign rx_valid_o  = rx_valid_q;
  assign tx_len_o    = tx_len_q;
  assign irq_o       = |(irq_status_q & irq_en_q);

endmodule
