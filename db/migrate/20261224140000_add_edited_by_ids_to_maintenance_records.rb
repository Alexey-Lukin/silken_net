# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

# [E.20] Хто правив зміст запису — той другою парою очей уже не є (`MaintenanceRecord#attest!`).
# Масив, а не `last_edited_by_id`: останній редактор губить передостаннього, і адмін, що перевів
# огляд у заявку на біомасу, знову міг би її підписати, щойно автор виправить нотатку.
#
# FK масив мати не може; користувачів застосунок не видаляє (стирання — анонімізація рядка), тож
# id лишається чинним. Наявні рядки дістають порожній масив: хто їх правив, база не знає.
class AddEditedByIdsToMaintenanceRecords < ActiveRecord::Migration[8.1]
  def change
    add_column :maintenance_records, :edited_by_ids, :bigint, array: true, null: false, default: []
  end
end
