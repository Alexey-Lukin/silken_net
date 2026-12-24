# SPDX-License-Identifier: AGPL-3.0-or-later
terraform {
  # [OPS.21] ⛔ Обидві межі мусять дорівнювати ТОМУ, ЩО ПРОГНАНО — доти брехали
  # обидві: верх `>=` заявляв підтримку мажора 2, якого в апстріма не існує
  # (перевірено прогоном по релізах І по git-тегах, нуль `v2*`), а підлога
  # обіцяла десяток мінорів, яких жодна смуга не бачила. Джерело істини для
  # мінора — точний пін кроку `Setup Terraform` у `ci.yml`; сюди його НЕ
  # копіюємо, інакше цей коментар почне брехати з першого ж бампу.
  # Рухаючи пін — рухай і цю межу.
  required_version = "~> 1.15"

  required_providers {
    google = {
      source  = "hashicorp/google"
      version = "~> 8.0"
    }
  }

  backend "gcs" {
    bucket = "silken-net-terraform-state"
    prefix = "terraform/state"
  }
}

provider "google" {
  project = var.project_id
  region  = var.region

  # 🔴 Потрібно для [OPS.11]-бюджету, і саме при LOCAL ADC (наша модель: apply
  # founder-local, INF.22). `billingbudgets.googleapis.com` вимагає quota-project у
  # заголовку; user-креденшел його не надсилає сам, тож перший apply дав
  # «403 … requires a quota project, which is not set by default» — при тому що ADC
  # quota_project_id УЖЕ несе. Тобто ламався не креденшел, а те, що провайдер його не
  # переслав. Виміряно 2026-08-31.
  user_project_override = true
  billing_project       = var.project_id
}

# Enable required GCP APIs
resource "google_project_service" "compute" {
  service            = "compute.googleapis.com"
  disable_on_destroy = false
}

resource "google_project_service" "sqladmin" {
  service            = "sqladmin.googleapis.com"
  disable_on_destroy = false
}

resource "google_project_service" "artifactregistry" {
  service            = "artifactregistry.googleapis.com"
  disable_on_destroy = false
}

resource "google_project_service" "servicenetworking" {
  service            = "servicenetworking.googleapis.com"
  disable_on_destroy = false
}

resource "google_project_service" "logging" {
  service            = "logging.googleapis.com"
  disable_on_destroy = false
}

resource "google_project_service" "monitoring" {
  service            = "monitoring.googleapis.com"
  disable_on_destroy = false
}

# Artifact Registry for Docker images
resource "google_artifact_registry_repository" "silken_net" {
  location      = var.region
  repository_id = "silken-net"
  format        = "DOCKER"
  description   = "Docker images for Silken Net application"

  cleanup_policy_dry_run = false
  cleanup_policies {
    id     = "keep-latest-10"
    action = "KEEP"
    most_recent_versions {
      keep_count = 10
    }
  }
  cleanup_policies {
    id     = "delete-old-images"
    action = "DELETE"
    condition {
      older_than = "2592000s"
    }
  }

  depends_on = [google_project_service.artifactregistry]
}

# ============================================================================
# Logging Cost Control (The Bill Shield)
# ============================================================================
# GCP Cloud Logging charges per ingested GB. Millions of INFO-level logs from
# telemetry processing, health checks, and background jobs can cost more than
# the entire infrastructure. Exclude the VMs' INFO and DEBUG from ingestion.
# 🔑 Саме журнали VM, не всього проєкту: Postgres, фаєрвол, потоки й NAT пишуть нижче
# WARNING рівно те, заради чого їх увімкнено в database.tf і vpc.tf. Ціна: мережеві платні
# двічі, за генерацію і за зберігання, а відкидання знімає лише друге. Обидві половини
# потоків ріже рідша вибірка в vpc.tf.

resource "google_logging_project_exclusion" "exclude_info_logs" {
  name        = "silken-net-exclude-info-debug"
  description = "Logs of the VMs below WARNING are not ingested; Cloud SQL, firewall, flow and NAT logs are."
  filter      = "resource.type=\"gce_instance\" AND severity < WARNING"
}
