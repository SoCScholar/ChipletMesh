#!/usr/bin/env bash
# Install the open-source tools on Ubuntu/Debian (22.04 or newer). Needs sudo.
#   bash scripts/setup_ubuntu.sh            simulation + synthesis tools
#   bash scripts/setup_ubuntu.sh --pnr      also tries to install nextpnr-ecp5 (see notes)
#
# Version note: distribution packages are often old. The design was tested with
#   Icarus Verilog 13.0, Verilator 5.054, Yosys 0.71.
# Ubuntu 24.04 ships Icarus 12, Verilator 5.020 and Yosys 0.33. They may work but are
# untested. For current versions use the OSS CAD Suite (one tarball with Yosys, nextpnr,
# Icarus, Verilator and GTKWave) or conda; see docs/INSTALL.md.
set -euo pipefail
sudo apt-get update
sudo apt-get install -y build-essential git make python3 python3-pip python3-pandas python3-matplotlib \
     iverilog verilator yosys gtkwave librsvg2-bin
if [ "${1:-}" = "--pnr" ]; then
  # Available on Debian/Ubuntu releases that package it; otherwise use the OSS CAD Suite.
  sudo apt-get install -y nextpnr-ecp5 prjtrellis || \
    echo "nextpnr-ecp5 is not packaged here: install the OSS CAD Suite instead (docs/INSTALL.md)."
fi
bash "$(dirname "$0")/check_tools.sh" || true
