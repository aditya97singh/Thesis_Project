# With emulator = true, every API call goes to Floci instead of the real clouds:
#   Floci (AWS) on http://localhost:4566, Floci GCP on http://localhost:4588.
locals {
  aws_ep = "http://localhost:4566"
  gcp_ep = "http://localhost:4588"
}

provider "google" {
  project = var.gcp_project
  # Floci accepts any token; in the cloud the provider uses your gcloud login instead.
  access_token = var.emulator ? "ya29.floci-local" : null

  compute_custom_endpoint                = var.emulator ? "${local.gcp_ep}/compute/v1/" : null
  # GKE needs host-based routing in Floci: the provider strips a /container/ path prefix.
  # container.localhost must resolve to 127.0.0.1 (see README).
  container_custom_endpoint              = var.emulator ? "http://container.localhost:4588/" : null
  resource_manager_custom_endpoint       = var.emulator ? "${local.gcp_ep}/" : null
  service_usage_custom_endpoint          = var.emulator ? "${local.gcp_ep}/" : null
  iam_custom_endpoint                    = var.emulator ? "${local.gcp_ep}/" : null
  iam_credentials_custom_endpoint        = var.emulator ? "${local.gcp_ep}/" : null
}

provider "aws" {
  region = var.aws_region

  # Floci does not validate credentials; any non-empty keys work (AWS_ACCESS_KEY_ID=test).
  skip_credentials_validation = var.emulator
  skip_requesting_account_id  = var.emulator
  skip_metadata_api_check     = var.emulator

  dynamic "endpoints" {
    for_each = var.emulator ? [1] : []
    content {
      ec2 = local.aws_ep
      eks = local.aws_ep
      iam = local.aws_ep
      sts = local.aws_ep
    }
  }

  default_tags {
    tags = { project = "chaos-multi-region" }
  }
}
