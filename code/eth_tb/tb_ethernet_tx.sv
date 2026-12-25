// =============================================================================
// tb_ethernet_tx.sv  --  Block test for ethernet_tx (transmit state machine)
// -----------------------------------------------------------------------------
// THE DUT
//   On go_i, ethernet_tx sends one complete frame as dibits (tx_dibit_o, with
//   tx_en_o = 1 while sending):
//     7 x 0x55, 0xD5 | DA = peer | SA = own | EtherType | payload | 0x00 pad
//     up to 46 B | FCS (4 B, inverted CRC, bit 31 first)
//   then keeps busy_o high for a 48-clock gap, then pulses done_o (and ok_o if
//   the frame went out complete, err_o if it was aborted).
//   The payload comes from eth_buf one 32-bit word at a time: when the first
//   byte of a new word is due, ethernet_tx takes word_i (word_pop_o = 1). If
//   word_valid_i is 0 at that moment, the frame is aborted (TX_EN drops).
//
// HOW THE TEST KNOWS THE ANSWER
//   * The test plays eth_buf: a model hands out the payload words, with a
//     configurable delay after each pop (1 clock, like the real eth_buf) and an
//     optional "starve" point to force an abort.
//   * A wire monitor rebuilds bytes from the dibits (bits [1:0] first) and
//     compares every frame with expected_wire(), built by tb_eth_pkg with the
//     independent zlib-style CRC.
//
// WHAT IS CHECKED FOR EVERY FRAME
//   * every byte on the wire, and the exact frame length 8+14+max(len,46)+4
//   * TX_EN high for exactly 4 clocks per byte, no gaps inside the frame
//   * busy_o high from the clock after GO until done_o; done_o, ok_o once
//   * exactly ceil(len/4) words taken, only while busy, only when valid
//   * >= 48 clocks with TX_EN low between frames
// RULES CHECKED ON EVERY CLOCK
//   * tx_en_o -> busy_o;   word_pop_o -> word_valid_i and busy_o
//   * ok_o and err_o never together; ok_o only together with done_o
//     (err_o fires the moment the frame is aborted, done_o after the gap)
//
// TESTS (BUF = buffer size, 256 on the chip)
//   D1  by eye: 5-byte payload "hello", wire bytes printed with field names
//   L   every payload length 0..50, 63, 64, 65, BUF-1, BUF
//   K   len_i > BUF is clamped to BUF (BUF+1, 1023)
//   A   other MAC / EtherType values (checks the byte order of each field)
//   H   len_i changed right after GO does not change the frame (it is latched)
//   B   back-to-back: GO the moment busy drops; 48-clock gap kept
//   G   GO while busy is ignored, tried in preamble, header, data, FCS, gap
//   W   slow word supplier: word ready 12 clocks after each pop -> still fine
//   U   underrun: no word when needed (at word 0, 1, middle, last) -> TX_EN
//       drops early, err_o, no ok_o, sent bytes are a correct prefix; the
//       next frame is normal
//   R   reset in the middle of a frame: pins idle at once, next frame normal
//   X   200 random lengths 0..BUF
// =============================================================================
`timescale 1ns/1ps

module tb_ethernet_tx #(parameter int BUF = 256);
  import tb_eth_pkg::*;

  // ---------------------------------------------------------------- clock/reset
  logic clk = 0, rst_n = 0;
  always #10 clk = ~clk;                     // 20 ns period = 50 MHz (RMII REF_CLK)

  // ---------------------------------------------------------------- DUT
  logic        go = 0, busy, done, ok, err, tx_en;
  logic [9:0]  len = '0;
  logic [47:0] own  = 48'h02_00_00_00_05_74; // SA field
  logic [47:0] peer = 48'h02_00_00_00_00_01; // DA field
  logic [15:0] et   = 16'h88B5;
  logic [31:0] word;
  logic        word_valid, word_pop;
  logic [1:0]  tx_dibit;

  ethernet_tx #(.BufBytes(BUF)) dut (
    .clk_i(clk), .rst_ni(rst_n),
    .go_i(go), .len_i(len), .own_mac_i(own), .peer_mac_i(peer), .ethertype_i(et),
    .busy_o(busy), .done_o(done), .ok_o(ok), .err_o(err),
    .word_i(word), .word_valid_i(word_valid), .word_pop_o(word_pop),
    .tx_dibit_o(tx_dibit), .tx_en_o(tx_en)
  );

  // ---------------------------------------------------------------- bookkeeping
  int errors = 0, checks = 0;
  `define CHECK(c, m) begin checks++; if (!(c)) begin errors++; if (errors < 40) $display("    ERROR @%0t: %s", $time, m); end end

  // ================================================================ WORD SUPPLIER
  // Plays eth_buf. words[] holds the payload words still to hand out. After a
  // pop, the next word becomes valid `delay` clocks later (eth_buf: 1).
  // starve_after >= 0: after that many pops, never offer another word.
  logic [31:0] words [$];
  int          n_pops       = 0;
  int          delay        = 1;
  int          wait_cnt     = 0;             // clocks since the last pop
  int          starve_after = -1;
  bit          primed       = 0;             // first word offered (eth_buf reads it at GO)

  always @(negedge clk) begin
    word       <= (words.size() > 0) ? words[0] : 32'hDEAD_BEEF;
    word_valid <= primed && (words.size() > 0) && (wait_cnt >= delay) &&
                  (starve_after < 0 || n_pops < starve_after);
  end

  always @(posedge clk) begin
    if (rst_n && word_pop) begin
      `CHECK(word_valid, "word_pop_o while word_valid_i = 0")
      `CHECK(busy,       "word_pop_o while not busy")
      void'(words.pop_front());              // word taken
      n_pops++;
      wait_cnt = 0;                          // next one needs `delay` clocks
    end else wait_cnt++;
  end

  // load(): put payload p into the supplier as little-endian words
  task automatic load(input bytes_t p);
    logic [31:0] w;
    words = {}; n_pops = 0; wait_cnt = 0; primed = 1;
    for (int i = 0; i < p.size(); i += 4) begin
      w = '0;
      for (int l = 0; l < 4; l++) if (i + l < p.size()) w[8*l +: 8] = p[i+l];   // byte i+l -> lane l
      words.push_back(w);
    end
  endtask

  // ================================================================ WIRE MONITOR
  bytes_t frames [$];                        // every frame seen on the wire
  int     gaps   [$];                        // TX_EN-low clocks before each frame
  int     n_done = 0, n_ok = 0, n_err = 0;
  bytes_t cur;
  logic [7:0] sh;
  int     ndib = 0, idle = 1000;
  logic   en_d = 0, busy_d = 0;

  always @(posedge clk) begin
    #1;                                      // DUT outputs after this edge
    if (rst_n) begin
      // ---- per-clock rules
      `CHECK(!tx_en || busy, "tx_en_o high while busy_o low")
      `CHECK(!(ok && err),   "ok_o and err_o together")
      `CHECK(!ok || done, "ok_o without done_o")   // ok comes with done, after the gap
      // (err_o fires at the moment of the abort; done_o follows after the gap)
      if (done) `CHECK(!busy && busy_d, "done_o not on the first idle clock")
      // ---- rebuild bytes
      if (tx_en) begin
        if (!en_d) gaps.push_back(idle);     // new frame starts
        sh = {tx_dibit, sh[7:2]};            // new dibit goes in at the top
        if (++ndib % 4 == 0) cur.push_back(sh);   // 4 dibits = 1 byte
      end else if (en_d) begin               // frame ended
        `CHECK(ndib % 4 == 0, "frame ended in the middle of a byte")
        frames.push_back(cur);
        cur = {}; ndib = 0; idle = 0;
      end
      if (!tx_en) idle++;
      if (done) n_done++;
      if (ok)   n_ok++;
      if (err)  n_err++;
    end
    en_d   = tx_en;
    busy_d = busy;
  end

  // ================================================================ HELPERS
  // What must appear on the wire for payload p
  function automatic bytes_t expected_wire(input bytes_t p);
    bytes_t e, body;
    e = '{8'h55, 8'h55, 8'h55, 8'h55, 8'h55, 8'h55, 8'h55, 8'hD5};   // preamble + SFD
    body = make_frame(peer, own, et, p);     // DA = peer, SA = own, pad, FCS
    foreach (body[i]) e.push_back(body[i]);
    return e;
  endfunction

  // GO pulse (1 clock) with length n
  task automatic start(input int n);
    @(negedge clk); len = 10'(n); go = 1;
    @(negedge clk); go = 0;
  endtask

  task automatic wait_idle();
    automatic int t = 0;
    while (busy && t < 50000) begin @(posedge clk); t++; end
    `CHECK(!busy, "busy_o never dropped")
    @(negedge clk);
  endtask

  // Send payload p (len register = len_reg) and check everything about it
  int n_frames_checked = 0;
  task automatic send_check(input string name, input bytes_t p, input int len_reg, input bit quiet = 0);
    automatic int     nf = frames.size(), nd = n_done, nok = n_ok, ner = n_err, e0 = errors, bad = 0, t_go;
    bytes_t e;
    e = expected_wire(p);
    load(p);
    start(len_reg);
    #1 `CHECK(busy, $sformatf("%s: busy_o not set the clock after GO", name))
    wait_idle();
    n_frames_checked++;
    `CHECK(frames.size() == nf + 1, $sformatf("%s: %0d frames on the wire (expected 1)", name, frames.size() - nf))
    `CHECK(n_done == nd + 1 && n_ok == nok + 1 && n_err == ner,
           $sformatf("%s: done/ok/err pulses %0d/%0d/%0d (expected 1/1/0)", name, n_done - nd, n_ok - nok, n_err - ner))
    `CHECK(n_pops == (p.size() + 3) / 4, $sformatf("%s: took %0d words, expected %0d", name, n_pops, (p.size() + 3) / 4))
    if (frames.size() == nf + 1) begin
      foreach (e[i]) if (i >= frames[nf].size() || frames[nf][i] !== e[i]) bad++;
      `CHECK(frames[nf].size() == e.size() && bad == 0,
             $sformatf("%s: %0d B on the wire (expected %0d), %0d bytes differ", name, frames[nf].size(), e.size(), bad))
    end
    if (!quiet) $display("  %-50s %0d B on the wire  %s", name, (frames.size() > nf) ? frames[nf].size() : 0,
                         (errors == e0) ? "ok" : "FAIL");
  endtask

  // ================================================================ TESTS
  initial begin
    bytes_t p;
    int e0;
    if ($test$plusargs("vcd")) begin $dumpfile("tb_ethernet_tx.vcd"); $dumpvars(0, tb_ethernet_tx); end
    repeat (3) @(posedge clk);
    rst_n = 1;
    repeat (3) @(posedge clk);
    #1 `CHECK(!tx_en && !busy, "not idle after reset")
    $display("BUF = %0d bytes", BUF);

    // ------------------------------------------------------------ D1 by eye
    p = '{8'h68, 8'h65, 8'h6C, 8'h6C, 8'h6F};          // ASCII "hello"
    send_check("D1 by eye: payload \"hello\" (5 B)", p, 5);
    begin
      bytes_t w;
      w = frames[$];
      $display("    what went out on the wire, by field:");
      $display("      preamble+SFD : %02h %02h %02h %02h %02h %02h %02h %02h  (expect 55 x7, d5)", w[0], w[1], w[2], w[3], w[4], w[5], w[6], w[7]);
      $display("      DA (peer)    : %02h %02h %02h %02h %02h %02h        (expect 02 00 00 00 00 01)", w[8], w[9], w[10], w[11], w[12], w[13]);
      $display("      SA (own)     : %02h %02h %02h %02h %02h %02h        (expect 02 00 00 00 05 74)", w[14], w[15], w[16], w[17], w[18], w[19]);
      $display("      EtherType    : %02h %02h                      (expect 88 b5)", w[20], w[21]);
      $display("      payload      : %02h %02h %02h %02h %02h               (expect 68 65 6c 6c 6f = \"hello\")", w[22], w[23], w[24], w[25], w[26]);
      begin
        automatic int nz = 0;
        for (int i = 27; i <= 67; i++) if (w[i] != 8'h00) nz++;   // 46 - 5 = 41 pad bytes
        $display("      pad          : 41 bytes, all zero? %s", (nz == 0) ? "yes" : "NO");
      end
      $display("      FCS          : %02h %02h %02h %02h              (reference CRC of DA..pad: %08h, low byte first)",
               w[68], w[69], w[70], w[71], ref_crc32(w[8:67]));
    end

    // ------------------------------------------------------------ L lengths
    for (int n = 0; n <= 50; n++)
      send_check($sformatf("L payload %0d B", n), rand_bytes(n), n, (n % 10 != 0) && n != 45 && n != 46 && n != 47);
    begin
      automatic int lens [5] = '{63, 64, 65, BUF - 1, BUF};
      foreach (lens[k]) send_check($sformatf("L payload %0d B", lens[k]), rand_bytes(lens[k]), lens[k]);
    end

    // ------------------------------------------------------------ K clamp
    send_check($sformatf("K len_i = %0d -> clamped to %0d", BUF + 1, BUF), rand_bytes(BUF), BUF + 1);
    send_check($sformatf("K len_i = 1023 -> clamped to %0d", BUF), rand_bytes(BUF), 1023);

    // ------------------------------------------------------------ A addresses
    own = 48'h0A_0B_0C_0D_0E_0F; peer = 48'h1A_2B_3C_4D_5E_6F; et = 16'h1234;
    send_check("A own 0a:0b:..:0f, peer 1a:2b:..:6f, type 1234", rand_bytes(60), 60);
    own = 48'h02_00_00_00_05_74; peer = 48'h02_00_00_00_00_01; et = 16'h88B5;

    // ------------------------------------------------------------ H latched length
    e0 = errors;
    begin
      automatic int nf = frames.size();
      p = rand_bytes(100); load(p);
      start(100);
      @(negedge clk); len = 10'd7;            // change TX_LEN right after GO
      wait_idle();
      `CHECK(frames.size() == nf + 1 && frames[nf] == expected_wire(p), "length change after GO changed the frame")
    end
    $display("  %-50s                    %s", "H len_i changed after GO -> frame unchanged", (errors == e0) ? "ok" : "FAIL");

    // ------------------------------------------------------------ B back-to-back
    e0 = errors;
    begin
      automatic int g0 = gaps.size();
      for (int k = 0; k < 4; k++) begin
        p = rand_bytes(46); load(p);
        start(46);
        while (busy) @(posedge clk);         // GO again the moment busy drops
      end
      wait_idle();
      for (int k = g0 + 1; k < gaps.size(); k++)
        `CHECK(gaps[k] >= 48, $sformatf("gap of only %0d clocks", gaps[k]))
      $display("  %-50s %0d, %0d, %0d clocks  %s", "B back-to-back gaps (>= 48)",
               gaps[g0+1], gaps[g0+2], gaps[g0+3], (errors == e0) ? "ok" : "FAIL");
    end

    // ------------------------------------------------------------ G GO while busy
    // Second GO at a clock inside each phase of the frame:
    //   preamble (5), header (40), data (150), FCS (4*(22+100)+5), gap (+40)
    e0 = errors;
    begin
      automatic int at [5] = '{5, 40, 150, 4*(22 + 100) + 5, 4*(22 + 100) + 16 + 40};
      automatic string ph [5] = '{"preamble", "header", "data", "FCS", "gap"};
      foreach (at[k]) begin
        automatic int nf = frames.size(), nd = n_done;
        p = rand_bytes(100); load(p);
        start(100);
        repeat (at[k] - 1) @(posedge clk);
        start(30);                           // must be ignored
        wait_idle();
        repeat (60) @(posedge clk);
        `CHECK(frames.size() == nf + 1 && n_done == nd + 1, $sformatf("GO in %s started another frame", ph[k]))
        `CHECK(frames[nf] == expected_wire(p), $sformatf("GO in %s changed the frame", ph[k]))
      end
    end
    $display("  %-50s                    %s", "G GO during preamble/header/data/FCS/gap ignored", (errors == e0) ? "ok" : "FAIL");

    // ------------------------------------------------------------ W slow supplier
    delay = 12;
    send_check("W word ready 12 clocks after each pop", rand_bytes(BUF), BUF);
    delay = 1;

    // ------------------------------------------------------------ U underrun
    begin
      automatic int nw = (200 + 3) / 4;
      automatic int starve [4] = '{0, 1, 25, nw - 1};
      foreach (starve[k]) begin
        automatic int     nf = frames.size(), ner = n_err, nok = n_ok, nd = n_done, bad = 0;
        bytes_t e;
        e0 = errors;
        p = rand_bytes(200); load(p);
        e = expected_wire(p);
        starve_after = starve[k];            // supplier stops after this many words
        start(200);
        wait_idle();
        starve_after = -1;
        `CHECK(n_err == ner + 1 && n_ok == nok && n_done == nd + 1,
               $sformatf("starve after %0d words: err/ok/done %0d/%0d/%0d (expected 1/0/1)", starve[k], n_err - ner, n_ok - nok, n_done - nd))
        `CHECK(frames.size() == nf + 1 && frames[nf].size() < e.size(), $sformatf("starve after %0d words: frame not cut short", starve[k]))
        if (frames.size() == nf + 1) begin   // what was sent must be a correct beginning
          foreach (frames[nf][i]) if (frames[nf][i] !== e[i]) bad++;
          `CHECK(bad == 0, $sformatf("starve after %0d words: %0d sent bytes wrong", starve[k], bad))
        end
        $display("  %-50s cut at %0d B        %s", $sformatf("U underrun after %0d words", starve[k]),
                 (frames.size() > nf) ? frames[nf].size() : 0, (errors == e0) ? "ok" : "FAIL");
      end
    end
    send_check("U normal frame after the aborts", rand_bytes(120), 120);

    // ------------------------------------------------------------ R reset mid-frame
    e0 = errors;
    p = rand_bytes(200); load(p);
    start(200);
    repeat (300) @(posedge clk);
    @(negedge clk) rst_n = 0;
    #1 `CHECK(!tx_en && !busy, "tx_en/busy not 0 in reset")
    @(negedge clk) rst_n = 1;
    en_d = 0; cur = {}; ndib = 0;            // forget the half frame in the monitor
    repeat (5) @(posedge clk);
    #1 `CHECK(!tx_en && !busy, "not idle after reset")
    $display("  %-50s                    %s", "R reset in the middle of a frame -> idle", (errors == e0) ? "ok" : "FAIL");
    send_check("R normal frame after the reset", rand_bytes(80), 80);

    // ------------------------------------------------------------ X random
    e0 = errors;
    for (int n = 0; n < 200; n++) begin
      automatic int l = $urandom_range(0, BUF);
      send_check("X", rand_bytes(l), l, 1);
    end
    $display("  %-50s                    %s", "X 200 random lengths 0..BUF", (errors == e0) ? "ok" : "FAIL");

    // ------------------------------------------------------------ summary
    if (errors == 0) $display("*** PASS tb_ethernet_tx (BUF=%0d): %0d frames, %0d checks ***", BUF, frames.size(), checks);
    else             $display("*** FAIL tb_ethernet_tx (BUF=%0d): %0d of %0d checks failed ***", BUF, errors, checks);
    $finish;
  end
endmodule
