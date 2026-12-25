// =============================================================================
// eth_buf.sv  --  The Ethernet port's own TX and RX buffers
// -----------------------------------------------------------------------------
// Two memories built with the flow's tc_sram (flip-flops, 32-bit words,
// 1-clock read latency, byte enables):
//
//   TX buffer: BufBytes (default 512 B = 128 words)
//   RX buffer: BufBytes
//
// Each buffer has exactly ONE owner at a time, so there is no arbiter and the
// CPU never waits:
//
//   TX buffer   TX_BUSY = 0 : CPU      (read/write through eth_regs, 0x400..)
//               TX_BUSY = 1 : ethernet_tx (reads the payload)
//   RX buffer   RX_VALID = 0: ethernet_rx (writes the payload)
//               RX_VALID = 1: CPU      (read only, through eth_regs, 0x600..)
//
// A CPU access to a buffer it does not own is ignored and reads as 0.
//
// Byte k of a payload is in word k/4, byte lane k%4 (little-endian), so the
// CPU sees payload byte k at offset +k, like normal memory.
//
// TX word feeder: ethernet_tx asks for payload one 32-bit word at a time
// (word_o / word_valid_o / word_pop_i). At GO this block reads word 0; each
// time ethernet_tx takes a word it reads the next one. A read takes 1 clock and
// ethernet_tx needs a new word only every 16 clocks, so the next word is always
// ready in time.
// =============================================================================
module eth_buf #(
  parameter int unsigned BufBytes = 512,               // size of EACH buffer
  localparam int unsigned Words   = BufBytes / 4,
  localparam int unsigned AddrW   = $clog2(Words)
) (
  input  logic        clk_i,
  input  logic        rst_ni,

  // ---------------- ownership
  input  logic        tx_busy_i,      // ethernet_tx is sending
  input  logic        rx_valid_i,     // a received frame is waiting for the CPU

  // ---------------- CPU port (from eth_regs); read data valid 1 clock later
  input  logic        cpu_req_i,
  input  logic        cpu_we_i,
  input  logic [9:2]  cpu_addr_i,     // [9] = 0 TX buffer, 1 RX buffer; [8:2] = word
  input  logic [31:0] cpu_wdata_i,
  input  logic [3:0]  cpu_be_i,
  output logic [31:0] cpu_rdata_o,

  // ---------------- ethernet_rx writes one byte at a time
  input  logic        rx_wr_i,
  input  logic [8:0]  rx_idx_i,       // payload byte number
  input  logic [7:0]  rx_byte_i,

  // ---------------- ethernet_tx takes one word at a time
  input  logic        tx_start_i,     // GO accepted: start feeding from word 0
  output logic [31:0] tx_word_o,
  output logic        tx_word_valid_o,
  input  logic        tx_word_pop_i
);

  // ===========================================================================
  // CPU: which buffer, and is the access allowed?
  // ===========================================================================
  logic in_range, cpu_tx, cpu_rx;
  assign in_range = ({1'b0, cpu_addr_i[8:2]} < 8'(Words));            // inside BufBytes
  assign cpu_tx   = cpu_req_i && !cpu_addr_i[9] && in_range && !tx_busy_i && !tx_start_i;
  assign cpu_rx   = cpu_req_i &&  cpu_addr_i[9] && in_range &&  rx_valid_i && !cpu_we_i;

  // ===========================================================================
  // TX buffer + word feeder
  // ===========================================================================
  logic [AddrW-1:0] feed_addr_q;      // next word to read for ethernet_tx
  logic             feed_valid_q;     // tx_word_o holds the word ethernet_tx needs
  logic             feed_rd;          // feeder reads the TX buffer this clock

  // read word 0 at GO, and the next word whenever ethernet_tx takes one
  assign feed_rd = tx_start_i || (tx_busy_i && tx_word_pop_i);

  logic             txm_req, txm_we;
  logic [AddrW-1:0] txm_addr;
  logic [31:0]      txm_rdata;

  assign txm_req  = (tx_busy_i || tx_start_i) ? feed_rd : cpu_tx;
  assign txm_we   = (tx_busy_i || tx_start_i) ? 1'b0    : cpu_we_i;
  assign txm_addr = tx_start_i ? '0 :
                    tx_busy_i  ? feed_addr_q : cpu_addr_i[AddrW+1:2];

  eth_sram #(
    .NumWords  ( Words ),
    .DataWidth ( 32    ),
    .NumPorts  ( 1     )
  ) i_tx_mem (
    .clk_i,
    .rst_ni,
    .req_i   ( txm_req     ),
    .we_i    ( txm_we      ),
    .addr_i  ( txm_addr    ),
    .wdata_i ( cpu_wdata_i ),
    .be_i    ( cpu_be_i    ),
    .rdata_o ( txm_rdata   )
  );

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      feed_addr_q  <= '0;
      feed_valid_q <= 1'b0;
    end else if (tx_start_i) begin
      feed_addr_q  <= AddrW'(1);         // word 0 is being read now; word 1 is next
      feed_valid_q <= 1'b0;              // word 0 arrives next clock
    end else if (tx_busy_i) begin
      if (tx_word_pop_i) begin
        feed_addr_q  <= feed_addr_q + AddrW'(1);
        feed_valid_q <= 1'b0;            // next word arrives next clock
      end else begin
        feed_valid_q <= 1'b1;            // read data is in txm_rdata now
      end
    end else begin
      feed_valid_q <= 1'b0;
    end
  end

  assign tx_word_o       = txm_rdata;
  assign tx_word_valid_o = feed_valid_q;

  // ===========================================================================
  // RX buffer: ethernet_rx writes bytes, CPU reads words
  // ===========================================================================
  logic             rxm_req, rxm_we;
  logic [AddrW-1:0] rxm_addr;
  logic [31:0]      rxm_rdata;
  logic             rx_in_range;

  assign rx_in_range = ({1'b0, rx_idx_i[8:2]} < 8'(Words));
  assign rxm_req  = rx_valid_i ? cpu_rx : (rx_wr_i && rx_in_range);
  assign rxm_we   = !rx_valid_i;
  assign rxm_addr = rx_valid_i ? cpu_addr_i[AddrW+1:2] : rx_idx_i[AddrW+1:2];

  eth_sram #(
    .NumWords  ( Words ),
    .DataWidth ( 32    ),
    .NumPorts  ( 1     )
  ) i_rx_mem (
    .clk_i,
    .rst_ni,
    .req_i   ( rxm_req                 ),
    .we_i    ( rxm_we                  ),
    .addr_i  ( rxm_addr                ),
    .wdata_i ( {4{rx_byte_i}}          ),   // the byte in every lane...
    .be_i    ( 4'b0001 << rx_idx_i[1:0] ),  // ...but only its own lane is written
    .rdata_o ( rxm_rdata               )
  );

  // ===========================================================================
  // CPU read data (1 clock after the request)
  // ===========================================================================
  logic rd_tx_q, rd_rx_q;
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      rd_tx_q <= 1'b0;
      rd_rx_q <= 1'b0;
    end else begin
      rd_tx_q <= cpu_tx && !cpu_we_i;
      rd_rx_q <= cpu_rx;
    end
  end

  assign cpu_rdata_o = rd_tx_q ? txm_rdata :
                       rd_rx_q ? rxm_rdata : 32'h0;

endmodule
