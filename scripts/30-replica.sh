#!/usr/bin/env bash
# Site B: a CloudNativePG replica cluster streaming from Site A over TLS.
source "$(dirname "$0")/lib.sh"
set -e
for s in pg-a-ca pg-a-replication pg-a-app; do
  $A get secret $s -o json \
  | jq 'del(.metadata.uid,.metadata.resourceVersion,.metadata.creationTimestamp,.metadata.ownerReferences,.metadata.managedFields)' \
  | kubectl --context "$CTX_B" -n $NS apply -f -
done
kubectl --context "$CTX_B" apply -f db/monitoring-queries.yaml
apply_b db/pg-b.yaml
apply_b db/bank-db-b.yaml
$B wait --for=condition=Ready cluster/pg-b --timeout=900s

$A exec pg-a-1 -c postgres -- \
  psql -c "SELECT application_name, client_addr, state, sync_state FROM pg_stat_replication;"
echo "Expect one row: pg-b-1, streaming, async."
