//==============================================================================
// mesh_top.sv
// Top-level chiplet SoC: MESH_Y rows x MESH_X columns mesh NoC (default 2 x 4 = 8 chiplets).
// Every inter-chiplet edge is a ucie_d2d_link (two D2D adapters cross-wired
// through the bump interface), giving each edge UCIe-style framing/CRC/
// sequence checking and VC-tagged credit flow control on top of the router's
// own credit flow control.
//
//        Y=0:  (0,0)-(1,0)-(2,0)-(3,0)
//                |     |     |     |
//        Y=1:  (0,1)-(1,1)-(2,1)-(3,1)
//
// Testbench hooks (hierarchical access, see tb_mesh_noc.sv):
//   dbg_send / dbg_vc / dbg_dest_x / dbg_dest_y / dbg_payload : drive injection
//   dbg_tx_ready / dbg_rx_cnt / dbg_rx_xor / dbg_last_rx / dbg_tx_dropped : observe
//==============================================================================
import pkg_noc_defs::*;

module mesh_top (
  input  logic clk,
  input  logic rst_n,
  output logic mesh_err          // any router overflow or D2D link error
);

  localparam int NUM_EW = (MESH_X-1) * MESH_Y;   // E-W links
  localparam int NUM_NS = MESH_X * (MESH_Y-1);   // N-S links

  // -----------------------------------------------------------------
  // Interconnect nets (wire: multiple bit-level drivers are legal here)
  // -----------------------------------------------------------------
  wire [NUM_PORTS-1:0]           r_in_valid  [MESH_X][MESH_Y];
  wire [NUM_PORTS*FLIT_BITS-1:0] r_in_flit   [MESH_X][MESH_Y];
  wire [CRED_VEC_W-1:0]          r_in_credit [MESH_X][MESH_Y];
  wire [NUM_PORTS-1:0]           r_out_valid [MESH_X][MESH_Y];
  wire [NUM_PORTS*FLIT_BITS-1:0] r_out_flit  [MESH_X][MESH_Y];
  wire [CRED_VEC_W-1:0]          r_out_credit[MESH_X][MESH_Y];
  wire [MESH_X*MESH_Y-1:0]       r_ovf;
  wire [NUM_EW+NUM_NS-1:0]       link_err;
  wire [NUM_EW+NUM_NS-1:0]       link_ctl_err;   // recovered control-word errors (observed by testbenches)
  wire [NUM_EW+NUM_NS-1:0]       link_gap_rec;   // recovered sequence gaps (observed by testbenches)
  wire [NUM_EW+NUM_NS-1:0]       link_rto;       // recovered retry timeouts (observed by testbenches)

  genvar gx, gy;

  // -----------------------------------------------------------------
  // Routers
  // -----------------------------------------------------------------
  generate
    for (gx = 0; gx < MESH_X; gx++) begin : g_col
      for (gy = 0; gy < MESH_Y; gy++) begin : g_row
        router_xy #(.X_COORD(gx), .Y_COORD(gy)) u_router (
          .clk            (clk),
          .rst_n          (rst_n),
          .in_valid_flat  (r_in_valid [gx][gy]),
          .in_flit_flat   (r_in_flit  [gx][gy]),
          .in_credit_flat (r_in_credit[gx][gy]),
          .out_valid_flat (r_out_valid [gx][gy]),
          .out_flit_flat  (r_out_flit  [gx][gy]),
          .out_credit_flat(r_out_credit[gx][gy]),
          .overflow_sticky(r_ovf[gx*MESH_Y+gy])
        );
      end
    end
  endgenerate

  // -----------------------------------------------------------------
  // Local ports: chiplet core stubs
  // -----------------------------------------------------------------
  logic                 dbg_send     [MESH_X][MESH_Y];
  logic [VC_W-1:0]      dbg_vc       [MESH_X][MESH_Y];
  logic [COORD_W-1:0]   dbg_dest_x   [MESH_X][MESH_Y];
  logic [COORD_W-1:0]   dbg_dest_y   [MESH_X][MESH_Y];
  logic [PAYLOAD_W-1:0] dbg_payload  [MESH_X][MESH_Y];
  logic [VC_NUM-1:0]    dbg_tx_ready [MESH_X][MESH_Y];
  logic [31:0]          dbg_tx_dropped [MESH_X][MESH_Y];
  logic [31:0]          dbg_rx_cnt   [MESH_X][MESH_Y];
  logic [PAYLOAD_W-1:0] dbg_rx_xor   [MESH_X][MESH_Y];
  flit_t                dbg_last_rx  [MESH_X][MESH_Y];

  generate
    for (gx = 0; gx < MESH_X; gx++) begin : g_ccol
      for (gy = 0; gy < MESH_Y; gy++) begin : g_crow
        chiplet_core_stub #(.MY_X(gx), .MY_Y(gy)) u_core (
          .clk            (clk),
          .rst_n          (rst_n),
          .dest_x         (dbg_dest_x [gx][gy]),
          .dest_y         (dbg_dest_y [gx][gy]),
          .send_pulse     (dbg_send   [gx][gy]),
          .send_vc        (dbg_vc     [gx][gy]),
          .send_payload   (dbg_payload[gx][gy]),
          .tx_ready       (dbg_tx_ready  [gx][gy]),
          .tx_dropped     (dbg_tx_dropped[gx][gy]),
          .loc_out_valid  (r_in_valid [gx][gy][PORT_L]),
          .loc_out_flit   (r_in_flit  [gx][gy][PORT_L*FLIT_BITS +: FLIT_BITS]),
          .loc_out_credit (r_in_credit[gx][gy][PORT_L*VC_NUM +: VC_NUM]),
          .loc_in_valid   (r_out_valid[gx][gy][PORT_L]),
          .loc_in_flit    (flit_t'(r_out_flit[gx][gy][PORT_L*FLIT_BITS +: FLIT_BITS])),
          .loc_in_credit  (r_out_credit[gx][gy][PORT_L*VC_NUM +: VC_NUM]),
          .rx_count       (dbg_rx_cnt [gx][gy]),
          .rx_xor         (dbg_rx_xor [gx][gy]),
          .last_rx_flit   (dbg_last_rx[gx][gy])
        );
      end
    end
  endgenerate

  // -----------------------------------------------------------------
  // Boundary tie-offs: router ports with no neighbour
  // -----------------------------------------------------------------
  generate
    for (gx = 0; gx < MESH_X; gx++) begin : g_tie_col
      for (gy = 0; gy < MESH_Y; gy++) begin : g_tie_row
        if (gx == 0) begin : g_tie_w
          assign r_in_valid[gx][gy][PORT_W]                       = 1'b0;
          assign r_in_flit[gx][gy][PORT_W*FLIT_BITS +: FLIT_BITS] = '0;
          assign r_out_credit[gx][gy][PORT_W*VC_NUM +: VC_NUM]    = '0;
        end
        if (gx == MESH_X-1) begin : g_tie_e
          assign r_in_valid[gx][gy][PORT_E]                       = 1'b0;
          assign r_in_flit[gx][gy][PORT_E*FLIT_BITS +: FLIT_BITS] = '0;
          assign r_out_credit[gx][gy][PORT_E*VC_NUM +: VC_NUM]    = '0;
        end
        if (gy == 0) begin : g_tie_n
          assign r_in_valid[gx][gy][PORT_N]                       = 1'b0;
          assign r_in_flit[gx][gy][PORT_N*FLIT_BITS +: FLIT_BITS] = '0;
          assign r_out_credit[gx][gy][PORT_N*VC_NUM +: VC_NUM]    = '0;
        end
        if (gy == MESH_Y-1) begin : g_tie_s
          assign r_in_valid[gx][gy][PORT_S]                       = 1'b0;
          assign r_in_flit[gx][gy][PORT_S*FLIT_BITS +: FLIT_BITS] = '0;
          assign r_out_credit[gx][gy][PORT_S*VC_NUM +: VC_NUM]    = '0;
        end
      end
    end
  endgenerate

  // -----------------------------------------------------------------
  // East-West links: (gx,gy) East port <-> (gx+1,gy) West port
  // -----------------------------------------------------------------
  generate
    for (gx = 0; gx < MESH_X-1; gx++) begin : g_ew_col
      for (gy = 0; gy < MESH_Y; gy++) begin : g_ew_row
        ucie_d2d_link u_ew (
          .clk(clk), .rst_n(rst_n),
          .a_in_valid  (r_out_valid [gx][gy][PORT_E]),
          .a_in_flit   (flit_t'(r_out_flit[gx][gy][PORT_E*FLIT_BITS +: FLIT_BITS])),
          .a_in_credit (r_out_credit[gx][gy][PORT_E*VC_NUM +: VC_NUM]),
          .a_out_valid (r_in_valid [gx][gy][PORT_E]),
          .a_out_flit  (r_in_flit  [gx][gy][PORT_E*FLIT_BITS +: FLIT_BITS]),
          .a_out_credit(r_in_credit[gx][gy][PORT_E*VC_NUM +: VC_NUM]),
          .b_in_valid  (r_out_valid [gx+1][gy][PORT_W]),
          .b_in_flit   (flit_t'(r_out_flit[gx+1][gy][PORT_W*FLIT_BITS +: FLIT_BITS])),
          .b_in_credit (r_out_credit[gx+1][gy][PORT_W*VC_NUM +: VC_NUM]),
          .b_out_valid (r_in_valid [gx+1][gy][PORT_W]),
          .b_out_flit  (r_in_flit  [gx+1][gy][PORT_W*FLIT_BITS +: FLIT_BITS]),
          .b_out_credit(r_in_credit[gx+1][gy][PORT_W*VC_NUM +: VC_NUM]),
          .link_active (),
          .link_err    (link_err[gx*MESH_Y+gy]),
          .link_ctl_err(link_ctl_err[gx*MESH_Y+gy]),
          .link_rto    (link_rto[gx*MESH_Y+gy]),
          .link_gap_recovered(link_gap_rec[gx*MESH_Y+gy])
        );
      end
    end
  endgenerate

  // -----------------------------------------------------------------
  // North-South links: (gx,gy) South port <-> (gx,gy+1) North port
  // (+Y is South, so the South port of row gy faces row gy+1)
  // -----------------------------------------------------------------
  generate
    for (gx = 0; gx < MESH_X; gx++) begin : g_ns_col
      for (gy = 0; gy < MESH_Y-1; gy++) begin : g_ns_row
        ucie_d2d_link u_ns (
          .clk(clk), .rst_n(rst_n),
          .a_in_valid  (r_out_valid [gx][gy][PORT_S]),
          .a_in_flit   (flit_t'(r_out_flit[gx][gy][PORT_S*FLIT_BITS +: FLIT_BITS])),
          .a_in_credit (r_out_credit[gx][gy][PORT_S*VC_NUM +: VC_NUM]),
          .a_out_valid (r_in_valid [gx][gy][PORT_S]),
          .a_out_flit  (r_in_flit  [gx][gy][PORT_S*FLIT_BITS +: FLIT_BITS]),
          .a_out_credit(r_in_credit[gx][gy][PORT_S*VC_NUM +: VC_NUM]),
          .b_in_valid  (r_out_valid [gx][gy+1][PORT_N]),
          .b_in_flit   (flit_t'(r_out_flit[gx][gy+1][PORT_N*FLIT_BITS +: FLIT_BITS])),
          .b_in_credit (r_out_credit[gx][gy+1][PORT_N*VC_NUM +: VC_NUM]),
          .b_out_valid (r_in_valid [gx][gy+1][PORT_N]),
          .b_out_flit  (r_in_flit  [gx][gy+1][PORT_N*FLIT_BITS +: FLIT_BITS]),
          .b_out_credit(r_in_credit[gx][gy+1][PORT_N*VC_NUM +: VC_NUM]),
          .link_active (),
          .link_err    (link_err[NUM_EW + gx*(MESH_Y-1) + gy]),
          .link_ctl_err(link_ctl_err[NUM_EW + gx*(MESH_Y-1) + gy]),
          .link_rto    (link_rto[NUM_EW + gx*(MESH_Y-1) + gy]),
          .link_gap_recovered(link_gap_rec[NUM_EW + gx*(MESH_Y-1) + gy])
        );
      end
    end
  endgenerate

  // -----------------------------------------------------------------
  // Global error summary
  // -----------------------------------------------------------------
  assign mesh_err = (|r_ovf) | (|link_err);

endmodule : mesh_top
