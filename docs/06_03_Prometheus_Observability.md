# 06_03: Спостережуваність Prometheus (Метрики, Grafana, Alerting)

## 🎯 Мета

Зафіксувати стек спостережуваності (Observability): які інструменти збору помилок (Sentry) та метрик (Prometheus) реально імплементовані в коді, які кастомні бізнес-метрики збираються, і чи існує конфігурація для їх збору та візуалізації (Prometheus Server, Grafana).

Документ чітко розділяє три шари спостережуваності:

| Шар | Інструмент | Статус |
|-----|------------|--------|
| **APM / Error Tracking** | Sentry | ✅ Реалізовано в коді |
| **Time-series / Metrics** | Prometheus (`prometheus-client`) + Grafana Alloy | ✅ `/metrics` endpoint існує, ✅ Alloy scrapes + remote_write → Grafana Cloud |
| **Logs** | GCP Cloud Logging + Structured JSON | 🟡 Rails пише JSON у stdout (кореляція з Sentry); у Cloud Logging він не доходить (виміряно 2026-12-25, Частина III; транспорт — [`00_07`](00_07_Action_Plan_Tracker) DOC-T.127); Loki — [`INF.22`](00_07_Action_Plan_Tracker) |
| **Visualization** | Grafana Cloud | ✅ **Імпортовано 2026-08-29** — дашборд `silkennet-overview-v1` у стеку (folder `SilkenNet`) |
| **Alerting** | Grafana Cloud Alerting | ✅ **Імпортовано 2026-08-29** (⚠️ стек `violetmamba3330.grafana.net` — free trial 14 днів від 2026-08-30, далі ліміти free-тарифу: єдиний годинник, що цокає БЕЗ нашого коміту; ліміт правил проти імпортованого ЗВІРЕНО 2026-09-02 — §2.9 📏: Free = 500 правил, наших — десятки (лічбу друкує `import.rb --verify`), запас майже на порядок; дата кінця trial — ОДИН дім, §2.9 📏, тут свідомо не дублюється: рядок несе маркер завершення, тож майбутня дата в ньому непредставна за оголошеною стелею `no_future_dated_claims_spec`); ✅ **contact point (Email) + route `slot=canopy` задротовано 2026-08-30** — production-правила доставляються founder-у, а `slot=canopy` маршрутизовано в заглушку `empty` (виміряно 2026-09-07, [`00_07`](00_07_Action_Plan_Tracker) INF.22), тож canopy горить у СТАНІ, нікого не будячи (⊕ 2026-11-06: переміряно — «empty» доставляє пошту founder-у, і на нього веде й корінь, тож заглушкою він не є) ⊕ 2026-12-12: корінь — у контакт-поінті `silkennet-oncall`; ⊕ 2026-12-13: `slot=canopy` — у приймачі без інтеграцій `canopy-no-delivery` (⚖️ «повернути задум», §2.9), тож canopy горить у стані, нікого не будячи; «empty» не використовує жодна політика; `ops@` не заводимо: сповіщення йдуть прямо founder-ові (⚖️ founder 2026-12-26, [`rfq_registry`](protocols/procurement/rfq_registry.md) §3; підстава машини — адреса на домені замовкла б разом із Cloudflare). Відкрите — [`00_07`](00_07_Action_Plan_Tracker) S2.4 (зняття silence · SLO-пороги · подієві штампи писачів, §2.9 · ⚖️ `--verify` у CI · ⚖️ «empty» — не заглушка [⊕ 2026-12-12: обидва присуджено — ноги S2.4] [⊕ 2026-12-13: «empty» — застосовано цілком; з `--verify` лишилось увімкнення зі зняттям Фази ∅]) |

---

## ✅ Статус

- **Поточний TRL:** TRL 6 — бібліотеки встановлені, кастомні метрики реалізовані та інструментовані (повний реєстр — §2.8; парність реєстру з кодом тримає гейт, не лічильник у прозі), структуровані JSON-логи активні; Grafana Alloy sidecar налаштований для scrape + remote_write до Grafana Cloud (Grafana Cloud SaaS, OBS.1); TRL 7 підтверджується після першого реального деплою з метриками в Grafana Cloud
- **Відкрите:** TRL 6→7 — метрики в Grafana Cloud віддавав лише canopy (2026-09-03, §2.9), production не деплоївся, а стек зупинено ([`06_01`](06_01_Deployment_Kamal_Terraform), Статус). ⊕ **Імпорт дашборда й правил ЗРОБЛЕНО 2026-08-29; канал доставки задротовано 2026-08-30** (Email founder-а + route `slot=canopy`); останній переімпорт — 2026-12-25, машинно, одразу за деплоєм (`sn-alert-db-pool-saturation` знято зі стеку поштучно, звірка — паритет); попередній — 2026-12-13, машинно, дашборд і правила без кроку контакт-поінта (корінь не чіпано; того ж дня `sn-alert-rpc-errors` знято зі стеку поштучним DELETE — §2.8); попередній — 2026-12-12, машинно, разом із коренем маршрутизації (⚖️ «повернути задум», §2.9), звірка — 2026-12-13 Viewer-токеном, локально й джобою (`import.rb --verify` — осі й стелі в шапці режиму; рецепт — скіл `deploy` гоча 30); звірка ручна — денна джоба `grafana_verify.yml` готова, але вимкнена до зняття Фази ∅, тож дрейф стеку між запусками мовчить. Відкрите по спостережуваності → [`00_07`](00_07_Action_Plan_Tracker) (S2.4, INF.22).

---

## 🔗 Cross-references

| Ресурс | Зв'язок |
|---|---|
| [`06_01` — Deployment Kamal Terraform](06_01_Deployment_Kamal_Terraform) | Розгортання (Kamal/Terraform) |
| [`04_02` — Business Logic and Services](04_02_Business_Logic_and_Services) | Бізнес-логіка (інструментовані метрики) |
| [`00_07` — Action Plan Tracker](00_07_Action_Plan_Tracker) | OBS.1 (Grafana Cloud), S2.4 (silence до production-рендера · SLO-пороги · штампи писачів — §2.9 · ⚖️ `--verify` у CI · ⚖️ «empty» — не заглушка [⊕ 2026-12-12: обидва присуджено — ноги S2.4] [⊕ 2026-12-13: «empty» — застосовано цілком; з `--verify` лишилось увімкнення зі зняттям Фази ∅]) |

## 📑 Зміст

<!-- TOC:AUTO:START -->
- [Статус Імплементації](#-статус-імплементації)
- [Частина I: APM — Sentry Error Tracking](#-частина-i-apm--sentry-error-tracking)
- [Частина II: Time-Series — Prometheus Metrics](#-частина-ii-time-series--prometheus-metrics)
- [Частина III: Logs — GCP Cloud Logging](#-частина-iii-logs--gcp-cloud-logging)
- [Архітектура спостережуваності (Поточний стан vs Цільовий)](#-архітектура-спостережуваності-поточний-стан-vs-цільовий)
- [Карта файлів (File Map)](#-карта-файлів-file-map)
- [Зовнішні Залежності та ENV змінні](#-зовнішні-залежності-та-env-змінні)
- [Висновки аудиту](#-висновки-аудиту)
- [Архітектурне Рішення: Чому `prometheus-client](#-архітектурне-рішення-чому-prometheus-client)
<!-- TOC:AUTO:END -->

---

## ✅ Статус Імплементації

| Компонент | Файл | Статус |
|-----------|------|--------|
| `sentry-ruby` gem | `Gemfile` | ✅ версія — `Gemfile.lock` |
| `sentry-rails` gem | `Gemfile` | ✅ (auto-instruments Rails) |
| `sentry-sidekiq` gem | `Gemfile` | ✅ (auto-instruments Sidekiq) |
| `prometheus-client` gem | `Gemfile` | ✅ 5.0.0 |
| Sentry initializer | `config/initializers/sentry.rb` | ✅ Повністю налаштований |
| Prometheus initializer | `config/initializers/prometheus.rb` | ✅ реєстр метрик визначено (перелік — §2.8) |
| `/metrics` endpoint | `app/middleware/prometheus_collector.rb` | ✅ Реалізований (IP allowlist + Basic Auth) |
| Middleware registration | `config/application.rb` | ✅ `config.middleware.use PrometheusCollector` |
| `TELEMETRY_PROCESSED_TOTAL` instrumentation | `app/services/telemetry_unpacker_service.rb` | ✅ Реалізовано |
| `TELEMETRY_FRAUD_DETECTED_TOTAL` instrumentation | `app/services/telemetry_unpacker_service.rb` | ✅ Реалізовано (кадр відкидають шум сенсора, невідомий DID обох ер і чужий DID усередині ECB-запису; лише сигналить — структурна смуга GP ECB-кадру; категорійна DCI з 2026-10-05 — власний `DCI_CATEGORICAL_MISMATCH_TOTAL`, заява балів CCM-кадру з 2026-10-11 — власний `GP_CONFORMANCE_MISMATCH_TOTAL`, обидва ⚖️ FW.66) |
| Sentry context у workers | `app/workers/unpack_telemetry_worker.rb`, `app/workers/gateway_telemetry_worker.rb` | ✅ `Sentry.set_tags()` |
| Prometheus Server | `config/deploy.yml` (accessory `alloy`) | ✅ **Grafana Alloy → Grafana Cloud** |
| Grafana | Grafana Cloud SaaS | ✅ **Дашборд імпортовано 2026-08-29** (`ruby deploy/grafana/import.rb`) |
| Alertmanager | Grafana Cloud Alerting | ✅ **Правила імпортовано 2026-08-29**; ✅ канал доставки задротовано 2026-08-30 (Email; ⚖️ таймінг перевернув сам founder — Grafana Cloud має вбудований sender, ESP не потрібен; [`00_07`](00_07_Action_Plan_Tracker) S2.4) |
| `SENTRY_DSN` у secrets | `.kamal/secrets-common` | ✅ Додано |
| Grafana Alloy config | `deploy/alloy/config.alloy` | ✅ Scrape + remote_write |
| Grafana Alloy accessory | `config/deploy.yml` (`accessories.alloy`) | ✅ монтування `files:`; ✅ мережевий доступ до таргетів ратифіковано 2026-08-30 (⚖️ OPS.37: адресація per-role `network-alias`, носій `spec/deploy/alloy_scrape_topology_spec.rb`); `network:` у конфізі свідомо НЕМАЄ |
| Grafana Cloud secrets | `.kamal/secrets-common` + обидва deploy-workflow (RUNTIME-тір) | ✅ 3 змінні |
| Prometheus scrape config | `deploy/alloy/config.alloy` | ✅ 5 таргетів: 3 production `silken-web:80`/`silken-job:9394`/`silken-coap:9395` + 2 canopy `canopy-web:80`/`canopy-job:9394` зі `slot = "canopy"` НА ТАРГЕТІ (⚖️ founder 2026-09-03 — target-мітка бере гору над `external_labels`, тож canopy-серії їдуть як slot=canopy, а `silken-*` тримають production-мітку єдиного агента; лейбл `process`; реєстр in-process — §2.9; ⚖️ [OPS.37 2026-08-30] адресація = per-role `network-alias` у спільній docker-мережі `kamal` — механіка й виміряна rolling-поведінка в ноті web-ролі `config/deploy.yml`; `coap` = дормантна Kamal-**fallback**-роль — PRIMARY-демон на Ingress Anchor поза scrape, стеля §2.9(б); 15s, Basic Auth опційний обабіч) |
| Grafana dashboards | `deploy/grafana/` IaC → `import.rb` | ✅ 2026-08-29 (звірка — `import.rb --verify`) |

---

## 🛡️ Частина I: APM — Sentry Error Tracking

### 1.1 Gem-залежності та версії

```ruby
# Gemfile
gem "sentry-ruby"    # core SDK (версії — Gemfile.lock)
gem "sentry-rails"   # auto-instruments Rails (exceptions, breadcrumbs, performance)
gem "sentry-sidekiq" # auto-instruments Sidekiq
```

### 1.2 Налаштування (config/initializers/sentry.rb)

| Параметр | Значення | Пояснення |
|----------|----------|-----------|
| `config.dsn` | `ENV["SENTRY_DSN"]` | Інертний без DSN (dev/test) |
| `config.environment` | `SilkenNet::DeploymentSlot.current` | СЛОТ, не `Rails.env` — обидва слоти біжать під `RAILS_ENV=production` [INF.27]; виміряно на живому canopy 2026-09-02 (`environment: canopy`) |
| `config.release` | `ENV["RELEASE_VERSION"].presence \|\| ENV["KAMAL_VERSION"].presence` | Git sha, який Kamal інжектить у кожен контейнер сам; `RELEASE_VERSION` — лише явний оверрайд для не-Kamal процесів. 🔴 Доти `env.clear` ніс `"${RELEASE_VERSION}"`, і ВІДДАЛЕНИЙ shell (Kamal передає `env.clear` як `--env` у `docker run` через ssh) розгортав його в порожній рядок — Sentry відкидав release на КОЖНІЙ події (виміряно 2026-09-02, «expected a non-empty string»); `.presence` закриває клас present-but-empty [S2.4] |
| `config.send_default_pii` | `false` | Не надсилаються ідентичність користувача, cookies, query string і IP-несучі заголовки (`Authorization` · `Cookie` · `X-Forwarded-For` · `REMOTE_ADDR` → `[Filtered]`). ⚠️ **Сам прапорець — не «PII не надсилається»:** на 7.0.0 і 7.2.0 (виміряно) він пропускав `User-Agent` · `Referer` · `Accept-Language`, `args` Sidekiq-джоб (і мейлерів на ActiveJob) і ТЕКСТ запиту в breadcrumb `sql.active_record`. ⚖️ **founder 2026-11-07 — гілка (а): глушити в конфігу** ([`00_07`](00_07_Action_Plan_Tracker) SEC.23): три заголовки — у deny-терміни `data_collection`; `args` — скрабер у `before_send` і `before_send_transaction` (транзакції `before_send` оминають); breadcrumb SQL — без `:sql`; літерали SQL у спанах транзакцій — маска (лише в одинарних лапках: числові літерали й `$$`-рядки не маскуються). Піни — `spec/initializers/sentry_spec.rb`, мутаційно перевірені; проба наскрізь через middleware — усі три `[Filtered]`. **Підстава:** мінімізація даних (GDPR ст. 5(1)(c) і 25), а DPA Sentry без нашого opt-in ще не чинна. **Ціна:** Sentry не показує браузер, ОС і referrer збою, вхідні дані впалої джоби (вони лишаються в retry/dead-сеті Sidekiq) і текст SQL перед збоєм (імʼя запиту лишається); скрабер треба супроводжувати. **Найслабша ланка:** міряно те, що виходить із процесу, не те, що Sentry зберігає; прод-бут не проганяли; вузькість SQL-каналу тримається на prepared statements — пулер у transaction-режимі відкрив би літерали знову. Дані субʼєкта в ТЕКСТІ винятку ці заходи не покривають. ⚠️ З 7.0 сетер ПЕРЕБУДОВУЄ `data_collection` з нуля, тож будь-який `config.data_collection.*` мусить стояти ПІСЛЯ нього |
| `config.rails.structured_logging.enabled` | `false` | ⚖️ [OPS.22, founder 2026-09-05] 7.0 увімкнув за замовчуванням ЛОГИ (метрики — ще з 6.3.0, активні з першим викликом `Sentry.metrics`; доказ із коду — коментар `config/initializers/sentry.rb`) і ПРИБРАВ обидва вимикачі `enable_logs`/`enable_metrics` (запис у них тепер — `NoMethodError` на буті), тож постава ОГОЛОШЕНА, а не успадкована. Цей рядок гасить категорію, яку 7.0 шле без запиту — лог на кожен запит. ⊕ З 7.1.0 апстрім і сам вимкнув її за замовчуванням (sentry-ruby #3102) — рядок НЕ надлишковий і не зрізається: постава оголошена, а не успадкована, і цей дефолт уже перевернувся в обидва боки за два релізи |
| `config.before_send_log` · `config.before_send_metric` | `->(_) { nil }` | Відкидають елементи БУДЬ-ЯКОГО емітера, зокрема SDK-метрики, які апстрім уже злив у наступний 7.x. Пін — `spec/initializers/sentry_spec.rb` |
| `config.traces_sample_rate` | `0.001` (0.1%) | Контроль бюджету APM при мільярдах подій |
| `config.background_worker_threads` | `2` | Асинхронна передача — не блокує Puma/Sidekiq |
| `config.max_breadcrumbs` | `30` | Обмеження розміру payload |
| `config.breadcrumbs_logger` | `[:active_support_logger, :http_logger]` | Контекст Rails + HTTP |

**Фільтрація секретів (`before_send`):**
```ruby
scrub_patterns = /aes_key|wallet_private_key|mnemonic|private_key|binary_payload|secret_key/i
```
AES-ключі, мнемоніки та бінарні payload у **extra-context** замінюються на `[FILTERED]` за **іменем поля**. Додатково редагуються секретні **значення**, що протекли у вільний текст — exception message (`event.exception.values[].value`) та `Sentry.capture_message` — за патерном `<secret-label>[=:]<value>` (напр. `aes_key=2b7e…` → `aes_key=[FILTERED]`); публічні хеші (tx/адреса) лишаються читабельними. `filter_parameters` покриває лише request-params, не текст помилок.

### 1.3 Інтеграція з Sidekiq (`sentry-sidekiq`)

Gem `sentry-sidekiq` автоматично додає Sentry middleware до Sidekiq server middleware chain. Це означає:
- Будь-який **необроблений виняток** у будь-якому воркері автоматично надсилається до Sentry.
- Кожна Sidekiq-задача отримує власну транзакцію Sentry з метаданими: `queue`, `class`, `jid`; `args` приходять як `[Filtered]` (SEC.23, §1.2).
- Повторні спроби (retries) відстежуються як окремі події. Окремо — поллер якоря (`EthereumAnchorConfirmationWorker`): фіналізації він чекає винятком, тож несе `attempt_threshold: 8` (опція sentry-sidekiq) — мовчить, доки здорова печатка фіналізується, і говорить із восьмої спроби, ≈ 25 хв. Ціна — баг у самому поллері видно тоді ж, а не з першої спроби.
- ПРОКОВТНУТУ помилку (код пішов далі) звітує лише `SilkenNet::SentryReport.capture` (`lib/silken_net/sentry_report.rb`). Список `excluded_exceptions` судить і явний `capture_exception`, ще й за всім ланцюгом причин, тож відмова бази чи Redis лишалась без події; дім шле її повідомленням — клас без тексту. Носій — `spec/lib/silken_net/sentry_report_spec.rb` [INF.17, 2026-12-24].
- Те, що ковтають бібліотеки (Solid Cable, Solid Cache, пул ActiveRecord), вони віддають у `Rails.error`; підписник там один — той самий модуль, раз на годину на помилку. Власний підписник гема вимкнено: він бере й необроблене і звітував би його вдруге [INF.22].

**Активна Sentry-інструментація у воркерах:**

| Воркер | Файл | Тег |
|--------|------|-----|
| `UnpackTelemetryWorker` | `app/workers/unpack_telemetry_worker.rb` | `Sentry.set_tags(gateway_uid: ...)` |
| `GatewayTelemetryWorker` | `app/workers/gateway_telemetry_worker.rb` | `Sentry.set_tags(queen_uid: ...)` |

Ці теги дозволяють в Sentry UI фільтрувати помилки за конкретним gateway або queen UID.

### 1.4 Виключені виключення (Zero Noise Policy)

Розширений набір **класів виключень** виключено зі Sentry, щоб уникнути alert fatigue (повний перелік — SSOT `config/initializers/sentry.rb`):

| Категорія | Приклади |
|-----------|----------|
| Rails/Rack (очікувані HTTP) | `RoutingError`, `RecordNotFound`, `ParameterMissing` |
| Auth/Authorization | `Pundit::NotAuthorizedError` |
| CoAP/IoT transient | `CoapClient::Error`, `CoapClient::NetworkError` |
| Web3 transient (Sidekiq retries обробляють); відмову SMTP тих самих класів і самого сервера (`Net::SMTPError` — її текст несе адресата) `ApplicationMailer` звітує повідомленням, раз на клас за годину | `HTTPX::TimeoutError`, `Errno::ECONNREFUSED` |
| Domain-specific handled errors | `HardwareKeyService::RotationPendingError` та ін. |

**Принцип:** Sentry отримує лише **невідомі збої** (справжні 5xx), а не очікувані операційні виключення. ⚠️ 500 контролера доходить туди не сам: `rescue_from` гасить виняток раніше за middleware Sentry, тож звітує обробник — `render_internal_server_error` → `SilkenNet::SentryReport.capture_once`, і та сама помилка з того самого рядка нашого коду йде раз на годину: мертва база бʼє по кожному запиту й вичерпала б квоту подій. 503 видачі M2M-токена, коли впав і Postgres-фолбек, цей обробник минає, тож звітує сам. Носії — §«звіт людині» у `spec/requests/api/v1/base_controller_spec.rb` і `m2m_auth_controller_spec.rb` [S2.4].

**Канал анкер-демона цю межу обходить свідомо:** там Sentry — єдине, що саме прийде до людини (§2.9), а відмови бази й Redis (`PG::ConnectionBad`, `RedisClient::CannotConnectError`) виключено, і SDK судить увесь ланцюг причин. Тож `CoapGate.report_failure` шле ПОВІДОМЛЕННЯ з класом помилки, а не виняток, — раз на 15 хв на клас і без тексту, бо той буває URL-ом із паролем.

### 1.5 Покриття Environments

| Environment | Поведінка |
|-------------|-----------|
| `development` | Інертний (немає `SENTRY_DSN`) |
| `test` | Інертний (немає `SENTRY_DSN`) |
| Canopy (staging) | Працює під `RAILS_ENV=production` (НЕ окремий Rails-env); активний, `SENTRY_DSN` присутній. 🔴 **`external_labels` Alloy canopy від прода в Sentry НЕ розрізняють**: це мітки **Prometheus**, яких Sentry-подія не несе взагалі; до того ж `env` там КОНСТАНТА (`RAILS_ENV` = production в обох слотах), а `release` серед них немає зовсім (знято 2026-08-30, `deploy/alloy/config.alloy`). ✅ **Дискримінатор ЖИВИЙ з [INF.27]: `config.environment = SilkenNet::DeploymentSlot.current`** — на живому canopy Sentry показує `environment: canopy`, `server_name` = app-хост (виміряно 2026-09-02). ⚠️ Того ж виміру `release` був ПОРОЖНІЙ і Sentry його відкидав — лік у §1.2 (`KAMAL_VERSION`) |
| `production` | Активний (✅ `SENTRY_DSN` додано у `.kamal/secrets-common`) |

---

## 📊 Частина II: Time-Series — Prometheus Metrics

### 2.1 Gem та реєстр

```ruby
# Gemfile
gem "prometheus-client"  # 5.0.0 — офіційний Prometheus Ruby client

# config/initializers/prometheus.rb
require "prometheus/client"
module SilkenNet
  module Metrics
    REGISTRY = Prometheus::Client::Registry.new
    # ... всі метрики визначаються тут
  end
end
```

### 2.2 Endpoint `/metrics`

**Реалізація:** `app/middleware/prometheus_collector.rb`
**Реєстрація:** `config/application.rb` → `config.middleware.use PrometheusCollector`
**Формат:** Prometheus text format (Content-Type: `text/plain; version=0.0.4`)

**Безпека (двошарова):**

```
Запит → /metrics
    │
    ├─ IP Allowlist → 403 Forbidden (публічна IP або приватна крізь kamal-proxy)
    │   ✓ 127.0.0.0/8 (localhost)
    │   ✓ 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16 (RFC 1918)
    │   ✓ fc00::/7 (RFC 4193 IPv6)
    │     ⚠️ ці три — лише поки в X-Forwarded-For не більше однієї адреси [INF.4]: Alloy іде
    │       повз kamal-proxy, а прямий запит на анкер приходить із приватної адреси анкера
    │   ✓ PROMETHEUS_ALLOWED_IPS env (custom CIDR список публічних адрес)
    │
    └─ HTTP Basic Auth → 403 Forbidden (якщо credentials невірні)
        Активний ЛИШЕ коли обидва PROMETHEUS_AUTH_USER + PROMETHEUS_AUTH_PASSWORD непорожні.
        Порожні → auth skip (лише IP-allowlist). ⚠️ НІКОЛИ не лишати placeholder
        REQUIRED_SECRET_NOT_SET (непорожній = known-value bypass, B6) — provision реальні
        random creds (defense-in-depth) або лишити порожніми (internal-only Alloy scrape).
```

### 2.3 Реєстр кастомних бізнес-метрик (повний)

#### Counters (монотонно зростаючі)

| Metric Name | Ruby Constant | Labels | Де інкрементується | Бізнес-значення |
|-------------|--------------|--------|-------------------|-----------------|
| `silkennet_telemetry_processed_total` | `SilkenNet::Metrics::TELEMETRY_PROCESSED_TOTAL` | — | `TelemetryUnpackerService` | Кожен успішно оброблений telemetry chunk |
| `silkennet_telemetry_fraud_detected_total` | `SilkenNet::Metrics::TELEMETRY_FRAUD_DETECTED_TOTAL` | `attested` | `TelemetryUnpackerService` | Відхилені пакети (sensor noise, unknown DID, чужий DID усередині ECB-запису) і позначені — GP ECB-кадру поза смугою прошивки (числову DCI FW.31 знято 2026-10-10); позначка ≠ tamper. Категорійна DCI (з 2026-10-05) і розбіжність заяви балів CCM-кадру (з 2026-10-11) сюди не пишуть — рядки нижче |
| `silkennet_dci_categorical_mismatch_total` | `SilkenNet::Metrics::DCI_CATEGORICAL_MISMATCH_TOTAL` | — | `TelemetryUnpackerService#check_z_divergence!` | **[FW.66 нога 1, ⚖️ founder 2026-10-05]** Категорійна DCI-розбіжність — СПОСТЕРЕЖЕННЯ, не тривога: доти вона била у fraud-лічильник і будила P0 `sn-alert-fraud-detected`, а виміряно, що будила лише чесні дерева з розсинхронізованим ланцюгом (≈ 11 % дерев-діб після першої втрати) і ніколи — фальсифікатора, що заявляє homeostasis ([`03_04 §7.3`](03_04_mruby_Lorenz_Attractor)). Читач — панель «Telemetry Ingest Rate»; ціна присуду — підроблений `stress` P0 більше не будить (гілку «stress → посуха» знімає реалізація (Б), FW.66; знято 2026-10-10). Лише ECB-ера: CCM-шлях DCI не має (FW.66 (Б)), тож після фліпу FW.2 ряд плаский за побудовою — це не «нуль розбіжностей» |
| `silkennet_gp_conformance_mismatch_total` | `SilkenNet::Metrics::GP_CONFORMANCE_MISMATCH_TOTAL` | — | `TelemetryUnpackerService#ccm_growth_points` | **[FW.66 (Б) «утримання» GP, ⚖️ founder 2026-10-10]** CCM-кадр, чия заява (байт статусу) розійшлась із серверним `expected_homeostasis_gp(ema)` або несла резервний код 1/2 — бали кадру НЕ нараховано (ні відкладено, ні поверненням). Не fraud: P0 цю розбіжність не бачить свідомо; читач — warning-правило `sn-alert-gp-conformance-mismatch`, DID — у warn-лозі «[GP Conformance]» ([`03_04 §7.3`](03_04_mruby_Lorenz_Attractor)). Лише CCM-ера: ECB-кадр EMA-входу не несе |
| `silkennet_panic_replay_rejected_total` | `SilkenNet::Metrics::PANIC_REPLAY_REJECTED_TOTAL` | `attested` | `TelemetryUnpackerService` (SEC.10 panic Frame Counter) | **[SEC.10]** Panic-пакети відкинуті як replay через атомарну unique-вставку в Postgres (`ReplayNonce`, ⚖️ [`00_07`](00_07_Action_Plan_Tracker) SEC.39 2026-10-24; доти `unless_exist` у Solid Cache, що не був SET NX). Сторожовий пес панічного каналу — відмова означає дубль того самого кадру (ретрансляція сусідом, повторений флаш Королеви) АБО replay-attack; збій сховища сюди більше НЕ потрапляє — він гучна втрата кадру в лозі чанка (`🛑 [Telemetry Error]`). P0 `sn-alert-panic-replay` запалює перша ж відмова з `attested="true"` ([`03_05 §2.2`](03_05_Hardware_Symmetric_Crypto_and_Security)): писача паніки в Солдата немає (HW.30), тож база нульова. Далі — DID pattern: replay чи injection forged panic packets. |

#### Gauges (поточне значення — оновлюються при кожному scrape)

| Metric Name | Ruby Constant | Labels | Де оновлюється | Бізнес-значення |
|-------------|--------------|--------|----------------|-----------------|
| `silkennet_sidekiq_queue_size` | `SilkenNet::Metrics::SIDEKIQ_QUEUE_SIZE` | `queue` (усі черги `config/sidekiq.yml`) | `PrometheusCollector#refresh_sidekiq_gauges` | Поточна кількість задач у кожній Sidekiq черзі |
| `silkennet_sidekiq_queue_latency_seconds` | `SilkenNet::Metrics::SIDEKIQ_QUEUE_LATENCY` | `queue` (усі черги `config/sidekiq.yml`) | `PrometheusCollector#refresh_sidekiq_gauges` | Вік найстарішої задачі в черзі (секунди) |
| `silkennet_sidekiq_dead_set_size` | `SilkenNet::Metrics::SIDEKIQ_DEAD_SET_SIZE` | — | `PrometheusCollector#refresh_sidekiq_gauges` | **[ARCH.45]** Розмір Sidekiq DeadSet (job-и, що вичерпали retry) — money-path тут = stranded funds/tx без авто-відновлення |
| `silkennet_sidekiq_sample_timestamp_seconds` | `SilkenNet::Metrics::SIDEKIQ_SAMPLE_TIMESTAMP` | — | `PrometheusCollector#refresh_sidekiq_gauges`, після повного зняття | Свідок свіжості трьох рядків вище: без Redis вони стоять на здоровому числі саме тоді, коли не обробляється нічого. Читач — `sn-alert-sidekiq-sample-stale` |

> **[ARCH.61]** Actioning DeadSet-алертів: **`/sidekiq`** (Sidekiq::Web, змонтований за **`super_admin`-only** route-constraint + SEC.16 salt-stamp — ⚠️ звужено ⚖️ 2026-09-05 із `admin_or_above?`, бо вкладки Retries/Dead несуть `tree_id`/`wallet_id`/DID і суми ВСІХ орендарів, тобто клієнтський адміністратор діставав вікно повз тенант-ізоляцію (⚖️ founder; підстава — коментар над `mount` у `config/routes.rb`); app-constraint = єдиний шлюз — HAProxy path-ACL немає; unmatched → 404). Механіка constraint — [`04_03 §1`](04_03_REST_API_v1_Reference).

### 2.4 Реалізовані додаткові метрики (Sprint 2, S2.4)

Нові метрики (S2.4) зареєстровані в `config/initializers/prometheus.rb` та інструментовані у відповідних воркерах (повний реєстр + кількість — §2.8):

| Metric Name | Тип | Воркер | Labels |
|-------------|-----|--------|--------|
| `silkennet_ota_chunks_sent_total` | Counter | `Downlink::PendingQueueService` (chunk-server [FW.60]) | `firmware_version` |
| `silkennet_ews_alerts_total` | Counter | `EwsAlert` (`after_create_commit`) — [INF.26] дім переїхав із `DclimateVerificationWorker` (знятого зрізом W3), який лічив лише супутниково верифіковану підмножину | `alert_type` |
| `silkennet_coap_packets_received_total` | Counter | `CoapGate` (демон) · `UnpackTelemetryWorker` · `DeviceEventWorker` | `status` |

### 2.4.1 RSpec покриття нових метрик (S2.4 — Виконано)

> Конвенції написання / coverage-гейт / тріаж — [`04_06`](04_06_Testing_Guide_and_Coverage) (Testing Guide). Нижче — per-subsystem інвентар тестів метрик (One-Home: біля підсистеми; example-counts навмисно не фіксуються — volatile).

| Spec файл | Метрика | Що перевіряється |
|-----------|---------|------------------|
| `spec/initializers/prometheus_spec.rb` | нові метрики | Реєстрація, інкрементування, доступність констант, label validation |
| `spec/services/downlink/pending_queue_service_spec.rb` | `OTA_CHUNKS_SENT_TOTAL` | Інкремент на виданому чанку, не інкрементується на відхиленому запиті |
| `spec/models/ews_alert_spec.rb` | `EWS_ALERTS_TOTAL` | Інкремент на створенні (`after_create_commit`), включно з безкластерним `system_fault` — типом, якого старий супутниковий сайт не бачив |
| `spec/workers/unpack_telemetry_worker_spec.rb` | `COAP_PACKETS_RECEIVED_TOTAL` | Статуси: success, unknown_device, decrypt_error; ізоляція між статусами |

### 2.5 Додаткові метрики

| Metric Name | Тип | Файл | Buckets |
|-------------|-----|------|---------|
| `silkennet_lorenz_computation_duration_seconds` | Histogram | `SilkenNet::Attractor` | 0.001, 0.005, 0.01, 0.025, 0.05, 0.1, 0.25, 0.5 |

Метрика зареєстрована в `config/initializers/prometheus.rb` та інструментована у своєму класі. `LORENZ_COMPUTATION_DURATION` вимірює час серверного розрахунку 250 ітерацій Лоренца (Float арифметика).

### 2.6 Entropy Monitor Metric — ⛔ ЗНЯТО 2026-09-05

⛔ **`silkennet_cluster_entropy_score` більше не існує.** Одним комітом знято ВЕСЬ тракт: gauge, обидва воркери (`ClusterEntropyAnalyzerWorker` · `ClusterEntropySweepWorker`), сервіс `SilkenNet::EntropyCalculatorService`, cron `cluster_entropy_sweep`, Grafana-правило `sn-alert-cluster-entropy` і панель дашборда. Номер секції лишено, щоб §2.7/§2.8 не пере'їхали, а адреса присуду не осиротіла.

**Підстава — ВИМІР, не смак.** Прогін продовими класами (`SeedDerivation.initial_state` → `Attractor.calculate_z_from_state` → `EntropyCalculatorService`; N=200 дерев, R=500 повторів): ліс із НУЛЬОВОЮ біологічною різницею (ідентичні temp/acoustic, різні `K_seed`) дає **H = 0.9077 ± 0.0106** і **0/500** перетинів порога 0.65 — тобто канонічна «здорова смуга 0.75–0.95» відтворювалась самим лише криптошумом зерен, які ми ж і призначили. Канонічний синхронізований стрес (38 °C на всіх) перетинав поріг лише у **5.8 %** — промах у 94 % НА ВЛАСНОМУ сценарії; а те падіння, що було, ішло через ρ(temp), тобто через `temperature_c`, вже наявну ПРЯМИМ стовпцем (data-processing inequality — той самий присуд, що [`05_05 §8.1`](05_05_Slashing_and_Risk_Policy)). Звичайна мікрокліматична різниця фальш-тригерила у 1.8 %; саме лише тепле продовження траєкторії зсувало базову лінію на −0.033 без жодної зміни світу.

🔑 **ЦІНА НАЗВАНА ВГОЛОС:** кластерного передстресового сигналу тепер НЕМАЄ — ні метрики, ні алерту, ні панелі. Порожньо тут означає «ніхто не міряв», НІКОЛИ «стресу немає» ([`00_01 §1.1`](00_01_Vision_Mission_and_Roadmap)). Повний вимір і заборона на відродження живуть у МІСЦІ ДІЇ — над enum-значенням `entropy_anomaly: 6` у `app/models/ews_alert.rb` (саме значення лишене ІСТОРИЧНИМ, бо `EwsAlert#message` є РЕНДЕРОМ архівних рядків); відкрите — [`00_07`](00_07_Action_Plan_Tracker) E.64 (real-signal activation).

### 2.7 Governance Parameter Sync Observability — ⚫ знято зрізом W4

> ⚫ **On-chain-синк параметрів знято цілком 2026-12-03** — воркер `Governance::ParameterSyncWorker`, його крон, лічильник `silkennet_governance_param_rejected_total` і правило `sn-alert-governance-param-rejected` (⚖️ founder «П4 — W4», [`01_03 §4`](01_03_Node_Rulings); [`00_07`](00_07_Action_Plan_Tracker) DOC-T.131). Номер секції лишається адресою, щоб §2.8 не переїхала; тіло — тег `pre-w4-cut-2026-12-03`.
>
> **Що пережило зріз і де воно живе:** сховище `SystemParameter` і межі колишніх on-chain-ключів (`SystemParameter::BOUNDS`; ⊕ межі знято зрізом W1 разом із ключами емісії й Dynamic Tax) — [`04_01`](04_01_Data_Models_and_Entities); черга `web3_low` і її ґейджі — §2.3.

### 2.8 Circuit Breaker метрики (S2.2)

> ⚫ Метрику observability circuit breaker'а (`silkennet_rpc_circuit_breaker_open`, писач `Web3::ResilientClient`) разом із правилом `sn-alert-circuit-breaker` знято зрізом W1 (2026-12-04) з каскадом RPC-фолбеків · тіло — тег `pre-w1-cut-2026-12-04`; сусіда по таблиці — acoustic overflow — знято з HW.30 (абзац «Grafana Alert Rules» нижче).

> ⚫ **Ряд `silkennet_rpc_errors_total`, правило `sn-alert-rpc-errors` і панель «Web3 RPC Errors by Network» (з її рядком-заголовком) знято — ⚖️ founder 2026-12-13, «Зняти все троє (Recommended)»** на подання закритим списком у чаті (опції: ⊥ «Чесна метрика, новий поріг» ⊥ «Лишити, як є»; «Recommended» — рекомендація машини; [`00_07`](00_07_Action_Plan_Tracker) INF.22). Текст опції дослівно: «Знімаю правило з silkennet-alerts.yaml, панель «Web3 RPC errors» з дашборда, реєстрацію метрики й інкременти в with_web3_error_handling (логи лишаються), правлю спеки, README і канон 06_03; імпорт у Grafana — тим самим інструментом, що 12-13. Ціна: якщо повернеться частий ланцюг, метрику доведеться зачати заново. Найслабша ланка: транзитний обрив якоря, що минув у межах ретраїв, лишить слід лише в логах.» **Підстава** (вимір 2026-12-13; переказ подання, звірений із кодом на HEAD): єдиний писач ряду — `with_web3_error_handling` — після W1 стоїть лише на `EthereumAnchorWorker`, а `Ethereum::StateAnchorService` перепіднімає кожну помилку транспорту рядком (`RuntimeError`), тож класові гілки обробника для якоря не спрацьовують ніколи, і правило з панеллю бачили лише нуль; поріг «> 10/хв протягом 2 хв» писали для грошового шляху з частими RPC-викликами, а тижневий якір із ретраями Sidekiq його не досягне й чесним рядом. Сигнал якоря несуть його власні ряди й правила — `sn-alert-anchor-stalled` · `sn-alert-ethereum-anchor-stuck-sent` · `sn-alert-ethereum-anchor-manual-review` · `sn-alert-ethereum-anchor-sample-stale` · `sn-alert-ethereum-anchor-reverted` (реєстр нижче). 📌 Застосування — прочитання машини, не текст опції: (1) імпорт Grafana односторонній (гоча `deploy` §Gotchas #20), тож живе правило знімає не імпорт, а поштучний `DELETE` за перевіреним шляхом гочі `deploy` §Gotchas #29, а панель — імпорт дашборда; (2) з обробника знято й guard `Web3::NodeAnswer.answered?` — він стояв лише перед інкрементом; логування й до того було безумовним, тож поведінка логів та сама; (3) у `answered?` (і в `rejected?` · `already_submitted?`, які кличе лише він) продового читача тепер немає — предикати лишено свідомо як дім меж (а)–(д) гочі `web3-pipeline` #41 для першого нового читача, шапка `Web3::NodeAnswer`. 📌 Прочитання машини після адверсара застосування, не частина присуду: здоровʼя RPC-провайдера частково несе ще `sn-alert-treasury-check-errors` — sampler кожні 15 хв читає баланс гаманця якоря через той самий `ALCHEMY_ETHEREUM_RPC_URL`, — тож обрив на три читання поспіль (30–45 хв) алерт таки дає; лише короткі обриви в межах тижневого прогону лишають слід тільки в логах: найслабша ланка опції точна, а покриття ширше, ніж показало подання. Тіло знятого — git (`git log -S 'sn-alert-rpc-errors' -- deploy/grafana/alerts/`).

**Grafana Alert Rules:** `sn-alert-circuit-breaker` (`> 0`, for 2m) — IaC-дім `deploy/grafana/alerts/silkennet-alerts.yaml`, ✅ імпортовано 2026-08-29 [⊕ 2026-12-04: правило знято зрізом W1 разом із метрикою]. ⊕ Сусід по тому ж проходу — `sn-alert-ccm-mic-fail` (FW.2 CCM MIC-fail, дротований 2026-08-26): його єдина канон-згадка жила в цьому абзаці й ледь не зникла при переписі §2.8. ⛔ **Знято з HW.30** (⚖️ 2026-09-29, пʼєзо з Солдата зрізано — [`02_01 §6`](02_01_Hardware_Architecture_and_BOM)) разом зі споживачами: `silkennet_telemetry_acoustic_overflow_total` + `sn-alert-acoustic-overflow` (байт `acoustic_events` завжди 0, тож 255 не буває), `silkennet_tinyml_threshold_invalid_reports_total` + `sn-alert-tinyml-threshold-invalid` і `silkennet_fauna_skip_reports_total` + `sn-alert-fauna-skip` (TinyML і фауна на Солдаті паркуються — у бітів нема писача; декодування `thr_invalid` і warn-лог лишились у `TelemetryUnpackerService` лише для ECB-кадру, а CCM-декодер обох знято разом із бітами — wire-rev2.2 віддав їх `reset_cause` · `time_uncertain` · `voc_attempt`, FW.66, 2026-10-10). `silkennet_panic_replay_rejected_total` лишається: panic-кадр без писача — тепер сам по собі аномалія, і replay-сторожа — його tripwire.

### 📊 Канонічний реєстр метрик (SSOT)

> 🏷️ **Цей блок і наступний (`📊` · `🎚️`) власного НУМЕРОВАНОГО заголовка не мають, а корпус адресує їх міткою §2.8 — так їх називає й реєстр домів [`00_06 §2`](00_06_SSOT_Documentation_Standard).** ⚠️ Тому читач, що прийшов по реєстр метрик і побачив під §2.8 заголовок про Circuit-Breaker, дивиться НЕ на хибний реф: мітка ширша за нумеровану секцію, і продовження — нижче. ⛔ Не «лагодити» цитувальників поодинці: їх десятки, вони узгоджені з реєстром домів, і масова заміна зламала б саме ту адресу, яку [`00_06`](00_06_SSOT_Documentation_Standard) оголошує канонічною.

> **ЄДИНЕ авторитетне джерело переліку + кількості метрик** — згенеровано з
> `SilkenNet::Metrics::REGISTRY`, verified vs `config/initializers/prometheus.rb`
> 2026-07-19 (додано SILENCE-1 tree-silence пару — dead-man switch Солдата;
> раніше 07-04: GOV.1 bounds-reject + E.60 sweep counters + дожим 3 gauge-дрейфів). Усі інші
> згадки (CLAUDE.md, `config.alloy`, підсекції §2.3–2.7 з обґрунтуванням/alert-прикладами)
> **рефлять сюди**, не дублюють число/перелік.
> При зміні реєстру в коді — **регенерувати таблиці скриптом** (`ruby scripts/metric_registry_table.rb --write`; повний рецепт і його межі — нижче, під таблицями).
> Де інкрементується/оновлюється кожна — `grep -rn "SilkenNet::Metrics::<CONST>" app/`.
>
> **Кількість тут свідомо НЕ записана числом** (⚖️ 2026-08-25, INF.26). Реєстр — це таблиці нижче, і рівно вони гейтовані `metric_registry_doc_sync_spec` (імена + типи, обидва напрямки; з 2026-08-29 — ще й **ярус**, див. врізку нижче). А речення-підсумок гейта не має за побудовою, тож воно й протухло: цей рядок роками стверджував «79 = 45+32+2», доки таблиці під ним регенерувались до 86 = 48+36+2 — тобто секція, яка називає себе **єдиним авторитетним джерелом кількості**, була єдиним місцем, де кількість брехала. Порахувати завжди: `bin/rails runner 'puts SilkenNet::Metrics::REGISTRY.metrics.size'`, або просто прочитати таблиці.

### 🎚️ Два яруси реєстру (⚖️ founder, 2026-08-29 — INF.26)

Кожна метрика належить до одного з двох ярусів, і різниця в **ОБОВʼЯЗКУ**, не у важливості:

| Ярус | Обовʼязок | Як оголошується |
|---|---|---|
| **алертна** | мусить мати **споживача** — alert-правило в `deploy/grafana/alerts/` **або** панель у `deploy/grafana/dashboards/` | дефолт: маркера не несе |
| **діагностична** | споживача мати не мусить | маркер у власному докстрінгу: `[<ID>; diagnostic tier: <подія дротування>]` |

**Що це купує.** Доти будь-яке твердження «ця метрика чиста» про метрику без споживача було **порожнім**: її ніхто не читає, тож і брехати їй нема перед ким. Декларація перетворює «без споживача» з **дефекту** на **оголошений стан** — і тоді гейт судить наявність ДЕКЛАРАЦІЇ, а не наявність алерту. Це лік класу «тихий дефолт»: ні масової чистки (втратили б корисний діагностичний сигнал), ні масового дротування (народили б два десятки алертів, яких ніхто не читає — рівно гейт, що ні на чому не падає, [`00_08 §5`](00_08_Execution_Discipline)).

🔑 **«Споживач», а не «алерт» — і це несуче.** Чимало метрик живуть лише на панелях (обсяг, пул, GC), і це здоровий стан; вимога саме алерту зробила б декларацію обовʼязковою для більшості з них. ⚠️ Отже мітка «алертна» означає «**мусить мати читача**», а не «має алерт-правило» — той самий токен у двох доменах, і плутати їх тут дорого.

🔴 **Подія дротування обовʼязкова, бо саме вона робить виняток ЗВОРОТНИМ.** Декларація без названої події означає «назавжди», а такого ярусу присуд не вводив. Гейт вимагає непорожню подію — але судить її **наявність, ніколи настання**: `back`-умова є передбаченням, і протухлий виняток виглядає точно як живий (`ssot-maintenance` §Guard-craft #53). Перечитувати їх — робота ревʼювера, не машини.

⛔ **Декларація легітимна ЛИШЕ там, де питання справді немає.** Реєстр енфорсить **паритет, ніколи законність** (§Guard-craft #74): на грошовому, слешинговому, MRV-доказовому чи безпековому шляху «діагностична» **узаконює діру**, і гейт не відрізнить її від чесної. Виміряно на цьому ж проході: метрика `fw2_fc_degraded_reports_total` (nonce-гарантія пристрою відпала, прошивка передає далі) спокусливо читалась як «діагностична» — і дістала споживача.

Носій — `spec/quality/metric_registry_doc_sync_spec.rb` (чотири осі: споживач ⊥ протухла декларація ⊥ названа подія ⊥ парність колонки `Ярус`); колонка виводиться з докстрінгів скриптом регенерації, руками її не правлять.

**Counters:**

| Metric | Ярус | Labels | Призначення |
|---|---|---|---|
| `silkennet_actuator_stuck_recovered_total` | діагностична | `device_type` | Actuators found recorded active past their command window and reset by the safety sweep |
| `silkennet_coap_packets_received_total` | алертна | `status` | Total CoAP UDP packets received by the telemetry daemon. Читачі — панель «Telemetry Ingest Rate», warning-правило `sn-alert-qatt-bad-signature` (`attest_bad_signature` · `attest_bad_stored_key` · `device_event_rejected`, [`03_05 §2.2`](03_05_Hardware_Symmetric_Crypto_and_Security) · §2.2а) і P0 `sn-alert-wire-era-mismatch` (`wire_era_mismatch` — спроби, не пакети: батч чекає в повторах; там само) |
| `silkennet_dci_categorical_mismatch_total` | алертна | — | FW.66: telemetry packets whose claimed band status disagrees with the server raw z band membership (an observation, mostly an honest Lorenz-chain desync, not a fraud page). ⚖️ founder 2026-10-05: алерту немає свідомо — читач панель «Telemetry Ingest Rate»; ярус «алертна» означає «має читача», не «будить» |
| `silkennet_ethereum_anchor_reverted_total` | алертна | — | EthereumAnchor storeStateRoot txs that reverted on-chain (ARCH.66) |
| `silkennet_ews_alerts_total` | діагностична | `alert_type` | Total EWS alerts created — [INF.26] «created», бо інкремент живе в `after_create_commit`; доставка ([`ARCH.60`](00_07_Action_Plan_Tracker)) — окрема подія й власного лічильника не має |
| `silkennet_fw2_fc_degraded_reports_total` | алертна | — | FW.2 telemetry packets reporting a lost FC high-water invariant (Flash refusing writes; per-DID attribution in logs) |
| `silkennet_gateways_offline_total` | алертна | `cluster_id` | Total gateway offline transitions detected by the staleness sweeper (queen_offline alerts), by cluster. Читач — `sn-alert-gateway-flapping`: вікно правила мусить уміщати більше вікон живості, ніж його поріг, бо окрема Королева дає щонайбільше один перехід на вікно (пін пари — `gateway_staleness_sweep_worker_spec`). Ряд кожного кластера зі шлюзами існує з нуля: його народжує `publish_state`, ще до першого скрейпу. ⚠️ Королев одного кластера не розводить: кілька, що замовкли по разу, ростять його так само, як мерехтіння, — опис правила шле звірити UID |
| `silkennet_gp_conformance_mismatch_total` | алертна | — | FW.66: CCM frames whose device status-byte claim disagreed with the server growth-points recompute; the frame's points were withheld (not a fraud page). ⚖️ founder 2026-10-10 («утримання» GP, [`03_04 §7.3`](03_04_mruby_Lorenz_Attractor)): читач — warning-правило `sn-alert-gp-conformance-mismatch`, fraud-лічильника не торкається |
| `silkennet_helium_sos_received_total` | алертна | `outcome` | Queen SOS frames received via the Helium webhook, by processing outcome |
| `silkennet_ota_chunks_sent_total` | діагностична | `firmware_version` | OTA chunk **DELIVERIES** served to polling gateways — re-poll лічиться ПОВТОРНО за дизайном (stateless chunk-server), тобто це downlink-ТРАФІК, ніколи не прогрес унікальних чанків [INF.26] |
| `silkennet_panic_replay_rejected_total` | алертна | `attested` | Panic packets rejected as replay via SEC.10 Frame Counter nonce (Postgres unique-insert, SEC.39). Поділ за `attested` — той самий, що в `silkennet_telemetry_fraud_detected_total` |
| `silkennet_partition_maintenance_failures_total` | алертна | — | PartitionMaintenanceWorker run failures (missing partition → rows silently land in the _default leaf, which then blocks CREATE PARTITION for that month permanently) |
| `silkennet_qatt_nonce_fallback_total` | алертна | — | Total Queen-attestation batch nonce checks falling back from Redis to the Postgres nonce table (Redis outage indicator; SEC.39) |
| `silkennet_telemetry_ccm_decrypt_ok_total` | діагностична | — | FW.2 CCM packets successfully decrypted with valid MIC |
| `silkennet_telemetry_ccm_fc_replay_rejected_total` | алертна | — | SEC.40: CCM packets rejected by the per-(DID, key epoch) sliding replay window — a duplicate inside the window or a frame counter below it. ⚖️ founder 2026-10-05: вікно в просторі FC, не в часі (доти — кеш на 25 год, після якого повтор проходив); підлогу після відкату БД піднімає `keys:fence_ccm_window` ([`06_06 §5.8`](06_06_Disaster_Recovery_and_Backup)) |
| `silkennet_telemetry_ccm_mic_fail_total` | алертна | `attested` | FW.2 CCM packets rejected due to MIC verification failure. Поділ за `attested` — той самий, що в `silkennet_telemetry_fraud_detected_total` |
| `silkennet_telemetry_firmware_mismatch_total` | діагностична | — | ARCH.59: committed telemetry frames whose reported contract id differs from the latest active Tree firmware, on trees that are not mid-OTA (an observation, no state change) [ARCH.59; diagnostic tier: no consumer until a typed Tree release meets a live fleet — this number then decides the two fw_pending legs, and a rollout alone raises it on every not-yet-updated tree] |
| `silkennet_telemetry_fraud_detected_total` | алертна | `attested` | Telemetry packets rejected (sensor noise, unknown or mismatched DID) or flagged (metabolic divergence — not every flag is tamper); категорійна DCI-розбіжність з 2026-10-05 має власний лічильник і P0 не будить (⚖️ FW.66). P0 читає лише `attested="true"` — кадри підписаного батча; непідписане — warning `sn-alert-unattested-rejects` (підстава — [`03_05 §2.2`](03_05_Hardware_Symmetric_Crypto_and_Security)) |
| `silkennet_telemetry_processed_total` | алертна | — | Total telemetry chunks processed by TelemetryUnpackerService |
| `silkennet_treasury_check_errors_total` | алертна | `network`, `signer` | Total treasury monitoring RPC errors |
| `silkennet_tree_silence_total` | діагностична | — | Total tree silence transitions detected by the staleness sweeper (per-tree field_audit escalations) |
**Gauges:**

| Metric | Ярус | Labels | Призначення |
|---|---|---|---|
| `silkennet_anchor_missed_weeks` | алертна | — | Скількох тижневих печаток L1 бракує на цю мить: повні тижні понад добу запасу від `created_at` останньої `:confirmed`, а доки жодної не підтверджено — від першої спроби broadcast (0 — за розкладом або якір до broadcast ще не доходив); пише `EthereumAnchorSamplerWorker`, свіжість — штамп `…_ethereum_anchor_sample_timestamp_seconds`, споживач `sn-alert-anchor-stalled`. ⊕ 2026-12-24 [ARCH.66]: доти — лічильник `…_missed_weeks_total` у тілі тижневої джоби, і ретраї множили розрив |
| `silkennet_cluster_tree_count_drift` | алертна | `cluster_id` | Live active-tree COUNT minus the denormalized active_trees_count (absent = no drift recorded since process start; reset to 0 by the next in-sync pass; nonzero means the displayed tree count is wrong) — ряд лише з розбіжністю, скидання — у ⊕ 2026-12-09 §2.9 |
| `silkennet_db_pool_connections` | алертна | `database` | Number of active (checked out) database connections |
| `silkennet_db_pool_idle` | алертна | `database` | Number of idle database connections in the pool |
| `silkennet_db_pool_size` | алертна | `database` | Maximum number of connections in the database pool |
| `silkennet_db_pool_waiting` | алертна | `database` | Number of threads waiting for a database connection |
| `silkennet_ethereum_anchor_manual_review_depth` | алертна | — | Count of EthereumAnchor rows escalated to :manual_review (unconfirmed seal awaiting human check, ARCH.66) |
| `silkennet_ethereum_anchor_sample_timestamp_seconds` | алертна | — | Unix-час ЗАВЕРШЕНОГО зрізу глибин у `EthereumAnchorSamplerWorker` (cron `*/15`) — свідок свіжості двох глибин якоря поруч (`…_stuck_sent_depth` · `…_manual_review_depth`) і `silkennet_anchor_missed_weeks`; споживач `sn-alert-ethereum-anchor-sample-stale` (2 год — вікно `min_over_time[2h]` правила stuck-sent; `for: 30m`). 🔴 Усі три в нормі нуль, тож мертвий семплер заморожує їх саме на значенні, яке правила читають як здоровʼя. Штамп ставиться ПІСЛЯ всіх трьох: не просувається ні коли семплер не біг, ні коли кинув на зрізі. ⛔ Правило без `> 0` — підстава та сама, що в `sn-alert-tree-sweep-stale` (коментар над правилом у `deploy/grafana/alerts/silkennet-alerts.yaml`: безлейблова серія живе з 0.0 від старту процесу, і `max by (slot)` уже робить роботу фільтра); доти фраза слала на штамп грошового монітора, знятий зрізом W1. ⚠️ Збій ЧИТАННЯ газу гаманця якоря штамп не засвідчує: той самий семплер ПІСЛЯ штампа пише `oracle_balance` і відношення до порога під парою ethereum/anchor, і голос того збою — `silkennet_treasury_check_errors_total`; коли ж семплер не біжить зовсім, застигає й газ, і свідок тоді — цей штамп |
| `silkennet_ethereum_anchor_stuck_sent_depth` | алертна | — | Count of EthereumAnchor rows stuck in :sent past the confirmation-poll SLA (ARCH.66) |
| `silkennet_gateway_attest_lapsed` | алертна | — | Online QATT-capable gateways whose last Ed25519-attested batch is older than the lapse window |
| `silkennet_gateways_faulty` | алертна | `cluster_id` | Скільки Королев `faulty` у кластері, якого не чує ЖОДНА; нуль — чує хоч одна. Ставить кожен прохід свіпу і старт job-процесу. ⛔ Не число на весь флот: стану списання в шлюзу немає ([`00_07`](00_07_Action_Plan_Tracker) ARCH.76), тож замінена Королева тримала б P0 запаленим, а наступна справжня смерть міняла б лише число |
| `silkennet_gateways_not_polling` | алертна | `cluster_id` | Скільки Королев кластера чути (`Gateway.online`), а чинного poll-а від них немає довше за вікно живості або не було ніколи (`Gateway.polling`); нуль — по накази приходить кожна, яку чути. Ставить той самий `publish_state`, що й ряд вище, — щопроходу свіпу й на старті job-процесу. Читач — `sn-alert-gateway-not-polling`; звідки його поріг — [`06_08 §1.3`](06_08_Resilience_and_Failover_Policy) [INF.17] |
| `silkennet_m2m_nonce_fallback_timestamp_seconds` | алертна | — | Unix time of the last M2M nonce check that fell back from Redis to the Postgres nonce table (Redis outage indicator; SEC.39; 0 = none since process start) |
| `silkennet_oracle_balance` | алертна | `network`, `signer` | Oracle wallet balance in native currency (wei) |
| `silkennet_oracle_balance_ratio` | алертна | `network`, `signer` | Oracle balance as ratio to minimum threshold (below 1.0 = critical) |
| `silkennet_partition_default_occupied` | алертна | `table` | [ARCH.70] `1` = DEFAULT-лист таблиці тримає бодай один рядок. **Не вісь росту, а вісь ПОЛОМКИ:** такий рядок назавжди блокує `CREATE ... PARTITION OF` для свого місяця (`PG::CheckViolation`), ретраї не лікують, і прохід воркера падає щодня — а разом із ним замерзають два гейджі нижче, бо семпл стоїть ПІСЛЯ циклу. Величина свідомо бінарна (`EXISTS`, не `count`): рішення оператора не залежить від кількості, а скан розрослого DEFAULT коштував би саме в інциденті. `0` = очікуване здоровʼя; рунбук — [`06_06 §5.5`](06_06_Disaster_Recovery_and_Backup) |
| `silkennet_partition_sample_timestamp_seconds` | алертна | — | [ARCH.70] Unix-час останнього успішного семплу росту — свідок СВІЖОСТІ двох гейджів нижче. Без нього обидва вакуумні: cron наповнює їх у живому процесі, тож зупинка воркера серію не прибирає, а ЗАМОРОЖУЄ, і алерти лишаються зеленими |
| `silkennet_partitioned_table_bytes` | алертна | `table` | [ARCH.70] Байти RANGE-таблиці разом з усіма партиціями, індексами й TOAST. Диск межею НЕ є (`disk_autoresize`) — це вісь ЦІНИ: PD_SSD, розмір 30 бекапів, час DR-відновлення ([`06_06`](06_06_Disaster_Recovery_and_Backup)) |
| `silkennet_partitions` | алертна | `table` | [ARCH.70] Листові партиції RANGE-таблиці. Монотонний ЗА ПОБУДОВОЮ (автоматичного дропу в `app/`/`lib/` немає; ручний DETACH рунбука [`06_06 §5.5`](06_06_Disaster_Recovery_and_Backup) — єдиний виняток, і він оператор-ініційований). 🔴 **Це НЕ «місяці накопиченої історії», і різниця не косметична, бо на цьому числі стоїть тригер будувати дроп під ухвалену ширину вікна (⚖️ 2026-11-04, [`04_01`](04_01_Data_Models_and_Entities) DOC.8):** серед листів завжди є DEFAULT (місяцем не є ніколи) і — коли воркер біжить — УСЕ його вікно, а поточний місяць іще неповний. ⚠️ **Вікно вже змінювалось, тож поправку виводь із `PartitionMaintenanceWorker#perform`, а не з числа тут:** з 2026-09-01 воно накриває попередній+поточний+наступний (доти поточний+наступний), бо `db:seed` і load-test датують записи минулим і 1-3 числа цілили в непокритий місяць. Тобто число більше за кількість місяців із даними на 1 (лише DEFAULT) і до +3 при повному вікні, а поправку задає не формула, а факт, чи відпрацював воркер і якою була його ширина. Місяці з даними лічити прямо: `SELECT count(DISTINCT date_trunc('month', created_at)) FROM telemetry_logs`. ⊕ Алерт-правила ЧЕТВІРКИ (`sn-alert-partition-count-unbounded` · `sn-alert-partitioned-table-growth` · `sn-alert-partition-sampler-stale` · `sn-alert-partition-default-occupied` — останнє не про ріст, а про поломку) живуть в IaC-домі `deploy/grafana/alerts/silkennet-alerts.yaml` — пороги там, не тут; ⛔ добирати їх глобом `sn-alert-partition-*` НЕ можна: він захоплює чуже (`-maintenance-failed`) і пропускає своє (`partitioned-` не має дефіса після `partition`), тобто помиляється в обидва боки |
| `silkennet_process_resident_memory_bytes` | алертна | — | Resident set size (RSS) of the scraped process in bytes (Linux /proc; 0 elsewhere) |
| `silkennet_puma_backlog` | алертна | — | Puma requests waiting for a free thread (backlog; sustained >0 = under-provisioned) |
| `silkennet_puma_max_threads` | алертна | — | Puma configured max threads (pool ceiling) |
| `silkennet_puma_pool_capacity` | алертна | — | Puma free thread-pool capacity (0 = saturated → requests queue in backlog) |
| `silkennet_puma_running_threads` | алертна | — | Puma worker threads currently spawned (busy + idle) |
| `silkennet_rate_limit_store_error_timestamp_seconds` | алертна | — | **[INF.22]** Unix-час останньої операції cache-store'у Rack::Attack, проковтнутої failsafe'ом `RedisCacheStore` (0 — від старту процесу жодної). 🔴 Не деградація, а ВІДСУТНІСТЬ щита: фолбеку тут немає, `nil`-читання невідрізненне від «нуль страйків», тож throttle не рахує й fail2ban не банить — мовчки, з порожнім логом. ⛔ Ярус НЕ діагностичний і не сміє ним стати (безпековий шлях — [INF.26] судить, що там декларація узаконює діру). Споживач — `sn-alert-rate-limit-store-errors`; писач — `error_handler` у `config/initializers/rack_attack.rb`. ⚠️ Час, а не лічильник: реєстр web-ролі ПО-ВОРКЕРНИЙ, і під `increase()` кожен перескок між воркерами читався б як новий приріст (§2.9, стеля (а)). ⊕ Обробник **ПЕРЕКРИВ** дефолтний `RedisCacheStore::DEFAULT_ERROR_HANDLER`, отже вся видимість цього класу висить на ОДНОМУ цьому правилі. Дефолт віддавав би помилку в `Rails.error`, а звідти вона йде в Sentry (§1.3), тож перекриття — РОЗМІН: метрика з правилом замість події ([`00_07`](00_07_Action_Plan_Tracker) INF.22) |
| `silkennet_ruby_gc_count` | алертна | — | Total Ruby GC runs since process start (GC.stat[:count]) |
| `silkennet_ruby_gc_heap_live_slots` | алертна | — | Live objects on the Ruby heap (GC.stat[:heap_live_slots]); sustained growth = leak |
| `silkennet_ruby_gc_major_count` | алертна | — | Major Ruby GC runs since process start (GC.stat[:major_gc_count]) |
| `silkennet_ruby_threads` | алертна | — | Live Ruby threads in the process (Thread.list.size); sustained growth = thread leak |
| `silkennet_sidekiq_dead_set_size` | алертна | — | Current size of the Sidekiq DeadSet (jobs that exhausted all retries) |
| `silkennet_sidekiq_queue_latency_seconds` | алертна | `queue` | Latency (age of oldest job) in a Sidekiq queue |
| `silkennet_sidekiq_queue_size` | алертна | `queue` | Current size of a Sidekiq queue |
| `silkennet_sidekiq_sample_timestamp_seconds` | алертна | — | Unix time of the last complete read of the Sidekiq queues and DeadSet from Redis (freshness witness for the queue-size, queue-latency and DeadSet gauges) |
| `silkennet_tree_sweep_timestamp_seconds` | алертна | — | **[S2.4 · SILENCE-1, 2026-09-05]** Unix-час ЗАВЕРШЕНОГО проходу tree-staleness — свідок свіжості гейджа вище. 🔴 Без нього в dead-man switch не було ВЛАСНОГО dead-man'а: помер `TreeStalenessSweepWorker` → `trees_silent` замерзає → `sn-alert-trees-silent` мовчить у зелене, тобто механізм, що ловить тишу, сам стає тихим. ⛔ Штамп ставиться ПІСЛЯ обох операцій проходу, не на старті: інакше падіння на середині лишало б свіжий штамп над застиглим числом і брехало б переконливіше за відсутність. Форма — та сама, що `silkennet_partition_sample_timestamp_seconds` (ратифікована ARCH.70), і взята свідомо замість `noDataState: NoData` (⚖️ У-ВЕЙ 09-05) |
| `silkennet_trees_silent` | алертна | — | Скільки повісток «дерево мовчить» відкрито (`field_audit`, ключ `tree_silent`), а не скільки дерев мовчить: у глухому кластері повісток свідомо немає, а про нього каже P0. Ставить кожен прохід свіпу і старт job-процесу. ⚠️ **Свідок свіжості — рядок нижче:** без нього застигле число читалось би як «тиші немає» |
**Histograms:**

| Metric | Ярус | Labels | Призначення |
|---|---|---|---|
| `silkennet_lorenz_computation_duration_seconds` | діагностична | — | Lorenz attractor server-side computation time (Float IEEE-754, 250 iterations) |
| `silkennet_telemetry_coma_trace_gap_seconds` | діагностична | — | FW.49: time since a tree's previous reception for a CCM frame carrying the raw delta_t sentinel while its time is known and its EMA measured, the trace a brownout coma leaves on the Standby build; _count counts such frames [FW.49; diagnostic tier: no consumer until the first radio frames of the Standby build are read against the FW.49 verdicts — a panel then, an alert only by a new verdict; it misses frost-deferred and deep comas while no contaminant is shown reachable on the Standby build, so read the count as a floor] |
| `silkennet_telemetry_delta_t_coverage_ratio` | діагностична | — | SEC.42 (b): sum of a tree's raw delta_t over the time since its previous reception [SEC.42; diagnostic tier: no alert until a strictness verdict picks the threshold from this field distribution — frame loss, frost-deferred TX and a KEYL forger all pull it down] |
| `silkennet_telemetry_ema_recurrence_deviation_seconds` | діагностична | `side` | SEC.42 (b), second axis: how far a CCM frame's wire EMA delta_t sits from the firmware EMA recurrence predicted from the previous frame of the same tree, seconds; side=short means the EMA is shorter than allowed, i.e. towards more points [SEC.42; diagnostic tier: no alert until a strictness verdict picks the threshold from this field distribution — a frost-deferred TX moves the EMA without a frame (either side), a reset before the save loses one EMA step (near zero), a KEYL forger holding the EMA below the raw stream reads short on every judged pair] |
**Регенерація таблиць** (після зміни реєстру метрик у коді):

```bash
ruby scripts/metric_registry_table.rb            # dry-run: чи розійшлось
ruby scripts/metric_registry_table.rb --write    # застосувати
```

🔴 **Однорядковика тут більше немає, і це не косметика — він ЗНИЩУВАВ канон** (⚖️ 2026-08-29, INF.26). Стара команда друкувала рядок ЦІЛКОМ, тобто перезаписувала й колонку `Призначення`; вимір того дня показав, що **дванадцять** комірок дописані руками поверх докстрінга — до +1210 символів на рядок, і саме там живуть підстави присудів (чому `silkennet_partitions` лічить ЛИСТИ, а не місяці історії — а на цьому числі стоїть ⚖️ ширини вікна ретеншну; чому флоат виплат окремий від газу). Тобто задокументована процедура, виконана ДОСЛІВНО, стирала їх мовчки, і жоден гейт цього не бачив: усі вони судять імена й типи, ніколи прозу.

**Скрипт розводить колонки за ВЛАСНІСТЮ:** `Metric` · `Ярус` · `Labels` виводяться з коду й переписуються завжди; `Призначення` є канон-прозою й не чіпається ніколи (для НОВОГО рядка засівається докстрінгом). ⚠️ Він не судить, чи проза ще правдива — лише не дає її затерти.

⛔ **Три гарди в ньому куплені власними промахами, і знімати їх не можна.** (1) *Ідемпотентність*: перша редакція читала прозу регексом між роздільниками, і на вже-регенерованому рядку той захоплював `Labels | Призначення`, тож ДРУГИЙ прогін задвоював стовпчик — тепер поле береться позиційно, а кількість колонок перевіряється. (2) *Збереження прози*: межа таблиці бралась «до `---`», тож секція, яку ви зараз читаєте, опинилась усередині захопленого тіла `Histograms` і **зникла при перебудові, не потрапивши в жоден коміт** — тепер блок обмежений суцільними `|`-рядками. (3) *Незалежність гарда*: перша редакція гарда (2) виводила «не-табличні рядки» з тієї самої межі — тобто ділила з дефектом його сліпоту й пропускала мутацію ЗЕЛЕНОЮ; тепер визначення незалежне (рядок не починається з `|`).

---

### 2.9 Industrial-Grade Hardening (аналіз 2026-05-29)

Аудит чинного стеку (Grafana Alloy → Grafana Cloud) на production-grade зрілість. Архітектура **достатня** (WAL-буферизація, Basic Auth, всі черги + повний реєстр §2.8); бракувало лише атрибуції та захисних гейтів — закрито нижче (`external_labels`, `queue_config`+explicit WAL, cardinality budget, CI-валідація, runtime-метрики).

**✅ Зроблено зараз (`config.alloy`):**
- **`external_labels`** на `remote_write` — `service` / `source` / `env` (з `RAILS_ENV`) / **`slot`** (з `DEPLOYMENT_SLOT`). 🔴 **Розводить слоти ЛИШЕ `slot`:** `env` константна (`RAILS_ENV` = production в обох слотах свідомо). ⊕ **`DEPLOYMENT_SLOT` більше не accessory-only [INF.27, 2026-08-30]:** та сама змінна тепер оголошена й у ГЛОБАЛЬНОМУ `env.clear` обох маніфестів, тобто доступна Rails-ролям — звідти її читає `SilkenNet::DeploymentSlot` і мітить нею Sentry-`environment`, namespace кешу, обидва бакети ActiveStorage і поле `slot` у JSON-логу. Тобто мітка спостережуваності й мітка застосунку — ОДНЕ значення, і телеметрія більше не є єдиною поверхнею, що вміє розрізнити слоти. Носій — `spec/deploy/deployment_slot_axis_spec.rb` ([`00_06 §3`](00_06_SSOT_Documentation_Standard)). ⊕ Споживач `slot`: дашборд фільтрує (`{slot=~"$slot"}`), алерти РОЗЩЕПЛЮЮТЬ (`by (slot)`) — різниця не стильова, див. S2.4. Без них серії з prod/canopy зливаються в Grafana Cloud. ✅ **Мітку `release` ЗНЯТО 2026-08-30 (S2.4):** `RELEASE_VERSION` ніколи не постачався в accessory-env, тож мітка була порожня й дропалась — мертва external_label із наміром без механізму; а дротування дрейфувало б ЗА ПОБУДОВОЮ (accessory бутиться окремо від деплою, env-знімок черствіє між релізами). Канонічна форма, ЯКЩО release-атрибуція колись знадобиться, — gauge `silkennet_build_info{version=…}` із САМОГО процесу (завжди свіжий, переживає будь-який механізм скрейпу); пускач = перший живий інцидент із питанням «який реліз це зламав», записано в `config.alloy`.
- **`scrape_timeout = 10s`** явно (< 15s interval).
- Header-коментар більше не дублює реєстр метрик — реф на §2.8 (DRY).
- **CI-gate `alloy_config_validate`** (`.github/workflows/ci.yml` → `CI · Code`) — `grafana/alloy:v1.16.3 fmt` парсить `config.alloy` (образ **запінено** — версія синхронна з `config/deploy.yml` `accessories.alloy`; bump оновлює обидва разом, INF.14); **path-gated** під `alloy`-домен (`changes`-job; периметр розширено 2026-08-30 [OPS.37] — крім `deploy/**` він тепер тягне `config/deploy*.yml`, `.kamal/**`, `terraform/compute.tf`, бо ТА САМА джоба несе ще й `deploy_secret_scan`, чиї предмети лежать саме там); River parse-error = **red CI замість crash-loop accessory** на деплої.
- **`queue_config` + явний `wal`** на `remote_write` (`config.alloy`) — shard fan-out `1→50` + batch-sizing дають backpressure при сповільненні Grafana Cloud замість необмеженого росту пам'яті; WAL-вікно (~2h truncate) тепер явне й тюнабельне. Конкретні значення — у `config.alloy` (SSOT), тут не дублюються (drift).
- **Cardinality budget** (`config.alloy`, `prometheus.relabel`) — `labeldrop` per-identity міток (`did`/`tree_id`/`wallet_address`/`tx_hash`) перед `remote_write`. Реєстр (§2.8) свідомо bounded — єдина growth-вісь `cluster_id` **лишається** легітимною; guard не дає випадковій майбутній per-DID мітці тихо підірвати active-series біллінг (Grafana Cloud біллить за series/DPM). Нульовий ефект сьогодні (таких міток нема) — стоячий запобіжник на write-boundary. 🔴 **Власники осі — `silkennet_cluster_tree_count_drift`** (SLASH-1; предмет — показ лічильника дерев, тригер слешингу, який він годував, пішов зрізом W2) **і трійця про Королев `silkennet_gateways_faulty` · `silkennet_gateways_offline_total` · `silkennet_gateways_not_polling`** (ARCH.54 · INF.17; ряд на кластер, бо злиті кластери глушать один одного), і назвати їх тут обов'язково: ⛔ per-forest entropy, якою цю вісь виправдовували, більше не існує — увесь тракт знято 2026-09-05 (§2.6). Вісь жива, її НАЗВАНИЙ привід мертвий, і жоден гейт на це не червоніє, бо обидва твердження валідні поодинці.
- **Process/runtime метрики** (`prometheus.rb` §2.9, 9 gauges) — Ruby VM/GC/RSS/Puma-threads, `sample_process_runtime!` на кожен scrape. 🔴 **DB-pool ґейджі мовчали ВІД НАРОДЖЕННЯ, і твердження «Bonus fix: `sample_connection_pool!` тепер викликається» було правдивим лише наполовину** [виміряно з ЖИВОГО стека 2026-09-03]: викликається він справді (рядком вище за `sample_process_runtime!` у тому самому колекторі), але кликав `ActiveRecord::Base.connection_handler.all_connection_pools`, якого на Rails 8.1 **не існує**, — тож кожен скрейп кидав `NoMethodError`, а власний `rescue StandardError` ловив його в `logger.warn`. Наслідок: `silkennet_db_pool_{size,connections,idle,waiting}` не мали ЖОДНОЇ серії ніколи, а P2-правило `sn-alert-db-pool-saturation` стояло над неіснуючою метрикою [⊕ 2026-12-24: правило знято — і над живою метрикою воно мовчало б: чекало понад пʼять тредів у черзі по зʼєднання, а в кожній ролі обох слотів тредів менше, ніж зʼєднань у пулі, тож черги не буває; панелі «DB Pool …» лишаються]. ⚠️ **Чому не червоніло ніде:** сусід по колектору віддавав свої 9 серій, тож «метрики рендеряться» було правдою; покриття теж зелене, бо request-спека на `/metrics` ці рядки ВИКОНУВАЛА — включно з `rescue` (покриття міряє виконання, не успіх); а `grafana_alerts_spec` судить, що метрика є в РЕЄСТРІ, тобто оголошена, — не що її бодай раз `set`. Лік: `each_connection_pool` (без аргументу, тож переживе зміну ролей). Носій — `spec/middleware/prometheus_collector_spec.rb` §«DB-pool gauge refresh», і форма піна несуча: рівно ЗНАЧЕННЯ в тілі відповіді, бо пін на «не кинуло» вакуумний за наявності `rescue`, а пін на саме імʼя — теж (prometheus-client друкує `# HELP`/`# TYPE` і для ґейджа без жодного значення).
- **Multi-process scrape topology (2026-07-04, INF.14/INF.17).** Prometheus-реєстр — **in-process**: web:80 фізично не бачить інкрементів Sidekiq-воркерів (mint/slash/payout SLO, CCM/QATT-security, dead-man switch) та CoAP-демона — до цього фіксу всі ці серії були вічними нулями web-процесу, і жоден P0-алерт не міг спрацювати. Фікс: кожен процес віддає власний `/metrics` — job/coap піднімають embedded-експортер `SilkenNet::MetricsExporter` (Puma::Server + той самий `PrometheusCollector`; Sidekiq `on(:startup)` 9394 / демон 9395), Alloy скрейпить **пʼять таргетів** із лейблом `process` (`config.alloy`; три production + два canopy з 2026-09-03 — цей абзац описував епоху ДО canopy-таргетів і суперечив сусіднім булетам того ж §, а пін тримає пʼять: `alloy_scrape_topology_spec`); ⚖️ **[OPS.37 2026-08-30] адресація таргетів РАТИФІКОВАНА: per-role `network-alias` у спільній docker-мережі `kamal`** (`servers.<role>.options` ідуть дослівно в `docker run` після хардкодженого `--network kamal`; accessory живе в тій самій мережі за замовчуванням — kamal-2.12.0 `DEFAULT_NETWORK`). Алias — не порт: у роллінг-вікні старий і новий контейнер ділять його легально (виміряно живим експериментом: DNS віддає обидва IP, після stop — конвергує), тож клас «start_new_version падає на allocated port» сюди структурно не переноситься; алias вмирає з контейнером → NXDOMAIN → `up=0` → `sn-alert-scrape-target-down` за призначенням. Відхилено з виміром: published-порти ламають роллінг (спроба 2026-08-29, відкочено) ⊥ docker-socket — прямий чи через socket-proxy — віддає env-read усіх контейнерів включно з money-набором ключів підпису job-ролі (haproxy-шаблон tecnativa гейтить весь префікс `/containers` ОДНИМ regex — list і inspect нероздільні). ⚠️ **Периметр ПЕРШОЇ відмови — РОЛЬ, ЩО РОЛЛИТЬСЯ, і межа несуча:** accessory не роллиться взагалі (`kamal accessory boot` не робить `start_new_version` до `stop_old_version`), тож підстава «port is already allocated» на нього не переноситься — canopy-Redis публікує `6379` **легітимно** (`config/deploy.canopy.yml`; хост не має зовнішньої адреси, інтерфейс VPC-внутрішній). Читати цю відмову як «published-порти заборонені» без межі означає забороняти вже відвантажену конфігурацію. ⊕ [2026-12-24] Серед ролей, що роллятся, порт хоста тримає одна — `coap` (`5683/udp`: kamal-proxy UDP не вміє), і на другому production-прогоні цей клас вистрілив би саме нею; старий контейнер тепер спершу зупиняє `.kamal/hooks/pre-app-boot` ([`06_01 §Kamal`](06_01_Deployment_Kamal_Terraform)). Обидві половини механізму (таргети `config.alloy` ⟷ аліаси `config/deploy.yml`) стереже крос-файловий пін `spec/deploy/alloy_scrape_topology_spec.rb`; пускач accessory — крок «Ensure Alloy accessory is running» в обох deploy-воркфлоу (`kamal accessory boot` ідемпотентний; зміна `config.alloy` = свідомий `kamal accessory reboot alloy`). 🔴 **Alloy-контейнер ОДИН на два слоти, і до 2026-08-31 canopy-крок мовчки перемарковував ПРОДОВІ серії** (⚖️ founder, знайдено прогоном `kamal config -d canopy`, механізм звірено з джерелом kamal 2.12): `Kamal::Configuration::Accessory#service_name` = `"#{config.service}-#{name}"`, а `config.service` **не несе destination** (`service_and_destination` існує, але вживається лише для каталогу застосунку) ⇒ обидва призначення дають `silken_net-alloy`; canopy-override чіпав лише `env.clear`, тож `host` лишався базовим ⇒ той самий контейнер на тому самому хості; а `kamal accessory boot` ідемпотентний **ПРОПУСКОМ** («Skipping … a container already exists», жовтим, exit 0) ⇒ мітку вигравав слот, що встиг **першим**, а це canopy (кожен push у main проти релізу). 🔑 І це була чиста втрата, бо **canopy тоді не мав жодної цілі скрейпу** (до 2026-09-03 — булет нижче): `config.alloy` скрейпить три `silken-*` `network-alias`-імені, а ролі canopy несуть власні `canopy-*` аліаси, дизʼюнктні з ними ([`00_07`](00_07_Action_Plan_Tracker) OPS.37, 2026-09-02; доти canopy був alias-less через масив-форму `servers:`) — носій `spec/deploy/alloy_scrape_topology_spec.rb`. Лік — крок кличе `kamal accessory boot alloy` **без** `-d canopy`, тож мітка збігається з тим, що скрейпиться; canopy `accessories:`-override знято. ⚠️ Залишок названо: canopy не може «не оголосити» успадкований accessory (deep_merge = keys-UNION, форми видалення немає), тож `kamal setup -d canopy` підняв би його — Фаза 3 свідомо каже `kamal deploy -d canopy`, який accessories не чіпає. Носій — `spec/deploy/alloy_scrape_topology_spec.rb` §«the ONE-Alloy invariant». Queue/DeadSet-гейджі (Redis-глобальний факт) семплить лише job (`refresh_sidekiq_gauges if Sidekiq.server?`) — інакше три ідентичні серії = потрійний page; alert-вирази додатково max-обгорнуті. Демон-рівень статусів `coap_packets` (`enqueued`/`malformed`/`unknown_route`/`oversized` — трункейт ядром, який інакше маскується під MIC-fail «fraud») не перетинається з воркер-рівнем. Puma-API-дрейф ловить спека реальним HTTP (`spec/lib/silken_net/metrics_exporter_spec.rb`). **Свідомі стелі:** (а) web-процес у cluster-режимі (`WEB_CONCURRENCY>1`) фрагментує реєстр між форкнутими воркерами (scrape бачить один випадковий); при потребі точності — `DirectFileStore` всередині web-контейнера (крос-контейнерно він не працює: спільних volumes між ролями немає). 🔴 **Лічильник, який пише web-роль, під `increase()` бреше і величиною, і ВЕРДИКТОМ** [INF.22, 2026-12-24]: кожен перескок між воркерами читається як reset+приріст, тож число завищене, а після ОДНОГО збою лічильники воркерів лишаються різними, і правило горить до перезапуску контейнера, ховаючи наступний збій (симуляція з двома воркерами: 23 години з 23). Тому подію web-ролі читають часом останнього випадку: `sn-alert-rate-limit-store-errors` і `sn-alert-m2m-nonce-fallback` = `time() - max(max_over_time(…[10m])) < 600`, і гаснуть вони самі. `for` у критичного правила цієї форми не коротший за вікно виразу: після ОДНОГО випадку вираз істинний рівно стільки, і коротше чекання будило б чергового через мить, що минула. Писачів web-ролі виводить із коду `grafana_alerts_spec` («never counts an event the web role writes…»). Job і coap однопроцесні й до цього імунні. Лік `DirectFileStore` глобальний (store прив'язується при СТВОРЕННІ метрики — `Prometheus::Client::Metric#initialize`, — тож мусив би стояти ДО побудови реєстру й накрив би всі метрики, включно з високочастотними job-лічильниками) → дім рішення [`00_07`](00_07_Action_Plan_Tracker) INF.22; (б) **PRIMARY CoAP-демон живе на Ingress Anchor** (INF.17, founder 2026-07-04) — Alloy живе на app-хості й анкера НЕ дістає: `coap`-таргет скрейпить **дормантну Kamal-роль** (idle → чесні нулі демон-рівня, поки fallback не активовано). ✅ **Анкерний `coap-daemon` стартував і проніс телеметрію 2026-09-03** — нулі цього таргета вперше є СПОСТЕРЕЖЕННЯМ, а не спроєктованою поведінкою (доказ — рядки в БД canopy, [`00_07`](00_07_Action_Plan_Tracker) INF.17). Різниця лишається несучою, бо PRIMARY поза скрейпом за побудовою: перший бут демона був first-catch, а не re-verify, і ловитиме його не цей таргет, а `coap_smoke` ([`00_07`](00_07_Action_Plan_Tracker) `INF.17`). Видимість анкор-демона: воркер-half лічильники `coap_packets` (job-таргет — success/decrypt/attest), INF.6 smoke-зонди (e2e байт-точні), Sentry (SENTRY_DSN у `coap.env`) і — з ARCH.81 — **UDP-проба адмін-панелі здоров'я** (`SilkenNet::HealthProbes.coap_listener`: той самий freeze-contract зонд, що й INF.6, але з веб-процесу на вимогу; адреса = `COAP_HOST`, незадана ⇒ чесний `not_configured`, ніколи «мертвий»); скрейп самого анкора (GCP-Alloy чи scrape-endpoint через firewall) — лише якщо стеля почне муляти.
- **Canopy-таргети (⚖️ founder 2026-09-03, OPS.37).** `canopy-web:80` + `canopy-job:9394` зі `slot = "canopy"` НА ТАРГЕТІ (`config.alloy`): у remote-write Prometheus `external_labels` додаються лише там, де серія мітки ще не має, тож canopy-серії їдуть як slot=canopy, а `silken-*` тримають production-мітку accessory. ONE-Alloy лишається — єдиний агент просто скрейпить обидва слоти; `coap`-таргета в canopy нема (роль нейтралізована). Носій — `alloy_scrape_topology_spec` (пʼять адрес + «canopy-аліас лише з міткою, production — без»); розкатка — dispatch-вхід `gh workflow run deploy.yml -f alloy=reboot` (файл монтується при boot; локальний `kamal accessory reboot alloy` з ноутбука падає на posix-акаунті SA); доказ пріоритету мітки — перша серія `up{slot="canopy"}` у Grafana Cloud, статично він недоказовий (✅ виміряно 2026-09-03 10:43Z: `up{instance="canopy-web:80",slot="canopy"}` = 1, `relabel` не знадобився). ⚠️ Та сама перша серія показала ДРУГУ діру: Alloy за замовчуванням ставить `job` = id компонента (`prometheus.scrape.silken_net_scraper`), а всі правила й дашборди селектують `job="silken_net_scraper"` — тому `sn-alert-scrape-target-down` не міг зматчити жодної серії навіть із живим remote-write; лік — `job_name = "silken_net_scraper"` у `prometheus.scrape` (той самий день). ⚠️ Хибний бік вимірний: серія з `slot="production"` на canopy-таргеті означає, що мітка таргета НЕ взяла гору над `external_labels` accessory — лік тоді переносити `slot` у `prometheus.relabel`, не міняти таргет. Доти canopy свідомо не скрейпився, і дашборд слоту читав «No data» усюди — саме це й купило два таргети.

📏 **Ліміти Grafana Cloud, звірені проти ІМПОРТОВАНОГО 2026-09-02 (DEPLOY-1 Фаза −1):** trial стеку `violetmamba3330` закінчується **2026-09-12**, далі Free Forever. Наші правила — Grafana-managed (provisioning API, `import.rb`), і їхній ліміт на Free = **500 правил, по 1000 alert-інстансів на правило** (доки Grafana Cloud «Configure Grafana-managed alert rules»); у нас 3 групи, а САМА ЛІЧБА тут НЕ живе — вона в `deploy/grafana/alerts/silkennet-alerts.yaml` і друкується `import.rb --verify` рядком «правил у IaC: N» (⚖️ 2026-09-06: доти стояв твердий тальй, і перша ж нова нога зробила його хибним — DOC-T.99-клас, просто поза периметром гейта, який судить лише [`00_07`](00_07_Action_Plan_Tracker)). Несуче тут — ПОРЯДОК: десятки при ліміті 500 і кардинальності `by (process|slot|…)` в одиниці, тобто запас двопорядковий, і жодна окрема нога його не звужує. ⚠️ Мімірівський ruler-ліміт `ruler_max_rules_per_rule_group = 20` (usage-limits) стосується **data-source-managed** правил і на наші НЕ діє — інакше група p1 (вона давно за 20) вже провалювалась би; не «розбивати групи» на цій підставі. Що після trial'у справді звузиться — метрики (10k активних серій, 14 днів) і 3 користувачі; кардинальність стереже `prometheus.relabel` (↑), а 14 днів — стеля й для вікон PromQL: `increase` відсутніх діб не добудовує, тож вікно, довше за збережене, занижує лічбу мовчки (пін — `spec/deploy/grafana_alerts_spec.rb`; ⊕ 2026-12-24: правило обсягу телеметрії E.37 рахувало `[30d]` проти 30M, тепер `[14d]` проти 14M — той самий темп).

- 🔴 **Форма alert-правила: `A(запит) → B(reduce,last) → C(threshold)`, і `reduce` тут НЕСУЧИЙ** [S2.4, ТРЕТІЙ клас «stored ≠ evaluates», виміряно на живому canopy 2026-09-03]. Вираз `threshold` приймає ЛИШЕ зведене число; датасорс-запит віддає ЧАСОВИЙ РЯД, тож правило, чия alert-condition читає його напряму, падає в evaluation — і лік приписує сама Grafana («consider adding a reduce expression»). 🔴 **Дефект ЛАТЕНТНИЙ, доки метрика порожня:** без даних правило звітує `nodata` й читається як здорове — тому обидва попередні вердикти («57/57 evaluated, 0 error») були ПРАВДИВІ в мить виміру і впали від першого живого job-контейнера: **29 із 42 перевірених правил стали Error, серед них 9 із 10 `p0-critical`** — включно з `sn-alert-scrape-target-down`, що стереже сам скрейп, і `sn-alert-gateway-faulty` при живому `silkennet_gateways_faulty` = 8. Упала не форма фікса, а ПІДСТАВА вердикту ([`00_08 §5`](00_08_Execution_Discipline) — пін на порожній множині зелений завжди). ⛔ `instant: true` замість `reduce` ВІДХИЛЕНО виміром: редактор Grafana малює `Type: Instant` там, де бекенд усе одно біжить range, тобто прапорець спирається на дефолт, який у цього імпортера вже двічі розійшовся зі збереженою моделлю. ⚠️ Анотації цитують `$values.B.Value` (зведений вузол), не `$values.A` — після вставки `reduce` скаляр живе в `B`. Носій — `spec/deploy/grafana_alerts_spec.rb` («no expression reads a raw datasource query»), і він СТРУКТУРНИЙ саме тому, що не залежить від наявності даних; оголошена стеля — судить ФОРМУ ланцюга, ніколи доречність редьюсера.
- 🔴 **Фільтр мітки в alert-expr, що не матчить жодного значення, яке пише код, — ще один клас «правило є, а не спрацьовує»** [S2.4, виміряно 2026-10-29]. Метрика зареєстрована й інкрементується, правило на неї є, а PromQL якорить `=~` на обидва кінці й розрізняє регістр: `sn-alert-telemetry-unpruned-lookups` із `caller=~"oracle.*|.*Worker"` мовчав від народження проти кожної мітки `TelemetryLog.partition_pruned` (`OracleCallbacksController:…`, `ApplicationWeb3Worker:missing_created_at_iso`). Як і клас вище, дефект ЛАТЕНТНИЙ: доки інкрементів немає, мовчання правила читається як здоровʼя, а наявний пін «метрика є в реєстрі» його не бачить за побудовою. Носій — `spec/deploy/grafana_alerts_spec.rb` («caller filter pages exactly the hot callers»): мітки деривуються з коду (`metric_caller:`-літерали × суфікси методу), присуд фільтра — гарячі шляхи пейджать, ручний rollback лише лічиться ([`04_01 §3`](04_01_Data_Models_and_Entities)) — названо поіменно, тож новий викликач червонить спеку, доки його не віднесуть до однієї з груп; мутовано в обидва боки (старий регекс — RED на гарячих, `.*` — RED на холодному). ⚠️ Стеля: судить лише цю метрику — нове правило з фільтром мітки потребує власного рядка в тій спеці. ⊕ [W1, 2026-12-04] Предмет прикладу — правило `sn-alert-telemetry-unpruned-lookups`, його метрику й хелпер `TelemetryLog.partition_pruned` — разом із піном-носієм у `grafana_alerts_spec` знято зрізом W1; клас чинний, а живого правила з фільтром на мітку, яку пише код, після зрізу немає (єдиний фільтр — `up{job=…}`, мітка скрейпера), тож носія в класу зараз нуль — перше таке правило заводить і пін. ⊕ [2026-12-24] Завело `sn-alert-qatt-bad-signature`: популяцію статусів пін деривує з обох воркерів черги, присуд поіменний. ⊕ Друга форма того самого піна — для пари правил, що ділять ряд за міткою (`attested`): приріст рахує селектор, узятий із yaml, на справжньому реєстрі після справжнього батча (`unpack_telemetry_worker_attest_spec`). ⊕ Сусідня пастка того ж роду: серія з міткою народжується першим інкрементом одразу з 1, і `increase()` ПЕРШОЇ події не бачить — тож мітки, які читає правило, ініціалізують нулем при старті процесу (`init_label_set`, той самий пін); де значення мітки лежать у базі — кластери `silkennet_gateways_offline_total`, — ряд народжує `publish_state` нульовим приростом, на старті й щопроходу (пін — `spec/initializers/sidekiq_spec.rb`). ⚠️ Мітка з відкритим переліком — клас винятку, текст помилки — нулем не народжується ніяк: її місце в лозі, а не в лічильнику під правилом (так знято `error_type` із `silkennet_treasury_check_errors_total`; пін — `spec/workers/ethereum_anchor_sampler_worker_spec.rb`).
- 🔴 **Ґейдж стану не переживає рестарту: безмітковий стає нулем, ряд із міткою зникає, і для правила обидва — «відновлено»** [S2.4, 2026-12-24]. Доти кожен деплой гасив P0 над мертвою Королевою до першого проходу крону й слав його наново, а `min_over_time[2h]` на якорі один такий нуль сліпив на дві години. Тож job-процес знімає стан із бази ще ДО першого скрейпу (`config/initializers/sidekiq.rb`, `publish_state` трьох писачів: Королеви · повістки · глибини якоря) — лише тих, чию чергу слухає сам, і штампів свіжості не чіпає: вони свідчать про прохід. ⚠️ Поза цим — добові писачі: `silkennet_partition_default_occupied`, глибини партицій і `silkennet_cluster_tree_count_drift` по рестарту мовчать до наступної ночі, як і газ якоря — до найближчої чверті години.
- 🔑 **Кому потрібен свідок свіжості — вирішує ФОРМА `.set`, а не крон писача** [S2.4, класифікація 2026-09-06]. Питання «чи ряд МУСИТЬ існувати завжди» звучить як питання про каденс воркера, але каденс на нього не відповідає: `.set` буває за гардом. `silkennet_cluster_tree_count_drift` пише `ClusterHealthCheckWorker` щодоби — і все ж ряду в стеку НЕМА жодного за 7 діб, бо запис стоїть за `return if cached == live`: ґейдж ПОДІЄВИЙ, його відсутність є ЗДОРОВʼЯМ, і сторож свіжості над ним був би правилом над порожньою множиною. ⛔ **І виміряти це `count_over_time`-ом НЕ можна** — той рахує СКРЕЙПИ, а не записи: Prometheus-ґейдж, раз записаний, віддається на кожному скрейпі, доки живий процес, тож мертвий писач дає БЕЗПЕРЕРВНИЙ ряд замороженим числом. Ряд свідчить рівно в один бік (нуль семплів ⇒ писач не спрацював жодного разу); решту читай у коді. 🔴 **І смертей у писача ДВІ, з різним ліком:** (А) метод кинув, `rescue` ковтнув — лік є ГОЛОС у самому `rescue` (взірець `Treasury::MonitorService#check_balance` → `TREASURY_CHECK_ERRORS_TOTAL` + `sn-alert-treasury-check-errors`), ⚠️ але він працює лише там, де мітки лічильника описують предмет: DB-прохід підписанта не має, і втискати його під `signer` = брехня форми; (Б) воркер не біг узагалі — жоден `rescue` не спрацює, і `noDataState: NoData` тут НЕ рятує, бо голодування черги лишає ряд ЗАМЕРЗЛИМ, а не порожнім (зникає він лише на рестарті процесу). 🔑 **Штамп `*_timestamp_seconds` після ПОВНОГО проходу накриває обидві смерті одним приладом** — він не просувається ні коли метод кинув, ні коли воркер не біг; саме тому «після», а не «на старті» (взірці `silkennet_partition_sample_timestamp_seconds` ARCH.70 · `silkennet_tree_sweep_timestamp_seconds` SILENCE-1). 📐 **Периметр рахуй ПИСАЧАМИ, не ґейджами:** алертовані ґейджі без сторожа колапсують у чотирьох писачів, і `Treasury::MonitorService` несе девʼять із них проти одного в кожного з решти трьох — один штамп там коштує стільки ж, скільки будь-який інший, а накриває вдевʼятеро більше. ⛔ **Загального числа тут навмисно немає:** воно є похідним від переліку нижче й від `deploy/grafana/alerts/silkennet-alerts.yaml`, тож перевіряється командою (`grep -cE "silkennet_<ґейдж>([^a-z_]|$)"` по кожному імені), а не памʼяттю — і саме воно тут одного разу розійшлося з власним переліком у ТОМУ Ж абзаці. Розгортання лишається подієвим ([`00_07`](00_07_Action_Plan_Tracker) S2.4), не масовим. 📋 **Стан периметра станом на 2026-09-06:** штамп має `Treasury::MonitorService` (девʼять ґейджів; писався першим саме за важелем). Лишаються ТРИ писачі, по одному алертованому ґейджу кожен — `GatewayStalenessSweepWorker` (`gateways_faulty`) · `HadronKycReverifyWorker` (`hadron_kyc_pending_depth`) · `MintStallProbeWorker` (`mint_eligible_unminted_depth`). ⚠️ Серед них НЕ рівні за ризиком: писач `mint_eligible_unminted_depth` сидить у черзі `low`(9), ОСТАННІЙ у strict-priority, тож його голодування правдоподібніше за смерть двох інших — і саме його правило (`sn-alert-mint-stall-depth`, `noDataState: NoData`) накриває смерть ПРОЦЕСУ, не голодування ВОРКЕРА. Якщо колись робитимемо виняток зі строку — там. ⊕ **Черга писача змінилась 2026-11-04 [ARCH.59, присуд «(a1)»]:** `MintStallProbeWorker` тепер у `web3_emission`(9) — нижче лише `low`(10), а після фліпу [`06_08 §2.5`](06_08_Resilience_and_Failover_Policy) це найнижча черга грошового процесу; нерівності ризику між трьома писачами це не знімає, а штамп цього зонда тепер несе 🤖-нога [`00_07`](00_07_Action_Plan_Tracker) ARCH.59. ⊕ ✅ **Збудовано того ж дня — виняток зі строку зроблено там, де його й передбачав цей абзац:** `silkennet_mint_stall_probe_timestamp_seconds` + `sn-alert-mint-stall-probe-stale` (рядок реєстру вище). Причина не дочекатись інциденту — присуд «(a1)» уже сьогодні посадив голову емісії на 9/10 в ОДНОМУ процесі, тож мінт-стоп від голоду став можливим до фліпу. Неозброєний писач лишився один — `GatewayStalenessSweepWorker`. ⊕ 🔴 Те саме ревʼю спростувало й «правило накриває смерть ПРОЦЕСУ» вище: web-процес тримає нульову безлейблову серію, `max by (slot)` бере її — для смерті job-процесу `NoData` у `sn-alert-mint-stall-depth` недосяжний (досяжний лише при згасанні всього слота), і обидві смерті ловить лише штамп. Перевір те саме для двох неозброєних: якщо їхні гейджі безлейблові, їхній `NoData` мертвий так само. ⊕ Дві глибини якоря з-під штампа `Treasury::MonitorService` вийшли: їх пише `EthereumAnchorSamplerWorker` із власним свідком `silkennet_ethereum_anchor_sample_timestamp_seconds` — лічба «девʼять» вище описує класифікацію на її дату. ⊕ [W1, 2026-12-04] `Treasury::MonitorService` (зі штампом і девʼятьма ґейджами) і `MintStallProbeWorker` (з глибиною, штампом і обома правилами) знято зрізом W1, `HadronKycReverifyWorker` — зрізом W5. Взірець голосу в `rescue` для смерті (А) тепер пише семплер якоря — `EthereumAnchorSamplerWorker` → `TREASURY_CHECK_ERRORS_TOTAL` + `sn-alert-treasury-check-errors`; неозброєний писач лишився один — `GatewayStalenessSweepWorker`. ⊕ 2026-12-09 [S2.4] — «відсутність є ЗДОРОВʼЯМ» вище було правдиве лише до ПЕРШОЇ розбіжності: нуля воркер не ставив ніколи, тож після виправленого лічильника ряд лишався з останнім ненульовим числом до рестарту job-процесу, і `sn-alert-cluster-tree-count-drift` (`abs(…) > 0`, `for: 0m`) горів над подією, якої вже немає (передіснуюче, не W2; знайшов адверсар коду W2 2026-12-03). **Лік — скидання у 0 ряду, який цей процес уже тримає, на першому звіреному проході** (`ClusterHealthCheckWorker#audit_active_trees_count!`, пін — `spec/workers/cluster_health_check_worker_spec.rb`): множина рядів дорівнює множині кластерів, що колись дрейфували, тож бюджет кардинальності (§2.8) не росте. Ставити нуль КОЖНОМУ кластеру щопроходу відкинуто — серія на кожен `cluster_id` при флоті 10¹², а це єдина growth-вісь. Підстава форми, яку нога спершу відкидала як «ґейдж пер-процесний, а Sidekiq багатопроцесний»: сьогодні job-роль — ОДИН процес Sidekiq ([`06_08 §2.5`](06_08_Resilience_and_Failover_Policy), single-process baseline), тож процес, що записав дрейф, і є тим, що побачить виправлення. Розійтися вони можуть лише через рестарт, а рестарт ряд і так знімає. ⚠️ **Межа — фліп топології:** щойно чергу `default` слухатиме більше одного процесу, чужий замерзлий ряд ніхто не скине — передумова в переліку фліпу [`06_08 §2.5`](06_08_Resilience_and_Failover_Policy). ⚠️ **Хвіст після рестарту:** новий процес ряду не тримає, а вікно запиту правила — 24 год із `reduce last`, тож остання точка зниклого ряду лишається видимою до доби після рестарту (виведено з семантики range-запиту, на живому рестарті не міряно); вікно свідомо не скорочено — воно ж перекриває рестарт ДО виправлення аж до перезапису о 02:00 UTC. Тим самим комітом закрито друге джерело хибного горіння, яке скидання лише лікувало б: лічильник читався зі знімка пачки `find_each`, що старшає на час перерахунку попередніх кластерів, тож дерево, додане в цьому вікні, давало розбіжність ±1 — тепер він читається свіжим перед COUNT; лишається вікно між комітом дерева і його `after_commit`-інкрементом (мілісекунди), і його гасить наступний прохід. Гард `return if cached == live`, який цитує класифікація вище, тепер — гілка `if cached == live`, що скидає ряд; знімок утримуваних рядів береться раз на прохід (`values` копіює весь хеш ґейджа, і копія на кожен кластер після масового дрейфу зробила б прохід квадратичним). **Залишки, яких цей лік не закриває:** обрив `find_each`, коли `recalculate_health_index!` кидає на попередньому кластері — решта не звіряється до наступного проходу, і замерзлий ряд горить далі (побічно це видно в `sn-alert-sidekiq-deadset` після трьох ретраїв воркера); німий `rescue` звірки ковтає й збій самого скидання; кластер, знищений після дрейфу, `find_each` уже не відвідає — ряд горить до рестарту плюс доба, а звіряти нічого; і хибна ТИША на один прохід — справжній дрейф −1 плюс легітимне +1 у вікні між читанням лічильника й COUNT дають рівність і скидання над дрейфом. Обхідних писачів у коді нуль — вимір 2026-08-25 у шапці методу, переміряно грепом 2026-12-09. ⊕ 2026-12-24 [INF.22]: четвертий писач, якого класифікація не бачила, — сам скрейп. Ґейджі черг і DeadSet знімає job-процес на кожному `/metrics`, а мертвий Redis ковтав `rescue` колектора — смерть (А): `up` = 1, черги «порожні», обидва правила мовчать, коли не обробляється нічого. Свідок — `silkennet_sidekiq_sample_timestamp_seconds` і `sn-alert-sidekiq-sample-stale` (фільтр `process="job"`: смерть самого контейнера вже каже `sn-alert-scrape-target-down`). Redis, що МОВЧИТЬ, перевищує `scrape_timeout`, і про нього каже `up=0`.

**🟡 Рекомендований роадмеп (потребує валідації/ops, поза цим коммітом):**

| # | Покращення | Чому | Пріоритет |
|---|------------|------|-----------|
| 1 | ✅ **CI-валідація `config.alloy`** (2026-05-29) — CI job `alloy_config_validate` (`grafana/alloy fmt`, parse-check) | Раніше **ніщо** не лінтило River-конфіг; parse-error = crash-loop Kamal-accessory `alloy` у проді. Гейт ловить це до деплою | ✅ DONE |
| 2 | ✅ **`queue_config` + явний WAL** (2026-06-04) на `remote_write` (`config.alloy`) | Default WAL ~2h буферить аутейдж; `capacity`/`max_shards` (1→50)/`batch_send_deadline` дають backpressure замість необмеженого росту пам'яті; WAL-вікно явне | ✅ DONE |
| 3 | ✅ **Process/runtime метрики** (2026-05-29) — 9 gauges (RSS · GC count/major/heap_live · ruby_threads · Puma running/max/pool_capacity/backlog), sampled on-scrape (`sample_process_runtime!`) + 13 specs | Закрило сліпоту до memory leak / GC pause / thread saturation. Pure stdlib (GC.stat / Thread / /proc / Puma). ⊕ 2026-12-24: сліпота до насичення лишалась — `Puma.stats` має дані лише в майстра, і воркер web-ролі віддавав чотири нулі за повністю зайнятого пулу, а job і coap на кожному скрейпі писали хибне попередження. Тепер пул читають у сервера, що відповідає на скрейп; межа — один випадковий воркер, не сума, і сам скрейп займає в ньому один потік | ✅ DONE |
| 4 | ✅ **Cardinality budget** (2026-06-04) — `prometheus.relabel` `labeldrop` per-identity (`config.alloy`) | `cluster_id` лишається (легітимна growth-вісь; власники — `silkennet_cluster_tree_count_drift`, SLASH-1, і пара мовчанки Королев, ARCH.54 — ⛔ НЕ per-forest entropy: той тракт знято 2026-09-05, §2.6); per-DID labels (`did`/`tree_id`/`wallet_address`/`tx_hash`) дропаються до remote_write, щоб майбутня випадкова мітка не підірвала active-series біллінг (Grafana Cloud біллить за series / DPM) | ✅ DONE |
| 5 | ✅ **`up` scrape-health alert** (IaC 2026-07-04) — `sn-alert-scrape-target-down`: `min by (slot, process) (up{job="silken_net_scraper"})` per-process і per-slot називає, КОТРИЙ з пʼяти таргетів мертвий (три production + два canopy з 2026-09-03); `NoData → Alerting` = сам Alloy впав. ✅ імпортовано (2026-08-29, переімпорт 09-03); правило ГОРИТЬ на трьох production-таргетах `up=0` — під silence з терміном до Фази 5 (S2.4) | ✅ DONE |
| 6 | ⚫ **SLO + error-budget** | Предмет знято зрізом W1 разом із мінтом (⚖️ «П4 — W1», [`01_03 §4`](01_03_Node_Rulings)); грошових ratio не лишилось | ⚫ |
| 7 | Dashboards + alerts + **contact point** import у Grafana Cloud (IaC у `deploy/grafana/`) | S2.2 — IaC готовий; ✅ one-command `deploy/grafana/import.rb` (auto-discovery UID + ідемпотентний upsert + contact point/root notification policy з ENV off-by-default `ALERT_CONTACT_EMAIL`/`_TELEGRAM_*`, `--dry-run` без credentials); ✅ канал задротовано 2026-08-30 через UI (Email; реімпорт його не чіпає — ENV off-by-default) ⊕ 2026-12-12: корінь — кроком 5 з `ALERT_CONTACT_EMAIL` (⚖️ «повернути задум», абзац під таблицею); ⊕ 2026-12-13: route `slot=canopy` — поза IaC, у приймачі `canopy-no-delivery`; ✅ переімпорт + verify закрито 2026-09-03 (`58/58 evaluated, 0 error`) | ✅ DONE |

⊕ ⚖️ **Канал доставки: пошта founder-а — у контакт-поінті з чесною назвою на корені, `slot=canopy` — у справжню заглушку** (founder 2026-12-12 — «Повернути задум (Recommended)» на подання закритим списком у чаті; «Recommended» — рекомендація машини). Опис обраної опції дослівно: «Твоя пошта — у контакт-поінті з чесною назвою на корені (машинно, import.rb з ALERT_CONTACT_EMAIL), а slot=canopy — у справжню заглушку без доставки (правка в UI — твоя, MCP лише читає). Тоді чотири носії в каноні знову правдиві.» (Чотири носії, які називало подання: рядок Alerting ✅ Статусу цієї сторінки · нога Filecoin [`00_07`](00_07_Action_Plan_Tracker) INF.22 — знята зрізом W5 · `Стан` S2.4 · скіл `deploy` гоча 28.) Відкинуто «Так, свідомо» (переказ опису за записом у трекері: canopy будить founder-а в робочій сесії, і тоді лікують не стек, а носії). *Підстава, ціна, найслабша ланка й відкинуте* — з повної форми подання машини 2026-11-06 (вимір read-only), довіреної трекеру до застосування, а не з чатової опції. *Підстава:* «empty» — не заглушка: контакт-поінт у стеку був один, email на скриньку founder-а, і на нього вели і корінь, і route `slot=canopy`; носії «canopy горить у СТАНІ, нікого не будячи» описували вимір 2026-09-07 (чи «empty» доставляв і тоді, стек не каже — історії контакт-поінтів read-only MCP не віддає), а коли canopy підніметься, його вічно-червоні на демо-слоті правила (скіл `deploy` гоча 24) пішли б у ту саму пошту; рекомендація — повернути задум, задротований 2026-08-30 (стан видно, доставки немає). *Ціна:* корінь і контакт-поінт — машинно, кроком 5 `import.rb` з `ALERT_CONTACT_EMAIL` в оточенні одного процесу (адреса — секрет того процесу, не репо); лише справжня заглушка для route `slot=canopy` — правка в UI (MCP стоїть із `--disable-write`), і цей маршрут лишається поза IaC — `import.rb` веде лише корінь і свій контакт-поінт. *Найслабша ланка:* невідомо, чи адресу в «empty» вписано свідомо — щоб canopy будила founder-а в робочій сесії; тоді лік не стек, а носії (📌 машинне: відкинута опція «Так, свідомо» — саме ця гілка). *Відкинуто в поданні:* вирішити машиною — канал судять присуди founder-а 2026-08-30 · 2026-09-03 (обидва — шапка `deploy/grafana/alerts/silkennet-alerts.yaml`), тож запис — після «так», і там, де веде `import.rb`, машинно. **Застосування машинної половини — 2026-12-12** (прочитання машини, не частина присуду): імпорт за рецептом скіла `deploy` гоча 30, адреса для `ALERT_CONTACT_EMAIL` — читанням самого «empty» в тому ж процесі; корінь веде в контакт-поінт `silkennet-oncall` (та сама скринька), а таймінги кореня 30s / 5m / 4h тепер задано явно — доти не задано, тобто діяли ті самі дефолти Grafana, тож темп листів у сталому режимі не змінився; route `slot=canopy` → «empty» вцілів (крок 5 міняє `receiver` кореня, таймінги й `group_by`, якщо той порожній, — тут не був: читання `/api/v1/provisioning/policies` перед імпортом показало `grafana_folder`, `alertname`); `--verify` до й після — паритет; стан правил за хвилину — усі оцінені, нуль error, горять два треди NoData зупиненого стеку (⚖️ 2026-12-09 «Лишити як є», [`06_01 §DEPLOY-DAY`](06_01_Deployment_Kamal_Terraform)). Друга половина — 👤-нога [`00_07`](00_07_Action_Plan_Tracker) S2.4: доти «empty» лишається на route `slot=canopy` і доставляє, тож canopy, піднявшись, будитиме тією самою поштою [⊕ 2026-12-13: нечинне — другу половину застосовано, нижче]. ⊕ **Друга половина — застосовано 2026-12-13** (⚖️ founder того ж дня «сам зроби, на grafana, github я залогінений» — делеговано машині замість 👤-правки в UI; машина діяла в сесії founder-а в браузері, вхід через Grafana.com SSO, роль Admin): приймач `canopy-no-delivery` без жодної інтеграції (API приймачів `notifications.alerting.grafana.app/v0alpha1`: 201, `integrations: []`) — 📌 прочитання машини: буквальна «справжня заглушка без доставки», а не mute timing (інший механізм, яким присуд не був); в UI його не відкривали — створено через API, тож чи редагується він в UI, не перевірено; route `slot=canopy` переведено на нього (GET → `receiver` цього маршруту → PUT з `X-Disable-Provenance`), корінь, таймінги й `group_by` — без змін, звірено незалежним читанням MCP (`/api/v1/provisioning/policies`). «empty» тепер не використовує жодна політика й не видалений — присуд про нього мовчить. З чотирьох носіїв, яких назвало подання, три живі — рядок Alerting ✅ Статусу, `Стан` S2.4 і скіл `deploy` гоча 28 — оновлено 2026-12-13, а четвертий, ногу Filecoin INF.22, знято зрізом W5. Імпорт без `ALERT_CONTACT_*` крок 5 пропускає й корінь не чіпає, а `--verify` контакт-поінтів і маршрутів не звіряє (стеля в шапці режиму) — стан кореня читають `/api/v1/provisioning/policies` і `/api/v1/provisioning/contact-points`; приймача без інтеграцій (`canopy-no-delivery`) provisioning-список контакт-поінтів не показує — його читає лише API приймачів (`/apis/notifications.alerting.grafana.app/v0alpha1/namespaces/<стек>/receivers`).

⊕ ⚖️ **Денна звірка `import.rb --verify` у CI — «Джобу й креденшел Viewer машина готує, а вмикає разом зі зняттям Фази ∅»** (founder 2026-12-12 — «Так, зі зняттям Фази ∅ (Recommended)» на подання закритим списком у чаті; «Recommended» — рекомендація машини; відкинуто «Так, зараз» і «Ні»). Що бачив founder — у питанні: «сьогодні API Grafana відповідає 503, тож джоба, увімкнена зараз, червоніла б від недоступності, а не від дрейфу» [⊕ 2026-12-12: 503 того ранку — сплячий free-tier стек (скіл `deploy` гоча 30), тобто явище повторюване, а не «сьогоднішнє»: денний прогін на сплячому стеку червонів би саме від недоступності — тому джоба прогріває стек перед звіркою]; опис опції дослівно: «Джобу й креденшел Viewer машина готує, а вмикає разом зі зняттям Фази ∅. Ціна: ще один секрет у CI і ще одна смуга. Найслабша ланка: --verify за оголошеною стелею не бачить дашбордів і silences — зелене не означає «стек = репо» цілком.» [⊕ 2026-12-12: «креденшел Viewer машина готує» нездійсненне — SA машини без `serviceaccounts:create`; ціна понад ратифіковану — ⚖️-нога [`00_07`](00_07_Action_Plan_Tracker) S2.4] [⊕ 2026-12-13: креденшел створила машина в сесії founder-а — ⚖️ «сам зроби», нижче]. Повна форма подання машини (виміри 2026-09-19 · 2026-11-04), довірена трекеру до застосування: **чи ставити `import.rb --verify` у CI розкладом.** Проблема виміряна двічі 2026-09-19: два `description` стояли в стеку старими 12 днів, а дашборд розійшовся з репо непомітно — режим ЛОВИТЬ обидва класи [⊕ 2026-12-12: дашбордів режим не звіряє — стеля в шапці режиму, і «Найслабша ланка» нижче каже те саме; з двох класів він ловить лише описи правил], але пускача не має (у CI біжить лише `--dry-run`). **Рекомендація: так — окремим денним cron-джобом із ЧИТАЛЬНИМ токеном (Viewer), не на кожен push.** Підстава: дрейф стеку виникає не від наших комітів, а від ручних правок і невиконаних імпортів, тож push-тригер міряв би не ту подію; денний прогін дає межу непомітності в добу. **Ціна:** ще один креденшел у секретах CI (Viewer, не Editor — імпорт лишається ручним) і ще одна смуга, чиє червоне треба читати. **Найслабша ланка:** `--verify` за оголошеною стелею не бачить дашбордів і silences — денний зелений НЕ означає, що стек збігається з репо цілком. При «так» → джоба в `docs.yml`-стилі + рядок у [`06_07 §1`](06_07_CICD_and_Runbook_Index). ⊕ **Третій вимір 2026-11-04** (числа — скіл `deploy` гоча 30): стек відставав на 3 правила й 9 полів — і пускача знову не було; імпорт тепер машинний (скіл `deploy` гоча 30), тож лишається питання саме ДЕННОГО свідка, а не рук. **Застосування — 2026-12-12** (прочитання машини, не частина присуду): `.github/workflows/grafana_verify.yml` — лише `workflow_dispatch`, `schedule:` свідомо немає; форма Ops зі skip-clean за зразком `terraform_drift.yml` (без Variable `GRAFANA_URL` чи секрету `GRAFANA_VIEWER_TOKEN` — зелений пропуск із приміткою); «`docs.yml`-стиль» подання прочитано як стиль файлу — harden-runner, SHA-піни, шапка з каноном (📌 машинне), а в смугу `docs.yml` джоба не йде, бо не гейтує merge; крок пробудження стека перед звіркою; Variable `GRAFANA_DATASOURCE_UID` експортується лише непорожньою — `import.rb` читає `ENV["DATASOURCE_UID"]`, і порожній рядок для нього не `nil`: автовиявлення мовчки пропущене, а рядок джерела друкує хибне «⚠ очікуване …» (на вердикт не впливає); зелений exit означає звірку всіх осей — невидима тека й не-200 на rule-group тепер розходження (`import.rb`, той самий день; доти вісь інтервалів знімалась мовчки); рядок [`06_07 §1`](06_07_CICD_and_Runbook_Index) — разом із файлом, бо `scripts/workflow_doc_sync.rb` червонить воркфлоу без рядка. Viewer-достатність не виміряна: перший прогін — `workflow_dispatch` після токена Viewer (нога [`00_07`](00_07_Action_Plan_Tracker) S2.4) [⊕ 2026-12-13: виміряна — нижче]. ⊕ ⚖️ **Креденшел Viewer — делеговано founder 2026-12-13** («сам зроби, на grafana, github я залогінений» у відповідь на подання ціни понад ратифіковану; рекомендація машини була «створює founder в UI»): машина діяла в сесії founder-а (Admin), не розширюючи прав власного SA. Застосування: SA `silkennet-verify-viewer` (роль Viewer), токен `grafana-verify-ci`; ключ ішов JS-запитом у прихований textarea → Cmd+C → `pbpaste | gh secret set GRAFANA_VIEWER_TOKEN` → буфер очищено, тож у контекст сесії ключ не потрапив — самосвідчення машини: JS повертав лише id, довжину й строк (постава «токен, що пройшов через чат, перевидають» — памʼять `project_dev_machine_env`); Variable `GRAFANA_URL` заведено, `GRAFANA_DATASOURCE_UID` не потрібна — Viewer читає `/api/datasources`. **Строк токена — вибір машини** (📌 прочитання: «сам зроби» покриває й питання строку з подання — «без строку ⊥ зі строком»; founder строку не називав): 365 днів, до 2027-12-13. *Підстава:* амана ([`00_05 §7`](00_05_AI_Native_Operating_Model)) — повноваження з названим строком повернення, роль лише читальна; коротший строк спливав би майже без ужитку — джоба вимкнена до зняття Фази ∅ (огляд — 2027-02-01). *Відкинуто:* без строку (амана). *Ціна:* ротація раз на рік — founder чи машина в його сесії лише за новим явним словом founder-а (SA-токенів машина сама не створює); строк записано в `deploy/grafana/README.md`. *Найслабша ланка:* у день строку денна джоба червоніє з 401, і нагадує про це лише повідомлення кроку пробудження («expired/revoked token or Viewer scope?») та рядок README — календарного носія немає. **Приймання 2026-12-13:** локальний `--verify` Viewer-токеном — exit 0 (тека «є», числа правил у IaC і в стеку рівні, інтервали звірено — з лагодженням 2026-12-12 це доказ, а не мовчазний пропуск); `workflow_dispatch` джоби (прогін 49079926703) — success усіх кроків, пробудження з першої спроби (HTTP 200), паритет. Стеля приймання: сиріт поза IaC Viewer бачить лише в теках, які йому дозволено читати; червоний на правах — повернення founder-у, не розширення прав. Розклад — лише зі зняттям Фази ∅ (нога [`00_07`](00_07_Action_Plan_Tracker) S2.4).

⊕ ⚖️ **Машинний Grafana-токен — перевидано зі строком** (founder 2026-12-13 — «якщо сам зробиш, то перевидавай» — «так» на подання машини з умовою, яку рекомендація й називала: виконавець — машина в сесії founder-а). Подання — нога [`00_07`](00_07_Action_Plan_Tracker) S2.4, дослівно, крім імені продукту → роль «coding-agent» (гейт AI-vendor): «**машинний Grafana-токен `claude-reader` (SA `claude-code-reader`, Editor; ним ходять MCP і `grafanactl`) — без строку дії** (виміряно 2026-12-13 у сесії founder-а): стояче повноваження без строку повернення — та сама форма, яку відкинула рекомендація про креденшел Viewer ([`00_05 §7`](00_05_AI_Native_Operating_Model), амана). **Рекомендація машини:** перевидати зі строком 1 рік — новий токен створює машина в сесії founder-а за його новим явним словом (рецепт — памʼять `project_dev_machine_env`), ключ іде в конфіги `grafanactl` і MCP-сервера поза контекстом сесії, старий видаляється тим самим рухом. **Підстава:** Editor-права машини сьогодні не мають строку повернення, а строк `silkennet-import-rb` уже раз сплив непомітно — строк без носія не лік. **Ціна:** одна сесія зараз і щороку; на строку MCP та імпорт віддадуть 401. **При «так»:** машина робить ротацію й записує строк у README Grafana й `project_dev_machine_env`. **Найслабша ланка:** конфіг MCP-сервера читається клієнтом при старті — після заміни ключа потрібен перезапуск coding-agent-а; строк знову тримає лише текст, без календаря. **Відкинуто:** звузити роль SA до Viewer — імпорт (машинна дія, ⚖️ founder 2026-11-04) потребує Editor.» **Застосування — 2026-12-13** (прочитання машини, не частина присуду): новий токен зі строком у рік (імʼя й дата строку — `deploy/grafana/README.md`) створено в сесії founder-а, ключ — прихований textarea → `cmd+c` → підстановка «старий → новий» з охороною «рівно один збіг» і атомарним rename у двох живих конфігах — `grafanactl` і `~/.claude.json` › `projects.<шлях репо>.mcpServers.grafana.env.GRAFANA_SERVICE_ACCOUNT_TOKEN` (пошук за значенням по `~/.claude`, `~/.config`, конфігу `grafanactl` і shell rc-файлах; десктоп-клієнт і shell-history не дивились; ще пʼять автоматичних резервних копій конфігу coding-agent-а несли старий, тепер мертвий ключ, нові копії понесуть новий) → буфер очищено; новий ключ перевірено живим запитом через конфіг `grafanactl` (`/api/user` — 200, `--verify` — паритет), для MCP — рівністю значень, тоді видалено старий `claude-reader` (200) і перевірено, що він мертвий (401). MCP-процес, запущений до заміни, тримає старий ключ і після його видалення віддає 401 до перезапуску клієнта (виміряно 2026-12-13 після ротації). Джерело правди ключа — конфіг `grafanactl`: `~/.claude.json` веде запущений coding-agent, і чи переписує він його зі стану в памʼяті — невідомо (після заміни ключ на місці). Строк — у `deploy/grafana/README.md`; ротація — лише в сесії founder-а за його новим явним словом.

**#2 + #4 — імплементовано (2026-06-04) у `deploy/alloy/config.alloy`:** pipeline `prometheus.scrape → prometheus.relabel.cardinality_budget → prometheus.remote_write` (queue_config + явний WAL). Значення живуть у `config.alloy` (SSOT) — тут не дублюються, щоб уникнути drift; rationale — рядки #2/#4 вище. Валідація: CI job `alloy_config_validate` (`grafana/alloy fmt`).

---

## 🪵 Частина III: Logs — GCP Cloud Logging

> 🔴 **Журнали застосунку в Cloud Logging НЕ доходять — виміряно на піднятому canopy 2026-12-25.** Rails пише JSON у stdout контейнера, і там він і лишається: рядка рівня WARNING, який є в `docker logs`, у Cloud Logging немає, а з машин туди йдуть лише гостьовий агент, скрипт старту й аудит. Причина — на хості `debian-12` немає Ops Agent, а `logging:` у `config/deploy*.yml` не задано. Журнали Cloud SQL, фаєрвола й потоків доходять (той самий день). Лог застосунку читають `docker logs` на хості. Пошук і ретенція — push у Grafana Cloud Loki: [`INF.22`](00_07_Action_Plan_Tracker), тригер — перший PRODUCTION-деплой. ⛔ Не Alloy із docker-сокетом: він читав би env кожного контейнера разом із ключем підпису; вибір між Rails-push і Alloy без сокета — ⚖️ DOC-T.127.

### 3.1 Поточна конфігурація

GCP Cloud Logging налаштований через Terraform (`terraform/main.tf`):

```hcl
# Вмикає Cloud Logging API
resource "google_project_service" "logging" {
  service = "logging.googleapis.com"
}

# Фільтр вартості: виключає INFO та DEBUG журналів VM (з них до Cloud Logging іде лише WARNING+)
resource "google_logging_project_exclusion" "exclude_info_logs" {
  name    = "silken-net-exclude-info-debug"
  filter  = "resource.type=\"gce_instance\" AND severity < WARNING"
}
```

Сервісний акаунт GCP (`google_service_account.deploy`) має право `logging-write`, але Rails і Sidekiq ним не користуються: пишуть у stdout контейнера, і далі хоста журнал не йде (вимір вище).

### 3.2 Що потрапляє до Cloud Logging

Таблиця — про журнали VM. Решту проєкту фільтр не чіпає: очікування замків, тимчасові файли, чекпойнти й зʼєднання Cloud SQL (`database.tf`), журнали фаєрвола, потоків і NAT (`vpc.tf`) він теж пропускає, хоч вони й пишуться нижче `WARNING`; потоки рідшають раніше, на джерелі (⚖️ нижче). У журналах фаєрвола й потоків є чужі IP-адреси, тобто персональні дані: навіщо, 30 діб і де вони лежать — [`ropa_art30 §2.8`](protocols/legal/ropa_art30.md). До 2026-12-24 фільтр був без `resource.type` і відкидав їх усі. Приймання на живому стеку пройдено 2026-12-25: `gcloud logging read 'resource.type="cloudsql_database"' --freshness=1d` віддає рядки `postgres.log`.

**Журнал відвідувань пише не Rails, а проксі.** `kamal-proxy` і Thruster лишають у stdout своїх контейнерів рядок на кожен запит: адресу відвідувача з `X-Forwarded-For`, сторінку, сирий рядок запиту й `User-Agent`. Ні `RAILS_LOG_LEVEL`, ні `filter_parameters` на них не діють; межа — 10 МБ на контейнер (дефолт Kamal), строку немає. Вимкнути можна лише Thruster (`LOG_REQUESTS=0`), `kamal-proxy` такого прапорця не має. ⊕ 2026-12-25: вимкнено — `LOG_REQUESTS: "0"` в `env.clear` базового маніфесту, canopy успадковує; журнал відтоді один, проксі — звірено на живому слоті того ж дня (один запит: проксі — 1 рядок, web — 0). Прочитано 2026-12-25 у джерелах kamal 2.13.0, kamal-proxy v0.10.5 і Thruster 0.1.29 (останній — ще й прогоном), на живому хості не міряно. ⚠️ Це персональні дані кожного відвідувача ([`ropa_art30 §2.9`](protocols/legal/ropa_art30.md)), а в рядку запиту буває код зі скидання пароля — перш ніж слати журнали контейнерів назовні, цей треба відсіяти.

| Severity | Потрапляє до Cloud Logging | Приклади |
|----------|--------------------------|---------|
| `DEBUG` | ❌ Виключено (cost control) | ActiveRecord SQL queries |
| `INFO` | ❌ Виключено (cost control) | Стандартні Rails request logs |
| `WARNING` | ✅ Зберігається | `Rails.logger.warn "⚠️ [Uplink] Невідоме джерело..."` |
| `ERROR` | ✅ Зберігається | `Rails.logger.error "🛑 [Security] Критична помилка..."` |
| `CRITICAL` | ✅ Зберігається | Незамасковані виключення |

⚖️ **Журнал потоків підмережі — рідший: делеговано founder-ом 2026-12-25 («вирішуй»).** *Рішення:* у `terraform/vpc.tf` запис на зʼєднання раз на 10 хв замість 5 с (`INTERVAL_10_MIN`) і десята частина записів замість половини (`flow_sampling = 0.1`); діє після `terraform apply` [⊕ 2026-12-25: застосовано]. *Підстава:* GiB такого журналу коштує $0.25 за створення й стільки ж за зберігання (прайси VPC і Cloud Logging, 2026-12-25; FAQ другого каже, що за збережені потоки створення не беруть, — розсудить рахунок), а одне постійне зʼєднання, до бази чи Redis, давало до 8 640 записів на добу в один бік — тепер до 14. Прибрати його зовсім не дає `iac_scan` (GCP-0029, GCP-0076), а 0.1 — найменша частка, з якою журнал визнає сам Google (політика `requireVpcFlowLogs`, рівень ESSENTIAL); обидві межі тримає `database_dr_posture_spec`. *Ціна:* коротке зʼєднання лишає слід упʼятеро рідше, а обсяг довгого видно з точністю до десяти хвилин. *Найслабше:* скільки заощадимо, не міряно — стек стоїть; і вихідні зʼєднання наших машин іншого свідка не мають: журнал фаєрвола пише без вибірки, але лише вхідні.

### ✅ 3.3 Structured JSON Logging (Виправлено, Sprint 2 S2.5)

**Статус:** Реалізовано. `config/environments/production.rb` тепер конфігурує Rails logger з JSON-форматуванням через Oj-серіалізатор.

Кожен log-рядок містить:

```json
{
  "severity": "WARNING",
  "timestamp": "2026-04-18T10:47:13.123Z",
  "message": "[<request_id>] ...",
  "service": "silken_net",
  "slot": "canopy",
  "pid": 12345,
  "sentry_trace_id": "def456",
  "sentry_span_id": "ghi789"
}
```

- **Кореляція з Sentry:** `sentry_trace_id` / `sentry_span_id` — можна знайти будь-який запит між Cloud Logging та Sentry.
- **`severity`** — словами LogSeverity з Cloud Logging, а не Ruby: `WARN` пишемо як `WARNING`, `FATAL` — як `CRITICAL`. За ними судить фільтр вартості (§3.2), а чужого слова колектор перекладати не зобовʼязаний.
- **Opt-out:** `RAILS_LOG_JSON=false` вимикає JSON-форматування (зручно в dev/CI).
- **`pid`** — процес, що писав рядок, а не майстер Puma, який збудував форматер: так розводять рядки двох воркерів. Номер — з простору контейнера, тож звіряти його з `/proc` усередині, а не з `docker top` на хості.
- **Вартість:** INFO/DEBUG журналів VM як і раніше виключає cost-exclusion фільтр Cloud Logging (§3.2).

---

## 🗺️ Архітектура спостережуваності (Поточний стан vs Цільовий)

### Поточний стан (TRL 6 — "Як є")

```
┌─────────────────────────────────────────────────────────────────┐
│                        RAILS APPLICATION                        │
│                                                                 │
│  ┌─────────────────────────────────────────────────────────┐   │
│  │  Sentry SDK (sentry-rails, sentry-sidekiq)              │   │
│  │  ✅ Налаштований  ✅ SENTRY_DSN додано у production    │   │
│  └──────────────────────────┬──────────────────────────────┘   │
│                             │ [Активний у production]          │
│                             ▼                                   │
│                     sentry.io (активний)                        │
│                                                                 │
│  ┌─────────────────────────────────────────────────────────┐   │
│  │  /metrics — 3 prod + 2 canopy таргети (§2.9, OPS.37):  │   │
│  │  web:80 (middleware) · job:9394 · coap:9395            │   │
│  │  (embedded SilkenNet::MetricsExporter; реєстр §2.8)    │   │
│  └──────────────────────────┬──────────────────────────────┘   │
│                             │ [Alloy scrapes кожні 15s]        │
│                             ▼                                   │
│  ┌─────────────────────────────────────────────────────────┐   │
│  │  Grafana Alloy (Kamal accessory; DNS-аліаси ролей ⚖️)   │   │
│  │  ✅ prometheus.scrape → 5 таргетів (process+slot)      │   │
│  │  ✅ prometheus.remote_write → Grafana Cloud (HTTPS)     │   │
│  └──────────────────────────┬──────────────────────────────┘   │
│                             │                                   │
│                             ▼                                   │
│  ┌─────────────────────────────────────────────────────────┐   │
│  │  Grafana Cloud (SaaS)                                   │   │
│  │  ✅ Prometheus (зберігання метрик)                       │   │
│  │  ✅ Grafana Dashboards (імпортовано 2026-08-29)         │   │
│  │  ✅ Grafana Alerting (правила ✅; канал ✅ 08-30)         │   │
│  └─────────────────────────────────────────────────────────┘   │
│                                                                 │
│  ┌─────────────────────────────────────────────────────────┐   │
│  │  Rails.logger → stdout контейнера (docker logs)         │   │
│  │  ✅ WARNING+ логи  ✅ Structured JSON (Sentry trace)    │   │
│  └─────────────────────────────────────────────────────────┘   │
└─────────────────────────────────────────────────────────────────┘
```

### Цільовий стан (TRL 7 — "Production-Ready")

```
┌───────────────────────────────────────────────────────────────────────┐
│                          RAILS APPLICATION                            │
│                                                                       │
│  Sentry SDK ──────────────────────────────────────────→ sentry.io   │
│  (errors, 0.1% traces)    ✅ SENTRY_DSN налаштований                 │
│                                                                       │
│  /metrics endpoint ──────→ Grafana Alloy ──remote_write──→           │
│  (метрики §2.8, Basic Auth)  (Kamal accessory)           │           │
│                                                           ▼           │
│                                                    Grafana Cloud     │
│                                                    (dashboards +     │
│                                                     alerting)        │
│                                                                       │
│  Rails.logger ───────────→ stdout контейнера (docker logs)          │
│  (WARNING+, structured)      (alerts on ERROR)                      │
└───────────────────────────────────────────────────────────────────────┘
```

---

## 📁 Карта файлів (File Map)

| Файл | Роль | Статус |
|------|------|--------|
| `Gemfile` | `prometheus-client`, `sentry-ruby/rails/sidekiq` (версії — `Gemfile.lock`) | ✅ |
| `config/initializers/sentry.rb` | Ініціалізація Sentry (DSN, sampling, exclusions, scrubbing) | ✅ |
| `config/initializers/prometheus.rb` | Визначення `SilkenNet::Metrics` (реєстр + кількість — §2.8) | ✅ |
| `app/middleware/prometheus_collector.rb` | Rack middleware: `/metrics` endpoint, IP allowlist, Basic Auth, Sidekiq gauge refresh | ✅ |
| `config/application.rb` | `config.middleware.use PrometheusCollector` | ✅ |
| `app/services/telemetry_unpacker_service.rb` | `TELEMETRY_FRAUD_DETECTED_TOTAL.increment`, `DCI_CATEGORICAL_MISMATCH_TOTAL.increment`, `GP_CONFORMANCE_MISMATCH_TOTAL.increment`, `TELEMETRY_PROCESSED_TOTAL.increment` | ✅ |
| `app/workers/unpack_telemetry_worker.rb` | `Sentry.set_tags(gateway_uid:)` | ✅ |
| `app/workers/gateway_telemetry_worker.rb` | `Sentry.set_tags(queen_uid:)` | ✅ |
| `terraform/main.tf` | `google_project_service.monitoring` (Cloud Monitoring API) | ✅ (Cloud Monitoring) |
| `terraform/iam.tf` | `roles/monitoring.metricWriter` (для GCP-native метрик) | ✅ |
| `deploy/alloy/config.alloy` | Grafana Alloy конфігурація (scrape + remote_write) | ✅ Створено |
| `prometheus.yml` (scrape config) | — | ✅ Замінено на `config.alloy` (Alloy agent) |
| `grafana/` (дашборди+правила) | Grafana Cloud SaaS | ✅ Імпортовано 2026-08-29 |
| `alertmanager.yml` | Grafana Cloud Alerting | ✅ Правила — 2026-08-29, канал — 2026-08-30 (§2.9) |

---

## 🔗 Зовнішні Залежності та ENV змінні

> 🏠 **Значення й наслідки відсутності КОЖНОЇ змінної — дзеркало [`06_04 §2.1`](06_04_Secrets_Checklist), правити ТАМ.** Тут — лише те, який компонент спостережуваності її споживає. ⊕ Пʼять рядків цієї таблиці (`PROMETHEUS_AUTH_*` · `PROMETHEUS_ALLOWED_IPS` · `SENTRY_TRACES_SAMPLE_RATE` · `SENTRY_WORKER_THREADS`) до 2026-09-04 не мали рядка в домі ВЗАГАЛІ — тобто тут була не копія, а **єдина адреса**; дірку закрито (DOC-T.98).

| ENV змінна | Обов'язкова | Де використовується | Статус |
|-----------|-------------|---------------------|--------|
| `SENTRY_DSN` | ✅ Для production | `config/initializers/sentry.rb` | ✅ Додано у `.kamal/secrets-common` |
| `SENTRY_TRACES_SAMPLE_RATE` | ❌ (default: 0.001) | `config/initializers/sentry.rb` | — |
| `SENTRY_WORKER_THREADS` | ❌ (default: 2) | `config/initializers/sentry.rb` | — |
| `RELEASE_VERSION` | ❌ (оверрайд) | `config.release` | Не постачається жодним Kamal-шляхом свідомо: release несе `KAMAL_VERSION` (§1.2); змінна лишається оверрайдом для не-Kamal процесів (анкер-демон) |
| `PROMETHEUS_ALLOWED_IPS` | ❌ | `app/middleware/prometheus_collector.rb` | Не задана (RFC 1918 + loopback дозволені за замовчуванням — accessory скрейпить із docker-мережі `kamal`) |
| `PROMETHEUS_AUTH_USER` | ✅ (рекомендовано) | `app/middleware/prometheus_collector.rb`, Alloy `config.alloy` | ⚠️ deploy-поверхні не має — вона зникла з платформою (OPS.37); колектор auth-skip'ає приватні діапазони, тож unset = чесний skip |
| `PROMETHEUS_AUTH_PASSWORD` | ✅ (рекомендовано) | `app/middleware/prometheus_collector.rb`, Alloy `config.alloy` | ⚠️ deploy-поверхні не має (OPS.37); unset = чесний auth-skip |
| `GRAFANA_REMOTE_WRITE_URL` | ✅ Для production | `deploy/alloy/config.alloy` (Kamal accessory) | ✅ У `.kamal/secrets-common` |
| `GRAFANA_REMOTE_WRITE_USERNAME` | ✅ Для production | `deploy/alloy/config.alloy` (Kamal accessory) | ✅ У `.kamal/secrets-common` |
| `GRAFANA_REMOTE_WRITE_TOKEN` | ✅ Для production | `deploy/alloy/config.alloy` (Kamal accessory) | ✅ У `.kamal/secrets-common` |

---

## 📋 Висновки аудиту

### Що реально реалізовано (TRL 6 факти)

1. **Prometheus-client інтегрований** — повний реєстр метрик визначено (кількість — §2.8), `/metrics` endpoint працює з IP-захистом + Basic Auth.
2. **Sentry SDK встановлений і налаштований** — zero-noise конфігурація (набір виключень — SSOT `config/initializers/sentry.rb`), автоматична Sidekiq-інтеграція, PII-scrubbing.
3. **Інструментація в бізнес-логіці** — всі критичні операції (телеметрія, OTA, EWS, CoAP, тижневий якір) мають Prometheus-лічильники.
4. **GCP Cloud Logging** — cost-control фільтр (журнали VM — лише WARNING+) заведено в terraform; логи контейнерів туди не доходять (виміряно 2026-12-25, Частина III).
5. **Structured JSON logging** — активовано у production: `severity`, `timestamp`, `message` (у web-рядках — із `request_id` у дужках), `service`, `slot`, `pid`, а за активного спану — `sentry_trace_id` і `sentry_span_id`.
6. **Grafana Alloy** — Kamal accessory скрейпить `/metrics` кожні 15s, пушить у Grafana Cloud через remote_write.

### Що залишилось (операційні задачі)

Дашборд, правила й канал доставки вже в стеку (§2.9). ⛔ Руками в UI їх не створювати: правило поза IaC червонить `import.rb --verify`; зміна — правкою `deploy/grafana/**` та імпортом (`deploy/grafana/README.md`). Відкрите — [`00_07`](00_07_Action_Plan_Tracker) S2.4.

### Наступні кроки

1. ✅ Prometheus Server — вирішено через Grafana Alloy → Grafana Cloud.
2. ✅ Grafana — вирішено через Grafana Cloud SaaS.
3. ✅ Alertmanager — вирішено через Grafana Cloud Alerting.
4. ✅ Дашборд і правила — у стеку з 2026-08-29, канал доставки — з 2026-08-30 (§2.9).

---

## 🏗️ Архітектурне Рішення: Чому `prometheus-client`

### Альтернативи, що розглядались

| Інструмент | Потрібні gems | Плюси | Мінуси |
|---|---|---|---|
| **Yabeda** (`yabeda-prometheus`, `yabeda-sidekiq`, `yabeda-rails`) | 4–5 gems | Nice DSL, auto-instruments Rails/Sidekiq | Транзитивні залежності, "магічна" авто-інструментація, повільніший maintenance cadence |
| **OpenTelemetry** (`opentelemetry-sdk`, `opentelemetry-exporter-otlp`, adapters) | 6–10 gems | Industry standard для traces/spans/logs | Масивний overhead для нашого use case (нам потрібні counters/gauges, не distributed tracing), складне налаштування, vendor-орієнтований |
| **`prometheus-client`** (один gem) | **1 gem** | Офіційний Prometheus Ruby client, thread-safe, zero magic, ідеально для кастомних бізнес-метрик | Немає авто-інструментації (що нам і потрібно — інструментуємо лише те, що важливо) |

### Чому обрано `prometheus-client`

1. **Lean** — Один gem, нуль транзитивного bloat. Gemfile залишається чистим.
2. **Офіційний** — Підтримується самою організацією Prometheus (не community wrapper).
3. **Thread-safe** — Критично для Sidekiq workers (15 потоків × усі черги `config/sidekiq.yml`).
4. **Кастомні метрики** — Нам потрібні domain-specific counters (`scc_minted_total` — ⊕ знято зрізом W1, `rpc_errors_total` — ⊕ знято ⚖️ 2026-12-13, §2.8), а не generic Rails request histograms. Авто-інструментація Yabeda додає шум.
5. **Rails 8.1 native** — Працює з `ActiveSupport::Notifications`. Немає конфліктів з framework.
6. **Без Redis залежності** — Метрики живуть у пам'яті процесу. Без зайвої інфраструктури.
