// =============================================================================
// tb_eth.sv  --  System testbench for the Croc Ethernet port (own TX/RX buffers)
// -----------------------------------------------------------------------------
// The DUT is used only through its pins and its bus, like on the real chip:
//   * an RMII "PHY" drives RXD/CRS_DV/RX_ER and records TXD/TX_EN
//   * an OBI master (the "CPU") reads/writes registers AND buffers at
//     0x2000_1000 (+0x400 TX buffer, +0x600 RX buffer)
//
// Part 1  Registers + buffer window (readback, byte writes, ownership)
// Part 2  RX: 427 frames from gen_vectors.py vs a Python reference model;
//         exactly the right counter moves; every byte of every accepted
//         frame is read back through the RX buffer window
// Part 3  TX: payload 0..512 B; every frame on the pins decoded and checked
//         (preamble, header, payload, padding, FCS from an independent CRC),
//         TX_DONE irq, TX_OK counter, >= 48-clock gap back to back
// Part 4  TX ownership: GO and TX_BUF writes while TX_BUSY are ignored
// Part 5  Loopback TX -> RX: our RX accepts every frame our TX makes
// Part 6  Full duplex: TX and RX at the same time
//
// Checked on every clock: RX never writes its buffer while the CPU owns it;
// every bus request gets exactly one response.
// =============================================================================
`timescale 1ns/1ps

module tb_eth;
  import tb_eth_pkg::*;

  // ------------------------------------------------ OBI types (as in Croc)
  typedef struct packed {
    logic [31:0] addr; logic we; logic [3:0] be; logic [31:0] wdata;
    logic [0:0] aid; logic a_optional;
  } obi_a_t;
  typedef struct packed { obi_a_t a; logic req; } obi_req_t;
  typedef struct packed {
    logic [31:0] rdata; logic [0:0] rid; logic err; logic r_optional;
  } obi_r_t;
  typedef struct packed { obi_r_t r; logic gnt; logic rvalid; } obi_rsp_t;

  // ------------------------------------------------ addresses
  localparam logic [31:0] BASE = 32'h2000_1000;
  localparam logic [31:0] CTRL = BASE+'h000, STATUS = BASE+'h004, IRQ_STATUS = BASE+'h008,
    IRQ_EN = BASE+'h00C, OWN_LO = BASE+'h010, OWN_HI = BASE+'h014, PEER_LO = BASE+'h018,
    PEER_HI = BASE+'h01C, TX_LEN = BASE+'h02C, TX_CMD = BASE+'h030, RX_LEN = BASE+'h034,
    RX_CMD = BASE+'h038, ETYPE = BASE+'h03C, CNT0 = BASE+'h040, ID = BASE+'h058,
    CNT_TX = BASE+'h05C, CNT_TXE = BASE+'h060, TX_BUF = BASE+'h400, RX_BUF = BASE+'h600;

  localparam int OK = 0, CRC = 1, FILT = 2, OVF = 3, LEN = 4, ERR = 5, NONE = 6;
  localparam int F_TOGGLE = 1, F_HOLD = 2, F_RXOFF = 4, F_EXTRA = 8, F_POPMID = 16;
  string names [7] = '{"OK", "CRC", "FILT", "OVF", "LEN", "ERR", "NONE"};

  localparam logic [47:0] OWN_MAC  = 48'h02_00_00_00_05_74;
  localparam logic [47:0] PEER_MAC = 48'h02_00_00_00_00_01;

  // ------------------------------------------------ clock / reset
  logic clk = 0, rst_n = 0;
  always #10 clk = ~clk;                 // 50 MHz

  // ------------------------------------------------ RMII pins
  logic [1:0] phy_rxd = '0;
  logic       phy_crs_dv = 0, phy_rx_er = 0;
  logic [1:0] txd;
  logic       tx_en;
  bit         loopback = 0;
  logic [1:0] rxd;
  logic       crs_dv, rx_er;
  assign rxd    = loopback ? txd   : phy_rxd;
  assign crs_dv = loopback ? tx_en : phy_crs_dv;
  assign rx_er  = loopback ? 1'b0  : phy_rx_er;

  // ------------------------------------------------ register bus (CPU -> port)
  logic irq;
  obi_req_t sreq;
  obi_rsp_t srsp;
  logic        m_req = 0, m_we = 0;
  logic [31:0] m_addr = '0, m_wdata = '0;
  logic [3:0]  m_be = '0;
  assign sreq.req  = m_req;  assign sreq.a.addr  = m_addr; assign sreq.a.we = m_we;
  assign sreq.a.be = m_be;   assign sreq.a.wdata = m_wdata;
  assign sreq.a.aid = 1'b0;  assign sreq.a.a_optional = 1'b0;

  // ------------------------------------------------ DUT
  croc_eth #(.obi_req_t(obi_req_t), .obi_rsp_t(obi_rsp_t)) dut (
    .clk_i(clk), .rst_ni(rst_n),
    .obi_req_i(sreq), .obi_rsp_o(srsp),
    .rmii_rxd_i(rxd), .rmii_crs_dv_i(crs_dv), .rmii_rx_er_i(rx_er),
    .rmii_txd_o(txd), .rmii_tx_en_o(tx_en), .irq_o(irq)
  );

  int errors = 0;
  `define CHECK(cond, msg) if (!(cond)) begin errors++; $display("  ERROR @%0t: %s", $time, msg); end

  // ================================================================== register master
  semaphore obi_lock = new(1);

  task automatic obi_access(input logic [31:0] a, input logic we, input logic [31:0] wd,
                            input logic [3:0] be, output logic [31:0] rd);
    obi_lock.get();
    @(negedge clk);
    m_req = 1; m_addr = a; m_we = we; m_be = be; m_wdata = wd;
    @(posedge clk); #1;
    if (!srsp.gnt) $fatal(1, "no gnt");
    @(negedge clk);
    m_req = 0;
    if (!srsp.rvalid) $fatal(1, "no rvalid");
    rd = srsp.r.rdata;
    obi_lock.put();
  endtask

  task automatic wr32(input logic [31:0] a, input logic [31:0] d);
    logic [31:0] dummy; obi_access(a, 1'b1, d, 4'hF, dummy);
  endtask
  task automatic rd32(input logic [31:0] a, output logic [31:0] d);
    obi_access(a, 1'b0, '0, 4'hF, d);
  endtask

  task automatic wait_status(input int b, input bit val, input string tag);
    logic [31:0] v;
    int n = 0;
    do begin rd32(STATUS, v); n++; end while (v[b] != val && n < 10000);
    `CHECK(v[b] == val, $sformatf("%s: timed out waiting for STATUS[%0d]=%0d", tag, b, val))
  endtask

  // ================================================================== RX PHY driver
  logic [7:0]  fbytes [0:1000000];
  logic [31:0] meta   [0:40000];
  int          n_frames;

  task automatic put(input logic [1:0] d, input logic cv, input logic er);
    @(negedge clk); phy_rxd = d; phy_crs_dv = cv; phy_rx_er = er;
  endtask

  task automatic send_frame(input int off, input int len, input int pre, input int lead,
                            input int flags, input logic [31:0] er_byte, input int ifg);
    int tog_start, d;
    tog_start = (flags & F_TOGGLE) ? 4*len - 8 : 4*len;
    for (int i = 0; i < lead; i++) put(2'b00, 1, 0);
    for (int i = 0; i < pre;  i++) put(2'b01, 1, 0);
    put(2'b11, 1, 0);
    for (int b = 0; b < len; b++)
      for (int k = 0; k < 4; k++) begin
        d = 4*b + k;
        put(fbytes[off+b][2*k +: 2], (d >= tog_start) ? (k % 2 == 1) : 1'b1,
            (b == int'(er_byte) && k == 0));
      end
    if (flags & F_EXTRA) put(2'b10, 1, 0);
    for (int i = 0; i < ifg; i++) put(2'b00, 0, 0);
  endtask

  // send a frame given as bytes (DA..FCS)
  task automatic send_bytes(input bytes_t f);
    for (int i = 0; i < 31; i++) put(2'b01, 1, 0);
    put(2'b11, 1, 0);
    foreach (f[i]) for (int k = 0; k < 4; k++) put(f[i][2*k +: 2], 1, 0);
    for (int i = 0; i < 48; i++) put(2'b00, 0, 0);
  endtask

  // ================================================================== TX monitor
  byte unsigned tx_frames [$][$];
  int           tx_gap_before [$];
  byte unsigned cur [$];
  logic [7:0]   sh;
  int           ndib = 0, idle_clks = 1000;
  logic         tx_en_d = 0;

  always @(posedge clk) begin
    if (tx_en) begin
      sh = {txd, sh[7:2]};
      ndib++;
      if (ndib % 4 == 0) cur.push_back(sh);
    end else begin
      if (tx_en_d) begin
        tx_frames.push_back(cur);
        cur = {}; ndib = 0; idle_clks = 0;
      end
      idle_clks++;
    end
    if (tx_en && !tx_en_d) tx_gap_before.push_back(idle_clks);
    tx_en_d <= tx_en;
  end

  // ================================================================== helpers
  task automatic read_counters(output int c [6]);
    logic [31:0] v;
    for (int i = 0; i < 6; i++) begin rd32(CNT0 + 4*i, v); c[i] = int'(v); end
  endtask

  // RX payload is read back through the RX buffer window, like firmware does
  task automatic check_rx_buf(input bytes_t exp, input string tag);
    logic [31:0] v; int bad = 0;
    rd32(RX_LEN, v);
    `CHECK(v == exp.size(), $sformatf("%s: RX_LEN=%0d expected %0d", tag, v, exp.size()))
    for (int i = 0; i < exp.size(); i += 4) begin
      rd32(RX_BUF + i, v);
      for (int l = 0; l < 4; l++) if (i + l < exp.size() && v[8*l +: 8] !== exp[i+l]) bad++;
    end
    `CHECK(bad == 0, $sformatf("%s: %0d payload bytes wrong", tag, bad))
  endtask

  function automatic bytes_t vec_payload(input int off, input int len);
    bytes_t p;
    p = {};
    for (int i = 14; i < len - 4; i++) p.push_back(fbytes[off + i]);
    return p;
  endfunction

  // firmware writing the TX buffer (word writes, like memcpy)
  task automatic load_tx(input bytes_t p);
    logic [31:0] w;
    for (int i = 0; i < p.size(); i += 4) begin
      w = '0;
      for (int l = 0; l < 4; l++) if (i + l < p.size()) w[8*l +: 8] = p[i+l];
      wr32(TX_BUF + i, w);
    end
  endtask

  function automatic bytes_t expected_wire(input bytes_t p);
    bytes_t f, body;
    f = '{8'h55, 8'h55, 8'h55, 8'h55, 8'h55, 8'h55, 8'h55, 8'hD5};
    body = make_frame(PEER_MAC, OWN_MAC, 16'h88B5, p);
    foreach (body[i]) f.push_back(body[i]);
    return f;
  endfunction

  task automatic tx_and_check(input bytes_t p, input int len_reg, input string tag);
    bytes_t exp, got;
    logic [31:0] v;
    int n0, bad;
    exp = expected_wire(p);
    n0 = tx_frames.size();
    load_tx(p);
    wr32(TX_LEN, len_reg);
    wr32(TX_CMD, 1);
    rd32(STATUS, v); `CHECK(v[0] == 1, $sformatf("%s: TX_BUSY not set", tag))
    wait_status(0, 0, tag);
    `CHECK(tx_frames.size() == n0 + 1, $sformatf("%s: expected 1 frame, saw %0d", tag, tx_frames.size() - n0))
    if (tx_frames.size() == n0 + 1) begin
      got = tx_frames[n0];
      bad = 0;
      foreach (exp[i]) if (i >= got.size() || got[i] !== exp[i]) bad++;
      `CHECK(got.size() == exp.size() && bad == 0,
             $sformatf("%s: frame %0d B (expected %0d), %0d bytes differ", tag, got.size(), exp.size(), bad))
    end
    rd32(IRQ_STATUS, v); `CHECK(v[0] == 1 && v[3] == 0, $sformatf("%s: TX_DONE / TX_ERR bits %b", tag, v[3:0]))
    wr32(IRQ_STATUS, 32'h9);
  endtask

  // ================================================================== continuous checks
  always @(posedge clk)
    if (rst_n && dut.i_top.rx_valid && dut.i_top.rx_wr) begin
      errors++; $display("  ERROR @%0t: RX wrote its buffer while RX_VALID=1", $time);
    end

  logic req_d = 0;
  always @(posedge clk) begin
    if (rst_n && (srsp.rvalid !== req_d)) begin
      errors++; $display("  ERROR @%0t: register bus rvalid mismatch", $time);
    end
    req_d <= sreq.req & srsp.gnt;
  end

  // ================================================================== main
  initial begin
    int fd, c0 [6], c1 [6], exp_cls;
    logic [31:0] v;
    bit held;
    bytes_t held_p, p;
    int pass_by_class [7];
    logic [31:0] tx_pattern [128];

    $readmemh("frames.hex", fbytes);
    $readmemh("meta.hex",   meta);
    fd = $fopen("n_frames.txt", "r");
    void'($fscanf(fd, "%d", n_frames)); $fclose(fd);

    repeat (5) @(posedge clk);
    rst_n = 1;
    repeat (3) @(posedge clk);

    // ------------------------------------------------------------ Part 1
    $display("== Part 1: registers and buffer window");
    rd32(ID, v);       `CHECK(v == 32'hE574_0001, "ID register")
    rd32(ETYPE, v);    `CHECK(v == 32'h88B5, "ETHERTYPE reset value")
    rd32(STATUS, v);   `CHECK(v == 0, "STATUS after reset")
    `CHECK(tx_en == 0 && txd == 0, "TX pins idle after reset")

    wr32(OWN_HI,  32'h0000_0200); wr32(OWN_LO,  32'h0000_0574);
    wr32(PEER_HI, 32'h0000_0200); wr32(PEER_LO, 32'h0000_0001);
    rd32(OWN_LO, v); `CHECK(v == 32'h574, "OWN_MAC_LO readback")
    wr32(IRQ_EN, 32'hF);
    wr32(CTRL, 32'h102);

    for (int w = 0; w < 128; w++) wr32(TX_BUF + 4*w, 32'hA500_0000 + w * 32'h0001_0203);
    for (int w = 0; w < 128; w++) begin
      rd32(TX_BUF + 4*w, v);
      `CHECK(v == 32'hA500_0000 + w * 32'h0001_0203, $sformatf("TX_BUF word %0d readback", w))
    end
    obi_access(TX_BUF + 20, 1'b1, 32'h00EE_0000, 4'b0100, v);       // sb: one byte lane
    rd32(TX_BUF + 20, v);
    `CHECK(v == (((32'hA500_0000 + 5 * 32'h0001_0203) & 32'hFF00_FFFF) | 32'h00EE_0000), "TX_BUF byte write")
    wr32(RX_BUF, 32'hDEAD_BEEF);
    rd32(RX_BUF, v); `CHECK(v == 0, "RX_BUF must read 0 while RX_VALID=0")

    // ------------------------------------------------------------ Part 2
    $display("== Part 2: RX, %0d frames", n_frames);
    foreach (tx_pattern[i]) begin tx_pattern[i] = $urandom; wr32(TX_BUF + 4*i, tx_pattern[i]); end
    held = 0;
    for (int n = 0; n < n_frames; n++) begin
      int off, len, pre, lead, flags, ifg, cls_moved;
      logic [31:0] er;
      string tag;
      off = meta[8*n]; len = meta[8*n+1]; pre = meta[8*n+2]; lead = meta[8*n+3];
      flags = meta[8*n+4]; er = meta[8*n+5]; exp_cls = meta[8*n+6]; ifg = meta[8*n+7];
      tag = $sformatf("RX frame %0d (%0d B, expect %s)", n, len, names[exp_cls]);

      if (flags & F_RXOFF) wr32(CTRL, 32'h0);
      read_counters(c0);
      if (flags & F_POPMID) begin
        fork
          send_frame(off, len, pre, lead, flags, er, ifg);
          begin
            repeat (lead + pre + 1 + 4*6 + 3) @(posedge clk);
            wr32(RX_CMD, 32'h1);
            held = 0;
          end
        join
      end else begin
        send_frame(off, len, pre, lead, flags, er, ifg);
      end
      repeat (20) @(posedge clk);                       // let the result reach the registers
      read_counters(c1);

      cls_moved = -1;
      for (int i = 0; i < 6; i++) begin
        if (c1[i] - c0[i] == 1 && cls_moved == -1) cls_moved = i;
        else if (c1[i] != c0[i]) cls_moved = -2;
      end
      if (exp_cls == NONE) begin
        `CHECK(cls_moved == -1, $sformatf("%s: a counter moved", tag))
      end else begin
        `CHECK(cls_moved == exp_cls, $sformatf("%s: got %s", tag, cls_moved >= 0 ? names[cls_moved] : "??"))
      end

      if (exp_cls == OK) begin
        rd32(STATUS, v);     `CHECK(v[1] == 1, $sformatf("%s: RX_VALID not set", tag))
        rd32(IRQ_STATUS, v); `CHECK(v[1] == 1, $sformatf("%s: RX_DONE irq bit", tag))
        `CHECK(irq == 1, $sformatf("%s: irq line low", tag))
        check_rx_buf(vec_payload(off, len), tag);
        wr32(IRQ_STATUS, 32'h2);
        `CHECK(irq == 0, $sformatf("%s: irq not cleared by W1C", tag))
        if (flags & F_HOLD) begin
          held = 1; held_p = vec_payload(off, len);
        end else begin
          wr32(RX_CMD, 32'h1);
          rd32(STATUS, v); `CHECK(v[1] == 0, $sformatf("%s: POP failed", tag))
        end
      end else if (held) begin
        check_rx_buf(held_p, $sformatf("held frame after %0d", n));
        if (exp_cls == OVF) begin
          rd32(IRQ_STATUS, v); `CHECK(v[2] == 1, "RX_OVERFLOW irq bit")
          wr32(IRQ_STATUS, 32'h4);
        end
        wr32(RX_CMD, 32'h1);
        held = 0;
      end
      if (flags & F_RXOFF) wr32(CTRL, 32'h2);
      pass_by_class[exp_cls]++;
    end
    $display("   expected results: OK=%0d CRC=%0d FILT=%0d OVF=%0d LEN=%0d ERR=%0d NONE=%0d",
             pass_by_class[0], pass_by_class[1], pass_by_class[2], pass_by_class[3],
             pass_by_class[4], pass_by_class[5], pass_by_class[6]);
    begin
      int bad = 0;
      foreach (tx_pattern[i]) begin rd32(TX_BUF + 4*i, v); if (v !== tx_pattern[i]) bad++; end
      `CHECK(bad == 0, $sformatf("RX traffic changed %0d words of the TX buffer", bad))
    end

    // ------------------------------------------------------------ Part 3
    $display("== Part 3: TX frame format");
    wr32(CTRL, 32'h102);
    begin
      int lens [] = '{0, 1, 3, 4, 5, 7, 8, 9, 45, 46, 47, 63, 64, 100, 255, 256, 500, 511, 512};
      foreach (lens[t]) tx_and_check(rand_bytes(lens[t]), lens[t], $sformatf("TX len %0d", lens[t]));
      p = rand_bytes(512);
      tx_and_check(p, 700, "TX len 700 (clamped to 512)");
      rd32(CNT_TX, v); `CHECK(v == 20, $sformatf("TX_OK_CNT = %0d, expected 20", v))
    end
    begin
      int n0 = tx_gap_before.size();
      load_tx(rand_bytes(46));
      for (int k = 0; k < 3; k++) begin
        wr32(TX_LEN, 46); wr32(TX_CMD, 1);
        wait_status(0, 0, "back-to-back");
      end
      for (int k = n0 + 1; k < tx_gap_before.size(); k++)
        `CHECK(tx_gap_before[k] >= 48, $sformatf("inter-frame gap only %0d clocks", tx_gap_before[k]))
      $display("   back-to-back gaps: %0d, %0d clocks", tx_gap_before[n0+1], tx_gap_before[n0+2]);
    end

    // ------------------------------------------------------------ Part 4
    $display("== Part 4: TX buffer ownership");
    begin
      int n0;
      p = rand_bytes(200); load_tx(p);
      n0 = tx_frames.size();
      wr32(TX_LEN, 200); wr32(TX_CMD, 1);
      wr32(TX_LEN, 50);  wr32(TX_CMD, 1);                 // ignored: still busy
      wr32(TX_BUF, 32'hFFFF_FFFF);                        // ignored: TX owns the buffer
      rd32(TX_BUF, v); `CHECK(v == 0, "TX_BUF must read 0 while TX_BUSY=1")
      wait_status(0, 0, "GO while busy");
      repeat (200) @(posedge clk);
      `CHECK(tx_frames.size() == n0 + 1, "GO while busy must not start a 2nd frame")
      `CHECK(tx_frames[n0].size() == 8 + 14 + 200 + 4, "GO while busy changed the frame")
      `CHECK(tx_frames[n0] == expected_wire(p), "write while busy changed the frame")
      rd32(TX_BUF, v); `CHECK(v == {p[3], p[2], p[1], p[0]}, "TX_BUF changed by a write while busy")
    end

    // ------------------------------------------------------------ Part 5
    $display("== Part 5: loopback TX -> RX");
    wr32(OWN_HI, 32'h0000_0200); wr32(OWN_LO, 32'h0000_0001);  // own = peer
    wr32(CTRL, 32'h102);
    loopback = 1;
    for (int t = 0; t < 6; t++) begin
      int lens [6] = '{0, 46, 47, 100, 333, 512};
      bytes_t exp_rx;
      p = rand_bytes(lens[t]);
      load_tx(p);
      wr32(TX_LEN, lens[t]); wr32(TX_CMD, 1);
      wait_status(1, 1, $sformatf("loopback %0d", lens[t]));
      exp_rx = p;
      while (exp_rx.size() < 46) exp_rx.push_back(8'h00);   // padding comes back too
      check_rx_buf(exp_rx, $sformatf("loopback %0d", lens[t]));
      wr32(RX_CMD, 1);
      wait_status(0, 0, "loopback");
    end
    rd32(CNT0, v); `CHECK(v == 6, $sformatf("loopback: RX_OK_CNT = %0d, expected 6", v))
    loopback = 0;
    wr32(OWN_HI, 32'h0000_0200); wr32(OWN_LO, 32'h0000_0574);

    // ------------------------------------------------------------ Part 6
    $display("== Part 6: full duplex");
    for (int r = 0; r < 3; r++) begin
      int n0;
      bytes_t rxp;
      p = rand_bytes(512); load_tx(p);
      rxp = rand_bytes(512);
      wr32(TX_LEN, 512);
      n0 = tx_frames.size();
      fork
        wr32(TX_CMD, 1);
        send_bytes(make_frame(OWN_MAC, PEER_MAC, 16'h88B5, rxp));
      join
      wait_status(0, 0, "duplex");
      `CHECK(tx_frames.size() == n0 + 1 && tx_frames[n0] == expected_wire(p), $sformatf("duplex %0d: TX frame wrong", r))
      wait_status(1, 1, "duplex RX");
      check_rx_buf(rxp, $sformatf("duplex %0d RX", r));
      wr32(RX_CMD, 1);
    end

    // ------------------------------------------------------------ summary
    $display("--------------------------------------------------");
    if (errors == 0) $display("*** PASS: %0d RX frames + %0d TX frames, 0 errors ***", n_frames, tx_frames.size());
    else             $display("*** FAIL: %0d errors ***", errors);
    $finish;
  end

  initial begin
    #1s $display("*** FAIL: simulation timeout ***"); $finish;
  end

endmodule
