#!/usr/bin/env bash
# Site A (primary): a zonal GKE Standard cluster. Run on the control VM with SITE_ENV=cloud.
# Standard, not Autopilot: Chaos Mesh needs privileged pods. Zonal: the GKE free tier
# covers the management fee for one zonal cluster.
source "$(dirname "$0")/../scripts/lib.sh"
set -e

gcloud config set project "$GCP_PROJECT"
gcloud container clusters create site-a \
  --zone "$GKE_ZONE" --num-nodes 2 --machine-type e2-standard-2 \
  --disk-size 30 --release-channel regular

# No automatic node upgrades during the experiment (they would recreate nodes mid-batch)
START=$(date -u +%Y-%m-%dT%H:%M:%SZ)
END=$(date -u -d '+10 days' +%Y-%m-%dT%H:%M:%SZ)
gcloud container clusters update site-a --zone "$GKE_ZONE" \
  --add-maintenance-exclusion-name experiment \
  --add-maintenance-exclusion-start "$START" --add-maintenance-exclusion-end "$END" \
  --add-maintenance-exclusion-scope no_upgrades

gcloud container clusters get-credentials site-a --zone "$GKE_ZONE"
kubectl config delete-context "$CTX_A" 2>/dev/null || true
kubectl config rename-context "gke_${GCP_PROJECT}_${GKE_ZONE}_site-a" "$CTX_A"
kubectl --context "$CTX_A" create namespace $NS
kubectl --context "$CTX_A" get nodes
