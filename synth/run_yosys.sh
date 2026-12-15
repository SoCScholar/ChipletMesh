#!/usr/bin/env bash
# Synthesis with Yosys's own SystemVerilog reader (no plugin needed), mapped to
# Xilinx 7-series LUTs and flip-flops. Run from the repository root:
#   bash synth/run_yosys.sh
# Results: synth/reports/<module>_xc7.log (look for "Local Count" and "Estimated number of LCs").
#
# Yosys 0.71's reader needs types written with their package prefix, so the
# script makes a qualified copy of each file in build/synth/ first. The RTL in
# rtl/ is already written so that Yosys keeps all logic (no $bits(type), no
# struct-typed arrays in the router). Numbers are Yosys estimates, not a
# place-and-route result: use synth/run_vivado.tcl for timing.
set -euo pipefail
bash synth/qualify.sh
mkdir -p synth/reports
for m in router_xy ucie_d2d_adapter; do
  yosys -p "read_verilog -sv build/synth/pkg_noc_defs.sv build/synth/${m}_q.sv; \
            synth_xilinx -family xc7 -top $m -flatten -noiopad; stat" > synth/reports/${m}_xc7.log 2>&1
  echo "== $m"
  awk -v m="$m" '$0 ~ "=== " m " ===" {c++; next} c==1 && /^=== / {exit} c==1' synth/reports/${m}_xc7.log | grep -E "LUT[2-6]|FD[CPR]E|RAM32M|CARRY4|MUXF|Estimated"
  und=$(grep -c 'has no driver' synth/reports/${m}_xc7.log || true)
  ff=$(awk -v m="$m" '$0 ~ "=== " m " ===" {c++; next} c==1 && /^=== / {exit} c==1' synth/reports/${m}_xc7.log | awk '$2 ~ /^FD[CPRS]E$/ {s+=$1} END{print s+0}')
  echo "undriven wires: $und  (must be 0);  flip-flops: $ff"
  if [ "$und" -ne 0 ]; then echo "FAIL: undriven wires, Yosys dropped logic (see docs/PORTABILITY.md)"; exit 1; fi
  if [ "$m" = router_xy ] && [ "$ff" -lt 5880 ]; then
    echo "FAIL: router has $ff flip-flops, fewer than the 5880 FIFO bits; the data path was dropped"; exit 1
  fi
done
