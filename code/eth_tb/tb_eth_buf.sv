// =============================================================================
// tb_eth_buf.sv  --  Block test for eth_buf (the TX and RX buffers)
// -----------------------------------------------------------------------------
// THE DUT
//   Two memories of BUF bytes each (BUF/4 words of 32 bits), built from the
//   flow's tc_sram. Each one has a single owner at a time:
//     TX buffer : CPU when tx_busy_i = 0 (read/write), ethernet_tx when 1
//     RX buffer : ethernet_rx when rx_valid_i = 0 (byte writes), CPU when 1
//                 (read only)
//   CPU port: cpu_addr_i[9] picks the buffer (0 = TX, 1 = RX), [8:2] the word.
//   Read data comes 1 clock after the request and is 0 for any access that
//   is not allowed. Accesses beyond BUF are ignored and read 0.
//   TX feeder: on tx_start_i it reads word 0; each tx_word_pop_i reads the
//   next. tx_word_valid_o says tx_word_o holds the next word.
//
// HOW THE TEST KNOWS THE ANSWER
//   The test keeps its own copy of both memories (txm[], rxm[]) and updates it
//   only for accesses the ownership rules allow. Every CPU read is compared
//   with that copy one clock later; every word the feeder hands out is
//   compared with the copy too.
//
// TESTS (BUF = buffer size, 256 on the chip)
//   D1  by eye: 4 TX words written and read back; RX bytes 'A' 'B' 'C' 'D'
//       written to index 0..3 and read back as one word 0x44434241
//   T1  TX buffer: every word written with random data, all read back
//   T2  byte enables: all 16 patterns; only enabled byte lanes change
//   T3  beyond BUF: writes ignored (no wrap-around into low words), reads 0
//   T4  TX owned by ethernet_tx (tx_busy = 1, or the tx_start clock): CPU
//       writes ignored, reads 0
//   T5  feeder: word 0..BUF/4-1 handed out in order, pops 2..20 clocks apart;
//       tx_word_valid_o only when the word is really there
//   T6  RX byte writes to every index, random order: each byte lands in its
//       own lane, the other 3 lanes of the word untouched
//   T7  RX writes at index >= BUF ignored (no wrap-around)
//   T8  RX owned by CPU (rx_valid = 1): ethernet_rx writes ignored;
//       RX owned by hardware (rx_valid = 0): CPU reads 0; CPU can never write RX
//   T9  both at once: CPU reads RX while the feeder streams TX
//   T10 20,000 clocks of random inputs on every port (GO included, pops
//       excluded), every read checked against the ownership rules
// =============================================================================
`timescale 1ns/1ps

module tb_eth_buf #(parameter int BUF = 256);

  localparam int WORDS = BUF / 4;

  // ---------------------------------------------------------------- clock/reset
  logic clk = 0, rst_n = 0;
  always #10 clk = ~clk;                     // 20 ns period = 50 MHz

  // ---------------------------------------------------------------- DUT
  logic        tx_busy = 0, rx_valid = 0;
  logic        cpu_req = 0, cpu_we = 0;
  logic [9:2]  cpu_addr = '0;
  logic [31:0] cpu_wdata = '0, cpu_rdata;
  logic [3:0]  cpu_be = '0;
  logic        rx_wr = 0;
  logic [8:0]  rx_idx = '0;
  logic [7:0]  rx_byte = '0;
  logic        tx_start = 0, tx_word_valid, tx_word_pop = 0;
  logic [31:0] tx_word;

  eth_buf #(.BufBytes(BUF)) dut (
    .clk_i(clk), .rst_ni(rst_n),
    .tx_busy_i(tx_busy), .rx_valid_i(rx_valid),
    .cpu_req_i(cpu_req), .cpu_we_i(cpu_we), .cpu_addr_i(cpu_addr), .cpu_wdata_i(cpu_wdata),
    .cpu_be_i(cpu_be), .cpu_rdata_o(cpu_rdata),
    .rx_wr_i(rx_wr), .rx_idx_i(rx_idx), .rx_byte_i(rx_byte),
    .tx_start_i(tx_start), .tx_word_o(tx_word), .tx_word_valid_o(tx_word_valid), .tx_word_pop_i(tx_word_pop)
  );

  // ---------------------------------------------------------------- bookkeeping
  int errors = 0, checks = 0;
  `define CHECK(c, m) begin checks++; if (!(c)) begin errors++; if (errors < 40) $display("    ERROR @%0t: %s", $time, m); end end

  // ================================================================ MODEL
  // txm/rxm: what the memories SHOULD contain. 'x' = never written.
  logic [31:0] txm [0:WORDS-1];
  logic [31:0] rxm [0:WORDS-1];
  logic [31:0] exp_rdata = '0;               // what cpu_rdata must be next clock
  bit          exp_valid = 0;                // 1 = check cpu_rdata next clock

  // Apply byte enables: lanes with be[l] = 1 take the new data
  function automatic logic [31:0] merge(input logic [31:0] old, input logic [31:0] nw, input logic [3:0] be);
    for (int l = 0; l < 4; l++) if (be[l]) old[8*l +: 8] = nw[8*l +: 8];
    return old;
  endfunction

  // At every rising edge: (1) check the read data that should be there now,
  // (2) update the model with what this edge does, (3) predict the next read.
  // Runs at the edge itself, so it sees the inputs the DUT samples.
  always @(posedge clk) if (rst_n) begin
    logic in_rng, cpu_tx_ok, cpu_rx_ok;
    int   w;
    // (1) cpu_rdata right before this edge belongs to the request of the last edge
    if (exp_valid) `CHECK(cpu_rdata === exp_rdata, $sformatf("CPU read %h, expected %h", cpu_rdata, exp_rdata))
    else           `CHECK(cpu_rdata === 32'h0,     $sformatf("cpu_rdata %h without a read the clock before", cpu_rdata))
    // (2) ownership rules (written out from the spec, not copied from the RTL)
    w         = int'(cpu_addr[8:2]);
    in_rng    = (w < WORDS);
    cpu_tx_ok = cpu_req && !cpu_addr[9] && in_rng && !tx_busy && !tx_start;   // CPU may use TX
    cpu_rx_ok = cpu_req &&  cpu_addr[9] && in_rng &&  rx_valid && !cpu_we;    // CPU may read RX
    if (cpu_tx_ok && cpu_we) txm[w] = merge(txm[w], cpu_wdata, cpu_be);       // CPU writes TX
    if (rx_wr && !rx_valid && rx_idx < BUF)                                  // RX hardware writes
      rxm[rx_idx / 4] = merge(rxm[rx_idx / 4], {4{rx_byte}}, 4'b0001 << rx_idx[1:0]);
    // (3) read data due after this edge (old contents: read happens before write
    //     can't collide here, the CPU either reads or writes)
    exp_valid = 1;
    if      (cpu_tx_ok && !cpu_we) exp_rdata = txm[w];
    else if (cpu_rx_ok)            exp_rdata = rxm[w];
    else begin exp_valid = 0; exp_rdata = 0; end
  end

  // ================================================================ CPU TASKS
  // One bus clock: put the request up at the falling edge, take it down after
  // the rising edge. The model above does the checking.
  task automatic cpu(input logic we, input logic [9:2] a, input logic [31:0] d = 0, input logic [3:0] be = 4'hF);
    @(negedge clk);
    cpu_req = 1; cpu_we = we; cpu_addr = a; cpu_wdata = d; cpu_be = be;
    @(negedge clk);
    cpu_req = 0; cpu_we = 0;
  endtask
  // Address helpers: word w of the TX / RX buffer
  function automatic logic [9:2] TXA(input int w); return {1'b0, 7'(w)}; endfunction
  function automatic logic [9:2] RXA(input int w); return {1'b1, 7'(w)}; endfunction

  task automatic rx_write(input int idx, input logic [7:0] b);
    @(negedge clk); rx_wr = 1; rx_idx = 9'(idx); rx_byte = b;
    @(negedge clk); rx_wr = 0;
  endtask

  // Read a word and return what the DUT gave (the model also checks it)
  task automatic cpu_read(input logic [9:2] a, output logic [31:0] d);
    @(negedge clk); cpu_req = 1; cpu_we = 0; cpu_addr = a;
    @(negedge clk); cpu_req = 0; d = cpu_rdata;
  endtask

  // ================================================================ TESTS
  initial begin
    logic [31:0] d;
    int e0;
    if ($test$plusargs("vcd")) begin $dumpfile("tb_eth_buf.vcd"); $dumpvars(0, tb_eth_buf); end
    repeat (3) @(posedge clk);
    rst_n = 1;
    $display("BUF = %0d bytes = %0d words per buffer", BUF, WORDS);

    // ------------------------------------------------------------ D1 by eye
    $display("D1 by eye:");
    for (int w = 0; w < 4; w++) cpu(1, TXA(w), 32'h1111_1111 * (w + 1));
    for (int w = 0; w < 4; w++) begin
      cpu_read(TXA(w), d);
      $display("      TX word %0d: wrote %h, read %h", w, 32'h1111_1111 * (w + 1), d);
    end
    rx_write(0, "A"); rx_write(1, "B"); rx_write(2, "C"); rx_write(3, "D");
    @(negedge clk) rx_valid = 1;              // frame "committed": CPU owns RX now
    cpu_read(RXA(0), d);
    $display("      RX bytes 'A','B','C','D' at index 0..3 -> CPU reads word 0 = %h (expect 44434241)", d);
    @(negedge clk) rx_valid = 0;

    // ------------------------------------------------------------ T1 TX all words
    e0 = errors;
    for (int w = 0; w < WORDS; w++) cpu(1, TXA(w), $urandom);
    for (int w = 0; w < WORDS; w++) cpu(0, TXA(w));
    $display("T1 TX: %0d words written and read back                       %s", WORDS, (errors == e0) ? "ok" : "FAIL");

    // ------------------------------------------------------------ T2 byte enables
    e0 = errors;
    for (int be = 0; be < 16; be++) begin
      automatic int w = $urandom_range(0, WORDS - 1);
      cpu(1, TXA(w), $urandom, 4'(be));      // write only the enabled lanes
      cpu(0, TXA(w));                        // model checks the merge
    end
    $display("T2 TX: all 16 byte-enable patterns                            %s", (errors == e0) ? "ok" : "FAIL");

    // ------------------------------------------------------------ T3 beyond BUF
    e0 = errors;
    for (int w = WORDS; w < 128; w++) begin  // word numbers that do not exist
      cpu(1, TXA(w), 32'hBAD0_0000 + w);     // must not land in word w - WORDS
      cpu(0, TXA(w));                        // must read 0
    end
    for (int w = 0; w < WORDS; w++) cpu(0, TXA(w));   // low words unchanged?
    $display("T3 TX: writes beyond BUF ignored, read 0, no wrap-around       %s", (errors == e0) ? "ok" : "FAIL");

    // ------------------------------------------------------------ T4 TX owned by ethernet_tx
    e0 = errors;
    @(negedge clk) tx_busy = 1;
    for (int k = 0; k < 20; k++) begin
      automatic int w = $urandom_range(0, WORDS - 1);
      cpu(1, TXA(w), $urandom);              // ignored
      cpu(0, TXA(w));                        // reads 0
    end
    @(negedge clk) tx_busy = 0;
    // CPU write in the same clock as tx_start (GO): must be ignored too
    @(negedge clk);
    cpu_req = 1; cpu_we = 1; cpu_addr = TXA(0); cpu_wdata = 32'hFFFF_FFFF; cpu_be = 4'hF; tx_start = 1;
    @(negedge clk);
    cpu_req = 0; cpu_we = 0; tx_start = 0;
    for (int w = 0; w < WORDS; w++) cpu(0, TXA(w));
    $display("T4 TX: CPU locked out while busy and in the GO clock          %s", (errors == e0) ? "ok" : "FAIL");

    // ------------------------------------------------------------ T5 feeder
    e0 = errors;
    for (int w = 0; w < WORDS; w++) cpu(1, TXA(w), $urandom);
    @(negedge clk) tx_start = 1;             // GO: eth_buf reads word 0 now
    @(negedge clk) tx_start = 0; tx_busy = 1;
    for (int w = 0; w < WORDS; w++) begin
      automatic int t = 0;
      while (!tx_word_valid && t < 10) begin @(negedge clk); t++; end
      `CHECK(tx_word_valid, $sformatf("feeder: word %0d never became valid", w))
      `CHECK(t <= 1, $sformatf("feeder: word %0d took %0d clocks (ethernet_tx allows 15)", w, t + 1))
      `CHECK(tx_word === txm[w], $sformatf("feeder word %0d = %h, expected %h", w, tx_word, txm[w]))
      repeat ($urandom_range(1, 19)) begin   // ethernet_tx pops 16 clocks apart; vary it
        @(negedge clk);
        `CHECK(tx_word_valid && tx_word === txm[w], $sformatf("feeder word %0d changed while waiting", w))
      end
      tx_word_pop = 1;                       // take the word
      @(negedge clk) tx_word_pop = 0;
      `CHECK(!tx_word_valid, "tx_word_valid still 1 right after a pop")
    end
    @(negedge clk) tx_busy = 0;
    $display("T5 feeder: %0d words in order, valid only with fresh data      %s", WORDS, (errors == e0) ? "ok" : "FAIL");

    // ------------------------------------------------------------ T6 RX byte writes
    e0 = errors;
    begin
      int order [];
      order = new[BUF];
      foreach (order[i]) order[i] = i;
      order.shuffle();                       // random order
      foreach (order[i]) rx_write(order[i], 8'($urandom));
      @(negedge clk) rx_valid = 1;
      for (int w = 0; w < WORDS; w++) cpu(0, RXA(w));
      @(negedge clk) rx_valid = 0;
    end
    $display("T6 RX: %0d single-byte writes, random order, lanes correct    %s", BUF, (errors == e0) ? "ok" : "FAIL");

    // ------------------------------------------------------------ T7 RX beyond BUF
    e0 = errors;
    for (int i = BUF; i < 512; i++) rx_write(i, 8'hEE);   // must not wrap into i - BUF
    @(negedge clk) rx_valid = 1;
    for (int w = 0; w < WORDS; w++) cpu(0, RXA(w));
    for (int w = WORDS; w < 128; w++) cpu(0, RXA(w));    // beyond BUF reads 0
    @(negedge clk) rx_valid = 0;
    $display("T7 RX: writes at index >= BUF ignored                         %s", (errors == e0) ? "ok" : "FAIL");

    // ------------------------------------------------------------ T8 RX ownership
    e0 = errors;
    @(negedge clk) rx_valid = 1;             // CPU owns RX
    for (int k = 0; k < 30; k++) rx_write($urandom_range(0, BUF - 1), 8'($urandom));   // ignored
    for (int k = 0; k < 10; k++) cpu(1, RXA($urandom_range(0, WORDS - 1)), $urandom); // CPU can't write RX
    for (int w = 0; w < WORDS; w++) cpu(0, RXA(w));                                   // unchanged
    @(negedge clk) rx_valid = 0;             // hardware owns RX
    for (int k = 0; k < 10; k++) cpu(0, RXA($urandom_range(0, WORDS - 1)));           // read 0
    $display("T8 RX: hardware locked out while CPU owns it, and vice versa  %s", (errors == e0) ? "ok" : "FAIL");

    // ------------------------------------------------------------ T9 both at once
    e0 = errors;
    for (int w = 0; w < WORDS; w++) cpu(1, TXA(w), $urandom);
    @(negedge clk) rx_valid = 1;
    @(negedge clk) tx_start = 1;
    @(negedge clk) tx_start = 0; tx_busy = 1;
    fork
      for (int w = 0; w < WORDS; w++) begin  // feeder streaming TX
        while (!tx_word_valid) @(negedge clk);
        `CHECK(tx_word === txm[w], $sformatf("T9 feeder word %0d wrong", w))
        repeat (3) @(negedge clk);
        tx_word_pop = 1; @(negedge clk) tx_word_pop = 0;
      end
      for (int k = 0; k < 2*WORDS; k++)      // CPU reading RX meanwhile
        cpu(0, RXA($urandom_range(0, WORDS - 1)));
    join
    @(negedge clk) tx_busy = 0; rx_valid = 0;
    $display("T9 CPU reads RX while the feeder streams TX                   %s", (errors == e0) ? "ok" : "FAIL");

    // ------------------------------------------------------------ T10 random
    e0 = errors;
    for (int n = 0; n < 20000; n++) begin
      @(negedge clk);
      cpu_req   = $urandom_range(0, 1);
      cpu_we    = $urandom_range(0, 1);
      cpu_addr  = {1'($urandom), 7'($urandom_range(0, WORDS + 3))};   // a few beyond BUF too
      cpu_wdata = $urandom;
      cpu_be    = 4'($urandom);
      rx_wr     = $urandom_range(0, 1);
      rx_idx    = 9'($urandom_range(0, BUF + 8));
      rx_byte   = 8'($urandom);
      tx_start  = !tx_busy && ($urandom_range(0, 30) == 0);  // a GO now and then
      if (n % 50 == 0) tx_busy  = $urandom_range(0, 1);   // owners change now and then
      if (n % 70 == 0) rx_valid = $urandom_range(0, 1);
    end
    @(negedge clk); cpu_req = 0; rx_wr = 0; tx_busy = 0; rx_valid = 0; tx_start = 0;
    @(negedge clk);
    $display("T10 20000 random clocks on all ports vs ownership rules        %s", (errors == e0) ? "ok" : "FAIL");

    // ------------------------------------------------------------ summary
    if (errors == 0) $display("*** PASS tb_eth_buf (BUF=%0d): %0d checks ***", BUF, checks);
    else             $display("*** FAIL tb_eth_buf (BUF=%0d): %0d of %0d checks failed ***", BUF, errors, checks);
    $finish;
  end
endmodule
