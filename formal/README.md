# Formal checks of the router

`make formal` proves properties of `router_xy` for **all** input sequences, not only the tested ones.
It uses Yosys to turn the router into an AIGER circuit and ABC's property-directed reachability (PDR, an IC3 variant)
to find an inductive invariant. No SymbiYosys and no SMT solver are needed. (`yosys-smtbmc` with z3 was tried first; it was far too slow on this design.)

## Assumptions (the environment)
- An upstream sender sends into (port, VC) only while it holds a credit for it.
- A downstream receiver returns a credit only for a flit it has received.
- Reset is asserted in the first cycle and released afterwards.

## Properties (in `rtl/router_xy.sv`, under `` `ifdef FORMAL ``; selected with `FORMAL_SEL`)
| ID | Property | Result (both allocators) |
|---|---|---|
| 1 | Every input FIFO occupancy is at most `VC_DEPTH` | proved |
| 2 | Every downstream credit counter is at most `VC_DEPTH` | proved |
| 3 | Write pointer minus read pointer equals the occupancy | proved |
| 4 | Upstream credits (credits the sender holds) are at most `VC_DEPTH` | proved |
| 5 | Flits outstanding on an output VC are at most `VC_DEPTH` | proved |
| 6 | Every flit leaves on the port the XY rule gives (checked against an independent function) | proved |
| 7 | No FIFO overflow under the credit protocol | proved |
| 8 | Flit conservation: flits in = flits stored + flits out | **not proved** (PDR does not converge; bounded to about 7 cycles) |
| 9 | Lemma L1: upstream credits + occupancy = `VC_DEPTH` | proved |
| 10 | Lemma L2: downstream credits + outstanding flits (+ the flit in the output register) = `VC_DEPTH` | proved |

`FORMAL_SEL=0` asserts all of them, `-1` all but 8, `k` only property k. The two lemmas are the inductive
facts that properties 2, 4, 5 and 7 depend on; they are proved as properties in their own right.

## Scope and limits
- One router at position (1,1) (it has a neighbour in all four directions), `VC_DEPTH=2`, 8-bit payload
  (`PAYLOAD_W_DEF`). The properties concern headers, credits and counts, not payload width.
- `VC_DEPTH=2` (local depth 2) is the fully proved configuration: 76 of 76. With mesh depth 4 and local depth 2
  (`LOCAL=2 formal/run_formal.sh <alloc> 4 0`), both allocators prove 75 of 76 within the 120 s per-property limit and one
  assertion stays undecided; it was not identified or rerun with a longer limit. Other depths are not proved.
- The D2D adapter, the link and the whole mesh are **not** covered. The adapter's protection is tested by fault injection and mutation (`make mutation`).
- No liveness or deadlock-freedom property is proved.
- Property 8 (conservation) is **not proved**: PDR did not converge in 120 s, and the bounded check reached only 7 cycles
  in 240 s (no counterexample up to there). An earlier z3 bounded check of depth 4 also passed. That is weak evidence, not a proof.
  Conservation is exercised by the simulations (the scoreboard matches every packet one to one).
- Non-vacuity: `formal/run_formal.sh <alloc> <vc_depth> <goal>`, goal 1..7, asks for a trace that reaches a goal
  (a flit leaves on a port, credits run out, a FIFO fills). The expected answer is FALSIFIED, meaning the goal is reachable. Run in `make formal`: goals 1 (flit on the local port), 5 (flit on the south port) and 7 (a FIFO fills), all reached; goals 2, 3, 4 and 6 can be run by hand and were not.
- `make formal-mutant` removes the credit check from the serial allocator; the proofs must then fail.

## Reproduce
```
make formal            # about 15 minutes; writes build/formal_summary.txt
bash formal/run_formal.sh 1 2 0      # one run: allocator 1, VC_DEPTH 2, assertions
SEL=6 bash formal/run_formal.sh 1 2 0  # one property only
```
Needs Yosys (tested 0.71) with `yosys-abc` on the PATH.

## Lesson from building it
An early version reported a counterexample at frame 2 for every property. Cause: the AIGER file also exposed the router's ordinary output ports
as properties. `delete -output` in the Yosys script fixes it. Check the property count in the PDR log (here 76 assertions plus 22 constraints).
