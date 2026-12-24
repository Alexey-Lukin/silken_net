# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

class Organization < ApplicationRecord
  # [ARCH.57] Ротація епохи стрімів — привілейована дія того ж роду, що ротація
  # ключа (`HardwareKeyService`, уже в ланцюгу): вона знецінює видані токени й
  # перезавантажує кожного глядача організації. Слід обовʼязковий.
  include Auditable

  # --- ЗВ'ЯЗКИ (The Web of Responsibility) ---
  # [ВИПРАВЛЕНО: Захист Користувачів]:
  # Ми не видаляємо людей разом з організацією, щоб зберегти аудит-логи (MaintenanceRecords)
  has_many :users, dependent: :restrict_with_error

  # Лісові масиви, якими володіє або керує організація
  # [SEC.26/ARCH.76, ⚖️ 2026-07-30] `restrict_with_error`, а не `destroy` — інакше
  # присуд про незнищенність кластера відтворював би ARCH.76 на рівень вище: кластер із
  # залізом тепер відмовляє (`throw :abort` → `false`), але `destroy_all` у каскаді на
  # `false` НЕ реагує й іде далі, тож `DELETE` організації бився б об реальний FK
  # `clusters.organization_id` — сирий `ActiveRecord::InvalidForeignKey` повз усю
  # драбину `rescue_from`. Тобто це не «ще одне обмеження», а умова несуперечливості
  # каскаду. Узгоджено з рештою родини (`users` · `audit_logs`).
  has_many :clusters, dependent: :restrict_with_error

  # [ARCH.57] Compliance-журнал переживає організацію: delete_all стирав
  # integrity-chain разом із Org (carbon-registry вимагає незнищенність).
  # Узгоджено з users — Org з журналом не видаляється.
  has_many :audit_logs, dependent: :restrict_with_error

  # Прямий доступ до всіх дерев, шлюзів та тривог через кластери
  has_many :trees, through: :clusters
  has_many :gateways, through: :clusters
  has_many :ews_alerts, through: :clusters

  # Логотип організації (The Brain Map)
  #
  # Тип і розмір валідуються [SEC.27]: `logo` — єдине вкладення з живим
  # upload-шляхом (`settings_controller` кладе `:logo` у `permit`), тож без
  # цього будь-який org-admin клав би у сховище довільний блоб довільного
  # розміру. SVG свідомо поза allow-list: Rails віддає його `attachment`,
  # а не inline, але сам список тримаємо рівно з тих типів, які vips
  # обробляє як растр — логотипу вектор не потрібен, він іде через `url_for`
  # без variant'а.
  # Перелік читає й форма налаштувань (`accept`): рукописний другий пропонував SVG і ховав WebP.
  LOGO_CONTENT_TYPES = %w[image/jpeg image/png image/webp].freeze
  has_one_attached :logo
  validates :logo,
            content_type: { in: LOGO_CONTENT_TYPES },
            size: { less_than: 5.megabytes }

  # --- НОРМАЛІЗАЦІЯ ---
  normalizes :billing_email, with: ->(e) { e.strip.downcase }

  # [UI.7] «Не обрано» приїжджає з форми порожнім РЯДКОМ, а `allow_nil` нижче
  # покриває лише `nil` — тож без цього рядка намір «скинути мову» був
  # невиразимий, і кожне збереження налаштувань організації без обраної локалі
  # давало 422. Колонка — звичайний varchar, тож типового касту blank→nil (як у
  # integer-enum'а чи numeric-поля) тут не відбувається ні на якому щаблі.
  normalizes :locale, with: ->(l) { l.presence }

  # --- ВАЛІДАЦІЇ ---
  # Межа — не смак: назва їде в повідомленні про перемикання, тобто в cookie сесії, а понад 4 КБ це `CookieOverflow`
  # замість сторінки, вже після запису в журнал.
  validates :name, presence: true, uniqueness: true, length: { maximum: 120 }
  validates :billing_email, presence: true, format: { with: URI::MailTo::EMAIL_REGEXP }

  # AI-чутливість (The Brain Map)
  validates :ai_sensitivity, numericality: { greater_than_or_equal_to: 0, less_than_or_equal_to: 1 }, allow_nil: true

  # --- Data Residency (Зона 4: GDPR/Sharding) ---
  SUPPORTED_DATA_REGIONS = %w[eu-west eu-central us-east us-west ap-southeast].freeze
  validates :data_region, inclusion: { in: SUPPORTED_DATA_REGIONS }, allow_nil: true

  # [I18N.1] Мова, якою організація отримує ПОШТУ. Це не дубль `users.locale`:
  # `AlertMailer` шле на `billing_email` — скриньку, за якою може не стояти
  # жоден User-запис, тож локаль користувача сюди не підходить у принципі.
  # `nil` = «не обрано» → базова локаль. Перелік деривується з єдиного дому.
  validates :locale, inclusion: { in: ->(_org) { I18n.available_locales.map(&:to_s) } }, allow_nil: true

  # --- БІЗНЕС-ЛОГІКА (Value Extraction) ---

  # Кешований лічильник дерев для масштабування (уникає повільного COUNT на мільйонах записів)
  def cached_trees_count
    Rails.cache.fetch("organization_#{id}_trees_count", expires_in: 1.hour) do
      trees.count
    end
  end

  # [UI.11] Число для бейджа тривог, що стоїть на кожній сторінці. Строку кеш не має — живе, доки число чинне. Гасить його
  # нове ПОКОЛІННЯ ключа, а не `delete`: сторінка, що порахувала до нової тривоги, а записала після неї, кладе застаріле
  # число під мертвий ключ. Тому покоління читають ДО підрахунку.
  def cached_unresolved_alert_count
    generation = Rails.cache.fetch(alert_count_generation_key) { SecureRandom.hex(8) }
    Rails.cache.fetch("#{alert_count_generation_key}/#{generation}") { ews_alerts.unresolved.count }
  end

  def expire_unresolved_alert_count
    Rails.cache.write(alert_count_generation_key, SecureRandom.hex(8))
  end

  # ⊕ [DOC-T.131 · W1] Дім ключа кешу прогнозу емісії Оракула (і його інвалідатор) знято разом
  # із прогнозом — урок «скоупінг має ТРИ половини: запит, ключ і ті, хто ключ скидає»
  # (`00_07` SEC.25) живе в backend-гочі #18.

  # [SEC.25 Ф3] Стріми, які ротація гасить tombstone'ом — і `:map` тут ВІДСУТНІЙ
  # свідомо, це не пропуск.
  #
  # 🔴 `broadcast_refresh_to` у стрім мапи вбив би Leaflet у кожного ЧЕСНОГО
  # глядача дашборда. `DashboardLayout` вмикає morph глобально, а
  # `#geospatial_map_canvas` навмисно без `data-turbo-permanent` (той атрибут
  # пробували й зняли — див. `dashboard/map.rb`). Морф лишає сам вузол на місці,
  # але зносить його дітей, яких немає в серверному HTML, — тобто панелі Leaflet;
  # `disconnect()` при цьому НЕ спрацьовує (вузол не видалявся), тож
  # `map_controller` не переініціалізується ніколи, і мапа лишається сірим
  # прямокутником до жорсткого перезавантаження.
  # 🔴 [UI.11, 2026-08-17] ЦЯ ПІДСТАВА БІЛЬШЕ НЕ ЧИННА, і рядок лишається саме
  # тому, що виключення чинне з ІНШИХ причин. Полотно тепер оголошує себе
  # непрозорим для морфу (`turbo:before-morph-element` + `preventDefault()` у
  # `map_controller#connect`), тож морф його НЕ зносить — виміряно браузером
  # (7 панелей до і після; носій — `dashboard_browser_smoke_spec`). Отже
  # аргумент «морф вбив би Leaflet» відпав, а виключення `:map` тримається на
  # тому, що НИЖЧЕ. **Повернення `:map` у `TOMBSTONE_KINDS` — рішення SEC.25,
  # не наслідок цього фіксу; сюди його не приймали.**
  # Дашборд refresh-сигналів не отримує за всю історію репо, і ротація не має
  # ставати першим.
  #
  # Наслідок, названий чесно: після bump'а відкритий дашборд перестає діставати
  # живі вузли мапи мовчки, до наступної навігації. Відкликання це не послаблює
  # (стара адреса мертва для продюсерів однаково) — страждає лише живість.
  TOMBSTONE_KINDS = %i[telemetry alerts].freeze

  # [SEC.25 Ф3] Відкликати всі раніше видані імена стрімів організації.
  #
  # Ручний ops-важіль: автоматичного тригера немає й не вигадується. Членство в
  # цьому дереві незмінне (шляху, що міняв би `users.organization_id`, не існує),
  # тож єдиний реальний привід — підозра на злив підписаного імені. Перемикання
  # контексту адміном сюди НЕ входить: воно перезавантажило б усю організацію
  # заради гігієни одного глядача (`04_03 §3.1`).
  #
  # Порядок несучий: спершу bump, потім tombstone. Навпаки — і релоуд відрендерив
  # би ще СТАРУ епоху, тобто глядач осів би на адресі, яку ми щойно кинули.
  def rotate_stream_epoch!
    previous = stream_epoch
    increment!(:stream_epoch)
    broadcast_stream_tombstone!(previous)
    record_audit_trail!(
      action: "stream_epoch_rotated",
      organization_id: id,
      metadata: { from: previous, to: stream_epoch }
    )
    stream_epoch
  end

  # Штовхнути ПОПЕРЕДНЮ адресу на перезавантаження. Окремий публічний метод, а не
  # приватний хвіст ротації, і причина не стилістична: tombstone доїжджає лише до
  # ПІДКЛЮЧЕНИХ у ту мить сокетів. Solid Cable ставить точку приєднання нової
  # підписки на поточний максимум (`add_channel`), тож backlog не реплеїться —
  # вкладка, що спала під час bump'а, після реконекту ре-підпишеться на мертве
  # імʼя з ще не перезавантаженого DOM і виглядатиме `connected`, будучи глухою.
  # Отже повторний виклик — не crash-recovery, а штатна дія оператора, і вона
  # мусить мати ІМʼЯ, а не жити інструкцією в коментарі.
  #
  # Ідемпотентний: refresh не несе payload, тож зайвий сигнал коштує релоуду, а
  # не розходження стану.
  def broadcast_stream_tombstone!(epoch)
    TOMBSTONE_KINDS.each do |kind|
      Turbo::StreamsChannel.broadcast_refresh_to(TurboStreams::Name.org_at(kind, id, epoch))
    end
  end

  # Кількість кластерів організації.
  # 🔴 `.size`, а не `.count`: обидва дають те саме число, але `.count` шле SQL
  # ЗАВЖДИ — навіть коли асоціація вже завантажена через `includes`. У реєстрі
  # кланів це рядок-у-циклі, тож поруч стояв дбайливий `.includes(:clusters)`,
  # який не діяв, і preload лише додавав запит. `.size` бере завантажений масив.
  def total_clusters
    clusters.size
  end

  # Перевірка наявності активних загроз через скоуп EwsAlert
  def under_threat?
    # [UI.3 08-20] `.critical` уже містить `.unresolved` — див. дім скоупа в EwsAlert.
    ews_alerts.critical.exists?
  end

  # [ОПТИМІЗАЦІЯ: N+1 Kill]: Агрегований показник здоров'я всього фонду організації
  # health_index — денормалізована колонка в clusters, оновлюється раз на добу після звіту
  # Оракула (кінець чанка GenerateClusterInsightWorker, запасний — ClusterHealthCheckWorker).
  # Тому AVG виконується на кешованих значеннях.
  #
  # [ARCH.84] Обчислення живе в One-Home `Cluster.health_coverage`; тут лишається
  # доменне ім'я. ⚠️ Доти цей метод мав ДВА взаємовиключні дефолти на дві форми
  # «нічого»: `return 1.0 if clusters.empty?` (нема чого міряти → ідеально) і
  # `nil.to_f` на всіх-NULL (не змогли виміряти → **0.0**, тобто мертвий ліс).
  # Обидва вигадані, і призначені задом наперед.
  def health_coverage
    Cluster.health_coverage(clusters)
  end

  # `nil` = міряти або нема чого, або не вийшло; що саме — питай `health_coverage`.
  # Два знаки — власна подача цього методу, не властивість дому обчислення.
  def health_score
    health_coverage.average&.round(2)
  end

  private

  def alert_count_generation_key = "unresolved_alert_count/org/#{id}"
end
