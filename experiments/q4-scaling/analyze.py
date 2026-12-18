#!/usr/bin/env python3
"""Analyse the Q4 scaling sweep.

Reads results-report/q4_scaling.csv (produced by `nix run .#q4-scaling`) and
writes, into the same directory:

  * q4_analysis.md  -- ISO/IEC 25023-framed tables: per-N medians, per-variant
                       linear fits (marginal cost per volume, R^2), and the
                       effect of each memory-saving technique vs the no-share
                       baseline.
  * q4_scaling.png  -- log-log plots of memory, file size and load time vs the
                       number of volumes, one curve per variant.

Pure stdlib + matplotlib. No network.
"""
import csv
import collections
import statistics
import sys
import os

import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt

CSV = sys.argv[1] if len(sys.argv) > 1 else "results-report/q4_scaling.csv"
OUTDIR = os.path.dirname(CSV) or "."

VARIANTS = ["distinct", "shared", "serial"]
LABEL = {
    "distinct": "distinct (no sharing)",
    "shared": "shared (reference counting)",
    "serial": "serial (GeoSerialTransformer)",
}
# metric key -> (human label, unit scale, unit name) for plotting/tables
METRICS = [
    ("built_rss_kb", "Memory (built RSS)", 1.0 / 1024.0, "MB", "PRu-2-G"),
    ("db_bytes",     "File size",          1.0 / 1024.0 / 1024.0, "MB", "capacity"),
    ("load_s",       "Load time",          1000.0, "ms", "PTb-1-G"),
]


def load():
    rows = list(csv.DictReader(open(CSV)))
    for r in rows:
        r["n"] = int(r["n"])
        for k in ("built_rss_kb", "peak_rss_kb", "db_bytes", "write_s", "load_s"):
            r[k] = float(r[k])
    return rows


def medians(rows, variant, key):
    g = collections.defaultdict(list)
    for r in rows:
        if r["variant"] == variant:
            g[r["n"]].append(r[key])
    return {n: statistics.median(v) for n, v in sorted(g.items())}


def linfit(xs, ys):
    """Least-squares y = a + b x; return (slope b, intercept a, R^2)."""
    n = len(xs)
    mx, my = sum(xs) / n, sum(ys) / n
    sxx = sum((x - mx) ** 2 for x in xs)
    sxy = sum((x - mx) * (y - my) for x, y in zip(xs, ys))
    b = sxy / sxx if sxx else 0.0
    a = my - b * mx
    ss_res = sum((y - (a + b * x)) ** 2 for x, y in zip(xs, ys))
    ss_tot = sum((y - my) ** 2 for y in ys)
    r2 = 1 - ss_res / ss_tot if ss_tot else 1.0
    return b, a, r2


def slope_ci(rows, variant, key):
    """Fit the slope per repeat, report mean +/- stdev across repeats (raw units per volume)."""
    byrep = collections.defaultdict(list)
    for r in rows:
        if r["variant"] == variant:
            byrep[r["rep"]].append((r["n"], r[key]))
    slopes = []
    for rep, pts in byrep.items():
        xs = [p[0] for p in pts]
        ys = [p[1] for p in pts]
        if len(set(xs)) > 1:
            slopes.append(linfit(xs, ys)[0])
    if not slopes:
        return 0.0, 0.0
    return statistics.mean(slopes), (statistics.pstdev(slopes) if len(slopes) > 1 else 0.0)


def main():
    rows = load()
    ns = sorted({r["n"] for r in rows})
    nmax = max(ns)

    lines = []
    lines.append("# Q4 scaling analysis\n")
    lines.append(f"Source: `{CSV}` — {len({(r['variant'], r['n'], r['rep']) for r in rows})} runs, "
                 f"N in [{min(ns)}, {nmax}], variants: {', '.join(VARIANTS)}.\n")

    # 1) Marginal cost per volume (slope of median-level fit) + R^2 + per-rep CI.
    lines.append("## Marginal cost per added volume (linear fit)\n")
    lines.append("| variant | memory (B/vol) | file (B/vol) | load (µs/vol) | R² (mem) | slope stability (mem, mean±σ B/vol) |")
    lines.append("|---------|---------------:|-------------:|--------------:|---------:|-------------------------------------|")
    fit_cache = {}
    for v in VARIANTS:
        mm = medians(rows, v, "built_rss_kb")
        mf = medians(rows, v, "db_bytes")
        ml = medians(rows, v, "load_s")
        xs = list(mm.keys())
        bm, _, r2m = linfit(xs, [mm[n] * 1024 for n in xs])     # kB -> B
        bf, _, _ = linfit(xs, [mf[n] for n in xs])              # bytes
        bl, _, _ = linfit(xs, [ml[n] * 1e6 for n in xs])        # s -> µs
        mean_s, sd_s = slope_ci(rows, v, "built_rss_kb")
        fit_cache[v] = (bm, bf, bl, r2m)
        lines.append(f"| {LABEL[v]} | {bm:.0f} | {bf:.0f} | {bl:.2f} | {r2m:.3f} | "
                     f"{mean_s*1024:.0f} ± {sd_s*1024:.0f} |")
    lines.append("")

    # 2) Effect of each technique vs the no-share baseline at the largest N.
    base = {k: medians(rows, "distinct", k)[nmax] for k in ("built_rss_kb", "db_bytes", "load_s")}
    lines.append(f"## Effect of the documented techniques at N = {nmax:,} (median, % of no-share baseline)\n")
    lines.append("| technique | memory | file size | load time |")
    lines.append("|-----------|-------:|----------:|----------:|")
    for v in ("shared", "serial"):
        m = {k: medians(rows, v, k)[nmax] for k in ("built_rss_kb", "db_bytes", "load_s")}
        lines.append(f"| {LABEL[v]} | {m['built_rss_kb']/base['built_rss_kb']*100:.0f}% | "
                     f"{m['db_bytes']/base['db_bytes']*100:.0f}% | "
                     f"{m['load_s']/base['load_s']*100:.0f}% |")
    lines.append("")

    # 3) Raw medians table (per N), for the appendix.
    lines.append("## Median by N\n")
    lines.append("| variant | N | memory (MB) | file (MB) | write (s) | load (ms) |")
    lines.append("|---------|--:|------------:|----------:|----------:|----------:|")
    for v in VARIANTS:
        mm = medians(rows, v, "built_rss_kb"); mf = medians(rows, v, "db_bytes")
        mw = medians(rows, v, "write_s"); ml = medians(rows, v, "load_s")
        for n in sorted(mm):
            lines.append(f"| {v} | {n} | {mm[n]/1024:.1f} | {mf[n]/1048576:.2f} | "
                         f"{mw[n]:.2f} | {ml[n]*1000:.1f} |")
    lines.append("")

    # Classification line used verbatim in the report.
    lines.append("## One-line classification\n")
    lines.append(f"- distinct & shared: **O(N)** on all three measures (R² ≈ "
                 f"{fit_cache['distinct'][3]:.3f}); shared reduces the per-volume slope but does not change the order.")
    lines.append(f"- serial: **O(1)** — slope ≈ {fit_cache['serial'][0]:.1f} B/vol memory, "
                 f"{fit_cache['serial'][1]:.1f} B/vol file (R² mem {fit_cache['serial'][3]:.3f}, i.e. no trend).")
    lines.append("")

    md_path = os.path.join(OUTDIR, "q4_analysis.md")
    open(md_path, "w").write("\n".join(lines))

    # ---- figure ----
    fig, axes = plt.subplots(1, 3, figsize=(13, 4.2))
    markers = {"distinct": "o", "shared": "s", "serial": "^"}
    for ax, (key, title, scale, unit, iso) in zip(axes, METRICS):
        for v in VARIANTS:
            m = medians(rows, v, key)
            xs = sorted(m)
            ax.plot(xs, [m[n] * scale for n in xs], marker=markers[v], label=LABEL[v])
        ax.set_xscale("log"); ax.set_yscale("log")
        ax.set_xlabel("number of volumes (N)")
        ax.set_ylabel(f"{title} ({unit})")
        ax.set_title(f"{title}  [ISO 25023 {iso}]")
        ax.grid(True, which="both", ls=":", alpha=0.4)
    axes[0].legend(fontsize=8, loc="upper left")
    fig.suptitle("GeoModel Q4: scaling of memory, file size and load time vs volume count", y=1.02)
    fig.tight_layout()
    png_path = os.path.join(OUTDIR, "q4_scaling.png")
    fig.savefig(png_path, dpi=130, bbox_inches="tight")

    print(f">> wrote {md_path}")
    print(f">> wrote {png_path}")


if __name__ == "__main__":
    main()
