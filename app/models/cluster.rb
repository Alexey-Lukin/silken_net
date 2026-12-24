# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

class Cluster < ApplicationRecord
  # --- ЗВ'ЯЗКИ (The Fabric of the Forest) ---
  belongs_to :organization

  # [SEC.26/ARCH.76] `restrict_with_error`, а НЕ `nullify` — і підстава тут не «щоб діти
  # не осиротіли», а те, чим `clusters.id` насправді є: **фабрично-заморожена координата
  # юніта**. Він служить HKDF-salt для ключа печатки OTA (`KPUB`) і `KEYB`, прошитих у кремній і незмінних
  # після RDP-lock (епохи в salt немає, тож «ротація кластерного ключа» без зміни master
  # неможлива в принципі), і водночас координатою історичних MRV-груп — Merkle-субкорені
  # групуються по ПОТОЧНОМУ `trees.cluster_id`, тож занулення зробило б `unprovable` всі
  # минулі якорі групи. Головний потерпілий від знищення рядка — не дерева, а ПРУФ і КЛЮЧ.
  #
  # Тенансі · контракт · крипто-домен · MRV-група — не чотири сутності, а чотири проєкції
  # ЦІЄЇ координати в різні моменти часу (зараз · строк дії · фабрика · момент якоря).
  #
  # ⚠️ `nullify` тут ніколи не був рішенням: він прийшов першим bulk-скафолдом, а для
  # `:gateways` був фізично невиконуваним (`gateways.cluster_id NOT NULL` → каскад мав
  # єдиний можливий вихід — `PG::NotNullViolation`). Осиротілий вузол не має екстенсіоналу:
  # заведення вимагає кластер КРИПТОГРАФІЧНО (без нього не деривується ключ печатки OTA),
  # `decommission!`/`declare_deceased!` міняють лише AASM-статус, а «перемістити дерево в
  # інший кластер» не існує як software-операція й існувати не може — канон це робить
  # парою «decommission старого юніта + factory-provision нового з новим DID».
  has_many :trees, dependent: :restrict_with_error
  has_many :gateways, dependent: :restrict_with_error
  has_many :actuators, through: :gateways

  # [ВИПРАВЛЕНО: Чорна Діра Пам'яті]: Використовуємо delete_all для масових таблиць,
  # щоб уникнути OOM при видаленні кластера з мільйонами тривог та інсайтів.
  has_many :ews_alerts, dependent: :delete_all
  # Поліморфні прогнози та підсумки (Daily Health Summary)
  has_many :ai_insights, as: :analyzable, dependent: :delete_all

  # --- JSONB SETTINGS (The Biome Adaptation) ---
  # ⚠️ Ключі тут НЕ рівноцінні за живістю, і різницю видно лише звідси: `custom_fire_threshold`
  # читає `AlertDispatchService` (перша ланка `fire_limit`), а ⛔ `seismic_sensitivity_threshold`
  # не читає НІХТО
  # [ARCH.102] — сейсмічний вердикт знято разом із його вимірювачем. Лишається оголошеним
  # forward-контрактом (валідація й рендер чинні на випадок, коли ключ таки виставлять руками),
  # але сід його більше не заповнює: показувати чутливість неіснуючого детектора = фабрикація.
  # Зона ділянки тут більше не живе — вона колонка `time_zone` нижче [SEC.37].
  store_accessor :environmental_settings,
                 :custom_fire_threshold,
                 :seismic_sensitivity_threshold

  # --- ВАЛІДАЦІЇ ТА НОРМАЛІЗАЦІЯ ---
  validates :name, presence: true, uniqueness: true
  validates :region, presence: true

  # ⚖️ [SEC.37, founder 2026-10-25] Зона ДІЛЯНКИ (IANA): у ній читається й друкується момент,
  # внесений рукою, — однаково для лісника, засвідчувача й аудитора. Ділянка на межі зон бере
  # одну з них. Перелік — той самий системний tzdata, на якому стоїть `Time.zone` застосунку;
  # рейлзові імена («Kyiv») свідомо не приймаються.
  normalizes :time_zone, with: ->(zone) { zone.strip.presence }
  validates :time_zone, presence: true,
                        inclusion: { in: ->(_) { TZInfo::Timezone.all_identifiers } }

  # Стеля порога — межа прийому температури: вищий мовчки вимикав би пожежну тривогу всього кластера.
  validates :custom_fire_threshold,
            numericality: { greater_than: 0, less_than_or_equal_to: TelemetryUnpackerService::SAFE_TEMP_RANGE.max },
            allow_nil: true
  validates :seismic_sensitivity_threshold, numericality: { greater_than: 0 }, allow_nil: true

  # [FW.66] Ключ `lorenz_overrides_by_species` знято разом із видачею смуги FW.8, єдиним
  # його читачем; історичні значення в jsonb нешкідливі, операторської поверхні він не мав.

  normalizes :geojson_polygon, with: ->(json) { json.is_a?(Hash) ? json.deep_stringify_keys : json }

  # --- СКОУПИ ---
  scope :alphabetical, -> { order(name: :asc) }

  # PostGIS: знайти кластери, що містять точку (lat, lng)
  # Використовує GIST індекс — O(log n) замість O(n) JSONB-сканування
  scope :containing_point, ->(lat, lng) {
    where("ST_Contains(geo_boundary, ST_SetSRID(ST_MakePoint(?, ?), 4326))", lng.to_f, lat.to_f)
  }

  # [СИНХРОНІЗОВАНО]: Використовуємо статус :active, що відповідає скоупу unresolved в EwsAlert.
  scope :under_threat, -> {
    joins(:ews_alerts).where(ews_alerts: { status: :active, severity: :critical }).distinct
  }

  # Кого чути зараз: свіжий сигнал бодай одного дерева або Королева на звʼязку. Про решту «критичних тривог немає» не
  # каже нічого — техніки, що не озивалась жодного разу, обидва сторожі тиші не бачать за побудовою (`last_seen_at NULL`).
  # ⛔ `health_index` сюди не додавати: доки прямого сигналу стресу немає, він порожній у КОЖНОГО сектора [E.64 (Б)].
  scope :heard, lambda {
    heard_from = ->(devices, table) { devices.where(table[:cluster_id].eq(arel_table[:id])).arel.exists }
    where(heard_from.call(Tree.fresh_signal, Tree.arel_table)).or(where(heard_from.call(Gateway.online, Gateway.arel_table)))
  }

  # --- МЕТОДИ (Sector Intelligence) ---

  # PostGIS: перевірка, чи точка знаходиться в межах кластера
  def contains_point?(lat, lng)
    return false unless geo_boundary_present?

    self.class.where(id: id).containing_point(lat, lng).exists?
  end

  # Чи є geometry-колонка заповнена?
  def geo_boundary_present?
    self.class.where(id: id).where.not(geo_boundary: nil).exists?
  end

  # [ОПТИМІЗАЦІЯ: Counter Cache]: Використовуємо денормалізований лічильник замість COUNT(*).
  # При 50 кластерах × 100 000+ дерев на дашборді — це різниця між 50 SQL-запитами і нулем.
  # Лічильник оновлюється через колбеки в Tree при зміні статусу або переміщенні між кластерами.
  def total_active_trees
    active_trees_count
  end

  def mapped?
    geojson_polygon.present? && geojson_polygon["coordinates"].present?
  end

  # [ARCH.84] Ридера-підстановки тут БІЛЬШЕ НЕМАЄ — `health_index` віддає сиру колонку,
  # і `nil` означає «не виміряно», окремий стан поряд із будь-яким виміряним числом.
  #
  # 🔴 Підстава герметична й не потребує міркувань про напрямок fail-safe: `1.0` —
  # ДОСЯЖНЕ ВИМІРЯНЕ значення (`stress_index == 0` → `1.0 - 0 = 1.0`, пін
  # `spec/models/cluster_spec.rb`). Доти воно ж підставлялось на порожнечу, тобто два
  # РІЗНІ факти — «бездоганний ліс» і «ми його не міряли» — були одним числом, і
  # жоден споживач не міг їх розрізнити.
  #
  # ⚠️ Колонка не знає, ЯКУ добу описує: `ClusterHealthCheckWorker` приймає довільну
  # дату, тож значення = «результат останнього прогону з тією датою, яку той узяв».
  # Прецедент форми — `ARCH.81` (`not_configured` ⊥ `unreachable`): булеве/скалярне
  # поле не вміє виразити «не знаю», тож стан робиться першокласним, а не дефолтом.
  #
  # ⛔ Предиката `health_measured?` тут свідомо НЕМА, і це не забудькуватість.
  # Вʼю мусить питати ЗНАЧЕННЯ, яке вже тримає в руках, а не дериват на моделі:
  # компонентні фікстури тут — `OpenStruct`, тож модельний предикат повертав би їм
  # `nil`, і ВИМІРЯНИЙ кластер рендерився б як невиміряний при зеленій спеці
  # (`04_06 §B.2` BP #14, сьома вісь: «мок правильний по імені, сліпий по деривації»).
  # Дім появи стану — `ApplicationComponent#measured_percent`, і він бере значення.

  # [ARCH.100] `local_yesterday` тут БІЛЬШЕ НЕМАЄ — і це не спрощення, а лік.
  # Він брав «вчора» в поясі кластера, тоді як інсайт, який усі ці читачі шукають,
  # штампується UTC-добою агрегатора. Для поясів західніше UTC−2 дати не збігались
  # НІКОЛИ, тож нічний крон читав порожню добу й видавав на неї вироки. Дім якоря —
  # `AiInsight.reporting_date`; зона кластера (`time_zone`) добовий шар не годує — її
  # споживач тут з'явиться разом із per-tenant агрегацією, а сьогодні вона судить лише
  # момент візиту [SEC.37].

  # [ARCH.84] Дім АГРЕГОВАНОГО здоровʼя — один на всі поверхні. Доти «середнє здоровʼя
  # кластерів» стояло ЧОТИРМА незалежними реалізаціями з ДВОМА протилежними дефолтами
  # на одну й ту саму порожнечу: `Organization#health_score` і `DashboardController`
  # віддавали **0.0** (через `nil.to_f`), а обидва методи `ContractsController` — **1.0**.
  #
  # 🔴 Повертаємо ПОКРИТТЯ, а не голе число, і це не оздоба: стан «виміряно частину»
  # створює сама відмова від підстановки. Доти NULL-ів у стійкому стані не бувало (писач
  # їх забивав), тож `AVG`, що мовчки пропускає NULL, нікому не брехав. Тепер один
  # виміряний кластер із ста дасть чесне число про ОДИН і подасть його як твердження про
  # СТО — тобто вердикт без підстави поруч. Місія проєкту зве це прямо: «правдиво ·
  # **невідбирано** · відтворювано» (`00_01 §1.1`), а мовчазний відкид невиміряних і є
  # відбір. Тому `measured`/`total` їдуть разом зі значенням, а вʼю зобовʼязана їх показати.
  #
  # ⚠️ Один запит: `COUNT(колонка)` рахує лише не-NULL, `COUNT(*)` — усі рядки, тож
  # дискримінатор уже є в SQL і другого звертання не потребує.
  HealthCoverage = Struct.new(:average, :measured, :total, keyword_init: true) do
    # «Нема чого міряти» — структурний стан, НЕ те саме, що «міряли й не вийшло».
    def no_clusters?
      total.zero?
    end

    def unmeasured?
      total.positive? && measured.zero?
    end

    def partial?
      measured.positive? && measured < total
    end
  end

  def self.health_coverage(scope = all)
    row = scope.pick(Arel.sql("AVG(clusters.health_index), COUNT(clusters.health_index), COUNT(*)"))

    # ⚠️ Середнє віддаємо СИРИМ: округлення — подача, і в кожного споживача вона своя
    # (дашборд друкує цілий відсоток, картка звіту — з десятою, обидва — `measured_percent`).
    # Округливши тут, дім тихо зрізав би точність, якої в'ю ще потребує: спіймано
    # прикладом «87.3%», що перетворився на «87.0%».
    HealthCoverage.new(
      average: row[0]&.to_f,
      measured: row[1].to_i,
      total: row[2].to_i
    )
  end

  # Перерахунок health_index на основі даних ШІ (кличуть кінець чанка GenerateClusterInsightWorker
  # і запасний cron ClusterHealthCheckWorker)
  # $$V = 1.0 - S$$ де $S$ - stress_index з добового звіту ШІ
  #
  # [ARCH.84] Без інсайту пишемо ЯВНИЙ `nil` — «не виміряно», а не вигадане число.
  # ⛔ І це НЕ форма, яку тримав сусід `ClusterEntropyAnalyzerWorker`
  # (`return if score.nil?`): той ПРОПУСКАВ запис, тобто лишав стояти вчорашнє
  # значення. ⚠️ Воркера знято 2026-09-05 разом з усім трактом `entropy_anomaly`
  # (дім присуду — enum `EwsAlert#alert_type`), тож він лишається ЯК ІСТОРІЯ ФОРМИ,
  # а не як адреса живого коду; сама заборона від цього не слабшає — цю колонку
  # переписує щонічний `Cluster.find_each`, тож пропуск давав би понеділковий 0.42
  # на вівторковій темряві: підміна виміру, лише постаріла, і тим небезпечніша,
  # що правдоподібна.
  # 🔴 [ARCH.84] Гард питає САМ ВИМІР, а не наявність інсайту — бо `stress_index`
  # легально `NULL` (`allow_nil: true` + nullable-колонка), і `nil.to_f` дав би рівно
  # `1.0`, тобто «бездоганний ліс» для стресу, якого ніхто не рахував. Доти клас
  # тримали ТРИ збіги, жоден із них не правило: кластерний писач коерсить середнє
  # через `.to_f`, порожню множину відсікає власний `return`, а рядок із `NULL` у
  # сідах має інший `insight_type` і не проходить скоуп. Перший писач, що створить
  # `daily_health_summary` без виміру, робить фабрикацію живою.
  # ⊥ Несуче саме тут, а не деінде: `Cluster.health_coverage` рахує виміряність як
  # `COUNT(health_index)`, тож підставлена одиниця пройшла б як ВИМІРЯНА — механізм
  # чесності, збудований проти цього класу, годувався б ним же.
  # ⚠️ `0.0` при цьому лишається ЗАКОННИМ входом (пін «returns 1.0 when stress_index
  # is 0» стоїть роками), тож дискримінатор — `nil`, ніколи `.zero?`/`present?`.
  def recalculate_health_index!(target_date = AiInsight.reporting_date)
    insight = ai_insights.daily_health_summary.for_date(target_date).first
    stress = insight&.stress_index
    new_value = stress ? (1.0 - stress.to_f).round(2) : nil
    update_column(:health_index, new_value)
    new_value
  end

  # Чи є критичні загрози в секторі?
  def active_threats?
    # [СИНХРОНІЗОВАНО]: Тепер назва скоупу збігається з логікою EwsAlert
    # [UI.3 08-20] `.critical` уже містить `.unresolved` (дім скоупа) — дубль умови
    # давав `status = 0 AND status = 0` у SQL.
    ews_alerts.critical.exists?
  end

  # Центр ПЛОЩІ ділянки: ця точка йде в лист про критичну тривогу й у посилання на мапу, коли дерево власних координат
  # не має. Середнє вершин нею не є — його тягне до кута, що замикає кільце, і до густо оцифрованого берега.
  # [ОПТИМІЗАЦІЯ]: Мемоізація результату — при повторних викликах (UI-карта, EwsAlert#coordinates)
  # обробка масиву координат не повторюється.
  def geo_center
    return @geo_center if defined?(@geo_center)

    @geo_center = compute_geo_center
  end

  def compute_geo_center
    return nil unless mapped?

    # Зовнішні кільця. Вкладеність база перевіряє лише разом із `type` (регістр і числа рядками вона пробачає), тож на
    # іншій формі мовчимо: лист про пожежу мусить вийти й без центру.
    polygons = case geojson_polygon["type"].to_s.downcase
    when "polygon" then [ geojson_polygon["coordinates"] ]
    when "multipolygon" then geojson_polygon["coordinates"]
    else []
    end
    rings = polygons.filter_map { |polygon| polygon.first.presence&.map { |x, y| [ x.to_f, y.to_f ] } }
    return nil if rings.empty?

    # Відлік — від середнього вершин: мала ділянка не тоне в похибці float, а контурові без площі це вже й відповідь.
    vertices = rings.flatten(1)
    lng0 = vertices.sum(&:first).fdiv(vertices.size)
    lat0 = vertices.sum(&:second).fdiv(vertices.size)

    # Формула шнурівки: подвоєна площа кільця і два її моменти.
    moments = rings.map do |ring|
      local = ring.map { |x, y| [ x - lng0, y - lat0 ] }
      sides = local.zip(local.rotate).map do |(x1, y1), (x2, y2)|
        cross = (x1 * y2) - (x2 * y1)
        [ cross, (x1 + x2) * cross, (y1 + y2) * cross ]
      end
      ring_moments = sides.transpose.map(&:sum)
      # Кільця обходять у різні боки: без спільного знака дві частини віднімались би.
      ring_moments.first.negative? ? ring_moments.map(&:-@) : ring_moments
    end
    area, lng, lat = moments.transpose.map(&:sum)
    return { lat: lat0, lng: lng0 } if area < 1e-12 # квадратні градуси, ≈ 0.01 м²: лінія чи точка

    { lat: lat0 + (lat / (3 * area)), lng: lng0 + (lng / (3 * area)) }
  end

  private :compute_geo_center
end
