module crc32_d8 #(
  parameter logic [31:0] POLY = 32'h04C1_1DB7    // IEEE 802.3 generator polynomial
) (
  input  logic [31:0] crc_i,   // remainder so far
  input  logic [7:0]  data_i,  // next byte (bit 0 is first on the wire)
  output logic [31:0] crc_o    // remainder after dividing in this byte
);

  always_comb begin
    logic [31:0] c;
    logic        fb;
    c = crc_i;
    for (int i = 0; i < 8; i++) begin
      fb = c[31] ^ data_i[i];            // bit leaving the top, mixed with the data bit
      c  = {c[30:0], 1'b0};              // shift up
      if (fb) c = c ^ POLY;              // XOR in the divisor
    end
    crc_o = c;
  end

endmodule
