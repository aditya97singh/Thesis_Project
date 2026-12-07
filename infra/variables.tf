variable "emulator" {
  description = "true = run against Floci on this machine (no cloud accounts, no cost)"
  type        = bool
  default     = false
}

# ---- GCP: Site A and the control VM ----
variable "gcp_project" {
  type    = string
  default = "floci-local"
}
variable "gke_zone" {
  type    = string
  default = "europe-west3-a" # Frankfurt
}
variable "control_zone" {
  type    = string
  default = "europe-west2-b" # London
}
variable "maintenance_exclusion_days" {
  description = "Days without automatic GKE upgrades, from the time of apply"
  type        = number
  default     = 10
}

# ---- AWS: Site B ----
variable "aws_region" {
  type    = string
  default = "eu-north-1" # the only region the account's organisation policy allows
}
variable "eks_version" {
  description = "Kubernetes version for EKS; null = the current EKS default"
  type        = string
  default     = null
}
variable "eks_instance_type" {
  type    = string
  default = "m7i-flex.large" # free-plan accounts accept only free-tier-eligible types
}

# ---- Access ----
variable "admin_cidr" {
  description = "Your own address (x.x.x.x/32), allowed to SSH to the control VM"
  type        = string
  default     = "0.0.0.0/0"
}
