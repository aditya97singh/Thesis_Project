#!/usr/bin/env bash
# Prometheus and Grafana, outside both sites (like the router): your Mac locally, the
# control VM in the cloud. Run after 50-router.sh. Safe to run again (e.g. after IPs change).
#   1. exposes CloudNativePG's metrics port on both sites and adds the in-doubt query
#   2. starts Prometheus (scrapes both sites, receives k6 metrics, evaluates SLO rules/alerts)
#   3. starts Grafana with the dashboard; run.sh marks faults and failovers on it
# Both listen only on 127.0.0.1. In the cloud, reach Grafana through an SSH tunnel:
#   gcloud compute ssh control --zone europe-west2-b -- -L 3000:127.0.0.1:3000
source "$(dirname "$0")/lib.sh"
set -e
PROM_IMAGE=prom/prometheus:v2.53.0
GRAFANA_IMAGE=grafana/grafana:11.3.0

# 1. Database metrics on both sites
for c in "$CTX_A" "$CTX_B"; do kubectl --context "$c" apply -f db/monitoring-queries.yaml; done
$A patch cluster pg-a --type merge -p \
  '{"spec":{"monitoring":{"customQueriesConfigMap":[{"name":"bank-monitoring","key":"queries"}]}}}'
$B patch cluster pg-b --type merge -p \
  '{"spec":{"monitoring":{"customQueriesConfigMap":[{"name":"bank-monitoring","key":"queries"}]}}}' || true
apply_a "db/pg-metrics.$SITE_ENV.yaml"
apply_b "db/pg-metrics.$SITE_ENV.yaml"
if [ "$SITE_ENV" = local ]; then
  setenv A_METRICS "$A_IP:30987"
  setenv B_METRICS "$B_IP:30987"
else
  setenv A_METRICS "$(lb_address "$CTX_A" pg-metrics):9187"
  setenv B_METRICS "$(lb_address "$CTX_B" pg-metrics):9187"
fi

# 2 + 3. Containers
if [ "$SITE_ENV" = local ]; then
  NET="--network sites"
  PROM_NET="$NET -p 127.0.0.1:9090:9090"
  GRAF_NET="$NET -p 127.0.0.1:3000:3000"
  PROM_URL="http://prometheus:9090"            # Grafana reaches Prometheus by name
  PROM_LISTEN="0.0.0.0:9090"
else
  PROM_NET="--network host"
  GRAF_NET="--network host -e GF_SERVER_HTTP_ADDR=127.0.0.1"
  PROM_URL="http://127.0.0.1:9090"
  PROM_LISTEN="127.0.0.1:9090"
  if [ -z "${GRAFANA_PASSWORD:-}" ] || [ "$GRAFANA_PASSWORD" = admin ] || [ "$GRAFANA_PASSWORD" = CHANGE_ME ]; then
    echo "Set GRAFANA_PASSWORD in env/cloud.env first (anything but 'admin')" >&2; exit 1
  fi
fi

RUNDIR=monitoring/run
rm -rf "$RUNDIR"; mkdir -p "$RUNDIR/provisioning/datasources" "$RUNDIR/provisioning/dashboards"
fill monitoring/prometheus.yml > "$RUNDIR/prometheus.yml"
cp monitoring/rules.yml "$RUNDIR/rules.yml"
fill monitoring/grafana/provisioning/datasources/prometheus.yml > "$RUNDIR/provisioning/datasources/prometheus.yml"
cp monitoring/grafana/provisioning/dashboards/provider.yml "$RUNDIR/provisioning/dashboards/"

docker rm -f prometheus grafana >/dev/null 2>&1 || true
# shellcheck disable=SC2086
docker run -d --name prometheus --restart unless-stopped $PROM_NET \
  -v "$ROOT/$RUNDIR:/etc/prometheus:ro" -v prom-data:/prometheus \
  "$PROM_IMAGE" \
  --config.file=/etc/prometheus/prometheus.yml --storage.tsdb.path=/prometheus \
  --storage.tsdb.retention.time=30d --web.listen-address="$PROM_LISTEN" \
  --web.enable-remote-write-receiver --enable-feature=native-histograms --web.enable-lifecycle
# shellcheck disable=SC2086
docker run -d --name grafana --restart unless-stopped $GRAF_NET \
  -e GF_SECURITY_ADMIN_PASSWORD="${GRAFANA_PASSWORD:-admin}" \
  -e GF_AUTH_ANONYMOUS_ENABLED=true -e GF_AUTH_ANONYMOUS_ORG_ROLE=Viewer \
  -e GF_DASHBOARDS_DEFAULT_HOME_DASHBOARD_PATH=/var/lib/grafana/dashboards/chaos-payments.json \
  -v "$ROOT/$RUNDIR/provisioning:/etc/grafana/provisioning:ro" \
  -v "$ROOT/monitoring/grafana/dashboards:/var/lib/grafana/dashboards:ro" \
  -v grafana-data:/var/lib/grafana \
  "$GRAFANA_IMAGE"

# Locally, Prometheus counts as a client like the router: the faults that cut Site A off
# from clients cut it off from monitoring too (in the cloud the control VM's IP covers it)
if [ "$SITE_ENV" = local ]; then
  PROM_IP=$(docker inspect -f '{{.NetworkSettings.Networks.sites.IPAddress}}' prometheus)
  setenv PROM_IP "$PROM_IP"
  setenv CLIENT_TARGETS "${ROUTER_IP:-} ${PROBE_IP:-} ${HOST_GW:-} $PROM_IP"
fi

echo "Waiting for Prometheus and Grafana..."
for _ in $(seq 1 30); do prom_up && break; sleep 2; done
prom_up || { echo "Prometheus didn't start: docker logs prometheus" >&2; exit 1; }
for _ in $(seq 1 30); do curl -sf -m 2 -o /dev/null "$GRAFANA_LOCAL/api/health" && break; sleep 2; done
sleep 15   # first scrapes
echo
echo "Scrape targets (expect payment/postgres site a up; site b payment down until failover):"
curl -s "$PROM_LOCAL/api/v1/targets" | jq -r '.data.activeTargets[] | "  \(.labels.job) site \(.labels.site // "-"): \(.health) \(.lastError)"'
echo
echo "Prometheus: $PROM_LOCAL    Grafana: $GRAFANA_LOCAL (dashboard opens as the home page)"
