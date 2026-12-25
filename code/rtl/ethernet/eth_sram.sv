// eth_sram: drop-in replacement for the flow's tc_sram, used only by eth_buf.
//
// Same ports, parameters and timing as tc_sram (synchronous read, 1-cycle
// latency, byte-enable writes). One difference: the memory array is written
// from a clock-only process, so rst_ni no longer touches the 2 x (BufBytes*8)
// storage flops or their write-enable logic. Only the read-data register is
// reset. Packet data never needs a reset value: firmware writes the TX
// buffer before GO, and RX data is only read after RX_VALID.
//
// Supports NumPorts = 1 (all eth_buf needs).
module eth_sram #(
  parameter int unsigned NumWords  = 128,
  parameter int unsigned DataWidth = 32,
  parameter int unsigned ByteWidth = 8,
  parameter int unsigned NumPorts  = 1,
  // DEPENDENT PARAMETERS, DO NOT OVERWRITE!
  parameter int unsigned AddrWidth = (NumWords > 1) ? $clog2(NumWords) : 1,
  parameter int unsigned BeWidth   = (DataWidth + ByteWidth - 1) / ByteWidth,
  parameter type         addr_t    = logic [AddrWidth-1:0],
  parameter type         data_t    = logic [DataWidth-1:0],
  parameter type         be_t      = logic [BeWidth-1:0]
) (
  input  logic                               clk_i,
  input  logic                               rst_ni,
  input  logic  [NumPorts-1:0]               req_i,
  input  logic  [NumPorts-1:0]               we_i,
  input  addr_t [NumPorts-1:0]               addr_i,
  input  data_t [NumPorts-1:0]               wdata_i,
  input  be_t   [NumPorts-1:0]               be_i,
  output logic  [0:NumPorts-1][DataWidth-1:0] rdata_o
);

  logic [DataWidth-1:0] mem [0:NumWords-1];
  logic [DataWidth-1:0] rdata_q;

  // Storage: clock only, no reset.
  always_ff @(posedge clk_i) begin
    if (req_i[0] && we_i[0]) begin
      for (int b = 0; b < BeWidth; b++) begin
        if (be_i[0][b]) begin
          mem[addr_i[0]][b*ByteWidth +: ByteWidth] <= wdata_i[0][b*ByteWidth +: ByteWidth];
        end
      end
    end
  end

  // Read register: reset, so rdata_o is 0 (not X) out of reset, as in tc_sram.
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      rdata_q <= '0;
    end else if (req_i[0] && !we_i[0]) begin
      rdata_q <= mem[addr_i[0]];
    end
  end

  assign rdata_o[0] = rdata_q;

endmodule
