#!/usr/bin/env bash
# Site A: the primary database and the two Services in front of it.
#   bank-db        neutral hostname the app uses (exists on both sites)
#   pg-a-external  how Site B reaches the primary (NodePort locally, a GCP load balancer
#                  limited to the EKS node IPs in the cloud)
source "$(dirname "$0")/lib.sh"
set -e
kubectl --context "$CTX_A" apply -f db/monitoring-queries.yaml
apply_a db/pg-a.yaml
apply_a db/bank-db-a.yaml
apply_a "db/pg-a-external.$SITE_ENV.yaml"
$A wait --for=condition=Ready cluster/pg-a --timeout=600s

if [ "$SITE_ENV" = cloud ]; then
  setenv PG_A_HOST "$(lb_address "$CTX_A" pg-a-external)"
  setenv PG_A_PORT 5432
fi
$A get pods --show-labels
echo "Primary reachable for Site B at $PG_A_HOST:$PG_A_PORT"
