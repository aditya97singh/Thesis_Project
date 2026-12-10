# Results: statistics

Runs analysed: 40 (outage/async: 5, outage/sync: 5, brownout/async: 5, brownout/sync: 5, lossy/async: 5, lossy/sync: 5, partition/async: 5, partition/sync: 5). Dry runs excluded.

SLO per 10-second window: at most 1% errors and p95 at most 200 ms (analysis/collect.py).
Detection columns: seconds after FAULT_START; "never (0/n)" = didn't fire in any run.

## Descriptive statistics

### Async replication: median (min–max) per fault type

| Metric | Total outage (n=5) | Brownout (n=5) | Lossy link (n=5) | Partition (n=5) |
|---|---|---|---|---|
| MTTD, health check (s) | 12.8 (12.7–12.8) | never (0/5) | never (0/5) | never (0/5) |
| Failover time after detection (s) | 11.4 (10.6–12.1) | – | – | – |
| MTTR (s) | 30 | 190 (180–190) | 0 | 0 |
| Time outside SLO (s) | 30 | 190 (180–190) | 0 | 0 |
| of which latency (s) | 20 | 190 (180–190) | 0 | 0 |
| of which errors (s) | 30 | 0 | 0 | 0 |
| Worst client p95 during fault (ms) | 5001 | 634 (325–635) | 25 (23–44) | 23 (23–25) |
| Worst service p95 during fault (ms) | 10 | 10 (10–22) | 10 (10–25) | 10 |
| Failed HTTP attempts | 636 (615–654) | 0 | 0 | 0 |
| Acknowledged payments | 5757 (5752–5764) | 6001 | 6001 | 6000 (6000–6001) |
| Lost acknowledged payments | 0 | 0 | 0 | 0 |
| Duplicate payments | 0 | 0 | 0 | 0 |
| Unbalanced accounts | 0 | 0 | 0 | 0 |
| Stored but not acknowledged | 0 (0–1) | 0 | 0 | 0 |
| Only on the old primary (split-brain) | – | – | – | – |
| In-doubt on the old primary | – | – | – | – |
| Site B staleness, max (s) | 0.1 (0–15.1) | 0.1 | 5.5 (0.9–37.3) | 188.8 (186.4–191.4) |
| Connection pool full (s) | 0 | 0 | 0 | 0 |
| SLO alert, clients (s) | 47 (47–51) | 40 (38–41) | never (0/5) | never (0/5) |
| SLO alert, service (s) | never (0/5) | never (0/5) | never (0/5) | never (0/5) |
| PrimarySiteDown alert (s) | 22 (20–22) | never (0/5) | never (0/5) | never (0/5) |
| DBPoolSaturated alert (s) | never (0/5) | never (0/5) | never (0/5) | never (0/5) |
| ReplicationStalled alert (s) | 52 (40–52) | never (0/5) | never (0/5) | 49 (48–52) |

### Sync replication: median (min–max) per fault type

| Metric | Total outage (n=5) | Brownout (n=5) | Lossy link (n=5) | Partition (n=5) |
|---|---|---|---|---|
| MTTD, health check (s) | 12.8 (12.8–12.9) | never (0/5) | 135.7 (49.5–145.8) | 14.8 (14.8–15) |
| Failover time after detection (s) | 10.8 (10.5–13.4) | – | 12.4 (10.6–12.9) | 11.3 (10.4–13.3) |
| MTTR (s) | 30 | 190 (180–190) | 160 (70–200) | 30 (30–40) |
| Time outside SLO (s) | 30 | 190 (180–190) | 160 (70–170) | 30 (30–40) |
| of which latency (s) | 20 | 190 (180–190) | 160 (60–170) | 20 (20–40) |
| of which errors (s) | 30 | 0 | 40 (30–60) | 30 (30–40) |
| Worst client p95 during fault (ms) | 5001 (5001–5002) | 436 (353–538) | 5001 | 5001 |
| Worst service p95 during fault (ms) | 49 | 49 | 8683 (4950–9023) | 6875 (6125–9216) |
| Failed HTTP attempts | 639 (606–678) | 0 | 478 (414–672) | 651 (612–717) |
| Acknowledged payments | 5762 (5747–5772) | 6001 (6000–6001) | 5867 (5749–5891) | 5747 (5728–5791) |
| Lost acknowledged payments | 0 | 0 | 0 | 0 |
| Duplicate payments | 0 | 0 | 0 | 0 |
| Unbalanced accounts | 0 | 0 | 0 | 0 |
| Stored but not acknowledged | 0 (0–1) | 0 | 6 (0–24) | 0 |
| Only on the old primary (split-brain) | – | – | 0 | 0 |
| In-doubt on the old primary | – | – | 20 | 20 |
| Site B staleness, max (s) | 13.3 (2.3–14.8) | 0.1 | 1.1 (0.2–15.4) | 14.9 (0.1–15) |
| Connection pool full (s) | 0 | 0 | 45 (5–440) | 480 (25–480) |
| SLO alert, clients (s) | 49 (48–50) | 37 (36–42) | 45 (37–53) | 50 (48–50) |
| SLO alert, service (s) | never (0/5) | never (0/5) | 52 (37–55) | 40 (39–43) (4/5) |
| PrimarySiteDown alert (s) | 19 (19–23) | never (0/5) | 175 (162–203) (3/5) | 43 (43–43) (1/5) |
| DBPoolSaturated alert (s) | never (0/5) | never (0/5) | 78 (52–163) (3/5) | 15 (15–19) |
| ReplicationStalled alert (s) | 49 (40–53) | never (0/5) | 177 (87–190) | 50 (49–53) |

### Integrity totals over all runs (sum)

| Fault | Mode | Runs | acked | lost | duplicates | unbalanced accounts | stored not acked | only on other site | in doubt on other site |
|---|---|---|---|---|---|---|---|---|---|
| Total outage | async | 5 | 28792 | 0 | 0 | 0 | 1 | – | – |
| Total outage | sync | 5 | 28813 | 0 | 0 | 0 | 2 | – | – |
| Brownout | async | 5 | 30005 | 0 | 0 | 0 | 0 | – | – |
| Brownout | sync | 5 | 30004 | 0 | 0 | 0 | 0 | – | – |
| Lossy link | async | 5 | 30005 | 0 | 0 | 0 | 0 | – | – |
| Lossy link | sync | 5 | 29131 | 0 | 0 | 0 | 40 | 0 | 100 |
| Partition | async | 5 | 30002 | 0 | 0 | 0 | 0 | – | – |
| Partition | sync | 5 | 28756 | 0 | 0 | 0 | 0 | 0 | 100 |

"–" or fewer measured runs: the value could not be read in that run (e.g. the old primary is fenced in a total outage).

## H1: partial failures vs total outage (time outside SLO)

**Async**: Kruskal-Wallis across 4 fault types: H = 18.83, p < 0.001

| Partial fault | Median (s) | Outage median (s) | U | p (Holm) | rank-biserial r |
|---|---|---|---|---|---|
| Brownout | 190 | 30 | 25 | 0.012 | 1 |
| Lossy link | 0 | 30 | 0 | 0.012 | -1 |
| Partition | 0 | 30 | 0 | 0.012 | -1 |

**Sync**: Kruskal-Wallis across 4 fault types: H = 17.91, p < 0.001

| Partial fault | Median (s) | Outage median (s) | U | p (Holm) | rank-biserial r |
|---|---|---|---|---|---|
| Brownout | 190 | 30 | 25 | 0.017 | 1 |
| Lossy link | 160 | 30 | 25 | 0.017 | 1 |
| Partition | 30 | 30 | 15 | 0.424 | 0.20 |


## SQ3: asynchronous vs synchronous replication, per fault type

Mann-Whitney U, two-sided, Holm-corrected across fault types for each metric. r > 0: sync higher than async.

**Time outside SLO (s)**

| Fault | Async median | Sync median | p (Holm) | r |
|---|---|---|---|---|
| Total outage | 30 | 30 | 1.000 | 0 |
| Brownout | 190 | 190 | 1.000 | 0 |
| Lossy link | 0 | 160 | 0.022 | 1 |
| Partition | 0 | 30 | 0.022 | 1 |

**Failed HTTP attempts**

| Fault | Async median | Sync median | p (Holm) | r |
|---|---|---|---|---|
| Total outage | 636 | 639 | 1.000 | 0.04 |
| Brownout | 0 | 0 | 1.000 | 0 |
| Lossy link | 0 | 478 | 0.030 | 1 |
| Partition | 0 | 651 | 0.030 | 1 |

**Site B staleness, max (s)**

| Fault | Async median | Sync median | p (Holm) | r |
|---|---|---|---|---|
| Total outage | 0.1 | 13.3 | 0.424 | 0.60 |
| Brownout | 0.1 | 0.1 | 1.000 | 0 |
| Lossy link | 5.5 | 1.1 | 0.444 | -0.52 |
| Partition | 188.8 | 14.9 | 0.048 | -1 |


## SQ6 / H4: which detector caught each fault

| Fault | Mode | Health check | SLO alert, clients | SLO alert, service | Replication alert |
|---|---|---|---|---|---|
| Total outage | async | 5/5, median 12.8 s | 5/5, median 47 s | 0/5 | 5/5, median 52 s |
| Total outage | sync | 5/5, median 12.8 s | 5/5, median 49 s | 0/5 | 5/5, median 49 s |
| Brownout | async | 0/5 | 5/5, median 40 s | 0/5 | 0/5 |
| Brownout | sync | 0/5 | 5/5, median 37 s | 0/5 | 0/5 |
| Lossy link | async | 0/5 | 0/5 | 0/5 | 0/5 |
| Lossy link | sync | 5/5, median 135.7 s | 5/5, median 45 s | 5/5, median 52 s | 5/5, median 177 s |
| Partition | async | 0/5 | 0/5 | 0/5 | 5/5, median 49 s |
| Partition | sync | 5/5, median 14.8 s | 5/5, median 50 s | 4/5, median 40 s | 5/5, median 50 s |

Partial-fault runs (n = 30): client SLO alert fired where the health check did not in 10 runs, the reverse in 0; exact McNemar p = 0.002.
Client SLO alert vs service SLO alert: client only 11, service only 0; exact McNemar p < 0.001.
Brownout only (n = 10): client alert 10/10, health check 0/10, service alert 0/10; client vs health check exact McNemar p = 0.002.
