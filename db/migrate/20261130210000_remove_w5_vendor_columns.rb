# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

# ⚖️ [DOC-T.131 · W5] «П4 — W5», Р1 (А) «Джерело вирішує» (`01_03 §4`): одна міграція знімає колонки
# ПЕРШОГО списку — ті, чиїми читачами були лише зняті постачальники W5 або UI/API, що показували
# написане ними. Писачі пішли зрізами W5: peaq (`trees.peaq_did`), Solana (`*.solana_public_address`
# — писача не було ніколи), Hadron (`naas_contracts.hadron_asset_id`), Puro (заявка CORC на
# `maintenance_records`), Filecoin (архівна нога `audit_logs`). Другий список — колонки, які читає
# код мінту (`hadron_kyc_status`, `peaq_did_compromised`, PATH 1 на `telemetry_logs`, архів-батч) —
# лишається до W1.
#
# `safety_assured` — названа підстава, не обхід (прецеденти `RemoveFw8ThresholdColumns`,
# `RemoveMoneySumsFromEthereumAnchors`): двокроковий танець стереже rolling-деплой із ЖИВИМИ даними, а
# canopy — у Фазі ∅ (`terraform/posture.auto.tfvars`: compute TERMINATED, база NEVER) і на підйомі її
# ПЕРЕЗАСІВАЮТЬ (шапка анкера, «ЦІНА»): `db:prepare` на свіжій базі вантажить `structure.sql`, тож на
# canopy ця міграція не виконається взагалі; production не деплоївся. Біжить лише на dev-базах.
# CHECK-обмежень на цих колонках немає (греп `structure.sql` 2026-11-30); чотири індекси —
# `index_trees_on_peaq_did`, `index_trees_pending_peaq_did`, `index_naas_contracts_on_hadron_asset_id`,
# `index_audit_logs_pending_archive` — Postgres зносить разом із колонками.
#
# Ціна даних: значення цих колонок у базі, що проганяє `up`, не повертаються. На canopy в
# `audit_logs.ipfs_cid` 423 CID (вимір 2026-09-07) — їх стирає вже перезасів, не ця міграція; звʼязок
# рядок → CID відновлюваний за іменем піна `silkennet-audit-<id>`, доки живий акаунт Pinata
# (👤-нога «кінець кампанії» DOC-T.131). Три рядки `SystemParameter` W5 (`oracle_min_balance_sol` ·
# `oracle_min_balance_celo` · `solana_batch_threshold_usdc`) — ДАНІ, тож не тут: сіди їх більше не
# створюють, а наявні рядки інертні (читача немає).
#
# Відкат: образ, старіший за зріз W5, після `up` ламається на записі — старий `AuditLogWorker` передає
# `archive_requested_at` у `AuditLog.create!` (`ActiveModel::UnknownAttributeError` минає його
# `rescue RecordInvalid`, тож кожен запис аудиту вмирає після ретраїв), старі воркери peaq читають і
# пишуть `peaq_did`. `down` повертає колонки NULL-абельними з їхніми індексами; дані не повертає.
class RemoveW5VendorColumns < ActiveRecord::Migration[8.1]
  def up
    safety_assured do
      remove_column :trees, :peaq_did
      remove_column :wallets, :solana_public_address
      remove_column :organizations, :solana_public_address
      remove_column :naas_contracts, :hadron_asset_id
      remove_column :maintenance_records, :biomass_passport_status
      remove_column :maintenance_records, :biomass_passport_tx_hash
      remove_column :maintenance_records, :puro_earth_corc_ref
      remove_column :audit_logs, :ipfs_cid
      remove_column :audit_logs, :archive_requested_at
    end
  end

  def down
    add_column :trees, :peaq_did, :string
    add_column :wallets, :solana_public_address, :string
    add_column :organizations, :solana_public_address, :string
    add_column :naas_contracts, :hadron_asset_id, :string
    add_column :maintenance_records, :biomass_passport_status, :string
    add_column :maintenance_records, :biomass_passport_tx_hash, :string
    add_column :maintenance_records, :puro_earth_corc_ref, :string
    add_column :audit_logs, :ipfs_cid, :string
    add_column :audit_logs, :archive_requested_at, :datetime

    # Шлях відкату на щойно додані ПОРОЖНІ колонки: блокування запису на мить побудови
    # індексу тут нічого не коштує, а `algorithm: :concurrently` вимагав би розірвати
    # транзакцію міграції заради шляху, який має лише повернути форму.
    safety_assured do
      add_index :trees, :peaq_did, unique: true, name: "index_trees_on_peaq_did"
      add_index :trees, :id, where: "peaq_did IS NULL", name: "index_trees_pending_peaq_did"
      add_index :naas_contracts, :hadron_asset_id, name: "index_naas_contracts_on_hadron_asset_id"
      add_index :audit_logs, :archive_requested_at,
                where: "archive_requested_at IS NOT NULL AND ipfs_cid IS NULL",
                name: "index_audit_logs_pending_archive"
    end
  end
end
