---
name: telemetry-pipeline
description: "Use when working on the silken_net telemetry / Proof-of-Growth pipeline — the uplink→verification→record flow (CoAP intake → UnpackTelemetryWorker / TelemetryUnpackerService → TelemetryLog; since the W1 cut nothing is credited or minted — a frame's growth points stay in telemetry_logs.growth_points and the weekly L1 anchor's leaf), the Sidekiq strict-priority queues, TelemetryLog (RANGE-partitioned, KENOSIS — the bounds check runs in the unpacker before create!, never in the model), and the frame's integrity (one 30-byte AES-CCM frame: MIC, the replay window on its number, the device's claimed points against the server's). Examples: \"add a telemetry field\", \"change the growth-points formula\", \"why is an alert delayed\", \"decode the uplink packet\", \"why are a frame's points withheld\". Gotchas — DID=0 in a batch is DEAD (the Queen pulse rides the signed QATT-v2 header), enum predicates are prefix: true (bio_status_stress?), strict queue drain (uplink fully before alerts), never hand-roll created_at equality, a batch is judged tree by tree (rows first, alerts after) and a retry re-judges every row it landed. Bodies in gotchas.md, one generated index line each — open it before touching the intake, the unpacker, a telemetry column or its readers, the partitions or the points check. Routes to CLAUDE.md §5/§6 + the 05_02 canon, does not restate."
---

# Telemetry Pipeline

## SSOT Documents — Read These First

| Document | What it covers |
|----------|---------------|
| `CLAUDE.md §1` | One-line overview of the pipeline (sense→…→the weekly L1 anchor) |
| `CLAUDE.md §5` | Sidekiq strict-priority queues + StatusByte + AES invariants |
| `CLAUDE.md §4` | KENOSIS — the telemetry hot path carries no AR validations |
| `CLAUDE.md §6` | partitions (`created_at` discipline, by cardinality) · `vcap` = VDDA, not charge |
| `docs/05_02_Proof_of_Growth_Pipeline.md` | Living page (⚖️ 2026-12-16; the money half left with W1): the Soldier/Queen steps, the trust-origin ladder, the E.60 leaf, «who controls the SAMPLE» (mint step E and the DOC.7 guard inventory — tombstones) |
| `docs/03_04_mruby_Lorenz_Attractor.md §4.3` | The growth-points formula `m(delta_t)` (E.63) — device home, server mirror, leaf freeze (SCC, the wallet and the E.64 bucket left with W1 — `05_03` is dissolved; the E.64 record lives in `03_04 §4.3`) |
| `docs/03_05_Hardware_Symmetric_Crypto_and_Security.md §2` · `§3.1` · `§6` | Wire + decrypt chain · key source · channel summary table |

## Gotchas Not Obvious From Docs

**Bodies live in [`gotchas.md`](gotchas.md) — open it before you touch the uplink intake, the unpacker, a telemetry column or its readers, the partitions, the points check or a telemetry enqueue.** One generated line per gotcha below: the line is the CARRIER, meant to stop you mid-action; the mechanism and the bounds are in the companion. Numbering is append-only — cite `telemetry-pipeline #N`.

<!-- TELEMETRY-GOTCHAS-INDEX:AUTO — generated from gotchas.md by `ruby scripts/guard_craft_index.rb --write`; edit rules THERE, never here -->

1. DID `0x00000000` in a batch is DEAD — the Queen pulse rides the signed QATT-v2 header, so never re-add gateway metrics as a fake tree
2. Call `log.bio_status_stress?` — `TelemetryLog`'s enums are declared `prefix: true`, so a bare `stress?` raises NoMethodError and `== :stress` (a Symbol) is silently false
3. Lorenz is gone from the server too (2026-12-28), so nothing here compares a z — but Float stays the rule for the POINTS: `SilkenNet::GrowthPoints` must hit the device's claim exactly, so never recompute it in BigDecimal
4. Queue drain is strict: `uplink` (#1) drains COMPLETELY before `alerts` (#2), so a telemetry flood delays alerts — by design
5. TelemetryLog carries no validations by design (KENOSIS TITAN) — the bounds check runs in `TelemetryUnpackerService` BEFORE `create!` (the inline `SAFE_*_RANGE` guard of `process_ccm_chunk`); never add validations back to the model
6. Partition-aware lookups: never hand-roll `created_at` equality, retain only by dropping partitions, and pick the narrowing by CARDINALITY — the id-lookup helper left with W1, so the first new caller brings it BACK rather than inlining it
7. «Wire = вхід GP»: the CCM frame carries the exact EMA `delta_t` the device fed into growth points, and the server recomputes GP from it statelessly
8. `firmware_version_id` — це wire-ЗВІТ, не FK: читай через `TelemetryLog#firmware_report_*`, ніколи не джойни й не порівнюй з `BioContractFirmware.id`
9. TelemetryLog несе версію листа тижневого якоря НА РЯДКУ (`leaf_version`), і поля листа після INSERT не пише ніхто — нова leaf-формула є новою версією, не bump константи
10. Device-event 0x57 = ОКРЕМИЙ L1-канал, не телеметрія (SEC.21, 2026-07-12)
11. OTA-mismatch у розпакувальнику СПОСТЕРЕЖНИЙ (ARCH.85): колонку-гейт тепер пише форма, тож гілка біжить, але лише логує й `fw_pending` не ставить — а перш ніж довіритись гілці, гейтованій колонкою, перелічи ПИСАЛЬНИКІВ, не читачів
12. `acoustic_events` — колонка без писача: кадр акустики не везе, рядок — NULL; вердикту на цьому полі не будуй
13. Колонку під вимір заводь разом із писачем — порожня читається як вимір; а читачів колонки шукай і за спільним ВХОДОМ (мапа `latest_per_tree`, `pluck`, `select`), не лише за іменем
14. Enqueue телеметрії мусить нести момент ПРИЙОМУ — інакше живість і час вогню штампує мить ОБРОБКИ
15. Soldier-pulse НЕ є окремим кадром і не потребує гілки в розпакувальнику
16. Свідком дерева не робити числа, яке ми самі йому призначили: Лоренца в системі немає (2026-12-28), а заборона живе — ні предикатом, ні ФІЧЕЮ моделі, ні кластерним середнім
17. `TelemetryUnpackerService#perform` ПОВЕРТАЄ `Summary`, а трансляція в UI стоїть ПІСЛЯ нього — і обидві половини несучі
18. `bin/forest_simulator` шле кадр, який складає двійник вузла (`Hil::SoldierNode`), і заява в ньому ОБЧИСЛЕНА, не вигадана — бали з `rand` сервер бракував би за побудовою
19. Знято 2026-12-28 разом із 21-байтним записом: звірки статусу із серверним z більше немає
20. Стану Лоренца між кадрами більше немає (2026-12-28), а урок лишився: рівність ОДНОГО кроку не доводить рівності ЛАНЦЮГА — звіряй два обчислення на зчеплених кроках і з тією точністю стану, яку сторони зберігають
21. Кадр, якому не вірять, лічи лише через `TelemetryUnpackerService#distrust`, а пін про P0 питай у селектора правила, не в голого лічильника
22. Анти-повтор CCM — ковзне вікно `CcmReplayWindow` у Postgres на (DID, епоха ключа, що пройшов MIC), а не `Rails.cache`: пре-фільтр `rejection` стоїть до побічних ефектів кадру, авторитетний `admit!` — у транзакції рядка `TelemetryLog`
23. Знято зі зрізом W1 (DOC-T.131, 2026-12-04): зарахування балів кадру в гаманець дерева — `Wallet#credit_telemetry!` з відром ліміту E.64 і зважуванням породою — більше немає
24. Збій бази в чанку — не битий кадр: `ActiveRecord::AdapterError` `perform` піднімає після циклу, і новий `rescue` на чанк чи на тривогу не сміє його знову проковтнути
25. Лічильник повторів Sidekiq спільний для всіх помилок: коротка пауза для однієї без стелі для решти кладе джобу спати на дні
26. «Останній» кадр дерева і «що було між двома» каже номер кадру, а не `created_at`: бэклог кільця Королеви й притриманий запис лягають ПІСЛЯ новіших

<!-- /TELEMETRY-GOTCHAS-INDEX -->

## Common Tasks

- **Add telemetry field**: FIRST a row in the wire-budget ledger `03_05 §2.1` (headroom after rev2.1 is zero → a new field is a wire revision, `03_01 §1.6`) → firmware pack (`Pack_CCM_Sensor_Payload`, `firmware/common/lora_ccm.h` ⟷ `CCM_SENSOR_PAYLOAD_FORMAT`) → unpack + decide column ⊥ transient (the strip-list in `commit_telemetry`) → migration + the `TelemetryLog` row in `04_01 §3` → a leaf field means a new leaf VERSION on the row, never a field added to an anchored version (#9); add a reader only together with its writer (#13)
- **Change the growth-points formula**: a THREE-sided event — the OTA contract (`firmware/bio_contracts/metabolic_core.rb`), the server mirror (`GrowthPoints.expected_homeostasis_gp`) and a NEW leaf version once a v2 leaf is anchored (#7, #9); home `03_04 §4.3`. ⛔ Nothing downstream credits or mints the points since W1 — a «credit the frame» step is a new subject, not a restoration (bodies — tag `pre-w1-cut-2026-12-04`).
