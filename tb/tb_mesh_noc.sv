//==============================================================================
// tb_mesh_noc.sv
// Testbench for the 2x4 mesh NoC.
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
//==============================================================================
import pkg_noc_defs::*;

module tb_mesh_noc;

  logic clk   = 1'b0;
  logic rst_n = 1'b0;
  logic mesh_err;

  always #5 clk = ~clk;   // 10 time units per cycle

  mesh_2x4_top dut (.clk(clk), .rst_n(rst_n), .mesh_err(mesh_err));

  int errors = 0;
  int sent   = 0;
  flit_t last_31, last_00;   // copies of dbg_last_rx entries for the directed checks

  // Expected deliveries per destination (accumulated as packets are sent)
  int                   exp_cnt [MESH_X][MESH_Y];
  logic [PAYLOAD_W-1:0] exp_xor [MESH_X][MESH_Y];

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
    $display("[TB] Directed: (0,0) -> (3,1)");
    send_flit(0, 0, 3, 1, 0, 128'hDEAD_BEEF_0000_0000_0000_0000_0000_0001);
    $display("[TB] Directed: (1,0) -> (2,0)");
    send_flit(1, 0, 2, 0, 0, 128'hCAFE_F00D_0000_0000_0000_0000_0000_0002);
    $display("[TB] Directed: (2,1) -> (2,0)");
    send_flit(2, 1, 2, 0, 0, 128'hFACE_B00C_0000_0000_0000_0000_0000_0003);
    $display("[TB] Directed: (3,1) -> (0,0)");
    send_flit(3, 1, 0, 0, 0, 128'h1234_5678_0000_0000_0000_0000_0000_0004);

    wait_delivered(4, 2000);          // 4 directed packets

    // Scalar copies: Icarus cannot select a struct field of an array element
    last_31 = dut.dbg_last_rx[3][1];
    last_00 = dut.dbg_last_rx[0][0];

    check(dut.dbg_rx_cnt[3][1] == 32'd1 &&
          last_31.payload == 128'hDEAD_BEEF_0000_0000_0000_0000_0000_0001,
          "(0,0)->(3,1) delivered correctly");
    check(dut.dbg_rx_cnt[2][0] == 32'd2 &&
          dut.dbg_rx_xor[2][0] == (128'hCAFE_F00D_0000_0000_0000_0000_0000_0002 ^
                                   128'hFACE_B00C_0000_0000_0000_0000_0000_0003),
          "(1,0)->(2,0) and (2,1)->(2,0) both delivered to (2,0)");
    check(dut.dbg_rx_cnt[0][0] == 32'd1 &&
          last_00.payload == 128'h1234_5678_0000_0000_0000_0000_0000_0004,
          "(3,1)->(0,0) delivered correctly");

    // -------- Phase 2: congestion --------
    $display("[TB] Congestion: 8 chiplets x 8 packets, both VCs");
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

    if (errors == 0)
      $display("\n=== ALL TESTS PASSED (%0d packets sent) ===", sent);
    else
      $display("\n=== %0d TEST(S) FAILED ===", errors);

    $finish;
  end

  // safety timeout
  initial begin
    #200000;
    $display("[TB] TIMEOUT");
    $finish;
  end

endmodule : tb_mesh_noc
