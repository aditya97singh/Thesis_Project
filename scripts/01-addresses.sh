#!/usr/bin/env bash
# Cloud only: records the addresses the firewall rules and faults need.
#   CONTROL_IP      the control VM's static IP (clients and health checks come from here)
#   REPL_PEERS      EKS node public IPs (Site B's replication connections come from here)
# Re-run it if an EKS node is ever replaced, then re-run 20-primary.sh and 40-app.sh.
source "$(dirname "$0")/lib.sh"
set -e
[ "$SITE_ENV" = cloud ] || { echo "Local addresses come from clusters/local-up.sh"; exit 0; }

IP=$(curl -sf -H 'Metadata-Flavor: Google' \
  http://metadata.google.internal/computeMetadata/v1/instance/network-interfaces/0/access-configs/0/external-ip)
setenv CONTROL_IP "$IP"
setenv CLIENT_TARGETS "$IP"

PEERS=$(kubectl --context "$CTX_B" get nodes \
  -o jsonpath='{range .items[*]}{.status.addresses[?(@.type=="ExternalIP")].address}{" "}{end}')
PEERS=$(echo $PEERS)   # trim
[ -n "$PEERS" ] || { echo "EKS nodes have no ExternalIP: are they in public subnets?" >&2; exit 1; }
setenv REPL_PEERS "$PEERS"
echo "CONTROL_IP=$CONTROL_IP  REPL_PEERS=$REPL_PEERS"
