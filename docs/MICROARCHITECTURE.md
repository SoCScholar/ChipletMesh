# ChipletMesh micro-architecture

This document describes what the RTL in `rtl/` does, cycle by cycle. Every statement was checked
against the source files and, where it is a number, against a simulation. Names in `code font` are
signals or parameters in the RTL.

Contents: [1 Hierarchy](#1-hierarchy) · [2 Flit and PHY word](#2-flit-and-phy-word) ·
[3 Router](#3-router) · [4 Credits](#4-credit-based-flow-control) · [5 Adapter](#5-die-to-die-adapter) ·
[6 Timing](#6-timing-of-one-hop) · [7 Per die](#7-what-one-die-contains) ·
[8 Known weak points](#8-known-weak-points)

---

## 1. Hierarchy

```mermaid
flowchart TB
  top["mesh_2x4_top<br/>2 rows x 4 columns"]
  top --> R["router_xy x 8<br/>one per die"]
  top --> C["chiplet_core_stub x 8<br/>test traffic only"]
  top --> L["ucie_d2d_link x 10<br/>6 east-west + 4 north-south"]
  L --> A["ucie_d2d_adapter x 2 per link<br/>20 in total"]
  pkg[("pkg_noc_defs<br/>constants and types")] -.-> R
  pkg -.-> A
```

A **die** in this design is one router plus the adapters at its edges. The core stub is only a
traffic generator and sink for the test benches, so it is not counted as part of a die.

| Module | Count | What it is |
|---|---:|---|
| `router_xy` | 8 | 5-port router, 2 VCs per port, XY routing |
| `ucie_d2d_adapter` | 20 | one end of a die-to-die link (two per link) |
| `ucie_d2d_link` | 10 | two adapters cross-wired through the bump interface |
| `chiplet_core_stub` | 8 | stands in for a compute core (not synthesized in the results) |

The mesh, with the router port used for each neighbour (`L`=0, `N`=1, `S`=2, `E`=3, `W`=4; **+Y is South**):

<p align="center"><img src="mesh.svg" width="560" alt="2x4 mesh of eight chiplets"></p>

---

## 2. Flit and PHY word

<p align="center"><img src="flit_format.svg" width="900" alt="Flit and PHY word layout"></p>

All widths come from `pkg_noc_defs.sv`:

| Constant | Value | Meaning |
|---|---:|---|
| `COORD_W` | 4 | bits per coordinate, so up to 16 x 16 |
| `PAYLOAD_W` | 128 | payload bits |
| `VC_NUM`, `VC_W` | 2, 1 | virtual channels per port |
| `FLIT_BITS` | 147 | 4 x 4 + 1 + 2 + 128 |
| `SEQ_W`, `CRC_W` | 8, 8 | link sequence number and CRC |
| `PHY_W` | 163 | 147 + 8 + 8 |
| `CTL_W` | 10 | ACK/NACK word `{valid, nack, seq[7:0]}` |
| `VC_DEPTH` | 4 | flits per VC FIFO, and the initial credits |
| `REPLAY_DEPTH` | 16 | flits in the adapter's replay buffer |

Only single-flit packets are implemented. The type field has `SINGLE/HEAD/BODY/TAIL` encodings, but
the router ignores it.

---

## 3. Router

<p align="center"><img src="router_microarch.svg" width="940" alt="Router micro-architecture"></p>

### 3.1 Input side

Each of the 5 input ports has one FIFO per VC: 4 entries of 147 bits. A flit that arrives with
`in_valid` set is pushed into the FIFO selected by its `vc_id` field. The FIFO storage in the RTL
is one flat array, `fifo[(port*VC_NUM + vc)*VC_DEPTH + slot]`, with separate write pointer, read
pointer and occupancy counter per FIFO.

If a flit arrives at a full FIFO it is not stored and `overflow_sticky` is set. This cannot happen
while the credit protocol is respected, and the tests check that it stays clear.

### 3.2 Route computation

The head flit of each of the 10 FIFOs is routed in the same cycle it is a candidate. Routing is
dimension-order XY, from the router's own `X_COORD`/`Y_COORD` and the flit's `dest_x`/`dest_y`:

1. same x and y: Local;
2. destination x greater: East; smaller: West;
3. otherwise destination y greater: South; smaller: North.

XY routing never turns from the Y dimension back to the X dimension, which removes the cyclic
dependency that causes deadlock in a mesh. It is therefore deadlock-free for the single-flit
packets used here. The two VCs are used for traffic classes chosen by the sender; they are not
needed for deadlock avoidance, and a flit keeps its VC on every hop.

### 3.3 Switch allocation

The allocator is combinational and runs once per cycle. In pseudo-code (`always_comb` in `router_xy.sv`):

```
in_busy[*] = 0
for op in 0..4:                       # output ports in fixed order L,N,S,E,W
    for k in 0..4:                    # input ports, starting at rr_ptr[op]
        ip = (rr_ptr[op] + k) % 5
        for v in 0..1:                # VC0 first, then VC1
            if no winner yet for op
               and not in_busy[ip]
               and FIFO(ip, v) is not empty
               and route(head of FIFO(ip, v)) == op
               and dn_cred[op][v] != 0:
                    winner[op] = (ip, v)
    if winner[op]: in_busy[ip] = 1
```

What this means in hardware:

- **One flit per output port per cycle**, and **one flit per input port per cycle** (the
  `in_busy` flag stops two VCs of the same input port from both winning).
- **Round robin over input ports** per output, via `rr_ptr[op]`, which is set to the winner + 1.
- **VC0 has fixed priority over VC1** inside one input port.
- **Output ports are served in fixed order.** If VC0 and VC1 of one input port want different
  outputs, the lower-numbered output gets the input first. This is a fixed priority, not round robin.
- A candidate wins only if the downstream VC has a credit (`dn_cred != 0`).

Because `in_busy` is updated by output 0, read by output 1, and so on up to output 4, the five
output arbiters are chained one after another. This serial chain is the likely critical path: see
[section 8](#8-known-weak-points).

### 3.4 Output side

A winning flit is copied from its FIFO head into the registered output for its port
(`out_flit`, `out_valid`) at the end of the cycle. The FIFO read pointer advances, and the credit
for the freed slot is returned upstream in the same cycle (it is `pop`, wired straight to
`in_credit_flat`).

**Latency of a router: 2 cycles.** Cycle 1 writes the flit into the FIFO. Cycle 2 routes,
allocates and loads the output register.

---

## 4. Credit-based flow control

Every sender holds one counter per (output port, VC), `dn_cred`, reset to `VC_DEPTH` = 4, which is
the receiver's FIFO depth.

- A flit sent on VC *v* decrements `dn_cred[op][v]`.
- A credit pulse returned on VC *v* increments it.
- A sender may send only while the counter is non-zero.

Hence the sender can never be more than 4 flits ahead of the receiver on one VC, and the receiving
FIFO cannot overflow.

On a die-to-die link the credit travels like this: the receiving router's `pop` becomes
`core_out_credit` of its adapter, which is passed unchanged to `phy_cred_tx`; on the other die it
arrives on `phy_cred_rx` and is passed unchanged to `core_in_credit`, which is the sending
router's `out_credit_flat`. **The adapter holds no credit state and never stalls the router.** The
credit wires are not covered by the link's CRC (see [section 8](#8-known-weak-points)).

**Sizing rule.** The credit loop must cover the round-trip time, or the link idles while it waits
for credits. In the RTL one credit loop across a link takes 5 cycles. For `V` VCs of depth `D`
and a link with `d` extra cycles of delay in each direction, the paper's rule is

```
V * D >= 2*d + 5
```

(measured and modelled in the paper, Section 7). With V = 2 and D = 4 there are 8 slots, which
covers `d` up to 1.5 extra cycles per direction.

---

## 5. Die-to-die adapter

<p align="center"><img src="adapter_microarch.svg" width="940" alt="Adapter micro-architecture"></p>

The adapter sits between one router port and the bump interface. It has two independent data
paths and a small control path.

### 5.1 Link training

`LT_RESET → LT_TRAIN → LT_ACTIVE`. `LT_TRAIN` counts 256 cycles, so the link is active about 258
cycles after reset. Until then `link_active` is low and a flit offered by the router sets
`tx_overrun_sticky`. This is a fixed-delay stand-in for the UCIe sideband training sequence,
not an implementation of it.

### 5.2 Transmit path

1. The router's flit is written into the **replay buffer** (16 entries, written at `wr_seq`).
2. Three counters track it: `wr_seq` (next write), `tx_seq` (next to put on the wire) and
   `ack_seq` (oldest not yet acknowledged). Always `ack_seq <= tx_seq <= wr_seq`, modulo 256.
3. Each cycle in which `tx_seq != wr_seq`, the flit at `tx_seq` is read out and framed as
   `{crc8({flit, seq}), seq, flit}`, 163 bits, and sent.
4. A cumulative ACK for sequence *s* moves `ack_seq` to *s*+1, which frees buffer entries. Stale
   or out-of-range ACKs are ignored.
5. A NACK for sequence *s* sets `tx_seq = s`, so everything from *s* on is sent again
   (**go-back-N**). If an ACK arrives that is past `tx_seq` after a rewind, `tx_seq` is pulled
   forward so already acknowledged flits are not resent.

Because the router only sends when it holds a credit, at most `VC_NUM * VC_DEPTH` = 8 flits are
unacknowledged-and-unconsumed at once. The replay buffer has 16 entries for margin against ACK
latency. If it were ever full, `replay_full_sticky` is set.

### 5.3 Receive path

For every received word on an active link:

1. recompute the CRC over `{flit, seq}` and compare;
2. compare `seq` with `rx_seq_exp`, the next expected sequence number;
3. **accept** only if the CRC is good and `seq == rx_seq_exp`: the flit goes to a register
   (`core_out_flit`, `core_out_valid`), `rx_seq_exp` increments, and an ACK is sent;
4. otherwise drop the flit. A CRC failure sends a NACK for `rx_seq_exp` and sets
   `crc_error_sticky`. A forward gap in the sequence numbers sends one NACK and sets
   `seq_error_sticky`; further out-of-order words of the same burst (the tail of one error) are
   dropped without more NACKs while `rx_pending` is set. Duplicates caused by a rewind are
   dropped silently.

**Latency of the adapter: 2 cycles** (replay buffer read to the PHY word, then the receive
register on the other die). One hop = router 2 + adapter 2 = **4 cycles**.

### 5.4 Status flags

| Flag | Raised when | Recovered by the link? | In `link_err`? |
|---|---|---|---|
| `crc_error_sticky` | a received word failed its CRC | yes, by replay | no |
| `seq_error_sticky` | a gap appeared with no NACK outstanding | no | yes |
| `tx_overrun_sticky` | a flit was offered before `LT_ACTIVE` | no | yes |
| `replay_full_sticky` | a flit was offered with the replay buffer full | no | yes |

All flags are cleared only by reset. `mesh_err` in the top level is the OR of every router
`overflow_sticky` and every link's `link_err`.

---

## 6. Timing of one hop

```mermaid
sequenceDiagram
  participant A as Router A (die 1)
  participant X as Adapter A
  participant Y as Adapter B
  participant B as Router B (die 2)
  Note over A: cycle 0: flit in A's input FIFO
  A->>A: cycle 1: route, allocate, load output register
  A->>X: cycle 2: flit at adapter, written to replay buffer
  X->>Y: cycle 3: 163-bit word on the PHY
  Y->>B: cycle 4: accepted, in B's input FIFO
  B-->>A: later: B pops a flit, credit returns (loop: 5 cycles)
```

Measured on the RTL in Icarus Verilog 13: router 2 + adapter 2 = **4 cycles per hop**;
credit loop **5 cycles**; a corner-to-corner packet (3 hops east, 1 south, empty network) takes
**18 cycles** from source router input to destination router output.

---

## 7. What one die contains

In the 2x4 mesh each die has one router, so *per die* and *per node* are the same thing here.
What differs between dies is the number of neighbours, and with it the number of adapters,
because **an adapter is one end of a link**, so a die needs one adapter per neighbour.

| Die type | Dies | Neighbours | Adapters per die |
|---|---:|---:|---:|
| Corner: (0,0), (3,0), (0,1), (3,1) | 4 | 2 | 2 |
| Inner: (1,0), (2,0), (1,1), (2,1) | 4 | 3 | 3 |
| **Total adapters** | | | **4 x 2 + 4 x 3 = 20** (= 2 per link x 10 links) |

The router's unused ports are tied off, and a synthesis tool can remove the logic behind them.
`synth/run_yosys_die.sh` synthesizes a whole die this way. The measured result is in
`results/resources_per_die.csv` and in the README.

---

## 8. Known weak points

These are properties of the code as it is. None of them was hidden in the tests, but a reader
should know them.

1. **The allocator is one serial chain.** `in_busy` ripples through the five outputs. After
   technology mapping the router's longest path is more than twice the adapter's
   (see the README table for the measured numbers). A cell count is not a delay, so no clock
   frequency is claimed. Two standard fixes, **not implemented here**:
   - *Separable allocation:* first pick one VC per input port (5 independent arbiters), then
     pick one input per output port (5 independent arbiters). Both stages run in parallel, and
     there is no `in_busy` chain.
   - *Pipelining:* register the allocation result and send in the next cycle, at the price of
     a third router stage (one more cycle per hop, and a longer credit loop).
2. **Fixed priorities.** VC0 beats VC1 within an input port, and a lower-numbered output port
   gets an input first. Under saturation this can starve VC1, which the current tests do not probe.
3. **No retry timeout.** A flit lost outright (not corrupted) is only noticed when a later flit
   reveals the gap. A lost final flit stays unacknowledged until more traffic follows.
4. **The ACK/NACK word and the credit wires are assumed error-free.** They carry no CRC.
5. **Single-flit packets only.** There is no wormhole state in the router.
6. **The link is one 163-bit word per clock.** Lane count, data rate, SerDes, lane repair and
   clock-domain crossing are not modelled. The extra D2D delay used in the paper's buffer-sizing
   study exists only in the C model, not in the RTL.
7. **Only single-seed, uniform and two adversarial patterns were measured on the RTL**; see the paper.
