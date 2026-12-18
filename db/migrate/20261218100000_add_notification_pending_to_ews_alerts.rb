# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

# [ARCH.59 · лік 3] Стійка постановка сповіщення алерту без `reliable_push` Pro (DOC-R.10, ⚖️ 2026-12-17).
# `notification_pending` — мітка «сповіщення ще не поставлено в чергу»: `EwsAlert#dispatch_notifications!`
# знімає її лише ПІСЛЯ успішного `perform_async`, а `AlertNotificationSweepWorker` ставить у чергу ті
# активні алерти, де вона лишилась (збій Redis у мить створення, смерть процесу між комітом і колбеком).
#
# Дефолт міняється ДРУГИМ кроком, і це несуче: колонка народжується з `false`, тож наявні алерти
# (до цієї міграції сповіщення вже ставились) свіпом не підхоплюються й листів про давні тривоги не
# буде; новим рядкам дефолт бази — `true`, тож і запис повз колбеки (`insert_all`) свіп бачить — а
# отже майбутній масовий писач (імпорт із давнім `created_at`) мусить писати `false` явно, інакше
# свіп розішле листи про весь імпорт. Жодного UPDATE даних (data-зміни в міграціях заборонені — анкер).
#
# ⚠️ Порядок деплою: дефолт `true` набуває чинності разом із міграцією, а мітку знімає лише НОВИЙ код —
# тож процес зі старим кодом над мігрованою схемою (вікно rolling-деплою, `kamal rollback` після цієї
# міграції) створює алерти з міткою, яку ніхто не зніме, і свіп пошле по них другий лист. Сьогодні
# шкоди немає: production не деплоївся, а canopy на підйомі перезасівають (`db:prepare` вантажить
# `structure.sql`). На слоті з даними й живими старими процесами — дефолт `true` окремою міграцією
# ПІСЛЯ деплою коду.
#
# Індекс — окремою міграцією (`…_index_ews_alerts_on_notification_pending`): `concurrently` вимагає
# роботи поза транзакцією, а ця лишається атомарною.
class AddNotificationPendingToEwsAlerts < ActiveRecord::Migration[8.1]
  def change
    add_column :ews_alerts, :notification_pending, :boolean, default: false, null: false
    change_column_default :ews_alerts, :notification_pending, from: false, to: true
  end
end
