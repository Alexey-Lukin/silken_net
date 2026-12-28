# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

# ⚖️ [FW.2, founder 2026-12-28 — зріз ECB телеметрії, крок 5в] Лоренца не рахує ніхто, тож `z_value`, `lorenz_state_*` і
# `cold_start_flag` не має хто писати, а з ними — і лист v1, який стояв на Z. Рядок телеметрії відтепер один: кадр CCM.
#
# Рядки v1 видаляємо, а не лишаємо: листа до них уже не порахувати, і диспетчер версій (`Mrv::TelemetryLeaf`) спинив би
# на них тижневий якір. Взялися вони лише з демо-сіду. ⛔ Якщо в базі є якір із листям телеметрії, міграція не робить
# нічого: зниклий рядок розвів би його субкорінь, і що з цим робити, вирішує людина.
#
# Партиції окремо не чіпаємо: `DROP COLUMN` і зміну CHECK Postgres веде з батьківської таблиці в кожну, зокрема в ті, що
# їх `PartitionMaintenanceWorker` створив після анкера. Індексів і CHECK, що називали б зняті колонки, немає.
#
# 🔴 На canopy й на локальній базі розробки усі рядки телеметрії — v1 із сіду, тож ця міграція лишає таблицю ПОРОЖНЬОЮ, а
# `db:prepare` наявної бази не досіває. Після неї — `db:seed` на чистій базі: на підйомі canopy це крок 4 рецепта
# (`06_01`), навіть якщо сквошу не було.
#
# `safety_assured` — названа підстава, не обхід: крок `ignored_columns` стереже rolling-деплой, а на canopy старі web і
# job прибирають ДО міграції (крок 2 того ж рецепта); production не деплоївся. ⚠️ З живим старим процесом того кроку не
# минати: він називає `cold_start_flag` в INSERT і падає на кожному кадрі.
#
# Відкат образу за цей коміт вимагає спершу відкату бази НОВИМ образом (`db:rollback:primary`, кроки — `06_01`): старий код читає `z_value` і після перезапуску.
# `down` повертає схему, а не дані: видалених рядків і значень у колонках немає де взяти.
class RemoveLorenzFromTelemetryLogs < ActiveRecord::Migration[8.1]
  CCM_ROW = "leaf_version = 2 AND raw_record IS NOT NULL AND octet_length(raw_record) = 30 " \
            "AND growth_points IS NOT NULL AND growth_points >= 0 AND growth_points = trunc(growth_points)"

  def up
    if select_value("SELECT EXISTS (SELECT 1 FROM ethereum_anchors WHERE leaf_count > 0)")
      raise "У базі є якір із листям телеметрії (`ethereum_anchors.leaf_count` > 0): видалення рядків v1 розвело б його " \
            "субкорені. Що робити з цими рядками, вирішує людина; міграція нічого не змінила."
    end

    safety_assured do
      execute "DELETE FROM telemetry_logs WHERE leaf_version = 1"
      remove_columns :telemetry_logs, :z_value, :lorenz_state_x, :lorenz_state_y, :lorenz_state_z, :cold_start_flag
      swap_row_shape CCM_ROW
    end
  end

  def down
    add_column :telemetry_logs, :z_value, :decimal
    add_column :telemetry_logs, :lorenz_state_x, :float
    add_column :telemetry_logs, :lorenz_state_y, :float
    add_column :telemetry_logs, :lorenz_state_z, :float
    add_column :telemetry_logs, :cold_start_flag, :boolean, default: false, null: false
    safety_assured { swap_row_shape "(leaf_version = 1 AND raw_record IS NULL) OR (#{CCM_ROW})" }
  end

  private

  def swap_row_shape(expression)
    remove_check_constraint :telemetry_logs, name: "telemetry_logs_leaf_version_shape"
    add_check_constraint :telemetry_logs, expression, name: "telemetry_logs_leaf_version_shape"
  end
end
