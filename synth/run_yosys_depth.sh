#!/usr/bin/env bash
# Logic depth in LUT6 levels, register to register, with Yosys. Run from the repository root:
#   bash synth/run_yosys_depth.sh
#
# Method: generic synthesis (flip-flops stay as $_DFF_* cells, which `ltp -noff` stops at),
# then `abc -lut 6` maps the logic to 6-input LUTs, then `ltp -noff` reports the longest
# chain of LUTs between flip-flops / ports. Memories are mapped to flip-flops first.
#
# Why not `synth_xilinx` + `ltp`: after synth_xilinx the flip-flops are vendor FDRE/FDCE
# cells that `ltp` does not know, so the reported "path" runs through registers and is NOT
# a combinational depth. (The first version of this project made that mistake.)
#
# A LUT level is not a delay (routing dominates in an FPGA). Use it to compare blocks,
# and use place and route for a clock frequency.
set -euo pipefail
bash synth/qualify.sh
sed -E 's/(^|[^:a-zA-Z_])(flit_t|port_e|flit_type_e)\b/\1pkg_noc_defs::\2/g' synth/die_wrap.sv > build/synth/die_wrap_q.sv
mkdir -p synth/reports
FILES="build/synth/pkg_noc_defs.sv build/synth/router_xy_q.sv build/synth/ucie_d2d_adapter_q.sv build/synth/die_wrap_q.sv"
run () {  # label, top, chparam-string
  yosys -p "read_verilog -sv $FILES; $3 hierarchy -top $2; synth -flatten -top $2; abc -lut 6; ltp -noff" \
        > synth/reports/depth_$1.log 2>&1
  printf "%-14s " "$1"
  grep -E "Longest topological path" synth/reports/depth_$1.log | sed -E 's/.*\(length=([0-9]+)\).*/\1 LUT6 levels/'
}
run router_xy         router_xy         ""
run ucie_d2d_adapter  ucie_d2d_adapter  ""
run die_corner        die_wrap          "chparam -set X_COORD 0 -set Y_COORD 0 -set HAS_N 0 -set HAS_S 1 -set HAS_E 1 -set HAS_W 0 die_wrap;"
run die_inner         die_wrap          "chparam -set X_COORD 1 -set Y_COORD 0 -set HAS_N 0 -set HAS_S 1 -set HAS_E 1 -set HAS_W 1 die_wrap;"
