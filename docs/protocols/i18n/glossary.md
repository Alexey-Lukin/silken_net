# Глосарій domain-термінів — довідник для перекладів

> **Статус: робоча чернетка, не канон.** Дім механіки i18n — [`04_04 §12`](../../04_04_Phlex_UI_and_Tailwind.md). Пункт I18N.1 ([`00_07`](../../00_07_Action_Plan_Tracker.md)) — у §🗄️ з 2026-08-21, тож відкритого власника файл не має: це довідник, який читають ПЕРЕД авторингом, а не незакінчена задача. Сестринський документ — [`translation_audit_2026_07.md`](translation_audit_2026_07.md) (лінгвістичний аудит ключ за ключем); його вердикти тут — посиланням, не переказом.
>
> **Порядок роботи: спершу глосарій (яке слово канонічне), потім авторинг** — інакше та сама сутність дістає два імені всередині однієї мови.
>
> **Вимір: 2026-12-24** — прогін по ключах і значеннях `config/locales/**/{en,uk,lv,lt}.yml` (31 домен × 4 мови), не судження про мову. Адреси — КЛЮЧІ, не номери рядків: рядок зʼїжджає тихо. Де корпус дає дві чи більше живі форми, канонічну **не обрано** — ⚖️ до 👤-ревʼю, окрім місць, де вердикт уже виніс аудит (🔧). Терміна, якого корпус не містить, тут не перекладено (§5).
>
> ⊕ **2026-12-24 — зрізано до живого:** рядки грошового шляху (мінт, слешинг, спалення, бали, леджер, TX Hash, газ, NaaS) мали сайти в екранах, які зняли зрізи W1 і W2 та договір NaaS ([`01_03 §4`](../../01_03_Node_Rulings.md)); перший збір — 2026-08-20; тіла — тег `pre-business-carbon-cut-2026-12-24`.

---

## 1. Правила вжитку (виведені з корпусу)

### 1.1 Locale-інваріанти — підтверджено фактичним корпусом

Ці класи значень **не належать у глосарій як «переклад»**: корпус трактує їх як дані, не як мову.

- **Тікер монети (`SCC`)** — не перекладається. Живий сайт один: `oracle_visions.forecast_card.impact_value` («%{value} SCC», байтово однаковий у чотирьох мовах); решту знято зрізом W1 разом із мінтом.
- **Гліфи/емодзі** — у кожному ключі, де вони є, набір однаковий у всіх чотирьох мовах (48 ключів, розбіжностей нуль).
- **Бренд-абревіатура `NaaS`** — ⚫ сайтів немає: знято разом із договором NaaS. Доти стояла англійською в усіх чотирьох мовах.
- **Власні назви мереж** — у значеннях локалей сьогодні не трапляються; назва приходить змінною `%{network}`.

### 1.2 Кодові імена `Queen`/`Soldier` — ФАКТИЧНА конвенція корпусу (не чиста, є винятки)

- **`Queen`:** lv/lt тримають англійське кодове імʼя (аудит вирівняв `flash` 2026-08-21); виняток — `alerts.resolutions.gateway_returned`, де lv/lt кажуть загальним словом «Vārteja» / «Šliuzas». uk перекладає завжди («Королева»).
- **`Soldier`:** lv/lt перекладають («karavīrs» / «karys»), але лишають англійське «Soldier» там, де дерево — ціль прошивки: `firmwares.*`, `provisioning.new.fields.soldier`, `flash.firmwares.{deployment_not_for_every_soldier,deployment_oversized}`. uk перекладає завжди.
- **`Oracle`:** lv/lt тримають англійське в заголовках (`oracle_visions.index_title`, `navigation.*.oracle_visions`) і перекладають у прозі `alerts` («Orākula» / «Orakulo»).

Це спостережена, не приписана конвенція; яку форму канонізувати — §4.1.

### 1.3 Money-path одиниці (пункт CLAUDE.md §6, не переприсуджую) — ⚫ знято

Рядків із балами росту й сумами SCC у локалях немає (зріз W1); правила про одиницю й напрямок грошового рядка — [`04_04 §12.14`](../../04_04_Phlex_UI_and_Tailwind.md).

---

## 2. Таблиця термінів

Статус: **✅** одна форма на мову (граматична варіація не рахується) · **⚖️** розбіжність, канонічну НЕ обрано — §4 · **🔧** розбіжність, напрямок уже дав аудит — §3.

| Термін | en (джерело) | uk | lv | lt | Статус |
|---|---|---|---|---|---|
| **Queen** (кодове імʼя шлюзу) | Queen | Королева | Queen | Queen | ⚖️ §4.1 *(uk перекладає, lv/lt — ні)* |
| **Soldier** (кодове імʼя вузла дерева) | Soldier | Солдат | karavīrs *(+ «Soldier» у прошивці й провіжінінгу)* | karys *(+ «Soldier» там само)* | ⚖️ §4.1 |
| **Oracle** | Oracle | Оракул | Oracle *(в `alerts`: Orākula)* | Oracle *(в `alerts`: Orakulo)* | ⚖️ §4.1 |
| **gateway** (загальне слово) | gateway | шлюз | vārteja | šliuzas *(+ «vartai» у 10 ключах)* | ⚖️ §4.14 |
| **uplink** | Uplink | зв'язок *(+ сире «uplink» у 5 ключах)* | augšupsaite | ryšys aukštyn | ⚖️ §4.2 |
| **payload** | Payload | Дані · Байткод *(+ сире «Payload»)* | Dati · slodze | Duomenys · naudingoji apkrova | ⚖️ §4.3 |
| **alert** (EwsAlert) | Alert | тривога | brīdinājums *(хроніка дерева: Trauksme)* | įspėjimas *(хроніка дерева: Pavojus)* | ⚖️ §4.8 |
| **actuator** | Actuator | актуатор | aktuators *(+ «izpildmehānisms» у 5 ключах)* | aktuatorius *(+ «vykdiklis» у 5 ключах, «pavara» у 9)* | ⚖️ §4.9 |
| **firmware** | Firmware | прошивка | programmaparatūra | mikroprograminė įranga *(+ «programinė įranga» у 10 ключах)* | 🔧 §4.11 |
| **batch** (втрата пакета телеметрії) | batch | батч *(транслітерація)* | partija | partija | ⚖️ §4.12 |
| **transaction** | Transaction | транзакція | darījums *(+ «transakcijas» в одному ключі)* | sandoris *(+ «operacijos» в одному ключі)* | ⚖️ §4.13 |
| **chronicle** (журнал дерева) | Chronicle | хроніка *(+ калька «хронограф»)* | hronika | kronika | 🔧 §3.1 |
| **cluster** | Cluster | кластер | klasteris | klasteris | ✅ |
| **maintenance** | Maintenance | обслуговування | apkope | priežiūra | ✅ |
| **patrol** | Patrol | патруль | patruļa | patrul- *(«patrulio», «patrulį»)* | ✅ *(§3.2)* |
| **wallet** (газовий гаманець підписанта якоря) | wallet | гаманець | maks | piniginė | ✅ *(один ключ: `alerts.messages.oracle_balance_low`)* |
| **token** (токен доступу, не монета) | token | токен | žetons | žetonas | ✅ *(`m2m_auth`, `passwords`)* |
| **anchor** (геопросторовий/фізичний) | Anchor | анкер | enkurs | inkaras | ✅ |
| **emission forecast** (мітка enum-а) | Emission forecast | Прогноз емісії | Emisijas prognoze | Emisijos prognozė | ✅ *(`oracle_visions.insight_types.carbon_yield_forecast`; прогнозу ніхто не пише — каже сам екран)* |
| **burned** (спалена OTA-версія, не монета) | burned | спалена | sadedzināta | sudeginta | ✅ *(один ключ: `alerts.messages.firmware_reverted`)* |

### Додаткові терміни, знайдені при зборі (поза ядром трекера)

Обʼєднано з таблицею вище.

---

## 3. Уже присуджене аудитом (посилання, не новий розгляд)

### 3.1 chronicle: «Хронограф» — зареєстрована калька

`trees.chronicle.heading` в uk — «Цифровий хронограф» — розходиться з рештою ключів («Хроніка»: `navigation.breadcrumb.segments.chronicle`, `trees.chronicle.empty_title`). Аудит (§Систематика) зве «хронограф» зареєстрованою калькою; **канонічна форма — «Хроніка»**. lv/lt однорідні.

### 3.2 patrol (lt): «Surasti patruliavimą» — процес замість особи

✅ Виправлено: `maintenance.show.gps.locate` сьогодні «Surasti patrulį →».

### 3.3 mint (lt): «nukalta» ⟷ «nukalinta» — хибний друг

✅ Виправлено 2026-08-27 (DOC-T.91), а самі рядки знято зрізом W1. Два уроки, що пережили предмет: посилання на РЯДОК протухає тихіше за посилання на КЛЮЧ; перелік сайтів у вердикті — фотографія одного проходу, а не властивість дерева, тож периметр міряють прогоном.

---

## 4. Розбіжності до 👤-ревʼю

Кожен пункт — живі форми з адресами; канонічна форма НЕ обрана. Номери — адреси: знятий пункт лишає рядок.

### 4.1 Кодові імена (Queen / Soldier / Oracle) — яку конвенцію канонізувати

Форми й сайти — §1.2. **Питання до 👤:** чи канонізувати одну конвенцію на кодові імена для lv/lt (завжди англійською як власна назва / завжди перекладати, як uk / лишити поділ і назвати його), чи лишити асиметрію як є. Аудит просив «одне рішення на мову» без вердикту; для `Queen` у lv/lt його виконано на користь англійської форми.

### 4.2 uplink — uk тримає англійське слово в заголовку, де сусідні заголовки перекладені

- uk переклад: `trees.show.labels.uplink_state` («Стан зв'язку»), `alerts.types.queen_uplink_lost` («Втрачено зв'язок Королеви»).
- uk сире: `alerts.messages.gateway_uplink_degraded` («📵 UPLINK:»), `alerts.messages.queen_silent` («без uplink»), `alerts.messages.queen_uplink_lost` і `…_reported` («uplink’и»), `telemetry.live_stream.awaiting` («Starlink Uplink»).
- lv/lt перекладають усі ці ключі.

**Питання до 👤:** технічний жаргон у діагностичних місцях чи залишок, вартий вирівняти на «звʼязок»/«аплінк».

### 4.3 payload — uk тримає «Payload» там, де lv/lt перекладають

`flash.telemetry.payload_too_large`: uk «Payload перевищує ліміт», lv «Slodze pārsniedz», lt «Naudingoji apkrova viršija»; натомість `actuators.show.columns.payload` в uk перекладено («Дані»). **Питання до 👤:** чи це забутий залишок.

### 4.4 hash (TX Hash) — uk тримає ТРИ форми на одну сутність

⚫ Знято: екрани гаманця, договору й грошових транзакцій пішли зі зрізами; слова в локалях немає.

### 4.5 mint / minting — найширша фрагментація в корпусі (за межами §3.3)

⚫ Знято зрізом W1; лишилась одна мітка прогнозу — рядок «emission forecast» §2.

### 4.6 slash / slashing — uk 4 форми на одну сутність, lv/lt стабільно тримають loanword

⚫ Знято зрізом W2; слова в локалях немає.

### 4.7 burn (lt, мінорна нота)

⚫ Знято зрізами W2 і W1; «burned» лишилось лише про OTA-версію — рядок §2.

### 4.8 alert — uk 3 форми (названо аудитом) + lv/lt спільний виняток (НЕ назван аудитом)

- **uk** — розсуджено: «попередження» аудит вирівняв на «тривога» 2026-08-21, а «Сигнали загрози» (`navigation.items.threat_alerts`) визнав законним — це інше поняття (threat).
- **lv/lt** — мітка ТИПУ ПОДІЇ в хроніці дерева (`trees.chronicle.event_types.alert`) гостріша за слово сутності: lv «Trauksme» проти «brīdinājums», lt «Pavojus» проти «įspėjimas». Поруч (`trees.chronicle.templates.alert.fallback_description`) lv тримає те саме «Trauksme», а lt повертається до «įspėjimas».

**Питання до 👤:** чи розрізнення «категорія-подія» ⊥ «сутність-нотифікація» в lv/lt — свідомий вибір чи випадковість генерації.

### 4.9 actuator — lv 2-way (названо аудитом), lt 3-way (не назван аудитом повністю)

- `alerts.messages.actuator_fault` · `…_fault_unknown` · `…_stuck` · `…_stuck_stop_queued` і `alerts.types.actuator_stuck`: lv «izpildmehānisms», lt «vykdiklis».
- Девʼять ключів `alerts.messages.emergency_response_*`: lv «aktuators», lt «pavara».
- Решта (`actuators.*`, `flash.actuators.*`, `navigation.*`, `errors`): lv «aktuators», lt «aktuatorius».

⚠️ Аудит 2026-08-21 писав, що «izpildmehānisms» зник цілком; сьогодні воно в пʼяти ключах вище. **Питання до 👤:** яка форма базова — тривога називає пристрій одним словом, а сторінка пристрою іншим.

### 4.10 ledger — uk тримає «Леджер» там, де решта каже «Реєстр»

⚫ Знято зрізом W1 разом з екранами гаманця й транзакцій; слова в локалях немає.

### 4.11 firmware (lt) — семантичний концерн, названий аудитом, без вердикту

Аудит дав напрямок 2026-08-21: «programinė įranga» — це *software*, тож firmware — «mikroprograminė įranga». Сьогодні корпус тримає обидві форми:

- «mikroprograminė įranga» — `alerts.messages.queen_ota_stuck`, `flash.firmwares.{deployment_not_for_every_soldier,deployment_oversized,deployment_rejected_stale,target_type_mismatch}`, `navigation.breadcrumb.segments.firmwares`, `ui.action_badge.actions.firmware_*`;
- «programinė įranga» — `alerts.messages.{firmware_fault,firmware_reverted,gateway_reset_fault,soldier_reset_fault}`, `alerts.types.{firmware_canary_trip,firmware_fault,firmware_reverted}`, `firmwares.index_title`, `gateways.show.config.firmware_version`, `navigation.items.firmware_ota`.

### 4.12 batch — uk транслітерує, lv/lt перекладають

Один ключ, `alerts.messages.gateway_weak_signal`: uk «Ризик втрати батчів», lv «Partiju zuduma risks», lt «Partijų praradimo rizika». **Питання до 👤:** узаконити «батч» як термін чи перевести на «партія» слідом за lv/lt.

### 4.13 transaction — lv/lt мають частково закритий, частково відкритий розкол

Сайтів лишилось два: `ui.action_badge.transitions.blockchain_tx` — «Darījums» / «Sandoris»; `alerts.messages.oracle_balance_low` — «Blokķēdes transakcijas» / «Blokų grandinės operacijos». Для lt аудит визнав «operacijos» там законним (операція, не правочин); для lv вердикту немає.

### 4.14 gateway (lt) — «šliuzas» і «vartai»

Аудит цього не називав. «vartai» — `alerts.messages.queen_ota_stuck`, сім ключів `alerts.messages.emergency_response_*` і `flash.actuators.gateway_{faulty,maintenance}`; решта — «šliuzas». «Vartai uždaryti» в `errors.api.unauthorized` і `flash.sessions.logout_success` — про ворота, не про шлюз. **Питання до 👤:** яка форма базова.

---

## 5. Терміни, яких немає в UI

Жодної форми жодною мовою; переклад НЕ придуманий.

- **downlink** — живе на firmware-стороні (`03_02`), не в Rails UI.
- **gas · hash · slash/slashing · growth points · ledger · NaaS · `SFC`** — були, знято разом з екранами грошового шляху й договору NaaS.
- **stake · backing asset · leaderboard** — не було й при першому зборі.
