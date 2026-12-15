//==============================================================================
// tb_d2d_replay.sv
// Error-injection test for the D2D replay (go-back-N ACK/NACK) path.
//
// Two ucie_d2d_adapter instances are cross-wired directly, the same way
// ucie_d2d_link does it, with errors injected on the PHY data wires:
//
//   Phase 1 (bit flips): selected words are corrupted in flight.
//     Expect: every flit delivered in order, exactly once, in both directions;
//             crc_error_sticky set on both sides;
//             seq_error_sticky and link_err clear;
//             more words on the wire than flits sent (replay happened).
//
//   Phase 2 (drop): one word is lost outright in the A->B direction.
//     Expect: every flit delivered in order, exactly once, in both directions;
//             seq_error_sticky set on B (a gap with no replay in progress);
//             link_err set (unrecovered sequence error);
//             no CRC errors.
//
// Traffic: A and B each send N flits, one offer every other cycle. The
// adapters have no router here, so credits are tied off and only the replay
// logic is exercised.
//
// Run from the project folder:
//   iverilog -g2012 -o sim_replay.out pkg_noc_defs.sv ucie_d2d_adapter.sv tb_d2d_replay.sv
//   vvp sim_replay.out
//==============================================================================
import pkg_noc_defs::*;

module tb_d2d_replay;

  localparam int N = 100;   // flits per direction per phase

  logic clk   = 1'b0;
  logic rst_n = 1'b0;
  always #5 clk = ~clk;     // 10 time units per cycle

  // ---------------- side A ----------------
  logic        a_in_valid = 1'b0;
  flit_t       a_in_flit;
  logic        a_out_valid;
  flit_t       a_out_flit;
  logic        a2b_valid;          // A's PHY TX (sent word valid)
  logic [PHY_W-1:0] a2b_data;      // A's PHY TX (sent word)
  logic        b2a_valid_rx;       // B->A word as received by A
  logic [PHY_W-1:0] b2a_data_rx;
  logic        a_active, a_crc, a_seq, a_ovr, a_rpl;

  // ---------------- side B ----------------
  logic        b_in_valid = 1'b0;
  flit_t       b_in_flit;
  logic        b_out_valid;
  flit_t       b_out_flit;
  logic        b2a_valid;          // B's PHY TX (sent word valid)
  logic [PHY_W-1:0] b2a_data;      // B's PHY TX (sent word)
  logic        a2b_valid_rx;       // A->B word as received by B
  logic [PHY_W-1:0] a2b_data_rx;
  logic        b_active, b_crc, b_seq, b_ovr, b_rpl;

  // ---------------- reverse control (not corrupted) ----------------
  logic [CTL_W-1:0] a2b_ctl, b2a_ctl;

  wire link_err = a_seq | a_ovr | a_rpl | b_seq | b_ovr | b_rpl;   // as in ucie_d2d_link

  // ---------------- error injection ----------------
  localparam logic [PHY_W-1:0] FLIP = PHY_W'(1) << 20;   // one bit, inside the flit
  int a2b_cnt = 0, b2a_cnt = 0;      // words sent on each wire so far
  int a2b_c0 = -1, a2b_c1 = -1, a2b_c2 = -1;   // a2b word indices to corrupt
  int b2a_c0 = -1;                               // b2a word index to corrupt
  int a2b_drop = -1;                             // a2b word index to drop
  logic a2b_hit, b2a_hit;

  assign a2b_hit      = a2b_valid && (a2b_cnt == a2b_c0 || a2b_cnt == a2b_c1 || a2b_cnt == a2b_c2);
  assign b2a_hit      = b2a_valid && (b2a_cnt == b2a_c0);
  assign a2b_valid_rx = a2b_valid && (a2b_cnt != a2b_drop);
  assign a2b_data_rx  = a2b_data ^ (a2b_hit ? FLIP : '0);
  assign b2a_valid_rx = b2a_valid;
  assign b2a_data_rx  = b2a_data ^ (b2a_hit ? FLIP : '0);

  always @(posedge clk) begin
    if (!rst_n) begin
      a2b_cnt <= 0;
      b2a_cnt <= 0;
    end else begin
      if (a2b_valid) a2b_cnt <= a2b_cnt + 1;
      if (b2a_valid) b2a_cnt <= b2a_cnt + 1;
    end
  end

  // ---------------- DUT: two adapters, cross-wired ----------------
  ucie_d2d_adapter u_a (
    .clk(clk), .rst_n(rst_n),
    .core_in_valid  (a_in_valid),
    .core_in_flit   (a_in_flit),
    .core_in_credit (),
    .core_out_valid (a_out_valid),
    .core_out_flit  (a_out_flit),
    .core_out_credit('0),
    .phy_tx_valid   (a2b_valid),
    .phy_tx_data    (a2b_data),
    .phy_rx_valid   (b2a_valid_rx),
    .phy_rx_data    (b2a_data_rx),
    .phy_cred_tx    (),
    .phy_cred_rx    ('0),
    .phy_ctl_tx     (a2b_ctl),
    .phy_ctl_rx     (b2a_ctl),
    .link_active    (a_active),
    .crc_error_sticky (a_crc),
    .seq_error_sticky (a_seq),
    .tx_overrun_sticky(a_ovr),
    .replay_full_sticky(a_rpl)
  );

  ucie_d2d_adapter u_b (
    .clk(clk), .rst_n(rst_n),
    .core_in_valid  (b_in_valid),
    .core_in_flit   (b_in_flit),
    .core_in_credit (),
    .core_out_valid (b_out_valid),
    .core_out_flit  (b_out_flit),
    .core_out_credit('0),
    .phy_tx_valid   (b2a_valid),
    .phy_tx_data    (b2a_data),
    .phy_rx_valid   (a2b_valid_rx),
    .phy_rx_data    (a2b_data_rx),
    .phy_cred_tx    (),
    .phy_cred_rx    ('0),
    .phy_ctl_tx     (b2a_ctl),
    .phy_ctl_rx     (a2b_ctl),
    .link_active    (b_active),
    .crc_error_sticky (b_crc),
    .seq_error_sticky (b_seq),
    .tx_overrun_sticky(b_ovr),
    .replay_full_sticky(b_rpl)
  );

  // ---------------- traffic ----------------
  int           a_sent = 0, b_sent = 0;   // offers accepted by the adapter
  int           tick   = 0;
  logic         run_en = 1'b0;

  // Payload of flit i sent by A / B
  function automatic logic [PAYLOAD_W-1:0] pay_a(input int i);
    return {64'hA0A0_0000_0000_0000, 64'(i)};
  endfunction
  function automatic logic [PAYLOAD_W-1:0] pay_b(input int i);
    return {64'hB0B0_0000_0000_0000, 64'(i)};
  endfunction

  // Offers are driven on negedge and accepted on the following posedge.
  // An offer is accepted whenever the link is active and the replay buffer
  // has room; the replay_full check below confirms it never filled.
  always @(negedge clk) begin
    tick = tick + 1;
    if (!run_en) begin
      a_sent       = 0;
      b_sent       = 0;
      a_in_valid   = 1'b0;
      b_in_valid   = 1'b0;
    end else begin
      if (a_in_valid) a_sent = a_sent + 1;
      if (b_in_valid) b_sent = b_sent + 1;
      a_in_valid   = rst_n && a_active && (a_sent < N) && tick[0];
      b_in_valid   = rst_n && b_active && (b_sent < N) && tick[0];
      a_in_flit.payload = pay_a(a_sent);
      b_in_flit.payload = pay_b(b_sent);
    end
  end

  // Receive capture (delivered flits, in order)
  logic [PAYLOAD_W-1:0] rx_at_b [0:4*N-1];   // A's flits seen by B
  logic [PAYLOAD_W-1:0] rx_at_a [0:4*N-1];   // B's flits seen by A
  int nb_rx = 0, na_rx = 0;

  always @(posedge clk) begin
    if (b_out_valid && nb_rx < 4*N) begin
      rx_at_b[nb_rx] = b_out_flit.payload;
      nb_rx = nb_rx + 1;
    end
    if (a_out_valid && na_rx < 4*N) begin
      rx_at_a[na_rx] = a_out_flit.payload;
      na_rx = na_rx + 1;
    end
  end

  // ---------------- test control ----------------
  int errors = 0;

  task automatic check(input bit ok, input string msg);
    if (ok) $display("[PASS] %s", msg);
    else begin
      $display("[FAIL] %s", msg);
      errors++;
    end
  endtask

  task automatic run_phase(input string name,
                           input int c_a0, input int c_a1, input int c_a2,
                           input int c_b0, input int drop);
    int waited;
    begin
      $display("\n[TB] ---- %s ----", name);
      run_en    = 1'b0;
      a2b_c0    = c_a0;
      a2b_c1    = c_a1;
      a2b_c2    = c_a2;
      b2a_c0    = c_b0;
      a2b_drop  = drop;

      rst_n = 1'b0;
      repeat (5) @(posedge clk);
      nb_rx = 0;
      na_rx = 0;
      rst_n = 1'b1;

      waited = 0;
      while (!(a_active && b_active) && waited < 1000) begin
        @(posedge clk);
        waited++;
      end
      run_en = 1'b1;

      waited = 0;
      while (!(nb_rx == N && na_rx == N) && waited < 5000) begin
        @(posedge clk);
        waited++;
      end
      repeat (20) @(posedge clk);   // let any trailing ACKs settle
      run_en = 1'b0;

      $display("[TB] words on wire: A->B %0d, B->A %0d (flits per direction %0d)",
               a2b_cnt, b2a_cnt, N);

      // Delivery: count, order and content, both directions
      check(nb_rx == N && na_rx == N,
            $sformatf("%s: all %0d flits delivered each way (B got %0d, A got %0d)",
                      name, N, nb_rx, na_rx));
      begin : data_chk
        int bad_ab, bad_ba;
        bad_ab = 0;
        bad_ba = 0;
        for (int i = 0; i < N; i++) begin
          if (rx_at_b[i] !== pay_a(i)) bad_ab++;
          if (rx_at_a[i] !== pay_b(i)) bad_ba++;
        end
        check(bad_ab == 0, $sformatf("%s: A->B flits in order and intact (%0d mismatches)", name, bad_ab));
        check(bad_ba == 0, $sformatf("%s: B->A flits in order and intact (%0d mismatches)", name, bad_ba));
      end
      check(a_ovr == 1'b0 && b_ovr == 1'b0, $sformatf("%s: no training overrun", name));
      check(a_rpl == 1'b0 && b_rpl == 1'b0, $sformatf("%s: replay buffer never full", name));
      check(a2b_cnt + b2a_cnt > 2*N, $sformatf("%s: replay happened (retransmitted words on wire)", name));
    end
  endtask

  initial begin
    // Phase 1: bit flips. Words 10 and 11 on A->B (consecutive), 40 on A->B,
    // and word 15 on B->A. Each must be caught by CRC and replayed.
    run_phase("Phase 1: CRC errors (bit flips)", 10, 11, 40, 15, -1);
    check(a_crc == 1'b1 && b_crc == 1'b1, "Phase 1: CRC errors flagged on both sides");
    check(a_seq == 1'b0 && b_seq == 1'b0, "Phase 1: no unrecovered sequence error");
    check(link_err == 1'b0, "Phase 1: link_err clear (CRC errors were recovered)");

    // Phase 2: word 60 on A->B is lost outright (never reaches B).
    run_phase("Phase 2: dropped word", -1, -1, -1, -1, 60);
    check(b_seq == 1'b1, "Phase 2: sequence gap flagged on B");
    check(a_crc == 1'b0 && b_crc == 1'b0, "Phase 2: no CRC errors");
    check(link_err == 1'b1, "Phase 2: link_err set (unrecovered sequence error)");

    if (errors == 0)
      $display("\n=== D2D REPLAY TESTS PASSED ===");
    else
      $display("\n=== %0d D2D REPLAY CHECK(S) FAILED ===", errors);
    $finish;
  end

  // safety timeout
  initial begin
    #2000000;
    $display("[TB] TIMEOUT");
    $finish;
  end

endmodule : tb_d2d_replay
