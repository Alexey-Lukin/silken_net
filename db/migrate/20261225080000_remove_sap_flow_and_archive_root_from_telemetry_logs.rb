# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

# ⚖️ [ARCH.102, делеговано founder-ом 2026-12-25 — `04_01 §3`] Обидві колонки не має хто писати й читати: `sap_flow` чекала
# на датчик сокоруху, якого у вузлі немає й не заплановано, `archive_root` лишилась від архів-батчу, знятого зрізом W1.
# Порожніми вони не безкоштовні: Rails називає кожну в INSERT кожного кадру, а рядок схеми читається як вимір.
#
# Партиції окремо не чіпаємо: `DROP COLUMN` на батьківській таблиці Postgres веде в кожну, зокрема в ті, що їх
# `PartitionMaintenanceWorker` створив після анкера. Індексів і CHECK-обмежень, що називали б ці колонки, немає.
#
# `safety_assured` — названа підстава, не обхід (прецедент `RemoveTreesCountFromTreeFamilies`): крок `ignored_columns`
# стереже rolling-деплой із ЖИВИМИ даними, а canopy — у Фазі ∅ (`terraform/posture.auto.tfvars`), і на підйомі її
# ПЕРЕЗАСІВАЮТЬ зі `structure.sql`, тож там ця міграція не виконається взагалі; production не деплоївся.
#
# ⚠️ З живими даними того кроку не минати. Процес, що завантажив схему до `up`, і далі називає обидві колонки в INSERT, тож
# до перезапуску падає на кожному кадрі: `PG::UndefinedColumn`. На ECB черга повторює лише батч, з якого ще не ліг жоден
# рядок, тож решта кадрів батча, який `up` застав посередині, губиться (`TelemetryUnpackerService#perform`, «Стеля»).
#
# Відкат образу `down` не потребує: код після W1 цих колонок не називає.
class RemoveSapFlowAndArchiveRootFromTelemetryLogs < ActiveRecord::Migration[8.1]
  def up
    safety_assured { remove_columns :telemetry_logs, :sap_flow, :archive_root }
  end

  def down
    add_column :telemetry_logs, :sap_flow, :decimal
    add_column :telemetry_logs, :archive_root, :string, limit: 64
  end
end
