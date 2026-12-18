# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

# [ARCH.59 · лік 3] Стійка постановка сповіщення алерту без `reliable_push` Pro (DOC-R.10, ⚖️ 2026-12-17).
# `notification_pending` — мітка «сповіщення ще не поставлено в чергу»: `EwsAlert#dispatch_notifications!`
# знімає її лише ПІСЛЯ успішного `perform_async`, а `AlertNotificationSweepWorker` ставить у чергу ті
# активні алерти, де вона лишилась (збій Redis у мить створення, смерть процесу між комітом і колбеком).
#
# Дефолт міняється ДРУГИМ кроком, і це несуче: колонка народжується з `false`, тож наявні алерти
# (до цієї міграції сповіщення вже ставились) свіпом не підхоплюються й листів про давні тривоги не
# буде; новим рядкам дефолт бази — `true`, тож навіть запис повз колбеки (`insert_all`) лишиться
# видимим для свіпу. Жодного UPDATE даних (data-зміни в міграціях заборонені — анкер).
#
# Частковий індекс: свіп ходить кожні 5 хв по таблиці без ретеншну, а рядків із міткою — одиниці;
# `concurrently` (і тому `disable_ddl_transaction!`) — форма `strong_migrations`, не `safety_assured`.
class AddNotificationPendingToEwsAlerts < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def change
    add_column :ews_alerts, :notification_pending, :boolean, default: false, null: false
    change_column_default :ews_alerts, :notification_pending, from: false, to: true
    add_index :ews_alerts, :created_at, where: "notification_pending",
                                        name: "index_ews_alerts_on_created_at_notification_pending",
                                        algorithm: :concurrently
  end
end
