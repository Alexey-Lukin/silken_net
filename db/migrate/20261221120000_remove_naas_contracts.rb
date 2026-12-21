# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

# ⚖️ [ARCH.123] «П4 — договір NaaS» Р1 «Зрізати блоком» (founder 2026-12-20, `01_03 §4`): таблиця
# `naas_contracts` іде однією міграцією разом із моделлю, контролером, політикою, сервісом
# розірвання й UI. Писач — `NaasContract` (знятий тим самим комітом); вхідних FK на таблицю немає
# (греп `structure.sql` 2026-12-21), PK, три індекси й два вихідні FK (`organizations`, `clusters`)
# Postgres зносить разом із таблицею. Лишається, позначене: рядки `audit_logs` з
# `auditable_type = 'NaasContract'` і дією `naas_contract_to_*` — поліморфний тип є рядком, ланцюг
# хешує рядок, читача `.auditable` на довільному рядку журналу немає, а бейдж дії рендерить родину
# переходів далі (як `blockchain_tx_to_` після W1).
#
# `safety_assured` — та сама названа підстава, що в `RemoveW3Insurance`: двокроковий танець стереже
# rolling-деплой із ЖИВИМИ даними, а canopy — у Фазі ∅ (`terraform/posture.auto.tfvars`) і на підйомі
# її ПЕРЕЗАСІВАЮТЬ (`db:prepare` на свіжій базі вантажить `structure.sql`, тож там ця міграція не
# виконається взагалі); production не деплоївся. Біжить лише на dev-базах.
#
# Ціна даних: договори в базі, що проганяє `up`, не повертаються. Сіди засівали два — їх стирає
# перезасів, не ця міграція.
#
# Відкат: образ, старіший за зріз, після `up` ламається — він запитує `naas_contracts` зі сторінки
# кластера, реєстру організацій і звіту. `down` повертає таблицю ПОРОЖНЬОЮ, з її індексами й FK;
# дані не повертає.
class RemoveNaasContracts < ActiveRecord::Migration[8.1]
  def up
    safety_assured { drop_table :naas_contracts }
  end

  def down
    create_table :naas_contracts do |t|
      t.references :organization, null: false, foreign_key: true, index: true
      t.references :cluster, null: false, foreign_key: true, index: true
      t.decimal :total_service_fee
      t.datetime :start_date
      t.datetime :end_date
      t.integer :status
      t.timestamps
      t.jsonb :cancellation_terms, default: {}
      t.datetime :cancelled_at
      t.index %i[cluster_id status]
    end
  end
end
