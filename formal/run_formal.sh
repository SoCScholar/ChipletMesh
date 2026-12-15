#!/usr/bin/env bash
# Unbounded proof of the router properties with Yosys + ABC's PDR (IC3). No SymbiYosys needed.
#   formal/run_formal.sh [alloc 0|1] [vc_depth] [cover_goal 1..7 | 0 = assertions]
# cover_goal k>0 asks ABC to FIND a trace that reaches goal k (see router_xy.sv): there the
# expected answer is "falsified" (the goal is reachable, so the assertion proof is not vacuous).
# The flit payload is cut to 8 bits: the properties concern headers, credits and counts only.
set -uo pipefail
cd "$(dirname "$0")/.."
ALLOC=${1:-0}; VCD=${2:-2}; COVER=${3:-0}
SRC=${ROUTER_SRC:-rtl/router_xy.sv}
OUT=build/formal_a${ALLOC}_d${VCD}_c${COVER}; mkdir -p "$OUT"
DEFS="-DFORMAL -DPAYLOAD_W_DEF=8 -DALLOC_PAR_DEF=${ALLOC} -DVC_DEPTH_DEF=${VCD}"
[ "$COVER" != 0 ] && DEFS="$DEFS -DFORMAL_COVER=${COVER}"
[ -n "${SEL:-}" ] && DEFS="$DEFS -DFORMAL_SEL=${SEL}"
[ -n "${LOCAL:-}" ] && DEFS="$DEFS -DVC_DEPTH_LOCAL_DEF=${LOCAL}" && TAGL="_L${LOCAL}"
[ -n "${SEL:-}" ] && OUT=${OUT}_sel${SEL}
OUT=${OUT}${TAGL:-}
[ -n "${TAG:-}" ] && OUT=${OUT}_${TAG}
mkdir -p "$OUT"
# Yosys's SystemVerilog reader wants package types written with their prefix (see synth/qualify.sh).
sed -E 's/(^|[^:a-zA-Z_])(flit_t|port_e|flit_type_e)\b/\1pkg_noc_defs::\2/g' "$SRC" > "$OUT/router_q.sv"
# X=1,Y=1 router: has neighbours in all four directions, so every routing branch matters.
yosys -q -l "$OUT/yosys.log" -p "
  read_verilog -sv -formal $DEFS rtl/pkg_noc_defs.sv $OUT/router_q.sv
  chparam -set X_COORD 1 -set Y_COORD 1 router_xy
  prep -top router_xy
  async2sync
  delete -output
  dffunmap
  memory_map
  opt -fast
  techmap
  opt -fast -nosdff -nodffe
  dffunmap
  aigmap
  setundef -zero
  opt_clean
  write_aiger -zinit -I -B $OUT/router.aig" || { echo "yosys failed, see $OUT/yosys.log"; exit 2; }
timeout ${PDR_TIMEOUT:-1500} yosys-abc -c "read_aiger $OUT/router.aig; fold; strash; pdr ${PDR_ARGS:-} -v" > "$OUT/pdr.log" 2>&1
RC=$?
if   grep -q "Property proved" "$OUT/pdr.log";                 then R="PROVED"
elif grep -qE "Properties: .*Disproved = 0\. Undecided = 0\." "$OUT/pdr.log"; then R="PROVED ($(grep -oE 'Proved = [0-9]+' "$OUT/pdr.log" | tail -1 | cut -d' ' -f3) properties)"
elif grep -qE "Properties: .*Disproved = [1-9]" "$OUT/pdr.log"; then R="FALSIFIED"
elif grep -qE "was asserted in frame|falsified|disproved" "$OUT/pdr.log"; then R="FALSIFIED"
elif [ $RC = 124 ];                                            then R="TIMEOUT"
else R="UNKNOWN (see $OUT/pdr.log)"; fi
if [ "$R" = TIMEOUT ] && [ "$COVER" = 0 ]; then
  # PDR did not converge (the property needs a stronger invariant). Fall back to a bounded check.
  BD=${BMC_DEPTH:-25}   # the bound is reached only if the solver is fast enough; the log shows how far it got
  timeout ${BMC_TIMEOUT:-300} yosys-abc -c "read_aiger $OUT/router.aig; fold; strash; bmc3 -F $BD -v" > "$OUT/bmc.log" 2>&1
  if   grep -qE "was asserted in frame|was falsified" "$OUT/bmc.log"; then R="FALSIFIED (bounded check)"
  elif grep -qE "No output asserted in $BD frames|No output failed|reached" "$OUT/bmc.log"; then R="NOT PROVED; no counterexample within $BD cycles"
  else R="NOT PROVED; bounded check inconclusive (see $OUT/bmc.log)"; fi
fi
echo "router alloc=$ALLOC VC_DEPTH=$VCD goal=$COVER${SEL:+ property=$SEL} : $R"
