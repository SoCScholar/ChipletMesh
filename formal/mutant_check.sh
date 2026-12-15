#!/usr/bin/env bash
# The proof must be able to fail: remove the downstream-credit check from the serial allocator
# and ask for the P3/P1 properties again. Expected result: FALSIFIED.
set -uo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
sed "s/(dn_cred\[op\]\[cv\] != '0)/1'b1/" rtl/router_xy.sv > build/router_nocredit.sv
if cmp -s rtl/router_xy.sv build/router_nocredit.sv; then echo "mutant not applied"; exit 2; fi
TAG=mutant SEL=-1 ROUTER_SRC=build/router_nocredit.sv formal/run_formal.sh 0 2 0
