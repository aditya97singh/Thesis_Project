#!/usr/bin/env bash
# Installs the tools on the control VM (Ubuntu as os). Run once on the VM.
set -e
sudo apt-get update
sudo apt-get install -y ca-certificates curl gnupg jq git unzip python3 perl docker.io docker-buildx
sudo usermod -aG docker "$USER"

# kubectl (Kubernetes apt repo; change v1.34 to the minor version your clusters run if needed)
K8S_MINOR=v1.34
curl -fsSL "https://pkgs.k8s.io/core:/stable:/$K8S_MINOR/deb/Release.key" \
  | sudo gpg --dearmor -o /etc/apt/keyrings/kubernetes.gpg
echo "deb [signed-by=/etc/apt/keyrings/kubernetes.gpg] https://pkgs.k8s.io/core:/stable:/$K8S_MINOR/deb/ /" \
  | sudo tee /etc/apt/sources.list.d/kubernetes.list

# Google Cloud CLI with the GKE auth plugin
curl -fsSL https://packages.cloud.google.com/apt/doc/apt-key.gpg \
  | sudo gpg --dearmor -o /etc/apt/keyrings/cloud.google.gpg
echo "deb [signed-by=/etc/apt/keyrings/cloud.google.gpg] https://packages.cloud.google.com/apt cloud-sdk main" \
  | sudo tee /etc/apt/sources.list.d/google-cloud-sdk.list

# k6
curl -fsSL https://dl.k6.io/key.gpg | sudo gpg --dearmor -o /etc/apt/keyrings/k6.gpg
echo "deb [signed-by=/etc/apt/keyrings/k6.gpg] https://dl.k6.io/deb stable main" \
  | sudo tee /etc/apt/sources.list.d/k6.list

sudo apt-get update
sudo apt-get install -y kubectl google-cloud-cli google-cloud-cli-gke-gcloud-auth-plugin k6

# Helm
curl -fsSL https://raw.githubusercontent.com/helm/helm/main/scripts/get-helm-3 | bash

# AWS CLI v2 and eksctl
curl -fsSL "https://awscli.amazonaws.com/awscli-exe-linux-x86_64.zip" -o /tmp/awscli.zip
unzip -q -o /tmp/awscli.zip -d /tmp && sudo /tmp/aws/install --update
curl -fsSL "https://github.com/eksctl-io/eksctl/releases/latest/download/eksctl_Linux_amd64.tar.gz" \
  | sudo tar -xz -C /usr/local/bin eksctl

echo "Done. Log out and back in (docker group), then: gcloud auth login; aws configure"
for t in kubectl gcloud k6 helm aws eksctl docker jq; do printf '%-8s ' $t; command -v $t || echo MISSING; done
