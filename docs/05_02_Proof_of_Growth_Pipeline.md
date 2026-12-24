# 05_02: Пайплайн «Proof of Growth»

## 🎯 Мета

**Жива сторінка** (⚖️ founder 2026-12-16, «П4 — крок 3, сторінки-залишки модуля 05», [`01_03 §4`](01_03_EBFC_Enzymatic_Bio_Fuel_Cell)) — дім шляху кадру від вузла на дереві до запису `TelemetryLog`. Другу половину пайплайну — від запису телеметрії до on-chain облікових одиниць (SilkenCarbonCoin / SCC): зарахування балів у гаманець (`Wallet#credit_telemetry!`, відро E.64), мінт SCC на Polygon (Крок E, `BlockchainMintingService`, `BlockchainTransaction`), інвентар шляхів до `Wallet#lock_and_mint!` (§DOC.7) і архів-батч Ф1б (`Mrv::TelemetryArchiveBatchService`) — знято зрізом W1 разом із гаманцем (⚖️ founder «П4 — W1», [`01_03 §4`](01_03_EBFC_Enzymatic_Bio_Fuel_Cell); [`00_07`](00_07_Action_Plan_Tracker) DOC-T.131); кроки верифікації peaq DID → IoTeX ZK → Chainlink → Solana знято раніше зрізом W5 (надгробки кроків A–D, F). Назва «Proof of Growth» лишається — живий термін проєкту, хоча бали кадру сьогодні рахуються з періоду пробудження, не з росту (⚖️ Б4, [`03_04 §4.3`](03_04_mruby_Lorenz_Attractor)). Номери секцій лишаються адресами для вхідних рефів; тіло знятого — тег `pre-w1-cut-2026-12-04`. Живе тут: шлях кадру від вузла на дереві до запису `TelemetryLog` — прошивки Солдата й Королеви, розпакування, бали кадру (`delta_t` — період пробудження, ⚖️ Б4, [`03_04 §4.3`](03_04_mruby_Lorenz_Attractor); Lorenz Z як DCI/anti-fraud сигнал ECB-ери — ⚖️ 2026-10-05 гілка (Б): Лоренц іде з пристрою, [`03_04 §7.3`](03_04_mruby_Lorenz_Attractor); гомеостаз-інтерпретація — недоведена гіпотеза, ⚠️ нижче); модель довіри й драбина trust-походження L0/L1/L2; §E.60 — One-Home формули листа, Merkle-примітив і присуди листа v2 (споживачі — тижневий якір L1 [`05_04`](05_04_Ethereum_L1_State_Anchor) і lineage-бандл); SEC.11 — провенанс зерна Лоренца й подвійне обчислення; реєстр «хто контролює вибірку» (ARCH.111); присуд SILENCE-1 про тишу (у §DOC.7).

> **⚠️ [Lorenz de-risk]** Інтерпретація «Z-координата = гомеостаз/здоров'я» — **не просто недоведена, а емпірично degenerate + temp-confounded** (E.64 paired-ensemble; вирок + докази = дім [`03_04 §4`](03_04_mruby_Lorenz_Attractor), НЕ дублюю): `stress` (z<2) на cold-start не трапився (0 з 5 000; теплий ланцюг дає його рідко й холодом — [`03_04 §5.3`](03_04_mruby_Lorenz_Attractor)), `anomaly` (z>45) тригерився теплим днем. **[E.63] growth_points БІЛЬШЕ не Z-похідні** (магнітуда = `m(delta_t)` — потужність комірки, `[transitional]` до свідка росту [⊕ 2026-12-16: за Б3/Б4 `delta_t` — період пробудження, не потужність комірки — [`03_04 §4.3`](03_04_mruby_Lorenz_Attractor)]); Лоренц лишився **status-гейтом** (anomaly-поріг ρ-відносний після E.64-фіксу) + **DCI (anti-fraud) валідний незалежно** (⊕ 2026-10-05: виміряно сліпим до фальсифікатора homeostasis — P0 знято, FW.66 нога 1; під (Б) Лоренц іде з пристрою). Ground-truth-протокол Z↔health → [`05_05 §8`](05_05_Slashing_and_Risk_Policy); вердикт про стан дерева вимагає ≥1 прямого сигналу (сьогодні набір порожній; VPD — конфаундер, не сигнал), не лише Z ([`05_05 §7`](05_05_Slashing_and_Risk_Policy); слешинг, якому це правило ставило межу, знято зрізом W2). Пайплайн нижче коректний як механіка — роль Z уже демоутнута до status+DCI.

---

## ✅ Статус

- **Поточний TRL:** TRL 4 — TRL модуля 05 ([`00_03 §1`](00_03_TRL_Matrix_HIL_and_Beyond)); подія 4 → 5 модуля — [`00_03 §4.1`](00_03_TRL_Matrix_HIL_and_Beyond).
- **Шляху від кадру до ланцюга немає.** Бали кадру (`telemetry_logs.growth_points`, формула `m(delta_t)` — ⚖️ Б4, [`03_04 §4.3`](03_04_mruby_Lorenz_Attractor)) пишуться в запис і їдуть у лист якоря v2 (§E.60), але не зараховуються нікуди: гаманця, мінту й рядків грошових транзакцій немає. Тестнетні SCC на Amoy/Sepolia — датований запис; ролі `MINTER_ROLE`/`SLASHER_ROLE` на них відкликає оператор через Timelock наприкінці кампанії ([`05_04`](05_04_Ethereum_L1_State_Anchor)) [⊕ 2026-12-21: складання не планується — ⚖️ «П4 — договір NaaS» Р3, [`01_03 §4`](01_03_EBFC_Enzymatic_Bio_Fuel_Cell)]. Повернення мінту стоїть у рядку 🚦 «Перед польовим деплоєм» [`00_07`](00_07_Action_Plan_Tracker): «мінт до свідка росту — лише окремим рішенням founder-а, що називає, що міряють бали».
- **Відкрите:** пункти [`00_07`](00_07_Action_Plan_Tracker) з домом тут — E.60 · STK.5; крос-секційний — ARCH.52; 👤-ноги кінця кампанії W1 — DOC-T.131.

---

## 🔗 Cross-references

| Ресурс | Опис |
|--------|------|
| [`01_03` — EBFC Enzymatic Bio Fuel Cell](01_03_EBFC_Enzymatic_Bio_Fuel_Cell) | Дім присудів «П4 — W1» (§4: зріз мінту й гаманця), «П4 — W5» (кроки верифікації) і Б4 (формула балів лишається) |
| [`05_04` — Ethereum L1 State Anchor](05_04_Ethereum_L1_State_Anchor) | Тижневий якір L1 — споживач leaf-формули й `MerkleTree` (§E.60); модуль 05 після W1 |
| [`04_01` — Data Models and Entities](04_01_Data_Models_and_Entities) | Моделі (`TelemetryLog` — бали кадру й лист) |
| [`04_02` — Business Logic and Services](04_02_Business_Logic_and_Services) | Сервіси (`TelemetryUnpackerService`, `Mrv::TelemetryLeaf`, `Mrv::LineageReportService`) |
| [`03_04` — mruby Lorenz Attractor](03_04_mruby_Lorenz_Attractor) | Lorenz SSOT (константи, DCI parity) |
| [`00_07` — Action Plan Tracker](00_07_Action_Plan_Tracker) | Open backlog |

## 📑 Зміст

<!-- TOC:AUTO:START -->
- [Огляд](#-огляд)
- [Повна Архітектурна Схема](#повна-архітектурна-схема)
- [Детальний Опис Кожного Кроку](#детальний-опис-кожного-кроку)
- [Усі Шляхи до (Guard Inventory)](#усі-шляхи-до-walletlock_and_mint-guard-inventory-doc7)
- [Схема Полів БД (Proof of Growth State Machine) — ⚫ стан-машину знято зрізом W1](#схема-полів-бд-proof-of-growth-state-machine---стан-машину-знято-зрізом-w1)
- [Змінні Середовища та Credentials](#змінні-середовища-та-credentials)
- [SEC.11 — Lorenz Seed Provenance & Dual Computation Integrity](#-sec11--lorenz-seed-provenance--dual-computation-integrity)
- [Хто контролює ВИБІРКУ — реєстр оракулів](#-хто-контролює-вибірку--реєстр-оракулів-arch111)
- [Статус пайплайну](#-статус-пайплайну)
<!-- TOC:AUTO:END -->

---

## 💡 Огляд

"Proof of Growth" — це консенсусний пайплайн SilkenNet (trustless — цільовий намір; поточна модель довіри — §Модель довіри нижче), що доводить
сигнали вузла на дереві (Lorenz Z як DCI/anti-fraud сигнал; гомеостаз —
недоведена гіпотеза, ⚠️ §Мета) до запису `TelemetryLog`, чиє листя щотижня
засвідчує якір L1 ([`05_04`](05_04_Ethereum_L1_State_Anchor)); on-chain облікових одиниць (SCC) він із
зрізу W1 не карбує (⚖️ «П4 — W1», [`01_03 §4`](01_03_EBFC_Enzymatic_Bio_Fuel_Cell)). Пайплайн складається з двох
взаємопов'язаних частин:

1. **Firmware (Залізо + mruby)** — STM32WLE5CC Солдат обчислює Z-координату
   і пакує `status_byte` з `growth_points` на рівні дерева.
2. **Backend (Rails 8.1 + Sidekiq)** — сервер розпаковує, перевіряє й пише запис `TelemetryLog`
   із балами кадру (формула `m(delta_t)`, ⚖️ Б4) і листом для якоря (§E.60). Ноги peaq / IoTeX /
   Chainlink / Solana знято зрізом W5, гаманець і мінт SCC на Polygon — зрізом W1 (DOC-T.131).

### Модель довіри пайплайну (trust model)

> **Чесна рамка** (verify-by-data 2026-06-28 → [`00_07`](00_07_Action_Plan_Tracker) ARCH.53). ⊕ 2026-12-04 — оптимістичний мінт SCC знято зрізом W1 разом із гаманцем (⚖️ «П4 — W1», [`01_03 §4`](01_03_EBFC_Enzymatic_Bio_Fuel_Cell)): зарахування балів при розпакуванні, відро ліміту E.64, pending-мінт PATH 2 за порогом і NET-поріг [ARCH.94] пішли разом із предметом, а бали кадру лишаються в записі й листі якоря, не зараховуючись нікуди. IoTeX-ZK + Chainlink-DON (обидва знято зрізом W5) були **асинхронною anti-fraud-провенанс-перевіркою** (Lorenz Z = anti-fraud-сигнал, не health/gate — E.63), а **НЕ** синхронним gate перед кожним мінтом. Ex-post reconcile + clawback (device-Merkle-корінь ↔ намінтоване, політика [`05_05 §3.3`](05_05_Slashing_and_Risk_Policy)) не збудовано, а з W1 у нього немає й предмета: намінтованого бекенд не пише. Trust-origin per-packet — драбина **L0** (приймається беззастережно) / **L1** (Queen-attest = soft-marker, не gate) / **L2** (per-tree device-voice, North-Star).

> **[ARCH.62] Interim defense-in-depth — ⚫ знято зрізом W1** (⚖️ «П4 — W1», [`01_03 §4`](01_03_EBFC_Enzymatic_Bio_Fuel_Cell)): агрегатний детектор обсягу мінту (`Treasury::MonitorService`) обмежував blast-radius мінту, якого більше немає. Тіло — тег `pre-w1-cut-2026-12-04`.

**Oracle-driven gate (PATH 1) — ⚫ знято.** Ланцюг peaq → IoTeX → Chainlink → Solana знято зрізом W5, а гард PATH 1 разом із мінтом і колонки `telemetry_logs` (`verified_by_iotex`, `zk_proof_ref`, `chainlink_request_id`, `oracle_status`, `merkle_leaf`) — зрізом W1 одною міграцією (⚖️ «П4 — W1», [`01_03 §4`](01_03_EBFC_Enzymatic_Bio_Fuel_Cell)). Замикання PATH 1 **відмовлено остаточно** (founder-присуд 2026-07-19, ARCH.53 §🗄️ — Merkle-lineage [ARCH.12/MRV.1] дає аудитору сильніший доказ, ніж DON-переверифікація нашого ж обчислення) — підстава не відбудовувати його. Тіла — теги `pre-web3-cut-2026-11-30` · `pre-w1-cut-2026-12-04`.

---

## Повна Архітектурна Схема

> ⊕ **[DOC-T.131 · W5, 2026-11-30] Схема нижче малює конвеєр ДО зрізу W5** і не перемальовується: ноги peaq · IoTeX/W3bstream · Chainlink · Solana · Celo · The Graph · Filecoin знято, а живий шлях сьогодні — Солдат → Королева → CoAP-інтейк → `TelemetryUnpackerService` → `Wallet#credit_telemetry!` → `lock_and_mint!` → `MintCarbonCoinWorker` (PATH 2) → Polygon, плюс тижневий якір L1 [⊕ 2026-12-04: гаманець і мінт знято зрізом W1 (⚖️ «П4 — W1», [`01_03 §4`](01_03_EBFC_Enzymatic_Bio_Fuel_Cell)) — живий шлях закінчується записом `TelemetryLog`, листя якого засвідчує тижневий якір L1; кроки A–F і зарахування в гаманець зі схеми вирізано, а її фірмварна половина малює залізо до перекорінення і не перемальовується до кроку 3]. Сам грошовий шлях ріжеться блоками далі (W3 → W1), а що лишиться продуктом — ⚖️-нога «фасад проєкту» DOC-T.131 (⊕ 2026-12-01: присуджено — «Свідок без токена», токенна економіка йде з місії й фасаду; присуд — [`00_01 §1`](00_01_Vision_Mission_and_Roadmap)); перемальовувати до того — робота, яку W1 зітре.

```
╔══════════════════════════════════════════════════════════════════════╗
║  L1/L2: FIRMWARE (STM32WLE5CC/JC)                                   ║
║                                                                      ║
║  [EBFC Аноду → BQ25570 MPPT → 0.47F EDLC Суперконденсатор]         ║
║       │ >500 mV in-silico, окиснення глюкози соку                   ║
║       ▼                                                              ║
║  [STM32WLE5CC SOLDIER]                                               ║
║   ФАЗА 1: SENSE                                                      ║
║     ADC → Vcap (мВ), Temp (°C), IWDG heartbeat                      ║
║     Звуку немає: пʼєзо зрізано [HW.30] → acoustic_events = 0         ║
║     delta_t_seconds = RTC wall − база не-EXTI циклу [FW.49]          ║
║                                                                      ║
║   ФАЗА 2: mruby BioContract (on-device Lorenz) [SEC.11 + FW.6]      ║
║     ЄДИНА сигнатура: calculate_state(x,y,z,t,a,m,v,zmin,zmax)       ║
║       A) Warm continuation (RTC DR19 == "LZST"): (x,y,z) ← DR16-18   ║
║       B) Cold start (DR19 ≠ MAGIC, після VBAT loss):                 ║
║          K_seed (Flash) + epoch_day = unix_ts/86400                  ║
║          digest = HMAC-SHA256(K_seed, "init|" || epoch_day_be)       ║
║          (x₀,y₀,z₀) = bytes_to_signed_unit_floats(digest[0..23])    ║
║          ↳ identifier-as-key антипатерн (raw DID seed) ВИДАЛЕНО      ║
║     250 ітерацій Lorenz Euler → (x_final,y_final,z_final) → DR16-18  ║
║     bio_contract.rb :: BioContract.evaluate_and_pack → status_byte  ║
║     status_byte = [PanicFlag:1 | bio_status:2 | growth_points:5]    ║
║                    [FW.29 PANIC_FLAG_BIT | FW.29-PACK status bits 6..5 | gp bits 4..0]║
║                                                                      ║
║   ФАЗА 3: PACK + ENCRYPT                                             ║
║     Payload [16 bytes]: DID(N) Vcap(n) Temp(c) Acoustic(C)          ║
║                          Metabolism(n) StatusByte(C) TTL(C) Pad(a4) ║
║     AES-128-ECB hardware (CRYP module) → encrypted_payload[16]      ║
║     [post-ARCH.42; FW.2 target: AES-128-CCM 30B wire-rev2.1 з MIC]  ║
║     Prefix: DID[4] + RSSI_inverted[1] = L2 header (21 bytes total)  ║
║                                                                      ║
║   ФАЗА 4: LoRa TX / MESH RELAY                                       ║
║     Radio.Send(21 bytes) @ 868 MHz                                   ║
║     TTL-based multi-hop → anti-pingpong (seen-set cache 8 DIDs)     ║
║     Emergency TX (PANIC_TTL=5): з HW.30 без пускача, транспорт є    ║
║                                                                      ║
║  [STM32WLE5JC QUEEN + SIM7070G]                                      ║
║   LoRa RX (LORA_RX_INFINITE) → OnRxDone ISR → lora_rx_flag=1       ║
║   HAL_CRYP_Decrypt → decrypted_payload[16]                          ║
║   Process_And_Cache_Data → forest_cache[50] (CIFO EdgeCache)        ║
║   OTA Broadcast: рефлекторний постріл в ефір після кожного RX       ║
║   Queen health: ПІДПИСАНИЙ QATT-v2 header конверта [ARCH.54]        ║
║     → enqueue_envelope_health (⛔ DID=0-запис МЕРТВИЙ обабіч)       ║
║   Flush_Cache_To_Rails (кожну ~1 год + jitter):                     ║
║     binary_batch_buffer[2048] → CoAP PUT /telemetry/batch/<QUEEN_UID>║
║     via SIM7070G (LTE-M / Starlink Direct-to-Cell)                  ║
╚══════════════════════════════════════════════════════════════════════╝
        │ CoAP/UDP → port 5683 (lib/daemons/coap_listener)
        ▼
╔══════════════════════════════════════════════════════════════════════╗
║  L5: BACKEND (Rails 8.1 + Sidekiq)                                  ║
║                                                                      ║
║  [UnpackTelemetryWorker] queue: uplink (prio 1)                     ║
║    Base64 decode → AES-256-CBC decrypt (Gateway CoAP key, 32B)      ║
║    → unwrap batch → AES-128-ECB decrypt per record (Tree LoRa key)  ║
║    CCM: поточний ключ, під grace — попередній; суддя — MIC (§3.8)   ║
║    Gateway.find_by(uid:) → mark_seen!(new_ip:, at: прийом)          ║
║    ▼                                                                 ║
║  [TelemetryUnpackerService]                                          ║
║    Chunk: [DID:4][RSSI:1][Payload:16] = 21 bytes                    ║
║    Format: "N n c C n C C a4" (unpack)                              ║
║    [SEC.10] panic? = (status_byte & 0x80); якщо panic +              ║
║      panic_counter = pad_data[2..3].unpack1("n") > 0:                 ║
║      ReplayNonce.claim!(panic, DID:CTR) [SEC.39: Postgres]          ║
║      → replay → log+metric+RETURN (no log, no AlertDispatch)         ║
║    DeviceCalibration: normalize ADC → фізичні одиниці               ║
║    SilkenNet::Attractor.calculate_z_from_state(x_prev,y_prev,z_prev, ║
║      temp, acust, delta_t_s, vcap_mv) → z_value [SEC.11 sole API]   ║
║      ├─ warm: (x_prev,y_prev,z_prev) ← prev TelemetryLog.lorenz_state║
║      └─ cold: SeedDerivation.initial_state(K_seed, epoch_day) ║
║              + telemetry_log.cold_start_flag = true                  ║
║    persist tail → telemetry_log.lorenz_state_x/y/z (mirror RTC)     ║
║    growth_points = (status_byte & 0x1F) * 2 (×2 upscale, FW.29-PACK)║
║      CCM [FW.66 (Б)]: 2×expected_homeostasis_gp(ema), рахує сервер; ║
║      заява ≠ перерахунок → 0 балів кадру (утримання GP, 03_04 §7.3) ║
║    bio_status = (status_byte >> 5) & 0x03 (bits 6..5, FW.29-PACK)   ║
║    AlertDispatchService.analyze_and_trigger!(log)  [ізольовано,     ║
║      ARCH.121: виняток → лог + Sentry, запис іде далі]              ║
║    → TelemetryLog (бали кадру; лист — §E.60) ──► тижневий якір L1   ║
║                                                                      ║
║  (кроки A–F і зарахування в гаманець — ⚫ знято зрізами W5 і W1;     ║
║   тіла — теги pre-web3-cut-2026-11-30 · pre-w1-cut-2026-12-04)       ║
╚══════════════════════════════════════════════════════════════════════╝
```

---

## Детальний Опис Кожного Кроку

### Firmware: Солдат (STM32WLE5CC)

**Файл:** `firmware/soldier/main.c`

#### Фаза 1 — SENSE (Збір фізичних даних)

| Сигнал | Джерело | Формат |
|--------|---------|--------|
| `vcap_voltage` | ADC → VREFINT канал | uint16 (мВ, 0–5000; ⚠️ сирий до FW.50 — [`03_01 §1.4`](03_01_Firmware_Lifecycle_and_DMA)) |
| `internal_temp` | ADC → внутрішній датчик | int8 (°C, −45..90) |
| `acoustic_events` | з HW.30 джерела немає — завжди 0: пʼєзо зрізано ([`02_01 §6`](02_01_Hardware_Architecture_and_BOM)); байт лишається, доля слота — [`00_07` FW.59](00_07_Action_Plan_Tracker) | uint8 (0–255) |
| `delta_t_seconds` | wall-секунди RTC-календаря мінус база останнього не-EXTI циклу (`Silken_Wake_Delta_Seconds`, [`03_01 §1.4`](03_01_Firmware_Lifecycle_and_DMA)); п'єзо-кадр — сентинел «не виміряно» (з HW.30 таких кадрів немає — пʼєзо зрізано) | uint32 (перезаряд EBFC) |

> **[SEC.11]** `chaos_seed = HAL_RNG_GenerateRandomNumber()` як вхід Лоренца — **видалено** (hard cutover). Початкова точка `(x₀, y₀, z₀)` тепер деривується з per-device `K_seed` (Flash) через `HMAC-SHA256(K_seed, "init|" || epoch_day_be)` лише при cold-start після VBAT loss; у норму FW.6 RTC continuation (DR16-DR18 magic `"LZST"`) пропускає re-init. HRNG залишається лише для AES IV jitter, mesh anti-pingpong та CoAP nonce. Деталі — [`03_06 §3`](03_06_Factory_Flashing_and_Key_Provisioning).

**TinyML класи** (`silken_net_audio_model.h`): 0=Тиша, 1=Вітер, 2=Кавітація, 3=Пилка, 4=Фауна — модель є активом без носія на вузлі, на Солдаті з HW.30 не працює ([`03_03`](03_03_TinyML_Acoustic_Inference)).

#### Фаза 2 — mruby BioContract (on-device Lorenz Attractor)

**Файл:** `firmware/bio_contracts/bio_contract.rb` (ECB-ера; метаболічна формула — спільне `metabolic_core.rb`). ⚖️ [FW.66 S4] CCM-ера має власний контракт без Лоренца — `ccm_contract.rb` (`ccm_state(pt)`: 14 байт plaintext → байт статусу, ABI — [`03_04 §6`](03_04_mruby_Lorenz_Attractor)); бали пристрій там лише ЗАЯВЛЯЄ — гроші рахує сервер, а розбіжність заяви «утримує» бали кадру ([`03_04 §7.3`](03_04_mruby_Lorenz_Attractor)) [⊕ 2026-12-04: мінт знято зрізом W1 — сервер рахує бали кадру, грошей за ними немає].

**Мова:** mruby (Ruby для embedded). Компілюється в байткод `mrbc` → вбудовується
в Flash (`lorenz_bytecode[]` · у CCM-збірці `ccm_bytecode[]`) або оновлюється OTA (`MRUBY_CONTRACT_FLASH_ADDR = 0x0803F000`).

**Модуль `SilkenNet::Attractor` (firmware):**
```ruby
# ─ Константи Лоренца (BASE_SIGMA/RHO/BETA, DT, ITERATIONS, SIGMA/RHO_LIMITS,
#   BASELINE_DELTA_T_S, NOMINAL_VCAP_MV) — SSOT: 03_04 §1.2, міст-константи §6.1 (firmware↔backend
#   дзеркало). Значення тут НЕ дублюються: правити ЛИШЕ в 03_04, інакше — тихий
#   DCI-дрейф device-Z vs server-Z. [E.63] β = BASE_BETA фіксований (β-пертурбація
#   ВИДАЛЕНА; метаболізм → growth_points напряму, 03_04 §4.3).

def self.calculate_z_axis(x, y, z, temp, acoustic)   # [E.63] β фікс — без delta_t/vcap
  # [SEC.11] (x, y, z) приходять як аргументи: warm — з RTC DR16-18,
  # cold — з K_seed/epoch_day (див. evaluate_and_pack нижче). DID не є входом.
  # local_sigma (acoustic), local_rho (temp): perturbation + clamp; β = BASE_BETA
  ITERATIONS.times { dx/dy/dz → Euler integration (BASE_BETA in dz) }
  z  # Ruby Float, НЕ BigDecimal
end
```

**Модуль `SilkenNet::BioContract` (firmware) — статус і бали кадру:**
```ruby
# CRITICAL_Z_MIN/MAX, OPTIMAL_Z_TARGET — SSOT: 03_04 §4.1 + §Z→bio_status mapping.
# Смугу z_min/z_max дає C-міст аргументами (FW.8); у бойовій збірці це дефолти. НЕ дублювати тут.

def self.evaluate_and_pack(x_prev, y_prev, z_prev, temp, acoustic, delta_t_s, vcap_mv,
                           z_min = CRITICAL_Z_MIN, z_max = CRITICAL_Z_MAX)
  # (x_prev, y_prev, z_prev): warm — з RTC DR16-18; cold — з SEC.11 K_seed/epoch_day
  z_val = Attractor.calculate_z_axis(x_prev, y_prev, z_prev, temp, acoustic)  # [E.63] β фікс
  if    z_val < z_min           → status=1, growth_points=1  # stress
  elsif z_val > anomaly_ceiling → status=2, growth_points=0  # anomaly [E.64] ρ-відносна стеля local_rho + (z_max − BASE_RHO) (≈45 при ρ=28 і дефолтах), НЕ absolute — SSOT 03_04 §4
  elsif delta_t_s == DELTA_T_UNKNOWN_S → status=0, growth_points=0  # [ARCH.102] гомеостаз виміряно, метаболізм — ні: «не міряли» ≠ «зрив»
  else                          → status=0                    # homeostasis
    # [E.63] growth_points = метаболічна жвавість m(delta_t), НЕ |29−z| — SSOT 03_04 §4.3
    growth_points = Metabolic.homeostasis_gp(delta_t_s)       # 5-bit wire (5..31), metabolic_core.rb
  end
  payload_byte = (status << 5) | growth_points  # [PanicFlag:1 (FW.29) | Status:2 | GP:5]
end
```

**Точка входу з C:** `calculate_state(x_prev, y_prev, z_prev, temp, acoustic, delta_t_s, vcap_mv, z_min, z_max)` → `[payload_byte, x, y, z]` (C-міст перевіряє `RARRAY_LEN == 4`; чотири хвостові аргументи мають дефолти) — дев'ять аргументів з FW.8 (ABI-підлога — [`03_04 §6.1`](03_04_mruby_Lorenz_Attractor)). Сигнатура `calculate_state(seed, …)` ВИДАЛЕНА (SEC.11 hard cutover, pre-prod, no shim).

---

#### ⚫ FW.8 — per-species пороги Лоренца на пристрої (знято, FW.66)

> ⚫ Видачу per-species смуги на Солдат — адресна команда `0x9A`, журнал Flash-KV `0x10/0x11`, будівник `OtaPackagerService.threshold_config_body`, облік `Downlink::ThresholdBand`, родинна пара `TreeFamily#critical_z_min/max` і кластерні оверрайди — поглинуто гілкою (Б) і знято разом із кодом обабіч ([`00_07`](00_07_Action_Plan_Tracker) FW.8 · FW.66); опкод `0x9A` — RETIRED ([`03_01 §4.5а`](03_01_Firmware_Lifecycle_and_DMA)). Пристрій судить статус заводською смугою 2.0/45.0, і нею ж — DCI ([`03_04 §5.3`](03_04_mruby_Lorenz_Attractor)); пороги родин і сезонів переїжджають на сервер, де їх судитимуть прямі сигнали (нога E.64; вимірювачів ще немає). ⛔ Не відбудовувати per-species смугу на пристрої як «калібрування»: z прямим сигналом здоровʼя не є, тож I(статус; здоровʼя | входи) = 0 для будь-якої смуги (межа брейншторму, [`z_core_forks`](protocols/hardware/z_core_forks.md) §6.1); присуди — врізка [`03_04 §7.3`](03_04_mruby_Lorenz_Attractor).

---

**21-байтний пакет (binary packet format):**
```
Байти  Поле               Тип    Опис
0–3    DID (L2 header)    uint32 Апаратний ідентифікатор (SNET-XXXXXXXX raw)
4      RSSI (інвертований) uint8  -RSSI (positive byte)
────── L3 Payload (16 bytes, AES-128-ECB encrypted post-ARCH.42) ─────
5–6    Vcap               uint16 Напруга суперконденсатора (мВ)
7      Temperature         int8  Температура (зі знаком)
8      Acoustic_events    uint8  Кількість акустичних подій (з HW.30 — завжди 0)
9–10   Metabolism_s       uint16 Час зарядки EBFC δt (секунди)
11     StatusByte         uint8  [7]PanicFlag | [6:5]bio_status | [4:0]growth_points (FW.29-PACK)
12     Mesh TTL           uint8  Initial=5 → decrements on each hop
13–14  Firmware version   uint16 firmware_version_id (перші 2 байти Pad-поля: Pad[0]<<8|Pad[1])
15–16  Reserved pad       uint16 Pad[2:3] (нулі, зарезервовано)
```

**Шифрування:** **AES-128-ECB** апаратним модулем `CRYP` (`CRYP_KEYSIZE_128B`, post-ARCH.42 Variant B) → `HAL_CRYP_Encrypt`. **FW.2 target:** AES-128-CCM (30B wire-rev2.2 packet з 8-byte MIC + Frame Counter + SEC.20-звіт/voc_mv/diag/vpd, апаратно проходом `Silken_Ccm_Run`, `firmware/common/cryp_hal.h`; розкладка — [`03_05 §2.1`](03_05_Hardware_Symmetric_Crypto_and_Security)).
Заголовок [DID:4][RSSI:1] передається відкрито; payload[16] зашифровано.

#### Фаза 4 — LoRa TX + Mesh

- `Radio.Send(21 bytes)` @ 868 МГц (Europe/Ukraine)
- **Mesh relay:** TTL-based (DEFAULT_TTL=3, PANIC_TTL=5)
- **Anti-pingpong:** seen-set `recent_mesh_dids[3]` у RTC Backup Registers DR8/DR9/DR11 (FW.21: shrunk 8→3; DR10 + DR12 під EMA, vcap_x10 запаковано в low 16 біт DR12)
- **Emergency TX:** `Trigger_Emergency_LoRa_TX` з PANIC_TTL — з HW.30 без викликача: єдиним пускачем був клас пилки (`ml_event_id == 3`), а пʼєзо зрізано ([`02_01 §6`](02_01_Hardware_Architecture_and_BOM)); транспорт лишається як можливий носій [`00_07` HW.52](00_07_Action_Plan_Tracker) (🌿, не план)

---

### Firmware: Королева (STM32WLE5JC + SIM7070G)

**Файл:** `firmware/queen/main.c`

#### CIFO Edge Cache

50 слотів `EdgeCache`; слот, формати й уся логіка дедуп/вставки/витіснення — pure-заголовок `firmware/queen/cifo_cache.h` (канон — [`03_02 §2`](03_02_Queen_Gateway_Firmware)).

**Дедуплікація:** Останній пакет від кожного DID перезаписує попередній
(тільки найсвіжіші дані).

**DID = 0 зарезервовано:** бекенд відкидає нульовий DID в обох ерах (ARCH.54); здоровʼя Королеви їде не фальшивим деревом у батчі, а health-блоком у заголовку QATT-v2 ([`03_05 §2.2`](03_05_Hardware_Symmetric_Crypto_and_Security)).

> **🔐 Шарувате (layered) шифрування, НЕ повторне:** два AES-шари захищають різні скоупи — немає double-encryption чи MITM. **Внутрішній (E2EE):** Soldier шифрує 16-байтовий sensor-блок своїм per-device **AES-128** (LoRa-ключ). **Зовнішній (транспорт):** Queen додає **AES-256-CBC** як обгортку CoAP-батча (Queen→Rails). CIFO-дедуплікація потребує лише **cleartext DID** (перші 4 байти), не вмісту. ⚠️ **Zero-Trust відкрите:** поточний `EdgeCache` тримає *розшифрований* inner-payload (Queen декодує внутрішній блок) — чи Queen взагалі має його торкатись, це питання відкладеного AES-пасу **FW.2** (AES-128-CCM + MIC); деталі crypto — [`03_05 §3.7`](03_05_Hardware_Symmetric_Crypto_and_Security).

#### CoAP Batch Flush

```
Інтервал: FLUSH_INTERVAL_MS = 3_600_000 (1 година) + jitter 0–60 с
Примусовий: cache_count >= CACHE_MAX_ENTRIES - FLUSH_HEADROOM (5 вільних слотів)

Binary batch format: [DID:4][RSSI:1][Payload:16] × N entries
Транспорт: CoAP PUT /telemetry/batch/<QUEEN_UID>
           via SIM7070G (AT+CNMP=38, LTE-M/NB-IoT)
           або Starlink Direct-to-Cell
URI-Path: third segment = queen_uid (Flash-provisioned або "UNPROV-{HEX}") → Gateway lookup
```

#### OTA Downlink

```
Rails → CoAP downlink → queen RAM assembly (pending_ota_bytecode[8192])
Queen → LoRa broadcast (рефлекторний постріл після кожного RX):
  Chunk size: 11 bytes payload + 5 bytes header = 16 bytes (1 AES block)
  Format: [0x99][index:2][total:2][bytecode:11]; за тілом — 7 блоків печатки [0x9B] (FW.23, 03_06 §4)
  AES-128-ECB encrypted before TX (LoRa OTA reflex використовує той самий LoRa key, post-ARCH.42)
  Pacing: один блок на кожен почутий uplink (рефлекс-постріл) під лімітером ефіру FW.61 — фіксованої затримки немає
Soldier:
  APPLY: CRC32 → KPUB → RITE → Ed25519 → свіжість SEC.20 (03_06 §4)
  MRUBY_CONTRACT_FLASH_ADDR = 0x0803F000
  Magic check: 0x45544952 ("RITE") → load OTA bytecode
  Else → load embedded lorenz_bytecode[]
```

---

### Крок A: peaq DID Provisioning


⚫ **Знято зрізом W5 (peaq, `305d56423`)** — реєстрацію DID і колонку `trees.peaq_did` знято (міграція `RemoveW5VendorColumns`); прапор `peaq_did_compromised` і гард SEC.13 мінту знято зрізом W1 одною міграцією (⚖️ «П4 — W1», [`01_03 §4`](01_03_EBFC_Enzymatic_Bio_Fuel_Cell)). Тіла — теги `pre-web3-cut-2026-11-30` · `pre-w1-cut-2026-12-04`.

### Крок B: IoTeX W3bstream ZK-Верифікація


⚫ **Знято зрізом W5 (IoTeX + Chainlink, `da4e3acae`)** — верифікацію W3bstream, backfill і `HardwareKeyService.derive_iotex_seed` знято; колонки `verified_by_iotex` · `zk_proof_ref` знято зрізом W1 одною міграцією (⚖️ «П4 — W1», [`01_03 §4`](01_03_EBFC_Enzymatic_Bio_Fuel_Cell)). Урок кроку — нога, що без конфігу ставить джоби в чергу, палить слот (activation-gate `configured?`, ARCH.118/119) — живе в скілі `web3-pipeline` (гочі 1c–1e). Тіло — тег `pre-web3-cut-2026-11-30`.

### Trust-origin ladder — L0 → L1 → L2 [📐 КАНОН trust-походження]

> **One-Home:** це канонічний дім **trust-походження телеметрії** (наскільки криптографічно доведено, що дані прийшли від реального дерева). SE/крипто-частина (SE050, slot-map) — [`03_05 §3.7`](03_05_Hardware_Symmetric_Crypto_and_Security); L2-механізм — §E.60 нижче; залишки/міграція — [`00_07` — SE050-MIGRATION](00_07_Action_Plan_Tracker). Інші доки реферять цю секцію, не дублюють ladder.

**Чесна теза:** «дані з фізичного дерева» — це **мета (true-DePIN North-Star)**, а не сьогоднішній стан. Доказ-походження сходить трьома рунгами, і **зв'язуюче обмеження — ЕНЕРГІЯ, не крипта** (дерево має афордити передати підпис).

| Рунг | Хто підписує | Що доводить | Чого НЕ доводить | Гейт | Статус |
|------|--------------|-------------|------------------|------|--------|
| **L0** custodial | backend (підписанта W3bstream і прив'язку до peaq DID знято зрізом W5) | цілісність pipeline | фізичне походження (backend сам генерує підпис) | — | **зараз** |
| **L1** Queen-attestation | Королева (software-Ed25519, Monocypher; сім'я `EDSK` у Protected Flash — генерується фабричним хостом, **НЕ HKDF-від-master**, інакше backend міг би підробити; backend-verify проти `HardwareKey.ed25519_public_key_hex` — той самий ключ-реєстр, що M2M-auth) | crypto gateway-origin: дані пройшли крізь **реальну** Королеву, не підроблені backend'ом / injection; + integrity CBC-батча (до L1 він був malleable — без MAC) + anti-replay у nonce-вікні | per-tree authenticity (оператор контролює Королеву); replay після nonce-TTL-вікна | — (не gated на анкер/енергію/SE; Queen на LiFePO4) | 🟡 **shipped 2026-06-07** (firmware sign + backend verify + host/RSpec golden-parity; wire-дім [`03_05 §2.2`](03_05_Hardware_Symmetric_Crypto_and_Security)) **+ HIL e2e soft-verified 2026-07-02** (`queen_simulator` signed-режим → повний worker-ланцюг до БД-маркерів, `spec/integration/qatt_hil_e2e_spec.rb`). **Той самий механізм атестує й окремий device-event canary-канал** (SEC.21, тег `SLKN-QEVT1` — [`03_05 §2.2а`](03_05_Hardware_Symmetric_Crypto_and_Security)), не лише телеметрійний батч. 👤 bench-residual: EDSK-flash + e2e на кремнії |
| **L2** per-tree device-voice | **дерево саме** (SE050 non-extractable Ed25519, щотижневий Merkle-корінь) | повне device-origin, **операторо-непідробне** («голос дерева») | — | анкер-TRL + енергія (1 TX ≈ 12.8 мДж SF9 +14 dBm `RFO_LP` — ⚠️ **ECB-ера, payload 16 Б**; CCM-кадр 30 Б ≈ 17.6 мДж; Scenario C з обраним фронтендом — **беззапасна точка**, тож weekly Merkle-корінь (підпис + ≈ 5 LoRa-кадрів на тиждень — [`00_07`](00_07_Action_Plan_Tracker) SE050-MIGRATION) у запас уже не «влазить»: його ціну — довший Δt або дефіцит на тій самій каденції — міряє перерахунок [`ARCH.8`](00_07_Action_Plan_Tracker), а не переписування тут; daily-cadence = відкритий energy-⚖️ — не «39 мДж→Scenario D» [deprecated +22dBm], бо cold-boot/headroom поза цим числом; повний бюджет [`02_03 §9.6`](02_03_BQ25570_MPPT_Nano_Power)) + SE050 populate | **North-Star** (механізм = §E.60 + [`03_05 §3.7`](03_05_Hardware_Symmetric_Crypto_and_Security)) |

> **Крипта доповнює, не замінює:** L0–L2 доводять, що голос **дерева** і **цілий**; але **ЗВТ-метрологія** (STK.5) доводить, що голос **точний** (legal carbon) — 🏠 **внутрішній бюджет цієї точності рахує модель `tools/firmware/uncertainty_budget.rb`** (pure Ruby, `--assert` = HARD-гейт `docs.yml`; канон посилається сюди, не restate'ить числа): у робочій точці Variant C (Δt ≈ 1.54 год — енергомодель з обраним радіо-фронтендом і без інференсу в циклі, ⚖️ founder 2026-09-26 · зріз пʼєзо 2026-09-29, [`02_06 §7.1`](02_06_Unit_Economics_and_BOM)) комбінована `u_c ≈ 6%`, розширена `U(k=2) ≈ 12%`, і **71% дисперсії дає одна складова — `delta_t`, підсилений відображенням `m(Δt)` у ×1.9**. ⚠️ **Точність тут є функцією РОБОЧОЇ ТОЧКИ, а не лише приладу:** біля швидкого краю `U ≈ 5%`, біля повільного — `≈ 30%`, тобто енергетичний оптимум (Variant C обрано за [`02_03 §9.6`](02_03_BQ25570_MPPT_Nano_Power) з енергії — нині це беззапасна точка) і метрологічний оптимум **не збігаються**, і це ⊥ треба назвати метрологу першим. ⛔ Ланцюг бюджету зупинено на `SCC`: крок `SCC → tCO₂` (2000:1) — облікова конвенція, не вимір, тож інструментальної невизначеності не має за побудовою. ⛔ **І з цього прямо випливає межа ЛЕГАЛІЗАЦІЇ, а не лише бюджету** (⚖️ founder 2026-09-05, [`00_07`](00_07_Action_Plan_Tracker) STK.5): **повірочного шляху для КОМПОЗИТНОГО measurand'а «метаболічна жвавість → SCC» не існує** — і не через брак національного еталона чи експертизи, а за **КОНСТРУКЦІЄЮ**: останній крок ланцюга є домовленістю, а над домовленістю ЗВТ не будується. Тому ЗВТ, якого потребує ladder, є **ПОКАНАЛЬНИМ** (`internal_temp` → термометр-еталон · `vcap`-VDDA → вольтметр · `delta_t`/RTC → частотно-часовий еталон), і саме це є всім реальним змістом контакту з метрологом. ⚠️ **Межа присуду вузька:** він знімає ЛЕГАЛІЗАЦІЮ композита, не ТОЧНІСТЬ — `U(k=2) ≈ 12%` лишається чинним внутрішнім числом, а SCC як був, так і лишається utility-токеном, не compliance-інструментом. [⊕ 2026-12-04: мінт SCC знято зрізом W1 (⚖️ «П4 — W1», [`01_03 §4`](01_03_EBFC_Enzymatic_Bio_Fuel_Cell)) — ланцюг бюджету тепер закінчується балами кадру; межа присуду (ЗВТ поканальний, композит не легалізується) стоїть.] ⚠️ Дрейф-складові є **апріорними межами при нулі виміряних значень** ([ARCH.84] — писачів калібрувальних колонок у дереві немає), а **slashing** ([`05_05 §3`](05_05_Slashing_and_Risk_Policy)) робив брехню **дорогою** [⊕ 2026-12-03: знято зрізом W2 — механізму ціни брехні в бекенді сьогодні немає]: у чинній Моделі A слеш падав на ту саму організацію, що фінансує кластер, тож skin-in-game давала вертикальна інтеграція, а не bond (⚫ `operator-bond`/BIZ.13 відкликано ⚖️ 2026-08-24 разом із Моделлю B — [`05_05 §3.1`](05_05_Slashing_and_Risk_Policy)). 🔴 Третя нога при цьому **неповна**: у Моделі A бенефіціар є ще й свідком фізичної роботи, тож ціна брехні тримає лише в парі з правилом «атестатор ≠ бенефіціар», чия форма ще не обрана ([`00_07`](00_07_Action_Plan_Tracker) E.20). Трійця (origin + accuracy + skin-in-game) = довірений RWA. Жоден рунг ladder не знімає потреби у ЗВТ та економічному шарі — ⚠️ **але ЗВТ тут читається ПОКАНАЛЬНИМ**, не сертифікацією композита: та знята присудом вище.

> **Чому енергія, а не крипта, — гейт L2:** 21-байтний LoRa-кадр не має місця на підпис (Ed25519 = 64 Б) → per-record device-підпис неможливий; рішення — періодичний **Merkle-корінь** (§E.60), що амортизує один підпис на багато записів. Cadence голосу = скільки енергії дерево зібрало (сильніше дерево говорить частіше).
>
> ⊕ **2026-12-22 — мірка Б3 (абзац вище, рядок L2 і теза «зв'язуюче обмеження — ЕНЕРГІЯ» НЕ переписано; рахунок машини, не присуд).** Писано їх для вузла, що живе зі Сценарію C. За первинного елемента (⚖️ Б3, [`01_03 §4`](01_03_EBFC_Enzymatic_Bio_Fuel_Cell)) дерево енергії не збирає, тож «cadence голосу = скільки енергії дерево зібрало» і «у запас не влазить» лишились без предмета: ціна голосу — строк елемента. LS 14500, кадр щогодини, сон STOP2: ≈ 5 кадрів голосу на тиждень, кожен за повною ціною кадру CCM 30 Б із RX-вікном, — ≈ 1 % річної витрати заряду, строк 36.1 → 35.8 року; ≈ 5 кадрів щодоби — ≈ 7 %, 36.1 → 33.7 (`ruby tools/firmware/primary_cell_life.rb interval_min=58.27` і `interval_min=49.66` — той самий потік кадрів, розкладений рівномірно). Стелі моделі (мороз, пасивація, припущений каденс) — в її шапці, хімію продукту не обрано; понад них тут немає ще заряду самого підпису й холодного старту SE (старту датащит не специфікує) і сну SE — його ціна в [`03_05 §3.7`](03_05_Hardware_Symmetric_Crypto_and_Security) ⊕. Merkle-корінь лишається рішенням: 64 Б підпису в кадр не лягають, а ті самі ≈ 5 кадрів на КОЖЕН запис укоротили б строк до ≈ 13 років (`interval_min=10`) — корінь амортизує один підпис на багато записів. Чи енергія досі гейт L2 — питання подання вибору SE ([`00_07`](00_07_Action_Plan_Tracker) SE050-MIGRATION); ARCH.8, на який шле рядок L2, первинного елемента не моделює.

---

### 🔬 E.60 — Merkle CID-witness: bidirectional integrity bridge Polygon ↔ Filecoin

> ⊕ **[DOC-T.131 · W5, 2026-11-30] Filecoin-ногу цієї секції знято зрізом Filecoin (`b5457e736`):** пін і стемп листя, `TelemetryArchiveBatchWorker`, `FilecoinReconcileWorker`, `FilecoinVerificationSweepWorker`, офлайн-верифікатор `scripts/verify_archive_bundle.rb` і архівну ногу `AuditLog` (колонки — міграцією `RemoveW5VendorColumns`). Живі до W1: leaf-формула, `lib/merkle_tree.rb` (його ж споживають тижневий якір і lineage-звіт), `archive_root` у мінті й `Mrv::TelemetryArchiveBatchService` (архів-батч Ф1б іде з W1, разом із межею «Що лишається неархівованим» — нога W5 DOC-T.131). Текст нижче, що описує пін і верифікацію як живі, — стан ДО зрізу; тіла — тег `pre-web3-cut-2026-11-30`. [⊕ 2026-12-04: зрізом W1 (⚖️ «П4 — W1», [`01_03 §4`](01_03_EBFC_Enzymatic_Bio_Fuel_Cell)) знято `archive_root` у мінті, `Mrv::TelemetryArchiveBatchService` і модель `TelemetryArchiveBatch`; leaf-формула й `lib/merkle_tree.rb` W1 переживають — їх споживають тижневий якір і lineage-бандл; тіло — тег `pre-w1-cut-2026-12-04`.]

> **Статус:** ✅ leaf-рівень (2026-06-03) — `CidGenerator` (детермінований CIDv1: codec raw + sha2-256 → base32 multibase, golden-vector проти `ipfs add --raw-leaves --cid-version 1`) + content-CID guard у потоці архівації AuditLog: `ArchiveService` вбудовує самоописовий `content_cid`, `VerificationService` незалежно перераховує його (локально vs віддалено) і fail-fast при розбіжності → детект ex-post підміни архіву. ⚫ **Фаза 1б** (Polygon `archive_root`, mint-anchored батч, відвантажено 2026-07-19) — знято: пін-ногу — зрізом W5, сам батч і корінь у мінті — зрізом W1 (надгробок нижче). Трекер: [`00_07` — E.60](00_07_Action_Plan_Tracker).
> ⚖️ **Лист v2 — сирий CCM-запис: ратифіковано founder 2026-10-10 за рекомендацією (реалізація — нога [`00_07`](00_07_Action_Plan_Tracker) FW.66).** **Присуд:** лист v2 = сирий CCM-запис (DID ‖ FC ‖ шифртекст ‖ MIC) + хеш QATT-конверта, як велить ратифікована печатка (Б) — «якір сирих записів E.60» ([`03_04 §7.3`](03_04_mruby_Lorenz_Attractor)); версія листа — на рядку, не глобальна (ECB-рядки лишаються v1, мінти до фліпу не дістають хибної мітки); диспетчер версій — у свіп-воркері й офлайн-верифікаторі; підйом версії — у день фліпу FW.2. **Підстава:** під (Б) CCM-рядок z не має, тож лист v1 (`{id, did, z_value, bio_status, created_at}`) не комітив би для нього жодного виміру; сирий запис із публічною формулою робить amount виводимим краще, ніж GP у листі. **Ціна:** bytea ≈ 26–31 Б на рядок партиційованої `telemetry_logs`, два читачі вчаться версій, більший lineage-бандл; присуд 2026-07-19 «leaf-v2 (growth_points у листі) чекає фідбеку реєстру» поглинуто. **Найслабша ланка:** чи CCM-шлях зберігає QATT-конверт так, щоб хеш прив'язався до рядка, — не зміряно. ⊕ **2026-10-11 — застосовано, крім хеша QATT (FW.66 (Б) · S8):** версія на рядку, сирий кадр, диспетчер версій (`Mrv::TelemetryLeaf` — його успадковують свіп-воркер, тижневий L1, lineage й архів), обидва верифікатори (форма вище). Уточнення тексту присуду: сирий запис — повний кадр ефіру з байтом gossip (він в AAD CCM; без нього MIC не перевірити), 30 Б. «Підйом у день фліпу» виконує сам прапорець `TELEMETRY_CCM_ENABLED`: v2-рядки народжуються лише на CCM-шляху. ⚖️ **Повернуто founder-у дві ціни, знайдені застосуванням** ([`00_07`](00_07_Action_Plan_Tracker) FW.66): (1) **найслабшу ланку зміряно — конверт НЕ зберігається** (`UnpackTelemetryWorker` перевіряє підпис і відрізає конверт; у рядок доїжджає лише `gateway_attested`, `SHA256(sig)` живе 30 діб nonce'ом у Redis), тож хеш у листі зобовʼязував би щодо об'єкта, якого ніхто не тримає; (2) **підставу «amount виводимий із сирого запису» виправлено:** кадр — шифртекст сесійним ключем, який ратчет знищує (backward secrecy), тож після ротації MIC і вимір із кадру не відтворить ніхто — лист v2 зобовʼязує щодо ІДЕНТИЧНОСТІ кадру, не щодо виміру. ⛔ Вміст v2 — до фліпу FW.2: після першого заякореного v2-листа зміна = v3. ⚠️ Стеля публікації: артефакт архіву пінить кадри назавжди — шифртекст і DID; вміст розкриється лише разом зі злитим ключем сесії.
>
> ⊕ ⚖️ **2026-10-11 — обидві повернуті ціни ратифіковано за рекомендацією і застосовано (FW.66 (Б) · S8b).** Founder: «обидві ⚖️ так на рекомендацію, застосовуй». (1) **Конверт зберігається:** `qatt_envelopes` (sha256 байтів — ключ, ідентичність тримає CHECK; лише АТЕСТОВАНІ батчі з даними — неатестований нічого не доводить, heartbeat ніхто не посилає), рядок несе `qatt_envelope_sha256`, лист v2 — теж, а lineage-бандл — самі конверти, чий Ed25519-підпис офлайн-верифікатор перевіряє OpenSSL (строго S < L — ратифікований вміст спирається на SEC.43, знайдений тим самим застосуванням). (2) **Лист v2 несе виведене сервером:** вхід формули `ema_delta_t_s` (NULL — паніка; твердження сервера — розшифрований із шифртексту, якого аудитор не відкриє) і бали кадру `growth_points` до зважування (цілі; 0 або формула v2 від входу — верифікатор перевіряє їхню УЗГОДЖЕНІСТЬ, не вхід, а нуль при додатній формулі рахує «утриманням», причину лист не несе). **Формулу балів v2 ЗАМОРОЖЕНО разом із версією** (`LeafPayloadShape::V2_POINTS`, пін ≡ живій формулі на всьому u16): калібрування порогів E.63 означає лист v3, а не тихо «підроблені» старі листи — ціна, яку присуд не називав. Сума балів листя — БАЗА кредиту, не amount (коефіцієнт породи й денне відро E.64 — поза листом).
>
> ⊕ 2026-12-04 — гаманець, коефіцієнт породи й відро E.64 знято зрізом W1 (⚖️ «П4 — W1», [`01_03 §4`](01_03_EBFC_Enzymatic_Bio_Fuel_Cell)): кредиту немає, тож друга підстава S8b — «сума балів листя — база кредиту» — зникає. Бали лишаються в листі v2 як засвідчене число кадру; що вони міряють, — питання рядка 🚦 «мінт до свідка росту» ([`00_07`](00_07_Action_Plan_Tracker)). Склад листа після першого підтвердженого якоря змінюється, за прочитанням машини, лише новою версією листа (⛔ вище).
>
> ⊕ ⚖️ **2026-10-11 — дві нові ціни застосування, ДЕЛЕГОВАНО й ратифіковано.** Founder спершу «на обидва не знаю. продовжуй», далі «треба обидва ще проаналізувати, подумати і прийняти рішення, щоб не відкладати», після рішень — «обидва рішення влаштовують». **(А) Звідки аудитор знає, що ключ — Королевин.** Присуд: реєстрація й ротація Ed25519-ключа Королеви пишуться в ланцюг AuditLog організації (`HardwareKey#register_attestation_key!`, лише публічний ключ); lineage-бандл несе запис реєстрації поруч із конвертом, а верифікатор вимагає, щоб ключ був зареєстрований не пізніше за найраніший лист, що на конверт посилається. ⚠️ **Підставу звужено того ж дня ([`00_07`](00_07_Action_Plan_Tracker) ARCH.122, Opus-адверсар діфу):** «голову ланцюга щотижня запечатує L1-якір» правдиве лише для організації, що писала останньою перед якорем, — `leaf0` несе одну голову, не кожну; формулу якоря повернуто founder-у ⚖️ з рекомендацією, доти дата реєстрації для решти організацій — issuer-asserted. ⊕ **2026-10-24 звуження знято** ([`00_07`](00_07_Action_Plan_Tracker) ARCH.122, ⚖️ founder): `leaf0` несе корінь голів усіх ланцюгів, а бандл — шлях від голови своєї організації (`audit_chain_seals`); підстава «голову ланцюга щотижня запечатує L1-якір» знову правдива для кожної організації. Підстава: без незалежної точки підпис доводить лише самоузгодженість бандла — емітент, що вигадав рядки, вигадав би й ключ. Ціна: шлях доведення від запису до заякореної голови в бандл не входить — аудитор звіряє з експортом аудиту організації. Найслабша ланка: ключі, зареєстровані до зміни, історії не мають (живих Королев із ключами сьогодні немає). **(Б) Конверти — лише в lineage-бандлі (аудиторський канал), НЕ в публічному IPFS-артефакті архіву.** Підстава: публікація незворотна; підписаний заголовок не редагується, не зламавши підпис, і видає стан детектора спуфінгу (`CCM_SPOOF` / `LEGACY_DROPS`) та здоровʼя Королеви; шифртекст несе записи чужих організацій під ключем, похідним від майстра. Ціна: публіка бачить лише хеш конверта. Найслабша ланка: реєстр, що вимагатиме публічного доказу атестації, — тоді публікувати весь конверт (частково підпис не переживе).

> **🧭 Архітектурний контракт (ARCH.12 × E.60 × L2; Фаза 1а SHIPPED 2026-07-19).** Ця секція — **One-Home leaf-формули** (нижче) і структури Merkle-кореня для всіх трьох застосувань. (1) **Паралель, не вкладеність:** E.60 `archive_root` (Polygon, per-batch, archive-integrity) і тижневий `state_root` (Eth L1, [`05_04`](05_04_Ethereum_L1_State_Anchor) ARCH.12, supply-finality) — **два незалежні якорі**, що ділять ОДИН `MerkleTree` primitive + цю leaf-формулу; нуль крос-чейн зчеплення [⊕ 2026-12-04: `archive_root` на Polygon знято зрізом W1 — лишились тижневий `state_root` і lineage-бандл, і примітив із leaf-формулою тепер їхні]. (2) **leaf = Z** (не λ — λ many-to-one → слабший DCI, Beyond-TRL-9 [`03_04 §5`](03_04_mruby_Lorenz_Attractor)). (3) **hash = sha256** (One-Home з anchor + Filecoin CID; keccak/OZ-`MerkleProof` — upgrade-path лише за on-chain-verify споживача, YAGNI). (4) Примітив **ієрархічний** (cluster-subtree → root) — мапиться на L1/L2/L3 ([`00_07` ARCH.1](00_07_Action_Plan_Tracker)) і не впирається у scale ([`00_07`](00_07_Action_Plan_Tracker) ARCH.52). L2 device-voice clawback-policy при mismatch — [`05_05 §3.3`](05_05_Slashing_and_Risk_Policy).
>
> **✅ Фаза 1а (перший споживач = ISO-звіт/MRV.1, founder 2026-07-19):** примітив `lib/merkle_tree.rb` SHIPPED (RFC-6962 domain-sep 0x00/0x01 · promotion непарного вузла · hash-of-hex · двоярусність = композиція verify×2 у споживачах, примітив ярусів не знає) + **код-дім leaf-формули = `Mrv::TelemetryLeaf`** з піненою серіалізацією скалярів: `device_uid = tree.did` (`Tree#device_uid` НЕ існує — did під `attr_readonly`, лист не «переїжджає»), `z_value = BigDecimal#to_s("F")` (plain fixed-point, НЕ scientific-notation; NULL → JSON null — рядок ніколи не виключається), `bio_status` = сирий enum-integer (rename-proof), `created_at = utc.iso8601(6)`. Версія листа — на РЯДКУ (`telemetry_logs.leaf_version`, без дефолту схеми; пару «версія ⟷ кадр» тримає CHECK `telemetry_logs_leaf_version_shape`), тож зміна формули = нова версія, а історичні корені перераховуються формулою своїх рядків. ⊕ **Лист v2** (FW.66 (Б) · S8 + S8b, CCM-рядок — z немає): `{leaf_version: 2, telemetry_log_id, device_uid, raw_record, qatt_envelope_sha256, ema_delta_t_s, growth_points, created_at}`, де `raw_record` — сирий кадр ефіру 30 Б (DID ‖ gossip ‖ FC ‖ шифртекст ‖ MIC) у нижньому hex, `qatt_envelope_sha256` — хеш підписаного конверта батча (нижній hex | null — не атестовано), `ema_delta_t_s` — вхід формули балів (ціле | null — паніка; твердження сервера), `growth_points` — бали кадру (ціле: 0 або формула v2, заморожена в `LeafPayloadShape::V2_POINTS`; зважування породою й відра E.64 з W1 немає); v1-payload версії не декларує (його пінить золотий вектор), v2 — ключем. Форму обох версій офлайн судить `lib/leaf_payload_shape.rb` (точні ключі; DID у перших 4 байтах кадру = `device_uid`; дослівний повтор кадру; невідома версія — відмова; версія схеми/артефакту й мітки ⟷ версії листя) у обох верифікаторах; lineage ще й: один `telemetry_log_id` — один лист на весь бандл, лист не двоїться в кредиті, «sealed» виводиться з наявності кореня, а не з мітки файлу. ⊕ [DOC-T.131] Lineage-верифікатор відтоді кредитів і їхнього `seal` (sealed/unsealed) не знає: один `telemetry_log_id` — один лист, субкорінь вікна — з усього його листя, схема одна (`silken.mrv.windows.v1`), тож пара «версія схеми ⟷ версія листя» лишилась архівному верифікатору, а lineage-бандлу — відмова невідомої версії формою листа. Мітка tx `telemetry_lineage_version` і шапка артефакту кажуть НАЙВИЩУ версію листя вікна/батчу з тих самих рядків, що хешуються (мінт до фліпу — 1; порожнє вікно чи збій кореня — NULL, не вигадана) [⊕ 2026-12-04: мітку tx і артефакт архіву знято зрізом W1 разом із `blockchain_transactions` і архів-батчем]. Живі споживачі: Eth-L1 `state_root` ([`05_04 §Merkle`](05_04_Ethereum_L1_State_Anchor)) + lineage-вікна дерев (MRV.1, `Mrv::LineageReportService`); Polygon `archive_root` (Фаза 1б) знято зрізом W1.
>
> **✅ Leaf-guard озброєно (2026-07-04):** `FilecoinVerificationSweepWorker` (cron 04:40 UTC, queue `low`) кличе `VerificationService#verify!` двома вибірками — свіжо-заархівовані (24h-вікно, кожен архів звірено хоч раз) + **випадкова вибірка старших** (ex-post підміна можлива будь-коли — самі свіжі не покривають threat-model). Mismatch → ERROR-лог + `silkennet_filecoin_verification_failures_total{reason=cid_mismatch|chain_hash_mismatch}` ([`06_03 §2.8`](06_03_Prometheus_Observability)); integrity-fail не «лікується» retry, gateway-флейк = unreachable (не failure). Вибірка старших — `ORDER BY RANDOM()` O(n) `[transitional]`, апгрейд-шлях TABLESAMPLE при мільйонах архівів.

**Фаза 1б — Polygon `archive_root` (mint-anchored архів-батч) — ⚫ знято зрізом W1** (⚖️ «П4 — W1», [`01_03 §4`](01_03_EBFC_Enzymatic_Bio_Fuel_Cell)): побудова батча в мінті (`Mrv::TelemetryArchiveBatchService`, `Mrv::LineageWindow`), модель `TelemetryArchiveBatch`, параметр `archiveRoot` у `mint`/`batchMint` контракту SCC і семантика кореня диспатчу пішли разом із мінтом; пін-ногу й офлайн-верифікатор архіву знято раніше зрізом W5. Тіла — теги `pre-web3-cut-2026-11-30` · `pre-w1-cut-2026-12-04`.

**Верифікація lineage-бандла** (`scripts/verify_lineage_bundle.rb`; живе): форма листа за версією (`lib/leaf_payload_shape.rb`; у v2 — DID кадру) + той самий сирий кадр під різними листами — відмова + один `telemetry_log_id` — один лист на весь бандл + **[S8b]** бали v2 ⟷ заморожена формула від `ema_delta_t_s` (утримання рахується, третє значення — відмова). Конвертів QATT публічний артефакт архіву не ніс (⚖️ 2026-10-11 ↑ — лише хеш і лічба «з конвертом / без»); їх, із записом реєстрації ключа Королеви, несе lineage-бандл, і верифікатор перевіряє хеш, рамку й Ed25519-підпис кожного (OpenSSL, строго S < L — самоперевірка на векторі RFC 8032 перед першим), посилання листя на конверт в обидва боки, місткість конверта (листів на нього не більше, ніж 31-байтних CCM-записів уміщає шифртекст) і дати — прийом і реєстрацію ключа не пізніше за найраніший лист, що на конверт посилається, з допуском 5 хв на годинники хостів (час, запечатаний у самому листі, — єдиний, якого емітент заднім числом не пересуне). ⚠️ Дерево організації А, почуте Королевою організації Б, приносить у бандл А конверт Б із записом реєстрації з ланцюга Б: верифікатор рахує таких «Королев інших організацій», а ключ звіряється з експортом аудиту Б. Що ключ Королевин — звірка запису з експортом AuditLog організації; що кадр лежить усередині конверта — issuer-asserted (шифртекст під ключем Королеви). Issuer-asserted (чесно задекларовано в скрипті): бали кадру — твердження сервера (v1 балів не несе — лише Z; сум токенів бандл не несе), повнота набору — лише в межах поданих вікон; перевірка повтору ловить лише ДОСЛІВНИЙ повтор — ключі в емітента.

**Що лишається неархівованим (чесна межа):** з W1 — уся телеметрія: mint-anchored архів-батч Ф1б знято разом із мінтом (⚖️ «П4 — W1», [`01_03 §4`](01_03_EBFC_Enzymatic_Bio_Fuel_Cell)), іншої availability-ноги немає. Тижневий `state_root` (гілка А) її **АНКОРИТЬ** (hash на Eth-L1, всі логи кластерів), але availability-ноги не має — впаде ретеншн, ці якорі стануть вакуумними. Weekly-archive нога = 🔗-gated founder-рішенням 2026-07-19 (свідомо чекаємо compliance-вимогу; [`00_07`](00_07_Action_Plan_Tracker) E.60-residual). (Якір на тому самому `MerkleTree` primitive — тижневий state-root [`05_04`](05_04_Ethereum_L1_State_Anchor) ARCH.12; паралельного йому `archive_root` з W1 немає — архітектурний контракт вище. Майбутній L2-рунг (device-voice) споживатиме той самий leaf/root.)

---

### Крок C: Oracle-маркування (Chainlink demoted — ARCH.53)


⚫ **Знято зрізом W5 (`da4e3acae`)** — диспетчер Chainlink (local marker) і ґейдж `TELEMETRY_ORACLE_DISPATCHED_ROWS` знято; колонки `chainlink_request_id` · `oracle_status` знято зрізом W1 одною міграцією (⚖️ «П4 — W1», [`01_03 §4`](01_03_EBFC_Enzymatic_Bio_Fuel_Cell)). Тіла — теги `pre-web3-cut-2026-11-30` · `pre-w1-cut-2026-12-04`.

### Крок D: Oracle Callback — ⚪ latent [ARCH.53]


⚫ **Знято зрізом W5 (`da4e3acae`)** — ендпоінт `POST /api/v1/oracle_callbacks` (маршрут, throttle, HMAC) знято; PATH 1 входив у мінт лише звідси, а його гард пішов разом із мінтом зрізом W1 (Крок E, §DOC.7 — надгробки). Заборона «точна рівність по `created_at`», яку крок ілюстрував, живе в `CLAUDE.md §6` і [`04_01`](04_01_Data_Models_and_Entities) (S6.16). Тіло — тег `pre-web3-cut-2026-11-30`.

### Крок E: EVM Мінтинг SCC/SFC на Polygon — ⚫ знято зрізом W1


⚫ **Знято зрізом W1** (⚖️ «П4 — W1», [`01_03 §4`](01_03_EBFC_Enzymatic_Bio_Fuel_Cell)) — мінт `BlockchainMintingService` з воркерами, KYC-гард бенефіціара, гард SEC.13, перевірка балансу оракула, rate-limit RPC, Dynamic Tax, ABI `mint`/`batchMint` з `archiveRoot` і відкат `MintingRollbackService`; той самий зріз зносить контракти SCC і Timelock. Тестнетні SCC на Amoy/Sepolia — датований запис, ролі `MINTER_ROLE`/`SLASHER_ROLE` відкликає оператор через Timelock наприкінці кампанії ([`05_04`](05_04_Ethereum_L1_State_Anchor)) [⊕ 2026-12-21: складання не планується — ⚖️ «П4 — договір NaaS» Р3, [`01_03 §4`](01_03_EBFC_Enzymatic_Bio_Fuel_Cell)]. Тіло — тег `pre-w1-cut-2026-12-04`.

### Крок F: Solana Мікро-Винагорода (паралельно з EVM)


⚫ **Знято зрізом W5 (Solana, `2620c0f4b`)** — мікровинагороди USDC, батч-виплати (E.61), гаманець SOL і флоат USDC у treasury; пускач стояв лише в колбеку Кроку D, тож нога не стріляла жодного разу. Рядки `solana`/`usdc` знято зрізом W1 разом із таблицею `blockchain_transactions` (⚖️ «П4 — W1», [`01_03 §4`](01_03_EBFC_Enzymatic_Bio_Fuel_Cell)), а з ними й предмет уроку «валюта рядка ⊥ транспорт» (ARCH.120); сам урок — для наступного грошового рядка — живе в гочі `web3-pipeline` #34. Тіла — теги `pre-web3-cut-2026-11-30` · `pre-w1-cut-2026-12-04`.

## Усі Шляхи до `Wallet#lock_and_mint!` (Guard Inventory) [DOC.7]

> Заголовок лишено дослівним свідомо: на його slug шле `runbook_url` живого алерту балансу оракула (спільного з якорем), а також картки [`04_01`](04_01_Data_Models_and_Entities) і [`04_02`](04_02_Business_Logic_and_Services); суфікс зламав би ці адреси.

⚫ **Знято зрізом W1** (⚖️ «П4 — W1», [`01_03 §4`](01_03_EBFC_Enzymatic_Bio_Fuel_Cell)) — `Wallet#lock_and_mint!` разом із гаманцем, інвентар шляхів до нього (PATH 1 — PATH 5) з guard-ланцюгами та інваріантами, обхід oracle-гейту tokenomics-шляхом [S6.12], KYC-периметр бенефіціара, гард SEC.13 і дротовані спостерігачі money-тракту. Тіло — тег `pre-w1-cut-2026-12-04`. Живе тут — присуд SILENCE-1 про тишу (2026-09-04), бо його друга половина судить бали кадру, а не гроші:

> - ⚖️ **Свіжість сигналу дерева НЕ є гейтом ЖОДНОГО шляху, і це ПРИСУД, а не пропуск** (SILENCE-1, 2026-09-04). `TokenomicsEvaluatorWorker.eligible_wallets` фільтрує лише `trees.status: :active`; `Wallet#lock_and_mint!` про `last_seen_at` не питає жодною гілкою; `Tree.silent`/`Tree#fresh_signal?` не читає ЖОДЕН money-path сайт. Підстава — гейт був би **порожній за побудовою**: `lock_and_mint!` блокує `(available/threshold).floor × threshold`, тож після кожного мінту залишок < порогу, а мовчазне дерево нового порогу не набере (воно перестало заробляти). ⛔ Утримувати мінт «про всяк випадок» відкинуто окремо: бали зароблені минулими кадрами, а тиша не є доказом смерті — машина знімає твердження про СИГНАЛ і не про світ за ним. 🔴 **Умова перегляду названа: поява будь-якого механізму, що накопичує хвіст ≥ порогу при мовчазному дереві** — і сьогодні такий існує (KYC-скіп: хвіст росте без стелі, при розблокуванні мінтиться ВЕСЬ, включно з періодом тиші). Тобто ризик несе не тиша, а ПАРА «тиша × заблокований мінт». [⊕ 2026-12-04 — W1 (⚖️ «П4 — W1», [`01_03 §4`](01_03_EBFC_Enzymatic_Bio_Fuel_Cell)): мінту, гаманця, `TokenomicsEvaluatorWorker` і KYC-скіпу більше немає, тож ця половина присуду лишилась без предмета — гейта на свіжість ставити нема на що, а умова перегляду — без інстансу; текст вище НЕ переписано.]
> - ⚖️ **ДЗЕРКАЛЬНА половина того самого присуду: тиша не ЗАРОБЛЯЄ — окремого time-weighted нарахування GP за pulse не буде** (SILENCE-1, 2026-09-04; кредит-половину — «неспостережувану тишу не кредитувати» — ратифіковано founder 2026-07-20, і коду вона не додала: присуд зафіксував поведінку, яка вже була). Це **підстава під ⛔ вище** («бали зароблені минулими кадрами»): телеметрія зараховує рівно ОДНИМ продовим викликом — `Wallet#credit_telemetry!` у `TelemetryUnpackerService#commit_telemetry` на ОТРИМАНИЙ кадр, тож нуль кадрів = нуль балів **за побудовою**, а не за політикою (відро ліміту E.64, [`03_04 §4.3`](03_04_mruby_Lorenz_Attractor), наповнюється тишею як ДОЗВІЛ, не як баланс). ⊕ Відмова позитивна, не скупа: pulse засвідчує ІСНУВАННЯ, `m(delta_t)` міряє МЕТАБОЛІЗМ — довга тиша приходить великим `delta_t` і сама себе здешевлює, тож окремий шар рахував би той самий інтервал **удруге, ще й екстраполяцією замість виміру**. ⛔ Не відбудовувати: це заповнення прогалин ВЛАСНОЇ вибірки (контролер вибірки, не значень), тож повернути питання може лише новий ВИМІР, ніколи нова формула. ⚠️ **Межа прайсингу названа, щоб «інтервал уже все оплачує» не читалось сильніше за правду:** шкала `m` вироджується на `DELTA_T_SLOW_S` = 7200 с — далі бали стоять на підлозі `GP_HOMEO_MIN`, тобто дві години тиші й два тижні коштують ОДНАКОВО; вище того wire-`dT` ще й сатурується @0xFFFF (≈18.2 год). Формула, пороги й підлога — [`03_04 §4.3`](03_04_mruby_Lorenz_Attractor) (дім, тут не дублюємо). ⊕ HW.54 Р3 (2026-10-25): «МЕТАБОЛІЗМ» читати «`delta_t` — за задумом перезаряд комірки» ([`01_03 §4`](01_03_EBFC_Enzymatic_Bio_Fuel_Cell)); аргумент «інтервал уже оплачує тишу» стоїть. ⊕ ⚖️ 2026-11-27 — Б4 ([`01_03 §4`](01_03_EBFC_Enzymatic_Bio_Fuel_Cell) ⊕ Б4): на фіксованому каденсі (Б3: енергогейта немає, `delta_t` — період пробудження) підстава «довга тиша приходить великим `delta_t` і сама себе здешевлює» не стоїть — інтервал між кадрами константа [⊕ 2026-12-19: ± зсув щоциклу (⚖️ 2026-12-19, [`03_01 §1.10`](03_01_Firmware_Lifecycle_and_DMA)) — висновок той самий: пропущений кадр `delta_t` наступного не подовжує], і пропущений кадр — лише пропущені бали; тож «аргумент … стоїть» у ⊕ Р3 для фіксованого каденсу нечинний (текст вище НЕ переписано). Друга підстава («екстраполяцією замість виміру»), сам присуд і ⛔ стоять, і «нуль кадрів = нуль балів за побудовою» — теж. ⊕ 2026-12-04 — W1 (⚖️ «П4 — W1», [`01_03 §4`](01_03_EBFC_Enzymatic_Bio_Fuel_Cell)): зарахування в гаманець (`Wallet#credit_telemetry!`) і відро E.64 знято разом із гаманцем — бали кадру лишаються полем отриманого кадру (`telemetry_logs.growth_points`) і листа якоря (⚖️ Б4), тож «нуль кадрів = нуль балів» стоїть і далі, тепер — як властивість рядка, а не зарахування.
>
> ⊕ 2026-12-04 — гаманець і мінт знято зрізом W1: перша половина (свіжість сигналу не гейтує мінт) і умова її перегляду (пара «тиша × заблокований мінт») предмета більше не мають. Друга половина стоїть для балів кадру: нуль кадрів дає нуль балів у записі й листі якоря за побудовою, і ⛔ «не відбудовувати» окреме нарахування за pulse лишається забороною. Залишковий ризик компрометації ключа дерева після W1 — підроблені бали в записі й листі, не гроші; захист — FW.1/SEC.3, CCM FW.2 і ре-провізіонування в нову епоху ([`03_05 §3.8`](03_05_Hardware_Symmetric_Crypto_and_Security)), безключовий повтор маяка часу — SEC.42 ([`03_05 §2.4`](03_05_Hardware_Symmetric_Crypto_and_Security)).

### Інваріанти для всіх шляхів — ⚫ знято зрізом W1

Знято разом із секцією; тіло — тег `pre-w1-cut-2026-12-04`.

---

## Схема Полів БД (Proof of Growth State Machine) — ⚫ стан-машину знято зрізом W1

⚫ Колонки PATH 1 на `telemetry_logs` (`verified_by_iotex`, `zk_proof_ref`, `chainlink_request_id`, `oracle_status` зі станами й частковими індексами), штамп архів-батчу `merkle_leaf` (E.60 — CID листа, яким pin-воркер стемпив рядок; парний `archive_root` лишився), `trees.peaq_did_compromised` і таблицю `blockchain_transactions` знято зрізом W1 одною міграцією (⚖️ «П4 — W1», [`01_03 §4`](01_03_EBFC_Enzymatic_Bio_Fuel_Cell)); тіло — тег `pre-w1-cut-2026-12-04`. Живі поля запису, які несе цей пайплайн (повна картка — `TelemetryLog` у [`04_01`](04_01_Data_Models_and_Entities)):

```
telemetry_logs  [PARTITION BY RANGE(created_at)]
  ├─ z_value              :decimal           Lorenz Z (BigDecimal 18 precision)
  ├─ growth_points        :integer           [FW.29-PACK] stored 0..62 = wire bits [4:0] (0..31) × 2 backend upscale; CCM — 2 × серверний перерахунок (FW.66 (Б))
  └─ bio_status           :integer enum      0=homeostasis|1=stress|2=anomaly|3=vm_error
```

---

## Змінні Середовища та Credentials

> 🏠 **One-Home — [`06_04 §2.1`](06_04_Secrets_Checklist)** (семантика кожної runtime-змінної й чим коштує її відсутність) + [`06_04 §1`](06_04_Secrets_Checklist) (чек-лист заведення). Поіменного інвентаря тут не ведемо.
>
> ⛔ **Виміряно й відкинуто 2026-09-04 (DOC-T.98) — копія була хибна на ДВОХ осях одразу, і обидві ведуть у той самий бік «є запобіжник, якого нема».**
> (а) Вона іменувала ключі як `credentials.<x>`, тобто подавала vault **живим домом**. Це спростовано [SEC.22 Phase-2, 2026-09-02]: живий шлях кожного рядка є `ENV["X"].presence || credentials.x`, а `credentials.yml.enc` образ узагалі не несе — перелік у [`06_04`](06_04_Secrets_Checklist) є **локальним фолбеком, не продовим домом**.
> (б) Колонка «Обовʼязкова» стверджувала `✅ Так` для peaq/IoTeX, а рядок peaq додавав «raises при відсутності». Після [ARCH.118 · ARCH.119] обидві ноги стали **activation-gated** (а зрізом W5 — знятими): без обох значень не робиться ані enqueue, ані виконання — воркер виходить WARN-ом, `peaq_did` чесно лишається `nil`, `verified_by_iotex` чесно `false`. **Несконфігурована зовнішня нога тут не гард, а вимкнений канал** — і сам цей файл документує гейт IoTeX за 340 рядків вище, тобто копія розходилась із власним доком.
>
> Що лишається несучим ТУТ і живе в кроках конвеєра вище: **[ARCH.47]** `ORACLE_MINTER_PRIVATE_KEY` і `ORACLE_SLASHER_PRIVATE_KEY` мусили резолвитись у РІЗНІ адреси ([E.2] — фізичний розділ blast-radius; мінтер не палить, слешер не емітує) [⊕ 2026-12-03: ключ слешера знято з бекенду зрізом W2 — розділ тримає деплой: `Deploy.s.sol` вимагає «мінтер ≠ слешер», до W1] [⊕ 2026-12-04: ключ мінтера знято з бекенду зрізом W1, а `Deploy.s.sol` — разом із контрактами SCC і Timelock (⚖️ «П4 — W1», [`01_03 §4`](01_03_EBFC_Enzymatic_Bio_Fuel_Cell)): бекенд-ключів грошового шляху немає, розділ E.2 стоїть лише на тестнетних SCC до відкликання ролей оператором ([`05_04`](05_04_Ethereum_L1_State_Anchor))] [⊕ 2026-12-21: складання не планується — ⚖️ «П4 — договір NaaS» Р3, [`01_03 §4`](01_03_EBFC_Enzymatic_Bio_Fuel_Cell)].

> **[ARCH.47]** `ORACLE_MINTER_PRIVATE_KEY` і `ORACLE_SLASHER_PRIVATE_KEY` мусили резолвитися в РІЗНІ адреси: однакові ключі дали б їм один Kredis-lock `lock:web3:oracle:<addr>` → mint стопорив би time-sensitive slash (а `LockTimeout` там тихо обривав burn) [⊕ 2026-12-03: бекенд-ключа слешера з W2 немає — бут-перевірка розділення без предмета]. Під `WEB3_STRICT_MODE` `Security::Web3NetworkGuard` boot-енфорсить розділення + відмовляє значенню під retired-ім'ям `ORACLE_PRIVATE_KEY` (канон розділення ключів — [`00_04 §6`](00_04_Nature_as_a_Service_Contracts); INF.22) [⊕ 2026-12-04: бекенд-ключа мінтера з W1 немає — його ім'я стає RETIRED, як слешерове з W2, а перевірка розділення лишається без предмета].

---

## 🔬 SEC.11 — Lorenz Seed Provenance & Dual Computation Integrity

> **Cross-ref:** дизайн і threat model — [`03_06 §3`](03_06_Factory_Flashing_and_Key_Provisioning); сервіс — [`04_02` — SilkenNet::SeedDerivation](04_02_Business_Logic_and_Services#silkennetseedderivation--sec11); poetics — [`03_04 §2.1` , §3 Крок 1](03_04_mruby_Lorenz_Attractor); SEC.11 в трекері — [`00_07` — SEC.11](00_07_Action_Plan_Tracker).

### Чому це частина Proof of Growth, а не суто security task

Статус і бали кадру, які пишуться в запис і засвідчений лист якоря, у ECB-ері виводяться з Z (мінт SCC, якому вони були входом, знято зрізом W1 — ⚖️ «П4 — W1», [`01_03 §4`](01_03_EBFC_Enzymatic_Bio_Fuel_Cell); ZK- та oracle-ноги — зрізом W5). До SEC.11 атакер з знанням open-source формули Лоренца та публічного DID (їде відкритим текстом у `[DID:4]` префіксі LoRa-пакета) міг **підрахувати очікуваний Z для будь-якого дерева** і підробити телеметрію з валідним `status_byte`. `check_z_divergence!` мовчав, бо порівнював категорії (homeostasis/stress/anomaly), не саму величину Z — Float vs BigDecimal drift після 250 ітерацій Ейлера робив числове порівняння неможливим. Identifier-as-key антипатерн.

### Hard cutover (pre-prod, 2026-05-02)

| Шар | Зміна | Файл / артефакт |
|-----|-------|----------|
| Schema | Нові колонки `hardware_keys.lorenz_seed_hex` (NOT NULL), `telemetry_logs.lorenz_state_x/y/z`, `telemetry_logs.cold_start_flag` | `db/migrate/20260502090000_add_lorenz_seed_provenance_columns.rb` |
| Crypto core | `SilkenNet::SeedDerivation` — HKDF-SHA256 + HMAC-SHA256 + signed-unit-float unpack; raises `SecurityError` без `PROVISIONING_MASTER_KEY` (no fallback) | `app/services/silken_net/seed_derivation.rb` |
| Provisioning | `HardwareKeyService.provision` атомарно деривує AES key + K_seed одним викликом | `app/services/hardware_key_service.rb` |
| Attractor | Sole entry-point `Attractor.calculate_z_from_state(x_prev, y_prev, z_prev, …)`; legacy `calculate_z(seed, …)` ВИДАЛЕНО | `app/services/silken_net/attractor.rb` |
| Unpacker | Per-tree dispatch: warm tail з попереднього `TelemetryLog.lorenz_state_*`, cold start з `K_seed/epoch_day` + `cold_start_flag = true`; persist tail | `app/services/telemetry_unpacker_service.rb` |
| Firmware | mruby `bio_contract.rb` єдина сигнатура `calculate_state(x, y, z, …)` ECB-ери (CCM-ера — `ccm_state(pt)`, FW.66 S4); chaos_seed та DID-as-seed видалено | `firmware/bio_contracts/bio_contract.rb` |
| Parity | Host-test OpenSSL HKDF/HMAC ↔ `silken_sha256.h` на MCU (детерміновані вектори + 100-case fuzz mirror Ruby) | `firmware/test/test_seed_derivation.c` |

### Cold-start vs Warm continuation dispatch у `TelemetryUnpackerService`

```ruby
prev_tail = tree.telemetry_logs
              .where.not(lorenz_state_x: nil)
              .order(created_at: :desc)
              .first

if prev_tail
  # Warm path (норма) — дзеркалить firmware FW.6 RTC DR16-DR18 continuation
  x0, y0, z0 = prev_tail.lorenz_state_x, prev_tail.lorenz_state_y, prev_tail.lorenz_state_z
  cold_start = false
else
  # Cold path — лише після VBAT loss / провізіонування / повного reboot
  raise MissingLorenzSeedError unless tree.hardware_key&.binary_lorenz_seed.present?
  # [ARCH.41] Доба береться з моменту ПРИЙОМУ пакета (job-аргумент
  # `received_at`, зафіксований інтейком), а НЕ з `created_at` рядка й не з
  # `Time.now`: обидві останні величини рухаються разом зі СПРОБОЮ, тож
  # Sidekiq-ретрай через межу півночі UTC дав би іншу добу → інший (x₀,y₀,z₀)
  # → категоричний DCI-мисматч на чесному дереві. Пристрій деривує зі свого
  # RTC-дня, зафіксованого в момент передачі — прийом до нього найближчий.
  epoch_day  = received_at.utc.to_i / 86_400
  # ⚠️ Метод ПОЗИЦІЙНИЙ (`initial_state(seed_bytes, epoch_day = current_epoch_day)`),
  # не kwargs.
  x0, y0, z0 = SilkenNet::SeedDerivation.initial_state(
                 tree.hardware_key.binary_lorenz_seed, epoch_day
               )
  cold_start = true
end

z = SilkenNet::Attractor.calculate_z_from_state(
      x0, y0, z0, temp_c, acoustic, metabolism_s, voltage_mv
    )

telemetry_log.update!(
  z_value:         z,
  lorenz_state_x:  Attractor.last_state[:x],
  lorenz_state_y:  Attractor.last_state[:y],
  lorenz_state_z:  Attractor.last_state[:z],
  cold_start_flag: cold_start
)
```

**Інваріант:** обидві сторони (Soldier mruby + backend Ruby) стартують з **байт-ідентичного** `(x₀, y₀, z₀)` для тієї самої пари `(K_seed, epoch_day)`. Daily epoch rotation (UTC, 86400 сек) синхронізована через FW.20 `CMD_TIME_SYNC` → forward secrecy ≤ 24 год. ⚠️ **Не тримається** ні для злитого `K_seed` (він статичний, а `epoch_day` публічний), ні для злитого стану (сталий режим не ротується, а сервер не ре-якориться ніколи) — нота під таблицею загроз [`03_06 §3`](03_06_Factory_Flashing_and_Key_Provisioning); механізм ланцюга — [`03_04 §7.3`](03_04_mruby_Lorenz_Attractor), ⚖️ — [`00_07`](00_07_Action_Plan_Tracker) FW.66.

### Ефект на Dual Computation Integrity

**До SEC.11** — `check_z_divergence!` категоричний (3-zone homeostasis/stress/anomaly): атакер з `Z_fake = 28.0` проходив. Tolerance band = ширина категорії.

**Після SEC.11** — обидві сторони мають однакову початкову точку, тому Float vs Float drift між ARM та x86 IEEE-754 за 250 ітерацій < 1e-12 (емпірично після FW.7 closure). `check_z_divergence!` зберігає категоричну невідповідність як safety net — ⚠️ **із названою межею, [FW.8] 2026-09-05 → 09-29: сітка натягнута на смуги ПРИСТРОЮ (заводська 2.0/45.0 + утримувані + відкрита видача — набір, [`03_04 §5.3`](03_04_mruby_Lorenz_Attractor); ⊕ 2026-10-24, подія — 2026-10-10: набору більше немає — видачу FW.8 знято, і код судить лише заводською `Tree::DEVICE_DEFAULT_LORENZ_BAND`), а не на per-species.** Доти вона судила за бажаними порогами, тобто ловила не підробку, а розбіжність КОНФІГУРАЦІЙ, і на чесному дереві давала фрод (виміряно: MAX-бік 1.4 % пакетів, MIN-бік 0.14 %). Ціна звуження названа вголос: підроблений `status_byte = homeostasis` із Z у смузі `(стеля_родини, стеля_пристрою]` цим чеком більше не ловиться — обмін свідомий, бо старе покриття ловило чесних РАЗОМ із підробленими й розрізнити їх не могло. Дім розведення — [`03_04 §5.3`](03_04_mruby_Lorenz_Attractor) і отримував hook для числового tolerance band (`(server_z - device_z).abs > 0.001`) — flip під feature-flag після інструментального вимірювання реального drift у польових умовах (⊕ 2026-10-10: hook знято разом із числовою DCI FW.31 — FW.66 (Б), тож оцінка детекції нижче лишилась історією, не властивістю системи). Атакер без знання `K_seed` не може передбачити очікуваний Z → fake-телеметрія falls within `< 0.001` band з ймовірністю ~`6/45000` → детекція ≈ 99.99%. ⚠️ (2026-10-05) Число — для z, рознесеного по атрактору (теплий ланцюг у синхроні чи якір у габарит); якір у [-1,1]³ стягує z у хмару, і шанс зростає в 10–60 разів, а на розсинхронізованому ланцюгу числова гілка б'є по кожному кадру; дрейф — від сирого z, не `server_z` (FW.31); повтору печатка під якорем не бачить ([`00_07`](00_07_Action_Plan_Tracker) FW.66, SEC.40). ⊕ 2026-10-06: цього фліпу не буде — числова DCI FW.31 під ратифікованою гілкою (Б) ⚫, Лоренц іде з пристрою ([`03_04 §7.3`](03_04_mruby_Lorenz_Attractor)).

> **Свідомо НЕ робимо** (pre-prod, no field devices, no prototypes, no firmware in flight): `POST /provisioning/upgrade_seed` field-migration endpoint, TRL4 lab-mode response з `lorenz_seed` в JSON, SecureRandom fallback в `Rails.env != production`. SEC.9 (rotation `PROVISIONING_MASTER_KEY`) — окрема задача, не блокує SEC.11.

---

## 🔭 Хто контролює ВИБІРКУ — реєстр оракулів [ARCH.111]

**Питання цієї секції не «чи можна підробити показник», а «хто обирає, які дані показник узагалі побачить».** Це дві різні властивості одного об'єкта, і відповідь на першу не каже про другу нічого. Уся доказова постава пайплайну — подвійне обчислення, attestation, DCI, незалежні свідки — стоїть проти підроблених **значень**; проти **дібраної множини** не стоїть нічого, і це не пропуск інструментів, а їхня конструкція: гейти чесності судять ТВЕРДЖЕННЯ, ніколи популяцію, з якої воно виведене. Провенанс класу й підстава — [`05_05 §7`](05_05_Slashing_and_Risk_Policy).

⛔ **Найспокусливіша хибна відповідь — «додати другий оракул».** Другий оракул із тим самим контролером вибірки незалежності не додає: він подвоює свідчення однієї дібраної множини.

🔭 **Друга вісь, дорожча за першу й окрема від неї: хто може КАНАЛ ВІДІБРАТИ.** Контроль вибірки питає «що свідок побачить»; ця вісь питає «чи свідок узагалі лишиться нашим». Виміряний інстанс: пряме супутникове джерело, яким заміщають зрізаного посередника, є службою **одного іноземного уряду** — тобто каналом, який можна відібрати рішенням, що від нас не залежить. ⚠️ Посередник цю ставку **номінально** хеджував багатоджерельністю — номінально, бо ми того хеджу не тримали жодного дня, отже НЕ втрачаємо його, а лише перестаємо вдавати, що він є. 🔑 **Наслідок для форми майбутньої задачі, і він не «свап постачальника»:** за цим же ARCH.111 незалежність не є КРАЩИМ оракулом — вона є множиною, якої ніхто не добирає, тож пряме джерело є **ПЕРШИМ свідком набору**, а не заміною одного посередника іншим. Один птах, порахований двічі, лишається одним птахом. Супутникового свідка знято зрізом W3 (архів [`00_07`](00_07_Action_Plan_Tracker) `S3.2`); повернення — пряме джерело за формою [`00_07`](00_07_Action_Plan_Tracker) ARCH.75.

| Оракул / агрегат | Хто обирає вибірку | Що саме обирається | Стеля оголошена? |
|---|---|---|---|
| ~~**dClimate / FIRMS**~~ — ⚫ **службу знято зрізом W3 2026-12-02** (вендора — ⚖️ 2026-09-05; рядок лишається, бо питання про вибірку переживе зміну джерела: майбутній супутниковий свідок — форма [`00_07`](00_07_Action_Plan_Tracker) ARCH.75) | **ми** (було) | точка алерту + вікно `FIRMS_WINDOW_DAYS` довкола `alert.created_at.to_date`. Отже **хто керує моментом алерту, керує сценою**: дата деривувалась із того, коли МИ помітили, не коли ГОРІЛО | ⚫ константу й пін знято разом зі службою; урок — вимога до наступного джерела |
| **Денний зріз здоров'я** (`InsightGeneratorService`) | **ми** | UTC-доба `AiInsight.reporting_date` + популяція = кластери з ≥1 `TelemetryLog` у вікні (`prefetch_cluster_baselines`) | ✅ ARCH.84 (мовчазне дерево/кластер дістає ЯВНИЙ `nil`, а не пропуск) + ARCH.100 (One-Home дати) |
| ~~**Знаменник частки шкоди**~~ (`DailyHealthRouter#witnessing_trees`) | — | ⚫ знято зрізом W2 разом із вироком (⚖️ «П4 — W2», [`01_03 §4`](01_03_EBFC_Enzymatic_Bio_Fuel_Cell)); інстанс, що **купив цей клас** (мовчання рахувалось свідченням про виживання), лишається провенансом | ✅ [`05_05 §7`](05_05_Slashing_and_Risk_Policy) |
| ~~**Стан пулу / податковий предикат**~~ (`Web3::Erc20Reader`) | — | ⚫ знято зрізом W1 разом із Dynamic Tax і мінтом (⚖️ «П4 — W1», [`01_03 §4`](01_03_EBFC_Enzymatic_Bio_Fuel_Cell)); урок рядка — МОМЕНТ семплювання кешованого значення теж є вибіркою — лишається вимогою до наступного читача стану ланцюга | — |
| ~~**Детектор обсягу мінту**~~ (`Treasury::MonitorService`) | — | ⚫ знято зрізом W1 разом із мінтом; урок рядка — детектор ковзного вікна відповідає на «чи була ГОДИНА понад стелю», ніколи на «скільки СУМАРНО» | — |
| **MRV-бандл** (`Mrv::LineageReportService`) | **ми** | `from`/`to` викликача + набір кластерів організації (ПОТОЧНА приналежність) + якорі (тижні), чиє вікно перетинає період, + мітка кластера кожного вікна (у корінь не хешується). ⚠️ У межах поданого вікна видавець кадру НЕПОМІТНО не викине: викинутий кадр робить вікно `subroot_diverged` — лічба, не відмова, і ту саму розбіжність дають ретеншн, переїзд чи знищення дерева [DOC-T.131] | ✅ `VERIFICATION_INSTRUCTIONS` називає issuer-asserted половину поіменно |
| ~~**Архів-бандл**~~ (`Mrv::TelemetryArchiveBatchService`) | — | ⚫ знято: пін-воркер — зрізом W5, сам батч — зрізом W1 (⚖️ «П4 — W1», [`01_03 §4`](01_03_EBFC_Enzymatic_Bio_Fuel_Cell)) | — |
| ~~IoTeX / W3bstream~~ · ~~Chainlink~~ | — | ⚫ знято зрізом W5 (DOC-T.131); вибірки вони й не мали | — |

🔑 **Як читати колонку «стеля»:** ✅ означає, що вибір **оголошений** — у константі з підставою, в `VERIFICATION_INSTRUCTIONS` або в цьому рядку, — а не що він правильний. Оголошення — це все, що можна зробити машинно; **винесення вибору з-під власного контролю є присудом**, і два перші ратифіковано 2026-08-27 (`ARCH.111` §🗄️): вікно FIRMS лишалось нашим, але їхало В ЗАПИСІ (`dclimate_ref` ніс останнім сегментом те саме вікно, яким питали; обидва знято зрізом W3), а набір `eventHandlers` винесено з-під дискреції й звужено до арифметично необхідного. ⛔ **Найспокусливіша хибна відповідь названа там же: другий оракул із ТИМ САМИМ контролером вибірки незалежності не додає** — він рахує одного птаха двічі. Нові рядки цієї таблиці судяться тим самим критерієм.

---

## 📌 Статус пайплайну

> **One-Home:** відкриті блокери живуть у [`00_07`](00_07_Action_Plan_Tracker), не в каноні (00_06 §1). Для цього пайплайну:
> - **SEC.9** — master seed key може ще містити FIPS-197 тест-вектор → crypto-random перед польовим деплоєм ([`00_07`](00_07_Action_Plan_Tracker)).

**Закриті** (design-rationale у канон-домах + git-історії):
- AES-ключ hardcoded у прошивках → ✅ **FW.1** (per-device HKDF-LoRa-ключ у Protected Flash — [`03_05 §3.1`](03_05_Hardware_Symmetric_Crypto_and_Security); SEC.9 — залишковий хвіст вище).
- Lorenz Float↔BigDecimal divergence + DID-as-seed антипатерн → ✅ **FW.7** (Float-as-numeric-mirror) + **SEC.11** (K_seed-derived cold start) — дизайн у секції «SEC.11» вище.
- `CRITICAL_Z_MIN/MAX` firmware-hardcoded vs server per-species (невідповідність `bio_status`/`growth_points` firmware↔backend для не-сосни) → ⚫ **FW.8** — поглинуто гілкою (Б) 2026-10-06 ([`00_07`](00_07_Action_Plan_Tracker) FW.66): пороги переїжджають на сервер, де їх судитимуть прямі сигнали (нога E.64); пристроєву машинерію (видачу смуги, firmware-парсер, Flash-KV) знято 2026-10-10, пункт — у §🗄️. OTA-дизайн — ⚫-нота «FW.8 — per-species пороги Лоренца на пристрої» вище (історія).

**Висновок:** грошову половину пайплайну — гаманець, мінт SCC, архів-батч — знято зрізом W1 (⚖️ «П4 — W1», [`01_03 §4`](01_03_EBFC_Enzymatic_Bio_Fuel_Cell)); живе — шлях кадру від вузла до запису `TelemetryLog` і листа, що його засвідчує тижневий якір L1 ([`05_04`](05_04_Ethereum_L1_State_Anchor)). Залишкові блокери — firmware-bench (SEC.9), трекаються в [`00_07`](00_07_Action_Plan_Tracker).
