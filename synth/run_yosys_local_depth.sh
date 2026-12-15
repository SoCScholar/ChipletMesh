#!/usr/bin/env bash
# Router resources (Xilinx 7-series LUT/FF estimates, Yosys) for different local-port FIFO depths.
#   bash synth/run_yosys_local_depth.sh
set -euo pipefail
bash synth/qualify.sh >/dev/null
mkdir -p synth/reports
F="build/synth/pkg_noc_defs.sv build/synth/router_xy_q.sv"
for cfg in "4 4" "4 2"; do set -- $cfg
  yosys -p "read_verilog -sv -DVC_DEPTH_DEF=$1 -DVC_DEPTH_LOCAL_DEF=$2 $F; hierarchy -top router_xy; synth_xilinx -family xc7 -top router_xy -flatten -noiopad; stat" \
        > synth/reports/ldepth_D$1_L$2_xc7.log 2>&1
  blk=$(awk '/=== router_xy ===/{b=""} {b=b"\n"$0} END{print b}' synth/reports/ldepth_D$1_L$2_xc7.log)
  lut=$(echo "$blk" | grep -E "^\s+[0-9]+\s+LUT[1-6]\s*$" | awk '{s+=$1} END{print s}')
  ff=$(echo "$blk" | grep -E "^\s+[0-9]+\s+FD[CPR]E\s*$" | awk '{s+=$1} END{print s}')
  echo "mesh-port depth $1, local-port depth $2: ${lut} LUTs, ${ff} flip-flops"
done
