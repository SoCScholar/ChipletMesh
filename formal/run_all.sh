#!/usr/bin/env bash
# All router proofs, one Yosys build and one ABC PDR run per line (about 4 minutes each).
# Results go to build/formal_summary.txt.
#   -1  all assertions except flit conservation, solved one by one (PDR -a)      expected: all proved
#    8  flit conservation alone: PDR does not converge, so a bounded check runs   expected: no counterexample in 25 cycles
#   goals 1..7: reachability (expected FALSIFIED = the goal is reachable, so the proofs are not vacuous)
#   mutant: the allocator's credit check removed; expected: counterexample
cd "$(dirname "$0")/.."
: > build/formal_summary.txt
export PDR_TIMEOUT=${PDR_TIMEOUT:-700}
run() { "$@" 2>&1 | grep -E "^router alloc|Properties:" | tee -a build/formal_summary.txt; }
for a in ${ALLOCS:-1 0}; do
  SEL=-1 PDR_ARGS="-a -H 120000" run formal/run_formal.sh $a 2 0
  grep -h "Properties:" build/formal_a${a}_d2_c0_sel-1/pdr.log | tee -a build/formal_summary.txt
done
for g in ${GOALS:-1 5 7}; do run formal/run_formal.sh 1 2 $g; done
SEL=8 PDR_TIMEOUT=120 BMC_TIMEOUT=240 run formal/run_formal.sh 1 2 0
PDR_TIMEOUT=300 run formal/mutant_check.sh
