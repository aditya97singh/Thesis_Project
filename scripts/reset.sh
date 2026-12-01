#!/usr/bin/env bash
# Usage: scripts/reset.sh async|sync
# Puts both sites back to a known state before every run.
source "$(dirname "$0")/lib.sh"
set -e
MODE=$1

# Site A: no faults, database unfenced, app running
$A delete networkchaos --all --ignore-not-found
$A annotate cluster pg-a cnpg.io/fencedInstances- 2>/dev/null || true
$A scale deploy/payment --replicas=1
$A wait --for=condition=Ready cluster/pg-a --timeout=600s

# Site B: app stopped, database rebuilt as a fresh replica of Site A
$B scale deploy/payment --replicas=0
$B delete cluster pg-b --ignore-not-found --wait=true
$B delete pvc -l cnpg.io/cluster=pg-b --ignore-not-found --wait=true
kubectl --context "$CTX_B" apply -f db/monitoring-queries.yaml >/dev/null
apply_b db/pg-b.yaml
sleep 5
$B wait --for=condition=Ready cluster/pg-b --timeout=900s

# Replication mode for this run. Site B's replica connects with application_name "pg-b"
# (the name of its cluster, not of its pod), so that is the name PostgreSQL must wait for.
if [ "$MODE" = sync ]; then
  $A patch cluster pg-a --type merge -p \
    '{"spec":{"postgresql":{"synchronous":{"method":"any","number":1,"standbyNamesPost":["pg-b"]}}}}'
else
  $A patch cluster pg-a --type json -p '[{"op":"remove","path":"/spec/postgresql/synchronous"}]' 2>/dev/null || true
fi
want=async; [ "$MODE" = sync ] && want="sync|quorum"
for i in $(seq 1 60); do      # up to 5 minutes
  $A exec pg-a-1 -c postgres -- psql -At -c \
    "SELECT sync_state FROM pg_stat_replication WHERE state='streaming'" 2>/dev/null | grep -qE "^($want)$" && break
  if [ "$i" = 60 ]; then
    echo "ERROR: replication never reached '$want' mode. Check on Site A:" >&2
    echo "  SELECT application_name, sync_state FROM pg_stat_replication; SHOW synchronous_standby_names;" >&2
    # Leave Site A in async mode, so its writes don't hang while you investigate
    $A patch cluster pg-a --type json -p '[{"op":"remove","path":"/spec/postgresql/synchronous"}]' 2>/dev/null || true
    exit 1
  fi
  sleep 5
done

$A rollout status deploy/payment --timeout=300s
[ -n "${WAN_DELAY:-}" ] && apply_a chaos/baseline-wan.yaml
# Wait (up to 3 minutes each) until Site A answers and the router is back on it
wait_ok() {  # wait_ok DESCRIPTION COMMAND...
  local what=$1; shift
  for _ in $(seq 1 90); do "$@" && return 0; sleep 2; done
  echo "ERROR: $what didn't answer within 3 minutes" >&2; exit 1
}
wait_ok "Site A's payment API" hcurl -sf -m 2 -o /dev/null "http://$A_HOST:$A_PORT/health"
sleep 6   # the router needs 2 good checks to bring Site A back
wait_ok "the router" curl -sf -m 2 -o /dev/null "$ROUTER_URL/health"
echo "reset done ($MODE)"
