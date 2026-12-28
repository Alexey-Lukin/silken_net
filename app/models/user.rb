# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

class User < ApplicationRecord
  # --- АВТЕНТИФІКАЦІЯ (Argon2id — OWASP Recommended) ---
  # Argon2id замість bcrypt: memory-hard хешування, стійке до GPU/ASIC атак.
  # Інтерфейс сумісний з has_secure_password (password=, authenticate, password_salt).
  include HasArgon2Password

  # [S6.21] TOTP-секрет — at-rest ключ, той самий клас, що `hardware_keys.aes_key_hex`
  # (AR-encryption з ENV, SEC.22; boot-guard fail-closed без ключів).
  encrypts :otp_secret

  # Запасний код відчиняє ті самі двері, що й секрет, тож лежить так само. Не хеш: набір один раз показує окремий екран,
  # і бере його з бази.
  encrypts :recovery_codes

  # ⚖️ [SEC.18 форма B — crypto-shredding, founder 2026-11-04] Ключ, яким журнал
  # шифрує ip/user_agent ЦЬОГО субʼєкта (`AuditLog.seal_pii!`). Знищити ключ = стерти:
  # шифротекст в append-only рядку лишається, ланцюг верифікується, прочитати нічим.
  encrypts :audit_pii_key

  # --- ЗВ'ЯЗКИ (The Neural Links) ---
  has_many :sessions, dependent: :destroy
  belongs_to :organization, optional: true
  has_many :maintenance_records, dependent: :restrict_with_error
  has_many :audit_logs, dependent: :restrict_with_error

  # Хуки стоять на моделі, бо ловлять УСІ шляхи запису: контролера ролей і організацій немає, це роблять із консолі, і
  # пароль міняють теж звідти, замикаючи людину зовні. Роботу після коміту вони реєструють у самій транзакції
  # (`current_transaction.after_commit`): `after_update_commit` знав би лише про останнє збереження. Порядок несучий:
  # журнал іде через Redis, тож стоїть останнім — виняток, коли Redis мовчить, забрав би решту й лишив вкладку відкритою.
  include Auditable

  # Нову сіль бачить наступний запит, а відкритий сокет наступного запиту не має.
  after_update :close_sockets, if: :saved_change_to_password_digest?

  # Перенесли людину чи забрали super_admin, який дивиться будь-яку організацію, — гаснуть і самі входи. Розірвати сокети тут
  # замало: вкладка, що спала, підключиться знову сама — cookie чинний, а імена стрімів на ній старої організації.
  after_update :leave_organization, if: -> { saved_change_to_organization_id? || saved_change_to_role?(from: "super_admin") }

  # Читач узяту тривогу бачить, але відпустити вже не має права.
  after_update :release_alerts!, if: -> { saved_change_to_role?(to: "subscriber") }

  # [ARCH.57] Перенесення й зміна ролі — привілейовані акти → audit-ланцюг. Стирання (лише воно лишає людину без пароля) має
  # власний рядок, а нового входу після нього не буває.
  after_update :finish_transfer, if: -> { saved_change_to_organization_id? && password_digest? }
  after_update :record_role_change_audit, if: :saved_change_to_role?

  # --- НОРМАЛІЗАЦІЯ ТА ВАЛІДАЦІЯ ---
  normalizes :email_address, with: ->(e) { e.strip.downcase }
  validates :email_address, presence: true, uniqueness: true, format: { with: URI::MailTo::EMAIL_REGEXP }

  # confirmation: true додає автоматичну перевірку password_confirmation.
  validates :password, presence: true, confirmation: true, on: :create
  validates :password, length: { minimum: 12 }, allow_blank: true

  # Валідація: роль обов'язкова для коректної роботи RBAC
  validates :role, presence: true

  # --- РОЛЬОВА МОДЕЛЬ (RBAC) ---
  enum :role, {
    subscriber: 0,
    forester: 1,
    admin: 2,
    super_admin: 3
  }, prefix: true, default: :subscriber

  # [I18N.1] Людська назва РОЛІ — дзеркало `Actuator::DEVICE_TYPE_LABEL_SCOPE`.
  # Скоуп належить домену МОДЕЛІ, не компоненту, який показав значення першим
  # (`04_04 §12.14`). ⚠️ Роль рендериться на кількох поверхнях, і одна з них —
  # сайдбар, тобто напис видно на КОЖНІЙ сторінці дашборда; доти всі вони
  # друкували англійський технічний токен у локалізованому інтерфейсі.
  # 🔴 Лічильник звідси ЗНЯТО: він казав «на ЧОТИРЬОХ», був правдивий у мить
  # написання — і саме тому пропустив пʼяту й шосту поверхні (`maintenance/show`
  # друкував `role.to_s.upcase` поруч із ПЕРЕКЛАДЕНОЮ міткою, водяний знак
  # `users/profile` — сирий токен). Периметр міряй властивістю «хто рендерить
  # атрибут», не числом; носій — `spec/quality/enum_label_call_site_spec.rb`.
  ROLE_LABEL_SCOPE = "users.roles"

  # ОДНА деривація ключа на застосунок. Fail-open: новий член enum'а рендериться
  # сирим значенням, доки мітка не доїде в локалі (гейт парності це червонить).
  def self.role_label(role)
    value = role.to_s
    I18n.t("#{ROLE_LABEL_SCOPE}.#{value}", default: value)
  end

  def role_label
    self.class.role_label(role)
  end

  # --- Privacy & Localization ---
  # [I18N.1/I18N.3] Persisted мовна вподоба — джерело для ОБОХ контурів.
  # (а) пошта з Sidekiq, де ані cookie, ані сесії немає (`in_locale_of`);
  # (б) веб — третій щабель `LocaleSettable`, тобто те, що переживає зміну
  #     пристрою й чистку cookie. ⚠️ Пункт (б) дописано 2026-08-15: доти цей
  #     рядок казав «для НЕ-веб-контекстів», і то було не описом, а МЕЖЕЮ —
  #     колонку читала сама лише пошта, тож людина з обраною мовою бачила
  #     англійський сайт і діставала латиський лист.
  # `nil` = «не обрано» → базова локаль (саме тому
  # НЕ `presence: true`: дефолт-значення брехало б, що користувач зробив вибір).
  # Перелік деривується з єдиного дому — `config.i18n.available_locales`.
  #
  # ⚠️ Тут стояв TODO «додати поле locale колись» з власним списком `%w[uk en es]`,
  # у якому не було ні `lv`, ні `lt`, зате був `es`, якого нема в каталозі. Такий
  # коментар не просто застаріває — він **суперечить** конфігу й пережив би ще
  # кілька мов. Timezone справді лишається невзятим.
  validates :locale, inclusion: { in: ->(_user) { I18n.available_locales.map(&:to_s) } }, allow_nil: true

  # --- СКОУПИ ---
  scope :active_foresters, -> { role_forester.where("last_seen_at >= ?", 1.hour.ago) }
  scope :mfa_enabled, -> { where(otp_required_for_login: true) }

  # --- ТОКЕНИ (The Magic of Rails 8) ---
  # [I18N.1] Константа, бо це число видно КОРИСТУВАЧЕВІ: лист про скидання пароля
  # називає термін дії словами. Поки воно жило літералом у двох місцях, текст і
  # реальний TTL могли розійтись мовчки — тепер лист інтерполює це саме значення.
  PASSWORD_RESET_TTL = 15.minutes

  generates_token_for :password_reset, expires_in: PASSWORD_RESET_TTL do
    password_salt&.last(10)
  end

  # [ВИПРАВЛЕНО]: "Вічний Токен" тепер має термін придатності та прив'язку до пароля.
  # Якщо змінити пароль — password_salt зміниться, і токен на вкраденому пристрої згорить.
  generates_token_for :api_access, expires_in: 30.days do
    password_salt&.last(10)
  end

  # [SEC.16] МАШИННИЙ токен — окремий purpose, і це несуче, а не косметика.
  #
  # `m2m_auth#create` видає його шлюзові, який довів володіння Ed25519-ключем.
  # Доти шлюз діставав `:api_access` першого org-admin'а, тобто **нерозрізнимий
  # від людського** admin-Bearer: компрометована польова Королева = повний
  # admin-API організації (2-га ланка cross-tenant-takeover з аудиту §04).
  #
  # Purpose ізолює криптографічно (перевірено рантаймом: токен одного purpose не
  # резолвиться іншим), тож `authenticate_user!` тепер ЗНАЄ, машина перед ним чи
  # людина, і `BaseController` тримає allowlist машинних екшенів.
  #
  # ⚠️ Прив'язка до `password_salt` СВІДОМО збережена: зміна пароля адміна гасить
  # і машинні токени його організації. Це не операційна проблема, а штатний
  # шлях — шлюз має Ed25519 і просто перевидає токен (крок 5 потоку `m2m_auth`);
  # натомість втрата цієї прив'язки лишила б флот без будь-якого відкликання
  # до кінця 30-денного TTL.
  # Організація — друга прив'язка: токен стоїть на людині, а Королева — ні. Без неї він ішов би за людиною в іншу
  # організацію: свою Королеву там не пускав би, а чужі приймав.
  generates_token_for :m2m_access, expires_in: 30.days do
    [ password_salt&.last(10), organization_id ]
  end

  # --- SESSION SALT-STAMP [SEC.16] ---
  #
  # Хвіст `password_salt`, яким cookie-сесія прив'язується до чинного пароля:
  # зміна пароля рухає сіль → украдений cookie гасне, не чекаючи своїх 14 днів.
  #
  # Звіряє її `Session.from_cookie` — один дім на всі двері, що пускають за cookie.
  #
  # ⚠️ **`&.` тут НЕ оборонний рефлекс, а дискримінатор.** Попередня форма
  # `password_salt.to_s.last(10)` для користувача без `password_digest` давала
  # `""`, і порожній стемп сесії згортався в `""` теж — тобто перевірка
  # ставала **істинною**, fail-OPEN. Пускача
  # в цієї форми більше немає: акаунт без `password_digest` не народжується —
  # валідація вимагає пароля безумовно, а єдиний, хто його занулює
  # (`Gdpr::AnonymizeUserService`), тим самим записом ставить tombstone-пошту.
  # Предикат усе одно вимагає непорожнього очікуваного значення ЯВНО — він коштує
  # один виклик, а недосяжність не є доказом на майбутнє.
  SESSION_STAMP_LENGTH = 10

  def session_salt_stamp
    password_salt&.last(SESSION_STAMP_LENGTH)
  end

  def session_salt_matches?(stamp)
    expected = session_salt_stamp
    expected.present? && stamp.to_s == expected
  end

  # --- МЕТОДИ ---

  def forest_commander?
    role_admin? || role_forester? || role_super_admin?
  end

  # --- RBAC: Розподіл повноважень ---
  # Рівень ПОВНОВАЖЕНЬ ролі. Це НЕ скоуп даних.
  # :system  — платформені дії (super_admin): перемкнути контекст організації,
  #            редагувати глобальні довідники, читати системний аудит-ланцюг
  # :organization — повний набір дій у межах організації (admin)
  # :field — польові дії (forester)
  # :read_only — лише перегляд (subscriber)
  #
  # ⚠️ [SEC.25 Ф2] `:system` більше НЕ означає «бачить дані всіх організацій».
  # Скоуп даних відв'язаний від ролі й дається acting-організацією
  # (`BaseController#acting_organization`): super_admin працює в контексті ОДНІЄЇ
  # організації за раз і бачить рівно її, як і всі решта.
  #
  # 🔴 Розщеплювати цей метод на «здатність ⊥ скоуп» (як пропонував план) НЕ стали:
  # продових викликів у нього нуль — лише спеки й доки, — тож розщеплення додало б
  # абстракцію під нульовий попит. Знести теж не стали: на нього спирається
  # `docs/protocols/legal/securities_review.md` (аргумент про пасивність ролі
  # замовника), і посилання має лишитись розв'язним. Тож лишається як опис
  # ПОВНОВАЖЕНЬ — і ця нота є єдиним, що змінилось, бо змінилось саме значення.
  def access_level
    if role_super_admin?
      :system
    elsif role_admin? && organization_id.present?
      :organization
    elsif role_forester? && organization_id.present?
      :field
    else
      :read_only
    end
  end

  # --- RBAC: Зручні методи-делегати ---
  # Уніфіковане іменування (без role_ префікса) для використання в authorize_ методах.
  def super_admin?
    role_super_admin?
  end

  # Дім формули «admin і вище». Її дзеркалили `authorize_admin!` і два приватні
  # предикати `ApplicationPolicy`, а роле-фільтр сайдбара [UI.5] став би четвертою
  # копією — і саме розходження меню з гардом він мусить робити неможливим.
  # ⚠️ НЕ плутати з `organization_admin?`: там `role_admin? && organization_id`,
  # тобто super_admin під неї не підпадає.
  def admin_or_above?
    role_admin? || role_super_admin?
  end

  def organization_admin?
    role_admin? && organization_id.present?
  end

  # [ORACLE EXECUTIONER]: Системний бот для автоматичних операцій.
  # Використовується замість User.find_by(role: :admin) || User.first,
  # щоб у журналах було чітко видно: це рішення системи, а не дія конкретної людини.
  # [OPS.38] ONE home for the money-audit actor's address: `db/seeds.rb` (demo slots) and
  # `governance:bootstrap` (production composition) both create the row by this constant,
  # and `Auditable#record_money_audit_trail` writes NOTHING without the row (silent exit).
  ORACLE_EXECUTIONER_EMAIL = "oracle.executioner@system.silkennet.com"

  def self.oracle_executioner
    find_by(email_address: ORACLE_EXECUTIONER_EMAIL)
  end

  def full_name = name_for(organization_id)

  # Імʼя для екранів організації `owner_id`. Своїх без імені там впізнають за адресою, а чужої пошти (super_admin, що
  # перемкнувся; стертий за GDPR) не видають: `nil`, і викликач пише «Невідомий» (скіл `backend` #27).
  def name_for(owner_id)
    [ first_name, last_name ].compact_blank.join(" ").presence || (email_address if organization_id == owner_id)
  end

  def touch_visit!
    return if last_seen_at.present? && last_seen_at > 5.minutes.ago
    update_columns(last_seen_at: Time.current)
  end

  # [E.20] Активні тривоги, взяті людиною, вертаються нічиїми, щойно вести їх вона більше не може: колезі тривога далі
  # відповідала б «вже взяв інший». Закриті памʼятають, хто їх вів.
  def release_alerts!(alerts = EwsAlert.all)
    alerts.status_active.where(assigned_to_id: id).find_each { |alert| alert.release!(self) }
  end

  # [SEC.18] Ключ народжується ЛИНИВО — при першому записі ip/ua субʼєкта, тож
  # користувач без такого сліду ключа не має і backfill не потрібен. 32 випадкові
  # байти (base64) і Є ключем AES-256 — це не пароль, тож KDF тут зайвий.
  # 🔴 Запис — умовний `UPDATE … WHERE audit_pii_key IS NULL`, не `update_column`:
  # два перші конкурентні записи інакше видали б два ключі, і другий мовчки «стер» би
  # рядок, запечатаний першим. Хто програв гонку — читає ключ переможця.
  # (`update_all` серіалізує через encrypted-тип — at-rest шифрування тримається.)
  def audit_pii_key!
    return audit_pii_key if audit_pii_key.present?

    fresh = SecureRandom.base64(32)
    won = self.class.where(id: id, audit_pii_key: nil).update_all(audit_pii_key: fresh) == 1
    self.audit_pii_key = won ? fresh : self.class.where(id: id).pick(:audit_pii_key)
    clear_attribute_changes([ :audit_pii_key ])
    audit_pii_key
  end

  # --- MFA / TOTP (Зона 4: Security) ---
  # Перевірка чи MFA активовано для цього користувача
  def mfa_enabled?
    otp_required_for_login?
  end

  # [S6.21] Видає СВІЖИЙ секрет на кожен виклик setup-флоу до активації —
  # тобто кинутий напівшлях не лишає «мертвого» секрета, який хтось міг
  # підглянути. На вже активованому MFA не викликається (гард у контролері).
  def provision_otp_secret!
    update!(otp_secret: ROTP::Base32.random)
  end

  # otpauth:// URI для authenticator-застосунку (QR або ручне введення).
  def otp_provisioning_uri
    return nil if otp_secret.blank?

    ROTP::TOTP.new(otp_secret, issuer: "SilkenNet").provisioning_uri(email_address)
  end

  # [S6.21] Перевірка TOTP-коду з анти-replay: `after:` відкидає повтор того
  # самого (перехопленого) коду всередині 30-с вікна — успіх персистить мітку.
  # ±1 крок дрейфу (drift 30 с) — годинник телефона не зобовʼязаний збігатись
  # із серверним до секунди.
  # Замок перечитує рядок: інакше той самий код, надісланий двома запитами разом, відчиняв би двічі.
  def verify_totp!(code)
    with_lock do
      next false if otp_secret.blank?

      timestep = ROTP::TOTP.new(otp_secret).verify(
        code.to_s.gsub(/\s+/, ""),
        drift_behind: 30, drift_ahead: 30,
        after: otp_last_used_at&.to_i
      )
      timestep ? update!(otp_last_used_at: Time.zone.at(timestep)) : false
    end
  end

  # Кількість невикористаних recovery codes
  def recovery_codes_remaining
    parsed_recovery_codes.size
  end

  # Перевірка recovery code (одноразового використання). Набір пишеться цілком, тож без замка паралельний вхід чи ротація
  # повертали б у нього вже використаний код.
  def consume_recovery_code!(code)
    with_lock do
      codes = parsed_recovery_codes
      codes.delete(code) ? update!(recovery_codes: codes.to_json) : false
    end
  end

  # Генерація нового набору recovery codes (10 штук)
  def generate_recovery_codes!
    codes = Array.new(10) { SecureRandom.hex(4) }
    update!(recovery_codes: codes.to_json)
    codes
  end

  # Парсимо recovery_codes з JSON тексту. Публічний СВІДОМО [S6.21]: одноразовий
  # reveal-екран читає набір із БД (PRG — return-значення generate_recovery_codes!
  # не переживає redirect), і це не розширює поверхню — сирий атрибут
  # `recovery_codes` і так читається будь-ким, хто має інстанс.
  def parsed_recovery_codes
    return [] if recovery_codes.blank?
    JSON.parse(recovery_codes)
  rescue JSON::ParserError => e
    Rails.logger.warn "⚠️ [User##{id}] Malformed recovery_codes JSON: #{e.message}"
    []
  end

  private

  # Входи тут і нижче — запитом, а не з асоціації: у консолі той самий обʼєкт міняють і вдруге, а відкритих відтоді його кеш
  # не бачить.
  def close_sockets
    self.class.current_transaction.after_commit { Session.where(user_id: id).find_each(&:close_sockets) }
  end

  # Тривоги своєї організації людина веде й далі, а super_admin — будь-чиї.
  def leave_organization
    Session.where(user_id: id).destroy_all
    release_alerts!(EwsAlert.where.not(cluster: organization&.clusters)) unless role_super_admin?
  end

  # [ARCH.57] Актор = система (oracle_executioner): ІНІЦІАТОРА на model-рівні не
  # видно, суб'єкт зміни = auditable. ⚠️ Тут доти стояло «Current-патерн не
  # заведено — YAGNI до першого role-UI»; перемикач організації [SEC.25 Ф2] і був
  # тим role-UI, тож `Current` тепер існує — і `Auditable#with_acting_context`
  # ним користується, домішуючи acting-контекст у метадані КОЖНОГО сліду, цього
  # зокрема. Актором він при цьому не стає: `Current` — діагностична мітка, а не
  # джерело авторства (`04_01 §5`).
  def record_role_change_audit
    from, to = saved_change_to_role
    self.class.current_transaction.after_commit do
      record_audit_trail!(
        action: "user_role_changed",
        organization_id: organization_id,
        metadata: { from: from.to_s, to: to.to_s }
      )
    end
  end

  # Увійшовши наново, людина оживила б і вкладку, що спала: cookie вже чинний, а імена стрімів на ній ті самі. Тож стара
  # організація кидає саму адресу. Номера другої організації рядок журналу не несе: він не переписується, а чужого тенанта в
  # журналі не буває [SEC.36].
  def finish_transfer
    from, to = saved_change_to_organization_id
    self.class.current_transaction.after_commit do
      Organization.find_by(id: from)&.rotate_stream_epoch!
      record_audit_trail!(action: "user_left_organization", organization_id: from) if from
      record_audit_trail!(action: "user_joined_organization", organization_id: to) if to
    end
  end
end
