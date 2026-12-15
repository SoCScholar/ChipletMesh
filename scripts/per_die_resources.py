#!/usr/bin/env python3
"""Build the per-die resource table from the Yosys reports (Xilinx 7-series mapping).

Inputs  (written by `make synth-yosys` and `bash synth/run_yosys_die.sh`):
    synth/reports/router_xy_xc7.log, ucie_d2d_adapter_xc7.log   standalone modules
    synth/reports/die_corner_xc7.log, die_inner_xc7.log         whole dies (unused ports tied off)
Output: results/resources_per_die.csv  and a printed table.

A die is one router plus one adapter per neighbour. The 2x4 mesh has 4 corner dies
(2 neighbours) and 4 inner dies (3 neighbours), so 4*2 + 4*3 = 20 adapters.
The core stubs are test-bench traffic and are not counted.
"""
import csv, re, sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
REP = ROOT / "synth" / "reports"
DIES = {"corner": dict(count=4, neighbours=2), "inner": dict(count=4, neighbours=3)}


def stat_block(log: Path, module: str) -> dict:
    """Cell counts of the first `=== module ===` statistics block."""
    text = log.read_text(errors="replace")
    m = re.search(rf"=== {module} ===(.*?)(?:\n=== |\Z)", text, flags=re.S)
    if not m:
        sys.exit(f"no statistics block for {module} in {log}")
    cells = {}
    for line in m.group(1).splitlines():
        k = re.match(r"\s+(\d+)\s+([A-Za-z0-9_$]+)\s*$", line)
        if k:
            cells[k.group(2)] = int(k.group(1))
    return cells


def summarize(c: dict) -> dict:
    return dict(
        LUT=sum(v for k, v in c.items() if re.fullmatch(r"LUT[1-6]", k)),
        FF=sum(v for k, v in c.items() if re.fullmatch(r"FD[CPRS]E?", k)),
        RAM32M=c.get("RAM32M", 0),
        DSP=sum(v for k, v in c.items() if k.startswith("DSP48")),
        BRAM=sum(v for k, v in c.items() if k.startswith("RAMB")),
        CARRY4=c.get("CARRY4", 0),
        MUXF7_8=c.get("MUXF7", 0) + c.get("MUXF8", 0),
    )


def fields(d):
    return [d[k] for k in ("LUT", "FF", "RAM32M", "DSP", "BRAM", "CARRY4", "MUXF7_8")]


router = summarize(stat_block(REP / "router_xy_xc7.log", "router_xy"))
adapter = summarize(stat_block(REP / "ucie_d2d_adapter_xc7.log", "ucie_d2d_adapter"))

rows, whole = [], {}
head = ["die_type", "dies_in_mesh", "neighbours", "method", "LUT", "FF", "RAM32M", "DSP", "BRAM", "CARRY4", "MUXF7_8"]
for name, g in DIES.items():
    n = g["neighbours"]
    naive = {k: router[k] + n * adapter[k] for k in router}
    rows.append([name, g["count"], n, "router + n x adapter, standalone (upper bound)"] + fields(naive))
    log = REP / f"die_{name}_xc7.log"
    if log.exists():
        w = summarize(stat_block(log, "die_wrap"))
        whole[name] = w
        rows.append([name, g["count"], n, "whole die, unused ports tied off (measured)"] + fields(w))

if len(whole) == 2:
    tot = {k: sum(DIES[n]["count"] * whole[n][k] for n in DIES) for k in router}
    rows.append(["mesh total (8 dies)", 8, "", "sum of whole-die results"] + fields(tot))
naive_tot = {k: sum(DIES[n]["count"] * (router[k] + DIES[n]["neighbours"] * adapter[k]) for n in DIES) for k in router}
rows.append(["mesh total (8 dies)", 8, "", "8 routers + 20 adapters, standalone (upper bound)"] + fields(naive_tot))

out = ROOT / "results" / "resources_per_die.csv"
with out.open("w", newline="") as f:
    w = csv.writer(f)
    w.writerow(head)
    w.writerows(rows)
print(f"router standalone : {router}")
print(f"adapter standalone: {adapter}\n")
print(",".join(head))
for r in rows:
    print(",".join(str(x) for x in r))
print(f"\nwritten: {out.relative_to(ROOT)}")
