// Ethernet RX FSM and dibit translator

module ethernet_rx #(
        parameter int unsigned buffer = 512,    // RX half of 1KB
        parameter int unsigned minpayload = 46  // from IEEE spec and Wikipedia
) (
        input logic clk,
        input logic rst_n,

        // dibit stream from rmii.sv (already decoded from the pins)
        input logic rx_valid,
        input logic [1:0] rx_data,
        input logic rx_err,
        input logic rx_eof,

        // configuration pins (from ethernet_regs)
        input logic rx_enable,
        input logic [47:0] chip_mac_addr,
        input logic [47:0] source_mac_addr,
        input logic [15:0] ethertype,
        input logic full_buffer,    // RX_VALID = 1, so CPU owns the rx buffer

        // output write to buffer
        output logic wr_o,
        output logic [8:0] wr_idx,
        output logic [7:0] wr_byte,

        // frame results (1 clk cycle pulses to ethernet_regs)
        output logic        commit_o,       // good frame is in the buffer
        output logic [9:0]  commit_len_o,   // its payload length (valid with commit_o)
        output logic        drop_crc_o,     // FCS wrong
        output logic        drop_filter_o,  // frame to be dropped (DA / SA / EtherType)
        output logic        drop_ovf_o,     // for us, but CPU has not popped the last one
        output logic        drop_len_o,     // < 64 B, or > 530 B
        output logic        drop_err_o      // PHY RX_ER, or frame ended in the middle of a byte
);

localparam logic [31:0] CrcResidue = 32'hC704_DD7B;


typedef enum logic [2:0] {
    S_WAIT,      // line waiting for a preamble
    S_SYNC,      // inside the preamble, waiting for start frame delimiter
    S_HEADER,    // receiving + checking DA, SA, EtherType (14 bytes)
    S_PAYLOAD,   // receiving payload + FCS straight into the buffer
    S_CHECK,     // frame ended: final checks, 1 clock output
    S_DROP       // not keeping this frame: wait for it to end
} state_e;

state_e current, next; //state definitions

// dibit logic
logic [1:0] current_dib; // index of current dibit
logic [7:0] sh_current;   // byte being assembled
logic [3:0] header_byte_idx; // header byte index
logic [31:0] crc_left;   // crc remainder
logic [9:0] byte_counter;   // bytes after the header, FCS included (0..516)

// ---------------------------------------------------------------------------
// Byte assembly. Dibits arrive LSB-pair first, so each new dibit goes in at
// the top and the older ones move down; after 4 dibits the byte is complete.
//   dibit 0 -> bits [1:0], dibit 1 -> [3:2], dibit 2 -> [5:4], dibit 3 -> [7:6]
// ---------------------------------------------------------------------------

logic [7:0] cur_byte;      // the byte including this clock's dibit
logic byte_done;           // cur_byte is complete this clock (flag)

assign cur_byte  = {rx_data, sh_current[7:2]};
assign byte_done = rx_valid && (current_dib == 2'd3) && (current == S_HEADER || current == S_PAYLOAD);

// CRC with cur_byte divided in (pure XOR logic, used when byte_done)
logic [31:0] crc_next;
crc32_d8 i_crc (.crc_i(crc_left), .data_i(cur_byte), .crc_o(crc_next));


// Header byte we expect at position i. MAC byte 0 is bits [47:40]. the EtherType is sent high byte first.

function automatic logic [7:0] hdr_byte(input logic [3:0] i, input logic [47:0] own,
                                          input logic [47:0] peer, input logic [15:0] et);
  case (i)
      4'd0:  hdr_byte = own[47:40];   4'd1:  hdr_byte = own[39:32];
      4'd2:  hdr_byte = own[31:24];   4'd3:  hdr_byte = own[23:16];
      4'd4:  hdr_byte = own[15:8];    4'd5:  hdr_byte = own[7:0];
      4'd6:  hdr_byte = peer[47:40];  4'd7:  hdr_byte = peer[39:32];
      4'd8:  hdr_byte = peer[31:24];  4'd9:  hdr_byte = peer[23:16];
      4'd10: hdr_byte = peer[15:8];   4'd11: hdr_byte = peer[7:0];
      4'd12: hdr_byte = et[15:8];     default: hdr_byte = et[7:0];
  endcase
endfunction

// build the header we are looking for
logic hdr_match;
assign hdr_match = (cur_byte == hdr_byte(header_byte_idx, chip_mac_addr, source_mac_addr, ethertype));

// Next State Logic + State Activity
always_comb begin
    next       = current;
    commit_o      = 1'b0;
    drop_crc_o    = 1'b0;
    drop_filter_o = 1'b0;
    drop_ovf_o    = 1'b0;
    drop_len_o    = 1'b0;
    drop_err_o    = 1'b0;

    unique case (current)
      // The PHY may show 00 dibits for a few clocks before the preamble.
      // The first 01 means preamble. Anything else means we started listening
      // in the middle of a frame: ignore that frame.
      S_WAIT: if (rx_valid) begin
        if (rx_err) begin
                next = S_DROP;
                drop_err_o = 1'b1;
        end
        else if (rx_data == 2'b01)
                next = S_SYNC;
        else if (rx_data != 2'b00)
                next = S_DROP;
      end

      // Preamble is 01 01 01 ...; the SFD (0xD5) is 01 01 01 11. The first 11
      // marks the end of the SFD: the next dibit is bit 0 of the first DA byte.
      S_SYNC: begin
        if (rx_eof)
                next = S_WAIT;
        else if (rx_valid) begin
          if (rx_err) begin
                next = S_DROP;
                drop_err_o = 1'b1;
                end
          else if (rx_data == 2'b11)
                next = rx_enable ? S_HEADER : S_DROP;
          else if (rx_data != 2'b01)
                next = S_DROP;
        end
      end

      // Each header byte is compared the clock it completes. First mismatch = drop
      // After byte 13, the frame is stored as long as CPU has released the buffer (RX_VALID = 0).
      S_HEADER: begin
        if (rx_eof) begin
                next = S_WAIT;
                drop_len_o = 1'b1;
        end
        else if (rx_err) begin
                next = S_DROP;
                drop_err_o = 1'b1;
        end
        else if (byte_done) begin
          if (!hdr_match) begin
                next = S_DROP;
                drop_filter_o = 1'b1;
                end
          else if (header_byte_idx == 4'd13) begin
            if (full_buffer) begin        // if CPU hasn't released buffer, then drop frame
                next = S_DROP;
                drop_ovf_o = 1'b1;
                end
            else next = S_PAYLOAD;
          end
        end
      end

      // Bytes go straight to memory. If a 517th payload  byte would be written, the frame is too long for the buffer.
      S_PAYLOAD: begin
        if (rx_eof)
                next = S_CHECK;
        else if (rx_err) begin
                next = S_DROP;
                drop_err_o = 1'b1;
        end
        else if (byte_done && byte_counter == 10'(buffer + 4))
                begin next = S_DROP; drop_len_o = 1'b1; end
      end

      // The clock cycle after payload of frame stored, everything is in registers.
      S_CHECK: begin
        next = S_WAIT;
        if (current_dib != 2'd0)                         drop_err_o = 1'b1; // stopped mid-byte
        else if (byte_counter < 10'(minpayload + 4))   drop_len_o = 1'b1; // < 64 B frame (counter includes FCS)
        else if (crc_left != CrcResidue)              drop_crc_o = 1'b1; // damaged
        else                                       commit_o   = 1'b1; // keep it
      end

      S_DROP: if (rx_eof) next = S_WAIT;

      default: next = S_WAIT;
    endcase
  end

  assign commit_len_o = byte_counter - 10'd4; //everything after header minus FCS

 always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        current <= S_WAIT;
        current_dib <= '0;
        sh_current <= '0;
        header_byte_idx <= '0;
        crc_left <= '1;
        byte_counter <= '0;
        wr_o <= 1'b0;
        wr_idx <= '0;
        wr_byte <= '0;
    end
    else begin
      current <= next;
      wr_o <= 1'b0;        // write strobe is a 1-clock pulse

      // SFD just ended: start a fresh frame
      if (current == S_SYNC && next == S_HEADER) begin
        current_dib <= '0;
        header_byte_idx <= '0;
        crc_left <= 32'hFFFF_FFFF;
        byte_counter <= '0;
      end

      // Shift dibits into the byte assembler
      if ((current == S_HEADER || current == S_PAYLOAD) && rx_valid) begin
        sh_current <= cur_byte;
        current_dib <= current_dib + 2'd1;
      end

      // A whole byte arrived
      if (byte_done) begin
        crc_left <= crc_next; // every byte DA..FCS goes into the CRC

        if (current == S_HEADER) begin
          header_byte_idx <= header_byte_idx + 4'd1;
        end else if (next == S_PAYLOAD) begin
          // Store every byte, FCS included. Bytes 512..515 have no room and are
          // simply not written (they are still in the CRC). The FCS bytes of a
          // shorter frame land after the payload, beyond RX_LEN, where the CPU
          // never looks.
          if (byte_counter < 10'(buffer)) begin
            wr_o <= 1'b1;
            wr_idx <= byte_counter[8:0];
            wr_byte <= cur_byte;
          end
          byte_counter <= byte_counter + 10'd1;
        end
      end
    end
  end

endmodule
