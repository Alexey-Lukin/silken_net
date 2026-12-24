# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

class MaintenanceRecord < ApplicationRecord
  include GeoLocatable
  # [SEC.28] Evidence-мутації входять у ланцюг аудиту (присуд власника 2026-08-14).
  # Периметр `Auditable` будувався під governance/money/hardware, і фотодоказ
  # виглядав вужчим класом — але він несе ДОКАЗОВУ БАЗУ D-MRV, тобто саме те,
  # заради чого ланцюг існує (критерій місії: «невідбирано»).
  #
  # 🔴 Вагу тут дає ПАРА властивостей, не одна: видалення незворотне
  # (`purge_later` → S3) І безслідне. Разом це множник — та сама помилка
  # авторизації коштує тут дорожче, ніж на сусідніх поверхнях, бо наслідок не
  # відновлюється й не розслідується. Слід знімає другу половину; перша
  # (м'яке видалення) свідомо відкладена до `SEC.18` — ретеншен і GDPR-стирання
  # це ОДНА політика, і вирішувати її тут означало б завести другий дім.
  #
  # ⚠️ **`include Auditable` тут свідомо НЕМА, і це не пропуск.** Concern віддає
  # рівно один метод — `record_audit_trail!`, обгортку над `record_async!`. Але
  # слід про знищення доказу мусить бути СИНХРОННИМ (інакше при зупиненому
  # Sidekiq фото зникає незворотно, а сліду не лишається взагалі — тобто
  # асинхронність відтворює рівно ту пару властивостей, проти якої SEC.28 і
  # стоїть), тож писач іде через `AuditLog.create!` — той самий прецедент, що
  # `organizations_controller#record_switch!`. Дім виклику —
  # `MaintenanceRecordPhotosController#record_audit_trail_for_purge!`;
  # включений concern був би тут мертвим кодом.
  #
  # ⚠️ Хук-форма (`after_update_commit if: :saved_change_to_X?`) до цієї осі не
  # застосовна за побудовою: зникає ВКЛАДЕННЯ, а не колонка.
  # --- ЗВ'ЯЗКИ ---
  belongs_to :user
  belongs_to :maintainable, polymorphic: true
  belongs_to :ews_alert, optional: true
  # [E.20] Друга пара очей. ⚖️ founder 2026-08-24: акаунт атестатора живе В
  # організації власника, а незалежність купується ДОГОВОРОМ (сторонній аудитор /
  # академічний партнер, якому платить не бенефіціар) — буквальну форму
  # «організація атестатора ≠ організація власника» відкинуто виміром: читацький
  # скоуп деривується з `acting_organization!.clusters`, тож атестатор із чужої
  # орг запису не бачить, і вимагати цього означало б пробити крос-тенантне
  # читання. Машинно тут перевірне одне: підписант змісту не писав — ні як автор, ні як редактор.
  belongs_to :attestor, class_name: "User", foreign_key: "attested_by_id", optional: true

  # Evidence Protocol (Trust Protocol) — фото до/після для аудиту.
  # Variant :thumb генерується VIPS у фоні (queued job), не блокуючи запит.
  # При десятках мільйонів записів: зберігання на S3 + GCS mirror; роздача — лише власним
  # екшеном під входом (`maintenance_record_photos#show`), не публічним посиланням [SEC.18].
  #
  # ⚖️ [SEC.18, 2026-08-20] EXIF: стрип із ПОКАЗУ, оригінал ТРИМАЄМО. Мініатюра —
  # єдина поверхня показу глядачам — іде без метаданих (`strip: true`: смартфонний
  # кадр везе GPS+timestamp техніка, тобто PII повз оголошені колонки); оригінал
  # лишається НЕзачепленим свідомо — EXIF-геотег є потенційним незалежним доказом
  # «технік був на місці» (Anti-Sofa-Repair, ⚖️ UI.7), і його знищення було б
  # незворотним. Обидві половини присуду пінить власна спека (photos_exif_spec).
  # ⚠️ [OPS.22] image_processing ≥ 2.3.0 документує `keep:` замість застарілого `strip:`,
  # але `keep` — опція libvips ≥ 8.15, а образ ставить системну `libvips` бази Dockerfile без
  # піна: міграція — лише після звірки її версії, інакше мініатюри зламаються в production.
  has_many_attached :photos do |attachable|
    attachable.variant :thumb, resize_to_limit: [ 200, 200 ], saver: { strip: true }
  end

  # --- ТИПИ РОБІТ (The Intervention) ---
  # biomass_extraction (5) — вилучення мертвої деревини; підпис другого лісника
  # (`attest!`) оголошує дерево загиблим. Заявку CORC у Puro.earth знято зі зрізом
  # W5 (⚖️ 01_03 §4 ⊕ «П4 — W5»).
  enum :action_type, {
    installation: 0,      # Монтаж
    inspection: 1,        # Огляд
    cleaning: 2,          # Очищення (панелі/датчики)
    repair: 3,            # Ремонт заліза
    decommissioning: 4,   # Демонтаж
    biomass_extraction: 5  # Вилучення біомаси
  }, prefix: true

  # [I18N.1] Людська назва ДІЇ обслуговування — найбільша enum-родина дерева.
  # Скоуп належить домену МОДЕЛІ, не компоненту (`04_04 §12.14`).
  #
  # ⚠️ Мітка ≠ значення: сире значення лишається в URL-параметрі фільтра
  # (`maintenance_records_path(action_type: type)`) і в логіці
  # (`%w[repair installation].include?`) — локалізувати треба ПОКАЗ, і плутати ці
  # три роди вжитку тут особливо легко, бо вони стоять в одному файлі.
  ACTION_TYPE_LABEL_SCOPE = "maintenance.action_types"

  # ОДНА деривація ключа. Fail-open: новий член enum'а рендериться сирим значенням,
  # доки мітка не доїде в локалі — і саме це червонить гейт парності.
  def self.action_type_label(action_type)
    value = action_type.to_s
    I18n.t("#{ACTION_TYPE_LABEL_SCOPE}.#{value}", default: value)
  end

  def action_type_label
    self.class.action_type_label(action_type)
  end

  # Імʼя автора для екранів власника заліза. Свого без імені впізнають за адресою, а чужий (super_admin, що
  # перемкнувся) і стертий за GDPR дістають `nil`: `full_name` віддав би клієнтові чужу пошту (скіл `backend` #27).
  def technician_name
    return if user.nil?
    return user.full_name if user.organization_id == maintainable&.cluster&.organization_id

    [ user.first_name, user.last_name ].compact_blank.join(" ").presence
  end

  # Рік, набраний двома цифрами, приходить як 0026, а журнал друкує той самий «24.12.26». Межа стала:
  # валідації біжать на кожне збереження, і ковзна зробила б старі записи незасвідчуваними.
  EARLIEST_VISIT = Time.utc(2000)

  # --- ВАЛІДАЦІЇ ---
  validates :action_type, :performed_at, presence: true
  validates :notes, presence: true, length: { minimum: 10 }
  # Без цілі немає зони: місцевий час прочитано як UTC, тобто як майбутнє. Такий запис однаково не
  # пройде — ціль обовʼязкова, — а хибна помилка радила б зіпсувати правильний час. Межу друкуємо
  # годинником ділянки, тим самим, що в полі.
  validates :performed_at,
            comparison: { greater_than_or_equal_to: EARLIEST_VISIT,
                          less_than_or_equal_to: ->(visit) { Time.current.in_time_zone(visit.site_time_zone || Time.zone) } },
            allow_nil: true, if: :maintainable

  # OpEx-метрики для юніт-економіки. Верхня межа трьох чисел — розмір колонки: понад неї база відмовляє
  # вже після вантаження фото, і замість помилки біля поля була б 500 із втраченою формою. Біомасу форма
  # приймає за будь-якого типу дії, тож і межа не залежить від нього.
  validates :labor_hours, numericality: { greater_than_or_equal_to: 0, less_than: 1_000_000 }, allow_nil: true
  validates :parts_cost,  numericality: { greater_than_or_equal_to: 0, less_than: 100_000_000 }, allow_nil: true
  validates :biomass_yield_kg, numericality: { less_than: 100_000_000 }, allow_nil: true

  # Hardware State Sync
  validates :hardware_verified, inclusion: { in: [ true, false ] }

  # Afterlife Economy: biomass yield is mandatory for extraction records (D-MRV proof)
  validates :biomass_yield_kg, comparison: { greater_than: 0 }, if: :action_type_biomass_extraction?

  # Evidence Protocol: фото обов'язкові при монтажі та ремонті.
  # Виняток для системних записів несе КОЛОНКА `system_generated`, а не
  # транзієнтна ознака: валідація оголошена без `on:`, тож біжить на кожен
  # `save`, і виняток, що не переживає reload, робить запис невиправно
  # невалідним після першого ж `find` [ARCH.91].
  validate :photos_required_for_critical_actions
  # Виняток каже «цей вузол змонтувала платформа, а камери в неї немає»; щойно дію чи ціль міняє людина,
  # запис уже її свідчення.
  before_validation -> { self.system_generated = false }, on: :update,
                    if: -> { action_type_changed? || maintainable_id_changed? || maintainable_type_changed? }
  # [E.20, ⚖️ founder 2026-08-24] Заявка на вилучення біомаси веде до
  # `declare_deceased!` (термінальний, незворотний) — тож вона мусить приходити
  # з доказом ВІД ДВЕРЕЙ, а не ловитись за три ланки звідси.
  #
  # 🔴 Умова спрацювання — «ТИП щойно став biomass», і кожна з трьох альтернатив
  # виміряно гірша. (а) Every-save форма (як у сусіда вище) зачепила б системного
  # писача після підпису: `verify` робить `update(hardware_verified: true)` на
  # вже-створеному записі, і запис без фото провалив би пульс вузла. (б) `on: :create` лишає ОБХІД: `maintenance_records#update`
  # пермітить `:action_type`, тож запис створюють як `inspection` (фото не
  # потрібні) і переводять у biomass наступним запитом. (в) Заборона міняти тип
  # узагалі — ширше рішення, ніж вимагає предмет. ⊥ ARCH.91 відкинув `on: :create`
  # для ТРАНЗІЄНТНОГО accessor'а, що зникав після `find`; тут читається реальна
  # асоціація, і lock-out'у немає за побудовою: запис, який утратив фото ПІЗНІШЕ,
  # типу не міняє, тож валідація на ньому мовчить.
  validate :photo_required_for_biomass_claim
  # 🔴 [E.20] ОДНОСТОРОННІ двері, і без них замок доказу знімається одним
  # enum-полем: `biomass → inspection` вимикає і presence `biomass_yield_kg`, і
  # `evidence_locked?` — після чого фото, на якому стоїть оголошена загибель
  # дерева, знищується `purge_later` (незворотно) ТИМ САМИМ актором, проти
  # якого гейт і будувався. `action_type` клієнт-керований (`maintenance_params`),
  # `attr_readonly` на ньому немає, політики теж — тож єдиний носій правила тут.
  validate :biomass_claim_is_one_way
  # Той самий обхід на ремонті й монтажі: «Огляд» замка не має, тож перехід у нього відмикав «×».
  validate :evidence_type_is_one_way
  # Підпис під заявкою оголошує мертвим ДЕРЕВО; шлюз такого стану не має, і заявка на нього
  # не засвідчувалась би ніколи.
  validate :biomass_claim_targets_a_tree
  # Привʼязана тривога закривається сама (`EcosystemHealingWorker`), а номер її вводять руками: тривога
  # дерева — лише для цього дерева чи шлюзу її кластера; тривога, що називає шлюз (`uid` у параметрах), —
  # лише для нього, поки він є; решта кластерних — для цілі того самого кластера.
  # Судиться, коли пара міняється: дерево, перенесене згодом, не робить старі записи невиправними.
  validate :alert_is_about_the_target,
           if: -> { ews_alert_id_changed? || maintainable_id_changed? || maintainable_type_changed? }
  # 🔴 «Демонтаж» дерева виконується за секунди, одною рукою й без вороття (`removed`), тож правкою його
  # не ставлять: хибний вибір адміна в чужому огляді знімав би живе дерево під імʼям лісника. А дія й
  # ціль уже поданого — єдине пояснення, чому дерево знято з флоту. Помилку пояснює новий запис; дерево
  # у флот він не повертає.
  validate :decommissioning_is_filed_once, on: :update
  # 🔒 [SEC.37, ⚖️ founder 2026-10-24] Засвідчений запис НЕЗМІННИЙ: помилку виправляє
  # НОВИЙ запис, не правка під чужим підписом. Форма fail-closed — перелічено те, що
  # після підпису ще ПИШЕТЬСЯ, тож нова колонка замерзає сама. Писач винятку —
  # системний, не людський: `verify` (пульс вузла, `#hardware_pulse_confirmed?`). Фото — ті самі двері: кадр, доданий після підпису,
  # підписаним не є. ⚠️ Звʼязку «цей запис виправляє N» немає — новий стоїть поруч.
  WRITABLE_AFTER_ATTESTATION = %w[hardware_verified].freeze
  validate :attested_record_is_frozen, on: :update
  # Односторонні двері вище судять дію й ціль, які правка ПРОЧИТАЛА, тож рядок мусить бути ще той самий.
  validate :judged_row_is_current, on: :update

  # Тип вкладень — тільки зображення, max 20 МБ кожне, max 10 фото на запис
  # [I18N.4] `message:` тут СВІДОМО немає: `active_storage_validations` везе власні
  # i18n-ключі (`errors.messages.content_type_invalid` / `file_size_not_between` /
  # `limit_out_of_range`) у 17 локалях, включно з `uk`. Зашитий рядок їх ПЕРЕКРИВАВ —
  # тобто англієць бачив українську, — і заразом губив числа: гемове повідомлення
  # несе `%{max}` і `%{file_size}`, наше не несло. `lv`/`lt` гем не має, тож вони
  # перекриті в `config/locales/errors/{lv,lt}.yml`.
  # Нижня межа розміру — бо телефон віддає й порожній файл (памʼять повна, кадр ще в хмарі), і той
  # виконував би вимогу фото. ⚠️ Стеля: битий вміст ненульового розміру проходить.
  validates :photos,
            content_type: { in: %w[image/jpeg image/png image/webp image/heic image/heif] },
            size: { between: (1.byte)..(20.megabytes) },
            limit: { max: 10 }

  # --- СКОУПИ ---
  scope :recent,            -> { order(performed_at: :desc) }
  scope :by_type,           ->(type) { where(action_type: type) }
  scope :hardware_verified, -> { where(hardware_verified: true) }
  # ⚠️ ДВА окремі `where.not` — див. `Tree.geolocated`: один виклик із двома
  # ключами дає ЗАПЕРЕЧЕННЯ КОНʼЮНКЦІЇ (АБО), а це доказова поверхня
  # Anti-Sofa-Repair — «є GPS» тут мусить означати обидві координати.
  scope :with_gps,          -> { where.not(latitude: nil).where.not(longitude: nil) }
  # [E.20] Черга «чекає на засвідчення» — заявки на біомасу без другої пари очей.
  # Доти такого скоупа не існувало ніде, і саме тому провал тракту адресував
  # ops-а числом у DeadSet, а не лісника, який ЩЕ МОЖЕ підписати.
  scope :awaiting_attestation, -> { where(action_type: :biomass_extraction, attested_by_id: nil) }

# =========================================================================
# КОЛБЕКИ (The Healing Protocol)
# =========================================================================

# [ВИПРАВЛЕНО]: Ми відмовилися від heal_ecosystem! всередині моделі.
# Замість цього запускаємо асинхронний воркер, що гарантує 100% доставку
# змін статусу навіть при тимчасових збоях бази даних.
#
# [ARCH.59] Входи зцілення — яка дія, над чим, коли і яку тривогу закриває: їх зміна правкою є такою самою
# роботою, як нове подання. Час — бо пожежі, пізнішої за візит, запис не закриває (`fire_started_after?`):
# виправлений час мусить перепитати. Пускач — МІТКА в рядку, а не `saved_change_to_*`: її після збою Redis
# читає свіп, а друге збереження в тій самій транзакції її не стирає.
HEALING_INPUTS = %w[action_type maintainable_type maintainable_id ews_alert_id performed_at].freeze
before_save -> { self.healing_pending = true }, if: -> { new_record? || changed.intersect?(HEALING_INPUTS) }
before_update :keep_every_editor, if: :edited_by_ids_changed?
# [UI.7] Позначка «залізо підтвердило» сказана про конкретний вузол і час роботи: змінилось щось із
# них — звірку проходять наново (`verify`). `will_change!` пише її й тоді, коли в памʼяті вже `false`:
# звірка могла закомітитись після того, як правка прочитала рядок.
before_update -> { self.hardware_verified = false; hardware_verified_will_change! },
              if: -> { changed.intersect?(%w[performed_at maintainable_type maintainable_id]) }
after_commit :trigger_ecosystem_healing!, on: %i[create update], if: :healing_pending?

# [UI.4] Продюсер стрічки подій дашборда — дописаний за зразком
# `EwsAlert#broadcast_org_refresh`, бо саме з цих доменів `fetch_recent_events` збирає
# стрічку (третій, грошові транзакції, знято зрізом W1), і лише обслуговування мовчало.
# ОДНА реєстрація на обидві події: `after_create_commit` + `after_update_commit` з тим самим
# іменем фільтра не дають двох колбеків — ActiveSupport ключує їх ІМЕНЕМ, і друга
# реєстрація тихо заміщає першу (виміряно на `_commit_callbacks`, backend-гоча #42).
after_commit :broadcast_maintenance_signal, on: %i[create update]

  # =========================================================================
  # МЕТОДИ
  # =========================================================================

  # OpEx-вартість одного запису для юніт-економіки.
  # Базова ставка 50 $/год — override через ENV для регіональних ринків.
  LABOR_RATE_PER_HOUR = ENV.fetch("PATROL_LABOR_RATE", 50).to_f

  # 🔴 [ARCH.103] Повертає `nil`, коли бодай один доданок не введено — і це не
  # прискіпливість, а буквальне читання власного імені: «Total» СТВЕРДЖУЄ повноту,
  # тож сума з невідомим доданком не є total. Доти обидва `.to_f` перетворювали
  # «не введено» на нуль, метод не повертав `nil` ЖОДНОГО разу, і кожна nil-перевірка
  # на виклику була марною — звідси й `$0.00` на трьох поверхнях там, де технік
  # просто не заповнював поле (обидва nullable, обидва `allow_nil: true`, форма
  # пропонує їх без `required:`).
  # ⚠️ Ціна ЗАНИЖЕННЯ, а не завищення: це юніт-економіка, тож вигаданий
  # нуль тихо здешевлював кожен запис без даних — а занижена оцінка гірша за
  # відсутню, бо виглядає як вимір.
  # ⛔ Відкинута альтернатива — «сумувати наявні, відсутнє рахувати нулем»: вона
  # домислює, що порожнє поле означає «не було», і робить це МОВЧКИ. Технік, який
  # хоче зафіксувати «запчастин не було», вводить `0` — форма приймає (`min: 0`),
  # і тоді `$0.00` є чесним виміром, а не заповнювачем.
  def total_cost
    return nil if labor_hours.nil? || parts_cost.nil?

    (labor_hours.to_f * LABOR_RATE_PER_HOUR) + parts_cost.to_f
  end

  # [UI.6] Дім правила «хто може мутувати цей запис»: автор або admin+.
  #
  # Правило доти жило приватним методом контролера, тож UI дістати його не міг — і саме
  # тому кнопки `verify`/`edit`/«×» рендерились кожному, хто відкрив сторінку. Тут воно
  # доступне ОБОМ споживачам (гард і компонент), тобто не форкається; роль-формулу теж
  # не форкає — кличе `User#admin_or_above?` ([`04_03 §3`](04_03_REST_API_v1_Reference)).
  #
  # ⚠️ Про тенансі цей предикат мовчить СВІДОМО: приналежність тримає асоціативний скоуп
  # у викликача (`acting_organization!.clusters` → `set_record`), і це канонічний поділ
  # двох ідіомів — предикат відповідає на «роль × авторство», асоціація на «чиє це».
  # Отже викликач ЗОБОВ'ЯЗАНИЙ дістати запис org-скоупленим запитом: adminʼу чужої
  # організації цей метод скаже `true`, бо про організацію його не питали.
  def mutable_by?(actor)
    return false if actor.blank?

    actor.admin_or_above? || user_id == actor.id
  end

  # [SEC.28] Дім умови «фото цього запису Є ДОКАЗОМ», і читачів у неї ТРИ: валідація,
  # що вимагає фото; гард, що забороняє їх знищувати; і кнопка, яка через це не
  # рендериться. Порізно вони розійшлися б ТИХО — запис лишався б валідним, утративши
  # рівно те, чим доводиться.
  #
  # ⚖️ Присуд founder: доказ не має СТРОКУ зберігання — він має ГАРД. Форма взята з
  # ратифікованої доктрини гаманця (`Wallet#guard_mrv_evidence!`, гаманець знято зрізом W1 —
  # «грошові докази незнищенні, off-board = деактивація»), бо питання те саме, лише носій інший.
  def evidence_backed?
    return false if system_generated?

    action_type_repair? || action_type_installation?
  end

  # 🔴 [E.20, 2026-08-24] ДРУГЕ питання, яке доти вело той самий предикат — і саме
  # тому вимога фото для `biomass_extraction` без цього розколу була б ТЕАТРОМ:
  # `guard_evidence_purge!` читає `evidence_backed?`, а biomass туди не входить,
  # тож доказ, обовʼязковий на вході, знімався б наступним кліком (`purge_later`,
  # незворотно). Питання РІЗНІ:
  #   • `evidence_backed?` — «чи фото обовʼязкові на КОЖЕН save» (валідація);
  #   • `evidence_locked?` — «чи фото цього запису НЕЗНИЩЕННІ» (гард + кнопка).
  # ⛔ Не зливати назад і ⛔ не додавати `biomass_extraction` у предикат вище:
  # валідація там оголошена БЕЗ `on:`, а системний писач `verify` робить `update` на
  # вже-створеному записі — вимога поїхала б на кожен його save (механіка — [ARCH.91]).
  # Для biomass доказ вимагається ОДИН раз, на створенні (`on: :create` вище).
  # ⚠️ Винятку `system_generated` тут НЕМА: питання про замок постає лише над фото, яке вже є, а
  # додати його до монтажу платформи могла тільки людина.
  # ⊕ [SEC.37] І будь-який ЗАСВІДЧЕНИЙ запис: знищити кадр під підписом — те саме,
  # що переписати свідчення, на якому підпис стоїть.
  EVIDENCE_LOCKED_TYPES = %w[repair installation biomass_extraction].freeze

  def evidence_locked?
    EVIDENCE_LOCKED_TYPES.include?(action_type) || attested?
  end

  # [E.20] «Атестатор ≠ бенефіціар» у машинній частині. ⚖️ founder 2026-08-24:
  # незалежність тримає ДОГОВІР, а код стереже єдине, що взагалі може стерегти —
  # що підписав НЕ той, хто написав. Це слабший інваріант, ніж «інша організація»,
  # і канон каже це прямо, замість вдавати сильніший ([`04_01 §7`]).
  class SelfAttestation < StandardError; end

  # 🔴 «Написав» — це автор І КОЖЕН, хто запис правив: адмін має право правити чужий, тож без
  # другої половини він сам робив з огляду заявку на біомасу й сам її підписував. Читачів двоє —
  # `attest!` і кнопка на сторінці.
  def testified_by?(actor)
    actor.id == user_id || edited_by_ids.include?(actor.id)
  end

  # Хто, крім автора, писав цей зміст. Засвідчувач мусить це бачити (сторінка, JSON), а закриття тривоги
  # не сміє підписуватись автором, який її, може, і не вписував (`EcosystemHealingWorker`).
  def editors
    User.where(id: edited_by_ids - [ user_id ]).order(:id)
  end

  # Кличе кожна ЛЮДСЬКА правка змісту — до збереження. `verify` не кличе: там свідчить залізо.
  def record_editor(actor)
    self.edited_by_ids |= [ actor.id ] if changed? || attachment_changes.any?
  end

  # [SEC.37] Другий засвідчувач на засвідченому записі — відмова, не перезапис: «хто й
  # коли підписав» і є доказом, а застаріла вкладка (сторінка на Turbo не підписана)
  # доти мовчки його підміняла.
  class AlreadyAttested < StandardError; end
  # [E.20] Зміст змінився, поки засвідчувач дивився на сторінку: підпис ліг би на те, чого він не бачив.
  class ContentChanged < StandardError; end

  # Версія змісту, яку сторінка віддає кнопкою «Засвідчити», а сервер звіряє під замком. Рухають її й
  # фото, і `verify`, і фоновий аналіз кадру — тоді відмова зайва, але безпечна: сторінку відкрити ще раз.
  def content_version
    updated_at.utc.iso8601(6)
  end

  # Ідемпотентно: повтор тим самим атестатором не зсуває `attested_at` — інакше
  # другий клік переписував би ЧАС засвідчення, тобто саме те, що робить запис
  # доказом. Дзеркало `EwsAlert#claim!`, і з тієї ж підстави.
  #
  # `seen_version` — `content_version` сторінки, з якої підписують. Веб вимагає її завжди; без неї
  # (консоль) звіряти нема з чим.
  def attest!(actor, seen_version: nil)
    return true if attested_by_id == actor.id
    raise SelfAttestation if testified_by?(actor)

    # 🔴 [E.20] Підпис — ПУСКАЧ обох незворотних дій, а не лише їхній дозвіл.
    # Доти паспорт ставив у чергу `EcosystemHealingWorker` безумовно, тож атестатор
    # мав рівно стільки часу, скільки живе джоба (≈7–10 хв до DeadSet) — дедлайн, що
    # селектує підпис не дивлячись. Тепер порядок природний: спершу друга пара
    # очей, потім вихід у зовнішній реєстр (⊕ ланку паспорта Puro знято зрізом W5 —
    # лишилось оголошення смерті нижче).
    #
    # ⚖️ [E.20, 2026-08-25] Сюди ж переїхало ОГОЛОШЕННЯ СМЕРТІ. `declare_deceased!`
    # термінальний (подій `from: :deceased` немає) — тобто з заявки його виконувала б
    # одна людина одним рядком форми. Дерево, яке вже мовчить, не може заперечити за себе,
    # тож незворотне тут ставить незалежний свідок, не автор заявки.
    # Смерть і підпис — в ОДНІЙ транзакції: заатестована заявка, що не змінила
    # статус дерева, стверджувала б виконану дію, якої не сталося.
    # 🔒 [SEC.37] `with_lock`, не голий `transaction`: «чи вже засвідчено» мусить читати
    # рядок ПІД замком, інакше двоє, що клікнули разом, обидва пройшли б перевірку, і
    # другий переписав би підпис першого. Перевірку автора підпису повторено під замком:
    # подвійний клік ТОГО САМОГО засвідчувача проходить ранній вихід на застарілому
    # рядку, і без цього рядка дістав би 409 «засвідчено іншою особою» на власний підпис.
    # ⚠️ `lock!` перечитує рядок, тож незбережених змін інстанс тут мати не сміє.
    with_lock do
      return true if attested_by_id == actor.id
      raise AlreadyAttested if attested?
      # Та сама перевірка вдруге: правка підписанта могла закомітитись, поки він тиснув кнопку.
      raise SelfAttestation if testified_by?(actor)
      raise ContentChanged if seen_version && seen_version != content_version

      # Ратифікована форма незалежності — акаунт У організації власника плюс ДОГОВІР. Підписант поза
      # нею — не порушення (super_admin рятує орг з одним лісником від глухого кута), але СЛАБША
      # форма, і сторінка мусить її показувати ([`04_01 §7`]). Власник — той, чиє дерево, а не
      # автор запису; судиться раз, тут: організацію акаунта згодом може забрати стирання.
      update!(attested_by_id: actor.id, attested_at: Time.current,
              attested_outside_owner_organization: actor.organization_id != maintainable.cluster&.organization_id)
      maintainable.declare_deceased! if action_type_biomass_extraction? && !maintainable.deceased?
    end

    true
  end

  def attested?
    attested_by_id.present?
  end

  # Правка кадри лише ДОДАЄ [SEC.37], і той самий файл — один раз: друге натискання після загубленої
  # відповіді зʼїдало б ліміт повторами, а з ремонту, монтажу й біомаси їх уже не зняти. Суму вмісту блоб
  # рахує на присвоєнні. Присвоєння «наявні + нові», не `attach`: той на незміненому записі зберігає
  # одразу, повз облік редактора.
  def add_photos(files)
    present = photos.blobs.to_a
    self.photos = present + files
    known = present.map(&:checksum)
    fresh = files.zip(attachment_changes["photos"].blobs.last(files.size)).reject { |_, blob| known.include?(blob.checksum) }
    return if fresh.size == files.size

    # Перше присвоєння знімаємо цілком: друге успадкувало б його чергу вантаження, і відкинуті повтори
    # лягли б у сховище файлами без рядка. Самі повтори — не правка: змін не лишаємо.
    attachment_changes.delete("photos")
    self.photos = present + fresh.map(&:first) if fresh.any?
  end

  # 🔴 [SEC.28] Збереження з форми: фото — у сховище ДО рядка. Гем вантажить його після коміту, тож
  # збій сховища лишав запис із вкладенням без файлу: вимогу фото виконано, а замок доказу не дає
  # прибрати порожнечу. Спершу валідації — неперевірене у сховище не пишуть [SEC.27]; збій — помилка
  # на полі фото, запису немає. ⚠️ Ціна: не ляже рядок уже після завантаження — файл лишиться без рядка.
  def save_with_evidence
    valid? && upload_pending_photos && save
  end

  # [ARCH.59] Постановка зцілення ("М'яз зцілення", NAM-ŠID Healing: актуатори, життєвий цикл дерева,
  # закриття EwsAlert) — один дім для колбека й свіпу `EcosystemHealingSweepWorker`, тому публічний.
  # 🔴 Виняток нагору не йде: рядок уже закомічено, і збій Redis показав би лісникові 500 на
  # збереженому записі, а заводу — «провал» прошитої плати. Мітку знімає лише успішна постановка,
  # тож загублене дожене свіп.
  def trigger_ecosystem_healing!
    EcosystemHealingWorker.perform_async(id)
    update_column(:healing_pending, false)
  rescue StandardError => e
    Rails.logger.error "🛑 [ARCH.59] Зцілення запису ##{id} не поставлено (#{e.class}: #{e.message}) — дожене свіп."
    SilkenNet::SentryReport.capture(e, extra: { maintenance_record_id: id })
  end

  # [E.20] Дім питання «чи чекає заявка на біомасу підпису другого лісника», і він
  # ОДИН, бо читачів троє: сторінка запису, рядок реєстру й блупринт. Стан один —
  # `:awaiting_attestation`; підписана заявка стану не має (nil), бо заявку CORC у
  # зовнішній реєстр знято зі зрізом W5 (⚖️ 01_03 §4 ⊕ «П4 — W5»).
  def biomass_claim_state
    return nil unless action_type_biomass_extraction?

    :awaiting_attestation unless attested?
  end

  # [I18N.1] Мітка стану заявки — дзеркало `ACTION_TYPE_LABEL_SCOPE`, і з тієї ж
  # підстави: показують її ДВА компоненти (сторінка запису й рядок реєстру), тож
  # скоуп належить домену МОДЕЛІ. Інакше другий компонент тягнув би абсолютний
  # ключ із чужого скоупу — тобто заводив би мітці другий дім.
  BIOMASS_CLAIM_STATE_LABEL_SCOPE = "maintenance.biomass_claim_states"

  # Fail-open, як у сусіда: новий стан рендериться сирим токеном, доки мітка не
  # доїде в локалі — і саме це червонить гейт парності.
  def self.biomass_claim_state_label(state)
    value = state.to_s
    I18n.t("#{BIOMASS_CLAIM_STATE_LABEL_SCOPE}.#{value}", default: value)
  end

  def biomass_claim_state_label
    state = biomass_claim_state
    state && self.class.biomass_claim_state_label(state)
  end

  # [UI.7, ⚖️ 2026-08-20] Дім питання «чи залізо ПІДТВЕРДИЛО обслуговування» —
  # єдиний канал, якого технік НЕ контролює: пульс самого вузла, не телефон і не
  # поле форми. Доти `verify` ставив `hardware_verified: true` БЕЗУМОВНО під
  # коментарем «STM32 відповів новим пульсом» — тобто прапорець був
  # самоатестацією другого кліку, а коментар описував механізм, якого не було.
  # Критерій: вузол вийшов в ефір ПІСЛЯ performed_at (обидва maintainable-типи
  # несуть `last_seen_at`). Предикат на моделі, не в контролері — `insert_all`
  # валідацій не питає, тож писач мусить мати змогу спитати ТЕ САМЕ до запису
  # (та сама підстава, що `Actuator#can_sustain?`).
  #
  # 🔴 Але сам `performed_at` вписує той технік, якого звірка й судить: «учора» замість «сьогодні»
  # позичало кадр, переданий до ремонту. Тож пульс мусить бути пізніший і за `updated_at`: його ставить
  # СЕРВЕР, і не раніше, ніж прийняв цю заяву. Не `created_at`: старий запис переписали б на вчора. Ціна —
  # звірку до наступного кадру відсуває все, що рухає рядок: правка нотаток, фото, підпис, а щойно поданому
  # запису з фото — ще й фоновий аналіз цих фото.
  #
  # 🔴 `last_seen_at` дерева — мить ПРИЙОМУ кадру сервером, а часу передачі кадр не несе: Королева
  # тримає його до флашу. Тож дереву рахується лише пульс, пізніший за роботу на найдовше таке
  # тримання; шлюз штампується власним флашем і затримки не має. ⚠️ Стеля: обрив звʼязку Королеви
  # довший за один флаш — кадри з її кешу й тоді можуть бути старші за роботу.
  QUEEN_HOLD_S = Downlink::PendingQueueService::WORST_CASE_POLL_INTERVAL_S +
                 Downlink::PendingQueueService::FLUSH_SESSION_BUDGET_S

  def hardware_pulse_confirmed?
    return false if performed_at.blank?

    pulse = maintainable&.last_seen_at
    claimed_at = [ performed_at, updated_at ].compact.max
    pulse.present? && pulse > claimed_at + (maintainable.is_a?(Tree) ? QUEEN_HOLD_S : 0)
  end

  # ⚖️ [SEC.37, founder 2026-10-25] Дім питання «у якій зоні читати й друкувати момент цього
  # запису» — зона ДІЛЯНКИ цілі. Зберігається завжди абсолютний момент; зона рухає лише
  # введення й показ. `nil` — ціль ще невідома (порожня форма нового запису) або без ділянки:
  # тоді «зараз» не підставляють, бо будь-яка підстановка була б тихим зсувом на різницю зон.
  # Поки нової цілі правка не знайшла, зона — тієї, що в базі: форму відкрито в ній, у ній же цифри
  # й мусять повернутись на 422, інакше друге натискання прочитає UTC як час ділянки.
  def site_time_zone
    zone = (maintainable || stored_maintainable)&.cluster&.time_zone
    ActiveSupport::TimeZone[zone] if zone
  end

  # Формат поля `datetime-local` — один на форму й контролер: правка, що повертає ті самі
  # цифри, момент не перечитує (секунди, осіння «друга» 03:30, зона старої цілі).
  SITE_TIME_INPUT_FORMAT = "%Y-%m-%dT%H:%M"

  # Цифри, якими форма друкує цей момент.
  def performed_at_site_digits
    performed_at&.in_time_zone(site_time_zone || Time.zone)&.strftime(SITE_TIME_INPUT_FORMAT)
  end

private

# СИГНАЛ, а не рядок: стрічка дашборда — похідний міжсутнісний рейтинг, тож
# `prepend` дав би неправильне ДІЄСЛОВО (кап-3 на тип і зріз-8 не шануються), а
# заміна контейнера тягла б locale-залежний payload у стрім, спільний для всіх
# глядачів організації (`04_04 §8.1б`).
#
# ⚠️ Організація береться від АВТОРА запису, і це не довільний вибір: стрічка
# скоупить обслуговування саме так (`where(users: { organization_id: org.id })`).
# Поліморфний `maintainable` дав би ІНШУ множину — тобто сигнал, що не збігається
# з тим, що сторінка показує. Береться org-ЗАПИС, бо імʼя несе `stream_epoch`.
def broadcast_maintenance_signal
  owner = user&.organization
  # Fail-closed без тиші: `TurboStreams::Name.org` на `nil` кинув би `ArgumentError`,
  # який власний `rescue` нижче зʼїв би у WARN — рядок лишився б німим так само,
  # лише без сліду.
  return if owner.blank?

  Turbo::StreamsChannel.broadcast_refresh_later_to(TurboStreams::Name.org(:maintenance, owner))
rescue StandardError => e
  # `commit_records` має `ensure` без `rescue`, тож виняток UI-декорації пролетів би
  # нагору з `create!`/`update!` — тут це вбило б подання запису обслуговування
  # 👤-оператором у полі, заради оновлення чужого екрана.
  Rails.logger.warn "📡 [UI.4] broadcast_maintenance_signal ##{id}: #{e.message}"
end

  # Список незавантажених гем тримає у зміні вкладення; спорожнений тут, він не вантажиться вдруге
  # після коміту. `pending_uploads` — не публічний API: зміну в гемі ловить request-спека.
  def upload_pending_photos
    uploads = attachment_changes["photos"].try(:pending_uploads) || []
    uploads.each do |photo|
      photo.upload
    rescue RedisClient::Error => e
      # Файл ПРИЙНЯТО: Mirror-сервіс production кладе його в основне сховище й лише тоді ставить джобу
      # дзеркала — мовчав Redis, а не сховище. Другу спробу дзеркала робить саме вкладення після коміту.
      Rails.logger.warn "🪞 [SEC.28] Фото у сховищі, джобу дзеркала не поставлено (#{e.class}: #{e.message})."
    end
    uploads.clear
    true
  rescue StandardError => e
    Rails.logger.error "🛑 [SEC.28] Сховище не прийняло фото запису обслуговування (#{e.class}: #{e.message}) — запис не збережено."
    SilkenNet::SentryReport.capture(e)
    errors.add(:photos, :storage_unavailable)
    false
  end

  # Trust Protocol: ремонт і монтаж без фото — не proof of care, а просто слова.
  # Платформа камери не має, тому її власні записи звільнені — і саме тому
  # `system_generated` не входить у `maintenance_params`: інакше клієнт знімав
  # би з себе Evidence Protocol одним полем форми.
  def photos_required_for_critical_actions
    return unless evidence_backed?
    return if photos.any?

    errors.add(:photos, :required_for_action_type)
  end

  # [E.20] Заявка на вилучення біомаси веде до незворотного оголошення загибелі
  # дерева (`attest!` → `declare_deceased!`), тож доказ вимагається від дверей.
  # ⛔ Винятку для `system_generated` тут НЕМА, і це не пропуск, а протилежність
  # сусідові: платформа камери не має (тому її записи звільнені від Evidence
  # Protocol) — отже вона й НЕ МОЖЕ подавати заявку, що оголошує дерево загиблим.
  # Скопійований виняток був би дірою з виглядом однорідності.
  def photo_required_for_biomass_claim
    return unless action_type_biomass_extraction?
    # Лише в мить, коли запис СТАЄ заявкою на біомасу — на створенні або на зміні
    # типу. Пізніші системні `update` (як `verify`) сюди не входять за побудовою.
    return unless new_record? || action_type_changed?
    return if photos.any?

    errors.add(:photos, :required_for_biomass_claim)
  end

  def biomass_claim_is_one_way
    return unless action_type_changed?
    return unless action_type_was == "biomass_extraction"

    errors.add(:action_type, :biomass_claim_is_final)
  end

  def evidence_type_is_one_way
    return unless action_type_changed? && %w[repair installation].include?(action_type_was)
    return if EVIDENCE_LOCKED_TYPES.include?(action_type)

    errors.add(:action_type, :evidence_type_is_final)
  end

  def biomass_claim_targets_a_tree
    return unless action_type_biomass_extraction?
    return if maintainable.nil? || maintainable.is_a?(Tree)

    errors.add(:maintainable, :biomass_claim_needs_tree)
  end

  def alert_is_about_the_target
    return if ews_alert.nil? || maintainable.nil?

    same = if ews_alert.tree_id && maintainable.is_a?(Tree)
      ews_alert.tree_id == maintainable.id
    elsif (named = ews_alert.named_gateway)
      named == maintainable
    else
      ews_alert.cluster_id == maintainable.cluster_id
    end
    errors.add(:ews_alert_id, :about_another_target) unless same
  end

  # Шлюз «Демонтажу» не виконує (ARCH.76), тож перевести такий запис на дерево — ті самі двері.
  def decommissioning_is_filed_once
    return unless changed.intersect?(%w[action_type maintainable_type maintainable_id])

    if action_type_was == "decommissioning" && maintainable_type_was == "Tree"
      errors.add(:base, :decommissioning_is_final)
    elsif action_type_decommissioning? && maintainable_type == "Tree"
      errors.add(:base, :decommissioning_needs_new_record)
    end
  end

  # Стан рядка питають у БАЗИ під замком, а не в памʼяті запиту: між читанням і збереженням правки (суми
  # великих фото рахуються секунди) лягає чужий підпис чи чужа правка. Замок тримається до коміту —
  # валідації біжать усередині транзакції `save`.
  def locked_row(*columns)
    self.class.lock.where(id: id).pick(*columns)
  end

  def stored_maintainable
    maintainable_type_was&.constantize&.find_by(id: maintainable_id_was)
  end

  def testimony_edited?
    (changed - WRITABLE_AFTER_ATTESTATION).any? || attachment_changes.key?("photos")
  end

  def attested_record_is_frozen
    errors.add(:base, :attested_record_frozen) if testimony_edited? && locked_row(:attested_by_id)
  end

  def judged_row_is_current
    return unless testimony_edited?
    return if locked_row(:action_type, :maintainable_type, :maintainable_id) ==
              [ action_type_was, maintainable_type_was, maintainable_id_was ] && !photos_landed_meanwhile?

    errors.add(:base, :changed_meanwhile)
  end

  # Ті самі кадри доїхали іншим запитом, поки цей вантажив свої, — повтор, якого `add_photos` ще не бачив.
  def photos_landed_meanwhile?
    added = attachment_changes["photos"].try(:blobs).to_a.select(&:new_record?)
    added.any? && photos_blobs.exists?(checksum: added.map(&:checksum))
  end

  # Дві одночасні правки не затирають одна одній редактора — інакше перший знову міг би підписати.
  def keep_every_editor
    self.edited_by_ids |= locked_row(:edited_by_ids)
  end
end
