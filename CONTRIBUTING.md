# Contributing

Thanks for looking at ChipletMesh. It is a research prototype, so small, well-tested changes are the easiest to merge.

## Before you open a pull request

```bash
make lint            # Verilator lint, must exit 0
make test            # Icarus + Verilator: mesh test, link test, scoreboard self-check
make test-variants   # the mesh test at 4x2 and 4x4, both allocators
make mutation        # the link test must still catch all four disabled features
make formal          # router properties (Yosys + ABC), a few minutes
```

If you change RTL that affects a number in `results/` or in the paper, say which sweep you re-ran
(`make rtl-sweep`, `make workloads`, `make alloc-mesh`) and attach the changed CSV.

## Rules for RTL changes

- Keep one source of truth for each parameter: `rtl/pkg_noc_defs.sv`. Add a `_DEF` macro there if a sweep needs to override it.
- Yosys 0.71's built-in reader is part of the flow. `import pkg::*` inside a module header, `$bits(type)` and struct-typed arrays break it (see `docs/PORTABILITY.md`).
- A new protocol feature needs a fault-injection phase in `tb/tb_d2d_replay.sv` and a line in `scripts/mutation_runs.sh` that shows the test fails without it.
- Do not claim a clock frequency or power figure unless it comes from a place-and-route run you can attach.

## Reporting a bug

Use the issue template. Include the tool versions printed by `make check-tools` and the exact command.
