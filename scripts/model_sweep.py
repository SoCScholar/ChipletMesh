#!/usr/bin/env python3
"""Parameter sweeps with the RTL-calibrated cycle-level model (model/noc_model.c).

Writes
  results/model_calibrated_sweep.csv  saturation throughput vs added D2D delay d,
                                      buffer depth D and mesh size (Figs. 6, 7)
  results/model_latency_vs_load.csv   latency vs offered load at d = 0, D = 4
                                      on the 4x2 mesh (model overlay in Fig. 5)
Needs build/noc_model (`make model`). Takes a few minutes on two cores.
"""
import itertools, os, subprocess
from concurrent.futures import ThreadPoolExecutor
import pandas as pd

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BIN = os.path.join(ROOT, "build", "noc_model")
RES = os.path.join(ROOT, "results")
FB, CB, INJ, EJ = 4, 1, 2, 1   # timing measured on the RTL: hop, credit, injection, ejection
WARM, MEAS = 3000, 20000
SEEDS = (1, 2, 3)


def run(args, drain=1):
    pat, rate, d, D, seed, nx, ny = args
    o = subprocess.run([BIN, str(pat), str(rate), str(d), str(D), str(seed), str(WARM), str(MEAS), str(drain),
                        str(nx), str(ny), str(FB), str(CB), str(INJ), str(EJ)],
                       capture_output=True, text=True, check=True).stdout.strip().split(",")
    return dict(pattern=pat, rate=rate, nx=nx, ny=ny, d=int(o[2]), D=int(o[3]), seed=int(o[4]),
                accepted=float(o[5]), latency=float(o[6]), drained=int(o[7]), max_occ=int(o[8]))


def max_link_load(nx, ny):
    """Largest per-link load of XY routing under uniform traffic (no self-traffic), per unit injection."""
    load, n = {}, nx * ny
    for s, t in itertools.permutations(range(n), 2):
        x, y, tx, ty = s % nx, s // nx, t % nx, t // nx
        while x != tx:
            nxt = x + (1 if tx > x else -1); load[(x, y, nxt, y)] = load.get((x, y, nxt, y), 0) + 1 / (n - 1); x = nxt
        while y != ty:
            nxt = y + (1 if ty > y else -1); load[(x, y, x, nxt)] = load.get((x, y, x, nxt), 0) + 1 / (n - 1); y = nxt
    return max(load.values())


def main():
    pool = ThreadPoolExecutor(os.cpu_count() or 2)
    delays = [0, 1, 2, 3, 4, 6, 8, 10, 12, 15, 20]
    jobs = [(0, 1.0, d, D, s, 4, 2) for d in delays for D in (4, 8, 16, 32) for s in SEEDS]
    jobs += [(0, 1.0, d, D, s, nx, ny) for (nx, ny) in [(4, 4), (8, 4), (8, 8)]
             for d in delays for D in (4, 32) for s in SEEDS]
    f = pd.DataFrame(pool.map(run, jobs))
    assert (f.max_occ <= f.D).all(), "a buffer overflowed"
    f["mesh"] = f.nx.astype(str) + "x" + f.ny.astype(str)
    ml = {f"{a}x{b}": max_link_load(a, b) for a, b in [(4, 2), (4, 4), (8, 4), (8, 8)]}
    s = f.groupby(["mesh", "d", "D"]).accepted.agg(["mean", "std"]).reset_index()
    s["t_rt"] = 2 * s.d + FB + CB
    s["bound"] = [min(1, 1 / ml[m]) * min(1.0, 2 * D / t) for m, D, t in zip(s.mesh, s.D, s.t_rt)]
    s["rel_to_d0"] = s["mean"] / s.groupby(["mesh", "D"])["mean"].transform("first")
    s.to_csv(os.path.join(RES, "model_calibrated_sweep.csv"), index=False)

    rates = [round(0.02 * i, 2) for i in range(1, 49)]
    jobs = [(p, r, 0, 4, s, 4, 2) for p in (0, 1, 2) for r in rates for s in SEEDS]
    lat = pd.DataFrame(pool.map(lambda j: run(j, drain=30000), jobs))
    lat.to_csv(os.path.join(RES, "model_latency_vs_load.csv"), index=False)
    print("written:", "model_calibrated_sweep.csv,", "model_latency_vs_load.csv")


if __name__ == "__main__":
    main()
