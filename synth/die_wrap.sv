//==============================================================================
// die_wrap.sv  (synthesis only, not used in simulation)
// One chiplet die as the network sees it: one router plus one D2D adapter per
// existing neighbour. A direction without a neighbour is tied off exactly as
// mesh_2x4_top.sv does it, so the synthesis tool can remove the logic that can
// never be used. The core stub is NOT included (it is test-bench traffic).
//
// Port ids follow pkg_noc_defs: L=0, N=1, S=2, E=3, W=4.
// 2x4 mesh: corner dies have two neighbours, inner dies have three.
//==============================================================================
import pkg_noc_defs::*;

module die_wrap #(
  parameter int X_COORD = 1,
  parameter int Y_COORD = 0,
  parameter bit HAS_N = 1'b0,
  parameter bit HAS_S = 1'b1,
  parameter bit HAS_E = 1'b1,
  parameter bit HAS_W = 1'b1
) (
  input  logic clk,
  input  logic rst_n,

  // local port, core side
  input  logic                  core_tx_valid,
  input  logic [FLIT_BITS-1:0]  core_tx_flit,
  output logic [VC_NUM-1:0]     core_tx_credit,
  output logic                  core_rx_valid,
  output logic [FLIT_BITS-1:0]  core_rx_flit,
  input  logic [VC_NUM-1:0]     core_rx_credit,

  // bump side, one bundle per direction (index 1..4 = N,S,E,W; index 0 unused)
  output logic [4:0]              phy_tx_valid,
  output logic [5*PHY_W-1:0]      phy_tx_data,
  input  logic [4:0]              phy_rx_valid,
  input  logic [5*PHY_W-1:0]      phy_rx_data,
  output logic [5*VC_NUM-1:0]     phy_cred_tx,
  input  logic [5*VC_NUM-1:0]     phy_cred_rx,
  output logic [5*CTL_W-1:0]      phy_ctl_tx,
  input  logic [5*CTL_W-1:0]      phy_ctl_rx,
  output logic [4:0]              link_err
);

  localparam bit [4:0] HAS = {HAS_W, HAS_E, HAS_S, HAS_N, 1'b1};

  logic [NUM_PORTS-1:0]            r_in_valid,  r_out_valid;
  logic [NUM_PORTS*FLIT_BITS-1:0]  r_in_flit,   r_out_flit;
  logic [CRED_VEC_W-1:0]           r_in_credit, r_out_credit;
  logic                            r_ovf;

  router_xy #(.X_COORD(X_COORD), .Y_COORD(Y_COORD)) u_router (
    .clk(clk), .rst_n(rst_n),
    .in_valid_flat(r_in_valid),   .in_flit_flat(r_in_flit),   .in_credit_flat(r_in_credit),
    .out_valid_flat(r_out_valid), .out_flit_flat(r_out_flit), .out_credit_flat(r_out_credit),
    .overflow_sticky(r_ovf)
  );

  // local port
  assign r_in_valid[0]                    = core_tx_valid;
  assign r_in_flit[0 +: FLIT_BITS]        = core_tx_flit;
  assign core_tx_credit                   = r_in_credit[0 +: VC_NUM];
  assign core_rx_valid                    = r_out_valid[0];
  assign core_rx_flit                     = r_out_flit[0 +: FLIT_BITS];
  assign r_out_credit[0 +: VC_NUM]        = core_rx_credit;

  genvar p;
  generate
    for (p = 1; p < NUM_PORTS; p++) begin : g_dir
      if (HAS[p]) begin : g_link
        logic                a_active, a_crc, a_seq, a_ovr, a_rpl;
        logic [FLIT_BITS-1:0] rx_flit_w;
        ucie_d2d_adapter u_adapter (
          .clk(clk), .rst_n(rst_n),
          .core_in_valid  (r_out_valid[p]),
          .core_in_flit   (r_out_flit[p*FLIT_BITS +: FLIT_BITS]),
          .core_in_credit (r_out_credit[p*VC_NUM +: VC_NUM]),
          .core_out_valid (r_in_valid[p]),
          .core_out_flit  (rx_flit_w),
          .core_out_credit(r_in_credit[p*VC_NUM +: VC_NUM]),
          .phy_tx_valid   (phy_tx_valid[p]),
          .phy_tx_data    (phy_tx_data[p*PHY_W +: PHY_W]),
          .phy_rx_valid   (phy_rx_valid[p]),
          .phy_rx_data    (phy_rx_data[p*PHY_W +: PHY_W]),
          .phy_cred_tx    (phy_cred_tx[p*VC_NUM +: VC_NUM]),
          .phy_cred_rx    (phy_cred_rx[p*VC_NUM +: VC_NUM]),
          .phy_ctl_tx     (phy_ctl_tx[p*CTL_W +: CTL_W]),
          .phy_ctl_rx     (phy_ctl_rx[p*CTL_W +: CTL_W]),
          .link_active    (a_active),
          .crc_error_sticky (a_crc),
          .seq_error_sticky (a_seq),
          .tx_overrun_sticky(a_ovr),
          .replay_full_sticky(a_rpl)
        );
        assign r_in_flit[p*FLIT_BITS +: FLIT_BITS] = rx_flit_w;
        assign link_err[p] = a_seq | a_ovr | a_rpl;
      end else begin : g_tie
        assign r_in_valid[p]                      = 1'b0;
        assign r_in_flit[p*FLIT_BITS +: FLIT_BITS] = '0;
        assign r_out_credit[p*VC_NUM +: VC_NUM]   = '0;
        assign phy_tx_valid[p]                    = 1'b0;
        assign phy_tx_data[p*PHY_W +: PHY_W]      = '0;
        assign phy_cred_tx[p*VC_NUM +: VC_NUM]    = '0;
        assign phy_ctl_tx[p*CTL_W +: CTL_W]       = '0;
        assign link_err[p]                        = 1'b0;
      end
    end
  endgenerate
  assign phy_tx_valid[0]                 = 1'b0;
  assign phy_tx_data[0 +: PHY_W]         = '0;
  assign phy_cred_tx[0 +: VC_NUM]        = '0;
  assign phy_ctl_tx[0 +: CTL_W]          = '0;
  assign link_err[0]                     = r_ovf;
endmodule : die_wrap
