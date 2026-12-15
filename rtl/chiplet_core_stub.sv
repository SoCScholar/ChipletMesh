//==============================================================================
// chiplet_core_stub.sv
// Minimal traffic generator + sink standing in for a chiplet's compute core.
// Drives the router's LOCAL port so the mesh + D2D links can be exercised
// in simulation. Replace with a real core/IP's NoC network interface (NI).
//
//  - TX: respects the router's per-VC credits. A send is accepted only when
//    tx_ready[send_vc] is high; otherwise it is counted in tx_dropped.
//  - RX: always sinks flits and returns one credit per consumed flit on the
//    flit's VC, in the same cycle it is seen.
//==============================================================================
import pkg_noc_defs::*;

module chiplet_core_stub #(
  parameter int MY_X = 0,
  parameter int MY_Y = 0,
  parameter bit GEN_ENABLE = 1'b1   // 0 for a pure sink (e.g. memory chiplet)
) (
  input  logic clk,
  input  logic rst_n,

  // -------- traffic control (driven by testbench) --------
  input  logic [COORD_W-1:0]   dest_x,
  input  logic [COORD_W-1:0]   dest_y,
  input  logic                 send_pulse,     // request one injection this cycle
  input  logic [VC_W-1:0]      send_vc,
  input  logic [PAYLOAD_W-1:0] send_payload,
  output logic [VC_NUM-1:0]    tx_ready,       // per VC: a credit is available now
  output logic [31:0]          tx_dropped,     // send_pulse while no credit

  // -------- to/from local router port --------
  output logic                 loc_out_valid,
  output flit_t                loc_out_flit,
  input  logic [VC_NUM-1:0]    loc_out_credit, // router freed a slot in input L

  input  logic                 loc_in_valid,
  input  flit_t                loc_in_flit,
  output logic [VC_NUM-1:0]    loc_in_credit,  // consumed flit -> credit on its VC

  // -------- observation --------
  output logic [31:0]          rx_count,
  output logic [PAYLOAD_W-1:0] rx_xor,         // XOR of all received payloads
  output flit_t                last_rx_flit
);

  // Credits this stub holds for the router's local input port
  logic [CREDIT_W-1:0] tx_cred [VC_NUM];

  genvar gv;
  generate
    for (gv = 0; gv < VC_NUM; gv++) begin : g_ready
      assign tx_ready[gv] = (tx_cred[gv] != '0);
    end
  endgenerate

  logic fire;
  flit_t tx_flit;

  assign fire = GEN_ENABLE && send_pulse && tx_ready[send_vc];

  // Fields in flit_t declaration order: dest_x, dest_y, src_x, src_y, vc_id, ftype, payload.
  // A concatenation is used instead of a named assignment pattern, which
  // Icarus Verilog does not support on a continuous assignment.
  assign tx_flit = {dest_x, dest_y, COORD_W'(MY_X), COORD_W'(MY_Y),
                    send_vc, FLIT_SINGLE, send_payload};

  // -------- TX + credit bookkeeping --------
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      loc_out_valid <= 1'b0;
      loc_out_flit  <= '0;
      tx_dropped    <= '0;
      for (int v = 0; v < VC_NUM; v++)
        tx_cred[v] <= CREDIT_W'(VC_DEPTH_LOCAL);
    end else begin
      loc_out_valid <= fire;
      loc_out_flit  <= tx_flit;
      if (GEN_ENABLE && send_pulse && !tx_ready[send_vc])
        tx_dropped <= tx_dropped + 1'b1;

      for (int v = 0; v < VC_NUM; v++) begin
        if (fire && send_vc == v && !loc_out_credit[v])
          tx_cred[v] <= tx_cred[v] - 1'b1;
        else if (!(fire && send_vc == v) && loc_out_credit[v])
          tx_cred[v] <= tx_cred[v] + 1'b1;
      end
    end
  end

  // -------- RX: always sink, return one credit per flit on its VC --------
  generate
    for (gv = 0; gv < VC_NUM; gv++) begin : g_rx_cred
      assign loc_in_credit[gv] = loc_in_valid && (loc_in_flit.vc_id == VC_W'(gv));
    end
  endgenerate

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      rx_count     <= '0;
      rx_xor       <= '0;
      last_rx_flit <= '0;
    end else if (loc_in_valid) begin
      rx_count     <= rx_count + 1'b1;
      rx_xor       <= rx_xor ^ loc_in_flit.payload;
      last_rx_flit <= loc_in_flit;
    end
  end

endmodule : chiplet_core_stub
