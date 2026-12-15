#!/usr/bin/env bash
# Mutation runs: switch one adapter feature off at a time in a copy of the RTL and run the link test.
# Each mutant must fail at least one check; the unmodified design must fail none. Needs iverilog.
# Run from anywhere: bash scripts/mutation_runs.sh
set -e
cd "$(dirname "$0")/.."
rm -rf /tmp/mut2; mkdir -p /tmp/mut2
cp rtl/pkg_noc_defs.sv /tmp/mut2/pkg.sv
run() { # name sedexpr
  sed -E "$2" rtl/ucie_d2d_adapter.sv > /tmp/mut2/$1.sv
  iverilog -g2012 -o /tmp/mut2/$1.out /tmp/mut2/pkg.sv /tmp/mut2/$1.sv tb/tb_d2d_replay.sv 2>/tmp/mut2/$1.err
  vvp /tmp/mut2/$1.out > /tmp/mut2/$1.log 2>&1 || true
  echo "$1: $(grep -c '^\[FAIL\]' /tmp/mut2/$1.log) failed, $(grep -c '^\[PASS\]' /tmp/mut2/$1.log) passed"
}
run base 's/^$/&/'
run m1_timeout_off 's/assign rto_fire = .*/assign rto_fire = 1'"'"'b0;/'
run m2_ctlcrc_off 's/assign ctl_ok    = ctl_body\[CTL_BODY_W-1\] \&\& !ctl_crc_bad \&\& link_active;/assign ctl_ok    = ctl_body[CTL_BODY_W-1] \&\& link_active;/'
run m3_dupack_off 's/assign rx_dup       = .*/assign rx_dup       = 1'"'"'b0;/'
run m4_credparity_off 's/assign cred_ok        = .*/assign cred_ok        = 1'"'"'b1;/'
