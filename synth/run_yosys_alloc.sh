#!/usr/bin/env bash
# Router logic depth (LUT6 levels, register to register) and Xilinx 7-series resources for the
# serial (ALLOC_PAR_DEF=0) and the parallel (ALLOC_PAR_DEF=1) switch allocator. Run from the repository root:
#   bash synth/run_yosys_alloc.sh
set -euo pipefail
bash synth/qualify.sh >/dev/null
mkdir -p synth/reports
for a in 0 1; do
  F="build/synth/pkg_noc_defs.sv build/synth/router_xy_q.sv"
  yosys -p "read_verilog -sv -DALLOC_PAR_DEF=$a $F; hierarchy -top router_xy; synth -flatten -top router_xy; abc -lut 6; ltp -noff" \
        > synth/reports/alloc${a}_depth.log 2>&1
  d=$(grep -E "Longest topological path" synth/reports/alloc${a}_depth.log | sed -E 's/.*\(length=([0-9]+)\).*/\1/')
  yosys -p "read_verilog -sv -DALLOC_PAR_DEF=$a $F; hierarchy -top router_xy; synth_xilinx -family xc7 -top router_xy -flatten -noiopad; stat" \
        > synth/reports/alloc${a}_xc7.log 2>&1
  blk=$(awk '/=== router_xy ===/{b=""} {b=b"\n"$0} END{print b}' synth/reports/alloc${a}_xc7.log)
  lut=$(echo "$blk" | grep -E "^\s+[0-9]+\s+LUT[1-6]\s*$" | awk '{s+=$1} END{print s}')
  ff=$(echo "$blk" | grep -E "^\s+[0-9]+\s+FD[CPR]E\s*$" | awk '{s+=$1} END{print s}')
  echo "ALLOC_PAR_DEF=$a  router depth ${d} LUT6 levels, ${lut} LUTs, ${ff} flip-flops"
done
