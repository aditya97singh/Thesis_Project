#!/usr/bin/env bash
# Builds the chaos-multi-region image.
#   local: builds it and loads it straight into both clusters (no registry)
#   cloud: builds for linux/amd64 (EKS t3 and GKE e2 nodes) and pushes it to $IMAGE.
#          Log in first (docker login ghcr.io) and make the package public afterwards,
#          or both clusters will fail to pull it (ErrImagePull).
source "$(dirname "$0")/lib.sh"
set -e
if [ "$SITE_ENV" = local ]; then
  docker build -t "$IMAGE" app/
  kind load docker-image "$IMAGE" --name site-a
  k3d image import "$IMAGE" -c site-b
else
  docker buildx build --platform linux/amd64 -t "$IMAGE" --push app/
fi
