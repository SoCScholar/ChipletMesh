#!/usr/bin/env python3
"""Does a shallower local-port FIFO cost throughput or latency?  (VC_DEPTH_LOCAL_DEF)

The four mesh ports of a router face a die-to-die link and need deep FIFOs; the local port
faces the core, one hop away. This builds the performance testbench with the mesh-port depth D
and a local-port depth L <= D, and measures saturation throughput (offered load 1.0) and mean
latency at light load (0.05), with several seeds. Writes results/local_depth_sweep.csv.

  python3 scripts/local_depth_sweep.py            about 5-10 minutes on two cores
  python3 scripts/local_depth_sweep.py --quick
"""
import argparse, csv, os, subprocess, statistics as st
from concurrent.futures import ThreadPoolExecutor

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(ROOT, "results", "local_depth_sweep.csv")
RTL = [os.path.join(ROOT, "rtl", f) for f in
       ("pkg_noc_defs.sv", "router_xy.sv", "ucie_d2d_adapter.sv", "ucie_d2d_link.sv",
        "chiplet_core_stub.sv", "mesh_top.sv")]
TB = os.path.join(ROOT, "tb", "tb_perf.sv")
WAIVE = ["-Wno-UNUSEDSIGNAL", "-Wno-UNUSEDPARAM", "-Wno-UNDRIVEN", "-Wno-PINCONNECTEMPTY", "-Wno-WIDTHEXPAND",
         "-Wno-IMPORTSTAR", "-Wno-DECLFILENAME", "-Wno-WIDTHTRUNC", "-Wno-CASEINCOMPLETE"]


def build(job):
    D, L, d = job
    mdir = os.path.join(ROOT, "build", "ldep", f"D{D}_L{L}_d{d}")
    exe = os.path.join(mdir, "Vtb_perf")
    if not os.path.exists(exe):
        os.makedirs(mdir, exist_ok=True)
        r = subprocess.run(["verilator", "--binary", "--timing", "-j", "1", "-Wno-fatal", *WAIVE,
                            f"-DVC_DEPTH_DEF={D}", f"-DVC_DEPTH_LOCAL_DEF={L}", f"-DD2D_DELAY_DEF={d}",
                            "-DREPLAY_DEPTH_DEF=64", "--top-module", "tb_perf", "-Mdir", mdir, *RTL, TB],
                           capture_output=True, text=True)
        if r.returncode:
            raise SystemExit(f"verilator failed for {job}:\n{(r.stdout + r.stderr)[-1500:]}")
    return exe


def run(job):
    D, L, d, seed, rate, exe = job
    out = subprocess.run([exe, f"+rate={rate}", "+pattern=0", f"+seed={seed}", "+warm=1000",
                          "+meas=3000", "+drain=0"], capture_output=True, text=True, check=True).stdout
    if "SCOREBOARD FAIL" in out:
        raise SystemExit("scoreboard failed: " + out[-400:])
    f = [l for l in out.splitlines() if l.count(",") == 7][0].split(",")
    # pattern,rate,seed,accepted,avg_latency,delivered_all,mesh_err,tx_dropped
    return [D, L, d, rate, seed, f[3], f[4], f[6], f[7]]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--quick", action="store_true")
    a = ap.parse_args()
    cfgs = [(4, 4, 0), (4, 2, 0), (4, 4, 8), (4, 2, 8), (8, 8, 8), (8, 4, 8), (8, 2, 8)]
    seeds = (1, 2) if a.quick else (1, 2, 3, 4, 5)
    if a.quick: cfgs = cfgs[:4]
    with ThreadPoolExecutor(os.cpu_count() or 2) as ex:
        exes = dict(zip(cfgs, ex.map(build, cfgs)))
        jobs = [(D, L, d, s, r, exes[(D, L, d)]) for (D, L, d) in cfgs for s in seeds for r in (1.0, 0.05)]
        rows = list(ex.map(run, jobs))
    os.makedirs(os.path.dirname(OUT), exist_ok=True)
    with open(OUT, "w", newline="") as f:
        w = csv.writer(f)
        w.writerow(["D", "L", "d", "rate", "seed", "accepted", "avg_latency", "mesh_err", "tx_dropped"])
        w.writerows(rows)
    print("D  L  d | saturation (flits/node/cycle) | latency at load 0.05 (cycles)")
    for (D, L, d) in cfgs:
        sat = [float(r[5]) for r in rows if r[:3] == [D, L, d] and r[3] == 1.0]
        lat = [float(r[6]) for r in rows if r[:3] == [D, L, d] and r[3] == 0.05]
        print(f"{D:2d} {L:2d} {d:2d} | {st.mean(sat):.3f} (sd {st.pstdev(sat):.3f}) | {st.mean(lat):.2f}")
    print("any mesh_err:", any(r[7] != "0" for r in rows), "| any dropped injection at load 0.05:",
          any(r[8] != "0" for r in rows if r[3] == 0.05))


if __name__ == "__main__":
    main()
