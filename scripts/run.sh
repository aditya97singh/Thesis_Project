#!/usr/bin/env bash
# Usage: scripts/run.sh FAULT MODE REP
#   FAULT: outage | brownout | lossy | partition     MODE: async | sync     REP: number
# One experiment: reset, 2 min steady load, 3 min fault, 5 min recovery, then the checks.
source "$(dirname "$0")/lib.sh"
FAULT=$1; MODE=$2; REP=$3
RUN_ID="${FAULT}-${MODE}-r${REP}-$(date +%m%d%H%M%S)"; OUT=results/$RUN_ID; mkdir -p "$OUT"
mark() { local t; t=$(ts); echo "$t $1" >> "$OUT/fault.log"; grafana_note "$t" "$1" "$RUN_ID"; }

# Ctrl-C (or a kill) stops the background k6 and controller and removes any active fault
K6=""; CTRL=""
cleanup() {
  echo "Stopping run $RUN_ID: k6, controller and faults" >&2
  [ -n "$K6" ] && kill "$K6" 2>/dev/null
  [ -n "$CTRL" ] && kill "$CTRL" 2>/dev/null
  $A delete networkchaos brownout lossy-link partition outage --ignore-not-found >/dev/null 2>&1
  echo "Run stopped. Delete $OUT if you don't want it; the next run's reset restores both sites." >&2
  exit 130
}
trap cleanup INT TERM

scripts/reset.sh "$MODE" > "$OUT/reset.log" 2>&1 || { echo "reset failed, see $OUT/reset.log"; tail -3 "$OUT/reset.log"; exit 1; }

# Record the environment and the round-trip time to Site A (cloud latency varies)
{ echo "SITE_ENV=$SITE_ENV"; grep -vi password "$ENV_FILE"; } > "$OUT/env.txt"
for _ in 1 2 3 4 5 6 7 8 9 10; do
  hcurl -s -o /dev/null -w '%{time_total}\n' "http://$A_HOST:$A_PORT/health"
done > "$OUT/rtt.txt"

# If Prometheus runs (scripts/60-monitoring.sh), k6 also pushes its metrics there,
# tagged with the run id, with latency as a native histogram (for windowed p95)
K6_PROM=""
if prom_up; then
  K6_PROM="--out experimental-prometheus-rw --tag testid=$RUN_ID"
  export K6_PROMETHEUS_RW_SERVER_URL="$PROM_LOCAL/api/v1/write"
  export K6_PROMETHEUS_RW_TREND_AS_NATIVE_HISTOGRAM=true K6_PROMETHEUS_RW_PUSH_INTERVAL=5s
fi

RUN_ID=$RUN_ID scripts/failover-controller.sh "$OUT/events.log" & CTRL=$!
# shellcheck disable=SC2086
k6 run --quiet --out "csv=$OUT/k6.csv" $K6_PROM --console-output "$OUT/console.log" \
  -e BASE="$ROUTER_URL" -e RUN_ID="$RUN_ID" -e DURATION=10m \
  load/payments.js > "$OUT/k6-summary.txt" 2>&1 & K6=$!

sleep 120; mark "FAULT_START $FAULT"
case $FAULT in
  outage)
    [ -n "${WAN_DELAY:-}" ] && $A delete networkchaos baseline-wan --ignore-not-found
    apply_a chaos/outage-isolate.yaml
    $A annotate cluster pg-a cnpg.io/fencedInstances='["*"]' --overwrite
    $A scale deploy/payment --replicas=0 ;;
  brownout)
    apply_a chaos/brownout.yaml ;;
  lossy)
    [ -n "${WAN_DELAY:-}" ] && $A delete networkchaos baseline-wan --ignore-not-found
    if [ -n "${LOSSY_DELAY:-}" ]; then apply_a chaos/lossy-link.yaml; else apply_a chaos/lossy-link-loss-only.yaml; fi ;;
  partition)
    apply_a chaos/partition.yaml ;;
  *) echo "unknown fault $FAULT"; kill $K6 $CTRL; exit 1 ;;
esac >> "$OUT/fault.log" 2>&1
sleep 180
# An outage stays in place: Site B should be serving by now
[ "$FAULT" != outage ] && $A delete networkchaos brownout lossy-link partition --ignore-not-found >> "$OUT/fault.log" 2>&1
mark "FAULT_END $FAULT"

wait $K6; K6=""
kill $CTRL 2>/dev/null; wait $CTRL 2>/dev/null; CTRL=""   # wait hides bash's "Terminated" message
trap - INT TERM
if grep -q SITE_B_SERVING "$OUT/events.log"; then
  OTHER_CONTEXT=$CTX_A OTHER_POD=pg-a-1 checks/reconcile.sh "$RUN_ID" "$CTX_B" pg-b-1
else
  checks/reconcile.sh "$RUN_ID" "$CTX_A" pg-a-1
fi
# The monitoring view of this run (alert times, server-side SLIs, lag, pool): prom.json
if prom_up; then
  sleep 15   # last scrapes and rule evaluations
  python3 analysis/prom_export.py "$OUT" > "$OUT/prom_export.log" 2>&1 || echo "prom_export failed: see $OUT/prom_export.log"
fi
