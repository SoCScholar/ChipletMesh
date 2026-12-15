# ChipletMesh

**An open chiplet network-on-chip, and why die-to-die latency needs deeper buffers.**

![status](https://img.shields.io/badge/status-research%20prototype-orange)
![Icarus](https://img.shields.io/badge/Icarus%20Verilog-13.0-blue)
![Verilator](https://img.shields.io/badge/Verilator-5.054-blue)
![Yosys](https://img.shields.io/badge/Yosys-0.71-blue)
![language](https://img.shields.io/badge/SystemVerilog-IEEE%201800-lightgrey)

ChipletMesh is an open SystemVerilog design of a chiplet network. Eight chiplets sit in a 2×4 mesh.
Each chiplet has a 5-port router with virtual channels, and every chiplet-to-chiplet edge is a
UCIe-style die-to-die (D2D) link with link training, CRC-8, sequence numbers, link-level retry with a retry timeout and a CRC-protected ACK/NACK word.
Credit-based flow control spans the on-chip hops and the D2D links, so no buffer can overflow.

<p align="center">
  <img src="docs/mesh.svg" alt="Eight chiplets in a 2x4 mesh connected by ten D2D links" width="620">
</p>

> **Status: research prototype.** The RTL passes its tests in **Icarus Verilog 13** and **Verilator 5.054**
> and synthesizes with **Yosys**. It has **not** been placed and routed, run on an FPGA or built in
> silicon, so there is no clock-frequency or power figure. See [Limitations](#limitations).

**Repository:** <https://github.com/SoCScholar/ChipletMesh>

---

## Contents

[Quick start](#quick-start) · [Architecture](#architecture-at-a-glance) · [Results](#results) ·
[Resources per die](#resources-per-die-fpga) · [Tools and flows](#open-source-tools-and-what-each-is-for) ·
[Limitations](#limitations) · [Roadmap](#roadmap) · [Citing](#citing)

## Quick start

```bash
git clone https://github.com/SoCScholar/ChipletMesh.git
cd ChipletMesh
bash scripts/setup_ubuntu.sh      # or see docs/INSTALL.md (conda, OSS CAD Suite)
make check-tools                  # which tools are installed
make test                         # Icarus and Verilator, mesh test and link test
```

`make test` ends with `=== all four simulations passed (Icarus and Verilator) ===`.

| Command | What it does | Tool |
|---|---|---|
| `make sim` | mesh test: 68 packets, directed and congestion traffic | Icarus |
| `make test-variants` | the mesh test at 4x2 and 4x4, both allocators (68 and 132 packets, scoreboard on each) | Icarus |
| `python3 scripts/local_depth_sweep.py` | throughput and latency with a shallower local-port FIFO (`VC_DEPTH_LOCAL_DEF`) | Verilator |
| `make formal` | unbounded proof of 76 router assertions (no overflow, credit limits, XY routing) for both allocators; flit conservation is **not** proved (see `formal/README.md`) | Yosys + ABC |
| `make mutation` | switches one adapter feature off at a time and checks that the link test fails | Icarus |
| `make replay` | link test: six fault-injection phases (bit errors, lost word, lost last flit, corrupted ACKs, lost NACK, corrupted credit words) | Icarus |
| `make sim-neg` | scoreboard self-check: a deliberately wrong expectation must make the mesh test fail | Icarus |
| `make vl-sim`, `make vl-replay` | the same two tests | Verilator 5 |
| `make perf RATE=0.3` / `make vl-perf RATE=0.3` | one random-traffic run | Icarus / Verilator |
| `make lint` | lint of the whole design (clean exit) | Verilator |
| `make synth-yosys` | LUT / FF counts, Xilinx 7-series mapping | Yosys |
| `make alloc-mesh` | serial vs parallel switch allocator on 4x2 and 4x4 meshes (`AM_ARGS=--quick`) | Verilator |
| `make synth-alloc` | router depth and size for both allocators | Yosys |
| `make workloads` | workload-shaped traffic (stencil, FFT-like, stream, pointer chase) over buffer depth and D2D delay (`WL_ARGS=--quick` for a short run) | Verilator |
| `make synth-ecp5` | same for Lattice ECP5 (the nextpnr target) | Yosys |
| `make per-die` | resources of a whole corner die and inner die | Yosys |
| `make synth-depth` | logic depth in LUT6 levels | Yosys |
| `make model`, `model-sweep`, `figures` | C model sweeps and Figures 5-7 | gcc, Python |
| `make vl-perf-build` then `make rtl-sweep` | latency vs load on the RTL, 5 seeds per point (a few minutes) | Verilator |
| `make delay-sweep` (`DELAY_ARGS=--quick` for a short run) | saturation throughput vs link delay and FIFO depth on the RTL (builds 15 variants; about 10 min) | Verilator |

Full install guide: [`docs/INSTALL.md`](docs/INSTALL.md).

## Architecture at a glance

```mermaid
flowchart LR
  subgraph die1["Die (x,y)"]
    core["core / traffic stub"] <--> R1["router_xy<br/>5 ports, 2 VCs"]
    R1 <--> A1["ucie_d2d_adapter<br/>one per neighbour"]
  end
  A1 <==>|"163-bit word per cycle<br/>+ credits + ACK/NACK"| A2
  subgraph die2["Neighbouring die"]
    A2["ucie_d2d_adapter"] <--> R2["router_xy"]
    R2 <--> core2["core / traffic stub"]
  end
```

| Block | Function | Size |
|---|---|---|
| `router_xy` | XY routing, 2 VCs per port, 4-flit FIFO per VC, credit flow control, round-robin allocator | 2 cycles |
| `ucie_d2d_adapter` | training FSM, CRC-8 + sequence framing, 16-entry replay buffer, go-back-N retry, retry timeout, CRC-4 on the ACK/NACK word | 2 cycles |
| one hop | router + adapter | **4 cycles** |
| credit loop across a link | | **5 cycles** |

**Router** (click for the full figure in [`docs/MICROARCHITECTURE.md`](docs/MICROARCHITECTURE.md)):

<p align="center"><img src="docs/router_microarch.svg" alt="Router micro-architecture" width="900"></p>

**Die-to-die adapter:**

<p align="center"><img src="docs/adapter_microarch.svg" alt="Adapter micro-architecture" width="900"></p>

**Flit and PHY word:**

<p align="center"><img src="docs/flit_format.svg" alt="Flit and PHY word" width="900"></p>

The micro-architecture is described cycle by cycle, with the allocator pseudo-code, the credit
protocol, the replay logic and the known weak points, in
**[`docs/MICROARCHITECTURE.md`](docs/MICROARCHITECTURE.md)**.

## Repository layout

```text
rtl/        pkg_noc_defs.sv  router_xy.sv  ucie_d2d_adapter.sv  ucie_d2d_link.sv
            chiplet_core_stub.sv  mesh_top.sv
tb/         tb_mesh_noc.sv  tb_d2d_replay.sv  tb_perf.sv
model/      noc_model.c                       cycle-level C model, calibrated to the RTL
scripts/    rtl_sweep.py  model_sweep.py  plot_figures.py  per_die_resources.py
            check_tools.sh  setup_ubuntu.sh
synth/      run_yosys.sh  run_yosys_ecp5.sh  run_yosys_die.sh  run_yosys_depth.sh
            qualify.sh  die_wrap.sv           open-source synthesis (tested)
            run_vivado.tcl  run_yosys_slang.sh   (untested)
pnr/        openroad/  nextpnr/  vivado/        place and route (untested)
formal/     run_formal.sh  mutant_check.sh  README.md   router proofs (Yosys + ABC)
results/    CSV data, logs and figures behind the paper
docs/       MICROARCHITECTURE.md  INSTALL.md  PORTABILITY.md  PPA_AND_PNR.md  LICENSE_CHOICE.md  and the diagrams
CONTRIBUTING.md  CHANGELOG.md  CITATION.cff  .github/ (CI, issue and PR templates)
```

## Results

### Verification

| Test | Icarus 13.0 | Verilator 5.054 |
|---|:-:|:-:|
| Mesh test: 4 directed + 64 congestion packets, **per-packet scoreboard** and payload XOR check | pass, 68 of 68 | pass, 68 of 68 |
| Mesh test at 4×2 and 4×4 (68 and 132 packets), both allocators (`make test-variants`) | pass, 4 of 4 configurations | n/a |
| Scoreboard self-check: one expectation is corrupted on purpose (`make sim-neg`) | fails as it must | n/a |
| Link test, 6 phases, 100 flits each way: bit errors, a lost word, a lost last flit, corrupted ACK words, a lost NACK, corrupted credit words | pass | pass |
| Every flit ejected in every random-traffic run (all sweeps, 4x2 and 4x4): right die, header matches payload, no duplicate | pass (`SCOREBOARD FAIL` aborts a sweep) | pass |
| Mutation runs (`make mutation`): retry timeout / control-word CRC check / duplicate re-ACK / credit parity switched off | 11 / 2 / 1 / 3 checks fail (of 61; none fail unmodified) | n/a |
| Mesh test with extra link delay of 1, 4 and 12 cycles | pass | n/a |
| Random traffic, rate 0.02 → 0.019 56 accepted, 12.131 cycles | identical | identical |
| Random traffic, rate 0.30 → 0.298 88 accepted, 12.208 cycles | identical | identical |

The two simulators give the same numbers. Details of the checks are in the logs under
[`results/`](results/): after the mesh test no router overflowed, no link raised an error and no retry
timeout fired. In the link test, CRC errors were recovered by replay (104 and 101 words on the wire for
100 flits each way); a removed word was detected and flagged as a sequence error; a lost *last* flit,
which nothing follows to reveal the gap, was recovered by the retry timeout; corrupted ACK words were
ignored and counted; and a corrupted NACK was recovered by the timeout. The mutation runs show that
these tests fail when the mechanism they target is removed. They do not show that no other fault exists.

### Performance (2×4 mesh, 147-bit flits, 2 VCs × 4 slots)

<p align="center"><img src="results/fig5_latency_vs_load.png" alt="Latency versus offered load" width="640"></p>

- Low-load latency is about 12 cycles for uniform traffic (RTL, mean of five seeds). Saturation is
  about 0.76 flits per node and cycle (uniform), 0.50 (bit-complement) and 0.42 (hotspot).
- The calibrated C model matches the RTL within 1 % in latency up to a load of 0.3.

<p align="center"><img src="results/fig6_throughput_vs_d2d_delay.png" alt="Throughput versus D2D delay for several buffer depths" width="640"></p>

**The buffer-sizing rule.** Every cycle of extra D2D delay in each direction lengthens the credit
loop by two cycles. To keep a link busy, the buffering per link must cover that loop:

```text
V · D  ≥  t_rt  =  2d + 5          V = VCs, D = slots per VC, d = extra delay per direction
```

With V = 2 and D = 4 there are 8 slots, which is enough for about 1.5 extra cycles per direction.
The RTL has a configurable link delay (`D2D_DELAY_DEF`, a delay line on the data, credit and ACK wires)
and a configurable FIFO depth (`VC_DEPTH_DEF`), so the rule is measured on the design itself
(`make delay-sweep`, three seeds per point, saturating uniform traffic, flits per node and cycle;
each cell is RTL / model):

| D \ d | 0 | 2 | 4 | 8 | 12 |
|---:|---|---|---|---|---|
| 4  | 0.759 / 0.767 | 0.646 / 0.649 | 0.482 / 0.484 | 0.306 / 0.308 | 0.226 / 0.225 |
| 8  | 0.784 / 0.794 | 0.777 / 0.790 | 0.760 / 0.774 | 0.614 / 0.616 | 0.459 / 0.460 |
| 16 | 0.786 / 0.796 | 0.785 / 0.796 | 0.782 / 0.795 | 0.778 / 0.795 | 0.764 / 0.782 |

RTL and model differ by at most 2.3 % (mean 1.1 %) at these 15 points. Beyond them the model shows
throughput falling from 0.77 to 0.26 at 10 cycles of extra delay with D = 4 and recovering to 0.80 with D = 32.
The delay line is a modelling aid with no cost at the default `D2D_DELAY_DEF=0`; it stands in for SerDes and
trace delay and is not a PHY model.

<p align="center"><img src="results/fig7_scalability.png" alt="Scalability across mesh sizes" width="640"></p>

## Resources per die (FPGA)

**Per die and per node are the same thing in this design:** every die has exactly one router.
What differs between dies is the number of neighbours. An adapter is *one end of a link*, so a
die needs one adapter per neighbour: a corner die has 2 and an inner die has 3. The 2×4 mesh has
4 corner dies and 4 inner dies, so 4×2 + 4×3 = **20 adapters** (2 per link × 10 links).

Measured with Yosys 0.71 for Xilinx 7-series, synthesizing a whole die with its unused ports tied
off (`make per-die`). The core stub is not included. These are estimates after technology mapping,
not place-and-route results.

| | Dies | LUTs | Flip-flops | RAM32M (LUT-RAM) | Block RAM | DSP | CARRY4 |
|---|---:|---:|---:|---:|---:|---:|---:|
| **Corner die** (router + 2 adapters) | 4 | **3,723** | **4,485** | 50 | 0 | 0 | 100 |
| **Inner die** (router + 3 adapters) | 4 | **6,131** | **6,041** | 75 | 0 | 0 | 171 |
| **Mesh total** (8 dies) | 8 | **39,416** | **42,104** | 500 | 0 | 0 | 1,084 |
| *Building blocks, synthesized alone:* | | | | | | | |
| `router_xy` (all 5 ports in use) | | 4,351 | 6,718 | 0 | 0 | 0 | 34 |
| `ucie_d2d_adapter` | | 723 | 222 | 25 | 0 | 0 | 27 |

- **No DSP blocks and no block RAM.** There is no multiplier. The router's FIFOs are flip-flops
  (5,880 of the router's 6,718), and the adapter's 16-entry replay buffer maps to LUT RAM. Each
  RAM32M occupies the four LUTs of one memory-capable slice, on top of the LUT count above.
- **Why a die has far fewer flip-flops than "router + adapters".** A router synthesized alone keeps all 5
  ports. Inside a die the unused ports are tied off, and the tool removes their FIFOs: the corner die has
  3,528 FIFO flip-flops (3 used ports × 2 VCs × 4 slots × 147 bits) instead of 5,880. Adding the
  standalone numbers gives 49,268 LUTs and 58,184 flip-flops for the mesh, which overstates the LUTs
  by 25 % and the flip-flops by 38 %
  ([`results/resources_per_die.csv`](results/resources_per_die.csv) has both).
- **Cost of the retry timeout, control-word CRC and duplicate re-ACK:** the adapter (with the credit parity) grew from 692 to 723 LUTs
  and from 206 to 222 flip-flops, and its longest logic path from 24 to 27 LUT6 levels, because the CRC-4
  of the ACK word is computed after the flit's CRC check in the same cycle.
- **Other FPGA family (Lattice ECP5, `make synth-ecp5`):** router 10,817 LUT4, 6,570 flip-flops;
  adapter 1,339 LUT4, 222 flip-flops, 37 distributed-RAM blocks; no block RAM, no multipliers.
- **Run-to-run variation:** the router's LUT count was 3,897, 3,940 and 4,351 in three Yosys runs of the same logic
  (the tool maps wide multiplexers differently; up to 12 % apart); flip-flop counts were identical. Quote LUTs to about 10 %.

### Timing: what is and is not known

No clock frequency is given, because none was measured: that needs place and route, which could
not be run here ([`docs/PPA_AND_PNR.md`](docs/PPA_AND_PNR.md)).

Logic depth, measured register to register with Yosys and mapped to 6-input LUTs (`make synth-depth`):

| Block | Longest path, LUT6 levels |
|---|---:|
| `ucie_d2d_adapter` alone | 27 |
| `router_xy` alone | 63 |
| Corner die (router + 2 adapters) | 61 |
| Inner die (router + 3 adapters) | 80 |

- The router is about 2.3 times as deep as the adapter. Its deepest path starts at a FIFO read pointer
  and runs through the head-of-line read, the routing function and the switch allocator (it passes
  through the `pop` signal). The adapter's deepest path runs through the CRC check of a received word and on into the CRC-4 of the ACK word built from it.
- The allocator serves the five output ports one after another (`in_busy` ripples from output 0 to
  output 4), so it is one serial chain. It is the likely limit on the clock. Fixes: arbitrate in parallel
  (separable allocation) or pipeline it. Neither is implemented; see
  [`docs/MICROARCHITECTURE.md`](docs/MICROARCHITECTURE.md#8-known-weak-points).
- **A LUT level is not a delay.** Routing dominates delay on an FPGA, so no MHz figure is given. The
  numbers move with context (the router is 63 alone and 61 to 80 inside a die, because the tool
  restructures the logic), so use them to compare blocks, not as a prediction.

## Switch allocator options and mesh size

Two compile-time options (defines, default in `rtl/pkg_noc_defs.sv`):

| Define | Meaning | Default |
|---|---|---|
| `ALLOC_PAR_DEF` | 0 serial switch allocator (the original), 1 parallel input-first separable allocator | 0 |
| `MESH_X_DEF`, `MESH_Y_DEF` | mesh columns and rows (the top module is `mesh_top` (renamed from `mesh_2x4_top`)); the directed testbench `tb_mesh_noc` is written for 4x2 only | 4, 2 |

Measured on the RTL (`make alloc-mesh`, `make synth-alloc`; `results/rtl_alloc_mesh.csv`, `results/rtl_delay_sweep_4x4.csv`):

| | serial | parallel |
|---|---:|---:|
| Router longest path, LUT6 levels (Yosys) | 63 | 31 |
| Router LUTs / flip-flops (Yosys, Xilinx 7-series) | 4,351 / 6,718 | 4,517 / 6,718 |
| Uniform saturation throughput, 4x2 / 4x4 mesh | 0.759 / 0.699 | 0.702 / 0.654 |
| Hotspot saturation throughput, 4x2 / 4x4 | 0.461 / 0.265 | 0.450 / 0.263 |
| Low-load latency, uniform, 4x2 / 4x4 | 12.0 / 14.4 | same |

The parallel allocator halves the logic depth for 4 % more LUTs and loses 6 to 8 % of the uniform saturation
throughput. Whether it pays depends on the clock gain, which needs place and route
(`docs/PPA_AND_PNR.md`, section 5). The depth figure moves with the way the source is written (the same logic
measured 58 before it was put into a generate block and 63 after), so compare only builds from the same source.
Both allocators pass the 4x2 mesh test with its scoreboard. The 4x4 runs are throughput and latency
measurements with no mesh error and no dropped injection; there is no directed functional test at that size.
4x4 RTL against the model: 0.699 vs 0.714 (D=4) and 0.783 vs 0.803 (D=32) without delay, 0.231 vs 0.232 and 0.782 vs 0.801 at 10 extra cycles.

## Workload-shaped traffic (not real benchmarks)

`tb/tb_perf.sv` has traffic patterns that copy the *network behaviour* of common benchmark classes. No program
runs: there is no CPU in this design. `make workloads` runs them on the RTL (594 runs, 3 seeds, D in {4, 16}
router buffer slots, d in {0, 4, 12} extra D2D cycles per direction). Results: `results/rtl_workloads.csv`.

| Pattern id | Stands for | Behaviour |
|---|---|---|
| 0 | uniform random (graph analytics, GAP) | reference |
| 3 | stencil, HPCG | each die sends to a random mesh neighbour |
| 4 | FFT-like exchange | perfect shuffle (rotate the node index); dies 0 and 7 stay silent |
| 5 | STREAM | 7 dies send requests to the memory die (`+memdie`), which answers each one; latency is the round trip |
| 6 | pointer chasing (lmbench) | die 0 keeps one request in flight to a random die; round-trip latency |

Settings you can change: `+rate` (offered flits per die per cycle), `+pattern`, `+memdie`, `+seed`, `+warm/+meas/+drain`;
at build time `VC_DEPTH_DEF` (router buffer slots), `D2D_DELAY_DEF` (extra cycles per link and direction),
`REPLAY_DEPTH_DEF`. Not modelled: memory service time, packet sizes above one flit, cache behaviour.

Measured (mean over 3 seeds; peak = highest accepted flits/die/cycle in the sweep):

| Pattern | Peak accepted, d=0 | Round-trip / latency at low load, d=0 / 4 / 12 | Needs deeper buffers at d=12? |
|---|---:|---|---|
| uniform | 0.76 (D=4), 0.78 (D=16) | 12.0 / 20.1 / 36.1 | yes: 0.23 at D=4, 0.77 at D=16 |
| neighbour | 0.80 | 8.0 / 12.0 / 20.0 | yes: 0.50 at D=4 |
| shuffle | 0.60 | 12.6 / 21.1 / 38.3 | yes: 0.21 at D=4 |
| stream | 0.25 (= 1 request per cycle at the memory die) | 25.8 / 43.6 / 79.0 | peak drops to 0.12 at D=4 |
| pointer chase | n/a (latency only) | 26.3 / 43.5 / 80.2 | no (one packet in flight) |

The stream peak is set by the memory die's single local port (1 flit/cycle in, 1 out), not by the buffers.
Runs above saturation do not drain; these are marked `drained=0` in the CSV.

## Open-source tools, and what each is for

| Stage | Tool | Status in this repository |
|---|---|---|
| Simulation | Icarus Verilog 13, Verilator 5 | **tested**, results identical |
| Lint | Verilator `--lint-only -Wall` | **tested**, clean exit with documented waivers |
| Logic synthesis, FPGA estimates | Yosys: Xilinx 7-series and Lattice ECP5 mappings | **tested** |
| Waveforms | GTKWave | for debugging; not scripted |
| FPGA place and route, open | nextpnr-ecp5 (Project Trellis) | **untested**; needs an I/O wrapper, see `docs/PPA_AND_PNR.md` |
| FPGA place and route, vendor | Vivado | **untested** (`synth/run_vivado.tcl`) |
| ASIC place and route, open | OpenROAD-flow-scripts with the IHP SG13G2 PDK | **untested** (`pnr/openroad/`) |
| Static timing | OpenSTA (inside OpenROAD), Vivado timing | untested |
| Power | needs switching activity from simulation plus the P&R tool | not done |

"Untested" means the files were written but the tool could not be installed where this project was
prepared, so they have never been executed. Expect to adjust them.

**Why some constructs are written the way they are.** The RTL uses a SystemVerilog `package`
(a shared set of constants and types, standard IEEE 1800 and not decoration). Open-source tools
support different subsets of the language, so a few constructs are avoided or rewritten: see the
table in [`docs/PORTABILITY.md`](docs/PORTABILITY.md). The one to remember: Yosys can read a file,
warn, and silently drop most of the logic. `make synth-yosys` therefore fails if the router has fewer
than 5,880 flip-flops or any undriven wire.


### Per-port buffer depth

The four mesh ports face a die-to-die link and need deep FIFOs; the local port faces the core, one hop away.
`VC_DEPTH_DEF` sets the mesh-port depth and `VC_DEPTH_LOCAL_DEF` the local-port depth (default: same, so nothing changes).
Both must be powers of two, with 2 <= local <= mesh. Measured on the RTL (4x2 mesh, uniform traffic, 5 seeds):

| mesh depth / local depth / added D2D delay | saturation (flits/node/cycle) | latency at load 0.05 |
|---|---|---|
| 4 / 4 / 0 | 0.760 | 12.0 |
| 4 / 2 / 0 | 0.754 | 12.0 |
| 4 / 4 / 8 | 0.307 | 28.0 |
| 4 / 2 / 8 | 0.309 | 28.0 |
| 8 / 8 / 8 | 0.615 | 28.0 |
| 8 / 2 / 8 | 0.613 | 28.0 |

A local depth of 2 costs no measurable throughput or latency (within the seed spread, which is 0.003 to 0.006).
It saves 592 of 6,718 router flip-flops (8.8 %, Yosys, Xilinx 7-series, mesh depth 4). The LUT count is unchanged within the
run-to-run variation of Yosys (see above). The saving is small because four of the five ports are die-to-die ports. Reproduce with
`python3 scripts/local_depth_sweep.py` and `bash synth/run_yosys_local_depth.sh`.

## Limitations

**Retry and link**
- A corrupted credit word is detected by one parity bit (any odd number of flipped bits) and dropped, but the credit it carried is lost, so the link slowly loses capacity and `link_err` is raised. Even numbers of flips are not detected. Repair would need cumulative credit counters.
- A gap revealed by a later flit is repaired by go-back-N but still sets `seq_error_sticky` and so
  `link_err`. The retry timeout (64 + 2d cycles) is fixed, not adaptive.
- Link training is a fixed delay, not the UCIe sideband sequence. Lane count, data rate, SerDes,
  lane repair and clock-domain crossing are not modelled; the link moves one 163-bit word per clock.
- The extra link delay is a plain delay line, not a model of SerDes, jitter or retiming.

**Router and packets**
- Single-flit packets only.
- Two switch allocators exist (`ALLOC_PAR_DEF`): the serial chain (VC0 before VC1; low-numbered outputs
  first; round robin over input ports) and an input-first separable one. Neither is pipelined. The
  parallel one halves the logic depth (63 to 31 LUT6 levels) and loses 6-8% throughput under uniform traffic.

**Evaluation**
- Synthesis figures are Yosys estimates, with no timing and no power.
- The RTL was measured on two mesh sizes (4×2 and 4×4); larger meshes exist only in the C model.
- The formal proofs cover one router with `VC_DEPTH=2` (not the D2D adapter, not the whole mesh), and flit conservation is not proved; see `formal/README.md`.
- Latency sweeps use five seeds and delay sweeps three, which is enough to show the spread but not to
  support fine statistical claims near saturation, where latency varies strongly.

This is a **UCIe-style** design for research and teaching. It is **not** UCIe-compliant.

## Roadmap

- [x] Link-level retry, fault-injection tests
- [x] Latency / throughput sweeps; buffer-sizing rule
- [x] Verilator support; Yosys estimates for two FPGA families; per-die resources
- [ ] Place-and-route timing (OpenROAD / IHP SG13G2, nextpnr, Vivado) and power with real activity
- [x] Separable switch allocator, re-measured (a pipelined or wavefront allocator is open)
- [x] Directed mesh test at 4x4; formal proofs of router properties (adapter and mesh are not covered)
- [x] Configurable D2D delay in the RTL; sizing rule measured on the RTL
- [x] Retry timeout, CRC-protected ACK/NACK, duplicate re-ACK; per-packet scoreboard with self-check
- [x] Parity on the credit wires (detection; repair with cumulative counters is open)
- [ ] Multi-flit wormhole packets; irregular chiplet topologies
- [ ] FPGA prototype

## Citing

See [`CITATION.cff`](CITATION.cff); GitHub shows a "Cite this repository" button for it.

## License

No license has been chosen yet, so by default all rights are reserved. Choose one before relying on
this code (for hardware, for example Solderpad 2.1, CERN-OHL-P-2.0 or Apache-2.0) after checking
with Hochschule München, and add a `LICENSE` file.

## Authors

Himal Subedi and Stefan Wallentowitz, Hochschule München University of Applied Sciences.
