#!/usr/bin/env python3
# =============================================================================
# mutate.py  --  Proves the testbenches catch bugs ("mutation testing")
# -----------------------------------------------------------------------------
# A testbench that passes is only worth something if it would FAIL on broken
# RTL. This script makes a copy of the RTL, plants ONE deliberate bug in it
# (a "mutant"), runs the testbench responsible for that block, and expects
# "*** FAIL". It does that for every bug in the list below, one at a time.
#
#   python3 mutate.py                 run all mutants (Verilator)
#   python3 mutate.py rx_runt_off     run only the mutants whose name contains this
#
# Output: one line per mutant: CAUGHT (testbench failed, good) or MISSED
# (testbench still passed: the testbench has a hole). Your real RTL is never
# touched; mutants live in /tmp/eth_mutants.
# =============================================================================
import os, re, shutil, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
RTL = next(p for p in [os.path.join(HERE, "..", "rtl", "ethernet"), os.path.join(HERE, "..", "rtl")]
           if os.path.exists(os.path.join(p, "eth_top.sv")))
WORK = "/tmp/eth_mutants"

# (name, file, original text, mutated text, testbench that must catch it)
MUTANTS = [
  # ---- crc32_d8
  ("crc_poly_bit",      "crc32_d8.sv",    "parameter logic [31:0] POLY = 32'h04C1_1DB7", "parameter logic [31:0] POLY = 32'h04C1_1DB6", "tb_crc32_d8"),
  ("crc_bit_order",     "crc32_d8.sv",    "c[31] ^ data_i[i]", "c[31] ^ data_i[7-i]", "tb_crc32_d8"),
  # ---- rmii
  ("rmii_txd_idle_01",    "rmii.sv",        "rmii_txd   <= tx_en ? tx_data : 2'b00;", "rmii_txd   <= tx_en ? tx_data : 2'b01;", "tb_rmii"),
  ("rmii_eof_one_low",  "rmii.sv",        "assign rx_eof   = in_frame_q & ~crs_b & ~crs_a;", "assign rx_eof   = in_frame_q & ~crs_b;", "tb_rmii"),
  ("rmii_err_ungated",  "rmii.sv",        "assign rx_err   = rx_valid & er_b;", "assign rx_err   = er_b;", "tb_rmii"),
  ("rmii_no_lookahead", "rmii.sv",        "assign rx_valid = crs_b | (in_frame_q & crs_a);", "assign rx_valid = crs_b;", "tb_rmii"),
  # ---- ethernet_rx
  ("rx_runt_off",       "ethernet_rx.sv", "byte_counter < 10'(minpayload + 4)", "byte_counter < 10'(minpayload)", "tb_ethernet_rx"),
  ("rx_residue",        "ethernet_rx.sv", "32'hC704_DD7B", "32'hC704_DD7A", "tb_ethernet_rx"),
  ("rx_sa_last_byte",   "ethernet_rx.sv", "4'd11: hdr_byte = peer[7:0];", "4'd11: hdr_byte = cur_byte;", "tb_ethernet_rx"),
  ("rx_write_past_buf", "ethernet_rx.sv", "if (byte_counter < 10'(buffer)) begin", "if (byte_counter <= 10'(buffer)) begin", "tb_ethernet_rx"),
  ("rx_len_off_by_one", "ethernet_rx.sv", "assign commit_len_o = byte_counter - 10'd4;", "assign commit_len_o = byte_counter - 10'd3;", "tb_ethernet_rx"),
  ("rx_ignore_full",    "ethernet_rx.sv", "if (full_buffer) begin", "if (1'b0) begin", "tb_ethernet_rx"),
  ("rx_too_long",       "ethernet_rx.sv", "byte_counter == 10'(buffer + 4)", "byte_counter == 10'(buffer + 5)", "tb_ethernet_rx"),
  ("rx_midbyte_ok",     "ethernet_rx.sv", "if (current_dib != 2'd0)", "if (1'b0)", "tb_ethernet_rx"),
  # ---- ethernet_tx
  ("tx_pad_45",         "ethernet_tx.sv", "MinPayload = 46", "MinPayload = 45", "tb_ethernet_tx"),
  ("tx_fcs_order",      "ethernet_tx.sv", "~{crc_q[30], crc_q[31]}", "~{crc_q[31], crc_q[30]}", "tb_ethernet_tx"),
  ("tx_gap_short",      "ethernet_tx.sv", "IfgClocks  = 48", "IfgClocks  = 40", "tb_ethernet_tx"),
  ("tx_no_clamp",       "ethernet_tx.sv", "data_len_q <= (len_i > 10'(BufBytes))   ? 10'(BufBytes)   :", "data_len_q <=", "tb_ethernet_tx"),
  ("tx_sa_da_swapped",  "ethernet_tx.sv", "4'd0:  hdr_byte = peer[47:40];", "4'd0:  hdr_byte = own[47:40];", "tb_ethernet_tx"),
  ("tx_no_abort",       "ethernet_tx.sv", "if (underrun) begin", "if (1'b0) begin", "tb_ethernet_tx"),
  # ---- eth_buf
  ("buf_write_at_go",   "eth_buf.sv",     "!tx_busy_i && !tx_start_i;", "!tx_busy_i;", "tb_eth_buf"),
  ("buf_no_range",      "eth_buf.sv",     "assign in_range = ({1'b0, cpu_addr_i[8:2]} < 8'(Words));", "assign in_range = 1'b1;", "tb_eth_buf"),
  ("buf_rx_lane",       "eth_buf.sv",     ".be_i    ( 4'b0001 << rx_idx_i[1:0] ),", ".be_i    ( 4'b1000 >> rx_idx_i[1:0] ),", "tb_eth_buf"),
  ("buf_valid_early",   "eth_buf.sv",     "feed_valid_q <= 1'b0;            // next word arrives next clock", "feed_valid_q <= 1'b1;", "tb_eth_buf"),
  ("buf_rx_while_cpu",  "eth_buf.sv",     "assign rxm_we   = !rx_valid_i;", "assign rxm_we   = rx_wr_i;", "tb_eth_buf"),
  # ---- eth_regs
  ("regs_w1c_wrong",    "eth_regs.sv",    "irq_status_q <= irq_status_q & ~obi_wdata_i[3:0];", "irq_status_q <= obi_wdata_i[3:0];", "tb_eth_regs"),
  ("regs_no_saturate",  "eth_regs.sv",    "return (c == 16'hFFFF) ? c : c + 16'd1;", "return c + 16'd1;", "tb_eth_regs"),
  ("regs_go_when_busy", "eth_regs.sv",    "obi_wdata_i[0] && !tx_busy_i;", "obi_wdata_i[0];", "tb_eth_regs"),
  ("regs_clr_no_be",    "eth_regs.sv",    "(off == CTRL) && obi_be_i[1] && obi_wdata_i[8];", "(off == CTRL) && obi_wdata_i[8];", "tb_eth_regs"),
  ("regs_irq_no_mask",  "eth_regs.sv",    "assign irq_o       = |(irq_status_q & irq_en_q);", "assign irq_o       = |irq_status_q;", "tb_eth_regs"),
  ("regs_rvalid_reads", "eth_regs.sv",    "rvalid_q    <= obi_req_i;", "rvalid_q    <= obi_req_i & ~obi_we_i;", "tb_eth_regs"),
  ("regs_id_wrong",     "eth_regs.sv",    "32'hE574_0001", "32'hE574_0002", "tb_eth_regs"),
  # ---- whole port (system testbench)
  ("top_rx_buf_size",   "eth_top.sv",     "ethernet_rx #(.buffer(BufBytes))", "ethernet_rx #(.buffer(BufBytes/2))", "tb_eth_top"),
  ("top_full_unwired",  "eth_top.sv",     ".full_buffer     ( rx_valid          ),", ".full_buffer     ( 1'b0              ),", "tb_eth_top"),
  ("top_wrapper_rvalid",  "croc_eth.sv",    "assign obi_rsp_o.rvalid       = rvalid;", "assign obi_rsp_o.rvalid       = gnt;", "tb_eth_top"),
]

def run(tb, rtl):
    obj = os.path.join(WORK, "obj_" + tb)
    shutil.rmtree(obj, ignore_errors=True)
    tcs = os.path.join(rtl, "eth_sram.sv")
    files = {"tb_crc32_d8": ["crc32_d8.sv"], "tb_rmii": ["rmii.sv"],
             "tb_ethernet_rx": ["crc32_d8.sv", "ethernet_rx.sv"], "tb_ethernet_tx": ["crc32_d8.sv", "ethernet_tx.sv"],
             "tb_eth_buf": ["eth_buf.sv"], "tb_eth_regs": ["eth_regs.sv"],
             "tb_eth_top": ["crc32_d8.sv", "rmii.sv", "ethernet_rx.sv", "ethernet_tx.sv", "eth_buf.sv",
                            "eth_regs.sv", "eth_top.sv", "croc_eth.sv"]}[tb]
    srcs = [os.path.join(HERE, "tb_eth_pkg.sv")]
    if tb in ("tb_eth_buf", "tb_eth_top"): srcs.append(tcs)
    srcs += [os.path.join(rtl, f) for f in files] + [os.path.join(HERE, tb + ".sv")]
    b = subprocess.run(["verilator", "--binary", "--timing", "-Wno-fatal", "-Wno-lint", "-Wno-style",
                        "-GBUF=256", "--top-module", tb, *srcs, "--Mdir", obj, "-o", tb],
                       capture_output=True, text=True)
    if b.returncode != 0:
        return "BUILD-FAIL"
    r = subprocess.run([os.path.join(obj, tb)], capture_output=True, text=True, cwd=WORK, timeout=1800)
    out = r.stdout + r.stderr
    if "*** PASS" in out: return "PASS"
    if "*** FAIL" in out: return "FAIL"
    return "NO-RESULT"

def main():
    pick = sys.argv[1] if len(sys.argv) > 1 else ""
    os.makedirs(WORK, exist_ok=True)
    caught = missed = 0
    for name, f, a, b, tb in MUTANTS:
        if pick not in name: continue
        mut = os.path.join(WORK, "rtl_" + name)
        shutil.rmtree(mut, ignore_errors=True)
        shutil.copytree(RTL, mut)
        src = open(os.path.join(mut, f)).read()
        if src.count(a) != 1:
            print(f"  {name:20s} SKIPPED (pattern found {src.count(a)} times in {f})"); continue
        open(os.path.join(mut, f), "w").write(src.replace(a, b))
        res = run(tb, mut)
        ok = res in ("FAIL", "NO-RESULT")
        caught += ok; missed += not ok
        print(f"  {name:20s} {f:15s} -> {tb:15s} {'CAUGHT' if ok else 'MISSED'} ({res})", flush=True)
    print(f"*** mutants caught: {caught}, missed: {missed} ***")

if __name__ == "__main__":
    main()
