# ---------- Network: a custom VPC with one subnet per region ----------
# Created explicitly instead of relying on the project's "default" network: Floci has
# none, and a fresh project may not either. GKE adds its own firewall rules to it.
locals {
  control_region = join("-", slice(split("-", var.control_zone), 0, 2))
  gke_region     = join("-", slice(split("-", var.gke_zone), 0, 2))
}

resource "google_compute_network" "chaos" {
  name                    = "chaos"
  auto_create_subnetworks = false
}

resource "google_compute_subnetwork" "control" {
  name          = "control"
  region        = local.control_region
  network       = google_compute_network.chaos.id
  ip_cidr_range = "10.10.0.0/24"
}

resource "google_compute_subnetwork" "site_a" {
  name          = "site-a"
  region        = local.gke_region
  network       = google_compute_network.chaos.id
  ip_cidr_range = "10.11.0.0/20"
}

# ---------- Control VM (London): router, k6, failover controller, Prometheus, Grafana ----------
resource "google_compute_address" "control" {
  name   = "control-ip"
  region = local.control_region
}

resource "google_compute_instance" "control" {
  name         = "control"
  zone         = var.control_zone
  machine_type = "e2-medium"
  tags         = ["control"]

  boot_disk {
    initialize_params {
      image = "ubuntu-os-cloud/ubuntu-2404-lts-amd64"
      size  = 30
    }
  }

  network_interface {
    subnetwork = google_compute_subnetwork.control.id
    access_config {
      nat_ip = google_compute_address.control.address
    }
  }

  service_account {
    scopes = ["cloud-platform"]
  }
}

resource "google_compute_firewall" "control_ssh" {
  name          = "control-ssh"
  network       = google_compute_network.chaos.id
  target_tags   = ["control"]
  source_ranges = [var.admin_cidr]
  allow {
    protocol = "tcp"
    ports    = ["22"]
  }
}

# ---------- Site A (Frankfurt): zonal GKE Standard, one e2-standard-4 node ----------
# Standard, not Autopilot: Chaos Mesh needs privileged pods. One node because the GCP
# trial allows 4 in-use IPs per region: 1 node + 3 load balancers.
resource "google_container_cluster" "site_a" {
  name     = "site-a"
  location = var.gke_zone

  # Without this the provider refuses to destroy the cluster.
  deletion_protection = false

  network    = google_compute_network.chaos.id
  subnetwork = google_compute_subnetwork.site_a.id
  ip_allocation_policy {} # VPC-native; GKE picks the pod and service ranges

  remove_default_node_pool = true
  initial_node_count       = 1

  release_channel {
    channel = "REGULAR"
  }

  # No automatic upgrades while the experiment runs (they would recreate the node).
  maintenance_policy {
    daily_maintenance_window {
      start_time = "03:00"
    }
    maintenance_exclusion {
      exclusion_name = "experiment"
      start_time     = plantimestamp()
      end_time       = timeadd(plantimestamp(), "${var.maintenance_exclusion_days * 24}h")
      exclusion_options {
        scope = "NO_UPGRADES"
      }
    }
  }

  lifecycle {
    # plantimestamp() changes on every plan; keep the window set at creation.
    ignore_changes = [maintenance_policy]
  }
}

resource "google_container_node_pool" "site_a" {
  name       = "pool"
  cluster    = google_container_cluster.site_a.id
  location   = var.gke_zone
  node_count = 1

  node_config {
    machine_type = "e2-standard-4"
    disk_size_gb = 30
    oauth_scopes = ["https://www.googleapis.com/auth/cloud-platform"]
  }

  management {
    auto_upgrade = false
    auto_repair  = true
  }
}
