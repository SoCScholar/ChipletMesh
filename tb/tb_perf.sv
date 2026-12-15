//==============================================================================
// tb_perf.sv
// Open-loop random-traffic measurement on the full 2x4 mesh RTL.
// Each node generates packets (Bernoulli, rate per cycle) into its own source
// queue and injects them whenever the local port has a credit. The generation
// cycle travels in the payload, so latency = ejection cycle - generation cycle.
// Plusargs: +rate=<0..1> +pattern=<0 uniform | 1 complement | 2 hotspot>
//           +seed=<n> +warm=<cycles> +meas=<cycles> +drain=<cycles>
// Prints one CSV line:
//   pattern,rate,seed,accepted,avg_latency,delivered_all,mesh_err,tx_dropped
//==============================================================================
import pkg_noc_defs::*;

module tb_perf;
  localparam int N = NUM_CHIPLETS;
  localparam int QCAP = 8192;

  logic clk = 1'b0, rst_n = 1'b0, mesh_err;
  always #5 clk = ~clk;
  mesh_2x4_top dut (.clk(clk), .rst_n(rst_n), .mesh_err(mesh_err));

  real rate; int pattern, seed, warm, meas, drain;
  int cyc = 0;
  always @(posedge clk) cyc <= cyc + 1;

  // xorshift32, one state for the whole bench (deterministic per seed)
  logic [31:0] rs;
  function automatic logic [31:0] rnd();
    rs = rs ^ (rs << 13); rs = rs ^ (rs >> 17); rs = rs ^ (rs << 5);
    return rs;
  endfunction

  // per-node source queues
  int q_gen [N][QCAP];
  int q_dst [N][QCAP];
  int q_head [N], q_tail [N];
  int vc_rr [N];

  // measurement
  longint lat_sum = 0;
  int n_tag = 0, n_done = 0, ej_meas = 0;
  int t0;
  logic started = 1'b0, gen_on = 1'b0;

  function automatic int pick_dst(int s);
    int d, sx, sy;
    sx = s % MESH_X; sy = s / MESH_X;
    if (pattern == 1) return (MESH_Y-1-sy)*MESH_X + (MESH_X-1-sx);
    if (pattern == 2 && s != (MESH_X+1) && (rnd() % 100) < 25) return MESH_X + 1;
    do d = rnd() % N; while (d == s);
    return d;
  endfunction

  // generation + injection, on negedge
  always @(negedge clk) if (started) begin
    for (int s = 0; s < N; s++) begin
      int sx, sy, v, ok;
      sx = s % MESH_X; sy = s / MESH_X;
      if (gen_on && (real'(rnd()) / 4294967296.0) < rate) begin
        q_gen[s][q_tail[s] % QCAP] = cyc;
        q_dst[s][q_tail[s] % QCAP] = pick_dst(s);
        if (cyc >= t0 && cyc < t0 + meas) n_tag++;
        q_tail[s]++;
      end
      dut.dbg_send[sx][sy] = 1'b0;
      if (q_head[s] != q_tail[s]) begin
        ok = 0;
        for (int k = 0; k < VC_NUM && !ok; k++) begin
          v = (vc_rr[s] + k) % VC_NUM;
          if (dut.dbg_tx_ready[sx][sy][v]) begin
            ok = 1;
            dut.dbg_vc[sx][sy]      = VC_W'(v);
            dut.dbg_dest_x[sx][sy]  = COORD_W'(q_dst[s][q_head[s] % QCAP] % MESH_X);
            dut.dbg_dest_y[sx][sy]  = COORD_W'(q_dst[s][q_head[s] % QCAP] / MESH_X);
            dut.dbg_payload[sx][sy] = {64'(q_gen[s][q_head[s] % QCAP]), 32'(s), 32'(q_head[s])};
            dut.dbg_send[sx][sy]    = 1'b1;
            vc_rr[s] = (v + 1) % VC_NUM;
            q_head[s]++;
          end
        end
      end
    end
  end

  // ejection monitor: router local output port of every node
  logic [FLIT_BITS-1:0] fl;
  always @(posedge clk) if (started) begin
    for (int x = 0; x < MESH_X; x++)
      for (int y = 0; y < MESH_Y; y++)
        if (dut.r_out_valid[x][y][PORT_L]) begin
          int g;
          fl = dut.r_out_flit[x][y][PORT_L*FLIT_BITS +: FLIT_BITS];
          g  = int'(fl[127:64]);
          if (cyc >= t0 && cyc < t0 + meas) ej_meas++;
          if (g >= t0 && g < t0 + meas) begin
            n_done++;
            lat_sum += (cyc - g + 1);
          end
        end
  end

  initial begin
    if (!$value$plusargs("rate=%f", rate)) rate = 0.1;
    if (!$value$plusargs("pattern=%d", pattern)) pattern = 0;
    if (!$value$plusargs("seed=%d", seed)) seed = 1;
    if (!$value$plusargs("warm=%d", warm)) warm = 500;
    if (!$value$plusargs("meas=%d", meas)) meas = 2000;
    if (!$value$plusargs("drain=%d", drain)) drain = 3000;
    rs = 32'h9E3779B9 ^ (32'(seed) * 32'h85EBCA6B); if (rs == 0) rs = 1;
    for (int s = 0; s < N; s++) begin
      q_head[s] = 0; q_tail[s] = 0; vc_rr[s] = 0;
      dut.dbg_send[s % MESH_X][s / MESH_X] = 1'b0;
      dut.dbg_vc[s % MESH_X][s / MESH_X] = '0;
      dut.dbg_dest_x[s % MESH_X][s / MESH_X] = '0;
      dut.dbg_dest_y[s % MESH_X][s / MESH_X] = '0;
      dut.dbg_payload[s % MESH_X][s / MESH_X] = '0;
    end
    repeat (5) @(posedge clk); rst_n = 1'b1;
    repeat (300) @(posedge clk);            // link training
    @(negedge clk);
    t0 = cyc + warm;
    started = 1'b1; gen_on = 1'b1;
    wait (cyc >= t0 + meas);
    gen_on = 1'b0;
    begin : dr
      int w; w = 0;
      while (n_done < n_tag && w < drain) begin @(posedge clk); w++; end
    end
    begin : rep
      int drop; drop = 0;
      for (int x = 0; x < MESH_X; x++) for (int y = 0; y < MESH_Y; y++) drop += int'(dut.dbg_tx_dropped[x][y]);
      $display("%0d,%0.4f,%0d,%0.5f,%0.3f,%0d,%0d,%0d", pattern, rate, seed,
               real'(ej_meas) / (N * meas), n_done ? real'(lat_sum) / n_done : -1.0,
               n_done == n_tag, mesh_err, drop);
    end
    $finish;
  end
endmodule
