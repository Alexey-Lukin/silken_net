# 05_03: Токеноміка — SCC & SFC (Смарт-контракти на Polygon)

## 🎯 Мета

**Сторінка-залишок.** Токеноміку SilkenNet — контракти `SilkenCarbonCoin` (SCC) і `SilkenTimelock`, Polygon-мінт за бали з бекенду, Dynamic Tax, відро ліміту зарахування телеметрії (E.64) і гаманець дерева — знято зрізом W1 (⚖️ founder «П4 — W1», [`01_03 §4`](01_03_EBFC_Enzymatic_Bio_Fuel_Cell); [`00_07`](00_07_Action_Plan_Tracker) DOC-T.131); SFC — раніше, зрізом W4. Сторінка зветься за знятим предметом, а несе залишок; перейменування й доля — крок 3 DOC-T.131. Заголовки секцій лишаються адресами для вхідних рефів; тіло — тег `pre-w1-cut-2026-12-04`. Живе тут до кроку 3: реєстр стоячих повноважень on-chain системи — рядки `ANCHOR_ROLE` і адміна `StateRootAnchor`, а ролі тестнетних SCC і Timelock — датованим записом до відкликання (§Стоячі повноваження; носій — `scripts/onchain_role_registry_sync.rb`); дім версії компілятора solc (§Dual Token System, Pragma); статичний аналіз і ⚖️ `@custom:security-contact` єдиного контракту, що лишився, — `StateRootAnchor` (§Smart Contract Audit Roadmap). Сам якір — [`05_04`](05_04_Ethereum_L1_State_Anchor).

---

## ✅ Статус

- **Поточний TRL:** TRL 4 — ⚠️ це TRL модуля 05 ([`00_03 §1`](00_03_TRL_Matrix_HIL_and_Beyond)), не цієї сторінки: її предмет знято зрізом W1, тож власної зрілості в сторінки-залишку немає. ⛔ Не повертай сюди редакцію «TRL 9 → mainnet»: вона цитувала формулу, яку той самий канон називає спростованою ([`00_03 §4`](00_03_TRL_Matrix_HIL_and_Beyond), узгоджено 2026-08-22).
- **Контрактів токена в репо немає:** `SilkenCarbonCoin.sol`, `SilkenTimelock.sol` і `script/Deploy.s.sol` з тестами, символьними доказами (Halmos, hevm) і фаззом Medusa знято зрізом W1; у `contracts/` лишився тижневий якір `StateRootAnchor.sol` із власним скриптом деплою ([`05_04`](05_04_Ethereum_L1_State_Anchor)). На mainnet SCC не деплоївся ніколи.
- **Тестнетні SCC і Timelock** (Amoy 2026-09-01, Sepolia 2026-09-02) — датований запис: контракти на ланцюгу лишаються, бекенд-тримача `MINTER_ROLE` і `SLASHER_ROLE` немає; ролі складає оператор через Timelock наприкінці кампанії разом із секретами (реєстр нижче).
- **Бали лишаються, мінту немає:** формула `m(delta_t)` і `growth_points` кадру живуть в інтейку й у листі якоря v2 (Б4; [`03_04 §4.3`](03_04_mruby_Lorenz_Attractor), [`05_02 §E.60`](05_02_Proof_of_Growth_Pipeline)); гаманця, курсу балів у SCC і рядків грошових транзакцій немає. Мінт до свідка росту — лише окремим рішенням founder-а, що називає, що міряють бали (рядок 🚦, [`00_07`](00_07_Action_Plan_Tracker)).
- **Відкрите:** застосування W1 і долю сторінки (крок 3) веде [`00_07`](00_07_Action_Plan_Tracker) DOC-T.131.

---

## 🔗 Cross-references

| Ресурс | Опис |
|--------|------|
| [`01_03` — EBFC Enzymatic Bio Fuel Cell](01_03_EBFC_Enzymatic_Bio_Fuel_Cell) | Дім присуду «П4 — W1» (§4), що зняв мінт, контракти SCC і Timelock, гаманець і відро E.64; присуди попередніх блоків — там само |
| [`05_04` — Ethereum L1 State Anchor](05_04_Ethereum_L1_State_Anchor) | Тижневий якір — єдиний контракт, що лишився (`StateRootAnchor`); ротація адміна й ключа — §10 |
| [`05_02` — Proof of Growth Pipeline](05_02_Proof_of_Growth_Pipeline) | Лист якоря й формула балів (`§E.60`); реєстр «хто контролює вибірку» |
| [`06_01` — Deployment Kamal Terraform](06_01_Deployment_Kamal_Terraform) | DEPLOY-DAY: Фаза 2t — адреси тестнетного набору (датований запис) |
| [`00_07` — Action Plan Tracker](00_07_Action_Plan_Tracker) | **Відкрите** (SSOT): DOC-T.131 — застосування W1, складання тестнетних ролей наприкінці кампанії, доля сторінки (крок 3) |

## 📑 Зміст

<!-- TOC:AUTO:START -->
- [Dual Token System (Архітектура) — ⚫ знято зрізом W1; Pragma — живе](#-dual-token-system-архітектура---знято-зрізом-w1-pragma--живе)
- [OpenZeppelin — Успадковані Стандарти — ⚫ знято зрізом W1](#-openzeppelin--успадковані-стандарти---знято-зрізом-w1)
- [Ієрархія Ролей (AccessControl) — ⚫ ролі SCC знято зрізом W1; реєстр стоячих повноважень — живе](#-ієрархія-ролей-accesscontrol---ролі-scc-знято-зрізом-w1-реєстр-стоячих-повноважень--живе)
- [Функції Контрактів — ⚫ знято зрізом W1](#-функції-контрактів---знято-зрізом-w1)
- [Події (Events) — ⚫ знято зрізом W1](#-події-events---знято-зрізом-w1)
- [Dynamic Tax — HYBRID PROTOCOL GAIA — ⚫ знято зрізом W1](#-dynamic-tax--hybrid-protocol-gaia---знято-зрізом-w1)
- [Відро ліміту зарахування телеметрії на дерево — ⚫ знято зрізом W1](#-відро-ліміту-зарахування-телеметрії-на-дерево-e64---знято-зрізом-w1)
- [Потік Мінтингу — контрактний ВХІД (backend-гейти → (05_02_Proof_of_Growth_Pipeline)) — ⚫ знято зрізом W1](#-потік-мінтингу--контрактний-вхід-backend-гейти--05_02-doc7---знято-зрізом-w1)
- [Потік Slashing — ⚫ знято зрізом W2](#-потік-slashing---знято-зрізом-w2)
- [Зв'язок з Rails Backend — ⚫ знято зрізом W1](#-звязок-з-rails-backend---знято-зрізом-w1)
- [Зовнішні Залежності — токеномічні (живий лише якір → (05_04_Ethereum_L1_State_Anchor))](#-зовнішні-залежності--токеномічні-живий-лише-якір--05_04)
- [Структура Файлів (File Map)](#-структура-файлів-file-map)
- [Governance DAO (Законодавча Гілка Влади) — ⚫ знято зрізом W4](#-governance-dao-законодавча-гілка-влади---знято-зрізом-w4)
- [Smart Contract Audit Roadmap](#-smart-contract-audit-roadmap)
- [Посмертна Економіка (Puro.earth Biochar) — дім (04_02_Business_Logic_and_Services), тут НЕ описується](#-посмертна-економіка-puroearth-biochar--дім-04_02-тут-не-описується)
<!-- TOC:AUTO:END -->

---

## 🏗️ Dual Token System (Архітектура) — ⚫ знято зрізом W1; Pragma — живе

> ⚫ Токени — знято зрізом W1 (⚖️ «П4 — W1», [`01_03 §4`](01_03_EBFC_Enzymatic_Bio_Fuel_Cell)) · тіло — тег `pre-w1-cut-2026-12-04`: SCC — зрізом W1, SFC — зрізом W4; значення `forest_coin` у базі пішло разом із таблицею `blockchain_transactions` (міграція W1). Живе тут до кроку 3 лише дім версії компілятора — таблиця нижче.

| Параметр | Значення |
|---|---|
| **Pragma** | `0.8.38` (locked) — одна версія для всіх контрактів репо (після W1 — `StateRootAnchor.sol` і `script/DeployAnchor.s.sol`). Код-SSOT — `solc_version` у `contracts/foundry.toml` і pragma кожного `*.sol` |

---

## 📦 OpenZeppelin — Успадковані Стандарти — ⚫ знято зрізом W1

> ⚫ Базові контракти SCC — знято зрізом W1 (⚖️ «П4 — W1», [`01_03 §4`](01_03_EBFC_Enzymatic_Bio_Fuel_Cell)) · тіло — тег `pre-w1-cut-2026-12-04` (SFC — зрізом W4). Що успадковує якір — `contracts/StateRootAnchor.sol` і [`05_04`](05_04_Ethereum_L1_State_Anchor).

---

## 🔑 Ієрархія Ролей (AccessControl) — ⚫ ролі SCC знято зрізом W1; реєстр стоячих повноважень — живе

> ⚫ Ролі й матриця дозволів SCC — знято зрізом W1 (⚖️ «П4 — W1», [`01_03 §4`](01_03_EBFC_Enzymatic_Bio_Fuel_Cell)) · тіло — тег `pre-w1-cut-2026-12-04` (SFC — зрізом W4). Ролі тестнетних SCC і Timelock, що лишились на ланцюгу до відкликання, і ролі якоря — у реєстрі стоячих повноважень нижче.

---

### 🔐 Admin-Role Split: Timelock + Safe + PAUSER [SEC.1] — ⚫ знято зрізом W1

> ⚫ Розкол адмінки SCC на Timelock (48 год) і Safe, `script/Deploy.s.sol` з його гейтами (`REQUIRE_SAFE_ADMIN`, сколапсований розкол ключів [E.2]) і last-admin guard — знято зрізом W1 (⚖️ «П4 — W1», [`01_03 §4`](01_03_EBFC_Enzymatic_Bio_Fuel_Cell)) · тіло — тег `pre-w1-cut-2026-12-04`. Mainnet-деплою SCC не було й не буде, тож кастодії Safe, яку гейтував пункт SEC.1, предмета немає. Розводку ролей, яку дав `Deploy.s.sol` на Amoy 2026-09-01 (переміряно 2026-09-03 і 2026-09-23), реєстр нижче веде датованим записом. Адмін якоря — адреса без ключа з деплою власним скриптом `script/DeployAnchor.s.sol` (⚖️ «П4 — адмін якоря»; ротація — [`05_04 §10`](05_04_Ethereum_L1_State_Anchor)).

---

### 🏛️ Стоячі повноваження станом на деплой-день [ARCH.112]

**Питання цієї таблиці не «які експлойти можливі», а «які повноваження ЛИШАЮТЬСЯ стояти після деплою, що кожне з них дає ОДНООСІБНО, і чи є подія, після якої воно мусить бути складене».** Підстава — не параноя, а спостереження: доказова вага системи стоїть проти **видовищного** супротивника (rogue MINTER · flash-loan · tamper), тоді як реалістичне захоплення протоколу є **адміністративним** — не зламом, а процедурою, виконаною тим, хто законно тримає важіль. Матриця ролей казала, ХТО що може (знято зрізом W1 — §Ієрархія Ролей); ця таблиця каже, що з цього **лишається назавжди**.

⊕ **2026-12-04 — зріз W1** (⚖️ «П4 — W1», [`01_03 §4`](01_03_EBFC_Enzymatic_Bio_Fuel_Cell)): контрактів SCC і Timelock у репо немає, mainnet-деплою не було. Їхні рядки нижче — датований запис тестнетного набору (Amoy 2026-09-01, Sepolia 2026-09-02; адреси — [`06_01 §DEPLOY-DAY`](06_01_Deployment_Kamal_Terraform) Фаза 2t), де `ADMIN_ADDRESS` — операторський EOA (`REQUIRE_SAFE_ADMIN` вимкнено), тож «Safe» у колонці тримача — розводка `Deploy.s.sol`, а не заведена кастодія. Ролі складає оператор через Timelock наприкінці кампанії разом із секретами ([`00_07`](00_07_Action_Plan_Tracker) DOC-T.131); після цього живими лишаються два рядки якоря.

| Повноваження | Тримач | Що дає ОДНООСІБНО | Складається на події? |
|---|---|---|---|
| Timelock `DEFAULT_ADMIN_ROLE` | **Safe** | видати собі будь-яку Timelock-роль → фактично будь-яку дію Timelock'а, але завжди з 48h-затримкою і в публічній черзі | ✅ так — renounce post-DAO ([`00_07` — SEC.1](00_07_Action_Plan_Tracker)) [⊕ 2026-12-03: «post-DAO» без предмета — DAO знято зрізом W4; Timelock доживає до W1 як адмін SCC, строк до того — подання перед продовим деплоєм до W1] [⊕ 2026-12-04: продового деплою до W1 не було, тож подання без предмета; Timelock знято з репо зрізом W1 — роль на тестнетах складає оператор наприкінці кампанії] |
| Timelock `PROPOSER_ROLE` (bootstrap) | **Safe** | поставити в чергу будь-яку операцію (48h) | ✅ так — `address(0)` post-DAO (SEC.1) [⊕ 2026-12-03: «post-DAO» без предмета — те саме] [⊕ 2026-12-04: те саме — складає оператор наприкінці кампанії] |
| Timelock `CANCELLER_ROLE` (guardian) | **Safe** | 🔴 **скасувати БУДЬ-ЯКУ операцію в черзі однією tx — включно з тією, яку DAO вже ухвалив.** Тобто це вето над рішеннями DAO | ✅ **так — але НЕ на активації DAO** (⚖️ 2026-08-27). Термін нижче [⊕ 2026-12-03: тригер «обіг SFC ≥ `QUORUM_BASE`» без предмета — SFC знято зрізом W4; строк — те саме подання] [⊕ 2026-12-04: те саме — складає оператор наприкінці кампанії] |
| Timelock `EXECUTOR_ROLE` | **`address(0)` — відкритий** | будь-хто виконує дозрілу операцію. Обрано свідомо: закритий сет робить ухвалену пропозицію заручником liveness'у й доброї волі одного ключа. Ціна — виконання перестає бути дискреційним, тож ЄДИНИЙ захист усередині вікна є CANCELLER (рядок вище) | ⛔ ніколи — це і є властивість |
| Токени `PAUSER_ROLE` | **Safe** | миттєвий `pause()`/`unpause()` тестнетного SCC поза Timelock (контракт знято з репо зрізом W1; SFC — зрізом W4) | ⛔ ніколи — аварійне гальмо [⊕ 2026-12-04: гальмувати після W1 нема чого — роль складає оператор наприкінці кампанії разом з рештою ролей SCC] |
| `MINTER_ROLE` (SCC; SFC знято W4) | **адреса `MINTER_ORACLE` з деплою Фази 2t** — бекенд-тримача немає з W1 (⚖️ «П4 — W1», [`01_03 §4`](01_03_EBFC_Enzymatic_Bio_Fuel_Cell)) | мінт тестнетного SCC до `MAX_SUPPLY` тим, хто тримає ключ адреси | ⛔ ні — операційна роль; blast-radius обмежують circuit-breaker + ex-post clawback [⊕ 2026-12-03 — ціна W2 → W1 (⚖️ «П4 — W2», [`01_03 §4`](01_03_EBFC_Enzymatic_Bio_Fuel_Cell)): бекенд-інструмента clawback після W2 немає — лишились контрактні `slash()`/`slashUpTo()` у руках тримача `SLASHER_ROLE` (рядок ↓) поза бекендом ([`05_05 §3.3`](05_05_Slashing_and_Risk_Policy) ⊕); важить лише за продового деплою SCC до W1 — окреме рішення founder-а (🚦 «мінт до свідка росту», [`00_07`](00_07_Action_Plan_Tracker))] [⊕ 2026-12-04: бекенд-тримача й circuit-breaker немає з W1; роль на тестнетному SCC — до відкликання оператором через Timelock наприкінці кампанії разом із секретом ключа; продового деплою до W1 не було, тож ціна W2 → W1 без предмета] |
| `SLASHER_ROLE` (SCC; SFC знято W4) | **адреса `SLASHER_ORACLE` з деплою** (до W2 — backend-оракул EOA) (⚖️ «П4 — W2», [`01_03 §4`](01_03_EBFC_Enzymatic_Bio_Fuel_Cell)) | спалити баланс будь-кого на тестнетному SCC (`slashUpTo` клампить до наявного). Фізично інший ключ від MINTER ([E.2]) | ⛔ ні — операційна роль [⊕ 2026-12-03: бекенд-тримача немає з W2; роль у контракті до W1 — іде разом із токеном] [⊕ 2026-12-04: токен знято з репо зрізом W1; роль на тестнетному SCC — до відкликання оператором через Timelock наприкінці кампанії] |
| `ANCHOR_ROLE` | **backend-оракул (EOA)** | записати тижневий state-root (гейт `MIN_ANCHOR_INTERVAL` = 6 діб) | ⛔ ні — операційна роль ⊕ (⚖️ «П4 — адмін якоря»): операційна роль — підпис видавця під власним станом, не влада над іншим; після спалення адміна відкликає лише сам тримач (`renounceRole`); компрометація = запечатати й передеплоїти ([`05_04 §10`](05_04_Ethereum_L1_State_Anchor)) |
| `StateRootAnchor` адмін (`DEFAULT_ADMIN`) | **адреса без відомого ключа** (`0x…dEaD`, з деплою — власний скрипт `script/DeployAnchor.s.sol`) | нічого | ✅ вже — на деплої (⚖️ «П4 — адмін якоря», [`01_03 §4`](01_03_EBFC_Enzymatic_Bio_Fuel_Cell); пін `test_anchor_adminIsBurnAddressOnly`) |
| SCC `DEFAULT_ADMIN` | **SilkenTimelock** (48h) | видати будь-яку роль на SCC (MINTER теж) — лише через Timelock: 48 год у публічній черзі, пропонує Safe | ✅ так — іде разом із токеном у W1; строк до того — подання перед продовим деплоєм до W1 (⚖️ «П4 — W4» Р3, [`01_03 §4`](01_03_EBFC_Enzymatic_Bio_Fuel_Cell)) [⊕ 2026-12-04: токен знято з репо зрізом W1; продового деплою до W1 не було — подання без предмета; на тестнетах Timelock лишається адміном SCC, доки оператор не складе ролі наприкінці кампанії] |
| Timelock-admin у deployer'а | **знято на деплої** | — | ✅ вже — `renounceRole` у `_wireTimelock` (тестнетний деплой; скрипт і пін `test_timelock_deployerRenounced` знято з репо зрізом W1) |

⚖️ **Термін guardian-вето — ратифіковано 2026-08-27.** Питання стояло так: чи `CANCELLER_ROLE` Safe'а складається разом із рештою на активації DAO. Присуд — **ні, і це не поступка, а розрізнення**: новонароджений DAO, чий кворум `QUORUM_BASE` = 4 000 000 SFC при мізерному обігу, себе захистити не може, тож у той момент вето є ЗАХИСТОМ, а не правом. Скласти його там означало б скласти не владу, а запобіжник.

⊕ **2026-12-03 — зріз W4 зняв DAO і SFC (⚖️ «П4 — W4», [`01_03 §4`](01_03_EBFC_Enzymatic_Bio_Fuel_Cell)): обидва тригери складання, «активація DAO» і «обіг SFC ≥ `QUORUM_BASE`», без предмета; Timelock доживає до W1 як адмін SCC (Р3), тож строк guardian-вето до W1 назве подання перед продовим деплоєм; текст присуду (абзац вище й нижче) не переписано.**

⊕ **2026-12-04 — зріз W1 зняв Timelock і SCC з репо** (⚖️ «П4 — W1», [`01_03 §4`](01_03_EBFC_Enzymatic_Bio_Fuel_Cell)): продового деплою не було, тож «подання перед продовим деплоєм до W1» без предмета; тестнетні ролі Timelock, CANCELLER теж, складає оператор наприкінці кампанії. Текст присуду (абзаци вище й нижче) не переписано.

**Але воно має ТЕРМІН, і термін оголошує не тримач.** Щойно обіг SFC поза контролем засновника здатен САМ набрати `QUORUM_BASE`, вето перестає захищати й починає давати перевагу — і саме тоді складається на `address(0)`. Дві властивості цього тригера несучі: він **вимірюється on-chain** (не самооцінкою) і він **не настає з нашої волі**.

🔑 **Підстава — не безпекова, а конституційна, і вона з критерію місії** ([`00_01 §1.1`](00_01_Vision_Mission_and_Roadmap)): проєкт будується не заради влади, тож стояче повноваження **без названого терміну повернення перестає бути довіреним і стає майном** — різницю робить не намір тримача, а наявність строку. ⚠️ І доти ця роль була в переліку складання не «залишеною свідомо», а **пропущеною**: renounce-рядок [`SEC.1`](00_07_Action_Plan_Tracker) називав Timelock-admin і PROPOSER, а CANCELLER — ні. Клас цієї помилки названо вголос, бо він повториться: **перелік того, що складається, пишуть ОДИН раз, а ролі роздають окремими комітами — тож він старіє тільки в бік НЕПОВНОТИ.** Носій проти рецидиву — `scripts/onchain_role_registry_sync.rb` ([`00_06 §3`](00_06_SSOT_Documentation_Standard)): кожна роль, що існує в системі, мусить мати рядок у цій таблиці з вироком у колонці «складається». ⛔ Гейт ключується на КОНСТАНТАХ ролей, а не на викликах `grantRole` — виміряно: `EXECUTOR_ROLE` не грантиться викликом узагалі (приходить масивом `executors` у конструкторі `TimelockController`), тож форма «шукати `grantRole`» була б сліпа саме на тій ролі, якої в каноні бракувало.

⚠️ **Спостережуваність цього реєстру — on-chain, а не через наш індекс.** Кожна зміна ролі емітить успадковані `RoleGranted`/`RoleRevoked`, `pause` — `Paused`, Timelock — `CallScheduled`/`CallExecuted`/`Cancelled`; усі вони публічні й читаються будь-яким експлорером без нашої участі. Субграфа немає з W5 (`a785ef284`), а до того ці події він свідомо не індексував (межу уточнено 2026-08-27 після присуду [ARCH.111]). 🔴 **Практичний наслідок для читача ЦІЄЇ таблиці лишається:** складання чи НЕ-складання повноважень перевіряють on-chain — і саме тому реєстр має носія `scripts/onchain_role_registry_sync.rb`, а не покладається на індекс. Реєстр вибірки — [`05_02 §Хто контролює ВИБІРКУ`](05_02_Proof_of_Growth_Pipeline).

**Верифікація (`cast`):**
```bash
ADMIN=0x0000000000000000000000000000000000000000000000000000000000000000  # DEFAULT_ADMIN_ROLE

# Якір — власний скрипт (⚖️ «П4 — адмін якоря»): адмін — адреса без ключа, оракула звіряти АДРЕСОЮ
cast call $ANCHOR "hasRole(bytes32,address)(bool)" $ADMIN 0x000000000000000000000000000000000000dEaD  # → true
cast call $ANCHOR "hasRole(bytes32,address)(bool)" $ADMIN $DEPLOYER  # → false
cast call $ANCHOR "hasRole(bytes32,address)(bool)" $(cast keccak "ANCHOR_ROLE") $ANCHOR_ORACLE  # → true; $ANCHOR_ORACLE = адреса підписанта бекенду

# Звірка ролей тестнетних SCC і Timelock (перед складанням наприкінці кампанії) — тег pre-w1-cut-2026-12-04
```

> `ANCHOR_ROLE` належить backend-оракулу — операційна роль, не admin; адмін якоря — адреса без ключа. `MINTER_ROLE` і `SLASHER_ROLE` тестнетного SCC бекенд-тримача не мають (з W1 і з W2). `ProtocolParameters` знято зрізом W4.

---

## ⚙️ Функції Контрактів — ⚫ знято зрізом W1

> ⚫ Функції SCC — `mint`/`mintForTree`/`batchMint`, `slash`/`slashUpTo`, пауза, admin protection — знято зрізом W1 (⚖️ «П4 — W1», [`01_03 §4`](01_03_EBFC_Enzymatic_Bio_Fuel_Cell)) · тіло — тег `pre-w1-cut-2026-12-04` (SFC — зрізом W4). Функції якоря (`storeStateRoot`, `getRootAtIndex`) — [`05_04 §4`](05_04_Ethereum_L1_State_Anchor).

---

## 📡 Події (Events) — ⚫ знято зрізом W1

> ⚫ Події SCC (`CarbonMinted`, `TokenSlashed`) і префікси ідентифікатора мінта в `treeDid` — знято зрізом W1 (⚖️ «П4 — W1», [`01_03 §4`](01_03_EBFC_Enzymatic_Bio_Fuel_Cell)) · тіло — тег `pre-w1-cut-2026-12-04`; подій SFC немає з W4. Події якоря — [`05_04`](05_04_Ethereum_L1_State_Anchor).

---

## 💸 Dynamic Tax — HYBRID PROTOCOL GAIA — ⚫ знято зрізом W1

> ⚫ 2 % відрахування від `batchMint` до `DAO_TREASURY_ADDRESS`, предикат `taxing?`, параметри `dynamic_tax_rate` і `insurance_pool_threshold` і присуд 2026-08-27 «стелі віку HOLD-батчу не буде» пішли разом із `BlockchainMintingService` і рядками `SystemParameter` емісії — знято зрізом W1 (⚖️ «П4 — W1», [`01_03 §4`](01_03_EBFC_Enzymatic_Bio_Fuel_Cell)) · тіло — тег `pre-w1-cut-2026-12-04`.

---

## 🪣 Відро ліміту зарахування телеметрії на дерево [E.64] — ⚫ знято зрізом W1

⚖️ **Ратифіковано founder 2026-10-05/06** ([`00_07`](00_07_Action_Plan_Tracker) E.64: «E.64 так»; форму — відро на 30 діб — обрано того ж ходу, бо добова стеля UTC відрізала б чесний бэклог).

⊕ **2026-12-04 — відро знято зрізом W1 разом із гаманцем дерева** (⚖️ «П4 — W1» Р2, [`01_03 §4`](01_03_EBFC_Enzymatic_Bio_Fuel_Cell): текст опції називає «відро E.64 з алертом»); тіло секції — тег `pre-w1-cut-2026-12-04`. Зарахування балів кадру в гаманець (`Wallet#credit_telemetry!`), ліміт і правило `sn-alert-credit-cap-hit` пішли; бали кадру лишаються в `telemetry_logs.growth_points` і в листі якоря (Б4, [`05_02 §E.60`](05_02_Proof_of_Growth_Pipeline)). Перше речення ратифікації вище — дослівно; решта її тексту (ставка, відро, механіка, ціна) і ⊕ Б4 2026-11-27 — у тегу; ⛔ «ні період WUT (FW.49), ні каденс TX (ARCH.8) не обирають за впливом на бали чи відро» живе у своєму домі [`03_04 §4.3`](03_04_mruby_Lorenz_Attractor).

## 🔄 Потік Мінтингу — контрактний ВХІД (backend-гейти → [`05_02 §DOC.7`](05_02_Proof_of_Growth_Pipeline)) — ⚫ знято зрізом W1

> ⚫ Виклик `mint`/`batchMint` під `MINTER_ROLE`, підтвердження й курс балів у SCC — знято зрізом W1 (⚖️ «П4 — W1», [`01_03 §4`](01_03_EBFC_Enzymatic_Bio_Fuel_Cell)) · тіло — тег `pre-w1-cut-2026-12-04`. Гардів бекенду теж немає ([`05_02 §DOC.7`](05_02_Proof_of_Growth_Pipeline) — надгробок); бали кадру лишаються в телеметрії й у листі якоря (Б4, [`05_02 §E.60`](05_02_Proof_of_Growth_Pipeline)).

## 🔥 Потік Slashing — ⚫ знято зрізом W2

> ⚫ **Бекенд-потік спалення знято цілком 2026-12-03** — добова перевірка кластерів під договором, `BurnCarbonTokensWorker`, `BlockchainBurningService` із воротами positive-A і ключ слешера в бекенді (⚖️ founder «П4 — W2», [`01_03 §4`](01_03_EBFC_Enzymatic_Bio_Fuel_Cell); [`00_07`](00_07_Action_Plan_Tracker) DOC-T.131); тіло — тег `pre-w2-cut-2026-12-03`. Контрактні `slash()`/`slashUpTo()`, `SLASHER_ROLE` і подія `TokenSlashed` лишаються до W1 (§Функції Контрактів, реєстр стоячих повноважень); дім чесності свідчення — [`05_05`](05_05_Slashing_and_Risk_Policy). ⊕ 2026-12-04: з W1 контрактних `slash()`/`slashUpTo()` і `TokenSlashed` у репо немає — SCC знято разом із ними; `SLASHER_ROLE` тестнетного SCC — у реєстрі стоячих повноважень до відкликання оператором.

---

## 🔌 Зв'язок з Rails Backend — ⚫ знято зрізом W1

> ⚫ Сервіси й воркери мінту, підтвердження й відкату — знято зрізом W1 (⚖️ «П4 — W1», [`01_03 §4`](01_03_EBFC_Enzymatic_Bio_Fuel_Cell)) · тіло — тег `pre-w1-cut-2026-12-04`. Звʼязок бекенду з якорем (`EthereumAnchorWorker` і підтвердження на черзі `web3_low`) — [`05_04`](05_04_Ethereum_L1_State_Anchor).

---

## 🌍 Зовнішні Залежності — токеномічні (живий лише якір → [`05_04`](05_04_Ethereum_L1_State_Anchor))

| Залежність | Роль для ЦЬОГО документа |
|---|---|
| **OpenZeppelin Contracts** | база `AccessControl` контракту якоря (версія й pragma — §Dual Token System) |
| **Foundry** | toolchain збірки/тестів; конвенції — `CLAUDE.md §8` |

> ⚫ Рядки Polygon PoS (мережа SCC, `ALCHEMY_POLYGON_RPC_URL`) і oracle-ключів мінтера та слешера — знято зрізом W1 (⚖️ «П4 — W1», [`01_03 §4`](01_03_EBFC_Enzymatic_Bio_Fuel_Cell)) · тіло — тег `pre-w1-cut-2026-12-04`; ключ якоря — [`05_04 §10`](05_04_Ethereum_L1_State_Anchor).

> 🏠 **One-Home:** роль, статус і активаційний гейт єдиної живої мережі — Ethereum L1 якоря — [`05_04`](05_04_Ethereum_L1_State_Anchor); картки знятих мереж — тег `pre-web3-cut-2026-11-30` (§1 розчиненої `05_01`). ⛔ Стиснутого ростера мереж тут більше немає (DOC-T.98): він мав нуль вхідних рефів і ніс два протухлі рядки — Chainlink під знятою номенклатурою «Hybrid mode» (після [ARCH.53] він `⚪ Demoted`, `sendRequest` вилучено) і «Polygon Hadron — KYC/KYB» як робочу залежність, тоді як [ARCH.118] виміряв, що продукту не існує.

## 📂 Структура Файлів (File Map)

```
contracts/
├── StateRootAnchor.sol               # Ethereum L1 state root anchoring (weekly finality) — єдиний контракт після W1
└── script/DeployAnchor.s.sol         # деплой якоря: адмін — 0x…dEaD з деплою (⚖️ «П4 — адмін якоря»)

contracts/test/
├── StateRootAnchor.t.sol            # ✅ Foundry тести L1 anchor (store, interval, dedup, admin)
└── DeployAnchor.t.sol               # ✅ «живого адміна немає» на якорі (W4, ⚖️ «П4 — адмін якоря»)

contracts/foundry.toml               # ✅ Foundry config: solc 0.8.38, EVM cancun, profiles (default/production)
```

> ⚫ Файли SCC і Timelock, `script/Deploy.s.sol`, сервіс і воркери мінту з їхніми тестами — знято зрізом W1 (⚖️ «П4 — W1», [`01_03 §4`](01_03_EBFC_Enzymatic_Bio_Fuel_Cell)) · тіло — тег `pre-w1-cut-2026-12-04`. Бекенд якоря — [`05_04`](05_04_Ethereum_L1_State_Anchor).

---

## 🗳️ Governance DAO (Законодавча Гілка Влади) — ⚫ знято зрізом W4

> ⚫ **On-chain DAO знято цілком 2026-12-03** (⚖️ founder 2026-12-03, [`01_03 §4`](01_03_EBFC_Enzymatic_Bio_Fuel_Cell) ⊕ «П4 — W4»). Тіло цього розділу — тег `pre-w4-cut-2026-12-03`. Що пережило зріз: параметри — адмін-сховище `SystemParameter` (межі — `SystemParameter::BOUNDS`, [`04_01`](04_01_Data_Models_and_Entities) [⊕ 2026-12-04: `BOUNDS` знято зрізом W1 — межу рядок несе власними `min_value`/`max_value`]); Timelock — адмін SCC до W1 (реєстр стоячих повноважень вище). ⊕ 2026-12-04: Timelock знято з репо зрізом W1 разом із SCC; його тестнетні ролі — реєстр стоячих повноважень вище.

## 🔍 Smart Contract Audit Roadmap

### Етапи аудиту перед Mainnet Deployment

| Фаза | Інструмент / Постачальник | Тип | Коли | Статус |
|------|--------------------------|-----|------|--------|
| **1. Static Analysis** | [Slither](https://github.com/crytic/slither) | Безкоштовний open-source | Зараз (CI/CD) | ✅ Реалізовано: `solidity_audit.yml` `slither` job (fail-on high) |
| **1a. Static Analysis (2-й прохід)** | [Aderyn](https://github.com/Cyfrin/aderyn) | Безкоштовний open-source | Зараз (CI/CD) | ✅ Реалізовано: `aderyn` job (gate на high + SARIF → Security tab); ⚠️ апстрім знято з підтримки 2026-11-17 — v0.6.8 збирається з вихідного архіву [transitional], детектори заморожено, тригер зняття — [`00_07`](00_07_Action_Plan_Tracker) OPS.22 |
| **1b. Property Fuzzing** | Foundry invariant + [Medusa](https://github.com/crytic/medusa) | Безкоштовний open-source | — | ⚫ знято зрізом W1: `test/invariant/` і `test/medusa/` стояли на SCC; фазз-гарнеса якоря немає |
| **1c. Symbolic Execution** | [Halmos](https://github.com/a16z/halmos) + [hevm](https://github.com/argotorg/hevm) | Безкоштовний open-source | — | ⚫ знято зрізом W1: докази `prove_`/`check_` стояли на SCC; символьних доказів якоря немає |
| **2. Manual Audit (Pre-Mainnet)** | [Hacken](https://hacken.io/) або [Hashlock](https://hashlock.com/) | Платний аудит | Перед mainnet-деплоєм якоря (тестнетні набори розгорнуто без аудиту: Amoy 2026-09-01, Sepolia 2026-09-02; адреси — [`06_01`](06_01_Deployment_Kamal_Terraform) DEPLOY-DAY) | 🔴 TODO |
| **3. Runtime Monitoring** | [CertiK Skynet](https://skynet.certik.com/) | 24/7 моніторинг | Після Mainnet deploy | 🔴 TODO |

> **Mythril знято** (раніше планований symbolic-tool, 1b): занедбаний (остання версія v0.24.8 / 2024, без EVM cancun, зависає на OZ-важких контрактах) → замінений на **Halmos** (foundry-native, читає наш `foundry.toml` solc 0.8.38 / cancun). 2025-26 enterprise-стек = static (Slither + Aderyn) → property-fuzz (Foundry + Medusa) → symbolic (Halmos) → manual audit (Hacken) → runtime (CertiK). ⊕ 2026-12-04: Halmos, hevm і Medusa пішли разом із SCC зрізом W1 — на якорі лишились Slither і Aderyn.

> ⊕ ⚖️ **Два символьні рушії — Halmos і hevm (founder 2026-10-24, «так на рекомендацію»; [`00_07`](00_07_Action_Plan_Tracker) E.32).** Текст про Mythril вище НЕ переписано: Halmos стоїть, тепер не сам. Підстава: Halmos застиг — останній коміт `a16z/halmos` 2025-08-06, змерджених PR із квітня нуль, пʼять відкритих багів коректності від 2026-10-15 без відповіді, серед них #594 «Invalid symbolic JUMPI drops the fallthrough path and causes an incorrect PASS», тобто відмова доказу — ТИХИЙ хибний зелений на грошових інваріантах (той самий клас, що зняв Mythril). Першою ратифікували повну заміну на [hevm](https://github.com/argotorg/hevm) (живий, 0.58.0) — і вимір на НАШОМУ коді її спростував: hevm 0.58.0 + bitwuzla 0.8.2 закриває 7 доказів із 9, а два SFC — символьний отримувач × авто-делегування (checkpoint під ключем символьної адреси) і три символьні суми `slashUpTo` — вердикту не дають ні за 11, ні за 25 хв, тоді як Halmos закриває їх за 0.12 і 0.93 с (контроль: той самий mint SFC із КОНКРЕТНИМ отримувачем hevm доводить за 2.8 с). Звідси форма: **префікс доказу називає рушії** — `prove_` ганяють обидва (сім: SCC усі чотири; SFC — `cannotRemoveLastAdmin` · `pause_allowsSlash` · `votingPowerTracksBalanceAfterSlash`), `check_` — лише Halmos (два SFC). Ціна: два символьні рушії на required-гейті, ще одна джоба, а Halmos зняти не можна. Найслабша ланка: два найважчі SFC-докази мають ОДНОГО свідка — застиглий рушій із відкритими багами саме класу «incorrect PASS». Тригер зняття Halmos: hevm закриває обидва `check_` (переміряти на кожному релізі hevm) АБО Halmos відмовляє на нашому бампі solc/EVM.
>
> ⊕ **2026-12-04 — предмет присуду знято зрізом W1** (⚖️ «П4 — W1», [`01_03 §4`](01_03_EBFC_Enzymatic_Bio_Fuel_Cell)): усі докази `prove_`/`check_` і фазз Medusa стояли на SCC (SFC-частину зняв W4), тож «так» на два символьні рушії предмета більше не має — цю ціну названо в поданні W1. Текст присуду вище не переписано; мутаційний контроль доказів і параметри hevm — тег `pre-w1-cut-2026-12-04`. Правило, що переживає предмет, якщо символьні докази повернуться (зокрема для якоря): між `vm.prank` і цільовим викликом не стоїть жоден інший зовнішній виклик, зокрема в аргументах — рушії розходяться в тому, хто зʼїдає `prank`, і розходження тихе.

**Scope аудиту (після W1 — один контракт; SCC і Timelock знято зрізом W1, SFC, Governor і ProtocolParameters — зрізом W4 (⚖️ founder, [`01_03 §4`](01_03_EBFC_Enzymatic_Bio_Fuel_Cell))):**
1. `StateRootAnchor.sol` — L1 finality, state root storage; адмін — адреса без ключа (власний скрипт деплою)

**Slither в CI (✅ Реалізовано):**
```yaml
# .github/workflows/solidity_audit.yml
# Тригер: зміни в contracts/ (або в самому workflow) на PR/push to main; + workflow_dispatch
# Компілюємо самі: forge build --build-info (solc 0.8.38 з foundry.toml), далі
# crytic/slither-action@v0.4.2 з ignore-compile: true (читає build-info; forge install не потрібен — deps npm)
# slither-version запінено: SHA-пін екшена НЕ тримає його начинку (образ тягне
# slither-analyzer з PyPI свіжим щоразу) → 06_07 §1a; вахта за апстрімом — 00_07 OPS.22 📊 WATCH (OPS.21 заархівовано 2026-09-07)
# slither.config.json: fail-on high, filter_paths node_modules|test/ (аудит лише деплойних контрактів)
# OpenZeppelin 5.x через contracts/package.json
```

**Foundry Deploy Script (✅ Реалізовано):**
```bash
# contracts/script/DeployAnchor.s.sol — тижневий якір (адмін — 0x…dEaD з деплою; ENV: ANCHOR_ORACLE, DEPLOYER_PRIVATE_KEY)
# Broadcast: forge script script/DeployAnchor.s.sol --rpc-url $ETH_RPC_URL --broadcast --verify   # --verify потребує ETHERSCAN_API_KEY
# script/Deploy.s.sol (Timelock → SCC) знято зрізом W1 — тег pre-w1-cut-2026-12-04
```

**Aderyn (✅ Реалізовано):**
```bash
# 2nd static pass (gate on high; SARIF → Security tab):
aderyn . --skip-update-check -o aderyn-report.sarif            # aderyn.toml
# Halmos · hevm · Medusa — знято зрізом W1 разом із SCC (докази й фазз-гарнеси стояли лише на ньому)
```

> ⚫ Конфіг Medusa (`panicCodeConfig`), чесна межа його харнеса, поверхні `batchMint` і `pause` та присуд 2026-08-25 «`permit` і `delegate` у фазз-поверхню не додаються» — про харнеси SCC і SFC; знято зрізом W1 (⚖️ «П4 — W1», [`01_03 §4`](01_03_EBFC_Enzymatic_Bio_Fuel_Cell)) · тіло — тег `pre-w1-cut-2026-12-04`.

> 🏷️ **NatSpec `@custom:security-contact` = `security@silkennet.com` на ВСІХ ШЕСТИ контрактах (⚖️ 2026-08-30, делеговано з INF.25).** [⊕ 2026-12-18: «шести» — склад до зрізів W4 і W1 (⚖️ «П4 — W4» · «П4 — W1», [`01_03 §4`](01_03_EBFC_Enzymatic_Bio_Fuel_Cell)); у дереві лишився один контракт — `contracts/StateRootAnchor.sol`, і тег стоїть на ньому] Обидві половини рішення: домен = `.com` (канон-патерн пошти `ops@silkennet.com`; `.io` був copy-paste з OZ-шаблону й ніде не канонізувався), тег = на всіх шести (три мали `.io` — замінено, три не мали — додано; security-contact на аудитній поверхні очікує Hacken). ⚠️ **Стеля, що настала 2026-09-01: контракти живуть на Amoy, тож наступна зміна NatSpec торкається ВЕРИФІКОВАНОГО запису на ланцюгу** — коментар байткоду не рухає (`forge build` зелений), але «зробити дешево» більше не можна; та сама форма, що вікно формули кореня в [`00_06 §2`](00_06_SSOT_Documentation_Standard) («легально до ПЕРШОГО підтвердженого якоря»). Адреса стане живою разом із доменом + ESP ([`00_07`](00_07_Action_Plan_Tracker) `S1.1`/`ARCH.60`).
>
> ⊕ 2026-12-04 — після зрізів W4 і W1 у репо один контракт, і тег стоїть на ньому (`StateRootAnchor.sol`); решта пʼять пішли разом із предметами.

**Operational Security (production):**
- `StateRootAnchor` admin → **адреса без відомого ключа** `0x…dEaD` з деплою, власний скрипт `DeployAnchor.s.sol` (⚖️ «П4 — адмін якоря»; ротація ключа = новий контракт — [`05_04 §10`](05_04_Ethereum_L1_State_Anchor))
- `ANCHOR_ROLE` → backend-оракул (EOA), операційна роль — реєстр стоячих повноважень вище
- ⚫ Рядки SCC і Timelock — адмін через Timelock, PAUSER на Safe, розкол MINTER/SLASHER, пауза поза Timelock — знято зрізом W1 (⚖️ «П4 — W1», [`01_03 §4`](01_03_EBFC_Enzymatic_Bio_Fuel_Cell)) · тіло — тег `pre-w1-cut-2026-12-04`.

---

## ♻️ Посмертна Економіка (Puro.earth Biochar) — дім [`04_02`](04_02_Business_Logic_and_Services), тут НЕ описується

> ⚫ **Тракт біомас-паспорта Puro знято зрізом W5** ([`00_07`](00_07_Action_Plan_Tracker) DOC-T.131, `632515b24`): заявку CORC звужено до маркера «чекає підпису» (E.20), воркера паспорта й реєстру більше немає; нижче — запис того, як він стояв.
>
> 🏠 **One-Home.** Тракт біомас-паспорта не робив ЖОДНОГО виклику SCC/SFC — він іде `MaintenanceRecord` → `PuroEarthPassportWorker` → `PuroEarth::PassportService` → окремий D-MRV Registry контракт, тобто поза периметром цієї сторінки («стандарти токенів, ієрархія ролей, ключові функції, Dynamic Tax, звʼязок з бекендом»). Картки сервісів і воркерів — [`04_02`](04_02_Business_Logic_and_Services); колонки й деривації (`biomass_passport_*`, `biomass_yield_kg`, `puro_earth_corc_ref`) — [`04_01`](04_01_Data_Models_and_Entities); юридична подія «смерть дерева» — [`00_04 §2`](00_04_Nature_as_a_Service_Contracts).
>
> ⛔ **Не відтворювати тут ланцюг — виміряно й відкинуто 2026-09-04 (DOC-T.98).** Копія мала нуль вхідних рефів і несла **скасовану стрілку**: вона казала «`EcosystemHealingWorker` → статус `:deceased` → `PuroEarthPassportWorker`», тоді як присуд [E.20] (⚖️ founder 2026-08-24) переніс тригер на **`MaintenanceRecord#attest!`** — заявку подає незалежний ПІДПИС, не зцілення. Читач, що діяв би з копії, ставив би в чергу воркер, який тепер кидає `MissingEvidence` (без фото) або `MissingAttestation` (без другої пари очей) ще ДО Phase 1 — і про ці ворота копія мовчала взагалі.
