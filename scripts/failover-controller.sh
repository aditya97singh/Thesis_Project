#!/usr/bin/env bash
# Usage: scripts/failover-controller.sh LOGFILE
# Probes Site A the way the router does (every 2 s, 2 s timeout, 3 failures in a row),
# then promotes Site B's database and starts the app there. Every event is timestamped:
# MTTD = DETECTED - FAULT_START, failover time = SITE_B_SERVING - DETECTED.
# FENCE=1 also fences Site A's database first (off by default; out of scope in the proposal).
source "$(dirname "$0")/lib.sh"
LOG=$1; FENCE=${FENCE:-0}; fails=0
log() {
  local t; t=$(ts); echo "$t $1" >> "$LOG"
  case $1 in DETECTED|SITE_B_SERVING) grafana_note "$t" "$1" "${RUN_ID:-}" ;; esac
}
log START
while true; do
  code=$(hcurl -s -m 2 -o /dev/null -w '%{http_code}' "http://$A_HOST:$A_PORT/health")
  if [ "$code" = "200" ]; then fails=0; else fails=$((fails+1)); fi
  if [ "$fails" -ge 3 ]; then
    log DETECTED
    if [ "$FENCE" = "1" ]; then
      $A annotate cluster pg-a cnpg.io/fencedInstances='["*"]' --overwrite --request-timeout=10s \
        && log FENCED_A || log FENCE_FAILED
    fi
    $B patch cluster pg-b --type merge -p '{"spec":{"replica":{"enabled":false}}}' && log PROMOTE_REQUESTED
    # "Ready" is already true for a healthy replica, so wait for the database itself
    until [ "$($B exec pg-b-1 -c postgres -- psql -At -c 'SELECT pg_is_in_recovery()' 2>/dev/null)" = "f" ]; do
      sleep 1
    done
    log DB_B_PRIMARY
    $B scale deploy/payment --replicas=1
    until [ "$(hcurl -s -m 2 -o /dev/null -w '%{http_code}' "http://$B_HOST:$B_PORT/health")" = "200" ]; do
      sleep 1
    done
    log SITE_B_SERVING
    exit 0
  fi
  sleep 2
done
