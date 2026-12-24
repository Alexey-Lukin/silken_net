# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

# = ===================================================================
# 📊 PROMETHEUS METRICS (Observability for Grafana/Prometheus)
# = ===================================================================
# Lightweight metrics exporter using the official prometheus-client gem.
# Exposes custom business metrics for the SilkenNet platform:
#
# - Sidekiq queue size and latency
# - Web3 RPC error rates (by network/type) and the L1 anchor
# - IoT: CoAP telemetry ingest rate and fraud detection
# (the SCC mint / money-path metrics left with block W1, DOC-T.131)
#
# The /metrics endpoint is secured via PrometheusCollector middleware
# (IP allowlist + HTTP Basic Auth). See app/middleware/prometheus_collector.rb.

require "prometheus/client"

module SilkenNet
  module Metrics
    REGISTRY = Prometheus::Client::Registry.new

    # -----------------------------------------------------------------------
    # 🔗 WEB3 METRICS (L1 anchor; the mint/money-path metrics left with W1)
    # -----------------------------------------------------------------------

    # ⚫ `silkennet_rpc_errors_total` знято (⚖️ founder 2026-12-13 «Зняти все троє», `06_03 §2.8`):
    # єдиний писач — `ApplicationWeb3Worker#with_web3_error_handling` — після W1 не отримував
    # жодної помилки транспорту, тож ряд, алерт `sn-alert-rpc-errors` і панель бачили лише нуль.
    # Якір свідчить про себе власними рядами нижче (`ethereum_anchor_*`, `anchor_missed_weeks`).

    # -----------------------------------------------------------------------
    # 📡 IoT / TELEMETRY METRICS
    # -----------------------------------------------------------------------

    # Total telemetry chunks processed (monotonic counter)
    TELEMETRY_PROCESSED_TOTAL = REGISTRY.counter(
      :silkennet_telemetry_processed_total,
      docstring: "Total telemetry chunks processed by TelemetryUnpackerService"
    )

    # Telemetry fraud/anomaly detections (monotonic counter)
    # 🔴 [ARCH.109 · S2.4] `attested` — чи стоїть за кадром чинний підпис Королеви; P0 читає лише `true`. Непідписаний
    # батч кладе будь-хто, хто знає її UID, а він їде відкритим текстом у кожному PUT, — інакше чергового будить одна
    # датаграма шуму. Непідписане читає warning `sn-alert-unattested-rejects`.
    TELEMETRY_FRAUD_DETECTED_TOTAL = REGISTRY.counter(
      :silkennet_telemetry_fraud_detected_total,
      docstring: "Telemetry packets rejected (sensor noise, unknown or mismatched DID) or flagged (metabolic divergence); " \
                 "attested=true means the batch carried a valid Queen signature",
      labels: [ :attested ]
    )

    # [ARCH.59 · ARCH.85] Кадр, чий звіт прошивки не збігся з останнім активним контрактом дерев. Спостереження без
    # дії: стану дерева не міняє (присуд ARCH.85). Саме цього числа чекають обидві ноги `fw_pending` — доти
    # розбіжність писав лише лог рівня info, якого прод не пише. Котрі вузли — `telemetry_logs.firmware_version_id`.
    TELEMETRY_FIRMWARE_MISMATCH_TOTAL = REGISTRY.counter(
      :silkennet_telemetry_firmware_mismatch_total,
      docstring: "ARCH.59: committed telemetry frames whose reported contract id differs from the latest active Tree " \
                 "firmware, on trees that are not mid-OTA (an observation, no state change) " \
                 "[ARCH.59; diagnostic tier: no consumer until a typed Tree release meets a live fleet — this number " \
                 "then decides the two fw_pending legs, and a rollout alone raises it on every not-yet-updated tree]"
    )

    # [SEC.10] Panic packets rejected as replay (Frame Counter nonce collision).
    # Сторожовий пес панічного каналу: відмова в підписаному батчі — replay в ефірі Королеви або дубль того самого кадру,
    # і лише її читає P0 (`attested` — біля fraud-лічильника вище): ECB не автентифікований, тож непідписаний
    # перехоплений батч одним перевернутим бітом стає «панікою», яку сторонній повторює скільки завгодно.
    PANIC_REPLAY_REJECTED_TOTAL = REGISTRY.counter(
      :silkennet_panic_replay_rejected_total,
      docstring: "Panic packets rejected as replay via SEC.10 Frame Counter nonce (Postgres unique-insert, SEC.39); " \
                 "attested=true means the batch carried a valid Queen signature",
      labels: [ :attested ]
    )

    # [FW.2] AES-128-CCM packet decrypted and MIC verified successfully.
    # Should track ~1:1 with TELEMETRY_PROCESSED_TOTAL on the CCM code path
    # once `TELEMETRY_CCM_ENABLED=true` ships fleet-wide.
    TELEMETRY_CCM_DECRYPT_OK_TOTAL = REGISTRY.counter(
      :silkennet_telemetry_ccm_decrypt_ok_total,
      docstring: "FW.2 CCM packets successfully decrypted with valid MIC " \
                 "[FW.2; diagnostic tier: no alert until TELEMETRY_CCM_ENABLED ships fleet-wide — the consumer is its ~1:1 ratio against telemetry_processed_total]"
    )

    # [FW.66 нога 1 · ⚖️ founder 2026-10-05] Категорійна DCI-розбіжність: заявлений статус
    # ⊥ членство серверного сирого z у смугах пристрою. Доти била в
    # TELEMETRY_FRAUD_DETECTED_TOTAL і будила P0 `sn-alert-fraud-detected`, а виміряно, що
    # будила лише чесні дерева з розсинхронізованим ланцюгом (≈ 11 % дерев-діб після першої
    # втрати) і ніколи — фальсифікатора, що заявляє homeostasis (03_04 §7.3). Спостереження,
    # не тривога: читач — панель «Telemetry Ingest Rate» оглядового дашборда, алерту немає.
    DCI_CATEGORICAL_MISMATCH_TOTAL = REGISTRY.counter(
      :silkennet_dci_categorical_mismatch_total,
      docstring: "FW.66: telemetry packets whose claimed band status disagrees with the server raw z band membership " \
                 "(an observation, mostly an honest Lorenz-chain desync, not a fraud page)"
    )

    # ⚖️ [FW.66 (Б) · «утримання» GP, founder 2026-10-10] CCM-кадр, чия заява (байт статусу)
    # розійшлась із серверним перерахунком `expected_homeostasis_gp(ema)` — бали кадру не
    # нараховано (`TelemetryUnpackerService#ccm_growth_points`). Не fraud: на вузлі не наш
    # контракт (баг чи підміна), а гроші й так рахує сервер; читач — warning-правило
    # `sn-alert-gp-conformance-mismatch`, DID — у warn-лозі «[GP Conformance]».
    GP_CONFORMANCE_MISMATCH_TOTAL = REGISTRY.counter(
      :silkennet_gp_conformance_mismatch_total,
      docstring: "FW.66: CCM frames whose device status-byte claim disagreed with the server growth-points " \
                 "recompute; the frame's points were withheld (not a fraud page)"
    )

    # ⚖️ [SEC.42 (б), делеговано 2026-10-09] Частка покриття: Σ сирих delta_t кадрів дерева
    # одного конверта / час від його попереднього прийому (`Telemetry::DeltaTCoverage`).
    # Спостереження без алерту: втрата кадру, морозне відкладення TX і фальсифікатор із KEYL
    # тягнуть її в один бік, тож поріг строгості обирає окремий присуд за цим розподілом.
    TELEMETRY_DELTA_T_COVERAGE = REGISTRY.histogram(
      :silkennet_telemetry_delta_t_coverage_ratio,
      docstring: "SEC.42 (b): sum of a tree's raw delta_t over the time since its previous reception " \
                 "[SEC.42; diagnostic tier: no alert until a strictness verdict picks the threshold from this field " \
                 "distribution — frame loss, frost-deferred TX and a KEYL forger all pull it down]",
      buckets: [ 0.1, 0.25, 0.5, 0.75, 0.9, 1.1, 1.5, 2.5 ]
    )

    # [SEC.42 (б), друга вісь] Відхилення EMA delta_t CCM-кадру від рекурентності фільтра прошивки,
    # передбаченої з попереднього кадру того ж дерева (`Telemetry::EmaRecurrence`). Значення — МОДУЛЬ
    # відхилення, знак — мітка `side` (short — EMA коротша за дозволену, тобто в бік більших балів · long ·
    # exact): від'ємні спостереження ламали б монотонність `_sum`. Спостереження без алерту під тим самим
    # присудом, що й частка вище; мітки дерева немає — вузол знаходять запитом по рядках (`04_02`, картка).
    TELEMETRY_EMA_RECURRENCE_DEVIATION = REGISTRY.histogram(
      :silkennet_telemetry_ema_recurrence_deviation_seconds,
      docstring: "SEC.42 (b), second axis: how far a CCM frame's wire EMA delta_t sits from the firmware EMA " \
                 "recurrence predicted from the previous frame of the same tree, seconds; side=short means the EMA " \
                 "is shorter than allowed, i.e. towards more points [SEC.42; diagnostic tier: no alert until a " \
                 "strictness verdict picks the threshold from this field distribution — a frost-deferred TX moves " \
                 "the EMA without a frame (either side), a reset before the save loses one EMA step (near zero), " \
                 "a KEYL forger holding the EMA below the raw stream reads short on every judged pair]",
      labels: [ :side ],
      buckets: [ 1, 10, 60, 600, 3600 ]
    )

    # ⚖️ [FW.49 · «(а)», founder 2026-11-03] Слід коми: CCM-кадр із СИРИМ сентинелом delta_t при відомому часі
    # (`time_unsynced_fallback` = false) і виміряній EMA — у цілі Standby його лишає кома, бо рятівник PVD пише
    # сентинел у базу delta_t, а календар і EMA живуть у RTC, доки скид — брауноут, а не повна втрата живлення
    # (`03_01 §6.1` ⊕ [FW.49]). Значення — час від попереднього прийому дерева, `_count` — лічильник таких кадрів.
    # Спостереження без алерту й грошової дії; вузол називає warn-лог розпакувальника. Що прилад пропускає й що
    # домішує — рядок «[FW.49] Слід коми» картки розпакувальника в `04_02`. Верхній бакет — стеля дельти на
    # пристрої (`DELTA_T_MAX_PLAUSIBLE_S`, `firmware/soldier/main.c`): туди лягають сліди дерева, якого тиждень
    # не чули, і сентинели гарду «понад сім діб», якщо проміжок не занижено.
    TELEMETRY_COMA_TRACE_GAP = REGISTRY.histogram(
      :silkennet_telemetry_coma_trace_gap_seconds,
      docstring: "FW.49: time since a tree's previous reception for a CCM frame carrying the raw delta_t sentinel " \
                 "while its time is known and its EMA measured, the trace a brownout coma leaves on the Standby " \
                 "build; _count counts such frames [FW.49; diagnostic tier: no consumer until the first radio " \
                 "frames of the Standby build are read against the FW.49 verdicts — a panel then, an alert only " \
                 "by a new verdict; it misses frost-deferred and deep comas while no contaminant is shown " \
                 "reachable on the Standby build, so read the count as a floor]",
      buckets: [ 600, 3600, 7200, 21_600, 86_400, 604_800 ]
    )

    # [FW.2] CCM MIC verification failed — wrong key, tampered ciphertext,
    # mutilated AAD, or wrong DID/FrameCounter pairing. Any nonzero rate
    # in a SIGNED batch is a security signal worth paging on (`attested` — see the fraud counter above).
    TELEMETRY_CCM_MIC_FAIL_TOTAL = REGISTRY.counter(
      :silkennet_telemetry_ccm_mic_fail_total,
      docstring: "FW.2 CCM packets rejected due to MIC verification failure; " \
                 "attested=true means the batch carried a valid Queen signature",
      labels: [ :attested ]
    )
    # Мітку читають правила, тож обидві серії кожного лічильника стоять із нуля від старту процесу (чому — біля
    # COAP_PACKETS_RECEIVED_TOTAL).
    [ TELEMETRY_FRAUD_DETECTED_TOTAL, TELEMETRY_CCM_MIC_FAIL_TOTAL, PANIC_REPLAY_REJECTED_TOTAL ].each do |counter|
      [ true, false ].each { |attested| counter.init_label_set({ attested: attested }) }
    end

    # ⚖️ [SEC.40, founder 2026-10-05] CCM-кадр відкинуто ковзним вікном анти-повтору на
    # (DID, епоха ключа) — `CcmReplayWindow`: або дубль усередині вікна (mesh-ретрансляція,
    # повторний флаш, інʼєкція записаного кадру), або FC під вікном (повтор, старший за
    # вікно, чи FC пристрою, пересіяний униз). Алерт — `sn-alert-ccm-fc-replay`.
    TELEMETRY_CCM_FC_REPLAY_REJECTED_TOTAL = REGISTRY.counter(
      :silkennet_telemetry_ccm_fc_replay_rejected_total,
      docstring: "SEC.40: CCM packets rejected by the per-(DID, key epoch) sliding replay window — " \
                 "a duplicate inside the window or a frame counter below it"
    )

    # ⛔ [HW.30 ⚖️ 2026-09-29] Тут стояли `silkennet_tinyml_threshold_invalid_reports_total`
    # (FW.18b) і `silkennet_fauna_skip_reports_total` (FW.42) — ЗНЯТО разом зі споживачами
    # (Grafana-правила й панель): TinyML і фауна на Солдаті паркуються, тож писача в обох
    # бітів немає. Декодування й warn-логи лишились у `TelemetryUnpackerService`.

    # [FW.2] CCM diag-байт (fc_degraded bit): інваріант I-HW (Flash
    # high-water > усіх переданих FC) для цього кадру втрачено — запис межі
    # не ліг або журнал не змонтовано. Будь-який ненульовий rate() — деградація
    # nonce-гарантії конкретного вузла (DID у warn-лозі поруч).
    FW2_FC_DEGRADED_REPORTS_TOTAL = REGISTRY.counter(
      :silkennet_fw2_fc_degraded_reports_total,
      docstring: "FW.2 telemetry packets reporting a lost FC high-water invariant (Flash refusing writes; per-DID attribution in logs)"
    )

    # -----------------------------------------------------------------------
    # ⚙️ SIDEKIQ QUEUE METRICS (Gauges — sampled at scrape time)
    # -----------------------------------------------------------------------
    # [PLAN 1.3]: Renamed from WEB3_QUEUE_* to SIDEKIQ_QUEUE_* to reflect
    # monitoring ALL queues (uplink, alerts, critical, downlink, default,
    # web3_low, low), not just web3 (web3_critical/web3/web3_emission left with W1).

    # Sidekiq queue size (gauge — set on each scrape via collector callback)
    SIDEKIQ_QUEUE_SIZE = REGISTRY.gauge(
      :silkennet_sidekiq_queue_size,
      docstring: "Current size of a Sidekiq queue",
      labels: [ :queue ]
    )

    # Sidekiq queue latency in seconds (gauge — oldest job age)
    SIDEKIQ_QUEUE_LATENCY = REGISTRY.gauge(
      :silkennet_sidekiq_queue_latency_seconds,
      docstring: "Latency (age of oldest job) in a Sidekiq queue",
      labels: [ :queue ]
    )

    # [ARCH.45] Sidekiq DeadSet size — money-path job, що вичерпав retry, осідає тут зі
    # stranded-станом (locked funds / pending tx) і потребує операторської уваги. Без цього
    # сигналу застрягла виплата/burn лишалися б непоміченими (06_03 §2.8 — money-path SLO).
    SIDEKIQ_DEAD_SET_SIZE = REGISTRY.gauge(
      :silkennet_sidekiq_dead_set_size,
      docstring: "Current size of the Sidekiq DeadSet (jobs that exhausted all retries)"
    )

    # Свідок свіжості трьох ґейджів вище: без Redis вони стоять на останньому, тобто здоровому, числі саме тоді, коли
    # не обробляється нічого. Ставиться ПІСЛЯ повного зняття.
    SIDEKIQ_SAMPLE_TIMESTAMP = REGISTRY.gauge(
      :silkennet_sidekiq_sample_timestamp_seconds,
      docstring: "Unix time of the last complete read of the Sidekiq queues and DeadSet from Redis (freshness witness for the queue-size, queue-latency and DeadSet gauges)"
    )

    # [ARCH.54 Шар 0] Dead-man switch Королеви (GatewayStalenessSweepWorker):
    # переходи offline→faulty (counter) + поточний стан флоту (gauges). Правила, що їх читають, судять КОЖЕН
    # кластер окремо: злиті в одне число, різні ділянки глушили б одна одну.
    GATEWAYS_OFFLINE_TOTAL = REGISTRY.counter(
      :silkennet_gateways_offline_total,
      docstring: "Total gateway offline transitions detected by the staleness sweeper (queen_offline alerts), by cluster",
      labels: [ :cluster_id ]
    )

    GATEWAYS_FAULTY = REGISTRY.gauge(
      :silkennet_gateways_faulty,
      docstring: "Faulty gateways of a cluster that no gateway hears (0 = some gateway of the cluster is on the air), set on each staleness sweep and at job-process start",
      labels: [ :cluster_id ]
    )

    # [INF.17] Протилежний бік: Королеву чути, а по накази вона не приходить. Тривога про тишу такого не бачить.
    GATEWAYS_NOT_POLLING = REGISTRY.gauge(
      :silkennet_gateways_not_polling,
      docstring: "Gateways of a cluster that are on the air but whose last authenticated poll is older than the liveness window or absent (0 = every gateway that is heard comes for its commands), set on each staleness sweep and at job-process start",
      labels: [ :cluster_id ]
    )

    GATEWAY_ATTEST_LAPSED = REGISTRY.gauge(
      :silkennet_gateway_attest_lapsed,
      docstring: "Online QATT-capable gateways whose last Ed25519-attested batch is older than the lapse window"
    )

    # [SILENCE-1] Dead-man switch Солдата (TreeStalenessSweepWorker):
    # переходи в аномальну тишу (counter) + поточний стан флоту (gauge).
    TREE_SILENCE_TOTAL = REGISTRY.counter(
      :silkennet_tree_silence_total,
      docstring: "Total tree silence transitions detected by the staleness sweeper (per-tree field_audit escalations) " \
                 "[SILENCE-1; diagnostic tier: no alert until a fleet gives flapping a baseline — the INF.26 verdict (2026-08-30) closed half (a): " \
                 "this counter means NEW silence escalations (dedup'd by the unresolved-field_audit scope), i.e. the future flapping signal; " \
                 "standing silence is already read by sn-alert-trees-silent (gauge), and sn-alert-gateway-flapping is the shape to copy: " \
                 "per cluster, over a window that fits more transitions than the threshold]"
    )

    TREES_SILENT = REGISTRY.gauge(
      :silkennet_trees_silent,
      docstring: "Open per-tree silence summonses (field_audit, key tree_silent), set on each staleness sweep and at job-process start — trees of a cluster nobody hears get none, its P0 speaks for them"
    )

    # 🔴 [SILENCE-1 · S2.4, 2026-09-05] Свідок СВІЖОСТІ для gauge вище — і без нього
    # dead-man switch не мав ВЛАСНОГО dead-man'а. Форма скопійована з
    # `PARTITION_SAMPLE_TIMESTAMP` свідомо: вона вже ратифікована в репо
    # (`sn-alert-partition-sampler-stale`) і каже ПОЗИТИВНЕ «прилад не бігав N»,
    # а не похідне «даних немає».
    # ⛔ Чому саме так, а не `noDataState: NoData` на самому `trees_silent`:
    # перевертання читало б кожну скрейп-гикавку як тривогу й стверджувало б не
    # те (⚖️ У-ВЕЙ 09-05 — дефолт `noDataState: OK` НЕ чіпаємо). ⚠️ Наслідок,
    # який робить цей штамп несучим: помер `TreeStalenessSweepWorker` — `trees_silent`
    # ЗАСТИГАЄ на останньому значенні, і алерт про тишу дерев мовчить у зелене,
    # тобто механізм, що ловить тишу, сам стає тихим.
    TREE_SWEEP_TIMESTAMP = REGISTRY.gauge(
      :silkennet_tree_sweep_timestamp_seconds,
      docstring: "Unix time of the last completed tree staleness sweep (freshness witness for silkennet_trees_silent)"
    )

    # [ARCH.58] Safety-sweep актуаторів (ActuatorSafetySweepWorker). СВІДОМО
    # лише counter, без gauge-двійника сусідів вище: цей sweep стан УСУВАЄ
    # (повертає актуатор у `idle` тим самим проходом), тож «скільки зараз
    # залипло» читалось би вічним нулем — на відміну від `gateways_faulty`,
    # де faulty-стан персистентний. Сліпе копіювання сусіда дало б мертву
    # метрику.
    ACTUATOR_STUCK_RECOVERED_TOTAL = REGISTRY.counter(
      :silkennet_actuator_stuck_recovered_total,
      docstring: "Actuators found recorded active past their command window and reset by the safety sweep " \
                 "[ARCH.58; diagnostic tier: no alert until a physical actuator layer exists (ARCH.58 residual — no actuator firmware today). " \
                 "INF.26 verdict 2026-08-30: the «recovered when deactivate! fails» suspicion is CLOSED by code — the increment sits AFTER " \
                 "the recover! transaction, so a failed deactivate! rolls back and never counts; may_deactivate? is formal on the sweep's active-only scope]",
      labels: [ :device_type ]
    )

    # [ARCH.34 L3] Helium SOS intake (HeliumSosWorker):
    # accepted / unknown_dev_eui / did_mismatch / malformed.
    HELIUM_SOS_RECEIVED_TOTAL = REGISTRY.counter(
      :silkennet_helium_sos_received_total,
      docstring: "Queen SOS frames received via the Helium webhook, by processing outcome " \
                 "(worker: accepted/unknown_dev_eui/did_mismatch/malformed; controller: rejected_auth/rejected_params — " \
                 "the controller pair added 2026-08-30 [INF.26]: a rotated HELIUM_WEBHOOK_SECRET otherwise silenced the SOS channel invisibly)",
      labels: [ :outcome ]
    )

    # Legacy aliases for backward compatibility with existing Grafana dashboards.
    WEB3_QUEUE_SIZE = SIDEKIQ_QUEUE_SIZE
    WEB3_QUEUE_LATENCY = SIDEKIQ_QUEUE_LATENCY

    # -----------------------------------------------------------------------
    # 🔗 DATABASE CONNECTION POOL METRICS (Gauges — Wiki 04_01 Blocker Fix)
    # -----------------------------------------------------------------------
    # Скільки зʼєднань тримає процес. Черга по них (`DB_POOL_WAITING`) — нуль, доки в кожній ролі тредів менше, ніж
    # зʼєднань у пулі; вичерпані `max_connections` чи мертва база дають виняток, а не чергу, і тут їх не видно.

    # Total pool size (max connections per database)
    DB_POOL_SIZE = REGISTRY.gauge(
      :silkennet_db_pool_size,
      docstring: "Maximum number of connections in the database pool",
      labels: [ :database ]
    )

    # Currently active (checked out) connections
    DB_POOL_CONNECTIONS = REGISTRY.gauge(
      :silkennet_db_pool_connections,
      docstring: "Number of active (checked out) database connections",
      labels: [ :database ]
    )

    # Idle connections available in the pool
    DB_POOL_IDLE = REGISTRY.gauge(
      :silkennet_db_pool_idle,
      docstring: "Number of idle database connections in the pool",
      labels: [ :database ]
    )

    # Threads waiting for a connection checkout
    DB_POOL_WAITING = REGISTRY.gauge(
      :silkennet_db_pool_waiting,
      docstring: "Number of threads waiting for a database connection",
      labels: [ :database ]
    )

    # -----------------------------------------------------------------------
    # 💰 TREASURY / ORACLE WALLET METRICS (Multi-chain balance monitoring)
    # -----------------------------------------------------------------------
    # `ORACLE_BALANCE`, `ORACLE_BALANCE_RATIO` і `TREASURY_CHECK_ERRORS_TOTAL` пише семплер
    # тижневого якоря (пара ethereum/anchor); грошовий монітор мінтера знято зрізом W1.

    # Oracle wallet balance in native currency (ETH).
    # `signer`-вимір [INF.22]: на одній мережі може жити кілька dedicated-підписантів —
    # без нього два записи колізять на спільному network-лейблі.
    ORACLE_BALANCE = REGISTRY.gauge(
      :silkennet_oracle_balance,
      docstring: "Oracle wallet balance in native currency (wei)",
      labels: [ :network, :signer ]
    )

    # Oracle wallet balance as ratio to minimum threshold (< 1.0 = critical)
    ORACLE_BALANCE_RATIO = REGISTRY.gauge(
      :silkennet_oracle_balance_ratio,
      docstring: "Oracle balance as ratio to minimum threshold (below 1.0 = critical)",
      labels: [ :network, :signer ]
    )

    # ⊕ [DOC-T.131 · W5] `PAYOUT_FLOAT_BALANCE` (SEC.22 — флоат USDC Solana-платника, діагностичний
    # ярус) і SLO-пара Solana-виплат знято разом із Solana-ногою.

    # Treasury monitor errors (network unreachable, RPC timeout). Клас помилки — у лозі, не в мітці: перелік класів
    # відкритий, тож нулем їхніх рядів не народити, і першого збою кожного нового класу правило не бачило б.
    TREASURY_CHECK_ERRORS_TOTAL = REGISTRY.counter(
      :silkennet_treasury_check_errors_total,
      docstring: "Total treasury monitoring RPC errors",
      labels: [ :network, :signer ]
    )

    # -----------------------------------------------------------------------
    # 🔥 WORKER-SPECIFIC METRICS (Gap Analysis — S2.4)
    # -----------------------------------------------------------------------

    # OTA firmware chunks sent to field devices
    OTA_CHUNKS_SENT_TOTAL = REGISTRY.counter(
      :silkennet_ota_chunks_sent_total,
      docstring: "OTA firmware chunk DELIVERIES served to polling gateways — re-polled chunks count again by design " \
                 "(stateless chunk-server), so this measures downlink traffic, never unique-chunk progress " \
                 "[INF.26 verdict 2026-08-30; diagnostic tier: no alert until the first field OTA campaign — the flow is episodic, " \
                 "a threshold over an episodic series is noise; failure-side alerting would hang off a chunk-failure signal, not off sends]",
      labels: [ :firmware_version ]
    )

    # [INF.26] «created», а НЕ «dispatched»: дім інкременту — `EwsAlert.after_create_commit`,
    # тобто лічиться СТВОРЕННЯ, один сайт на застосунок; доти сайт стояв у dClimate-воркері
    # під `if result` і лічив одну підмножину з тринадцяти сайтів створення.
    # ⚠️ Доставка (ARCH.60 — сама пошта, відколи Telegram знято 2026-09-06) реальна й
    # лічильника НЕ має, тож ім'я мусить
    # називати рівно ту подію, яку воно рахує: сплутати їх тепер значить вигадати число.
    EWS_ALERTS_TOTAL = REGISTRY.counter(
      :silkennet_ews_alerts_total,
      docstring: "Total EWS alerts created, one label per EwsAlert#alert_type (no pest/storm verdict exists — ARCH.102) " \
                 "[INF.26; diagnostic tier: no alert until a fleet establishes a baseline rate — «spike» has no threshold over a zero baseline, and each alert kind already carries its own rule]",
      labels: [ :alert_type ]
    )

    # CoAP UDP packets received by the daemon. Status values split by owner
    # process and never overlap: daemon-level (coap container — enqueued /
    # malformed / unknown_route / oversized) vs worker-level (job container —
    # success / decrypt_error / unknown_device / attest_* / device_event_rejected / wire_era_mismatch —
    # the last one counts attempts, not packets: the batch waits in the retries). The exhaustive
    # list lives at the call sites (CoapGate + UnpackTelemetryWorker + DeviceEventWorker);
    # sum by (status) across scrape targets is the honest full picture.
    # 🔴 `oversized` IS A BOUNDARY COUNTER, AND MISREADING IT COSTS AN INVESTIGATION [INF.17]:
    # it means the KERNEL truncated an oversized UDP datagram before we ever saw it. Without
    # this status the same event surfaces one layer up as a MIC verification failure — i.e. it
    # masquerades as FRAUD, and an operator would hunt an attacker for what is a size limit.
    # The pair is the point: a rise in `oversized` with flat `attest_*` is a sender/MTU problem;
    # a rise in `attest_*` with flat `oversized` is the security signal. Never fold them.
    COAP_PACKETS_RECEIVED_TOTAL = REGISTRY.counter(
      :silkennet_coap_packets_received_total,
      docstring: "Total CoAP UDP packets received by the telemetry daemon",
      labels: [ :status ]
    )
    # [L1 QATT · SEC.21 · FW.2] Ці серії читають правила (`sn-alert-qatt-bad-signature`, `sn-alert-wire-era-mismatch`), тож
    # вони мусять існувати з нуля: мітка народжується першим інкрементом одразу з 1, і `increase()` ПЕРШОЇ відмови не
    # бачив би — а вона зазвичай і єдина.
    %w[attest_bad_signature attest_bad_stored_key device_event_rejected wire_era_mismatch].each do |status|
      COAP_PACKETS_RECEIVED_TOTAL.init_label_set({ status: status })
    end

    # Lorenz attractor computation duration (BigDecimal, 250 iterations)
    LORENZ_COMPUTATION_DURATION = REGISTRY.histogram(
      :silkennet_lorenz_computation_duration_seconds,
      docstring: "Lorenz attractor server-side computation time (Float IEEE-754, 250 iterations) " \
                 "[INF.23; diagnostic tier: no alert until a real load profile exists — dev numbers are not capacity (bottleneck-class inversion, 06_08 §2.4)]",
      buckets: [ 0.001, 0.005, 0.01, 0.025, 0.05, 0.1, 0.25, 0.5 ]
    )

    # [S6.6] Ґейдж, а не лічильник, і це несуче [ARCH.66, 2026-12-24]: питання алерту —
    # «скількох печаток бракує зараз». Лічильник у тілі тижневої джоби відповідав на інше: шість
    # спроб множили розрив на шість, а кожен наступний тиждень додавав минулі удруге.
    # Доки не підтверджено жодної печатки, лік іде від першої спроби broadcast: з нулем правило
    # мовчало, коли обидва перші якорі canopy відкотились.
    # Пише `EthereumAnchorSamplerWorker` разом із глибинами нижче — свіжість стереже їхній штамп.
    ANCHOR_MISSED_WEEKS = REGISTRY.gauge(
      :silkennet_anchor_missed_weeks,
      docstring: "Weekly L1 seals missing right now: whole weeks past a one-day grace since the newest confirmed anchor was taken, or since the first broadcast attempt while none is confirmed (0 = on schedule, or nothing broadcast yet)"
    )

    # [ARCH.66] Anchor confirmation-lifecycle видимість. stuck_sent_depth закриває сліпу пляму
    # sn-alert-anchor-stalled (той заговорить лише через 8 діб без підтвердженої печатки).
    # Рахує stuck-предикат (EthereumAnchor.stuck_sent), НЕ весь :sent —
    # інакше здоровий anchor у вікні підтвердження тримав би gauge>0 і пейджив щотижня.
    # Семплить `EthereumAnchorSamplerWorker` (15-хв, а перший раз — на старті job-процесу;
    # sweeper-repair окремо hourly). reverted = storeStateRoot revert on-chain
    # (детермінований contract-revert «фінальної печатки» = аномалія, інакше видима лише
    # через 8-денний missed-weeks-лаг).
    ETHEREUM_ANCHOR_STUCK_SENT_DEPTH = REGISTRY.gauge(
      :silkennet_ethereum_anchor_stuck_sent_depth,
      docstring: "Count of EthereumAnchor rows stuck in :sent past the confirmation-poll SLA (ARCH.66)"
    )
    # [ARCH.66] Anchor у :manual_review = «фінальна печатка» broadcast'нута, але не досягла
    # :confirmed за poll-SLA (людська звірка на etherscan). Термінальний, поза sweeper-ом
    # → без цього gauge невидимий (лише 8-денний missed-weeks-лаг ловив би).
    ETHEREUM_ANCHOR_MANUAL_REVIEW_DEPTH = REGISTRY.gauge(
      :silkennet_ethereum_anchor_manual_review_depth,
      docstring: "Count of EthereumAnchor rows escalated to :manual_review (unconfirmed seal awaiting human check, ARCH.66)"
    )
    ETHEREUM_ANCHOR_REVERTED_TOTAL = REGISTRY.counter(
      :silkennet_ethereum_anchor_reverted_total,
      docstring: "EthereumAnchor storeStateRoot txs that reverted on-chain (ARCH.66)"
    )
    # Свідок СВІЖОСТІ двох глибин вище й `ANCHOR_MISSED_WEEKS` — форма `TREE_SWEEP_TIMESTAMP`.
    # Усі три в нормі нуль, тож мертвий семплер заморожує їх саме на значенні, яке правила
    # читають як здоровʼя. Пишеться ПІСЛЯ зрізу всіх трьох: не просувається ні коли семплер
    # не біг, ні коли кинув на зрізі. ⚠️ Збій ЧИТАННЯ газу гаманця якоря штамп не засвідчує — його голос
    # `TREASURY_CHECK_ERRORS_TOTAL`; коли ж семплер не біжить зовсім, застигає й газ.
    ETHEREUM_ANCHOR_SAMPLE_TIMESTAMP = REGISTRY.gauge(
      :silkennet_ethereum_anchor_sample_timestamp_seconds,
      docstring: "Unix time of the last completed depth sample of the L1 anchor (freshness witness for the stuck-sent, manual-review and missed-weeks gauges)"
    )
    # [S6.19]: M2M nonce Redis → DB fallback.
    # `Api::V1::M2mAuthController#create` падає з Redis SET NX на Postgres-nonce
    # (`ReplayNonce`, атомарна unique-вставка — SEC.39) коли Redis недоступний
    # (Upstash outage / network blip); падає й Postgres — 503. Читає alert-правило
    # sn-alert-m2m-nonce-fallback (семантика — 04_03 §5.15). Час, а не лічильник, — з тієї
    # самої підстави, що й у RATE_LIMIT_STORE_ERROR_TIMESTAMP нижче: пише web-роль.
    M2M_NONCE_FALLBACK_TIMESTAMP = REGISTRY.gauge(
      :silkennet_m2m_nonce_fallback_timestamp_seconds,
      docstring: "Unix time of the last M2M nonce check that fell back from Redis to the Postgres nonce table (Redis outage indicator; SEC.39; 0 = none since process start)"
    )

    # [L1 QATT]: Queen-attestation batch nonce Redis → DB fallback counter.
    # `UnpackTelemetryWorker#claim_qatt_nonce` падає з Redis SET NX на
    # Postgres-nonce (`ReplayNonce`, SEC.39) коли Redis недоступний — той самий S6.1/S6.19 патерн,
    # що й M2M, але окрема метрика: змішування шляхів зробило б M2M-алерт
    # сліпим до батч-стріму (різні частоти: auth ~1/30д vs батчі щогодини).
    QATT_NONCE_FALLBACK_TOTAL = REGISTRY.counter(
      :silkennet_qatt_nonce_fallback_total,
      docstring: "Total Queen-attestation batch nonce checks falling back from Redis to the Postgres nonce table (Redis outage indicator; SEC.39)"
    )

    # 🔴 [INF.22] Rate-limit store failures. The two nonce metrics above exist
    # because their fallback is VISIBLE — the request still completes, and the
    # metric says which path served it. Rack::Attack has no fallback: its store
    # is `ActiveSupport::Cache::RedisCacheStore`, whose failsafe swallows every
    # `Redis::BaseError` and returns nil. A nil read is indistinguishable from
    # "this IP has no strikes", so a broken store does not degrade the shield —
    # it silently REMOVES it: throttle counters never increment and the fail2ban
    # threshold is never reached, on a public surface, with an empty log.
    # Measured 2026-08-30 against our own Upstash instance: write/read/increment
    # all returned nil with no exception raised.
    # ⛔ This metric is NOT diagnostic-tier and must never be demoted to one:
    # rate limiting is a security path, and [INF.26] rules that a declared
    # diagnostic tier there legalises the hole instead of closing it. Its
    # consumer is `sn-alert-rate-limit-store-errors`.
    # 🔴 Час, а не лічильник: реєстр у кожного воркера Puma свій, скрейп бачить випадкового, і `increase()` читав би
    # кожен перескок між ними як новий приріст — після одного збою правило горіло б до перезапуску.
    RATE_LIMIT_STORE_ERROR_TIMESTAMP = REGISTRY.gauge(
      :silkennet_rate_limit_store_error_timestamp_seconds,
      docstring: "Unix time of the last Rack::Attack cache-store failure swallowed by the RedisCacheStore failsafe (rate limiting is silently OFF while this keeps moving; 0 = none since process start)"
    )

    # ⛔ [HW.30 ⚖️ 2026-09-29] `silkennet_telemetry_acoustic_overflow_total` (FW.22) ЗНЯТО
    # разом з алертом і панеллю: пʼєзо з Солдата зрізано, байт `acoustic_events` завжди 0,
    # тож 255 на не-panic кадрі більше не буває.

    # [06_03 §2.8 / 00_07 S2.5]: PartitionMaintenanceWorker run failures.
    # Each failure = a monthly partition may be missing. ⚠️ The rationale here was
    # DISPROVED 2026-08-28 (00_07 ARCH.70): day-1 INSERT does NOT crash — every RANGE
    # table carries a `_default` leaf, so the row lands there silently. The cost is
    # worse: from that moment `CREATE ... PARTITION OF` for that month fails
    # `PG::CheckViolation` FOREVER and retries cannot heal it (runbook 06_06 §5.5).
    # Alert (silkennet-alerts.yaml, P0): increase>0 → page.
    PARTITION_MAINTENANCE_FAILURES_TOTAL = REGISTRY.counter(
      :silkennet_partition_maintenance_failures_total,
      docstring: "PartitionMaintenanceWorker run failures (missing partition → rows silently land in the _default leaf, which then blocks CREATE PARTITION for that month permanently)"
    )

    # [00_07 ARCH.70]: прилад РОСТУ партиційних таблиць. Сусід згори стереже
    # СТВОРЕННЯ партицій, цей — їх накопичення: доти алерту на ріст не існувало
    # взагалі, тож поріг «пора дропати» був невидимий, а ⚖️ про ширину вікна
    # ухвалювався б наосліп (та сама сліпота, яку E.37 уже оплатив: метрика
    # per-row існувала, дивитись на неї проти порога не було кому).
    #
    # Дві осі, бо питання РІЗНІ. `partitions` = скільки ЛИСТІВ накопичено (це НЕ
    # місяці історії: серед листів DEFAULT і, коли воркер біжить, усе його вікно —
    # 06_03 §2.8): автоматичного дропу в `app/`/`lib/` немає, тож лічильник монотонний
    # ЗА ПОБУДОВОЮ. `bytes` = чого це
    # коштує (PD_SSD + розмір бекапів + час DR-відновлення — `06_06`).
    # ⚠️ Диск межею НЕ є: `disk_autoresize = true` (`terraform/database.tf`), тож
    # режим відмови тут не crash, а тиха ціна й план-латентність на зайвих
    # партиціях — саме тому обидва алерти `info`, а не `critical`.
    #
    # 🔴 Писач ОДИН — `PartitionMaintenanceWorker` (той самий дім, що й лічильник
    # збоїв вище). Факт ГЛОБАЛЬНИЙ (одна БД на всі процеси), тож семплить job-
    # процес, а не кожен скрейп: інакше три scrape-таргети (web/job/coap, §2.9)
    # віддали б три ІДЕНТИЧНІ серії — та сама причина, з якої `refresh_sidekiq_gauges`
    # гейтований `Sidekiq.server?`.
    # ⚠️ Оголошена стеля: гейджі живуть у памʼяті job-процесу й наповнюються раз на
    # добу (cron `30 0 * * *`), тож між рестартом процесу і найближчим прогоном
    # серії немає. Тому `noDataState: OK` — ВІДСУТНІСТЬ виміру не є ростом, і
    # мертвий scrape-таргет має власний дім (`sn-alert-scrape-target-down`).
    # ⊥ ЗАМЕРЗЛИЙ вимір — інша річ, і його ловить третій гейдж нижче.
    PARTITIONS_PRESENT = REGISTRY.gauge(
      :silkennet_partitions,
      docstring: "Leaf partitions currently attached to a RANGE-partitioned table (monotonic — no DROP mechanism exists yet)",
      labels: [ :table ]
    )

    PARTITIONED_TABLE_BYTES = REGISTRY.gauge(
      :silkennet_partitioned_table_bytes,
      docstring: "On-disk bytes of a RANGE-partitioned table including every partition, index and TOAST",
      labels: [ :table ]
    )

    # 🔴 Третя вісь — ЖИВІСТЬ самого приладу, і без неї дві вищі вакуумні за
    # побудовою. Обидва гейджі наповнює добовий cron у живому процесі, тож
    # «воркер перестав бігти» НЕ прибирає серію — вона ЗАМЕРЗАЄ на останньому
    # значенні. А партиції лише накопичуються, тобто замерзлий гейдж
    # НЕДООЦІНЮЄ, і алерт лишається зеленим рівно тоді, коли має кричати.
    # Це той самий клас «конфіг повний, шлях мертвий», що вже кусав §06, і він
    # найімовірніший там, де cron-планувальник переїжджає на нову платформу.
    # ⚠️ Межа: ВІДСУТНЯ серія (свіжий процес до найближчих 00:30 UTC) цим не
    # ловиться свідомо — мертвий scrape-таргет має власний дім
    # (`sn-alert-scrape-target-down`), і дублювати його тут означало б пейджити
    # на кожному деплої.
    PARTITION_SAMPLE_TIMESTAMP = REGISTRY.gauge(
      :silkennet_partition_sample_timestamp_seconds,
      docstring: "Unix time of the last successful partition growth sample (freshness witness for the two gauges above)"
    )

    # 🔴 Четверта вісь, і вона НЕ про ріст: DEFAULT-партиція є єдиною, чия
    # непорожність ламає обслуговування НЕЗВОРОТНО. Механізм виміряно, не
    # виведено: щойно в DEFAULT осів рядок місяця N, `CREATE TABLE ... PARTITION
    # OF ... FOR VALUES` для місяця N падає з `PG::CheckViolation` («updated
    # partition constraint for default partition would be violated by some
    # row»), і повідомлення НЕ містить `already exists`, тож
    # `PartitionMaintenanceWorker#ensure_partition` re-raise'ить. Далі каскад:
    # прохід падає на першій таблиці, партиції НАСТУПНОГО місяця для решти двох
    # не створюються, а `sample_growth_gauges!` стоїть ПІСЛЯ циклу — тобто два
    # гейджі вище замерзають рівно тоді, коли мали б кричати. Ретраї не лікують:
    # стан сам не змінюється, потрібен ручний DETACH/переливання/ATTACH.
    # ⚠️ Величина СВІДОМО бінарна (`EXISTS`, не `count`): рішення оператора не
    # залежить від кількості рядків — будь-який один уже блокує місяць, — а
    # `count(*)` над розрослим DEFAULT коштував би сканування саме тоді, коли
    # прилад найпотрібніший. 0 тут = здоровʼя, і воно ОЧІКУВАНЕ значення.
    PARTITION_DEFAULT_OCCUPIED = REGISTRY.gauge(
      :silkennet_partition_default_occupied,
      docstring: "1 when a table's DEFAULT partition holds any row — that row permanently blocks CREATE PARTITION for its month (no self-heal)",
      labels: [ :table ]
    )

    # ⛔ [E.64-сиблінг, ⚖️ founder 2026-09-05] `silkennet_cluster_entropy_score` ЗНЯТО
    # разом з усім трактом `entropy_anomaly` — gauge міряв криптошум зерен `K_seed`,
    # не ліс (вимір і заборона на відродження — над enum-значенням `entropy_anomaly`
    # у `app/models/ews_alert.rb`, канон — 06_03 §2.6). ⛔ Не заводити назад під
    # іншим ім'ям: кластерний передстресовий сигнал будується на ПРЯМОМУ вимірі.

    # [SLASH-1] Розходження денормалізованого active_trees_count із живим COUNT
    # (live − cached). Ненульове означає, що екрани (API й сторінки кластера, договору,
    # організації, списки дерев і шлюзів) показують хибне число дерев. Нуль тут — стан
    # за побудовою (писачів в обхід колбеків не існує), тож будь-яке відхилення є подією,
    # а не шумом (крім мілісекундного транзієнту звірки). Ряд народжується лише з розбіжністю, а звірений прохід того самого
    # процесу скидає його в 0 (06_03 §2.9).
    CLUSTER_TREE_COUNT_DRIFT = REGISTRY.gauge(
      :silkennet_cluster_tree_count_drift,
      docstring: "Live active-tree COUNT minus the denormalized active_trees_count (absent = no drift recorded since process start; reset to 0 by the next in-sync pass; nonzero means the displayed tree count is wrong)",
      labels: [ :cluster_id ]
    )

    # -----------------------------------------------------------------------
    # [06_03 §2.9 Process / runtime health] Ruby VM, GC, memory + Puma pool.
    # Refreshed on each scrape (sample_process_runtime!) — gives prod visibility
    # into memory leaks, GC pressure, and thread/worker saturation that business
    # metrics cannot. Pure Ruby stdlib (GC.stat / Thread.list / /proc / Puma::Server),
    # no extra gems (consistent with §"Чому prometheus-client").
    # -----------------------------------------------------------------------
    PROCESS_RESIDENT_MEMORY_BYTES = REGISTRY.gauge(
      :silkennet_process_resident_memory_bytes,
      docstring: "Resident set size (RSS) of the scraped process in bytes (Linux /proc; 0 elsewhere)"
    )

    RUBY_GC_COUNT = REGISTRY.gauge(
      :silkennet_ruby_gc_count,
      docstring: "Total Ruby GC runs since process start (GC.stat[:count])"
    )

    RUBY_GC_MAJOR_COUNT = REGISTRY.gauge(
      :silkennet_ruby_gc_major_count,
      docstring: "Major Ruby GC runs since process start (GC.stat[:major_gc_count])"
    )

    RUBY_GC_HEAP_LIVE_SLOTS = REGISTRY.gauge(
      :silkennet_ruby_gc_heap_live_slots,
      docstring: "Live objects on the Ruby heap (GC.stat[:heap_live_slots]); sustained growth = leak"
    )

    RUBY_THREADS = REGISTRY.gauge(
      :silkennet_ruby_threads,
      docstring: "Live Ruby threads in the process (Thread.list.size); sustained growth = thread leak"
    )

    PUMA_RUNNING_THREADS = REGISTRY.gauge(
      :silkennet_puma_running_threads,
      docstring: "Puma worker threads currently spawned (busy + idle)"
    )

    PUMA_MAX_THREADS = REGISTRY.gauge(
      :silkennet_puma_max_threads,
      docstring: "Puma configured max threads (pool ceiling)"
    )

    PUMA_POOL_CAPACITY = REGISTRY.gauge(
      :silkennet_puma_pool_capacity,
      docstring: "Puma free thread-pool capacity (0 = saturated → requests queue in backlog)"
    )

    PUMA_BACKLOG = REGISTRY.gauge(
      :silkennet_puma_backlog,
      docstring: "Puma requests waiting for a free thread (backlog; sustained >0 = under-provisioned)"
    )

    # Snapshot connection pool stats for Prometheus scraping.
    # Called from PrometheusCollector middleware or a periodic job.
    #
    # 🔴 `each_connection_pool`, НЕ `all_connection_pools` — останнього на Rails 8.1 не
    # існує, і виміряно це лише 2026-09-03, з ЖИВОГО стека: чотири ґейджі пулу не мали
    # жодної серії НІКОЛИ, тоді як сусід `sample_process_runtime!` (рядком нижче в тому
    # самому колекторі) віддавав свої. Причина тиші — `rescue` внизу: `NoMethodError`
    # є `StandardError`, тож кожен скрейп ловив його у `logger.warn`. Покриття лишалось
    # зеленим, бо request-спека на `/metrics` ці рядки ВИКОНУВАЛА — включно з `rescue`.
    # ⚠️ Оголошена ціна `rescue`: він тримає ендпоінт живим (це його призначення) і тим
    # самим робить зламаний семплер НІМИМ. Носій проти рецидиву — не він, а спека
    # `spec/middleware/prometheus_collector_spec.rb` §«DB-pool gauge refresh», що пінить
    # ЗНАЧЕННЯ в тілі відповіді: пін на «не кинуло» тут вакуумний за побудовою.
    def self.sample_connection_pool!
      ActiveRecord::Base.connection_handler.each_connection_pool do |pool|
        db_name = pool.db_config.name.to_s

        conns = pool.connections
        in_use = conns.count(&:in_use?)

        DB_POOL_SIZE.set(pool.size, labels: { database: db_name })
        DB_POOL_CONNECTIONS.set(in_use, labels: { database: db_name })
        DB_POOL_IDLE.set(conns.size - in_use, labels: { database: db_name })
        DB_POOL_WAITING.set(pool.num_waiting_in_queue, labels: { database: db_name })
      end
    rescue StandardError => e
      Rails.logger.warn "⚠️ [Prometheus] Connection pool sampling failed: #{e.message}"
    end

    # Snapshot Ruby VM / GC / memory + Puma pool stats for Prometheus scraping.
    # Called from PrometheusCollector on each scrape (cheap: GC.stat is O(1)).
    def self.sample_process_runtime!
      gc = GC.stat
      RUBY_GC_COUNT.set(gc[:count].to_i)
      RUBY_GC_MAJOR_COUNT.set(gc[:major_gc_count].to_i)
      RUBY_GC_HEAP_LIVE_SLOTS.set(gc[:heap_live_slots].to_i)
      RUBY_THREADS.set(Thread.list.size)
      PROCESS_RESIDENT_MEMORY_BYTES.set(process_rss_bytes)
      sample_puma_pool!
    rescue StandardError => e
      Rails.logger.warn "⚠️ [Prometheus] Process runtime sampling failed: #{e.message}"
    end

    # Resident set size in bytes from Linux /proc/self/status (VmRSS, kB → bytes).
    # Returns 0 on non-Linux (dev/test macOS) or if unreadable — gauge stays 0.
    def self.process_rss_bytes
      kb = File.read("/proc/self/status")[/^VmRSS:\s+(\d+)\s+kB/, 1]
      kb ? kb.to_i * 1024 : 0
    rescue StandardError
      0
    end

    # Пул того сервера Puma, що відповідає на скрейп. ⛔ Не `Puma.stats`: після fork дані є лише в майстра, і воркер
    # віддає порожній перелік — нулі саме тоді, коли всі потоки зайняті.
    # ⚠️ Стеля: у кластері видно одного випадкового воркера, а не суму (06_03 §2.9, стеля (а)).
    # У job і coap сервер — сам експортер з одним власним потоком, тож про пул процесу він не каже нічого.
    def self.sample_puma_pool!
      server = ::Puma::Server.current if defined?(::Puma::Server)
      return if server.nil? || server.app.is_a?(PrometheusCollector)

      stats = server.stats
      PUMA_RUNNING_THREADS.set(stats[:running].to_i)
      PUMA_POOL_CAPACITY.set(stats[:pool_capacity].to_i)
      PUMA_BACKLOG.set(stats[:backlog].to_i)
      PUMA_MAX_THREADS.set(stats[:max_threads].to_i)
    rescue StandardError => e
      Rails.logger.warn "⚠️ [Prometheus] Puma stats sampling failed: #{e.message}"
    end
  end
end
