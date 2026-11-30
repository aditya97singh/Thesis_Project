#!/usr/bin/env bash
# CloudNativePG on both sites; Chaos Mesh on Site A only (every fault is injected there).
source "$(dirname "$0")/lib.sh"
set -e
helm repo add cnpg https://cloudnative-pg.github.io/charts >/dev/null 2>&1 || true
helm repo add chaos-mesh https://charts.chaos-mesh.org >/dev/null 2>&1 || true
helm repo update

for c in "$CTX_A" "$CTX_B"; do
  helm upgrade --install cnpg cnpg/cloudnative-pg --kube-context "$c" \
    --namespace cnpg-system --create-namespace --wait
done

# kind and GKE both run containerd at this socket path
helm upgrade --install chaos-mesh chaos-mesh/chaos-mesh --kube-context "$CTX_A" \
  --namespace chaos-mesh --create-namespace --wait \
  --set chaosDaemon.runtime=containerd \
  --set chaosDaemon.socketPath=/run/containerd/containerd.sock \
  --set dashboard.create=false --set controllerManager.replicaCount=1

kubectl --context "$CTX_A" -n chaos-mesh get pods
