# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

# [UI.18] Ключ подання: за ним `maintenance_records#create` упізнає повтор того самого натискання чи
# запиту й віддає вже наявний запис. Живе в рядку, а не в кеші: кеш дізнавався про ключ лише після
# відповіді й забував його за добу. SHA-256, бо сам ключ — довільний рядок клієнта, а індекс Postgres
# довгого не бере.
#
# Порожній — у машинних записів (провізія, завод) і наявних рядків: унікальність порожніх не порівнює.
#
# Поза транзакцією, бо `concurrently` інакше не вміє. Перерваний прогін просто повторюється: готове пропустить
# `if_not_exists`, а недобудований індекс знесе й збудує наново StrongMigrations (`remove_invalid_indexes`).
class AddSubmissionKeyToMaintenanceRecords < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def change
    add_column :maintenance_records, :submission_key, :string, limit: 64, if_not_exists: true
    add_index :maintenance_records, %i[user_id submission_key], unique: true, algorithm: :concurrently, if_not_exists: true
  end
end
