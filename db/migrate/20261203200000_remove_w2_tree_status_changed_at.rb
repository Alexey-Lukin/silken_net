# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

# ⚖️ [DOC-T.131 · W2] «П4 — W2», Q3-(А) «Одна міграція» (`01_03 §4`, founder 2026-12-03): колонку
# `trees.status_changed_at` разом із колбеком-писачем `Tree#stamp_status_changed_at` народив
# SLASH-1 2026-08-26 як носій `dead_count` для розміру вироку; єдиним читачем був сервіс спалення,
# знятий тим самим комітом, тож після зрізу колонку лише писали б. Смерть дерева має власний
# серверний штамп — `maintenance_records.attested_at` у тій самій транзакції, що `declare_deceased!`.
# Ціна, названа в присуді: для `removed` і `suspended` серверного штампу моменту переходу не лишається
# (для `removed` — наближено, дата створення запису демонтажу).
#
# Значення енумів (`EwsAlert` `vandalism_breach: 2` · `slash_dispatch_failed: 16`, `NaasContract`
# `breached: 3`) — код, не схема: вони зняті в моделях із резервом номерів, міграції не потребують.
# Рядки спалення в `blockchain_transactions` з їхніми колонками лишаються до W1.
#
# `safety_assured` — та сама названа підстава, що в `RemoveW5VendorColumns` / `RemoveW3Insurance`:
# двокроковий танець стереже rolling-деплой із ЖИВИМИ даними, а canopy — у Фазі ∅
# (`terraform/posture.auto.tfvars`) і на підйомі її ПЕРЕЗАСІВАЮТЬ (`db:prepare` на свіжій базі
# вантажить `structure.sql`, тож там ця міграція не виконається взагалі); production не деплоївся.
# Біжить лише на dev-базах. CHECK-обмежень і індексів, що називали б колонку, немає (греп
# `structure.sql` 2026-12-03 — єдиний рядок, визначення колонки).
#
# Ціна даних: штампи в базі, що проганяє `up`, не повертаються.
#
# Відкат: образ, старіший за зріз W2, після `up` ламається на КОЖНІЙ зміні статусу дерева — його
# `before_save :stamp_status_changed_at` пише колонку, якої вже немає. `down` повертає колонку
# NULL-абельною й порожньою; штампів не повертає.
class RemoveW2TreeStatusChangedAt < ActiveRecord::Migration[8.1]
  def up
    safety_assured { remove_column :trees, :status_changed_at }
  end

  def down
    add_column :trees, :status_changed_at, :datetime
  end
end
