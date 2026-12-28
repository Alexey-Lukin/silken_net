# 04_01: Моделі Даних та Сутності

## 🎯 Мета

Зафіксувати повну структуру реляційної бази даних (PostgreSQL) та ActiveRecord моделей для моноліту Ruby on Rails 8.1. Цей документ є **вичерпним довідником** усіх моделей, concerns, ключових індексів, AASM-машин стану та seeds-стану системи. Повнота реєстру гейтована `scripts/model_doc_sync.rb`, тому лічильники тут свідомо не наводяться — попередній ручний лічильник уже мовчки протухав (§12). Визначає, як фізичні об'єкти (дерева, шлюзи) та абстрактні концепції (організації, ролі, аудит, тижневий якір) пов'язані між собою в єдину Кіберфізичну Державу SilkenNet.

---

## ✅ Статус

- **Поточний TRL:** TRL 5 (⚖️ founder 2026-12-25, [`00_03 §1`](00_03_TRL_Matrix_HIL_and_Beyond); доти — 8). Схема БД затверджена, міграції написані, поліморфні зв'язки та індекси оптимізовані для planetary-scale highload. Відкрите: data-шар беклог → [`00_07 §04`](00_07_Action_Plan_Tracker); §12 doc↔schema синхронність — enforced `model_doc_sync`-гейтом ([`00_06 §3`](00_06_SSOT_Documentation_Standard)), не ручний моніторинг.

---

## 🔗 Cross-references

| Ресурс | Опис |
|--------|------|
| [`03_01` — Firmware Lifecycle and DMA](03_01_Firmware_Lifecycle_and_DMA) | Фізичний рівень (Soldier/Queen DID, RTC) |
| [`04_02` — Business Logic and Services](04_02_Business_Logic_and_Services) | Бізнес-логіка (сервіси над моделями) |
| [`03_06` — Factory Flashing and Key Provisioning](03_06_Factory_Flashing_and_Key_Provisioning) | HardwareKey HKDF/K_seed деривація (03_06 §2/§3): aes_key, lorenz_seed |
| [`00_07` — Action Plan Tracker](00_07_Action_Plan_Tracker) | Open backlog (§04 data-шар) |

### Конвенція впорядкування розділів

1. **§0 PostgreSQL Інфраструктура** — extensions, тригери, партиціонування (horizontal infra, не модель).
2. **§1 Concerns** — повторно вживані mixins (`include` у моделях). Свідомо перед моделями: модель може посилатися на concern у власному рядку.
3. **§2–§7** — domain-grouped моделі за **онтологічними шарами** реальної системи:
   - §2 Біологічний (TreeFamily, Tree, Cluster) — фізичний об'єкт моніторингу
   - §3 Апаратний (Gateway, HardwareKey, DeviceCalibration, TelemetryLog, GatewayTelemetryLog) — IoT-edge
   - §4 AI / OTA / Актуатори (TinyMlModel, BioContractFirmware, Actuator, ActuatorCommand) — інтелект та фізична відповідь
   - §5 Люди та Організації (Organization, User, Session) — соціальний шар
   - §6 Економічний — ⚫ моделей не лишилось: `NaasContract` знято з договором NaaS (ARCH.123), `Wallet`/`BlockchainTransaction`/`TelemetryArchiveBatch` — зрізом W1
   - §7 Інтелект та Аудит (AiInsight, EwsAlert, AuditLog, MaintenanceRecord, EthereumAnchor, SystemParameter, ProvisioningSession) — спостережуваність + governance
4. **§8 Seeds, §9 Індекси, §10 Карта зв'язків, §11 Архітектурні Принципи, §12 SSOT Drift Register** — horizontal cross-cuts (не належать до конкретного домену; стосуються всіх моделей одразу).

> **Anti-pattern, якого уникаємо:** змішувати моделі з різних доменів в одній секції лише за схожою назвою (наприклад, `BlockchainTransaction` жив у §6 Економіка (⊕ знято зрізом W1), а `EthereumAnchor` — в §7 Аудит, хоч обидва "blockchain-related", бо відповідальність різна: одна — фінансовий tx, інша — read-only L1 evidence).

---

## 📑 Зміст

<!-- TOC:AUTO:START -->
- [0. PostgreSQL Інфраструктура](#-0-postgresql-інфраструктура) — extensions, тригери, партиціонування (2 таблиці), TimescaleDB rationale
- [1. Concerns](#-1-concerns) — 7 mixin'ів (Auditable, EthAddressValidatable, Firmwareable, GeoLocatable, HasArgon2Password, NormalizeIdentifier, OtaChunkable)
- [2. Біологічний Рівень](#-2-біологічний-рівень) — TreeFamily, **Tree** (Soldier), Cluster
- [3. Апаратний Рівень](#-3-апаратний-рівень) — **Gateway** (Queen), HardwareKey, DeviceCalibration, **TelemetryLog** (partitioned), GatewayTelemetryLog (partitioned)
- [4. AI / OTA / Актуатори](#-4-ai--ota--актуатори) — TinyMlModel, BioContractFirmware, Actuator, ActuatorCommand
- [5. Люди та Організації](#-5-люди-та-організації) — Organization, User, Session
- [6. Економічний Рівень](#-6-економічний-рівень) — ⚫ знято (NaasContract — ARCH.123; Wallet і BlockchainTransaction — W1)
- [7. Інтелект та Аудит](#-7-інтелект-та-аудит) — AiInsight, EwsAlert, AuditLog, MaintenanceRecord, EthereumAnchor, SystemParameter, ProvisioningSession
- [8. Seeds — Початковий Стан Системи](#-8-seeds--початковий-стан-системи)
- [9. Ключові Індекси](#-9-ключові-індекси)
- [10. Карта Зв'язків](#-10-карта-звязків)
- [11. Архітектурні Принципи БД](#-11-архітектурні-принципи-бд)
- [12. SSOT Drift Register (Doc ↔ Schema Sync)](#-12-ssot-drift-register-doc--schema-sync)
<!-- TOC:AUTO:END -->

> **Bold** = модель/таблиця з партиціонуванням RANGE BY `created_at`. Звертання за відомим рядком несе межу по `created_at` — §3, блок [S6.16].

---

## 🏛️ 0. PostgreSQL Інфраструктура

### Розширення

| Розширення | Призначення |
|------------|-------------|
| `postgis` | Геопросторові запити (ST_Contains, ST_MakePoint, GIST-індекси) |
| `pg_trgm` | Trigram-нечіткий пошук назв через GIN. ⚠️ **Поточного споживача немає.** Розширення лишається встановленим; комірка стоїть як запис про відсутність споживача, а не як опис живого шляху |

### Тригери

**Жодного.** ⚠️ Тут жив `sync_cluster_geo_boundary()`; знято разом із переходом `clusters.geo_boundary` на `GENERATED ALWAYS ... STORED` ([E.36], §2 нижче). Рядок лишається як запис про порожню множину, а не як пропуск: тригерна функція у `structure.sql` є окремим класом ризику (`pg_dump` не зберігає `OR REPLACE`), тож «тригерів немає» — властивість, варта оголошення.

### Партиціонування (RANGE BY created_at)

| Таблиця | Стратегія | Причина |
|---------|-----------|---------|
| `telemetry_logs` | RANGE by month | Мільйони рядків/місяць від Солдатів |
| `gateway_telemetry_logs` | RANGE by month | Тисячі рядків/місяць від Королев |

Партиції створюються rolling-window'ом (`PartitionMaintenanceWorker` — **попередній + поточний + наступний** місяць, щодня), тож точний перелік живе у `db/structure.sql`, не тут. Усі + `_default`. ⚠️ **Найраніший місяць НЕ називається тут числом**: він рухається разом із вікном воркера, а разова прибирачка порожніх листів (2026-09-01) уже одного разу зробила записане тут `y2026m01` неправдою.

**Автоматизація:** `PartitionMaintenanceWorker` (черга `default`) щодня о 00:30 UTC гарантує існування партицій для **попереднього, поточного та наступного місяця** для обох партиційованих таблиць (`telemetry_logs`, `gateway_telemetry_logs`; третю — `blockchain_transactions` — знято зрізом W1). Назва партиції формується за шаблоном `<table>_y<YYYY>m<MM>` (напр. `telemetry_logs_y2026m04`). Операція ідемпотентна — `CREATE TABLE IF NOT EXISTS`. SSOT константа: `PartitionMaintenanceWorker::PARTITIONED_TABLES`. При додаванні нової RANGE-таблиці — внесіть її **і сюди (§0)**, і у `PARTITIONED_TABLES`, і у `spec/workers/partition_maintenance_worker_spec.rb` (очікуване число OK-ліній = `tables × 3 months`). 🔴 **ПОПЕРЕДНІЙ місяць у вікні — не запас, а діапазон, у який система реально пише:** `db/seeds.rb` датує «мовчунку» моментом останнього почутого пакета (`73.hours.ago`), а `LoadTest::Provisioning#seed_history!` розтягує історію 12-год кроками — тож першого-третього числа обидва цілять у попередній місяць. Доти вужче вікно МАСКУВАВ застиглий календар дампу; щойно той перестав нести минуле, `db:seed` кроку 7 [`06_01`](06_01_Deployment_Kamal_Terraform) осідав у `_default` і незворотно блокував партицію того місяця (виміряно 2026-09-01 відтворенням `PG::CheckViolation`; рунбук [`06_06 §5.5`](06_06_Disaster_Recovery_and_Backup)).

> **📝 Розглянута альтернатива — TimescaleDB (E.37):**
> Для IoT-телеметрії такого масштабу розглядалось розширення TimescaleDB (hypertables, continuous aggregates, автоматична компресія до 90% економії місця). **Чому відхилено для поточного TRL:**
> - Нативний PostgreSQL RANGE partitioning повністю покриває потреби TRL 6-8 (мільйони рядків/місяць, partition pruning — межею `created_at` у самому запиті; One-Home-хелпери звертання за відомим рядком знято зрізом W1 разом з останніми викликачами)
> - TimescaleDB-extension **недоступний на GCP Cloud SQL** (не в allow-list; вимагає `shared_preload_libraries`) — наш prod-Postgres ([`06_06`](06_06_Disaster_Recovery_and_Backup)) його фізично не прийме; шлях = ClickHouse-OLAP / Timescale Cloud окремим інстансом / pg_partman
> - Continuous Aggregates можна замінити `AiInsight` воркером (вже реалізовано: денна агрегація)
> - При масштабуванні за 100M+ рядків/місяць — переглянути рішення (ClickHouse або Timescale Cloud)

### DB-level integrity backstops [ARCH.56]

Кожна Ruby-`uniqueness`-валідація має **дзеркальний unique-індекс** (race-вікно між SELECT і INSERT валідація не закриває): `organizations.name` · `clusters.name` · `tree_families.name` · `actuators (gateway_id, endpoint)` · `bio_contract_firmwares.version` · `tiny_ml_models.version` · `device_calibrations.tree_id` (`has_one`: друга row = phantom; `Tree.after_create` сам створює калібровку (⊕ гаманець — до зрізу W1), тож фабрики специв реюзають авто-створені через `initialize_with`).

Money-інваріант (CHECK `wallets_balance_invariants`) і `blockchain_transactions.amount` знято зрізом W1 разом із таблицями. **Колонка стану кожної моделі з `AASM` — `NOT NULL`** ([`00_07`](00_07_Action_Plan_Tracker) UI.22): гем дивився, чи не порожній стан, після кожного завантаження рядка й порожній мовчки читав як початковий; тепер перевірку має лише новий запис (`config/initializers/aasm.rb`), а порожнечу не пускає база — носій обох половин `spec/initializers/aasm_spec.rb`, він сам бере й наступну таку модель. ⛔ Дефолту в `ews_alerts.status` і `actuators.state` немає свідомо: із ним початковий стан не рахувався б зміною, і `saved_change_to_status?` на створенні мовчав би. Композитний PK партиційованих таблиць вимагає `self.primary_key = "id"` у моделі — інакше `record.id` повертає масив `[id, created_at]` (TelemetryLog / GatewayTelemetryLog — обидві декларують; `BlockchainTransaction` знято зрізом W1). ⚠️ **Клас куплено кровʼю, і його вартий памʼятати без носія** (ARCH.56, 2026-07-26): четверта партиційована модель тодішнього дерева декларувала `self.primary_key = [:id, :created_at]`, через що `record.id` віддавав МАСИВ — він летів у bigint-колонку (`StatementInvalid` повз rescue → DeadSet) і друкувався як `"id": [42, …]` у публічній JSON-відповіді через блупринт-`identifier`. Тобто композитний DB-PK — вимога партиціювання, а скалярний AR-PK — вимога всього, що читає `.id`. Живого інстансу в дереві немає; правило лишається чинним для КОЖНОЇ нової партиційованої моделі.

---

## 🔧 1. Concerns

Сім спільних модулів, що підключаються через `include` до відповідних моделей.

### `Auditable`
**Використовується:** `ActuatorCommand`, `User`, `SystemParameter` (+ сервіс `HardwareKeyService`; `NaasContract` знято з договором NaaS, ARCH.123)

**[ARCH.57]** Запис привілейованих дій у tamper-evident AuditLog-ланцюг: `record_audit_trail!(action:, organization_id:, auditable:, user_id:, ip_address:, user_agent:, metadata:)` — async (дзеркало MRV.1), актор = людський ініціатор або `Auditable.system_actor_id` (`oracle_executioner`; без актора → WARN-skip, дію не валимо). Coverage-мапа + хук-механізм → §7 AuditLog-картка.

---

### `EthAddressValidatable`
**Використовується:** boot-guard `Security::Web3NetworkGuard` (форма + предикат `eip55_valid?` для env-адреси якоря); моделей-носіїв після зрізу W1 немає

Два шари валідації Ethereum/Polygon-адрес: **форма** + **EIP-55 контрольна сума** [ARCH.56].

```
ETH_ADDRESS_FORMAT = /\A0x[a-fA-F0-9]{40}\z/
```

Макро моделі `validates_eth_address` (і ключі `errors.messages.invalid_eth_address` / `invalid_eip55_checksum`) знято зрізом W1 разом з останніми носіями — `Organization.crypto_public_address`, `Wallet`, `BlockchainTransaction`; тіло — тег `pre-w1-cut-2026-12-04`.

**Правило суми** (сам EIP-55; рахує гем `eth`): адреса в ОДНОМУ регістрі — все-нижньому або все-верхньому — суми не несе, тож приймається як є; **mixed-case суму НЕСЕ**, тож вона мусить збігтися, інакше `EIP55_MESSAGE`. Форма й сума — ОКРЕМІ валідації: зламаний рядок дає одну причину, не дві. Сам shape-regex друкарську помилку побачити не може (40 hex лишаються 40 hex після підміни символа — кошти пішли б на неіснуючу адресу), і саме тому предикат `EthAddressValidatable.eip55_valid?` = One-Home правила: ним же boot-guard звіряє env-адресу якоря (`ETHEREUM_ANCHOR_CONTRACT`; ⊕ `DAO_TREASURY_ADDRESS` і адреси контрактів SCC/SFC знято зрізами W1/W4) — там мис-пейст інакше лишається тихим до першої транзакції.

---

### `Firmwareable`
**Використовується:** `Tree`, `Gateway`

OTA-lifecycle для IoT-пристроїв. Додає enum `firmware_update_status` (7 станів) та AASM-машину.

| Стан | Значення | Опис |
|------|----------|------|
| `fw_idle` | 0 | Немає активного оновлення |
| `fw_pending` | 1 | Оновлення заплановано |
| `fw_downloading` | 2 | Завантаження чанків через LoRa |
| `fw_verifying` | 3 | Верифікація SHA-256 |
| `fw_flashing` | 4 | Запис у Flash пам'ять STM32 |
| `fw_failed` | 5 | Збій OTA |
| `fw_completed` | 6 | Успішно оновлено |

AASM-переходи: `schedule_update` → `start_download` → `start_verification` → `start_flashing` → `complete_update`. Збій на будь-якому етапі → `fail_update`. Скидання → `reset_firmware`.

> 🔴 ⚠️ **`fw_pending` не write-only, а БЕЗ ПИСАЧА ВЗАГАЛІ**. Присуд `ARCH.85` зробив детекцію mismatch **спостережною**: дієвий `update_all(firmware_update_status: :fw_pending)` **знято**, метод лише логує. ⚠️ **Але ЧИТАЧ живий, і він на ГАРЯЧОМУ шляху** — `TelemetryUnpackerService#check_firmware_mismatch!` гейтує власну гілку предикатами `firmware_fw_idle?/…_completed?/…_failed?`, і робить це ВСЕРЕДИНІ транзакції `commit_telemetry`: зняття колонки дало б `NoMethodError` → відкат транзакції → **втрату `TelemetryLog`** на кожному кадрі з розбіжним contract-id. Тобто «нуль писачів» ≠ «мертвий код». ⊕ Сім подій AASM-машини при цьому не викликались у проді **жодного разу за історію репо** (`git log --all -S` по кожній = 0) — машину додали тим комітом, що переводив шість ІНШИХ моделей на події, і жодного воркера в неї не перевели. ⊕ Словник семи станів **дзеркалить реальний автомат прошивки** (`OTA_FINALIZE_WAIT/APPLY/REJECT`, CRC32 + dual-gate (magic + Ed25519-печатка, FW.23), `Flash_Write_Contract`, anti-rollback hiwater), тож він не вигаданий — бракує лише wire-фіда ФАЗ: пристрій звітує самий `FwContractReport [semantic|reverted|hiwater]`, без per-фазних переходів. Умову оживлення назвав сам `ARCH.85` — «після того, як лічильник покаже правдоподібні числа на живому флоті». Доля машини → [`00_07` ARCH.59](00_07_Action_Plan_Tracker).
>
> ⊕ **Асиметрія обернена до інтуїтивної: жива саме Tree-половина, мертвіша — Gatewayʼина** [ARCH.59]. Шлюзу те саме питання вже відповідає власна трійця `state` + `pending_firmware_id` + `ota_started_at` ([`04_02 §11`](04_02_Business_Logic_and_Services) `GatewayStalenessSweepWorker`), тобто на `Gateway` цей concern **дублює наявний механізм**, а не доповнює його — і саме тому «зняти машину цілком» не є симетричним рішенням для двох моделей.

---

### `GeoLocatable`
**Використовується:** `Tree`, `Gateway`

WGS-84 валідація координат.

| Поле | Діапазон |
|------|----------|
| `latitude` | -90..90 |
| `longitude` | -180..180 |

Метод: `geolocated?` — обидва поля присутні.

---

### `HasArgon2Password`
**Використовується:** `User`

Замінює `has_secure_password` на Argon2id (переможець Password Hashing Competition, рекомендація OWASP). Memory-hard, стійкий до GPU/ASIC атак. Інтерфейс сумісний з Rails: `password=`, `authenticate(password)`, `password_salt`. Без пароля в записі `authenticate` рахує хеш так само, тож вхід (`SessionsController#create` питає `User.new`, коли пошти немає) не видає часом, чи така пошта зареєстрована [SEC.32].

---

### `NormalizeIdentifier`
**Використовується:** `Tree`, `Gateway`, `HardwareKey`

Нормалізація апаратних ідентифікаторів: `strip + upcase`.

```ruby
normalize_identifier :did   # Tree  → "SNET-1A2B3C4D"
normalize_identifier :uid   # Gateway → "SNET-Q-1A2B3C4D"
normalize_identifier :device_uid  # HardwareKey
```

---

### `OtaChunkable`
**Використовується:** `TinyMlModel`, `BioContractFirmware`

Розбиття бінарного payload на CoAP-сегменти для OTA.

| Метод | Результат |
|-------|-----------|
| `chunks(512)` | `Array<String>` — масив бінарних чанків по 512 байт |
| `total_chunks(512)` | `Integer` — кількість чанків |

Потребує реалізації `#binary_payload` та `#payload_size` в моделі.

---

## 🌲 2. Біологічний Рівень

### `TreeFamily` — Генетичний Шаблон

**Призначення:** Вид дерева (порода). Містить властивості породи — товщину кори, щільність крони, вогнестійкість; порогів Лоренца немає.

**Асоціації:**
- `has_many :trees, dependent: :restrict_with_error` — захист: не можна видалити, поки є живі носії геному

**Ключові поля:**

| Поле | Тип | Опис |
|------|-----|------|
| `name` | string | Унікальна назва (напр. "Сосна Звичайна") |
| `scientific_name` | string | Латинська назва (nullable, для міжнародних контрактів); унікальна, коли заповнена — порожній рядок форми зберігається як NULL |
| `biological_properties` | jsonb | `bark_thickness`, `foliage_density`, `fire_resistance_rating` (поріг пожежі, °C; не вищий за межу прийому температури `TelemetryUnpackerService::SAFE_TEMP_RANGE` — вищий вимкнув би тривогу мовчки; `sap_flow_index` знято [ARCH.102] ⚖️ 08-20 — споживача не існувало; `optimal_z_target` [FW.66] — разом із родинною смугою; історичні ключі в jsonb нешкідливі) |

**Ключові методи:**

| Метод | Повертає | Опис |
|-------|----------|------|
| `display_name` | String | "Quercus robur (Дуб звичайний)" або просто назва |

> 🔴 **[ARCH.84] `biological_properties` нормалізується ПЕРЕД валідацією, і це не гігієна — це дві живі поломки.** `store_accessor` кладе в JSONB рівно те, що приїхало, а з HTML-форми приїжджає **рядок**. Звідси: (1) порожній `number_field` шле `""`, `allow_nil` його не покриває — і кожна ОПЦІЙНА властивість ставала де-факто обовʼязковою (єдиний UI-шлях завести породу відповідав 422 «is not a number»); (2) заповнене поле осідало рядком, а `AlertDispatchService` ним арифметичить — `temperature_c >= "60"` (fire-поріг бере `fire_resistance_rating`) кидає `ArgumentError`, і ціна оманлива: його ловить сусідній `rescue ArgumentError` і рапортує «корупція Base64» на невинний шлюз, тобто провину приписано не туди. Тому `before_validation :normalize_biological_properties`: порожній рядок → ключ знімається, числовий рядок → число, **нечисловий лишається рядком** (щоб `numericality` про нього доповіла). ⛔ Не міняти на `to_f`: він зробив би «abc» нулем, тобто невалідне валідним, а fire-поріг — нульовим. ⚠️ `normalizes` тут не працює — `store_accessor` не є справжнім атрибутом (переміряно).
>
> 🔴 **[ARCH.86] Імпедансної осі тут НЕМАЄ, і це присуд, а не пропуск.** `baseline_impedance` (з `presence: true`), `death_threshold_impedance`, `stress_level` і пара `attractor_thresholds`/`_cached` знято: пристрій імпеданс не міряє й ніколи не слав (немає поля в жодній ері wire-формату, ADC Солдата має два канали, у BOM немає компонента), а сідові значення були рядом номіналів резисторів E12. Смуга Лоренца, якою судить DCI, — заводська (`Tree::DEVICE_DEFAULT_LORENZ_BAND`), родинної немає [FW.66]; знята пара мала нуль продакшн-викликачів, а її докстрінг називав неіснуючих. ⛔ Не відбудовувати без рішення про сенсорний тракт — підстава й дослідження в [`00_07 §🗄️`](00_07_Action_Plan_Tracker) ARCH.86.
>
> ⚖️ **[ARCH.84] `carbon_sequestration_coefficient DEFAULT 1.0 NOT NULL` ЛИШАЄТЬСЯ — присуд founder 2026-08-19, і підстава в тому, що шкала ВІДНОСНА.** Дуб 1.5, сосна 0.8, тож `1.0` означає «рівно середній вид» — це законне значення, а не підстановка на місце невиміряного, і саме цим колонка відрізняється від решти класу. ⚠️ **Механізм не той, що здається:** порожнє поле форма ВІДХИЛЯЄ (`numericality` без `allow_nil` → 422), тобто дефолт спрацьовує не «коли забули», а показується людині вже підставленим у `number_field` — значення АВТОРСЬКЕ, підтверджене збереженням. ⛔ Не робити nullable: колонка годує `weighted_growth_points` → `Wallet#credit!` → мінт, тож нульабельність купила б fail-closed-гілку на грошовому тракті заради величини, яка визначена. ⊥ Дзеркало з ПРОТИЛЕЖНИМ вердиктом — `device_calibrations.vcap_coefficient` (той самий `DEFAULT 1.0`, але писача немає взагалі): картка `DeviceCalibration` нижче. **Однакова форма дефолту не означає однакового вердикту — вирішує наявність писача, не число.**
>
> ⊕ **Перевернуто ⚖️ «П4 — W1» Р2** (founder 2026-12-04, [`01_03 §4`](01_03_Node_Rulings); текст опції: «Ідуть зарахування, відро E.64 з алертом, гаманець в UI й API, «carbon points», коефіцієнт породи (твоє ARCH.84 було «лишається»). …»): колонку знято міграцією W1 (`RemoveW1MintData`) разом із `weighted_growth_points` і зарахуванням балів у гаманець — вага породи мала єдиного читача, інтейк, що зважував бали перед кредитом. Збережена форма вище — свідок перевернутого присуду ([`00_05 §7`](00_05_AI_Native_Operating_Model), Маркес); її ⛔ «не робити nullable» і дзеркало з `vcap_coefficient` втратили предмет разом із колонкою. Тіло коду — тег `pre-w1-cut-2026-12-04`.

**Callbacks:** немає — порогів Лоренца в родини немає [FW.66], тож кешувати й інвалідувати нічого. ⛔ Не дописувати сюди `invalidate_thresholds_cache`: такого методу в моделі нема (виміряно 2026-09-03, OPS.38).

---

### `Tree` — Солдат (основний юніт моніторингу)

**Призначення:** Дерево з радіо-вузлом — капсулою на STM32WLE5CC.

**Includes:** `AASM`, `Firmwareable`, `GeoLocatable`, `NormalizeIdentifier`

**Асоціації:**

| Зв'язок | Тип | Опис |
|---------|-----|------|
| `cluster` | `belongs_to, optional` | Геосектор |
| `tree_family` | `belongs_to` | Геном (порода) |
| `tiny_ml_model` | `belongs_to, optional` | Активна ML-модель |
| ⚫ *знято* | — | `wallet` (`has_one`, вуглецевий гаманець) — знято зрізом W1 разом із моделлю `Wallet` (§6) |
| `hardware_key` | `has_one` via `did/device_uid` | AES-128 ключ |
| `device_calibration` | `has_one, dependent: :destroy` | Офсети датчиків |
| `telemetry_logs` | `has_many, dependent: :delete_all` | Сирі пакети з поля |
| `ews_alerts` | `has_many, dependent: :delete_all` | Тривоги |
| `maintenance_records` | `has_many, polymorphic` | Журнал обслуговування |
| `ai_insights` | `has_many, polymorphic` | Висновки Оракула |

**Ключові поля:**

| Поле | Тип | Опис |
|------|-----|------|
| `did` | string | `SNET-[8 HEX]` — ДЕРИВОВАНИЙ з 96-біт silicon UID (murmur3-fmix32, [`03_01 §7`](03_01_Firmware_Lifecycle_and_DMA)); НЕ сирий апаратний ідентифікатор |
| `silicon_uid_hex` | string | [FW.54] 24-hex кремнієвий паспорт (три %08X-слова UID); unique-nullable — відрізняє re-flash від DID-колізії (quarantine); nil = legacy-дерево до one-pass провіженінгу або плата стенда (`lib/frame_bridge.rb`: у її кадрі паспорта немає) |
| `status` | enum | `active(0) / dormant(1) / removed(2) / deceased(3)`. `dormant` — сон, який оголосила людина, або плата із заводу, якої в лісі ще немає: розводять їх координати (⚖️ під автоматом нижче) |
| `firmware_update_status` | enum | OTA lifecycle (via Firmwareable) |
| `latitude`, `longitude` | decimal | WGS-84 координати (via GeoLocatable) |
| `last_seen_at` | datetime | Останній пакет телеметрії. `nil` — на своєму місці вузол ще не озивався: реєстрація біля дерева стирає те, що чули на столі, разом із напругою |
| `latest_voltage_mv` | integer | Денормалізована **напруга шини живлення MCU** (мВ VDDA, VREFINT-калібрування — [`03_01`](03_01_Firmware_Lifecycle_and_DMA) FW.50). ⚠️ **[ARCH.99]** НЕ заряд іоністора: каналу Vcap на вузлі не існує, тож за LDO здоровий вузол стоїть біля номіналу 3300 мВ (на прямій шині — за напругою елемента, [`03_01 §1.4`](03_01_Firmware_Lifecycle_and_DMA)) ⊕ 0 мВ у кадрі — слід відмови АЦП, не вимір: розпакувальник пише його NULL [FW.50], і `mark_seen!` колонку тоді не чіпає |
| `latest_stress_index` | **decimal, nullable** | Денормалізований stress_index від `InsightGeneratorService` за добу звіту (`AiInsight.reporting_date`); перепрогін давньої доби колонки не рухає. ⚡ **[ARCH.84]** `NULL` = «не виміряно **за цю добу**» — окремий СТАН, не нуль, див. нижче |
| `altitude` | numeric | ⚠️ **Не задротовано** [ARCH.103]: нуль посилань у `app/`/`lib/`, `GeoLocatable` знає лише lat/lng. Намір колись стояв у [`00_02 §1`](00_02_Academic_Integration_and_IP) (висоти Queen-шлюзів за оглядовими точками), але його знято й обернено — висоту судить link budget, не історія місця; жоден інженерний розділ його й не розвивав — link-budget [`02_01 §5.3`](02_01_Hardware_Architecture_and_BOM) моделює відстань і матеріали, не висоту |
| `firmware_version` | string | ⚠️ **Писача немає** [ARCH.103]: `NULL` = «не виміряно», і екран `/firmwares` так і друкує. Що справді виконує вузол, каже його звіт contract-id — `telemetry_logs.firmware_version_id` (на CCM лише залишок за модулем 128) |

**AASM State Machine (column: `status`):**

```
завод (factory:flash) ──► dormant
active ──suspend──► dormant
active/dormant ──decommission──► removed
active/dormant/removed ──declare_deceased──► deceased
dormant ──reactivate──► active   (плату із заводу — реєстрація біля дерева)
```

> ⚖️ **Плата із заводу спить, доки її не зареєструють біля дерева — ДЕЛЕГОВАНО founder-ом 2026-12-25** («вирішуй» — на картку з рекомендацією). **Рішення:** дерево, яке створює `factory:flash` (`FactoryFlashing::TreeResolver`), народжується `dormant`; живим його робить реєстрація ([`04_03 §5.2`](04_03_REST_API_v1_Reference)), і вона ж забуває, коли й з якою напругою плату чули на столі. **Підстава:** активні — це дерева в лісі: їх лічать екрани, звіт клієнтові й leaf0 якоря ([`05_04 §3`](05_04_Ethereum_L1_State_Anchor)), а плата, яку перевірили й вимкнули, за добу піднімала повістку «дерево мовчить». **Ціна:** вузол, який повісили й не зареєстрували, сторож тиші не стереже ([`06_08 §1.3`](06_08_Resilience_and_Failover_Policy)), голосом сектора він не рахується (`Cluster.heard`), і в добове зведення ділянки його виміри не входять; доки його чути, про це кажуть екрани (`#heard_unregistered?`), а тривоги з його кадрів (пожежа) йдуть, як від живого. ⊕ Дві складові, яких картка не несла (машинне): (1) плата, що померла між столом і деревом, повістки теж не дасть — зареєстровану, але ще не почуту біля дерева сторож не бачить, як і кожен новий вузол ([`00_07`](00_07_Action_Plan_Tracker) SILENCE-1); (2) відкат бази забуває реєстрації, зроблені після точки бекапу, і ті дерева знову сплять, доки їх не зареєструють наново ([`06_06 §5.8`](06_06_Disaster_Recovery_and_Backup), крок 5). **Найслабше:** `dormant` тепер каже дві речі, і розводять їх лише координати; жодна партія плат цим шляхом ще не йшла.

**Константи:**
- ⛔ **`VCAP_MIN_MV` / `VCAP_MAX_MV` / `LOW_POWER_MV` ЗНЯТО** — [ARCH.99], присуд founder 2026-08-13. Вони описували шкалу іоністора, а прикладались до `latest_voltage_mv` = мВ VDDA. За LDO 3.3 В (хімія понад 3.6 В — ⚖️ Б3 «тракт», [`01_03 §4`](01_03_Node_Rulings)) ця шина стоїть на номіналі й **про запас енергії мовчить**, крім холодного dropout, тож шкала «скільки лишилось» на ній — фабрикація, хай би які межі їй дати. Разом із константами знято `charge_percentage` і `low_power?`. **Разом із вибором хімії повертається ПИТАННЯ, не шкала:** на прямій шині (хімія в 1.8–3.6 В) VDDA — напруга самого елемента, а окремого каналу запасу у вузлі немає — ні дільника, ні накопичувача, який він міряв би (механіка — [`03_01 §1.4`](03_01_Firmware_Lifecycle_and_DMA), стан — [`00_07` — FW.50](00_07_Action_Plan_Tracker)); носій заборони — `spec/models/tree_spec.rb` «energy semantics [ARCH.99]»
- `SILENCE_THRESHOLD = 24.hours` — [transitional] дефолт порога тиші, ОДИН дім на `scope :silent`, `#fresh_signal?` і його SQL-двійник `scope :fresh_signal`; рантайм веде `TreeStalenessSweepWorker` через `SystemParameter`. **Дім сигналу «мало енергії»** — тиша: за LDO шина запасу не показує (↑). ⚠️ Тиша каже «не чути», а не «чому»: елемент вичерпано, вузол зламано або він тимчасово замовк на морозі (⚖️ Б3, [`01_03 §4`](01_03_Node_Rulings)); як саме елемент доходить кінця під кадром, не виміряно — [`00_07` — FW.50](00_07_Action_Plan_Tracker)
- `DID_FORMAT = /\ASNET-[0-9A-F]{8}\z/`
- `GLOBAL_LORENZ_Z_MIN = 2.0` · `GLOBAL_LORENZ_Z_MAX = 45.0` — межі заводської смуги серверного Лоренца, якою DCI судить 21-байтний розбір (роль — [`03_04 §4.1`](03_04_mruby_Lorenz_Attractor))
- `DEVICE_DEFAULT_LORENZ_BAND` — заводська смуга `{ min: 2.0, max: 45.0 }`, ЄДИНА смуга категоричного DCI; нині лише серверна: пристрій смуги не тримає [FW.66]

**Ключові методи:**

| Метод | Опис |
|-------|------|
| `mark_seen!(voltage_mv, at:)` | Hot path: `GREATEST` атомарне оновлення `last_seen_at` + `latest_voltage_mv`. Обходить колбеки. `at:` — момент ПРИЙОМУ конверта (`received_at` розпакувальника, ARCH.41), без нього — «зараз» (bench/HIL); рядок у памʼяті — теж max [ARCH.59 · сестра ліку 2, 2026-12-18]. Вікно тиші (`SILENCE_THRESHOLD`, 24 год) латентності черги, на відміну від вікна живості шлюзу, не потребує: зсув штампа на довжину беклогу — хвилини проти доби. ⚠️ Межа цього «не потребує»: поріг — параметр рантайму (`SystemParameter :tree_silence_threshold_hours`), а сторож тиші сьогодні дренується лише після `uplink` (strict, один процес); при малому порозі після розщеплення процесів ([`06_08 §2.5`](06_08_Resilience_and_Failover_Policy)) беклог понад «поріг − каденс» читав би тихими всі дерева живого кластера — і `queen_offline` тоді слушно не стріляє, тож глушіння темного кластера не спрацює. 🔴 **[ARCH.109] Писати цей канал має право ЛИШЕ той, хто справді почув вузол** — для дерева це `TelemetryUnpackerService` (розпакований пакет), для шлюза `GatewayTelemetryWorker`/`UnpackTelemetryWorker`. ⛔ Людський артефакт (запис обслуговування, форма, ручна дія) `mark_seen!` НЕ кличе: до 2026-08-25 його безумовно штампував `EcosystemHealingWorker`, і одна людина двома кліками робила `hardware_pulse_confirmed?` [UI.7] істинним, ховала дерево від `Tree.silent` [SILENCE-1] і оживляла `fresh_signal?` [ARCH.99]. Підстава заборони — [`00_01 §1.1`](00_01_Vision_Mission_and_Roadmap): тиша є єдиним чесним сигналом вузла, тож канал, у який пише гейтований актор, перестає бути доказом. ⊕ [FW.2 · ARCH.35, 2026-12-24] CCM-кадр, якого вже обігнав новіший (бэклог кільця, притриманий запис), каналу теж не рухає: він каже, що вузол чули тоді, а не тепер |
| `current_stress` | Читає `latest_stress_index` **як є** (денормалізовано, без N+1): `nil` = не виміряно [ARCH.84]. ⛔ Не повертати `.to_f`/`\|\| 0` — це була ридер-підстановка, і без її зняття міграція нічого б не змінила |
| `supply_voltage_mv` | Читає `latest_voltage_mv` **як є**: сира напруга шини VDDA, діагностична (просідання = близькість брауноуту), `nil` = не виміряно [ARCH.84]. **НЕ похідна для шкали заряду.** ⛔ Не повертати `\|\| 0` — ціна тут вища, ніж у сусіда: **нуль мВ на цій шині читається браунаутом**, хоч живий MCU такого дати не може, — тож вузол, що ніколи не виходив в ефір, друкувався найгіршим МОЖЛИВИМ виміром — на `trees/index` і на головній («0mV»), тоді як `trees/show` для тієї самої величини вже казав «не виміряно». Рендер — `ApplicationComponent#measured_value` |
| `latest_telemetry_log` | Останній рядок телеметрії ОДНОГО дерева (`trees#show`; `telemetry#live` — для дерева, яке чули останнім). Хто останній, каже `TelemetryLog.latest_per_tree`; рядка з вершиною вікна повтору немає (після відкату бази вікна бувають новіші за рядки, [`06_06 §5.8`](06_06_Disaster_Recovery_and_Backup)) — останній за вставкою. `nil`, доки немає мітки `last_seen_at`: її стирає реєстрація біля дерева, тож рядки в журналі тоді — зі столу (⚖️ під автоматом вище). 🔴 **Межа несуча:** у циклі по флоту вироджується в N+1 (`ORDER BY created_at DESC LIMIT 1` на дерево, по ВСІХ партиціях) — саме так він жив у прогнозі врожаю [PERF.1]; питання «останній рядок на КОЖНЕ дерево набору» має власний дім `TelemetryLog.latest_per_tree` (один `DISTINCT ON` на батч, [`04_02 §2`](04_02_Business_Logic_and_Services)-суміжне). ⚠️ **Сирота тут була ПОЗІРНА, і це урок про метод пошуку:** `trees#show` не кликав метод, а писав його тіло рукою, тож греп за ІМЕНЕМ показував нуль споживачів і схиляв зняти живий примітив — дублікат ховався другим ВИВОДОМ, не другим викликом (скіл `backend` #48). Зведено на дім 2026-08-15 |
| `fresh_signal?(threshold = SILENCE_THRESHOLD)` | **[ARCH.99]** Рядковий бік сигналу тиші — ОДИН дім порога для скоупа й в'ю. ⊥ Свідомо НЕ дзеркало `scope :silent`: той відкидає `last_seen_at IS NULL` (sweeper не гонить Field Audit на вузол, що ще не виходив в ефір), глядачеві ж «жодного пакета» = така сама відсутність свіжого сигналу. 🔴 **[ARCH.84, 2026-08-14] Периметр домкнуто — сайтів було ТРИ, і третій прожив довше за фікс:** `trees/index` перейшов на цей предикат ще при [ARCH.99], а `trees/show` лишався на рукописних «15 хв від `@latest_log.created_at`». Обидві величини штампуються в одній транзакції, тож розходились не дані, а ПОРОГИ — і одне дерево було зеленим у списку й мертвим на власній сторінці ~23 год 45 хв із кожних 24. ⊕ Заразом зникла тихіша розбіжність: `@latest_log` це останній РЯДОК телеметрії, тобто `nil` після retention-зрізу — сторінка називала мертвим дерево з живим `last_seen_at`. **Грепати такий залишок треба за СПІЛЬНИМ ВХОДОМ (`last_seen_at`), а не за іменем предиката: обхід його не згадує за побудовою** (той самий урок, що `Gateway#online?` — скіл `backend` #10) |
| `heard_unregistered?` | Плату із заводу чути, а біля дерева її не зареєстровано: `dormant` із кремнієвим паспортом, без координат і зі свіжим сигналом (⚖️ під автоматом вище). Її називають плитка `trees/index` і шапка `trees/show` (там і UID, якого питає форма, — лише тому, хто вміє реєструвати), бо сторож тиші й добове зведення сплячої не беруть. ⛔ Сама вона не прокидається: так само її чути зі столу, і де вона висить, знає лише людина |
| `under_threat?` | `ews_alerts.unresolved.exists?` |
| `broadcast_map_update` | Turbo Stream → `geospatial_matrix_org_{cluster.organization_id}` — імʼя **org-скоуплене** (SEC.25); дерево без кластера не броадкастить узагалі (fail-closed; ⚠️ це вже НЕ «звичайний стан» — каскад став `restrict_with_error`, ⚖️ 2026-07-30, і гард лишається як defense-in-depth) |

**Callbacks:**
- `after_create :ensure_calibration` — автоматично створює DeviceCalibration
- `after_update_commit :broadcast_map_update, if: :map_relevant_change?` — **множина тригерів = множина колонок, які маркер справді малює** (`Dashboard::MapNode`: lat · lng · status · `latest_stress_index`), і рівність тут не косметика, бо розійтись вона вміє В ОБИДВА боки, обидва тихо [ARCH.84]: тригер, якого бракує, вбиває живе оновлення (стрес — колір маркера — не броадкастився ніколи), а зайвий перемальовує вузол на величину, якої вже не існує в розмітці (`latest_voltage_mv` лишався тригером ще після того, як [ARCH.99] зняв `data-charge`) — у механізмі, збудованому саме щоб броадкасти скоротити. 🔴 **Колбек — лише ОДНА з двох умов доставки:** усі писачі денормалізованого стресу йдуть `update_column`/`update_all`, які колбеків не пускають взагалі, тож броадкаст там **явний** ([`04_02 §3`](04_02_Business_Logic_and_Services), `InsightGeneratorService`). Правлячи будь-яку з половин, полагодь ОБИДВІ — кожна поодинці не міняє нічого видимого. ⊕ Критична тривога на маркері — не колонка дерева, тож тригера тут не має: її приносить сигнал `:alerts`, на який дашборд перечитує себе цілком ([`04_04 §7.2`](04_04_Phlex_UI_and_Tailwind)). Носії: `spec/models/tree_spec.rb` (тригери, з дзеркалом «напруга НЕ перемальовує») + `spec/services/insight_generator_service_spec.rb` (пін на кожного з трьох писачів)

**Scopes:** `active`, `geolocated`, `silent` (> 24 год мовчання), `fresh_signal` — SQL-двійник `#fresh_signal?` (та сама межа `>=` і той самий NULL; споживачі — деривація `0x9E` у `Downlink::PendingQueueService`, [FW.17], плейсхолдер живої стрічки `telemetry#live` і, лише серед активних, `Cluster.heard` (список і сторінка кластера, зведений звіт; нижче); міняються разом, згоду пінить `spec/models/tree_spec.rb`). ⛔ `critical_stress` **знято** [SLASH-1] як мертву гілку — нуль викликачів поза власною спекою (`joins` без `.distinct` лічив би РЯДКИ замість ДЕРЕВ [ARCH.46]). ⊕ Колонку `status_changed_at` і колбек-штамп, і тригер слешингу на `removed`/`deceased` — знято зрізом W2 (2026-12-03) · тіло — тег `pre-w2-cut-2026-12-03` (міграція `RemoveW2TreeStatusChangedAt`; смерть несе власний штамп `maintenance_records.attested_at`, а `removed` і `dormant` серверного штампу моменту не мають — ціна Р3 «П4 — W2», [`01_03 §4`](01_03_Node_Rulings): `removed`, що прийшов записом `decommissioning`, лишає непрямий слід — момент того запису; `dormant` із заводу датує `created_at` рядка, а приспати живе дерево застосунок не вміє — подію `suspend` не кличе ніхто, крім консолі).

> ⚡ **«НЕ ВИМІРЯНО» = СТАН, А НЕ ЗНАЧЕННЯ — друга колонка того ж класу [ARCH.84].**
> `latest_stress_index` більше не має ані `DEFAULT 0.0`, ані ридера-підстановки.
>
> 🔴 **Підстава та сама, що в `health_index`, і тут вона СИЛЬНІША: нуль — не просто
> досяжний вимір, а МОДАЛЬНИЙ.** `calculate_stress_index_heuristic` віддавав рівно
> `0.0` здоровому дереву (⊕ з 2026-10-10 — `nil` на кожній добі: без прямого сигналу вердикту
> немає, ⚖️ E.64 (Б) [`05_05 §7`](05_05_Slashing_and_Risk_Policy), тож колонка стоїть «не виміряно» цілком) (обидва доданки — sap і акустика — зняті,
> [`05_05 §7`](05_05_Slashing_and_Risk_Policy)), тож «бездоганне» й «не міряли» були **одним числом**, і жоден
> споживач їх не розрізняв. Ціна була видима: після зняття фабрикованої
> `charge`-ноги ([ARCH.99]) колір маркера на карті тримається на самому стресі —
> і невиміряне дерево малювалось **смарагдовим «гомеостазом»**.
>
> **Писач дає вердикт КОЖНОМУ дереву за добу — двома шляхами, бо діри дві:**
>
> | Хто мовчить | Механізм | Чому окремо |
> |---|---|---|
> | дерево в кластері, що має дані | `InsightGeneratorService#process_cluster_trees` — явний `nil` замість `next` | цикл уже обходить кожне дерево кластера; додається лише запис |
> | кластер, що замовк ЦІЛКОМ | `InsightGeneratorService.reset_stress_outside(cluster_ids)` — один set-based `UPDATE` | обидва шляхи писача (синхронний і шардований) беруть `cluster_baselines.keys`, тобто мовчазний кластер не відвідується ВЗАГАЛІ. Доба, за яку не прийшло жодного кадру нізвідки, — той самий випадок із порожнім переліком, тож `DailyAggregationWorker` ставить оркестратор і за неї |
>
> ⚠️ Другий механізм враховує `cluster_id IS NULL` **явно**: `belongs_to :cluster,
> optional: true`, а `NOT IN` такі рядки мовчки виключає (та сама сліпота, що
> [ARCH.98]). І межа `IS NOT NULL` тримає набір мінімальним — знаменник тут 10¹²
> ([`00_01 §1.1`](00_01_Vision_Mission_and_Roadmap)).
>
> ⊥ **Відмінність від `health_index`, і вона несуча:** там колонка пер-КЛАСТЕРНА й
> агрегується, тож їй знадобилась структура покриття (`Cluster.health_coverage`).
> Ця — пер-деревна, тож сама по собі підстави не потребує; її потребує КОЖЕН, хто
> зводить дерева в одне число — і байдуже, СУМОЮ чи СЕРЕДНІМ.
> 🔴 **Звуження «покриття потрібне лише там, де дерева СУМУЮТЬ» ХИБНЕ — воно
> аргументує геть механізм, здатний упіймати [ARCH.84]-дефект поверхом нижче** (виміряно 2026-08-17): кластерний
> `AiInsight.stress_index` УСЕРЕДНЮЄ дерева, і кластер із одним виміряним деревом
> із пʼяти віддавав той самий `stress_index`, той самий `health_index` і те саме
> `health_coverage(measured: 1, total: 1)`, що й виміряний повністю. Середнє
> залежить від покриття не менше за суму — і подає себе переконливіше, бо
> читається як властивість цілого. Споживачів покриття тому **два**: прогноз
> емісії ([`04_03 §5.9b`](04_03_REST_API_v1_Reference)) і кластерний денний
> агрегат (`AiInsight` §7 — `measured_trees`/`total_trees`). ⊕ [W1] Прогноз емісії знято зрізом W1
> разом із мінтом — споживач покриття лишився один, кластерний агрегат.
>
> ⛔ Бекфілу немає свідомо: єдиний доступний дискримінатор («дерево має AiInsight
> ⇒ колонку писали») спростовується сідами — вони створюють `daily_health_summary`
> кожному дереву й колонку не писали; тепер пишуть.

---

### `Cluster` — Геопросторовий Контейнер

**Призначення:** Лісовий сектор (гектар, квартал). Об'єднує Дерева та Шлюзи. Власний кластер дістає навіть одиноке дерево ([`00_04 §1.2`](00_04_Nature_as_a_Service_Contracts)); одиницею NaaS-контракту він був до зрізу договору (ARCH.123).

**Асоціації:**

| Зв'язок | Тип | Опис |
|---------|-----|------|
| `organization` | `belongs_to` | Власник |
| `trees` | `has_many, dependent: :restrict_with_error` | Солдати. ⚠️ Було `:nullify` — знято присудом ⚖️ 2026-07-30: `clusters.id` є **фабрично-заморожена координата** (HKDF-salt прошитих `KPUB`/`KEYB` + координата історичних MRV-груп), тож занулення стирало б реєстр salt і робило `unprovable` минулі якорі. Повний розбір і два ⛔-наслідки (tree-transfer неможливий · кластер не розщеплюється на чотири сутності) — §10 нижче |
| `gateways` | `has_many, dependent: :restrict_with_error` | Королеви. ⚠️ Було `:nullify` при `gateways.cluster_id NOT NULL` — тобто декларація, чий єдиний можливий вихід був `PG::NotNullViolation` (ARCH.76, виміряно рантаймом). Знято тим самим присудом, що й `trees` |
| `ews_alerts` | `has_many, dependent: :delete_all` | Тривоги сектора |
| `ai_insights` | `has_many, polymorphic, dependent: :delete_all` | Daily Health Summary |
| `actuators` | `has_many, through: :gateways` | Виконавчі пристрої |

**Ключові поля:**

| Поле | Тип | Опис |
|------|-----|------|
| `name` | string | Унікальна назва кластера |
| `region` | string | Географічний регіон |
| `geo_boundary` | geometry (PostGIS) | Полігон сектора для ST_Contains |
| `geojson_polygon` | jsonb | GeoJSON-полігон ділянки: з нього БД сама обчислює `geo_boundary` (generated column, тригера немає — примітка нижче). Невалідний GeoJSON відкидає запис; відсутній чи неповний (без `type` або `coordinates`) дає NULL |
| `health_index` | **double precision, nullable** | Денормалізований індекс `1.0 - stress_index` (0..1). ⚡ **`NULL` = «не виміряно» — окремий СТАН, не нуль і не порожнеча** [ARCH.84], див. нижче. ⚠️ Саме `double precision`, не `decimal` — і в цьому дереві різниця не косметична: `decimal` приходить у Ruby BigDecimal'ом, а `CLAUDE.md §6` окремо вимагає Float (IEEE 754) на Lorenz-шляху, бо він бітово дзеркалить mruby |
| `active_trees_count` | bigint | Counter cache (оновлюється Tree callbacks) |
| `climate_type` | string | ⚠️ **Не задротовано** [ARCH.102]: нуль посилань у `app/`/`lib/` — ні писача, ні читача, тож колонка порожня. Мала нести кліматичний тип зони (напр. "temperate_continental"), та клімату ніхто не питає: фрод і стрес міряються від власного лісу ([`04_02 §3`](04_02_Business_Logic_and_Services)) |
| `environmental_settings` | jsonb | `custom_fire_threshold` (та сама стеля, що у `fire_resistance_rating`), `seismic_sensitivity_threshold` (ключ `timezone` переїхав у колонку `time_zone` нижче [SEC.37]; ключ `lorenz_overrides_by_species` знято [FW.66] разом із видачею смуги FW.8, єдиним читачем; історичні значення нешкідливі) |
| `time_zone` | string, NOT NULL | ⚖️ [SEC.37, founder 2026-10-25] Зона ДІЛЯНКИ (IANA; валідація проти того самого системного tzdata, на якому стоїть `Time.zone`, рейлзові імена на кшталт «Kyiv» не приймаються) — у ній читається й друкується момент, внесений рукою (`MaintenanceRecord#site_time_zone`, рядок `performed_at` у §7). Ділянка на межі зон бере одну з них. Добового арбітражу не годує [ARCH.100]. Задає сід чи консоль — UI створення кластера немає |
| `ota_version_hiwater` | bigint | [SEC.20] Anti-rollback high-water: максимальний `BioContractFirmware#id`, ВЖЕ dispatch-нутий у кластер. Guard `firmware.id > hiwater` + бамп — `Ota::DeploymentDispatcherService` ([`03_06 §4`](03_06_Factory_Flashing_and_Key_Provisioning)); default 0 = кампаній не було |

**Ключові методи:**

| Метод | Опис |
|-------|------|
| `contains_point?(lat, lng)` | PostGIS: `ST_Contains` через GIST-індекс |
| `total_active_trees` | Читає `active_trees_count` (без COUNT(*)) |
| `health_index` | Читає денормалізовану колонку **як є**: `nil` = не виміряно [ARCH.84] |
| `Cluster.health_coverage(scope)` | **One-Home агрегату** → `HealthCoverage(average:, measured:, total:)` одним запитом; предикати `no_clusters?` ⊥ `unmeasured?` ⊥ `partial?` |
| `recalculate_health_index!` | `1.0 - stress_index` зі щоденного AiInsight за `AiInsight.reporting_date`; **без ВИМІРУ пише явний `nil`** — гард питає сам `stress_index`, а не наявність інсайту [ARCH.84]: колонка легально `NULL` (`allow_nil: true`), і `nil.to_f` дав би рівно `1.0`, тобто «бездоганний ліс» для стресу, якого не рахували. ⚠️ Виміряний `0.0` лишається законним входом (→ `1.0`), тож дискримінатор — `nil`, ніколи `.zero?`/`present?`. 🔴 **Друга вісь, і гард її не покриває ЗА ПОБУДОВОЮ [ARCH.84]:** він судить, чи вимір Є, і не питає, про СКІЛЬКИ дерев той вимір говорить — а вхід є середнім по тих, що заговорили. Тому підстава живе не тут, а на самому інсайті (`reasoning.measured_trees`/`total_trees`, `AiInsight` §7), і читач `health_index` зобовʼязаний везти її поруч (`Clusters::Show` → `measurement_coverage`) |
| `geo_center` | Мемоізований центр ПЛОЩІ ділянки (формула шнурівки по зовнішніх кільцях; частини MultiPolygon важать своєю площею), не середнє вершин: те їхало до кута, що замикає кільце, і до густо оцифрованого берега — на кілометри. Йде в лист про критичну тривогу, `EwsAlert#coordinates` і посилання на мапу. Контур без площі (лінія) дає середнє вершин, а форма, що не `Polygon` і не `MultiPolygon`, — `nil` |
| `active_threats?` | `ews_alerts.unresolved.critical.exists?` |
| `mapped?` | Чи є GeoJSON координати |

**Scopes:** `alphabetical`, `containing_point(lat, lng)`, `under_threat`, `heard` — кого чути зараз: свіжий сигнал бодай одного активного дерева (`Tree.active.fresh_signal`: плату чути й зі столу, а там вона про ліс не свідчить — ⚖️ 2026-12-25, §2) або Королева на звʼязку (`Gateway.online`). Саме він, а не `health_index` (порожній у кожного сектора, доки прямого сигналу стресу немає — E.64 (Б)), відрізняє «критичних загроз немає» від «сигналу немає» у списку, на сторінці кластера й у зведеному звіті: техніки, що не озивалась жодного разу, обидва сторожі тиші не бачать за побудовою (`last_seen_at NULL`), тож тривоги про неї не буде.

> ⚡ **«НЕ ВИМІРЯНО» = СТАН, А НЕ ЗНАЧЕННЯ [ARCH.84].** `health_index` більше не має ридера-підстановки, а писач кладе **явний `NULL`** щоразу, коли ВИМІРУ немає — і межа тут по виміру, не по його носієві: інсайт може існувати з `stress_index IS NULL` (колонка `allow_nil`), тож гард питає саме поле, інакше `nil.to_f` віддав би `1.0` — «бездоганний ліс» для стресу, якого не рахували.
>
> 🔴 **Підстава герметична й не потребує міркувань про напрямок fail-safe: `1.0` — ДОСЯЖНЕ ВИМІРЯНЕ значення** (`stress_index == 0` → `1.0 − 0`; пін «returns 1.0 when stress_index is 0» стоїть у `cluster_spec` роками). Доти воно ж підставлялось на порожнечу — тобто «бездоганний ліс» і «ми його не міряли» були **одним числом**, і жоден споживач їх не розрізняв. Прецедент форми — [`ARCH.81`](00_07_Action_Plan_Tracker): скалярне поле не вміє сказати «не знаю», тож стан робиться першокласним.
>
> **Стани агрегату** (`Cluster.health_coverage`, один SQL-запит — `COUNT(колонка)` рахує не-NULL, `COUNT(*)` усі):
>
> | Стан | `average` | Значення |
> |---|---|---|
> | `no_clusters?` | `nil` | Міряти **нема чого** — структурний стан |
> | `unmeasured?` | `nil` | Кластери Є, жоден не виміряно — операційний стан, **не те саме, що попередній** |
> | `partial?` | число | Виміряно частину. Число правдиве про **підмножину** — тому `measured`/`total` їдуть разом із ним, і в'ю **зобовʼязана** їх показати |
> | (повне покриття) | число | Твердження про весь набір |
>
> ⚠️ **Партіальний стан створює сама відмова від підстановки:** доти NULL-ів у стійкому стані не бувало (писач їх забивав), тож `AVG`, що мовчки пропускає NULL, нікому не брехав. Відвантажити середнє **без** покриття означало б завести свіжу брехню замість старої — мовчазний відкид невиміряних і є той «відбір», який місія ([`00_01 §1.1`](00_01_Vision_Mission_and_Roadmap)) забороняє словом «**невідбирано**».
>
> ⛔ **Округлення в домі обчислення НЕ живе** — воно подача, і в кожного споживача своя (дашборд — цілий відсоток, звіт — з десятою; дім обох — `measured_percent`, а сире число йде лише в JSON). Спіймано прикладом: `round(2)` у домі перетворив «87.3%» на «87.0%».
>
> ⚠️ Колонка не знає, ЯКУ добу описує: `ClusterHealthCheckWorker` приймає довільну дату, тож значення = «результат останнього прогону з тією датою, яку той узяв».

> ✅ **PostGIS: `geo_boundary` — GENERATED ALWAYS ... STORED [E.36, закрито 2026-08-14].**
> Синхронізація `geojson_polygon` → `geo_boundary` більше не тригерна: колонка обчислюється рушієм БД, тригер і функція `sync_cluster_geo_boundary()` знято.
>
> 🔴 **Це була НЕ оптимізація, і саме тому потребувало присуду власника: змінилась СЕМАНТИКА ПОМИЛКИ.** Тригер мав `EXCEPTION WHEN OTHERS` і на битому GeoJSON тихо писав `NULL` — запис проходив. Вираз generated column винятків ловити не може, тож тепер це **hard-fail при записі**. Підстава присуду: кордон кластера, тихо записаний як NULL, є втратою геометрії там, де координата входить у ДОКАЗ (MRV-лінійка, Field Audit) — гучна відмова чесніша за NULL, якого ніхто не помітить.
>
> ⚠️ **`CASE` без `ELSE` лишає легальним «кордон не заданий»:** відсутній або неповний GeoJSON (`type`/`coordinates` = NULL) і далі дає NULL. Змінилась доля саме **невалідного** — доти EXCEPTION-хендлер зводив його до того самого NULL.
>
> ⚠️ **«КОЛИ» важило більше за «чи»:** на порожній таблиці це `DROP+ADD` без переписування рядків; після польового деплою та сама операція означала б `ACCESS EXCLUSIVE` rewrite tenant-root + GIST-rebuild + ризик backfill'у на битих рядках.
>
> 🔬 **Виміряно ПЕРЕД міграцією, а не припущено:** вираз generated column мусить бути IMMUTABLE, і обидві функції такими є (`pg_proc.provolatile = i`) — інакше PostgreSQL відхилив би колонку за побудовою. Перевірено рантаймом ПІСЛЯ: битий GeoJSON → `PG::InternalError`, валідний → обчислено.
>
> ⚠️ **У Ruby ця колонка — РЯДОК, не геометрія, і це властивість платформи, а не цієї колонки.** Адаптер тут `postgresql`, не `postgis` (гема немає навмисно — [`Gemfile`](../Gemfile)), тож жоден просторовий тип у реєстрі не зареєстрований: AR логує `unknown OID … will be treated as String` і віддає WKB-hex. Той самий клас уже жив у дереві задовго до E.36 на іншій `geography(Point,4326)`-колонці — тобто він **не новий**, і попередження в логах сюїти не є симптомом цієї міграції. Наслідок практичний: просторову роботу робить БД (GiST-індекс, `ST_*` у SQL), а читати колонку в Ruby як об'єкт **не можна** — той, кому це знадобиться, заводить `activerecord-postgis-adapter` окремим присудом, бо він змінює адаптер усій програмі.
>
> ⊕ Побічно зникла функція, яку `pg_dump` не вміє зберігати з `OR REPLACE` — клас «неідемпотентна функція у `structure.sql`» закрився сам собою.
>
> ⚠️ **`unknown OID …: failed to recognize type of 'geo_boundary'. It will be treated as String` у консолі — ШУМ, не дефект, і це перевірено, щоб наступний читач за ним не гнався.** PostGIS-тип не зареєстрований в адаптері, тож AR не десеріалізує значення — але **жоден рядок Ruby його й не читає**: усі звертання йдуть через SQL (`ST_Contains(…)` у скоупі `containing_point`, `where.not(geo_boundary: nil)` у предикаті `geo_boundary_present?`). Десеріалізації немає кому знадобитись. Попередження стане значущим рівно тоді, коли зʼявиться перший Ruby-читач самого значення.

---

## ⚙️ 3. Апаратний Рівень

### `Gateway` — Королева (LoRa Шлюз, star-only)

**Включає:** `AASM`, `Firmwareable`, `GeoLocatable`, `NormalizeIdentifier`

**Асоціації:**

| Зв'язок | Тип | Опис |
|---------|-----|------|
| `cluster` | `belongs_to` (required, NOT NULL) | Сектор відповідальності |
| `hardware_key` | `has_one` via `uid/device_uid` | AES-256 ключ розшифровки батчів |
| `trees` | `has_many, through: :cluster` | Підлеглі Солдати |
| `telemetry_logs` | `has_many` via `queen_uid/uid` | Пакети, прийняті цією Королевою |
| `gateway_telemetry_logs` | `has_many, dependent: :delete_all` | Власна діагностика |
| `latest_gateway_telemetry_log` | `has_one` (ordered) | Останній стан Королеви |
| `maintenance_records` | `has_many, polymorphic, restrict_with_error` | Журнал (незмінний) |
| `qatt_envelopes` | `has_many, restrict_with_error` | **[FW.66 (Б) · S8b]** Підписані конверти атестованих батчів — доказ листа Меркла v2; шлюз із ними не видаляється (FK у схемі) |
| `actuators` | `has_many, dependent: :destroy` | Виконавчі пристрої |

**Ключові поля:**

| Поле | Тип | Опис |
|------|-----|------|
| `uid` | string | `SNET-Q-[8 HEX]` |
| `state` | enum | `idle/active/updating/maintenance/faulty` |
| `firmware_update_status` | enum | OTA lifecycle (via Firmwareable) |
| `config_sleep_interval_s` | integer | Інтервал сну (≥ 60 сек). 🔴 **[ARCH.115] Це НАШЕ ПЕРЕКОНАННЯ про пристрій, а не його поведінка: прошивка колонку НЕ ЧИТАЄ** (`grep sleep_interval firmware/` = нуль), і downlink'а, який доніс би її Королеві, не існує — реальний каденс зашитий компайл-тайм таймером `FLUSH_INTERVAL_MS` + jitter. Тобто шлюз на 3600 і шлюз на 300 флашать ОДНАКОВО. ⛔ **Не будувати на ній вікон живості:** `Gateway#online?`/`.online`/`.offline` до 2026-08-29 рахували вікно саме звідси, і сідовий шлюз (1800) числився `offline` ~25 хв щогодини — хибний critical `queen_offline`, виключення з `ota_deployable`, і `EmergencyResponseService.deliverable?` хибний на пожежному протоколі. Дім вікна тепер — `Gateway::LIVENESS_WINDOW_S` (виміряний каденс + тривалість флашу, × 1.2 — методи й врізка нижче), а вікно «зараз» — `Gateway.liveness_window_now_s` (+ латентність `uplink`, ⚖️ 2026-12-18), спільне зі скоупами. ⊕ Колонка лишається як **намір конфігурації** (її показує UI, її валідує модель) і як вхід `next_wakeup_expected_at`; ВИМІРОМ вона стане тоді, коли зʼявиться downlink-тракт доставки конфігу |
| `ip_address` | string | Спостережений source-IP **останнього доведеного uplink** (`mark_seen!`; nil до першого виходу в ефір). Це CGNAT/Starlink-egress — НЕ inbound-reachable адреса ([`00_07` FW.60](00_07_Action_Plan_Tracker)) |
| `last_seen_at` | datetime | Останній uplink, про який доведено, що він від ЦІЄЇ Королеви (рядок `mark_seen!` нижче). `nil` — у цьому кластері вона ще не озивалась: щойно поставлена або переведена. Переїзд у інший кластер мітку забуває, бо нею судять, чи чують КЛАСТЕР |
| `last_attested_at` | datetime | **[L1 QATT]** Останній батч з валідним Ed25519-підписом Королеви — моментом ПРИЙОМУ й лише вперед, як `last_seen_at` (wire-дім [`03_05 §2.2`](03_05_Hardware_Symmetric_Crypto_and_Security)); `nil` = шлюз на L0. Батч зі старим підписаним часом його не рухає (рядок `mark_seen!` нижче) |
| `last_poll_at` | datetime | **[ARCH.75 · ARCH.109, 2026-12-24]** Останній poll Королеви з чинним HMAC (пише `CoapGate`, MAC — `Downlink::PullMac`, SEC.38). Каже одне: чергу наказів є кому забрати (`polling?` нижче). ⛔ Живості НЕ доводить і в `last_seen_at` не йде: MAC poll-а свіжості не несе, тож його повтор гасив би сторож тиші над мертвою Королевою. `nil` — ще не поллила, або мітку зняв її ж SOS через Helium. Прострочена чи порожня за Королеви, яку чути, — `sn-alert-gateway-not-polling` ([`06_08 §1.3`](06_08_Resilience_and_Failover_Policy)) [INF.17] |
| `latest_voltage_mv` | integer | Денормалізована напруга. ⚠️ У проді завжди NULL: ADC-тракту в Королеви немає, і пульс QATT-v2 напруги не несе (рядок `battery_critical?` нижче) |
| `firmware_version` | string | Версія останнього контракту СОЛДАТІВ, доставленого цій Королеві (пише лише `Downlink::PendingQueueService`: ставить на звіті `fw=`, знімає на першому пульсі після ребуту — той стер контракт із RAM, і Королева збирає його наново); прошивки самої Королеви OTA не міняє. `NULL` = доставки не спостерігали або її загублено ребутом, екрани друкують «не виміряно» |
| `altitude` | numeric | ⚠️ **Не задротовано** [ARCH.103]: нуль посилань у `app/`/`lib/`, `GeoLocatable` знає лише lat/lng. Намір колись стояв у [`00_02 §1`](00_02_Academic_Integration_and_IP) (висоти Queen-шлюзів за оглядовими точками), але його знято й обернено — висоту судить link budget, не історія місця; жоден інженерний розділ його й не розвивав — link-budget [`02_01 §5.3`](02_01_Hardware_Architecture_and_BOM) моделює відстань і матеріали, не висоту |
| `helium_dev_eui` | string | **[ARCH.54]** Helium SOS fallback dev EUI (`HeliumSosWorker` → `EwsAlert(queen_uplink_lost)`) |
| `ota_started_at` | datetime | **[ARCH.59]** якір віку КАМПАНІЇ для stuck-OTA watchdog'а (`GatewayStalenessSweepWorker`). ⚠️ Ставить його **диспетчер** при таргетингу (кампанії, поверненій після ребуту Королеви, — саме повернення), а hint **не перезаписує**: інакше шлюз, що поллить рідко, обнуляв би власний годинник і не старів ніколи, а вікно між таргетингом і першим анонсом лишалось би без якоря взагалі — саме там живуть keyless-таргет, Королева, що не поллить, і dangling `pending_firmware_id`. |
| `pending_firmware_id` | bigint | **[FW.60]** таргет OTA-кампанії per-gateway (пише dispatcher атомарно з hiwater-burn, canary-когорта; Королеві, що ребутнулась після доставки, повертає її перший пульс) — окрема колонка, бо canary-когорта несумісна з деривацією таргету з кластерного hiwater; Королева дізнається через hint у власному poll'і, глушиться спостереженим `?fw=` — [`04_02`](04_02_Business_Logic_and_Services) `Downlink::PendingQueueService`. Переїзд Королеви в інший кластер кампанію знімає — разом з якорем `ota_started_at` і станом `updating`, а накази актуаторам, видані чи ні, доки їх не підтвердила луна (`issued` · `sent`), закриває як `failed`, крім «Стоп»: усе це видавали попередньому (`Gateway#leave_old_cluster_orders_behind`) |

> **Примітка:** `firmware_hash` НЕ є полем Gateway і колонкою не стане — присуд власника
> 2026-08-14 ([`00_07`](00_07_Action_Plan_Tracker) UI.10): рядок знято з UI, а не задротовано.
> Підстава — не відсутність кандидата, а те, що єдиний кандидат (`pending_firmware_id` →
> `bio_contract_firmwares.binary_sha256`) називає хеш **очікуваної** прошивки, тоді як сусідній
> `firmware_version` називає останній **доставлений** контракт: дві різні прошивки в сусідніх рядках під спільним
> підписом. Хеш як доказ цілісності належить attestation-осі (QATT), не конфіг-панелі. Хеші
> OTA-артефактів живуть у `BioContractFirmware` / `TinyMlModel` (`binary_sha256`), окремої
> моделі `Firmware` немає.

**AASM State Machine (column: `state`):**

```
idle ──wake──► active ──sleep──► idle
idle/active ──begin_update──► updating ──finish_update──► idle
idle/active/faulty ──enter_maintenance──► maintenance ──exit_maintenance──► idle
any ──report_fault──► faulty
faulty ──recover──► idle              # [ARCH.54 Шар 0] sweeper повертає шлюз у стрій
```

**Ключові методи:**

| Метод | Опис |
|-------|------|
| `mark_seen!(new_ip:, voltage_mv:, at:)` | `GREATEST` атомарне оновлення, обходить колбеки; `at:` — момент ПРИЙОМУ пакета інтейком (job-аргумент), без нього — «зараз» (bench/HIL); рядок у памʼяті — теж max старого й нового [ARCH.59 лік 2]. 🔴 **[ARCH.109, 2026-12-24] Приймальний тракт кличе його лише за ДОКАЗОМ, що почули саме цю Королеву:** чинний підпис QATT, а для непідписаного батча — перший закомічений рядок (штамп у транзакції рядка, бо аварійний протокол питає `online?` сповіщенням того самого кадру). Сміття, підроблений підпис і повтор підписаного батча не рухають ні живості, ні IP — доти штамп стояв до перевірки, і три байти від будь-кого гасили `queen_offline` і сходились за залізне підтвердження обслуговування. Старий підписаний час (`ts` не нуль і давніший за `UnpackTelemetryWorker::QATT_PROOF_MAX_AGE`, тобто строк nonce мінус доба) живості теж не доводить: heartbeat не зберігається, і перехоплений, повторений після строку, він «оживляв» би мертву Королеву; разом зі штампом не йдуть ні `last_attested_at`, ні пульс (той штампує живість сам), а рядки батча лишаються атестованими. **Ціна:** (1) Королева, чий підпис не сходиться з реєстром або чий ключ не зареєстровано, за вікно живості стає `faulty`, хоч і виходить в ефір, — її чергу й сирену тримає `last_poll_at` (`refuses_commands?` нижче), а OTA-кампанія її не бере; (2) батч без підпису, з якого не лягло жодного рядка, живості не доводить. **Стелі:** (1) повтор ECB-батча кладе рядки знову, тож і живість рухає — і непідписаного, і підписаного, з якого зрізали заголовок і підпис: анти-повтору в L0 немає; на CCM вікно повтору відкидає лише ту копію, що прийшла ДРУГОЮ, — зрізана, яка обігнала конверт, кладе рядки першою, і вони назавжди без атестації ([`03_05 §2.2`](03_05_Hardware_Symmetric_Crypto_and_Security)); (2) heartbeat із `ts = 0` (перший флаш після ребуту чи після доби без звʼязку, до нашої першої відповіді — [`03_02 §5а.1`](03_02_Queen_Gateway_Firmware)) після строку nonce пройде; (3) heartbeat, який перехопили й НЕ пропустили до нас, nonce не витратив, тож, відданий пізніше в межах `QATT_PROOF_MAX_AGE`, оживить ([`03_05 §2.2`](03_05_Hardware_Symmetric_Crypto_and_Security)) |
| `heard!(new_ip:, at:)` | **[ARCH.75]** Форма штампа для приймального тракту: `mark_seen!`, а оголошену мовчазною (`faulty`) Королеву, що тепер `online?`, — ще й повернути в стрій (`recover!` + закриття її comms-тривог) у мить доказу, до сповіщень кадру, а не найближчим свіпом. Доти перша пожежа після одного пропущеного флашу лишалась без сирени й клапана: протокол відмовляв за `faulty`, хоч Королеву вже чули. Правило `refuses_commands?` не міняється — коротшає сам стан; `maintenance` лишає, а тривогу «мовчить» закриває й на ньому — і дописує повернення (`returned_at`) на закриту людиною: мовчанку кінчає ефір, не стан (скоуп `declared_silent`). Збій повернення батча не коштує — підстраховує свіп. ⊕ До штампа дописує кінець мовчанкам, тривоги про які людина закрила в уже глухому кластері (`cluster_heard_at`) — чия б Королева не озвалась: замінену чує наступниця |
| `online?` | `last_seen_at >= Gateway.liveness_window_now_s.seconds.ago` — `LIVENESS_WINDOW_S` + поточна латентність черги `uplink` (⚖️ 2026-12-18, врізка нижче); вікно = `Gateway.liveness_window_for(WORST_CASE_POLL_INTERVAL_S)` = (таймер флашу прошивки + `FLUSH_SESSION_BUDGET_S`) × 1.2, обидва члени — у `Downlink::PendingQueueService`; SQL-двійник — скоупи нижче (⚖️ врізка під таблицею) |
| `polling?` · `reachable?` | **[ARCH.75 · ARCH.109, 2026-12-24]** `polling?` — `last_poll_at` у межах `LIVENESS_WINDOW_S`; латентності `uplink` тут немає, бо мітку ставить сам демон; SQL-двійник — скоуп `polling`. `reachable?` = `online?` або `polling?`: питання «чи є кому забрати наказ», а не «чи жива». Читачі — `Actuator#ready_for_deployment?` і придатність в `EmergencyResponseService`; прибиральник не гасить черги Королеви, що поллить; ґейдж `gateways_not_polling` лічить тих, кого чути, а poll-ів немає [INF.17]. **Ціна:** poll іде слідом за флашем, тож чергу справді мертвої Королеви може зняти не той прохід свіпу, що оголосив її `faulty`, а наступний. **Стеля (виміряна):** один перехоплений poll, повторюваний підряд, мітку рухає щонайбільше раз (далі, до рестарту демона, відповідає кеш `CoapGate`), а двома навперемін її можна тримати свіжою скільки завгодно: накази мертвої Королеви тоді чекають, а сирену пишуть у порожнечу, доки повтори тривають. `queen_offline` при цьому горить, бо живості мітка не рухає |
| `next_wakeup_expected_at` | `last_seen_at + sleep_interval` |
| `battery_critical?` | `latest_voltage_mv < 3300`. ⚠️ **[ARCH.99]** Гілка сьогодні НЕ виконується: писача колонки не існує (пульс QATT-v2 напруги не несе — у Королеви нема ADC), тож `.present?` завжди хибний. Fail-closed у безпечний бік, свідомо — предикат чекає залізного тракту. ⊥ НЕ те саме, що зняте в `Tree`: там величину міряли, і вона не могла відповісти на питання; тут її ще не міряють |
| `system_fault?` | Нерозвʼязані **cluster-level** алерти РОДИНИ `EwsAlert::GATEWAY_FAULT_TYPES` або `battery_critical?` — доки другий операнд мертвий, зводиться до першого. ⚠️ Саме РОДИНА, не один тип `system_fault` — кошик розколото [SLASH-1]: вісь «чи їхати патрульному» ⊥ вісь «хто породив подію», і родина є домом першої. **[FW.59]** до неї входить `firmware_fault` (ребут Королеви через пса/HardFault), а читач звужено до `tree_id: nil` — інакше Солдатські per-tree `vm_error` оголошували б Королеву несправною. Живий сигнал стану доти — тиша (`Gateway.offline` + `GatewayStalenessSweepWorker`, [`06_08 §1.3`](06_08_Resilience_and_Failover_Policy)) |
| `refuses_commands?` | **[ARCH.75, ⚖️ founder 2026-10-24]** Стан у `COMMAND_REFUSING_STATES` (`maintenance` · `faulty`) — межа ОДИНОЧНИХ наказів, один дім на чотири читачі: операторський `execute` (409 до запису; override минає свідомо — він гасить чергу), `Actuator#ready_for_deployment?`, `EmergencyResponseService#deliverable?` (поактуаторна відмова з власним ключем) і `ota_deployable` (+ `updating`). `updating` одиночному наказу не заважає, а новіша кампанія таку Королеву поки оминає (⚖️ [`04_03 §5.7`](04_03_REST_API_v1_Reference)). ⊕ **[ARCH.75 · ARCH.109, 2026-12-24; машинне, не частина присуду] Виняток один — `faulty`, що далі поллить (`polling?`):** присуд — про втрачений звʼязок, а Королева без чинного підпису QATT стає `faulty`, звʼязку не втративши; доти її pending-накази гасив прибиральник, а пожежний протокол не замовляв сирени, хоч вона щогодини приходила по них із чинним HMAC. `maintenance` poll не скасовує, а SOS через Helium мітку знімає, тож `faulty`, яку Королева оголосила сама, лишається відмовою. `ota_deployable` бере стани без цього винятку |

**Scopes:** `online`, `offline`, `polling`, `declared_silent` (`faulty`, або comms-тривога про цей шлюз — відкрита чи закрита людиною, на яку повернення ще не дописано), `ready_for_commands` (idle + online).

> ⚖️ **База вікна живості — інтервал між ШТАМПАМИ, а не лише таймер; делеговано 2026-09-28 ([`00_07`](00_07_Action_Plan_Tracker) FW.64).** Королева ставить `last_flush_time` ПІСЛЯ флашу, а `last_seen_at` ставить обробка флашу [⊕ 2026-12-17, ARCH.59 лік 2: тепер — момент ПРИЙОМУ флашу інтейком, не обробки; інтервал між штампами той самий, але без латентності черги — її додає до вікна `Gateway.liveness_window_now_s` (⚖️ founder 2026-12-18, врізка нижче)], тож між двома штампами лежить таймер + тривалість флашу; вікно = (таймер + `FLUSH_SESSION_BUDGET_S`) × 1.2, люфт 20 % [ARCH.115] той самий. **Підстава:** тривалість флашу — адитивний член, і в годинному вікні вона ховалась у люфті (190 с < 20 % від 3660), а на ратифікованому FW.64 10-хв каденсі 660 × 1.2 = 792 < 660 + 190 = 850 — здорова Королева в поганому покритті числилась би `offline` з тими самими наслідками, що лікував ARCH.115 (хибний critical `queen_offline`, виключення з `ota_deployable`, `EmergencyResponseService.deliverable?` хибний). Врізка присуду FW.64 ([`03_02 §4а`](03_02_Queen_Gateway_Firmware)) обіцяла, що вікно «рухається само» — рухається, але люфту на цей член не вистачає; пін `gateway_spec` судить обидва режими. **Ціна:** годинне вікно ширшає 4392 → 4620 с, тобто справді мертву Королеву видно ≈ 4 хв пізніше. **Найслабша ланка:** 190 с — сума бюджетів таймаутів прошивки, не вимір (стенд [bench:queen-cadence]), і `GatewayStalenessSweepWorker` гістерезису не має — одне спостереження за межею вже дає `report_fault!`.

> ⚖️ **Вікно «зараз» — з латентністю черги `uplink`; founder 2026-12-18 «Прийом + латентність (Recommended)» ([`00_07`](00_07_Action_Plan_Tracker) ARCH.59, лік 2).** Питання — штамп живості моментом ПРИЙОМУ (лік 2) збудовано, але адверсар показав: під беклогом черги `uplink` понад ~13 хв (на 10-хв каденсі FW.64 — ~3 хв) жива Королева читається `offline` для наказів оператора (fail-closed «недоступний») і протоколу реагування, а після розщеплення процесів ([`06_08 §2.5`](06_08_Resilience_and_Failover_Policy)) — ще й хибний `queen_offline` і незворотне зняття її наказів. Опція дослівно: «Штамп — часом прийому, а online? і скоупи додають до вікна поточну латентність черги uplink (Sidekiq OSS, кеш на секунди; Redis упав → +0). Під беклогом жива Королева online, після дренажу мертву видно одразу. Ціна: живість читає Redis, ~30 рядків + піни. Найслабша ланка: під беклогом мертву видно лише після дренажу.» Відкинуто: «відкотити лік 2» (маскування мертвої Королеви на одне вікно після дренажу) і «як збудовано» (накази fail-closed під беклогом, а після розщеплення процесів — хибні `queen_offline`). **Застосовано того ж дня:** `Gateway.liveness_window_now_s` = `LIVENESS_WINDOW_S` + `uplink_latency_s` (кеш у процесі на `UPLINK_LATENCY_TTL_S`, Redis недоступний → 0 і попередження) — один дім для `online?` і скоупів `online`/`offline`; пін — `spec/models/gateway_spec.rb` («liveness window extended by the uplink queue latency»). ⊕ **Найслабша ланка, доміряна адверсаром застосування того ж дня:** латентність рахує лише джоби, що ЧЕКАЮТЬ у черзі, тож у кінці довгого беклогу останні вже виконувані джоби (до concurrency процесу), що самі чекали довше за вікно, читають щойно проштамповану Королеву `offline` — протокол реагування всередині такої джоби пропустить її актуатори; а читання при недоступному Redis блокує одного викликача на таймаут раз на `UPLINK_LATENCY_TTL_S`.

---

### `HardwareKey` — Криптографічний Ключ

**Включає:** `NormalizeIdentifier`

**Призначення:** Per-device криптографічний матеріал. Після **ARCH.42 Variant B (2026-05-23)** ключі розділені по каналах:
- **Tree (Soldier) HardwareKey:** AES-128 ключ (16 байт = 32 HEX) для LoRa Soldier↔Queen каналу.
- **Gateway (Queen) HardwareKey:** AES-256 ключ (32 байти = 64 HEX) для CoAP Queen↔Rails магістралі.

Обидва секрети шифруються AR Encryption (non-deterministic) і деривуються незалежно firmware ↔ backend через HKDF з `PROVISIONING_MASTER_KEY` з різними info-strings (domain separation). Плюс **Lorenz `K_seed` [SEC.11]** (32 байти) — окрема per-device деривація для атрактора. Жоден з секретів не передається через мережу.

**Асоціації:**
- `belongs_to :tree` via `device_uid/did` (optional)
- `belongs_to :gateway` via `device_uid/uid` (optional)
- `delegate :organization, :cluster, to: :owner`

**Ключові поля:**

| Поле | Тип | Опис |
|------|-----|------|
| `device_uid` | string | Унікальний ідентифікатор пристрою |
| `aes_key_hex` | string (encrypted) | **Conditional length за `owner` type** (post-ARCH.42): **32 HEX символи** (AES-128, 16 байт) для Tree (LoRa, HKDF info `"silken-aes-128-lora-key"`); **64 HEX символи** (AES-256, 32 байти) для Gateway (CoAP, HKDF info `"silken-aes-256-device-key"`). AR Encryption non-deterministic. Cross-ref [`03_06 §2`](03_06_Factory_Flashing_and_Key_Provisioning). Validation: `length: { in: [32, 64] }` + custom validator на узгодженість з owner type |
| `previous_aes_key_hex` | string (encrypted) | Попередній AES ключ (Grace Period при ротації); same conditional length |
| `key_version` | integer (0..65535, default 0) | **[FW.17]** версія Hash-Ratchet дерева: `rotate!` піднімає, provision і re-provision ставлять 0 ([`03_05 §3.8`](03_05_Hardware_Symmetric_Crypto_and_Security)) |
| `epoch` | integer (≥ 0, default 0) | **[FW.17]** епоха кореня ключа дерева: піднімає лише re-provision (`FactoryFlashing::Session`), корінь — HKDF з info `…:e<N>`; e = 0 бітово ключ до епох ([`03_05 §3.8`](03_05_Hardware_Symmetric_Crypto_and_Security)). Платі стенда, чий одноразовий ключ випадковий, піднімає міст (`lib/frame_bridge.rb`). Входить у ключ анти-повтору CCM (`#previous_key_epoch` — епоха ключа під grace) |
| `downlink_frame_counter` | bigint (0..0xFFFFFFFF, default 0; bigint, бо `integer` Postgres знаковий, а стеля — u32) | **[FW.17]** DLFC адресних команд Rails → Солдат ([`03_05 §2.5`](03_05_Hardware_Symmetric_Crypto_and_Security)): останній ВИДАНИЙ; видається команді один раз (`rotate!` — кадру `0x9E`, єдиної адресної команди; під живим grace іншої видачі не буває) і живе з нею — перевидача шле той самий кадр. У нонсі CCM цілком, в ефірі молодші 16 біт; firmware-дзеркало — останній ПРИЙНЯТИЙ, Flash-KV `0x12`. Re-provision обнуляє разом з новою епохою |
| `lorenz_seed_hex` | string (encrypted) | **[SEC.11]** 64 HEX символи `K_seed` для атрактора Лоренца. AR Encryption non-deterministic. HKDF info-string: `"silken-lorenz-seed\|<DID>"`, salt: `"silken-lorenz-v1"`. Validated `presence: true` (hard cutover — кожен пристрій ОБОВ'ЯЗКОВО має K_seed). Cross-ref [`03_06 §3`](03_06_Factory_Flashing_and_Key_Provisioning) |
| `ed25519_public_key_hex` | string | Публічний ключ Gateway: (а) M2M auth (`POST /api/v1/auth/m2m_token`); (б) **[L1 QATT]** верифікація Ed25519-підпису CoAP-батчів — wire-дім [`03_05 §2.2`](03_05_Hardware_Symmetric_Crypto_and_Security). Тільки для Gateway, не Tree. Приватна сім'я (`EDSK`) — лише у Protected Flash пристрою; бекенд її НЕ знає (НЕ HKDF-від-master — інакше L1 не захищав би від backend-compromise) |
| `rotated_at` | datetime | Час останньої ротації |

**Ключові методи:**

| Метод | Опис |
|-------|------|
| `binary_key` | `[aes_key_hex].pack("H*")` — **без** мемоізації, свідомо: ivar віддавав би stale байти після `update!` (hot path — `cached_binary_key`); **16 байт AES-128 для Tree, 32 байти AES-256 для Gateway** після ARCH.42 |
| `binary_lorenz_seed` | **[SEC.11]** `[lorenz_seed_hex].pack("H*")` — без мемоізації, та сама підстава (32 байти `K_seed`); входить у `SilkenNet::SeedDerivation.initial_state(seed_bin, epoch_day)` |
| `cached_binary_key` | In-process LRU (SinLruRedux::ThreadSafeCache, max 10 000 entries). Ключ: `versioned_cache_key` — включає `updated_at` для самоінвалідації. Ключі не залишають Ruby-процес (немає Redis-serialize) |
| `versioned_cache_key` | `"#{device_uid}:v:#{updated_at.to_f}"` — при будь-якому `update!` `updated_at` змінюється → новий ключ → стара запис ніколи не збігається (Cache Key Versioning). Усуває race condition між `COMMIT` і `after_commit` |
| `binary_previous_key` | Попередній AES ключ у байтах (Grace Period) |
| `coap_binary_key` | KEYC, який Королева тримає ЗАРАЗ: `binary_previous_key \|\| cached_binary_key` — один дім для uplink-декрипту й усіх CoAP-downlink'ів. Новий ключ доїжджає лише re-provision'ом (SEC.3), тож відкритий grace = «ще на попередньому»; uplink його не закриває (CBC без MAC розшифровується будь-яким ключем) |
| `clear_grace_period!` | Очищення `previous_aes_key_hex` після підтвердження синхронізації — лише того grace, який бачив цей екземпляр: `UPDATE` з умовою на епоху й версію, бо джоба тримає рядок від старту батча, а після наступної ротації `previous` — уже ключ, яким вузол говорить. Підтвердників рівно два, за типом власника: Tree — перший кадр, чий CCM-MIC пройшов новим ключем (FW.17); Gateway — `FactoryFlashing::Session`, що живо залила поточний KEYC |
| `owner` | `tree || gateway` |
| `register_attestation_key!(public_key_hex, user_id:)` | ⚖️ **[FW.66 (Б) · S8b — делеговано й ратифіковано 2026-10-11]** Один дім реєстрації й ротації Ed25519-ключа атестації Королеви: в одній транзакції пише ключ (нижній hex) і запис `AuditLog` `attestation_key_registered` у ланцюг організації шлюзу — `metadata` несе ЛИШЕ `gateway_uid` · `public_key_hex` · `previous_public_key_hex` (generic `Auditable` тут свідомо ні — його колбеки логували б секретні атрибути). Запис несе lineage-бандл поруч із конвертом (дата реєстрації ≤ найранішого листа на конверт — перевіряє верифікатор). Незмінною дата стає під першим якорем після запису: `leaf0` запечатує голови ланцюгів УСІХ організацій, а бандл несе шлях від голови цієї (`audit_chain_seals`, ARCH.122 ⚖️ 2026-10-24; доти — лише організації, що писала останньою). Викликачі: провіженінг (актор — користувач) і заводська прошивка (актор — оператор станції); без жодного актора — відмова ДО зміни ключа (`ArgumentError`): ключ без запису не мав би дати реєстрації. Той самий ключ повторно — no-op |

**Callbacks:** немає cache-інвалідаційних callbacks (`after_commit :clear_key_cache` видалено). Інвалідація відбувається автоматично через `versioned_cache_key`.

---

### `CcmReplayWindow` — Вікно Анти-повтору CCM [SEC.40]

**Призначення:** ⚖️ **[SEC.40, founder 2026-10-05]** ковзне вікно анти-повтору CCM-кадрів на пару (DID, епоха ключа) — RFC 4303 у Postgres. Вікно стоїть у просторі FC, а не в часі: повтор не має строку давності (доти — кеш `Rails.cache` із TTL 25 год, після якого справжній кадр нараховував бали вдруге). Окрема таблиця, бо рядок `hardware_keys` ключем (DID, епоха) бути не може: кадри grace після re-provision приходять попередньою епохою. Канон — [`03_05 §2.1`](03_05_Hardware_Symmetric_Crypto_and_Security); DR — [`06_06 §5.8`](06_06_Disaster_Recovery_and_Backup).

**Ключові поля:**

| Поле | Тип | Опис |
|------|-----|------|
| `device_uid` | string | DID дерева; унікальний разом із `key_epoch` |
| `key_epoch` | integer | епоха ключа, що пройшов MIC (`HardwareKey#epoch` чи `#previous_key_epoch` під grace) |
| `top_fc` | integer | найвищий прийнятий FC |
| `floor_fc` | integer (default 0) | на цьому FC і нижче кадр відкидається завжди; піднімають DR-фенс і ремонт епохи після відкату БД |
| `seen` | bit(4096) | біт k (зліва, з нуля) = кадр `top_fc − k` уже прийнято; ширина = `WINDOW`, міняти разом із міграцією |
| `created_at` | datetime | перший прийнятий кадр епохи — межа епохи для рядків телеметрії (`TelemetryLog#epoch_frames`), тож мітить її годинник застосунку, а не `now()` бази [FW.2] |

**Ключові методи:**

| Метод | Опис |
|-------|------|
| `.admit!(device_uid:, key_epoch:, frame_counter:)` | Один атомарний `INSERT … ON CONFLICT … DO UPDATE … WHERE … RETURNING` під рядковим локом: кадр або приймається й позначається, або не змінює нічого. Кличеться в тій самій транзакції, що й рядок `TelemetryLog` (`TelemetryUnpackerService#commit_telemetry`) — відкат рядка відкочує й допуск. Віддає `top_fc` — рівний номеру кадру, якщо той найновіший, більший, якщо його обігнали, — або `nil`, коли кадр відкинуто [FW.2] |
| `.rejection(...)` | Нелокуюче читання — пре-фільтр до побічних ефектів кадру (DCI, CMD_TIME_SYNC, докази смуги): `nil` · `:duplicate` · `:below_window`. Рішення ухвалює лише `admit!` |
| `.fence!(frames:)` | DR після відкату БД: `floor_fc = top_fc + frames` і вікно з підлогою `frames` деревам поточної епохи без вікна; rake `keys:fence_ccm_window` |
| `.fence_epoch!(device_uid:, key_epoch:, frame_counter:)` | DR, ремонт епохи: фенс іде раніше й бачить лише епоху, яка тоді в рядку ключа, тож вікно доведеній епосі ставить `Security::KeyEpochProbe.repair!` тією ж транзакцією — підлога на FC кадру-доказу, наявної вищої не знижує |

⚠️ **Стелі.** (а) Бэклог кільця ARCH.35, старший за `WINDOW` = 4096 кадрів від живого `top_fc`, відкидається: на каденції ARCH.8 (1 TX за 1.81 год) це ≈ 300 діб мовчання uplink'а, на відвантаженому циклі 26–32 с — ≈ 34 год. (б) FC пристрою, пересіяний униз (HRNG без якоря), лягає під вікно, і вузол мовкне до re-provision у нову епоху — межа не слабшає (заводський якір SEC.41 робить це рідкісним). (в) Фенс не покриває дерево, провіжнене до SEC.41 й без жодного кадру до точки бекапу. (г) Справжній кадр, якого вікно ще не бачило, приймається, хоч би скільки він пролежав: чесний бэклог від затриманого чужими руками запису тут не відрізнити — тож обидва лягають рядком, а стан дерева рухає лише кадр, що підняв `top_fc` ([`03_02 §2`](03_02_Queen_Gateway_Firmware)).

---

### `ReplayNonce` — Атомарний Анти-повтор поза CCM [SEC.39]

**Призначення:** ⚖️ **[SEC.39, founder 2026-10-24]** одноразові ключі анти-повтору на пару (`scope`, `digest`) — форма SEC.40 (`CcmReplayWindow`) для каналів, яким вікно FC не потрібне: паніка (`panic`), device-event 0x57 (`device_event`) і фолбеки QATT/M2M при аварії Redis (`qatt_fallback` · `m2m_fallback`). Доти ці чотири сайти тримали nonce у Solid Cache, чий `write(unless_exist:)` не є SET NX: два конкурентні перші записи обидва вигравали (виміряно 199/200), а збій бази кешу читався як ПОВТОР.

**Ключові поля:**

| Поле | Тип | Опис |
|------|-----|------|
| `scope` · `digest` | string | Канал і ключ у ньому; унікальні разом |
| `owner` | string (nullable) | Двофазним сайтам — owner-токен спроби (`jid`), після роботи — термінальний маркер `done`; одноразовим — NULL |
| `expires_at` | datetime | Кінець TTL ключа (TTL обирає сайт) |

**Ключові методи:**

| Метод | Опис |
|-------|------|
| `.claim!(scope:, digest:, ttl:, owner: nil)` | Один атомарний `INSERT … ON CONFLICT … DO UPDATE … WHERE прострочено RETURNING`: `true` — ключ наш (свіжий або прострочений), `false` — живий ключ уже стоїть. Збій БД НЕ ковтається — поведінку на збої обирає сайт (паніка — гучна втрата в лозі чанка · device-event і QATT — Sidekiq-ретрай · M2M — 503) |
| `.owner_of(...)` · `.finalize!(...)` | Власник живого ключа (свій crash-retry ⊥ чужий повтор) · заміна owner-токена термінальним маркером |

⚠️ **Стелі.** Прострочений ключ перезахоплює сам `claim!`, тож коректність від прибиральника (`ReplayNoncePurgeWorker`, щодня) не залежить — він лише тримає таблицю малою. Первинний Redis-шлях QATT/M2M (SET NX) лишився поруч, і ключ, узятий фолбеком, Redis-шлях не бачить — щілина між сховищами існувала й з Solid Cache. Для QATT її закриває `qatt_envelopes.unpacked_at`, але лише для атестованого батча, з якого закомічено хоч один рядок (неатестовані конверти й heartbeat не зберігаються); для M2M вона відкрита — підпис, узятий фолбеком, можна повторити Redis-шляхом у межах ~10 хв після кінця аварії. `finalize!` — upsert того самого оператора, не UPDATE: ключ, узятий Redis-шляхом, рядка тут не має, і голий UPDATE мовчки не писав би done. ⛔ Спільний тут лише СУБСТРАТ: присуд ARCH.105 «пʼять копій анти-реплею в один дім не зводимо» не перевідкрито — логіка, TTL і поведінка на збої лишаються в кожного сайту. ⚠️ Тест-середовище тримає `Rails.cache` на `:memory_store`, тож Solid-Cache-дір сюїта не бачила за побудовою; таблиця ж живе у звичайній тестовій БД.

---

### `QattEnvelope` — Підписаний Конверт Батча Королеви [FW.66 (Б) · S8b]

**Призначення:** ⚖️ **[ратифіковано founder 2026-10-11]** доказ, на який посилається лист Меркла v2 (`telemetry_logs.qatt_envelope_sha256`): байти Ed25519-підписаного QATT-конверта АТЕСТОВАНОГО батча, як Королева їх надіслала (wire — [`03_05 §2.2`](03_05_Hardware_Symmetric_Crypto_and_Security)). Неатестовані конверти й heartbeat (ct=0) не зберігаються: перші нічого не доводять, на другий не посилається жоден рядок. Публікується лише в lineage-бандлі організації (аудиторський канал), НЕ в публічному IPFS-артефакті архіву (⚖️ делеговано й ратифіковано 2026-10-11 — [`05_02 §E.60`](05_02_Proof_of_Growth_Pipeline)).

**Ключові поля:**

| Поле | Тип | Опис |
|------|-----|------|
| `sha256` | bytea (unique) | Хеш байтів конверта — CHECK `qatt_envelopes_sha256_is_envelope_hash` (`sha256 = sha256(envelope)`): ключ поруч із чужими байтами не запише жоден писач |
| `gateway_id` · `gateway_uid` | FK · string | Королева, чий підпис конверт несе; UID — знімок (його вшито в підписане повідомлення) |
| `envelope` | bytea | Конверт цілком, із хвостовим підписом |
| `public_key_hex` | string(64) | Ключ, що конверт перевірив, на мить прийому (ключ ротується) — CHECK нижнього hex |
| `received_at` | datetime | Мітка прийому з job-аргументів (ARCH.41) |
| `unpacked_at` | datetime (nullable) | ЄДИНЕ змінне поле: воркер ставить його `update_all`-ом, коли в базі є хоч один рядок цього конверта (битий кадр розпакувальник пропускає, а збій бази піднімає в ретрай — ARCH.45; кадри, що лягли з попередньої спроби, теж рахуються), ДО nonce-фіналізації — довговічна половина «done», що переживає втрату Redis |

**Поведінка:** `QattEnvelope.record!` — ідемпотентний запис (ретрай · crash-resume) без перезапису; конверт, уже записаний за ІНШОЮ Королевою, не привласнюється (nil — рядки батча хешу не дістають). Рядок незмінний після запису (`readonly?`), крім `unpacked_at`. Свіжий claim на ВЖЕ РОЗПАКОВАНОМУ конверті воркер відкидає як повтор назавжди — nonce живе `QATT_NONCE_TTL`, конверт довше; записаний, але нерозпакований — дотискає (так виглядає й ретрай після втрати Redis-nonce, а батч Королева вже звільнила). ⚠️ Таблиця не партиційована й без ретенції: ретенцію конвертів вирішувати разом із дропом партицій телеметрії ([`00_07`](00_07_Action_Plan_Tracker) ARCH.70), бо конверт переживе рядки, що на нього посилались.

### `DeviceCalibration` — Офсети Датчиків

**Призначення:** Програмна компенсація апаратного дрейфу сенсорів дерева.

**Асоціації:** `belongs_to :tree`, `delegate :cluster_id, to: :tree`

**Ключові поля:**

| Поле | Тип | Значення за замовчуванням | Опис |
|------|-----|--------------------------|------|
| `temperature_offset_c` | decimal | 0.0 | Офсет температури (°C) |
| `vcap_coefficient` | decimal | 1.0 | Коефіцієнт напруги (0 < x < 2.0) |

**Константи критичного дрейфу:**
- `MAX_TEMP_DRIFT = 5.0` °C
- `MAX_VCAP_TOLERANCE = 0.2` (20%)

**Ключові методи:**

| Метод | Опис |
|-------|------|
| `normalize_temperature(raw)` | `raw + temperature_offset_c` |
| `normalize_voltage(raw)` | `raw * vcap_coefficient` |
| `sensor_drift_critical?` | Перевищення порогів → потрібна заміна |

> ⚠️ **[ARCH.86] Осей калібрування ДВІ, не три.** `impedance_offset_ohms` / `MAX_IMPEDANCE_DRIFT` / `normalize_impedance` знято разом з імпедансною віссю: офсет калібрував сенсор, якого немає, писачів у проді мав нуль, а `normalize_impedance` не кликав ніхто — unpacker нормалізує лише температуру й напругу. Гілка `sensor_drift_critical?` лишається живою на температурі й `vcap`.

**Callback:** `after_save :check_for_hardware_fault` — при критичному дрейфі автоматично створює `EwsAlert` (system_fault / medium), дедуплікація через `find_or_create_by!`.

> ⚖️ **[ARCH.84] Увесь шар калібрування СЬОГОДНІ ІНЕРТНИЙ — присуд founder 2026-08-19: оголосити, не лагодити.** Писачів у `vcap_coefficient` і `temperature_offset_c` **нуль** — контролера немає, маршруту немає, сіди їх не пишуть; єдині присвоєння це `set_defaults` (`||= 1.0` / `||= 0.0`) у самій моделі та `Tree#ensure_calibration`, що створює рядок із самими дефолтами. **Два наслідки, обидва структурні.** (1) Обидві диз'юнкти `sensor_drift_critical?` хибні назавжди (`(1.0 − 1.0).abs > 0.2` ⊥ `0.0.abs > 5.0`), тож `after_save :check_for_hardware_fault` не підніме `EwsAlert(system_fault)` **ніколи** — канал апаратного дрейфу озброєний, але не має чим вистрелити. (2) `normalize_voltage` і `normalize_temperature` сьогодні є ТОТОЖНИМИ перетвореннями, тобто «нормалізований» вимір побайтово дорівнює сирому. ⚠️ **Периметр ширший за той, що називав пункт:** він казав про `vcap_coefficient`, а вимір дає обидві осі — інертна не колонка, а МОДЕЛЬ. 🧭 **Пускач оживлення названо:** перший писач цих колонок (стендова калібровка). ⛔ Доти не «лагодити» предикат і не робити колонки nullable — нульабельність шляху не будить, вона лише міняє форму мовчання. ⊥ Дзеркало з ПРОТИЛЕЖНИМ вердиктом — `tree_families.carbon_sequestration_coefficient`: той самий `DEFAULT 1.0`, але писач Є (людина у формі), тож там `1.0` є авторським значенням, а тут — незаповненим слотом. ⊕ 2026-12-04: дзеркальну колонку знято міграцією W1 (перевернуто ⚖️ «П4 — W1» Р2 — картка `TreeFamily` вище), тож протиставлення — запис; вердикт цієї картки стоїть на власній підставі — писачів нуль.

---

### `TelemetryLog` — Сирий Пакет Телеметрії

**Призначення:** декодований кадр телеметрії Солдата — 30 Б CCM (31 Б запис Королеви) за `TELEMETRY_CCM_ENABLED`; дефолтний 21-байтний розбір годують лише симулятори й спеки, до кроку (5) зрізу ECB ([`00_07`](00_07_Action_Plan_Tracker) FW.2). Партиціонована таблиця (RANGE by month).

**Асоціації:**
- `belongs_to :tree`
- `belongs_to :gateway` via `queen_uid/uid` (optional)
- ~~`belongs_to :bio_contract_firmware` via `firmware_version_id`~~ — **вимкнено (E.62-патерн, mis-join trap)**: колонка зберігає wire-звіт контракту (21-байтний розбір — uint16 із pad; CCM — байт 11 `[reverted:1|id7]`, розгорнутий у ту саму 16-бітну семантику), не автоінкрементний id; трекінг версій — SemVer-рядки

**Ключові поля:**

| Поле | Тип | Опис |
|------|-----|------|
| `bio_status` | enum | `homeostasis(0) / stress(1) / anomaly(2) / vm_error(3)` — **[SLASH-1 P0]** код 3 = `BIO_STATUS_VM_ERROR` (софт-збій прошивки: виняток mruby, невалідний результат контракту чи брак памʼяті під VM), НЕ tamper; фізичного tamper-каналу на дроті сьогодні немає — PANIC_FLAG з HW.30 писача не має (стара назва `tamper_detected` інвертувала semantics → хибний positive-A slash) |
| `temperature_c` | decimal | Температура кристала STM32 у капсулі вузла (°C), після `DeviceCalibration#normalize_temperature`. ⚠️ **[ARCH.99]** НЕ температура ксилеми — окремого сенсора в деревині немає; сирий wire-градус (той, з якого прошивка рахувала Z) живе окремо, [FW.57 F2]. Межі прийому — `SAFE_TEMP_RANGE` (−45..127 °C): верхня є стелею дроту CCM (`Adc_Temp_Wire_C` обрізає виміряне до 127), тож гарячий кадр — вимір і йде в пожежну гілку, а не «шум». ⚠️ ECB-ера байт лише кастує: 130 °C приходить як −126 і відкидається; у поле ECB не йде ([`00_07`](00_07_Action_Plan_Tracker) FW.50) |
| `voltage_mv` | integer | **[ARCH.99]** Напруга шини живлення MCU (мВ VDDA, VREFINT-калібрування — [`03_01`](03_01_Firmware_Lifecycle_and_DMA) FW.50). ⚠️ НЕ напруга EBFC і не заряд іоністора: обидві ті величини вузол не міряє (ADC має рівно два канали — внутрішня температура + VREFINT) ⊕ 0 мВ із дроту — слід відмови АЦП, не вимір: розпакувальник пише NULL (`TelemetryUnpackerService#supply_mv`, на сирому значенні, з warn-логом) [FW.50] |
| `z_value` | decimal | Z-значення Атрактора Лоренца |
| `acoustic_events` | integer | ⛔ **З HW.30 (2026-09-29) писача немає** — пʼєзо з Солдата зрізано, і кадр акустики не везе: CCM-рядок пише NULL, а час невідомий їде бітом diag → `time_unsynced_fallback` (FW.66). 0 і сентинел часу `0xFE` (нейтралізується до DCI) розбирає лише 21-байтний шлях, якого прошивка вже не годує. Історичні рядки несуть детекції TinyML від останнього УСПІШНОГО uplink'а (кавітація й пилка злиті в один лічильник). На panic-рядку теж NULL [ARCH.102] |
| `mesh_ttl` | integer | Time-To-Live пакету в mesh-мережі (на прибутті; стартовий — 3 normal / 5 panic, дзеркало firmware `DEFAULT_TTL`/`PANIC_TTL`) |
| `panic` | boolean | **[FW.29]** Панічний пакет (PanicFlag, біт 7 StatusByte; default `false`). Єдина надійна wire-ознака паніки — `acoustic_events=255` колізував з FW.22-сатурацією. ⊕ З HW.30 писача PANIC_FLAG у Солдата немає: panic-рядок — аномалія прошивки чи підробка, алерту не піднімає ([`04_02 §2`](04_02_Business_Logic_and_Services)). **Panic-рядок не є рядком виміру [ARCH.102]:** кадр пристрій шле ДО контракту, а його vcap/temp/dt — legacy-нулі, тож `voltage_mv` · `temperature_c` · `metabolism_s` · `acoustic_events` · `z_value` · `lorenz_state_*` тут NULL («не виміряно»), і агрегати пропускають рядок самі |
| `queen_uid` | string | UID Королеви-ретранслятора |
| `firmware_version_id` | integer | Wire-звіт контракту (SEC.20): CCM — із байта 11 кадру, 21-байтний розбір — із pad-байтів; читати через `#firmware_report_*` |
| `growth_points` | numeric | Нараховані бали зростання кадру (коефіцієнт породи й відро E.64 — зняті зрізом W1 разом із гаманцем). **[FW.66 (Б) · S8b]** `attr_readonly` (поле листа v2); на CCM-рядку — 0 або формула v2 від `ema_delta_t_s` × масштаб, і CHECK `telemetry_logs_leaf_version_shape` тримає їх цілими й не NULL |
| `metabolism_s` | integer | `delta_t`, с — період між пробудженнями вузла (⚖️ Б4, [`03_04 §4.3`](03_04_mruby_Lorenz_Attractor)); `0` — «не виміряно»; імʼя історичне |
| `rssi` | integer | RSSI LoRa-каналу (дБм) |
| ⚫ *знято* | `sap_flow` · `archive_root` — ⚖️ **делеговано founder-ом 2026-12-25 («вирішуй»): обидві порожні колонки геть, однією міграцією** (`RemoveSapFlowAndArchiveRootFromTelemetryLogs`) [ARCH.102]. Підстава: писача й читача не має жодна. Датчика сокоруху у вузлі немає й не заплановано, а прогноз емісії на 24 год, заради якого `sap_flow` лишали оголошеною, і архів-батч, чиїм стемпом був `archive_root`, знято зрізом W1; твердження без вимірювача знімають, а не калібрують ([`05_05 §3.2`](05_05_Slashing_and_Risk_Policy)). Ціна: грошей і даних — нуль; одна міграція партиційованої таблиці, правки описів, і `target_pest` (§4) мусить мати власну причину лишатись; повернути сокорух — `ADD COLUMN` тим самим ходом, що й вимірювач. Найслабша ланка: 2026-08-17 `sap_flow` разом із `altitude` й `l1_anchor_tx_hash` вирішили оголосити, а не зняти, бо до запуску «ніхто не вживає» ще не означає «мертве». Підставу 2026-08-20 — живий прогноз — знято, а ця стоїть: запуску досі не було. ⚖️ **Умова оживлення — вимірювач сокоруху в BOM + wire-ревізія з рядком `sap_flow` у ledger [`03_05 §2.1`](03_05_Hardware_Symmetric_Crypto_and_Security)** (founder 2026-10-09, за рекомендацією [ARCH.102]). Підстава: колишня умова «поле `sap_flow` у wire-форматі (bench, [`02_04`](02_04_Bench_Build_Guide))» не перевірена — у [`02_04`](02_04_Bench_Build_Guide) сокоруху немає, wire-rev2.2 лишила поле поза пакетом, а вимірювача в BOM немає, і єдиний запланований вимір сокоруху — закупний (ще не куплений) еталонний прилад, не поле Солдата ([`05_05 §8.3`](05_05_Slashing_and_Risk_Policy)); тож такої події в плані немає. Найслабша ланка: якщо прогноз-шар [ARCH.103] дістане вимірювач іншим шляхом (еталонний прилад → API), умова «BOM + wire» стане завузькою. Окремої ціни для умови подання не називало — його ціна про місце пункту ([`00_07`](00_07_Action_Plan_Tracker) ARCH.102). |
| `humidity` | numeric | **[HW.32]** Відносна вологість повітря (% RH, BME280) — climate frame, nullable |
| `pressure` | numeric | **[HW.32]** Атмосферний тиск (hPa, BME280) — nullable; барометр → раннє попередження про шторм |
| `vpd` | numeric | **[HW.32]** Vapor Pressure Deficit (kPa) — погода, конфаундер майбутнього прямого виміру стану дерева ([`05_05 §7`](05_05_Slashing_and_Risk_Policy)). ⚠️ Писача немає, як і в `humidity` та `pressure`: байт `vpd_index` CCM-кадру розпакувальник читає й відкидає, колонка чекає шкали index→kPa. НЕ входить у Lorenz-Z (DCI-guard) |
| `gateway_attested` | boolean | **[L1 QATT]** Рядок приїхав під валідним Ed25519-підписом Королеви (default `false`; wire-дім [`03_05 §2.2`](03_05_Hardware_Symmetric_Crypto_and_Security), ladder [`05_02`](05_02_Proof_of_Growth_Pipeline)) |
| `tamper_detected` | boolean | ⚠️ **DEAD-колонка** — жоден код не читає і не пише (tamper-типу в алертах немає: `vandalism_breach` знято зрізом W2 із резервом номера 2; panic-кадр з HW.30 лише логується, а `chainsaw_detected` лишився без писача); кандидат на прибирання або майбутній HW tamper-канал (tamper-switch — на цій ревізії плати не закладено, PA0 зарезервовано, [`02_01 §6`](02_01_Hardware_Architecture_and_BOM); датчик нахилу — [`00_07`](00_07_Action_Plan_Tracker) HW.52; зовнішніх tamper-входів SE05x не має) |
| ⚫ *знято* | `verified_by_iotex` · `zk_proof_ref` · `chainlink_request_id` · `oracle_status` · `merkle_leaf` (з пʼятьма partial-індексами й seal-guard `forbid_sealed_leaf_mutation!`) — колонки PATH 1 і стемпу архів-батчу, ⚫ знято зрізом W1 (DOC-T.131, 2026-12-04), міграція `RemoveW1MintData` |
| `leaf_version` · `raw_record` | smallint NOT NULL (без дефолту) · bytea | **[FW.66 (Б) · S8]** Версія листа Меркла — на рядку: `1` — ECB (Z), `2` — CCM (сирий кадр ефіру 30 Б: DID ‖ gossip ‖ FC ‖ шифртекст ‖ MIC). Версію називає кожен писач (дефолт схеми знято тим самим кроком — тихий дефолт дав би CCM-рядку хибну мітку). CHECK `telemetry_logs_leaf_version_shape`: v1 — без кадру, v2 — рівно 30 Б (`raw_record IS NOT NULL` у v2-гілці несучий: CHECK приймає NULL-вираз). `attr_readonly` обох: законного писача після INSERT вони не мають, а в корінь тижневого L1-якоря рядок потрапляє без окремої пломби, тож правку забороняє сама модель. Формула — [`05_02 §E.60`](05_02_Proof_of_Growth_Pipeline) |
| `qatt_envelope_sha256` | bytea (32 Б, nullable) | ⚖️ **[FW.66 (Б) · S8b, 2026-10-11]** sha256 підписаного конверта QATT батча, з якого прийшов рядок (`QattEnvelope`); NULL — конверт не збережено (батч не атестовано). Ставиться на рядку ОБОХ ер (лист v1 його не несе, рядок — так), `attr_readonly`, CHECK довжини. ⊕ Звідси членство рядка в батчі точне — але лише для атестованих батчів |
| `ema_delta_t_s` | integer (0..65535, nullable) | ⚖️ **[FW.66 (Б) · S8b]** Вхід формули балів CCM-кадру (EMA перезаряду, с), розшифрований сервером — ратчет знищує сесійний ключ, тож із `raw_record` його потім не виведе ніхто. NULL — ECB-рядок (кадр його не несе) і panic-рядок (паніка шле там літерал 0). `attr_readonly`, CHECK діапазону; поле листа v2 |
| `cold_start_flag` | boolean | `true` якщо пакет перший після VBAT loss (initial_state від K_seed, не warm chain) |
| `lorenz_state_x/y/z` | float | Хвіст траєкторії Лоренца для chain-старту наступного пакету |
| `time_unsynced_fallback` | boolean | `true`, коли Солдат сам каже «час невідомий» (ARCH.41-B: ECB — сентинел `0xFE` в акустичному байті, CCM wire-rev2.2 — біт diag `time_uncertain`) або коли DCI mismatch відновлено через ARCH.41 epoch_day fallback (застарілий RTC після VBAT loss). Окремої команди синку немає: час доїжджає конвертом poll-відповіді (FW.60) |
| `reset_cause` | smallint (enum, nullable) | **[FW.59]** Причина останнього СПРАВЖНЬОГО ребуту Солдата — код `diag[7..5]` CCM-кадру (`ResetCause`: `unknown` · `power_on` · `pin` · `software` · `iwdg` · `wwdg` · `hardfault` · `low_power`; wire-дім — `firmware/common/reset_cause.h`, парність пінить `spec/models/reset_cause_spec.rb`). Стан, а не подія: повторюється кожним кадром до наступного ребуту. NULL — кадр поля не має (ECB-ера); `unknown` — «не повідомлено», ніколи «холодний старт». `firmware_fault` — лише на переході в причину-збій (`#reset_cause_changed_since_previous_frame?`, ⚖️ — врізка під `AlertDispatchService` у [`04_02`](04_02_Business_Logic_and_Services)) |

**Ключові методи:**

| Метод | Опис |
|-------|------|
| `frame_counter` | **[FW.2 · ARCH.35]** Номер CCM-кадру — байти 5..7 `raw_record`; ECB-рядок — `nil`. Порядок рядків одного дерева на CCM каже він, а не `created_at`: бэклог кільця лягає після живих кадрів (SQL-двійник — `FRAME_COUNTER_SQL`). ⚠️ Нова епоха ключа лічить спочатку, тож номери порівнюють лише в межах `epoch_frames` |
| `epoch_frames` · `newer_frames` | **[FW.2 · ARCH.35]** Рядки дерева тієї самої епохи ключа: сам рядок епохи не несе, а межу її знає вікно повтору (`CcmReplayWindow#created_at`); і ті з них, чий номер вищий, — усе, що вже лягло з виміряного після цього кадру |
| `relayed_via_mesh?` | `mesh_ttl < стартовий TTL типу пакета` (`panic? ? 5 : 3` — `INITIAL_TTL_PANIC/NORMAL`). До FW.29-персистенції давній default 5 позначав «релейнутим» кожен direct normal-пакет |
| ⛔ *знято* | `critical?` (`anomaly?` або `vm_error?`) — ⊕ [E.64, 2026-10-25] нуль викликачів, а сам предикат читав ПОЛОЖЕННЯ Z «критичним» станом дерева; Z свідчить лише про DCI ([`05_05 §8.1`](05_05_Slashing_and_Risk_Policy)) |
| ⛔ *знято* | `healthy?` · `optimal?` · `recovery_confirmed?` + колонка `trees.health_streak` — anti-flapping-петля, ⚖️ присуд founder 2026-08-16. Підстава НЕ «нуль читачів» (продакшну не було), а хибна КОНСТРУКЦІЯ: критерій закриття не спростовує критерій відкриття — `healthy?` не кликав `Attractor.homeostatic?`, тобто був сліпий до половини тригера посухи; для `insect_epidemic` міряв кавітацію (класу «комаха» в TinyML немає); для `entropy_anomaly` — інший рівень агрегації. Не відроджувати — підстава вище (критерій закриття мусить спростовувати критерій відкриття); друга підстава, суддя-людина перед незворотною виплатою INS.1, пішла зі зрізом W3 → [`00_07`](00_07_Action_Plan_Tracker) ARCH.84 |
| ⛔ *знято* | `.partition_pruned(iso, metric_caller:)` — One-Home звертання за відомим рядком (секундне вікно з `created_at_iso` + лічильник `unpruned_lookups`), ⚫ знято зрізом W1 (DOC-T.131, 2026-12-04) разом з останнім викликачем (мінт-воркери): як у `GatewayTelemetryLog`, хелпер без жодного id-звертання був би важелем без пускача |

**Scopes:** `recent`, `latest_per_tree(tree_ids)` (останній рядок на кожне дерево набору, один `DISTINCT ON`; на CCM — вершина вікна повтору найновішої епохи ключа, `CcmReplayWindow#top_fc`, на ECB — останній за вставкою), `in_timeframe(start_time, end_time)`.

> ⚡ **KENOSIS TITAN:** Валідації видалено з hot path. Перевірка відбувається в `TelemetryUnpackerService.valid_sensor_data?` до INSERT.

> ⛔ **CLEANUP CONSTRAINT [DOC.8]:** рядкового cleanup над `telemetry_logs` **не існує, і це присуд** (⚖️ 2026-08-21, [`00_07`](00_07_Action_Plan_Tracker) ARCH.59). Ретеншн сирої телеметрії робить ВИКЛЮЧНО дроп місячних партицій; будь-який `delete_all`/ad-hoc DELETE тут — регресія. ⚠️ **Читати як ДОЗВІЛ, не як опис системи:** дозволений механізм рівно один, але його ще НЕ збудовано (автоматичного дропу в `app/`/`lib/` немає — [`00_07`](00_07_Action_Plan_Tracker) ARCH.70), тож фактичний ретеншн сирої телеметрії сьогодні нульовий, а гард нижче стереже, щоб доти не зʼявився ДРУГИЙ шлях, і її ловить `spec/quality/telemetry_retention_home_spec.rb`. **Підстава — прилад, а не смак:** тракт архіву вже очікує саме дропу й має для нього чесний стан (`TelemetryArchiveBatch.retention_expired` = «листя менше, бо партиції дропнуто — НЕ tamper»), тож ДРУГИЙ механізм зникнення рядків зробив би цей статус неоднозначним. ⊕ [2026-11-30] Писача `retention_expired` знято зрізом W5 ([`00_07`](00_07_Action_Plan_Tracker) DOC-T.131), тож ця підстава впала; заборона тримається на lineage-бандлі, який дроп не відрізнить від підміни payload'а (`subroot_diverged` — наслідок без причини; коментар над ARCH.59 в `InsightGeneratorService`).
>
> ⚠️ **Але сам інваріант не помер — він змінив адресата, і це неочевидно: дроп партиції НЕ ВМІЄ виключати рядок.** Стара вимога («виключай `oracle_status = 'dispatched'`, бо запис чекає callback і його зникнення дасть `RecordNotFound` у `OracleCallbacksController`») була здійсненна лише для рядкового DELETE. Партиційний дроп знімає місяць цілком, тож питання перетворюється на **ширину вікна**: доки партиція жива, живий і незакритий dispatch. Це робить дроп СУВОРО безпечнішим за попередній семиденний DELETE (місяці замість тижня), але вибір горизонту тепер несе money-вагу й належить механізму дропу — [`00_07`](00_07_Action_Plan_Tracker) ARCH.70. ⊕ 📌 **Горизонт — присуд ⚖️ founder 2026-11-04 (за рекомендацією): 24 місяці гарячої сирої телеметрії в Postgres, і дроп — лише за схемою «архівувати → звірити → DROP»:** місяць дампиться в обʼєктне сховище, піддерева кластерів, перераховані з дампу, звіряються з `ethereum_anchors.subtree_roots`, і лише тоді `DROP`; сира телеметрія не зникає ніколи — вона переїжджає з гарячого сховища в холодне. Підстава: технічна підлога — більше з двох чисел, обіцянка API (`MAX_HISTORY_DAYS = 365`, `telemetry_controller`) і час до першого мінту дерева на відвантаженій STOP2-прошивці (~410 днів — оцінка сесії: у [`02_06`](02_06_Unit_Economics_and_BOM) не виведена, стендом не виміряна — E.63); юридичної підлоги для телеметрії в доках немає; вісь `dispatched` мінімуму не задає (вимір 2026-08-27: маркер без закривача — PATH 1 демоутовано, тож будь-яке кінцеве вікно зітре його однаково). Строки ПЕРСОНАЛЬНИХ даних (SEC.18) цим НЕ вирішено й від нього не залежать: телеметрія вузла — не персональні дані (RoPA §2.3), а `sla_exhibit §3.3` обіцяє зберігати дані МОНІТОРИНГУ доступності, не `telemetry_logs`. ⊕ *Уточнення 2026-11-04 — підстава сильніша за джерело:* RoPA §2.3(c) каже «за замовчуванням не ПД», але крайовий випадок пере-ідентифікації там лишено відкритим («межа, не вирішення»), а рядок телеметрії через `tree_id` веде до координат дерева; якщо юрканал SEC.18 закриє цю межу як ПД, строк ПД стане ще однією стелею вікна — тоді перевірити присуд наново. Ціна: ~5.7 МБ на дерево за 24 місяці (розмір рядка — оцінка, не вимір) — ~6 ГБ на 10³ дерев, ~5.7 ТБ на 10⁶; на цільових 10¹² це вже питання двигуна E.37, а не Postgres; будувати — бакет холодного архіву й воркер «дамп → звірка → drop». Найслабша ланка (виміряна 2026-11-04): копії поза БД сьогодні немає — архівний пінінг вимкнено, lineage-пакет rake-задача лише друкує, — тож голий DROP знищив би єдиний доказ під уже якореними коренями; час до першого мінту не виміряний (E.63-стенд). Носій тригера будівництва — алерт `sn-alert-partition-count-unbounded` (>24 листи ≈ 22 місяці історії); поріг → 27 тим самим комітом, що й воркер. ⊕ *Уточнення 2026-11-04: самого порога мало — `silkennet_partitions` несе всі три RANGE-таблиці, а грошовий журнал `blockchain_transactions` присуд не покриває (горизонт `gateway_telemetry_logs` не ухвалено), тож той самий коміт звужує expr алерту до дропнутих таблиць (`table="telemetry_logs"`) — інакше він знову спрацює ~3 міс. по тому.* ⊕ *[W1, 2026-12-04] Зріз W1 зняв три опори цього абзацу, присуду не перевертаючи: колонку `oracle_status` (вісь `dispatched` пішла разом із PATH 1); грошовий журнал `blockchain_transactions` (метрика `silkennet_partitions` несе тепер дві RANGE-таблиці — розходження «журнал присуд не покриває» зникло, горизонт `gateway_telemetry_logs` досі не ухвалено); і «час до першого мінту» як другу підлогу горизонту — мінту немає, бали дерева лишаються в рядку й листі якоря v2, тож підлогою лишається обіцянка API.* Cross-ref: [`04_02 §3` InsightGeneratorService](04_02_Business_Logic_and_Services#insightgeneratorservice).
>
> ⊕ **Друга, НЕЗАЛЕЖНА підстава того самого присуду — крос-модульний прохід** [ARCH.59, 2026-08-21]. `Mrv::LineageReportService` гілки «джерельні рядки застаріли» не має ВЗАГАЛІ — і після [`ARCH.70`](00_07_Action_Plan_Tracker) ⚖️ 2026-08-29 рядкове видалення дасть `subroot_diverged`, тобто чесний НАСЛІДОК без причини. ⚠️ **Ця підстава ослабла, і сила її формулювання переміряна:** редакція 08-21 казала «чужий діагноз на нашу власну ретеншн-дію» (аудитор чув би «дерево змінило кластер») — після розчеплення статусів це вже неправда. Чинна, слабша форма: тракт не відрізняє нашу ретеншн-дію від підміни payload'а, тож другий механізм зникнення рядків лишається забороненим — але з іншої причини, ніж записувалось. А пін архівного батча їде чергою `low` (останньою в strict-порядку), тож семиденний DELETE встигав би випередити його, і `archiveRoot`, уже записаний on-chain, лишався б без відновлюваного офчейн-свідка. ⊕ **Чесний негатив, вартий рядка:** грошей це не чіпало — сума мінту рахується в ingest-час, а lineage-перерахунки на шляху dispatch явно fail-open.

> ⚡ **PARTITION PRUNING INVARIANT [S6.16]:** `telemetry_logs` — RANGE-партиціонована по `created_at` (місячні партиції). PostgreSQL застосовує partition pruning **тільки** коли `WHERE` містить literal/parameter на `created_at`. Без цього → Global Partition Scan (`O(P × log N)`) — на масштабі мільярдів рядків це секунди замість мілісекунд.
>
> **Інваріант:** усі читачі `TelemetryLog` за PK повинні передавати `created_at_iso` (ISO 8601) разом з `id`. Sidekiq workers, що ставлять у чергу follow-up jobs, **зобов'язані** передавати `log.created_at.iso8601(6)` як аргумент.
>
> 🔴 **Родина — ДВІ моделі, і One-Home-хелпера звертання за відомим рядком після зрізу W1 немає в жодної.** `PartitionMaintenanceWorker::PARTITIONED_TABLES` = `telemetry_logs` · `gateway_telemetry_logs` (`blockchain_transactions` знято зрізом W1). Стан:
>
> | Модель | One-Home | Форма |
> |--------|----------|-------|
> | `TelemetryLog` | немає з W1 (`.partition_pruned` знято разом з останнім викликачем) | перший новий id-викликач — привід повернути (тіло — тег `pre-w1-cut-2026-12-04`) |
> | `GatewayTelemetryLog` | немає — і це свідомо | у нього немає жодного id-звертання, тож хелпер був би важелем без пускача |
>
> ⊕ [W1] Set-форма `BlockchainTransaction.where_ids_pruned` (PERF.1) і фінідер одного рядка пішли з таблицею; урок «делегуйте, не дублюйте — але спершу дайте куди делегувати» лишається в гейті.
>
> ⛔ **`status`-скан — НЕ цей клас, і межа там ШКІДЛИВА** (ратифіковано ARCH.52; ⊕ [W1] предмет — `:pending`-рядки `blockchain_transactions` і їхній partial index — знято зрізом W1 разом із таблицею, тож нижче — підстава правила, а не опис живого скану; правило з останнього речення лишається чинним для наступної партиційованої таблиці зі статусом): `where(status: :pending)` без `created_at` коректний, бо `:pending`-рядок буває як завгодно старим — KYC-skip, circuit-HOLD, накопичення колектора й `LockTimeout` лишають його `:pending` цикл за циклом (⊕ лишали — до зрізу W1), і нижня межа осиротила б застряглі кошти. ⚠️ Сирого reset `:processing→:pending`, на якому присуд спершу стояв, з 2026-09-22 у дереві немає ([`00_07`](00_07_Action_Plan_Tracker) ARCH.62: він знімав чужий claim) — упала ПІДСТАВА, заборона вистояла на цій. Важіль для скану — partial index `(status, created_at) WHERE status IN (0,1)`, він уже стоїть (⊕ стояв — пішов із таблицею зрізом W1). Правило коротко: **`created_at`-вікно прунить звертання за ВІДОМИМ рядком (id/tx_hash); множину невідомого розміру прунить індекс.**
>
> 🔒 **Носій інваріанта — `spec/quality/partition_key_discipline_spec.rb`** (mutation-verified у два плечі: незадекларований `.reload` і незапрунене id-звертання червонять поіменно). До нього правило трималось лише на пам'яті автора й було порушене щонайменше тричі. Стеля гейта чесно названа в його шапці — зокрема він НЕ бачить preload асоціацій і НЕ читає прози.
>
> **Інвентар читачів за PK:** після зрізу W1 — порожній (мінт-воркери й `MintingRollbackService` знято). Добова агрегація (`InsightGeneratorService`) читає набір за межею `created_at` однієї доби — 1-2 партиції.
>
> **Observability:** лічильники `silkennet_telemetry_log_unpruned_lookups_total` і `silkennet_blockchain_transaction_unpruned_lookups_total` разом із правилами `sn-alert-telemetry-unpruned-lookups` / `sn-alert-blockchain-tx-unpruned-lookups` знято зрізом W1 — писачів не лишилось.
>
> 🔴 **Застереження до інваріанту:**
>
> - **Межа скан-запиту — властивість ПИТАННЯ:** агрегат «за весь час» семантично unprunable, і гейт на ньому був би хибним позитивом назавжди (прецедент — `net_minted_supply`, знятий зрізом W1).

---

### `GatewayTelemetryLog` — Діагностика Королеви

**Призначення:** Власна телеметрія шлюзу (батарея, температура, сигнал). Партиціонована — але One-Home-хелпера **не має, і це свідомо**: жодного id-звертання до неї не існує, тож хелпер був би важелем без пускача (розкладка інструмента — блок [S6.16] вище; поява першого id-звертання і є привід його завести).

**Асоціації:** `belongs_to :gateway, foreign_key: :queen_uid, primary_key: :uid`
> **Dual-key патерн:** AR-зв'язок використовує `queen_uid` → `gateways.uid` (бізнес-ключ). Колонка `gateway_id` (FK NOT NULL) існує в БД, але не використовується Rails — слугує для DB-level referential integrity. Запити через AR завжди йдуть через `uid`.

**Ключові поля:**

| Поле | Тип | Опис |
|------|-----|------|
| `queen_uid` | string | UID Королеви |
| `voltage_mv` | numeric | Напруга батареї/сонячної панелі (мВ). ⚠️ У проді завжди NULL: ADC-тракту в Королеви немає, і пульс QATT-v2 поля не несе; значення бувають лише в демо-сіді, а гілка battery low у `critical_fault?` не спрацьовує |
| `temperature_c` | decimal | Температура корпусу (°C). ⚠️ У проді завжди NULL: датчика ще немає ([`00_07`](00_07_Action_Plan_Tracker) HW.16), і пульс поля не несе; тож overheat і freeze у `critical_fault?` не спрацьовують |
| `cellular_signal_csq` | integer | Сила сигналу LTE (0-31, 99=unknown) |
| `created_at` | datetime | Момент ПРИЙОМУ пульсу, не обробки джоби: за ним шукають попередній пульс |
| `uptime_min` · `cifo_fill` · `lora_rx_drops` · `coap_fail_count` | integer | **[ARCH.54]** Пульс із підписаного health-блоку QATT-v2 ([`03_02 §7`](03_02_Queen_Gateway_Firmware)) |
| `health_flags` | integer | **[ARCH.54]** Бітфілд того ж пульсу. НЕ однорідний: `HFLAG_CCM_ERA`/`RING`/`LEGACY_DROPS`/`CCM_SPOOF` — молодші чотири (`LEGACY_DROPS`, `0x04`, прошивка не ставить — біт вільний); bit4 заброньовано [SEC.21]; старші три — **reset-cause** [FW.59]. Розкладка-дім — `firmware/common/queen_attest.h`. `HFLAG_CCM_ERA` (біт 0 — прошивка ставить завжди) читає гард ери диспетчера OTA [FW.66 S4] |

**Константи:** `LOW_BATTERY_THRESHOLD=3300` мВ, `OVERHEAT_THRESHOLD=65` °C, `LOW_TEMPERATURE_THRESHOLD=-20` °C (межа розряду комірки; заводський поріг розряду BMS на теплому краю допуску гасить Королеву раніше — [`02_05 §4а.5`](02_05_Queen_Hardware_and_Starlink)), `LOW_SIGNAL_THRESHOLD=5` CSQ.

**Ключові методи:**

| Метод | Опис |
|-------|------|
| `signal_quality_percentage` | `(csq / 31.0) * 100` |
| `signal_dbm` | `2 * csq - 113` (формула 3GPP) |
| `latest_per_gateway(uids)` | **[PERF.1 (а)]** «Останній пульс на КОЖЕН шлюз набору» — хеш `queen_uid → лог`, **LATERAL + `LIMIT 1`**. 🔴 **Форма ІНША, ніж у дзеркального `TelemetryLog.latest_per_tree`, попри дослівно те саме питання — і різницю дав вимір, не аналогія:** `DISTINCT ON` тут віддає `Unique` над ТИМ САМИМ `Sort` над `Append` по всіх партиціях, тобто скану не скорочує; його виграш там був у **кількості запитів** (N→1), а сторінка шлюзів уже робила один — преload `has_one`. LATERAL дає `Limit` → `Merge Append` → `Index Scan Backward` на індексі `(queen_uid, created_at)`, тобто **ранню зупинку**. ⚠️ Часової межі немає свідомо: питання звучить «останній, хоч би коли він був», тож будь-яке вікно змінило б ВІДПОВІДЬ (пастка `2.months`, [`00_07`](00_07_Action_Plan_Tracker) PERF.1). ⊥ Асоціація `Gateway#latest_gateway_telemetry_log` ЛИШАЄТЬСЯ для `gateways#show`: на ОДНОМУ шлюзі вона вже дістає той самий добрий план — дефект жив у кардинальності **списку**, не в асоціації |
| `reset_cause` | **[FW.59]** Причина ребута Королеви зі старших трьох бітів `health_flags`: `unknown · power_on · pin · software · iwdg · wwdg · hardfault · low_power`. 🔴 `unknown` — сентинел «не повідомлено» (кожен рядок, старший за FW.59, несе тут нуль), НІКОЛИ «холодний старт». Коди й порядок декоду — [`03_02 §7.1`](03_02_Queen_Gateway_Firmware) |
| `reset_fault?` | Причина є збоєм ПРОШИВКИ (`iwdg`/`wwdg`/`hardfault`/`low_power`) — vendor-attributable. ⛔ `power_on` сюди не входить: brownout це залізо й майданчик, а не наш код |
| `failed_flushes_last_day` | Провали каналу за останню добу: лічильник прошивки (u8) йде по колу до ребута, тож рахуємо суму приростів між сусідніми пульсами доби за модулем 256, а новий boot — від нуля. Приріст понад пів кола — пульс не за порядком, не провали. Поріг тривоги — `COAP_FAIL_ALERT_THRESHOLD=10` |
| `uplink_recovered?` · `newest?` | Тривогу про канал знімає машина: ціла доба під наглядом (ребут її не обриває, якщо попередній boot замовк щойно), провалів менше за пів порога, і новішого пульсу в базі немає |
| `booted_since?(previous)` | Королева ребутнулась: старт (`created_at` мінус аптайм) пізніший за попередній пульс, причина ребуту інша, або попереднього немає. Порівняти аптайми замало: крешлуп з одним пульсом на boot щоразу приносить той самий. Аптайм їде цілими хвилинами вниз, тож попередньому пульсові з ПЕРШОЇ хвилини життя дано хвилину допуску — доти наступний пульс того самого boot читався другим ребутом, і закрита людиною тривога верталась; ребут у ту саму хвилину після ввімкнення видає інша причина. ⚠️ Ціна: ребут із тією самою причиною менш ніж за хвилину після такого пульсу буває не видно, і що він швидший, то частіше. У крешлупі це буденність: перший флаш чекає щонайбільше хвилину джиттера ([`03_02 §2`](03_02_Queen_Gateway_Firmware)), тож тривога, яку людина закрила посеред нього, вертається не з кожним укусом, а за лічені хвилини; розрізнив би `flush_seq`, якого рядок пульсу не несе ([`00_07`](00_07_Action_Plan_Tracker) FW.59). На пульсі після ребуту їй повертається кампанія OTA, яку ребут стер ([`03_02 §4а`](03_02_Queen_Gateway_Firmware)); пропущений ребут її не губить — доставку Королева підтверджує не раніше за другий флаш, а він у першу хвилину життя не вкладається |
| `reset_fault_since?(previous)` | Причина ребуту стоїть увесь boot, тож тривога — лише на переході (`booted_since?`) |
| `critical_fault?` | Диз'юнкція умов, які видно з ОДНОГО рядка: battery low · overheat · freeze · weak signal. ⚠️ Члени названо, не пораховано: лічильник у прозі старіє окремо від переліку ([`00_06 §1`](00_06_SSOT_Documentation_Standard)). Nil-safe: `false` коли voltage/temperature/csq ще не зафіксовано (insert_all hot path). |


### `ResetCause` — Причина Ребуту Вузла [FW.59]

**Не AR-модель** — модуль-словник у `app/models/` (звідси й місце в цьому реєстрі): ОДИН Ruby-дім 3-бітного коду причини ребуту для обох вузлів — пульсу Королеви (`GatewayTelemetryLog#reset_cause`, health-flags) і CCM-кадру Солдата (`TelemetryLog#reset_cause`, `diag[7..5]`). Wire-дім кодів — `firmware/common/reset_cause.h`; парність кодів і кошика збоїв із ним пінить `spec/models/reset_cause_spec.rb` (доти її не пінив ніхто: фабрика пульсу свідомо бере літерали).

| Член | Опис |
|------|------|
| `CAUSES` | Індекс = код на дроті: `unknown · power_on · pin · software · iwdg · wwdg · hardfault · low_power`. 🔴 `unknown` (0) — сентинел «не повідомлено», ніколи «холодний старт» |
| `FAULT_CAUSES` | Vendor-attributable кошик (`iwdg` · `wwdg` · `hardfault` · `low_power`) — дзеркало `Silken_Reset_Cause_Is_Fault`; `power_on` (brownout) сюди не входить |
| `from_code(code)` · `fault?(cause)` | Код → імʼя (поза діапазоном — `unknown`) · чи причина є збоєм прошивки |

---

## 🧠 4. AI / OTA / Актуатори

### `TinyMlModel` — Акустичний Інтелект

**Включає:** `OtaChunkable`

**Призначення:** Версіонована ML-модель акустичної класифікації (5 класів: silence/wind/cavitation/chainsaw/fauna — `CLASS_NAMES` у `tools/ml`, `NUM_CLASSES` у згенерованому заголовку). ⚠️ «On-device» сьогодні не описує жодного вузла: з HW.30 (2026-09-29) пʼєзо з Солдата зрізано, і модель — актив без call-site ([`03_03`](03_03_TinyML_Acoustic_Inference) паркований); можливий майбутній носій — прилад Королеви ([`00_07`](00_07_Action_Plan_Tracker) HW.52, далека опція).

**Ключові поля:**

| Поле | Тип | Опис |
|------|-----|------|
| `version` | string | Унікальна версія (напр. "v2.1.0-silken") |
| `binary_weights_payload` | binary | Ваги моделі (≤ 256 KB) |
| `checksum` | string | SHA-256 бінарних ваг |
| `model_format` | string | `tflite / edge_impulse / onnx / c_array` |
| `is_active` | boolean | Чи активна ця версія |
| `rollout_percentage` | integer | Відсоток розгортання (0-100) |
| `min_firmware_version` | string | Мінімальна сумісна прошивка (SemVer) |
| `tree_family_id` | bigint | Специфічна порода (сосна ≠ дуб) |
| `metadata` | jsonb | `accuracy_score` (BigDecimal 0..1), `threshold` (BigDecimal), `input_shape` |
| `true_positive_rate` | decimal | **Accuracy** (correct ÷ total). Імена колонок легасі від ранньої схеми; модель не зберігає TP/FP/TN/FN роздільно, тож справжня статистична TPR недоступна. Read-side віддає через `#accuracy`. |
| `false_positive_rate` | decimal | **Error rate** (1 − accuracy). Поріг `drifting?` — > 0.15. Read-side віддає через `#error_rate`. |
| `total_predictions` | integer | Лічильник передбачень |
| `confirmed_predictions` | integer | Підтверджені передбачення |
| `target_pest` | string | ⚠️ **Колонка без ЖОДНОГО читача, і її семантика класифікатору недоступна** [ARCH.102]: акустична модель має рівно пʼять класів (`silence`/`wind`/`cavitation`/`chainsaw`/`fauna` — [`03_03`](03_03_TinyML_Acoustic_Inference)), серед них НЕМАЄ жодного виду шкідника, тож «модель, налаштована на короїда» не існує ні на дроті, ні в тренері. Сід більше її не заповнює (доти демо роздавало соснам `v1.0.4-bark-beetle`). Оголошено, а не знято — з власної причини: колонка каже, для чого МОДЕЛЬ, а не що виміряло дерево, і стоїть у каталозі, який запарковано цілком (носія акустики з HW.30 немає), тож її долю вирішують разом із ним. Умова оживлення — окремий вимірювач (датчик у кроні, ⚖️ (в) 2026-09-10, [`03_03 §4.2`](03_03_TinyML_Acoustic_Inference)), а не мітка |
| `drift_checked_at` | timestamp | Час останньої перевірки дрейфу |

**Ключові методи:**

| Метод | Опис |
|-------|------|
| `accuracy_score` / `threshold` | BigDecimal з JSONB (уникає Float похибок) |
| `accuracy` | Read-side для `true_positive_rate` (correct ÷ total). Float, повертає `nil` якщо predictions ще не накопичено. |
| `error_rate` | Read-side для `false_positive_rate` (1 − accuracy). |
| `firmware_compatible?(version)` | `Gem::Version` порівняння |
| `activate!(percentage:)` | Деактивує інші версії, активує цю з відсотком |
| `record_prediction!(confirmed:)` | Drift tracking (інкремент `total_predictions`/`confirmed_predictions` + перерахунок accuracy/error_rate) |
| `drifting?` | `false_positive_rate > 0.15` (error_rate > 15% = drift) |
| `chunks(512)` | OTA-сегменти (via OtaChunkable) |
| `binary_sha256` | SHA-256 для OtaPackagerService |

---

### `BioContractFirmware` — mruby Байткод

**Включає:** `OtaChunkable`

**Призначення:** Версіонована прошивка — mruby-байткод контракту вузла або С-бінарник STM32.

**Ключові поля:**

| Поле | Тип | Опис |
|------|-----|------|
| `version` | string | Унікальна версія, ≤ 120 символів (їде в cookie сесії разом із повідомленням) |
| `bytecode_payload` | string | HEX-рядок (≤ MAX_BYTECODE_SIZE = 512 KB) |
| `target_hardware_type` | string | Цільова архітектура апаратури: `Tree` · `Gateway` · не названо. Розгортається лише `Tree` (`OTA_HARDWARE_TYPE`): іншого OTA-шляху, ніж бродкаст Королеви Солдатам, немає, тож решту диспетчер відхиляє |
| `is_active` | boolean | Активна версія |
| `rollout_percentage` | integer | Phased diffusion (0-100) |
| `tree_family_id` | bigint | Специфічна порода (optional). ⚠️ Розгорнути такий контракт нічим: OTA адресує кластер, а не породу, і диспетчер його відхиляє |
| `wire_era` | string (enum, NOT NULL, без дефолту) | **[FW.66 S4]** Ера дроту, під яку зібрано байткод: `ecb` (контракт Лоренца, точка входу `calculate_state` — жодна чинна прошивка його не запустить) · `ccm` (`ccm_state`, 14 байт plaintext). C-міст OTA не оновлює, тож контракт чужої ери на вузлі — три `vm_error`, відкат і спалена версія; `Ota::DeploymentDispatcherService` звіряє еру з пульсом Королев кластера. Дефолту немає свідомо — ера є властивістю байткоду (⚖️ 2026-10-10, врізка [`03_04 §7.3`](03_04_mruby_Lorenz_Attractor)). ⚠️ `deploy_globally!` гасить інші активні контракти того ж `target_hardware_type` без огляду на еру — латентно, доки Rails одноерний (`TELEMETRY_CCM_ENABLED`), і живе з першим шляхом «дві ери під одним Rails» |

**Методи:** `binary_payload`, `payload_size`, `binary_sha256`, `verify_integrity!`, `deploy_globally!(percentage:)`, `chunks(512)`.

---

### `Actuator` — Виконавчий Пристрій

**Включає:** `AASM`

**Призначення:** Фізичний актуатор, підключений до Королеви (клапан поливу, сирена, LED-маркер).

**Асоціації:**
- `belongs_to :gateway`
- `has_one :cluster, through: :gateway`
- `has_many :commands, class_name: "ActuatorCommand", dependent: :delete_all`

**Enums:**

| Enum | Значення |
|------|----------|
| `device_type` | `water_valve(0) / fire_siren(1) / seismic_beacon(2) / drone_launcher(3)` — ⛔ `seismic_beacon` без диспетчера: сейсмічного каналу на дроті не існує [ARCH.102], носій `app/models/actuator.rb` |
| `state` | `idle(0) / active(1) / offline(2) / maintenance_needed(3)` |

**AASM:** `activate` (idle→active), `deactivate` (→idle), `go_offline` (→offline), `report_fault` (→maintenance_needed).

**Ключові поля:**

| Поле | Тип | Опис |
|------|-----|------|
| `endpoint` | string | Шлях CoAP на конкретній Королеві (unique у скоупі `gateway_id`) |
| `max_active_duration_s` | integer | Safety envelope: фізична стеля безперервної роботи; валідує `duration_seconds` команди |
| `last_activated_at` | datetime | Мітка останнього `activate` (пише `before`-хук події) |
| `estimated_mj_per_action` | decimal | Орієнтовна витрата енергії за активацію (мДж) |

**Методи:** `ready_for_deployment?`, `mark_active!`, `mark_idle!`, `require_maintenance!(reason)`.

---

### `ActuatorCommand` — Команда Актуатору

**Включає:** `AASM`, `Auditable` ([ARCH.57] `after_update_commit if: :saved_change_to_status?` → `actuator_to_*` chain-only; bulk-обходи закриті ручними викликами — `actuator_bulk_cancelled` на override-`update_all` + pre-dispatch failures `ttl_expired`/`actuator_not_ready` на `update_columns`)

**Призначення:** Одна команда до актуатора з підтвердженням виконання та idempotency.

**Асоціації:**
- `belongs_to :actuator`
- `belongs_to :ews_alert` (optional) — причина команди
- `belongs_to :user` (optional) — хто видав
- `belongs_to :organization` (optional, денормалізовано)

**Enums:**

| Enum | Значення |
|------|----------|
| `status` | `issued(0) / sent(1) / acknowledged(2) / failed(3) / confirmed(4)` |
| `priority` | `low(0) / medium(1) / high(2) / override(3)` (prefix: true) |

**AASM:** `dispatch` (issued→sent), `acknowledge` (sent→acknowledged), `confirm` (acknowledged→confirmed), `fail`.

**Ключові поля:**

| Поле | Тип | Опис |
|------|-----|------|
| `command_payload` | text | Скалярна дія `ACTION` **без двокрапки** (`ALLOWED_PAYLOAD_FORMAT`; вокабуляр — доменний за `device_type`, [`03_02 §6`](03_02_Queen_Gateway_Firmware)) — **НЕ** jsonb: дротова форма `CMD:<payload>:<duration>:<actuator_id>:<token>` тримається на скалярності. Форму `ACTION:value` знято (FW.60): читача в `value` не було (`duration_seconds` — окрема колонка), а двокрапка в payload зсувала Королеві поле токена, тож echo `?cmd=` не знаходив `idempotency_token` і виконана команда по TTL ставала `failed`. Дві лінії: Rails не пропускає двокрапку, Королева ключує токен на ОСТАННІЙ двокрапці (`firmware/queen/cmd_token.h`) |
| `idempotency_token` | uuid | Захист від дублів; Королева дедуплікує за ним ([`03_02 §6`](03_02_Queen_Gateway_Firmware)) |
| `duration_seconds` | integer | Тривалість дії (safety envelope, ≤ `actuator.max_active_duration_s`) |
| `sent_at` | datetime | Мітка `dispatch` — момент видачі в downlink |
| `executed_at` | datetime | Мітка `acknowledge` — момент, з якого дія вважається початою (колонка UI «Started») |
| `completed_at` | datetime | Мітка `confirm` — закриття наказу |
| `expires_at` | datetime | Термін придатності (TTL); команда від контролера його НЕ отримує |
| `priority` | enum | Рівень пріоритету |

**Методи:** `window_start_at`, `estimated_completion_at`, `expired?`, `force_close_unpersistable!` (термінальний стан повз валідацію для рядка, що її вже не проходить — стелю актуатора знизили після луни або доки наказ чекав мертвої Королеви; `update_columns` + ручний слід ARCH.57), `dispatch_to_edge!`, `cancel_pending_for_actuator!`.

---

## 👤 5. Люди та Організації

### `Organization` — Власник Лісових Активів

**Включає:** `Auditable` (ротація епохи стрімів = привілейована дія, [ARCH.57]); `EthAddressValidatable` знято зрізом W1 разом з адресою організації

**Асоціації:**

| Зв'язок | Тип | Опис |
|---------|-----|------|
| `users` | `has_many, restrict_with_error` | Захист аудит-логів |
| `clusters` | `has_many, dependent: :restrict_with_error` | Лісові масиви. Організація з кластерами не видаляється: відмова, а не каскад [ARCH.76] |
| `trees` | `has_many, through: :clusters` | Всі дерева |
| ⚫ *знято* | — | `wallets` (`has_many, dependent: :nullify` — пряма магістраль без 4-рівневого JOIN) — знято зрізом W1 разом із моделлю `Wallet` (§6) |
| `ews_alerts` | `has_many, through: :clusters` | Тривоги всіх кластерів (через `under_threat?`) |
| `audit_logs` | `has_many, dependent: :restrict_with_error` | Незмінний аудит — журнал переживає Org [ARCH.57] |
| `logo` | `has_one_attached` | Active Storage — **≤ 5 МБ і не порожнє, JPEG/PNG/WebP** [SEC.27]; перелік — `LOGO_CONTENT_TYPES`, його ж читає `accept` форми налаштувань. Єдине вкладення дерева з живим upload-шляхом (`settings_controller` кладе `:logo` у `permit`), тож валідація тут межа довіри, не гігієна. SVG свідомо поза allow-list: Rails віддає його `attachment`, а не inline (`content_types_to_serve_as_binary`), але список тримається растровим. Назовні логотип не віддається: сторінка й JSON налаштувань показують лише імʼя файла |

**Ключові поля:**

| Поле | Тип | Опис |
|------|-----|------|
| `name` | string | Унікальна назва, ≤ 120 символів: при перемиканні вона їде в cookie сесії (межа 4 КБ) |
| `billing_email` | string | Нормалізований (lowercase) |
| ⚫ *знято* | `crypto_public_address` (+ унікальний індекс) і `hadron_kyc_status` — адреса бенефіціара custodial-мінту та її KYC, ⚫ знято зрізом W1 (DOC-T.131, 2026-12-04) (Q1: читав лише мінт) |
| `data_region` | string | `eu-west / eu-central / us-east / us-west / ap-southeast` (GDPR sharding) |
| `ai_sensitivity` | decimal | Чутливість AI (0..1) |
| `locale` | string | [I18N.1] Мова, якою організація отримує **пошту** (`AlertMailer` → `billing_email`). Не дубль `users.locale`: за цією скринькою може не стояти жоден User. `nil` = «не обрано» → базова локаль; валідація деривує перелік з `available_locales` ([`04_04 §12.8`](04_04_Phlex_UI_and_Tailwind)) |
| `stream_epoch` | integer | [SEC.25 Ф3] Покоління імен Turbo-стрімів (`..._org_{id}_e{epoch}`), default 1, NOT NULL. Єдиний механізм відкликання виданого capability-токена: підпис детермінований і без TTL, тож знецінити збережене імʼя можна лише **покинувши адресу**. Важіль — `#rotate_stream_epoch!` (bump → tombstone у стару адресу → слід ARCH.57); стелі й чому `:map` не гаситься — [`04_04 §8.1`](04_04_Phlex_UI_and_Tailwind) |

**Ключові методи:**

| Метод | Опис |
|-------|------|
| `health_coverage` | [ARCH.84] One-Home `Cluster.health_coverage(clusters)` — середнє **разом із покриттям** |
| `total_clusters` | `clusters.size` — **не `.count`**, див. нижче |
| `cached_trees_count` | Дерева під моніторингом: сума лічильників `clusters.active_trees_count` — без COUNT і власного кешу. Знятих і загиблих не лічить, тож картка звіту сходиться з рядками кластерів і дашбордом |
| `cached_unresolved_alert_count` ⊕ `expire_unresolved_alert_count` | Число для бейджа тривог [UI.11]: кеш без строку, гасить його запис тривоги (`EwsAlert` after_commit) новим поколінням ключа — сторінка, що порахувала до тривоги, а записала після, лягає під мертвий ключ |
| `under_threat?` | `ews_alerts.unresolved.critical.exists?` |
| `rotate_stream_epoch!` | [SEC.25 Ф3] Відкликати всі видані імена стрімів організації: bump `stream_epoch` → tombstone у покинуту адресу → слід ARCH.57. Кличуть двоє: перенесення людини в іншу організацію (`User`; чому — [`04_03 §1.2`](04_03_REST_API_v1_Reference)) і рука оператора на підозру злиття (рецепт — [`06_04 §5.9`](06_04_Secrets_Checklist)). Перемикання контексту — свідомо ні |
| `broadcast_stream_tombstone!(epoch)` | Повторно штовхнути минулу епоху на перезавантаження — **штатна** дія, не crash-recovery: tombstone доїжджає лише до підключених у ту мить сокетів ([`04_04 §8.1`](04_04_Phlex_UI_and_Tailwind)) |

🔴 **Форма агрегату тут не стиль, а вибір між двома різними правильними відповідями — і критерій ОДИН: чи метод кличуть у ЦИКЛІ.** `.count` і `sum(:колонка)` шлють SQL **завжди**, навіть коли асоціація вже завантажена через `includes` — тобто в колекційному рендері дбайливий preload поруч із ними лише додає запит, і виглядає це як турбота. Саме так `Organizations::Index` тримав два SQL-агрегати на РЯДОК ([`00_07`](00_07_Action_Plan_Tracker) N+1-пункт): `total_clusters`/`total_contracted` рендеряться з `OrganizationBlueprint view: :index` у циклі, тому переведені на `.size` і блокову `sum`, які беруть завантажений масив [⊕ 2026-12-21: `total_contracted` знято з договором NaaS, ARCH.123 — правило лишається для `total_clusters`]. ⚠️ **Сусіди в таблиці навмисно НЕ переведені, і «уніфікувати» їх — регресія:** `health_coverage` і `cached_trees_count` (⊕ і до зрізу W1 — `total_carbon_points`) кличуть лише в однозаписових контекстах (`reports_controller`, `organizations_controller#show`), де SQL-агрегат дешевший за завантаження всіх рядків. Тож перед зміною форми питай не «яка гарніша», а **де цей метод стоїть — у рядку списку чи на сторінці одного запису**. 🔴 І знай, чому дефект прожив: спека реєстру мала у фікстурі рівно ОДНУ організацію, а клас «на рядок» потребує N≥2, тож Prosopite не міг спрацювати за побудовою ([`04_06 §B.2`](04_06_Testing_Guide_and_Coverage) BP 21).

---

### `User` — Суб'єкт Системи

**Включає:** `HasArgon2Password`, `Auditable` ([ARCH.57] нова роль → `user_role_changed` chain-only — model-layer ловить і console-шлях, role-контролера не існує; ⊕ [2026-12-25] нова організація → по рядку в журнал старої, `user_left_organization`, і нової, `user_joined_organization`, без номера другої: чужого тенанта в журналі не буває [SEC.36]; стирання має власний рядок). З тієї ж причини на моделі стоять і решта хуків: новий пароль рве відкриті вебсокети всіх входів людини (`Session#close_sockets`); перенесення в іншу організацію чи втрата `super_admin` гасить самі входи, а перенесення ще й рухає епоху стрімів старої організації ([`04_03 §1.2`](04_03_REST_API_v1_Reference)); тривоги, яких людина вести більше не може, вертаються нічиїми (§7). Журнал між ними останній: він іде через Redis (концерн `Auditable`, §7)

**Ролі (RBAC):**

| Роль | Рівень доступу | Опис |
|------|---------------|------|
| `subscriber(0)` | `:read_only` | Лише власні ресурси |
| `forester(1)` | `:field` | Польовий доступ в межах org |
| `admin(2)` | `:organization` | Повний доступ в межах org |
| `super_admin(3)` | `:system` | Повний доступ до платформи |

**Токени (Rails 8 `generates_token_for`):**

| Токен | TTL | Прив'язка до |
|-------|-----|-------------|
| `password_reset` | 15 хв | `password_salt.last(10)` |
| `api_access` | 30 днів | `password_salt.last(10)` (згорає при зміні пароля й увімкненні 2FA) |
| `m2m_access` | 30 днів | `password_salt.last(10)` + `organization_id` (машинний, [`04_03 §1.4`](04_03_REST_API_v1_Reference); згорає ще й тоді, коли людина, на якій стоїть, переходить в іншу організацію) |

**Ключові поля:**

| Поле | Тип | Опис |
|------|-----|------|
| `email_address` | string | Нормалізований (lowercase + strip) |
| `password_digest` | string | Argon2id хеш |
| `role` | enum | subscriber/forester/admin/super_admin |
| `first_name` / `last_name` | string | ПІБ — PII. **[SEC.18]** Обидва (+ `recovery_codes`) скрабляться з логів через `filter_parameters` (`config/initializers/filter_parameter_logging.rb`; Sentry реюзить той самий список); schema-parity гейт `spec/initializers/filter_parameter_logging_spec.rb` — кожна нова string/text-колонка `users`/`organizations` мусить бути класифікована: filtered-PII або явний allow-list |
| `otp_required_for_login` | boolean | ✅ **[S6.21] МЕХАНІЗМ з 2026-08-20:** шлях входу ЧИТАЄ прапорець — `sessions#create` на `mfa_enabled?` кладе pending-мітку (TTL 5 хв) і шле на `/login/mfa` (`MfaChallengesController`), сесія не існує до TOTP/recovery. Піднімається ЛИШЕ setup-флоу (`MfaSetupsController`: провижн → QR → пароль + verify свіжого коду + rotation recovery-набору); toggle-enable шле туди (409 `mfa_setup_required`), disable тримає step-up. Наскрізний носій — `spec/requests/api/v1/mfa_flow_spec.rb` (анти-replay · одноразовість recovery · TTL) |
| `otp_secret` | string | **[S6.21]** TOTP-секрет (RFC 6238) — AR-encrypted (прецедент `hardware_keys`, SEC.22); ротується кожним стартом setup-флоу до активації |
| `otp_last_used_at` | datetime | **[S6.21]** Мітка останнього успішного TOTP — ROTP `after:` відкидає replay того самого коду всередині 30-с вікна |
| `recovery_codes` | text | JSON масив 10 одноразових кодів — AR-encrypted, як `otp_secret`: код відчиняє ті самі двері (з 2026-12-28; старі відкриті набори анульовано міграцією) |
| `audit_pii_key` | string | **[SEC.18 форма B — crypto-shredding, ⚖️ founder 2026-11-04]** Ключ AES-256 субʼєкта, яким `AuditLog` печатає його `ip_address`/`user_agent` ДО хешу ланцюга. AR-encrypted (прецедент `otp_secret`); народжується ЛИНИВО (`audit_pii_key!` — умовний `UPDATE … WHERE IS NULL`, гонку програє другий і бере ключ переможця), тож без ip/ua-сліду ключа немає. Знищення — `Gdpr::AnonymizeUserService` = стирання ip/ua з журналу без переписування рядків |
| `push_token` | string | Токен пристрою для FCM-доставки. ⛔ **Ратифікована відмова [ARCH.60]: multi-device таблиці device-token НЕ будувати** — singleton-колонки достатньо, бо FCM-клієнта до Phase-2-app фізично немає, і таблиця під нуль пристроїв є структурою під уявний попит. ⚠️ Транспорту НЕ МАЄ: `DeliveryChannels.available?(:push)` віддає жорсткий `false`, адаптера в дереві немає — поле збирається під канал, який ще не збудовано ([`ARCH.108`](00_07_Action_Plan_Tracker)). ⚫ Сусідні поля каналів знято разом із самими каналами: `phone_number` (⚖️ ARCH.78 2026-08-20, SMS) і `telegram_chat_id` (⚖️ [`ARCH.60`](00_07_Action_Plan_Tracker) 2026-09-06) — обидва за одним критерієм «поле без каналу є PII без цілі processing», і те, що `push_token` йому теж відповідає, **ВИРІШЕНО ⚖️ founder 2026-09-06 — але НЕ зняттям колонки**: знято ПОВЕРХНЮ ЗБОРУ (форма · екшен `update_settings` · маршрут `PATCH`), а колонка лишилась, бо канал не відкинуто, а відкладено до мобільного клієнта ([`ARCH.108`](00_07_Action_Plan_Tracker)). 🔴 Чому не самий `permit`: `notification_params` ніс РІВНО ОДИН ключ, тож зняття поля лишило б `permit()` порожнім, а `update({})` повертає `true` — «збережено» без збереження. **Отже читання стану лишилось, збір припинився, а майбутня нога нічого не втратила.** |
| `locale` | string | [I18N.1/I18N.3] Persisted мовна вподоба — джерело для ОБОХ контурів: **веб** (третій щабель резолву, [`04_04 §12.4`](04_04_Phlex_UI_and_Tailwind) — те, що переживає зміну пристрою й чистку cookie) та **пошта** (Sidekiq, куди cookie не доїжджає). Пишеться при явному виборі в перемикачі (`LocalesController`, guard дзеркалить [SEC.16]); `nil` = «не обрано» → наступний щабель |
| `last_seen_at` | datetime | Оновлюється через Session |

**Системний бот:** `User.oracle_executioner` — `oracle.executioner@system.silkennet.com` (super_admin без org). Використовується для автоматичних операцій системи.

**Ключові методи:** `access_level`, `forest_commander?`, `full_name` (без імені — адреса, тож лише для своєї організації), `name_for(організація-власник)` (чужому й стертому без імені — `nil`), `release_alerts!` (активні тривоги, взяті людиною, — знову нічиї, §7), `touch_visit!`, `mfa_enabled?`, `consume_recovery_code!`, `generate_recovery_codes!`.

---

### `Session` — Вхід

**Асоціації:** `belongs_to :user`

**Рядок і Є входом** [SEC.16, 2026-12-24]: cookie несе лише його id, і всі двері питають `Session.from_cookie` ([`04_03 §1.2`](04_03_REST_API_v1_Reference)). Знищений рядок гасить вхід на наступному запиті й одразу рве його вебсокети (`after_destroy_commit :close_sockets`). 🔴 Наслідок для майбутнього строку зберігання: вік рядка ≠ бездіяльність (жоден запит `updated_at` не рухає), тож прибирання «старих» рядків було б виходом тому, хто щойно працює.

**Ключові поля:** `ip_address`, `user_agent`, `updated_at` (оновлюється `after_touch`).

**Методи:** `Session.from_cookie(data)`, `close_sockets`, `mobile_app?` (regex `SilkenNetMobile` — ⚠️ **заготовка без контракту**: нуль прод-викликачів, а UA-рядок мусить збігтися з оболонкою, форма якої ще не обрана — [`00_07`](00_07_Action_Plan_Tracker) UI.18), `touch_activity!`.

**Scopes:** `stale` (> 30 днів), `active_in_field` (foresters за 24 год).

---

### `Current` — Контекст Виконавця Запиту [SEC.25 Ф2]

**Не AR-модель** — `ActiveSupport::CurrentAttributes` (живе в `app/models/`, звідси й місце
в цьому реєстрі). Per-request, скидається Rails-екзекутором між запитами; поза HTTP
(Sidekiq) не виставляється взагалі.

| Атрибут | Опис |
|---------|------|
| `acting_organization_id` | Організація, в контексті якої виконується запит |
| `home_organization_id` | Власна організація виконавця (колонка `users.organization_id`) |

**Ключовий метод:** `switched_context?` — істина, коли super_admin працює в чужій
організації. Споживачів два, бо шляхів у журнал два: `Auditable#record_audit_trail!`
(через чергу — у воркері `Current` порожній) і `AuditLog#mark_acting_context` (синхронний
рядок, перед хешем, і лише в журнал тієї самої організації: під час перемикання `Current`
ще тримає попередню). Обидва за цією ознакою дописують у `metadata` мітку `acting_organization_id` (⊕ без `actor_home_organization_id` з 2026-11-04 — id чужого тенанта в незмінному ланцюгу цільової організації, ⚖️ SEC.36; мітку «прийшов ззовні» несе сама присутність `acting_organization_id`).
Без неї організація бачила б наслідок привілейованої дії (OTA-деплой, команда
актуатору, зміна налаштувань) без сліду, що виконавець прийшов ззовні — сам факт
перемикання лежить окремим записом, і зшивати їх довелося б руками по часу.

🔴 **Чого сюди класти НЕ можна — і це головне про цей клас.** Тут немає й не повинно
бути організації як **джерела скоупу**. Скоуп даних живе в
`Api::V1::BaseController#acting_organization` і доїжджає до Pundit явним `UserContext`,
тобто передається аргументом. Амбієнтна організація була б доступна і в моделі, і в
воркері, і всередині `Turbo::StreamsChannel.broadcast_*` — а там діє ПРОТИЛЕЖНЕ
правило: броадкаст іде в організацію **власника ресурсу** (`cluster.organization_id`),
не глядача. Один `Current.organization` у продюсері — і оновлення чужої організації
поїхали б у стрім того, хто щойно перемкнув контекст. Тому тут лише id, лише для сліду.

---

## 💰 6. Економічний Рівень

> ⚫ **`Wallet`, `BlockchainTransaction`, `TelemetryArchiveBatch` — знято зрізом W1 2026-12-04** (⚖️ «П4 — W1», Q1 «одною міграцією» + Q2 «гаманець геть», [`01_03 §4`](01_03_Node_Rulings); [`00_07`](00_07_Action_Plan_Tracker) DOC-T.131): моделі, таблиці `wallets` (з CHECK `wallets_balance_invariants`), `blockchain_transactions` (RANGE-партиційована: батьківська + `_default` + `y2026m08…m11`) і `telemetry_archive_batches` — однією міграцією `RemoveW1MintData` разом із Polygon-мінтом SCC, зарахуванням балів у гаманець (відро E.64) і архів-батчем грошового lineage. Бали кадру лишаються в `telemetry_logs.growth_points`, у листі якоря v2 і в добових інсайтах (Б4). Висячі рядки `audit_logs` з `auditable_type = 'BlockchainTransaction'` лишаються (ланцюг хешів), їх ніхто не вантажить. Тіла секцій — тег `pre-w1-cut-2026-12-04`.

---

> ⚫ **`NaasContract` — знято разом із договором NaaS 2026-12-21** (⚖️ founder 2026-12-20, [`01_03 §4`](01_03_Node_Rulings) ⊕ «П4 — договір NaaS», Р1 «Зрізати блоком»; [`00_07`](00_07_Action_Plan_Tracker) ARCH.123): модель, таблицю `naas_contracts` (міграція `RemoveNaasContracts`), контролер `contracts`, `NaasContractPolicy`, `ContractTerminationService`, сторінки «Договори», поля API (`total_contracted` організації, збори кластера) і звіт `financial_summary` — блоком (звіт цілком — 📌 машинне, не частина присуду: ширше за дослівний текст опції («рядки CSV/PDF звіту «Total Contracted…»») — звіт мав лише ці рядки, тож без них був би порожнім; з ним пішла рента без інших споживачів). Лишаються рядки `audit_logs` з `auditable_type = 'NaasContract'` і дією `naas_contract_to_*`: тип зберігається рядком, ланцюг хешує рядок, читача `.auditable` на довільному рядку немає, а бейдж дії рендерить родину переходів далі. Тіло секції (AASM, поля, `cancellation_terms`, `terminate_early!`) — тег `pre-naas-cut-2026-12-21`.

---

> ⚫ **`ParametricInsurance` — знято зрізом W3 2026-12-02** (⚖️ «П4 — W3», [`01_03 §4`](01_03_Node_Rulings); [`00_07`](00_07_Action_Plan_Tracker) DOC-T.131): модель, таблицю `parametric_insurances` і весь страховий тракт (оракул · виплата · резервний стоп-лос) — однією міграцією `RemoveW3Insurance`. До W1 лишаються рядки `blockchain_transactions` з `sourceable_type = 'ParametricInsurance'` і енум `token_type: :usdc` (⊕ зрізом W1 пішли й вони — разом із таблицею). Тіло секції — тег `pre-w3-cut-2026-12-02`.

---

## 🚨 7. Інтелект та Аудит

### `AiInsight` — Висновок Оракула

**Призначення:** Результат роботи `InsightGeneratorService` — щоденний звіт або прогноз для Tree або Cluster.

**Асоціації:** `belongs_to :analyzable, polymorphic: true` (Tree або Cluster)

**Enum `insight_type`:**

| Значення | Int | Опис |
|----------|-----|------|
| `daily_health_summary` | 0 | Щоденний підсумок (stress_index) — РЕАЛЬНІСТЬ |
| `drought_probability` | 1 | Ймовірність посухи — ПРОГНОЗ |
| `carbon_yield_forecast` | 2 | Прогноз вуглецевого виходу — ПРОГНОЗ |
| `biodiversity_trend` | 3 | Стабільність Атрактора Лоренца — ПРОГНОЗ |

**Ключові поля:**

| Поле | Тип | Опис |
|------|-----|------|
| `insight_type` | enum | Тип висновку |
| `target_date` | date | Дата, до якої відноситься (unique per analyzable+type) |
| `stress_index` | decimal | 0.0..1.0 (ключовий показник) |
| `probability_score` | decimal, **nullable** | 0.0..100.0 (впевненість Оракула). 🔴 **[ARCH.84] Писачів НУЛЬ:** `InsightGeneratorService` створює лише `daily_health_summary`, тож прогноз-інсайт у проді не народжується взагалі, а значення приходить винятково з `db/seeds.rb`. `NULL` = «не виміряно» — окремий СТАН, і модель це вже кодує (`#confidence_level` → `:n_a`). ⛔ Читач не сміє друкувати його голим: `ForecastCard` давав «%» без числа і `style="width: %"` (невалідний CSS) — смуга тепер **не малюється взагалі**, бо будь-яка довжина є твердженням про вимір. Те саме стосується сусіда `prediction_data["yield_impact"]` — у нього писачів теж нуль |
| `reasoning` | jsonb (GIN) | Структуровані причини рішення. Два індекси: `idx_ai_insights_reasoning_gin` (JSONB GIN — containment `@>` запити) та `idx_ai_insights_reasoning_fts` (tsvector GIN — повнотекстовий пошук по `reasoning->>'description'`). ⚡ **[ARCH.84] На КЛАСТЕРНОМУ рядку несе покриття** — `measured_trees`/`total_trees` (`store_accessor`), див. ⚡ нижче. ⊕ **[SEC.18] Третій із тієї ж родини — `fraud_trees`**: скільки вузлів сектора дали фрод-телеметрію. Заведений 2026-08-27 не заради нової осі, а тому, що ця магнітуда існувала ЛИШЕ всередині відрендереного `summary`, а той несе `cluster.name` і їхав у незворотний пін; знявши прозу, число мусили підняти в структуру, інакше зняття коштувало б доказу. ⚠️ `nil` = інсайт старший за поле, **не** «фроду не було» — «не було» виражає колонка `fraud_detected` |
| `source_log_ids` | bigint[] (GIN) | ⚠️ **Не задротовано** [ARCH.102]: `attach_evidence!`, `source_logs` і `referencing_log` у моделі є, та не кличе їх ніхто, тож масив порожній. Мав нести IDs telemetry_logs, що стали джерелом висновку |
| `fraud_detected` | boolean | Прапор маніпуляції даними |
| `model_source` | string | Джерело інсайту; єдиний писач (`InsightGeneratorService`) лишає NULL — зовнішньої AI-моделі за інсайтом немає |
| `recommendation` | jsonb | ⚠️ **Не задротовано** [ARCH.102]: ключі `action_required` і `priority` оголошено (`store_accessor`), але ні писача, ні читача в них немає, тож колонка порожня. Мала нести рекомендації Оракула |
| `prediction_data` | jsonb | Структуровані прогнозні метрики (`yield_impact`, `confidence_interval`, тощо). Споживається `OracleVisions::ForecastCard` для рендеру `forecast?` карток. Окремо від `reasoning` (raw chain-of-thought) і `recommendation` (action). |
| `analyzed_date` | date | Reserve-стовпець для майбутнього партиціонування за датою аналізу. Зараз у коді не читається — канонічна дата інсайту лежить у `target_date`. Лишається у схемі як точка розширення для багатоосей партиціонування post-TRL 8 (cross-ref E.37 TimescaleDB roadmap). |
| `average_temperature` | decimal | Середня температура за аналізований день |
| `total_growth_points` | bigint | Загальні бали зростання за день |
| `summary` | text | Текстовий підсумок (human-readable); проза лишається в БД і на екрані. ⊕ [SEC.18, 2026-08-27] Доти тут стояла стеля «у публічний пін не їде» — на КЛАСТЕРНОМУ рядку речення інтерполює `cluster.name` (вільний рядок людини), тож його зняли з піна, а єдину магнітуду підняли в `reasoning.fraud_trees`; сам пін і його носій-приклад знято зрізом W5 ([`00_07`](00_07_Action_Plan_Tracker) DOC-T.131) |

**Ключові методи:** `confidence_level`, `forecast?`, `source_logs`, `attach_evidence!(log_ids)`, `insight_type_label`. ⛔ `contract_breach?` **знято** [SLASH-1]: докстрінг стверджував «використовується в Slashing Protocol» при нулі викликачів — небезпечним його робила не мертвість, а підпис.

**Класові методи:** **`AiInsight.reporting_date(now = Time.current)`** — див. ⚡ нижче. (`slash_stress_threshold` і константу порога знято зрізом W2 (2026-12-03) · тіло — тег `pre-w2-cut-2026-12-03`.)

> ⚡ **ДОБА ЗВІТУ = ОДИН ДІМ [ARCH.100].** Денний інсайт є агрегатом **UTC-доби** (`InsightGeneratorService` ріже вікно телеметрії в UTC і штампує нею `target_date`), а `for_date` шукає **точною рівністю**. Тому і писач, і КОЖЕН читач, що питає добу, беруть її з `AiInsight.reporting_date` — власних виразів не існує. ⊕ Підпис покриття на сторінці кластера доби не питає: він бере ОСТАННІЙ добовий інсайт — той, з якого пораховано `health_index`; опівночі UTC доба звіту вже нова, а колонка до нічного проходу ще вчорашня. ⚠️ Доти якорів було два: чотири копії `Time.current.utc.to_date - 1` і `Cluster#local_yesterday` («вчора» в поясі орендаря) дефолтом у шести вердикт-несучих сайтах. Для будь-якого поясу західніше **UTC−2** (уся Америка від Сан-Паулу) о 02:00 UTC ці дати не збігаються **ніколи**, тож нічний крон читав порожню добу — і одна вигадана порожнеча роз'їжджалась чотирма вироками протилежного знаку: `health_index = 1.0` («ідеально здоровий») · `:blackout` → Field Audit + невиплачена Celo-винагорода · страховий no-data → Field Audit · `:frozen` на слешингу. ✅ **ПРИСУД власника 2026-08-14: доба звіту ГЛОБАЛЬНА, пер-орендарський агрегатор ВІДХИЛЕНО** — і це вже не «доти», а рішення. Підстава — критерій місії «**відтворювано**» ([`00_01 §1.1`](00_01_Vision_Mission_and_Roadmap)): аудитор, що перераховує вікно, мусить дістати той самий результат, а пер-орендарська доба зробила б агрегат залежним від **мутабельного налаштування** на грошовому шляху (пороги слешингу, Celo-винагороди — ⊕ Celo знято зрізом W5) — «денна» цифра дерева мінялася б від редагування таймзони організації. ⚠️ Ціна прийнята явно, не замовчана: UTC-доба для UTC−4 справді ріже локальний вечір навпіл — це властивість МЕТОДУ вимірювання, і саме тому вона оголошена тут, а не виведена читачем. `clusters.environmental_settings["timezone"]` **лишається** — периметр перевірено грепом, його єдиний споживач це картка кластера, тобто чесний факт ПРО кластер, а не вхід арбітражу. ⊕ [SEC.37, 2026-10-25] Зона переїхала в колонку `clusters.time_zone` і дістала другого споживача — момент візиту лісника; вхід добового арбітражу вона так само не годує. Носій єдиності — `spec/quality/reporting_date_home_spec.rb` (mutation-verified обома формами).

> ⚡ **КЛАСТЕРНИЙ РЯДОК НЕСЕ СВОЄ ПОКРИТТЯ [ARCH.84].** `stress_index` кластера — це СЕРЕДНЄ по деревах, що вийшли в ефір за добу, тож він правдивий про них і **німий про решту**. Доти дискримінатор існував лише в ПРОЗІ `summary` («Оброблено N вузлів»), а всі три машинні читачі — `Cluster#recalculate_health_index!` (звідти в комерційний `backing_asset.cluster_health`), `Celo::CommunityRewardService` (реальна виплата) і `Filecoin::ArchiveService` (незмінний IPFS-доказ; обидва зняті зрізом W5) — бачили однакове: виміряно рантаймом, кластер із **1 із 5** дерев і кластер із **5 із 5** дали ідентичний `stress_index`, ідентичний `health_index = 1.0` і ідентичне `health_coverage(measured: 1, total: 1)`. Тому писач кладе в `reasoning` пару **`measured_trees`** (`.distinct` по деревах) і **`total_trees`** (живий `COUNT` по `trees.active`, не денормалізований `active_trees_count`: рядок годує показ і доказ, а лічильник тримають колбеки, які `update_all` обходить). Читає її `Clusters::Show` через `measurement_coverage` (мовчить на повному покритті); пін `Filecoin::ArchiveService`, що читав її теж, знято зрізом W5. ⚠️ **Популяція середнього — `trees.active`**, як у всіх трьох денних читачів: доти писач брав `cluster.trees` цілком, тож інсайт мертвого дерева входив у середнє живого лісу — те саме «кладовище розбавляло», що ⚖️ 2026-07-30 зняв на слешинг-шляху. ⛔ Стеля: `average(:stress_index)` усереднює РЯДКИ, а `measured_trees` рахує ДЕРЕВА; розійтись вони могли б лише на дублікаті одного дерева за добу (unique-індекс його легалізує через nullable `model_source`), але такий рядок до підрахунку не доживає — `InsightGeneratorService#perform` починається з тотального `delete_all` по добі. Тригер перегляду обох — перший писач денного інсайту поза цим сервісом. ⚠️ На TREE-рядку пара `nil` за побудовою: дерево не агрегат. ⚖️ **[E.64 (Б), 2026-10-10] Середнє рахується лише тоді, коли стрес виміряно в КОЖНОГО свідка, інакше `stress_index` кластера — `nil`:** пара `measured_trees`/`total_trees` рахує свідків (дерева з інсайтом), і число поруч мусить описувати ту саму множину — `avg.to_f` робив би з NULL-стресу виміряний нуль; без прямого сигналу так стоїть КОЖЕН кластер, тож `Clusters::Show` друкує покриття лише під числом, а під «не виміряно» — ні ([`05_05 §7`](05_05_Slashing_and_Risk_Policy)).

**Scopes:** `highly_probable`, `upcoming`, `stress_training_set`, `for_date(date)`, `for_organization(org)`, `fraudulent`, `referencing_log(log_id)`, `search_reasoning(query)` — повнотекстовий пошук у `reasoning->>'description'` через `plainto_tsquery('simple', ...)` з використанням tsvector GIN-індексу `idx_ai_insights_reasoning_fts`.

---

### `EwsAlert` — Тривога Раннього Попередження

**Включає:** `AASM`

**Асоціації:**
- `belongs_to :cluster` (optional)
- `belongs_to :tree` (optional)
- `belongs_to :resolver, class_name: "User"` via `resolved_by` (optional)
- `belongs_to :assignee, class_name: "User"` via `assigned_to_id` (optional) — **[E.20]** «хто зараз на гачку» ⊥ `resolver` («хто закрив»): дві РІЗНІ ролі в часі

**Enums:**

| Enum | Значення |
|------|----------|
| `status` | `active(0) / resolved(1) / ignored(2)` |
| `severity` | `low(0) / medium(1) / critical(2)` |
| `alert_type` | `severe_drought(0) / fire_detected(3) / system_fault(5) / entropy_anomaly(6) / field_audit(7) / queen_offline(8) / queen_uplink_lost(9) / chainsaw_detected(10) / firmware_fault(11) / firmware_reverted(12) / firmware_canary_trip(13) / actuator_stuck(14) / emergency_response_undeliverable(15) / comms_fault(17) / hardware_fault(18) / telemetry_divergence(19)` (prefix: true) — 🔴 **`comms_fault(17)` [SLASH-1, 2026-09-04] вирізано з кошика `system_fault`, і підстава тут НОВА проти трьох попередніх виносів:** ті (`actuator_stuck` · `emergency_response_undeliverable`) вирізали, бо винуватцем була ПЛАТФОРМА; цей — бо винуватця встановити НЕМОЖЛИВО (пускач = сатурований лічильник провалених flush-розмов Королеви, який не розрізняє, чий бік упав — наш CoAP чи бекхол оператора). Тобто дискримінатор «ХТО ПОРОДИВ» має третю відповідь, НЕВІДОМО, і тип несе її чесно, а не приписує залізу шлюза. ⚠️ Тип виводиться з `message_key` у ВОРКЕРІ (`ALERT_TYPE_BY_MESSAGE_KEY`), бо клас атрибуції несе `alert_type`, а не ключ; дедуп теж по ТИПУ, інакше стоячий `system_fault` іншого предмета глушив би рівно ту подію, задля видимості якої тип і вирізали. ⚖️ **ФОРМА решти розколу ратифікована 2026-09-04: один тип на КЛАС АТРИБУЦІЇ, не на подію** — `comms_fault(17)` забирає канальну родину (деградований uplink · слабкий CSQ — канон [`00_04 §2`](00_04_Nature_as_a_Service_Contracts) уже ратифікував, що «карати лісника за збитий шлюз = false slash»), `hardware_fault(18)` — залізну (`power_loss` · `gateway_overheat` · `gateway_freezing` · `gateway_hardware_fault` · `actuator_fault*`; ⊕ 2026-10-10: `power_loss` писача не має — його єдиним досяжним пускачем був нуль відмови АЦП, FW.50), а подію далі розрізняє `message_key`. Тип-на-ключ дав би стільки ж дискримінації дорожче. ✅ **ТРЕТІЙ розкол — `telemetry_divergence(19)`, DCI-розбіжність device-Z ⊥ server-Z (код 2026-09-04, канонізовано 2026-09-06):** підставу дав САМ канон, не новий аналіз — [`05_05 §6`](05_05_Slashing_and_Risk_Policy) називає дві причини divergence (whole-block replay = атакер · розбіжність версій прошивки після OTA = НАША) і виносить вердикт «самостійна divergence → категорія C (заморозка + peer-review), а НЕ автоматичний burn» [⊕ 2026-12-03: категорії й вирок знято зрізом W2; у [`05_05 §6`](05_05_Slashing_and_Risk_Policy) лишилось «розбіжність — сигнал для людини, не вирок»]. Отже це не поломка заліза й не сигнал зв'язку, а виїзд лісника DCI-розбіжності не лікує — лік є РОЗСЛІДУВАННЯМ, як у `firmware_fault`. ⚠️ **Імʼя типу навмисно описує СПОСТЕРЕЖЕННЯ, а не вердикт** — канон відмовляє divergence у статусі доведеного шахрайства, тож `fraud_*` у типі стверджував би те, що §6 заперечує; `message_key` теж описує спостереження: `telemetry_divergence_detected` (⚖️ [SLASH-1], делеговано 2026-09-22 — ключ клієнт-видимий через API, а текст друкував «ФРОД» на операторському екрані). ⛔ Legacy-ключ `fraud_telemetry_detected` лишається в локалях із тим самим чесним текстом і без писача: рендер читає `message_key` з ДАНИХ, тож історичні рядки без нього впали б на `humanize`-фолбек — знову «Fraud telemetry detected» (пін — `alert_dispatch_service_spec`). Метрика `silkennet_telemetry_fraud_detected_total` сюди не належить — її інкрементує шлях ВІДХИЛЕННЯ пакетів у `TelemetryUnpackerService`, спільне лише слово. ⚠️ `hardware_decay` свідомо лишено в `system_fault`. 🔴 **І кожен розкол мусить починатися з питання «хто ще читає цей токен НЕ за тим призначенням»:** перший тихо звузив `Gateway#system_fault?` (ops-вісь «чи їхати патрульному» ⊥ вісь атрибуції), тож заведено One-Home `EwsAlert::GATEWAY_FAULT_TYPES` — новий тип додається туди ТИМ САМИМ комітом. — ⛔ **цілі `1`, `2`, `4` і `16` зарезервовані, не вільні** (`2` і `16` — W2: `vandalism_breach` і `slash_dispatch_failed` знято зрізом W2 (2026-12-03) · тіло — тег `pre-w2-cut-2026-12-03`): enum-значення лягає в колонку, тож переприсвоєння мовчки перейменувало б історичні рядки; вердиктів «комахи»/«сейсміки» немає, бо немає вимірювача — класу «комаха» в TinyML не існує ([`03_03 §4.2`](03_03_TinyML_Acoustic_Inference)), сейсмічного каналу теж [ARCH.102]; `field_audit` = аудит на місці (причина невизначена: no-data blackout), свідомо окремий від `system_fault` (поломка заліза/зв'язку), щоб не конфлатити дедуп (gap-D) ([SLASH-1](00_07_Action_Plan_Tracker)); `queen_offline(8)`/`queen_uplink_lost(9)` = дзеркальна пара gateway-health (Rails помітив тишу / Королева кричить через Helium — ARCH.54/34); ⛔ **`chainsaw_detected(10)` — ІСТОРИЧНИЙ з 2026-09-29 (HW.30):** писача немає — гілку знято разом із пʼєзо: panic-кадр `AlertDispatchService` лише логує, а anomaly-кадр алерту не піднімає (Z-похідний вердикт забороняє E.64). Значення 10 не звільняти: архівні рядки рендеряться через `alerts.messages.chainsaw_detected*` (прецедент `entropy_anomaly` нижче); можливий майбутній писач — прилад ділянки [`00_07`](00_07_Action_Plan_Tracker) HW.52; `firmware_fault(11)` = софт-збій прошивки (wire `vm_error`: mruby-crash/OOM/unprovisioned — vendor-attributable ops-тріаж, радіо живе); `actuator_stuck(14)` = [ARCH.58] Rails загубив слід ВЛАСНОЇ команди (актуатор числиться active понад вікно наказу) — vendor-attributable, як `firmware_fault`; носій свідомо ВЛАСНИЙ, бо `system_fault` приписав би наш збій залізу, а cluster-level `field_audit` осліпив би per-tree dead-man switch ([`06_08 §1.3`](06_08_Resilience_and_Failover_Policy)); машинного resolve не має — фізичний стан пристрою невідомий; `emergency_response_undeliverable(15)` = [ARCH.75] аварійну фізичну відповідь **не відправлено** (або відправлено без гарантії вчасної доставки) — єдиний тип, що свідчить про НЕ-дію чи її ризик: відмовлених команд не створено взагалі, замість невалідних рядків, які доти лягали мовчки й не вміли навіть померти; при каденсі, довшому за вікно релевантності, наказ записано best-effort, а алерт попереджає одразу після запису й по кожній тривозі окремо [FW.64 ⚖️ 2026-09-27]; шлюз на обслуговуванні [ARCH.75 ⚖️ 2026-09-27], несправний [ARCH.75 ⚖️ 2026-10-24] чи мовчазний дає поактуаторну відмову. Ключі причин і осі дедупу — [`04_02 §7`](04_02_Business_Logic_and_Services): одні про КОНКРЕТНИЙ пристрій (стеля, його шлюз, каденс, доля записаного наказу) ⊥ інші про цілий крок протоколу (пристрою цього типу в кластері не встановлювали АБО жоден зі встановлених не придатний АБО вікно кроку минуло до обробки кадру). ⚠️ Друга вісь свідомо не колапсує в «немає інструментів»: «залізо не купили» і «залізо є, але недосяжне» — різні дії людини, і згортання їх в одне повідомлення приписувало б операторові власну недоробку платформи; класифікація дзеркалить `actuator_stuck` (vendor-attributable): тип свідчить про НАШУ не-дію, не про поломку заліза; ⛔ **`entropy_anomaly(6)` — ІСТОРИЧНИЙ з 2026-09-05:** писача (`ClusterEntropyAnalyzerWorker`) знято, значення лишається ЛИШЕ щоб архівні рядки рендерились (`EwsAlert#message` є РЕНДЕРОМ, локаль-ключ `entropy_pre_stress` живий із тієї ж підстави) — **не брати його під новий кластерний детектор**; вимір, що вбив підставу, стоїть над самим значенням у `app/models/ews_alert.rb` і в [`06_03 §2.6`](06_03_Prometheus_Observability) |

**AASM:** `mark_resolved`, `ignore`, `reopen` (resolved/ignored→active; знімає `resolved_at` і `resolved_by`, бо свіпи тиші читають їх як відповідь людини, а слід лишає в `resolution_log`; єдиний викликач — `EcosystemHealingWorker`, [`04_02 §11`](04_02_Business_Logic_and_Services)).

**Ключові поля:**

| Поле | Тип | Опис |
|------|-----|------|
| `severity` | enum | `low(0) / medium(1) / critical(2)` |
| `message_key` | string | **Який саме інцидент** — ключ у `alerts.messages.*` (усі локалі). Проза НЕ зберігається: алерт народжується у воркері, де локалі глядача не існує, тож готовий рядок замерзав би однією мовою назавжди |
| `message_params` | jsonb | **Виміряні значення** для інтерполяції (`did`, `voltage_mv`, `temperature_c`, `acoustic_events`, `z_value`, …) — те, що від мови не залежить. ⊕ **Enum-параметр теж їде СИРИМ** (`token_type`), а мітку збирає читач у момент показу: `PARAM_LABEL_RESOLVERS` конвертує named-параметри через label-дім (резолвер `token_type` знято зрізом W1 разом із мінтом) в обох читачах — `#message` і `#resolution_texts` (⚖️ 2026-08-20; готова мітка в JSONB заморозила б локаль продюсера). Момент — під ключем `*_at`: UTC ISO 8601, а `reported_at` від Helium — мілісекунди епохи; читач знає обидві форми й друкує в зоні ділянки [SEC.37]. ⊕ Не для тексту — `returned_at` і `cluster_heard_at` на comms-тривозі, яку закрила людина (`EwsAlert.silence_ended!`): кінець мовчанки дописує повернення Королеви або перший голос глухого кластера, читає сторож тиші дерев ([`06_08 §1.3`](06_08_Resilience_and_Failover_Policy)) |
| ~~`message`~~ | — | **Колонки НЕМА**. `EwsAlert#message` — це МЕТОД-рендер: `I18n.t("alerts.messages.<key>", **params, default: key.humanize)`. Fail-open на невідомий ключ, `nil` за порожнього. Присутність несе валідація на `message_key` — не на `message`, інакше кожен `save` гнав би I18n-лукап заради того самого висновку |
| `resolved_at` | datetime | Час вирішення |
| `announced_at` | datetime, nullable | **[UI.22]** Мить, коли про тривогу СКАЗАЛИ, — заповнена лише тоді, коли це не народження рядка: новий вогонь у рядку незакритої старої. Порожня — чинний `created_at` (метод `announced_at` нижче). Індекс `index_ews_alerts_on_announced_at` стоїть на виразі `COALESCE(announced_at, created_at)`, рівно тому, яким сортує `latest_first`; доти мить жила текстом у `message_params`, і стрічка сортувала всю історію заради трьох рядків |
| `assigned_to_id` | bigint, FK→users, nullable | **[E.20]** Виконавець, що взяв тривогу. Ставить його лише `EwsAlert#claim!`, і той вимагає `status_active?`, тож приєднання ПІСЛЯ резолюції неможливе за побудовою; знімають `#release!` і новий вогонь у тому самому рядку ([`04_02 §2`](04_02_Business_Logic_and_Services)). Претензія лише на нічию (`AlreadyAssigned` → 409); відпустити може виконавець **АБО** admin+ (`NotAssignee` → 403), інакше хибний клік замикав би тривогу назавжди. ⊕ [2026-12-25] Людину, яка вести тривогу більше не може, знімає сама платформа (`User#release_alerts!`): її перенесли чи забрали `super_admin` — тоді з тривог чужих організацій, бо свої вона веде далі, — понизили до `subscriber` чи стерли акаунт. Доти колега діставав 409 на тривогу, за якою вже нікого не було. Знімається лише активна — закрита памʼятає, хто її вів. ⚠️ Стеля: тривога, яку відкрив знову виправлений запис обслуговування, вертається з тим виконавцем, якого мала; якщо людину перенесли, поки тривога була закрита, відпустить її адміністратор. ⛔ **Третього дієслова — прямого ПЕРЕХОПЛЕННЯ чужої тривоги — свідомо НЕМА** (⚖️ founder 2026-08-28): сценарій «А поїхав, їде Б» закривають наявні примітиви (`release!` дозволений і admin+, тож адмін відпускає — Б бере), а будь-яка форма односкладового перехоплення сьогодні була б здогадом про робочий процес, якого ще ніхто не проходив; тригер перегляду — перша реальна колізія в полі, не аналогія. |
| `assigned_at` | datetime, nullable | **[E.20]** Момент приєднання. Окрема колонка, а НЕ деривація з `updated_at`: різниця `assigned_at − announced_at` і є мірою «неприєднання Forester'а до інциденту в SLA» (від миті, коли про тривогу СКАЗАЛИ: за `created_at` повторний вогонь у старому рядку рахував би лісникові й місяці до нього, за `occurred_at` — нашу відмову бази), у якої доти не було референта в коді (до зрізу W2 — ще й Кат-A-сигнал слешингу, [`05_05 §2`](05_05_Slashing_and_Risk_Policy) — надгробок). 🔴 Повтор ВЛАСНОЇ претензії — no-op саме тому: `update!` зсунув би цей штамп, тобто другий клік мовчки покращував би власний SLA. ⚠️ Сам ПОРІГ SLA лишається ⚖️ — колонка робить сигнал виразним, а не вирішує його |
| `resolution_log` | jsonb, NOT NULL, default `[]` | **[I18N.1]** Масив записів закриття й повернення: машинні `{key, params, at}` ⊥ людські `{text, at}` — у БД ідентифікатор події, фраза локаллю глядача в момент показу (`resolution_texts`; контракт і ключі — рядок `resolve!` нижче). Замінив text-колонку `resolution_notes` 2026-08-20: append-проза мовами впереміш пара «ключ+параметри» виразити не могла ⚖️ Слова людини віддає лише тому, хто працює в лісі; решті — «Закрито оператором.» ([`04_03 §5.3`](04_03_REST_API_v1_Reference)) |
| `notification_pending` | boolean, NOT NULL, default `true` | **[ARCH.59 · лік 3]** «Сповіщення ще не поставлено в чергу». Знімає лише успішний `perform_async` у `dispatch_notifications!`; лишається — свіп `AlertNotificationSweepWorker` ставить сповіщення повторно. Удруге мітку ставлять новий вогонь у рядку незакритої тривоги й критична, яку відкрив знову виправлений запис. Дефолт бази `true`, а наявні на день міграції рядки дістали `false` (дефолт перемкнено другим кроком, без UPDATE даних), тож свіп не розсилає листів про давні тривоги, а запис повз колбеки (`insert_all`) для нього видимий — отже майбутній масовий писач (імпорт із давнім `created_at`) мусить писати `false` явно, інакше свіп розішле листи про весь імпорт. Частковий індекс `(created_at) WHERE notification_pending` — свіпу несе його умова, а вікно він міряє від `updated_at` |

> ⚫ `satellite_status` і `dclimate_ref` знято зрізом W3 2026-12-02 разом із супутниковим трактом (міграція `RemoveW3Insurance`). Урок `dclimate_ref` — імʼя вендора на рядку, який цілком генерували ми, тобто клас **СЛОВО** — має дім у [`05_05 §3.2`](05_05_Slashing_and_Risk_Policy).

**Унікальність:** `alert_type` унікальний в межах `[tree_id, status]` — захист від дублів; `AlertDispatchService` читає її як ДЕДУП, а не як помилку (кадр стану після тиші — no-op з поновленою тишею, [`ARCH.121`](00_07_Action_Plan_Tracker)). **[SLASH-1]** cluster-level дзеркало: частковий unique-index `(cluster_id, message_key) WHERE alert_type=field_audit AND status=active AND tree_id IS NULL` + One-Home хелпер `EwsAlert.escalate_field_audit!(cluster:, message_key:, message_params: {}, tree: nil)` (exists?-skip → nil; `RecordNotUnique`-rescue) — одна АКТИВНА ескалація на кластер **НА КОЖНУ ПРИЧИНУ** (щоденні crons при тривалій деградації плодили дубль щодоби; той самий продюсер шле той самий ключ, тож дедуплікується й далі). 🔴 **[ARCH.110, ⚖️ 2026-08-25] `message_key` у ключі — не деталь індексу, а фікс мовчазної втрати вироку:** доти ключ був `(cluster_id)`, тож продюсер, що приходив другим, діставав `nil` та INFO-лог, а виклик-сайти на `nil` не реагують за побудовою — після slash-freeze справжній cluster-wide blackout не був би записаний НІДЕ, хоч це протилежні за змістом вироки з різними діями людини. **Причини розділено оголошеним реєстром** `SILENCE_ASSERTING_KEYS` («кластера не чути»; після зрізу W2 — лише `global_blackout` [⊕ 2026-12-21: порожня — ключ знято разом із писачем, ⚖️ «П4 — договір NaaS» Р2, [`01_03 §4`](01_03_Node_Rulings); названий наступний продюсер — детектор кластера без виміряних кадрів, нога [`00_07`](00_07_Action_Plan_Tracker) SILENCE-1]) ⊥ `VERDICT_HELD_KEYS` («вердикт утримано / зовнішня перешкода»; після W2 порожня — ключі вироку слешингу пішли разом із ним, а половина лишається, щоб новий продюсер мав куди стати повз глушник); першу половину читає глушник dead-man switch'а ([`06_08 §1.3`](06_08_Resilience_and_Failover_Policy)), і повноту обох стереже `spec/quality/cluster_field_audit_key_registry_spec.rb`. ⚠️ Класифікує ПУСКАЧ, а не ім'я (приклад, що купив правило: `insurance_no_data` стояв у silence-половині, бо його єдина дорога — `router.blackout?`; ключ знято зрізом W3). **[SILENCE-1]** per-tree гілка того ж хелпера (`tree:` задано): dedup = модельна валідація + частковий unique-index `..._unique_active_per_tree` (`tree_id IS NOT NULL`) + вузький `RecordInvalid(:taken)`-rescue (другий гоночний шлях — committed-дубль ловить валідація, не index); індекси взаємовиключні → cluster-blackout ⊥ per-tree тиша співіснують. Усі creation-сайти через хелпер ([`04_02 §11`](04_02_Business_Logic_and_Services)): cluster-level продюсера немає з «П4 — договір NaaS» Р2, per-tree — `TreeStalenessSweepWorker`.

**Ключові методи:**

| Метод | Опис |
|-------|------|
| `resolve!(user:, notes:, key:, params:)` | Закрити тривогу (привʼязаних записів обслуговування НЕ чіпає — ⊕ у кінці рядка). [I18N.1] Слід закриття — запис у **`resolution_log`** (jsonb-масив): машинні викликачі дають `key:`+`params:` (у БД їде ідентифікатор події, фраза збирається локаллю ГЛЯДАЧА через `#resolution_texts`, fail-open `humanize` — той самий контракт, що `message_key`), людина — вільний `notes:` (text-запис, мова резолвера, не локалізується). Без обох — дефолтний ключ деривується від АГЕНТА (`operator_closed` ⊥ `system_closed`). Час — поле `at` самого запису. Ключі — `alerts.resolutions.*` ×4; `#log_resolution` — публічний шов для appendерів поза `resolve!` (перший такий, dClimate, знято зрізом W3 2026-12-02; сьогодні його кличуть `resolve!` і `EcosystemHealingWorker` — слід перед `reopen!`). ⊕ Замок доказу Категорії A (`CATEGORY_A_EVIDENCE_TYPES`, `closable_by?`, `EvidenceLocked`, валідація-бекстоп, 403 у `alerts#resolve`) — знято зрізом W2 (2026-12-03) · тіло — тег `pre-w2-cut-2026-12-03`: доказу, який він стеріг, більше нема чого відчиняти. ⊕ **[SEC.37, 2026-10-24] Тепер — для БУДЬ-ЯКОЇ тривоги:** `close_associated_maintenance!` знято. Запис обслуговування — факт виконаної роботи без стану, «закривати» в ньому нічого, а той `update_all` переписував нотатки лісника й `performed_at` (момент, із яким `verify` звіряє пульс), під підписом засвідчувача теж; а сюїта закріплювала це як бажану поведінку (позитивний контроль SLASH-1), у request-специ метод глушачи |

🔴 **Безкластерний алерт закривається САМ, і це не оптимізація, а єдиний можливий шлях** [ARCH.82, ⚖️ founder 2026-08-14]. `Organization has_many :ews_alerts, through: :clusters` — це INNER JOIN, тож рядок без кластера не існує на жодній орг-поверхні; `alerts#resolve` теж іде через `acting_organization!.ews_alerts`, отже людської дії над ним НЕМАЄ ні в кого, включно з super_admin. Два такі роди (`oracle_balance_low` — `Treasury::MonitorService` для грошових гаманців і `EthereumAnchorSamplerWorker` для гаманця якоря, дім алерту — `EwsAlert.oracle_balance_low!`; `mint_volume_anomaly` — `Treasury::MonitorService`; третій, `insurance_reserve_hold_*`, пішов зі зрізом W3), і без резолвера кожен їхній рядок висів би `active` вічно. ⊕ [W1] Обидва роди `Treasury::MonitorService` (баланс грошових гаманців і `mint_volume_anomaly`) знято зрізом W1 (2026-12-04) разом із мінтом — живий безкластерний рід один: `oracle_balance_low` гаманця якоря від `EthereumAnchorSamplerWorker`.

**Форма ліку — резолвер біля ПИСАЧА, у тому ж проході, що й детектор** (зразок: `TreeStalenessSweepWorker#resolve_returned_trees`). Причина спостережувана саме там: баланс відновився · обсяг повернувся під стелю. 🔴 **Ключ одужання мусить збігатися з ключем ДЕДУПУ** — для балансів це ПАРА (мережа, підписник): резолвер, що закриває все, гірший за його відсутність, бо гасить живу тривогу (носій цього напрямку — окремий приклад, mutation-verified). ⚠️ **Дві причини закриття розрізняються в нотатці:** «повернулось під стелю» це одужання, а «детектор вимкнули» — ні; закриваємо обидва (алерт від вимкненого детектора не має жодного шляху зникнути), але запис не сміє стверджувати одужання (⊕ обидві причини належали детектору обсягу мінту, знятому зрізом W1; правило — для наступного детектора, який можна вимкнути). ⊕ Стеля, названа тут до зрізу W3 (activation-gated гаманець зі знятим ключем випадав із проходу, а «ключ зник» ≠ «баланс поповнено»), інстансу більше не має: гаманець Etherisc знято, і прохід перевіряє кожен гаманець `WALLETS` (⊕ [W1] грошовий монітор знято; прохід сьогодні — семплер якоря над одним гаманцем). 🔴 З тієї самої підстави одужання — це ВИМІРЯНИЙ баланс над порогом, а не «не критичний»: збій читання балансу алерту не закриває (`EwsAlert.oracle_balance_recovered!` кличуть лише на виміряному значенні).

**Читальну половину закрито НЕ видимістю, а каналом:** оператор бачить `oracle_balance_low` у Grafana (`silkennet_oracle_balance_ratio`), тож розширювати id-set-форму на запис не знадобилось — [`04_03 §3.1`](04_03_REST_API_v1_Reference).

| Метод | Опис |
|-------|------|
| `coordinates` | `[lat, lng]` пристрою, до якого їхати (`located_device`: дерево тривоги, а в тривоги про шлюз чи актуатор на ньому — Королева, яку вона називає `uid`, доки та стоїть у тій самій організації), далі `cluster.geo_center` — інакше **`nil`** [ARCH.82]. Центр ділянки буває за кілометри від пристрою, тож і лист, і сторінка підписують його окремо. Список кладе названі шлюзи наперед одним запитом (`EwsAlert.preload_named_gateways`). 🔴 Доти віддавав `[0.0, 0.0]` «щоб не ламати Leaflet.js», але це не відсутність, а **вигадана географія** (Гвінейська затока), і стан досяжний: `latitude/longitude` дерева й шлюза nullable (тому й існує скоуп `geolocated`), а `geo_center` деривується з опційного полігона. Ціна не косметична: координати віддає `AlertBlueprint` — це точка, куди їде патруль, і (0,0) послала б людей у Гвінейську затоку. До зрізу W3 (2026-12-02) їх годували ще й у супутниковий запит про пожежу, чий вердикт лягав на алерт як ДОКАЗ; урок того споживача — розрізняти ЗАТРИМКУ і ВИРОК (`nil` давав **термінальний** вердикт без ретраю, бо координати чеканням не зʼявляться) — чинний для наступного |
| `actionable?` | Чи потребує тривога негайного втручання актуаторів: `true` лише для critical типу `fire_detected` або `severe_drought`; сьогодні це тільки поле API. ⚠️ `severe_drought` авто-писача не має ([`00_07`](00_07_Action_Plan_Tracker) E.64 · FW.66): порожній екран посухи означає «ніхто не міряв», а не «посухи немає» |
| `closing_record_id` | Номер запису обслуговування, яким тривогу закрито (останній запис `resolution_log` — `maintenance_restored`), інакше `nil`. `resolved_by` при цьому буває порожнім — запис правив ще хтось, — тож порожнє імʼя само собою не означає «Система» |
| `withdrawn_closing` | Закриття, яке забрало назад виправлення запису, — рядок `resolution_log` із часом і номером запису (`resolved_at` повернення зняло). `nil`, коли тривогу не повертали або після повернення в її рядку оголосили новий вогонь. Читають лист ([`04_02 §11`](04_02_Business_Logic_and_Services)) і сторінка тривоги ([`04_04 §6.4`](04_04_Phlex_UI_and_Tailwind), рядок `Alerts`) |
| `occurred_at` | Коли це СТАЛОСЬ, а не коли ми записали: пожежа — прийом кадру (`crossed_at` у параметрах; для кадру, якого обігнав новіший, — «не пізніше, ніж ліг найраніший із новіших» [FW.2]), решта — `created_at`. Від нього лічить вікна аварійний протокол ([`04_02 §7`](04_02_Business_Logic_and_Services)), його друкують лист, реєстр тривог, сторінка кластера, стрічка дашборда й хроніка дерева; порядку списків він не задає |
| `announced_at` | Коли про це СКАЗАЛИ: `created_at`, а новий вогонь у рядку незакритої старої тривоги несе мить власного оголошення (однойменна колонка). За ним — порядок і стеля ВСІХ списків тривог (SQL-двійник — скоуп `latest_first`) і питання «той самий вогонь чи новий» ([`04_02 §2`](04_02_Business_Logic_and_Services)). За `created_at` повторний вогонь стояв би під датою старої тривоги; за `occurred_at` пожежа, чий кадр перечекав відмову бази, лягла б під усе, записане відтоді, разом із власними «відповідь спізнилась», і стеля зрізала б її з екрана, де її ще ніхто не бачив |
| `answered_steps` · `answer_step!` | Кроки аварійного протоколу, вже зроблені за цю подію (роди пристроїв; `answered` у параметрах). Незроблені добирає наступний гарячий кадр — [`04_02 §7`](04_02_Business_Logic_and_Services) |
| `dispatch_notifications!` | Поставити тривогу в чергу (`AlertNotificationWorker`) і зняти `notification_pending` — лише ПІСЛЯ успішної постановки [ARCH.59 · лік 3]; публічний, бо ним же кажуть про той самий рядок удруге (новий вогонь · повернена критична) і доганяє свіп `AlertNotificationSweepWorker` (один дім постановки). Оперативний канал сьогодні лише `:push`, email — на critical |
| `broadcast_new_alert` | Turbo Stream |

**Scopes:** `unresolved` (status_active), `critical`, `latest_first` (за миттю оголошення, `announced_at`), `closed_by_person_lately(now)` — закрила людина менш ніж `REMINDER_INTERVAL` тому: писач СТАНУ (тиша, квола антена, SOS, відкочена прошивка) питає її поруч із відкритою, бо стану закриття не міняє ([`06_08 §1.3`](06_08_Resilience_and_Failover_Policy)); події паузи не мають.

---

### `AuditLog` — Незмінний Журнал Дій

**Призначення:** Повний compliance-журнал усіх дій. Підтримує blockchain-ланцюжок хешів; публічного IPFS-архіву з W5 немає ([`00_07`](00_07_Action_Plan_Tracker) DOC-T.131).

**Append-only [ARCH.57]:** «незмінність» тримається кодом, не лише конвенцією — `before_update` дозволяє мутацію ЛИШЕ механічного `updated_at` (`MUTABLE_COLUMNS`; архівні колонки ноги Filecoin знято міграцією `RemoveW5VendorColumns`, DOC-T.131 · W5), решта → `ActiveRecord::ReadOnlyRecord`; `before_destroy` завжди raise. `delete_all`/`update_all` обходять колбеки — org-каскад закритий `dependent: :restrict_with_error` (Org із журналом не видаляється; узгоджено з `users`; ⊕ `naas_contracts` знято з договором NaaS, ARCH.123).

**Chain-payload tamper-evidence [ARCH.57]:** канонічний рядок хешу = `org|user|action|auditable_type|auditable_id|metadata(sorted-JSON)|created_at|ip_address|user_agent` — часова мітка й актор-форензика В ланцюзі, тож tamper через `update_all`/raw SQL (повз append-only колбек) ламає `verify_chain_integrity` (mutation-verified спеки). Timestamp канонізує `canonical_timestamp` (UTC + `iso8601(6)` — µs-трім збігається з PG `timestamp(6)`-серіалізацією → DB round-trip детермінований); `compute_chain_hash` фіксує `created_at ||= Time.current` ДО хешування, а рядок із черги приносить мить ДІЇ з собою (`record_audit_trail!`): `low` остання в строгому порядку, і час розбору запечатався б назавжди. 🔑 **[SEC.18 форма B, ⚖️ founder 2026-11-04] `ip_address`/`user_agent` у payload — ШИФРОТЕКСТ:** `before_create :seal_subject_pii` (оголошений ПЕРЕД `compute_chain_hash`; у `bulk_record!` — явний `seal_pii!`, бо `insert_all` колбеків не кличе) печатає їх AES-256-GCM ключем субʼєкта `users.audit_pii_key`, тож знищення ключа стирає дані, не зсунувши жодного байта ланцюга. Рядка без субʼєкта немає (`user_id` NOT NULL + FK), а значить і шляху, що писав би відкритий текст. ⛔ **Звідси: ключі `metadata` застигають із першим прод-записом.** Metadata входить у рядок хешу, тож старі рядки не перепишеш, не зламавши `verify_chain_integrity`; ключ перейменовують лише ДО першого прод-запису (так встигло `atecc_serial` → `se_serial_hex` у фабричному аудиті, `FactoryFlashing::AuditTrail`), а після нього старе імʼя живе в ланцюзі назавжди — і читач мусить його розуміти.

**Auditable-концерн [ARCH.57]** (`app/models/concerns/auditable.rb`): привілейовані дії пишуться в ланцюг через `record_audit_trail!` (async, дзеркало MRV.1; актор = людський ініціатор або `oracle_executioner` через `Auditable.system_actor_id`, без актора → WARN-skip). **Хук-механізм = `after_update_commit if: :saved_change_to_status?`, НЕ AASM `after_all_transitions`** — з двох причин: (1) AASM-колбек файрить ДО персистенції → rollback переходу лишав би фантомний рядок (Sidekiq-push не відкочується); (2) prod-шлях ставить статус raw `update!`-ом повз AASM (cancel контрактів). ⊕ [2026-12-25] Виняток — `User`: його рядки реєструє `after_update` через `current_transaction.after_commit`, тож вони йдуть після колбеків усіх записів транзакції. Черга — це Redis, а виняток в `after_commit` забирає колбеки всіх наступних записів: з мовчазним Redis перенесена людина лишалась із відкритою вкладкою. Bulk-обходи (`update_all`/`update_columns` в ActuatorCommand) закриті ручними викликами (aggregate-рядок `actuator_bulk_cancelled` + pre-dispatch failures). Coverage: money-переходи (MRV.1) · `NaasContract`-статуси (⊕ модель знято з договором NaaS, ARCH.123; slash-вердикти `slash_verdict_*` — знято зрізом W2 (2026-12-03) · тіло — тег `pre-w2-cut-2026-12-03`) · `ActuatorCommand`-статуси · `User` role-change і перенесення (по рядку в журнал кожної з двох організацій) · `SystemParameter` value-мутація · `HardwareKeyService`-ротація — tamper-evidence дає сам ланцюг (прапор `archive:` і публічний пін знято зрізом W5). **Повз концерн, синхронним `AuditLog.create!` у транзакції самої дії** (незворотне черзі не довіряють — скіл `backend` #41): знищення фото · ключ атестації · стирання акаунта · фабрична прошивка · наказ розгорнути прошивку (`Ota::DeploymentDispatcherService`, разом зі спаленням версії) · налаштування організації, завантаження прошивки й види дерев (`BaseController#save_with_trail`: у рядку — лише назви змінених полів, бо значення буває персональним). Перемикання контексту транзакції не має — воно живе в cookie, тож його рядок лягає ДО зміни сесії. Дії над спільними довідниками йдуть у глобальний ланцюг (org=nil): на `/audit_logs` його читає лише `super_admin`, разом із журналом організації, в контексті якої працює, а адмін організації — ні ([`04_03 §3`](04_03_REST_API_v1_Reference)).

**Асоціації:**
- `belongs_to :user`
- `belongs_to :organization` (**optional [ARCH.57]** — `nil` = глобальний системний ланцюг для org-less дій, як-от `SystemParameter`; окремий advisory-lock ключ 0, верифікація `verify_chain_integrity(nil)`)
- `belongs_to :auditable, polymorphic: true` (optional)

**Ключові поля:**

| Поле | Тип | Опис |
|------|-----|------|
| `action` | string | Назва дії |
| `ip_address` · `user_agent` | string | IP і UA ініціатора — **ШИФРОТЕКСТ** під ключем субʼєкта [SEC.18 форма B]; відкритий текст віддають лише `readable_ip_address`/`readable_user_agent` (`nil` після знищення ключа). Стелі довжини немає свідомо — шифротекст довший за 45 |
| `metadata` | jsonb | Контекст дії |
| `chain_hash` | string | SHA-256 попереднього запису + payload (blockchain-ланцюг). Ланцюгів стільки, скільки `organization_id` (NULL — системний); голова — останній за `id` у межах організації, і `AuditLog.chain_heads` віддає голови всіх одним `DISTINCT ON` — їх запечатує тижневий L1-якір [ARCH.122] |
| `l1_anchor_tx_hash` | string | ⚠️ **Не задротовано** [ARCH.103]: нуль посилань у `app/`/`lib/`, навіть `AuditLogBlueprint` його не віддає. Залишок ПЕР-РЯДКОВОЇ архітектури якорення, витісненої АГРЕГАТНОЮ: `Ethereum::StateAnchorService` бере корінь голів усіх ланцюгів [ARCH.122] як інгредієнт leaf0, і tx-хеш назад у рядок не пише ніколи. Leaf-рівневий proof (ARCH.12) дістав лише `TelemetryLog`, дзеркала для `AuditLog` немає |

**Класові методи:**

| Метод | Опис |
|-------|------|
| `record_async!(attrs)` | Async-запис через `AuditLogWorker` |
| `bulk_record!(entries)` | Bulk insert_all (ip/ua печатаються так само, як на `create!`) |
| `verify_chain_integrity(org_id)` | Перевірка ланцюжка хешів (`nil` = глобальний ланцюг) |
| `broken_chains(sealed_heads:)` | **[ARCH.66]** Порвані ланцюги переліком рядків (до `BROKEN_ROWS_LIMIT` і загальним числом): хеш не сходиться або його немає — і скількох голів, уже запечатаних якорями, у журналі немає (так видно хвіст, переписаний разом із хешами). Кличе якір перед новим коренем — [`05_04 §3`](05_04_Ethereum_L1_State_Anchor). Так само переписаних рядків, яких не запечатав жоден якір, не видно |

**Scopes:** `recent`, `by_action`, `by_user`, `for_period` (архівні скоупи знято зрізом W5). ⚫ `by_ip` знято [SEC.18]: рівність по недетермінованому шифротексту не знаходить нічого, а викликачів у `app/`/`lib/` не було.

---

### `MaintenanceRecord` — Журнал Обслуговування

**Призначення:** Фізична дія лісника в полі (Proof of Care). Прикріплені фото з GPS.

**Includes:** `GeoLocatable`

> 🔴 **[SEC.28] Знищення фотодоказу входить у ланцюг аудиту — але писач СИНХРОННИЙ і живе в контролері, тож `include Auditable` тут свідомо НЕМА.** Периметр `Auditable` будувався під governance/money/hardware, і фотодоказ виглядав вужчим класом; насправді він несе **доказову базу D-MRV**, тобто саме те, заради чого ланцюг існує (критерій місії «невідбирано»). ⚠️ **Вагу дає ПАРА властивостей, не одна:** видалення незворотне (`purge_later` → S3) І доти було безслідним — разом це множник, бо та сама помилка авторизації коштує тут дорожче, ніж на сусідніх поверхнях: наслідок не відновлюється і не розслідується.
>
> 🔴 **Чому `AuditLog.create!`, а не штатний `record_audit_trail!`:** той іде через `record_async!` → `AuditLogWorker`, тобто «слід перед знищенням» означало б порядок ВИКЛИКУ, а не персистенції — при зупиненому Sidekiq фото зникає незворотно, а сліду не лишається взагалі, тобто асинхронність **відтворює рівно ту пару властивостей, проти якої захист і ставиться**. Прецедент форми — `organizations_controller#record_switch!` (там та сама підстава, слабша). Включений concern був би мертвим кодом: він віддає лише async-обгортку.
>
> ⚠️ **Слід несе ІДЕНТИЧНІСТЬ, не факт** (`attachment_id` · `byte_size` · `checksum` · `content_type`): після purge доказу не існує, тож запис «фото видалено» дав би нуль для розслідування — цей набір є єдиною ниткою, якою знищений блоб можна звірити із зовнішньою копією (саму нитку несе `checksum` — хеш вмісту). ⚖️ **`filename` знято [SEC.18, founder 2026-11-04]:** вільний текст із пристрою техніка в рядку, що не переписується ніколи, а для звірки копії імʼя не потрібне. Байти зникають джобою після коміту; не поставилась — файл доганяє `UnattachedBlobSweepWorker` ([`04_02 §11`](04_02_Business_Logic_and_Services)). Дім виклику — `MaintenanceRecordPhotosController#record_audit_trail_for_purge!`; **зворотність** (мʼяке видалення / archive-before-purge) свідомо відкладена до [`00_07`](00_07_Action_Plan_Tracker) SEC.18: ретеншен доказу й GDPR-стирання — одна політика, і другий її дім тут був би дрейфом.

**Асоціації:**
- `belongs_to :user`
- `belongs_to :maintainable, polymorphic: true` (Tree або Gateway)
- `belongs_to :ews_alert` (optional)
- `belongs_to :attestor, class_name: "User"` via `attested_by_id` (optional) — **[E.20]** друга пара очей
- `has_many_attached :photos` (Active Storage, ≤ 20 МБ і не порожнє, JPEG/PNG/WebP/HEIC/HEIF, макс. 10 фото; ⚠️ чи декодується вміст, не перевіряється)

**Enum `action_type`** (prefix: true)**:**

| Значення | Int | Опис |
|----------|-----|------|
| `installation` | 0 | Монтаж обладнання (вузол або шлюз) |
| `inspection` | 1 | Плановий огляд |
| `cleaning` | 2 | Очищення панелей і датчиків |
| `repair` | 3 | Ремонт обладнання |
| `decommissioning` | 4 | Демонтаж. ⚠️ **Одна рука, і це вихід дерева з флоту:** `EcosystemHealingWorker` асинхронно одразу після створення запису робить дерево (`:active`/`:dormant`) `removed` — без підпису й без фото (фото на кожне збереження вимагають лише `repair`/`installation`, `#evidence_backed?`; `biomass_extraction` — лише на створенні), грошового наслідку перехід не має з зрізу W2 (тригер слешингу знято). Подається лише новим записом (`decommissioning_is_filed_once`): правкою його не ставлять, бо хибний вибір адміна в чужому огляді знімав би живе дерево під імʼям лісника; дія й ціль уже поданого не міняються — вони єдине пояснення, чому дерево знято з флоту. Помилку в журналі пояснює новий запис, але дерева у флот він не повертає: виходу з `removed`, крім `deceased`, немає. Чия друга рука оформлює смерть, що прийшла тишею, — [`00_07`](00_07_Action_Plan_Tracker) E.20 (виміряно 2026-09-23 у `SLASH-1`; переселено застосуванням W2) |
| `biomass_extraction` | 5 | Вилучення біомаси (мертва деревина; підпис другого лісника оголошує дерево загиблим) |

**Ключові поля:**

| Поле | Тип | Опис |
|------|-----|------|
| `performed_at` | datetime | Час виконання (≤ now і не раніше `EARLIEST_VISIT` — рік, набраний двома цифрами, приходить як 0026; доки ціль невідома, не судиться — без зони місцевий час читався б як майбутнє). Зберігається абсолютний момент. ⚖️ **[SEC.37, founder 2026-10-25 — зона ДІЛЯНКИ, за рекомендацією]** Введення без зони читається, а показ друкується в зоні ділянки цілі (`#site_time_zone` = `clusters.time_zone`), не в UTC застосунку; без ділянки — явний UTC, теж названий. Решта моментів екрана (підпис, тривоги, пульс вузлів) — тим самим домом появи, `moment_label` ([`04_04 §2`](04_04_Phlex_UI_and_Tailwind)). **Підстава:** питання про МІСЦЕ роботи, і зона ділянки однакова для кожного читача доказу; доти о 16:30 за Києвом київські 14:00 відкидались як майбутнє «≤ 13:30 UTC», а внесені пізніше зсували момент на +2/+3 год — і пульс вузла з того вікна `#hardware_pulse_confirmed?` не зараховував (виміряно 2026-10-24). **Механізм:** парсинг — після IDOR-гарда (зону дає перевірена ціль), явним кастом типу атрибута всередині `Time.use_zone`, бо AR каститься ліниво (скіл `backend` #91); рядок зі зсувом (`Z`, `+03:00`) абсолютний; правка, що повертає ті самі цифри, які надрукувала форма (`#performed_at_site_digits`, формат `SITE_TIME_INPUT_FORMAT` — один на форму й контролер), момент не перечитує — ціна: API-клієнт, що шле ті самі хвилини, щоб зняти секунди, момент не змінить; поки нової цілі правка не знайшла, зона лишається від цілі в базі, тож 422 вертає ті самі цифри; «зараз» підставляє лише щойно відкрита форма з відомою ділянкою — у відхиленій друге натискання подало б його за час візиту, — а зону чужої цілі `new` не друкує. **Відкинуто:** (а) одна `config.time_zone` — міняє сенс усіх полів часу ([ARCH.92]); (в) зона користувача — лісник у відрядженні пише чужим годинником, засвідчувач читає своїм; (г) зона браузера — JS-шар (скіл `frontend` #38) і довіра годиннику пристрою; (д) UTC з інструкцією протоколу — клас людської помилки лишається; ключ JSONB `environmental_settings.timezone` як дім — мішок переписують цілим хешем, і NOT NULL чи валідації ключ мати не може. **Ціна:** міграція з переносом наявних значень (кластер без ключа дістав UTC — так його записи й читались); поля «при створенні кластера» ставити нікуди — UI створення кластера немає, тож зону не пускає порожньою валідація; ділянка на межі зон бере одну. **Стеля:** нове введення в весняній «дірці» DST (03:00–04:00 за Києвом у ніч переходу) каст тихо зсуває на годину вперед, а осіння «друга» 03:30 читається як перша — у польовій роботі це нічна година раз на рік, тож відмови тут свідомо немає. **Найслабша ланка:** зона береться з ПОТОЧНОГО кластера цілі — дерево, перенесене в кластер іншої зони, друкує старі записи вже в новій; а правка, що міняє І ціль, І цифри, читає цифри в зоні нової цілі, хоча підказка форми називала стару |
| `action_type` — заявка на біомасу | enum | 🔴 **[E.20, ⚖️ 2026-08-24] Три інваріанти, і кожен закриває двері, які інші лишають відчиненими.** (1) **Фото від дверей:** `photo_required_for_biomass_claim` — запис не створюється й не ПЕРЕВОДИТЬСЯ в `biomass_extraction` без доказу. Умова спрацювання — «тип щойно став biomass» (`new_record? || action_type_changed?`), а не `on: :create`: `#update` пермітить `:action_type`, тож форма `on: :create` лишала б обхід «створити як inspection → перевести». ⛔ Every-save форма (як у `repair`/`installation`) неможлива — обидва Puro-воркери роблять `update!` на вже-створеному записі, і паспорт завис би в `:sent` назавжди ([ARCH.91]). ⊕ Обидва воркери знято зрізом W5 ([`00_07`](00_07_Action_Plan_Tracker) DOC-T.131), і підставу код переписав на системного писача `verify` (`update(hardware_verified: true)` на вже-створеному записі — коментар над `validate :photo_required_for_biomass_claim`); стелю нової підстави не переміряно — biomass-запис без фото не народжується, а `evidence_locked?` не дає його втратити через застосунок. ⛔ Винятку для `system_generated` НЕМА свідомо: платформа камери не має, отже не може подавати заявку в зовнішній реєстр (⊕ заявку в реєстр знято зрізом W5 — ця половина підстави впала; машинне, не присуд: код тримає ⛔ на незворотному оголошенні смерті підписом — коментар над `def photo_required_for_biomass_claim`). (2) **Односторонні двері:** `biomass_claim_is_one_way` — назад тип не міняється; без цього `biomass → inspection` вимикав і presence `biomass_yield_kg`, і замок доказу, після чого фото під виданим CORC знищувалось `purge_later` (⊕ CORC знято зрізом W5). ⊕ Ціль заявки — лише дерево (`biomass_claim_targets_a_tree`): шлюз померти не може. Дерево, з якого обладнання вже зняли (`removed`), заявку приймає — підпис переводить його в `deceased`. (3) **Замок:** `evidence_locked?` (⊥ `evidence_backed?`) — два РІЗНІ питання під одним предикатом доти: «чи фото обовʼязкові на кожен save» ⊥ «чи вони незнищенні». Читачі замка — `guard_evidence_purge!` і кнопка `PhotoCard`. |
| `attested_by_id` · `attested_at` | bigint FK→users · datetime, обидва nullable | **[E.20] «Атестатор ≠ бенефіціар».** ⚖️ founder 2026-08-24: акаунт атестатора живе **В організації власника**, а незалежність купується **ДОГОВОРОМ** (сторонній аудитор / академічний партнер, якому платить не бенефіціар). 🔴 Буквальну форму «організація атестатора ≠ організація власника» **відкинуто виміром**, і підстава структурна: читацький скоуп записів деривується з `acting_organization!.clusters`, а перемикати контекст організації вміє лише `super_admin` — тобто атестатор із чужої орг запису НЕ БАЧИТЬ, і вимога означала б пробити крос-тенантне читання, тобто ту саму ізоляцію, в якій жив ланцюг account-takeover. Тому машинно перевірний тут рівно ОДИН інваріант — **підписант змісту не писав: ні як автор, ні як редактор** (`#testified_by?`, колонка `edited_by_ids`; `MaintenanceRecord::SelfAttestation` → 403); решту тримає договір, і канон каже це прямо, замість вдавати сильніший гард. Повтор тим самим атестатором — no-op: `attested_at` не зсувається, бо саме штамп робить запис доказом. ⚠️ **Виміряно 2026-08-25: стан-пастки «нікому підписати» НЕМАЄ — але вихід тихо підмінює атестатора.** `forest_commander?` включає `role_super_admin?`, а той єдиний уміє перемикати контекст організації (`resolve_acting_organization`), тож у організації з ОДНИМ лісником заявку може засвідчити платформа. Це рятує тракт від глухого кута й водночас дає незалежність СЛАБШУ за ратифіковану договірну. ✅ **З 2026-08-25 підміна ОГОЛОШЕНА, а не схована** — колонка `attested_outside_owner_organization` (організація підписанта ≠ організація власника ділянки; пише `attest!` у мить підпису — доти питали автора запису, і стирання будь-чийого акаунта переписувало напис заднім числом) і рядок метаданих на сторінці запису: читач доказу мусить знати, чиїм підписом той доказ стоїть. Доти єдиним слідом було голе `attested_by_id`, якого людина не читає. 🔴 **Атестація — ПУСКАЧ ОБОХ незворотних ланок (⚖️ founder 2026-08-24 · розширено 2026-08-25), не лише дозвіл:** (на записі `biomass_extraction`; на решті типів підпис — свідчення, бо обидві ланки `attest!` гейтує цим типом) `attest!` сам ставив `PuroEarthPassportWorker` у чергу і сам оголошує дерево мертвим (`declare_deceased!`, в ОДНІЙ транзакції з підписом; ⊕ ланку паспорта знято зрізом W5 — лишилась смерть), а `EcosystemHealingWorker` не робить ні того, ні того. ⚖️ **Смерть переїхала сюди 2026-08-25 із трьома звіреними опорами:** (1) `declare_deceased!` ТЕРМІНАЛЬНИЙ — подій `from: :deceased` немає жодної, писачів `status` повз AASM теж, тож помилкове оголошення відкату не має, і (до зрізу W2) тим самим переходом смикався тригер слешингу; (2) сам перехід приймав `from: :active` **без жодної передумови** (ні тиші, ні стресу, ні `last_seen_at`), тобто достатньою причиною був рядок форми однієї людини; (3) корисна ланка — CORC-паспорт — і так не стріляє (`ORACLE_PURO_PRIVATE_KEY` activation-gated), тож попередній гейт стеріг єдину ланку, яка не виконується, а безвідкатна йшла вільно. Транзакція спільна СВІДОМО: заатестований запис, що не змінив статус дерева, стверджував би виконану дію, якої не сталося. ⛔ **Дзеркальний двір `decommissioning` → `removed` присуд свідомо НЕ накрив** (⚖️ founder 2026-08-25): «зняли обладнання» ≠ «дерево померло», CORC-заявки той шлях не породжує, тож розширення означало б присуд про робочий процес, якого ще ніхто не проходив; тригер перегляду — перша реальна колізія в полі. Підстава виміряна: доти enqueue був безумовним, тож «вікно для атестатора» фактично дорівнювало життю джоби (`retry: 5` без власного `sidekiq_retry_in` ≈ 7–10 хв до DeadSet) — дедлайн, що селектує підпис не дивлячись, тобто рівно ту профанацію, проти якої правило й стоїть. ⊕ **[E.20] Підпис лягає на зміст, який засвідчувач бачив:** сторінка віддає `#content_version` (`updated_at` до мікросекунди), `attest!` звіряє її під замком, розбіжність → `ContentChanged` → **409**; доти правка між відкриттям сторінки й кліком — інша ціль заявки на біомасу — лягала під чужий підпис. ⊕ 🔒 **[SEC.37, ⚖️ founder 2026-10-24] Підпис ЗАМИКАЄ запис.** (1) Другий засвідчувач на вже засвідченому записі — `MaintenanceRecord::AlreadyAttested` → **409**, і перевірка стоїть під `with_lock` (двоє одночасних інакше обидва пройшли б її); доти `attest!` безумовно переписував `attested_by_id`/`attested_at`, а кнопку ховала лише сторінка, на Turbo не підписана. (2) Засвідчений запис **незмінний через застосунок** (`attested_record_is_frozen`, `on: :update`; форма `edit` під підписом не відкривається). Форма fail-closed — перелічено те, що після підпису ще ПИШЕТЬСЯ (`WRITABLE_AFTER_ATTESTATION`: поля Puro-паспорта й `hardware_verified` за пульсом; ⊕ поля Puro-паспорта знято зрізом W5), тож нова колонка замерзає сама; з нею замерзли й `labor_hours`/`parts_cost`/`biomass_yield_kg`, яких присуд поіменно не називав — він обрав «засвідчений запис незмінний» і винятком назвав лише системні поля (відкинуто «правка знімає підпис і вимагає нового» — ціна: повторна праця засвідчувача й вікно, коли запис знову самозвіт). Фото — ті самі двері. Помилку виправляє НОВИЙ запис; найслабша ланка — звʼязку «виправляє запис N» немає, номер первинного лісник пише в нотатках. ⚠️ Стеля — замок є валідацією на `save`: `update_all`/`update_columns`/`purge`/`delete_all` (зокрема `Tree` `dependent: :delete_all`) його минають, тригера в БД немає; машинний писач засвідченого запису мусить іти через `update!` і стояти в переліку |
| `edited_by_ids` | bigint[], default `{}` | **[E.20]** Усі, хто правив зміст руками: `update` і «×» на фото (`#record_editor`); `verify` — ні, там свідчить залізо. Кожен із них, як і автор, запису не засвідчує, і їх видно: рядок «Правили» на сторінці, `edited_by` у JSON (`#editors` — усі, крім автора), пояснення редакторові замість кнопки й попередження у формі правки чужого запису. Масив, а не «останній редактор»: інакше адмін, що перевів огляд у заявку на біомасу, знову міг би її підписати, щойно автор виправить нотатку. Ціна: у парі «лісник + адмін» правка адміна лишає запис без свого засвідчувача — лишаються новий запис або підпис платформи (слабша форма) |
| `notes` | text | Опис (≥ 10 символів) |
| `latitude` / `longitude` | decimal | GPS координати патрульного |
| `hardware_verified` | boolean | Залізне підтвердження обслуговування. ⚖️ [UI.7, 2026-08-20] Ставиться ЛИШЕ через `verify`-екшен за предикатом **`#hardware_pulse_confirmed?`** — вузол вийшов в ефір (`maintainable.last_seen_at`) ПІСЛЯ `performed_at`; єдиний канал, якого технік не контролює (пульс заліза, не телефон і не поле форми). Для дерева «після» = `performed_at` + `QUEEN_HOLD_S` (таймер флашу Королеви + його тривалість, 3850 с): `last_seen_at` — мить прийому сервером, а Королева тримає кадр до флашу, тож інакше рахувався б кадр, переданий до ремонту; шлюзу запасу не треба. ⊕ [2026-12-24] Поріг — пізніший із `performed_at` і `updated_at`, запас поверх обох: сам час візиту вписує той технік, якого звірка судить, і «учора» замість «сьогодні» позичало кадр, переданий до ремонту, а `updated_at` ставить сервер (не `created_at`: старий запис переписали б на вчора). Ціна: звірку до наступного кадру відсуває все, що рухає рядок, — правка нотаток, фото чи підпис на незвіреному записі, а щойно поданому запису з фото — ще й фоновий аналіз цих фото (черга `default`): пульс, прийнятий між поданням і аналізом, не зараховується, хоч запису ніхто не міняв; точнішу мітку «коли востаннє заявлено час і ціль» дала б окрема колонка, її свідомо не заведено. ⚠️ Стеля: обрив звʼязку Королеви, довший за один флаш. Зміна часу або цілі знімає позначку. Доти екшен ставив `true` безумовно — «залізне підтвердження» було самоатестацією другого кліку |
| `system_generated` | boolean | Провенанс: рядок написала платформа, не лісник (default `false`) |
| `healing_pending` | boolean, default `false` | **[ARCH.59]** «Зцілення ще не поставлено в чергу»: ставить збереження, що створює запис або міняє дію, ціль, час роботи чи тривогу; знімає лише успішний `perform_async`; що лишилось — доганяє `EcosystemHealingSweepWorker`. Дзеркало `ews_alerts.notification_pending` |
| `submission_key` | string(64), nullable | **[UI.18]** Ключ подання — SHA-256 заголовка `Idempotency-Key` чи прихованого поля форми. Повтор того самого натискання чи запиту віддає цей самий рядок, а не другий візит: `maintenance_records#create` шукає ключ до вантаження фото, унікальний індекс з автором тримає гонку. Строку не має (доти ключ памʼятав кеш — лише після відповіді й на добу). `NULL` — машинні писачі |
| `biomass_yield_kg` | decimal | Вимірювання біомаси (для tokenomics) |
| `labor_hours` | decimal, **nullable** | Витрачений час. `NULL` = не введено (форма пропонує поле без `required:`), і це НЕ нуль годин |
| `parts_cost` | decimal, **nullable** | Вартість запчастин. `NULL` = не введено ⊥ введений `0` = вимір «запчастин не було» |

**Методи:** `total_cost`, `trigger_ecosystem_healing!`, `biomass_claim_state`.

> 🔴 **[E.20, 2026-08-25] «Чи чекає заявка на біомасу підпису» — ДЕРИВАЦІЯ, а не колонка, і дім у неї один: `#biomass_claim_state`.** Читачів троє (сторінка запису · рядок реєстру · блупринт); стан один — `:awaiting_attestation`, підписана заявка стану не має. Заявку CORC у зовнішній реєстр і її стани знято зі зрізом W5 (⚖️ «П4 — W5», [`01_03 §4`](01_03_Node_Rulings)).

> 🔴 **[ARCH.103] `total_cost` віддає `nil`, коли бодай ОДИН доданок не введено — «Total» стверджує повноту, тож сума з невідомим доданком не є total.** Доти обидва `.to_f` перетворювали «не введено» на нуль, метод не повертав `nil` жодного разу, і три поверхні друкували `$0.00` там, де технік просто не заповнював поле; blueprint віддавав `total_cost: 0.0` поруч із чесними `null` для обох доданків. ⚠️ Ціна була ЗАНИЖЕННЯ (юніт-економіка), а введений `0` лишається виміром — безкоштовний візит видимий.

**Evidence Protocol** — `repair` і `installation` вимагають фото на КОЖЕН save (`photos_required_for_critical_actions`); решта `action_type` виходить із валідації рано. ⊕ **[E.20] `biomass_extraction` — окремий гейт із іншою межею** (`photo_required_for_biomass_claim`): фото вимагається в мить, коли тип СТАЄ заявкою, а не на кожному save — інакше `update!` обох Puro-воркерів завісив би паспорт назавжди (⊕ воркери знято зрізом W5; код тепер посилається на системного писача `verify` — картка `action_type` вище). Три питання й три предикати — картка `action_type` вище. ⊕ Фото їде у сховище ДО рядка (`#save_with_evidence`: валідації → завантаження → збереження): збій сховища — помилка на полі `photos` і жодного запису, а не «Ремонт» із вкладенням, за яким немає файлу. Ціна: якщо рядок не ляже вже після завантаження, у сховищі лишиться файл без рядка.

🔴 **Виняток для системних записів мусить бути КОЛОНКОЮ, а не транзієнтною ознакою [ARCH.91].** Валідація оголошена **без `on:`**, тож біжить на кожен `save`, а не лише на `create` — отже ознака, що не переживає `find`, робить запис невиправно невалідним: `verify` віддає `false`, і будь-яка правка теж. Писачі `system_generated: true` — провізія (`ProvisioningController#register`) і factory-flashing bench (`FactoryFlashing::AuditTrail`); третього, slash-надгробка `BurnCarbonTokensWorker`, знято зрізом W2. ⚠️ **Ознака НЕ входить у `maintenance_params`**: вона фіксує провенанс, а не намір клієнта — інакше лісник знімає з себе вимогу фотодоказів одним ключем payload'а.

⚖️ **Чому інваріант лишається «сильним» (присуд 2026-08-13):** валідація на кожному `save` означає, що запис, який утратив фото через вкладений `photos#destroy`, стає неоновлюваним, доки докази не повернуть. Це виміряна, а не теоретична поведінка, тож послаблення до `on: :create` було відхилено — воно зняло б працюючий захист заради двох системних писачів (дотично до `SEC.28`: `purge_later` незворотний і йде поза `Auditable`).

⚖️ **[SEC.28] Фотодоказ не має СТРОКУ зберігання — він має ГАРД (присуд founder 2026-08-19).** Форму взято з ратифікованої доктрини гаманця (`Wallet#guard_mrv_evidence!` — «грошові докази незнищенні, off-board = деактивація»; ⊕ гаманець і його гард знято зрізом W1 — доктрина живе далі в цьому замку), бо питання те саме, лише носій інший: фото запису, чия доказовість на них стоїть, не знищуються НІКОМУ, а виправлення робиться ДОДАВАННЯМ кадру. 🔴 **[E.20, 2026-08-24] Замок ШИРШИЙ за валідність, і саме тому в нього ВЛАСНИЙ предикат `evidence_locked?`:** для `biomass_extraction` кожен наступний save лишається валідним без фото (інакше Puro-тракт помер би), але доказ усе одно незнищенний — заявка вже пішла в ЗОВНІШНІЙ реєстр (⊕ Puro-тракт і зовнішню заявку знято зрізом W5; замок у коді не змінився — `evidence_locked?` і далі покриває biomass). Доти замок читав `evidence_backed?` і biomass не покривав, тож фото, обовʼязкове на вході заявки, знімалося наступним кліком. 🔴 **Підстава подвійна, і обидві половини виміряні.** (1) `purge_later` запис НЕ зберігає, тож зняте останнє фото лишало `repair`/`installation` назавжди невалідним — це рівно ⚖️-абзац вище, лише з боку незворотності. (2) `BlockchainBurningService#critical_unmaintained?` тим часом бачив ТОЙ САМИЙ рядок і далі гасив `PF_NO_MAINTENANCE` — тобто економічний ефект «обслуговування відбулося» ПЕРЕЖИВАВ знищення власного доказу, і напрямок шкоди тут недо-слешинг, а потерпілий — сама D-MRV-заява. ⊕ **Дім умови ОДИН** — `MaintenanceRecord#evidence_backed?` (не `system_generated` ∧ `repair`/`installation`), і читачів у неї ТРИ: валідація, гард контролера, кнопка `PhotoCard`. Мутація предиката червонить обидва боки одразу (гардові приклади + наявні валідаційні), тож тихо розійтись вони не можуть; без третього читача гард народив би кнопку, що веде в нікуди. ⚠️ **Ретеншен-політики це НЕ вводить, і межу названо явно:** питання «скільки зберігати доказ» дому в репо не має взагалі, а адреса, куди його доти слали, тримає лише GDPR-половину — тобто відкладання йшло в дім, що цієї половини не має. ⊥ Пропорційність гарда дає асиметрія: append-only доказових поверхонь у платформі чотири (`AuditLog` · `TelemetryLog` · L1-якір · Filecoin-пін [⊕ пін знято зрізом W5 — їх три, асиметрії це не міняє]), знищенна була ОДНА — і саме та, що несе ЛЮДСЬКИЙ, а не машинний доказ. ⊕ **[SEC.37, 2026-10-24] Ще дві двері того самого замка.** (1) `evidence_locked?` покриває й БУДЬ-ЯКИЙ засвідчений запис: знищити кадр під підписом означає переписати підписане свідчення (повідомлення відмови там власне — «додайте виправлений кадр» було б неправдою). (2) Правка запису фото лише ДОДАЄ (`#add_photos`), і той самий файл — один раз: повтор загубленої відповіді впізнається за сумою вмісту, а якщо перша правка доїхала, поки друга вантажила, друга відхиляється («запис змінено, поки ви його правили»): форма шле прихований порожній `photos[]`, а присвоєння `has_many_attached` замінює набір цілком — тож правка без файлів стирала доказ, а з файлом підміняла кадри навіть на замкнених типах, повз гард і повз `AuditLog`. Виміряно червоною request-спекою до ліку. ⊕ Замок не знімається й обхідно: з ремонту чи монтажу правкою не перейти в тип без замка (`evidence_type_is_one_way`), фото при монтажі, який записала платформа, незнищенне так само, а зміна типу такого запису людиною знімає `system_generated` — і фото стають обовʼязковими. Підпис, дія й ціль читаються з бази під замком рядка — і правкою, і «×», і `verify`: правка, розпочата до підпису, після нього вже не лягає, а розпочата до чужої зміни дії чи цілі — відхиляється («запис змінено, поки ви його правили», `judged_row_is_current`), бо односторонні двері судили б рядок, якого вже немає. Зміна цілі знімає `system_generated` так само, як зміна типу.

---

### `EthereumAnchor` — Аудит-Трейл L1 Anchoring

**Призначення:** Персистентний журнал щотижневих операцій фіналізації стану SilkenNet в Ethereum L1 (mainnet-контракту ще немає — [`05_04`](05_04_Ethereum_L1_State_Anchor)). Зберігає `state_root`, `tx_hash`, компоненти для незалежної верифікації (BLOCKER-2, BLOCKER-6), а також `block_number`/`gas_used` **після підтвердження** ([ARCH.66] — поллер доводить `:sent`→`:confirmed`; до того обидва NULL).

**Ключові поля:**

| Поле | Тип | Опис |
|------|-----|------|
| `state_root` | string(64) | 64-char SHA-256 hex дайджест (`UNIQUE`) |
| `active_tree_count` | integer | Кількість активних дерев в екосистемі на момент anchoring [E.54] |
| `chain_hash` | string | ⚖️ **[ARCH.122, founder 2026-10-24]** корінь голів УСІХ ланцюгів `AuditLog` на момент anchoring (`EthereumAnchor.chain_heads_root(AuditLog.chain_heads)`); самі голови — `chain_heads` у `aggregate`-клітинці `subtree_roots`. Доти — голова глобально останнього рядка, тобто ланцюг лише організації, що писала останньою |
| `anchored_at` | datetime | UTC-timestamp включений у хеш |
| `tx_hash` | string(66) | Ethereum TX hash (`0x` + 64 hex chars, `UNIQUE WHERE NOT NULL`) |
| `block_number` | bigint | Номер блоку підтвердження |
| `gas_used` | bigint | Витрачений газ |
| `nonce` | bigint | EVM nonce broadcast'у — персиститься **перед** `transact` ([ARCH.66] companion: F2a same-nonce resume проти double-send; NULL доти, доки anchor не дійшов до broadcast) |
| `status` | integer | Enum: `pending(0) / sent(1) / confirmed(2) / failed(3) / manual_review(4)` [ARCH.66] |
| `error_message` | string(500) | Деталі помилки (якщо є) |
| `root_version` | integer | **[ARCH.12 Фаза 1а]** лише 1 = Merkle-корінь (DDL-дефолт 1; legacy flat-гілку 0 знято разом із грошовими колонками — [DOC-T.131]); склад полів заморожується з першим confirmed-якорем ([`05_04 §3`](05_04_Ethereum_L1_State_Anchor)) |
| `window_from` | timestamp | **[ARCH.12]** нижня межа вікна телеметрія-листя (= `window_to` попереднього confirmed v1-якоря, exclusive — вікна ланцюжаться без дір); NULL для першого merkle-якоря (from-genesis вікно) |
| `window_to` | timestamp | **[ARCH.12]** верхня межа вікна (= `anchored_at − GRACE` на момент генерації, ПЕРСИСТОВАНА — історичні вікна не залежать від значення константи); presence-валідація |
| `leaf_count` | integer | **[ARCH.12]** кількість телеметрія-листя у вікні (без leaf0) — аудитор відрізняє «партицію дропнули» від «листя не було» |
| `subtree_roots` | jsonb | **[ARCH.12]** упорядкований tier2-масив: перший елемент = leaf0-агрегат `{kind: "aggregate", root: hex}` (**БЕЗ** ключа `cluster_id` — свідомо, щоб не колізити з NULL-cluster sentinel-групою), далі `{cluster_id: int\|null, root: hex}` за cluster_id asc (null-sentinel остання). `verify_state_root` самодостатній O(#кластерів) і переживає ретеншн-дроп партицій; фіксує групування-як-було (cluster_id мутабельний). ⊕ [ARCH.122] Перший елемент несе ще й `chain_heads` — пари `[organization_id|null, chain_hash]` голів усіх ланцюгів AuditLog; v1 без них не верифікується |

**Enum `status`** (prefix: true)**:**

| Значення | Int | Опис |
|----------|-----|------|
| `pending` | 0 | State root обчислено, TX ще не відправлена |
| `sent` | 1 | TX відправлена в мемпул, поллер опитує receipt [ARCH.66] |
| `confirmed` | 2 | TX підтверджена в L1 блоці (reorg-depth пройдено; `block_number`/`gas_used` заповнені) |
| `failed` | 3 | storeStateRoot revert on-chain, або відмова на першій відправці: гард (баланс, резерв газу) чи вузол ([`05_04 §5`](05_04_Ethereum_L1_State_Anchor)) |
| `manual_review` | 4 | [ARCH.66] broadcast, доля невідома після poll-SLA — людська звірка (виходить з `in_flight`) |

**Валідації:**
- `state_root` — presence, uniqueness, format `/\A[a-f0-9]{64}\z/`
- `tx_hash` — uniqueness, format `/\A0x[a-fA-F0-9]{64}\z/` (when present); presence required for `sent`/`confirmed`
- `chain_hash`, `anchored_at` — presence

**Scopes:** `recent`, `successful` (confirmed), `latest_confirmed`, `in_flight` (`:pending` із `nonce` — будь-якого віку; `:pending` без нього й `:sent` — у межах `MIN_ANCHOR_INTERVAL` контракту; предикат double-anchoring guard, [`05_04 §5`](05_04_Ethereum_L1_State_Anchor)), `stuck_sent` [ARCH.66] (`:sent` AND `updated_at < STUCK_SENT_THRESHOLD`=6год — One-Home предикат для reconcile-sweeper + gauge).

**Методи:**
- `verify_state_root` — незалежно відтворює leaf0 з `active_tree_count|chain_hash|anchored_at.iso8601` (грошових сум немає — [DOC-T.131]) і корінь зі збережених `subtree_roots` та порівнює з `state_root` (для зовнішнього аудитора; працює на будь-якому статусі — компоненти заповнюються ще при `:pending`)
- `etherscan_url` — рендерить лінк через `Web3::Explorer` (`:ethereum`-родина) або `nil` без `tx_hash`. 🔴 **Хост залежить від ОГОЛОШЕНОЇ родини чейну слоту** (`WEB3_CHAIN_ENV` — [`04_02 §8`](04_02_Business_Logic_and_Services)): `etherscan.io` на mainnet, `sepolia.etherscan.io` на testnet [INF.27]. Ціна хибного хоста не косметична — саме цей лінк їде АУДИТОРОВІ як референс якоря в `Mrv::LineageReportService`, тож на testnet-слоті «transaction not found» читалось би як «якоря не існує», а не як «не той чейн»
- `confirm!(block_number, gas_used)` / `mark_failed!(reason)` / `escalate_to_review!(reason)` [ARCH.66] — гардовані переходи (`with_lock`, idempotent, plain enum): `confirm!`/`mark_failed!` з `:sent` **або** `:manual_review` (останнє = гардований операторський вихід із manual_review після etherscan-звірки, без raw `update_column`); `escalate!` лише з `:sent`

**Використовується:** `Ethereum::StateAnchorService#anchor_to_l1!` (записує до TX), `EthereumAnchorWorker`, `EthereumAnchorConfirmationWorker` (confirm/fail/escalate), `StuckSentAnchorSweeperWorker` (re-arm) [ARCH.66], `EthereumAnchorSamplerWorker` (глибини `stuck_sent` · `manual_review`, тижні від останнього `:confirmed`, а доки його немає — від першої спроби broadcast).

---

### `SystemParameter` — Адмін-сховище протокольних констант

**Призначення:** Сховище протокольних параметрів із кешованими lookups і fallback на default. Писачі: `db/seeds.rb` (dev/test і перезасів canopy) і консоль із `source: "admin"`; продовий бутстрап `governance:seed_parameters` знято зрізом W1 разом із ключами емісії/Dynamic Tax. On-chain-шлях (`ProtocolParameters.sol` → воркер синку) знято зрізом W4 ([`01_03 §4`](01_03_Node_Rulings) ⊕ «П4 — W4»). **Межі** рядок несе лише власними колонками `min_value`/`max_value` (`validate :value_within_bounds`); оголошених меж колишніх on-chain-ключів (`SystemParameter::BOUNDS`, `before_validation :apply_declared_bounds`) більше немає — чотири ключі кривої слешингу пішли зрізом W2 (тег `pre-w2-cut-2026-12-03`), решта разом із константою — зрізом W1 (тег `pre-w1-cut-2026-12-04`); відсутність константи запінено в `spec/models/system_parameter_spec.rb`. Створення рядка не аудитується, зміна значення — так (ARCH.57, нижче).

> ⚡ **ІНВАРІАНТ ДОСТАВКИ [ARCH.104, 2026-08-19]: засіяний ключ мусить мати канал, яким його значення доходить до поведінки** — його читає код (`SystemParameter.current(:key)`); другого каналу (мапи on-chain-синку, з якої ключ виставляв DAO) з W4 немає. Правило не нове: `db/seeds.rb` оголошував його для Lorenz-ключів («запис, якого жоден споживач не читає, був би пасткою»), просто застосовувалось воно до однієї гілки — а вісім сусідніх рядків його порушували.
>
> 🔴 **Чому клас дожив: гейт над цією парою ІСНУВАВ і був зелений ЗА ПОБУДОВОЮ.** `GOV.3` звіряє `db/seeds.rb` ⟷ `PARAMETER_MAP`, але лише МЕЖІ ключів, які в мапі Є — рядок ПОЗА мапою для нього не існує взагалі. Тобто він чесно відповідає на «чи узгоджені спільні ключі», а читається як «сіди звірені»: перевірка ІСНУВАННЯ там, де дефект у ПОКРИТТІ. Вісь покриття тепер тримає окремий носій — `spec/quality/system_parameter_delivery_spec.rb`; він `GOV.3` не дублює. [⊕ 2026-12-03: GOV.3 знято зрізом W4 — межі мають один дім, і модель накладає його на кожен запис] [⊕ 2026-12-04: того дому (`BOUNDS`) більше немає — знято зрізом W1]
>
> ⚠️ **Периметр міряй ПРОГОНОМ, не переліком:** трекер називав пʼять ключів, вимірювач знайшов **вісім** — три хардверні (`vcap_*`, `low_power_mv`) були залишком шкали заряду, знятої ARCH.99, і в жодному переліку не стояли. Знято всі вісім; підстава кожного — вже ратифікований присуд (ARCH.99 · ARCH.102 · заборона рантайм-порога DCI в [`00_03`](00_03_TRL_Matrix_HIL_and_Beyond)), а для трійки пожежних додатково те, що `FRP`/`confidence` виносили `satellite_status` (до зрізу W3), тобто ДОКАЗ для страхової виплати: DAO-рухомий поріг доказу був би важелем на сам доказ, а не governance-ручкою.
>
> ⚠️ Стеля носія названа: читачі беруться ЛІТЕРАЛАМИ, тож споживача з обчисленим ключем скан не бачить — його оголошують у гейті (`DYNAMIC_READERS`) поіменно. ⊕ [W1] Після зрізу W1 множина порожня: єдиний такий споживач (`Treasury::MonitorService` — ключ із мапи гаманців) пішов разом із мінтом; наступного треба оголосити так само.

**Ключові поля:**

| Поле | Тип | Опис |
|------|-----|------|
| `key` | string | Унікальний ідентифікатор (`snake_case`, UNIQUE) |
| `value` | string | Серіалізоване значення параметра |
| `value_type` | string | Тип: `integer`, `float`, `decimal`, `string`, `boolean`, `json` |
| `category` | string | Категорія: `minting`, `alerts`, `general` (`tokenomics`/`insurance` знято зрізами W3/W1 разом із ключами; `lorenz` і `hardware` знято 2026-12-04 — писача не мали, а `lorenz` суперечив «констант Лоренца тут немає», FW.7; під `minting` сіється поріг газу якоря `oracle_min_balance_eth`) |
| `source` | string | Джерело: `default`, `admin`; `governance` — легасі рядків, синкнутих on-chain до W4 (писача немає) |
| `description` | text | Людський опис параметра |
| `min_value` | decimal | Мінімальне допустиме значення (опціональне) |
| `max_value` | decimal | Максимальне допустиме значення (опціональне) |
| `updated_by_id` | bigint | FK → User (хто оновив) |

**Публічний API:**
- `SystemParameter.current(:tree_silence_threshold_hours, default: 24)` — кешований lookup (TTL 24h), повертає typed value або default (default — і тоді, коли значення не читається як число свого типу). 🔴 Міняти значення — ЛИШЕ через модель (`update!`): кеш гасить `after_commit :invalidate_cache`, а raw-SQL лишає кешоване значення — і кешований ПРОМАХ (`MISS_SENTINEL`) — до 24 год (урок фліпу kill-switch INS.1, §🗄️ [`00_07`](00_07_Action_Plan_Tracker))
- `SystemParameter.current_values(tree_silence_threshold_hours: 24, oracle_min_balance_eth: 0.01)` — batch lookup кількох параметрів
- `SystemParameter.set("tree_silence_threshold_hours", "48", updated_by: admin, source: "admin")` — оновлення з аудит-трейлом: окрім row-колонок (`updated_by`/`source`), **[ARCH.57]** value-мутація (`after_update_commit if: :saved_change_to_value?`, концерн `Auditable`) пише tamper-evident рядок `system_parameter_changed` у **глобальний (org=nil) hash-ланцюг** AuditLog; bootstrap-create (seeds) свідомо не аудитується

**Валідації:**
- `key` — presence, uniqueness, format `/\A[a-z][a-z0-9_]*\z/`
- `value` — presence
- `value_type` — presence, inclusion
- `category`, `source` — presence, inclusion
- `value_within_bounds` — для `integer`/`float`/`decimal` значення, що не читається як число свого типу («0,05», «5 000», а для `integer` і «0.5»), — помилка й без меж; самі межі — за наявності `min_value`/`max_value`. ⚠️ Стеля: рядок, який консольний `set` створив без `value_type`, — `string`, і його модель не судить, тож читач числа бере його `Float(…, exception: false)` із падінням на дефолт (`Ethereum::StateAnchorService.min_balance_wei`, `TreeStalenessSweepWorker`)

**Кешування:** `after_commit :invalidate_cache`. Ключ: `"system_parameter:#{key}"`. TTL: 24 години.

**Використовується (read-path):** `TreeStalenessSweepWorker` (`tree_silence_threshold_hours`), `Ethereum::StateAnchorService` / `EthereumAnchorSamplerWorker` (`oracle_min_balance_eth`). Читачі ключів емісії й Dynamic Tax (`TokenomicsEvaluatorWorker.emission_threshold`, `BlockchainMintingService`) знято зрізом W1.

---

### `ProvisioningSession` — Сесія Factory Flashing (SEC.3)

**Включає:** `AASM`

**Призначення:** [SEC.3] Стан-машина однієї спроби Factory Flashing для одного пристрою. Енфорсить **2-Person Rule** ([`03_06 §5`](03_06_Factory_Flashing_and_Key_Provisioning)): оператор ініціює, супервайзер схвалює, лише тоді сесія виконується. Кожен перехід аудитований через FK на `users` + `AuditTrail`-записи від `FactoryFlashing::Session`. Перехід `approve` guard-нутий (`credentials_verified?`) — лише `approve_with_credentials!` (Argon2id-пароль і TOTP супервайзера; без активного MFA — відмова) досягає `supervisor_approved`; сирий `approve!` відмовляється ([`03_06 §5`](03_06_Factory_Flashing_and_Key_Provisioning)).

**Асоціації:**
- `belongs_to :operator, class_name: "User"`
- `belongs_to :supervisor, class_name: "User", optional: true`

**Ключові поля:**

| Поле | Тип | Опис |
|------|-----|------|
| `device_uid` | string | Wire-ідентифікатор пристрою, що провіжиниться (presence): Tree → деривований DID (rake приймає 24-hex UID і сам деривує, [FW.54]); Gateway → uid |
| `batch_id` | string | Ідентифікатор партії (presence) |
| `gilka` | string | Гілка провіжинингу: `"A"` (Protected Flash + RDP) / `"B"` (Secure Element; `se_serial_hex` обов'язковий) — `GILKAS = %w[A B]` |
| `rdp_level` | integer | Рівень RDP після flash — `RDP_LEVELS = [0, 1]`: L2 конвеєр не палить, його палять поза ним ([`03_05 §3.6`](03_05_Hardware_Symmetric_Crypto_and_Security), ⚖️ SEC.2 founder 2026-09-28) |
| `se_serial_hex` | string | 18 HEX (9-байт SE serial); presence лише для гілки B, format `/\A[0-9A-F]{18}\z/` |
| `flash_addr` | string | Адреса запису ключа (presence) |
| `firmware_version` | string | Версія прошивки (presence) |
| `state` | enum (AASM) | `pending / supervisor_approved / active / completed / failed` |
| `started_at` · `supervisor_approved_at` · `completed_at` | datetime | Часові мітки переходів |
| `error_message` | string | Причина `failed` |

**AASM (column: `state`, whiny_persistence):**

```
pending ──approve──► supervisor_approved ──start──► active ──complete──► completed
supervisor_approved/active ──fail_with(reason)──► failed
```

`approve` має guard `supervisor_present?` (`supervisor_id` присутній і ≠ `operator_id`).

`start` — окрема закомічена транзакція рівно перед першою незворотною командою (`FactoryFlashing::Session#claim!`): план і відмова до стирання схвалення не витрачають, відкат прошивки його не повертає. `active` без живого прогону — прогін, що обірвався без підсумку (SIGKILL, живлення хоста): продовжити його не можна, а наступна сесія тієї самої плати переводить його у `failed` і рахує його епоху ключа спаленою. Унікальності за `device_uid` немає; двом прогонам однієї плати зійтись не дає advisory-лок.

**Валідації:** `supervisor_must_differ_from_operator` (2-Person Rule); `gilka` inclusion `[A,B]`; `rdp_level` inclusion `RDP_LEVELS` (`[0, 1]` — L2 конвеєр не палить, ⚖️ SEC.2 2026-09-28); `se_serial_hex` format (18 HEX).

> Service-шар (orchestrator `FactoryFlashing::Session` + `MasterKeySource`/`CommandBuilder`/`Executor`/`SecureElementProvisioner`/`AuditTrail`, Rake CLI) — канон [`03_06 §5`](03_06_Factory_Flashing_and_Key_Provisioning); дзеркало у [`04_02`](04_02_Business_Logic_and_Services).

---

## 🌱 8. Seeds — Початковий Стан Системи

Порядок видалення при очищенні (від листя до кореня):

```
AuditLog, Session, ProvisioningSession
ActuatorCommand, MaintenanceRecord
TelemetryLog, GatewayTelemetryLog, AiInsight, EwsAlert
DeviceCalibration
Actuator, HardwareKey
Tree, TinyMlModel, TreeFamily
Gateway
BioContractFirmware, EthereumAnchor
SystemParameter
Cluster, User, Organization
```

**Початкові організації:** `Сосновий бір` + `EcoFuture Fund` (обидві `billing_email` — plus-адреси `SEED_EMAIL_BASE`, як і в користувачів)

**Початкові ролі:**
- `oracle.executioner@system.silkennet.com` — super_admin, системний бот (без org)
- `<база>+superadmin@…` — super_admin, **Григорій Сковорода** — єдиний актор БЕЗ організації
- `<база>+admin@…` — admin, «Сосновий бір» (access_level :organization), **Алішер Навої**
- `<база>+forester@…` — forester (access_level :field), **Тарас Шевченко**
- `<база>+subscriber@…` — subscriber (access_level :read_only), **Фарід Аттар**

> 📬 **Адреси демо-акторів більше не літерали — це plus-адресація від `SEED_EMAIL_BASE`** (2026-09-06). Доти вони стояли на доменах, яких не існує, тож жоден із двох поштових трактів — password-reset і critical-alert — не був перевірний на демо-даних: лист не мав куди долетіти. Тепер чотири РІЗНІ облікові записи (уніфікація `email_address` їх розрізняє) кладуть пошту в ОДНУ живу скриньку. ⛔ Сама база живе в ENV, не в дереві: особиста адреса в публічному AGPL-репозиторії дому не має; без змінної сід падає в навмисне недоставний сентинел (та сама форма, що `DeliveryChannels::SCAFFOLD_SENDER`). ⚠️ Стеля: доставними ці адреси стають лише після дротування ESP — сьогодні canopy біжить із `SILKENNET_SKIP_MAIL_TRANSPORT_CHECK=1`. Імена акторів добрано за ФОРМОЮ ролі, а не за рангом: підстава кожного стоїть коментарем у `db/seeds.rb`.

**Початковий Cluster:** "Черкаський бір" — `region: "Центральна Україна"`, `time_zone: Europe/Kyiv`, fire threshold: 60°C.

**Governance-параметри:**

Мусять сідатись **окремою idempotent rake-таскою** (НЕ через `db/seeds.rb`, бо той на слоті `production` fail-closed). Носій виклику з 2026-09-03 — `.kamal/hooks/post-deploy`: після КОЖНОГО `kamal deploy` (обидва слоти) він запускає в одноразовому контейнері `web`-ролі композицію продового bootstrap ([`00_07`](00_07_Action_Plan_Tracker) OPS.38):

```bash
bin/rails governance:bootstrap        # oracle_executioner (системний аудит-актор; без нього record_audit_trail!
                                      # системних дій мовчки не пише НІЧОГО) + ОДНА TreeFamily
                                      # (*Pinus sylvestris*; числа оголошено провізорними в самому рядку — ⚖️ 2026-09-03 OPS.38)
                                      # (governance:seed_parameters — UPSERT Dynamic Tax — знято зрізом W1)
```

Таска ідемпотентна (повторний запуск не дублює, актора не чіпає); `web`-роль обрано, бо її несе кожен деплой і вона не несе жодного підписного ключа — одноразовий runner ніколи не бутиться підписантом.

---

## 📊 9. Ключові Індекси

### Критичні індекси продуктивності

| Таблиця | Індекс | Тип | Призначення |
|---------|--------|-----|-------------|
| `ai_insights` | `idx_ai_insights_unique_report` | UNIQUE BTREE, `NULLS NOT DISTINCT` | analyzable + date + type + model_source — порожнє джерело теж рахується: генератор пише саме його [ARCH.59] |
| `ai_insights` | `idx_ai_insights_polymorphic_type_date` | BTREE | Пошук по типу та даті |
| `ai_insights` | `idx_ai_insights_reasoning_gin` | GIN (JSONB) | Containment-запити (`@>`) в JSONB полі reasoning |
| `ai_insights` | `idx_ai_insights_reasoning_fts` | GIN (tsvector) | Повнотекстовий пошук по `reasoning->>'description'` — використовується scope `search_reasoning` |
| `ai_insights` | `index_ai_insights_on_source_log_ids` | GIN | Пошук по масиву log IDs |
| `telemetry_logs` | `idx_telemetry_logs_bio_status_created` | BTREE (ONLY) | Фільтр аномалій |
| `gateway_telemetry_logs` | `idx_gateway_telemetry_logs_queen_uid_created` | BTREE (ONLY) | Зв'язок через uid |
| `actuator_commands` | `index_actuator_commands_on_idempotency_token` | UNIQUE | Захист від дублів |
| `maintenance_records` | `index_maintenance_records_on_user_id_and_submission_key` | UNIQUE | Одне подання — один візит [UI.18] |
| `actuator_commands` | `index_actuator_commands_on_expires_at` | PARTIAL | status IN (0,1) |
| `ethereum_anchors` | `index_ethereum_anchors_on_state_root` | UNIQUE BTREE | Дедуплікація state roots |
| `ethereum_anchors` | `index_ethereum_anchors_on_tx_hash` | UNIQUE PARTIAL (WHERE NOT NULL) | Lookup по TX hash |
| `ethereum_anchors` | `index_ethereum_anchors_on_status` | BTREE | Фільтр по статусу |
| `ethereum_anchors` | `index_ethereum_anchors_on_created_at` | BTREE | Хронологічна пагінація |
| `audit_logs` | `index_audit_logs_on_org_and_created` | BTREE DESC | Пагінація аудиту |
| `audit_logs` | `index_audit_logs_on_ip_address` | PARTIAL | ip_address IS NOT NULL |
| `bio_contract_firmwares` | `index_bio_contract_firmwares_on_is_active` | PARTIAL | is_active = true |

---

## 🗺️ 10. Карта Зв'язків

```
Organization
  ├── Users (restrict_with_error)
  ├── Clusters (restrict_with_error)
  │     ├── Trees (restrict_with_error)
  │     │     ├── HardwareKey (destroy)
  │     │     ├── DeviceCalibration (destroy)
  │     │     ├── TelemetryLogs (delete_all) ← PARTITION
  │     │     ├── EwsAlerts (delete_all)
  │     │     ├── MaintenanceRecords (delete_all)
  │     │     └── AiInsights polymorphic (delete_all)
  │     ├── Gateways (restrict_with_error)
  │     │     ├── HardwareKey (destroy)
  │     │     ├── GatewayTelemetryLogs (delete_all) ← PARTITION
  │     │     ├── QattEnvelopes (restrict_with_error)
  │     │     ├── Actuators (destroy)
  │     │     │     └── ActuatorCommands (delete_all)
  │     │     └── MaintenanceRecords (restrict_with_error)
  │     ├── EwsAlerts (delete_all)
  │     └── AiInsights polymorphic (delete_all)
  └── AuditLogs (restrict_with_error) ← журнал переживає Org [ARCH.57]

User
  ├── Sessions (destroy)
  ├── MaintenanceRecords (restrict_with_error)
  └── AuditLogs (restrict_with_error)

TreeFamily
  └── Trees (restrict_with_error)

Polymorphic:
  AiInsight.analyzable → Tree | Cluster
  MaintenanceRecord.maintainable → Tree | Gateway
  AuditLog.auditable → any model
  HardwareKey → Tree (via did) | Gateway (via uid)
```

> 🧱 **Чому діти кластера — `restrict_with_error`, а не `nullify`: `clusters.id` не є ідентифікатором рядка, він є ФАБРИЧНО-ЗАМОРОЖЕНОЮ КООРДИНАТОЮ ЮНІТА** (⚖️ 2026-07-30, [ARCH.76]/[SEC.26]). Він одночасно HKDF-salt прошитих `KPUB` (публічний ключ печатки OTA; до 2026-10-06 — симетричний `K_ota`, [`03_06 §4`](03_06_Factory_Flashing_and_Key_Provisioning)) і `KEYB` — незмінних після RDP-lock, бо в salt немає епохи, тож «ротація кластерного ключа» без зміни master неможлива В ПРИНЦИПІ — **і** координата історичних MRV-груп (`telemetry_subtree_roots` групує по ПОТОЧНОМУ `trees.cluster_id`). Отже головний потерпілий від знищення рядка — не дерева, а **пруф і ключ**: занулення стирає реєстр salt-значення й робить `unprovable` усі минулі якорі групи. ⚠️ Аналогія «як на `maintenance_records`» тут НЕ працює: усі наявні `restrict_with_error` захищають ДОКАЗИ (контракти · журнали · історія ремонтів), жоден не захищає сам фізичний АКТИВ — це перший.
>
> ⚖️ **Сам присуд (2026-07-30): сирота — дерево чи шлюз із `cluster_id IS NULL` — не є станом предметної області, а артефактом CRUD-каскаду для операції, якої в домені немає.** Тому політики не несуть гілки `OR cluster_id IS NULL` (того дня знято з чотирьох), а дефолт бази — `restrict_with_error`.
>
> ⛔ **Наслідок, який знімає найприроднішу майбутню пропозицію: «перемістити дерево в інший кластер» НЕ ІСНУЄ як software-операція і не може існувати.** Ключі лежать у флеші, після RDP-L2 SWD мертвий, анкер упресований у ксилему — тож обидва кінці вже канонізовані окремо: `decommission!` старого юніта ⊕ factory-provision нового з новим DID. Єдина життєздатна форма «переносу» — кластер ЦІЛКОМ між організаціями (паперова: `organization_id` + новація контрактів; ⊕ ресинк денормалізованого `wallets.organization_id` — до зрізу W1), і вона `destroy` не потребує, тобто `restrict` її не блокує. **Не проєктуй tree-transfer: він не відкладений, він неможливий.**
>
> ⛔ **І дзеркальна пропозиція, теж зважена: чотири «роботи» кластера — тенансі · контракт · крипто-домен · MRV-група — НЕ чотири сутності.** Це чотири проєкції ОДНІЄЇ координати в різні моменти часу (зараз / строк дії / фабрика / момент якоря). Розщеплювати не треба: фізика тримає їх злитими, а операцій розриву не існує.

---

## 🏗️ 11. Архітектурні Принципи БД

| Принцип | Реалізація |
|---------|-----------|
| **Hot Path без валідацій** | `TelemetryLog`, `GatewayTelemetryLog` — валідації в сервісі, не в AR |
| **Денормалізація для N+1 Kill** | `latest_stress_index`, `latest_voltage_mv`, `active_trees_count`, `health_index` (⛔ `entropy_score` вибув — знято писача, тракт `entropy_anomaly` І саму колонку: у схемі її вже немає, провенанс мінус-рядка — шапка `db/migrate/*_init_consolidated.rb`) |
| **GREATEST для race conditions** | `mark_seen!` в Tree та Gateway — атомарне оновлення без дублів |
| **delete_all для масових таблиць** | Телеметрія, тривоги, логи, ActuatorCommands — уникнення OOM при DELETE |
| **restrict_with_error для фінансів** | Users — захист аудит-слідів (⊕ `NaasContract` знято з договором NaaS, ARCH.123) |
| **Партиціонування по місяцях** | telemetry_logs, gateway_telemetry_logs — **прунінг ЗАПИТІВ** (планувальник пропускає непотрібні листи). SSOT — `PartitionMaintenanceWorker::PARTITIONED_TABLES` (2 таблиці; `blockchain_transactions` знято зрізом W1). ⚠️ НЕ «прунінг старих даних» — це інша спроможність, і її НЕМА: `DETACH`/`DROP PARTITION` в `app/`/`lib/` нуль (ручний DETACH — лише рунбук [`06_06 §5.5`](06_06_Disaster_Recovery_and_Backup)), воркер партиції лише СТВОРЮЄ; ширину вікна ухвалено (⚖️ 2026-11-04, 24 міс., «архівувати → звірити → DROP» — `DOC.8` у [`04_01 §3`](04_01_Data_Models_and_Entities)), а механізму її виконання ще не існує ([`05_04`](05_04_Ethereum_L1_State_Anchor) це визнає). Тобто листів стає +1 щомісяця назавжди, доки його не збудують. ⚠️ **Ключ прунінгу парситься `Time.zone.iso8601`, ніколи голим `Time.iso8601`** [ARCH.92]: другий читає зону ПРОЦЕСУ, тож рядок без суфікса зсуває СЕКУНДНЕ вікно на UTC-офсет хоста — і промах тут не сповільнює, а віддає порожньо (`first!` → `RecordNotFound` повз наявний `rescue`). Хелперів звертання за відомим рядком із W1 немає (§3, блок [S6.16]); хто поверне їх, мусить вимагати, щоб рядок НІС ЧАС: `Time.zone.iso8601` приймає голу дату як північ, тобто дав би вікно навколо 00:00:00. Механізм і посайтові присуди → [`04_03 §1.3б`](04_03_REST_API_v1_Reference) |
| **Counter Cache** | `active_trees_count` в Cluster — уникнення COUNT на мільйонах рядків |
| **Поліморфізм** | AiInsight, MaintenanceRecord, AuditLog |
| **PostGIS GIST** | Cluster.geo_boundary — O(log n) геопросторовий пошук |
| **AR Encryption + In-Process LRU Cache** | HardwareKey.aes_key_hex — шифрування в БД + `cached_binary_key` у in-process LRU (SinLruRedux, max 10 000 entries). Ключі не залишають Ruby-процес (Zero Network Exposure) |
| **BigDecimal в JSONB** | TinyMlModel accuracy_score/threshold — уникнення Float похибок |
| **Partial Index для sparse поля** | `ethereum_anchors.tx_hash WHERE tx_hash IS NOT NULL` — виключає рядки без tx_hash (прецедент `blockchain_transactions.tx_hash` знято зрізом W1) |
| **Вкладення декларує МЕЖІ** [SEC.27] | Кожне наше Active-Storage-вкладення оголошує `content_type` + `size`, а колекційне (`has_many_attached`) — ще й `limit`. 🔴 Дефект тут — **відсутність рядка**, тож ані греп, ані ревʼю його не бачать: голий `has_one_attached` читається як завершений код, доки хтось не покладе у сховище довільний блоб. Носій — `spec/quality/attachment_validation_discipline_spec.rb`: множину бере з рантайму (`attachment_reflections`), тож нове вкладення входить у периметр самим фактом оголошення; периметр — `app/models` (фреймворкові вкладення ActionText/ActiveStorage/ActionMailbox свідомо поза ним). ⚠️ Гейт судить НАЯВНІСТЬ валідатора, ніколи його ЗМІСТ — доречність allow-list лишається на ревʼю |

---

### PII-реєстр — які колонки несуть персональні дані [SEC.18]

🔴 **Навіщо реєстр, коли колонки й так описані в таблицях моделей вище.** Три різні
обовʼязки читають ОДИН перелік і доти виводили його кожен по-своєму: RoPA Art.30
(реєстр processing-активностей), DSAR-експорт Art.15/20 (що саме віддати субʼєкту)
і retention-TTL (для чого взагалі потрібен строк). Розсипаний по тридцяти таблицях,
цей перелік не має способу бути ПОВНИМ — і саме повнота тут є вимогою, а не
охайністю.

⚠️ **Класифікація — ДЕКЛАРАЦІЯ ЛЮДИНИ, не вивід регексу.** Механічний свіп по іменах
колонок дає й хибні позитиви: `maintenance_records.biomass_passport_tx_hash` збігався на слові
«passport», хоч був TX-хешем Puro.earth (колонку знято міграцією W5 `RemoveW5VendorColumns`). Тому кожен рядок нижче
несе ПІДСТАВУ, а гейт судить наявність рядка, ніколи його правильність.

| Таблиця · колонки | Клас | Підстава й наслідок |
|---|---|---|
| `users` — `email_address` · `first_name` · `last_name` · `push_token` · `otp_last_used_at` | **PII (ядро)** | Прямі ідентифікатори живої людини. Усі скрабляться з логів (`filter_parameters`); `recovery_codes` і `password_digest` — креденшели, не PII, але видаляються тим самим ходом; так само `audit_pii_key` — не PII, а секрет СТИРАННЯ (ключ crypto-shredding рядка `audit_logs` нижче), і його знищення та стирання — одна дія |
| `sessions` — `user_id` · `ip_address` · `user_agent` | **PII (слід входу)** | Обидва `validates presence`, тобто заповнені ЗАВЖДИ. Стирання сесій — найдешевша половина erasure: таблиця не append-only |
| `audit_logs` — `ip_address` · `user_agent` · `user_id` | 🔴 **PII в APPEND-ONLY → crypto-shredding** | Ядро напруги з [`ARCH.57`](00_07_Action_Plan_Tracker): ланцюг tamper-evident, тож рядок не видаляють і не переписують. ✅ **Форму erasure обрано — B, crypto-shredding (⚖️ founder 2026-11-04):** `ip_address`/`user_agent` пишуться ШИФРОТЕКСТОМ під ключем субʼєкта `users.audit_pii_key` ДО хешу, тож `Gdpr::AnonymizeUserService` стирає їх знищенням ключа в тій самій транзакції, а ланцюг верифікується далі (спеки пінять обидві половини). `user_id` лишається і вказує на tombstone-рядок `users`. 🔒 **Стелі:** (1) стерто з БАЗИ, не з бекапів — копія ключа в знімку живе стільки, скільки знімок (строк — retention, ⚖️ SEC.18); (2) рядки, записані відкритим текстом ДО 2026-11-04, ключем не стираються — вони існують лише на слотах, старших за печатку (production-бази тоді не було); (3) чи вважається це «erasure» за Art.17 (Recital 26) і підстава для решти рядка — юр-питання SEC.18, не код |
| `maintenance_records` — `user_id` · `attested_by_id` · `edited_by_ids` · `latitude` · `longitude` · `notes` · `labor_hours` · `parts_cost` | **PII (слід роботи)** | Де, коли й скільки працювала людина, що написала, хто підписав і хто правив. Координати — місце ВИКОНАВЦЯ в мить дії, а не дерева. Рядок є доказом і стирання його не чіпає (`Gdpr::AnonymizeUserService`): авторство перестає називати людину, бо затерто сам рядок `users`. `notes` — вільний текст, тож у ньому може бути що завгодно |
| `ews_alerts` — `assigned_to_id` · `resolved_by` · `resolution_log` | **PII (слід дій)** | Хто взяв тривогу, хто закрив і якими словами. Рядка в `audit_logs` ні взяття, ні закриття не пишуть, тож тут єдиний слід |
| `actuator_commands` — `user_id` | **PII (слід дій)** | Хто дав команду пристрою, якого змісту й на скільки. NULL — команду дала система |
| `provisioning_sessions` — `operator_id` · `supervisor_id` | **PII (слід дій)** | Хто прошивав плату й хто погодив другим підписом |
| `system_parameters` — `updated_by_id` | **PII (слід дій)** | Хто востаннє змінив параметр; історію змін несе `audit_logs` від імені тієї ж людини |
| `organizations` — `billing_email` | **PII (умовно)** | Для ФОП/одноосібного власника платіжна адреса Є персональними даними; для ТОВ — ні. Клас залежить від контрагента, тож поле трактується як PII за замовчуванням |
| `gateways` — `ip_address` | **Межовий: пристрій** | Спостережений CGNAT/Starlink-egress ШЛЮЗА, не людини (§3). Лінкується з оператором ділянки опосередковано, тож не PII-ядро, але й не «нічого» — потрапляє в RoPA як дані пристрою |
| ⚫ `wallets` · `organizations` — `crypto_public_address`; `blockchain_transactions.to_address` | — | Псевдонімні адреси публічного ланцюга — колонки й таблиці знято зрізом W1 (DOC-T.131, 2026-12-04) |
| ActiveStorage-блоби `maintenance_records.photos` — **EXIF усередині файла** (GPS · timestamp · модель телефона) | 🔴 **PII поза колонками** | Смартфонний кадр везе координати й час ТЕХНІКА в самому JPEG — поверхня, якої не бачить жоден колонковий свіп. ⚖️ [SEC.18, 2026-08-20]: **стрип із ПОКАЗУ, оригінал ТРИМАЄМО** — variant `:thumb` (єдина поверхня показу глядачам) іде `saver: { strip: true }`, оригінал лишається незачепленим свідомо: EXIF-геотег є потенційним незалежним доказом «технік був на місці» (Anti-Sofa-Repair, ⚖️ [`00_07`](00_07_Action_Plan_Tracker) UI.7), і глобальний стрип знищив би його незворотно. Носій обох половин — `spec/models/maintenance_record_photos_exif_spec.rb` (mutation-verified: знятий strip червонить variant-половину). 🔴 **Два НАСЛІДКИ, що з цього ⚖️ природно виводяться, кодом СПРОСТОВАНІ — сам присуд стоїть, падають саме вони.** (а) Erasure блоб **НЕ чіпає**: `Gdpr::AnonymizeUserService` свідомо не торкається `maintenance_records` (Evidence Protocol `guard_evidence_purge!` тримає фото `repair`/`installation` незнищенними — його власний докблок називає це стелею й ⚖️), тож EXIF-геотег техніка **переживає його власне стирання**, а не помирає з блобом. (б) DSAR-експорт віддає **лише метадані запису** (`filename`/`byte_size`/`content_type`/`created_at` — `Gdpr::DataExportService`), не байти й не EXIF. Обидва факти вже правильно названі в [`dpia_art35.md`](protocols/legal/dpia_art35.md) R2 («оригінали, які неможливо видалити», захід M7) — тобто розходився саме цей реєстр, і в бік, що ЗАВИЩУЄ нашу відповідність. Напруга «доказ ⊥ erasure» тут — та сама, що для `audit_logs` вище, лише на ДРУГІЙ поверхні, і присуд у неї ОКРЕМИЙ: журнал свою форму дістав (crypto-shredding, 2026-11-04), фотодоказ — ні ([`00_07`](00_07_Action_Plan_Tracker) SEC.18) |

| `trees` — `latitude` · `longitude`; `clusters` — `geojson_polygon` (→ похідна `geo_boundary`) | 🔴 **PII через ПЕРЕ-ІДЕНТИФІКАЦІЮ (quasi-identifier)** | Самі по собі це координати ДЕРЕВА, не людини — і саме тому клас довго читався як «не PII». Але гранулярна геометрія ділянки × **публічний кадастр** дає власника: smart-meter-клас, де неособові виміри стають особовими через зовнішній довідник. Наш власний research рахує тут **щонайменше три критерії EDPB WP248** (location data · systematic monitoring · innovative tech) при порозі «2+ = DPIA required», тобто це high-risk processing, і DPIA потрібен **ДО** обробки, а не заднім числом ([`b2b_readiness.md`](protocols/business/b2b_readiness.md) §2.2). ✅ DPIA написано 2026-08-21 — [`dpia_art35.md`](protocols/legal/dpia_art35.md), де ця пара є ризиком R1; ⚠️ технічної мітигації (огрублення) в коді НЕМАЄ, і DPIA кваліфікує це як питання Art.5(1)(c), не як покращення. ⚠️ **Пара невидима носію ДВІЧІ, кожен раз іншою стелею:** `latitude`/`longitude` немає в PII-патерні (стеля 2 — «патерн ловить ІМЕНА»), а `geojson_polygon` це JSONB (стеля 1), і `geo_boundary` ще й `GENERATED ALWAYS AS`. Тому рядок тут — ЄДИНИЙ спосіб, у який ці колонки взагалі потрапляють у три обовʼязки; стан → [`00_07`](00_07_Action_Plan_Tracker) SEC.18 |

**Виконавча форма реєстру [SEC.18]:** DSAR-експорт = `Gdpr::DataExportService` (кожне місце бази, що вказує на людину; креденшели й дані інших людей свідомо поза віддачею — докблок) + self-service `GET /account_security/data_export`; erasure = `Gdpr::AnonymizeUserService` + self-service `DELETE /account_security/erase` (⚖️ 2026-08-21, step-up на пароль). ⚠️ Двері **асиметричні навмисно**: експорт ідемпотентний і відкритий кожному, стирання незворотне, тож його гард **fail-CLOSED** — акаунт без `password_digest` дістає 422, а не пропуск, і для нього лишається лише операторський шлях ([`04_02 §5`](04_02_Business_Logic_and_Services)). Парність зі СХЕМОЮ тримають два гейти з одним іменним патерном: `pii_register_spec` (схема↔цей реєстр) і schema-parity приклад у `spec/services/gdpr/data_export_service_spec.rb` (схема↔віддача) — нова PII-колонка `users` червонить обидва, доки не дістане і рядка, і рішення про експорт. Ті самі дві спеки судять і другу ознаку — ЗОВНІШНІЙ КЛЮЧ на `users`: таблиця, що вказує на людину, мусить мати рядок тут і розділ в експорті. Імʼя колонки цього не каже (`resolved_by`, `operator_id`), тож до 2026-12-25 чотири такі таблиці не мали ні того, ні того. ⚠️ Стеля: масив чи JSONB із номерами людей зовнішнього ключа не має (`maintenance_records.edited_by_ids`, `audit_logs.metadata`) — їх вносять руками.

🔒 **Чого цей реєстр НЕ вирішує:** строки зберігання (⚖️ per-юрисдикція,
[`00_07`](00_07_Action_Plan_Tracker) SEC.18) і законну підставу обробки — вони належать
RoPA й політиці, не схемі. Тут лише ВІДПОВІДЬ НА «що саме ми тримаємо».

✅ **Носій — `spec/quality/pii_register_spec.rb`:** кожна колонка, що збігається з
PII-патерном у `db/structure.sql`, мусить бути КЛАСИФІКОВАНА тут. Нова колонка з
іменем `*_email`/`*_phone`/`ip_address`/… не проходить мовчки — і саме мовчазний
прохід є тут дефектом, бо повнота реєстру і є його змістом.

🔒 **Друга стеля тієї самої таблиці — ВМІСТ `audit_logs.metadata` [SEC.18, DPIA захід M6
проти ризику R7].** Реєстр вище класифікує КОЛОНКИ, а `metadata` — JSONB, тож його вміст
лежить поза периметром `pii_register_spec` **за побудовою** (та сама «стеля 1», якою вище
ховається `geojson_polygon`). Рядок журналу append-only і хешується в ланцюг, тож вільний
текст у ньому не стирається — крипто-шредінг накриває лише `ip_address`/`user_agent`. Тому
єдиний ключ, що ніс ВІЛЬНИЙ текст, звужено окремо: ✅ **`error` несе КОД**
(`Web3::TransactionErrorClassifier`, ⚖️ 2026-08-27), бо `error_message` заповнюється
`e.message` довільного винятку — чужим RPC-тілом, URL, текстом Kredis. **Форму обрано за
напрямком дефолту на НЕЗВОРОТНІЙ поверхні:** `truncate` ріже довжину, не природу; redaction
за патернами **fail-OPEN за побудовою** (що не збіглося — те їде); класифікація єдина
**fail-CLOSED** — невідоме стає `:unknown` і не виносить жодного байта. Повний текст
лишалась у `blockchain_transactions.error_message` під retention/erasure (таблицю знято зрізом W1), тобто діагностику
переадресовано, не втрачено.
⊕ [DOC-T.131 · W1] Писача ключа `error` (аудит статусу `BlockchainTransaction`) і сам
`Web3::TransactionErrorClassifier` знято разом із мінтом · тіло — тег `pre-w1-cut-2026-12-04`; ✅ вище —
запис свого дня. Правило форми (вільний текст у `metadata` — лише класифікацією, fail-CLOSED) чекає
наступного писача.
⊕ [DOC-T.131 · W5] Доти ціну стелі робив максимальною публічний пін (`Filecoin::ArchiveService`
→ IPFS): запінене не стирається фізично. Пін знято зрізом W5 разом із його носіями — переліком
ключів `AuditLog::ARCHIVED_METADATA_KEYS`, відмовою на межі піна й прапором `archive:`; другий
канал того ж піна (`telemetry_summary`, речення `AiInsight#summary` з `cluster.name`) закрили
ще 2026-08-27, піднявши магнітуду в `reasoning.fraud_trees` (картка `AiInsight` §7). Канарка
09-05…09-07 устигла запінити 423 рядки (вимір 2026-09-07; ⊕ 2026-12-25 вміст переглянуто: усі за 6 вересня, переходи вигаданих транзакцій, без імен, пошти, IP і номерів користувачів — [`dpia_art35`](protocols/legal/dpia_art35.md) R7) — копії в чужих вузлах поза нашою владою; власний пін в акаунті зняти можна.


## 🧭 12. SSOT Drift Register (Doc ↔ Schema Sync)

> **Принцип:** `db/structure.sql` після `db:migrate` — authoritative reality схеми; 04_01 — її SSOT-опис. Загальний метод drift-resolution (schema-ahead → онови док; doc-ahead → задача в [`00_07`](00_07_Action_Plan_Tracker); не «допишу до 04_01 потім») — [`00_06`](00_06_SSOT_Documentation_Standard) + скіл `ssot-maintenance`. Дзеркало для service-шару (сервіси/воркери/ENV, інший скоуп) — [`04_02 §13b`](04_02_Business_Logic_and_Services).

**Механічні інваріанти — ✅ enforced by `scripts/model_doc_sync.rb`** (CI `docs.yml` тригериться і на `docs/`, і на `app/models/**`, тож дрейф ловиться з обох боків; локально — `ruby scripts/model_doc_sync.rb`):

1. Model-файли (`app/models/**`, мінус `application_record` / `concerns/`) ⟷ код-спан-заголовки `### Model` у §2..§7 — рівно 1:1.
2. Concern-файли (`app/models/concerns/`) ⟷ код-спан-заголовки `### Concern` у §1.
3. `PartitionMaintenanceWorker::PARTITIONED_TABLES` ⟷ згадки таблиць у §0 + §11.

⊕ **І цей документ стереже ще одна вісь того самого скрипта — перевірка 5, заведена [SLASH-1]:** значення `EwsAlert` `enum :alert_type` ⟷ згадка КОЖНОГО тут, бо незадокументований тип є незадокументованим ВХОДОМ у незворотний `slash()`. ⛔ Оголошена стеля — гейт судить ЗГАДАНІСТЬ ключа, ніколи правильність його підстави. (Нумерація 4-ї перевірки пропущена свідомо: вона про [`04_02`](04_02_Business_Logic_and_Services), не про цей документ.)

> Раніше це був ручний «drift register» з датованим логом виправлень — він мовчки протух (заявляв 35 моделей при 36 файлах), тож логіку винесено у скрипт-гейт; історія виправлень живе в git.

🔴 **Четвертий інваріант має ІНШУ природу — його не можна загейтити, і це не пропуск, а властивість предмета** (OPS.27). Дамп схеми ПРИБИРАЄ рядки так само легко, як додає, і **легітимне видалення колонки статично не відрізнити від дрейфу dev-БД**: обидва дають валідний `structure.sql`, який спокійно комітиться, а зникнення виявляється вже як відсутня поведінка. Тому носій тут не гейт, а **показ**: `db:schema:dump` сам друкує прибрані рядки (`lib/tasks/migration_hygiene.rake`), щойно їх стає ≥3 — поріг узято з виміру, бо нормальний дамп прибирає один-два (сам блок `schema_migrations`), тоді як реальні події давали десятки й сотні. Він нічого не забороняє й не має права падати; його робота — зробити зникнення видимим у мить, коли воно стається, а не через тиждень.

**Решта (ручний семантичний аудит, [`00_06 §3.0`](00_06_SSOT_Documentation_Standard), поки не автоматизовано):** кожна `include AASM`-модель має state-перелік у своєму §; поліморфні `_type/_id` пари §10 «Карта Зв'язків» ⟷ реальні колонки `structure.sql`.

> **Поза скоупом (за дизайном, не drift):** Active Storage (`active_storage_*`), `schema_migrations` / `ar_internal_metadata` — framework-інфра; документується inline-згадками у моделях (`Organization.logo`, `MaintenanceRecord.photos`), не як окремі сутності.