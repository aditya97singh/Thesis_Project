#!/usr/bin/env bash
# Shared settings and helpers. Every script sources this file.
# SITE_ENV picks the environment: local (kind + k3d, default) or cloud (GKE + EKS).
# Works with macOS's bash 3.2 and BSD tools as well as Linux.
# For an interactive shell with these settings, run scripts/shell.sh (don't source this
# file from zsh, macOS's default shell).
if [ -z "${BASH_VERSION:-}" ]; then
  echo "lib.sh needs bash. For an interactive shell, run scripts/shell.sh instead." >&2
  return 1 2>/dev/null || exit 1
fi
# Strict mode only for scripts: in an interactive shell it would close the terminal on a typo
case $- in *i*) ;; *) set -u ;; esac
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
SITE_ENV=${SITE_ENV:-local}
ENV_FILE="env/$SITE_ENV.env"
if [ ! -f "$ENV_FILE" ]; then
  echo "Missing $ENV_FILE: copy env/$SITE_ENV.env.example to $ENV_FILE first" >&2
  return 1 2>/dev/null || exit 1
fi
# shellcheck disable=SC1090
source "$ENV_FILE"
NS=bank
A="kubectl --context $CTX_A -n $NS"
B="kubectl --context $CTX_B -n $NS"

# Unix time with milliseconds (GNU date's %N doesn't exist on macOS)
ts() { perl -MTime::HiRes=time -e 'printf "%.3f\n", time'; }

# Save KEY=VALUE in the env file (replacing an older value) and in this shell
setenv() {
  grep -v "^$1=" "$ENV_FILE" > "$ENV_FILE.tmp" || true
  echo "$1=\"$2\"" >> "$ENV_FILE.tmp"
  mv "$ENV_FILE.tmp" "$ENV_FILE"
  eval "$1=\"\$2\""
}

# "1.2.3.4 5.6.7.8" -> ["1.2.3.4","5.6.7.8"]   (and with /32 for cidrs)
json_list() { local out="" x; for x in "$@"; do out="$out\"$x\","; done; echo "[${out%,}]"; }
cidr_list() { local out="" x; for x in "$@"; do out="$out\"$x/32\","; done; echo "[${out%,}]"; }

# Fill the __PLACEHOLDERS__ in a manifest template and print it
fill() {
  # shellcheck disable=SC2086
  sed -e "s|__IMAGE__|${IMAGE:-}|g" \
      -e "s|__PG_A_HOST__|${PG_A_HOST:-}|g" -e "s|__PG_A_PORT__|${PG_A_PORT:-}|g" \
      -e "s|__CLIENTS__|$(json_list ${CLIENT_TARGETS:-})|g" \
      -e "s|__PEERS__|$(json_list ${REPL_PEERS:-})|g" \
      -e "s|__OUTSIDE__|$(json_list ${CLIENT_TARGETS:-} ${REPL_PEERS:-})|g" \
      -e "s|__CLIENT_CIDRS__|$(cidr_list ${CLIENT_TARGETS:-})|g" \
      -e "s|__PEER_CIDRS__|$(cidr_list ${REPL_PEERS:-})|g" \
      -e "s|__WAN_DELAY__|${WAN_DELAY:-}|g" -e "s|__LOSSY_DELAY__|${LOSSY_DELAY:-}|g" \
      -e "s|__BROWNOUT_LATENCY__|${BROWNOUT_LATENCY:-}|g" \
      -e "s|__A_HOST__|${A_HOST:-}|g" -e "s|__A_PORT__|${A_PORT:-}|g" \
      -e "s|__B_HOST__|${B_HOST:-}|g" -e "s|__B_PORT__|${B_PORT:-}|g" \
      -e "s|__A_METRICS__|${A_METRICS:-}|g" -e "s|__B_METRICS__|${B_METRICS:-}|g" \
      -e "s|__PROM_URL__|${PROM_URL:-}|g" \
      "$1"
}
apply_a() { fill "$1" | kubectl --context "$CTX_A" apply -f -; }
apply_b() { fill "$1" | kubectl --context "$CTX_B" apply -f -; }

# HTTP to a site, sent from where the clients sit.
#   cloud: plain curl from the control VM
#   local: your Mac can't route to the "sites" Docker network, so the request runs inside
#          the "probe" container on that network (started by 50-router.sh), or a one-off
#          curl container if the probe isn't running yet
hcurl() {
  if [ "$SITE_ENV" != local ]; then
    curl "$@"
  elif [ "$(docker inspect -f '{{.State.Running}}' probe 2>/dev/null)" = true ]; then
    docker exec probe curl "$@"
  else
    docker run --rm --network sites curlimages/curl "$@"
  fi
}

# Monitoring (scripts/60-monitoring.sh). Both run where the router runs: your Mac locally,
# the control VM in the cloud, and both listen only on 127.0.0.1.
PROM_LOCAL=${PROM_LOCAL:-http://127.0.0.1:9090}
GRAFANA_LOCAL=${GRAFANA_LOCAL:-http://127.0.0.1:3000}
prom_up() { curl -sf -m 2 -o /dev/null "$PROM_LOCAL/-/ready"; }
# Marks an event on every Grafana graph (tag "chaos"). Never blocks or fails a run.
grafana_note() {  # grafana_note EPOCH_SECONDS TEXT RUN_ID
  local ms
  ms=$(perl -e "printf '%d', $1 * 1000")
  curl -s -m 3 -o /dev/null -u "admin:${GRAFANA_PASSWORD:-admin}" -H 'Content-Type: application/json' \
    -X POST "$GRAFANA_LOCAL/api/annotations" \
    -d "{\"time\":$ms,\"tags\":[\"chaos\",\"$3\"],\"text\":\"$2 ($3)\"}" >/dev/null 2>&1 &
}

# Wait until a LoadBalancer Service has an address; prints it (IP on GKE, hostname on AWS)
lb_address() {
  local ctx=$1 svc=$2 addr=""
  for _ in $(seq 1 90); do
    addr=$(kubectl --context "$ctx" -n $NS get svc "$svc" \
      -o jsonpath='{.status.loadBalancer.ingress[0].ip}{.status.loadBalancer.ingress[0].hostname}' 2>/dev/null)
    [ -n "$addr" ] && { echo "$addr"; return 0; }
    sleep 10
  done
  echo "Timed out waiting for a load balancer address on $svc ($ctx)" >&2; return 1
}
