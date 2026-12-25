// =============================================================================
// tb_crc32_d8.sv  --  Block test for crc32_d8 (Ethernet CRC-32, one byte per step)
// -----------------------------------------------------------------------------
// THE DUT
//   crc32_d8 is pure combinational logic: crc_o = (crc_i with data_i divided in).
//   No clock. The test sets crc_i and data_i, waits 1 ns, and reads crc_o.
//
// HOW WE KNOW THE ANSWER
//   tb_eth_pkg::ref_crc32 / ref_step below compute the same CRC the zlib way
//   (reflected, shift right, 0xEDB88320). They share no code with the RTL.
//   The RTL register is the bit-reverse of the reflected register, so one step
//   matches when:   bitrev(rtl_step(c, d)) == ref_step(bitrev(c), d)
//
// TESTS
//   T1  Check value: CRC-32("123456789") must be 0xCBF43926. This number is
//       published in every CRC catalogue; it anchors us to the real standard,
//       not just to our own reference.
//   T2  Exhaustive single step: all 256 data bytes, from 66 different starting
//       registers (all-ones, all-zeros, 64 random) against ref_step.
//   T3  20,000 random (register, byte) steps against ref_step.
//   T4  Zero in -> zero out: register 0 with byte 0 must stay 0 (the CRC is
//       linear; a stray inverter would break this).
//   T5  Receive residue: for a good frame of EVERY payload length 0..1500, the
//       register after DA..FCS must be 0xC704DD7B. ethernet_rx relies on this.
//   T6  Error detection: flipping 1 bit anywhere, 2 random bits, or a burst of
//       up to 32 bits must NEVER give the residue (CRC-32 guarantees this).
//   T7  Transmit order: ~register sent bit 31 first must equal the FCS bytes
//       zlib appends. ethernet_tx relies on this.
//
// OUTPUT
//   Each test prints one line. The last line is "*** PASS tb_crc32_d8 ... ***"
//   or "*** FAIL ... ***". Any mismatch prints the inputs that failed.
// =============================================================================
`timescale 1ns/1ps

module tb_crc32_d8 #(parameter int BUF = 256);   // BUF unused here; every tb takes it so "make BUF=..." works for all
  import tb_eth_pkg::*;

  // ---------------------------------------------------------------- DUT signals
  logic [31:0] crc_i;            // remainder going in
  logic [7:0]  data_i;           // byte going in
  logic [31:0] crc_o;            // remainder coming out

  crc32_d8 dut (.crc_i, .data_i, .crc_o);   // the block under test

  // ---------------------------------------------------------------- bookkeeping
  int errors = 0;                // total failed checks
  int checks = 0;                // total checks done
  // CHECK(condition, message): count the check, print + count an error if false
  `define CHECK(c, m) begin checks++; if (!(c)) begin errors++; if (errors < 20) $display("    ERROR: %s", m); end end

  // ---------------------------------------------------------------- helpers
  // One DUT step: apply inputs, let the combinational logic settle, read output.
  // (A task, not a function, because it waits 1 ns.)
  task automatic step(input logic [31:0] c, input logic [7:0] d, output logic [31:0] r);
    crc_i = c; data_i = d;                               // drive the DUT inputs
    #1;                                                  // combinational settle time
    r = crc_o;                                           // sample the result
  endtask

  // Run a whole byte string through the DUT starting from 0xFFFFFFFF
  task automatic run(input bytes_t f, output logic [31:0] r);
    r = '1;                                              // Ethernet start value
    foreach (f[i]) step(r, f[i], r);                     // one byte at a time
  endtask

  // Independent reference for ONE byte step (reflected form)
  function automatic logic [31:0] ref_step(input logic [31:0] c, input logic [7:0] d);
    c ^= 32'(d);                                         // byte into the low bits
    repeat (8) c = c[0] ? (c >> 1) ^ 32'hEDB8_8320 : (c >> 1);
    return c;
  endfunction

  // Compare DUT and reference for one (register, byte) pair
  task automatic compare_step(input logic [31:0] c, input logic [7:0] d);
    logic [31:0] r;
    step(c, d, r);                                       // DUT
    `CHECK(bitrev32(r) === ref_step(bitrev32(c), d),     // reference, other bit order
           $sformatf("step crc_i=%h data_i=%h: DUT %h", c, d, r))
  endtask

  // ---------------------------------------------------------------- the tests
  initial begin
    bytes_t      f;
    logic [31:0] r;
    int          e0;

    if ($test$plusargs("vcd")) begin $dumpfile("tb_crc32_d8.vcd"); $dumpvars(0, tb_crc32_d8); end

    // ======================================================= T1 check value
    // The DUT works MSB-first; the published value is for the reflected,
    // inverted form, so convert: reflected = bitrev(DUT), final = ~reflected.
    e0 = errors;
    f = '{8'h31, 8'h32, 8'h33, 8'h34, 8'h35, 8'h36, 8'h37, 8'h38, 8'h39};  // ASCII "123456789"
    run(f, r);                                           // DUT register after 9 bytes
    r = ~bitrev32(r);                                    // convert to the published form
    `CHECK(r === 32'hCBF4_3926, $sformatf("check value: got %h", r))
    $display("T1 check value CRC-32(\"123456789\") = %h (expect cbf43926)  %s",
             r, (errors == e0) ? "ok" : "FAIL");

    // ======================================================= T2 exhaustive bytes
    e0 = errors;
    for (int d = 0; d < 256; d++) begin                  // every possible byte...
      compare_step(32'hFFFF_FFFF, 8'(d));                // ...from all ones
      compare_step(32'h0000_0000, 8'(d));                // ...from all zeros
      for (int k = 0; k < 64; k++) compare_step($urandom, 8'(d));  // ...from 64 random
    end
    $display("T2 all 256 bytes x 66 start registers vs reference    %s", (errors == e0) ? "ok" : "FAIL");

    // ======================================================= T3 random steps
    e0 = errors;
    for (int n = 0; n < 20000; n++) compare_step($urandom, 8'($urandom));
    $display("T3 20000 random steps vs reference                    %s", (errors == e0) ? "ok" : "FAIL");

    // ======================================================= T4 zero stays zero
    e0 = errors;
    step(32'h0, 8'h00, r);
    `CHECK(r === 32'h0, $sformatf("0 with byte 0 gave %h", r))
    $display("T4 register 0 + byte 0 -> 0                           %s", (errors == e0) ? "ok" : "FAIL");

    // ======================================================= T5 residue, every length
    // After dividing in a whole good frame INCLUDING its FCS, the remainder of a
    // correct frame is always the same constant: 0xC704DD7B.
    e0 = errors;
    for (int len = 0; len <= 1500; len++) begin
      f = make_frame(48'h02_00_00_00_05_74, 48'h02_00_00_00_00_01, 16'h88B5, rand_bytes(len));
      run(f, r);
      `CHECK(r === 32'hC704_DD7B, $sformatf("payload %0d B: residue %h", len, r))
    end
    $display("T5 good frames, payload 0..1500 B -> residue c704dd7b  %s", (errors == e0) ? "ok" : "FAIL");

    // ======================================================= T6 damage is detected
    e0 = errors;
    // (a) every single bit position of a 64 B frame, one at a time
    f = make_frame(48'h02_00_00_00_05_74, 48'h02_00_00_00_00_01, 16'h88B5, rand_bytes(46));
    for (int b = 0; b < 8 * f.size(); b++) begin
      automatic bytes_t g = f;
      g[b/8] ^= 8'(1 << (b % 8));                         // flip bit b
      run(g, r);
      `CHECK(r !== 32'hC704_DD7B, $sformatf("1-bit error at bit %0d not detected", b))
    end
    // (b) random 2-bit errors and random bursts (<= 32 bits) on random frames
    for (int n = 0; n < 300; n++) begin
      bytes_t g;
      automatic int     len = $urandom_range(46, 300), p0, p1, blen;
      g = make_frame(48'h02_00_00_00_05_74, 48'h02_00_00_00_00_01, 16'h88B5, rand_bytes(len));
      p0 = $urandom_range(0, 8*g.size() - 1);             // two different bit positions
      do p1 = $urandom_range(0, 8*g.size() - 1); while (p1 == p0);
      g[p0/8] ^= 8'(1 << (p0 % 8));
      g[p1/8] ^= 8'(1 << (p1 % 8));
      run(g, r);
      `CHECK(r !== 32'hC704_DD7B, "2-bit error not detected")
      g = make_frame(48'h02_00_00_00_05_74, 48'h02_00_00_00_00_01, 16'h88B5, rand_bytes(len));
      blen = $urandom_range(2, 32);                       // burst: first and last bit flipped,
      p0   = $urandom_range(0, 8*g.size() - blen);        // random bits in between
      for (int b = p0; b < p0 + blen; b++)
        if (b == p0 || b == p0 + blen - 1 || $urandom_range(0, 1)) g[b/8] ^= 8'(1 << (b % 8));
      run(g, r);
      `CHECK(r !== 32'hC704_DD7B, $sformatf("%0d-bit burst not detected", blen))
    end
    $display("T6 1-bit (all 512 positions), 2-bit, burst errors caught %s", (errors == e0) ? "ok" : "FAIL");

    // ======================================================= T7 transmit bit order
    // ethernet_tx sends ~register, bit 31 first. Rebuild the 4 FCS bytes that
    // order produces and compare with what zlib would append.
    e0 = errors;
    for (int n = 0; n < 200; n++) begin
      bytes_t      body;
      logic [31:0] inv, wire_fcs;
      body = rand_bytes($urandom_range(60, 1514));        // DA..pad of some frame
      run(body, r);                                       // register after the body
      inv = ~r;                                           // what TX sends
      for (int k = 0; k < 4; k++)                         // wire byte k, bit j ...
        for (int j = 0; j < 8; j++) wire_fcs[8*k + j] = inv[31 - 8*k - j];  // ... = inv bit 31-8k-j
      `CHECK(wire_fcs === ref_crc32(body), $sformatf("FCS %h, zlib %h", wire_fcs, ref_crc32(body)))
    end
    $display("T7 200 frames: TX bit order gives the zlib FCS          %s", (errors == e0) ? "ok" : "FAIL");

    // ======================================================= summary
    if (errors == 0) $display("*** PASS tb_crc32_d8: %0d checks ***", checks);
    else             $display("*** FAIL tb_crc32_d8: %0d of %0d checks failed ***", errors, checks);
    $finish;
  end
endmodule
