#!/usr/bin/env bash
# Run ASIC place and route of the router or the adapter with OpenROAD-flow-scripts (ORFS)
# on the open IHP SG13G2 130 nm PDK. UNTESTED: this environment had no network access to
# GitHub, so neither ORFS nor OpenROAD could be installed. Treat as a starting point.
#
# Prerequisites: an ORFS checkout built with its own instructions
#   git clone --recursive https://github.com/The-OpenROAD-Project/OpenROAD-flow-scripts
#   cd OpenROAD-flow-scripts && ./build_openroad.sh --local   (or use its docker image)
# and the ihp-sg13g2 platform that ships under flow/platforms/.
#
# Usage (from the ChipletMesh repository root):
#   ORFS=/path/to/OpenROAD-flow-scripts bash pnr/openroad/run_orfs.sh router_xy
#   ORFS=/path/to/OpenROAD-flow-scripts bash pnr/openroad/run_orfs.sh ucie_d2d_adapter
set -euo pipefail
: "${ORFS:?set ORFS to your OpenROAD-flow-scripts checkout}"
mod=${1:?module name: router_xy or ucie_d2d_adapter}
case $mod in router_xy) nick=chipletmesh_router;; ucie_d2d_adapter) nick=chipletmesh_adapter;; *) echo "unknown module"; exit 1;; esac
here=$(cd "$(dirname "$0")/../.." && pwd)
( cd "$here" && bash synth/qualify.sh )
dst=$ORFS/flow/designs/ihp-sg13g2/$nick; src=$ORFS/flow/designs/src/$nick
mkdir -p "$dst" "$src"
cp "$here/pnr/openroad/config_$mod.mk" "$dst/config.mk"
cp "$here/pnr/openroad/constraint.sdc" "$dst/constraint.sdc"
cp "$here/build/synth/pkg_noc_defs.sv" "$here/build/synth/${mod}_q.sv" "$src/"
cd "$ORFS/flow"
make DESIGN_CONFIG=./designs/ihp-sg13g2/$nick/config.mk
echo
echo "Results (look here):"
echo "  area:   $ORFS/flow/reports/ihp-sg13g2/$nick/base/synth_stat.txt   and 6_finish.rpt"
echo "  timing: $ORFS/flow/reports/ihp-sg13g2/$nick/base/6_finish.rpt   (worst slack, TNS)"
echo "  power:  same file; power uses default switching activity unless you supply a SAIF/VCD"
