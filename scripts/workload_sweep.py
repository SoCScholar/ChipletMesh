#!/usr/bin/env python3
"""Workload-shaped traffic on the RTL: neighbour (stencil), shuffle (FFT-like), stream
(request + response to a memory die), pointer chase (one request in flight), and uniform
random as reference, for several router buffer depths D and added D2D delays d.

Writes results/rtl_workloads.csv (one row per run). Needs verilator on the PATH.
  python3 scripts/workload_sweep.py            D in {4,16}, d in {0,4,12}, 3 seeds (a few minutes)
  python3 scripts/workload_sweep.py --quick    D=4, d in {0,4}, 1 seed
Pattern ids: 0 uniform, 3 neighbour, 4 shuffle, 5 stream, 6 pointer chase.
Replay buffer is 64 entries in every build (so it never limits).
"""
import argparse, csv, os, subprocess
from concurrent.futures import ThreadPoolExecutor

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(ROOT, "results", "rtl_workloads.csv")
RTL = [os.path.join(ROOT, "rtl", f) for f in
       ("pkg_noc_defs.sv", "router_xy.sv", "ucie_d2d_adapter.sv", "ucie_d2d_link.sv",
        "chiplet_core_stub.sv", "mesh_top.sv")]
TB = os.path.join(ROOT, "tb", "tb_perf.sv")
WAIVE = ["-Wno-UNUSEDSIGNAL", "-Wno-UNUSEDPARAM", "-Wno-UNDRIVEN", "-Wno-PINCONNECTEMPTY", "-Wno-WIDTHEXPAND",
         "-Wno-IMPORTSTAR", "-Wno-DECLFILENAME", "-Wno-WIDTHTRUNC", "-Wno-CASEINCOMPLETE"]
RATES = [0.02, 0.05, 0.1, 0.15, 0.2, 0.3, 0.5, 0.8]
PATTERNS = {0: "uniform", 3: "neighbour", 4: "shuffle", 5: "stream", 6: "pointer chase"}
WARM, MEAS, DRAIN = 500, 1500, 2500


def build(job):
    D, d = job
    mdir = os.path.join(ROOT, "build", "wl", f"D{D}_d{d}")
    exe = os.path.join(mdir, "Vtb_perf")
    os.makedirs(mdir, exist_ok=True)
    r = subprocess.run(["verilator", "--binary", "--timing", "-j", "1", "-Wno-fatal", *WAIVE,
                        f"-DVC_DEPTH_DEF={D}", f"-DD2D_DELAY_DEF={d}", "-DREPLAY_DEPTH_DEF=64",
                        "--top-module", "tb_perf", "-Mdir", mdir, *RTL, TB], capture_output=True, text=True)
    if r.returncode:
        raise SystemExit(f"verilator failed for D={D}, d={d}:\n{(r.stdout + r.stderr)[-1500:]}")
    return exe


def run(job):
    D, d, p, rate, seed, exe = job
    out = subprocess.run([exe, f"+rate={rate}", f"+pattern={p}", f"+seed={seed}", f"+warm={WARM}",
                          f"+meas={MEAS}", f"+drain={DRAIN}"], capture_output=True, text=True, check=True).stdout
    if "SCOREBOARD FAIL" in out:
        raise SystemExit("scoreboard failed: " + out[-400:])
    f = [l for l in out.splitlines() if l.count(",") == 7][0].split(",")
    warn = "WARNING" in out
    return [D, d, PATTERNS[p], rate, seed, f[3], f[4], f[5], f[6], f[7], int(warn)]


def main():
    ap = argparse.ArgumentParser(); ap.add_argument("--quick", action="store_true"); a = ap.parse_args()
    Ds, ds, seeds = ([4], [0, 4], (1,)) if a.quick else ([4, 16], [0, 4, 12], (1, 2, 3))
    pairs = [(D, d) for D in Ds for d in ds]
    with ThreadPoolExecutor(os.cpu_count() or 2) as ex:
        exes = dict(zip(pairs, ex.map(build, pairs)))
        jobs = []
        for (D, d) in pairs:
            for p in PATTERNS:
                for r in ([0.0] if p == 6 else RATES):     # pointer chase ignores the rate
                    for s in seeds:
                        jobs.append((D, d, p, r, s, exes[(D, d)]))
        rows = list(ex.map(run, jobs))
    os.makedirs(os.path.dirname(OUT), exist_ok=True)
    with open(OUT, "w", newline="") as f:
        w = csv.writer(f)
        w.writerow(["D", "d", "workload", "rate", "seed", "accepted", "latency", "drained", "mesh_err", "tx_dropped", "rto_warning"])
        w.writerows(rows)
    print(f"{len(rows)} runs written to {OUT}")
    print("any mesh_err:", any(r[8] != "0" for r in rows), "| dropped:", any(r[9] != "0" for r in rows),
          "| rto warning:", any(r[10] for r in rows))


if __name__ == "__main__":
    main()
