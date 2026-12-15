# ChipletMesh

**An open chiplet network-on-chip, and why die-to-die latency needs deeper buffers.**

![status](https://img.shields.io/badge/status-research%20prototype-orange)
![Icarus](https://img.shields.io/badge/Icarus%20Verilog-13.0-blue)
![Verilator](https://img.shields.io/badge/Verilator-5.054-blue)
![Yosys](https://img.shields.io/badge/Yosys-0.71-blue)
![language](https://img.shields.io/badge/SystemVerilog-IEEE%201800-lightgrey)

ChipletMesh is an open SystemVerilog design of a chiplet network. Eight chiplets sit in a 2×4 mesh.
Each chiplet has a 5-port router with virtual channels, and every chiplet-to-chiplet edge is a
UCIe-style die-to-die (D2D) link with link training, CRC-8, sequence numbers and link-level retry.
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
| `make replay` | link test: injected bit errors and a lost word | Icarus |
| `make vl-sim`, `make vl-replay` | the same two tests | Verilator 5 |
| `make perf RATE=0.3` / `make vl-perf RATE=0.3` | one random-traffic run | Icarus / Verilator |
| `make lint` | lint of the whole design (clean exit) | Verilator |
| `make synth-yosys` | LUT / FF counts, Xilinx 7-series mapping | Yosys |
| `make synth-ecp5` | same for Lattice ECP5 (the nextpnr target) | Yosys |
| `make per-die` | resources of a whole corner die and inner die | Yosys |
| `make synth-depth` | logic depth in LUT6 levels | Yosys |
| `make model`, `model-sweep`, `figures` | C model sweeps and Figures 5-7 | gcc, Python |
| `make rtl-sweep` | latency vs load on the RTL (about 15 min) | Icarus |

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
| `ucie_d2d_adapter` | training FSM, CRC-8 + sequence framing, 16-entry replay buffer, go-back-N retry | 2 cycles |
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
            chiplet_core_stub.sv  mesh_2x4_top.sv
tb/         tb_mesh_noc.sv  tb_d2d_replay.sv  tb_perf.sv
model/      noc_model.c                       cycle-level C model, calibrated to the RTL
scripts/    rtl_sweep.py  model_sweep.py  plot_figures.py  per_die_resources.py
            check_tools.sh  setup_ubuntu.sh
synth/      run_yosys.sh  run_yosys_ecp5.sh  run_yosys_die.sh  run_yosys_depth.sh
            qualify.sh  die_wrap.sv           open-source synthesis (tested)
            run_vivado.tcl  run_yosys_slang.sh   (untested)
pnr/        openroad/  vivado/                place and route (untested)
results/    CSV data, logs and figures behind the paper
docs/       MICROARCHITECTURE.md  INSTALL.md  PORTABILITY.md  PPA_AND_PNR.md  and the diagrams
```

## Results

### Verification

| Test | Icarus 13.0 | Verilator 5.054 |
|---|:-:|:-:|
| Mesh test: 4 directed + 64 congestion packets, payload XOR check at every node | pass, 68 of 68 | pass, 68 of 68 |
| Link test: bit errors, then a lost word, 100 flits each way | pass | pass |
| Random traffic, rate 0.02 → 0.019 56 accepted, 12.131 cycles | identical | identical |
| Random traffic, rate 0.30 → 0.298 88 accepted, 12.208 cycles | identical | identical |

The two simulators give the same numbers. Details of the checks are in the logs under
[`results/`](results/): after the mesh test no router overflowed and no link raised an error; in the
link test, CRC errors were recovered by replay (104 and 101 words on the wire for 100 flits each way),
and a removed word was detected and flagged as a sequence error.

### Performance (2×4 mesh, 147-bit flits, 2 VCs × 4 slots)

<p align="center"><img src="results/fig5_latency_vs_load.png" alt="Latency versus offered load" width="640"></p>

- Low-load latency is about 12 cycles for uniform traffic (RTL, Icarus). Saturation is about 0.75
  flits per node and cycle (uniform), 0.50 (bit-complement) and 0.40 (hotspot).
- The calibrated C model matches the RTL within about 2 % up to a load of 0.3.

<p align="center"><img src="results/fig6_throughput_vs_d2d_delay.png" alt="Throughput versus D2D delay for several buffer depths" width="640"></p>

**The buffer-sizing rule.** Every cycle of extra D2D delay in each direction lengthens the credit
loop by two cycles. To keep a link busy, the buffering per link must cover that loop:

```text
V · D  ≥  t_rt  =  2d + 5          V = VCs, D = slots per VC, d = extra delay per direction
```

With V = 2 and D = 4 there are 8 slots, which is enough for about 1.5 extra cycles per direction.
The model shows throughput collapsing from 0.77 to 0.26 flits per node and cycle at 10 cycles of
extra delay with D = 4, and recovering to 0.79 with D = 16. The extra delay exists only in the model;
the RTL has no delay parameter yet.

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
| **Corner die** (router + 2 adapters) | 4 | **3,559** | **4,463** | 50 | 0 | 0 | 92 |
| **Inner die** (router + 3 adapters) | 4 | **5,947** | **6,008** | 75 | 0 | 0 | 159 |
| **Mesh total** (8 dies) | 8 | **38,024** | **41,884** | 500 | 0 | 0 | 1,004 |
| *Building blocks, synthesized alone:* | | | | | | | |
| `router_xy` (all 5 ports in use) | | 3,897 | 6,718 | 0 | 0 | 0 | 34 |
| `ucie_d2d_adapter` | | 692 | 206 | 25 | 0 | 0 | 23 |

- **No DSP blocks and no block RAM.** There is no multiplier. The router's FIFOs are flip-flops
  (5,880 of the router's 6,718), and the adapter's 16-entry replay buffer maps to LUT RAM. Each
  RAM32M occupies the four LUTs of one memory-capable slice, on top of the LUT count above.
- **Why a die is smaller than "router + adapters".** A router synthesized alone keeps all 5 ports.
  Inside a die the unused ports are tied off, and the tool removes their FIFOs: the corner die has
  3,528 FIFO flip-flops (3 used ports × 2 VCs × 4 slots × 147 bits) instead of 5,880. Adding the
  standalone numbers would overstate the mesh by 18 % in LUTs and 38 % in flip-flops
  ([`results/resources_per_die.csv`](results/resources_per_die.csv) has both).
- **Other FPGA family (Lattice ECP5, `make synth-ecp5`):** router 10,817 LUT4, 6,570 flip-flops;
  adapter 1,166 LUT4, 206 flip-flops, 37 distributed-RAM blocks; no block RAM, no multipliers.
- **Run-to-run variation:** the router's LUT count varied by about 3 % between two Yosys runs; flip-flop
  counts were identical.

### Timing: what is and is not known

No clock frequency is given, because none was measured: that needs place and route, which could
not be run here ([`docs/PPA_AND_PNR.md`](docs/PPA_AND_PNR.md)).

Logic depth, measured register to register with Yosys and mapped to 6-input LUTs (`make synth-depth`):

| Block | Longest path, LUT6 levels |
|---|---:|
| `ucie_d2d_adapter` alone | 24 |
| `router_xy` alone | 58 |
| Corner die (router + 2 adapters) | 61 |
| Inner die (router + 3 adapters) | 80 |

- The router is about 2.4 times as deep as the adapter. Its deepest path starts at a FIFO read pointer
  and runs through the head-of-line read, the routing function and the switch allocator (it passes
  through the `pop` signal). The adapter's deepest path runs through the CRC check of a received word.
- The allocator serves the five output ports one after another (`in_busy` ripples from output 0 to
  output 4), so it is one serial chain. It is the likely limit on the clock. Fixes: arbitrate in parallel
  (separable allocation) or pipeline it. Neither is implemented; see
  [`docs/MICROARCHITECTURE.md`](docs/MICROARCHITECTURE.md#8-known-weak-points).
- **A LUT level is not a delay.** Routing dominates delay on an FPGA, so no MHz figure is given. The
  numbers move with context (the router is 58 alone and 61 to 80 inside a die, because the tool
  restructures the logic), so use them to compare blocks, not as a prediction.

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

## Limitations

**Retry and link**
- The ACK/NACK word and the credit wires carry no CRC.
- There is no retry timeout. A flit lost outright is noticed only when a later flit reveals the gap.
- Link training is a fixed delay, not the UCIe sideband sequence. Lane count, data rate, SerDes,
  lane repair and clock-domain crossing are not modelled; the link moves one 163-bit word per clock.
- The extra D2D delay of the buffer-sizing study exists only in the C model.

**Router and packets**
- Single-flit packets only.
- The switch allocator is a fixed-priority chain (VC0 before VC1; low-numbered outputs first) with
  round robin over input ports. It is likely the speed limiter and is not pipelined.

**Evaluation**
- Synthesis figures are Yosys estimates, with no timing and no power.
- The payload-XOR check can in principle miss two errors that cancel; a per-packet scoreboard is planned.
- The RTL sweeps use one seed per point.

This is a **UCIe-style** design for research and teaching. It is **not** UCIe-compliant.

## Roadmap

- [x] Link-level retry, fault-injection tests
- [x] Latency / throughput sweeps; buffer-sizing rule
- [x] Verilator support; Yosys estimates for two FPGA families; per-die resources
- [ ] Place-and-route timing (OpenROAD / IHP SG13G2, nextpnr, Vivado) and power with real activity
- [ ] Separable or pipelined switch allocator, re-measured
- [ ] Configurable D2D delay in the RTL
- [ ] Retry timeout and protected ACK/NACK; per-packet scoreboard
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
