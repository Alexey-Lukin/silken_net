# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

class AlertDispatchService
  # Fallback пороги (Hardware Truths), якщо в БД нічого не вказано
  DEFAULT_FIRE_TEMP_C = 60

  # [SEC.10]: Per-DID rate limiting для emergency/panic alert creation.
  # Захист від replay attack та injection forged panic packets.
  # Максимум MAX_ALERTS_PER_DID_PER_WINDOW критичних алертів від одного DID
  # за DID_RATE_LIMIT_WINDOW. Перевищення → лог + ігнорування.
  MAX_ALERTS_PER_DID_PER_WINDOW = 5
  DID_RATE_LIMIT_WINDOW = 1.minute

  # `fw_report_id_mask` — ширина contract-id на дроті ери запису (TelemetryUnpackerService): на CCM
  # це лише залишок за модулем 128, і алерт мусить так його й назвати (FW.65).
  # `received_at` — момент ПРИЙОМУ батча; без нього (bench/HIL) — «зараз».
  # [FW.2 · ARCH.35] `frame` — місце CCM-кадру в порядку пристрою, [епоха ключа, номер]; `overtaken` — новіший кадр дерева
  # вже прийнято, тож цей каже лише про минуле. ECB-кадр номера не має.
  def self.analyze_and_trigger!(telemetry_log, fw_report_id_mask: TelemetryLog::FW_REPORT_ID_MASK, received_at: nil,
                                frame: nil, overtaken: false)
    tree = telemetry_log.tree
    cluster = tree.cluster
    family = tree.tree_family

    # --- 0. АДАПТИВНІ ПОРОГИ (The Biome Adaptation) ---
    # Пожежа: беремо з кластера (біом), породи дерева або дефолт
    # [FIX]: Безпечний доступ до cluster. ⚠️ Доти тут стояло «(одиноке дерево)» — ⚖️
    # 2026-07-30 це ототожнення скасовано: одиноке дерево B2C має ВЛАСНИЙ кластер із
    # одного дерева, а не NULL. Гард лишається захистом на ще-nullable колонці.
    fire_limit = cluster&.custom_fire_threshold || family.fire_resistance_rating || DEFAULT_FIRE_TEMP_C

    # 0. [FW.59] ПРИЧИНА РЕБУТУ СОЛДАТА (CCM diag[7..5]) — пес, HardFault, live-lock у
    # low-power: завис або впав НАШ код. Причина — СТАН, що повторюється кожним кадром, а
    # Солдат штатно не ребутиться, тож алерт лише на ПЕРЕХОДІ (⚖️ 2026-10-10, врізка в 04_02):
    # на кожному кадрі він висів би місяцями після одного укусу пса. Питання до бази —
    # лише для кадру з причиною-збоєм. 🔴 Гілка стоїть ПЕРЕД `vm_error` свідомо: обидві
    # пишуть `firmware_fault`, тиша й дедуп у них спільні, а перехід ОДНОРАЗОВИЙ — проковтнутий
    # тишею від `vm_error` того ж кадру (OTA, що валить і mruby, і C-код), він не повторився б
    # ніколи, тоді як `vm_error` повторюється щокадру. Що відкритий `firmware_fault` дерева
    # ковтає перехід і так — ціна, названа у врізці 04_02.
    # [FW.2] Обігнаний кадр мовчить і тоді, коли той самий збій несе наступний за номером: про нього вже сказав той, хоч
    # вузол відтоді й полагодили.
    if telemetry_log.reset_fault? && telemetry_log.reset_cause_changed_since_previous_frame? &&
       !(overtaken && telemetry_log.newer_frames.pick(:reset_cause) == telemetry_log.reset_cause)
      create_and_dispatch_alert!(
        cluster: cluster, tree: tree,
        alert_type: :firmware_fault,
        message_key: "soldier_reset_fault",
        message_params: { did: tree.did, cause: telemetry_log.reset_cause }
      )
    end

    # 1. СОФТ-ЗБІЙ ПРОШИВКИ (wire status=3 = BIO_STATUS_VM_ERROR)
    # [SLASH-1] Раніше status=3 хибно читався «вандалізмом» (доказом провини, тобто
    # покаранням жертви OTA-бага). Насправді 0b11 пише лише
    # mruby-crash/OOM/unprovisioned. Фізичного tamper-каналу на дроті сьогодні немає:
    # PANIC_FLAG з HW.30 писача не має (гілка 2б нижче лише логує).
    # Сенсорна половина кадру (temp/vcap) виміряна ДО mruby і жива —
    # термоаналіз продовжуємо, зламаний лише Лоренц-статус.
    # ⛔ [FW.2] Стан прошивки (тут і у відкаті нижче) каже останній кадр: обігнаний знає лише те, що було до ремонту.
    # ⛔ Сейсмічної гілки тут НЕМАЄ: вердикт `seismic_anomaly`
    # демонтовано [ARCH.102] разом із вимірювачем — сейсмічного каналу
    # на дроті не існує (див. actuator.rb / cluster.rb).
    if telemetry_log.bio_status_vm_error? && !overtaken
      report_firmware_state!(tree, :firmware_fault, did: tree.did)
    end

    # 1б. [SEC.20] ВІДКАТ НА BASELINE (wire fw-report: reverted-біт) — вузол
    # стер биту OTA-версію (або не зміг її записати, або щойно прошитий заводом
    # у кластері з минулою кампанією) і знову здоровий, але жити їй більше не судилося:
    # anti-rollback приплив (0x15) спалив слот. Термінальний стан до re-issue
    # версії СТРОГО вищої за спалену (contract_id у звіті) — 03_06 §4.
    # Uniqueness-scope [tree_id, status] тримає один активний алерт на вузол,
    # доки телеметрія несе reverted (стан, не подія — кадр щоциклу) — як ДЕДУП
    # у `create_and_dispatch_alert!`, не як виняток. Раннього `return` тут свідомо
    # немає: стан прошивки не сміє глушити пожежну гілку нижче.
    if telemetry_log.firmware_report_reverted? && !overtaken
      # «re-issue лише вищою» — а вищою за ПОВНИЙ id, який дріт CCM не несе: голий залишок
      # («2» замість 130) штовхав би оператора випустити версію, яку anti-rollback 0x15 відкине.
      report_firmware_state!(tree, :firmware_reverted, did: tree.did,
                             burned_version: TelemetryLog.contract_id_label(telemetry_log.firmware_report_contract_id, fw_report_id_mask))
    end

    # ⛔ [FW.50 · ARCH.99] Вердикту «втрата живлення» з поля напруги тут немає: поле — мВ VDDA,
    # шини MCU, а живий MCU нижче ~1.8 В кадру не шле, тож гілка `voltage_mv < 100` стріляла
    # лише на нулі відмови АЦП, тобто виводила CRITICAL `power_loss` із невиміру. За LDO 3.3 В
    # шина про запас мовчить, крім холодного dropout, тож сигнал «мало енергії» — тиша
    # (`Tree.silent`). Питання порога повертається лише для прямої шини, разом із вибором
    # хімії — присудом, а не правкою тут (`03_01 §1.4`, `00_07` FW.50).

    # 2а. ПОЖЕЖА (Thermal) — температура вище біом-порога.
    # [АДАПТИВНО]: Поріг тепер залежить від біома
    # [ARCH.102] Температури, якої не міряли (NULL panic-рядка), вогонь не судить —
    # і саме тому panic-кадр доходить до свого лог-рядка нижче.
    if telemetry_log.temperature_c && telemetry_log.temperature_c >= fire_limit
      # Час ПРИЙОМУ, не обробки: батч, що перечекав відмову бази, інакше датував би вогонь годинами пізніше, а
      # протокол лічив би від тієї мітки свої вікна (`EwsAlert#occurred_at`).
      crossed_at = received_at || Time.current
      cooled = false
      # 🔴 [FW.2 · ARCH.35] Обігнаний гарячий кадр — вогонь часу обриву: людина мусить про нього дізнатись, а сирени він не
      # вмикає, якщо останній ВИМІР серед новіших уже холодний (кадр без температури вогню не гасить). Часу виміру кадр не
      # несе, та горіло не пізніше, ніж ліг НАЙРАНІШИЙ із новіших: за вершиною тривога, закрита між ними, оживала б, а
      # холодний кадр між двома вогнями випадав би. Після відмови бази власний прийом буває й раніший.
      if overtaken
        newer = telemetry_log.newer_frames
        last_measured = newer.where.not(temperature_c: nil)
                             .reorder(Arel.sql("#{TelemetryLog::FRAME_COUNTER_SQL} DESC")).pick(:temperature_c)
        cooled = last_measured.present? && last_measured < fire_limit
        crossed_at = [ crossed_at, newer.minimum(:created_at) ].compact.min
      end
      heat = { temperature_c: telemetry_log.temperature_c, fire_limit: fire_limit,
               crossed_at: crossed_at.utc.iso8601, frame: frame }.compact

      # Чи про цей вогонь уже сказано, на CCM видно з номера — ще ДО тиші типу й межі SEC.10: дубль ставив би тишу, і новий
      # вогонь, що їде тим самим бэклогом слідом, лишався б без листа й сирени. Обігнаний кадр не повторює і сказаного в
      # закритій тривозі; живий після закритої кличе нову.
      told = tree.ews_alerts.alert_type_fire_detected.latest_first.first if frame
      if told && (overtaken || told.status_active?) && !new_fire?(telemetry_log, told, heat)
        finish_fire_response!(told, heat) unless overtaken
        return
      end

      create_and_dispatch_alert!(
        cluster: cluster, tree: tree,
        alert_type: :fire_detected,
        message_key: cooled ? "fire_reported_late" : "fire_detected", message_params: heat,
        on_duplicate: -> { repeat_fire_alarm!(telemetry_log, heat, cooled: cooled) },
        respond: !cooled
      )
      return
    end

    # 2б. PANIC-КАДР — лише лог, алерту НЕМАЄ [HW.30, ⚖️ founder 2026-09-29].
    # Єдиним писачем PANIC_FLAG був TinyML-клас пилки на пʼєзо, а пʼєзо з Солдата
    # зрізано (`02_01 §6`): кадр із прапором тепер — аномалія прошивки або підробка,
    # не свідчення про ліс. `chainsaw_detected` лишився типом без писача (`HW.52`).
    # ⛔ Гілки на `bio_status_anomaly?` теж НЕМАЄ, і це не пропуск: status 2 — вердикт,
    # виведений із Z, а E.64 такі вердикти забороняє («Z = DCI-only», блок посухи
    # нижче). Акустика лише штовхала σ, тож без звуку anomaly — чистий хаос атрактора
    # (частку задають зерно й ρ(temp), не дерево); GP на ньому й так 0 за контрактом.
    # ⛔ Гілок на `acoustic_events` не заводити: з HW.30 байт завжди 0, а сентинел
    # часу 0xFE розпакувальник нейтралізує до 0 ще до цього сервісу.
    if telemetry_log.panic?
      Rails.logger.warn "⚠️ [HW.30] #{tree.did}: panic-кадр, хоча з HW.30 у Солдата немає писача паніки — " \
                        "аномалія прошивки (або підробка); алерт не піднято."
    end

    # 4. ⛔ ПОСУХИ З ПРИСТРІЙНОГО СТАТУСУ НЕМАЄ [FW.66 (Б), `03_04 §5.3`]. Гілку
    # `bio_status_stress?` → `severe_drought` знято: у ECB-ері stress — це z < 2.0
    # атрактора, тобто статус із нашого `K_seed`, і частота його росте з МОРОЗОМ (0.022 %
    # циклів за −25 °C), а не з посухою; у CCM-ері біти статусу несуть валідність виміру,
    # не біологію. Серверну Z-гілку (`attractor_destabilised`) знято ще раніше (E.64) з
    # тієї ж причини — Z здоровʼя не міряє (`05_05 §8.1`), тож не повертати жодну.
    # `severe_drought` лишився без авто-писача, як `chainsaw_detected`: `EmergencyResponseService`
    # (страхування й dClimate знято зрізом W3) чекає писача з прямих сигналів (sap/VPD,
    # `00_07` E.64). ⛔ Порожній екран означає «ніхто не міряв», НІКОЛИ «посухи немає»
    # (`00_01 §1.1`).
  end

  # Публічний метод для DCI-розбіжності з InsightGeneratorService. Окремий від
  # create_and_dispatch_alert!, бо розбіжність вимагає людської перевірки й не повинна
  # тригерити автоматичну EmergencyResponseService.
  # ⚖️ [SLASH-1, делеговано 2026-09-22] Ключ — СПОСТЕРЕЖЕННЯ, не вердикт: `05_05 §6`
  # прямо відмовляє самостійній divergence у статусі доведеного шахрайства (категорія C),
  # а ключ `fraud_telemetry_detected` друкував «ФРОД» на операторському екрані й віддавав
  # слово в API. ⛔ Legacy-ключ у локалях НЕ знімати: рендер читає `message_key` з даних
  # (`EwsAlert#message`), тож історичні рядки без нього впали б на `humanize`-фолбек —
  # тобто знову «Fraud telemetry detected». Він несе той самий чесний текст, писача не має.
  # Приймає ДАТУ, а не готовий рядок. Сигнатура «будь-який текст» була ширшою
  # за реальність (єдиний продовий викликач передавав фіксований шаблон із
  # датою) — і саме та ширина впускала прозу: сирий український рядок сідав
  # усередину локалізованої рамки, даючи «FRAUD: Виявлено фрод-телеметрію»
  # англійському глядачеві. Вузька сигнатура робить це неможливим за побудовою.
  # ⛔ [ARCH.121] Латентний інстанс того самого класу «дубль ⊥ помилка»: голий `create!`, тиша —
  # лише після створення, ключ `…:fraud` не знімає `clear_silence_filter!` (той чистить
  # `…:telemetry_divergence`), а кличуть метод усередині транзакції `InsightGeneratorService`.
  # Сьогодні інертний, бо `detect_fraud?` повертає false; повертаючи детекцію — перейди на
  # форму `create_and_dispatch_alert!` (SAVEPOINT + вузьке `:taken` + тиша й на дублі).
  def self.create_fraud_alert!(tree, target_date)
    cluster = tree.cluster
    silence_key = "ews_silence:#{tree.id}:fraud"
    return if Rails.cache.exist?(silence_key)

    alert = EwsAlert.create!(
      cluster: cluster, tree: tree, severity: :critical,
      alert_type: :telemetry_divergence,
      message_key: "telemetry_divergence_detected", message_params: { target_date: target_date.to_s }
    )

    Rails.cache.write(silence_key, true, expires_in: 30.minutes)
    Rails.logger.warn "⚠️ [DCI DIVERGENCE] #{tree.did}: стан пристрою ≠ сервера за #{target_date} (сигнал, не вирок)"

    # [A-1 FIX: Transactional Outbox — Wiki 04_02 §2 AlertDispatchService]
    # AlertNotificationWorker.perform_async видалено.
    # EwsAlert.after_create_commit :dispatch_notifications! вже безпечно ставить job
    # у чергу ПІСЛЯ commit транзакції. Явний виклик тут був:
    # 1) Дублюючим (подвійний enqueue)
    # 2) Небезпечним при виклику з InsightGeneratorService#perform (всередині transaction)
    alert
  end

  # Стан прошивки повторюється кожним кадром, доки її не замінять, тож тривогу, яку людина закрила, наступний кадр вертає
  # за добу, а не одразу: інакше закриття кластера, що відкотився, коштувало б листа на кожне дерево. Параметри — частина
  # питання: друга спалена версія за ту ж добу — вже новина. ⛔ Перехід ребуту сюди не водити: він одноразовий.
  private_class_method def self.report_firmware_state!(tree, state, **params)
    return if tree.ews_alerts.where(message_key: state).closed_by_person_lately.exists?([ "message_params @> ?", params.to_json ])

    create_and_dispatch_alert!(cluster: tree.cluster, tree: tree, alert_type: state, message_key: state.to_s, message_params: params)
  end

  # `message_key` + `message_params` замість готового рядка: алерт народжується
  # у воркері, де локалі глядача не існує, тож фраза мусить збиратись у момент
  # показу (дім механізму — `EwsAlert#message`, ключі — `alerts.messages.*`).
  # `on_duplicate` — що зробити, коли активна тривога цього типу вже стоїть, а тиші немає. `respond` — чи кликати
  # аварійний протокол; кроки, яких не кликали, лишаються за наступним живим кадром.
  private_class_method def self.create_and_dispatch_alert!(cluster:, tree:, alert_type:, message_key:, message_params: {},
                                                           on_duplicate: nil, respond: true)
    # --- ⚡ [ОПТИМІЗАЦІЯ]: SILENCE FILTER ---
    # Rails.cache замість SQL .exists?, щоб не "вбити" Postgres на кожній тривозі.
    # ⚠️ Прод-стор тут Solid Cache (PostgreSQL), НЕ Redis — заголовок казав інакше.
    silence_key = "ews_silence:#{tree.id}:#{alert_type}"
    return if Rails.cache.exist?(silence_key)

    # --- 🛡️ [SEC.10]: Per-DID Rate Limiting ---
    # Захист від replay/injection атак: не більше MAX_ALERTS_PER_DID_PER_WINDOW
    # критичних алертів від одного DID за DID_RATE_LIMIT_WINDOW.
    # Зловмисник може replay-ити panic packets → множинні false alarms.
    # Time-bucketed key: автоматично скидається кожну хвилину.
    # Note: Read/write has a small race window, acceptable because:
    # (1) alert dispatch is typically serial within telemetry processing,
    # (2) per-type silence filter (5 min) provides additional protection.
    # ⚠️ [FW.66] Метод створює лише КРИТИЧНІ алерти, і тримає це його сигнатура, не гард:
    # з посухою пішов останній некритичний писач сервісу, тож гілка «не критичний» була б
    # станом, якого ніхто не створює (backend #76). Повертаючи некритичний тип — поверни
    # параметр `severity:` разом із гардами per-DID ліміту й інвалідації кешу прогнозу.
    time_bucket = Time.current.to_i / DID_RATE_LIMIT_WINDOW.to_i
    rate_key = "ews_did_rate:#{tree.did}:#{time_bucket}"
    current_count = (Rails.cache.read(rate_key) || 0).to_i

    if current_count >= MAX_ALERTS_PER_DID_PER_WINDOW
      Rails.logger.warn "🛡️ [SEC.10] Per-DID rate limit exceeded for #{tree.did}: " \
                        "#{current_count}/#{MAX_ALERTS_PER_DID_PER_WINDOW} critical alerts in #{DID_RATE_LIMIT_WINDOW}. " \
                        "Suppressed: #{alert_type}"
      return
    end

    Rails.cache.write(rate_key, current_count + 1, expires_in: DID_RATE_LIMIT_WINDOW * 2)

    # 🔴 ДЕДУП ⊥ ПОМИЛКА. Тиша — лише швидкий шлях; «один активний алерт типу на вузол»
    # тримає uniqueness (`[tree_id, status]` + частковий unique-index). Кадр стану, що
    # прийшов після тиші при ще активному алерті, — дубль, не збій: доти `create!` кидав
    # тут `RecordInvalid` на КОЖНОМУ такому кадрі, а виняток виносив із розпакувальника
    # кредит уже закоміченого рядка. Форма — прецедент `EwsAlert.escalate_field_audit!`:
    # SAVEPOINT (ковтання `RecordNotUnique` не отруїть транзакцію викликача) + вузьке
    # `:taken`. Rescue обіймає лише `create!`: `RecordNotUnique` з побічних дій нижче — не дедуп.
    alert = nil
    begin
      EwsAlert.transaction(requires_new: true) do
        # Блок `create!` віддає запис ДО збереження — після збою колбека його інакше нізвідки взяти.
        EwsAlert.create!(
          cluster: cluster, tree: tree, severity: :critical,
          alert_type: alert_type, message_key: message_key, message_params: message_params
        ) { |record| alert = record }
      end
    rescue ActiveRecord::RecordNotUnique
      alert = nil
    rescue ActiveRecord::RecordInvalid => e
      raise unless e.record.errors.of_kind?(:alert_type, :taken)

      alert = nil
    rescue StandardError => e
      # `persisted?` коміту не доводить: обрив на COMMIT лишає його істинним (Rails мітить транзакцію невалідною, стану
      # запису не відкочує), а тривога, якої в базі немає, ставила б свій тип на тишу. Тож питаємо саму базу.
      raise unless alert&.persisted? && EwsAlert.exists?(alert.id)

      # 🔴 [ARCH.75] Рядок закомічено — впав КОЛБЕК після нього (постановка сповіщення ходить у Redis). ⛔ Не
      # перекидати: наступний кадр уже дубль, тож аварійної відповіді не замовив би ніхто, доки тривогу не
      # закриє людина, а гілки нижче за викликачем (стан прошивки стоїть ПЕРЕД пожежею) кадр не побачив би
      # зовсім. Саме сповіщення дожене `AlertNotificationSweepWorker` за міткою `notification_pending`.
      Rails.logger.error "🛑 [EWS ALERT] #{alert_type} | #{tree.did}: колбек після коміту впав (#{e.class}: #{e.message}) — " \
                         "тривога активна, відповідь іде далі, сповіщення дожене свіп."
      SilkenNet::SentryReport.capture(e, extra: { did: tree.did })
    end

    if alert.nil?
      Rails.logger.info "🔕 [EWS DEDUP] #{alert_type} | #{tree.did}: активний алерт цього типу вже є — дубль не створюємо."
      unfinished = on_duplicate&.call == :unfinished
    else
      Rails.logger.warn "🚨 [EWS ALERT] #{alert_type} | #{tree.did}"

      if defined?(EmergencyResponseService)
        EmergencyResponseService.call(alert) if respond
        unfinished = EmergencyResponseService.unfinished?(alert)
      end
    end

    # Тиша типу — на 5 хвилин, і на дублі теж: без неї кожен наступний кадр стану знову бився б об uniqueness.
    # 🔴 Стає вона останньою і лише тоді, коли кроків не лишилось. Поставлена до протоколу, вона ховала б тривогу без сирени
    # від повтору батча, обірваного між ними (ECB-кадр номера не має, тож інших дверей туди немає), а незроблений крок — від
    # свіжого кадру. Тривогу, яку людина тим часом закрила, вона не стереже: дерево, що горить далі, мусить підняти нову.
    still_open = tree.ews_alerts.status_active.exists?(alert_type: alert_type)
    Rails.cache.write(silence_key, true, expires_in: 5.minutes) if still_open && !unfinished

    # [A-1 FIX: Transactional Outbox — Wiki 04_02 §2 AlertDispatchService]
    # AlertNotificationWorker.perform_async видалено.
    # EwsAlert.after_create_commit :dispatch_notifications! вже безпечно ставить job
    # у чергу ПІСЛЯ commit транзакції. Явний виклик тут був:
    # 1) Дублюючим (подвійний enqueue)
    # 2) Небезпечним при виклику з TelemetryUnpackerService#commit_telemetry (всередині transaction)
  end

  # 🔴 Пожежа — подія, а не стан: липнева тривога, яку взяли й не закрили, ковтала серпневий вогонь на тому ж дереві —
  # ні листа, ні сирени, ні сліду вище за info. Другого рядка бути не може (один активний на вузол), а закрити старий —
  # справа людини, тож рядок каже про НОВИЙ перетин, а протокол і сповіщення йдуть удруге. Безперервне горіння — дубль.
  # Взяв стару тривогу один, а горить удруге — виконавця знімаємо: нову ще не взяв ніхто.
  # ⚠️ Ціна: капсула, що коливається довкола порога, кличе на кожному перетині — рівно як і без відкритої тривоги.
  # @return [Symbol, nil] `:unfinished`, коли кроки протоколу ще лишились
  private_class_method def self.repeat_fire_alarm!(telemetry_log, heat, cooled:)
    alert = telemetry_log.tree.ews_alerts.status_active.find_by(alert_type: :fire_detected) # один активний — індекс бази
    return if alert.nil?

    # Судимо й пишемо під замком: два кадри з різних батчів інакше обидва оголосили б той самий новий вогонь.
    new_fire = alert.with_lock do
      next false unless new_fire?(telemetry_log, alert, heat)

      # Спершу запис, далі дії: обірваний лист дожене свіп за міткою `notification_pending`, обірваний протокол — повтор
      # батча чи наступний гарячий кадр, бо зроблені кроки тривога памʼятає сама (`EwsAlert#answered_steps`).
      alert.update!(message_key: cooled ? "fire_reported_late" : "fire_recurred",
                    notification_pending: true, assigned_to_id: nil, assigned_at: nil,
                    message_params: { **heat, announced_at: Time.current.utc.iso8601(6) })
    end

    if new_fire
      Rails.logger.warn "🔥 [EWS ALERT] fire_detected | #{telemetry_log.tree.did}: новий перетин порога при незакритій тривозі " \
                        "##{alert.id} — #{cooled ? 'звістка спізнилась, йде лише сповіщення' : 'протокол і сповіщення йдуть удруге'}."
      EmergencyResponseService.call(alert) unless cooled
      alert.dispatch_notifications!
    elsif !cooled
      finish_fire_response!(alert, heat)
    end

    :unfinished if EmergencyResponseService.unfinished?(alert)
  end

  # Той самий вогонь, але горить він ЗАРАЗ. Крок, що спізнився (кадр перечекав відмову бази) чи обірвався на півдорозі,
  # добирає цей кадр — від власного прийому. Доти він читався дублем, і сирени не було до кінця горіння. Кадр, старший за
  # саму тривогу, вікна не вкорочує.
  private_class_method def self.finish_fire_response!(alert, heat)
    EmergencyResponseService.call(alert, since: [ Time.zone.iso8601(heat[:crossed_at]), alert.occurred_at ].max)
  end

  # Чи каже цей кадр про вогонь, про який ще не сказано. `told` — остання тривога, з бази: кадр, з яким її оголосили, лежить
  # у параметрах. Кадр, старший за той, — про вогонь, сказаний разом із ним; новіший судять кадри МІЖ ними. Інша епоха
  # ключа лічить спочатку, тож там, як і на ECB, судить вставка. Закрита тривога відповідає лише за те, що горіло до закриття.
  private_class_method def self.new_fire?(telemetry_log, told, heat)
    told_frame = told.message_params["frame"]
    crossed_at = Time.zone.iso8601(heat[:crossed_at])
    if told_frame && heat[:frame]
      return false if (told_frame <=> heat[:frame]) >= 0

      by_number = { since_frame: told_frame.last, burned_by: crossed_at } if told_frame.first == heat[:frame].first
    end
    return true if told.resolved_at && told.resolved_at < crossed_at

    telemetry_log.heat_interrupted_since?(told.announced_at, heat[:fire_limit], burning_since: told.occurred_at, **by_number)
  end
end
