# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

# [SEC.21 L1] Device-event 0x57 — рідкісні security-події з вузла (canary-trip),
# що не є станом і не влазять у телеметрію. Королева ДЕКРИПТУЄ LoRa-кадр (щоб
# упізнати), витягує cleartext-поля і форвардить їх під ВЛАСНИМ Ed25519-підписом
# (рунг L1 драбини довіри — той самий EDSK/механізм, що QATT-батч). Rails
# верифікує gateway-origin проти Королевиного `HardwareKey.ed25519_public_key_hex`
# (той самий registry, що QATT + M2M-auth) — LoRa-ключа НЕ торкається (Rails
# per-Tree LoRa-ключа не має ні в ECB-, ні в CCM-ері by design).
#
# Trust L1-observational: подія НІКОЛИ не рухає money-path — лише ops-алерт
# (до зрізу W2 slash-виключення дзеркалили firmware_fault). Per-event device-підпис фізично
# неможливий (64B у 16B кадр, 05_02 trust-ladder) → L1 Queen-attest = правильний рівень
# назавжди. Wire-дім: firmware/common/device_event.h (§Шар 2), канон 03_05 §2.2а.
#
# Anti-replay: SHA256(Королевин sig), атомарна unique-вставка — кожен Королевин flush несе свіжий
# підпис (свіжий unix_ts+count), тож справжня повторна канарка НЕ глушиться (дедуп за
# Солдатовим seq глушив би: у кожного спрацювання він той самий 1..3); конверт без часу —
# виняток, `CLOCKLESS_NONCE_TTL`. Дедуп реальних подій = EwsAlert
# uniqueness [tree,type,status] (один активний canary/дерево).
#
# 🔴 [ARCH.105] Протокол ДВОФАЗНИЙ, і однофазним бути не може: claim ПЕРЕД
# роботою, `done` — ПІСЛЯ. Одна фаза означала б, що nonce згорає до диспетчу,
# і будь-який raise усередині нього (БД · enqueue в `after_commit`) віддає
# батч у Sidekiq-retry, де claim уже скаже «бачив» — тобто підписаний батч із
# tamper-кодом зникає мовчки на весь TTL. Розрізняє «мій краш» від ЧУЖОГО
# реплею owner-токен: Sidekiq зберігає той самий `jid` на ретраях, тож власна
# спроба резюмується, а стороння отримує `:replay`. Дім патерну —
# `UnpackTelemetryWorker#claim_qatt_nonce`; тут він лежить на Postgres (Redis цьому
# тракту не потрібен). ⚖️ [SEC.39, founder 2026-10-24] Субстрат — `ReplayNonce`
# (атомарна unique-вставка), не Solid Cache: там два конкурентні перші записи
# обидва вигравали, а збій бази кешу читався як `:replay`, і підписаний tamper-батч
# губився без ретраю. Тепер збій БД летить raise → Sidekiq-ретрай: не губить і не
# приймає, лише затримує.
class DeviceEventWorker
  include Sidekiq::Worker
  include UplinkRetryPolicy
  sidekiq_options queue: "uplink"

  DEVENV_VERSION    = 0x01
  DEVENV_HEADER_LEN = 6   # [ver:1][queen_unix_ts:4][count:1]
  DEVENV_RECORD_LEN = 7   # [did:4][code:1][soldier_seq:2]
  DEVENV_SIG_LEN    = 64
  DEVENV_DOMAIN_TAG = "SLKN-QEVT1".b.freeze
  EVT_CANARY_TRIP   = 0x02
  # 🔴 Підпис чинний, доки чинний ключ Королеви, тож і одноразовий ключ живе стільки ж — обрій служби вузла: коротший
  # приймав би один перехоплений конверт знову, щойно людина закриє тривогу. Подій одиниці, рядків від цього не росте.
  # ⛔ Підписаним часом не судимо: конверт їде до poll-а, і на першому флаші після ребуту Королеви він законно 0.
  NONCE_TTL         = 25.years
  # 🔴 Конверт без часу свіжого не несе нічого: seq у кожного спрацювання той самий 1..3, тож дві справжні канарки
  # одного дерева рівні байт у байт, і ключ на роки ховав би другу. Зайва тривога за повтором дешевша за втрачену
  # канарку, тому тут — доба з лишком; коротшим за вікно повторів черги ключ бути не може.
  CLOCKLESS_NONCE_TTL = 25.hours
  NONCE_SCOPE       = "device_event"
  NONCE_DONE        = "done"

  # Конверт, який не став подією; причина — в тексті.
  class Rejected < StandardError; end

  def perform(encoded_payload, gateway_uid)
    # Форму UID питаємо й тут — чому, каже `UnpackTelemetryWorker#perform`.
    uid = gateway_uid.to_s.strip.upcase
    gateway = Gateway.find_by(uid: uid) if uid.match?(CoapServerPdu::GATEWAY_UID)
    unless gateway
      # UID поза реєстром кладе будь-хто, тож мітка — без правила. Рядка тут немає свідомо: подія їде слідом за батчем
      # того самого флашу, і Королеву, якої бракує в реєстрі, вже назвав він.
      SilkenNet::Metrics::COAP_PACKETS_RECEIVED_TOTAL.increment(labels: { status: "unknown_device" })
      return
    end

    # Нестрогий декод: бите не кидає ArgumentError, а падає на довжині чи підписі. Ловити той довкола всього `perform` не
    # можна — він проковтнув би й нашу помилку в диспетчі, вже по взятому ключу.
    payload = Base64.decode64(encoded_payload)
    raise Rejected, "конверт закороткий" if payload.bytesize < DEVENV_HEADER_LEN + DEVENV_SIG_LEN
    raise Rejected, "невідома версія конверта 0x#{payload.getbyte(0).to_s(16)}" unless payload.getbyte(0) == DEVENV_VERSION

    key_record = HardwareKey.find_by(device_uid: gateway.uid)
    raise Rejected, "ключ підпису Королеви не зареєстровано" if key_record&.ed25519_public_key_hex.blank?

    sig  = payload.byteslice(-DEVENV_SIG_LEN, DEVENV_SIG_LEN)
    body = payload.byteslice(0, payload.bytesize - DEVENV_SIG_LEN)
    raise Rejected, "підпис не збігся із зареєстрованим ключем" unless verify_signature(gateway, key_record, sig, body)
    # Лічба з підписаного body довірена за походженням, але не за величиною: за буфер вона не виведе.
    raise Rejected, "заявлено більше записів, ніж є" if body.bytesize < DEVENV_HEADER_LEN + body.getbyte(5) * DEVENV_RECORD_LEN

    case claim_nonce(sig, body.unpack1("@1N"))
    when :replay
      Rails.logger.warn "⚠️ [SEC.21] #{gateway.uid}: повтор підписаного device-event заблоковано."
      SilkenNet::Metrics::COAP_PACKETS_RECEIVED_TOTAL.increment(labels: { status: "attest_replay" })
      return
    when :resumed
      Rails.logger.info "🔁 [SEC.21] crash-retry власного device-event батча (#{nonce_owner_token}) — resume без спалення nonce."
    end

    dispatch_records(body, gateway)
    finalize_nonce!
  rescue Rejected, Ed25519Crypto::SigningService::SigningError => e
    # 🔴 Королева стерла подію вже за 2.04, тож вдруге вона не прийде, а канарка могла кричати справді — наприклад, коли
    # Королеву перепрошито, а реєстр ще зі старим ключем (`SigningError` — пошкоджено сам зареєстрований). Тому конверт
    # лишається в лозі цілим: по ремонті ключа його ставлять у чергу тими самими аргументами. Обрізано лише від сміття —
    # конверт із повним кільцем Королеви вміщається.
    Rails.logger.warn "🛑 [SEC.21] device-event від #{gateway_uid.inspect} відкинуто: #{e.message}. " \
                      "Конверт: #{encoded_payload.to_s.first(200)}"
    SilkenNet::Metrics::COAP_PACKETS_RECEIVED_TOTAL.increment(labels: { status: "device_event_rejected" })
  end

  private

  # L1 gateway-origin: підпис над "SLKN-QEVT1"‖uid_len‖uid‖body (дзеркало
  # прошивки device_event.h §Шар 2). verify контрольовано повертає false на
  # невалідний підпис (ловить Ed25519::VerifyError усередині) — не raise.
  def verify_signature(gateway, key_record, sig, body)
    uid = gateway.uid.to_s
    message = DEVENV_DOMAIN_TAG + [ uid.bytesize ].pack("C") + uid.b + body
    Ed25519Crypto::SigningService.verify(
      key_record.ed25519_public_key_hex, sig.unpack1("H*"), message
    )
  end

  # Фаза 1 — claim. `:acquired` = ми перші · `:resumed` = наш власний ретрай
  # (той самий `jid`) · `:replay` = хтось інший уже обробив або обробляє.
  def claim_nonce(signature, queen_unix_ts)
    @nonce_digest = Digest::SHA256.hexdigest(signature)
    @nonce_ttl = queen_unix_ts.zero? ? CLOCKLESS_NONCE_TTL : NONCE_TTL
    return :acquired if ReplayNonce.claim!(scope: NONCE_SCOPE, digest: @nonce_digest,
                                           owner: nonce_owner_token, ttl: @nonce_ttl)

    ReplayNonce.owner_of(scope: NONCE_SCOPE, digest: @nonce_digest) == nonce_owner_token ? :resumed : :replay
  end

  # Фаза 2 — робота завершена, токен замінюється термінальним маркером: відтепер
  # навіть наш власний `jid` не зможе резюмувати цей батч.
  def finalize_nonce!
    ReplayNonce.finalize!(scope: NONCE_SCOPE, digest: @nonce_digest, owner: NONCE_DONE, ttl: @nonce_ttl)
  end

  # `jid` переживає ретраї того самого джоба — саме це й робить «мій краш»
  # відрізнимим. Фолбек потрібен для прямого `perform` поза Sidekiq (специ,
  # консоль), де `jid` порожній.
  def nonce_owner_token
    @nonce_owner_token ||= jid.presence || SecureRandom.hex(8)
  end

  def dispatch_records(body, gateway)
    records = body.byteslice(DEVENV_HEADER_LEN, body.getbyte(5) * DEVENV_RECORD_LEN)
    records.each_char.each_slice(DEVENV_RECORD_LEN) do |rec|
      r = rec.join
      dispatch_one(r[0, 4].unpack1("N"), r.getbyte(4), r[5, 2].unpack1("n"), gateway)
    end
  end

  # ⛔ [SILENCE-1 / ARCH.109, названо 2026-09-04] ТУТ НЕ КЛИЧУТЬ `tree.mark_seen!`, і це
  # ПРИСУД, а не пропуск — відсутність виглядає дірою рівно тому, що дерево вже
  # резолвлене за DID, тож дописати рядок здається безкоштовним.
  # Підстава — та сама вісь, що зняла людську руку з цього каналу: писати живість має
  # право лише той, хто почув САМЕ ЦЕЙ вузол. Кадр `0x57` цього не доводить: шар 1
  # (Soldier→Queen) — 16B ECB на КЛАСТЕРНОМУ ключі, шар 2 — Ed25519 самої Королеви
  # (`firmware/common/device_event.h`, L1 драбини довіри). Тобто подія свідчить, що
  # ШЛЮЗ щось почув, а не що заговорило це дерево — на відміну від телеметрії, яка
  # автентифікована per-device (session KEYL). Guard нижче цю межу лише звужує до
  # кластера Королеви; per-tree він її не піднімає.
  # 🔴 Ціна помилки одностороння: `mark_seen!` ховає дерево від `Tree.silent`, робить
  # `fresh_signal?` істинним і гасить dead-man switch — тобто рядок тут відтворив би
  # [ARCH.109] машинною рукою замість людської. Дім — `06_08 §1.3`.
  def dispatch_one(did, code, seq, gateway)
    hex_did = format("SNET-%08X", did)
    tree = Tree.find_by(did: hex_did)
    unless tree
      Rails.logger.warn "🛡️ [SEC.21] device-event від невідомого DID #{hex_did} (gw #{gateway.uid})"
      return
    end

    # [SEC.21] Дерево мусить бути в ЕФІРІ саме цієї Королеви (її кластер).
    # L1-підпис доводить gateway-origin, але НЕ per-tree (оператор контролює
    # Королеву — 05_02 ladder): без цього guard'а Королева A підняла б
    # subscriber-facing critical-алерт на дереві ЧУЖОГО кластера (ops-spoof + FUD).
    # `.present?` теж відсіює cluster-less дерева — інакше `cluster: nil`-алерт
    # завалив би `AlertNotificationWorker` (cluster.organization на nil).
    unless tree.cluster_id.present? && tree.cluster_id == gateway.cluster_id
      Rails.logger.warn "🛡️ [SEC.21] device-event DID #{hex_did} поза кластером Королеви #{gateway.uid} — дроп (ops-spoof guard)"
      return
    end

    case code
    when EVT_CANARY_TRIP
      EwsAlert.create!(
        cluster: tree.cluster, tree: tree, severity: :critical,
        alert_type: :firmware_canary_trip, status: :active,
        message_key: "canary_trip",
        message_params: { did: hex_did, seq: seq }
      )
    else
      # Невідомий/зарезервований код (0x01 baseline-revert їде state-report'ом)
      Rails.logger.warn "🛡️ [SEC.21] device-event code=#{code} від #{hex_did} — без обробника (реєстр device_event.h)"
    end
  rescue ActiveRecord::RecordInvalid
    # uniqueness [tree_id, alert_type, status] — активний алерт уже висить
    nil
  end
end
