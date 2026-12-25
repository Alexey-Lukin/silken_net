# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

class TelemetryUnpackerService < ApplicationService
  # [DID:4][RSSI:1][Payload:16] = 21 байт — ECB transitional format (pre-FW.2)
  CHUNK_SIZE     = 21
  ECB_CHUNK_SIZE = 21

  # [FW.2 wire-rev2.2] CCM 31-byte chunk = Queen-prepended RSSI(1) + 30B LoRa
  # air format ([DID:4][gossip:1][FC:3 BE] AAD + [ciphertext:14] + [MIC:8]).
  # Enabled via ENV `TELEMETRY_CCM_ENABLED=true`; defaults to ECB so the
  # production wire format is unchanged until firmware ships CCM emission.
  # Rev2 rationale + повна розкладка: docs/03_05 wire-budget ledger.
  CCM_CHUNK_SIZE             = 31 # wire-rev2.2: air 30B + Queen |RSSI| (E.63 (г))
  # Vcap(2BE) Temp(i8) FwReport7(u8 [reverted:1|id7]) dt(2BE, RAW) Status(u8) MeshCtrl(u8)
  # VocMv(2BE, 0=не виміряно) Diag(u8) VpdIndex(u8, 0=немає сенсора)
  # EmaDeltaT(2BE — «wire = вхід GP», E.63 (г): stateless recompute)
  CCM_SENSOR_PAYLOAD_FORMAT  = "n c C n C C n C C n"
  # [FW.66 · wire-rev2.2] diag-байт CCM-кадру = [reset_cause:3 | time_uncertain:1 |
  # voc_attempt:1 | резерв:2 | fc_degraded:1] — дзеркало FW2_DIAG_* (firmware/common/
  # lora_ccm.h), рівність пінить спека. voc_attempt споживача тут не має (нижче, у розборі).
  CCM_DIAG_RESET_CAUSE_SHIFT  = 5
  CCM_DIAG_RESET_CAUSE_MASK   = 0x07
  CCM_DIAG_TIME_UNCERTAIN_BIT = 0x10
  CCM_DIAG_FC_DEGRADED_BIT    = 0x01

  # --- КОНСТАНТИ ЕВОЛЮЦІЇ (The Immutable Offsets) ---
  # Формат: DID(N), Vcap(n), Temp(c), Acoustic(C), Metabolism(n), Status(C), TTL(C), Pad(a4)
  PAYLOAD_FORMAT = "N n c C n C C a4"
  FIRMWARE_PAD_INDEX = 7 # Індекс елемента a4 у розпакованому масиві

  # [SEC.10] Frame Counter anti-replay для panic packets.
  # PANIC_FLAG_BIT = бит 7 у status_byte (firmware FW.29). Soldier
  # інкрементує `panic_frame_counter` (uint16) перед кожним
  # Trigger_Emergency_LoRa_TX і пакує його BE у байти 14..15 LoRa
  # пейлоаду — це останні 2 байти 4-байтного PAD a4. Перші 2 байти PAD
  # тримають firmware_version_id (FW.22).
  PANIC_FLAG_BIT             = 0x80
  PANIC_NONCE_TTL            = 25.hours       # Трохи довше за 24h replay-вікно
  PANIC_NONCE_SCOPE          = "panic"
  # [ARCH.102] Поля, яких panic-кадр НЕ міряє: vcap/temp/dt — legacy-нулі обох
  # збирачів `Trigger_Emergency_LoRa_TX`, акустичний байт — код паніки 0xFF, не лічба;
  # EMA-delta_t CCM-кадру паніки — літерал 0 (`wire_ema_delta_t_s` пише лише Фаза 3).
  PANIC_UNMEASURED_ATTRIBUTES = %i[voltage_mv temperature_c lorenz_temperature_c metabolism_s acoustic_events
                                   ema_delta_t_s].freeze

  # --- МЕЖІ РЕАЛЬНОСТІ (Sanity Bounds) ---
  # Виключаємо сенсорний шум: ADC глюки, що виходять за межі фізики
  SAFE_VOLTAGE_RANGE = (0..5000)      # 0 - 5В
  # Гарячий край — стеля дроту CCM: виміряне прошивка обрізає до 127 (`Adc_Temp_Wire_C`; рівність пінить спека).
  # ⛔ Не звужувати до «розумного» числа: на стелі 90 кадр із найгарячішої пожежі відкидався як шум і лічився fraud-ом.
  # ⚠️ ECB-ера байт лише кастує: 130 °C приходить як −126 і відпадає тут як шум. Пожежі, гарячішої за 127 °C, вона не
  # бачить; лік — фліп на CCM, у поле ECB не йде (`00_07` FW.50).
  SAFE_TEMP_RANGE    = (-45..127)
  # [FW.50 · FW.66 (Б)] Сентинел «температуру не виміряно» CCM-кадру — дзеркало
  # `ADC_TEMP_UNMEASURED_C` (firmware/common/adc_convert.h; рівність пінить спека).
  CCM_TEMP_UNMEASURED_C = -128

  # [PERF.1] Вікно ШВИДКОГО ШЛЯХУ пошуку хвоста Лоренца — параметр ПРУНІНГУ,
  # не поріг тиші. Число partition-shaped: партиції `telemetry_logs` місячні
  # (`04_01 §0`), тож 30 діб торкаються щонайбільше двох місячних листів.
  # Виміряно EXPLAIN'ом на порожній test-БД: без межі Merge Append по 9 листах
  # (cost 1.39..73.74), з межею — по 3 (cost 0.43..24.53); `telemetry_logs_default`
  # під відкритим верхнім краєм вікна (`30.days.ago..`) не прунить НІКОЛИ — туди
  # падає все за останньою партицією, — тож одна проба — постійна підлога, а решта росте
  # +1 щомісяця (retention/detach-політики не існує).
  # ⚠️ Свідомо НЕ дорівнює порогу тиші дерева (`Tree.silent`, 24h [transitional]):
  # той відповідає «чи дерево живе», цей — «де дешевше шукати першим». Промах
  # вікна коштує один зайвий запит, ніколи — іншої відповіді.
  LORENZ_TAIL_FAST_WINDOW = 30.days

  # --- DUAL COMPUTATION INTEGRITY ---
  # [SEC.11] Device (mruby, Float) and Server (Ruby, Float) both start
  # the Lorenz attractor from byte-identical (x₀, y₀, z₀) derived from
  # per-tree K_seed via SilkenNet::SeedDerivation (HKDF-SHA256 →
  # HMAC-SHA256 → signed-unit-float unpack). The DID is no longer an
  # attractor input — it is purely an identifier. With identical inputs
  # raw Z values are numerically comparable, and `check_z_divergence!`
  # checks the device's categorical bio_status against them — ECB-only:
  # the CCM path carries no Lorenz at all [FW.66 (Б)].

  # [ARCH.41] Firmware RTC-default epoch_day after VBAT loss.
  # STM32WLE5JC RTC resets to 2000-01-01 00:00:00 UTC → day 10_957 since
  # Unix epoch (946_684_800 / 86_400 = 10_957 exactly).
  # [ARCH.41] Was 10_951 — an artifact of the firmware's old
  # leap-less approximation (Y*365 + M*30 + D). The firmware now derives
  # epoch_day via exact civil-days arithmetic (firmware/common/lorenz_seed.h
  # `Silken_Days_From_Civil`, host-test-pinned: 2000-01-01 → 10_957), so the
  # recovery candidate must match the real value.
  FIRMWARE_RTC_DEFAULT_EPOCH_DAY = 10_957

  # [ARCH.41-B] Wire-sentinel «час невідомий» ECB-кадру (CCM-кадр wire-rev2.2 несе той
  # самий сигнал бітом diag `time_uncertain`, і акустичного байта в ньому немає):
  # Soldier без жодного beacon'а
  # (cold-boot після VBAT-loss / Королева мовчить) шле 0xFE в acoustic-байті,
  # а Лоренц НА ПРИСТРОЇ рахується з acoustic=0 — дзеркальна нейтралізація
  # тут (до DCI) тримає паритет. З HW.30 (пʼєзо зрізано) інших значень цей
  # байт не несе — завжди 0, тож сентинел лишається ЄДИНИМ його змістом.
  # Дім: 03_04 §2.1; firmware-дзеркало — Soldier_Acoustic_Wire_Value.
  ACOUSTIC_TIME_UNCERTAIN_SENTINEL = 0xFE

  # DID-сентинел: Королева передає власну телеметрію з DID = 0x00000000
  QUEEN_SENTINEL_DID = "0"

  # [L1 QATT] gateway_attested: батч пройшов Ed25519-верифікацію Королеви
  # (UnpackTelemetryWorker) — прапор протягується у кожен TelemetryLog-рядок.
  # [ARCH.41] `received_at` — момент ПРИЙОМУ пакета, привезений із job-аргументів
  # (`UnpackTelemetryWorker`), тобто стабільний між Sidekiq-ретраями. Він є єдиним
  # чесним якорем доби для cold-start деривації Лоренца: і `Time.now.utc`, і
  # `telemetry_log.created_at` рухаються разом зі СПРОБОЮ, а пристрій деривує зі
  # свого RTC-дня, зафіксованого в момент передачі. `nil` ⇒ «зараз» (bench/HIL).
  # ⚖️ [FW.66 (Б) · S8b] `qatt_envelope_sha256` — хеш збереженого конверта атестованого батча
  # (`QattEnvelope.record!`); nil — батч без збереженого конверта.
  def initialize(binary_batch, gateway_id = nil, gateway_attested: false, qatt_envelope_sha256: nil, received_at: nil)
    @binary_batch = binary_batch
    @gateway = Gateway.find_by(id: gateway_id)
    @gateway_attested = gateway_attested
    @qatt_envelope_sha256 = qatt_envelope_sha256
    @received_at = received_at
    @trees_cache = {}
    @latest_firmware_id = nil
  end

  # [UI.16] ЗВЕДЕННЯ КОНВЕРТА — одиниця живої стрічки й повернення `perform`.
  #
  # 🔴 Чому воно родиться ТУТ, а не в воркері. Доти `UnpackTelemetryWorker` транслював
  # `binary_data.unpack1("H*")` — сирий hex конверта, — бо на момент трансляції він
  # єдине про батч і знав. Лісгосп бачив на клієнт-фейсній сторінці шістнадцятковий
  # потік, і це не ставало читабельнішим при жодній каденції: дефект СЕМАНТИЧНИЙ.
  # Розпакувальник — єдиний, хто знає, скільки записів справді ЛЯГЛО і що вони кажуть.
  #
  # 🔑 `dropped` ВИВОДИТЬСЯ (`records − committed`), а не лічиться на місцях відкидання,
  # і це не економія: шляхів відкидання тут кілька (DID=0 · чужий DID · сенсорний шум ·
  # невідомий DID · MIC-fail · replay · `rescue`), вони додаються з часом, і будь-який перелік
  # старів би тільки в бік ЗАНИЖЕННЯ — тобто зведення тихо казало б «усе гаразд».
  # Тому інкремент стоїть в ОДНОМУ місці — `commit_telemetry`, поруч із
  # `TELEMETRY_PROCESSED_TOTAL`, який має рівно ту саму семантику.
  # ⊕ [ARCH.45] `committed` — рядки КОНВЕРТА, а не проходу: на ретраї атестованого батча їх лічить база
  # (`envelope_tally`), а на ECB доповнює воркер, що дав сюди лише решту (`UnpackTelemetryWorker#unpack`), — бо кадри
  # попередньої спроби не втрата.
  # [UI.16 / I18N.1] Дім мітки СТАНУ конверта. Значення виробляє цей сервіс (не enum
  # моделі), тож за формою вибору `04_04 §12.14` скоуп живе поруч із виробником, а не
  # в компоненті-рендерері. Мітку питає СТОРІНКА і публікує CSS-властивістю; payload
  # лишається locale-free (`§8.1а`, клас 1 обовʼязковий для firehose).
  BATCH_STATE_LABEL_SCOPE = "telemetry.batch_states"

  def self.batch_state_label(value)
    key = value.to_s
    I18n.t("#{BATCH_STATE_LABEL_SCOPE}.#{key}", default: key)
  end

  # Закритий перелік станів — дім для публікації міток сторінкою.
  # ⚠️ Порядок тут НЕ пріоритет (той живе в `Summary#state`), а просто множина.
  # ⚠️ І константа стоїть НА СЕРВІСІ свідомо: присвоєння всередині
  # `Data.define … do` лягає в ЛЕКСИЧНУ область, тобто сюди ж, а не на `Summary` —
  # тож `Summary::STATES` було б `NameError` (спіймано спекою, не читанням).
  BATCH_STATES = %i[ok attention partial panic].freeze

  Summary = Data.define(:records, :committed, :statuses, :panics) do
    def dropped = records - committed

    # Один токен на конверт. Порядок несучий: паніка гучніша за втрату, втрата —
    # за нездоровий статус. ⚠️ `:partial` каже «частину записів не прийнято», а НЕ
    # «щось зламалось у дереві»; змішувати їх означало б приписати вузлові нашу ваду.
    def state
      return :panic     if panics.positive?
      return :partial   if dropped.positive?
      return :attention if statuses.any? { |status, count| status != :homeostasis && count.positive? }

      :ok
    end
  end

  EMPTY_SUMMARY = Summary.new(records: 0, committed: 0, statuses: {}, panics: 0).freeze

  # [ARCH.45] Чи повтор батча, з якого вже лягли рядки, нічого не подвоїть: CCM-кадр відкине вікно повтору (SEC.40),
  # ECB дедупу кадрів не має. Питають двоє: цикл нижче і хвіст `UnpackTelemetryWorker` після розпакування.
  def self.replay_safe? = ccm_enabled?

  def self.ccm_enabled? = ENV["TELEMETRY_CCM_ENABLED"].to_s.downcase == "true"

  # Записи батча і чий кожен із них: довжина запису в кожної ери своя, а DID стоїть у ньому першим в обох. Хвіст, коротший
  # за запис, — вирівнювання конверта чи обрізана передача.
  def self.records_of(batch) = batch.b.scan(/.{#{ccm_enabled? ? CCM_CHUNK_SIZE : ECB_CHUNK_SIZE}}/m)
  def self.did_of(record) = format("SNET-%08X", record.unpack1("N"))

  def perform
    return EMPTY_SUMMARY if @binary_batch.blank?

    chunks = self.class.records_of(@binary_batch)

    # ⚡ [ОПТИМІЗАЦІЯ N+1]: Спершу витягуємо всі DID з батчу
    preload_trees(chunks)
    # [FW.2] Кадри одного дерева їдуть у батчі в порядку слотів кешу Королеви, а не пристрою. Розбираємо в порядку
    # пристрою — ключ, далі номер (байти 6..8 запису): чи вогонь новий, судять кадри між двома гарячими, а перший кадр
    # новим ключем закриває grace решті. Самого номера мало: після re-provision нова епоха лічить спочатку. MIC номера тут
    # ще не звірив, та підробка міняє лише чергу.
    chunks.sort_by! { |chunk| [ sealed_by_previous_key?(chunk) ? 0 : 1, chunk.byteslice(6, 3) ] } if ccm_enabled?
    # [SEC.42 (б)] Попередній прийом — ДО обробки: `mark_seen!` нижче рухає його на кожному кадрі.
    @seen_before = @trees_cache.transform_values(&:last_seen_at)
    @frame_delta_ts = Hash.new { |h, did| h[did] = [] }
    # [SEC.42 (б), друга вісь] Попередній кадр CCM кожного дерева — теж ДО обробки (рядки цього конверта
    # стали б «останніми» самі собі); ECB-кадр EMA не несе, тож ECB-ера цього запиту не платить.
    @previous_ccm_frames = ccm_enabled? ? preload_previous_ccm_frames : {}
    @ccm_ema_frames = Hash.new { |h, tree_id| h[tree_id] = [] }
    @coma_traces = []
    @retry_cause = nil

    @committed  = 0
    @statuses   = Hash.new(0)
    @panics     = 0
    @duplicates = 0
    records     = 0

    chunks.each do |chunk|
      records += 1
      if ccm_enabled?
        process_ccm_chunk(chunk)
      else
        process_chunk(chunk)
      end
    end

    # Спостерігачі — після запису рядків, тож збій одного не сміє ні з'їсти слідів сусіда, ні повернути батч на
    # повтор: на ECB він подвоїв би рядки.
    observing { observe_coma_traces }
    observing { observe_delta_t_coverage }
    observing { observe_ema_recurrence }

    # 🔴 [ARCH.45] Збій БАЗИ — не битий кадр: проковтнутий у чанку, він робив джобу «успішною», QATT-nonce ставав
    # "done", і кадри, яких Королева вже не тримає, зникали. Тож піднімаємо його після циклу — Sidekiq-ретрай
    # дотисне батч. На CCM це безпечно завжди (кадр, що ліг, відкине вікно повтору); на ECB дедупу кадрів немає,
    # тож лише доки не ліг жоден рядок (`replay_safe?`): ретрай подвоїв би решту й крокнув би ланцюг Лоренца вдруге,
    # і так на КОЖНОМУ повторі `UplinkRetryPolicy`. Те саме — для дерева без зерна (`MissingLorenzSeedError`).
    # ⚠️ Стеля: кадри, загублені посеред частково записаного ECB-батча, не вертаються. Повтору не буде, тож людині
    # про них каже Sentry — доти це робив сам піднятий виняток.
    if @retry_cause
      raise @retry_cause if self.class.replay_safe? || @committed.zero?

      SilkenNet::SentryReport.capture(@retry_cause)
    end

    Summary.new(records: records, **envelope_tally)
  end

  private

  # Кадр, якому не вірять (відкинутий чи лише позначений), лишає рядок і лічильник разом. Правила лічать його без імені,
  # тож котра Королева його принесла, каже рядок, — сюди веде порада `sn-alert-unattested-rejects`.
  def distrust(line, counter = SilkenNet::Metrics::TELEMETRY_FRAUD_DETECTED_TOTAL)
    Rails.logger.warn "#{line} · Королева #{@gateway&.uid}"
    counter.increment(labels: { attested: @gateway_attested })
  end

  def observing
    yield
  rescue StandardError => e
    Rails.logger.error "🛑 [Telemetry] Спостерігач конверта впав (#{e.class}: #{e.message}) — рядки вже в базі, батч не повторюємо."
    SilkenNet::SentryReport.capture(e)
  end

  # [SEC.42 (б)] Спостереження, не вердикт — механізм і стеля в шапці `Telemetry::DeltaTCoverage`.
  def observe_delta_t_coverage
    # [ARCH.59 · сестра ліку 2] «Зараз» — момент ПРИЙОМУ цього конверта: `since` — теж прийом (штамп
    # `mark_seen!(at:)`), тож час обробки тут змішав би два годинники й роздув відлік на латентність черги.
    now = @received_at || Time.current
    @frame_delta_ts.each do |did, delta_ts|
      ratio = Telemetry::DeltaTCoverage.ratio(delta_ts, since: @seen_before[did], now: now)
      SilkenNet::Metrics::TELEMETRY_DELTA_T_COVERAGE.observe(ratio) if ratio
    end
  end

  # ⚖️ [FW.49 · «(а)»] Слід коми — спостереження, не вердикт; межі приладу — рядок «[FW.49] Слід коми» картки
  # розпакувальника в `04_02`. Суд — після циклу, як у частки покриття: виняток у чанку, після коміту рядка,
  # обірвав би хвіст чанка. Відлік — від попереднього прийому дерева, того самого знімка, що в частці покриття:
  # кадр-сусід із цього ж конверта чекав флашу Королеви разом зі слідом, тож проміжок до нього — нуль.
  def observe_coma_traces
    @coma_traces.each do |did, created_at|
      since = @seen_before[did]
      next if since.nil?

      # Від прийому до прийому (ARCH.59 · сестра ліку 2): `created_at` — час вставки, тобто обробки.
      gap = (@received_at || created_at) - since
      # Нуль чи менше — ретрай того самого прийому або конверт не за порядком (дві Королеви), не кома:
      # у гістограму такий відлік не йде, як і в частці покриття (там — `MIN_ELAPSED_S`).
      next unless gap.positive?

      SilkenNet::Metrics::TELEMETRY_COMA_TRACE_GAP.observe(gap)
      # `warn`: мітки дерева гістограма не має, а нижчого рівня прод не пише (06_03 §3.2).
      Rails.logger.warn "[FW.49] Слід коми: #{did} — сирий delta_t = сентинел при відомому часі й виміряній EMA, " \
                        "від попереднього прийому #{gap.round} с"
    end
  end

  # Сирий сентинел при відомому часі — і при ВИМІРЯНІЙ EMA: стан фільтра разом із прогрівом живе в RTC (DR10/DR12)
  # і кому переживає, а pulse SILENCE-1 несе сентинел в обох полях. Тож слід — лише CCM-кадр (ECB EMA не везе),
  # а паніка (сенсори NULL) не слід.
  def coma_trace?(log)
    unknown = SilkenNet::Attractor::DELTA_T_UNKNOWN_S
    log.metabolism_s == unknown && !log.time_unsynced_fallback && ![ nil, unknown ].include?(log.ema_delta_t_s)
  end

  # [SEC.42 (б), друга вісь] Спостереження, не вердикт — механізм і стеля в шапці `Telemetry::EmaRecurrence`.
  # Пару дає кадр із FC − 1: попередній із БД або сусід у тому ж конверті, хоч у якому порядку вони їхали.
  def observe_ema_recurrence
    @ccm_ema_frames.each do |tree_id, frames|
      known = [ @previous_ccm_frames[tree_id], *frames ].compact.index_by { |frame| frame[:fc] }
      frames.each do |frame|
        prev = known[frame[:fc] - 1] or next
        deviation = Telemetry::EmaRecurrence.deviation(prev_ema: prev[:ema], raw: frame[:raw], ema: frame[:ema])
        observe_ema_deviation(frame, prev, deviation) if deviation
      end
    end
  end

  # Гістограма — розподіл без атрибуції (мітка дерева неможлива за кардинальністю). Лог нижче називає вузол лише на
  # ненульовому відхиленні й свідомо рівня info: зі зсувом періоду WUT (⚖️ 2026-12-19, 03_01 §1.10) пробудження
  # без кадру шумітимуть і в чесного. Прод info за замовчуванням не пише (06_03 §3.2) — там вузол знаходять
  # запитом по рядках. Строгість — 00_07 SEC.42.
  def observe_ema_deviation(frame, prev, deviation)
    SilkenNet::Metrics::TELEMETRY_EMA_RECURRENCE_DEVIATION
      .observe(deviation.abs, labels: { side: Telemetry::EmaRecurrence.side(deviation) })
    return if deviation.zero?

    Rails.logger.info "[SEC.42 (б)] EMA ⊥ рекурентність: #{frame[:did]} fc=#{frame[:fc]} raw=#{frame[:raw]} " \
                      "ema=#{frame[:ema]} prev_ema=#{prev[:ema]} відхилення=#{deviation}s"
  end

  # Попередній кадр CCM кожного дерева конверта, або порожньо: спостереження не сміє валити конверт —
  # без попередніх кадрів пари лише не судяться, а бали й допуск ідуть своїм шляхом.
  def preload_previous_ccm_frames
    return {} if @trees_cache.empty?

    previous_ccm_rows.each_with_object({}) do |log, frames|
      fc = log.frame_counter
      frames[log.tree_id] = { fc: fc, ema: log.ema_delta_t_s } if fc && log.ema_delta_t_s
    end
  rescue StandardError => e
    Rails.logger.warn "⚠️ [SEC.42 (б)] попередні кадри CCM не прочитано (#{e.class}: #{e.message}) — " \
                      "пари цього конверта не судяться."
    {}
  end

  # Останній рядок кожного дерева конверта — One-Home `latest_per_tree` (один `DISTINCT ON`) у вікні
  # `EmaRecurrence::PREVIOUS_FRAME_WINDOW` (чому межа тут законна — шапка того модуля). Береться лише рядок
  # CCM-кадру телеметрії: FC із `raw_record`, EMA є.
  def previous_ccm_rows
    TelemetryLog.where(created_at: Telemetry::EmaRecurrence::PREVIOUS_FRAME_WINDOW.ago..)
                .latest_per_tree(@trees_cache.values.map(&:id))
  end

  # Створюємо Hash-мапу DID -> Tree для миттєвого доступу без N+1 запитів
  # [ВИПРАВЛЕНО: DID Prefix Mismatch]: Реконструюємо повний SNET-XXXXXXXX формат
  # із сирого uint32, щоб збігтися з Tree.did у базі (SNET- + 8 hex digits).
  # [SEC.11] Eager-load `hardware_key` так само як `device_calibration`/
  # `tree_family` — нам потрібен `binary_lorenz_seed` для per-tree seed dispatch
  # без додаткового N+1 за пакет.
  def preload_trees(chunks)
    @trees_cache = Tree.where(did: chunks.map { |chunk| did_of(chunk) }.uniq)
                       .includes(:device_calibration, :tree_family, :hardware_key)
                       .index_by(&:did)
  end

  def did_of(chunk) = self.class.did_of(chunk)

  def sealed_by_previous_key?(chunk)
    previous = @trees_cache[did_of(chunk)]&.hardware_key&.binary_previous_key or return false

    Cryptography::LoraCcm.decrypt(key: previous, **sealed_frame(chunk))
    true
  rescue Cryptography::LoraCcm::AuthError
    false
  end

  # Те, що звіряє MIC: AAD (DID, gossip, номер), шифртекст і сам тег.
  def sealed_frame(chunk)
    { did_bytes: chunk[0..3], gossip_ts_lsb: chunk[5].unpack1("C"), frame_counter: ("\x00".b + chunk[6..8]).unpack1("N"),
      ciphertext: chunk[9..22], mic: chunk[23..30] }
  end

  def process_chunk(chunk)
    # 1. МАРШРУТИЗАЦІЯ (L2 Header від Королеви)
    # DID Солдата, який відправив пакет через LoRa
    # [ВИПРАВЛЕНО: DID Prefix Mismatch]: Реконструюємо повний SNET-XXXXXXXX формат
    raw_did = chunk[0..3].unpack1("N")
    hex_did = format("SNET-%08X", raw_did)

    # RSSI (якість сигналу в точці прийому Королевою)
    inverted_rssi = chunk[4].unpack1("C")
    actual_rssi = -inverted_rssi

    # 2. РОЗПАКОВКА БІО-МЕТРИКИ (L3 Payload)
    payload = chunk[5..20]
    parsed_data = payload.unpack(PAYLOAD_FORMAT)

    # [ARCH.54] DID = 0x00000000 у батчі — БІЛЬШЕ НЕ легальний запис:
    # пульс Королеви живе у підписаному header'і QATT-v2 конверта
    # (UnpackTelemetryWorker#enqueue_envelope_health), не псевдодеревом у
    # телеметрії. Стара милиця персистила uptime як voltage і cache_count
    # як CSQ (Солдатські окуляри) — 21B-запис з нулем тут = спуф/легасі.
    if raw_did.zero?
      Rails.logger.info "👑 [ARCH.54] Drop DID=0 запису на ECB-шляху — health їде QATT-v2 конвертом."
      return
    end

    # 🔴 [FW.2] Королева бере DID запису з самого кадру (`sender_id`, queen/main.c), тож у чесному вони рівні завжди.
    # Незбіг — чужа розкладка (CCM-запис під ECB-розбором) або переписаний запис: справжній у ньому лише зовнішній DID, а
    # виміри вигадані.
    unless parsed_data[0] == raw_did
      distrust "⚠️ [Uplink] Запис #{hex_did} несе кадр іншого DID (#{format('SNET-%08X', parsed_data[0])}) — відкинуто."
      return
    end

    # [СЕНСОРНИЙ ШУМ]: Перевірка на "адекватність" значень перед коммітом
    unless valid_sensor_data?(parsed_data)
      distrust "📡 [Sensor Noise] Пакет від #{hex_did} відхилено: аномальні показники ADC."
      return
    end

    # [ОПТИМІЗАЦІЯ]: Беремо дерево з нашого Hash-кешу
    tree = @trees_cache[hex_did]
    unless tree
      distrust "⚠️ [Uplink] DID #{hex_did} не знайдено в реєстрі."
      return
    end

    # 3. КАЛІБРУВАННЯ ТА НОРМАЛІЗАЦІЯ
    calibration = tree.device_calibration || tree.build_device_calibration
    status_byte = parsed_data[5]

    # firmware_id лежить у перших двох байтах Pad (a4)
    # [МАГІЯ PAD]: Використовуємо константи для безпечного доступу
    pad_data = parsed_data[FIRMWARE_PAD_INDEX]
    firmware_id = pad_data[0..1].unpack1("n")

    # [FW.29] PanicFlag (біт 7 StatusByte) — єдина надійна ознака панічного
    # пакета на дроті (acoustic=255 колізувала з FW.22-сатурацією до HW.30). Персистимо
    # на записі: панічність queryable + relayed_via_mesh? знає стартовий TTL.
    panic = status_byte.anybits?(PANIC_FLAG_BIT)

    # [SEC.10] Frame Counter anti-replay для panic packets.
    # Соломонова сторожа панічного каналу: panic_frame_counter (BE у байтах
    # 14..15 = pad_data[2..3]) інкрементується soldier'ом перед кожним
    # emergency TX. Тут ми ловимо повторюваний nonce атомарною unique-вставкою
    # у Postgres (`panic_replayed?` → `ReplayNonce`, SEC.39). [HW.30] Писача паніки в
    # Солдата більше немає, тож БУДЬ-ЯКИЙ panic-кадр — аномалія прошивки або
    # підробка; сторожа лишається tripwire'ом, і перша ж відмова в підписаному батчі
    # будить чергового (`sn-alert-panic-replay`). Поза-panic пакети нічого не
    # платять (counter-перевірка пропускається).
    if panic
      panic_counter = pad_data[2..3].to_s.unpack1("n").to_i
      if panic_counter.positive? && panic_replayed?(hex_did, panic_counter)
        distrust "🛡️ [SEC.10] Panic replay rejected for #{hex_did}: counter=#{panic_counter} " \
                 "already seen within #{PANIC_NONCE_TTL.inspect} window.",
                 SilkenNet::Metrics::PANIC_REPLAY_REJECTED_TOTAL
        return
      end
    end

    bio_status = interpret_status((status_byte >> 5) & 0x03) # bits 6..5 — статус (FW.29-PACK)

    log_attributes = {
      queen_uid: @gateway&.uid,
      rssi: actual_rssi,
      voltage_mv: supply_mv(calibration, parsed_data[1], hex_did),
      temperature_c: calibration.normalize_temperature(parsed_data[2]),
      lorenz_temperature_c: parsed_data[2], # [FW.57 F2] raw wire temp — DCI anchor (stripped pre-persist)
      acoustic_events: parsed_data[3],
      metabolism_s: parsed_data[4],
      # [FW.29-PACK] Wire-формат байту 10: [PanicFlag:1 (bit 7) | Status:2 (bits 6..5) | GrowthPoints:5 (bits 4..0)].
      # Wire growth_points (0..31) ×2 upscale щоб stored growth_points
      # залишалося у звичному 0..62 діапазоні (≤1.6% resolution loss vs
      # legacy 0..63), а wire-байт виправлено під дизайн з docs/03_04
      # (StatusByte) і docs/03_05 §2.1.
      growth_points: emission_eligible_growth_points(status_byte, bio_status),
      # [FW.66 (Б) · S8] ECB-рядок — лист v1 (Z); версію називає писач, дефолту в схемі немає.
      leaf_version: 1,
      # [FW.18b] Байт 11 — бітфілд [thr_invalid:5 | TTL:3], One-Home
      # firmware/common/ttl_byte.h. Стара прошивка (чистий TTL ≤ 5) дає
      # ті самі нижні біти і counter=0 — маска backward-сумісна.
      mesh_ttl: parsed_data[6] & 0x07,
      firmware_version_id: (firmware_id.positive? ? firmware_id : nil),
      bio_status: bio_status,
      panic: panic
    }
    neutralize_panic_row!(log_attributes)

    # [ARCH.41-B] sentinel 0xFE → нейтралізація ДО DCI + CMD_TIME_SYNC.
    apply_time_uncertain_sentinel!(tree, log_attributes, hex_did)

    # [FW.18b] Верхні 5 біт TTL-байта — saturating лічильник відкинутих
    # OTA-порогів TinyML (FW.18b). [HW.30] TinyML на Солдаті паркується, тож
    # писача в лічильника немає: Prometheus-метрику знято, а декодування й warn-лог
    # лишаються — ненульове значення тепер означає стару прошивку або збій.
    threshold_invalid = (parsed_data[6] >> 3) & 0x1F
    if threshold_invalid.positive?
      Rails.logger.warn(
        "🎚️ [FW.18b] #{hex_did}: відкинуті OTA-пороги TinyML — лічильник #{threshold_invalid}" \
        "#{threshold_invalid == 31 ? ' (wire-сатурація, реальне значення може бути більшим)' : ''}"
      )
    end

    # 4. МАТЕМАТИКА АТРАКТОРА (The Chaos Engine)
    # [SEC.11] Server starts from byte-identical (x₀,y₀,z₀) the firmware
    # used — derived from per-tree K_seed via SilkenNet::SeedDerivation
    # (cold start) or chained from the previous TelemetryLog tail (warm
    # continuation). Persists the trajectory tail so the next packet
    # can chain. No DID-as-seed fallback — every tree is provisioned
    # with K_seed at registration time.
    # 4.1 DUAL COMPUTATION INTEGRITY (Z Divergence Check)
    # Device повідомляє bio_status з власного Lorenz (Float, mruby).
    # Server розраховує Z (Float, ідентично). Порівнюємо статуси:
    # якщо device каже "homeostasis", а server Z поза ЗАВОДСЬКОЮ смугою пристрою
    # (або навпаки) — лічимо `DCI_CATEGORICAL_MISMATCH_TOTAL`, не fraud.
    step_lorenz_and_judge!(tree, log_attributes, status_byte)

    # 5. ФІКСАЦІЯ ТА ЕКОНОМІЧНИЙ ВІДГУК
    commit_telemetry(tree, log_attributes)

  rescue StandardError => e
    # Причини, які ретрай може вилікувати: база (повернеться) і зерно (дерево допровіжинять, SEC.11). Чи кликати
    # його, вирішує `perform` після циклу: виняток звідси забирав би кадри сусідів.
    # ⚖️ [SEC.39, founder 2026-10-24] Паніка — виняток: збій бази на ній лишається гучною втратою в лозі. Її nonce
    # береться ДО рядка, тож ретрай прочитав би власний кадр повтором.
    @retry_cause ||= e if !panic && (e.is_a?(ActiveRecord::AdapterError) || e.is_a?(MissingLorenzSeedError))
    # [BROAD RESCUE]: Додано логування стеку викликів для дебагу в продакшені
    trace = e.backtrace.first(5).join("\n")
    Rails.logger.error "🛑 [Telemetry Error] DID #{hex_did || 'UNKNOWN'}: #{e.message}\n#{trace}"
  end

  # [FW.2 wire-rev2.2] AES-128-CCM 31-byte chunk path. Activated via
  # `TELEMETRY_CCM_ENABLED=true`. Chunk layout:
  #
  #   [DID:4][RSSI:1][gossip_ts_lsb:1][FrameCounter:3 BE][ciphertext:14][MIC:8]
  #
  # Queen prepends RSSI(1) to the 30B LoRa air packet — RSSI is NOT
  # covered by the CCM MIC (it's receiver-side metadata); DID, gossip byte
  # and FrameCounter form the 8-byte AAD which IS authenticated. The
  # gossip byte was meant for neighbouring Soldiers, but none reads it
  # (SEC.42) — backend only authenticates it, no server-side consumption.
  def process_ccm_chunk(chunk)
    raw_did       = chunk[0..3].unpack1("N")
    hex_did       = did_of(chunk)
    actual_rssi   = -chunk[4].unpack1("C")
    sealed        = sealed_frame(chunk)
    did_bytes, frame_counter = sealed.values_at(:did_bytes, :frame_counter)

    # Queen sentinel — see ECB path. A Queen never speaks as a Soldier: her pulse
    # rides the signed QATT-v2 header (`UnpackTelemetryWorker#enqueue_envelope_health`).
    if raw_did.zero?
      Rails.logger.info "👑 [CCM] Drop Queen sentinel packet on CCM path — her pulse rides the QATT-v2 header."
      return
    end

    tree = @trees_cache[hex_did]
    unless tree
      distrust "⚠️ [CCM Uplink] DID #{hex_did} не знайдено в реєстрі."
      return
    end

    key_record = tree.hardware_key
    aes_key = key_record&.binary_key
    if aes_key.nil? || aes_key.bytesize != 16
      distrust "🛑 [CCM] DID #{hex_did}: missing/invalid LoRa AES-128 key (expected 16 bytes, got #{aes_key&.bytesize.inspect}).",
               SilkenNet::Metrics::TELEMETRY_CCM_MIC_FAIL_TOTAL
      return
    end

    plaintext, key_epoch = decrypt_ccm_with_grace(key_record, aes_key, **sealed)
    unless plaintext
      # [FW.17 DR] Сирий запис — вхід `rake keys:probe_epoch` (06_06 §5.8): після відкату БД
      # саме ці кадри кажуть, яку епоху й версію тримає вузол. Шифротекст і MIC і так летіли ефіром.
      distrust "🛡️ [CCM] DID #{hex_did} fc=#{frame_counter} MIC verification failed chunk=#{chunk.unpack1('H*')}",
               SilkenNet::Metrics::TELEMETRY_CCM_MIC_FAIL_TOTAL
      return
    end

    # ⚖️ [SEC.40, founder 2026-10-05] Ковзне вікно на (DID, епоха ключа, що пройшов MIC).
    # Тут — лише пре-фільтр ДО побічних ефектів кадру (метаболічна звірка, лічильники, логи);
    # авторитетний допуск — `CcmReplayWindow.admit!` у транзакції `commit_telemetry`.
    ccm_frame = { device_uid: hex_did, key_epoch: key_epoch, frame_counter: frame_counter }
    if (reason = CcmReplayWindow.rejection(**ccm_frame))
      reject_ccm_replay!(ccm_frame, reason)
      return
    end

    SilkenNet::Metrics::TELEMETRY_CCM_DECRYPT_OK_TOTAL.increment

    sensor   = plaintext.unpack(CCM_SENSOR_PAYLOAD_FORMAT)
    # [FW.66 · wire-rev2.2] Розкладка — ledger `03_05 §2.1`. Байти 16..17 (`voc_mv`) писача не
    # мають: зонд V_OC знято, слот їде нулем = «не виміряно» (`firmware/common/lora_ccm.h`).
    # Байт 19 (`vpd_index`, HW.32) споживача ще не має — VPD-колонка чекає шкали index→kPa.
    vcap_mv, temp_c, fw_report7, delta_t_s, status_byte, mesh_ctrl,
      _voc_mv, diag_byte, _vpd_index, ema_delta_t_s = sensor

    temp_unmeasured = temp_c == CCM_TEMP_UNMEASURED_C
    unless SAFE_VOLTAGE_RANGE.cover?(vcap_mv) && (temp_unmeasured || SAFE_TEMP_RANGE.cover?(temp_c))
      distrust "📡 [CCM Sensor Noise] DID #{hex_did}: vcap=#{vcap_mv} temp=#{temp_c} — out of physical bounds."
      return
    end

    calibration = tree.device_calibration || tree.build_device_calibration

    # mesh_ctrl bitfield = [ttl:4 (high nibble) | fw_version_epoch_nibble:4 (low nibble)].
    # Low-nibble = C-image epoch (compile-time, bytecode-OTA її не міняє) —
    # contract-версію несе байт 11 (SEC.20, нижче), нібл лишається транзієнтом.
    mesh_ttl     = (mesh_ctrl >> 4) & 0x0F
    bio_status   = interpret_status((status_byte >> 5) & 0x03)

    # [SEC.20 · wire-rev2.2] Байт 11 несе contract-звіт [reverted:1 | id7] — і в panic-кадрі
    # (паніку несе біт статусу, не код у цьому байті). Складаємо у спільні 16 біт
    # fw_report-семантики (semantic-біт ставимо самі: CCM-прошивка шле звіт завжди),
    # щоб TelemetryLog-хелпери працювали однаково для обох ер. ⚠️ Значення 0xFE/0xFF тут
    # — звичайні звіти (відкат id 126/127), НЕ сентинели ECB-ери: цей байт ARCH.41-B-
    # нейтралізації не проходить.
    fw_report = TelemetryLog::FW_REPORT_SEMANTIC_BIT |
                (fw_report7.anybits?(0x80) ? TelemetryLog::FW_REPORT_REVERTED_BIT : 0) |
                (fw_report7 & TelemetryLog::FW_REPORT_CCM_ID_MASK)

    log_attributes = {
      queen_uid: @gateway&.uid,
      rssi: actual_rssi,
      voltage_mv: supply_mv(calibration, vcap_mv, hex_did),
      temperature_c: ccm_temperature_c(calibration, temp_c, temp_unmeasured, hex_did),
      # `acoustic_events` — свідомо НІЧОГО (NULL): CCM-кадр wire-rev2.2 акустики не везе (пʼєзо
      # зрізано, HW.30), а 0 був би виміряним нулем.
      metabolism_s: delta_t_s,
      # ⚖️ [FW.66 (Б) · S8b, `05_02 §E.60`] Вхід формули балів — у рядок і лист v2: ратчет знищує
      # сесійний ключ, тож розшифрувати його з `raw_record` потім не вийде ні в кого.
      ema_delta_t_s: ema_delta_t_s,
      growth_points: ccm_growth_points(hex_did, status_byte, bio_status, ema_delta_t_s),
      # ⚖️ [FW.66 (Б) · S8, `05_02 §E.60`] Лист v2 — сирий кадр ефіру (30 Б): чанк без RSSI, який
      # Королева дописала сама й MIC не покриває. Байт gossip лишається — він в AAD CCM.
      leaf_version: 2,
      raw_record: did_bytes + chunk[5..30],
      mesh_ttl: mesh_ttl,
      firmware_version_id: fw_report,
      # [FW.65] транзієнт: ширина contract-id цієї ери — судить mismatch і підпис алерту
      fw_report_id_mask: TelemetryLog::FW_REPORT_CCM_ID_MASK,
      bio_status: bio_status,
      # [FW.29] PanicFlag — той самий StatusByte їде і в CCM-плейні
      # (Soldier_Build_CCM_LoRa_Packet приймає status_byte як є).
      panic: status_byte.anybits?(PANIC_FLAG_BIT)
    }
    neutralize_panic_row!(log_attributes)

    # [SEC.40] Транзієнт: допуск кадру у вікно — у транзакції рядка (`commit_telemetry`).
    log_attributes[:ccm_frame] = ccm_frame

    # [FW.66 · wire-rev2.2] diag-байт (byte 18) — CCM_DIAG_* ↑. Читаємо: reset_cause (FW.59 —
    # причина останнього справжнього ребуту, колонка; алерт на переході судить
    # AlertDispatchService), fc_degraded (FW.2 I-HW; метрика без per-DID мітки, дерево — у лозі)
    # і time_uncertain (ARCH.41-B; у rev2.1 він їхав кодом 0xFE в акустичному байті).
    # voc_attempt писача не має (зонд V_OC знято) — ⛔ не декодуй старші біти як колишні
    # thr_invalid/fauna: ті біти з HW.30 без писача, і старий декодер прочитав би код ребуту
    # «відкинутими порогами TinyML».
    log_attributes[:reset_cause] = (diag_byte >> CCM_DIAG_RESET_CAUSE_SHIFT) & CCM_DIAG_RESET_CAUSE_MASK
    if diag_byte.anybits?(CCM_DIAG_FC_DEGRADED_BIT)
      SilkenNet::Metrics::FW2_FC_DEGRADED_REPORTS_TOTAL.increment
      Rails.logger.warn "🛡️ [FW.2] #{hex_did}: інваріант FC high-water втрачено (Flash відмовляє) — nonce-гарантія деградована."
    end
    if diag_byte.anybits?(CCM_DIAG_TIME_UNCERTAIN_BIT)
      log_attributes[:time_unsynced_fallback] = true
      Rails.logger.info "🕰️ [ARCH.41-B] DID #{hex_did}: Soldier ще не чув часу (diag time_uncertain) — час доїде конвертом poll-відповіді."
    end

    # ⚖️ [FW.66 (Б)] CCM-ера Лоренца не має: ні серверного кроку, ні DCI, ні `K_seed`
    # (`03_04 §7.3`). Печатку кадру тримає криптографія — MIC і межа повтору SEC.40, — а
    # звірка метаболічна, і вона вже відбулась у `ccm_growth_points` вище: бали рахує сервер.
    commit_telemetry(tree, log_attributes)

  rescue StandardError => e
    @retry_cause ||= e if e.is_a?(ActiveRecord::AdapterError)
    trace = e.backtrace.first(5).join("\n")
    Rails.logger.error "🛑 [CCM Telemetry Error] DID #{hex_did || 'UNKNOWN'}: #{e.message}\n#{trace}"
  end

  # [ARCH.102] Panic-кадр не є рядком виміру: пристрій шле його з Фази 2, ДО кроку
  # Лоренца Фази 3, а сенсорні поля кадру — legacy-нулі й код паніки. Тож рядок
  # пишеться з NULL («не виміряно»): підставлений нуль є фабрикацією (`00_05 §7`),
  # і NULL роблять чесними всіх читачів одразу — AVG/MAX його пропускають,
  # `mark_seen!` оновлює присутність, не напругу, екрани кажуть «не виміряно».
  def neutralize_panic_row!(attributes)
    return unless attributes[:panic]

    PANIC_UNMEASURED_ATTRIBUTES.each { |key| attributes[key] = nil }
  end

  # [FW.50 · ARCH.102] 0 мВ VDDA — не вимір, а слід відмови АЦП: прошивка пише нуль, коли
  # VREFINT не прочитався (`Adc_Vdda_Mv` на сирому 0 чи на відліку поза вікном живого МК,
  # ініціалізатор `vcap_voltage`), а живий MCU нижче ~1.8 В не працює й кадру не шле — тож
  # нуль у кадрі може бути лише невиміром.
  # Прочитаний напругою, він малював би на екрані браунаут, якого ніхто не міряв. Судимо
  # СИРЕ значення дроту, не каліброване: коефіцієнт не сміє зробити нулем справжній вимір.
  # Warn — бо `mark_seen!` без напруги колонки не чіпає, і відмова АЦП інакше не видна ніде.
  def supply_mv(calibration, raw_mv, hex_did)
    return calibration.normalize_voltage(raw_mv) unless raw_mv.zero?

    Rails.logger.warn "📡 [FW.50] DID #{hex_did}: VDDA 0 мВ — не виміряно (відмова АЦП чи panic-кадр), напругу записано NULL."
    nil
  end

  # [FW.50 · FW.66 (Б)] Невдалий відлік температури CCM-кадр несе сентинелом, а не числом,
  # яке формула зробила б із сирого нуля; рядок пише NULL («не виміряно») і warn — та сама
  # форма, що `supply_mv` для нуля VDDA. Розпізнається ДО межі `SAFE_TEMP_RANGE`: інакше межа
  # відкинула б кадр разом з усіма іншими вимірами й полічила б його fraud-лічильником.
  def ccm_temperature_c(calibration, raw_c, unmeasured, hex_did)
    return calibration.normalize_temperature(raw_c) unless unmeasured

    Rails.logger.warn "🌡️ [FW.50] DID #{hex_did}: температуру не виміряно (відмова АЦП), записано NULL."
    nil
  end

  # Паритет DCI — це й КІЛЬКІСТЬ кроків, не лише їхня арифметика (telemetry-pipeline #3):
  # на panic-кадрі пристрій Лоренц не крокує, тож і сервер не крокує, не персистить
  # хвіст і не судить DCI — інакше наступний кадр стартував би зі стану, якого
  # пристрій не мав, і ланцюги розходились би назавжди: сервер не ре-якориться, а
  # cold-start пристрою його хвоста не скидає (`03_04 §7.3`). ⛔ «255 → 0», як для
  # сентинела 0xFE, паритету не відновлює: крок лишився б зайвим.
  # [FW.66] VM_ERROR — той самий випадок: Фаза 3 на пристрої впала, Лоренц не порахований
  # (RTC не переписано), тож і статусу з z, який звіряла б DCI, немає. Доти кадр судився, і
  # `vm_error` ≠ homeostasis робив майже кожен такий софт-збій P0 «fraud» (SLASH-1: не tamper).
  def step_lorenz_and_judge!(tree, attributes, status_byte)
    return if attributes[:panic] || attributes[:bio_status] == :vm_error

    server_z, lorenz_xyz, cold_start = compute_server_z(tree, attributes)
    attributes[:z_value]         = server_z
    attributes[:lorenz_state_x]  = lorenz_xyz[0]
    attributes[:lorenz_state_y]  = lorenz_xyz[1]
    attributes[:lorenz_state_z]  = lorenz_xyz[2]
    attributes[:cold_start_flag] = cold_start

    check_z_divergence!(tree, attributes)
    check_metabolic_divergence!(tree, attributes, status_byte)

    # [FW.66] Судили double-Z (так класифікує пристрій); персиститься хвіст, звужений до
    # float32, — рівно той стан, з якого Солдат почне наступний кадр (RTC DR16–DR18).
    attributes[:lorenz_state_x], attributes[:lorenz_state_y], attributes[:lorenz_state_z] =
      SilkenNet::Attractor.as_rtc_state(lorenz_xyz)
  end

  # [FW.17] Dual-Key Grace дерева. MIC — автентифікований доказ ключа, тож саме
  # він і є неявним ACK ратчета: кадр пройшов поточним → Солдат пересів → grace
  # закрито. Закривати на ПЕРШОМУ кадрі безпечно лише тому, що Солдат перемикає
  # ключ ПІСЛЯ запису версії у Flash-KV (`Key_Ratchet_Commit`, key_ratchet.h):
  # кадр новим ключем означає, що й boot уже відтворить новий. ⚠️ Бэклогу кільця, що
  # їде після живого кадру старим ключем, це не рятує — `03_05 §3.8`. Не пройшов →
  # попередній, доки grace живий (0x9E ще не дійшов або запис не вдався).
  # ⚠️ Королеви це не стосується: її AES-CBC без MAC розшифровується будь-яким
  # ключем, тож там grace закриває re-provision (`HardwareKey#coap_binary_key`).
  # Повертає [plaintext, епоха ключа, що пройшов MIC] або nil — епоха потрібна
  # ключу анти-повтору: кадр, що пройшов ПОПЕРЕДНІМ ключем під grace після
  # re-provision, належить старій епосі.
  def decrypt_ccm_with_grace(key_record, aes_key, **frame)
    plaintext = Cryptography::LoraCcm.decrypt(key: aes_key, **frame)
    # Збій бази вже коштував батчу рядка, тож він піде на повтор — а той рядок міг бути під попереднім ключем.
    key_record.clear_grace_period! unless @retry_cause
    [ plaintext, key_record.epoch ]
  rescue Cryptography::LoraCcm::AuthError
    previous = key_record.binary_previous_key
    return nil unless previous

    begin
      [ Cryptography::LoraCcm.decrypt(key: previous, **frame), key_record.previous_key_epoch ]
    rescue Cryptography::LoraCcm::AuthError
      nil
    end
  end

  def valid_sensor_data?(data)
    voltage = data[1]
    temp = data[2]
    SAFE_VOLTAGE_RANGE.cover?(voltage) && SAFE_TEMP_RANGE.cover?(temp)
  end

  # [SEC.40] Повтор чи кадр під вікном: дубль у межах вікна — mesh-ретрансляція, повторний
  # флаш Королеви або атака, і жоден не має права нарахувати бали вдруге; під вікном —
  # повтор, старший за вікно, або бэклог, старший за `CcmReplayWindow::WINDOW` кадрів.
  # [FW.17] Епоха — та, чий ключ пройшов MIC: кадр grace після re-provision судить вікно
  # старої епохи, тож FC нової епохи, що збігся з FC старої, не є повтором.
  def reject_ccm_replay!(frame, reason)
    @duplicates += 1 if reason == :duplicate
    what = reason == :below_window ? "нижче вікна анти-повтору" : "уже прийнятий"
    Rails.logger.warn "🛡️ [SEC.40] DID #{frame[:device_uid]} e#{frame[:key_epoch]}: " \
                      "frame_counter=#{frame[:frame_counter]} #{what} — кадр відкинуто."
    SilkenNet::Metrics::TELEMETRY_CCM_FC_REPLAY_REJECTED_TOTAL.increment
  end

  def ccm_enabled? = self.class.ccm_enabled?

  # [SEC.10 · SEC.39, ⚖️ founder 2026-10-24] Panic Frame Counter anti-replay — атомарна
  # unique-вставка в Postgres (`ReplayNonce`). Доти nonce лежав у Solid Cache, чий
  # `unless_exist:` не є SET NX: два конкурентні перші записи обидва вигравали, а збій бази
  # кешу повертав `false`, і метод читав його як ПОВТОР — тобто будив `sn-alert-panic-replay`
  # («атака») на аварії сховища. Тепер збій БД летить raise у чанковий `rescue` нижче:
  # гучна втрата кадру в лозі чанка, без лічильника повторів. TTL 25h переживає 24-годинне
  # replay-вікно. Cold-boot вузла захисту не ламає — прошивка пересіває panic_frame_counter
  # з HRNG (0x0001..0xFFFF), тож зіткнення з живим nonce попереднього втілення ≈ 1/65535.
  def panic_replayed?(hex_did, counter)
    !ReplayNonce.claim!(scope: PANIC_NONCE_SCOPE, digest: "#{hex_did}:#{counter}", ttl: PANIC_NONCE_TTL)
  end

  # [SEC.11] Single K_seed-derived path. The tree MUST have a
  # provisioned `HardwareKey.binary_lorenz_seed` (asserted on save and
  # required by the model). Returns:
  #   [server_z (Float), lorenz_xyz (Array<Float>), cold_start (Boolean)]
  #
  # * Cold start (`previous` is nil): derive (x₀,y₀,z₀) for today's
  #   epoch_day from K_seed via SilkenNet::SeedDerivation.
  # * Warm continuation: use the previous TelemetryLog tail directly.
  #
  # Raises `MissingLorenzSeedError` if the tree's HardwareKey is missing
  # `lorenz_seed_hex` — this is a system invariant (no field migration,
  # no legacy devices, see SEC.11 hard-cutover decision).
  class MissingLorenzSeedError < StandardError; end

  # [FW.57 F2] The Lorenz/DCI temperature is the device's RAW wire reading (what
  # firmware packed Z from), NOT the drift-corrected `temperature_c` (physical/
  # display). They coincide while `temperature_offset_c == 0` (today), but a
  # future temp drift-calibration would make `temperature_c` diverge → server_z
  # would chaotically leave the device's Z (a 5°C offset shifts Z by up to ~16 units)
  # and false-flag fraud on every calibrated node. Z + anomaly_ceiling use this;
  # the calibrated value is persisted for physical/display only. 00_07 — FW.57.
  def lorenz_temperature(attributes)
    attributes[:lorenz_temperature_c] || attributes[:temperature_c]
  end

  # [ARCH.41] Доба для cold-start деривації. One-Home: обидва боки тракту
  # (тут і `try_time_sync_recovery`) мусять називати добу ОДНАКОВО, інакше
  # recovery шукав би збіг з іншою сіткою днів, ніж основний шлях.
  # ⚠️ `current_epoch_day` лишається фолбеком лише для викликів БЕЗ прийому
  # (bench/HIL/спеки) — у проді обидва enqueuer'и передають мітку явно.
  def derivation_epoch_day
    return SilkenNet::SeedDerivation.current_epoch_day if @received_at.nil?

    @received_at.utc.to_i / 86_400
  end

  def compute_server_z(tree, log_attributes)
    seed_bytes = tree.hardware_key&.binary_lorenz_seed
    raise MissingLorenzSeedError, "Tree #{tree.did} has no provisioned K_seed" if seed_bytes.nil?

    previous = previous_lorenz_state_for(tree)
    cold_start = previous.nil?
    # 🔴 [ARCH.41] Доба деривації береться з моменту ПРИЙОМУ, не з моменту
    # ОБРОБКИ. Доти тут стояв `initial_state(seed_bytes)` без другого аргументу, тобто дефолт
    # `current_epoch_day` = `Time.now.utc`: Sidekiq-ретрай через межу півночі UTC
    # давав ІНШИЙ день → іншу стартову точку (x₀,y₀,z₀) → категоричний DCI-мисматч
    # на ЧЕСНОМУ дереві. ⚠️ І саме тут його нікому зловити: `try_time_sync_recovery`
    # (ARCH.41-A) гейтований `!cold_start_flag`, а це — гілка cold_start.
    # [FW.66] Старт — float32, як у Солдата (cold-start теж звужує: `*x0 = (float)dx`).
    x0, y0, z0 = SilkenNet::Attractor.as_rtc_state(
      previous || SilkenNet::SeedDerivation.initial_state(seed_bytes, derivation_epoch_day)
    )

    z_rounded, x_final, y_final, z_final = SilkenNet::Attractor.calculate_z_from_state(
      x0, y0, z0,
      lorenz_temperature(log_attributes),
      log_attributes[:acoustic_events],
      log_attributes[:metabolism_s],
      log_attributes[:voltage_mv]
    )

    [ z_rounded, [ x_final, y_final, z_final ], cold_start ]
  end

  # Most recent persisted Lorenz tail for this tree, or nil if the
  # device has not sent a packet yet (cold start). We avoid loading
  # whole rows — pluck the three columns and reuse them as the next
  # iteration's initial state.
  # [PERF.1] Пошук ДВОКРОКОВИЙ, і це оптимізація прунінгу, а НЕ зміна семантики:
  # обмежене вікно питається першим, безмежний фолбек стоїть за ним, тож метод
  # повертає рівно той самий рядок, що й доти. Якщо в вікні щось є — воно й є
  # найновішим узагалі (вікно прилягає до «зараз»), тож фолбек іде лише коли
  # дерево мовчало довше за вікно або не говорило ніколи.
  #
  # 🔴 Варіант із `00_07 PERF.1` («просто додати нижню межу `2.months.ago`»)
  # СВІДОМО не реалізовано — він міняв би поведінку DCI, а не лише вартість:
  # мовчазне дерево ставало б cold-start'ом, тоді як прошивка вирішує cold-start
  # ВИКЛЮЧНО за маркером RTC (`DR19 == LORENZ_STATE_MAGIC`, firmware/soldier/main.c),
  # без жодної часової компоненти — тобто доки живий VBAT, пристрій тягне теплий
  # ланцюг після скільки завгодно довгої тиші, і серверне вікно розсинхронізувало б
  # їх однобічно. Канон каже те саме прямим текстом: cold-derive належить дереву,
  # у якого НЕМАЄ історії (`03_04 §2.1`). Плюс `2.months` було б ДРУГИМ порогом
  # тиші в системі, у 60 разів більшим за наявний `Tree.silent` (SILENCE-1, сам
  # ще не відкалібрований).
  def previous_lorenz_state_for(tree)
    # ⚠️ `where.not` із кількома ключами дає ЗАПЕРЕЧЕННЯ КОН'ЮНКЦІЇ, тобто
    # `x IS NOT NULL OR y IS NOT NULL OR z IS NOT NULL` (видно в EXPLAIN), а не
    # «всі три непорожні». Лишено свідомо: трійка пишеться атомарно, а частковий
    # рядок мусить дати cold-start (його ловить finite-гард нижче), НЕ мовчазне
    # продовження з давнішого хвоста через розрив ланцюга.
    # rubocop:disable Rails/WhereNotWithMultipleConditions -- АБО-семантика тут
    # СВІДОМА й пояснена вище: частковий рядок мусить дати cold-start.
    scope = tree.telemetry_logs
                .where.not(lorenz_state_x: nil, lorenz_state_y: nil, lorenz_state_z: nil)
    # rubocop:enable Rails/WhereNotWithMultipleConditions

    row = lorenz_tail_row(scope.where(created_at: LORENZ_TAIL_FAST_WINDOW.ago..)) ||
          lorenz_tail_row(scope)

    return nil if row.nil?
    return nil if row.any? { |v| v.nil? || !v.finite? }
    row
  end

  def lorenz_tail_row(scope)
    scope.order(created_at: :desc)
         .limit(1)
         .pluck(:lorenz_state_x, :lorenz_state_y, :lorenz_state_z)
         .first
  end

  # [UI.16] Накопичувач зведення. Викликається РІВНО з `commit_telemetry`, тобто
  # рахує те, що справді лягло в БД. ⚠️ Ініціалізація стоїть у `perform`, а не
  # ліниво тут: сервіс кличуть і покроково зі спек, і тихий `nil` дав би зведення,
  # що бреше нулем замість падати.
  def tally_for_summary(attributes)
    @committed += 1
    @statuses[attributes[:bio_status]] += 1
    @panics += 1 if attributes[:panic]
  end

  # [UI.16 · ARCH.45] На ретраї кадри, що лягли з попередньої спроби, вікно повтору відкидає дублями, і стрічка казала
  # б лісгоспові про втрату, якої не було. Тож, щойно дублі є, атестований конверт зводиться з ВЛАСНИХ рядків у базі —
  # чиї вони, каже хеш конверта на рядку; звичайний батч цього запиту не платить.
  # ⚠️ Стеля: непідписаний батч хеша не несе, тож дублі його ретраю лишаються в `dropped`.
  def envelope_tally
    if @duplicates.zero? || @qatt_envelope_sha256.nil?
      return { committed: @committed, statuses: @statuses.dup, panics: @panics }
    end

    # Доба запасу під межею — на розбіжність годинників демона й job-процесу; раніше за прийом рядок лягти не міг.
    rows = TelemetryLog.where(tree_id: @trees_cache.values.map(&:id), qatt_envelope_sha256: @qatt_envelope_sha256,
                              created_at: ((@received_at || Time.current) - 1.day)..).pluck(:bio_status, :panic)
    { committed: rows.size, statuses: rows.map { |status, _panic| status.to_sym }.tally, panics: rows.count(&:last) }
  end

  def interpret_status(code)
    # Відповідає enum :bio_status у моделі TelemetryLog.
    # [SLASH-1] Код 3 = BIO_STATUS_VM_ERROR (софт-збій прошивки), НЕ tamper:
    # mruby pack_status_byte повертає лише 0..2, фізичний tamper їде PANIC_FLAG.
    case code
    when 0 then :homeostasis
    when 1 then :stress
    when 2 then :anomaly
    when 3 then :vm_error
    end
  end

  # [FW.29] Емісія дозволена лише для homeostasis/stress —
  # канон 04_01/05_02: anomaly зупиняє емісію, vm_error їй не довіряє.
  # Захист від wire-байтів, де status=anomaly/vm_error приходить із ненульовими
  # gp-бітами: бітфліп у ECB-блоці або firmware VM_ERROR. Старий VM_ERROR
  # (0xFF→0x7F після FW.29-маски) декодувався як status=3 + gp=31 → ×2 = 62
  # бали за кожен error-пакет. Firmware-сторона виправлена (VM_ERROR=0x60,
  # gp=0); цей гейт — defense-in-depth для старих прошивок і бітфліпів.
  EMISSION_ELIGIBLE_STATUSES = %i[homeostasis stress].freeze
  # [FW.29-PACK] 5-бітні бали дроту → бали рядка (0..62); множник обох ер.
  GROWTH_POINTS_WIRE_SCALE = 2

  def emission_eligible_growth_points(status_byte, bio_status)
    return 0 unless EMISSION_ELIGIBLE_STATUSES.include?(bio_status)

    (status_byte & 0x1F) * GROWTH_POINTS_WIRE_SCALE
  end

  # ⚖️ [FW.66 (Б) · «утримання» GP — founder 2026-10-10, присуд (1) врізки `03_04 §7.3`] У CCM-ері
  # бали рахує СЕРВЕР — `expected_homeostasis_gp` над MIC-автентифікованим EMA-входом, — а байт
  # статусу пристрою лише тест відповідності. Розбіжність = бали кадру не нараховуються зовсім
  # (ні відкладено, ні шляхом повернення — ескроу-архітектури немає, ARCH.116) і лічаться власним
  # лічильником під warning-правилом `sn-alert-gp-conformance-mismatch`, без `EwsAlert` і без
  # fraud-лічильника: той будить P0, а розбіжність — це «на вузлі не наш контракт» (баг чи
  # підміна), не доказ крадіжки. Коди статусу CCM-ери (⚖️ делеговано 2026-10-10, `03_05 §2.1`):
  # 0 — контракт відпрацював; 3 — `vm_error`, вердикт пристрою про себе, якому сервер довіряє
  # (балів немає, суду теж); 1 і 2 — резерв, тобто порушення відповідності, хоч рядок і зберігає
  # сирий код в `bio_status`. Panic-кадр рядком виміру не є (ARCH.102) — нуль без суду.
  # ⚠️ Ціна (названа присудом): флотовий розсинхрон формули контракт ⟷ сервер забирає бали
  # уражених кадрів у чесних дерев НАЗАВЖДИ; заяву справжнього контракту на всьому uint16-діапазоні
  # EMA пінить `attractor_spec`. «Не виміряно» (`DELTA_T_UNKNOWN_S`) виключене з балів, не з
  # тесту: формула дає нуль, а ненульова заява на ньому — той самий слід чужого контракту.
  # ⚠️ Лічильник спрацьовує ДО авторитетного допуску SEC.40 (`commit_telemetry`), як і
  # `TELEMETRY_CCM_DECRYPT_OK_TOTAL`: дубль, що прослизнув пре-фільтр у гонці воркерів, лічиться
  # двічі — завищує число, стану правила `gt 0` не змінює. ⛔ Резервні коди тут — лише гроші:
  # рядок і далі пише сирий код у `bio_status`, і UI/інсайти/лист v1 читають його біологією
  # (стеля названа в `03_05 §2.1`; чесна прошивка цих кодів не шле — їх пропускає лише чужий контракт).
  def ccm_growth_points(hex_did, status_byte, bio_status, ema_delta_t_s)
    return 0 if status_byte.anybits?(PANIC_FLAG_BIT) || bio_status == :vm_error

    wire_gp = status_byte & 0x1F
    expected_gp = SilkenNet::Attractor.expected_homeostasis_gp(ema_delta_t_s)
    if bio_status != :homeostasis
      reason = "резервний код статусу #{(status_byte >> 5) & 0x03}"
    elsif wire_gp != expected_gp
      reason = "gp=#{wire_gp} ≠ перерахунок(ema=#{ema_delta_t_s}s)=#{expected_gp}"
    else
      return expected_gp * GROWTH_POINTS_WIRE_SCALE
    end

    SilkenNet::Metrics::GP_CONFORMANCE_MISMATCH_TOTAL.increment
    Rails.logger.warn("🔍 [GP Conformance] DID #{hex_did}: заява пристрою не пройшла тест — #{reason}; бали кадру утримано (FW.66 (Б)).")
    0
  end

  # [E.63/E.64 DCI] Conformance for the growth_points wire field of the ECB frame —
  # defense-in-depth twin of check_z_divergence! for the metabolic channel (E.63 made
  # delta_t drive growth_points directly on-device, out of the Z-divergence net).
  # STRUCTURAL only: the 21B frame carries the RAW delta_t, but firmware packs GP from
  # the EMA-smoothed one, so only the band is stateless-knowable: homeostasis → GP ∈
  # [GP_HOMEO_MIN..GP_HOMEO_MAX] (or the GP_UNMEASURED sentinel), stress → GP_STRESS
  # (anomaly/vm_error already zeroed upstream). A violation ⇒ a corrupt ECB block (no MIC
  # in the transitional frame), a forged StatusByte, or stale firmware. Observational
  # (fraud metric, never drops the packet) — same posture as check_z_divergence!.
  # The EXACT recompute is the CCM era's and it is no longer observational: it decides
  # the points themselves — `ccm_growth_points` [FW.66 (Б)].
  def check_metabolic_divergence!(tree, attributes, status_byte)
    wire_gp = status_byte & 0x1F

    conformant =
      case attributes[:bio_status]
      when :homeostasis
        # 🔴 [ARCH.102 / SILENCE-1, виправлено 2026-09-06] Пара `status = 0, GP = 0` —
        # ОГОЛОШЕНИЙ регістр «я тут, але метаболізм не виміряно», а не порушення смуги.
        # Прошивка віддає її окремою гілкою `pack_status_byte` і власним коментарем
        # каже, що бекенд розрізняє «зрив» від «не міряли» за СТАТУСОМ, не за балами —
        # а цей гард робив рівно протилежне й інкрементував fraud-лічильник на ЧЕСНІЙ
        # відмові пристрою (виміряно прямо; `expected_homeostasis_gp` уже повертала 0,
        # тобто дві половини одного присуду розійшлись — точна гілка знала сентинел,
        # структурна ні). Ціна мовчання — кожен кадр гомеостазу до прогріву EMA, а не
        # щоденна: на незатактованому календарі (FW.49) застигла мітка RTC дає `delta_t` = 0, тобто
        # сентинел, щостарту, але без такту RTC немає й WUT — кожен старт є скидом, і з нульовими
        # лічильниками grace замість телеметрії йде hello 0x56.
        # ⛔ Смуга НЕ розширена: `GP ∈ 1..4` при гомеостазі лишається порушенням —
        # прошивка таких значень не пакує, тож дискримінатор збережено. Емісії пара
        # не дає (`emission_eligible_growth_points` множить нуль), money-path закритий.
        wire_gp == SilkenNet::Attractor::GP_UNMEASURED ||
          wire_gp.between?(SilkenNet::Attractor::GP_HOMEO_MIN, SilkenNet::Attractor::GP_HOMEO_MAX)
      when :stress
        wire_gp == SilkenNet::Attractor::GP_STRESS
      else
        true # anomaly/vm_error GP already neutralised by emission_eligible_growth_points
      end

    return if conformant

    distrust "🔍 [Metabolic Divergence] DID #{tree.did}: status=#{attributes[:bio_status]}, " \
             "wire_growth_points=#{wire_gp} outside the firmware-guaranteed band. " \
             "Structural growth_points conformance violation."
  end

  # [DUAL COMPUTATION INTEGRITY] [SEC.11] Both server and device now
  # iterate the Lorenz attractor from byte-identical (x₀, y₀, z₀)
  # derived from per-tree K_seed via SilkenNet::SeedDerivation, with the
  # same Float64 kernel. So the raw Z values are numerically comparable.
  # The check — categorical mismatch: device claims `homeostasis` but server Z
  #      is outside the device's factory band (or vice versa).
  #      Meant to catch tampered firmware, but only on an intact warm chain — a
  #      lost/duplicated frame or a device cold start breaks it, and a forger who
  #      always claims homeostasis passes (`03_04 §7.3`, FW.66). Replay: see SEC.40.
  # ECB-only: the 21-byte frame carries no raw Z, so device Z is judged categorically
  # from the status bits; the CCM path runs no DCI at all [FW.66 (Б)], and with it
  # went the numeric FW.31 branch (`03_04 §7.1`).
  # Судимо тією смугою, якою рахує ПРИСТРІЙ, — заводською
  # (`Tree::DEVICE_DEFAULT_LORENZ_BAND`, константи ECB-контракту): інших він не
  # тримає, бо видачу смуги FW.8 знято [FW.66]. ⛔ Не судити смугою родини чи
  # кластера: пристрій нею не рахує, тож чесний пакет давав би категоричний
  # mismatch на невинному дереві — порівнюються два ОБЧИСЛЕННЯ, а не дві конфігурації.
  # Членство судить СИРИЙ z (`lorenz_state_z`) — ним класифікує прошивка;
  # `z_value` округлено до 4 знаків для зберігання, і на межі смуги воно
  # розводило б два обчислення. Механізм — `03_04 §5.3`.
  def check_z_divergence!(tree, attributes)
    raw_z = attributes[:lorenz_state_z]
    device_bio_status = attributes[:bio_status]
    return if raw_z.nil? || device_bio_status.nil?

    temp = lorenz_temperature(attributes)
    band = Tree::DEVICE_DEFAULT_LORENZ_BAND
    # ⛔ [E.64 2026-09-05] Імена БУЛИ `server_healthy`/`device_healthy` — і саме
    # цей епітет є насінням класу, що коштував трьох механізмів за один день
    # (per-tree алерт · per-cluster ентропія · ML-фіча). Тут не «здоровʼя», а
    # ЧЛЕНСТВО У СМУЗІ: обидві сторони кажуть лише «моє Z впало в очікуваний
    # інтервал», і збіг цих двох тверджень є печаткою DCI, не діагнозом.
    # ⛔ Не повертати «healthy» у жодну змінну на цьому шляху — ⊕ і в жоден РЯДОК,
    # який бачить людина. Заборона, ключована на слові «змінна», свій же периметр
    # і проминула: варн нижче друкував `healthy_range=` аж до 2026-09-20, тобто
    # епітет доїхав до операторського екрана тим каналом, якого припис не називав.
    # ⚠️ Друга половина того ж інциденту була гіршою за словникову: рядок друкував
    # СИРИЙ `thresholds[:max]`, тоді як вирок ухвалює ρ-стеля — тож черговий по
    # `🔴 Telemetry fraud detected` читав межу, яка вироку не виносила (у теплу
    # погоду ρ-стеля вища за 45). **Друкуй ту величину, яка СУДИЛА.**
    device_in_band = device_bio_status == :homeostasis

    return if in_lorenz_band?(raw_z, band, temp) == device_in_band

    # [ARCH.41] Before flagging fraud on a warm-start packet, attempt
    # cold-start re-derivation with three epoch_day candidates. A VBAT-loss
    # cold-boot uses firmware's RTC default (day 10_957, FIRMWARE_RTC_DEFAULT_EPOCH_DAY) as epoch_day instead
    # of today's, producing a different (x₀,y₀,z₀) that diverges from the
    # server's warm-start chain. If any candidate matches categorically,
    # the packet is legitimate — mark time_unsynced_fallback instead of
    # counting fraud (the clock rides every 2.05 poll reply — FW.60).
    return if !attributes[:cold_start_flag] && try_time_sync_recovery(tree, attributes, band, device_in_band)

    Rails.logger.warn(
      "🔍 [Z Divergence] DID #{tree.did}: device=#{device_bio_status}, " \
      "raw_z=#{raw_z}, band=#{band[:min]}..#{SilkenNet::Attractor.anomaly_ceiling(temp, band[:max])}. " \
      "Dual Computation Integrity mismatch."
    )
    # ⚖️ [FW.66 нога 1, founder 2026-10-05] Власний лічильник, НЕ fraud: P0 на цій гілці
    # будив чесні дерева з розірваним ланцюгом і ніколи — фальсифікатора homeostasis
    # (`03_04 §7.3`). ⛔ Ціна названа: підроблений `stress` P0 більше не будить — гілку
    # «stress → посуха» знімає реалізація (Б) (`00_07` FW.66).
    SilkenNet::Metrics::DCI_CATEGORICAL_MISMATCH_TOTAL.increment
  end

  # Членство Z у смузі так, як його судить прошивка: stress-підлога
  # абсолютна, а стеля аномалії ρ-ВІДНОСНА [E.64] — дзеркало `pack_status_byte`.
  def in_lorenz_band?(z, band, temp)
    z >= band[:min] && z <= SilkenNet::Attractor.anomaly_ceiling(temp, band[:max])
  end

  # [ARCH.41] Attempt cold-start re-derivation with three epoch_day candidates
  # to recover from VBAT-loss mismatch (firmware boots with stale RTC default).
  # Returns true and mutates +attributes+ when a candidate matches categorically,
  # preventing a false-positive fraud increment for a legitimate node that simply
  # hasn't received CMD_TIME_SYNC yet.
  #
  # Side effect on match: sets attributes[:time_unsynced_fallback] = true. Свіжий
  # час не ставиться в чергу окремо — Королева дістає `[0x9C][ts:4]` у кожній
  # 2.05-відповіді poll'а й перемотує маяк сама (FW.60, `03_02 §5а`).
  # Збіг судиться тією самою смугою й тим самим сирим z, що й основний шлях:
  # інакше recovery «знаходив» би чужу добу там, де основний шлях відкинув пакет
  # лише через смугу.
  def try_time_sync_recovery(tree, attributes, band, device_in_band)
    seed_bytes = tree.hardware_key&.binary_lorenz_seed
    return false if seed_bytes.nil?

    # [ARCH.41] Та сама доба, що й у cold-derive (`derivation_epoch_day`) — інакше
    # recovery шукав би збіг на ІНШІЙ сітці днів, ніж основний шлях, і «today−1»
    # перестав би означати сусідню добу того самого прийому.
    today = derivation_epoch_day
    candidates = [ today, today - 1, FIRMWARE_RTC_DEFAULT_EPOCH_DAY ]

    temp     = lorenz_temperature(attributes)
    acoustic = attributes[:acoustic_events]
    delta_t  = attributes[:metabolism_s]
    vcap     = attributes[:voltage_mv]

    candidates.each do |epoch_day|
      x0, y0, z0 = SilkenNet::Attractor.as_rtc_state(SilkenNet::SeedDerivation.initial_state(seed_bytes, epoch_day))
      *, z_candidate = SilkenNet::Attractor.calculate_z_from_state(x0, y0, z0, temp, acoustic, delta_t, vcap)
      next unless in_lorenz_band?(z_candidate, band, temp) == device_in_band

      attributes[:time_unsynced_fallback] = true
      Rails.logger.info(
        "[ARCH.41] DID #{tree.did}: epoch_day=#{epoch_day} cold-start candidate matched — " \
        "time_unsynced_fallback set."
      )
      return true
    end

    false
  end

  # [ARCH.41-B] Явний sentinel «час невідомий» з прошивки (acoustic = 0xFE).
  # На відміну від recovery (ARCH.41-A, детектив постфактум) — це голос самого
  # Солдата: «мій epoch_day застарілий». Нейтралізуємо acoustic до 0 ДО DCI
  # (пристрій рахував Лоренц з 0 — дзеркало Soldier_Acoustic_Wire_Value) і
  # ставимо time_unsynced_fallback; час доїде конвертом poll-відповіді. З HW.30 байт
  # іншого змісту, крім сентинела, не несе, тож після нейтралізації в рядку лежить
  # рівно правда дроту — 0, а не 254 вигаданих «подій».
  # DCI при цьому НЕ обходиться —
  # sentinel не може служити маскою для підробленого Z (fraud-логіка жива).
  def apply_time_uncertain_sentinel!(tree, attributes, hex_did)
    return unless attributes[:acoustic_events] == ACOUSTIC_TIME_UNCERTAIN_SENTINEL

    attributes[:acoustic_events] = 0
    attributes[:time_unsynced_fallback] = true
    Rails.logger.info(
      "🕰️ [ARCH.41-B] DID #{hex_did}: acoustic sentinel 0xFE — Soldier ще не чув " \
      "beacon'а (cold-boot після VBAT-loss?). Лоренц з acoustic=0."
    )
  end

  def commit_telemetry(tree, attributes)
    # [L1 QATT] Походження батча (Queen-attestation) — на кожному рядку:
    # downstream (mint-гейти майбутніх рунгів, fraud-аналіз, UI) бачить,
    # чи запис приїхав під валідним підписом Королеви. Єдина точка для
    # обох шляхів (ECB process_chunk + CCM process_ccm_chunk).
    attributes[:gateway_attested] = @gateway_attested
    # ⚖️ [FW.66 (Б) · S8b] Посилання на підписаний конверт — і на ECB-рядку (лист v1 його не несе,
    # рядок — так): доказ походження один на батч, незалежно від ери кадру.
    attributes[:qatt_envelope_sha256] = @qatt_envelope_sha256

    # [FW.65] Ширина contract-id на дроті: 14 біт на ECB, 7 на CCM (транзієнт CCM-шляху).
    id_mask = attributes.fetch(:fw_report_id_mask, TelemetryLog::FW_REPORT_ID_MASK)
    frame = attributes[:ccm_frame]
    firmware_mismatch = nil
    # [FW.2 · ARCH.35] Новіший кадр цього дерева вже прийнято: бэклог кільця лягає після живих, а затриманий запис — коли
    # захоче той, хто його тримає. Рядком такий кадр лягає, а живості, показів і стану прошивки не рухає. ECB-кадр номера
    # не має, тож там останнім лишається той, що прийшов останнім.
    overtaken = false

    # Транзакція фіксує телеметрію та стан дерева як єдине ціле.
    # Sidekiq jobs та alert dispatch винесено ЗА межі транзакції (див. нижче).
    log = ActiveRecord::Base.transaction do
      # ⚖️ [SEC.40] Авторитетний допуск CCM-кадру — у ТІЙ САМІЙ транзакції, що й рядок: відкат
      # рядка відкочує й допуск (ретрай не загубить кадр), а допуск без рядка неможливий.
      # Гард стоїть ПЕРЕД записом, тож Rollback тут нічого не губить.
      if frame
        top_fc = CcmReplayWindow.admit!(**frame) or raise ActiveRecord::Rollback
        overtaken = top_fc > frame[:frame_counter]
      end

      # [FW.57 F2] :lorenz_temperature_c is a transient DCI input (raw wire temp),
      # not a column — strip it before persisting (calibrated temperature_c stays).
      record = tree.telemetry_logs.create!(attributes.except(:lorenz_temperature_c, :fw_report_id_mask, :ccm_frame))

      # [СИНХРОНІЗАЦІЯ]: Оновлюємо денормалізований вольтаж для мапи без N+1
      tree.mark_seen!(record.voltage_mv, at: @received_at) unless overtaken

      # [ARCH.109] Перший рядок непідписаного батча — єдиний доказ, що почули саме цю Королеву (підписаний
      # штампує воркер за підписом). Тут, а не після циклу: аварійний протокол питає `Gateway#online?`
      # сповіщенням ЦЬОГО Ж кадру, і перша пожежа після тиші лишилась би без наказів.
      @gateway&.heard!(at: @received_at) if @committed.zero? && !@gateway_attested

      # ⛔ [ARCH.84, ⚖️ 2026-08-16] Тут стояв `update_health_streak!` — `UPDATE trees`
      # на КОЖЕН chunk, поверх `mark_seen!` того ж рядка, з row-lock до кінця
      # транзакції. Знято разом з усією anti-flapping-петлею: єдиний її читач мав
      # закривати біо-тривоги, а критерій не спростовував власний тригер (розбір —
      # `TelemetryLog` §знято + `00_07` ARCH.84).

      # [OTA MISMATCH] Дерево звітує не ту прошивку, що актуальна, — лише спостереження (ARCH.85);
      # лічильник — після коміту, поруч із лічильником чанків.
      firmware_mismatch = check_firmware_mismatch!(tree, record.firmware_version_id, id_mask: id_mask) unless overtaken

      record
    end
    # [SEC.40] Конкурентний дубль програв допуск між пре-фільтром і транзакцією: ні рядка,
    # ні сповіщень.
    if log.nil?
      reject_ccm_replay!(frame, CcmReplayWindow.rejection(**frame) || :duplicate)
      return
    end

    # [OBSERVABILITY / INF.26] Лічимо ЗАКОМІЧЕНІ чанки — і саме тому інкремент стоїть
    # ПІСЛЯ транзакції, а не всередині неї. Prometheus-реєстр не транзакційний: інкремент
    # усередині блоку переживає `ROLLBACK`, тож лічильник із докстрінгом «processed» рахував
    # би й ті чанки, яких у БД не існує. Це та сама межа, за якою вище винесено
    # Sidekiq-джоби й alert-dispatch — метрика просто не була в тому переліку.
    SilkenNet::Metrics::TELEMETRY_PROCESSED_TOTAL.increment
    SilkenNet::Metrics::TELEMETRY_FIRMWARE_MISMATCH_TOTAL.increment if firmware_mismatch

    # [UI.16] ЄДИНА точка накопичення зведення конверта — свідомо тут, впритул до
    # лічильника вище, бо в них тотожна семантика «чанк справді ліг у БД». Розводити
    # їх означало б завести другу відповідь на одне питання.
    tally_for_summary(attributes)
    # Обидва годинники лічать від попереднього прийому, а час обігнаного кадру лежить до нього.
    unless overtaken
      @frame_delta_ts[tree.did] << log.metabolism_s
      @coma_traces << [ tree.did, log.created_at ] if coma_trace?(log)
    end
    # [SEC.42 (б), друга вісь] Лише збір — пари судяться після циклу, бо виняток тут, після коміту рядка,
    # обірвав би хвіст чанка (сповіщення нижче). Паніка EMA не несе (NULL) — не кадр пари.
    if frame && log.ema_delta_t_s
      @ccm_ema_frames[tree.id] << { did: tree.did, fc: frame[:frame_counter], raw: log.metabolism_s, ema: log.ema_delta_t_s }
    end

    # [BUG FIX: Phantom Sidekiq Jobs via EmergencyResponseService]:
    # AlertDispatchService.analyze_and_trigger! виноситься ЗА межі транзакції.
    # Всередині транзакції EmergencyResponseService.call → ActuatorCommand.insert_all
    # — джоби, поставлені звідти, потрапляли в Redis ДО commit.
    # При rollback TelemetryLog актуаторні команди вже в черзі, але записів немає.
    # EwsAlert не має FK до TelemetryLog, тому його створення поза транзакцією безпечне:
    # найгірший випадок — пропущений алерт (acceptable), а не phantom job (небезпечно).
    #
    # Ловимо ЛИШЕ довкола dispatch: рядок уже закомічено, і збій сповіщення не робить його
    # провальним чанком. (Доти гард ще й не давав винятку винести зарахування балів у гаманець —
    # гаманець знято зрізом W1, DOC-T.131.)
    device_order = frame ? { frame: frame.values_at(:key_epoch, :frame_counter), overtaken: overtaken } : {}
    begin
      AlertDispatchService.analyze_and_trigger!(log, fw_report_id_mask: id_mask, received_at: @received_at, **device_order)
    rescue StandardError => e
      Rails.logger.error "🛑 [Alert Dispatch] DID #{tree.did}: #{e.class}: #{e.message} — " \
                         "рядок закомічено; сповіщення кадру втрачено.\n" \
                         "#{Array(e.backtrace).first(5).join("\n")}"
      SilkenNet::SentryReport.capture(e, extra: { did: tree.did })
    end
    # ⊕ [DOC-T.131 · W1] Зарахування балів кадру в гаманець дерева (зважене породою, обрізане
    # відром E.64) знято разом із гаманцем: бали лишаються в `telemetry_logs.growth_points`,
    # у листі якоря v2 і в добових інсайтах.
  end

  # [OTA MISMATCH DETECTION]: Перевіряємо, чи прошивка дерева актуальна.
  # [SEC.20] Порівнюємо ЛИШЕ звіти нової семантики (semantic-біт): вони несуть
  # contract-id по модулю 14 біт. Legacy-кадри везуть C-image константу, яку
  # bytecode-OTA не міняє — старе пряме порівняння з BioContractFirmware.id
  # було яблуками-з-грушами (вічний fw_pending після першої ж кампанії).
  # Кешуємо latest_firmware_id на рівні батчу (1 SQL-запит на весь пакет).
  # [FW.65] Модуль порівняння — модуль ДРОТУ ери (`id_mask`): CCM везе id7, і порівняння за
  # 14 бітами давало хибний mismatch на КОЖНОМУ CCM-аплінку, щойно `BioContractFirmware.id ≥ 128`.
  def check_firmware_mismatch!(tree, reported_firmware_id, id_mask: TelemetryLog::FW_REPORT_ID_MASK)
    return if reported_firmware_id.blank?
    return unless reported_firmware_id.anybits?(TelemetryLog::FW_REPORT_SEMANTIC_BIT)

    latest_id = latest_tree_firmware_id
    return if latest_id.nil?
    reported_contract = reported_firmware_id & id_mask
    return if reported_contract == (latest_id & id_mask)

    return unless tree.firmware_fw_idle? || tree.firmware_fw_completed? || tree.firmware_fw_failed?

    # 🔴 [ARCH.85] СПОСТЕРЕЖНЕ, ще не дієве — присуд власника 2026-08-14.
    #
    # Цей тракт не біг ЖОДНОГО разу: писальників `target_hardware_type` у `app/`
    # було нуль до фіксу форми завантаження прошивки, тож `latest_tree_firmware_id`
    # завжди віддавав `nil` і виконання виходило рядком вище. Щойно хтось
    # задеплоїть типований реліз, перший в історії прогін відбудеться ОДРАЗУ в
    # полі, на гарячому шляху телеметрії, і при хибній деривації позначив би
    # `fw_pending` весь флот — а downlink-ретрансміту в цього стану немає
    # (`FW.63`). Клас «інертне детонує в день активації».
    #
    # ⚠️ Прапорця-перемикача тут свідомо НЕМА: забутий прапорець стає тихо
    # вимкненим захистом (прецедент INF.11 — Hadron був єдиний flag-only, і це
    # захарднили). Замість нього — гілка, що ПИШЕ спостереження й не міняє
    # стану. Дієвий рядок (`update_all(firmware_update_status: :fw_pending)`)
    # знято, а не закоментовано: закоментований код гниє мовчки, а `git log -S`
    # його віддає. Повертати — ПІСЛЯ того, як `TELEMETRY_FIRMWARE_MISMATCH_TOTAL`
    # покаже правдоподібні числа на живому флоті (лічить викликач, за `true` звідси).
    #
    # ⚠️ Стрілка тут вела в `ARCH.85`, а той у §🗄️ і цієї умови НЕ несе: реф
    # резолвився ідеально, зміст помер. Живий дім тригера — `00_07` ARCH.59
    # (residual `fw_pending`-споживача), і саме там його треба питати.
    Rails.logger.info(
      "🔄 [ARCH.85 OTA Mismatch · спостереження] Дерево #{tree.did}: " \
      "contract #{TelemetryLog.contract_id_label(reported_contract, id_mask)} != latest #{latest_id}. Стан НЕ змінено."
    )
    true
  end

  # Lazy-кешований ID останньої активної прошивки для дерев (1 запит на весь батч)
  def latest_tree_firmware_id
    return @latest_firmware_id if defined?(@latest_firmware_id_loaded)

    @latest_firmware_id_loaded = true
    @latest_firmware_id = BioContractFirmware.active
                                             .where(target_hardware_type: "Tree")
                                             .order(id: :desc)
                                             .pick(:id)
  end
end
