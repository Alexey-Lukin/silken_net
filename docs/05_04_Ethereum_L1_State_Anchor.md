# 05_04: Ethereum L1 State Anchor (Щотижнева фіналізація)

## 🎯 Мета

Зафіксувати механізм щотижневої фіналізації стану SilkenNet в Ethereum L1 (mainnet-контракту ще немає — §10). Після зрізу W1 (⚖️ «П4 — W1», [`01_03 §4`](01_03_Node_Rulings)) якір — єдиний живий механізм модуля 05: мінту, гаманця й контрактів токена немає. Один раз на тиждень `EthereumAnchorWorker` обчислює 32-байтний SHA-256 `state_root` із глобального стану PostgreSQL та записує його в смарт-контракт `StateRootAnchor`. Після запису стан вважається криптографічно незмінним.

---

## ✅ Статус

- **Поточний TRL:** TRL 4 — присуд модуля 05 ([`00_03 §1`](00_03_TRL_Matrix_HIL_and_Beyond); ⚖️ founder 2026-12-04, «П4 — W1» Р3). Механізм імплементовано й покрито тестами (broadcast + confirmation-lifecycle → `:confirmed`/`:failed`/`:manual_review` + stuck-reconcile, [ARCH.66] §5.1), але свідчать про нього лише CI, Foundry і дублі RPC — за [`00_03 §4`](00_03_TRL_Matrix_HIL_and_Beyond) (c) це до TRL 4; підтверджених якорів нуль на всіх мережах, а після W4 (адмін без ключа) якір ще не розгортався. Подія 4 → 5 і хто її оголошує — [`00_03 §4.1`](00_03_TRL_Matrix_HIL_and_Beyond).
- **Цільовий TRL:** TRL 9 — ⚠️ **НЕ «deploy»**: mainnet-присутність із лімітом емісії та multi-sig настає вже на TRL 7-8; TRL 9 = доведена стабільна робота + зняття лімітів/DAO [⊕ 2026-12-03: DAO-половину знято зрізом W4 — нову подію 8→9 визначить founder разом із W1, [`00_03 §4.1`](00_03_TRL_Matrix_HIL_and_Beyond) ⊕] [⊕ 2026-12-04: присуджено — 8 → 9 визначимо на TRL 8, відступ від «разом із W1» (⚖️ «П4 — W1» Р3)] (⛔ не переписуй це на «TRL 9 = mainnet deploy»: та редакція суперечила корекції [`00_03 §4`](00_03_TRL_Matrix_HIL_and_Beyond), узгоджено 2026-08-22). Технічний маркер модуля лишається той самий: контракт на Ethereum Mainnet + перший щотижневий anchor підтверджено, per [`00_03`](00_03_TRL_Matrix_HIL_and_Beyond). Найближчий маркер — подія 4 → 5 (рядок вище).
- **Відкрите:** перший тестнет-якір після W4 (репетиція `script/DeployAnchor.s.sol` на Sepolia, новий якір слоту canopy), mainnet-деплой контракту → [`00_07`](00_07_Action_Plan_Tracker) DEPLOY-1; застосування W1 — DOC-T.131.

---

## 🔗 Cross-references

| Ресурс | Опис |
|--------|------|
| [`05_02` — Proof of Growth Pipeline](05_02_Proof_of_Growth_Pipeline) | Pipeline (джерело state даних) |
| [`05_05` — Slashing and Risk Policy](05_05_Slashing_and_Risk_Policy) | Дім чесності свідчення (жива сторінка, ⚖️ 2026-12-16): слешинг знято зрізом W2, clawback (§3.3) — зрізом W1; L2-ідея «дерево підписує корінь над власними записами» — §3.3 |
| [`00_07` — Action Plan Tracker](00_07_Action_Plan_Tracker) | **Відкрите** (SSOT): DEPLOY-1 (перший тестнет-якір після W4, mainnet-деплой) · DOC-T.131 (застосування W1) |

## 📑 Зміст

<!-- TOC:AUTO:START -->
- [Огляд](#-огляд)
- [Статус Імплементації](#-статус-імплементації)
- [1. Cron-Розклад (The Ethereum Seal)](#1-cron-розклад-the-ethereum-seal)
- [2. Sidekiq Worker](#2-sidekiq-worker)
- [3. Алгоритм Формування state_root](#3-алгоритм-формування-state_root)
- [4. Відправка L1 Транзакції](#4-відправка-l1-транзакції)
- [5. Обробка Помилок](#5-обробка-помилок)
- [5.1 Підтвердження та Reconcile](#51-підтвердження-та-reconcile-arch66)
- [6. Web3::RpcConnectionPool](#6-web3rpcconnectionpool)
- [7. RSpec Покриття](#7-rspec-покриття)
- [8. Місце в SilkenNet Pipeline](#8-місце-в-silkennet-pipeline)
- [9. Залежності](#9-залежності)
- [10. Конфігурація Production](#10-конфігурація-production)
- [11. Стоячі повноваження, аудит і компілятор](#11-стоячі-повноваження-аудит-і-компілятор)
- [Перспективи Розвитку L1 Якоріння](#-перспективи-розвитку-l1-якоріння)
<!-- TOC:AUTO:END -->

---

## 💡 Огляд

Ethereum L1 State Anchor — це **фінальна печатка** всього стану системи SilkenNet. Один раз на тиждень (щопонеділка о 03:00 UTC) `EthereumAnchorWorker` запускає `Ethereum::StateAnchorService`, який:

1. Збирає стан із PostgreSQL: кількість активних дерев + корінь голів УСІХ ланцюгів AuditLog [ARCH.122] + timestamp → leaf0; корінь = Merkle над [leaf0] + субкорені кластерів (грошових сум немає — [DOC-T.131])
2. Стискає його в 32-байтний SHA-256 хеш (`state_root`)
3. Записує `bytes32` хеш у смарт-контракт `StateRootAnchor` на **Ethereum L1** через Alchemy RPC (тестнет — Sepolia; mainnet — після деплою контракту, §10)

> **Архітектурний принцип:** Після запису в L1 стан SilkenNet вважається незмінним — будь-який аудитор може перевірити відповідність локальної бази даних зафіксованому хешу. Це перетворює SilkenNet із Web2-сервісу на криптографічно верифіковану систему.

---

## 📋 Статус Імплементації

🔑 **Колонка «Статус» судить НАШ КОД, а не чужий канал [ARCH.118]:** `✅ Real` — компонент написано й він не заглушка; це не «RPC Alchemy відповідає» і не «якір підтверджено» — підтверджених якорів поки немає на жодній мережі (§10). Досяжність провайдера — окремий вимір із власною датою, не статус рядка; так само `✅ Applied` — міграція є в дереві й у дампі схеми, а не «застосовано на живому слоті» (декларацію переписано під цю таблицю з розчиненої `05_01`, ⚖️ «П4 — крок 3» Р2, [`01_03 §4`](01_03_Node_Rulings); урок — скіл `ssot-maintenance` §Guard-craft #131).

| Компонент | Файл | Статус |
|-----------|------|--------|
| `EthereumAnchorWorker` | `app/workers/ethereum_anchor_worker.rb` | ✅ Real |
| `EthereumAnchorConfirmationWorker` [ARCH.66] | `app/workers/ethereum_anchor_confirmation_worker.rb` | ✅ Real |
| `StuckSentAnchorSweeperWorker` [ARCH.66] | `app/workers/stuck_sent_anchor_sweeper_worker.rb` | ✅ Real |
| `EthereumAnchorSamplerWorker` | `app/workers/ethereum_anchor_sampler_worker.rb` | ✅ Real |
| `Ethereum::StateAnchorService` | `app/services/ethereum/state_anchor_service.rb` | ✅ Real |
| `EthereumAnchor` | `app/models/ethereum_anchor.rb` | ✅ Real |
| Схема (base) | `db/structure.sql` — сквош-якір `db/migrate/20261006075239_init_consolidated.rb` | ✅ Applied |
| Міграція (DOC-T.131, П4 — розшивання: грошові суми з кореня знято, `root_version` = 1) | `db/migrate/20261128200000_remove_money_sums_from_ethereum_anchors.rb` | ✅ Applied |
| `Web3::RpcConnectionPool` | `app/services/web3/rpc_connection_pool.rb` | ✅ Real |
| `ApplicationWeb3Worker` | `app/workers/application_web3_worker.rb` | ✅ Real |
| Cron-розклад | `config/sidekiq.yml` | ✅ Сконфігуровано |
| RSpec (worker) | `spec/workers/ethereum_anchor_worker_spec.rb` | ✅ Покрито |
| RSpec (confirmation) [ARCH.66] | `spec/workers/ethereum_anchor_confirmation_worker_spec.rb` | ✅ Покрито |
| RSpec (sweeper) [ARCH.66] | `spec/workers/stuck_sent_anchor_sweeper_worker_spec.rb` | ✅ Покрито |
| RSpec (service) | `spec/services/ethereum/state_anchor_service_spec.rb` | ✅ Покрито |
| RSpec (model) | `spec/models/ethereum_anchor_spec.rb` | ✅ Покрито |
| `StateRootAnchor.sol` | `contracts/StateRootAnchor.sol` | ✅ Real |

---

## 1. Cron-Розклад (The Ethereum Seal)

**Файл:** `config/sidekiq.yml`

```yaml
:scheduler:
  :schedule:
    ethereum_state_anchor:
      cron: '0 3 * * 1'   # Щопонеділка о 03:00 UTC
      class: EthereumAnchorWorker
```

| Параметр | Значення | Обґрунтування |
|----------|----------|---------------|
| **Частота** | 1 раз на тиждень | Gas-ефективність: тільки 1 L1-транзакція на тиждень |
| **День** | Понеділок | Після завершення всіх нічних воркерів (DailyAggregation о 01:00, ClusterHealth о 02:00) |
| **Час** | 03:00 UTC | Гарантовано після `DailyAggregationWorker` (01:00) та `ClusterHealthCheckWorker` (02:00) |
| **Часовий пояс** | UTC | Всі Sidekiq cron задачі — UTC |

**Вікно виконання:** Між 03:00 і 04:00 UTC щопонеділка (з урахуванням Sidekiq backoff при помилках).

---

## 2. Sidekiq Worker

**Файл:** `app/workers/ethereum_anchor_worker.rb`

```ruby
class EthereumAnchorWorker
  include ApplicationWeb3Worker

  sidekiq_options queue: "web3_low", retry: 5

  def perform
    with_web3_error_handling("Ethereum", "L1 State Anchor") do
      Ethereum::StateAnchorService.new.anchor_to_l1!
    end
  rescue StandardError => e
    Rails.logger.error "🛑 [EthereumAnchor] L1 anchoring failed: #{e.message}"
    raise
  end
end
```

| Параметр | Значення | Пояснення |
|----------|----------|-----------|
| **Queue** | `web3_low` | Єдина web3-черга після W1 — некритичні, але важливі L1 операції |
| **Priority** | strict-порядок — дім `config/sidekiq.yml`; реєстр — [`04_02 §11`](04_02_Business_Logic_and_Services) | Дренажиться після всіх вищих черг: strict — послідовно згори вниз, не зважено |
| **Retry** | 5 | Дефолтний backoff Sidekiq (`count**4 + 15` + джитер): сумарна пауза між 5 повторами ≈ 7–10 хв, далі — Dead Queue (§5) |
| **Дедуплікація** | — | Черга не дедуплікує (⚖️ 2026-12-17, [`04_02 §11`](04_02_Business_Logic_and_Services) DOC-R.10): послідовне подвійне якорення стереже guard сервісу (S6.7, нижче), паралельне — лок прогону сервісу (§Double-Anchoring Guard) |
| **Mixin** | `ApplicationWeb3Worker` | уніфіковане error handling; RPC-лімітера немає (⚖️ 2026-12-17 — Enterprise не купуємо, [`04_02 §11`](04_02_Business_Logic_and_Services) DOC-R.10), лічильник помилок RPC знято (⚖️ 2026-12-13) |

**Захист від пропущених тижнів (S6.6):** ґейдж `silkennet_anchor_missed_weeks` каже, скількох тижневих печаток бракує на цю мить — повні тижні понад добу запасу від `created_at` останнього `:confirmed` (мить, коли стан знято, а не підтверджено), а доки жодного не підтверджено — від першого рядка з `nonce`, тобто від першої спроби broadcast; слот, де якір до неї не доходив (немає ключа, контракту чи газу), мовчить. Пише ґейдж `EthereumAnchorSamplerWorker` кожні 15 хв, читає `sn-alert-anchor-stalled`. Retroactive backfill неможливий (DB state вже змінився), тому після пропущених тижнів записується ПОТОЧНИЙ state root (catch-up). Виняток один — рядок, чия транзакція могла полетіти: його спершу дошлють і зʼясують долю (§5). ⊕ 2026-12-24: доти рахував лічильник у тілі цього воркера, і число в алерті брехало — шість спроб множили розрив на шість, а наступний тиждень додавав минулий удруге (один пропуск читався як 6, два — як 18).

**Захист від подвійного якорення (S6.7):** При timeout або IOError anchor залишається `pending` (не `failed`), щоб retry через `in_flight` guard знайшов існуючий anchor і відновив його замість створення нового state_root.

**`ApplicationWeb3Worker` надає:**
- `with_web3_error_handling(chain, resource)` — обгортка, що логує й перепіднімає помилки RPC (лічильник `RPC_ERRORS_TOTAL` знято ⚖️ founder 2026-12-13 — [`06_03 §2.8`](06_03_Prometheus_Observability))
- частоти RPC не обмежує — стеля, а не забута ланка: якір робить десятки RPC на годину (живий поллер — до двох на кожні 180 с), а Sidekiq Enterprise з його лімітером не купуємо (⚖️ 2026-12-17, [`04_02 §11`](04_02_Business_Logic_and_Services) DOC-R.10)
- Перехоплення: `HTTPX::TimeoutError`, `HTTPX::ConnectionError`, `Net::OpenTimeout`, `Net::ReadTimeout`, `Errno::ECONNREFUSED`, `Errno::ECONNRESET`, `IOError`

---

## 3. Алгоритм Формування state_root

**Файл:** `app/services/ethereum/state_anchor_service.rb`  
**Метод:** `Ethereum::StateAnchorService#generate_state_root`

### Формула

```
leaf0      = SHA256("#{active_tree_count}|#{chain_hash}|#{anchored_at.iso8601}")
state_root = MerkleTree.root([leaf0] + cluster-субкорені вікна)
```

> 🔴 **[DOC-T.131] Грошових сум у leaf0 немає** (⚖️ founder 2026-11-28, [`01_03 §4`](01_03_Node_Rulings) ⊕ «П4 — розшивання»): якір свідчить про дерева й ланцюги AuditLog, а не про емісію. Три грошові поля — бали гаманців, чинний SCC-supply ([ARCH.97]) і Σ SFC-мінтів ([E.53]) — знято на місці, у відкритому вікні нижче (`anchorCount = 0` на Sepolia й Amoy, переміряно 2026-11-28); інваріант шкали decimal-колонок і пастка E-нотації `BigDecimal#to_s` пішли разом із ними — decimal-полів у рядку більше немає.

де:

| Поле | Джерело | Тип | Приклад |
|------|---------|-----|---------|
| `active_tree_count` | `Tree.active.count` | Integer (кількість активних дерев у екосистемі; плата із заводу входить лише з реєстрацією біля дерева — ⚖️ 2026-12-25, [`04_01 §2`](04_01_Data_Models_and_Entities)) | `"4250"` |
| `chain_hash` | `EthereumAnchor.chain_heads_root(AuditLog.chain_heads)` — ⚖️ [ARCH.122, founder 2026-10-24] `MerkleTree.root` листів «`<organization_id\|NULL>`\|`<chain_hash>`» голів УСІХ ланцюгів (голова — останній за `id` у межах організації, як у писачів; NULL першим, далі за id). Доти — голова ГЛОБАЛЬНО останнього рядка, тож якір запечатував ланцюг лише організації, що писала останньою. Самі голови їдуть у `aggregate`-клітинці `subtree_roots` (`chain_heads`), тож корінь перевіряється з якоря | String (64 hex) або `"GENESIS"`, якщо AuditLog порожній | `"a3f8c2..."` |
| `anchored_at` | `Time.current.utc` | UTC DateTime (зберігається в `EthereumAnchor.anchored_at`) | `2026-03-23T03:00:01Z` |

### Покроковий алгоритм

Код — `Ethereum::StateAnchorService#generate_state_root`; копії методу тут свідомо немає (вона протухала б від кожної правки сервісу). Спершу, поза транзакцією, звіряють журнал аудиту: `AuditLog.broken_chains` перераховує кожен ланцюг і шукає в журналі голови, які запечатали ВСІ підтверджені якорі, — підроблену голову наступна печатка взяла б за нову базу. Самі голови лежать у тій самій базі, тож першим судять корінь їхнього якоря (`verify_state_root`; оригінал — в L1): переписані разом із журналом, вони його вже не дають. Порвано — повідомлення в Sentry з ланцюгом і рядками, окреме на кожен новий розрив, а печатка йде далі: один зіпсований рядок не сміє позбавити її всю телеметрію. Звіряють лише перед НОВИМ коренем: дослана чи відкладена печатка її не повторює. Далі кроки, усе в одній транзакції `REPEATABLE READ` (лічильник дерев, голови ланцюгів і листя телеметрії бачать один знімок):
1. `active_tree_count = Tree.active.count` ([E.54]).
2. `chain_hash = EthereumAnchor.chain_heads_root(AuditLog.chain_heads)` ([ARCH.122]).
3. `anchored_at = Time.current.utc`.
4. `leaf0 = SHA256(EthereumAnchor.aggregate_payload(...))` — One-Home рядка, спільний із `verify_state_root`.
5. `state_root = MerkleTree.root([leaf0] + субкорені кластерів вікна (window_from, window_to])` — механіка вікна й листя — §Merkle нижче.
6. Компоненти (`state_root`, три поля leaf0, межі вікна, `leaf_count`, `subtree_roots`, `root_version: 1`) зберігаються в `EthereumAnchor` для незалежної верифікації (BLOCKER-6).

### Приклад payload та результату

**Приклад ВІДТВОРЮВАНИЙ** — це його призначення, а не оздоба: скопіюй рядок `Payload` і візьми від нього SHA-256, отримаєш рівно `Result`. Значення взяті з колонки «Приклад» таблиці полів вище.

```
Payload (leaf0):  "4250|a3f8c2d1e4b7f9a0c2e5d8b1f4a7e0d3c6b9e2a5f8c1d4e7b0a3f6c9d2e5b8f4|2026-03-23T03:00:01Z"
Result  (leaf0):  "3c4781cfd646a79ed06e57646c2f681ef6f86abb49c4a1d6fd93123f96c210a8"  (64 hex chars = 32 bytes)
```

### Що включено / що відсутнє

| Включено ✅ | Відсутнє ⚠️ |
|------------|------------|
| Кількість активних дерев [E.54] — leaf0 | Lorenz Z-value статистика (агрегатна) |
| Корінь голів усіх ланцюгів AuditLog [ARCH.122] — leaf0 | Грошові суми (бали гаманців, SCC/SFC supply) — знято [DOC-T.131] |
| Timestamp виконання (збережений в БД) — leaf0 | |
| **Per-record телеметрія-листя вікна** (cluster-субкорені; leaf = `Mrv::TelemetryLeaf`) [ARCH.12 Фаза 1а] | |
| `REPEATABLE READ` snapshot isolation | |

> **Примітка [ARCH.12 Фаза 1а, 2026-07-19]:** Агрегат-формула вище тепер = **`leaf0`** Merkle-дерева, а `state_root = MerkleTree.root([leaf0] + cluster-субкорені)` (`root_version: 1`; One-Home рядка-формули = `EthereumAnchor.aggregate_payload` — юзають і generate, і verify). Legacy flat-гілку (`root_version: 0`) знято разом із грошовими колонками [DOC-T.131] — рядків v0 не було. Незалежна верифікація: `EthereumAnchor#verify_state_root` звіряє leaf0 зі збережених колонок І перераховує корінь зі збережених `subtree_roots` (самодостатньо O(#кластерів), переживає ретеншн). ⊕ [ARCH.122, ⚖️ founder 2026-10-24] v1 ще й перераховує корінь голів зі збережених `chain_heads` і звіряє його з `chain_hash`; v1 без голів — `false`. Формулу перевизначено НА МІСЦІ, без `root_version: 2`: підтверджених якорів у мережах не було (`anchorCount = 0` на Sepolia й Amoy, прецедент E.53/E.54), а друга версія у верифікаторі була б кодом без жодного рядка. Lineage-бандл несе `audit_chain_seals` — шлях від голови ланцюга своєї організації до цього кореня, рядок агрегату й tier2-шлях `leaf0 → state_root` (ці двоє їдуть і там, де ланцюга організації ще не було: у рядку запечатано дату якоря, і верифікатор звіряє з нею `anchored_at`), а верифікатор вимагає печатку на кожен якір, на який спираються листи; найслабша ланка — голова засвідчує ланцюг лише до мітки якоря, тож запис після неї чекає наступного тижня. Механіка вікна/листя — §Merkle нижче.
>
> 🔴 **ПОПРАВКА [ARCH.97]: тут стояло «верифікуються старою формулою НАЗАВЖДИ», і це звужено.** `root_version` версіонує **структуру** commitment'а (flat ⊥ Merkle), а не заморожує СКЛАД полів: гілки читали один `aggregate_payload` (flat-гілку знято [DOC-T.131]), тож зміна складу міняла обидві. Формулу вже змінювали на місці — E.53/E.54 (3→5 полів), [ARCH.97] (5→6) і [DOC-T.131] (6→3, грошові суми знято, 2026-11-28), — і це легально рівно **до першого підтвердженого якоря**: продовий письменник один і завжди ставить `root_version: 1`, рядків у БД нуль, контракт на mainnet не задеплоєно ([`SEC.1`](00_07_Action_Plan_Tracker); ⊕ з 2026-12-04 SEC.1 — в архіві зрізу W1, деплой якоря веде DEPLOY-1 · ARCH.66), а на Sepolia й Amoy `anchorCount = 0` (ARCH.122, 2026-10-24), тож обіцянка «назавжди» квантифікувалась по ПОРОЖНІЙ множині. **Після першого confirmed-якоря склад полів заморожується, і будь-яке розширення вимагає нової версії кореня** — разом із двома хардкодженими фільтрами `root_version: 1` (window-chaining в `StateAnchorService`, `#confirmed_anchors` у `Mrv::LineageReportService`), які інакше зроблять v2-якорі невидимими для lineage-бандлів.

---

## 4. Відправка L1 Транзакції

**Файл:** `app/services/ethereum/state_anchor_service.rb`  
**Метод:** `Ethereum::StateAnchorService#anchor_to_l1!`

### Повний флоу

```
pg_try_advisory_lock(RUN_LOCK_KEY)   # [ARCH.66] лок прогону; не взяв → raise RunInProgress (ретрай Sidekiq)
       │ знімається в ensure після broadcast — §Double-Anchoring Guard
       ▼
EthereumAnchor.in_flight   # :sent → return його · :pending → resume (той самий state_root і nonce)
       │ немає in-flight
       ▼
lastAnchorTime()   # eth_call [ARCH.66]: менш ніж 6 діб тому → ні рядка, ні TX, спроба на +6 діб (§5) → return nil
       │ контракт корінь прийме
       ▼
generate_state_root()  →  { state_root, active_tree_count, chain_hash, anchored_at, window_from, window_to, leaf_count, subtree_roots, root_version }
       │
       ▼
EthereumAnchor.create!(state_root:, active_tree_count:, chain_hash:, anchored_at:, window_from:, window_to:, leaf_count:, subtree_roots:, root_version:, status: :pending)
       │ Crash recovery: запис існує до TX (якщо процес впаде — запис залишиться в :pending)
       │
       ▼
Web3::RpcConnectionPool.client_for("ALCHEMY_ETHEREUM_RPC_URL")
       │ Thread-cached Eth::Client → Alchemy Ethereum Mainnet HTTPS endpoint
       │
       ▼
signer = Web3::OracleSigner.for(:anchor)   # LocalEnvSigner над ETHEREUM_ANCHOR_PRIVATE_KEY
       │
       ▼
balance = client.get_balance(signer.address)
       │ balance < min_balance_wei (oracle_min_balance_eth, дефолт 0.01 ETH)?
       │   → anchor.update!(status: :failed) + raise   # resume з nonce — лише raise, рядок лишається :pending
       │
       ▼
Eth::Contract.from_abi(name: "StateRootAnchor", address: ETHEREUM_ANCHOR_CONTRACT, abi: ANCHOR_ABI)
       │ ABI: storeStateRoot(bytes32 root) nonpayable
       │
       ▼
root_bytes = "0x#{state_root}"   # 64-char hex → 0x-prefixed bytes32
       │
       ▼
# fee вже НА клієнті: Web3::FeePolicy наклала його при НАРОДЖЕННІ
# (RpcConnectionPool#build_client) і перенакладає перед підписом
# (KeySigner#transact) — обидва рази ТІ САМІ числа з ENV (↓), бо
# запінена мережа виміру не питає взагалі  [ARCH.62]
       │
signer.transact(client, contract, "storeStateRoot", root_bytes,
                nonce: anchor.nonce, legacy: false,
                gas_limit: DEFAULT_GAS_LIMIT)          # 900_000 (ENV-overridable)
       │ гард підписанта (резерв газу, стеля fee) відмовив ДО підпису?
       │   → те саме, що на балансі: nonce дав цей прогін — :failed + raise, давніший — лише raise
       │ вузол не взяв ПЕРШОЇ відправки рядка (ціна, газ, зайнятий nonce)?   → те саме: :failed + raise (§5)
       ▼
anchor.update!(status: :sent, tx_hash:)
       │
       ▼
EthereumAnchorConfirmationWorker.perform_in(30.seconds, anchor.id)   # [ARCH.66] довершити lifecycle
       │
       ▼
Rails.logger.info "⚓ [Ethereum L1] State Root anchored: #{state_root} → TX: #{tx_hash}"
       │
       ▼
return anchor   # EthereumAnchor (:sent → поллер доведе до :confirmed/:failed/:manual_review)
```

### ENV-змінні

| Змінна | Призначення | Default |
|--------|-------------|---------|
| `ALCHEMY_ETHEREUM_RPC_URL` | Alchemy Ethereum Mainnet HTTPS endpoint | — (required) |
| `ETHEREUM_ANCHOR_PRIVATE_KEY` | Secp256k1 приватний ключ oracle-гаманця | — (required) |
| `ETHEREUM_ANCHOR_CONTRACT` | Адреса `StateRootAnchor` контракту на Mainnet | — (required) |
| `ETHEREUM_MAX_FEE_GWEI` | Gas fee cap (Gwei) — читає `Web3::FeePolicy`, не цей сервіс [ARCH.62]; обидва слоти пінять її в маніфесті (⚖️ ↓ «Газ») | `10` |
| `ETHEREUM_PRIORITY_FEE_GWEI` | Validator tip (Gwei) — там само | `2` |
| `ETHEREUM_GAS_LIMIT` | Gas limit для `storeStateRoot` — за виміром першого запису (↓ «Газ») | `900_000` |

> ⚠️ **Безпека:** `ETHEREUM_ANCHOR_PRIVATE_KEY` ніколи не повинен потрапляти в Git. Шлях один — deploy-ENV: `Web3::OracleSigner` читає його `ENV.fetch` без credentials-гілки, а образ і не несе `credentials.yml.enc` (SEC.22, [`06_04 §5.7`](06_04_Secrets_Checklist)).

🔴 **Дві fee-змінні діють через АТРИБУТИ клієнта, а не через kwargʼи `transact` — і доти вони не діяли взагалі [SEC.17, 2026-08-27].** `Eth::Client#transact` (eth 0.5.17) читає рівно `tx_value/gas_limit/address/legacy/sender_key/nonce`; обидва fee-kwargʼи він **ігнорує мовчки**, беручи значення з атрибутів клієнта. Ми ж їх сумлінно рахували з ENV і передавали в порожнечу, тож на дроті стояли gem-дефолти `Tx::DEFAULT_GAS_PRICE` = **42.69 Gwei** / `DEFAULT_PRIORITY_FEE` = **1.01 Gwei** — тобто НИЖЧІ за тодішні наші 100/2. **Наслідок операційний:** на завантаженому L1 (base fee > 42.69) якір не майнився б узагалі й осідав у `:sent`-лімбі [ARCH.66], а `ETHEREUM_MAX_FEE_GWEI` — важіль, яким його розчищають, — не робив НІЧОГО. 🔴 **[ARCH.62, 2026-08-28] Дім fee один на все дерево** — `Web3::FeePolicy`, яка накладається на МІСЦІ НАРОДЖЕННЯ клієнта (`Web3::RpcConnectionPool#build_client`), тобто ДО того, як його візьме будь-який споживач; мережа деривується статично з `rpc_url_env_key`, тож ні `chain_id`, ні зайвого RPC для цього не треба. `Ethereum::StateAnchorService` fee більше не присвоює й констант `DEFAULT_MAX_FEE_GWEI`/`DEFAULT_PRIORITY_FEE_GWEI` не має — у ньому лишився самий `DEFAULT_GAS_LIMIT`, бо gas-limit є властивістю ЦЬОГО виклику, а не мережі. ⚠️ **Підстава винести fee у `FeePolicy` ширша за L1:** до [ARCH.62] присвоєння в усьому `app/` існувало РІВНО ОДНЕ — у `StateAnchorService`, — а кожен Polygon/Celo-transact money-path їхав на тих самих gem-дефолтах 42.69/1.01 Gwei. Числа для Polygon/Celo дефолту в коді НЕ мають свідомо, і ⚖️ про них **ратифіковано 2026-09-05 присудом «ЖОДНОГО»**: вимір на живих нодах показав, що форми мереж інверсні (Amoy — чайова домінує, Celo — база), тож спільної константи не існує в принципі, а будь-яка, обрана сьогодні, хибна за тиждень. Тому Polygon і Celo питають ціну в мережі, а ENV лишається важелем ОПЕРАТОРА — явним піном, що бʼє вимір, а не способом задати норму. ⚠️ **Для L1 це нічого не змінює й не змінить:** `ETHEREUM_*_FEE_GWEI` мають дефолти в самому `ENV.fetch`, тобто якір завжди на запіненій гілці — виміру він не дістає ані при народженні клієнта, ані при освіженні перед підписом. ⊕ Дзеркало для мультипровайдерного шляху — `Web3::ResilientClient` тримає fee-політику ВЛАСНИМИ методами й накладає її на кожного клієнта каскаду, включно з перествореними після збою; через `method_missing` присвоєння дійшло б лише до першого провайдера й зникало б на першому ж `record_failure`. [⊕ 2026-12-16: зрізом W1 знято і каскад `Web3::ResilientClient`, і гілку виміру Polygon (Celo — W5): `Web3::FeePolicy` знає лише `:ethereum` — речення про Polygon/Celo-вимір і про каскад — запис (прочитання машини; текст присуду не переписано).]

### Smart Contract ABI (в константі `ANCHOR_ABI`)

```json
[
  {
    "inputs": [
      { "internalType": "bytes32", "name": "root", "type": "bytes32" }
    ],
    "name": "storeStateRoot",
    "outputs": [],
    "stateMutability": "nonpayable",
    "type": "function"
  },
  {
    "inputs": [],
    "name": "lastAnchorTime",
    "outputs": [
      { "internalType": "uint256", "name": "", "type": "uint256" }
    ],
    "stateMutability": "view",
    "type": "function"
  }
]
```

**Тип транзакції:** EIP-1559 (`legacy: false`)  
**Метод контракту:** `storeStateRoot(bytes32 root)` — nonpayable  
**View методи:** `lastAnchorTime()` — перед кожним новим коренем (§5) · `rootTimestamps(bytes32 root)` — час блока, у який корінь ліг; 0 — кореня немає (його звіряє аудитор бандла) · `getRootAtIndex(uint256 index)` — повертає (root, timestamp) для ISO 14064 / Verra VCS compliance  
**Газ:** `DEFAULT_GAS_LIMIT = 900_000` — за першим записом, таблиця нижче
**Мінімальний інтервал:** `MIN_ANCHOR_INTERVAL = 6 days` — захист від спаму при компрометованому oracle; дзеркало — `EthereumAnchor::MIN_ANCHOR_INTERVAL` (межа `in_flight`, §5), рівність тримає спека моделі
**Час:** незалежний лише час блока — `rootTimestamps(root)`, від реального відходить до ~12 секунд (Ethereum PoS). `EthereumAnchor.anchored_at` — наш годинник у мить, коли знято стан: заява видавця, хоч і запечатана в корені, тож звіт назовні спирається на блок, а `anchored_at` з ним звіряють.

**Газ `storeStateRoot` — виміряно 2026-12-24** (`eth_estimateGas`; mainnet — той самий байткод через override стану). Виклик пише шість слотів: перший запис — усі нові, далі чотири оновлення і два нові. Ліміт беруть за ПЕРШИМ записом за дорожчими правилами: доки він не ліг, кожна спроба знову перша, а Glamsterdam прийде й на mainnet.

| Правила | Перший запис | Наступні |
|---------|--------------|----------|
| Sepolia — Glamsterdam з 2026-10-06 (EIP-8037: новий слот ≈ 110 тис. газу, від ліміту блока не залежить) | 687 620 | 292 832 |
| Ethereum mainnet — чинні (новий слот ≈ 22 тис.); 2027-01-26 їх замінить Glamsterdam (реліз go-ethereum v1.17.12) | 160 443 | 91 771 |

🔴 **[ARCH.66] Доти ліміт стояв 100 000 на здогаді «~50k, 2 SSTORE», і обидва перші якорі canopy відкотились `out of gas`** (Sepolia, `gasUsed = gasLimit`, `status 0x0`): 2026-09-07 `0x81fe8794a14abe8f62806e8f61591152e4436ad4ef41b9e7956da8888779c799` і 2026-09-14 `0xc9b29dbe3281e7ae0c96b767417dfedbdc43f31c9a6210c465607f705eaede81`. Зайвий ліміт газу не коштує, але на гаманці мусить лежати резерв `ліміт × ETHEREUM_MAX_FEE_GWEI` (`Web3::KeySigner#assert_gas_reserve!`): за стелі 10 Gwei — 0.009 ETH, під операторським порогом 0.01, тож алерт балансу говорить раніше, ніж якір стане (поки в пулі одна наша транзакція — ⚖️ нижче).

⚖️ **Стеля ціни газу — 10 Gwei: делеговано founder-ом 2026-12-25 («вирішуй»).** *Рішення:* найвища ціна, яку згодні платити за газ печатки, — удесятеро нижча за попередню, як уже стояло на canopy: `ETHEREUM_MAX_FEE_GWEI: "10"` у `config/deploy.yml` і той самий дефолт у `Web3::FeePolicy`. Дефолтом жоден слот не живе, лише локальний запуск і процес без змінної: старий вимагав би там тих самих 0.09 ETH, а anvil і Sepolia десятьох Gwei вистачає. *Підстава:* платимо ціну мережі, а стеля лише замикає резерв — 0.009 ETH замість 0.09; на гаманці тепер досить порога, 0.01 ETH (≈ 16 $ проти ≈ 140 $, курс того дня), поки в пулі лише одна наша транзакція. За рік понеділків (виміряно до подання, 53 із 53) мережа в годину печатки до 10 Gwei не дійшла, найбільше — 6.34. *Ціна:* поки мережа дорожча за стелю, печатки немає: вузол або відмовляє, або бере транзакцію в пул, і вона лежить там, доки мережа не здешевшає чи пул її не витіснить, а рядок за ≈ 3 год поллер віддає людині в `:manual_review` (§5.1). 🔴 Тож другий дорогий понеділок поспіль дорожчий за перший: `in_flight` такого рядка не бачить, і новий корінь стає за старим у чергу під наступним `nonce`. Здешевшає мережа — ляже найстаріший, решта відкотиться на `MIN_ANCHOR_INTERVAL`: газ і ще тиждень без поточного стану. А резерв geth рахує за всю чергу (`core/txpool/validation.go`, v1.17.12): друга транзакція вимагає вже 0.018 ETH, і на меншому вузол каже «insufficient funds», хоч гард підписанта, алерт балансу й `rake treasury:balances` зелені. Тому такий рядок розклинюють до понеділка (§5.1); код нового кореня сам не спиняє — [`00_07`](00_07_Action_Plan_Tracker) ARCH.66. У січні–липні 2023-го дорожчими були всі 20 виміряних понеділків. Підняти стелю — один рядок маніфесту, але з нею росте й резерв, тож водночас доливають гаманець. *Найслабше:* Glamsterdam змінить правила мережі (дата — у таблиці вище; переміряти після неї — [`00_07`](00_07_Action_Plan_Tracker) ARCH.66), і спокійний рік може не повторитись.

---

## 5. Обробка Помилок

```ruby
rescue Net::OpenTimeout, Net::ReadTimeout, HTTPX::TimeoutError => e
  # [S6.7] НЕ маркуємо :failed — TX може бути в мемпулі; лишаємо :pending, щоб in_flight
  # guard відновив цей anchor на retry (а не згенерував новий state_root = double-anchor).
  anchor&.update!(error_message: "Timeout (TX may be in-flight): #{e.message.truncate(450)}") if anchor&.persisted?
  raise "Ethereum L1 Timeout: #{e.message}"

# (гілка Eth::Client::RpcError — :failed на відмові першої відправки, ескалація resume у :manual_review — стоїть між ними: RpcError < IOError)

rescue Web3::NodeAnswer::Transport => e   # [INF.22] транспорт судить Web3::NodeAnswer.transport?
  anchor&.update!(error_message: "Connection error (TX may be in-flight): #{e.message.truncate(450)}") if anchor&.persisted?
  raise "Ethereum L1 Connection Error: #{e.message}"
```

| Помилка | Джерело | Дія |
|---------|---------|-----|
| Insufficient balance | `balance < MIN_ANCHOR_BALANCE_WEI` | `nonce` ще немає — `anchor.update!(status: :failed)` + raise → retry; `nonce` персистовано (resume) — **keep `:pending`** + raise: транзакція могла лягти й сама опустити баланс [ARCH.66], долю зʼясує повтор на тому самому `nonce` після поповнення |
| `Web3::KeySigner::InsufficientGasReserve` · `NonPositiveFeeCap` | Гард підписанта ДО підпису: баланс нижчий за `ліміт × стеля fee` (§4) або стеля fee ≤ 0 | Те саме правило [ARCH.66, 2026-12-24]: `nonce` дав цей самий прогін — `:failed` + raise, бо нічого не транслювалось (доти рядок лишався `:pending`, і після тижнів без резерву першим ліг би стан найпершого понеділка); `nonce` з давнішого прогону — **keep `:pending`** + raise |
| `Eth::Client::RpcError`, якою вузол відмовив ПЕРШІЙ відправці рядка (`Web3::NodeAnswer.first_send_refused?`), · `Eth::Tx::ParameterError` | Ціна (чайова вища за стелю, стеля нижча за base fee, чайова нижча за мінімум вузла, пул повний), газ, кошти, підпис; слот `nonce` уже зайнято — вузол віддав застарілий `nonce`. Гем не зібрав транзакції: `ETHEREUM_GAS_LIMIT=900k` читається як 900 | Те саме правило [ARCH.66, 2026-12-24]: кадру не взято чи не зібрано — `:failed` з причиною + raise, а ретрай бере поточний стан і свіжий `nonce` (доти рядок лишався `:pending`, і після ремонту першим ліг би стан найпершого понеділка; на зайнятому `nonce` — хибне «tx_hash втрачено» і зелена джоба). Відповідь, якої множина не знає, — **keep `:pending`**: шлюз, що вже переслав кадр, теж відповідає помилкою. ⚠️ Стеля: відповідь каже про останню відправку, а шлюз міг переслати кадр двічі. Якщо перша вже в блоці, geth каже «nonce too low» про НАШУ ж tx (з пулу вона вже вийшла), і `:failed` дістає рядок, чий корінь на L1. Другого кореня контракт не прийме, листя тижня накриє наступна печатка, а чи ліг цей корінь, скаже `rootTimestamps(0x<корінь>)` — його несе `error_message` |
| `Net::OpenTimeout` | RPC endpoint недоступний | **keep `:pending`** (S6.7 — TX може бути в мемпулі) + raise → retry відновить |
| `Net::ReadTimeout` | Відповідь від Alchemy перевищила таймаут | **keep `:pending`** (S6.7) + raise → retry відновить |
| `HTTPX::TimeoutError` | Таймаут HTTP-клієнта пулу | **keep `:pending`** (S6.7) + raise → retry відновить |
| Транспорт за `Web3::NodeAnswer.transport?` — `IOError`, сирі `Errno::*` · `SocketError` · TLS · помилки гема http-2, класи HTTPX (обрив фази зʼєднання, DNS) | TCP розірвано, DNS, TLS, закритий h2 — HTTPX віддає їх через шов `Web3::RpcConnectionPool::TransportErrors` (гем ховав обрив у `NoMethodError`, [`00_07`](00_07_Action_Plan_Tracker) INF.22) | **keep `:pending`** (S6.7) + raise → retry відновить; `HTTPX::HTTPError` — відповідь зі статусом, не транспорт |
| `KeyError` | `ENV.fetch(...)` якщо не встановлено | raise → 5 повторів (ENV сам не з'явиться) → Dead Queue. Без RPC чи адреси контракту рядка не буде взагалі — їх питає вже читання `lastAnchorTime`; без ключа рядок лишається `:pending` без `nonce`: до 6 діб його відновить будь-який запуск, а наступний понеділок печатає вже поточний стан |
| `lastAnchorTime` не прочитано або порожній | RPC-збій · за адресою немає контракту | raise → ретрай; рядка ще немає. Порожня відповідь — теж відмова: нуль замість неї читався б «ще не якорились», і корінь пішов би в порожнечу |

> **Важливо:** Після вичерпання 5 retry-спроб Sidekiq переміщує задачу в Dead Queue. Що зробить наступний понеділок із рядком, що лишився в `:pending`, вирішує `nonce` [ARCH.66, 2026-12-24]. **`nonce` є** — транзакція могла полетіти: прогін дошле той самий `state_root` на тому самому `nonce`, хай якої давнини; якщо вузол відповів `nonce too low` (стара таки лягла), рядок іде людині в `:manual_review`, а корінь цього тижня шле той самий прогін (§5.1). **`nonce` немає** — нічого не транслювалось: прогін печатає поточний стан, а старий рядок лишається `:pending` лише слідом спроби, його вже не дошлють. **Пропущений тиждень не буде перезаписано**.

### Double-Anchoring Guard

**Проблема:** Якщо `client.transact()` відправив TX в мемпул Ethereum, але відповідь не дійшла (timeout), позначати anchor `:failed` не можна: retry згенерував би новий `state_root` і другу TX із сусіднім nonce, яку контракт ревертнув би (`MIN_ANCHOR_INTERVAL`), — газ і хибний `:failed`. Тому рядок лишається `:pending` (S6.7).

**Рішення:** `anchor_to_l1!` перед генерацією нового `state_root` перевіряє `EthereumAnchor.in_flight`. Межа віку — `MIN_ANCHOR_INTERVAL` контракту (6 діб), і не обмежує вона лише `:pending` із `nonce`: його транзакція могла полетіти. `:pending` без `nonce` не транслювався ніколи, тож за межею це просто застарілий стан; `:sent` рахує вік від трансляції (`updated_at`), бо дослана сьогодні печатка створена ще минулого понеділка. ⊕ 2026-12-24 [ARCH.66]: доти межа дорівнювала періоду крона — чи побачить понеділок свій минулий рядок, вирішували секунди черги.

| In-flight статус | Поведінка |
|-----------------|-----------|
| `:sent` | TX може бути в мемпулі — **повертає існуючий anchor без нової TX** |
| `:pending` | Anchor створено, але TX не відправлена (crash recovery) — **перевикористовує існуючий anchor** і відправляє TX з його `state_root`; якщо стара TX уже лягла — ↓ §5.1 nonce-persist |
| Немає in-flight | Стандартний флоу: `lastAnchorTime()` ↓ → `generate_state_root()` → `EthereumAnchor.create!` → `client.transact()` |

**Пізня печатка [ARCH.66, 2026-12-24].** `in_flight` не бачить `:confirmed` і `:manual_review`, а контракт рахує свої 6 діб від миті, коли останній корінь ЛІГ. Тож печатка, що лягла пізніше за 03:00 вівторка (газ, поповнення посеред тижня, gas-bump оператора), робила наступний понеділок певним відкотом: газ і тиждень без кореня, бо джоба на `:sent` уже зелена. Тепер перед новим коренем сервіс читає `lastAnchorTime`: ще зарано — ні рядка, ні транзакції, а `EthereumAnchorWorker` ставиться на `lastAnchorTime + 6 діб + 10 хв`; розклад вертається на понеділок сам, на добу за тиждень: після вівторка — за дві печатки, після четверга — за чотири, після неділі — за сім; зсунутий лише день, бо печатку має кожен тиждень. Якщо на L1 уже печатка ЦЬОГО тижня (повторний ручний запуск), наступну лишено крону. База цього не порахує: миті майнінгу вона не зберігає. ⚠️ Стеля: вузол, що відстав і щойно влитого блоку ще не бачить, поверне стару мить — тоді той самий один відкіт.

**Паралельний прогін [ARCH.66, 2026-12-17].** Таблиця вище стереже ПОСЛІДОВНИЙ перезапуск: `in_flight` читається без локу, тож два одночасні прогони (ручний enqueue поверх крона — при concurrency 15 потоки одного процесу; або джоб вмираючого прогону, який Sidekiq на жорсткому вимкненні повертає в Redis ДО того, як вбити потік, а у вікні rolling-деплою підхоплює новий контейнер) створювали два `:pending` з різними коренями. Сусідні nonce дають реверт другого кореня (`MIN_ANCHOR_INTERVAL`) — газ і `:failed`; той самий nonce обходиться без цього: програвший дістає відмову на першій відправці («replacement underpriced»), `:failed`, і ретрай знаходить рядок переможця. Тому `anchor_to_l1!` спершу бере сесійний advisory-лок Postgres (`StateAnchorService::RUN_LOCK_KEY`, неблокувальний try): не взяв — кидає `RunInProgress`, нічого не записавши (ретрай через ≈ 15 с знайде лок вільним, а guard відновить чи пропустить; тихий `nil` тут хибний — власником буває вмираючий прогін, і Sidekiq записав би тиждень без якоря як успіх); взяв — тримає його через перевірку, запис наміру й broadcast і знімає в `ensure`. Сесійний, а не транзакційний, бо намір комітиться ДО broadcast, а `generate_state_root` відкриває власну REPEATABLE READ транзакцію. TTL немає: лок живе, доки жива сесія-власник; коли вмирає процес, Postgres знімає лок одразу, а після краху VM чи напіввідкритого TCP — за півтори хвилини: строк keepalive лок ставить сам (`SessionAdvisoryLock`, спільний із прошивальним столом; дефолт ОС — години). Прозорий reconnect посеред прогону лишив би його без лока мовчки, тож перед рядком і перед broadcast лок перевіряють (`#verify!`). Подвійного ТІКУ крона немає за побудовою: `sidekiq-scheduler` реєструє кожен тік у Redis один раз на всі процеси (зокрема старий і новий контейнер у вікні rolling-деплою) — це про тіки, не про дублі джоба. Піни — `spec/services/ethereum/state_anchor_service_spec.rb` (лок тримає друга справжня сесія; кожна з мутацій — без перевірки · `nil` замість винятку · зняття до broadcast · без `ensure` · без `rescue` у знятті — червона на своєму прикладі). ⚠️ Стеля: прозорий reconnect ActiveRecord посеред прогону лишив би живий потік без лока; слід — `false` від unlock, який сервіс логує.

---

## 5.1 Підтвердження та Reconcile [ARCH.66]

**Проблема (до ARCH.66):** `anchor_to_l1!` ставив `:sent` і зупинявся — жоден воркер не опитував receipt, тож anchor **ніколи не досягав `:confirmed`**. Scopes `successful`/`latest_confirmed` вічно порожні; `block_number`/`gas_used` не заповнювались; double-anchor guard (`in_flight` = pending/sent AND `created_at > 1.week.ago`) деградував до 1-тижневого таймера — завислий `:sent` після 7 днів випадав із guard, і якщо старий tx колись приземлявся → ризик подвійного state_root.

**Рішення** — поллер + backstop-cron з L1-специфікою:

### `EthereumAnchorConfirmationWorker(anchor_id)`

Enqueue'иться `perform_in(30.seconds, anchor.id)` одразу після `update!(status: :sent)`. Опитує `eth_get_transaction_receipt` → `Web3::EvmReceiptClassifier`:

| Класифікація | Дія |
|--------------|-----|
| `:confirmed` | **reorg-depth gate** (нижче) → `anchor.confirm!(block_number, gas_used)` |
| `:reverted` | `anchor.mark_failed!` + `silkennet_ethereum_anchor_reverted_total` |
| `:pending` | `raise` → Sidekiq retry (ще в мемпулі) |

- **Черга/retry:** `web3_low`, фіксований `sidekiq_retry_in { 180 }` плюс джитер самого Sidekiq (до 10 с × номер повтору) × `retry: 39` ≈ 3-год горизонт, у найгіршому разі трохи понад 4 — нижче за 6-год поріг свіпера ↓ (НЕ exponential — стеля fee може стопорити включення на години; 15–20-хв горизонт дав би хибну ескалацію).
- **Reorg-depth gate:** «фінальна печатка» не confirm'иться на першому receipt. Чекає `latest_block − receipt.blockNumber >= ETHEREUM_ANCHOR_MIN_CONFIRMATIONS` (default **64** ≈ 2 епохи post-Merge finality; ENV-tunable, `0`=off для dev/testnet). Недостатньо глибоко → на нормальному поллі `raise` (чекати), на фінальному re-check → `escalate` (retries вичерпано, людська звірка) — **gate діє І на final**, «печатка» не осідає на sub-finality блоці (slow-inclusion міг замайнити tx в останні хвилини на глибині < 64).
- **Exhausted** (~3год поллінгу вичерпано) → **фінальний receipt re-check** (tx міг замайнитись в останній ретрай — сліпий escalate записав би підтверджений-on-chain anchor у `:manual_review` назавжди): `:confirmed`+finalized→`confirm!`, `:reverted`→`mark_failed!`, а `:pending`/shallow/anomalous-no-block→`escalate_to_review!` (`:manual_review`, людська звірка на etherscan). RPC-глюк під час re-check → `rescue`→escalate (не `:sent`-limbo). **НІКОЛИ blind re-broadcast** (поллер лише читає receipt; розштовхування застряглого = операторський same-nonce gas-bump — nonce персиститься перед broadcast, ↓ §nonce-persist). `:manual_review` виходить з `in_flight` → наступний тижневий seal не блокується. ⚠️ Але поки стара транзакція ще в пулі, він стане за нею в чергу й відкотиться (§4), тож розклинюють її до понеділка.

### `StuckSentAnchorSweeperWorker` (cron `:40`, hourly)

Backstop, коли САМ поллер загинув до вичерпання ретраїв (container OOM під час поллінгу): anchor лишається `:sent`, retries не вичерпані → жоден escalate не спрацює. Cron re-arm'ить `EthereumAnchorConfirmationWorker` для будь-якого anchor у scope `EthereumAnchor.stuck_sent` (`:sent` AND `updated_at < STUCK_SENT_THRESHOLD` = 6год; ключ `updated_at`, бо `sent_at`-колонки немає, а `pending→sent` бампає `updated_at`). **Read-only re-poll, ніколи re-send.** reload-guard перед re-arm (живий поллер міг довершити).

### Модель — plain enum, гардовані переходи

`EthereumAnchor` = Rails `enum` (не AASM), тож idempotency тримає `with_lock` + status-гард — перехід рівно-раз проти конкурентного reconcile-re-arm / weekly-resume. `confirm!`/`mark_failed!` переходять з `:sent` **або** `:manual_review` (останнє = гардований операторський вихід із manual_review після etherscan-звірки — оператор робить `confirm!`/`mark_failed!` без raw `update_column` повз валідації/аудит); `escalate!` лише з `:sent` (не ре-ескалює вже-ескальоване). Термінальні `:confirmed`/`:failed` не відкочуються (глибокий reorg вже-`:confirmed` = P0-подія для людини). Новий статус `manual_review` (value 4).

### Пропущені тижні — лише за `:confirmed`

З реальним поллером `:sent` transient (розв'язується за години), тож ґейдж пропущених тижнів (§2, S6.6) рахує успіхом лише `:confirmed` — інакше завислий `:sent` після наступного тижневого broadcast маскував би реально-непідтверджений gap назавжди.

### nonce-persist проти F2a double-send [companion]

`anchor_to_l1!` персистить `nonce` broadcast'у в колонку `ethereum_anchors.nonce` **ПЕРЕД** `client.transact` (новий anchor → `client.get_nonce` pending-tag + persist; resume `:pending` → колонка вже заповнена, `get_nonce` НЕ кличеться) і передає його явним `nonce:` у `transact`. **F2a, яку закриває:** crash між broadcast і `update!(status: :sent)` лишає anchor `:pending` без `tx_hash`, а завислий tx — у мемпулі під тим nonce. Без персисту resume-гілка (double-anchor guard, `existing_anchor&.status_pending?`) кликала б авто-nonce: `eth_get_transaction_count(pending)` уже врахував би завислий tx → `nonce+1` → **другий незалежний on-chain запис** (обидва майнились би; контракт revert'нув би дубль через `rootTimestamps[root]==0` + 6-day `MIN_ANCHOR_INTERVAL`, але спалений gas + брехливий `:failed`). Persisted nonce → resume ре-броадкастить на ТОМУ Ж слоті → node відповідає `replace` / `already known` / `nonce too low` = **щонайбільше один on-chain tx на anchor**, не N+1. **Classify-and-escalate half** (без неї persist = напівфікс): ці node-rejection'и приходять як `Eth::Client::RpcError` (< `IOError`), тож service ловить їх у `rescue Eth::Client::RpcError` **ПЕРЕД** generic `rescue IOError`; на resume (`:pending` + персистований nonce) → `EthereumAnchor#escalate_pending_ambiguous!` → `:manual_review` (перший broadcast досяг мережі, `tx_hash` втрачено у crash-вікні → людська звірка за `address`+`nonce` на etherscan **і за коренем у `input`** — під тим самим nonce може лежати чужий запис того ж ключа, а `confirm!` кореня не перевіряє; очікуваний корінь несе сам `error_message` [ARCH.66, 2026-12-17]), а НЕ blind-retry чи `:pending`-orphan (поллер enqueue'иться лише після `:sent` → `tx_hash` ніколи не писався б, а тиждень рахувався б пропущеним). Решта `RpcError` → `raise`: на першій відправці рядка відмова вузла ще й ставить `:failed` (§5), на повторі рядок лишається `:pending`. `:manual_review` без `tx_hash` легітимний (presence-валідація лише для sent/confirmed). Поллер (↑) уже конвертував limbo у benign transient — nonce-persist прибирає й спалений-gas-хвіст. **Ніколи авто-gas-bump на resume**: «розстопорення» застряглого tx = операторський ручний same-nonce gas-bump (console).

**Ескалація старого рядка не забирає тижня [ARCH.66, 2026-12-24].** Коли рядкові понад 6 діб, а вузол відповів саме `nonce too low` (`Web3::NodeAnswer.nonce_spent?` — стара транзакція в блоці), той самий прогін після ескалації будує й шле корінь ЦЬОГО тижня; доти джоба закінчувалась зеленою, не пославши нічого. На решті родини (`already known`, `already imported`, `replacement transaction underpriced`) стара ще в мемпулі, і нового кореня не шлють: він став би за нею в чергу й відкотився, бо `MIN_ANCHOR_INTERVAL` рахує від неї (виміряно на anvil проти контракту: старий корінь — `status 1`, новий — `status 0`, «too soon since last anchor»). Коли саме стара лягла, каже `lastAnchorTime`: менш ніж 6 діб тому — корінь цього тижня відкладається (§5, «Пізня печатка»).

### Observability

- `silkennet_ethereum_anchor_stuck_sent_depth` (gauge) — рахує scope `stuck_sent` (НЕ весь `:sent` — здоровий anchor у вікні підтвердження давав би хибний щотижневий page). Семплить `EthereumAnchorSamplerWorker` (15-хв), а рестарт числа не обнуляє — job-процес знімає його ще до першого скрейпу ([`06_03 §2.9`](06_03_Prometheus_Observability)). Alert `sn-alert-ethereum-anchor-stuck-sent` (P1, `min_over_time[2h] > 0`).
- `silkennet_ethereum_anchor_manual_review_depth` (gauge) — anchor, ескальований у `:manual_review` (термінальний, поза sweeper-ом → без gauge невидимий — лише 8-денний missed-weeks-лаг ловив би). Семплить той самий семплер. Alert `sn-alert-ethereum-anchor-manual-review` (P1).
- `silkennet_ethereum_anchor_reverted_total` (counter) — детермінований contract-revert = аномалія. Alert `sn-alert-ethereum-anchor-reverted` (P2-info).
- `silkennet_anchor_missed_weeks` (gauge) — скількох тижневих печаток бракує зараз (§2, S6.6). Семплить той самий семплер. Alert `sn-alert-anchor-stalled` (P1).
- `silkennet_ethereum_anchor_sample_timestamp_seconds` (gauge) — свідок свіжості двох глибин і пропущених тижнів вище: усі три в нормі нуль, тож мертвий семплер заморожував би їх на значенні, яке правила читають як здоровʼя. Alert `sn-alert-ethereum-anchor-sample-stale` (P1, 2 год). Механіка штампа — [`06_03 §2.8`](06_03_Prometheus_Observability).
- **Газ гаманця якоря** знімає той самий семплер: `silkennet_oracle_balance` і `silkennet_oracle_balance_ratio` під парою `ethereum`/`anchor`, алерт `oracle_balance_low` нижче порога й закриття на виміряному одужанні. Поріг семплера, гарда перед відправкою й зонда `rake treasury:balances` має один дім — `Ethereum::StateAnchorService.min_balance_wei`; параметр, що не читається як число («0,05»), дає дефолт, а не нуль. Збій читання балансу ґейджів не обнуляє й алерту не закриває — його голос `silkennet_treasury_check_errors_total`; збій порога чи запису алерту під це імʼя не потрапляє — він летить у Sidekiq.

⛔ **Спостережуваність якоря живе в якорі, не в грошовому моніторі** (⚖️ founder 2026-11-28, «П4 — розшивання» — [`01_03 §4`](01_03_Node_Rulings)): тижневий якір переживає зріз грошового шляху, тож семплер, його штамп і правило не залежать від `Treasury::MonitorService`. Спільне з грошовим шляхом, яке якір тримає й зріз не зносить: зі спільної бази Web3-воркерів — `RPC_TRANSIENT_ERRORS`, `with_web3_error_handling`, `within_rpc_limit` [⊕ 2026-12-17: знято разом із відмовою від Enterprise, ARCH.59] разом із тим, на що вони спираються в `ApplicationWeb3Worker`, і `Mrv::WINDOW_GRACE`; з газу — ґейджі `silkennet_oracle_balance` · `silkennet_oracle_balance_ratio`, лічильник `silkennet_treasury_check_errors_total` і правила на них, ключі алерту `oracle_balance_low` · `oracle_balance_recovered`, параметр `oracle_min_balance_eth`, черга `web3_low`. ⚠️ Перелік — те, що знайдено, не доведена повнота; і окремо — операторський зонд `rake treasury:balances`: він перебирає `Treasury::MonitorService::WALLETS` і домішує гаманець якоря, тож зріз монітора мусить лишити зонд із самим гаманцем якоря.

⊕ **2026-12-04 — що якір тримає поза своїми файлами після W1** (машинне з преамбули «П4 — W1», [`01_03 §4`](01_03_Node_Rulings); вимір — розвідка коду W1, текст присуду вище не переписано). Зріз W1 зносить грошовий шлях, з яким якір ділив ці класи, тож вони лишаються в дереві заради якоря:

- `Web3::OracleSigner` з роллю `:anchor` + `Web3::LocalEnvSigner` + `Web3::KeySigner#transact` — підпис транзакції якоря; KMS-гілку підписанта (`Web3::KmsSigner`, `Web3::KmsKey`) знято зрізом W1;
- `Web3::RpcConnectionPool` — клієнт Ethereum (§6);
- `Web3::FeePolicy` — гілка ethereum (стелі газу, §4);
- `Web3::NodeAnswer::ALREADY_SUBMITTED` — відповідь вузла на повторну трансляцію (↑ §nonce-persist);
- `Web3::EvmReceiptClassifier` — класифікація receipt у поллері (↑ `EthereumAnchorConfirmationWorker`);
- `Web3::Explorer` — лінки експлорера; читає `Security::Web3NetworkGuard.chain_env`;
- ⊕ ряд `RPC_ERRORS_TOTAL` і правило `sn-alert-rpc-errors` знято ⚖️ founder 2026-12-13 ([`06_03 §2.8`](06_03_Prometheus_Observability)) — сигнал якоря несуть його власні ряди й правила (↑ Observability);
- `EwsAlert.oracle_balance_low!` / `EwsAlert.oracle_balance_recovered!` — алерт газу гаманця якоря (↑ Observability);
- `Mrv::TelemetryLeaf` + `lib/leaf_payload_shape.rb` — лист і його форма для субкоренів кластерів і lineage-вікон (§3, [`05_02 §E.60`](05_02_Proof_of_Growth_Pipeline));
- половина `Security::Web3NetworkGuard` ([`04_02 §8`](04_02_Business_Logic_and_Services)) — `ALCHEMY_ETHEREUM_RPC_URL`, `ETHEREUM_ANCHOR_*`, `chain_env` (`WEB3_CHAIN_ENV`) і `WEB3_STRICT_MODE`; ключа якоря гард не вимагає, але порожнього не пускає, тож для деплою він boot-critical (⊕ 2026-12-24, доти тут стояло «`RUNTIME`» — [`06_04 §1.4`](06_04_Secrets_Checklist)).

⚠️ Як і перелік присуду вище, це знайдене, не доведена повнота: клас, який якір тримає, а цей перелік не назвав, піде разом із кодом W1 мовчки — тоді його голосом буде сюїта якоря на дереві зрізу.

> **Активація gated на деплой контракту** ([`00_07`](00_07_Action_Plan_Tracker) DEPLOY-1; власний скрипт `script/DeployAnchor.s.sol` з W4): `ETHEREUM_ANCHOR_CONTRACT`/`_PRIVATE_KEY` не задані → anchor-path структурно неактивний, тож `:sent` не досягається і обидва воркери natural-inert. Код pre-deploy готовий. F2a double-send закрито nonce-persist (↑ окремий під-розділ).

---

## 6. Web3::RpcConnectionPool

**Файл:** `app/services/web3/rpc_connection_pool.rb`

```ruby
Web3::RpcConnectionPool.client_for("ALCHEMY_ETHEREUM_RPC_URL")
```

- **Thread-safe:** кожен Sidekiq-потік отримує власний `Eth::Client` через `Thread.current`
- **Кешування:** клієнт створюється один раз per-thread, перевикористовується для наступних викликів
- **Без фолбека:** параметра `fallback:` немає — без змінної `ENV.fetch` кидає `KeyError`; запасного RPC для Ethereum не заведено, його роль тримає ретрай Sidekiq
- **Reset:** `Web3::RpcConnectionPool.reset!` скидає всі кеші (використовується в тестах)

---

## 7. RSpec Покриття

> Конвенції написання / coverage-гейт / тріаж прогалин — [`04_06`](04_06_Testing_Guide_and_Coverage) (Testing Guide). Нижче — per-subsystem інвентар тестів L1-якоря (One-Home: інвентар біля підсистеми).

### `spec/services/ethereum/state_anchor_service_spec.rb`

| Тест | Що перевіряє |
|------|-------------|
| `returns a 64-character SHA256 hex string` | Формат `state_root` |
| `incorporates chain_hash from latest AuditLog` | AuditLog chain_hash впливає на результат |
| `uses GENESIS fallback when no AuditLog exists` | Порожній AuditLog → `"GENESIS"` fallback |
| `creates EthereumAnchor with status: pending before TX` | Crash recovery: запис до TX |
| `updates EthereumAnchor to sent with tx_hash on success` | Persistence BLOCKER-2 |
| `raises and sets status: failed if ETH balance too low` | Balance guard BLOCKER-4 |
| `keeps a possibly broadcast row :pending when the retry finds the balance …` | Той самий гард на resume: `nonce` персистовано → `:pending`, не `:failed` [ARCH.66] |
| context `when the signer refuses before signing` | Резерв газу й нульова стеля fee: `nonce` дав цей прогін → `:failed` з причиною, давніший → `:pending`; трансляції немає [ARCH.66] |
| context `when the node refuses the very first send of a fresh row` | Справжній гем, підставлено лише відповіді вузла: відмова за ціною, газом, коштами чи зайнятим `nonce` → `:failed`, і після тижнів відмов печатається поточний стан; «already known» — кадр у мемпулі; невідома відповідь → `:pending`; непридатний ліміт газу — кадру не було; слот `nonce` узяв паралельний прогін — ретрай знаходить його рядок; шлюз переслав кадр двічі — другого кореня немає, а рядок називає, що звірити [ARCH.66] |
| context `with double-anchoring guard` | Дослати `:pending` із `nonce` минулого понеділка й не слати другого кореня повторним прогоном · після тижнів без ключа — поточний стан · `:sent` минулого понеділка не блокує тижня, з якої секунди не стартував би прогін [ARCH.66] |
| context `when a resume re-broadcast is rejected …` | Ескалація з очікуваним коренем в `error_message`; рядок минулого понеділка на `nonce too low` — і корінь цього тижня тим самим прогоном, на відповідях мемпулу — без нового кореня [ARCH.66] |
| `puts the ENV fee-cap on the client attributes the gem actually reads` | Gas management BLOCKER-3 — пін на АТРИБУТИ, не на kwargʼи [SEC.17] |
| `gives storeStateRoot a gas limit that covers the FIRST write` | Дефолтний ліміт газу не нижчий за виміряну ціну першого запису (§4) |
| `stores all state_root components for independent verification` | BLOCKER-6 |
| `connects to Alchemy Ethereum RPC` | Правильний RPC endpoint |
| `calls storeStateRoot with a 0x-prefixed bytes32 root` | Формат bytes32 аргументу |
| `rescues Net::OpenTimeout and keeps anchor as pending` | Timeout: `:pending` лишається для resume (S6.7), не `:failed` |
| `rescues Net::ReadTimeout and keeps anchor as pending` | те саме (S6.7) |
| `rescues IOError and keeps anchor as pending` | Connection error: те саме (S6.7) |
| describe `with the run lock (ARCH.66 — two runs at once)` | Лок прогону тримає друга справжня сесія Postgres: дубль кидає `RunInProgress` без рядка й RPC · зняття, що повернуло `false` чи кинуло, лише логується · лок тримається через broadcast · знімається й тоді, коли прогін кинув |
| `logs successful anchoring` | Rails.logger.info при успіху |
| describe `root_version: 1 (Merkle) [ARCH.12]` | tier2-побудова (leaf0-агрегат + cluster-субкорені), ланцюжіння вікон (`window_from` = попередній confirmed v1), GRACE-межа, персист `subtree_roots`/`leaf_count` |

### `spec/workers/ethereum_anchor_worker_spec.rb`

| Тест | Що перевіряє |
|------|-------------|
| `calls Ethereum::StateAnchorService#anchor_to_l1!` | Делегація до сервісу |
| `uses the web3_low queue` | Правильна черга |
| `has retry set to 5` | Кількість retry |
| `re-raises errors after logging` | Error propagation для Sidekiq retry |

### `spec/workers/ethereum_anchor_sampler_worker_spec.rb`

| Тест | Що перевіряє |
|------|-------------|
| describe «глибини завислих печаток» | прострочений `:sent` і `:manual_review` рахуються нарізно, свіжий `:sent` — ні |
| describe «пропущені тижні (S6.6)» | повні тижні від останньої `:confirmed` понад добу запасу, вік — від миті, коли стан знято, а не підтверджено; повторний зріз числа не міняє; `:sent` і `:failed` розриву не маскують; доки не підтверджено жодної — від першої спроби broadcast, перша печатка розрив закриває; слот без жодної спроби — нуль |
| describe «штамп свіжості» | ставиться після зрізу глибин; не просувається, коли кинув зріз будь-якого з трьох вимірів (газ при цьому читається); збій читання балансу його не морозить |
| describe «газ гаманця якоря» | ґейджі під парою ethereum/anchor · один алерт нижче порога без дубля, з усіма параметрами шаблону · закриття на одужанні лише своєї пари · на збої читання — без ґейджів, з лічильником помилок і без закриття алерту · збій запису алерту летить із воркера й збоєм читання не рахується, штамп глибин уже стоїть · без порога — лише баланс, висячий алерт закривається · неактивований якір мовчить |
| `стоїть у розкладі кожні 15 хвилин у черзі якоря` | запис у `config/sidekiq.yml` і черга `web3_low` |

### `spec/models/ethereum_anchor_spec.rb`

| Тест | Що перевіряє |
|------|-------------|
| validations (presence, uniqueness, format) | state_root, tx_hash, chain_hash, root_version (лише 1) |
| `verify_state_root` | Відтворення хешу з компонентів (незалежна верифікація) |
| `etherscan_url` | URL генерація для confirmed TX + **слідування оголошеній родині чейну** (`WEB3_CHAIN_ENV` → `sepolia.etherscan.io` на testnet-слоті) [INF.27] |
| scopes: `recent`, `successful`, `latest_confirmed`, `in_flight`, `stuck_sent` [ARCH.66] | AR scopes; межа `in_flight` дорівнює `MIN_ANCHOR_INTERVAL` контракту |
| enum status | pending/sent/confirmed/failed/**manual_review** [ARCH.66] |
| `confirm!` / `mark_failed!` / `escalate_to_review!` [ARCH.66] | guarded lifecycle transitions (`with_lock`, idempotent from `:sent`) |
| describe `verify_state_root` [ARCH.12] | leaf0-звірка + корінь зі збережених `subtree_roots` (самодостатньо, tamper → false); гілки v0 немає [DOC-T.131] |

> [ARCH.12] Merkle-примітив має власний дім-спек `spec/lib/merkle_tree_spec.rb` (golden-vectors + mutation-verified, pure — без Rails); mrv-споживачі (`spec/services/mrv/*`) — інвентар біля своєї підсистеми ([`05_02 §E.60`](05_02_Proof_of_Growth_Pipeline) + карти [`04_02`](04_02_Business_Logic_and_Services)).

---

## 8. Місце в SilkenNet Pipeline

```
╔══════════════════════════════════════════════════════════════════════╗
║  ЩОТИЖНЕВИЙ ЦИКЛ L1 ЯКОРЯ (The Ethereum Seal)                       ║
║                                                                      ║
║  Понеділок 01:00 UTC                                                 ║
║    DailyAggregationWorker → InsightGeneratorService                 ║
║    AuditLog.chain_hash оновлено                                      ║
║                                                                      ║
║  Понеділок 02:00 UTC                                                 ║
║    ClusterHealthCheckWorker → health_index кластера                  ║
║    (слешинг знято зрізом W2; якір грошових сум не несе)              ║
║                                                                      ║
║  Понеділок 03:00 UTC ← ТОЧКА ФІНАЛІЗАЦІЇ                            ║
║    EthereumAnchorWorker (web3_low, cron: '0 3 * * 1', retry: 5)     ║
║       │                                                              ║
║       ▼                                                              ║
║    generate_state_root():                                            ║
║      [REPEATABLE READ transaction]                                   ║
║      active_tree_count   = Tree.where(...).count     [PostgreSQL]   ║
║      chain_hash          = chain_heads_root(heads)   [PostgreSQL]   ║
║      anchored_at         = Time.current.utc          [Runtime]      ║
║      leaf0 = SHA256(trees|hash|ts); root = Merkle    [CPU]          ║
║       │                                                              ║
║       ▼                                                              ║
║    EthereumAnchor.create!(status: :pending)          [PostgreSQL]   ║
║       │                                                              ║
║       ▼                                                              ║
║    anchor_to_l1!:                                                    ║
║      ETH balance guard (>= 0.01 ETH)                                ║
║      Alchemy RPC → Ethereum Mainnet                                  ║
║      storeStateRoot(bytes32, nonce:, gas_limit:)                    ║
║      EthereumAnchor.update!(status: :sent, tx_hash:)  [PostgreSQL] ║
║      Rails.logger.info "⚓ State Root anchored"                      ║
╚══════════════════════════════════════════════════════════════════════╝
          │
          ▼
    Ethereum Mainnet (L8)
    StateRootAnchor Contract
    bytes32 state_root → незмінний запис на L1
    
    "Те, що сталося в SilkenNet до цього моменту, є істиною,
     і її більше ніколи не можна змінити."
```

### Позиція в 8-шаровій архітектурі

```
L8  Ethereum L1    ← ТИЖНЕВА ФІНАЛІЗАЦІЯ (цей модуль)
L7  Polygon + DeFi ← ⚫ знято зрізом W1 (мінт SCC; SFC — W4)
L6  Verification   ← (peaq, IoTeX, Filecoin — знято зрізом W5; 05_02)
L5  Rails Backend  ← Telemetry, Services, Workers (04_xx)
```

---

## 9. Залежності

### Висхідні (Requires — повинні завершитись до 03:00 UTC)

Висхідних воркерів немає: кількість активних дерев, голови ланцюгів `AuditLog` і листя телеметрії якір читає сам, одним знімком бази (§3).

> ⊕ **[DOC-T.131] Від 02:00-воркерів слешингу якір більше не залежить:** leaf0 не несе SCC-supply (§3); самого `BurnCarbonTokensWorker` з W2 немає.

### Низхідні (Blocks)

| Що блокує | Причина |
|-----------|---------|
| Довіра того, хто читає дані збоку | Без L1 anchor система = Web2 БД без криптографічних гарантій |
| Lineage-бандл для аудитора ([`05_02 §E.60`](05_02_Proof_of_Growth_Pipeline)) | Бандл збирається лише з `:confirmed`-якорів; самі ISO 14064 і Verra ланцюга не вимагають (розділ «Anchor-транспорт» нижче) |

---

## 10. Конфігурація Production

### Обов'язкові ENV (для деплою через Kamal)

```bash
# Alchemy Ethereum Mainnet RPC. Тестнет-слот: eth-sepolia-URL + WEB3_CHAIN_ENV=testnet,
# інакше Security::Web3NetworkGuard не дасть процесу стартувати
ALCHEMY_ETHEREUM_RPC_URL=https://eth-mainnet.g.alchemy.com/v2/YOUR_KEY

# Oracle-гаманець для підпису L1 транзакцій
ETHEREUM_ANCHOR_PRIVATE_KEY=0x...   # ⚠️ НІКОЛИ не комітити!

# Адреса StateRootAnchor контракту на Mainnet (contracts/StateRootAnchor.sol)
ETHEREUM_ANCHOR_CONTRACT=0x...

# Gas management (опціональні; значення за замовчуванням — безпечні для більшості умов)
ETHEREUM_MAX_FEE_GWEI=10         # Default: 10 Gwei cap (⚖️ §4; обидва слоти пінять у маніфесті)
ETHEREUM_PRIORITY_FEE_GWEI=2     # Default: 2 Gwei (validator tip)
ETHEREUM_GAS_LIMIT=900000        # Default: 900_000 (перший запис — до 687 620 газу, §4)
```

### Рекомендовані перевірки перед деплоєм

```bash
# 1. Переконатись, що всі ENV встановлені:
bin/rails runner "ENV.fetch('ALCHEMY_ETHEREUM_RPC_URL'); ENV.fetch('ETHEREUM_ANCHOR_PRIVATE_KEY'); ENV.fetch('ETHEREUM_ANCHOR_CONTRACT'); puts 'OK'"

# 2. Гаманець якоря: не менше 0.01 ETH плюс плата за самі записи до наступного поповнення.
#    0.01 — поріг, нижче якого сервіс не шле (резерв §4 — під ним); записи — ≈ 0.01 ETH на рік,
#    після Glamsterdam ≈ 0.03 («Anchor-транспорт»). Дивитись: rake treasury:balances, Alchemy Dashboard, etherscan.io

# 3. Запустити тести:
bin/rspec spec/services/ethereum/ spec/workers/ethereum_anchor_worker_spec.rb spec/models/ethereum_anchor_spec.rb
```

### Operational Security

- **Адмін — адреса без відомого ключа (⚖️ founder 2026-12-03, [`01_03 §4`](01_03_Node_Rulings) ⊕ «П4 — адмін якоря»):** `DEFAULT_ADMIN_ROLE` з деплою тримає `0x000000000000000000000000000000000000dEaD`; контракт не міняється, якір деплоїться ВЛАСНИМ скриптом `contracts/script/DeployAnchor.s.sol` (без токенів, Timelock і Governor), пін «живого адміна немає» — `contracts/test/DeployAnchor.t.sol`. Влада адміна була одна — обирати, хто пише корінь; спалена з деплою, вона не лишає стоячих повноважень. Аварійна зупинка без адміна є, поки ключ наш: тримач ключа оракула зрікається `ANCHOR_ROLE` одразу (OZ `renounceRole`). Перевірка оракула — АДРЕСОЮ (`ANCHOR_ORACLE` проти адреси підписанта бекенду), не ключем на машині деплою; репетиція — на Sepolia до mainnet.
- **Ротація ключа = новий контракт (≈ 0.6 млн газу), процедура:** (1) печатка старого — тримач старого ключа зрікається `ANCHOR_ROLE`, якщо ключ ще наш; (2) зупинити `EthereumAnchorWorker` і дочекатися якорів у `:pending`/`:sent` (resume тримає nonce СТАРОГО ключа); (3) новий ключ і поповнення ([`06_04`](06_04_Secrets_Checklist)); (4) деплой контракту власним скриптом; (5) нова адреса — `ETHEREUM_ANCHOR_CONTRACT` у `config/deploy.yml` + редеплой під гардом; (6) адреса й вікно її дії — у перелік нижче. На ПЕРШУ ротацію (код — тоді: mainnet-якоря ще немає) бандл аудитора переходить з одного `anchor_contract` на перелік адрес із вікнами дії — правка сервісу, верифікатора й схеми. Найслабша ланка (з присуду): утрачений без копії ключ печатки не дасть, і старий контракт лишається відкритим тому, хто ключ знайде; украдений — печатка мусить обігнати бота, що вигрібає газ; будь-яка зміна кастодії ключа (напр. plaintext → KMS) — новий контракт; від хибних коренів рятує лише вікно дії адреси в інструкції бандла, тобто наше слово про дату.
- **Адреси якоря й вікна дії** (корінь чинний лише у вікні дії своєї адреси — так мусить казати й інструкція перевірки бандла): mainnet-якоря немає. Testnet — Sepolia `0x584906C1Ef7A60b203bEFD743fA55b6bb55A9c36` (трансляція 2026-09-02, СТАРА розводка: адмін = Timelock, `anchorCount = 0`) — замінюється новим testnet-якорем власним скриптом до наступного підйому canopy (нога [`00_07`](00_07_Action_Plan_Tracker) DEPLOY-1).
- **Admin Protection:** Контракт блокує видалення останнього `DEFAULT_ADMIN_ROLE` через `_adminCount` лічильник — `renounceRole()` та `revokeRole()` ревертять якщо залишився один адмін (з адміном `0x…dEaD` ключа, щоб їх викликати, немає ні в кого; захист стереже лише `DEFAULT_ADMIN_ROLE`, тож `renounceRole` на `ANCHOR_ROLE` працює — це і є печатка)
- **Anti-Spam:** `MIN_ANCHOR_INTERVAL = 6 days` запобігає спаму фейковими state roots компрометованим oracle
- **Roles & Events:** запис авторизується роллю `ANCHOR_ROLE` (oracle-гаманець); кожен запис емітує `StateRootStored(bytes32 indexed root, uint256 timestamp, uint256 anchorIndex)` — джерело для індексації подій (субграф знято зрізом W5 — читати через `eth_getLogs`)
- **Timestamp:** час для звітності дає блок (`rootTimestamps(root)`, похибка до ~12 секунд — Ethereum PoS); `EthereumAnchor.anchored_at` у PostgreSQL — заява видавця, яку з ним звіряють (§4)

---

## 11. Стоячі повноваження, аудит і компілятор

> Переселено з розчиненої `05_03` (⚖️ «П4 — крок 3, сторінка 05_03», [`01_03 §4`](01_03_Node_Rulings)); надгробки сторінки й рядки тестнетного набору з аналізом кожної ролі — тег `pre-05_03-dissolve-2026-12-21`.

### 🏛️ Стоячі повноваження станом на деплой-день [ARCH.112]

**Питання цієї таблиці не «які експлойти можливі», а «які повноваження ЛИШАЮТЬСЯ стояти після деплою, що кожне з них дає ОДНООСІБНО, і чи є подія, після якої воно мусить бути складене».** Підстава — не параноя, а спостереження: доказова вага системи стоїть проти **видовищного** супротивника (rogue MINTER · flash-loan · tamper), тоді як реалістичне захоплення протоколу є **адміністративним** — не зламом, а процедурою, виконаною тим, хто законно тримає важіль. Матриця ролей казала, ХТО що може (знято зрізом W1 — §Ієрархія Ролей розчиненої `05_03`, тег `pre-w1-cut-2026-12-04`); ця таблиця каже, що з цього **лишається назавжди**.

⊕ **2026-12-04 — зріз W1** (⚖️ «П4 — W1», [`01_03 §4`](01_03_Node_Rulings)): контрактів SCC і Timelock у репо немає, mainnet-деплою не було. У таблиці — повноваження над якорем, серед них адмін чинного Sepolia-якоря слоту canopy; решта тестнетного набору — датованим абзацом під нею, і складати ті ролі не планується (⚖️ «П4 — договір NaaS» Р3 · «П4 — крок 3, сторінка 05_03», [`01_03 §4`](01_03_Node_Rulings)).

| Повноваження | Тримач | Що дає ОДНООСІБНО | Складається на події? |
|---|---|---|---|
| `ANCHOR_ROLE` | **backend-оракул (EOA)** | записати тижневий state-root (гейт `MIN_ANCHOR_INTERVAL` = 6 діб) | ⛔ ні — операційна роль ⊕ (⚖️ «П4 — адмін якоря»): операційна роль — підпис видавця під власним станом, не влада над іншим; після спалення адміна відкликає лише сам тримач (`renounceRole`); компрометація = запечатати й передеплоїти (§10) |
| `StateRootAnchor` `DEFAULT_ADMIN_ROLE` (деплой власним скриптом) | **адреса без відомого ключа** (`0x…dEaD`, з деплою — власний скрипт `script/DeployAnchor.s.sol`) | нічого | ✅ вже — на деплої (⚖️ «П4 — адмін якоря», [`01_03 §4`](01_03_Node_Rulings); пін `test_anchor_adminIsBurnAddressOnly`) [⊕ 2026-12-21: деплою власним скриптом ще не було — перший testnet-якір ним — 👤-нога [`00_07`](00_07_Action_Plan_Tracker) DEPLOY-1] |
| `StateRootAnchor` `DEFAULT_ADMIN_ROLE` — Sepolia-якір слоту canopy (стара розводка, 2026-09-02) | **SilkenTimelock** (пропонує в його черзі Safe — на тестнеті операторська EOA; другий пропонувач — Governor: голос дає SFC, мінт якого — в адреси оракула Фази 2t, тож шляхів до черги два; виконує будь-хто після 48 год) | видати будь-яку роль на цьому якорі, `ANCHOR_ROLE` теж, — через 48-годинну публічну чергу Timelock | подія — DEPLOY-1: слот canopy переходить на новий якір власним скриптом, і вікно дії старої адреси закривається (§10); сама роль на старому контракті лишається (⚖️ «П4 — крок 3, сторінка 05_03», [`01_03 §4`](01_03_Node_Rulings)) |

**Тестнетний набір — датований запис** (⚖️ «П4 — крок 3, сторінка 05_03», [`01_03 §4`](01_03_Node_Rulings)): деплой `script/Deploy.s.sol` на Amoy 2026-09-01 і Sepolia 2026-09-02, адреси — [`06_01 §DEPLOY-DAY`](06_01_Deployment_Kamal_Terraform) Фаза 2t. Свідок переліку — сам скрипт на коміті `305d7af20` (контракти — OZ 5.7.0); звірки на ланцюгу 2026-09-03 і 2026-09-23 — лише Amoy і лише частина ролей (тіло — тег `pre-w1-cut-2026-12-04`). «Safe» розводки — `ADMIN_ADDRESS`, операторська EOA (`REQUIRE_SAFE_ADMIN` вимкнено). Хто що тримає на обох ланцюгах: **Timelock** — `DEFAULT_ADMIN_ROLE` у Safe і в самого Timelock (самоадміністрування `TimelockController`), `PROPOSER_ROLE` і `CANCELLER_ROLE` — у Safe і Governor, `EXECUTOR_ROLE` відкритий (`address(0)`), деплоєр адмінки зрікся; **SCC і SFC** — `DEFAULT_ADMIN_ROLE` у Timelock, `PAUSER_ROLE` у Safe, `MINTER_ROLE` і `SLASHER_ROLE` — в адрес оракулів із Фази 2t (мінт тестнетного SCC тим, у кого ключ, — найслабша ланка Р3); **StateRootAnchor старої розводки** — `DEFAULT_ADMIN_ROLE` у Timelock (рядок Sepolia-якоря слоту canopy — у таблиці вище), `ANCHOR_ROLE` в оракула якоря; **ProtocolParameters** — `DEFAULT_ADMIN_ROLE` і `GOVERNANCE_ROLE` у Timelock; **Governor** ролей AccessControl не має, окрім названих на Timelock, а Timelock — його виконавець (`GovernorTimelockControl`: влада без ролі, гейт реєстру її не бачить). Ролі лишаються, обіцянки відкликати немає (Р3 «П4 — договір NaaS» і його прочитання). Дослівно з рядка EXECUTOR колишньої таблиці — на нього спирається присуд нижче: «Ціна — виконання перестає бути дискреційним, тож ЄДИНИЙ захист усередині вікна є CANCELLER». Рядки таблиці з аналізом «що дає ОДНООСІБНО» для кожної ролі — тег `pre-05_03-dissolve-2026-12-21`.

⚖️ **Термін guardian-вето — ратифіковано 2026-08-27.** Питання стояло так: чи `CANCELLER_ROLE` Safe'а складається разом із рештою на активації DAO. Присуд — **ні, і це не поступка, а розрізнення**: новонароджений DAO, чий кворум `QUORUM_BASE` = 4 000 000 SFC при мізерному обігу, себе захистити не може, тож у той момент вето є ЗАХИСТОМ, а не правом. Скласти його там означало б скласти не владу, а запобіжник.

⊕ **2026-12-03 — зріз W4 зняв DAO і SFC (⚖️ «П4 — W4», [`01_03 §4`](01_03_Node_Rulings)): обидва тригери складання, «активація DAO» і «обіг SFC ≥ `QUORUM_BASE`», без предмета; Timelock доживає до W1 як адмін SCC (Р3), тож строк guardian-вето до W1 назве подання перед продовим деплоєм; текст присуду (абзац вище й нижче) не переписано.**

⊕ **2026-12-04 — зріз W1 зняв Timelock і SCC з репо** (⚖️ «П4 — W1», [`01_03 §4`](01_03_Node_Rulings)): продового деплою не було, тож «подання перед продовим деплоєм до W1» без предмета; тестнетні ролі Timelock, CANCELLER теж, складає оператор наприкінці кампанії [⊕ 2026-12-21: складання не планується — Р3 «П4 — договір NaaS»]. Текст присуду (абзаци вище й нижче) не переписано. [⊕ 2026-12-21: рядки, про які цей присуд, — у тегу `pre-05_03-dissolve-2026-12-21`, тестнетний набір — датованим абзацом вище (⚖️ «П4 — крок 3, сторінка 05_03»)]

**Але воно має ТЕРМІН, і термін оголошує не тримач.** Щойно обіг SFC поза контролем засновника здатен САМ набрати `QUORUM_BASE`, вето перестає захищати й починає давати перевагу — і саме тоді складається на `address(0)`. Дві властивості цього тригера несучі: він **вимірюється on-chain** (не самооцінкою) і він **не настає з нашої волі**.

🔑 **Підстава — не безпекова, а конституційна, і вона з критерію місії** ([`00_01 §1.1`](00_01_Vision_Mission_and_Roadmap)): проєкт будується не заради влади, тож стояче повноваження **без названого терміну повернення перестає бути довіреним і стає майном** — різницю робить не намір тримача, а наявність строку. ⚠️ І доти ця роль була в переліку складання не «залишеною свідомо», а **пропущеною**: renounce-рядок [`SEC.1`](00_07_Action_Plan_Tracker) називав Timelock-admin і PROPOSER, а CANCELLER — ні. Клас цієї помилки названо вголос, бо він повториться: **перелік того, що складається, пишуть ОДИН раз, а ролі роздають окремими комітами — тож він старіє тільки в бік НЕПОВНОТИ.** Носій проти рецидиву — `scripts/onchain_role_registry_sync.rb` ([`00_06 §3`](00_06_SSOT_Documentation_Standard)): кожна роль, що існує в системі, мусить мати рядок у цій таблиці з вироком у колонці «складається». [⊕ 2026-12-21: тестнетні ролі мають спільний вирок у датованому абзаці під таблицею — ⚖️ «П4 — крок 3, сторінка 05_03»] ⛔ Гейт ключується на КОНСТАНТАХ ролей, а не на викликах `grantRole` — виміряно: `EXECUTOR_ROLE` не грантиться викликом узагалі (приходить масивом `executors` у конструкторі `TimelockController`), тож форма «шукати `grantRole`» була б сліпа саме на тій ролі, якої в каноні бракувало.

⚠️ **Спостережуваність цього реєстру — on-chain, а не через наш індекс.** Кожна зміна ролі емітить успадковані `RoleGranted`/`RoleRevoked`, `pause` — `Paused`, Timelock — `CallScheduled`/`CallExecuted`/`Cancelled`; усі вони публічні й читаються будь-яким експлорером без нашої участі. Субграфа немає з W5 (`a785ef284`), а до того ці події він свідомо не індексував (межу уточнено 2026-08-27 після присуду [ARCH.111]). 🔴 **Практичний наслідок для читача ЦІЄЇ таблиці лишається:** складання чи НЕ-складання повноважень перевіряють on-chain — і саме тому реєстр має носія `scripts/onchain_role_registry_sync.rb`, а не покладається на індекс. Реєстр вибірки — [`05_02 §Хто контролює ВИБІРКУ`](05_02_Proof_of_Growth_Pipeline).

**Верифікація (`cast`):**
```bash
ADMIN=0x0000000000000000000000000000000000000000000000000000000000000000  # DEFAULT_ADMIN_ROLE

# Якір — власний скрипт (⚖️ «П4 — адмін якоря»): адмін — адреса без ключа, оракула звіряти АДРЕСОЮ
cast call $ANCHOR "hasRole(bytes32,address)(bool)" $ADMIN 0x000000000000000000000000000000000000dEaD  # → true
cast call $ANCHOR "hasRole(bytes32,address)(bool)" $ADMIN $DEPLOYER  # → false
cast call $ANCHOR "hasRole(bytes32,address)(bool)" $(cast keccak "ANCHOR_ROLE") $ANCHOR_ORACLE  # → true; $ANCHOR_ORACLE = адреса підписанта бекенду

# Звірка ролей тестнетних SCC і Timelock (перед складанням наприкінці кампанії — ⊕ 2026-12-21: складання не планується, Р3; звірка — за потреби) — тег pre-w1-cut-2026-12-04
```

> `ANCHOR_ROLE` належить backend-оракулу — операційна роль, не admin; адмін якоря — адреса без ключа. `MINTER_ROLE` і `SLASHER_ROLE` тестнетного SCC бекенд-тримача не мають (з W1 і з W2). `ProtocolParameters` знято зрізом W4. [⊕ 2026-12-21: з репо; тестнетні контракти й ролі — датований абзац вище]

### 🔍 Smart Contract Audit Roadmap

#### Етапи аудиту перед Mainnet Deployment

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
> ⊕ **2026-12-04 — предмет присуду знято зрізом W1** (⚖️ «П4 — W1», [`01_03 §4`](01_03_Node_Rulings)): усі докази `prove_`/`check_` і фазз Medusa стояли на SCC (SFC-частину зняв W4), тож «так» на два символьні рушії предмета більше не має — цю ціну названо в поданні W1. Текст присуду вище не переписано; мутаційний контроль доказів і параметри hevm — тег `pre-w1-cut-2026-12-04`. Правило, що переживає предмет, якщо символьні докази повернуться (зокрема для якоря): між `vm.prank` і цільовим викликом не стоїть жоден інший зовнішній виклик, зокрема в аргументах — рушії розходяться в тому, хто зʼїдає `prank`, і розходження тихе.

**Scope аудиту (після W1 — один контракт; SCC і Timelock знято зрізом W1, SFC, Governor і ProtocolParameters — зрізом W4 (⚖️ founder, [`01_03 §4`](01_03_Node_Rulings))):**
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

> 🏷️ **NatSpec `@custom:security-contact` = `security@silkennet.com` на ВСІХ ШЕСТИ контрактах (⚖️ 2026-08-30, делеговано з INF.25).** [⊕ 2026-12-18: «шести» — склад до зрізів W4 і W1 (⚖️ «П4 — W4» · «П4 — W1», [`01_03 §4`](01_03_Node_Rulings)); у дереві лишився один контракт — `contracts/StateRootAnchor.sol`, і тег стоїть на ньому] Обидві половини рішення: домен = `.com` (канон-патерн пошти `ops@silkennet.com` [⊕ 2026-12-26: саме `ops@` не заведено; живі — `hello@`, `privacy@`, `security@`]; `.io` був copy-paste з OZ-шаблону й ніде не канонізувався), тег = на всіх шести (три мали `.io` — замінено, три не мали — додано; security-contact на аудитній поверхні очікує Hacken). ⚠️ **Стеля, що настала 2026-09-01: контракти живуть на Amoy, тож наступна зміна NatSpec торкається ВЕРИФІКОВАНОГО запису на ланцюгу** — коментар байткоду не рухає (`forge build` зелений), але «зробити дешево» більше не можна; та сама форма, що вікно формули кореня в [`00_06 §2`](00_06_SSOT_Documentation_Standard) («легально до ПЕРШОГО підтвердженого якоря»). ✅ Адреса жива з 2026-12-26 — лише вхідна, пересиланням, без ESP ([`rfq_registry`](protocols/procurement/rfq_registry.md) §3).
>
> ⊕ 2026-12-04 — після зрізів W4 і W1 у репо один контракт, і тег стоїть на ньому (`StateRootAnchor.sol`); решта пʼять пішли разом із предметами.

### 🧰 Компілятор — Pragma (дім версії solc)

| Параметр | Значення |
|---|---|
| **Pragma** | `0.8.38` (locked) — одна версія для всіх контрактів репо (після W1 — `StateRootAnchor.sol` і `script/DeployAnchor.s.sol`). Код-SSOT — `solc_version` у `contracts/foundry.toml` і pragma кожного `*.sol` |

---

## 🔬 Перспективи Розвитку L1 Якоріння

> ⛔ **ТВЕРДА МЕЖА СКЛАДУ ЯКОРЯ — сюди не кладуть похідних від популярності, смаку чи будь-якого голосування людей** (⚖️ founder, 2026-08-15). Пропозиція, що це закриває: класти в тижневий якір топ-N найцитованіших вузлів наративного шару, тобто **вихід конкурсу популярності**. L1-якір є найдорожчим артефактом чесності платформи: він криптографічно стверджує, що дерева свідчили саме так. Домішавши до нього число, чиє «звідки» — клікова перевага, ти робиш ОДИН підпис над двома твердженнями різної природи, і зовнішній аудитор більше не може розрізнити, яке з них перевіряє. Межа тримається **за будь-якого розміру натовпу** й не залежить від того, чи існує шар, що таку метрику виробляв. Критерій допуску поля: величина мусить бути ВИМІРЯНА пристроєм або дедукована з виміряного ([`00_01 §1.1`](00_01_Vision_Mission_and_Roadmap) — «правдиво · невідбирано · відтворювано»).


### Merkle state_root [ARCH.12 — Фаза 1а SHIPPED 2026-07-19]

Перший inclusion-proof-споживач визначено founder-присудом 2026-07-19 (**ISO-звіт/MRV.1** — офлайн-verifiable lineage-bundle) → Фаза 1а реалізована. `state_root` = Merkle-корінь (`root_version: 1`): `tier2 = [leaf0-агрегат] + cluster-субкорені`, де `leaf0` = SHA-256 агрегат-рядка §3, а листя = per-record телеметрія (leaf-формула One-Home [`05_02 §E.60`](05_02_Proof_of_Growth_Pipeline), код-дім `Mrv::TelemetryLeaf`; **НЕ** `TelemetryLog.chain_hash` — такої колонки немає, агрегатний AuditLog `chain_hash` лишається всередині leaf0).

```
                state_root = MerkleTree.root(tier2)
               /                |                    \
        leaf0 = aggregate   subroot(cluster 7)   subroot(NULL-sentinel)
        (SHA256 §3-формули)  /            \             |
                       leaf(logA)    leaf(logB)     leaf(logC)
```

**Механіка вікна (персистована, GRACE-захищена):**
- Вікно листя = `(window_from .. window_to]`; `window_from` = `window_to` попереднього confirmed v1-якоря (ланцюжиться без дір і перекриттів; перший v1-якір → from-genesis), `window_to` = `anchored_at − WINDOW_GRACE` (5 хв). **GRACE закриває клас «рядок загублено назавжди»**: телеметрія, що комітиться під час repeatable_read-снапшота, має `created_at` нижче за верхню межу — без лагу вона випала б і з цього вікна, і з усіх наступних. Обидві межі **персистуються** (`window_from`/`window_to`) — історичні вікна не залежать від значення константи.
- Порядок детермінований: кластери за `cluster_id` asc (NULL-cluster = sentinel-група останньою), листя всередині кластера — `(created_at, id)` asc.
- **Overlap-правило:** `manual_review`-якір, підтверджений оператором пізніше, дає легальні перекриті вікна з наступним тижневим — lineage-бандл везе вікна ОБОХ якорів, тож той самий лист легально стоїть під двома (верифікатор вимагає лише, щоб той самий запис був тим самим листом) [DOC-T.131].
- `[transitional]` стеля: один процес сканує все тижневе вікно в одному снапшоті (~10⁶ листя межа; довга repeatable_read-транзакція ще й тримає vacuum-горизонт БД на час скану) — ієрархія тут дає форму, масштаб ще ні; upgrade-path = per-cluster субкорінь-воркери поверх збережених `subtree_roots` + винесення телеметрія-скану за межі RR-транзакції (листя обмежені персистованими межами, агрегат-снапшоту не потребують) → [`00_07`](00_07_Action_Plan_Tracker) ARCH.52. Тижневий скан фільтрує вікно голою `created_at`-межею (свідома асиметрія з tuple-`(created_at, id)` у `Mrv::LineageWindow` — глобальне вікно без per-owner курсора tie-break не потребує, а гола межа зберігає partition-pruning).
- **Ops-застереження ре-кластеризації:** переїзд дерева між кластерами робить `subroot_diverged` кожне вікно, що несе його листя: старого кластера — у кожному минулому якорі, чиє вікно це листя несло (збережений субкорінь без leaf-list), і нового — теж (у його субкорені якоря того листя не було); кластер, переданий іншій організації, розбіжності не дає — його минулі вікна тихо їдуть у бандл нового власника [ARCH.70 ⚖️ 2026-08-29; вікна бандла — DOC-T.131] — **генеруй/архівуй lineage-bundle ПЕРЕД ре-кластеризацією**.

**Верифікація (два рівні, `verify_state_root`):** (1) **агрегат-фінальність** — самодостатня назавжди: leaf0 з 3 збережених колонок + корінь зі збереженого `subtree_roots` (O(#кластерів), переживає ретеншн; `subtree_roots` також фіксує групування-як-було — `cluster_id` мутабельний); (2) **per-leaf inclusion-proof** — поки живуть телеметрія-партиції, з БД; довгостроково — через самодостатній lineage-bundle (несе все листя поданих вікон і tier2-шляхи їхніх субкоренів). Ретеншн-дроп партицій сьогодні НЕ реалізований (`PartitionMaintenanceWorker` лише створює) — ширину ухвалено (⚖️ 2026-11-04, 24 міс., [`04_01`](04_01_Data_Models_and_Entities) DOC.8), майбутній лише механізм; bundle = довгостроковий носій верифіковності.

**Контракт НЕ змінився:** `storeStateRoot(bytes32)` приймає Merkle-корінь так само, як flat-хеш; legacy flat-маршрут (`root_version: 0`) знято [DOC-T.131] — v0-рядків не було (склад полів — ПОПРАВКА [ARCH.97] §3).

**MerkleTree — один primitive** (`lib/merkle_tree.rb`: sha256, RFC-6962 domain-sep 0x00/0x01, promotion непарного вузла — НЕ дублювання, анти-CVE-2012-2459; hash-of-hex; двоярусність = композиція verify×2 у споживачах) — для тижневого state-root і lineage-вікон ([`05_02 §E.60`](05_02_Proof_of_Growth_Pipeline)). Другий незалежний якір на тому самому primitive — Polygon per-batch `archive_root` (Фаза 1б, SHIPPED 2026-07-19: mint-anchored батч → `mint(bytes32)`) — знято зрізом W1 разом із мінтом (⚖️ «П4 — W1», [`01_03 §4`](01_03_Node_Rulings)); тіло — тег `pre-w1-cut-2026-12-04`. keccak / OZ-`MerkleProof` — upgrade-path лише за on-chain-verify споживача (YAGNI).

**L2 device-voice (чесна межа):** кластерний ярус НЕ дає per-tree піддерева (листя дерев перемішані всередині кластера) — майбутній L2-рунг ([`05_05 §3.3`](05_05_Slashing_and_Risk_Policy)) підписуватиме **власний per-tree корінь** (за формою lineage-вікна, MRV.1), не кластерний субкорінь.

**Стан/фазування:** [`00_07`](00_07_Action_Plan_Tracker) ARCH.12 (обидві фази SHIPPED 2026-07-19; residuals-⚖️ — дім E.60). ⊕ 2026-12-04: Фазу 1б знято зрізом W1.

### Anchor-транспорт: baseline direct-L1; AVS відхилено; довготривала тривкість (far-horizon)

**Baseline (чинний, лишається).** State root пишеться напряму в Ethereum L1 — найвища децентралізація/immutability + золотий стандарт для аудиторів. Вартість неістотна: 52 якорі — ≈ 4.8 млн газу на рік за чинними правилами mainnet і ≈ 15.6 млн за Glamsterdam (§4), тобто при base fee ≈ 0.1 Gwei і нашій чайовій 2 Gwei **≈ 0.01 і ≈ 0.03 ETH на рік** (переміряно 2026-12-24; доти — «~50k gas»), а не «$5–15/tx» старої оцінки (та стояла на 40–100 gwei — режимі, якого більше немає). Стеля fee (§4) — не робоча ціна: дорожча за неї мережа відкладає печатку або лишає тиждень без неї.

**EigenLayer AVS — відхилено (won't-do, 2026-07-19).** Розглядався як дешевша L1-альтернатива для weekly-запису; присуд — не робити, за трьома незалежними осями:
- **Economics зникла.** Стара теза «дешевший AVS» стояла на 40–100 gwei; у 2026 direct-L1 = копійки/рік → оптимізувати нічого.
- **Attestation theater над self-asserted хешем.** `state_root` = SHA-256 приватної Postgres-БД. AVS-оператори даних **не бачать** → їхній слешинг засвідчує «ми запостили байти», а не «байти = правда про ліс». AVS додав би лише *бренд* «secured by restaked ETH» поверх недоведеного твердження — робить платформу такою, що *виглядає* надійнішою, ніж є (пряма суперечність з чесністю про залізо). Готового anchoring-AVS до споживання немає; будувати власний = operator-set + slashing-контракти + аудит + вічний ops-податок.
- **Аудитори/реєстри AVS не визнають.** Verra / Gold Standard / ISO 14064 не мандатують ланцюг узагалі; Ethereum L1 = найзрозуміліший наратив, AVS = екзотична довірча модель, яку довелося б пояснювати.

**Ортогональна вісь структура/транспорт.** ARCH.12 = *структура* кореня (flat→Merkle) ✅ done; *транспорт* (куди писати) — baseline direct-L1, AVS-гілка закрита. Дві незалежні осі.

**Far-horizon тривкість (окремі треки, активація pre-mainnet / до 20-річних гарантій перед аудитором).** Дві РІЗНІ загрози потребують різних інструментів — жоден не будується передчасно (TRL-3, контракт не задеплоєно, нуль live-коштів ⊕ стан на день присуду 2026-07-19: з 2026-09-01/02 testnet-набір стоїть на Amoy і Sepolia, mainnet — ні, [`SEC.1`](00_07_Action_Plan_Tracker); ⊕ 2026-12-04: SEC.1 — в архіві зрізу W1, mainnet-деплой якоря — DEPLOY-1 · ARCH.66):
- **Незалежний-домен другий якір (→ [`00_07`](00_07_Action_Plan_Tracker) ARCH.72):** захист від смерті ОДНОГО ланцюга на 20-річному горизонті. Якщо ціль — реальна chain-risk диверсифікація, правильний другий транспорт = **OpenTimestamps → Bitcoin** (безкоштовна calendar-агрегація хеша в незалежний PoW-домен; той самий Merkle-примітив), а **не** Polygon-дубль: Polygon checkpoint-иться в Ethereum → shared security (нуль диверсифікації) + вічний 2-й confirmation-lifecycle з іншою finality. «Два корені» несуть, лише коли другий світ незалежний.
- **Renewal по осі часу (→ [`00_07`](00_07_Action_Plan_Tracker) ARCH.73):** захист від СТАРІННЯ хеш-алгоритму — те, чого другий ланцюг НЕ дає (обидва на SHA-256). RFC 4998 ERS: пере-timestamp старого доказу під сильнішим хешем **перш ніж** SHA-256 ослабне (hash-agility; горизонт NIST PQC-переходу). + qualified RFC-3161 timestamp (eIDAS QTSP) = юридична презумпція в суді ЄС, якої blockchain не несе. Це напрям, що реально закриває 20-річну прогалину, а не дублює транспорт.
