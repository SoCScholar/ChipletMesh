//==============================================================================
// ucie_d2d_adapter.sv
// Simplified, synthesizable model of one side of a UCIe-style Die-to-Die
// (D2D) adapter, between a mesh router port and the bump interface.
//
// Models the parts that matter for bandwidth and link integrity:
//   - Wide bonded-lane datapath: one PHY_W-bit word per clock
//   - Framing per flit: {crc8, seq, flit}, CRC-8 (poly 0x07) over {flit, seq}
//   - Replay buffer with ACK/NACK, go-back-N retry on CRC or sequence error
//   - Retry timeout: if no ACK arrives for RTO_CYCLES, TX goes back to the
//     oldest unacknowledged flit (recovers a flit or a NACK lost outright)
//   - 4-bit CRC on the ACK/NACK control word
//   - VC-tagged credit return over the link (see below)
//   - Simple link-training FSM (RESET -> TRAIN -> ACTIVE)
//
// Flow control:
//   The router upstream of TX holds the credits for the remote router input
//   buffer and only sends when it has one. This adapter therefore never has
//   to stall the router on TX. Offered flits are written into the replay
//   buffer at once and sent from it in order, so a retransmission never
//   collides with new traffic. On RX, flits are accepted only in order;
//   the router's input-pop credits are returned to the peer on phy_cred_tx.
//
// Replay / retry (go-back-N):
//   TX keeps every flit from its offer until the peer ACKs it.
//   RX accepts only the next expected sequence number. Any other flit is
//   dropped, and a NACK for the expected sequence number is sent if the
//   error is a CRC failure or a genuine gap. A NACK rewinds TX to that
//   sequence number. Duplicates from a rewind are dropped silently.
//   The ACK/NACK control word travels on phy_ctl_tx/phy_ctl_rx, one
//   registered word per direction per cycle. It carries a 4-bit CRC; a word
//   that fails the check is ignored (counted in ctl_error_sticky). Because
//   ACKs are cumulative, a lost ACK is repaired by the next one.
//   A flit that arrives again (an already accepted sequence number) is dropped
//   but re-ACKed with the latest accepted sequence number, so a lost ACK can
//   never leave TX waiting forever.
//   Retry timeout: while flits are unacknowledged and no ACK or NACK has made
//   progress for RTO_CYCLES clocks, TX rewinds to the oldest unacknowledged
//   flit. This recovers a flit lost outright (nothing after it to reveal a
//   gap) and a NACK lost in transit.
//
// Status flags:
//   crc_error_sticky    a received flit failed its CRC (recovered by replay)
//   seq_error_sticky    a gap appeared with no NACK outstanding (history: it may have been repaired since)
//   seq_gap_open        a gap is open now, not yet repaired by replay (level; this is what link_err uses)
//   seq_recovered_sticky a gap was seen and later repaired
//   cred_error_sticky   a credit word failed its parity (unrecovered: the credit is lost)
//   tx_overrun_sticky   a flit was offered before the link was ACTIVE
//   replay_full_sticky  a flit was offered while the replay buffer was full
//   ctl_error_sticky    a control word failed its CRC (recovered, ignored)
//   timeout_sticky      the retry timer fired at least once (recovered)
//
// NOT modeled (extension points):
//   - Real SerDes/PHY electricals, lane repair/remapping, retimers
//   - Correction of a corrupted credit word (it is detected by parity, dropped and flagged;
//     the credit it carried is lost, so the error is reported as unrecovered)
//   - Sideband channel, low-latency/streaming mode negotiation
//==============================================================================
import pkg_noc_defs::*;

module ucie_d2d_adapter #(
  // Cycles without ACK progress before TX goes back to the oldest unacked flit.
  // Must exceed the link round trip (2 * extra delay + about 8).
  parameter int RTO_CYCLES = 64
) (
  input  logic clk,
  input  logic rst_n,

  // -------- Router-facing side (one router port) --------
  input  logic                core_in_valid,    // router output port -> link
  input  flit_t               core_in_flit,
  output logic [VC_NUM-1:0]   core_in_credit,   // slots the peer freed -> router output credits

  output logic                core_out_valid,   // link -> router input port
  output flit_t               core_out_flit,
  input  logic [VC_NUM-1:0]   core_out_credit,  // router input port freed slots -> peer

  // -------- PHY: one wide bus per direction, plus a credit bus back --------
  output logic                phy_tx_valid,
  output logic [PHY_W-1:0]    phy_tx_data,
  input  logic                phy_rx_valid,
  input  logic [PHY_W-1:0]    phy_rx_data,
  output logic [CRED_PHY_W-1:0] phy_cred_tx,    // {parity, credits} sent to the peer
  input  logic [CRED_PHY_W-1:0] phy_cred_rx,    // {parity, credits} received from the peer

  // -------- PHY: reverse-direction ACK/NACK control word --------
  output logic [CTL_W-1:0]    phy_ctl_tx,       // {crc4, valid, nack, seq} to the peer
  input  logic [CTL_W-1:0]    phy_ctl_rx,       // {crc4, valid, nack, seq} from the peer

  // -------- Status (sticky, cleared only by reset) --------
  output logic                link_active,
  output logic                crc_error_sticky,
  output logic                seq_error_sticky,
  output logic                tx_overrun_sticky, // flit offered while link not active
  output logic                replay_full_sticky, // flit offered while replay buffer full
  output logic                ctl_error_sticky,  // control word failed its CRC (recovered)
  output logic                timeout_sticky,    // retry timer fired (recovered)
  output logic                seq_gap_open,      // a sequence gap has been seen and not yet repaired (level)
  output logic                seq_recovered_sticky, // a sequence gap was seen and later repaired by replay
  output logic                cred_error_sticky  // credit word failed its parity (word dropped, credit lost)
);

  localparam int IDX_W = $clog2(REPLAY_DEPTH);

  // -----------------------------------------------------------------
  // CRC-8, poly 0x07, MSB-first (standard bitwise form)
  // -----------------------------------------------------------------
  function automatic logic [CRC_W-1:0] crc8(input logic [FLIT_BITS+SEQ_W-1:0] d);
    logic [CRC_W-1:0] crc;
    logic             fb;
    begin
      crc = '0;
      for (int i = FLIT_BITS+SEQ_W-1; i >= 0; i--) begin
        fb  = crc[CRC_W-1] ^ d[i];
        crc = {crc[CRC_W-2:0], 1'b0};
        if (fb) crc = crc ^ 8'h07;
      end
      crc8 = crc;
    end
  endfunction

  // CRC-4, poly x^4 + x + 1 (0x3), MSB-first, over the control word body
  function automatic logic [CTL_CRC_W-1:0] crc4(input logic [CTL_BODY_W-1:0] d);
    logic [CTL_CRC_W-1:0] crc;
    logic                 fb;
    begin
      crc = '0;
      for (int i = CTL_BODY_W-1; i >= 0; i--) begin
        fb  = crc[CTL_CRC_W-1] ^ d[i];
        crc = {crc[CTL_CRC_W-2:0], 1'b0};
        if (fb) crc = crc ^ 4'h3;
      end
      crc4 = crc;
    end
  endfunction

  // -----------------------------------------------------------------
  // Link training FSM (fixed-cycle stand-in for UCIe SBINIT/MBINIT/
  // MBTRAIN/LINKINIT; no sideband handshake modeled)
  // -----------------------------------------------------------------
  typedef enum logic [1:0] {LT_RESET, LT_TRAIN, LT_ACTIVE} lt_state_e;
  lt_state_e lt_state;
  logic [7:0] train_cnt;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      lt_state  <= LT_RESET;
      train_cnt <= '0;
    end else begin
      case (lt_state)
        LT_RESET: lt_state <= LT_TRAIN;
        LT_TRAIN: begin
          if (train_cnt == 8'hFF) lt_state <= LT_ACTIVE;
          else                    train_cnt <= train_cnt + 1'b1;
        end
        default:  lt_state <= LT_ACTIVE;
      endcase
    end
  end

  assign link_active = (lt_state == LT_ACTIVE);

  // -----------------------------------------------------------------
  // Credits: pass-through between router and PHY
  // -----------------------------------------------------------------
  // A credit word is {parity, one pulse per VC}; parity is the even parity of the pulses. A word that fails
  // the check is dropped (passing a wrong credit could overflow the peer's buffer; dropping loses one).
  logic cred_ok;
  assign cred_ok        = (^phy_cred_rx[VC_NUM-1:0]) == phy_cred_rx[VC_NUM];
  assign core_in_credit = cred_ok ? phy_cred_rx[VC_NUM-1:0] : '0;   // peer freed slots -> our router output credits
  assign phy_cred_tx    = {^core_out_credit, core_out_credit};       // our router input freed slots -> peer

  // -----------------------------------------------------------------
  // TX path: replay buffer and go-back-N transmit pointer
  //   ack_seq <= tx_seq <= wr_seq  (modulo 2^SEQ_W)
  //   [ack_seq, wr_seq)  : flits held in the buffer, not yet ACKed
  //   [tx_seq,  wr_seq)  : flits still to go out on the wire
  // -----------------------------------------------------------------
  logic [SEQ_W-1:0]     wr_seq, tx_seq, ack_seq;
  logic [FLIT_BITS-1:0] rpl_flit [REPLAY_DEPTH];

  logic [SEQ_W-1:0] outstanding;   // wr_seq - ack_seq
  logic             tx_full;
  logic             tx_write;      // offer accepted into the replay buffer
  logic             tx_send;       // a flit goes out on the wire this cycle

  assign outstanding = wr_seq - ack_seq;
  assign tx_full     = (outstanding == SEQ_W'(REPLAY_DEPTH));
  assign tx_write    = core_in_valid && link_active && !tx_full;
  assign tx_send     = link_active && (tx_seq != wr_seq);

  assign phy_tx_valid = tx_send;
  assign phy_tx_data  = {crc8({rpl_flit[tx_seq[IDX_W-1:0]], tx_seq}),
                         tx_seq,
                         rpl_flit[tx_seq[IDX_W-1:0]]};

  // Replay buffer storage: written at wr_seq, read at tx_seq
  always_ff @(posedge clk) begin
    if (tx_write)
      rpl_flit[wr_seq[IDX_W-1:0]] <= core_in_flit;
  end

  // -----------------------------------------------------------------
  // Decode the reverse ACK/NACK word from the peer
  // -----------------------------------------------------------------
  logic             ctl_ok, ctl_nack;
  logic [SEQ_W-1:0] ctl_seq;
  logic [SEQ_W-1:0] ack_delta;   // (ctl_seq + 1) - ack_seq  : new ACKs
  logic [SEQ_W-1:0] nack_off;    // ctl_seq - ack_seq        : NACK position
  logic             ack_apply, nack_apply;
  logic [SEQ_W-1:0] ack_next, tx_off, tx_after_ack, tx_next, wr_next;

  logic [CTL_BODY_W-1:0] ctl_body;
  logic [CTL_CRC_W-1:0]  ctl_crc;
  logic                  ctl_crc_bad;
  assign ctl_body    = phy_ctl_rx[CTL_BODY_W-1:0];
  assign ctl_crc     = phy_ctl_rx[CTL_W-1:CTL_BODY_W];
  assign ctl_crc_bad = (crc4(ctl_body) != ctl_crc);   // an idle (all-zero) word passes
  // A control word counts only if it passes its CRC and is marked valid.
  assign ctl_ok    = ctl_body[CTL_BODY_W-1] && !ctl_crc_bad && link_active;
  assign ctl_nack  = ctl_body[CTL_BODY_W-2];
  assign ctl_seq   = ctl_body[SEQ_W-1:0];

  assign ack_delta  = ctl_seq + SEQ_W'(1) - ack_seq;
  assign nack_off   = ctl_seq - ack_seq;
  // A cumulative ACK must cover at least one new flit that is still outstanding.
  // Stale or out-of-range ACKs wrap to a large distance and are ignored.
  assign ack_apply  = ctl_ok && !ctl_nack && (ack_delta != '0) && (ack_delta <= outstanding);
  // A NACK rewinds TX only if the sequence number is still in the buffer.
  assign nack_apply = ctl_ok &&  ctl_nack && (nack_off < outstanding);

  // Retry timer: counts clocks while flits are unacknowledged and neither an
  // ACK nor a NACK made progress. At the limit TX goes back to the oldest
  // unacknowledged flit.
  localparam int RTO_W = $clog2(RTO_CYCLES + 1);
  logic [RTO_W-1:0] rto_cnt;
  logic             rto_fire;
  assign rto_fire = link_active && (outstanding != '0) && (rto_cnt == RTO_W'(RTO_CYCLES - 1));

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      rto_cnt        <= '0;
      timeout_sticky <= 1'b0;
    end else begin
      if (!link_active || (outstanding == '0) || ack_apply || nack_apply || rto_fire)
        rto_cnt <= '0;
      else
        rto_cnt <= rto_cnt + 1'b1;
      if (rto_fire) timeout_sticky <= 1'b1;
    end
  end

  always_comb begin
    ack_next     = ack_apply ? (ctl_seq + SEQ_W'(1)) : ack_seq;
    tx_off       = tx_seq - ack_seq;
    // If the peer ACKed past where TX currently is (after an earlier rewind),
    // pull TX forward so it never re-sends acknowledged flits.
    tx_after_ack = (ack_apply && (tx_off < ack_delta)) ? ack_next : tx_seq;
    if (nack_apply)
      tx_next = ctl_seq;                       // go back N
    else if (rto_fire)
      tx_next = ack_next;                      // timeout: back to the oldest unacked flit
    else if (tx_send)
      tx_next = tx_after_ack + SEQ_W'(1);
    else
      tx_next = tx_after_ack;
    wr_next = tx_write ? (wr_seq + SEQ_W'(1)) : wr_seq;
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      wr_seq            <= '0;
      tx_seq            <= '0;
      ack_seq           <= '0;
      tx_overrun_sticky <= 1'b0;
      replay_full_sticky <= 1'b0;
    end else begin
      wr_seq  <= wr_next;
      tx_seq  <= tx_next;
      ack_seq <= ack_next;
      if (core_in_valid && !link_active)
        tx_overrun_sticky <= 1'b1;
      if (core_in_valid && link_active && tx_full)
        replay_full_sticky <= 1'b1;
    end
  end

  // -----------------------------------------------------------------
  // RX path: in-order accept, CRC check, ACK/NACK generation
  // -----------------------------------------------------------------
  logic [FLIT_BITS-1:0] rx_flit_bits;
  logic [SEQ_W-1:0]     rx_seq, rx_seq_exp, rx_dist;
  logic [CRC_W-1:0]     rx_crc;
  logic                 rx_fire;       // a word is received on an active link
  logic                 rx_crc_bad;
  logic                 rx_is_exp, rx_is_gap, rx_dup;
  logic                 rx_accept;     // deliver to the router
  logic                 rx_send_nack, rx_seq_err;
  logic                 rx_pending;    // a NACK is outstanding (replay in progress)
  logic                 rx_pending_next;
  logic [CTL_BODY_W-1:0] ctl_body_tx;
  logic [CTL_W-1:0]     ctl_word;

  assign rx_flit_bits = phy_rx_data[FLIT_BITS-1:0];
  assign rx_seq       = phy_rx_data[FLIT_BITS +: SEQ_W];
  assign rx_crc       = phy_rx_data[FLIT_BITS+SEQ_W +: CRC_W];
  assign rx_fire      = phy_rx_valid && link_active;
  assign rx_crc_bad   = (crc8({rx_flit_bits, rx_seq}) != rx_crc);
  assign rx_dist      = rx_seq - rx_seq_exp;            // forward distance from expected
  assign rx_is_exp    = (rx_dist == '0);
  assign rx_is_gap    = (rx_dist != '0) && (rx_dist < SEQ_W'(1 << (SEQ_W-1)));

  assign rx_dup       = rx_fire && !rx_crc_bad && !rx_is_exp && !rx_is_gap;   // already accepted
  assign rx_accept    = rx_fire && !rx_crc_bad && rx_is_exp;
  // NACK on any CRC failure, or on a gap when no replay is already in progress.
  // A gap while a replay is in progress is just the tail of the same error.
  assign rx_send_nack = rx_fire && (rx_crc_bad || (rx_is_gap && !rx_pending));
  assign rx_seq_err   = rx_fire && !rx_crc_bad && rx_is_gap && !rx_pending;

  always_comb begin
    if (rx_crc_bad)       rx_pending_next = 1'b1;
    else if (rx_accept)   rx_pending_next = 1'b0;
    else if (rx_seq_err)  rx_pending_next = 1'b1;
    else                  rx_pending_next = rx_pending;
  end

  // Control word registered toward the peer (one per cycle at most)
  // A duplicate is dropped but re-ACKed (cumulative, latest accepted number).
  always_comb begin
    if (rx_send_nack)     ctl_body_tx = {1'b1, 1'b1, rx_seq_exp};
    else if (rx_accept)   ctl_body_tx = {1'b1, 1'b0, rx_seq};
    else if (rx_dup)      ctl_body_tx = {1'b1, 1'b0, SEQ_W'(rx_seq_exp - SEQ_W'(1))};
    else                  ctl_body_tx = '0;
    ctl_word = {crc4(ctl_body_tx), ctl_body_tx};
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      rx_seq_exp       <= '0;
      rx_pending       <= 1'b0;
      crc_error_sticky <= 1'b0;
      seq_error_sticky <= 1'b0;
      ctl_error_sticky <= 1'b0;
      cred_error_sticky <= 1'b0;
      seq_gap_open     <= 1'b0;
      seq_recovered_sticky <= 1'b0;
      core_out_valid   <= 1'b0;
      core_out_flit    <= '0;
      phy_ctl_tx       <= '0;
    end else begin
      core_out_valid <= rx_accept;
      phy_ctl_tx     <= ctl_word;
      rx_pending     <= rx_pending_next;
      if (rx_accept) begin
        core_out_flit <= flit_t'(rx_flit_bits);
        rx_seq_exp    <= rx_seq_exp + SEQ_W'(1);
      end
      if (rx_fire && rx_crc_bad) crc_error_sticky <= 1'b1;
      if (rx_seq_err)            seq_error_sticky <= 1'b1;
      if (rx_seq_err)            seq_gap_open     <= 1'b1;
      else if (rx_accept)        seq_gap_open     <= 1'b0;
      if (rx_accept && seq_gap_open) seq_recovered_sticky <= 1'b1;
      if (!cred_ok)              cred_error_sticky <= 1'b1;
      if (link_active && ctl_crc_bad) ctl_error_sticky <= 1'b1;
    end
  end

endmodule : ucie_d2d_adapter
