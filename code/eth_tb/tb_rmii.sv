// =============================================================================
// tb_rmii.sv  --  Block test for rmii.sv (RMII pins, transmit and receive)
// -----------------------------------------------------------------------------
// THE DUT
//   TX: registers tx_data/tx_en onto the TXD/TX_EN pins (1 clock later).
//       When tx_en = 0 the TXD pins must be 00 (RMII rule).
//   RX: turns the PHY's RXD/CRS_DV/RX_ER pins into a clean stream:
//       rx_valid/rx_data (one valid dibit per clock), rx_err, and a 1-clock
//       rx_eof pulse when the frame ends. The pins go through two flip-flop
//       stages (A, B): a dibit sampled at one clock edge is on rx_data right
//       after the NEXT edge. CRS_DV may toggle 0/1 at the end of a frame; the
//       frame only ends on TWO lows in a row.
//
// HOW THE TEST KNOWS THE ANSWER (no model of the RTL, only of the intent)
//   TX: whatever was presented last clock must be on the pins now.
//   RX: the test plays the PHY. It knows exactly which dibits belong to each
//       frame. It records every valid dibit the DUT produces and checks that,
//       per frame, the recorded dibits are EXACTLY the sent ones, in order,
//       followed by exactly ONE rx_eof, with rx_err only on the dibits the PHY
//       flagged. Garbage driven on RXD/RX_ER between frames must never appear.
//
// RULES CHECKED ON EVERY CLOCK (assertions in the monitor)
//   * rx_valid and rx_eof are never high together
//   * rx_err is only high together with rx_valid
//   * rx_eof only comes the clock right after a valid dibit
//   * TXD = 00 whenever TX_EN = 0
//
// TESTS
//   TX1  pins are 0 in reset, even if tx_en = 1 during reset
//   TX2  by eye: byte 0xD5 -> pins show 01 01 01 11 one clock later (printed)
//   TX3  5000 clocks of random tx_en/tx_data: pins = previous clock's inputs
//   RX1  by eye: a 3-byte frame, cycle-by-cycle trace printed (pins vs outputs)
//   RX2  latency: a dibit sampled at edge t is on rx_valid/rx_data after edge t+1
//   RX3  plain frames: 64 B and 1518 B (min and max legal Ethernet)
//   RX4  CRS_DV toggling over the last 1..12 nibbles (RMII end-of-frame drain)
//   RX5  PHY sends 00 dibits before the preamble (still passed through)
//   RX6  RX_ER on the first / a middle / the last dibit / several dibits
//   RX7  RX_ER and random RXD while CRS_DV = 0 are ignored
//   RX8  1-dibit "frame" (CRS_DV high for one clock)
//   RX9  isolated 1-clock CRS_DV low in the middle does NOT end the frame
//   RX10 back-to-back frames with the minimum 2-clock gap, 30 random frames
//   RX11 reset in the middle of a frame: no stale output afterwards, next frame ok
// =============================================================================
`timescale 1ns/1ps

module tb_rmii #(parameter int BUF = 256);   // BUF unused here; every tb takes it

  // ---------------------------------------------------------------- clock/reset
  logic clk = 0, rst_n = 0;
  always #10 clk = ~clk;                     // 20 ns period = 50 MHz (RMII REF_CLK)

  // ---------------------------------------------------------------- DUT signals
  // PHY side (pins)
  logic [1:0] rmii_txd;                      // DUT -> PHY
  logic       rmii_tx_en;                    // DUT -> PHY
  logic [1:0] rmii_rxd    = '0;              // PHY -> DUT (driven by this test)
  logic       rmii_crs_dv = 0;               // PHY -> DUT
  logic       rmii_rx_err = 0;               // PHY -> DUT
  // MAC side
  logic [1:0] tx_data = '0;                  // what the TX state machine wants to send
  logic       tx_en   = 0;
  logic       rx_valid, rx_err, rx_eof;      // DUT -> receive state machine
  logic [1:0] rx_data;

  rmii dut (
    .clk         ( clk         ), .rst_n      ( rst_n      ),
    .rmii_txd    ( rmii_txd    ), .rmii_tx_en ( rmii_tx_en ),
    .rmii_rxd    ( rmii_rxd    ), .rmii_crs_dv( rmii_crs_dv), .rmii_rx_err ( rmii_rx_err ),
    .tx_data     ( tx_data     ), .tx_en      ( tx_en      ),
    .rx_valid    ( rx_valid    ), .rx_data    ( rx_data    ),
    .rx_err      ( rx_err      ), .rx_eof     ( rx_eof     )
  );

  // ---------------------------------------------------------------- bookkeeping
  int errors = 0, checks = 0;
  `define CHECK(c, m) begin checks++; if (!(c)) begin errors++; if (errors < 30) $display("    ERROR @%0t: %s", $time, m); end end
  bit trace = 0;                             // 1 = print every clock (used in RX1)

  // ================================================================ RX MONITOR
  // Runs on every rising edge (after the DUT's flip-flops updated, so it sees
  // the outputs for this clock). Records what the DUT says.
  logic [1:0] got    [$];                    // every valid dibit since the last clear
  int         got_er [$];                    // positions (in got) flagged with rx_err
  int         n_eof = 0;                     // rx_eof pulses since the start
  int         first_valid_t = -1;            // clock number of the first rx_valid
  int         clk_n = 0;                     // clock counter
  logic       valid_d = 0;                   // rx_valid one clock ago

  always @(posedge clk) begin
    clk_n++;
    #1;                                      // let the DUT outputs settle after the edge
    if (rst_n) begin
      // ---- the per-clock rules
      `CHECK(!(rx_valid && rx_eof), "rx_valid and rx_eof in the same clock")
      `CHECK(!rx_err || rx_valid,   "rx_err without rx_valid")
      `CHECK(!rx_eof || valid_d,    "rx_eof not right after a valid dibit")
      `CHECK(rmii_tx_en || rmii_txd == 2'b00, "TXD not 00 while TX_EN = 0")
      // ---- record
      if (rx_valid) begin
        if (first_valid_t < 0) first_valid_t = clk_n;
        if (rx_err) got_er.push_back(got.size());   // remember which dibit had the error
        got.push_back(rx_data);
      end
      if (rx_eof) n_eof++;
      if (trace) $display("      clk %3d | pins: CRS_DV=%b RXD=%b RX_ER=%b | out: valid=%b data=%b err=%b eof=%b",
                          clk_n, rmii_crs_dv, rmii_rxd, rmii_rx_err, rx_valid, rx_data, rx_err, rx_eof);
      valid_d = rx_valid;
    end else valid_d = 0;
  end

  // ================================================================ PHY MODEL
  // phy_send: drive one frame on the RX pins, then a gap.
  //   d     : the frame's dibits, in wire order
  //   tog   : the last `tog` nibbles use the RMII drain pattern: CRS_DV LOW on
  //           the 1st dibit of each nibble, HIGH on the 2nd (RXD valid on both)
  //   er0..2: up to 3 dibit positions that get RX_ER = 1 (-1 = not used)
  //   gap   : clocks with CRS_DV = 0 afterwards; RXD and RX_ER are random junk
  //           during the gap to prove the DUT ignores them
  //   low_at: one dibit position (not in the drain) that gets a single CRS_DV low
  task automatic phy_send(input logic [1:0] d [$], input int tog = 0,
                          input int er0 = -1, input int er1 = -1, input int er2 = -1,
                          input int gap = 6, input int low_at = -1);
    automatic int n = d.size();
    foreach (d[i]) begin
      @(negedge clk);                        // change pins away from the rising edge
      rmii_rxd    = d[i];
      if (i >= n - 2*tog)      rmii_crs_dv = (i % 2 == 1);   // drain: low, high, low, high...
      else                     rmii_crs_dv = 1'b1;           // normal: high
      if (i == low_at)         rmii_crs_dv = 1'b0;           // isolated single low
      rmii_rx_err = (i == er0) || (i == er1) || (i == er2);  // RX_ER on chosen dibits
    end
    for (int i = 0; i < gap; i++) begin      // inter-frame gap with junk on RXD/RX_ER
      @(negedge clk);
      rmii_crs_dv = 1'b0;
      rmii_rxd    = 2'($urandom);
      rmii_rx_err = 1'($urandom);
    end
  endtask

  // check_frame: send one frame and check exactly what came out
  task automatic check_frame(input string name, input logic [1:0] d [$], input int tog = 0,
                             input int er0 = -1, input int er1 = -1, input int er2 = -1,
                             input int gap = 6, input int low_at = -1);
    automatic int eof0 = n_eof, e0 = errors, bad = 0;
    int er [$];                              // the RX_ER positions actually used, in order
    er = {};
    if (er0 >= 0) er.push_back(er0);
    if (er1 >= 0) er.push_back(er1);
    if (er2 >= 0) er.push_back(er2);
    got = {}; got_er = {};                   // start recording this frame
    phy_send(d, tog, er0, er1, er2, gap, low_at);
    repeat (3) @(posedge clk);               // 2-clock latency + 1
    #2;
    // every sent dibit came out, in order, nothing extra
    if (got.size() != d.size()) bad = 1;
    else foreach (d[i]) if (got[i] !== d[i]) bad++;
    `CHECK(bad == 0, $sformatf("%s: sent %0d dibits, got %0d (%0d differ)", name, d.size(), got.size(), bad))
    // exactly one end-of-frame
    `CHECK(n_eof - eof0 == 1, $sformatf("%s: %0d rx_eof pulses (expected 1)", name, n_eof - eof0))
    // rx_err exactly where the PHY put RX_ER
    `CHECK(got_er.size() == er.size(), $sformatf("%s: %0d dibits with rx_err, expected %0d", name, got_er.size(), er.size()))
    foreach (er[k]) if (k < got_er.size()) `CHECK(got_er[k] == er[k], $sformatf("%s: rx_err on dibit %0d, expected %0d", name, got_er[k], er[k]))
    $display("  %-52s %0d dibits  %s", name, d.size(), (errors == e0) ? "ok" : "FAIL");
  endtask

  function automatic void rand_dibits(int n, ref logic [1:0] d [$]);
    d = {};
    repeat (n) d.push_back(2'($urandom));
  endfunction

  // ================================================================ TX CHECKER
  // The TX pins come from flip-flops: what tx_en/tx_data are at a rising edge
  // must be on the pins right after that edge AND stay there after the inputs
  // change. So: remember the inputs at each rising edge (in_en_q/in_d_q), and
  // check the pins at the next falling edge + 1 ns, after this test has already
  // put NEW values on tx_en/tx_data. A combinational (unregistered) path would
  // show the new values and fail.
  logic [1:0] in_d_q  = '0;
  logic       in_en_q = 0;
  int         n_tx_checked = 0;
  always @(posedge clk) begin
    in_en_q <= rst_n ? tx_en : 1'b0;                  // value sampled by this edge
    in_d_q  <= (rst_n && tx_en) ? tx_data : 2'b00;     // TXD forced 00 when not enabled
  end
  always @(negedge clk) begin
    #1;                                               // after the inputs changed
    if (rst_n) begin
      `CHECK(rmii_tx_en === in_en_q && rmii_txd === in_d_q,
             $sformatf("TX pins EN=%b TXD=%b, expected EN=%b TXD=%b", rmii_tx_en, rmii_txd, in_en_q, in_d_q))
      n_tx_checked++;
    end
  end

  // ================================================================ TESTS
  initial begin
    logic [1:0] d [$];
    int e0;
    if ($test$plusargs("vcd")) begin $dumpfile("tb_rmii.vcd"); $dumpvars(0, tb_rmii); end

    // ------------------------------------------------------------ TX1 reset
    e0 = errors;
    tx_en = 1; tx_data = 2'b11;                     // try to drive during reset
    repeat (3) @(posedge clk);
    #1 `CHECK(rmii_tx_en == 0 && rmii_txd == 0, "TX pins not 0 during reset")
    @(negedge clk); tx_en = 0; tx_data = 0;
    rst_n = 1;
    $display("TX1 pins held at 0 during reset                               %s", (errors == e0) ? "ok" : "FAIL");

    // ------------------------------------------------------------ TX2 by eye
    // Send byte 0xD5 (the SFD). Wire order is bits [1:0], [3:2], [5:4], [7:6]
    // = 01, 01, 01, 11. Each value must appear on TXD exactly one clock later.
    $display("TX2 by eye: byte 0xD5 -> expect TXD 01 01 01 11, one clock after tx_data");
    for (int k = 0; k < 4; k++) begin
      @(negedge clk); tx_en = 1; tx_data = 8'hD5 >> (2*k);
      @(posedge clk); #2;
      $display("      clk %3d | tx_data=%b tx_en=1 before this edge | pins after the edge: TX_EN=%b TXD=%b",
               clk_n, tx_data, rmii_tx_en, rmii_txd);
    end
    @(negedge clk); tx_en = 0;
    @(posedge clk); #2;
    $display("      clk %3d | tx_en=0 before this edge         | pins after the edge: TX_EN=%b TXD=%b", clk_n, rmii_tx_en, rmii_txd);
    @(posedge clk); #2;
    $display("      clk %3d | tx_en=0 before this edge         | pins after the edge: TX_EN=%b TXD=%b (idle)", clk_n, rmii_tx_en, rmii_txd);

    // ------------------------------------------------------------ TX3 random
    e0 = errors;
    for (int i = 0; i < 5000; i++) begin
      @(negedge clk);
      tx_en   = ($urandom % 4 != 0);                // 75% enabled
      tx_data = 2'($urandom);                       // random dibit, also when disabled
    end
    @(negedge clk); tx_en = 0;
    $display("TX3 5000 random clocks: pins = previous inputs, TXD=00 when off %s", (errors == e0) ? "ok" : "FAIL");

    // ------------------------------------------------------------ RX1 by eye
    // Frame of 12 dibits = bytes 0x55 0xD5 0x1B. The last nibble uses the
    // RMII drain pattern (CRS_DV 0,1). Each trace row shows the pins sampled at
    // that edge and the DUT outputs right after it. How to read it:
    //   * the "out" data in each row is the "pins" RXD of the row ABOVE
    //   * valid stays 1 while CRS_DV toggles 0,1 at the end
    //   * eof is 1 for exactly one row, after two CRS_DV lows in a row
    //   * RXD/RX_ER junk after the frame never shows up as valid
    $display("RX1 by eye: bytes 55 D5 1B, last nibble toggling. Output data = pins one row above");
    d = '{2'b01, 2'b01, 2'b01, 2'b01,   2'b01, 2'b01, 2'b01, 2'b11,   2'b11, 2'b10, 2'b01, 2'b00};
    trace = 1;
    check_frame("RX1 by-eye frame", d, 1, -1, -1, -1, 4);
    trace = 0;

    // ------------------------------------------------------------ RX2 latency
    e0 = errors;
    first_valid_t = -1;
    @(negedge clk); rmii_crs_dv = 1; rmii_rxd = 2'b01;   // first CRS_DV high, sampled at next edge
    begin
      automatic int t0 = clk_n + 1;
      @(negedge clk); rmii_crs_dv = 0;
      repeat (4) @(posedge clk); #2;
      // Pins are sampled at edge t0 (stage A), move to stage B at edge t0+1,
      // and are on rx_valid/rx_data right after edge t0+1. ethernet_rx then
      // takes them at edge t0+2. So the output shows up 1 edge after sampling.
      `CHECK(first_valid_t - t0 == 1, $sformatf("rx_valid %0d edges after sampling (expected 1)", first_valid_t - t0))
      $display("RX2 latency: CRS_DV sampled at edge %0d, rx_valid after edge %0d (expect +1) %s",
               t0, first_valid_t, (errors == e0) ? "ok" : "FAIL");
    end
    repeat (4) @(posedge clk);

    // ------------------------------------------------------------ RX3 plain
    rand_dibits(4*64,   d); check_frame("RX3 plain 64 B frame", d);
    rand_dibits(4*1518, d); check_frame("RX3 plain 1518 B frame", d);

    // ------------------------------------------------------------ RX4 drain
    for (int t = 1; t <= 12; t++) begin
      rand_dibits(4*70, d);
      check_frame($sformatf("RX4 CRS_DV toggles over last %0d nibbles", t), d, t);
    end

    // ------------------------------------------------------------ RX5 leading 00
    rand_dibits(4*64, d);
    for (int i = 0; i < 6; i++) d.push_front(2'b00);
    check_frame("RX5 PHY sends 00 dibits before the preamble", d);

    // ------------------------------------------------------------ RX6 RX_ER
    rand_dibits(4*80, d); check_frame("RX6 RX_ER on first dibit",  d, 0, 0);
    rand_dibits(4*80, d); check_frame("RX6 RX_ER on dibit 137",    d, 0, 137);
    rand_dibits(4*80, d); check_frame("RX6 RX_ER on last dibit",   d, 0, 4*80-1);
    rand_dibits(4*80, d); check_frame("RX6 RX_ER on 3 dibits",     d, 0, 5, 6, 200);
    rand_dibits(4*80, d); check_frame("RX6 RX_ER in the drain",    d, 2, 4*80-2);

    // ------------------------------------------------------------ RX7 junk while idle
    // check_frame already puts junk in every gap; here a long idle stretch alone
    e0 = errors;
    got = {}; got_er = {};
    begin
      automatic int eof0 = n_eof;
      for (int i = 0; i < 300; i++) begin
        @(negedge clk); rmii_crs_dv = 0; rmii_rxd = 2'($urandom); rmii_rx_err = 1'($urandom);
      end
      repeat (3) @(posedge clk); #2;
      `CHECK(got.size() == 0 && n_eof == eof0, "junk on RXD/RX_ER while CRS_DV=0 produced output")
    end
    $display("RX7 300 idle clocks of junk on RXD/RX_ER -> no output              %s", (errors == e0) ? "ok" : "FAIL");

    // ------------------------------------------------------------ RX8 1 dibit
    d = '{2'b10};
    check_frame("RX8 1-dibit frame (CRS_DV high 1 clock)", d);

    // ------------------------------------------------------------ RX9 single low
    rand_dibits(4*64, d);
    check_frame("RX9 single CRS_DV low at dibit 100 (frame goes on)", d, 0, -1, -1, -1, 6, 100);

    // ------------------------------------------------------------ RX10 back to back
    for (int k = 0; k < 30; k++) begin
      rand_dibits(4*$urandom_range(16, 200), d);
      check_frame($sformatf("RX10 back-to-back #%0d, 2-clock gap", k), d, $urandom_range(0, 4), -1, -1, -1, 2);
    end

    // ------------------------------------------------------------ RX11 reset mid-frame
    e0 = errors;
    rand_dibits(4*64, d);
    fork
      phy_send(d, 0, -1, -1, -1, 10);                    // PHY keeps going...
      begin
        repeat (60) @(posedge clk);
        @(negedge clk) rst_n = 0;                 // ...reset hits in the middle
      end
    join
    // the frame ended (CRS_DV low) while reset was held; now release reset
    repeat (2) @(negedge clk);
    rst_n = 1;
    begin
      automatic int eof0 = n_eof;
      got = {};
      repeat (10) @(posedge clk); #2;
      `CHECK(got.size() == 0 && n_eof == eof0, "output after reset with no new frame")
    end
    $display("RX11 reset in the middle of a frame -> nothing stale afterwards    %s", (errors == e0) ? "ok" : "FAIL");
    rand_dibits(4*64, d); check_frame("RX11 next frame after the reset", d);

    // ------------------------------------------------------------ summary
    $display("TX checked on %0d clocks", n_tx_checked);
    if (errors == 0) $display("*** PASS tb_rmii: %0d checks ***", checks);
    else             $display("*** FAIL tb_rmii: %0d of %0d checks failed ***", errors, checks);
    $finish;
  end
endmodule
