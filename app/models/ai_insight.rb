# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

class AiInsight < ApplicationRecord
  # [ARCH.100] Дім ДОБИ ЗВІТУ — одна доба, один вираз, обабіч запису й читання.
  # Денний інсайт є агрегатом UTC-доби (`InsightGeneratorService` ріже вікно телеметрії
  # в UTC і штампує нею `target_date`), а `for_date` шукає ТОЧНОЮ рівністю — тож писач і
  # читач не мають права називати цю добу різними виразами.
  #
  # ⚠️ Доти якорів було ДВА, і другий не міг збігтися з першим за побудовою:
  # `Cluster#local_yesterday` брав «вчора» в поясі орендаря й стояв дефолтом у шести
  # вердикт-несучих сайтах. Для будь-якого поясу західніше UTC−2 (уся Америка від
  # Сан-Паулу) о 02:00 UTC ці дати не збігаються НІКОЛИ, тож нічний крон читав порожню
  # добу — і та сама вигадана порожнеча роз'їжджалась чотирма вироками протилежного
  # знаку: `health_index = 1.0` («ідеально здоровий»), `:blackout` → Field Audit і
  # невиплачена Celo-винагорода, страховий no-data → Field Audit, `:frozen` на слешингу.
  #
  # ⛔ Не рахуй цю дату на місці. Per-tenant доба стане правдою лише тоді, коли
  # per-tenant стане САМ агрегатор — і тоді зміниться цей метод, а не його читачі.
  def self.reporting_date(now = Time.current)
    now.utc.to_date - 1
  end

  # --- ЗВ'ЯЗКИ ---
  # Прогноз/Звіт може стосуватися Cluster (Кластер), Tree (Дерево) або Organization
  belongs_to :analyzable, polymorphic: true

  # --- ТИПИ ІНСАЙТІВ (Ретроспектива та Прогноз) ---
  enum :insight_type, {
    daily_health_summary: 0,  # [РЕАЛЬНІСТЬ]: Вчорашній звіт (база для D-MRV)
    # Прогнозів застосунок не пише: `InsightGeneratorService` створює лише `daily_health_summary`.
    drought_probability: 1,   # [ПРОГНОЗ]: Ймовірність посухи
    carbon_yield_forecast: 2, # [ПРОГНОЗ]: Емісія токена, знятого зрізом W1
    biodiversity_trend: 3     # [ПРОГНОЗ]: Тренд фауни за звуком (`03_03 §10.5`)
  }

  # [I18N.1] Людська назва РОДУ інсайту — дзеркало `User::ROLE_LABEL_SCOPE`.
  # Скоуп належить домену МОДЕЛІ, не компоненту (`04_04 §12.14`).
  INSIGHT_TYPE_LABEL_SCOPE = "oracle_visions.insight_types"

  # ОДНА деривація ключа. Fail-open: новий член enum'а рендериться сирим значенням,
  # доки мітка не доїде в локалі — і саме це червонить гейт парності.
  def self.insight_type_label(insight_type)
    value = insight_type.to_s
    I18n.t("#{INSIGHT_TYPE_LABEL_SCOPE}.#{value}", default: value)
  end

  def insight_type_label
    self.class.insight_type_label(insight_type)
  end

  # --- СТРУКТУРОВАНІ ДАНІ (The Reasoning Engine) ---
  # Використовуємо JSONB для гнучкого пояснення логіки ШІ
  # fraud_detected винесено в окрему boolean колонку для коректної типізації та швидкого пошуку
  store_accessor :reasoning, :avg_z, :max_temp, :anomaly_vector, :avg_vcap, :deviation_from_baseline
  # [ARCH.84] Покриття КЛАСТЕРНОГО агрегату — скільки живих дерев сектора реально
  # заговорило за цю добу. Без нього `stress_index` кластера з одним виміряним
  # деревом із пʼяти невідрізнимий від виміряного повністю на КОЖНОМУ машинному
  # читачі (`health_index` → поле API кластера, `ClusterBlueprint`; комерційний
  # `backing_asset` знято з договором NaaS, ARCH.123),
  # а дискримінатор жив лише в прозі `summary`. Дзеркало
  # `Cluster.health_coverage` поверхом вище й `measurement_coverage` у в'ю.
  # ⚠️ На TREE-рядку обидва `nil` за побудовою — там пара безпредметна (дерево не
  # агрегат), і `nil` тут значить саме це, а не «не порахували».
  #
  # 🔴 [SEC.18] `fraud_trees` — той самий ARCH.84-рух, куплений іншою ціною: скільки
  # вузлів сектора дали фрод-телеметрію. Доти ця величина існувала ЛИШЕ всередині
  # відрендереного речення `summary`, а воно несло `cluster.name` — вільний рядок,
  # який вводить людина, — і їхало в НЕЗВОРОТНИЙ публічний пін. Прозу з піна знято,
  # тож магнітуда мусила піднятись у структуру, інакше зняття коштувало б доказу.
  # ⚠️ `nil` = інсайт старший за це поле (як і в пари вище), НЕ «фроду не було»:
  # «не було» виражає `fraud_detected: false`, і саме він лишається предикатом.
  store_accessor :reasoning, :measured_trees, :total_trees, :fraud_trees
  store_accessor :recommendation, :action_required, :priority

  # --- ВАЛІДАЦІЇ ---
  validates :insight_type, :target_date, presence: true

  # Унікальність: Один звіт про здоров'я на об'єкт на день на джерело (Oracle Consensus)
  validates :target_date, uniqueness: {
    scope: [ :analyzable_id, :analyzable_type, :insight_type, :model_source ],
    message: "вже зафіксовано для цього об'єкта"
  }, if: :daily_health_summary?

  validates :probability_score, numericality: { in: 0.0..100.0 }, allow_nil: true
  validates :stress_index, numericality: { in: 0.0..1.0 }, allow_nil: true

  # --- СКОУПИ ---
  scope :highly_probable, -> { where("probability_score > ?", 80.0) }
  scope :upcoming, -> { where("target_date >= ?", Time.current.utc.to_date) }
  # 🔴 [ARCH.84] Навчальний набір моделі стресу — ЛИШЕ дерев'яні рядки, і це не
  # гігієна. Тренер (`lib/tasks/ai_train.rake` — ⛔ знято з дерева 2026-09-05
  # разом із бекендним ML-шаром; урок про ДАНІ нижче переживає його) будував вектор фіч із
  # `average_temperature` + `reasoning[max_acoustic]` — ⚠️ ДВІ фічі з 2026-09-05, не
  # чотири (`avg_z` знято як DCI-печатку [E.64/E.52], `avg_vcap` як вироджений
  # VDDA-проксі [FW.50/ARCH.99]; механізм ARCH.84 не змінився, змінилась АРНІСТЬ;
  # ⚠️ а з HW.30 (⚖️ 2026-09-29) `max_acoustic` джерела не має за КОНСТРУКЦІЄЮ — пʼєзо
  # з Солдата зрізано, байт завжди 0, тож фічею для нового тренера вона не є),
  # а КЛАСТЕРНИЙ рядок жодної з них не має й досі — він агрегат. Виміряно
  # рантаймом: такий рядок заходив у набір як **`[0.0, 0.0]`** (0 °C, нуль акустики)
  # з міткою, вирахуваною з кластерного середнього, тобто фізично неможливе дерево
  # вчило класифікатор, який вигляд має ЗДОРОВʼЯ. Частка не маргінальна — один
  # рядок на кластер на добу проти N деревних (на зонді з трьох дерев це чверть
  # набору). ⚠️ Напрямок несучий: на здоровому лісі мітка = 0, тобто модель училась
  # би, що нульові покази — це норма, і мовчазний сенсор класифікувався б здоровим.
  # ⊕ Скоуп існує саме як НОСІЙ: тренер — rake-таска без спеки, тож фільтр,
  # написаний там рядком, ніщо не стерегло б.
  scope :stress_training_set, lambda {
    daily_health_summary.where(analyzable_type: "Tree").where.not(stress_index: nil)
  }
  scope :for_date, ->(date) { where(target_date: date) }
  scope :fraudulent, -> { where(fraud_detected: true) }

  # Evidence Persistence: знайти інсайти, що посилаються на конкретний telemetry log
  scope :referencing_log, ->(log_id) { where("source_log_ids @> ARRAY[?]::bigint[]", log_id.to_i) }

  # [SEC.26] Тенант-скоуп: `ai_insights` не має ані `organization_id`, ані `cluster_id`
  # — належність виводиться ЛИШЕ через поліморфний `analyzable`, і гілок рівно три
  # (Cluster організації · Tree в її кластерах · сама Organization). Тому це scope на
  # моделі, а не `where` у контролері: два рукописи одного 3-гілкового OR розійшлися б
  # мовчки — зайва гілка = крос-тенант, забута = зникла ціль, і жоден тест не червоніє.
  # ⚠️ Живий споживач сьогодні ОДИН (`OracleVisionsController#index`), і форма
  # лишається модельною свідомо: вона про ЦІНУ помилки в цьому OR, а не про
  # кількість читачів.
  scope :for_organization, ->(org) {
    cluster_ids = org.clusters.select(:id)

    where(
      "(analyzable_type = 'Cluster' AND analyzable_id IN (?)) OR " \
      "(analyzable_type = 'Tree' AND analyzable_id IN (?)) OR " \
      "(analyzable_type = 'Organization' AND analyzable_id = ?)",
      cluster_ids, Tree.where(cluster_id: cluster_ids).select(:id), org.id
    )
  }

  # Full-text search in reasoning JSONB (uses tsvector GIN index).
  # The idx_ai_insights_reasoning_gin (plain JSONB GIN) only supports @> containment.
  # This scope uses the dedicated tsvector GIN index idx_ai_insights_reasoning_fts
  # for actual word-level text search on reasoning->>'description'.
  scope :search_reasoning, ->(query) {
    where(
      "to_tsvector('simple', COALESCE(reasoning->>'description', '')) @@ plainto_tsquery('simple', ?)",
      query.to_s
    )
  }

  # --- МЕТОДИ (The Lens of Truth) ---

  # Візуалізація впевненості для Патрульного
  def confidence_level
    return :n_a unless probability_score

    case probability_score
    when 0.0...40.0 then :low
    when 40.0...75.0 then :medium
    else :high
    end
  end

  def forecast?
    !daily_health_summary?
  end

  # Evidence Persistence: telemetry logs, що стали підставою для цього інсайту
  # source_log_ids зберігає integer ID (перший елемент composite key партиціонованої таблиці)
  def source_logs
    return TelemetryLog.none if source_log_ids.blank?

    TelemetryLog.where(id: source_log_ids)
  end

  # Прив'язати telemetry logs як докази для інсайту
  def attach_evidence!(log_ids)
    update!(source_log_ids: (source_log_ids + Array(log_ids)).uniq)
  end
end
