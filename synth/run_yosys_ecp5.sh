#!/usr/bin/env bash
# Map router and adapter to Lattice ECP5 primitives with Yosys (open-source FPGA target
# of nextpnr-ecp5). Reports LUT4, TRELLIS_FF, block RAM (DP16KD), distributed RAM
# (TRELLIS_DPR16X4) and multipliers (MULT18X18D). Run from the repository root:
#   bash synth/run_yosys_ecp5.sh
# These are Yosys estimates after technology mapping, not place-and-route results.
set -euo pipefail
bash synth/qualify.sh
mkdir -p synth/reports
for m in router_xy ucie_d2d_adapter; do
  yosys -p "read_verilog -sv build/synth/pkg_noc_defs.sv build/synth/${m}_q.sv; \
            synth_ecp5 -top $m -noflatten -json build/synth/${m}_ecp5.json; stat" \
        > synth/reports/${m}_ecp5.log 2>&1
  echo "== $m (ECP5)"
  awk -v m="$m" '$0 ~ "=== " m " ===" {c++; next} c==1 && /^=== / {exit} c==1' synth/reports/${m}_ecp5.log | \
    grep -E "LUT4|TRELLIS_FF|TRELLIS_DPR16X4|DP16KD|MULT18X18D|CCU2C|L6MUX21|PFUMX" || true
  echo "undriven wires: $(grep -c 'has no driver' synth/reports/${m}_ecp5.log)  (must be 0)"
done
