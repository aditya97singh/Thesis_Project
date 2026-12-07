#!/usr/bin/env bash
# Local sites on one Docker network. Run with SITE_ENV=local (the default).
#   Site A (primary)  = kind  -> stands in for GKE
#   Site B (standby)  = k3d   -> stands in for EKS
source "$(dirname "$0")/../scripts/lib.sh"
set -e

# Both sites share one IPv4-only Docker network ("sites"). kind's own network is dual-stack
# (IPv4 + IPv6), on which k3s failed locally while trying to start under OrbStack.
docker network inspect sites >/dev/null 2>&1 || docker network create sites --subnet 172.30.0.0/16
KIND_EXPERIMENTAL_DOCKER_NETWORK=sites kind create cluster --name site-a
k3d cluster create site-b --network sites --servers 1 --agents 0 \
  --k3s-arg "--disable=traefik,metrics-server@server:0"

for c in "$CTX_A" "$CTX_B"; do kubectl --context "$c" create namespace $NS; done

A_IP=$(docker inspect -f '{{.NetworkSettings.Networks.sites.IPAddress}}' site-a-control-plane)
B_IP=$(docker inspect -f '{{.NetworkSettings.Networks.sites.IPAddress}}' k3d-site-b-server-0)
setenv A_IP "$A_IP"; setenv B_IP "$B_IP"
setenv PG_A_HOST "$A_IP"; setenv PG_A_PORT 30432     # Site B replicates from this
setenv A_HOST "$A_IP";    setenv A_PORT 30080        # payment API, Site A
setenv B_HOST "$B_IP";    setenv B_PORT 30080        # payment API, Site B
setenv REPL_PEERS "$B_IP"                            # where Site A's replication traffic goes
echo "Site A $A_IP, Site B $B_IP (saved in $ENV_FILE)"
