# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

# [ARCH.59] Стійка постановка зцілення — та сама форма, що `ews_alerts.notification_pending`.
# Мітку «воркера ще не поставлено» ставить `MaintenanceRecord` у тій самій транзакції, що й запис (на
# створенні та на правці дії, цілі чи тривоги), а знімає лише успішний `perform_async`; рядки, де вона
# лишилась (збій Redis, смерть процесу між комітом і колбеком), доганяє `EcosystemHealingSweepWorker`.
#
# Дефолт `false`, на відміну від сусіда: запис повз модель (`insert_all`, імпорт історії) зцілення не
# просить — інакше свіп зняв би з флоту дерева за давніми «Демонтажами». З тієї ж причини нічого не
# станеться й з наявними рядками.
#
# Індекс — окремою міграцією: `concurrently` вимагає роботи поза транзакцією.
class AddHealingPendingToMaintenanceRecords < ActiveRecord::Migration[8.1]
  def change
    add_column :maintenance_records, :healing_pending, :boolean, null: false, default: false
  end
end
