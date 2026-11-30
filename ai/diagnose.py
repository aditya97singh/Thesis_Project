#!/usr/bin/env python3
"""Optional (SQ5): asks a Bedrock model to diagnose one run from its telemetry alone.

Usage: python3 ai/diagnose.py results/<run_id> MODEL_ID [REGION]
Needs boto3 (pip install boto3) and AWS credentials with Bedrock model access.
The fault name and reconcile.json are hidden from the model; both are saved next to its
answer in bedrock.json for scoring.
"""
import csv
import json
import pathlib
import sys
from collections import defaultdict

import boto3

run, model_id = pathlib.Path(sys.argv[1]), sys.argv[2]
region = sys.argv[3] if len(sys.argv) > 3 else "eu-west-1"

dur, fail = defaultdict(list), defaultdict(list)
t0 = None
with (run / "k6.csv").open() as f:
    for r in csv.DictReader(f):
        t = float(r["timestamp"])
        t0 = t if t0 is None else min(t0, t)
        if r["metric_name"] == "http_req_duration":
            dur[t].append(float(r["metric_value"]))
        elif r["metric_name"] == "http_req_failed":
            fail[t].append(float(r["metric_value"]))

windows = defaultdict(lambda: ([], []))
for t, v in dur.items():
    windows[int((t - t0) // 10)][0].extend(v)
for t, v in fail.items():
    windows[int((t - t0) // 10)][1].extend(v)
lines = ["window_s p95_ms error_rate"]
for w in sorted(windows):
    d, e = windows[w]
    p95 = sorted(d)[min(len(d) - 1, int(0.95 * len(d)))] if d else 0
    lines.append(f"{w * 10} {p95:.0f} {sum(e) / len(e) if e else 0:.3f}")
events = (run / "events.log").read_text() if (run / "events.log").exists() else "(none)"

prompt = f"""You are an SRE. A payment system runs active-passive on two cloud regions.
Telemetry per 10-second window (seconds since start, p95 latency, error rate):
{chr(10).join(lines)}
Failover controller events (unix time):
{events}
Which fault most likely occurred: total outage, brownout, lossy replication link, or replication partition?
Which of these were likely violated: duplicate payments, lost acknowledged payments, unbalanced accounts?
Answer as JSON with keys fault, violations (list), reason."""

br = boto3.client("bedrock-runtime", region_name=region)
resp = br.converse(modelId=model_id,
                   messages=[{"role": "user", "content": [{"text": prompt}]}],
                   inferenceConfig={"temperature": 0, "maxTokens": 400})
answer = resp["output"]["message"]["content"][0]["text"]
truth = {"fault": run.name.split("-")[0], **json.loads((run / "reconcile.json").read_text())}
(run / "bedrock.json").write_text(json.dumps({"model": model_id, "answer": answer, "truth": truth}, indent=2))
print(answer)
