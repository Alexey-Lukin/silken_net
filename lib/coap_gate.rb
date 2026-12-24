# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "base64"

# [FW.56] CoAP-датаграма → вердикт + side-effect'и, ВИНЕСЕНІ з демона
# lib/daemons/coap_listener у тестований модуль. Money-path-інваріант
# «enqueue ПЕРЕД ACK 2.04» (Королева чистить CIFO [FW.51] лише коли батч
# справді у черзі) тепер СТРУКТУРНИЙ: enqueue живе тут, перед `return reply`,
# а демон робить `socket.send(reply)` уже ПІСЛЯ повернення — ACK фізично не
# може випередити `perform_async`. Раніше інваріант тримався лише порядком
# рядків у лупі + `raise` у rescue (демон редаговано PERF.1 без guard-тесту).
module CoapGate
  MAX_PACKET_SIZE = 2048

  # [FW.60] Дедуп ДУБЛЬОВАНОЇ датаграми poll'а: той самий запит фізично приходить
  # двічі (мережеве дублювання UDP), і без кешу деривація відпрацювала б удруге.
  # Стану друга деривація не палить: CMD безпечний ([FW.63]: недоставлений `:sent`
  # лишається головою черги й перевидається тим самим токеном, повтор гасить
  # `Cmd_Dedup_Check` Королеви), `0x9E`, OTA-hint і час — ідемпотентні; тож кеш
  # береже лише повторну деривацію і розводить метрикою дубль ⊥ колізію MID нижче
  # (переміряно на знятті `0x9A`, останньої гілки, що палила запис, — FW.66).
  # Один слот на uid достатній — Queen шле строго послідовно; демон однопроцесний
  # і однопотоковий → без mutex.
  #
  # 🔴 [FW.63] ЧОГО цей кеш НЕ закриває: втрату самої 2.05. Poll-тракт Королеви
  # ретрансміту НЕ має — `Queen_Poll_Downlink` робить `coap_mid++` на кожну
  # спробу і виходить при порожній відповіді, а `Sim7070_Udp_Fetch` — одна
  # розмова без внутрішніх ретраїв; same-MID retry живе лише в uplink-**PUT**
  # (`COAP_MAX_RETRIES` навколо незмінного `coap_mid`). Загублену 2.05 з CMD
  # рятує не кеш, а ехо-курсор: наказ лишається `:sent` у `.pending` і
  # перевидається наступним poll'ом, доки Королева не відлунить `cmd=<token>`
  # (`Downlink::PendingQueueService#observe_delivered_command!`).
  #
  # 🔴 [FW.63] Тому same-MID сюди приходить ЛИШЕ двома шляхами, і вони мають
  # ПРОТИЛЕЖНУ ціну — тож і мітки метрики в них різні (`poll_duplicate` ⊥
  # `poll_mid_collision`):
  #   · **дубльована датаграма** — той САМИЙ запит удвічі (мережеве дублювання
  #     UDP). Безневинний: віддати кеш і є правильна відповідь;
  #   · **пост-ребутна колізія MID** — `coap_mid` живе в RAM і на ребуті стартує
  #     заново (з FW.60 — з HRNG, тож збіг випадковий, а не правило), а слот кешу TTL не має. Тоді той самий номер несе ІНШЕ питання,
  #     і віддати кеш означає відповісти на чуже: поточний pending мовчки не
  #     доїде, а Королева візьме прострочений конверт.
  # Розрізняє їх ВІДБИТОК запиту (маршрут + query), тож кеш тримає три поля.
  # ⚠️ Оголошена стеля: колізія з ІДЕНТИЧНИМ відбитком (ребут, той самий
  # порожній poll) лишається невідрізнимою від дубля — і це свідомо, бо
  # питання те саме, а відповідь виправляється наступним poll'ом (MID росте).
  # Повний лік = TTL на слот; свідомо не будується (машинне рішення, `03_02 §6`), ціну не міряно.
  REPLY_CACHE = {} # uid => [message_id, request_fingerprint, reply_bytes]

  # [INF.17] Відмова, яку зловив rescue демона, — у Sentry: іншого каналу, що сам прийде до людини, в анкер-демона
  # немає (`06_03 §2.9`: його метрик ніхто не скрейпить, stdout лежить на хості). Доти кожен poll міг падати після
  # ротації пароля бази, а телеметрія йшла (їй досить Redis), і всі проби були зелені.
  # 🔴 `capture_message`, НЕ `capture_exception`: недоступна база несе причиною `PG::ConnectionBad`, Redis —
  # `CannotConnectError`, обидва в `excluded_exceptions`, і SDK, що дивиться на весь ланцюг причин, відкинув би
  # саме ті збої, заради яких канал існує. ⛔ Тексту помилки не слати: він буває URL-ом із паролем.
  # Раз на клас за вікно — poll і батч приходять від КОЖНОЇ Королеви, а мертва база бʼє по всіх одразу.
  FAILURE_REPORT_INTERVAL = 15.minutes
  FAILURE_REPORTED_AT = {} # клас помилки => Time; демон однопотоковий, mutex не потрібен

  def self.report_failure(error)
    name = error.class.name
    now = Time.current
    return if FAILURE_REPORTED_AT[name] && FAILURE_REPORTED_AT[name] > now - FAILURE_REPORT_INTERVAL

    FAILURE_REPORTED_AT[name] = now
    Sentry.capture_message("coap: #{name}", level: :error, fingerprint: [ "coap", name ], extra: { at: error.backtrace&.first })
  end

  # Обробляє одну датаграму. Повертає CoAP-reply (String) для відправки, або
  # nil = мовчазний дроп (oversized/truncate — FW.51 Королева тримає кеш і
  # ретраїть). Кидає далі, якщо enqueue впав (Redis) — демон-rescue логне,
  # `reply` не повернеться → `socket.send` НЕ станеться → Королева повторить.
  def self.handle_datagram(data:, gateway_ip:, timestamp: Time.current)
    # Ядро мовчки тне UDP понад буфер: обрізаний батч лишається валідним CoAP
    # і у воркері впав би на MIC як «fraud» (P0-алерт полює на атаку, якої нема).
    # bytesize == буфер — прагматичний proxy трункейта; дроп без відповіді →
    # Королева тримає кеш і ретраїть (FW.51-семантика).
    if data.bytesize >= MAX_PACKET_SIZE
      SilkenNet::Metrics::COAP_PACKETS_RECEIVED_TOTAL.increment(labels: { status: "oversized" })
      puts "⚠️  [#{timestamp.strftime('%T')}] Датаграма ≥#{MAX_PACKET_SIZE}б від #{gateway_ip} — обрізана ядром, дроп"
      return nil
    end

    result = CoapServerPdu.handle_telemetry_datagram(data)

    # Лічильники межі: enqueued (тут) ↔ success (у воркері) — дельта між ними =
    # втрати Redis→обробка; malformed/unknown_route видимі ЛИШЕ звідси.
    case result.status
    when :telemetry_batch
      encoded_payload = Base64.strict_encode64(result.payload)
      begin
        # [FW.51] enqueue ПЕРЕД ACK: reply повертається лише ПІСЛЯ успішного
        # perform_async, тож Королева не почує 2.04 (і не почистить CIFO),
        # якщо батч не став у чергу.
        # [ARCH.41] Мітка прийому ставиться ТУТ — у демоні, що першим побачив
        # датаграму. Вона їде job-аргументом, тож переживає Sidekiq-ретрай і
        # лишається тією самою добою для cold-start деривації Лоренца.
        UnpackTelemetryWorker.perform_async(encoded_payload, gateway_ip, result.gateway_uid,
                                            Time.now.utc.iso8601)
      rescue StandardError
        # [PERF.1] Redis-enqueue-fail був невидимий: generic-rescue демона
        # ковтав без метрики → тихий drop пакетів під навантаженням.
        SilkenNet::Metrics::COAP_PACKETS_RECEIVED_TOTAL.increment(labels: { status: "enqueue_error" })
        raise
      end
      SilkenNet::Metrics::COAP_PACKETS_RECEIVED_TOTAL.increment(labels: { status: "enqueued" })
      puts "📥 [#{timestamp.strftime('%T')}] Пакет від #{result.gateway_uid || gateway_ip} прийнято (#{result.payload.bytesize}б)"
    when :device_event
      # [SEC.21] той самий транспорт-шлях, що телеметрія: enqueue → ACK
      encoded = Base64.strict_encode64(result.payload)
      DeviceEventWorker.perform_async(encoded, result.gateway_uid)
      SilkenNet::Metrics::COAP_PACKETS_RECEIVED_TOTAL.increment(labels: { status: "device_event" })
    when :downlink_poll, :ota_chunk_fetch
      # [FW.60] Queen-ініційований downlink (poll-після-флашу). Derivation
      # синхронна в демоні (кілька DB-читань на poll) — свідома стеля
      # single-loop'а: на TRL-3 одна Королева, ~1 poll/flush; масштаб-відповідь
      # (окремий потік/процес) — коли Королев стане багато, не зараз.
      return handle_queen_pull(result, timestamp)
    when :unknown_route
      SilkenNet::Metrics::COAP_PACKETS_RECEIVED_TOTAL.increment(labels: { status: "unknown_route" })
      puts "⚠️  [#{timestamp.strftime('%T')}] Відхилено (4.04): невідомий маршрут від #{gateway_ip}"
    when :malformed
      SilkenNet::Metrics::COAP_PACKETS_RECEIVED_TOTAL.increment(labels: { status: "malformed" })
      puts "⚠️  [#{timestamp.strftime('%T')}] Нечитабельний датаграм від #{gateway_ip} (#{data.bytesize}б) — RST"
    end

    result.reply
  end

  # [FW.60] Спільна обробка обох Queen-pull маршрутів (poll + ota chunk-server).
  def self.handle_queen_pull(result, timestamp)
    request = result.request
    # Контракт = CON (Королевин білдер завжди CON; NON не ретраїться нею,
    # тож мовчазний дроп чесніший за неретрансльовану відповідь).
    return nil unless request.type == CoapServerPdu::TYPE_CON

    # [FW.63] Відбиток запиту = маршрут + query: він і розводить дубль від
    # пост-ребутної колізії MID (розкладка — біля REPLY_CACHE вище).
    fingerprint = [ result.status, result.query ]
    cached_mid, cached_fingerprint, cached_reply = REPLY_CACHE[result.gateway_uid]
    if cached_mid == request.message_id
      if cached_fingerprint == fingerprint
        SilkenNet::Metrics::COAP_PACKETS_RECEIVED_TOTAL.increment(labels: { status: "poll_duplicate" })
        return cached_reply
      end
      # Той самий номер, інше питання → кеш віддавати НЕ можна: він відповів би
      # на чуже й тихо проковтнув поточний pending. Падаємо у свіжу деривацію.
      SilkenNet::Metrics::COAP_PACKETS_RECEIVED_TOTAL.increment(labels: { status: "poll_mid_collision" })
    end

    gateway = Gateway.find_by(uid: result.gateway_uid)
    unless gateway
      SilkenNet::Metrics::COAP_PACKETS_RECEIVED_TOTAL.increment(labels: { status: "poll_unknown_uid" })
      # `inspect` — uid тут із дроту, не з бази: сирим він міг би підробити рядок логу.
      puts "⛔ [#{timestamp.strftime('%T')}] Відхилено (4.04): poll від незареєстрованого #{result.gateway_uid.inspect}"
      return CoapServerPdu.build_ack(request, code: CoapServerPdu::CODE_NOT_FOUND)
    end

    # [SEC.38] Автентичність запиту — ДО будь-якої зміни стану (dispatch!, fw=-підтвердження,
    # OTA-hint): без чинного MAC 4.01, і чужий відправник не зрушить ні черги, ні кампанії.
    # Відмову НЕ кешуємо — справжній запит із тим самим MID мусить пройти.
    unless Downlink::PullMac.authentic?(gateway: gateway, result: result)
      SilkenNet::Metrics::COAP_PACKETS_RECEIVED_TOTAL.increment(labels: { status: "pull_bad_mac" })
      puts "⛔ [#{timestamp.strftime('%T')}] Відхилено (4.01): у запиті від #{gateway.uid} немає чинного MAC"
      return CoapServerPdu.build_ack(request, code: CoapServerPdu::CODE_UNAUTHORIZED)
    end

    # [ARCH.75 · ARCH.109] «Прийшла по накази» (`Gateway#polling?`): свіп не гасить їй черги, і протокол замовляє сирену,
    # навіть коли підпис її батчів не сходиться й живості вона не доводить. Лише poll — ota-фетч черги не забирає.
    gateway.update_column(:last_poll_at, timestamp) if result.status == :downlink_poll

    envelope =
      if result.status == :downlink_poll
        Downlink::PendingQueueService.poll_reply(gateway: gateway, query: result.query)
      else
        Downlink::PendingQueueService.ota_chunk_reply(gateway: gateway, query: result.query)
      end

    reply =
      if envelope
        # [FW.60 ⚖️ 2026-10-09] Конверт — з тегом відповіді, прив'язаним до `m=` цього
        # запиту: Королева звіряє його до розшифрування. 4.xx тегу не несе.
        CoapServerPdu.build_content(request, payload: Downlink::PullMac.seal_reply(gateway: gateway, result: result,
                                                                                envelope: envelope))
      else
        # Нема ключа / чужа-завершена OTA-версія / ch поза межами → 4.04:
        # Королева бачить не-2.05 і не почне decrypt (poll) або перечитає
        # hint наступним poll'ом (ota).
        CoapServerPdu.build_ack(request, code: CoapServerPdu::CODE_NOT_FOUND)
      end

    REPLY_CACHE[result.gateway_uid] = [ request.message_id, fingerprint, reply ]
    SilkenNet::Metrics::COAP_PACKETS_RECEIVED_TOTAL.increment(
      labels: { status: result.status == :downlink_poll ? "downlink_poll" : "ota_chunk" }
    )
    puts "📤 [#{timestamp.strftime('%T')}] #{result.status == :downlink_poll ? 'Poll' : 'OTA-чанк'} " \
         "#{result.gateway_uid}: відповідь #{reply.bytesize}б"
    reply
  end
  private_class_method :handle_queen_pull
end
