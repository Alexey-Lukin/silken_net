# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

class Tree < ApplicationRecord
  include AASM
  include Firmwareable
  include GeoLocatable
  include NormalizeIdentifier

  # Polymorphic identifier для UI/serializers (наприклад, MaintenanceRecord з
  # maintainable: Tree | Gateway). Дозволяє писати `record.maintainable.display_identifier`
  # замість `&.try(:did) || &.try(:uid)` duck-typing у 3 callsites.
  alias_attribute :display_identifier, :did

  # --- ЗВ'ЯЗКИ (The Fabric of the Forest) ---
  belongs_to :cluster, optional: true
  belongs_to :tiny_ml_model, optional: true
  belongs_to :tree_family

  # Zero-Trust: DID дерева є ключем до його апаратного шифру
  has_one :hardware_key, foreign_key: :device_uid, primary_key: :did, dependent: :destroy

  has_one :device_calibration, dependent: :destroy

  # [ВИПРАВЛЕНО: Чорна Діра Пам'яті]: Використовуємо delete_all для швидкодії без OOM
  has_many :telemetry_logs, dependent: :delete_all

  # [ВИПРАВЛЕНО: Чорна Діра Пам'яті]: Використовуємо delete_all для масових таблиць,
  # щоб уникнути OOM при видаленні дерева з мільйонами записів.
  has_many :ews_alerts, dependent: :delete_all
  # [UI.3] Прелоадибельне дзеркало `EwsAlert.unresolved` — існує заради
  # `#under_threat?`, який їде в циклі на двох сторінках, і `#critical_alert_types`
  # нічного проходу. `includes(:ews_alerts)` тут НЕ рятує: `.unresolved` на завантаженій
  # асоціації будує НОВУ relation і б'є в БД повз прелоад, тож без цієї асоціації
  # кожен рядок платив свій EXISTS.
  # ⛔ Не міняти на дубль умови в Ruby (`any?(&:status_active?)`): лямбда КЛИЧЕ
  # скоуп, тобто правило лишається в одному домі — `EwsAlert.unresolved`.
  # `dependent:` свідомо немає — знищення веде батьківська асоціація вище.
  # rubocop:disable Rails/HasManyOrHasOneDependent -- відсутність свідома й
  # пояснена вище: це відфільтрована ПРОЄКЦІЯ тієї самої таблиці, знищенням якої
  # відає батьківська асоціація.
  has_many :unresolved_ews_alerts, -> { unresolved }, class_name: "EwsAlert", inverse_of: :tree
  # rubocop:enable Rails/HasManyOrHasOneDependent
  has_many :maintenance_records, as: :maintainable, dependent: :delete_all
  has_many :ai_insights, as: :analyzable, dependent: :delete_all

  # --- ДЕЛЕГУВАННЯ ---
  delegate :name, to: :tree_family, prefix: true

  # Смуга Лоренца, якою судить ECB-контракт пристрою — заводські константи
  # `BioContract::CRITICAL_Z_MIN/MAX` (C-міст передає їх як `LORENZ_DEFAULT_Z_{MIN,MAX}_X100`).
  # Інших смуг пристрій не тримає: видачу FW.8 (`0x9A`) знято [FW.66], тож це
  # ЄДИНА смуга категоричного DCI (`TelemetryUnpackerService#check_z_divergence!`).
  GLOBAL_LORENZ_Z_MIN = 2.0
  GLOBAL_LORENZ_Z_MAX = 45.0
  DEVICE_DEFAULT_LORENZ_BAND = { min: GLOBAL_LORENZ_Z_MIN, max: GLOBAL_LORENZ_Z_MAX }.freeze

  # --- СТАН (The Lifecycle) ---
  # ⚠️ `dormant` каже дві речі, і розводять їх координати: із ними — сон, який оголосила людина, без них — плата із
  # заводу, якої в лісі ще немає (⚖️ 2026-12-25, `04_01 §2`).
  enum :status, { active: 0, dormant: 1, removed: 2, deceased: 3 }, default: :active

  # =========================================================================
  # ЖИТТЄВИЙ ЦИКЛ ДЕРЕВА (AASM State Machine)
  # =========================================================================
  aasm column: :status, enum: true, whiny_persistence: true do
    state :active, initial: true
    state :dormant
    state :removed
    state :deceased

    # Дерево входить у зимовий сон / суху фазу
    event :suspend do
      transitions from: :active, to: :dormant
    end

    # Пробудження після зимового сну / відновлення; плату із заводу будить реєстрація біля дерева
    event :reactivate do
      transitions from: :dormant, to: :active
    end

    # Списання дерева (деінсталяція обладнання)
    event :decommission do
      transitions from: [ :active, :dormant ], to: :removed
    end

    # Біологічна смерть дерева. `:removed` тут несучий: «зняли обладнання» ≠ «дерево померло»
    # (⚖️ E.20), тож заявка на біомасу з дерева, чий вузол уже зняли, мусить лишатись підписуваною.
    event :declare_deceased do
      transitions from: [ :active, :dormant, :removed ], to: :deceased
    end
  end

  # ⛔ [ARCH.99, присуд founder 2026-08-13 — варіант A] Констант шкали заряду тут НЕМА.
  # Причина не в числах: `latest_voltage_mv` — це мВ VDDA, шини живлення MCU. За LDO 3.3 В
  # (хімія понад 3.6 В) вона стоїть на номіналі й про запас мовчить, крім холодного
  # dropout, — тож будь-яка шкала «скільки лишилось» на ній є фабрикацією, хай би які
  # межі їй дати. На прямій шині (хімія в 1.8–3.6 В) VDDA — напруга самого елемента, і
  # питання шкали повертається разом із вибором хімії: присудом, а не правкою тут
  # (`03_01 §1.4`, `00_07` FW.50). Окремого каналу запасу на вузлі немає — ні дільника,
  # ні накопичувача, який він міряв би.
  # Дім сигналу «мало енергії» = МОВЧАННЯ: `Tree.silent` + `TreeStalenessSweepWorker`.
  # ⚠️ Тиша каже «не чути», а не «чому»: елемент вичерпано, вузол зламано або він тимчасово
  # замовк на морозі (`01_03 §4`, ⚖️ Б3).

  # Дефолтний поріг тиші — ОДИН дім на скоуп і предикат [transitional до періоду WUT (00_07 FW.49),
  # рантайм веде `TreeStalenessSweepWorker` через SystemParameter].
  SILENCE_THRESHOLD = 24.hours

  # Zero-Trust: Формат DID відповідає апаратній специфікації STM32 (uint32_t → 8 hex digits)
  DID_FORMAT = /\ASNET-[0-9A-F]{8}\z/

  # --- ВАЛІДАЦІЇ ---
  normalize_identifier :did
  validates :did, presence: true, uniqueness: true,
            format: { with: DID_FORMAT, message: :must_match_hardware_format }
  # DID входить у Merkle leaf-формулу (Mrv::TelemetryLeaf) — зміна після створення
  # зробила б історичні листи невідтворюваними (якорені корені «попливли» б).
  attr_readonly :did

  # [FW.54/SEC.3] Кремнієвий паспорт (96-біт STM32 UID, три %08X-слова у
  # порядку регістрів): DID деривується з нього (SilkenNet::DidDerivation),
  # а збережений оригінал відрізняє re-flash того самого чипа від
  # birthday-колізії DID двох різних чипів (03_01 §7 → quarantine).
  # nil = legacy-дерево, створене до one-pass провіженінгу, або плата стенда
  # (`lib/frame_bridge.rb`): у її кадрі паспорта немає.
  normalize_identifier :silicon_uid_hex
  validates :silicon_uid_hex, uniqueness: true, allow_nil: true,
            format: { with: SilkenNet::DidDerivation::UID_HEX_FORMAT, allow_nil: true }

  # --- КОЛБЕКИ ---
  after_create :ensure_calibration

  # [Counter Cache]: Підтримка денормалізованого лічильника active_trees_count у Cluster.
  # Використовуємо after_commit для гарантії видимості змін іншими транзакціями.
  after_create_commit :increment_cluster_active_trees_count, if: -> { active? && cluster_id.present? }
  after_destroy_commit :decrement_cluster_active_trees_count, if: -> { active? && cluster_id.present? }
  after_update_commit :update_cluster_active_trees_count, if: -> { saved_change_to_status? || saved_change_to_cluster_id? }

  # ⚡ [ГЕОПРОСТОРОВА МАТРИЦЯ]: Оновлюємо вузол на мапі лише при зміні гео-даних або статусу.
  # [ВИПРАВЛЕНО: Broadcast Storm]: Раніше стріляло на КОЖЕН update (включаючи mark_seen!/voltage),
  # що генерувало 10K+ WebSocket-повідомлень/годину при масовій телеметрії.
  # Тепер — тільки при зміні координат, статусу або стресу (колонки, які маркер рендерить).
  after_update_commit :broadcast_map_update, if: :map_relevant_change?

  # --- СКОУПИ (The Watchers) ---
  # `Tree.active` автогенерується `enum :status, { active: 0, ... }`, не дублюємо.
  # ⚠️ ДВА окремі `where.not`, не один із двома ключами: другий дає
  # `NOT (lat IS NULL AND lng IS NULL)`, тобто АБО — запис з однією координатою
  # вважався б геолокованим. Дім поняття — `GeoLocatable#geolocated?` (обидва
  # поля), і `broadcast_map_update` гейтується так само, тож напів-координатне
  # дерево скоуп віддавав, а броадкаст по ньому мовчки не робив нічого.
  scope :geolocated, -> { where.not(latitude: nil).where.not(longitude: nil) }

  # [SILENCE-1] Аномальна тиша: active-дерево, що ВЖЕ виходило в ефір, але мовчить
  # довше порога. Поза скоупом свідомо: last_seen_at NULL («мовчання ненародженого» —
  # beginless range робить SQL-відкидання NULL семантикою, не випадковістю), dormant
  # (свідомо приспане або плата, якої в лісі ще немає) і removed/deceased (легітимно мовчазні —
  # інакше sweeper ганяв би Field Audit на кладовище). Рантайм-поріг веде
  # TreeStalenessSweepWorker через SystemParameter; дефолт 24h [transitional] до періоду WUT, з
  # якого поріг деривуватиметься (00_07 FW.49 · SILENCE-1; 06_08 §1.3). Стеля: індексу на
  # last_seen_at нема — на тисячах рядків seq-scan дешевий, scale → індекс.
  scope :silent, ->(threshold = SILENCE_THRESHOLD) { active.where(last_seen_at: ...threshold.ago) }
  # [FW.17] SQL-двійник `#fresh_signal?` — та сама межа (`>=`) і той самий NULL (ненароджений
  # свіжого сигналу не має) для вибірок, що питають «чи почутий вузол» у WHERE. Міняєш
  # предикат — міняй обидва (скіл `backend` #10); згоду пінить `tree_spec`.
  scope :fresh_signal, ->(threshold = SILENCE_THRESHOLD) { where(last_seen_at: threshold.ago..) }
  # Порядок «під загрозою — першими»: SQL-двійник `#under_threat?` для вибірок, які ріже стеля.
  # Зріз за самим id щоразу ховав би ті самі дерева — і ту саму загрозу; згоду пінить `tree_spec`.
  scope :threatened_first, lambda {
    order(EwsAlert.unresolved.where(EwsAlert.arel_table[:tree_id].eq(arel_table[:id])).arel.exists.desc)
  }

  # --- МЕТОДИ (Intelligence) ---

  # [ВИПРАВЛЕНО: Фантомна Луна + Race Condition]:
  # GREATEST гарантує детермінованість при одночасних пакетах від різних наземних станцій Starlink
  # [ARCH.59 · сестра ліку 2] `at:` — момент ПРИЙОМУ пакета (`received_at` розпакувальника, ARCH.41), не
  # обробки: інакше беклог `uplink` зсував би тишу дерева й дельту SEC.42 на свою довжину. Без мітки
  # (bench/HIL) — «зараз». SQL монотонний (`GREATEST`), рядок у памʼяті — теж max старого й нового.
  def mark_seen!(voltage_mv = nil, at: nil)
    seen_at = at || Time.current
    newest  = last_seen_at.nil? || last_seen_at <= seen_at # повтор батча буває старший на години [ARCH.59]

    sql = if voltage_mv
      [ "last_seen_at = GREATEST(COALESCE(last_seen_at, ?), ?), " \
        "latest_voltage_mv = CASE WHEN last_seen_at > ? THEN latest_voltage_mv ELSE ? END", seen_at, seen_at, seen_at, voltage_mv ]
    else
      [ "last_seen_at = GREATEST(COALESCE(last_seen_at, ?), ?)", seen_at, seen_at ]
    end

    self.class.where(id: id).update_all(sql)

    # Синхронізуємо in-memory стан без reload (як update_columns) для швидкодії на hot path
    self.last_seen_at = [ last_seen_at, seen_at ].compact.max
    self.latest_voltage_mv = voltage_mv if voltage_mv && newest
    # [ВИПРАВЛЕНО: Broadcast Storm]: Видалено broadcast_map_update з hot path телеметрії.
    # mark_seen! викликається для КОЖНОГО пакету (мільйони на годину).
    # Мапа оновлюється через after_update_commit :broadcast_map_update лише при
    # зміні координат або статусу (map_relevant_change?).
  end

  # Останній вердикт Оракула
  # [ВИПРАВЛЕНО: N+1 TreeBlueprint#current_stress]:
  # Читаємо денормалізовану колонку latest_stress_index замість запиту до ai_insights —
  # це усуває N+1 при серіалізації TreeBlueprint :index та Dashboard::MapNode.
  #
  # 🔴 [ARCH.84] Колонку читаємо ЯК Є: `nil` = «не виміряно», окремий СТАН, і саме
  # тут стояла ридер-підстановка. `.to_f` виглядав форматуванням, а був нею: він
  # перетворював порожнечу на `0.0` — найкращий можливий показник стресу, — тож
  # знята з колонки `DEFAULT 0.0` без цього рядка не змінила б нічого.
  # ⛔ Не повертати `.to_f`/`|| 0`: розрізняти «бездоганне» від «не міряли» —
  # робота споживача, і кожен робить це по-своєму (`04_01 §2`).
  def current_stress
    latest_stress_index&.to_f
  end

  # [UI.3] Ціна виклику залежить від того, чи прелоаджено асоціацію: без прелоаду
  # `.any?` вироджується в той самий `SELECT 1 … LIMIT 1`, що й колишній
  # `.exists?` (одинична сторінка нічого не втратила), а з прелоадом коштує НУЛЬ.
  # Тобто рядок один, а сторінка-цикл платить рівно стільки, скільки її контролер
  # попросив (`04_04 §6` — «все, що показує в'ю, вантажить контролер»).
  def under_threat?
    unresolved_ews_alerts.any?
  end

  # Роди незакритих критичних тривог — для вузла мапи. Сторінка з сотнями вузлів бере їх запитом, без записів
  # (`DashboardController#map_trees`). Порядок в обох за народженням: він вирішує, який рід стане на маркер, а без нього
  # вирішував би план запиту.
  def critical_alert_types
    unresolved_ews_alerts.select(&:severity_critical?).sort_by(&:id).map(&:alert_type)
  end

  # = :::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::
  # ЖИВЛЕННЯ ВУЗЛА (шина VDDA, звітована прошивкою)
  # = :::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::

  # [ОПТИМІЗАЦІЯ: N+1 Загроза]: Тепер беремо значення прямо з таблиці trees.
  # Це сира напруга шини — діагностична (просідання = близькість брауноуту), і
  # НЕ похідна: жодного «відсотка заряду» з неї вивести не можна (див. ⛔ вище).
  #
  # [ARCH.84] ⛔ Не повертати `|| 0` — це ридер-підстановка, і вона тут коштувала
  # дорожче за звичайну: **нуль мВ на цій шині читається браунаутом** — показником, якого
  # живий MCU виміряти не може (нуль у кадрі — відмова АЦП, і розпакувальник пише його
  # NULL, FW.50), — тож вузол, що ніколи не виходив в ефір, друкувався найгіршим виміром. Форма зняття
  # дослівно та сама, що в сусіда `current_stress` рядком вище; `nil` = не виміряно,
  # а рендерить його `ApplicationComponent#measured_value`.
  def supply_voltage_mv
    latest_voltage_mv
  end

  # [ARCH.99] Рядковий бік сигналу тиші — ОДИН дім замість рукописних копій
  # у в'ю. ⚠️ Свідомо НЕ дзеркало `scope :silent`: той відкидає `last_seen_at IS
  # NULL` («мовчання ненародженого» — sweeper не має гнати Field Audit на вузол,
  # який ще не виходив в ефір), а глядачеві «жодного пакета» і «пакетів давно» —
  # однакова відсутність свіжого сигналу. Різниця названа, не випадкова.
  # SQL-двійник — `scope :fresh_signal`, і міняються вони разом.
  def fresh_signal?(threshold = SILENCE_THRESHOLD)
    last_seen_at.present? && last_seen_at >= threshold.ago
  end

  # Плату повісили, а зареєструвати забули: сторож тиші й добове зведення сплячої не беруть, тож назвати її мусить екран.
  # Без паспорта — плата стенда: форма такої не візьме. ⛔ Сама вона не прокидається: так само її чути зі столу, і де саме
  # вона висить, знає лише людина.
  def heard_unregistered? = dormant? && silicon_uid_hex? && !geolocated? && fresh_signal?

  # Останній рядок телеметрії ОДНОГО дерева — сторінка вузла (`trees#show`) і плейсхолдер живої стрічки.
  # 🔴 **Тільки для одиничного дерева, і межа несуча:** у циклі по флоту цей метод
  # вироджується в N+1 (`ORDER BY created_at DESC LIMIT 1` на кожне дерево, по всіх
  # партиціях), і саме так він і жив у прогнозі врожаю [PERF.1]. Питання «останній
  # рядок на КОЖНЕ дерево набору» має власний дім — `TelemetryLog.latest_per_tree`
  # (один `DISTINCT ON` на батч). ⚠️ Мемоїзація тут розрахована на життя одного
  # запиту; на довгоживучому обʼєкті вона застаріє мовчки.
  # [FW.2] Хто останній, каже той самий дім. Другий пошук — коли рядка з вершиною вікна повтору немає: після відкату бази
  # вікна бувають новіші за рядки (`06_06 §5.8`).
  # Без мітки `last_seen_at` — nil: її стирає реєстрація біля дерева, тож рядки, що є в журналі, сказано зі столу.
  def latest_telemetry_log
    return if last_seen_at.nil?

    @latest_telemetry_log ||= TelemetryLog.latest_per_tree(id).first || telemetry_logs.order(created_at: :desc).first
  end

  # ⚡ [ГЕОПРОСТОРОВА МАТРИЦЯ]: Трансляція вузла в Stimulus контролер.
  # Стрім скоуплений організацією ВЛАСНИКА дерева — голий `"geospatial_matrix"`
  # роздавав би координати й DID чужого флоту кожному, хто відкрив дашборд
  # (той самий клас, що SEC.25 на телеметрії). ⚠️ Тут доти стояло, що дерево без
  # кластера — «звичайний стан» через `dependent: :nullify` з боку Cluster; ⚖️ присуд
  # 2026-07-30 це скасував: каскад став `restrict_with_error`, і безкластерне дерево
  # не є станом предметної області. Гард нижче лишається як defense-in-depth (колонка
  # ще nullable), але читати його як штатну гілку більше не можна.
  def broadcast_map_update
    return unless latitude.present? && longitude.present?

    # Сам ЗАПИС, а не `organization_id`: імʼя несе ще й епоху [SEC.25 Ф3], а дім
    # імен лишається чистою функцією й у БД не ходить.
    organization = cluster&.organization
    return unless organization # осиротіле дерево: краще без live-вузла, ніж у глобальний ефір

    Turbo::StreamsChannel.broadcast_replace_to(
      TurboStreams::Name.org(:map, organization),
      target: Dashboard::MapNode.dom_id(id),
      html: Dashboard::MapNode.new(tree: self).call
    )
  end

  private

  # [ВИПРАВЛЕНО: Broadcast Storm]: Визначаємо, чи зміна є релевантною для оновлення мапи.
  # Широкомовлення лише при зміні координат, статусу або latest_stress_index.
  # Це скорочує кількість WebSocket-повідомлень з ~10K/годину до ~100/годину.
  # 🔴 [ARCH.84] Множина тригерів = множина КОЛОНОК, які маркер справді рендерить
  # (`Dashboard::MapNode`: lat · lng · status · stress). Доти вона розходилась з
  # payload'ом ОБАБІЧ, і обидві розбіжності тихі:
  #
  # (а) `latest_stress_index` тут НЕ БУЛО — тобто чесний колір стресу не
  #     оновлювався наживо ЖОДНОГО разу, і глядач із відкритим дашбордом бачив
  #     учорашній колір до повного перезавантаження;
  # (б) `latest_voltage_mv` БУВ — хоч [ARCH.99] прибрав `data-charge` з маркера,
  #     тож механізм, збудований саме щоб скоротити броадкасти (Broadcast Storm,
  #     ~10K→~100/год), перемальовував вузол на величину, якої більше не малює.
  #
  # ⊕ Тривога на маркері — не колонка дерева: її приносить сигнал `:alerts`, на який дашборд перечитує себе цілком.
  #
  # ⚠️ Самої правки тут НЕ ДОСИТЬ: писачі стресу йдуть `update_column`/`update_all`,
  # які колбеків не пускають узагалі — тому `InsightGeneratorService` фаєрить
  # броадкаст ЯВНО. Дві причини були незалежні, і фікс однієї не дав би нічого.
  def map_relevant_change?
    saved_change_to_latitude? || saved_change_to_longitude? ||
      saved_change_to_status? || saved_change_to_latest_stress_index?
  end

  def ensure_calibration
    create_device_calibration! unless device_calibration
  end

  # =========================================================================
  # COUNTER CACHE: active_trees_count на Cluster
  # =========================================================================

  def increment_cluster_active_trees_count
    Cluster.where(id: cluster_id).update_all("active_trees_count = active_trees_count + 1")
  end

  def decrement_cluster_active_trees_count
    Cluster.where(id: cluster_id).where("active_trees_count > 0").update_all("active_trees_count = active_trees_count - 1")
  end

  # Counter cache sync на cluster.active_trees_count. Покриває всі дельти:
  #   * status change (active ↔ dormant/removed/deceased) → swap counter same cluster
  #   * cluster change на active tree → decrement old, increment new
  #   * both change → decrement old, conditionally increment new
  #   * cluster: nil → A → increment A (after_create_commit handles initial set)
  # `saved_change_to_*` повертає `[before, after]` коли поле змінилось,
  # nil — якщо без змін. Прямо використовуємо before-значення замість
  # ручного fallback на `*_before_type_cast` (Rails enum віддавав би
  # integer там, де AASM/saved_change віддає string — старий шлях мав
  # подвійний `|| 0` workaround).
  def update_cluster_active_trees_count
    was_active =
      if saved_change_to_status?
        saved_change_to_status.first == "active"
      else
        active?
      end

    old_cluster_id =
      if saved_change_to_cluster_id?
        saved_change_to_cluster_id.first
      else
        cluster_id
      end

    # Декремент: дерево було активним і прив'язаним до кластера.
    if was_active && old_cluster_id
      Cluster
        .where(id: old_cluster_id)
        .where("active_trees_count > 0")
        .update_all("active_trees_count = active_trees_count - 1")
    end

    # Інкремент: дерево зараз активне і прив'язане до кластера.
    if active? && cluster_id
      Cluster
        .where(id: cluster_id)
        .update_all("active_trees_count = active_trees_count + 1")
    end
  end
end
