#!/usr/bin/env python3
"""Switch allocator (serial vs parallel) and mesh size (4x2 vs 4x4), measured on the RTL.

Builds the performance testbench with Verilator once per (ALLOC_PAR_DEF, MESH_X_DEF, MESH_Y_DEF)
and runs uniform, bit-complement and hotspot traffic at several offered loads, plus saturation
(offered load 1.0), with several seeds. Writes results/rtl_alloc_mesh.csv, one row per run.

  python3 scripts/alloc_mesh_sweep.py            4 configurations, 3 seeds (a few minutes)
  python3 scripts/alloc_mesh_sweep.py --quick    1 seed
Needs verilator on the PATH. Replay buffer 64, no extra D2D delay, VC depth 4 (the paper's design point).
"""
import argparse, csv, os, subprocess
from concurrent.futures import ThreadPoolExecutor

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(ROOT, "results", "rtl_alloc_mesh.csv")
RTL = [os.path.join(ROOT, "rtl", f) for f in
       ("pkg_noc_defs.sv", "router_xy.sv", "ucie_d2d_adapter.sv", "ucie_d2d_link.sv",
        "chiplet_core_stub.sv", "mesh_top.sv")]
TB = os.path.join(ROOT, "tb", "tb_perf.sv")
WAIVE = ["-Wno-UNUSEDSIGNAL", "-Wno-UNUSEDPARAM", "-Wno-UNDRIVEN", "-Wno-PINCONNECTEMPTY", "-Wno-WIDTHEXPAND",
         "-Wno-IMPORTSTAR", "-Wno-DECLFILENAME", "-Wno-WIDTHTRUNC", "-Wno-CASEINCOMPLETE"]
CONFIGS = [(a, 4, y) for y in (2, 4) for a in (0, 1)]          # (alloc, mesh_x, mesh_y)
RATES = [0.02, 0.1, 0.2, 0.3, 0.4, 0.5, 0.6, 0.8, 1.0]
PATTERNS = {0: "uniform", 1: "complement", 2: "hotspot"}
WARM, MEAS, DRAIN = 500, 1500, 2500


def build(cfg):
    a, x, y = cfg
    mdir = os.path.join(ROOT, "build", "am", f"A{a}_{x}x{y}")
    os.makedirs(mdir, exist_ok=True)
    r = subprocess.run(["verilator", "--binary", "--timing", "-j", "1", "-Wno-fatal", *WAIVE,
                        f"-DALLOC_PAR_DEF={a}", f"-DMESH_X_DEF={x}", f"-DMESH_Y_DEF={y}",
                        "-DREPLAY_DEPTH_DEF=64", "--top-module", "tb_perf", "-Mdir", mdir, *RTL, TB],
                       capture_output=True, text=True)
    if r.returncode:
        raise SystemExit(f"verilator failed for {cfg}:\n{(r.stdout + r.stderr)[-1500:]}")
    return os.path.join(mdir, "Vtb_perf")


def run(job):
    cfg, p, rate, seed, exe = job
    out = subprocess.run([exe, f"+rate={rate}", f"+pattern={p}", f"+seed={seed}", f"+warm={WARM}",
                          f"+meas={MEAS}", f"+drain={DRAIN}"], capture_output=True, text=True, check=True).stdout
    if "SCOREBOARD FAIL" in out:
        raise SystemExit("scoreboard failed: " + out[-400:])
    f = [l for l in out.splitlines() if l.count(",") == 7][0].split(",")
    return [cfg[0], f"{cfg[1]}x{cfg[2]}", PATTERNS[p], rate, seed, f[3], f[4], f[5], f[6], f[7], int("WARNING" in out)]


def main():
    ap = argparse.ArgumentParser(); ap.add_argument("--quick", action="store_true"); a = ap.parse_args()
    seeds = (1,) if a.quick else (1, 2, 3)
    with ThreadPoolExecutor(os.cpu_count() or 2) as ex:
        exes = dict(zip(CONFIGS, ex.map(build, CONFIGS)))
        jobs = [(c, p, r, s, exes[c]) for c in CONFIGS for p in PATTERNS for r in RATES for s in seeds]
        rows = list(ex.map(run, jobs))
    os.makedirs(os.path.dirname(OUT), exist_ok=True)
    with open(OUT, "w", newline="") as f:
        w = csv.writer(f)
        w.writerow(["alloc_parallel", "mesh", "pattern", "rate", "seed", "accepted", "latency", "drained",
                    "mesh_err", "tx_dropped", "rto_warning"])
        w.writerows(rows)
    print(f"{len(rows)} runs written to {OUT}")
    print("any mesh_err:", any(r[8] != "0" for r in rows), "| dropped:", any(r[9] != "0" for r in rows),
          "| rto warning:", any(r[10] for r in rows))


if __name__ == "__main__":
    main()
