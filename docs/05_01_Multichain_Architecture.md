# 05_01: Мультичейн Архітектура (10-Chain Ecosystem)

## 🎯 Мета

**Сторінка-залишок.** Топологію десяти мереж знято зрізами грошового шляху: вісім зовнішніх ланок — зрізом W5, Polygon із мінтом SCC — зрізом W1 (⚖️ «П4 — W1», [`01_03 §4`](01_03_EBFC_Enzymatic_Bio_Fuel_Cell)); [`00_07`](00_07_Action_Plan_Tracker) DOC-T.131. Живою лишилась одна мережа — Ethereum L1 тижневого якоря: картка №10 (§1), рольова таблиця (§2), дзеркало формули leaf0 (§4, під гейтом `scripts/anchor_payload_sync.rb`), ENV якоря (§5) й індекс воркерів (§7); дім якоря — [`05_04`](05_04_Ethereum_L1_State_Anchor). Сторінка зветься за знятим предметом; номери секцій і карток лишаються адресами для вхідних рефів; перейменування й доля — крок 3 DOC-T.131.

---

## ✅ Статус

- **Поточний TRL:** TRL 4 — ⚠️ це TRL модуля 05 ([`00_03 §1`](00_03_TRL_Matrix_HIL_and_Beyond)), не цієї сторінки: з десяти мереж жива одна, Ethereum L1 тижневого якоря, а підтверджених якорів поки немає на жодній мережі ([`05_04`](05_04_Ethereum_L1_State_Anchor)). ⊕ [DOC-T.131 · W5, 2026-11-30] Відтоді зрізом W5 знято вісім зовнішніх ланок — у кодбейсі лишились Polygon і Ethereum L1, а «10 мереж» у назві доку й §1 — адреси, не стан. ⊕ [DOC-T.131 · W1, 2026-12-04] Polygon знято зрізом W1 (⚖️ «П4 — W1», [`01_03 §4`](01_03_EBFC_Enzymatic_Bio_Fuel_Cell)) — у кодбейсі лишився Ethereum L1.
- **Відкрите:** застосування W1 і долю сторінки (крок 3) веде [`00_07`](00_07_Action_Plan_Tracker) DOC-T.131. ⚫ **dClimate: вендора зрізано ⚖️ 2026-09-05, ногу — ⚖️ 2026-12-02 («П4 — W3», [`01_03 §4`](01_03_EBFC_Enzymatic_Bio_Fuel_Cell)): службу, воркер, `satellite_status` і `dclimate_ref` знято цілком.** Підстава вендорського присуду лишається уроком: (а) хост мертвий; (б) нотаризації ми не отримували НІКОЛИ — `dclimate_ref` генерувався цілком у нас, клас **СЛОВО** (дім уроку — [`05_05 §3.2`](05_05_Slashing_and_Risk_Policy)); (в) джерело під вендором живе й пряме (`firms.modaps.eosdis.nasa.gov`, VIIRS/Suomi NPP), але це служба ОДНОГО іноземного уряду, тобто канал, який можна відібрати. Супутниковий свідок, якщо повернеться, — пряме джерело за формою [`00_07`](00_07_Action_Plan_Tracker) ARCH.75; тіло — тег `pre-w3-cut-2026-12-02`.

---

## 🔗 Cross-references

| Ресурс | Опис |
|--------|------|
| [`05_02` — Proof of Growth Pipeline](05_02_Proof_of_Growth_Pipeline) | Proof of Growth (consensus, верифікація) |
| [`05_03` — Tokenomics SCC and SFC](05_03_Tokenomics_SCC_and_SFC) | Сторінка-залишок: контракти токена знято зрізом W1; реєстр стоячих повноважень і дім версії solc |
| [`05_04` — Ethereum L1 State Anchor](05_04_Ethereum_L1_State_Anchor) | Ethereum L1 фіналізація (state root) |
| [`05_05` — Slashing and Risk Policy](05_05_Slashing_and_Risk_Policy) | Сторінка-залишок: слешинг знято зрізом W2; таксономія `СЛОВО` ⊥ `КОЛОНКА` ⊥ `ФОЛБЕК` (§3.2) |
| [`05_06` — Governance and DAO](05_06_Governance_and_DAO) | Сторінка-залишок: on-chain DAO знято зрізом W4, Timelock — зрізом W1 |
| [`04_02` — Business Logic and Services](04_02_Business_Logic_and_Services) | Web3 Utility Layer (§1) — класи, що їх тримає якір; `Security::Web3NetworkGuard` (§8) |
| [`00_07` — Action Plan Tracker](00_07_Action_Plan_Tracker) | **Відкрите** (SSOT): DOC-T.131 — застосування W1, доля сторінки; супутникового свідка знято зрізом W3, деталі вище |

## 📑 Зміст

<!-- TOC:AUTO:START -->
- [0. Модульний DePIN Стек: Рольова Карта (The Protocol Symphony)](#-0-модульний-depin-стек-рольова-карта-the-protocol-symphony)
- [1. Топологія 10 Мереж (The 10-Network Stack)](#-1-топологія-10-мереж-the-10-network-stack)
- [2. Консенсус "Proof of Growth" — РОЛЬОВА карта мереж (кроки → (05_02_Proof_of_Growth_Pipeline))](#-2-консенсус-proof-of-growth--рольова-карта-мереж-кроки--05_02)
- [3. Смарт-Контракти на Polygon — де вони живуть (поверхня → (05_03_Tokenomics_SCC_and_SFC)) — ⚫ знято зрізом W1](#-3-смарт-контракти-на-polygon--де-вони-живуть-поверхня--05_03---знято-зрізом-w1)
- [4. Абсолютна Фіналізація (Ethereum State Root Anchoring)](#-4-абсолютна-фіналізація-ethereum-state-root-anchoring)
- [5. Конфігурація Credentials та ENV](#-5-конфігурація-credentials-та-env)
- [6. Shared Infrastructure Layer](#-6-shared-infrastructure-layer)
- [7. Повна Матриця Сервісів та Черг](#-7-повна-матриця-сервісів-та-черг)
<!-- TOC:AUTO:END -->

---

## 🏗️ 0. Модульний DePIN Стек: Рольова Карта (The Protocol Symphony)

⚫ **«Симфонію» з шести шарів знято зрізом W5** ([`00_07`](00_07_Action_Plan_Tracker) DOC-T.131; присуд — [`01_03 §4`](01_03_EBFC_Enzymatic_Bio_Fuel_Cell) ⊕ «П4 — W5»). Вона описувала стек, у якому кожна мережа мала свою роль: peaq — ідентичність, IoTeX — верифікація, Chainlink — міст, Solana — виплати, Filecoin — памʼять, Polygon + L1 — фіналізація. З цього стеку живими лишились **Polygon** (мінт SCC, сам ріжеться блоками до W1) і **Ethereum L1** (тижневий state-root якір). Тому наратив «навіщо стільки мереж», рядки «для грантових заявок» і перелік SDK «permissionless integration» більше НЕ правдиві: ⛔ не цитувати їх назовні. Що лишиться продуктом, вирішує ⚖️-нога «фасад проєкту» DOC-T.131. ⊕ 2026-12-01: присуджено — «Свідок без токена»: токенна економіка йде з місії й фасаду, код ріжеться блоками; присуд — [`00_01 §1`](00_01_Vision_Mission_and_Roadmap). Тіло — тег `pre-web3-cut-2026-11-30`. ⊕ 2026-12-04: Polygon знято зрізом W1 (⚖️ «П4 — W1», [`01_03 §4`](01_03_EBFC_Enzymatic_Bio_Fuel_Cell)) — живим лишився Ethereum L1.

### Статус Імплементації по Мережах

🔑 **Колонка «Статус» судить НАШ КОД, і читається як твердження про ЧУЖИЙ КАНАЛ — розрізняй при кожному новому рядку [ARCH.118].** `✅ Real` означає «інтеграцію написано й вона не заглушка», ніколи «ендпоінт відповідає». Ціна злиття виміряна 2026-09-04: тут стояло Filecoin `✅ Real`, тоді як [`06_08 §2.2`](06_08_Resilience_and_Failover_Policy) того самого репозиторію про той самий сервіс казав `ACTIVATION-GATED` після 97 подій Sentry за чотири хвилини. **Досяжність вендора — окреме твердження й окремий вимір**; коли він зроблений, він і його дата стоять у «Примітці», а не в статусі.

| # | Мережа | Сервіс | Статус | Примітка |
|---|--------|--------|--------|----------|
| 5 | Polygon | — | ⚫ знято зрізом W1 | тіло — тег `pre-w1-cut-2026-12-04` |
| 10 | Ethereum L1 | `Ethereum::StateAnchorService` | ✅ Real | `storeStateRoot(bytes32)` через Alchemy Ethereum RPC |

**Легенда:** ✅ Real = Бойова імплементація з реальними RPC-викликами · ⚠️ Hybrid = Працює в реальному режимі з credentials, fallback до симуляції без них · ⚠️ Devnet = Бойова логіка, але транзакції йдуть на Devnet (simulateTransaction)

---

## 🌐 1. Топологія 10 Мереж (The 10-Network Stack)

SilkenNet не покладається на один блокчейн. Для забезпечення максимальної безпеки, масштабованості та compliance, система розподіляє функції (Зберігання, Верифікація, Економіка, Фіналізація) між спеціалізованими протоколами.

> ⊕ **[DOC-T.131 · W5, 2026-11-30]** З десяти мереж цієї топології живими лишились Polygon (до W1) і Ethereum L1; картки знятих — надгробки з тим самим номером, заголовок секції лишено як адресу. ⊕ 2026-12-04: Polygon знято зрізом W1 — живий Ethereum L1.

### Рівень 1: Дані та Зберігання (Data & Storage)

> ⚫ **Streamr знято 2026-09-03** (⚖️ founder, [`00_07`](00_07_Action_Plan_Tracker) ARCH.118 — won't-do роду КОНСТРУКЦІЯ, не дефект): у Streamr 1.0 центрального REST-хоста немає (`brubeck` data-api мертвий з 2026-08-30), публікація лише через ВЛАСНИЙ broker-вузол або SDK — тобто ціна утримання = ще один вузол у стеку заради спостерігача, що нічого не гейтить, а під критерієм місії ([`00_01 §1.1`](00_01_Vision_Mission_and_Roadmap)) він дублював наше ж свідчення (Postgres + Turbo-стрічка + Prometheus) і не додавав незалежного. Знято тим самим комітом: сервіс, воркер, метрика `silkennet_streamr_broadcast_failures_total`, `PF_STREAMR_GAP` (guarded hook, що завжди віддавав 0 — [`05_05 §6`](05_05_Slashing_and_Risk_Policy)), креденшели й ENV; §7-матриця та цей перелік перенумеровано.

⚫ **Filecoin / IPFS знято зрізом W5** ([`00_07`](00_07_Action_Plan_Tracker) DOC-T.131; присуд — [`01_03 §4`](01_03_EBFC_Enzymatic_Bio_Fuel_Cell) ⊕ «П4 — W5»): архівна нога `AuditLog` і пін архів-батчів телеметрії; доказом лишаються hash-ланцюг `AuditLog` і тижневий якір L1 ([`05_04`](05_04_Ethereum_L1_State_Anchor)). Тіла — тег `pre-web3-cut-2026-11-30`.

---

### Рівень 2: Довіра та Верифікація (Verification)

### Рівень 3: Фінанси та Економіка (Primary Chain & Parallel Rails) — ⚫ знято зрізом W1

> ⛔ **ESG-погашення SCC через KlimaDAO не будуємо** (⚖️ founder 2026-10-26, [`00_07`](00_07_Action_Plan_Tracker) ARCH.95). Функції `retire(uint256)` немає в жодному з трьох перевірених агрегаторів (2026-10-26), і сила свідків різна: Infinity Diamond на Polygon (`0x8cE54d9625371fb2a068986d32C85De8E6e995f8`) — `facetAddress(0x3790cf57)` повертає нульову адресу при позитивному контролі (селектор гасіння `0x1c79d29a` фасет має), виміряно власноруч; V1-агрегатор — селектора немає в байткоді імплементації, вимір делегованого агента; агрегатор Klima 2.0 на Base — `facetAddress` теж нуль, звіт агента без позитивного контролю (провенанс обох — корпус естафет). Гасять вони лише кредити, визнані реєстром мосту (на Polygon — Toucan · Moss · C3 · ICR · COOREST · CMARK, на Base — Toucan Puro · CMARK · UCR), тож SCC там гасити нічого. Офсет клієнта — шлях SPV і зовнішнього реєстру ([`00_07`](00_07_Action_Plan_Tracker) BIZ.15 [⊕ 2026-12-16: у §🗄️ — архів вуглецевої четвірки]). ⊕ Друга підстава того ж присуду: після Р11 [`HW.54`](00_07_Action_Plan_Tracker) (SCC не офсет — [`00_04 §1.1`](00_04_Nature_as_a_Service_Contracts)) погашення SCC не засвідчувало б вуглецю й на живому агрегаторі, а доказом для ESG-звіту клієнта лишається lineage-бандл MRV.1 (`Mrv::LineageReportService` — [`04_02 §5`](04_02_Business_Logic_and_Services); ⊕ [DOC-T.131] — свідчення даних дерев, не кредитів); провенанс виміру агрегаторів — корпус естафет `handoff/2026-10-26_arch95_klima.md`. ⊕ 2026-12-04: SCC знято зрізом W1 (⚖️ «П4 — W1», [`01_03 §4`](01_03_EBFC_Enzymatic_Bio_Fuel_Cell)) — гасити нема чого й у нас; заборону з підставою не переписано, а lineage-бандл MRV.1 живе.

#### 5. Polygon (Primary EVM) — ⚫ знято зрізом W1

⚫ **Знято зрізом W1** (⚖️ «П4 — W1», [`01_03 §4`](01_03_EBFC_Enzymatic_Bio_Fuel_Cell)): контракти SCC і Timelock, сервіси мінту, аудиту supply й відкату, воркери мінту, підтвердження й токеноміки, черги `web3_critical`/`web3`/`web3_emission`, гарди мінту (KYC бенефіціара, мертвий PATH 1, баланс оракула, Kredis-лок, circuit-break), Dynamic Tax і ENV `ALCHEMY_POLYGON_RPC_URL`/`ORACLE_MINTER_PRIVATE_KEY`/`CARBON_COIN_CONTRACT_ADDRESS`; тіло — тег `pre-w1-cut-2026-12-04`. Тестнетні SCC і Timelock на Amoy — датований запис у реєстрі стоячих повноважень [`05_03`](05_03_Tokenomics_SCC_and_SFC).

#### 7. Solana (Micro-Rewards)

⚫ **Знято зрізом W5** ([`00_07`](00_07_Action_Plan_Tracker) DOC-T.131; присуд — [`01_03 §4`](01_03_EBFC_Enzymatic_Bio_Fuel_Cell) ⊕ «П4 — W5»): сервіс мікровинагород USDC і сервіс батч-виплат (E.61), два воркери, годинний крон, гаманець SOL-платника й флоат USDC у `Treasury::MonitorService`, бут-правило A4 (`solana_violations`) і каскад RPC. Пускач стояв лише в колбеку Chainlink (PATH 1, ніколи не підключений) — нога не стріляла жодного разу. Рядки `blockchain_transactions` мережі `solana` (`usdc`), їхні експлорер-лінки лишаються до W1 [⊕ 2026-12-04: таблицю `blockchain_transactions` знято міграцією W1]; колонки `solana_public_address` знято міграцією W5 (`RemoveW5VendorColumns`). Урок цієї ноги, що переживає її, — **валюта рядка ⊥ його транспорт** [ARCH.120]: дім правила — картка `token_type` у [`04_01`](04_01_Data_Models_and_Entities) [⊕ 2026-12-04: картку знято зрізом W1 разом із таблицею `blockchain_transactions`; урок без предмета живе в гочі `web3-pipeline` #34] (базу слешингу знято зрізом W2 — [`05_05 §3`](05_05_Slashing_and_Risk_Policy), надгробок), інстанс — §🗄️ ARCH.120. Тіла — тег `pre-web3-cut-2026-11-30`.

#### 8. Celo (ReFi Community Rewards)

⚫ **Знято зрізом W5** ([`00_07`](00_07_Action_Plan_Tracker) DOC-T.131; присуд — [`01_03 §4`](01_03_EBFC_Enzymatic_Bio_Fuel_Cell) ⊕ «П4 — W5»): сервіс винагород cUSD, три воркери, підписант `ORACLE_CELO_PRIVATE_KEY`, каскад RPC і бут-правила E.49. Рядки `blockchain_transactions` мережі `celo` (`cusd`) і їхні експлорер-лінки лишаються до W1 [⊕ 2026-12-04: таблицю `blockchain_transactions` знято міграцією W1]. Тіла — тег `pre-web3-cut-2026-11-30`.

---

### Рівень 4: Мости та Фіналізація (Bridging & Finality)

#### 10. Ethereum L1 (State Root Anchoring)

Раз на тиждень корінь стану лісу — Merkle над leaf0 і субкоренями кластерів, SHA-256, грошових сум немає — записується в контракт `StateRootAnchor` на Ethereum L1. На mainnet контракту ще немає, а підтверджених якорів поки немає на жодній мережі ([`05_04`](05_04_Ethereum_L1_State_Anchor)).

| Параметр | Значення |
|----------|----------|
| **Сервіс** | `Ethereum::StateAnchorService` |
| **Воркер** | `EthereumAnchorWorker` |
| **Черга** | `web3_low` (пріоритет 8) |
| **Retry** | 5 |
| **Unique** | `unique_for: 7.days` (запобігає перетину тижневих циклів) |
| **ENV** | `ETHEREUM_ANCHOR_PRIVATE_KEY`, `ETHEREUM_ANCHOR_CONTRACT`, `ETHEREUM_MAX_FEE_GWEI`, `ETHEREUM_PRIORITY_FEE_GWEI`, `ETHEREUM_GAS_LIMIT` |
| **RPC** | `ALCHEMY_ETHEREUM_RPC_URL` |
| **Спека** | `spec/services/ethereum/state_anchor_service_spec.rb` |

**Формула `state_root` + флоу** — §4 нижче (3-польова версія [DOC-T.131]: `active_tree_count|chain_hash|anchored_at` — грошових сум у leaf0 немає); SSOT-дім формули — [`05_04`](05_04_Ethereum_L1_State_Anchor).

**Економіка:** 32 байти раз на тиждень. Мінімальний газ, але рівень безпеки мережі Ethereum вартістю в сотні мільярдів доларів.

---

## ⚙️ 2. Консенсус "Proof of Growth" — РОЛЬОВА карта мереж (кроки → [`05_02`](05_02_Proof_of_Growth_Pipeline))

> 🏠 **One-Home:** покроковий опис конвеєра (Фази 1–4, Кроки A–F) живе в [`05_02`](05_02_Proof_of_Growth_Pipeline) — це його оголошена Мета; гардів мінту немає з W1. Тут відповідь на інше питання, за яке цю сторінку й цитує [`00_00`](00_00_SSOT_Index): **яка з 10 мереж на якому кроці стоїть і в якій ролі.** Повні картки кожної — §1 вище.

| Крок конвеєра | Мережа / протокол | Роль тут | Дім кроку |
|---|---|---|---|
| Збір і обчислення на краю | — (LoRa · STM32 · mruby) | поза ланцюгами: сенсор, Lorenz, пакування | [`05_02`](05_02_Proof_of_Growth_Pipeline) Фази 1–3 |
| Аудит особи | — | ⚫ знято зрізом W1 — KYC-гейт і колонки `hadron_kyc_status` пішли міграцією W1 (писача `approved` не було з W5) | [`05_02 §Крок E`](05_02_Proof_of_Growth_Pipeline) |
| Емісія | — | ⚫ знято зрізом W1 — мінту SCC немає; бали кадру лишаються в телеметрії й у листі якоря (Б4) | [`05_02 §DOC.7`](05_02_Proof_of_Growth_Pipeline) |
| Паралельні рейки (post-mint) | — | ⚫ знято зрізом W5 (Solana-мікровинагороди й Celo cUSD); рядки цих мереж пішли з таблицею `blockchain_transactions` (W1) | [`05_02`](05_02_Proof_of_Growth_Pipeline) Крок F |
| Фіналізація | **Ethereum L1** | щотижневий state-root якір | [`05_04`](05_04_Ethereum_L1_State_Anchor) |

⛔ **Не відтворювати тут покрокову механіку — виміряно й відкинуто 2026-09-04 (DOC-T.98).** Копія мала НУЛЬ вхідних рефів і розійшлася з домом на чотирьох осях одразу, з них дві грошові: вигаданий поріг «`TreeFamily` (напр. 20.0)», якого немає ані в моделі, ані в каноні · до-[E.63] модель «гомеостаз → нараховуються `growth_points`» (магнітуда GP є метаболічною `m(delta_t)`, [`03_04 §4.3`](03_04_mruby_Lorenz_Attractor)) · названий не той воркер у KYC-кроці · і сам KYC-гейт поданий прохідним, тоді як картка №6 за 190 рядків вище вже казала протилежне. **Кроки конвеєра нарощують у [`05_02`](05_02_Proof_of_Growth_Pipeline); ця таблиця нарощується лише коли зʼявляється НОВА МЕРЕЖА.**
---

## 📜 3. Смарт-Контракти на Polygon — де вони живуть (поверхня → [`05_03`](05_03_Tokenomics_SCC_and_SFC)) — ⚫ знято зрізом W1

⚫ **Контрактів на Polygon немає:** SCC і `SilkenTimelock` знято зрізом W1 (⚖️ «П4 — W1», [`01_03 §4`](01_03_EBFC_Enzymatic_Bio_Fuel_Cell)), SFC-токен, `SilkenGovernor` і `ProtocolParameters` — зрізом W4 ([`05_06`](05_06_Governance_and_DAO) — сторінка-залишок); тіло — тег `pre-w1-cut-2026-12-04`. Єдиний контракт репо — `StateRootAnchor` на Ethereum L1 (дім — [`05_04`](05_04_Ethereum_L1_State_Anchor)).

> 🏠 **One-Home:** реєстр стоячих повноважень і дім версії solc — [`05_03`](05_03_Tokenomics_SCC_and_SFC); ABI якоря — [`05_04 §4`](05_04_Ethereum_L1_State_Anchor). Перекази сигнатур будь-де в `docs/` судить arity-гейт (`scripts/solidity_signature_arity_check.rb`, HARD у `docs.yml`) проти `contracts/*.sol`.
>
> ⛔ **Не відтворювати тут перелік функцій — виміряно й відкинуто 2026-09-04 (DOC-T.98).** Копія мала НУЛЬ вхідних рефів і розійшлася на грошовій осі: вона подавала `slash(address, uint256)` **єдиним живим трактом спалення**, тоді як бекенд його не кличе взагалі — живий шлях є `slashUpTo(address, uint256 maxAmount, bytes32 contextHash)` (атомарний кламп до `balanceOf` замість приреченого реверту), а `slash()` лишається **виключно ручним DAO/Timelock-шляхом** ([`05_03`](05_03_Tokenomics_SCC_and_SFC) · [`05_05`](05_05_Slashing_and_Risk_Policy) SLASH.2) [⊕ 2026-12-03: з W2 бекенд не кличе й `slashUpTo` — виконавця спалення знято (⚖️ «П4 — W2», [`01_03 §4`](01_03_EBFC_Enzymatic_Bio_Fuel_Cell))]. Заразом вона тримала `string memory` там, де контракт має `calldata`. ⊕ 2026-12-04: SCC знято зрізом W1 — заборону не переписано.

## ⚓ 4. Абсолютна Фіналізація (Ethereum State Root Anchoring)

| Параметр | Значення |
|----------|----------|
| **Воркер** | `EthereumAnchorWorker` (Sidekiq щопонеділка о 03:00 UTC) |
| **Сервіс** | `Ethereum::StateAnchorService` |
| **RPC** | `ALCHEMY_ETHEREUM_RPC_URL` |

```ruby
# Формула — дзеркало SSOT (owner [`05_04`](05_04_Ethereum_L1_State_Anchor)), правити ТАМ.
# Роздільник `|` (pipe), не `:`. Три поля, грошових сум немає [DOC-T.131] (дім і гейт — [`05_04 §3`](05_04_Ethereum_L1_State_Anchor)); це leaf0, корінь — Merkle над [leaf0] + субкорені кластерів.
leaf0 = Digest::SHA256.hexdigest("#{active_tree_count}|#{chain_hash}|#{timestamp.iso8601}")
```

Записується не leaf0, а Merkle-корінь (`bytes32`) — у контракт `StateRootAnchor` на Ethereum L1 раз на тиждень (на mainnet контракту ще немає — [`05_04`](05_04_Ethereum_L1_State_Anchor)). Рівень безпеки Ethereum (сотні мільярдів $) за мінімальну плату за газ.

---

## 🔌 5. Конфігурація Credentials та ENV

### Секрети сервісів — живий дім ENV, vault лише запасний

🔴 **Заголовок цієї таблиці казав «Rails Encrypted Credentials», і це СПРОСТОВАНО виміром** ([`06_04 §5`](06_04_Secrets_Checklist), SEC.22 Phase-2 ✅ 2026-09-02): образ не несе `credentials.yml.enc` (`.dockerignore`, інваріант C `deploy_secret_scan`), тож credentials-половина в контейнері була `nil` **із першого буту**, а `RAILS_MASTER_KEY` знято з усіх пʼяти deploy-поверхонь. Живий шлях КОЖНОГО рядка нижче — `ENV["X"].presence || credentials.x`; імена ENV — `.env.example` + [`06_04 §2.1`](06_04_Secrets_Checklist), гейт парності — `spec/deploy/credentials_env_fallback_spec.rb`. **Читати колонку як «де лежить секрет» означає шукати його там, де його не буває.** ⚠️ Одиниця тут не «сервіс»: `iotex` і `peaq` несуть по дві змінні, тож інжект іде за ПЕРЕЛІКОМ, не за числом ([`S1.1`](00_07_Action_Plan_Tracker)).

⊕ [DOC-T.131 · W5] Останній рядок таблиці (`filecoin_api_key`, Filecoin/Pinata) знято зрізом W5 — таблиця порожня.

### Environment Variables

| Variable | Сервіс |
|----------|--------|
| `ALCHEMY_ETHEREUM_RPC_URL` | Ethereum L1 |
| `ETHEREUM_ANCHOR_PRIVATE_KEY` | L1 anchoring wallet |
| `ETHEREUM_ANCHOR_CONTRACT` | адреса `StateRootAnchor` |

⚫ Рядки Polygon (`ALCHEMY_POLYGON_RPC_URL`), ключа мінтера (`ORACLE_MINTER_PRIVATE_KEY`) і адреси SCC (`CARBON_COIN_CONTRACT_ADDRESS`) знято зрізом W1 (⚖️ «П4 — W1», [`01_03 §4`](01_03_EBFC_Enzymatic_Bio_Fuel_Cell)).

> **Boot guard:** `Security::Web3NetworkGuard` ([`04_02 §8`](04_02_Business_Logic_and_Services)) fail-closes at boot у production / `WEB3_STRICT_MODE`, якщо `ALCHEMY_ETHEREUM_RPC_URL` **суперечить ОГОЛОШЕНІЙ чейн-родині слоту** (`WEB3_CHAIN_ENV` ∈ `mainnet`/`testnet`, відсутнє → `mainnet`; на `mainnet` падає testnet-маркер Sepolia…, на `testnet` — навпаки mainnet-ендпоінт: обидва значення є твердженнями, жодне не є послабленням — [OPS.37]) або адреса контракту якоря відсутня чи malformed; ключ якоря — `RUNTIME`, не boot-critical. Мінт-половину гарду — ключ мінтера, адреси SCC і скарбниці (use-сайти маскували config-баг під RPC-збій) — знято зрізом W1 (⚖️ «П4 — W1», [`01_03 §4`](01_03_EBFC_Enzymatic_Bio_Fuel_Cell)); правило Celo E.49 і Solana-четвірку — зрізом W5. Live `eth_chainId`-probe свідомо не робиться (нуль RPC-залежності на boot).

---

## 🏗️ 6. Shared Infrastructure Layer

> 🏠 **One-Home — [`04_02 §1`](04_02_Business_Logic_and_Services) «Web3 Utility Layer»; поіменного переліку тут НЕ вести.** ⛔ Виміряно й відкинуто 2026-09-04 (DOC-T.98): копія несла чотири утиліти, тоді як шар мав більше, і бракувало саме **щойно відвантаженої родини підписантів [SEC.17]** (`OracleSigner` · `KeySigner` · `KmsKey` · `LocalEnvSigner`) — тобто перелік старів **лише в бік неповноти** й мовчав саме про money-path-ланку. Перелік росте комітами, а копію пишуть один раз.
>
> Мультичейн-специфіки в цьому шарі після W1 немає: fallback-каскад RPC через `fallback_env_keys` і circuit breaker `Web3::ResilientClient` несли Polygon-шлях (знято зрізом W1 (⚖️ «П4 — W1», [`01_03 §4`](01_03_EBFC_Enzymatic_Bio_Fuel_Cell))), а Ethereum L1 якоря другого RPC-ендпоінта свідомо не має ([`06_01`](06_01_Deployment_Kamal_Terraform), рядок Alchemy). Що якір тримає з цього шару поіменно — [`05_04 §5.1`](05_04_Ethereum_L1_State_Anchor); стійкість RPC — [`06_08 §2.1`](06_08_Resilience_and_Failover_Policy).

---

## 📊 7. Повна Матриця Сервісів та Черг

> 🏠 **One-Home:** `Черга` · `Retry` · `Cron` · `Активація` кожної ланки живуть у **її картці §1** (реєстр [`00_06 §2`](00_06_SSOT_Documentation_Standard)), а пріоритетна топологія черг — у [`04_02 §11`](04_02_Business_Logic_and_Services). Нижче — лише **індекс «мережа → воркери»**.
>
> ⛔ **Колонки `Черга`/`Retry`/`Cron` тут НЕ відновлювати — виміряно й відкинуто 2026-09-04 (DOC-T.98).** Саме вони й протухли: `EthereumAnchorWorker` стояв із `Retry 3` при `retry: 5` у коді, а колонка `Cron` показувала «—» для **всіх** reconcile/backfill-воркерів, чиї крони живі в `config/sidekiq.yml` — тобто таблиця систематично не бачила цілого КЛАСУ ланок, а не помилялась у рядку.

| # | Мережа | Воркер(и) | Картка |
|---|--------|-----------|--------|
| 5 | Polygon | ⚫ знято зрізом W1 | §1 Рівень 3 |
| 10 | Ethereum L1 | `EthereumAnchorWorker` + `EthereumAnchorConfirmationWorker` + `StuckSentAnchorSweeperWorker` + `EthereumAnchorSamplerWorker` | §1 Рівень 4 |

> **Тести.** Spec-шлях кожного сервісу — у його картці §1 (One-Home: інвентар біля підсистеми). Конвенції написання / coverage-гейт / тріаж прогалин — [`04_06`](04_06_Testing_Guide_and_Coverage).
