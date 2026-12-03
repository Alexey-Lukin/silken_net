# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

class TelemetryLog < ApplicationRecord
  # PostgreSQL PK is composite (id, created_at) for declarative partitioning,
  # but Rails should use id alone for lookups, dom_id, and associations —
  # otherwise record.id returns [id, created_at] (дзеркало BlockchainTransaction).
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

  # [BLOCKER-12 FIX]: Enum для oracle_status замість plain string.
  # Забезпечує type safety, Rails-level валідацію та автоматичні scope-методи.
  enum :oracle_status, {
    pending: "pending",
    dispatched: "dispatched",
    fulfilled: "fulfilled",
    failed: "failed"
  }, prefix: true

  # --- КЛІМАТ (BME280, HW.32 — ADR 02_01 §3.4) ---
  # humidity (% RH), pressure (hPa), vpd (kPa) — усі nullable/sparse: hot-path шле
  # лише VPD-індекс, raw RH/тиск приходять у періодичному climate frame. `vpd` —
  # прямий confounder сокоруху (guard хибного стресу, 05_05 §7).
  # ⚠️ DCI-guard: жодне з цих НЕ входить у Lorenz-Z (firmware↔backend bit-identity).

  # --- ВАЛІДАЦІЇ ---
  # [KENOSIS TITAN]: Валідації видалено з hot path.
  # На Series C/D масштабі (мільйони пакетів/хв) дані перевіряються
  # в TelemetryUnpackerService.valid_sensor_data? до створення запису.
  # ActiveRecord валідації на кожному INSERT — зайві цикли CPU.

  # [E.60 Фаза 1б] Seal-guard стемпнутого листа: merkle_leaf = персистований CID
  # leaf-payload'а (Mrv::TelemetryLeaf); мутація payload-поля після стемпу зламала б
  # відповідність лист ↔ on-chain root. [DOC-T.131 · W5] Писача стемпу (пін-воркер) і
  # raw-SQL-половину пари (свіп) знято зрізом W5: нових стемпів немає, guard стереже вже
  # стемпнуті рядки до W1, де йдуть і колонки. nil→value проходить guard
  # (merkle_leaf_was порожній).
  # KENOSIS недоторканий: intake — `create!` (TelemetryUnpackerService), а before_update на INSERT не стріляє.
  # Прецедент: AuditLog#forbid_business_field_mutation! (ARCH.57).
  LEAF_PAYLOAD_COLUMNS = %w[z_value bio_status created_at tree_id raw_record leaf_version
                            qatt_envelope_sha256 ema_delta_t_s growth_points].freeze
  before_update :forbid_sealed_leaf_mutation!
  # ⚖️ [FW.66 (Б) · S8] Версія листа й сирий кадр ефіру CCM-рядка законного писача після INSERT не
  # мають, а в корені (мінт, тижневий L1) рядок потрапляє раніше за будь-який стемп (писача стемпу
  # знято зрізом W5), —
  # тож гард пломби вище для них запізно. Форму пари тримає CHECK `telemetry_logs_leaf_version_shape`
  # (v1 — без кадру, v2 — рівно 30 Б); диспетчер версій — `Mrv::TelemetryLeaf`.
  # S8b: так само поля, що їх лист v2 несе понад кадр, — конверт, вхід формули й бали (жоден писач
  # не оновлює їх після INSERT; бали — ще й база мінту).
  attr_readonly :raw_record, :leaf_version, :qatt_envelope_sha256, :ema_delta_t_s, :growth_points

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
  scope :latest_per_tree, ->(tree_ids) {
    where(tree_id: tree_ids).select("DISTINCT ON (tree_id) *").order(:tree_id, created_at: :desc)
  }

  # [S6.16] Partition pruning з ISO-8601 рядка для RANGE-партиційованої
  # таблиці; chainable: `TelemetryLog.where(...).partition_pruned(iso, ...)`.
  # Єдиний дім pruning-логіки — воркери/сервіси/контролери НЕ дублюють.
  # Вікно в 1 секунду — толерантне до секундної точності ISO проти
  # мікросекундних DB-timestamps (стандарт `BlockchainTransaction`);
  # PostgreSQL все одно прунить до однієї партиції.
  # Degraded path (відсутній/битий created_at_iso) → сканування всіх
  # партицій O(P×log N) — облікований лічильником unpruned_lookups.
  def self.partition_pruned(created_at_iso, metric_caller:)
    if created_at_iso.blank?
      SilkenNet::Metrics::TELEMETRY_LOG_UNPRUNED_LOOKUPS_TOTAL
        .increment(labels: { caller: "#{metric_caller}:missing_created_at_iso" })
      return all
    end

    # `Time.zone.iso8601`, ніколи голий `Time.iso8601` [ARCH.92]: другий читає зону
    # ПРОЦЕСУ, тож рядок без суфікса зони (їх виробляє зовнішній JS оракула, не наші
    # серіалізатори) зсував би вікно на UTC-офсет хоста — а вікно тут секундне, тож
    # промах тихо повертає ПОРОЖНЬО замість запису.
    #
    # ⚠️ Гард на час несучий: `Time.zone.iso8601` приймає дату-без-часу (`2026-05-23`
    # → північ), і без нього такий вхід дав би секундне вікно навколо 00:00:00
    # замість чесного fallback'у — тобто «не знайшли» замість «шукали без прунінгу».
    raise ArgumentError, "created_at_iso without a time component" unless created_at_iso.to_s.include?("T")

    time = Time.zone.iso8601(created_at_iso)
    where(created_at: time...(time + 1))
  rescue ArgumentError, TypeError
    Rails.logger.warn "⚠️ [S6.16] #{metric_caller}: битий created_at_iso #{created_at_iso.inspect} — lookup без partition pruning."
    SilkenNet::Metrics::TELEMETRY_LOG_UNPRUNED_LOOKUPS_TOTAL
      .increment(labels: { caller: "#{metric_caller}:invalid_iso8601" })
    all
  end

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
  PREVIOUS_FRAME_WINDOW = 2.days

  def reset_cause_changed_since_previous_frame?
    earlier = TelemetryLog.where(tree_id: tree_id).order(created_at: :desc)
    recent  = earlier.where(created_at: (created_at - PREVIOUS_FRAME_WINDOW)...created_at)
    previous = recent.exists? ? recent.pick(:reset_cause) : earlier.where(created_at: ...created_at).pick(:reset_cause)
    previous != reset_cause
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

  private

  # [E.60] Дзеркало AuditLog#forbid_business_field_mutation! — детальніше біля
  # LEAF_PAYLOAD_COLUMNS вище.
  def forbid_sealed_leaf_mutation!
    return if merkle_leaf_was.blank?

    illegal = changed & LEAF_PAYLOAD_COLUMNS
    return if illegal.empty?

    raise ActiveRecord::ReadOnlyRecord,
          "TelemetryLog ##{id}: sealed leaf [E.60] — спроба змінити #{illegal.join(', ')}"
  end
end
