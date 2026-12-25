// =============================================================================
// tb_eth_top.sv  --  System test of the whole Ethernet port (croc_eth)
// -----------------------------------------------------------------------------
// THE DUT
//   croc_eth = the complete port exactly as it sits in Croc's user domain:
//   OBI subordinate (CPU side) + RMII pins (PHY side) + irq_o. Inside:
//   eth_regs, eth_buf, ethernet_tx, ethernet_rx, rmii, crc32_d8.
//
// HOW THE TEST IS BUILT
//   The DUT is used ONLY through its pins and its bus, like on the chip:
//   * "CPU"  : an OBI master task (rd32 / wr32) using the same struct types
//              as Croc, so the wrapper is tested too
//   * "PHY"  : drives RXD / CRS_DV / RX_ER (with the RMII end-of-frame
//              toggling) and records TXD / TX_EN
//   * firmware-like steps: configure, fill TX buffer, GO, poll STATUS,
//     read RX_LEN and the RX buffer, POP, read counters / IRQ_STATUS
//   Expected results come from tb_eth_pkg (independent CRC) and from what
//   each test case intends (e.g. "wrong SA -> FILT counter +1").
//
// RULES CHECKED ON EVERY CLOCK
//   * every bus request gets exactly one response, one clock later
//   * the RX side never writes its buffer while the CPU owns it (RX_VALID)
//   * TXD = 00 whenever TX_EN = 0
//
// TESTS (BUF = buffer size, 256 on the chip)
//   S0  by eye: one frame out (pins decoded and printed), one frame in
//       (RX buffer read over the bus and printed)
//   S1  registers and buffer window through the wrapper
//   S2  RX through the pins: one case of every outcome, each checked by the
//       counters, STATUS, IRQ, and the payload read back over the bus
//   S3  TX through the pins: lengths 0..BUF (+ clamp), TX_DONE, TX_OK_CNT,
//       48-clock gap back to back
//   S4  TX ownership: GO and TX buffer writes while TX_BUSY are ignored
//   S5  loopback (TXD->RXD, TX_EN->CRS_DV): our RX accepts every frame our TX
//       sends, payload identical (incl. zero padding)
//   S6  full duplex: a frame in and a frame out at the same time
//   S7  200 random received frames of every kind with firmware handling,
//       interleaved with transmits
//   S8  the exact register sequence of sw/ethloop/ethloop.c, in loopback:
//       must end with the value main() returns on success (1)
// =============================================================================
`timescale 1ns/1ps

module tb_eth_top #(parameter int BUF = 256);
  import tb_eth_pkg::*;

  // ---------------------------------------------------------------- OBI types (same shape as Croc's)
  typedef struct packed {
    logic [31:0] addr; logic we; logic [3:0] be; logic [31:0] wdata;
    logic [0:0] aid; logic a_optional;
  } obi_a_t;
  typedef struct packed { obi_a_t a; logic req; } obi_req_t;
  typedef struct packed {
    logic [31:0] rdata; logic [0:0] rid; logic err; logic r_optional;
  } obi_r_t;
  typedef struct packed { obi_r_t r; logic gnt; logic rvalid; } obi_rsp_t;

  // ---------------------------------------------------------------- addresses (base as in user_pkg)
  localparam logic [31:0] BASE = 32'h2000_2000;
  localparam logic [31:0] CTRL = BASE+'h000, STATUS = BASE+'h004, IRQ_STATUS = BASE+'h008,
    IRQ_EN = BASE+'h00C, OWN_LO = BASE+'h010, OWN_HI = BASE+'h014, PEER_LO = BASE+'h018,
    PEER_HI = BASE+'h01C, TX_LEN = BASE+'h02C, TX_CMD = BASE+'h030, RX_LEN = BASE+'h034,
    RX_CMD = BASE+'h038, ETYPE = BASE+'h03C, CNT0 = BASE+'h040, ID = BASE+'h058,
    CNT_TX = BASE+'h05C, CNT_TXE = BASE+'h060, TX_BUF = BASE+'h400, RX_BUF = BASE+'h600;

  // counter index = outcome
  localparam int OK = 0, CRC = 1, FILT = 2, OVF = 3, LEN = 4, ERR = 5, NONE = 6;
  string names [7] = '{"OK", "CRC", "FILT", "OVF", "LEN", "ERR", "NONE"};

  localparam logic [47:0] OWN_MAC  = 48'h02_00_00_00_05_74;
  localparam logic [47:0] PEER_MAC = 48'h02_00_00_00_00_01;
  localparam logic [15:0] ET       = 16'h88B5;

  // ---------------------------------------------------------------- clock/reset
  logic clk = 0, rst_n = 0;
  always #10 clk = ~clk;                     // 20 ns period = 50 MHz (RMII REF_CLK)

  // ---------------------------------------------------------------- RMII pins
  logic [1:0] phy_rxd = '0;                  // what the test's PHY drives
  logic       phy_crs_dv = 0, phy_rx_er = 0;
  logic [1:0] txd;                           // what the DUT drives
  logic       tx_en;
  bit         loopback = 0;                  // 1 = TX pins wired to RX pins
  logic [1:0] rxd;
  logic       crs_dv, rx_er;
  assign rxd    = loopback ? txd   : phy_rxd;
  assign crs_dv = loopback ? tx_en : phy_crs_dv;
  assign rx_er  = loopback ? 1'b0  : phy_rx_er;

  // ---------------------------------------------------------------- bus
  logic        irq;
  obi_req_t    sreq;
  obi_rsp_t    srsp;
  logic        m_req = 0, m_we = 0;
  logic [31:0] m_addr = '0, m_wdata = '0;
  logic [3:0]  m_be = '0;
  assign sreq.req  = m_req;  assign sreq.a.addr  = m_addr; assign sreq.a.we = m_we;
  assign sreq.a.be = m_be;   assign sreq.a.wdata = m_wdata;
  assign sreq.a.aid = 1'b0;  assign sreq.a.a_optional = 1'b0;

  // ---------------------------------------------------------------- DUT
  croc_eth #(.obi_req_t(obi_req_t), .obi_rsp_t(obi_rsp_t), .BufBytes(BUF)) dut (
    .clk_i(clk), .rst_ni(rst_n),
    .obi_req_i(sreq), .obi_rsp_o(srsp),
    .rmii_rxd_i(rxd), .rmii_crs_dv_i(crs_dv), .rmii_rx_er_i(rx_er),
    .rmii_txd_o(txd), .rmii_tx_en_o(tx_en), .irq_o(irq)
  );

  // ---------------------------------------------------------------- bookkeeping
  int errors = 0, checks = 0;
  `define CHECK(c, m) begin checks++; if (!(c)) begin errors++; if (errors < 40) $display("    ERROR @%0t: %s", $time, m); end end

  // ================================================================ CPU (OBI master)
  semaphore bus = new(1);                    // one access at a time (S6 runs two threads)

  task automatic obi(input logic [31:0] a, input logic we, input logic [31:0] wd,
                     input logic [3:0] be, output logic [31:0] rd);
    bus.get();
    @(negedge clk);
    m_req = 1; m_addr = a; m_we = we; m_be = be; m_wdata = wd;   // request
    @(posedge clk); #1;
    `CHECK(srsp.gnt, "no gnt")                                   // accepted at once
    @(negedge clk);
    m_req = 0;
    `CHECK(srsp.rvalid, "no rvalid one clock after the request") // response
    rd = srsp.r.rdata;
    bus.put();
  endtask
  task automatic wr32(input logic [31:0] a, input logic [31:0] d);
    logic [31:0] x; obi(a, 1'b1, d, 4'hF, x);
  endtask
  task automatic rd32(input logic [31:0] a, output logic [31:0] d);
    obi(a, 1'b0, '0, 4'hF, d);
  endtask
  task automatic wait_status(input int b, input bit val, input string tag);
    automatic logic [31:0] v;
    automatic int n = 0;
    do begin rd32(STATUS, v); n++; end while (v[b] != val && n < 20000);
    `CHECK(v[b] == val, $sformatf("%s: timed out waiting for STATUS[%0d] = %0d", tag, b, val))
  endtask

  // ================================================================ PHY: receive side
  // put(): one dibit on the RX pins for one clock
  task automatic put(input logic [1:0] d, input logic cv, input logic er);
    @(negedge clk); phy_rxd = d; phy_crs_dv = cv; phy_rx_er = er;
  endtask
  // send(): preamble + SFD + frame bytes, the last `tog` nibbles with the
  // RMII CRS_DV drain toggle, RX_ER on dibit er_at of the frame, then a gap
  task automatic send(input bytes_t f, input int tog = 0, input int er_at = -1, input int ifg = 48);
    automatic int n = 4 * f.size();
    for (int i = 0; i < 31; i++) put(2'b01, 1, 0);               // 7 x 0x55 + 3 dibits of 0xD5
    put(2'b11, 1, 0);                                            // last dibit of the SFD
    for (int b = 0; b < f.size(); b++)
      for (int k = 0; k < 4; k++) begin
        automatic int d = 4*b + k;
        put(f[b][2*k +: 2], (d >= n - 2*tog) ? (k % 2 == 1) : 1'b1, d == er_at);
      end
    for (int i = 0; i < ifg; i++) put(2'b00, 0, 0);
  endtask

  // ================================================================ PHY: transmit side recorder
  bytes_t tx_frames [$];
  int     tx_gap [$];
  bytes_t cur;
  logic [7:0] sh;
  int     ndib = 0, idle = 1000;
  logic   en_d = 0;
  always @(posedge clk) begin
    if (rst_n) `CHECK(tx_en || txd == 2'b00, "TXD not 00 while TX_EN = 0")
    if (tx_en) begin
      if (!en_d) tx_gap.push_back(idle);
      sh = {txd, sh[7:2]};
      if (++ndib % 4 == 0) cur.push_back(sh);
    end else begin
      if (en_d) begin tx_frames.push_back(cur); cur = {}; ndib = 0; idle = 0; end
      idle++;
    end
    en_d = tx_en;
  end

  // ================================================================ CONTINUOUS CHECKS
  logic req_d = 0;
  always @(posedge clk) begin
    if (rst_n) begin
      `CHECK(srsp.rvalid === req_d, "bus: rvalid is not exactly one clock after a request")
      `CHECK(!(dut.i_top.rx_valid && dut.i_top.rx_wr), "RX wrote its buffer while the CPU owns it")
    end
    req_d <= sreq.req && srsp.gnt;
  end

  // ================================================================ FIRMWARE-LIKE HELPERS
  task automatic load_tx(input bytes_t p);            // memcpy into the TX buffer (word writes)
    logic [31:0] w;
    for (int i = 0; i < p.size(); i += 4) begin
      w = '0;
      for (int l = 0; l < 4; l++) if (i + l < p.size()) w[8*l +: 8] = p[i+l];
      wr32(TX_BUF + i, w);
    end
  endtask
  task automatic read_rx(input int n, output bytes_t p);   // copy n bytes out of the RX buffer
    logic [31:0] v;
    p = {};
    for (int i = 0; i < n; i += 4) begin
      rd32(RX_BUF + i, v);
      for (int l = 0; l < 4; l++) if (i + l < n) p.push_back(v[8*l +: 8]);
    end
  endtask
  task automatic counters(output int c [6]);
    logic [31:0] v;
    for (int i = 0; i < 6; i++) begin rd32(CNT0 + 4*i, v); c[i] = int'(v); end
  endtask
  function automatic bytes_t exp_wire(input bytes_t p);   // expected TX pins for payload p
    bytes_t f, body;
    f = '{8'h55, 8'h55, 8'h55, 8'h55, 8'h55, 8'h55, 8'h55, 8'hD5};
    body = make_frame(PEER_MAC, OWN_MAC, ET, p);
    foreach (body[i]) f.push_back(body[i]);
    return f;
  endfunction
  function automatic bytes_t padded(input bytes_t p); // payload as the receiver stores it
    automatic bytes_t q = p;
    while (q.size() < 46) q.push_back(8'h00);
    return q;
  endfunction

  // Transmit p (TX_LEN = len_reg) and check the pins, TX_DONE and STATUS
  task automatic tx_check(input bytes_t p, input int len_reg, input string tag, input bit quiet = 0);
    automatic int n0 = tx_frames.size(), e0 = errors;
    logic [31:0] v;
    load_tx(p);
    wr32(TX_LEN, len_reg);
    wr32(TX_CMD, 1);                                  // GO
    rd32(STATUS, v); `CHECK(v[0] == 1, $sformatf("%s: TX_BUSY not set after GO", tag))
    wait_status(0, 0, tag);
    `CHECK(tx_frames.size() == n0 + 1, $sformatf("%s: %0d frames on the pins", tag, tx_frames.size() - n0))
    if (tx_frames.size() == n0 + 1) `CHECK(tx_frames[n0] == exp_wire(p), $sformatf("%s: frame on the pins is wrong", tag))
    rd32(IRQ_STATUS, v); `CHECK(v[0] == 1 && v[3] == 0, $sformatf("%s: IRQ_STATUS %b", tag, v[3:0]))
    wr32(IRQ_STATUS, 32'h9);                          // clear TX_DONE / TX_ERR
    if (!quiet) $display("  %-52s %s", tag, (errors == e0) ? "ok" : "FAIL");
  endtask

  // Receive frame f and check the outcome like firmware would
  //   exp     expected outcome (counter that must move by 1, or NONE)
  //   p       payload expected in the buffer (for OK)
  //   hold    1 = do not POP afterwards (to provoke an overflow next)
  task automatic rx_check(input string tag, input bytes_t f, input int exp, input bytes_t p,
                          input int tog = 0, input int er_at = -1, input bit hold = 0, input bit quiet = 0);
    automatic int c0 [6], c1 [6], moved = -1, e0 = errors;
    logic [31:0] v;
    bytes_t got;
    counters(c0);
    send(f, tog, er_at);
    repeat (5) @(posedge clk);
    counters(c1);
    for (int i = 0; i < 6; i++)                       // which counter moved?
      if (c1[i] != c0[i]) moved = (moved == -1 && c1[i] == c0[i] + 1) ? i : -2;
    `CHECK((exp == NONE) ? (moved == -1) : (moved == exp),
           $sformatf("%s: expected %s, counters say %s", tag, names[exp], (moved >= 0) ? names[moved] : (moved == -1) ? "none" : "several"))
    if (exp == OK) begin
      rd32(STATUS, v);     `CHECK(v[1] == 1, $sformatf("%s: RX_VALID not set", tag))
      rd32(IRQ_STATUS, v); `CHECK(v[1] == 1, $sformatf("%s: RX_DONE not set", tag))
      rd32(RX_LEN, v);     `CHECK(v == p.size(), $sformatf("%s: RX_LEN %0d, expected %0d", tag, v, p.size()))
      read_rx(p.size(), got);
      `CHECK(got == p, $sformatf("%s: payload read over the bus differs", tag))
      wr32(IRQ_STATUS, 32'h2);
      if (!hold) begin wr32(RX_CMD, 1); rd32(STATUS, v); `CHECK(v[1] == 0, $sformatf("%s: POP did not clear RX_VALID", tag)) end
    end
    if (!quiet) $display("  %-52s -> %-4s %s", tag, (moved >= 0) ? names[moved] : "none", (errors == e0) ? "ok" : "FAIL");
  endtask

  // ================================================================ TESTS
  initial begin
    logic [31:0] v;
    bytes_t p, f, got;
    int e0;
    if ($test$plusargs("vcd")) begin $dumpfile("tb_eth_top.vcd"); $dumpvars(0, tb_eth_top); end
    repeat (5) @(posedge clk);
    rst_n = 1;
    repeat (3) @(posedge clk);
    $display("BUF = %0d bytes", BUF);

    // ---- firmware init (what eth_init() in eth.h does)
    wr32(OWN_HI, 32'h0200); wr32(OWN_LO, 32'h0000_0574);
    wr32(PEER_HI, 32'h0200); wr32(PEER_LO, 32'h0000_0001);
    wr32(IRQ_EN, 32'hF);
    wr32(CTRL, 32'h102);                              // RX_EN + clear counters

    // ------------------------------------------------------------ S0 by eye
    $display("S0 by eye: transmit payload 00 01 .. 09 (10 B)");
    tx_check(count_bytes(10), 10, "S0 transmit 10 B", 1);
    hexdump("bytes seen on TXD (preamble, DA, SA, type, payload, pad, FCS)", tx_frames[$]);
    $display("S0 by eye: receive payload a0 a1 .. b3 (20 B), read back over the bus");
    p = {}; for (int i = 0; i < 20; i++) p.push_back(8'hA0 + i);
    rx_check("S0 receive 20 B", make_frame(OWN_MAC, PEER_MAC, ET, p), OK, padded(p), 0, -1, 1, 1);
    read_rx(46, got);
    hexdump("RX buffer (20 B payload + 26 B pad)", got);
    rd32(RX_LEN, v); $display("    RX_LEN = %0d (expect 46: the sender padded 20 -> 46)", v);
    wr32(RX_CMD, 1);

    // ------------------------------------------------------------ S1 registers
    e0 = errors;
    rd32(ID, v);     `CHECK(v == 32'hE574_0001, "ID")
    rd32(ETYPE, v);  `CHECK(v == 32'h88B5, "ETHERTYPE reset value")
    rd32(OWN_LO, v); `CHECK(v == 32'h574, "OWN_MAC_LO read back")
    for (int w = 0; w < BUF / 4; w++) wr32(TX_BUF + 4*w, 32'hA500_0000 + w);
    for (int w = 0; w < BUF / 4; w++) begin rd32(TX_BUF + 4*w, v); `CHECK(v == 32'hA500_0000 + w, $sformatf("TX buffer word %0d", w)) end
    begin logic [31:0] x; obi(TX_BUF + 8, 1'b1, 32'h00EE_0000, 4'b0100, x); end   // one byte (sb)
    rd32(TX_BUF + 8, v); `CHECK(v == 32'hA5EE_0002, "byte write into the TX buffer")
    rd32(TX_BUF + BUF, v); `CHECK(v == 0, "TX buffer beyond BUF must read 0")
    wr32(RX_BUF, 32'hDEAD_BEEF);
    rd32(RX_BUF, v);       `CHECK(v == 0, "RX buffer must read 0 while RX_VALID = 0")
    $display("  %-52s %s", "S1 registers + buffer window through the wrapper", (errors == e0) ? "ok" : "FAIL");

    // ------------------------------------------------------------ S2 RX outcomes
    p = rand_bytes(60);
    rx_check("S2 good, 60 B",                    make_frame(OWN_MAC, PEER_MAC, ET, p), OK, p);
    p = rand_bytes(BUF);
    rx_check($sformatf("S2 good, %0d B (full buffer), CRS_DV toggles", BUF), make_frame(OWN_MAC, PEER_MAC, ET, p), OK, p, 3);
    p = rand_bytes(5);
    rx_check("S2 good, 5 B (padded by sender)",  make_frame(OWN_MAC, PEER_MAC, ET, p), OK, padded(p));
    rx_check("S2 bad FCS",                       make_frame(OWN_MAC, PEER_MAC, ET, rand_bytes(80), 1, 1), CRC, p);
    rx_check("S2 wrong destination",             make_frame(OWN_MAC ^ 1, PEER_MAC, ET, rand_bytes(80)), FILT, p);
    rx_check("S2 wrong source",                  make_frame(OWN_MAC, PEER_MAC ^ 1, ET, rand_bytes(80)), FILT, p);
    rx_check("S2 IPv4 EtherType",                make_frame(OWN_MAC, PEER_MAC, 16'h0800, rand_bytes(80)), FILT, p);
    rx_check("S2 runt (63 B)",                   make_frame(OWN_MAC, PEER_MAC, ET, rand_bytes(45), 0), LEN, p);
    rx_check($sformatf("S2 too long (%0d B payload)", BUF + 1), make_frame(OWN_MAC, PEER_MAC, ET, rand_bytes(BUF + 1)), LEN, p);
    rx_check("S2 RX_ER pin in the payload",      make_frame(OWN_MAC, PEER_MAC, ET, rand_bytes(80)), ERR, p, 0, 4*40);
    wr32(CTRL, 32'h0);                                // RX off
    rx_check("S2 RX disabled",                   make_frame(OWN_MAC, PEER_MAC, ET, rand_bytes(80)), NONE, p);
    wr32(CTRL, 32'h2);
    // overflow: hold one frame, send another, the held one must survive
    e0 = errors;
    p = rand_bytes(70);
    rx_check("S2 hold this frame (no POP)",      make_frame(OWN_MAC, PEER_MAC, ET, p), OK, p, 0, -1, 1);
    rx_check("S2 next frame while held -> OVF",  make_frame(OWN_MAC, PEER_MAC, ET, rand_bytes(90)), OVF, p);
    rd32(IRQ_STATUS, v); `CHECK(v[2] == 1, "RX_OVF irq bit not set")
    rd32(RX_LEN, v);     `CHECK(v == 70, "held frame's RX_LEN changed")
    read_rx(70, got);    `CHECK(got == p, "held frame's payload changed")
    wr32(IRQ_STATUS, 32'h4); wr32(RX_CMD, 1);
    $display("  %-52s %s", "S2 held frame survives the overflow", (errors == e0) ? "ok" : "FAIL");

    // ------------------------------------------------------------ S3 TX
    begin
      automatic int lens [9] = '{0, 1, 4, 45, 46, 47, 100, BUF - 1, BUF};
      int n_ok;
      wr32(CTRL, 32'h102);                            // clear counters
      foreach (lens[k]) tx_check(rand_bytes(lens[k]), lens[k], $sformatf("S3 TX payload %0d B", lens[k]));
      p = rand_bytes(BUF);
      tx_check(p, BUF + 50, $sformatf("S3 TX_LEN %0d -> clamped to %0d", BUF + 50, BUF));
      rd32(CNT_TX, v); `CHECK(v == 10, $sformatf("TX_OK_CNT = %0d, expected 10", v))
    end
    e0 = errors;
    begin
      automatic int g0 = tx_gap.size();
      load_tx(rand_bytes(46));
      for (int k = 0; k < 3; k++) begin wr32(TX_LEN, 46); wr32(TX_CMD, 1); wait_status(0, 0, "back-to-back"); end
      for (int k = g0 + 1; k < tx_gap.size(); k++) `CHECK(tx_gap[k] >= 48, $sformatf("gap of %0d clocks", tx_gap[k]))
    end
    $display("  %-52s %s", "S3 back-to-back frames keep the 48-clock gap", (errors == e0) ? "ok" : "FAIL");

    // ------------------------------------------------------------ S4 TX ownership
    e0 = errors;
    begin
      automatic int n0 = tx_frames.size();
      p = rand_bytes(200 < BUF ? 200 : BUF); load_tx(p);
      wr32(TX_LEN, p.size()); wr32(TX_CMD, 1);
      wr32(TX_LEN, 50); wr32(TX_CMD, 1);              // GO while busy: ignored
      wr32(TX_BUF, 32'hFFFF_FFFF);                    // write while busy: ignored
      rd32(TX_BUF, v); `CHECK(v == 0, "TX buffer must read 0 while TX_BUSY")
      wait_status(0, 0, "S4");
      repeat (100) @(posedge clk);
      `CHECK(tx_frames.size() == n0 + 1, "GO while busy started a second frame")
      `CHECK(tx_frames[n0] == exp_wire(p), "write while busy changed the frame")
      rd32(TX_BUF, v); `CHECK(v == {p[3], p[2], p[1], p[0]}, "TX buffer changed by a write while busy")
      wr32(IRQ_STATUS, 32'hF);
    end
    $display("  %-52s %s", "S4 GO / TX buffer writes ignored while TX_BUSY", (errors == e0) ? "ok" : "FAIL");

    // ------------------------------------------------------------ S5 loopback
    e0 = errors;
    wr32(OWN_LO, 32'h0000_0001);                      // own = peer, so we accept our own frames
    wr32(CTRL, 32'h102);
    loopback = 1;
    begin
      automatic int lens [7] = '{0, 1, 45, 46, 47, 100, BUF};
      foreach (lens[k]) begin
        p = rand_bytes(lens[k]);
        load_tx(p);
        wr32(TX_LEN, lens[k]); wr32(TX_CMD, 1);
        wait_status(1, 1, "loopback");
        rd32(RX_LEN, v); `CHECK(v == padded(p).size(), $sformatf("loopback %0d B: RX_LEN %0d", lens[k], v))
        read_rx(padded(p).size(), got);
        `CHECK(got == padded(p), $sformatf("loopback %0d B: payload differs", lens[k]))
        wr32(RX_CMD, 1);
        wait_status(0, 0, "loopback TX done");
      end
      rd32(CNT0, v); `CHECK(v == 7, $sformatf("loopback: RX_OK_CNT = %0d, expected 7", v))
    end
    loopback = 0;
    wr32(OWN_LO, 32'h0000_0574);
    wr32(IRQ_STATUS, 32'hF);
    $display("  %-52s %s", "S5 loopback: 7 lengths sent and received intact", (errors == e0) ? "ok" : "FAIL");

    // ------------------------------------------------------------ S6 full duplex
    e0 = errors;
    for (int r = 0; r < 3; r++) begin
      bytes_t rxp;
      automatic int n0 = tx_frames.size();
      p = rand_bytes(BUF); load_tx(p);
      rxp = rand_bytes(BUF);
      wr32(TX_LEN, BUF);
      fork
        wr32(TX_CMD, 1);                              // start sending...
        send(make_frame(OWN_MAC, PEER_MAC, ET, rxp)); // ...while a frame comes in
      join
      wait_status(0, 0, "duplex TX");
      `CHECK(tx_frames.size() == n0 + 1 && tx_frames[n0] == exp_wire(p), $sformatf("duplex %0d: TX frame wrong", r))
      wait_status(1, 1, "duplex RX");
      read_rx(BUF, got); `CHECK(got == rxp, $sformatf("duplex %0d: RX payload wrong", r))
      wr32(RX_CMD, 1);
    end
    wr32(IRQ_STATUS, 32'hF);
    $display("  %-52s %s", "S6 full duplex: frame in + frame out together, x3", (errors == e0) ? "ok" : "FAIL");

    // ------------------------------------------------------------ S7 random traffic
    e0 = errors;
    begin
      int cnt [7];
      for (int n = 0; n < 200; n++) begin
        automatic int k = $urandom_range(0, 9), len = $urandom_range(46, BUF), exp;
        p = rand_bytes(len);
        case (k)
          0, 1, 2, 3: begin f = make_frame(OWN_MAC, PEER_MAC, ET, p); exp = OK; end
          4: begin f = make_frame(OWN_MAC, PEER_MAC, ET, p, 1, 1);     exp = CRC; end
          5: begin f = make_frame(OWN_MAC, PEER_MAC ^ 48'h100, ET, p); exp = FILT; end
          6: begin f = make_frame(OWN_MAC, PEER_MAC, ET, rand_bytes($urandom_range(0, 45)), 0); exp = LEN; end
          7: begin f = make_frame(OWN_MAC, PEER_MAC, ET, rand_bytes(BUF + $urandom_range(1, 30))); exp = LEN; end
          8: begin f = make_frame(OWN_MAC, PEER_MAC, ET, p);            exp = ERR; end
          default: begin                                               // a transmit in between
            tx_check(p, len, "S7 tx", 1); exp = -1;
          end
        endcase
        if (exp >= 0) begin
          rx_check("S7", f, exp, p, $urandom_range(0, 3), (exp == ERR) ? 4*$urandom_range(0, 59) : -1, 0, 1);
          cnt[exp]++;
        end
      end
      $display("  %-52s %s", $sformatf("S7 200 random: OK %0d CRC %0d FILT %0d LEN %0d ERR %0d + TX",
               cnt[OK], cnt[CRC], cnt[FILT], cnt[LEN], cnt[ERR]), (errors == e0) ? "ok" : "FAIL");
    end

    // ------------------------------------------------------------ S8 ethloop replay
    // The exact register sequence of sw/ethloop/ethloop.c, in loopback like
    // tb_chip.sv wires it. Computes the value main() would return (1 = pass).
    begin
      automatic int code = 1;
      loopback = 1;
      rd32(ID, v); if (v != 32'hE574_0001) code = 2;                       // ETH_ID check
      if (code == 1) begin
        wr32(OWN_HI, 32'h0200); wr32(OWN_LO, 32'h0574);                    // eth_init(...)
        wr32(PEER_HI, 32'h0200); wr32(PEER_LO, 32'h0574);
        wr32(CTRL, 32'h102);                                               // RX_EN | CNT_CLR
        for (int i = 0; i < 16; i++) wr32(TX_BUF + 4*i, 32'hA500_0000 | (i << 8) | i);
        wr32(TX_LEN, 64); wr32(TX_CMD, 1);                                 // eth_tx_go(64)
        begin
          automatic int t = 0;
          do begin rd32(STATUS, v); t++; end while (!v[1] && t < 200000);  // eth_rx_ready()
          if (!v[1]) code = 3;
        end
      end
      if (code == 1) begin rd32(RX_LEN, v); if (v != 64) code = 4; end
      if (code == 1)
        for (int i = 0; i < 16; i++) begin
          rd32(RX_BUF + 4*i, v);
          if (v != (32'hA500_0000 | (i << 8) | i)) code = 5;
        end
      if (code == 1) begin
        logic [31:0] ok_cnt, tx_cnt;
        automatic int t = 0;
        wr32(RX_CMD, 1);                                                   // eth_rx_pop()
        do begin rd32(STATUS, v); t++; end while (v[0] && t < 200000);     // while (eth_tx_busy())
        if (v[0]) code = 7;
        rd32(CNT0, ok_cnt); rd32(CNT_TX, tx_cnt);
        if (code == 1 && (ok_cnt != 1 || tx_cnt != 1)) code = 6;
      end
      loopback = 0;
      `CHECK(code == 1, $sformatf("ethloop replay would return %0d", code))
      $display("  %-52s %s", $sformatf("S8 ethloop.c replayed in loopback: returns %0d", code), (code == 1) ? "ok" : "FAIL");
    end

    // ------------------------------------------------------------ summary
    if (errors == 0) $display("*** PASS tb_eth_top (BUF=%0d): %0d TX frames, %0d checks ***", BUF, tx_frames.size(), checks);
    else             $display("*** FAIL tb_eth_top (BUF=%0d): %0d of %0d checks failed ***", BUF, errors, checks);
    $finish;
  end

  initial begin #2s $display("*** FAIL tb_eth_top: simulation timeout ***"); $finish; end
endmodule
