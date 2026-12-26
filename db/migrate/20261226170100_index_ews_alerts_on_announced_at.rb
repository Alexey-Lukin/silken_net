# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

# [UI.22] Індекс на той самий вираз, яким сортує `EwsAlert.latest_first`; розійдуться вони — індекс мовчки не працює
# (стереже приклад «is served by its index»). На JSON його не збудувати: `text::timestamptz` залежить від налаштувань
# сесії, а індекс бере лише незмінні вирази.
class IndexEwsAlertsOnAnnouncedAt < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def change
    add_index :ews_alerts, "COALESCE(announced_at, created_at) DESC, id DESC",
              name: "index_ews_alerts_on_announced_at", algorithm: :concurrently, if_not_exists: true
  end
end
