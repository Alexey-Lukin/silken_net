# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

class EwsAlert < ApplicationRecord
  include AASM

  # --- ЗВ'ЯЗКИ ---
  # [FIX]: cluster optional — дерево може бути без кластера (одиноке дерево / тестова інсталяція)
  belongs_to :cluster, optional: true
  belongs_to :tree, optional: true
  belongs_to :resolver, class_name: "User", foreign_key: "resolved_by", optional: true
  # [E.20] «Хто зараз на гачку» ⊥ `resolver` («хто закрив»). Дві РІЗНІ ролі в часі:
  # доти схема вміла записати лише другу, тож питання адресата було структурно
  # невиразним — `escalate_field_audit!` мав дванадцять продюсерів і жодного
  # споживача, що призначає або виконує.
  belongs_to :assignee, class_name: "User", foreign_key: "assigned_to_id", optional: true

  # --- СТАТУСИ ТА РІВНІ ---
  # [СИНХРОНІЗОВАНО]: prefix: true гарантує виклики status_active? та status_resolved?
  enum :status, { active: 0, resolved: 1, ignored: 2 }, prefix: true
  enum :severity, { low: 0, medium: 1, critical: 2 }, prefix: true

  enum :alert_type, {
    severe_drought: 0,    # Гідрологічний стрес
    # ⛔ 1, 2 і 4 ЗАРЕЗЕРВОВАНІ — не бери їх під новий тип: значення enum'а лягає в
    # колонку, тож переприсвоєння мовчки перейменує історичні рядки. Номер 2 зарезервовано —
    # W2 (`vandalism_breach`, «Розкриття корпусу»: писачем був лише консольний рецепт
    # ескалації, знятий зі слешингом 2026-12-03). Майбутній апаратний tamper-сигнал (HW.52)
    # приходить ВЛАСНИМ типом зі звіркою з ремонтом (`02_01 §6`).
    fire_detected: 3,     # Пожежа
    system_fault: 5,      # Поломка шлюзу/актуатора/сенсора
    # ⛔ [E.64-сиблінг, ⚖️ founder 2026-09-05] `entropy_anomaly` — ІСТОРИЧНИЙ ТИП.
    # Писача (`ClusterEntropyAnalyzerWorker` + `SilkenNet::EntropyCalculatorService` +
    # погодинний cron) ЗНЯТО ЦІЛКОМ; значення лишається ЛИШЕ щоб архівні рядки
    # рендерились — `#message` нижче є РЕНДЕРОМ, тож ключ `entropy_pre_stress` живий
    # у чотирьох локалях із тієї ж підстави, а не як запрошення.
    #
    # ⛔ НЕ БРАТИ його під новий кластерний детектор і не відроджувати механізм.
    # Він рахував ентропію Шеннона по Z-розподілу кластера й стверджував: «здоровий
    # ліс дає різноманітні Z, лісовий стрес їх гомогенізує». ВИМІРЯНО ПРОДОВИМИ
    # КЛАСАМИ (`SeedDerivation.initial_state` → `Attractor.calculate_z_from_state` →
    # `EntropyCalculatorService`; N=200 дерев, R=500 повторів):
    #   · ліс із НУЛЬОВОЮ біологічною різницею (ідентичні temp/acoustic, різні
    #     `K_seed`) дає H = 0.9077 ± 0.0106, 0/500 нижче порога 0.65 — тобто
    #     канонічна «здорова смуга 0.75–0.95» відтворюється самим лише КРИПТОШУМОМ
    #     ЗЕРЕН, які ми ж і призначили. Детектор міряв нас, не ліс;
    #   · канонічний синхронізований стрес (38 °C на всіх) дає H = 0.7004 ± 0.0312 і
    #     перетинає поріг лише у 5.8 % — промах у 94 % НА ВЛАСНОМУ сценарії; а те
    #     падіння, що є, іде через ρ(temp), тобто це `temperature_c`, вже наявна
    #     ПРЯМИМ стовпцем, перерахована через 250 ітерацій Лоренца й біни Шеннона
    #     (data-processing inequality — той самий присуд, що `05_05 §8.1`);
    #   · звичайна нестресова мікрокліматична різниця фальш-тригерить у 1.8 %;
    #   · саме лише тепле продовження траєкторії (48 циклів) зсуває базову лінію на
    #     −0.033 без ЖОДНОЇ зміни світу — поріг неявно припускав невідому
    #     «розігрітість» популяції, тобто був неоголошеним вільним параметром.
    # ⚠️ Запасний ужиток теж ВИМІРЯНО й ВІДКИНУТО: як детектор дубльованих зерен
    # ловить повну колізію в 29 % (розкид H 0.066–0.927), часткову — 0/500; а причину
    # й так стереже прямий UID/DID-гард на прошиванні (`03_06 §5`).
    #
    # 🔑 ЦІНА НАЗВАНА ВГОЛОС: кластерного передстресового сигналу БІЛЬШЕ НЕМАЄ —
    # ні алерту, ні gauge, ні панелі Grafana. Порожньо тут означає «ніхто не міряв»,
    # НІКОЛИ «стресу немає» (`00_01 §1.1` — тиша, оголошена процвітанням). Свідчення
    # не втрачено: `z_value` лежить у телеметрії й у Merkle-листі, тож будь-яку
    # кластерну статистику можна перерахувати по всій історії.
    # ⛔ Новий кластерний передстресовий детектор заводь ВЛАСНИМ типом і лише на
    # ПРЯМОМУ вимірі (sap-flow / VPD / ґрунтова волога — `00_07` E.64), ніколи на
    # похідній від Z: Z є DCI-печаткою, і вердикту про здоровʼя з неї не виводять.
    entropy_anomaly: 6,   # ⛔ ІСТОРИЧНИЙ — писача знято 2026-09-05, див. блок ↑
    # [SLASH-1] Аудит на місці — причина невизначена: дерево чи флот замовкли (no-data
    # blackout). Свідомо ОКРЕМИЙ від system_fault (поломка заліза/зв'язку), щоб дедуп не
    # конфлатив сигнали (gap-D).
    # «Тиша замовклого дерева — теж його голос» — ескалюємо слухати, не караємо наосліп.
    field_audit: 7,
    # [ARCH.54 Шар 0] Rails сам помітив тишу шлюзу (dead-man switch,
    # GatewayStalenessSweepWorker): last_seen_at прострочив sleep-інтервал з
    # люфтом → кластер осліп. ОКРЕМИЙ від
    # system_fault (там Королева ДОПОВІЛА про свій збій; тут вона МОВЧИТЬ —
    # протилежні сигнали для тріажу лісника).
    queen_offline: 8,
    # [ARCH.34 Шар 2] Королева САМА кричить через Helium LoRaWAN, що втратила
    # всі власні uplink'и (Starlink/LTE + Q2Q) — телеметрія буферизується у
    # Flash-ринг, потрібна ескалація (виїзд). Дзеркальний до queen_offline:
    # там мовчання, тут — крик через чужі hotspot'и (06_08 §1.2 L3).
    queen_uplink_lost: 9,
    # Підозра вирубки. ⛔ Писача-Солдата НЕМАЄ з HW.30 (⚖️ founder 2026-09-29, `02_01 §6`):
    # пʼєзо зрізано, а Z-похідну anomaly-гілку знято тим самим проходом (її забороняє E.64). Можливий
    # майбутній писач — прилад HW.52. Значення 10 не звільняти: історичні рядки
    # рендеряться через `alerts.messages.chainsaw_detected*` (див. `#message`).
    chainsaw_detected: 10,
    # [SLASH-1] Софт-збій прошивки пристрою. Vendor-attributable, ops-тріаж (re-flash /
    # OTA), НЕ біо-сигнал, НЕ збій звʼязку (вузол ЖИВИЙ — радіо працює) і НЕ вина оператора.
    # ПИСАЧІВ ТРИ, і в них різне залізо під однаковою атрибуцією:
    #   · Soldier — wire status=3 (BIO_STATUS_VM_ERROR: mruby-crash / VM-OOM /
    #     unprovisioned; зламаний лише mruby, радіо працює);
    #   · [FW.59] Soldier — ПЕРЕХІД причини ребуту в CCM diag[7..5] у збій (IWDG / WWDG /
    #     HardFault / нелегальний low-power; ключ `soldier_reset_fault`) — лише на переході,
    #     бо причина повторюється щокадру (⚖️ 2026-10-10, врізка в 04_02);
    #   · [FW.59] Queen — причина ребута в health-flags пульсу є збоєм прошивки
    #     (IWDG / WWDG / HardFault / нелегальний low-power), тобто завис або впав
    #     наш C-код. Свідомо СЮДИ, а не в `hardware_fault`/`system_fault`: обидва
    #     ті кошики приписали б наш програмний баг залізу (див. actuator_stuck нижче).
    firmware_fault: 11,
    # [SEC.20] Auto-fallback стався: вузол стер биту OTA-версію і біжить embedded
    # baseline (wire fw-report: reverted-біт). ОКРЕМИЙ від firmware_fault —
    # той транзієнтний (vm_error щоцикл, гасне сам), цей ТЕРМІНАЛЬНИЙ: вихід
    # лише через re-issue OTA з версією СТРОГО вищою за спалену (anti-rollback
    # приплив 0x15 не воскрешає стару — 03_06 §4 bump-інваріант). Різні
    # ops-дії = різні типи. Класифікація дзеркалить firmware_fault: vendor-attributable.
    firmware_reverted: 12,
    # [SEC.21] Спрацювала стек-канарка (__stack_chk_fail → reset → 0x57):
    # переписаний кадр стека на attacker-reachable парсері = потенційна
    # СПРОБА експлойту, але НЕ фізичний tamper корпусу і не comms (вузол живий);
    # виїзд не лікує софт-атаку (тріаж = security-ревізія + Field-Audit
    # ескалація вручну). Trust L0-observational (ECB без MIC) — подія
    # ніколи не рухає money-path.
    firmware_canary_trip: 13,
    # [ARCH.58] Rails загубив слід власної команди: актуатор числиться active
    # довше за вікно своєї найновішої команди (втрачена scheduled-джоба Reset,
    # крах між комітом луни та плануванням, вичерпані ретраї). Носій СВІДОМО
    # новий, бо обидва «очевидні» кандидати хибні: `system_fault` приписав би
    # наш збій залізу шлюза чи актуатора, а cluster-level `field_audit` входить
    # у `dark_cluster_ids` і осліпив би per-tree dead-man switch на весь кластер
    # (06_08 §1.3). Класифікація — дзеркало firmware_fault: vendor-attributable
    # (радіо живе). Машинного resolve НЕМА
    # свідомо: фізичний стан пристрою нам невідомий, тож закрити алерт може
    # лише людина, що подивилась на залізо.
    actuator_stuck: 14,
    # [ARCH.75] Аварійна фізична відповідь НЕ БУЛА ВІДПРАВЛЕНА (понад стелю пристрою; шлюз на
    # обслуговуванні — ⚖️ founder 2026-09-27, — несправний чи мовчазний) або поставлена в чергу
    # без гарантії вчасної доставки (⚖️ founder 2026-09-27, FW.64 — best-effort, попередження
    # після запису й по кожній тривозі окремо). Усі причини — `04_02 §7`, серед них:
    # або протокол просить тривалість понад фізичну стелю актуатора
    # (`Actuator#can_sustain?`), або каденс опитування шлюза довший за вікно
    # релевантності відповіді (`Downlink::PendingQueueService.reachable_within?` —
    # каденс береться з константи-дзеркала прошивки, не з конфіг-колонки шлюза),
    # а з FW.64 — ще й ФАКТ: записаний наказ протермінувався в черзі шлюзу — не
    # дочекавшись видачі (`emergency_response_expired`) або виданим без echo
    # (`emergency_response_unconfirmed`). Це ЄДИНИЙ алерт, який свідчить про НЕ-дію:
    # відмовлених команд не створено взагалі (протухлі — записані) — раніше на їх
    # місці лягали невалідні рядки, що не вміли навіть померти, і мовчали.
    # Носій СВІДОМО новий, а не `system_fault` — з тієї ж причини, що в
    # `actuator_stuck` вище: тип свідчить про НАШУ не-дію, не про поломку заліза.
    # Класифікація — дзеркало `actuator_stuck`: vendor-attributable.
    # Машинного resolve НЕМА: закриває людина — коли причину усунуто (стеля пристрою,
    # каденс, шлюз) або присудом, що така відповідь на цьому залізі неможлива.
    emergency_response_undeliverable: 15,
    # ⛔ 16 ЗАРЕЗЕРВОВАНО — W2 (`slash_dispatch_failed`, писачем був лише сервіс спалення;
    # знято зрізом 2026-12-03). Причина та сама, що для 1, 2 і 4 вище.

    # [SLASH-1, 2026-09-04] КЛАС «збій каналу, не приписуваний операторові» —
    # сьогодні два ключі: деградований uplink (лічильник провалених flush-розмов)
    # і слабкий CSQ. Ім'я КЛАСОВЕ навмисно: перша редакція назвала тип за ПОДІЄЮ
    # (`gateway_uplink_degraded`), і щойно до нього долучився другий ключ, ім'я
    # стало вужчим за зміст — та сама вада, за яку `fraud_*` не пішло в тип 19.
    # Вирізано з кошика `system_fault`, і підстава ТУТ НОВА порівняно з двома
    # попередніми виносами (`actuator_stuck` · `emergency_response_undeliverable`):
    # ті вирізали тому, що винуватцем була ПЛАТФОРМА, а цей — тому, що винуватця
    # встановити НЕМОЖЛИВО: пускач є лічильник провалених flush-розмов
    # Королеви (`coap_fail`, `queen_attest.h`), а він за побудовою не розрізняє, чий
    # бік упав — наш CoAP-ендпоінт чи бекхол оператора. Отже дискримінатор «ХТО
    # ПОРОДИВ подію» має третю відповідь — НЕВІДОМО, — і тип несе її чесно, а не
    # приписує залізу шлюза.
    comms_fault: 17,

    # [SLASH-1 2026-09-04] ⚖️ ФОРМА решти розколу: один тип на КЛАС АТРИБУЦІЇ,
    # а не на подію. `message_key` лишається носієм ПОДІЇ (перегрів ⊥ промерзання
    # ⊥ відмова актуатора; втрата живлення писача не має з FW.50), `alert_type` несе те, що читають
    # предикати — ХТО ПОРОДИВ. Тип-на-ключ дав би стільки ж дискримінації за
    # більшу ціну, тож обрано родину. Сюди входять залізні відмови, чиє джерело
    # НАШЕ (енергетика вузла, корпус, актуатор) або невизначене (перегрів може
    # бути й вибором місця монтажу) — обидва боки падають однаково: не оператор.
    # Дзеркало `firmware_fault` на залізній осі.
    # ⚠️ `hardware_decay` (DeviceCalibration) свідомо ЛИШЕНО в `system_fault`:
    # переносити його означало б чіпати модель без потреби.
    hardware_fault: 18,

    # [SLASH-1 2026-09-04] DCI-розбіжність device-Z ⊥ server-Z. Вирізано з кошика
    # `system_fault`, і підставу дав САМ КАНОН, не новий аналіз: 05_05 §6 називає
    # дві причини divergence — whole-block replay (атакер) і розбіжність версій
    # прошивки після OTA (НАША). Отже це не поломка заліза й не сигнал звʼязку, а
    # виїзд лісника її не лікує — лік є розслідуванням, як у `firmware_fault`.
    # ⚠️ Ім'я ТИПУ навмисно описує СПОСТЕРЕЖЕННЯ, а не вердикт: канон відмовляє
    # divergence у статусі доведеного шахрайства, тож `fraud_*` у типі стверджував
    # би те, що §6 заперечує. `message_key` лишено як є — він клієнт-видимий і
    # його правка є окремим питанням.
    telemetry_divergence: 19
  }, prefix: true

  # [SLASH-1 2026-09-04] ОПЕРАЦІЙНА родина «шлюз потребує уваги» — One-Home, бо
  # кошик `system_fault` розколюється за АТРИБУЦІЄЮ і далі (05_05 §6), а читачі
  # цієї осі про атрибуцію нічого не знають. 🔴 Підстава заведена ЗНАХІДКОЮ, не
  # наперед: перший же розкол тихо звузив `Gateway#system_fault?`,
  # який питає зовсім інше — «чи їхати патрульному». Один токен, два домени:
  # типи розводять події за ТИМ, ХТО ЇХ ПОРОДИВ, а ops-вісь — за тим, чи вони
  # видимі. Розколюючи тип далі, додай його СЮДИ тим самим комітом.
  # ⚠️ Виміряно того ж дня: у `Gateway#system_fault?` нуль викликачів поза власною
  # спекою, тож звуження живого ефекту не мало — доля самого предиката (зняти чи
  # дротувати) лишається окремим питанням, і ця константа її не вирішує.
  # [FW.59 2026-09-08] `firmware_fault` дописано, бо шлюзовий писач тепер його
  # виробляє (ребут Королеви через пса / HardFault) — гейт другого дому
  # (`alert_type_family_parity_spec`) упіймав розходження тим самим проходом.
  # ⚠️ Разом із ним читач звужено до **cluster-level** (`tree_id: nil`): без
  # цього тип, який масово пише СОЛДАТСЬКИЙ тракт (`vm_error` per-tree), почав би
  # оголошувати Королеву несправною за чужий збій. Конфлат існував і доти
  # (tree-scoped `system_fault`), але цей крок зробив би його дорожчим на
  # порядок — тож межа стоїть тим самим комітом, що й розширення.
  GATEWAY_FAULT_TYPES = %i[system_fault comms_fault hardware_fault firmware_fault].freeze

  # Пара «кластер осліп»: Королева мовчить (ми помітили) або кричить без uplink'а (Helium-SOS). Спростовує обидві
  # один факт — вона знову в ефірі, — тож резолвер, глушник тиші дерев і запис обслуговування читають цей дім.
  COMMS_SILENCE_TYPES = %i[queen_offline queen_uplink_lost].freeze

  # Ті самі тривоги про ОДНУ Королеву: пара кластер + `uid`, бо сусідка по кластеру — інше свідчення [ARCH.54].
  def self.comms_silence_of(gateway)
    where(cluster_id: gateway.cluster_id, alert_type: COMMS_SILENCE_TYPES).where("message_params ->> 'uid' = ?", gateway.uid)
  end

  # Закрила людина, а кінця мовчанки рядок ще не несе. Один дім на того, хто такі рядки шукає (`Gateway.declared_silent`),
  # і того, хто їх дописує: ширший пошук «повертав» би Королеву кожним батчем без кінця.
  def self.closed_without_end(param) = where.not(resolved_by: nil).where("message_params -> ? IS NULL", param)

  # Дописує кінець мовчанки на рядки, які закрила людина: `returned_at` — озвалась сама Королева, `cluster_heard_at` —
  # кластер почув хтось інший. Сам рядок цього вже не скаже, а сторож дерев лічив би їм тишу за час, коли їх не було кому
  # чути. Раз на рядок: пізніший голос кінчає вже іншу мовчанку.
  def self.silence_ended!(param, moment)
    closed_without_end(param)
      .update_all([ "message_params = message_params || jsonb_build_object(?::text, ?::text)", param, moment.utc.iso8601 ])
  end

  # =========================================================================
  # ЖИТТЄВИЙ ЦИКЛ ТРИВОГИ (AASM State Machine)
  # =========================================================================
  aasm column: :status, enum: true, whiny_persistence: true do
    state :active, initial: true
    state :resolved
    state :ignored

    event :mark_resolved do
      transitions from: :active, to: :resolved
    end

    event :ignore do
      transitions from: :active, to: :ignored
    end

    # Мітки закриття йдуть разом із ним: свіпи тиші читають `resolved_at`/`resolved_by` як «людина вже
    # відповіла». Чим і коли закривали, памʼятає `resolution_log`.
    event :reopen do
      before { self.resolved_at = self.resolver = nil }
      transitions from: [ :resolved, :ignored ], to: :active
    end
  end

  # --- ВАЛІДАЦІЇ ---
  # `message_key`, а не `message`: після зняття колонки `message` — це рендер,
  # тож валідація на ньому гнала б I18n-лукап на кожен save заради того самого
  # висновку. Несе присутність саме ключ.
  validates :severity, :alert_type, :message_key, presence: true

  # [STORM PROTECTION]: Захист від каскадних дублікатів.
  # Якщо один кластер накриває задимлення, сотні дерев згенерують fire_detected.
  # Ця валідація гарантує лише одну активну тривогу на [tree_id, alert_type].
  # Підкріплено частковим унікальним індексом на рівні БД (див. міграцію).
  validates :alert_type,
            uniqueness: { scope: [ :tree_id, :status ], message: "вже є активним для цього вузла" },
            if: -> { tree_id.present? && status_active? }

  # --- ПРОЗА АЛЕРТА: ключ + параметри, рендер у момент ПОКАЗУ ---
  # Алерти народжуються у воркерах, де локалі глядача не існує. Готовий рядок,
  # записаний там, замерзав однією мовою назавжди. Тому в БД лежить те, що від
  # мови НЕ залежить: який інцидент (`message_key`) і які числа виміряно
  # (`message_params`), а фраза збирається щоразу під того, хто дивиться.
  MESSAGE_SCOPE = "alerts.messages"

  # [I18N.1] Сирий enum усередині перекладеної фрази лікується не міткою в БД
  # (заморозила б локаль продюсера), а конверсією на межі показу: параметр несе
  # ВИМІР, мітку збирає читач у локалі глядача (присуд 2026-08-20). Новий
  # named-параметр із label-домом додається сюди рядком.
  PARAM_LABEL_RESOLVERS = {
    # [FW.50] Королева шле `vcap_mv = 0` як «не виміряно» (ADC батареї в неї немає) —
    # нуль мВ друкувати не можна: живий шлюз ним бути не може, тож це невимір.
    vcap_mv: ->(value) { value.to_i.positive? ? "#{value} mV" : I18n.t("ui.measurement.not_measured") }
  }.freeze

  # Перевизначення читача, а не окремий метод — щоб УСІ наявні читачі
  # (`Alerts::Row`, мейлер, `TextFormatter`, API) дістали локалізацію без
  # правок, і щоб `validates :message, presence: true` вище працювала для
  # обох шляхів сама: вона читає саме цей метод, а не колонку.
  #
  # ⛔ [E.64 ⚖️ 2026-09-05] `alerts.messages.attractor_destabilised` — ключ БЕЗ
  # живого писача, і його НЕ МОЖНА видаляти. Серверну Z-гілку знято, тож нових
  # рядків із цим `message_key` не зʼявиться — але історичні продові рядки
  # рендеряться САМЕ тут, і без ключа втратять текст назавжди (рендер ⊥ колонка).
  # 🔴 Носій стоїть у Ruby СВІДОМО: `i18n-tasks normalize` зʼїдає коментарі з YAML
  # (виміряно — заборона, вписана в чотири локалі, зникла з першим же прогоном),
  # а `i18n-tasks unused` тепер числить цей ключ мертвим і віддасть його
  # `remove-unused`. ⛔ **Те саме, і вже НЕ в майбутньому часі, для
  # `alerts.messages.entropy_pre_stress`:** його писача (`ClusterEntropyAnalyzerWorker`)
  # знято 2026-09-05 разом з усім трактом `entropy_anomaly`, тож обидва ключі тепер
  # в ОДНАКОВОМУ стані — живі в чотирьох локалях, мертві в очах `i18n-tasks`,
  # незамінні для архівних рядків. Заборона на видалення накриває обидва.
  # ⛔ [HW.30 ⚖️ 2026-09-29] Той самий стан — у `alerts.messages.chainsaw_detected` і
  # `alerts.messages.chainsaw_detected_panic`: писача знято разом із гілкою пилки
  # (`AlertDispatchService`), а історичні рядки рендеряться саме через них. Не видаляти.
  # ⛔ [FW.66 (Б)] Так само `alerts.messages.hydrological_stress`: пристрійний status-гейт
  # посухи знято (`AlertDispatchService`), тип `severe_drought` лишився без авто-писача.
  # ⛔ [FW.50] Так само `alerts.messages.power_loss`: гілку знято (її єдиним пускачем був нуль
  # відмови АЦП), а рядки з нею лишали panic-кадри з vcap = 0 до гарда SLASH-1. Не видаляти.
  # ⛔ [W3] Так само `alerts.messages.{non_fire_peril, obscured_critical_fire}` і
  # `alerts.resolutions.{non_fire_peril, obscured_critical_fire, orbital_exhausted}`: писача
  # (dClimate) знято зрізом W3 2026-12-02, а до гейта 2026-09-05 він біг — `non_fire_peril`
  # ставився ДО HTTP на кожну `severe_drought`/`chainsaw_detected`, `obscured_critical_fire` —
  # на кожну критичну пожежу, бо мертвий хост давав `RequestError` → `:obscured_by_clouds`,
  # `orbital_exhausted` — після вичерпаних ретраїв. Не видаляти. Ключі `insurance_*` пішли з
  # механізмом за межею нижче: kill-switch оракула засіяний `false`, тож за кодом і сідами
  # рядків із ними бути не могло (БД не міряно — межа за прецедентом `lorenz_band_*`).
  # **Ключ рендера переживає свій механізм — це не борг, а память.**
  # ⊥ Межа: правило несе ІСТОРИЧНИЙ рядок. Ключі, чий писач не міг писати НІКОЛИ, знімають
  # разом із механізмом — так пішли `lorenz_band_not_applied` / `lorenz_band_applied` [FW.66]:
  # видачу смуги FW.8 стеріг ENV-гейт, якого не ставила жодна деплой-поверхня, тож рядків
  # із цими ключами не існує.
  # ⊥ Друга межа [W2, DOC-T.131, 2026-12-03] — БАЗИ З ДАНИМИ немає: ключі вироку й спалення
  # (`slash_frozen_*`, `slash_evasion_*`, `burn_failure*`), `cluster_data_blackout`,
  # `cluster_small_sample_degradation`, `field_audit_escalated_c_to_a` і значення `alert_type`
  # 2/16 знято разом із механізмом, хоча їхні писачі писати МОГЛИ: production не деплоївся, а
  # canopy на підйомі перезасівають (шапка `RemoveW2TreeStatusChangedAt`), тож історичного
  # рядка, який вони рендерили б, узятися нізвідки. ⛔ На базі з даними ця межа не діє — там
  # правило вище: ключ лишити, значення енуму — історичним, як `entropy_anomaly`.
  # Та сама межа [W1, 2026-12-04]: ключі детектора обсягу мінту (`mint_volume_anomaly`,
  # `mint_volume_recovered`, `mint_volume_detector_disabled`) і резолвер параметра
  # `token_type` пішли разом із мінтом.
  def message
    return nil if message_key.blank?

    I18n.t(
      "#{MESSAGE_SCOPE}.#{message_key}",
      **resolve_param_labels(message_params.to_h.symbolize_keys),
      default: message_key.to_s.humanize
    )
  end

  # Троттлінг WebSocket-трансляцій: не частіше ніж раз на N секунд,
  # щоб уникнути "шторму" повідомлень при масових інцидентах.
  # --- КОЛБЕКИ (Zero-Lag Awareness) ---
  # [INF.26] Лічильник створених тривог — ОДИН дім на застосунок, а не один із 25
  # сайтів створення. Доти інкремент стояв у `DclimateVerificationWorker` ще й під
  # `if result`, тобто «Total EWS alerts» рахував лише ту підмножину, що пройшла
  # супутникову верифікацію — недолік на порядок під іменем «total».
  # ⚠️ Колбек, а не `after_create`: рахуємо те, що справді осіло в БД (rollback не
  # має інкрементувати), тим самим правилом, що й сусіди нижче.
  after_create_commit :count_created_alert

  # 🔴 [UI.11] Бейдж «Threat Alerts» кешується на хвилину, і TTL там був ПРОКСІ
  # для «щось змінилось» — тимчасом момент зміни ми знаємо ТОЧНО: створення
  # алерту й перехід у `resolved`. Присуд власника 2026-08-14 — гасити кеш на
  # ЗАПИСІ, не за часом: бейдж стає точним, а кількість COUNT-запитів НЕ росте
  # (кеш живе рівно доки число чинне, а не фіксовані 60 с).
  #
  # ⚠️ Класична пастка «механізм ⊥ його пускач»: пускач у нас БУВ, а ми
  # полінгували. Звуження TTL до 5 с дало б у 12 разів більше запитів і все одно
  # лишалось би полінгом, тобто наближенням замість факту.
  #
  # `after_commit`, не `after_save`: гасити кеш до COMMIT означало б вікно, у
  # якому наступний рендер прогріє його СТАРИМ числом із незавершеної транзакції.
  #
  # 🔴 **Імена методів РІЗНІ навмисно, і це не стиль.** Перша редакція мала
  # `after_create_commit :bust…` + `after_update_commit :bust…` — ОДИН і той
  # самий метод двічі. Rails дедуплікує колбеки за парою (kind, filter), тож
  # замість двох записів лишається ОДИН: друга реєстрація ЗАМІЩАЄ першу
  # (`duplicates?` → `delete_if` перед вставкою; `after_commit` за
  # `load_defaults 8.1` вставляється `prepend`-ом), тож виживає лише
  # `update`-половина з власною умовою, а `create` зникає — і ніщо про це не
  # попереджає: `_commit_callbacks` показує колбек присутнім. Виміряно пробою:
  # після `create` значення в кеші лишалось попереднім (backend-гоча #42).
  #
  # ⚠️ [ARCH.59 · лік 3] Блок стоїть ДО `dispatch_notifications!` навмисно: за `load_defaults 8.1`
  # after_commit-колбеки біжать у порядку оголошення, а постановка ходить у Redis і на його збої
  # обриває решту ланцюга. Кеш бейджа — Solid Cache (Postgres) і без TTL, тож пропущене гасіння
  # тримало б бейдж на тривогу меншим до наступної події організації; свіп доганяє лише лист.
  after_commit :bust_org_alert_count_cache, on: :create
  after_commit :bust_alert_count_on_status_change, on: :update

  # Сакральна асинхронність: сповіщення летять лише після COMMIT
  after_create_commit :dispatch_notifications!

  # Real-time: новий алерт з'являється у стрічці кластера миттєво
  after_create_commit :broadcast_new_alert

  # Real-time broadcast: оновлюємо дашборди всіх операторів при будь-яких змінах алерту
  after_update_commit :broadcast_alert_update

  # --- СКОУПИ ---
  scope :unresolved, -> { status_active }
  scope :critical, -> { severity_critical.unresolved }
  # SQL-двійник `#announced_at`: ним сортують і ріжуть УСІ списки тривог, а друкують вони `#occurred_at`. За народженням
  # рядка новий вогонь, що живе в рядку старої тривоги, стояв би під її датою; за часом події кадр, що перечекав відмову
  # бази, ліг би під усе, записане відтоді, — і стеля списку зрізала б пожежу, якої ще ніхто не бачив.
  # Вираз — той самий, що в індексу `index_ews_alerts_on_announced_at`: інакше трьом рядкам стрічки сортується вся історія.
  scope :latest_first, -> { order(Arel.sql("COALESCE(ews_alerts.announced_at, ews_alerts.created_at) DESC, ews_alerts.id DESC")) }

  # Закриті саме цим записом обслуговування. Судить ОСТАННІЙ запис журналу: тривога, яку відтоді закрила
  # людина, — вже її. Межа часу — під індекс `resolved_at`.
  scope :closed_by_maintenance, ->(record) {
    status_resolved.where(resolved_at: record.created_at..).where(
      "resolution_log -> -1 ->> 'key' = 'maintenance_restored' AND " \
      "resolution_log -> -1 -> 'params' ->> 'record_id' = ?", record.id.to_s
    )
  }

  # Закрила людина менш ніж добу тому. СТАНУ закриття не міняє (тиша, квола антена, відкочена прошивка), тож його писач
  # питає це поруч із відкритою тривогою: без паузи наступний прохід, пульс чи кадр вертав би її — новим листом і без
  # виконавця. ⛔ Подій (пожежа, укус пса) сюди не водити: друга за добу зникла б мовчки.
  # ⚠️ Доба — вибір машини (2026-12-24), не присуд founder-а (`06_08 §1.3`).
  # Без імені буває й людське закриття — записом, який правив ще хтось; його виказує ключ у журналі.
  REMINDER_INTERVAL = 24.hours
  scope :closed_by_person_lately, ->(now = Time.current) {
    where(resolved_at: (now - REMINDER_INTERVAL)..)
      .where("ews_alerts.resolved_by IS NOT NULL OR ews_alerts.resolution_log -> -1 ->> 'key' = 'maintenance_restored'")
  }

  # [ARCH.110] РЕЄСТР причин cluster-level Field-Audit, розділений ОДНИМ питанням:
  # чи цей алерт СТВЕРДЖУЄ, що кластера не чути.
  #
  # Дискримінатор несе `message_key`, а не власний `alert_type` (⚖️ 2026-08-25):
  # причини вже розрізнені ключем у КОЖНОГО продюсера.
  #
  # 🔴 Реєстр мусить лишатись ПОВНИМ: `TreeStalenessSweepWorker#dark_cluster_ids`
  # глушить per-tree dead-man switch саме за `SILENCE_ASSERTING_KEYS`, тож новий
  # некласифікований ключ тихо випав би з обох списків — і зламав би глушник у той
  # бік, якого ніхто не помітить. Повноту стереже
  # `spec/quality/cluster_field_audit_key_registry_spec.rb`.
  #
  # ⊕ [ARCH.123] Порожня з «П4 — договір NaaS» Р2 (⚖️ founder 2026-12-20): `global_blackout`
  # знято разом із писачем. Гілку лишено для названого наступного продюсера — детектора
  # кластера без виміряних кадрів (нога `00_07` SILENCE-1, пускач — перший радіо-кадр з поля).
  SILENCE_ASSERTING_KEYS = [].freeze

  # Ключі, що про чутність кластера НЕ кажуть нічого (вердикт утримано, зовнішня
  # перешкода), тож глушити ними dead-man switch означало б гасити тишу чужою причиною.
  # Сьогодні cluster-level продюсера такого роду немає (ключі вердикту слешингу пішли
  # зрізом W2 2026-12-03); половина лишається порожньою, щоб новий продюсер мав куди
  # стати повз глушник — гейт реєстру пропонує саме ці дві.
  VERDICT_HELD_KEYS = [].freeze

  CLUSTER_FIELD_AUDIT_KEYS = (SILENCE_ASSERTING_KEYS + VERDICT_HELD_KEYS).freeze

  # [SLASH-1] One-Home Field-Audit ескалації, два скоупи за dedup-ключем:
  #   • cluster-level (tree: nil) — (cluster_id, :field_audit, :active, tree_id NULL,
  #     message_key): щоденні crons при тривалому блекауті плодили б дубль щодоби —
  #     той самий продюсер дедуплікується власним ключем і далі. 🔴 [ARCH.110]
  #     `message_key` у ключі СВІДОМО: без нього продюсер, що прийшов другим,
  #     діставав `nil`, а виклик-сайти на `nil` не реагують за побудовою — тобто
  #     справжній blackout після іншої причини не був би записаний НІДЕ. Різні
  #     причини — різні дії людини.
  #   • per-tree ([SILENCE-1], tree: задано) — dedup тримають модельна валідація
  #     (scope [tree_id, status]) + частковий unique-index (..._unique_active_per_tree);
  #     індекси взаємовиключні (tree_id IS NULL ⊥ IS NOT NULL) → скоупи співіснують:
  #     cluster-blackout і per-tree тиша — різні сигнали, не дедупляться між собою.
  # Resolve відкриває наступну. Race-safety = часткові unique-index'и.
  # Повертає алерт або nil (dedup-skip) — виклик-сайти на nil НЕ реагують
  # (аудит-виїзд спільний, контекст лишається у їхніх логах).
  def self.escalate_field_audit!(cluster:, message_key:, message_params: {}, tree: nil)
    existing = tree ? active_tree_field_audit_for(tree) : active_cluster_field_audit_for(cluster, message_key)
    if existing
      Rails.logger.info "🔍 [SLASH-1] Field-Audit по #{tree ? "дереву #{tree.did}" : "кластеру ##{cluster.id}"} вже активний (##{existing.id}) — дубль не створюємо."
      return nil
    end

    # SAVEPOINT обов'язковий: викликач може тримати ВІДКРИТУ транзакцію
    # (інстанс, що купив правило, — `ParametricInsurance#arm_candidate!`: trigger! +
    # ескалація атомарно; знято зрізом W3 2026-12-02, а гарантія про викликача цьому
    # методу не належить, тож savepoint лишається). Без
    # requires_new програна unique-гонка отруює зовнішню транзакцію на рівні PG —
    # Ruby-rescue її не лікує, імпліцитний COMMIT тихо стає ROLLBACK і trigger!
    # зникає без жодного ексепшена.
    transaction(requires_new: true) do
      create!(cluster: cluster, tree: tree, severity: :critical, alert_type: :field_audit,
              message_key: message_key, message_params: message_params)
    end
  rescue ActiveRecord::RecordNotUnique
    Rails.logger.info "🔍 [SLASH-1] Field-Audit dedup-гонку по #{tree ? "дереву #{tree.did}" : "кластеру ##{cluster.id}"} програно — активна ескалація вже існує."
    nil
  rescue ActiveRecord::RecordInvalid => e
    # [SILENCE-1] Другий гоночний шлях tree-гілки: дубль ЗАКОМІТИВСЯ між pre-check'ом
    # і create! → його ловить модельна uniqueness-валідація (RecordInvalid, не index).
    # Cluster-гілка цього шляху не має (валідація скоуплена tree_id.present?). Ловимо
    # ВУЗЬКО (лише :taken) — інший invalid = справжній баг, летить гучно.
    raise unless tree && e.record.errors.of_kind?(:alert_type, :taken)

    Rails.logger.info "🔍 [SLASH-1] Field-Audit dedup-гонку по дереву #{tree.did} програно (модельна валідація) — активна ескалація вже існує."
    nil
  end

  TELL_ONCE_LOCK_NS = 827_549_842 # сусід `AuditLog::CHAIN_LOCK_NS`: advisory-ключі в базі спільні

  # [ARCH.75] «Чи вже сказано?» і сам запис — одним ходом. Без замка потік, що спитав між питанням і записом сусіда, казав
  # те саме вдруге: друга критична тривога й другий лист. Потрібен там, де вісь дедупу лежить у `message_params` і
  # унікального індексу немає; питання став усередину блока. Замок — на кластер, до кінця транзакції.
  def self.tell_once(cluster_id)
    transaction do
      connection.execute("SELECT pg_advisory_xact_lock(#{TELL_ONCE_LOCK_NS}, #{cluster_id.to_i})")
      yield
    end
  end

  # Виокремлено з escalate_field_audit! (тестований шов гонки: спек стабить nil
  # при реальному дублі в БД → форсує RecordNotUnique з індексу).
  def self.active_cluster_field_audit_for(cluster, message_key)
    cluster.ews_alerts.critical.alert_type_field_audit
           .where(tree_id: nil, message_key: message_key).first
  end

  # [SILENCE-1] Per-tree дзеркало ↑. Предикат = ТОЧНО модельна валідація
  # (status_active, БЕЗ severity-фільтра) — щоб create! ніколи не бився об
  # uniqueness-валідацію повз RecordNotUnique-rescue.
  def self.active_tree_field_audit_for(tree)
    tree.ews_alerts.status_active.alert_type_field_audit.first
  end

  # One-Home алерту «газ оракульного гаманця нижче порогу». Ідентичність — ПАРА
  # (мережа, підписант) у `message_params`, ніколи рендерений текст: різні підписанти
  # порожніють незалежно, тож ні дедуп, ні одужання не сміють бути ширшими за пару.
  # Продюсер — семплер якоря (`EthereumAnchorSamplerWorker`, пара ethereum/anchor); грошовий
  # монітор із парами мінтера знято зрізом W1, а ключ пари лишився — під наступного підписанта.
  ORACLE_BALANCE_LOW_KEY = "oracle_balance_low"

  # Піднімає алерт, якщо для пари ще не висить активний. Повертає алерт або nil (дубль).
  def self.oracle_balance_low!(network:, signer:, **params)
    tell_once(nil) do # кластера в неї немає: замок — спільний для всіх таких
      next if active_oracle_balance_low(network, signer).exists?

      create!(alert_type: :system_fault, severity: :critical, message_key: ORACLE_BALANCE_LOW_KEY,
              message_params: { network: network, signer: signer, **params })
    end
  end

  # Закриває активний алерт пари. ⛔ Кликати лише на ВИМІРЯНОМУ балансі над порогом:
  # збій читання — не одужання, і закрита ним тривога гасла б саме тоді, коли гаманця
  # не видно. Повертає закритий алерт або nil (закривати нічого).
  def self.oracle_balance_recovered!(network:, signer:, **params)
    alert = active_oracle_balance_low(network, signer).first
    return nil if alert.nil?

    alert.resolve!(key: "oracle_balance_recovered",
                   params: { network: network.to_s, signer: signer.to_s, **params })
    alert
  end

  def self.active_oracle_balance_low(network, signer)
    status_active.where(alert_type: :system_fault, message_key: ORACLE_BALANCE_LOW_KEY)
                 .where("message_params ->> 'network' = ? AND message_params ->> 'signer' = ?",
                        network.to_s, signer.to_s)
  end

  # =========================================================================
  # МЕТОДИ (The Lens of Truth)
  # =========================================================================

  # [I18N.1] Дім ключів resolution-записів — той самий принцип, що `message_key`:
  # у БД лежить КЛЮЧ + скалярні параметри, фраза збирається в момент показу
  # локаллю ГЛЯДАЧА. Людська нотатка резолвера — виняток за родом: це вільний
  # текст його мовою, він не локалізується жодною схемою і їде як `"text"`.
  RESOLUTION_SCOPE = "alerts.resolutions"

  # [E.20] Конфлікт претензії й спроба відпустити чуже — це РІЗНІ відповіді
  # (409 ⊥ 403), тож і винятки різні. Форма взята з сусіда `resolve!`: модель
  # КИДАЄ, контролер перекладає в код — там це вже врятувало від JSON-500 на
  # повторному кліку.
  class AlreadyAssigned < StandardError; end
  class NotAssignee < StandardError; end
  class AlertClosed < StandardError; end

  # Узяти тривогу на себе. Претензія ЛИШЕ на нічию: перехоплення чужої — це
  # диспетчерська дія, і вона свідомо не будується (residual `00_07` E.20).
  #
  # 🔴 Повтор ВЛАСНОЇ претензії — no-op, і це не косметика: `update!` тут скинув
  # би `assigned_at`, тобто ЗАМІРЯНИЙ час приєднання, заради якого колонка й
  # заводилась (міра «неприєднання Forester'а до інциденту в SLA»; до зрізу W2
  # вона ж була Кат-A-сигналом слешингу). Другий клік по кнопці мовчки покращував би власний SLA.
  def claim!(user)
    return true if assigned_to_id == user.id
    raise AlreadyAssigned if assigned_to_id.present?
    # Гард стану живе ТУТ, а не лише в кнопці: інакше API дозволяв би «взяти»
    # вже закриту тривогу, і `assigned_at` фіксував би приєднання ПІСЛЯ
    # резолюції — тобто отруював саме ту метрику, заради якої колонка є.
    raise AlertClosed unless status_active?

    update!(assigned_to_id: user.id, assigned_at: Time.current)
  end

  # Відпустити. Право має сам виконавець АБО admin+ — інакше один хибний клік
  # замикав би тривогу на людині назавжди, тобто ми створили б стан без виходу
  # (той самий клас, що «призначений орган без адресата», проти якого пункт і
  # заведено).
  def release!(user)
    raise NotAssignee unless assigned_to_id == user.id || user.admin_or_above?

    update!(assigned_to_id: nil, assigned_at: nil)
  end

  # Протокол завершення інциденту.
  #
  # [I18N.1] `notes:` = вільний текст ЛЮДИНИ (з форми); машинні викликачі дають
  # `key:`/`params:`. Без обох — дефолтний ключ, і він деривується від наявності
  # резолвера: доти "Закрито системою" (укр. проза в БД) діставав і оператор,
  # що лишив поле порожнім, — тобто дефолт брехав про АГЕНТА закриття.
  def resolve!(user: nil, notes: nil, key: nil, params: {})
    # Знімаємо "режим тиші", щоб Оракул знову міг слухати це дерево після його
    # відновлення. ⚠️ Стор тут — `Rails.cache`, тобто Solid Cache (PostgreSQL) у
    # проді, НЕ Redis: заголовок цього коментаря казав інакше й посилав читача
    # шукати ключ не там.
    clear_silence_filter!

    self.resolved_at = Time.current
    self.resolver = user
    log_resolution(key: key || (user ? "operator_closed" : "system_closed"),
                   params: params, text: notes)

    # AASM state transition з валідацією (only from :active)
    mark_resolved!

    # ⛔ [SEC.37, 2026-10-24] Привʼязані записи обслуговування тут НЕ «закриваються»:
    # запис — факт виконаної роботи, стану в нього немає, і колишній `update_all`
    # переписував нотатки лісника й `performed_at` (момент, із яким `verify` звіряє
    # пульс) — під підписом засвідчувача теж. Закриття тривоги живе на самій тривозі.

    true
  end

  # Додає запис у `resolution_log` (НЕ зберігає — викликач сам робить save/update!).
  # Час — поле САМОГО запису, тож `[iso8601]`-префікси в прозі більше не потрібні.
  def log_resolution(key: nil, params: {}, text: nil)
    entry = { "at" => Time.current.utc.iso8601 }
    if text.present?
      entry["text"] = text
    else
      entry["key"] = key.to_s
      entry["params"] = params.stringify_keys if params.present?
    end
    self.resolution_log = Array(resolution_log) + [ entry ]
  end

  # Рендер для читачів (сторінка тривоги бере всі, хроніка — по одному): text-записи як є, key-записи —
  # локаллю глядача, fail-open на `humanize` (той самий контракт, що `#message`).
  def resolution_texts(viewer: nil) = Array(resolution_log).map { |entry| resolution_text(entry, viewer: viewer) }

  # ⚖️ [SEC.18, founder 2026-12-26] Слова людини — лише тому, хто сам працює в лісі; решті, як і без глядача, — що закрив
  # оператор.
  def resolution_text(entry, viewer: nil)
    return entry["text"] if entry["text"].present? && viewer&.forest_commander?

    key = entry["text"].present? ? "operator_closed" : entry["key"]
    I18n.t("#{RESOLUTION_SCOPE}.#{key}", **resolve_param_labels((entry["params"] || {}).symbolize_keys), default: key.to_s.humanize)
  end

  # Усі закриття, які забрало назад виправлення запису, парами «закриття, повернення» — для історії дерева.
  def withdrawn_closings
    Array(resolution_log).each_cons(2).select { |_closing, withdrawal| withdrawal["key"] == "maintenance_withdrawn" }
  end

  # Що сказано про чинне закриття: сказане до останнього повернення — про попереднє.
  def standing_closing_log
    Array(resolution_log).reverse.take_while { |entry| entry["key"] != "maintenance_withdrawn" }.reverse
  end

  # Запис обслуговування, яким тривогу закрито. Судить ОСТАННІЙ запис журналу, як `closed_by_maintenance`.
  def closing_record_id
    last = Array(resolution_log).last
    last.dig("params", "record_id") if last && last["key"] == "maintenance_restored"
  end

  # Закриття, яке забрало назад виправлення запису (`at` — коли, `params` — яким записом): `resolved_at` повернення зняло, тож
  # памʼятає його лише журнал. `nil` — тривогу не повертали або відтоді в її рядку оголосили новий вогонь, і новина вже він.
  def withdrawn_closing
    closing, withdrawal = Array(resolution_log).last(2)
    return unless withdrawal && withdrawal["key"] == "maintenance_withdrawn"

    closing if announced_at < Time.zone.iso8601(withdrawal["at"])
  end

  # Пристрій, до якого їхати: дерево, про яке тривога, а в тривоги про шлюз — той, кого вона називає. Без координат
  # обох лишається центр ділянки, і видати його за місце пристрою — послати людей на кілометри вбік.
  def located_device
    [ tree, named_gateway ].find { |device| device&.geolocated? }
  end

  # Кластер опційний (одиноке дерево / тестова інсталяція), тож і центру може не бути.
  def coordinates
    if (device = located_device)
      [ device.latitude, device.longitude ]
    elsif (center = cluster&.geo_center)
      [ center[:lat], center[:lng] ]
    end
    # 🔴 [ARCH.82] `nil`, а не `[0.0, 0.0]`. Нульова точка стояла тут «щоб не
    # ламати Leaflet.js», але це не відсутність координати — це ВИГАДАНА
    # географія: (0,0) — Гвінейська затока. Усі джерела законно порожні
    # (`latitude`/`longitude` дерева й шлюза nullable — тому й існує скоуп `geolocated`;
    # `geo_center` деривується з опційного полігона), тож стан досяжний.
    #
    # Ціна не косметична: координати віддає `AlertBlueprint` — це точка, куди
    # їде патруль, і (0,0) послала б людей у Гвінейську затоку (до зрізу W3
    # 2026-12-02 їх годували ще й у запит про пожежу, чий вердикт лягав на алерт
    # як ДОКАЗ). Клас — `ARCH.84`: значення, що
    # зʼявляється ЗАМІСТЬ виміру.
  end

  # Шлюз, який тривога називає сама (`uid` у параметрах — FK на нього вона не несе; тривога про актуатор називає шлюз,
  # на якому той стоїть), доки він є і стоїть у тій самій організації: перевезений до іншого клієнта видав би їй чужу
  # точку. Один дім на всіх читачів: точка вище, тиша нижче, ціль запису обслуговування і кнопка «польовий аудит».
  def named_gateway
    return @named_gateway if defined?(@named_gateway)

    uid = message_params["uid"]
    Gateway.joins(:cluster).find_by(uid: uid, clusters: { organization_id: cluster&.organization_id }) if uid.present?
  end

  # Екран питає шлюз у кожного рядка (точка в `AlertBlueprint`), тож дістає їх одним запитом наперед. Памʼятає шлюз лише
  # такий рядок: решта читачів судить його стан зараз.
  attr_writer :named_gateway

  def self.preload_named_gateways(alerts)
    named = alerts.select { |alert| alert.message_params["uid"].present? }
    gateways = Gateway.includes(:cluster).where(uid: named.map { |alert| alert.message_params["uid"] })
                      .index_by { |gateway| [ gateway.uid, gateway.cluster.organization_id ] }
    named.each { |alert| alert.named_gateway = gateways[[ alert.message_params["uid"], alert.cluster&.organization_id ]] }
  end

  # Чи каже вже те саме інша тривога — активна (повертати стару поруч нічого, а унікальність двох і не
  # пустить) або новіша `named`, яку тепер називає запис: пояснивши її, він пояснює й стару, і це не міняється
  # від того, що новішу він уже закрив. Тривога дерева унікальна за деревом (кластер міг змінитись), решта —
  # за ключем у кластері й тим, про кого вона: тим самим ключем кричать дві його Королеви, сирена й клапан одного
  # шлюзу, а крок протоколу, якому нема пристрою, називає лише рід.
  def superseded?(named = nil)
    same = self.class.where.not(id: id).where(alert_type: alert_type, tree_id: tree_id)
    unless tree_id
      same = %w[uid actuator_id device_type].reduce(same.where(cluster_id: cluster_id, message_key: message_key)) do |alerts, whom|
        alerts.where("message_params ->> ? IS NOT DISTINCT FROM ?", whom, message_params[whom]&.to_s)
      end
    end
    same.status_active.or(same.where(id: named, created_at: created_at..)).exists?
  end

  # Коли це СТАЛОСЬ, а не коли ми записали: пожежа несе час ПРИЙОМУ кадру (`crossed_at`; кадр бэклогу — «не пізніше, ніж
  # ліг найраніший із новіших»), решта — народження рядка. Від нього лічить вікна аварійний протокол, його друкують лист,
  # реєстр, стрічки й хроніка.
  def occurred_at
    crossed_at = message_params.to_h.symbolize_keys[:crossed_at] # до першого читання з бази ключі символьні
    crossed_at ? Time.zone.iso8601(crossed_at) : created_at
  end

  # Коли про це СКАЗАЛИ: народження рядка, а новий вогонь у рядку старої тривоги несе мить власного оголошення
  # (`AlertDispatchService.repeat_fire_alarm!`) — лише тоді колонка й заповнена. За нею стоять списки (`latest_first`) і
  # судиться, чи вогонь той самий.
  def announced_at = super || created_at

  # [ARCH.75] Які кроки аварійного протоколу за цю подію вже зроблено — роди пристроїв. Без цього сліду крок, що
  # спізнився чи обірвався, не відрізнити від зробленого. Нова пожежа в тому самому рядку пише параметри наново, тож
  # починає з порожнього переліку.
  def answered_steps = Array(message_params.to_h.symbolize_keys[:answered])

  # Робить крок рівно раз: позначка — один UPDATE у базі, тож другий кадр чекає на рядку й бачить, що крок уже зроблено, а
  # сусідніх параметрів застаріла копія не затирає. Блок (накази) — тією самою транзакцією: відкотився він — відкотилась
  # і позначка.
  # @return [Boolean] чи зробили крок саме ми
  def answer_step!(device_type)
    done = "COALESCE(message_params -> 'answered', '[]'::jsonb)"
    transaction(requires_new: true) do
      ours = self.class.where(id: id).where("NOT #{done} @> to_jsonb(?::text)", device_type)
                 .update_all([ "message_params = jsonb_set(message_params, '{answered}', #{done} || to_jsonb(?::text))", device_type ])
                 .positive?
      yield if ours && block_given?
      ours
    end
  end

  # Тривога каже «Королеви не чути», і це досі правда. Шлюзу вже немає → питання зняте, і тривога
  # закривається як звичайна.
  def queen_still_silent?
    return false unless COMMS_SILENCE_TYPES.include?(alert_type.to_sym)

    gateway = named_gateway
    gateway.present? && !gateway.online?
  end

  # Те саме про дерево. Порога тут питати не треба: будь-який кадр, новіший за саму повістку, її вже спростував. Зняте з
  # флоту мовчить законно — питання знято разом зі статусом.
  def tree_still_silent?
    message_key == TreeStalenessSweepWorker::SILENCE_MESSAGE_KEY && tree.active? && tree.last_seen_at < created_at
  end

  # Пожежа — подія: робота, виконана ДО неї, її не гасила. Мить — `occurred_at` (повторна тривога рухає її в тому
  # самому рядку); до хвилини — точніше поля «Виконано о» не буває.
  def fire_started_after?(moment)
    alert_type_fire_detected? && occurred_at.beginning_of_minute > moment
  end

  # Чому після запису обслуговування ця тривога відкрита; nil — він її закриє або її вже закрито. Питають двоє: воркер, що
  # закриває, і відповідь лісникові, яка летить раніше за нього. Тиші папір не спростовує: запис «модем мертвий,
  # замовили» закривав би єдину правдиву тривогу — її закриє сигнал вузла або людина. «Демонтаж» самого дерева знімає
  # питання його тиші: статус воркер міняє кроком раніше. Липневий візит, у який вписали тривогу, серпневого вогню не
  # гасив — і тоді, коли запис його вже закрив, а час візиту виправили згодом.
  # @return [Symbol, nil] `:silence` · `:later_fire` — ключі `flash.maintenance.alert_left_open`
  def outlasts(record)
    return (:later_fire if withdrawn_by?(record)) if status_resolved?
    return :later_fire if fire_started_after?(record.performed_at)

    taken_down = record.action_type_decommissioning? && record.maintainable == tree
    :silence if queen_still_silent? || (tree_still_silent? && !taken_down)
  end

  # Закрив її саме цей запис (двійник скоупа `closed_by_maintenance`), а тепер не пояснює: називає іншу чи жодну або візит
  # виявився ранішим за пожежу. Таку воркер відкриває знову, доки про те саме не каже інша. Судимо прочитаний рядок, а не
  # базу: відповідь лісникові не сміє залежати від того, чи воркер уже встиг.
  def withdrawn_by?(record)
    return false unless status_resolved? && closing_record_id == record.id

    (self != record.ews_alert || fire_started_after?(record.performed_at)) && !superseded?(record.ews_alert)
  end

  # Чи потребує цей інцидент негайного втручання актуаторів?
  def actionable?
    severity_critical? && (alert_type_fire_detected? || alert_type_severe_drought?)
  end

  # [ARCH.59 · лік 3] Постановка сповіщення — ОДИН дім: для нової тривоги (`after_create_commit`), для тих, хто каже про
  # той самий рядок удруге (новий вогонь, повернена критична), і для свіпу `AlertNotificationSweepWorker` (тому
  # публічний). Мітку `notification_pending` (дефолт бази — true) знімає лише УСПІШНИЙ `perform_async`: збій Redis лишає
  # її, і свіп поставить сповіщення, щойно Redis повернеться. Це заміна `reliable_push` Pro, і сильніша: той буферизує в
  # пам'яті процесу, тож смерть процесу між комітом і постановкою губила б сповіщення так само.
  def dispatch_notifications!
    AlertNotificationWorker.perform_async(id)
    update_column(:notification_pending, false)
  end

  private

  # Обидва читачі прози (`#message`, `#resolution_texts`) конвертують named-
  # параметри в мітки ТУТ — на межі, де видно і сирий вимір, і локаль глядача.
  def resolve_param_labels(params)
    PARAM_LABEL_RESOLVERS.each do |key, resolver|
      params[key] = resolver.call(params[key]) if params.key?(key)
    end
    params.to_h { |key, value| [ key, key.end_with?("_at") ? moment_param_label(value) : value ] }
  end

  # [SEC.37] Момент у параметрі (`last_seen_at`, `seen_at`, `reported_at`, `crossed_at` …) писач
  # кладе UTC-рядком, а друкується він у зоні ділянки — як клітинка часу поруч і як лист.
  # Ключ тут СУФІКС, не перелік: наступний писач із `*_at` дістане зону, нічого не дописуючи.
  # ⚠️ `reported_at` приходить від Helium Console мілісекундами епохи; решту невпізнаного
  # друкуємо як є — текст тривоги не сміє впасти через чужий формат.
  def moment_param_label(value)
    moment = value.to_s.match?(/\A\d{13}\z/) ? Time.zone.at(value.to_i / 1000) : Time.zone.iso8601(value.to_s)
    SilkenNet::MomentLabel.call(moment, zone: cluster&.time_zone)
  rescue ArgumentError
    value
  end

  # [INF.26] Єдиний дім лічильника створених тривог. Свідомо БЕЗ гарда: рахуємо кожну
  # тривогу, що осіла в БД, незалежно від типу, кластера й подальшої долі — інакше
  # повертається рівно той дефект, який цей перенос знімає (метрика під іменем «total»,
  # що лічить одну підмножину).
  # [UI.11] ⚠️ `cluster` тут `optional: true` СВІДОМО (платформені тривоги без
  # кластера — ARCH.82), тож організації може не бути взагалі: тоді гасити
  # нічого, бо й бейджа для такого алерту не існує (він рахується
  # `org.ews_alerts`, тобто через кластери). Тихий вихід тут — не мовчазний
  # дефолт, а точне відображення того, що поза орг-скоупом лічильника немає.
  def bust_org_alert_count_cache
    org = cluster&.organization
    return if org.nil?

    org.expire_unresolved_alert_count
  end

  # Окреме імʼя, а не `if:` на спільному методі — див. коментар біля декларацій:
  # два `after_*_commit` з ОДНИМ filter'ом злипаються в один недосяжний колбек.
  def bust_alert_count_on_status_change
    bust_org_alert_count_cache if saved_change_to_status?
  end

  def count_created_alert
    SilkenNet::Metrics::EWS_ALERTS_TOTAL.increment(labels: { alert_type: alert_type.to_s })
  end

  # [REAL-TIME]: Новий алерт з'являється у стрічці кластера миттєво.
  # Сторінка кластера дістає СИГНАЛ, а не готовий фрагмент, і це не стиль —
  # це єдина форма, за якої тракт взагалі коректний. Панель `Clusters::Show`
  # має власну компактну розмітку (`<div>`, три поля) і показує лише
  # НЕРОЗВʼЯЗАНІ тривоги, тоді як `Alerts::Row` — це `<tr>` на шість колонок
  # для повносторінкового списку. Тому: (1) push сюди вставляв `<tr>` усередину
  # `<div>` — структурно невалідно; (2) правильне дієслово для цієї панелі при
  # розвʼязанні тривоги — не «замінити рядок», а «прибрати й підтягнути
  # наступну», чого фіксований HTML не виражає в принципі. Refresh лишає
  # форму власникові сторінки: він переграє власний запит, дістає свій
  # `unresolved.limit(5)` — і, як побічний наслідок, рендерить у локалі
  # ГЛЯДАЧА, а не продюсера (`04_04 §8.1а`, тому цієї поверхні нема в I18N.2).
  def broadcast_new_alert
    return unless cluster

    Turbo::StreamsChannel.broadcast_refresh_later_to([ cluster, :alerts ])

    # 🔴 Сторінка списку алертів досі не бачила НОВИХ тривог узагалі: вона
    # підписана на org-стрім, а цей продюсер слав лише в cluster-стрім —
    # продюсер і підписник існували обидва, просто на різних адресах.
    # Тут теж сигнал, а не рядок: `Alerts::Index` має фільтри й пагінацію,
    # тож сліпий prepend вставив би нагору тривогу, що не відповідає
    # активному фільтру (і на другій сторінці — не в те місце).
    broadcast_org_refresh
  end

  # Осиротілий кластер (`clusters.organization_id` — nullable у схемі) уже
  # вважається реальним станом двома іншими продюсерами цієї осі: і `Tree`, і
  # `UnpackTelemetryWorker` мають `return unless org_id`. Тут його не гасив ніхто,
  # і ціна мовчазно змінилась із міграцією на дім імен: ДО — броадкаст у мертве
  # СПІЛЬНЕ імʼя `ews_alerts_org_` (те саме для всіх тенантів), ПІСЛЯ — виняток
  # усередині `after_*_commit`, тобто retry-шторм Sidekiq на вже закоміченій
  # тривозі, включно з money-шляхом, що ці тривоги створює. Fail-closed:
  # панель кластера лишається живою, org-список просто не сигналиться.
  # ⚠️ Береться сам ЗАПИС, а не `organization_id`: імʼя стріму несе ще й епоху
  # [SEC.25 Ф3], а дім імен лишається чистою функцією й у БД не ходить. Ціна —
  # один індексований SELECT (per-request/job query-cache його з'їдає).
  def broadcast_org_refresh
    organization = cluster.organization
    return if organization.blank?

    Turbo::StreamsChannel.broadcast_refresh_later_to(TurboStreams::Name.org(:alerts, organization))
  end

  # [ОПТИМІЗАЦІЯ]: Очищення Redis-блокувальника
  def clear_silence_filter!
    return unless tree_id.present?

    silence_key = "ews_silence:#{tree_id}:#{alert_type}"
    Rails.cache.delete(silence_key)
  end

  # Real-time broadcast для всіх операторів організації.
  #
  # 🔴 [UI.4, 2026-08-17] ВЛАСНОГО ТРОТЛУ ТУТ БІЛЬШЕ НЕМАЄ, і зняли його не
  # заради швидкості — він ГУБИВ сигнал. `should_broadcast?` був leading-edge:
  # перший виклик у 5-секундному вікні проходив, решта ВИКИДАЛИСЬ. Для сигналу
  # «перечитай сторінку» це втрата саме ОСТАННЬОГО оновлення, а останнє на
  # тривозі — її закриття. Досяжно двома акторами на ОДНІЙ тривозі (інстанс, на якому
  # це виміряно, — машинний супутниковий вердикт, знятий зрізом W3 2026-12-02; клас
  # лишається для будь-якого машинного писача): машина пише в алерт (ставить ключ),
  # оператор тисне «закрити» в тому ж вікні — і його сигнал не летить нікуди.
  # Сторінка самого оператора оновлюється редиректом, тож дефект видно лише
  # чужим очам, і скаржитись нема кому.
  #
  # ⊕ Заразом він був зайвий: `broadcast_refresh_later_to` УЖЕ обгорнутий у
  # `refresh_debouncer_for(...).debounce` (turbo-rails `broadcasts.rb:70-76`),
  # ключований ІМЕНЕМ СТРІМУ і **trailing-edge** — останній виклик скасовує
  # попередній заплановий і завжди стріляє. Тобто платформа дає рівно той
  # per-stream кап, який ми намагались зробити руками, і робить це без утрат —
  # на сервері; пропущене в браузері доганяє сама сторінка (`application.js`).
  # Наш ключ був ще й per-ALERT (`ews_alert_broadcast_throttle:#{id}`), тож
  # обіцяного власним коментарем захисту «від масових інцидентів» він не давав
  # ЗА ПОБУДОВОЮ: тисяча різних тривог давала тисячу сигналів.
  #
  # ⚠️ Стеля гемового дебаунсера названа чесно: він живе в `Thread.current`,
  # тож коалесує в межах ОДНОГО треда — 15 Sidekiq-тредів дадуть до 15 сигналів
  # на вікно 0,5 с. Спільної межі на сервері немає: частоту тримає сам браузер —
  # поспіль сторінка перечитує себе щонайбільше тричі (`application.js`).
  #
  # nil-safe: cluster — optional. Без cluster немає org-channel і немає
  # [cluster, :alerts] stream — для одиноких дерев broadcast no-op.
  def broadcast_alert_update
    return unless cluster

    # Обидві поверхні дістають СИГНАЛ. Для панелі кластера причина — форма й
    # дієслово (див. `broadcast_new_alert`); для списку алертів — локаль і
    # фільтри. `Alerts::Row` несе десять `t()` ПЛЮС `TextFormatter`, тобто
    # це єдиний броадкаст-компонент у репо, чия локаль-залежність частково
    # схована в СЕРВІСІ — там, куди гейт `broadcast_payload_invariance` не
    # ходить за побудовою. А `<tr>` не можна перевести на клас-2 заглушку:
    # `<tbody>` не приймає `<turbo-frame>` (`04_04 §8.1а`). Лишався клас 1,
    # тобто ампутація прози з рядка тривоги, — або сигнал. Сигнал ще й
    # дає сторінці застосувати ВЛАСНІ фільтр і пагінацію, чого сліпий
    # replace не вміє, і знімає `citations`-запит із процесу-продюсера.
    broadcast_org_refresh
    Turbo::StreamsChannel.broadcast_refresh_later_to([ cluster, :alerts ])
  end
end
