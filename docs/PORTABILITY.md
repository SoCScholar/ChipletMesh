# Which tools accept which code, and why the RTL looks the way it does

## What is a SystemVerilog package, and is it meaningful?

`pkg_noc_defs.sv` contains a SystemVerilog **package**. A package is a named collection of
constants, types and functions that many modules share. Here it holds the mesh size, the flit
fields, the router port names and the widths of the link framing. It is part of the IEEE 1800
language and is used in almost all industrial SystemVerilog (the UVM verification library is a
package). Without it, every module would need its own copy of `FLIT_BITS`, `PHY_W` and the flit
layout, and a change in one place would silently break another. So the package is not
decoration. It is what keeps router, adapter and testbench consistent.

**The real issue is tool support, not the code.** Open-source tools implement different subsets of
SystemVerilog. Everything below was run in this project unless it says *untested*.

## The tools and versions used

| Tool | Version | Role |
|---|---|---|
| Icarus Verilog | 13.0 | simulation, `-g2012` |
| Verilator | 5.054 | lint and simulation (`--binary --timing`) |
| Yosys | 0.71 | synthesis with its built-in reader (`read_verilog -sv`) |

## Construct by construct

| Construct (where) | Icarus 13 | Verilator 5.054 | Yosys 0.71 | What was done |
|---|:-:|:-:|:-:|---|
| `package` with `localparam`, `typedef struct packed`, `typedef enum` | ok | ok | ok | kept |
| `import pkg_noc_defs::*;` at **file level** (before `module`) | ok | ok, style warning IMPORTSTAR | ok | kept; this is the form that works in all three |
| `import pkg::*;` in the **module header** (`module m import pkg::*; #(...) (...)`) | not tested | ok | **syntax error** | not used (tested: Yosys stops at the `import`) |
| Package types written without prefix (`flit_t`) | ok | ok | **needs `pkg_noc_defs::flit_t`** | `synth/qualify.sh` makes a qualified copy in `build/synth/`; `rtl/` is unchanged |
| `$bits(flit_t)` in a package constant | ok | ok | **not supported** | `FLIT_BITS` is written as the sum of field widths, with a comment |
| Arrays of structs, e.g. `flit_t fifo[5][2][4]` | ok | ok | **silently dropped** | router storage is one flat array of packed words |
| Struct-typed per-port signals inside the router | ok | ok | partly dropped | `in_flit`, `out_flit`, `hol_flit` are packed vectors; `route_xy` casts to `flit_t` inside |
| Named assignment pattern `'{a: .., b: ..}` on a `assign` | **not supported** | ok | not tested | the core stub uses a concatenation |
| `automatic` variables inside a `fork` loop (testbench) | **not supported** | ok | n/a | congestion sources are started from a `generate` loop |
| Reading a struct field of an array element | **not supported** | ok | n/a | a scalar copy of the element is made first |
| Testbench stimulus on the clock edge | races | races | n/a | stimulus is driven on the falling edge (`@(negedge clk)`) |
| `#` delays in a testbench | ok | needs `--timing` (Verilator 5) | n/a | Makefile passes `--binary --timing` |
| Hierarchical references into the DUT (`dut.dbg_*`) | ok | ok, UNDRIVEN warning | n/a | waived in the Makefile, documented |

### The dangerous one: silent loss in Yosys

An unsupported construct is not always an error. With the first version of the router, Yosys
read the file, printed warnings, and produced a design with about 70 flip-flops instead of
about 6,000. The input FIFOs had simply vanished. The result looked like a valid, tiny
router. Two checks catch this, and `synth/run_yosys.sh` prints both:

1. **Flip-flop floor:** the router must have at least `5 ports x 2 VCs x 4 slots x 147 bits` = 5,880
   flip-flops (it has 6,718).
2. **No undriven wires:** the log must contain zero `has no driver` warnings.

Any synthesis result of this design should be rejected if either check fails.

## Verilator lint

`make lint` runs `verilator --lint-only -Wall` on the whole mesh and exits cleanly. A handful of
warning classes are waived in the Makefile on purpose. The raw count before waiving is 27:

| Class | Count | Why it is fine |
|---|---:|---|
| UNUSEDSIGNAL | 9 | spare status bits and signals kept for debug |
| UNDRIVEN | 5 | the `dbg_*` inputs of the top level are driven by the testbench through hierarchical references |
| IMPORTSTAR | 5 | the file-level package import (see the table above) |
| UNUSEDPARAM | 4 | `NUM_LANES`, `LANE_GBPS` and similar are documentation for the analytical model |
| WIDTHEXPAND | 2 | `send_vc` compared with an `int` in `chiplet_core_stub.sv` (harmless; test bench only) |
| PINCONNECTEMPTY | 2 | `link_active` left open on two links in `mesh_2x4_top.sv` |

No warning of any other class was reported.

## Not tested here

- **Commercial tools** (Vivado, Quartus, Design Compiler, Genus, VCS, Questa, Xcelium): not
  available in this project. The code uses only standard IEEE 1800 features, so no problem is
  expected, but that is an expectation and not a result.
- **yosys-slang** and **sv2v** could not be installed in the working environment. Both are
  designed to read this kind of SystemVerilog. `synth/run_yosys_slang.sh` is provided but untested.
- **Icarus Verilog 12 and Verilator below 5.0:** older. Verilator 4 has no `--binary` or
  `--timing`, so the Verilator tests need version 5.
