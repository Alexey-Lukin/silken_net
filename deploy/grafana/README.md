# Grafana IaC — SilkenNet

Infrastructure-as-Code конфіги для Grafana Cloud. Замінюють ручне налаштування в UI (S2.2/S2.3).

## Структура

```
deploy/grafana/
├── dashboards/
│   └── silkennet-overview.json   # Головний дашборд (склад — таблиця нижче, не число тут)
├── alerts/
│   └── silkennet-alerts.yaml     # alert rules (P0/P1/P2)
└── import.rb                     # one-command імпорт обох артефактів
```

## Імпорт — одна команда

```bash
# Перевірка артефактів без credentials (нічого не шле):
ruby deploy/grafana/import.rb --dry-run

# Імпорт (service-account token із роллю Editor+). SA `silkennet-import-rb` (Editor) — шлях МЕРТВИЙ:
# обидва токени прострочені 2026-11-27T22:00Z (заведено 2026-08-30, останнє використання 2026-09-05),
# не перевидано — годинник, що цокав без нашого коміту, сплив непомітно: строк без носія-нагадування.
# Машинний шлях без цього SA — токен `grafanactl` в оточенні ОДНОГО процесу (рецепт — скіл
# `deploy` гоча 30): токен `claude-reader-exp-2027-12-13` SA `claude-code-reader` (Editor), expiry
# 2027-12-13 (перевидано 2026-12-13; безстроковий `claude-reader` видалено) — перевидати ДО того,
# лише в сесії founder-а за його новим явним словом (SA-токенів машина сама не створює): на строку
# MCP і імпорт віддадуть 401. Ключ — у конфігу grafanactl і в ~/.claude.json (MCP); автоматичні
# резервні копії ~/.claude/backups до 2026-12-13 несуть старий, уже мертвий ключ.
GRAFANA_URL=https://<stack>.grafana.net \
GRAFANA_API_TOKEN=<token> \
  ruby deploy/grafana/import.rb

# Звірка живого стека проти IaC — READ-ONLY, жодного запису:
# Денна звірка в CI (`.github/workflows/grafana_verify.yml`) — SA `silkennet-verify-viewer` (Viewer),
# токен `grafana-verify-ci`, expiry 2027-12-13 (заведено 2026-12-13, секрет GRAFANA_VIEWER_TOKEN):
# після строку джоба червоніє з 401 — перевидати ДО того (SA-токенів машина сама не створює).
GRAFANA_URL=https://<stack>.grafana.net \
GRAFANA_API_TOKEN=<token> \
  ruby deploy/grafana/import.rb --verify
```

⚠️ **На живому слоті спершу деплой коду, одразу за ним імпорт.** Правило читає ряд,
який пише код: залите раніше, воно чекає на мітку чи метрику, якої старий слот ще не
має, а `noDataState: OK` показує відсутність даних як «усе гаразд» — P0 мовчить. Затяглий
імпорт дає те саме з другого боку: старе правило читає ряд, якого новий код уже не пише.

`--verify` відповідає на питання, яке доти адресувалось ОКУ: чи всі правила
справді сіли, чи кожен запит іде в наше джерело (чуже, як і плейсхолдер, що
доїхав живим, дає правило, яке не спрацює НІКОЛИ), чи жодне не на паузі, і чи
немає в стеку правил **поза IaC** —
створених руками або ЗНЯТИХ із репо (імпорт односторонній, upsert іде per-uid,
тож такого правила він не чіпає ніколи; розрізняє їх git-історія
`deploy/grafana/alerts/`, не звіт). Такий сирота ЧЕРВОНИТЬ звірку (`EXIT=1`,
⚖️ 2026-09-06): лік — завести в IaC або зняти зі стеку руками, автоматичного
`--prune` немає свідомо (підстава — коментар над `unless extra.empty?` у
`import.rb`). Оголошені стелі режиму (він не судить ПРАВИЛЬНІСТЬ порогів, не читає
silences і не перевіряє contact point) стоять у шапці самої гілки в `import.rb`;
read-only тримає не обіцянка, а спека `spec/deploy/grafana_alerts_spec.rb`.

Скрипт сам: знаходить UID Prometheus datasource (або `DATASOURCE_UID` env),
створює folder «SilkenNet» (або `GRAFANA_FOLDER`), імпортує дашборд із
правильним `inputs`-wrapper'ом і робить ідемпотентний upsert усіх alert rules
(кількість — `rule_count`, import.rb рахує з yaml) через Alerting Provisioning API (`X-Disable-Provenance` — рулі лишаються
редагованими в UI). Плейсхолдер `${DATASOURCE_UID}` підставляється в
пам'яті — файл у репо не змінюється. Повторний запуск безпечний.

**Fallback через UI** (якщо токена нема): Dashboards → Import → upload
`dashboards/silkennet-overview.json` → select Prometheus datasource;
Alerting → Alert rules → Import → paste `alerts/silkennet-alerts.yaml`
(попередньо замінивши `${DATASOURCE_UID}` на UID datasource — у копії,
не в репо-файлі).

## Дашборд: секції

| Секція | Метрики | S2.2 item |
|--------|---------|-----------|
| Telemetry Ingest + Fraud | processed_total, fraud_total, panic_replay, coap_packets by status (acoustic_overflow і tinyml_threshold_invalid_reports знято з HW.30 — пʼєзо й TinyML на Солдаті немає) | Telemetry ingest rate + fraud detection |
| Sidekiq Queues | queue_size × черга, queue_latency × черга | Sidekiq queues (усі черги `config/sidekiq.yml`, size + latency) |
| Treasury / Oracle | oracle_balance_ratio, oracle_balance by network+signer (INF.22 per-signer: ethereum anchor; Polygon minter знято зрізом W1, slasher — W2, aux etherisc — W3) | Treasury / Oracle balance monitoring |
| Database Pool | db_pool_connections / db_pool_size, db_pool_waiting | Database connection pool stats |
| 🗂️ Partition Growth [ARCH.70] | partitions by table, partitioned_table_bytes by table, partition_sample_timestamp_seconds (свіжість), partition_default_occupied (поломка, не ріст) | Крива росту під ухвалене вікно дропу (24 міс., 04_01 DOC.8; сам дроп ще не збудовано — ARCH.70) — читати з поправкою 06_03 §2.8 |
| ⚠️ Job Reliability [ARCH.45] | sidekiq_dead_set_size (mint success-rate, manual_review_depth, limbo_locked_total, chain_audit_delta знято зрізом W1) | DeadSet |
| ⚙️ Process / Runtime Health | process_resident_memory_bytes (RSS), ruby_gc_count/major_count, ruby_gc_heap_live_slots, ruby_threads, puma_running/max/pool_capacity/backlog | Runtime observability gap (RSS/GC/Puma) |
| 👑 Gateway / Queen Fleet Health [ARCH.54] | gateways_faulty, gateway_attest_lapsed, helium_sos_received_total by outcome | Fleet-health dashboard-gap |

## Alerts: зведення

| ID | Rule | Severity | Поріг |
|----|------|----------|-------|
| sn-alert-partition-maintenance-failed | partition maintenance failures > 0 за 24h | critical | 0m |
| sn-alert-fraud-detected | fraud rate > 0/s, лише підписані батчі (`attested="true"`) | critical | 2m |
| sn-alert-ccm-mic-fail | ccm_mic_fail rate[5m] > 0, лише підписані батчі (`attested="true"`) — чужий ключ або підробка | critical | 0m |
| sn-alert-wire-era-mismatch | coap_packets_received (wire_era_mismatch) increase[2h] > 0 — підписані батчі не тієї ери, що TELEMETRY_CCM_ENABLED: жоден не розпаковано | critical | 0m |
| sn-alert-oracle-balance-critical | oracle_balance_ratio < 0.2 | critical | 5m |
| sn-alert-panic-replay | panic replay > 0/s, лише підписані батчі (`attested="true"`) | critical | 2m |
| sn-alert-scrape-target-down | min by (slot, process) up{job="silken_net_scraper"} < 1 (5 таргетів: 3 production + 2 canopy; NoData→Alerting = Alloy впав) | critical | 5m |
| sn-alert-rate-limit-store-errors | time() − rate_limit_store_error_timestamp < 10 хв — ліміт запитів і бан не діють (INF.22); поодинокий збій не будить, гасне саме | critical | 10m |
| sn-alert-sidekiq-sample-stale | time() − sidekiq_sample_timestamp > 120 с у job-процесі — Redis черг не відповідає, правила про черги читають ЗАМЕРЗЛЕ (INF.22) | critical | 5m |
| sn-alert-gateway-faulty | gateways_faulty > 0 — ряд на кластер, якого не чує жодна Королева (dead-man switch ARCH.54) | critical | 5m |
| sn-alert-gateway-not-polling | gateways_not_polling > 0 — ряд на кластер: Королеву чути, а по накази вона не приходить (INF.17); поодинокий загублений poll не будить | warning | 1h |
| sn-alert-trees-silent | trees_silent > 0 (відкриті повістки «дерево мовчить» — per-tree field_audit) | warning | 30m |
| sn-alert-tree-sweep-stale | time() − tree_sweep_timestamp > 6 год — свіп тиші дерев не доходив до кінця, dead-man сліпий (SILENCE-1) | warning | 30m |
| sn-alert-cluster-tree-count-drift | abs(cluster_tree_count_drift) > 0 — показане число дерев розійшлося з живим COUNT | warning | 0m |
| sn-alert-sidekiq-latency | queue latency > 300s | warning | 5m |
| sn-alert-sidekiq-deadset | sidekiq_dead_set_size > 0 | warning | 5m |
| sn-alert-qatt-bad-signature | coap_packets_received (attest_bad_signature · attest_bad_stored_key · device_event_rejected) increase[1h] > 0 — підпис Королеви не пройшов або подію вузла відкинуто | warning | 5m |
| sn-alert-ccm-fc-replay | ccm_fc_replay_rejected rate[15m] > 0 — кадр відкинуло вікно анти-повтору (SEC.40); на великій ділянці спершу перевір повтор самої Королеви — ознака в описі правила | warning | 5m |
| sn-alert-gp-conformance-mismatch | gp_conformance_mismatch increase[1h] > 0 — бали, які заявило дерево, не збіглися з перерахунком (FW.66) | warning | 5m |
| sn-alert-fw2-fc-degraded | fw2_fc_degraded_reports increase[1h] > 0 — Flash дерева не бере межі лічильника кадрів | warning | 5m |
| sn-alert-unattested-rejects | fraud + ccm_mic_fail + panic_replay (`attested="false"`) increase[1h] > 0 — відхилені кадри непідписаного батча, джерела не доведено | warning | 5m |
| sn-alert-anchor-stalled | anchor_missed_weeks > 0 (скількох тижневих печаток бракує зараз; 1 з 4 anchor-сигналів ARCH.66) | warning | 1h |
| sn-alert-ethereum-anchor-stuck-sent | ethereum_anchor_stuck_sent_depth min_over_time[2h] > 0 (:sent не досяг :confirmed; ARCH.66) | warning | 1h |
| sn-alert-ethereum-anchor-manual-review | ethereum_anchor_manual_review_depth > 0 (seal чекає людської звірки; ARCH.66) | warning | 1h |
| sn-alert-ethereum-anchor-sample-stale | time() − ethereum_anchor_sample_timestamp > 2h (три виміри якоря вище читають ЗАМЕРЗЛЕ значення) | warning | 30m |
| sn-alert-ethereum-anchor-reverted | ethereum_anchor_reverted_total increase[1w] > 0 (storeStateRoot revert on-chain; ARCH.66) | info | 5m |
| sn-alert-treasury-check-errors | treasury_check_errors increase[1h] > 2.5 — баланс підписанта не читається з третього збою за годину | critical | 15m |
| sn-alert-oracle-balance-warning | oracle_balance_ratio < 1.0 | info | 15m |
| sn-alert-gateway-flapping | gateways_offline_total increase[8h] > 2.5, тобто ≥ 3 переходи в кластері (нестабільний зв'язок однієї Королеви або спільний збій кількох, ARCH.54) | info | 5m |
| sn-alert-m2m-nonce-fallback | time() − m2m_nonce_fallback_timestamp < 10 хв (Redis→DB, S6.1); гасне саме | info | 0m |
| sn-alert-qatt-nonce-fallback | qatt_nonce_fallback increase[1h] > 0 (Redis→DB на батч-стрімі, S6.1) | info | 0m |
| sn-alert-telemetry-volume-approaching | telemetry_processed increase[14d] > 14M (темп 30M/міс; scale-двигун ⚖️ E.37) | info | 1h |
| sn-alert-partition-count-unbounded | max(partitions) > 24 ЛИСТІВ (⚠️ НЕ місяців: серед листів DEFAULT і все вікно воркера — поправку виводь із `PartitionMaintenanceWorker#perform`, 06_03 §2.8); механізму дропу немає — ширину ухвалено (24 міс., 04_01 DOC.8), будує нога ARCH.70 | info | 1h |
| sn-alert-partitioned-table-growth | sum(partitioned_table_bytes) > 30 ГБ (60% початкового `db_disk_size_gb`; ціна, не crash — autoresize) | info | 1h |
| sn-alert-partition-sampler-stale | time() − partition_sample_timestamp > 48h (два ARCH.70-алерти читають ЗАМЕРЗЛЕ значення) | info | 1h |
| sn-alert-partition-default-occupied | max(partition_default_occupied) > 0 — DEFAULT-лист непорожній, створення партиції його місяця заблоковано НАЗАВЖДИ; ретраї не лікують → рунбук 06_06 §5.5 | warning | 1h |

> Повний SSOT правил — сам `alerts/silkennet-alerts.yaml`; ця таблиця — людська шпаргалка, і `import.rb` рахує з yaml, не звідси. Числа правил тут свідомо немає: воно протухало б тихо при кожному додаванні, а єдиний, хто його реально знає, друкує його на імпорті.

## Notification channel

**Кодифіковано в `import.rb` (крок 5)** — той самий захід, off-by-default через ENV.
Без цього alert rules firing-ять у нікуди (O3-MUST), тож канал — частина One-Command,
а не ручний хвіст. Задай канал (email / Telegram / обидва) і перезапусти import:

```bash
# Email:
GRAFANA_URL=… GRAFANA_API_TOKEN=… \
ALERT_CONTACT_EMAIL=<адреса контакт-поінта кореня — скіл deploy, гоча 30> \
  ruby deploy/grafana/import.rb

# Telegram (обидва обов'язкові — half-config → fail-fast):
… ALERT_CONTACT_TELEGRAM_TOKEN=<bot-token> ALERT_CONTACT_TELEGRAM_CHATID=<chat-id> \
  ruby deploy/grafana/import.rb
```

Скрипт створює contact point `silkennet-oncall` (ідемпотентно, per-(name,type) upsert) і
маршрутизує **root notification policy** на нього (`GET → mutate receiver+timing (+group_by, якщо порожній) → PUT` —
наявні дочірні routes зберігаються). Timing з дефолтами (overridable ENV):
`ALERT_GROUP_WAIT=30s` · `ALERT_GROUP_INTERVAL=5m` · `ALERT_REPEAT_INTERVAL=4h`.
Ім'я — `ALERT_CONTACT_NAME` (дефолт `silkennet-oncall`).

Без жодного `ALERT_CONTACT_*` крок 5 пропускається (warn), решта імпорту без змін —
`--dry-run` показує, який канал буде провіжнено (і ловить half-Telegram ще до live).
