# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

# [UI.22] Порожній стан гем AASM читав як початковий — після кожного завантаження, у кожному рядку. Перевірку знято
# (`config/initializers/aasm.rb`), тож порожнім йому не дає бути база. `gateways.state` і `provisioning_sessions.state`
# такі вже були.
#
# Дефолту свідомо НЕ додано там, де його немає (`ews_alerts.status`, `actuators.state`): новому запису початковий стан
# дає AASM, а дефолт колонки зробив би його «незміненим» — `saved_change_to_status?` на створенні мовчав би.
#
# Звідки порожнеча береться: `update_all(status: :назва_якої_немає)` Rails пише порожнім і не скаржиться, а хук потім
# читав її як початковий стан. У застосунку такого писача немає; був один приклад у спеках, і впав він саме тут.
# Тому рядок із порожнім станом, якщо він десь є, валить `validate_check_constraint` із назвою обмеження: заповнити
# його нулем означало б сховати, хто його написав.
#
# Поза транзакцією: перевірка наявних рядків іде без замка на запис, а вже перевірене обмеження дає `SET NOT NULL` не
# читати таблицю вдруге. Перерваний прогін повторюється: обмеження шукаємо за самим іменем, бо `if_not_exists` разом із
# `validate: false` уже чинного не впізнає, і повтор падав би на дублі імені щостарту контейнера.
class ForbidEmptyStates < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  COLUMNS = { trees: :status, ews_alerts: :status, actuators: :state, actuator_commands: :status }.freeze

  def up
    COLUMNS.each do |table, column|
      name = "#{table}_#{column}_present"
      unless check_constraint_exists?(table, name: name)
        add_check_constraint table, "#{column} IS NOT NULL", name: name, validate: false
      end
      validate_check_constraint table, name: name
      change_column_null table, column, false
      remove_check_constraint table, name: name
    end
  end

  def down
    COLUMNS.each { |table, column| change_column_null table, column, true }
  end
end
