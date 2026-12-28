# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

class TelemetryUnpackerService < ApplicationService
  # [FW.2 wire-rev2.2] Запис батча — 31 Б: кадр ефіру (30 Б: [DID:4][gossip:1][FC:3 BE] AAD + [ciphertext:14] + [MIC:8])
  # і |RSSI|, яке Королева вставила після DID. Іншого запису сервер не знає (00_07 FW.2; тег pre-ecb-cut-2026-12-28).
  # Розкладка й підстави — docs/03_05 §2.1, wire-budget ledger.
  CCM_CHUNK_SIZE             = 31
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

  # [FW.29] Паніка — біт 7 байта статусу.
  PANIC_FLAG_BIT = 0x80
  # [ARCH.102] Поля, яких panic-кадр НЕ міряє: vcap/temp/dt — нулі збирача `Trigger_Emergency_LoRa_TX`, EMA-delta_t —
  # літерал 0 (справжню пише лише Фаза 2).
  PANIC_UNMEASURED_ATTRIBUTES = %i[voltage_mv temperature_c metabolism_s ema_delta_t_s].freeze

  # --- МЕЖІ РЕАЛЬНОСТІ (Sanity Bounds) ---
  # Виключаємо сенсорний шум: ADC глюки, що виходять за межі фізики
  SAFE_VOLTAGE_RANGE = (0..5000)      # 0 - 5В
  # Гарячий край — стеля дроту CCM: виміряне прошивка обрізає до 127 (`Adc_Temp_Wire_C`; рівність пінить спека).
  # ⛔ Не звужувати до «розумного» числа: на стелі 90 кадр із найгарячішої пожежі відкидався як шум і лічився fraud-ом.
  SAFE_TEMP_RANGE    = (-45..127)
  # [FW.50 · FW.66 (Б)] Сентинел «температуру не виміряно» CCM-кадру — дзеркало
  # `ADC_TEMP_UNMEASURED_C` (firmware/common/adc_convert.h; рівність пінить спека).
  CCM_TEMP_UNMEASURED_C = -128

  # [L1 QATT] gateway_attested: батч пройшов Ed25519-верифікацію Королеви
  # (UnpackTelemetryWorker) — прапор протягується у кожен TelemetryLog-рядок.
  # [ARCH.41] `received_at` — момент ПРИЙОМУ пакета, привезений із job-аргументів (`UnpackTelemetryWorker`), тобто
  # стабільний між Sidekiq-ретраями: ним штампується живість. `nil` ⇒ «зараз» (bench/HIL).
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
  # (`envelope_tally`), бо кадри попередньої спроби не втрата.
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

  # Хвіст, коротший за запис, — вирівнювання конверта чи обрізана передача.
  def self.records_of(batch) = batch.b.scan(/.{#{CCM_CHUNK_SIZE}}/m)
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
    chunks.sort_by! { |chunk| [ sealed_by_previous_key?(chunk) ? 0 : 1, chunk.byteslice(6, 3) ] }
    # [SEC.42 (б)] Попередній прийом — ДО обробки: `mark_seen!` нижче рухає його на кожному кадрі.
    @seen_before = @trees_cache.transform_values(&:last_seen_at)
    @frame_delta_ts = Hash.new { |h, did| h[did] = [] }
    # [SEC.42 (б), друга вісь] Попередній кадр CCM кожного дерева — теж ДО обробки (рядки цього конверта
    # стали б «останніми» самі собі).
    @previous_ccm_frames = preload_previous_ccm_frames
    @ccm_ema_frames = Hash.new { |h, tree_id| h[tree_id] = [] }
    @coma_traces = []
    @retry_cause = nil

    @committed  = 0
    @statuses   = Hash.new(0)
    @panics     = 0
    @duplicates = 0

    chunks.each { |chunk| process_ccm_chunk(chunk) }

    # Спостерігачі — після запису рядків, тож збій одного не сміє ні з'їсти слідів сусіда, ні повернути батч на повтор.
    observing { observe_coma_traces }
    observing { observe_delta_t_coverage }
    observing { observe_ema_recurrence }

    # 🔴 [ARCH.45] Збій БАЗИ — не битий кадр: проковтнутий у чанку, він робив джобу «успішною», QATT-nonce ставав
    # "done", і кадри, яких Королева вже не тримає, зникали. Тож піднімаємо його після циклу — Sidekiq-ретрай
    # дотисне батч, а кадр, що ліг, удруге не пустить вікно повтору (SEC.40).
    raise @retry_cause if @retry_cause

    Summary.new(records: chunks.size, **envelope_tally)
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
  # і кому переживає, а pulse SILENCE-1 несе сентинел в обох полях. Паніка (сенсори NULL) не слід.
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
  # `hardware_key` — тим самим запитом: ключ сесії потрібен кожному кадру.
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

  # [FW.2 wire-rev2.2] AES-128-CCM 31-byte chunk. Layout:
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

    # [ARCH.54] DID = 0 is spoofed or legacy. A Queen never speaks as a Soldier: her pulse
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
    # яку читають TelemetryLog-хелпери. ⚠️ Значення 0xFE/0xFF тут — звичайні звіти (відкат id 126/127), не сентинели.
    fw_report = TelemetryLog::FW_REPORT_SEMANTIC_BIT |
                (fw_report7.anybits?(0x80) ? TelemetryLog::FW_REPORT_REVERTED_BIT : 0) |
                (fw_report7 & TelemetryLog::FW_REPORT_ID_MASK)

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
    # контракт пристрою повертає 0 (1 і 2 — резерв), фізичний tamper їде PANIC_FLAG.
    case code
    when 0 then :homeostasis
    when 1 then :stress
    when 2 then :anomaly
    when 3 then :vm_error
    end
  end

  # [FW.29-PACK] 5-бітні бали дроту → бали рядка (0..62).
  GROWTH_POINTS_WIRE_SCALE = 2

  # ⚖️ [FW.66 (Б) · «утримання» GP — founder 2026-10-10, присуд (1) врізки `03_04 §7.3`] Бали
  # кадру рахує СЕРВЕР — `expected_homeostasis_gp` над MIC-автентифікованим EMA-входом, — а байт
  # статусу пристрою лише тест відповідності. Розбіжність = бали кадру не нараховуються зовсім
  # (ні відкладено, ні шляхом повернення — ескроу-архітектури немає, ARCH.116) і лічаться власним
  # лічильником під warning-правилом `sn-alert-gp-conformance-mismatch`, без `EwsAlert` і без
  # fraud-лічильника: той будить P0, а розбіжність — це «на вузлі не наш контракт» (баг чи
  # підміна), не доказ крадіжки. Коди статусу (⚖️ делеговано 2026-10-10, `03_05 §2.1`):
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

  def commit_telemetry(tree, attributes)
    # [L1 QATT] Походження батча (Queen-attestation) — на кожному рядку:
    # downstream (mint-гейти майбутніх рунгів, fraud-аналіз, UI) бачить,
    # чи запис приїхав під валідним підписом Королеви.
    attributes[:gateway_attested] = @gateway_attested
    # ⚖️ [FW.66 (Б) · S8b] Посилання на підписаний конверт: доказ походження один на батч.
    attributes[:qatt_envelope_sha256] = @qatt_envelope_sha256

    frame = attributes[:ccm_frame]
    firmware_mismatch = nil
    # [FW.2 · ARCH.35] Новіший кадр цього дерева вже прийнято: бэклог кільця лягає після живих, а затриманий запис — коли
    # захоче той, хто його тримає. Рядком такий кадр лягає, а живості, показів і стану прошивки не рухає.
    overtaken = false

    # Транзакція фіксує телеметрію та стан дерева як єдине ціле.
    # Sidekiq jobs та alert dispatch винесено ЗА межі транзакції (див. нижче).
    log = ActiveRecord::Base.transaction do
      # ⚖️ [SEC.40] Авторитетний допуск CCM-кадру — у ТІЙ САМІЙ транзакції, що й рядок: відкат
      # рядка відкочує й допуск (ретрай не загубить кадр), а допуск без рядка неможливий.
      # Гард стоїть ПЕРЕД записом, тож Rollback тут нічого не губить.
      top_fc = CcmReplayWindow.admit!(**frame) or raise ActiveRecord::Rollback
      overtaken = top_fc > frame[:frame_counter]

      record = tree.telemetry_logs.create!(attributes.except(:ccm_frame))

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
      firmware_mismatch = check_firmware_mismatch!(tree, record.firmware_version_id) unless overtaken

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
    if log.ema_delta_t_s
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
    begin
      AlertDispatchService.analyze_and_trigger!(log, received_at: @received_at, overtaken: overtaken,
                                                     frame: frame.values_at(:key_epoch, :frame_counter))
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
  # contract-id за модулем дроту — 7 біт (`FW_REPORT_ID_MASK`); порівняння з
  # `BioContractFirmware.id` без модуля давало хибний mismatch, щойно id ≥ 128 (FW.65).
  # Кешуємо latest_firmware_id на рівні батчу (1 SQL-запит на весь пакет).
  def check_firmware_mismatch!(tree, reported_firmware_id)
    return if reported_firmware_id.blank?
    return unless reported_firmware_id.anybits?(TelemetryLog::FW_REPORT_SEMANTIC_BIT)

    latest_id = latest_tree_firmware_id
    return if latest_id.nil?
    reported_contract = reported_firmware_id & TelemetryLog::FW_REPORT_ID_MASK
    return if reported_contract == (latest_id & TelemetryLog::FW_REPORT_ID_MASK)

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
      "contract #{TelemetryLog.contract_id_label(reported_contract)} != latest #{latest_id}. Стан НЕ змінено."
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
