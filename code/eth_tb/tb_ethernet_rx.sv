// =============================================================================
// tb_ethernet_rx.sv  --  Block test for ethernet_rx (receive state machine)
// -----------------------------------------------------------------------------
// THE DUT
//   ethernet_rx takes the clean dibit stream from rmii.sv (rx_valid, rx_data,
//   rx_err, rx_eof), finds the preamble/SFD, checks the 14-byte header against
//   our MAC, the peer MAC and the EtherType, writes the payload (and FCS) into
//   the RX buffer one byte at a time (wr_o / wr_idx / wr_byte), and at the end
//   of every frame fires exactly ONE result pulse:
//     commit_o (+ commit_len_o)  good frame, it is in the buffer
//     drop_crc_o                 FCS wrong
//     drop_filter_o              wrong DA, SA or EtherType
//     drop_ovf_o                 for us, but the CPU still owns the buffer
//     drop_len_o                 < 64 B, ended inside the header, or payload > BUF
//     drop_err_o                 PHY RX_ER, or the frame ended mid-byte
//   Some frames get NO pulse at all, on purpose: RX disabled, no SFD, or the
//   receiver started listening in the middle of a frame.
//
// HOW THE TEST KNOWS THE ANSWER
//   Every test case states what SHOULD happen (e.g. "wrong SA -> FILT"). The
//   frame itself is built by tb_eth_pkg::make_frame with the independent CRC.
//   The testbench plays rmii.sv: it drives rx_valid/rx_data/rx_err/rx_eof
//   directly. A monitor records every write and every result pulse.
//
// WHAT IS CHECKED FOR EVERY FRAME
//   * exactly one result pulse of the expected kind (or none, when expected)
//   * for a good frame: commit_len_o = payload length (with padding), the
//     buffer holds exactly the payload, and the writes went to index 0, 1, 2,
//     ... in order, each index once, and never at index >= BUF
//   * frames rejected in the header (FILT, OVF) never write the buffer
// RULES CHECKED ON EVERY CLOCK
//   * at most one result pulse at a time
//   * wr_idx < BUF whenever wr_o = 1
//   * no write while full_buffer = 1 (the CPU owns the buffer then)
//
// TESTS (BUF = buffer size, 256 on the chip; run with make BUF=512 too)
//   D1  by eye: one 64-byte frame, payload 00 01 02 ..., write log printed
//   G   good frames: payload 0..45 (padded to 46), 46, 47, 100, BUF-1, BUF
//   P   preamble variants: minimal "01 11", 100-dibit preamble, 00s before it
//   L   length: runts, ends inside the header (every length 1..13 bytes),
//       payload BUF+1, BUF+2, 1500
//   F   filter: DA / SA wrong in each of the 6 bytes, EtherType wrong in each
//       byte, broadcast, IPv4; other MAC values; EtherType register changed
//   C   CRC: each of the 4 FCS bytes damaged, payload bit flipped
//   O   overflow: buffer owned by CPU -> OVF; owner releases it before the
//       header ends -> accepted
//   E   errors: RX_ER in preamble, SFD, header, payload, FCS, last dibit;
//       frame ending 1, 2 or 3 dibits into a byte
//   N   no result: RX disabled, preamble without SFD, joined mid-frame,
//       preamble broken by a 00, only 00 dibits
//   V   rx_valid gaps in the middle of a frame (data must not be lost)
//   R   reset in the middle of a frame, then a normal frame
//   M   300 random frames of every kind mixed, back to back, 1 idle clock apart
// =============================================================================
`timescale 1ns/1ps

module tb_ethernet_rx #(parameter int BUF = 256);
  import tb_eth_pkg::*;

  // ---------------------------------------------------------------- constants
  localparam logic [47:0] OWN  = 48'h02_00_00_00_05_74;   // our MAC (chip_mac_addr)
  localparam logic [47:0] PEER = 48'h02_00_00_00_00_01;   // the one sender we accept
  localparam logic [15:0] ET   = 16'h88B5;                 // raw EtherType

  // possible outcomes of one frame
  typedef enum int { R_OK, R_CRC, R_FILT, R_OVF, R_LEN, R_ERR, R_NONE } res_e;
  string rname [7] = '{"OK", "CRC", "FILT", "OVF", "LEN", "ERR", "NONE"};

  // ---------------------------------------------------------------- clock/reset
  logic clk = 0, rst_n = 0;
  always #10 clk = ~clk;                     // 20 ns period = 50 MHz (RMII REF_CLK)

  // ---------------------------------------------------------------- DUT
  // inputs (driven by this test, playing rmii.sv and eth_regs)
  logic        rx_valid = 0, rx_err = 0, rx_eof = 0;
  logic [1:0]  rx_data = '0;
  logic        rx_enable = 1, full_buffer = 0;
  logic [47:0] own = OWN, peer = PEER;
  logic [15:0] etype = ET;
  // outputs
  logic        wr_o, commit_o, drop_crc_o, drop_filter_o, drop_ovf_o, drop_len_o, drop_err_o;
  logic [8:0]  wr_idx;
  logic [7:0]  wr_byte;
  logic [9:0]  commit_len_o;

  ethernet_rx #(.buffer(BUF)) dut (
    .clk(clk), .rst_n(rst_n),
    .rx_valid, .rx_data, .rx_err, .rx_eof,
    .rx_enable, .chip_mac_addr(own), .source_mac_addr(peer), .ethertype(etype), .full_buffer,
    .wr_o, .wr_idx, .wr_byte,
    .commit_o, .commit_len_o, .drop_crc_o, .drop_filter_o, .drop_ovf_o, .drop_len_o, .drop_err_o
  );

  // ---------------------------------------------------------------- bookkeeping
  int errors = 0, checks = 0;
  `define CHECK(c, m) begin checks++; if (!(c)) begin errors++; if (errors < 40) $display("    ERROR @%0t: %s", $time, m); end end
  bit show_writes = 0;                       // 1 = print every buffer write (D1)

  // ================================================================ MONITOR
  logic [7:0] mem [0:511];                   // model of the RX buffer (what was written)
  int         wlog_idx [$];                  // write indices of the current frame, in order
  res_e       results [$];                   // result pulses, in order
  int         last_len;                      // commit_len_o of the last commit

  always @(posedge clk) begin
    if (rst_n) begin
      // ---- per-clock rules
      `CHECK($countones({commit_o, drop_crc_o, drop_filter_o, drop_ovf_o, drop_len_o, drop_err_o}) <= 1,
             "two result pulses in the same clock")
      if (wr_o) begin
        `CHECK(wr_idx < BUF, $sformatf("write at index %0d >= BUF %0d", wr_idx, BUF))
        `CHECK(!full_buffer, "write while full_buffer = 1 (CPU owns the buffer)")
        mem[wr_idx] = wr_byte;               // remember the byte
        wlog_idx.push_back(wr_idx);          // remember the order
        if (show_writes) $display("      write: buffer[%3d] <= %02h", wr_idx, wr_byte);
      end
      // ---- result pulses (outputs are combinational in S_CHECK, sampled here)
      if (commit_o)      begin results.push_back(R_OK); last_len = commit_len_o; end
      if (drop_crc_o)    results.push_back(R_CRC);
      if (drop_filter_o) results.push_back(R_FILT);
      if (drop_ovf_o)    results.push_back(R_OVF);
      if (drop_len_o)    results.push_back(R_LEN);
      if (drop_err_o)    results.push_back(R_ERR);
    end
  end

  // ================================================================ DRIVER
  // Builds the dibit list for one frame and drives it like rmii.sv would.
  //   f        frame bytes after the SFD (DA .. FCS), see make_frame
  //   pre      number of 01 dibits before the closing 11 of the SFD
  //            (a real frame has 31: 7 x 0x55 + 3 dibits of 0xD5)
  //   lead00   00 dibits before the preamble (some PHYs do that)
  //   er_at    dibit index (in the whole list) that gets rx_err = 1; -1 = none
  //   cut      dibits removed from the end (to end a frame mid-byte)
  //   gaps     1 = random clocks with rx_valid = 0 between dibits
  //   no_sfd   1 = preamble only, no SFD, no frame
  //   raw      1 = send f's dibits with no preamble at all
  //   rst_at   dibit index at which reset is pulsed (-1 = never)
  task automatic drive(input bytes_t f, input int pre = 31, input int lead00 = 0,
                       input int er_at = -1, input int cut = 0, input bit gaps = 0,
                       input bit no_sfd = 0, input bit raw = 0, input int idle = 4,
                       input int rst_at = -1);
    logic [1:0] all [$];                     // every dibit of this frame, in order
    logic [1:0] fd  [$];
    all = {};
    repeat (lead00) all.push_back(2'b00);
    if (!raw) begin
      repeat (pre) all.push_back(2'b01);     // preamble
      if (!no_sfd) all.push_back(2'b11);     // last dibit of the SFD (0xD5 = 01 01 01 11)
    end
    if (!no_sfd) begin
      to_dibits(f, fd);                      // the frame itself
      foreach (fd[i]) all.push_back(fd[i]);
    end
    repeat (cut) void'(all.pop_back());      // optionally end mid-byte
    foreach (all[i]) begin
      if (gaps && ($urandom % 4 == 0)) begin @(negedge clk); rx_valid = 0; rx_err = 0; end
      @(negedge clk);
      rx_valid = 1; rx_data = all[i]; rx_err = (i == er_at);
      if (i == rst_at) begin rst_n = 0; @(negedge clk); rst_n = 1; end
    end
    @(negedge clk); rx_valid = 0; rx_err = 0; rx_data = 2'b00; rx_eof = 1;   // end of frame (1 clock)
    @(negedge clk); rx_eof = 0;
    repeat (idle) @(negedge clk);            // idle clocks before the next frame
  endtask

  // ================================================================ ONE CASE
  // Send a frame and check the outcome. For R_OK also check the stored payload
  // and the write pattern. Prints one line per case.
  int n_cases = 0;
  task automatic expect_result(input string name, input bytes_t f, input res_e exp,
                               input int pre = 31, input int lead00 = 0, input int er_at = -1,
                               input int cut = 0, input bit gaps = 0, input bit no_sfd = 0,
                               input bit raw = 0, input int idle = 4, input bit quiet = 0);
    automatic int n0 = results.size(), e0 = errors;
    wlog_idx = {};
    drive(f, pre, lead00, er_at, cut, gaps, no_sfd, raw, idle);
    n_cases++;
    if (exp == R_NONE) begin
      `CHECK(results.size() == n0, $sformatf("%s: expected no result, got %0d pulse(s)", name, results.size() - n0))
      `CHECK(wlog_idx.size() == 0, $sformatf("%s: wrote the buffer", name))
    end else if (results.size() != n0 + 1) begin
      `CHECK(0, $sformatf("%s: %0d result pulses (expected 1 x %s)", name, results.size() - n0, rname[exp]))
    end else begin
      `CHECK(results[n0] == exp, $sformatf("%s: got %s, expected %s", name, rname[results[n0]], rname[exp]))
      if (exp == R_FILT || exp == R_OVF)
        `CHECK(wlog_idx.size() == 0, $sformatf("%s: rejected in the header but wrote the buffer", name))
      if (exp == R_OK && results[n0] == R_OK) begin
        automatic int plen   = f.size() - 18;
        automatic int nwr    = (plen + 4 < BUF) ? plen + 4 : BUF;
        automatic int bad    = 0, order = 0;
        `CHECK(last_len == plen, $sformatf("%s: commit_len %0d, expected %0d", name, last_len, plen))
        for (int i = 0; i < plen; i++) if (mem[i] !== f[14 + i]) bad++;
        `CHECK(bad == 0, $sformatf("%s: %0d stored payload bytes wrong", name, bad))
        foreach (wlog_idx[i]) if (wlog_idx[i] != i) order++;
        `CHECK(wlog_idx.size() == nwr && order == 0,
               $sformatf("%s: %0d writes (expected %0d at 0,1,2,..), %0d out of order", name, wlog_idx.size(), nwr, order))
      end
    end
    if (!quiet)
      $display("  %-56s -> %-4s %s", name, (results.size() > n0) ? rname[results[$]] : "none",
               (errors == e0) ? "ok" : "FAIL");
  endtask

  // ================================================================ TESTS
  initial begin
    bytes_t f, p;
    if ($test$plusargs("vcd")) begin $dumpfile("tb_ethernet_rx.vcd"); $dumpvars(0, tb_ethernet_rx); end
    repeat (3) @(posedge clk);
    rst_n = 1;
    repeat (2) @(posedge clk);
    $display("BUF = %0d bytes", BUF);

    // ------------------------------------------------------------ D1 by eye
    // 64-byte frame, payload = 00 01 02 ... 2D. Expect: 50 writes to index
    // 0..49 (46 payload bytes, then the 4 FCS bytes), then one OK pulse with
    // commit_len = 46. Compare the write log with the hexdump.
    $display("D1 by eye: 64 B frame, payload 00 01 02 .. 2d; expect writes [0..49], OK, len 46");
    f = make_frame(OWN, PEER, ET, count_bytes(46));
    hexdump("frame after SFD (DA SA ET | payload | FCS)", f);
    show_writes = 1;
    expect_result("D1 by-eye 64 B frame", f, R_OK);
    show_writes = 0;
    $display("      commit_len_o was %0d", last_len);

    // ------------------------------------------------------------ G good frames
    for (int n = 0; n < 46; n++)             // short payloads arrive padded to 46
      expect_result($sformatf("G payload %0d B (padded to 46)", n), make_frame(OWN, PEER, ET, rand_bytes(n)), R_OK,
                    31, 0, -1, 0, 0, 0, 0, 4, n % 9 != 0);   // print every 9th line only
    begin
      automatic int lens [5] = '{46, 47, 100, BUF - 1, BUF};
      foreach (lens[k])
        expect_result($sformatf("G payload %0d B", lens[k]), make_frame(OWN, PEER, ET, rand_bytes(lens[k])), R_OK);
    end

    // ------------------------------------------------------------ P preamble
    expect_result("P minimal preamble: one 01 then 11", make_frame(OWN, PEER, ET, rand_bytes(60)), R_OK, 1);
    expect_result("P long preamble: 100 x 01",           make_frame(OWN, PEER, ET, rand_bytes(60)), R_OK, 100);
    expect_result("P 8 x 00 dibits before the preamble", make_frame(OWN, PEER, ET, rand_bytes(60)), R_OK, 31, 8);

    // ------------------------------------------------------------ L length
    expect_result("L runt: 45 B payload, not padded (63 B)", make_frame(OWN, PEER, ET, rand_bytes(45), 0), R_LEN);
    expect_result("L runt: no payload at all (18 B)",        make_frame(OWN, PEER, ET, rand_bytes(0), 0),  R_LEN);
    for (int n = 1; n <= 13; n++) begin      // frame cut off inside the header
      f = make_frame(OWN, PEER, ET, rand_bytes(60));
      f = f[0:n-1];
      expect_result($sformatf("L ends after %0d header bytes", n), f, R_LEN, 31, 0, -1, 0, 0, 0, 0, 4, n % 4 != 1);
    end
    expect_result($sformatf("L payload BUF+1 = %0d B", BUF + 1), make_frame(OWN, PEER, ET, rand_bytes(BUF + 1)), R_LEN);
    expect_result($sformatf("L payload BUF+2 = %0d B", BUF + 2), make_frame(OWN, PEER, ET, rand_bytes(BUF + 2)), R_LEN);
    expect_result("L payload 1500 B (legal Ethernet, too big)",   make_frame(OWN, PEER, ET, rand_bytes(1500)), R_LEN);

    // ------------------------------------------------------------ F filter
    for (int b = 0; b < 6; b++)              // destination MAC wrong in byte b
      expect_result($sformatf("F DA wrong in byte %0d", b),
                    make_frame(OWN ^ (48'h01 << (8*(5-b))), PEER, ET, rand_bytes(60)), R_FILT);
    for (int b = 0; b < 6; b++)              // source MAC wrong in byte b
      expect_result($sformatf("F SA wrong in byte %0d", b),
                    make_frame(OWN, PEER ^ (48'h80 << (8*(5-b))), ET, rand_bytes(60)), R_FILT);
    expect_result("F EtherType high byte wrong (0x89B5)", make_frame(OWN, PEER, 16'h89B5, rand_bytes(60)), R_FILT);
    expect_result("F EtherType low byte wrong (0x88B4)",  make_frame(OWN, PEER, 16'h88B4, rand_bytes(60)), R_FILT);
    expect_result("F IPv4 (0x0800)",                      make_frame(OWN, PEER, 16'h0800, rand_bytes(60)), R_FILT);
    expect_result("F broadcast DA FF:FF:FF:FF:FF:FF",     make_frame(48'hFFFF_FFFF_FFFF, PEER, ET, rand_bytes(60)), R_FILT);
    expect_result("F DA and SA swapped",                  make_frame(PEER, OWN, ET, rand_bytes(60)), R_FILT);
    own = 48'h0A_0B_0C_0D_0E_0F; peer = 48'h1A_2B_3C_4D_5E_6F;   // other addresses: byte order check
    expect_result("F other MACs configured, frame matches",  make_frame(48'h0A_0B_0C_0D_0E_0F, 48'h1A_2B_3C_4D_5E_6F, ET, rand_bytes(60)), R_OK);
    expect_result("F other MACs configured, old frame",      make_frame(OWN, PEER, ET, rand_bytes(60)), R_FILT);
    own = OWN; peer = PEER;
    etype = 16'h1234;                        // EtherType register changed by firmware
    expect_result("F EtherType reg = 0x1234, frame 0x1234", make_frame(OWN, PEER, 16'h1234, rand_bytes(60)), R_OK);
    expect_result("F EtherType reg = 0x1234, frame 0x88B5", make_frame(OWN, PEER, ET, rand_bytes(60)), R_FILT);
    etype = ET;

    // ------------------------------------------------------------ C CRC
    for (int k = 0; k < 4; k++) begin
      f = make_frame(OWN, PEER, ET, rand_bytes(80));
      f[f.size() - 4 + k] ^= 8'h01;          // damage FCS byte k
      expect_result($sformatf("C FCS byte %0d damaged", k), f, R_CRC);
    end
    f = make_frame(OWN, PEER, ET, rand_bytes(80)); f[40] ^= 8'h20;
    expect_result("C one payload bit flipped", f, R_CRC);
    f = make_frame(OWN, PEER, ET, rand_bytes(BUF)); f[14 + BUF - 1] ^= 8'h80;
    expect_result("C last payload bit of a full-size frame", f, R_CRC);

    // ------------------------------------------------------------ O overflow
    full_buffer = 1;
    expect_result("O CPU still owns the buffer -> OVF, no writes", make_frame(OWN, PEER, ET, rand_bytes(100)), R_OVF);
    fork                                     // CPU releases the buffer during the header
      expect_result("O buffer released during the header -> OK", make_frame(OWN, PEER, ET, rand_bytes(100)), R_OK);
      begin repeat (31 + 1 + 4*10) @(posedge clk); @(negedge clk) full_buffer = 0; end
    join

    // ------------------------------------------------------------ E errors
    // dibit numbering: 31 preamble, 1 SFD (index 31), then frame dibits from 32
    expect_result("E RX_ER in the preamble",    make_frame(OWN, PEER, ET, rand_bytes(80)), R_ERR, 31, 0, 10);
    expect_result("E RX_ER on the SFD dibit",   make_frame(OWN, PEER, ET, rand_bytes(80)), R_ERR, 31, 0, 31);
    expect_result("E RX_ER in the header",      make_frame(OWN, PEER, ET, rand_bytes(80)), R_ERR, 31, 0, 32 + 4*5);
    expect_result("E RX_ER in the payload",     make_frame(OWN, PEER, ET, rand_bytes(80)), R_ERR, 31, 0, 32 + 4*40);
    expect_result("E RX_ER in the FCS",         make_frame(OWN, PEER, ET, rand_bytes(80)), R_ERR, 31, 0, 32 + 4*(14+80+2));
    expect_result("E RX_ER on the very last dibit", make_frame(OWN, PEER, ET, rand_bytes(80)), R_ERR, 31, 0, 32 + 4*(14+80+4) - 1);
    for (int c = 1; c <= 3; c++)
      expect_result($sformatf("E frame ends %0d dibit(s) into a byte", 4 - c),
                    make_frame(OWN, PEER, ET, rand_bytes(80)), R_ERR, 31, 0, -1, c);

    // ------------------------------------------------------------ N no result
    rx_enable = 0;
    expect_result("N RX disabled (CTRL.RX_EN = 0)", make_frame(OWN, PEER, ET, rand_bytes(80)), R_NONE);
    rx_enable = 1;
    expect_result("N preamble but no SFD", make_frame(OWN, PEER, ET, rand_bytes(80)), R_NONE, 31, 0, -1, 0, 0, 1);
    f = '{8'hA6}; f = {f, rand_bytes(80)};   // first dibit 10: we joined mid-frame
    expect_result("N started listening mid-frame (first dibit 10)", f, R_NONE, 0, 0, -1, 0, 0, 0, 1);
    f = '{8'h01}; f = {f, make_frame(OWN, PEER, ET, rand_bytes(60))};   // 01 then 00: preamble broken
    expect_result("N preamble interrupted by a 00 dibit", f, R_NONE, 0, 0, -1, 0, 0, 0, 1);
    f = '{8'h00, 8'h00, 8'h00};
    expect_result("N only 00 dibits, then end", f, R_NONE, 0, 0, -1, 0, 0, 0, 1);

    // ------------------------------------------------------------ V valid gaps
    expect_result("V rx_valid gaps inside a frame", make_frame(OWN, PEER, ET, rand_bytes(BUF)), R_OK,
                  31, 0, -1, 0, 1);

    // ------------------------------------------------------------ R reset
    begin
      automatic int n0 = results.size(), e0 = errors;
      bytes_t ff;
      wlog_idx = {};
      ff = {};
      repeat (100) ff.push_back(8'hFF);      // payload of 0xFF = dibits 11 11 11 11
      // Reset is pulsed at payload byte 16. After reset the DUT is back in its
      // idle state and the next dibit it sees is 11, which is not a preamble,
      // so it must ignore the rest of the frame and report nothing.
      drive(make_frame(OWN, PEER, ET, ff), 31, 0, -1, 0, 0, 0, 0, 4, 32 + 4*30);
      `CHECK(results.size() == n0, $sformatf("reset mid-frame: %0d result pulses", results.size() - n0))
      $display("  %-56s -> %-4s %s", "R reset in the middle of the payload", "none", (errors == e0) ? "ok" : "FAIL");
    end
    expect_result("R next frame after the reset", make_frame(OWN, PEER, ET, rand_bytes(100)), R_OK);

    // ------------------------------------------------------------ M mixed random
    begin
      automatic int e0 = errors, cnt [7];
      for (int n = 0; n < 300; n++) begin
        automatic int   kind = $urandom_range(0, 7), len = $urandom_range(46, BUF);
        res_e exp;
        p = rand_bytes(len);
        case (kind)
          0, 1, 2: begin f = make_frame(OWN, PEER, ET, p); exp = R_OK; end
          3: begin f = make_frame(OWN, PEER, ET, p, 1, 1);  exp = R_CRC; end
          4: begin f = make_frame(OWN, PEER ^ 48'h1, ET, p); exp = R_FILT; end
          5: begin f = make_frame(OWN, PEER, ET, rand_bytes($urandom_range(BUF + 1, BUF + 40))); exp = R_LEN; end
          6: begin f = make_frame(OWN, PEER, ET, rand_bytes($urandom_range(0, 45)), 0); exp = R_LEN; end
          default: begin f = make_frame(OWN, PEER, ET, p); exp = R_ERR; end
        endcase
        if (exp == R_ERR) expect_result("M", f, exp, $urandom_range(1, 31), 0, 32 + 4*$urandom_range(0, 59), 0, 0, 0, 0, 1, 1);
        else              expect_result("M", f, exp, $urandom_range(1, 31), $urandom_range(0, 2), -1, 0, 0, 0, 0, 1, 1);
        cnt[exp]++;
      end
      $display("  %-56s    %s", $sformatf("M 300 mixed frames, 1 idle clock apart (OK %0d CRC %0d FILT %0d LEN %0d ERR %0d)",
               cnt[R_OK], cnt[R_CRC], cnt[R_FILT], cnt[R_LEN], cnt[R_ERR]), (errors == e0) ? "     ok" : "     FAIL");
    end

    // ------------------------------------------------------------ summary
    if (errors == 0) $display("*** PASS tb_ethernet_rx (BUF=%0d): %0d frames, %0d checks ***", BUF, n_cases, checks);
    else             $display("*** FAIL tb_ethernet_rx (BUF=%0d): %0d of %0d checks failed ***", BUF, errors, checks);
    $finish;
  end
endmodule
