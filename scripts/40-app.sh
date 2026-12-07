#!/usr/bin/env bash
# chaos-multi-region on both sites. Site B stays at 0 replicas until failover: its database is a
# read-only replica until promoted ("pilot light" standby).
source "$(dirname "$0")/lib.sh"
set -e
apply_a k8s/payment.yaml
apply_b k8s/payment.yaml
$B scale deploy/payment --replicas=0
if [ "$SITE_ENV" = local ]; then
  apply_a k8s/payment-svc.local.yaml
  apply_b k8s/payment-svc.local.yaml
else
  apply_a k8s/payment-svc-a.cloud.yaml      # GCP load balancer, client IP preserved
  apply_b k8s/payment-svc-b.cloud.yaml      # AWS NLB
  setenv A_HOST "$(lb_address "$CTX_A" payment-external)"; setenv A_PORT 8080
  setenv B_HOST "$(lb_address "$CTX_B" payment-external)"; setenv B_PORT 8080
fi
$A rollout status deploy/payment --timeout=300s
hcurl -sf -m 5 "http://$A_HOST:$A_PORT/health" && echo "  <- Site A answers at $A_HOST:$A_PORT"
