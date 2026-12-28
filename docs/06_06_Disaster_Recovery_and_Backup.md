# 06_06: Disaster Recovery & Backup

## 🎯 Мета

Зафіксувати backup-постуру SilkenNet, цілі відновлення (RTO/RPO) та **restore-runbook'и** для кожного класу втрати: пошкодження даних, втрата інстансу/регіону, втрата Terraform-state, втрата незамінних master-ключів. Документ — SSOT для DR-аудиту перед mainnet.

> **Принцип:** бекап, який ніколи не відновлювали в навчанні — це **не бекап**. Кожен runbook нижче має бути проганяний у DR-drill (див. §6).

---

## ✅ Статус

- **Поточний TRL:** TRL 5 — backup-конфіг IaC присутній і ввімкнений (Cloud SQL PITR + deletion_protection; **HA — `REGIONAL` у дефолті, чинний деплой `ZONAL` оверрайдом**, §нижче); §5.1 + половина §5.2 прогнані в drill 2026-09-02 (RTO 11:00 на staging — §6), §5.7 — повним циклом 2026-09-03 (RPO 0, RTO ≈ 16 хв). 🔑 **Єдина ЖИВА підстава TRL 5 тут — постура `ZONAL` при дефолті `REGIONAL`, і вона гейтована НЕ деплоєм production, а «першим живим аплінком»** (`terraform/posture.auto.tfvars`, §2 нижче). ⚖️ Зчеплення СВІДОМЕ й правильне: REGIONAL HA захищає дані, яких ще не збирають. ⚠️ Наслідок вголос: TRL цієї сторінки вимірює не власну зрілість, а СИСТЕМНИЙ TRL — «застрягання» тут є чесністю, не боргом.
- **Відкрите:** квартальний ритм drill (наступний — коли стек піднімуть надовго, §5.2 у повній формі й §5.8) → [`00_07`](00_07_Action_Plan_Tracker) DR.1. ✅ Master-key backup **повний** із 2026-09-03: `PROVISIONING_MASTER_KEY` + AR-трійка + `SECRET_KEY_BASE` — офлайн-копії у vault; `RAILS_MASTER_KEY` незамінним не є (vault тримає лише `secret_key_base`, у деплой ключ не їде).

---

## 🔗 Cross-references

| Ресурс | Зв'язок |
|---|---|
| `terraform/database.tf` | Cloud SQL backup + read replica (SSOT). ⚠️ HA-вісь читається НЕ звідси: `availability_type` оверрайднуто в **коміченому** `terraform/posture.auto.tfvars` (⚠️ НЕ в gitignored `terraform.tfvars` — той несе рівно три ключі: `project_id`·`billing_account_id`·`db_password`; врізка §2) |
| `terraform/main.tf` | GCS state backend (`silken-net-terraform-state`) |
| [`06_01` — Deployment Kamal Terraform](06_01_Deployment_Kamal_Terraform) | `terraform apply`, Ingress Anchor, deploy-flow |
| [`06_04` — Secrets Checklist](06_04_Secrets_Checklist) | master-ключі, ротація (§5.2), revocation (§5.4) |
| [`06_08` — Resilience and Failover Policy](06_08_Resilience_and_Failover_Policy) | runtime failover (не backup) |
| [`00_07` — Action Plan Tracker](00_07_Action_Plan_Tracker) | DR.1 (drill + master-key backup), S5.6 |

## 📑 Зміст

<!-- TOC:AUTO:START -->
- [Gaps (→ 00_07)](#-gaps--00_07)
- [1. Інвентар: що захищаємо](#1-інвентар-що-захищаємо)
- [2. Cloud SQL — backup + HA (фактична конфігурація)](#2-cloud-sql--backup--ha-фактична-конфігурація)
- [3. RTO / RPO targets](#3-rto--rpo-targets)
- [4. Незамінні master-ключі (НЕ в Cloud SQL backup!)](#4-незамінні-master-ключі-не-в-cloud-sql-backup)
- [5. Restore Runbooks](#5-restore-runbooks)
- [6. DR Drill (👤, DR.1 — обов'язково перед mainnet)](#6-dr-drill--dr1--обовязково-перед-mainnet)
<!-- TOC:AUTO:END -->

---

## 🛑 Gaps (→ 00_07)

- 🟡 **DR-drill прогнано ДВІЧІ** (staging — §6): 2026-09-02 §5.1 верифіковано реальним PITR-клоном, §5.2 — лише половиною «витягти версію» (без `terraform apply` з неї); 2026-09-03 §5.7 (логічний бекап слоту) — повним циклом, RPO 0 / RTO ≈ 16 хв. §5.3–5.6 не проганялися. Ритм квартальний. `DR.1`.
- ✅ **Master-key backup — виконано двома заходами, 2026-09-01 і 2026-09-03.** ✅ `PROVISIONING_MASTER_KEY` **та AR-encryption трійка** — у vault + offline (згенеровані того дня; кожен пройшов `EncryptionKeyGuard`+`WeakKeyDetector` ДО заведення, тобто перевірку зроблено НА ГЕНЕРАЦІЇ, а не на першому буті). ✅ **`SECRET_KEY_BASE` — офлайн-копія збережена 2026-09-03; незамінним він лишається з 2026-09-02:** SEC.22 Phase-2 зняв `RAILS_MASTER_KEY` з усіх deploy-поверхонь, а vault репо тримає ЄДИНИЙ ключ — `secret_key_base`, що їде окремим секретом; тож втрата `RAILS_MASTER_KEY` = регенерація порожнього vault (нічого незворотного), а втрата `SECRET_KEY_BASE` = усі сесії й кожен `generates_token_for`-токен (password-reset, invite) недійсні — GitHub значень назад не віддає, тож повертають значення менеджер паролів і офлайн-копія (§1). ⚠️ Два ключі різного походження (один згенеровано 09-01, другий живе з першого дня репо), тож їхні копії РОЗВЕДЕНІ: ротація одного не освіжає копії другого. `DR.1`.
- ✅ **GCS state bucket + versioning** — живе: десять версій стану виміряно 2026-09-02, передостання витягується валідною (§6); chicken-and-egg першого `terraform init` розвʼязано `bootstrap.sh` (ex-`S5.6`, поглинув DEPLOY-1 2026-08-29, §🗄️).

---

## 1. Інвентар: що захищаємо

| Актив | Сховище | Backup-механізм | Втрата = |
|---|---|---|---|
| **PostgreSQL production** (`trees`, `telemetry_logs`-партиції, `audit_logs`; `wallets` і `blockchain_transactions` знято зрізом W1) | Cloud SQL `silken-db` | PITR + 30×daily snapshot (§2) | 🔴 Критично — грошової проєкції з W1 немає: БД є єдиним домом записів дерев, цілісність яких засвідчує тижневий якір L1 (вміст він не відновлює) |
| Solid **Cache/Cable** БД (`*_cache/_cable` — Solid Queue pruned, INF.18) | Cloud SQL (той самий інстанс) | той самий backup | 🟢 Низько — регенеровні (cache transient, cable ephemeral; черги живуть у Redis — рядок нижче) |
| **Terraform state** | GCS `silken-net-terraform-state` (CMEK `silken-tfstate-ew1`, [SEC.22] → [`06_04 §5.6`](06_04_Secrets_Checklist)) | bucket versioning, 10 версій/30д (`S5.6`) | 🟡 Високо — infra drift/lock; відновлюється з версій (усі noncurrent = plaintext-копії секретів, тому retention свідомо короткий) |
| **`SECRET_KEY_BASE`** (GitHub Secret; = `credentials.secret_key_base`) | GitHub Secrets · ✅ **vault + offline з 2026-09-03** | ручний (password manager) — **виконано 2026-09-03** | 🔴 **Незамінний** — сесії та всі `generates_token_for`-токени; GitHub значень назад не віддає. `RAILS_MASTER_KEY` (`config/master.key`) з 2026-09-02 незамінним НЕ є: vault тримає лише `secret_key_base`, у деплой ключ не їде (SEC.22 Phase-2) |
| **AR-encryption трійка** (`ACTIVE_RECORD_ENCRYPTION_*`) | ENV + vault + offline ✅ 2026-09-01 | ручний (password manager) | 🔴 **Незамінна третім класом** — без неї `hardware_keys` (device AES) і `users.otp_secret` · `users.recovery_codes` нечитні назавжди |
| **`PROVISIONING_MASTER_KEY`** | secrets store · ✅ vault + offline 2026-09-01 | ручний (password manager) | 🔴 **Незамінний** — без нього не деривувати нові per-device ключі (вже прошиті пристрої працюють; нове provisioning — ні) |
| **On-chain state** (корені тижневого якоря; SCC-баланси й slashing — до зрізів W1/W2, SFC — W4) | Ethereum L1 | сам блокчейн = immutable backup | 🟢 N/A — мережа є джерелом правди для коренів, не для вмісту записів |
| Ключ якоря (`ETHEREUM_ANCHOR_PRIVATE_KEY`) і адреса контракту | ключ — secrets ([`06_04`](06_04_Secrets_Checklist)), адреса — `config/deploy*.yml` | ручний | 🟡 Високо — відкликати роль нікому: адмін якоря, задеплоєного `DeployAnchor.s.sol`, — адреса без ключа (Sepolia-якір canopy до заміни — стара розводка). Ротація = новий контракт, а старий запечатує лише сам ключ (`renounceRole`), тож утрачений без копії печатки не дасть — [`05_04 §10`](05_04_Ethereum_L1_State_Anchor) |
| **KMS `anchor-boot` key** (disk-CMEK, [`06_04 §5.6`](06_04_Secrets_Checklist)) | Cloud KMS `silken-disk-ew1` | `prevent_destroy` + 30-day restore-grace; **undeletable** | 🟠 Availability-critical — anchor boot-disk unbootable без key (key-**not**-data → не в backup; сам disk = cattle, rebuild з IaC + operator-injected `coap.env`). ⚠️ snapshot НЕ inherit'ить CMEK → майбутній anchor-snapshot потребує `--kms-key` |
| **KMS `app-boot` key** (disk-CMEK, [`06_04 §5.6`](06_04_Secrets_Checklist)) | Cloud KMS `silken-disk-ew1` | ідентична постанова: `prevent_destroy` + 30-day restore-grace, 90d rotation; **undeletable** | 🔴 Availability-critical **і ставка ВИЩА за anchor-boot**: без ключа не бутиться машина, що тримає at-rest ключ підпису якоря `ETHEREUM_ANCHOR_PRIVATE_KEY` (kamal вивантажує його в `env/roles/job.env` 0600 — [`06_04 §5.6`](06_04_Secrets_Checklist)). Disk = cattle, rebuild з IaC; але доти вся Kamal-половина платформи стоїть, не лише інтейк. Заведено 2026-08-30 разом з app-хостом [OPS.37] |
| **KMS `tfstate` key** (state-bucket CMEK, [SEC.22] → [`06_04 §5.6`](06_04_Secrets_Checklist)) | Cloud KMS `silken-tfstate-ew1` (bootstrap-owned, поза terraform) | KMS-версії undeletable без явного destroy; rotation 90d = нова PRIMARY, старі версії decrypt-capable | 🟠 Availability-critical для infra-ops — ручний destroy key-версії робить state-версії під нею назавжди нечитабельними (recovery = `terraform import` живих ресурсів з нуля, болісно але можливо; дані НЕ втрачаються — лише їх infra-проєкція) |
| **Redis** (Sidekiq queue, Kredis locks, Rack::Attack) | Upstash (managed) | managed durability; **app-tolerant** | 🟢 Низько — губиться черга на момент втрати (прийняті батчі `uplink`, сповіщення — §5.4); нонси анти-повтору й rate-limit лічильники починаються з нуля |
| Schema | `db/structure.sql` (git) | git | 🟢 Низько — у репозиторії |

---

## 2. Cloud SQL — backup + HA (фактична конфігурація)

З `terraform/database.tf` + `variables.tf` (defaults):

| Параметр | Значення | DR-роль |
|---|---|---|
| `point_in_time_recovery_enabled` | `true` | Відновлення на будь-яку секунду в межах вікна WAL |
| `transaction_log_retention_days` | `7` **(pre-fleet)** · ціль `30` | Глибина ПОСЕКУНДНОГО PITR. ⚠️ Значення привʼязане до **едиції**, а не до нашої планки: `ENTERPRISE` приймає 1–7 (API: «must be between 1 and 7»), 30 днів існують лише на `ENTERPRISE_PLUS`, що приймає виключно `db-perf-optimized-*` тири (~4× ціна). Едиція підвищується **на місці**, тож ціль не скасована — вона gated. Покриття 30 днів дає рядок нижче й воно НЕ рухається |
| daily backup `start_time` | `03:00` | Щоденний snapshot |
| `retained_backups` | `30` (COUNT) | 30 останніх snapshot'ів |
| `availability_type` | `REGIONAL` (default) | **HA з автоматичним failover** між зонами |
| `deletion_protection` | `true` (default) | 🔴 **Захистів ДВА під одним словом, і цей рядок роками описував лише перший.** (1) мета-аргумент Terraform на `google_sql_database_instance` — спиняє **виключно** `terraform destroy`, про GCP не знає нічого; (2) `settings.deletion_protection_enabled` — API-рівневий прапорець Cloud SQL, і **лише він** спиняє `gcloud sql instances delete`, кнопку в консолі та прямий виклик API. Виміряно на живому інстансі 2026-08-31: другий стояв `false`, тобто база з усіма продовими даними знімалась однією командою при бездоганному першому. Обидва тепер на `var.enable_deletion_protection`. ⊥ **На `google_compute_instance` слово те саме, а механізм ІНШИЙ:** там аргумент мапиться прямо в API, тож один прапорець покриває обидва шляхи — обидві VM теж стояли `false` і тепер закриті. ⚠️ Із Фазою ∅ не конфліктує: та ЗУПИНЯЄ компʼют, не видаляє |
| `db_read_replica_count` | `0` (default) | Read-репліки вимкнені (увімкнути для read-scaling, не для DR) |
| `disk_autoresize` | `true` | Запобігає full-disk outage |

> **Наслідок (ЦІЛЬ, не чинний деплой — обидві осі оверрайднуті, врізки нижче):** production має zone-failure resilience (REGIONAL auto-failover, ~хвилини) + 30-денне вікно PITR. ⚠️ Застереження «на default-конфігу» тут НЕ рятує: `transaction_log_retention_days` зашито в `database.tf`, тож 7 днів є і дефолтом теж. Read-репліка (`failover_target = false`) — НЕ для DR, лише read-scaling.

> ⚖️ **ЧИННА ЕДИЦІЯ — `ENTERPRISE`, і обіцянка 30 днів НЕ знята, а РОЗВЕДЕНА ЗА ФАЗОЮ** (founder 2026-08-31). Формулювання власника: «на production і canopy якщо буде по-різному, то обіцянку в DR ми не порушимо». ⚠️ Поправка від заліза, без якої це нездійсненне: інстанс Cloud SQL **ОДИН** на обидва слоти (він несе `production` + `canopy` + cache/cable — [`06_01`](06_01_Deployment_Kamal_Terraform)), а `edition`, тир і глибина PITR є властивістю **ІНСТАНСУ**, не бази. Отже «по-різному» досяжне не одночасно, а **в часі**. 🔑 Тому це НЕ пониження планки: `30` лишається ціллю для проду З ДАНИМИ, а `7` є оголошеним pre-fleet-станом при нулі дерев і нулі користувачів. ⛔ **Подія підвищення названа й та сама, що в ZONAL-врізці — перший живий аплінк**: до нього посекундне вікно захищає порожню базу. Хід: `edition = ENTERPRISE_PLUS` + тир `db-perf-optimized-*` (підвищення на місці, з рестартом) → `transaction_log_retention_days = 30` → підняти поріг гейта назад. Стан і виконавець — [`00_07`](00_07_Action_Plan_Tracker) `DR.1`. ⊕ **Що НЕ втрачено вже сьогодні:** `retained_backups = 30` не рухається, тобто 30 днів точок відновлення є; коротшає лише вікно, в якому відновлення посекундне.

> ⚖️ **ЧИННИЙ ДЕПЛОЙ — `ZONAL`, оверрайдом у **комічений** `terraform/posture.auto.tfvars` (founder 2026-08-31).** Дефолт у `variables.tf` лишається `REGIONAL`, тож `database_dr_posture_spec` зелений за побудовою — він судить КОМІЧЕНУ поставу, і сам оголошує оверрайд «an explicit operator act». 🔑 **Розділення, на якому стоїть присуд: `availability_type` купує БЕЗПЕРЕРВНІСТЬ, а не збереження.** Проти ВТРАТИ стоїть `backup_configuration` — PITR, 30-денні транзакційні логи, 30 щоденних бекапів — і жодного з них цей оверрайд не торкається. Підстава: при нулі підключених вузлів і нулі користувачів авто-failover захищає нікого, а коштує ~$115/міс (виміряно проти прайс-листа: REGIONAL подвоює і vCPU/RAM, і диск). ⛔ **Подія повернення названа, і це ПОДІЯ, не дата — перший живий аплінк із реального заліза:** саме тоді простій уперше починає коштувати не нашого часу, а свідчення дерева. Строк тут несучий за тією ж підставою, що й у §Admin-Role Split розчиненої `05_03` [⊕ 2026-12-16: ця підстава стоїть під заголовком «Стоячі повноваження» тієї ж сторінки] [⊕ 2026-12-21: `05_03` розчинено — реєстр із цією підставою тепер [`05_04` — Стоячі повноваження](05_04_Ethereum_L1_State_Anchor)]: право без названого строку повернення перестає бути довіреним ([`00_05 §7`](00_05_AI_Native_Operating_Model), амана). Стан і виконавець — [`00_07`](00_07_Action_Plan_Tracker) `DR.1`.

> **Posture-guard [DR.1]:** живу поставу звірено з `database.tf` по СЕМИ осях 2026-08-31 (дрейфу нуль), далі її стереже `Ops · TF Drift`; `spec/deploy/database_dr_posture_spec.rb` стверджує ці мінімуми (PITR=true · WAL ≥ 7 [pre-fleet-підлога, ціль 30 — див. врізку] · retained ≥ 30 · дефолт `db_availability_type` не-ZONAL) проти `terraform/database.tf` у CI — тихе пониження DR-постури (disable PITR / cut retention / ZONAL) падає до деплою, а не спливає постінцидентно; live-vs-tf дрейф ловить окремий `Ops · TF Drift`.

---

## 3. RTO / RPO targets

| Сценарій | RPO (макс. втрата даних) | RTO (час відновлення) |
|---|---|---|
| Zone failure (1 зона GCP) | 0 | ~хвилини (REGIONAL auto-failover) — ⚠️ **лише за REGIONAL; чинний деплой ZONAL, тож тут RTO = час ручного відновлення з бекапа**, див. врізку нижче |
| Data corruption / bad migration | ≤ 5 хв (PITR WAL) | ≤ 1 год (PITR restore + redeploy) |
| Instance loss | ≤ 5 хв (PITR) | ≤ 1 год |
| Region loss (вся `europe-west1`) | ≤ 24 год (останній snapshot, якщо WAL у тому ж регіоні) | ≤ 4 год — ціль, не вимір: §5.3 не проганявся (новий стан з імпортом + restore + redeploy) |
| On-chain state (корені якоря) | 0 (immutable) | N/A |

> ⊕ **2026-12-04 — W1** (⚖️ «П4 — W1», [`01_03 §4`](01_03_Node_Rulings)): мінт, гаманець і рядки грошових транзакцій знято, тож токен-балансів, які БД проєктувала з ланцюга, більше немає. БД-втрата бʼє по **записах дерев, телеметрії й аналітиці**; ланцюг тримає лише корені тижневого якоря — він доводить цілісність відновленого, але вмісту не відновлює.

---

## 4. Незамінні master-ключі (НЕ в Cloud SQL backup!)

`SECRET_KEY_BASE` та `PROVISIONING_MASTER_KEY` **не зберігаються** у жодному автоматичному backup (GitHub Secrets значень не віддає, не в БД). Їх втрата незворотна:

- **`SECRET_KEY_BASE`** → усі сесії й кожен `generates_token_for`-токен недійсні. Recovery: нова випадкова value = примусовий вихід усіх користувачів і мертві reset-лінки, не втрата даних. ⚠️ `RAILS_MASTER_KEY` до незамінних НЕ належить: vault ніколи не тримав Web3-ключів чи HMAC-секретів (єдиний ключ у ньому — `secret_key_base`), а з 2026-09-02 master-key і в деплой не їде (SEC.22 Phase-2): втрата `config/master.key` = регенерація порожнього vault.
- **`PROVISIONING_MASTER_KEY`** → HKDF-корінь per-device AES. Втрата: вже прошиті Soldier/Queen працюють (ключі у Flash), але **нове provisioning неможливе** і backend не деривує ключі для replay-перевірки нових пристроїв.
- **AR-encryption трійка** (`ACTIVE_RECORD_ENCRYPTION_*`) → `hardware_keys` і `users.otp_secret` · `users.recovery_codes` нечитні назавжди (§1).

**Процедура (👤, DR.1):** обидва ключі й AR-encryption трійка (третій клас незамінного — §1) — у password manager / Vault (offline-копія в сейфі для founder-level). Ротація — [`06_04 §5.2`](06_04_Secrets_Checklist).

---

## 5. Restore Runbooks

### 5.1 Point-in-time restore (corruption / bad migration)
```bash
# Відновити у НОВИЙ інстанс на момент ДО інциденту (не перезаписує prod):
gcloud sql instances clone silken-db silken-db-restored \
  --point-in-time '2026-05-29T02:55:00Z'
# ⚠️ ДО перемикання нижче — §5.8: зупинити job і перенести зі старого інстансу ключі пристроїв, сесії прошивки та вікна анти-повтору.
# Перевірити дані → за потреби вписати приватний IP restored-інстансу у ДВА місця: `POSTGRES_HOST` у config/deploy.yml (env.clear, не секрет) → redeploy;
# і той самий рядок у /etc/silkennet/coap.env на Ingress Anchor → `sudo systemctl restart coap-daemon` (файл створюється раз, terraform його не оновить), інакше poll-відповіді Королевам ідуть зі старого інстансу.
```

**Останній крок будь-якої відмови бази — черга `uplink`.** Батчі, які Королеви вже вважають доставленими (ACK 2.04 потребує лише Redis), чекають у Retry до 16 год і після повернення бази доходять самі: відмова на секунди коштує секунд, до години — ще до 8 хв, на вісім годин — до 16, під край вікна — до 23 (пауза 5 хв плюс джитер Sidekiq, що росте з кожним повтором). Відмова довша — вони в DeadSet: `/sidekiq` → Dead → **Retry** поіменно для `UnpackTelemetryWorker`, `DeviceEventWorker`, `GatewayTelemetryWorker` (не «Retry All»). ⛔ Після `drop` + `reseed` не повторювати: аргументи адресують стару базу (скіл `deploy` §Gotchas #21).

### 5.2 Terraform state recovery
```bash
# State у GCS з versioning (S5.6). Відкат до попередньої версії:
# ⚠️ `gcloud storage`, не `gsutil`: під корпоративним TLS-проксі gsutil зависає мовчки (свій CA-стор, drill 2026-09-02)
gcloud storage ls -a 'gs://silken-net-terraform-state/**'   # знайти попередній generation (стан лежить під prefix terraform/state/)
gcloud storage cp 'gs://silken-net-terraform-state/terraform/state/default.tfstate#<GEN>' \
          gs://silken-net-terraform-state/terraform/state/default.tfstate
# Або terraform state pull/push. Lock: terraform force-unlock <LOCK_ID> при stuck lock.
```

### 5.3 Region loss (full rebuild)

⛔ **Змінити `region` і зробити `terraform apply` у наявному стані не можна** — так цей крок і читався до 2026-12-24. (а) Стану не прочитати: бакет `silken-net-terraform-state` і ключ, яким він зашифрований, лежать у тому ж `europe-west1`. (б) Навіть із копією стану план обірветься: keyring дисків привʼязаний до регіону, а обидва ключі в ньому несуть `prevent_destroy` (`terraform/kms.tf`); за ними — `deletion_protection` на Cloud SQL і обох VM. (в) А зняти захисти означає ЗАМІНИТИ Cloud SQL, тобто знести інстанс, із чиїх бекапів бере базу крок 2. Тож стан новий, а старий інстанс не чіпають, доки крок 2 не відновив базу. Рецепт складено з коду й документації GCP, не проганявся ([`00_07`](00_07_Action_Plan_Tracker) DR.1).

1. **Нова інфра з нового стану:**
   - бакет і ключ стану в живому регіоні — `terraform/bootstrap.sh` з іншими `REGION` і `BUCKET_NAME` (старе імʼя зайняте); те саме імʼя бакета — у `backend "gcs"` (`terraform/main.tf`) і в `deploy_tf_state` (`terraform/iam.tf`); тоді `terraform init -reconfigure`;
   - `region` і `zone` — у коміченому `terraform/posture.auto.tfvars`: він перебиває дефолти `variables.tf`;
   - два імені старого регіону зайняті, тож нові ресурси дістають інші: інстанс `silken-db` (`terraform/database.tf`) і діапазон підмережі `10.0.0.0/20` (`terraform/vpc.tf` — в одній VPC підмережі не перетинаються);
   - що регіону не має, втрату пережило, тож його імпортують (`terraform import`), інакше `apply` упреться в «already exists»: VPC, правила фаєрвола, `silken-net-private-ip` і пірінг Service Networking, сервісний акаунт, кастомна роль, WIF-пул із провайдером, фільтр логів; бюджет не впреться, а задвоїться;
   - `terraform plan` без жодного `destroy` → `terraform apply`: Cloud SQL + Ingress Anchor + **app-хост** (`silken-net-app`; без нього крок 4 не має куди їхати — [OPS.37] 2026-08-30).
2. Відновити базу з бекапу старого інстансу в новий: `gcloud sql backups restore <BACKUP_ID> --backup-instance=silken-db --restore-instance=<новий>` — дані нового інстансу він перезаписує. Бекапи лежать поза регіоном (мультирегіон — дефолт, `location` у `database.tf` не задано), журнали PITR — ні.
3. Відновити секрети ([`06_04`](06_04_Secrets_Checklist)) + master-ключі (§4) у GitHub Secrets. Окремо заповнити `/etc/silkennet/coap.env` нового анкера: terraform кладе туди заглушки, і доки вони стоять, CoAP-демон не стартує (`PROVISIONING_MASTER_KEY` туди не вписувати). ⛔ У `.kamal/secrets-common` значень не вписувати: файл у git і тримає лише мапу імен `$VAR`.
4. У `config/deploy.yml` замінити прибите до старого регіону — `POSTGRES_HOST`, `registry.server`, `--zone` у `ssh.proxy_command`, — а в `.github/workflows/deploy-production.yml` і `deploy.yml` — хост реєстру `europe-west1-docker.pkg.dev`; далі `kamal deploy` (production).
5. ~~Backend re-індексує on-chain стан (баланси з Polygon)~~ — ⚫ знято зрізом W1: балансів немає; звір відновлене з останнім підтвердженим коренем якоря ([`05_04`](05_04_Ethereum_L1_State_Anchor)).
6. §5.8 — ключі дерев і Королев, вікна анти-повтору й номери прошивок, доки Королеви ще не дістаються нового анкера; тоді оновити DNS A-запис → новий `ingress_ip`.

### 5.4 Redis loss (Upstash production · self-hosted canopy)
⊕ **Canopy** (self-hosted Kamal-accessory на app-хості, ⚖️ 2026-09-03 [`00_07`](00_07_Action_Plan_Tracker) INF.28): AOF на диску хоста, керованої durability немає — втрата хоста = втрата черги canopy й testnet-nonce-ів [⊕ 2026-12-24: локу nonce мінту в Redis із W1 немає — з нонсів губляться лише анти-повторні QATT і M2M], і це прийнято як staging-ціна; відновлення = `kamal accessory reboot redis -d canopy` (порожній стан) + redeploy; пароль живе в `CANOPY_REDIS_URL` і в `coap.env` анкера — ротація = обидва + `kamal accessory reboot`. Production ↓ без змін.

Відновлювати нема з чого, і частина роботи губиться: прийняті, ще не розпаковані батчі `uplink` (Королева звільнила їх по ACK 2.04) і вже поставлені в чергу сповіщення БД не перепоставить ([`00_07`](00_07_Action_Plan_Tracker) ARCH.59); нонси анти-повтору QATT/M2M і лічильники Rack::Attack починаються з порожнього. Новий `REDIS_URL` вписати у ДВА місця: `/etc/silkennet/coap.env` анкера + `sudo systemctl restart coap-daemon` (доти інтейк стоїть) і секрет + redeploy (Kredis читає його як є — `config/redis/shared.yml`; `KREDIS_REDIS_URL` окремо **не** задавати, перебило б фолбек). ⚠️ Новий інстанс заводь у `europe-west1` — same-region із Cloud SQL є чинною властивістю, і втратити її можна мовчки ([`06_01 §Redis Isolation Strategy`](06_01_Deployment_Kamal_Terraform)).

### 5.5 DEFAULT-партиція заблокувала обслуговування (`PartitionMaintenanceWorker` падає щодня)

**Симптом:** `sn-alert-partition-default-occupied` (`silkennet_partition_default_occupied > 0`) АБО `sn-alert-partition-maintenance-failed` разом із логом «DEFAULT-лист уже тримає рядки цього місяця». У Sentry — `PG::CheckViolation: updated partition constraint for default partition … would be violated by some row`.

🔴 **Ретраї цього НЕ виправляють, і в цьому вся різниця з рештою збоїв воркера.** Щойно в DEFAULT-лист осів рядок місяця N, `CREATE TABLE … PARTITION OF … FOR VALUES` для місяця N падає **назавжди**: нова партиція звузила б constraint DEFAULT-листа, а той уже містить рядок, який туди не влізе. Стан сам не змінюється, тож кожен добовий прогін падає на тому самому місці. **Каскад:** прохід зупиняється на першій проблемній таблиці, отже партиції НАСТУПНОГО місяця для решти таблиць теж не створюються — і наступного місяця вони почнуть писати в свій DEFAULT так само; а `sample_growth_gauges!` стоїть після циклу, тож [`06_03`](06_03_Prometheus_Observability)-гейджі росту ЗАМЕРЗАЮТЬ (їх свіжість стереже `sn-alert-partition-sampler-stale`).

⛔ **Порядок несучий:** створити партицію ДО `DETACH` неможливо — це і є сам дефект.

```sql
-- 1. Які місяці осіли (partition key = created_at). Повторити для кожної
--    таблиці, чий гейдж = 1: telemetry_logs · gateway_telemetry_logs (blockchain_transactions знято зрізом W1)
SELECT date_trunc('month', created_at) AS month, count(*)
FROM telemetry_logs_default GROUP BY 1 ORDER BY 1;

-- 2. Відчепити DEFAULT. ⚠️ Бере ACCESS EXCLUSIVE на БАТЬКА — короткий стоп записів
--    у цю таблицю. На pg17 доступний DETACH ... CONCURRENTLY (не можна в транзакції).
ALTER TABLE telemetry_logs DETACH PARTITION telemetry_logs_default;

-- 3. Створити відсутні місяці — по одному на КОЖЕН рядок кроку 1
CREATE TABLE telemetry_logs_y2026m09 PARTITION OF telemetry_logs
  FOR VALUES FROM ('2026-09-01 00:00:00') TO ('2026-10-01 00:00:00');

-- 4. Перелити й спорожнити відчеплений лист
INSERT INTO telemetry_logs SELECT * FROM telemetry_logs_default;
DELETE FROM telemetry_logs_default;

-- 5. Причепити назад — інакше наступний INSERT поза відомими місяцями впаде
--    з «no partition of relation … found for row»
ALTER TABLE telemetry_logs ATTACH PARTITION telemetry_logs_default DEFAULT;
```

⚠️ **`DELETE` кроку 4 не є порушенням [DOC.8]** ([`04_01 §3`](04_01_Data_Models_and_Entities), картка `TelemetryLog` — «ретеншн робить ВИКЛЮЧНО дроп партицій»): рядки не зникають, вони переїхали на крок раніше, а таблиця на цьому кроці вже **відчеплена** від `telemetry_logs`. Заборона стосується ретеншну за ВІКОМ, а не переливання.

⊕ **Швидший шлях, коли крок 1 дав рівно ОДИН місяць:** відчеплений лист можна не переливати, а перейменувати й причепити як місячну партицію (`ALTER TABLE … RENAME TO telemetry_logs_y2026m09` → `ATTACH PARTITION … FOR VALUES FROM … TO …`), тоді ж створивши новий порожній DEFAULT. Дешевше на великому обсязі; на мішанині місяців незастосовне.

**Профілактика — прилад, а не пильність:** `silkennet_partition_default_occupied` світиться ще ДО того, як настане місяць заблокованої партиції, тобто дає вікно на реакцію. Дім гейджа — [`06_03 §2.8`](06_03_Prometheus_Observability), причина існування — [`00_07`](00_07_Action_Plan_Tracker) ARCH.70. ⊕ На холодному шляху слотів, де сід доречний (dev · canopy), причину знято в коді: `db/seeds.rb` кличе воркер одразу після Кенозису й перед першим записом (носій позиції — `spec/deploy/seeds_production_guard_spec.rb`); production сіду не має — там порядок лишається кроком рунбука ([`06_01`](06_01_Deployment_Kamal_Terraform) Pre-Flight, кроки 7–8).

### 5.6 Напівзасіяний слот після впалого `db:prepare` (create → schema:load → seed НЕ атомарні)

Виміряно на першому буті canopy 2026-09-02: сід упав (порожня cache-база — [`06_01`](06_01_Deployment_Kamal_Terraform) Pre-Flight крок 7), контейнер під `set -e` вийшов, Docker (`unless-stopped`) перезапустив його, і друга спроба застала базу «існуючою» — лише міграції, без сіду й без schema:load: `SystemParameter`=1, `User`=0, kamal-proxy healthy на `/up`. Такий слот ЗАВЖДИ здоровий для healthcheck'а і ніколи не досіється сам.

**Відновлення (staging — canopy):** чесний холодний шлях — скинути ТРИ бази й редеплоїти:

```bash
gcloud compute ssh silken-net-app --tunnel-through-iap --zone europe-west1-d --project silkennet \
  --command 'C=$(sudo docker ps --format "{{.Names}}" | grep web-canopy | head -1); \
             sudo docker exec -e DISABLE_DATABASE_ENVIRONMENT_CHECK=1 "$C" bin/rails db:drop'
gh workflow run deploy.yml        # entrypoint: create → structure.sql ×3 → seed
```

Альтернатива без дропу — `db:schema:load:cache db:schema:load:cable db:seed` у тому ж контейнері (сід починається з Кенозису, тож дані однаково перезаписуються). **Production:** рецепт НЕ застосовний — `db/seeds.rb` там fail-closed, bootstrap = [`OPS.38`](00_07_Action_Plan_Tracker) (`governance:bootstrap`, його кличе `.kamal/hooks/post-deploy` після кожного деплою).

### 5.7 Логічний бекап ОДНОГО слоту: export → drop → import (staging drill, DR.1)

⚠️ PITR/клон (§5.1) відновлює ІНСТАНС, а слоти ділять один `silken-db` — «відкотити canopy» клоном означало б відкотити й production. Одиниця відновлення слоту — БАЗА, і для неї Cloud SQL має лише логічний шлях: `gcloud sql export sql … --database=<db>` у GCS-бакет → `import sql`. Це не PITR (RPO = момент експорту) і не покриває `_cache`/`_cable` — ті відтворює `db:prepare` зі `structure.sql` на редеплої.

```bash
# 0) бакет для дампів (раз; створення ресурсу = 👤) + право ІНСТАНСУ писати в нього
gcloud storage buckets create gs://silkennet-sql-dumps --location=europe-west1 --uniform-bucket-level-access
SA=$(gcloud sql instances describe silken-db --format='value(serviceAccountEmailAddress)')
gcloud storage buckets add-iam-policy-binding gs://silkennet-sql-dumps --member="serviceAccount:$SA" --role=roles/storage.objectAdmin
#    ✅ крок 0 виконано 2026-09-03 (бакет у europe-west1, uniform access; бінд SA інстансу) — не перевиконувати:
#    `create` на зайняте імʼя падає, а другий бінд лише дублює запис політики
# 1) експорт ОДНОГО слоту (--offload = serverless-експорт, без навантаження на інстанс)
gcloud sql export sql silken-db "gs://silkennet-sql-dumps/canopy-$(date -u +%Y%m%dT%H%M).sql" --database=silken_net_canopy --offload
# 2) парність ДО дропу (runner-форма 06_01 Фаза 4): users/trees/system_parameters + max(created_at)
# 3) дроп баз слоту — §5.6 (db:drop у web-контейнері canopy з DISABLE_DATABASE_ENVIRONMENT_CHECK=1); ⚠️ `_cable` не впаде
#    (ObjectInUse — сесія живого контейнера), і це не заважає: імпорт цілить у primary (drill #2, §6)
# 4) порожня база з тим самим імʼям → імпорт (дамп несе і схему, і дані)
gcloud sql databases create silken_net_canopy --instance=silken-db
gcloud sql import sql silken-db gs://silkennet-sql-dumps/canopy-<stamp>.sql --database=silken_net_canopy
# 5) redeploy (gh workflow run deploy.yml): entrypoint досіє _cache/_cable зі structure.sql; сід НЕ біжить (база існує)
# 6) парність із кроком 2 → drill зараховано; далі — другий дроп і свіжий сід (склад — шапка `db/seeds.rb` + `00_07` OPS.38; ⛔ НЕ DR.1 — той сам указує сюди, і пара замикалась у кільце)
```

🔒 Стелі: (а) власник обʼєктів після імпорту — контекст імпортера, звір `\dt` owner проти `silken_net`, інакше перша міграція впаде на правах; (б) експорт — знімок ОДНОГО моменту без WAL: усе, що прийшло між кроками 1 і 3, втрачено свідомо (staging); (в) `gcloud sql export` після ~10 хв так само друкує клієнтський таймаут, як `clone` у §6 — вердикт із `gcloud sql operations describe`.

---

### 5.8 Ключі дерев і Королев після відновлення БД — епоха, DLFC, номери прошивок (FW.17)

Будь-яке відновлення в точку, давнішу за останній re-provision, ротацію ключа чи видану адресну команду (§5.1 PITR, §5.3, §5.7), лишає базу позаду пристроїв, і наслідки тихі:
- **епоха / версія ратчета:** дерево, re-provision-нуте чи ротоване після точки бекапу, тримає ключ, якого рядок не знає — кожен кадр падає на MIC обома ключами ([`03_05 §3.8`](03_05_Hardware_Symmetric_Crypto_and_Security)), P0 `sn-alert-ccm-mic-fail` каже лише, що ключ не той, а котре дерево — рядок логу `MIC verification failed chunk=<hex>`;
- **DLFC:** пристрій уже прийняв лічильники, яких бекап не бачить — команду з меншим Солдат відкидає, а кадр ротації, що перевидається тим самим кадром, не відкриється ніколи ([`03_05 §2.5`](03_05_Hardware_Symmetric_Crypto_and_Security)).
- **вікно анти-повтору CCM [SEC.40]:** відновлене вікно не памʼятає кадрів, прийнятих після точки бекапу, і без фенса їхній повтор пройде як новий кадр — у журнал і в лист якоря ([`03_05 §2.1`](03_05_Hardware_Symmetric_Crypto_and_Security)).
- **реєстрація біля дерева [SEC.3]:** дерево, яке зареєстрували після точки бекапу, вертається сплячим і без координат ([`04_01 §2`](04_01_Data_Models_and_Entities)) — сторож тиші його не стереже, і в число якоря воно не входить; крок 5.
- **свідок майстер-ключа [SEC.3]:** він лежить на сесіях прошивки (`provisioning_sessions.master_key_check`, [`03_06 §3`](03_06_Factory_Flashing_and_Key_Provisioning)), тож після ротації, якої бекап не бачив, справжній майстер виглядає чужим, а відкликаний проходить.

**Старий інстанс ще живий (§5.1 клонує в НОВИЙ)?** Тоді перенеси з нього `hardware_keys`, `provisioning_sessions`, `ccm_replay_windows` і `replay_nonces` (якщо інцидент не зіпсував саме їх): ці рядки знають усе, що було після точки бекапу, тож кроків 1, 1б, 2 і 3 не треба. Пристрій, якого бекап не знає, заведи після перемикання без ключа, бо ключ уже перенесено: дерево — самим `resolve!` кроку 0а, Королеву — `Gateway.create!(uid: "<uid>", cluster_id: <id>, config_sleep_interval_s: 3600)`. Порядок несучий:
1. Зупини job-контейнер — `sudo docker stop -t 30 <job-контейнер>` на хості (дорога до нього — [`06_01 §Kamal`](06_01_Deployment_Kamal_Terraform); типових 10 с мало: Sidekiq завершує взяті батчі до 25 с, а вбитий губить їх). Решта дочекається в черзі Redis. До кінця перемикання не ший, не реєструй і не ротуй пристроїв. Інакше записаного після дампа нова база не знатиме: кадр, який job прийняв за цей час, пройде вдруге, а перепрошите за цей час дерево оглухне.
2. `pg_dump --data-only -t hardware_keys -t provisioning_sessions -t ccm_replay_windows -t replay_nonces` зі старого; ті самі таблиці в новому спорожни й завантаж. ⚠️ Сесія посилається на оператора й супервайзера (`users`, зовнішні ключі): кого завели після точки бекапу, того спершу поверни з тим самим `id`, інакше таблиця не ляже зовсім.
3. Перемкни застосунок (§5.1): редеплой підніме job уже на новій базі.

```bash
# 0. PROVISIONING_MASTER_KEY — у середовищі задачі (§4): ключі деривуються в процесі й не друкуються.
# 0а. Дерева, яких бекап не знає, — уперше прошиті після його точки (протокол станції: UID і кластер є в друку
#     їхнього factory:flash, порода — TREE_FAMILY_ID партії; кластера теж немає — спершу стеля (д)). Стенд не
#     потрібен: ключ нульової епохи виводиться з майстра, вищу знайде крок 2. Саме першими: кроки 1 і 1б
#     бачать лише рядки, які вже є. Дерево народиться сплячим — будить його крок 5.
#     Runner, а не консоль, бо provision повертає ключ:
bin/rails runner 'HardwareKeyService.provision(FactoryFlashing::TreeResolver.resolve!(uid_hex: "<UID>", cluster_id: <id>, tree_family_id: <id>))'
# 1. DLFC — до першого poll-у Королев після відновлення. MARGIN > числа адресних команд,
#    виданих після точки бекапу, і ≤ 65 535 (Солдат реконструює 16 біт ефіру):
bin/rails keys:bump_dlfc MARGIN=1024
# 1б. [SEC.40] Вікна анти-повтору CCM — теж до першого флашу Королев. FRAMES > числа кадрів, які
#     дерево могло передати після точки бекапу (вік бекапу ÷ найкоротший інтервал TX + запас):
bin/rails keys:fence_ccm_window FRAMES=512
# 2. Глухі дерева — за логом MIC-фейлів. Для кожного DID — запис із НАЙВИЩИМ fc=, бо його FC стане підлогою
#    вікна; останнім у лозі буває беклог Королеви чи повтор нападника. Не відкрився — наступний за спаданням:
#    "…DID <DID> fc=<n> MIC verification failed chunk=<62 hex>"
bin/rails keys:probe_epoch FRAME=<hex> AHEAD=4 MAX_VERSION=16   # друкує лише epoch і key_version
# 3. Знайдено — той самий виклик з APPLY=1: рядок переходить на доведений ключ, grace
#    закривається, вікно анти-повтору цієї епохи дістає підлогу на FC кадру, дія йде в аудит-ланцюг
#    (hardware_key_recovered). Крок 1б після цього не повторювати — він заглушив би й чесні дерева:
bin/rails keys:probe_epoch FRAME=<hex> APPLY=1
# 4. [SEC.20] Номери прошивок OTA — за будь-якого відновлення, до першого завантаження нової. Номер
#    контракту на вузлі — id рядка, і база видала б уже роздані вдруге: Солдат бере лише вищий за
#    застосований, а Королева з минулою кампанією в RAM звітує доставку одразу. MARGIN > числа
#    прошивок, завантажених після точки бекапу, і ≤ 126 (CCM-звіт несе номер за модулем 128):
bin/rails keys:bump_firmware_ids MARGIN=100
# 5. Дерева, зареєстровані після точки бекапу, — і ті, які бекап знає, і заведені кроком 0а: те, що вже висить,
#    зареєструй наново формою /provisioning/new. Координати знає старий інстанс, якщо він живий, а ні — той,
#    хто вішав. Перелік (у ньому й плати, які ще в коробці):
bin/rails runner 'Tree.dormant.where(latitude: nil).where.not(silicon_uid_hex: nil).includes(:cluster).each { |tree| puts [ tree.did, tree.silicon_uid_hex, tree.cluster.name ].join("  ") }'
```

**Королева, прошита після точки бекапу** (протокол станції: `✅ Session … completed`). Голос і ротований KEYC у неї випадкові, тож вивести їх нема з чого; рядок править людина, теж через `bin/rails runner`:
- **Рядка немає** — то була її перша прошивка. `HardwareKeyService.provision(Gateway.find_by!(uid: "<uid>"))`: заводський KEYC виводиться з майстра. Немає й самої Королеви — форма `/provisioning/new` з тим самим uid і кластером заведе обидва.
- **У рядку відкритий grace** (`previous_aes_key_hex` непорожній) — її ротували до точки бекапу, а прошили після: на чипі вже поточний KEYC, а Rails говорить попереднім, тож батчі — сміття, а poll дістає 4.01. `HardwareKey.find_by!(device_uid: "<uid>").clear_grace_period!`, без виїзду. Рукою grace Королеви закривають лише тут: доставку ключа доводить друк станції, бо запис про неї відкотився з базою.
- **Голос** — зі старим pubkey у рядку кожен її батч летить у відмову (`sn-alert-qatt-bad-signature`). Pubkey — з друку її `factory:execute` (`QATT pubkey`): `HardwareKey.find_by!(device_uid: "<uid>").register_attestation_key!("<hex>")`; немає друку — `update!(ed25519_public_key_hex: nil)`, і батчі підуть без атестації, як L0.

KEYC, ротований після точки бекапу, повертає лише перепрошивка.

⚠️ **Стелі.** (а) Дерево, що мовчить, чекає свого кадру: без запису з логу перебору нема над чим. Дерево, яке крок 0а пропустив, видно в лозі за DID («не знайдено в реєстрі», а без самого ключа — «missing/invalid LoRa AES-128 key»): та сама команда, а без UID — із `Tree.create_with(cluster_id: <id>, tree_family_id: <id>).find_or_create_by!(did: "<DID>")` замість `resolve!` (ключ виводиться з DID, паспорт привʼяже наступна прошивка); за нею `keys:bump_dlfc DID=<DID>` і `CcmReplayWindow.fence_epoch!(device_uid: "<DID>", key_epoch: 0, frame_counter: <FRAMES кроку 1б>)`, бо сам 1б удруге не запускають. ⛔ Перепрошивати ні глухе, ні невідоме бекапу дерево доти не можна: епоху нового ключа рахують від рядка, тож на чип ліг би той самий KEYL із якорем FC на 1 — повтор нонса CCM ([`03_05 §2.1`](03_05_Hardware_Symmetric_Crypto_and_Security)). Кадру не діждався — лише з `EPOCH_FLOOR=100` до `factory:execute`: число мусить бути вище за будь-яку епоху, до якої дійшов флот. (б) MARGIN, менший за число команд після бекапу, лишає частину команд невідкритими; а якщо він перевищить їх на понад 65 535, Солдат реконструює хибне вікно. (в) Перебір судить лише вікно `AHEAD`/`MAX_VERSION`: «не знайдено» означає «поза вікном або чужий кадр», а не «ключ втрачено». (г) Фенс SEC.40 піднімає підлогу й для чесних кадрів: дерево мовкне, доки його FC не перевищить її, а дерево, провіжнене до SEC.41 й без жодного кадру до точки бекапу, фенс не покриває. (ґ) У drill (§6) цей крок ще не проганявся. (д) Кластер, створений після точки бекапу, відтворюй із ТИМ САМИМ `id`: він — сіль KEYB і печатки OTA, і під іншим прошиті вузли кластера глухі. (е) Ключі анти-повтору (`replay_nonces`) повертає лише живий старий інстанс. З мертвим конверт канарки, прийнятий після точки бекапу, пройде ще раз, бо строку його підпис не має (`DeviceEventWorker::NONCE_TTL`): хибна критична тривога з листом, даних вона не псує. (є) Свідка майстер-ключа з мертвим старим інстансом повертає лише прошивка: першу плату після ротації, якої бекап не бачив, оголошують `NEW_MASTER_ACK=<device_uid>`. До неї станція мовчки прийме й відкликаний ключ, тож її ключ звір зі сховищем сам, а OTA кластера стоїть (`foreign_master_key`), доки під чинним майстром не дошито його дерево. Код — `Security::KeyEpochProbe` + `lib/tasks/keys.rake` ([`04_02`](04_02_Business_Logic_and_Services)).

## 6. DR Drill (👤, DR.1 — обов'язково перед mainnet)

Щоквартально проганяти §5.1 (PITR clone у throwaway-інстанс) + §5.2 (state-version rollback) + §5.7 (логічний бекап слоту, повний цикл) + §5.8 (відкат епохи ключа й DLFC, `Security::KeyEpochProbe`) на staging. Фіксувати фактичні RTO/RPO vs цілі §3. Неперевірений backup = відсутній backup.

⊕ 2026-12-24: доки стоїть Фаза ∅ ([`06_01`](06_01_Deployment_Kamal_Terraform)), staging зупинено, тож квартал рахують від підйому, після якого стек лишають стояти, і перший drill після нього бере всі чотири. Підйом 2026-12-25 був репетицією на 32 хв ([`06_01 §Фаза ∅`](06_01_Deployment_Kamal_Terraform)): drill-у не ніс, відліку не починає. §5.8 ще не проганявся: його крок 2 потребує запису з логу MIC-фейлу, а на staging джерела такого запису немає: симулятор шле кадри чинним ключем, тож потрібен кадр дерева, чий ключ розійшовся, — зібраний `Cryptography::LoraCcm.encrypt` вручну.

**Drill #1 — 2026-09-02, staging (canopy-дані у тому ж `silken-db`):**
- §5.1: `gcloud sql instances clone silken-db silken-db-drill --point-in-time=<now−10 хв>` → операція `CLONE` 15:57:44Z → 16:08:44Z, тобто **RTO 11:00 до `RUNNABLE`** (тир `db-custom-1-3840`, ZONAL) проти цілі §3 «≤ 1 год»; у клоні всі шість баз, парність рядків із живим інстансом точна (`users`/`trees`/`system_parameters` і той самий `max(created_at)`), тобто **RPO на обраній точці = 0**. Клон успадковує `deletionProtectionEnabled=true` — зняття = `patch --no-deletion-protection`, потім `delete` (зроблено того ж вечора; сумарний слід у білінгу ≈ 2 год тиру `db-custom-1-3840`).
- ⚠️ `gcloud sql instances clone` після ~10 хв друкує «**failed** … taking longer than expected» — це клієнтський таймаут, операція живе; вердикт і RTO читай із `gcloud sql operations describe <op>` (`status`/`startTime`/`endTime`), не з CLI.
- §5.2 — половина: versioning увімкнено фактично (десять версій `terraform/state/default.tfstate`), передостання витягується `gcloud storage cp 'gs://…/default.tfstate#<generation>'` і парситься валідним стейтом (`serial`, той самі 58 ресурсів). **Витягти ≠ відкотити:** `terraform apply` із витягнутої версії не проганявся — наступний drill робить його на throwaway-стеку. `gsutil` під корпоративним TLS-проксі зависає (не читає CA-конфіг gcloud) — бери `gcloud storage`.
**Drill #2 — 2026-09-03, staging, §5.7 (логічний бекап ОДНОГО слоту, canopy):**
- Повний цикл: `export sql --offload` (06:46Z, ~312 kB) → парність ДО (`users`/`trees`/`clusters`/`system_parameters`, 08:57Z) → `db:drop` у web-контейнері → `databases create` + `import sql` (~1 хв) → redeploy (`db:prepare` відтворює `_cache`, сід НЕ біжить, бо primary існує) → парність ПІСЛЯ ідентична (09:21Z). **RPO на обраному дампі = 0; RTO ≈ 16 хв wall-clock від дропу до `/ready→200`** (включно з руками власника й одним CI-деплоєм) проти цілі §3 «≤ 1 год».
- ⚠️ `db:drop` із web-контейнера НЕ дропає `_cable` (`PG::ObjectInUse` — живий контейнер тримає сесію Action Cable); primary і `_cache` падають, і для drill-у цього досить: імпорт цілить у primary, `_cable` зберігає схему. Рядок «дроп трьох баз» у §5.6/§5.7 читай як «двох + зайнята `_cable`».
- Крок 6 (другий дроп + свіжий сід) виявив ДРУГУ стелю, не DR-ову: холодний entrypoint (create → structure ×3 → сід) тривав ~4,5 хв до старту Puma, а kamal-proxy чекає `deploy_timeout` (дефолт 30 с) — контейнер із ДОПИСАНИМ сідом убито «target failed to become healthy», база лишилась засіяною, старий контейнер її обслуговував. Теплий бут теж не вкладався (entrypoint ≈ 30 с + проба раз на 10 с). Лік — `deploy_timeout: 360`, з 2026-12-24 у базовому `config/deploy.yml`, тобто для обох слотів: доти він стояв лише в canopy, і production їхав би з 30 с ([`00_07`](00_07_Action_Plan_Tracker) OPS.37 HEALTHCHECK-⚖️ дістав виміряну інстанцію).
- ⚠️ Свіжий сід починається з Кенозису, тож дроп + сід стирає й **super_admin власника** (парність після: `users` 6 → 5) — це не дефект, а конструкція OPS.38 (сід його не створює); після кожного re-seed повторюй runner-рецепт [`06_01 §Kamal`](06_01_Deployment_Kamal_Terraform) (`OWNER_EMAIL` → reset-лінк). Парність сіду 09-03: 152 дерева · 6 кластерів · 21 параметр, чотири OSM-ліси кодексу на мапі.
