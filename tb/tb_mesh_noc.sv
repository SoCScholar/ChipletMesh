//==============================================================================
// tb_mesh_noc.sv
// Testbench for the mesh NoC (4x2 by default; also run at 4x4 with -DMESH_Y_DEF=4, see make test-4x4).
//
//  Phase 0: reset, wait for D2D link training (256 cycles in the model).
//  Phase 1: directed packets (corner-to-corner, adjacent, vertical, reverse
//           diagonal) with explicit payload checks.
//  Phase 2: congestion. All 8 chiplets inject 8 packets each, alternating
//           VC0/VC1 and spreading destinations, with the credit protocol
//           stalling injection when needed. Nothing is dropped.
//  Phase 3: drain, then check every destination's packet count and payload
//           XOR against what was sent, and check that no overflow or link
//           error flag was raised.
//
//  Per-packet scoreboard (all phases): every injected packet is recorded with
//  its destination, source, VC and full 128-bit payload. A monitor on the
//  local ejection port of every router matches each delivered flit to exactly
//  one recorded packet. It reports a packet that was lost, delivered twice,
//  delivered to the wrong node, or delivered with a changed header or payload.
//  This replaces reliance on the payload XOR alone, which two cancelling
//  errors could fool. Plusarg +inject_fault corrupts one expectation on
//  purpose; the run must then FAIL (make sim-neg checks this).
//==============================================================================
import pkg_noc_defs::*;

module tb_mesh_noc;

  logic clk   = 1'b0;
  logic rst_n = 1'b0;
  logic mesh_err;

  always #5 clk = ~clk;   // 10 time units per cycle

  mesh_top dut (.clk(clk), .rst_n(rst_n), .mesh_err(mesh_err));

  int errors = 0;
  int sent   = 0;
  flit_t last_31, last_00;   // copies of dbg_last_rx entries for the directed checks

  // Expected deliveries per destination (accumulated as packets are sent)
  int                   exp_cnt [MESH_X][MESH_Y];
  logic [PAYLOAD_W-1:0] exp_xor [MESH_X][MESH_Y];

  // ---------------------------------------------------------------
  // Per-packet scoreboard
  // ---------------------------------------------------------------
  localparam int SB_MAX = 8*NUM_CHIPLETS + 8;
  int                   sb_n = 0;
  int                   sb_dx [SB_MAX];
  int                   sb_dy [SB_MAX];
  int                   sb_sx [SB_MAX];
  int                   sb_sy [SB_MAX];
  int                   sb_vc [SB_MAX];
  logic [PAYLOAD_W-1:0] sb_pay [SB_MAX];
  bit                   sb_seen [SB_MAX];
  int sb_matched = 0, sb_unexpected = 0, sb_duplicate = 0, sb_misrouted = 0, sb_hdr_bad = 0;
  bit inject_fault = 1'b0;

  flit_t mon_flit;                 // scalar copy: Icarus cannot select a field of an array element
  logic [FLIT_BITS-1:0] mon_bits;
  always @(posedge clk) begin
    for (int x = 0; x < MESH_X; x++)
      for (int y = 0; y < MESH_Y; y++)
        if (rst_n && dut.r_out_valid[x][y][PORT_L]) begin : mon
          int hit, hit_seen, i;
          mon_bits = dut.r_out_flit[x][y][PORT_L*FLIT_BITS +: FLIT_BITS];
          mon_flit = flit_t'(mon_bits);
          hit = -1; hit_seen = -1;
          for (i = 0; i < sb_n; i++)
            if (sb_pay[i] == mon_flit.payload) begin
              if (!sb_seen[i] && hit < 0) hit = i;
              if (sb_seen[i]) hit_seen = i;
            end
          if (hit < 0) begin
            if (hit_seen >= 0) begin sb_duplicate++;  $display("[SB] duplicate delivery at (%0d,%0d)", x, y); end
            else               begin sb_unexpected++; $display("[SB] unexpected packet at (%0d,%0d), payload %h", x, y, mon_flit.payload); end
          end else begin
            sb_seen[hit] = 1'b1;
            if (sb_dx[hit] != x || sb_dy[hit] != y) begin
              sb_misrouted++;
              $display("[SB] packet %0d delivered to (%0d,%0d), expected (%0d,%0d)", hit, x, y, sb_dx[hit], sb_dy[hit]);
            end else if (int'(mon_flit.src_x) != sb_sx[hit] || int'(mon_flit.src_y) != sb_sy[hit] ||
                         int'(mon_flit.vc_id) != sb_vc[hit] || mon_flit.ftype != FLIT_SINGLE) begin
              sb_hdr_bad++;
              $display("[SB] packet %0d has a wrong header at (%0d,%0d)", hit, x, y);
            end else
              sb_matched++;
          end
        end
  end

  // ---------------------------------------------------------------
  // Inject one flit from (sx,sy) on VC vc, waiting for a credit.
  // Inputs are driven on negedge and sampled by the DUT on posedge.
  // ---------------------------------------------------------------
  task automatic send_flit(input int sx, input int sy,
                           input int dx, input int dy,
                           input int vc,
                           input logic [PAYLOAD_W-1:0] data);
    begin
      while (!dut.dbg_tx_ready[sx][sy][vc]) @(negedge clk);
      dut.dbg_dest_x[sx][sy]  = COORD_W'(dx);
      dut.dbg_dest_y[sx][sy]  = COORD_W'(dy);
      dut.dbg_vc[sx][sy]      = VC_W'(vc);
      dut.dbg_payload[sx][sy] = data;
      dut.dbg_send[sx][sy]    = 1'b1;
      // record the expectation before the packet can arrive
      sb_dx[sb_n] = dx;  sb_dy[sb_n] = dy;  sb_sx[sb_n] = sx;  sb_sy[sb_n] = sy;
      sb_vc[sb_n] = vc;  sb_pay[sb_n] = data;  sb_seen[sb_n] = 1'b0;
      if (inject_fault && sb_n == 10) sb_pay[sb_n][5] = ~sb_pay[sb_n][5];   // deliberate mismatch
      sb_n++;
      @(negedge clk);
      dut.dbg_send[sx][sy]    = 1'b0;
      exp_cnt[dx][dy]++;
      exp_xor[dx][dy] ^= data;
      sent++;
    end
  endtask

  // One source's injection stream (run in parallel for all 8 chiplets)
  task automatic run_source(input int sx, input int sy);
    begin
      for (int k = 0; k < 8; k++) begin : pkt
        int dx, dy, vc;
        logic [PAYLOAD_W-1:0] data;
        dx   = (sx + 3*k) % MESH_X;
        dy   = (sy + k)   % MESH_Y;
        vc   = k % VC_NUM;
        data = {64'hC0DE_0000_0000_0000, 32'(sx*MESH_Y + sy), 16'(k), 16'(sx*16 + sy*4 + vc)};
        send_flit(sx, sy, dx, dy, vc, data);
      end
    end
  endtask

  // Wait until the total number of delivered packets reaches 'expected',
  // up to max_cycles. Replaces fixed latency waits, which would have to
  // grow with every pipeline stage added to the links.
  task automatic wait_delivered(input int expected, input int max_cycles);
    int total, waited;
    begin
      waited = 0;
      forever begin
        total = 0;
        for (int x = 0; x < MESH_X; x++)
          for (int y = 0; y < MESH_Y; y++)
            total += int'(dut.dbg_rx_cnt[x][y]);
        if (total == expected) break;
        if (waited >= max_cycles) break;   // checks below will report the shortfall
        @(posedge clk);
        waited++;
      end
      $display("[TB] %0d of %0d packets delivered after %0d cycles",
               total, expected, waited);
    end
  endtask

  // One concurrent source per chiplet for the congestion phase. A generate
  // loop gives each source its own constant coordinates, which avoids
  // automatic variables inside a fork loop (not supported by Icarus Verilog).
  logic cong_go   = 1'b0;
  int   cong_done = 0;
  genvar gs;
  generate
    for (gs = 0; gs < NUM_CHIPLETS; gs++) begin : g_src
      initial begin
        wait (cong_go);
        run_source(gs % MESH_X, gs / MESH_X);
        cong_done = cong_done + 1;
      end
    end
  endgenerate

  task automatic check(input bit ok, input string msg);
    if (ok) $display("[PASS] %s", msg);
    else begin
      $display("[FAIL] %s", msg);
      errors++;
    end
  endtask

  initial begin
    // -------- init --------
    if ($test$plusargs("inject_fault")) begin
      inject_fault = 1'b1;
      $display("[TB] +inject_fault: one scoreboard expectation is corrupted on purpose");
    end
    for (int x = 0; x < MESH_X; x++)
      for (int y = 0; y < MESH_Y; y++) begin
        dut.dbg_send[x][y]    = 1'b0;
        dut.dbg_vc[x][y]      = '0;
        dut.dbg_dest_x[x][y]  = '0;
        dut.dbg_dest_y[x][y]  = '0;
        dut.dbg_payload[x][y] = '0;
        exp_cnt[x][y]         = 0;
        exp_xor[x][y]         = '0;
      end

    // -------- Phase 0: reset + training --------
    rst_n = 1'b0;
    repeat (5) @(posedge clk);
    rst_n = 1'b1;
    repeat (300) @(posedge clk);      // link training is 256 cycles
    @(negedge clk);                   // drive DUT inputs on negedge only (avoids a posedge race)

    // -------- Phase 1: directed --------
    $display("[TB] Directed: (0,0) -> (%0d,%0d)", MESH_X-1, MESH_Y-1);
    send_flit(0, 0, MESH_X-1, MESH_Y-1, 0, 128'hDEAD_BEEF_0000_0000_0000_0000_0000_0001);
    $display("[TB] Directed: (1,0) -> (2,0)");
    send_flit(1, 0, 2, 0, 0, 128'hCAFE_F00D_0000_0000_0000_0000_0000_0002);
    $display("[TB] Directed: (2,%0d) -> (2,0)", MESH_Y-1);
    send_flit(2, MESH_Y-1, 2, 0, 0, 128'hFACE_B00C_0000_0000_0000_0000_0000_0003);
    $display("[TB] Directed: (%0d,%0d) -> (0,0)", MESH_X-1, MESH_Y-1);
    send_flit(MESH_X-1, MESH_Y-1, 0, 0, 0, 128'h1234_5678_0000_0000_0000_0000_0000_0004);

    wait_delivered(4, 2000);          // 4 directed packets

    // Scalar copies: Icarus cannot select a struct field of an array element
    last_31 = dut.dbg_last_rx[MESH_X-1][MESH_Y-1];
    last_00 = dut.dbg_last_rx[0][0];

    check(dut.dbg_rx_cnt[MESH_X-1][MESH_Y-1] == 32'd1 &&
          last_31.payload == 128'hDEAD_BEEF_0000_0000_0000_0000_0000_0001,
          "(0,0)->far corner delivered correctly");
    check(dut.dbg_rx_cnt[2][0] == 32'd2 &&
          dut.dbg_rx_xor[2][0] == (128'hCAFE_F00D_0000_0000_0000_0000_0000_0002 ^
                                   128'hFACE_B00C_0000_0000_0000_0000_0000_0003),
          "(1,0)->(2,0) and (2,far row)->(2,0) both delivered to (2,0)");
    check(dut.dbg_rx_cnt[0][0] == 32'd1 &&
          last_00.payload == 128'h1234_5678_0000_0000_0000_0000_0000_0004,
          "far corner->(0,0) delivered correctly");

    // -------- Phase 2: congestion --------
    $display("[TB] Congestion: %0d chiplets x 8 packets, both VCs", NUM_CHIPLETS);
    begin : cong
      time t0, t1;
      t0 = $time;
      @(negedge clk);                          // sources must start on a negedge, not at posedge
      cong_go = 1'b1;                          // release one source per chiplet (see g_src)
      wait (cong_done == NUM_CHIPLETS);
      t1 = $time;
      $display("[TB] injection finished in %0d cycles", (t1 - t0) / 10);
    end

    // -------- Phase 3: drain and check --------
    wait_delivered(sent, 5000);       // every injected packet must arrive

    for (int x = 0; x < MESH_X; x++)
      for (int y = 0; y < MESH_Y; y++) begin
        check(dut.dbg_rx_cnt[x][y] == 32'(exp_cnt[x][y]) &&
              dut.dbg_rx_xor[x][y] == exp_xor[x][y],
              $sformatf("node (%0d,%0d): received %0d packets (expected %0d), payload XOR matches",
                        x, y, dut.dbg_rx_cnt[x][y], exp_cnt[x][y]));
      end

    for (int x = 0; x < MESH_X; x++)
      for (int y = 0; y < MESH_Y; y++)
        check(dut.dbg_tx_dropped[x][y] == 32'd0,
              $sformatf("node (%0d,%0d): no dropped injections", x, y));

    check(mesh_err == 1'b0, "no router overflow and no D2D link errors");
    check(dut.link_rto == '0 && dut.link_ctl_err == '0,
          "no retry timeout and no control-word error on healthy links (no spurious retries)");

    // -------- per-packet scoreboard --------
    begin : sb_final
      int unseen;
      unseen = 0;
      for (int i = 0; i < sb_n; i++) if (!sb_seen[i]) unseen++;
      check(sb_matched == sb_n && unseen == 0,
            $sformatf("scoreboard: all %0d packets matched one-to-one (%0d matched, %0d never delivered)", sb_n, sb_matched, unseen));
      check(sb_unexpected == 0 && sb_duplicate == 0 && sb_misrouted == 0 && sb_hdr_bad == 0,
            $sformatf("scoreboard: %0d unexpected, %0d duplicate, %0d misrouted, %0d wrong-header packets",
                      sb_unexpected, sb_duplicate, sb_misrouted, sb_hdr_bad));
    end

    if (errors == 0)
      $display("\n=== ALL TESTS PASSED (%0d packets sent) ===", sent);
    else
      $display("\n=== %0d TEST(S) FAILED ===", errors);

    $finish;
  end

  // safety timeout
  initial begin
    #2000000;
    $display("[TB] TIMEOUT");
    $finish;
  end

endmodule : tb_mesh_noc
