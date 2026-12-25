# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "base64"
require "openssl"

class UnpackTelemetryWorker
  include Sidekiq::Job
  include UplinkRetryPolicy
  # 🔴 [ARCH.59, ⚖️ 2026-08-21] Тут СВІДОМО немає TTL у черзі (`expires_in`), і це не
  # пропуск. ⛔ Відкинута теза: «застаріла телеметрія лише витрачає CPU» — СПРОСТОВАНО:
  # цей воркер веде до `TelemetryUnpackerService` → `telemetry_logs`, тобто відкинутий
  # пакет — це рядок свідчення, якого не буде ні в листі тижневого якоря, ні в
  # lineage-бандлі. OSS-Sidekiq опцію не читає, а Pro, з яким протухла джоба
  # відкидалась би без виконання й без сліду (у батчі — як success), не купуємо
  # (⚖️ 2026-12-17). Backpressure на цій черзі вирішуємо ємністю та пріоритетом, ніколи
  # тихим дропом даних. Канон — `04_02 §11`.
  sidekiq_options queue: "uplink"

  # [FW.2] Підписаний батч іншої ери дроту, ніж `TELEMETRY_CCM_ENABLED`.
  class WireEraMismatchError < StandardError; end

  # Розмір IV для AES-256-CBC (один AES-блок = 16 байт)
  AES_IV_SIZE = 16

  # === [L1 QATT] Trust-origin L1 — Queen-attestation батч-конверта ===
  # Канон: 05_02 «Trust-origin ladder» (рунг L1) + 03_05 §2.2 (wire);
  # firmware-дзеркало розкладки — firmware/common/queen_attest.h.
  # Підписаний payload (v2, [ARCH.54] — health-блок у header; v1 вилучено
  # ПОВНІСТЮ: флоту в полі нема, redefine дешевший за дуал-версію):
  #   [ver:1=0x02][unix_ts:4 BE][flush_seq:4 BE][health:8][IV:16][ct][sig:64]
  # Encrypt-then-sign: підпис верифікується ДО decrypt (без padding-оракулів).
  # Повідомлення = DOMAIN_TAG ‖ uid_len ‖ uid ‖ <payload без хвостового sig> —
  # UID з CoAP URI вшито у підпис (батч не сплайснути між шлюзами).
  # Health 8B: [uptime_min:u24 BE][cifo_fill][lora_rx_drops][coap_fail][csq][flags]
  # — пульс Королеви ПІДПИСАНИЙ разом з батчем (masking-attack закритий);
  # wire-дім: firmware/common/queen_attest.h (One-Home розкладки); серверна половина розкладки й
  # повідомлення підпису — lib/qatt_envelope_signature.rb (її читають і офлайн-верифікатори), тут — посилання.
  QATT_SIG_LEN    = QattEnvelopeSignature::SIG_LEN
  QATT_HEALTH_LEN = QattEnvelopeSignature::HEALTH_LEN
  QATT_HEADER_LEN = QattEnvelopeSignature::HEADER_LEN
  QATT_VERSION_2  = QattEnvelopeSignature::VERSION
  QATT_DOMAIN_TAG = QattEnvelopeSignature::DOMAIN_TAG
  QATT_CSQ_NOT_READ = 0xFF
  # Residue-дискримінатор: legacy [IV][ct] ≡ 0 (mod 16), підписаний ≡ 1 —
  # довжини ніколи не перетинаються, magic-вгадування проти random-IV не треба.
  # ct = 0 легальний ([ARCH.54] empty-flush heartbeat — конверт без записів).
  QATT_RESIDUE    = QattEnvelopeSignature::RESIDUE
  QATT_MIN_SIZE   = QattEnvelopeSignature::MIN_LEN
  # Replay-вікно: дубль підпису (SHA256-nonce, патерн M2M/S6.1) ріжеться
  # в межах TTL; replay ПІСЛЯ вікна — задокументований residual (03_05 §2.2),
  # строго кращий за «replay будь-коли» на L0. ⊕ [S8b] Для атестованого батча з даними його
  # закрито назавжди — розпакований конверт лежить у `qatt_envelopes` (`verify_qatt_envelope`);
  # лишається для heartbeat, який не зберігається, — але живості такий повтор не рухає (`QATT_PROOF_MAX_AGE`).
  QATT_NONCE_TTL  = 30.days
  # [ARCH.109] Підписаний час, старший за це, про «зараз» не свідчить (`stale_signed_time?`). Доба запасу — щоб повтор
  # не проліз у мить, коли nonce уже сплив: годинник Королеви може трохи бігти вперед.
  QATT_PROOF_MAX_AGE = QATT_NONCE_TTL - 1.day
  # [SEC.39] Скоуп фолбеку в `ReplayNonce` — коли Redis-шлях недоступний.
  QATT_FALLBACK_SCOPE = "qatt_fallback"
  # Finalize-маркер двофазного nonce: батч розпаковано, будь-який повтор
  # (свій чи чужий) = replay. Колізія з owner-token структурно неможлива:
  # jid = 24 hex-символи, random-token = 16.
  QATT_NONCE_DONE = "done"

  # Сигнатура perform: encoded_payload, sender_ip, gateway_uid, received_at_iso
  # (останній — необов'язковий).
  # gateway_uid — незашифрований UID з CoAP URI-Path (/telemetry/batch/<UID>), і шлюз шукають ЛИШЕ за ним.
  # ⛔ Не за `sender_ip`: адреса — вихід CGNAT чи роутера, спільний для багатьох Королев, тож батч незнайомої читався б
  # ключем сусідки, і хибний слід вів би до здорової (`03_02 §4`). Адреса тут — лише для запису на доведений шлюз.
  #
  # 🔴 `received_at_iso` — момент ПРИЙОМУ пакета, зафіксований інтейком і
  # серіалізований у job-аргументи, тобто він ПЕРЕЖИВАЄ Sidekiq-ретрай [ARCH.41].
  # Без нього cold-start деривація Лоренца падала на `Time.now.utc` у момент
  # ОБРОБКИ: ретрай через межу півночі UTC давав інший `epoch_day` → інший
  # (x₀,y₀,z₀) → категоричний DCI-мисматч на чесному дереві. ⚠️ Три ратифіковані
  # мітигації ARCH.41 цього кута НЕ покривають: `-C` (grace) і `-B` (sentinel)
  # стережуть НЕсинхронізований пристрій, а `-A` (`try_time_sync_recovery`)
  # викликається лише при `!cold_start_flag` — тобто рівно там, де деривації нема.
  # ⚠️ І день ОБРОБКИ тут не рятує в жодній формі: `telemetry_log.created_at`
  # ставиться при вставці, тобто на ретраї він теж новий — цей аргумент є єдиною
  # величиною тракту, що не рухається між спробами.
  # 🔒 `nil` лишається легальним (bench/HIL/спеки кличуть воркер напряму) і
  # означає «прийом = зараз»; обидва ПРОДОВІ enqueuer'и передають його явно, і
  # це пінує `spec/quality/telemetry_received_at_propagation_spec.rb`.
  def perform(encoded_payload, sender_ip, gateway_uid, received_at_iso = nil)
    # Sentry context: tag with gateway UID for error correlation
    Sentry.set_tags(gateway_uid: gateway_uid || "unknown")

    # 1. ДЕКОДУВАННЯ (Extraction)
    # Отримуємо сирі байти, що прийшли через CoAP/UDP. Декод нестрогий: бите не кидає, а спиняється на розшифруванні під
    # його ж міткою. Ловити ArgumentError довкола всього `perform` не можна — він проковтнув би й нашу помилку.
    binary_payload = Base64.decode64(encoded_payload)

    # 2. ІДЕНТИФІКАЦІЯ ШЛЮЗУ (The Queen Node)
    # Форму UID судить і демон, але він — окремий образ на анкері, і старіший кладе в чергу все, що прийшло в датаграмі.
    # Нульового байта Postgres не приймає: така джоба падала б у повторах 16 годин, а прислати їх може будь-хто.
    uid = gateway_uid.to_s.strip.upcase
    gateway = Gateway.find_by(uid: uid) if uid.match?(CoapServerPdu::GATEWAY_UID)

    unless gateway
      Rails.logger.warn "⚠️ [Uplink] Невідоме джерело: UID=#{gateway_uid.inspect}, IP=#{sender_ip}. Скидання з'єднання."
      SilkenNet::Metrics::COAP_PACKETS_RECEIVED_TOTAL.increment(labels: { status: "unknown_device" })
      return
    end

    # [ARCH.41 · ARCH.59 лік 2] Момент ПРИЙОМУ — один розбір на джобу: ним штампуються живість
    # шлюзу, конверт, пульс Королеви й доба cold-derive.
    @received_at = parse_received_at(received_at_iso)

    # 3. ДЕШИФРУВАННЯ БАТЧА — ключем, який Королева тримає ЗАРАЗ
    # (`HardwareKey#coap_binary_key`: у Dual-Key Grace це попередній)
    key_record = HardwareKey.find_by(device_uid: gateway.uid)

    unless key_record
      Rails.logger.error "🚨 [Security] Відсутній HardwareKey для Королеви #{gateway.uid}!"
      SilkenNet::Metrics::COAP_PACKETS_RECEIVED_TOTAL.increment(labels: { status: "decrypt_error" })
      return
    end

    # [L1 QATT] Підписаний конверт детектиться за residue довжини й
    # верифікується ДО decrypt. :reject = drop без retry (підпис не «одужає»);
    # :unverified = конверт є, але pubkey не зареєстровано → обробка як L0
    # (суворість нічого не дає, поки L0 приймається беззастережно) + метрика;
    # :stale = підпис чинний, а час у ньому старий → рядки атестовані, живості немає.
    gateway_attested = false
    qatt_envelope_sha256 = nil
    if qatt_envelope?(binary_payload)
      envelope = binary_payload
      verdict = verify_qatt_envelope(binary_payload, gateway, key_record)
      if verdict == :reject
        SilkenNet::Metrics::COAP_PACKETS_RECEIVED_TOTAL.increment(labels: { status: "attest_rejected" })
        return
      end

      gateway_attested = verdict.in?(%i[attested stale])
      # 🔴 [ARCH.109 · UI.7] Живість і IP (модеми Starlink/LTE його міняють) — лише за ДОКАЗОМ, що почули
      # саме цю Королеву: чинний підпис тут або, для L0, рядок, що ліг (нижче). ⛔ Не вище: доти штамп стояв
      # до перевірки, і три байти від будь-кого «оживляли» мертвий шлюз — гасили сторож тиші (`queen_offline`)
      # і сходились за «залізо підтвердило» (`MaintenanceRecord#hardware_pulse_confirmed?`).
      gateway.heard!(new_ip: sender_ip, at: @received_at) if verdict == :attested
      binary_payload = binary_payload.byteslice(
        QATT_HEADER_LEN, binary_payload.bytesize - QATT_HEADER_LEN - QATT_SIG_LEN
      )

      # [ARCH.54] Empty-flush heartbeat: конверт без записів (лише IV,
      # ct = 0). Пульс уже енкʼюнутий у :attested-гілці; батча нема —
      # decrypt/unpack пропускаємо чесно (легально ЛИШЕ під конвертом:
      # голий 16B-legacy без ct лишається сміттям, як і був).
      if binary_payload.bytesize == AES_IV_SIZE
        SilkenNet::Metrics::COAP_PACKETS_RECEIVED_TOTAL.increment(labels: { status: "success" })
        finalize_qatt_nonce! if @qatt_nonce_digest
        return
      end

      # 🔴 [FW.2] Прапорець ери один на всі кластери, а біт ери (останній байт header'а) підписаний разом із батчем, тож
      # чужої розкладки не вгадуємо: ECB-розбір CCM-батча дає вигадані рядки й пожежі, а решта кадрів зникає за
      # «успіхом». Виняток лишає батч у повторах: прапорець наздожене — той самий jid його дотисне, ні — DeadSet.
      # Доти рядків немає ні від кого, а Королева на вигляд здорова (живість і пульс уже стоять), тож кожна спроба
      # лічиться: мітку читає P0 `sn-alert-wire-era-mismatch`.
      # Непідписаному біту ери вірити не можна — там пасок стоїть у розборі (`TelemetryUnpackerService#process_chunk`).
      if gateway_attested &&
         envelope.getbyte(QATT_HEADER_LEN - 1).anybits?(GatewayTelemetryLog::HFLAG_CCM_ERA) != TelemetryUnpackerService.ccm_enabled?
        SilkenNet::Metrics::COAP_PACKETS_RECEIVED_TOTAL.increment(labels: { status: "wire_era_mismatch" })
        raise WireEraMismatchError, "#{gateway.uid}: ера підписаного батча розійшлась із TELEMETRY_CCM_ENABLED"
      end

      # ⚖️ [FW.66 (Б) · S8b — `05_02 §E.60`] Конверт АТЕСТОВАНОГО батча — доказ листа Меркла v2: його
      # байти зберігаються ДО розпакування (рядки посилаються на вже записаний), ідемпотентно для ретраю.
      # Неатестований (`:unverified`) і heartbeat не зберігаються: перший нічого не доводить, на другий
      # не посилається жоден рядок.
      if gateway_attested
        qatt_envelope_sha256 = QattEnvelope.record!(
          envelope: envelope, gateway: gateway, public_key_hex: key_record.ed25519_public_key_hex,
          received_at: @received_at || Time.current
        )
        # Конверт, що вже належить ІНШІЙ Королеві, доказом цього батча не є: рядки йдуть як L0, щоб
        # NULL-хеш на рядку завжди означав «не атестовано», а не «атестовано без доказу».
        gateway_attested = false if qatt_envelope_sha256.nil?
      end
    end

    decrypted_data = decrypt_aes(binary_payload, key_record.coap_binary_key)

    # nil означає ФОРМУ батча (закороткий / не вирівняний), не ключ: CBC без MAC
    # чужим ключем не падає, а дає сміття, яке відсіє розпакувальник.
    unless decrypted_data
      Rails.logger.error "🛑 [Security] Батч від #{gateway.uid} не розшифровний: закороткий або не вирівняний до AES-блоку."
      SilkenNet::Metrics::COAP_PACKETS_RECEIVED_TOTAL.increment(labels: { status: "decrypt_error" })
      return
    end

    # [ARCH.59 · ARCH.45] Повтор власного батча застає рядки, що вже лягли: Sidekiq убив тред на `:timeout:` або впала база.
    # Останній із них міг лишитись без тривоги, тож судимо його ще раз — і ДО решти: далі останнім стане вже інший.
    # ⚠️ Стеля: рядки непідписаного батча свого конверта не називають, тож на ECB він лягає ще раз.
    landed = @resumed && qatt_envelope_sha256 ? landed_rows(qatt_envelope_sha256, decrypted_data) : []
    judge_again(landed.last) if landed.any?

    # 4. ПЕРЕДАЧА В СЕРВІС РОЗПАКОВКИ
    # Конвеєр: [DID:4][RSSI:1][Payload:16] x N
    # [L1 QATT] gateway_attested протягується до кожного TelemetryLog-рядка.
    # [ARCH.41] received_at — стабільний між ретраями якір доби для cold-derive.
    summary = unpack(decrypted_data, landed, gateway.id,
                     gateway_attested: gateway_attested, qatt_envelope_sha256: qatt_envelope_sha256, received_at: @received_at)
    # [ARCH.109] L0: підпису немає, тож доказ — закомічений рядок. Час уже проштампував розпакувальник
    # (першим рядком, до сповіщень кадру); тут — IP і рядок у памʼяті, який читає зведення нижче.
    after_unpack { gateway.heard!(new_ip: sender_ip, at: @received_at) } if !gateway_attested && summary.committed.positive?

    # ⚡ [СИНХРОНІЗАЦІЯ]: Трансляція ЗВЕДЕННЯ конверта в Матрицю (UI).
    # 🔴 [UI.16] Виклик СТОЯВ ТУТ ВИЩЕ — перед розпакуванням, — і саме тому [UI.4]
    # мусив рятувати його `rescue`-ізоляцією: зовнішній `rescue` у `perform` виняток
    # не ковтає, а ПЕРЕКИДАЄ заради Sidekiq-retry, тож стабільно падаюча ПРИКРАСА
    # робила батч таким, що ніколи не розпакується (ретраї вичерпуються → dead set,
    # черга №1, найдорожчі дані платформи). Перенесення знімає цей hazard
    # СТРУКТУРНО, а не гардом: після цього рядка збій рендера фізично не має чого
    # завадити — записи вже в БД. `rescue` всередині лишається, але його предмет
    # інший і скромніший: не втратити конверт через кабель, а не врятувати тракт.
    # 🔴 [ARCH.109] Рядок стрічки каже «Королева прислала», тож без доказу його немає: датаграму з її UID кладе будь-хто.
    broadcast_to_matrix(gateway, summary) if gateway_attested || summary.committed.positive?

    # [FW.66 (Б) · S8b] Довговічна половина «done» — ДО nonce: переживає втрату Redis, і свіжий claim
    # на розпакованому конверті читається повтором, а на нерозпакованому — дотисканням батча.
    # «Розпаковано» = закомічено хоч один рядок. Нуль рядків тут — ВІДКИНУТІ кадри (шум, чужий DID, MIC), а не
    # збій бази: той `TelemetryUnpackerService#perform` піднімає сам, і nonce лишається за цією джобою — ретрай
    # тим самим jid дотисне батч (`:resumed`), а не прочитається повтором.
    if qatt_envelope_sha256 && summary.committed.positive?
      after_unpack { QattEnvelope.where(sha256: qatt_envelope_sha256).update_all(unpacked_at: Time.current) }
    end
    # [L1 QATT] Фаза 2: батч розпаковано — nonce стає незворотним ("done").
    after_unpack { finalize_qatt_nonce! } if @qatt_nonce_digest

    # [S2.4] Track successful CoAP packet processing for Prometheus
    SilkenNet::Metrics::COAP_PACKETS_RECEIVED_TOTAL.increment(labels: { status: "success" })

  rescue StandardError => e
    # [ВИПРАВЛЕНО: Broad Rescue Trace]: Додано перші 10 рядків трейсу для швидкої діагностики у продакшені
    backtrace_summary = e.backtrace.first(10).join("\n")
    Rails.logger.error "🚨 [Uplink Critical] Збій обробки батча: #{e.message}\n#{backtrace_summary}"

    # Ми прокидаємо помилку далі, щоб Sidekiq міг зробити retry
    raise e
  end

  private

  # [ARCH.45] Кроки ПІСЛЯ розпакування: рядки вже лягли, тож повертати батч на повтор заради позначки чи IP можна
  # лише там, де повтор їх не подвоїть. На ECB ручається за це тільки збережений конверт (`#unpack`), а батч без нього ліг
  # би ще раз, тож збій тут, хай який, лишає слід, а не повтор. Ціна: конверт без позначки читається «нерозпакованим», і
  # після строку nonce його чужий повтор ліг би ще раз.
  def after_unpack
    yield
  rescue StandardError => e
    raise if TelemetryUnpackerService.replay_safe?

    Rails.logger.error "🛑 [Uplink] Крок після розпакування не вдався (#{e.class}: #{e.message}) — рядки в базі, " \
                       "ECB-батч не повторюємо."
    SilkenNet::SentryReport.capture(e)
  end

  # [ARCH.59] Рядки, які цей конверт уже поклав, у порядку запису. Дерева батча — заради індексу: за самим хешем база
  # читала б телеметрію всього місяця. Доба запасу під межею — на розбіжність годинників демона й job-процесу.
  def landed_rows(envelope_sha256, batch)
    dids = TelemetryUnpackerService.records_of(batch).map { |record| TelemetryUnpackerService.did_of(record) }
    TelemetryLog.includes(:tree).where(tree_id: Tree.where(did: dids.uniq), qatt_envelope_sha256: envelope_sha256,
                                       created_at: ((@received_at || Time.current) - 1.day)..).order(:id).to_a
  end

  # Тривогу, що вже є, сервіс упізнає сам. Збій тут решти кадрів не спиняє — як і в розпакувальнику.
  # [FW.2 · ARCH.35] Місце CCM-кадру в порядку пристрою суд дістає й тут: обігнаний каже лише про минуле. Епоху ключа, якої
  # рядок не несе, знає вікно повтору.
  def judge_again(row)
    id_mask = TelemetryUnpackerService.ccm_enabled? ? TelemetryLog::FW_REPORT_CCM_ID_MASK : TelemetryLog::FW_REPORT_ID_MASK
    if row.frame_counter
      epoch = CcmReplayWindow.where(device_uid: row.tree.did, created_at: ..row.created_at).order(created_at: :desc).pick(:key_epoch)
      device_order = { frame: [ epoch, row.frame_counter ], overtaken: row.newer_frames.exists? }
    end
    AlertDispatchService.analyze_and_trigger!(row, fw_report_id_mask: id_mask, received_at: @received_at, **device_order)
  rescue StandardError => e
    Rails.logger.error "🛑 [Uplink] #{row.tree.did}: тривог рядка ##{row.id} повтор не судив (#{e.class}: #{e.message})."
    SilkenNet::SentryReport.capture(e, extra: { did: row.tree.did })
  end

  # [ARCH.59] Те, що вже лягло, на CCM відкине вікно повтору, а зведення сервіс візьме з бази. На ECB дедупу кадрів немає:
  # рядки подвоїлись би, і ланцюг Лоренца крокнув би по них удруге. Тож там розпаковуємо лише решту — Королева батча вже
  # не тримає, — а зведення доповнюємо самі: стрічка й позначка судять конверт, а не прохід.
  def unpack(batch, landed, gateway_id, **origin)
    return TelemetryUnpackerService.call(batch, gateway_id, **origin) if landed.empty? || TelemetryUnpackerService.replay_safe?

    rest = TelemetryUnpackerService.call(records_not_landed(batch, landed), gateway_id, **origin)
    rest.with(records: rest.records + landed.size, committed: rest.committed + landed.size,
              statuses: rest.statuses.merge(landed.map { |row| row.bio_status.to_sym }.tally) { |_status, now, before| now + before },
              panics: rest.panics + landed.count(&:panic))
  end

  # Записи лягають у порядку батча, тож у кожного дерева рядки вже мають перші — стільки, скільки їх лежить.
  # ⚠️ Стеля: відкинутий кадр (шум) рядка не має, тож сусід того самого дерева, що ліг за ним, ляже ще раз.
  def records_not_landed(batch, landed)
    left = landed.map { |row| row.tree.did }.tally
    TelemetryUnpackerService.records_of(batch).reject { |record|
      did = TelemetryUnpackerService.did_of(record)
      (left[did] = left.fetch(did, 0) - 1) >= 0
    }.join
  end

  # [ARCH.41] Момент прийому з job-аргументів → `Time`. `nil` (bench/HIL/спеки,
  # що кличуть воркер напряму) означає «прийом = зараз».
  #
  # `Time.zone.iso8601`, НЕ `Time.iso8601` — house-конвенція (скіл `backend` #31).
  # ⚠️ Стеля названа чесно: для рядків, які шлють наші enqueuer'и (`.utc.iso8601`,
  # тобто завжди із `Z`), обидві форми дають ОДНАКОВИЙ `epoch_day` — виміряно.
  # Розходяться вони рівно на мітці БЕЗ суфікса зони: там `Time.iso8601` читає
  # зону ПРОЦЕСУ й на машині західніше UTC зсуває добу на одиницю. Конвенція
  # тут страхує майбутнього викликача, а не сьогоднішній тракт.
  # 🔒 Деградація названа: невалідний рядок падає на «зараз», а не валить обробку.
  # Це свідомий обмін — аргумент є ОПТИМІЗАЦІЄЮ точності доби й (з ARCH.59 лік 2) штампа
  # живості шлюзу, і жоден пакет не має бути втрачений через криву мітку часу; ціна
  # деградації дорівнює тій поведінці, яка була до цього фіксу.
  def parse_received_at(iso)
    return nil if iso.blank?

    Time.zone.iso8601(iso.to_s)
  rescue ArgumentError, TypeError
    Rails.logger.warn "⚠️ [ARCH.41] Невалідний received_at #{iso.inspect} — деривація доби падає на «зараз»"
    nil
  end

  # [L1 QATT] Чи payload — підписаний конверт? Residue довжини — детерміністичний
  # дискримінатор (legacy ≡ 0 mod 16; підписаний ≡ QATT_RESIDUE).
  def qatt_envelope?(payload)
    payload.bytesize >= QATT_MIN_SIZE && (payload.bytesize % 16) == QATT_RESIDUE
  end

  # [L1 QATT] Верифікація Ed25519-підпису батча проти зареєстрованого при
  # provisioning pubkey шлюзу (HardwareKey.ed25519_public_key_hex — той самий
  # ключ, що в M2M-auth). Повертає :attested / :stale (підпис чинний, час старий) /
  # :unverified (обробити як L0) / :reject (drop). seq з header'а — observability;
  # ts судить лише живість (`stale_signed_time?`), основним anti-replay він НЕ є.
  def verify_qatt_envelope(payload, gateway, key_record)
    unless key_record.ed25519_public_key_hex.present?
      Rails.logger.warn "⚠️ [L1 QATT] #{gateway.uid}: підписаний батч, але pubkey не зареєстровано — обробка як L0."
      SilkenNet::Metrics::COAP_PACKETS_RECEIVED_TOTAL.increment(labels: { status: "attest_no_pubkey" })
      return :unverified
    end

    version = payload.getbyte(0)
    unless version == QATT_VERSION_2
      # Невідома версія конверта = невідома розкладка → чесний drop, гучна
      # метрика. Backend деплоїться ПЕРЕД firmware (Kamal vs OTA/bench).
      Rails.logger.error "🚨 [L1 QATT] #{gateway.uid}: невідома версія конверта 0x#{version.to_s(16)}."
      SilkenNet::Metrics::COAP_PACKETS_RECEIVED_TOTAL.increment(labels: { status: "attest_unknown_version" })
      return :reject
    end

    signature = QattEnvelopeSignature.signature(payload)
    message   = QattEnvelopeSignature.message(gateway.uid, payload)

    valid = Ed25519Crypto::SigningService.verify(
      key_record.ed25519_public_key_hex, signature.unpack1("H*"), message
    )

    unless valid
      # Невалідний підпис при зареєстрованому ключі = підробка, пошкодження або ключ, що
      # розійшовся з реєстром, — подія безпеки; лейбл читає `sn-alert-qatt-bad-signature`.
      Rails.logger.error "🚨 [L1 QATT] #{gateway.uid}: НЕВАЛІДНИЙ Ed25519-підпис батча (можлива підробка)."
      SilkenNet::Metrics::COAP_PACKETS_RECEIVED_TOTAL.increment(labels: { status: "attest_bad_signature" })
      return :reject
    end

    # Питання до бази — ДО claim: збій після нього робив повтор `:resumed`, і пульсу батча не ставив уже ніхто.
    already_unpacked = QattEnvelope.where(sha256: QattEnvelopeSignature.sha256(payload)).where.not(unpacked_at: nil).exists?
    claim = claim_qatt_nonce(signature, gateway)
    @resumed = claim == :resumed
    case claim
    when :replay
      return :reject
    when :resumed
      Rails.logger.info "🔁 [L1 QATT] #{gateway.uid}: crash-retry власного батча (#{qatt_owner_token}) — resume без спалення nonce."
    else # :acquired
      # [FW.66 (Б) · S8b] Nonce живе QATT_NONCE_TTL, а збережений конверт — назавжди: свіжий claim на
      # конверті, який ми вже РОЗПАКУВАЛИ, — повтор після вікна (з бандлів аудитора конверт можна
      # відтворити байт у байт). Свій crash-retry сюди не потрапляє — він `:resumed`. ⚠️ Записаний, але
      # нерозпакований конверт повтором НЕ вважається: так виглядає й ретрай після втрати Redis-nonce між
      # записом конверта і фіналізацією, а батч, який Королева вже звільнила з CIFO, втратити не можна —
      # канон обирає разову інфляцію, не безповоротну втрату (`03_05 §2.2`).
      if already_unpacked
        Rails.logger.warn "⚠️ [L1 QATT] #{gateway.uid}: REPLAY уже збереженого конверта заблоковано."
        SilkenNet::Metrics::COAP_PACKETS_RECEIVED_TOTAL.increment(labels: { status: "attest_replay" })
        return :reject
      end
    end

    _ver, unix_ts, flush_seq = payload.unpack("CNN")
    if stale_signed_time?(unix_ts)
      Rails.logger.warn "⚠️ [L1 QATT] #{gateway.uid}: підпис чинний, але підписаний час старий (ts=#{unix_ts}) — " \
                        "повтор після строку nonce або годинник Королеви; живості не доводить."
      return :stale
    end

    # Пульс — один на батч: на повторі тим самим jid він уже в черзі. Першим після claim, бо збій запису нижче
    # лишив би батч без нього — повтор прийде вже як `:resumed`.
    enqueue_envelope_health(gateway, payload) unless @resumed
    # Момент прийому й лише вперед, як у `Gateway#mark_seen!`: батч, дотиснутий після відмови бази, не показує черговому
    # свіжого підпису Королеви, якої давно не чути.
    Gateway.where(id: gateway.id).update_all([ "last_attested_at = GREATEST(last_attested_at, ?)", @received_at || Time.current ])
    Rails.logger.info "🛡️ [L1 QATT] #{gateway.uid}: батч атестовано (ts=#{unix_ts}, seq=#{flush_seq})."
    :attested
  rescue Ed25519Crypto::SigningService::SigningError => e
    # Малформлений ЗБЕРЕЖЕНИЙ pubkey (наша misprovisioning-помилка, не атака:
    # sig з дроту завжди рівно 64 байти) → не караємо телеметрію, L0 + те саме правило алерту.
    Rails.logger.error "🚨 [L1 QATT] #{gateway.uid}: битий збережений pubkey: #{e.message}"
    SilkenNet::Metrics::COAP_PACKETS_RECEIVED_TOTAL.increment(labels: { status: "attest_bad_stored_key" })
    :unverified
  end

  # 🔴 [ARCH.109] Чи підписаний час уже не свідчить про «зараз». Heartbeat не зберігається, тож перехоплений і повторений
  # після QATT_NONCE_TTL він проходить перевірку вдруге — і знову «оживляв» би мертву Королеву. Судимо проти моменту
  # ПРИЙОМУ. Час вона бере з кожної нашої poll-відповіді, тож чесна сюди не потрапляє.
  # ⛔ Разом зі штампом не йдуть ані `last_attested_at`, ані пульс: перший черговий читає як ознаку живого підпису, а
  # другий штампує живість сам (`GatewayTelemetryWorker`).
  # ⚠️ Стеля: ts = 0 («часу не знаю»: після ребуту чи доби без нас, 03_02 §5а) лишається доказом — інакше той перший
  # флаш мовчав би, — тож heartbeat із нулем, перехоплений тоді, після строку пройде. Так само пройде й той, який до нас не
  # пропустили: nonce він не витратив, і в межах строку його можна віддати будь-коли.
  def stale_signed_time?(unix_ts)
    unix_ts.positive? && Time.zone.at(unix_ts) < (@received_at || Time.current) - QATT_PROOF_MAX_AGE
  end

  # [L1 QATT] Anti-replay: SHA256(sig) як природний nonce (підпис детермінований
  # над унікальним повідомленням — HRNG IV свіжий щофлешу). Двофазний
  # інтент-маркер (патерн ARCH.45): claim ДО unpack тримає owner-token,
  # finalize ПІСЛЯ успішного unpack перезаписує на "done" — інакше краш
  # TelemetryUnpackerService + Sidekiq-retry спалював би nonce і губив
  # атестований батч назавжди (Королева кеш уже звільнила по ACK 2.04).
  #
  # Фаза 1 (claim): Redis SET NX (атомарно, патерн M2M/S6.1) → фолбек у Postgres
  # (`ReplayNonce`, атомарна unique-вставка — SEC.39) при Redis-аутеджі.
  # Ключ зайнятий → GET: наш token = crash-retry цього ж джоба (:resumed);
  # будь-що інше ("done" / чужий jid / легасі "1") = :replay.
  def claim_qatt_nonce(signature, gateway)
    digest = Digest::SHA256.hexdigest(signature)
    @qatt_nonce_digest = digest

    status =
      begin
        redis     = Kredis.redis(config: :shared)
        nonce_key = Kredis.namespaced_key("qatt_nonce:#{digest}")
        if redis.set(nonce_key, qatt_owner_token, nx: true, ex: QATT_NONCE_TTL.to_i)
          :acquired
        else
          redis.get(nonce_key) == qatt_owner_token ? :resumed : :replay
        end
      rescue Redis::BaseConnectionError, RedisClient::ConnectionError => e
        SilkenNet::Metrics::QATT_NONCE_FALLBACK_TOTAL.increment
        Rails.logger.warn "⚠️ [L1 QATT] Redis недоступний, nonce через Postgres: #{e.message}"
        claim_qatt_nonce_fallback(digest)
      end

    if status == :replay
      Rails.logger.warn "⚠️ [L1 QATT] #{gateway.uid}: REPLAY підписаного батча заблоковано."
      SilkenNet::Metrics::COAP_PACKETS_RECEIVED_TOTAL.increment(labels: { status: "attest_replay" })
    end

    status
  end

  # Дзеркало claim у degraded mode. ⚖️ [SEC.39, founder 2026-10-24] Субстрат — Postgres
  # (`ReplayNonce`), не Solid Cache: там `unless_exist:` не був SET NX Redis-шляху — два
  # конкурентні перші записи обидва вигравали, а збій бази кешу давав `:replay`, і справжній
  # батч губився. Тепер збій Postgres летить raise → Sidekiq-ретрай (Королева кеш звільнила по
  # ACK, тож губити батч не можна, а приймати без nonce — означало б пустити повтор).
  def claim_qatt_nonce_fallback(digest)
    return :acquired if ReplayNonce.claim!(scope: QATT_FALLBACK_SCOPE, digest:,
                                           owner: qatt_owner_token, ttl: QATT_NONCE_TTL)

    ReplayNonce.owner_of(scope: QATT_FALLBACK_SCOPE, digest:) == qatt_owner_token ? :resumed : :replay
  end

  # [L1 QATT] Фаза 2 (finalize): після успішного unpack і чужі replay, і
  # власний post-success retry ріжуться однаково. Безумовний SET безпечний:
  # NX у claim гарантує, що ключ тримає саме наш token. Rescue обов'язковий —
  # без нього Redis-аутедж ПІСЛЯ успішного unpack вертав би на повтор батч, з
  # якого вже все лягло: марно, а ECB-батч без збереженого конверта — ще й удруге.
  def finalize_qatt_nonce!
    nonce_key = Kredis.namespaced_key("qatt_nonce:#{@qatt_nonce_digest}")
    Kredis.redis(config: :shared).set(nonce_key, QATT_NONCE_DONE, ex: QATT_NONCE_TTL.to_i)
  rescue Redis::BaseConnectionError, RedisClient::ConnectionError => e
    Rails.logger.warn "⚠️ [L1 QATT] Redis недоступний на finalize, done-маркер у Postgres: #{e.message}"
    finalize_qatt_nonce_fallback!
  end

  # Фаза 2 фолбеку. ⛔ Raise тут заборонений тією ж підставою, що й rescue вище: батч уже
  # розпаковано. Тож збій Postgres лише логується — owner-токен доживає TTL, і чужий повтор
  # його однаково не перехопить.
  def finalize_qatt_nonce_fallback!
    ReplayNonce.finalize!(scope: QATT_FALLBACK_SCOPE, digest: @qatt_nonce_digest, owner: QATT_NONCE_DONE, ttl: QATT_NONCE_TTL)
  rescue ActiveRecord::ActiveRecordError => e
    Rails.logger.error "🚨 [L1 QATT] done-маркер фолбеку не записано (#{e.class}): #{e.message}"
  end

  # Owner-token: jid стабільний крізь Sidekiq-retry (retry re-push'ить той
  # самий job hash) → retry впізнає власний claim. Прямий виклик
  # (.new.perform — консоль, спеки) отримує випадковий токен: resume
  # неможливий, лише claim/reject (fail-closed).
  def qatt_owner_token
    @qatt_owner_token ||= jid.presence || SecureRandom.hex(8)
  end

  # [ARCH.54 Шар 1] Пульс Королеви з ПІДПИСАНОГО header'а (байти 9..16) →
  # GatewayTelemetryWorker. Викликається ЛИШЕ з :attested-гілки — health без
  # валідного Ed25519 не існує (masking-attack закритий конструкцією).
  # csq=0xFF («модем не відповів») → nil: не брешемо нулем у БД.
  def enqueue_envelope_health(gateway, payload)
    up_hi, up_mid, up_lo, cifo, drops, coap_fail, csq, flags =
      payload.byteslice(9, QATT_HEALTH_LEN).unpack("C8")

    GatewayTelemetryWorker.perform_async(gateway.uid, {
      "uptime_min"      => (up_hi << 16) | (up_mid << 8) | up_lo,
      "cifo_fill"       => cifo,
      "lora_rx_drops"   => drops,
      "coap_fail_count" => coap_fail,
      "cellular_signal_csq" => (csq == QATT_CSQ_NOT_READ ? nil : csq),
      "flags"           => flags
    }, (@received_at || Time.current).utc.iso8601)
  rescue RedisClient::ConnectionError => e
    # 🔴 [ARCH.75] Пульс ставиться ДО розпакування, тож його збій забирав би весь батч разом із сиреною, а ретраю OSS
    # записати нема куди — набір `retry` лежить у тому самому Redis. Втрачений пульс дешевший за батч: наступний
    # приїде за годину. ⛔ Ширше не ловити — решта збоїв тут наші й мусять летіти.
    Rails.logger.error "🛑 [L1 QATT] #{gateway.uid}: Redis відмовив, пульс не поставлено в чергу (#{e.class}: #{e.message}) — " \
                       "батч розпаковуємо далі."
    SilkenNet::SentryReport.capture(e, extra: { gateway_uid: gateway.uid })
  end

  def decrypt_aes(payload, key)
    # Формат пакета від Королеви: [IV:16][Зашифрований батч: N*16 байт]
    # де батч вирівняний до 16 байт нульовим padding на стороні прошивки.
    #
    # AES-256-CBC усуває ECB-вразливість: однакові блоки даних
    # (характерно для телеметрії) тепер дають різний шифротекст завдяки IV.
    return nil if payload.bytesize < AES_IV_SIZE * 2

    iv         = payload.byteslice(0, AES_IV_SIZE)
    ciphertext = payload.byteslice(AES_IV_SIZE..)

    # Шифротекст має бути вирівняний до розміру AES-блоку
    return nil unless (ciphertext.bytesize % AES_IV_SIZE).zero?

    cipher = OpenSSL::Cipher.new("aes-256-cbc")
    cipher.decrypt
    cipher.key     = key
    cipher.iv      = iv
    # Прошивка використовує нульовий padding (не PKCS7).
    # TelemetryUnpackerService сам ігнорує неповні 21-байтні чанки наприкінці буфера.
    cipher.padding = 0

    cipher.update(ciphertext) + cipher.final
  rescue OpenSSL::Cipher::CipherError
    nil
  rescue StandardError
    nil
  end

  def broadcast_to_matrix(gateway, summary)
    # Стрім скоуплений організацією ВЛАСНИКА шлюзу — інакше кожен глядач бачив би
    # активність і IP чужих Королев. Ціна в firehose — SELECT кластера й організації
    # на КОНВЕРТ (метод кличеться раз на `perform`, не на запис). Організацію
    # вантажимо цілком, а не беремо `organization_id` з FK, бо імʼя стріму несе ще й
    # `stream_epoch` [SEC.25 Ф3], а дім імен лишається чистою функцією: резолв епохи
    # в двох різних місцях дав би дві гілки, що читають її в різні моменти, тобто
    # розкол тракту рівно у вікні ротації.
    organization = gateway.cluster.organization
    return unless organization # осиротілий кластер: краще без live-стрічки, ніж у глобальний ефір

    # ⛔ [UI.16] Порожній конверт (empty-flush heartbeat) стрічку НЕ смикає: рядок
    # «0 записів» не є свідченням про ліс, а heartbeat Королеви має власний дім —
    # `enqueue_envelope_health` → `GatewayTelemetryLog` [ARCH.54]. Малювати його тут
    # означало б двічі відповісти на питання «чи жива Королева», з різних джерел.
    return if summary.records.zero?

    stream = TurboStreams::Name.org(:telemetry, organization)

    Turbo::StreamsChannel.broadcast_prepend_to(
      stream,
      target: Telemetry::LiveStream::FEED_TARGET,
      html: Telemetry::BatchSummary.new(
        gateway: gateway,
        summary: summary,
        timestamp: @received_at || Time.current
      ).call
    )

    Turbo::StreamsChannel.broadcast_remove_to(stream, target: Telemetry::LiveStream::PLACEHOLDER_TARGET)
  rescue StandardError => e
    # [UI.4] Прикраса екрана не сміє вбити конверт. 🔴 **Предмет цього `rescue`
    # ЗВУЗИВСЯ 2026-09-06 [UI.16], і різницю треба тримати, бо вона несуча.** Доти
    # виклик стояв у `perform` ПЕРЕД `TelemetryUnpackerService.call`, а зовнішній
    # `rescue StandardError` виняток не ковтає, а ПЕРЕКИДАЄ його (`raise e`) заради
    # Sidekiq-retry — тобто стабільно падаючий броадкаст робив батч таким, що
    # НІКОЛИ не розпакується (ретраї вичерпуються → dead set, черга №1). Тепер
    # трансляція стоїть ПІСЛЯ розпакування, тож той hazard знято СТРУКТУРНО, і
    # цей `rescue` більше не є останнім рубежем — він лише не дає збою кабелю
    # зіпсувати `COAP_PACKETS_RECEIVED_TOTAL{status="success"}` і nonce-фіналізацію.
    # ⛔ Не читай його зняття як безпечне: без нього виняток з кабелю знову поїде
    # в Sidekiq-retry й пере-обробить УЖЕ закомічений конверт.
    #
    # ⚠️ СТЕЛЯ, названа чесно й ЗВУЖЕНА проти того, що обіцяв пункт: втрачений кадр
    # стрічки не повторюється, і backfill'у зведень НЕ ІСНУЄ — зведення флашу не є
    # сутністю в БД. ⊕ [S8b, 2026-10-11] Ознаку батча тепер несуть рядки АТЕСТОВАНИХ
    # батчів (`qatt_envelope_sha256` → `qatt_envelopes`), але L0-батчі її не мають, а їх
    # реконструкція по `queen_uid` + секунді розриває частину батчів навпіл — тож backfill
    # або брехав би про кількість флашів, або показував би лише атестовані. ⛔ Не будувати
    # його: присуд UI.16 стоїть на цій звуженій підставі. Порожнеча натомість лікується не
    # відтворенням стрічки, а ЧЕСНИМ виміром у плейсхолдері (`Telemetry::LiveStream`
    # ← `last_record`), тож сторінка більше не показує вічний спінер над живим лісом.
    Rails.logger.warn "📡 [UI.4] broadcast_to_matrix #{gateway.uid}: #{e.class}: #{e.message}"
  end
end
