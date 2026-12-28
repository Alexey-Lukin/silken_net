# 🌍 SilkenNet — Single Source of Truth (SSOT)

[![OpenSSF Best Practices](https://www.bestpractices.dev/projects/13358/badge)](https://www.bestpractices.dev/projects/13358)
[![OpenSSF Scorecard](https://api.securityscorecards.dev/projects/github.com/Alexey-Lukin/silken_net/badge)](https://securityscorecards.dev/viewer/?uri=github.com/Alexey-Lukin/silken_net)

> **In English:** this is the index of the project's documents, and they are in Ukrainian. Start with the [README](https://github.com/Alexey-Lukin/silken_net#readme); the comparison planned for 2027 is described in English [on one page](protocols/hardware/pilot_comparison_en.md).

> _"Ми не просто спостерігаємо за лісом. Ми даємо йому цифрову волю."_
>
> Та сама думка мовою, якою судиться кожне рішення на цих сторінках, — **критерій місії: дати живому свідчити про себе — правдиво, невідбирано, відтворювано** ([`00_01 §1.1`](00_01_Vision_Mission_and_Roadmap)).

**Що це.** Єдине Джерело Істини (SSOT) **SilkenNet** — канон відкритого довгоживучого радіо-вузла для дерев-свідків, у якому свідком свого стану має бути саме дерево: головка точкового дендрометра на тонкому Ti-стрижні, вузол, що шифрує свій сигнал ключем, який має лише він, і запис, якого ніхто не може тихо переписати ([`00_01 §1`](00_01_Vision_Mission_and_Roadmap)). Кожен факт про систему має тут один дім; код, прошивка й прототипи підрядників будуються за цими сторінками, а не навпаки, — у конфлікті виграє канон ([`00_06`](00_06_SSOT_Documentation_Standard)); виняток — реєстри [`04_01`](04_01_Data_Models_and_Entities) і [`04_02`](04_02_Business_Logic_and_Services): вони описують код, і там реальність — код ([`00_06 §3`](00_06_SSOT_Documentation_Standard)).

**Де ми насправді.** System TRL = 3: продукту ще не існує — жодна функція прошивки вузла не працювала на кремнії, у лісі нуль вузлів ([`00_03`](00_03_TRL_Matrix_HIL_and_Beyond) · [`00_01 §1`](00_01_Vision_Mission_and_Roadmap)). Найближча віха — перший польовий свідок: логер без радіо з покупним дендрометром поруч із референсним приладом на живій сосні ([`00_01 §4`](00_01_Vision_Mission_and_Roadmap)); нову подію TRL 3 → 4 модуля 01 подасть founder-у крок 3 ([`00_03 §4.1`](00_03_TRL_Matrix_HIL_and_Beyond)), бо попередню, лаб-звіт на Ti-купоні, зрізав П1. Масштаб у трильйон дерев — знаменник для коду, а не заява про спроможність ([`00_01 §1.1`](00_01_Vision_Mission_and_Roadmap)).

**На чому стоїть конструкція** — по рядку на принцип, глибина в його домі:
- **Свідчення, а не заява.** Тиша вузла читається як відсутність, ніколи як здоровʼя; кожен напис, що щось стверджує, мусить відповісти на питання «а звідки ти це знаєш?» ([`00_01 §1.1`](00_01_Vision_Mission_and_Roadmap)).
- **Zero-Trust.** Ключ на кожен вузол, шифрування на радіо й на шляху до хмари; незворотного вироку за немірною категорією немає — слешинг знято зрізом W2, а тиша дає повістку польового аудиту, не вирок ([`03_05`](03_05_Hardware_Symmetric_Crypto_and_Security) · [`05_05 §5`](05_05_Slashing_and_Risk_Policy)).
- **Асинхронна за задумом.** Вузол спить і прокидається за розкладом RTC ([`03_01 §1.10`](03_01_Firmware_Lifecycle_and_DMA)), Королева збирає пакети в батчі.
- **Потрібне — неважким, важке — непотрібним** (Сковорода). Коли лік дорожчає, спершу питаємо, чи він потрібен узагалі, а відмову будувати називаємо разом із її ціною ([`00_05 §7`](00_05_AI_Native_Operating_Model)).

> **Як читати.** Дві частини: **Модуль 00 — Фундамент** (одразу нижче: навіщо і як ми будуємо) і **Tier I (01–06)** — сама система знизу вгору, від опори в дереві до інфраструктури. Відкрита робота й блокери — лише [`00_07`](00_07_Action_Plan_Tracker). Wiki — генерована копія `docs/`: правка у web-інтерфейсі буде затерта наступним sync, тож правлять тут.

---

# 🧭 Модуль 00 — Фундамент (Foundation: Візія + Метод)

_Read-first мета-лінза проєкту: **НАВІЩО** (візія, місія, дорожня карта, академічна валідація та IP-постава; договірний шар — лише чинні правила, NaaS-модель знято) і **ЯК** (методологія AI-Native, NASA TRL, governance процесу, стандарт SSOT-доків) ми будуємо — плюс **конституція всієї системи** (карта 8 рівнів нижче). Деталі кожного рівня розкриваються у профільних модулях Tier I (01–06), і партнерська R&D-субстанція їх реферить, а не дублює._

## 🗺️ Системна Карта: 8 Рівнів Кіберфізики (The Constitution)

_Top-down конституція системи: дані течуть знизу вгору — від ходу стовбура до фіналізації в Ethereum L1. Кожен рівень розгортається у профільному модулі Tier I (01–06). **Proof-of-Growth конвеєр** — канонічно [`05_02`](05_02_Proof_of_Growth_Pipeline) (операційний потік; мінт — крок E — знято зрізом W1, кроки A–D/F — W5) + [`05_04`](05_04_Ethereum_L1_State_Anchor) (після зрізів W5 і W1 — лише тижневий якір L1; ролі мереж — тег `pre-web3-cut-2026-11-30`); політика resilience/failover — [`06_08`](06_08_Resilience_and_Failover_Policy). Методологія/процес, а віднедавна й економіка з партнерствами — цей Модуль 00 (Фундамент, сторінки нижче); вартість заліза — при залізі, [`02_06`](02_06_Unit_Economics_and_BOM)._

| Рівень | Сутність | Канон |
|--------|----------|-------|
| **1. Біофізика (The Root)** | Опора дендрометра — тонкий монолітний Ti-стрижень у стовбурі; свідок росту — точковий дендрометр. Сплав, розміри й датчик не обрано; чинне одним екраном — [`00_01 §3`](00_01_Vision_Mission_and_Roadmap). Тризонний анкер і EBFC знято (П1 · Б2) | [`01_03`](01_03_Node_Rulings) · [`01_04`](01_04_CODIT_and_Xylemointegration) |
| **2. Апаратура (The Capsule)** | Капсула на окремому від стрижня кріпленні, первинний елемент без харвестера й накопичувача (хімія понад 3.6 В → LDO 3.3 В, у 1.8–3.6 В → пряма шина), плата на STM32WLE5CC; форму капсули, елемент і буфер імпульсу TX не обрано, схеми вузла ще немає. Pogo-контакт, BQ25570 і пʼєзо знято (Б2 · Б3 · ⚖️ 2026-09-29) | [`02_01`](02_01_Hardware_Architecture_and_BOM) · [`02_02`](02_02_Blind_Mate_Pogo_Pin_Interface) · [`01_03 §4`](01_03_Node_Rulings) |
| **3. Прошивка / Edge AI (The Brain)** | STM32WLE5 (вузол — CC на платі, Королева й стенд — JC у модулі), сон (🟡 **300 nA — таргет класу Standby, не вимір; відвантажений STOP2 за паспортом — 1.07 µA**; ціль ⚖️ 2026-10-05 — [`02_03 §9.8`](02_03_BQ25570_MPPT_Nano_Power), фліп прошивки — [`00_07`](00_07_Action_Plan_Tracker) FW.54), mruby Lorenz-атрактор, апаратний AES-128 (LoRa-payload), factory provisioning ключів; TinyML (тиша/вітер/пилка) — актив без носія на вузлі, паркований з HW.30 | [`03_01`](03_01_Firmware_Lifecycle_and_DMA) · [`03_03`](03_03_TinyML_Acoustic_Inference) · [`03_04`](03_04_mruby_Lorenz_Attractor) · [`03_05`](03_05_Hardware_Symmetric_Crypto_and_Security) · [`03_06`](03_06_Factory_Flashing_and_Key_Provisioning) |
| **4. Мережа (The Veins)** | LoRa 868 МГц, після фліпу FW.2 — **star-only** (ухвала FW.2 (а) — TTL-flood mesh гейтовано в CCM-ері, а в нинішній ECB-збірці він є; повернення = wire-rev3, [`00_07`](00_07_Action_Plan_Tracker) ARCH.43); Queen-шлюз агрегує пакети → CoAP-батч (**AES-256-CBC**) у хмару (опц. Starlink D2C); 🟡 Helium-fallback + Q2Q backhaul — **target, не в польоті** (ARCH.34 / ARCH.10) | [`02_05`](02_05_Queen_Hardware_and_Starlink) · [`03_02`](03_02_Queen_Gateway_Firmware) · failover [`06_08`](06_08_Resilience_and_Failover_Policy) |
| **5. Серверне ядро (The Engine)** | Rails 8.1 Omakase + PostgreSQL + Sidekiq: декодування L3, REST API | Модуль 04 ([`04_01`](04_01_Data_Models_and_Entities) · [`04_02`](04_02_Business_Logic_and_Services)) |
| **6. Верифікація (The Truth)** | Драбина довіри [`05_02`](05_02_Proof_of_Growth_Pipeline): сьогодні L0 (custodial, приймається беззастережно); рунг L1 — атестація Королеви (QATT-v2) — soft-marker, не гейт, і живих Королев із ключами немає; Merkle-lineage тижневого якоря несе родовід даних, а hardware-origin — North-Star, не доведено; DCI Лоренца в ECB-ері — anti-fraud, не свідчення здоровʼя. peaq DID, IoTeX W3bstream і Filecoin — знято зрізом W5 ([`00_07`](00_07_Action_Plan_Tracker) DOC-T.131) | [`05_02`](05_02_Proof_of_Growth_Pipeline) |
| **7. Фінанси (The Ledger)** — ⚫ знято W1 | Polygon-мінт SCC — останній блок грошового шляху — знято зрізом W1 (⚖️ «П4 — W1», [`01_03 §4`](01_03_Node_Rulings)), тестнетні SCC — датований запис; Chainlink DON oracle, Solana/Celo мікро-рейки й Polygon Hadron KYC — знято зрізом W5 | [`05_04`](05_04_Ethereum_L1_State_Anchor) §11 — реєстр стоячих повноважень (`05_03` розчинено) |
| **7.5 Governance (The Parliament)** — ⚫ знято W4 | On-chain DAO (`SilkenGovernor`, `ProtocolParameters`, токен голосу SFC) знято зрізом W4 (⚖️ «П4 — W4», [`01_03 §4`](01_03_Node_Rulings)); контракт `SilkenTimelock` знято з репо зрізом W1; ролі на тестнетному SCC стоять, їх відкликання не планується (⚖️ «П4 — договір NaaS» Р3, там само) | сторінку `05_06` розчинено (⚖️ «П4 — крок 3» Р3, [`01_03 §4`](01_03_Node_Rulings)); тіло DAO — тег `pre-w4-cut-2026-12-03` |
| **8. Фіналізація (The Anchor)** | Ethereum L1 — щотижневий Merkle state root (leaf0-агрегат без грошових сум + телеметрія-субкорені) | [`05_04`](05_04_Ethereum_L1_State_Anchor) |

### 🌐 Топологія Мережі (High-Level)

```
Soldier (Tree)         Soldier (Tree)         Soldier (Tree)
      │ LoRa                │ LoRa                 │ LoRa      ← star-only після фліпу FW.2
      ▼                     ▼                      ▼
   Queen (Gateway)   ◄╌╌ Q2Q backhaul ╌╌►   Queen (Gateway)    ← 🟡 ARCH.10, не в польоті
      │ LTE/Starlink                          │ LTE/Starlink
      ▼                                       ▼
   ┌──────────────────────────────────────────────┐
   │  Rails Backend (GCP, Kamal)                   │
   │  CoAP Listener + Sidekiq                       │
   │                                                │
   │  ┌── Verification ─────────────────────────┐  │
   │  │ QATT-v2 (рунг L1) → Merkle lineage      │  │
   │  └─────────────────────────────────────────┘  │
   └──────────────────┬───────────────────────────┘
                      │ Multi-RPC
                      ▼
          ┌──────────────────────────┐
          │ Ethereum L1              │
          │ weekly state root        │
          └──────────────────────────┘
```

### 📚 Сторінки Фундаменту (Read-First)

> **Порядок тут — не абетковий і не за важливістю, це ДУГА ЧИТАННЯ, і номери її кодують** (founder-формулювання, ратифіковано 2026-08-22): навіщо → з ким → де ми → за що → як працюємо → як пишемо → що лишилось. `00_01` візія · `00_02` академ-партнери та IP · `00_03` TRL-чесність · `00_04` договірний шар (NaaS-модель знято 2026-12-01) · `00_05` як ми працюємо · `00_06` як пишемо доки · `00_07` що відкрито. `06_07` слота в дузі не має — це модуль 06, який читається як фундамент, і стоїть він при «як пишемо»; так само `00_08` — друга половина «як працюємо», відколота від `00_05` 2026-12-02 (DOC-T.132), — стоїть при `00_05`. ⚠️ Призначення слотів **виміряне, а не вибране**, тож переставляння рядка тут мовчки ламає дугу — саме так і сталось при заселенні `00_05` 2026-08-22.

- [`00_01` — Vision Mission and Roadmap](00_01_Vision_Mission_and_Roadmap) (Місія й присуд фасаду, проблема дослідницької дендрометрії, вузол і свідок, дорожня карта, як проєкт живе; Proof-of-Growth — свідчення без емісії (емісію знято зрізом W1); філософію Slashing знято зрізом W2 — вказівник на 05_05 §1; IP-постава)
- [`00_02` — Academic Integration and IP](00_02_Academic_Integration_and_IP) (Реєстр ВНЗ + спільні публікації + IP-постава + бренд-архітектура)
- [`00_03` — TRL Matrix HIL and Beyond](00_03_TRL_Matrix_HIL_and_Beyond) (Шкала NASA TRL + канон per-module матриці · per-domain TRL · HIL-симулятори · критерій закриття задачі та TRL Gate Events; шкали SRL/MRL за межами TRL 9)
- [`00_04` — Nature as a Service Contracts](00_04_Nature_as_a_Service_Contracts) (договірний шар: межі, що пережили NaaS-модель, кластер одного дерева, що система фіксує сама, яких юр-документів бракує; NaaS-модель знято 2026-12-01)
- [`00_05` — AI-Native Operating Model](00_05_AI_Native_Operating_Model) (Як ми працюємо: свідки · яруси інструкцій · хребет задачі · провенанс норм)
- [`00_08` — Execution Discipline](00_08_Execution_Discipline) (Як ми працюємо, друга половина: закриваючий свіп · дисципліна перевірки · агенти; нумерація спільна з `00_05`)
- [`06_07` — CICD and Runbook Index](06_07_CICD_and_Runbook_Index) (CI/IaC-політика: SSOT-Guard · Solidity audit · Labels-as-Code · supply-chain hardening)
- [`00_06` — SSOT Documentation Standard](00_06_SSOT_Documentation_Standard) (Стандарт канон-доків: skeleton + home-registry + drift-tooling + restructure-метод; 🚦 Validation Gate — §0)
- [`00_07` — Action Plan Tracker](00_07_Action_Plan_Tracker) (🔴 Живий документ — аудит блокерів, план дій, Sprint tracking)

---

# 🏛️ Tier I — Система (The Blueprint)

_Інженерний канон того, **ЩО** ми будуємо — вертикальний стек шарів від опори в живому дереві (01) до інфраструктури (06). Кожен модуль розкриває свій рівень системної карти (вище)._

## 🌱 Модуль 01: Біомеханіка та Хімія (The Anchor)

_Опора дендрометра — тонкий Ti-стрижень у стовбурі — і свідок росту; тризонний анкер і EBFC знято ([`01_03 §4`](01_03_Node_Rulings))._

- [`01_01` — Coaxial Gyroid Topology and PEEK](01_01_Coaxial_Gyroid_Topology_and_PEEK) (сторінка адрес: тризонний анкер знято Б2, під заголовками — куди перейшло живе)
- [`01_02` — Ti 6Al 4V Metallurgy and DMLS](01_02_Ti_6Al_4V_Metallurgy_and_DMLS) (титан стрижня й купонів — тест корозії в соку, Ti поза соком, сплави; метод FMEA; метод Code-as-CAD і креслень; друк анкера знято Б2)
- [`01_03` — Node Rulings](01_03_Node_Rulings) (присуди перекорінення (П1–П4 — 2026-11-22, Б1–Б4 — 11-23…11-27), дендрометр, живлення, пілот, радіо; що чинне сьогодні — таблиця [`00_01 §3`](00_01_Vision_Mission_and_Roadmap); хімію EBFC знято)
- [`01_04` — CODIT and Xylemointegration](01_04_CODIT_and_Xylemointegration) (дім дерева: отвір стрижня й реакція на рану, кора на капсулі, мороз і перегрів камбію, тінь стовбура на 868 МГц, сезон монтажу, деревина сосни; вростання в анкер, катод і ферменти знято)

## ⚡ Модуль 02: Апаратне Забезпечення (The Capsule)

_Електроніка Солдата й Королеви, живлення від первинного елемента, ущільнення капсули та опціональний Starlink-uplink; pogo-стик і харвестер знято (Б2 · Б3, [`01_03 §4`](01_03_Node_Rulings))._

- [`02_01` — Hardware Architecture and BOM](02_01_Hardware_Architecture_and_BOM) (чип, BOM, антена на платі й бюджет звʼязку вузла, схема кодом; дві деки, площа плати й радом сплять до подання кріплення капсули)
- [`02_02` — Blind Mate Pogo Pin Interface](02_02_Blind_Mate_Pogo_Pin_Interface) (герметичність капсули: O-ring EPDM і стенд, IP68, покриття плати, огинаюча −40…+85 °C, вимоги до фіксації; pogo-стик знято Б2)
- [`02_03` — BQ25570 MPPT Nano Power](02_03_BQ25570_MPPT_Nano_Power) (сон, ціна кадру й каденс вузла на первинному елементі; ⛔ на ризосферний PMFC; температура капсули — тракт BQ25570 зрізано на місці, назва файлу лишилась)
- [`02_04` — Bench Build & Test Guide](02_04_Bench_Build_Guide) (🔧 живий посібник стенда — Солдат і Королева поблоково на макетці, LoRa-E5 mini; харвестерний фронт Блоків 1–2 з вузла вийшов, заміну не вирішено)
- [`02_05` — Queen Hardware and Starlink](02_05_Queen_Hardware_and_Starlink) (шлюз Королева — архітектура на папері: SIM7070G, Starlink Direct-to-Cell; до першого радіо-кадру не будуємо)
- [`02_06` — Unit Economics and BOM](02_06_Unit_Economics_and_BOM) (вартість заліза: частини вузла, шлюз «Королева», звʼязок і хмара, місцева збірка; арифметика балів кадру; собівартості вузла ще немає)

## 🧠 Модуль 03: Прошивка та Edge AI (The Brain)

_Логіка STM32WLE5 (Солдат — CC, Королева — JC): STOP2 / DMA / mruby Lorenz / апаратний AES — Soldier і Queen firmware; TinyML — паркований актив._

- [`03_01` — Firmware Lifecycle and DMA](03_01_Firmware_Lifecycle_and_DMA) (Soldier цикл Phase 0-5, Watchdog, STOP2, RX-вікно, RTC reg-map)
- [`03_02` — Queen Gateway Firmware](03_02_Queen_Gateway_Firmware) (Queen LoRa RX → CIFO → CoAP flush)
- [`03_03` — TinyML Acoustic Inference](03_03_TinyML_Acoustic_Inference) (паркований з 2026-09-29 — пʼєзо з Солдата зрізано, [`02_01 §6`](02_01_Hardware_Architecture_and_BOM): INT8 pure-C forward-pass + CMSIS-DSP log-mel — актив без носія на вузлі; класи пилки · тиші · low-freq water-stress proxy — ⛔ НЕ самої кавітації: її AE = ультразвук 25–150 кГц, поза Nyquist-8 цього тракту)
- [`03_04` — mruby Lorenz Attractor](03_04_mruby_Lorenz_Attractor) (контракт mruby на вузлі: ECB-ера — атрактор Лоренца як печатка обчислень, не міра здоровʼя дерева; CCM-ера — без нього; канон Lorenz-констант)
- [`03_05` — Hardware Symmetric Crypto and Security](03_05_Hardware_Symmetric_Crypto_and_Security) (LoRa AES-128: ECB сьогодні, CCM за фліпом FW.2 + CoAP AES-256-CBC + Secure Element + Flash Key + RDP + PQC roadmap)
- [`03_06` — Factory Flashing and Key Provisioning](03_06_Factory_Flashing_and_Key_Provisioning) (фабричний флешинг Гілки A/B + HKDF per-device ключі + per-cluster KPUB/KEYB + Lorenz K_seed SEC.11 + OTA-печатка Ed25519 FW.23 + factory-ops SEC.3)

## 🗄️ Модуль 04: Серверне Ядро (Web2 Backend)

_Rails 8.1 Omakase: моделі даних, бізнес-логіка, REST API, Phlex UI та тестова матриця._

- [`04_01` — Data Models and Entities](04_01_Data_Models_and_Entities) (ActiveRecord моделі, PostgreSQL-схема, RANGE-partitioning)
- [`04_02` — Business Logic and Services](04_02_Business_Logic_and_Services) (Service Objects + Sidekiq воркери, doc↔code sync)
- [`04_03` — REST API v1 Reference](04_03_REST_API_v1_Reference) (REST API v1, Pagy, Idempotency-Key, RBAC)
- [`04_04` — Phlex UI and Tailwind](04_04_Phlex_UI_and_Tailwind) (Phlex компоненти + Tailwind 4 + gaia design tokens + i18n)
- [`04_06` — Testing Guide and Coverage](04_06_Testing_Guide_and_Coverage) — ⚠️ **крос-доменний, попри номер модуля**: методологія й карта покриття ВСІХ шарів (RSpec · firmware C · Foundry Solidity), на нього реферять `03_02`/`05_04`/`CLAUDE.md §8`. Частина A — RSpec/Phlex-конвенції; Частина B — gap-аналіз ризиків покриття. Дім і присуд про номер — [`00_06 §2`](00_06_SSOT_Documentation_Standard)

## ⛓️ Модуль 05: Web3 та Економіка (The Ledger)

_Грошовий шлях знято блоками до W1 включно (токеноміка SCC — ⚫ W1, SFC і governance — ⚫ W4, slashing — ⚫ W2; [`00_07`](00_07_Action_Plan_Tracker) DOC-T.131): живі тижневий якір L1 і lineage, `05_02` і `05_05` — живі, `05_01` і `05_06` розчинено (⚖️ 2026-12-16), `05_03` — теж (⚖️ 2026-12-21; реєстр стоячих повноважень, аудит і solc — `05_04 §11`)._

- [`05_02` — Proof of Growth Pipeline](05_02_Proof_of_Growth_Pipeline) (жива сторінка, ⚖️ 2026-12-16; мінт — крок E — і Dynamic Tax знято W1, кроки A–D/F — W5; живі формула листа якоря `§E.60`, драбина L0/L1/L2, SEC.11, реєстр «хто контролює вибірку»)
- [`05_04` — Ethereum L1 State Anchor](05_04_Ethereum_L1_State_Anchor) (Щотижневий Merkle state root — leaf0-агрегат + телеметрія-субкорені — в Ethereum L1; контракт якоря на mainnet ще не розгорнуто)
- [`05_05` — Доказова чесність і польова валідація](05_05_Slashing_and_Risk_Policy) (жива сторінка, ⚖️ 2026-12-16; ім'я файлу — до таксономії кроку 3; живі «не карати жертву», таксономія `СЛОВО` ⊥ `КОЛОНКА` ⊥ `ФОЛБЕК`, Field Audit, роль Лоренца, спростування алгоритмічної ціни (ARCH.17), ground-truth; slashing — ⚫ знято W2, insurance — W3)

## 🚀 Модуль 06: DevOps та Інфраструктура (The Matrix)

_Деплой, моніторинг, секрети та інфраструктура (GCP + Kamal)._

- [`06_01` — Deployment Kamal Terraform](06_01_Deployment_Kamal_Terraform) (Kamal + Terraform GCP, Canopy vs Production)
- [`06_03` — Prometheus Observability](06_03_Prometheus_Observability) (Grafana Alloy → Grafana Cloud + Alerting)
- [`06_04` — Secrets Checklist](06_04_Secrets_Checklist) (Інвентаризація секретів: GitHub Secrets, Kamal, Terraform)
- [`06_05` — Puma Configuration](06_05_Puma_Configuration) (Puma 8 IO-bound pool + кластерні хуки + runbook'и)
- [`06_06` — Disaster Recovery and Backup](06_06_Disaster_Recovery_and_Backup) (Cloud SQL PITR/HA + restore-runbook'и + RTO/RPO + master-key backup)
- [`06_07` — CICD and Runbook Index](06_07_CICD_and_Runbook_Index) (CI/CD workflows + єдиний operations runbook-індекс)
- [`06_08` — Resilience and Failover Policy](06_08_Resilience_and_Failover_Policy) (Queen failover — 3 виконувані рівні, L4 без носія + Per-Chain Fallback Matrix для Web3-ланок — runtime resilience)
