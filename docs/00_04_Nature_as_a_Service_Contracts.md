# 00_04: Контракти Nature-as-a-Service (Юридичний та Бізнес-Шар)

## 🎯 Мета

Зафіксувати бізнес-логіку та юридичні параметри моделі Nature-as-a-Service (NaaS): хто є клієнтами, що входить у послугу, як юридичні події відображаються у викликах смарт-контрактів (`mint`, `slash`) і які правові документи наразі відсутні. ⊕ **Вартісний бік винесено назад 2026-08-22** (DOC-T.83): BOM, CAPEX/OPEX і модель окупності живуть у [`02_06`](02_06_Unit_Economics_and_BOM), поруч із залізом, яке вони рахують. Ця сторінка відповідає «**за яким договором**», сусідня — «**за скільки**»; злиття 2026-08-10 тримало обидві відповіді в одному тілі, і за три місяці вони так і не зрослись.

---

## ✅ Статус

- **Стан:** Бізнес-логіка зафіксована в SSOT; юридичні документи відсутні. Шкала готовності тут **незастосовна** — предмет договірна, а не технологічна зрілість ([`00_03 §1`](00_03_TRL_Matrix_HIL_and_Beyond), DOC-T.70)
- **Відкрите:** юридичні/compliance артефакти (MSA, KYC/AML, DAO governance, RWA реєстрація) → [`00_07`](00_07_Action_Plan_Tracker) (BIZ.*).

---

## 🔗 Cross-references

| Ресурс | Зв'язок |
|---|---|
| `app/models/naas_contract.rb` | NaasContract lifecycle (AASM) — SSOT коду |
| [`05_03` — Tokenomics SCC and SFC](05_03_Tokenomics_SCC_and_SFC) | SCC/SFC-контракти, ролі й ключі, mint-курс (дім); курс SCC→tCO₂ гейтом заякорено в §3 цієї сторінки ([`00_06 §3`](00_06_SSOT_Documentation_Standard), rate-guard self-anchor) |
| [`05_02` — Proof of Growth Pipeline](05_02_Proof_of_Growth_Pipeline) | Proof of Growth (мінтинг-тригер) |
| [`02_06` — Unit Economics and BOM](02_06_Unit_Economics_and_BOM) | Юніт-економіка, BOM, CAPEX/OPEX — друга половина питання клієнта |
| [`00_02` — Academic Institutions Registry](00_02_Academic_Integration_and_IP) | MSA / KYC legal (UA-юр-канал: §1.4 · §4.2) |
| [`02_01` — Hardware Architecture and BOM](02_01_Hardware_Architecture_and_BOM) | Що вузол сьогодні НЕ вимірює й чого клієнтові не обіцяємо (§6 — реального часу про рубку немає) · мікрокліматичний ADR (§3.4) |
| [`00_07` — Action Plan Tracker](00_07_Action_Plan_Tracker) | `§00b` юр/бізнес-дім — родина `BIZ.*` (⚠️ до 2026-08-22 секція звалася `§07`; тут виправлено, бо це ЖИВИЙ вказівник — історичну прозу про «§07-кампанію» в корпусі не чіпати) (винятки, чий дім деінде: BIZ.17 · BIZ.24 · BIZ.25 → `§02c` — виробництво, постачання та регуляторика; BIZ.13 → [`05_05`](05_05_Slashing_and_Risk_Policy)) |

## 📑 Зміст

<!-- TOC:AUTO:START -->
- [1. Реєстр Типів Контрактів (Contract Type Registry)](#-1-реєстр-типів-контрактів-contract-type-registry)
- [2. Таблиця SLA: Юридична Подія → On-Chain Транзакція](#-2-таблиця-sla-юридична-подія--on-chain-транзакція)
- [3. Фінансові Константи (Financial Constants)](#-3-фінансові-константи-financial-constants)
- [4. Життєвий Цикл NaaS Контракту](#-4-життєвий-цикл-naas-контракту)
- [5. Структура Даних (Data Model)](#-5-структура-даних-data-model)
- [6. Ієрархія Ролей та Доступу](#-6-ієрархія-ролей-та-доступу)
- [7. Параметричне Страхування (Insurance Layer) — ⚫ знято зрізом W3](#-7-параметричне-страхування-insurance-layer---знято-зрізом-w3)
- [8. Юридичні та бізнес-передумови (дім стану — трекер BIZ.*)](#-8-юридичні-та-бізнес-передумови-дім-стану--трекер-biz)
- [10. API-поверхня NaaS-контрактів — дім (04_03_REST_API_v1_Reference)](#-10-api-поверхня-naas-контрактів--дім-04_03)
- [Висновки (Summary)](#-висновки-summary)
<!-- TOC:AUTO:END -->

---

## 👥 1. Реєстр Типів Контрактів (Contract Type Registry)

NaaS — це модель підписки, де клієнти (Організації) платять за вимірювану D-MRV-послугу моніторингу лісів. SCC — атестація обсягу наданої послуги (підкріплена D-MRV-даними конкретних дерев); SFC — токен управління DAO.

### 1.1 B2B Corporate — Корпоративна Підписка

**Хто:** Корпорації з ESG-зобов'язаннями (CO₂ нейтральність), страхові компанії, інвестиційні фонди, агролісогосподарські підприємства.

**Що входить у послугу:**
- SilkenCarbonCoin (SCC) — облікова одиниця за сигнал вузлів конкретних дерев (внутрішня конвенція, §3; приросту вузол сьогодні не вимірює — [`01_03 §4`](01_03_EBFC_Enzymatic_Bio_Fuel_Cell)); не офсет — офсетом є лише кредит, виданий реєстром.
- Дашборд стану лісового кластера на платформі — оновлюється з каденсом пакетів вузла (години, а не секунди; модель каденсу — [`02_06 §7.1`](02_06_Unit_Economics_and_BOM)), **не в реальному часі**: подієвих сигналів про дерево (рубка, пилка) послуга не містить ([`02_01 §6`](02_01_Hardware_Architecture_and_BOM), `msa_skeleton §B.4.2`). Grafana — канал оператора, не клієнтська поверхня.
- ~~Параметричне страхування кластера~~ — ⚫ знято зрізом W3 2026-12-02 (⚖️ «П4 — W3», [`01_03 §4`](01_03_EBFC_Enzymatic_Bio_Fuel_Cell); §7).
- Корпоративний ESG-звіт.
- **(Roadmap, ADR [`02_01 §3.4`](02_01_Hardware_Architecture_and_BOM))** Гіперлокальні мікрокліматичні дані (t°/RH/тиск/VPD з BME280) — data-as-a-service для агрохолдингів і страховиків: 1000+ датчиків *усередині* екосистеми проти усереднених метеостанцій на 50 км². Окреме джерело доходу поза SCC; має кількісно вимірювати біопреципітацію.

**Умови входу:**
- KYC/KYB верифікація через **зовнішнього identity-провайдера** за стандартом ERC-3643. Guard clause перед будь-яким мінтингом SCC — `hadron_kyc_status = 'approved'` **бенефіціара** ([`05_02`](05_02_Proof_of_Growth_Pipeline) [KYC.1]): гаманець із власною адресою читає власний статус, custodial-гаманець (дефолт — `Wallet` народжується з деревом без адреси) — статус організації `organizations.hadron_kyc_status`, і SCC тоді йде на адресу організації. 🔴 **Провайдера ЩЕ НЕ ОБРАНО, і це не формальність, а вхідна умова, яку сьогодні НЕМА ЧИМ виконати** [ARCH.118]: імʼя `hadron_*` у колонці й сервісі історичне — продукту «Polygon Hadron» не існує (`api.hadron.polygon.technology` без DNS, перевимір 2026-09-04), тож єдиний писач `approved` не має адресата. Вибір провайдера (Sumsub / Veriff / Onfido / Persona) і перейменування схеми — один присуд [`00_07`](00_07_Action_Plan_Tracker) `BIZ.20`; **до нього ця умова входу не може бути виконана жодним клієнтом**.
- `total_service_fee > 0` (валідація моделі).
- `start_date ≤ end_date` (модель відхиляє лише `end_date < start_date`, рівні дати проходять).

**~~Страхова премія~~** — ⚫ знято зрізом W3 2026-12-02 (⚖️ «П4 — W3», [`01_03 §4`](01_03_EBFC_Enzymatic_Bio_Fuel_Cell), Р2): звітна величина без руху грошей і без продукту, за який її нібито сплачено; обчислювану «частку форестера» 95 % знято разом із нею.

**Поточний стан:** у коді є стан-машина договору, слешинг-чокпоінт (positive-A gate) і термінація з погодженою форфейтурою; але жоден перехід не має клієнтського шляху — `activate!` і `terminate_early!` викликають лише з консолі, а `fulfill!` не викликає ніхто ([`00_07`](00_07_Action_Plan_Tracker) ARCH.123). Юридичного шаблону угоди (Term Sheet, Master Service Agreement) — немає → відкрите [`00_07`](00_07_Action_Plan_Tracker) BIZ.2 (B2B MSA).

---

### 1.2 B2C Individual — Підписка Власника Дерева

**Хто:** Приватні власники лісових ділянок, фізичні особи, які хочуть монетизувати або захистити свій ліс.

> ⚖️ **Присуд 2026-07-30 — навіть ОДИНОКЕ дерево дістає власний кластер (із одного дерева), а не «кластер відсутній».** Це не адміністративна умовність: `cluster_id` є HKDF-salt для ключа печатки OTA (`KPUB`) і `KEYB`, тож без нього юніт **не пройде фабричне прошивання взагалі**. Два наслідки, обидва несучі саме для B2C. (1) Контракт укладається на кластер (`naas_contracts.cluster_id` — `NOT NULL`), тож однодеревний кластер — єдина форма, у якій B2C-договір узагалі виражається. (2) 🔴 **Слешинг при N=1 не спрацьовує автоматично:** відсотковий поріг вироджується (`N × 0.2 < 1` — одне дерево перетинає його механічно), тому нижче межі `N < 1/slash_fraction` вердикт — Field Audit, ніколи авто-burn. Приватний власник не втрачає баланс від однієї посушливої доби на єдиному сенсорі, але й без нагляду не лишається. Механіка → [`05_05 §7`](05_05_Slashing_and_Risk_Policy).

**Що входить у послугу:**
- Моніторинг здоров'я власних дерев (Soldier-вузли).
- SCC токени на свій `Wallet` (курс — [`05_03`](05_03_Tokenomics_SCC_and_SFC)).
- ⚫ ~~Мікро-нагороди у USDC на Solana~~ — рейку знято зрізом W5 ([`00_07`](00_07_Action_Plan_Tracker) DOC-T.131; присуд «(А) різати блоками» — [`01_03 §4`](01_03_EBFC_Enzymatic_Bio_Fuel_Cell)); механізм не спрацював жодного разу (пускач стояв лише в латентному колбеку PATH 1). Чи входитимуть винагороди в послугу NaaS, вирішує ⚖️-нога «фасад проєкту» DOC-T.131. ⊕ 2026-12-01: присуджено — винагороди в послугу не входять («Свідок без токена»: токен, SCC-атестація, NaaS-модель і винагороди йдуть із місії та фасаду; присуд — [`00_01 §1`](00_01_Vision_Mission_and_Roadmap)).
- ⚫ ~~Celo ReFi нагороди (5 cUSD за здоровий кластер на добу)~~ — рейку знято зрізом W5 ([`00_07`](00_07_Action_Plan_Tracker) DOC-T.131; присуд «(А) різати блоками» — [`01_03 §4`](01_03_EBFC_Enzymatic_Bio_Fuel_Cell)); доти вона стояла на паузі (⚖️ E.64 (Б), 2026-10-10).

**Умови входу:**
- Стандартна автентифікація (Argon2id).
- Роль `User.role = :subscriber` або `User.role = :forester`.
- `Wallet` автоматично створюється при реєстрації Tree-вузла.

**Поточний стан:** у бекенді є провізіонування дерева й автоматичний `Wallet`; онбордингу користувача й організації як шляху застосунку **немає** — самореєстрацію знято разом з OAuth ([`00_07`](00_07_Action_Plan_Tracker) ARCH.69 §🗄️; реєстрація, коли зʼявиться споживач, — поштою), ролі й організації заводять із консолі; винагород немає — рейки Solana й Celo знято зрізом W5 (вище). On-chain SCC-мінт gated на деплой контрактів (SEC.1) + securities-**ВИСНОВОК** крипто-юриста перед першим live-mint ([`00_07`](00_07_Action_Plan_Tracker) BIZ.22, канал UNI.16). ⚠️ Гейтом є висновок, а не присуд: **напрямок** (сервісна модель, ERC-3643 відхилено) ратифіковано ⚖️ 2026-08-28 — той самий дискримінатор, який [`00_01 §8`](00_01_Vision_Mission_and_Roadmap) уже застосував до token/value-контуру. Публічного B2C онбординг-флоу (лендинг, ToS, Privacy Policy) — немає → відкрите [`00_07`](00_07_Action_Plan_Tracker) BIZ.3 (B2C ToS/Privacy).

---

### 1.3 DAO Agreement — Децентралізоване Управління

**Хто:** Власники SilkenForestCoin (SFC) — токену управління DAO.

**Що дає SFC:**
- Право голосу у протокольних рішеннях — параметри `ProtocolParameters` (серед них пороги слешингу) і ролі контрактів через Timelock ([`05_06 §2`](05_06_Governance_and_DAO)); схвалення кластерів on-chain-функції не має — кластери є записами бекенду.
- SFC мінтується за ті ж самі кластери, що генерують SCC, але через окремий виклик `SilkenForestCoin.mint(to, amount, clusterId, archiveRoot)` з `MINTER_ROLE`. 🔴 **ОБІЦЯНКА, А НЕ ОПИС — код цього не робить** (виміряно 2026-08-26): `Wallet#lock_and_mint!` дефолтить `token_type: :carbon_coin`, і його ЄДИНИЙ живий викликач третього аргумента не передає, тож емісії SFC за ріст не існує. 🔴 **І живих writer'ів `forest_coin` у дереві НУЛЬ** (переміряно 2026-08-29): страхова виплата була останнім, і її знято ТИМ САМИМ заходом — енум `ParametricInsurance` звужено до `{ carbon_coin: 0 }` (⊕ і він пішов разом із моделлю зрізом W3). Правила емісії SFC (курс, бенефіціар, стеля голосів) не визначені ніде — осі присуду в [`00_07`](00_07_Action_Plan_Tracker) DOC-T.89.

**Умови входу:**
- Участь у верифікованій екосистемі (SCC-адреса на Polygon).
- Gasless approvals через EIP-2612 (`ERC20Permit`).

**Поточний стан:** SFC смарт-контракт code-complete + CI-audited, на MAINNET **ще не задеплоєно** (testnet-двійники Amoy/Sepolia живі з 2026-09-01/02 — DEPLOY-1 Фаза 2t, адреси в [`06_01 §DEPLOY-DAY`](06_01_Deployment_Kamal_Terraform); mainnet гейтований SEC.1). Механіку DAO Governance (Governor + Timelock + `ProtocolParameters` → `SystemParameter`) визначено й реалізовано — [`05_06`](05_06_Governance_and_DAO); її mainnet-активація — SEC.1, юр-оболонка DAO — [`00_07`](00_07_Action_Plan_Tracker) BIZ.20 (§8).

---

## 📋 2. Таблиця SLA: Юридична Подія → On-Chain Транзакція

| Юридична Подія | D-MRV Тригер | Rails Worker | Смарт-Контракт | Функція | Наслідок |
|---|---|---|---|---|---|
| **Послуга надана** (дерево здорове за ПРЯМИМ сигналом — ⚠️ Z сюди НЕ входить і ніколи не входив: умова праворуч читає `stress_index`, а Z є печаткою ЦІЛІСНОСТІ обчислення, не оракулом здоровʼя [E.64, ⚖️ 2026-09-05]) | `growth_points` ≥ 0, `stress_index < 0.83` ⚠️ **DAO-керований поточний дефолт**, не фіксована умова. ⚠️ Виміряно 2026-10-10: мінт-шлях праворуч `stress_index` НЕ читає (його читають слешинг-тригер і розмір спалення, `health_index` кластера й хроніка; Celo-гейт і Filecoin-пін — знято зрізом W5), а без прямого сигналу стрес — `nil` (⚖️ E.64 (Б), [`05_05 §7`](05_05_Slashing_and_Risk_Policy)); умова лишається договірною, не кодовою | `TokenomicsEvaluatorWorker` (щогодинний cron) → `EvaluateTreeBatchWorker` → `Wallet#lock_and_mint!` → `BlockchainMintingService` (`telemetry_log: nil` для Path 2) | `SilkenCarbonCoin.sol` | `mint(to, amount, treeDid, archiveRoot)` / `batchMint` | Клієнт отримує SCC на `Wallet.crypto_public_address`, а custodial-гаманець без власної адреси (дефолт) — на адресу організації. **Guards (Path 2 — tokenomics aggregate):** KYC **бенефіціара** `hadron_kyc_status = "approved"` (власна адреса → власний статус, custodial → статус організації, [KYC.1]; per-tx skip, не raise) · активне дерево (`Wallet#lock_and_mint!`) · skip дерев із `peaq_did_compromised` [SEC.13]; `verified_by_iotex?` / `oracle_status` свідомо пропускаються — `growth_points` вже зараховані через AES-256-CBC decrypt + `valid_sensor_data?` у `TelemetryUnpackerService` (per-packet integrity). Альтернативний Path 1 (oracle-driven per-telemetry mint) — **мертвий**: диспетчер і колбек Chainlink знято зрізом W5 ([`00_07` ARCH.53](00_07_Action_Plan_Tracker)); живий мінт-шлях = Path 2 (вище). Cross-ref: [`05_02 §Усі Шляхи до lock_and_mint! [DOC.7]`](05_02_Proof_of_Growth_Pipeline). |
| **Пакетна емісія** (ціла лісова ділянка) | Batch з ≤100 дерев | `MintBatchCollectorWorker` (cron кожні 5 хв) → `BlockchainMintingService.call_batch` ([`04_02`](04_02_Business_Logic_and_Services)) | `SilkenCarbonCoin.sol` | `batchMint(recipients[], amounts[], treeDids[], archiveRoot)` | Масова емісія для всього кластера |
| **Дерево під стресом** (`stress_index ≥ 0.83` — **DAO-керований дефолт**) | AiInsight.stress_index | `ClusterHealthCheckWorker` | — | Облік у D-MRV арбітражі | Якщо >20% кластера — тригер слешингу |
| **Порушення контракту** (>20% дерев, ЩО ЗАСВІДЧИЛИ — поточний дефолт, DAO-керований) | `critical_insights_count > witnessing_trees × slash_threshold` (`SystemParameter`, поточний дефолт 0.2, DAO-керований — [`05_06`](05_06_Governance_and_DAO); у MSA — лише як «поточний дефолт», як і `stress_threshold`, §3) — 🔴 [SLASH-1, ⚖️ 2026-08-26] знаменник більше НЕ «всі активні»: мовчазне дерево не подає `AiInsight`, тож у чисельник потрапити не може, а в знаменнику стояло — тобто мовчання рахувалось свідченням про виживання й розбавляло шкоду. **Для клієнта умова стала СТРОГІШОЮ, і це названо тут явно**, бо йшлося про контрактну подію; ⛔ але тиша сама по собі й далі НІКОЛИ не карає (мовчазне дерево лише перестає бути доказом здоров'я), а нижче межі виродження вироку немає взагалі — Field Audit ([`05_05 §7`](05_05_Slashing_and_Risk_Policy)) | `ClusterHealthCheckWorker` (щоденний cron 02:00 UTC `cluster_health_arbitration`; Batch-колбек `InsightBatchCallbacks#on_success` у проді не виконується — `sidekiq-pro` поза Gemfile, [`04_02 §11`](04_02_Business_Logic_and_Services) DOC-R.10) → `BurnCarbonTokensWorker` | `SilkenCarbonCoin.sol` | `slashUpTo(investor, maxAmount, contextHash)` (gated; бекенд `slash()` не кличе) | [SLASH-1] **positive-A gate** ([`05_05 §3.2`](05_05_Slashing_and_Risk_Policy)): прямий доказ Кат-A (`vandalism_breach` — єдиний A-сигнал у коді; авто-writer'а немає → ручна C→A ескалація, на практиці freeze-first) → SCC спалюються + `status = :breached`; інакше (вкл. `chainsaw_detected` — поза A-сетом, і писача-Солдата в нього більше немає: пʼєзо зрізано ⚖️ 2026-09-29, [`02_01 §6`](02_01_Hardware_Architecture_and_BOM)) → `:frozen` + Field-Audit `EwsAlert` (no burn, контракт лишається активним до C→A класифікації) |
| **Відсутність даних** (cluster-wide blackout — Starlink/шлюз) | `AiInsight.empty?` для кластера | `ContractHealthCheckService#flag_data_blackout!` | — (no on-chain дія) | `EwsAlert(:field_audit)` | **Force-majeure-сигнатура** (вкрадений/знищений шлюз, блекаут) → Field Audit (Category C), **НЕ** slash — карати лісника за збитий шлюз = false slash ([`05_05 §6`](05_05_Slashing_and_Risk_Policy)) |
| ~~**Дерево згоріло** (`critical_fire`)~~ | ⚫ страхову подію знято зрізом W3 2026-12-02 (§7). `fire_detected` лишається тривогою EWS — термальний поріг `temperature_c ≥ fire_limit` (`AlertDispatchService`, біом-адаптивний) | — | — | — | Параметричного страхування немає |
| ~~**Посуха** (`extreme_drought`)~~ | ⚫ страхову подію знято зрізом W3 2026-12-02 (§7). `severe_drought` авто-писача не має з 2026-10-10 (E.64 (A) · гілка (Б) [`00_07`](00_07_Action_Plan_Tracker) FW.66, [`03_04 §5.3`](03_04_mruby_Lorenz_Attractor)); наслідки, що висіли на гілці без гейта (протокол поливу з CRITICAL `emergency_response_undeliverable`), пішли разом із нею — споживачі чекають писача ([`00_07`](00_07_Action_Plan_Tracker) E.64) | — | — | — | Параметричного страхування немає |
| **Дострокове розірвання** (Early Exit клієнта) | `ContractTerminationService.call(contract)` | Sync, з консолі оператора (`terminate_early!`; API- чи UI-шляху немає) | `SilkenCarbonCoin.sol` | `slashUpTo(orgAddress, min(net_minted_SCC_кластера_за_ТЕРМІН_ДОГОВОРУ, balanceOf), contextHash)` — 🔴 [SLASH-1] **МОНЕТИ, не бали**; координата бази кластерна, але вікно — **термін цього договору** (`start_date … cancelled_at`, ⚖️ 2026-09-04 — §4 нижче несе підставу). Спалення — лише якщо `burn_accrued_points = true`; `contractual: true` — пропускає positive-A gate, бо це погоджена форфейтура, не slash-за-провину | `NaasContract.status = :cancelled`, ⛔ **повернення НЕМАЄ** — передоплачена послуга не повертається, early-exit-fee не існує (⚖️ 2026-08-29, §4 нижче + `msa_skeleton §B.6.3`) |
| **Успішне завершення** (контракт закінчився) | ⚠️ **писача НЕМАЄ:** scope `NaasContract.pending_completion` визначено, але не читає ніхто | ⚠️ `fulfill!` не викликає жоден код ([`00_07`](00_07_Action_Plan_Tracker) ARCH.123) | — | — | Сьогодні договір після `end_date` **лишається `:active`** — далі під щоденним аудитом (Celo-гейт знято зрізом W5), а слешинг-тригер для нього звужено, не закрито: новий доказ Кат-A, записаний після `end_date`, спалення не відчиняє (`Slashing::CauseEvidence` судить лише доказ, записаний у термін договору), але доказ, записаний у термін, ще `slash_evidence_validity_hours` після запису (дефолт 168 год, DAO-межі 1..8760) відчиняє вирок і після `end_date`; закриття — лише з консолі, звіту завершення немає (Filecoin знято зрізом W5) |
| **Смерть дерева** (біологічна) | `MaintenanceRecord` типу `biomass_extraction`, засвідчений ДРУГИМ підписантом | **`MaintenanceRecord#attest!`** → `declare_deceased!` (→ `Tree.status = :deceased`; ланку `PuroEarthPassportWorker` знято зрізом W5) — смерть оголошує незалежний ПІДПИС, не зцілення; `EcosystemHealingWorker` смерті більше не оголошує ([E.20] ⚖️ 2026-08-24/25) | ⚫ Puro.earth — знято зрізом W5 (заявку CORC звужено до маркера «чекає підпису», E.20) | D-MRV Biomass Passport | Заявка на biochar CORC — видає Puro.earth за власною методологією, не ми (акаунта Puro немає, наскрізного прогону не було — [`carbon_registry_matrix`](protocols/business/carbon_registry_matrix.md)) |
| **Щотижнева фіналізація** | Cron (понеділок 03:00 UTC) | `EthereumAnchorWorker` | Ethereum L1 | `storeStateRoot(bytes32)` ([`05_04`](05_04_Ethereum_L1_State_Anchor)) | State Root → Ethereum L1 (mainnet — після SEC.1) |

> ⚫ Рядки «Дерево згоріло / Посуха» були страховими подіями dual-trigger; тракт знято зрізом W3 (§7). Рядки лишено закресленими, щоб тексти, які на них посилались, мали адресу.

---

## 💰 3. Фінансові Константи (Financial Constants)

| Параметр | Значення | Джерело |
|---|---|---|
| **Конверсія: growth_points → SCC** | 10,000 growth_points = 1 SCC — поточне значення, DAO-live (`TokenomicsEvaluatorWorker.emission_threshold`), тож у MSA — лише як «поточний», дім значення — [`05_03`](05_03_Tokenomics_SCC_and_SFC) | [`05_03`](05_03_Tokenomics_SCC_and_SFC), `TokenomicsEvaluatorWorker` |
| **Денне накопичення** | **`[transitional]`** (`delta_t`-каденція + GP-магнітуда = заморожені placeholder, [`03_04 §4.3`](03_04_mruby_Lorenz_Attractor); мінт до свідка — рядок 🚦 «Перед польовим деплоєм» [`00_07`](00_07_Action_Plan_Tracker)). Величину тут НЕ переказуємо: самоузгоджена модель (пакети на добу × stored GP з ОДНОГО `delta_t`) — дім [`02_06 §7.1`](02_06_Unit_Economics_and_BOM), єдине джерело числа — `tools/firmware/scc_rate.rb` (`--assert` у смузі `Docs`). ⚠️ Модельна точка рухається з кожною зміною ціни циклу прошивки, стоїть на цілі сну класу Standby (у відвантаженому STOP2 — на порядок нижче) і падає з CCM-кадром — тож у MSA/SLA її НЕ можна подавати як обіцянку продуктивності. | [`02_06 §7.1`](02_06_Unit_Economics_and_BOM), `tools/firmware/scc_rate.rb`, [`02_03 §9`](02_03_BQ25570_MPPT_Nano_Power) |
| **Поріг емісії** | `Wallet.available_balance >= 10,000` (NET — сконвертоване лишається в `locked_balance`, [ARCH.94]) | `TokenomicsEvaluatorWorker` |
| ~~Страхова премія~~ | ⚫ знято зрізом W3 (Р2) | — |
| ~~Частка форестера~~ | ⚫ знято разом із премією (W3) | — |
| ~~Celo ReFi нагорода~~ | ⚫ знято зрізом W5 | — |
| ~~Solana мікро-нагорода~~ | ⚫ знято зрізом W5 | — |
| **Штраф / повернення при достроковому розірванні** | **НЕ існують** — Опція 1 MSA ([`msa_skeleton §B.6.3`](protocols/legal/msa_skeleton.md), ⚖️ founder 2026-08-29): передоплачена послуга не повертається, early-exit-fee немає взагалі; формули `calculate_early_exit_fee`/`calculate_prorated_refund` зняті з коду [BIZ.22, ⚖️ 2026-08-30] — redemption-механіка = securities-сигнал F5/F6 | `ContractTerminationService` (cancel + погоджена форфейтура) |
| **Поріг слешингу** | частка `slash_threshold` (дефолт 0.2, тобто >20%) дерев, ЩО ЗАСВІДЧИЛИ за добу, з `stress_index >= 0.83` — **обидва числа поточні дефолти, DAO-керовані**: `SystemParameter.current(:slash_threshold, default: 0.2)` і `SystemParameter.current(:stress_threshold, default: 0.83)` ← `ProtocolParameters.sol` (bounds 0.65..1.0 для стресу, [GOV.1]; обидва — [`05_06`](05_06_Governance_and_DAO)). ⚠️ Значення змінюється голосуванням, тож у MSA/SLA його НЕ можна подавати як зафіксовану контрактну умову — або цитуй як «поточний дефолт», або фіксуй КОНТРАКТНУ стелю окремо від протокольної | `ContractHealthCheckService` |
| **1 SCC = X кг CO₂** | ✅ **2000 SCC = 1 tCO₂ (1 SCC = 0.5 kg CO₂)** — `SystemParameter.current(:scc_per_tonne_co2, default: 2000)`, `ProtocolParameters.sol#sccPerTonneCo2()`. **Внутрішня облікова конвенція** Proof-of-Growth (Condition-прочитання — [`02_06 §7`](02_06_Unit_Economics_and_BOM)), НЕ registry-визнаний tCO₂e-кредит: продаваний кредит лише через незалежну методологію (BIZ.9); трек = MRV-Data-Provider/permanence-monitor | [BIZ.1] |
| **1 SCC = $Y (контрактна вартість)** | ⚠️ **Не зафіксовано, і курсу протокол не тримає ВЗАГАЛІ** — ні читача ціни, ні governance-параметра fallback-ціни: система міряє КІЛЬКІСТЬ (SCC), вартість множить сам споживач. Єдине місце, де долар за SCC узагалі фігурує, — sensitivity-крива payback-моделі [`02_06 §7.3`](02_06_Unit_Economics_and_BOM) ($0.15…$5.00), і це **вхід сценарію, а не курс системи**: цитувати її як ціну — помилка жанру. ⛔ Не заводь «тимчасовий» курс у сіди/`ProtocolParameters` заради одного екрана: ключ без читача = ручка, якою нікому крутити (гейт ARCH.104). Ціна повернення механізму названа чесно — це читання DEX-quoter'а (+ кеш і мітка при мовчанні), не архітектура; тригер — перший реальний споживач ціни (Tier A / registry-канал) | — (нема реалізації за призначенням) |

---

## 🔄 4. Життєвий Цикл NaaS Контракту

```
Organization pays for monitoring
           │
           ▼
    NaasContract (status: draft)
    start_date, end_date, total_service_fee
    cancellation_terms (JSONB)
           │
           │ activate!   (console only — no caller in code)
           ▼
    NaasContract (status: active)
    SCC emission does NOT read the contract status:
    tree active + beneficiary KYC + balance
    → MintBatchCollectorWorker (cron */5) → SCC.batchMint()
           │
           ▼
Daily Health Check
(ClusterHealthCheckWorker, cron 02:00 UTC)
     │
     │ > slash_threshold of witnesses critical
     ▼
positive-A gate (05_05 §3.2)
 ├ Cat-A → :breached
 │  BurnCarbonTokensWorker → SCC.slashUpTo()
 └ else → :frozen + Field-Audit EwsAlert   (the default today)
     │
     │ ≤ slash_threshold
     ▼
NaasContract (:active)
(Celo-винагороду знято W5; страхову гілку — W3)
     │
     │ end_date reached: NO writer (ARCH.123) — contract stays :active
     ▼
NaasContract (:fulfilled)
 (console only today)

EthereumAnchorWorker — weekly State Root → L1, independent of the contract
```

### Дострокове розірвання (Early Exit)

> **Опція 1 MSA** ([`msa_skeleton §B.6.3`](protocols/legal/msa_skeleton.md), ⚖️ founder 2026-08-29): передоплачена послуга **не повертається**, early-exit-fee **не існує**. Розрахунок refund/fee знято з коду [BIZ.22, ⚖️ 2026-08-30] — термінація це cancel + опційна **погоджена форфейтура** (`burn_accrued_points`, `contractual: true` — поза positive-A gate, [`05_05 §3.2`](05_05_Slashing_and_Risk_Policy)).
>
> 🔴 **Що саме означає «нараховане» — ⚖️ присуд 2026-09-04 (делеговано founder'ом): емісія кластера, намінтована ПОКИ ЦЕЙ ДОГОВІР ДІЯВ** (`start_date … cancelled_at`), а не за весь час життя кластера. Доти вікна не було зовсім, тож достроковий вихід із місячного **продовження** палив емісію за роки під ПОПЕРЕДНІМ договором — повністю виконаним і оплаченим; це конфіскація, а не форфейтура, і напрямок помилки завжди був проти утримувача. 🔑 Присуд рухає код **У БІК** підписуваного документа, а не від нього: [`msa_skeleton §B.6.4`](protocols/legal/msa_skeleton.md) взагалі заперечує burn при termination-for-convenience («токен, раз виданий, є власністю Клієнта»), а кожна клієнт-видима поверхня — MSA, §5 нижче й усі чотири локалі (`contracts.show.legal.burn_points`) — каже «**нараховані**» без жодної шкали, тобто читається як «за цим договором». **Після присуду цей підпис став ПРАВДИВИМ** для кожного кластера з одним договором, включно з усім B2C (де кластер однодеревний за побудовою, §1.2). ⚖️ **Перетин термінів — присуд 2026-09-04: НЕ забороняємо, РОЗКРИВАЄМО.** Питання звучало «заборонити перетин чи попередити підписанта», і вимір зняв першу опцію: [`msa_skeleton §B.3`](protocols/legal/msa_skeleton.md) робить **Order Form** носієм ділянки, Service Term І обраного Tier'а, а сам Order Form «замінює `NaasContract`-запис» — отже зміна Tier'а всередині терміну природно дає ДРУГИЙ запис із перехлестом, і схемна заборона суперечила б структурі договору, який ми ж пишемо. ⊕ Другий вимір знімає й гостроту: `clusters.organization_id` один, а `activate!` не має ЖОДНОГО викликача в коді — договори переводить у дію людина з консолі, тож найчастіша форма співіснування є **достроковим продовженням**, чиї терміни НЕ перетинаються, і вікно розводить його точно. 🔴 **Тож лишається рівно обовʼязок РОЗКРИТТЯ, і він тепер формулюється точно:** база = емісія кластера за Service Term ЦЬОГО Order Form, а якщо термін іншого Order Form накриває той самий період, його емісія лежить усередині тієї ж бази — тобто достроковий вихід з одного залучення може спалити монети, за які платив і другий. Жоден підписуваний документ цього не каже; клауза належить [`msa_skeleton §B.6.4`](protocols/legal/msa_skeleton.md), а стан її написання — [`00_07`](00_07_Action_Plan_Tracker) `BIZ.2` (дім MSA). ⚠️ Нового пункту під це свідомо НЕ заводимо: відкритої роботи тут рівно одна — КЛАУЗА, а BIZ.2 уже закривав дефект того самого роду (подвійне визначення Tier, ⚖️ 2026-08-28). Обчислювальна половина лишається провенансом `SLASH-1`. ⛔ Носія «яка монета під яким договором» не заводимо: величина не має ВИЗНАЧЕННЯ, доки кластер несе кілька договорів ([ARCH.103] зняв `emitted_tokens` саме тому).

```
Operator (console) → terminate_early!   (no API or UI path)
           │
           ▼
ContractTerminationService
  validate_termination! (min_days_before_exit)
           │
           ├─ burn_accrued_points = true
           │      → BurnCarbonTokensWorker → SCC.slashUpTo()
           │
           ▼
NaasContract (status: cancelled, cancelled_at: now)
```

---

## 🗃️ 5. Структура Даних (Data Model)

> **Значення тут — дзеркало SSOT, правити в [`04_01`](04_01_Data_Models_and_Entities).** Нижче лише ті поля, що несуть БІЗНЕС-семантику NaaS; повний набір колонок (включно з lineage-курсором `lineage_cursor_at`/`lineage_cursor_log_id` [MRV.1], якого тут свідомо немає — він про мінт-вікно, не про контракт) живе в домі моделей.

### NaasContract (таблиця `naas_contracts`)

| Поле | Тип | Опис |
|---|---|---|
| `organization_id` | bigint FK | Організація-клієнт |
| `cluster_id` | bigint FK | Лісовий кластер під захистом |
| `total_service_fee` | numeric | Загальна сума оплати за послугу (USDC/USD) |
| `start_date` | timestamp | Дата початку контракту |
| `end_date` | timestamp | Дата закінчення контракту |
| `status` | integer (enum) | `draft(0)`, `active(1)`, `fulfilled(2)`, `breached(3)`, `cancelled(4)` |
| `cancellation_terms` | jsonb | `early_exit_fee_percent`, `burn_accrued_points`, `min_days_before_exit` |
| `cancelled_at` | timestamp | Час дострокового розірвання |
| ~~`hadron_asset_id`~~ | — | ⚫ колонку знято міграцією W5 (`RemoveW5VendorColumns`); RWA-реєстрація ділянки (BIZ.11) провайдера так і не мала |

### Wallet (таблиця `wallets`)

| Поле | Тип | Опис |
|---|---|---|
| `tree_id` | bigint FK | Прив'язка до конкретного дерева |
| `balance` | numeric | **GROSS**-лічильник `growth_points`: усе, що дерево заробило за життя — він **НЕ спадає при мінті** [ARCH.94]. ⛔ Не читати як «доступні»: скільки ще конвертовно, каже `available_balance` |
| `locked_balance` | numeric (default: 0.0) | NET-позначка балів, уже СКОНВЕРТОВАНИХ у SCC: ставить її `lock_and_mint!`; після успішного мінту не звільняється (семантика RESERVE, не ескроу [ARCH.94], [`04_01 §6`](04_01_Data_Models_and_Entities)), повертається лише на провалі mint-tx (`BlockchainTransaction#release_locked_points_on_fail!`, rollback) |
| `crypto_public_address` | varchar | Polygon-адреса для SCC |
| `organization_id` | bigint FK | Організація-власник (для агрегованого гаманця) |
| ~~`solana_public_address`~~ | — | ⚫ колонку знято міграцією W5 (`RemoveW5VendorColumns`) |
| `hadron_kyc_status` | varchar (default: 'pending') | KYC статус: `pending`, `approved`, `rejected` |

> ⚫ `ParametricInsurance` (таблиця `parametric_insurances`) знято зрізом W3 2026-12-02 міграцією `RemoveW3Insurance`; схема — тег `pre-w3-cut-2026-12-02`.

---

## 🔑 6. Ієрархія Ролей та Доступу

Застосункові ролі та їхній скоуп даних — дім [`04_03 §3`](04_03_REST_API_v1_Reference) (RBAC) + [`04_03 §3.1`](04_03_REST_API_v1_Reference) (acting-organization). Тут лише те, що несуче для NaaS: **скоуп даних відв'язано від ролі** — у контексті ОДНІЄЇ організації за раз працюють усі, включно з `super_admin`, який її лише перемикає. `NaasContractPolicy` не має super_admin-гілки взагалі: і `show?`, і `Scope` стоять на одній умові приналежності організації.

**Права на смарт-контракт (Polygon) — дім [`05_03`](05_03_Tokenomics_SCC_and_SFC), тут НЕ дублюються.**

> 🏠 **One-Home:** матриця дозволів, ієрархія ролей SCC/SFC, розподіл ключів і **реєстр стоячих повноважень після деплою** живуть у [`05_03`](05_03_Tokenomics_SCC_and_SFC) (§Ієрархія Ролей · §Матриця Дозволів · §Admin-Role Split · §Стоячі повноваження [ARCH.112]) — реєстр домів [`00_06 §2`](00_06_SSOT_Documentation_Standard). Несуче для NaaS лишається одне: **`mint()` і `slash()` підписують ФІЗИЧНО РІЗНІ ключі** (`ORACLE_MINTER_PRIVATE_KEY` ⊥ `ORACLE_SLASHER_PRIVATE_KEY`, E.2) — компрометація одного не дає повного контролю над токеноекономікою; легасі спільний `ORACLE_PRIVATE_KEY` retired повністю [INF.22].
>
> ⛔ **Не заводити тут другу матрицю on-chain ролей — виміряно й відкинуто.** Копія старіє **лише в бік «менше ролей, ніж насправді»**: ролі роздають окремими комітами, а перелік пишуть один раз. Конкретно: `ADMIN_ADDRESS` (Gnosis Safe) тримає **`PAUSER_ROLE`**, а `DEFAULT_ADMIN_ROLE` на токенах — **Timelock** (`contracts/script/Deploy.s.sol`); зворотне твердження описує рівно ту конфігурацію, яку [`05_03 §Admin-Role Split`](05_03_Tokenomics_SCC_and_SFC) називає ЗАГРОЗОЮ («ключ у Safe без затримки → миттєвий катастрофічний mint»).

---

## 🛡️ 7. Параметричне Страхування (Insurance Layer) — ⚫ знято зрізом W3

> ⚫ **Страховий шар знято цілком 2026-12-02** — поліс, dual-trigger оракул, обидва режими виплати (Internal-мінт і Etherisc DIP), резервний стоп-лос, супутниковий свідок і премія NaaS (⚖️ founder «П4 — W3», [`01_03 §4`](01_03_EBFC_Enzymatic_Bio_Fuel_Cell); [`00_07`](00_07_Action_Plan_Tracker) DOC-T.131). Номер секції лишається адресою; тіло — тег `pre-w3-cut-2026-12-02`. Власної підстави запис W3 не має; підстава різати грошовий шлях блоками — [`01_03 §4`](01_03_EBFC_Enzymatic_Bio_Fuel_Cell) ⊕ «П4 — перегляд» (з подання, машинна: «Б4 — до свідка росту карбувати нема з чого»). Про сам пул — у питанні Р2 (премія), на яке founder відповів «так»: «Пул не виплачував ніколи (kill-switch вимкнено)»; машинне прочитання — Trigger-1 за дефолту не озброювався, Trigger-2 не давав ніхто, поліса не створював жоден прод-шлях. Що пережило зріз — надгробок [`05_05 §4`](05_05_Slashing_and_Risk_Policy).

---

## ⚖️ 8. Юридичні та бізнес-передумови (дім стану — трекер BIZ.*)

> **Ця секція не специфікує передумови — вона на них ВКАЗУЄ** (DOC-T.68 фаза 5, 2026-08-10). Звірка колишніх блоків-специфікацій показала, що **кожен уже має пункт у трекері, причому багатший**: трекер несе не лише «чого бракує», а й стан артефакту, виконавця, гейти й ратифіковані присуди. Дублювання коштувало дорожче за навігацію — сторінка почала розходитись із власним трекером (див. 🔴 нижче).

| Передумова | Дім стану |
|---|---|
| B2B MSA + SLA + Subscription Order Form (каркас — [`msa_skeleton.md`](protocols/legal/msa_skeleton.md)) | [`00_07`](00_07_Action_Plan_Tracker) BIZ.2 |
| B2C ToS / Privacy / Cookie (чернетки — [`b2c_tos_privacy.md`](protocols/legal/b2c_tos_privacy.md)); CCPA/CPRA — напрям «так» (founder 2026-08-29), відкрито КОЛИ й у якій формі, тригер — перша B2C-поверхня для резидентів США або US-контрагент | [`00_07`](00_07_Action_Plan_Tracker) BIZ.3 |
| Машинна інтеграційна поверхня для Клієнта (OpenAPI-контракт · org-scoped outbound-webhooks). ⚠️ Канон її НЕ обіцяє: [`00_01 §8`](00_01_Vision_Mission_and_Roadmap) тримає production API-доступ серед **УТРИМУВАНИХ** активів — а чернетковий шар уже продає «Tier A (Dashboard + API)» | [`00_07`](00_07_Action_Plan_Tracker) ARCH.63 |
| KYC/AML-процес для B2B (регуляторний шар поверх `hadron_kyc_status`) | [`00_07`](00_07_Action_Plan_Tracker) BIZ.20 |
| B2B Fiat-to-Retirement SPV (юрисдикція · ліцензія · кастодіан · сертифікат-флоу) | [`00_07`](00_07_Action_Plan_Tracker) BIZ.15 |
| Юр-оболонка DAO (LLC / Swiss Verein / Wyoming DUNA) — механіка вже в [`05_06`](05_06_Governance_and_DAO) | [`00_07`](00_07_Action_Plan_Tracker) BIZ.20 |
| Реєстрація лісової ділянки як RWA (партнер-лісокористувач · кадастр · biomass appraisal) | [`00_07`](00_07_Action_Plan_Tracker) BIZ.11 |
| SFC vote-escrow у вікні breach→slash | [`00_07`](00_07_Action_Plan_Tracker) BIZ.14 |
| Customer-facing availability-SLA (≠ `§2` — та таблиця про юр-подію→tx) | [`00_07`](00_07_Action_Plan_Tracker) BIZ.18 |
| Company-level E&O / liability (≠ знятого INS.1, що страхував КЛІЄНТА) | [`00_07`](00_07_Action_Plan_Tracker) BIZ.21 |
| Biodiversity-монетизація як другий вимір поверх вуглецю (stewardship ⊥ offset; desk — [`carbon_integrity_standards`](protocols/business/carbon_integrity_standards.md)) | [`00_07`](00_07_Action_Plan_Tracker) BIZ.23 |
| Securities fact-pattern: інвест-МОВУ знято з вітрини й локалей, refund/exit-fee — з коду; **механіка знята НЕ вся** (обчислювані pooled 5%/95% — переказу в коді немає, §1.1 — · форфейтура-опція, custodial-гаманець; DePIN-винагороди знято зрізом W5, а питання про них — з пакета юристу, ⚖️ делеговано 2026-12-01), і відкритий — висновок крипто-юриста на as-built перед першим live-mint | [`00_07`](00_07_Action_Plan_Tracker) BIZ.22 |

🔴 **Чому дублювання тут було небезпечнішим за звичайний drift, і це доказ, а не побоювання.** Дві заяви цієї секції встигли розійтися з трекером у бік, який шкодить: (1) вона називала підставою RWA-пілоту «двосторонній меморандум ЧНУ + СЄУ» — документ, що не підписаний, не планується і не міг би дати прав на ділянку ПЗФ, бо обидві сторони є ВНЗ, а не розпорядниками лісу; (2) вона оцінювала вікно vote-escrow у «1–5 хв», тоді як звірка з кодом показала, що бекенд-автоматизації SFC-slash **не існує взагалі**, тобто вікно невизначене. Обидві виправлені у своїх домах. **Правило, куплене цим:** сторінка, що специфікує ВІДКРИТЕ, застаріває швидше за сторінку, що описує ЗБУДОВАНЕ, — тож відкрите живе в трекері, а канон на нього вказує.

---

## 🔌 10. API-поверхня NaaS-контрактів — дім [`04_03`](04_03_REST_API_v1_Reference)

> 🏠 **One-Home:** повний контракт REST API v1 — маршрути, формати відповідей, RBAC — живе в [`04_03`](04_03_REST_API_v1_Reference), і кожен рядок там стоїть під гейтом `route_doc_parity_spec`. Портфельна аналітика NaaS-контрактів описана в [`04_03 §5.14б`](04_03_REST_API_v1_Reference).
>
> ⛔ **Не вести тут другого переліку ендпоінтів — виміряно й відкинуто 2026-09-04 (DOC-T.98).** Копія мала НУЛЬ вхідних рефів у `docs/` (три коментарі коду й спек, що цитували її шкалу `0..1`, перенаправлено на [`04_03 §5.14б`](04_03_REST_API_v1_Reference) 2026-11-21), стояла поза Метою цієї сторінки («за яким договором», не «яким HTTP»), і подавала `attested_value_usd` звичайним полем — тоді як [`04_03 §5.14б`](04_03_REST_API_v1_Reference) несе присуд «**`null` НАЗАВЖДИ**» (⚖️ founder 2026-08-20). Ціна саме тут була найвища: аудиторія цієї сторінки комерційна, і вона прочитала б поле як живу фіат-оцінку активу.

## 📌 Висновки (Summary)

| Аспект | Поточний стан |
|---|---|
| **Бізнес-логіка (код)** | 🟡 Стан-машина договору, слешинг-чокпоінт (дефолтний результат — freeze, positive-A gate [`05_05 §3.2`](05_05_Slashing_and_Risk_Policy)) і термінація з форфейтурою — реалізовані; життєвий цикл — ні: `activate!` і `terminate_early!` лише з консолі, `fulfill!` без писача (ARCH.123). Insurance-механіку (oracle/payout) знято зрізом W3 2026-12-02 (§7): справжнього вердикту вона не дала жодного разу |
| **On-chain механіка** | 🟡 Контракти **code-complete + CI-audited** (Slither/Aderyn/Halmos+hevm/Medusa), але на MAINNET **ще не задеплоєно** (testnet-двійники Amoy/Sepolia живі з 2026-09-01/02 — DEPLOY-1 Фаза 2t, адреси в [`06_01 §DEPLOY-DAY`](06_01_Deployment_Kamal_Terraform)); mainnet-deploy gated на SEC.1 (Safe/Timelock) + BIZ.22 (securities-**висновок** юриста перед першим live-mint; напрямок ратифіковано 2026-08-28, гейтом лишається консультація) |
| **D-MRV підкріплення** | ⚫ peaq DID · IoTeX W3bstream · The Graph · Chainlink PATH 1 знято зрізом W5 ([`00_07`](00_07_Action_Plan_Tracker) DOC-T.131; присуд «(А) різати блоками» — [`01_03 §4`](01_03_EBFC_Enzymatic_Bio_Fuel_Cell)); доказ дерева тепер тримають hash-ланцюг `AuditLog` і тижневий якір L1 ([`05_04`](05_04_Ethereum_L1_State_Anchor)) |
| **B2B продажі** | 🔴 Заблоковано: MSA, SLA, KYC відсутні |
| **B2C онбординг** | 🔴 Заблоковано: ToS, Privacy Policy відсутні |
| **CO₂ методологія** | ✅ 2000 SCC = 1 tCO₂ (1 SCC = 0.5 kg CO₂) — on-chain + SystemParameter. **Внутрішня облікова конвенція**, НЕ registry-визнаний кредит (§3) |
| **DAO Governance** | 🟡 SFC `slash()`/`slashUpTo()` реалізовано, але кличе їх **лише ручний DAO/Timelock** (бекенд-автоматизації немає) → vote-power-вікно необмежене; Vote Escrow — **рекомендований** доп-захист (§8) |
| **RWA реєстрація** | 🟡 Код є, адресата немає: вендора, чиє імʼя носить код, не існує, провайдера ERC-3643 не обрано; правова природа запису — чекає RWA-меморандуму ([`00_07`](00_07_Action_Plan_Tracker) BIZ.11) |
| **DB schema** | ✅ Узгоджено (`signed_at` прибрано з коду) |

---
