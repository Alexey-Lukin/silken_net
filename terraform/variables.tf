# SPDX-License-Identifier: AGPL-3.0-or-later
variable "project_id" {
  description = "GCP project ID"
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{4,28}[a-z0-9]$", var.project_id))
    error_message = "Project ID must be 6-30 characters, lowercase letters, digits, and hyphens."
  }
}

# ⚠️ NOT a free default — this value is pinned by something terraform does not manage.
# Our Upstash Redis lives OUTSIDE this state (one instance per deploy slot), and its region is
# chosen at CREATION and never again: Upstash offers read-replicas for a live instance but no
# way to move a PRIMARY. `silkennet-canopy` was therefore created in GCP `europe-west1` to be
# same-region with Cloud SQL, and the production instance is to be created there for the same
# reason (it is still pending — Upstash Free allows exactly one instance per account; see
# `00_07` Фаза −1). Changing this variable does not "move the stack": it silently splits it
# across regions and puts a cross-region RTT on every Rack::Attack throttle check (the hot
# path). Nothing goes red — the ceiling is recorded in `config/initializers/rack_attack.rb`.
# ⛔ І в наявному стані його не міняють узагалі: ключі boot-дисків привʼязані до регіону й
# несуть `prevent_destroy`, Cloud SQL пішов би під заміну разом із бекапами, а сам стан лежить
# у бакеті того ж регіону. Переїзд — новий стан: docs/06_06 §5.3.
variable "region" {
  description = "GCP region for all resources"
  type        = string
  default     = "europe-west1"
}

variable "zone" {
  description = "GCP zone for compute instances"
  type        = string
  # -d, бо -b і -c ОБИДВІ віддали «does not have enough resources» на e2-standard-2 під час
  # першого живого apply 2026-08-31. ⚠️ Ємність зони ТРАНЗІЄНТНА — це найсвіжіший вимір, а не
  # інваріант; переїжджаючи в іншу зону, перевір, чи вона тягне e2-standard-2, і памʼятай, що
  # помилка приходить аж на створенні VM, коли решта ресурсів уже є.
  default = "europe-west1-d"
}

# -----------------------------------------------------------------------------
# Database
# -----------------------------------------------------------------------------

variable "db_password" {
  description = "Cloud SQL database password"
  type        = string
  sensitive   = true

  validation {
    condition     = length(var.db_password) >= 16
    error_message = "Database password must be at least 16 characters."
  }
}

variable "db_tier" {
  description = "Cloud SQL machine tier"
  type        = string
  default     = "db-custom-2-7680"
}

variable "db_availability_type" {
  description = "Cloud SQL availability: ZONAL (single zone) or REGIONAL (HA with automatic failover)"
  type        = string
  default     = "REGIONAL"

  validation {
    condition     = contains(["ZONAL", "REGIONAL"], var.db_availability_type)
    error_message = "Must be ZONAL or REGIONAL."
  }
}

variable "db_disk_size_gb" {
  description = "Initial Cloud SQL disk size in GB (autoresize is enabled)"
  type        = number
  default     = 50

  validation {
    condition     = var.db_disk_size_gb >= 20
    error_message = "Disk size must be at least 20 GB."
  }
}

variable "db_max_connections" {
  description = "PostgreSQL max_connections — must exceed sum of all pool sizes across all Puma workers, Sidekiq processes, and the anchor coap daemon"
  type        = string
  default     = "400"
}

# 💰 DUTY-CYCLE осі [⚖️ founder 2026-08-31]. Pre-fleet стек не має обовʼязку бути
# піднятим: Фази 3-5 доводять ШЛЯХ, а не обслуговують трафік. Зупинка знімає компʼют
# (виміряно $145/міс 2026-09-01 → ~$20 диски+IP+KMS) і НЕ втрачає нічого — дані, бекапи й
# deletion_protection лишаються на місці.
#
# 🔴 Чому ЗМІННІ, а не клік у консолі: обидва поля в схемі провайдера `optional` і НЕ
# `computed`, тож позаоблікова зупинка ризикує читатись як ДРЕЙФ — а `Ops · TF Drift`
# робить weekly `plan` з рефрешем і став би ЩОТИЖНЯ ЧЕРВОНИМ. Рівно цю форму [INF.22]
# уже відхилив іменно: «гейт, який привчають гортати». Через змінну зупинка є
# ЗАПИСАНИМ рішенням, дрейфу нема за побудовою, а повернення коштує те саме значення.
# ⛔ Дефолти тут always-on: забутий прапорець лягає на БЕЗПЕЧНИЙ бік.
variable "db_activation_policy" {
  description = "Cloud SQL run state: ALWAYS (running) or NEVER (stopped — compute unbilled, storage kept)"
  type        = string
  default     = "ALWAYS"

  validation {
    condition     = contains(["ALWAYS", "NEVER"], var.db_activation_policy)
    error_message = "db_activation_policy must be ALWAYS or NEVER."
  }
}

variable "compute_desired_status" {
  description = "VM run state (both instances): RUNNING or TERMINATED (stopped — vCPU/RAM unbilled, disks kept)"
  type        = string
  default     = "RUNNING"

  validation {
    condition     = contains(["RUNNING", "TERMINATED"], var.compute_desired_status)
    error_message = "compute_desired_status must be RUNNING or TERMINATED."
  }
}

# ⏳ Строк повернення зупинки (амана, 00_05 §7): пауза без строку стає майном — і тишею, бо
# червоний деплой у зупинену VM був єдиним нагадуванням, що стек стоїть. Terraform цю змінну
# НЕ споживає: її читають гарди постави ОБОХ deploy-воркфлоу (кроки `decide` у
# .github/workflows/deploy.yml і .github/workflows/deploy-production.yml) — і лише у формі,
# яку приймає валідація нижче: дата іншої форми для гарда — відсутня дата.
# ⛔ Дефолт порожній — і це БЕЗПЕЧНИЙ бік: без дати пропуску немає, червоне лишається гучним.
variable "duty_cycle_review_by" {
  description = "Phase-zero review date (YYYY-MM-DD). While compute_desired_status is TERMINATED, both deploy workflows (canopy and production) skip ONLY before this date; after it (or when empty) the deploy runs and fails loudly, forcing a re-ask. Read by CI, not by any resource."
  type        = string
  default     = ""

  validation {
    condition     = var.duty_cycle_review_by == "" || can(regex("^[0-9]{4}-[0-9]{2}-[0-9]{2}$", var.duty_cycle_review_by))
    error_message = "duty_cycle_review_by must be empty or a YYYY-MM-DD date."
  }
}

variable "db_read_replica_count" {
  description = "Number of Cloud SQL read replicas (0 to disable)"
  type        = number
  default     = 0

  validation {
    condition     = var.db_read_replica_count >= 0 && var.db_read_replica_count <= 5
    error_message = "Read replica count must be between 0 and 5."
  }
}

variable "enable_deletion_protection" {
  description = "Enable deletion protection on Cloud SQL and read replicas"
  type        = bool
  default     = true
}

# -----------------------------------------------------------------------------
# SSH & Network Access
# -----------------------------------------------------------------------------

# INF.20 (в): admin SSH rides the IAP tunnel + OS Login — metadata ssh-keys are NOT
# used (enable-oslogin=TRUE ignores them; the old ssh_public_key/ssh_user vars were
# dead — consumed by nothing). Members here get osAdminLogin (sudo) + IAP tunnel access.
variable "iap_admin_members" {
  description = "IAM members allowed to SSH into the Ingress Anchor via IAP with sudo (e.g. [\"user:founder@example.com\"])"
  type        = list(string)
  default     = []
}

# [INF.21] CoAP-daemon image on the Ingress Anchor. Pin to an immutable tag for any
# real bring-up: `sha-<7 hex>`, the one tag mirror-ghcr puts on EVERY image it builds.
# `:latest` moves under you on VM reboot/restart and has no rollback target, so the
# validation below refuses it and the default is not a real tag.
# ⛔ Версією релізу не пінити: «v» дзеркало з тега знімає, а на реліз від бота не біжить
# зовсім (docs/06_07 §1) — такий пін мовчав би аж до `docker pull` на анкері.
variable "coap_daemon_image" {
  description = "Container image for the Anchor coap-daemon systemd unit (pin sha-<7 hex>)"
  type        = string
  # [INF.21] fail-closed: PIN_ME is NOT a real tag → forgetting to pin fails LOUD (docker pull
  # errors) instead of the systemd unit silently riding mutable :latest across VM reboots.
  default = "ghcr.io/alexey-lukin/silken_net:PIN_ME"
  validation {
    condition     = can(regex(":(sha-[0-9a-f]{7}|PIN_ME)$", var.coap_daemon_image))
    error_message = "Pin the immutable sha-<7 hex> tag mirror-ghcr puts on every image: never :latest (mutable tag = no rollback, non-reproducible deploy), never a release version (INF.21)."
  }
}

# Optional DIRECT ssh (bypassing IAP) — normally stays []: the canonical admin path
# is the IAP tunnel (allow_iap_ssh is unconditional). Fill only for a break-glass
# direct-CIDR window.
variable "ssh_source_ranges" {
  description = "CIDR ranges allowed to SSH into web nodes directly (IAP is the normal path; leave [])"
  type        = list(string)
  default     = []

  validation {
    condition     = length(var.ssh_source_ranges) == 0 || !contains(var.ssh_source_ranges, "0.0.0.0/0")
    error_message = "ssh_source_ranges must not include 0.0.0.0/0 (open to the world). Restrict to VPN/office CIDR. Example: [\"203.0.113.0/24\"]"
  }
}

# -----------------------------------------------------------------------------
# FinOps (OPS.11)
# -----------------------------------------------------------------------------

# Empty = billing budget not managed here (count-guard, billing.tf). Once set,
# mirror the value into the GitHub secret GCP_BILLING_ACCOUNT_ID — its one consumer
# is the weekly terraform_drift.yml, whose `plan` would otherwise show the budget as
# a resource to remove (noise in the report, not a teardown). ⚠️ Not "a CI apply
# destroys the budget", which is what this comment said until 2026-08-31: [INF.22]
# removed the `terraform` job from both deploy workflows — CI only ever plans now.
variable "billing_account_id" {
  description = "GCP billing account id (XXXXXX-XXXXXX-XXXXXX) for the [OPS.11] budget guard; empty disables"
  type        = string
  default     = ""
}

variable "billing_budget_usd" {
  description = "Monthly budget ceiling in USD — thresholds alert at 50/90/100% + forecasted-100% (operator-tuned). ⚠️ The default below is a FLOOR for an empty project, not a sizing for this fleet: the live estate (e2-standard-2 + e2-small + Cloud SQL) was measured at ~$133/mo on 2026-09-03, so 100 would burn all four thresholds monthly. (TWO run-rate figures are live and BOTH are true of different windows — $4.37/day from the Sep 1-2 invoice SKU split vs $4.80/day point-measured 2026-09-01; reconciled in docs/06_01 §DEPLOY-DAY Фаза ∅, do not quote them as one number.) The effective value is ratified in posture.auto.tfvars (300, OPS.37) and auto-loads over this."
  type        = number
  default     = 100
}

# -----------------------------------------------------------------------------
# Workload Identity Federation (INF.22) — keyless CI → GCP
# -----------------------------------------------------------------------------

# GitHub owner/repo whose Actions workflows may impersonate the deploy SA via WIF
# (wif.tf). Case-insensitive: the OIDC claim preserves GitHub's stored mixed case,
# so both the provider condition and the SA binding lowercase it. Change only if the
# repo is renamed/transferred.
variable "github_repository" {
  description = "GitHub owner/repo allowed to impersonate the deploy SA via WIF (case-insensitive)"
  type        = string
  default     = "Alexey-Lukin/silken_net"

  validation {
    condition     = can(regex("^[^/]+/[^/]+$", var.github_repository))
    error_message = "Must be in owner/repo form (e.g. Alexey-Lukin/silken_net)."
  }
}

# [SEC.17] Oracle signing keys (silken-sign-ew1) are created only when this is
# true — the custody move to Cloud KMS was a founder-local, pre-mainnet act
# (00_07 SEC.17; docs/06_04 §5.5). Default false = `plan` no-op.
# ⊕ [DOC-T.131 · W1] SEC.17 is archived and §5.5 is a tombstone: the minter these keys
# were for left with the Polygon mint, so no code consumes them (06_04 §5.6: rent).
variable "enable_oracle_signing_keys" {
  description = "Create the silken-sign-ew1 keyring with the oracle-minter/oracle-slasher HSM secp256k1 keys (SEC.17)"
  type        = bool
  default     = false
}
