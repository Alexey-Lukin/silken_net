# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

class GatewayTelemetryLog < ApplicationRecord
  # PostgreSQL PK is composite (id, created_at) for declarative partitioning,
  # but Rails should use id alone for lookups, dom_id, and associations —
  # otherwise record.id returns [id, created_at] (дзеркало TelemetryLog).
  self.primary_key = "id"

  # --- КОНСТАНТИ ПОРОГІВ (Single Source of Truth) ---
  LOW_BATTERY_THRESHOLD     = 3300  # mV: нижче цього — виснаження батареї/сонячної панелі
  # ⚠️ Підставу не звірено: модем тримає −40…+85 °C, а межа батареї, BMS і Victron — +60 °C
  # (docs/02_05 §4а.1); поріг судить той датчик, що поїде дротом, а його ще немає (00_07 HW.16).
  OVERHEAT_THRESHOLD        = 65    # °C
  LOW_SIGNAL_THRESHOLD      = 5     # CSQ: нижче 5 — ризик втрати батчів телеметрії
  # SSOT — docs/02_05 §4а.5: −20 °C — межа розряду КОМІРКИ. Заводський поріг
  # розряду кандидатів BMS JBD-класу (−20 ± 3…5 °C; SP04S028A — −10) на
  # теплому краю допуску гасить Королеву вже при −15…−17 °C — тоді ❄️ на
  # −20 не доходить; поріг BMS перепрограмовується (00_07 HW.16).
  # Плакування графіту — ризик ЗАРЯДУ при T < 0 °C (§4а.1), не розряду.
  # Hardware: DS18B20+ поз. 23 + відсічка заряду поз. 24 (гілку не обрано) — HW.16.
  LOW_TEMPERATURE_THRESHOLD = -20   # °C: нижче — ризик відмови LiFePO4 / brownout
  # [ARCH.54] Стільки провалених flush-розмов ЗА ДОБУ = LTE/Starlink деградує системно (`failed_flushes_last_day`).
  # ⛔ Не сума за аптайм: лічильник прошивки лише росте, тож один простій тримав би його за порогом до ребута. ⛔ І не
  # приріст між двома пульсами: по провалу прошивка подвоює паузу до 16 хв, тож десять поспіль — це півтори години
  # тиші, про яку вже сказав сторож Королеви, а втрата кожного другого флашу такого приросту не дає ніколи.
  COAP_FAIL_ALERT_THRESHOLD = 10
  # Лічильник прошивки (`g_coap_fail_count`, u8) йде по колу, а не стає на стелі: Королева живе без ребута місяцями.
  COAP_FAIL_COUNTER_SPAN = 256

  # [ARCH.54] health_flags бітфілд (wire-дім: queen_attest.h QATT_HFLAG_*)
  HFLAG_CCM_ERA      = 0x01
  HFLAG_RING         = 0x02
  # [FW.2 гейт (а)] Wire-видимість atomic-cutover'а: Королева бачила
  # 16B-легасі-телеметрію (непрошиті Солдати поруч) / DID=0 CCM-спуфи.
  HFLAG_LEGACY_DROPS = 0x04
  HFLAG_CCM_SPOOF    = 0x08
  # bit4 (0x10) — бронь SEC.21 (canary-trip), НЕ читається тут свідомо.
  # [FW.59] Причина ребута Королеви — старші ТРИ біти того ж байта.
  HFLAG_RESET_SHIFT  = 5
  HFLAG_RESET_MASK   = 0xE0
  # Коди й кошик збоїв — `ResetCause` (спільні з причиною Солдата, wire-дім reset_cause.h).

  # --- ЗВ'ЯЗКИ ---
  # Зв'язок через UID дозволяє зберігати логіку ідентифікації заліза
  # навіть якщо записи в базі будуть перенесені або архівуватися.
  belongs_to :gateway, foreign_key: :queen_uid, primary_key: :uid

  # --- ВАЛІДАЦІЇ ---
  # [KENOSIS TITAN]: Валідації видалено з hot path.
  # На масштабі тисяч шлюзів (пакет кожні 5-10 хв) дані перевіряються
  # в GatewayTelemetryWorker.valid_gateway_stats? до створення запису.
  # ActiveRecord валідації на кожному INSERT (зокрема при insert_all) — зайві цикли CPU.

  # --- СКОУПИ ---
  # [ARCH.54] Пульс v2 напруги/температури НЕ несе (напруга — без ADC-тракту,
  # температура — без датчика; DS18B20 по 1-Wire, HW.16) —
  # battery/thermal-скоупи лишаються для ери залізного тракту (nil-рядки
  # ці WHERE природно відсіюють), джерело даних сьогодні = health-блок.
  scope :recent, -> { order(created_at: :desc) }
  scope :critical_battery, -> { where("voltage_mv < ?", LOW_BATTERY_THRESHOLD) }
  scope :overheated, -> { where("temperature_c > ?", OVERHEAT_THRESHOLD) }
  scope :freezing, -> { where("temperature_c < ?", LOW_TEMPERATURE_THRESHOLD) }
  scope :weak_signal, -> { where("cellular_signal_csq < ? AND cellular_signal_csq != 99", LOW_SIGNAL_THRESHOLD) }

  # [PERF.1 (а)] «Останній пульс на КОЖЕН шлюз набору» — і форма тут ІНША, ніж у
  # дзеркального `TelemetryLog.latest_per_tree`, попри дослівно те саме питання.
  #
  # 🔴 Виміряно EXPLAIN'ом, а не виведено з прецеденту: `DISTINCT ON` дає `Unique`
  # над ТИМ САМИМ `Sort` над `Append` по всіх партиціях, тобто скану не скорочує
  # взагалі. Його виграш у дзеркальному випадку був у КІЛЬКОСТІ запитів (N→1), а
  # сторінка шлюзів уже робила ОДИН запит — преload `has_one`; отже там лишалась
  # би сама економія Ruby-обʼєктів. LATERAL натомість дає `Limit` → `Merge Append`
  # → `Index Scan Backward`, тобто планувальник спиняється РАНО на індексі
  # `(queen_uid, created_at)`, який уже стоїть на кожній партиції.
  #
  # ⚠️ Часової межі НЕМА свідомо: питання звучить «останній, хоч би коли він був»,
  # тож будь-яке вікно змінило б ВІДПОВІДЬ — довго мовчазна Королева віддала б
  # порожньо замість останнього відомого стану. Це та сама пастка, на якій PERF.1
  # уже спіткнувся з `2.months` у `previous_lorenz_state_for`.
  #
  # ⚠️ Порожній набір перевірено окремо: `unnest(ARRAY[]::character varying[])`
  # віддає нуль рядків і НЕ кидає, тож ранній `return` тут про вартість, не про
  # безпеку.
  def self.latest_per_gateway(uids)
    return {} if uids.blank?

    find_by_sql(sanitize_sql_array([ <<~SQL, uids ])).index_by(&:queen_uid)
      SELECT l.*
      FROM unnest(ARRAY[?]::character varying[]) AS g(uid)
      JOIN LATERAL (
        SELECT * FROM gateway_telemetry_logs t
        WHERE t.queen_uid = g.uid
        ORDER BY t.created_at DESC
        LIMIT 1
      ) l ON TRUE
    SQL
  end

  # --- МЕТОДИ (Health Intelligence) ---

  # Допоміжний метод для дашборду (переведення CSQ у відсотки)
  # [ARCH.84] 🔴 `99` — це «unknown» за 3GPP (канон `04_01` про `cellular_signal_csq`),
  # а не нульовий сигнал: доти обидва стани віддавали **0**, тобто «модем на звʼязку,
  # якість нульова» замість «модем не відповів». Сусідній `signal_dbm` від початку
  # робив ПРАВИЛЬНО (`nil` на 99/nil) — і саме він мертвий, тоді як брехливий читали
  # два екрани. Тепер обидва методи відповідають на «немає даних» однаково.
  def signal_quality_percentage
    return nil if cellular_signal_csq == 99 || cellular_signal_csq.nil?
    ((cellular_signal_csq / 31.0) * 100.0).round(1)
  end

  # [НОВЕ]: Перерахунок CSQ у dBm (стандарт 3GPP)
  # Формула: RSSI (dBm) = 2 * CSQ - 113
  # Результат від -113 dBm (гранична чутливість) до -51 dBm (ідеальний сигнал)
  def signal_dbm
    return nil if cellular_signal_csq == 99 || cellular_signal_csq.nil?
    (2 * cellular_signal_csq) - 113
  end

  # [ARCH.54] Прапорці ери з пульсу (wire: queen_attest.h)
  def ccm_era?  = health_flags.to_i.anybits?(HFLAG_CCM_ERA)
  def ring_mounted? = health_flags.to_i.anybits?(HFLAG_RING)
  # [FW.2 гейт (а)] Cutover-вікно: поруч дихають непрошиті Солдати / спуфи
  def legacy_drops_seen? = health_flags.to_i.anybits?(HFLAG_LEGACY_DROPS)
  def ccm_spoof_seen?    = health_flags.to_i.anybits?(HFLAG_CCM_SPOOF)

  # [FW.59] Чому Королева перевтілилась цього аптайму. Причина стала на весь
  # boot, тож повторюється КОЖНИМ пульсом — читач бере останній рядок, а не
  # полює за першим після ребута (той цілком міг не доїхати).
  def reset_cause
    ResetCause.from_code((health_flags.to_i & HFLAG_RESET_MASK) >> HFLAG_RESET_SHIFT)
  end

  # Збій ПРОШИВКИ, а не штатний/зовнішній ребут — vendor-attributable.
  def reset_fault? = ResetCause.fault?(reset_cause)

  # [НОВЕ]: Швидка перевірка на критичний стан заліза
  # Використовується GatewayTelemetryWorker для ініціації EwsAlert.
  # Nil-safe: пульс v2 не несе напруги/температури (nil = «не виміряно»,
  # НЕ «нуль») — кожен критерій перевіряє власне поле незалежно.
  # ⛔ Лише те, що каже ОДИН рядок. Лічильник провалів і причина ребуту стоять увесь boot, тож
  # рядок не знає, чи це сталося щойно, — їх судять проти попередніх пульсів (методи нижче).
  def critical_fault?
    (voltage_mv.present? && voltage_mv < LOW_BATTERY_THRESHOLD) ||
      (temperature_c.present? && temperature_c > OVERHEAT_THRESHOLD) ||
      (temperature_c.present? && temperature_c < LOW_TEMPERATURE_THRESHOLD) ||
      (cellular_signal_csq.present? && cellular_signal_csq != 99 &&
        cellular_signal_csq < LOW_SIGNAL_THRESHOLD)
  end

  # Провалені flush-розмови за останню добу — ті, що видно: сума приростів між сусідніми пульсами, а на новому boot
  # лічильник пішов від нуля. Перший пульс доби — точка відліку: за який час набігло те, що він приніс, невідомо, хіба
  # що його boot сам молодший за добу.
  def failed_flushes_last_day
    first = pulses_of_the_day.first
    seen_from_zero = first.booted_at > created_at - 1.day ? first.failures : 0

    seen_from_zero + pulses_of_the_day.each_cons(2).sum do |earlier, later|
      later.booted_since?(earlier) ? later.failures : new_failures(earlier, later)
    end
  end

  # Канал ожив: ціла доба під наглядом, а провалів менше за пів порога. ⛔ Не «жодного»: один зрив на добу тримав би
  # тривогу відкритою без кінця, і наступна деградація лягла б під неї без листа. ⛔ І не раніше за добу: нуль через
  # двадцять хвилин після ребута чи години мовчанки не спростовує нічого.
  # Ребут нагляду не обриває, коли попередній boot замовк щойно; довша тиша перед ним — провали, яких не бачив ніхто.
  # 🔴 Доти будь-який boot, молодший за добу, відмовляв — і Королева, що ребутиться щодня, тривоги не позбувалась ніколи.
  def uplink_recovered?
    return false if coap_fail_count.nil?

    unseen = pulses_of_the_day.each_cons(2).map { |earlier, later| later.booted_at - earlier.at }.max || 0
    watched_all_day? && unseen <= Gateway::LIVENESS_WINDOW_S && failed_flushes_last_day < COAP_FAIL_ALERT_THRESHOLD / 2
  end

  # Антена ожила: ціла доба під наглядом, і кожен її пульс приніс виміряний сигнал не нижче порога. ⛔ Не один добрий
  # пульс — такий дає й квола антена. Невимір (модем не відповів · 99 — «невідомо» за 3GPP) не спростовує нічого.
  def signal_recovered?
    watched_all_day? && pulses_of_the_day.all? { |pulse| pulse.csq && pulse.csq != 99 && pulse.csq >= LOW_SIGNAL_THRESHOLD }
  end

  # Пульс, оброблений не за порядком, про «зараз» не каже: новіший уже в базі.
  def newest?
    self.class.where(queen_uid: queen_uid).where("created_at > ?", created_at).none?
  end

  # Королева стартувала ПІСЛЯ попереднього пульсу. Порівняти аптайми замало: крешлуп, що встигає один пульс на boot,
  # щоразу приносить той самий. Інша причина — інший boot і без годинника: вона стала на весь boot.
  def booted_since?(previous)
    previous.nil? || reset_cause != previous.reset_cause || pulse.booted_since?(previous.pulse)
  end

  # [FW.59] Пес чи HardFault поклали вузол ПІСЛЯ попереднього пульсу. Сама причина стоїть увесь boot,
  # тож без переходу закрита людиною тривога верталась би кожним пульсом.
  def reset_fault_since?(previous) = reset_fault? && booted_since?(previous)

  protected

  def pulse = Pulse.new(at: created_at, uptime_min: uptime_min.to_i, failures: coap_fail_count.to_i, csq: cellular_signal_csq)

  private

  Pulse = Data.define(:at, :uptime_min, :failures, :csq) do
    def booted_at = at - uptime_min.minutes

    # Аптайм їде цілими хвилинами вниз, тож порахований старт пізніший за справжній на час до хвилини, і пульс із першої
    # хвилини життя опинявся «до старту» власного boot — рівно стільки йому й допуску. Старшим він не потрібен: їхній
    # власний вік більший за хвилину. ⚠️ Ціна: ребут із тією самою причиною менш ніж за хвилину після такого пульсу
    # здебільшого читається тим самим життям. У швидкому крешлупі це буденність, бо перший флаш чекає щонайбільше хвилину
    # джиттера: тривога, яку людина закрила посеред нього, вертається не з кожним укусом, а за лічені хвилини.
    def booted_since?(earlier) = booted_at > earlier.at + (earlier.uptime_min.zero? ? 1.minute : 0)
  end
  private_constant :Pulse

  # Приріст за одним boot, по колу. Понад пів кола — не приріст, а пульс не за порядком: стільки флашів за добу не
  # буває, бо після провалу Королева чекає до 16 хвилин.
  def new_failures(earlier, later)
    step = (later.failures - earlier.failures) % COAP_FAIL_COUNTER_SPAN
    step < COAP_FAIL_COUNTER_SPAN / 2 ? step : 0
  end

  # Доба видна від самого початку: перший її пульс прийшов не пізніше за вікно живості.
  def watched_all_day?
    pulses_of_the_day.first.at <= created_at - 1.day + Gateway::LIVENESS_WINDOW_S.seconds
  end

  # Пульси доби за порядком подій, останній — цей самий.
  def pulses_of_the_day
    @pulses_of_the_day ||= self.class.where(queen_uid: queen_uid, created_at: (created_at - 1.day)...created_at)
                               .order(:created_at).pluck(:created_at, :uptime_min, :coap_fail_count, :cellular_signal_csq)
                               .map { |at, uptime, failures, csq| Pulse.new(at:, uptime_min: uptime.to_i, failures: failures.to_i, csq:) }
                               .push(pulse)
  end
end
