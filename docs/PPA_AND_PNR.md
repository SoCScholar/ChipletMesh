# Power, performance and area: what is measured, what is not, and how to get the rest

PPA means power, performance (clock speed) and area. This repository measures **area** with open
tools and gives you the scripts for **timing** and **power**. Those two need place-and-route, which
could not be run when the project was written (GitHub was blocked, so nextpnr and OpenROAD could
not be installed). Every script under `pnr/` is therefore **untested**.

| Quantity | Needs | Status |
|---|---|---|
| FPGA resources: LUTs, flip-flops, distributed RAM, block RAM, DSP, carry | synthesis only | **measured** with Yosys, two FPGA families (below) |
| Resources per die (corner and inner) | synthesis of a whole die | **measured** |
| Longest logic path in cells | synthesis only | **measured** (`ltp`); a cell count, not a delay |
| Clock frequency | place and route with a timing engine | **not measured**; scripts provided, untested |
| Power | place and route plus switching activity from simulation | **not measured**; flow outlined below |
| ASIC area in um^2 and ASIC timing | OpenROAD with a PDK (for example IHP SG13G2) | **not measured**; scripts provided, untested |

## 1. FPGA resources (measured)

```bash
make synth-yosys   # Xilinx 7-series mapping  -> synth/reports/*_xc7.log
make synth-ecp5    # Lattice ECP5 mapping     -> synth/reports/*_ecp5.log
make per-die       # whole-die resources      -> results/resources_per_die.csv
```

DSP blocks and block RAM: **none are used.** The design has no multipliers. The router's FIFOs are
flip-flops (a 4-entry FIFO is too small to be worth a block RAM, and the tool chose registers),
and the adapter's replay buffer maps to distributed (LUT) RAM.

These are estimates after technology mapping. A vendor tool's own synthesis can differ by several
per cent (the router's LUT count varied by about 3 % between two Yosys runs).

## 2. Timing

A cell count is not a delay. The longest path is reported so that the two modules can be
compared with each other, and it points to the router's switch allocator as the place to look.
To get a real clock frequency, run one of these (all **untested**):

### 2a. ASIC, open source, IHP SG13G2 (recommended for the IHP application)

OpenROAD-flow-scripts (ORFS) ships a platform for the open IHP SG13G2 130 nm PDK.

```bash
git clone --recursive https://github.com/The-OpenROAD-Project/OpenROAD-flow-scripts
cd OpenROAD-flow-scripts && ./build_openroad.sh --local        # or use the docker image
ORFS=$PWD bash /path/to/ChipletMesh/pnr/openroad/run_orfs.sh router_xy
ORFS=$PWD bash /path/to/ChipletMesh/pnr/openroad/run_orfs.sh ucie_d2d_adapter
```

`pnr/openroad/constraint.sdc` sets a 10 ns clock. Lower `CLK_PERIOD_NS` until the worst slack
turns negative; the smallest period with non-negative slack is the achievable clock for that
block, in that flow, with that PDK. Area in um^2 is in the ORFS `synth_stat` and finish reports.

### 2b. FPGA, open source (nextpnr)

`nextpnr-ecp5` places and routes for Lattice ECP5 (database: Project Trellis). One obstacle: the
router has about 1,500 I/O signals (5 ports x 147 flit bits in and out, plus valid and credit),
more than the user pins of any ECP5 package. Run it from a wrapper that serializes or registers
the I/O, and ignore the wrapper's own cells. No wrapper is provided or tested.

```bash
yosys -p "read_verilog -sv build/synth/pkg_noc_defs.sv build/synth/<wrapper>.sv; \
          synth_ecp5 -top <wrapper> -json out.json"
nextpnr-ecp5 --85k --package CABGA381 --json out.json --lpf-allow-unconstrained --freq 50
```

### 2c. FPGA, commercial (Vivado)

`make synth-vivado` runs `synth/run_vivado.tcl` (out-of-context synthesis and implementation).
Untested. The worst slack in `report_timing_summary` is the result to quote.

## 3. Power (outline)

Power depends on how often signals toggle, so a number without simulated activity is a guess.

1. Run a representative workload in simulation and write a waveform or activity file
   (`$dumpvars` in Icarus, `--trace` in Verilator).
2. Convert it to SAIF/VCD for the block and give it to the P&R tool (`read_saif` in OpenROAD
   and in Vivado).
3. Read the power report after routing.

## 4. What the longest-path result says, and the design change it points to

After mapping, the router's longest path is more than twice the adapter's (numbers in the
README). In `router_xy.sv`, `in_busy` is updated by each output port in turn, so the five output
arbiters form one chain, and the router also does XY routing in the same cycle. Two ways to shorten it:

- **Separable allocation:** choose one VC per input port, then one input per output port. Both
  steps run in parallel and the chain disappears.
- **Pipelining:** register the allocation result and send in the next cycle, at the cost of one
  more cycle per hop and a longer credit loop.

Neither is implemented. After changing the router, re-run all four simulations (`make test`), the
synthesis, and the place-and-route timing, and keep the results next to the old ones.
