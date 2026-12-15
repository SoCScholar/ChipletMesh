#!/usr/bin/env python3
"""Latency vs offered load, measured on the RTL with tb/tb_perf.sv.

Runs the compiled Verilator testbench (build/vl_perf/Vtb_perf, made by
`make vl-perf-build`) for three traffic patterns, a range of offered loads and
five seeds, and writes results/rtl_latency_vs_load.csv (one row per run, so the
spread over seeds can be shown). Takes a few minutes on two cores.
"""
import csv, os, subprocess, sys
from concurrent.futures import ThreadPoolExecutor

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SIM = os.path.join(ROOT, "build", "vl_perf", "Vtb_perf")
OUT = os.path.join(ROOT, "results", "rtl_latency_vs_load.csv")

RATES = {0: [0.02, 0.1, 0.2, 0.3, 0.4, 0.5, 0.6, 0.65, 0.7, 0.75, 0.8, 0.9],   # uniform
         1: [0.02, 0.1, 0.2, 0.3, 0.35, 0.4, 0.45, 0.5, 0.55, 0.6],            # bit-complement
         2: [0.02, 0.1, 0.15, 0.2, 0.25, 0.3, 0.35, 0.4, 0.45, 0.5]}           # hotspot
SEEDS = (1, 2, 3, 4, 5)
WARM, MEAS, DRAIN = 500, 1500, 2500


def run(job):
    p, r, s = job
    out = subprocess.run([SIM, f"+rate={r}", f"+pattern={p}", f"+seed={s}",
                          f"+warm={WARM}", f"+meas={MEAS}", f"+drain={DRAIN}"],
                         capture_output=True, text=True, check=True).stdout
    if "SCOREBOARD FAIL" in out:
        raise SystemExit("scoreboard failed: " + out[-400:])
    return [l for l in out.splitlines() if l.count(",") == 7][0].split(",")


def main():
    if not os.path.exists(SIM):
        sys.exit("build/vl_perf/Vtb_perf not found: run `make vl-perf-build` first")
    jobs = [(p, r, s) for p in RATES for r in RATES[p] for s in SEEDS]
    with ThreadPoolExecutor(os.cpu_count() or 2) as ex:
        rows = list(ex.map(run, jobs))
    os.makedirs(os.path.dirname(OUT), exist_ok=True)
    with open(OUT, "w", newline="") as f:
        w = csv.writer(f)
        w.writerow(["pattern", "rate", "seed", "accepted", "latency", "drained", "mesh_err", "tx_dropped"])
        w.writerows(rows)
    print(f"{len(rows)} runs written to {OUT}")
    print("any mesh_err:", any(r[6] != "0" for r in rows), "| any dropped injection:", any(r[7] != "0" for r in rows))


if __name__ == "__main__":
    main()
