# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

# [ARCH.59 · лік 3] Частковий індекс для свіпу `AlertNotificationSweepWorker`: він ходить кожні 5 хв по
# `ews_alerts` (таблиця без ретеншну), а рядків із `notification_pending` — одиниці. Окремою міграцією,
# бо `algorithm: :concurrently` (форма `strong_migrations`, не `safety_assured`) працює лише поза
# транзакцією: збій тут лишає INVALID-індекс, але не напівдодану колонку.
class IndexEwsAlertsOnNotificationPending < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def change
    add_index :ews_alerts, :created_at, where: "notification_pending",
                                        name: "index_ews_alerts_on_created_at_notification_pending",
                                        algorithm: :concurrently, if_not_exists: true
  end
end
