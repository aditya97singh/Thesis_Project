# One root module for the whole testbed's cloud resources: Site A (GKE), Site B (EKS)
# and the control VM. Kubernetes objects (databases, services, load balancers created
# by Services) are NOT managed here; the numbered scripts create them as before.
terraform {
  required_version = ">= 1.9"
  required_providers {
    google = { source = "hashicorp/google", version = "~> 6.0" }
    aws    = { source = "hashicorp/aws", version = "~> 5.80" }
  }
}
