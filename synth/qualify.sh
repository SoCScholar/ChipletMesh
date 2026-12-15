#!/usr/bin/env bash
# Yosys 0.71's built-in SystemVerilog reader needs package types written with their
# package prefix. This makes a qualified copy of the synthesizable RTL in build/synth/
# (rtl/ itself is not changed). Used by all open-source synthesis scripts.
set -euo pipefail
mkdir -p build/synth
cp rtl/pkg_noc_defs.sv build/synth/
for m in router_xy ucie_d2d_adapter; do
  sed -E 's/(^|[^:a-zA-Z_])(flit_t|port_e|flit_type_e)\b/\1pkg_noc_defs::\2/g' \
      rtl/$m.sv > build/synth/${m}_q.sv
done
echo "qualified copies written to build/synth/"
