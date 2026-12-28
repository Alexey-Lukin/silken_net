# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "resolv"
require "sidekiq/api"

class Gateway < ApplicationRecord
  include AASM
  include Firmwareable
  include GeoLocatable
  include NormalizeIdentifier

  # Polymorphic identifier для UI/serializers (див. Tree#display_identifier).
  alias_attribute :display_identifier, :uid

  # --- ЗВ'ЯЗКИ (The Fabric of the Forest) ---
  belongs_to :cluster

  # Zero-Trust: Унікальний ключ для розшифровки батчів (DID Королеви = device_uid ключа)
  has_one :hardware_key, foreign_key: :device_uid, primary_key: :uid, dependent: :destroy

  # Дерева в секторі (через кластер) — використовується у вьюхах для відображення підлеглих
  has_many :trees, through: :cluster

  # Телеметрія дерев та власна діагностика Королеви
  has_many :telemetry_logs, foreign_key: :queen_uid, primary_key: :uid, dependent: :nullify
  has_many :gateway_telemetry_logs, foreign_key: :queen_uid, primary_key: :uid, dependent: :delete_all
  # rubocop:disable Rails/HasManyOrHasOneDependent -- це READ-проєкція «останній
  # рядок», а не володіння: знищенням журналу відає сусідній
  # `has_many :gateway_telemetry_logs, dependent: :delete_all`. `dependent:` тут
  # означав би «знести лише найсвіжіший запис», що не є ніяким наміром.
  has_one :latest_gateway_telemetry_log, -> { order(created_at: :desc) },
          class_name: "GatewayTelemetryLog", foreign_key: :queen_uid, primary_key: :uid
  # rubocop:enable Rails/HasManyOrHasOneDependent

  # [ВИПРАВЛЕНО]: Знищення Журналу Обслуговування (Аудит).
  # Використовуємо :restrict_with_error, щоб зберегти історію витрат та ремонтів.
  #
  # ⚠️ Тут стояло «Королеву можна списати (`status: :retired`)» — такого стану НЕМАЄ:
  # `state` несе лише операційні значення (`idle`/`active`/`updating`/`maintenance`/
  # `faulty`), і петля між ними замкнена без точки виходу. У Дерева життєвий цикл є
  # (AASM `decommission!` → `removed`), у Королеви — ні, і `EcosystemHealingWorker`
  # гейтує ту гілку на `target.is_a?(Tree)`, тож `MaintenanceRecord(decommissioning)`
  # на шлюз створюється, валідується й НЕ РОБИТЬ НІЧОГО — журнал стверджує дію, якої
  # не сталося. Потрібен один термінальний trust-revocation стан (вкрадена Королева
  # тримає у флеші CoAP-ключ, QATT-seed і KEYB усього кластера, а Dual-Key Grace без
  # фізичного re-provision не гасне ніколи) → `00_07` ARCH.76.
  has_many :maintenance_records, as: :maintainable, dependent: :restrict_with_error
  # [FW.66 (Б) · S8b] Підписані конверти атестованих батчів — доказ листа Меркла v2; шлюз із ними
  # не видаляється (FK стоїть у схемі — без цього рядка падав би DB-винятком замість валідації).
  has_many :qatt_envelopes, dependent: :restrict_with_error

  has_many :actuators, dependent: :destroy
  has_many :actuator_commands, through: :actuators, source: :commands

  # --- СТАНИ (The Sovereign States) ---
  enum :state, {
    idle: 0,        # Очікування / Сон
    active: 1,      # Передача телеметрії
    updating: 2,    # Прийом OTA чанків (Busy)
    maintenance: 3, # Технічне обслуговування
    faulty: 4       # Апаратний збій / вичерпано ретраї OTA
  }, default: :idle

  # =========================================================================
  # ЖИТТЄВИЙ ЦИКЛ ШЛЮЗУ (AASM State Machine)
  # =========================================================================
  aasm column: :state, enum: true, whiny_persistence: true do
    state :idle, initial: true
    state :active
    state :updating
    state :maintenance
    state :faulty

    # Шлюз активно передає телеметрію
    event :wake do
      transitions from: :idle, to: :active
    end

    # Повернення в режим сну
    event :sleep do
      transitions from: :active, to: :idle
    end

    # Початок OTA оновлення
    event :begin_update do
      transitions from: [ :idle, :active ], to: :updating
    end

    # Завершення OTA (повернення в idle)
    event :finish_update do
      transitions from: :updating, to: :idle
    end

    # Перехід у режим обслуговування
    event :enter_maintenance do
      transitions from: [ :idle, :active, :faulty ], to: :maintenance
    end

    # Повернення з обслуговування
    event :exit_maintenance do
      transitions from: :maintenance, to: :idle
    end

    # Апаратний збій
    event :report_fault do
      transitions from: [ :idle, :active, :updating, :maintenance ], to: :faulty
    end

    # [ARCH.54 Шар 0] Повернення в ефір після faulty: sweeper бачить свіжий
    # last_seen_at і повертає шлюз у стрій (idle — wake підніме в active).
    event :recover do
      transitions from: :faulty, to: :idle
    end
  end

  # --- КОНСТАНТИ ---
  # Zero-Trust: Формат UID відповідає апаратній специфікації шлюзу (SNET-Q-[8 hex digits])
  UID_FORMAT = /\ASNET-Q-[0-9A-F]{8}\z/
  LOW_POWER_MV = 3300  # Поріг критичного рівня енергії шлюзу

  # --- КОЛБЕКИ ТА ВАЛІДАЦІЇ ---
  normalize_identifier :uid

  validates :uid, presence: true, uniqueness: true,
            format: { with: UID_FORMAT, message: :must_match_hardware_format }
  validates :config_sleep_interval_s, presence: true, numericality: { greater_than_or_equal_to: 60 }

  # IP адреса модему SIM7070G (Starlink/LTE)
  validates :ip_address, format: { with: Resolv::AddressRegex }, allow_blank: true

  # Переведену в новому кластері ще не чув ніхто, а міткою живості судять, чи чують КЛАСТЕР: з чужою глухий здавався б
  # чутним, і повістку діставало б кожне його дерево. Доти, доки не озветься, вона тут — щойно поставлена.
  before_update(if: :will_save_change_to_cluster_id?) { self.last_seen_at = nil }
  after_update :leave_old_cluster_orders_behind, if: :saved_change_to_cluster_id?

  # --- СКОУПИ (The Watchers) ---
  # [ВИПРАВЛЕНО]: Індексоване обчислення порогу (make_interval замість string-concat).
  #
  # 🔴 [ARCH.115, ⚖️ 2026-08-29] БАЗУ ЗМІНЕНО: вікно рахується від ВИМІРЯНОГО каденсу
  # прошивки, а не від колонки `config_sleep_interval_s`. Підстава — не стиль:
  # **`grep sleep_interval firmware/` дає НУЛЬ.** Прошивка тієї колонки не читає взагалі,
  # і downlink'а, який доніс би її до Королеви, не існує; реальний каденс зашитий
  # компайл-тайм таймером `FLUSH_INTERVAL_MS` (3 600 000) + jitter (60 000). Тобто шлюз,
  # провіжінений на 3600, і шлюз на 300 флашать ОДНАКОВО — колонка була Rails-side
  # переконанням про пристрій, а не його поведінкою.
  #
  # 🔑 Присуд уже стояв У СУСІДНЬОМУ ДОМІ й просто не доїхав сюди: `Downlink::
  # PendingQueueService::WORST_CASE_POLL_INTERVAL_S` несе той самий вимір із тим самим
  # обґрунтуванням, бо там питали «чи встигне downlink». Питання «чи живий шлюз» жило
  # в іншому домі, і вимір туди не поїхав — саме тому тут стоїть ОДНЕ джерело на обидва.
  #
  # ⚠️ Люфт 20% лишився — змінилась база. Наслідок ARCH.115 треба знати обома боками:
  # для прод-дефолту колонки (3600) вікно майже не змінилось, а для сідового шлюзу (1800)
  # РОЗШИРИЛОСЬ удвічі, і саме там жив дефект — здорова
  # Королева ~25 хв щогодини числилась `offline`, що давало хибний critical `queen_offline`,
  # виключало її з `ota_deployable` і робило `EmergencyResponseService.deliverable?`
  # хибним на пожежному протоколі.
  # ⛔ Не повертати колонку в цей вираз, доки прошивка її не читає: спершу downlink-тракт
  # доставки конфігу, і аж тоді вона стає ВИМІРОМ, а не переконанням.
  #
  # 🔴 [FW.64, ⚖️ делеговано 2026-09-28] База — інтервал між ШТАМПАМИ, а не лише таймер:
  # прошивка планує наступний флаш від КІНЦЯ попереднього, а штамп ставить прийом флашу
  # (момент інтейку — ARCH.59 лік 2; доти — його обробка), тож між двома штампами лежить
  # таймер + тривалість флашу (скіл `backend`, гоча #88).
  # Тривалість — адитивний член; у годинному вікні вона ховалась у люфті (190 с < 20 % від
  # 3660), а на ратифікованих 660 с люфт (132 с) її вже не вміщує: 660 × 1.2 = 792 <
  # 660 + 190 — здорова Королева числилась би `offline`, тобто той самий клас, що вище.
  def self.liveness_window_for(poll_interval_s)
    ((poll_interval_s + Downlink::PendingQueueService::FLUSH_SESSION_BUDGET_S) * 1.2).round
  end

  LIVENESS_WINDOW_S = liveness_window_for(Downlink::PendingQueueService::WORST_CASE_POLL_INTERVAL_S)

  # [ARCH.59 лік 2, ⚖️ founder 2026-12-18 «Прийом + латентність»] Вікно живості «зараз» =
  # `LIVENESS_WINDOW_S` + поточна латентність черги `uplink`. Штамп ставиться моментом ПРИЙОМУ
  # (`mark_seen!(at:)`), тож під беклогом наш тракт ще не обробив пакети, які шлюз уже надіслав, —
  # без добавки живу Королеву читали б `offline` накази оператора й протокол реагування. Після
  # дренажу латентність ≈ 0, і мертву Королеву видно одразу (штамп часом виконання ховав її ще
  # на вікно). Один дім для предиката й обох скоупів (скіл `backend`, гоча #10).
  def self.liveness_window_now_s
    LIVENESS_WINDOW_S + uplink_latency_s.ceil
  end

  # Латентність `uplink` (с) — кеш у процесі на `UPLINK_LATENCY_TTL_S`, щоб список шлюзів не
  # ходив у Redis на кожен рядок; Redis недоступний → 0, тобто голе вікно (і попередження раз на
  # TTL). Sidekiq радить не вживати Data API в бізнес-логіці через ціну — тут це один LINDEX на
  # процес раз на TTL. Значення пишеться ДО мітки часу, а мітка — ПІСЛЯ читання: інакше другий
  # потік у вікні першого читання отримав би `nil`, а таймаут Redis одразу знецінював би кеш.
  UPLINK_LATENCY_TTL_S = 5

  def self.uplink_latency_s
    now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    return @uplink_latency_s if @uplink_latency_read_at && now - @uplink_latency_read_at < UPLINK_LATENCY_TTL_S

    # Від'ємна латентність — розбіжність годинників enqueuer'а й читача, не «черга з майбутнього».
    @uplink_latency_s = [ Sidekiq::Queue.new("uplink").latency.to_f, 0.0 ].max
    @uplink_latency_read_at = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    @uplink_latency_s
  rescue StandardError => e
    Rails.logger.warn "⚠️ [Gateway] Латентність черги uplink не прочиталась (#{e.class}) — вікно живості без добавки."
    @uplink_latency_s = 0.0
    @uplink_latency_read_at = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    @uplink_latency_s
  end

  scope :online, -> {
    where("last_seen_at >= CURRENT_TIMESTAMP - make_interval(secs => ?)", liveness_window_now_s)
  }

  scope :offline, -> {
    where("last_seen_at IS NULL OR last_seen_at < CURRENT_TIMESTAMP - make_interval(secs => ?)", liveness_window_now_s)
  }

  # Королеви, чия мовчанка за базою ще триває: `faulty`, тривога відкрита або закрита людиною, але без повернення. Дві
  # останні бувають і без першого — шлюз тим часом узяли на обслуговування, — а кінчає всі три те саме: ефір
  # (`GatewayStalenessSweepWorker.return_to_service!`).
  scope :declared_silent, -> {
    told = EwsAlert.where(alert_type: EwsAlert::COMMS_SILENCE_TYPES)
                   .where("ews_alerts.cluster_id = gateways.cluster_id AND ews_alerts.message_params ->> 'uid' = gateways.uid")
    faulty.or(where(told.unresolved.or(told.closed_without_end("returned_at")).arel.exists))
  }

  scope :ready_for_commands, -> { idle.online }

  # [ARCH.75 · ARCH.109] Королева прийшла по накази: свіжий poll із чинним HMAC під її KEYC (пише `CoapGate`). ⛔ Живості
  # він НЕ доводить і `last_seen_at` не рухає: MAC poll-а свіжості не несе (шапка `Downlink::PullMac`), тож його повтор
  # гасив би сторож тиші над мертвою Королевою. Вікно — те саме, що в живості (poll іде слідом за флашем), але без
  # латентності `uplink`: мітку ставить сам демон у мить poll-а.
  # ⚠️ Стеля: двома перехопленими poll-ами навперемін мітку можна тримати свіжою й за мертвою Королевою — її накази
  # тоді чекають, доки повтори тривають, а `queen_offline` горить (ціна й межі — `04_01`, рядок `polling?`).
  scope :polling, -> { where(last_poll_at: LIVENESS_WINDOW_S.seconds.ago..) }

  # [SEC.20] Придатний для OTA-кампанії: уже озивався з цього кластера + не в сервісних станах
  # (`COMMAND_REFUSING_STATES`) + не тягне старішої версії (`updating`).
  # Голос — це адреса й мітка живості: адресу пише перший доказ, а мітку стирає переїзд. Без нього наказ лише спалив би
  # версію кластера: переведена Королева ще може стояти на старому місці чи на стенді.
  # Останнє береже не образ — нову Королева почала б із чистого буфера
  # (`Queen_Ota_Campaign_Dawn`), — а збирання на деревах: ті, що вже почали стару, лишились би здебільшого без обох.
  # Чи забирати таку Королеву, — ⚖️ 04_03 §5.7, чекає на відповідь founder-а.
  scope :ota_deployable, -> {
    where.not(ip_address: [ nil, "" ]).where.not(last_seen_at: nil)
      .where.not(state: COMMAND_REFUSING_STATES + %w[updating])
  }

  # [ARCH.75, ⚖️ founder 2026-10-24] Межа ОДИНОЧНИХ наказів — один дім на обидва тракти
  # (оператор і ERS) та OTA-кампанію вище. Шлюз на обслуговуванні свіп тиші свідомо не
  # судить, тож наказ за ним, якщо шлюз змовкне, помер би без сліду; `faulty` уже оголосив
  # втрату звʼязку, навіть коли вікно живості ще не сплило (HeliumSos), і його pending
  # добиває прибиральник. `updating` одиночному наказу не заважає.
  # ⊕ [ARCH.75 · ARCH.109] Виняток один: `faulty`, що далі поллить. Присуд — про втрачений звʼязок, а Королева без чинного
  # підпису QATT стає `faulty`, не втративши його: живості без доказу немає, та по накази вона приходить. SOS через
  # Helium мітку знімає (`HeliumSosWorker`), тож випадок, який присуд назвав, лишається відмовою.
  COMMAND_REFUSING_STATES = %w[maintenance faulty].freeze

  def refuses_commands?
    state.in?(COMMAND_REFUSING_STATES) && !(faulty? && polling?)
  end

  # --- МЕТОДИ (Intelligence) ---

  # [ВИПРАВЛЕНО: Race Condition + Performance]:
  # GREATEST гарантує детермінованість при дубльованих пакетах через Starlink Direct to Cell.
  # update_all обходить колбеки ActiveRecord — блискавичне оновлення на hot path телеметрії.
  # [ARCH.59 лік 2] `at:` — момент ПРИЙОМУ пакета інтейком (job-аргумент), не виконання джоби:
  # штамп часом виконання «оживляв» шлюз заднім числом на беклозі черги й сліпив dead-man switch.
  # Без мітки (bench/HIL) — «зараз». SQL монотонний (`GREATEST`), рядок у памʼяті — теж max.
  # ⛔ Приймальний тракт кличе `heard!`: голий штамп зсуває «останній голос» кластера, від якого той рахує.
  def mark_seen!(new_ip: nil, voltage_mv: nil, at: nil)
    seen_at = at || Time.current
    # Повтор батча буває старший на години (`UplinkRetryPolicy`): його адреса й напруга свіжіших не затирають.
    newest = last_seen_at.nil? || last_seen_at <= seen_at

    set_clauses = [ "last_seen_at = GREATEST(COALESCE(last_seen_at, ?), ?)" ]
    bind_values = [ seen_at, seen_at ]

    if new_ip.present?
      set_clauses << "ip_address = CASE WHEN last_seen_at > ? THEN ip_address ELSE ? END"
      bind_values.push(seen_at, new_ip)
    end

    if voltage_mv.present?
      set_clauses << "latest_voltage_mv = CASE WHEN last_seen_at > ? THEN latest_voltage_mv ELSE ? END"
      bind_values.push(seen_at, voltage_mv)
    end

    self.class.where(id: id).update_all([ set_clauses.join(", "), *bind_values ])

    # Синхронізуємо in-memory стан без reload для швидкодії на hot path
    self.last_seen_at = [ last_seen_at, seen_at ].compact.max
    self.ip_address = new_ip if new_ip.present? && newest
    self.latest_voltage_mv = voltage_mv if voltage_mv.present? && newest
  end

  # [ARCH.75 · ARCH.109] Почули САМЕ цю Королеву (чинний підпис або рядок, що ліг): штамп живості, а
  # оголошену мовчазною — ще й у стрій, ТУТ, до сповіщень кадру, а не найближчим свіпом. Доти перша
  # пожежа після одного пропущеного флашу діставала `emergency_response_gateway_faulty`: Королеву вже
  # чути, стан зняв би лише свіп за ≤ 5 хв, а повтору немає — наступні кадри є дублями тієї ж тривоги.
  # ⛔ Правила «`faulty` відмовляє» (`COMMAND_REFUSING_STATES`) це не послаблює: коротшає сам стан, і межа
  # «чути» — `online?`, та сама, що в скоупі свіпу (батч, що перележав вікно в черзі, не повертає).
  # Стан питаємо в БАЗИ: рядок у памʼяті старший за батч, і свіп міг оголосити її мовчазною, доки той розпаковувався.
  def heard!(new_ip: nil, at: nil)
    end_closed_silences!(at || Time.current)
    mark_seen!(new_ip: new_ip, at: at)
    GatewayStalenessSweepWorker.return_to_service!(self) if self.class.declared_silent.exists?(id)
  end

  # [SEC.20] Кампанію й накази видавали попередньому кластеру: лишена, кампанія пакувалась би під печаткою нового, а перший же
  # poll відкрив би клапан, якого тут ніхто не просив. SQL-ем, бо диспетчер і poll пишуть повз завантажений рядок. Сервіс і
  # несправність переїзд не лікує, а «Стоп» береже сам пристрій, тож вони лишаються.
  def leave_old_cluster_orders_behind
    self.class.where(id: id).update_all([ "pending_firmware_id = NULL, ota_started_at = NULL, state = CASE state WHEN ? THEN ? ELSE state END",
                                          self.class.states[:updating], self.class.states[:idle] ])
    actuator_commands.pending.not_priority_override.find_each { |order| order.fail!("Королеву переведено в інший кластер") }
  end
  private :leave_old_cluster_orders_behind

  # Тривогу про мовчанку людина закрила, коли кластера вже не чув ніхто, — кінчає мовчанку перший голос по тому, чий би
  # він не був: замінену Королеву чує наступниця. Без цього дні, коли слухати не було кому, лягали деревам у тишу, і
  # перший же пульс наступниці розсилав повістки на весь кластер. Поруч чула сусідка — кінцем лишається закриття.
  # ДО штампа, бо від нього «останній голос» уже інший: збій посередині поверне батч на повтор, і той допише.
  def end_closed_silences!(voice)
    last_voice = self.class.where(cluster_id: cluster_id).maximum(:last_seen_at)
    deaf_since = last_voice + LIVENESS_WINDOW_S if last_voice
    EwsAlert.where(cluster_id: cluster_id, alert_type: EwsAlert::COMMS_SILENCE_TYPES, resolved_at: deaf_since..voice)
            .silence_ended!("cluster_heard_at", voice)
  end
  private :end_closed_silences!

  # [ARCH.115] Те саме вікно, що в скоупах `online`/`offline` — і спільна константа тут
  # несуча, а не охайність: предикат і скоуп відповідають на ОДНЕ питання, тож
  # розходження між ними давало б рядок, видимий у списку й «мертвий» у деталці.
  def online?
    return false if last_seen_at.nil?

    last_seen_at >= self.class.liveness_window_now_s.seconds.ago
  end

  # Мітка poll-а свіжа — дзеркало `scope :polling`.
  def polling?
    last_poll_at.present? && last_poll_at >= LIVENESS_WINDOW_S.seconds.ago
  end

  # Чи є кому забрати наказ: доведена живість АБО свіжий poll. Питання «чи жива» — `online?`, і це різні питання.
  def reachable?
    online? || polling?
  end

  # Розрахунок наступного вікна зв'язку (Projected Pulse)
  def next_wakeup_expected_at
    last_seen_at ? last_seen_at + config_sleep_interval_s.seconds : nil
  end

  # Чи потребує Королева уваги патрульного?
  def system_fault?
    # [SLASH-1 2026-09-04] Родина, не один тип: кошик `system_fault` розколюється
    # за атрибуцією, а це питання про ВИДИМІСТЬ — див. `EwsAlert::GATEWAY_FAULT_TYPES`.
    # ⚠️ [FW.59] `tree_id: nil` — предикат про КОРОЛЕВУ, тож читає лише
    # cluster-level події. Дзеркало вже наявного звуження в `GatewayTelemetryWorker`
    # («стоячий tree-scoped алерт — чужий сигнал»); тут його бракувало, і родина
    # з `firmware_fault` імпортувала б у нього Солдатські `vm_error`.
    cluster&.ews_alerts&.unresolved
           &.where(alert_type: EwsAlert::GATEWAY_FAULT_TYPES, tree_id: nil)&.exists? ||
      battery_critical?
  end

  # [ВИПРАВЛЕНО]: Блискавична перевірка без SQL запитів до логів.
  # Використовуємо денормалізовану колонку latest_voltage_mv.
  # ⚠️ [ARCH.99] СТЕЛЯ, названа явно: гілка сьогодні НЕ виконується — писача
  # колонки не існує (`GatewayTelemetryWorker`: «пульс v2 напруги не несе — нема
  # ADC»), тож `.present?` завжди хибний і `system_fault?` зводиться до перевірки
  # алертів. Це fail-closed у безпечний бік і свідомо: предикат чекає залізного
  # тракту, а не мертвий. ⊥ НЕ те саме, що зняте у Tree: там величину міряли й
  # вона не могла відповісти на питання, тут її просто ще не міряють.
  # Живий сигнал стану шлюза доти — тиша: `Gateway.offline` +
  # `GatewayStalenessSweepWorker` (dead-man switch, `06_08 §1.3`).
  def battery_critical?
    latest_voltage_mv.present? && latest_voltage_mv < LOW_POWER_MV
  end
end
