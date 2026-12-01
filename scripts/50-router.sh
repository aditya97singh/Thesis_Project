#!/usr/bin/env bash
# HAProxy: sends traffic to Site A while its health check passes, otherwise to Site B.
#   local: a container on the sites network, published on localhost:8080
#   cloud: a container on the control VM (host network), on localhost:8080
source "$(dirname "$0")/lib.sh"
set -e
fill router/haproxy.cfg > router/haproxy.run.cfg
docker rm -f router >/dev/null 2>&1 || true
if [ "$SITE_ENV" = local ]; then
  docker run -d --name router --network sites -p 8080:8080 \
    -v "$ROOT/router/haproxy.run.cfg:/usr/local/etc/haproxy/haproxy.cfg:ro" haproxy:2.8
  ROUTER_IP=$(docker inspect -f '{{.NetworkSettings.Networks.sites.IPAddress}}' router)
  HOST_GW=$(docker network inspect sites -f '{{(index .IPAM.Config 0).Gateway}}')
  # The probe container sends the failover controller's health checks from inside the network
  # (your Mac can't reach the sites directly). It counts as a client, like the router.
  docker rm -f probe >/dev/null 2>&1 || true
  docker run -d --name probe --network sites --entrypoint sleep curlimages/curl infinity
  PROBE_IP=$(docker inspect -f '{{.NetworkSettings.Networks.sites.IPAddress}}' probe)
  setenv ROUTER_IP "$ROUTER_IP"; setenv HOST_GW "$HOST_GW"; setenv PROBE_IP "$PROBE_IP"
  setenv CLIENT_TARGETS "$ROUTER_IP $PROBE_IP $HOST_GW${PROM_IP:+ $PROM_IP}"   # brownout delays replies to these
else
  docker run -d --name router --network host --restart unless-stopped \
    -v "$ROOT/router/haproxy.run.cfg:/usr/local/etc/haproxy/haproxy.cfg:ro" haproxy:2.8
fi
sleep 5
curl -sf "$ROUTER_URL/health" && echo "  <- through the router"
