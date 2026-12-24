# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

# [ARCH.59] Частковий індекс для `EcosystemHealingSweepWorker`: він ходить кожні 5 хв по таблиці без
# ретеншну, а рядків із `healing_pending` — одиниці.
class IndexMaintenanceRecordsOnHealingPending < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def change
    add_index :maintenance_records, :updated_at, where: "healing_pending",
                                                 name: "index_maintenance_records_on_updated_at_healing_pending",
                                                 algorithm: :concurrently, if_not_exists: true
  end
end
