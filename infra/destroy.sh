#!/usr/bin/env bash
# Tear down the testbed built with OpenTofu.
# 1) Delete what Kubernetes created in the clouds (load balancers, disks): OpenTofu does
#    not know about these, and a leftover AWS load balancer blocks deleting the VPC.
# 2) tofu destroy removes everything OpenTofu created.
# Credentials are revoked separately.
set -euo pipefail
cd "$(dirname "$0")"
VARS=${1:-cloud.tfvars}

if [ "$VARS" != "floci.tfvars" ]; then
  source ../scripts/lib.sh
  for CTX in "$CTX_A" "$CTX_B"; do
    echo "== $CTX: deleting LoadBalancer Services and volumes"
    kubectl --context "$CTX" get svc -A -o json \
      | jq -r '.items[] | select(.spec.type=="LoadBalancer") | "\(.metadata.namespace) \(.metadata.name)"' \
      | while read -r ns name; do kubectl --context "$CTX" -n "$ns" delete svc "$name" --wait=true; done
    kubectl --context "$CTX" delete cluster.postgresql.cnpg.io --all -n "$NS" --wait=true || true
    kubectl --context "$CTX" delete pvc --all -n "$NS" --wait=true || true
  done
  echo "Waiting 90 s for the clouds to release load balancers and disks"
  sleep 90
fi

tofu destroy -var-file="$VARS"
