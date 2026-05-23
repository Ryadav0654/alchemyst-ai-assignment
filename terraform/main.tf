terraform {
  required_version = ">= 1.5.0"

  required_providers {
    google = {
      source  = "hashicorp/google"
      version = "~> 5.0"
    }
  }
}

provider "google" {
  project = var.project_id
  region  = var.region
  zone    = var.zone
}

# --- Networking ---

resource "google_compute_network" "vpc" {
  name                    = var.vpc_name
  auto_create_subnetworks = false
  description             = "VPC for iii distributed inference deployment"
}

resource "google_compute_subnetwork" "private" {
  name                     = "${var.vpc_name}-private-subnet"
  ip_cidr_range            = var.subnet_cidr
  region                   = var.region
  network                  = google_compute_network.vpc.id
  private_ip_google_access = true

  log_config {
    aggregation_interval = "INTERVAL_5_SEC"
    flow_sampling        = 0.5
    metadata             = "INCLUDE_ALL_METADATA"
  }
}

resource "google_compute_router" "router" {
  name    = "${var.vpc_name}-router"
  region  = var.region
  network = google_compute_network.vpc.id
}

# NAT for outbound internet on private VMs (docker pulls, model download)
resource "google_compute_router_nat" "nat" {
  name                               = "${var.vpc_name}-nat"
  router                             = google_compute_router.router.name
  region                             = var.region
  nat_ip_allocate_option             = "AUTO_ONLY"
  source_subnetwork_ip_ranges_to_nat = "ALL_SUBNETWORKS_ALL_IP_RANGES"

  log_config {
    enable = true
    filter = "ERRORS_ONLY"
  }
}

# --- Firewall Rules ---

# HTTP + SSH to api-gateway only
resource "google_compute_firewall" "allow_http_ssh" {
  name    = "${var.vpc_name}-allow-http-ssh"
  network = google_compute_network.vpc.name

  allow {
    protocol = "tcp"
    ports    = ["80", "22"]
  }

  source_ranges = var.allowed_ssh_cidrs
  target_tags   = ["api-gateway"]
}

# All traffic within subnet (engine <-> worker RPC)
resource "google_compute_firewall" "allow_internal" {
  name    = "${var.vpc_name}-allow-internal"
  network = google_compute_network.vpc.name

  allow {
    protocol = "tcp"
    ports    = ["0-65535"]
  }

  allow {
    protocol = "udp"
    ports    = ["0-65535"]
  }

  allow {
    protocol = "icmp"
  }

  source_ranges = [var.subnet_cidr]
}

# GCP health check probes
resource "google_compute_firewall" "allow_health_check" {
  name    = "${var.vpc_name}-allow-health-check"
  network = google_compute_network.vpc.name

  allow {
    protocol = "tcp"
    ports    = ["80"]
  }

  source_ranges = ["130.211.0.0/22", "35.191.0.0/16"]
  target_tags   = ["api-gateway"]
}

# Block all external traffic to inference VMs
resource "google_compute_firewall" "deny_external_to_inference" {
  name     = "${var.vpc_name}-deny-external-inference"
  network  = google_compute_network.vpc.name
  priority = 1000

  deny {
    protocol = "tcp"
  }

  deny {
    protocol = "udp"
  }

  source_ranges = ["0.0.0.0/0"]
  target_tags   = ["inference-worker"]
}

# Allow internal subnet -> inference (higher priority than deny)
resource "google_compute_firewall" "allow_internal_to_inference" {
  name     = "${var.vpc_name}-allow-internal-inference"
  network  = google_compute_network.vpc.name
  priority = 900

  allow {
    protocol = "tcp"
    ports    = ["0-65535"]
  }

  source_ranges = [var.subnet_cidr]
  target_tags   = ["inference-worker"]
}

# --- Compute Instances ---

resource "google_service_account" "vm_sa" {
  account_id   = "iii-inference-vm"
  display_name = "iii Inference VM Service Account"
}

# VM1: public-facing, runs engine + caller-worker + nginx
resource "google_compute_instance" "api_gateway" {
  name         = "iii-api-gateway"
  machine_type = var.api_gateway_machine_type
  zone         = var.zone
  tags         = ["api-gateway"]

  boot_disk {
    initialize_params {
      image = "projects/ubuntu-os-cloud/global/images/family/ubuntu-2204-lts"
      size  = 30
      type  = "pd-balanced"
    }
  }

  network_interface {
    subnetwork = google_compute_subnetwork.private.id
    access_config {} # ephemeral public IP
  }

  metadata = {
    ssh-keys       = "${var.ssh_user}:${file(var.ssh_public_key_path)}"
    startup-script = file("${path.module}/../scripts/setup-vm.sh")
    vm-role        = "api-gateway"
  }

  service_account {
    email  = google_service_account.vm_sa.email
    scopes = ["cloud-platform"]
  }

  labels = {
    environment = "production"
    component   = "api-gateway"
    project     = "iii-inference"
  }

  allow_stopping_for_update = true
}

# VM2: private, runs python inference worker
resource "google_compute_instance" "inference_worker" {
  name         = "iii-inference-worker"
  machine_type = var.inference_machine_type
  zone         = var.zone
  tags         = ["inference-worker"]

  boot_disk {
    initialize_params {
      image = "projects/ubuntu-os-cloud/global/images/family/ubuntu-2204-lts"
      size  = 50
      type  = "pd-balanced"
    }
  }

  network_interface {
    subnetwork = google_compute_subnetwork.private.id
    # no access_config = no public IP
  }

  metadata = {
    ssh-keys       = "${var.ssh_user}:${file(var.ssh_public_key_path)}"
    startup-script = file("${path.module}/../scripts/setup-vm.sh")
    vm-role        = "inference-worker"
  }

  service_account {
    email  = google_service_account.vm_sa.email
    scopes = ["cloud-platform"]
  }

  labels = {
    environment = "production"
    component   = "inference-worker"
    project     = "iii-inference"
  }

  allow_stopping_for_update = true
}
