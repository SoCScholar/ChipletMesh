# Changelog

## 0.2.0 (unreleased)
- Credit words carry an even-parity bit; a failed word is dropped and flagged (`cred_error_sticky`).
- `link_err` is high only while a sequence gap is open; `link_gap_recovered` records that replay repaired it.
- Per-flit scoreboard on every random-traffic run; sweeps abort on a failure.
- Parallel (input-first separable) switch allocator, selectable with `ALLOC_PAR_DEF=1`.
- Mesh size selectable with `MESH_X_DEF` / `MESH_Y_DEF`; directed mesh test runs at 4x2 and 4x4 (`make test-variants`).
- `make mutation`: four disabled features, each must fail the link test.
- Per-port FIFO depth: `VC_DEPTH_LOCAL_DEF` sets the local (core) port depth separately from the four mesh ports (`VC_DEPTH_DEF`). The default equals the mesh depth, so existing results do not change. `make test-variants` now also runs mixed-depth meshes; `scripts/local_depth_sweep.py` and `synth/run_yosys_local_depth.sh` measure the effect: local depth 2 saves 592 of 6,718 router flip-flops and costs no measurable throughput or latency. Formal: 75 of 76 assertions proved for mesh depth 4 / local depth 2, one undecided.
- Formal proofs of the router (`make formal`, Yosys + ABC PDR): 76 assertions proved without a bound for both allocators at `VC_DEPTH=2` (no overflow, credit limits, XY routing, two credit lemmas). Flit conservation is not proved (PDR did not converge). Reachability checks and a credit-check mutant show the proofs are not vacuous.
- Top module renamed `mesh_2x4_top` -> `mesh_top`.

## 0.1.0
- First public version: 2x4 mesh, five-port VC routers, UCIe-style D2D link with CRC-8, go-back-N retry.
