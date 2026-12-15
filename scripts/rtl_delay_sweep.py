#!/usr/bin/env python3
"""Saturation throughput vs added D2D delay and buffer depth, measured on the RTL.

The RTL link has a configurable delay line (D2D_DELAY_DEF, cycles per direction on
data, credit and ACK wires) and the router FIFO depth is a compile-time macro
(VC_DEPTH_DEF). This script builds the performance testbench with Verilator once
per (D, d) pair and runs it at an offered load of 1.0 flit/node/cycle with several
seeds. It writes results/rtl_delay_sweep.csv. The paper compares these points with
the cycle-level model (Fig. 6).

  python3 scripts/rtl_delay_sweep.py            full sweep (about 15-25 minutes on two cores)
  python3 scripts/rtl_delay_sweep.py --quick    D in {4, 8}, d in {0, 4, 8}, 2 seeds (a few minutes)
  python3 scripts/rtl_delay_sweep.py --mesh 4x4 --ds 0,10 --Ds 4,32 --seeds 3 --out results/rtl_delay_sweep_4x4.csv
                                                a second mesh size (scalability check)

Needs verilator on the PATH. Replay buffer is 64 entries for every build, so that
the replay buffer never limits the deeper-buffer, longer-delay points.
"""
import argparse, csv, os, subprocess
from concurrent.futures import ThreadPoolExecutor

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(ROOT, "results", "rtl_delay_sweep.csv")
RTL = [os.path.join(ROOT, "rtl", f) for f in
       ("pkg_noc_defs.sv", "router_xy.sv", "ucie_d2d_adapter.sv", "ucie_d2d_link.sv",
        "chiplet_core_stub.sv", "mesh_top.sv")]
TB = os.path.join(ROOT, "tb", "tb_perf.sv")
WAIVE = ["-Wno-UNUSEDSIGNAL", "-Wno-UNUSEDPARAM", "-Wno-UNDRIVEN", "-Wno-PINCONNECTEMPTY", "-Wno-WIDTHEXPAND",
         "-Wno-IMPORTSTAR", "-Wno-DECLFILENAME", "-Wno-WIDTHTRUNC", "-Wno-CASEINCOMPLETE"]
WARM, MEAS = 1000, 3000


MESH = (4, 2)


def build(job):
    D, d = job
    mdir = os.path.join(ROOT, "build", "dly", f"D{D}_d{d}" + ("" if MESH == (4, 2) else f"_{MESH[0]}x{MESH[1]}"))
    exe = os.path.join(mdir, "Vtb_perf")
    if not os.path.exists(exe):
        os.makedirs(mdir, exist_ok=True)
        r = subprocess.run(["verilator", "--binary", "--timing", "-j", "1", "-Wno-fatal", *WAIVE,
                            f"-DVC_DEPTH_DEF={D}", f"-DD2D_DELAY_DEF={d}", f"-DMESH_X_DEF={MESH[0]}", f"-DMESH_Y_DEF={MESH[1]}", "-DREPLAY_DEPTH_DEF=64",
                            "--top-module", "tb_perf", "-Mdir", mdir, *RTL, TB],
                           capture_output=True, text=True)
        if r.returncode:
            raise SystemExit(f"verilator failed for D={D}, d={d}:\n{(r.stdout + r.stderr)[-1500:]}")
    return exe


def run(job):
    D, d, seed, exe = job
    out = subprocess.run([exe, "+rate=1.0", "+pattern=0", f"+seed={seed}", f"+warm={WARM}",
                          f"+meas={MEAS}", "+drain=0"], capture_output=True, text=True, check=True).stdout
    if "SCOREBOARD FAIL" in out:
        raise SystemExit("scoreboard failed: " + out[-400:])
    f = [l for l in out.splitlines() if l.count(",") == 7][0].split(",")
    # pattern,rate,seed,accepted,avg_latency,delivered_all,mesh_err,tx_dropped
    return [D, d, seed, f[3], f[6], f[7]]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--quick", action="store_true")
    ap.add_argument("--mesh", default="4x2", help="mesh size XxY (default 4x2)")
    ap.add_argument("--ds", help="comma-separated added delays, e.g. 0,10")
    ap.add_argument("--Ds", help="comma-separated buffer depths, e.g. 4,32")
    ap.add_argument("--seeds", type=int, help="number of seeds (1..n)")
    ap.add_argument("--out", help="output CSV (default results/rtl_delay_sweep.csv)")
    a = ap.parse_args()
    global MESH, OUT
    MESH = tuple(int(v) for v in a.mesh.split("x"))
    if a.out:
        OUT = os.path.join(ROOT, a.out)
    Ds, ds, seeds = ([4, 8], [0, 4, 8], (1, 2)) if a.quick else ([4, 8, 16], [0, 2, 4, 8, 12], (1, 2, 3))
    if a.Ds: Ds = [int(v) for v in a.Ds.split(",")]
    if a.ds: ds = [int(v) for v in a.ds.split(",")]
    if a.seeds: seeds = tuple(range(1, a.seeds + 1))
    pairs = [(D, d) for D in Ds for d in ds]
    with ThreadPoolExecutor(os.cpu_count() or 2) as ex:
        exes = dict(zip(pairs, ex.map(build, pairs)))
        print(f"{len(pairs)} builds done")
        rows = list(ex.map(run, [(D, d, s, exes[(D, d)]) for (D, d) in pairs for s in seeds]))
    os.makedirs(os.path.dirname(OUT), exist_ok=True)
    with open(OUT, "w", newline="") as f:
        w = csv.writer(f)
        w.writerow(["D", "d", "seed", "accepted", "mesh_err", "tx_dropped"])
        w.writerows(rows)
    print(f"{len(rows)} runs written to {OUT}")
    print("any mesh_err:", any(r[4] != "0" for r in rows), "| any dropped injection:", any(r[5] != "0" for r in rows))


if __name__ == "__main__":
    main()
