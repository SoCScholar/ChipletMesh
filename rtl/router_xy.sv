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

  // FIFO depth per input port: the local port may be shallower than the four mesh ports
  // (its credit loop is one hop, the mesh ports' loops cross a die-to-die link).
  function automatic int pdepth(input int p);
    if (p == 0) pdepth = VC_DEPTH_LOCAL;      // PORT_L
    else        pdepth = VC_DEPTH;
  endfunction
  localparam int FIFO_WORDS = VC_NUM * (VC_DEPTH_LOCAL + (NUM_PORTS-1) * VC_DEPTH);

  // synthesis translate_off
  initial begin
    if (VC_DEPTH_LOCAL < 2 || VC_DEPTH_LOCAL > VC_DEPTH || (VC_DEPTH_LOCAL & (VC_DEPTH_LOCAL-1)) != 0 ||
        (VC_DEPTH & (VC_DEPTH-1)) != 0)
      $fatal(1, "VC depths must be powers of two with 2 <= VC_DEPTH_LOCAL <= VC_DEPTH");
  end
  // synthesis translate_on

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
  logic [FLIT_BITS-1:0] fifo_l [VC_NUM*VC_DEPTH_LOCAL];            // local port
  logic [FLIT_BITS-1:0] fifo_m [(NUM_PORTS-1)*VC_NUM*VC_DEPTH];    // four mesh ports (port-1)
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
        push[p][v]      = arrive[p][v] && (occ[p][v] != CREDIT_W'(pdepth(p)));
        hol_valid[p][v] = (occ[p][v] != '0);
        if (p == 0) hol_flit[p][v] = fifo_l[v*VC_DEPTH_LOCAL + int'(rd_ptr[p][v])];
        else        hol_flit[p][v] = fifo_m[((p-1)*VC_NUM+v)*VC_DEPTH + int'(rd_ptr[p][v])];
        hol_dest[p][v]  = route_xy(hol_flit[p][v]);
      end
  end

  // Switch allocator, two variants selected at compile time (ALLOC_PAR_DEF in pkg_noc_defs.sv):
  //   0  serial  : outputs are served one after another; an input port that already won an
  //                earlier output is skipped (the in_busy chain). Shortest code, longest path.
  //   1  parallel: input-first separable allocator. Stage 1, per input port: pick one VC (VC0
  //                first) among the head flits that have a downstream credit. Stage 2, per output
  //                port: round-robin among the inputs that picked it. No chain across outputs.
  generate
    if (ALLOC_PAR == 0) begin : g_alloc_serial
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
    end else begin : g_alloc_par
      logic              sel_valid [NUM_PORTS];
      int                sel_vc    [NUM_PORTS];
      port_e             sel_dest  [NUM_PORTS];
      always_comb begin
        for (int ip = 0; ip < NUM_PORTS; ip++) begin
          sel_valid[ip] = 1'b0; sel_vc[ip] = 0; sel_dest[ip] = PORT_L;
          for (int cv = 0; cv < VC_NUM; cv++)
            if (!sel_valid[ip] && hol_valid[ip][cv] && (dn_cred[int'(hol_dest[ip][cv])][cv] != '0)) begin
              sel_valid[ip] = 1'b1; sel_vc[ip] = cv; sel_dest[ip] = hol_dest[ip][cv];
            end
        end
        for (int op = 0; op < NUM_PORTS; op++) begin
          win_valid[op] = 1'b0; win_ip[op] = 0; win_vc[op] = 0;
          for (int k = 0; k < NUM_PORTS; k++) begin
            cand_ip = (int'(rr_ptr[op]) + k) % NUM_PORTS;
            if (!win_valid[op] && sel_valid[cand_ip] && (sel_dest[cand_ip] == port_e'(op))) begin
              win_valid[op] = 1'b1; win_ip[op] = cand_ip; win_vc[op] = sel_vc[cand_ip];
            end
          end
        end
      end
    end
  endgenerate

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
            if (p == 0) fifo_l[v*VC_DEPTH_LOCAL + int'(wr_ptr[p][v])] <= in_flit[p];
            else        fifo_m[((p-1)*VC_NUM+v)*VC_DEPTH + int'(wr_ptr[p][v])] <= in_flit[p];
            wr_ptr[p][v] <= (wr_ptr[p][v] + 1'b1) & PTR_W'(pdepth(p)-1);
          end
          if (pop[p][v])
            rd_ptr[p][v] <= (rd_ptr[p][v] + 1'b1) & PTR_W'(pdepth(p)-1);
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


`ifdef FORMAL
  //----------------------------------------------------------------------------
  // Formal properties (run by formal/run_formal.sh with yosys-smtbmc; never part of
  // simulation or synthesis). The environment obeys the credit protocol:
  //   * an upstream sender sends into (port,VC) only while it holds a credit;
  //   * a downstream receiver returns a credit only for a flit it has received.
  // Under these assumptions the router must never overflow a FIFO, never send
  // more than the downstream buffer holds, never lose or create a flit, and
  // route every flit by the XY rule.
  //----------------------------------------------------------------------------
`ifndef FORMAL_SEL
  `define FORMAL_SEL 0
`endif
  localparam int F_SEL = `FORMAL_SEL;   // 0 = all properties; -1 = all but flit conservation; k = only property k
  reg f_init = 1'b1;
  always @(posedge clk) f_init <= 1'b0;
  always @* begin
    if (f_init) assume(!rst_n);
    else        assume(rst_n);
  end

  reg [7:0]  f_up    [NUM_PORTS*VC_NUM];   // credits an upstream sender holds
  reg [7:0]  f_dnout [NUM_PORTS*VC_NUM];   // flits seen on an output, not yet credited back
  reg [7:0]  f_diff;                         // flits in minus flits out, modulo 256

  function automatic [2:0] f_route_spec(input [COORD_W-1:0] dx, input [COORD_W-1:0] dy);
    // Written from the XY rule, not copied from route_xy: X first, then Y; +Y is South.
    if      (dx > X_COORD[COORD_W-1:0]) f_route_spec = 3'd3;   // East
    else if (dx < X_COORD[COORD_W-1:0]) f_route_spec = 3'd4;   // West
    else if (dy > Y_COORD[COORD_W-1:0]) f_route_spec = 3'd2;   // South
    else if (dy < Y_COORD[COORD_W-1:0]) f_route_spec = 3'd1;   // North
    else                                f_route_spec = 3'd0;   // Local
  endfunction

  integer fi, fj, gi, gj, ai, aj;
  reg [7:0]  f_arr_n, f_out_n, f_occ_sum, f_out_nvalid;

  always @(posedge clk) begin
    if (!rst_n) begin
      for (fi = 0; fi < NUM_PORTS*VC_NUM; fi = fi + 1) begin
        f_up[fi]    <= pdepth(fi / VC_NUM);
        f_dnout[fi] <= 0;
      end
      f_diff <= 0;
    end else begin
      f_arr_n = 0; f_out_n = 0;
      for (fi = 0; fi < NUM_PORTS; fi = fi + 1) begin
        if (in_valid_flat[fi])  f_arr_n = f_arr_n + 1;
        if (out_valid_flat[fi]) f_out_n = f_out_n + 1;
        for (fj = 0; fj < VC_NUM; fj = fj + 1) begin
          f_up[fi*VC_NUM+fj]    <= f_up[fi*VC_NUM+fj]
                                   - ((in_valid_flat[fi] && in_vc[fi] == fj) ? 8'd1 : 8'd0)
                                   + (in_credit_flat[fi*VC_NUM+fj] ? 8'd1 : 8'd0);
          f_dnout[fi*VC_NUM+fj] <= f_dnout[fi*VC_NUM+fj]
                                   + ((out_valid_flat[fi] && out_flit[fi][PAYLOAD_W+FLIT_TYPE_W +: VC_W] == fj) ? 8'd1 : 8'd0)
                                   - (out_credit_flat[fi*VC_NUM+fj] ? 8'd1 : 8'd0);
        end
      end
      f_diff <= f_diff + f_arr_n - f_out_n;
    end
  end

  always @* begin
    if (!f_init) begin
      // environment: obey the credit protocol
      for (ai = 0; ai < NUM_PORTS; ai = ai + 1)
        for (aj = 0; aj < VC_NUM; aj = aj + 1) begin
          if (in_valid_flat[ai] && in_vc[ai] == aj) assume(f_up[ai*VC_NUM+aj] != 0);
          if (out_credit_flat[ai*VC_NUM+aj])        assume(f_dnout[ai*VC_NUM+aj] != 0);
        end
    end
  end

`ifndef FORMAL_COVER
  always @* begin
    f_occ_sum = 0;
    f_out_nvalid = 0;
    if (!f_init && rst_n) begin
      for (gi = 0; gi < NUM_PORTS; gi = gi + 1) begin
        for (gj = 0; gj < VC_NUM; gj = gj + 1) begin
          f_occ_sum = f_occ_sum + occ[gi][gj];
          // P1 FIFO and credit counters stay in range; pointers agree with the occupancy
          if (F_SEL <= 0 || F_SEL == 1) assert(occ[gi][gj]     <= pdepth(gi));
          if (F_SEL <= 0 || F_SEL == 2) assert(dn_cred[gi][gj] <= VC_DEPTH);
          if (F_SEL <= 0 || F_SEL == 3) assert((PTR_W'(occ[gi][gj]) & PTR_W'(pdepth(gi)-1)) == ((wr_ptr[gi][gj] - rd_ptr[gi][gj]) & PTR_W'(pdepth(gi)-1)));
          // L1 lemma: credits held upstream plus stored flits is constant. Proved on its own (property 9);
          // used as an assumption when proving the properties that need it (4 and 7).
          if (F_SEL <= 0 || F_SEL == 9) assert(f_up[gi*VC_NUM+gj] + occ[gi][gj] == pdepth(gi));
          if (F_SEL == 4 || F_SEL == 7) assume(f_up[gi*VC_NUM+gj] + occ[gi][gj] == pdepth(gi));
          // L2 lemma: downstream credits + outstanding flits + the flit in the output register is constant
          // (property 10; assumed when proving properties 2 and 5).
          if (F_SEL <= 0 || F_SEL == 10) assert(dn_cred[gi][gj] + f_dnout[gi*VC_NUM+gj]
                 + ((out_valid_flat[gi] && out_flit[gi][PAYLOAD_W+FLIT_TYPE_W +: VC_W] == gj) ? 1 : 0) == VC_DEPTH);
          if (F_SEL == 2 || F_SEL == 5) assume(dn_cred[gi][gj] + f_dnout[gi*VC_NUM+gj]
                 + ((out_valid_flat[gi] && out_flit[gi][PAYLOAD_W+FLIT_TYPE_W +: VC_W] == gj) ? 1 : 0) == VC_DEPTH);
          // P2 upstream never holds more credits than the FIFO has slots
          if (F_SEL <= 0 || F_SEL == 4) assert(f_up[gi*VC_NUM+gj] <= pdepth(gi));
          // P3 the router never has more flits outstanding than the downstream buffer holds
          if (F_SEL <= 0 || F_SEL == 5) assert(f_dnout[gi*VC_NUM+gj] <= VC_DEPTH);
        end
        if (out_valid_flat[gi]) f_out_nvalid = f_out_nvalid + 1;
        // P4 every flit leaves on the port the XY rule gives
        if (out_valid_flat[gi])
          if (F_SEL <= 0 || F_SEL == 6) assert(f_route_spec(out_flit[gi][FLIT_BITS-1 -: COORD_W], out_flit[gi][FLIT_BITS-COORD_W-1 -: COORD_W]) == gi[2:0]);
      end
      // P5 no overflow under the credit protocol
      if (F_SEL <= 0 || F_SEL == 7) assert(!overflow_sticky);
      // P6 flit conservation: nothing lost, nothing created
      if (F_SEL == 0 || F_SEL == 8) assert(f_diff == f_occ_sum + f_out_nvalid);
    end
  end
`else
  // Reachability ("cover") goals, checked as asserts that must FAIL: a counterexample is the
  // witness that the assumptions leave the goal reachable (the proof is not vacuous).
  wire [6:0] f_goal = {
    occ[PORT_L][0] == VC_DEPTH,           // 6 a FIFO can fill
    dn_cred[PORT_E][0] == 0,              // 5 downstream credits can run out
    out_valid_flat[PORT_S],               // 4
    out_valid_flat[PORT_N],               // 3
    out_valid_flat[PORT_W],               // 2
    out_valid_flat[PORT_E],               // 1
    out_valid_flat[PORT_L]                // 0
  };
  always @* if (!f_init && rst_n) assert(!f_goal[`FORMAL_COVER - 1]);
`endif
`endif

endmodule : router_xy
