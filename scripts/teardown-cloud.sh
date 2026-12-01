#!/usr/bin/env bash
# Deletes everything that costs money. Copy results/ off the control VM first.
source "$(dirname "$0")/lib.sh"
[ "$SITE_ENV" = cloud ] || { echo "Run with SITE_ENV=cloud"; exit 1; }
# Load balancers first, so no cloud resources are left behind by the Services
$A delete svc pg-a-external payment-external pg-metrics --ignore-not-found
$B delete svc payment-external pg-metrics --ignore-not-found
sleep 60
eksctl delete cluster --name site-b --region "$AWS_REGION" --wait
gcloud container clusters delete site-a --zone "$GKE_ZONE" --quiet
echo "Left for you (run from your Mac when results are copied):"
echo "  gcloud compute instances delete control --zone $CONTROL_ZONE"
echo "  gcloud compute addresses delete control-ip --region ${CONTROL_ZONE%-*}"
echo "Then check both consoles for leftover load balancers, disks and IPs."
