# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

# [UI.22] Мить, коли про тривогу СКАЗАЛИ, якщо це не народження рядка (новий вогонь у рядку незакритої старої). Доти вона
# жила текстом у `message_params`, і стрічка дашборда заради трьох рядків розбирала й сортувала всю історію тривог.
#
# Порожня за замовчуванням навмисно: «сказали тоді ж, коли записали» — правда про решту рядків, тож ні заповнення, ні
# колбека, який обминув би `insert_all`, не треба. Наявних рядків із міткою в параметрах не переносимо: писач — із
# 2026-12-24, а слоти з базою стоять від 2026-09-15 (`terraform/posture.auto.tfvars`).
class AddAnnouncedAtToEwsAlerts < ActiveRecord::Migration[8.1]
  def change
    add_column :ews_alerts, :announced_at, :datetime, if_not_exists: true
  end
end
