#!/usr/bin/env bash
# Creates the control VM (runs HAProxy, k6, the failover controller, Prometheus, Grafana
# and every script). e2-medium (4 GB) leaves room for Prometheus and Grafana.
# Run from your Mac (needs gcloud). It sits in a third location, outside both sites,
# and has a static IP so the firewall rules and fault targets stay valid.
set -e
PROJECT=${1:?usage: clusters/control-vm.sh GCP_PROJECT [ZONE]}
ZONE=${2:-europe-west2-b}
REGION=${ZONE%-*}

gcloud config set project "$PROJECT"
gcloud compute addresses create control-ip --region "$REGION"
gcloud compute instances create control --zone "$ZONE" --machine-type e2-medium \
  --image-family ubuntu-2404-lts-amd64 --image-project ubuntu-os-cloud \
  --boot-disk-size 30GB --address control-ip --scopes cloud-platform
gcloud compute addresses describe control-ip --region "$REGION" --format='value(address)'
echo "Next: gcloud compute ssh control --zone $ZONE, then run clusters/control-vm-setup.sh there"
