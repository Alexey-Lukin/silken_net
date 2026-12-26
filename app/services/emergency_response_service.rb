# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

class EmergencyResponseService
  # [ARCH.75] Протокол фізичної відповіді за типом загрози — одна таблиця, бо всі
  # три величини кроку читаються разом: ЩО зробити, ЯК ДОВГО і ДОКИ це ще має сенс.
  #
  # `relevance` — вікно РЕЛЕВАНТНОСТІ, не вікно доставки. Воно відповідає на питання
  # «доки ця фізична відповідь ще має сенс», і диктує його фізика події, а не
  # транспорт: евакуаційна сирена через годину після пожежі — шум, а полив під час
  # посухи через шість годин так само корисний. Доставність — ОКРЕМЕ питання
  # (`deliverable?` нижче). Доти обидва були одним фіксованим числом 15 хв, тобто
  # TTL був вироком, а не строком: Королева питає `poll/<uid>` лише після власного
  # флашу (кеш 45/50 АБО таймер година+джиттер), тож у рідкому кластері вся аварійна
  # відповідь гинула протермінованою, не виконавшись жодного разу.
  #
  # 🚨 ПОРЯДОК КРОКІВ = ПОРЯДОК ВИДАЧІ. Обидві пожежні команди `high`, тож
  # `ActuatorCommand.by_priority` (`priority DESC, created_at ASC, id ASC`) розводить їх за
  # `created_at`, а кожен крок робить власний `insert_all` зі своїм `Time.current`.
  # Королева ж дренажує лише `QUEEN_POLL_MAX_PER_FLUSH` = 3 накази за флаш. Доти
  # клапан диспетчеризувався першим, і сирена ставала п'ятою — за чотирма чанками
  # поливу, тобто з'їжджала на наступний флаш і гинула першою. Пряма інверсія
  # власного інваріанта моделі «Ієрархія Виживання: сирена має витіснити полив».
  # Сирена йде ПЕРШОЮ.
  #
  # ⚖️ Форму ратифіковано founder 2026-08-15, а самі величини `relevance` —
  # 2026-08-20 (сирена 15 хв · пожежний полив 2 год · посушливий полив 6 год).
  # Це присуд про фізику, а не вимір, тож перегляд при бенчі/залізі є зміною
  # ПІДПИСАНОГО значення, не вільною правкою — дім `04_02 §7`.
  PROTOCOLS = {
    severe_drought: [
      { device_type: "water_valve", payload: "OPEN_VALVE", duration: 7200, relevance: 6.hours }
    ],
    fire_detected: [
      { device_type: "fire_siren", payload: "ACTIVATE_SIREN", duration: 3600, relevance: 15.minutes },
      { device_type: "water_valve", payload: "OPEN_VALVE", duration: 14400, relevance: 2.hours }
    ]
  }.freeze

  # @param since [Time] від якої миті лічити вікна релевантності: подія тривоги, а для кадру, що добирає незроблене, —
  #   його власний прийом (`AlertDispatchService.repeat_fire_alarm!`)
  def self.call(ews_alert, since: nil)
    cluster = ews_alert.cluster
    return unless cluster

    since ||= ews_alert.occurred_at

    protocol = PROTOCOLS[ews_alert.alert_type.to_sym]
    if protocol.nil?
      Rails.logger.info "ℹ️ [Emergency] Тип тривоги #{ews_alert.alert_type} обробляється лише сповіщенням людей."
      return
    end

    # Зроблені кроки тривога памʼятає сама: крок, що спізнився, обірвався чи не мав жодного живого шлюзу, лишається
    # незробленим, і його добирає наступний гарячий кадр.
    # ⚠️ Стеля: позначка — за РОДОМ пристрою. Крок, наказаний бодай одному, зроблено, тож решті того ж роду за
    # мовчазним чи несправним шлюзом ЦЯ тривога вже не замовить (нова — замовить) — про кожен каже його власний слід
    # (`deliverable?`) → `00_07` ARCH.59.
    steps = steps_left(ews_alert)
    return if steps.empty?

    # Знаходимо всі актуатори сектора (Кластера) — ОДНИМ запитом, із розкладкою за
    # типом у памʼяті. Виграш не в кроках протоколу (їх одиниці, і росту там не
    # буде — це таблиця, не дані), а в тому, що придатність питає шлюз КОЖНОГО
    # актуатора: без `preload(:gateway)` ось ЦЕ росло б із флотом.
    #
    # 🔴 [ARCH.75] Фільтр придатності стоїть у ПАМʼЯТІ, а не в `WHERE`, і це не
    # стиль: порожній результат мусить розрізняти ДВА стани, а SQL-фільтр зливає їх
    # в один. «Заліза цього роду в кластері немає» (закупити й встановити) ⊥
    # «залізо є, але недосяжне» (полагодити звʼязок або пристрій) — це різні дії
    # людини, а платформа доти відповідала на обидва одним `logger.warn`, тобто
    # приписувала операторові власну недоробку. Той самий клас, що вже коштував у
    # `Notifications::DeliveryChannels`: станів ТРИ, а не два.
    #
    # 🔴 Досяжність шлюза питаємо ОДНИМ домом — `Gateway#reachable?`: доведена живість або
    # свіжий poll, бо наказ забирає саме poll (ARCH.109). Доти стояло
    # рукописне `1.hour.ago..`: при провіжінених 3600 с чесне вікно предиката = 72 хв,
    # тож аварійна відповідь мовчки ПРОПУСКАЛА шлюз, який решта застосунку бачить
    # справним. ⚠️ Попередні знахідки цього класу всі були у вʼю-шарі, і саме тому
    # цей екземпляр пережив їхні свіпи — периметр пошуку мусить бути `last_seen_at`
    # по всьому `app/`, не лише по `app/views/`.
    cluster_actuators = Actuator.joins(:gateway)
                                .preload(:gateway)
                                .where(gateways: { cluster_id: cluster.id })
                                .to_a

    by_device_type = cluster_actuators.select { fit?(_1) }.group_by(&:device_type)
    waiting = waiting_orders(cluster_actuators, ews_alert)

    steps.each do |step|
      # Вікно релевантності лічимо від ПОДІЇ, не від запису наказу (прочитання машини, `04_02 §7`): кадр, що перечекав
      # відмову бази, вмикав би сирену через години після вогню.
      deadline = since + step[:relevance]
      if deadline.past?
        report_step_too_late(ews_alert, step, since)
        next
      end

      fit = by_device_type.fetch(step[:device_type], [])

      # 🔴 [ARCH.75] Крок без жодного придатного актуатора — це НЕ-ДІЯ, і вона мусить
      # свідчити про себе так само гучно, як недоставний наказ. Доти мовчали ОБИДВІ її
      # форми, і друга гірша за першу, бо виглядає як успіх: кластер із клапаном, але
      # без сирени, виконував пожежний протокол НАПОЛОВИНУ — полив їхав, евакуаційний
      # сигнал не існував, а слід був невідрізнимий від повного успіху. Дедуп тут
      # ключується на ТИПІ пристрою, не на актуаторі: актуатора може не бути взагалі.
      if fit.none? { available?(_1) }
        report_step_unserved(ews_alert, step[:device_type], cluster_actuators)
        # Заліза цього роду в кластері немає — добирати нічого; а мовчазний шлюз до наступного кадру може озватись.
        ews_alert.answer_step!(step[:device_type]) if cluster_actuators.none? { _1.device_type == step[:device_type] }
        next
      end

      dispatch_commands(fit, step, deadline: deadline, alert: ews_alert, waiting: waiting)
    end
  end

  # Чи лишились кроки, за які за цей вогонь ще не відповіли. Читає базу: `answer_step!` копії в памʼяті не чіпає.
  def self.unfinished?(ews_alert)
    PROTOCOLS.key?(ews_alert.alert_type.to_sym) && ews_alert.cluster.present? && steps_left(ews_alert.reload).any?
  end

  private_class_method def self.steps_left(ews_alert)
    PROTOCOLS.fetch(ews_alert.alert_type.to_sym).reject { |step| ews_alert.answered_steps.include?(step[:device_type]) }
  end

  # [FW.64] Фактичне протухання EWS-наказу в черзі шлюзу — той самий гучний слід, що й решта
  # не-дій, і через той самий писач (дедуп по парі ключ + актуатор, rescue-межа). Кличе
  # poll-тракт, коли натрапляє на протухлий наказ у голові черги, — НЕ в мить протухання:
  # свіпера за часом немає, тож слід чекає наступного poll'а, а шлюз, що перестав флашити,
  # до наказу не дійде ніколи (його добиває прибиральник `faulty`-шлюзу під алертом самого
  # шлюзу). Свідчення про ФАКТ, а не прогноз найгіршого випадку, тож доречне за будь-якої
  # гілки ⚖️ FW.64.
  # Мовчить, якщо відповіді вже не чекали: лист кликав би до закритого.
  def self.report_expired(command)
    return unless command.ews_alert && awaited?(command)

    # Наказ, що вже пішов у poll-відповідь (`sent_at` є), протух без echo: видачу було, а
    # доставку не підтверджено — «не дочекався видачі» про нього брехало б (адверсарне
    # рев'ю 2026-09-27). Echo, чиє підтвердження не збереглось, сюди НЕ потрапляє: такий
    # наказ `Downlink::PendingQueueService` виносить force-fail'ом одразу (FW.63), і цей
    # ключ («доставку НЕ підтверджено») про нього був би неправдою.
    key = command.sent_at ? "emergency_response_unconfirmed" : "emergency_response_expired"
    report_undeliverable(command.ews_alert, command.actuator, key, per_event: true,
                         relevance_min: ((command.expires_at - command.created_at) / 60.0).round)
  end

  # Чи горіло ще тоді, коли відповідь мала прийти: з найпізнішим poll'ом, а в коротшого вікна — до його кінця. Погашене
  # пізніше горіло без відповіді, і сказати про це мусимо; а коли луна підтвердила бодай один наказ серії, відповідь
  # дійшла, і протухлий хвіст важить лише тому, хто горів до кінця вікна.
  # 🔴 Питаємо весь рід, а не тривогу самого наказу: крок на всі дерева один, а несе він лише перше. Народження судить
  # кінець вікна, не найпізніший poll: пізніше дерево той самий наказ подовжує (`renewed?`).
  private_class_method def self.awaited?(command)
    alert = command.ews_alert
    answered = command.actuator.commands.where(ews_alert: alert, executed_at: command.created_at..).exists?
    latest_poll = command.created_at + Downlink::PendingQueueService::WORST_CASE_POLL_INTERVAL_S
    due = answered ? command.expires_at : [ latest_poll, command.expires_at ].min

    same_kind = EwsAlert.where(cluster_id: alert.cluster_id, alert_type: alert.alert_type, created_at: ..command.expires_at)
    same_kind.unresolved.or(same_kind.where(resolved_at: due..)).exists?
  end

  # [FW.63 · ⚖️ делеговано 2026-09-28] Луна ДОВЕЛА, що шлюз наказ отримав, а платформа не
  # змогла це записати (RecordInvalid на echo-кроці — актуатор чи сам наказ не проходять
  # валідацію), тож `Downlink::PendingQueueService` виносить наказ force-fail'ом. Без цього
  # сліду людина бачила б лише бейдж, а хворий запис мовчки з'їдав би кожен наступний наказ
  # актуатора. КЛЮЧ, а не новий тип: класифікація цього типу (не вина оператора) тут та сама.
  # ФАКТ однієї тривоги → дедуп per-event, як у `report_expired`. Наказ оператора сюди не
  # йде: його видав живий свідок, що бачить бейдж на тій самій сторінці.
  def self.report_unrecorded(command)
    return unless command.ews_alert

    report_undeliverable(command.ews_alert, command.actuator, "emergency_response_unrecorded", per_event: true)
  end

  # Придатність = робочий стан пристрою І живий шлюз. Дві НЕЗАЛЕЖНІ причини
  # недоступності, і саме тому звіт нижче рахує їх окремо. Питає вона лише «чи крок узагалі
  # є кому виконати»: кого саме не дістати, каже поактуаторна відмова (`deliverable?`), інакше
  # частково обслужений крок лишав би такий клапан без наказу мовчки.
  # ⚠️ `Actuator#offline?` (стан самого пристрою) ⊥ `Gateway#reachable?` (чи прийде шлюз по
  # наказ) — плутати їх тут коштувало б мовчазного пропуску.
  private_class_method def self.fit?(actuator) = actuator.idle? || actuator.active?
  private_class_method def self.available?(actuator) = fit?(actuator) && actuator.gateway.reachable?

  private_class_method def self.dispatch_commands(actuators, step, deadline:, alert:, waiting:)
    command_code, device_type = step.values_at(:payload, :device_type)

    # Розбиваємо тривалість на серії по `ActuatorCommand::MAX_DURATION_S` —
    # протокольна стеля ОДНОГО наказу (дім — модель).
    chunks = duration_chunks(step[:duration])

    # [ARCH.75] Придатність питаємо ДО запису. `insert_all` нижче обходить валідації,
    # тож «команду не видано» і «в БД лежить невалідний рядок» — різні речі, і лише
    # перша з них чесна. Відсіяний актуатор дістає власний гучний алерт; сусіди по
    # кластеру, які доставку витримують, свої накази отримують.
    deliverable = actuators.select { |actuator| deliverable?(actuator, chunks.max, alert) }
    if deliverable.empty?
      # Стеля пристрою сама не мине, а біля шлюзу на обслуговуванні може стояти людина: далі вирішує вона, і лист це
      # каже. Несправний чи мовчазний шлюз озветься сам — крок добере наступний гарячий кадр.
      gateway_may_return = actuators.map(&:gateway).any? { _1.faulty? || (!_1.reachable? && !_1.maintenance?) }
      alert.answer_step!(device_type) unless gateway_may_return
      return
    end

    # Кому цей самий крок уже чекає в черзі, копії не пишемо — ПІСЛЯ `deliverable?`, щоб відмова лишала слід.
    deliverable = deliverable.reject { |a| renewed?(waiting.fetch([ a.id, command_code ], []), chunks.size, deadline) }
    return alert.answer_step!(device_type) if deliverable.empty?

    now = Time.current
    # 📈 Денормалізація: organization_id для broadcast без N+1
    org_id = alert.cluster.organization_id
    # 🔁 Round-robin: спершу перший чанк КОЖНОГО актуатора, потім другий. Рядки кроку
    # ділять один `created_at`, тож черга шлюзу розводить їх за `id` (tie-break
    # `ActuatorCommand.by_priority`), тобто за порядком вставки. Actuator-major вставка
    # віддавала перший флаш (≤ 3 накази) чанкам одного клапана, що накладаються (пожежний
    # займав 3 з 4 слотів), а сусід на тому ж шлюзі чекав наступного флашу — до години.
    attrs = chunks.flat_map do |chunk_duration|
      deliverable.map do |actuator|
        {
          actuator_id: actuator.id,
          ews_alert_id: alert.id,
          command_payload: command_code,
          duration_seconds: chunk_duration,
          status: ActuatorCommand.statuses[:issued],
          # 🛡️ Idempotency: UUID для кожної команди (дедуплікація на STM32)
          idempotency_token: SecureRandom.uuid,
          # 🚦 Priority: EWS-команди завжди high (критичне реагування)
          priority: ActuatorCommand.priorities[:high],
          # ⏱️ TTL = кінець вікна релевантності кроку, від події (див. PROTOCOLS)
          expires_at: deadline,
          # 📈 Денормалізація organization_id
          organization_id: org_id,
          created_at: now,
          updated_at: now
        }
      end
    end

    begin
      # [FW.60] Без push-enqueue: insert_all обходить dispatch_to_edge!, але
      # команди (:issued) вже в .pending — Королева забере їх власним poll'ом
      # (Downlink::PendingQueueService, CMD найпріоритетніший). Push-ретраї
      # в CGNAT-діру fail!'или б сирену ДО першого poll'а.
      # Накази й позначка «зроблено» — разом: два кадри одного дерева з різних батчів інакше замовили б крок двічі, а
      # обрив посеред запису лишив би або глухий крок, або його копію.
      return unless alert.answer_step!(device_type) { ActuatorCommand.insert_all(attrs) }
    rescue StandardError => e
      Rails.logger.error "🛑 [Emergency Error] Масове створення наказів провалене: #{e.message} — крок добере наступний гарячий кадр."
      SilkenNet::SentryReport.capture(e, extra: { ews_alert_id: alert.id })
      return
    end

    deliverable.each(&:broadcast_commands_signal)
    warn_if_not_guaranteed(deliverable, deadline - now, alert)
  end

  # [ARCH.75] Одна пожежа — багато дерев: тривога народжується на кожне, а сирена й клапан ті самі. Доки ВЕСЬ
  # цей крок ще чекає в черзі шлюзу, копія фізично нічого не додає (Королева бере ≤ 3 накази за флаш, решта
  # протухає), зате множить на дерева критичні «запізно» й «протухло» і ставить сирену наступної хвилі за
  # сотнею живих наказів клапана. Тож крок не дублюємо, а ПОДОВЖУЄМО: `expires_at` — до пізнішого з двох вікон,
  # рівно доти жила б і копія. Тут — одним запитом на весь протокол: `{ [actuator_id, payload] => [id, …] }`.
  #
  # ⛔ Умова — весь крок (накази в черзі ≥ чанків кроку), а не «є хоч один»: щойно Королева почала його забирати, нове
  # дерево — нова хвиля, і вона дістає власні накази й власне попередження; інакше останній чанк клапана в черзі
  # не давав би пізнішій пожежі подовжити полив. Рід загрози — той самий: посушливий полив тим самим клапаном є
  # іншою відповіддю з іншим вікном, а наказ людини — не наш крок.
  # ⚠️ Стелі: локу немає, тож дві тривоги з РІЗНИХ батчів, оброблювані в ту саму мить, можуть обидві записати
  # крок; STOP оператора чистить чергу, і наступне дерево пише крок наново — зупинка за рішенням людини є
  # частиною залізного пакета (`00_07` ARCH.75), не цього методу.
  private_class_method def self.waiting_orders(actuators, alert)
    ActuatorCommand.live_pending.joins(:ews_alert)
                   .where(actuator: actuators, ews_alerts: { alert_type: alert.alert_type })
                   .pluck(:actuator_id, :command_payload, :id)
                   .each_with_object({}) { |(actuator_id, payload, id), map| (map[[ actuator_id, payload ]] ||= []) << id }
  end

  # Судить за ПОДОВЖЕНИМИ рядками, не за прочитаними: наказ, що між читанням і записом протух чи доїхав, кроку вже
  # не тримає, і дерево дістає власний — інакше пожежа в цю мить лишилась би без сирени.
  private_class_method def self.renewed?(command_ids, step_size, deadline)
    return false if command_ids.size < step_size

    ActuatorCommand.live_pending.where(id: command_ids)
                   .update_all([ "expires_at = GREATEST(expires_at, ?), updated_at = ?", deadline, Time.current ]) >= step_size
  end

  # [ARCH.75] Дві причини ВІДМОВИ конкретному пристрою, і кожна зупиняє запис:
  #
  # (1) **Фізична стеля пристрою.** Наказ понад `max_active_duration_s` лягав у БД
  #     невалідним і далі не міг ні виконатись, ні померти — кожен AASM-перехід
  #     бився об `duration_within_safety_envelope`, включно з TTL-прибиранням.
  #     Наслідок був перевернутий: аварійна відповідь працювала рівно доти, доки
  #     стелю лишали НЕ оголошеною, тобто колонка безпеки й вимикала безпеку.
  #
  # (2) **Шлюз на обслуговуванні** (⚖️ founder 2026-09-27): свіп тиші його свідомо не судить,
  #     тож наказ за ним, якщо шлюз змовкне ПІСЛЯ запису, помер би без жодного сліду.
  #     Відмова ПОАКТУАТОРНА, як і стеля: доти фільтр стояв на рівні кроку, і частково
  #     обслужений крок лишав такий клапан без наказу мовчки (адверсарне рев'ю 2026-09-27).
  #     Так само шлюз, що мовчить: по наказ ніхто не прийде. Обслуговування питаємо ПЕРЕД тишею —
  #     шлюз, вимкнений на час робіт, мовчить, а людина біля нього є.
  #
  # Каденс поллу запису НЕ зупиняє — це попередження, `warn_if_not_guaranteed` нижче.
  private_class_method def self.deliverable?(actuator, chunk_duration, alert)
    unless actuator.can_sustain?(chunk_duration)
      report_undeliverable(alert, actuator, "emergency_response_over_ceiling",
                           chunk_s: chunk_duration, limit_s: actuator.max_active_duration_s)
      return false
    end

    # ⊕ [ARCH.75, ⚖️ founder 2026-10-24] І `faulty`, що ще в межах вікна живості
    # (`available?` вище його пропускає): втрату звʼязку вже оголошено, і наказ за ним
    # лише чекав би прибиральника. Межа — `Gateway#refuses_commands?` (`faulty`, що далі
    # поллить, наказ забере — її вона не зачіпає).
    gateway = actuator.gateway
    return true if gateway.reachable? && !gateway.refuses_commands?

    key = if gateway.maintenance? then "emergency_response_gateway_maintenance"
    elsif gateway.reachable? then "emergency_response_gateway_faulty"
    else "emergency_response_gateway_silent"
    end
    report_undeliverable(alert, actuator, key)
    false
  end

  # (3) **Каденс поллу — ПОПЕРЕДЖЕННЯ, не відмова** (⚖️ founder 2026-09-27, FW.64). Наказ, чиє
  #     вікно релевантності коротше за інтервал опитування, може протермінуватися раніше, ніж
  #     його спитають, — вчасну доставку не гарантовано. Джерело —
  #     `Downlink::PendingQueueService::WORST_CASE_POLL_INTERVAL_S` (дзеркало
  #     прошивки), а НЕ `gateways.config_sleep_interval_s`: ту колонку прошивка не
  #     читає ВЗАГАЛІ, downlink'а для неї не існує, тож порівняння з нею було б
  #     виміром вигаданої величини — шлюзи з 300 і з 3600 флашать однаково.
  #     ⚠️ Стеля ЗВЕРХУ: нижньої межі каденсу не існує (мовчазна legacy-Королева
  #     не флашить ніколи), тож «вкладаємось» = «не можемо довести, що ні».
  #     Доти (⚖️ 2026-08-15) сирену (15 хв) відмовляли наперед на підставі «недоставна
  #     ЗАВЖДИ», а переміряно: не гарантовано, а не неможливо — за ІНШОЮ Королевою перший poll
  #     приходить до 900 с приблизно в чверті фаз. Тож наказ пишеться best-effort, а людина
  #     дістає попередження ОДРАЗУ — але ПІСЛЯ успішного `insert_all` (інакше «поставлено в
  #     чергу» брехало б при збої запису) і з дедупом по ПОДІЇ (актуатор + тривога): стоячий
  #     алерт першої пожежі не сміє глушити попередження другої (адверсарне рев'ю 2026-09-27).
  #     Фактичне протухання звітує `report_expired`; механізм, якого бракує, — `00_07` FW.64.
  #     Решту серії цей гейт не судить, і це присуд (⚖️ founder 2026-09-27, FW.64): k-й
  #     наказ черги шлюзу доїжджає НЕ РАНІШЕ за ⌈k/3⌉-й флаш (≤ 3 poll-и на флаш; пізніше —
  #     за чужих наказів у черзі чи збою poll'а), а для одного клапана на шлюзі без живої сирени відмова
  #     наперед забирала б єдиний чанк, що продовжує полив (1–3 видаються разом і, доки не
  #     серіалізовані, накладаються — `04_02 §7` ⛔ (3)) — тож хвіст пишеться best-effort, а
  #     фактичне протухання звітує `report_expired`. ⚠️ Стеля: за таймерного режиму наказ із
  #     k ≥ 7 протухає при вікні 2 год ПЕВНО (третій флаш > 7 200 с), а не в гіршому разі —
  #     Rails режиму шлюзу не знає (кеш-флаш великого кластера приходить раніше).
  #     `window` — скільки вікна ЛИШИЛОСЬ: у події, обробленої із запізненням, воно вже коротше.
  private_class_method def self.warn_if_not_guaranteed(actuators, window, alert)
    return if Downlink::PendingQueueService.reachable_within?(window)

    cadence_min = (Downlink::PendingQueueService::WORST_CASE_POLL_INTERVAL_S / 60.0).round
    actuators.each do |actuator|
      report_undeliverable(alert, actuator, "emergency_response_too_slow", per_event: true,
                           relevance_min: (window / 60.0).round, cadence_min: cadence_min)
    end
  end

  # Гучна відмова замість тихого невалідного рядка. Дедуп по ПАРІ
  # (`message_key`, `actuator_id`) — дзеркало `ActuatorSafetySweepWorker`: на кластері
  # кілька актуаторів, тож cluster-scoped guard глушив би сусідів, а дві РІЗНІ причини
  # на одному пристрої є двома різними фактами й обидва мусять бути видні.
  # `actuator_id` у тексті не інтерполюється — він тут ключ ідентичності, не вимір.
  # `per_event:` — для ФАКТІВ і ПОПЕРЕДЖЕНЬ однієї тривоги (протухання, «не гарантовано»):
  # дедуп ще й по ПОДІЇ, бо відмова за стелею — стан пристрою, а ці сліди — про подію, і
  # стоячий алерт першої пожежі глушив би другу (адверсарне рев'ю 2026-09-27). Подія — тривога
  # ПЛЮС її час: друга пожежа того самого дерева йде тим самим рядком (`fire_recurred`).
  private_class_method def self.report_undeliverable(alert, actuator, key, per_event: false, **measurements)
    dedup = { actuator_id: actuator.id }
    dedup = { **dedup, ews_alert_id: alert.id, occurred_at: alert.occurred_at.utc.iso8601 } if per_event
    record_undeliverable(alert, key, dedup: dedup,
                                     params: { uid: actuator.gateway.uid, name: actuator.name, endpoint: actuator.endpoint, **measurements })
  end

  # [ARCH.75] Не-дія цілого КРОКУ протоколу. Дедуп ключується на `device_type`, бо
  # актуатора, на який можна було б послатись, може не існувати взагалі — і саме це
  # й розводить два стани, які доти були одним мовчанням.
  #
  # ⚠️ `device_type` їде в `message_params` СИРИМ токеном, і причина СИЛЬНІША за «дому
  # назв немає» (дім зʼявився — `Actuator::DEVICE_TYPE_LABEL_SCOPE`, і UI на нього
  # переведено): тут значення є **ключем ІДЕНТИЧНОСТІ** — саме по ньому дедуплікується
  # алерт (`message_params ->> 'device_type'`), тож локалізована назва зробила б дедуп
  # залежним від мови процесу, який писав рядок. А підставити `I18n.t` у params не можна
  # й за загальним правилом: фраза застигла б мовою сервера, тоді як `EwsAlert#message`
  # рендериться в момент ПОКАЗУ. Отже людина бачить у цьому алерті технічний токен —
  # свідомий залишок, і його ціна названа: щоб зняти його, `EwsAlert#message` мусив би
  # вміти перекладати ТИПІЗОВАНІ параметри, а це зміна контракту моделі → ⚖️ в `00_07` I18N.1.
  private_class_method def self.report_step_unserved(alert, device_type, cluster_actuators)
    installed = cluster_actuators.select { _1.device_type == device_type }

    if installed.empty?
      record_undeliverable(alert, "emergency_response_no_actuator", dedup: { device_type: device_type }, params: {})
      return
    end

    # Причини рахуються НЕЗАЛЕЖНО й свідомо можуть перетинатись: пристрій у сервісі
    # за мовчазним шлюзом — це два факти про нього, а не половина одного, тож сума
    # лічильників має право перевищити `installed`. Формулювання ключа це поважає.
    record_undeliverable(
      alert, "emergency_response_all_unavailable",
      dedup: { device_type: device_type },
      params: { installed: installed.size,
                silent_gateway: installed.count { !_1.gateway.reachable? },
                out_of_service: installed.count { !fit?(_1) } }
    )
  end

  # [ARCH.59] Вікно кроку минуло, доки кадр чекав обробки. Свій ключ, бо наявні тут неправдиві: `too_slow` каже
  # «поставлено в чергу», `expired` — «протермінувався в черзі шлюзу», а наказу не було зовсім. Дедуп — тип пристрою і
  # ГОДИНА події: тривога народжується на кожне дерево, а крок на всіх один.
  private_class_method def self.report_step_too_late(alert, step, since)
    record_undeliverable(
      alert, "emergency_response_too_late",
      dedup: { device_type: step[:device_type], occurred_hour: alert.occurred_at.utc.strftime("%Y-%m-%dT%H") },
      params: { late_min: ((Time.current - since) / 60.0).round, relevance_min: step[:relevance].in_minutes.to_i }
    )
  end

  # Один писач на всі осі дедупу (актуатор ⊥ тип пристрою) — щоб rescue-межа,
  # куплена виміром нижче, існувала в ОДНОМУ екземплярі, а не копіювалась разом
  # із кожним новим родом не-дії.
  private_class_method def self.record_undeliverable(alert, key, dedup:, params:)
    EwsAlert.tell_once(alert.cluster_id) do
      next if undeliverable_alert_exists?(alert.cluster_id, key, dedup)

      EwsAlert.create!(
        cluster_id: alert.cluster_id,
        severity: :critical,
        alert_type: :emergency_response_undeliverable,
        message_key: key,
        message_params: { **dedup, **params }
      )
    end
  rescue StandardError => e
    # 🔴 `StandardError`, а НЕ `ActiveRecordError`, і межа тут виміряна: ERS біжить
    # ПОЗА транзакцією (`telemetry_unpacker_service` свідомо виніс `AlertDispatchService`
    # за неї), тож `EwsAlert.tell_once` виконує `after_create_commit` тривоги СИНХРОННО —
    # `AlertNotificationWorker.perform_async` і Turbo-броадкаст, тобто Redis. Блимання
    # Redis не є `ActiveRecordError`, отже вужчий rescue пропускав би виняток нагору
    # й забирав відповідь решти актуаторів — рівно те, що цей rescue обіцяє не
    # допустити, і саме тоді, коли Sidekiq під навантаженням пожежі.
    # ⊕ [ARCH.59 · лік 3] Збій Redis тут — уже після коміту: алерт існує, і його сповіщення дожене
    # `AlertNotificationSweepWorker`; лог називає обидва випадки, бо rescue їх не розрізняє.
    Rails.logger.error "🛑 [ARCH.75] Алерт про недоставну відповідь не створено або не поставлено в чергу: #{e.message}"
  end

  # Дедуп — набір полів, бо осі різні: `actuator_id` (відмова конкретному пристрою) ⊥
  # `device_type` (крок, який нема кому виконати) ⊥ `actuator_id` + `ews_alert_id` + `occurred_at` (факт чи
  # попередження ОДНІЄЇ події) ⊥ `device_type` + `occurred_hour` (крок, що спізнився). Імʼя кожного поля йде bind-параметром у сам оператор
  # `->>`, тож нова вісь не приносить ані другого запиту, ані склеєного SQL.
  # ⛔ Ключі `expired` і `unconfirmed` не зводити в один: крок, що протух цілком, кличе двічі, і це два різні речення —
  # «чи виконано, НЕВІДОМО» про виданий наказ і «НЕ виконано» про решту годин поливу чи про сирену нового вогню.
  private_class_method def self.undeliverable_alert_exists?(cluster_id, key, dedup)
    dedup.reduce(EwsAlert.unresolved.alert_type_emergency_response_undeliverable
                         .where(cluster_id: cluster_id, message_key: key)) do |scope, (field, value)|
      scope.where("message_params ->> ? = ?", field.to_s, value.to_s)
    end.exists?
  end

  # Розбиваємо загальну тривалість на частини по протокольній стелі одного наказу
  private_class_method def self.duration_chunks(total_duration)
    max = ActuatorCommand::MAX_DURATION_S
    return [ total_duration ] if total_duration <= max

    full_chunks = total_duration / max
    remainder = total_duration % max

    chunks = Array.new(full_chunks, max)
    chunks << remainder if remainder > 0
    chunks
  end
end
