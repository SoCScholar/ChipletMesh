//==============================================================================
// router_xy.sv
// 5-port (L,N,S,E,W) virtual-channel mesh router.
//
//  - Dimension-order (XY) routing, single-flit packets (deadlock-free on a
//    mesh without extra VCs for that purpose).
//  - Per-input, per-VC FIFOs (VC_DEPTH deep).
//  - Credit-based flow control, VC-tagged end to end:
//      * a credit is returned upstream on in_credit_flat[port*VC_NUM+vc]
//        in the cycle a flit leaves input FIFO (port, vc);
//      * the router keeps one credit counter per (output port, VC), which
//        is decremented on every flit sent on that VC and incremented on
//        every credit received from downstream on that same VC.
//  - Round-robin switch allocation. Each output port accepts at most one
//    flit per cycle, and each input port feeds at most one flit per cycle
//    into the crossbar.
//  - Registered output stage (one flit/cycle/port throughput).
//==============================================================================
import pkg_noc_defs::*;

module router_xy #(
  parameter int X_COORD = 0,
  parameter int Y_COORD = 0
) (
  input  logic clk,
  input  logic rst_n,

  // Input side (flattened to packed vectors so the port list is simulator-
  // friendly; unpacked copies are used internally).
  input  logic [NUM_PORTS-1:0]            in_valid_flat,
  input  logic [NUM_PORTS*FLIT_BITS-1:0]  in_flit_flat,
  output logic [CRED_VEC_W-1:0]           in_credit_flat,   // [port*VC_NUM+vc]

  // Output side
  output logic [NUM_PORTS-1:0]            out_valid_flat,
  output logic [NUM_PORTS*FLIT_BITS-1:0]  out_flit_flat,
  input  logic [CRED_VEC_W-1:0]           out_credit_flat,  // [port*VC_NUM+vc]

  // Sticky: a flit arrived into a full VC FIFO. Never set when the credit
  // protocol is respected.
  output logic                            overflow_sticky
);

  localparam int PTR_W = $clog2(VC_DEPTH);

  // -----------------------------------------------------------------
  // Port shim
  // -----------------------------------------------------------------
  logic [FLIT_BITS-1:0] in_flit  [NUM_PORTS];
  logic [VC_W-1:0] in_vc    [NUM_PORTS];
  logic            out_valid[NUM_PORTS];
  logic [FLIT_BITS-1:0] out_flit [NUM_PORTS];

  genvar gp, gv;
  generate
    for (gp = 0; gp < NUM_PORTS; gp++) begin : g_shim
      flit_t in_flit_r;   // scalar copy: avoids array-index + member-select
      assign in_flit_r = flit_t'(in_flit_flat[gp*FLIT_BITS +: FLIT_BITS]);
      assign in_flit[gp] = in_flit_flat[gp*FLIT_BITS +: FLIT_BITS];
      assign in_vc[gp]   = in_flit_r.vc_id;

      assign out_valid_flat[gp] = out_valid[gp];
      assign out_flit_flat[gp*FLIT_BITS +: FLIT_BITS] = out_flit[gp];
    end
  endgenerate

  // -----------------------------------------------------------------
  // State
  // -----------------------------------------------------------------
  // FIFO storage as one flat array of packed words, index (port*VC_NUM+vc)*VC_DEPTH+slot.
  // Same behaviour as flit_t fifo[NUM_PORTS][VC_NUM][VC_DEPTH]; this form is also
  // understood by Yosys's built-in SystemVerilog reader.
  logic [FLIT_BITS-1:0] fifo   [NUM_PORTS*VC_NUM*VC_DEPTH];
  logic [PTR_W-1:0]    wr_ptr [NUM_PORTS][VC_NUM];
  logic [PTR_W-1:0]    rd_ptr [NUM_PORTS][VC_NUM];
  logic [CREDIT_W-1:0] occ    [NUM_PORTS][VC_NUM];  // flits stored
  logic [CREDIT_W-1:0] dn_cred[NUM_PORTS][VC_NUM];  // credits for downstream
  logic [2:0]          rr_ptr [NUM_PORTS];          // round-robin pointer per output

  // -----------------------------------------------------------------
  // Routing function (dimension-order XY)
  // -----------------------------------------------------------------
  function automatic port_e route_xy(input logic [FLIT_BITS-1:0] fb);
    int dx, dy;
    flit_t f;
    begin
      f  = flit_t'(fb);
      dx = int'(f.dest_x) - X_COORD;
      dy = int'(f.dest_y) - Y_COORD;
      if (dx == 0 && dy == 0) route_xy = PORT_L;
      else if (dx > 0)        route_xy = PORT_E;
      else if (dx < 0)        route_xy = PORT_W;
      else if (dy > 0)        route_xy = PORT_S;   // +Y is South
      else                    route_xy = PORT_N;
    end
  endfunction

  // -----------------------------------------------------------------
  // Combinational: arrivals, head-of-line flits, switch allocation
  // -----------------------------------------------------------------
  logic  arrive [NUM_PORTS][VC_NUM];   // flit arriving into FIFO (p,v) this cycle
  logic  push   [NUM_PORTS][VC_NUM];   // arrival actually stored (not overflow)
  logic  pop    [NUM_PORTS][VC_NUM];   // head flit of FIFO (p,v) granted this cycle
  logic  hol_valid [NUM_PORTS][VC_NUM];
  logic [FLIT_BITS-1:0] hol_flit  [NUM_PORTS][VC_NUM];
  port_e hol_dest  [NUM_PORTS][VC_NUM];

  logic  win_valid [NUM_PORTS];        // per output port
  int    win_ip    [NUM_PORTS];
  int    win_vc    [NUM_PORTS];
  logic  in_busy   [NUM_PORTS];        // input port already feeding the crossbar
  int    cand_ip;

  always_comb begin
    for (int p = 0; p < NUM_PORTS; p++)
      for (int v = 0; v < VC_NUM; v++) begin
        arrive[p][v]    = in_valid_flat[p] && (in_vc[p] == VC_W'(v));
        push[p][v]      = arrive[p][v] && (occ[p][v] != CREDIT_W'(VC_DEPTH));
        hol_valid[p][v] = (occ[p][v] != '0);
        hol_flit[p][v]  = fifo[(p*VC_NUM+v)*VC_DEPTH + int'(rd_ptr[p][v])];
        hol_dest[p][v]  = route_xy(hol_flit[p][v]);
      end
  end

  always_comb begin
    for (int p = 0; p < NUM_PORTS; p++) in_busy[p] = 1'b0;

    for (int op = 0; op < NUM_PORTS; op++) begin
      win_valid[op] = 1'b0;
      win_ip[op]    = 0;
      win_vc[op]    = 0;
      // round-robin over input ports starting at rr_ptr[op]
      for (int k = 0; k < NUM_PORTS; k++) begin
        cand_ip = (int'(rr_ptr[op]) + k) % NUM_PORTS;
        for (int cv = 0; cv < VC_NUM; cv++) begin
          if (!win_valid[op] && !in_busy[cand_ip] &&
              hol_valid[cand_ip][cv] &&
              (hol_dest[cand_ip][cv] == port_e'(op)) &&
              (dn_cred[op][cv] != '0)) begin
            win_valid[op] = 1'b1;
            win_ip[op]    = cand_ip;
            win_vc[op]    = cv;
          end
        end
      end
      if (win_valid[op]) in_busy[win_ip[op]] = 1'b1;
    end
  end

  // Each (port,vc) FIFO is a candidate for exactly one output port (the one
  // its head flit routes to), so it is popped at most once per cycle.
  always_comb begin
    for (int p = 0; p < NUM_PORTS; p++)
      for (int v = 0; v < VC_NUM; v++)
        pop[p][v] = 1'b0;
    for (int op = 0; op < NUM_PORTS; op++)
      if (win_valid[op]) pop[win_ip[op]][win_vc[op]] = 1'b1;
  end

  // Credit back to upstream for every slot freed this cycle
  generate
    for (gp = 0; gp < NUM_PORTS; gp++) begin : g_in_cred
      for (gv = 0; gv < VC_NUM; gv++) begin : g_v
        assign in_credit_flat[gp*VC_NUM+gv] = pop[gp][gv];
      end
    end
  endgenerate

  // -----------------------------------------------------------------
  // Sequential state
  // -----------------------------------------------------------------
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      overflow_sticky <= 1'b0;
      for (int p = 0; p < NUM_PORTS; p++) begin
        out_valid[p] <= 1'b0;
        out_flit[p]  <= '0;
        rr_ptr[p]    <= '0;
        for (int v = 0; v < VC_NUM; v++) begin
          occ[p][v]     <= '0;
          wr_ptr[p][v]  <= '0;
          rd_ptr[p][v]  <= '0;
          dn_cred[p][v] <= CREDIT_W'(VC_DEPTH);
        end
      end
    end else begin
      // Input FIFOs
      for (int p = 0; p < NUM_PORTS; p++)
        for (int v = 0; v < VC_NUM; v++) begin
          if (arrive[p][v] && !push[p][v])
            overflow_sticky <= 1'b1;
          if (push[p][v]) begin
            fifo[(p*VC_NUM+v)*VC_DEPTH + int'(wr_ptr[p][v])] <= in_flit[p];
            wr_ptr[p][v] <= wr_ptr[p][v] + 1'b1;
          end
          if (pop[p][v])
            rd_ptr[p][v] <= rd_ptr[p][v] + 1'b1;
          if (push[p][v] && !pop[p][v])
            occ[p][v] <= occ[p][v] + 1'b1;
          else if (!push[p][v] && pop[p][v])
            occ[p][v] <= occ[p][v] - 1'b1;
        end

      // Output register stage
      for (int op = 0; op < NUM_PORTS; op++) begin
        out_valid[op] <= win_valid[op];
        if (win_valid[op]) begin
          out_flit[op] <= hol_flit[win_ip[op]][win_vc[op]];
          rr_ptr[op]   <= 3'((win_ip[op] + 1) % NUM_PORTS);
        end
      end

      // Downstream credit counters, per (output port, VC)
      for (int op = 0; op < NUM_PORTS; op++)
        for (int v = 0; v < VC_NUM; v++) begin
          if (win_valid[op] && win_vc[op] == v && !out_credit_flat[op*VC_NUM+v])
            dn_cred[op][v] <= dn_cred[op][v] - 1'b1;
          else if (!(win_valid[op] && win_vc[op] == v) && out_credit_flat[op*VC_NUM+v])
            dn_cred[op][v] <= dn_cred[op][v] + 1'b1;
        end
    end
  end

endmodule : router_xy
