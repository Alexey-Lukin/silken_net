# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

class TelemetryLog < ApplicationRecord
  # PostgreSQL PK is composite (id, created_at) for declarative partitioning,
  # but Rails should use id alone for lookups, dom_id, and associations —
  # otherwise record.id returns [id, created_at] (дзеркало GatewayTelemetryLog).
  self.primary_key = "id"

  # --- ЗВ'ЯЗКИ (The Neural Links) ---
  belongs_to :tree
  # Зв'язок із Королевою через її UID
  belongs_to :gateway, foreign_key: :queen_uid, primary_key: :uid, optional: true
  # [E.62-патерн — mis-join trap, асоціація вимкнена]:
  # `firmware_version_id` зберігає WIRE-звіт прошивки, а НЕ чистий
  # `bio_contract_firmwares.id`. Post-SEC.20 семантика (firmware/common/fw_report.h):
  # semantic-біт → [reverted:1 | contract_id&0x3FFF] (id ПО МОДУЛЮ 14 біт —
  # звіряй через firmware_report_contract_id, не join); без semantic-біта —
  # legacy C-image константа (стара прошивка), contract-версії НЕ несе.
  # belongs_to по цій колонці повертав би чужий запис — трекінг через
  # хелпери нижче + SemVer-рядки (`Tree.firmware_version`, E.62).
  # belongs_to :bio_contract_firmware, foreign_key: :firmware_version_id, optional: true

  # [SEC.20] Дзеркало fw_report.h — wire-звіт contract-стану (байти 12..13
  # legacy / байт 11 CCM wire-rev2.2, unpacker складає у спільні 16 біт).
  FW_REPORT_SEMANTIC_BIT = 0x8000
  FW_REPORT_REVERTED_BIT = 0x4000
  FW_REPORT_ID_MASK      = 0x3FFF
  # [FW.65] CCM-ера везе той самий звіт у байті 11 `[reverted:1 | id7]` (Fw_Report_To_Ccm7, wire-rev2.2):
  # contract-id там — лише залишок за модулем 128, і порівнювати його з повним id не можна.
  FW_REPORT_CCM_ID_MASK  = 0x7F

  # Contract-id так, як його дозволяє прочитати дріт ери: повний на ECB, залишок на CCM.
  def self.contract_id_label(id, id_mask)
    id_mask == FW_REPORT_ID_MASK ? id : "#{id} (mod #{id_mask + 1})"
  end

  # Звіт нової семантики? (legacy-прошивки шлють C-image константу без біта)
  def firmware_report_semantic?
    firmware_version_id.to_i.anybits?(FW_REPORT_SEMANTIC_BIT)
  end

  # Вузол біжить embedded baseline ПРИ спаленому OTA-припливі — сигнатура
  # auto-fallback (SEC.20): термінальний стан до re-issue версії > спаленої.
  def firmware_report_reverted?
    firmware_report_semantic? && firmware_version_id.to_i.anybits?(FW_REPORT_REVERTED_BIT)
  end

  # Contract-id по модулю 14 біт (nil для legacy-кадрів).
  def firmware_report_contract_id
    return nil unless firmware_report_semantic?
    firmware_version_id.to_i & FW_REPORT_ID_MASK
  end

  # --- СТАТУСИ (The Pulse of Life) ---
  # [SLASH-1] Wire-код 3 пише ВИКЛЮЧНО BIO_STATUS_VM_ERROR (0x60, firmware/soldier/main.c):
  # mruby-crash / VM-OOM / unprovisioned. mruby pack_status_byte повертає лише 0..2;
  # PANIC_FLAG (FW.29) — окремий біт, НЕ статус, і з HW.30 (пʼєзо з Солдата зрізано,
  # ⚖️ 2026-09-29) писача не має: panic-кадр тепер — аномалія прошивки, не пилка.
  # Стара назва tamper_detected інвертувала semantics: софт-збій читався «вандалізмом»
  # (тобто доказом провини жертви OTA-бага).
  enum :bio_status, {
    homeostasis: 0,      # Z у смузі статусу (у ранній моделі — «здоровий хаос»); стану дерева не свідчить [E.64]
    stress: 1,           # Z нижче смуги (у ранній моделі — «посуха»)
    anomaly: 2,          # Z над ρ-відносною стелею (у ранній моделі — «хвороба»)
    vm_error: 3          # Софт-збій прошивки (mruby VM / unprovisioned) — НЕ tamper
  }, prefix: true

  # [UI.16 / I18N.1, 2026-09-06] Дім МІТКИ `bio_status` — локаль-файл, за контрактом
  # `04_04 §12.14`. Скоуп належить домену МОДЕЛІ, а не компонента, який першим його
  # показав: слова «Стрес»/«Гомеостаз» уже жили в корпусі під
  # `trees.chronicle.event_types`, але той скоуп ПРЯМО задокументований як НЕ enum
  # моделі («синтетичний рід події, який виробляє САМ сервіс»), тож позичити його
  # означало б повторити помилку `alerts.badge.severities` — шлях, що бреше про власника.
  #
  # ⚠️ Споживач тут незвичний і саме він диктує форму: живу стрічку телеметрії
  # рендерить SIDEKIQ, де локалі немає, тож `t()` у payload'і був би МЕРТВИМ
  # перекладом (`04_04 §8.1а`). Тому мітку питає СТОРІНКА (у запиті, локаль відома)
  # і публікує її як CSS-властивість — той самий ратифікований механізм, яким уже
  # їдуть підписи колонок (`gaia-labels-published`). Payload лишається locale-free.
  BIO_STATUS_LABEL_SCOPE = "telemetry.bio_statuses"

  # ОДНА деривація ключа на застосунок; fail-open — новий член enum'а рендериться
  # сирим значенням, доки мітка не доїде в локалі.
  def self.bio_status_label(value)
    key = value.to_s
    I18n.t("#{BIO_STATUS_LABEL_SCOPE}.#{key}", default: key)
  end

  # [FW.59] Причина останнього СПРАВЖНЬОГО ребуту Солдата — `diag[7..5]` CCM-кадру (коди й
  # кошик збоїв — `ResetCause`). Стан, а не подія: повторюється КОЖНИМ кадром, доки вузол не
  # ребутнеться знову. NULL — кадр поля не має (ECB-ера), а не «не повідомлено» (`unknown`).
  enum :reset_cause, ResetCause::CAUSES.each_with_index.to_h, prefix: true

  # --- КЛІМАТ (BME280, HW.32 — ADR 02_01 §3.4) ---
  # humidity (% RH), pressure (hPa), vpd (kPa) — усі nullable/sparse: hot-path шле
  # лише VPD-індекс, raw RH/тиск приходять у періодичному climate frame. `vpd` —
  # прямий confounder сокоруху (guard хибного стресу, 05_05 §7).
  # ⚠️ DCI-guard: жодне з цих НЕ входить у Lorenz-Z (firmware↔backend bit-identity).

  # --- ВАЛІДАЦІЇ ---
  # [KENOSIS TITAN]: Валідації видалено з hot path.
  # На масштабі мільйонів пакетів/хв дані перевіряються
  # в TelemetryUnpackerService.valid_sensor_data? до створення запису.
  # ActiveRecord валідації на кожному INSERT — зайві цикли CPU.

  # ⚖️ [FW.66 (Б) · S8] Версія листа й сирий кадр ефіру CCM-рядка законного писача після INSERT не
  # мають, а в корінь тижневого L1-якоря рядок потрапляє без жодного стемпу (пломбу `merkle_leaf`
  # з її гардом знято: писача — зрізом W5, колонку — зрізом W1). Форму пари тримає CHECK
  # `telemetry_logs_leaf_version_shape` (v1 — без кадру, v2 — рівно 30 Б); диспетчер версій —
  # `Mrv::TelemetryLeaf`. S8b: так само поля, що їх лист v2 несе понад кадр, — конверт, вхід
  # формули й бали (жоден писач не оновлює їх після INSERT).
  attr_readonly :raw_record, :leaf_version, :qatt_envelope_sha256, :ema_delta_t_s, :growth_points

  # --- ПОРЯДОК ПРИСТРОЮ ---
  # [FW.2 · ARCH.35] Рядки лягають у порядку ПРИЙОМУ, а бэклог кільця Королеви приходить після живих кадрів, тож «що було
  # раніше» на CCM каже лише номер кадру — байти 5..7 запису ефіру (`[DID:4][gossip:1][FC:3 BE]`). ECB-рядок номера не
  # має, там порядок — прийом. ⚠️ Нова епоха ключа лічить спочатку: порівнюй номери лише в межах `epoch_frames`.
  FRAME_COUNTER_SQL = "(get_byte(telemetry_logs.raw_record, 5) * 65536 + get_byte(telemetry_logs.raw_record, 6) * 256 " \
                      "+ get_byte(telemetry_logs.raw_record, 7))"

  def frame_counter = raw_record && ("\x00".b + raw_record.byteslice(5, 3)).unpack1("N")

  # Кадри дерева тієї самої епохи ключа. Епохи рядок не несе, а межу її знає вікно повтору: воно народжується з першим
  # прийнятим кадром нової, і той же кадр закриває двері старій.
  def epoch_frames
    began_at = CcmReplayWindow.where(device_uid: tree.did, created_at: ..created_at).maximum(:created_at)
    TelemetryLog.where(tree_id: tree_id, created_at: began_at..)
  end

  # Усе, що вже лягло з виміряного ПІСЛЯ цього кадру, — найближчий за номером перший.
  def newer_frames = epoch_frames.where("#{FRAME_COUNTER_SQL} > ?", frame_counter).order(Arel.sql(FRAME_COUNTER_SQL))

  # --- ПОРОГИ АНАЛІТИКИ ---
  # ⛔ [ARCH.84] `ACOUSTIC_CALM_MAX` (20) і `HEALTHY_TEMP_MAX_C` (50) знято разом
  # із `healthy?` — обидва були bootstrap-числами того самого коміту 2026-03-02,
  # без калібрувального сліду. Новіший код тієї ж платформи вже так не робить:
  # acoustic-term у `InsightGeneratorService` ЗНЯТО 2026-08-16 (05_05 §7): твердження
  # без вимірювача знімають, а не калібрують. Третім пішов
  # `ACOUSTIC_STORM_MIN` (50) — разом зі скоупом `anomalies`, у якого не було
  # жодного викликача (FW.65, 2026-09-27).

  # --- СКОУПИ (The Analytical Eyes) ---
  # Індекс: index_telemetry_logs_on_tree_id_and_created_at
  scope :recent, -> { order(created_at: :desc) }

  # [PERF.1] Останній рядок на КОЖНЕ дерево набору — ОДИН `DISTINCT ON` замість
  # N окремих `ORDER BY created_at DESC LIMIT 1`. Дім саме тут, бо `Tree#latest_telemetry_log`
  # відповідає на це питання для ОДНОГО дерева й у циклі вироджується в N+1.
  #
  # 🔒 **Стеля названа, бо інакше зелений план читався б як «запруніли»:** межі по
  # `created_at` тут НЕМАЄ і бути не може — питання саме́ звучить «останній, хоч би
  # коли він був», тож будь-яке вікно ЗМІНИЛО Б ВІДПОВІДЬ (дерево, що мовчить довше
  # вікна, віддало б порожньо замість останнього відомого рядка). Це рівно та пастка,
  # на якій PERF.1 уже спіткнувся з `2.months` у `previous_lorenz_state_for`. Отже
  # виграш тут — у КІЛЬКОСТІ запитів (N → 1), а не в обсязі скану: партиції
  # проходяться всі, як і доти. Дешевший план потребує іншої форми — денормалізованого
  # вказівника на Дереві (дзеркало `latest_stress_index`) — окреме рішення з власною
  # ціною (старіння писача); заводити лише при виміряному болі, не превентивно.
  #
  # [FW.2 · ARCH.35] «Останній» на CCM — кадр, якого не обігнав новіший: вершина вікна повтору (`CcmReplayWindow#top_fc`)
  # НАЙНОВІШОЇ епохи ключа. Нова лічить спочатку й колись повторює номер старої, тож рядок мусив і лягти вже за неї. Між
  # вершиною та ECB-рядками судить вставка, як і доти. ⛔ Підзапит — лише про ці дерева: без межі Postgres хешує вікна
  # всього флоту на кожен конверт.
  scope :latest_per_tree, ->(tree_ids) {
    tops = CcmReplayWindow.joins("JOIN trees ON trees.did = ccm_replay_windows.device_uid").where(trees: { id: tree_ids })
                          .select("DISTINCT ON (trees.id) trees.id AS tree_id, ccm_replay_windows.top_fc, ccm_replay_windows.created_at")
                          .order("trees.id, ccm_replay_windows.key_epoch DESC")
    with(tops: tops).where(tree_id: tree_ids)
      .joins("LEFT JOIN tops ON tops.tree_id = telemetry_logs.tree_id")
      .where("telemetry_logs.raw_record IS NULL OR " \
             "(#{FRAME_COUNTER_SQL} = tops.top_fc AND telemetry_logs.created_at >= tops.created_at)")
      .select("DISTINCT ON (telemetry_logs.tree_id) telemetry_logs.*").order(:tree_id, created_at: :desc)
  }

  # ⊕ [DOC-T.131 · W1] One-Home звертання за ВІДОМИМ рядком (`.partition_pruned`, секундне вікно
  # з `created_at_iso`) знято разом з останнім викликачем (мінт-воркери) — як у
  # `GatewayTelemetryLog`, хелпер без жодного id-звертання був би важелем без пускача;
  # перший новий викликач і буде приводом повернути його (тіло — тег `pre-w1-cut-2026-12-04`).
  # Гейт — `spec/quality/partition_key_discipline_spec.rb`.

  scope :in_timeframe, ->(start_time, end_time) { where(created_at: start_time..end_time) }

  # --- МЕТОДИ (Topology Analysis) ---

  # Стартовий TTL пакета на дроті — дзеркало firmware/soldier/main.c
  # (DEFAULT_TTL / PANIC_TTL); значення правити там, тут лише читати.
  INITIAL_TTL_NORMAL = 3
  INITIAL_TTL_PANIC  = 5

  # Чи пройшов пакет через Mesh-ретрансляцію інших дерев: кожен hop
  # декрементує TTL, тож прибуття з TTL нижче стартового = релей.
  # Стартовий TTL залежить від типу пакета — звичайний народжується з 3,
  # панічний з 5 (panic персиститься з PanicFlag StatusByte, FW.29).
  def relayed_via_mesh?
    mesh_ttl < (panic? ? INITIAL_TTL_PANIC : INITIAL_TTL_NORMAL)
  end

  def reset_fault? = ResetCause.fault?(reset_cause)

  # ⚖️ [FW.59, 2026-10-10 — врізка під `AlertDispatchService` у 04_02] Алерт на ПЕРЕХОДІ, не на
  # кадрі: попередній ДОЇХАЛИЙ кадр того ж дерева несе іншу причину або його немає (перший
  # CCM-кадр після фліпу, що вже несе збій, — перехід). Дерево в стані збою платить цей запит
  # КОЖНИМ кадром, тож спершу закрите вікно (зрізає партиції разом із default, скіл
  # telemetry-pipeline #6), а безмежний пошук — лише коли у вікні попередника немає.
  # [FW.2] «Попередній» — за номером кадру (причину несе лише CCM): за прийомом старий кадр зі старою
  # причиною, що ліг після живого, робив би наступний живий «новим» збоєм. Тому й вікну віримо, лише
  # коли в ньому кадр із номером на один меншим: сусід міг лягти ще до вікна, а в ньому — сам бэклог.
  PREVIOUS_FRAME_WINDOW = 2.days

  def reset_cause_changed_since_previous_frame?
    older = epoch_frames.where("#{FRAME_COUNTER_SQL} < ?", frame_counter).order(Arel.sql("#{FRAME_COUNTER_SQL} DESC"))
    number, cause = older.where(created_at: (created_at - PREVIOUS_FRAME_WINDOW)..).pick(Arel.sql(FRAME_COUNTER_SQL), :reset_cause)
    cause = older.pick(:reset_cause) unless number == frame_counter - 1
    cause != reset_cause
  end

  # Гарячий кадр на дереві з відкритою пожежною тривогою: той самий вогонь чи новий? Новий — якщо відтоді, як про
  # старий сказали, був ВИМІРЯНИЙ кадр, холодніший за поріг, або дві доби не виміряли нічого: помилка в цей бік коштує
  # зайвого листа, в інший — тиші. 🔴 Судимо стан від оголошення, а не перехід від попереднього кадру: перехід дає ОДНУ
  # спробу, і збій бази саме на ньому лишав новий вогонь без листа й сирени до кінця горіння — наступний кадр був уже
  # гарячим після гарячого. ⚠️ `announced_at` — годинник ОБРОБКИ: мітка рядка — його вставка.
  #
  # @param burning_since [Time] прийом кадру, з якого вогонь почався: після відмови бази батчі лягають не за порядком, і
  #   холодний кадр, прийнятий РАНІШЕ, вогню не переривав. Час прийому знає конверт; рядок без нього судимо за вставкою.
  # @param since_frame [Integer, nil] номер кадру, з яким про вогонь сказали, — лише тієї самої епохи ключа. Тоді судить
  #   номер: холодний кадр бэклогу лягає після вогню, хоч виміряний до нього, а холодний, новіший за гарячий кадр бэклогу,
  #   ліг ще до оголошення. `burning_since` тоді — прийом НАЙРАНІШОГО з новіших, тож жодного з них вікно не ріже.
  # @param burned_by [Time] мить, до якої горіло: бэклог лягає й за кілька діб, а дві доби без виміру лічимо до вогню.
  def heat_interrupted_since?(announced_at, limit, burning_since:, since_frame: nil, burned_by: created_at)
    measured = TelemetryLog.where(tree_id: tree_id).where.not(temperature_c: nil)
    if since_frame
      measured = measured.where(created_at: burning_since..created_at)
                         .where("#{FRAME_COUNTER_SQL} BETWEEN ? AND ?", since_frame + 1, frame_counter)
      cold = measured.where(temperature_c: ...limit)
    else
      measured = measured.where(created_at: announced_at..created_at)
      before_the_fire = QattEnvelope.where("qatt_envelopes.sha256 = telemetry_logs.qatt_envelope_sha256")
                                    .where(received_at: ...burning_since)
      cold = measured.where(temperature_c: ...limit).where.not(before_the_fire.arel.exists)
    end
    return true if cold.exists?

    landed = measured.where(created_at: announced_at..).order(:created_at).pluck(:created_at)
    [ announced_at, *landed.map { |at| [ at, burned_by ].min } ]
      .each_cons(2).any? { |earlier, later| later - earlier > PREVIOUS_FRAME_WINDOW }
  end

  # = :::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::
  # SELF-HEALING INTELLIGENCE (Recovery Protocols)
  # = :::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::

  # ⛔ [ARCH.84, ⚖️ присуд founder 2026-08-16] Anti-flapping-петлю знято ЦІЛКОМ:
  # `healthy?` · `optimal?` · `recovery_confirmed?` · `OPTIMAL_Z_BAND` ·
  # `HEALTHY_TEMP_MAX_C` · `ACOUSTIC_CALM_MAX` + колонка `trees.health_streak`
  # + писач `TelemetryUnpackerService#update_health_streak!`.
  #
  # 🔴 Підстава — НЕ «нуль читачів»: продакшну не було, тож це вимір
  # недобудованості, а не смерті. Знято тому, що КОНСТРУКЦІЯ хибна — сигнал
  # закриття не спростовує сигнал відкриття:
  #   · `severe_drought` народжувався ДВОМА гілками (пристрійний `z < 2.0` АБО
  #     серверний `Attractor.homeostatic?` поза per-family смугою), а `healthy?`
  #     другу не перевіряв ЖОДНОГО разу — ⚠️ друга гілка знята 2026-09-05 (E.64), а перша —
  #     2026-10-10 (FW.66 (Б): `severe_drought` без авто-писача),
  #     тож підстава лишається чинною ЯК ІСТОРІЯ рішення ARCH.84, а не як опис коду — для родини з `critical_z_min > 2.0`
  #     стрік ріс, ПОКИ причина тривоги тривала;
  #   · `entropy_anomaly` — інший рівень агрегації: Shannon по кластеру за добу
  #     проти трьох пакетів одного дерева. ⚠️ Сам той тип знято 2026-09-05 (писача
  #     більше немає), тож і ця нога — історія рішення ARCH.84, а не опис коду.
  # ⊕ Каденс Солдата енергетичний, не календарний: «3 пакети» = від ~2 хв до
  # 2+ діб, і вікно розтягується САМЕ тоді, коли дерево хворе (EBFC живиться
  # соком). Плюс sentinel-нуль [ARCH.41-B] фабрикував «спокійні» пакети, які
  # інкрементували лічильник.
  # ⚠️ Не відроджувати як «майже готову фічу» — підстава вище (критерій закриття
  # мусить спростовувати критерій відкриття). Друга підстава — суддя-людина, бо
  # біо-тривога була ВОРОТАМИ перед незворотною страховою виплатою (INS.1), —
  # пішла зі зрізом W3 (DOC-T.131, 2026-12-02). Прецедент форми дослівний —
  # `EwsAlert` `actuator_stuck`: «Машинного resolve НЕМА свідомо».
  # Повний розбір і чотири рамки виміру → `00_07` ARCH.84.
end
