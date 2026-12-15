#!/usr/bin/env bash
# Synthesize one whole die (router + one adapter per neighbour, unused ports tied off)
# for the two die types of the 2x4 mesh, with Yosys, Xilinx 7-series mapping.
#   corner die = 2 neighbours (for example die (0,0): East and South)
#   inner  die = 3 neighbours (for example die (1,0): West, East and South)
# Results: synth/reports/die_corner_xc7.log, die_inner_xc7.log
set -euo pipefail
bash synth/qualify.sh
sed -E 's/(^|[^:a-zA-Z_])(flit_t|port_e|flit_type_e)\b/\1pkg_noc_defs::\2/g' synth/die_wrap.sv > build/synth/die_wrap_q.sv
mkdir -p synth/reports
run () {  # name, x, y, N S E W
  yosys -p "read_verilog -sv build/synth/pkg_noc_defs.sv build/synth/router_xy_q.sv build/synth/ucie_d2d_adapter_q.sv build/synth/die_wrap_q.sv; \
            chparam -set X_COORD $2 -set Y_COORD $3 -set HAS_N $4 -set HAS_S $5 -set HAS_E $6 -set HAS_W $7 die_wrap; \
            synth_xilinx -family xc7 -top die_wrap -flatten -noiopad; stat" \
        > synth/reports/die_$1_xc7.log 2>&1
  echo "== die $1"
  awk '/=== die_wrap ===/{c++; next} c==1 && /^=== / {exit} c==1' synth/reports/die_$1_xc7.log | grep -E "LUT[2-6]|FD[CPRS]E|RAM32M|CARRY4|MUXF|DSP|RAMB|Estimated"
  echo "undriven wires: $(grep -c 'has no driver' synth/reports/die_$1_xc7.log)  (must be 0)"
}
run corner 0 0 0 1 1 0
run inner  1 0 0 1 1 1
