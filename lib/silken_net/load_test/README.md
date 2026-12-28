# INF.23 — Load / Throughput Harness

Емпіричний вимір стелі пайплайну **CoAP-intake → Sidekiq-drain → chain**.
Грунтує оцінку E.5 «~10k вузлів» (донедавна — *припущення, не вимір*).
Канон-цілі SLO: [`06_08 §2.4`](../../../docs/06_08_Resilience_and_Failover_Policy.md)
(intake ≥95% / mint ≥80%); топологія черг ARCH.52 — `06_08 §2.5`.

## ⚠️ Найважливіше: dev-число — НЕ стеля потужності

**Адаптери різні.** На dev — local PG (~30µs), localhost Redis, `async`-cable,
memory-cache. На prod — Cloud SQL через auth-proxy (~0.5-1ms), **Upstash** Redis
(мережа), **`solid_cable`** (Postgres INSERT), **`solid_cache`** (Cloud SQL).
Один пакет = кілька DB-RTT; Redis бачить лише джобу батча — кадр гомеостазу далі по
чергах нічого не ставить. Тож dev-число **не переноситься множником**.

⊕ 2026-12-25 — гіпотезу «на prod-адаптерах пайплайн упреться в мережу, і dev завищує
у 10-50×» перший вимір на canopy **не підтвердив**: на двох останніх прогонах дренажу з
пʼяти (решту не міряно) job-процес тримав 92–95 % одного ядра, тобто впирався в процесор. Половини Upstash той слот не міряє (Redis там на
app-хості). Числа — `00_07` INF.23.

Тому dev-прогін = **(а) regression-детектор** (чи діф сповільнив) + **(б)
structural-детектор** (де lock / serialization / GVL). Абсолютна стеля
народжується **лише на staging з prod-адаптерами**. `LoadReport.banner` друкує
адаптери над кожним числом; `capacity_valid` = `true` тільки коли адаптери prod-like: кеш і
кабель — Solid, Redis не локальний.

## Компоненти

| Файл | Роль |
|---|---|
| `telemetry_batch_factory.rb` | робота Королеви: запис батча з кадру ефіру, AES-256-CBC, CoAP; сам кадр складає двійник вузла `Hil::SoldierNode` |
| `coap_flood.rb` | intake UDP-flood (pre-gen + persistent socket + offered/achieved + kernel-drop) |
| `provisioning.rb` | кластер (M дерев із власними ключами + партиції) |
| `drain_bench.rb` | drain: **backlog**→μ, **arrival**→sustainable-λ; кінець — останній рядок прогону в базі, не лічильники Sidekiq |
| `lorenz_microbench.rb` | ізольований pure-compute GVL-knee |
| `frame_ledger.rb` | не навантаження, а повнота: перелік кадрів `bin/forest_simulator` і звірка `rake bench:ledger` — чи кожен підтверджений кадр є в `telemetry_logs` (подія 5 → 6 сервера, `00_03 §4.1`) |
| `load_report.rb` | sorted-array перцентилі + Little's Law + CoV-гейт + банер адаптерів |

## Модель навантаження (звірено з firmware + canon)

- Queens = **N/100** (50-200 Soldiers/Queen, `02_05 §2.1`); records/s = **N/3600**
  (~1 пакет/Soldier/год, енергобюджет). CIFO **дедуплікує за цілим кадром** (слот — кадр, не дерево),
  тригер flush `≥45 entries` або `1h TTL`; **Flash Ring OFF** → mass-reconnect =
  тонкі батчі + backlog-loss, не fat-drain.
- **report-interval Soldier'а = головна свіп-вісь** (firmware TX-гейт не
  локалізований; тримається енергобюджетом).

| Фаза | N | Queens | baseline rec/s | burst rec/s | де впирається |
|---|---|---|---|---|---|
| Pilot | 100 | 1 | 0.03 | ~50 (1 fat) | ніде |
| Phase 2 | 10k | 100 | 2.8 | ~415 | drain: ядро одного job-процесу |
| Phase 3 | 1M | 10k | 278 | 833-8333 | money-starvation (ARCH.52) + GVL + DB-pool |

**UDP-intake — НЕ вузьке місце.** Стеля — drain-CPU (виміряно 2026-12-25 ще на
21-байтному кадрі з Лоренцом; на CCM не міряно) +
money-fanout starvation (strict-priority) + DB-pool (3 Postgres-DB).

## Сценарії (що гарнес має генерувати, щоб бути чесним)

- **S1 baseline** — sustained per-phase rate; свіп report-interval + Soldiers/Queen.
- **S2 reconnect-burst** — K Queens flush у 60-с вікні (Ring OFF = тонкі батчі).
- **S3 alert-storm** — пожежа: M кластерів гарячих кадрів → AlertDispatch inline + EwsAlert.
  ⚠️ Panic-кадром цей шторм більше не моделюється: з HW.30 (⚖️ 2026-09-29, пʼєзо
  зрізано) у Солдата немає писача паніки, і panic-кадр алерту не піднімає — лише лог.
- **S4 fat-batch + poisoned** — 50-record батч + 1 malformed (binary-search isolation).
- **S5 OTA-wave** — downlink-fanout + uplink-echo конкуренція.
- **S6 money-starvation** — firehose ‖ mint/slash, single-process → starvation
  доведено; flip process-ізоляції → обидва SLO (пряма валідація ARCH.52 §2.5).

## Використання

```bash
bin/coap_load --microbench --iterations 2000            # GVL-knee (pure compute)
bin/coap_load --flood --host 127.0.0.1 --uid SNET-Q-... --rps 2000 --duration 10 --workers 4
# --drain і --arrival: TELEMETRY_CCM_ENABLED=true тут і в job-процесі (00_07 FW.2)
bin/coap_load --drain  --trees 200 --batches 500   # μ (потребує живий Sidekiq)
bin/coap_load --arrival --trees 200 --lambda 5 --batches 300    # sustainable-λ check
```

Як читати звіт дренажу: `rows_landed` менше за `rows_expected` — решта рядків не лягла: μ
пораховано лише за тими, що лягли, а `drain_tail_s` — `null`. `achieved_lambda` помітно нижча за
`lambda_per_s` — не встигав подавати сам гарнес, і `backlog_diverged` каже про досягнутий темп, а
не про запитаний. Біля самої стелі (λ ≈ μ) цей вердикт хитається — суди за `backlog_trajectory`.

Коли рядків бракує, батчі могли лишитись у черзі: воркер став, гарнес за хвилину вийшов і прибрав
ліс, а черги не чіпав. Піднятий воркер відкине їх як `unknown_device`. Наступний прогін починай на
порожній `uplink`, інакше час на них ляже в його число.

На слоті production `--drain` і `--arrival` відмовляються: вони кладуть у журнал рядки вигаданих
дерев, а тижневий якір бере його без відбору.

## Staging-runbook (👤 — де народжується справжнє число)

1. **Слот — canopy**: Cloud SQL, `solid_cable` і `solid_cache`, як на production; Redis
   там власний, на app-хості, а не Upstash. Тож число — стеля canopy (його машини, його
   тредів, його Redis), і банер це каже; на production дренаж не ганяють (вище).
2. **Партиції**: гарнес сам дає попередню, поточну й наступну місячні.
3. **Живий Sidekiq і тихий слот**: симулятор лісу зупинено — його батчі їдуть тією самою
   чергою й забрали б частину стелі.
4. **Kernel UDP counters** — на АНКЕРІ, де слухає демон: `nstat -az | grep -i Udp`,
   `RcvbufErrors`, до й після флуду; з іншої машини звіт гарнеса каже `null`. На самому анкері він
   читає їх сам; loopback при цьому ховає NIC-ring-drop. ⚠️ Понад 100 датаграм/с з однієї адреси
   анкер відкидає ще до слухача (`iptables`, `terraform/compute.tf`), і в цей лічильник вони не
   йдуть: вищий `--rps` міряє його правило, а не інтейк.
5. **DB-пули під час дренажу** — з job-процесу: частка зайнятих зʼєднань,
   `silkennet_db_pool_connections` ÷ `silkennet_db_pool_size`, по трьох базах (панель
   Grafana «DB Pool Utilization»). Її стеля — не 1, а concurrency Sidekiq ÷ `DB_POOL`: на ній
   кожен тред тримає зʼєднання. Черги (`silkennet_db_pool_waiting`) не суди: тредів менше,
   ніж зʼєднань, тож вона нуль за будь-якого навантаження. Сам гарнес їх не друкує:
   дренажить інший процес.
6. **Де впирається** — банер цього не міряє. Під час дренажу на app-хості:
   `sudo docker stats --no-stream`. Job-процес біля 100 % одного ядра — упор у процесор
   (чи підіймає стелю другий процес, ще не міряно); помітно нижче — шукай, на що він чекає.
7. **CoV ≤ 0.05** (`LoadReport.coefficient_of_variation`) перед екстраполяцією;
   decompose-by-stage (compute масштабується clock-ratio, DB/Redis — network-topology).

## Емпіричні знахідки (dev, structural)

- **GVL-стеля ПЛОСКА**: `--microbench` 1/5/15 тредів → ~42k iter/s однаково.
  Pure-Ruby Lorenz не масштабується за concurrency → горизонталь = **процеси**,
  не треди (підтверджує ARCH.52).
- Performance-борги, підсвічені «діставанням нутрощів» → `00_07 §06` (PERF-*):
  `previous_lorenz_state_for` cross-partition MergeAppend (per-packet), 3-Postgres-DB
  pool-tripling.
