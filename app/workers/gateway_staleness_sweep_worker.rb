# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

# [ARCH.54 Шар 0] Dead-man switch Королеви: Rails сам детектить тишу шлюзу,
# не покладаючись на здатність хворого кричати (heartbeat/SOS — Шари 1-2,
# вони ЗБАГАЧУЮТЬ, а цей sweeper — первинний сторож тиші).
#
# Канон: 06_08 §1.3 (Queen Health Heartbeat → Rails). Тиша = last_seen_at
# прострочив `Gateway.liveness_window_now_s` — вікно + латентність `uplink` (скоуп Gateway.offline — One-Home
# порога, той самий, що online?/дашборд).
# ⚠️ [ARCH.115, 2026-08-29] БАЗУ вікна змінено: доти тут стояв
# `config_sleep_interval_s` × 1.2, але прошивка ту колонку НЕ ЧИТАЄ (нуль згадок
# у `firmware/`) — вікно рахувалось від Rails-side переконання, тож сідовий шлюз
# (1800) числився offline ~25 хв щогодини й діставав хибний critical звідси.
#
# Три обов'язки за один прохід:
#   1. offline + робочий стан → report_fault! + EwsAlert(queen_offline)
#      (критичний: кластер осліп); `faulty`, що далі
#      мовчить без тривоги, → нагадування.
#   2. знову online → resolve відповідного алерту, а з faulty ще й recover!
#      (симетрія: тиша скінчилась — лісник не їде дарма).
#   3. attest-lapse спостереження: QATT-Королева (є ed25519 pubkey), батчі
#      ходять (online), а підписи зникли > ATTEST_LAPSE_HOURS — можлива
#      підміна прошивки/деградація L1. Поки лише метрика+лог (алерт-тип
#      додамо, коли L1 стане mandatory — свідома стеля, 00_07 ARCH.54).
#   4. [ARCH.59] Королева, залипла в `:updating` → finish_update! + алерт.
#   5. [ARCH.75] накази до `faulty`-Королеви, що не поллить → `failed` (див. нижче).
class GatewayStalenessSweepWorker
  include Sidekiq::Job
  # alerts(2): народжує life-safety сигнали EWS — вище за critical(3)
  # у strict-дренажі; сам прохід — кілька легких запитів.
  sidekiq_options queue: "alerts", retry: 2

  ATTEST_LAPSE_HOURS = 24

  # [ARCH.59] Вікно живої OTA-кампанії — ВИВЕДЕНЕ, не зі стелі, і формула
  # перерахунку тут навмисно, бо образ росте: Королева тягне
  # `QUEEN_OTA_FETCH_PER_FLUSH` = **4** чанки за флаш, флаш ≈ година, чанк 512 B
  # (`OtaPackagerService::COAP_MTU`). Найдовша кампанія (стеля FW.67 — ≤ 72
  # LoRa-чанки, тобто ≤ 2 CoAP-чанки), разом із 7 блоками печатки — ≈ 3 флаші,
  # тож 24 год — великий запас; формула покриває й образ до ~48 KB, якщо стелю піднімуть.
  # ⛔ Стеля названа: НИЖНЬОЇ межі каденсу флашу не існує взагалі (таймерна нога
  # гейтована `cache_count > 0 || ed25519_ready` — ARCH.75), тож на мовчазній
  # legacy-Королеві жодне вікно не є «достатнім». Це вікно відмови від кампанії,
  # а не обіцянка, що за нього вона встигне.
  OTA_STUCK_MARGIN = 24.hours

  # Ключ каже, ЩО саме сталось: Королева мовчить — чи приходить по накази, а жоден її батч себе не довів (`unproven?`).
  # Другий у парі — нагадування: не «замовкла», а «триває далі, і про це вже ніщо не каже»; нової мовчанки воно не
  # починає, тож сторож дерев його не лічить (`TreeStalenessSweepWorker#queen_silences_since`).
  SILENCE_KEYS = {
    silent: %w[queen_silent queen_still_silent],
    unproven: %w[queen_unproven queen_still_unproven]
  }.freeze
  REMINDER_MESSAGE_KEYS = SILENCE_KEYS.values.map(&:last).freeze

  UNDELIVERABLE_MESSAGE = "🛑 [ARCH.75] Королева недосяжна (faulty) — наказ не буде доставлено"

  def perform
    flagged   = flag_silent_gateways
    recovered = recover_returned_gateways
    lapsed    = observe_attest_lapse
    released  = release_stuck_ota_gateways
    # ⚠️ ПІСЛЯ `flag_silent_gateways` навмисно: Королева, що замовкла в цьому ж
    # проході, мусить лишити по собі термінований наказ ТИМ САМИМ проходом —
    # інакше він живе зайвий цикл крону. Порядок запінений прикладом.
    reaped    = reap_undeliverable_commands
    # ОСТАННІМ: після звільнення застряглих (не гріти щойно зняте) і після
    # safety-кроків вище — пакування не сміє їх затримати.
    warmed    = rewarm_ota_packages

    publish_state
    SilkenNet::Metrics::GATEWAY_ATTEST_LAPSED.set(lapsed)

    Rails.logger.info(
      "👑 [ARCH.54] Staleness sweep: flagged=#{flagged} recovered=#{recovered} " \
      "attest_lapsed=#{lapsed} ota_released=#{released} cmd_reaped=#{reaped} ota_warmed=#{warmed}"
    )
  end

  # Ґейдж P0 «кластер осліп» — ряд на кластер: скільки Королев `faulty`, якщо його не чує жодна, і нуль, якщо чує хоч
  # одна. Числа на весь флот замало: стану списання в шлюзу немає (ARCH.76), тож замінена Королева тримала б правило
  # запаленим, і наступна справжня смерть міняла б число, а не стан, — без нового виклику.
  # Поруч — скільки Королев чути, а по накази вони не приходять [INF.17]: батчу досить Redis, а poll питає ще базу й
  # ключ шлюзу, тож сирена, час і OTA зникають, поки телеметрія йде.
  # Ряди, які процес уже тримає, теж пише: кластер, з якого шлюзи забрали, інакше застиг би сліпим.
  # Нульовий приріст лише народжує ряд переходів: інакше його народжував би перший обрив, одразу одиницею, і `increase()`
  # правила мерехтіння того обриву не бачив би. ⛔ Не `init_label_set` — той пише нуль поверх числа.
  def publish_state
    gauge = SilkenNet::Metrics::GATEWAYS_FAULTY
    faulty = Gateway.faulty.where.not(cluster_id: Gateway.online.select(:cluster_id)).group(:cluster_id).count
    unserved = Gateway.online.where.not(id: Gateway.polling).group(:cluster_id).count
    held = gauge.values.keys.map { |labels| labels[:cluster_id].to_i }

    (Gateway.distinct.pluck(:cluster_id) | held).each do |cluster_id|
      labels = { cluster_id: cluster_id.to_s }
      gauge.set(faulty.fetch(cluster_id, 0), labels: labels)
      SilkenNet::Metrics::GATEWAYS_NOT_POLLING.set(unserved.fetch(cluster_id, 0), labels: labels)
      SilkenNet::Metrics::GATEWAYS_OFFLINE_TOTAL.increment(by: 0, labels: labels)
    end
  end

  # [ARCH.75] Нога (2) для ОДНІЄЇ Королеви в мить доказу, що її чути (`Gateway#heard!`); прохід лишається
  # підстраховкою. `reload` несучий: після `mark_seen!` рядок у памʼяті несе власну мітку незбереженою, і
  # `recover!` записав би її повз `GREATEST` — позаду новішої. Savepoint — бо кличуть і з транзакції рядка
  # телеметрії; rescue — бо хворий рядок шлюзу не сміє коштувати батча.
  def self.return_to_service!(gateway)
    gateway.reload.with_lock(requires_new: true) do
      if gateway.online?
        gateway.recover! if gateway.faulty?
        new.send(:resolve_comms_alerts, gateway)
      end
    end
  rescue ActiveRecord::RecordInvalid, AASM::InvalidTransition => e
    Rails.logger.error "🛑 [ARCH.75] Королеву #{gateway.uid} чути, але в стрій не повернено: #{e.message}"
    gateway.reload
  end

  private

  # [FW.60] Писач `Ota::PackageStore` номер два — прогрів на промаху для кожної
  # живої кампанії (firmware × cluster серед шлюзів із таргетом). Без нього
  # витіснення Solid Cache ховало б кампанію назавжди: coap сам не пакує (SEC.22),
  # а ту саму версію повторно не задиспатчиш (hiwater → «rollback»). Dangling
  # `pending_firmware_id` пропускається — той самий фолбек, що в poll-тракті.
  def rewarm_ota_packages
    campaigns = Gateway.where.not(pending_firmware_id: nil).distinct.pluck(:pending_firmware_id, :cluster_id)
    campaigns.count do |firmware_id, cluster_id|
      next false if Ota::PackageStore.read(firmware_id, cluster_id)

      firmware = BioContractFirmware.find_by(id: firmware_id)
      next false unless firmware

      Ota::PackageStore.warm!(firmware, cluster_id)
      true
    rescue StandardError => e
      # Rescue НА КАМПАНІЮ: одна непакована прошивка не сміє лишити холодними решту.
      Rails.logger.error "🛑 [FW.60] OTA-пакунки #{firmware_id}/cluster #{cluster_id} не прогріто: #{e.message}"
      false
    end
  end

  # Мовчазні шлюзи → faulty + алерт. 🔴 `faulty` теж у скоупі: судимо СТАН, а не перехід. Доти
  # закрита людиною тривога не піднімалась більше ніколи — шлюз уже вибув зі скоупу, і ділянка
  # лишалась сліпою без жодного рядка про це. Свідомо ПОЗА скоупом:
  # maintenance (людина вже знає) і last_seen_at IS NULL (шлюз зареєстрований,
  # але ще ніколи не виходив в ефір — «мовчання ненародженого» ≠ деградація;
  # стеля позначена: field-інсталяція без першого зв'язку лишається невидимою
  # до першого mark_seen!, і переведена в інший кластер — теж).
  def flag_silent_gateways
    count = 0
    Gateway.offline.where.not(last_seen_at: nil)
           .where(state: [ :idle, :active, :updating, :faulty ]).find_each do |gateway|
      next if awaiting_our_database?(gateway)
      next unless flag_silence!(gateway)

      SilkenNet::Metrics::GATEWAYS_OFFLINE_TOTAL.increment(labels: { cluster_id: gateway.cluster_id.to_s })
      count += 1
    rescue ActiveRecord::ActiveRecordError, AASM::InvalidTransition => e
      # Rescue НА ЗАПИС (дзеркало ніг 4 і 5): одна Королева не сміє обірвати прохід для решти.
      Rails.logger.error "🛑 [ARCH.54] Мовчанку Королеви #{gateway.uid} не записано: #{e.message}"
    end
    count
  end

  # Перехід і тривога — ОДНА транзакція, і судять вони рядок, ПЕРЕЧИТАНИЙ під замком: пачка `find_each` старіша за
  # прохід, і Королева, чий батч доїхав посеред нього (`Gateway#heard!`), діставала хибний лист «мовчить». Мітка, що тим
  # часом зникла, — переїзд в інший кластер.
  # true — лише на переході: лічильник рахує нові мовчанки, не проходи.
  def flag_silence!(gateway)
    gateway.with_lock do
      silent = gateway.last_seen_at && !gateway.online? && !gateway.maintenance?
      newly_silent = silent && gateway.may_report_fault?
      gateway.report_fault! if newly_silent
      create_offline_alert(gateway) if silent
      newly_silent
    end
  end

  # 🔴 [ARCH.59] Власну відмову БАЗИ сторож читав як мовчанку флоту: демон підтверджує батчі самим Redis, вони чекають
  # у наборі повторів (`UplinkRetryPolicy`), повз `Gateway.uplink_latency_s` — та міряє лише чергу, — і перший прохід
  # після повернення бази слав лист про кожну Королеву й незворотно гасив усі її накази. Тож Королеву, чий СВІЖИЙ
  # батч уже прийнято, але не записано через базу, не судимо: мовчить не вона.
  # ⛔ Не ширше: битий батч повторюється годинами, і за ним сторож осліп би; підробка коштує одного повтору.
  def awaiting_our_database?(gateway) = uids_awaiting_our_database.include?(gateway.uid)

  # Ледачо: набір читаємо, лише коли є кого судити.
  def uids_awaiting_our_database
    @uids_awaiting_our_database ||= Sidekiq::RetrySet.new.scan(UnpackTelemetryWorker.name).filter_map { |job|
      uid, received_at = job.args.to_a.values_at(2, 3)
      uid.to_s.strip.upcase if database_down?(job["error_class"]) && received_lately?(received_at)
    }.to_set
  end

  def database_down?(error_class)
    error = error_class.to_s.safe_constantize
    [ ActiveRecord::ConnectionNotEstablished, ActiveRecord::QueryAborted ].any? { |down| error && error <= down }
  end

  def received_lately?(iso)
    iso.present? && Time.zone.iso8601(iso) >= Gateway.liveness_window_now_s.seconds.ago
  end

  # [ARCH.59] Четвертий обов'язок: Королева, що залипла в `:updating`.
  #
  # 🔴 **Симптом, яким цей клас відкрили, ПОМЕР — і лік від того змінився.** Пункт
  # казав «`:updating` блокує ВСІ downlink включно з сиреною»; це було правдою в
  # push-еру, коли гейт `raise "Gateway Busy: Updating"` стояв у
  # push-воркері наказів. FW.60 той тракт зняв, а
  # ЖИВИЙ poll-тракт (`Downlink::PendingQueueService`) на цей стан не дивиться
  # взагалі — CMD видається як звичайно. Тож сирена й полив сьогодні НЕ страждають.
  #
  # Реальний наслідок тихіший і не самолікується: зі стану виводить лише звіт Королеви
  # (`observe_delivered_firmware!`), який уже не прийде, тож кампанія «передається» без
  # кінця, а дерева лишаються без контракту — і ніхто не дізнається, бо шлюз online, а
  # `flag_silent_gateways` вимагає `Gateway.offline`.
  #
  # ⚠️ Тому НЕ `report_fault!`, як приписував пункт: Королеву чути, а `faulty` відмовляв
  # би їй у наказах і в наступній кампанії. Вихід — `finish_update!` (стан не стверджує
  # успіху: `firmware_version` тут не чіпають), а кампанія знімається, бо «не
  # автоматизувати мовчки» — ратифікований дефолт сусіднього ⚖️ цього ж пункту: повторний
  # деплой ухвалює людина, побачивши алерт.
  def release_stuck_ota_gateways
    count = 0

    stuck_ota_scope.includes(:cluster).find_each do |gateway|
      abandoned_firmware_id = gateway.pending_firmware_id
      started_at = gateway.ota_started_at

      # [SEC.20] Залиплу кампанію людина могла замінити новою, доки прохід ішов флотом, — тож перечитуємо, і під замком
      # кластера, як диспетчер: у зворотному порядку (шлюз, тоді FK тривоги на кластер) вони заблокували б один одного.
      released = gateway.cluster.with_lock do
        next unless stuck_ota_scope.exists?(gateway.id)

        # ⚠️ Умова несуча: нога (3) ловить шлюз, якому стан НЕ виставляли, і
        # `finish_update!` там кинув би `AASM::InvalidTransition` — rescue нижче
        # проковтнув би його, кампанія лишилась би висіти, а прохід рахувався б
        # виконаним. Знімати треба таргет, а стан чіпати лише там, де він є.
        gateway.finish_update! if gateway.updating?
        gateway.update!(ota_started_at: nil, pending_firmware_id: nil)
        create_ota_stuck_alert(gateway, abandoned_firmware_id, started_at)
        true
      end
      next unless released

      count += 1
      broadcast_ota_failed(gateway)
    rescue ActiveRecord::ActiveRecordError, AASM::InvalidTransition => e
      # Rescue НА ЗАПИС (дзеркало ActuatorSafetySweepWorker): одна проблемна
      # Королева не сміє обірвати прохід для решти флоту.
      Rails.logger.error "🛑 [ARCH.59] Шлюз #{gateway.uid} не звільнено з :updating: #{e.message}"
    end

    count
  end

  # [SEC.20] Бар прогресу дізнається, що кампанію знято: без цього відкрита сторінка
  # лишалась на останньому стані (TRANSMITTING, а в ще не анонсованої — PENDING), бо
  # інших продюсерів FAILED у poll-тракту немає. Летить ПІСЛЯ коміту
  # зняття (до коміту бар показав би FAILED і при відкаті) і під ВЛАСНИМ rescue: збій
  # кабелю не сміє обірвати прохід для решти флоту (frontend-гоча #9). Лічильника
  # пакетів тут нема, тож total 0 — бар ховає рядок CHUNK і лишає саме слово FAILED.
  def broadcast_ota_failed(gateway)
    Turbo::StreamsChannel.broadcast_replace_to(
      TurboStreams::Name.gateway_ota(gateway),
      target: Firmwares::OtaProgressBar.dom_id(gateway.uid),
      html: Firmwares::OtaProgressBar.new(
        uid: gateway.uid, percent: 0, current: 0, total: 0, status: "FAILED"
      ).call
    )
  rescue StandardError => e
    Rails.logger.warn "⚠️ [SEC.20] FAILED-броадкаст OTA не пройшов для #{gateway.uid}: #{e.message}"
  end

  # ТРИ предикати, і вони ловлять три РІЗНІ поломки — межу між ними легко
  # стерти, а вона несуча.
  #
  # (1) `anchored` — передача почалась і не дійшла: живий, штатний випадок.
  #
  # (2) `anchorless` — backstop проти стану, якого живий код не створює:
  #     `Downlink::PendingQueueService` пише стан і якір ОДНИМ `update!`, тож
  #     `updating` без `ota_started_at` є аномалією за побудовою — жоден викликаний
  #     писач його не створює (AASM-подія `begin_update!` якоря не ставить, але
  #     прод-викликачів не має), тож нога стереже консоль і ручну правку. Часова межа тут по `updated_at`, бо іншого якоря в
  #     такого рядка немає.
  #     ⚠️ Доти цей коментар приписував саме сюди клас «затаргечений-але-не-
  #     анонсований» — неправда: обидві ноги вище вимагають `state: :updating`,
  #     тобто бачать лише тих, кому стан УЖЕ виставили.
  #
  # (3) `unannounced` — власне «затаргечений, але не анонсований» [ARCH.59]:
  #     кампанія записана диспетчером, а hint не пішов ЖОДНОГО разу, тож стану
  #     немає й не буде. Три відомі причини сходяться сюди однаково — шлюз без
  #     `hardware_key` (`ota_deployable` ключа не питає, а `poll_reply` без KEYC
  #     виходить ДО hint'а), Королева, що не поллить (CGNAT/мертва), і dangling
  #     `pending_firmware_id` (bigint без FK → `ota_packages` віддає nil).
  #     Якір — той самий `ota_started_at`, який тепер ставить диспетчер.
  # [ARCH.75] Пʼятий обовʼязок: наказ, який уже НЕМОЖЛИВО доставити, дістає
  # термінальний стан — і поза poll-трактом.
  #
  # 🔴 Чому це взагалі потрібно: термінатор недоставного наказу жив у push-тракті —
  # `sidekiq_retries_exhausted` push-воркера ставив `failed`, — а FW.60 зняв той
  # тракт разом із ним. Лишається poll-тракт, а він матеріалізує кінець наказу рівно в
  # момент видачі — тобто тоді, коли Королева ПРИХОДИТЬ. На тій, що не прийде
  # більше ніколи, наказ лежав би `pending` вічно.
  #
  # 🔴 Ціна була не бухгалтерська: контролер тримає 409 на `live_pending`, а
  # наказ від ЛЮДИНИ не має `expires_at` взагалі (писачів TTL рівно два —
  # `EmergencyResponseService` і STOP safety-свіпа), тож `scope :expired` його
  # не матчить ніколи. Один клік по Королеві, що потім померла, назавжди
  # відрізав форестера від цього актуатора.
  #
  # ⚖️ Дискримінатор — ПОДІЯ, не час (присуд founder 2026-08-17): наказ мертвий,
  # коли його Королева оголошена `faulty`. Часовий поріг завів би друге
  # непідписане число поруч із відкритим ⚖️ про `relevance`, а цей сигнал уже
  # ратифікований і рахується сусідніми ногами.
  #
  # 🔒 Свіп по СТАНУ, а не гачок на `report_fault!`: шляхів у `faulty` два —
  # нога (1) вище і `HeliumSosWorker`, — тож гачок на один був би N−1 із N.
  # ⚠️ Стеля названа: Королева вміє ПОВЕРТАТИСЬ (нога 2), тож наказ, поданий за
  # хвилину до обриву звʼязку, згорить, хоч пристрій ожив би згодом. Це
  # свідомий обмін — «висить вічно й блокує канал» гірше за «згорів при обриві»,
  # а для протокольних наказів чесний строк дає їхній власний `expires_at`.
  #
  # ⊕ [ARCH.109] Крім Королеви, що далі поллить (`Gateway.polling`): без чинного підпису вона теж стає `faulty`, але
  # черга її не мертва — по неї приходять. ⚠️ Ціна: poll іде слідом за флашем, тож чергу справді мертвої Королеви
  # може прибрати не той прохід, що оголосив її `faulty`, а наступний.
  def reap_undeliverable_commands
    count = 0
    dead = Gateway.faulty.where.not(id: Gateway.polling)

    ActuatorCommand.pending.joins(actuator: :gateway).merge(dead).includes(actuator: :gateway).find_each do |command|
      next if awaiting_our_database?(command.actuator.gateway) # `fail!` незворотний, а мовчить тут наша база

      fail_undeliverable!(command)
      ActuatorCommandWorker.broadcast_command_state_static(command)
      count += 1
    rescue ActiveRecord::ActiveRecordError, AASM::InvalidTransition => e
      # Rescue НА ЗАПИС (дзеркало ніг 1 і 4): один проблемний наказ не сміє
      # обірвати прохід для решти флоту.
      Rails.logger.error "🛑 [ARCH.75] Наказ ##{command.id} не термінований: #{e.message}"
    end

    count
  end

  # Стелю актуатора могли знизити, доки наказ чекав: рядок, що не проходить власної валідації, на `fail!` кидав би
  # щопроходу й лежав би в черзі вічно — рівно те, від чого ця нога (`ActuatorSafetySweepWorker#fail_lost_command!`).
  def fail_undeliverable!(command)
    command.fail!(UNDELIVERABLE_MESSAGE)
  rescue ActiveRecord::RecordInvalid => e
    command.force_close_unpersistable!(:failed, error: e, message: UNDELIVERABLE_MESSAGE)
  end

  def stuck_ota_scope
    anchored = Gateway.where(state: :updating).where(ota_started_at: ...OTA_STUCK_MARGIN.ago)
    anchorless = Gateway.where(state: :updating, ota_started_at: nil)
                        .where(updated_at: ...OTA_STUCK_MARGIN.ago)
    unannounced = Gateway.where.not(pending_firmware_id: nil)
                         .where.not(state: :updating)
                         .where(ota_started_at: ...OTA_STUCK_MARGIN.ago)

    Gateway.where(id: anchored)
           .or(Gateway.where(id: anchorless))
           .or(Gateway.where(id: unannounced))
  end

  # Дедуп по `message_params ->> 'uid'`, а не по кластеру: тип `system_fault`
  # ділять девʼять писачів, тож cluster-scoped guard глушив би чужі сигнали
  # (конвенція дедупу по парі `message_key` + параметр ідентичності — та сама, що в
  # `EwsAlert.oracle_balance_low!`).
  def create_ota_stuck_alert(gateway, firmware_id, started_at)
    return if ota_stuck_alert_exists?(gateway)

    # `medium`, не `critical`: провалена OTA-кампанія не є life-safety подією
    # (сирена й полив їдуть poll-трактом незалежно від цього стану — див. вище),
    # а `critical` тут розбавляв би чергу справжніх аварій. ⚠️ Рівнів рівно три
    # (`low`/`medium`/`critical`) — `:warning` в цьому enum'і не існує.
    EwsAlert.create!(
      cluster_id: gateway.cluster_id,
      severity: :medium,
      alert_type: :system_fault,
      message_key: "queen_ota_stuck",
      message_params: {
        uid: gateway.uid,
        stuck_for_h: started_at ? ((Time.current - started_at) / 3600).round : OTA_STUCK_MARGIN.in_hours.round,
        firmware_id: firmware_id.to_i
      }
    )
  end

  # ⚠️ Дедуп ключується на КОЛОНЦІ `message_key` (не на JSONB-предикаті): у
  # `where("… ? …")` знак питання Rails прийняв би за bind-плейсхолдер, і умова
  # зламалась би тихо.
  def ota_stuck_alert_exists?(gateway)
    EwsAlert.unresolved.alert_type_system_fault
            .where(cluster_id: gateway.cluster_id, message_key: "queen_ota_stuck")
            .where("message_params ->> 'uid' = ?", gateway.uid)
            .exists?
  end

  def recover_returned_gateways
    count = 0
    Gateway.online.declared_silent.includes(:cluster).find_each do |gateway|
      # Та сама пара, що в ноги (1), і та сама транзакція: стан і рядок про одну мовчанку знімаються разом.
      ActiveRecord::Base.transaction do
        gateway.recover! if gateway.faulty?
        resolve_comms_alerts(gateway)
      end
      count += 1
    rescue ActiveRecord::ActiveRecordError, AASM::InvalidTransition => e
      Rails.logger.error "🛑 [ARCH.54] Повернення Королеви #{gateway.uid} не записано: #{e.message}"
    end
    count
  end

  # Дедуп по ПАРІ `cluster_id` + `message_params ->> 'uid'` — та сама конвенція,
  # що в `ota_stuck_alert_exists?` вище (EwsAlert-валідація uniqueness тримає лише
  # tree_id-алерти, а тут `tree_id` завжди nil, тож анти-спам guard — руками).
  #
  # 🔴 **Доти ключ був ЛИШЕ кластерний, і це глушило не дублікат, а СУСІДА** [ARCH.54]:
  # друга Королева того ж кластера, що падала ПІД активним алертом першої, власного
  # `EwsAlert` не отримувала — `faulty` у БД ставився коректно, зникало саме
  # СПОВІЩЕННЯ, тобто єдине, що доходить до людини. Схема це дозволяла завжди
  # (`Cluster has_many :gateways`); стримувала лише практика ~1 Queen/кластер, і
  # вона не є інваріантом — жоден код не виводить «шлюз кластера» в однині.
  # 🔑 Клас — дедуп-ключ, ВУЖЧИЙ за множину причин: він зливає два незалежні
  # вердикти про два різні пристрої в один, і втрата тут МОВЧАЗНА.
  # ⚠️ `?` усередині `where("… ? …")` Rails бере за bind-плейсхолдер — тому
  # JSONB-стрілка йде рядком-умовою, а `message_key` лишається колонкою.
  # cluster_id завжди present — Gateway#belongs_to :cluster обов'язковий.
  def create_offline_alert(gateway)
    unproven = unproven?(gateway)
    first_key, reminder_key = SILENCE_KEYS.fetch(unproven ? :unproven : :silent)
    told = told_about_silence(gateway, [ first_key, reminder_key ], sos: !unproven)
    return if told.unresolved.or(told.closed_by_person_lately).exists?

    reminder = told.exists?
    silent_for = Time.current - gateway.last_seen_at
    duration = reminder ? { silent_for_h: (silent_for / 1.hour).round } : { silent_for_min: (silent_for / 60).round }
    duration[:last_poll_at] = gateway.last_poll_at.utc.iso8601 if unproven
    EwsAlert.create!(
      cluster_id: gateway.cluster_id,
      severity: :critical,
      alert_type: :queen_offline,
      message_key: reminder ? reminder_key : first_key,
      message_params: { uid: gateway.uid, **duration, last_seen_at: gateway.last_seen_at.utc.iso8601 }
    )
  end

  # Приходить по накази, а чинного підпису не показує: лагодити треба ключ, не їхати до лісу (так радить і P0
  # Grafana). Запас на сам флаш — щоб щойно померлу, чий останній poll на секунди новіший за останній батч, не
  # назвати живою. Щойно poll-и вщухли, ключ тривоги інший, тож «мовчить» іде одразу, без паузи нагадування.
  def unproven?(gateway)
    gateway.polling? &&
      gateway.last_poll_at - gateway.last_seen_at > Downlink::PendingQueueService::FLUSH_SESSION_BUDGET_S
  end

  # Що людині вже сказано саме про ЦЮ мовчанку. Відкритий рядок рахується завжди; закритий — лише людиною (машина
  # закриває на поверненні, тобто мовчанку, яка скінчилась) і народжений після останнього доказу. SOS через Helium
  # (`sos:`) каже те саме, що «мовчить».
  def told_about_silence(gateway, keys, sos:)
    told = EwsAlert.comms_silence_of(gateway).where(message_key: keys)
    told = told.or(EwsAlert.comms_silence_of(gateway).alert_type_queen_uplink_lost) if sos
    told.unresolved.or(told.where.not(resolved_by: nil).where("created_at > ?", gateway.last_seen_at))
  end

  # Резолвимо ОБИДВА comms-типи: dead-man switch (ми помітили тишу) і Helium-SOS
  # (Королева крикнула через чужі hotspot'и, ARCH.34). Обидва стверджують одне —
  # «Королева без uplink» — і обидва спростовує той самий факт: вона знову в ефірі.
  # До цього queen_uplink_lost не мав резолвера ЖОДНОГО (HeliumSosWorker обіцяв
  # «sweeper-recovery після повернення батчів», але sweeper фільтрував лише
  # queen_offline) → лишався активним вічно.
  # resolve! без `user:` — машинний шлях (дискримінатор gap-E: `resolved_by` NULL).
  #
  # 🔴 **Скоуп ТОЙ САМИЙ, що в `create_offline_alert` — і це не симетрія заради
  # краси** [ARCH.54]: поки гард створення був кластерним, кластерний резолвер був
  # йому рівний, тож дефекту не існувало. Щойно створення звузилось до `uid`,
  # кластерний резолвер став ГІРШИМ за початковий стан — Королева A, повернувшись
  # у ефір, закривала б живий алерт Королеви B, яка все ще `faulty`. Тобто
  # половинчастий фікс тут не «менше користі», а НОВИЙ дефект: сигнал не глушиться
  # при народженні, а гаситься чужою подією вже після того, як його побачили.
  # 🔒 Стеля названа: рядок БЕЗ `uid` у `message_params` автоматично не
  # зарезолвиться. Живих таких нуль за побудовою — обидва писачі
  # (`create_offline_alert` тут і `HeliumSosWorker#create_sos_alert`) кладуть `uid`
  # від народження, а продового флоту не було; людський шлях
  # (`alerts_controller#resolve`) від цього не залежить узагалі.
  def resolve_comms_alerts(gateway)
    seen_at = gateway.last_seen_at # online ⇒ present
    EwsAlert.comms_silence_of(gateway).unresolved.find_each do |alert|
      alert.resolve!(key: "gateway_returned", params: { uid: gateway.uid, seen_at: seen_at.utc.iso8601 })
    end

    EwsAlert.comms_silence_of(gateway).silence_ended!("returned_at", seen_at)
  end

  # QATT-джерело правди: HardwareKey#ed25519_public_key_hex (той самий
  # реєстр, що верифікація конверта). last_attested_at нарешті отримує
  # читача (до ARCH.54 колонка була write-only).
  def observe_attest_lapse
    lapsed = Gateway.online.joins(:hardware_key)
                    .where.not(hardware_keys: { ed25519_public_key_hex: [ nil, "" ] })
                    .where(last_attested_at: [ nil, ...ATTEST_LAPSE_HOURS.hours.ago ])
    lapsed.find_each do |gateway|
      Rails.logger.warn(
        "👑 [ARCH.54] Attest-lapse: #{gateway.uid} online, але QATT-підпису нема " \
        "з #{gateway.last_attested_at&.utc&.iso8601 || 'ніколи'} — перевірити EDSK/прошивку."
      )
    end
    lapsed.count
  end
end
