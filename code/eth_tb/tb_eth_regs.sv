// =============================================================================
// tb_eth_regs.sv  --  Block test for eth_regs (the CPU-facing register file)
// -----------------------------------------------------------------------------
// THE DUT
//   eth_regs is the OBI subordinate the CPU talks to. It holds the control and
//   status registers, turns CPU writes into pulses (GO, POP, counter clear),
//   collects events from ethernet_rx / ethernet_tx (commit, drops, done...),
//   raises irq_o, and passes accesses to 0x400..0x7FF on to eth_buf.
//   OBI handshake: gnt = req (accepted at once), and exactly one response
//   (rvalid) one clock later for every request, reads and writes.
//
// REGISTER MAP (offset from the port's base address, 0x2000_2000 on the chip)
//   0x000 CTRL        RW  [1] RX_EN  (write [8]=1 with byte 1 enabled: clear counters)
//   0x004 STATUS      RO  [0] TX_BUSY [1] RX_VALID
//   0x008 IRQ_STATUS  W1C [0] TX_DONE [1] RX_DONE [2] RX_OVF [3] TX_ERR
//   0x00C IRQ_EN      RW  [3:0]
//   0x010/0x014 OWN_MAC LO/HI   RW  (HI is 16 bits)
//   0x018/0x01C PEER_MAC LO/HI  RW
//   0x02C TX_LEN      RW  [9:0]
//   0x030 TX_CMD      W   [0] GO (ignored while TX_BUSY)
//   0x034 RX_LEN      RO  [9:0]
//   0x038 RX_CMD      W   [0] POP
//   0x03C ETHERTYPE   RW  [15:0], reset 0x88B5
//   0x040..0x054 RX counters OK CRC FILT OVF LEN ERR, 0x05C TX_OK, 0x060 TX_ERR
//                     RO, 16-bit, stick at 0xFFFF
//   0x058 ID          RO  0xE574_0001
//   0x400..0x7FF      buffer window -> eth_buf
//
// HOW THE TEST KNOWS THE ANSWER
//   The test keeps its own model of every register (the map above, written
//   from the spec) and compares every read. The hardware event inputs
//   (rx_commit_i, tx_done_i, ...) are driven by the test, so it knows exactly
//   which counter / IRQ bit must move. A fake eth_buf answers buffer accesses
//   with data made from the address, so the test can check the pass-through.
//
// RULES CHECKED ON EVERY CLOCK
//   * obi_gnt_o = obi_req_i
//   * obi_rvalid_o = 1 exactly one clock after each request, rid = that aid
//   * obi_err_o = 0
//   * buf_req_o only for offsets 0x400..0x7FF
//   * irq_o = |(IRQ_STATUS & IRQ_EN)
//
// TESTS
//   D1  by eye: a few reads/writes printed clock by clock (req, gnt, rvalid, rdata)
//   T1  reset values of every register
//   T2  back-to-back requests every clock, alternating aid: one response each
//   T3  every RW register: random values, read back with the right width
//   T4  byte enables (sb/sh) on MACs, EtherType, TX_LEN, CTRL
//   T5  RO registers ignore writes (STATUS, RX_LEN, counters, ID)
//   T6  every unmapped offset reads 0 and writing it changes nothing
//   T7  buffer window: addr/we/wdata/be passed through, read data returned
//   T8  GO: only with byte 0 enabled, bit 0 = 1 and TX not busy; 1-clock pulse
//   T9  RX: commit -> RX_VALID, RX_LEN, RX_DONE; POP clears; commit+POP same clock
//   T10 IRQ: each event sets its bit, W1C clears only the 1s written, event in
//       the same clock as W1C wins, irq_o for all 16 IRQ_EN values
//   T11 counters: each event moves only its counter, saturate at 0xFFFF,
//       CNT_CLR clears all (only with byte 1 enabled), clear beats an event
//   T12 random: 5000 random register accesses and events vs the model
// =============================================================================
`timescale 1ns/1ps

module tb_eth_regs #(parameter int BUF = 256);   // BUF unused here; every tb takes it

  localparam int IDW = 1;                    // OBI ID width in Croc

  // offsets
  localparam logic [11:0] CTRL = 12'h000, STATUS = 12'h004, IRQ_STATUS = 12'h008, IRQ_EN = 12'h00C,
    OWN_LO = 12'h010, OWN_HI = 12'h014, PEER_LO = 12'h018, PEER_HI = 12'h01C, TX_LEN = 12'h02C,
    TX_CMD = 12'h030, RX_LEN = 12'h034, RX_CMD = 12'h038, ETYPE = 12'h03C, CNT_OK = 12'h040,
    CNT_CRC = 12'h044, CNT_FILT = 12'h048, CNT_OVF = 12'h04C, CNT_LEN = 12'h050, CNT_ERR = 12'h054,
    ID = 12'h058, CNT_TX = 12'h05C, CNT_TXE = 12'h060;

  // ---------------------------------------------------------------- clock/reset
  logic clk = 0, rst_n = 0;
  always #10 clk = ~clk;

  // ---------------------------------------------------------------- DUT
  logic           req = 0, we = 0, gnt, rvalid, oerr;
  logic [31:0]    addr = '0, wdata = '0, rdata;
  logic [3:0]     be = '0;
  logic [IDW-1:0] aid = '0, rid;
  logic [47:0]    own_mac, peer_mac;
  logic [15:0]    ethertype;
  logic           rx_en, rx_valid;
  logic           rx_commit = 0, drop_crc = 0, drop_filt = 0, drop_ovf = 0, drop_len = 0, drop_err = 0;
  logic [9:0]     commit_len = '0;
  logic           tx_go;
  logic [9:0]     tx_len;
  logic           tx_busy = 0, tx_done = 0, tx_ok = 0, tx_err = 0;
  logic           buf_req, buf_we;
  logic [9:2]     buf_addr;
  logic [31:0]    buf_wdata, buf_rdata;
  logic [3:0]     buf_be;
  logic           irq;

  eth_regs #(.IdW(IDW)) dut (
    .clk_i(clk), .rst_ni(rst_n),
    .obi_req_i(req), .obi_gnt_o(gnt), .obi_addr_i(addr), .obi_we_i(we), .obi_be_i(be),
    .obi_wdata_i(wdata), .obi_aid_i(aid), .obi_rvalid_o(rvalid), .obi_rdata_o(rdata),
    .obi_rid_o(rid), .obi_err_o(oerr),
    .own_mac_o(own_mac), .peer_mac_o(peer_mac), .ethertype_o(ethertype),
    .rx_en_o(rx_en), .rx_valid_o(rx_valid),
    .rx_commit_i(rx_commit), .rx_commit_len_i(commit_len),
    .rx_drop_crc_i(drop_crc), .rx_drop_filter_i(drop_filt), .rx_drop_ovf_i(drop_ovf),
    .rx_drop_len_i(drop_len), .rx_drop_err_i(drop_err),
    .tx_go_o(tx_go), .tx_len_o(tx_len), .tx_busy_i(tx_busy), .tx_done_i(tx_done),
    .tx_ok_i(tx_ok), .tx_err_i(tx_err),
    .buf_req_o(buf_req), .buf_we_o(buf_we), .buf_addr_o(buf_addr), .buf_wdata_o(buf_wdata),
    .buf_be_o(buf_be), .buf_rdata_i(buf_rdata),
    .irq_o(irq)
  );

  // ---------------------------------------------------------------- bookkeeping
  int errors = 0, checks = 0;
  `define CHECK(c, m) begin checks++; if (!(c)) begin errors++; if (errors < 40) $display("    ERROR @%0t: %s", $time, m); end end
  bit trace = 0;

  // ================================================================ FAKE eth_buf
  // Read data for a buffer access = a pattern made from the address, one clock
  // later (like the real memory).
  logic [31:0] buf_rdata_q = '0;
  always @(posedge clk) buf_rdata_q <= (buf_req && !buf_we) ? {8'hB0, 14'h0, buf_addr, 2'b00} : 32'h0;
  assign buf_rdata = buf_rdata_q;

  // ================================================================ MODEL
  // m_* = what each register should hold, updated from the spec at each edge
  logic        m_rx_en, m_rx_valid;
  logic [47:0] m_own, m_peer;
  logic [15:0] m_etype;
  logic [9:0]  m_tx_len, m_rx_len;
  logic [3:0]  m_irq_st, m_irq_en;
  logic [15:0] m_cnt [8];                    // OK CRC FILT OVF LEN ERR TX TXE

  task automatic model_reset();
    m_rx_en = 0; m_rx_valid = 0; m_own = 0; m_peer = 0; m_etype = 16'h88B5;
    m_tx_len = 0; m_rx_len = 0; m_irq_st = 0; m_irq_en = 0;
    foreach (m_cnt[i]) m_cnt[i] = 0;
  endtask

  // value a read of offset o must return right now
  function automatic logic [31:0] model_read(input logic [11:0] o);
    if (o[11:10] == 2'b01) return {8'hB0, 14'h0, o[9:2], 2'b00};   // buffer window (fake buffer)
    case (o)
      CTRL:       return {30'h0, m_rx_en, 1'b0};
      STATUS:     return {30'h0, m_rx_valid, tx_busy};
      IRQ_STATUS: return {28'h0, m_irq_st};
      IRQ_EN:     return {28'h0, m_irq_en};
      OWN_LO:     return m_own[31:0];
      OWN_HI:     return {16'h0, m_own[47:32]};
      PEER_LO:    return m_peer[31:0];
      PEER_HI:    return {16'h0, m_peer[47:32]};
      TX_LEN:     return {22'h0, m_tx_len};
      RX_LEN:     return {22'h0, m_rx_len};
      ETYPE:      return {16'h0, m_etype};
      CNT_OK:     return {16'h0, m_cnt[0]};
      CNT_CRC:    return {16'h0, m_cnt[1]};
      CNT_FILT:   return {16'h0, m_cnt[2]};
      CNT_OVF:    return {16'h0, m_cnt[3]};
      CNT_LEN:    return {16'h0, m_cnt[4]};
      CNT_ERR:    return {16'h0, m_cnt[5]};
      CNT_TX:     return {16'h0, m_cnt[6]};
      CNT_TXE:    return {16'h0, m_cnt[7]};
      ID:         return 32'hE574_0001;
      default:    return 32'h0;              // unmapped
    endcase
  endfunction

  function automatic logic [31:0] bmerge(input logic [31:0] old, input logic [31:0] nw, input logic [3:0] b);
    for (int l = 0; l < 4; l++) if (b[l]) old[8*l +: 8] = nw[8*l +: 8];
    return old;
  endfunction
  function automatic logic [15:0] sat(input logic [15:0] c); return (c == 16'hFFFF) ? c : c + 1; endfunction

  // ---------------------------------------------------------------- per-edge model + checks
  logic           exp_rv = 0;                // a response is due now
  logic [31:0]    exp_rd = '0;
  logic [IDW-1:0] exp_rid = '0;
  logic           exp_go;                    // tx_go_o expected this clock

  always @(posedge clk) begin
    if (!rst_n) begin model_reset(); exp_rv = 0; end
    else begin
      logic [11:0] o;
      logic        clr, w;
      // ---------------- (1) checks on what the DUT shows right before this edge
      `CHECK(rvalid === exp_rv, $sformatf("rvalid %b, expected %b", rvalid, exp_rv))
      if (exp_rv) begin
        `CHECK(rdata === exp_rd,  $sformatf("read data %h, expected %h", rdata, exp_rd))
        `CHECK(rid   === exp_rid, "rid does not match the request's aid")
      end
      `CHECK(oerr === 1'b0, "obi_err_o = 1")
      `CHECK(gnt === req,   "gnt != req")
      `CHECK(irq === |(m_irq_st & m_irq_en), $sformatf("irq_o %b, status %b en %b", irq, m_irq_st, m_irq_en))
      `CHECK(own_mac === m_own && peer_mac === m_peer && ethertype === m_etype && rx_en === m_rx_en
             && tx_len === m_tx_len && rx_valid === m_rx_valid, "register outputs differ from the model")
      o = addr[11:0];
      w = req && we;
      exp_go = w && (o == TX_CMD) && be[0] && wdata[0] && !tx_busy;
      `CHECK(tx_go === exp_go, $sformatf("tx_go_o %b, expected %b", tx_go, exp_go))
      `CHECK(buf_req === (req && o[11:10] == 2'b01), "buf_req_o wrong for this offset")
      if (buf_req)
        `CHECK(buf_we === we && buf_addr === o[9:2] && buf_wdata === wdata && buf_be === be,
               "buffer access not passed through unchanged")
      if (trace) $display("      clk | req=%b we=%b addr=%03h wdata=%h be=%b | gnt=%b | rvalid=%b rdata=%h",
                          req, we, o, wdata, be, gnt, rvalid, rdata);
      // ---------------- (2) the response due after this edge (value BEFORE this edge's update)
      exp_rv  = req;
      exp_rd  = (req && !we) ? model_read(o) : 32'h0;
      if (req && we && o[11:10] != 2'b01) exp_rd = 0;
      exp_rid = aid;
      // ---------------- (3) register updates at this edge (CPU write first, events after)
      clr = w && (o == CTRL) && be[1] && wdata[8];
      if (w && o[11:10] != 2'b01) begin
        case (o)
          CTRL:       if (be[0]) m_rx_en = wdata[1];
          IRQ_STATUS: if (be[0]) m_irq_st = m_irq_st & ~wdata[3:0];
          IRQ_EN:     if (be[0]) m_irq_en = wdata[3:0];
          OWN_LO:     m_own[31:0]   = bmerge(m_own[31:0], wdata, be);
          OWN_HI:     m_own[47:32]  = 16'(bmerge({16'h0, m_own[47:32]}, wdata, {2'b00, be[1:0]}));
          PEER_LO:    m_peer[31:0]  = bmerge(m_peer[31:0], wdata, be);
          PEER_HI:    m_peer[47:32] = 16'(bmerge({16'h0, m_peer[47:32]}, wdata, {2'b00, be[1:0]}));
          ETYPE:      m_etype       = 16'(bmerge({16'h0, m_etype}, wdata, {2'b00, be[1:0]}));
          TX_LEN:     m_tx_len      = 10'(bmerge({22'h0, m_tx_len}, wdata, {2'b00, be[1:0]}));
          RX_CMD:     if (be[0] && wdata[0]) m_rx_valid = 0;          // POP
          default: ;
        endcase
      end
      if (rx_commit) begin m_rx_valid = 1; m_rx_len = commit_len; m_irq_st[1] = 1; end
      if (drop_ovf)  m_irq_st[2] = 1;
      if (tx_done)   m_irq_st[0] = 1;
      if (tx_err)    m_irq_st[3] = 1;
      if (clr) foreach (m_cnt[i]) m_cnt[i] = 0;
      else begin
        if (rx_commit) m_cnt[0] = sat(m_cnt[0]);
        if (drop_crc)  m_cnt[1] = sat(m_cnt[1]);
        if (drop_filt) m_cnt[2] = sat(m_cnt[2]);
        if (drop_ovf)  m_cnt[3] = sat(m_cnt[3]);
        if (drop_len)  m_cnt[4] = sat(m_cnt[4]);
        if (drop_err)  m_cnt[5] = sat(m_cnt[5]);
        if (tx_ok)     m_cnt[6] = sat(m_cnt[6]);
        if (tx_err)    m_cnt[7] = sat(m_cnt[7]);
      end
    end
  end

  // ================================================================ BUS TASKS
  // One access per call, 1 clock each; the model checks the response.
  task automatic acc(input logic w, input logic [11:0] o, input logic [31:0] d = 0, input logic [3:0] b = 4'hF);
    @(negedge clk);
    req = 1; we = w; addr = 32'h2000_2000 | o; wdata = d; be = b; aid = ~aid;
    @(negedge clk);
    req = 0; we = 0;
  endtask
  // 1-clock pulse on an event input
  task automatic pulse(ref logic s);
    @(negedge clk) s = 1;
    @(negedge clk) s = 0;
  endtask

  // all register offsets, to sweep
  logic [11:0] regs [22] = '{CTRL, STATUS, IRQ_STATUS, IRQ_EN, OWN_LO, OWN_HI, PEER_LO, PEER_HI, TX_LEN,
                             TX_CMD, RX_LEN, RX_CMD, ETYPE, CNT_OK, CNT_CRC, CNT_FILT, CNT_OVF,
                             CNT_LEN, CNT_ERR, ID, CNT_TX, CNT_TXE};
  task automatic read_all(); foreach (regs[i]) acc(0, regs[i]); endtask

  // ================================================================ TESTS
  initial begin
    int e0;
    if ($test$plusargs("vcd")) begin $dumpfile("tb_eth_regs.vcd"); $dumpvars(0, tb_eth_regs); end
    repeat (3) @(posedge clk);
    rst_n = 1;

    // ------------------------------------------------------------ D1 by eye
    // Read ID, write OWN_MAC_LO, read it back. Each row is one clock: the
    // request (req/we/addr/wdata), gnt in the same clock, and the response
    // (rvalid, rdata) in the NEXT row.
    $display("D1 by eye: read ID, write OWN_LO = 0x00000574, read OWN_LO");
    trace = 1;
    acc(0, ID); acc(1, OWN_LO, 32'h0000_0574); acc(0, OWN_LO);
    @(negedge clk); @(negedge clk);
    trace = 0;
    $display("      (expect rdata e5740001 the row after the ID read, 00000574 after the OWN_LO read)");

    // ------------------------------------------------------------ T1 reset values
    e0 = errors;
    @(negedge clk) rst_n = 0;
    @(negedge clk) rst_n = 1;
    read_all();
    $display("T1 reset values of all 22 registers                          %s", (errors == e0) ? "ok" : "FAIL");

    // ------------------------------------------------------------ T2 back to back
    e0 = errors;
    @(negedge clk);
    for (int k = 0; k < 200; k++) begin      // a new request EVERY clock
      req = 1; we = $urandom_range(0, 1); addr = 32'h2000_2000 | {regs[$urandom_range(0, 21)]};
      if (addr[11:0] == CTRL || addr[11:0] == TX_CMD || addr[11:0] == RX_CMD || addr[11:0] == IRQ_STATUS) we = 0;
      wdata = $urandom; be = 4'hF; aid = ~aid;
      @(negedge clk);
    end
    req = 0;
    @(negedge clk);
    $display("T2 200 back-to-back requests, one response each, rid ok      %s", (errors == e0) ? "ok" : "FAIL");

    // ------------------------------------------------------------ T3 RW registers
    e0 = errors;
    for (int k = 0; k < 20; k++) begin
      acc(1, CTRL, $urandom & ~32'h100); acc(1, IRQ_EN, $urandom);
      acc(1, OWN_LO, $urandom); acc(1, OWN_HI, $urandom); acc(1, PEER_LO, $urandom); acc(1, PEER_HI, $urandom);
      acc(1, TX_LEN, $urandom); acc(1, ETYPE, $urandom);
      read_all();
    end
    $display("T3 RW registers: random values, correct width on read back   %s", (errors == e0) ? "ok" : "FAIL");

    // ------------------------------------------------------------ T4 byte enables
    e0 = errors;
    for (int b = 0; b < 16; b++) begin
      acc(1, OWN_LO, $urandom, 4'(b)); acc(1, OWN_HI, $urandom, 4'(b));
      acc(1, PEER_LO, $urandom, 4'(b)); acc(1, PEER_HI, $urandom, 4'(b));
      acc(1, ETYPE, $urandom, 4'(b)); acc(1, TX_LEN, $urandom, 4'(b));
      acc(1, CTRL, $urandom & ~32'h100, 4'(b)); acc(1, IRQ_EN, $urandom, 4'(b));
      read_all();
    end
    $display("T4 byte enables: all 16 patterns on every RW register        %s", (errors == e0) ? "ok" : "FAIL");

    // ------------------------------------------------------------ T5 RO registers
    e0 = errors;
    begin
      automatic logic [11:0] ro [11] = '{STATUS, RX_LEN, CNT_OK, CNT_CRC, CNT_FILT, CNT_OVF, CNT_LEN, CNT_ERR, ID, CNT_TX, CNT_TXE};
      foreach (ro[i]) acc(1, ro[i], 32'hFFFF_FFFF);
      read_all();
    end
    $display("T5 writes to read-only registers have no effect               %s", (errors == e0) ? "ok" : "FAIL");

    // ------------------------------------------------------------ T6 unmapped
    e0 = errors;
    for (int o = 0; o < 4096; o += 4) begin
      automatic bit mapped = 0;
      foreach (regs[i]) if (regs[i] == o) mapped = 1;
      if (!mapped && o[11:10] != 2'b01) begin
        acc(1, 12'(o), $urandom);            // write junk
        acc(0, 12'(o));                      // reads 0
      end
    end
    read_all();                              // nothing else moved
    $display("T6 all unmapped offsets read 0, writes change nothing         %s", (errors == e0) ? "ok" : "FAIL");

    // ------------------------------------------------------------ T7 buffer window
    e0 = errors;
    for (int k = 0; k < 300; k++) acc($urandom_range(0, 1), 12'h400 + 12'($urandom_range(0, 255) * 4), $urandom, 4'($urandom));
    read_all();
    $display("T7 buffer window 0x400..0x7FF passed through to eth_buf        %s", (errors == e0) ? "ok" : "FAIL");

    // ------------------------------------------------------------ T8 GO
    e0 = errors;
    acc(1, TX_CMD, 32'h1);                   // GO (checked: one pulse)
    acc(1, TX_CMD, 32'h0);                   // bit 0 = 0: no GO
    acc(1, TX_CMD, 32'h1, 4'b1110);          // byte 0 not enabled: no GO
    @(negedge clk) tx_busy = 1;
    acc(1, TX_CMD, 32'h1);                   // busy: no GO
    acc(0, STATUS);                          // TX_BUSY reads 1
    @(negedge clk) tx_busy = 0;
    $display("T8 GO pulse only when allowed                                 %s", (errors == e0) ? "ok" : "FAIL");

    // ------------------------------------------------------------ T9 RX handshake
    e0 = errors;
    @(negedge clk) commit_len = 10'd123;
    pulse(rx_commit);                        // a frame arrived
    acc(0, STATUS); acc(0, RX_LEN); acc(0, IRQ_STATUS);
    acc(1, RX_CMD, 32'h0);                   // bit 0 = 0: not a POP
    acc(0, STATUS);
    acc(1, RX_CMD, 32'h1);                   // POP
    acc(0, STATUS);
    // commit in the same clock as a POP: commit wins (RX_VALID stays 1)
    @(negedge clk);
    req = 1; we = 1; addr = 32'h2000_2000 | RX_CMD; wdata = 1; be = 4'hF; rx_commit = 1; commit_len = 10'd77;
    @(negedge clk);
    req = 0; rx_commit = 0;
    acc(0, STATUS); acc(0, RX_LEN);
    acc(1, RX_CMD, 32'h1);
    $display("T9 commit -> RX_VALID/RX_LEN/RX_DONE, POP, commit beats POP   %s", (errors == e0) ? "ok" : "FAIL");

    // ------------------------------------------------------------ T10 IRQ
    e0 = errors;
    acc(1, IRQ_STATUS, 32'hF);               // start clean
    pulse(tx_done); pulse(rx_commit); pulse(drop_ovf); pulse(tx_err);
    acc(0, IRQ_STATUS);                      // all 4 set
    acc(1, IRQ_STATUS, 32'h5);               // clear bits 0 and 2 only
    acc(0, IRQ_STATUS);
    acc(1, IRQ_STATUS, 32'hA);
    // event in the same clock as a W1C of that bit: the event wins
    @(negedge clk);
    req = 1; we = 1; addr = 32'h2000_2000 | IRQ_STATUS; wdata = 32'h1; be = 4'hF; tx_done = 1;
    @(negedge clk);
    req = 0; tx_done = 0;
    acc(0, IRQ_STATUS);
    pulse(rx_commit); pulse(drop_ovf); pulse(tx_err);
    for (int en = 0; en < 16; en++) begin    // irq_o checked every clock by the model
      acc(1, IRQ_EN, en);
      for (int st = 0; st < 4; st++) begin
        acc(1, IRQ_STATUS, 32'(1 << st));    // remove one bit at a time
      end
      pulse(tx_done); pulse(rx_commit); pulse(drop_ovf); pulse(tx_err);
    end
    acc(1, RX_CMD, 1);
    $display("T10 IRQ bits, W1C, event beats W1C, irq_o for all IRQ_EN     %s", (errors == e0) ? "ok" : "FAIL");

    // ------------------------------------------------------------ T11 counters
    e0 = errors;
    acc(1, CTRL, 32'h100);                   // clear counters
    pulse(rx_commit); acc(1, RX_CMD, 1);
    pulse(drop_crc); pulse(drop_crc); pulse(drop_filt); pulse(drop_ovf); pulse(drop_len);
    pulse(drop_err); pulse(tx_ok); pulse(tx_err);
    read_all();                              // each moved by exactly its events
    acc(1, CTRL, 32'h100, 4'b0001);          // bit 8 without byte 1 enabled: no clear
    read_all();
    // clear in the same clock as an event: the clear wins (counter = 0)
    @(negedge clk);
    req = 1; we = 1; addr = 32'h2000_2000 | CTRL; wdata = 32'h100; be = 4'hF; drop_crc = 1;
    @(negedge clk);
    req = 0; drop_crc = 0;
    read_all();
    // saturation: 65,540 CRC drops -> sticks at 0xFFFF
    @(negedge clk) drop_crc = 1;
    repeat (65540) @(negedge clk);
    drop_crc = 0;
    acc(0, CNT_CRC);
    read_all();
    $display("T11 counters: per event, CNT_CLR, clear beats event, saturate %s", (errors == e0) ? "ok" : "FAIL");

    // ------------------------------------------------------------ T12 random
    e0 = errors;
    for (int n = 0; n < 5000; n++) begin
      @(negedge clk);
      req   = $urandom_range(0, 1);
      we    = $urandom_range(0, 1);
      addr  = 32'h2000_2000 | ($urandom_range(0, 3) == 0 ? 12'($urandom) & 12'hFFC : regs[$urandom_range(0, 21)]);
      wdata = $urandom; be = 4'($urandom); aid = 1'($urandom);
      {rx_commit, drop_crc, drop_filt, drop_ovf, drop_len, drop_err} = 6'($urandom) & 6'($urandom);
      {tx_done, tx_ok, tx_err} = 3'($urandom) & 3'($urandom);
      commit_len = 10'($urandom);
      if (n % 37 == 0) tx_busy = $urandom_range(0, 1);
    end
    @(negedge clk);
    req = 0; {rx_commit, drop_crc, drop_filt, drop_ovf, drop_len, drop_err, tx_done, tx_ok, tx_err} = '0; tx_busy = 0;
    read_all();
    $display("T12 5000 random clocks of accesses and events vs the model    %s", (errors == e0) ? "ok" : "FAIL");

    // ------------------------------------------------------------ summary
    if (errors == 0) $display("*** PASS tb_eth_regs: %0d checks ***", checks);
    else             $display("*** FAIL tb_eth_regs: %0d of %0d checks failed ***", errors, checks);
    $finish;
  end
endmodule
