// COPY of the WPI180D flow's rtl/tc_sram.sv, ONLY for running this repo's
// testbenches stand-alone. Do not add it to the flow's file lists: the flow
// already has the original.
//
// Simple replacement for tc_sram that does NOT rely on IHP macros.
// Synchronous read, one-cycle latency, bit-level write masking.
// Memory: NumWords words, each DataWidth bits wide.
module tc_sram #(
  parameter int unsigned NumWords     = 128,
  parameter int unsigned DataWidth    = 32,
  parameter int unsigned ByteWidth    = 8,
  parameter int unsigned NumPorts     = 1,
  parameter int unsigned Latency      = 1,
  parameter              SimInit      = "none",
  parameter bit          PrintSimCfg  = 1'b0,
  parameter              ImplKey      = "none",
  // DEPENDENT PARAMETERS, DO NOT OVERWRITE!
  parameter int unsigned AddrWidth = (NumWords > 1) ? $clog2(NumWords) : 1,
  parameter int unsigned BeWidth   = (DataWidth + ByteWidth - 1) / ByteWidth,
  parameter type         addr_t    = logic [AddrWidth-1:0],
  parameter type         data_t    = logic [DataWidth-1:0],
  parameter type         be_t      = logic [BeWidth-1:0]
) (
  input  logic                 clk_i,
  input  logic                 rst_ni,
  input  logic  [NumPorts-1:0] req_i,
  input  logic  [NumPorts-1:0] we_i,
  input  addr_t  [NumPorts-1:0] addr_i,
  input  data_t  [NumPorts-1:0] wdata_i,
  input  be_t    [NumPorts-1:0] be_i,
  output logic [0:NumPorts-1][DataWidth-1:0] rdata_o
);
  logic [DataWidth-1:0] mem [0:NumWords-1];
  logic [0:NumPorts-1][DataWidth-1:0] rdata_q;
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      for (int p = 0; p < NumPorts; p++) begin
        rdata_q[p] <= '0;
      end
    end else begin
      for (int p = 0; p < NumPorts; p++) begin
        if (req_i[p]) begin
          if (we_i[p]) begin
            for (int b = 0; b < DataWidth; b++) begin
              if (be_i[p][b/ByteWidth]) begin
                mem[addr_i[p]][b] <= wdata_i[p][b];
              end
            end
          end else begin
            rdata_q[p] <= mem[addr_i[p]];
          end
        end
      end
    end
  end
  assign rdata_o = rdata_q;
endmodule
