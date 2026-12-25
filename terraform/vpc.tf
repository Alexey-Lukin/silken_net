# SPDX-License-Identifier: AGPL-3.0-or-later
# VPC Network
resource "google_compute_network" "silken_net_vpc" {
  name                    = "silken-net-vpc"
  auto_create_subnetworks = false

  depends_on = [google_project_service.compute]
}

# Subnet for compute instances — /20 gives 4094 usable IPs for future growth.
resource "google_compute_subnetwork" "web" {
  name          = "silken-net-web-subnet"
  ip_cidr_range = "10.0.0.0/20"
  region        = var.region
  network       = google_compute_network.silken_net_vpc.id

  private_ip_google_access = true

  # ⚖️ [S2.4, делеговано founder-ом 2026-12-25] Журнал потоків рідший за дефолт Google (запис на зʼєднання щопʼять секунд
  # і половина записів): кожен GiB коштує грошей, а без самого блока червоний `iac_scan` (GCP-0029, GCP-0076).
  # Цим втрачено: коротке зʼєднання лишає слід упʼятеро рідше, а обсяг довгого видно з точністю до десяти хвилин.
  # Хто стукав ДО нас, пише без вибірки журнал фаєрвола нижче; вихідні зʼєднання наших машин бачить лише цей.
  # Підстава, ціна й найслабше — docs/06_03 §3.2.
  log_config {
    aggregation_interval = "INTERVAL_10_MIN"
    flow_sampling        = 0.1
    metadata             = "INCLUDE_ALL_METADATA"
  }
}

# Cloud Router for NAT gateway
resource "google_compute_router" "router" {
  name    = "silken-net-router"
  region  = var.region
  network = google_compute_network.silken_net_vpc.id
}

# Cloud NAT — outbound internet access for private instances
resource "google_compute_router_nat" "nat" {
  name                               = "silken-net-nat"
  router                             = google_compute_router.router.name
  region                             = var.region
  nat_ip_allocate_option             = "AUTO_ONLY"
  source_subnetwork_ip_ranges_to_nat = "ALL_SUBNETWORKS_ALL_IP_RANGES"

  log_config {
    enable = true
    filter = "ERRORS_ONLY"
  }
}

# Firewall: Allow SSH (port 22) — restricted to specified source ranges
resource "google_compute_firewall" "allow_ssh" {
  # Skip the rule entirely when no SSH CIDR is configured — an empty source_ranges makes
  # the GCP provider reject the apply. Set var.ssh_source_ranges (VPN/office CIDR) to enable
  # SSH; otherwise reach instances via IAP / OS Login / gcloud. [INF.15]
  count       = length(var.ssh_source_ranges) > 0 ? 1 : 0
  name        = "silken-net-allow-ssh"
  network     = google_compute_network.silken_net_vpc.name
  description = "Allow SSH access from specified CIDR ranges to web nodes"

  allow {
    protocol = "tcp"
    ports    = ["22"]
  }

  source_ranges = var.ssh_source_ranges
  target_tags   = ["web-nodes"]

  log_config {
    metadata = "INCLUDE_ALL_METADATA"
  }
}

# Firewall: SSH via IAP tunnel — the CANONICAL admin path (INF.20 decision (в)).
# 35.235.240.0/20 is Google's fixed IAP frontend range: port 22 is never open to
# the internet; identity is enforced by IAM (OS Login + iap.tunnelResourceAccessor),
# not by source IP. Entry: gcloud compute ssh silken-net-ingress --tunnel-through-iap
# (kamal fallback later rides the same tunnel via ssh.proxy_command — INF.20 (б)).
resource "google_compute_firewall" "allow_iap_ssh" {
  name        = "silken-net-allow-iap-ssh"
  network     = google_compute_network.silken_net_vpc.name
  description = "Allow SSH from Google IAP frontends only (tunnel-through-iap)"

  allow {
    protocol = "tcp"
    ports    = ["22"]
  }

  source_ranges = ["35.235.240.0/20"]
  target_tags   = ["web-nodes"]

  log_config {
    metadata = "INCLUDE_ALL_METADATA"
  }
}

# Firewall: Allow HTTP/HTTPS (ports 80, 443) — from Cloudflare only (founder, 2026-12-25).
# A request that comes straight to the anchor reaches Rails from the anchor's PRIVATE address, and no
# Rack::Attack limit sees such a visitor. It is a sieve, not a lock: the ranges are shared by every
# Cloudflare customer. TLS-fallback without Cloudflare (docs/06_01 §TLS) = back to 0.0.0.0/0 for the
# time of the incident. Machines of the subnet talk through `allow_internal`, not through this rule.
locals {
  # https://www.cloudflare.com/ips-v4 — read 2026-12-25. IPv4 only: the anchor has no IPv6 address.
  cloudflare_ipv4 = [
    "173.245.48.0/20",
    "103.21.244.0/22",
    "103.22.200.0/22",
    "103.31.4.0/22",
    "141.101.64.0/18",
    "108.162.192.0/18",
    "190.93.240.0/20",
    "188.114.96.0/20",
    "197.234.240.0/22",
    "198.41.128.0/17",
    "162.158.0.0/15",
    "104.16.0.0/13",
    "104.24.0.0/14",
    "172.64.0.0/13",
    "131.0.72.0/22",
  ]
}

resource "google_compute_firewall" "allow_web" {
  name        = "silken-net-allow-web"
  network     = google_compute_network.silken_net_vpc.name
  description = "Allow HTTP/HTTPS from Cloudflare to web nodes"

  allow {
    protocol = "tcp"
    ports    = ["80", "443"]
  }

  source_ranges = local.cloudflare_ipv4
  target_tags   = ["web-nodes"]

  log_config {
    metadata = "INCLUDE_ALL_METADATA"
  }
}

# Firewall: Allow CoAP UDP (port 5683) — IoT uplink from Soldier/Queen nodes
# [PLAN 5.10] Rate limiting note: GCP VPC firewall rules don't support rate limiting natively.
# UDP DDoS amplification mitigation is handled at two levels:
#   1. Application level: CoAP daemon validates packet structure (21-byte aligned, AES-256 encrypted)
#      — invalid packets are dropped before touching Sidekiq/DB.
#   2. Kernel level: iptables hashlimit per source IP — IMPLEMENTED in the Ingress Anchor
#      startup script (compute.tf, 100 pkt/s + burst 200); see the note further below.
# Beyond that (scale past one Ingress Anchor — 06_01 ingress ladder): Cloud Armor needs an external ALB we don't run; a Rust/Go
# CoAP Ingress Proxy with built-in rate limiting is the ARCH.2 tier.
resource "google_compute_firewall" "allow_coap" {
  name        = "silken-net-allow-coap"
  network     = google_compute_network.silken_net_vpc.name
  description = "Allow CoAP UDP traffic from IoT gateways (Queen nodes) to web nodes"

  allow {
    protocol = "udp"
    ports    = ["5683"]
  }

  source_ranges = ["0.0.0.0/0"]
  target_tags   = ["web-nodes"]

  log_config {
    metadata = "INCLUDE_ALL_METADATA"
  }
}

# [PLAN 5.10] CoAP UDP DDoS mitigation — iptables rate limiting via instance startup script.
# GCP VPC firewalls don't support per-IP rate limiting for UDP, so we apply kernel-level
# rate limiting on each compute instance. This limits each source IP to 100 UDP packets/second
# on port 5683, with a burst allowance of 200 packets.
# At ~50 packets per Queen flush (1 batch = 1 UDP packet), this allows 2 flushes/second per IP
# while blocking amplification attacks.
#
# Applied via instance metadata `startup-script` in compute.tf.
# See: google_compute_instance.ingress_anchor.metadata["startup-script"] (in metadata since 2026-09-03, INF.17)

# Firewall: Allow internal communication — restricted to subnet CIDR
resource "google_compute_firewall" "allow_internal" {
  name        = "silken-net-allow-internal"
  network     = google_compute_network.silken_net_vpc.name
  description = "Allow internal communication between instances within the web subnet"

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

  source_ranges = [google_compute_subnetwork.web.ip_cidr_range]
}

# Firewall: Deny all other ingress (explicit default-deny)
resource "google_compute_firewall" "deny_all_ingress" {
  name        = "silken-net-deny-all-ingress"
  network     = google_compute_network.silken_net_vpc.name
  description = "Default deny all ingress traffic not matched by higher-priority rules"
  priority    = 65534

  deny {
    protocol = "all"
  }

  source_ranges = ["0.0.0.0/0"]

  log_config {
    metadata = "INCLUDE_ALL_METADATA"
  }
}
