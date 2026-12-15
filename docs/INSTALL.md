# Installing the tools

You need four things to simulate and synthesize: **Icarus Verilog**, **Verilator 5**, **Yosys** and
a C compiler with Python. Tested versions: Icarus 13.0, Verilator 5.054, Yosys 0.71, Python 3.

Check what you have:

```bash
bash scripts/check_tools.sh        # or: make check-tools
```

## Option A: conda (what the project was tested with)

```bash
conda create -n chipletmesh -c conda-forge iverilog verilator yosys gxx make python pandas matplotlib
conda activate chipletmesh
make check-tools
```

## Option B: Ubuntu or Debian packages

```bash
bash scripts/setup_ubuntu.sh
```

Distribution packages are older: Ubuntu 24.04 has Icarus 12, Verilator 5.020 and Yosys 0.33.
They might work, but they were not tested. If a command fails, use option A or C.

## Option C: OSS CAD Suite (also gives nextpnr)

YosysHQ publishes prebuilt tool bundles (Yosys, nextpnr, Icarus, Verilator, GTKWave and others) at
<https://github.com/YosysHQ/oss-cad-suite-build/releases>. Unpack one and add it to the path:

```bash
tar xf oss-cad-suite-linux-x64-*.tgz
source oss-cad-suite/environment
```

Not tested in this project, because GitHub downloads were blocked in the working environment.

## Option D: macOS or Windows

macOS: `brew install icarus-verilog verilator yosys` (untested). Windows: use WSL2 with Ubuntu and
option A or B.

## What each Makefile target needs

| Target | Tools |
|---|---|
| `make sim`, `replay`, `perf` | Icarus Verilog |
| `make lint`, `vl-sim`, `vl-replay`, `vl-perf` | Verilator 5 |
| `make test` | both of the above |
| `make model`, `model-sweep`, `rtl-sweep`, `figures` | gcc, Python with pandas and matplotlib |
| `make synth-yosys`, `synth-ecp5`, `per-die` | Yosys |
| `make synth-vivado` | Vivado (untested) |
| `pnr/openroad/run_orfs.sh` | an OpenROAD-flow-scripts checkout (untested) |

## Expected output

```text
$ make test
...
=== ALL TESTS PASSED (68 packets sent) ===
=== D2D REPLAY TESTS PASSED ===
=== ALL TESTS PASSED (68 packets sent) ===       <- Verilator
=== D2D REPLAY TESTS PASSED ===                  <- Verilator
=== all four simulations passed (Icarus and Verilator) ===
```

## Troubleshooting

- **`verilator: unknown option --binary`:** Verilator is older than 5. Upgrade.
- **Yosys prints `syntax error, unexpected TOK_IMPORT`:** do not move `import pkg_noc_defs::*;` into
  the module header; keep it at file level.
- **Yosys reports a router with a few hundred flip-flops:** the data path was dropped. See
  `docs/PORTABILITY.md`. The expected count is 6,718.
- **Icarus reports a syntax error in a testbench:** use Icarus 12 or newer, with `-g2012`.
