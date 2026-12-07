#!/usr/bin/env python3
"""Statistics and charts for the results, from results/summary.csv (made by collect.py).

Usage: python3 analysis/stats.py [results/summary.csv] [--out results/analysis] [--include-dry]
Needs numpy, scipy and matplotlib (Ubuntu: sudo apt-get install -y python3-scipy python3-matplotlib).
Dry runs (rep 0) are left out unless --include-dry is given.

Writes to the output folder:
  report.md            every table and test below, ready to copy into the results chapter
  descriptive.csv      per fault x mode x metric: runs, values, median, min, max, sum
  fig1_time_outside_slo.png   H1: time outside the SLO per run, by fault and mode
  fig2_detection.png          SQ2/SQ6/H4: when each detector fired, or that it never did
  fig3_data_at_risk.png       how far Site B fell behind (replica staleness)
  fig4_client_vs_service_p95.png   H4: worst p95 seen by clients vs measured by the service

"""
import argparse
import csv
import math
from pathlib import Path

import numpy as np
from scipy import stats

import matplotlib
import matplotlib.ticker
matplotlib.use("Agg")
import matplotlib.pyplot as plt  # noqa: E402

FAULTS = ["outage", "brownout", "lossy", "partition"]
MODES = ["async", "sync"]
FAULT_LABEL = {"outage": "Total outage", "brownout": "Brownout", "lossy": "Lossy link",
               "partition": "Partition"}

# Validated palette (categorical slots 1-4, light surface) and chart ink
MODE_COLOR = {"async": "#257de0", "sync": "#f47230"}
DETECTORS = [  # (column, label, colour, marker)
    ("mttd_s", "Health check (failover)", "#257de0", "o"),
    ("alert_PaymentsSLOBreachClient_s", "SLO alert, clients' view", "#f47230", "s"),
    ("alert_PaymentsSLOBreachServer_s", "SLO alert, service's view", "#00b894", "^"),
    ("alert_ReplicationStalled_s", "Replication alert", "#6a4ce2", "D"),
]
VIEW_COLOR = {"clients": "#257de0", "service": "#f47230"}
INK, INK2, GRID, AXIS = "#191919", "#666666", "#e7e7e7", "#c2c2c2"

METRICS = [
    ("mttd_s", "MTTD, health check (s)"),
    ("failover_s", "Failover time after detection (s)"),
    ("mttr_s", "MTTR (s)"),
    ("outside_slo_s", "Time outside SLO (s)"),
    ("outside_slo_latency_s", "  of which latency (s)"),
    ("outside_slo_errors_s", "  of which errors (s)"),
    ("p95_fault_max_ms", "Worst client p95 during fault (ms)"),
    ("server_p95_fault_max_ms", "Worst service p95 during fault (ms)"),
    ("failed", "Failed HTTP attempts"),
    ("acked", "Acknowledged payments"),
    ("lost", "Lost acknowledged payments"),
    ("duplicates", "Duplicate payments"),
    ("unbalanced_accounts", "Unbalanced accounts"),
    ("stored_not_acked", "Stored but not acknowledged"),
    ("only_on_other_site", "Only on the old primary (split-brain)"),
    ("in_doubt_on_other_site", "In-doubt on the old primary"),
    ("repl_lag_max_s", "Site B staleness, max (s)"),
    ("pool_saturated_s", "Connection pool full (s)"),
    ("alert_PaymentsSLOBreachClient_s", "SLO alert, clients (s)"),
    ("alert_PaymentsSLOBreachServer_s", "SLO alert, service (s)"),
    ("alert_PrimarySiteDown_s", "PrimarySiteDown alert (s)"),
    ("alert_DBPoolSaturated_s", "DBPoolSaturated alert (s)"),
    ("alert_ReplicationStalled_s", "ReplicationStalled alert (s)"),
]
DETECTION_COLS = {"mttd_s"} | {m for m, _ in METRICS if m.startswith("alert_")}


def num(v):
    try:
        return float(v)
    except (TypeError, ValueError):
        return None


def load(path, include_dry):
    rows = []
    with open(path) as f:
        for r in csv.DictReader(f):
            rep = num(r.get("rep"))
            if rep is None or (rep < 1 and not include_dry):
                continue
            if r.get("fault") in FAULTS and r.get("mode") in MODES:
                rows.append(r)
    return rows


def cell(rows, fault, mode):
    return [r for r in rows if r["fault"] == fault and r["mode"] == mode]


def values(runs, key):
    return [v for v in (num(r.get(key)) for r in runs) if v is not None]


def fmt(v, digits=1):
    if v is None or (isinstance(v, float) and math.isnan(v)):
        return "–"
    if abs(v - round(v)) < 1e-9:
        return f"{int(round(v))}"
    return f"{v:.{digits}f}"


def fmt_p(p):
    if p is None or math.isnan(p):
        return "–"
    return "< 0.001" if p < 0.001 else f"{p:.3f}"


def p_eq(p):
    """'p = 0.012' or 'p < 0.001' for running text."""
    t = fmt_p(p)
    return "p " + t if t.startswith("<") else "p = " + t


def holm(pvals):
    """Holm-Bonferroni adjusted p-values, in the original order (None stays None)."""
    idx = [i for i, p in enumerate(pvals) if p is not None and not math.isnan(p)]
    order = sorted(idx, key=lambda i: pvals[i])
    adj = list(pvals)
    running = 0.0
    for rank, i in enumerate(order):
        running = max(running, min(1.0, (len(order) - rank) * pvals[i]))
        adj[i] = running
    return adj


def mwu(x, y):
    """Two-sided Mann-Whitney U; returns (U for x, p, rank-biserial r: +1 = x all above y)."""
    if len(x) < 2 or len(y) < 2:
        return None, None, None
    if len(set(x) | set(y)) == 1:
        return len(x) * len(y) / 2, 1.0, 0.0  # all identical: no difference
    res = stats.mannwhitneyu(x, y, alternative="two-sided")
    r = 2 * res.statistic / (len(x) * len(y)) - 1
    return res.statistic, res.pvalue, r


def kruskal(groups):
    groups = [g for g in groups if len(g) >= 2]
    if len(groups) < 2:
        return None, None
    if len({v for g in groups for v in g}) == 1:
        return 0.0, 1.0
    try:
        res = stats.kruskal(*groups)
        return res.statistic, res.pvalue
    except ValueError:
        return None, None


def mcnemar_exact(a_fired, b_fired):
    """Exact McNemar test on paired yes/no outcomes; returns (only_a, only_b, p)."""
    only_a = sum(1 for a, b in zip(a_fired, b_fired) if a and not b)
    only_b = sum(1 for a, b in zip(a_fired, b_fired) if b and not a)
    n = only_a + only_b
    if n == 0:
        return only_a, only_b, 1.0
    return only_a, only_b, stats.binomtest(min(only_a, only_b), n, 0.5).pvalue


# ----------------------------------------------------------------------------- tables
def descriptive(rows, out):
    lines = []
    with open(out / "descriptive.csv", "w", newline="") as f:
        w = csv.writer(f)
        w.writerow(["fault", "mode", "metric", "runs", "values", "median", "min", "max", "sum"])
        for fault in FAULTS:
            for mode in MODES:
                runs = cell(rows, fault, mode)
                if not runs:
                    continue
                for key, _ in METRICS:
                    v = values(runs, key)
                    w.writerow([fault, mode, key, len(runs), len(v),
                                fmt(float(np.median(v))) if v else "", fmt(min(v)) if v else "",
                                fmt(max(v)) if v else "", fmt(sum(v)) if v else ""])
    # markdown: one table per mode, metrics as rows, faults as columns
    for mode in MODES:
        present = [f for f in FAULTS if cell(rows, f, mode)]
        if not present:
            continue
        n = {f: len(cell(rows, f, mode)) for f in present}
        lines.append(f"\n### {mode.capitalize()} replication: median (min–max) per fault type\n")
        lines.append("| Metric | " + " | ".join(f"{FAULT_LABEL[f]} (n={n[f]})" for f in present) + " |")
        lines.append("|---|" + "---|" * len(present))
        for key, label in METRICS:
            cells = []
            for f in present:
                runs = cell(rows, f, mode)
                v = values(runs, key)
                if key in DETECTION_COLS:
                    if not v:
                        cells.append(f"never (0/{len(runs)})")
                        continue
                    k = f" ({len(v)}/{len(runs)})" if len(v) < len(runs) else ""
                    cells.append(f"{fmt(float(np.median(v)))} ({fmt(min(v))}–{fmt(max(v))}){k}")
                elif not v:
                    cells.append("–")
                elif min(v) == max(v):
                    cells.append(fmt(v[0]))
                else:
                    cells.append(f"{fmt(float(np.median(v)))} ({fmt(min(v))}–{fmt(max(v))})")
            lines.append(f"| {label.strip()} | " + " | ".join(cells) + " |")
    return lines


def integrity_totals(rows):
    keys = ["acked", "lost", "duplicates", "unbalanced_accounts", "stored_not_acked",
            "only_on_other_site", "in_doubt_on_other_site"]
    lines = ["\n### Integrity totals over all runs (sum)\n",
             "| Fault | Mode | Runs | " + " | ".join(k.replace("_", " ") for k in keys) + " |",
             "|---|---|---|" + "---|" * len(keys)]
    for fault in FAULTS:
        for mode in MODES:
            runs = cell(rows, fault, mode)
            if not runs:
                continue
            cells = []
            for k in keys:
                v = values(runs, k)
                cells.append(f"{fmt(sum(v))} ({len(v)}/{len(runs)} measured)" if len(v) < len(runs) and v
                             else (fmt(sum(v)) if v else "–"))
            lines.append(f"| {FAULT_LABEL[fault]} | {mode} | {len(runs)} | " + " | ".join(cells) + " |")
    lines.append("\n\"–\" or fewer measured runs: the value could not be read in that run "
                 "(e.g. the old primary is fenced in a total outage).")
    return lines


def tests_h1(rows):
    lines = ["\n## H1: partial failures vs total outage (time outside SLO)\n"]
    for mode in MODES:
        groups = {f: values(cell(rows, f, mode), "outside_slo_s") for f in FAULTS}
        groups = {f: g for f, g in groups.items() if g}
        if len(groups) < 2:
            continue
        h, p = kruskal(list(groups.values()))
        lines.append(f"**{mode.capitalize()}**: Kruskal-Wallis across {len(groups)} fault types: "
                     f"H = {fmt(h, 2)}, {p_eq(p)}\n")
        if "outage" not in groups:
            continue
        lines.append("| Partial fault | Median (s) | Outage median (s) | U | p (Holm) | rank-biserial r |")
        lines.append("|---|---|---|---|---|---|")
        partial = [f for f in ["brownout", "lossy", "partition"] if f in groups]
        res = [mwu(groups[f], groups["outage"]) for f in partial]
        adj = holm([r[1] for r in res])
        for f, (u, _, r), pa in zip(partial, res, adj):
            lines.append(f"| {FAULT_LABEL[f]} | {fmt(float(np.median(groups[f])))} | "
                         f"{fmt(float(np.median(groups['outage'])))} | {fmt(u)} | {fmt_p(pa)} | {fmt(r, 2)} |")
        lines.append("")
    return lines


def tests_mode(rows):
    lines = ["\n## SQ3: asynchronous vs synchronous replication, per fault type\n",
             "Mann-Whitney U, two-sided, Holm-corrected across fault types for each metric. "
             "r > 0: sync higher than async.\n"]
    for key, label in [("outside_slo_s", "Time outside SLO (s)"), ("failed", "Failed HTTP attempts"),
                       ("repl_lag_max_s", "Site B staleness, max (s)"),
                       ("in_doubt_on_other_site", "In-doubt payments")]:
        res, used = [], []
        for f in FAULTS:
            a, s = values(cell(rows, f, "async"), key), values(cell(rows, f, "sync"), key)
            if len(a) >= 2 and len(s) >= 2:
                res.append((f, a, s, mwu(s, a)))
                used.append(f)
        if not res:
            continue
        adj = holm([r[3][1] for r in res])
        lines.append(f"**{label}**\n")
        lines.append("| Fault | Async median | Sync median | p (Holm) | r |")
        lines.append("|---|---|---|---|---|")
        for (f, a, s, (u, p, r)), pa in zip(res, adj):
            lines.append(f"| {FAULT_LABEL[f]} | {fmt(float(np.median(a)))} | {fmt(float(np.median(s)))} | "
                         f"{fmt_p(pa)} | {fmt(r, 2)} |")
        lines.append("")
    return lines


def tests_h4(rows):
    lines = ["\n## SQ6 / H4: which detector caught each fault\n",
             "| Fault | Mode | Health check | SLO alert, clients | SLO alert, service | Replication alert |",
             "|---|---|---|---|---|---|"]
    for fault in FAULTS:
        for mode in MODES:
            runs = cell(rows, fault, mode)
            if not runs:
                continue
            cells = []
            for key, _, _, _ in DETECTORS:
                v = values(runs, key)
                cells.append(f"{len(v)}/{len(runs)}" + (f", median {fmt(float(np.median(v)))} s" if v else ""))
            lines.append(f"| {FAULT_LABEL[fault]} | {mode} | " + " | ".join(cells) + " |")
    partial = [r for r in rows if r["fault"] in ("brownout", "lossy", "partition")]
    if partial:
        hc = [num(r.get("mttd_s")) is not None for r in partial]
        cl = [num(r.get("alert_PaymentsSLOBreachClient_s")) is not None for r in partial]
        sv = [num(r.get("alert_PaymentsSLOBreachServer_s")) is not None for r in partial]
        a, b, p = mcnemar_exact(cl, hc)
        lines.append(f"\nPartial-fault runs (n = {len(partial)}): client SLO alert fired where the health "
                     f"check did not in {a} runs, the reverse in {b}; exact McNemar {p_eq(p)}.")
        a, b, p = mcnemar_exact(cl, sv)
        lines.append(f"Client SLO alert vs service SLO alert: client only {a}, service only {b}; "
                     f"exact McNemar {p_eq(p)}.")
    brown = [r for r in rows if r["fault"] == "brownout"]
    if brown:
        cl = [num(r.get("alert_PaymentsSLOBreachClient_s")) is not None for r in brown]
        sv = [num(r.get("alert_PaymentsSLOBreachServer_s")) is not None for r in brown]
        hc = [num(r.get("mttd_s")) is not None for r in brown]
        a, b, p = mcnemar_exact(cl, hc)
        lines.append(f"Brownout only (n = {len(brown)}): client alert {sum(cl)}/{len(brown)}, health check "
                     f"{sum(hc)}/{len(brown)}, service alert {sum(sv)}/{len(brown)}; client vs health check "
                     f"exact McNemar {p_eq(p)}.")
    return lines


# ----------------------------------------------------------------------------- charts
def style(ax, ylabel):
    ax.set_facecolor("white")
    for s in ("top", "right", "left"):
        ax.spines[s].set_visible(False)
    ax.spines["bottom"].set_color(AXIS)
    ax.tick_params(colors=INK2, labelsize=9, length=0)
    ax.yaxis.grid(True, color=GRID, linewidth=0.8)
    ax.set_axisbelow(True)
    ax.set_ylabel(ylabel, color=INK2, fontsize=9)


def titled(fig, title, subtitle):
    fig.text(0.01, 0.98, title, ha="left", va="top", fontsize=12, fontweight="bold", color=INK)
    fig.text(0.01, 0.925, subtitle, ha="left", va="top", fontsize=9, color=INK2)


def strip(rows, key, out, name, title, subtitle, ylabel):
    """Each run as a dot, the median as a short line, async and sync side by side."""
    present = [f for f in FAULTS if any(cell(rows, f, m) for m in MODES)]
    modes = [m for m in MODES if any(cell(rows, f, m) for f in present)]
    if not present:
        return
    fig, ax = plt.subplots(figsize=(8, 4.2), dpi=150)
    fig.subplots_adjust(top=0.80, bottom=0.12, left=0.09, right=0.98)
    width = 0.34
    for i, f in enumerate(present):
        for j, m in enumerate(modes):
            v = values(cell(rows, f, m), key)
            if not v:
                continue
            x0 = i + (j - (len(modes) - 1) / 2) * width
            offs = np.linspace(-0.09, 0.09, len(v)) if len(v) > 1 else [0]
            ax.scatter(x0 + np.array(offs), v, s=34, color=MODE_COLOR[m], edgecolor="white",
                       linewidth=1.5, zorder=3, label=m if i == 0 else None)
            med = float(np.median(v))
            ax.plot([x0 - 0.14, x0 + 0.14], [med, med], color=INK, linewidth=2, zorder=4,
                    solid_capstyle="round")
            ax.annotate(fmt(med), (x0, med), xytext=(0, 5), textcoords="offset points",
                        ha="center", va="bottom", fontsize=8, color=INK, zorder=5,
                        bbox=dict(boxstyle="round,pad=0.15", facecolor="white", edgecolor="none", alpha=0.85))
    ax.set_xticks(range(len(present)), [FAULT_LABEL[f] for f in present], color=INK)
    ax.set_xlim(-0.6, len(present) - 0.4)
    ax.set_ylim(0, ax.get_ylim()[1] * 1.08)   # room for the labels above the top medians
    style(ax, ylabel)
    ax.legend(title="Replication", frameon=False, fontsize=8, title_fontsize=8, loc="upper right",
              labelcolor=INK2)
    titled(fig, title, subtitle)
    fig.savefig(out / name, facecolor="white")
    plt.close(fig)


def detection_chart(rows, out):
    keys = [(f, m) for f in FAULTS for m in MODES if cell(rows, f, m)]
    if not keys:
        return
    all_v = [v for f, m in keys for d in DETECTORS for v in values(cell(rows, f, m), d[0])]
    xmax = max(all_v + [60]) * 1.1
    never_x = xmax * 1.12
    fig, ax = plt.subplots(figsize=(8, 0.45 * len(keys) + 1.9), dpi=150)
    fig.subplots_adjust(top=1 - 1.15 / (0.45 * len(keys) + 1.9), bottom=0.16, left=0.2, right=0.97)
    dy = np.linspace(-0.27, 0.27, len(DETECTORS))
    dx_never = np.linspace(-1.5, 1.5, len(DETECTORS)) * xmax * 0.03
    for yi, (f, m) in enumerate(keys):
        runs = cell(rows, f, m)
        for (key, label, color, marker), off, ndx in zip(DETECTORS, dy, dx_never):
            v = values(runs, key)
            y = yi + off
            if v:
                ax.scatter(v, [y] * len(v), s=12, color=color, alpha=0.45, marker=marker, zorder=2,
                           edgecolor="none")
                ax.scatter([np.median(v)], [y], s=46, color=color, marker=marker, zorder=3,
                           edgecolor="white", linewidth=1.2)
                if len(v) < len(runs):
                    ax.annotate(f"{len(v)}/{len(runs)}", (np.median(v), y), xytext=(6, -3),
                                textcoords="offset points", fontsize=7, color=INK2)
            else:
                ax.scatter([never_x + ndx], [yi], s=34, facecolor="white", edgecolor=color,
                           marker=marker, linewidth=1.3, zorder=3)
    ax.axvline(xmax * 1.04, color=AXIS, linewidth=0.8)
    ax.set_yticks(range(len(keys)), [f"{FAULT_LABEL[f]}, {m}" for f, m in keys], color=INK)
    ax.invert_yaxis()
    ax.set_xlim(0, never_x + xmax * 0.09)
    ticks = [t for t in ax.get_xticks() if t <= xmax]
    ax.set_xticks(ticks + [never_x], [fmt(t) for t in ticks] + ["never"])
    style(ax, "")
    ax.yaxis.grid(False)
    ax.xaxis.grid(True, color=GRID, linewidth=0.8)
    ax.set_xlabel("Seconds after the fault started (large marker: median; small: each run)",
                  color=INK2, fontsize=9)
    from matplotlib.lines import Line2D
    handles = [Line2D([], [], linestyle="", marker=mk, markersize=7, color=c, markeredgecolor="white",
                      label=lb) for _, lb, c, mk in DETECTORS]
    ax.legend(handles=handles, frameon=False, fontsize=8, ncol=2, loc="upper left",
              bbox_to_anchor=(0, -0.13), labelcolor=INK2)
    fig.subplots_adjust(bottom=0.26)
    titled(fig, "When each detector noticed the fault",
           "Hollow marker at \"never\": the detector didn't fire in any run of that condition")
    fig.savefig(out / "fig2_detection.png", facecolor="white")
    plt.close(fig)


def client_vs_service(rows, out):
    present = [f for f in FAULTS if any(cell(rows, f, m) for m in MODES)]
    if not present:
        return
    fig, ax = plt.subplots(figsize=(8, 4.2), dpi=150)
    fig.subplots_adjust(top=0.80, bottom=0.12, left=0.1, right=0.98)
    width = 0.34
    for i, f in enumerate(present):
        runs = [r for m in MODES for r in cell(rows, f, m)]
        for j, (view, key) in enumerate([("clients", "p95_fault_max_ms"),
                                         ("service", "server_p95_fault_max_ms")]):
            v = values(runs, key)
            if not v:
                continue
            x0 = i + (j - 0.5) * width
            offs = np.linspace(-0.1, 0.1, len(v)) if len(v) > 1 else [0]
            ax.scatter(x0 + np.array(offs), v, s=26, color=VIEW_COLOR[view], edgecolor="white",
                       linewidth=1.2, zorder=3, marker="o" if view == "clients" else "s",
                       label=("Clients (k6)" if view == "clients" else "Service (/metrics)") if i == 0 else None)
            med = float(np.median(v))
            ax.annotate(fmt(med), (x0, med), xytext=(0, 8), textcoords="offset points", ha="center",
                        fontsize=8, color=INK)
    ax.axhline(200, color=INK2, linewidth=1, linestyle=(0, (4, 3)))
    ax.annotate("SLO 200 ms", (len(present) - 0.45, 200), xytext=(0, 4), textcoords="offset points",
                ha="right", fontsize=8, color=INK2)
    ax.set_yscale("log")
    ax.yaxis.set_major_locator(matplotlib.ticker.FixedLocator([10, 30, 100, 300, 1000, 3000]))
    ax.yaxis.set_major_formatter(matplotlib.ticker.FuncFormatter(lambda v, _: f"{v:g}"))
    ax.yaxis.set_minor_locator(matplotlib.ticker.NullLocator())
    ax.set_xticks(range(len(present)), [FAULT_LABEL[f] for f in present], color=INK)
    ax.set_xlim(-0.6, len(present) - 0.4)
    style(ax, "Worst p95 during the fault (ms, log scale)")
    ax.legend(frameon=False, fontsize=8, loc="upper right", labelcolor=INK2)
    titled(fig, "Worst p95 latency: what clients saw vs what the service measured",
           "Both replication modes pooled; label = median. A total outage's 5000 ms is the k6 timeout")
    fig.savefig(out / "fig4_client_vs_service_p95.png", facecolor="white")
    plt.close(fig)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("summary", nargs="?", default="results/summary.csv")
    ap.add_argument("--out", default="results/analysis")
    ap.add_argument("--include-dry", action="store_true")
    a = ap.parse_args()
    rows = load(a.summary, a.include_dry)
    if not rows:
        raise SystemExit(f"No runs in {a.summary} (dry runs are excluded unless --include-dry)")
    out = Path(a.out)
    out.mkdir(parents=True, exist_ok=True)

    counts = {(f, m): len(cell(rows, f, m)) for f in FAULTS for m in MODES}
    dry = "Dry runs included." if a.include_dry else "Dry runs excluded."
    lines = ["# Results: statistics", "",
             f"Runs analysed: {len(rows)} ("
             + ", ".join(f"{f}/{m}: {n}" for (f, m), n in counts.items() if n) + f"). {dry}",
             "", "SLO per 10-second window: at most 1% errors and p95 at most 200 ms (analysis/collect.py).",
             "Detection columns: seconds after FAULT_START; \"never (0/n)\" = didn't fire in any run.", "",
             "## Descriptive statistics"]
    lines += descriptive(rows, out)
    lines += integrity_totals(rows)
    lines += tests_h1(rows)
    lines += tests_mode(rows)
    lines += tests_h4(rows)
    (out / "report.md").write_text("\n".join(lines) + "\n")

    sub = "Each dot is one run; line and label: median. SLO: ≤1% errors and p95 ≤200 ms per 10 s"
    strip(rows, "outside_slo_s", out, "fig1_time_outside_slo.png",
          "Time outside the SLO per run", sub, "Seconds outside the SLO")
    strip(rows, "repl_lag_max_s", out, "fig3_data_at_risk.png",
          "How far Site B fell behind during the fault",
          "Replica staleness (seconds since Site B last applied a transaction), worst value per run",
          "Seconds behind the primary")
    detection_chart(rows, out)
    client_vs_service(rows, out)
    print(f"{len(rows)} runs -> {out}/report.md, descriptive.csv and 4 figures")


if __name__ == "__main__":
    main()
