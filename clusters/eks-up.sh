#!/usr/bin/env bash
# Site B (standby): EKS. Run on the control VM with SITE_ENV=cloud. Takes 15-20 minutes.
source "$(dirname "$0")/../scripts/lib.sh"
set -e

sed "s/region: eu-west-1/region: $AWS_REGION/" clusters/eks.yaml > /tmp/eks.yaml
eksctl create cluster -f /tmp/eks.yaml
aws eks update-kubeconfig --name site-b --region "$AWS_REGION" --alias "$CTX_B"
kubectl --context "$CTX_B" apply -f clusters/eks-storageclass.yaml
kubectl --context "$CTX_B" create namespace $NS
kubectl --context "$CTX_B" get nodes -o wide
