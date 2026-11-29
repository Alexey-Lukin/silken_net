# 04_02: Бізнес-Логіка та Сервіси

## 🎯 Мета

Зафіксувати повний реєстр бізнес-логіки Rails-моноліту як Єдине Джерело Істини (SSOT). Документ описує всі **Service Objects** та **Sidekiq Workers**: їхні вхідні дані, відповідальність та вихідні ефекти. Слугує картою поточних сервісів для запобігання дублювання логіки під час розробки нових фіч і REST API (04_03).

---

## ✅ Статус

- **Поточний TRL:** TRL 8 — System Qualified / Mainnet Ready.
- **Обґрунтування:** Заглушки (dClimate, Puro.earth) замінено на бойові Web3/HTTP-клієнти. ⚠️ **«Клієнт бойовий» ≠ «канал живий», і різницю тут довелось купити виміром [ARCH.118]:** dClimate-база більше не одна на вендора (§13-рядок), Puro перецілено, Hadron не має адресата взагалі. TRL-8 тут стверджує зрілість НАШОГО коду; досяжність чужих ендпоінтів він не стверджує й стверджувати не може. Бізнес-логіка пройшла параноїдальний AI-аудит: повністю усунуто пастки `Network-in-Transaction`, витоки пам'яті (OOM) та ризики подвійної витрати (Double-Spend). Воркери fault-tolerant; money-path idempotency **шарова** — status guards / pessimistic lock (concurrent) + [ARCH.45] durable intent-marker + in-flight guard на on-chain↔DB crash-window (§4 / §10 / §11). **Примітка:** Chainlink dispatch демоутнуто до local correlation-marker **[ARCH.53]** — on-chain `sendRequest` вилучено (DON-callback unwired; LINK-cost без відповіді); мінт іде PATH 2 tokenomics, callback-endpoint live для майбутнього PATH 1.
- **Відкрите:** Planned-сервіси (Cross-Registry → ARCH.5; маркетплейс Forester Guild — ⚫ won't-do, E.20 — §13b) → [`00_07`](00_07_Action_Plan_Tracker); §13b doc↔code синхронність — enforced `model_doc_sync`-гейтом ([`00_06 §3`](00_06_SSOT_Documentation_Standard)), не ручний моніторинг.

---

## 🔗 Cross-references

| Ресурс | Опис |
|--------|------|
| [`04_01` — Data Models and Entities](04_01_Data_Models_and_Entities) | Схема БД (моделі під сервісами) |
| [`05_02` — Proof of Growth Pipeline](05_02_Proof_of_Growth_Pipeline) | Proof-of-Growth пайплайн (порядок сервісів) |
| [`03_05` — Hardware Symmetric Crypto and Security](03_05_Hardware_Symmetric_Crypto_and_Security) | Апаратне шифрування, HKDF ключі |
| [`00_07` — Action Plan Tracker](00_07_Action_Plan_Tracker) | Open backlog (Planned services: ARCH.5) |

### Конвенція впорядкування розділів

1. **Spine** (§1–§9): Service Objects, згруповані за **доменом відповідальності** (Telemetry → AI/Analytics → Polygon → Verification → Contracts → Emergency → Hardware/Security → Finance Oracles). Усередині домену — за порядком виконання у Proof-of-Growth pipeline (раніше зустрічається у потоці → раніше у документі).
2. **Multi-chain rails** (§10): сервіси для не-Polygon мереж (Solana, Celo, Ethereum L1, Filecoin, The Graph, dClimate, Hadron) — окремою секцією, бо вони побудовані по тому ж API-патерну (`Web3::RpcConnectionPool` + `Eth::Contract` / `Web3::HttpClient`).
3. **Workers Registry** (§11): з групуванням за **чергами Sidekiq** у строгому порядку дренування (uplink → … → low), а не за доменом. Це навмисне — спрощує діагностику hot path.
4. **Call Chains, External Deps, Planned, Math/Security** (§12–кінець): horizontal cross-cuts і RFC-секції.

> 🔴 **Мітка `[MAINNET READY]` судить НАШ КОД, і нічого не каже про ЧУЖИЙ КАНАЛ.** Вона означає: сервіс написаний під продову мережу, а не під заглушку. Вона **НЕ** означає, що зовнішній канал досяжний, що акаунт заведено, що креденшли видані або що інтеграція коли-небудь проходила наскрізь. Приклад стоїть поруч у цьому ж доці: `PuroEarth::PassportService` несе мітку, а `ORACLE_PURO_PRIVATE_KEY` є activation-gated і не заданий ніде. ⚠️ **Підміна вже стріляла назовні:** [`carbon_registry_matrix.md`](protocols/business/carbon_registry_matrix.md) двічі читав мітку як «канал уже працює» — у документі, який читає партнер. Клас — один токен, два домени; сестра-форма для колонки «Статус» — скіл `ssot-maintenance` §Guard-craft #131.

> **Anti-pattern, якого уникаємо:** змішувати порядок «домен» та «черга» в одній секції. Якщо сервіс і воркер живуть в одному домені — сервіс описаний у §1–§10, воркер — у §11, поєднані cross-reference у `Тригер` / `Сервіси`.

---

## 📑 Зміст

<!-- TOC:AUTO:START -->
- [1. Архітектурні Засади](#-1-архітектурні-засади) — базові класи, Web3 utility layer
- [2. Домен: Телеметрія (Telemetry)](#-2-домен-телеметрія-telemetry) — `TelemetryUnpackerService`, `AlertDispatchService`
- [3. Домен: AI та Аналітика (AI & Analytics)](#-3-домен-ai-та-аналітика-ai--analytics) — Insights, Attractor, SeedDerivation, GeoUtils, Chronicle
- [4. Домен: Блокчейн — Polygon (Primary Chain)](#-4-домен-блокчейн--polygon-primary-chain) — Minting, Burning, Audit, Rollback, Puro.earth, Etherisc
- [5. Домен: Верифікація та Ідентичність (Verification & Identity)](#-5-домен-верифікація-та-ідентичність-verification--identity) — IoTeX, peaq, Chainlink, Ed25519
- [6. Домен: NaaS Контракти (Contract Management)](#-6-домен-naas-контракти-contract-management) — Contract health/termination
- [7. Домен: Надзвичайне Реагування (Emergency Response)](#-7-домен-надзвичайне-реагування-emergency-response) — `EmergencyResponseService`
- [8. Домен: Апаратне Забезпечення та Безпека (Hardware, IoT & Security)](#-8-домен-апаратне-забезпечення-та-безпека-hardware-iot--security) — HardwareKey, OTA-печатка, OtaPackager, **WeakKeyDetector**, **Web3NetworkGuard**, **EncryptionKeyGuard**
- [9. Домен: Фінансові Оракули (Finance Oracles)](#-9-домен-фінансові-оракули-finance-oracles) — порожній: курсу протокол не тримає
- [10. Домен: Мультичейн — Паралельні Рейки (Multi-chain)](#-10-домен-мультичейн--паралельні-рейки-multi-chain) — Solana, Celo, Hadron, Ethereum L1, Filecoin, The Graph, dClimate, Treasury
- [11. Реєстр Воркерів (Workers Registry)](#-11-реєстр-воркерів-workers-registry) — групування за чергами
- [12. Карта Ланцюгів Викликів (Call Chains)](#-12-карта-ланцюгів-викликів-call-chains)
- [13. Зовнішні API Залежності](#-13-зовнішні-api-залежності)
- [13b. SSOT Drift Register (Doc ↔ Code Sync)](#-13b-ssot-drift-register-doc--code-sync)
- [Forester Guild — Proof-of-Physical-Work (design-RFC, маркетплейс ⚫ won't-do)](#-forester-guild--proof-of-physical-work-design-rfc-маркетплейс--wont-do)
- [Додаткові Матеріали](#додаткові-матеріали) — math, security principles, RSpec coverage
<!-- TOC:AUTO:END -->

---

## 🏗️ 1. Архітектурні Засади

### Базові класи

| Компонент | Файл | Призначення |
|-----------|------|-------------|
| `ApplicationService` | `app/services/application_service.rb` | Базовий клас для всіх сервісів. Надає `.call(...)` → `new(...).perform` template. |
| `ApplicationWeb3Worker` | `app/workers/application_web3_worker.rb` | Базовий **модуль** (не клас) для всіх блокчейн-воркерів. Включає: RPC rate limiter (50 rps), уніфіковану обробку помилок (HTTPX/Net timeouts), partition-pruned lookups: `find_telemetry_log_with_pruning(id, created_at_iso)` та `find_blockchain_tx_with_pruning(id, created_at_iso)` — обидва додають `created_at` у `WHERE` для уникнення Global Partition Scan по RANGE-партиціонованих таблицях. |
| `Web3CircuitBreaker` | `app/workers/concerns/web3_circuit_breaker.rb` | **[NEW]** ActiveSupport Concern із 3-state Circuit Breaker (`:closed` → `:open` → `:half_open`). `FAILURE_THRESHOLD=5` послідовних помилок → `OPEN_TIMEOUT=300с` (5 хв) fail-fast. Стан зберігається в `Rails.cache` (Solid Cache) — працює між Sidekiq-процесами та серверами. Розпізнає transient errors: `HTTPX::TimeoutError`, `Net::ReadTimeout`, `Errno::ECONNREFUSED`, `Web3::HttpClient::RequestError` + wrapped custom errors (`transient_cause?` перевіряє `Exception#cause` рекурсивно). 🔴 **[ARCH.62, 2026-09-23] Відповідь вузла про НАШ запит (`Web3::NodeAnswer.answered?` — прямо чи в ланцюгу `cause`) збоєм НЕ рахується:** ключ спільний між процесами, тож пʼять «insufficient funds» поспіль закривали б `polygon_rpc`, тобто мінт, усьому флоту на `OPEN_TIMEOUT`. Prometheus metric: `CIRCUIT_BREAKER_REJECTIONS`. Raises `CircuitOpenError` при відкритому circuit → **fail-fast**, далі Sidekiq native retry (власний backoff). **Свідомо БЕЗ `perform_in`-self-reschedule** (той плодив би нові job'и, втрачав retry-лічильник і давав thundering-herd при масовому open). Інтегровано в `IotexVerificationWorker` (`"iotex_w3bstream"`), `ChainlinkDispatchWorker` (`"chainlink_functions"`), `MintCarbonCoinWorker` (`"polygon_rpc"`), `SolanaMicroRewardWorker` (`"solana_spl"`), `CeloRewardWorker` (`"celo_cusd"`). |
| `CoapEncryption` | `app/workers/concerns/coap_encryption.rb` | Concern для downlink-воркерів. AES-256-CBC шифрування з випадковим IV, нульовий padding. **[FW.20]** Перед шифруванням автоматично огортає payload у TIME_SYNC envelope: `[0x9C: 1 byte][timestamp_be: 4 bytes (big-endian uint32)]`. Формат після шифрування: `[IV:16][Ciphertext:N×16]` де Ciphertext = зашифровано(`[0x9C][ts:4][original_payload]`). Soldier розпаковує конверт після дешифровки і коригує свій RTC. |

### Web3 Utility Layer

| Утиліта | Призначення |
|---------|-------------|
| `Web3::HttpClient` | Централізований HTTP-клієнт (HTTPX) для всіх зовнішніх API. Thread-safe persistent sessions, таймаути per-service, lazy JSON parsing. |
| `Web3::RpcConnectionPool` | Thread-safe кешування `Eth::Client` / `Web3::ResilientClient` per-thread. Зменшує TCP/TLS handshakes у Sidekiq-потоках. Підтримує fallback cascade через `fallback_env_keys`. |
| `Web3::ResilientClient` | Обгортка навколо `Eth::Client` з автоматичним fallback cascade (Primary→Secondary→Public) та Circuit Breaker: `MAX_FAILURES=3` послідовних збоїв → провайдер вимикається на `CIRCUIT_OPEN_DURATION=60s`. Перелік `RETRIABLE_ERRORS` — `Net::ReadTimeout`, `Errno::ECONNREFUSED`, … і будь-який `IOError`, плюс текст HTTP 429. ⚠️ **Транспортний обрив на EVM-шляху до цього переліку НЕ доходить (виміряно 2026-09-23):** eth 0.5.17 кличе `.body` на `HTTPX::ErrorResponse` → `NoMethodError`, тож каскаду на фолбек немає й breaker його не рахує — відкрита нога [`00_07`](00_07_Action_Plan_Tracker) INF.22. 🔴 **[ARCH.62] `Eth::Client::RpcError < IOError`, тож доти каскад рахував збоєм провайдера КОЖНУ JSON-RPC-відповідь-помилку вузла** — реверт `eth_estimate_gas`, «nonce too low», «insufficient funds», «gas limit is too low»: три поспіль — breaker відкритий на здоровій інфраструктурі, і `sn-alert-circuit-breaker` будить оператора. З 2026-09-23 відповідь вузла про НАШ запит (`Web3::NodeAnswer.answered?`, рядок нижче) лічильника й `silkennet_rpc_errors_total` не бачить; ЧИТАННЯ з такою відповіддю raise-иться одразу (стеля: відповідь залежить від стану вузла — відсталий реверт оцінки газу свіжіший фолбек не переперевіряє; ціна лягає ДО мемпулу). ⛔ ЗАПИС каскадується далі (маршрут ратифікований, повтор безпечний закріпленим `nonce` — картка `Web3::KeySigner`), але з двома несучими межами: REJECTED зупиняє каскад (шопінг вузла, що прийме після чесної відмови, дає лише лімб), а раніша НЕОДНОЗНАЧНА помилка домінує над пізнішою REJECTED — інакше мінт прочитав би «не полетіла» й перемінтив новим `nonce`, а Celo перевиплатив би. ⚠️ «Та сама підписана tx» на фолбеку правдива лише для детермінованого підпису (`LocalEnvSigner`): кожен хоп перепідписує, і HSM (`KmsSigner`) дасть двійника з іншим хешем. ⚠️ Невідома JSON-RPC-помилка лишається провайдерською — множини є allowlist-ом, бо шлюз, що вже переслав tx, теж відповідає JSON-RPC-помилкою. ⊕ Реверт dry-run під бісекцією сюди НЕ доходив ніколи: `Eth::Client#call` сам перекидає `RpcError` як `ContractExecutionError < StandardError`. Thread-safe (Mutex). Метод `provider_health` для Prometheus-моніторингу. 🔴 **[ARCH.84] Звіт читає ЧИСТИЙ предикат `provider_reachable?`, і це інваріант, а не стиль:** доти він кликав мутуючий `provider_available?`, який при вичерпаному cooldown обнуляє лічильник, знімає `@circuit_opened_at` і переписує gauge — тобто **відкриття панелі здоровʼя напів-відкривало справжні circuit breaker`и**, а два оператори, що дивляться одночасно, міняли маршрутизацію RPC самим фактом перегляду. Розділено на пару: чистий `provider_reachable?` (звіт) ⊥ мутуючий `provider_available?` (лише диспетчер `available_urls`, бо саме він має право випробувати провайдера). ⚠️ **Дзеркало того самого дефекту жило в `Web3::HttpClient#circuit_status`** — методі, чий власний коментар каже «для моніторингу / Prometheus»; вилікувано тією ж парою. Носії — по одному приклад-піну на клас, обидва mutation-verified (звіт, що кличе мутуючий предикат, червонить поіменно). |
| `Web3::NodeAnswer` | **[ARCH.62, 2026-09-23]** One-Home питання «вузол ВІДПОВІВ про наш запит ⊥ провайдер зламався». Дві множини, межа між якими — безпека: `REJECTED` (кадр відкинуто на валідації чи виконанні, у мемпул він не потрапив → безпечний `fail!`/re-send; сюди ж газ-лімітна родина, що 2026-09-05 дала 44 мінти в `manual_review` з порожнім хешем) ⊥ `ALREADY_SUBMITTED` (слот `nonce` уже використано → ambiguous, ⛔ ніколи сліпий re-send). Читачі: `BlockchainMintingService#transact_error_pre_broadcast?` · `Celo::CommunityRewardService` · `Ethereum::StateAnchorService` · обидва breaker-и (`answered?`). Доти ті самі множини жили в трьох регулярках, що розійшлись: газ-лімітну родину знав лише мінт. ⚠️ `rejected?` судить ТЕКСТ, не клас — власний `InsufficientGasReserve` мусить читатись як вирок ноди — і ніколи не збігається з `ALREADY_SUBMITTED` (текст обох множин — неоднозначний, межу тримає рішення, не дані); `answered?` вужчий — найближча мережева причина в ланцюгу мусить бути `Eth::Client::RpcError` (транспорт, піднятий усередині rescue відповіді, лишається збоєм). Allowlist: невідома JSON-RPC-помилка лишається провайдерською. |
| `Web3::OracleSigner` | **[SEC.17]** One-Home «яка РОЛЬ якою парою ключів підписує». `for(role)` → підписант; ролі `:minter :slasher :celo :puro :etherisc :anchor`, невідома → `ArgumentError`. Розвилка бекенду ТУТ і на жодному call-site: `ORACLE_<ROLE>_KMS_KEY_VERSION` присутній (`KMS_KEY_ENVS` — minter/slasher, ролі, що їх провіжить keyring) → `KmsSigner`, інакше `LocalEnvSigner` над plaintext deploy-ENV ([`06_04 §5.5`](06_04_Secrets_Checklist), ✅ код 2026-09-03). `address_for`/`resolvable?` — форма для read-only споживачів (зрізи балансів і операторський зонд): `nil` = «бекенду нема» (гаманець не активовано), не `KeyError`. KMS-імена читаються `ENV[]`, не `ENV.fetch`, СВІДОМО — відсутність означає «роль на ENV-ключі», а їхню гучність несе гард A2 (формат · зомбі · колізія). ⛔ **ENV-імена мусять лишатись ЛІТЕРАЛЬНИМИ `ENV.fetch("…")`, по одному на роль:** `spec/deploy/env_fetch_declaration_spec.rb` [INF.12] сканує `app/**` саме на цю форму й рахує SET-DIFF — табличний lookup випав би зі скану, і гейт пройшов би ЗЕЛЕНИМ, ВТРАТИВШИ змінну. |
| `Web3::KeySigner` | **[SEC.17]** Спільна поверхня обох бекендів — `#address` · `#transact(client, …)` · `#static_call(client, …)` — над ОДНИМ ключ-обʼєктом, duck-типізованим на `#address` + `#sign(blob, chain_id)`: рівно те, чого торкається `Eth::Client#transact` → `Eth::Tx::Eip1559#sign` (виміряно по eth 0.5.17; `is_a?(Eth::Key)` на цьому шляху немає). `LocalEnvSigner` і `KmsSigner` — нащадки, що володіють лише тим, ЗВІДКИ ключ. ⊕ **Шов несе ДВА виміри газу, і другий є money-гардом [⚖️ 2026-09-07]:** `#gas_limit_for` (оцінка ліміту, `eth_estimate_gas × HEADROOM`) і `#assert_gas_reserve!` — предикат «чи проїде ЦЯ транзакція» за формулою самого EVM (`gasLimit × maxFeePerGas + value` проти балансу), що стоїть **ПОРУЧ** із `oracle_min_balance_*`, ніколи замість: поріг лишається ОПЕРАТОРСЬКОЮ шкалою (`ratio`, дашборд, два правила), бо константа не відповідає на питання ціни ні за яких обставин. ⛔ Дім тут єдиний можливий — `gas_limit` народжується всередині `#transact`, тож гард у сервісі другого множника не має; Solana поза периметром ЗА ПОБУДОВОЮ (не `Eth::Client`). Механіка, стеля fail-OPEN і контракт тексту винятку (`insufficient funds` читають ДВА доми — `Web3::NodeAnswer` і `Web3::TransactionErrorClassifier`) — у шапці `Web3::KeySigner::InsufficientGasReserve`. ⊕ **Третій вимір — `nonce`, закріплений ДО каскаду [ARCH.62, 2026-09-22]:** для `Web3::ResilientClient` шов бере `get_nonce` сам і передає його `nonce:`-kwargʼом, бо каскад повторює `transact` на фолбеку, а гем без `nonce:` бере там свіжий `pending`-слот — і фолбек, що вже бачить першу tx, дав би ДРУГУ з тими самими рядками. З одним слотом ланцюг сам гарантує не більше одного включення. Голий `Eth::Client` не чіпається (повтору нема), явний `nonce:` викликача (L1-якір, ARCH.66) бʼє закріплення; підстава — шапка `#pin_nonce`. |
| `Web3::KmsKey` · `Web3::KmsSigner` | **[SEC.17 ✅ код 2026-09-03; активація 👤 pre-mainnet]** Cloud-KMS бекенд: приватник живе в HSM (`EC_SIGN_SECP256K1_SHA256`, адресується key-VERSION), у дріт іде лише 32-байтний keccak-дайджест — поле зветься `digest.sha256` за ІМЕНЕМ алгоритму, значення наше (⛔ не хешувати вдруге). `KmsKey#sign` = DER `SEQUENCE{r,s}` через `OpenSSL::ASN1` → low-s (EIP-2; HSM не нормалізує) → recovery-id перебором обох парностей ПРОТИ власного публічного ключа (після нормалізації — вона парність фліпає) → `r‖s‖v` у кодуванні, байт-у-байт рівному `Eth::Key#sign`; `#address` з публічного ключа, мемоїзований (Kredis-lock ARCH.47). Транспорт — REST `cloudkms.googleapis.com/v1/{name}/publicKey` + `{name}:asymmetricSign` через `Web3::HttpClient` (пул + circuit breaker: відкрите коло = raise → ретрай джоби, нічого не підписується наосліп) під ADC-токеном `googleauth` — без `google-cloud-kms`/`grpc`. ⚠️ На VM потребує OAuth-скоупу `cloud-platform` (00_07 SEC.17 👤). Носії — `kms_key_spec` (фейк-HSM = локальний OpenSSL secp256k1: справжній DER і high-s; 96 підписів на трьох формах chain-id з доказом, що обидві парності й high-s траплялись; наскрізний `Eth::Tx::Eip1559#sign` → `Eth::Tx.decode` віддає адресу HSM як `sender`; негативи), `kms_signer_spec`, гард A2. |
| `Web3::LocalEnvSigner` | **[SEC.17]** Дефолтний бекенд підписання: `KeySigner` над `Eth::Key` з deploy-ENV — рівно те, що money-сервіси робили інлайном; kwargs проходять НАСКРІЗЬ недоторканими. 🔴 Клієнт — ПАРАМЕТР кожного виклику, ніколи не стан: `RpcConnectionPool` є per-thread кешем, тож підписант, що тримав би клієнта, дублював би той кеш. 🔴 `#address` віддає `Eth::Address` ВЕРБАТИМ — значення інтерполюється в Kredis-ключ `lock:web3:oracle:<addr>`, точку серіалізації nonce'ів [ARCH.47]; будь-яка нормалізація ПЕРЕСУВАЄ ключ і два процеси беруть різні локи на одну адресу. Blank-ключ → `ArgumentError`, бо `Eth::Key.new(priv: nil)` НЕ падає, а тихо генерує ВИПАДКОВУ пару. |
| `Web3::FeePolicy` | **[ARCH.62]** One-Home EIP-1559 fee. Накладається у ДВОХ моментах, і обидва несучі: на МІСЦІ НАРОДЖЕННЯ клієнта (`RpcConnectionPool#build_client`) — тож кожен клієнт дерева народжується вже з політикою, а не за памʼяттю автора нового money-сайту, — і ПЕРЕД КОЖНИМ ПІДПИСОМ (`Web3::KeySigner#transact` → `RpcConnectionPool#refresh_fee!`), бо виміряне число старіє разом із per-thread клієнтом. Народження лишається сіткою під порушенням SEC.17-шва; підпис — тим моментом, де ціна справді споживається. Мережа деривується СТАТИЧНО з `rpc_url_env_key` (`network_for`) — ні RPC, ні `chain_id` не потрібні. 🔴 **Проблема була не в тому, що стелі бракувало — вона СТОЯЛА, і обрав її гем:** `eth 0.5.17` присвоює fee у власному конструкторі (42.69 / 1.01 Gwei, позначені в ньому ж `# Do not use.`) і ціни з ноди не питає ніколи, а присвоєння в усьому `app/` існувало рівно одне — на L1. ⚠️ **Напрямок ризику інверсний до інтуїції:** `maxFee` — не стеля витрат, а підлога готовності майнитись (платиться `baseFee+priority`, `maxFee` лише обмежує), тож занизьке число не економить, а лишає tx у вічному `:sent` → `MintingRollbackService` → `manual_review`. 🔑 **ДВІ ПОЛІТИКИ, і порядок між ними — присуд (2026-09-05): ENV-число бʼє ВИМІР, мережа без ENV ПИТАЄТЬСЯ.** Ethereum несе успадковані 100/2 Gwei дефолтами `ENV.fetch`, тож поведінка якоря незмінна; Polygon і Celo ENV не мають ніде — саме вони й перейшли на вимір. Обидва числа мережі задаються РАЗОМ: cap без priority лишив би tip 1.01 Gwei, тобто «полагоджено» на вигляд і невключабельно насправді. 📐 **Вимір — не «краще», а ЄДИНЕ чесне, і це показав один прогін проти живих нод:** Polygon Amoy — tip ≈99.57 Gwei при базі 63 wei (чайова домінує), Celo — база 200 Gwei при чайовій 2.5 (домінує база). Форми ІНВЕРСНІ, тож жодна одностороння евристика не покриває обидві мережі, а спільного ЧИСЛА не існує в принципі; той самий прогін виніс вирок статус-кво — gem-cap 42.69 Gwei нижчий за потрібне на ОБОХ. Формула — `base × 2 + tip` (`BASE_FEE_HEADROOM`: за EIP-1559 база росте ≤12.5%/блок, тож 2× переживає ≈6 блоків). ⛔ **`eth_fee_history` НЕПРИДАТНИЙ через цей гем — виміряно, не припущено:** гем маршалить аргументи в hex-quantity рядки, а нода чекає `float64` у percentiles (`invalid argument 2: json: cannot unmarshal string into Go value of type float64`, падає і на `[50]`, і на `[50.0]`), тож cap рахується з `baseFeePerGas` останнього блоку. 🕰 **Освіження перед підписом — і ⛔ НЕ TTL, бо пускач відомий точно.** Доти вимір жив від народження клієнта до деплою, тобто число далі лише старіло; розвилку записували як «TTL на кеш пулу», і саме її зняв присуд «TTL є ПРОКСІ для „щось змінилось“ — при відомому пускачі гаси кеш на ПОДІЇ». Подія тут — мить перед підписом, тож освіження стоїть на шві `KeySigner#transact`, ПЕРЕД гейтом резерву (той множить `gas_limit` саме на `max_fee_per_gas`, тож освіження після нього судило б не ту транзакцію, яка поїхала). ⊕ Це заразом знімає потребу в ЧИСЛІ порога, якого не існує в принципі — форми Polygon і Celo інверсні. ⚠️ Ціна названа: два JSON-RPC читання на кожен transact мережі БЕЗ ENV-піна; запінена мережа (L1-якір) не дістає жодного — `apply!` віддає статику й виходить. 🔒 Решта оголошених стель: освіження стосується САМЕ fee, решта кешованого клієнта далі старіє; клієнт ПОЗА пулом не впізнається й не допитується (другий гард поруч із `MEASURABLE_CLIENTS`); transact-сайт повз `KeySigner` поїхав би з протухлим cap, і гейта на цю вісь немає; мертва нода веде на статику, статика — на гучне мовчання, і жодна сходинка не вигадує числа. ⚠️ `rescue StandardError` тестових дублів НЕ рятує — `MockExpectationError` є `Exception`, тож клієнт-мок мусить оголошувати й вимір. |
| `Web3::WeiConverter` | `BigDecimal`-based конвертація `amount → wei` (ERC-20). Запобігає Float-похибкам у фінансових операціях. |
| `Web3::Explorer` | **[INF.27]** One-Home tx-лінків block-explorer'а: `tx_url(family, hash)` для `:evm` · `:solana` · `:celo` · `:ethereum`, шаблон обирається за ОГОЛОШЕНОЮ родиною чейну слоту (`Security::Web3NetworkGuard.chain_env` — той самий читач, що й обидва мігровані money-сайти; нерозпізнане → `mainnet`, як у гарда). 🔴 **Це не косметика:** `EthereumAnchor#etherscan_url` їде АУДИТОРОВІ як референс якоря в `Mrv::LineageReportService`, тож лінк не на той чейн читається як «якоря не існує», а не як «не те середовище». 🔑 Два доми стояли на ПРОТИЛЕЖНИХ боках осі — `BlockchainTransaction#explorer_url` був зашитий у testnet (хибний уже на mainnet), `etherscan_url` у mainnet (хибний із появою testnet-слоту); та сама геометрія, що мав `Web3NetworkGuard` для зашитих фолбеків (тепер `armed_path_violations` — фолбеків у дереві нуль), лише на READ-шляху. ⚠️ Celo-рядок веде на Blockscout, бо `alfajores-forno.celo-testnet.org` відповідає **NXDOMAIN** (виміряно 2026-08-30 із позитивним контролем; cLabs депрекейтнули Alfajores разом із сансетом Holesky) — RPC-двійник того ж мертвого хоста — літерал `polygon-rpc.com` у `MintingRollbackService` — ЗНЯТО ⚖️ 2026-09-03 (`ARCH.118`): він був недосяжний за побудовою, бо presence `ALCHEMY_POLYGON_RPC_URL` з 09-02 вимагає гард на job і web. 🔒 Оголошені стелі: вісь каже «testnet», не КОТРИЙ; і декларація процес-широка, тоді як чейн рядка — факт порядковий (безпечно, доки слоти тримають окремі бази). Носій — `spec/services/web3/explorer_spec.rb`, чий дискримінатор ПОЗИЧЕНО в boot-гарда (`TESTNET_MARKER`), тож «як виглядає testnet-адреса» лишається одним домом на write- і read-шлях. |

---

## 🌡️ 2. Домен: Телеметрія (Telemetry)

### `TelemetryUnpackerService`

| | |
|---|---|
| **Файл** | `app/services/telemetry_unpacker_service.rb` |
| **Вхід** | `binary_batch` (сирий бінарний батч), `gateway_id` (Integer, опціонально — `nil` якщо шлюз невідомий), `received_at:` (kwarg, default `nil` — **[ARCH.41]** момент ПРИЙОМУ пакета з job-аргументів воркера; він єдиний у тракті не рухається між Sidekiq-спробами, тож саме з нього береться доба cold-derive (`derivation_epoch_day`). `nil` ⇒ «прийом = зараз» — легально лише для bench/HIL/спек, що кличуть сервіс напряму), `gateway_attested:` (kwarg, default `false` — **[L1 QATT]** батч пройшов Ed25519-верифікацію Королеви у `UnpackTelemetryWorker`; протягується у `telemetry_logs.gateway_attested` кожного рядка в `commit_telemetry` — обидва шляхи, ECB і CCM) |
| **Що робить** | Розрізає бінарний батч на 21-байтні чанки (`[DID:4][RSSI:1][Payload:16]`). Калібрує сенсорні дані, обчислює Z-значення атрактора Лоренца, записує `TelemetryLog`. Детектує `firmware_mismatch`. **[ARCH.54]** DID=0 у батчі — retired: дропається з логом на ОБОХ шляхах (ECB і CCM; пульс Королеви їде QATT-v2 конвертом — [`03_02 §7`](03_02_Queen_Gateway_Firmware)). **[E.63]** β більше НЕ збурюється метаболізмом — `growth_points` декодується з wire `(status_byte & 0x1F) * 2` (формула на пристрої, [`03_04 §4.3`](03_04_mruby_Lorenz_Attractor)); `metabolism_s`/`voltage_mv` ще передаються у `calculate_z_from_state`, але на Z не впливають. Метаболічний DCI ECB-кадру — `check_metabolic_divergence!`: структурна band-звірка (observational). **CCM-кадр: бали рахує сервер** — `ccm_growth_points` = 2 × `Attractor.expected_homeostasis_gp(ema)` (контракт «wire = вхід GP», [`03_04 §4.3`](03_04_mruby_Lorenz_Attractor)); байт статусу пристрою — тест відповідності: розбіжність чи резервний код 1/2 → нуль балів кадру й `silkennet_gp_conformance_mismatch_total` (warning-правило, fraud не чіпається), `vm_error` і panic — нуль без суду (⚖️ «утримання» GP, FW.66 (Б), [`03_04 §7.3`](03_04_mruby_Lorenz_Attractor)). 🔴 `check_z_divergence!` судить ЗАВОДСЬКОЮ смугою пристрою (`Tree::DEVICE_DEFAULT_LORENZ_BAND`) — інших пристрій не тримає, бо видачу смуги FW.8 знято [FW.66], — і СИРИМ z (`lorenz_state_z` — ним класифікує прошивка; `z_value` округлено для зберігання); смугою родини чи кластера не судить — сервер порівнював би дві конфігурації замість двох обчислень; `try_time_sync_recovery` судить тією самою смугою (дім механізму — [`03_04 §5.3`](03_04_mruby_Lorenz_Attractor)). **[FW.57 F2]** Z + `anomaly_ceiling` (DCI) беруть **raw** wire-temp (`lorenz_temperature`), не calibrated `temperature_c` (та — physical/display: fire-threshold, UI); інакше `temperature_offset_c≠0` хаотично розсинхронив би server_z↔device_z (5°C → ~16u). **[SEC.11]** Per-tree Lorenz state dispatch (лише ECB-шлях: CCM-ера Лоренца й `K_seed` не має, FW.66 (Б)): для кожного дерева читає попередній `TelemetryLog.lorenz_state_x/y/z` (warm continuation, mirror RTC DR16-DR18); якщо tail відсутній (cold start після VBAT loss або перший uplink) — деривує `(x₀,y₀,z₀)` з `hardware_keys.binary_lorenz_seed` через `SilkenNet::SeedDerivation.initial_state(K_seed, epoch_day)` і ставить `cold_start_flag = true`. Persist'ить нові `lorenz_state_*` після обчислення Z. Raise `MissingLorenzSeedError` якщо дерево не має provisioned `K_seed` (hard cutover — production guarantee). **[SEC.10]** Frame Counter anti-replay для panic packets — детектує panic через `status_byte & PANIC_FLAG_BIT (0x80)`, читає `panic_frame_counter` BE з `pad_data[2..3]`, виконує атомарну unique-вставку в Postgres (`ReplayNonce.claim!`, scope `panic`, digest `{hex_did}:{counter}`, TTL 25 годин; ⚖️ [SEC.39](00_07_Action_Plan_Tracker) 2026-10-24 — доти `Rails.cache.write(unless_exist:)` на Solid Cache, що не є SET NX). Збій сховища — raise у чанковий `rescue`: гучна втрата кадру в лозі, НЕ «повтор» і не метрика нижче. При replay — early return ДО `commit_telemetry` (TelemetryLog не створюється, AlertDispatchService не викликається), Prometheus `silkennet_panic_replay_rejected_total` increment. Counter==0 (legacy firmware) пропускає перевірку. Поза-panic пакети (більшість трафіку) перевірку не платять. **[FW.2 wire-rev2]** (дзеркало SSOT — [`03_05 §2.1`](03_05_Hardware_Symmetric_Crypto_and_Security)) Паралельний **31-байтний** CCM-парсер `process_ccm_chunk` (wire-rev2.2; `[DID:4][RSSI:1][gossip:1][FC:3 BE][ciphertext:14][MIC:8]` — Queen-сліпий-кур'єр префіксить лише RSSI; білдер запису — `firmware/queen/rx_route.h`) — feature-flagged через `ENV["TELEMETRY_CCM_ENABLED"]=true` (default off → 21B ECB path без змін). На активному прапорі: (a) AES-128-CCM decrypt + MIC verify через `Cryptography::LoraCcm.decrypt(...)` (8-byte AAD=DID‖gossip‖FC24, 12-byte nonce=DID‖FC32‖4×0x00 — gossip у нонс НЕ входить, 8-byte tag, per-DID `HardwareKey#binary_key`); MIC fail → `TELEMETRY_CCM_MIC_FAIL_TOTAL` + early return; (b) **[SEC.40]** ковзне вікно анти-повтору на (DID, епоха ключа, що пройшов MIC) — `CcmReplayWindow` ([`04_01`](04_01_Data_Models_and_Entities)): пре-фільтр `rejection` до побічних ефектів кадру, авторитетний `admit!` у транзакції `commit_telemetry` разом із рядком (попередній ключ під grace після re-provision — стара епоха, `HardwareKey#previous_key_epoch`, [FW.17]); повтор чи FC під вікном → `TELEMETRY_CCM_FC_REPLAY_REJECTED_TOTAL`, і строку давності повтор не має (доти — кеш на 25 год); (c) sensor payload unpack `n c C n C C n C C n` (…+ `temp_c` = −128 — сентинел «не виміряно» [FW.50, 2026-10-10], розпізнається ДО межі `SAFE_TEMP_RANGE` і пишеться NULL (`ccm_temperature_c`), байт 11 — SEC.20-звіт `[reverted:1 \| id7]` → `firmware_version_id` (і в panic-кадрі; `0xFE`/`0xFF` тут — звичайні звіти, не сентинели) · `acoustic_events` CCM-рядка — NULL (байта немає) · байти 16..17 `voc_mv` — іменовано, не персистується (колонка — гейтована нога HW.19 [⊕ 2026-11-24: HW.19 — в архіві, колонку за П1 не заводимо — VOC-діагностику комірки не будуємо; доля слотів — присуд про ревізію wire, а кандидат на них — поле дендрометра в кадрі (нога «склад пілота» [`00_07`](00_07_Action_Plan_Tracker) HW.54, прочитання адверсара) [⊕ 2026-11-25: поле дендрометра в кадрі — подання «радіо з дерева», [`00_07`](00_07_Action_Plan_Tracker) FW.70]; доти байти несуть 0 «не виміряно»]) · diag `[reset_cause:3 \| time_uncertain:1 \| voc_attempt:1 \| резерв:2 \| fc_degraded:1]` — читаються `reset_cause` (→ колонка `reset_cause`, FW.59), `fc_degraded` (метрика) і `time_uncertain` (→ `time_unsynced_fallback`), біти — дзеркало `CCM_DIAG_*` під піном парності з `lora_ccm.h` · vpd_index [HW.32 — лише VPD, колонка чекає шкали] [wire-rev2.2, FW.66, 2026-10-10], **ema_delta_t_s** [E.63 (г) — вхід серверних балів кадру (`ccm_growth_points`); персиститься в рядок і лист v2 (FW.66 (Б) · S8b), у panic-рядку — NULL: паніка шле там літерал 0]); (d) mesh_ctrl `[ttl:4 \| fw_epoch_nibble:4]` — повна `firmware_version_id` reconstruction потребує OTA epoch config (deferred); (e) Queen sentinel (DID=0) на CCM-шляху дропається (Queen self-telemetry → dedicated CoAP-канал, фліп-гейт [`00_07`](00_07_Action_Plan_Tracker) FW.2); panic їде тим самим CCM-потоком — FC-нонс замінює SEC.10 Redis-лічильник. Успіх → `TELEMETRY_CCM_DECRYPT_OK_TOTAL` + standard `commit_telemetry` pipeline. Firmware-side integration authored 2026-07-03 (обидва call-sites за `FW2_CCM_ENABLED`, WL-true двофазний CRYP-флоу); лишився bench silicon-confirm. |
| **Зовнішні виклики** | `SilkenNet::Attractor.calculate_z_from_state(x_prev, y_prev, z_prev, temp, acoustic, metabolism_s, voltage_mv)`, `SilkenNet::SeedDerivation.initial_state(seed_bytes, epoch_day)` (cold-start + ARCH.41 fallback), `AlertDispatchService.analyze_and_trigger!`, `IotexVerificationWorker.perform_async`, `GatewayTelemetryWorker.perform_async` |
| **Вихід / Side Effects** | Створює `TelemetryLog` записи (з `lorenz_state_x/y/z` + `cold_start_flag` [SEC.11] + `time_unsynced_fallback` [ARCH.41]). Оновлює `tree.latest_voltage_mv`. ⛔ [ARCH.84, 2026-08-16] `tree.health_streak` більше не пишеться — писач `update_health_streak!` знято разом з усією anti-flapping-петлею (`UPDATE trees` на КОЖЕН chunk, поверх `mark_seen!` того ж рядка, row-lock до кінця транзакції). Нараховує `wallet.balance` (growth_points). 🔴 **[ARCH.121, 2026-09-29] Сповіщення ⊥ гроші:** виняток `AlertDispatchService` ізольовано — лог + Sentry, а IoTeX-нога й кредит ідуть далі; доти він летів у `rescue` чанка й виносив кредит уже закоміченого рядка назавжди (ретраю й звірки немає). ⚠️ **Mismatch прошивки лише СПОСТЕРІГАЄТЬСЯ — стану НЕ міняє** (присуд `ARCH.85`): `check_firmware_mismatch!` пише лог і виходить, бо тракт не біг жодного разу й перший прогін стався б одразу в полі — а ретрансміту в цього стану немає ([`FW.63`](00_07_Action_Plan_Tracker)). ⊕ **[FW.65, 2026-09-27] Порівнює за модулем ДРОТУ ери:** CCM везе contract-id7 (vpd-байт) і кладе транзієнт `fw_report_id_mask`, ECB — 14 біт; доти 14-бітне порівняння давало хибний mismatch на кожному CCM-аплінку при `BioContractFirmware.id ≥ 128`. Та сама ширина їде в `AlertDispatchService.analyze_and_trigger!(log, fw_report_id_mask:)`, і алерт відкату називає залишок залишком («N (mod 128)»). 🔴 **[UI.16, 2026-09-06] `perform` тепер ПОВЕРТАЄ `Summary`** (`records` · `committed` · `statuses` · `panics`; `dropped` = `records − committed`) — одиниця живої стрічки. Доти повернення було випадковим (`chunks.each`), і саме тому `UnpackTelemetryWorker` транслював сирий hex конверта: на своєму місці — ПЕРЕД розпакуванням — він більше нічого про батч не знав. ⚠️ `dropped` ВИВОДИТЬСЯ, а не лічиться на місцях відкидання: тих шість, вони ростуть, і перелік старів би лише в бік ЗАНИЖЕННЯ — тобто зведення тихо казало б «усе гаразд». Єдина точка накопичення — `commit_telemetry`, впритул до `TELEMETRY_PROCESSED_TOTAL` (тотожна семантика «чанк справді ліг у БД»). ⊕ **[ARCH.102] `check_metabolic_divergence!` більше не зве шахрайством оголошену відмову міряти:** пара `status = 0, GP = 0` приймається як сентинел (`Attractor::GP_UNMEASURED`); доти вона інкрементувала `TELEMETRY_FRAUD_DETECTED_TOTAL` на КОЖНОМУ такому кадрі, а на незатактованому календарі він іде щоцикла (FW.49) — дім розбору [`03_04 §4.3`](03_04_mruby_Lorenz_Attractor). |
| **[ARCH.41] VBAT-loss DCI fallback** | `check_z_divergence!` при warm-start categorical mismatch пробує 3 epoch_day кандидати (today, today−1, `FIRMWARE_RTC_DEFAULT_EPOCH_DAY=10_957` — exact civil-days, дім значення [`03_04 §2.1`](03_04_mruby_Lorenz_Attractor)). Для кожного: деривує `(x₀,y₀,z₀) = SilkenNet::SeedDerivation.initial_state(seed_bytes, epoch_day)`, обчислює Z через `Attractor.calculate_z_from_state`. Якщо будь-який кандидат дає категоричний збіг з device — `TelemetryLog#time_unsynced_fallback = true` (окремої заявки на час немає — [FW.60]: sync їде конвертом кожної 2.05-відповіді poll'а Королеви: `[0x9C][ts:4]` → Queen RTC оновлення → LoRa beacon → Soldier sync). fraud_metric НЕ інкрементується. Cold-start пакети (cold_start_flag=true) recovery не потребують. [ARCH.41-B] Явний wire-sentinel `acoustic_events=0xFE` обробляється ДО DCI: `apply_time_uncertain_sentinel!` нейтралізує acoustic→0 (дзеркало прошивки — Лоренц на обох сторонах рахується з 0), ставить `time_unsynced_fallback`; час доїде конвертом 2.05-відповіді poll'а. |
| **[SEC.42 (б)] Частка покриття Σ `delta_t`** | Спостереження, не вердикт (⚖️ делеговано 2026-10-09 — дописка [SEC.42] у [`03_05 §2.4`](03_05_Hardware_Symmetric_Crypto_and_Security)): після циклу конверта `Telemetry::DeltaTCoverage.ratio` ділить суму сирих `metabolism_s` закомічених кадрів дерева на час від його ПОПЕРЕДНЬОГО прийому (`last_seen_at`, знятий до обробки — `mark_seen!` рухає його щокадру) і пише гістограму `silkennet_telemetry_delta_t_coverage_ratio`; частка рахується по виміряних кадрах (сентинел пропускається, сатурований дріт — нижньою межею), тож кадр без виміру її лише занижує, а не гасить; невизначена вона лише на першому прийомі, надто короткому проміжку чи без жодного виміряного кадру. Ні алерту, ні грошової дії: чесна втрата кадру й морозне відкладення TX тягнуть частку вниз так само, як фальсифікатор із KEYL, а поріг строгості обирає окремий присуд за польовим розподілом; безключовий залишок — до секунди-двох на маяк: база `delta_t` іде за фактичним кроком календаря ([`03_02 §5а`](03_02_Queen_Gateway_Firmware)). ⚠️ Стеля: відлік — час ОБРОБКИ, а кадр чекає флашу Королеви, тож на каденсі, довшому за флаш, один відлік шумить на фазі флашу в рази; тонкої підробки частка не бачить, у рази коротший СИРИЙ `delta_t` — бачить, а правдоподібний сирий при балах-максимумі — ні (поля на дроті пишуться незалежно; це вісь узгодженості EMA, лише CCM); відлік далеко над 1 дають ретрай частково закоміченого конверта (`since` — перша спроба) і дві Королеви з тим самим деревом. |
| **[SEC.42 (б), друга вісь] Узгодженість EMA з потоком сирих** | Та сама спостережна форма й той самий присуд (дописка [SEC.42] у [`03_05 §2.4`](03_05_Hardware_Symmetric_Crypto_and_Security)) — вісь, якої частка вище не бачить: бали CCM-кадру рахуються з EMA, а сирий і EMA на дроті пишуться незалежно. Перед циклом попередній кадр CCM кожного дерева конверта береться ОДНИМ `TelemetryLog.latest_per_tree` у вікні `Telemetry::EmaRecurrence::PREVIOUS_FRAME_WINDOW` = поріг тиші платформи (FC — з `raw_record`, EMA — колонка; ECB-ера запиту не платить, а збій запиту лишає пари без суду, конверта не валить); у чанку кадр лише дописується до списку, бо виняток між комітом рядка й кредитом губив би бали; після циклу пари кадрів дерева із суміжним FC (попередній із БД або сусід у конверті — за FC, не за порядком) судить `Telemetry::EmaRecurrence.deviation` — дзеркало теплої гілки `EMA_Update` прошивки (×100, α = 2/10; один дім фільтра — `firmware/common/ema_filter.h`, паритет пінить спек, що читає α звідти й golden-таблиці з host-тесту), допуск — зрізання дроту до секунди. Гістограма `silkennet_telemetry_ema_recurrence_deviation_seconds` — модуль відхилення з міткою боку (`short` — EMA коротша за дозволену, тобто в бік більших балів; від'ємні спостереження ламали б `_sum`); вузол на ненульовому відхиленні називає лог `[SEC.42 (б)]`. ⚠️ Стеля: пару без висновку не судять (EMA попереднього — сентинел чи сатурована, сирий сатурований, EMA кадру — сентинел); суміжність FC виключає втрату й паніку, але не пробудження без кадру — морозне відкладення TX, grace-hello ARCH.41-C, невдала збірка, — що прокручують EMA (≈ 0.16·(r − EMA) на кожне, будь-якого знака), ні кроку EMA, загубленого скидом до Фази 5 (≈ 0.16·(EMA − r); тривалістю PVD-коми фільтр більше не годується — [FW.49] у [`03_01 §6.1`](03_01_Firmware_Lifecycle_and_DMA)); суміжність обирає відправник, тож фальсифікатор із KEYL, що крокує FC через один, пар не дає — мовчання осі виправданням не є; кадр за вікном пари не дає, епохи ключа рядок не несе. Повна стеля — шапка `Telemetry::EmaRecurrence`. |

### `AlertDispatchService`

| | |
|---|---|
| **Файл** | `app/services/alert_dispatch_service.rb` |
| **Вхід** | `TelemetryLog` (через `.analyze_and_trigger!`) або `Tree` + `target_date` (через `.create_fraud_alert!` — сигнатуру звужено з «будь-який рядок», бо та ширина впускала прозу в локалізовану рамку) |
| **Що робить** | Аналізує телеметрію за напрямками: софт-збій прошивки (**[SLASH-1 P0]** `bio_status_vm_error?` (wire status=3 = `BIO_STATUS_VM_ERROR`) → `firmware_fault`, аналіз ПРОДОВЖУЄТЬСЯ — сенсорна половина кадру виміряна до mruby; раніше хибно читався «вандалізмом» → `vandalism_breach` → positive-A slash жертви OTA-бага), причина ребуту Солдата (**[FW.59]** `reset_fault?` на ПЕРЕХОДІ — `reset_cause_changed_since_previous_frame?` → `firmware_fault` з ключем `soldier_reset_fault`; форма — врізка ↓), відкат на baseline (**[SEC.20]** `firmware_report_reverted?` → `firmware_reverted`), пожежа (thermal: `temperature_c ≥ fire_limit` → `fire_detected`), panic-кадр (**[HW.30 ⚖️ 2026-09-29]** лише warn-лог, алерту НЕМАЄ: єдиним писачем PANIC_FLAG був TinyML-клас пилки на пʼєзо, а пʼєзо з Солдата зрізано, тож такий кадр — аномалія прошивки чи підробка; гілки на `bio_status_anomaly?` теж немає — Z-похідний вердикт забороняє E.64, і ціну порушення виміряно 2026-09-29: частка anomaly-кадрів ~0.11 % при 15–30 °C (⚠️ на теплому ланцюгу, яким пристрій живе між cold start, — 0.90 / 1.37 / 1.81 % при 10 / 20 / 30 °C, `lorenz_zone_frequency.rb`, 2026-10-05; 0.11 %, імовірно, cold-start зерна), але при 41 °C — ~19 % (сосна) / ~33 % (дуб) (41 °C: cold-start зерна `calculate_z_from_state`, 8 000 прогонів, двічі — метод описано в коментарі `db/seeds.rb`; обидва прогони одноразові, скрипта в дереві немає), тож алерт на цьому статусі був би тривогою спеки, а не пилки; `chainsaw_detected` лишився типом без писача, [`04_01`](04_01_Data_Models_and_Entities)), посухи (⛔ **гілки НЕМАЄ — [FW.66 (Б)] 2026-10-10**: серверну Z-гілку `Attractor.homeostatic?` → `attractor_destabilised` знято ще 2026-09-05 (E.64) як вердикт про здоровʼя, виведений із Z, а пристрійний `bio_status_stress?` → `severe_drought` — реалізацією (Б): stress — z нашого `K_seed` і свідчив про мороз, а не про воду ([`03_04 §5.3`](03_04_mruby_Lorenz_Attractor)); `severe_drought` лишився без авто-писача, як `chainsaw_detected`, і перил посухи — без машинного свідка ([`00_04 §2`](00_04_Nature_as_a_Service_Contracts)); з посухою пішов останній некритичний алерт сервісу, тож per-DID ліміт і інвалідація кешу прогнозу тепер безумовні). Пожежна гілка завершує аналіз кадру (`return`) — panic-лог на ньому вже не судиться. ⛔ «Втрати живлення» з поля напруги немає [FW.50 · ARCH.99]: поле — мВ VDDA за buck'ом, і низьке значення досяжне лише як нуль відмови АЦП, який розпакувальник пише NULL (`TelemetryUnpackerService#supply_mv`, на сирому значенні дроту, з warn-логом); гілка `voltage_mv < 100` → CRITICAL `power_loss` стріляла лише на ньому, тож її знято. Адаптивні пороги (з кластера/породи дерева). Фільтр тиші в `Rails.cache` (у проді — Solid Cache, не Redis; 5 хвилин per `tree_id:alert_type`) — лише швидкий шлях: активний дубль того ж типу після тиші є ДЕДУПОМ, не помилкою (**[ARCH.121]** SAVEPOINT + вузьке `:taken`, тиша поновлюється й на дублі — форма `EwsAlert.escalate_field_audit!`; доти `create!` кидав `RecordInvalid` на КОЖНОМУ кадрі стану, і раннього `return` перед пожежною гілкою немає свідомо — стан прошивки не глушить вогонь). **[SEC.10]** Per-DID rate limiting для critical alerts: `MAX_ALERTS_PER_DID_PER_WINDOW=5` critical alerts за `DID_RATE_LIMIT_WINDOW=1.minute` — захист від replay/injection атак (forged panic packets). Time-bucketed cache key `"ews_did_rate:#{tree.did}:#{time_bucket}"`, TTL = 2 хвилини. Перевищення → warn log + silent drop. |
| **Зовнішні виклики** | `EmergencyResponseService.call`. `AlertNotificationWorker` більше **не** викликається явно — `EwsAlert.after_create_commit :dispatch_notifications!` ставить job у чергу безпечно після commit транзакції (A-1 Transactional Outbox). |
| **Вихід** | Створює `EwsAlert` — або нічого, якщо активний алерт того ж типу вже є (дедуп, [ARCH.121]). Інвалідує `oracle_expected_yield_24h` кеш на кожному створеному алерті (усі гілки сервісу критичні з FW.66 (Б)). Повертає `nil` (всі дії через side effects). |

> ⚖️ **[FW.59] Причина ребуту Солдата — алерт на ПЕРЕХОДІ, а не на кадрі — ратифіковано founder 2026-10-10 за рекомендацією** («бекенд-споживач причини Солдата — так на рекомендацію»; подання й реалізація — нога [`00_07`](00_07_Action_Plan_Tracker) FW.59). **Присуд:** колонка `telemetry_logs.reset_cause` (код `diag[7..5]` CCM-кадру, `firmware/common/reset_cause.h`; NULL — кадр без поля, тобто ECB) і `firmware_fault` лише тоді, коли кадр несе причину-збій (`iwdg` · `wwdg` · `hardfault` · `low_power` — `Silken_Reset_Cause_Is_Fault`), а попередній доїхалий кадр того ж дерева — іншу причину або його немає: перший CCM-кадр дерева після фліпу, що вже несе збій, — перехід. **Підстава:** причина — стан, що повторюється щокадру, а Солдат штатно не ребутиться (Королеву ребутять OTA й команди), тож липкий предикат Королеви ([`03_02 §7.1`](03_02_Queen_Gateway_Firmware)) тримав би алерт відкритим місяцями, а дедуп за типом глушив би нові збої. **Ціна:** повторний збій тієї ж причини невидимий (uptime Солдат не шле — ціна, яку FW.59 уже приймав); +1 колонка на партиційній таблиці; попередній кадр читається для кадру з причиною-збоєм — а дерево в стані збою несе її щокадру, тож платить щокадру (спершу закрите вікно у 2 доби, безмежно — лише без попередника в ньому). **Найслабша ланка:** перехід судиться від ДОЇХАЛОГО кадру в порядку ПРИБУТТЯ, не пристрою — загублений кадр із нормальною причиною між двома однаковими збоями злиє їх в один, а запізнілий кадр з іншої Королеви між ними дасть дубль. ⊕ **Ціна, знайдена застосуванням (адверсар, 2026-10-10), — повернуто founder-у:** перехід одноразовий, а тиша й дедуп «один активний `firmware_fault` на дерево» (ARCH.121) спільні з гілкою `vm_error` — тож перехід, що прийшов, поки на дереві відкритий `firmware_fault`, ковтається НАЗАВЖДИ (наступний кадр несе ту саму причину; сама причина лишається в колонці). Випадок «той самий кадр несе й `vm_error`» закрито порядком: гілка переходу стоїть першою. Повний лік — власний тип алерту замість `firmware_fault`, з усіма списками виключень оператора. ⊕ **Ратифіковано founder 2026-10-11 за рекомендацією** («FW.59 так»): ціну лишено названою — оператор уже має відкритий алерт про збій прошивки саме цього дерева, тож власного типу алерту немає.

---

## 🧠 3. Домен: AI та Аналітика (AI & Analytics)

### `InsightGeneratorService`

| | |
|---|---|
| **Файл** | `app/services/insight_generator_service.rb` |
| **Вхід** | `date` (Date, default: вчора UTC) |
| **Що робить** | Добова агрегація телеметрії → `AiInsight`. Включає: AI Fraud Guard — ІНЕРТНИЙ свідомо: дизайн вимагає двох незалежних осей відхилення від кластерного базлайну, а другої (`sap_flow`) немає, тож `detect_fraud?` повертає `false`, евристика `stress_index` — ⛔ **ЄДИНИЙ шлях із 2026-09-05**: бекендний ML-шар (Rumale RandomForest + `silken_forest.marshal` + SHA256-перевірка + `rake ai:train`) ЗНЯТО присудом У-ВЕЙ, бо легітимних входів у вектора виявилось НУЛЬ ([`00_07`](00_07_Action_Plan_Tracker) E.52). Евристика без прямого сигналу вердикту не дає — `calculate_stress_index` повертає `nil` («не виміряно», ⚖️ E.64 (Б) 2026-10-10, [`05_05 §7`](05_05_Slashing_and_Risk_Policy)); кластерне середнє — лише коли стрес виміряно в кожного свідка, інакше `nil`. ML стелі не мав. Денормалізує `tree.latest_stress_index`. ⛔ **Телеметрії НЕ чистить** — рядковий `cleanup_old_logs!` (`delete_all` старших 7 днів із гардом на `oracle_status`) зрізано присудом ⚖️ [`ARCH.59`](00_07_Action_Plan_Tracker) 2026-08-21: ретеншн сирої телеметрії робить ВИКЛЮЧНО дроп партицій, бо другий механізм зникнення рядків зробив би `TelemetryArchiveBatch.retention_expired` неоднозначним. Дім дозволу — [`04_01 §3`](04_01_Data_Models_and_Entities) `DOC.8`; фактичний ретеншн сьогодні **нульовий** (дропу ще не збудовано, [`ARCH.70`](00_07_Action_Plan_Tracker)). |
| **Публічні методи** | `call(date)` / `perform` (сумісність). `cluster_baselines → Hash<cluster_id, baselines>` — один SQL, потрібен `InsightGeneratorOrchestratorWorker`. `process_cluster_batch(cluster_ids) → Integer` — обробка чанку кластерів для `GenerateClusterInsightWorker`. |
| **Зовнішні виклики** | `AlertDispatchService.create_fraud_alert!` |
| **Вихід** | `{ processed_count: Integer, date: Date }`. Створює `AiInsight` per tree та per cluster. |

> 🔴 **[ARCH.84] Вердикт за добу дістає КОЖНЕ активне дерево, а не лише те, що слало телеметрію.** Доти `process_cluster_trees` робив `next unless stats`, тож денормалізований `trees.latest_stress_index` лишався стояти з попереднього прогону НАЗАВЖДИ — «понеділковий 0.42 на вівторковій темряві». Це та сама підміна виміру, лише постаріла, і саме її уникає дзеркальний `Cluster#recalculate_health_index!` ([`04_01 §3`](04_01_Data_Models_and_Entities)). Тепер мовчазне дерево дістає **явний `nil`**. ⚠️ **Дір було ДВІ, і друга не закривається циклом:** обидва шляхи (синхронний `#perform` і шардований `#process_cluster_batch`) обходять лише кластери з даними (`cluster_baselines.keys`), тож кластер, що замовк ЦІЛКОМ, не відвідується взагалі — його трактує `InsightGeneratorService.reset_stress_outside(cluster_ids)`, один set-based `UPDATE` (дім один, викликачів два: сам сервіс і `InsightGeneratorOrchestratorWorker`). Механізм і межі — [`04_01 §2`](04_01_Data_Models_and_Entities).

> ⊕ **[FW.50, 2026-10-10] Доба ВИМІРЯНА, якщо в ній є хоч один не-panic рядок — не «якщо є температура».** Гейт стояв на `AVG(temperature_c)`, і поки температура була вигаданою на відмові АЦП, він тримав; з сентинелом CCM-кадр пише її NULL при живих решті полях, і доба застряглого температурного каналу читалась би тишею — випадала зі знаменника свідків слешингу (`DailyHealthRouter`) і за масової відмови штовхала кластер у blackout, тоді як бали за ті самі кадри нараховано. Тепер гейт — `COUNT(*) FILTER (WHERE NOT panic)` у тому ж згрупованому запиті; `average_temperature` такої доби — NULL, а підсумок каже «температуру не виміряно».
>
> 🔴 **[ARCH.84] Навчальний набір моделі стресу — ЛИШЕ деревні рядки, і дім множини — `AiInsight.stress_training_set`.** Тренер (`lib/tasks/ai_train.rake` — ⛔ **знято з дерева** разом із бекендним ML-шаром; урок про ДАНІ його переживає, бо стереже НАСТУПНОГО тренера, а `AiInsight.stress_training_set` лишається живим скоупом зі спекою) будував вектор фіч із `average_temperature` + `reasoning[max_acoustic]` — ⚠️ **ДВІ фічі з 2026-09-05**, не чотири: `avg_z` вилучено як DCI-печатку ([`00_07`](00_07_Action_Plan_Tracker) E.64/E.52), `avg_vcap` як вироджений VDDA-проксі (FW.50/ARCH.99); механізм ARCH.84 від цього не змінився, змінилась лише АРНІСТЬ вектора — а КЛАСТЕРНИЙ рядок не має жодної з них і досі, він агрегат. Доти вибірка йшла `daily_health_summary.where.not(stress_index: nil)` без фільтра типу, і кожен кластерний рядок заходив у набір як **`[0.0, 0.0]`** (0 °C, нуль акустики) з міткою від кластерного середнього — виміряно рантаймом; на трьох деревах це чверть набору. ⚠️ Напрямок несучий: на здоровому лісі мітка `0`, тобто модель училась би, що нульові покази — норма, і мовчазний сенсор класифікувався б здоровим. ⊕ Фільтр живе СКОУПОМ, а не рядком у rake, саме тому, що rake-таска спеки не має — носій інакше не існував би ([`04_01 §7`](04_01_Data_Models_and_Entities) `AiInsight`).
>
> 🔴 **[ARCH.84] Кластерний агрегат НАЗИВАЄ свою популяцію.** `aggregate_cluster!` пише не голе середнє, а середнє **плюс підставу**: `reasoning.measured_trees` (`.distinct` по деревах) і `reasoning.total_trees` (живий `COUNT` по `trees.active`) — дім контракту [`04_01 §7`](04_01_Data_Models_and_Entities) `AiInsight`. Доти єдиним носієм цієї різниці була проза `summary`, тож усі три машинні читачі (комерційний `backing_asset.cluster_health` · Celo-виплата · IPFS-доказ) не відрізняли кластер, виміряний на пʼяту частину, від виміряного повністю. ⚠️ Множина середнього — **`trees.active`**, як у `DailyHealthRouter` і `BlockchainBurningService#calculate_damage_ratio`: доти цей писач був ЄДИНИМ із чотирьох читачів доби, хто брав `cluster.trees` цілком, тобто пускав інсайт мертвого дерева в середнє живого лісу.
>
> 🔴 **Писачів стресу ТРИ, усі обходять колбеки — тож броадкаст мапи в кожному ЯВНИЙ.** `update_column` (вимір · занулення мовчазного) і `update_all` (`reset_stress_outside`) не пускають `after_update_commit` узагалі, а колір маркера тримає саме `latest_stress_index` — отже без явного виклику чесний колір не доїжджав би до відкритого дашборда ЖОДНОГО разу ([`04_01 §2`](04_01_Data_Models_and_Entities), друга половина пари). ⚠️ Обхід колбеків тут свідомий (hot path, знаменник ~10¹² — [`00_01 §1.1`](00_01_Vision_Mission_and_Roadmap)), тож повертати звичайний `update!` не треба; треба **не забути броадкаст, додаючи ЧЕТВЕРТОГО писача**. ⚠️ І кожен із трьох стріляє лише на РЕАЛЬНІЙ зміні (`stress_changed` · `where.not(latest_stress_index: nil)` · гард на вже-порожнє): безумовний броадкаст на нічному проході — не марнотратство, а DoS на власний дашборд. У масовій гілці набір ще й звужено `.geolocated` (бо `broadcast_map_update` сам гейтується координатами), а колонка синхронізується **в памʼяті**, не `reload`-ом: `update_all` щойно поставив одну колонку у ВІДОМЕ значення, тож перечитування рядка додало б по SELECT-у на дерево — N+1 рівно на тому шляху, заради ефективності якого set-based `UPDATE` тут і стоїть. ⚠️ Пін на цю синхронізацію окремий і потрібен: без неї броадкаст поїде з учорашнім числом, тобто мертвий колір із живим сокетом. Носій — по приклад-піну на писача (`spec/services/insight_generator_service_spec.rb`), кожен mutation-verified окремо.

> 🧱 **Система REGION-AGNOSTIC за дизайном, і це присуд, а не збіг.** Фрод і стрес рахуються від добових середніх ВЛАСНОГО кластера (`cluster_baselines` — `AVG` по `cluster_id`), тож «тропічний проти бореального» не є дефектом цього шару: базлайн приходить із того самого лісу, що й вимір. ⛔ **Не додавати region-колонку в `ai_insights`** і **не чіпати `data_region`** — та колонка про GDPR-residency даних, а не про клімат; сплутати їх означає завести другий дім чужого рішення. ⚠️ **Єдиний абсолютний climate-вхід — ML-фіча `average_temperature`, і сьогодні вона НЕ ЖИВА: вектор пішов разом зі знятим ML-шаром, тож вада повернеться разом із моделлю, а не стоїть зараз**: модель, натренована на одному біомі, зміщена в іншому. Евристика цієї вади вже НЕ має (ambient-temp член прибрано E.64), а лік для моделі — cluster-relative deviation, дзеркало sap; він не потребує ЖОДНИХ regional даних і дозріває разом із retrain-подією ([`00_07`](00_07_Action_Plan_Tracker) E.52).
>
> **🌫️ VPD weather-confounder gate [wired no-op з 2026-08-16 · структурно інертний, тригер — прямий вимір стану дерева, HW.32]:** Щоб не штрафувати за погоду (де-ризик [`05_05 §6/§7`](05_05_Slashing_and_Risk_Policy)), `stress_index` мав дисконтуватись, коли пригнічений прямий сигнал стану дерева пояснюється **погодою**, а не хворобою: насичене повітря (дощ/туман → **низький VPD**) дає нульову транспіраційну тягу → сік природно падає на здоровому дереві. 🔴 **Інертність тут СТРУКТУРНА, не «до калібрування»:** гейтові потрібні ДВА входи — погода І пряме відхилення стану дерева, — а другого немає взагалі (`sap_flow` писача не мав і знятий), тож дисконтувати лише за вологим днем означало б **вибачати посуху погодою** без жодного підтвердження з дерева. Сигнатура зведена до `apply_weather_confounder(stress_index, _avg_vpd)` і повертає вхід незміненим. ⚠️ Чому гейт лишено, а акустичний терм — ні: **напрямок**. Цей тільки ЗНИЖУЄ, тож його мовчання нічого не вигадує; терм, що стрес ПІДВИЩУВАВ, мовчати безпечно не вміє. 🔓 Тригер оживлення — поява прямого виміру стану дерева, який погода може імітувати (TWD дендрометра — [`00_07`](00_07_Action_Plan_Tracker) HW.54 Р3(в) · еталонний sap-flow), не VPD-калібрування; `delta_t` (`metabolism_s`) таким виміром не є — він міряє потужність комірки ([`01_03 §4`](01_03_EBFC_Enzymatic_Bio_Fuel_Cell)). `avg_vpd` плюмиться через `prefetch_tree_stats` (`AVG(vpd)`) і пишеться у `reasoning`. ENV-ручки калібрування (`VPD_CONFOUNDER_LOW_KPA` · `VPD_CONFOUNDER_MAX_DISCOUNT`) знято разом із тілом методу; носія порогів при оживленні не обрано (пороги slashing-шляху живуть у `SystemParameter`, [`05_05`](05_05_Slashing_and_Risk_Policy)); **жодного вгаданого kPa-порогу в slashing-шляху**. **Три залежності перед активацією (свідомо НЕ хардкодимо вгадані пороги у slashing — це суперечило б де-ризику):** (1) бекендного ML-шару немає ([`00_07`](00_07_Action_Plan_Tracker) E.52) — евристика є ЄДИНИМ шляхом, і повернення моделі гейтоване присудом E.52, а не цим чеклістом; (2) 🔴 `calculate_stress_index_heuristic` прямих термів БІЛЬШЕ НЕ МАЄ — обидва (sap + acoustic) зняті, підстава й умова повернення — [`05_05 §7`](05_05_Slashing_and_Risk_Policy); евристика без прямого сигналу вердикту не дає (`nil`, ⚖️ E.64 (Б) 2026-10-10; до того — стеля 0.6 < 0.83), тобто нею слешинг недосяжний. **[E.64] conformance** — прибрано degenerate `avg_z>2`/weather-`temp` confound-члени, Z-anomaly bounded (не auto-1.0, «Z alone never slashes»), **[SLASH-1 P0]** `vm_error` (status 3) стресу не підвищує (софт-збій ≠ біо-стрес; старий `≥3 → 1.0` робив кластерний OTA-баг max-стресом = тригер слешу + damage-sizing разом; ops-сигнал живе у `firmware_fault`-алерті); (3) пороги «низький VPD» (kPa) + величина знижки — з **ground-truth калібрування** [`05_05 §8`](05_05_Slashing_and_Risk_Policy). Firmware VPD — `HW.32`/[`03_01`](03_01_Firmware_Lifecycle_and_DMA) (ще не шле → `vpd` nil; гейт інертний і без цього — структурно). **Активувати лише після тригера (прямий вимір ↑) і VPD на дроті (слот — ⚖️ FW.59), з порогами калібрування (3); ML-retrain знято разом із предметом (1).**

### `SilkenNet::Attractor`

| | |
|---|---|
| **Файл** | `app/services/silken_net/attractor.rb` |
| **Вхід** | `(x_prev, y_prev, z_prev)` (Float×3, ∈ ℝ — попередня точка фазового простору або K_seed-derived cold start), `temp` (Float °C), `acoustic` (Integer events), `delta_t_s` (Integer с, default: `BASELINE_DELTA_T_S=60`), `vcap_mv` (Integer мВ, default: `NOMINAL_VCAP_MV=3300`) |
| **Що робить** | Обчислює Z-значення атрактора Лоренца. σ=10, ρ=28, β=8/3 (base). 250 ітерацій, timestep=0.01. **[FIX FW.7]** `Float` (IEEE 754 double) — ідентично firmware mruby для Dual Computation Integrity. BigDecimal замінено на Float: різна математика давала розбіжність Z на десятки одиниць після 250 ітерацій хаотичної системи. Clamp: σ∈[5,30], ρ∈[10,50]. **[E.63]** β = `BASE_BETA` фіксований — `perturb_beta` ВИДАЛЕНО (метаболізм перенесено у `growth_points` напряму, не через β; присуд 00_07 E.63). `calculate_z_from_state` приймає `delta_t_s`/`vcap_mv` лише для сумісності — на Z вони не впливають. **[SEC.11]** Sole entry-point — `calculate_z_from_state(x_prev, y_prev, z_prev, …)`. Legacy `calculate_z(seed, …)` видалено (hard cutover). DID не є входом — `(x_prev, y_prev, z_prev)` приходять з попереднього `TelemetryLog.lorenz_state_*` (warm) або з `SeedDerivation.initial_state(K_seed, epoch_day)` (cold). |
| **Вихід** | `calculate_z_from_state → [z_rounded, x_final, y_final, z_final]` (Float×4). `homeostatic? → Boolean`. `generate_trajectory(x₀, y₀, z₀, …) → Array<Float>` (плаский масив x,y,z × 250 для Three.js). |
| **Константи** | β = `BASE_BETA = 8/3` (фікс, [E.63] — β більше НЕ збурюється). `growth_points` formula живе на пристрої ([`03_04 §4.3`](03_04_mruby_Lorenz_Attractor), метаболічна `m(delta_t)`); ECB-кадр backend лише декодує `(byte & 0x1F) * 2`, а бали CCM-кадру рахує сам — `expected_homeostasis_gp(ema)` × 2, заява пристрою — тест відповідності (`TelemetryUnpackerService#ccm_growth_points`, FW.66 (Б)). `BASELINE_DELTA_T_S`/`NOMINAL_VCAP_MV` лишаються default-аргументами сигнатур (на Z не впливають) |
| **Примітка** | `generate_trajectory`: перший триплет (індекс 0–2) — початкова точка `(x₀, y₀, z₀)` до інтеграції; інтеграція Лоренца починається з індексу 3 (`i=3` → крок 1). |

### `SilkenNet::SeedDerivation` 🔐 [SEC.11]

| | |
|---|---|
| **Файл** | `app/services/silken_net/seed_derivation.rb` |
| **Вхід** | `derive_seed(device_uid, master_key: nil)` — DID/UID пристрою (позиційний String) + опційний master key (SEC.3 DI); `initial_state(seed_bytes, epoch_day = current_epoch_day)` — 32-байтний `K_seed` + UTC epoch day (`Time.now.utc.to_i / 86_400`) |
| **Що робить** | Криптографічна основа для `(x₀, y₀, z₀)` атрактора Лоренца. **`derive_seed`:** виводить per-device `K_seed = HKDF-SHA256(master_key, salt="silken-lorenz-v1", info="silken-lorenz-seed\|<DID>", len=32)`; ikm = `master_key:` параметр (фабрична `Session` несе його від `MasterKeySource` — SEC.3 DI) або ENV-fallback `PROVISIONING_MASTER_KEY`. Викликається при provisioning з `HardwareKeyService#provision`. Повертає 64-символьний HEX (upper) щоб лягло у ту саму колонку, що й `aes_key_hex`. **`initial_state`:** обчислює `digest = HMAC-SHA256(K_seed, "init\|" + epoch_day_be8)`; розпаковує в `(x₀, y₀, z₀) ∈ [-1, +1]³` через `signed_unit_float` (8 байт → big-endian uint64 → `(n - UINT64_HALF) / UINT64_HALF`). Daily `epoch_day` rotation дає forward secrecy ≤ 24 год (⚠️ не тримається — нота під таблицею загроз [`03_06 §3`](03_06_Factory_Flashing_and_Key_Provisioning)). Hard cutover: raise `SecurityError` без master key (no SecureRandom fallback ANYWHERE — навіть у dev/test, які pin-ять ключ у `spec/rails_helper.rb`). |
| **Вихід** | `derive_seed → 64-char HEX String (upper)`; `initial_state → [x0, y0, z0]` (Float×3) |
| **Алгоритм та парність** | OpenSSL HKDF-SHA256 (RFC 5869) + HMAC-SHA256. Host-parity test `firmware/test/test_seed_derivation.c` валідує OpenSSL ↔ `silken_sha256.h` (pure-C) байт-ідентичність на детермінованих векторах + 100-case fuzz. Backend ↔ firmware деривують `(x₀, y₀, z₀)` byte-identical для тієї самої пари `(K_seed, epoch_day)`. |
| **Викликається з** | `HardwareKeyService#provision` (provisioning), `TelemetryUnpackerService` (cold-start dispatch) |
| **Зовнішні виклики** | `OpenSSL::KDF.hkdf`, `OpenSSL::HMAC.digest("SHA256", …)` |
| **Безпека** | `K_seed` ніколи не залишає Ruby-процес у відкритому вигляді (in-process derivation: master key приходить параметром від фабричної `Session` (SEC.3 DI) або з `ENV["PROVISIONING_MASTER_KEY"]` — в обох випадках без серіалізації). DID використовується лише як `info`-string у HKDF (namespace separator) — криптографічно безпечно. Cross-ref: [`03_06 §3`](03_06_Factory_Flashing_and_Key_Provisioning) Lorenz K_seed Derivation, [`03_04 §3` Крок 1](03_04_mruby_Lorenz_Attractor#крок-1-походження-початкових-координат-x₀-y₀-z₀-sec11). |

### `SilkenNet::GeoUtils`

| | |
|---|---|
| **Файл** | `app/services/silken_net/geo_utils.rb` |
| **Вхід** | `lat1, lng1, lat2, lng2` (Float, WGS-84) |
| **Що робить** | Haversine distance calculation між двома GPS-точками. |
| **Вихід** | `haversine_distance_m → Float` (метри). |

### `SilkenNet::EntropyCalculatorService` — ⛔ ВИДАЛЕНО 2026-09-05

⛔ Сервіс, обидва воркери (`ClusterEntropyAnalyzerWorker` · `ClusterEntropySweepWorker`), cron, метрика й Grafana-поверхня знято ОДНИМ комітом. Тут доти стояла таблиця з рядком «інтерпретація Z-розподіл → здоровʼя лісу — недоведена гіпотеза; сигнал, не вердикт» — і саме ця обережність виявилась недостатньою: **гіпотезу зміряли, і вона хибна не в силі, а в предметі.** Прогін продовими класами (N=200, R=500) показав, що ліс із НУЛЬОВОЮ біологічною різницею дає H = 0.9077 ± 0.0106 — «здорова смуга» була криптошумом зерен `K_seed`, а не властивістю лісу; на власному сценарії синхронізованого стресу детектор промахувався у 94 %. Повний вимір, ціна й заборона на відродження — у МІСЦІ ДІЇ (над enum `entropy_anomaly: 6` в `app/models/ews_alert.rb`) + [`06_03 §2.6`](06_03_Prometheus_Observability); відкрите — [`00_07`](00_07_Action_Plan_Tracker) E.64.

### `SilkenNet::LorenzValidationService` [Lorenz de-risk]

| | |
|---|---|
| **Файл** | `app/services/silken_net/lorenz_validation_service.rb` |
| **Вхід** | парні `(telemetry, ground_truth)`-спостереження (передаються аргументом — **pure / read-only**, без DB-доступу й slashing-side-effects) |
| **Що робить** | Ground-truth validation harness для калібрування **ПРЯМОГО** сигналу (`stress_index` ↔ занепад) — ⚠️ **не для гіпотези «Lorenz Z ↔ здоровʼя»: ту СПРОСТОВАНО ⚖️ 2026-09-05, а не «поки не доведено»** (Z = DCI-печатка; лід картки суперечив її ж ⛔-блоку нижче) ([`05_05 §8`](05_05_Slashing_and_Risk_Policy); партнер аналізу — ЧНУ, [`00_02 §1.1`](00_02_Academic_Integration_and_IP)): Spearman-кореляція `stress_index` ↔ занепад, плюс МАРГІНАЛЬНІ ρ для `z_value` і `sap_flow` окремо. Push-button аналіз для ЧНУ після збору парних даних (сигнал, не вердикт). ⛔ **Інкрементальної величини харнес більше не рахує [E.64, 2026-09-04]:** `z_incremental_over_sap` знято, бо міряв різницю МАРГІНАЛЬНИХ ρ (не incremental value) і обслуговував критерій, який сам скасовано присудом «Z = DCI-only» ([`05_05 §8.1`](05_05_Slashing_and_Risk_Policy)). ⚠️ Ненульова `spearman_z_vs_decline` є очікуваним підписом того, що Z несе ПОГОДУ (`ρ = 28 + 0.2·temp`), а не доказом предиктивності — читати її як друге означає відтворити рівно ту пастку, яку присуд зняв. |
| **Вихід** | `report` (Hash кореляцій). Чиста функція. |

### `TreeChronicleService`

| | |
|---|---|
| **Файл** | `app/services/tree_chronicle_service.rb` |
| **Вхід** | `tree:` (Tree AR instance), `page:` (Integer, default: 1), `per_page:` (Integer, 1–100, default: 20) |
| **Що робить** | Агрегує «цифровий життєпис» дерева з 4 джерел: `AiInsight` (homeostasis / stress / fraud; доба без виміру стресу запису не дістає — `else`-гілка інакше друкувала б «гомеостаз», ⚖️ E.64 (Б)), `EwsAlert` (alert + recovery при resolved), `MaintenanceRecord`, `BlockchainTransaction` (status: confirmed). Об'єднує всі записи у єдиний масив `Entry` (Data.define), сортує за датою DESC, пагінує вручну через `Pagy::Offset` (без додаткових DB-запитів на весь масив). Ліміти: 50 insights, 30 alerts, 20 maintenance, 20 blockchain. Не потребує нових таблиць. |
| **Зовнішні виклики** | `TreeChronicle::TextFormatter` — генерує i18n-ready текстові шаблони |
| **Вихід** | `{ entries: Array<TreeChronicleService::Entry>, pagy: Pagy::Offset }`. Entry fields: `date, event_type, icon, title, description, severity, source_type, source_id`. |
| **Масштабування** | Кожна модель має індекси на `created_at + tree_id`. `per_page` обмежено 100. |

> 🔴 **Хроніка й `EwsAlert` говорять РІЗНИМИ словниками severity — і перекладати їх треба тут, на межі, де видно обидва.** Хроніка веде власний (`stable`/`info`/`warning`/`critical`), модель — інший (`low`/`medium`/`critical`). Доти сервіс вливав чуже значення сирим `to_sym`, і `:medium` не збігався з жодною гілкою → діставав ту саму дефолтну зелень, що й `:stable`: **тривога середньої тяжкості малювалась як «усе гаразд»**. Дім перекладу — явна тотальна мапа в сервісі (`ALERT_SEVERITY_TO_CHRONICLE` + `fetch` без зеленого дефолту), НЕ CSS-хелпер у компоненті: той знає лише ОДИН словник, тому фізично не може помітити, що прийшло чуже слово. Сторожа — спека, що ітерує реальні `EwsAlert.severities.keys`, тож нове значення enum'а її червонить. Узагальнення: **щойно два доми діляться назвою осі, але не її значеннями, мовчазний фолбек перетворює неспівпадіння на «нормальний» стан.**
>
> ⊕ **А для гілки `stress` severity вирішує не словник, а ПОРІГ — сирий `stress_index >= 0.8`, і це свідомо НЕ slash-поріг.** Сам slash-поріг (`AiInsight.slash_stress_threshold`) вживається в [`05_05 §3`](05_05_Slashing_and_Risk_Policy), а як DAO-параметр живе в реєстрі GOV.1 ([`05_06`](05_06_Governance_and_DAO)); тутешні `0.8` належать ширшій insurance/UI-шкалі, яку `AiInsight` тримає окремо від slash-осі свідомо (spread `0.8`↔`0.83` задокументовано в картці `DailyHealthRouter` нижче). ⛔ **«Задокументовано» тут ≠ «звідти роздається»:** пороги лишаються **per-consumer** — `critical_count(threshold)` бере поріг АРГУМЕНТОМ, а insurance-шлях кладе власний літерал поверх `router.insights`; живий дім slash-порога — `SystemParameter :stress_threshold` (GOV.1). 🔴 **Тому дротувати цей поріг на DAO-значення було б дефектом, а не фіксом:** голос governance про РОЗМІР спалення почав би перефарбовувати картку дерева. Дзеркальний сайт тієї самої шкали — маркер мапи ([`04_04`](04_04_Phlex_UI_and_Tailwind), щабель `0.4`/`0.8`); обидва живуть сирими літералами, і саме тому вони названі тут — щоб наступний читач не прийняв їх за забутий хардкод slash-порога. ⊕ **І порогів у цій картці ДВА, з РІЗНИМИ предметами:** `0.3` вирішує, чи подія взагалі ПОТРАПИТЬ у хроніку, `0.8` — лише її `severity` всередині вже показаної. Тому нижній щабель мапи (`0.4`) дзеркалом `0.3` **не є**: там обидва пороги фарбують той самий маркер, тут перший керує видимістю, другий — тоном, і розходження `0.3`↔`0.4` легальне за побудовою, а не drift.

### `TreeChronicle::TextFormatter`

| | |
|---|---|
| **Файл** | `app/services/tree_chronicle/text_formatter.rb` |
| **Вхід** | Модельні об'єкти (AiInsight, EwsAlert, MaintenanceRecord, BlockchainTransaction) |
| **Що робить** | Централізує всі текстові шаблони хроніки. Методи: `homeostasis_title/description`, `stress_title/description`, `fraud_title/description`, `alert_icon/title/description`, `recovery_title/description`, `maintenance_title/description`, `blockchain_title/description` (ім'я несе НАПРЯМОК-агностичну назву свідомо — [ARCH.101]). |
| **i18n** | ✅ **Локалізовано ЦІЛКОМ (4 локалі), 2026-08-17.** Шаблони живуть у `trees.chronicle.templates.*` під єдиною scope-константою `TEMPLATE_SCOPE`; мітки доменних enum'ів беруться з ВЛАСНИХ домів і тут не дублюються — `alerts.types.<type>` через `ALERT_TYPE_SCOPE` (реюзає й `Alerts::Row`), `MaintenanceRecord.action_type_label`, `BlockchainTransaction.token_type_label` (той деривує ім'я з `ERC20(name, symbol)`, тож хроніка називає монету так, як контракт). 🔴 **Дві форми, куплені саме тут:** напрямок (спалено ⊥ намінтовано) — ДВА окремі ключі, а не булевий параметр (в іншій мові дієслово стоїть в іншому місці речення), а тривалість інциденту — **plural-БЛОК** (`count:`), бо `"day".pluralize(n)` давав англійське `-s` у кожній мові. Іконки лишаються Ruby-мапою `ALERT_ICONS` (гліфи locale-інваріантні; у YAML parity-гейт вимагав би 4 однакові копії кожного емодзі). Fail-open збережено (сире значення / `⚠`), тож повноту проти enum'а тримає **спека**, а не CI: `i18n-tasks` звіряє локаль з локаллю, ніколи з моделлю ([`04_04 §12.14`](04_04_Phlex_UI_and_Tailwind)). ⚠️ Хроніка будується в РЕНДЕР-ЧАС і не персиститься — локаль тут завжди локаль ГЛЯДАЧА; кешувати ці рядки поза запитом не можна. |
| **Вихід** | Рядки (String). |

---

## 🔗 4. Домен: Блокчейн — Polygon (Primary Chain)

### `BlockchainMintingService`

| | |
|---|---|
| **Файл** | `app/services/blockchain_minting_service.rb` |
| **Інтерфейс** | Два методи: `.call(id: Integer, telemetry_log: nil)` — одиночний мінтинг; `.call_batch(ids: Array<Integer>, telemetry_log: nil)` — пакетний мінтинг |
| **Вхід** | `.call`: `id` (Integer); `.call_batch`: `ids` (Array\<Integer>); `telemetry_log:` (опціонально, для oracle-driven flow) |
| **Що робить** | Пакетна емісія SCC/SFC на Polygon через `mint` або `batchMint`. Guard clauses: oracle-гілка `verified_by_iotex?` + `oracle_status_fulfilled?` (enum method) — Path 1; KYC-гейт = `wallet.kyc_approved_for_minting?` [KYC.1] — усі шляхи. **[BLOCKER-11 / S6.12]** Guards `verified_by_iotex?` + `oracle_status_fulfilled?` активні **лише** при `telemetry_log:` (oracle-driven flow Path 1). У tokenomics-flow Path 2 (`TokenomicsEvaluatorWorker → EvaluateTreeBatchWorker → wallet.lock_and_mint! → process_batch → call_batch(ids)` без `telemetry_log:`) ці перевірки **свідомо пропускаються** — `growth_points` вже зараховані через `Wallet#credit_telemetry!` (відро E.64) після AES-256-CBC decrypt + `valid_sensor_data?` у `TelemetryUnpackerService` (per-packet integrity perimeter). `wallet.kyc_approved_for_minting?` [KYC.1] — **єдиний обов'язковий guard для всіх шляхів** (статус БЕНЕФІЦІАРА адреси: власна → власний `hadron_kyc_status`, custodial → успадковує `organizations.hadron_kyc_status`). Non-approved → **per-tx SKIP (S2), НЕ raise**: гаманець виключається з батчу, tx лишається `:pending` (чекає KYC-верифікації), `locked_points` не звільняються, решта батчу мінтиться. Spec coverage: `spec/services/blockchain_minting_service_spec.rb` → context "tokenomics flow without telemetry_log [S6.12]". Cross-ref: [`05_02`](05_02_Proof_of_Growth_Pipeline#усі-шляхи-до-walletlock_and_mint-guard-inventory-doc7) — усі шляхи до `lock_and_mint!` (Guard Inventory, DOC.7). Dynamic Tax 2% при carbon_coin + недофінансований страховий пул (→ DAO Treasury) — **[DOC-T.89]** обидві половини умови питає One-Home предикат `taxing?(token_type)`, мемоїзований per-instance (два call-site'и — `build_batch_arrays` і `tax_rate:` архів-групування — інакше розійшлись би на межі 15-хв кеша балансу казни; дім умови — розділ Dynamic Tax у [`05_03`](05_03_Tokenomics_SCC_and_SFC)). `Kredis.lock(expires_in: MINT_LOCK_TTL)` серіалізує NONCE підписанта — і лише його. 🔒 **[ARCH.62, ⚖️ делеговано 2026-09-22] «Ніхто двічі не мінтить рядок» тримає не час локу, а СТАН:** `claim_for_dispatch` під `FOR UPDATE` читає свіжий статус і флипає в `:processing` лише справді вільне (`:pending`; `:failed` — тільки без `locked_points`, бо `fail` уже повернув бали гаманцеві й повторний мінт подвоїв би емісію). Перехід іде `update!` на тому самому обʼєкті, тож MRV.1-ланцюг бачить `pending→processing`. Гілка `Kredis::LockTimeout` рядків НЕ чіпає: джоб без локу не володіє жодним. Підстава переносу — вимір: жоден TTL цієї гарантії не тримає (стеля ОДНОГО RPC — 60 с HTTPX-дефолту, найгірший легальний прохід — увесь батч поштучно по 6 RPC на `transact`, а `Kredis.lock` мовчки обрізає TTL до `Kredis::MAX_LOCK_TTL`). Тож протухлий лок коштує nonce-колізії → `manual_review` (money-safe), а не подвійного мінту; пін на TTL лишився один — не перевищувати стелю примітиву. ⚠️ Найслабша ланка присуду: claim тримається, доки жоден ІНШИЙ писач не пише `status` на невзятому рядку, — гейта на це немає; тримають свіп за формою (2026-09-22 зняті rescue `LockTimeout` · reset `:processing→:pending` і глобальний rollback у `MintCarbonCoinWorker`; `MintingRollbackService` звужено до свіжого `:pending` під row-lock) і гоча web3 #39. ⛔ Claim бере лише `direction: :mint · blockchain_network: "evm"`: слеш-інтент народжується `:pending` на адресу організації, і без фільтра колектор змінтив би суму вироку, а не-EVM рядок — на Polygon. ⊕ ⛔ **Вхід сервісу бере лише ВАЛЮТИ наших контрактів** — `BlockchainTransaction::OWN_TOKEN_TYPES` (`own_currency`, INS.1, 2026-11-04): фільтр claim — про мережу й напрямок, не про валюту, тож Etherisc-USDC (`evm`, `direction: :mint` за дефолтом) пройшов би його, а `:pending` Solana-USDC і Celo-cUSD бачить auto-discovery; чужий рядок лишається `:pending` для власного тракту. Той самий перелік стоїть у `MintingRollbackService` — інакше `locked_points == nil` чужого рядка читався б legacy-мінтом і знімав холд гаманця (web3 #34). Ціна відмови від числа: per-RPC стеля 60 с не обмежена, тож прохід, довший за TTL, дає nonce-колізії й ручну звірку. `transact` (fire-and-forget). Prometheus metric `SCC_MINTED_TOTAL`. **[ARCH.62]** per-token inert circuit-break: `mint_circuit_broken?(token_type)` читає Kredis `mint:circuit_broken:<token>` (ставить `Treasury::MonitorService` при volume-аномалії за `:mint_circuit_breaker_enabled`, default off); tripped → HOLD цього token'а у `:pending` (re-runnable наступним циклом, **НЕ** escalate — чистий never-broadcast tx не осиротюється); fail-open на Redis-збої (money liveness > optional stop-loss). **[B-05]** `insurance_pool_requires_funding?` — on-chain `balanceOf` через `Web3::Erc20Reader`: `INSURANCE_POOL_THRESHOLD = 100_000 SCC`; кеш 15 хв (ключ `dao_treasury_balance_wei` — **[One-Home]** спільний з `Insurance::ReserveGate` → 1 RPC/вікно на обидві фічі); timeout 10 сек; failsafe → `false` при збої RPC ([E.46]: не штрафуємо мінтинг під час деградації — false-negative безпечніший за постійний 2%). **[INF.22]** Перед мінтом перевіряється баланс MATIC oracle-гаманця (`get_balance`): поріг `oracle_min_balance_matic` (SystemParameter, default 0.05, governance-aware, 24h cache) — недостатній баланс → raise зупиняє весь батч до поповнення. **[DRY-RUN GUARD]** Перед кожним `batchMint` виконується `eth_call` симуляція (`batch_dry_run_reverts?`) — zero-gas виконання на поточному блоці. Якщо симуляція повертає EVM revert (ознаки: `"revert"`, `"execution reverted"`, `"out of gas"`), активується **Binary Search Poisoned Record Isolation** (Divide & Conquer): замість наївного fallback на N×`mint()`, алгоритм розбиває батч навпіл і тестує кожну половину через `eth_call` dry-run. "Чисті" половини відправляються через `batchMint`, "отруйні" — далі діляться рекурсивно до `MIN_BINARY_SEARCH_SIZE=4` або `MAX_BINARY_SEARCH_DEPTH=6`. Результат: для типового сценарію (1-2 отруйних з 100) ~14 `eth_call` + 2-3 `batchMint` замість 100 `mint()`. `POISONED_RATIO_THRESHOLD=0.3` — при >30% отруйних binary search неефективний → fallback на індивідуальні mints. `send_clean_batch` відправляє чисті підбатчі через `batchMint` з fallback на `mint_individual` при збої transact. Мережеві помилки (RPC timeout) не рахуються як revert — оптимістичний фолбек на `transact`. **[E.60 Фаза 1б]** transact-цикл іде **per-archive_batch-підгрупою** («один on-chain виклик = один root»): `mint`/`batchMint` 4-арг (+`bytes32 archiveRoot`, симетрично SCC/SFC — один ABI); батчі будує `Mrv::TelemetryArchiveBatchService` у `process_token_group` ПІСЛЯ KYC/SEC.13/circuit-фільтрів, ПОЗА Kredis-локом; bisect/clean/individual — У МЕЖАХ підгрупи, всі несуть її root (N:1). Rescue живе ПЕР-ПІДГРУПОЮ (збій пізньої групи не чіпає вже-`:sent` ранню; safe_fail re-raise'иться ПІСЛЯ проходу всіх груп → retry перемінчує лише `:failed` без балів, growth-рядок одужує СВІЖОЮ tokenomics-tx); **claim** (`claim_for_dispatch`, [ARCH.62]) бере лише вільні рядки — чужі `:processing`/`:sent`/`:manual_review` і `:failed` з балами не флипаються (double-mint guard на retry й на протухлому локу). Семантика — One-Home [`05_02 §E.60`](05_02_Proof_of_Growth_Pipeline). |
| **Зовнішні виклики** | Polygon RPC (`ALCHEMY_POLYGON_RPC_URL`), `Web3::RpcConnectionPool`, `Web3::WeiConverter`, `BlockchainConfirmationWorker.perform_in` |
| **Вихід** | `tx_hash` (String). Оновлює `BlockchainTransaction.status = :sent`. Turbo Stream broadcast балансу гаманця. |

### `BlockchainBurningService`

| | |
|---|---|
| **Файл** | `app/services/blockchain_burning_service.rb` |
| **Вхід** | `organization_id`, `naas_contract_id`, `source_tree:` (опц.), `contractual:` (опц.), `target_date:` (опц. Date — прокидається з `ContractHealthCheckService` через `BurnCarbonTokensWorker`; nil → `AiInsight.reporting_date` [ARCH.100]), **`stress_threshold:` · `slash_gamma:` · `penalty_factor_max:`** (опц. — право ПОДІЇ, не право ВИКОНАННЯ [E.67]) |
| **One-Home права вироку** | `BlockchainBurningService.frozen_verdict_law(stress_threshold:)` — ЄДИНИЙ писач знімка: читає `slash_gamma`/`slash_penalty_factor_max` із `SystemParameter` у мить рішення й віддає хеш зі СТРІНГОВИМИ ключами. 🔴 Підстава не косметична: між рішенням і виконанням лежить черга, тож DAO-голосування в цьому вікні судило б подію законом, ухваленим ПІСЛЯ неї. `nil` у будь-якому полі → сервіс падає назад на поточні значення (шлях ре-enqueue старих джоб) |
| **Що робить** | Slashing Protocol. Розраховує `damage_ratio` через `AiInsight` (частка дерев зі `stress_index ≥ effective_stress_threshold` — **той самий поріг, що ТРИГЕРИВ** слеш у health-check, і саме той, а не перечитаний DAO-live у момент виконання: [SLASH-1, 2026-08-25] тригер ФІКСУЄ поріг і передає його kwarg'ом `stress_threshold:` поруч із `target_date`. Доти ARCH.46 звів обидві половини вироку на одну ДОБУ, лишивши їм два різні МОМЕНТИ читання, тож голос governance чи межа 24-год TTL між диспатчем і виконанням розводили тригер із розміром — напрямок асиметричний: поріг ЗНИЖЕНО у вікні → burn більший за підставу, на якій тригер спрацював. `nil` → сервіс читає DAO-live сам, бо tree-death/dClimate/contractual розміру з вибірки не питають; GOV.1). **[ARCH.46]** genuine no-data (нема AiInsight за `target_date`) → `:frozen` (freeze, НЕ breach/burn), а не worst-case 100%; `target_date` прокинутий від health-check (без перерахунку доби у свій момент → інакше інша доба → хибне 100%); `contractual`-форфейтура — виняток (повне погоджене вилучення). 🔴 **Але «повне» звужено ⚖️ 2026-09-04 [SLASH-1]: на contractual-шляху база несе ВІКНО термін договору** (`forfeiture_window` = `start_date … cancelled_at`) — доти вихід із продовження палив емісію попереднього, виконаного договору. ⛔ **На слешинг-за-провину вікно НЕ поширюється** (питання про шкоду лісу ⊥ обсяг угоди), і межа стережеться ДВОМА дзеркальними пінами, мутаційно доведеними в протилежні боки. Підстава + клієнт-видимий бік — [`00_04 §4`](00_04_Nature_as_a_Service_Contracts). Викликає `slashUpTo(investor_address, amount_wei, contextHash)` на Polygon ([SLASH.2] atomic clamp; pre-read `balanceOf` → `escalate_evasion!` на порожньому балансі). Маркує `NaasContract.status = :breached` — ⛔ **`unless @contractual`, і виняток несучий** [SLASH-1]: добровільний early-exit замовника лишається `:cancelled`, інакше сервіс перезаписував би чужий термінальний стан і утримував 5% премії у Real-Yield звіті (`total_insurance_premiums` рахує `[active, fulfilled, breached]` — [`04_01`](04_01_Data_Models_and_Entities)); обидва сайти (happy-path і `rescue`) несуть той самий гард. **[ARCH.45]** durable intent-marker (`BlockchainTransaction` `:pending`→`:sent`, `sourceable:` contract) ПЕРЕД on-chain slash + `unsettled_within(2h; :manual_review — age-unbounded)` guard ПІСЛЯ positive-A gate (`:sent` → не re-slash; `:pending` → старий intent у `:failed`) — закриває double-burn crash-window. **[ARCH.53 TOCTOU]** guard-читання і transact-вікно серіалізує per-contract non-blocking **`Kredis.lock`-claim** (`slash:claim:{id}`, TTL 2min; ⊕ [SLASH-1, ⚖️ 2026-09-23] «одна шкода — один слеш» МІЖ договорами кластера тримає не він, а `#claim_verdict!` — перевірка воріт Кат-A і створення інтенту в одній транзакції під рядковим локом кластера, упритул і після всіх RPC вироку, бо TTL claim'а спливає, поки ті висять; Redis SET NX + UUID-токен + Lua-CAS-release — безумовний delete після TTL-експірі знімав би чужий claim; конфлікт → `Kredis::LockTimeout` поза step-3 rescue → чистий Sidekiq-retry, який бачить інтент переможця) — дві істинно-конкурентні екзекуції більше не проходять guard одночасно. Відкинуті субстрати: партиційний partial-UNIQUE неможливий (`PARTITION BY RANGE(created_at)` вимагає partition-key в unique); `Rails.cache` = SolidCache у prod — `unless_exist` там НЕ атомарний для неіснуючого рядка (`SELECT FOR UPDATE` не лочить відсутнє → обидва конкуренти acquire); `unique_for` = Enterprise-шим (DOC-R.10, дозакупити перед mainnet — позначено коментарем на воркері). **[SLASH-1 gap-D]** freeze піднімає `EwsAlert(:field_audit)` (не `:system_fault`); `comms_no_ack?`/`critical_unmaintained?` виключають `:field_audit` → freeze більше не самонакручує `penalty_factor`. **[ARCH.57]** кожен вердикт → audit-ланцюг організації (`slash_verdict_burn` з damage/slash-ratio + contractual-vs-positive-A · `slash_verdict_frozen` з reason · `slash_verdict_evasion`; **chain-only** — fraud-attribution/DID/пороги не пінити на публічний IPFS; ПРИЧИНА вироку, рух коштів докладає MRV.1). Prometheus: `SCC_SLASHED_TOTAL` + `SLASH_ATTEMPTS/SUCCESS_TOTAL` (success-rate SLO). |
| **Зовнішні виклики** | Polygon RPC, `BlockchainConfirmationWorker.perform_in(30.seconds, tx_hash, created_at_iso)` ([ARCH.52] created_at прокинуто для partition-prune), `EwsAlert.create!` (при помилці) |
| **Вихід** | `:slashed` / `:frozen` (positive-A gate · доказ витрачено слешем сусіднього договору [SLASH-1, 2026-09-23] · no-data magnitude [ARCH.46] — no burn; ключ Field-Audit `slash_frozen_{no_evidence,evidence_spent,indeterminate}_{cluster,tree}`) / `nil` (no-op або healthy-data 0-damage). Створює `BlockchainTransaction` intent (audit, `:pending`→`:sent`); **[ARCH.48]** rescue розрізняє: `LockTimeout`→intent `:failed`, контракт `:active`, retry re-slash; помилка `transact` (broadcast невідомий)→`escalate_to_review!` (`:manual_review`, in-flight guard блокує blind re-slash проти double-burn); крах після broadcast (`:sent`)→`:breached`. `:breached` ≡ slash-broadcast. Можливі outcome: `:slashed`/`:frozen`/`:manual_review`/`nil`. |

### `Slashing::CauseEvidence`

| | |
|---|---|
| **Файл** | `app/services/slashing/cause_evidence.rb` |
| **Вхід** | `Cluster` + `NaasContract` (обовʼязковий `contract:`) + опційне дерево-джерело; сигнали — `EwsAlert`-и кластера |
| **Що робить** | Класифікує причину деградації за Кат-A/B/C і відповідає на ОДНЕ питання, від якого залежить необоротність: **`positive_a?` — чи є ПРЯМИЙ доказ категорії A (tamper) для ЦЬОГО договору**. Доказ — незакритий critical-алерт типу з `EwsAlert::CATEGORY_A_EVIDENCE_TYPES`, записаний у термін ЧИННОГО договору (`active`, `start_date … cancelled_at || end_date`) і не старший за `slash_evidence_validity_hours` (дефолт 168, DAO-live). Закриває доказ лише платформа, тож відкритий він жив би скільки завгодно, а межі не дають йому спалити договір, підписаний після інциденту, прострочений-але-`active`, або договір на пізнішому, не повʼязаному тригері [SLASH-1, ⚖️ 2026-09-22]. 🔴 **Одна шкода — один слеш на кластер [SLASH-1, ⚖️ 2026-09-23]:** доказ «витрачено», щойно в реєстрі є не-`:failed` слеш-інтент СУСІДНЬОГО договору кластера, створений після нього (`spent?` → freeze з власною причиною) — похідне, без запису, тож revert сусіда повертає доказ сам; свої інтенти договору не рахуються. ⚠️ Правильне лише в одній транзакції зі створенням інтенту під рядковим локом кластера (`BlockchainBurningService#claim_verdict!`) — інакше два договори проходять ворота раніше, ніж хтось створить інтент. Будь-яка відсутня дата → «доказу немає» (freeze). `contract:` обовʼязковий — пропущений мовчки обирав би гілку без межі. Політика й повне визначення категорій — дім [`05_05 §3.2`](05_05_Slashing_and_Risk_Policy) |
| **Хто читає** | `BlockchainBurningService` — чокпоінт перед `slash()`: `positive_a?` хибне → `:frozen` + Field-Audit, **не** спалення [SLASH-1] |
| **Вихід** | булеві `positive_a?` · `spent?` (доказ є, але після нього вже записано спалення за сусіднім договором — слеш чи форфейтура; freeze не бреше «доказу немає») + символ-причина для аудит-сліду (`nil`, якщо живого доказу A немає) |
| **Спека** | `spec/services/slashing/cause_evidence_spec.rb` |

> ⚠️ **Автописача `vandalism_breach` НЕМАЄ**, тож доти, доки A-сет не наповнено, авто-slash фактично **freeze-only**: wire `status=3` є `vm_error` (софт-збій mruby-VM → `firmware_fault`), а пилки Солдат з HW.30 не чує взагалі (пʼєзо зрізано: panic-кадр лише логується, `chainsaw_detected` без писача). Дім присуду — [`05_05 §3.2`](05_05_Slashing_and_Risk_Policy).

### `ChainAuditService`

| | |
|---|---|
| **Файл** | `app/services/chain_audit_service.rb` |
| **Вхід** | — (no args) |
| **Що робить** | Аудит on-chain: порівнює суму підтверджених SCC у Postgres з `totalSupply` смарт-контракту на Polygon. Кеш 5 хвилин. Timeout 10 сек на RPC. |
| **Вихід** | `ChainAuditService::Result` (Struct): `{ db_total, chain_total, delta, critical: Boolean, checked_at }`. |

### `MintingRollbackService`

| | |
|---|---|
| **Файл** | `app/services/minting_rollback_service.rb` |
| **Вхід** | `telemetry_log_id:`, `created_at_iso:` або `transactions:` (AR relation) |
| **Що робить** | **[DOUBLE-SPEND GUARD]** Rollback при вичерпанні всіх Sidekiq-ретраїв у `MintCarbonCoinWorker`. Логіка вирішення: (1) `tx_hash` відсутній → безпечний rollback (транзакція не покинула бекенд): розблоковує `locked_balance`, маркує `status = :failed`; (2) `tx_hash` існує → перевіряє стан on-chain через RPC: а) receipt підтверджено → `tx.confirm!` (НЕ rollback); б) receipt null (pending) → `escalate_to_review!` (кошти залишаються заблокованими); в) RPC timeout → `escalate_to_review!`. Multichain: EVM-мережі використовують `eth_getTransactionReceipt`; Solana — `getTransaction` через прямий HTTP-запит. **[BUGFIX 2026-05-18 envelope-aware]** `fetch_evm_transaction_receipt` делегує до спільного **[ARCH.50]** `Web3::EvmReceiptClassifier.classify(envelope)` (One-Home tri-state classifier — той самий дім, що й `CeloConfirmationWorker`; витягнутий із колишнього приватного `classify_evm_receipt` заради DRY), який приймає або wrapped JSON-RPC відповідь (`{"id":…, "result": {"status":"0x1"}}`, реальний eth gem 0.5.x) або flat shape (`{"status":"0x1"}`, легасі-фікстура). Раніше код читав `receipt["status"]` напряму на envelope-формі, де статус живе під `result.status`, тому ВСЯ продакшн-телеметрія класифікувалась як `:reverted` → safe rollback розблоковував кошти навіть для confirmed on-chain mint'ів (точно та double-spend дірка, яку сервіс мав закривати). Тепер: `nil`/`{}` envelope → `:pending`; `result` null/empty → `:pending`; `status` ∈ {"0x1", "0x01", 1} → `:confirmed`; `status == nil` → `:pending`; інше → `:reverted`. **[E.49]** Per-chain cascade БЕЗ жодного зашитого фолбека: Polygon — `fallback_env_keys: ["POLYGON_RPC_URL_FALLBACK_1", "POLYGON_RPC_URL_FALLBACK_2"]` (keyless PublicNode/dRPC з 2026-09-02, [ARCH.114]); Celo — `Celo::CommunityRewardService::RPC_FALLBACK_ENV_KEYS`. Порожня primary-змінна = `KeyError` на money-шляху обабіч: Celo — ⚖️ 2026-08-31 (`DEFAULT_RPC_URL` знято, не перецілено); Polygon — ⚖️ 2026-09-03 (`polygon-rpc.com` знято: він був НЕДОСЯЖНИЙ за побудовою, бо з 09-02 гард вимагає presence `ALCHEMY_POLYGON_RPC_URL` на кожному класі процесу, що її читає, — тож і дзеркальне testnet-правило гарда стерегло подію, яка не могла статись; обидва пішли разом, ARCH.118). |
| **Нотатка rollback'у** | 💰 **`notes` називає РОЗБЛОКОВАНЕ, ніколи ЗАБОРГОВАНЕ, і при розбіжності друкує недобір** (2026-09-22). Гілок три, і збігаються вони лише в першій: холду вистачає → звільняється борг; холду менше → звільняється **весь наявний**; холду немає → **нічого**. Доти всі три друкували борг, тобто рядок money-path audit-trail стверджував величину, якої система не рухала ([`00_01 §1.1`](00_01_Vision_Mission_and_Roadmap) — «а звідки ти це знаєш?»). ⚠️ Бали цілі за конструкцією, а `locked_balance` приходить `BigDecimal` — `.to_i` стоїть у ЗВІТІ, не у звільненні, тож нотатка ніколи не завищує. Носій — `spec/services/minting_rollback_service_spec.rb` (дві гілки, що розходяться, пінуються окремо: сусідній приклад про частковий холд судив лише баланс, і саме тому фабрикація числа проходила зеленою). |
| **Вихід** | `nil`. Side effects: `wallet.release_locked_funds!` + `tx.update!(status: :failed)` (при safe rollback); або `tx.escalate_to_review!(reason)` (при manual_review). **[ARCH.67]** Трансляції балансу сервіс НЕ робить сам — її несе `after_update_commit :broadcast_status_change` на `BlockchainTransaction`, який файрить і на сирий `update!` вище (`status_failed?` → `wallet.broadcast_balance_update`). Власний виклик тут дублював би її, а успадкований Turbo-дефолт `broadcast_update` ще й кидав `MissingTemplate`, обриваючи `txs.each` → див. [`04_04 §8.1`](04_04_Phlex_UI_and_Tailwind). |

### `PuroEarth::PassportService`

| | |
|---|---|
| **Файл** | `app/services/puro_earth/passport_service.rb` |
| **Вхід** | `payload` (Hash: `tree_did`, `biomass_yield_kg`, `extraction_date`, `gps_coordinates`, `lifetime_telemetry_hash`) |
| **Що робить** | **[MAINNET READY]** Anchors a cryptographic proof of a Biomass Passport onto Polygon for Puro.earth D-MRV (Digital Measurement, Reporting and Verification) / CORC generation. 1) Витягує поля payload у фіксованому алфавітному порядку через `extract_canonical_fields` — рекурсивний обхід хешу з явним ABI-типізуванням (`"string"`, `"uint256"`). Float/BigDecimal масштабуються на `ABI_DECIMAL_SCALE = 10^18` і перетворюються в `uint256` для збереження точності. 2) Кодує поля через `Eth::Abi.encode(types, values)` — бінарне кодування, визначене специфікацією EVM, крос-платформне та мово-незалежне (усуває артефакти Ruby JSON: float-форматування, unicode-екранування, порядок ключів). 3) Обчислює SHA-256 від ABI-кодованого бінарного blob. 4) Викликає `anchorPassport(treeDid, bytes32(payloadHash))` на D-MRV Registry смарт-контракті Polygon через `Web3::RpcConnectionPool` + `Eth::Contract`. Підпис через dedicated `ORACLE_PURO_PRIVATE_KEY` (activation-gated; легасі спільний ключ retired — INF.22). **[ARCH.49]** `transact` обгорнуто у `Kredis.lock("lock:web3:oracle:#{addr}")` (per-address nonce-serialization — після dedicated-спліту lock серіалізує лише Puro-конкуренцію; `LockTimeout` re-raise крізь `anchor!` перед `StandardError` → чистий Sidekiq-retry, не `AnchoringError`). Метод `deep_sort_keys` збережено для зворотної сумісності. |
| **Зовнішні виклики** | Polygon RPC (`ALCHEMY_POLYGON_RPC_URL`), `PURO_EARTH_REGISTRY_CONTRACT_ADDRESS` (D-MRV Registry), `ORACLE_PURO_PRIVATE_KEY` |
| **Вихід** | `tx_hash` (String, `"0x..."`). Raises `PuroEarth::PassportService::AnchoringError` on RPC failure, insufficient gas, or contract revert. |

### `PuroEarth::RegistryApiService`

| | |
|---|---|
| **Файл** | `app/services/puro_earth/registry_api_service.rb` |
| **Вхід** | `payload` (Hash: той самий D-MRV passport payload), `tx_hash:` (String: on-chain anchoring TX hash) |
| **Що робить** | **[MAINNET READY]** Submits Biomass Passport data to the Puro.earth REST API for CORC (CO₂ Removal Certificate) issuance. Constructs D-MRV submission body including passport data, on-chain proof (`tx_hash`, `network: "polygon"`, `contract` address), and source metadata (`source: "silkennet"`, `methodology: "biochar-corc"`). Uses `Web3::HttpClient` (HTTPX) for HTTP POST to `/v1/dmrv/submissions`. Bearer token auth from Rails credentials (`credentials.puro_earth.api_key`) or ENV fallback (`PURO_EARTH_API_KEY`). Parses response for `corc_ref` or `submission_id`. |
| **Зовнішні виклики** | Puro.earth REST API (`PURO_EARTH_API_URL`, default: `https://registry.api.puro.earth/registry/api` — перецілено ARCH.118 2026-09-02, `api.puro.earth` не має A-запису), `PURO_EARTH_API_KEY` або `Rails.credentials.puro_earth.api_key` |
| **Вихід** | `corc_ref` (String, e.g., `"CORC-2026-XXXXXXXX"`). Raises `PuroEarth::RegistryApiService::SubmissionError` on API failure, auth error, or missing CORC reference. |

### `Etherisc::ClaimService`

| | |
|---|---|
| **Файл** | `app/services/etherisc/claim_service.rb` |
| **Вхід** | `insurance` (ParametricInsurance AR instance) |
| **Що робить** | Oracle-mode виплата через Etherisc DIP на Polygon. Викликає `triggerClaim(policyId)`. Виплата в USDC з децентралізованого пулу (усуває інфляційний тиск на SCC). **[ARCH.45]** `triggerClaim` НЕ idempotent на нашому боці → `InsurancePayoutWorker` ескалює orphaned `:pending` recovery-tx у `manual_review` (не сліпий re-claim) проти double-pay; точніша on-chain DIP claim-status звірка — майбутнє (`getClaim` ABI). **[ARCH.49]** `transact` обгорнуто у спільний `Kredis.lock("lock:web3:oracle:#{addr}")` (nonce-serialization base-EOA; `LockTimeout` пробрасується для Sidekiq-retry — нема StandardError-перехопу). |
| **Зовнішні виклики** | Polygon RPC, `ETHERISC_DIP_CONTRACT_ADDRESS` |
| **Вихід** | `tx_hash` (String). |

---

## 🛡️ 5. Домен: Верифікація та Ідентичність (Verification & Identity)

### `Gdpr::DataExportService` [SEC.18 — DSAR Art.15/20]

| | |
|---|---|
| **Файл** | `app/services/gdpr/data_export_service.rb` |
| **Вхід** | `user` (User AR instance — субʼєкт запиту) |
| **Що робить** | Збирає структурований машиночитний зліпок User-owned персональних даних за PII-реєстром ([`04_01 §11`](04_01_Data_Models_and_Entities)): рядок users · sessions (слід входу) · audit_logs де субʼєкт є актором (ip/ua — розшифровані його ключем через `AuditLog#readable_*`; після стирання — `null`) · maintenance_records авторства з МЕТАДАНИМИ фото (байти блобів не вбудовуються — оригінали доступні штатним авторизованим шляхом). Креденшели (password_digest · otp_secret · recovery_codes) свідомо поза віддачею — DSAR віддає дані ПРО особу, не секрети автентифікації. Schema-parity приклад у власній спеці червонить нову PII-колонку users, доки вона не дістане рішення про експорт |
| **Виклик** | `GET /account_security/data_export` (JSON-attachment), **двері — секція «Ваші дані» на сторінці безпеки акаунту** (`AccountSecurity::Show#render_data_export_section`). ⚠️ Маршрут жив із 2026-08-20 при НУЛІ посилань у `app/views/` — тобто субʼєкт міг дістатись лише прямим URL; двері задротовано 2026-08-21, бо «сервіс відвантажено» ⊥ «людина може ним скористатись» є різними твердженнями саме на комплаєнс-поверхні (Art.12 self-service не вимагає, але від нього залежить, скільки місячного строку зʼїдає ручна робота). 🔴 Контрол — `a`, а НЕ `button_to`: екшен ідемпотентний GET, і форма оголосила б мутацію, якої немає; пін стереже саме цю вісь, бо правило UI.7 дає природний мотив «полагодити» посилання у форму. Процедура й годинник → [`gdpr_runbook.md`](protocols/legal/gdpr_runbook.md) |
| **Вихід** | `Hash` (format_version + секції); контролер віддає `send_data` файлом |

### `Gdpr::AnonymizeUserService` [SEC.18 — erasure Art.17, безсуперечна половина]

| | |
|---|---|
| **Файл** | `app/services/gdpr/anonymize_user_service.rb` |
| **Вхід** | `user` (субʼєкт) · `actor:` (ініціатор; дефолт — сам субʼєкт) |
| **Що робить** | Атомарно: синхронний `AuditLog.create!` ПЕРЕД мутаціями (слід незворотного акту без жодного PII в metadata) → `sessions.destroy_all` → tombstone users-рядка (email → `erased-{id}@anonymized.invalid`, решта PII → nil, digest/OTP зняті). Після цього вхід неможливий за побудовою — анонімізація Є ефективним offboarding-ом без окремого механізму деактивації. ✅ **audit_logs [SEC.18 форма B — crypto-shredding, ⚖️ founder 2026-11-04]:** ip/user_agent стираються знищенням `users.audit_pii_key` у тій самій транзакції (`shred_audit_pii_key!` — безумовний `update_columns`, бо ключ народжує інший інстанс і `update!` його dirty-трекінгом мовчки пропустив би); рядки не переписуються, і спека пінить обидві половини — ланцюг цілий, ip/ua → `nil`. 🔒 Стеля оголошена в докблоці й у [`04_01 §11`](04_01_Data_Models_and_Entities): maintenance_records (Evidence Protocol) свідомо НЕ чіпаються |
| **Виклик** | ✅ **Self-service з 2026-08-21** (⚖️ founder): `DELETE /account_security/erase` → `AccountSecurityController#erase_account`, запобіжник — **step-up на пароль** (той самий зразок, що `toggle_mfa` disable). Плюс оператор через консоль. 🔴 **Гард fail-CLOSED, і розходження з `toggle_mfa` НАВМИСНЕ:** там відсутність пароля step-up МИНАЄ (дія оборотна, вимагати доказу нічим), тут — **відмова**, бо акт незворотний. Дискримінатор — ОБОРОТНІСТЬ дії, ніколи «однаковий вигляд коду»: обидві форми різняться одним символом, тож наступний прохід спокушається «уніфікувати» їх як дубль. ⚠️ Акаунта без `password_digest` у дереві не буває за побудовою (валідація безумовна, а `AnonymizeUserService` тим самим записом ставить tombstone-пошту), тож обидві гілки без пароля — недосяжні запобіжники, а не покриття наявного стану. Людський DSAR-шлях лишається загальним, не «для таких акаунтів» — [`gdpr_runbook.md`](protocols/legal/gdpr_runbook.md) §2 (строк Art.12(3), ідентифікація, реєстр запитів) |
| **Вихід** | `user` (анонімізований) |

### `Web3::TransactionErrorClassifier` [SEC.18 — DPIA захід M6, друга стеля]

| | |
|---|---|
| **Файл** | `app/services/web3/transaction_error_classifier.rb` |
| **Вхід** | `message` — сирий `BlockchainTransaction#error_message` (або `nil`) |
| **Що робить** | Мапить вільний текст у **скінченну множину кодів** і НІКОЛИ не повертає фрагмент входу. Порожньо → `:none`; впізнане → код із `RULES`; **усе інше → `:unknown`**. Єдиний споживач — `BlockchainTransaction#record_money_audit_trail`, який кладе КОД у `AuditLog.metadata[:error]`, тобто в рядок, що їде в **незворотний публічний IPFS-пін** (`Filecoin::ArchiveService`). Потреба не гіпотетична: `error_message` заповнюється `e.message` довільного винятку — чужим RPC-тілом, URL із креденшелом, текстом Kredis. **Порядок правил несучий:** `broadcast_ambiguous` стоїть ПЕРШИМ, бо це double-spend-лімбо (кошти заблоковані, стан на ланцюгу невідомий), і сплутати його з простим `evm_revert` означало б занизити тяжкість найдорожчого стану money-path. |
| **Вихід** | `Symbol` — рівно один із `RULES` ∪ `{:none, :unknown}` |
| **⚖️ Чому класифікація, а не truncate/redaction** | Присуд 2026-08-27 (делеговано founder'ом). Дискримінатор — **напрямок дефолту на незворотній поверхні**: `truncate` ріже довжину, не природу (і він там уже стояв); redaction за патернами **fail-OPEN за побудовою** — що не збіглося з патерном, те їде; класифікація єдина **fail-CLOSED**. Прецеденти тієї ж форми: `Web3::EvmReceiptClassifier` (невідомий status → `:reverted`) і `InsurancePayoutWorker` (`message_key` від машинного символу замість готового англійського речення чужого сервісу). 🔴 Звужено на **ПИСАЧІ**, не на межі піна: пін мусить бути ВІРНОЮ копією аудит-рядка, інакше він перестає бути доказом. Повний текст лишається в `blockchain_transactions.error_message` під retention/erasure — діагностику переадресовано, не втрачено. ⚠️ Стеля: код каже «якого РОДУ відмова», ніколи «що саме сталось». Дім переліку ключів піна — [`04_01 §11`](04_01_Data_Models_and_Entities) |

### `Iotex::W3bstreamVerificationService`

| | |
|---|---|
| **Файл** | `app/services/iotex/w3bstream_verification_service.rb` |
| **Вхід** | `telemetry_log` (TelemetryLog AR instance) |
| **Що робить** | Відправляє телеметрію до IoTeX W3bstream для генерації ZK-proof. Payload: `device_id`, `peaq_did`, `hardware_signature`, `chaotic_data` (z_value, temp, acoustic, voltage, bio_status). **[BLOCKER-06]** `hardware_signature` = Ed25519-підпис payload'у; seed = `HardwareKeyService.derive_iotex_seed(tree.did)` (HKDF з master — **не** `binary_key`: post-ARCH.42 Tree AES=16B недосить для Ed25519) над `message = "#{tree.did}:#{log.id_value}:#{log.created_at.to_i}"`. **Чесно:** seed деривує backend (master-holder) → підпис доводить **цілісність pipeline + DID-binding**, а НЕ криптопоходження «саме цей STM32» (custodial). Device-bound origin = true-DePIN ladder ([`05_02` — Trust-origin ladder](05_02_Proof_of_Growth_Pipeline)). **[S6.13] Fallback-режим:** при відсутності `HardwareKey` (legacy/dev, TRL ≤ 5) сервіс інкрементує `silkennet_w3bstream_signature_fallback_total{reason}` counter. У production OR `WEB3_STRICT_MODE=true` fallback **fail-closed** — raise `VerificationError` без виклику W3bstream (SHA256-хеш доступний будь-кому хто знає `tree.did`, тому не еквівалентний Ed25519). У dev/test без strict-mode — warn-log + SHA256 fallback (для лабораторних benches без provisioned ключів). Шлях відновлення продакшн-deploy після alert: `POST /provisioning/register` для дерева, що тригернуло fallback. **[BLOCKER-07]** Валідація формату `zk_proof_ref` через regex: `/\A[0-9a-zA-Z\-_]{8,128}\z/` — захист від injection довільних рядків. |
| **Зовнішні виклики** | `Web3::HttpClient.post` → `iotex_w3bstream_url/verify` |
| **Вихід** | `zk_proof_ref` (String — `proof_id` або `receipt_id`). Raises `VerificationError` при помилці. |

### `Peaq::DidRegistryService`

| | |
|---|---|
| **Файл** | `app/services/peaq/did_registry_service.rb` |
| **Вхід** | `tree` (Tree AR instance) |
| **Що робить** | Генерує peaq DID: `did:peaq:0x{SHA256[tree.did:tree.id:created_at][0:40]}`. **[BLOCKER-08]** `peaq_signing_key` обов'язковий (W3C DID Core compliance). Підписує DID-документ Ed25519 та додає `proof: { type: "Ed25519Signature2020", verification_method, signature, public_key }` до payload. Raises `RegistrationError` при відсутності `peaq_signing_key`. |
| **Зовнішні виклики** | `Ed25519Crypto::SigningService.sign`, `Web3::HttpClient.post` → `peaq_node_url/did/register` |
| **Вихід** | `did_string` (String, напр. `did:peaq:0x8a9b...`). Raises `RegistrationError`. |

#### S6.14 — Key Rotation Policy for `peaq_signing_key`

`peaq_signing_key` — Ed25519 seed (32 bytes hex) що зберігається в Rails encrypted credentials. Використовується виключно в `Peaq::DidRegistryService` для підпису W3C DID-документів при реєстрації дерев на peaq network. Компрометація цього ключа дозволяє зловмиснику реєструвати фейкові DIDs від імені платформи.

**1. Overlap Window (Dual-Key Grace Period)**

При ротації ключа необхідно забезпечити безперервність реєстрації:

1. Згенерувати новий Ed25519 keypair: `ruby -e "require 'securerandom'; puts SecureRandom.hex(32)"`
2. В credentials зберігати ОБА ключі:
   - `peaq_signing_key` — новий ключ (використовується для всіх нових реєстрацій)
   - `peaq_signing_key_previous` — старий ключ (**rollback-safety**; код його НЕ читає — це ручний відкат, якщо новий ключ дав збій)
3. Нові реєстрації одразу підписуються новим `peaq_signing_key`; старі DID лишаються валідними самі по собі (Migration Strategy нижче). **72-годинне вікно** — час на безпечний відкат, а не «прийом обох ключів»: бекенд лише **підписує**, верифікацію peaq-підписів робить мережа peaq, не наш код
4. Після закінчення overlap window: видалити `peaq_signing_key_previous` з credentials

**2. Migration Strategy**

- Усі нові DID реєстрації під час overlap використовують **новий** ключ
- Існуючі DIDs зберігають оригінальні підписи (immutable on peaq chain)
- Повторна реєстрація **НЕ** потрібна — DID-документи є append-only на peaq
- Старі DID лишаються валідними бо кожне дерево має **власний імутабельний DID-документ** на peaq (його `#key-1` тримає pubkey саме тієї реєстрації) — **НЕ** через #key-N версіонування. ⚠️ **Код-стан:** `Peaq::DidRegistryService` емітить `verification_method = <tree_did>#key-1` (хардкод; для НОВИХ реєстрацій коректно — кожне дерево незалежне). Єдиний випадок, де знадобився б свіжий key-id (`#key-2`) — **повторна** реєстрація вже-існуючого DID новим ключем (recovery-крок [`06_04 §5.4`](06_04_Secrets_Checklist)), який наразі не автоматизований у коді

**3. Scheduled Rotation**

| Тригер | Інтервал |
|--------|----------|
| Планова ротація | Кожні **90 днів** |
| Зміна персоналу | Негайно (при звільненні/зміні ролі інженера з доступом до credentials) |
| Підозра на компрометацію | Негайно (див. Emergency Revocation Runbook у [`06_04 §5.4`](06_04_Secrets_Checklist)) |

**4. Credentials Layout (після ротації)**

```yaml
# config/credentials.yml.enc (decrypted view)
peaq_signing_key: "new_key_hex_64_chars"
peaq_signing_key_previous: "old_key_hex_64_chars"  # видалити через 72 години
peaq_node_url: "https://peaq-node.example.com"
```

> **Зв'язок:** Emergency Revocation Runbook → [`06_04 §5.4`](06_04_Secrets_Checklist)

### `Mrv::TelemetryLeaf` [ARCH.12/E.60]

| | |
|---|---|
| **Файл** | `app/services/mrv/telemetry_leaf.rb` |
| **Вхід** | `log` (TelemetryLog AR instance) |
| **Що робить** | Код-дім canonical leaf-формули Merkle-дерев (leaf-контент канонізовано у [`05_02 §E.60`](05_02_Proof_of_Growth_Pipeline)): будує **пінений** payload `{telemetry_log_id, device_uid = tree.did (attr_readonly — лист не «переїжджає»), z_value = BigDecimal#to_s("F") (plain fixed-point, НЕ scientific; NULL → JSON null — рядок ніколи не виключається з дерева), bio_status = сирий enum-integer (rename-proof), created_at = utc.iso8601(6)}` → `CidGenerator.cidv1`. Версія — на РЯДКУ (`telemetry_logs.leaf_version`; [FW.66 (Б) · S8]): v1 — payload вище, v2 (CCM) — `{leaf_version: 2, telemetry_log_id, device_uid, raw_record (нижній hex кадру ефіру), qatt_envelope_sha256 (нижній hex | null — батч не атестовано), ema_delta_t_s (ціле | null — паніка), growth_points (ціле), created_at}` (вміст понад кадр — ⚖️ S8b, 2026-10-11; формулу балів v2 заморожено в `LeafPayloadShape::V2_POINTS`, тож калібрування E.63 = лист v3); невідома версія — `ArgumentError` (неможливий стан під CHECK бази). Тож свіп-воркер, тижневий L1, lineage й архів успадковують диспетчер, нічого не знаючи про версії. Споживачі: тижневий Eth-L1 `state_root` (ARCH.12 Фаза 1а), mint-lineage вікна (MRV.1), Polygon `archive_root` (E.60 Фаза 1б — `Mrv::TelemetryArchiveBatchService`). Golden-vector spec пінить CID. |
| **Зовнішні виклики** | — (pure; лише `CidGenerator` — `lib/cid_generator.rb`, чистий Ruby, який вантажать і офлайн-верифікатори) |
| **Вихід** | `payload_for(log)` → Hash · `cid_for(log)` → CIDv1 String (`bafkrei…`) |

### `Mrv::LineageWindow` [MRV.1]

| | |
|---|---|
| **Файл** | `app/services/mrv/lineage_window.rb` |
| **Вхід** | `tx` (BlockchainTransaction з lineage-вікном) |
| **Що робить** | One-Home запиту «логи вікна tx»: tuple-діапазон `(from_at, from_id) < (created_at, id) <= (to_at, to_id)` по логах дерева гаманця — суміжні вікна не перетинаються і не лишають дір; порожнє вікно (from == to або to NULL) = нуль рядків. Юзають fail-open обчислення кореня при мінті (`Wallet#attach_lineage_root`) і архів-батч Ф1б (`Mrv::TelemetryArchiveBatchService`) — обидва мінтові, тож сервіс іде із зрізом W1 ([`00_07`](00_07_Action_Plan_Tracker) DOC-T.131); lineage-бандл його не кличе — він стоїть на вікнах якоря. `root_for(tx)` = `MerkleTree.root` над leaf-CID'ами вікна (nil для порожнього). GRACE-лаг меж = `Mrv::WINDOW_GRACE` (One-Home константи, спільна з тижневим якорем). |
| **Зовнішні виклики** | — (pure AR-запит + `MerkleTree`/`Mrv::TelemetryLeaf`) |
| **Вихід** | `logs_for(tx)` → AR-relation (ordered) · `seal_for(tx)` → `[root, найвища версія листа]` з ОДНОГО набору рядків (`Wallet#attach_lineage_root` пише обидва на tx; порожнє вікно — `[nil, nil]`; [FW.66 (Б) · S8]) · `root_for(tx)` → 64-hex String \| nil |

### `Mrv::LineageReportService` [ARCH.12 — перший inclusion-proof-споживач]

| | |
|---|---|
| **Файл** | `app/services/mrv/lineage_report_service.rb` |
| **Вхід** | `organization:, from:, to:` |
| **Що робить** | Lineage-бандл `silken.mrv.windows.v1` — свідчення дерев організації за період, **без сум токенів**: хребет — тижневі якорі, не мінти ([`00_07`](00_07_Action_Plan_Tracker) DOC-T.131, ⚖️ «П4 — розшивання» (А), [`01_03 §4`](01_03_EBFC_Enzymatic_Bio_Fuel_Cell)). Для кожного confirmed v1-якоря, чиє вікно `(window_from, window_to]` перетинає період — усіх, і легально перекритих теж (overlap-правило [`05_04 §Merkle`](05_04_Ethereum_L1_State_Anchor)), — і кожного кластера організації (`organization.clusters`, поточна приналежність): вікно (якір, кластер) — УСЕ листя кластера в межах вікна якоря тим самим порядком, що й тижневий скан (`(created_at, id)`; закрита межа по `created_at` = partition-pruning), збережений субкорінь і його tier2-шлях до `state_root`. Статусів вікна ДВА: `anchored` (перерахований субкорінь = збереженому) ⊥ `subroot_diverged` (розійшовся, або субкореня в якорі немає). Кластер без субкореня й без листя — не вікно; якір без вікон організації — поза бандлом. `pending_anchor` — межа (`window_to` останнього confirmed-якоря) і лічба листя кластерів організації після неї в межах періоду, без самого листя. Поруч — конверти QATT, на які посилається v2-листя (`qatt_envelopes`, FW.66 (Б) · S8b), і печатка ланцюга AuditLog організації на КОЖНОМУ якорі бандла (`audit_chain_seals`, ARCH.122). Фільтр версії кореня — один приватний дім `#confirmed_anchors` ([`00_06 §2`](00_06_SSOT_Documentation_Standard)). Продюсер: rake `mrv:lineage_bundle[org_id,from,to]`. **Споживач — `scripts/verify_lineage_bundle.rb`** (pure Ruby, офлайн, без Rails/БД/мережі): leaf-CID · субкорінь кожного вікна з УСЬОГО його листя проти збереженого (розбіжність — лічба, не падіння, ⚖️ ARCH.70; мітку статусу виводить сам, розбіжну відкидає) · tier2 → `state_root` · форма листа за версією й повтор сирого кадру · один запис — один лист · якір, а в межах якоря вікно кластера, запис і збережений субкорінь — по одному разу · конверти · печатки; JSON dup-key reject двошарово (нативний `allow_duplicate_key: false` json ≥ 2.20 + StrictHash-fallback для старших); старі схеми `silken.mrv.lineage.v1`/`v2` — відмова (зовнішнього адресата в бандла не було); exit 1 на будь-яку відмову, крім розбіжності субкореня (вона лічиться). **Межа довіри задекларована в самому бандлі:** повнота — лише В МЕЖАХ поданих вікон; які кластери організації й які якорі (тижні) подано — issuer-asserted (звʼязок кластер → організація живе в БД, межі вікна в `leaf0` не входять; посилення, що зробило б їх перевірними, відкинуто тим самим присудом — опція (Б)), і мітка `cluster_id` вікна теж (tier2-листя — голі субкорені: файл доводить, ЯКИЙ субкорінь складає листя, а не чий він); кластер, переданий іншій організації, розбіжності не дає — його минулі вікна лишаються `anchored` і їдуть у бандл нового власника (дрейф атрибуції); дерева без кластера (NULL-група якоря спільна для всіх організацій) — поза бандлом; on-chain звірку кореня робить людина — tx мусить таргетити `anchor_contract`, адресу звіряють із НЕЗАЛЕЖНИМ джерелом, не з файлом. `[transitional]` у память вантажиться все листя поданих вікон організації за період — пік памʼяті вищий, ніж у тижневого скану (той тримає CID одного кластера за раз), тож стеля ARCH.52 для бандла нижча. Сум токенів бандл не несе (лист v2 лишається з балами кадру до зважування). HTTP-ендпоінт deferred (YAGNI — споживача немає; верифікатор офлайновий). |
| **Зовнішні виклики** | — (чисті AR-запити + `MerkleTree`/`Mrv::TelemetryLeaf`) |
| **Вихід** | Hash-bundle (серіалізовний у JSON) |

🔴 **Статуси названо за НАСЛІДКОМ, а не за причиною [ARCH.70 ⚖️ 2026-08-29].** Доти `unprovable_regrouped` віддавався і тоді, коли субкорінь кластера розійшовся з якорем, і тоді, коли листа немає в складі — тобто зовнішній аудитор діставав ПРИЧИНУ («дерево змінило кластер») там, де ми знаємо лише НАСЛІДОК; присуд розчепив їх на `subroot_diverged` ⊥ `unprovable_regrouped`. ⊕ [DOC-T.131] Бандл вікон листа поодинці більше не шукає, тож `unprovable_regrouped` зник разом із цим пошуком: лист, якого немає в складі, тепер просто робить вікно `subroot_diverged`.

⛔ **ПРИЧИНУ розбіжності тракт НЕ ізолює, і це записано в коді.** Листя перегруповується за ПОТОЧНОЮ приналежністю дерев, тож субкорінь вікна розходиться однаково від переїзду дерева, дропу рядків ретеншном чи знищенням дерева (каскад) і від підміни payload'а. **Саме тому ім'я `mismatch` сусіда (`Mrv::TelemetryArchiveBatchService`) сюди НЕ взято**, хоч воно й напрошувалось: там воно означає integrity-провал, а тут причина буває цілком легітимною — позичене слово стверджувало б tamper без доказу. Офлайн-верифікатор рахує цей стан окремо і **не падає** на ньому з тієї ж підстави. ⊕ Переїзд дерева робить `subroot_diverged` кожне вікно, що несло чи тепер несе його листя, у всіх минулих якорях — тож бандл генерують ДО ре-кластеризації ([`05_04 §Merkle`](05_04_Ethereum_L1_State_Anchor)); кластер, переданий іншій організації, розбіжності не дає — це тихий дрейф атрибуції (межа довіри в картці вище).

🔑 **Що потрібне для справжнього розчеплення** (і чого сьогодні немає): джерело, яке переживає переїзд дерева — напр. знімок складу кластера на момент якоря. Доки його немає, дискримінатор сиблінга (лічильник відновлених листів) сюди не портується.

### `Mrv::TelemetryArchiveBatchService` [E.60 Фаза 1б]

| | |
|---|---|
| **Файл** | `app/services/mrv/telemetry_archive_batch_service.rb` |
| **Вхід** | `txs` (одна token-група ПІСЛЯ KYC/SEC.13/circuit-фільтрів), `token_type:`, `tax_rate:` |
| **Що робить** | Групує диспатч у архів-підгрупи для transact-циклу («один batchMint = один root» фізично). Наявне членство (`archive_batch_id`) → реюз stored root; nil-група → union вікон (`Mrv::LineageWindow` 1:1, глобальний порядок `(created_at, id)`) → `MerkleTree.root` → **одна транзакція** {`create_or_find_by(archive_root, token_type)` + set-once bind усіх tx, звірений `member_count == txs.size`} (root-set ≡ bind-set — crash АБО **partial-bind race** (конкурент забрав частину tx) відкочує ВСЕ через Rollback; конкурентні build'и конвергують у той самий рядок) + первинний enqueue pin-воркера. Partial-bind → до двох проходів перечитування членства; друга гонка поспіль → `build_failed`. Windowless-диспатч → `ZERO_ROOT` БЕЗ рядка; збій → `build_failed`-слід (NULL-root, tx_ids, created_at-межі) БЕЗ біндингу + zero32 (fail-open). Advisory-assert: size-1 root ≠ `telemetry_merkle_root` → метрика `dispatch_drift`, мінт не блокує. Викликається ПОЗА oracle-локом (`BlockchainMintingService#process_token_group`). Семантика — One-Home [`05_02 §E.60`](05_02_Proof_of_Growth_Pipeline). |
| **Зовнішні виклики** | — (AR + `MerkleTree`/`Mrv::TelemetryLeaf`/`Mrv::LineageWindow`) |
| **Вихід** | масив `Group(root:, txs:, batch:)` |

### `Chainlink::OracleDispatchService`

| | |
|---|---|
| **Файл** | `app/services/chainlink/oracle_dispatch_service.rb` |
| **Вхід** | `telemetry_log` (TelemetryLog AR instance) |
| **Що робить** | **⚪ Demoted [ARCH.53]:** генерує local correlation-marker `chainlink-req-<hex>` + `oracle_status: "dispatched"` — БЕЗ RPC. Guard clause: `verified_by_iotex? == true`. On-chain `sendRequest` вилучено (DON-нога unwired — нема Functions JS-source / consumer / relayer; повертався tx_hash, а callback-lookup ключить requestId → не збіглись би; кожен запит = LINK-cost без відповіді). Маркер = dedup-ключ Solana [ARCH.51] + idempotency-guard dispatch/callback-шляхів; демоут-інваріант (жодного `Web3::RpcConnectionPool`) закріплено спеком. Вилучена on-chain машинерія (S6.15 `Web3::ChainlinkRouterVersion` ABI-registry + bytecode probe · BLOCKER-04/09 strict-raise + Router-параметри · ARCH.49 nonce-lock цього шляху) воскресає з git при замиканні PATH 1. |
| **Зовнішні виклики** | — (local-only) |
| **Вихід** | `request_id` (String). Оновлює `TelemetryLog.chainlink_request_id`, `oracle_status = "dispatched"`. |

### `Ed25519Crypto::SigningService`

| | |
|---|---|
| **Файл** | `app/services/ed25519_crypto/signing_service.rb` |
| **Вхід** | `seed_hex`, `message` або `public_key_hex`, `signature_hex` |
| **Що робить** | Ed25519 криптографія для non-EVM мереж (Solana, peaq) і перевірка підписів Королеви (M2M, QATT, device-event). Генерація ключів, підпис, верифікація. Валідація hex-рядків на довжину (32/64 bytes). 🔴 **[SEC.43] `verify` строгий (RFC 8032 §5.1.7: S < L):** ref10 гема `ed25519` перевіряє лише три старші біти S і приймає мутований підпис S + L, а анти-повтор усіх трьох викликачів ключований на `SHA256(підпис)` — мутація давала свіжий nonce, тобто повтор повз захист. Строгість у домі — для всіх викликачів одразу, і так само судить OpenSSL офлайн-верифікаторів. |
| **Вихід** | `generate_keypair → { seed_hex:, public_key_hex: }`. `sign → signature_hex (String)`. `verify → Boolean`. Raises `SigningError`. |

---

## 📜 6. Домен: NaaS Контракти (Contract Management)

### `DailyHealthRouter`

| | |
|---|---|
| **Файл** | `app/services/daily_health_router.rb` |
| **Вхід** | `cluster`, `target_date` |
| **Що робить** | **[SLASH-1]** One-Home спільного денного читання `AiInsight.daily_health_summary` за (cluster, активні дерева, дата) — споживають ОБИДВА денні шляхи: A (`ContractHealthCheckService`, slash-поріг 0.83) і B (`ParametricInsurance#evaluate_daily_health!`, insurance-поріг 0.8). `blackout?` (активні дерева Є, інсайтів немає) — спільне force-majeure-рішення «дерево замовкло» → Field Audit, НІКОЛИ авто-burn/payout ([`05_05 §6`](05_05_Slashing_and_Risk_Policy)). Пороги 0.83/0.8 свідомо per-consumer (РІЗНІ концепти — НЕ уніфікуємо, задокументований spread). |
| **Вихід** | `insights` (relation), `total_active_trees`, `blackout?`, `skipped?`, `critical_count(threshold)`. |

### `ContractHealthCheckService`

| | |
|---|---|
| **Файл** | `app/services/contract_health_check_service.rb` |
| **Вхід** | `naas_contract` (NaasContract), `target_date` (Date, default: `AiInsight.reporting_date` [ARCH.100]). ⚠️ Власний дефолт сервісу **недосяжний у проді** й лишається лише як контракт сигнатури: єдиний викликач — `NaasContract#check_cluster_health!`, і той завжди передає дату (свій дефолт — той самий вираз, тож розійтися вони не можуть). Виміряно мутацією 2026-08-13 |
| **Що робить** | Спільне денне читання — через `DailyHealthRouter` (DRY з insurance-шляхом B). Перевіряє здоров'я кластера: > 20% активних дерев зі `stress_index ≥ AiInsight.slash_stress_threshold` (DAO-live, GOV.1 — константа лише default-fallback) → `:degraded` → чокпоінт слешингу (cause-gate вирішує slash/freeze). Cluster-wide порожні AiInsight (`router.blackout?`) → `flag_data_blackout!` (**`EwsAlert(:field_audit)`** + Field Audit, force-majeure — no burn; gap-D). 🔴 **[⚖️ 2026-07-30] Малий кластер → `:insufficient_sample`, ніколи авто-burn:** при `N < 1/slash_fraction` (для дефолтних 0.2 це N ∈ {1..4}) добуток `N × f` менший за одиницю, тобто БУДЬ-ЯКЕ одне критичне дерево перетинає поріг — відсоток перестає бути статистичним твердженням. Тою ж дорогою, що blackout: `EwsAlert(:field_audit)`, гроші зупинено, присуд людський. Межа **деривується з порога**, не хардкодиться. ⚠️ Стосується ЛИШЕ статистичного шляху — `Tree#trigger_slashing_protocol` (deceased/removed) розміру не питає й не повинен: смерть це прямий факт, а не висновок із вибірки. ⊕ **І межа має ДРУГИЙ бік** ([SLASH-1] 2026-08-25): застереження виносить із-під правила `Tree#trigger_slashing_protocol`, але сусідній споживач ТОГО САМОГО роутера — `ParametricInsurance#evaluate_daily_health!` — вироджується ідентично й `insufficient_sample`-гілки НЕ має. Це присуд, не пропуск: там межу тримає dual-trigger (кандидат грошей не рухає), а не статистика. Дім обох боків — [`05_05 §7`](05_05_Slashing_and_Risk_Policy). Канон — [`05_05 §7`](05_05_Slashing_and_Risk_Policy). **[ARCH.46]** поріг = той самий, що сайзить damage у `BlockchainBurningService`; прокидає `target_date` у burn. |
| **Зовнішні виклики** | `BurnCarbonTokensWorker.perform_async(org, contract, nil, false, target_date)` (на `:degraded` — з `target_date` [ARCH.46]) |
| **Вихід** | Verdict-символ `:healthy`/`:degraded`/`:blackout`/`:skipped`. **НЕ** breach-ить тут (SLASH-1: breach асинхронний, лише на реальному positive-A слешингу в `BlockchainBurningService`). |

### `ContractTerminationService`

| | |
|---|---|
| **Файл** | `app/services/contract_termination_service.rb` |
| **Вхід** | `naas_contract` (NaasContract) |
| **Що робить** | Дострокове розірвання контракту за **Опцією 1 MSA** ([`msa_skeleton §B.6.3`](protocols/legal/msa_skeleton.md)): валідація `status_active?` та `min_days_before_exit`, cancel, опційна погоджена форфейтура. Розрахунку refund/fee НЕМАЄ — методи зняті [BIZ.22, ⚖️ 2026-08-30], redemption-механіка суперечила підписуваному документу (F5/F6). |
| **Зовнішні виклики** | `BurnCarbonTokensWorker.perform_async` (якщо `burn_accrued_points == true`) |
| **Вихід** | `{ burned: Boolean }`. |

---

## 🚨 7. Домен: Надзвичайне Реагування (Emergency Response)

### `EmergencyResponseService`

| | |
|---|---|
| **Файл** | `app/services/emergency_response_service.rb` |
| **Вхід** | `ews_alert` (EwsAlert AR instance) |
| **Що робить** | Виконує протокол фізичної відповіді за типом загрози — таблиця `PROTOCOLS` (дім значень; кожен крок несе `device_type` · `payload` · `duration` · **`relevance`**): `severe_drought` → water_valve 2 год (сплячий крок: авто-писача посухи немає з FW.66 (Б)), `fire_detected` → **fire_siren 1 год, ПОТІМ** water_valve 4 год. **[ARCH.75]** Порядок кроків = порядок видачі: обидві пожежні команди `high`, тож `by_priority` розводить їх за `created_at`, а Королева дренажує лише `QUEEN_POLL_MAX_PER_FLUSH`=3 накази за флаш — сирена мусить іти першою, інакше вона п'ята за чанками поливу (інверсія інваріанта моделі «сирена має витіснити полив»). **`relevance`** = вікно РЕЛЕВАНТНОСТІ (доки відповідь ще має сенс — фізика події), і воно ж стає `expires_at`; доставність — окреме питання, див. ⚠️ нижче. ⚖️ **Числа РАТИФІКОВАНО founder-ом 2026-08-20:** сирена 15 хв · пожежний полив 2 год · посушливий полив 6 год — перегляд при бенчі/залізі є зміною підписаного значення. Набір актуаторів береться одним відбором (+ `preload(:gateway)` окремим запитом, бо `deliverable?` читає шлюз кожного актуатора) і розкладається за типом у пам'яті; живість шлюза питається ОДНИМ домом — предикатом `Gateway#online?`, рукописного вікна тут більше немає. 🔴 **Фільтр придатності (`робочий стан пристрою` ∧ `живий шлюз`) стоїть у ПАМ'ЯТІ, а не у `WHERE`, і це несуче:** порожній результат мусить розрізняти «заліза цього роду в кластері немає» ⊥ «залізо є, але недосяжне» — різні дії людини, — а SQL-фільтр зливає їх в один порожній набір. ⚖️ **founder 2026-09-27 ([`00_07`](00_07_Action_Plan_Tracker) ARCH.75): шлюз у `maintenance` для аварійного наказу непридатний** — відмова ПОАКТУАТОРНА з власним ключем `emergency_response_gateway_maintenance`, як і стеля пристрою (перша редакція застосування того ж дня фільтрувала на рівні кроку й мовчала, щойно крок обслуговував інший шлюз — адверсарне рев'ю). **Підстава:** свіп тиші (`GatewayStalenessSweepWorker`) свідомо не судить шлюз на обслуговуванні, тож наказ за ним, якщо шлюз змовкне після запису, помирав без жодного сліду — ні `queen_offline`, ні ключа протухання; людина, що веде обслуговування, мусить бачити аварію явно, а не мовчанням. **Ціна:** ще один ключ відмови і втрачена best-effort доставка через справний шлюз на обслуговуванні; після обслуговування аварійна відповідь сама не повторюється (ERS має єдиного викликача — диспетчер тривоги). **Найслабша ланка:** як часто шлюз у `maintenance` лишається робочим — не виміряно (флоту немає); і сьогодні стан `maintenance` не вмикає жоден код `app/`·`lib/` (`enter_maintenance` викликачів не має), тож присуд поки латентний. ⚠️ Дзеркальне правило живе окремо й протилежне: операторський наказ (`Actuator#ready_for_deployment?`) шлюз у `maintenance` ПРИЙМАЄ, а `updating` — відкидає ([`00_07`](00_07_Action_Plan_Tracker) ARCH.75 ⚖️). ⊕ **Вирівняно 2026-10-24 (⚖️ founder):** межа тепер одна — `Gateway::COMMAND_REFUSING_STATES`; операторський `execute` відмовляє `maintenance`/`faulty` 409 до запису, `updating` приймає; override (людський і STOP safety-свіпа) межу минає свідомо — він гасить чергу (ARCH.58) ([`04_03`](04_03_REST_API_v1_Reference) `execute`). **Порядок усередині кроку — round-robin по актуаторах:** спершу перший чанк кожного, потім другий. Рядки кроку ділять один `created_at`, тож черга шлюзу розводить їх за `id` (tie-break `by_priority`), тобто за порядком вставки (`nextval` у `INSERT … VALUES` іде в порядку рядків — поведінка реалізації Postgres, не задокументована гарантія); actuator-major вставка віддавала перший флаш (≤ `QUEEN_POLL_MAX_PER_FLUSH` наказів) чанкам одного клапана, що накладаються (пожежний займав 3 з 4 слотів; у посушливому, де чанків 2, чекав уже третій клапан), а сусід на тому ж шлюзі чекав наступного флашу — до години (адверсарне рев'ю 2026-09-27). ⚠️ **Ціна round-robin, названа другим рев'ю:** останній чанк кожного клапана покидає чергу пізніше — in-flight 409 на операторські накази (STOP/EMERGENCY його минають) тримається до його видачі чи TTL, а наказ із третього poll'а флашу отримує echo лише наступним флашем; свіп безпеки через це міряє вікно від echo, не від видачі (картка `ActuatorSafetySweepWorker` §11). ⚖️ **Сортування за відстанню шлюзу до дерева знято як інертне** (founder 2026-09-27, [`00_07`](00_07_Action_Plan_Tracker) ARCH.75): черга в Королеви одна на шлюз, тож порядок між шлюзами нічого не важить, а всередині шлюзу ключ однаковий для всіх його актуаторів — спадок push-ери, де порядок enqueue щось значив. Відкинута альтернатива — дати ключу предмет: відстань самого АКТУАТОРА потребувала б координат, яких у `actuators` немає (лише `gateway_id`), тобто нової колонки з власною підставою. Масове `insert_all` для ActuatorCommand. |
| **Зовнішні виклики** | (нема) — ⚠️ **[FW.60]** push-ногу `ActuatorCommandWorker.perform_async` знято (останній live-enqueuer): `insert_all` обходить `dispatch_to_edge!`, але команди (`:issued`) вже видимі poll-тракту через scope `.pending` — Королева забирає їх сама (`Downlink::PendingQueueService`, CMD найпріоритетніший); push-ретраї в CGNAT-діру `fail!`'или б сирену ДО першого poll'а |
| **Вихід** | `nil`. Side effects: масово створює `ActuatorCommand` записи **АБО** не створює (крок нема чим виконати, стеля пристрою, шлюз на обслуговуванні чи несправний) й пише `EwsAlert(:emergency_response_undeliverable, :critical)`; при повільному каденсі — створює і ПІСЛЯ запису попереджає тим самим типом (мітка типу — «під загрозою», бо він несе і відмову, і попередження, і факт). **Осей дедупу три** (ключі — перелік нижче; лічильника тут свідомо немає — він уже раз розійшовся з переліком). Відмова КОНКРЕТНОМУ пристрою (дедуп по парі `message_key`+`actuator_id` — це стан пристрою): `emergency_response_over_ceiling` (наказ понад `Actuator#max_active_duration_s`) · `emergency_response_gateway_maintenance` (шлюз на обслуговуванні, ⚖️ founder 2026-09-27, ARCH.75) · ⊕ `emergency_response_gateway_faulty` (шлюз оголошено несправним, хоч вікно живості ще не сплило, тож `available?` його пропускав; ⚖️ founder 2026-10-24, ARCH.75 — межа обох у `Gateway::COMMAND_REFUSING_STATES`, той самий дім читає операторський `execute`). Слід про ПОДІЮ на пристрої (дедуп ще й по `ews_alert_id`, бо стоячий алерт першої пожежі не сміє глушити другу — адверсарне рев'ю 2026-09-27): `emergency_response_too_slow` (ПОПЕРЕДЖЕННЯ після успішного запису: наказ у черзі, вчасну доставку не гарантовано; ⚖️ founder 2026-09-27, FW.64) · `emergency_response_expired` і `emergency_response_unconfirmed` **[FW.64]** — ключі ФАКТУ, а не прогнозу: наказ записано, але він протермінувався в черзі шлюзу — або не дочекавшись видачі (`expired`), або виданим, проте без echo (`unconfirmed`: доставку не підтверджено, чи виконано — невідомо; залипле echo [`FW.63`](00_07_Action_Plan_Tracker) сюди більше не потрапляє — його виносить force-fail, а слід має власний ключ `emergency_response_unrecorded`, врізка нижче; розведено адверсарним рев'ю 2026-09-27 — доти обидва випадки йшли під «не дочекавшись видачі»; `unconfirmed` помиляється лише в обережний бік: `sent_at` ставиться до відправки відповіді, тож невідправлена видача чи повтор перехопленого poll-запиту (MAC SEC.38 свіжості не дає) теж дає «невідомо», а не «не виконано»); пише їх poll-тракт через `EmergencyResponseService.report_expired`, коли натрапляє на протухлий наказ (лише для наказу з `ews_alert`; несе `relevance_min`). ⚠️ **Не в мить протухання:** свіпера за часом немає (`ActuatorCommand.expired` викликача не має), тож слід приходить із тим poll'ом, що дійшов до наказу, — за годинного таймера до ≈ години після протухання, якщо попереду в черзі немає живих наказів (залипле echo тримає чергу до TTL своєї голови — до 2 год); а шлюз, що перестав флашити, до нього не дійде ніколи — такі накази добиває прибиральник `faulty`-шлюзу (`GatewayStalenessSweepWorker`) під алертом самого шлюзу, без цього ключа; ⚠️ а шлюз, що пішов на обслуговування вже ПІСЛЯ запису й тоді змовк, `faulty` не стає (свіп тиші судить лише робочі стани) — такий наказ помирає без сліду, доки шлюз лишається в `maintenance` (після `exit_maintenance` мовчазний шлюз стає `faulty`, і його накази добиває прибиральник). Нові накази ERS шлюзу в `maintenance` не пише (⚖️ founder 2026-09-27, ARCH.75), але вікно-залишок не вузьке: воно триває все вікно релевантності кроку (6 год для посухи) і має другий порядок — шлюз змовк, а на обслуговування пішов раніше, ніж свіп тиші його позначив (до ≈ 73 хв); так само без цього ключа override-скасування (`cancel_pending_for_actuator!`, `update_all`) гасить протухлі невидані аварійні накази. ⚖️ **founder 2026-09-27 ([`00_07`](00_07_Action_Plan_Tracker) FW.64) — хвіст серії пишеться best-effort, а не відмовляється наперед;** про фактичне протухання свідчить цей ключ. **Підстава:** свідчення про факт, а не прогноз найгіршого випадку, — реальна дія не віддається заради прогнозу. k-й наказ черги шлюзу доїжджає НЕ РАНІШЕ за ⌈k/3⌉-й флаш (`QUEEN_POLL_MAX_PER_FLUSH` = 3 poll-и на флаш; пізніше — за чужих наказів у черзі, збою poll'а чи залиплого echo [`FW.63`](00_07_Action_Plan_Tracker)). Для ОДНОГО клапана на шлюзі 4-й чанк пожежного поливу їде другим флашем і протухає, лише коли перший poll приходить майже через повний інтервал після запису: за клапаном ІНШОЇ Королеви (незалежна фаза) він встигає в ≈ 88–97 % фаз (залежно від тривалості флашу), за тією ж вирішують перегони ERS із poll'ом того флашу, що приніс пожежу. І саме він єдиний продовжує полив: чанки 1–3 видаються в одному флаші й, доки їх не серіалізовано (⛔ (3) нижче), накладаються — відмова наперед лишала б пожежі 1 год поливу замість ~2, а попередження «протермінувався б» для одного клапана за іншою Королевою було б хибним у ≈ 88–97 % фаз (з двома клапанами на шлюзі — стеля (і) нижче — воно для k ≥ 7 правдиве). **Ціна:** у топології «та сама Королева, ERS програв перегони» хвіст протухатиме й далі — вголос, але після факту. **Найслабша ланка:** частот перегонів і розподілу фаз не виміряно — жодної Королеви на кремнії. ⛔ **Відкинута гілка «відмовляти» має власну ціну, тож не відбудовувати її без ліку:** два одночасні виклики ERS читають чергу шлюзу без локу й обидва вважають вільними ті самі слоти. ⚠️ **Стелі присуду:** (і) за таймерного режиму наказ із k ≥ 7 (третій флаш, > 7 200 с) при вікні 2 год протухає ПЕВНО, а не в гіршому разі — це два й більше пожежних клапани на одному шлюзі; Rails режиму шлюзу на мить запису не знає (кеш-флаш 45/50 великого кластера приходить раніше), тож «певно» з боку платформи не доводиться; (іі) підстава стоїть на НАКЛАДАННІ чанків — серіалізація ([`00_07`](00_07_Action_Plan_Tracker) ARCH.75 (б)) зсунула б чанки 3–4 за вікно релевантності, і присуд тоді переглядається разом із нею. Не-дія цілого КРОКУ протоколу (дедуп по парі `message_key`+`device_type` — актуатора, на який можна послатись, може не існувати): `emergency_response_no_actuator` (заліза цього роду в кластері не встановлювали) · `emergency_response_all_unavailable` (встановлене є, але жодне не придатне; несе `installed` + дві НЕЗАЛЕЖНІ причини, `silent_gateway` і `out_of_service`, чия сума має право перевищити `installed` — пристрій у сервісі за мовчазним шлюзом є двома фактами, не половиною одного). Відмова **поактуаторна** й **покрокова**: сусід, що доставку витримує, свої накази отримує, а решта кроків протоколу не зачеплена. ⚠️ `device_type` їде в повідомлення СИРИМ токеном (ідентифікатор класу, як `%{endpoint}`) — людських назв типів пристроїв у дереві не існує, той самий сирий токен друкує `Actuators::Card` (борг [`I18N.1`](00_07_Action_Plan_Tracker), який накриє обидва сайти разом). |

> ⚠️ **Що з гепу диспетчеризації [ARCH.75] закрито, а що ні — happy-path вище описує НАМІР, і донедавна не описував поведінку.** Усі вади народились із зустрічі push-ерівського дизайну з poll-семантикою FW.60. ✅ **Закрито 2026-08-15** (⚖️ founder — форма присуду: «гучна відмова замість тихого невалідного рядка» + «TTL = вікно релевантності, доставність питається окремо»): **(1)** плаский TTL 15 хв проти каденсу поллу — тепер `expires_at` = `relevance` кроку (фізика події), а недосяжний каденс ловиться ЯВНО через `Downlink::PendingQueueService.reachable_within?`. 🔴 **Джерело каденсу — константа-дзеркало прошивки (`WORST_CASE_POLL_INTERVAL_S` ← `FLUSH_INTERVAL_MS`+джиттер), а НЕ `gateways.config_sleep_interval_s`:** ту колонку прошивка не читає взагалі й downlink'а для неї не існує, тож порівняння з нею було б виміром вигаданої величини — шлюзи, провіжінені на 300 і на 3600, флашать ОДНАКОВО. ⚖️ **Наслідок 2026-08-15 («при годинному каденсі `fire_siren` (15 хв) відмовляють наперед») переглянуто founder'ом 2026-09-27 ([`00_07`](00_07_Action_Plan_Tracker) FW.64): сирену пишуть best-effort і водночас одразу попереджають людину** (`emergency_response_too_slow`, один раз на актуатор). **Підстава:** «недоставна ЗАВЖДИ» хибне — доставку не гарантовано, але вона можлива: за іншою Королевою (незалежна фаза, таймерний режим) перший poll приходить до 900 с приблизно в чверті фаз, за тією ж вирішують невиміряні перегони ERS із poll'ом того самого флашу; миттєве попередження лишається, а шанс доїхати сирена не втрачає. **Ціна:** два сліди про одну подію (попередження + можливе протухання, `emergency_response_expired`/`unconfirmed`); попередження живе під тим самим критичним типом `emergency_response_undeliverable`, що й відмова — нового `alert_type` свідомо не заведено, бо для пожежної сирени «може не пролунати вчасно» справді критичне, а мітку типу змінено з «недоставна» на «під загрозою»; попередження пишеться ПІСЛЯ успішного запису й не обіцяє окремого алерта про протухання (той приходить лише тоді, коли poll дійде до наказу; мовчазний шлюз, override-скасування чи обслуговування після запису його не дадуть); контракт `deliverable?` звузився — запис зупиняють лише стеля пристрою й шлюз на обслуговуванні (⊕ 2026-10-24: і несправний, ARCH.75); жива сирена бере перший poll-слот і зсуває полив — для одного клапана в першому флаші чанки 1–2 замість 1–3, а з трьома клапанами на шлюзі перший чанк третього їде другим флашем; «сирена першою» тримається лише в межах ОДНІЄЇ тривоги — невидані накази попередньої (той самий `high`, раніший `created_at`) ідуть перед нею; оператор, що хоче вручну ввімкнути сирену, на її 15-хвилинний TTL отримує 409 (адверсарне рев'ю 2026-09-27). **Найслабша ланка:** частот перегонів не виміряно — жодної Королеви на кремнії. ⚠️ **Гейт, названий разом із присудом:** актуаторної прошивки немає, тож «доставлена» сирена сьогодні лише ACK-ається (echo → `acknowledged`), а не звучить — як і клапан. Каденс, якого бракує сирені, — ⚖️ 2026-09-28 гілка (A): таймер флашу 10 хв парою з `WORST_CASE_POLL_INTERVAL_S` = 660, перемикається разом з актуаторною прошивкою ([`03_02 §4а`](03_02_Queen_Gateway_Firmware); стан — [`00_07`](00_07_Action_Plan_Tracker) FW.64); пробудження за подією (гілка E) лишається апгрейдом латентності, якщо його входи виявляться дешевими. Тобто фікс порядку черги **(2)** тепер спостережний і на реальному каденсі; **(2)** сирена перед поливом — порядок кроків `PROTOCOLS`; **(4)** різ за власною константою — стеля протоколу зведена в один дім `ActuatorCommand::MAX_DURATION_S`, а фізична стеля пристрою питається через `Actuator#can_sustain?` **ДО** запису, тож невалідних рядків більше не виникає взагалі. ✅ **(5) НЕ-ДІЯ стала гучною (2026-08-15) — і це була діра в самій тезі пункту.** Доти «гучна відмова» діяла лише там, де актуатор знайшовся: крок протоколу без жодного придатного пристрою мовчки пропускався (`by_device_type.fetch(k, [])` → `return if actuators.empty?`), а порожній набір на весь кластер давав рівно `Rails.logger.warn`. 🔴 **Гірша половина класу — часткове виконання, бо воно виглядає як УСПІХ:** кластер із клапаном, але без сирени, виконував пожежний протокол наполовину — полив їхав, евакуаційний сигнал не існував, і слід був невідрізнимий від повного успіху. ⚠️ Показово, що гейт `PROTOCOLS parity` у спеці збудували саме як ОБХІД цього мовчання («друкарська помилка в ключі дає НУЛЬ команд, НУЛЬ алертів і НУЛЬ логів»); він лишається корисним (ловить до деплою), але сам дефект тепер не тихий і в рантаймі. ⛔ **Лишається відкритим (3):** `duration_chunks` ріже 4 год на чотири накази, але вони **не серіалізуються** — перші три одного клапана видаються одним флашем і накладаються, четвертий — наступним, тобто вікно стискається до ≈ 2 год, тож обіцянка «`fire_detected` → water_valve 4 год» досі не виконується як безперервне вікно; ⚖️ 2026-08-20: питання (duty-cycle обходиться back-to-back чанками) ВІДКЛАДЕНО в залізний пакет — задається разом із вибором клапана/сирени в BOM ([`02_01`](02_01_Hardware_Architecture_and_BOM)), одним днем зі стелями сідів і віссю duration>relevance → [`00_07`](00_07_Action_Plan_Tracker) ARCH.75. 🔴 **Що варто знати про попередній стан, бо клас повторюваний:** `insert_all` обходить валідації, тож наказ понад стелю пристрою лягав у БД невалідним і далі не міг ні виконатись, ні померти (кожен AASM-перехід бився об `duration_within_safety_envelope`) — і наслідок був ПЕРЕВЕРНУТИЙ: аварійна відповідь працювала рівно доти, доки `max_active_duration_s` лишали НЕ оголошеним, тобто колонка безпеки й вимикала безпеку. Транспорт від такого рядка захищено окремо (force-fail у `Downlink::PendingQueueService`, §8), і той захист лишається — він про інший клас (рядок, що вже в БД). ⚠️ Сіди досі везуть плейсхолдери (клапан 300 с, сирена 120 с), які власному протоколу СУПЕРЕЧАТЬ — тепер це видно гучно, алертом, а не мовчки. ⚖️ 2026-08-20: `PROTOCOLS` = **target-контракт** — гучний розрив і Є свідомою поведінкою до вибору заліза; стелі задаються разом із BOM-вибором, не демо-числами.

> ⚖️ **Людський слід EWS-наказу, отриманого шлюзом, але не записаного, — ключ `emergency_response_unrecorded`; делеговано 2026-09-28 ([`00_07`](00_07_Action_Plan_Tracker) FW.63).** Нога рекомендувала новий НЕштрафний тип форми `actuator_stuck`; **ратифіковано звужено — новий КЛЮЧ під наявним `emergency_response_undeliverable`**, бо підстава ноги («правдивого ключа серед наявних немає») доводить потребу в ключі, а не в типі: класифікація цього типу (vendor-attributable, поза `comms_no_ack?`, у виключеннях `critical_unmaintained?`) для цієї події та сама, а новий тип вимагав би правки грошового шляху (`critical_unmaintained?` і його дзеркало в [`05_05`](05_05_Slashing_and_Risk_Policy)), не даючи нічого понад ключ; спільним із `actuator_stuck` він бути не може — дедуп сторожа безпеки ключується на тип + актуатор поперек ключів, і два сліди глушили б один одного. **Підстава:** луна довела, що шлюз наказ отримав, а наказ винесено force-fail'ом (`Downlink::PendingQueueService`), тож без сліду людина бачила б лише бейдж (текст причини рендериться лише в API), а хворий запис мовчки з'їдав би кожен наступний наказ актуатора. **Межа:** лише наказ з `ews_alert` — наказ оператора видав живий свідок, що бачить бейдж на тій самій сторінці (у нозі межа стояла без підстави); дедуп — per-event (актуатор + тривога), як у `report_expired`, бо це ФАКТ однієї тривоги; пише `EmergencyResponseService.report_unrecorded` із гілки луни. **Ціна:** один ключ ×4 локалі й піни; назва типу («Аварійна відповідь під загрозою») ширша за факт, тож точність несе текст ключа. **Найслабша ланка:** частоти не міряно — жодного продового прогону, тож клас може не траплятися зовсім; ключ коштує дешево, тип коштував би дорожче.

---

## 🔧 8. Домен: Апаратне Забезпечення та Безпека (Hardware, IoT & Security)

### `HardwareKeyService`

| | |
|---|---|
| **Файл** | `app/services/hardware_key_service.rb` |
| **Вхід** | `.provision(device, master_key: nil)`, `.rotate(device_uid)` або `.derive_broadcast_key(cluster_id, master_key: nil)` |
| **Що робить** | **Provision** (post-ARCH.42 Variant B, 2026-05-23): атомарно деривує **AES ключ за device_type** — Tree → `derive_lora_key` (16 байт, info `"silken-aes-128-lora-key"`; **[FW.17]** `epoch:` — корінь епохи, e = 0 бітово той самий ключ, e ≥ 1 — info `…:e<N>`, [`03_05 §3.8`](03_05_Hardware_Symmetric_Crypto_and_Security)); Gateway → `derive_device_key` (32 байти, info `"silken-aes-256-device-key"`). **derive_broadcast_key** (FW.2 (в), 2026-07-03): cluster control-plane KEYB — 16 байт, salt `"cluster:<id>"` (домен печатки OTA), info `"silken-aes-128-broadcast-key"`; НЕ персиститься у `HardwareKey` (деривується on-demand на фабриці: Tree → KEYB-слот, Gateway → її KEYL — [`03_05 §3.1`](03_05_Hardware_Symmetric_Crypto_and_Security)). Плюс `K_seed` для атрактора Лоренца (`SilkenNet::SeedDerivation.derive_seed`, 32 байти). Зберігає у `HardwareKey` (`aes_key_hex` conditional length + `lorenz_seed_hex` [SEC.11]). HKDF-only; ikm = `master_key:` параметр (фабрична `Session`, SEC.3 DI — прошивається наскрізь у всі derive-методи включно з `derive_seed`) або ENV-fallback `PROVISIONING_MASTER_KEY` (runtime: register API, `derive_iotex_seed`) — raise `SecurityError` без жодного (no SecureRandom fallback ANYWHERE; pre-prod hard cutover). **Rotate** (post-FW.17, 2026-06-11): Dual-Key Handshake — старий AES ключ → `previous_aes_key_hex`; **Tree** → Hash-Ratchet крок `Cryptography::KeyRatchet` + `key_version`++ (0x9E; ключ НЕ летить ефіром — [`03_05 §3.8`](03_05_Hardware_Symmetric_Crypto_and_Security)), gated `FW17_RATCHET_DOWNLINK_ENABLED` (закрито → `RatchetGateClosedError`); [FW.60] доставка 0x9E = poll-derivation `Downlink::PendingQueueService` (Grace-вікно `previous_aes_key_hex ≠ NULL` = непідтверджена ротація) — той самий гейт; push-воркер `0x9E` знято — Королева вхідного слухача не має ([`00_07`](00_07_Action_Plan_Tracker) FW.60); **Gateway** → випадковий новий ключ, доставка = re-provision (SEC.3); grace шлюзу закриває `FactoryFlashing::Session`, що залила поточний KEYC, а не uplink (CBC без MAC ключа не підтверджує — `HardwareKey#coap_binary_key`, один дім обох напрямків). **Tree**-grace закриває перший кадр, чий CCM-MIC пройшов новим ключем (`TelemetryUnpackerService#decrypt_ccm_with_grace`). Legacy `sys/key_update` (слав ключ ефіром, без firmware-споживача) — видалено. Захист від подвійної ротації (`RotationPendingError`). |
| **Зовнішні виклики** | `OpenSSL::KDF.hkdf` (через `SilkenNet::SeedDerivation`), [ARCH.57] `record_audit_trail!` на кожен rotate (`hardware_key_rotated`, chain-only, БЕЗ key-матеріалу; org через `device.cluster` → без кластера = глобальний ланцюг) |
| **Вихід** | Provision: `HardwareKey` instance з обома секретами. Rotate: `new_hex_key` (String, **32 hex для Tree LoRa / 64 hex для Gateway CoAP** після ARCH.42). Raises `RotationPendingError`, `RatchetGateClosedError`, `SecurityError`. |
| **Доставка `0x9E` [ARCH.59 · FW.60]** | 🔴 **Окремого enqueue немає — заявкою є сам відкритий Grace.** Ротація — один `update!` (ключ · `previous_aes_key_hex` · версія · DLFC), і з нього `Downlink::PendingQueueService#key_rotation_payload` деривує кадр на poll'і Королеви (межа деривації — картка того сервісу нижче); push-воркер `0x9E` знято — Королева не слухає ([`00_07`](00_07_Action_Plan_Tracker) FW.60). Вибір ARCH.59 тим самим виконано за побудовою: ключ і Grace лягають у БД без спільної транзакції з доставкою, а спільна відкочувала б ключ разом із версією — у бік, якого тракт лікувати НЕ вміє (без `previous_aes_key_hex` Grace-декрипту нема за що вхопитись, вузол німіє). Порядок «коміт, тоді enqueue» лишається в `Api::V1::ProvisioningController#register` — з власної підстави: Sidekiq бачив би job до коміту (phantom-job), а HTTP-рендер тримав би PG-транзакцію відкритою (шапка блоку транзакції там). 🔑 **Напрямок відмови обирають за наявним backstop'ом, не за смаком.** |

### `OtaSealKeyService` 🔐 [FW.23]

| | |
|---|---|
| **Файл** | `app/services/ota_seal_key_service.rb` |
| **Вхід** | `cluster_id` (Integer або String) + опційний `master_key:` (SEC.3 DI) |
| **Що робить** | Per-cluster ключ Ed25519-печатки OTA-контракту (⚖️ founder 2026-10-05/06 — змінив симетричний `K_ota`, `OtaHmacKeyService` видалено). `seed = HKDF-SHA256(master_key, salt="cluster:#{id}", info="silken-ota-ed25519-v1", len=32)` → `Ed25519::SigningKey`. Приватний ключ живе лише в процесі, що пакує; вузол тримає тільки ПУБЛІЧНИЙ (KPUB, сторінка 125), тож витягнутий вузол контракт не підпише. ikm = `master_key:` параметр (фабрична `Session`, SEC.3 DI) або ENV-fallback `PROVISIONING_MASTER_KEY` (runtime: `OtaPackagerService`). **Domain separation** — власний info; спільний із KEYB salt-домен `"cluster:<id>"` законний, бо вся вага на info (гейт — `spec/security/hkdf_domain_separation_spec.rb`). Слідує патерну SEC.11: raise `SecurityError` без master key (no SecureRandom fallback в production; dev/test pin-ять ключ у `spec/rails_helper.rb`), `ArgumentError` на порожній `cluster_id`. |
| **Зовнішні виклики** | `OpenSSL::KDF.hkdf`, гем `ed25519` |
| **Публічні методи** | `.signing_key_for(cluster_id, master_key: nil) → Ed25519::SigningKey` (лише для підпису в процесі); `.public_key_hex_for(cluster_id, master_key: nil) → String` (64-символьний HEX, upper — фабрика пише його в KPUB; не секрет) |
| **Вихід** | `Ed25519::SigningKey` або 64-символьний HEX публічного ключа. |
| **Cross-ref** | [`03_06 §4`](03_06_Factory_Flashing_and_Key_Provisioning) — повний протокол печатки (dual-gate, wire, ціна). |

### `OtaPackagerService`

| | |
|---|---|
| **Файл** | `app/services/ota_packager_service.rb` |
| **Вхід** | `firmware` (BioContractFirmware або TinyMlModel), `chunk_size:` (default 512 bytes CoAP), `cluster_id:` (опціонально — Integer/String; вмикає трейлер печатки [FW.23]) |
| **Що робить** | Фрагментує `firmware.binary_payload` на чанки. Додає заголовок `[0x99][Index:uint16][Total:uint16]` + CRC16-CCITT per chunk. **[FW.23]** При `cluster_id:` — після bytecode-чанків емітує 7 трейлер-блоків: 6 сегментів Ed25519-печатки + 1 version envelope (детально нижче). |
| **[FW.23] `seal_message(bytecode, version_id, lora_total_chunks)`** | Клас-метод. Підписуване повідомлення `bytecode \|\| version_id_be(4) \|\| lora_total_chunks_be(2)` (ті самі байти, що HMAC-вхід доти). Anti-replay: `version_id` прив'язує печатку до ревізії. Anti-truncation: `lora_total_chunks` у підписаному — скидання будь-якого trailing-чанку ламає печатку на Soldier. |
| **[FW.23] `compute_seal(bytecode, version_id, lora_total_chunks, cluster_id:)`** | Клас-метод. Ed25519-підпис (64 Б) ключем `OtaSealKeyService.signing_key_for(cluster_id)`. **Детермінований (RFC 8032) — і це несуче:** кампанію пакують більше одного разу (`Ota::PackageStore` — при dispatch'і й знову, коли `GatewayStalenessSweepWorker` перегріває кеш на промаху), а Королева ретранслює ті сегменти, що дотягнула, — випадковий підпис зшив би трейлер із двох печаток. `prepare` підписує padded-тіло без CRC32-хвоста — ті самі байти, що хешує Солдат. |
| **[FW.23] `build_seal_trailer_chunks(seal, lora_total_chunks, version_id)`** | Клас-метод. Емітує 7 LoRa-форматованих 16-байтових блоків: seg 1..6 `[0x9B][seg_idx:2 BE][lora_total:2 BE][seal_seg:11]` (seg 6 = 9 реальних байт + 2 NUL PAD) + version envelope (seg 7) `[0x9B][0x0007][lora_total:2 BE][version_id:4 BE][PAD:7]`. `version_id` — частина підписаного, без нього Soldier не відтворить повідомлення. Queen relay-ює їх stateless; Soldier збирає через `Ota_Seal_Parse_Chunk` → `Ota_Seal_Try_Finalize` (`firmware/common/ota_seal_wire.h` · `ota_seal.h`). |
| **OTA Command Constants** _(дзеркало — дім [`03_01 §4.5а`](03_01_Firmware_Lifecycle_and_DMA))_ | `CMD_OTA_BYTECODE=0x99` (mruby chunks), `CMD_OTA_SEAL=0x9B` (FW.23 OTA Ed25519-печатка + version), `CMD_TIME_SYNC=0x9C` (FW.20 RTC correction). Адресна команда `0x9E` тут констант не має (`0x9D` з HW.30 і `0x9A` з FW.66 — RETIRED) — її дім `Downlink::CommandFrame` (FW.17, [`03_05 §2.5`](03_05_Hardware_Symmetric_Crypto_and_Security)). Повна карта опкодів: [`03_01 §4.5а`](03_01_Firmware_Lifecycle_and_DMA). |
| **Seal Constants** | `SEAL_SIG_BYTES=64`, `SEAL_SEGMENTS=6`, `SEAL_VERSION_SEG_IDX=7`, `OTA_TRAILER_CHUNKS=7`, `SEAL_SEG_BYTES=11` — дзеркало `firmware/common/ota_seal_wire.h` |
| **Вихід (без cluster_id)** | `{ manifest: { version, total_size, checksum, sha256, total_chunks, lora_total_chunks }, packages: Enumerator<16-byte blocks> }` — `lora_total_chunks` (LoRa-чанки wire-потоку) є і без печатки: його судить друга стеля oversized-гейта диспетчера (FW.67) |
| **Вихід (з cluster_id)** | `{ manifest: { version, total_size, checksum, sha256, total_chunks, lora_total_chunks, sealed: true, seal_cluster_id }, packages: Enumerator<bytecode_chunks + 7 trailer_chunks> }` — кількість пакетів на дроті — `packages.size` (= `total_chunks` + 7), її рахує живий poll-тракт (`Downlink::PendingQueueService`). |

### `Ota::DeploymentDispatcherService` 🔐 [SEC.20 Rails-half]

| | |
|---|---|
| **Файл** | `app/services/ota/deployment_dispatcher_service.rb` |
| **Вхід** | `firmware:` (BioContractFirmware), `organization:` (tenant-скоуп), `cluster_id:` (опц. — nil = усі кластери організації), `canary_percentage:` (1–100, default 100) |
| **Що робить** | Єдиний вхід deploy-кампанії (викликається з `FirmwaresController#deploy`). Спершу **oversized-гейт [FW.60]**: `manifest[:total_chunks]` (lazy — пакети не матеріалізуються) понад `QUEEN_MAX_BYTECODE_CHUNKS=16` **або** `manifest[:lora_total_chunks]` понад `SOLDIER_MAX_LORA_CHUNKS=93` (дзеркало `ota_buffer[1024]` Солдата з піном на `soldier/main.c` — [`00_07` FW.67](00_07_Action_Plan_Tracker)) чи понад `SOLDIER_REREQUEST_MAX_CHUNKS=72` (бітмапа перезапиту `0x55`, пін на `ota_rerequest_wire.h`: у рої чанк понад неї не добирається — з 2026-10-11) → кампанія відхиляється ДО burn (Queen мовчки дропає `ch≥16`, Солдат — LoRa-чанк понад 93; збірка зависла б назавжди — [`03_02 §5`](03_02_Queen_Gateway_Firmware) Guard 3). Далі в одній транзакції: `lock` цільових кластерів → **anti-rollback guard** `firmware.id > clusters.ota_version_hiwater` (строго `>` — Rails-дзеркало Солдатового інваріанта Flash-KV 0x15, [`03_06 §4`](03_06_Factory_Flashing_and_Key_Provisioning); той самий `firmware.id` їде в seg-7 трейлера печатки) → canary-когорта **per-cluster** (перші `ceil(N × pct / 100)` за `id` — стабільна когорта) → **hiwater палиться при dispatch** лише кластерам із реальною когортою («фікс завжди НОВИЙ запис»; слот НЕ палиться кластеру без eligible-шлюзів) → **[FW.60] таргет персистується per-gateway**: `gateways.pending_firmware_id = firmware.id` когорті (атомарно з burn) — доставку тягне сама Королева (poll → OTA-hint → chunk-server `Downlink::PendingQueueService`); push на шлюз неможливий (CGNAT). Після commit — `firmware.deploy_globally!(percentage:)` (живить `latest_tree_firmware_id` → `check_firmware_mismatch!`). Eligible-фільтр = модельний скоуп `Gateway.ota_deployable` (`ip_address` present, state ∉ {maintenance, faulty, **updating**} — Queen має один глобальний OTA-буфер — campaign-id (FW.60) знає лише курсор фетчу, а збірка й маска печатки за ним не скидаються, тож конкурентна кампанія на шлюзі = битий образ в ефірі, [`03_02 §5`](03_02_Queen_Gateway_Firmware)). **Стелі (свідомі):** активація `deploy_globally!` глобальна навіть від per-cluster canary (per-cluster tracking = E.62, не реалізовано); інфра-збій після hiwater-burn лишає слот спаленим (безпечна сторона — частково-полетілу кампанію не відкотити; recovery = новий запис); TOCTOU-вікна воркера більше нема — `state=:updating` + `ota_started_at` ставить `Downlink::PendingQueueService` при видачі hint'а (ARCH.59-якір). |
| **Зовнішні виклики** | — (DB + Solid Cache). **[FW.60 · SEC.22] Пакує кампанію ТУТ** — `Ota::PackageStore.warm!` на кожен задиспатчений кластер, у транзакції ДО спалення hiwater (збій пакування не спалює нічого): coap-процес, що віддаватиме чанки, master-key не має і сам не пакує (⚖️ делеговано 2026-09-27) |
| **Вихід** | `Result` struct: `dispatched_gateways` (Integer), `skipped_clusters` (масив `SkippedCluster(id, name, reason)` з reason `"rollback"` \| `"no_gateways"` \| `"oversized_firmware"` \| `"wire_era_mismatch"` \| `"no_era_pulse"`), предикат `dispatched?`. ⚖️ **[FW.66 S4] Гард ери** (2026-10-10, врізка [`03_04 §7.3`](03_04_mruby_Lorenz_Attractor)): `wire_era` контракту ⟷ `ccm_era?` останнього СВІЖОГО пульсу (`GatewayTelemetryLog.latest_per_gateway`; свіжий — не старший за `Gateway::LIVENESS_WINDOW_S` від `last_seen_at` шлюзу, бо пульс пишеться лише з підписаного конверта, а `last_seen_at` рухає кожен батч). Пульс потрібен від кожного шлюзу КОГОРТИ (`no_era_pulse`, fail-closed), а розбіжність судиться по ВСІХ Королевах кластера з пульсом (`wire_era_mismatch`): печатка й KEYB — на кластер. Обидва — до спалення hiwater і пакування. ⚠️ Біт ери каже, якою мовою говорить КОРОЛЕВА; у вікні cutover'а кластера ще-ECB-Солдати чують OTA CCM-Королеви (кадри OTA — ECB під KEYB в обох ерах), і гард цього не бачить — ціна, повернута founder-у (врізка [`03_04 §7.3`](03_04_mruby_Lorenz_Attractor)) |
| **Cross-ref** | [`03_06 §4`](03_06_Factory_Flashing_and_Key_Provisioning) (bump-інваріант + Rails-half), [`04_03 §5.7`](04_03_REST_API_v1_Reference) (HTTP-контракт), [`00_07` — SEC.20](00_07_Action_Plan_Tracker), [`00_07` — FW.60](00_07_Action_Plan_Tracker) (poll-тракт) |

### `Ota::PackageStore` 📦 [FW.60 · SEC.22]

| | |
|---|---|
| **Файл** | `app/services/ota/package_store.rb` |
| **Що робить** | Один дім ключа кешу `fw60/ota_packages/<firmware>/<cluster>` між ПИСАЧАМИ, що мають `PROVISIONING_MASTER_KEY` (диспетчер кампанії — web; `GatewayStalenessSweepWorker` — job, прогрів на промаху), і ЧИТАЧЕМ без нього — coap-процесом poll-тракту (`Downlink::PendingQueueService#ota_packages`), який ⛔ не пакує ніколи. `warm!` пакує (`OtaPackagerService.prepare` з печаткою кластера) і пише з TTL 1 доба; `read` лише читає. Байти не секретні (bytecode відкритий, печатка — підпис, що й так летить ефіром) і детерміновані — повторний `warm!` дає ті самі байти ([`03_06 §4`](03_06_Factory_Flashing_and_Key_Provisioning)) |
| **Стелі** | Спільність = Solid Cache (БД `<POSTGRES_DATABASE>_cache`) + простір імен `DEPLOYMENT_SLOT`, і зламати її можна двома способами — кожен дає промах на КОЖНОМУ читанні, тож кампанію ловить лише 24-год OTA-сторож: (1) пара в coap.env не належить тому самому слоту Kamal, що web/job — пін шаблону `spec/deploy/anchor_coap_env_spec.rb`, живу пару на анкері виставляє runbook [`06_01`](06_01_Deployment_Kamal_Terraform) Фаза 1 (три рядки слоту інтейку); ⚠️ його приймальний доказ — рядок телеметрії в БД слоту — судить лише БД-половину, а половину простору імен свідчить рядок `slot=` демона (друкує саме `DeploymentSlot.current`, яким неймспейситься кеш); (2) кеш стоїть у процес-локальному сховищі — `config.cache_store = :solid_cache_store` (`config/environments/production.rb`) не тримає жоден пін, носій — лише коментар над самим рядком |
| **Присуд** | ⚖️ **Делеговано 2026-09-27** ([`00_07` — FW.60](00_07_Action_Plan_Tracker)): форма ліку OTA на **anchor-coap** — пакує процес, що ключ МАЄ, coap лише читає. **Підстава:** anchor-coap — інтернет-грань, а master-key — fleet-forge-корінь (SEC.22), тож ключ туди не їде (⚠️ твердження про АНКЕРНУ поверхню: дормантна Kamal-роль `coap` `env:`-оверрайду не має й успадковує глобальний `env.secret` разом із master-key — прийнято над самою роллю в `config/deploy.yml`, скіл `deploy` invariants); байти пакунків не секретні, тож спільний кеш нічого нового не розкриває; обидві сторони вже бачать ту саму Solid Cache БД і простір імен (coap.env: `DEPLOYMENT_SLOT` + `POSTGRES_DATABASE` — той самий перемикач OPS.37, що вже тримає інтейк). **Ціна:** модуль + два писачі; кампанія тепер залежить від спільності кешу, а прогрів сторожем потрібен, бо ту саму версію вдруге не задиспатчиш (hiwater → «rollback») — витіснення без нього ховало б кампанію назавжди. **Найслабша ланка** — та сама спільність (рядок «Стелі» цієї картки). **Відкинуто:** master-key у coap (проти SEC.22) · K_ota кластерів у coap.env (з тієї самої грані давав би підпис OTA, тобто захоплення прошивки Солдатів; те саме й для приватного ключа печатки, що змінив K_ota 2026-10-06) · пакунки в окремій таблиці БД (міграція заради того, що дає прогрів сторожем). Носій «coap лише читає» — приклади в `spec/services/downlink/pending_queue_service_spec.rb` |

### `Downlink::PendingQueueService` 📡 [FW.60]

| | |
|---|---|
| **Файл** | `app/services/downlink/pending_queue_service.rb` |
| **Вхід** | `.poll_reply(gateway:, query:)` та `.ota_chunk_reply(gateway:, query:)` — обидва з `CoapGate.handle_queen_pull` (демон-процес, [`06_01`](06_01_Deployment_Kamal_Terraform) coap) |
| **Що робить** | 🔒 **[SEC.38] Спершу автентичність запиту:** `CoapGate` перевіряє MAC (`m=`, `Downlink::PullMac` — HMAC-SHA256 з підключа KEYC над маршрутом · uid · MID · query; дзеркало `firmware/queen/pull_mac.h`) і без чинного відповідає 4.01 ДО будь-якої зміни стану, для poll і ota-фетчу; доти відправника не перевіряло ніщо, і підроблений `fw=` закривав OTA-кампанію (⚖️ founder 2026-09-27, [`00_07`](00_07_Action_Plan_Tracker) SEC.38). ⊕ **Відповідь 2.05 теж запечатано** (⚖️ делеговано 2026-10-09, [`00_07`](00_07_Action_Plan_Tracker) FW.60): `CoapGate` дописує до конверта тег `Downlink::PullMac.seal_reply` — 16 Б HMAC з підключа KEYC, привʼязані до `m=` саме цього запиту; Королева звіряє його до розшифрування (`Pull_Mac_Reply_Verify`), тож зміна IV більше не переписує час і OTA-hint. Сервіс черги про тег не знає — він повертає голий конверт. Rails-половина poll-після-флашу (LwM2M Queue-Mode, [`03_02 §4`](03_02_Queen_Gateway_Firmware) inbound-тракти): Королева питає `GET poll/<uid>?fw=<contract_id>` одразу після `send_success`. **Derivation без власної таблиці-черги**, пріоритет: **CMD** (`ActuatorCommand.pending` шлюза `.by_priority`; видача на build-часі = ЛИШЕ `dispatch!` (issued→sent); `may_activate?`-guarded `mark_active!`→`acknowledge!`→`ResetActuatorStateWorker.perform_in` ЧЕКАЮТЬ `observe_delivered_command!` — Королева echo'ить `?cmd=<idempotency_token>` у наступному poll'і (дзеркало `?fw=`); 🔴 **[FW.63] невдале підтвердження луною** (`RecordInvalid` на `mark_active!`/`acknowledge!`: стелю актуатора знизили між видачею й луною, або рядок актуатора невалідний) виносить наказ тим самим `update_columns`-force-fail'ом, що й невалідний при видачі, — луна вже ДОВЕЛА доставку, а лишений `:sent` видавався б наново КОЖНИМ poll'ом (`may_dispatch?` = false, ревалідації немає) і голодив би решту черги шлюзу до свого TTL; причина називає винуватця (актуатор ⊥ наказ) і що доставку підтверджено, активацію транзакція відкочує; EWS-наказ дістає ще й алерт `emergency_response_unrecorded` (`EmergencyResponseService.report_unrecorded`, ⚖️ FW.63 делеговано 2026-09-28 — врізка в §7); ⚠️ стеля — `failed` не бреше про фізику лише доти, доки актуаторної прошивки немає (з її появою цей вихід мусить ще й ставити override-STOP — нога першого actuator-hardware в [`00_07` — ARCH.58](00_07_Action_Plan_Tracker)); ⚠️ **[FW.63, закрито 2026-09-09]** доти втрату 2.05 не покривало ніщо — poll-тракт прошивки ретрансміту не має, same-MID retry живе лише в uplink-PUT, тож команда лишається `:sent` у `.pending` і re-serve'иться тим самим `inner` (той самий idempotency_token), `Cmd_Dedup_Check` на Королеві робить повтор безпечним; MID-кеш `CoapGate` закриває тільки дубльовану датаграму (окремий механізм) — і з 2026-09-08 він ключується на ВІДБИТКУ запиту (маршрут + query), бо `coap_mid` на ребуті Королеви стартує заново (з FW.60 — з HRNG, тож збіг випадковий): same-MID з іншим питанням тепер `poll_mid_collision` + свіжа деривація замість чужої відповіді ([`03_02 §4а`](03_02_Queen_Gateway_Firmware)); протермінована/oversized команда → `fail!` гучно; протермінований аварійний наказ ще й лишає алерт `emergency_response_expired` [FW.64], бо бейдж — не свідчення для людини) → **0x9E ratchet** (gated тим самим `HardwareKeyService.ratchet_dispatch_enabled?`; derivable з Dual-Key Grace: tree-`HardwareKey` кластера з `previous_aes_key_hex ≠ NULL` і `key_version` ≥ 1 = непідтверджена ротація → `build_rotate_key_block(key_version)`; grace після re-provision — версія 0, нова епоха — ротацією не є й закривається MIC, [FW.17]; ⚠️ **межа деривації:** ключ — ОДИН на кластер, найстаріший за `updated_at`, без строку, і лише дерева, яке чули в межах `Tree::SILENCE_THRESHOLD` (`Tree.fresh_signal` — SQL-двійник `#fresh_signal?`; межа живучості [FW.17]: Королева стріляє кадр лише в почутий DID, тож мертвий чи знятий Солдат із відкритим grace сходинки й нижчої гілки цієї драбини — OTA-hint — більше не тримає; grace версії 0 фільтр відсіює); лишається черговість живих — кадр ротації іншого дерева кластера чекає закриття першої (друга ротація ТОГО Ж дерева кидає `RotationPendingError`), і живий, але застряглий вузол тримає сходинку так само: нову OTA-кампанію тоді не анонсовано, і сторож ARCH.59 зніме її як неанонсовану, запарковану відповіддю 4.xx чи ребутом — як залиплу в `:updating`, а кампанію в польоті докачує chunk-server, що стоїть поза драбиною; ротацію за міткою подачі судять разом із глибиною черги Королеви (4 слоти: коло на ширшому кластері витісняло б недоставлені кадри); латентно, бо гейт закритий, а `HardwareKeyService.rotate` прод-викликачів не має, лік — до активації, [`00_07`](00_07_Action_Plan_Tracker) FW.17) → **OTA-hint** `[0x9F][firmware_id:4 BE][total:2 BE]` (якщо `gateways.pending_firmware_id` відстає від `fw=` запиту; при видачі ставить `state=:updating` + `ota_started_at` — ARCH.59-якір) → **time-only конверт** (32 Б — порожня черга; `[0x9C][ts:4]` вшивається `CoapEncryption` у КОЖНУ відповідь, тож будь-який poll = RTC-sync Королеви). **Chunk-server** (`ota/<uid>?v=&ch=`): stateless — Королева єдина знає свій bitmap і тягне відсутні чанки сама (курсор звіряється зі збиранням, а 4.xx гасить її pending — ⚖️ [`03_02 §4а`](03_02_Queen_Gateway_Firmware), FW.60); пакети кешуються `Rails.cache` per (firmware, cluster) — той самий масив живить hint-total і чанки. **Спостережене підтвердження доставки**: `fw=` ≥ pending → `pending_firmware_id=nil` + `firmware_version` + `state=:idle` (RAM-стан Королеви = 0 після ребуту → повторний hint → безпечний idempotent re-fetch). Конверт = `coap_encrypt` (AES-256-CBC KEYC — `HardwareKey#coap_binary_key`, один дім обох напрямків CoAP: у Dual-Key Grace це ПОПЕРЕДНІЙ ключ, бо новий доїжджає лише re-provision'ом — CoAP-downlink ключа не існує, SEC.3; один дім з 2026-09-27, FW.17); стеля `MAX_ENVELOPE_BYTES=560` = дзеркало firmware `CMD_DECRYPT_BUF_SIZE+16`. **[SEC.20] Turbo-прогрес кампанії** — живий producer `Firmwares::OtaProgressBar` (push-воркер superseded): hint → 0% TRANSMITTING, кожен chunk-fetch → `ch+1/total`, `fw=`-підтвердження → COMPLETE; `broadcast_replace_to "ota_channel_<uid>"`, підписники = [`04_04 §8`](04_04_Phlex_UI_and_Tailwind). |
| **Зовнішні виклики** | `Turbo::StreamsChannel.broadcast_replace_to` (OTA-прогрес) + DB + Rails.cache; викликається з coap-демона синхронно — свідома стеля single-loop'а на TRL-3 |
| **Вихід** | envelope-байти (`[IV:16][AES-256-CBC(KEYC)]`) або `nil` (нема KEYC / чужа-завершена OTA-версія / `ch` поза межами / **[FW.60] пакунки кампанії не прогріто** — coap-процес master-key не має (SEC.22) і пакувати не пробує ніколи: `ota_packages` лише ЧИТАЄ `Ota::PackageStore`, який пишуть диспетчер (web, до спалення hiwater) і OTA-сторож (job, прогрів на промаху); промах → hint пропущено (poll усе одно віддає time-only), chunk → 4.04, інтейк живий. Доти coap пакував сам, і на anchor-coap кожна кампанія була темною за побудовою, а `SecurityError`-ізоляція це ховала — ⚖️ делеговано 2026-09-27, присуд — картка `Ota::PackageStore`) → `CoapGate` відповідає 2.05 Content або 4.04 |
| **Cross-ref** | [`03_02 §4`](03_02_Queen_Gateway_Firmware) (inbound-тракти + флоу), [`03_02 §5`](03_02_Queen_Gateway_Firmware) (OTA assembly), [`00_07` — FW.60](00_07_Action_Plan_Tracker) |

### `Downlink::CommandFrame` 📡 [FW.17]

| | |
|---|---|
| **Файл** | `app/services/downlink/command_frame.rb` |
| **Вхід** | `.rotate_key(hardware_key)` · `.thresholds(hardware_key, body:, dlfc:)` — тіло ЗАПИСАНЕ видачею, не живий governance: під одним DLFC мусить їхати одне тіло |
| **Що робить** | Адресна команда ОДНОМУ Солдату під його сесійним ключем ([`03_05 §2.5`](03_05_Hardware_Symmetric_Crypto_and_Security)): `[opcode][DID][DLFC_lsb] ‖ CCM(тіло) ‖ MIC` — `0x9E` 17 Б (`0x9D` з HW.30 і `0x9A` з FW.66 — RETIRED, байти не перевикористовуються), примітив `Cryptography::LoraCcm.encrypt_downlink`. **Правило grace:** поки ротацію не підтверджено, будується лише `0x9E` — ПОПЕРЕДНІМ ключем (його вузол ще тримає) і з DLFC, який видав `HardwareKeyService#rotate!`; адресна команда, що зʼявиться поруч, мусить під живим grace чекати — видача її DLFC мусить відмовляти під grace (виконавця цього гарду, `HardwareKey#issue_downlink_frame_counter!`, знято разом із `0x9A`, FW.66). Кадр детермінований: перевидача — ті самі байти, тож Королева лише освіжає бюджет, а Солдат не палить запис Flash-KV. |
| **Вихід** | binary String кадру; `ArgumentError` — grace не ратчетний (версія 0 = re-provision, його закриває MIC), DLFC ротації не видано |
| **Інвокери** | `Downlink::PendingQueueService#key_rotation_payload` (poll) |
| **Тест coverage** | `spec/services/downlink/command_frame_spec.rb` — golden-кадр DL1 через `rotate_key`; обидва кадри DL1–DL2 (обидва `0x9E`; DL2 — нульовий ключ, другий DID і край DLFC `0xFFFF`) примітив пінить `spec/services/cryptography/lora_ccm_spec.rb`; ті самі кадри відкриває прошивка (`CCM_KAT_DOWNLINK`, `test_downlink_ccm.c`) |
| **Cross-ref** | [`03_05 §2.5`](03_05_Hardware_Symmetric_Crypto_and_Security), [`03_02 §5б`](03_02_Queen_Gateway_Firmware) (черга Королеви), [`00_07` — FW.17](00_07_Action_Plan_Tracker) |

### `Security::KeyEpochProbe` 🔐 [FW.17]

| | |
|---|---|
| **Файл** | `app/services/security/key_epoch_probe.rb` + `lib/tasks/keys.rake` (`keys:probe_epoch` · `keys:bump_dlfc`) |
| **Вхід** | `.probe(frame_hex, ahead:, max_version:)` · `.repair!(finding)` · `.bump_downlink_frame_counters!(margin:, device_uid:)` |
| **Що робить** | DR ключів дерев після відкату БД ([`06_06 §5.8`](06_06_Disaster_Recovery_and_Backup)). Пробне розшифрування захопленого запису (30 Б ефіру або 31 Б запису батча — з рядка логу MIC-фейлу `TelemetryUnpackerService`) ключами «епоха `e…e+ahead` × версія ратчета `0…max_version`»; MIC під знайденим ключем — доказ, тож `repair!` переводить рядок на нього, закриває grace і пише `hardware_key_recovered` в аудит-ланцюг (без ключового матеріалу). Ключ процес не покидає — назовні лише `(epoch, key_version)`. Підйом DLFC: `+ margin` (1…65 535, стеля u32), лише рядки дерев. |
| **Тест coverage** | `spec/services/security/key_epoch_probe_spec.rb` |
| **Cross-ref** | [`06_06 §5.8`](06_06_Disaster_Recovery_and_Backup), [`03_05 §3.8`](03_05_Hardware_Symmetric_Crypto_and_Security) (епоха), [`03_05 §2.5`](03_05_Hardware_Symmetric_Crypto_and_Security) (DLFC) |

### `Security::WeakKeyDetector` 🔐 [SEC.9]

| | |
|---|---|
| **Файл** | `app/services/security/weak_key_detector.rb` |
| **Вхід** | `value` (String, nullable — типово вміст ENV-змінної), `hint:` (String, опц. — назва секрету для повідомлень) |
| **Що робить** | Виявляє слабкі / відомі test-vector master-секрети. Перевіряє три інтерпретації введеного значення (raw bytes, hex-decoded, base64-decoded — лише якщо round-trip lossless) проти чотирьох категорій патернів: **(1) Known test vectors** — FIPS-197 Appendix B (AES-128, той самий вектор, що мав firmware ключ в оригінальному BLOCKER), FIPS-197 C.1/C.2/C.3, NIST SP 800-38A F.5, RFC 3686 §6, RFC 4231 Test Cases 1/3/6/7, FIPS 198-1; перевіряє і exact match, і prefix match (≥8 байт overlap). **(2) Degenerate patterns** — all-zero, all-0xFF, single-byte repeat, strictly monotonic byte run (delta ±1). **(3) Placeholder substrings** (ASCII only) — `CHANGEME`, `PLACEHOLDER`, `TODO`, `your-master-…`, `replace-me`, `not-a-real-key`, `<…>` template artefacts тощо. **(4) Low-entropy heuristic** — повторюваний N-байтний блок або < 4 унікальних байтових значень (загальна евристика, виконується останньою). |
| **Зовнішні виклики** | — (in-memory). Залежить від `OpenSSL`, `Base64`. |
| **Публічні методи** | `.detect(value, hint:) → nil \| String` (повертає reason-string з опц. префіксом hint, якщо знайдено патерн); `.weak?(value, hint:) → Boolean` |
| **Тест coverage** | `spec/services/security/weak_key_detector_spec.rb` — 30+ examples, fuzz через RFC vectors, edge-cases для round-trip base64 та bytestring-encoding |
| **Інвокери** | `config/initializers/master_key_strength_check.rb` (boot-time guard, див. нижче) |
| **Cross-ref** | [`03_05 §3.1а`](03_05_Hardware_Symmetric_Crypto_and_Security), [`00_07` — SEC.9](00_07_Action_Plan_Tracker). Закриває оригінальний BLOCKER (firmware AES key перших 16 байт співпадали з FIPS-197 Appendix B). |

#### Boot-time master key guard (initializer)

| | |
|---|---|
| **Файл** | `config/initializers/master_key_strength_check.rb` |
| **Що робить** | У `Rails.env.production?` (включно з canopy) після `after_initialize` перевіряє `ENV["PROVISIONING_MASTER_KEY"]`: (1) blank → raise `SecurityError` з посиланням на `docs/03_06 §2`; (2) непустий, але `Security::WeakKeyDetector.detect` повертає reason → raise `SecurityError` з cause. У dev/test guard вимкнений (там зафіксований стабільний non-secret fixture у `spec/rails_helper.rb` — інакше весь suite не завантажиться). |
| **Bypass** | `SILKENNET_SKIP_MASTER_KEY_STRENGTH_CHECK=1` — для one-off rescue-boot при флеші zaжатого кластера. Логується гучно, не може стати рутиною. |
| **Зв'язок з HKDF tree** | Captured-критично: master-ключ є коренем для **шести** info-strings (post-FW.2 (в)): `HardwareKeyService.derive_lora_key` (Tree session AES-128, info `"silken-aes-128-lora-key"`), `derive_broadcast_key` (cluster KEYB AES-128, info `"silken-aes-128-broadcast-key"`), `derive_device_key` (Gateway AES-256 CoAP, info `"silken-aes-256-device-key"`), `derive_iotex_seed` (IoTeX Ed25519-seed, info `"silken-ed25519-iotex-v1"`, domain-separation post-ARCH.42), `OtaSealKeyService` (seed Ed25519-печатки OTA, info `silken-ota-ed25519-v1`), `SilkenNet::SeedDerivation` (Lorenz `K_seed`, info `silken-lorenz-seed`). Компрометація master = каскадна компрометація всіх шести — тому guard працює fail-closed до запуску HTTP-сервера. |

### `Security::Web3NetworkGuard` 🔐

| | |
|---|---|
| **Файл** | `app/services/security/web3_network_guard.rb` |
| **Вхід** | `env` (Hash-подібний, типово `ENV`; інжектиться в тестах) |
| **Що робить** | Чистий content-judge небезпечної Web3-конфігурації (дзеркалить `WeakKeyDetector`). **A1 (chain identity)** — сканує `*_RPC_URL` (Ethereum/Polygon/Celo/Solana) на testnet-маркери (`amoy`/`mumbai`/`sepolia`/`goerli`/`holesky`/`devnet`…, alnum-boundary-anchored проти хибних збігів у API-ключі). Chain-id константи в коді немає, а live `eth_chainId` на boot свідомо НЕ робиться (boot почав би залежати від доступності RPC = гірший failure-mode). 🔑 **Який бік «неправильний» — оголошує САМ СЛОТ через `WEB3_CHAIN_ENV` ∈ `mainnet`/`testnet` (відсутнє → `mainnet`), і це ДРУГА вісь поруч із `signer_process:`, а не виняток** [OPS.37 — розщеплення токена `production`]. ⛔ **Не bypass:** кожне значення є ТВЕРДЖЕННЯМ, якому мусить відповідати проводка, і напрямки дзеркальні — `mainnet` відмовляє testnet-ендпоінту (реальна вартість на throwaway-чейні), `testnet` відмовляє mainnet-ендпоінту (стейджинг, здатний підписати справжню транзакцію). Отже хибно ОГОЛОШЕНИЙ слот падає так само гучно, як хибно ПРОВЕДЕНИЙ, а забутий прапор лягає на суворий бік. Нерозпізнане значення = власне порушення (мовчазний відкат до дефолту зробив би слот суворим із причини, якої оператор не бачить). Blank-RPC скіпається — порожня змінна є `KeyError` на use, бо зашитих code-side фолбеків у дереві **нуль** з 2026-09-03 (Celo знято ⚖️ 08-31; Polygon `polygon-rpc.com` знято ⚖️ 09-03 як НЕДОСЯЖНИЙ за побудовою — presence `ALCHEMY_POLYGON_RPC_URL` з 09-02 вимагає A5 на job і web, тож дзеркальне testnet-правило пішло разом із літералом). Виняток — `armed_path_violations`: ОЗБРОЄНИЙ Celo-шлях (`ORACLE_CELO_PRIVATE_KEY` присутній) мусить нести і `CELO_RPC_URL` (на `mainnet`), і `CELO_CUSD_CONTRACT_ADDRESS` — правило E.49 на новій підставі переносить падіння з першої продової події на деплой; ключ живе лише на job-поверхні → web/coap чисті. **A2 (oracle keys)** — кожен підписант резолвить dedicated-ключ (`ENV.fetch` без fallback; легасі спільний `ORACLE_PRIVATE_KEY` retired — INF.22): відсутність MINTER/SLASHER → `KeyError` глибоко в Sidekiq-воркері → тихий DeadSet, тому presence-чек на boot; формат-чек (64 hex, опц. `0x`) покриває всю dedicated-шістку (MINTER/SLASHER/CELO/ETHERISC/PURO/ANCHOR); значення під retired-ім'ям = violation (zombie-config tripwire). ⊕ **[SEC.17 2026-09-03] KMS-вісь A2:** `ORACLE_MINTER_KMS_KEY_VERSION`/`ORACLE_SLASHER_KMS_KEY_VERSION` (`SIGNER_KMS_KEYS`; key-VERSION resource path, судиться ЛИШЕ в signer-процесі — клас, що не підписує, імені не читає) задовольняє presence ролі замість сирого ключа; сирий ключ ПОРУЧ із KMS-імʼям = зомбі (violation — один підписант, один дім); minter і slasher на ОДНІЙ версії = та сама колізія lock-ключа, що й однакові сирі ключі. **A3 (silent-address set)** — `SILENT_ADDRESS_ENVS` (`DAO_TREASURY_ADDRESS` + `CARBON/FOREST_COIN_CONTRACT_ADDRESS`): read-sites під rescue-парасольками для RPC-збоїв ковтають config-баг — mint-tax (E.46) тихо off і лог хибно «RPC degraded», `ChainAuditService` повертає хибне «delta 0, all clean» (db↔chain fraud-detector маскується), а `Insurance::ReserveGate` fail-closed, але маркує баг як transient `:eval_error` — тому presence + формат `0x`+40hex чекаються на boot; значення у violation-текст не echo-иться (могло бути mispasted-секретом). 🔴 **Presence тут скоуплена ПЕР-ЗМІННОЮ, а не одним `signer_process:` — виправлено 2026-09-01, і асиметрія була небезпечною в тихий бік.** Presence-гілка була скоуплена одним `signer_process:`, а формат не був скоуплений зовсім — тож на web-only слоті (canopy, без Sidekiq) ВІДСУТНЯ адреса бутила чисто, а плейсхолдер бут відмовляв: протилежні вердикти на тому самому споживачі, і тихий із них лишав `ChainAuditService` на вічному `delta: 0, critical: false`. ⊕ **2026-09-02 [INF.27 Q3] формат скоуплено ТИМ САМИМ по-змінним предикатом:** клас, що не читає змінної, не судить ані присутності, ані значення — виміряно на Kamal-ролі `coap`, яка успадковує глобальні плейсхолдери й падала на трьох `[address]`, з якими оператор не мав що робити; web відтоді судить лише SCC-адресу, job — усі три, coap — жодної. Критерій `web:` — «читає БУДЬ-ЯКИЙ процес класу» (контролер або rake-задача в web-контейнері), не «контролер-досяжність» [INF.27 Q2]. Вимір споживачів (`grep` по `app`+`lib`): `CARBON_COIN_CONTRACT_ADDRESS` — 6 сайтів, з них ОДИН контролер-досяжний (`chain_audit_service` ← `Api::V1::SystemAuditsController#index`) ⊥ `DAO_TREASURY_ADDRESS` 3 і `FOREST_COIN_CONTRACT_ADDRESS` 1 — усі job-only. Тож мапа несе `web:` на кожному члені, і вимога присутності = `signer_process ∨ (web_process ∧ web:)`. ⛔ Не зводити назад до беззастережної: `coap_listener` вантажить усі ініціалізатори, а його env-файл контракт-адрес не несе — ⛔ **спостереження про сід-heredoc `terraform/compute.tf`, НЕ канонізований інваріант**, і гейта за ним немає — процес-класів ТРИ. **A5 (silent-RPC set)** [INF.27 Q1, 2026-09-02] — `SILENT_RPC_ENVS` (`ALCHEMY_POLYGON_RPC_URL`, `web: true`): сестра A3 без format-гілки. `ChainAuditService#fetch_chain_total_supply` кличе `RpcConnectionPool.client_for` (голий `ENV.fetch`) під `rescue StandardError`, тож відсутня змінна (`KeyError`), присутня-порожня (`Eth::Client.create("")` → `ArgumentError`) і мертвий хост дають ОДНЕ й те саме `delta: 0, critical: false` — доведено виконанням, не читанням; `chain_violations` при цьому свідомо скіпає порожній URL («raise at use» — підстава, яку цей сайт спростовує). Presence судиться там, де змінну читають (job: кожен mint/rollback-сайт; web: audit read-site), coap звільнений; мертвий хост поза скоупом за дизайном (availability, не config). **A4 (Solana signer set)** — `SOLANA_SIGNER_ENVS` (keypair · fee-payer pubkey · token-account · USDC-mint; E.61): stub-режиму нема, а batch-payout цикл ковтає per-wallet помилки БЕЗ escalation-шляху (акумульовані виплати форестерам мовчки не йдуть) → presence-чек у signer-процесі. |
| **Зовнішні виклики** | — (in-memory, без мережі за дизайном). |
| **Публічні методи** | `.violations(env = ENV, signer_process: true, web_process: true) → Array<String>` (порожній = безпечно) = сума чотирьох per-вісь методів (викликаються й окремо — цитати в 05_01/05_02/06_04 реферять їх за іменем): `chain_violations` `[chain]` (A1) · `oracle_violations` `[oracle-key]` (A2) · `address_violations` `[address]` (A3) · `rpc_violations` `[rpc]` (A5) · `solana_violations` `[solana]` (A4); + `.chain_env(env)` → нормалізоване оголошення слоту. 🔑 **Осей ДВІ, класів ТРИ — і плутати ці числа не можна.** Дві осі: **КЛАС ПРОЦЕСУ** (job ⊥ web ⊥ coap) і **КОНФІГ** (`WEB3_CHAIN_ENV`). Клас процесу виражений ДВОМА kwargʼами, але вони не незалежні: ініціалізатор деривує обидва з однієї величини (`signer = Sidekiq.server?`, `coap = $PROGRAM_NAME…`, `web = !signer && !coap`), тож із чотирьох комбінацій живі рівно три, а дефолтна `(true, true)` не відповідає ЖОДНОМУ реальному процесу — вона є навмисною фікцією «найсуворіше», не станом. Отже kwargʼи: `signer_process:` скоупить presence-вимогу **ключів** до процесу-підписанта (Sidekiq), `web_process:` — presence-вимогу тих **адрес**, чий read-сайт контролер-досяжний (`web:` у `SILENT_ADDRESS_ENVS`; сьогодні це рівно `CARBON_COIN_CONTRACT_ADDRESS`). Обидві дефолтяться на СУВОРИЙ бік — тією самою підставою, що й `chain_env`→`mainnet`: забутий kwarg може лише зайво відмовити бут, ніколи не послабити його. Процес-класів через це ТРИ (job ⊥ web ⊥ coap), і третій — не дубль другого: `coap_listener` вантажить усі ініціалізатори, але не читає ані ключів, ані адрес. Web/coap-контейнери свідомо бутяться без money-ключів (least-privilege: web/coap — ширша, інтернет-виставлена поверхня, тож signing-пʼятірка живе лише в Kamal `job`-ролі; ⚠️ і глобальний `env.secret` успадковують УСІ ролі, тому `deploy_secret_scan` інваріант B судить ще й його); формат/колізія/address перевіряються скрізь, де значення Є. `WEB3_CHAIN_ENV` = властивість КОНФІГУ, тож читається з `env` — сигнатура незмінна, і вісь інжектиться тим самим хешем, що решта. Скоупить вона лише A1. |
| **Тест coverage** | `spec/services/security/web3_network_guard_spec.rb` — testnet-RPC (Amoy/devnet), alnum-boundary false-positive, умовний Celo-unset (armed/unarmed/mainnet), missing/malformed/`0x` oracle-key, silent-address set (missing DAO_TREASURY/SCC · placeholder · no-echo), Solana-presence, **process-scoping трьома класами** (coap: keyless-clean, нуль адрес і НУЛЬ формат-вироків на успадковані плейсхолдери, без `[rpc]` · web: вимагає САМЕ `CARBON_COIN_CONTRACT_ADDRESS` і судить формат ЛИШЕ її, вимагає Polygon-RPC (`[rpc]` на відсутній і на присутній-порожній), чистий щойно обидва є · job: усі три адреси presence+формат і `[rpc]` · обидва: колізія/testnet і без ключів; + пін «`web_process` дефолтиться на суворий бік»; стеля блоку записана з мутаційного прогону ×4, включно з мутантом, що перший раз сів не на той рядок); **приклади над ЖИВИМИ маніфестами** — `spec/deploy/web3_env_loudness_spec.rb` резолвить `role.env(host).clear` через `Kamal::Configuration` для ролей `coap`/`web` обох призначень (coap бутиться повз успадковані плейсхолдери · canopy оголошений `testnet` і не несе адрес-плейсхолдерів у web · production web відмовляє рівно на web-скоуплених плейсхолдерах), **`WEB3_CHAIN_ENV`-контекст** (testnet-слот на testnet-ендпоінтах чистий · mainnet-ендпоінт на testnet-слоті = violation · регресійний пін старого правила при невизначеній осі · нормалізація регістру/пробілів · нерозпізнане значення · інвертований Celo · зашитий polygon-mainnet-fallback armed/unarmed · address-вісь НЕ послаблена). Класифікаційний пін guard-sets — `spec/deploy/web3_env_loudness_spec.rb` (INF.12 behavior-half: кожен web3-ENV deploy-поверхні ∈ guard-set ∪ documented-LOUD ∪ documented-SOFT; нове ім'я = RED до свідомої класифікації) |
| **Інвокери** | `config/initializers/web3_network_guard.rb` (boot-time guard, див. нижче) |
| **Cross-ref** | [`05_01 §5`](05_01_Multichain_Architecture) (RPC/ENV-конфіг), [`06_04`](06_04_Secrets_Checklist) (ORACLE-ключі), [`00_07` — E.47](00_07_Action_Plan_Tracker). Розширює runtime E.47 Solana-guard на boot-time + EVM. |

#### Boot-time Web3 network guard (initializer)

| | |
|---|---|
| **Файл** | `config/initializers/web3_network_guard.rb` |
| **Що робить** | У `Rails.env.production?`/canopy АБО `WEB3_STRICT_MODE=true` (той самий gate, що IoTeX/Hadron) після `after_initialize` викликає `Security::Web3NetworkGuard.violations(ENV, signer_process: Sidekiq.server?, web_process: !Sidekiq.server? && !$PROGRAM_NAME.include?("coap_listener"))`; будь-яке порушення → raise `SecurityError` fail-closed ДО прийому трафіку. ⚠️ Другий kwarg тут — це рівно те, що ІНІЦІАЛІЗАТОР зобовʼязаний обчислити, бо гард процесу не бачить; форма `$PROGRAM_NAME` не вигадана, а позичена в `master_key_strength_check.rb`, який тим самим виразом звільняє coap від власної перевірки. 🔑 **Цей тригер — половина «загартований рантайм», і він свідомо НЕ отримав вісь середовища: стейджинг хоче його УВІМКНЕНИМ.** Питання «до якого чейну слот має право торкатись» — інша половина, оголошена в `WEB3_CHAIN_ENV` і присуджена всередині гарда (OPS.37). Читати `Rails.env` як відповідь на друге питання — та сама злитість, яку розщеплення й знімає. Повідомлення raise echo-їть **ПʼЯТЬ** координат (`slot` · `process` · `RAILS_ENV` · `WEB3_STRICT_MODE` · `WEB3_CHAIN_ENV`), бо `[chain]`-порушення без чейн-осі нечитабельне (вона є половиною твердження), а `[address] … is not set` нечитабельне без `process`: presence тепер скоуплена пер-змінною по трьох класах, тож наступний хід оператора залежить від того, ЯКИЙ контейнер відмовив. ⚠️ Число тут уже одного разу протухло тихо — рядок казав «ТРИ», коли код друкував чотири (`slot` додано [INF.27] і в цьому переліку не відбилось); тож звіряй його з самим `raise`, а не з памʼяттю. Presence-вимога **ключів** діє лише в signer-процесі (job) — відсутній ключ усе одно падає гучно на job-boot, ДО DeadSet; web/coap бутяться keyless by design. Presence **адрес** — інша вісь: див. картку гарда вище. У dev/test без strict-mode — вимкнений. Asset-build skip через `SECRET_KEY_BASE_DUMMY`. |
| **Bypass** | `SILKENNET_SKIP_WEB3_NETWORK_GUARD=1` — для one-off rescue-boot. Логується гучно, не може стати рутиною. |

### `Security::EncryptionKeyGuard` 🔐 [SEC.22]

| | |
|---|---|
| **Файл** | `app/services/security/encryption_key_guard.rb` |
| **Вхід** | `env` (Hash-подібний, типово `ENV`; інжектиться в тестах) |
| **Що робить** | Чистий content-judge ключів ActiveRecord Encryption (дзеркалить `WeakKeyDetector`/`Web3NetworkGuard`). Перевіряє три `ACTIVE_RECORD_ENCRYPTION_*` ENV (primary/deterministic/key_derivation_salt): blank → «not set», `< 32` символів → «too short», інакше `Security::WeakKeyDetector.detect` (known-vector/degenerate/placeholder). Ключі шифрують колонки `hardware_keys` (device AES/Lorenz-seed) та `users.otp_secret` (TOTP-seed). [SEC.22] Живуть у ENV, НЕ в `credentials.yml.enc` — інакше поглибили б runtime-залежність від `RAILS_MASTER_KEY`, яку SEC.22 розчиняє. Blank-ключ НЕ провалюється в plaintext: non-deterministic `encrypts` з nil-ключем raise-ить Configuration на першому encrypt/decrypt → провіженінг+telemetry-decrypt+MFA були б dead-on-first-use. |
| **Зовнішні виклики** | — (in-memory). |
| **Публічні методи** | `.violations(env = ENV) → Array<String>` (порожній = безпечно; префікс `[ar-encryption]`). |
| **Тест coverage** | `spec/services/security/encryption_key_guard_spec.rb` — clean env, missing/blank/too-short кожного ключа, WeakKeyDetector-reason surface, all-missing-at-once. |
| **Інвокери** | `config/initializers/active_record_encryption_keys_check.rb` (boot-time guard, див. нижче). |
| **Cross-ref** | [`06_04 §5.7`](06_04_Secrets_Checklist), [`00_07` — SEC.22](00_07_Action_Plan_Tracker). AR-encryption на `users.otp_secret` тримає TOTP-seed поза plaintext. |

#### Boot-time AR-encryption keys guard (initializer)

| | |
|---|---|
| **Файл** | `config/initializers/active_record_encryption_keys_check.rb` |
| **Що робить** | У `Rails.env.production?`/canopy після `after_initialize` викликає `Security::EncryptionKeyGuard.violations(ENV)`; будь-яке порушення → raise `SecurityError` fail-closed ДО прийому трафіку. **НЕ** process-scoped (на відміну від Web3NetworkGuard `signer_process:`): web (provisioning/m2m/MFA) і Sidekiq-воркери (telemetry-unpack/OTA/key-rotation) обидва декриптять AR-колонки — кожен процес, що бутить повний застосунок, потребує ключів (coap-демон лише enqueue-ить, але ключі вузькі per-column, не vault-key → uniform-перевірка простіша). У dev/test guard вимкнений (fixtures у `config/environments/{test,development}.rb`). Asset-build skip через `SECRET_KEY_BASE_DUMMY`. |
| **Bypass** | `SILKENNET_SKIP_AR_ENCRYPTION_KEYS_CHECK=1` — для one-off rescue-boot. Логується гучно, не може стати рутиною. |

### `SilkenNet::DidDerivation` [FW.54]

| | |
|---|---|
| **Файл** | `app/services/silken_net/did_derivation.rb` |
| **Що робить** | DID = f(96-біт UID) — Ruby-дзеркало firmware `did_derive.h` (murmur3-fmix32 ланцюгом по трьох словах STM32-UID; **біт-у-біт**, golden-вектори заморожені обабіч). `wire_did_from_uid_hex` парсить канонічний 24-hex UID-рядок (три %08X-слова у порядку регістрів). Два споживачі: фабричний провіженінг (SEC.3 — `TreeResolver`, host читає UID по SWD **ДО** прошивки → однопрохідне `Tree + HardwareKey + K_seed`) і польовий `ProvisioningController#register`. `DID==0` зарезервовано під Queen-Sentinel (нуль-хеш → SEED-константа). Колізію 32-біт ловить DB-unique на `trees.did` до поля. Канон механізму — [`03_01 §7`](03_01_Firmware_Lifecycle_and_DMA). |
| **Вихід** | DID-рядок (детермінований per-UID). |
| **Викликається з** | `FactoryFlashing::TreeResolver` / `FactoryFlashing::Session` (wrong-board guard) / `Api::V1::ProvisioningController#register` |

### `FactoryFlashing::*` — Factory Flashing Pipeline (SEC.3)

Internal-admin сервіси конвеєра прошивки/провіжинингу (Rake-driven, **поза** публічним REST API). **Цей реєстр — дім опису сервіс-об'єктів** (One-Home для «що робить кожен»). Security/threat-model контекст (2-Person Rule, гілки A/B, master-key handling) + impl/bench-статус — [`03_06 §5`](03_06_Factory_Flashing_and_Key_Provisioning); модель сесії — [`04_01` ProvisioningSession](04_01_Data_Models_and_Entities).

| Сервіс | Роль |
|--------|------|
| `FactoryFlashing::Session` | Orchestrator — `ActiveRecord::Base.transaction` (провіжен `HardwareKey` + audit з rollback разом); `PreflightError` для non-approved сесій; **[FW.17] re-provision дерева** (рядок `HardwareKey` уже є) = нова епоха ключа: KEYL = `K0_e`, K_seed поточним master (⚖️ 2026-09-29), у БД `epoch` + 1 · `key_version` 0 · старий ключ у grace до першого MIC новим; свіжий журнал Flash-KV (`FlashKvImage`) — на КОЖНОМУ провіжні дерева, першому теж (⚖️ 2026-09-29) — лише в живому прогоні, dry-run епоху лише планує ([`03_05 §3.8`](03_05_Hardware_Symmetric_Crypto_and_Security)); Королеви це не стосується — її re-flash і є доставкою ротованого KEYC; **[FW.54] wrong-board guard** — live-режим звіряє UID плати (preflight `-r32` → `UidReadout`) з `trees.silicon_uid_hex` ДО деривації/`-w32`, чужа плата → `WrongBoardError`; плату без паспорта (Королеву), що вже несе ключі, `-e` стирає лише за `REFLASH_ACK=<device_uid>` (preflight читає й перше слово стор. 124); dry-run pubkey голосу Королеви не чіпає; preflight-ключ тримається у `@master_key` і йде параметром у деривацію (SEC.3 DI); **[FW.2 (в)]** `cluster_broadcast_key` — деривує KEYB для ОБОХ типів і прокидає у `CommandBuilder`; після ЖИВОГО залиття Gateway закриває її Dual-Key Grace (`confirm_gateway_key_delivery!` — залитий поточний KEYC і є доставкою ротованого ключа; dry-run і Tree не чіпає) |
| `FactoryFlashing::TreeResolver` | [FW.54] one-pass UID→DID→Tree: create (`CLUSTER_ID`+`TREE_FAMILY_ID`) / re-flash (паспорт збігся) / bind (legacy) / DID-колізія → `CollisionError` (quarantine, [`03_01 §7`](03_01_Firmware_Lifecycle_and_DMA)); peaq НЕ enqueue'ить (offline-фабрика) |
| `FactoryFlashing::UidReadout` | [FW.54] толерантний парсер `-r32 0x1FFF7590`-виводу → три UID-слова / 24-hex (формат live-CLI = bench-confirm) |
| `FactoryFlashing::MasterKeySource` | Джерело master-ключа: `EnvAdapter` (з `Security::WeakKeyDetector`), `BitwardenAdapter` skeleton; fetched ключ живить HKDF через `Session` (не лише preflight-гейт) |
| `FactoryFlashing::CommandBuilder` | Емісія `STM32_Programmer_CLI` команд: `preflight_commands` (connect + UID-read, обидві гілки) + per гілка A/B (KEYL/LSED/KPUB/**KEYB** slots для Tree; **KEYL(=KEYB-значення)**/KEYC/EDSK для Gateway — FW.2 (в): до 2026-07-03 Gateway KEYL не писався взагалі → фабрична Королева цеглилась на boot; IWDG-заморозка у STOP2 [SEC.15] перед RDP; RDP level). Кожен рядок — окремий процес CLI з власним `-c`; ключі йдуть після стирання їхніх сторінок цілими doubleword'ами (WL: 64 біти + ECC лише по стертому); **[FW.17]** re-provision дерева додає журнал `FlashKvImage` і стирає обидві його сторінки (`erase_also`) |
| `FactoryFlashing::FlashKvImage` | [FW.17] образ журналу Flash-KV для кожного провіжну дерева — першого й повторного (⚖️ 2026-09-29): сторінка 122 = `SKV1`/`FINI` (seq 1) + записи `0x15` = `clusters.ota_version_hiwater` і `0x14` = 1 (якір FC, SEC.41), стор. 122–123 стираються обидві; дзеркало `firmware/common/flash_kv.{h,c}` із golden-піном обабіч (`flash_kv_image_spec` ⟷ `test_flash_kv.c`) |
| `FactoryFlashing::Executor` | Subprocess-запуск: dry-run за замовч.; `Open3.capture3` при `dry_run: false`, stop-on-first-fail; дані `-w32` (ключі) заступає лічильник слів і в друці dry-run, і в повідомленні помилки (його `Session` персистить у `error_message`), а 8-hex-слова в stderr CLI маскуються |
| `FactoryFlashing::SecureElementProvisioner` | Гілка B skeleton: `atcab_*` slot-writes + config/data-zone lock (raw key bytes scrubbed; rename → SE050 у SE050-MIGRATION) |
| `FactoryFlashing::AuditTrail` | `AuditLog(action:"factory_flash")` chain-hashed + `MaintenanceRecord(:installation)` |

---

## 💰 9. Домен: Фінансові Оракули (Finance Oracles)

**Сервісів у цьому домені немає — протокол курсу SCC не тримає.** Цінового читача в дереві нуль: ні DEX-quoter'а, ні governance-параметра fallback-ціни. Система міряє **кількість** (SCC + growth_points), а вартість множить сам споживач — дім питання «1 SCC = $Y» = [`00_04 §3`](00_04_Nature_as_a_Service_Contracts), єдиний доларовий якір у каноні = сценарна крива [`02_06 §7.3`](02_06_Unit_Economics_and_BOM) (вхід payback-моделі, **не** курс).

⛔ **Перш ніж заводити сюди сервіс — перевір, що замовник ціни РЕАЛЬНИЙ.** Ціна дешева на вигляд (DEX-quoter read + кеш) і дорога наслідками: вона одразу тягне governance-ключ, fallback-число, політику кешу й мітку «оракул мовчить», а на юридичному боці — активний secondary-market price-discovery як Howey-фактор ([`protocols/legal/securities_review.md`](protocols/legal/securities_review.md) F9). Номер §9 лишається живою адресою (§10–§13 цитуються з коду за номером — не перенумеровувати).

---

## 🌐 10. Домен: Мультичейн — Паралельні Рейки (Multi-chain)

### `Solana::MintingService`

| | |
|---|---|
| **Файл** | `app/services/solana/minting_service.rb` |
| **Вхід** | `telemetry_log` (TelemetryLog AR instance) |
| **Що робить** | USDC мікро-винагороди на Solana. **[MAINNET READY]** Guard: `verified_by_iotex?` + `oracle_status_fulfilled?` (enum method). **[BLOCKER-1]** `verify_oracle_balance!` — перевіряє баланс SOL оракула через `getBalance` RPC; raises при `< MIN_ORACLE_BALANCE_LAMPORTS` (0.05 SOL = 50M lamports). Розраховує `reward_lamports = 10_000 + (growth_points × 100)`, де `growth_points` — stored value [FW.29-PACK] 0..62 (wire 5-bit × 2 backend upscale). Діапазон: 10_000–16_200 lamports (0.01–0.0162 USDC). 4-крокова транзакція: `getLatestBlockhash` → бінарний SPL Token Transfer Message (compact-u16 + account keys + Ed25519-header) → Ed25519 підпис через `Ed25519Crypto::SigningService` (hex-keypair з `SOLANA_WALLET_KEYPAIR`) → `sendTransaction` (base64). ATA отримувача резолюється динамічно через `getTokenAccountsByOwner` RPC. `SOLANA_WALLET_KEYPAIR` (mandatory), `SOLANA_FEE_PAYER_PUBKEY`, `SOLANA_FEE_PAYER_TOKEN_ACCOUNT`, `SOLANA_USDC_MINT_ADDRESS` — обов'язкові ENV. **[E.61] Batch-режим:** при ненульовому `solana_batch_threshold_usdc` (SystemParameter) `mint_micro_reward!` лише акумулює винагороду per-wallet у Kredis (виплату робить `Solana::BatchPayoutService`); `batch_payout!` шле один `transferChecked` (idx 12, валідує mint+decimals). Поріг 0 → per-event (backward-compat). **[ARCH.51]** per-event теж idempotent (дзеркало batch): sign-first durable `:pending` intent (`record_event_intent!`) ДО broadcast → `mark_as_sent!`; на retry — per-telemetry reconcile (`unsettled_event_tx` на `chainlink_request_id` + `signature_status`: `:confirmed`→skip, `:not_found`→`manual_review`, `:processing`→skip) замість сліпого re-pay. Закрив broadcast↔DB crash-window double-pay (раніше єдиний broadcast-ПОТІМ-record money-path). Scale-обґрунтування — [`05_01 §1`](05_01_Multichain_Architecture). **[INF.22]** RPC fallback cascade: `execute_rpc_call` пробує `SOLANA_RPC_URL` → `SOLANA_RPC_URL_FALLBACK_1/2` по черзі при `Web3::HttpClient::RequestError` (timeout/429/conn); per-service circuit-breaker "Solana" (3 збої/60с). Порожні fallback → single-RPC (skip-clean). Solana ≠ EVM → НЕ `Web3::ResilientClient` (той обгортає `Eth::Client`); durable-захист (intent+reconcile ARCH.45/51) означає, що вичерпаний каскад лише затримує. |
| **Зовнішні виклики** | `Web3::HttpClient.post` → Solana RPC JSON API (`getLatestBlockhash`, `getTokenAccountsByOwner`, `sendTransaction`) |
| **Вихід** | `tx_signature` (String). Створює `BlockchainTransaction` зі статусом `:sent` (очікує `BlockchainConfirmationWorker`). |

### `Solana::BatchPayoutService` [E.61]

| | |
|---|---|
| **Файл** | `app/services/solana/batch_payout_service.rb` |
| **Вхід** | — (cron-driven через `SolanaBatchPayoutWorker`) |
| **Що робить** | Gas Optimizer для Solana мікро-винагород. Обходить акумульовані в Kredis гаманці (`solana_pending_payouts:<wallet_id>`) і виплачує тих, чия сума перетнула `solana_batch_threshold_usdc`, одним `transferChecked` ATA→ATA через `Solana::MintingService#batch_payout!`. Per-wallet `Kredis.lock`; ізоляція збоїв per-wallet; залишок зниклого гаманця скидається. Поріг 0 → no-op (власник виплат — per-event шлях). **[ARCH.45]** durable intent-marker (`:pending`→`:sent`, signature обчислено до broadcast) + `in_flight` guard: на наступному циклі `reconcile_in_flight` звіряє on-chain (`getSignatureStatuses`) замість сліпої повторної виплати; Kredis-settle **confirm-gated** (decrement лише після on-chain confirm, за сумою самої tx → concurrent надбавки виживають). Закриває double-pay crash-window. Scale-обґрунтування — [`05_01 §1`](05_01_Multichain_Architecture). |
| **Зовнішні виклики** | `Solana::MintingService#batch_payout!` → Solana RPC (`transferChecked`) |
| **Вихід** | — (side-effect: `BlockchainTransaction` `:sent` + Kredis decrement) |

### `Celo::CommunityRewardService`

| | |
|---|---|
| **Файл** | `app/services/celo/community_reward_service.rb` |
| **Вхід** | `cluster` (Cluster AR instance), `target_date` (Date) |
| **Що робить** | ReFi incentive: відправляє 5 cUSD організації якщо `stress_index <= 0.2` та немає fraud. ERC-20 `transfer` на Celo. ⚖️ [E.64 (Б), 2026-10-10] **Сьогодні на ПАУЗІ для всіх кластерів:** без прямого сигналу `stress_index` = `nil` на кожній добі, а гейт тримає виплату на `nil` — ратифікована ціна присуду, [`05_05 §7`](05_05_Slashing_and_Risk_Policy); оживає з першим прямим сигналом. **[SLASH-1, founder-ратифікація]** vm_error-день (софт-збій прошивки стресу не підвищує) СВІДОМО reward-eligible, коли стрес виміряно: «не карати жертву» нашого бага, сенсорна половина кадру жива, емісія захищена per-frame (vm_error → 0 GP), vm_error-маскування домінується фейк-homeostasis (DCI/attest-домен); хронічний vm_error = ops-тріаж (`firmware_fault`), не reward-стеля (пін-spec «stays eligible on a vm_error day»). **[ARCH.50]** Money-path-hardened (4-й ARCH.45 сиблінг): durable `:pending` intent ПЕРЕД broadcast + dedup на ЛОГІЧНИЙ `reward_date` (НЕ `created_at`) ВСЕРЕДИНІ Kredis-lock (закрив детермінований daily double-pay #0 + crash-window #1 + TOCTOU #2) + 2-case rescue (deterministic RpcError→`fail!` re-payable БЕЗ shared-breaker count #4; ambiguous nonce→`:pending`; transient→re-raise) + chain-prefix lock (`lock:web3:celo:oracle:`) + dedicated `ORACLE_CELO_PRIVATE_KEY` (fallback base); reconcile через `CeloConfirmationWorker` (revert→re-payable #3). **[BLOCKER-1]** `verify_oracle_balance!` — перевіряє баланс CELO оракула через `get_balance`; raises при `< MIN_ORACLE_BALANCE_WEI` (0.05 CELO). **[E.49]** RPC fallback cascade: `Web3::RpcConnectionPool.client_for("CELO_RPC_URL", fallback: DEFAULT_RPC_URL, fallback_env_keys: RPC_FALLBACK_ENV_KEYS)` де `RPC_FALLBACK_ENV_KEYS = %w[CELO_RPC_URL_FALLBACK_1 CELO_RPC_URL_FALLBACK_2]`. При наявності щонайменше двох заповнених URL'ів повертається `Web3::ResilientClient` з circuit breaker (3 збої / 60с cooldown) — автоматичний failover при HTTP 429 / `Net::ReadTimeout` / `Errno::ECONNREFUSED`. Якщо fallback ENV порожні — поведінка без змін (одиночний `Eth::Client`). |
| **Зовнішні виклики** | Celo RPC (`CELO_RPC_URL` + опц. fallback ENVs), `Web3::RpcConnectionPool`, `Web3::WeiConverter` |
| **Вихід** | `tx_hash`/`nil`. **[ARCH.50]** Створює `:pending` `BlockchainTransaction` (`reward_date`-keyed, sourceable: cluster) ПЕРЕД broadcast; `mark_as_sent!` після; `CeloConfirmationWorker` дорезолвить `:confirmed`/`:reverted→:failed`(re-payable). |

### `Polygon::HadronComplianceService`

| | |
|---|---|
| **Файл** | `app/services/polygon/hadron_compliance_service.rb` |
| **Вхід** | `wallet` (для `verify_wallet!`) або `naas_contract` (для `register_asset!`) |
| **Що робить** | **KYC**: пише `hadron_kyc_status` за відповіддю зовнішнього identity-провайдера. **RWA**: реєструє лісову ділянку як Real World Asset (ERC-3643). **[BLOCKER-04]** raise `ComplianceError` при відсутності ключа, якщо `WEB3_STRICT_MODE=true` **АБО** `Rails.env.production?` — belt-and-suspenders [INF.11]: у проді simulation вимкнена **незалежно від прапорця**, тож «зняти прапорець, щоб розблокувати» не працює за побудовою. Поза цим — simulation fallback для dev/test. ⚫ **[ARCH.118] Адресата не існує** (`api.hadron.polygon.technology` без DNS, перевимір 2026-09-04): цей сервіс — ЄДИНИЙ рантайм-писач `approved`, тож у проді статус лишається `pending` назавжди і mint-гейт скіпає бенефіціара мовчки → [`05_01 §6`](05_01_Multichain_Architecture) · [`00_07`](00_07_Action_Plan_Tracker) `BIZ.20` |
| **Активація** | ⚖️ **[ARCH.119, 2026-09-04] ДВІ ОСІ, один дім — класові предикати сервісу.** `configured?` = чи є РЕАЛЬНИЙ провайдер (ключ); `simulation_allowed?` = чи легальна заглушка (**НЕ** `production` і **НЕ** `WEB3_STRICT_MODE`); `verification_reachable?` = `configured? \|\| simulation_allowed?`, тобто чи виклик здатен ЗАВЕРШИТИСЬ хоч якось. **Гейт enqueue читає ТРЕТІЙ** — і це не переказ прецеденту IoTeX, а його поправка: там несконфігурована нога рейзить, тут поза `production` вона **фейково апрувить**, тож гейт на `configured?` перевернув би dev/test із «мінт працює» на «мінт тихо скіпає». Дві осі розводять це за побудовою: dev-заглушка лишається живою, а в проді без ключа джоба просто не ставиться в чергу замість того, щоб пройти `retry: 5` у Dead Set |
| **Зовнішні виклики** | `Web3::HttpClient.post` → `HADRON_API_URL/identity/kyc/verify` або `HADRON_API_URL/assets/rwa/register` |
| **Вихід** | `verify_wallet! → "approved"/"rejected"`. `register_asset! → asset_id (String)`. |

### `Treasury::MonitorService`

| | |
|---|---|
| **Файл** | `app/services/treasury/monitor_service.rb` |
| **Вхід** | — (no args) |
| **Що робить** | Централізований моніторинг газ-балансів **Oracle-підписантів грошового шляху** per-wallet (`WALLETS`, один гаманець = один запис — INF.22 key-спліт): required-набір polygon/minter + polygon/slasher + solana/fee_payer + celo/rewards (гаманець тижневого якоря знімає `EthereumAnchorSamplerWorker`, не цей сервіс), плюс **activation-gated aux** polygon/{etherisc,puro} — відсутній ENV-ключ = запис пропускається (без gauge/алерту), інжект ключа = авто-моніторинг без код-зміни. **[INF.22]** Пороги читаються через `SystemParameter.current` (param_key per-wallet: `oracle_min_balance_{matic,matic_slasher,sol,celo}` + aux `oracle_min_balance_matic_{etherisc,puro}`, 24h-кеш — без DB-хіту на цикл) і governance-aware (оновлювані через `ProtocolParameters.sol` → `Governance::ParameterSyncWorker`); значення в коді = DEFAULT-fallback, не зафіксовані константи (MATIC/SOL/CELO 0.05). Для EVM-мереж: `Eth::Key` → `client.get_balance`. Для Solana: `Web3::HttpClient.post` → `getBalance` RPC. `RPC_TIMEOUT = 10с` на кожен гаманець. Результат: масив Hash з `{ network, signer, currency, balance_raw, balance_human, ratio, status (:healthy/:critical/:error) }`. |
| **Зовнішні виклики** | `Web3::RpcConnectionPool.client_for` (Polygon, Celo), `Web3::HttpClient.post` (Solana RPC) |
| **Prometheus** | `ORACLE_BALANCE` (gauge per network+signer), `ORACLE_BALANCE_RATIO` (gauge per network+signer, < 1.0 = critical), `TREASURY_CHECK_ERRORS_TOTAL` (counter per network/signer/error_type) |
| **Side Effects** | `EwsAlert.oracle_balance_low!` (дім алерту й дедупу — модель) при balance < threshold — **дедуп по ПАРІ (мережа, підписант)** [ARCH.82]: без нього порожній гаманець давав рядок щоцикла, а крон ходить `*/15`. Ключ саме пара, не `message_key`: гаманці порожніють незалежно, тож спільний ключ ховав би аварії сусідів. 🔴 Закриває алерт лише ВИМІРЯНЕ одужання (`:healthy`): збій читання балансу (`:error`) тривоги не гасить. **[G1/G2]** Той самий 15-хв прохід семплить money-path gauges (`BLOCKCHAIN_MANUAL_REVIEW_DEPTH` / `LIMBO_LOCKED` / `CHAIN_AUDIT_DELTA`). **[ARCH.62]** `detect_mint_volume_anomaly!`: gauge `MINT_VOLUME_WINDOW_SCC` (rolling-1h per token_type, partition-pruned) vs `:mint_volume_hourly_max_scc` (inert 0=off; gauge живий завжди) → **dedup'нутий** `system_fault`-алерт (один активний на token_type) + per-token Kredis circuit-trip (`mint:circuit_broken:<token>`, TTL 1h) за `:mint_circuit_breaker_enabled`. 🔴 **[ARCH.82] Обидва роди алертів цей же прохід і ЗАКРИВАЄ** (`resolve_recovered_balance_alerts!` · `resolve_mint_volume_alert!`) — обовʼязково, бо рядок безкластерний і людського шляху до нього не існує (механіка + стелі → [`04_01 §7`](04_01_Data_Models_and_Entities)). Асиметрія, яку це прибрало, була ТУТ: circuit-trip має TTL і сам відпускається, а алерт про той самий сплеск не відпускався ніколи. Порядок у `perform` навмисний — спершу підняти нові, тоді зняти одужалі |
| **Вихід** | `Array<Hash>` — звіт per-wallet (required-набір + активовані aux) |

### `Treasury::MintBatchCollectorService`

| | |
|---|---|
| **Файл** | `app/services/treasury/mint_batch_collector_service.rb` |
| **Вхід** | — (no args) |
| **Що робить** | **[NEW]** Sidekiq-level агрегація pending `BlockchainTransaction` записів для оптимізації газу. Збирає `status: :pending, blockchain_network: "evm"`, групує за `token_type` (SCC/SFC), розділяє на urgent (старше `MAX_PENDING_AGE_MINUTES=30хв` — відправляє негайно) та standard (чекає `MIN_BATCH_SIZE=5`). Делегує `BlockchainMintingService.call_batch(ids)` пакетами по `OPTIMAL_BATCH_SIZE=100` (= `MAX_BATCH_SIZE`, контракт-cap; дім [`05_03`](05_03_Tokenomics_SCC_and_SFC)). Gas savings: `batchMint(100) ≈ 30-40%` дешевше ніж `100 × mint()`. Працює паралельно з `MintCarbonCoinWorker` (oracle-driven immediate). `MAX_TRANSACTIONS_PER_RUN = 1000`. |
| **Зовнішні виклики** | `BlockchainMintingService.call_batch` |
| **Вихід** | `nil`. Side effect: транзакції відправлені пакетами. |

### `Ethereum::StateAnchorService`

| | |
|---|---|
| **Файл** | `app/services/ethereum/state_anchor_service.rb` |
| **Вхід** | — (no args) |
| **Що робить** | Тижневий SHA-256 state root → Ethereum L1 з повним аудит-трейлом. **[BLOCKER-2]** Перед TX створює `EthereumAnchor` запис (status: `pending`) для crash recovery. **[BLOCKER-3]** Gas management: `DEFAULT_GAS_LIMIT=100_000` (перекривається `ETHEREUM_GAS_LIMIT`) — і ЛИШЕ він. ⊕ **[ARCH.62, 2026-08-28]** fee-константи звідси ЗНЯТО разом із присвоєнням: `ETHEREUM_MAX_FEE_GWEI`/`ETHEREUM_PRIORITY_FEE_GWEI` (100/2) читає тепер `Web3::FeePolicy`, яка накладається на МІСЦІ НАРОДЖЕННЯ клієнта (`RpcConnectionPool#build_client`) і перед КОЖНИМ підписом (`KeySigner#transact` → `refresh_fee!`) — див. рядок `Web3::FeePolicy` вище; для L1 обидва накладання дають ті самі ENV-числа, тож якір незмінний і зайвого RPC не платить. `gas_limit` лишився тут свідомо: він властивість ЦЬОГО виклику (~45k на `storeStateRoot`), а не мережі. **[BLOCKER-4]** Inline guard: перевіряє ETH-баланс wallet (`DEFAULT_MIN_ANCHOR_BALANCE_ETH = 0.01 ETH`, governance-aware через `SystemParameter(:oracle_min_balance_eth)`) перед TX; при недостатньому балансі — `EthereumAnchor.status = failed` + raise. **[BLOCKER-6]** `generate_state_root` обгорнуто в `transaction(isolation: :repeatable_read)` (SNAPSHOT ISOLATION) і повертає `{ state_root, active_tree_count, chain_hash, anchored_at, window_from, window_to, leaf_count, subtree_roots, root_version }` — компоненти зберігаються в `EthereumAnchor` для незалежної верифікації через `EthereumAnchor#verify_state_root`. leaf0: `SHA256("#{active_tree_count}\|#{chain_hash}\|#{anchored_at.iso8601}")`; грошових сум у ньому немає [DOC-T.131]. `active_tree_count` (`Tree.active.count`) — метрика покриття екосистеми [E.54]: різка зміна без audit events є сигналом маніпуляції. **[DOUBLE-ANCHOR GUARD]** Перед створенням нового state_root перевіряє `EthereumAnchor.in_flight` (status `:pending` або `:sent` за останній тиждень): якщо знайдено `:sent` — повертає його без re-send (TX може бути в мемпулі); якщо `:pending` — продовжує з тим самим state_root для crash-recovery. На `Net::ReadTimeout`/`Net::OpenTimeout`/`IOError` зберігає status `:pending` (TX may be in-flight) — наступний ретрай резюмує цей самий anchor. Після успішної TX — `anchor.update!(status: :sent, tx_hash:)` + enqueue `EthereumAnchorConfirmationWorker` (**[ARCH.66]** — поллер доводить `:sent`→`:confirmed`/`:failed`/`:manual_review`; дім lifecycle [`05_04 §5.1`](05_04_Ethereum_L1_State_Anchor)). **[ARCH.66 companion]** nonce персиститься у `ethereum_anchors.nonce` **перед** `transact` → resume ре-броадкастить same-nonce (не N+1); node-rejection `nonce too low`/`already known` на resume → `escalate_pending_ambiguous!`(`:manual_review`, tx_hash lost), не `:pending`-orphan. |
| **Зовнішні виклики** | Ethereum Mainnet RPC (`ALCHEMY_ETHEREUM_RPC_URL`), `StateRootAnchor` contract (`storeStateRoot(bytes32)`) |
| **Вихід** | `EthereumAnchor` (AR instance). Raises при недостатньому балансі, timeout або connection error. |

### `Filecoin::ArchiveService`

| | |
|---|---|
| **Файл** | `app/services/filecoin/archive_service.rb` |
| **Вхід** | `audit_log` (AuditLog AR instance) |
| **Що робить** | Архівує AuditLog до IPFS/Filecoin через Pinata API. Payload: chain_hash, metadata, добове зведення `AiInsight` кластерів організації. 🔒 **[SEC.18, DPIA M6] Вміст `metadata` має ОГОЛОШЕНУ стелю:** ключ поза `AuditLog::ARCHIVED_METADATA_KEYS` у пін не їде — `UndeclaredMetadataError`, бо запінене не відкликається. Відмова гучна свідомо: тихий стрип змінив би сам доказ, а `archive_requested_at` лишається, тож `FilecoinReconcileWorker` підбирає й стан видно в `FILECOIN_REPIN_TOTAL`. ⚠️ Судяться КЛЮЧІ, ніколи ЗНАЧЕННЯ — дім переліку [`04_01 §11`](04_01_Data_Models_and_Entities). 🔒 **Другий вільнотекстовий канал того самого піна закрито 2026-08-27 ІНШИМ ліком:** `telemetry_summary` не є `metadata`, тож під стелю вище не підпадає за побудовою — і `AiInsight#summary` знято з піна зовсім, бо інтерполював `cluster.name` (вільний рядок людини). Магнітуда, що жила лише в реченні, піднята в структуру (`reasoning.fraud_trees`); проза лишається в БД і на екрані. Ідемпотентний: `return if ipfs_cid.present?`. Клас-метод `self.pin_json!(content, name:, keyvalues:)` [E.60] = One-Home Pinata-виклик — юзають audit-шлях (цей сервіс) і `TelemetryArchiveBatchWorker` (телеметрія-батч-пін). ⚡ **[ARCH.57] Глобальний ланцюг НЕ несе зведення:** `audit_logs.organization_id` легально `nil` («подія платформи», [`04_01 §7`](04_01_Data_Models_and_Entities)), а `where(organization_id: nil)` — це `IS NULL`, тобто ФІЛЬТР, що ЗБІГАЄТЬСЯ з org-less кластерами, не порожня множина; тому `build_telemetry_summary` оголошує стан явно (`return nil`), а не покладається на те, що таких кластерів сьогодні нуль. Правило-дім те саме, що на policy-поверхнях — `ApplicationPolicy#no_acting_organization?` [UI.7]. Ціна саме тут: артефакт іде в IPFS **як доказ**. |
| **Зовнішні виклики** | `Web3::HttpClient.post` → `FILECOIN_PINNING_API_URL` (Pinata) |
| **Вихід** | `cid` (String). Оновлює `audit_log.ipfs_cid`. |

### `Filecoin::VerificationService`

| | |
|---|---|
| **Файл** | `app/services/filecoin/verification_service.rb` |
| **Вхід** | `audit_log` (AuditLog AR instance) |
| **Що робить** | Верифікує цілісність: завантажує JSON з IPFS за `ipfs_cid`, порівнює `chain_hash` з локальним. |
| **Зовнішні виклики** | `Web3::HttpClient.get` → `FILECOIN_GATEWAY_URL/{cid}` |
| **Вихід** | `{ verified: Boolean, cid:, chain_hash: }` або `{ verified: false, local_hash:, remote_hash: }`. |

### `TheGraph::QueryService`

| | |
|---|---|
| **Файл** | `app/services/the_graph/query_service.rb` |
| **Вхід** | — (no args, class instance methods) |
| **Що робить** | GraphQL запити до The Graph subgraph (Polygon). `fetch_total_carbon_minted` — сума `carbonMintEvents.amount`. `fetch_protocol_financials` — `totalMinted`, `totalBurned` (премії — off-chain USDC з БД, `NaasContract.total_insurance_premiums`, не subgraph). |
| **Зовнішні виклики** | `Web3::HttpClient.post` → `the_graph_api_url` |
| **Активація** | **ACTIVATION-GATED [ARCH.119]** — `configured?` (`THE_GRAPH_API_URL`, ENV-first) є одним домом «чи нога жива»; гейт стоїть у ОБОХ контролерних сайтах, **усередині** `Rails.cache.fetch`. ⚠️ Підстава розміщення виміряна: виняток у блоці `fetch` **не кешується взагалі**, тож несконфігурована нога рейзила на КОЖЕН запит — гейт, що повертає значення, дає деградації ту саму 5-хв стелю, що й успіху. ⛔ Outbox/ре-арм сюди не переносити (⊥ peaq/Filecoin): read-only шлях відновлювати нема чого |
| **Вихід** | `fetch_total_carbon_minted → Integer`. `fetch_protocol_financials → { total_minted:, total_burned: }`. ⚠️ Форми фолбеку в двох споживачів РІЗНІ й «симетричним ліком» не є: дашборд — скаляр `nil` (`global_onchain_carbon`), звіт — три ключі `NETWORK_EMISSION_DEFAULTS`. |

### `Dclimate::VerificationService`

| | |
|---|---|
| **Файл** | `app/services/dclimate/verification_service.rb` |
| **Вхід** | `alert` (EwsAlert AR instance) |
| **Що робить** | **[MAINNET READY — код, НЕ канал]** ⚫ **[ARCH.118] Бази `api.dclimate.net` більше не існує як «однієї dClimate-wide»** (виміряно 2026-09-02, перевимір 09-04: CNAME → `alpha.marketplace.dclimate.net` → Vercel, `A` резолвляться, TLS **не** встановлюється). 🔴 **І це редакція 09-04, спростована 09-05: чинної адреси вендор дати НЕ МОЖЕ** — його альфу знято з експлуатації трьома незалежними ногами (subgraph hosted-service вимкнено 2024 · `ceramic.dclimate.net` не резолвиться · chain-провайдер не піднімається), а нотаризації ми з тієї інтеграції не отримували НІКОЛИ: `dclimate_ref` генерується цілком у нас. ⚖️ **Вендора зрізано founder'ом 2026-09-05**, тож «звернутись у канал» більше не хід — [`00_07`](00_07_Action_Plan_Tracker) `S3.2`. **Активація:** `Dclimate::VerificationService.configured?` fail-closed — обидва значення мусять бути задані ЯВНО (дефолт `DCLIMATE_BASE_URL` вказує на мертвий хост, тож `.presence` стверджував би готовність); гейт стоїть на ДВОХ боках — `EwsAlert#schedule_satellite_verification!` не ставить у чергу, і воркер тихо виходить. Тобто мітка стверджує готовність КОДУ й нічого не стверджує про досяжність каналу; читати її як «інтеграція працює» = приписати нам свідчення, якого немає. Супутникова верифікація EWS-алертів через dClimate FIRMS API (NASA Near Real-Time Global Active Fire, VIIRS 375 м). HTTP GET до `DCLIMATE_BASE_URL/v4/geo/grid-history/{FIRMS_DATASET}` з координатами дерева та часовим вікном ±1 день. Інтерпретація: FRP ≥ 10 МВт + confidence ≥ 50% → `:fire_confirmed`; ясне небо без аномалій → `:clear_sky_no_fire`; cloud_cover > 70% або відсутні дані → `:obscured_by_clouds`. Підтримує обидва формати відповіді: `{"data": [...]}` (JSON array) та GeoJSON `{"features": [...]}`. VIIRS string confidence (`high/nominal/low`) конвертується у числові значення. Мережеві збої (`Web3::HttpClient::RequestError`) → безпечний fallback до `:obscured_by_clouds`. Авторизація Bearer через `Rails.credentials.dclimate.api_key`. `generate_dclimate_ref` несе для аудит-трейлу метадані супутника **і ВІКНО запиту** — 🔭 [ARCH.111] вибірка мусить бути В ЗАПИСІ, а не лише в коді: оголошена константа стереже наступного програміста, а аудиторові, який тримає в руках `rejected_fraud`, вона не каже нічого («вогню немає» — а за яку добу питали?). **[INS.1] Peril-gate (вхід):** сервіс адьюдикує ЛИШЕ `fire_detected`-алерти (FIRMS = fire-супутник). Не-пожежний вхід (посуха; також `chainsaw_detected` — [SLASH-1], не страховий) → `escalate_non_fire_to_field_audit!` (`satellite_status: :inconclusive` + Field-Audit note, БЕЗ FIRMS-запиту, НІКОЛИ `rejected_fraud`/slashing — fire-двигун не адьюдикує не-пожежу; Кат-C §5, реальний drought-оракул → [`00_07` INS.1](00_07_Action_Plan_Tracker)). **3 результати (лише fire) — severity-aware:** `fire_confirmed` → InsurancePayoutWorker; `clear_sky_no_fire` → BurnCarbonTokensWorker (Slashing за фрод); `obscured_by_clouds` — **гілкується за `EwsAlert#severity`** ([E.41] ✅ shipped 2026-07-03): для `:critical` → **`escalate_obscured_critical_fire!`** — негайний Field-Audit (`satellite_status: :inconclusive`, HOLD-ить InsurancePayoutWorker, людський/DAO-вердикт; дзеркало non-fire `escalate_non_fire_to_field_audit!`/INS.1) замість 48h orbital retry (life-safety — тривога вже пішла окремо, edge panic-TX + backend alert; ⛔ дрон-bounty як Резервний Оракул — **won't-do**, підстава в [`00_07`](00_07_Action_Plan_Tracker) E.20); для `:low`/`:medium` → raise `OrbitalLagError` (Sidekiq retry, 15 спроб ≈ 35.5 год, `sidekiq_retries_exhausted` → `satellite_status: :inconclusive` для DAO audit). Implementation gap закрито: обидві гілки ескалації створюють **справжній** `EwsAlert(:field_audit)` (cluster-scoped), а не лише міняють `satellite_status` — доти повістки не існувало, і «ескалація» тільки спиняла виплату. |
| **Зовнішні виклики** | `Web3::HttpClient.get` → dClimate FIRMS API (`DCLIMATE_BASE_URL`). `InsurancePayoutWorker.perform_async` або `BurnCarbonTokensWorker.perform_async`. |
| **Вихід** | `nil`. Side effects: оновлює `alert.satellite_status` та `alert.dclimate_ref`, тригерує воркери. |

> **[E.66] Toucan-prune:** `Toucan::BridgeService` + `ToucanBridgeWorker` + `Wallet#lock_for_toucan_bridge!`/`finalize_spend!`/`toucan_bridged_balance` видалено — flow був DEAD (0 enqueue-callerів), failure-path мав money-integrity діру (без `sidekiq_retries_exhausted`, несиметричний rollback, in-flight `locked > balance` вікно). SCC→TCO2 expansion воскресає з git ЛИШЕ під нову підставу — ⛔ **не «при E.20-go»: та подія ⚫ won't-do ⚖️ 2026-08-24 і не настане** — і тоді ж обов'язкові симетричний rollback + інваріант `locked ≤ balance` (гейт зафіксовано в git-історії E.66).

---

## ⚙️ 11. Реєстр Воркерів (Workers Registry)

### Пріоритети черг (10 рівнів, строге дотримання)

| Черга | Порядок (Strict) | Призначення |
|-------|-----------------|-------------|
| `uplink` | 1 (найвищий) | Вхідна телеметрія |
| `alerts` | 2 | EWS тривоги, супутникова верифікація, **лист про critical-тривогу** (`AlertMailer`) |
| `critical` | 3 | Slashing, страхові виплати, реанімація екосистеми |
| `downlink` | 4 | команди актуаторів |
| `default` | 5 | Агрегація, перевірка контрактів, **усі ActiveJob-джоби** (Turbo-броадкасти · ActiveStorage · `PasswordMailer`) |
| `web3_critical` | 6 | Blockchain confirmation, мінтинг, IoTeX, Chainlink |
| `web3` | 7 | peaq DID, Celo, Solana, Puro.earth |
| `web3_low` | 8 | Ethereum L1, Hadron, Governance Parameter Sync |
| `web3_emission` | 9 | Голова мінт-DAG: `TokenomicsEvaluator` → `EvaluateTreeBatch` (`lock_and_mint!`) + зонд `MintStallProbe` — найнижча черга грошового процесу (ARCH.59, ⚖️ 2026-11-04 — межа й підстава в [`06_08 §2.5`](06_08_Resilience_and_Failover_Policy)) |
| `low` | 10 (найнижчий) | Аудит, Filecoin |

> **Примітка:** Sidekiq `:strict: true` дренує черги послідовно згори-донизу. Числа — порядок дренування, не ваги.

> ⚖️ **Чергу ActiveJob-джоби обираємо МИ, а не дефолт гема** [ARCH.60/ARCH.52, 2026-08-23]. Наші воркери оголошують чергу самі (`sidekiq_options queue:`), тож правило «не міняй чергу без обґрунтування» ([`CLAUDE.md §5`](../CLAUDE.md)) їх стереже. **ActiveJob-джоби приходять із гемів БЕЗ `queue_as`** — і тоді `ActiveJob::Base.default_queue_name` мовчки кладе їх у `default`(5), тобто позаду `downlink`(4). Вимір 2026-08-23 дав **чотирнадцять** ActiveJob-нащадків, і всі чотирнадцять сиділи там, жодного ми не обирали. 🔴 **Найдорожчий наслідок — розрив ланцюга на останньому кроці:** `AlertNotificationWorker` судить про критичність у `alerts`(2), фан-аут оперативних каналів (`SingleNotificationWorker`) теж `alerts`(2), а **єдиний формальний лист** до `billing_email` падав у `default`(5) — за чанками OTA-кампанії. Тобто пріоритет несла ухвала, а не доставка. **Присуд — довговічний канал несе пріоритет своєї події, ефемерний ні:** `AlertMailer.deliver_later_queue_name = :alerts` (обсяг — одна відправка на алерт, не N на стейкхолдерів, тож тиску на `critical`(3) немає); `PasswordMailer` лишається `default` СВІДОМО (UX, не безпека — над слешинг не піднімаємо); Turbo-редрави лишаються `default` СВІДОМО (застарілий екран оборотний перезавантаженням, а підняття перемальовки над `downlink`(4) поставило б її попереду наказу актуатору). ⚠️ **Оголошена стеля:** це призначення, а не виживання під насиченням — при безперервному `uplink`(1) strict не дренує нічого нижчого, і лік того класу інший і вже ратифікований ([`06_08 §2.5`](06_08_Resilience_and_Failover_Policy) — виділений процес). Тут закрито реалістичніший випадок: backlog `downlink`. 🔑 **Але звірка з тією топологією дала СИЛЬНІШИЙ наслідок, ніж «впорядкували чергу» (свіп 2026-08-23):** money-path процес §2.5 бере саме `critical, web3_critical, web3, **alerts**`, тож переведення листа в `alerts` переносить його через МАЙБУТНЮ МЕЖУ ПРОЦЕСІВ — після flip'у він стає недосяжним для firehose взагалі, а не лише впорядкованим усередині одного процесу. ⚠️ Дзеркало того ж факту: `PasswordMailer` і Turbo-редрави лишаються на `default`, тобто після flip'у їдуть intake-процесом разом із firehose — це **прийнята ціна** присуду «ефемерний канал пріоритету не несе», а не недогляд. 🔑 Носій — `spec/quality/activejob_queue_declaration_spec.rb`: реєстр «клас → оголошена черга», де новий нащадок валить приклад, доки чергу не ОБЕРУТЬ; окрема вісь ловить найгостріший режим відмови — оголошену чергу, якої немає в `config/sidekiq.yml` (її не слухає жоден процес, тож джоби осідають у Redis назавжди й мовчки — саме туди веде наївне «дати пошті власну чергу `mailers`», бо це і є framework-дефолт `ActionMailer::Base`). ⊕ **Чесний негатив, вартий рядка:** три з чотирнадцяти — `SolidCable::TrimJob` (кличеться `perform_now` інлайн у listener-адаптері) · `SolidCache::ExpiryJob` (`expiry_method` за замовчуванням `:thread`) · `Sentry::SendEventJob` (нуль викликачів у гемі — Sentry шле власним пулом тредів) — **ActiveJob-пускача не мають узагалі**, тож їхнє «голодування» уявне; записано, щоб наступний прохід не лікував фантом.

> ⛔ **DOC.8 — Cleanup constraint (TelemetryLog):** рядкового cleanup-воркера над `telemetry_logs` **не існує, і це присуд** (⚖️ 2026-08-21, [`00_07`](00_07_Action_Plan_Tracker) ARCH.59) — ретеншн робить ВИКЛЮЧНО дроп місячних партицій; носій заборони — `spec/quality/telemetry_retention_home_spec.rb`. Повний розбір інваріанта, який при цьому змінив адресата (дроп партиції не вміє виключати `oracle_status = 'dispatched'`, тож питання стало ШИРИНОЮ вікна й переїхало до механізму дропу), — дім [`04_01 §11`](04_01_Data_Models_and_Entities). Cross-ref: [`04_01` — TelemetryLog model warning](04_01_Data_Models_and_Entities#telemetrylog--сирий-пакет-телеметрії).

> 🔴 **Конвенція reconcile/sweeper-воркерів: НУЛЬ дій ≠ нічого не сталося** [PERF.1, 2026-08-18]. Воркер, що ітерує кандидатів і рахує ФАКТИЧНІ дії (`escalated`/`re_armed`), мусить розрізняти ДВА різні світи: «дивитись не було на що» (порожня вибірка → `return`, тиша) ⊥ «дивились на N і жоден не подіяв» (reload-гард пропустив усю вибірку → `Rails.logger.info "Розглянуто N…"`). Друге — саме той стан, який оператор мусить бачити: він настає, коли підозрілих рядків НАЙБІЛЬШЕ, а форма `return unless <лічильник>.positive?` робить воркер повністю німим саме там. Рівень `info`, не `warn` — це спостереження про здоровий тракт, не інцидент. **Дискримінатор перед тим, як застосовувати правило до чергового воркера: чи має цей мовчун ІНШИЙ спостережний канал** — `HadronKycReverifyWorker` свідомо лишається без ліхтаря, бо безумовно б'є `HADRON_KYC_PENDING_DEPTH.set(depth)`, тож його тиша не є сліпотою. Носії — по два приклади на воркер (голос на нульовій дії ⊥ тиша на порожній вибірці).

> ⚠️ **DOC-R.10 — Sidekiq Pro shims active (Phase 7 deferred upgrade):** Кодова база викликає `Sidekiq::Batch`, `Sidekiq::Limiter`, `expires_in:`, але ліцензований гем `sidekiq-pro` поки що **не в Gemfile**. `config/initializers/sidekiq_pro.rb` надає no-op shim-и щоб тести й dev-середовище не падали — у production це означає що `on(:success)` колбеки **не спрацьовують**, rate-limiter `web3_rpc 50/sec` **не діє**, а `expires_in: 5.minutes` на uplink-задачах **не TTL-ить** stale jobs. Перед billion-tree запуском треба:
> 1. Додати `gem "sidekiq-pro", "~> 8.1"` (потребує license token у `BUNDLE_GEMS__CONTRIBSYS__COM`). 🔴 **Цей крок НЕ нейтральний — він озброює `expires_in`, і на uplink це ТИХА ВТРАТА БАЛІВ** [ARCH.59, виміряно 2026-08-21]. `UnpackTelemetryWorker` веде до `TelemetryUnpackerService` → `tree.wallet.credit_telemetry!(weighted_points)`, тобто відкинутий пакет — це незараховані `growth_points`, а не «зекономлений CPU», як стверджує коментар над самою опцією. Гірше того, [Pro-документація](https://github.com/sidekiq/sidekiq/wiki/Pro-Expiring-Jobs) прямо каже, що протухла джоба **відкидається без виконання**, а в межах батчу **рахується як success** — тож ані retry, ані DeadSet, ані батч-колбек сліду не лишать (self-masking). **Перед покупкою ліцензії ухвали долю `expires_in` на обох uplink-воркерах окремим присудом**; на alerts-парі вісь уже знято семантичним гардом `status_active?` (картки нижче), тож там опція лишається декоративною, а не несучою.
> ⛔ **Форма «зробити шим `expires_in` чинним власним middleware» відкинута ще на плані** [ARCH.59, ⚖️ 2026-08-21]. Вона озброїла б ОБИДВА uplink-сайти однаково — тобто внесла б рівно той дефект, від якого лікує: присуди на них **протилежні за побудовою**. `UnpackTelemetryWorker` веде до `Wallet#credit_telemetry!` (дроп = незараховані бали), а `GatewayTelemetryWorker` штампує `last_seen_at` (дроп = лік брехні, що сліпить dead-man switch). Спільного enforcement-шару в цієї опції бути не може.
> 
> ⚠️ **`unique_for` — платний апгрейд БЕЗ власника, а не тиха дірка** [ARCH.59]. Exactly-once на money-path тримають `with_lock` + status-гарди в переходах моделі, а не цей шим — сказано коментарем у `ethereum_anchor_confirmation_worker.rb`. Живий перелік деклараторів бери **рекурсивним** грепом по `app/workers/` (`sidekiq_options.*unique_for`): неглибокий не бачить `app/workers/governance/`.
> 2. Видалити shim і замість нього у `sidekiq_pro.rb` зробити `raise "sidekiq-pro required" unless defined?(Sidekiq::Pro)`. ⚠️ **Форма кроку покриває не все, що обіцяє:** шимляться лише `Sidekiq::Batch` і `Sidekiq::Limiter` (класи), а `expires_in` — **опція `sidekiq_options`**, тож шима для неї не існує й `raise ... unless defined?` її не бачить за побудовою. Шапка `sidekiq_pro.rb` перелічує її поруч із `Batch`, і саме це читається як «покрито».
> 🔴 **ПЕРИМЕТР «колбеки не спрацьовують» виміряно поіменно 2026-08-21 [ARCH.59], і він РОЗПАДАЄТЬСЯ НАВПІЛ — саме тому загальна фраза вище читалась як рівномірна деградація, якою вона не є.** Шапка `sidekiq_pro.rb` при цьому стверджує, що шими «просто делегують виконання без обмежень — вся бізнес-логіка залишається ідентичною, лише enforcement-механізми відключені»: для `Limiter` це правда (rate-limit і Є enforcement), для `Batch` — ні, бо колбек не enforcement, а гілка тракту. Двоє з п'яти споживачів мають НЕЗАЛЕЖНИЙ пускач і не постраждали: `MintCarbonCoinWorker` (батч-мінт однаково збирає `MintBatchCollectorWorker`, cron `*/5`) і `ClusterHealthCheckWorker` (власний cron `0 2 * * *`). Троє дублера НЕ мають:
> - **КЕНОЗИС-очищення сирої телеметрії ⛔ ЗНЯТО ⚖️ 2026-08-21** ([`00_07`](00_07_Action_Plan_Tracker) ARCH.59). Тут стояв рядковий `delete_all` по вікну 7 днів, чий єдиний продовий виклик жив у мертвому Batch-колбеці — тобто механізм був недосяжний, а покупка Pro-ліцензії озброїла б його МОВЧКИ, без окремого рішення. Ретеншн тепер має РІВНО ОДИН механізм — дроп місячних партицій ([`04_01 §11`](04_01_Data_Models_and_Entities); самого дропу ще немає — [`00_07`](00_07_Action_Plan_Tracker) ARCH.70), і другого свідомо не буде: він зробив би `TelemetryArchiveBatch.retention_expired` неоднозначним, тобто зіпсував би єдиний прилад, яким відрізняють ретеншн від підміни. Носій заборони — `spec/quality/telemetry_retention_home_spec.rb`.
> - **`MINT_ELIGIBLE_UNMINTED_DEPTH`** — детектор застрягання емісії [ARCH.94]. ✅ **Дім переїхав у `MintStallProbeWorker`** (cron `55 * * * *`) 2026-08-25, алерт `sn-alert-mint-stall-depth` дротовано. 🔴 **Аргумент «перенести його НЕ можна» спростовано виміром — і саме він тримав метрику порожньою.** Твердження було: обґрунтування ARCH.94 («після здорового циклу eligible-множина порожня ЗА ПОБУДОВОЮ») істинне рівно в момент завершення батчу, тож «чесність детектора куплена ціною його недосяжності». Три хиби: **(а)** вибір був не між колбеком і cron, а між НІЧИМ і cron — писача в проді не існувало, метрика стояла порожня від народження; **(б)** `on(:success)` означає «всі джоби завершились БЕЗ ПОМИЛОК», тож навіть із купленою ліцензією детектор мовчав би рівно в тому сценарії, заради якого існує — коли чанки емісії падають (детектор, що вимикається від власного предмета); **(в)** передумова не потребує миті завершення — `lock_and_mint!` піднімає `locked_balance` СИНХРОННО всередині `EvaluateTreeBatchWorker`, тож гаманець виходить із множини в мить обробки чанка, і зріз перед наступним циклом бачить залишок здорового проходу. Час зрізу через це несучий: зсув міняє ЗНАЧЕННЯ метрики, не лише її свіжість.
> - **`InsuranceOracleWorker`** fan-out [INS.1] — ✅ **дім переїхав у `ClusterHealthCheckWorker`** 2026-08-25. Fan-out був ЄДИНИМ enqueue-сайтом цього воркера в дереві, тобто «вмикання прапора його не оживить» — а це саме той момент, коли всі вважатимуть, що оживило. Ліком стало не нове розкладом, а перенесення ланки на споживача, який уже має власний cron (`0 2 * * *`, там же названий «defensive fallback») і вже якорить ту саму добу (`AiInsight.reporting_date` [ARCH.100]) — тож подвійний enqueue при живому Pro ідемпотентний із тієї ж підстави, що й health-recalc.
>
> ✅ **Отже сиріт у цьому периметрі більше НЕМАЄ** (2026-08-25): з трьох одну знято присудом, дві дістали незалежних пускачів. Клас лишається чинним як застереження на майбутнє — **кожен новий `batch.on(:success, …)` народжується мертвим**, тож ланка, яку туди вішають, мусить або мати власний cron, або не існувати.
>
> ⚠️ Сюїта до цієї осі сліпа за побудовою: `spec/callbacks/*` викликають `on_success` РУКАМИ, конструюючи шим-клас `Sidekiq::Batch::Status.new(…)` — перевірено реалізацію колбека, ніколи його ВИКЛИК. Той самий маскувальник, що вже одного разу тримав тут мертвий `sidekiq_retries_exhausted` під `retry: false`.
>
> 3. **[OSS — ліцензії НЕ потребує]** Розщепити Sidekiq на ДВА процеси з queue-pinning за розкладкою [`06_08 §2.5`](06_08_Resilience_and_Failover_Policy) (дзеркало, правити там) — single-process × 15 threads не витягне peak ~ N_trees / 3600 jobs/sec. Механізм рядовий (`sidekiq -q`, капсули), тож крок виконуваний сьогодні; чекає він не гема, а власного тригера — [`06_08 §2.5`](06_08_Resilience_and_Failover_Policy). ⚖️ **Чотири процеси (форма, що стояла тут) відкинуто присудом founder 2026-11-04 разом із межею money-DAG:** ключі підписання розповзлися б на дві ролі, а MINTER опинився б у процесі з OTA-`downlink`; підстава, ціна й найслабша ланка — [`06_08 §2.5`](06_08_Resilience_and_Failover_Policy).
> 4. Увімкнути `super_fetch` (zero job-loss на SIGKILL/OOM) для `uplink`, `web3_critical`, `critical`.
> 5. Увімкнути `reliable_push` у клієнті (захист enqueue-у від Redis failover).
> 6. ✅ **ЗАКРИТО 2026-08-25 — приписану форму спростовано виміром, номер лишається зайнятим** (на нього посилаються сусідні кроки). Відкинута форма — «збільшити Redis pool: `pool_size = concurrency + 5` (зараз буфер = 0)»: премісу купував Sidekiq ≤6, де пул був ОДИН на процес. У 8.1.7 їх **два**, і гем виводить обидва сам: капсульний = `:concurrency`, internal — окремий (heartbeat · `sidekiq-scheduler` · Web UI). Тобто буфер, заради якого просили `+5`, уже існує й стоїть окремо, а «буфер = 0» вимірювало не ту величину. Наш явний `size:` ішов через `.merge(@redis_config)` і перекривав **обидва**: прибивав капсульний до константи незалежно від `:concurrency` **і роздував internal**. 🔴 Приписана форма дефекту не лікувала, а пересувала: при `:concurrency` вищій за константу капсульний пул лишався **меншим за concurrency** — тобто `+5` зберігав саме те розчеплення, проти якого ставився, і найгостріше воно на кроці 3, який розщеплює процеси per-queue. Лік — **зняти `size:` із серверного блоку** (`config/initializers/sidekiq.rb`): стеля стала похідною, з'єднань на job-процес 30 → 25. Носій — `spec/initializers/sidekiq_spec.rb` (капсульний пул слідує `:concurrency` ⊥ internal дорівнює гемовому — другий пін порівнює з конфігом БЕЗ наших опцій, щоб не тримати число гема третім домом). ⚠️ Клієнтський `size:` лишається СВІДОМО й це не виняток із правила, а інший випадок: капсул у клієнтському процесі немає, тож вивести стелю Sidekiq'у нізвідки — вона = треди Puma + запас на Web UI (дзеркало `config/database.yml`, але БЕЗ `PUMA_MAX_IO_THREADS`: io-позначених шляхів нуль [ARCH.80], а Redis у нас managed, тож стеля з'єднань не безкоштовна).
>
> 🔴 **Перелік вище змішує ДВІ осі, і мовчання про це вже коштувало помилки на сусідній поверхні:** ліцензію потребують кроки **1 · 2 · 4 · 5** (без гема вони no-op або деструктивні — крок 2 сьогодні валив би boot, бо шим є єдиним джерелом `Sidekiq::Batch`/`Limiter`, які вантажаться на класовому рівні), тоді як **3 і 6** були чистою OSS-роботою. Отже «активація Pro» не є передумовою для двох кроків із шести, і читати перелік як однорідний блокер-пакет — хибно. ⊕ **Крок 6 закрито 2026-08-25, і залишок цієї осі — рівно один: крок 3**, який чекає не гема, а власного тригера ([`06_08 §2.5`](06_08_Resilience_and_Failover_Policy)).

> ✅ **DOC-R.11 — Cron / partition guardian:** `PartitionMaintenanceWorker` запускається `30 0 * * *` UTC (cron у `config/sidekiq.yml`), створює партиції на попередній + поточний + наступний місяць для **3 RANGE-таблиць**: `telemetry_logs`, `gateway_telemetry_logs`, `blockchain_transactions`. Phase 7 додав `Sentry.capture_exception` у `rescue` блок. ⚠️ **Рід ціни** (переміряно 2026-08-28, [`00_07`](00_07_Action_Plan_Tracker) ARCH.70): `no partition of relation` 1-го числа НЕ стається — усі три таблиці мають `_default`-лист, тож рядок тихо осідає туди, а незворотна ціна приходить наступним проходом (`PG::CheckViolation` назавжди). Якщо додаєте нову RANGE-таблицю — внесіть її в `PartitionMaintenanceWorker::PARTITIONED_TABLES` І оновіть `spec/workers/partition_maintenance_worker_spec.rb` (очікуване число OK-ліній = `tables × 3 months`). ⊕ **[ARCH.70] Той самий прохід семплить РІСТ** (`silkennet_partitions` · `silkennet_partitioned_table_bytes` · штамп свіжості) **і ПОЛОМКУ** (`silkennet_partition_default_occupied` — непорожній DEFAULT-лист незворотно блокує створення партиції свого місяця; рунбук [`06_06 §5.5`](06_06_Disaster_Recovery_and_Backup)) — дім приладу тут, бо `PARTITIONED_TABLES` уже живе в цьому воркері, а факт глобальний (одна БД), тож семпл іде в job-процесі, а не на скрейпі. 🔴 Вимірювання свідомо стоїть у ВЛАСНОМУ `rescue` і не піднімається у критичний: зовнішній інкрементить P0-лічильник збоїв і re-raise'ить, тож виняток ПРИЛАДУ інакше давав би пейдж «партиція може бути відсутня» + Sidekiq-ретрай уже виконаного DDL. Пороги й підстави — [`06_03`](06_03_Prometheus_Observability) + `deploy/grafana/alerts/silkennet-alerts.yaml`.

---

### 📡 Uplink — Вхідна Телеметрія

#### `UnpackTelemetryWorker`

| Параметр | Значення |
|----------|----------|
| **Черга** | `uplink` |
| **Retry** | 3; 🔴 **`expires_in` СВІДОМО відсутній** [ARCH.59, ⚖️ 2026-08-21] — цей воркер веде до `Wallet#credit_telemetry!`, тож дроп протухлої джоби = незараховані `growth_points`, а Pro рахує такий дроп як success (сліду не лишається). Запобіжником була відсутність гема, і крок 1 DOC-R.10 зняв би її мовчки. Пін на відсутність — `spec/workers/unpack_telemetry_worker_spec.rb` |
| **Тригер** | CoAP daemon (`lib/daemons/`) при отриманні UDP-пакета |
| **Вхід** | `encoded_payload` (Base64), `sender_ip` (String), `gateway_uid` (String, опціонально), `received_at_iso` (String, опціонально — **[ARCH.41]** ISO-8601 момент прийому; обидва ПРОДОВІ enqueuer'и передають його явно, `nil` лишається легальним для bench/HIL) |
| **Сервіси** | `TelemetryUnpackerService.call` (+ kwarg'и `gateway_attested:` і `received_at:` — другий несе добу cold-derive, **[ARCH.41]**) |
| **Side Effects** | **[L1 QATT]** Детект підписаного конверта за residue довжини → Ed25519-verify проти `HardwareKey.ed25519_public_key_hex` **ДО** decrypt (wire-дім [`03_05 §2.2`](03_05_Hardware_Symmetric_Crypto_and_Security)): invalid → drop + `attest_bad_signature`; nonce = **двофазний owner-маркер [ARCH.45]** — claim `SET NX <jid>` перед unpack, finalize `"done"` після успішного `TelemetryUnpackerService.call`; crash-retry (той самий jid) = resume, чужий jid/`done`/легасі → drop `attest_replay` (M2M-патерн + фолбек у Postgres `ReplayNonce` `QATT_NONCE_FALLBACK_TOTAL`, дзеркальний в обох фазах; ⚖️ SEC.39 — збій і Postgres на claim → Sidekiq-ретрай); signed-без-pubkey → L0 + `attest_no_pubkey`; валідний → **[FW.66 (Б) · S8b]** свіжий claim на конверті, ВЖЕ РОЗПАКОВАНОМУ (`qatt_envelopes.unpacked_at` — ставиться, коли з батча закомічено хоч один рядок, до nonce-фіналізації, тож переживає втрату Redis), — повтор після вікна nonce, drop `attest_replay`; інакше конверт атестованого батча (не heartbeat) зберігається ідемпотентно (`QattEnvelope.record!`, ДО розпакування; його sha256 — kwarg розпакувальнику на кожен рядок батча) → strip конверта + `gateways.last_attested_at` + **[ARCH.54]** `enqueue_envelope_health` (пульс з підписаного health-блоку → `GatewayTelemetryWorker`; ct=0 heartbeat → unpack legально скипається). Далі AES-256-CBC дешифрування ключем, який Королева тримає ЗАРАЗ (`HardwareKey#coap_binary_key`: у grace — попередній; uplink grace НЕ закриває — чужий ключ дає сміття без помилки, тож «новий, потім старий» був вигаданим ACK, знято) + Turbo Stream broadcast у `telemetry_feed` (org-скоуплений стрім, імʼя з дому `TurboStreams::Name`). ⚠️ Сирого `ActionCable.server.broadcast` тут БІЛЬШЕ НЕМА — знято UI.4 разом з усім raw-ActionCable дерева (споживача не існувало; сторожа — `spec/security/no_raw_action_cable_spec.rb`). ⚠️ Заборона сирого `ActionCable.server.broadcast` тримається на тому, що сире імʼя каналу не має поверхні авторизації взагалі |

#### `GatewayTelemetryWorker`

| Параметр | Значення |
|----------|----------|
| **Черга** | `uplink` |
| **Retry** | 2, `expires_in: 5.minutes` — інертний на Sidekiq OSS (активується лише з Pro). ⚠️ Тут опція лишається СВІДОМО, на відміну від `UnpackTelemetryWorker` [ARCH.59, ⚖️ 2026-08-21]: `mark_seen!` штампує `last_seen_at = Time.current`, тобто затримана джоба «оживляє» шлюз заднім числом і сліпить dead-man switch — дроп тут ЛІКУЄ брехню, а не створює втрату |
| **Тригер** | **[ARCH.54]** `UnpackTelemetryWorker#enqueue_envelope_health` — пульс з ПІДПИСАНОГО health-блоку QATT-v2 (лише `:attested`-гілка; DID=0-sentinel retired — [`03_02 §7`](03_02_Queen_Gateway_Firmware)) |
| **Вхід** | `queen_uid` (String), `stats` (Hash: uptime_min, cifo_fill, lora_rx_drops, coap_fail_count, cellular_signal_csq — nil = «модем не відповів», flags) |
| **Сервіси** | Немає — пряма робота з `Gateway`, `GatewayTelemetryLog` |
| **Side Effects** | Створює `GatewayTelemetryLog` (voltage — nullable до ADC-тракту, temp — до датчика DS18B20 по 1-Wire, HW.16). `mark_seen!` без voltage. `critical_fault?` → `health_message_key` дає пару «ключ + параметри», а **тип виводиться з ключа** (`ALERT_TYPE_BY_MESSAGE_KEY`, [SLASH-1]): канальні ключі → `comms_fault` (weak-CSQ · `coap_fail ≥ 10`), температурні → `hardware_fault` (❄️ T<−20°C · 🔥 T>65°C — **data-starved** до HW.16: v2-пульс температури не несе, «Королева без ADC» ARCH.54), **[FW.59]** `gateway_reset_fault` → `firmware_fault`. ⚠️ Ключ поза мапою лишається `system_fault` СВІДОМО — розкол кошика йде поштучно за атрибуцією. 🔴 **Порядок гілок `health_message_key` є присудом:** reset-гілка стоїть ПЕРШОЮ, бо `coap_fail_count` насичується за аптайм і не спадає, тож нижче за нього вона не спрацювала б жодного разу (пін — `gateway_telemetry_worker_spec`). Анти-спам guard по cluster-level алертах (`tree_id: nil`) — **дедуп ПО ТИПУ**: стоячий tree-scoped `system_fault` (fraud / power-loss / hardware-decay, авто-резолвера нема) НЕ глушить новий gateway-fault; залишковий конфлат з cluster-level писарями (`Actuator`, slashing-failure) → типова декомпозиція кошика [`00_07`](00_07_Action_Plan_Tracker) SLASH-1. → (via `after_create_commit` Transactional Outbox) → `AlertNotificationWorker.perform_async`. |

#### `DeviceEventWorker`

| Параметр | Значення |
|----------|----------|
| **Черга** | `uplink` |
| **Retry** | 2 |
| **Тригер** | **[SEC.21 L1]** CoAP-маршрут `PUT device/event/<uid>` (`CoapGate`) — Королева форвардить рідкісні uplink-події 0x57, які НЕ є станом (canary-trip); телеметрія їх не несе |
| **Вхід** | `encoded_payload` (Base64: підписаний L1-конверт `[ver:1][queen_unix_ts:4][count:1][records:N×7][sig:64]`, `record=[did:4][code:1][soldier_seq:2]`), `gateway_uid` (String) |
| **Сервіси** | `Ed25519Crypto::SigningService.verify`, `EwsAlert` |
| **Side Effects** | **L1 gateway-origin verify** (проти Королевиного `HardwareKey.ed25519_public_key_hex` — той самий registry, що QATT+M2M; msg=`SLKN-QEVT1`‖uid_len‖uid‖body) — **Rails LoRa-ключа НЕ торкається** (per-Tree KEYL ≠ cluster-ключ, яким Королева шифрувала; blind-forward давав key-mismatch fail-open). Невалідний підпис/чужий ключ → drop. Anti-replay = SHA256(sig), атомарна unique-вставка в Postgres (`ReplayNonce`, двофазний owner-nonce, TTL 25h; ⚖️ SEC.39 — збій сховища → Sidekiq-ретрай, не «повтор») (Королевин sig монотонний — не Солдатів per-boot seq). Парс cleartext-records → per-record `EwsAlert(firmware_canary_trip, critical, tree:)` (uniqueness `[tree,type,status]` = один активний/дерево). Trust L1-observational ([`03_05 §2.2а`](03_05_Hardware_Symmetric_Crypto_and_Security)): подія НІКОЛИ не рухає money-path — лише ops-алерт (slash-виключення дзеркалять firmware_fault). Wire-дім `firmware/common/device_event.h §Шар 2`. |

#### `GatewayStalenessSweepWorker`

| Параметр | Значення |
|----------|----------|
| **Черга** | `alerts` |
| **Retry** | 2 · cron `*/5 * * * *` |
| **Тригер** | Sidekiq-cron — **[ARCH.54 Шар 0]** dead-man switch Королеви ([`06_08 §1.3`](06_08_Resilience_and_Failover_Policy)) |
| **Вхід** | — |
| **Сервіси** | `Gateway.offline`/`online` скоупи + AASM; **[FW.60]** `Ota::PackageStore` — останній крок проходу прогріває пакунки кожної живої кампанії, яких кеш не має (coap сам не пакує, а ту саму версію вдруге не задиспатчиш — hiwater → «rollback»); rescue на кампанію |
| **Side Effects** | offline у робочих станах → `report_fault!` + критичний `EwsAlert(queen_offline)` (анти-спам по кластеру; skip: maintenance, `last_seen_at` nil); повернення в ефір → `recover!` + машинний auto-resolve ОБОХ comms-типів (`resolve_comms_alerts`: queen_offline + queen_uplink_lost — Helium-SOS без нього латчився вічно); attest-lapse (>24h без QATT-підпису при online) → warn+gauge; **[ARCH.59] залипла OTA** (зняття кампанії шле FAILED на бар прогресу — після коміту, під власним rescue, [SEC.20]) **— ТРИ предикати, і вони ловлять три різні поломки:** (1) `state=:updating` довше за `OTA_STUCK_MARGIN` = 24 год · (2) `:updating` без якоря `ota_started_at` (backstop проти стану, якого жоден викликаний писач не створює — AASM-подія `begin_update!` якоря не ставить, але прод-викликачів не має; стереже консоль і ручну правку; межа по `updated_at`) · (3) **«затаргечений, але не анонсований»** — `pending_firmware_id IS NOT NULL` при стані НЕ-`updating` і застарілому якорі: кампанію записав диспетчер, а hint не пішов ЖОДНОГО разу. → `finish_update!` (**лише якщо `updating?`** — на ногу (3) він кинув би `AASM::InvalidTransition`, rescue проковтнув би його, і кампанія лишилась би висіти при «виконаному» проході) + зняття `pending_firmware_id`/якоря + `EwsAlert(system_fault, medium, message_key: queen_ota_stuck)`, дедуп по `uid`. **[ARCH.75] пʼята нога — недоставні накази:** `ActuatorCommand.pending` актуаторів `faulty`-Королеви → `fail!` + броадкаст бейджа, лічильник у лог-рядок (`cmd_reaped`). Метрики: `gateways_offline_total`, `gateways_faulty`, `gateway_attest_lapsed`. |
| **Стелі [ARCH.59]** | 🔴 Вихід — `finish_update!`, а НЕ `report_fault!`: `faulty` стоїть у тому ж списку виключень `Gateway.ota_deployable`, тож міняв би одну блокуючу причину на іншу. Кампанія знімається (повторний деплой ухвалює людина — «не автоматизувати мовчки»), версія прошивки НЕ чіпається, тож `idle` не стверджує успіху. ⚠️ Вікно 24 год виведене з каденсу (`QUEEN_OTA_FETCH_PER_FLUSH` = 4 чанки/флаш, флаш ≈ год, чанк 512 B → поточний образ ≈ 2 год), але **нижньої межі каденсу флашу не існує** (`cache_count > 0 \|\| ed25519_ready` — [`ARCH.75`](00_07_Action_Plan_Tracker)), тож це вікно ВІДМОВИ від кампанії, не обіцянка встигнути |
| **Стелі [ARCH.75]** | 🔴 **Пʼята нога існує тому, що термінатор недоставного наказу жив у push-тракті:** `sidekiq_retries_exhausted` push-воркера ставив `failed`, а [`FW.60`](00_07_Action_Plan_Tracker) зняв той тракт разом із ним (живих enqueuer'ів не було з FW.60, а його хук зеленим тримала лише сюїта, що смикала воркер руками; push-половину знесено). Живий poll-тракт матеріалізує кінець наказу лише в МОМЕНТ ВИДАЧІ, тобто коли Королева приходить — на тій, що не прийде, наказ лежав би `pending` вічно, а `live_pending` тримає 409 у контролері. ⚠️ Наказ від ЛЮДИНИ при цьому не має `expires_at` взагалі (писачів TTL рівно два — `EmergencyResponseService` і STOP safety-свіпа), тож `scope :expired` його не матчить НІКОЛИ. ⚖️ Дискримінатор — **подія, не час** (присуд founder 2026-08-17): часовий поріг завів би друге непідписане число поруч із тодішнім відкритим ⚖️ про `relevance` (числа ратифіковано 2026-08-20). Свіп по СТАНУ, а не гачок на `report_fault!`, бо шляхів у `faulty` два (ця нога і `HeliumSosWorker`). ⚠️ **Названа ціна:** Королева вміє повертатись (нога 2), тож наказ, поданий за хвилину до обриву, згорить — свідомий обмін проти «висить вічно й блокує канал»; протокольним наказам чесний строк дає власний `expires_at` |

#### `TreeStalenessSweepWorker`

| Параметр | Значення |
|----------|----------|
| **Черга** | `alerts` |
| **Retry** | 2 · cron `*/5 * * * *` |
| **Тригер** | Sidekiq-cron — **[SILENCE-1]** dead-man switch Солдата ([`06_08 §1.3`](06_08_Resilience_and_Failover_Policy)) |
| **Вхід** | — |
| **Сервіси** | Немає — `Tree.silent(threshold)` + `EwsAlert.escalate_field_audit!(tree:)` |
| **Side Effects** | Аномальна тиша (active-дерево мовчить довше `SystemParameter :tree_silence_threshold_hours`; дефолт = `Tree::SILENCE_THRESHOLD` [transitional] до періоду WUT ([`00_07`](00_07_Action_Plan_Tracker) FW.49; за Б3 поріг деривується з каденсу — [`01_03 §4`](01_03_EBFC_Enzymatic_Bio_Fuel_Cell) ⊕ Б4) — [ARCH.99] дав числу один дім на воркер, скоуп і в'ю) → per-tree критичний `EwsAlert(:field_audit)` — свідомо НЕ новий alert-тип (blacklist-предикат `critical_unmaintained?` — [`05_05`](05_05_Slashing_and_Risk_Policy)); статус дерева НЕ чіпає (removed/deceased запускають slashing, dormant = людське рішення). Повернення в ефір → машинний `resolve!` (resolved_by NULL, gap-E). Метрики: `tree_silence_total`, `trees_silent`. |

#### `HeliumSosWorker`

| Параметр | Значення |
|----------|----------|
| **Черга** | `alerts` |
| **Retry** | 2 |
| **Тригер** | `HeliumSosController` — **[ARCH.34 L3]** SOS-webhook Helium Console ([`06_08 §1.2`](06_08_Resilience_and_Failover_Policy)) |
| **Вхід** | `dev_eui` (String), `payload_b64` (12B SOS-кадр), `reported_at` |
| **Сервіси** | Немає — `Gateway` lookup по `helium_dev_eui` |
| **Side Effects** | 12B-parse + cross-check `queen_did`↔hex-uid (mismatch/unknown/malformed → drop з `helium_sos_received_total{outcome}`); валідний → `report_fault!` (крім maintenance) + ідемпотентний критичний `EwsAlert(queen_uplink_lost)`. |

---

### 📢 Alerts — Тривоги та Верифікація

#### `AlertNotificationWorker`

| Параметр | Значення |
|----------|----------|
| **Черга** | `alerts` |
| **Retry** | 5, expires_in: 5 хвилин |
| **Тригер** | `EwsAlert.after_create_commit :dispatch_notifications!` (Transactional Outbox — єдиний тригер після PR #226) |
| **Вхід** | `ews_alert_id` (Integer) |
| **Сервіси** | — |
| **Side Effects** | Знаходить stakeholders організації через `.find_each(batch_size: 500)`, збирає args у масив → `Sidekiq::Client.push_bulk("class" => SingleNotificationWorker, "args" => bulk_args)` — один Redis round-trip замість N окремих `LPUSH`. ⚠️ **ActionCable-broadcast знято** (UI.4): він ніс lat/lng для мапи патруля, а споживача не мав — і жоден Turbo-сиблінг цього payload'а не несе (мапа живиться `geospatial_matrix` від змін ДЕРЕВА). 🔴 Заразом полагоджено NPE: `cluster` у `EwsAlert` — `optional`, воркер енкʼюїться безумовно, тож безкластерний алерт валив `cluster.organization` → 5 ретраїв → morgue; тепер гард логує й виходить (адресата сповіщень для такого алерта не існує — у дерева `cluster` теж optional). 🔴 **[ARCH.78]** Підсумковий рядок каже «поставлено в чергу: N сповіщень», а не «розіслано»: воркер спостерігає лише енкʼю, доставки він не бачить узагалі. Попереднє формулювання було найпідступнішим із трьох брехливих логів інциденту — саме його читають ПЕРШИМ під час розбору, і воно стверджувало розсилку при трьох мертвих каналах. `notify_stakeholders` тому повертає розмір батчу. 🔴 **[E.33, 2026-08-21] Канал без ТРАНСПОРТУ більше не потрапляє в чергу взагалі.** Доти сюди безумовно летіла джоба `"push"` на кожного стейкхолдера, тоді як `DeliveryChannels.available?(:push)` віддає жорсткий `false` — тобто платформа сама оголошувала транспорт неіснуючим, а черга однаково несла `2 × N` джоб, половина яких була `logger.warn` без жодного I/O. Ціна не косметична: `alerts` дренується strict-пріоритетом ПОВНІСТЮ перед `critical`, тож холості джоби вдвічі відсували живі доставки. Відсів читає **ТОЙ САМИЙ One-Home предикат**, що екран налаштувань і boot-гард пошти (тепер у нього ЧОТИРИ споживачі), тож дротування FCM вмикає канал без правки воркера; перевірка всередині `SingleNotificationWorker` лишається backstop-ом (джоба могла лягти в чергу за живого каналу й виконатись після зняття токена). ⚠️ Порожній набір каналів має ВЛАСНИЙ голос: «жодного оперативного каналу — N стейкхолдерів не отримають тривогу поза дашбордом» ⊥ тиша, коли стейкхолдерів немає — два різні світи, і мовчання злило б їх в один. 🔴 **Гард на вході СЕМАНТИЧНИЙ, не часовий** [ARCH.59, 2026-08-21]: воркер виходить на `alert.status_active?` — `EwsAlert` при резолві не видаляється, тож затримана джоба інакше розсилала б **ВИРІШЕНУ** тривогу. Гард стоїть в ОБОХ воркерах свідомо, і це не дубль: батько судить раз на фан-аут, а дитина лежить у черзі вдвічі довше (`expires_in` 5 хв ⊥ 10 хв). ⚠️ **`expires_in` цієї осі НЕ закриває** — на Sidekiq OSS опція інертна, тож доти вісь була покрита НУЛЕМ, а не слабко. |

> 🔴 **У методі ДВІ гілки з РІЗНИМИ адресатами, і зливати їх дорого** [ARCH.60]. **(А) Формальна звітність:** `severity_critical?` + непорожній `organizations.billing_email` → `AlertMailer`, і роль тут **не фільтрується взагалі**. **(Б) Оперативні канали:** `organization.users.where(role: [:admin, :forester])` — а дефолтна роль `User` це `subscriber` ([`04_01 §5`](04_01_Data_Models_and_Entities)), тож у гілку Б не потрапляє ані B2C-власник, ані `super_admin`, і це ЗА ПОБУДОВОЮ. Розрізнення несуче, бо саме воно є підставою двох зрізів: канал гілки Б збирали під аудиторію, якої її запит не вибирає — звідси ⚫ Telegram 2026-09-06 і припинений збір `push_token`. ⚠️ Юр-бік: публічна політика не сміє обіцяти сповіщення тому, кого гілка Б не обирає (звуження в `b2c_tos_privacy`). **Рефлекс при додаванні каналу: питай не «чи він доставить», а «ЯКА з двох гілок і кого САМЕ вона вибирає» — транспорт, гілка й аудиторія тут ТРИ різні осі, і мовчить третя.**
>
> 📮 **Mailer-шар (`app/mailers/`) — сюди ж, бо доставка йде чергою.** Два мейлери: `AlertMailer#critical_notification` (адресат — `organizations.billing_email`) і `PasswordMailer#reset_instructions` (адресат — конкретний `User`); обидва відправляються `deliver_later`, тобто **виконуються в Sidekiq**, а не в запиті. ⚠️ **Черги в них РІЗНІ, і це присуд, а не побічний ефект:** `AlertMailer` → `alerts`(2) (лист їде чергою рішення, що його породило), `PasswordMailer` → `default`(5) свідомо — розбір у ⚖️-блоці «Пріоритети черг» вище, носій `spec/quality/activejob_queue_declaration_spec.rb`. Наслідок несучий і неочевидний: ані cookie, ані сесії там немає, тож локаль отримувача береться з persisted-колонки, а обгортка `ApplicationMailer#in_locale_of` стоїть навколо `mail()` — механіка й пастки живуть у [`04_04 §12.8`](04_04_Phlex_UI_and_Tailwind), поля — в [`04_01`](04_01_Data_Models_and_Entities). ✅ **Каталог `app/mailers/` увійшов у периметр `model_doc_sync` 2026-08-14 [ARCH.60]** — доти це був цілий каталог продового коду поза УСІМА гейтами, і знайшов його `stan_audit`, а не гейт (сам по собі показник). Тепер новий мейлер, не згаданий у цьому реєстрі, червонить `docs_check`. ⚠️ Стеля та сама, що в сусідів по перевірці: гейт питає «чи згадано ІМʼЯ КЛАСУ де-небудь у документі», не «чи описано правильно» — рядок-заглушка його задовольнить.
>
> 📤 **Транспорт [ARCH.60, 2026-08-14] — ENV-керований SMTP, без вендор-SDK.** `production.rb` збирає `smtp_settings` із `SMTP_ADDRESS` · `SMTP_PORT` (587) · `SMTP_USER_NAME` · `SMTP_PASSWORD` · `SMTP_DOMAIN` (HELO, опційний) · `SMTP_AUTHENTICATION` (`plain`); відправник — `MAIL_FROM`, і його резолвить `Notifications::DeliveryChannels.configured_sender` (там же живе сентинел «не налаштовано»). Вендор лишається змінюваним трьома змінними: кожен ESP, який ми б обрали (Postmark / SES / Mailgun / SendGrid / Resend), говорить звичайним SMTP, тож гем провайдера не потрібен. `delivery_method` свідомо не переоголошено — прод уже дефолтиться в `:smtp` (зміряно), а `raise_delivery_errors` лишається дефолтним `true`, щоб відмова зʼєднання була впалою джобою, а не мовчазним no-op. **Імена ENV дзеркаляться в [`06_04 §2.1`](06_04_Secrets_Checklist).**
>
> 🔴 **Незаданий транспорт більше не деплоїться: `config/initializers/mail_transport_check.rb` ВІДМОВЛЯЄ продові в старті.** До нього незконфігурований деплой падав найтихішим із можливих способів — `deliver_later` енкʼюївся, контролер віддавав 200, а джоба билась об `localhost:25`, перемелювала 25 ретраїв за ~три тижні й помирала в dead-set: password-reset був мертвий end-to-end, а критична тривога не доходила ні до кого, без сигналу на жодній поверхні. **`Rails.logger.warn` тут був би ЧЕТВЕРТИМ самосвідченням у цьому ж тракті** — [`ARCH.78`](00_07_Action_Plan_Tracker) щойно зняв три; лог, якого ніхто не читає, і створив цей клас дефекту. Гард питає **той самий предикат**, що малює екран (`DeliveryChannels.available?(:email)`) — дві відповіді на «чи жива пошта» були б рівно тим дрейфом, що дозволив би платформі стартувати, вважаючи канал живим. Обхід — `SILKENNET_SKIP_MAIL_TRANSPORT_CHECK=1` (гучний WARN); `SECRET_KEY_BASE_DUMMY` (Dockerfile `assets:precompile`) пропускається, як у [SEC.22]. ⚠️ Гард стоїть у ланцюзі boot-гардів **перед** `master_key_strength_check` (за алфавітом файлів), тож на порожньому деплої оператор побачить поштову стіну першою — кожен гард піднімається окремо, лік одного відкриває наступний.

> **⚠️ Rate Limiting (Post-TRL 8):** При кластерах з 5000+ стейкхолдерів `push_bulk` створить 5000 `SingleNotificationWorker` джобів, кожен з яких робить HTTP-запит до FCM / Telegram Bot API. Це гарантовано призведе до HTTP 429 (Too Many Requests) від провайдерів. **Рішення:** Замість тисяч окремих воркерів, використовувати нативні Bulk API (SMS відкинуто ⚖️ [`ARCH.78`](00_07_Action_Plan_Tracker) 2026-08-20 — Twilio-ноги в цьому плані більше немає):
> - **FCM:** Multicast-повідомлення — до 500 device tokens за 1 HTTP-запит (`send_multicast` — ⚠️ legacy, вимкнено Google ~2024; будувати одразу на HTTP v1 `sendEachForMulticast`, [`00_07` ARCH.60](00_07_Action_Plan_Tracker))
> - **Батчинг:** `AlertNotificationWorker` має групувати recipients по каналу та відправляти батчами по 500 (FCM), а не делегувати кожне повідомлення окремому воркеру. ⚫ Другого каналу в цій вимозі більше немає — Telegram зрізано ⚖️ 2026-09-06 ([`ARCH.60`](00_07_Action_Plan_Tracker)), і разом із ним зникла єдина ланка БЕЗ bulk-ендпоінта, чию межу ~30 msg/s мусила брати на себе черга (E.33). Тобто вимога спростилась: лишився один канал, і він batch-aware за побудовою.
>
> 🔴 **[E.33, 2026-08-21] Перший крок зроблено, і він виявився НЕ лімітером: найдешевше обмеження — не ставити в чергу канал, якого немає** (механіка — картка воркера вище). 🔴 **Арифметика цієї половини перевернулась ⚖️ 2026-09-06, і це не косметика.** Доти `OPERATIONAL_CHANNELS` мав два імені — `:push` мертвий, `:telegram` живий, — тож фільтр справді ділив чергу НАДВОЄ. Після зняття Telegram [`ARCH.60`](00_07_Action_Plan_Tracker) лишився сам `:push`, ратифіковано недоступний [`ARCH.108`](00_07_Action_Plan_Tracker), тож набір оголошено порожній і фільтр не ділить чергу, а зводить її оперативну половину ДО НУЛЯ. Ні тоді, ні тепер він нічого не вгадує про масштаб — але число, яким його описували, встигло стати хибним раніше за сам механізм.
>
> ⚠️ **Решта гейтована МАСШТАБОМ, а не «відсутністю адаптерів» — і саме тому не будується наперед.** При поточному флоті межі не має жоден живий канал. Три виміри, які знадобляться в день, коли вона стане досяжною: (1) `Sidekiq::Limiter` **шим уже має все, крім тіла** — API `window(name, limit, period)`, живий споживач (`WEB3_RPC_LIMITER`, 50/s) і `rescue OverLimit` у `ApplicationWeb3Worker`, — тож форма лімітера тут не проєктується з нуля, вона **чекає присуду про Sidekiq Ent** ([`00_07`](00_07_Action_Plan_Tracker) ARCH.59, крок 2 «шим → raise замість тихого no-op»); ⚠️ `wait:` шим приймає й мовчки відкидає. (2) `expires_in` у `sidekiq_options` обох notification-воркерів — **теж Pro-опція без гема**, тобто оголошений TTL не діє: застаріла тривога не протухає, вона доїжджає. (3) `Rails.cache` тут НЕ підходить під лічильник вікна — прод це Solid Cache, чий `increment` **не атомарний** (доказ уже стоїть у шапці `rack_attack.rb`, і саме тому Rack::Attack ходить у Redis, а не в Rails.cache).
>
> 🔬 **⚫ Вимір про 429 переживає власний предмет — і саме тому лишається тут, а не зникає разом із каналом.** Telegram їхав через `Web3::HttpClient` із `service_name: "Telegram"` і тим ділив circuit breaker із Web3-трактом: 3 поспіль не-2xx → ключ відкривається на 60 с. Донор форми — RPC із **каскадом провайдерів**; у Bot API endpoint був один, тож 429 перетворювався на повну відмову каналу на хвилину. 🔑 **Клас, а не інстанс: спільний breaker припускає каскад, і будь-який майбутній одноендпоінтний споживач (FCM у першу чергу) успадкує цю ж пастку, не питаючи.** Тому запис лишається як застереження до наступного дротування, а не як опис живого шляху. Канал зрізано ⚖️ 2026-09-06 ([`ARCH.60`](00_07_Action_Plan_Tracker)); борг «`parameters.retry_after` не читається ніде» пішов разом із ним.

#### `SingleNotificationWorker`

| Параметр | Значення |
|----------|----------|
| **Черга** | `alerts` |
| **Retry** | 5, expires_in: 10 хвилин |
| **Тригер** | `AlertNotificationWorker` |
| **Вхід** | `user_id`, `ews_alert_id`, `channel` (`:push` — єдиний, відколи Telegram зрізано ⚖️ 2026-09-06) |
| **Сервіси** | ⚫ **Жодного: не-поштових транспортів у дереві не лишилось.** FCM не задротований ([`ARCH.108`](00_07_Action_Plan_Tracker)); SMS відкинуто ⚖️ [`ARCH.78`](00_07_Action_Plan_Tracker) 2026-08-20 разом із `users.phone_number`; Telegram зрізано ⚖️ [`ARCH.60`](00_07_Action_Plan_Tracker) 2026-09-06 разом із `users.telegram_chat_id`. Обидва застарілі джоби (`"sms"`, `"telegram"`) гучно падають в unknown-гілку — саме її наявність робить це станом, а не дірою |
| **Side Effects** | ⚠️ **[E.33, 2026-08-21] Канал без транспорту сюди більше не доїжджає** — його відсіює `AlertNotificationWorker` на вході в чергу (картка вище). Гілки нижче лишаються **backstop-ом, а не основним шляхом**: джоба могла лягти в чергу за живого каналу й виконатись уже після зняття токена, тож їхня чесність і далі несуча — просто зустріти їх тепер можна лише у вузькому вікні. **[ARCH.78]** Доки транспорту немає, Push-гілка пише `Rails.logger.warn` про **СТАН КАНАЛУ** («Канал не сконфігуровано — … НЕ доставлено»), а не про результат. Попередня редакція логувала «Надіслано»/«Доставлено» біля закоментованого клієнта — журнал, що стверджує дію, якої не сталося, на тракті пожежної та вандалізм-сирени; під час розбору інциденту він читався б як доказ доставки. `case channel` має гучний `else` (невідомий канал → `logger.error`): тиша тут невідрізненна від доставки. Носій класу — `spec/quality/no_self_attesting_logs_spec.rb` (пара «закоментований транспорт + лог із дієсловом-результатом» у `app/**`; форма-агрегатор і статус-у-БД поза його стелею — вона задекларована в шапці). ⚫ **Telegram-гілку знято разом із `send_telegram`** [`ARCH.60`](00_07_Action_Plan_Tracker). ⊕ Що з неї ПЕРЕЖИЛО зняття (урок форми, не каналу): текст рендерився в **локалі отримувача** через `Notifications::RecipientLocale`, бо в Sidekiq `I18n.locale` завжди базова — і цей дім лишається живим, просто його єдиними читачами стали мейлери; а помилка HTTP свідомо НЕ ковталась (`RequestError` = Sidekiq-retry тієї самої атомарної доставки), і саме цю форму успадкує наступний транспорт. 🔴 **Гард на вході СЕМАНТИЧНИЙ, не часовий** [ARCH.59, 2026-08-21]: воркер виходить на `alert.status_active?` — `EwsAlert` при резолві не видаляється, тож затримана джоба інакше розсилала б **ВИРІШЕНУ** тривогу. Гард стоїть в ОБОХ воркерах свідомо, і це не дубль: батько судить раз на фан-аут, а дитина лежить у черзі вдвічі довше (`expires_in` 5 хв ⊥ 10 хв). ⚠️ **`expires_in` цієї осі НЕ закриває** — на Sidekiq OSS опція інертна, тож доти вісь була покрита НУЛЕМ, а не слабко. |

#### `Notifications::DeliveryChannels` [UI.10]

Дім ОДНОГО питання: чи має платформа **транспорт** для каналу. Читають троє — екран налаштувань (`Notifications::Settings`, через контролер), boot-гард `mail_transport_check.rb` (відмовляє продові в старті на мертвій пошті) і, у міру дротування, сам notification-шар. 🔴 **Спільність предиката між екраном і гардом — не економія рядків, а інваріант:** розділені, вони дозволили б платформі стартувати, вважаючи канал живим, і водночас малювати його мертвим.

| Параметр | Значення |
|----------|----------|
| **Тип** | Модуль-оголошення (`module_function`), без стану й без І/О |
| **API** | `available?(channel)` → Boolean · `available` → Array\<Symbol\> · `configured_sender(env)` → String · `ALL` = `%i[email push]` |
| **Пошта** | ДЕРИВУЄТЬСЯ з двох спостережуваних: відправник ≠ `from@example.com` (незмінений скаффолд) **і** `smtp_settings[:address]` ≠ `localhost` (дефолт `ActionMailer`, коли налаштувань не задавали). ✅ Обидва задротовані до ENV 2026-08-14 першою ногою [`ARCH.60`](00_07_Action_Plan_Tracker) — екран сказав правду без правки цього модуля, рівно як тут і обіцяно. ⚠️ Присвоєння `smtp_settings` замінює дефолтний хеш цілком, тож незаданий `SMTP_ADDRESS` дає `nil`, а не `localhost` (зміряно) — предикат ловить обидві форми |
| **Відправник** | `configured_sender` — дім резолву `MAIL_FROM`, бо тут же сентинел і предикат, що його читає; `ApplicationMailer.default from:` лише **читає** це. 🔴 Порожній ENV падає назад у сентинел, а НЕ в правдоподібну адресу: правдоподібний дефолт оголосив би канал живим при мертвому транспорті. ⚠️ Значення мусить лишатись **рядком** — `default from:` приймає й `Proc`, але тоді `sender_configured?` порівнював би `#<Proc…>` зі сентинелом і завжди казав би «налаштовано» |
| **Push** | **Оголошений** мертвим: адаптера в дереві немає, і конфіг-поверхні теж — імена ENV назве `ARCH.60`. ⚖️ **Присуд ухвалено 2026-08-21: push НЕ потрібен до появи мобільного клієнта** — тоді сценарій покривали email (BOOT-CRITICAL) і Telegram. 🔴 **Половина тієї підстави відпала 2026-09-06** ([`ARCH.60`](00_07_Action_Plan_Tracker)): Telegram зрізано, і покриття тримає сама пошта. Присуд від цього не перевертається — він і був про ВІДСУТНІСТЬ КЛІЄНТА, а не про надлишок каналів, — але ціна його стала вищою, і це записано тут, щоб наступний читач не виводив «два канали покривають» із рядка, де лишився один; канал і далі оголошено-мертвий за рішенням, не через недоробку; тригер адаптера тепер сама ПОДІЯ (поява клієнта), а не чийсь присуд, і форму клієнта вирішує [`00_07`](00_07_Action_Plan_Tracker) **ARCH.108** (виділено з `E.20` 2026-08-24; `E.20` тепер про фізичного виконавця, не про клієнта — реф резолвився й вів у ЧУЖИЙ предмет). SMS у `ALL` більше не існує — канал відкинуто ⚖️ [`ARCH.78`](00_07_Action_Plan_Tracker) 2026-08-20 |
| **Чому оголошення, а не дерівація** | Дефолтний `smtp_settings` Rails за ФОРМОЮ не відрізняється від справжнього ESP-конфіга (`localhost:25` — адреса заповнена), тож предикат «схоже, налаштовано» повертав би `true` на незайманому скаффолді — той самий напис без джерела, лише виведений |
| **Носій** | `spec/services/notifications/delivery_channels_spec.rb` — стереже обидва напрямки дрейфу: канал, оголошений живим при мертвому транспорті, і транспорт, який задротували, а екран далі мовчить |

#### `Notifications::TelegramTransport` — ⛔ ВИДАЛЕНО 2026-09-06 [ARCH.60]

⛔ Модуль, його спека, гілка `:telegram` у `DeliveryChannels`/`SingleNotificationWorker`, `OPERATIONAL_CHANNELS`, колонка `users.telegram_chat_id` і `TELEGRAM_BOT_TOKEN` з усього деплой-ланцюга знято ОДНИМ проходом (⚖️ founder — «зрізати, якщо з ним більше проблем, ніж він помагає»). Підстава — не дефект каналу, а його ЦІНА проти нуля споживачів: колонка персональних даних, супровід у трьох юр-документах, вендор без processor-DPA і відкрите питання «процесор чи контролер щодо чат-користувача». 🔴 **Стан цього зняття ТРЕТІЙ, і плутати його з сусідами дорого:** SMS ([`ARCH.78`](00_07_Action_Plan_Tracker)) відкинули НЕ збудувавши; Hadron ([`ARCH.118`](00_07_Action_Plan_Tracker)) не існував ніколи; Telegram збудували, увімкнули й зняли — живий зонд на canopy в день зрізу дав `configured?` = `true` при нулі непорожніх `chat_id`. Тобто канал працював і не мав до кого говорити.

⊕ **Що з цього ПЕРЕЖИЛО зняття** (уроки форми, не тракту):
- **Предикат жив У ТРАНСПОРТІ**, поруч з ENV-імʼям і форматом токена — «чи працює канал» і «чим він вмикається» не були двома домами. Саме тому зняття транспорту зняло канал ЦІЛКОМ, не лишивши осиротілого предиката в `DeliveryChannels`. Форму варто повторити для FCM.
- **Форматна перевірка токена** (`\d+:[\w-]{30,}`) читала деплой-плейсхолдер `REQUIRED_SECRET_NOT_SET` як «вимкнено», а не як живий канал — та сама нога, що `sender_configured?` і `Security::Web3NetworkGuard`. Клас живий, носіїв два.
- **Спільний `Web3::HttpClient` circuit breaker припускає КАСКАД провайдерів.** У Bot API endpoint був один, тож 429 перетворювався на повну відмову каналу на хвилину. Наступний одноендпоінтний споживач (FCM першим) успадкує цю пастку, не питаючи — і це записано тут саме тому, що предмет зник, а клас лишився.

#### `DclimateVerificationWorker`

| Параметр | Значення |
|----------|----------|
| **Черга** | `alerts` |
| **Retry** | 15 (≈ 35.5 год — детермінований floor дефолтного Sidekiq-backoff) |
| **Тригер** | Sidekiq cron або ручний запуск при fire/drought EwsAlert |
| **Вхід** | `alert_id` (Integer) |
| **Сервіси** | `Dclimate::VerificationService.new(alert).perform` |
| **Side Effects** | При вичерпанні ретраїв: `alert.satellite_status = :inconclusive` (DAO audit). |

> **⚠️ Критична проблема орбітального вікна:** при `severity: :critical` чекати ~1.5 доби на прояснення хмар неприпустимо, тож воркер не має права піти в retry-sleep.
>
> ✅ **Закрито [E.41]:** `escalate_obscured_critical_fire!` — `satellite_status: :inconclusive` (HOLD виплати) **плюс окремий `EwsAlert(:field_audit)`**, тобто повістка для людини. Обидві половини несучі й розділені навмисно: `:inconclusive` — стан ГРОШЕЙ (його єдиний читач `InsurancePayoutWorker#awaiting_independent_confirmation?`), а кличе людину саме алерт.
>
> ⛔ **Дрон-bounty як Резервний Оракул — won't-do, не «відкладено».** Підстава конституційна: у тому дизайні рейнджер виконує роботу, сам подає фотодоказ і отримує винагороду за зміст власного свідчення — платформа платила б свідкові за вирок. Незалежність дає правило «атестатор ≠ бенефіціар», а не маркетплейс. Дім присуду — [`00_07`](00_07_Action_Plan_Tracker) E.20.

---

#### `ClusterEntropyAnalyzerWorker` · `ClusterEntropySweepWorker` — ⛔ ВИДАЛЕНО 2026-09-05

⛔ Обидва воркери, їхній cron `cluster_entropy_sweep`, gauge `silkennet_cluster_entropy_score`, Grafana-правило `sn-alert-cluster-entropy` і панель дашборда знято ОДНИМ комітом (⚖️ founder). Аналізатор піднімав `EwsAlert(entropy_anomaly)` при H < 0.65, стверджуючи «здоровий ліс дає різноманітні Z, стрес їх гомогенізує» — ВИМІРЯНО продовими класами (N=200, R=500): ліс із нульовою біологічною різницею дає H = 0.9077 ± 0.0106 (0/500 нижче порога), тобто смуга була криптошумом зерен; на канонічному сценарії стресу детектор промахувався у 94 %, а залишкове падіння йшло через ρ(temp), тобто через `temperature_c`, вже наявну прямим стовпцем. Ціна названа вголос і заборона на відродження — у МІСЦІ ДІЇ (enum `entropy_anomaly: 6` в `app/models/ews_alert.rb`) + [`06_03 §2.6`](06_03_Prometheus_Observability).

⊕ **Що з цього ПЕРЕЖИЛО зняття** (урок форми, не тракту): [ARCH.59] «один Redis round-trip на БАТЧ, не на кластер» — `in_batches` + `perform_bulk` замість `find_each` + `perform_async`. Живий носій зразка — `InsurancePayoutRecoveryWorker` та решта fan-out-оркестраторів у цьому реєстрі.

---

### 🚨 Critical — Фінансово Критичні Операції

#### `BurnCarbonTokensWorker`

| Параметр | Значення |
|----------|----------|
| **Черга** | `critical` |
| **Retry** | 5 |
| **Тригер** | `ContractHealthCheckService`, `Dclimate::VerificationService` (fraud), `ContractTerminationService` |
| **Вхід** | `organization_id`, `naas_contract_id`, `tree_id` (опц.), `contractual` (опц., default false — early-exit форфейтура пропускає positive-A gate), `target_date` (опц. String ISO8601 — прокидається з `ContractHealthCheckService`, парситься назад у Date + forward у сервіс для damage за ту ж добу [ARCH.46]), **`verdict_params`** (опц. Hash — ЗАМОРОЖЕНЕ ПРАВО ПОДІЇ [E.67]: `stress_threshold` · `slash_gamma` · `penalty_factor_max`, знімок `BlockchainBurningService.frozen_verdict_law` у мить РІШЕННЯ). 🔴 Ключі РЯДКОВІ навмисно — Sidekiq `strict_args` не пропускає символи через JSON-межу, і символьний хеш упав би вже на enqueue |
| **Сервіси** | `BlockchainBurningService.call` (повертає `:slashed`/`:frozen`/`nil`; **[ARCH.45]** intent-marker + in-flight slash guard проти double-burn — деталі §4) |
| **Side Effects** | **Лише на `:slashed`:** `MaintenanceRecord` (decommissioning). На `:frozen` (positive-A gate АБО no-data magnitude [ARCH.46], SLASH-1 §3.2) — без надгробка (Field-Audit алерт уже піднято сервісом). ⚠️ Броадкастів воркер більше не має: `CONTRACT_SLASHED` слався в `contract_status_badge_{id}`, якого не рендерить жодна сторінка (UI.4). |

#### `InsurancePayoutWorker`

| Параметр | Значення |
|----------|----------|
| **Черга** | `critical` |
| **Retry** | 10 |
| **Тригер** | **[INS.1 dual-trigger]** Daily-оракул (`InsuranceOracleWorker`) лише ОЗБРОЮЄ кандидата (`:triggered`), payout НЕ enqueue. Settlement (Trigger-2) — `Dclimate::VerificationService` (fire_confirmed → знаходить `:triggered`) + recovery sweep `InsurancePayoutRecoveryWorker` (cron `15,45 * * * *`). 🔴 **⛔ Автоматичного settlement сьогодні НЕ БУВАЄ:** постачальника зрізано ⚖️ 2026-09-05, служба стоїть за `configured?`-гейтом і тихо виходить, тож `fire_confirmed` не приходить ЖОДНОГО разу — рухає виплату лише людський Field-Audit (імʼя класу — названий борг, [`00_07`](00_07_Action_Plan_Tracker) S3.2) |
| **Вхід** | `insurance_id` (Integer) |
| **Сервіси** | `Etherisc::ClaimService.new(insurance).claim!` (при `uses_etherisc?`) або `BlockchainMintingService.call` |
| **Side Effects** | **[INS.1]** Майстер-прапор `:parametric_insurance_oracle_enabled` (kill-switch, default off → no-op). **Dual-trigger gate** `awaiting_independent_confirmation?(insurance)` — payout лише за НЕЗАЛЕЖНИМ verified-підтвердженням **ВЛАСНОГО перилу поліса**, без нього → hold (basis-risk guard, [`05_05 §6`](05_05_Slashing_and_Risk_Policy)). ⚖️ **Периметри двох половин гейта РІЗНІ, і це присуд, не недогляд** ([INS.1] 2026-08-25): ТРИМАЮТЬ усі перил-алерти кластера (HOLD оборотний), ПЛАТИТЬ лише verified власного типу (виплата необоротна) — доти обидві половини були широкими, тож поліс від посухи виплатився б за доказом пожежі, бо `:verified` пише єдиний fire-only сайт. Дім пари перил⟷алерт — `ParametricInsurance::PERIL_CONFIRMING_ALERT`; симетричне звуження ВІДКИНУТО — воно зняло б працюючий гард. `insurance.pay!`, `BlockchainConfirmationWorker.perform_in(30.seconds, ...)`. Prometheus `INSURANCE_PAYOUT_ATTEMPTS/SUCCESS_TOTAL` (success-rate SLO). **[ARCH.45]** recovery-шлях + orphaned `:pending` Etherisc → `manual_review` (не сліпий re-claim) проти double-pay. **[ARCH.51]** Internal-mint двійник: `BlockchainMintingService` виключає лише `:confirmed`, тож прямий `.call` ре-мінтив би recovered `:sent`/`:processing` orphan → guard «re-submit ЛИШЕ `:pending`, інакше `escalate_to_review!`» (mint фліпає `:pending`→`:processing` у власному lock ДО broadcast, тож лише `:pending` гарантовано не-мінчений). **[INS.2]** Перед Internal-mint (лише Internal, **не** Etherisc) `Insurance::ReserveGate.call(insurance, current_tx_id:)` накладає systemic stop-loss: aggregate 24h correlated-event cap + reserve-adequacy (30d Internal-mint vs `DAO_TREASURY`-баланс × ratio), обидва пороги inert-default (`SystemParameter` 0=off). Breach → HOLD `manual_review` + `system_fault`-алерт (не незабезпечений mint); transient RPC (`:eval_error`) → **raise** (Sidekiq-retry, не permanent park — recovery-крон тягне лише `:triggered`). Поточна tx виключена з суми (no double-count); reserve-читання через спільний `Web3::Erc20Reader`-cache. |

#### `InsurancePayoutRecoveryWorker`

| Параметр | Значення |
|----------|----------|
| **Черга** | `critical` |
| **Retry** | 3 |
| **Тригер** | Sidekiq cron `15,45 * * * *` (`insurance_payout_recovery`, кожні 30 хв) |
| **Вхід** | — |
| **Side Effects** | Fan-out: `ParametricInsurance.status_triggered.find_each` → `InsurancePayoutWorker.perform_async(insurance.id)`. Страхувальна сітка для застряглих :triggered виплат (втрачений подієвий enqueue з Dclimate); re-enqueue безпечний — payout-воркер ідемпотентний (lock + status guard + double-spend) [S6.20]. |

#### `EcosystemHealingWorker`

| Параметр | Значення |
|----------|----------|
| **Черга** | `critical` |
| **Retry** | 3 |
| **Тригер** | `MaintenanceRecord` `after_create_commit :trigger_ecosystem_healing!` — БЕЗУМОВНО, на кожен створений запис. ⚠️ Пускач — НЕ закриття `EwsAlert`: закриття тривоги є КРОКОМ 4 цього воркера, а не його пускачем, і алерту в записі може не бути взагалі (`belongs_to :ews_alert, optional: true`) |
| **Вхід** | `record_id` (Integer, MaintenanceRecord) |
| **Сервіси** | — |
| **Side Effects** | `actuator.mark_idle!` (при repair), `tree.decommission!` (при decommissioning), `alert.resolve!` — усі в одній транзакції, тож крах життєвого циклу відкочує й закриття тривоги. 🔒 **Доказ Кат-A (`EwsAlert::CATEGORY_A_EVIDENCE_TYPES`) привʼязка НЕ гасить — незалежно від автора запису** [SLASH-1, ⚖️ делеговано 2026-09-22]: `positive_a?` читає лише незакритий доказ, і закриває його свідома дія платформи, а не побічний ефект запису; звʼязок «запис ↔ тривога» лишається (політика — [`05_05 §3.2`](05_05_Slashing_and_Risk_Policy)). Доти закриття було безумовним щодо ТИПУ. ⛔ **Двох дій воркер більше НЕ робить, і обидві заборони несучі.** (1) **`mark_seen!` знято** [ARCH.109, 2026-08-25]: крок був безумовний, на будь-якому `maintainable`, і писав `last_seen_at = NOW()` через `update_all` — тобто ЛЮДСЬКИЙ запис штампував МАШИННИЙ канал живості, з якого виводять вердикт `hardware_pulse_confirmed?` [UI.7], `Tree.silent` [SILENCE-1] і `fresh_signal?` [ARCH.99]. Ланцюг замикала одна людина двома кліками: подала форму → платформа проставила пульс → підтвердила «залізо відгукнулось». Дім правила — картка `mark_seen!` у [`04_01 §2`](04_01_Data_Models_and_Entities). (2) **`declare_deceased!` знято** [E.20, ⚖️ 2026-08-25]: смерть дерева, як і CORC-паспорт, тепер оголошує `MaintenanceRecord#attest!` — обидві незворотні ланки за ОДНИМ незалежним підписом ([`04_01 §7`](04_01_Data_Models_and_Entities), картка `attested_by_id`). |

---

### 📡 Downlink — Команди на Пристрої

#### `ActuatorCommandWorker`

| Параметр | Значення |
|----------|----------|
| **Черга** | — (не джоба: push-доставки CMD немає — [`00_07`](00_07_Action_Plan_Tracker) FW.60) |
| **Retry** | — |
| **Тригер** | — (статичний хелпер `broadcast_command_state_static`) |
| **Вхід** | `command` (`ActuatorCommand`) |
| **Сервіси** | — |
| **Side Effects** | Не джоба: Королева вхідного слухача не має, а швидкі ретраї push-у в CGNAT-діру `fail!`'или б наказ ДО першого poll'а — що джоби не існує, стереже пін `spec/workers/actuator_command_worker_spec.rb`; доставку веде `Downlink::PendingQueueService`: при видачі в poll-відповідь — лише `dispatch!`, а `mark_active!`→`acknowledge!`→`ResetActuatorStateWorker` чекають спостереженої луни `?cmd=` ([`00_07` FW.63](00_07_Action_Plan_Tracker)). Живий — `broadcast_command_state_static` — і після UI.4 (2026-07-27) він **єдина** точка броадкасту статусу команди на весь тракт: його кличуть і poll-сервіс (успіх **і** обидва fail-шляхи), і `ResetActuatorStateWorker`, і свіп застарілих шлюзів ([ARCH.75]). |

#### `ResetActuatorStateWorker`

| Параметр | Значення |
|----------|----------|
| **Черга** | `downlink` |
| **Retry** | 3 |
| **Тригер** | `Downlink::PendingQueueService#observe_delivered_command!` → `ResetActuatorStateWorker.perform_in(duration_seconds, ...)` на ЛУНІ `?cmd=` (FW.63), не при видачі CMD у poll-відповідь: видача лише `dispatch!`, а підтвердження й Reset-план чекають спостереженої доставки |
| **Вхід** | `command_id` (Integer) |
| **Сервіси** | — |
| **Side Effects** | `actuator.mark_idle!`, `command.confirm!` — а наказ, що вже не проходить власну валідацію (стелю актуатора знизили після луни), закривається тим самим `confirmed` повз неї (`ActuatorCommand#force_close_unpersistable!`, ручний слід ARCH.57), інакше RecordInvalid відкочував би `mark_idle!` і актуатор висів би `active`. **[ARCH.58]** `mark_idle!` лише коли наказ ВОЛОДІЄ поточним вікном — тобто на актуаторі немає `:acknowledged`, отриманого СТРОГО пізніше: під poll-семантикою кілька наказів видаються підряд, кожен переозброює власний Reset, тож найстаріший таймер приходив першим і обривав вікно найновішого. «Пізніше» = початок вікна `ActuatorCommand#window_start_at` (луна `executed_at`, запасна `sent_at`; один дім мітки, від неї ж і кінець вікна сторожа) — бо обидві сусідні осі хибні: за `sent_at` перевиданий після втраченої 2.05 наказ (ранній `sent_at`, пізніша луна) програвав сусідові, і Reset сусіда гасив актуатор посеред його вікна; за КІНЦЕМ вікна override-STOP (1 с), отриманий останнім, вважав би себе витісненим OPEN'ом, що працював до нього, і актуатор лишався б `active` до години (обидва — 2026-09-28, друге — адверсарне ревʼю). Сторож безпеки питає інше й законно бере найпізніший кінець вікна (картка нижче). Строгість порівняння несуча (при включному два накази з однаковою міткою вважали б одне одного пізнішими — не закрив би ЖОДЕН). Витіснений наказ усе одно закривається, просто без `mark_idle!`. Наказ у `:sent` свідомо НЕ фейлиться: він у `.pending`, тож наступна poll-видача його перевидасть, а підтвердить лише луна (мертвий шлюз — інша діагностика, ARCH.54). Turbo broadcast **делегується** в `ActuatorCommandWorker.broadcast_command_state_static` — до 2026-07-27 тут жила ДРУГА, незалежна реалізація того самого броадкасту (з іншим обчисленням organization), тож будь-яка правка форми мусила лягати у два місця. Тепер стрім (`[actuator, :commands]`), ціль (`command_status_frame_{id}`) і payload (клас 2, [`04_04 §8.1а`](04_04_Phlex_UI_and_Tailwind)) описані рівно один раз. Друга половина (кард актуатора) знята UI.4 того ж дня: цілила в `actuator_card_{id}`, а `Actuators::Card` рендерить `actuator_{id}`. |

#### `ActuatorSafetySweepWorker`

| Параметр | Значення |
|----------|----------|
| **Черга** | `downlink` |
| **Retry** | 2 · cron `12,42 * * * *` |
| **Тригер** | Sidekiq-cron — **[ARCH.58]** сторож загубленого сліду. Черга `downlink`(4), а НЕ `alerts`(2) як у сусідніх dead-man switch'ів — це доменна приналежність, НЕ механіка доставки: STOP їде не Sidekiq-чергою, а рядком БД, який синхронно віддає CoAP-демон при poll'і. Каденс 30 хв — прагматичний компроміс: **нижньої межі частоти флашу не існує** (таймерний гейтований `cache_count > 0 \|\| ed25519_ready` — мовчазна legacy-Королева не флашить ніколи), а на завантаженому кластері частіший прохід доставляв би STOP раніше |
| **Вхід** | — |
| **Сервіси** | Немає — `Actuator.active` + AASM |
| **Side Effects** | Актуатор числиться `active` довше за вікно **найновішої** своєї команди (кінець вікна — `ActuatorCommand#estimated_completion_at`, від луни `executed_at`, плюс `STUCK_MARGIN`; «найновіша» — з найпізнішим кінцем вікна, консервативно: жодного хибного залипання, поки будь-яке законне вікно відкрите; supersession Reset'а читає ту саму мітку, але питає «хто отриманий останнім» — картка вище) → (1) override-`STOP` у чергу, але ЛИШЕ коли живих pending немає (інакше `cancel_pending_for_actuator!` знищив би аварійні чанки поливу; «живі» = `.pending` МІНУС протерміновані — труп фейлиться аж при poll-видачі й інакше глушив би ногу назавжди); (2) загублені `:acknowledged`-накази → `fail!` з причиною (**НЕ** `confirm!`: виконання не доведене); наказ, що вже не проходить власну валідацію (стелю знизили після луни), — тим самим `failed` повз неї (`ActuatorCommand#force_close_unpersistable!`), бо інакше RecordInvalid відкочував би весь набір щопроходу й актуатор висів би `active` без алерту; (3) `deactivate!`; (4) критичний `EwsAlert(actuator_stuck)` з дедупом по `message_params ->> 'actuator_id'` (per-actuator, бо на кластері їх кілька — cluster-scoped guard глушив би сусідів). Машинного resolve НЕМА свідомо: фізичний стан пристрою невідомий. Метрика `actuator_stuck_recovered_total` — **counter без gauge-двійника**: sweep стан усуває, тож «скільки зараз залипло» читалось би вічним нулем. Rescue НА ЗАПИС — один проблемний актуатор не обриває прохід. ⚠️ **Стеля:** фізичного закриття не дає (актуаторної прошивки не існує — [`03_02 §6`](03_02_Queen_Gateway_Firmware), `CMD:STOP` = forward-контракт як і `duration_seconds`); клас «втрачена 2.05» закрито луною ([`00_07` FW.63](00_07_Action_Plan_Tracker)): недоставлений наказ лишається `:sent` і перевидається, `confirmed` без луни не виникає; обернену стелю — доставку доведено, а підтвердження не збереглось, тож наказ `failed` без Reset і актуатор не `active` — цей sweep не бачить за побудовою (механізм і стеля — картка `Downlink::PendingQueueService`). Реальна цінність сьогодні: розчакловує актуатор ДЕТЕРМІНОВАНО (до цього виходи були лише випадкові — акт ремонту через `EcosystemHealingWorker` або наступний EWS-інцидент, чий `insert_all` минає readiness-гейт; команда від людини не вміла, бо гине при створенні) + чесний слід у ARCH.57-ланцюзі. ⚠️ Друга стеля вужча, ніж здається: витіснений наказ закриває сам Reset (else-гілка), а якщо загублено ОБИДВА Reset'и — актуатор лишається `active` і прохід закриє обидва. Вічно висить лише комбінація «мій Reset загублено, чужий спрацював»: актуатор уже `idle`, а прохід сканує тільки `Actuator.active`. |

---

### ⚖️ Default — Агрегація та Токеноміка

> ⚠️ **SSOT Note:** `DailyAggregationWorker`, `InsightGeneratorOrchestratorWorker` та `GenerateClusterInsightWorker` використовують чергу `low`, а не `default`. Вони розміщені тут для збереження логічної групи "добовий цикл". Черга вказана коректно в таблицях. `ClusterHealthCheckWorker` та `PartitionMaintenanceWorker` використовують чергу `default` (коректно).

#### `DailyAggregationWorker`

| Параметр | Значення |
|----------|----------|
| **Черга** | `low` |
| **Retry** | 3, unique_for: 24 години |
| **Тригер** | Sidekiq cron: щодня 01:00 UTC |
| **Вхід** | `date_string` (String ISO8601, опціонально — default вчора UTC) |
| **Сервіси** | `InsightGeneratorOrchestratorWorker.perform_async(target_date.to_s)` |
| **Side Effects** | → `InsightGeneratorOrchestratorWorker` (batch); його колбек `InsightBatchCallbacks#on_success` → `ClusterHealthCheckWorker` у проді не виконується (§11 DOC-R.10) — арбітраж запускає cron 02:00 UTC. При відсутності телеметрії: `EwsAlert` GLOBAL_BLACKOUT для кожного активного кластера — **тільки в будні дні** (`target_date.on_weekday?`); вихідні мовчки ігноруються. |

> **[S6.8] Weekend Telemetry Blackout — обґрунтування поведінки:**
>
> Система НЕ генерує GLOBAL_BLACKOUT алерти на вихідних (`Saturday`/`Sunday`). Це by design:
> 1. **Сезонні паттерни EBFC:** Узимку потужність комірки падає (холод, менше глюкози в соку), delta_t збільшується, і Soldier може не мати достатньо енергії для TX кожну годину. У вихідні дні зниження телеметрії — очікувана поведінка.
> 2. **False positive reduction:** Оператори (foresters) не на зміні у вихідні — масові false alarm алерти створюють "alert fatigue" і знижують довіру до EWS системи.
> 3. **Телеметрія НЕ втрачається:** Пакети від Soldiers/Queens продовжують надходити і обробляються через `UnpackTelemetryWorker` як зазвичай. Лише BLACKOUT-алерт (відсутність даних за весь день) не генерується.
> 4. **Агрегація продовжується:** Якщо дані ІСНУЮТЬ у вихідні — `InsightGeneratorOrchestratorWorker` запускається нормально. Пропускаються лише blackout-алерти.
>
> Код: `app/workers/daily_aggregation_worker.rb` — `if target_date.on_weekday?`

#### `InsightGeneratorOrchestratorWorker`

| Параметр | Значення |
|----------|----------|
| **Черга** | `low` |
| **Retry** | 3, unique_for: 24 години |
| **Тригер** | `DailyAggregationWorker` (після перевірки наявності телеметрії) |
| **Вхід** | `date_string` (String ISO8601, опціонально — default вчора UTC) |
| **Що робить** | Визначає кластери з даними за день через `InsightGeneratorService#cluster_baselines` (один SQL-запит). Створює `Sidekiq::Batch`, реєструє `InsightBatchCallbacks`, розбиває кластери на чанки по `CLUSTER_BATCH_SIZE = 100` та enqueue `GenerateClusterInsightWorker` для кожного чанку. Ідемпотентність — на рівні child-воркерів (per-cluster delete+insert). |
| **Side Effects** | Sidekiq Pro Batch → N × `GenerateClusterInsightWorker`. Після успіху всіх чанків: `InsightBatchCallbacks#on_success`. |

#### `GenerateClusterInsightWorker`

| Параметр | Значення |
|----------|----------|
| **Черга** | `low` |
| **Retry** | 3 |
| **Тригер** | `InsightGeneratorOrchestratorWorker` (всередині `Sidekiq::Batch`) |
| **Вхід** | `cluster_ids` (Array<Integer>), `date_string` (String ISO8601) |
| **Що робить** | Викликає `InsightGeneratorService#process_cluster_batch(cluster_ids)` — обробляє чанк кластерів: per-cluster delete+insert `AiInsight`, fraud detection, евристичний `stress_index` (⛔ ML-шар знято — картка `InsightGeneratorService` вище), денормалізація `latest_stress_index`. |
| **Side Effects** | Оновлення `AiInsight`. `AlertDispatchService.create_fraud_alert!` при виявленні фроду. |

#### `InsightBatchCallbacks` _(Sidekiq Batch Callback — not a Worker)_

| Параметр | Значення |
|----------|----------|
| **Файл** | `app/callbacks/insight_batch_callbacks.rb` |
| **Тип** | Sidekiq Pro Batch callback клас (не Worker; живе у `app/callbacks/`, не `app/workers/`) |
| **Тригер** | `InsightGeneratorOrchestratorWorker` (реєструє через `batch.on(:success, InsightBatchCallbacks, "date" => ...)`) |
| **`on_success`** | Спрацьовує тільки якщо **всі** `GenerateClusterInsightWorker` jobs завершились успішно. Запускає РІВНО одне: `ClusterHealthCheckWorker.perform_async(date_string)` — аудит NaaS-контрактів. ⛔ Рядкового cleanup тут БІЛЬШЕ НЕМАЄ (⚖️ 2026-08-21 — ретеншн робить лише дроп партицій, [`04_01 §11`](04_01_Data_Models_and_Entities)); ⛔ fan-out страхового оракула теж — він переїхав ВСЕРЕДИНУ `ClusterHealthCheckWorker` [ARCH.59, 2026-08-25], бо цей колбек у проді не виконується (DOC-R.10 вище), а той воркер має власний cron. Носій обох зняттів — негативні піни у `spec/callbacks/insight_batch_callbacks_spec.rb`. |

#### `ClusterHealthCheckWorker`

| Параметр | Значення |
|----------|----------|
| **Черга** | `default` |
| **Retry** | 3 |
| **Тригер** | Sidekiq cron `0 2 * * *` (`cluster_health_arbitration` у `config/sidekiq.yml`) — **єдиний живий тригер**. `InsightBatchCallbacks#on_success` (після всіх `GenerateClusterInsightWorker` чанків) у проді не виконується — `sidekiq-pro` поза Gemfile (§11 DOC-R.10); озброїть його лише активація Pro ([`00_07`](00_07_Action_Plan_Tracker) ARCH.59). |
| **Вхід** | `date_string` (String ISO8601, опціонально). Якщо `nil` — **уся ітерація бере ОДНУ добу**, `AiInsight.reporting_date` [ARCH.100]. ⚠️ Доти кожен кластер брав власну `local_yesterday`, і для поясів західніше UTC−2 нічний крон читав добу, якої агрегатор не писав: `health_index` затирався фальшивою 1.0, вердикт ставав `:blackout` (Field Audit + невиплачена Celo-винагорода) на здоровому лісі. |
| **Сервіси** | `contract.check_cluster_health!(target_date)` → `ContractHealthCheckService` (повертає verdict `:healthy`/`:degraded`/`:blackout`/`:insufficient_sample`/`:skipped`) |
| **Side Effects** | [SLASH-1] Гілкує за **verdict** (не за `status_breached?` — breach тепер асинхронний, лише на реальному positive-A слешингу): `:healthy` → `CeloRewardWorker.perform_async`; `:degraded`/`:blackout` → лог, **без винагороди** (деградований/blackout кластер на адъюдикації cause-gate). Enqueue burn на `:degraded` робить сам `ContractHealthCheckService`. Оновлює `cluster.health_index` — і [ARCH.84] **без інсайту за добу пише явний `NULL`** («не виміряно»), а не вигадану 1.0. ⛔ Форма, яку тримав сусід `ClusterEntropyAnalyzerWorker` (`return if score.nil?` — ПРОПУСТИТИ запис), сюди НЕ переноситься (⚠️ той воркер знято — приклад лишається як ІСТОРІЯ ФОРМИ, живої адреси не має): цю колонку переписує щонічний `Cluster.find_each`, тож пропуск лишав би вчорашнє число на сьогоднішній темряві. **⚠️ Double-trigger caveat:** callback + cron можуть викликати worker двічі на день для тих самих кластерів. Захист — на рівні `Celo::CommunityRewardService`: **[ARCH.50]** dedup на ЛОГІЧНИЙ `reward_date` ВСЕРЕДИНІ Kredis-lock (раніше dedup будувався по `created_at` ≠ audit-день → запит НЕ знаходив свій рядок → детермінований 10 cUSD/день double-pay; виправлено), див. §10. ⊕ **[INS.1 / ARCH.59, 2026-08-25] Останнім кроком — `enqueue_insurance_oracle(target_date)`:** per-cluster fan-out `InsuranceOracleWorker` по кластерах з активними страховками, за прапором `:parametric_insurance_oracle_enabled` (kill-switch, default off → no-op). Дім переїхав сюди з `InsightBatchCallbacks`, бо там він був єдиним enqueue-сайтом воркера, а той колбек у проді не виконується (DOC-R.10). Ланка нічого не додала до розкладу — вона успадкувала cron-дублера цього воркера, і ту саму добу, якою вище судився контракт (розходження дат тут дало б оракулові порожню вибірку, невідрізненну від «даних немає» [ARCH.100]). |

#### `InsuranceOracleWorker`

| Параметр | Значення |
|----------|----------|
| **Черга** | `default` |
| **Retry** | 3 |
| **Тригер** | **[INS.1]** `ClusterHealthCheckWorker#enqueue_insurance_oracle` — per-cluster fan-out за прапором `:parametric_insurance_oracle_enabled`. 🔴 **Доти тригером був `InsightBatchCallbacks#on_success`, і це означало НУЛЬ досяжних enqueue** (Batch-колбек у проді не виконується, DOC-R.10) — тобто фліп kill-switch нікого не озброював. Переїзд [ARCH.59, 2026-08-25] дав ланці пускача з власним cron `0 2 * * *`. |
| **Вхід** | `cluster_id`, `date_string` (опц.) |
| **Сервіси** | `ParametricInsurance#evaluate_daily_health!` (Trigger-1 — **arm-кандидат**, НЕ payout) для кожної активної страховки кластера |
| **Side Effects** | Озброює `:triggered`-кандидатів + `EwsAlert(:field_audit)`; per-insurance-збій ізольований (`rescue` → log → next). Kill-switch re-check на вході. Per-cluster fan-out тримає планетарний масштаб (як `InsightGeneratorOrchestratorWorker`). |

#### `PartitionMaintenanceWorker`

| Параметр | Значення |
|----------|----------|
| **Черга** | `default` |
| **Retry** | 3 |
| **Тригер** | Sidekiq cron: щодня (рекомендовано 00:30 UTC, перед `DailyAggregationWorker`) |
| **Вхід** | — |
| **Сервіси** | — (пряма робота з `ActiveRecord::Base.connection`) |
| **Side Effects** | `CREATE TABLE IF NOT EXISTS ... PARTITION OF ...` для таблиць `telemetry_logs`, `gateway_telemetry_logs`, `blockchain_transactions`. Перевіряє та створює партиції для попереднього, поточного та наступного місяця (формат: `{table}_y{YYYY}m{MM}`). DDL-операція ідемпотентна — повторний запуск безпечний. Phase 7 додав `Sentry.capture_exception` у `rescue` блок. ⚠️ Не заради `no partition of relation` — той не стається (`_default`-лист ловить рядок); справжня ціна — `PG::CheckViolation` на наступному проході, незворотно ([`00_07`](00_07_Action_Plan_Tracker) ARCH.70). |

---

### 🔗 Web3 Critical — Часочутливий Блокчейн

#### `BlockchainConfirmationWorker`

| Параметр | Значення |
|----------|----------|
| **Черга** | `web3_critical` |
| **Retry** | 10, unique_for: 10 хвилин |
| **Тригер** | `BlockchainMintingService`, `BlockchainBurningService`, `InsurancePayoutWorker` |
| **Вхід** | `tx_hash` (String) |
| **Сервіси** | — |
| **Side Effects** | `eth_get_transaction_receipt` (Polygon RPC). 🔑 **Спершу `settled, actionable = txs.partition(&:status_confirmed?)` [2026-09-07]** — скоуп виключає лише `:manual_review` [ARCH.115], тож повторний прогін бачить і термінальні рядки, а `confirm` (на відміну від `fail`) з `:confirmed` не переходить; дім розбору — [`04_01`](04_01_Data_Models_and_Entities) картка `BlockchainTransaction`. При `0x1`: `actionable.each(&:confirm!)` у транзакції (вже-`confirmed` тихо пропускаються — це повторний прогін). При revert: `actionable.each { fail! }`, а `settled.any?` → **гучний лог розбіжності з переліком id і НУЛЬ автоматичних дій** (рядок `confirmed` при revert-квитанції = ланцюг ⊥ наш стан, не повтор). **[M2]** `fail!` для mint-tx звільняє `locked_balance` через AASM `fail`-hook — дискримінатор `locked_points`). Retry при pending (ще в мемпулі). **[MEMPOOL LIMBO GUARD]** `sidekiq_retries_exhausted` handler: при вичерпанні всіх 10 ретраїв (~15-20 хвилин поллінгу) делегує до `MintingRollbackService.call(transactions: BlockchainTransaction.where(tx_hash:, status: :sent))`. Запобігає зависанню транзакцій у статусі `:sent` з замороженим `locked_balance` після потрапляння job у Sidekiq Dead queue. |

#### `StuckSentTransactionSweeperWorker`

| Параметр | Значення |
|----------|----------|
| **Черга** | `web3` |
| **Retry** | 3, unique_for: 9 хвилин |
| **Тригер** | Cron `5,35 * * * *` (кожні 30 хв) |
| **Вхід** | — |
| **Side Effects** | **[ARCH.55]** Re-arm `BlockchainConfirmationWorker` для tx, що застрягли в `:sent` довше 15 хв (`sent_at < 15.minutes.ago`) — клас, який ConfirmationWorker-`retries_exhausted` не ловить: OOM/евікшн ПІД ЧАС поллінгу (pending-discovery дивиться лише pending/processing; `MintingRollbackService` — тільки з `retries_exhausted`). **Скоуп = `blockchain_network: "evm"` only** — ConfirmationWorker Polygon-специфічний; Solana/Celo `:sent` без фільтра летіли б у чужий поллер (15-20 хв змарнованого RPC + хибний `manual_review`; Solana/Celo мають власні reconcile-шляхи). Ключ на `sent_at` (broadcast-момент), НЕ `created_at` (момент НАМІРУ: рядок буває довго `:pending` до відправки — KYC-skip, circuit-HOLD, накопичення колектора). Дедуп по tx_hash з earliest created_at (partition-prune); safety-cap `BATCH_LIMIT` re-arm'ів за прохід. Покриває mint/burn/insurance (спільний ConfirmationWorker). 🔴 **Ідемпотентність дубля з живим поллером НЕСЕ СПОЖИВАЧ, а не подія** (інцидент canopy 2026-09-07). ⛔ Форма «= AASM `confirm` (одноразовий; дубль → `InvalidTransition` → retry → **no-op**)», що класифікує цей виняток як нешкідливий, хибна в обох половинах: «одноразовий/no-op» справдився лише в БД і лише на ОДНОРІДНОМУ батчі (441 подія Sentry + 47 джоб у DeadSet на ОДНОМУ `tx_hash` — тобто в черзі це драбина, не no-op); а «безпечно» було **хибним**, бо `confirm!` викликається всередині `ActiveRecord::Base.transaction` по БАТЧУ, і на батчі зі ЗМІШАНИМИ станами виняток відкочував підтвердження СУСІДІВ — такий батч не сходився ніколи. Тепер `BlockchainConfirmationWorker` відсіює `status_confirmed?` рядки `partition`-ом ДО транзакції, тож винятку не виникає взагалі. ⛔ Не повертати міркування через exception-шлях: подія лишається одноразовою **навмисно** — її `before`-хук штампує `confirmed_at`, а по цій колонці `TreeChronicleService` сортує й датує хроніку дерева, тож самолуп переставляв би дату on-chain події на час retry ([`00_01 §1.1`](00_01_Vision_Mission_and_Roadmap) — відтворюваність). **[ARCH.45 :processing-orphan, 2026-07-05]** Другий прохід `escalate_stuck_processing!`: stale `:processing` (updated_at > 15 хв — `created_at` є моментом НАМІРУ, а рядок буває довго `:pending`, ARCH.52) → `escalate_to_review!` (`:manual_review`): крах між `transact("mint")` і `mark_as_sent` = ambiguous (мінт міг landed, tx_hash невідомий) → політика ARCH.48/M6, НІКОЛИ blind re-mint; double-mint і так неможливий (mint-шляхи фільтрують `:pending`), закрито observability/locked-balance хвіст. |

#### `CeloRewardReconcileWorker`

| Параметр | Значення |
|----------|----------|
| **Черга** | `web3` |
| **Retry** | 3, unique_for: 25 хвилин (Enterprise-шим, зараз no-op) |
| **Тригер** | Cron `25,55 * * * *` (кожні 30 хв) |
| **Вхід** | — |
| **Side Effects** | **[ARCH.64]** Escalate Celo reward-intent, що застряг у `:pending` (celo/cusd, `created_at ∈ [7д…30хв]ago`) → `escalate_to_review!` (`:manual_review`). Клас, який sibling'и не ловлять: transient RPC-timeout лишає intent `:pending` + re-raise → Sidekiq-retry бачить `:pending` у `reward_already_sent?` → dedup-skip, job "success" (**self-masking**, DeadSet мовчить); `CeloConfirmationWorker` reconcile озброюється лише для `:sent`, `StuckSentTransactionSweeperWorker`/`MintBatchCollectorService` = evm-only → Celo `:pending` без tx_hash був непокритий → тиха недоплата cUSD. **Money-safe**: tx_hash невідомий → on-chain-доля ambiguous → людська звірка на Celo explorer, НІКОЛИ blind re-pay (dedup через `reward_already_sent?`-включає-`:manual_review` тримає re-pay). Partition-pruned reload (`find_with_partition_pruning`); safety-cap `BATCH_LIMIT=500` (oldest-first). Видимість — `silkennet_blockchain_manual_review_depth` gauge + `sn-alert-manual-review-depth` (P1). |

#### `MintCarbonCoinWorker`

| Параметр | Значення |
|----------|----------|
| **Черга** | `web3_critical` |
| **Retry** | 5 |
| **Includes** | `Web3CircuitBreaker` — `with_circuit_breaker("polygon_rpc")` |
| **Тригер** | `OracleCallbacksController#create` (Chainlink DON webhook) або `TokenomicsEvaluatorWorker` (cron fallback) або `TokenomicsBatchCallbacks#on_success` |
| **Вхід** | `telemetry_log_id` (опціонально), `created_at_iso` (опціонально) |
| **Сервіси** | `BlockchainMintingService.call_batch` або `.call` |
| **Side Effects** | При вичерпанні ретраїв (`sidekiq_retries_exhausted`): з `telemetry_log_id` → таргетований `MintingRollbackService.call` (розблоковує `locked_balance`); БЕЗ аргументу (напр. `TokenomicsBatchCallbacks#on_success`) → глобальний sweep `BlockchainTransaction.where(status: [:pending, :processing]).limit(1000)` по ВСІХ гаманцях → `MintingRollbackService.call(transactions:)`. |
| **Idempotency** | `process_batch` повторно фільтрує `where(status: :pending)` отримані `batch_ids` ПЕРЕД `call_batch` — записи, що паралельний воркер уже перевів у `:processing`/`:sent` між pluck і викликом, тихо відкидаються (не доходять до RPC); порожній набір → достроковий вихід. Окремий шар ідемпотентності від Kredis-lock у сервісі. |

#### `IotexVerificationWorker`

| Параметр | Значення |
|----------|----------|
| **Черга** | `web3_critical` |
| **Retry** | 5 |
| **Includes** | `Web3CircuitBreaker` — `with_circuit_breaker("iotex_w3bstream")` |
| **Тригер** | `TelemetryUnpackerService` (після `commit_telemetry`) |
| **Вхід** | `telemetry_log_id`, `created_at_iso` (ISO8601 6 decimals) |
| **Сервіси** | `Iotex::W3bstreamVerificationService.new(log).verify!` |
| **Side Effects** | `log.update!(verified_by_iotex: true, zk_proof_ref:)`. → `ChainlinkDispatchWorker.perform_async`. |


#### `IotexBackfillWorker`

| Параметр | Значення |
|----------|----------|
| **Черга** | `low` · cron `7 * * * *` (`iotex_backfill`) |
| **Retry** | 1 — пропущений прохід не втрачає даних (наступний за годину), наполегливий ретрай купував би шум на тлі того самого зовнішнього збою |
| **Чому окремий воркер** | **[INF.22]** `IotexVerificationWorker` мав слід вичерпаних ретраїв, але спосіб відновлення був РУЧНИЙ re-enqueue — недосяжний рівно при sustained-outage. Клас «механізм ⟷ пускач»: механізм справний, слід справний, бракувало пускача; канон [`06_08 §2.2`](06_08_Resilience_and_Failover_Policy) крок 5 роками називав імʼя цього класу, якого не існувало |
| **Вхід** | — (свіп) |
| **Стелі** | `LOOKBACK_WINDOW` + `BATCH_LIMIT` — визначення ПРЕДМЕТА, не оптимізація: лог, незверифікований довше за вікно, є предметом ретеншену, а не recovery (прецедент `PERF.1` — «дешевший запит» не сміє міняти ВІДПОВІДЬ). Стеля проходу тримає `web3_critical` від заливання після довгого простою |
| **Side Effects** | `IotexVerificationWorker.perform_async(id_value, created_at.iso8601(6))` — ОБИДВІ координати обовʼязкові (`telemetry_logs` партиційований). Метрика `IOTEX_BACKFILL_REARMED_TOTAL` рахує ЛОГИ (`by:`), не проходи; у здоровому тракті нуль за побудовою → алерт `sn-alert-iotex-backfill-active`. ⚠️ НЕ money-блокер: PATH 2-мінт IoTeX не гейтить ([ARCH.53]), тож відстає ДОКАЗ походження, не емісія |
#### `ChainlinkDispatchWorker`

| Параметр | Значення |
|----------|----------|
| **Черга** | `web3_critical` |
| **Retry** | 5 |
| **Includes** | `Web3CircuitBreaker` — `with_circuit_breaker("chainlink_functions")` |
| **Тригер** | `IotexVerificationWorker` |
| **Вхід** | `telemetry_log_id`, `created_at_iso` |
| **Сервіси** | `Chainlink::OracleDispatchService.new(log).dispatch!` |
| **Side Effects** | `log.update!(chainlink_request_id:, oracle_status: "dispatched")`. |

---

### 🌐 Web3 — Стандартні Мультичейн

#### `PeaqRegistrationWorker`

| Параметр | Значення |
|----------|----------|
| **Черга** | `web3` |
| **Retry** | 5 |
| **Тригер** | При реєстрації нового дерева — **ОДИН** enqueue-сайт (`ProvisioningController#register`, після коміту [ARCH.59]). Фабричний шлях (`FactoryFlashing::TreeResolver`) enqueue СВІДОМО не робить (offline-хост) |
| **Вхід** | `tree_id` (Integer) |
| **Сервіси** | `Peaq::DidRegistryService.new(tree).register!` |
| **Активація** | **ACTIVATION-GATED [ARCH.119]** — `Peaq::DidRegistryService.configured?` гейтить і enqueue-сайт, і сам `perform`. Два гейти не дубль: перший стереже майбутні джоби, другий дренажить ті, що вже лежать у Redis із доби до гейта; воркер виходить WARN'ом, ніколи raise'ом |
| **Side Effects** | `tree.update!(peaq_did:)` під `with_lock` + повторна перевірка всередині. Ідемпотентний guard. ⚠️ На провалі НЕ пишеться нічого — `peaq_did` лишається `nil`, і саме він є outbox-маркером для `PeaqBackfillWorker` |

#### `PeaqBackfillWorker`

| Параметр | Значення |
|----------|----------|
| **Черга** | `low` · cron `56 4 * * *` (`peaq_backfill`) |
| **Retry** | 1 — пропущений прохід не втрачає даних (наступний завтра); наполегливий ретрай купував би шум на тлі того самого зовнішнього збою |
| **Чому окремий воркер** | **[ARCH.119]** У `PeaqRegistrationWorker` рівно ОДИН enqueue-сайт, тож вичерпані 5 ретраїв означали `peaq_did = nil` **назавжди** — другої нагоди не наставало, бо провіжн трапляється один раз. Клас «механізм ⟷ пускач»: реєстрація справна, ідемпотентність справна, пускача не існувало. |
| **Вхід** | — (свіп) |
| **Стелі** | `BATCH_LIMIT` 500 — стеля проходу тримає чергу `web3` від заливання після пізньої активації. ⚠️ **Вікна ре-арму НЕМА свідомо** (⊥ `IotexBackfillWorker::LOOKBACK_WINDOW`): DID є ПОСТІЙНОЮ ідентичністю, а не предметом ретеншену, тож дерево без нього лишається кандидатом скільки б не минуло. Скан тримає партіальний індекс `index_trees_pending_peaq_did` — виміряно, що без нього планувальник іде по всьому `trees_pkey` із фільтром, тобто O(флоту) щоночі |
| **Side Effects** | `PeaqRegistrationWorker.perform_async(id)` на кожне `trees.peaq_did IS NULL`. Метрика `PEAQ_BACKFILL_REARMED_TOTAL` рахує ДЕРЕВА (`by:`), не проходи; у здоровому тракті нуль за побудовою (реєстрація стається раз на провіжн) |

#### `CeloRewardWorker`

| Параметр | Значення |
|----------|----------|
| **Черга** | `web3` |
| **Retry** | 3 |
| **Includes** | `Web3CircuitBreaker` — `with_circuit_breaker("celo_cusd")` |
| **Тригер** | `ClusterHealthCheckWorker` (при healthy кластері) |
| **Вхід** | `cluster_id`, `target_date_string` |
| **Сервіси** | `Celo::CommunityRewardService.new(cluster, date).reward_community!` |

#### `CeloConfirmationWorker`

| Параметр | Значення |
|----------|----------|
| **Черга** | `web3` |
| **Retry** | 10 (`unique_for: 10.minutes` — на OSS-Sidekiq no-op, [`06_08 §2.5`](06_08_Resilience_and_Failover_Policy)) |
| **Includes** | `ApplicationWeb3Worker` (`within_rpc_limit`) |
| **Тригер** | `Celo::CommunityRewardService` — `perform_in(30.seconds, intent.id, created_at_iso)` після відправки cUSD |
| **Вхід** | `tx_id`, `created_at_iso` (партиційна підказка) |
| **Що робить** | Лише рядок `:sent`: receipt через `Web3::RpcConnectionPool.client_for("CELO_RPC_URL")` → `Web3::EvmReceiptClassifier` — `:confirmed` → `confirm!`, `:reverted` → `fail!` (re-payable наступного циклу), інакше `raise` на ретрай. Вичерпані ретраї → `escalate_to_review!` (double-pay guard: звірити на Celo explorer перед будь-яким re-pay). Картку дописано 2026-11-04 — воркер жив без неї; reconcile-сусід — `CeloRewardReconcileWorker` |

#### `SolanaMicroRewardWorker`

| Параметр | Значення |
|----------|----------|
| **Черга** | `web3` |
| **Retry** | 3 |
| **Includes** | `Web3CircuitBreaker` — `with_circuit_breaker("solana_spl")` |
| **Тригер** | `OracleCallbacksController#create` (Chainlink DON fulfillment callback, при `oracle_status == "fulfilled"`) |
| **Вхід** | `telemetry_log_id`, `created_at_iso` (опціонально) |
| **Сервіси** | `Solana::MintingService.new(log).mint_micro_reward!` |

#### `SolanaBatchPayoutWorker` [E.61]

| Параметр | Значення |
|----------|----------|
| **Черга** | `web3` |
| **Retry** | 3 |
| **Includes** | `Web3CircuitBreaker` — `with_circuit_breaker("solana_spl")`; `lock: :until_executed` |
| **Тригер** | Sidekiq cron `20 * * * *` (щогодини) |
| **Вхід** | — |
| **Сервіси** | `Solana::BatchPayoutService.call` → виплата накопиченого (поріг `solana_batch_threshold_usdc` > 0; **[ARCH.45]** in-flight reconcile + confirm-gated settle проти double-pay — деталі §10) |

#### `PuroEarthPassportWorker`

| Параметр | Значення |
|----------|----------|
| **Черга** | `web3` |
| **Retry** | 5 |
| **Тригер** | 🔴 **`MaintenanceRecord#attest!`** — САМ підпис другої пари очей (⚖️ founder 2026-08-24). ⚠️ Доти тригером був `EcosystemHealingWorker` безумовно, і це робило присуд «атестація перед CORC-заявкою» невиконуваним: атестатор мав рівно стільки часу, скільки живе джоба (`retry: 5` без власного `sidekiq_retry_in` = дефолтний бекоф Sidekiq ≈ 7–10 хв до DeadSet), тобто дедлайн, що селектує підпис не дивлячись. Healing-воркер тепер не ставить паспорт у чергу НІКОЛИ; гард «лише заатестоване» був би там мертвою гілкою (він біжить `after_create_commit`, коли підпис ще неможливий) |
| **Вхід** | `maintenance_record_id` (Integer) |
| **Ворота [E.20]** | `require_evidence!` ПЕРЕД Phase 1, ДВІ умови й два різні винятки: без фото → `MissingEvidence`, без незалежного підпису → `MissingAttestation` (raise, не тихий `return`). ⚠️ Порядок несучий: коли бракує обох, відповідь мусить бути про ФОТО, інакше оператор лагодить не те. ⊕ **Це ДРУГА лінія:** обидві умови вже гейтовані раніше (фото — валідацією на моделі, підпис — тим, що пускачем є `attest!`), тож фото-половина в проді майже недосяжна — вона стереже прямий enqueue з консолі та записи, старші за валідацію. ⛔ **Тип НЕ додається в `MaintenanceRecord#evidence_backed?`** — валідація там біжить на КОЖЕН `save` (форму `on: :create` відкинуто, [ARCH.91](00_07_Action_Plan_Tracker)), а обидва Puro-воркери роблять `update!` на вже-створеному записі; найгірше — `sidekiq_retries_exhausted` поллера кличе `escalate_biomass_passport!` усередині `rescue`, тож `RecordInvalid` полетів би незловленим і запис завис би в `:sent` назавжди з мертвим власним запобіжником. 🔴 Носій відмови обрано ВИМІРОМ: per-tree `EwsAlert(:field_audit)` тут зʼїдається — `TreeStalenessSweepWorker` закриває такі алерти для дерев поза `active`, а дерево вже `deceased`; cluster-level входить у `dark_cluster_ids` і осліпив би per-tree dead-man switch. Тому 5 ретраїв (фото ще можуть додати) → DeadSet + Sentry (`sn-alert-sidekiq-deadset`). ⊕ `declare_deceased!` (а з ним колбек `trigger_slashing_protocol`) спрацьовує в `MaintenanceRecord#attest!` [E.20] — тим самим підписом, що ставить цю джобу. ⊕ **[SEC.37, 2026-10-24] «Фото ще можуть додати» більше не правда:** пускач — `attest!`, тож запис тут уже засвідчений і замерз; доказ підписаної заявки не відновлюється — вихід лише НОВА заявка з фото й новим підписом (її `attest!` ставить джобу сам), а цей запис лишається без паспорта |
| **Сервіси** | Phase 1: `PuroEarth::PassportService.new(payload).anchor!` (on-chain anchoring → Polygon D-MRV Registry, стан `:sent`). Phase 2: `PuroEarthConfirmationWorker` (receipt-полл). Phase 3 — ЛИШЕ після `:confirmed`: `PuroEarth::RegistryApiService.new(payload, tx_hash:).submit!` (REST API → Puro.earth CORC) |
| **Side Effects** | `record.update!(biomass_passport_tx_hash:, biomass_passport_status: :sent)`. `PuroEarthConfirmationWorker.perform_in(30.seconds, record.id)` при `:sent`. `record.update!(puro_earth_corc_ref:)` при `:confirmed` (Phase 3 non-blocking: REST-збій не скасовує on-chain anchoring). `:failed`/`:manual_review` — термінальні для оркестратора. ⚠️ Позначена стеля: stuck-`:sent` sweep відкладено до активації шляху ([`00_07`](00_07_Action_Plan_Tracker) PERF.1) |

#### `PuroEarthConfirmationWorker`

| Параметр | Значення |
|----------|----------|
| **Черга** | `web3_low` (не money-path — кошти не заблоковані) |
| **Retry** | 10 (≈15-20 хв горизонт, дзеркало `BlockchainConfirmationWorker`; `unique_for: 10.minutes`) |
| **Тригер** | `PuroEarthPassportWorker` (Phase 2) — [PERF.1(д), 2026-08-20]: доти конфірмейшн-нога вела в `blockchain_transactions`, куди паспортний хеш не потрапляє ніколи |
| **Вхід** | `maintenance_record_id` (Integer) |
| **Сервіси** | `Web3::EvmReceiptClassifier.classify(receipt)` по `ALCHEMY_POLYGON_RPC_URL` (без reorg-depth gate — Polygon, не L1) |
| **Side Effects** | `:confirmed` → `confirm_biomass_passport!` + re-enqueue оркестратора (відкриває Phase 3). `:reverted` → `fail_biomass_passport!` (термінал; re-anchor = console). Pending → raise (retry). `retries_exhausted` → ФІНАЛЬНИЙ receipt re-check (прецедент ARCH.66: сліпий escalate записав би підтверджений анкер у `:manual_review`), лише все-ще-не-готовий/RPC-збій → `escalate_biomass_passport!` |

#### `MintBatchCollectorWorker`

| Параметр | Значення |
|----------|----------|
| **Черга** | `web3` |
| **Retry** | 3 |
| **Lock** | `until_executed` |
| **Тригер** | Sidekiq cron: `*/5 * * * *` (кожні 5 хвилин) |
| **Вхід** | — |
| **Сервіси** | `Treasury::MintBatchCollectorService.call` |
| **Side Effects** | Збирає pending TX та відправляє через `BlockchainMintingService.call_batch`. Gas savings ~30-40%. |

---

### 💤 Web3 Low — Не Критичний Блокчейн

#### `EthereumAnchorWorker`

| Параметр | Значення |
|----------|----------|
| **Черга** | `web3_low` |
| **Retry** | 5, unique_for: 7 днів |
| **Тригер** | Sidekiq cron: щопонеділка 03:00 UTC |
| **Вхід** | — |
| **Сервіси** | `Ethereum::StateAnchorService.new.anchor_to_l1!` |

#### `EthereumAnchorConfirmationWorker` [ARCH.66]

| Параметр | Значення |
|----------|----------|
| **Черга** | `web3_low` |
| **Retry** | 60, фіксований `sidekiq_retry_in { 180 }` (~3год горизонт — L1 slow-inclusion), unique_for: 3 год |
| **Тригер** | `perform_in(30s)` після `StateAnchorService` `:sent`; re-arm зі `StuckSentAnchorSweeperWorker` |
| **Вхід** | `anchor_id` |
| **Side Effects** | poll `eth_get_transaction_receipt` → `Web3::EvmReceiptClassifier` → `confirm!`/`mark_failed!`(+reverted-counter)/`:pending`-raise; **reorg-depth gate** (`ETHEREUM_ANCHOR_MIN_CONFIRMATIONS`=64). Exhausted → **фінальний receipt re-check** → confirm/fail, і лише все ще pending → `escalate_to_review!` (`:manual_review`; дзеркало `MintingRollbackService`). **Ніколи re-broadcast** (лише poll receipt; nonce персиститься перед broadcast — ARCH.66 companion). Дім — [`05_04 §5.1`](05_04_Ethereum_L1_State_Anchor) |

#### `StuckSentAnchorSweeperWorker` [ARCH.66]

| Параметр | Значення |
|----------|----------|
| **Черга** | `web3_low` |
| **Retry** | 3, unique_for: 55 хв |
| **Тригер** | Sidekiq cron: щогодини :40 |
| **Вхід** | — |
| **Side Effects** | re-arm `EthereumAnchorConfirmationWorker` для `EthereumAnchor.stuck_sent` (`:sent` >6год; read-only re-poll, reload-guard, `BATCH_LIMIT`). Backstop для загиблого поллера (OOM) — сам поллер не встиг escalate |

#### `EthereumAnchorSamplerWorker`

| Параметр | Значення |
|----------|----------|
| **Черга** | `web3_low` |
| **Retry** | 1 |
| **Тригер** | Sidekiq cron: `*/15 * * * *` |
| **Вхід** | — |
| **Side Effects** | Спостережуваність тижневого якоря у власному домі (не в `Treasury::MonitorService` — якір переживає зріз грошового шляху): ґейджі `ETHEREUM_ANCHOR_STUCK_SENT_DEPTH` · `ETHEREUM_ANCHOR_MANUAL_REVIEW_DEPTH` і штамп свіжості `ETHEREUM_ANCHOR_SAMPLE_TIMESTAMP` ПІСЛЯ обох глибин; газ гаманця якоря — `ORACLE_BALANCE` · `ORACLE_BALANCE_RATIO` під парою ethereum/anchor, `EwsAlert.oracle_balance_low!` нижче порога (`Ethereum::StateAnchorService.min_balance_wei`), `EwsAlert.oracle_balance_recovered!` на виміряному одужанні. Дві ноги з окремими голосами: збій на глибинах ковтається, і голос — штамп, що не просунувся (газ при цьому читається); збій читання балансу — `TREASURY_CHECK_ERRORS_TOTAL`, без обнулення ґейджів і без закриття алерту; будь-який інший збій газової ноги (поріг, запис алерту) летить у Sidekiq — саме його й дістає `retry`. Поріг нуль — «мінімуму не задано»: без відношення, виміряний баланс закриває алерт. Роль без бекенду підпису (якір не активовано) — газ мовчить. Механіка й правила — [`05_04 §5.1`](05_04_Ethereum_L1_State_Anchor) |

#### `HadronAssetRegistrationWorker`

| Параметр | Значення |
|----------|----------|
| **Черга** | `web3_low` |
| **Retry** | 5 |
| **Тригер** | ⛔ **ЖОДНОГО — воркер має НУЛЬ enqueue-сайтів** (переміряно 2026-08-25, [`00_07`](00_07_Action_Plan_Tracker) BIZ.11; «при активації NaasContract» спростовано — подія `activate` такого enqueue не має, тригер був вигаданий). Пускач = майбутній `Hadron::TokenizeForestPlotService`, свідомо не будується до присудів UNI.16 + BIZ.22 |
| **Вхід** | `naas_contract_id` (Integer) |
| **Сервіси** | `Polygon::HadronComplianceService.new.register_asset!(naas_contract)` |

#### `HadronKycVerificationWorker`

| Параметр | Значення |
|----------|----------|
| **Черга** | `web3_low` |
| **Retry** | 5 |
| **Тригер** | [KYC.1] `after_commit` на біндингу/зміні `crypto_public_address` (Organization / Wallet) |
| **Вхід** | `subject_type` ("Wallet"/"Organization" — whitelist), `subject_id` |
| **Сервіси** | `Polygon::HadronComplianceService` → `verify_wallet!` (wallet із власною адресою) / `verify_organization!` (custodial-бенефіціар) |
| **Side Effects** | Пише `hadron_kyc_status` (approved/rejected) на суб'єкті; custodial-wallet без власної адреси — skip (успадковує org-статус через `Wallet#kyc_approved_for_minting?`). Dev/no-key = simulate-approve; prod = raise (адресата не існує — [ARCH.118], [`05_01 §6`](05_01_Multichain_Architecture)), тобто «реальний API» тут описує НАМІР, не поверхню. Канон-гейт: [`05_02` — Крок E](05_02_Proof_of_Growth_Pipeline). |

#### `HadronKycReverifyWorker`

| Параметр | Значення |
|----------|----------|
| **Черга** | `web3_low` |
| **Retry** | 3, unique_for: 55 хвилин (Enterprise-шим, зараз no-op) |
| **Тригер** | Cron `50 * * * *` (щогодини) |
| **Вхід** | — |
| **Side Effects** | **[ARCH.65]** Re-enqueue `HadronKycVerificationWorker` для Wallet/Organization з `hadron_kyc_status="pending"` (з власною адресою, `updated_at > 1год`). Клас: `HadronKycVerificationWorker` (retry:5) НЕ має `sidekiq_retries_exhausted` + enqueue лише разово `after_commit` → Hadron API down усі 5 retry → Dead Set → KYC `"pending"` НАЗАВЖДИ → mint-gate `Wallet#kyc_approved_for_minting?` щоцикл тихо скіпає pending-tx бенефіціара. Idempotent auto-heal (повторний verify безпечний; скоуп лише `"pending"`, approved/rejected не чіпаємо); `BATCH_LIMIT=500` oldest-first проти thundering-herd на mass-recovery. Backlog-видимість — `silkennet_hadron_kyc_pending_depth` gauge. ⛔ **Преміса «Hadron API **down**» СПРОСТОВАНА [ARCH.118 · ARCH.119, 2026-09-04]: вимір дав НЕІСНУВАННЯ вендора, а не простій.** Механіка вище описана точно, але її СЕНС інший: єдиний рантайм-писач `approved` адресата не має, тож «auto-heal» переозброює драбину, якій нема куди дійти, а «тихо скіпає» описує не крайовий випадок, а ПОСТІЙНИЙ стан кожного бенефіціара — з власною адресою так само, як custodial (обидві гілки гарду чекають того самого писача). Лік розчеплено 2026-09-04 (⚖️ founder): ✅ **правду закрито відразу** — сім сайтів перестали стверджувати «вендор оживе», а `sn-alert-hadron-kyc-backlog` піднято `info → warning` (бенефіціар випадає щоцикл і сам не повернеться); ⚖️ **ПРИСУД 2026-09-04 — гейтувати ЗАРАЗ, і форма важливіша за строк** [ARCH.119]: гейт стоїть на `verification_reachable?` (не на `configured?` — дві осі, картка сервісу вище) і накриває РЕ-АРМ, **не прохід**. 🔴 `sample_pending_depth!` лишається безумовним, і це не деталь: він ЄДИНИЙ писач `silkennet_hadron_kyc_pending_depth`, а алерт `sn-alert-hadron-kyc-backlog` має `noDataState: OK` — гейт на всьому `perform` замовкнув би рівно тоді, коли беклог росте. Обидві половини мутаційно запінені окремими прикладами (наївна форма валить другий). Перейменування `hadron_*` лишається гейтованим вибором провайдера ([`BIZ.20`](00_07_Action_Plan_Tracker)) і з цією правкою не перетинається — ідентифікатори ⊥ потік керування. |

#### `TreasuryMonitorWorker`

| Параметр | Значення |
|----------|----------|
| **Черга** | `web3_low` |
| **Retry** | 3 |
| **Lock** | `until_executed` |
| **Тригер** | Sidekiq cron: `*/15 * * * *` (кожні 15 хвилин) |
| **Вхід** | — |
| **Сервіси** | `Treasury::MonitorService.call` |
| **Side Effects** | Оновлює Prometheus gauges (`ORACLE_BALANCE`, `ORACLE_BALANCE_RATIO`). Створює `EwsAlert` при критичних балансах. Логує `healthy/critical/error` counts. |

#### `Governance::ParameterSyncWorker`

| Параметр | Значення |
|----------|----------|
| **Черга** | `web3_low` |
| **Retry** | 3, unique_for: 24 hours |
| **Тригер** | Sidekiq cron: `30 3 * * *` (щоденно 03:30 UTC) |
| **Вхід** | — |
| **Сервіси** | `Eth::Contract` (ProtocolParameters ABI) через `Web3::RpcConnectionPool` |
| **ENV** | `PROTOCOL_PARAMETERS_CONTRACT_ADDRESS`, `ALCHEMY_POLYGON_RPC_URL` |
| **Side Effects** | [GOV.1] Зчитує 8 економічних on-chain параметрів (tokenomics/minting/insurance + slashing/alerts) з `ProtocolParameters.sol`. Fixed-point conversion (uint256/1e18 → BigDecimal). Порівнює з `SystemParameter` і оновлює змінені (source: `"governance"`, updated_by: `User.oracle_executioner`, `min_value`/`max_value` bounds) — out-of-bounds відхиляється (лог + `silkennet_governance_param_rejected_total`). 8 Lorenz-ключів — DCI-tripwire: WARN на голос, НЕ синхронізуються (FW.7 — [`05_06 §7`](05_06_Governance_and_DAO)). Timeout 10s per RPC call. |

---

### 🌱 Web3 Emission — Голова Мінт-DAG

> ⚖️ **[ARCH.59 «(a1)», founder 2026-11-04]** Голова емісії (`TokenomicsEvaluator` → `EvaluateTreeBatch` → `lock_and_mint!`) і її зонд — у `web3_emission`, найнижчій черзі грошового процесу: по той самий бік межі розщеплення, що й мінт. Ціна в одному процесі — голод `default`/`web3_*` відкладає емісію ([`06_08 §2.5`](06_08_Resilience_and_Failover_Policy)). Черга кожної картки нижче судиться `spec/quality/worker_card_queue_parity_spec.rb`.

#### `TokenomicsEvaluatorWorker`

| Параметр | Значення |
|----------|----------|
| **Черга** | `web3_emission` (⚖️ ARCH.59 «(a1)», founder 2026-11-04 — найнижча черга грошового процесу, [`06_08 §2.5`](06_08_Resilience_and_Failover_Policy)) |
| **Retry** | 3, unique_for: 60 хвилин ⊕ на OSS-Sidekiq `unique_for` — no-op (шапка воркера, [`06_08 §2.5`](06_08_Resilience_and_Failover_Policy)): голодна голова нашаровує цикли без дедупу |
| **Тригер** | Sidekiq cron: щогодини |
| **Вхід** | — |
| **Сервіси** | — |
| **Side Effects** | `Sidekiq::Batch` → `EvaluateTreeBatchWorker` по 1000 гаманців. Callback `TokenomicsBatchCallbacks#on_success`. |

#### `TokenomicsBatchCallbacks` _(Sidekiq Batch Callback — not a Worker)_

| Параметр | Значення |
|----------|-----------|
| **Файл** | `app/callbacks/tokenomics_batch_callbacks.rb` |
| **Тип** | Sidekiq Pro Batch callback клас (не Worker; живе у `app/callbacks/`) |
| **Тригер** | `TokenomicsEvaluatorWorker` (реєструє через `batch.on(:success, TokenomicsBatchCallbacks, ...)`) |
| **`on_success`** | Спрацьовує тільки якщо **всі** `EvaluateTreeBatchWorker` jobs завершились успішно. Запускає РІВНО одне: `MintCarbonCoinWorker.perform_async` (без аргументів — auto-discovery всіх pending BlockchainTransaction). ⛔ Семпл ARCH.94-детектора звідси ЗНЯТО [ARCH.59, 2026-08-25] — дім `MintStallProbeWorker` нижче; носій зняття — негативний пін у `spec/callbacks/tokenomics_batch_callbacks_spec.rb`. ⊕ ⚠️ **У проді не виконується:** Sidekiq Pro не куплено, і шим (`config/initializers/sidekiq_pro.rb`) лише дописує `on` в масив — розбір і дім семпла, що звідси переїхав, — картка `MintStallProbeWorker` нижче |

#### `MintStallProbeWorker`

| Параметр | Значення |
|----------|----------|
| **Черга** | `web3_emission` (⚖️ ARCH.59 «(a1)», founder 2026-11-04 — найнижча черга грошового процесу, [`06_08 §2.5`](06_08_Resilience_and_Failover_Policy)) |
| **Retry** | 1 — пропущений зріз не втрачає даних (наступний за годину), тож наполегливий ретрай купував би лише шум |
| **Тригер** | Sidekiq cron `55 * * * *` (`mint_stall_probe`) — **зріз ПЕРЕД наступним циклом емісії**, який стартує о `:00` |
| **Вхід** | — |
| **Сервіси** | — (читає One-Home предикат `TokenomicsEvaluatorWorker.eligible_wallets`) |
| **Side Effects** | `MINT_ELIGIBLE_UNMINTED_DEPTH.set(depth)` + `info`-рядок НАВІТЬ на нулі [PERF.1] — мовчазний прохід був би невідрізненний від приладу, який не біг, а на нулі метрика найцінніша. Нічого не мутує: це прилад, не гроші, тому `rescue StandardError` ковтає збій замість того, щоб валити розклад сусідів по черзі. ⊕ **Штамп свіжості** `MINT_STALL_PROBE_TIMESTAMP.set(Time.current.to_i)` — ПІСЛЯ виміру [ARCH.59 · S2.4, 2026-11-04]: зонд ділить FIFO з головою емісії, тож голод черги заморожує глибину, і лише штамп, що старіє, це видає (`sn-alert-mint-stall-probe-stale`, [`06_03 §2.8`](06_03_Prometheus_Observability)). |
| **Чому окремий воркер** | [ARCH.94 / ARCH.59] Семпл жив у `TokenomicsBatchCallbacks#on_success`, тобто в Batch-колбеці, який у проді не виконується — метрика стояла порожня від народження. Розбір — DOC-R.10 §11 вище. Ключове для будь-якої майбутньої правки: **час зрізу несучий** — `lock_and_mint!` виводить гаманець із eligible-множини синхронно в чанку, тож `:55` міряє залишок здорового годинного проходу; зсув часу змінить ЗНАЧЕННЯ метрики, не лише її свіжість. Алерт — `sn-alert-mint-stall-depth` ([`06_03 §2.8`](06_03_Prometheus_Observability)). |

#### `EvaluateTreeBatchWorker`

| Параметр | Значення |
|----------|----------|
| **Черга** | `web3_emission` (⚖️ ARCH.59 «(a1)», founder 2026-11-04 — найнижча черга грошового процесу, [`06_08 §2.5`](06_08_Resilience_and_Failover_Policy)) |
| **Retry** | 3 |
| **Тригер** | `TokenomicsEvaluatorWorker` (Sidekiq Pro Batch child) ⊕ під шимом Batch — контейнер без колбеків: дітей ставлять у чергу, `on_success` не настає (див. `TokenomicsBatchCallbacks`) |
| **Вхід** | `wallet_ids` (Array\<Integer>), `cycle_id` (String UUID) |
| **Сервіси** | — |
| **Side Effects** | `wallet.lock_and_mint!(points, threshold)` при `available_balance >= 10_000` (NET — [ARCH.94]). → `MintCarbonCoinWorker` (implicit через lock_and_mint!). |

### 📦 Low — Аудит та Зберігання

#### `AuditLogWorker`

| Параметр | Значення |
|----------|----------|
| **Черга** | `low` |
| **Retry** | 3 |
| **Тригер** | MRV.1 money-переходи + [ARCH.57] `Auditable#record_audit_trail!` (привілейовані дії: контракт/актуатор/роль/параметр/ротація/slash-вердикти) |
| **Вхід** | `attrs` (Hash для `AuditLog.create!`) + позиційний `archive` (default `true`) |
| **Сервіси** | — |
| **Side Effects** | `AuditLog.create!`; при `archive=true` (лише MRV.1 money-tx) — виставляє outbox-маркер `archive_requested_at` (INF.22 крок 11) → `FilecoinArchiveWorker.perform_async(log.id)`. [ARCH.57] `archive=false` (default концерну) = **chain-only**: більшість викликів сьогодні НЕ архівуються — security/ops-метадані не пінити на публічний IPFS; прямий `create!` factory/console маркер не ставить → теж поза периметром. |

> **🔗 Chain Integrity Invariant (Concurrency Guard).** `chain_hash` будується як SHA-256(previous_chain_hash | chain_payload) — це створює сувору залежність від порядку. Без серіалізації паралельні Sidekiq-потоки можуть прочитати один і той самий `AuditLog.last` для організації і утворити форки ланцюга. **Mitigation у коді** (`app/models/audit_log.rb`, [auditable]):
> 1. Single-row insert (`AuditLog.create!`): `before_create :compute_chain_hash` бере `pg_advisory_xact_lock(827549841, organization_id)` (transaction-scoped). Lock автоматично знімається при COMMIT/ROLLBACK — не потрібно `lock_release`. Паралельні організації не блокують одна одну (lock keyed на `organization_id`).
> 2. Bulk insert (`AuditLog.bulk_record!(entries)`): групує entries за `organization_id`, бере той самий advisory lock per org, обчислює послідовно chain_hash для кожного row перед `insert_all`. Один SQL батч, одна транзакція, нульовий fork ризик.
> 3. Інтеграційна перевірка `AuditLog.verify_chain_integrity(org_id)` доступна для семантичного аудиту й Filecoin verification (`{ valid: false, broken_at: id }` при будь-якому дефекті).
>
> **Чому advisory lock, а не `SELECT ... FOR UPDATE` / `Kredis.lock`:** advisory locks PG безкоштовні (in-memory у PG), не вимагають реального рядка-предка (на стадії genesis рядка немає), не залежать від Redis (Kredis fallback на Solid Cache додає latency). Transaction-scoped семантика гарантує авто-релізу при ROLLBACK через Sidekiq retry.

#### `FilecoinArchiveWorker`

| Параметр | Значення |
|----------|----------|
| **Черга** | `low` |
| **Retry** | 5 |
| **Тригер** | `AuditLogWorker` (лише `archive=true`-гілка — MRV.1 money-tx [ARCH.57]) |
| **Вхід** | `audit_log_id` (Integer) |
| **Сервіси** | `Filecoin::ArchiveService.new(audit_log).archive!` |
| **Side Effects** | [INF.22 крок 11] `sidekiq_retries_exhausted`-hook: вичерпаний archive (Pinata down 5×) інкрементить `FILECOIN_ARCHIVE_EXHAUSTED_TOTAL` — інакше тихо осідав у Dead Set → `ipfs_cid` NULL, sweep не бачить (self-masking клас ARCH.64/65). `FilecoinReconcileWorker` (:48) підбирає за outbox-маркером. |

#### `FilecoinReconcileWorker`

| Параметр | Значення |
|----------|----------|
| **Черга** | `low` |
| **Retry** | 3 |
| **Тригер** | Sidekiq cron: `48 4 * * *` (щодня 04:48 UTC, за 8хв після verification_sweep) |
| **Вхід** | — |
| **Сервіси** | re-enqueue `FilecoinArchiveWorker` |
| **Side Effects** | [INF.22 крок 11 — repair] Дренажить `AuditLog.pending_archive` (outbox-marked money/MRV без `ipfs_cid`; старші за `STALE_THRESHOLD=2h`, у вікні `LOOKBACK=30d`, oldest-first `BATCH_LIMIT=500`) → re-enqueue archive (ідемпотентно, БЕЗ reload-guard — нічого не пише сам). Інкрементить `FILECOIN_REPIN_TOTAL`; depth-gauge `FILECOIN_UNARCHIVED_DEPTH` семплить `Treasury::MonitorService` (15-хв — freshness проти restart-обнулення). Дзеркало ARCH.64/65. Канон: [`06_08 §2.2`](06_08_Resilience_and_Failover_Policy) крок 11. **[E.60 Фаза 1б] Друга нога:** re-enqueue `TelemetryArchiveBatchWorker` для `.reconcilable`-батчів (pending/build_failed > 2h) — backstop первинного enqueue + repair-шлях; терминали поза скоупом. |

#### `TelemetryArchiveBatchWorker` [E.60 Фаза 1б]

| Параметр | Значення |
|----------|----------|
| **Черга** | `low` |
| **Retry** | 5 (БЕЗ `unique_for` — шим no-op, а справжній dedup-skip = self-masking «success» без піну; конкурентні копії безпечні через CAS-термінали моделі) |
| **Тригер** | первинний enqueue при створенні batch-row (`Mrv::TelemetryArchiveBatchService`) + `FilecoinReconcileWorker`-backstop |
| **Вхід** | `batch_id` (Integer) |
| **Сервіси** | `Mrv::TelemetryArchiveBatchService.union_logs` (rebuild З ВІКОН, ніколи зі стемп-фільтра) · `Filecoin::ArchiveService.pin_json!` (One-Home Pinata) |
| **Side Effects** | Rebuild → звірка кореня → стемп `telemetry_logs.{archive_root, merkle_leaf}` (raw-SQL VALUES-join, per-slice created_at-межі = partition-pruning, ідемпотентно) → пін артефакту → `mark_pinned!`. Розбіжність: живі логи → `mismatch` (алерт + runbook [`06_08 §4`](06_08_Resilience_and_Failover_Policy)); листя < leaf_count → `retention_expired`; без tx → `superseded`; `build_failed` → repair-спроба (незабрані tx: вдалась → `repair!` → `pending` → пін, root off-chain-only; неможлива → `abandon_repair!` → `superseded`). Read-back'и tx ЗАВЖДИ з `txs_created_from/to`-межами (partition-pruning). `sidekiq_retries_exhausted`-hook: метрика `reason=pin` + `error_message` (стеля: окремого pin_failed-стану нема). Артефакт-формат/семантика — [`05_02 §E.60`](05_02_Proof_of_Growth_Pipeline); офлайн-верифікатор = `scripts/verify_archive_bundle.rb`. |

#### `FilecoinVerificationSweepWorker`

| Параметр | Значення |
|----------|----------|
| **Черга** | `low` |
| **Retry** | 2 |
| **Тригер** | Sidekiq cron: `40 4 * * *` (щодня 04:40 UTC) |
| **Вхід** | — |
| **Сервіси** | `Filecoin::VerificationService.new(audit_log).verify!` |
| **Side Effects** | [E.60] Озброєний content-CID guard: звіряє свіжо-заархівовані (24h) + random-вибірку старших архівів з IPFS. Mismatch → ERROR-лог + `FILECOIN_VERIFICATION_FAILURES_TOTAL{reason}`; gateway-флейк = unreachable (skip, без raise). Канон: [`05_02 §E.60`](05_02_Proof_of_Growth_Pipeline). |

#### `ReplayNoncePurgeWorker` [SEC.39]

| Параметр | Значення |
|----------|----------|
| **Черга** | `low` |
| **Retry** | 1 |
| **Тригер** | Sidekiq cron: `15 4 * * *` (щодня 04:15 UTC) |
| **Вхід** | — |
| **Side Effects** | `ReplayNonce.where(expires_at: ...now).delete_all` + info-лог з кількістю. Коректність анти-повтору від нього не залежить (`claim!` перезахоплює прострочене сам) — лише розмір таблиці, бо фолбеки QATT/M2M пишуть рядок на кожен батч і вхід, доки триває аварія Redis |

## 🔄 12. Карта Ланцюгів Викликів (Call Chains)

### ⚡ Real-time Uplink (per CoAP packet)

```
CoAP UDP (port 5683)
  └─→ UnpackTelemetryWorker [uplink]
        ├─→ TelemetryUnpackerService
        │     ├─→ [SEC.11] resolve (x_prev, y_prev, z_prev):
        │     │     ├─ warm: prev TelemetryLog.lorenz_state_x/y/z
        │     │     └─ cold: SilkenNet::SeedDerivation.initial_state(K_seed, epoch_day)
        │     ├─→ SilkenNet::Attractor.calculate_z_from_state
        │     │     └─ persist log.lorenz_state_x/y/z + cold_start_flag
        │     ├─→ AlertDispatchService.analyze_and_trigger!
        │     │     └─→ EmergencyResponseService.call
        │     │           └─ insert_all у чергу ActuatorCommand; доставляє poll-тракт
        │     │              Downlink::PendingQueueService, Reset планує луна ?cmd= [FW.60/FW.63]
        │     └─→ IotexVerificationWorker [web3_critical]
        │           └─→ Iotex::W3bstreamVerificationService
        │                 └─→ ChainlinkDispatchWorker [web3_critical]
        │                       └─→ Chainlink::OracleDispatchService
        │                             [Callback] → MintCarbonCoinWorker [web3_critical]
        │                                             └─→ BlockchainMintingService
        │                                                   └─→ BlockchainConfirmationWorker [web3_critical]
        └─→ GatewayTelemetryWorker [uplink] (пульс з QATT-v2 header'а — ARCH.54; DID=0 retired)
              └─→ (AlertNotificationWorker [alerts] — через EwsAlert.after_create_commit при critical_fault)
```

### ⏰ Щоденний Цикл (01:00 UTC)

```
Sidekiq Cron 01:00 UTC
  └─→ DailyAggregationWorker [low]
        └─→ InsightGeneratorOrchestratorWorker [low]
              ├─→ InsightGeneratorService#cluster_baselines (1 SQL)
              └─→ Sidekiq::Batch → N × GenerateClusterInsightWorker [low]
                    └─→ InsightGeneratorService#process_cluster_batch
                          └─→ AlertDispatchService.create_fraud_alert! (при fraud)
                    [on_success] InsightBatchCallbacks
                          ├─→ ClusterHealthCheckWorker [default]
                          │     ├─→ ContractHealthCheckService
                          │     ├─→ CeloRewardWorker [web3] (якщо healthy)
                          │     │     └─→ Celo::CommunityRewardService
                          │     └─→ BurnCarbonTokensWorker [critical] (якщо breached)
                          │           └─→ BlockchainBurningService
                          │                 └─→ BlockchainConfirmationWorker [web3_critical]
                          │     └─→ InsuranceOracleWorker [default] ×N кластерів (за kill-switch)
                          │           └─→ ParametricInsurance#evaluate_daily_health! (Trigger-1)
                          └─→ (ретеншн сюди НЕ підвішений: лише дроп партицій, ARCH.59 ⚖️)
```

> ⚠️ **Гілка `InsuranceOracleWorker` висить під `ClusterHealthCheckWorker`, а НЕ під колбеком** — і саме тому вона жива: колбек у проді не виконується (DOC-R.10), а той воркер має власний cron `0 2 * * *`. Доти fan-out був єдиним enqueue-сайтом оракула, тобто фліп kill-switch нікого не озброював [ARCH.59, 2026-08-25].

### ⏰ Щогодинний Цикл (Tokenomics)

```
Sidekiq Cron (кожну годину)
  └─→ TokenomicsEvaluatorWorker [web3_emission]
        └─→ Sidekiq::Batch → EvaluateTreeBatchWorker [web3_emission] ×N
              └─→ wallet.lock_and_mint!
                    └─→ MintCarbonCoinWorker [web3_critical]
   (о :55, ОКРЕМИЙ cron — не колбек) MintStallProbeWorker [web3_emission]
        └─→ MINT_ELIGIBLE_UNMINTED_DEPTH.set — зріз залишку перед наступним циклом
                          └─→ BlockchainMintingService
                                └─→ BlockchainConfirmationWorker
```

### ⏰ Щотижневий Цикл (Monday 03:00 UTC)

```
Sidekiq Cron Monday 03:00 UTC
  └─→ EthereumAnchorWorker [web3_low]
        └─→ Ethereum::StateAnchorService
              → state_root (формула — [`05_04 §3`](05_04_Ethereum_L1_State_Anchor)) → Ethereum L1
```

### ⏰ Щоденний Цикл Governance Sync (03:30 UTC)

```
Sidekiq Cron 03:30 UTC (щоденно)
  └─→ Governance::ParameterSyncWorker [web3_low]
        └─→ Eth::Contract (ProtocolParameters.sol) via Web3::RpcConnectionPool
              ├─→ isParameterSet(key) × 8 економічних + 8 DCI-tripwire (Timeout 10s per call)
              ├─→ getParameter(key) для встановлених параметрів
              ├─→ Fixed-point conversion (uint256 / 1e18 → BigDecimal)
              ├─→ bounds-clamp: out-of-bounds → reject + governance_param_rejected_total [GOV.1]
              └─→ SystemParameter.set(key, value, source: "governance", min/max bounds)
```

### ⏰ Цикл Казначейства (кожні 15 хвилин)

```
Sidekiq Cron */15 * * * *
  └─→ TreasuryMonitorWorker [web3_low]
        └─→ Treasury::MonitorService.call
              ├─→ Polygon: Eth::Client.get_balance (MATIC)
              ├─→ Solana: Web3::HttpClient.post → getBalance (SOL)
              ├─→ Celo: Eth::Client.get_balance (CELO)
              ├─→ Prometheus gauges: ORACLE_BALANCE, ORACLE_BALANCE_RATIO
              └─→ EwsAlert.oracle_balance_low! (при balance < threshold)

Sidekiq Cron */15 * * * *
  └─→ EthereumAnchorSamplerWorker [web3_low]
        ├─→ EthereumAnchor.stuck_sent / status_manual_review → глибини
        ├─→ штамп свіжості ETHEREUM_ANCHOR_SAMPLE_TIMESTAMP
        └─→ Ethereum: Eth::Client.get_balance (ETH, гаманець якоря) → ORACLE_BALANCE, ORACLE_BALANCE_RATIO, EwsAlert
```

### ⏰ Цикл Батч-Колектора (кожні 5 хвилин)

```
Sidekiq Cron */5 * * * *
  └─→ MintBatchCollectorWorker [web3]
        └─→ Treasury::MintBatchCollectorService.call
              ├─→ BlockchainTransaction.where(status: :pending, blockchain_network: "evm")
              ├─→ Group by token_type (SCC / SFC)
              ├─→ Partition: urgent (>30 min) vs standard (>=5 batch)
              └─→ BlockchainMintingService.call_batch(ids) ×N (per 100 batch)
```

### ⚡ Oracle Callback (Chainlink DON → Workers)

```
POST /api/v1/oracle_callbacks
  └─→ OracleCallbacksController#create
        ├─→ MintCarbonCoinWorker [web3_critical]  (при oracle_status == "fulfilled")
        │     └─→ BlockchainMintingService
        │           └─→ BlockchainConfirmationWorker [web3_critical]
        └─→ SolanaMicroRewardWorker [web3]        (паралельно, той самий callback)
              └─→ Solana::MintingService
```

### 🛰️ Страховий Ланцюг (EWS → DIP → Payout)

```
EwsAlert (fire_detected)
  └─→ DclimateVerificationWorker [alerts]
        └─→ Dclimate::VerificationService
              ├─→ fire_confirmed → InsurancePayoutWorker [critical]
              │     └─→ (Etherisc DIP) Etherisc::ClaimService → BlockchainConfirmationWorker
              │     └─→ (Internal) BlockchainMintingService → BlockchainConfirmationWorker
              └─→ clear_sky_no_fire → BurnCarbonTokensWorker [critical] (fraud slashing)
```

### 📦 Audit + Filecoin Ланцюг

```
Privileged action (money-tx / contract / actuator / role / param / rotate / verdict)
  └─→ AuditLogWorker [low] (attrs, archive)
        └─→ AuditLog.create!
              └─→ archive=true (ЛИШЕ MRV.1 money-tx) → FilecoinArchiveWorker [low]
              │        └─→ Filecoin::ArchiveService (IPFS CID)
              └─→ archive=false [ARCH.57] → chain-only (без IPFS-піна)
```

---

## 🌍 13. Зовнішні API Залежності

| Сервіс | Мережа/Протокол | ENV / Credential | Воркер/Сервіс |
|--------|----------------|-------------------|---------------|
| **Polygon RPC** (Alchemy) | EVM JSON-RPC | `ALCHEMY_POLYGON_RPC_URL` | BlockchainMintingService, BlockchainBurningService, ChainAuditService |
| **Ethereum L1 RPC** | EVM JSON-RPC | `ALCHEMY_ETHEREUM_RPC_URL` | StateAnchorService |
| **Solana RPC** | JSON-RPC 2.0 | `SOLANA_RPC_URL` + опц. `SOLANA_RPC_URL_FALLBACK_1/2` (INF.22 cascade), `SOLANA_WALLET_KEYPAIR` (mandatory), `SOLANA_FEE_PAYER_PUBKEY`, `SOLANA_FEE_PAYER_TOKEN_ACCOUNT`, `SOLANA_USDC_MINT_ADDRESS` | Solana::MintingService |
| **Celo RPC** | EVM JSON-RPC | `CELO_RPC_URL` (primary) + опц. `CELO_RPC_URL_FALLBACK_1`, `CELO_RPC_URL_FALLBACK_2` (E.49 cascade через `Web3::ResilientClient`) | Celo::CommunityRewardService, MintingRollbackService |
| **IoTeX W3bstream** | HTTPS REST | `iotex_w3bstream_url`, `iotex_api_key` | Iotex::W3bstreamVerificationService |
| **peaq Network** | HTTPS REST | `peaq_node_url`, `peaq_signing_key` | Peaq::DidRegistryService |
| **Chainlink callback** | Webhook (HMAC-SHA256) | `CHAINLINK_HMAC_SECRET` (dispatch-секрети вилучено — ARCH.53) | Api::V1::OracleCallbacksController |
| **dClimate API** | HTTPS REST | `DCLIMATE_BASE_URL` (default: `https://api.dclimate.net` — ⚠️ [ARCH.118, виміряно 2026-09-02] dangling hostname: CNAME у Vercel, A-записи резолвляться, TLS НЕ встановлюється, перевимір з другого мережевого шляху дав те саме; CNAME-сусід `alpha.marketplace.dclimate.net` на тих самих IP віддає 200. Компанія жива (Aegis + Marketplace), але «одна dClimate-wide база» більше не існує — база й ключ ПЕР-ПРОВАЙДЕРНІ; чинну базу дає лише канал вендора — [`00_07`](00_07_Action_Plan_Tracker) S3.2; клас — ARCH.118 §🗄️), `DCLIMATE_FIRMS_DATASET` (default: `firms_nrt_global-area_v2`), `Rails.credentials.dclimate.api_key` (Bearer) | Dclimate::VerificationService |
| **Filecoin/IPFS** (Pinata) | HTTPS REST | `filecoin_api_key` / `FILECOIN_PINNING_API_URL` | Filecoin::ArchiveService, VerificationService |
| **The Graph** | GraphQL | `the_graph_api_url` | TheGraph::QueryService |
| **Polygon Hadron** | HTTPS REST | `hadron_api_key` / `HADRON_API_URL` (default `https://api.hadron.polygon.technology` — ⚫ **[ARCH.118, перевимір 2026-09-04] хоста НЕ ІСНУЄ**: ні `A`, ні `CNAME` в авторитетній зоні при живому `polygon.technology`, Wayback без жодного знімка за всю історію, а compliance-доки Polygon Labs слова «Hadron» не знають. Тобто впав не хост, а **вендор**; сервіс лишається fail-closed заявкою без адресата, KYC-провайдера не обрано — [`00_07`](00_07_Action_Plan_Tracker) `BIZ.20`. ⚠️ Цей рядок пережив свій свіп, стоячи МІЖ двома вже поміченими — сусідство з виправленим читається як виправленість) | Polygon::HadronComplianceService |
| **Etherisc DIP** | On-chain (Polygon) | `ETHERISC_DIP_CONTRACT_ADDRESS` | Etherisc::ClaimService |
| **Puro.earth D-MRV Registry** | On-chain (Polygon) + HTTPS REST | `PURO_EARTH_REGISTRY_CONTRACT_ADDRESS`, `ORACLE_PURO_PRIVATE_KEY` (on-chain, activation-gated — INF.22); `PURO_EARTH_API_URL` (default: `https://registry.api.puro.earth/registry/api`, ARCH.118), `Rails.credentials.puro_earth.api_key` або `PURO_EARTH_API_KEY` (REST) | PuroEarth::PassportService, PuroEarth::RegistryApiService |
| **CoAP Gateway** | CoAP/UDP | `gateway.ip_address` (dynamic) | `Downlink::PendingQueueService` (poll-тракт); push-доставки немає ([FW.60](00_07_Action_Plan_Tracker)) — `ActuatorCommandWorker` лишився статичним броадкастом статусу наказу |

---

## 🧭 13b. SSOT Drift Register (Doc ↔ Code Sync)

> **Принцип:** Цей документ — service-шар SSOT; `app/services/` / `app/workers/` — authoritative reality. Метод drift-resolution (код-ahead → онови док; doc-ahead → задача в [`00_07`](00_07_Action_Plan_Tracker)) + дзеркало data-шару (04_01 §12) — [`00_06 §3`](00_06_SSOT_Documentation_Standard). Колишній датований лог виправлень → git.

**Механічна частина — ✅ enforced by `scripts/model_doc_sync.rb`** (CI `docs.yml`): кожен `app/services/**` / `app/workers/**` клас згаданий у цьому реєстрі — зловив би сервіс, повністю відсутній у доку (як `FactoryFlashing::*`-пропуск, що цей гейт і закрив). Семантику (сигнатури/ENV/guard-clauses/queue-розміщення) скрипт НЕ перевіряє — ручний семантичний аудит ([`00_06 §3.0`](00_06_SSOT_Documentation_Standard)).

**Відкриті drift-айтеми живуть у [`00_07`](00_07_Action_Plan_Tracker)** (One-Home для backlog — не датований лог у каноні): slashing — positive-A-guard + convex-формула + blackout ✅ (картки §6); відкрите → A-сет-розширення + `penalty_factor`-uplift-активація ([`00_07` — SLASH-1](00_07_Action_Plan_Tracker)).

> **«Planned» — сьогодні в цьому кошику лишився ОДИН: Cross-Registry** ([`ARCH.5`](00_07_Action_Plan_Tracker)) — design-RFC, у коді **відсутній** (Post-TRL 6/7, нормально — не code-drift, тому не у `model_doc_sync`). 🔴 **Двох інших тут більше немає, і це не переліком, а присудами:** Forester Guild — ⚫ won't-do ⚖️ 2026-08-24 ([`E.20`](00_07_Action_Plan_Tracker)), Federated Learning — предмет зрізано У-ВЕЙ 2026-09-05 ([`E.52`](00_07_Action_Plan_Tracker); федеративна нога — `ARCH.6` (⚫), а `E.31` закрито 2026-09-29 разом із пʼєзо). ⛔ Не читати їхню відсутність у коді як «нормальну для планового» — для знятого предмета цей рядок гасив би червоне назавжди.

---

## 🌲 Forester Guild — Proof-of-Physical-Work (design-RFC, маркетплейс ⚫ won't-do)

> **Нотатка N14 інтегрована (Сесія 3).** Відсутній модуль: хто фізично встановлює анкери, міняє обладнання, реагує на EWS-тривоги?

> ⚫ **МАРКЕТПЛЕЙС — WON'T-DO (⚖️ founder 2026-08-24). Підстава КОНСТИТУЦІЙНА, і саме тому вона не дозріває з попитом.**
> У дизайні нижче той самий рейнджер виконує роботу, **сам** подає фотодоказ і отримує USDC за зміст власного свідчення (друга пара очей — опційна, лише понад $100). Тобто платформа платила б **свідкові за вирок**, а [`00_01 §1.1`](00_01_Vision_Mission_and_Roadmap) ставить її протилежно: «корумпований аудитор замінюється **самим деревом**». Маркетплейс не лікує самозвітування — він додає до нього фінансовий інтерес.
> ⛔ **Не відбудовувати як «воно ж спроєктоване».** Незалежність дає правило **«атестатор ≠ бенефіціар»**, а не біржа: її купують договором (сторонній аудитор, академічний партнер, ротація) на порядок дешевше. Розрізнення, ширше за цей блок: присуд, чия підстава — ДЕФЕКТ, помирає разом із фіксом; присуд, чия підстава — **конструкція**, не помирає нічим.
> ✅ **Що лишається живим і НЕ є предметом присуду:** роль `forester` (Модель A — лісник у складі організації), `MaintenanceRecord` як доказовий контур, і сама ПОТРЕБА фізичного виконавця ([`01_04 §5.5`](01_04_CODIT_and_Xylemointegration) робить візит раз на 5–7 років умовою довговічності катода). Дім відкритої роботи — [`00_07`](00_07_Action_Plan_Tracker) E.20. ⊕ HW.54 Р12 (2026-10-25): у пілоті візит стоїть, у полі — лише якщо вузол нестиме катод EBFC ([`01_04 §5.5`](01_04_CODIT_and_Xylemointegration) C ⊕). ⊕ 2026-11-13: за розрахунком `119` (машинне прочитання; нерухома капсула, фланець-плейсхолдер 3.0 мм) бічну грань фланця кора долає швидше за такий візит на обох краях ходу ([`01_04 §3.1`](01_04_CODIT_and_Xylemointegration) ⊕); присуд founder-а того ж дня — «20 років без візиту» для нинішньої капсули є ціллю, а не властивістю, доки хід кори не виміряно ([`01_04 §5.5`](01_04_CODIT_and_Xylemointegration) C ⊕).
> ✂️ **Механіку зрізано 2026-09-04 (⚖️ founder, DOC-T.98) — і це СКАСУВАННЯ попереднього рішення «лишається як design-RFC», не його виконання.** Знято ≈18 kB: постановка проблеми, архітектура гільдії, Task Assignment Algorithm (шість етапів, race-resolution, crash-recovery, anti-Sybil, dClimate-фолбек) і економічний шар Фази 2 (operator-bond · guild-sponsor). **Підстава зрізу — та сама, що й підстава won't-do:** Мета цього документа є «карта ПОТОЧНИХ сервісів для запобігання дублювання логіки», а специфікація неіснуючого є backlog'ом, не каноном ([`00_06 §2`](00_06_SSOT_Documentation_Standard)). Числа в ній були `calibration-pending` placeholder'ами й нічим іншим. **Що НЕ зрізано і чому: підстава відмови вище** — вона стереже майбутню роботу, а не описує минулу, і [`06_08`](06_08_Resilience_and_Failover_Policy) цитує саме її. Розібрана механіка лишається в git.

> 🏠 **Куди пішли предмети, що жили тут:** живий positive-A-guard (Фаза 1, ✅ landed) має дім [`05_05 §3.2`](05_05_Slashing_and_Risk_Policy) — там і політика, і чокпоінт `BlockchainBurningService`; відкрита робота фізичного виконавця — [`00_07`](00_07_Action_Plan_Tracker) `E.20`; cross-registry export — [`00_07`](00_07_Action_Plan_Tracker) `ARCH.5` (⚠️ і він НЕ greenfield); кластерне edge-перенавчання — [`00_07`](00_07_Action_Plan_Tracker) `ARCH.6` (⛔ канон-назва саме така; дизайн уже в каноні — delegation-таблиця L1/L2/L3 [`03_03 §11.4`](03_03_TinyML_Acoustic_Inference) + [`03_04 §6.3`](03_04_mruby_Lorenz_Attractor), і «Federated Learning» їй не синонім).

## Додаткові Матеріали

### Математичні Модулі — Формальний Опис

#### `SilkenNet::Attractor` — Атрактор Лоренца

Система диференціальних рівнянь:

$$\begin{cases} \dot{x} = \sigma(y - x) \\ \dot{y} = x(\rho - z) - y \\ \dot{z} = xy - \beta z \end{cases}$$

Константи: σ = 10.0, ρ = 28.0, β = 8/3. Адаптивні параметри: акустика → σ (clamped 5–30), температура → ρ (clamped 10–50). **[E.63]** β лишається **фіксованим** (`perturb_beta` видалено — `delta_t_s`/`vcap_mv` на Z **не** впливають; метаболізм живить `growth_points` напряму, див. Attractor card вище). **[SEC.11]** Початкова точка `(x₀, y₀, z₀)` ∈ [-1, +1]³ деривується з per-device `K_seed` через `HMAC-SHA256(K_seed, "init|" || epoch_day_be)` (cold start) або читається з попереднього `TelemetryLog.lorenz_state_x/y/z` (warm continuation, mirror RTC DR16-DR18). DID **не** є входом атрактора — лише identifier (та `info`-string у HKDF при provisioning K_seed). 250 ітерацій × 0.01 timestep. **[FIX FW.7]** Float (IEEE 754 double) — байт-ідентично з firmware mruby для Dual Computation Integrity.

Несуча роль Z — печатка обчислювальної цілісності (DCI, ECB-ера): парність device-Z ≡ server-Z проти фабрикації; стану чи стресу дерева Z не свідчить ([E.64]; [`00_01 §3`](00_01_Vision_Mission_and_Roadmap)). ZK-шлях IoTeX W3bstream — PATH 1, у проді демоутнутий і activation-gated ([`05_02`](05_02_Proof_of_Growth_Pipeline)).

---

### Принципи Безпеки

1. **Zero-Trust:** Кожен пакет шифрується hardware-bound AES ключем у `HardwareKey` (LoRa AES-128 для Tree↔Queen, CoAP AES-256 для Queen↔Rails — domain separation — [`03_06 §2`](03_06_Factory_Flashing_and_Key_Provisioning)).
2. **Idempotency (шарова):** Фінансові воркери захищені від повторного виконання — status guards + pessimistic lock (concurrent) **+ [ARCH.45]** durable intent-marker + reconcile-guard на on-chain↔DB crash-window. Живі guard'и: **воркер-рівневий settled-intent** (`BurnCarbonTokensWorker` — наявність улагодженого burn-інтенту замість `status_breached?`; ⛔ вікна тут свідомо НЕМАЄ, бо питання «чи вже палили» горизонту не має, а `status`-скан партиційної таблиці лишається unbounded — [SLASH-1] 2026-08-29) + `BlockchainTransaction.unsettled_within(window)` (burn 2h · Solana payout / insurance / Etherisc 7d; включає `:manual_review`) + `EthereumAnchor.in_flight` (anchor — DOUBLE-ANCHOR pattern) + `reconcile_in_flight` (Solana batch on-chain звірка). Політика: mint/anchor DOUBLE-ANCHOR; Solana batch / burn / Etherisc / insurance — reconcile/escalate замість сліпого повтору. **[ARCH.51]** flat `BlockchainTransaction.in_flight`-scope видалено як dead code (`unsettled_within` суворо потужніший — `:manual_review` + configurable window). **[ARCH.45→QATT]** Перший не-money різновид патерну: uplink QATT-nonce (`UnpackTelemetryWorker`) = двофазний owner-nonce у Redis (claim `jid` → finalize `"done"` після успішного unpack) — crash-retry = resume замість втрати атестованого батча; семантика [`03_05 §2.2`](03_05_Hardware_Symmetric_Crypto_and_Security). **[ARCH.53]** Окрема shape — *enqueue-after-commit*: worker `update!(state)` ПОТІМ `Worker.perform_async`; краш між → guard `state?` на retry робить early-return → enqueue **загублено**. Фікс за залежністю downstream: **reorder** enqueue-перед-commit (коли downstream не залежить від state — Dclimate slash) · **smart-guard** re-enqueue на retry (downstream залежить — Iotex→Chainlink) · **recovery-cron** (малі таблиці — InsurancePayoutRecovery; НЕ firehose-scale без partial-index) · **idempotency-guard + enqueue-поза-guard** (PuroEarth). Таксономія → [`00_07`](00_07_Action_Plan_Tracker) ARCH.53.
3. **Resilience:** Система підтримує 10+ ретраїв для Web3 операцій та 3–5 для апаратних команд.
4. **Float Determinism:** Розрахунки Атрактора виконуються з Float (IEEE 754 double) ідентично firmware mruby для Dual Computation Integrity (BigDecimal вилучено — давав розбіжність Z після 250 ітерацій хаотичної системи).
5. **ZK-Proof Guard (Path 1):** на oracle-driven шляху (з `telemetry_log`) мінт гейтиться `verified_by_iotex?`; tokenomics-шлях (Path 2) мінтить **оптимістично** на накопичених growth_points БЕЗ цього gate (модель довіри: [`05_02`](05_02_Proof_of_Growth_Pipeline) + [`00_07`](00_07_Action_Plan_Tracker) ARCH.53; DOC.7 guard-inventory вище).
6. **Chainlink Guard (Path 1):** на тому ж шляху — `oracle_status_fulfilled?`; PATH 1 oracle-callback наразі unwired → мінт іде Path 2 ([`00_07`](00_07_Action_Plan_Tracker) ARCH.53). Anti-fraud усіх шляхів = ex-post clawback ([`05_05 §3.3`](05_05_Slashing_and_Risk_Policy)), не pre-mint-gate.
7. **Hadron KYC:** Інституційні інвестори мусять пройти KYC/KYB через Polygon Hadron (ERC-3643) перед отриманням RWA-токенів.
8. **L1 Finality:** Щотижневий state root на Ethereum Mainnet — незнищенний якір усієї економіки.
9. **Immutable Archive:** SHA-256 chain_hash per organization → Filecoin/IPFS (CID) — дані доступні навіть після знищення серверів.

### S3.1 — Guard Clause RSpec покриття (Виконано)

Guard clauses повністю покриті RSpec тестами. Тести верифікують:

| Сценарій | Spec файл | Тести |
|----------|-----------|-------|
| Oracle-driven: IoTeX guard | `spec/services/blockchain_minting_service_spec.rb` | (not verified, pending, dispatched, failed) |
| Oracle-driven: Chainlink guard | `spec/services/blockchain_minting_service_spec.rb` | (pending/dispatched = blocked) |
| Oracle-driven: successful flow | `spec/services/blockchain_minting_service_spec.rb` | (both guards pass → mint + audit trail) |
| Batch emission: bypass guards | `spec/services/blockchain_minting_service_spec.rb` | (no telemetry_log → no guards → mint) |
| Hadron KYC: always enforced | `spec/services/blockchain_minting_service_spec.rb` | (pending/rejected в обох flows, approved pass) |
| Prometheus guard interaction | `spec/services/blockchain_minting_service_spec.rb` | (metrics NOT incremented on guard rejection) |
| IoTeX worker guards | `spec/workers/iotex_verification_worker_spec.rb` | (already-verified skip, pipeline ordering, failure isolation) |
| Chainlink worker guards | `spec/workers/chainlink_dispatch_worker_spec.rb` | (idempotency, oracle_status tracking) |
