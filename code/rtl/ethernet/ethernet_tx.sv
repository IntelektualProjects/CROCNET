module ethernet_tx #(
  parameter int unsigned BufBytes   = 512,   // TX half of the 1 KB buffer
  parameter int unsigned MinPayload = 46,    // pad short payloads up to this
  parameter int unsigned IfgClocks  = 48     // 96 bit times at 2 bits/clock
) (
  input  logic        clk_i,
  input  logic        rst_ni,

  // ---------------- Control (from eth_regs)
  input  logic        go_i,           // 1-clock pulse: CPU wrote TX_CMD.GO
  input  logic [9:0]  len_i,          // TX_LEN: payload bytes in TX_BUF
  input  logic [47:0] own_mac_i,      // goes in the source address field
  input  logic [47:0] peer_mac_i,     // goes in the destination address field
  input  logic [15:0] ethertype_i,
  output logic        busy_o,         // TX_BUSY: CPU must not change the TX buffer
  output logic        done_o,         // 1-clock pulse: finished (frame + gap), success or not
  output logic        ok_o,           // 1-clock pulse: frame sent completely
  output logic        err_o,          // 1-clock pulse: frame aborted (payload not ready in time)

  // ---------------- Payload words from eth_dma's read-ahead FIFO
  input  logic [31:0] word_i,         // next payload word, bytes in lanes 0..3
  input  logic        word_valid_i,   // word_i holds data
  output logic        word_pop_o,     // take word_i this clock

  // ---------------- To rmii.sv
  output logic [1:0]  tx_dibit_o,
  output logic        tx_en_o
);

  typedef enum logic [2:0] {
    S_IDLE, S_PREAMBLE, S_HEADER, S_DATA, S_FCS, S_GAP
  } state_e;

  state_e      state_q;
  logic [1:0]  dib_q;         // dibit of the current byte being sent (0..3)
  logic [9:0]  idx_q;         // byte number inside the current state
  logic [7:0]  cur_byte_q;    // byte on the wire right now
  logic [31:0] crc_q;         // CRC remainder
  logic [9:0]  len_q;         // payload bytes (latched at GO, max 512)
  logic [9:0]  data_len_q;    // payload + pad = max(len, 46)
  logic [31:0] word_q;        // current payload word (its bytes 1..3 are still to be sent)
  logic [5:0]  cnt_q;         // clock counter for FCS (16) and GAP (48)
  logic        aborted_q;     // this frame was cut short

  // ---------------------------------------------------------------------------
  // Header byte i: DA = peer, SA = own, then EtherType (high byte first)
  // ---------------------------------------------------------------------------
  function automatic logic [7:0] hdr_byte(input logic [9:0] i, input logic [47:0] own,
                                          input logic [47:0] peer, input logic [15:0] et);
    case (i[3:0])
      4'd0:  hdr_byte = peer[47:40];  4'd1:  hdr_byte = peer[39:32];
      4'd2:  hdr_byte = peer[31:24];  4'd3:  hdr_byte = peer[23:16];
      4'd4:  hdr_byte = peer[15:8];   4'd5:  hdr_byte = peer[7:0];
      4'd6:  hdr_byte = own[47:40];   4'd7:  hdr_byte = own[39:32];
      4'd8:  hdr_byte = own[31:24];   4'd9:  hdr_byte = own[23:16];
      4'd10: hdr_byte = own[15:8];    4'd11: hdr_byte = own[7:0];
      4'd12: hdr_byte = et[15:8];     default: hdr_byte = et[7:0];
    endcase
  endfunction

  // ---------------------------------------------------------------------------
  // Which byte comes next? Evaluated every clock, used on dibit 3.
  // ---------------------------------------------------------------------------
  state_e     nxt_state;
  logic [9:0] nxt_idx;
  logic [7:0] nxt_byte;
  logic       nxt_in_crc;    // nxt_byte is part of DA..pad (goes into the CRC)
  logic       nxt_new_word;  // nxt_byte is the first byte of a new payload word

  always_comb begin
    nxt_state    = state_q;
    nxt_idx      = idx_q + 10'd1;
    nxt_byte     = 8'h00;
    nxt_in_crc   = 1'b0;
    nxt_new_word = 1'b0;

    unique case (state_q)
      S_PREAMBLE: begin
        if (idx_q == 10'd7) begin                          // SFD done -> DA byte 0
          nxt_state  = S_HEADER;
          nxt_idx    = 10'd0;
          nxt_byte   = hdr_byte(10'd0, own_mac_i, peer_mac_i, ethertype_i);
          nxt_in_crc = 1'b1;
        end else begin
          nxt_byte   = (idx_q == 10'd6) ? 8'hD5 : 8'h55;   // 6 more 0x55, then SFD
        end
      end

      S_HEADER: begin
        nxt_in_crc = 1'b1;
        if (idx_q == 10'd13) begin                         // header done -> data byte 0
          nxt_state    = S_DATA;
          nxt_idx      = 10'd0;
          nxt_new_word = (len_q != 10'd0);
          nxt_byte     = (len_q != 10'd0) ? word_i[7:0] : 8'h00;
        end else begin
          nxt_byte  = hdr_byte(idx_q + 10'd1, own_mac_i, peer_mac_i, ethertype_i);
        end
      end

      S_DATA: begin
        if (nxt_idx == data_len_q) begin                   // last data/pad byte sent
          nxt_state = S_FCS;
        end else begin
          nxt_in_crc = 1'b1;
          // payload byte (lane 0 straight from the FIFO, lanes 1-3 from word_q),
          // or a 0x00 pad byte
          if (nxt_idx < len_q) begin
            nxt_new_word = (nxt_idx[1:0] == 2'd0);
            nxt_byte     = nxt_new_word ? word_i[7:0] : word_q[8*nxt_idx[1:0] +: 8];
          end
        end
      end

      default: ;
    endcase
  end

  // ---------------------------------------------------------------------------
  // Taking words from the FIFO: on the last dibit of a byte, if the next byte
  // starts a new word. No word there = underrun -> abort.
  // ---------------------------------------------------------------------------
  logic byte_end, need_word, underrun;
  assign byte_end   = (dib_q == 2'd3) &&
                      (state_q == S_PREAMBLE || state_q == S_HEADER || state_q == S_DATA);
  assign need_word  = byte_end && nxt_new_word;
  assign word_pop_o = need_word &&  word_valid_i;
  assign underrun   = need_word && !word_valid_i;

  // ---------------------------------------------------------------------------
  // Outputs to the pins
  // ---------------------------------------------------------------------------
  assign tx_en_o    = (state_q == S_PREAMBLE) || (state_q == S_HEADER) ||
                      (state_q == S_DATA)     || (state_q == S_FCS);
  // FCS: inverted CRC, bit 31 first. The first bit on the wire is dibit bit 0.
  assign tx_dibit_o = (state_q == S_FCS) ? ~{crc_q[30], crc_q[31]}
                                         : cur_byte_q[2*dib_q +: 2];
  assign busy_o     = (state_q != S_IDLE);

  // ---------------------------------------------------------------------------
  // Registers
  // ---------------------------------------------------------------------------
  logic [31:0] crc_with_nxt;
  crc32_d8 i_crc (.crc_i(crc_q), .data_i(nxt_byte), .crc_o(crc_with_nxt));

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      state_q    <= S_IDLE;
      dib_q      <= '0;
      idx_q      <= '0;
      cur_byte_q <= '0;
      crc_q      <= '1;
      len_q      <= '0;
      data_len_q <= '0;
      word_q     <= '0;
      cnt_q      <= '0;
      aborted_q  <= 1'b0;
      done_o     <= 1'b0;
      ok_o       <= 1'b0;
      err_o      <= 1'b0;
    end else begin
      done_o <= 1'b0;
      ok_o   <= 1'b0;
      err_o  <= 1'b0;
      if (word_pop_o) word_q <= word_i;            // keep the word for its bytes 1..3

      unique case (state_q)
        // ------------------------------------------------ wait for GO
        S_IDLE: if (go_i) begin
          state_q    <= S_PREAMBLE;
          idx_q      <= '0;
          dib_q      <= '0;
          cur_byte_q <= 8'h55;                     // first preamble byte
          crc_q      <= 32'hFFFF_FFFF;
          aborted_q  <= 1'b0;
          len_q      <= (len_i > 10'(BufBytes)) ? 10'(BufBytes) : len_i;
          data_len_q <= (len_i > 10'(BufBytes))   ? 10'(BufBytes)   :
                        (len_i < 10'(MinPayload)) ? 10'(MinPayload) : len_i;
        end

        // ------------------------------------------------ byte-by-byte states
        S_PREAMBLE, S_HEADER, S_DATA: begin
          dib_q <= dib_q + 2'd1;
          if (underrun) begin                      // payload not ready: abort frame
            state_q   <= S_GAP;
            cnt_q     <= '0;
            aborted_q <= 1'b1;
            err_o     <= 1'b1;
          end else if (dib_q == 2'd3) begin        // last dibit of this byte
            state_q    <= nxt_state;
            idx_q      <= nxt_idx;
            cur_byte_q <= nxt_byte;
            if (nxt_in_crc) crc_q <= crc_with_nxt; // CRC includes every DA..pad byte
            cnt_q      <= '0;
          end
        end

        // ------------------------------------------------ 32 FCS bits, 2 per clock
        S_FCS: begin
          crc_q <= {crc_q[29:0], 2'b00};
          cnt_q <= cnt_q + 6'd1;
          if (cnt_q == 6'd15) begin
            state_q <= S_GAP;
            cnt_q   <= '0;
          end
        end

        // ------------------------------------------------ inter-frame gap
        S_GAP: begin
          cnt_q <= cnt_q + 6'd1;
          if (cnt_q == 6'(IfgClocks - 1)) begin
            state_q <= S_IDLE;
            done_o  <= 1'b1;
            ok_o    <= !aborted_q;
          end
        end

        default: state_q <= S_IDLE;
      endcase
    end
  end

endmodule
