//==============================================================================
// pkg_noc_defs.sv
// Global parameters / typedefs for an 8-chiplet, 2x4 mesh Network-on-Chip
// with UCIe-style die-to-die (D2D) links between chiplets.
//==============================================================================
// Compile-time overrides (for example `iverilog -DVC_DEPTH_DEF=8`). The defaults
// are the design point of the paper; the sweeps in scripts/ override them.
`ifndef MESH_X_DEF
  `define MESH_X_DEF 4            // mesh columns
`endif
`ifndef MESH_Y_DEF
  `define MESH_Y_DEF 2            // mesh rows
`endif
`ifndef ALLOC_PAR_DEF
  `define ALLOC_PAR_DEF 0         // 0 serial switch allocator, 1 parallel (separable) allocator
`endif
`ifndef VC_DEPTH_DEF
  `define VC_DEPTH_DEF 4          // flits per input VC FIFO on the four mesh (die-to-die) ports
`endif
`ifndef VC_DEPTH_LOCAL_DEF
  `define VC_DEPTH_LOCAL_DEF `VC_DEPTH_DEF   // flits per VC FIFO on the local (core) port; default = same as mesh ports
`endif
`ifndef PAYLOAD_W_DEF
  `define PAYLOAD_W_DEF 128       // payload bits per flit (reduced only for formal runs)
`endif
`ifndef REPLAY_DEPTH_DEF
  `define REPLAY_DEPTH_DEF 16     // D2D replay buffer entries (power of two, < 2^(SEQ_W-1))
`endif
`ifndef D2D_DELAY_DEF
  `define D2D_DELAY_DEF 0         // extra cycles per direction added on every D2D link (modelling aid)
`endif

package pkg_noc_defs;

  // ---------------------------------------------------------------
  // Mesh geometry: 2 rows (Y) x 4 columns (X) = 8 chiplets
  // ---------------------------------------------------------------
  localparam int MESH_X       = `MESH_X_DEF;
  localparam int MESH_Y       = `MESH_Y_DEF;
  localparam int NUM_CHIPLETS = MESH_X * MESH_Y; // 8 by default
  localparam int ALLOC_PAR    = `ALLOC_PAR_DEF;

  localparam int COORD_W      = 4;  // bits per coordinate (supports up to 16x16 mesh)

  // ---------------------------------------------------------------
  // Flit format (single-flit packets)
  // ---------------------------------------------------------------
  localparam int PAYLOAD_W    = `PAYLOAD_W_DEF;                // data payload per flit
  localparam int VC_NUM       = 2;                  // virtual channels / port
  localparam int VC_W         = $clog2(VC_NUM);

  // Header: dest_x | dest_y | src_x | src_y | vc | flit_type
  localparam int FLIT_TYPE_W  = 2;                  // SINGLE/HEAD/BODY/TAIL
  localparam int HDR_W        = 4*COORD_W + VC_W + FLIT_TYPE_W;
  localparam int FLIT_W       = HDR_W + PAYLOAD_W;

  typedef enum logic [FLIT_TYPE_W-1:0] {
    FLIT_SINGLE = 2'b00,  // whole packet in one flit
    FLIT_HEAD   = 2'b01,
    FLIT_BODY   = 2'b10,
    FLIT_TAIL   = 2'b11
  } flit_type_e;

  typedef struct packed {
    logic [COORD_W-1:0]   dest_x;
    logic [COORD_W-1:0]   dest_y;
    logic [COORD_W-1:0]   src_x;
    logic [COORD_W-1:0]   src_y;
    logic [VC_W-1:0]      vc_id;
    flit_type_e           ftype;
    logic [PAYLOAD_W-1:0] payload;
  } flit_t;

  localparam int FLIT_BITS = 4*COORD_W + VC_W + FLIT_TYPE_W + PAYLOAD_W;  // = $bits(flit_t)

  // ---------------------------------------------------------------
  // Router ports (5-port: Local, North, South, East, West)
  // ---------------------------------------------------------------
  typedef enum logic [2:0] {
    PORT_L = 3'd0,
    PORT_N = 3'd1,
    PORT_S = 3'd2,
    PORT_E = 3'd3,
    PORT_W = 3'd4
  } port_e;
  localparam int NUM_PORTS = 5;

  // Per-input-VC FIFO depth. This is also the initial credit count the
  // upstream sender holds for each (port, VC) it may send into.
  localparam int VC_DEPTH  = `VC_DEPTH_DEF;        // mesh ports (and the maximum over all ports)
  localparam int VC_DEPTH_LOCAL = `VC_DEPTH_LOCAL_DEF; // local port; a power of two, 2 <= VC_DEPTH_LOCAL <= VC_DEPTH
  localparam int CREDIT_W  = $clog2(VC_DEPTH+1);

  // Credit vector for one router port: one bit per VC, bit v = "one slot
  // freed in VC v". A full router's credit bus is NUM_PORTS*VC_NUM bits,
  // indexed as [port*VC_NUM + vc].
  localparam int CRED_VEC_W = NUM_PORTS * VC_NUM;

  // ---------------------------------------------------------------
  // D2D link framing
  //   Each D2D flit on the PHY is {crc, seq, flit}.
  // ---------------------------------------------------------------
  localparam int CRC_W     = 8;
  localparam int SEQ_W     = 8;
  localparam int PHY_W     = FLIT_BITS + SEQ_W + CRC_W;

  // Replay buffer (go-back-N). Must be a power of two and well below
  // 2^(SEQ_W-1) so that sequence distance can be read modulo 2^SEQ_W.
  // The sender never has more than VC_NUM*VC_DEPTH unacknowledged flits
  // (credits bound them), so 16 leaves margin for ACK latency.
  localparam int REPLAY_DEPTH = `REPLAY_DEPTH_DEF;

  // Reverse-direction control word on the PHY: {crc4, valid, nack, seq}.
  // The 4-bit CRC (x^4 + x + 1) covers the 10-bit body. An idle word is all
  // zeros and carries a valid CRC. The code detects every error of up to 3 bits
  // and every burst of up to 4 bits in the 14-bit word.
  localparam int CTL_CRC_W  = 4;
  localparam int CTL_BODY_W = 2 + SEQ_W;
  localparam int CTL_W      = CTL_BODY_W + CTL_CRC_W;

  // Credit wires of a link: one pulse per VC plus one even-parity bit over the pulses.
  localparam int CRED_PHY_W = VC_NUM + 1;

  // Extra delay added to every D2D link, per direction, in cycles. It models
  // the SerDes and trace flight time that the one-word-per-clock link omits.
  // 0 means no extra registers (the design point of the synthesis numbers).
  localparam int D2D_DELAY = `D2D_DELAY_DEF;

  // ---------------------------------------------------------------
  // UCIe-style bandwidth parameters. These are ANALYTICAL ONLY: the RTL
  // moves one PHY word (PHY_W bits) per clock per link and does not
  // consume these values. They document the target bonded-lane bandwidth.
  // ---------------------------------------------------------------
  localparam int NUM_LANES = 64;     // bonded lanes per D2D link (per direction)
  localparam int LANE_GBPS = 16;     // Gb/s per lane (UCIe-Standard-ish)
  // -> 64 * 16 Gb/s = 1024 Gb/s = 128 GB/s raw, per direction, per link

endpackage : pkg_noc_defs
