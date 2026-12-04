# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

# = =====================================================================
# 🏛️  GOVERNANCE — Production-safe bootstrap
# ⛔ NOT the DAO, despite the namespace: this is the production bootstrap of OPS.38
#    (money-audit actor `oracle_executioner`, the first TreeFamily), run by
#    `.kamal/hooks/post-deploy` on EVERY deploy. The on-chain DAO left with block W4
#    (01_03 §4 ⊕ «П4 — W4», 2026-12-03); the two Dynamic Tax parameters this file used to
#    UPSERT (`governance:seed_parameters`) left with block W1 (⊕ «П4 — W1», 2026-12-04).
#    Deleting this file «with the governance code» breaks every `kamal deploy`.
# = =====================================================================
# Rationale: db/seeds.rb is destructive (delete_all + reseed) and intended
# only for development/test bootstrapping. Production must NOT call it
# under any circumstance.
#
# Wiring (2026-09-03, OPS.38): `.kamal/hooks/post-deploy` runs `governance:bootstrap` in a
# one-off `web`-role container after EVERY `kamal deploy` (both slots).
#   * Automatic: `.kamal/hooks/post-deploy` → `bin/rails governance:bootstrap`
#   * Manual recovery:            `bundle exec rake governance:bootstrap`
namespace :governance do
  # [OPS.38] The production bootstrap COMPOSITION — everything an empty database needs before
  # the pipelines run, minus what is a founder decision. Slot-agnostic and idempotent by
  # construction (find_or_create / UPSERT), so the post-deploy hook may re-run it after every
  # deploy and after a half-failed `db:prepare` (NOT atomic — 06_06 §5.6) without duplicating.
  #   1. `oracle_executioner` — the system audit actor. This row is the loudest SILENT dependency
  #      in the tree: `Auditable#record_audit_trail!` returns early (WARN) when it is absent, so
  #      every system-initiated privileged action would run without a tamper-evident trail. Never
  #      updated once present (a rotated password or role is an operator act, not ours).
  #   2. `TreeFamily` — the species of the FIRST real deployment (⚖️ 2026-09-03, delegated; the
  #      ground was already canon): 01_01 §6 Stage 4 = Черкаський бір, the anchor is tuned to
  #      *Pinus sylvestris* and oak is a separate SKU, so the first roster is ONE family. Its
  #      NUMBERS are declared PROVISIONAL in the row itself (`biological_properties.provenance`),
  #      because the calibration protocol (05_05 §8) has not run: `fire_resistance_rating` is the
  #      platform fire threshold (60 °C, AlertDispatchService#fire_limit); the sequestration
  #      coefficient left with the wallet (W1). A species carries no Lorenz band (FW.66): the device
  #      judges status by its factory band. Never updated once present: numbers the operator
  #      calibrated are theirs (same rule as the actor above).
  desc "Production bootstrap composition (OPS.38): oracle_executioner + the first TreeFamily; idempotent"
  task bootstrap: :environment do
    oracle = User.find_or_create_by!(email_address: User::ORACLE_EXECUTIONER_EMAIL) do |u|
      u.first_name = "Oracle"
      u.last_name  = "Executioner"
      u.role       = :super_admin
      u.password   = SecureRandom.hex(32)
    end
    actor_state = oracle.previously_new_record? ? "created" : "present"

    first_family = {
      name: "Сосна звичайна", scientific_name: "Pinus sylvestris",
      biological_properties: {
        "fire_resistance_rating" => 60,
        "provenance" => "provisional — 00_07 OPS.38 ⚖️ 2026-09-03: calibration protocol 05_05 §8 not yet run; " \
                        "fire_resistance_rating = platform fire threshold"
      }
    }
    family = TreeFamily.find_or_create_by!(scientific_name: first_family[:scientific_name]) do |f|
      f.assign_attributes(first_family)
    end
    family_state = family.previously_new_record? ? "created" : "present"

    puts "[governance:bootstrap] oracle_executioner=#{actor_state} first_family=#{family_state} " \
         "tree_families=#{TreeFamily.count} slot=#{SilkenNet::DeploymentSlot.current}"
  end
end
