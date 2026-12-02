# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

# ⚖️ [DOC-T.131 · W3] «П4 — W3», Р3 «Та сама лінія» (`01_03 §4`): дані, чиє єдине джерело — W3,
# ідуть однією міграцією разом із моделлю й UI. Таблиця `parametric_insurances` (писач —
# `ParametricInsurance`, знятий тим самим комітом) і дві колонки `ews_alerts`: `satellite_status`
# (єдиний писач — `Dclimate::VerificationService`) і `dclimate_ref` (імʼя, за яким не стояв ніхто,
# `00_07` S3.2). Лишається до W1, позначене: енум `token_type: :usdc` і рядки `blockchain_transactions`
# з `sourceable_type = 'ParametricInsurance'` — поліморфний тип є рядком, читача `.sourceable` на
# довільному рядку в дереві немає (греп 2026-12-02), а CSV гаманця друкує сирий тип.
#
# `safety_assured` — та сама названа підстава, що в `RemoveW5VendorColumns`: двокроковий танець стереже
# rolling-деплой із ЖИВИМИ даними, а canopy — у Фазі ∅ (`terraform/posture.auto.tfvars`) і на підйомі її
# ПЕРЕЗАСІВАЮТЬ (`db:prepare` на свіжій базі вантажить `structure.sql`, тож там ця міграція не виконається
# взагалі); production не деплоївся. Біжить лише на dev-базах. CHECK-обмежень і індексів на двох колонках
# `ews_alerts` немає, вхідних FK на `parametric_insurances` теж (греп `structure.sql` 2026-12-02); PK,
# чотири індекси й два вихідні FK (`clusters`, `organizations`) Postgres зносить разом із таблицею.
#
# Ціна даних: поліси й вердикти в базі, що проганяє `up`, не повертаються. Сіди засівали два поліси —
# їх стирає перезасів, не ця міграція. Три рядки `SystemParameter` W3 (`insurance_aggregate_payout_cap_scc` ·
# `insurance_reserve_adequacy_ratio` · `parametric_insurance_oracle_enabled`) — ДАНІ, тож не тут: сіди їх
# більше не створюють, а наявні рядки інертні (читача немає).
#
# Відкат: образ, старіший за зріз W3, після `up` ламається — він читає й пише `satellite_status` (енум і
# колбеки `EwsAlert` на КОЖНОМУ створенні тривоги) і запитує `parametric_insurances` (оракул у
# `ClusterHealthCheckWorker`). Старі джоби страхового тракту в Redis новий образ не знає — черги чистить
# `06_01 §DEPLOY-DAY` до старту job-ролі. `down` повертає таблицю й колонки ПОРОЖНІМИ, з їхніми індексами
# й FK; дані не повертає.
class RemoveW3Insurance < ActiveRecord::Migration[8.1]
  def up
    safety_assured do
      drop_table :parametric_insurances
      remove_column :ews_alerts, :satellite_status
      remove_column :ews_alerts, :dclimate_ref
    end
  end

  def down
    add_column :ews_alerts, :satellite_status, :integer, default: 0, null: false
    add_column :ews_alerts, :dclimate_ref, :string

    create_table :parametric_insurances do |t|
      t.references :organization, null: false, foreign_key: true, index: true
      t.references :cluster, null: false, foreign_key: true, index: true
      t.integer :status
      t.integer :trigger_event
      t.decimal :payout_amount
      t.decimal :threshold_value
      t.timestamps
      t.integer :token_type, default: 0, null: false
      t.integer :required_confirmations, default: 3, null: false
      t.datetime :paid_at
      t.string :etherisc_policy_id
      t.index %i[cluster_id status]
      t.index :etherisc_policy_id
    end
  end
end
