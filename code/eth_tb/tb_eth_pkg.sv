// =============================================================================
// tb_eth_pkg.sv  --  Helpers shared by all Ethernet testbenches
// -----------------------------------------------------------------------------
// WHY THIS FILE EXISTS
//   Every testbench needs to (a) build correct Ethernet frames and (b) know the
//   correct CRC of a frame. If the testbench used the RTL's own CRC module to
//   compute "the right answer", a bug in that module would make both sides
//   agree and the test would pass anyway. So everything here is written a
//   DIFFERENT way from the RTL:
//
//     RTL  (crc32_d8.sv):  MSB-first CRC, polynomial 0x04C11DB7, shift LEFT
//     here (ref_crc32)  :  "reflected" CRC, polynomial 0xEDB88320, shift RIGHT
//                          (the form used by zlib, Linux, every NIC driver)
//
//   The two forms are mathematically the same CRC-32, but share no code. If the
//   RTL and this function agree on thousands of random frames, the RTL is right.
//
// WHAT IS IN HERE
//   bytes_t           a queue of bytes (one Ethernet frame, or one payload)
//   ref_crc32()       Ethernet FCS of a byte string (independent reference)
//   bitrev32()        reverse the 32 bits of a word (used to compare CRC forms)
//   make_frame()      build DA | SA | EtherType | payload | pad | FCS
//   rand_bytes()      n random bytes
//   to_dibits()       split bytes into RMII dibits in wire order
//   hexdump()         print bytes 16 per line (for checking by eye)
// =============================================================================
package tb_eth_pkg;

  // A frame or payload is just a list of bytes. "byte unsigned" = 0..255.
  typedef byte unsigned bytes_t [$];

  // ---------------------------------------------------------------------------
  // ref_crc32: the Ethernet FCS of f, computed the zlib way.
  //   * start with all ones
  //   * for each byte: XOR it into the low 8 bits, then do 8 shift-right steps;
  //     whenever a 1 falls out of bit 0, XOR in the reflected polynomial
  //   * invert at the end
  // Result: FCS byte k (k = 0 is sent first) = result[8k+7 : 8k].
  // Check: ref_crc32("123456789") = 0xCBF43926 (the standard CRC-32 check value).
  // ---------------------------------------------------------------------------
  function automatic logic [31:0] ref_crc32(input bytes_t f);
    automatic logic [31:0] c = '1;
    foreach (f[i]) begin
      c ^= 32'(f[i]);                                       // byte into the low bits
      repeat (8) c = c[0] ? (c >> 1) ^ 32'hEDB8_8320 : (c >> 1);  // 8 bit steps
    end
    return ~c;                                              // final inversion
  endfunction

  // bitrev32: bit 0 <-> bit 31, bit 1 <-> bit 30, ...
  // The RTL's MSB-first register is exactly the bit-reverse of the reflected
  // register, which is how tb_crc32_d8 compares the two step by step.
  function automatic logic [31:0] bitrev32(input logic [31:0] x);
    for (int i = 0; i < 32; i++) bitrev32[i] = x[31-i];
  endfunction

  // ---------------------------------------------------------------------------
  // make_frame: an Ethernet frame as it appears on the wire AFTER the SFD.
  //
  //   | DA (6) | SA (6) | EtherType (2) | payload | pad 0x00 | FCS (4) |
  //
  //   da, sa   : MAC addresses; bits [47:40] are the FIRST byte on the wire
  //   et       : EtherType, high byte first (0x88B5 -> 0x88 then 0xB5)
  //   pad = 1  : add 0x00 bytes so DA..pad is at least 60 B (frame >= 64 B).
  //              This is what every real transmitter does.
  //   pad = 0  : do NOT pad, so the test can make illegal short frames (runts)
  //   bad_fcs  : flip one FCS bit, so the test can make damaged frames
  // ---------------------------------------------------------------------------
  function automatic bytes_t make_frame(input logic [47:0] da, input logic [47:0] sa,
                                        input logic [15:0] et, input bytes_t payload,
                                        input bit pad = 1, input bit bad_fcs = 0);
    bytes_t      f;
    logic [31:0] fcs;
    f = {};
    for (int i = 5; i >= 0; i--) f.push_back(da[8*i +: 8]); // DA, byte [47:40] first
    for (int i = 5; i >= 0; i--) f.push_back(sa[8*i +: 8]); // SA
    f.push_back(et[15:8]);                                  // EtherType high byte
    f.push_back(et[7:0]);                                   // EtherType low byte
    foreach (payload[i]) f.push_back(payload[i]);           // payload
    if (pad) while (f.size() < 60) f.push_back(8'h00);      // pad to 60 (+4 FCS = 64)
    fcs = ref_crc32(f);                                     // FCS over DA..pad
    if (bad_fcs) fcs ^= 32'h0000_0010;                      // damage one bit on purpose
    for (int k = 0; k < 4; k++) f.push_back(fcs[8*k +: 8]); // FCS, low byte first
    return f;
  endfunction

  // n random bytes
  function automatic bytes_t rand_bytes(input int n);
    bytes_t b;
    b = {};
    for (int i = 0; i < n; i++) b.push_back(8'($urandom));
    return b;
  endfunction

  // n bytes 0, 1, 2, ... (easy to recognise in a waveform)
  function automatic bytes_t count_bytes(input int n);
    bytes_t b;
    b = {};
    for (int i = 0; i < n; i++) b.push_back(8'(i));
    return b;
  endfunction

  // ---------------------------------------------------------------------------
  // to_dibits: RMII sends 2 bits per clock, least significant pair first.
  //   byte 0xD5 = 1101_0101 -> dibits 01, 01, 01, 11
  // ---------------------------------------------------------------------------
  function automatic void to_dibits(input bytes_t f, ref logic [1:0] d [$]);
    d = {};
    foreach (f[i]) for (int k = 0; k < 4; k++) d.push_back(f[i][2*k +: 2]);
  endfunction

  // hexdump: print bytes 16 per line, with the byte offset in front
  function automatic void hexdump(input string title, input bytes_t b);
    string line;
    $display("    %s (%0d bytes)", title, b.size());
    for (int i = 0; i < b.size(); i += 16) begin
      line = $sformatf("      %04h:", i);
      for (int j = i; j < i + 16 && j < b.size(); j++) line = {line, $sformatf(" %02h", b[j])};
      $display("%s", line);
    end
  endfunction

endpackage
