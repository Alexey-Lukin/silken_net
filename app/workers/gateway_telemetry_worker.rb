# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

class GatewayTelemetryWorker
  include Sidekiq::Job
  include UplinkRetryPolicy
  # Телеметрія шлюзів — це вхідний потік даних, аналогічний UnpackTelemetryWorker.
  # Черга uplink гарантує, що діагностика Королев (пульс, сигнал, сліди відмов)
  # не затримується за рутинними задачами в default.
  # TTL у черзі тут немає (⚖️ 2026-12-17, ARCH.59 — Sidekiq Pro не купуємо), і дроп не
  # був би ліком: до ліку 2 затримана джоба штампувала `last_seen_at` часом виконання, але
  # перший такий штамп ставив `UnpackTelemetryWorker` ще до того, як пульс ставав у чергу, а
  # дроп губив би рядок `gateway_telemetry_logs`. Лік — штамп моментом ПРИЙОМУ
  # (`received_at_iso` третім аргументом) і вікно живості з латентністю `uplink`
  # (`Gateway.liveness_window_now_s`, ARCH.59 лік 2); присуд 2026-08-21 «опція лишається» і
  # його спростування — `04_02 §11` DOC-R.10.
  sidekiq_options queue: "uplink"

  # [SLASH-1 2026-09-04] One-Home мапи ключ→тип. Дім саме тут, а не в моделі:
  # `message_key` є словником ЦЬОГО воркера (гілки `health_message_key`), тож
  # модель про них не знає й знати не мусить. Ключі поза мапою лишаються
  # `system_fault` СВІДОМО — розкол кошика йде за атрибуцією й поштучно
  # (05_05 §6), а не гуртом.
  ALERT_TYPE_BY_MESSAGE_KEY = {
    "gateway_uplink_degraded" => :comms_fault,
    "gateway_weak_signal"     => :comms_fault,
    "gateway_overheat"        => :hardware_fault,
    "gateway_freezing"        => :hardware_fault,
    # [FW.59] Пес чи HardFault поклали Королеву — завис або впав НАШ код.
    # Атрибуція та сама, що в Солдатського `vm_error`: vendor-attributable,
    # ops-тріаж (re-flash / OTA), не збій звʼязку (радіо живе). ⛔ Свідомо НЕ
    # `hardware_fault` і НЕ дефолтний `system_fault`: обидва приписали б НАШ
    # програмний баг залізу.
    "gateway_reset_fault"     => :firmware_fault,
    "gateway_hardware_fault"  => :hardware_fault
  }.freeze

  # CSQ 0-31 — нормальний діапазон (3GPP 27.007); 99 — невизначений/відсутній сигнал
  VALID_CSQ_VALUES = (0..31).freeze

  # [ARCH.54 Шар 1] Джерело stats — ПІДПИСАНИЙ health-блок QATT-v2 конверта
  # (UnpackTelemetryWorker#enqueue_envelope_health; wire-дім розкладки —
  # firmware/common/queen_attest.h). Стара милиця DID=0-псевдодерева ВБИТА:
  # вона їла CIFO-слот, ламала CCM-stride, а поля читались Солдатськими
  # окулярами (uptime персистився як voltage, cache_count — як CSQ, і
  # health мовчки дропався валідацією саме під навантаженням).
  #
  # voltage_mv / temperature_c СВІДОМО відсутні у v2-пульсі: напруга — без
  # ADC-тракту, температура — без датчика (DS18B20 по 1-Wire, HW.16) — не брешемо (колонки лишаються в БД nullable до заліза).
  def perform(queen_uid, stats = {}, received_at_iso = nil)
    # Sentry context: tag with queen UID for error correlation
    Sentry.set_tags(queen_uid: queen_uid || "unknown")

    # Підготовлюємо хеш один раз на початку, уникаючи зайвих алокацій в транзакції
    stats = stats.with_indifferent_access

    # 1. Знаходимо Королеву
    gateway = Gateway.find_by!(uid: queen_uid.to_s.strip.upcase)

    # [KENOSIS TITAN]: Перевірка якості даних на рівні обробника.
    # Замінює AR-валідації, які ігноруються при insert_all.
    unless valid_gateway_stats?(stats)
      Rails.logger.warn "⚠️ [Gateway] Пакет від #{gateway.uid} відхилено: невалідні дані пульсу."
      return
    end

    received_at = parse_received_at(received_at_iso) || Time.current

    # 2. ТРАНЗАКЦІЙНІСТЬ (The Integrity Loop)
    # [P0 FIX]: Sidekiq job НЕ повинен ставитись в чергу всередині транзакції.
    # EwsAlert.after_create_commit :dispatch_notifications! — enqueue після commit.
    ActiveRecord::Base.transaction do
      # Рядок датується моментом ПРИЙОМУ, і попередній пульс шукаємо за ним же: ретрай не прочитає
      # «попереднім» самого себе, а пульс, оброблений не за порядком, не здасться ребутом.
      previous = gateway.gateway_telemetry_logs.where(created_at: ...received_at).recent.first
      log = gateway.gateway_telemetry_logs.create!(
        gateway_id: gateway.id,
        created_at: received_at,
        uptime_min: stats[:uptime_min],
        cifo_fill: stats[:cifo_fill],
        lora_rx_drops: stats[:lora_rx_drops],
        coap_fail_count: stats[:coap_fail_count],
        cellular_signal_csq: stats[:cellular_signal_csq],
        health_flags: stats[:flags]
      )

      # Пульс стає в чергу раніше, ніж батч доходить до власного `heard!`, тож першим голосом буває саме він: голий
      # штамп зсунув би «останній голос» кластера, і кінця закритій мовчанці вже не дописав би ніхто.
      # Напруги пульс v2 не несе (нема ADC) — latest_voltage_mv лишається nil до залізного тракту.
      # 🔴 Стоїть ДО аналізу ще й тому, що переписаний рядок шлюзу тримає другий пульс тієї самої Королеви, доки цей не
      # закомітить: інакше обидва спитали б «чи вже сказано?» й сказали б двічі (`spec/integration/alert_told_once_spec.rb`).
      gateway.heard!(new_ip: stats[:ip_address], at: received_at)

      # [FW.68] Ребут стер із RAM Королеви контракт, який її дерева ще збирають.
      Downlink::PendingQueueService.recall_delivered_firmware!(gateway) if log.booted_since?(previous)

      # 3. АНАЛІЗ (The Diagnostic Lens)
      check_system_health(gateway, log, previous)
    end

    Rails.logger.info "👑 [Gateway] #{gateway.uid} Pulse: up=#{stats[:uptime_min]}min, " \
                      "cifo=#{stats[:cifo_fill]}, sig=#{stats[:cellular_signal_csq] || '—'}/31"
  rescue ActiveRecord::RecordNotFound
    Rails.logger.error "🛑 [Gateway] Спроба оновити фантомний шлюз: #{queen_uid}"
  rescue StandardError => e
    Rails.logger.error "🛑 [Gateway Error] Збій у матриці #{gateway&.uid}: #{e.message}"
    raise e
  end

  private

  def check_system_health(gateway, log, previous)
    close_recovered(gateway, log)

    # Формуємо вердикт для патрульного
    message_key, message_params = health_message_key(gateway, log, previous)
    return if message_key.nil?

    # Анти-спам: стояча тривога вже кличе патрульного, тож кожен наступний пульс (~щогодини)
    # дубля не плодить — модельна uniqueness тут мовчить, бо `tree_id` nil.
    # 🔴 Ключ — кластер + ПРИЧИНА + `uid`, форма `GatewayStalenessSweepWorker` [ARCH.54]. Доти питали
    # лише тип і кластер: стоячий слабкий сигнал Королеви А ковтав HardFault чи провали флашу
    # Королеви Б — і власні, бо канальні причини ділять один тип, — без рядка й без листа.
    # [SLASH-1 2026-09-04] Тип ВИВОДИТЬСЯ з ключа, а не хардкодиться: клас
    # атрибуції (ХТО ПОРОДИВ подію) несе `alert_type`, а не `message_key` —
    # канальні ключі (лічильник провалених flush-розмов до НАШОГО CoAP —
    # не розрізняє, чий бік упав) мусять їхати власним типом. Класифікація типу —
    # `EwsAlert` enum.
    # Решта причин — стани, тож по закритті людиною вони ще й чекають добу; ребут — подія, і другий укус пса за ту добу
    # зник би мовчки.
    told = message_key == "gateway_reset_fault" ? alerts_about(gateway, message_key).unresolved : told_about(gateway, message_key, log)
    return if told.exists?

    EwsAlert.create!(
      cluster_id: gateway.cluster_id,
      severity: :critical,
      alert_type: ALERT_TYPE_BY_MESSAGE_KEY.fetch(message_key, :system_fault),
      message_key: message_key, message_params: message_params
    )

    # Notification відбувається через EwsAlert.after_create_commit :dispatch_notifications!
  end

  # Машинне закриття — біля писача: стан спростовує той самий вимір, що підняв тривогу. Без цього закритий інцидент
  # стояв би критичним до рук людини й ковтав би наступний. `resolve!` без `user:` — gap-E.
  def close_recovered(gateway, log)
    return unless log.newest?

    if log.uplink_recovered?
      close_standing(gateway, log, "gateway_uplink_degraded", "gateway_uplink_recovered", fail_count: log.failed_flushes_last_day)
    end
    close_standing(gateway, log, "gateway_weak_signal", "gateway_signal_recovered", csq: log.cellular_signal_csq) if log.signal_recovered?
  end

  def close_standing(gateway, log, message_key, resolution_key, **measured)
    alerts_about(gateway, message_key).unresolved.find_each do |alert|
      alert.resolve!(key: resolution_key, params: { uid: gateway.uid, seen_at: log.created_at.utc.iso8601, **measured })
    end
  end

  # Про провали цієї доби вже сказано: «Королеви не чути» (довгий обрив і Є цими провалами) або сама тривога про
  # канал. Закрите машиною тут не рахується: ті провали з доби вже вийшли, ці — нові.
  def failures_already_told?(gateway, log)
    silent = EwsAlert.comms_silence_of(gateway)

    silent.unresolved.or(silent.where(resolved_at: (log.created_at - 1.day)..)).exists? ||
      told_about(gateway, "gateway_uplink_degraded", log).exists?
  end

  # Що про цей стан уже сказано: тривога стоїть або її щойно закрила людина.
  def told_about(gateway, message_key, log)
    alerts = alerts_about(gateway, message_key)
    alerts.unresolved.or(alerts.closed_by_person_lately(log.created_at))
  end

  # Тривоги саме цієї Королеви з саме цієї причини.
  def alerts_about(gateway, message_key)
    EwsAlert.where(cluster_id: gateway.cluster_id, message_key: message_key)
            .where("message_params ->> 'uid' = ?", gateway.uid)
  end

  # Повертає пару [ключ, параметри] замість готового рядка: гілка обирає, ЩО
  # сталося, а не якими словами це сказати (дім фраз — `alerts.messages.*`).
  #
  # 🔴 Ланцюг ОДНОВЕРДИКТНИЙ за побудовою (так було завжди — перша гілка, що
  # збіглась, глушить решту), тож ПОРЯДОК тут є присудом, а не смаком.
  # [FW.59] стоїть ПЕРШИМ: збій прошивки правдоподібно ПОРОДЖУЄ провали флешу, тож
  # ставити симптом над причиною = та сама інверсія, за яку ми вже платили.
  # 🔴 Далі — провали каналу, про які ще не сказано, а тоді СТАНИ. Умова «не сказано» несуча: провали видно цілу
  # добу, і без неї стояча тривога про канал ховала б кволу антену — ймовірну причину тих самих провалів.
  # `nil` — пульс здоровий.
  def health_message_key(gateway, log, previous = nil)
    if log.reset_fault_since?(previous)
      [ "gateway_reset_fault", { uid: gateway.uid, cause: log.reset_cause } ]
    elsif (failed = log.failed_flushes_last_day) >= GatewayTelemetryLog::COAP_FAIL_ALERT_THRESHOLD &&
          !failures_already_told?(gateway, log)
      [ "gateway_uplink_degraded", { uid: gateway.uid, fail_count: failed } ]
    elsif log.cellular_signal_csq.present? &&
       log.cellular_signal_csq < GatewayTelemetryLog::LOW_SIGNAL_THRESHOLD
      [ "gateway_weak_signal", { uid: gateway.uid, csq: log.cellular_signal_csq } ]
    elsif log.temperature_c.present? && log.temperature_c > GatewayTelemetryLog::OVERHEAT_THRESHOLD
      [ "gateway_overheat", { uid: gateway.uid, temperature_c: log.temperature_c } ]
    elsif log.temperature_c.present? && log.temperature_c < GatewayTelemetryLog::LOW_TEMPERATURE_THRESHOLD
      [ "gateway_freezing", { uid: gateway.uid, temperature_c: log.temperature_c } ]
    elsif log.critical_fault?
      [ "gateway_hardware_fault", { uid: gateway.uid } ]
    end
  end

  # [KENOSIS TITAN]: Перевірка якості даних пульсу на рівні обробника.
  # Замінює AR-валідації моделі, які ігноруються при insert_all.
  # csq nil легальний («модем не відповів» — сентинель 0xFF на дроті);
  # ненульовий мусить бути 0-31 або 99 (3GPP 27.007).
  # [ARCH.59 лік 2] Мітка ПРИЙОМУ конверта від `UnpackTelemetryWorker#enqueue_envelope_health`;
  # крива чи відсутня (bench/HIL) → `nil`, і `mark_seen!` штампує «зараз».
  def parse_received_at(iso)
    Time.zone.iso8601(iso.to_s) if iso.present?
  rescue ArgumentError, TypeError
    nil
  end

  def valid_gateway_stats?(stats)
    return false if stats[:uptime_min].nil? || stats[:cifo_fill].nil?

    csq = stats[:cellular_signal_csq]
    csq.nil? || VALID_CSQ_VALUES.cover?(csq.to_i) || csq.to_i == 99
  end
end
