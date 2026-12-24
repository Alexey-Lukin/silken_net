# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

# [ARCH.59] Унікальність «один звіт на обʼєкт на добу на джерело» мусить бачити й порожнє джерело: генератор пише
# саме такі рядки, а звичайний unique-індекс NULL-ів не зводить. Доти два паралельні проходи однієї доби (повтор із
# DeadSet поруч із плановим) лягали обидва, і дерево важило в середньому кластера вдвічі. Тепер другий дістає
# відмову бази, а повтор чанка переписує добу начисто.
class MakeAiInsightsUniqueReportSeeNullSource < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  COLUMNS = %i[analyzable_type analyzable_id target_date insight_type model_source].freeze
  INDEX_NAME = "idx_ai_insights_unique_report"

  def up
    # Дублі, що вже лягли: лишається новіший, як і після послідовного повтору. `safety_assured` тут — названа
    # підстава, не обхід: рядок на дерево на добу, а чіпаються лише повтори.
    safety_assured do
      execute <<~SQL.squish
        DELETE FROM ai_insights older USING ai_insights newer
        WHERE older.id < newer.id
          AND older.model_source IS NULL AND newer.model_source IS NULL
          AND older.analyzable_type = newer.analyzable_type AND older.analyzable_id = newer.analyzable_id
          AND older.target_date = newer.target_date AND older.insight_type = newer.insight_type
      SQL
    end
    replace_index(nulls_not_distinct: true)
  end

  def down
    replace_index(nulls_not_distinct: false)
  end

  private

  def replace_index(nulls_not_distinct:)
    remove_index :ai_insights, name: INDEX_NAME, algorithm: :concurrently, if_exists: true
    add_index :ai_insights, COLUMNS, unique: true, nulls_not_distinct: nulls_not_distinct, name: INDEX_NAME,
                                     algorithm: :concurrently
  end
end
