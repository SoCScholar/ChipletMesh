//==============================================================================
// ucie_d2d_link.sv
// One physical chiplet-to-chiplet link: two ucie_d2d_adapter instances
// (one on each die) cross-wired through the bump interface. Each direction
// carries a PHY_W-bit data bus plus a VC-tagged credit bus flowing back.
//
// Side "a" and side "b" are symmetric; the top level decides which router
// port is on which side.
//==============================================================================
import pkg_noc_defs::*;

module ucie_d2d_link #(
  // Extra cycles per direction on every wire of the link (data, credits and
  // ACK/NACK words). 0 adds no registers. Models SerDes and trace delay.
  parameter int EXTRA_DELAY = D2D_DELAY
) (
  input  logic clk,
  input  logic rst_n,

  // -------- Side A router port --------
  input  logic              a_in_valid,
  input  flit_t             a_in_flit,
  output logic [VC_NUM-1:0] a_in_credit,
  output logic              a_out_valid,
  output flit_t             a_out_flit,
  input  logic [VC_NUM-1:0] a_out_credit,

  // -------- Side B router port --------
  input  logic              b_in_valid,
  input  flit_t             b_in_flit,
  output logic [VC_NUM-1:0] b_in_credit,
  output logic              b_out_valid,
  output flit_t             b_out_flit,
  input  logic [VC_NUM-1:0] b_out_credit,

  // -------- Status --------
  output logic              link_active,
  output logic              link_err,     // unrecovered: gap open now, overrun, replay full, bad credit word
  output logic              link_ctl_err, // a control word failed its CRC on either side (recovered)
  output logic              link_rto,     // the retry timer fired on either side (recovered)
  output logic              link_gap_recovered // a sequence gap was seen and repaired by replay on either side
);

  // PHY wires leaving each adapter (tx) and arriving at each adapter (rx).
  // With EXTRA_DELAY = 0 the rx wires are the tx wires of the other side.
  logic              a2b_valid, b2a_valid;
  logic [PHY_W-1:0]  a2b_data,  b2a_data;
  logic [CRED_PHY_W-1:0] a2b_cred,  b2a_cred;   // credits flowing back on each direction
  logic [CTL_W-1:0]  a2b_ctl,   b2a_ctl;    // ACK/NACK words, one per direction

  logic              a2b_valid_r, b2a_valid_r;
  logic [PHY_W-1:0]  a2b_data_r,  b2a_data_r;
  logic [CRED_PHY_W-1:0] a2b_cred_r,  b2a_cred_r;
  logic [CTL_W-1:0]  a2b_ctl_r,   b2a_ctl_r;

  localparam int BUN_W = 1 + PHY_W + CRED_PHY_W + CTL_W;

  generate
    if (EXTRA_DELAY == 0) begin : g_nodelay
      assign {a2b_valid_r, a2b_data_r, a2b_cred_r, a2b_ctl_r} = {a2b_valid, a2b_data, a2b_cred, a2b_ctl};
      assign {b2a_valid_r, b2a_data_r, b2a_cred_r, b2a_ctl_r} = {b2a_valid, b2a_data, b2a_cred, b2a_ctl};
    end else begin : g_delay
      // One shift register per direction, EXTRA_DELAY stages deep.
      logic [BUN_W-1:0] sh_ab [EXTRA_DELAY];
      logic [BUN_W-1:0] sh_ba [EXTRA_DELAY];
      always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
          for (int i = 0; i < EXTRA_DELAY; i++) begin
            sh_ab[i] <= '0;
            sh_ba[i] <= '0;
          end
        end else begin
          sh_ab[0] <= {a2b_valid, a2b_data, a2b_cred, a2b_ctl};
          sh_ba[0] <= {b2a_valid, b2a_data, b2a_cred, b2a_ctl};
          for (int i = 1; i < EXTRA_DELAY; i++) begin
            sh_ab[i] <= sh_ab[i-1];
            sh_ba[i] <= sh_ba[i-1];
          end
        end
      end
      assign {a2b_valid_r, a2b_data_r, a2b_cred_r, a2b_ctl_r} = sh_ab[EXTRA_DELAY-1];
      assign {b2a_valid_r, b2a_data_r, b2a_cred_r, b2a_ctl_r} = sh_ba[EXTRA_DELAY-1];
    end
  endgenerate

  logic a_active, b_active;
  logic a_crc, a_seq, a_ovr, a_rpl, a_cte, a_rto, a_gap, a_rec, a_cre;
  logic b_crc, b_seq, b_ovr, b_rpl, b_cte, b_rto, b_gap, b_rec, b_cre;

  // The retry timeout must exceed the round trip: 2 * EXTRA_DELAY plus the
  // adapter pipeline (about 8 cycles). 64 cycles of margin on top.
  localparam int RTO = 64 + 2 * EXTRA_DELAY;

  ucie_d2d_adapter #(.RTO_CYCLES(RTO)) u_a (
    .clk(clk), .rst_n(rst_n),
    .core_in_valid  (a_in_valid),
    .core_in_flit   (a_in_flit),
    .core_in_credit (a_in_credit),
    .core_out_valid (a_out_valid),
    .core_out_flit  (a_out_flit),
    .core_out_credit(a_out_credit),
    .phy_tx_valid   (a2b_valid),
    .phy_tx_data    (a2b_data),
    .phy_rx_valid   (b2a_valid_r),
    .phy_rx_data    (b2a_data_r),
    .phy_cred_tx    (a2b_cred),
    .phy_cred_rx    (b2a_cred_r),
    .phy_ctl_tx     (a2b_ctl),
    .phy_ctl_rx     (b2a_ctl_r),
    .link_active    (a_active),
    .crc_error_sticky (a_crc),
    .seq_error_sticky (a_seq),
    .tx_overrun_sticky(a_ovr),
    .replay_full_sticky(a_rpl),
    .ctl_error_sticky(a_cte),
    .timeout_sticky  (a_rto),
    .seq_gap_open    (a_gap),
    .seq_recovered_sticky(a_rec),
    .cred_error_sticky(a_cre)
  );

  ucie_d2d_adapter #(.RTO_CYCLES(RTO)) u_b (
    .clk(clk), .rst_n(rst_n),
    .core_in_valid  (b_in_valid),
    .core_in_flit   (b_in_flit),
    .core_in_credit (b_in_credit),
    .core_out_valid (b_out_valid),
    .core_out_flit  (b_out_flit),
    .core_out_credit(b_out_credit),
    .phy_tx_valid   (b2a_valid),
    .phy_tx_data    (b2a_data),
    .phy_rx_valid   (a2b_valid_r),
    .phy_rx_data    (a2b_data_r),
    .phy_cred_tx    (b2a_cred),
    .phy_cred_rx    (a2b_cred_r),
    .phy_ctl_tx     (b2a_ctl),
    .phy_ctl_rx     (a2b_ctl_r),
    .link_active    (b_active),
    .crc_error_sticky (b_crc),
    .seq_error_sticky (b_seq),
    .tx_overrun_sticky(b_ovr),
    .replay_full_sticky(b_rpl),
    .ctl_error_sticky(b_cte),
    .timeout_sticky  (b_rto),
    .seq_gap_open    (b_gap),
    .seq_recovered_sticky(b_rec),
    .cred_error_sticky(b_cre)
  );

  assign link_active = a_active && b_active;
  // CRC errors and sequence gaps that replay has repaired are not link errors. link_err is high while a
  // gap is open, and stays high after an overrun, a full replay buffer or a corrupted credit word.
  assign link_err    = a_gap | a_ovr | a_rpl | a_cre | b_gap | b_ovr | b_rpl | b_cre;
  assign link_gap_recovered = a_rec | b_rec;
  assign link_ctl_err = a_cte | b_cte;   // recovered: the word was ignored
  assign link_rto     = a_rto | b_rto;   // recovered: TX went back and resent

endmodule : ucie_d2d_link
