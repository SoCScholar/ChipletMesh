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

module ucie_d2d_link (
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
  output logic              link_err      // OR of unrecovered error flags (seq gap, overrun, replay full)
);

  // PHY wires, one set per direction
  logic              a2b_valid, b2a_valid;
  logic [PHY_W-1:0]  a2b_data,  b2a_data;
  logic [VC_NUM-1:0] a2b_cred,  b2a_cred;   // credits flowing back on each direction
  logic [CTL_W-1:0]  a2b_ctl,   b2a_ctl;    // ACK/NACK words, one per direction

  logic a_active, b_active;
  logic a_crc, a_seq, a_ovr, a_rpl, b_crc, b_seq, b_ovr, b_rpl;

  ucie_d2d_adapter u_a (
    .clk(clk), .rst_n(rst_n),
    .core_in_valid  (a_in_valid),
    .core_in_flit   (a_in_flit),
    .core_in_credit (a_in_credit),
    .core_out_valid (a_out_valid),
    .core_out_flit  (a_out_flit),
    .core_out_credit(a_out_credit),
    .phy_tx_valid   (a2b_valid),
    .phy_tx_data    (a2b_data),
    .phy_rx_valid   (b2a_valid),
    .phy_rx_data    (b2a_data),
    .phy_cred_tx    (a2b_cred),
    .phy_cred_rx    (b2a_cred),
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
    .core_in_credit (b_in_credit),
    .core_out_valid (b_out_valid),
    .core_out_flit  (b_out_flit),
    .core_out_credit(b_out_credit),
    .phy_tx_valid   (b2a_valid),
    .phy_tx_data    (b2a_data),
    .phy_rx_valid   (a2b_valid),
    .phy_rx_data    (a2b_data),
    .phy_cred_tx    (b2a_cred),
    .phy_cred_rx    (a2b_cred),
    .phy_ctl_tx     (b2a_ctl),
    .phy_ctl_rx     (a2b_ctl),
    .link_active    (b_active),
    .crc_error_sticky (b_crc),
    .seq_error_sticky (b_seq),
    .tx_overrun_sticky(b_ovr),
    .replay_full_sticky(b_rpl)
  );

  assign link_active = a_active && b_active;
  // CRC errors that were replayed successfully are not link errors; only
  // unrecovered sequence gaps, overruns and replay overflow are.
  assign link_err    = a_seq | a_ovr | a_rpl | b_seq | b_ovr | b_rpl;

endmodule : ucie_d2d_link
