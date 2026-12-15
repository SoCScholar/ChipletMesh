#!/usr/bin/env bash
# Generic-cell synthesis with Yosys and the yosys-slang SystemVerilog frontend.
# Yosys's built-in reader does not accept the package types and $bits(type)
# used here, so the slang plugin is required:
#   https://github.com/povik/yosys-slang   (also included in the OSS CAD Suite)
# Run from the repository root:  bash synth/run_yosys_slang.sh
# Results: synth/reports/<module>_yosys.txt  (cell and flip-flop counts)
set -euo pipefail
mkdir -p synth/reports
RTL="rtl/pkg_noc_defs.sv rtl/router_xy.sv rtl/ucie_d2d_adapter.sv"
for top in router_xy ucie_d2d_adapter; do
  yosys -m slang -p "read_slang $RTL --top $top; synth -top $top -flatten; stat" \
        > synth/reports/${top}_yosys.txt
  echo "== $top"; grep -E "Number of cells|DFF" synth/reports/${top}_yosys.txt | head -8
done
# For an FPGA estimate instead of generic cells, replace `synth ...` by e.g.
#   synth_xilinx -top $top -flatten    or    synth_ecp5 -top $top
