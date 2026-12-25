module rmii (
  input  logic       clk,          // 50 MHz = PHY REF_CLK
  input  logic       rst_n,

  // PHY pins
  output logic [1:0] rmii_txd,
  output logic       rmii_tx_en,
  input  logic [1:0] rmii_rxd,
  input  logic       rmii_crs_dv,
  input  logic       rmii_rx_err,

  // transmit dibit stream (from ethernet_tx)
  input  logic [1:0] tx_data,     // next dibit to send
  input  logic       tx_en,        // 1 while a frame is being sent

  // receive dibit stream (to ethernet_rx)
  output logic       rx_valid,       // rx_data is real frame data this clock
  output logic [1:0] rx_data,
  output logic       rx_err,        // PHY flagged an error on this dibit
  output logic       rx_eof        // 1-clock pulse: frame has ended
);

// transmit side fsm
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      rmii_txd   <= 2'b00;
      rmii_tx_en <= 1'b0;
    end else begin
      rmii_txd   <= tx_en ? tx_data : 2'b00;   // RMII: TXD = 00 when idle
      rmii_tx_en <= tx_en;
    end
  end

// receive side sampling stages (2 sample stages + flag)
logic [1:0] rxd_a, rxd_b;     // a = newest sample, b = previous sample
  logic       crs_a, crs_b;
  logic       er_a,  er_b;
  logic       in_frame_q;       // saw CRS_DV high, have not seen the end yet

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      rxd_a <= 2'b00;  crs_a <= 1'b0;  er_a <= 1'b0;
      rxd_b <= 2'b00;  crs_b <= 1'b0;  er_b <= 1'b0;
      in_frame_q <= 1'b0;
    end else begin
      // stage A samples the pins, stage B is A one clock later
      rxd_a <= rmii_rxd;  crs_a <= rmii_crs_dv;  er_a <= rmii_rx_err;
      rxd_b <= rxd_a;       crs_b <= crs_a;          er_b <= er_a;

      if (crs_b)       in_frame_q <= 1'b1;   // frame running
      else if (!crs_a) in_frame_q <= 1'b0;   // two lows in a row: frame over
    end
  end

  // Decide about the dibit in stage B (see table in the header)
  assign rx_valid   = crs_b | (in_frame_q & crs_a);
  assign rx_data = rxd_b;
  assign rx_err    = rx_valid & er_b;
  assign rx_eof   = in_frame_q & ~crs_b & ~crs_a;
endmodule
