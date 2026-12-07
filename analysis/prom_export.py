#!/usr/bin/env python3
"""Saves the monitoring view of one run as results/<run>/prom.json (run.sh calls this).

Usage: python3 analysis/prom_export.py results/<run_id> [prometheus_url]
Only the Python standard library is needed. Prometheus must still hold the run's data.

What it records (all times in seconds from FAULT_START; null = never happened):
  alert_<name>_s       when each Prometheus alert first started firing during the run.
                       An alert already firing at FAULT_START counts as "pre-existing"
                       and is recorded as null. This answers SQ6: would an SLO alert have
                       caught the fault, and how quickly compared with the health check?
  server_p95_fault_max_ms      worst service-side p95 (30 s window) during the fault
  server_error_ratio_fault_max worst service-side error ratio during the fault
  client_p95_fault_max_ms_prom worst client-side p95 from k6's pushed metrics (cross-check
                               of collect.py's figure, computed over 30 s windows)
  pool_saturated_s             seconds with every database connection in use (any site)
  repl_lag_max_s               worst replica staleness on Site B: seconds since it last applied
                               a transaction (grows when the link is cut, unlike CNPG's lag)
  syncrep_waiting_max          most commits waiting for synchronous replication (in-doubt)
"""
import json
import sys
import urllib.parse
import urllib.request
from pathlib import Path

ALERTS = ["PaymentsSLOBreachClient", "PaymentsSLOBreachServer", "PrimarySiteDown",
          "DBPoolSaturated", "ReplicationStalled"]
STEP = 5  # Prometheus evaluates rules every 5 s


def events(path):
    out = {}
    if path.exists():
        for line in path.read_text().splitlines():
            parts = line.split()
            if len(parts) >= 2:
                try:
                    out.setdefault(parts[1], float(parts[0]))
                except ValueError:
                    pass
    return out


def query_range(base, expr, start, end, step=STEP):
    qs = urllib.parse.urlencode({"query": expr, "start": f"{start:.3f}", "end": f"{end:.3f}",
                                 "step": str(step)})
    with urllib.request.urlopen(f"{base}/api/v1/query_range?{qs}", timeout=30) as r:
        data = json.load(r)
    if data.get("status") != "success":
        raise RuntimeError(f"query failed: {expr}: {data}")
    # [(t, value), ...] across all returned series
    points = []
    for series in data["data"]["result"]:
        for t, v in series["values"]:
            try:
                points.append((float(t), float(v)))
            except ValueError:
                pass  # NaN or Inf
    return sorted(points)

'''
Alerts function
'''
def first_firing(base, alert, fault_start, end):
    expr = f'max(ALERTS{{alertname="{alert}",alertstate="firing"}})'
    pts = query_range(base, expr, fault_start - 10, end, step=1)
    if any(t <= fault_start for t, _ in pts):
        return None  # already firing before the fault: not caused by it
    return round(pts[0][0] - fault_start, 1) if pts else None


def worst(base, expr, start, end):
    pts = [v for _, v in query_range(base, expr, start, end) if v == v]  # drop NaN
    return max(pts) if pts else None


def main():
    run = Path(sys.argv[1])
    base = sys.argv[2] if len(sys.argv) > 2 else "http://127.0.0.1:9090"
    fault = events(run / "fault.log")
    start, end = fault.get("FAULT_START"), fault.get("FAULT_END")
    if not start or not end:
        sys.exit(f"{run}: no FAULT_START/FAULT_END in fault.log")
    run_end = end + 300  # 5 minutes of recovery

    out = {"run": run.name}
    for a in ALERTS:
        out[f"alert_{a}_s"] = first_firing(base, a, start, run_end)

    def ms(v):
        return None if v is None else round(v * 1000)

    out["server_p95_fault_max_ms"] = ms(worst(base, "bank:server_p95_seconds:30s", start, end))
    v = worst(base, "bank:server_error_ratio:rate30s", start, end)
    out["server_error_ratio_fault_max"] = None if v is None else round(v, 4)
    out["client_p95_fault_max_ms_prom"] = ms(worst(base, "bank:client_p95_seconds:30s", start, end))
    sat = query_range(base, "max(bank:pool_saturation) >= 1", start - 120, run_end)
    out["pool_saturated_s"] = len(sat) * STEP
    v = worst(base, "bank:replication_lag_seconds", start, run_end)
    out["repl_lag_max_s"] = None if v is None else round(v, 1)
    v = worst(base, "max(cnpg_bank_syncrep_waiting)", start, run_end)
    out["syncrep_waiting_max"] = None if v is None else int(v)

    (run / "prom.json").write_text(json.dumps(out, indent=2))
    print(json.dumps(out, indent=2))


if __name__ == "__main__":
    main()
