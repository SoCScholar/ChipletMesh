#!/usr/bin/env python3
"""Draw Figs. 5-7 of the paper from the CSV files in results/.

  fig5_latency_vs_load.png        RTL measurement (markers) and calibrated model (lines)
  fig6_throughput_vs_d2d_delay.png saturation throughput vs added D2D delay, four buffer depths
  fig7_scalability.png             relative throughput vs added D2D delay, four mesh sizes
"""
import os
import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
import pandas as pd

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
RES = os.path.join(ROOT, "results")
plt.rcParams.update({"pdf.fonttype": 42, "font.size": 8, "axes.labelsize": 9, "axes.titlesize": 9, "legend.fontsize": 7,
                     "axes.spines.top": False, "axes.spines.right": False, "savefig.dpi": 400,
                     "savefig.bbox": "tight", "axes.titlelocation": "left"})
PAT = {0: ("Uniform", "#1f5faf", "o"), 1: ("Bit-complement", "#d9731f", "s"), 2: ("Hotspot", "#2a9d8f", "^")}


def save(fig, name):
    """PNG for the README, vector PDF for the paper."""
    for ext in ("png", "pdf"):
        fig.savefig(os.path.join(RES, f"{name}.{ext}"))


def fig5():
    rtl = pd.read_csv(os.path.join(RES, "rtl_latency_vs_load.csv"))
    mod = pd.read_csv(os.path.join(RES, "model_latency_vs_load.csv"))
    fig, ax = plt.subplots(figsize=(3.45, 2.6))
    for p, (name, c, m) in PAT.items():
        g = mod[(mod.pattern == p) & (mod.drained == 1)].groupby("rate").latency.mean()
        g = g[g < 100]
        ax.plot(g.index, g.values, color=c, lw=1.0, alpha=0.8)
        r = rtl[(rtl.pattern == p)].groupby("rate").agg(lat=("latency", "mean"), sd=("latency", "std"),
                                                          ok=("drained", "min"), n=("seed", "count"))
        r = r[(r.ok == 1) & (r.lat < 100)]
        ax.errorbar(r.index, r.lat, yerr=r.sd.fillna(0), ls="none", marker=m, ms=3.5, color=c, label=name,
                    elinewidth=0.6, capsize=1.0)
    ax.set_xlabel("Offered load (flits/node/cycle)")
    ax.set_ylabel("Average latency (cycles)")
    ax.set_ylim(0, 100); ax.set_xlim(0, 0.95)
    ax.legend(loc="upper left", frameon=False, title="markers: RTL, mean ± 1 s.d. of 5 seeds\nlines: model", title_fontsize=7)
    ax.set_title("Latency stays flat until saturation")
    save(fig, "fig5_latency_vs_load"); plt.close(fig)


def fig6():
    s = pd.read_csv(os.path.join(RES, "model_calibrated_sweep.csv"))
    col = {4: "#1f5faf", 8: "#d9731f", 16: "#2a9d8f", 32: "#4d4d4d"}
    mk = {4: "o", 8: "s", 16: "^", 32: "D"}
    fig, ax = plt.subplots(figsize=(3.45, 2.6))
    for D in col:
        g = s[(s.mesh == "4x2") & (s.D == D)].sort_values("d")
        ax.plot(g.d, g["bound"], ls="--", lw=0.8, color=col[D])
        ax.plot(g.d, g["mean"], marker=mk[D], ms=2.5, lw=1.3, color=col[D])
        ax.text(g.d.iloc[-1] + 0.4, g["mean"].iloc[-1], f"D={D}", color=col[D], va="center", fontsize=8)
    ax.set_xlabel("Added D2D delay per direction (cycles)")
    ax.set_ylabel("Accepted throughput\n(flits/node/cycle)")
    ax.set_xlim(-0.5, 25); ax.set_ylim(0, 0.95)
    rd_path = os.path.join(RES, "rtl_delay_sweep.csv")
    if os.path.exists(rd_path):
        rd = pd.read_csv(rd_path).groupby(["D", "d"]).accepted.agg(["mean", "std"]).reset_index()
        for D in sorted(rd.D.unique()):
            g = rd[rd.D == D].sort_values("d")
            ax.errorbar(g.d, g["mean"], yerr=g["std"].fillna(0), ls="none", marker=mk[D], ms=4.5, mfc="white",
                        mec=col[D], ecolor=col[D], elinewidth=0.7, capsize=1.2, zorder=5)
        ax.text(0.3, 0.05, "lines: model (dashed: bound)   open markers: RTL", fontsize=6.5, color="#6B6B6B")
    else:
        ax.text(0.3, 0.05, "solid: model   dashed: bound", fontsize=7, color="#6B6B6B")
    ax.set_title("Deeper buffers hide longer D2D delay")
    save(fig, "fig6_throughput_vs_d2d_delay"); plt.close(fig)


def fig7():
    s = pd.read_csv(os.path.join(RES, "model_calibrated_sweep.csv"))
    col = {"4x2": "#1f5faf", "4x4": "#d9731f", "8x4": "#2a9d8f", "8x8": "#4d4d4d"}
    mk = {"4x2": "o", "4x4": "s", "8x4": "^", "8x8": "D"}
    fig, ax = plt.subplots(figsize=(3.4, 2.6))
    for m in col:
        g = s[(s.mesh == m) & (s.D == 4)].sort_values("d")
        h = s[(s.mesh == m) & (s.D == 32)].sort_values("d")
        ax.plot(g.d, g.rel_to_d0, marker=mk[m], ms=2.5, lw=1.2, color=col[m], label=f"{m} mesh")
        ax.plot(h.d, h.rel_to_d0, ls="--", lw=0.9, color=col[m])
    ax.text(10, 1.035, "D=32, all meshes", fontsize=7, color="#6B6B6B", ha="center")
    ax.text(0.3, 0.06, "solid: D=4   dashed: D=32", fontsize=7, color="#6B6B6B")
    ax.legend(loc="center right", frameon=False)
    ax.set_xlabel("Added D2D delay per direction (cycles)")
    ax.set_ylabel("Throughput relative\nto no added delay")
    ax.set_xlim(-0.5, 21); ax.set_ylim(0, 1.1)
    ax.set_title("Same loss at every mesh size")
    save(fig, "fig7_scalability"); plt.close(fig)


if __name__ == "__main__":
    for f in (fig5, fig6, fig7):
        try:
            f(); print("drew", f.__name__)
        except FileNotFoundError as e:
            print(f"skipped {f.__name__}: {e.filename} missing (run the matching sweep first)")
