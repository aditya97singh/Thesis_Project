#!/usr/bin/env python3
"""Builds results/summary.csv: one row per run, the table every thesis chart comes from.

Usage: python3 analysis/collect.py [results_dir] [slo_error_rate] [slo_p95_ms]
  defaults: results, 0.01 (1% of requests failing), 200 (p95 latency in ms)
  The SLO was fixed before the measured runs: change it only with a reason you report.

A 10-second window is outside the SLO if its error rate is above slo_error_rate OR its
p95 latency is above slo_p95_ms. The latency condition is what makes brownouts visible.
Only the Python standard library is needed.

Per run:
  fault, mode, rep            from the folder name (FAULT-MODE-rREP-STAMP)
  mttd_s                      first DETECTED minus FAULT_START (empty if no failover)
  failover_s                  SITE_B_SERVING minus DETECTED
  mttr_s                      end of the last 10 s window after FAULT_START that is outside
                              the SLO, minus FAULT_START (0 if none)
  outside_slo_s               seconds in such windows after FAULT_START (either condition)
  outside_slo_errors_s        ... counting only the error-rate condition
  outside_slo_latency_s       ... counting only the latency condition
  p95_fault_max_ms            worst 10 s window p95 latency from FAULT_START to FAULT_END
  requests, failed            all HTTP attempts in the run (retries included)
  rtt_median_ms               median round trip to Site A before the run
  lost ... in_doubt_on_other_site  from reconcile.json
  alert_*_s, server_*, pool_saturated_s, repl_lag_max_s ...
                              from prom.json, when monitoring ran (analysis/prom_export.py)
"""
import csv
import json
import statistics
import sys
from collections import defaultdict
from pathlib import Path

WINDOW = 10


def events(path):
    out = {}
    if path.exists():
        for line in path.read_text().splitlines():
            parts = line.split()
            if len(parts) < 2:
                continue
            try:
                t = float(parts[0])
            except ValueError:
                continue  # kubectl output in fault.log, not an event
            out.setdefault(parts[1], t)  # first occurrence
    return out


def p95(values):
    values = sorted(values)
    return values[min(len(values) - 1, int(0.95 * len(values)))] if values else None


def one_run(run, slo, slo_p95):
    name = run.name.split("-")
    row = {"run": run.name, "fault": name[0], "mode": name[1] if len(name) > 1 else "",
           "rep": name[2].lstrip("r") if len(name) > 2 else ""}
    fault = events(run / "fault.log")
    ctrl = events(run / "events.log")
    start, end = fault.get("FAULT_START"), fault.get("FAULT_END")
    det, serving = ctrl.get("DETECTED"), ctrl.get("SITE_B_SERVING")
    row["mttd_s"] = round(det - start, 1) if det and start else ""
    row["failover_s"] = round(serving - det, 1) if serving and det else ""

    fails, total, durations = defaultdict(int), defaultdict(int), defaultdict(list)
    requests = failed = 0
    k6 = run / "k6.csv"
    if k6.exists() and start:
        with k6.open() as f:
            for r in csv.DictReader(f):
                t = float(r["timestamp"])
                w = int((t - start) // WINDOW)
                if r["metric_name"] == "http_req_failed":
                    v = float(r["metric_value"])
                    requests += 1
                    failed += v > 0
                    total[w] += 1
                    fails[w] += v > 0
                elif r["metric_name"] == "http_req_duration":
                    durations[w].append(float(r["metric_value"]))
    err_bad = {w for w in total if w >= 0 and fails[w] / total[w] > slo}
    lat_bad = {w for w in durations if w >= 0 and durations[w] and p95(durations[w]) > slo_p95}
    bad = err_bad | lat_bad
    row["mttr_s"] = (max(bad) + 1) * WINDOW if bad else 0
    row["outside_slo_s"] = len(bad) * WINDOW
    row["outside_slo_errors_s"] = len(err_bad) * WINDOW
    row["outside_slo_latency_s"] = len(lat_bad) * WINDOW
    last_fault_w = int((end - start) // WINDOW) if end and start else -1
    p95s = [p95(durations[w]) for w in durations if 0 <= w <= last_fault_w and durations[w]]
    row["p95_fault_max_ms"] = round(max(p95s)) if p95s else ""
    row["requests"], row["failed"] = requests, failed

    rtt = run / "rtt.txt"
    vals = [float(x) for x in rtt.read_text().split()] if rtt.exists() else []
    row["rtt_median_ms"] = round(statistics.median(vals) * 1000, 1) if vals else ""

    rec = run / "reconcile.json"
    data = json.loads(rec.read_text()) if rec.exists() else {}
    for k in ("acked", "lost", "duplicates", "unbalanced_accounts", "stored_not_acked",
              "only_on_other_site", "in_doubt_on_other_site"):
        row[k] = "" if data.get(k) is None else data[k]

    prom = run / "prom.json"
    if prom.exists():
        for k, v in json.loads(prom.read_text()).items():
            if k != "run":
                row[k] = "" if v is None else v
    return row


def main():
    results = Path(sys.argv[1] if len(sys.argv) > 1 else "results")
    slo = float(sys.argv[2]) if len(sys.argv) > 2 else 0.01
    slo_p95 = float(sys.argv[3]) if len(sys.argv) > 3 else 200
    rows = [one_run(r, slo, slo_p95) for r in sorted(results.iterdir())
            if r.is_dir() and (r / "fault.log").exists()]
    if not rows:
        sys.exit(f"No run folders in {results}")
    fields = []  # runs with monitoring have more columns: use them all, in order
    for r in rows:
        fields += [k for k in r if k not in fields]
    out = results / "summary.csv"
    with out.open("w", newline="") as f:
        w = csv.DictWriter(f, fieldnames=fields, restval="")
        w.writeheader()
        w.writerows(rows)
    print(f"{len(rows)} runs -> {out}  (SLO: errors <= {slo:.0%}, p95 <= {slo_p95:.0f} ms, per 10 s)")


if __name__ == "__main__":
    main()
