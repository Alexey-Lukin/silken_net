# 03_05: Апаратне симетричне шифрування та Безпека (Криптографія Пакетів)

> 📜 **Архітектурна нота (ARCH.42 Варіант B, 2026-05-23):** Силова частина криптостеку розділена на дві категорії:
> 1. **LoRa-канал (Soldier ↔ Queen + OTA broadcast):** сьогодні AES-128-ECB, ціль за фліпом FW.2 — AES-128-CCM (ARCH.42 LoRa-вибір; SE = SE050 — §3.7 [⊕ ⚖️ 2026-12-09: сімейство SE відкрито, SE05x — кандидат])
> 2. **CoAP-магістраль (Queen ↔ Rails) + AR-Encryption у Postgres:** AES-256-CBC / AES-256-GCM (без апаратного SE-constraint; ключ Queen зберігається у Protected Flash MCU)
>
> Постквантовий горизонт + ratchet-rotation описано у новому **§10 PQC Migration Roadmap**.

---

## 🎯 Мета

Зафіксувати детальний криптографічний пайплайн вузлів **Soldier** (датчик дерева) та **Queen** (шлюз-агрегатор): режими роботи AES (для LoRa — ECB сьогодні й CCM за фліпом FW.2, для CoAP — CBC), структуру зашифрованих пакетів, управління ключами (SE050 Secure Element — голос-дерева Ed25519/attestation, SEC.6, §3.7 [⊕ ⚖️ 2026-12-09: сімейство SE відкрито, SE05x — кандидат]; per-device HKDF-деривація + фабричний provisioning виокремлені в [`03_06`](03_06_Factory_Flashing_and_Key_Provisioning)), генерацію вектора ініціалізації (IV/Nonce) та довгостроковий PQC migration roadmap. Документ є SSOT для Hardware Security Audit перед масовим виробничим розгортанням.

---

## ✅ Статус

- **Пілотові — логеру без радіо — ця сторінка не потрібна:** його цикл стоїть до завантаження ключів ([`03_01 §12.4`](03_01_Firmware_Lifecycle_and_DMA)), RDP на його плату не ставлять (RUNBOOK 1.4), а власного шлюзу до першого радіо-кадру не будуємо ([`01_03 §4`](01_03_Node_Rulings) ⊕ «П3 — радіо»). «Пілотна L1-партія» нижче — не він, а партія радіо-вузлів.
- **Поточний TRL:** TRL 4 (⚖️ founder 2026-11-03, 6→4 — [`00_03 §1`](00_03_TRL_Matrix_HIL_and_Beyond)) — апаратне шифрування налаштовано в коді, host-тести проходять; на кремнії CRYP не атестовано (CCM — за гейтом FW.2, клас C)
- **Архітектурне рішення ARCH.42 (2026-05-23):** Варіант B — LoRa-канал на AES-128, CoAP-магістраль залишається на **AES-256-CBC**. Сьогодні кадр Солдата — 16 байтів **AES-128-ECB** під ключем кластера, одним на всі вузли; ціль — 30 байтів **AES-128-CCM** ключем пристрою, за прапорцем `FW2_CCM_ENABLED`, що до фліпу FW.2 стоїть у 0 (§2.1, §3.1). SE = SE050 — §3.7 [⊕ ⚖️ 2026-12-09: сімейство SE відкрито, SE05x — кандидат]. Глобальний SSOT-патч виконано.
- **Відкрите:** ECB→AES-128-CCM (FW.2), MAC/MIC, ротація ключів → [`00_07`](00_07_Action_Plan_Tracker) (SEC.*).

---

## 🔗 Cross-references

| Ресурс | Зв'язок |
|---|---|
| `firmware/common/cryp_hal.h` | Проходи CCM і CBC крізь блок AES (`Silken_Ccm_Run` · `Silken_Cbc256_Run`): як байти лягають у регістри — один дім на поле й самотест |
| `firmware/soldier/main.c` · `firmware/queen/main.c` | Крипто call-sites: `MX_CRYP_Init`, `HAL_CRYP_Encrypt/Decrypt` (ECB), `Queen_Send_Batch` (CBC), `Handle_CoAP_Command` (ECB restore) |
| `app/services/telemetry_unpacker_service.rb` | Rails-сторона дешифрування батча |
| [`03_01` — Firmware Lifecycle and DMA](03_01_Firmware_Lifecycle_and_DMA) | Фази 0-5, RTC, IWDG, key loading |
| [`03_02` — Queen Gateway Firmware](03_02_Queen_Gateway_Firmware) | Прошивка Королеви (CBC flush, ECB restore) |
| [`03_04` — mruby Lorenz Attractor](03_04_mruby_Lorenz_Attractor) | mruby атрактор |
| [`03_06` — Factory Flashing and Key Provisioning](03_06_Factory_Flashing_and_Key_Provisioning) | Provisioning ключів (HKDF/K_seed/печатка OTA) + factory-flashing |
| [`04_02` — Business Logic and Services](04_02_Business_Logic_and_Services) | TelemetryUnpacker, `Downlink::PendingQueueService` |
| [`05_02` — Proof of Growth Pipeline](05_02_Proof_of_Growth_Pipeline) | Pipeline (decrypt стадія) |
| [`02_05` — Queen Hardware and Starlink](02_05_Queen_Hardware_and_Starlink) | Апаратний контекст Queen |
| [`00_07` — Action Plan Tracker](00_07_Action_Plan_Tracker) | SEC.* (ECB→CCM, MAC, key rotation) |

## 📑 Зміст

<!-- TOC:AUTO:START -->
- [Відкриті безпекові питання та аналіз загроз (open → 00_07)](#-відкриті-безпекові-питання-та-аналіз-загроз-open--00_07)
- [1. Ініціалізація Крипто-Модуля (MX_CRYP_Init)](#-1-ініціалізація-крипто-модуля-mx_cryp_init)
- [2. Структура Зашифрованих Пакетів (Payload Structure)](#-2-структура-зашифрованих-пакетів-payload-structure)
- [3. Управління Ключами (Key Management)](#-3-управління-ключами-key-management)
- [4. Генерація Вектора Ініціалізації (IV)](#-4-генерація-вектора-ініціалізації-iv)
- [5. Діаграма Криптографічного Пайплайну](#-5-діаграма-криптографічного-пайплайну)
- [6. Зведена Таблиця Криптографічних Каналів](#-6-зведена-таблиця-криптографічних-каналів)
- [7. Відновлення Стану CRYP (ECB Restoration Pattern)](#-7-відновлення-стану-cryp-ecb-restoration-pattern)
- [8. Тестове Покриття (Host-Based Tests)](#-8-тестове-покриття-host-based-tests)
- [9. Резюме Аудиту Безпеки](#-9-резюме-аудиту-безпеки)
- [10. PQC Migration Roadmap (TRL-Stratified Post-Quantum Layering)](#-10-pqc-migration-roadmap-trl-stratified-post-quantum-layering)
<!-- TOC:AUTO:END -->

---

---

> **Стан реалізації** кожного компонента живе у відповідному розділі body нижче (§1–§10: крипто-init, packet-структура, key-management, IV, restore, PQC) + трекер відкритих пунктів — [`00_07`](00_07_Action_Plan_Tracker) (SEC.*). Канон **не тримає** окремий status-dashboard «Компонент \| Стан» (00_06 §1: стан компонентів читається з body + code-рефів, інакше дубль body/00_07 → drift).

---

## 🚧 Відкриті безпекові питання та аналіз загроз (open → 00_07)

> Статуси трекаються в [`00_07`](00_07_Action_Plan_Tracker) (SEC.*); нижче — канонічний аналіз загроз + рішення.

### Hardcoded AES-256 Key — Firmware CLOSED (FW.1, 2026-05-02)

✅ Firmware ЗАКРИТО (FW.1, 2026-05-02; ⊕ 2026-11-03: у коді й host-тестах `test_load_key_*`, на кремнії не виконувалось — RUNBOOK §1): `Load_AES_Key()` зчитує per-device HKDF-derived ключ з Protected Flash Sector (`FLASH_KEY_ADDR`, magic `"KEYL"`); hardcoded ідентичний ключ видалено. Factory Flashing Pipeline (SEC.3) та RDP Level 2 activation (SEC.2) залишаються (трекер → [`00_07`](00_07_Action_Plan_Tracker)).

**Файли (historical pre-FW.1):** `firmware/soldier/main.c`, `firmware/queen/main.c` (топ-рівневе оголошення `aes_key[]` до FW.1)

> ⚠️ **[PRE-FW.1 HISTORICAL — до 2026-05-02]** Код нижче — аудит-артефакт. Поточний стан: `uint32_t aes_key[4] = {0};` + `Load_AES_Key()` → §3.1.

```c
// [HISTORICAL] Однаковий ключ у ВСІХ вузлах мережі — Soldier та Queen.
// Post-FW.1: замінено на Load_AES_Key() з Protected Flash Sector.
// Якщо бачиш 0xXXXXXXXX у живій копії — FW.1 відкочений → СТОП та ескалюй.
uint32_t aes_key[8] = {0xXXXXXXXX, 0xXXXXXXXX, 0xXXXXXXXX, 0xXXXXXXXX,
                       0xXXXXXXXX, 0xXXXXXXXX, 0xXXXXXXXX, 0xXXXXXXXX};
```

> [HISTORICAL] `firmware/queen/main.c` до FW.1: `// МАЄ БУТИ ІДЕНТИЧНИМ ключу, зашитому в усіх Солдатах.`

**Виконані дії (FW.1, 2026-05-02):**

- ✅ `HKDF(PROVISIONING_MASTER_KEY, device_uid, "silken-aes-128-lora-key")` → Protected Flash (`FLASH_KEY_ADDR`) — per-device unique key (⊕ 2026-11-03: деривація й розкладка — у коді, host-тестах і dry-run SEC.3; запис у справжню Flash чекає стенда, RUNBOOK §1).
- ✅ `Load_AES_Key()` + magic `"KEYL"` guard — boot відмовляє без provisioning (infinite reset loop; тест: `test_load_key_unprovisioned_flash_error`).
- ✅ Per-device ізоляція — у CCM-ері: злам одного Soldier не розкриває ключів сусідів. ⚠️ У нинішній ECB-ері ключ один на кластер, і злам одного вузла відкриває трафік усіх.
- ✅ `Security::WeakKeyDetector` + boot-time guard (§3.1а, SEC.9) — FIPS-197 test vector не може потрапити в production.

**Залишається** (трекер — [`00_07`](00_07_Action_Plan_Tracker) SEC.2/SEC.3): SEC.3 Factory Flashing Pipeline tool (✅ 2026-05-24, dry-run; real `STM32_Programmer_CLI` subprocess + live `cryptoauthlib` I²C — deferred до HW bench; threat model → 03_06 §5); SEC.2 RDP Level 2 activation (необоротний final lock перед field deployment).

> **⚠️ ОПЕРАЦІЙНИЙ РИЗИК (Pre-Flight Checklist):** При кожному циклі прошивки верифікувати, що конвеєр записав ключі у Flash (Солдат — стор. 124–125, Королева — 124): у самому бінарнику на їхньому місці нулі, а справжні ключі прошивка на старті читає з цих сторінок. Симптом помилки: Queen бачить щойно декриптований Soldier-пакет як хаотичний сміттєвий масив, ліс мовчазний, жодних помилок у Rails. Причина — ключ не синхронізований між Soldier і Queen Flash секторами. **Той самий «сміттєвий» ефект фундаментальний і для inter-Soldier mesh-релею за per-device ключів** (сусід не має ключа відправника) — opaque-релей вимагає cleartext address-шару або shared mesh-key → [`00_07` — ARCH.43](00_07_Action_Plan_Tracker).
>
> **⚠️ ЧЕСНІСТЬ ECB-транзиту (ARCH.42): per-device ключі НЕсумісні з ECB-каналом by construction.** Queen firmware тримає ОДИН `aes_key[4]` і декриптить ним усі вхідні LoRa-пакети; DID лежить УСЕРЕДИНІ шифроблоку → щоб обрати per-Soldier ключ, треба спершу розшифрувати (chicken-and-egg). Тож у ECB-перехідному режимі весь кластер де-факто живе на **спільному ключі** (Queen-key = Soldier-key) — FW.1 per-device HKDF-провіжининг стає реальним лише з **FW.2 CCM**, де DID/FC — cleartext AAD і бекенд (`process_ccm_chunk`) обирає `tree.hardware_key` per-DID. Це стосується і downlink-broadcast (OTA/beacon — один TX на всіх → один ключ). Bench-флешинг ECB-фази: всі вузли кластера отримують ключ Королеви. ⊕ **З 2026-09-28 це правило має носія в прошивці, а не в руках:** ключ Королеви (значення KEYB) конвеєр і так пише КОЖНОМУ вузлу кластера, а бойовий ECB-білд Солдата відтепер живе на ньому (§3.1, врізка «ECB-ера»). Доти правило не мало жодного носія: RUNBOOK крок 1.3 провіжнить пару конвеєром, конвеєр дає дереву HKDF-KEYL, а бойовий білд шифрував саме ним — пара мовчала б, із симптомом Pre-Flight-попередження вище. **Розв'язка (✅ founder 2026-07-03, FW.2 гейт (в)) — двоключова модель CCM-ери:** uplink-ізоляція йде session-ключем (KEYL per-device, CCM), а broadcast-структурність задовольняє окремий cluster control-plane ключ (KEYB — §3.1) — «спільний ключ» перестає бути компромісом usage-осей і стає СВІДОМИМ кластерним секретом лише для control-plane.

---

### ECB Mode для LoRa Soldier → Queen (transitional після ARCH.42)

🟡 Частково мітиговано через ARCH.42 (key-size 128); **повне закриття — після FW.2 CCM rollout** (трекер → [`00_07`](00_07_Action_Plan_Tracker) FW.2).

**Файли:** `firmware/soldier/main.c` (MX_CRYP_Init), `firmware/queen/main.c` (MX_CRYP_Init)

```c
// MX_CRYP_Init() обох вузлів — поточний стан (ARCH.42 transitional), одна Silken_Ecb128_Init (common/cryp_hal.h):
hcryp->Init.KeySize   = CRYP_KEYSIZE_128B;    // ARCH.42 — AES-128 LoRa (вибір; SE = SE050 — §3.7); ключ кластера, один на всі вузли
hcryp->Init.Algorithm = CRYP_AES_ECB;         // ECB transitional — TARGET: CRYP_AES_CCM після FW.2

// CoAP до Rails — Queen залишається на AES-256-CBC, окремий init context (HardwareKey Gateway-row).
```

**ECB (Electronic Codebook) — детермінований режим:**

- Той самий відкритий текст → той самий шифротекст (при однаковому ключі).
- Відсутній вектор ініціалізації (IV): `pInitVect = NULL`.
- Відсутня дифузія між різними блоками (кожен блок шифрується незалежно).

**Ризики:**

1. **Детермінований шифротекст:** Якщо дерево регулярно відправляє один і той самий `lora_payload` (наприклад, нічний "пульс спокою" — стабільна напруга, температура, нуль акустики), адверсар бачить **ідентичні зашифровані пакети** і може вивести паттерни без дешифрування.
2. **Атаки вибраного відкритого тексту (Chosen Plaintext Attack):** Якщо адверсар контролює фізичні умови навколо дерева (наприклад, нагріває датчик), він може отримати пари (plaintext, ciphertext) і атакувати ключ.
3. **Replay Attack:** Адверсар записує зашифрований пакет "здорового" дерева та повторно відправляє його пізніше, фальсифікуючи телеметрію. Немає захисту від повторного відтворення (немає nonce/timestamp у шифротексті).

**Пом'якшуюча обставина (Mitigation):** Оскільки LoRa-пакет є рівно одним AES-блоком (16 байт), ECB еквівалентний CBC для одного блоку — дифузія між блоками не має значення. Але проблема детермінізму та replay залишається.

**Необхідна дія (рекомендоване рішення — AES-128-CCM, після ARCH.42 Варіант B):**

Найефективніший шлях вирішення §ECB Mode та §MAC/MIC одночасно — перехід на **AES-128-CCM** (Counter with CBC-MAC), який **апаратно підтримується STM32WLE5JC** (`CRYP_AES_CCM` у HAL) та узгоджений з SE = **SE050** (§3.7). CCM надає конфіденційність + автентифікацію + захист від replay в одній операції. Силова margin: $2^{128}$ комбінацій — золотий стандарт LoRaWAN/Zigbee/Thread/BLE (індустріальне підтвердження "достатньо" для constrained IoT на 25-річний горизонт). Постквантовий розгляд — у §10.

**Структура 30-байтного LoRa-пакета (wire-rev2.2 — довжина з rev2.1, розкладка байтів ⚖️ 2026-10-08, застосовано 2026-10-10 — таблиця нижче; історія: rev2 founder 2026-06-12 — замість 16B ECB, rev1 = 24B; +2B EMA rev2.1 founder 2026-07-03, E.63 гейт (г) — обидві ревізії ДО фліпу за wire-budget ledger нижче):**

```
┌─ Header (cleartext, AAD) ─────────────────────────────────────────────┐
│ Byte 0 │ Byte 1 │ Byte 2 │ Byte 3 │ Byte 4 │ Byte 5 │ Byte 6 │ Byte 7 │
│      DID (Device ID, 4 байти)     │ gossip │  Frame Counter (3 B, BE) │
└────────┴────────┴────────┴────────┴────────┴────────┴────────┴────────┘
┌─ Encrypted payload (sensor data, 14 байтів) ──────────────────────────┐
│ Byte 8 │ Byte 9 │Byte 10 │Byte 11 │Byte 12 │Byte 13 │Byte 14 │Byte 15 │
│    Vcap (mV, BE)  │  Temp  │ FwRep. │ delta_t RAW (BE)  │ Status │ Ctrl│
│Byte 16 │Byte 17 │Byte 18 │Byte 19 │Byte 20 │Byte 21 │                 │
│  voc_mv (BE)      │  diag  │  vpd   │ ema_delta_t (BE)  │              │
└────────┴────────┴────────┴────────┴────────┴────────┴─────────────────┘
┌─ MIC (Message Integrity Code, 8 байтів) ──────────────────────────────┐
│Byte 22 │Byte 23 │Byte 24 │Byte 25 │Byte 26 │Byte 27 │Byte 28 │Byte 29 │
│                    AES-CCM MAC (8 байтів — 64-bit)                    │
└────────┴────────┴────────┴────────┴────────┴────────┴────────┴────────┘
```

**14-байтний sensor payload (bytes 8..21) — wire-rev2.2 (⚖️ 2026-10-08, застосовано 2026-10-10 — [`00_07` — FW.66](00_07_Action_Plan_Tracker)):**

| Зсув | Поле | Тип | Діапазон / Кодування | Походження |
|------|------|-----|----------------------|------------|
| 0..1 | `Vcap_mv` | uint16 BE | 0..65535 мВ ⚠️ [ARCH.99] фактично ≈ VDDA-шина біля 3300, а не 0..5500: іменем поле обіцяє іоністор, а несе `Adc_Vdda_Mv()` ([`03_01`](03_01_Firmware_Lifecycle_and_DMA) FW.50) | повна 1 мВ-роздільність, як у поточному 16B |
| 2 | `temp_c` | int8 | −128..+127 °C | без змін · ⊕ 2026-10-10: `−128` = «не виміряно» в CCM-ері (`ADC_TEMP_UNMEASURED_C`, FW.50) — виміряне значення обрізається до −127..127 |
| 3 | `fw_report7` | bitfield | `[reverted:1 \| id7]` — SEC.20 contract-звіт (`Fw_Report_To_Ccm7`, `fw_report.h`); legacy `0x00`; і в panic-кадрі | **[SEC.20 · wire-rev2.2]** перенесений із байта 19; panic-літерали живуть у `Pack_CCM_Panic_Payload` (`lora_ccm.h`, host-тест), бо `0xFF` panic-коду rev2.1 тут читався б відкатом із critical-алертом `firmware_reverted`. ⚠️ `0xFE`/`0xFF` у цьому байті — звичайні звіти (відкат id 126/127), не сентинели. До 2026-10-10 байт ніс `acoustic_events` (з HW.30 завжди 0), код часу `0xFE` (ARCH.41-B — тепер біт diag) і panic-код `0xFF` |
| 4..5 | `delta_t_s` | uint16 BE | 0..65535 сек (≈ 18 год) | повна роздільність — критично для [E.63] метаболічного `growth_points` (delta_t→GP на пристрої; backend декодує wire, точна звірка — FW.2, [`03_01 §13.6`](03_01_Firmware_Lifecycle_and_DMA)) |
| 6 | `status_byte` | bitfield | `[panic:1 \| status:2 \| growth_points:5]` | FW.29 PANIC_FLAG_BIT (bit 7) + status (bits 6..5) + growth (bits 4..0); зменшено growth з 6 → 5 бітів (0..31), масштабований діапазон у `bio_contract.rb` |
| 7 | `mesh_ctrl` | bitfield | `[ttl:4 \| fw_version_id_low:4]` | TTL у верхніх 4 бітах (FW.10, max 15 hop), FW low-nibble — нібл `FIRMWARE_VERSION_ID`, тобто епоха C-образу: compile-time, OTA її не міняє |
| 8..9 | `voc_mv` | uint16 BE | слот без писача: прошивка завжди пише `FW2_VOC_MV_UNKNOWN` = 0 (і `voc_attempt` = 0) | зонд `V_OC` комірки знято разом із кодом (⚖️ founder, [`01_03 §4`](01_03_Node_Rulings) ⊕ «Б3 — код VOC»), бекенд поле не персистить; претендент на ці байти — хід стовбура (ledger ↓, [`00_07`](00_07_Action_Plan_Tracker) FW.70). До 2026-10-10 байти несли `device_z` (FW.31 numeric DCI, знято з гілкою (Б)) |
| 10 | `diag` | bitfield | `[reset_cause:3 \| time_uncertain:1 \| voc_attempt:1 \| резерв:2 \| fc_degraded:1]` | **[wire-rev2.2]** `reset_cause` — код `reset_cause.h` (`0` = «не повідомлено»): причина останнього справжнього ребуту, тобто стан — під Standby вона живе в `DR0[13:11]` ([`03_01 §2`](03_01_Firmware_Lifecycle_and_DMA)), а вихід зі Standby `Silken_Reset_Cause_Resolve` бере з прапорця C1SBF, знятого першою дією `main()` (⊕ 2026-10-10, [`00_07` — FW.59](00_07_Action_Plan_Tracker); бекенд — колонка `telemetry_logs.reset_cause` і `firmware_fault` на переході в причину-збій, ⚖️ — врізка під `AlertDispatchService` у [`04_02`](04_02_Business_Logic_and_Services)); `time_uncertain` — ARCH.41-B (`soldier_unix_ts == 0`; бекенд ставить `time_unsynced_fallback`); `voc_attempt` — «вікно max-hold закрилось» (HW.19); `fc_degraded` — FW.2 I-HW: межа FC у Flash не вище за лічильник САМЕ ЦЬОГО кадру, тобто запис не ліг або журнал не змонтовано (біт не рухався з rev2). Pack — `Pack_FW2_Diag`; бекенд-дзеркало бітів — `TelemetryUnpackerService::CCM_DIAG_*` (рівність пінить спека). До 2026-10-10: `[thr_invalid:5 \| fauna_mode:1 \| fauna_skip:1 \| fc_degraded:1]` |
| 11 | `vpd_index` | uint8 | `0` = «немає сенсора» (`FW2_VPD_INDEX_NONE` < `BME280_VPD_INDEX_MIN`) | **[HW.32 · wire-rev2.2]** лише VPD-індекс; пише його `Bme280_Sense_Vpd_Index` у CCM-тракті (збій будь-якого кроку → 0; панічний кадр — завжди 0), а значення живого сенсора дасть стенд HW.32; шкала index→kPa визначається при калібруванні сенсора (VPD-колонку бекенд не пише до неї) — закриває double-booking байта 14 з gossip-ом у 21B-плані. До 2026-10-10 байт ніс SEC.20-звіт (тепер — байт 3, тобто байт 11 кадру за 8-байтним AAD) |
| 12..13 | `ema_delta_t_s` | uint16 BE | 0..65535 с (сатурація min(EMA, 0xFFFF)) | **[E.63 (г), rev2.1]** КОНТРАКТ «wire = вхід GP»: САМЕ це число з'їла `Metabolic.homeostasis_gp` цього циклу (у CCM-ері — контракт `ccm_state` із тих самих байтів plaintext, FW.66 S4) (Soldier Фаза-3 сатурує ДО mruby і пакує те саме; panic → 0, **не-warmed EMA → `DELTA_T_UNKNOWN_S` = 0**, не 60) → backend `expected_homeostasis_gp(ema)` recompute'ить GP **stateless байт-точно**; ⛔ **Відкинута теза: «BASELINE 60» — СПРОСТОВАНО кодом:** `soldier/main.c` бере `delta_t_for_lorenz` із `Silken_Wake_Lorenz_Delta_T` (`wall_time.h`), який до `EMA_Is_Warmed_Up()` віддає `DELTA_T_UNKNOWN_S`, тож на дроті нуль. Не повертати: жвавість m(60) дає clamp 1.0 = `GP_HOMEO_MAX`, тобто «нейтральний» baseline приземлявся рівно на МАКСИМУМ грошового виходу (ARCH.102, [`03_04 §4.3`](03_04_mruby_Lorenz_Attractor)); з 2026-10-11 — не observational: бали кадру рахує сервер із цього числа, а байт статусу пристрою — тест відповідності («утримання» GP, FW.66 (Б), [`03_04 §7.3`](03_04_mruby_Lorenz_Attractor)). RAW dT (bytes 4..5) лишається для діагностики/server-EMA ([`03_01 §13.6`](03_01_Firmware_Lifecycle_and_DMA)). Персиститься: `telemetry_logs.ema_delta_t_s` і лист Меркла v2 (⚖️ FW.66 (Б) · S8b, 2026-10-11 — ратчет знищує сесійний ключ, тож із кадру його потім не виведе ніхто); panic-рядок — NULL (паніка шле тут літерал 0) |

**Поля, які видалено / переміщено з поточного 16-байтного payload:**

| Поле (16B) | Куди подівся | Причина |
|------------|--------------|---------|
| `firmware_version_id` (2B → 4 bits) | версія C-образу — нібл `mesh_ctrl[3..0]` (compile-time), версія контракту — `fw_report7` (байт 3) | повна 16-bit version_id занадто щедра — на практиці одночасно живуть ≤ 16 версій fleet-wide |
| `panic_frame_counter` (2B, SEC.10) | замінено CCM Frame Counter (header) + MIC | **CCM nonce + MIC = криптографічний anti-replay**; SEC.10 RTC counter був тимчасовою сторожею панічного каналу до приходу FW.2 (§2.1, «[SEC.10] Frame Counter anti-replay») |
| `gossip_ts_byte` (1B, FW.20-S2 5/5) | **AAD byte 4** (wire-rev2) — навмисно cleartext | per-Soldier CCM-ключ робить шифртекст нечитним для сусідів → gossip У payload помер би; AAD-байт читається без ключа, а бекенд автентифікує його MIC'ом. ⊕ 2026-12-25: читача на Солдатах немає — функцію, що уточнювала б ним годинник, знято (безпечного вживання для календаря вона не мала, §2.4 (ж) і (з)). Стара ідея «deferred до FW.20-S3 TDMA» знята — місце знайшлося задарма (top-байт FC32-поля був завжди 0x00, бо лічильник 24-бітний) |
| `PAD` (2B) | усунено повністю | пакет щільніший за 16B+5B header |

**Header (cleartext, AAD-authenticated):**

- **DID (4B):** Незмінений — Queen-side filter та lookup ключа. Передається як AAD у CCM, тому MIC покриває і його (підміна DID → MIC fail).
- **gossip_ts_lsb (1B, byte 4):** `soldier_unix_ts & 0xFF` (0 = час невідомий) — FW.20-S2 #5, час для сусідів; читача немає (таблиця вище). У нонс НЕ входить (унікальність тримає сам FC); підміна на дроті → MIC fail на бекенді.
- **Frame Counter (3B BE, wire-rev2):** на дроті їде справжня 24-бітна ширина (rev1 слав 4B, де top-байт був завжди 0x00 — wire-rev2 віддав його gossip'у). Monotonic 24-bit у `RTC_BKP_DR15` (єдиний вільний слот — DR2 ❌ зайнято `has_mesh_relay` за SSOT 03_01 §2; doc-fix 2026-05-24). ⊕ **Дротовані спостерігачі (2026-08-29):** `sn-alert-ccm-fc-replay` — кадр, який вікно SEC.40 вже прийняло або який старший за нього (причин кілька, і мирна, повтор самої Королеви, перша: перелік і ознаки — опис правила, ціна — [`03_02 §4`](03_02_Queen_Gateway_Firmware); запис кадру, якого сервер ще не бачив, проходить без алерту — [`03_02 §2`](03_02_Queen_Gateway_Firmware)); `sn-alert-fw2-fc-degraded` — втрачений інваріант I-HW (Flash відмовляє писати high-water або журнал не змонтовано), тобто **ПРИЧИНА, яку перший побачить лише як наслідок і пізніше**. Cold-boot магічний маркер `FW2_FC_MAGIC_BYTE = 0x46` ('F', — дзеркало `lora_ccm.h`) у packing `[magic:8 | frame_counter:24]` — magic у high 8 бітах захищає від невалідного DR15 після VBAT loss (similar pattern до LORENZ_STATE_MAGIC у DR19). 24-bit FC дає **~16.7M значень** — за бюджету 1 TX/година × 8760 год/рік × 25 років = ~219 тис. TX/пристрій життєвий цикл = `18 bit` зайнято, **запас 6 bit ≈ 64× longevity margin** (старт біля нуля з 2026-10-05 дає заводський якір `0x14` = 1, [`00_07`](00_07_Action_Plan_Tracker) SEC.41; доти перше втілення стартувало з HRNG рівномірно в [1, 0xFFFFFE], і вичерпання за життя мало ймовірність ≈ N/2²⁴) (компроміс: уживаємо magic-byte для cold-boot detection vs full 32-bit FC). Інкрементується перед кожним TX. Cold-boot після VBAT-loss (DR15 magic не збігається) → **Flash high-water floor** (KV-ключ `0x14`, монотонний якір — TRL-7 host-half ✅ 2026-06-12), fallback — reseed з HRNG (range `0x000001..0xFFFFFE`, без обнулення/overflow boundaries). Backend дедуплікує replay ковзним вікном на (DID, епоха) у Postgres без строку давності (`CcmReplayWindow`, SEC.40). **Повна cold-boot політика (floor+advance атомарність, чесна оцінка nonce-унікальності) — у 📐 КАНОНІЧНОМУ ДЖЕРЕЛІ нижче** (не дублюємо тут). **Реклама `panic_frame_counter` із DR0[31:16] звільняється** разом з активацією FW2_CCM (`#define FW2_CCM_ENABLED 1`) — CCM FC одночасно служить anti-replay для всіх пакетів (включно з panic), що закриває SEC.10 firmware-сторону автоматично.

**MIC (8B = 64-bit MAC) — обґрунтування розширення з 4B:**

CCM специфікація (NIST SP 800-38C) дозволяє `t ∈ {4, 6, 8, 10, 12, 14, 16}` байтів. Початкова чорнетка містила 4B (32-bit), що дає **forge probability ≈ 1/2³² ≈ 2.3×10⁻¹⁰ на спробу**. Для billion-tree-scale мережі з 10⁶ вузлами та активним adversary:
- 4B MIC: атакер з ~4 млрд forge-attempts (~14 годин при LoRa duty cycle) має ймовірність успіху ≈ 1
- 8B MIC: forge probability ≈ 1/2⁶⁴ ≈ 5.4×10⁻²⁰ — **криптографічно безпечно** на 25-річний горизонт навіть проти optimal-attack

Зайняття 4 додаткових байтів **звільняється** від видалення «Зарезервовано» поля (попередня чорнетка). Wire-rev2 свідомо НЕ торкає MIC (LoRaWAN-мінімум 4B відкинуто): +4B на claimants узято з символьного бюджету кадру (див. airtime нижче), 64-bit MIC лишається.

**Nonce конструкція (CCM nonce, 12 байт):**

```
nonce[12] = DID[0..3] || FC32[0..3 BE, top-байт 0] || 0x00 × 4
            ↑              ↑
            з header       monotonic per-DID (24-bit, доповнений нулем)

Байт-у-байт ідентичний rev1-нонсу: gossip-байт (AAD byte 4) у нонс НЕ
входить — унікальність (key, nonce) гарантує сам FC, а ковзне вікно анти-повтору бекенда
(SEC.40, `CcmReplayWindow`) і golden-вектори нонс-математики лишаються чинними.

```

**Унікальність (key_128, nonce) — безумовна при живому Flash-якорі, імовірнісний fallback — 📐 КАНОНІЧНЕ ДЖЕРЕЛО (FW.2 FC/nonce policy):**

> Єдине авторитетне місце для Frame-Counter lifecycle + nonce-унікальності. Решта місць лише **посилаються** сюди: [`03_01 §2`](03_01_Firmware_Lifecycle_and_DMA) (RTC-мапа, DR15) + §2.3.1 (KV-ключ `0x14`), `firmware/common/lora_ccm.h` (байт-формат), `firmware/common/fc_hiwater.h` (high-water механіка), `firmware/soldier/main.c::Load_Frame_Counter` (floor/reseed), `00_07 FW.2`.

- **Зберігання + інкремент:** FC — 24-bit у `RTC_BKP_DR15`, упакований `[FW2_FC_MAGIC:8 | frame_counter:24]` (magic `0x46` ловить невалідний DR15 після VBAT-loss). Інкремент перед кожним TX; на `0xFFFFFF` лічильник насичується, і TX відмовляє до re-provision (`Fw2_Next_Frame_Counter`, SEC.41); значення 0 = «треба reseed». ~16.7M значень ≫ ~219 тис. TX за 25-річний lifecycle. FC персиститься у DR15 **перед** TX (reboot між Save і TX просуває лічильник, а не повторює).
- **Нормальна робота:** per-device LoRa key (FW.1 HKDF) константний + FC monotonic-incrementing → кожна (key, nonce) пара унікальна **за конструкцією**.
- **Flash high-water якір (TRL-7 monotonic, host-half ✅ 2026-06-12, gated `FW2_CCM_ENABLED`):** у Flash-KV ключі `0x14` (реєстр [`03_01 §2.3.1`](03_01_Firmware_Lifecycle_and_DMA)) лежить межа, яку жоден переданий FC ще не перетнув — **інваріант I-HW: переданий FC строго менший за межу у Flash на момент TX** (LoRaWAN NVM-патерн). Підтримка: проактивний advance у КЕНОЗИСІ (наступний TX ближче ніж `MARGIN=8` до межі → один dw-program ставить її на `STRIDE=256` уперед; ~856 записів за life-budget — мізер для wear, [`03_01 §2.3`](03_01_Firmware_Lifecycle_and_DMA)) + сторожа-останній-рубіж `Fc_Hiwater_Guard` перед пакуванням кожного CCM-кадру, телеметрії й паніки: межа не вище за його лічильник → спершу спроба просунути, відмова → TX дозволений (телеметрія дорожча за теоретичний replay), а біт `fc_degraded` їде в цьому ж кадрі. Прапорця в RAM немає навмисно: вирок після пакування спізнюється на кадр, а Standby стирає SRAM щопробудження, і тоді тривога не дійшла б до ефіру ніколи. Напруги сторожа не питає, як і КЕНОЗИС: відмова програмування безпечна (нижче, «Cold-boot»). Механіка + дисципліна викликача — `firmware/common/fc_hiwater.h`; сценарні host-тести (інваріант щоцикл, подвійний brownout, fault-injection, біт ≡ «кадр поза межею в журналі» в обох снах) — `firmware/test/test_flash_kv.c` секція FW.2.
- **Cold-boot (VBAT loss):** DR15 magic втрачено → **перший рубіж = Flash-floor**: рестарт з межі `0x14` монотонний без жодної ентропії. Floor законний **лише разом з негайним просуванням межі** (атомарність floor+advance — інакше повторний brownout до наступного КЕНОЗИСУ стартував би з того самого floor і повторив nonce); запис тут — один атомарний dw-program без erase (compact відкладений у безпечну фазу), тож давнє застереження «Flash-write небезпечний при кволому пост-drain заряді» знято конструкцією: відмова program безпечна — спрацьовує fallback. **Fallback (якоря нема / Flash відмовив):** FC reseed **uniform-random з HRNG** — стара TRL-6 політика без погіршення. Monotonic-across-boot RTC-джерел у цей момент немає (RTC-календар і `soldier_unix_ts` на дефолтах — wall-clock дає лише FW.20 beacon, якого ще нема — той самий стан, що Lorenz cold-start, 03_06 §3); SE свідомо не будимо (§3.7).
- **Залишковий ризик / severity:** при живому якорі повтор (key, nonce) **неможливий за конструкцією** (інваріант I-HW) — ⚠️ до 2026-10-05 хибно: на вичерпанні простору код переходив через нуль, якір застигав на 0xFFFFFF, і кожен cold start повторював FC = 1, 2, …; виправлено насиченням (`Fw2_Next_Frame_Counter`, [`00_07`](00_07_Action_Plan_Tracker) SEC.41). Імовірнісний ризик `N/2²⁴` на cold-boot лишається **тільки** на fallback-шляху: стабільно мертвий Flash-program (перше втілення з 2026-10-05 стартує з заводського якоря `0x14` = 1, SEC.41) — **Severity: MEDIUM на fallback, не baseline** (CTR-reuse дає лише витік `P1⊕P2` двох 14-байтних низькоентропійних сенсорних payload'ів, **не** компрометацію ключа; forge все одно потребує per-device key). Про відмовний Flash каже біт `fc_degraded` кожного кадру, чий лічильник на межі чи вище; за заводського якоря біля нуля зерно HRNG лягає туди майже завжди, а зерно нижче старої межі сторожа від здорового лічильника не відрізняє — його бачить лише вікно повтору бекенда (`sn-alert-ccm-fc-replay`). Cold-boot'и рідкісні (drain ≈ сезонний). Epoch-край: 24-bit простір одноразовий — біля `0xFFFFFF` межа клемпиться, нову nonce-епоху відкриває лише re-provision (свіжий журнал із якорем `0x14` = 1, §3.8; ратчет FW.17 ключ міняє, але якоря не скидає); код тепер це й робить — насичує й відмовляє в TX до re-provision (SEC.41); «край недосяжний» тримається лише за старту біля нуля. ⚠️ Якір `0x14` прошивка читає за порожнього DR15, а SWD-конвеєр RTC-регістрів не чіпає: після re-provision з плати знімають живлення, інакше FC іде далі зі старого числа, а вичерпаний вузол мовчить і під новим ключем.
- **Reseed entropy (fallback-шлях):** тільки HRNG з **retry ×3** — слабкого `HAL_GetTick` fallback **немає** (на cold-boot tick малий+передбачуваний → кластеризується між cold-boot'ами того ж пристрою). Last-resort при мертвому HRNG — `tree_did ^ tick` (DID ламає крос-девайс кластеризацію). SEC.10 panic-counter (`main.c` DR0[31:16]) — **той самий** reseed-патерн + те саме hardening при активації FW.2.
- **TRL-7 residual:** SE050 monotonic counter лишається alt-шляхом для рунга L2 (§3.7) — Flash high-water його не потребує. Silicon-residual high-water = той самий, що FW.17: Flash-KV HAL-глю на кремнії (bench) (⊕ 2026-10-24: до 2026-10-10 — і FW.8, чий Flash-KV `0x10/0x11` знято з гілкою (Б)). Трекінг → `00_07 FW.2`.

> ✅ **DR15 resource-conflict — ВИРІШЕНО (2026-05-30):** FW.2 FC **володіє** `RTC_BKP_DR15` (реалізовано — `lora_ccm.h` + `firmware/soldier/main.c`; канонічно у [`03_01 §2`](03_01_Firmware_Lifecycle_and_DMA)). FW.20-S2 anti-storm dedup-bitmap (ARCH.28) переходить на **Flash-KV store** ([`03_01 §2.3`](03_01_Firmware_Lifecycle_and_DMA)), бо всі 20 RTC backup-регістрів (DR0–DR19) зайняті. Стале-формулювання «DR15 наразі резерв» у [`00_07`](00_07_Action_Plan_Tracker)/[`03_02`](03_02_Queen_Gateway_Firmware) виправлено на цей вердикт.

**Конфігурація `hcryp` для CCM (AES-128) — WL-істинний двофазний флоу:**

> ⚠️ **WL-HAL знахідка (2026-07-03, зловлено compile-варіантом hal_check_ccm):** `HAL_CRYPEx_AESCCM_Encrypt/Decrypt` у STM32WLxx HAL **НЕ ІСНУЮТЬ** — то API старших родин (F4/F7/L4). WL дає лише `HAL_CRYP_Encrypt/Decrypt` (payload-фаза, CCM-алгоритм конфігом) + `HAL_CRYPEx_AESCCM_GenerateAuthTAG` (тег-фаза окремо); на decrypt HAL тег **не звіряє** — вирок виносить викликач константним порівнянням (`Fw2_Ccm_Tag_Equal`). Первісний freeze-contract кликав неіснуючий API і впав би на першому ж залізному лінку. Дім звернення — `firmware/common/cryp_hal.h`: один прохід `Silken_Ccm_Run`, яким ходять аплінк Солдата, відкриття адресної команди (§2.5), розбір Королеви й самотест кремнію.

> 🔴 **Друга знахідка на тому ж шві (2026-12-24, прогін образу самотесту на моделі чипа): наші байти лягали в блок AES хибно, і кожен тест був зелений.** Правила — RM0461 розділ 21, шапка вендорського `stm32wlxx_hal_cryp.c` і приклади ST для NUCLEO-WL55JC та STM32L562E-DK; дім — шапка `cryp_hal.h`. Чотири хиби, у кожного шляху свій набір:
>
> | Шлях (стан до 2026-12-24) | IV чи B0 — байтами, а не словами зі старшим байтом попереду | тип даних `32B` замість нашого `8B` | AAD без довжини `[a]16` (блок B1) | сміття стека в хвості останнього слова |
> |---|---|---|---|---|
> | аплінк CCM (за прапорцем) | B0 | — | так | так |
> | відкриття адресної команди (за прапорцем) | B0 | — | так | — |
> | конверт CoAP, обидва боки | IV | так | — | — |
> | ECB LoRa | — | так | — | — |
> | самотест CCM | B0 і ключ | — | так | ні — свій буфер він обнуляв |
> | самотест ECB/CBC | IV і ключ | так | — | — |
>
> **Чому мовчало:** ECB-пара Солдат — Королева зійшлася б (обоє помиляються однаково), а кадр CCM Королева не розшифровує, тож першим свідком був би Rails; host-мок віддавав OpenSSL те, чого хотів викликач. **Чим загрожувало:** на стенді червоніли б усі сім векторів самотесту, і записаний у ньому лік («перемкнути на `8B`») не зеленив жодного — виміряно; а хвоста самотест не побачив би й зеленим. **Доказ:** гейтований образ, перезібраний без Standby, на моделі чипа — 15 кадрів, знятих із памʼяті (радіо там заглушка): до правки `Cryptography::LoraCcm` відхиляє всі, після — приймає всі; незалежно від моделі — справжній вендорський HAL в емуляторі ядра: 60 випадкових кадрів і всі поєднання довжин AAD 1–8 та тіла 1–14 байт у байт з OpenSSL. ⛔ Кремнію це не атестує ([`00_03 §3.5`](00_03_TRL_Matrix_HIL_and_Beyond), принцип (1)) — RUNBOOK 2.1 чинний. ⚠️ Образи до і після правки ECB-кадрів одне одного не читають — Солдата й Королеву шити разом.

```c
// Нонс, AAD, тіло й MIC — байти в порядку дроту; ключ — слова, як їх тримає aes_key після
// Load_AES_Key. Дві фази HAL, B0, B1 і width-unit'и — всередині проходу (common/cryp_hal.h).
HAL_StatusTypeDef status = Silken_Ccm_Run(&hcryp, aes_key, 1 /* шифрувати */, nonce,
                                          aad, FW2_CCM_AAD_LEN,             // DID(4)+gossip(1)+FC24(3)
                                          pt, ct, FW2_CCM_PLAINTEXT_LEN,    // 14 Б
                                          mic);                             // обчислений тег, 8 Б
MX_CRYP_Init();   // ECB + амбієнтний ключ назад: прохід лишає CRYP у CCM із session-ключем
```

> **Примітка airtime:** 30-байтний пакет rev2.1 коштує ті самі **226.3 мс**, що й 28B rev2 — обидва в одному символьному блоці (27..30 Б), тож **+2B EMA rev2.1 їдуть задарма**, як і планувалось. Duty cycle — з двопорядковим запасом (розрахунок нижче). ⛔ **Межі блоку тут більше не переказуються** — вони в колонці «Блок» таблиці нижче, яку перераховує `ruby tools/firmware/lora_airtime.rb`: переказ уже раз пережив власне джерело. Детальний розрахунок + wire-budget ledger — нижче.

> **Cross-ref для backend (✅ 2026-05-24; wire-rev2 ✅ 2026-06-12; rev2.1 ✅ 2026-07-03):** `TelemetryUnpackerService.process_ccm_chunk` реалізовано feature-flagged через `ENV["TELEMETRY_CCM_ENABLED"]=true` (default off → 21B ECB path без змін). Парсить 31-байтний chunk `[DID:4][RSSI:1][gossip:1][FC:3 BE][ciphertext:14][MIC:8]` (Queen prepends RSSI до 30B LoRa air format), виконує AES-128-CCM decrypt + MIC verify через `Cryptography::LoraCcm.decrypt(...)` (8-byte AAD=DID‖gossip‖FC24, 12-byte nonce=DID‖FC32‖4×0x00, 8-byte tag, `HardwareKey#binary_key` — 16 bytes після ARCH.42), анти-повтор — ковзне вікно на (DID, епоха ключа, що пройшов MIC) у Postgres (`CcmReplayWindow`, ⚖️ [`00_07`](00_07_Action_Plan_Tracker) SEC.40, 2026-10-05: найвищий FC, точний дедуп у вікні 4096 кадрів бітовою картою, підлога; пре-фільтр до побічних ефектів кадру, авторитетний допуск — у транзакції з `TelemetryLog`; строку давності повтор не має; §3.8, FW.17), unpack 14-byte sensor payload (`n c C n C C n C C n` — поля в порядку таблиці вище), upscale `growth_points` 5-bit (0..31) → stored 0..62 через ×2 multiplier (у CCM-ері множиться серверний перерахунок, не заява — нижче); рядок зберігає бали кадру як є — коефіцієнта породи й мінту немає з W1 (⚖️ «П4 — W1», [`01_03 §4`](01_03_Node_Rulings)). Споживання полів: `voc_mv` бекенд розбирає, але не зберігає; **`ema_delta_t_s` → бали кадру** (`ccm_growth_points`: сервер рахує 2 × `Attractor.expected_homeostasis_gp(ema)`, заява пристрою — тест відповідності; розбіжність чи резервний код статусу 1/2 → нуль балів кадру й `silkennet_gp_conformance_mismatch_total`, fraud-лічильник не чіпається — «утримання» GP, FW.66 (Б), з 2026-10-11; вхід `ema_delta_t_s` і бали кадру до зважування персистяться в рядок і лист v2 — S8b); diag-біти → метрика `silkennet_fw2_fc_degraded_reports_total` (cardinality-патерн FW.18b: per-DID атрибуція warn-логом); `reset_cause` → колонка `telemetry_logs.reset_cause`, `time_uncertain` → позначка `time_unsynced_fallback`; ⛔ старші біти diag не декодувати як колишні `thr_invalid`/fauna — з wire-rev2.2 там код ребуту; `vpd_index` до калібрування HW.32 у БД не пишеться. Spec coverage: `spec/services/cryptography/lora_ccm_spec.rb` (golden vectors rev2.1, дзеркало `ccm_kat_vectors.h`) + `spec/services/telemetry_unpacker_service_spec.rb` "FW.2 CCM" секція (вкл. утримання GP).

> **Cross-ref для firmware (✅ 2026-05-24 doc-fix + freeze-contract impl):** RTC Backup Domain розширення — Frame Counter у DR15 (єдиний вільний слот; DR2 ❌ був помилково вказаний — насправді DR2 зайнято `has_mesh_relay`). Magic marker `FW2_FC_MAGIC_BYTE = 0x46` ('F') у high 8 бітах захищає cold-boot. Реалізовано freeze-contract у `firmware/soldier/main.c` (`Load_Frame_Counter` / `Save_Frame_Counter` / `Soldier_Build_CCM_LoRa_Packet`) та `firmware/queen/main.c` (`Queen_Parse_CCM_LoRa_Packet`) під `#define FW2_CCM_ENABLED 0` — production cycle не активний, доки прапор не зніме крок (3) зрізу ECB ([`00_07`](00_07_Action_Plan_Tracker) FW.2); стенда код не чекає (⚖️ 2026-12-28 нижче). Host-тести у `firmware/test/test_ccm.c` + спільні KAT-вектори `firmware/common/ccm_kat_vectors.h` (wire-rev2.1, 14-байтний plaintext, регенеровано 2026-07-03) забезпечують byte-level parity з OpenSSL CCM (linked via `-lcrypto`); єдине, що залишається для HW bench — підтвердити, що двофазний WL-флоу (`HAL_CRYP_Encrypt` + `HAL_CRYPEx_AESCCM_GenerateAuthTAG`) на кремнії STM32WLE5 дає байт-точну відповідність до OpenSSL.

> **📋 FW.2 flip-checklist (стан post-pre-authoring 2026-07-03 — інтеграція ЗАШИТА за гейтами, фліп = верифікація):** ⊕ 2026-12-28: усюди в цьому чеклісті «фліп ери» відтепер читати як «виїзд вузла з радіо в поле» — код ECB знімають зараз (⚖️ врізка нижче); уся integration-half **вже authored** обабіч за `FW2_CCM_ENABLED` (Queen: OnRxDone 16|air + `rx_route.h` маршрутизація + fmt-aware CIFO + flush записами air+1 (rev2.1 = 31B); ⊕ рефлекс після 30-Б кадру — лише з 2026-09-29: доти CCM-гілка дренажу робила `continue` раніше за командний постріл і OTA-чанк, тож у CCM-ері Солдат після власної телеметрії не чув би ні того, ні іншого, а OTA летіла б лише за рідкісними 16-Б зойками 0x55/0x56 (`Queen_Reflex_Shots`, одна функція для обох ер; знахідка реалізації FW.17; компіляцію доводить `hal_check_ccm`, поведінку — лише bench, RUNBOOK 2.1b); Soldier: Фаза-4 CCM TX + panic-CCM у `Trigger_Emergency_LoRa_TX` + ungated RX-guard `size!=16`-до-декрипту; господар-CI: compile-варіант `hal_check_ccm` доводить збірку гейтованого тракту проти справжнього WL-HAL щопушу). **Архітектура hot path Королеви — сліпий кур'єр** (інверсія довіри цього ж §: DID/FC з cleartext-AAD, сирий air-хвіст → запис air+1, MIC верифікує лише Rails per-DID; `Queen_Parse_CCM_LoRa_Packet` = bench-атестація RX-тракту, НЕ hot path). Фліп-день лишає: (1) bench-атестацію (`ccm_selftest`+`sym_selftest` через SWD — RUNBOOK §2.1) + e2e uplink-day [⊕ 2026-12-25: перед ним RUNBOOK ставить перший кадр без Королеви — рядок 2.1a; чи досить його для вузла й сервера, чекає «так» founder-а ([`00_07`](00_07_Action_Plan_Tracker) FW.70), доти — 2.1b]; (2) фліп трьох прапорів (`FW2_CCM_ENABLED` обабіч + `TELEMETRY_CCM_ENABLED`); (3) **свідомі фліп-гейти** (дім рішень — [`00_07`](00_07_Action_Plan_Tracker) FW.2): (а) ✅ **УХВАЛЕНО (founder, 2026-07-03): atomic-cutover кластера як зашито** — Rails тримає ОДИН stride на батч, 16B-телеметрію не-прошитих Солдатів Королева ДРОПАЄ (wire-видимість — QATT-флаги `LEGACY_DROPS`/`CCM_SPOOF`, §2.2; точні числа — SWD). Одиниця cutover'а = **кластер** (Queen + її Солдати + Rails-ENV); операційне правило = **фліп ДО першого field-deploy** (OTA прошивку не оновлює → польова міграція була б SWD-візитами; rollback до поля = хвилини). ⊕ **Жодного OTA в кластер посеред cutover'а** (⚖️ 2026-10-11, [`00_07`](00_07_Action_Plan_Tracker) FW.66): OTA-кампанію в кластер не пускати, доки не перешито всіх його Солдатів, і незавершену — не тягти через cutover. Гард ери диспетчера судить мову КОРОЛЕВИ, а не її Солдатів, тож у вікні CCM-Королева розіслала б контракт CCM-ери ще-ECB-Солдатам — три `vm_error`, відкат і спалена версія (підстава й відкинуті варіанти — врізка [`03_04 §7.3`](03_04_mruby_Lorenz_Attractor)). Свідома ціна: mesh-естафета (вкл. panic-hop TTL=5) у CCM-еру мертва — air-кадр гине на RX-guard сусіда, Сценарій Б гейтовано `#if !FW2_CCM_ENABLED` → **star-only до ARCH.43-addressing**. Названі апгрейд-шляхи (НЕ будуємо — YAGNI до тригера): era-mix кластерів під одним Rails → per-gateway гейт замість глобального `TELEMETRY_CCM_ENABLED`; польовий ECB-парк до фліпа → SWD-візит-план; (б) ✅ **ЗНЯТО (ARCH.54, 2026-07-03)** — health живе у QATT-v2 конверті ([`03_05 §2.2`](03_05_Hardware_Symmetric_Crypto_and_Security)), від CCM-stride не залежить, blackout зник by design; (в) ✅ **УХВАЛЕНО (founder, 2026-07-03): ДВОКЛЮЧОВА модель** (замінила план «спільне значення до ARCH.43»): **session KEYL per-device** (телеметрія+panic CCM — money-path ізольований, фабрика вже так деривує) + **cluster control-plane KEYB** (весь downlink-broadcast 0x99/0x9A/0x9B/0x9C/0x9D/0x9E + uplink 0x55/0x56/0x57 — Королева session-ключів не тримає; ⊕ адресні команди з 2026-09-29 — CCM сесійним ключем цілі, §2.5, а `0x9D` і `0x9A` відтоді RETIRED). Механіка/слоти — §3.1; обґрунтування per-cluster — той самий broadcast-аргумент, що в печатки OTA ([`03_06 §4`](03_06_Factory_Flashing_and_Key_Provisioning)); свідомі стелі: downlink лишається ECB+CRC **без MAC/FC** (anti-replay downlink'а нема, як і в ECB-ері — для адресних `0x9A`/`0x9E` (`0x9D` з HW.30 виведено; ⊕ `0x9A` — з FW.66, 2026-10-10) його закрила downlink-wire-ревізія (§2.5 — ратифіковано 2026-09-28, реалізовано 2026-09-29), вона ж зняла гейти (i)(ii) FW.17 — §3.8; кластерні `0x9C`/`0x99`/`0x9B` лишаються ECB на KEYB і після неї), компрометація вузла = KEYB кластера розкрито (control-plane forge; OTA-image окремо гейтований Ed25519-печаткою кластера — на вузлі лише публічний ключ, тож витягнутий вузол OTA-контракт не підпише, і мінт-фрод знову неможливий без session+K_seed ([`03_06 §4`](03_06_Factory_Flashing_and_Key_Provisioning); до 2026-10-06 печаткою був симетричний `K_ota` на кожному вузлі: той самий вузол підписував контракт для всього кластера, а контракт вирішує GP у межах смуги — мінт-фрод тим шляхом був можливий і без чужих session-ключів); після реалізації гілки (Б) FW.66 контракт і так поза грошовим шляхом — [`03_06 §4`](03_06_Factory_Flashing_and_Key_Provisioning)); (г) ✅ **УХВАЛЕНО (founder, 2026-07-03, друге читання — переглянуто V3+): +2B EMA-поле ЗАРАЗ (wire-rev2.1, 30B)** — розділення осей, якого V3+ не зробив: НОСІЙ (wire-поле) ≠ ФОРМА (пороги/m()); носій інваріантний до форми й самоцінний для калібрування (польова recharge-крива КОЖНОГО дерева, не одна крива стенда), airtime-задарма (той самий 48-символьний блок — ⊕ число SF10-моделі, знятої обчисленням 2026-09-11 (FW.61); на SF9 це блок 27..30 Б у 43 символи, таблиця нижче — висновок «задарма» стоїть), а «вирішити на фліп-дні» конфліктувало з дисципліною ledger'а (wire-ревізія нашвидку в день атестації). Контракт «wire = вхід GP» (Soldier сатурує ДО mruby, пакує те саме число) → точний stateless recompute `expected_homeostasis_gp(ema)` — **observational до bench-калібрування** (тут V3+ лишається правим: hard-gate поперед фізики не зашивається; вмикання строгості = один перемикач ПІСЛЯ RUNBOOK §3.3). ⊕ 2026-10-11: строгість увімкнено раніше за стенд — присудом «утримання» GP (FW.66 (Б), ⚖️ 2026-10-10, [`03_04 §7.3`](03_04_mruby_Lorenz_Attractor)): бали CCM-кадру рахує сервер, розбіжність заяви їх утримує. Принцип V3+ тут не порушено: гейт судить узгодженість двох обчислень ОДНІЄЇ формули, а не фізику порогів, тож калібрування лише міняє формулу обабіч (ціна переходу — нога E.63). (ґ) **Енергетичного гейта фліпу немає — знято ⚖️ 2026-11-27 (⊕ нижче в цьому пункті).** Доти тут стояло, про вузол із харвестером: «НЕ фліпати до чотирьох вимірів — пʼятий, ГРОШОВИЙ гейт» (їхній запас стоїть на сні класу Standby, тож прошивку описує не раніше фліпу FW.54, а сам фліп — окремий гейт поля, ⚖️ делеговано 2026-10-06, [`03_01 §1.10`](03_01_Firmware_Lifecycle_and_DMA)) ([`00_07`](00_07_Action_Plan_Tracker) ARCH.8, P0 з 2026-09-24 [⊕ 2026-12-08: P2]): 30-байтний CCM-кадр коштує ефіру; на моделі без інференсу в циклі (зріз пʼєзо, 2026-09-29) CCM-точка стоїть перед `DELTA_T_SLOW_S` (на сні 300 нА — класу Standby; у відвантаженому STOP2 вона за ним, врізка [`02_03 §9.6`](02_03_BQ25570_MPPT_Nano_Power)), але запас її — лише ≈ 128 нА додаткового стоку VSTOR, тож чи ляже GP на підлогу, вирішують неміряні стоки й `P_gen`; з важелів розвилки підйом `DELTA_T_SLOW_S` відхилено ([`03_04 §4.3`](03_04_mruby_Lorenz_Attractor)), а решта — виміри, не вибори: `P_gen` (coin Stage 2, HW.24) · запас лінка на SF8 (чутливість/PER дає RF-макет HW.33, втрати шляху — модель/поле, [`02_03 §9.8`](02_03_BQ25570_MPPT_Nano_Power); присуд осі SF — founder) · самопрозряд EDLC (HW.37) · струм спокою клампа VSTOR (HW.12 — той самий клас стоку: на моделі CCM-точка витримує ≤ 128 нА, ECB — ≤ 310 нА, а typ рекомендованого клампа — 150 нА; мірять JS220/SMU, PPK2 такого струму не бачить), і цей четвертий — ще й ВИБІР деталі: рекомендований кламп — кандидат до стенда, не присуд, тож його ціну судить та сама розвилка. Друга підстава того самого ⛔ — підписаний добовий heartbeat SILENCE-1. Третя — ЗИМОВА ([`00_07`](00_07_Action_Plan_Tracker) HW.44, інший режим, не другий множник): на моделі без інференсу 3-цикловий CCM-warmup (117.68 мДж) у boot↔brownout-вікно (138.8 мДж) вкладається із запасом 15 % (сам сплеск від сну не залежить) — на номінальних 0.47 Ф; на нижньому краю паспортного допуску ємності (−20 %) уже не вкладається, дефіцит 6.6 мДж ([`02_03 §9.8а`](02_03_BQ25570_MPPT_Nano_Power) ⊕), тож дефіциту немає лише на номінальній моделі; у sensitivity-блоці (інтервал 1 год — припущення) зимова смуга над обома точками лише на сні класу Standby й на номінальній ємності (на нижньому краю допуску нижній край смуги за межею вже й для ECB), а у відвантаженому STOP2 обидві ери циклять на всій смузі ([`02_03 §9.8а`](02_03_BQ25570_MPPT_Nano_Power)) — але запас тримається на тих самих неміряних стоках VSTOR і на неверифікованих порогах дільника (HW.7), а cold-start дає GP = 0; лік через Vcap-канал FW.50 лишається ДО фліпу, не після. ⊕ ⚖️ **2026-11-27 — Б3: обидві енергетичні підстави (ґ) знято, ⛔ перенесено з ери на машину каденсу** (founder; подання закритим списком у діалозі, нога тракту [`00_07`](00_07_Action_Plan_Tracker) DOC-T.131). Питання П1, контекст дослівно: «енергетична частина заборони фліпу CCM — у (ґ) чекліста 03_05 це ДВІ підстави: перша (розвилка ARCH.8 — P_gen, витік EDLC, кламп VSTOR, запас SF8, ⊕ пʼята передумова — сон FW.54) і третя, зимова (HW.44 — вікно VBAT_OK, лік через канал FW.50)». **Текст опції П1, на який сказано «так», дослівно:** «Розвилку ARCH.8 з пʼятою передумовою і зимову HW.44 знято; поруч у (ґ) — ⊕-речення: ера коштує до ≈15 % строку, енергетичне питання за Б3 — каденс (FW.49). SF8 лишається питанням лінка в HW.33. Ціна: знято формулою, не виміром; на каденсі, частішому ніж ≈8–16 хв, ера зрізає й сумарні бали на ≤15 %. Найслабша ланка: власна накладна CCM, якої модель не несе; її міряє ΔE_cycle (RUNBOOK 3.2) — фліп на неї вже не чекає, перед полем вона в 🚦; гірше за 29.3/34.5 мДж — питання повертається тобі.» **Текст опції П2, на який сказано «так», дослівно:** «⛔ стає «подієвого звітування не вмикати без підписаного heartbeat SILENCE-1». Фліп ери тримають стенд-атестація RUNBOOK §2.1 і e2e-день CCM із повтором SEC.40 на кремнії (⊕ спільний фліп кільця ARCH.35, якщо його ввімкнуть); строк «фліп до першого польового деплою» стоїть; ΔE_cycle · FW.54 · FW.17 лишаються гейтами поля в 🚦. «Так» нічого не прошиває. P SILENCE-1 не чіпаємо; P решти — окремим поданням. Найслабша ланка: Стан SILENCE-1 підсумовує присуд як «тримачі P0-шляху заборони CCM» — сильніше за сам присуд.» **⊕-речення, наказане П1:** за Б3 ера коштує до ≈ 15 % строку елемента (1 − 29.3/34.5 мДж; формула, не вимір); енергетичне питання — каденс (FW.49). Отже нечинні: перша підстава вище, третя — і друга як підстава заборони ЕРИ (другою SILENCE-1 поставило делеговане звуження 2026-09-22; ⛔ важеля (а) того ж звуження — [`03_04 §4.3`](03_04_mruby_Lorenz_Attractor) — не зачеплено); ⛔ тепер — нога машини каденсу [`00_07`](00_07_Action_Plan_Tracker) ARCH.8; фліп ери тримає пункт (1) чекліста — стенд-атестація RUNBOOK §2.1 і e2e-день 2.1b із повтором SEC.40 на кремнії (⊕ кільце ARCH.35, якщо ввімкнуть). **Підстава (з подання, машинне):** продукт живиться первинним елементом ([`01_03 §4`](01_03_Node_Rulings) ⊕ Б3), тож перезаряду, на якому стояв грошовий ланцюг «енергія кадру → `delta_t` → GP на підлозі», немає за жодної хімії; ціна ери обмежена відношенням енергій циклу; ЕНЕРГІЯ ери бали кадру не рухає (сама ера міняє їхнє джерело — FW.66 (Б)), сумарні за життя — лише через строк; межа ≈ 8 хв — за повної ємності й для кори чинного радома (≈ 11–16 хв за 70 % корисної); SILENCE-1 стереже подієвий каденс — фліп ери з фіксованим каденсом нічого не осліплює, а heartbeat сам є CCM-кадром. Повна форма з первинками й двома раундами read-only адверсара — корпус естафет, `handoff/2026-11-27_b3_tract_next_submission_v3.md`. ⊕ 2026-12-08 — **«P решти — окремим поданням» подано й присуджено** (⚖️ founder — рекомендовані опції подання P): [`00_07`](00_07_Action_Plan_Tracker) ARCH.8 P0 → P2 · FW.54 P0 → P1 · FW.66 P0 → P1 (ΔE_cycle — гейт поля, не фліпу; гейти поля в 🚦 стоять) · HW.33 — P0 на новій підставі · HW.35 — P0 на звуженій; SEC.15 · FW.46 переміряно машиною — без змін (не питання присуду); підстава, ціна й найслабша ланка кожного — їхні `Стан`-и; найслабша ланка подання для цього присуду — P0 SILENCE-1 відтоді тримає лише слово «P SILENCE-1 не чіпаємо». CCM-flip також РОЗГЕЙТЛЮЄ (не фліпає автоматично) пов'язані гейти — FW.17-ротація (`FW17_RATCHET_ENABLED` + Queen `FW20_Q2_CMD_RELAY_ENABLED` + backend ENV, §3.8) фліпається окремим кроком з власним e2e (bench RUNBOOK §2.6); запис ARCH.35-рингу — ті самі air+1 = 31B з 2026-12-28 (рівність тримає `firmware/queen/cifo_ring.h`). ⊕ 2026-12-25: **поділ батча на Королеві — ✅ у коді:** повний CCM-кеш, довший за один `AT+CASEND`, їде кількома батчами одного флашу ([`03_02 §3`](03_02_Queen_Gateway_Firmware)); лишився стенд — вільний буфер модема й новий сокет одразу за закритим (RUNBOOK 5.2). ⊕ 2026-12-24: **до фліпу — чужий кадр із відкритим DID** ([`03_02 §2`](03_02_Queen_Gateway_Firmware)): у кеші Королеви він стирав справжній, а запис кадру, якого сервер ще не бачив, вікно SEC.40 приймає без алерту. ✅ Обидві половини в коді: серверна — стан дерева за FC, а не за часом прийому — із 2026-12-24, Королевина — інший хвіст того самого DID лягає поруч — із 2026-12-25 (дім і стелі — там само). ⊕ **До фліпу — два присуди 2026-10-05:** печатка CCM-ери (якір кадру, [`00_07`](00_07_Action_Plan_Tracker) FW.66) і межа повтору (SEC.40). ⊕ 2026-10-06: обидва ратифіковано — печатку бере не якір кадру (гілка (А), не обрана), а гілка (Б): Лоренц іде з пристрою, печатка — MIC CCM + межа повтору SEC.40 + QATT + якір сирих записів E.60; до фліпу тепер — реалізація (Б) FW.66 і SEC.40 ([`03_04 §7.3`](03_04_mruby_Lorenz_Attractor)). ⊕ 2026-10-11: **до фліпу — заморожений вміст листа Меркла v2** (⚖️-нога [`00_07`](00_07_Action_Plan_Tracker) FW.66): v2-рядки народжуються з прапорцем `TELEMETRY_CCM_ENABLED`, і перший заякорений v2-лист робить будь-яку зміну формули версією v3 ([`05_02 §E.60`](05_02_Proof_of_Growth_Pipeline)). ✅ Того ж дня вміст ратифіковано й застосовано (S8b): лист v2 несе сирий кадр, хеш підписаного конверта QATT, вхід формули балів і бали кадру до зважування, а формулу балів v2 заморожено разом із версією — тож калібрування порогів E.63 після фліпу означає лист v3, а не правку живої формули.
>
> ⊕ ⚖️ **ECB телеметрії прибрати зараз; стенд — умова виїзду в поле, а не умова коду — founder 2026-12-28.** Його слова, з яких усе почалось: «взагалі незрозуміло чого ми досі з ECB не перейшли повністю на CCM і не забули про той ECB»; «так» — на питання: «Прибрати ECB телеметрії з прошивки й сервера зараз, а стенд лишити умовою лише для виїзду вузла з радіо в поле?». Замінює в тексті П2 (2026-11-27, (ґ) вище) лише речення «Фліп ери тримають стенд-атестація RUNBOOK §2.1 і e2e-день CCM із повтором SEC.40 на кремнії»: відтепер ці кроки тримають **виїзд вузла з радіо в поле**; решта П2 чинна. **Підстава (подано):** «приладів немає, production немає, ECB на чипі теж ніколи не біг, та й до 24 грудня наш код його рахував хибно. Єдиний образ зі справжнім радіо вже збирається з CCM. Плати ще в дорозі, тож зараз різати найдешевше». Корінь зволікання — слово «фліп» склеювало три дії: CCM єдиний у коді · формат кадру заморожено · вузол їде в поле; стенд стосується двох останніх. **Ціна:** «три-чотири мої сесії, до 190 тестів переписати або зняти. Телеметрії через сусідні дерева не буде, доки не зробимо її наново» (star-only прийнято ще 2026-07-03, (а) вище). **Найслабша ланка:** «CCM на справжньому чипі не бачив ніхто. Якщо він там не запрацює, доведеться складати його програмно, а це ще не написано» — поверх операції ECB того самого блока: кадр, сервер і вектори тоді не міняються. **Не зачеплено:** ECB службових кадрів — маяк `0x9C`, OTA `0x99`/`0x9B`, зойки `0x55`/`0x56`/`0x57` — лишається: там потрібен новий формат, окреме подання до першої польової Королеви. **Стоп-правило (подано):** «якщо плата приїде раніше, спиняюся на зеленому кроці й не чіпаю спільного файлу до монтажу логера». *Машинне:* порядок «Лоренц іде з пристрою разом із фліпом» (⚖️ 2026-10-05) цим виконується — це той самий крок; делеговане «не раніше» про ланцюг `K_seed` ([`03_04 §7.3`](03_04_mruby_Lorenz_Attractor), 2026-10-09 (2)) відпадає разом із подією, якої чекало; ECB-еталон для ΔE_cycle збирається з тегу `pre-ecb-cut-2026-12-28`. Кроки — [`00_07`](00_07_Action_Plan_Tracker) FW.2; розбір (три інвентарі й суддя) — корпус естафет, `handoff/2026-12-28_ecb_rozbir.json`.

### Відсутність MAC/MIC (Message Authentication Code) для LoRa-пакетів

🟡 Відкрито (трекер → [`00_07`](00_07_Action_Plan_Tracker); закривається FW.2 CCM) — **критична відсутність автентифікації повідомлень.**

**Контекст:** LoRa-пакет (16 байт) містить лише зашифровані сенсорні дані. Не передбачено жодного механізму перевірки цілісності або автентифікації джерела.

**Ризики:**

1. **Bit-flip Attack:** Адверсар може змінити один або кілька бітів у зашифрованому пакеті. У режимі ECB це псує весь 16-байтний блок непередбачувано, тож прицільно змінити поле не можна; але без MAC Королева спотворення не бачить, і сміття відсіюють лише реєстр DID та межі фізики на сервері.
2. **Injection Attack:** Будь-хто з ключем кластера (в ECB-ері він один на всі вузли) може відправити підроблений пакет з довільним DID та сенсорними даними; без ключа — лише сміття або повтор записаного. Queen розшифрує та кешує його без перевірки джерела.
3. **Відсутній захист від маніпуляцій з payload:** AES-ECB **не автентифікує** — він лише шифрує. Без MAC (наприклад, AES-GCM або HMAC-SHA256) Queen не може відрізнити легітимний пакет від підробленого.

**Рішення обрано:** **AES-128-CCM**, 30 байтів (wire-rev2.2) — вирішує §ECB Mode та §MAC/MIC одночасно (формат — §ECB Mode вище). Код зашито обабіч за `FW2_CCM_ENABLED`, і прапор знімає зріз ECB, що йде зараз ([`00_07`](00_07_Action_Plan_Tracker) FW.2). Якщо CCM не підтвердиться на стенді, його складають програмно поверх операції ECB того самого блока — кадр, сервер і вектори не міняються (§2.1, ⚖️ 2026-12-28).

**Блокує:** Довіра до телеметрії, Proof of Growth Pipeline (05_02), Hardware Security Audit.

---

### HRNG Fallback — покращена ентропія

✅ Reuse закрито (harden 2026-05-29); **predictability закрито 2026-06-15 [SEC.12]** — fallback-IV тепер key-derived PRF (HMAC-SHA256), host-парність vs OpenSSL.

**Реалізація:** нормальний шлях — HRNG (CSPRNG). При апаратній відмові RNG (`HAL_RNG` error) увесь 16-байтний fallback-IV деривується чистою функцією `coap_fallback_iv` (`firmware/queen/coap_iv.h`) як **HMAC-SHA256, ключований секретним CoAP-ключем** — host-тестована в `firmware/test/test_encryption.c` проти ДВОХ незалежних oracle (OpenSSL HMAC + one-shot `Silken_Hmac_Sha256`) + per-device/reboot/flush uniqueness:

```c
// coap_iv.h — key-derived IV (НЕ raw CSPRNG, але НЕПЕРЕДБАЧУВАНИЙ без ключа)
IV[0:16] = HMAC_SHA256(coap_key,
             "SilkenNet-CoAP-IV-v1" || uid_hash || unix_ts || flush_seq || tick)[0:16]
//  coap_key  -> робить PRF непередбачуваним (атакер без ключа не вгадає IV)
//  uid_hash -> per-DEVICE · unix_ts -> cross-REBOOT · flush_seq -> per-ENVELOPE · tick -> sub-second
```

**IV Reuse** унеможливлено по всіх осях (per-device/reboot/envelope контекст), а **IV Unpredictability** — досягнуто: вихід HMAC обчислювально непередбачуваний без `coap_key`. Примітив — той самий shared `silken_sha256.h` (FW.30, byte-parity vs OpenSSL `SeedDerivation`).

> ✅ **Residual закрито [SEC.12, 2026-06-15]:** колишній XOR-mix (`coap_fallback_iv_word`) давав лише *uniqueness*; key-derived HMAC дає й *unpredictability* — **без** AES-engine `E_key(counter)`, **без** SEC.8 ECB-restore, **без** bench-гейту. Канон раніше припускав, що key-derived IV потребує CRYP-двигун; `silken_sha256.h` робить це у pure-SW (Королева на LiFePO4; HMAC лише на rare RNG-failure шляху). Normal-path HRNG лишається первинним.

---

### Відсутній Механізм Ротації Ключів (Key Rotation)

🟡 Відкрито (трекер → [`00_07`](00_07_Action_Plan_Tracker) FW.17) — системна проблема при масштабуванні.

**Контекст:** Ключ зашито при Factory Flashing, і доки ратчет §3.8 вимкнено, змінити його можна лише re-provision через SWD, а на серійній L2-платі — ніяк. OTA несе лише mruby-контракт, ключів не міняє.

**Ризики:**

1. **Long-term Key Exposure:** Якщо ключ скомпрометовано (наприклад, через фізичний злам одного вузла + зчитування Flash), всі минулі записані LoRa-пакети можуть бути ретроспективно дешифровані (відсутнє Perfect Forward Secrecy).
2. **Регуляторна невідповідність:** GDPR, ISO 27001 та NIST SP 800-57 вимагають ротацію криптографічних ключів. При масштабуванні до публічного продукту це може стати юридичним блокером.
3. **OTA як вектор атаки:** Якщо OTA-канал не має власного механізму ключ-обміну, оновлення нового ключа через OTA саме по собі шифрується старим (скомпрометованим) ключем.

**Рішення — спроєктовано і freeze-contract'нуто: §3.8 [FW.17].** Hash-Ratchet
(NIST SP 800-108 HMAC-KDF, ключ ніколи не летить ефіром, wire-команда `0x9E`,
backward secrecy + чесна модель загроз + ECDH-alt ADR) — повна специфікація,
доми коду й residual'и живуть у §3.8 (One-Home), тут не дублюємо. Старий
ескіз (AES-self-encrypt, claim повної PFS при фізичному витягу) — SUPERSEDED
специфікацією §3.8. Передумова FW.1 (per-device provisioning) — ✅ виконана
(§3.1); активація gated на FW.2 CCM (в ECB-ері Rails ключа вузла не бачить, тож grace ротації не закрилось би — §3.8).

**Блокує:** Довгострокова безпека мережі, відповідність регуляторним вимогам.

---

### Захист від ECB Restoration Race — реалізовано (SEC.8)

✅ Виправлено в коді (SEC.8, host-тести): ECB-відновлення захищене RCC-скиданням та `NVIC_SystemReset()`; на кремнії — стенд, RUNBOOK §2.
**Файл:** `firmware/queen/main.c`

**Реалізація:**
```c
hcryp.Init.Algorithm = CRYP_AES_ECB;
hcryp.Init.KeySize   = CRYP_KEYSIZE_128B;  // CBC лишив 256 біт і coap_key
hcryp.Init.pKey      = aes_key;
hcryp.Init.pInitVect = NULL;

if (HAL_CRYP_Init(&hcryp) != HAL_OK) {
    // Жорсткий апаратний скид крипто-блоку через регістри RCC (на WL він зветься AES)
    __HAL_RCC_AES_FORCE_RESET();
    __HAL_RCC_AES_RELEASE_RESET();
    // Повторна ініціалізація після апаратного reset
    if (HAL_CRYP_Init(&hcryp) != HAL_OK) {
        NVIC_SystemReset();  // Повний перезапуск MCU — крипто-блок незворотньо несправний
    }
}
```

`__HAL_RCC_AES_FORCE_RESET()` скидає всі регістри AES-блоку до Power-On Reset стану. Якщо і повторна ініціалізація не вдається — `NVIC_SystemReset()` перезапускає весь MCU. Queen відновиться і повернеться до нормальної роботи, замість того щоб мовчки продовжувати розшифровувати LoRa-пакети у невірному режимі.

**Закриває:** Надійність криптографічного пайплайну Queen при апаратних збоях.

---

## 🔐 1. Ініціалізація Крипто-Модуля (MX_CRYP_Init)

### 1.1 Soldier — `firmware/soldier/main.c` (MX_CRYP_Init)

```c
static void MX_CRYP_Init(void)
{
  hcryp.Instance = AES;
  (void)Silken_Ecb128_Init(&hcryp, bcast_key);   // KEYB — амбієнт обох ер (§3.1); session aes_key живе лише всередині CCM-проходу
}
```

`Silken_Ecb128_Init` (`firmware/common/cryp_hal.h`) — одна базова лінія LoRa на обидва вузли: режим, розмір ключа, тип даних, ключ і порожній IV. Її ж кличуть `Restore_ECB_Mode()` Королеви й ECB-вектор самотесту, тож на платі й на host-і судять саме її.

### 1.2 Queen — `firmware/queen/main.c` (MX_CRYP_Init для LoRa) + динамічне переключення на CBC AES-256 для CoAP

```c
static void MX_CRYP_Init(void)
{
  hcryp.Instance = AES;
  (void)Silken_Ecb128_Init(&hcryp, aes_key);     // Ключ кластера (значення KEYB), один на всі вузли; на час CoAP flush — coap_key[8] (AES-256)
  // Примітка: для CoAP batch flush та downlink Queen ДИНАМІЧНО переключається на CRYP_KEYSIZE_256B + CRYP_AES_CBC + coap_key[8] + HRNG IV; після CoAP операції — restore назад до CRYP_KEYSIZE_128B/ECB/LoRa-key (SEC.8 ECB Restoration з force-reset RCC).
}
```

**Апаратна периферія:** AES-блок STM32WLE5 (`hcryp.Instance = AES`) — апаратне прискорення без залучення ядра Cortex-M4. Не потребує програмних крипто-бібліотек. **Підтримує обидва KeySize** через runtime re-init.

**Параметри ключа (LoRa-режим, Soldier + Queen за замовчуванням):**

| Параметр | Значення | Примітка |
|----------|----------|---------|
| `KeySize` | `CRYP_KEYSIZE_128B` | 128-бітний ключ (16 байт, 4 × uint32_t) — ARCH.42 |
| `DataType` | `SILKEN_CRYP_DATATYPE` = `CRYP_DATATYPE_8B` | Байтопотік — ті самі байти, що в OpenSSL (`cryp_hal.h`; до 2026-12-24 — `32B`, §2.1) |
| `pKey` | Солдат — `bcast_key`, Королева — `aes_key` | Те саме значення кластера: KEYB Солдата й KEYL-слот Королеви (§3.1); session-ключ Солдата живе лише всередині CCM-проходу. Завантаження з Protected Flash — [`03_06 §2`](03_06_Factory_Flashing_and_Key_Provisioning) |

**Параметри ключа (CoAP-режим, тільки Queen, для batch flush + downlink):**

| Параметр | Значення | Примітка |
|----------|----------|---------|
| `KeySize` | `CRYP_KEYSIZE_256B` | 256-бітний ключ (32 байти, 8 × uint32_t) для AES-256-CBC |
| `pKey` | `&coap_key[0]` | RAM-адреса CoAP HKDF-derived ключа (separate Flash slot, не плутати з LoRa-key) |
| `Algorithm` | `CRYP_AES_CBC` + IV | Динамічна re-init перед кожним проходом CBC; restore назад на ECB+128B одразу після |

---

## 📦 2. Структура Зашифрованих Пакетів (Payload Structure)

### 2.1 Soldier → Queen: LoRa Uplink (AES-128-ECB transitional → AES-128-CCM target)

#### 📒 Wire-budget ledger (SSOT черги на байти LoRa-кадру)

> **Навіщо:** до wire-rev2 на байти кадру стояла тіньова черга без обліку — претенденти жили розкидано по трекеру, а 24B-freeze мовчки ВИПУСТИВ FW.18b-лічильник (freeze 2026-05-24 старший за FW.18b 2026-06-10) і вбивав gossip (per-Soldier ключ робить payload нечитним для сусідів). Цей ledger — єдине місце обліку. **Нова потреба у wire-байтах реєструється ТУТ до того, як їй пообіцяно місце.**

**Бюджетні факти (символьні блоки — колонка «Блок» airtime-таблиці нижче; окремого переліку меж тут немає, бо він уже раз пережив свою формулу — цитата межі поруч із власним висновком лишається):**
- 🔴 **Headroom після rev2.1 — НУЛЬ, а не «+1 байт безкоштовно».** 30B є останнім байтом свого блоку (27..30), тож 31-й коштує **+20.5 мс (+9 %)**. Ledger є **меню, з якого обирають байти**, тож хибна межа тут дає не хибне речення, а хибний ХІД. Безкоштовний байт з'явиться лише разом зі зміною профілю — тобто ніколи в межах цієї ревізії. ⊕ Це про 31-й байт; **усередині** кадру гілка (Б) (⚖️ founder 2026-10-05) звільнила два — `device_z`, і wire-rev2.2 віддала їх `voc_mv` (рядок черги нижче й перший пункт відкритих спостережень).
- Top-байт старого FC32-поля був **завжди 0x00** (лічильник 24-бітний) — 1 безкоштовний cleartext-байт в AAD.
- **Ціна VPD-байта rev1→rev2:** 24 Б і 28 Б лежать у РІЗНИХ блоках (22..26 ⊥ 27..30), тож той байт коштував **+20.5 мс airtime** і був оплачений свідомо; у джоулях ціну рахує [`02_03 §9.6`](02_03_BQ25570_MPPT_Nano_Power).
- Біти, які ще можна реклемувати без нового байта: `mesh_ctrl.ttl:4` тримає max 15 hop при потребі 0..5 (1 біт вільний), `diag` — `резерв:2` (wire-rev2.2), `vpd_index` — НЕ резерв: з wire-rev2.2 він несе лише VPD-індекс (HW.32), а SEC.20 contract-звіт (`[reverted:1|id7]`, єдиний сигнал відкату в CCM-ері) — байт 3 plaintext (`fw_report7`).
- **RAM-ціна фліпа (статика за `arm-none-eabi-size` на hal_check-TU, 2026-12-24, rev2.2, лише `FW2_CCM_ENABLED=1`):** Soldier +48 Б — 2 693 з 8 192 TU-бюджету; Queen +860 Б — 13 679 із 20 480 (ринг — 16 слотів по 40 Б замість 24: кадр 30 Б і мить прийому; CIFO — 50 по 36 замість 24). З усім гейтованим набором (`hal_check_ccm`) — 2 735 і 13 825. **RAM фліпу не тримає:** запас Королеви — 6 801 Б; поділ батча ([`03_02 §3`](03_02_Queen_Gateway_Firmware)) статики не додав. ⊕ До зрізу того самого дня було 20 849 Б — понад бюджет: 7 КБ із них тримав буфер OTA на 8 КБ, хоч довшої за 792 Б кампанії не буває (`OTA_MAX_CHUNKS`, [`03_02 §5`](03_02_Queen_Gateway_Firmware)). Бойовий білд (гейти 0) ціни фліпу НЕ платить — ширини гейтовані; [FW.26]-гейт міряє обидва, `hal_check` і `hal_check_ccm`.

**Розв'язана черга (wire-rev2, 2026-06-12):**

| Претендент | Розмір | Дім у rev2 | Статус |
|---|---|---|---|
| FW.31 Gate D `device_z` (numeric DCI; покриття ≥95% → мультиплексувати не можна) | 2 B | ciphertext bytes 16..17 (`×512`, сентинель `0xFFFF`) | ✅ · ⊕ під гілкою (Б) (⚖️ founder 2026-10-05, [`00_07` — FW.66](00_07_Action_Plan_Tracker)) — резерв wire-ревізії: Лоренц іде з пристрою, числова DCI FW.31 втрачає предмет, тож обидва байти звільняться з реалізацією (Б) всередині того самого кадру (нуль ефіру); доля — wire-rev2.2 ↓: байти несуть `voc_mv` · ⊕ звільнено 2026-10-10 — байти 16..17 несуть `voc_mv` (wire-rev2.2) |
| FW.18b `thr_invalid` (випав із 24B-freeze!) | 5 біт | `diag[7..3]` | ✅ · ⊕ з HW.30 завжди 0 — писача немає; у wire-rev2.2 ↓ ці біти несуть `reset_cause` · `time_uncertain` · `voc_attempt` |
| FW.42 fauna mode + skip | 2 біти | `diag[2..1]` | ✅ · ⊕ з HW.30 завжди 0 — писача немає; у wire-rev2.2 ↓ ці біти — резерв |
| FW.2 `fc_degraded` (I-HW сторожа без транспорту) | 1 біт | `diag[0]` | ✅ |
| FW.20-S2 gossip `ts_lsb` (МУСИТЬ бути cleartext) | 1 B | AAD byte 4 (екс-FC-нуль — задарма) | ✅ |
| HW.32 VPD-індекс (закрив double-booking байта 14 у 21B-плані: 03_01 §HW.32 і 03_02 §5а.2 обидва претендували на byte 14) | 1 B | ciphertext byte 19 (до BME280 — SEC.20 contract-звіт `[reverted:1\|id7]`) | ✅ (шкала — при калібруванні) · ⊕ у wire-rev2.2 ↓ SEC.20 переїжджає в байт 11, байт 19 — лише VPD (застосовано 2026-10-10) |


**Розв'язана черга (wire-rev2.2, ⚖️ founder 2026-10-08 — розкладку ратифіковано, реалізація — нога [`00_07` — FW.66](00_07_Action_Plan_Tracker)):**

> ⚖️ **Пакет слотів CCM-кадру під гілкою (Б) — РАТИФІКОВАНО founder 2026-10-08 за рекомендацією** (дослівно: «FW.59 HW.41 BIZ.25 - так, застосовуй»; подання — ⚖️-нога [`00_07` — FW.59](00_07_Action_Plan_Tracker) того ж дня). Довжина кадру та сама — 30 Б, ефір — нуль. До реалізації прошивка пакує rev2.1 (шапка `firmware/common/lora_ccm.h`), тож рядки нижче — ціль ревізії (Б), не опис чинного коду. ⊕ **Застосовано 2026-10-10** ([`00_07` — FW.66](00_07_Action_Plan_Tracker)): прошивка (обидва писачі plaintext — `Pack_CCM_Sensor_Payload` і `Pack_CCM_Panic_Payload` у `lora_ccm.h`) і бекенд пакують і читають rev2.2; поля без джерела пишуться власним «не виміряно» — `voc_mv` (HAL-половина V_OC, HW.19), `vpd_index` (call-site BME280, HW.32). ⊕ Того ж дня джерело дістав `reset_cause` (FW.59): `RCC_CSR` і маркер HardFault у `.noinit` на справжньому ребуті, стан у `DR0[13:11]` на пробудженні зі Standby.

| Байт | rev2.1 (до 2026-10-10) | wire-rev2.2 (чинний код) |
|---|---|---|
| 11 | `acoustic_events` — писача немає з HW.30; несе `0xFE` ARCH.41-B і `0xFF` panic-код | SEC.20-звіт `[reverted:1\|id7]`, перенесений із байта 19, — і в panic-кадрі: інакше його `0xFF` читався б відкатом із critical-алертом `firmware_reverted` (`AlertDispatchService`) |
| 16..17 | `device_z` (знімає (Б)) | `voc_mv` uint16 BE, мВ; 0 = «не виміряно» (`VOC_MV_UNKNOWN`) [⊕ 2026-12-03: тепер лише `FW2_VOC_MV_UNKNOWN` — код зонда видалено]; лише спроба max-hold, що завершилась після попереднього кадру |
| 18 | `diag [thr_invalid:5 \| fauna_mode:1 \| fauna_skip:1 \| fc_degraded:1]` | `diag [reset_cause:3 \| time_uncertain:1 \| voc_attempt:1 \| резерв:2 \| fc_degraded:1]` |
| 19 | `vpd_index` ⊥ SEC.20-звіт | лише `vpd_index` (HW.32), 0 = «немає сенсора» (`BME280_VPD_INDEX_MIN`) |
| — | DLFC-echo — кандидат | без слоту |

- **Поля diag:** коди `reset_cause` і нуль-сентинел «не повідомлено» — `firmware/common/reset_cause.h`, той самий декодер, що в Королеви ([`03_02 §7.1`](03_02_Queen_Gateway_Firmware)); `time_uncertain` — сигнал ARCH.41-B, що доти їхав кодом `0xFE` у байті 11; `voc_attempt` = 1, коли спроба max-hold завершилась, тож `voc_mv` = 0 із `voc_attempt` = 1 означає «міряв, але вікно зіпсоване», а з 0 — «не міряв». **Назва ревізії — wire-rev2.2**, щоб «rev3» лишився за mesh-адресацією [`00_07` — ARCH.43](00_07_Action_Plan_Tracker). **Поза пакетом свідомо:** `sap_flow` (тригер [`00_07` — ARCH.102](00_07_Action_Plan_Tracker) — «поле у wire-форматі», вимірювача в BOM немає; ⊕ 2026-10-09: тригер перевизначено — вимірювач сокоруху в BOM + wire-ревізія з рядком у цьому ledger) і доля K_seed, яку FW.66 подає окремо; претендент «луна смуги FW.8 (а)» предмет утратив із присудом «FW.8 під (Б)» (⚖️ 2026-10-06).
- **Підстава.** Після (Б) вільних біт 31 (`device_z` 16 · `acoustic_events` 8 · `diag[7..1]` 7) проти попиту 21 (`reset_cause` 3 · `voc_mv` 16 · `time_uncertain` 1 · `voc_attempt` 1) плюс переїзд SEC.20 на звільнений байт 11 — кожен претендент дістає власне поле, і жоден сигнал не ріже частоту вдвічі парністю FC. DLFC-echo споживача не має: `0x9A` знімає (Б) (⊕ знято 2026-10-10, FW.66), а ротацію `0x9E` підтверджує перший кадр, чий MIC пройшов новим ключем (`TelemetryUnpackerService#decrypt_ccm_with_grace` → `HardwareKey#clear_grace_period!`, §3.8). Паніку CCM-шлях бекенду читає з біта статусу, не з коду `0xFF`. `V_OC` не повторюється в кожному кадрі: застиглий `V_OC`, що годує виключення дерева зі slashing-підрахунку [⊕ 2026-12-03: slashing-підрахунку немає з W2, предмета VOC — з присудів П1/Б3, HW.19], без позначки свіжості тримав би дерево поза підрахунком чи в ньому без свіжого виміру; одноразова доставка малює відсутність. RTC тут не арбітр: результат max-hold мусить дожити до TX за будь-якої форми, бо активне вікно виключене й збір іде ≈ 128 пробудженнями ([`02_03 §9.8б`](02_03_BQ25570_MPPT_Nano_Power)).
- **Відступ від форми присуду HW.19 2026-10-01 — названий у поданні й ратифікований разом із пакетом:** той присуд називав для `V_OC` слоти `acoustic_events` · `diag[7..1]` і мультиплекс за парністю FC (пункт відкритих спостережень нижче), а пакет кладе `V_OC` у звільнений (Б) `device_z` без мультиплексу; слот і ширину той присуд лишав пакету, тож суть та сама, форма інша.
- **Ціна.** Утрачений кадр — утрачений добовий `V_OC`; CCM-декодер байтів 11 · 18 · 19 розходиться з ECB-ним (ECB-ера не змінюється й `V_OC`, reset-cause та VPD не возить) — два декодери до кінця перехідної ери; `voc_mv` на 16 бітах ширший за потрібне (≤ 4 095 мВ вмістили б 12); ехо `id7` SEC.20 лишається best-effort; розкол OBL ⊥ `software`, який `reset_cause.h` відкладає «при wire-ревізії», у три біти не вміщається й лишається спільним кошиком; ефірного дискримінатора ревізії в кадрі немає (довжина та сама) — безпечно лише тому, що до фліпу польових CCM-кадрів немає.
- **Найслабша ланка.** (1) Власні біти валідності (Б) («біти статусу = валідність виміру») ще не перелічені: якщо їм забракне двох резервних біт diag, `voc_mv` стискається до 12 біт і віддає 4 (вільний біт `mesh_ctrl.ttl` резервом не рахуємо — на нього претендує ARCH.43). (2) Два поля живі лише за умов, які виконує ревізія (Б) і фліп Standby, а не розкладка — це **умови реалізації**, нога FW.66: `reset_cause` є СТАНОМ (причина останнього справжнього ребуту в кожному кадрі, як у Королеви й у SEC.20), тож під Standby він живе в DR, а пробудження від ребуту відрізняє `Silken_Wake_From_Standby()` за маркером стану Лоренца в RTC-мапі ([`03_01 §2`](03_01_Firmware_Lifecycle_and_DMA)) — (Б) тією ж ревізією переписує ці регістри, і без збереженого маркера кожне пробудження прочитається холодним стартом, а причина затреться нулем; `time_uncertain` = `soldier_unix_ts == 0`, а під Standby цей час щопробудження стартує з нуля — без відновлення з RTC-календаря біт стоятиме 1 у кожному кадрі (нота FW.54 у `firmware/soldier/main.c`). ⊕ FW.66 (Б) · S5, 2026-10-11: маркер пробудження відтепер власний (DR7, пишеться на кожному вході в Standby — `firmware/common/standby_wake.h`), тож від регістрів стану Лоренца, яких CCM-збірка більше не тримає, рішення «пробудження» не залежить. ⊕ 2026-10-10: умову `reset_cause` виконано на host-половині (FW.59 — стан у `DR0[13:11]`; вихід зі Standby — C1SBF, знятий першою дією `main()`, тож від маркера стану Лоренца причина вже не залежить: той пишуть лише за валідного стану, а (Б) його переписує; що прапорці кажуть на кремнії — стенд, нога FW.59). Умову `time_uncertain` несе живий набір Standby ([`00_07` — FW.54](00_07_Action_Plan_Tracker)): там біт переозначається як `!Silken_Wall_Is_Utc` — календар Standby переживає, — і тим самим кроком, бо від того ж біта залежать grace-hello й межа кроку SEC.42. (3) Повторюваність ребутів Солдата з поля не читається (Королева бере її з `uptime_min`, Солдат uptime не шле) — ціна, яку FW.59 уже приймав.
- ⊕ **Найслабшу ланку (1) перелічено 2026-10-10 ([`00_07` — FW.66](00_07_Action_Plan_Tracker); ратифікований текст вище не переписано): окремих біт валідності (Б) не треба, резерв `diag` лишається вільним, `voc_mv` — 16-бітним.** Кожне поле виміру CCM-тексту несе «не виміряно» у власному значенні: сирий `delta_t_s` і `ema_delta_t_s` — `DELTA_T_UNKNOWN_S` = 0; `voc_mv` — 0, а `voc_attempt` розводить «не міряв» і «вікно зіпсоване»; `vpd_index` — 0 (`BME280_VPD_INDEX_MIN` = 1, тобто «немає сенсора»); VDDA (байти 8..9) — 0 мВ, який прошивка пише на відмові АЦП і який живий MCU не може виміряти (кадр нижче ~1.8 В не летить). Температура — єдине поле без сентинела, його кладе нога [`00_07` — FW.50](00_07_Action_Plan_Tracker) у ревізії (Б) (⊕ покладено того ж дня: `−128` — `ADC_TEMP_UNMEASURED_C`, бекенд пише NULL). Тож два біти статусу CCM-ери несуть валідність ЦИКЛУ, а не поля (код — частина реалізації (Б)); ⚠️ спостереження без присуду: якщо валідність кожного поля живе в ньому самому, ці біти несуть хіба `vm_error` контракту. Перелік виявив два розриви між прошивкою й бекендом: нуль VDDA бекенд читав ВИМІРОМ (рядок «браунаут» і CRITICAL `power_loss` на гілці, чий єдиний досяжний пускач — цей нуль) — виправлено того ж дня, 0 мВ пишеться NULL, гілку знято (FW.50); а температурний сентинел поза `SAFE_TEMP_RANGE` розбір відкинув би разом із кадром і полічив fraud — пастку дописано в ногу FW.50.
- ⚖️ **Коди двох бітів статусу CCM-ери — ДЕЛЕГОВАНО 2026-10-10** (технічний вибір за мандатом founder-а на §03a/§03b; провенанс: рекомендація й ратифікація того самого дня, founder переглядає, поки коду не торкались — [`00_07` — FW.66](00_07_Action_Plan_Tracker)). **Присуд:** `0` = контракт відпрацював, поля валідні кожне за власним сентинелом (перелік ↑); `3` = `vm_error`; `1` і `2` — резерв, бекенд читає їх як порушення відповідності. **Підстава:** валідність кожного поля вже несе власний сентинел, тож бітам лишається одне питання — чи відпрацював контракт; біологію (stress/anomaly) біти CCM-ери не несуть (межа (Б): I(статус; здоровʼя | входи) = 0). **Ціна:** два коди з чотирьох стоять порожніми до наступної ревізії. **Найслабша ланка:** код `3` лишається вердиктом пристрою про себе — сервер його не перевіряє, лише довіряє (як і сьогодні). ⊕ **2026-10-11 — бекенд коду торкнувся** ([`00_07`](00_07_Action_Plan_Tracker) FW.66, «утримання» GP): коди `1`/`2` утримують бали кадру й лічаться `silkennet_gp_conformance_mismatch_total`. Стеля — лише ГРОШОВА вісь: рядок і далі пише сирий код у `bio_status`, і `TelemetryLog#critical?`, інсайти, IoTeX-вантаж (⊕ знято зрізом W5) і лист v1 читають його біологією (`stress`/`anomaly`); чесна прошивка цих кодів не шле — міст `Ccm_Contract_Status_Ok` пропускає їх лише від чужого контракту. ⊕ [E.64, 2026-10-25] `TelemetryLog#critical?` знято — викликачів у нього не було; гілка «СТРЕС» інсайту дістала те саме застереження, що «АНОМАЛІЯ»: причину сигнал не називає. ⊕ [2026-12-24] Добовий інсайт біологією цих кодів більше не читає: за добу без Z його підсумок каже лише, що Z не рахувався, — і на коді `0` теж.

**Відкриті спостереження (НЕ розв'язано rev2 — кандидати наступної ревізії/ARCH.26):**
- ✅ **Розвʼязано wire-rev2.2 (⚖️ founder 2026-10-08, черга ↑).** **Гілка (Б) змінила бюджет rev3 (⚖️ founder 2026-10-05, [`00_07` — FW.66](00_07_Action_Plan_Tracker)) — а ноги, що чекають пакета, писались до неї.** `device_z` (bytes 16..17) стає резервом wire-ревізії, тож пакет rev3 ділить на два байти більше без жодної ціни в ефірі (резерв усередині наявного кадру; скине реалізація поле чи лишить — ефір той самий, бо 28 і 30 Б лежать в одному символьному блоці), а заборона мультиплексувати сам `device_z` пішла разом із числовою DCI FW.31. Претендентів, які досі ділять біти й парність FC, — reset-cause FW.59 (3 біти) · `V_OC` [`HW.19`](00_07_Action_Plan_Tracker) (слот без писача, ⚖️ 2026-10-01) · VPD ⊥ SEC.20-звіт у байті 19 ([`HW.32`](00_07_Action_Plan_Tracker)) — тепер зважують на більшому бюджеті: мультиплекс за парністю FC перестає бути єдиною формою без нового байта, а чи вистачить місця кожному без нього, вирішать ширини полів, яких ще ніхто не обрав. Кандидат DLFC-echo (останній пункт) втратив названого споживача. Найближча нагода для пакета — wire-ревізія реалізації (Б), нога [`00_07` — FW.66](00_07_Action_Plan_Tracker), остання запланована до фліпу: найімовірніше, вона і є «CCM-wire-фіналом», на який чекає FW.59 (ототожнення наше — у присуді FW.66 його немає). Слоти при цьому лишаються ⚖️ FW.59 (founder 07-20: «НЕ приймаємо зараз»), тож пакет подають founder-у ДО цієї ревізії, а не обирають у ній машинно. ⚠️ «rev3» у цьому ledger ⊥ «wire-rev3» [`00_07` — ARCH.43](00_07_Action_Plan_Tracker) (mesh-адресація; так її звуть [`00_00`](00_00_SSOT_Index) і коментар `firmware/queen/main.c`) — два різні пакети під одним токеном, а ревізія (Б) власного імені ще не має: розвести назви — частина тієї ж ревізії. ⊕ Пакет подано й ратифіковано 2026-10-08 — розвʼязана черга wire-rev2.2 ↑.
- **Mesh-relay TTL у шифртексті:** ретранслятор НЕ може декрементувати `mesh_ctrl.ttl` (encrypted+MIC, per-Soldier ключ). Спадок rev1-freeze, rev2 не погіршує: relay CCM-телеметрії = opaque store-and-forward, дедуп — за цілим кадром, а не за cleartext DID, як `recent_mesh_dids`: чужий кадр із тим самим DID глушив би естафету так, як стирав справжній у кеші Королеви ([`03_02 §2`](03_02_Queen_Gateway_Firmware)). Чесне рішення (TTL у AAD? hop-лічильник Queen-side?) — mesh-вісь ARCH.43 (wire-rev3; рандеву ARCH.26 — її передумова).
- **Climate frame (HW.32 сирі RH/тиск):** окремий періодичний кадр (НЕ per-cycle поле) — Queen маршрутизує за довжиною (16B control / air-телеметрія (30B rev2.2) / інша довжина = climate). Формат проєктувати при HW.32.
- **E.63 EMA-delta_t — ✅ РОЗВ'ЯЗАНО rev2.1 (founder 2026-07-03, друге читання; було «на фліп-дні» V3+):** wire несе ОБИДВА — raw dT (bytes 12..13, діагностика/server-EMA — [`03_01 §13.6`](03_01_Firmware_Lifecycle_and_DMA)) + **EMA-delta_t (bytes 20..21, контракт «wire = вхід GP»)** → точний stateless recompute можливий конструкцією, observational до bench-калібрування (⊕ 2026-10-11: «observational» знято присудом «утримання» GP FW.66 (Б) — [`03_04 §7.3`](03_04_mruby_Lorenz_Attractor)). Чому переглянуто V3+: носій ≠ форма (поле інваріантне до порогів/m()); самоцінність для калібрування (польовий розподіл recharge-кривих); airtime нуль; «на фліп-дні» ламало дисципліну ревізії нижче. Якщо bench покаже мертвий сигнал — поле деградує в діагностично-резервне (прецедент vpd_index). Гейт (г) фліп-чекліста ✅.
- ✅ **Розвʼязано wire-rev2.2 ↑ — `reset_cause` у diag.** **FW.59 reset-cause / crash-forensics (кандидат наступної ревізії):** Soldier потребує 3-біт cause на дроті (Королевину половину ✅ відвантажено 2026-09-08 — era-invariant health-flags **bits5..7**, розкладка §2.2, механіка [`03_02 §7.1`](03_02_Queen_Gateway_Firmware); ⚠️ **не** bits4..7: bit4 несе бронь `QATT_HFLAG_CANARY` [SEC.21], і наїзд на неї тепер помилка компіляції). Consec-лічильник на дріт **не їде** — вісім кодів причини вичерпують поле; для Soldier це той самий розрахунок. Слот-кандидати з headroom вище: реклемований `mesh_ctrl.ttl`-біт / 31-й байт (⚠️ НЕ airtime-free: +20.5 мс, новий символьний блок — бюджетні факти вище); `vpd_index` кандидатом НЕ є — його до HW.32 несе SEC.20-звіт відкату. ⊕ З HW.30 (2026-09-29) без писача лишились `diag[7..1]` (`thr_invalid` · fauna-біти) і байт `acoustic_events` (завжди 0, крім сентинела часу `0xFE`) — їхню долю вирішують тут же. Рішення при CCM-wire-фіналі → [`00_07` — FW.59](00_07_Action_Plan_Tracker).
- ✅ **Розвʼязано wire-rev2.2 ↑ — `voc_mv` у байтах 16..17 і `voc_attempt` у diag, без мультиплексу; відступ від форми, названої в цьому пункті, ратифіковано разом із пакетом.** **HW.19 `V_OC` EBFC — рідкісний діагностичний сигнал (~раз на добу): delivery-контракт ⚖️ РАТИФІКОВАНО founder 2026-10-01 (закритим списком «одне так», за рекомендацією), [`00_07` — HW.19](00_07_Action_Plan_Tracker) — `V_OC` їде полем rev3 цього кадру в слоті без писача (`acoustic_events` · `diag[7..1]`, мультиплекс за парністю FC — та сама форма, що кандидат байта 19 нижче), а не 31-м байтом; `0x57` відкинуто.** Слот і ширину поля обирає пакет rev3 разом зі слотом FW.59 — за дисципліною ревізії нижче; далі firmware-запис і Rails-розпаковка (`voc_mv`). Фізика відліку — гіпотеза до стенда ([`02_03 §12.4.2`](02_03_BQ25570_MPPT_Nano_Power)). Кандидати з ціною в ефірі (`ruby tools/firmware/lora_airtime.rb pl=<Б>` на цьому профілі): **(а) окремий рідкісний CCM-кадр під сесійним KEYL** — Королева маршрутизує за довжиною, як climate-кадр вище, і його можна ділити з ним; розкладку не спроєктовано, тож ціна — блоком: 13..17 Б = 164.9 мс, 18..21 Б = 185.3 мс за кадр, раз на добу; довіра та сама, що в телеметрії (Королева сліпа). **(б) device-event `0x57` (§2.2а)** — 16 Б = 164.9 мс × 3 постріли; запис Шару 2 несе лише `did · code · seq` (без `arg`), тож знадобилась би ревізія конверта Queen→Rails. **(в) поле rev3 цього кадру** — 31-й байт коштує +20.5 мс на КОЖНОМУ кадрі (≈ 0.49 с на добу при 1 TX/год і більше на щільнішій каденції) заради сигналу раз на добу; слот без писача — нуль ефіру. **Підстава:** нуль ефіру й довіра телеметрії (сесійний KEYL, Королева сліпа); `0x57` — канал на cluster-KEYB із L1-довірою «НІКОЛИ не money-path», а `V_OC` годує виключення зі slashing-підрахунку [⊕ 2026-12-03: те саме — підрахунку немає з W2]: сусід по кластеру чи Королева могли б підробити його для чужого DID. **Ціна:** конкуренція з FW.59 за ті самі слоти; лише CCM-ера (ECB-ера `V_OC` не доставляє); рішення їде пакетом rev3. **Найслабша ланка:** фізика відліку — гіпотеза до стенда, тож присуд може бути передчасним; а якщо FW.59 забере вільні біти, лишається окремий кадр (а) — 164.9–185.3 мс раз на добу.
- ✅ **Розвʼязано wire-rev2.2 ↑ — SEC.20 у байті 11, байт 19 — VPD.** **Байт 19: VPD ⊥ SEC.20-звіт відкату (зведено 2026-09-28).** Обидва претенденти вже тут, але як факт стоять окремо: SEC.20 займає байт сьогодні, а HW.32 має готовий модуль і чекає лише call-site. Кандидат-форма без нового байта — мультиплекс за парністю FC: FC лежить в AAD, тож обидва кінці знають, чий кадр, а обидва сигнали повільні й переживуть половинну частоту. Це кандидат, не присуд — рішення їде пакетом rev3 разом із FW.59.
- ✅ **Розвʼязано wire-rev2.2 ↑ — DLFC-echo без слоту.** **Downlink-wire-ревізія (⚖️ ратифіковано 2026-09-28 — §2.5) uplink-байтів не бере:** її кадри окремі й летять від Королеви. Кандидат rev3 звідти один — echo останнього прийнятого лічильника команд (DLFC) як підтвердження доставки для FW.8; місця під нього в rev2.1 немає. ⊕ Під (Б) пристроєву машинерію FW.8 разом із кадром `0x9A` знімає реалізація (Б) (⚖️ founder 2026-10-06 «FW.8 під (Б)», нога [`00_07` — FW.66](00_07_Action_Plan_Tracker); знято 2026-10-10 — §2.5), тож названого споживача echo після ревізії (Б) не буде; чи потрібне підтвердження доставки для `0x9E` — питання того самого пакета.
- **Хід стовбура — показ датчика головки (претендент, 2026-11-29; присуду про розкладку немає — [`00_07`](00_07_Action_Plan_Tracker) FW.70):** головний вимір продукту після перекорінення не має місця в кадрі. Розмір — 2 Б: показ датчика пілота — 0…65520, `0xFFFF` — «не виміряно» (`firmware/common/pot_dendro.h`). Кандидат на місце — байти 16..17 (корисні 8..9), нині `voc_mv` без предмета. ⚠️ Обидва писачі цих байтів — кадр телеметрії й панічний (`Pack_CCM_Panic_Payload`) — сьогодні пишуть 0, а 0 — законний показ: сентинел мусить стати `0xFFFF` в обох разом. Не визначено, і тому ревізії ще немає: який показ їде в кадрі (цього пробудження чи останній із журналу — сьогодні датчик читає лише цикл логера, який до передачі не доходить) · чи їде з ним час або слот виміру · чи показ лягає відкритим полем у лист якоря: лист v2 несе кадр цілком і зобовʼязує щодо його тотожності, не щодо виміру, а вміст v2 можна змінити лише до фліпу ([`05_02`](05_02_Proof_of_Growth_Pipeline), «Лист v2 — сирий CCM-запис»). Їде пакетом із поданням про склад образу вузла.
- **Прохання дерева й версія OTA-кампанії (претендент, 2026-12-24; присуду немає — ⚖️-нога [`00_07`](00_07_Action_Plan_Tracker) FW.68 «дерево питає»):** чинна роздача великого лісу не оновлює ([`03_02 §5.1.1`](03_02_Queen_Gateway_Firmware)), а обрана на моделі форма потребує лише байтів, яких сьогодні ніхто не читає. Кадр дерева — байт 4 (час для сусідів, `gossip_ts_lsb`: писач є, читача немає) — «дай блок n» або «котра година і яка версія». Маяк `0x9C` — байти 12..15 (нулі) — версія кампанії й число її блоків. Заголовки `0x99` і `0x9B` — старші байти номера й загального числа (нуль, доки кампанія ≤ 255 блоків) — молодші 16 біт версії. Довжини кадрів ті самі, нових опкодів немає. ⚠️ Байт 4 тоді міняє роль, яку йому дала wire-rev2 (2026-06-12), тож без присуду founder-а його не займати; їде пакетом дроту до фліпу FW.2.

**Дисципліна ревізії:** формат ревізується ЛИШЕ до польового фліпу (`FW2_CCM_ENABLED` все ще 0 — обидві прошивки і бекенд за гейтами, тож rev2 коштував код+тести+KAT-регенерацію, нуль міграції). Після фліпу будь-яка зміна = повний міграційний цикл (фліт у полі) → нові претенденти збираються тут і їдуть пакетом наступної ревізії (до фліпу — wire-rev2.2 ↑; «wire-rev3» — mesh-адресація ARCH.43).

#### 🤖 Базлайн PHY і верифікація LoRa Airtime Budget (16B ECB · 28/30B CCM-ревізії · 21B Rails-розпаковка)

> ⚖️ **Дім профілю — тут, у §2.1 (ратифіковано ДЕЛЕГОВАНО 2026-09-27, [`00_07`](00_07_Action_Plan_Tracker) FW.61).** **Підстава:** профіль модуляції стоїть поруч із двома своїми споживачами — airtime-таблицею й wire-budget ledger (ціна кожного байта в символьних блоках), а тепер і з регуляторними осями (ЕВП · робочий цикл · смуга каналу); §2.1 — поверхня рішення «скільки коштує байт в ефірі», і профіль є її входом. Переїзд у [`03_01`](03_01_Firmware_Lifecycle_and_DMA) розірвав би вхід і споживачів між двома доками. **Ціна:** назва сторінки («крипто») профілю модуляції не рекламує, а адресу цитують понад сто разів (не всі — про профіль). **Найслабша ланка:** знаходжуваність — її тримають рядок реєстру [`00_06 §2`](00_06_SSOT_Documentation_Standard) і вказівники з [`03_01 §1.8`](03_01_Firmware_Lifecycle_and_DMA) / [`03_02 §5`](03_02_Queen_Gateway_Firmware).

**Базлайн raw-LoRa P2P (SSOT профілю; компілятор бере ці ж номінали з `firmware/common/lora_phy.h`, парність тримає `ruby tools/firmware/lora_airtime.rb --check-canon`):**

| Параметр | Значення | Аргумент драйвера |
|---|---|---|
| Частота | 868.2 МГц (займана смуга 868.1375–868.2625, цілком у 868.0–868.6 — ⚖️ делеговано 2026-09-27, нижче) | `Radio.SetChannel(868200000)` |
| SF | 9 | `datarate = 9` |
| BW | 125 кГц | `bandwidth = 0` |
| CR | 4/5 | `coderate = 1` |
| Преамбула | 8 символів | `preambleLen = 8` |
| CRC | увімкнено | `crcOn = true`; битий кадр викидає `OnRxDone` обох вузлів (`Lora_Phy_Rx_Crc_Failed`) — сам драйвер його не відсіює ([`03_02 §1`](03_02_Queen_Gateway_Firmware)) |
| Заголовок | explicit | `fixLen = false` |
| Sync word | приватне (LoRa PRIVATE 0x1424); LoRaWAN-детур Королеви лишає в регістрі публічне 0x3444, тож `Lora_Phy_Apply_Sync_Word()` кличуть ПЕРШИМ — у boot-і й після кожного детуру ([`02_05 §6.1`](02_05_Queen_Hardware_and_Starlink)) | `Radio.SetPublicNetwork(false)` |
| Потужність TX Солдата | +14 дБм (Сценарій C, [`02_03 §9.8`](02_03_BQ25570_MPPT_Nano_Power)) | `power = 14` |
| Потужність TX Королеви | +10 дБм (стеля ЕВП, ⚖️ founder 2026-09-24 — нижче) | `power = 10` |

⚖️ **Канал 868.2 МГц — ратифіковано ДЕЛЕГОВАНО 2026-09-27** (повна форма — [`certification_roadmap`](protocols/legal/certification_roadmap.md) §3.2, [`00_07`](00_07_Action_Plan_Tracker) ARCH.24): на 868.0 займана смуга 867.9375–868.0625 нижньою половиною виходила і за рядок 104 умов НКЕК, і за смугу презумпції EN 300 220-2 у Переліку стандартів; на 868.2 вона цілком у 868.0–868.6. Ціна — перекриття по 25 кГц із каналами LoRaWAN 868.1 і 868.3 (sync word різний, тож чужий кадр не декодується; втрата SNR на прийомі не зміряна — стенд `[bench:radio-phy]`). Смугу тримає `_Static_assert` у `lora_phy.h` — зсув, що виводить емісію за 868.0–868.6, не скомпілюється.

⛔ **Не плутати з LoRaWAN-детуром Королеви:** 868.1/868.3/868.5 МГц і DR0 (SF12, `helium_mac.c`) — то канали й датарейт MAC-сесії Helium ([`02_05 §6.1`](02_05_Queen_Hardware_and_Starlink), ARCH.34), а не наш P2P-тракт; саме тому після кожного детуру `Radio_Reinit_RawLoRa_868MHz()` вертає PHY у рядки вище. Відкинута теза: «Silken Net default — 868.1 · SF10» (868.1 — канал детуру, SF10 — EU868 DR2, а не датарейт детуру (DR0/SF12); обидва чужі нашому тракту) — СПРОСТОВАНО обчисленням 2026-09-11 ([`00_07`](00_07_Action_Plan_Tracker) FW.61): SF і потужність задає ратифікований Сценарій C ([`02_03 §9.8`](02_03_BQ25570_MPPT_Nano_Power) — +14 дБм @ SF9), частоту тримає цей же профіль ([`02_05 §2.1`](02_05_Queen_Hardware_and_Starlink) її дзеркалить), і все збігається з тим, що програмує прошивка.

⛔ **Окремого FEC поверх LoRa не будуємо — ⚖️ founder 2026-10-26 (за рекомендацією; [`00_07`](00_07_Action_Plan_Tracker) E.15, архів).** **Підстава:** кодова швидкість і є цей важіль — CR 4/5 і 4/6 у пакеті лише виявляють помилку, 4/7 і 4/8 — коди Геммінга, що виправляють однобітну, і перемикає їх одна константа `LORA_PHY_CR` (рядок CR таблиці вище) — але не безкоштовно: символи корисного навантаження множаться на (CR + 4), тож 4/8 проти 4/5 коштує ×1.6 їх, і таблицю ефіру нижче разом із бюджетом кадру перераховує `lora_airtime.rb`; стендовий BER дублював би кремній SX126x, а не міряв щось наше. **Чесний залишок** — міжкадрове стирання (Reed–Solomon чи fountain над N кадрами) для uplink без підтверджень ([`03_02`](03_02_Queen_Gateway_Firmware), «Критична залежність») проти втрати цілих пакетів: це рішення ціною ефіру й енергії EBFC (формула ↓), а не код, і ухвалюване лише на замороженому дроті ([`00_07`](00_07_Action_Plan_Tracker) FW.46) з бюджетом ефіру розвилки ARCH.8, чиє число рухається з кожною зміною циклу, — тоді це новий предмет, а не відродження цього. Носій повторної пропозиції — гоча `firmware` #28.

**Формула LoRa airtime (Semtech SX126x):**

```
T_symbol = 2^SF / BW = 2^9 / 125000 = 4.096 мс

T_preamble = (n_preamble + 4.25) × T_symbol = 12.25 × 4.096 = 50.18 мс

payload_symbols = 8 + max(ceil((8×PL − 4×SF + 28 + 16×CRC − 20×IH) / (4×(SF − 2×DE))) × (CR+4), 0)
  де PL = payload у байтах · CR = 1 (4/5) · CRC = 1 · IH = 0 (explicit header)
  DE = LowDatarateOptimize
```

⚠️ **`DE` не є нашим вибором і не є одиницею:** його виводить сам драйвер — `1` лише при (BW 125 кГц ∧ SF ∈ {11,12}) або (BW 250 кГц ∧ SF 12), інакше `0` (`radio.c`, `RadioSetRxConfig`/`RadioSetTxConfig`). При SF9/BW125 → **DE = 0**, тобто знаменник `4×SF`.

**Розрахунок (перевідтворюється `ruby tools/firmware/lora_airtime.rb`; колонка «блок» = сусідні довжини, що коштують РІВНО стільки ж):**

| PL, Б | Символів | T_air, мс | Блок, Б | Що це |
|---:|---:|---:|:---:|---|
| 16 | 28 | 164.9 | 13..17 | ECB air-кадр — transitional, живий сьогодні |
| 17 | 28 | 164.9 | 13..17 | найменший не-control кадр ([`00_07`](00_07_Action_Plan_Tracker) SILENCE-1) |
| 21 | 33 | 185.3 | 18..21 | Rails-розпаковка (`N n c C n C C a4`) |
| 24 | 38 | 205.8 | 22..26 | CCM air wire-rev1 (історичний) |
| 28 | 43 | 226.3 | 27..30 | CCM air wire-rev2 (історичний) |
| 30 | 43 | 226.3 | 27..30 | CCM air **wire-rev2.2** — заморожений формат (довжина з rev2.1) |
| 31 | 48 | 246.8 | 31..35 | rev2.1 + 1 байт |

> **Символьна квантизація (ключ wire-budget ledger вище):** межі блоків читаються з колонки «Блок» — окремої прозової таблиці меж тут свідомо немає, бо вона вже раз розійшлася з формулою. ⚠️ Два наслідки нижче МЕЖІ ЦИТУЮТЬ, і це свідомо: вони несуть рішення, а рішення без числа не читається. Правило вужче за «не згадувати»: **межу можна процитувати поруч із висновком, який на ній стоїть, і не можна винести в окремий перелік, що переживе таблицю.** Два наслідки: **(1)** 28B і 30B лежать в ОДНОМУ блоці (27..30), тож `+2 B` під EMA у rev2.1 коштували **нуль** airtime — висновок 2026-07-03 вистояв; **(2)** 🔴 **30B є ОСТАННІМ байтом свого блоку**, тож наступний байт коштує **+20.5 мс (+9 %)**, а не нуль.

> 🔴 **Ефірний час — не лише ціна кадру, а й ЧАС, протягом якого радіо не можна чіпати** ([`00_07`](00_07_Action_Plan_Tracker) FW.61, 2026-09-27). `Radio.Send` асинхронний: він пише буфер і `SetTx`, а кадр летить ще 164.9 мс (16 Б) чи 226.3 мс (30 Б). Будь-яка наступна команда посеред ефіру його обриває — `SetRx` перемикає чіп на прийом, `Sleep` гасить, новий `Send` переписує буфер, з якого модем ще читає. Тому кожен кадр обох вузлів іде через ОДИН шов — `Lora_Phy_Send` (`firmware/common/lora_phy_apply.h`): він повертає ефір, який рахує сам драйвер (`Radio.TimeOnAir` над цим профілем — та сама формула, що в таблиці), плюс запас `LORA_PHY_TX_GUARD_MS` (`lora_phy.h`, підстава — там само: пробудження TCXO), і викликач чекає його перш ніж дати радіо будь-яку наступну команду. PANIC-кадр чекає власну преамбулу. Носії: `warn_unused_result` на шві і `make -C firmware/test lora_phy`, що червонить на голому `Radio.Send(` у будь-якому `main.c`. ⚠️ **Стеля:** запас модельний — точний кінець кадру дає TxDone-IRQ, який жодна прошивка ще не реєструє; його латентність міряє стенд (`[bench:radio-phy]`, [`00_07`](00_07_Action_Plan_Tracker) FW.61). Хост-сюїта ефіру не має (`Radio` — стаб), тож «зелене» тут судить форму шва й відсутність голого виклику, а не те, що кадр справді дожив до кінця.

**Duty cycle бюджет (EU868, смуга 868.0–868.6 МГц — «g1» старої редакції ERC 70-03: 1% duty cycle; чинні умови в Україні — постанова НКЕК № 361, [`certification_roadmap`](protocols/legal/certification_roadmap.md) §2):**

```
Duty cycle = T_airtime / T_period       (кадр 30B rev2.2, T_air = 226.3 мс)

  1 TX / годину:                 0.0063% ✅ (159× запас)
  1 TX / 10 хв (stress mode):     0.038% ✅  (27× запас)

  Стеля 1% на цьому кадрі = мінімальний період 22.6 с.

  Королева (16 Б по 164.9 мс, рефлекс — блок на почутий кадр): ≤ 36 с у будь-яку
  годину тримає лімітер firmware/queen/tx_duty.h — FW.61, 03_02 §5.

  ⛔ Рядка «PANIC-бурст 5 хопів» тут БІЛЬШЕ НЕМА, і причин дві, кожна
     достатня: (1) mesh-естафета (вкл. panic-hop TTL=5) у CCM-ері МЕРТВА —
     star-only до ARCH.43 (flip-checklist (а) вище); (2) навіть у ECB-ері
     число було б не про цей кадр: PANIC їде з преамбулою 4 с (973 симв,
     02_03 §9.10), тож бурст вимірюється секундами, а не сотнями мс.
```

⚠️ **Duty cycle — НЕ єдина регуляторна вісь:** постанова НКЕК № 361 обмежує для SRD 868.0–868.6 МГц ще й **ЕВП — 25 мВт = 13.98 дБм** (ЕВП = провідна + підсилення антени − 2.15; первинка й рядки — [`certification_roadmap`](protocols/legal/certification_roadmap.md) §2), і два боки лінка рахуються ОКРЕМО, бо антени в них різні.

⚖️ **Потужність TX Королеви — +10 дБм провідних (РАТИФІКОВАНО founder 2026-09-24 за рекомендацією, [`00_07`](00_07_Action_Plan_Tracker) FW.61).** Проєктний профіль давав їй +14 дБм у 5-dBi антену ([`02_05 §7`](02_05_Queen_Hardware_and_Starlink)) = **16.85 дБм ЕВП ≈ 48 мВт**, майже вдвічі понад стелю. **Підстава:** Королева здебільшого ПРИЙМАЄ, а стеля ЕВП на прийом не діє — тож знижується провідна потужність, а не антена, і підсилення лишається на всьому uplink; +10 + 5 − 2.15 = **12.85 дБм ЕВП**, запас ≈ 1.1 дБ під незвірений допуск PA (+11 дБм лишали б 0.13 дБ). **Ціна:** −4 дБ на downlink (OTA · beacon · CMD); і профіль перестав бути спільним — потужність стала сталою РОЛІ (`LORA_PHY_TX_POWER_DBM_SOLDIER` ⊥ `_QUEEN` у `firmware/common/lora_phy.h`, шов бере її аргументом). Стелю тримає `_Static_assert` у тому ж заголовку — перевищення є помилкою компіляції в обох прошивках і host-тестах. **Найслабша ланка:** якщо наш рядок постанови — той, де антена «до 2 дБі» (п. 104), знижувати потужність недосить: потрібна інша антена, а assert цієї умови не бачить; рядок розсуджує НКЕК ([`00_07`](00_07_Action_Plan_Tracker) ARCH.24). Остаточне число — після виміру ЕВП на стенді ([`00_07`](00_07_Action_Plan_Tracker) FW.61). **Солдат** — власна бортова антена ([`02_01 §5`](02_01_Hardware_Architecture_and_BOM)), ще не обрана: на +14 дБм він вкладається в ЕВП лише при підсиленні ≤ 2.1 дБі ([`00_07`](00_07_Action_Plan_Tracker) HW.17). Доти «✅» вище стосується рівно duty cycle, нічого більше. ⊕ **Дописка 2026-10-10 ([`00_07`](00_07_Action_Plan_Tracker) ARCH.34, ⚖️ делеговано):** та сама стеля тримає й LoRaWAN-детур Королеви — PA і антена ті самі, тож провідну детуру MAC рахує від справжнього підсилення, а індекс тримає її не вище цих +10 дБм; на кроці EU868 у 2 дБ це +9 дБм — повна форма в [`02_05 §6.1`](02_05_Queen_Hardware_and_Starlink). Текст присуду вище НЕ переписано.

**Енергетичний вплив — дім числа [`02_03 §9.6`](02_03_BQ25570_MPPT_Nano_Power), не тут.** Ця сторінка віддає airtime; у струм і джоулі його переводить енергобюджет, і там же живуть `E_TX` та робоча точка `H`. Мірка вузла на первинному елементі — строк елемента (`ruby tools/firmware/primary_cell_life.rb`), а не добовий баланс харвестера.

**Висновок:** перехід з ECB-кадру 16B на CCM 30B (wire-rev2.2) коштує **+61.4 мс airtime (+37 %)** — 164.9 → 226.3 мс; у джоулях це рахує [`02_03 §9.6`](02_03_BQ25570_MPPT_Nano_Power). Зміна key size 256→128 (ARCH.42) airtime **не змінює** взагалі (block size = 128 біт в обох; різниця лише в кількості раундів 14→10). Duty cycle лишається з двопорядковим запасом (вище). **LoRa airtime budget верифіковано: AES-128-CCM 28B (wire-rev2) схвалено founder'ом 2026-06-12**, і поправка моделі 2026-09-11 цього висновку не зачепила — `+2 B` під EMA у rev2.1 і далі коштують нуль, бо 28B і 30B лежать в одному символьному блоці (27..30, таблиця вище). ✅ ⚠️ Числа поза таблицею на цій сторінці стоять у кількох місцях — цей абзац, duty-cycle-блок, примітка airtime вгорі, bullet-и ledger'а про headroom і ціну VPD-байта, символьна квантизація, врізка «Ефірний час — не лише ціна кадру», рядок «Кадр» ⚖️-таблиці §2.5 і «48-символьний блок» у присуді (г) flip-checklist'а, — і ЖОДНЕ з них `--check-canon` не читає. Змінюючи профіль, перечитай усі; гейт стереже лише таблицю.

⊕ 2026-12-28: перший запасний хід — програмний CCM поверх операції ECB того самого блока: кадр, сервер і вектори ті самі, код ще не написано (⚖️ вище). Варіанти нижче міняли б кадр і йдуть лише після нього.

**Альтернативні рішення (якщо `CRYP_AES_CCM` не підтвердиться при STM32WLE5JC bench-тестуванні):**
- **AES-128-GCM** — аналогічно CCM; апаратно підтримано тим самим блоком (RM0461 Rev 11 §21.1).
- **AES-128-CTR + окремий HMAC-SHA256 MIC** — потребує більше коду, але гнучкіше; CTR не вимагає nonce-padding як CCM.
- **AES-128 CMAC-LoRaWAN-style** — нативний LoRaWAN формат, готовий ecosystem (Helium/Sigfox bridge через ARCH.34).
- **Збереження ECB + 4-байтний HMAC суфікс** — мінімальні зміни, але без захисту від pattern analysis (не рекомендовано).

Рішення архітектурно узгодити з [`03_01` — Firmware Lifecycle](03_01_Firmware_Lifecycle_and_DMA) та [`04_02` — Business Logic](04_02_Business_Logic_and_Services).

**Блокує:** Hardware Security Audit, захист від replay-атак на LoRa-мережу.

**Поточний режим (transitional після ARCH.42, 2026-05-23):** AES-128-ECB · **Розмір:** 16 байт = 1 AES-блок · **IV:** відсутній
**Цільовий режим (FW.2):** AES-128-CCM · **Розмір:** 30 байтів (wire-rev2.2: header 8B + ciphertext 14B + MIC 8B) — див. §ECB Mode

```
+--------+--------+--------+--------+--------+--------+--------+--------+
| Byte 0 | Byte 1 | Byte 2 | Byte 3 | Byte 4 | Byte 5 | Byte 6 | Byte 7 |
|       DID (Device ID, 4 байти, big-endian)        | Vcap MSB|Vcap LSB| Temp°C |Acoustic|
+--------+--------+--------+--------+--------+--------+--------+--------+
| Byte 8 | Byte 9 |Byte 10 |Byte 11 |Byte 12 |Byte 13 |Byte 14 |Byte 15 |
|ΔT MSB  |ΔT LSB  |GrowthPt|  TTL   |FwRep MSB|FwRep LSB|Gossip  | PAD    |
+--------+--------+--------+--------+--------+--------+--------+--------+
```

**Легенда:**
- `DID` (bytes 0-3): 4-байтний Decentralized Identity (Device ID), big-endian
- `Vcap` (bytes 4-5): **[ARCH.99] напруга шини VDDA у мВ**, big-endian (`Adc_Vdda_Mv()`, VREFINT-cal, FW.50). ⛔ **Імʼя поля історичне:** накопичувача у вузлі немає (⚖️ Б3 «тракт», [`01_03 §4`](01_03_Node_Rulings)). За LDO 3.3 В поле про запас елемента не каже нічого, крім холодного dropout; на прямій шині оживає поріг 2800 — клас хімії не обрано ([`00_01 §3`](00_01_Vision_Mission_and_Roadmap)). Мало енергії видно лише мовчанням, і причини воно не називає (`Tree.silent`)
- `Temp°C` (byte 6): температура (int8_t), підписана (від -128 до +127 °C)
- `Acoustic` (byte 7): лічильник акустичних подій — з HW.30 (пʼєзо зрізано) писача немає, завжди 0; `0xFE` — сентинел «час невідомий» (ARCH.41-B), `0xFF` — код паніки (panic-кадр нижче); доля слоту — [`00_07`](00_07_Action_Plan_Tracker) FW.59
- `ΔT` (bytes 8-9): `delta_t_seconds` — час між пробудженнями (швидкість метаболізму EBFC) [⊕ 2026-12-18: EBFC знято (⚖️ П1); за Б3 енергогейта немає, тож `delta_t` — період пробудження (Б4, підстава з подання — [`01_03 §4`](01_03_Node_Rulings))]
- `GrowthPoints` (byte 10): упакований StatusByte `[PanicFlag:1|Status:2|GrowthPoints:5]` (FW.29-PACK; логіка й пакування — дім [`03_04`](03_04_mruby_Lorenz_Attractor); значення `status`: `0`=homeostasis · `1`=stress · `2`=anomaly · `3`=**`vm_error`** — mruby VM-збій, ⛔ **НЕ** tamper [SLASH-1 P0]; фізичний tamper їде PanicFlag-каналом, з HW.30 без пускача — пʼєзо зрізано. panic=0 у normal-frame, bits 6..5 status, bits 4..0 growth 0..31)
- `TTL byte` (byte 11): [FW.18b] бітфілд `[thr_invalid:5|TTL:3]` — нижні 3 біти Time to Live (початково 3, panic 5; −1 на hop), верхні 5 — лічильник відкинутих OTA-порогів, з HW.30 завжди 0 (писача немає; ECB-кадр лишається як є, а CCM-біти diag віддає пакет wire-rev2.2, §2.1)
- `FwRep` (bytes 12-13): **[SEC.20] Wire-звіт contract-стану**, BE uint16 — `[semantic:1 | reverted:1 | id14]` (`firmware/common/fw_report.h`, компонує `Fw_Report_Compose`). `id14` — версія зі СТОРІНКИ контракту, що біжить (контрольне слово, [`03_01 §2.3`](03_01_Firmware_Lifecycle_and_DMA)), або спалена (`hiwater`, `0x15`) при `reverted` — обидві `& 0x3FFF`. ⛔ **НЕ «Firmware Version ID»** — та константа лишається лише як `semantic=0`-легасі-гілка.
- `Gossip` (byte 14): у non-panic кадрі — 0: байт часу (FW.20-S2 §5) несе лише CCM-кадр (§2.1, байт 4), ECB-збірка його не пише; у panic-кадрі той самий байт належить SEC.10 frame-counter'у, тобто **значення залежить від ТИПУ кадру** — розкладка обох — рядок `PAD` нижче. ⛔ Не описувати як «резерв, не використовується».
- `PAD` (byte 15): нульовий padding у non-panic кадрі; у **panic**-кадрі байти 14-15 разом несуть SEC.10 frame counter (BE).

> ⚖️ **Кільце дому РОЗВʼЯЗАНО 2026-09-04 (DOC-T.98): ця секція є домом байтової розкладки uplink-пакета, обидві ери.** Підстава — оголошений периметр: Мета цього документа дослівно називає «структуру зашифрованих пакетів», а Мета [`03_01`](03_01_Firmware_Lifecycle_and_DMA) — «життєвий цикл · переходи сну · ISR», де байтової мапи немає; реєстр [`00_06 §2`](00_06_SSOT_Documentation_Standard) призначає байт-позиції сюди. [`03_01 §1.6`](03_01_Firmware_Lifecycle_and_DMA) тримає САМУ ФАЗУ пакування (коли біжить, яка критична секція) і реферить сюди. ⛔ **Не заводити другої мапи — поки їх було дві, вони розійшлись на трьох байтах, і кожна сторона мала свою половину правди:** точна семантика `FwContractReport`/`gossip_ts_lsb` була в копії, а тут стояло хибне «`Vcap` = напруга суперконденсатора», тобто порушення [ARCH.99], який `CLAUDE.md §6` тримає інлайн.

**Emergency TX (EwsAlert / Panic) — `Trigger_Emergency_LoRa_TX()`** — ⊕ з HW.30 викликача немає: транспорт лишено для можливого сигналу «моє дерево впало» ([`00_07`](00_07_Action_Plan_Tracker) HW.52); розкладка нижче — те, що він шле, якщо його покличуть:
```
+--------+--------+--------+--------+--------+--------+--------+--------+
| Byte 0 | Byte 1 | Byte 2 | Byte 3 | Byte 4 | Byte 5 | Byte 6 | Byte 7 |
|       DID (Device ID, 4 байти, big-endian)        |   0    |   0    |   0    | 0xFF   |
+--------+--------+--------+--------+--------+--------+--------+--------+
| Byte 8 | Byte 9 |Byte 10 |Byte 11 |Byte 12 |Byte 13 |Byte 14 |Byte 15 |
|   0    |   0    | PANIC_FLAG_BIT |PANIC_TTL|   0    |   0    |CTR_HI  |CTR_LO  |
+--------+--------+--------+--------+--------+--------+--------+--------+
```

- Byte 7 = `0xFF` → код паніки (максимальна акустична подія)
- Byte 10 = `PANIC_FLAG_BIT` (0x80) → **[FW.29]** однозначний disambiguation panic vs saturated acoustic
- Byte 11 = `PANIC_TTL` (= 5, збільшений TTL для досягнення Queen через більше стрибків)
- Bytes 12-13 = `0x00` — panic НЕ несе firmware-версію (код `panic_payload[]` присвоює лише [0-3]/[7]/[10]/[11]/[14-15], решта zero-init; backend читає firmware_id = 0 для panic-кадрів)
- Bytes 14-15 = **[SEC.10]** `panic_frame_counter` BE (uint16, monotonic + saturating @ 0xFFFF)

**[SEC.10] Frame Counter anti-replay для panic packets (2026-05-03):**

Сторожовий пес панічного каналу до приходу повного FW.2 CCM. Counter інкрементується перед кожним `Trigger_Emergency_LoRa_TX`, упаковується BE у вільні PAD-байти (14..15), персистується у packed `RTC_BKP_DR0[31:16]` поряд з `acoustic_events[7:0]` — **без використання нових RTC слотів**. Cold-boot resync через HRNG (range 0x0001..0xFFFF) уникає колізії з ще-не-протухлими replay-ключами `ReplayNonce` (TTL 25 год, SEC.39) попереднього втілення (probability ≈ 1/65536). На брауноуті `HAL_PWR_PVDCallback` (ARCH.21) теж зберігає packed DR0.

**Backend-сторона:** `TelemetryUnpackerService` детектує panic через `status_byte & PANIC_FLAG_BIT`, читає counter з `pad_data[2..3].unpack1("n")`, виконує атомарну unique-вставку в Postgres (`ReplayNonce.claim!`, scope `panic`, digest `{hex_did}:{counter}`, TTL 25 годин; ⚖️ [SEC.39](00_07_Action_Plan_Tracker) 2026-10-24 — доти `Rails.cache.write(unless_exist:)` на Solid Cache, що не є SET NX). Збій сховища — raise у чанковий `rescue`: гучна втрата кадру в лозі, НЕ «повтор» і не метрика нижче. При replay → log warning + Prometheus metric `silkennet_panic_replay_rejected_total` increment (мітка `attested`, §2.2) + early return (TelemetryLog не створюється, AlertDispatchService не викликається). Counter==0 (legacy firmware без SEC.10) пропускає перевірку — rate-limit на AlertDispatchService рівні залишається активним. ⊕ **З HW.30 (2026-09-29) не-повторений panic-кадр алерту не піднімає:** писача PANIC_FLAG у Солдата немає, тож такий кадр — аномалія прошивки чи підробка, і `AlertDispatchService` пише лише warn-лог; nonce-сторожа лишилась tripwire'ом (`sn-alert-panic-replay`, лише за підписаним батчем — §2.2).

**Не закриває повністю SEC.10:** counter не криптографічно прив'язаний до payload (немає MIC). Bit-flip атака на encrypted byte 10 може створити фальшивий panic flag, але новий counter буде передбачуваний (sequence) → backend-nonce (атомарна unique-вставка, SEC.39) зловить повторення; injection unique-counter packet з валідним AES-блоком майже неможливий (атакеру треба знати кластерний LoRa-ключ AES-128 — тоді він уже виграв партію). Повний захист — FW.2 CCM з MIC, ця імплементація — мінімальний life-safety fix до того.

**Шифрування (однаковий алгоритм для обох типів пакетів):**
```c
HAL_CRYP_Encrypt(&hcryp, (uint32_t*)lora_payload,   4, (uint32_t*)encrypted_payload, 1000);
HAL_CRYP_Encrypt(&hcryp, (uint32_t*)panic_payload,   4, (uint32_t*)encrypted_panic,   1000);
```
- Вхід: 4 слова × 32 біти = 16 байт відкритого тексту
- Вихід: 16 байт зашифрованого тексту (1 AES-блок)
- Таймаут: 1000 мс (апаратний модуль зазвичай завершує за < 1 мкс)

---

### 2.2 Queen → Rails: CoAP Batch Uplink (AES-256-CBC + L1 QATT підпис)

**Режим:** AES-256-CBC · **Дві форми payload** (📐 wire-дім, firmware-дзеркало розкладки: `firmware/common/queen_attest.h`):

```
Legacy (L0):    [IV:16][Encrypted Data: N×16]                  довжина % 16 == 0
Підписаний (L1, v2 — [ARCH.54]):
                [ver:1=0x02][queen_unix_ts:4 BE][flush_seq:4 BE]
                [health:8][IV:16][Encrypted Data: N×16][sig:64] довжина % 16 == 1
```

> **[ARCH.54] Health-блок (8 Б, ПІДПИСАНИЙ разом з батчем)** — пульс Королеви: `[uptime_min:u24 BE][cifo_fill][lora_rx_drops][coap_fail][csq][flags]` (бітова розкладка — One-Home `firmware/common/queen_attest.h`; споживач — `UnpackTelemetryWorker#enqueue_envelope_health` → `GatewayTelemetryWorker`). Байт `flags` **не однорідний**: молодші чотири біти — прапорці ери/дропів, bit4 заброньовано під `QATT_HFLAG_CANARY` [SEC.21], а старші три несуть **reset-cause** [FW.59] — коди, порядок декоду й обидві оголошені стелі живуть у [`03_02 §7.1`](03_02_Queen_Gateway_Firmware). Замінив DID=0-псевдодерево у батчі (те брехало полями і ламало CCM-stride — [`03_02 §7`](03_02_Queen_Gateway_Firmware)); masking-attack закритий конструкцією — health без валідного Ed25519 не існує. **ct = 0 легальний** (empty-flush heartbeat: пульс за тихої години, unpack скипається під конвертом). v1 (0x01, residue 9, `SLKN-QATT1`) **вилучено повністю** — флоту в полі нема, redefine дешевший за дуал-версію.

**L1 Queen-attestation** (рунг драбини довіри — канон [`05_02`](05_02_Proof_of_Growth_Pipeline) «Trust-origin ladder»): Королева підписує батч **Ed25519** (software, Monocypher; сім'я `EDSK` у Protected Flash — §3.1). Encrypt-then-sign: бекенд (`UnpackTelemetryWorker`) верифікує підпис проти зареєстрованого при provisioning `HardwareKey.ed25519_public_key_hex` **ДО** decrypt — жодних padding-оракулів.

- **Повідомлення підпису:** `"SLKN-QATT2" ‖ uid_len:1 ‖ uid ‖ <payload без хвостового sig>` — доменний тег проти cross-protocol reuse (bump разом із форматом — старі вектори не колізують); UID (з CoAP URI-Path) вшито у підпис → батч однієї Королеви не сплайснути в URI іншої.
- **Розрізнення форм** — residue довжини (legacy ≡ 0, підписаний ≡ 1 mod 16): детерміністичне, без magic-вгадування проти випадкового IV. Сім'я не прошита → Queen шле legacy = pre-QATT плата живе без змін (але й без пульсу — heartbeat існує лише attested).
- **Anti-replay:** SHA256(sig) як nonce (⊕ [SEC.43, 2026-10-11] чесний лише за СТРОГОЇ перевірки підпису S < L: ref10 гема `ed25519` приймав мутацію S + L, тобто свіжий nonce для того самого підпису, — строгість у `Ed25519Crypto::SigningService.verify`, [`00_07`](00_07_Action_Plan_Tracker) SEC.43) — **двофазний інтент-маркер (патерн ARCH.45)**: claim `SET NX <sidekiq-jid>` ДО unpack → finalize `"done"` ПІСЛЯ успішного unpack (Redis; фолбек у Postgres `ReplayNonce` дзеркальний в обох фазах — патерн M2M/S6.1; ⚖️ SEC.39: збій і Postgres на claim → Sidekiq-ретрай, на finalize після успіху — лише лог, бо ретрай дав би подвійний unpack; TTL — `UnpackTelemetryWorker::QATT_NONCE_TTL`). Crash-retry (той самий jid) = **resume**, не replay: однофазний nonce спалювався б на краші unpack'а і губив атестований батч назавжди — Королева звільняє CIFO по ACK 2.04 на enqueue ([`03_02 §4`](03_02_Queen_Gateway_Firmware)), єдина копія = Sidekiq-джоб; чужий jid / `"done"` / легасі `"1"` → reject `attest_replay`. Бонус: Redis timeout-after-effect на claim теж лікується owner-token'ом (retry впізнає свій запис). `ts`/`seq` (`flush_seq` лічить конверти, а не флаші) — observability + майбутній high-water (Queen без RTC, [`03_02 §5а`](03_02_Queen_Gateway_Firmware) — `ts=0` легітимний); ⊕ [ARCH.109, 2026-12-24] `ts` судить і живість: ненульовий і давніший за строк nonce мінус доба її не доводить (`UnpackTelemetryWorker::QATT_PROOF_MAX_AGE`).
- **Конверт атестованого батча зберігається** (⚖️ [FW.66 (Б) · S8b, ратифіковано 2026-10-11](05_02_Proof_of_Growth_Pipeline)): `qatt_envelopes` (ключ — sha256 байтів, CHECK тримає ідентичність; знімок ключа, що перевірив) записується ДО розпакування, ідемпотентно для ретраю; рядки батча несуть `qatt_envelope_sha256`, лист Меркла v2 — теж, а lineage-бандл аудитора — самі конверти з підписом, який офлайн-верифікатор перевіряє OpenSSL (строго S < L). Heartbeat і неатестовані конверти не зберігаються. Реєстрація й ротація Ed25519-ключа Королеви пишуться в ланцюг AuditLog організації (`HardwareKey#register_attestation_key!`); під L1-якорем дата стоїть для КОЖНОЇ організації — `leaf0` запечатує голови всіх ланцюгів, а бандл несе шлях від голови своєї (ARCH.122 ⚖️ 2026-10-24). ⚠️ Публічний IPFS-артефакт архіву конвертів НЕ несе (⚖️ делеговано й ратифіковано 2026-10-11): публікація незворотна, а підписаний заголовок не редагується й видає стан детектора спуфінгу.
- **Anti-replay residuals (свідомі):** replay після TTL-вікна (строго кращий за L0 «replay будь-коли»; ⊕ S8b: для атестованого батча з даними — закрито назавжди, бо свіжий claim на ВЖЕ РОЗПАКОВАНОМУ конверті відкидається як повтор — позначку `qatt_envelopes.unpacked_at` воркер ставить, коли з батча закомічено хоч один рядок, і до nonce-фіналізації, тож вона переживає втрату Redis; записаний, але нерозпакований конверт (і той, з якого не лягло жодного рядка) дотискається, бо так само виглядає ретрай після втрати nonce, а батч Королева вже звільнила; лишається для heartbeat, бо його не зберігають, — ⊕ [ARCH.109, 2026-12-24] але живості такий повтор уже не рухає: його видає старий підписаний час, крім heartbeat-а з `ts = 0`). ⊕ [ARCH.45, 2026-12-24] Збій бази всередині батча розпакувальник тепер піднімає ([`04_02`](04_02_Business_Logic_and_Services), його картка), тож nonce лишається за джобою і батч дотискає ретрай — доти чанк ковтав помилку, і nonce ставав `done` над кадрами, що не лягли · resume після часткового unpack подвоює префікс чанків лише в НЕПІДПИСАНОГО батча ECB-ери: його рядки конверта не називають, тож він лягає з початку (разова інфляція замість безповоротної втрати; CCM-flip самоусуває через FC-dedup). ⊕ [ARCH.59, 2026-12-25] Атестований ECB-батч після жорсткої зупинки Sidekiq (`:timeout:`) дотискає лише записи, чиїх рядків цього конверта ще немає · DeadSet після `retry: 3` — стеля Sidekiq OSS (ручний retry з UI зберігає jid → resume дотискає батч у межах TTL) · SIGKILL між claim/finalize та split-store вікно (Redis-flap між фазами) — вузькі, на порядки вужчі за закритий crash-window · зрізана копія, що обганяє конверт (CCM-ера; потрібен хтось на шляху датаграми): без заголовка й підпису батч іде як L0 і кладе рядки першим, а справжній конверт далі весь дубль — рядки лишаються з `gateway_attested = false` і без хеша в листі v2 (поля листа після запису не міняє ніхто). `last_attested_at` при цьому свіжий, тож attest-lapse мовчить; слід — `sn-alert-ccm-fc-replay`. Закриває лише обовʼязковий L1, тобто відмова непідписаному батчу Королеви з зареєстрованим ключем ([`00_07`](00_07_Action_Plan_Tracker) ARCH.54). ⚠️ Того самого роду, але НЕ ухвалені (знайдено 2026-10-05): mesh-естафета ECB-ери (сусід пересилає чужий кадр зі зменшеним TTL у пізнішому флаші) і повторний флаш Королеви, коли жоден CoAP-ретрай не дістав 2.xx (FW.51), — кожен такий дубль нараховує бали вдруге й крокує ланцюг DCI ([`03_04 §7.3`](03_04_mruby_Lorenz_Attractor)); у полі ECB-ери не буде (фліп FW.2 стоїть у 🚦 «Перед польовим деплоєм»), тож ціна поки що — стендові дані. ⊕ 2026-12-24: недоставлений флаш повторюється за паузою 1…16 хв, а не через годину ([`03_02 §2`](03_02_Queen_Gateway_Firmware)), тож у кластері, що не набирає 45 дерев (стенд, малий пілот), доба без відповіді сервера дає до 89 таких дублів замість 22 (прогін коду, 20 дерев).
- **Невалідний підпис** → drop + `attest_bad_signature` метрика (warning-правило `sn-alert-qatt-bad-signature`, спільне з `attest_bad_stored_key` — пошкодженим зареєстрованим ключем; не P0, бо датаграму на порт інтейку кладе будь-хто, хто знає UID); **підписаний без зареєстрованого pubkey** → обробка як L0 + `attest_no_pubkey` (суворість нічого не дає, поки L0 приймається).
- **P0 — лише за підписом** [ARCH.109, 2026-12-24]: та сама підстава ділить і лічильники відхилених кадрів. `silkennet_telemetry_fraud_detected_total`, `silkennet_telemetry_ccm_mic_fail_total` і `silkennet_panic_replay_rejected_total` несуть мітку `attested`; усі три P0 (`sn-alert-fraud-detected` · `sn-alert-ccm-mic-fail` · `sn-alert-panic-replay`) читають лише `true`, непідписане — warning `sn-alert-unattested-rejects`. Інакше чергового будять 48 випадкових байтів під відомим UID, а перехоплений батч — один перевернутий біт: у CCM-ері він ламає MIC, у ECB-ері робить звичайний кадр «панікою» (байт статусу першого запису — під останнім байтом IV), і далі досить повторювати. Без доказу джерела (підпис або закомічений рядок) немає й рядка в живій стрічці організації. **Ціна:** Королева без зареєстрованого ключа підпису P0 не будить.
- **Загроза-модель чесно:** L1 доводить gateway-origin (захист від backend-compromise/injection), **не** operator-fraud — то L2 (драбина у [`05_02`](05_02_Proof_of_Growth_Pipeline)).

```
+------------------+------------------+------------------+-----+------------------+
|   IV (16 bytes)  | Encrypted Block 1| Encrypted Block 2| ... | Encrypted Block N|
|  (HRNG-generated)|  (AES-256-CBC)   |  (AES-256-CBC)   |     |  (AES-256-CBC)   |
+------------------+------------------+------------------+-----+------------------+
```

> **[FW.2] CCM-ера батча (INERT за гейтами):** після фліпа записи стають **31-байтними** (air+1, rev2.2) (розкладка — 📐 §2.1 cross-ref для backend, One-Home; пакує `Cifo_Pack_Batch`, `firmware/queen/cifo_cache.h`) — Королева НЕ розшифровує (сліпий кур'єр, §2.1), MIC верифікує Rails per-DID; один stride на весь батч. Queen-health DID=0 у CCM-батч не пакується (фліп-гейт — [`00_07`](00_07_Action_Plan_Tracker) FW.2). CBC-конверт + L1 QATT-підпис поверх — незмінні. **Еру батча судить не лише прапорець** (він один на всі кластери), а й підписаний біт ери в заголовку: розбіжність в обидва боки — виняток до розпакування, батч чекає в повторах (`UplinkRetryPolicy`, далі DeadSet) і лягає, щойно прапорець збігся, — тож ні вікно фліпу, ні його відкат, ні прапорець, загублений у деплої, не читають батчів чужою розкладкою. Доки ери не збіглись, рядків (і пожеж) немає ні від кого, а Королеви на вигляд здорові — підпис вони довели, — тож кожна спроба лічиться міткою `wire_era_mismatch`, і P0 `sn-alert-wire-era-mismatch` дзвонить одразу. Непідписаному батчу біта вірити не можна; там ECB-розбір відкидає запис, чий внутрішній DID не дорівнює DID запису.

**Кожен "Encrypted Block" містить один або кілька 21-байтних записів телеметрії** (вирівняних padding нулями до кратного 16; розкладка запису — [`03_01 §8`](03_01_Firmware_Lifecycle_and_DMA) One-Home):

```
21-byte Telemetry Record (Queen→Rails, у батчі перед AES-256-CBC):
+--------+--------+--------+--------+--------+-----------------------------------+
| DID[0] | DID[1] | DID[2] | DID[3] |  RSSI  |   16-байтний payload (відкритий)  |
+--------+--------+--------+--------+--------+-----------------------------------+
  bytes 0..3 : DID (Device ID, big-endian)
  byte 4     : RSSI (Queen додає при LoRa-RX — Soldier його НЕ передає)
  bytes 5..20: розшифрований 16-байтний payload — ECB-шар зняла Королева, непрозорий
               він лише в CCM-ері (розкладка = normal-telemetry діаграма §2.1
               вище + 03_01 §8 One-Home; поля UID/BioStat/Hash
               з попередньої чорнетки в коді НЕ існують)
```

**CoAP URI:** `PUT /telemetry/batch/<QUEEN_UID>` (queen_uid читається з Flash — Flash-provisioned або `"UNPROV-{HEX}"` через STM32 HW UID)

**Передача:** зашифрований буфер стає payload сирого CoAP PDU, який будує сама Королева (`firmware/queen/coap_pdu.h`); PDU сирими байтами іде в модем через `AT+CASEND` — модем лише труба (FW.56, [`03_02 §4`](03_02_Queen_Gateway_Firmware)).

---

### 2.2а Queen → Rails: Device-Event L1 Uplink (Ed25519, окремий канал) [SEC.21]

**Навіщо окремий канал.** Рідкісні security-події з вузла (canary-trip = спрацював `__stack_chk_fail`) НЕ є станом і не влазять у телеметрію. Живуть двома шарами (`firmware/common/device_event.h`):

- **Шар 1 (Soldier→Queen, LoRa):** 16B ECB-кадр `0x57` на cluster-ключі — та сама транзишн-довіра, що `0x55/0x56` (control-plane, Королева читає сама). Розкладка: `[0]=0x57 [1..4]=DID [5]=code [6..9]=arg [10]=0x45 'E' [11]=TTL [12..13]=seq [14..15]=vcap`. Солдат шле 3× (LoRa-lossy), по одному на пробудження і першим кадром — услід за hello чи телеметрією він загинув би під відповіддю Королеви ([`03_01 §1.8`](03_01_Firmware_Lifecycle_and_DMA)); залишок пострілів живе в DR0 ([`03_01 §2`](03_01_Firmware_Lifecycle_and_DMA)), тож скид між ними — а пробудження зі Standby теж скид — лічби не починає заново, і `seq` каже, котрий це з трьох.
- **Шар 2 (Queen→Rails, CoAP `device/event/<uid>`):** Королева ДЕКРИПТУЄ кадр (щоб упізнати маркер), витягує cleartext-поля і форвардить під **ВЛАСНИМ Ed25519-підписом** — рунг **L1** драбини довіри ([`05_02` — Trust-origin ladder](05_02_Proof_of_Growth_Pipeline)):

```
[ver:1=0x01][queen_unix_ts:4 BE][count:1][records:count×7][sig:64]
record = [did:4 BE][code:1][soldier_seq:2 BE]
підпис Ed25519(EDSK) над:  "SLKN-QEVT1" ‖ uid_len:1 ‖ uid ‖ <body без sig>
```

**Чому L1, а не blind-forward сирого ct.** Rails per-Tree LoRa-ключа (KEYL) не має **у жодній ері** для цього шляху: ECB-ера — Королева знімає LoRa-шар сама (Rails бачить лише CBC-батч); CCM-ера — `0x57` = control-plane cluster **KEYB**, якого Rails не має. Blind-forward + Rails-decrypt дав би key-mismatch → канарка мертва **fail-open**. Королева ж уже тримає plaintext — форвардимо його. **Per-event device-підпис фізично неможливий** (64B у 16B кадр — [`05_02` — Trust-origin ladder](05_02_Proof_of_Growth_Pipeline)) → L1 Queen-attest = правильний рівень **назавжди**, L2-Merkle його не торкнеться.

**Домен-тег `SLKN-QEVT1`** (окремий від `SLKN-QATT2`) — canary-підпис не сплайснути в телеметрію-verify і навпаки (cross-protocol reuse guard, той самий інваріант, що QATT). **Механізм спільний з §2.2:** той самий EDSK (`ed25519_secret`), той самий `Ed25519Crypto::SigningService.verify` проти того самого `HardwareKey.ed25519_public_key_hex`-реєстру, той самий `ed25519_ready`-гейт (без EDSK L1 неможливий — canary чекає провіжинингу, не бреше L0). Споживач — `DeviceEventWorker` ([`04_02`](04_02_Business_Logic_and_Services)): verify → SHA256(sig)-nonce (anti-replay — Королевин sig монотонний, на відміну від Солдатового seq, який у кожного спрацювання той самий 1..3; ключ живе обрій служби вузла, бо підпис строку не має, а підписаний час тут не суддя: конверт їде до poll-а, і на першому флаші після ребуту `ts = 0` законний. Для самого такого конверта ключ живе лише добу з лишком (`DeviceEventWorker::CLOCKLESS_NONCE_TTL`): свіжого в ньому немає нічого, тож дві справжні канарки рівні байт у байт, і довгий ключ ховав би другу. Стелі: перехоплений конверт із `ts = 0` за цим строком піднімає тривогу знову, щойно попередню закрито; дві справжні канарки без часу в межах строку читаються однією) → per-record `EwsAlert(firmware_canary_trip)`. **Trust L1-observational: НІКОЛИ не money-path** (до зрізу W2 slash-виключення дзеркалили `firmware_fault`). Відмова не мовчить: Королева стирає подію за 2.04, тож відкинутий конверт лишається в лозі цілим, а мітку `device_event_rejected` читає `sn-alert-qatt-bad-signature` (§2.2). Best-effort доставка (окремий PUT без retry — Солдат повторює постріл ×3); опційний C-доповнювач (`QATT_HFLAG_CANARY` health-flag як гарантований кластер-early-warning) — YAGNI-резерв ([`00_07`](00_07_Action_Plan_Tracker) SEC.21).

---

### 2.3 Rails → Queen: CoAP Command Downlink (AES-256-CBC)

**Режим:** AES-256-CBC + HMAC-SHA256-128 (encrypt-then-MAC) · **Структура:** `[IV:16][Encrypted Command Data][Tag:16]`

```
+------------------+-----------------------------------------------+------------------+
|   IV (16 bytes)  |     Encrypted Command Payload (N×16 bytes)    |  Tag (16 bytes)  |
|  (from Backend)  |          (AES-256-CBC decryption)             | (reply MAC)      |
+------------------+-----------------------------------------------+------------------+
```

Тег — перші 16 Б `HMAC-SHA256(K_rmac, "silken-reply-v1\n" m_hex "\n" ‖ IV ‖ CT)`, `K_rmac = HMAC-SHA256(KEYC, "silken-reply-mac-v1")`, `m_hex` — тег запиту, на який це відповідь; Королева звіряє його до розшифрування (⚖️ [`00_07` FW.60](00_07_Action_Plan_Tracker), 2026-10-09; присуд, ціна й найслабша ланка — врізка [FW.60] у [`03_02 §4а`](03_02_Queen_Gateway_Firmware)).

**Дешифровані дані** — конверт часу `[0x9C][unix_ts:4 BE]`, а в ньому один inner: порожньо (лише час) · `CMD:` · OTA `0x99`/`0x9B` · OTA-hint `0x9F` · адресна команда `0x9E` (§2.5). Формати `CMD:` і OTA-чанка:

**Актуаторна команда (CMD):**
```
CMD:<ACTION>:<DURATION>:<ACTUATOR_ID>:<IDEMPOTENCY_TOKEN>
Приклад: CMD:OPEN_VALVE:60:42:a1b2c3d4-e5f6-7890-abcd-ef1234567890
```
Токен — ОСТАННЄ поле; `ACTION` двокрапок не несе (Rails `ALLOWED_PAYLOAD_FORMAT`), Королева ключує на останній `:` (`firmware/queen/cmd_token.h`) — парсинг і словник дій = [`03_02 §6`](03_02_Queen_Gateway_Firmware).

**OTA Downlink (0x99 маркер):**
```
+--------+--------+--------+--------+--------+--------+--------+-----------+--------+
|  0x99  |ChunkIdx|ChunkIdx|TotalCh |TotalCh |  Len   |  Len   | Bytecode  |  CRC   |
| (OTA)  |  [MSB] |  [LSB] |  [MSB] |  [LSB] | [MSB]  | [LSB]  |  payload  |  [2B]  |
+--------+--------+--------+--------+--------+--------+--------+-----------+--------+
(заголовок 7 Б = OTA_COAP_HEADER_SIZE; білдер — OtaPackagerService, pack("Cnnn"))
```

За тілом іде трейлер печатки [FW.23] — 7 сирих 16-байтних блоків `[0x9B]` (6 сегментів Ed25519 + версія) без `len` і CRC16: Королева ретранслює їх буква в букву, цілісність тримає сама печатка; формат — [`03_06 §4`](03_06_Factory_Flashing_and_Key_Provisioning).

---

### 2.4 Queen → Soldier: OTA LoRa Broadcast (AES-128-ECB)

**Режим:** AES-128-ECB · **Розмір:** 16 байт (LoRa-канал, post-ARCH.42) · **Ключ:** cluster control-plane **KEYB** в обох ерах (§3.1 двоключова модель; в ECB-ері на ньому живе й телеметрія — з 2026-09-28). Downlink свідомо БЕЗ MAC/FC — і тому цим шляхом їдуть лише кластерні кадри: адресна `0x9E` з 2026-09-29 ходить тільки CCM сесійним ключем цілі (`0x9D` того ж дня виведено з пʼєзо, HW.30, `0x9A` — 2026-10-10 гілкою (Б), FW.66) (downlink-wire-ревізія §2.5, реалізовано; вона ж зняла гейти (i)(ii) FW.17, §3.8). Кластерні лишаються ECB на KEYB і після неї: маяк `0x9C` повторюваний (Солдат пише `ts ≠ 0` у RTC-календар: уперед — як є, назад — не далі за дрейф від останнього синку, бо повтор без ключа вкорочував би `delta_t` і піднімав бали — врізка [SEC.42] нижче), OTA-image окремо автентифікований Ed25519-печаткою кластера (FW.23, [`03_06 §4`](03_06_Factory_Flashing_and_Key_Provisioning)).

```
+--------+--------+--------+--------+--------+--------+--------+--------+
| Byte 0 | Byte 1 | Byte 2 | Byte 3 | Byte 4 | Byte 5 | Byte 6 |  ...  |
|  0x99  |ChunkIdx|ChunkIdx|TotalCh |TotalCh |Bytecode       ...       |
| (OTA)  |  [MSB] |  [LSB] |  [MSB] |  [LSB] |                        |
+--------+--------+--------+--------+--------+--------+--------+--------+
```

Тими самими 16-байтними блоками за тілом летить трейлер печатки `[0x9B]` (FW.23): APPLY лише після CRC32 → KPUB → `RITE` → Ed25519 → свіжість SEC.20 — [`03_06 §4`](03_06_Factory_Flashing_and_Key_Provisioning).

> ⚖️ **[SEC.42] Повтор маяка часу без ключа вкорочує `delta_t` — founder 2026-10-09, «так» за рекомендацією** (дослівно: «SEC.42 `так` на рекомендацію»; знайдено того ж дня адверсарним ревʼю застосування MAC poll-відповіді — абзац ⊕ [FW.60] у [`03_02 §4а`](03_02_Queen_Gateway_Firmware), механізм звірено кодом). **Дефект:** маяк `0x9C` — кластерний ECB-кадр під KEYB без MAC і FC в обох ерах, і Солдат бере будь-який `ts ≠ 0` у RTC-календар; guard'и `firmware/common/wall_time.h` ловлять лише три випадки — немає попереднього, час назад, стрибок понад тиждень, — а малий зсув назад, менший за проміжок між пробудженнями, пропускають. Свіжий маяк, перехоплений і повторений через `s` секунд, ставить годинник Солдата на `s` назад, і наступне пробудження міряє `delta_t` = справжній проміжок − `s`: вкорочену, але додатну, а `m(delta_t)` (`bio_contract.rb`) дає `delta_t` ≤ `DELTA_T_FAST_S` (600 с) максимум балів. Ключа не треба — лише радіо в досяжності кластера. Сервер цього не бачить: `check_metabolic_divergence!` звіряє кадр лише з самим собою, мітка часу QATT — спостереження, а відро [`E.64`](00_07_Action_Plan_Tracker) — стеля, не перевірка (чесна робоча точка — у 3.65× під нею, нота `Wallet`; присуд E.64 міряв стелю проти витягнутого KEYL, а не проти безключового шляху) [⊕ 2026-12-04: відро E.64 і `Wallet` знято зрізом W1 (⚖️ «П4 — W1», [`01_03 §4`](01_03_Node_Rulings)) — стелі немає зовсім; бали кадру лишаються в листі якоря, тож дефект і ліки нижче чинні]. **Присуд — обидва ліки, бо вони закривають різне:** (а) Солдат приймає крок годинника НАЗАД лише в межах кількох секунд (дрейф LSE — ≈ 2 с на добу), більший ігнорує, а вперед — як зараз: повтор дає лише старі мітки, тобто лише крок назад, тож це закриває безключовий шлях у корені — один guard у прийомі маяка й host-тест на `wall_time.h`; (б) сервер перевіряє правдоподібність `Σ delta_t` кадрів дерева проти реального часу між флашами Королеви (сервер бачить, скільки кадрів приїхало за проміжок) — це ловить і фальсифікатора з KEYL, якого (а) не зупинить. **Відкинуто:** прийняти й задокументувати, доки стоїть відро, — лишає безключовий сплеск до стелі відкритим у кожному кластері. **Ціна:** (а) Солдат, що побіг уперед понад межу, сходиться до UTC повільно, а не стрибком; (б) логіка й стан на дерево на грошовому шляху. **Найслабша ланка виміру:** `DELTA_T_FAST_S` — заглушка до bench recharge-кривої ([`E.63`](00_07_Action_Plan_Tracker)): якщо чесні дерева вже сидять при m = 1, виграшу атакеру немає; і Солдат мусить почути повтор між двома своїми пробудженнями (атакер стріляє у вікно після його TX). **Застосування:** коду ще немає — ноги [`00_07`](00_07_Action_Plan_Tracker) SEC.42 (⊕ (а) застосовано 2026-10-09 — дописка ⚖️ наприкінці врізки). ⊕ **Розвилки, яких присуд не вирішив (адверсар запису, 2026-10-09) — до коду подаються founder-у:** (1) ратифіковане (а) каже «більший — ігнорувати», а його ж ціна — «сходиться до UTC повільно»: з ігноруванням Солдат, що побіг уперед понад межу, не зійдеться ніколи, сходження дає лише клемп (крок назад не більший за межу) — і число межі теж ще не обране; (2) що робить невідповідність (б) — лише алерт, утримання кредиту кадру чи клемп [⊕ 2026-12-19: «утримання кредиту» читати як утримання балів кадру — дописка нижче] — з ціною проти чесної втрати кадрів (у ECB-ері кадр FC не несе, тож загублений кадр теж зменшує `Σ delta_t` приїхалих) і проти SILENCE-1 ([`05_02`](05_02_Proof_of_Growth_Pipeline): утримувати мінт «про всяк випадок» відкинуто); (3) у дріт іде прогріта EMA, а не `delta_t` кожного проміжку (`firmware/soldier/main.c`), тож перевірка (б) мусить це врахувати — з читання коду, не виміряно. ⊕ **Та сама EMA уточнює й сам дефект (адверсар цементації, 2026-10-09; звірено кодом):** «наступне пробудження … максимум балів» сильніше за код — у `m()` іде прогріта EMA `delta_t` (α = 0.2), тож один повтор зсуває її лише на 0.2·`s`, а до максимуму доводить повтор щопроміжку; клас загрози й ліки ті самі, швидкість атаки — нижча.
>
> 📌 **Дописка 2026-10-09 — розвилки (1) і (2) ⚖️ ДЕЛЕГОВАНО** (founder того ж дня доручив машині «делеговану ратифікацію ще відкритих присудів по рекомендації» на §03a/§03b; ратифікований текст вище НЕ переписано). **(1) Клемп, не ігнорування; межа — ШВИДКІСТЬ, не стала:** крок назад — не далі за `2 с + 50 ppm × час від останнього синку`, більший клемпиться до межі. **Підстава** (звірено кодом): стеля атакера в обох формах однакова — Солдат бере ОДИН маяк за пробудження (`break` після прийому, FW.52 ADR), тож вкорочення `delta_t` ≤ межі за пробудження; а відрізняє їх лише чесний Солдат, що побіг уперед, — з ігноруванням він не сходиться ніколи, з клемпом сходиться (⊕ «ніколи» правдиве лише для сталої межі — поправка (д) нижче). Стала в «кілька секунд» ламалась би на рідкому синку: Королева маяка рефлексом не шле (рефлекс — команда · борг · OTA-чанк, `Queen_Reflex_Shots`), тож на каденсі CCM-ери (≈ 1.8 год) Солдат синкається лише зойком `0x56`, а той стоїть на 1440 пробудженнях — ≈ 108 діб, і кварц +20 ppm набігав би ≈ 187 с, тобто клемп у 2 с за маяк розходився б без меж; швидкість і є «дрейф LSE — ≈ 2 с на добу» ратифікованого тексту. 50 ppm — у 2.5× ширше за допуск кварцу поз. 17 (±20 ppm, [`02_01 §3.1`](02_01_Hardware_Architecture_and_BOM)) (⊕ 100 ppm — поправка (б) нижче); підлога 2 с — ціла секунда маяка й латентність ефіру. **Ціна:** годинник, засунутий УПЕРЕД (власником KEYB чи глюком серверного часу, який Королева розносить кластером), сходиться лише зі швидкістю 50 ppm — практично лишається там, і помилка абсолютного часу живе доти, доки VBAT-втрата не скине календар; після (Б) абсолютного часу на пристрої потребує хіба TDMA ([`00_07`](00_07_Action_Plan_Tracker) ARCH.26). Великий крок назад повертати «як є» свідомо НЕ дозволено: він грошей не дає (кадр за ним — сентинел «не виміряно»), але повтор старого маяка щопробудження тоді обнуляв би бали дерева без ключа (⊕ підставу перевернуто — поправка (в) нижче). **Найслабша ланка:** мітка синку — `soldier_unix_ts` у SRAM, тож у Standby до персистенції живого набору ([`00_07`](00_07_Action_Plan_Tracker) FW.54) межа падає до підлоги 2 с, і Солдат, що побіг уперед, сходиться по 2 с за почутий маяк (⊕ спростовано — без мітки межа бере кеп найдовшої тиші, і не лише в Standby, а після будь-якого скиду SRAM: поправка (г) нижче). **(2) (б) — СПОСТЕРЕЖНА:** власний лічильник і лог, без алерту й без грошової дії; дію (алерт · утримання кредиту · клемп) обирає окремий присуд за польовим розподілом. [⊕ 2026-12-19 — ⚖️ founder, «Утримання балів (Recommended)» ([`00_07`](00_07_Action_Plan_Tracker) SEC.42, DOC-T.134): кредиту з W1 немає, тож опція — утримання балів кадру (механізм — FW.66 (Б), [`03_04 §7.3`](03_04_mruby_Lorenz_Attractor)); сам присуд дії — як і раніше, за польовим розподілом.] **Підстава:** атака, чесна втрата кадрів і відкладений морозом TX (`Should_Defer_TX` пропускає TX без інкременту FC, а базу `delta_t` рухає кожне пробудження) зсувають `Σ delta_t` приїхалих кадрів в ОДИН бік — сигнал неоднозначний за побудовою; утримувати мінт «про всяк випадок» відкинуто SILENCE-1 ([`05_02`](05_02_Proof_of_Growth_Pipeline)) (⊕ розтягнуто — поправка (е) нижче), а точна гілка метаболізму вже живе за тим самим принципом «спостережна до калібрування». **Ціна:** фальсифікатор із KEYL мінтить до стелі [`E.64`](00_07_Action_Plan_Tracker), доки строгість не ввімкнено. [⊕ 2026-12-04: мінт і відро E.64 знято зрізом W1 — фальсифікатор із KEYL більше не мінтить; його бали лягають у лист тижневого якоря (⚖️ Б4).] **(3) Уточнення адверсара звірено кодом:** у дріт іде ЯК EMA (вхід балів), ТАК і сирий `delta_t` проміжку — ECB-байти 8..9, CCM-відкритий текст 4..5 (`Pack_CCM_Sensor_Payload`), — тож (б) сумує сирий, а узгодженість EMA з потоком сирих є другою віссю проти фальсифікатора з KEYL, що пише обидва поля незалежно (⊕ лише CCM-ера — поправка (є) нижче). **Застосування (а):** `Silken_Beacon_Clock_Target` у `firmware/common/wall_time.h`, прийом маяка у `firmware/soldier/main.c`, піни `test_sec42_*` (`firmware/test/test_soldier_logic.c`, мутаційно: «будь-який маяк», «ігнорувати» й «межа без дрейфу» — RED); сестра, що теж пише годинник, — `Soldier_Try_Apply_Gossip_Ts` (FW.20-S2, не вживлена) зсуває до 127 с назад, тож вживлення — лише крізь ту саму функцію ([`03_02 §5а`](03_02_Queen_Gateway_Firmware)) (⊕ спростовано — календаря вона не пише зовсім: поправка (ж) нижче). **Застосування (б):** `Telemetry::DeltaTCoverage` і гістограма `silkennet_telemetry_delta_t_coverage_ratio` — механізм і стеля в картці `TelemetryUnpackerService` [`04_02`](04_02_Business_Logic_and_Services); друга вісь (узгодженість EMA з потоком сирих) ляже в CCM-шлях, який перепише (Б) ([`00_07`](00_07_Action_Plan_Tracker) SEC.42) (⊕ застосовано 2026-11-03 — дописка в кінці врізки).
>
> ⊕ **Адверсар застосування (а) (2026-10-09) — вердикт про гроші встояв, а підстави подекуди сказано сильніше, ніж дозволяє код; виправлено кодом і тут, делегованого тексту вище не переписуючи (позначки ⊕ на місці).** ⚖️ **(а) Розв'язку `delta_t` від кроку годинника — ДЕЛЕГОВАНО того ж дня** (форма, якої подання не розглядало; запропонував адверсар): крок календаря за маяком зсуває на той самий крок і базу `delta_t` (`Silken_Beacon_Apply`, `firmware/common/wall_time.h`), тож наступний `delta_t` міряє лише справжній проміжок, і жоден крок годинника — повтор без ключа, похибка Королеви, чесний синк уперед — грошей не торкається; межа (1) відтепер стереже лише абсолютний час (TDMA · `epoch_day`) (⊕ сильніше за код — раунд 2 нижче: база мусила йти за ФАКТИЧНИМ кроком, лишається до секунди на маяк, а межа обмежує крок, не суму). **Підстава:** межа мусила бути водночас тісною для грошей і широкою для чесних вузлів — розв'язка знімає першу вимогу, а заморожування EMA (в) і подовження `delta_t` чесним синком уперед зникають тим самим рухом. **Ціна:** одне додавання в гілці маяка; перший кадр після першого синку тепер виміряний (доти — сентинел за стрибком епохи). **Найслабша ланка:** зсув правильний, лише доки база й календар в одній системі відліку — нечитаний RTC базу не рухає, а що `main.c` пише базу саме з кроку, стереже grep у цілі `soldier` (`firmware/test/Makefile`) (⊕ спростовано раундом 2 — грепа по рядках `main.c` не вистачало; тепер стан рухає функція в заголовку). (б) «Чесний Солдат у межу не впирається» стояло лише на допуску ±20 ppm, а той самий [`02_01 §3.1`](02_01_Hardware_Architecture_and_BOM) називає ще «десятки ppm» тягнення кварцу навантаженням — швидкість піднято до 100 ppm, пін судить +20 ppm допуску й +50 ppm тягнення. ⚠️ І чесний крок назад дає не лише кварц Солдата: маяк несе час Королеви, яку SysTick екстраполює до години між синками з сервером (`Get_Current_Unix_Ts`; ресинк — лише poll після вдалого флашу), а її тактування не вирішене — вимогу поставлено в board-freeze ([`00_07`](00_07_Action_Plan_Tracker) FW.46). (в) Підставу «великий крок назад обнуляв би бали» ПЕРЕВЕРНУТО: сентинел «не виміряно» в EMA не йде, а вхід балів — прогріта EMA, тож повтор великого кроку щопробудження ЗАМОРОЖУВАВ би EMA і бали на доатакованому рівні (осінню ставку — крізь зимове сповільнення) — безключовий грошовий важіль; вердикт «як є не брати» стоїть із сильнішої причини, а з розв'язкою (а) важеля немає за побудовою (⊕ лишається до секунди-двох на маяк — раунди 2–3 нижче). (г) Мітку синку губить не лише Standby, а будь-який скид SRAM (IWDG · пін · брауноут · після OTA), тоді як календар у backup-домені несе дрейф від синку: без мітки межа бере найдовшу тишу — `2 с + 100 ppm × 180 діб`. Клемп відтепер не рахується повним синком: сторож дрейфу далі лічить і попросить маяк. (д) «З ігноруванням не сходиться ніколи» правдиве лише для сталої межі: зі швидкісною межею й міткою, якої ігнор не рухає, Солдат сходиться після тиші ≈ X / (межа − дрейф); клемп усе одно кращий — сходиться швидше за тієї самої стелі. (е) SILENCE-1 судить тишу («тиша — не доказ смерті»), а не утримання мінту за аномалією проміжків: підстава спостережної (б) — те, що сигнал не відрізняє фальсифікатора від чесної втрати й морозу, і принцип «не карати жертву» ([`05_05`](05_05_Slashing_and_Risk_Policy)); у CCM-ері чесну втрату видно з розривів FC, тож неоднозначною лишається морозна половина, а безключового залишку після (а) немає зовсім — (б) стереже лише від фальсифікатора з KEYL (⊕ залишок — до секунди-двох на маяк, а (б) бачить лише того, хто вкорочує й СИРИЙ `delta_t`: раунд 3 нижче). (є) EMA на дроті лише в CCM-кадрі, тож друга вісь (б) — тільки CCM-ери. (ж) Gossip-сестра крізь `Silken_Beacon_Apply` йти не може: та бере крок уперед як є, бо маяка без KEYB не підробити, а gossip-байт (LSB за модулем 256, у CCM — AAD без ключа відправника) підробити можна, і старий кадр декодується зсувом до ±127 с у будь-який бік — тож календаря він не пише зовсім, лише підказка `epoch_day` до синку ([`03_02 §5а`](03_02_Queen_Gateway_Firmware)) (⊕ і підказкою не годиться — раунд 2 (з)). (з) Тести: піни порівнювали з самим макросом, і мутант величини (`FLOOR=8, DIV=50000`) проходив усі — тепер літерали й `test_sec42_constants_pinned`; host-дзеркало прийому маяка писало час як є — тепер кличе ту саму `Silken_Beacon_Apply` (⊕ раунд 2 замінив її на `Silken_Beacon_Commit`). ⚠️ Залишок, якого (а) не закриває за побудовою: перший синк на календарі від 2000-01-01 — повтор у grace-вікні дає хибну добу ECB-деривації (гроші не підтверджено; ця ера в поле не йде) (⊕ не лише grace-вікно — раунд 2 (і)). ⚠️ **Провенанс, сказаний чесно:** розвилки (1)–(2) попередня сесія того ж дня свідомо ПОДАЛА founder-у, а ця ратифікувала їх делеговано, і розв'язку (а) — теж, тим самим комітом, що застосувала; мандат «делегована ратифікація ще відкритих присудів» на грошовий присуд, народжений того ж дня, не поширюється (межа записана в корпусі памʼяті). Тож усі три — делеговані з поданням founder-у на перегляд без ціни: вузлів у полі нуль, кожне з них лише звужує грошовий ризик, а відкат — один коміт. ⚖️ **⊕ Ратифіковано founder 2026-10-09 за рекомендацією:** на подання він відповів, вставивши її дослівно («Рекомендую лишити всі три: клемп кроку назад зі швидкісною межею (2 с + 100 ppm × час від синку); (б) лише спостережна, без алерту й грошової дії; розвʼязка delta_t від кроку годинника») без заперечень — тож три рішення відтепер founder-ські, а форми, підстави, ціни й найслабші ланки — дописка й ⊕ вище.
>
> ⊕ **Адверсар другого раунду (2026-10-09, на фікси першого) — вердикт про гроші на нормальних шляхах встояв (трасовано Фазу 1, гілку маяка, обидва записи бази в DR1, відновлення на старті, холодний старт, перший синк, переповнення uint32), а форма застосування й частина прози — ні; виправлено кодом і тут, текст вище не переписуючи.** (а) Зсув бази був БЕЗУМОВНИЙ, а запис календаря — best-effort без результату: на невдалому чи частковому записі (час ліг, дата — ні) база й календар розходились, і на завмерлому, але читабельному RTC повтор давав `delta_t` = 2 с — максимум балів (досяжність — лише з не-RTC пробудженням, не підтверджено). Лік — `Silken_Beacon_Commit`: ОДНА функція з ops-швом читання й запису календаря, база йде за кроком, ПЕРЕЧИТАНИМ після запису, мітка синку й сторож — лише за записом, що ліг, нечитаний RTC календаря не чіпає; host-тести судять і невдалий, і частковий запис. (б) «Жоден крок грошей не торкається» сильніше за код: календар судиться цілими секундами, а запис починає секунду наново — до секунди на маяк (`m()` — ≈ 1/6600 на секунду; на ≤ 600 с — нуль). (в) Межа обмежує КРОК, не суму: обрізаний крок переякорює мітку, тож повтор щопробудження відводить календар на межу щоразу (≈ 2 с за пробудження) — лікує перший чесний маяк уперед; для TDMA потрібен бюджет суми від останнього повного синку чи автентифікований маяк (нога [`00_07`](00_07_Action_Plan_Tracker) SEC.42). (г) Кеп загубленої мітки (180 діб, тепер виведено з 1440 пробуджень × ≈ 1.8 год ≈ 108 діб із запасом) на reset-циклі IWDG і в Standby, доки FW.54 не персистує мітку, діє КОЖНЕ пробудження: відведення абсолютного часу без ключа — до 1557 с за пробудження (гроші йдуть за фактом); радіо-шляху змусити скид без ключа адверсар не знайшов. (д) Передумови межі, яких підстава не називала: RTC на LSE (образ mini тактує RTC від LSI) і похибка часу Королеви, де крім SysTick є ще затримка зворотного каналу без поправки в `Apply_Server_Time`. (е) Мутант D1 — `if` над записом бази в `main.c` — повертав важіль раунду 1 при всіх зелених гейтах: line-grep на кількох рядках не був носієм; тепер весь стан рухає функція в заголовку, а гейт судить один виклик і відсутність іншого писача. (є) План FW.54 «тишу синку виводити з `soldier_unix_ts`» суперечив правилу «клемп — не синк»: мітка повного синку мусить бути окремою, а cooldown зойку — не коротшим за каденс. (ж) Частка (б) гасла від одного кадру без виміру — фальсифікатор засліплював її сентинелом; тепер рахується по виміряних кадрах. (з) Gossip-сестра «підказкою epoch_day до синку» не годиться й тим: на `local_ts` = 0 вона віддає 0. (⊕ 2026-12-25: функцію знято — викликача вона так і не мала.) (и) «Цикл 26–32 с IWDG» — це скид, де лічильники RAM обнуляються щоразу: сторожі в пробудженнях не правдиві на жодному чинному режимі ([`03_02 §5а`](03_02_Queen_Gateway_Firmware)). (і) Залишок першого синку на календарі від 2000-01-01 тримається не лише grace-вікно, а до першого чесного маяка уперед, і гасить `time_uncertain`, а з ним — серверний захист ARCH.41-B.
>
> ⊕ **Адверсар третього раунду (2026-10-09, на фікси другого) — вердикт про гроші тримається на кожному досяжному шляху з запіненим HAL (≤ 1 с за пробудження, у теорії 2 с — нижче роздільності балів), а носій і проза — ні; виправлено, текст вище не переписуючи.** (а) Гейт пінив написання виклику, а не вміст шва: кешований читач у `soldier_calendar_ops` чи збереження й відновлення бази довкола виклику повертали важіль раунду 1 при зелених гейтах — тепер гейт пінить шов дослівно, рахує писачів бази, терпить пробіли, рахує без рядків-коментарів і забороняє інші RTC-писачі та виклики крізь шов. ⚠️ Ціна відмови вголос: це носій від ВИПАДКОВОЇ регресії, а не межа проти навмисної правки — виклик в іншій функції чи під `#if 0` він не відрізнить; структурний лік (уся RX-гілка маяка — розбір і застосування — у host-тестованому заголовку) лишається кандидатом, не застосованим. (б) Гілка «перечитування після запису віддало 0» помилялась у грошовий бік (база не рухалась, хоч крок назад міг лягти) — тепер вважає, що крок назад ліг, тобто помиляється в бік довшого `delta_t`; на запіненому HAL вона недосяжна, але оживе з природним фіксом RSF. (в) «До секунди на маяк» — до двох, якщо секунда тікнула між читанням і записом, а більше лише на збої RTCCLK під час запису; «мітку рухає запис, що ліг» — точніше «календар у [ціль, ціль + 1]». (г) `HAL_RTC_SetTime` ховає таймаут входу в INIT (його статус перезаписує вихід), тож можливий запис лише дати: гроші йдуть за перечитаним кроком, абсолютний час хибить до наступного синку. (д) Частка (б) бачить лише фальсифікатора, що вкорочує й СИРИЙ `delta_t`: сирий проміжок і бали на дроті пишуться незалежно, а в ECB точна звірка балів пропускається, тож правдоподібний сирий при максимумі балів частку не зрушить — це вісь узгодженості EMA (лише CCM). (е) «`Wall_Seconds_Now` на кремнії віддає 0 до bring-up» хибне за механізмом: на запіненому WL-HAL `HAL_RTC_GetTime/GetDate` завжди `HAL_OK`, тож незатактований RTC дає застиглу НЕНУЛЬОВУ мітку, а `delta_t` = 0 стає сентинелом лише тому, що `DELTA_T_UNKNOWN_S` = 0 — виправлено в гочі `firmware` #8, [`00_07`](00_07_Action_Plan_Tracker) FW.49 і коментарі `Wall_Seconds_Now`. (є) Тести дістали чесний маяк на секунду позаду (скид сторожа — найчастіший чесний синк доти не був пінений), секунду, що минула під час запису, і перевірку наступного `delta_t` на гілці (б).
>
> ⊕ **Адверсар четвертого раунду (2026-10-10, на фікси третього) — гроші тримаються (на жодному шляху з запіненим HAL — понад 2 с за маяк), а носій ловив менше, ніж каже (а) раунду 3; виправлено, текст вище не переписуючи.** Гейт пінив рядок шва, але не ТІЛО його читача: кеш, клемп чи «час не йде назад» у `Wall_Seconds_Now` — сумлінна на вигляд правка — повертали важіль раунду 1 при зелених гейтах; складене присвоєння бази (`+=`, `++`), виклик крізь `->`, `RTC->TR`, `LL_RTC_`, DST-біт `SUB1H` і писач у файлах, що включають `main.c`, проходили зеленими, а «`HAL_RTC_Set*` поза тілом» насправді було лічбою будь-де; хвостовий коментар, Allman-дужка й `!= 0u` давали хибне червоне з оманливим повідомленням. Носій тепер — `tools/firmware/check_sec42_calendar.py` (ціль `soldier`): знімає коментарі й літерали, судить виклик склеєним кодом, пінить тіло читача дослівно, рахує всі писачі бази й DR1 і вимагає в писачі шва обидві половини запису, забороняє інших писачів календаря в `main.c` і двох файлах, що його включають, і друкує очікуване, знайдене й рядки; мутаційно перевірено в обидва боки (кожна хибна правка зі звіту адверсара — RED, кожна коректна з хибного червоного — GREEN). Стелю — текст, не семантика; макрос поза трьома файлами; значення, яке пишуть у DR1; `#if 0` рахується живим — названо в його шапці. Тести дістали дві гілки, яких пін не тримав: запис не ліг, а перечитування гине (6502 с — довше), і крок уперед ліг, а перечитування гине (база стоїть, 6540 с) — мутант без умови `target < before` тепер гине. І (в) раунду 3 сказано сильніше за код: межу перевищить і ядро, що стоїть понад секунду між читанням і записом (довге переривання, налагоджувач), а посилку «запис починає секунду наново» з вендореного HAL не перевірити — межа ≤ 2 с тримається і без неї; коментар `wall_time.h` і [`03_02 §5а`](03_02_Queen_Gateway_Firmware) приведено до цього.
>
> ⊕ **Адверсар п'ятого раунду (2026-10-10, на фікси четвертого) — гроші на шляхах коміту тримаються, а носій ловив менше, ніж кажуть його шапка й ⊕ раунду 4; виправлено, текст вище не переписуючи.** Хибне зелене в грошовому класі: друге визначення читача під `#else` (пінилось лише перше) і запис бази, розбитий по рядках (лічба йшла порядково, а так розбиває clang-format) — тепер визначень читача й писача рівно по одному, а писачі й адреси бази лічаться на склеєному коді й у будь-якій позиції (`return &база`, `memcpy`, масив); макрос-аліас бази, шва чи DR1 заборонено. Писачі DR1 числовим індексом, циклом по DR0..DR19, через `TAMP->BKP1R` чи в файлі mini проходили зеленими, хоча [`03_02 §5а`](03_02_Queen_Gateway_Firmware) обіцяв «ні в `main.c`, ні у файлах, що його включають» — тепер регістр кожного запису backup-регістрів мусить бути літералом `RTC_BKP_DRn`, записи DR1 лічаться у всіх одиницях, а самі одиниці носій знаходить у дереві, а не списком. Доступ `hrtc.Instance->` заборонено нарівні з `RTC->`, і повідомлення тепер каже правду: заборонено й ЧИТАННЯ повз шов, бо читати календар належить через `Wall_Seconds_Now`. `//`-коментар із `\`-переносом продовжується, як у компілятора. Тести вбили три живі мутанти, які суперечили контракту «мітку й сторож рухає запис, що ліг; сторож скидає лише повний синк»: скид сторожа на неперечитаному записі, невдалий запис уперед, прийнятий за «ліг», і повний синк, суджений за перечитаним, а не за ціллю. І (в) раунду 3 у формулюванні раунду 4 ще сильніше за код: втрату дає вся тривалість між читанням ДО запису й перечитуванням ПІСЛЯ нього, а не лише проміжок до запису. ⚠️ **Умова зупинки ([`00_08 §5`](00_08_Execution_Discipline)):** п'ять раундів над текстовим носієм щоразу знаходили нові форми, бо він читає текст, а не семантику, — шостий дав би ще; наступна рамка — структурний лік, названий ⊕ раунду 3 кандидатом (уся RX-гілка маяка — у host-тестованому заголовку, носій звужується до «`main.c` кличе її рівно раз»), а з ним і вікно, яке знайшов цей раунд поза діфом: PVD-рятівник, що спрацює між записом календаря й зсувом бази, кладе в DR1 нескориговану базу, і після скиду `delta_t` коротшає на крок (мікросекундне вікно, EMA гасить; лік — прапорець «застосування триває», з яким рятівник DR1 не пише). Обидва — нога [`00_07`](00_07_Action_Plan_Tracker) SEC.42.
>
> ⊕ **Структурний лік застосовано 2026-10-24 (тріаж [`DOC-T.125`](00_07_Action_Plan_Tracker)) — і вікно PVD закрито прапорцем, але не тим, що названо вище.** RX-гілка маяка цілком — розбір і застосування — `Silken_Beacon_Receive` (`firmware/common/wall_time.h`), спільна для `main.c` і host-тестів; ручну копію розбору в тесті знято (`firmware` #19), а носій про саму гілку пінить один виклик одразу після розшифрування RX — із тим самим кадром, станом і прапорцем — і нуль прямих викликів `Silken_Beacon_Commit`. ⚠️ **«Рятівник DR1 не пише» гірше за вікно, яке лікує:** DR1 протягом циклу пишуть лише Фаза 5 і рятівник, тож між ними там база ПОПЕРЕДНЬОГО пробудження, і пропуск запису поклав би після скиду базу старшу на цілий, уже зарахований інтервал. Тому під прапорцем `soldier_beacon_applying` рятівник пише в DR1 **нуль** (⊕ 2026-11-03: нуль тепер безумовний, прапорець знято — [FW.49] у [`03_01 §6.1`](03_01_Firmware_Lifecycle_and_DMA)) — наявний сентинел «не виміряно» (ARCH.102): кадр після скиду чесно не зараховується (⊕ 2026-11-03: у нинішній STOP2-збірці на тому пробудженні кадру немає зовсім — `soldier_unix_ts` живе в SRAM, тож після скиду летить hello `0x56`, grace ARCH.41-C; у цілі Standby, де `soldier_unix_ts` у живому наборі RTC, кадр летить і несе сентинел; висновок «переплати немає» стоїть в обох), переплати немає, а DR0 і стан Лоренца рятуються як завжди. Відкинуто й маску IRQ рятівника на час коміту (перша редакція цього ліку, знята адверсарним рев'ю до коміту): вікно — увесь init-режим RTC, тобто мілісекунди, а на збої RTCCLK — до таймаутів HAL, і падіння VDD до BOR у ньому лишило б без рятунку все, а не лише базу. Стеля: брауноут посеред коміту коштує балів одного кадру. Мутаційно: рятівник, що пише базу чи пропускає запис, виклик, відірваний від розшифрування чи з чужим буфером, і зайвий писач прапорця червонять носій; прапорець, що не ставиться чи не знімається, і застосування нульового `ts` — host-тест.
>
> ⊕ **Друга вісь (б) застосована 2026-11-03 — узгодженість EMA з потоком сирих, тим самим спостережним присудом (застосування, не новий присуд).** Фільтр EMA винесено в один дім `firmware/common/ema_filter.h` (поведінково нейтрально: його кличуть `main.c` і host-тести; арифметики й пакування DR12 тест більше не копіює, лишився дворядковий HAL-клей — `firmware` #19 [⊕ 2026-12-25: клею немає й у тесті — регістри DR10 і DR12, виклик `EMA_Feed` і вибір входу балів тримають піни цілі `soldier`]); сервер дзеркалить теплу гілку ×100 у `Telemetry::EmaRecurrence` — паритет пінить спек, що читає α із заголовка й golden-таблиці з host-тесту, — і на парах кадрів дерева із суміжним FC пише гістограму `silkennet_telemetry_ema_recurrence_deviation_seconds`: модуль відхилення з міткою боку (`short` — EMA коротша за дозволену, тобто в бік більших балів), а вузол на ненульовому відхиленні називає лог [⊕ 2026-12-24: рівня info — у проді за замовчуванням його немає, вузол знаходять запитом по рядках; картка в [`04_02`](04_02_Business_Logic_and_Services)]; допуск — зрізання дроту до секунди. Як і частка, без алерту й без грошової дії: дію й поріг строгості обирає окремий присуд за польовим розподілом ([`00_07`](00_07_Action_Plan_Tracker) SEC.42). ⚠️ Стеля, оголошена, як того вимагала нога (і доповнена адверсарним рев'ю застосування): суміжність FC виключає втрату й паніку, але не все, що рухає EMA повз кадри — пробудження без кадру (морозне відкладення TX, grace-hello ARCH.41-C, невдала збірка кадру) дають ≈ 0.16·(r − EMA) на кожне, будь-якого знака, при стабільному каденсі — близько нуля [⊕ 2026-12-19: зі зсувом періоду WUT щоциклу (⚖️ 2026-12-19, [`03_01 §1.10`](03_01_Firmware_Lifecycle_and_DMA)) — σ ≈ 17 с, до ≈ ±58 с за J = 180 с; умова для присуду строгості — нога [`00_07`](00_07_Action_Plan_Tracker) SEC.42 (б)]; а скид після PVD-коми давав ЧЕСНОМУ вузлу знак фальсифікатора — рятівник лишав у DR1 базу перерваного пробудження, і фільтр годувала тривалість коми (⊕ закрито того ж дня в джерелі: рятівник пише сентинел, ⚖️ [FW.49] у [`03_01 §6.1`](03_01_Firmware_Lifecycle_and_DMA); лишається крок EMA, загублений скидом до Фази 5, ≈ 0.16·(EMA − r)). Фальсифікатор, що тримає EMA коротшою за сирий, читається мінусом на кожній СУДЖЕНІЙ парі, але суміжність обирає відправник: хто з KEYL крокує FC через один, пар не дає зовсім (вікно повтору приймає будь-який FC вище за top) — тож мовчання цієї осі виправданням вузла не є, і присуд строгості мусить це врахувати. Пари з сентинелом чи сатурацією не судяться (сатурований сирий дав би хибне відхилення: фільтр бере до 7 діб, дріт — u16), як і пари через тишу — попередній кадр шукають лише в межах `Tree::SILENCE_THRESHOLD`. Механізм і повна стеля — картка `TelemetryUnpackerService` у [`04_02`](04_02_Business_Logic_and_Services) і шапка `Telemetry::EmaRecurrence`.

---

### 2.5 Rails → Soldier: адресні команди — downlink-wire-ревізія (⚖️ founder 2026-09-28)

> ⚖️ **ПРИСУД (founder 2026-09-28, ратифіковано за рекомендацією; робочий аркуш із виводами — [`downlink_wire_revision`](protocols/hardware/downlink_wire_revision.md), нога реалізації — [`00_07` — FW.17](00_07_Action_Plan_Tracker)).** Команди, адресовані ОДНОМУ вузлу (`0x9A` пороги Лоренца · `0x9D` аудіо-пороги · `0x9E` ротація ключа), підписує сесійний ключ цього вузла наскрізь від Rails до Солдата; Королева лишається сліпим курʼєром. Кластерні кадри (`0x9C` маяк, `0x99`/`0x9B` OTA з HMAC K_ota (до 2026-10-06; тепер — Ed25519, [`03_06 §4`](03_06_Factory_Flashing_and_Key_Provisioning))) лишаються на KEYB, як у §2.4. ⊕ **2026-09-29 ([`00_07`](00_07_Action_Plan_Tracker) HW.30):** `0x9D` того ж дня виведено разом із пʼєзо — RETIRED у прошивці й Rails лок-степом, байт не перевикористовується; адресних команд цього шляху лишилось дві (`0x9A` · `0x9E`). ⊕ **2026-10-10 ([`00_07`](00_07_Action_Plan_Tracker) FW.66):** так само виведено `0x9A` — гілкою (Б), разом із машинерією FW.8; адресна команда одна — `0x9E`.

| Вісь | Форма |
|---|---|
| Ключ | сесійний KEYL (K_v) цільового вузла — його пише конвеєр і тримає `HardwareKey`, більше ніхто |
| Примітив | AES-128-CCM тим самим двофазним WL-флоу, що аплінк (§2.1): MIC 8 Б, B0 `0x5A` |
| Нонс | `DID(4) ‖ DLFC(4 BE) ‖ 0x01 ‖ 0x00 × 3` — байт напрямку 0x01 розводить простори нонсів downlink і аплінку (у того байти 8–11 = 0) під тим самим K_v |
| Кадр | відкритий `[opcode:1][DID:4][DLFC_lsb:2]` як AAD → CCM-тіло → MIC 8; `0x9E` 17 Б · `0x9A` 23 Б (164.9 · 205.8 мс на SF9/BW125); `0x9D` (20 Б) — RETIRED з HW.30; ⊕ `0x9A` — RETIRED з FW.66 (2026-10-10) |
| Розрізнення з ECB | за довжиною: 16 Б → ECB (маяк, OTA), інша → командний CCM-шлях |
| Анти-повтор | один DLFC на пристрій: u32 у Rails і у Flash-KV Солдата, в ефірі — молодші 16 біт із реконструкцією; приймається лише строго більший |
| Порядок на Солдаті | у RX-вікні — лише звірка MIC; у КЕНОЗИСІ спершу ЕФЕКТ у журнал, потім DLFC (at-least-once — ⚖️ founder 2026-09-29, врізка під таблицею; доти стояло «спершу DLFC») |
| Rails | DLFC присвоюється при ВИДАЧІ команди й живе з нею; повторна видача шле той самий кадр |
| Королева | слот черги 24 Б (⊕ з FW.66 — 18 Б: найбільше тіло живого опкоду — `0x9E`); перевірка лише структури; постріл — коли почутий DID збігся з DID команди |
| Grace ротації | поки ротація не підтверджена, їде лише `0x9E` під ПОПЕРЕДНІМ ключем; решта команд чекає |

**Підстава.** Вкрадена плата підробляє команди лише собі самій, а не кластеру (з KEYB — всьому кластеру); DID-звʼязування дає сам ключ; ключ уже лежить на обох кінцях і більше ніде; примітив KAT-перевірений обабіч. ⊕ Ревізія не залежить від грошового гейта ARCH.8 — той судить airtime АПЛІНКУ, тож `0x9A` (і `0x9D` — до його виведення з HW.30) може ожити з нею й на ECB-аплінку; ратчет лишається привʼязаним до CCM (FW17 без FW2 — `#error`). ⊕ 2026-10-06: `0x9A` не оживе — FW.8 ⚫ (поглинуто гілкою (Б), [`00_07`](00_07_Action_Plan_Tracker) FW.66), опкод знімає реалізація (Б); на адресному CCM-шляху (лише CCM-ера) лишається `0x9E`. ⊕ 2026-10-10: знято обабіч, байт `0x9A` — RETIRED ([`03_01 §4.5а`](03_01_Firmware_Lifecycle_and_DMA)).

**Ціна.** Прошивка обох вузлів (CCM-розшифрування на Солдаті, DLFC у журналі, слот черги 16 → 24 Б і адресний постріл Королеви), DLFC і правило grace у Rails, downlink-вектор KAT обабіч і в самотесті кремнію; ефір Королеви +0…41 мс на команду, uplink-байтів — нуль.

**Найслабша ланка.** CCM на WL-кремнії ще не запускав ніхто, а самотест покриває лише кадр аплінку — downlink-вектор мусить стати окремим (✅ 2026-09-29: downlink-вектори в самотесті — з HW.30 два, `DL1` (`0x9E`) і `DL2` (`0x9A`; ⊕ з FW.66 `DL2` — теж `0x9E`: нульовий ключ, другий DID і край DLFC `0xFFFF` збережено), host-доведено; кремній — RUNBOOK 2.1). Відкат БД Rails відкочує DLFC, і без DR-кроку «підняти DLFC із запасом» ([`06_06`](06_06_Disaster_Recovery_and_Backup)) пристрій мовчки відкидає команди (✅ 2026-09-29: крок і інструмент — [`06_06 §5.8`](06_06_Disaster_Recovery_and_Backup), `rake keys:bump_dlfc`). **Відкинуто:** MAC кластерним KEYB · підпис Ed25519 від Rails · ECB + CRC + DID без MAC — підстави в аркуші §6.

**Реалізація (🤖, ✅ 2026-09-29 — усі чотири ноги; активація й відкриті присуди — [`00_07` — FW.17](00_07_Action_Plan_Tracker)).** Байтовий порядок, якого таблиця не фіксувала: DID і `DLFC_lsb` у заголовку — big-endian, як AAD і нонс аплінку; тіло — байт-у-байт тіло старого каркаса `[маркер][len][body][crc16]` без `len` і CRC, тобто little-endian поля `OtaPackagerService` (`target:u16` · `z_min,z_max,z_opt:s16 + species + ver`). Дім кадру у прошивці — `firmware/common/downlink_ccm.h` (довжини, нонс, AAD, реконструкція DLFC) і `downlink_ccm_open.h` (відкриття двофазним WL-флоу); у Rails — `Cryptography::LoraCcm.encrypt_downlink`. Golden-вектори по одному на опкод — `CCM_KAT_DOWNLINK` (`ccm_kat_vectors.h`); ті самі кадри пінить `lora_ccm_spec.rb`, а самотест кремнію ганяє їх разом із польовою `Dl_Ccm_Open`. Стеля реконструкції названа й пінована (`test_downlink_ccm.c`): розрив понад 65 535 виданих, але не прийнятих команд падає на MIC, і вузол глухне для команд до re-provision. Королева: адресна черга готових кадрів — лише структура, постріл за почутим DID, для одного DID найменший DLFC першим; бюджет і жертву переповнення перераховано під адресність — канон [`03_02 §5б`](03_02_Queen_Gateway_Firmware). Солдат: будь-яка довжина ≠ 16 Б іде на CCM-шлях (`soldier/main.c` секція 1.14; за композитним гейтом `DL_CCM_RX_ENABLED` = FW8 ∨ FW17 — у бойовому білді він 0, і такий кадр гине до декрипту, як і доти) — у вікні лише відкриття сесійним ключем, у КЕНОЗИСІ «зміст → дія → DLFC у Flash-KV `0x12`» (порядок — ⚖️ 2026-09-29, врізка нижче); на 16-байтному ECB-шляху команд більше немає; рукописні копії обробників у тестах знято — тіло `0x9A` судить `Lorenz_Thresholds_From_Wire`. Rails: колонка `hardware_keys.downlink_frame_counter` (останній ВИДАНИЙ); `Downlink::CommandFrame` будує два кадри — `0x9E` ПОПЕРЕДНІМ ключем із DLFC, який `rotate!` видає тією ж транзакцією, що відкриває grace, `0x9A` — поточним, а під grace відмовляє (`HardwareKey#issue_downlink_frame_counter!` — так само); перевидача — той самий кадр; re-provision обнуляє DLFC разом з епохою. Реалізація Rails-ноги знайшла дві речі: push-воркер будував кадр із голої версії, не дивлячись, чи grace ще живий (тепер застарілий job мовчить), а grace без виданого DLFC валив би poll-деривацію кластера — той самий клас, що grace версії 0, і той самий фільтр. ⊕ **2026-10-10 (FW.66):** `0x9A` разом із `Lorenz_Thresholds_From_Wire`, `Downlink::CommandFrame.thresholds` і видачею DLFC `HardwareKey#issue_downlink_frame_counter!` (що під grace відмовляла) знято; `CommandFrame` будує лише `0x9E`.

> ⚖️ **Порядок «ефект ⟷ DLFC» на Солдаті ПЕРЕГЛЯНУТО — founder 2026-09-29, ратифіковано за рекомендацією: ефект першим, DLFC після (at-least-once).** Форма 2026-09-28 велила «спершу запис DLFC у KV, потім застосування», і реалізація спершу так і зробила. Але струм, що зникне між записом DLFC і збереженням ефекту (версія ратчета `0x13` · пороги `0x10/0x11` · DR13/DR14), лишав команду спожитою без ефекту, а Rails перевидає ТОЙ САМИЙ кадр — і Солдат його відкидав, бо DLFC уже не строго більший. Для `0x9E` це grace, що не закривається, доки хтось не видасть нову команду.
>
> **Підстава.** Усі три команди при повторі ідемпотентні: пороги ставляться ті самі, а повторний `0x9E` відсікає `Key_Ratchet_Steps` (ціль уже досягнута) або MIC (ключ уже новий). Тож повтор нешкідливий, а втрата — ні. **Ціна.** У вікні збою команда застосовується двічі тим самим кадром — без наслідків за ідемпотентністю. Буквальна аналогія з `Key_Ratchet_Commit` зникла, а її суть — записати ПЕРШ ніж перемкнути ключ — лишилась усередині самого ратчета. **Найслабша ланка.** Ідемпотентність `0x9A` тримає пара KV-записів `0x10`/`0x11`, і порвана пара падає на дефолти до повторної видачі, яка її лікує. Інших неідемпотентних команд у карті немає, але кожна нова мусить довести ідемпотентність сама, перш ніж стати в цей шлях.
>
> **Реалізація (✅ 2026-09-29, секція 1.14 `soldier/main.c`).** `0x9E` і `0x9A` у `Soldier_Dl_Cmd_Commit` лише виставляють dirty й запамʼятовують DLFC, а записує його `Soldier_Dl_Settle_Dlfc` з гілки УСПІХУ блоків FW.17 (`Key_Ratchet_Commit`) і FW.8 (`Lorenz_Thresholds_Save`). Невдалий запис ефекту чи DLFC лишає `dl_last_dlfc` на місці, тож повтор прийметься. ⊕ HW.30 (того ж дня): `0x9D` разом із його записом DR13/DR14 виведено, тож «усі три команди» підстави вище — сьогодні дві (`0x9E` · `0x9A`), а DR13/DR14 вільні. ⊕ FW.66 (2026-10-10): `0x9A` з блоком FW.8 і парою KV `0x10/0x11` знято, тож команда одна — `0x9E`, і найслабша ланка підстави (порвана пара `0x10`/`0x11`) втратила предмет; правило «нова команда доводить ідемпотентність сама» лишається.

## 🔑 3. Управління Ключами (Key Management)

### 3.1 Джерело AES-Ключа при Старті

> ✅ **Post-FW.1 status (2026-05-02) + ARCH.42 update (2026-05-23):** Hardcoded ідентичний ключ **видалено**. Кожен Soldier отримує **унікальний** per-device LoRa AES-128 ключ (16 байт), а Queen додатково отримує AES-256 CoAP ключ (32 байти) — обидва через HKDF-SHA256 деривацію з `PROVISIONING_MASTER_KEY` під час factory provisioning. Ключ зберігається у **Protected Flash Sector** (`FLASH_KEY_ADDR`, RDP Level 1/2-захищений) і завантажується у RAM функцією `Load_AES_Key()` при boot. Деталі деривації — 03_06 §2 HKDF Key Derivation Protocol Design; backend mirror — `HardwareKey#aes_key_hex` (AR Encryption non-deterministic, conditional length: 32 hex для Tree LoRa, 64 hex для Gateway CoAP).

**Двоключова модель LoRa (✅ FW.2 гейт (в), founder 2026-07-03; 📐 дім моделі).** LoRa-шар CCM-ери має ДВА ключі з розділеними осями використання — session (телеметрія, panic і адресна команда `0x9E`, per-device) та cluster control-plane (broadcast-структурний, per-cluster):

| Параметр | Session KEYL (Tree) | Control-plane KEYB (Tree RX + Queen) | CoAP-ключ (Queen only) |
|----------|---------------------|--------------------------------------|------------------------|
| **Носій wire** | телеметрія + panic (30B CCM uplink rev2.2) + з 2026-09-29 адресна команда `0x9E` (downlink CCM, §2.5; `0x9A` RETIRED — FW.66, `0x9D` виведено — HW.30) | кластерний downlink-broadcast (`0x99/0x9B/0x9C`) + uplink-запити `0x55/0x56/0x57` (16B ECB) | CoAP batch/downlink (AES-256-CBC) |
| **Тип зберігання** | Protected Flash стор. 124, magic `"KEYL"` = `0x4B45594C` | Tree: стор. 125, magic `"KEYB"` = `0x4B455942` (`FLASH_BCAST_KEY_ADDR` = `FLASH_OTA_KEY_ADDR`+40 — за KPUB-блоком, dw-align); **Queen: її KEYL-слот несе KEYB-значення** (єдиний LoRa-ключ Королеви) | Protected Flash (окремий slot), magic `"KEYC"` = `0x4B455943` |
| **Розмір** | **128 біт (16 байт)** — ARCH.42 | 128 біт (16 байт) | 256 біт (32 байти) |
| **Захист** | RDP Level 1/2 — див. §3.3 | Те саме | Те саме |
| **Ротація** | Hash-Ratchet §3.8 (ротує ЛИШЕ session; активація gated) — [`00_07` — FW.17](00_07_Action_Plan_Tracker) | **re-provision only** (як і KPUB тієї ж сторінки 125; Dual-Key Grace незастосовний — grace підтверджується uplink'ом, якого broadcast-ключ не має) | Re-provision (SEC.3) |
| **Унікальність** | **Per-device**: HKDF(`PROVISIONING_MASTER_KEY`, salt=`device_uid`, info=`"silken-aes-128-lora-key"`) | **Per-cluster**: HKDF(master, salt=`"cluster:<id>"`, info=`"silken-aes-128-broadcast-key"`) — `HardwareKeyService.derive_broadcast_key` | HKDF(master, salt=`device_uid`, info=`"silken-aes-256-device-key"`) |
| **Завантаження у RAM** | `Load_AES_Key()` → `aes_key[4]`; у CCM-еру session живе ЛИШЕ в CCM-скоупі (`Silken_Ccm_Run` бере його явно, `MX_CRYP_Init` після нього повертає амбієнт) | `Load_Broadcast_Key()` → `bcast_key[4]` = амбієнтний ECB-ключ обох ер (з 2026-09-28; доти — лише за гейтом `FW2_CCM_ENABLED`); KEYB-слот порожній → fail-open fallback на KEYL (bench-плата до KEYB-ери, прапорець `bcast_key_is_fallback`) | `Load_CoAP_Key()` → `coap_key[8]` (динамічне re-init для CoAP) |

> **ECB-ера (сьогодні, до фліпа):** працює односхемна модель — один ключ на все, кластер на спільному значенні (чесність-блок §Hardcoded вище). **З 2026-09-28 цим спільним значенням є KEYB:** Солдат читає KEYB-слот в обох ерах, і амбієнт `MX_CRYP_Init` = `bcast_key` безумовно, тож ECB-телеметрія, downlink і `0x55`/`0x56` їдуть на тому, чим Королева знімає ECB-шар. Двоключовість (session KEYL у CCM-скоупі) вмикається фліпом `FW2_CCM_ENABLED` разом з усім CCM-трактом.
>
> **Чому так, а не «вузлам — ключ Королеви в KEYL-слот», як велів чесність-блок:** конвеєр такого режиму не має і пише двоключову розкладку в будь-якій ері — дереву HKDF-KEYL і KEYB, Королеві в її KEYL-слот значення KEYB. Бойовий білд брав амбієнтом KEYL, тож пара, провіжнута кроком 1.3 RUNBOOK, не мала звʼязку взагалі: Королева розшифрувала б аплінк сміттям (Rails ECB не декриптить — `payload` приходить від неї відкритим), Солдат так само не прочитав би маяк, OTA і `0x9A`/`0x9E`. Жоден гейт цього не бачив: host-тести `main.c` не включають, а HAL-лейни лише компілюють. **Ціна:** +17 Б `.bss` бойового білда (виміряно `arm-none-eabi-size`, 5824 → 5841; `hal_check_ccm` без змін), а per-device KEYL до фліпу в ефір не виходить — так само, як чесність-блок і казав. **Найслабша ланка:** плата, прошита вручну з одним KEYL і порожнім KEYB-слотом, падає у fallback на KEYL (`bcast_key_is_fallback` = 1) і говорить лише з Королевою, що має той самий KEYL. ⛔ Ратчет без CCM тепер помилка компіляції: в ECB-ері Rails ключа вузла не бачить, тож grace ротації не закрився б ніколи (§3.8).

**Поточний код ініціалізації (`firmware/soldier/main.c` + `firmware/queen/main.c` після ARCH.42):**
```c
// Boot-time RAM-mirror; реальне значення зчитується з Flash у Load_AES_Key()
uint32_t aes_key[4]  = {0};   // 16 bytes — LoRa AES-128 (Soldier + Queen)
#ifdef QUEEN
uint32_t coap_key[8] = {0};   // 32 bytes — CoAP AES-256 (тільки Queen)
#endif

// У main() перед MX_CRYP_Init():
Load_AES_Key();  // слот KEYL → aes_key[4]; порожній — Error_Handler (читач — common/flash_keys.h)
// Queen додатково: Load_CoAP_Key() ("KEYC" → coap_key[8]; м'який fallback — нулі)
// та Load_Ed25519_Seed() ("EDSK" → сім'я голосу L1 QATT, §2.2; відсутня → legacy-батчі).
// Сім'ю розгортає в байти той самий читач, що й K_seed, — старший уперед (FW.30): наївний
// memcpy на LE Cortex-M4 перевернув би слова, і pubkey не зійшовся б із зареєстрованим.
```

> 🚫 **Архітектурний baseline:** "ідентичний на ВСІХ вузлах" — **історична форма §Hardcoded AES Key**, закрита FW.1. Цей блок документа явно зберігає згадку як warning для аудиторів, що інспектують стару прошивку до FW.1. При відсутності magic `"KEYL"` у Flash (raw чіп з фабрики) — `Load_AES_Key()` відмовляє у boot і enter'ить infinite reset loop (захист від випуску партії без provisioning). Цей invariant перевіряється у `firmware/test/test_soldier_logic.c::test_load_key_unprovisioned_flash_error`.

> ⚠️ **Audit-trail (історичний §Hardcoded AES Key):** До FW.1 перші 4 слова ключа збігалися зі стандартним тестовим ключем AES-128 з FIPS-197 (Appendix B). Поточна верифікація — `Security::WeakKeyDetector` (§3.1а нижче) + boot-time HKDF derivation гарантують, що цей вектор більше **не може потрапити** у production. Якщо інженер бачить hardcoded `0xXXXXXXXX` константи у будь-якій робочій копії — це означає, що FW.1 patch був відкочений; **stop and escalate**.

#### 3.1а Boot-time guard: `Security::WeakKeyDetector` (SEC.9 mitigation)

Щоб історична регресія FIPS-197 Appendix B не повторилась тихою підстановкою тест-вектора у `PROVISIONING_MASTER_KEY` під час майбутньої ротації, додано автоматичний детектор слабких master-ключів:

- **Сервіс:** `app/services/security/weak_key_detector.rb` (`Security::WeakKeyDetector.detect(value, hint:)`).
- **Boot-time guard:** `config/initializers/master_key_strength_check.rb` — у `RAILS_ENV=production` (включно з canopy) судить `ENV["PROVISIONING_MASTER_KEY"]` тим самим адаптером, що й станція прошивки (`FactoryFlashing::MasterKeySource::EnvAdapter`: ключ є · детектор мовчить · форма — рівно 64 символи `0-9a-f`), і **raise'ить `SecurityError`** до запуску додатку. Суддя один, бо корінь мусить бути один: станція виводить із нього ключі плат, сервер — печатку OTA, а HKDF бере рядок побайтно.
- **Bypass:** `SILKENNET_SKIP_MASTER_KEY_STRENGTH_CHECK=1` для аварійного rescue-boot (логується гучно, не для рутини).
- **Тест/dev:** перевірка пропускається — `spec/rails_helper.rb` піннить детермінований fixture (`silken-net-test-master-key-32b!!`), який сам по собі позначений у блок-листі.

**Що блокує детектор:**

| Категорія | Приклади |
|----------|---------|
| Публічні тест-вектори AES | FIPS-197 Appendix B / C.1–C.3, NIST SP 800-38A F.5 (AES-256 CTR), RFC 3686 §6 vector #1 |
| Публічні HMAC тест-вектори | RFC 4231 Test Cases 1 / 3 / 6-7 (20×0x0b, 20×0xaa, 131×0xaa), FIPS 198-1 §A.1 |
| Префіксні співпадіння | 32-байтний master, перші 16 байт якого = опубліковане 16-байтне FIPS значення (історична форма BLOCKER-а) |
| Виродженні патерни | all-zero, all-0xFF, single-byte repeat, монотонна послідовність (Δ=±1) |
| Низька ентропія [SEC.9] | короткий повторюваний блок (≤8 байт — напр. `deadbeef`×8) або <4 різних байт-значень (generic-евристика, після всіх точних причин; CSPRNG-ключ ~30 distinct → 0 false positives) |
| Закоротке | непорожнє значення, коротше за 32 байти: такий корінь перебирають офлайн з одного кадру, хоч би яким випадковим він був (остання перевірка — у короткого плейсхолдера причина точніша) |
| Плейсхолдери | `CHANGEME`, `placeholder`, `your-master-…`, `<your-key>`, `TODO`, `secret-here`, сам spec-fixture |

Детектор перевіряє і raw-bytes, і hex-decoded, і base64-decoded інтерпретації — той самий тест-вектор не може непомітно зайти через "інший спосіб набору" (історично у репозиторії одне місце мало raw bytes, інше — hex).

**Як ротувати master-ключ (operator runbook):**

1. Згенерувати: `bundle exec ruby -rsecurerandom -e 'puts SecureRandom.hex(32)'` (або апаратний HRNG).
2. **Локальна перевірка перед записом у vault:**
   ```bash
   # суддя — той самий, що на станції й на буті; chomp знімає лише перенос самого файлу, зайвий пробіл — відмова
   bundle exec ruby -ractive_support/all -e '
     require_relative "app/services/security/weak_key_detector"
     require_relative "app/services/factory_flashing/master_key_source"
     ENV["PROVISIONING_MASTER_KEY"] = STDIN.read.chomp
     FactoryFlashing::MasterKeySource::EnvAdapter.new.fetch_master_key
     puts "OK"
   ' < /path/to/new_key.txt
   ```
3. Записати у Bitwarden / 1Password / Kamal secrets (див. [`06_04`](06_04_Secrets_Checklist)).
4. Re-deploy — initializer перезапустить guard з боку production.

**Сервіс автоматично запускається при кожному production boot — будь-яка ротація, яка пройшла повз runbook, буде заблокована до старту HTTP сервера.** Це й закриває SEC.9 🤖.

### 3.2 Secure Element (ATECC608B) — після ARCH.42

> ⚠️ **SUPERSEDED → §3.7 (SEC.6 RESOLVED 2026-06-07):** SE = **NXP SE050** (true-DePIN «голос дерева» — non-extractable Ed25519), НЕ ATECC608B (реверс рішення 2026-05-23). Нижче (§3.2 + 03_06 §1 Гілка B) лишено як **legacy ATECC provisioning-патерн** — factory-integration механіка **reusable для SE050**, тож не видаляється; чинне рішення, ціна, slot-map, ladder — **§3.7**.

> 🎯 **ARCH.42 Variant B (2026-05-23) — legacy, SUPERSEDED → SE050 (§3.7):** початковий вибір був ATECC608B Microchip (~$0.85/unit @ 10k MOQ) як єдиний SE для (а) LoRa AES-128 ключ у Slot 0, (б) ECC P-256 device identity у Slot 1, (в) device cert у Slot 2, (г) OTA HMAC-SHA256 ключ у Slot 3. AES-128 — апаратний maximum ATECC608B. **Чинне рішення — NXP SE050** (non-extractable Ed25519 «голос дерева», SEC.6 RESOLVED — §3.7) [⊕ ⚖️ 2026-12-09: сімейство SE відкрито, SE05x — кандидат — ⊕ у §3.7]; ATECC slot-провіжининг-патерн нижче лишено як reusable для SE050.

Поточна Гілка A (RDP Level 2 + Protected Flash) залишається активною baseline для pilot/<1000 unit deployments. Гілка B (ATECC608B) активується для mass production > 10k unit та urban deployments — див. 03_06 §1 Гілка B та §3.7.

```
Factory Flashing (поточна Гілка A, TRL 6/7 — pilot ≤ 10k):
  Rails Backend → POST /provisioning/register → {device_uid}
                  (Zero-Trust: aes_key НЕ повертається у відповіді)
  STM32 ← HKDF(PROVISIONING_MASTER_KEY, device_uid, "silken-aes-128-lora-key") → aes_key[4]
  ST-Link/SWD → Flash aes_key до Protected Sector → RDP Level 2 Lock

Цільова Гілка B (post-bench, mass production > 10k) — SE05x, baseline SE051C2:
  ⚠️ SE = ІДЕНТИЧНІСТЬ (Ed25519 attestation, SEC.6), НЕ носій LoRa-ключа:
  SLOT 0 (AES LoRa) пост-SEC.14 у SE НЕ пишеться — ключ лишається у protected Flash.
  Повна послідовність обох гілок — дім 03_06 §1; рядок нижче = legacy ATECC-патерн.
```

---

### 3.3 Апаратний Захист Flash (STM32 RDP — Readout Protection)

Інженери STMicroelectronics вбудували захист ключів безпосередньо в кремній. Механізм **RDP (Readout Protection)** налаштовується не в коді, а в **Option Bytes** — апаратних регістрах конфігурації чіпа, які зберігаються окремо від Flash і оновлюються через STM32CubeProgrammer.

| Рівень | Назва | Захист | Використання |
|--------|-------|--------|-------------|
| **RDP Level 0** | Відкритий (за замовчуванням) | Відсутній — Flash читається через SWD без обмежень | Розробка та налагодження |
| **RDP Level 1** | Захист виробництва | SWD заблоковано для зчитування. При спробі зняти — **чіп апаратно і миттєво стирає всю Flash та SRAM** | Пілотна партія і spare-резерв серії — зворотний (⚖️ врізка «Порядок паління…» нижче, §3.6) |
| **RDP Level 2** | Абсолютний моноліт ("Drifting Ice") | Інтерфейс SWD фізично вимикається всередині кристала **назавжди** (необоротно). C-прошивка замерзає: OTA по радіо міняє лише mruby-контракт (§3.6) | Серійна (продакшн) партія — останнім кроком §3.6, поза конвеєром |

> **Про назву "Drifting Ice":** авторська метафора проєкту — чіп стає "крижиною, що дрейфує у вічній мерзлоті": повністю ізольований, але живий. Офіційна назва STM32: **RDP Level 2 (Permanent Protection)**.

**Ключові властивості RDP Level 1** (первинка в дереві — нота HAL до option bytes, `stm32wlxx_hal_flash_ex.c`):
- Зчитати Flash через SWD не можна — спроба дає помилку, а не стирання. Усю Flash і SRAM (разом із ключем) стирає лише РЕГРЕСІЯ L1 → L0.
- ⛔ Перепрошити Flash через SWD на L1 теж **не можна**: «it is not possible to program or erase Flash memory if the CPU debug features are connected … even if WRP is not activated». Сервісна перепрошивка L1-плати = регресія на L0 (mass erase прошивки й ключів) → прошивка → повторний провіжн. Option bytes (WRP, IWDG, `BOOT_LOCK`) на L1 ще змінювані — read-only вони стають лише на L2.

**Ключові властивості RDP Level 2:**
- SWD інтерфейс фізично вимикається в кремнії назавжди — навіть виробник не може його відновити
- C-прошивку після цього не оновити нічим: OTA через LoRa (`OtaPackagerService` → Queen → Soldier) несе лише mruby-контракт (§3.6)
- Використовувати лише після повного відлагодження прошивки та підтвердження OTA-механізму

**Як активувати через STM32CubeProgrammer:**
```
Device Memory → Option Bytes → Read Out Protection → RDP: Level 1 (або Level 2) → Apply
```
> **⚠️ Незворотність RDP Level 2:** Активація RDP Level 2 — це одностороння дія. Після неї чіп стає чорним ящиком. Переконайся, що OTA-механізм повністю протестований **до** активації.

**Поточний стан (Reverse Shaping аудит):** RDP Level 0 — відкрито для розробки. Перехід на Level 1 є фінальним кроком перед відправкою першої партії в ліс.

> ⚖️ **Secure boot (BFU) — схему підпису ратифіковано founder 2026-09-10 ([`00_07` SEC.24](00_07_Action_Plan_Tracker)): ECDSA-P256 підпис C-образу, БЕЗ шифрування образу.** Підстава виміряна, не смакова: образ не несе секретів (усі ключі — Protected Flash стор. 124–125, [`03_06`](03_06_Factory_Flashing_and_Key_Provisioning); TinyML-ваги AGPL-публічні), тож +AES-CBC ховав би вже опубліковане ціною симетричного ключа без enclave на single-core WLE5. **Найслабша ланка** (названа 2026-09-27 адверсарним ревʼю): [`00_01 §8`](00_01_Vision_Mission_and_Roadmap) зараховує ваги ML-моделі до trade secret — сьогоднішні ваги в дереві публічні (AGPL SPDX), але польова модель, натренована на production-даних, лягла б секретом у той самий Flash-образ, і підстава «образ секретів не несе» впала б; тоді питання шифрування образу повертається. Реалізація (BFU-верифікація + rescue-ланцюг) — відкрита нога SEC.24; порядок паління (WRP → [BOOT_LOCK] → RDP L2 останнім) ухвалено 2026-09-27 — врізка «Порядок паління, межа партій і місце Parylene». ⚠️ Юр-питання AGPL §6 (anti-tivoization: підпис + BOOT_LOCK на образі з AGPL-кодом) — не кремній; саме питання до юриста живе в [`securities_review`](protocols/legal/securities_review.md) Блок 5 п. 7 (канал UNI.16), а [`00_01 §8`](00_01_Vision_Mission_and_Roadmap) — дім постави, яку воно зачіпає, і самого питання він не несе (доти ця врізка слала туди, і питання не потрапило б у пакет для юриста). Воно ширше за BOOT_LOCK: OTA-печатка mruby-байткоду вже сьогодні дає змінений об'єктний код ставити лише нам. ⚠️ **ST поширює BFU і його Secure Engine лише в повному пакеті під обмежувальною click-through-ліцензією** — на GitHub їх не викладено саме через неї (README STM32CubeWL, звірено 2026-09-28). Тож до відповіді юриста їх не вендорити в публічне репо. Законна альтернатива без ST-коду — власний verify на PKA-драйвері вендореного WL-HAL (BSD-3) і `silken_sha256`; вибір між нею і BFU — разом із тією відповіддю. ⊕ 2026-11-08: літеру прочитано — `LICENSE.md` STM32CubeWL ставить Secure Engine і проєкти BFU під SLA0044; чинна ревізія (Rev6, жовтень 2025, у тому ж репо) дозволяє поширення source за умов нотисів і лише на пристроях ST, забороняє використання, що піддає код «Open Source Terms», і кладе регуляторну придатність на отримувача, а свої застосунки під нею ж ST публікує в репо WL; чому SE і BFU утримано, літера не каже — умов `Package_license` повного пакета ми не читали ([`securities_review`](protocols/legal/securities_review.md) Блок 5 п. 7 (в)). ⊕ 2026-11-19: `Package_license` прочитано без прийняття click-through і без завантаження пакета — ST публікує його вміст окремою сторінкою «Additional License Terms for STM32CubeWL 1.3.1» (Annex 1): STM32_Secure_Engine, STM32_Key_Management_Services і «STM32 Projects», де лежить застосунок secure boot, — під SLA (BSD-3-Clause лише для basic Examples); HAL, BSP, SubGHz_Phy і LoRaWAN — BSD-3-Clause, CMSIS — Apache-2.0; суперечності з кореневим `LICENSE.md` немає; питання AGPL §6 (і)–(iv) лишаються, а щодо ST юристові лишається одне — чи лоадер під SLA з AGPL-образом утворюють «aggregate» з огляду на п. 5 SLA0044 ([`securities_review`](protocols/legal/securities_review.md) §«Що вже закрила літера», Блок 5 п. 7).

> ⚖️ **Порядок паління, межа партій і місце Parylene — делеговано 2026-09-27 ([`00_07` SEC.24](00_07_Action_Plan_Tracker)); чи палити `BOOT_LOCK` узагалі — НЕ цим присудом.** (1) **Межа партій:** пілот = RDP **L1** (оборотно: регресія = mass erase, rescue живий), продакшн = **L2** — дзеркало плану SEC.2. (2) **Порядок продакшну вимушений кремнієм, не смаком:** прошивка + ключі ([`03_06 §1`](03_06_Factory_Flashing_and_Key_Provisioning)) → self-test → WRP → [`BOOT_LOCK`] → **RDP L2 останнім**: L2 робить option bytes read-only, тож усе, що не встигло до нього, замерзає в тому стані, у якому було, а `BOOT_LOCK` відрубує системний бутлоадер — отже SEC.3-флоу мусить завершитись до нього. (3) **Parylene — серія, після всієї SWD-послідовності (після RDP L2); пілотна L1-партія — HumiSeal 1A33, як прототипи** (⚖️ founder 2026-09-27, [`00_07` — HW.11](00_07_Action_Plan_Tracker), двома рішеннями того ж дня, дослівно: «ратифікуємо акрил 1A33 для пілоту», потім «HW.11, продукт покриття. Рекомендую 1A33.»; дзеркало — [`02_02 §3.4`](02_02_Blind_Mate_Pogo_Pin_Interface)); покриття пілоту теж іде після провіжну й RDP L1 (порядок — делегований присуд цієї врізки). **Підстава (ратифікована):** мета пілоту — знаходити відмови, тож живий SWD-rescue (акрил змивається локально) цінніший за збіг покриття — ⚠️ мітку «акрил» спростував паспорт, і rescue тепер тримає маска падів. **Друге рішення — продукт:** за паспортом (Chase doc 16915 і старша редакція rev 11-10-03) 1A33 — поліуретан, а «акрил» у першому присуді був міткою рядка таблиці [`02_02 §3.4`](02_02_Blind_Mate_Pogo_Pin_Interface) без джерела, і її виправлено. **Підстава:** паспорт мав лише 1A33, а rescue-підстава першого присуду стоїть і без змивності — SWD-пади маскуються перед ручним нанесенням (або шар знімається стрипером HumiSeal 1063). **Процес пілоту, що з цього випливає:** чиста плата → маска SWD-падів і того ж переліку, що в серії (коннектори, вент BME280 [⊕ 2026-11-15: і торці стійок дек разом із поверхнями під ними — шар покриття в стеку зсуває поріг коду пари B2B, [`02_01 §3.1`](02_01_Hardware_Architecture_and_BOM) поз. 12 ⊕]; пʼєзо-вікно відпало зі зрізом пʼєзо — ⚖️ 2026-09-29, [`02_01 §6`](02_01_Hardware_Architecture_and_BOM)) → 1A33 25–75 мкм (spray — розріджувач HumiSeal 521/521EU, dip чи brush — 503; паспорт 16915) → ПОВНА полімеризація на повітрі ДО герметизації капсули. Полімеризація окиснювальна: без притоку кисню шар не дозріває, і паспорт rev 11-10-03 радить («should be baked») запікати плати, що йдуть у закритий корпус. Прискорені режими (30 год @ 76 °C, 20 год @ 88 °C) виходять за рейтинг EDLC `KR-5R5H474-R` (70 °C, [`02_03 §12.1`](02_03_BQ25570_MPPT_Nano_Power)), а 88 °C — ще й за огинаючу капсули −40…+85 °C; BME280 не звірено (пʼєзо на платі більше немає). Тож лишається 30 діб при кімнатній з притоком повітря — ⚠️ свідоме відхилення від поради запікати: rev 11-10-03 ставить кімнатний режим поряд із двома прискореними як рівноцінний для повної полімеризації (усі три — під стійкість до 2-хвилинного занурення в MEK за IPC CC 830), а протирання ізопропанолом без слідів той самий паспорт називає лише одним зі способів упізнати повну полімеризацію. **Ціна:** 30 діб у графіку пілоту; Tg 26 °C і модуль 27.2 МПа лежать у польовому діапазоні, тож ранг демпфування «твердий тонкий шар» для 1A33 не доведений — акустику пілоту судить стенд [`00_07` — HW.30](00_07_Action_Plan_Tracker). **Найслабша ланка:** порівняльних даних про вологу (поліуретан ⊥ акрил) немає — вибір стоїть на наявності паспорта, а його 16 ГОм вологостійкого опору ізоляції — абсолютна величина, не порівняння. Незалежне від вибору ядро стоїть: coater серії зовнішній, тож серійна плата з ключами покидає наші руки лише під RDP L2, що закриває debug-читання flash; spare-плати L1, якщо підуть під серійний шар, їдуть на покриття БЕЗ ключів і провіжаться після повернення через відкриті SWD-пади (⚖️ делеговано 2026-09-27, §3.6 — L1 не є root of trust, UM2767 §4.1), а пілотні плати лишаються в нас і кордону на покриття не перетинають (вивіз заповненої плати з апаратним AES — [`00_07` — BIZ.25](00_07_Action_Plan_Tracker)). Маска серії — як у [`02_02 §3.4`](02_02_Blind_Mate_Pogo_Pin_Interface) (коннектори, піни) плюс SWD-пади, відкриті на ВСІХ платах заради spare-резерву L1 під тим самим шаром (⚖️ founder 2026-09-27, §3.6; L2-платам відкриті пади не шкодять — SWD мертвий), якщо coater підтвердить маскування дрібних падів; інакше spare іде маршрутом пілоту. Найслабша ланка першої редакції цього присуду (чи зовнішній coater маскує дрібні пади) для пілоту зникла, а для серії повернулась — її знімає відповідь на П. 2 листа; ще раз її вертає BFU-лоадер (↓), якщо його лишать. **Ціна (ратифікована):** акустика пілоту записується через ІНШИЙ фронт, тож як тренувальні дані TinyML для серії придатна лише з поправкою стенда [`00_07` — HW.30](00_07_Action_Plan_Tracker); вологостійкість пілоту серію не репрезентує; з листа Parylene знято маску пілотних падів. ⚠️ Переміряно 2026-09-27: поправку HW.30 поки нема з чого взяти — стенд міряє акустику, але купон Parylene для нього не ухвалено, а вологи не міряє зовсім; доти в цій ціні стояло ще «покриття — точка неповернення провіжну серії», але нею є RDP L2 (SWD мертвий і без шару); неоцінена лишається ручна праця пілоту (100–500 плат, §3.6). **Найслабша ланка (ратифікована):** довгий польовий пілот — волога може зʼїсти акрил раніше, ніж пілот скаже щось про прошивку. ⚠️ Переміряно того ж дня: «рік і більше» й «волога зʼїсть акрил» джерела не мали — у дереві пілот триває ≥ 3 місяці до серії (§3.6), порівняльних даних про вологу немає, а режими полімеризації 1A33 звірено з EDLC (70 °C — лишається кімнатний), але не з пʼєзо й BME280. ⚠️ BFU local loader (`SECBOOT_USE_LOCAL_LOADER`, UART-Ymodem, host-half-нога SEC.24), якщо його лишать, потребує ОКРЕМИХ UART-падів — pogo анкера несе лише GND і VIN_DC ([`02_02`](02_02_Blind_Mate_Pogo_Pin_Interface)), — і ці пади мусять лишатись відкритими й у серії, тобто маску серії він ЗМІНЮЄ; вирішується разом із тією ногою (виправлено 2026-09-27 адверсарним ревʼю: доти тут стояло «іде через pogo, маску серії не змінює»). Сам `BOOT_LOCK` чекає відповіді AGPL §6 ([`00_01 §8`](00_01_Vision_Mission_and_Roadmap)). ⊕ **2026-09-29 ([`00_07`](00_07_Action_Plan_Tracker) HW.30):** пʼєзо зрізано — «пʼєзо-вікно» в масці, звірка режимів полімеризації з пʼєзо й акустична половина ціни («акустику пілоту судить стенд» · «тренувальні дані TinyML») предмета більше не мають; решта присуду стоїть. ⊕ **2026-12-24:** іоністора й pogo-стика у вузлі теж немає (⚖️ Б3 · Б2, [`01_03 §4`](01_03_Node_Rulings)) — «рейтинг EDLC» і «pogo анкера» предмета не мають. Режим 76 °C відхиляла лише та межа (BME280 не звірено), тож чи лишаються 30 діб при кімнатній, переглядати разом із платою вузла ([`00_07`](00_07_Action_Plan_Tracker) HW.11).

---

### 3.4 Стратегія Масового Виробництва (Factory Flashing Pipeline) — винесено в 03_06

> Повна підсистема **provisioning ключів і фабричного флешингу** виокремлена в окрему канон-сторінку [`03_06`](03_06_Factory_Flashing_and_Key_Provisioning) (00_06 §4): фабричні Гілки A/B (Protected Flash / Secure Element) → 03_06 §1; HKDF-деривація per-device AES-ключів → 03_06 §2; Lorenz K_seed (SEC.11) → 03_06 §3; OTA image authentication (FW.23 Ed25519-печатка, dual-gate) → 03_06 §4; operations-security threat model заводського каналу (SEC.3) → 03_06 §5.
>
> Тут (03_05) лишаються крипто-режими (§1–§2), джерело ключа при старті + RDP (§3.1–§3.3), SE050 (§3.7), ротація ключа (§3.8), генерація IV (§4) та аудит/PQC (§6–§10).

### 3.5 Режим Транспортування — Shipping Mode (✂️ не потрібен — SEC.4 RESOLVED 2026-07-03)

**Рішення [SEC.4]:** shipping-mode-компонента у BOM Солдата **немає** — питання «чи потрібен взагалі» (воно передувало вибору pull-tab vs геркон) вирішено фізикою проти компонента:

1. **У коробці нема джерела** (EBFC може дати струм лише в дереві) — захищати можна лише factory-заряд supercap.
2. **Factory-заряд не переживає логістику незалежно від вимикача:** власний витік EDLC 1–2 µА ([`02_03 §12.1`](02_03_BQ25570_MPPT_Nano_Power)) з'їдає робоче вікно 5.5→3.4 В (≈1 Кл) за ~6–8 діб; вимикач відрізає лише MCU-споживання того самого порядку → максимум подвоює вікно. Преміса «лежить у коробці тижнями» мертва обабіч вимикача.
3. **Cold-start з 0 В — штатний дизайн-шлях, не аварія, і цей висновок ВИСТОЯВ, попри те що його підстава впала:** порівняння «EBFC ≥500 мВ > 330 мВ порогу» більше не діє — `VIN(CS)` = 600 мВ typ / 700 мВ max ([`02_03 §1.1`](02_03_BQ25570_MPPT_Nano_Power), [`00_07`](00_07_Action_Plan_Tracker) HW.46). Вистояв він тому, що спирається на ІНШЕ: cold-start із нуля лишається штатним шляхом незалежно від того, чим саме його забезпечено (з 2026-09-27 — лише EBFC: преджерело LTC3108 знято присудом [`00_07`](00_07_Action_Plan_Tracker) HW.46), а shipping-mode не торкається ані порога, ані драбини мітигацій `R_int` (HW.13, [`02_03 §1.5`](02_03_BQ25570_MPPT_Nano_Power)).
4. **Вібраційний wake ІСНУЄ** — пʼєзо-EXTI на PA0 поруч із RTC WUT ([`03_01 §1.10`](03_01_Firmware_Lifecycle_and_DMA); вектор `EXTI0_IRQHandler` стоїть у `soldier/main.c` з 2026-09-09, [`00_07`](00_07_Action_Plan_Tracker) ARCH.102), тож «прокинеться від вібрації у коробці» — не мертва преміса. Висновку вона не валить: у коробці цей wake нічим живити (п. 2), а поки factory-заряд ще є, трусіння в дорозі лише пришвидшує той самий розряд. ⊕ **2026-09-29 ([`00_07`](00_07_Action_Plan_Tracker) HW.30):** пʼєзо зрізано — вібраційного wake (EXTI на PA0) на Солдаті більше немає, тож цей пункт предмета не має; висновок стоїть на пп. 1–3 і 5.
5. **Ціна для вузла з ціллю 20–25 років ненульова:** зайвий послідовний елемент power-path; pull-tab до того ж проколює герметизацію (potting — [`02_02 §3.4`](02_02_Blind_Mate_Pogo_Pin_Interface)).

**«Перший вдих» (наратив/UX)** живе краще без транспорт-компонента: якщо pilot захоче same-day перший TX — підзарядка в день інсталяції через наявний pogo-інтерфейс ([`02_02`](02_02_Blind_Mate_Pogo_Pin_Interface)): інструмент монтажника подає «сильне дерево» на штатні піни, BQ25570 сам заряджає VSTOR за хвилини. Нуль BOM, працює за будь-якої тривалості логістики. [⊕ 2026-12-24: шляху немає — pogo-стик зняв Б2, BQ25570 і накопичувач — Б3; вузол живить первинний елемент, [`01_03 §4`](01_03_Node_Rulings).]

**Decision-record (на випадок reopen):** дефолтом був би **pull-tab** (one-shot, не спуфиться магнітом, дешевший); геркон (Hamlin 59140-1-T-00-A + N52 ∅6×3 мм) — **лише** з latching first-boot: геркон гейтить тільки перший boot, далі софт латчить power-on (set-and-hold GPIO/load-switch) і ігнорує геркон, інакше **magnet-DoS** — зловмисник сильним магнітом глушить security-сенсор (реальний вектор проти anti-illegal-logging вузла). Latching-патерн «one-shot arm замість continuous power-cut» — reusable інсайт для будь-якого магнітного інтерфейсу на security-пристрої.

**Reopen-умови (усі одночасно):** bench показує патологічний EBFC cold-start (`R_int` вище стелі [`02_03 §1.5`](02_03_BQ25570_MPPT_Nano_Power) без мітигацій HW.13; ⛔ колишнє «> 12 кΩ» виведено з 330 мВ і не діє) × логістика ≤ тижня (заряд частково доживає) × pilot вимагає same-day TX — і навіть тоді перший кандидат = pogo-підзарядка вище, не транспорт-вимикач.

⊕ **2026-12-10 — позначка, не новий присуд.** Рішення вище писано для вузла з харвестером. За первинного елемента (⚖️ Б3, [`01_03 §4`](01_03_Node_Rulings)) — прочитання машини 2026-11-23, записане в нозі подання: присуд «стоїть на пʼяти підставах, і з первинним елементом три з них перевертаються: (1) «у коробці нема джерела» — тепер джерело і є в коробці; (2) factory-заряд EDLC не переживає логістики — EDLC як накопичувача у вузлі немає; (3) холодний старт з 0 В — штатний шлях харвестера, якого немає; (4) пробудження вібрацією через пʼєзо втратило предмет ще з HW.30»; п. 5 вище серед перевернутих не названо; варіанти там само, теж прочитання машини, — «ізоляція елемента на транспортування ⊥ елемент ставлять при монтажі». Долю присуду founder 2026-11-24 переніс у подання капсули — «Перенести до капсули (Recommended)», нога «Б2 — подання» [`00_07`](00_07_Action_Plan_Tracker) DOC-T.131; доти «не потрібен» і «RESOLVED» у заголовку цієї секції та в рядку «Shipping Mode (Геркон)» таблиці §9 описують вузол до Б3, а умови перегляду, абзац «Перший вдих» і дефолт decision-record вище писано про EBFC, pogo-інтерфейс і BQ25570: механізм обирає подання, і до присуду компонента в BOM немає.

---

### 3.6 Процедура активації RDP Level 2 (необоротна) 🤖

**Cross-ref:** [`00_07` — SEC.2](00_07_Action_Plan_Tracker), §3.3 «Апаратний Захист Flash».

> ⚠️ **Активація RDP Level 2 — одностороння, незворотна дія.** Після `Apply` чіп фізично втрачає SWD інтерфейс назавжди. Цю процедуру виконують **тільки** після того, як OTA-пайплайн повністю верифікований у полі.

**Pre-flight checklist (обов'язково ДО натискання Apply):**

- [ ] OTA flow end-to-end протестований: `OtaPackagerService` → CoAP downlink → Queen broadcast → Soldier Flash write → magic check `0x45544952` ("RITE") → reboot → новий контракт (mruby-байткод, не C-прошивка) живе у `MRUBY_CONTRACT_FLASH_ADDR = 0x0803F000`.
- [ ] OTA verification: щонайменше **2 успішні цикли** оновлення на тому ж пристрої (не лише бенчмарки).
- [ ] OTA rollback тестований: якщо новий bytecode falls back до embedded `lorenz_bytecode[]` при corrupt magic.
- [ ] **[SEC.20] Anti-rollback persist верифікований як durable-gate:** replay СТАРОЇ валідно-підписаної версії → REJECT (Flash-KV hiwater `0x15` строго `>`); 3×vm_error → fallback-erase → baseline + `reverted`-звіт у байтах 12..13 долітає до Rails (`EwsAlert firmware_reverted`); re-issue спаленої N → REJECT, N+1 → APPLY (RUNBOOK §2.5 SEC.20-половина). Після L2 це ЄДИНИЙ захист від downgrade — SWD-reflash мертвий.
- [ ] Provisioning HKDF flow завершено (§Hardcoded AES Key mitigation): унікальний `aes_key` записано в protected sector, master_key генерується HRNG (не FIPS-197 test vector).
- [ ] FW.2 (CCM) integrated: інакше після RDP-2 вже не можна «полагодити» AES-ECB вразливість через SWD reflash.
- [ ] Watchdog (IWDG) тестовано: якщо firmware зависає, IWDG перезавантажує MCU без SWD (SEC.8 §ECB Restoration Race у цьому доку ✅).
- [ ] **[SEC.15] IWDG заморожено у STOP2/STANDBY** (`IWDG_SW=1 IWDG_STOP=0 IWDG_STDBY=0`), і дамп `-ob displ` це показує: без заморозки LSI-пес ресетить Солдата посеред кожного багатогодинного сну, а L2 зафіксував би це назавжди. Конвеєр `factory:execute` пише цей крок сам, перед RDP ([`03_06 §2`](03_06_Factory_Flashing_and_Key_Provisioning), STEP 2 d).
- [ ] **[FW.59] `SRAM_RST` = 1 у тому ж `-ob` ДО RDP** (`FLASH_OPTR` біт 25): нуль стирає SRAM1+2 на кожному системному скиді разом із маркером HardFault у `.noinit`, і причина скиду мовчки читається як `software` — після L2 option bytes уже не виправити. Імʼя поля для CLI звіряє дамп `-ob displ` на стенді (RUNBOOK §1.2), і тоді ж константу `IWDG_FREEZE_OPTION_BYTES` перейменовують — вона нестиме вже не лише пса ([`00_07`](00_07_Action_Plan_Tracker) FW.59).
- [ ] **[SEC.15] Армінг RTC-WUT — закоммічена ревʼюйована функція (не регенерований `.ioc`) і bench-verified багатогодинне пробудження** (RUNBOOK §4.6): після L2 заморожений пес робить WUT ЄДИНИМ backstop живучості, тож вузол, що не прокидається, — цегла без recovery ([`03_01 §1.10`](03_01_Firmware_Lifecycle_and_DMA)).
- [ ] **WRP ключових сторінок виставлено — ПО ЧІПУ:** Солдат — 124–125; Королева — 124–127 (ключі на 124, її ім'я `QUID` на 127: після L2 стерте вже не відновити; 125–126 порожні, рантайм жодної з чотирьох не пише). Обом вистачає однієї зони, `WRP1A` ([`03_06`](03_06_Factory_Flashing_and_Key_Provisioning), «Захист Flash Key Sector (WRPROT)»). Після self-test, ДО L2 (порядок — врізка «Порядок паління…» у §3.3).
- [ ] **Роль вузла записано ДО WRP**, якщо юніт не звичайний Солдат: `FLASH_ROLE_ADDR` лежить на стор. 124, конвеєр її не пише, і прошивка без неї бере роль SOLDIER — після WRP й L2 назавжди. Пишеться цілим doubleword'ом `0x0803E038` (друге слово — `0xFFFFFFFF`: Flash WL половини doubleword'а не приймає), і лише після конвеєра — той стирає стор. 124 перед записом ключів ([`03_06`](03_06_Factory_Flashing_and_Key_Provisioning), «[ARCH.27] Node Role»).
- [ ] **`BOOT_LOCK`: рішення ухвалено** ([`00_07` — SEC.24](00_07_Action_Plan_Tracker), чи палити взагалі) і, якщо «палити», спалено між WRP і L2: він відрубує системний бутлоадер, тож SEC.3-флоу мусить завершитись до нього.
- [ ] Final firmware version task-snapshot задокументовано git tag `vX.Y.Z` (backend-release у Sentry Kamal несе сам — `KAMAL_VERSION`, [`06_03 §1.2`](06_03_Prometheus_Observability); `RELEASE_VERSION` — лише оверрайд для не-Kamal процесів, не носій прошивки).
- [ ] Spare batch (≥10 одиниць) залишено на RDP Level 1 для in-field troubleshooting (на RDP-1 зчитування Flash заблоковане → ключ безпечний; перепрошивка — лише регресією в L0 з масовим стиранням, ключі теж, і повним провіжном наново — §3.3). ⚖️ **founder 2026-09-27: spare-резерв покривається серійним Parylene, а маска лишає відкритими SWD-пади на ВСІХ платах — якщо coater підтвердить маскування дрібних падів (П. 2 листа [`node_parylene_rfq`](protocols/procurement/node_parylene_rfq.md)); інакше spare іде маршрутом пілоту (1A33 вручну, §3.3 п. 3).** **Підстава:** spare існує для налагодження ПОЛЬОВОГО флоту під Parylene, тож інше покриття робило б її нерепрезентативною саме там, де покриття важить (акустичний фронт TinyML, волога — ⊕ з HW.30 акустичного фронту на Солдаті немає, підстава тримається на волозі); під шаром, що закриває SWD-пади, її L1 не купує нічого; L2-платам відкриті пади не шкодять. **Ціна:** на кожній серійній платі SWD-пади без шару (усередині IP68-капсули), а в лист повернувся пункт «e» про ці пади. **Найслабша ланка:** відповіді coater'а ще немає — лист не надіслано; а якщо spare виявиться залишком пілотних плат (чеклист не каже), питання зникає. Доти того ж дня тут стояв делегований присуд «маршрутом пілоту» — знятий, бо не зважив цієї альтернативи. ⚖️ **Делеговано 2026-09-27 (SEC.24): за гілки (A) spare-плати їдуть до coater'а БЕЗ ключів і провіжаться (ключі → RDP L1) після повернення через ті самі відкриті SWD-пади.** **Підстава:** ціна, якої гілка (A) не назвала при поданні (адверсарне рев'ю того ж дня): L1-плата з ключами опинилась би в третьої сторони, а ST не визнає RDP L1 root of trust (UM2767 §4.1); провіжн після покриття цю ціну прибирає, не змінюючи присуду founder'а. **Ціна:** друга SWD-сесія на кожну spare-плату після повернення й окремий облік партії «покрита, не провіжена». **Найслабша ланка:** SWD-контакт через пади, що пройшли CVD-камеру під маскою, не перевірено — залишок маски чи забруднення падів дасть збій на першій же spare-платі.

> ⚖️ **Конвеєр L2 не палить — ратифіковано founder 2026-09-28 (за рекомендацією, [`00_07` — SEC.2](00_07_Action_Plan_Tracker)).** Сесія відхиляє `RDP_LEVEL=2` (`ProvisioningSession::RDP_LEVELS` = {0, 1}); продакшн-L2 = конвеєр на `RDP_LEVEL=0` (крок 2: ключі + IWDG, RDP не піднімається), далі кроки 3–7 нижче. **Підстава:** транскрипт конвеєра — ключі → IWDG → RDP одним прогоном, а self-test відбувається на пристрої між ключами й WRP, тож ухваленого порядку (§3.3, делеговано 2026-09-27; `BOOT_LOCK` у ньому в дужках — окремий ⚖️) один прогін не виконає за побудовою. **Ціна:** продакшн-L2 — окремий крок на кожен пристрій (його й так вимагає порядок), а скрипта для кроків 5–7 ще немає — `01_option_bytes.sh --rdp 2` WRP не ставить ([`00_07` — SEC.2](00_07_Action_Plan_Tracker)). **Найслабша ланка:** майбутня однопостова лінія може захотіти L2 з конвеєра — тоді двофазний конвеєр (прогін 1: ключі на L0; прогін 2: WRP → [`BOOT_LOCK`] → L2), і цей присуд його не закриває. ⛔ Не на L1: у ланцюгу присуду стадії L1 немає, а L1-плату з проваленим self-test уже не перепрошити без регресії на L0 (mass erase, §3.3 вище).
>
> ⛔ **PCROP на сектор ключів не ставити** — це не «опційний бар'єр»: PCROP-зона дозволяє лише виконання коду, а читання даних процесором із неї дає PCROP read error (`FLASH_SR_RDERR`; HAL `FLASH_FLAG_RDERR` — «FLASH PCROP read error flag»), тоді як `Load_AES_Key()` читає ключі саме як ДАНІ, тож вузол лишився б без власних ключів. Від зчитування ключ захищає RDP, від перезапису — WRP. **Первинка:** RM0461 Rev 11 §3.5.2 — «The protected area is execute-only: it can only be reached by the STM32 CPU with an instruction code, while all other accesses (DMA, debug and CPU data read, write and erase) are strictly prohibited», «Any data read access performed through a PCROP protected area triggers the RDERR flag error». На ревізії Z PCROP до того ж «does not work as expected», і ліку немає (ES0506 Rev 5 §2.2.13).

**Послідовність активації (per device, factory line):**

```bash
# 1. Final firmware flash (тестова прошивка вже видалена) — та сама -c-форма,
#    що в кожному виклику конвеєра й стендового 00_flash.sh
STM32_Programmer_CLI -c port=SWD mode=UR \
    -w firmware/soldier/build/soldier.bin 0x08000000 \
    -v

# 2. Провіжн + IWDG-заморозка — ОДИН прогін конвеєра на RDP_LEVEL=0 (SEC.3, 03_06 §2
#    STEP 2 d; кожен виклик CLI несе власний -c): UID-read (wrong-board guard) →
#    -e сторінок ключів → ключі -w32 цілими doubleword'ами → -ob IWDG_SW=1
#    IWDG_STOP=0 IWDG_STDBY=0 → -ob RDP=0xAA (L0 — захист ще НЕ піднято).
#    Сесію створює factory:flash з RDP_LEVEL=0 (дефолт 1 — пілот), схвалює factory:approve.
EXECUTE=1 bin/rails "factory:execute[<session_id>]"

# 3. Smoke test (self-test): чи MCU bootує? чи telemetry виходить через LoRa?
#    чи приймається OTA? (24-годинне burn-in у camera оточення з симульованим ENV)

# 4. ✋ STOP — рішення про RDP-2 ухвалюється офіційно (Engineering signoff; pre-flight
#    checklist вище). Плата ще на L0, тож провалений self-test перепрошивається як є

# 5. WRP ключових сторінок — ПІСЛЯ self-test, ДО L2 (після L2 option bytes read-only):
#    Солдат — стор. 124–125 (WRP1A 0x7C–0x7D); Королева — 124–127 (WRP1A 0x7C–0x7F:
#    ключі й її ім'я). Поля — WRP1A_STRT / WRP1A_END, номер сторінки (база
#    CubeProgrammer 2.24.0 ≡ CMSIS WL).
#    ⚠️ Запису на кремнії ще не звірено — спершу жертовний чип, потім серія.

# 6. [BOOT_LOCK] — лише якщо ⚖️ SEC.24 скаже «палити»

# 7. Активація RDP Level 2 — НЕЗВОРОТНО, ОСТАННІМ (поза конвеєром — ⚖️ SEC.2)
STM32_Programmer_CLI -c port=SWD mode=UR -ob RDP=0xCC
# ⚠️ ВСЕ. SWD назавжди вимкнений. C-прошивку більше не змінити: OTA несе лише mruby-контракт.
```

> 🔑 **`-ob RDP=` приймає СИРИЙ байт поля, а не номер рівня** (UM2237: `-ob [OptByte=<value>]` — «program the given option byte»): L0 = `0xAA` · L1 = `0xBB` · L2 = `0xCC`, тобто `OB_RDP_LEVEL_0/1/2` вендореного `stm32wlxx_hal_flash.h`, а `FLASH_OB_GetRDP` того ж HAL декодує будь-яке інше значення як Level 1. Отже `RDP=2` лишає чип на L1 (а журнал фабрики запише L2), і `RDP=0` замикає L1 замість регресії. Мапа рівень → байт у конвеєрі — `FactoryFlashing::CommandBuilder::RDP_OPTION_BYTE`, лише L0/L1 (L2 конвеєр не палить — ⚖️ вище), її парність із `ProvisioningSession::RDP_LEVELS` тримає спека. Байт L2 живе лише в кроці 7 вище й у стендовому `firmware/scripts/bench/01_option_bytes.sh` (бере номер рівня, шле байт), а незворотний крок там вимагає **оголошеного наміру** — набраного «RDP2»: чекліст вище — процедура, не код.

**Recovery options після RDP-2:** **жодних.** SWD інтерфейс фізично відключений у кремнії. Якщо OTA зламається → пристрій — електронне сміття. Тому checklist вище — обов'язковий.

> ⚠️ **OTA латає ЛИШЕ mruby-байткод, не C-firmware [SEC.2].** `Flash_Write_Contract` (`firmware/common/flash_ota.h`) пише contract-сторінку (magic «RITE» @ `MRUBY_CONTRACT_FLASH_ADDR`) — тобто OTA оновлює **BioContract-байткод**, а НЕ C-прошивку (radio stack, AES, main loop). Після RDP L2 баг у C-коді **невиправний** (SWD off, OTA не дістає C). Чекліст-рядок «OTA rollback → fallback на embedded `lorenz_bytecode`» стосується **байткоду**, не C-recovery — це різні відмови. Висновок: RDP L2 = **остаточне заморожування C-прошивки** → активувати лише коли C-код доведений у полі на L1-партії місяцями (rollout-таблиця нижче) + FW.2 інтегровано.

**Поетапний rollout (рекомендовано):**

| Етап | RDP Level | Кількість | Призначення |
|------|-----------|-----------|-------------|
| Прототип / R&D | Level 0 | ~50 | Розробка, дебаг, SWD доступ |
| Field pilot (пілотний ліс) | Level 1 | 100–500 | Field sanity, OTA verification, recovery still possible |
| Mass production batch | Level 2 | 10,000+ | **Тільки** після ≥3 місяців stable OTA на Level-1 партії |

**Документ-tracker:** після кожного batch активації — оновити [`00_07`](00_07_Action_Plan_Tracker) SEC.2 (👤 — secrets / process).

---

### 3.7 Secure Element — NXP EdgeLock SE05x, baseline SE051C2 (ARCH.42 + SEC.6 + true-DePIN)

**Cross-ref:** [`00_07` — SEC.6](00_07_Action_Plan_Tracker), [`00_07` — ARCH.42](00_07_Action_Plan_Tracker), [`00_07` — SE050-MIGRATION](00_07_Action_Plan_Tracker) — **SE = SE05x (SEC.6 RESOLVED 2026-06-07; baseline SE051C2 — founder 2026-07-02)**, §3.2 «Secure Element після ARCH.42».

> ✅ **SE = NXP EdgeLock SE050 (SEC.6 RESOLVED 2026-06-07; supersedes the 2026-05-23 ATECC608B pick):** коли SilkenNet зобов'язався дати деревам **власний криптографічний голос** (true-DePIN: дерево підписує свої дані ключем, що не покидає кремній і якого не підробить навіть оператор), SE-частина мусила вміти **non-extractable Ed25519** (крива peaq/Solana). ⊕ [DOC-T.131 · W5, 2026-11-30] peaq і Solana знято зрізом W5 — упала підстава «крива ланцюгів»: Ed25519 тепер не збігається з жодним живим ланцюгом (лишився EVM, secp256k1), а non-extractable ключ «голосу дерева» дає й P-256 ATECC. Тож §3.7 більше не називає причини обирати Ed25519/SE05x над P-256; переоцінка — нога [`00_07`](00_07_Action_Plan_Tracker) SE050-MIGRATION. **ATECC608B (P-256 only) цього не вміє** → SE = **SE050** (Ed25519/EdDSA + AES-128/256 + monotonic counters + secure storage — суперсет ATECC). Trust-напрям + ladder — у SEC.6 ADR нижче.
>
> ⊕ ⚖️ **2026-12-09 — вибір SE відкрито: SE05x — кандидат, не рішення** (присуд вище й дописку W5 НЕ переписано). Питання founder-у дослівно: «SE (secure element): підставу вибору NXP SE05x над ATECC (крива peaq/Solana) зняв зріз W5. Вимір 2026-12-09: Ed25519 тепер уміють і STSAFE-A120 та TA101, а P-256 знову легальний (ATECC, STSAFE-A110, OPTIGA). Вирішальні входи — клас хімії/поріг кінця (мінімум живлення SE), сон після Б3 (чи SE живе без ключа), чи вузлу SE потрібен узагалі — ще не існують; незворотна мить — BOM-freeze. Що робимо з вибором?» Обрано «Відкрити, подати до HW.9 (Recommended)» («Recommended» — рекомендація машини), текст опції дослівно: «SE05x — кандидат, не рішення. Машина заводить ногу-власника «чи вузлу потрібен SE і який — подати до старту розводки HW.9» з цим виміром як входом; у каноні — ⊕ під присудом 2026-06-07 (підстава впала), позначки хибного «лише SE050 вміє Ed25519» і «сімейство не обрано» на шляху розводки. Коду не чіпаємо. Ціна: 6–7 документальних правок, рішення пізніше; §7-дозвіл для ATECC дешевий лише до першої зовнішньої контрибуції. Найслабша ланка: розводка може стартувати повз позначки й узяти проксі SE05x за інерцією.» Відкинуто «Лишити SE05x зараз» ⊥ «Повернути ATECC608C»; тексти всіх трьох опцій із цінами — корпус естафет, `handoff/2026-12-09_se_verdict_dialog.md`. **Підстава** (з подання, машинне; вимір — корпус естафет, `handoff/2026-12-09_se05x_basis_submission_v3.md` §1, витяги первинок — `handoff/2026-12-09_se_primaries/`; два раунди read-only адверсара різними рамками дійшли одного): на сьогоднішніх входах сімейство не розсуджується. Non-extractable Ed25519 мають не лише SE05x (⊕ під таблицею «Розглянуті SE-чипи» нижче), а P-256 після W5 знову легальний — ATECC608C · STSAFE-A110 · OPTIGA Trust M. Вирішальних входів ще немає: клас хімії й поріг кінця життя ([`01_03 §4`](01_03_Node_Rulings) ⊕ Б3 «тракт») задають, чи важить мінімум живлення SE (SE051 · STSAFE-A110 · OPTIGA — 1.62 В, ATECC — 2.0 В, STSAFE-A120 · TA101 — 2.7 В); сон вузла після Б3 задає, чи SE живе без ключа живлення (ATECC — 30/150 нА за VCC ≤ 3.6 В, SDA/SCL біля рейок і до 55 °C, до 2 мкА на −40…85 °C; SE05x у DPD — 3/5 мкА, специфіковано лише при 25 °C); а питання, чи вузлу продукту SE потрібен узагалі, ноги не мало. Незворотна мить — BOM-freeze (SE — DNP до mass): перемикання SE051↔SE050 канон називає «безболісним до BOM-freeze» через спільний футпринт (врізка нижче), а перемикання сімейства після розводки HW.9 коштує зміни DNP-футпринта — HW.9 перша мить, коли вибір коштує площі й пінів. **Ціна** (машинне розгортання ціни з тексту опції): позначки «сімейство не обрано» на шляху розводки, у закупівельному й стенд-рядках (застосування позначило більше місць, ніж «6–7» з тексту опції; перелік — тіло коміту, `git log --grep='вибір SE відкрито'`), рішення — поданням; доки ATECC кандидат, додатковий дозвіл AGPL §7 для CryptoAuthLib («you may use the Microchip Software and any derivatives exclusively with Microchip products») дешевий, лише поки founder — єдиний правовласник прошивки за git-авторством, тобто до першої зовнішньої контрибуції ([`00_01 §8`](00_01_Vision_Mission_and_Roadmap)). **Найслабша ланка** (машинне розгортання): розводка HW.9 може стартувати повз позначки — тоді проксі SE05x (`tools/firmware/board_area_budget.rb`, QFN 3 × 3) візьмуть за інерцією: щодо площі він не гірший за DFN/USON-кандидатів, але менший за TA101 (SOIC-8 · VQFN-24 4 × 4), а щодо імені — хибний. Решта §3.7, що називає SE05x обраним (статус SEC.6, slot-map, енергія, eval-номенклатура), читається як розрахунок для кандидата; подання — [`00_07` SE050-MIGRATION](00_07_Action_Plan_Tracker).
>
> ✅ **Baseline-uplift усередині SE05x-family (founder 2026-07-02): baseline = SE051C2, SE050C2 = fallback.** SE-family рішення (SEC.6) стоїть; уточнено покоління: SE051 = та сама кремнієва платформа (струми/корпус HX2QFN20/I²C 0x48/T1oI2C — **ідентичні**, datasheet-verify нижче) + superset зверху: **AES-CCM/GCM on-chip** (наш FW.2-wire нативно; SE050 має лише CBC/ECB/CTR) · **SEMS Lite** польова applet-оновлюваність (для 20–25-річного пристрою = страховка; security-upgrades частково commercial-agreement) · **PERSO** applet (видалення невикористаних crypto-модулів → credential-пам'ять 45→101 kB) · TRNG NIST SP800-90B · IEC62443. Міграційна вартість = 0 (прод/залізо відсутні), спільний footprint → перемикання SE051↔SE050 безболісне до BOM-freeze. Eval-пара: SE051-кіт + OM-SE050ARD-E companion.
>
> ⊕ **2026-10-14 — фолбек `SE050C2` у NXP має статус NRND** (присуд 2026-07-02 вище НЕ переписано): «NRND» стоїть і на сторінці деталі `SE050C2HQ1`, і на орендерному `SE050C2HQ1/Z01SDZ`; baseline `SE051C2HQ1/Z01XDZ` — ACTIVE; позитивний контроль на тому самому сайті — `SE050E2HQ1` і орендерний `SE050E2HQ1/Z01Z3Z` ACTIVE, тож статус сторінка показує. Отже фолбек, як його записано, — деталь, яку виробник не радить для нових розробок; дати останнього замовлення сторінка не дає. Чи переходить фолбек на іншого члена сімейства, чи знімається, — питання до присуду ([`00_07` SE050-MIGRATION](00_07_Action_Plan_Tracker)); сумісність `SE050E2` з нашим сценарієм (applet, конфігурація, AES-режими) тут НЕ звірено.
>
> ⊕ ⚖️ **2026-10-24 — фолбек = `SE050E2HQ1` (ACTIVE) замість `SE050C2` (NRND); РАТИФІКОВАНО founder за рекомендацією** ([`00_07` SE050-MIGRATION](00_07_Action_Plan_Tracker); присуд 2026-07-02 і дописку 2026-10-14 вище НЕ переписано). **Підстава** — первинки NXP, звірені того ж дня: SE050 DS Rev 3.8 (док. 504938, 2023-10-18), AN12436 Rev 2.4 (Table 1 — конфігурації), AN13014 Rev 1.2 (§2.1). E2 має той самий корпус, розпиновку й електрику I²C, що C2 (AN13014 §2.1: HX2QFN20 3 × 3 мм, pin-to-pin), −40…105 °C, I²C 0x48 · T1oI2C; Ed25519 є (AN12436 Table 1). Але E — нове покоління на applet **7.2**, як baseline SE051, тож у хост-коду спільна база 7.2 для обох деталей (SEMS Lite і PERSO лишаються лише в SE051), а eval-кіт `OM-SE050ARD-E` уже в плані. Для ролі provisioning-only (SEC.14 — KEYL у Protected Flash, CCM на вузлі робить CRYP MCU) перелічені тут відмінності E від C нас не зачіпають, поки SE за load-switch знеструмлюється повністю: E2 не має Power-Down зі збереженням стану — лише Deep Power-Down (AN12436 Table 1), а без clock-stretch на 1 МГц пробудження з power-down щоразу просить повтор першої команди R-блоком (DS Table 14, виноска 5). Фраза «SE050 має лише CBC/ECB/CTR» у врізці 2026-07-02 вище правдива для конфігурацій A/B/C/D/F, не для E — ⊕ під таблицею paper-verify нижче. **Ціна:** applet 7.2 змінює частину API проти 3.x (AN13014 Table 1: info HKDF ≤ 80 B — у нас 23 B; UserID ≥ 4 B; `ALLOW_KDF` розщеплено на чотири політики), кандидатну мапу [`se050_atecc_api_migration_candidates`](protocols/hardware/se050_atecc_api_migration_candidates.md) перед eval-кітом перечитати проти 7.2; дефолтні Platform SCP03-ключі нового покоління інші (AN12436 Table 5 ⊥ Table 6), тож фабричний крок мусить знати варіант; clock-stretch у E за замовчуванням вимкнений (DS: увімкнений лише в A/B/C/D/F), тож SCL ≤ 1 МГц. **Найслабша ланка:** статус ACTIVE — сторінка виробника на 2026-10-14 і 2026-10-24, дати зняття NXP не публікує; APDU 7.2 покомандно не звірено — це eval-кіт; пробудження з power-down без clock-stretch на 400 кГц DS називає зрідка недостатнім (Table 14, виноска 4) — нас не стосується, поки SE за load-switch знеструмлюється повністю.
>
> ⊕ **2026-12-09 — SEMS Lite, одна з підстав uplift 2026-07-02, звірена з первинкою** (присуд 2026-07-02 НЕ переписано): «The generation of the secure SEMS Lite script to update the IoT applet is completely managed by NXP», розповсюдження — через акаунт EdgeLock 2GO (AN12907 Rev 1.2); власні апплети — лише варіант P. PQC у трьох документах NXP про SE051 (датащит, fact sheet, AN12907) не згадано, а білий папір NXP PQCWPA4 каже про нинішні ІС, що вони «unlikely to be able to run PQC algorithms with acceptable performance or even at all». Тож «страховка» 20–25-річного пристрою — оновлюваність апплета під контролем вендора, не постквантова дорога; вагу важить подання вибору SE (⊕ 2026-12-09 угорі §3.7).
>
> **AES-128 для LoRa лишається — але це тепер ВИБІР, не constraint:** ATECC мав HW-максимум 128; SE050 вміє 128/256. Тримаємо **AES-128-CCM** свідомо — golden-standard constrained-IoT (LoRaWAN/Zigbee/Thread/BLE), сумісність з LoRaWAN-fallback (ARCH.34) і **freeze-contract FW.2** (30-byte CCM packet, wire-rev2.2). CoAP-магістраль Queen↔Rails — AES-256-CBC (ключ у Queen Protected Flash, не в SE). **ARCH.42 AES-128-рішення СТОЇТЬ — змінилась лише SE-частина (ATECC→SE050).** Глобальний AES-128-патч (ARCH.42) чинний: `CRYP_KEYSIZE_128B`, `HardwareKey.aes_key_hex` (Tree=32 hex / Gateway=64 hex), HKDF info `"silken-aes-128-lora-key"`.
>
> **Чому НЕ ATECC (реверс рішення 2026-05-23):** ATECC обрали за ціною ($0.85 vs SE050 ~$2.40–3.25) під припущення **кастодіального** trust. True-DePIN перевертає логіку: ECDSA-рушій ATECC — **P-256 (secp256r1)**, не збігається з жодним ланцюгом (EVM=secp256k1, Solana/peaq=Ed25519; ⊕ Solana й peaq знято зрізом W5 — висновок далі стояв на цій кривій, див. ⊕ угорі §3.7) → не може тримати голос дерева. Ціна (founder: не проблема) поступається vision. **SE050 datasheet-verify** (Ed25519/EdDSA + monotonic counters + AES-128) → [`00_07` — SE050-MIGRATION](00_07_Action_Plan_Tracker).

> ✅ **SEC.6 ADR (2026-06-07) — SE050 soft-freeze + true-DePIN ladder.**
>
> **Soft-freeze:** SE050 footprint + I²C на PCB зараз, **DNP** (do-not-populate); populate на mass (>10k) post-FW.2. Пілот (≤100 / <10k) = Гілка A (RDP L1, канон-мінімум 03_06 §5; L2 — лише серія, ⚖️ §3.3). Асиметрія необоротності (B→A неможливо config-lock; A→B = PCB-респін) → закласти footprint = low-regret; **не** закласти = найдорожча помилка. [⊕ 2026-12-24: який саме футпринт — не вирішено: сімейство SE відкрито ⚖️ 2026-12-09, подання — до старту розводки HW.9 ([`00_07` SE050-MIGRATION](00_07_Action_Plan_Tracker))]
>
> **True-DePIN ladder («голос дерева»):** L0 custodial → L1 Queen-attest → L2 per-tree (SE050 Ed25519 + Merkle, energy-gated [⊕ 2026-12-22: чи ще energy-gated — мірка Б3 у [`05_02`](05_02_Proof_of_Growth_Pipeline)]). Повний ladder (рунги/гейти/статус/енергобюджет) — канон [`05_02` — Trust-origin ladder](05_02_Proof_of_Growth_Pipeline). §3.7 володіє лише SE/крипто-частиною (Slot-0 AES, Slot-1 Ed25519 keygen).
>
> **Що SE050 дає / межі:** дає **голос** (non-extractable Ed25519 = origin) + AES-128 tamper-storage (LoRa-ключ — лише в urban-варіанті: у baseline Slot 0 reserved, KEYL у Protected Flash обох гілок, SEC.14) + монотонні лічильники (FW.2 nonce + panic) + anti-clone serial + SHA/HMAC (печатку OTA з 2026-10-06 перевіряє MCU — Ed25519, [`03_06 §4`](03_06_Factory_Flashing_and_Key_Provisioning)). **НЕ замінює** ЗВТ-метрологію (точність/legal — STK.5) і slashing (економічний ризик — [`05_05 §3`](05_05_Slashing_and_Risk_Policy), знято зрізом W2 — третя нога skin-in-game механізму сьогодні не має; ⚫ `operator-bond`/BIZ.13 відкликано ⚖️ 2026-08-24, розбір — [`05_02` — Trust-origin ladder](05_02_Proof_of_Growth_Pipeline)). Голос + точні «вуха» + skin-in-game = довірений RWA.
>
> **Усі залишкові кроки (docs/firmware/code/honesty/eval-kit/L1-L2) занесено в** [`00_07` — SE050-MIGRATION](00_07_Action_Plan_Tracker). Cross-ref [`00_07` — SEC.6](00_07_Action_Plan_Tracker), [`00_07` — ARCH.43](00_07_Action_Plan_Tracker), [`00_07` — E.60](00_07_Action_Plan_Tracker).

**Контекст:** навіть з RDP Level 2, key extraction теоретично можливий через **side-channel attacks** (DPA, EM analysis) або **fault injection** (voltage/clock glitching). Для batches > 1000 одиниць — це attractive target. Виділений Secure Element зберігає ключ у tamper-resistant ASIC з вбудованим detection.

> ⚠️ **Нижче (§3.7 integration detail) — ATECC-legacy (2026-05-23), залишене як патерн provisioning-послідовності + історичне порівняння.** SE = **SE050** (callout угорі, SEC.6 ADR). SE05x-конкретика — object-model замість 16 slots, `Se05x`/`sss` API замість `atcab_*`, on-chip Ed25519 keygen, latency/power/footprint — при eval-kit + datasheet-verify → [`00_07` — SE050-MIGRATION](00_07_Action_Plan_Tracker).

**Кандидат (legacy): Microchip ATECC608B**

| Параметр | Значення |
|----------|----------|
| Інтерфейс | I²C (стандартний 100/400 кГц) або SWI (1-pin) |
| Slot capacity | 16 slots × 32–72 байти |
| Криптографія | ECC P-256, ECDH, ECDSA, AES-128, SHA-256, HMAC, KDF |
| Корпус | UDFN-8, SOIC-8 |
| Споживання | ~14 mA active, ~150 nA sleep |
| Робочий діапазон | −40 … +85°C ✅ (industrial) |
| Tamper-resistance | Active shield, voltage/temp/glitch detectors |
| Ціна (10k MOQ) | ~$0.60–0.80/unit |
| Datasheet | [DS40002239](https://www.microchip.com/atecc608b) |

**Архітектура інтеграції з STM32WLE5JC:**

```
                   ┌──────────────────────┐
                   │   STM32WLE5JC        │
                   │                      │
                   │   I²C1 (PB6/PB7)     │◀──┐
                   └────────┬─────────────┘   │
                            │                  │
                       I²C │ + GND, VCC        │
                            ▼                  │
                   ┌──────────────────────┐    │
                   │   ATECC608B          │    │
                   │                      │    │
                   │   Slot 0: AES key    │    │
                   │   Slot 1: ECC priv   │    │
                   │   Slot 2: device cert│    │
                   │   Slot 3: OTA pubkey │    │
                   └──────────────────────┘    │
                                                │
                   Provisioning через Backend  │
                   (один раз, на заводі) ──────┘
```

**Slot mapping (рекомендований):**

| Slot | Тип | Призначення | Read | Write |
|------|-----|-------------|------|-------|
| 0 | AES-128 key | ⚫ **RESERVED, НЕ пишеться** — post-SEC.14 (provisioning-only, 2026-07-03) KEYL лишається у Protected Flash в **обох** фабричних гілках; slot тримається під urban-варіант. Емісію Slot-0 з `SecureElementProvisioner` знято (присуд «Набір ключів Гілки B», [`03_06 §1`](03_06_Factory_Flashing_and_Key_Provisioning)) | ❌ never | ⛔ не мусить писатись (дзеркало з ✂️ — [`03_06 §1`](03_06_Factory_Flashing_and_Key_Provisioning) крок 4) |
| 1 | **Ed25519 private (SE050)** | **Голос дерева** — device-held non-extractable ключ, що підписує власну телеметрію (L2, Merkle-корінь — E.60); та сама крива покривала peaq/Solana DID-підпис (⊕ обидва знято зрізом W5). SE050 генерує keypair **на чипі**, експортує лише pubkey (backend не знає private → непідробно). Раніше P-256 (ATECC) — не міг (інша крива; ⊕ вона важила лише для ланцюгів, знятих зрізом W5) | ❌ never | On-chip keygen (factory) |
| 2 | Public key cert | X.509 device cert | ✅ open | Factory |
| 3 | Ed25519 public key | Копія публічного ключа печатки OTA кластера (FW.23, з 2026-10-06; доти — HMAC-ключ `K_ota`); runtime-перевірка бере ключ із Protected Flash (KPUB, [`03_06 §4`](03_06_Factory_Flashing_and_Key_Provisioning)), не з SE | ✅ open (не секрет) | One-time |
| 4–15 | Reserved | Future use (key rotation, new chains) | — | — |

**Ключові переваги перед RDP Level 2 (наявні):**

| Аспект | RDP Level 2 (поточне рішення) | + ATECC608B |
|--------|-------------------------------|-------------|
| Key storage | MCU Flash (SWD off) | Окремий ASIC (tamper-evident) |
| Side-channel resistance | Слабка (стандартний CMOS) | DPA-resistant by design |
| Glitch attacks | Mitigated через RDP-2 | Detected → ASIC self-erase |
| Key never exposed | ❌ Ключ в MCU SRAM під час `HAL_CRYP_Init()` | ✅ Шифрування виконується **всередині** ATECC; MCU отримує лише ciphertext |
| ECDSA/ECDH support | Software (slow on Cortex-M4) | Hardware accelerator (~50 мс/sign) |
| Cost impact | $0 | +$0.60/unit (10k MOQ) |

**API integration sketch (firmware):**

Заміна `HAL_CRYP_AESECB_Encrypt(...)` на ATECC608B-driven:

```c
// Замість HAL_CRYP_AESECB_Encrypt():
atca_status_t status = atcab_aes_encrypt(
    /*key_id=*/ 0,           // Slot 0
    /*key_block=*/ 0,
    plaintext,
    ciphertext
);
// Затримка: ~1.5 мс per block (vs ~10 µs HAL_CRYP). MCU лишається awake весь I²C-раунд.
// Чи прийнятно — залежить від ролі SE (per-packet vs provisioning-only), див. trade-off нижче
```

**Latency impact:** ATECC608B AES-ECB ~1.5 мс/блок vs ~10 µs MCU HAL_CRYP. За **енергією** на один 16-байтний LoRa пакет — нехтовно (числа нижче), але це тримає MCU awake ~1.5 мс/пакет замість ~10 µs — одна з осей trade-off «per-packet vs provisioning-only» (підрозділ нижче). Для CBC batch (50 × 16 байт = 800 байт) — додаткові ~75 мс на flush — прийнятно (CoAP flush триває кілька сек у будь-якому разі).

**Power impact** (cross-check проти канонічного Сценарію C, [`02_03 §9.6`](02_03_BQ25570_MPPT_Nano_Power) — active НЕ блокер, sleep-floor БЕЗ гейта перевертає баланс):
- **Active** (1.5 мс): 14 мА × 3.3 В = 46 мВт → ~69 мкДж/пакет на VOUT (~79 мкДж з VSTOR, η_buck 0.88). Проти Сценарію C: **≈0.5% LoRa-TX** (+14 dBm SF9, 12.79 мДж на VOUT на обраному фронтенді — ⚠️ ECB-ерний кадр 16 Б; під CCM 30 Б знаменник 17.55 мДж, тож частка лише падає, [`00_07`](00_07_Action_Plan_Tracker) ARCH.8) і **≈0.2% повного active-циклу** (29.33 мДж з RX-вікном і TCXO, [`02_03 §9.4`](02_03_BQ25570_MPPT_Nano_Power)); у годинному вимірі (1 TX/1.54 год) ≈0.05 мДж/год — дрібно, але запасу, у який це вписувати, Сценарій C більше не має: його точка беззапасна ([`02_03 §9.6`](02_03_BQ25570_MPPT_Nano_Power)). Проти 0.47 F EDLC (≈7 Дж) — не «вбивця іоністора». Per-packet active-енергія SE **мала** — і саме тому вона **не** головний критерій вибору ролі (див. підрозділ нижче). ⚠️ Не рахувати % проти «TX ~39 мДж» — то E_TX @ +22 dBm зі *списаного* сценарію ([`02_03 §9.4`](02_03_BQ25570_MPPT_Nano_Power)).
- **Sleep: 150 нА — НЕ нехтовно** (інверсія попередньої подачі, що спиралась на застарілий бюджет ~1.5 мкА): у канонічному Сценарії C (300 нА RTC-only) always-on SE = 150 нА × 3.3 В / η_buck 0.50 (нанострумовий режим) ≈ **3.6 мДж/год з VSTOR — а запасу Сценарій C не має зовсім (беззапасна точка, [`02_03 §9.6`](02_03_BQ25570_MPPT_Nano_Power))** → баланс ≈ −3.6 мДж/год на каденції C, supercap повільно розряджається. **Вимога-висновок:** SE сидить за load-switch гейтом (патерн TPS22860, як BME280 — [`02_01 §3.4`](02_01_Hardware_Architecture_and_BOM)); живлення лише в active-вікні. Сумісно з обома ролями: per-packet вмикає SE на кожен wake, provisioning-only — лише при ротації/фабриці. З гейтом sleep-внесок ~0.
- Числа — ATECC608B (порядок величини); **SE050 — paper-verified 2026-07-02** (таблиця datasheet-verify нижче): active той самий клас (AES-coproc 6.5 мА; PK/Ed25519 14.4 мА), але **сон СУТТЄВО гірший за ATECC-проксі — Deep-Power-Down 3–5 µA (НЕ 150 нА, ~20–30×)**, PD-I2C 450 µA → інверсія-висновок вище ПІДСИЛЮЄТЬСЯ: навіть DPD (≈10–16 µВт) більший за ВЕСЬ надлишок заряду Сценарію C (`E_gen − E_sleep` ≈ 6 µВт, [`02_03 §9.6`](02_03_BQ25570_MPPT_Nano_Power)), тобто баланс мінусовий і без жодного TX, load-switch = **повне зняття живлення**, не DPD-надія; головне eval-питання стає **cold-boot заряд** (датащит його не специфікує). Silicon-confirm при eval-kit ([`00_07` — SE050-MIGRATION](00_07_Action_Plan_Tracker)).

⊕ **2026-12-22 — мірка Б3 (три пункти вище НЕ переписано; рахунок машини, не присуд).** Сценарій C — бюджет вузла з харвестером і EDLC, а за ⚖️ Б3 ([`01_03 §4`](01_03_Node_Rulings)) ні того, ні того у вузлі немає: «запасу», який SE вичерпав би, і балансу, що йде в мінус, більше не існує — є ємність елемента (≈ 34 кДж для AA Li-SOCl₂), і кожен стік укорочує строк. Мірка сну — STOP2 1.07 мкА за паспортом, ціль — Standby ≈ 300 нА ([`00_00`](00_00_SSOT_Index)). Строк LS 14500 при кадрі щогодини (`ruby tools/firmware/primary_cell_life.rb i_leak_na=<нА>`; стелі моделі — в її шапці, хімію продукту не обрано):

| SE, увімкнений постійно | Стік | Строк у STOP2 з PVD, роки |
|---|---|---|
| немає | 0 | ≈ 36 |
| SE05x у DPD, typ / max — лише при 25 °C | 3 / 5 мкА | ≈ 26.5 / 22.5 |
| ATECC, max — до 55 °C, VCC ≤ 3.6 В, SDA/SCL біля рейок | 150 нА | ≈ 35.5 |
| ATECC, max — увесь діапазон −40…85 °C | 2 мкА | ≈ 29 |

⚠️ Останній рядок із SE05x не порівнювати: на морозі й у спеку паспорт SE05x числа для DPD не дає.

Отже «НЕ нехтовно» для 150 нА підстави вже не має, а SE05x зʼїдає запас строку елемента. Строк самого вузла він коротить лише тоді, коли елемент опускається нижче стелі кори ([`01_04 §5.5`](01_04_CODIT_and_Xylemointegration) — до 22.2 року для чинного радома; нова капсула її перерахує): з 5 мкА — ≈ 13.5 року при кадрі що 15 хв, ≈ 15.5 за ємності 1.65 А·год (−40 °C). Чи потрібен SE ключ живлення, тут не вирішено: прочитання машини 2026-12-09 — для SE05x лишається, для P-256-кандидата з наноамперним сном може бути непотрібним; це вхід подання вибору SE ([`00_07` — SE050-MIGRATION](00_07_Action_Plan_Tracker)).

**Footprint (PCB):**
- UDFN-8: 2×3 мм
- SOIC-8: 4×5 мм
- I²C: 2 GPIO (PB6/PB7) + 2 pull-ups (4.7 kΩ × 2)
- Загалом: ~3% PCB area для Soldier (KiCad layout у HW.9)

**Роль SE у LoRa-крипті: per-packet AES vs provisioning-only — trade-off [SEC.14 — ✅ RESOLVED 2026-07-03, §🗄️]**

> Це уточнення *всередині* Варіанту B, **не** перегляд ARCH.42. ARCH.42 зафіксував *AES-128-ключ у ATECC608B Slot 0*; окреме питання — *хто виконує шифрування кожного пакета*: сам SE щопакета, чи вбудований radio-AES STM32 з ключем у RDP-Flash — вирішене (Статус нижче: **provisioning-only**); аналіз залишено як обґрунтування.

Решта §3.7 (API sketch, latency/power) неявно припускає **per-packet ATECC AES** (`atcab_aes_encrypt()` на кожен LoRa-кадр). Це не єдиний шлях, і попередня подача «1.5 мс нехтовно / +0.1% ✅» приховувала справжню вісь. Енергія тут — хибний слід (вона мала з обох боків). Реальна вісь:

| | **Варіант B (поточний неявний): per-packet ATECC AES** | **Role-split: built-in AES + ATECC provisioning-only** |
|---|---|---|
| LoRa session-ключ живе | у ATECC Slot 0, **ніколи не залишає кремній SE** | у STM32 RDP-Flash (рівень захисту Гілки A для *цього* ключа) |
| Шифрування пакета | `atcab_aes_encrypt()` через I²C, ~1.5 мс, MCU awake весь раунд | вбудований radio-AES STM32WLE5JC, ~10 µs, inline |
| Роль ATECC | весь streaming AES **+** identity/attestation | **лише provisioning**: ECDH keygen, master/identity (Slot 1), device cert (Slot 2), публічний ключ печатки OTA (Slot 3), P-256 device-cert (НЕ peaq/Solana Ed25519) |
| Сильна сторона | LoRa-ключ DPA/EM-стійкий *by design* | SoC-AES створений саме для inline-LoRa; менше I²C failure-modes; latency ~10 µs |
| Ціна | +1.5 мс MCU-awake/пакет на вузлі, що спить 99% часу; +1 шина, що може відмовити | LoRa session-ключ не захищений на рівні SE (master/identity лишаються в ATECC) |

**Чому role-split легітимний:** уся цінність ATECC — «ключ не залишає ASIC», що *змушує* робити AES всередині SE. Якщо натомість прийняти, що LoRa session-ключ живе у RDP-Flash (Гілка-A рівень для одного цього ключа), то вбудований AES STM32 — швидший та ідіоматичний (radio-integrated CRYP саме для inline-LoRa), а ATECC робить те, у чому незамінний: асиметрику + tamper-resistant identity + provisioning. Per-device HKDF (03_06 §2) гарантує: екстракція LoRa-ключа з одного вузла **не** компрометує мережу.

**Чому per-packet (Варіант B) теж defensible:** для urban / high-value розгортань, де фізичний доступ до вузла ймовірний, tamper-resistance *самого LoRa-ключа* може бути вартий 1.5 мс. Це рішення про threat model, а не технічна необхідність.

**FW.2-CCM зміщує дефолт ще далі в бік provisioning-only:** trade-off вище зважено в ECB-рамці (`atcab_aes_encrypt`, ~1.5 мс/блок). FW.2 переводить inline-шлях на **AES-128-CCM** (`CRYP_AES_CCM`) — режим, для якого radio-AES SoC і створений (один inline-прохід, апаратний). Ганяти кожен CCM-кадр через I²C у SE per-packet — **важче** за ECB-число вище (CCM = encrypt + CBC-MAC, два проходи + nonce/MIC-менеджмент через шину). **Datasheet-verify 2026-07-02 радикалізує це до факту: SE050 ВЗАГАЛІ НЕ МАЄ CCM/GCM on-chip** (DS Rev 3.3 Table 2 «AES Modes: CBC, ECB, CTR») — per-packet FW.2-CCM через SE050 = не «повільніший виклик», а **композиція кількох APDU** (CTR-encrypt + CMAC) власноруч. Тобто прихід CCM не просто лишає built-in AES ідіоматичним, а **підсилює** provisioning-only-дефолт уже не смаком, а апаратним фактом; per-packet SE лишається опцією лише для urban/high-value threat-model (і там чесніше дивитись на **SE051** — applet 7.x має CCM/GCM on-chip).

**Статус:** SEC.6 (чи заводити SE + який) → **RESOLVED 2026-06-07: SE = SE05x, soft-freeze + true-DePIN ladder (ADR угорі §3.7; baseline SE051C2 — callout 2026-07-02)**. [⊕ ⚖️ 2026-12-09: питання SEC.6 «який SE» знову відкрите — підставу зняв W5, SE05x — кандидат; подання — [`00_07` SE050-MIGRATION](00_07_Action_Plan_Tracker), ⊕ угорі §3.7.] SEC.14 (роль *per-packet* vs *provisioning-only*) → **RESOLVED 2026-07-03 (founder): provisioning-only = design-default** для forest-baseline. Вирішальні осі — СЕ-агностичні (тримаються і з CCM-on-chip SE051, коли APDU-композиційний аргумент розчинився):

1. **Load-switch-інверсія** (Power impact вище): per-packet = cold-boot SE щоциклу, а cold-boot заряд датащитом **не специфікований** — незв'язаний невідомий на найтугішому бюджеті системи; provisioning-only тримає SE знеструмленим у steady-state.
2. **FW.17-ратчет** рахує K_{v+1} на MCU (§3.8 freeze-contract, golden-KAT обабіч) → session-ключ **MCU-резидентний за дизайном**; per-packet вимагав би переносити ратчет у SE05x або ключ однаково транзитить I²C.
3. **Двоключова модель FW.2 (в)** (§3.1) уже обмежила blast-radius: KEYL per-device HKDF → злам 1 вузла ≠ мережа.
4. **Латентність/ідіом:** inline radio-AES ~10 µs vs мс-клас T1oI2C APDU-раунд (MCU awake увесь раунд) на вузлі, що спить 99%+ часу.
5. **L2-форма:** SE = орган **ідентичності** (рідкісні Ed25519-підписи: тижневий Merkle-корінь, provisioning, атестація), CRYP = орган потокової симетрики.

**Наслідки рішення:** KEYL лишається у Protected Flash в **обох** фабричних гілках ([`03_06 §1`](03_06_Factory_Flashing_and_Key_Provisioning) — Гілка B стає «Гілка A + identity-chip»; graceful degradation: мертвий SE ≠ мертва телеметрія); SE Slot 0 (AES) = **reserved**, populate лише в задокументованому **urban/high-value варіанті** (per-packet; з SE051-baseline CCM on-chip він нативний); ARCH.42-формула «AES-128-ключ у Slot 0» щодо LoRa session-ключа **superseded** цим рішенням (сам вибір AES-128 — стоїть). Eval-residual звузився з «обрати роль» до **silicon-confirm** чисел обраної ролі (cold-boot заряд, T1oI2C латентності) → SE050-MIGRATION. Cross-ref [`00_07` — SE050-MIGRATION](00_07_Action_Plan_Tracker) (SEC.14 — §🗄️ архів).

**Розглянуті SE-чипи (історичне порівняння; SE050 обрано — true-DePIN, ADR угорі §3.7):**

| Чіп | Виробник | Особливості | Висновок |
|-----|----------|-------------|----------|
| **SE050** | NXP | Ed25519/EdDSA + AES-128/256 + monotonic counters + secure storage (суперсет ATECC) | ✅ **Обрано** (SEC.6) — єдиний з non-extractable Ed25519 = голос дерева |
| **ATECC608B** | Microchip | Зрілий ecosystem, ESP/STM32 libraries, AWS IoT default; **ECC = P-256 only** | Відхилено (P-256 ≠ голос дерева); slot-provisioning-патерн reusable для SE050 |
| **STSAFE-A110** | STMicroelectronics | Same vendor як STM32 → unified CubeMX toolchain; **ECC = P-256 only** | Відхилено (P-256 ≠ голос дерева) |
| **OPTIGA Trust M** | Infineon | TPM 2.0 features, X.509 PKI heavy; P-256/384 | Overkill + без Ed25519 |
| **NXP A71CH** | NXP | EOL announced 2024 | ❌ Не використовувати |

**Чинне: сімейство SE не обрано** (⚖️ 2026-12-09, ⊕ угорі §3.7), SE05x — кандидат. Рядок, що стояв тут («Обрано: SE050 … лише SE050 його вміє (решта — P-256-only)»), і «✅ Обрано» в таблиці описують стан 2026-06-07. Послідовність провіжну — [`03_06 §1`](03_06_Factory_Flashing_and_Key_Provisioning), подання й залишки — [`00_07` — SE050-MIGRATION](00_07_Action_Plan_Tracker); paper-половина datasheet-verify SE050 — нижче.

⊕ **2026-12-09 — «лише SE050 його вміє (решта — P-256-only)» більше не правда** (таблицю вище НЕ переписано, рядок під нею згорнуто 2026-12-24; витяги первинок — корпус естафет, `handoff/2026-12-09_se_primaries/`): non-extractable Ed25519 мають STSAFE-A120 (DS14609 Rev 3: «On-chip key pair generation», «Edwards 25519»; pure Ed25519 датащит стверджує для перевірки, а підпис — «a remote host challenge or a data hash»; 2.7–5.5 В; на сторінці ST — «Available until: 01/2035», знімок 2026-12-09) і Microchip TA101 («Ed25519 – EdDSA sign, verify and KeyGen Supported Modes: Pure, CTX, PH»; 2.7–5.5 В). Рядок STSAFE-A110 — «NIST or Brainpool 256-bit and 384-bit», не «P-256 only» (Ed25519 у нього немає — висновок рядка стоїть). Для нових розробок Microchip радить ATECC608C, не 608B (ATECC608C Summary Data Sheet DS40002513B). Після W5 відкинуті за «P-256 ≠ голос дерева» знову в полі — вибір відкрито (⊕ 2026-12-09 угорі §3.7).

#### SE050 datasheet-verify — paper-половина (2026-07-02) [📐 paper-verified · silicon-confirm → eval-kit]

> Звірено посторінково проти **SE050 DS Rev 3.3** (док. 504933; Table 2/11/12/13/14), FIPS SP 140sp3840, AN12436 (через індекс), DigiKey (ціни = зріз 2026-07-02). Замінює ATECC-проксі-плейсхолдери цього §; числа кремнієво підтверджуються на eval-kit.

| Факт (paper-verified) | Значення | Наслідок для нас |
|---|---|---|
| **AES-режими on-chip** | **CBC / ECB / CTR — CCM/GCM НЕМАЄ** (Table 2) | per-packet FW.2-CCM ≠ один виклик → SEC.14 provisioning-only підсилений апаратно; CCM/GCM вміє **SE051** (applet 7.x) |
| **Струми** (Table 12) | active: PK-coproc (Ed25519) **14.4/16.1 мА** typ/max · AES-coproc 6.5/7.5 мА · CPU 4.4/7 мА · concurrent max 19 мА; сон: **DPD 3/5 µA** · PD-I2C 450/500 µА · PD-ISO7816 430/480 µА | «150 нА sleep» = хибний ATECC-проксі (~20–30×); load-switch = повне зняття живлення (Power impact вище) |
| **Ed25519 по варіантах** | конфіг **C** (єдиний з A/B/C/D), **E** (applet 7.2), SE051; **SE050F (FIPS): Ed25519 ВІДСУТНІЙ у approved-режимі** (FIPS SP Table 7 — лише ECDSA P-криві/RSA) | F-варіант відпадає для «голосу дерева»; цифра 1/2 у назві = температурний клас (2 = −40…105 °C), не крипто → ліс = **C2 / E2** |
| **Object-model** | динамічна ФС **50 kB** (100 M write / 25 р.): Symmetric/ECC/RSA/HMAC key · Binary · UserID · **Counter 1–8 B, inc-only** · PCR; policy per-object; T1oI2C @ 0x48, HS 3.4 МГц (clock-stretch) | «Slot 4–15 reserved» ATECC-патерну не існує як обмеження — об'єкти іменовані, ліміт = пам'ять |
| **Wake vs cold-boot** | wake-from-PD 67/97 µs (Table 14); Flash program 2.3 мс (Table 13); **cold-boot з повного вимкнення — НЕ специфіковано** | за load-switch SE щоразу холодний → **cold-boot час+заряд = головне eval-питання** (може стати домінантою бюджету) |
| **Ціна** (DigiKey, зріз) | SE050C2HQ1/Z01SDZ: **$4.50/1 · $2.84/100 · $2.50/1k**; сток ~20k, HX2QFN20 3×3 мм | плейсхолдер «$2.40–3.25» тримається лише @1k+ |
| **Eval-kit** | **OM-SE050ARD-E** (SE050E — найчистіший EdDSA-шлях, Arduino-header → Nucleo) + опц. OM-SE050ARD (C-конфіг = mass-BOM дефолт); **НЕ** -F | 👤 замовлення (SE050-MIGRATION) |
| **Host-стек** | Plug&Trust **nano-package**: bare-metal ок (клейм ~10 kB), портів під STM32WLE5 нема (I²C-shim наш); **mbedTLS-ALT дає лише ECDSA-sign** → EdDSA через `sss`/`Se05x` API; ліцензії mixed (nano = Apache-2.0, звірити per-file) | інтеграційні residuals → SE050-MIGRATION |
| **SE051 paper-verify** (DS Rev 1.4, док. 577314, Table 1/10/11) | AES **CBC/ECB/CTR/GCM/CCM** ✅ · струми **≡ SE050** (comm 3.0/3.7 мА · AES 6.5/7.5 · asym 14.4/16.5 · **DPD 3/5 µА** · PD-I2C 450/500 µА) · HX2QFN20 · I²C 0x48 HS 3.4 МГц (clock-stretch дефолт OFF → 1 МГц без stretch) · T1oI2C + GPC_SPE_172 авто-детект · **SEMS Lite** (польові applet-апдейти; security-upgrades = commercial agreement) · **PERSO** (45→101 kB) · TRNG SP800-90B · IEC62443-4-2 · конфіги A/C/P (+W UWB), temp-класи ті самі | **BASELINE (founder 2026-07-02): SE051C2**; SE050C2 = fallback — спільна платформа/footprint, перемикання до BOM-freeze безболісне (⊕ 2026-10-14: `SE050C2` у NXP — NRND, ⊕ у врізці baseline-uplift вище; ⚖️ про фолбек — [`00_07` SE050-MIGRATION](00_07_Action_Plan_Tracker)) |

⊕ **2026-10-24 — рядок «AES-режими on-chip: CCM/GCM НЕМАЄ» звірено проти DS Rev 3.3 і правдивий для конфігурацій A/B/C/D/F (applet 3.x), не для E** (таблицю вище НЕ переписано): DS Rev 3.8 (док. 504938) Table 2 і AN12436 Rev 2.4 Table 1 дають CCM/GCM — а з ними GMAC і Curve448 — лише конфігурації **E** (applet 7.2, нове покоління SE050). Рядки «Eval-kit» і «Ціна» вище — про C: `OM-SE050ARD` (C-конфіг) більше не кіт фолбека, кіт E — `OM-SE050ARD-E`, уже в eval-парі; ціна й сток E2 тут не звірені. Наслідок «SEC.14 provisioning-only підсилений апаратно» стоїть для C, а для E тримається не залізом, а роллю: SE поза runtime-шляхом, CCM на вузлі робить CRYP MCU. Фолбек відтепер E2 — ⊕ ⚖️ 2026-10-24 під присудом baseline-uplift вище.

⊕ **2026-12-09 — рядок «Host-стек» звірено з кодом пакетів NXP** (таблицю вище НЕ переписано): nano-package (Apache-2.0) EdDSA-підпису не експортує — є `Se05x_API_ECDSASign`, немає `Se05x_API_EdDSASign` (константи Ed25519 стоять лише в `se05x_types.h`); EdDSA-підпис несе mini-пакет `NXP/plug-and-trust` (SPDX BSD-3-Clause, визначення `Se05x_API_EdDSASign` — `se05x_APDU_impl.h`; збірки `07_02` і `SE050_E` у пакеті є); хост-крипто: SCR пакета перелічує mbedTLS 2.28/3.6 (Apache-2.0), OpenSSL 1.1 (OpenSSL License) і OpenSSL 3.x (Apache-2.0), а README — «As of now only OpenSSL is supported» і автентифікацію (SCP03) лише на OpenSSL; mbedTLS-шлях SCP03 і ліцензійна сумісність хост-крипто з AGPL-прошивкою — звірити (eval · `legal-business`). Для `EdDSAVerify` NXP вимагає переставити байти r і s («both r and s need to be byte swapped» — коментар у mini-пакеті); чи те саме з виходом `EdDSASign` перед Monocypher чи Ruby-верифікатором — звірити на eval.

**Open-for-eval (папери НЕ закрили):** cold-boot час+заряд (обидва чипи — платформа спільна) · латентності Ed25519-sign / AES-APDU через T1oI2C · applet-3.x EdDSA erratum (Errata sheet недоступний онлайн) · **ціна/сток SE051C2** (DigiKey — звірити при замовленні; SE050C2 = $2.50/1k відомий) · AN12973 конфіг-деталі SE051 A-vs-C · наявність офіційного OM-SE051ARD (fallback = Mikroe SE051 Click) · pin-звірка SE050↔SE051 при KiCad footprint · точний nano-package footprint на Cortex-M.

**Factory Flashing impact — дім [`03_06 §1`](03_06_Factory_Flashing_and_Key_Provisioning), тут НЕ дублюється.**

> 🏠 **One-Home:** послідовність провіжну (обидві гілки), запис слотів, порядок lock-ів і подвійний lock живуть у [`03_06 §1`](03_06_Factory_Flashing_and_Key_Provisioning). Тут лишаються **latency / power / cost** ATECC-патерну — [`03_06`](03_06_Factory_Flashing_and_Key_Provisioning) явно називає їх дзеркалом із домом ТУТ.
>
> ⛔ **Не відтворювати тут крокову послідовність провіжну — виміряно й відкинуто.** Дві копії розійшлись на найдорожчій осі, яку тільки має цей тракт: **чи AES-ключ їде мережею**. Дім відповідає ні («Жоден ключ не летить мережею»; провіжн — **host-side one-pass [FW.54]**, без network round-trip; `SLOT 0 (AES LoRa)` пост-SEC.14 не пишеться — емісію знято, SE050-MIGRATION), і §3.2 цього ж файла каже те саме `(Zero-Trust: aes_key НЕ повертається у відповіді)`. **Копія крокового опису тут не має чим лишатись правдивою, тож її місце — у [`03_06 §1`](03_06_Factory_Flashing_and_Key_Provisioning), і лише там.**
**Дорожня карта:**

- [ ] 👤 SE050 footprint + I²C placement у KiCad floorplan (soft-freeze DNP — ADR угорі §3.7) — дім роботи [`00_07` — HW.9](00_07_Action_Plan_Tracker) (PCB layout) ⊕ ⚖️ 2026-12-09: сімейство SE не обрано — футпринт за поданням вибору SE до старту розводки ([`00_07` — SE050-MIGRATION](00_07_Action_Plan_Tracker); ⊕ угорі §3.7)
- [x] 🤖 (SEC.14) Перефреймувати latency/power → чесний trade-off «per-packet AES vs provisioning-only» — ✅ Виконано (підрозділ вище): енерго-аргумент перевірено = малий, але не вирішальний; справжня вісь = tamper-resistance LoRa-ключа ⟷ latency/ідіом; role-split альтернатива подана
- [x] 🤖 (SEC.14, 2026-06-12) Cross-check проти Сценарію C ([`02_03 §9.6`](02_03_BQ25570_MPPT_Nano_Power)) — точні %: active ≈0.5% TX / ≈0.2% циклу / ≈3% годинного запасу (підтверджує «малий»; ⚠️ з обраним фронтендом запасу в точці C немає — [`02_03 §9.6`](02_03_BQ25570_MPPT_Nano_Power), тож висновок про load-switch нижче лише міцнішає); **знахідка-інверсія**: always-on sleep 150 нА ≈ 3.6 мДж/год > запас Сценарію C → **load-switch гейт SE обов'язковий** (Power impact вище; стосується обох ролей) [⊕ 2026-12-22: Сценарію C за Б3 немає — ⊕ під Power impact]
- [x] 👤 (SEC.14) Роль SE обрано — ✅ RESOLVED 2026-07-03: **provisioning-only** design-default (Статус вище); eval-residual = silicon-confirm чисел → [`00_07` — SE050-MIGRATION](00_07_Action_Plan_Tracker)
- [x] 🤖 Update 03_06 §1 Factory Flashing pipeline з SE-варіантом — ✅ Виконано: 03_06 §1 розділено на Гілку A (Protected Flash, TRL 6/7) та Гілку B (ATECC608B/STSAFE-A110, mass production > 10k); додано двошаровий defense-in-depth (data zone lock + RDP), latency/power/cost impact, criteria для вибору гілки, та irreversibility note (B → A неможливо)
- [ ] 🤖 Інтеграція з Backend `HardwareKeyService` (генерація SE-identity keypair + cert) — eval-kit-gated, Гілка B → [`00_07` — SE050-MIGRATION](00_07_Action_Plan_Tracker)
- [ ] 🤖 (лише якщо колись обрано urban/high-value варіант) drop-in `Crypto_AES_Encrypt_Block()` SE-шлях за `#define USE_SECURE_ELEMENT` — **N/A для forest-baseline** (SEC.14 provisioning-only: LoRa AES = HAL_CRYP завжди)
- [ ] 👤 Eval-пару SE зараз не купуємо (⚖️ founder 2026-11-16 «можемо відкласти»); чи замовляти її до подання вибору SE — питання самого подання. Склад, якщо замовляти: **SE051-кіт** (звірити офіційний OM-SE051ARD; fallback = Mikroe SE051 Plug&Trust Click) + **OM-SE050ARD-E** companion для порівняльного bench (**НЕ** -F — FIPS-режим без Ed25519) — baseline-рішення й обґрунтування в datasheet-verify таблиці вище → [`00_07` — SE050-MIGRATION](00_07_Action_Plan_Tracker)
- [ ] 👤 Прийняти final BOM рішення перед першим mass production batch (>1000 unit)

**Чи потрібен вузлу SE узагалі — відкрите питання** (⚖️ 2026-12-09; пріоритет і подання — [`00_07` — SE050-MIGRATION](00_07_Action_Plan_Tracker)). Доти ключ стереже RDP: пілот — L1, серія — L2 (§3.3, §3.6).

---

### 3.8 [FW.17] Hash-Ratchet ротація LoRa-ключа (freeze-contract; активація gated)

**Статус:** 🟡 host-готово (2026-06-10) — примітив, wire-кадр і версійна дисципліна freeze-contract'нуті обабіч (golden-KAT byte-parity: `firmware/test/test_key_ratchet.c` ↔ `spec/services/cryptography/key_ratchet_spec.rb`); **інтеграція написана обабіч (2026-06-11), інертна за трьома гейтами** (residual нижче). Закриває механізм «Відсутній Механізм Ротації Ключів» (нарація ризиків — блок у відкритих питаннях вище).

**Принцип.** Ключ ніколи не летить ефіром: backend командує лише «дожени версію N», обидва кінці синхронно деривують наступний ключ. Один крок ratchet'а — KDF in Counter Mode за NIST SP 800-108 (i=1, Label, Context=DID, L=128):

```
K_{v+1} = HMAC-SHA256(key = K_v,
                      msg = 0x01 ‖ "silken-lora-ratchet-v1" ‖ 0x00 ‖ DID_be4 ‖ 0x0080)[0..15]
```

Примітив — pure-C `Silken_Hmac_Sha256` (FW.30: апаратного SHA на WLE5 нема; AES-self-encrypt зі старого ескізу відкинуто — нестандартна конструкція без потреби, коли SHA256 вже відвантажено). DID у Context розводить ланцюги пристроїв зі спільним постачанням. Доми коду: `firmware/common/key_ratchet.h` ↔ `Cryptography::KeyRatchet`.

**Wire — `CMD_ROTATE_KEY` `0x9E` (опкод-карта [`03_01 §4.5а`](03_01_Firmware_Lifecycle_and_DMA)):** з 2026-09-29 — адресний CCM-кадр §2.5 `[0x9E][DID:4][DLFC_lsb:2][CCM(target_version:u16le)][MIC:8]` = 17 байт; тіло розпаковує `Dl_Cmd_Rotate_Target`, ціль судить `Key_Ratchet_Steps`. Доти — каркас 0x9A `[0x9E][len_le:2 = 4][target_version:u16le][crc16_le:2]` = 7 байт (golden `9E 0400 0300 5C48`): прошивка його більше не приймає, а будівник у Rails — `Downlink::CommandFrame.rotate_key`: ПОПЕРЕДНІМ ключем вузла, з DLFC, виданим у `rotate!`.

**Версійна дисципліна:** `u16` monotonic; advance лише вперед (replay/rollback → відмова) і стрибком ≤ `KEY_RATCHET_MAX_JUMP = 8` (CPU-bound: 1 крок = 1 HMAC; runaway-таргет зіпсутого кадру нешкідливий). Target — абсолютний, тож пропущені команди доганяються наступною.

**Persist (узгоджено з [`03_01 §2.3.1`](03_01_Firmware_Lifecycle_and_DMA)):** у Flash-KV їде **лише версія** (ключ `0x13 FW17_KEYVER`) — журнал append-only, і старі записи не сміють тримати ключового матеріалу. Boot: `K_current = ratchet^v(K0)` з Protected Flash (FW.1); v HMAC-кроків на boot — мікросекунди навіть на сотнях версій.

**ACK без окремого каналу:** backend ротує `HardwareKey` при dispatch'і команди (новий ключ; старий → `previous_aes_key_hex`, Dual-Key Grace 03_06 §2) → перший кадр, чий **MIC** пройшов новим ключем, = неявний per-device ACK (`clear_grace_period!`); доти CCM-шлях приймає й кадр попереднім (`TelemetryUnpackerService#decrypt_ccm_with_grace`, 2026-09-27). Закривати на ПЕРШОМУ кадрі безпечно для пари «вузол ⟷ бекенд», і лише завдяки порядку на пристрої: Солдат перемикає ключ **після** запису версії у Flash-KV (`Key_Ratchet_Commit`, `key_ratchet.h`), тож кадр новим ключем означає, що й boot відтворить новий. ⚠️ Для кадрів, які вже чекали мережі, — ні: бэклог кільця Королеви приходить ПІСЛЯ живих кадрів, тож після аварії звʼязку перший живий закриває grace, а старші за нього, зашифровані попереднім ключем, падають на MIC (крім тих, що приїхали тим самим конвертом: його розбирають у порядку пристрою — спершу кадри попереднім ключем, далі за номером [FW.2, 2026-12-24]) — рядки втрачено (сирі байти лишаються в лозі для `keys:probe_epoch`), і горить P0 `sn-alert-ccm-mic-fail` на чесному дереві. Сьогодні це закрито гейтами; лік — передумова активації ([`00_07`](00_07_Action_Plan_Tracker) FW.17). ⚠️ Re-provision відкриває такий самий grace, а гейтів ратчета не питає: для нього втрата оживає разом із CCM і кільцем ARCH.35. ⛔ Зворотний порядок («ключ у RAM, запис потім» — так було до 2026-09-27) при проваленому записі давав вузол, що шле новим ключем до першого power-cut'а, а потім повертається на старий, уже забутий бекендом: глухий вузол, лік — SWD-візит. Без змонтованого KV вузол не ротується взагалі (лишається на старому ключі, бекенд тримає grace). ⚠️ Королеви цей ACK не стосується: її AES-CBC без MAC розшифровується будь-яким ключем, тож «розшифрувалось» ключа не підтверджує — її grace закриває re-provision ([`03_06 §2`](03_06_Factory_Flashing_and_Key_Provisioning), `HardwareKey#coap_binary_key`). Cluster-wide ротація = батч per-device команд; «cluster ACK» = усі grace-вікна кластера закриті.

**Чесна модель загроз:**
- ✅ **Backward secrecy** — головна регуляторна цінність (NIST SP 800-57 / GDPR / ISO 27001): витік `K_v` (DB-leak бекенда) не відкриває попередні ключі й записаний раніше трафік.
- ⚠️ Майбутні ключі з `K_v` похідні (hash-ланцюг) — відновлення після компрометації задумане як re-provisioning (SEC.3) або ECDH-alt (нижче). Ratchet ≠ compromise recovery. ✅ **Перший шлях існує з 2026-09-28 — re-provision у нову ЕПОХУ ключа** (врізка під цим списком, реалізовано): сесія пише корінь K0_e, не виводжуваний зі злитого K_v, і свіжий журнал Flash-KV, тож розсинхрону «корінь у KEYL ⊥ версія в журналі» за побудовою немає. Межі: серійна L2-плата re-provision не приймає взагалі (§3.3), а компрометацію MASTER епоха не лікує (врізка ↓, найслабша ланка).
- ⚠️ Фізичний витяг `K0` з пристрою дає весь ланцюг — захист сьогодні = RDP2 (§3.6); справжнє закриття = SE050 non-extractable + HW monotonic counter (§3.7, рунг L2). `K0`-rederive свідомо обрано замість erase-old-key: append-only Flash-KV не вміє гарантовано стирати, а Protected Flash не перезаписується без unlock.
- 🔴 **Активаційні gates (уточнено 2026-07-03, разом з FW.2 (в)):** (i) ✅ **MAC-downlink — закрито 2026-09-29 реалізацією downlink-wire-ревізії (§2.5):** `0x9E` — адресний CCM-кадр сесійним ключем вузла, а 16-байтний ECB-шлях команд не приймає зовсім. CCM-фліп аплінку цього гейта не знімав і не знімає — зняла саме ревізія. (ii) ✅ **DID-таргет — закрито тією ж реалізацією:** DID відкритий в AAD і під MIC, Королева стріляє кадр лише услід за голосом цілі ([`03_02 §5б`](03_02_Queen_Gateway_Firmware)), а сусід, що почув чужий кадр, відкидає його ще до криптографії. До ревізії кадр чули всі, хто випадково слухав, і сусід ротувався б у розсинхрон із backend'ом. (iii) ✅ **ЗНЯТО двоключовою моделлю (FW.2 (в))** — колишня прихована несумісність «перша ротація робить downlink вузла нечитним назавжди» (ратчет ротував ЄДИНИЙ ключ, який обслуговував і RX; Queen не ротується) зникла конструкцією: ратчет ротує **лише session KEYL**, амбієнтний KEYB недоторканий (`MX_CRYP_Init` після Advance повертає bcast). До активації інтеграція інертна за трьома гейтами — реле Королеви `FW20_Q2_CMD_RELAY_ENABLED` і двома дзеркальними: firmware `FW17_RATCHET_ENABLED 0` (компайл-флаг у `main.c`, патерн `FW2_CCM_ENABLED`) + backend ENV `FW17_RATCHET_DOWNLINK_ENABLED` (закритий гейт → `RatchetGateClosedError` ДО будь-якої зміни БД; видача перевіряє той самий гейт удруге — `Downlink::PendingQueueService#key_rotation_payload`). Гейти чекають саме FW.2 CCM: в ECB-ері LoRa-шар знімає Королева, Rails ключа вузла не бачить, тож grace ротації не закрилось би ніколи, а `0x9E` перевидавався б на кожному poll'і.


> ⚖️ **Re-provision дерева і відновлення після компрометації — ОДНА процедура, ратифіковано founder 2026-09-28 за рекомендацією** (робочий аркуш — [`reprovision_and_recovery`](protocols/hardware/reprovision_and_recovery.md); нога реалізації — [`00_07` — FW.17](00_07_Action_Plan_Tracker)). **Кожен re-provision піднімає ЕПОХУ ключа:** `K0_e` = HKDF(master, salt = DID, info = `silken-aes-128-lora-key` для e = 0 — бітово сьогоднішній ключ — і `silken-aes-128-lora-key:e<N>` для N ≥ 1). Конвеєр пише KEYL = `K0_e` і свіжий образ журналу Flash-KV на сторінки 122–123, де `0x15` = `clusters.ota_version_hiwater` і якір FC `0x14` = 1 (з 2026-10-05, [`00_07`](00_07_Action_Plan_Tracker) SEC.41; версії ратчета немає → вузол на `K0_e`, v = 0). Бекенд у тій самій транзакції: `epoch` + 1, `key_version` = 0, `aes_key_hex` = `K0_e`, grace старим ключем до першого MIC новим, смуга FW.8 = дефолт, DLFC downlink-ревізії (§2.5) = 0; епоха входить у ключ анти-повтору CCM. ✅ **Реалізовано 2026-09-28:** `HardwareKeyService.derive_lora_key(…, epoch:)` · `FactoryFlashing::Session#reprovision_tree_key!` (dry-run епоху лише планує — піднята без прошитого чипа, вона оглушила б вузол) · `FactoryFlashing::FlashKvImage` (golden-пін обабіч із `firmware/test/test_flash_kv.c`) · епоха в ключі анти-повтору (`TelemetryUnpackerService`); гард `guard_ratcheted_reprovision!` знято. ⚠️ Реалізація знайшла дві речі, яких робочий аркуш не називав: grace після re-provision має версію 0, і `Downlink::PendingQueueService` читав би його як незавершену ротацію, будуючи `0x9E` версії 0, якої `build_rotate_key_block` не приймає, — тож ротацією тепер вважається лише grace з `key_version` ≥ 1; а кадр, що пройшов ПОПЕРЕДНІМ ключем під таким grace, належить старій епосі (`HardwareKey#previous_key_epoch`). DLFC (§2.5) обнуляється тим самим рухом, щойно зʼявиться колонка. ⊕ Колонка є (`hardware_keys.downlink_frame_counter`), і re-provision обнуляє її тією ж транзакцією (`FactoryFlashing::Session`).
>
> **Підстава.** Одна форма закриває три речі. (1) Розсинхрон «корінь у KEYL ⊥ версія в журналі»: журнал стирається, версії немає. (2) Повтор нонса CCM: анти-повтор бекенда — ковзне вікно на (DID, епоха) у Postgres без строку давності (з 2026-10-05, [`00_07`](00_07_Action_Plan_Tracker) SEC.40; доти — кеш `Rails.cache` із TTL 25 год, після якого повтор нараховував бали вдруге), а межу пристрою тримає Flash-KV `0x14`. Стерти журнал зі старим ключем означало б дати вузлу почати FC заново під тим самим ключем; новий ключ робить простір нонсів свіжим. (3) Відновлення після компрометації: корінь нової епохи не виводиться зі злитого K_v, а детермінізм від master лишається — ключ відновлюється з master і епохи в БД. ⚠️ Подана підстава називала кеш «Redis»; адверсарне рев'ю того ж дня виправило, і висновок від цього лише міцніший.
>
> **Ціна.** Колонка `epoch` на `hardware_keys`; Ruby-будівник образу журналу з golden-піном проти `flash_kv.c`; стирання 122–123 у конвеєрі; кожен re-provision — новий ключ і втрачені пороги FW.8 (повертає downlink; ⊕ 2026-10-10: порогів FW.8 на вузлі більше немає — FW.66, тож ця частина ціни зникла). **Найслабша ланка.** Проти компрометації MASTER епоха безсила — лишається ротація master і перепровіжн флоту (ця стеля була й до присуду); відкат БД відкочує епоху — лік той самий DR-крок, що й для DLFC ([`06_06`](06_06_Disaster_Recovery_and_Backup); ✅ 2026-09-29: [`06_06 §5.8`](06_06_Disaster_Recovery_and_Backup), пробне розшифрування `rake keys:probe_epoch`). **Відкинуто:** корінь K0 без епохи · читання версії через SWD · випадковий ключ (втрата БД = глухий флот) · ECDH-L2 (його ще немає).

**ECDH-alt (ADR):** Curve25519-обмін при provisioning дає *незалежну* ротацію (компрометація поточного ключа не тягне майбутніх), але потребує asymmetric-церемонії на M4 + key transport. Рішення: ratchet зараз (симетрія, нуль нових примітивів), ECDH — природно разом із SE050-L2 (ECDH усередині SE).

**Інтеграція ✅ (2026-06-11), за гейтами:** `key_version` колонка `HardwareKey` + ратчет-гілка `HardwareKeyService#rotate!` для Tree (Gateway лишається на випадковому ключі: доставка = re-provision SEC.3; legacy `sys/key_update` — слав КЛЮЧ ефіром, не мав firmware-споживача і викликав `ActuatorCommandWorker` з чужою арністю — **видалено**) + доставка 0x9E poll-деривацією з відкритого Grace (`Downlink::PendingQueueService#key_rotation_payload`; push-воркер 0x9E знято — Королева не слухає, [`00_07`](00_07_Action_Plan_Tracker) FW.60) + Soldier-гілка `0x9E` у `main.c` (з 2026-09-29 — спільний CCM-шлях адресних команд §2.5: RX-вікно лише відкриває кадр → КЕНОЗИС ставить ціль → `Key_Ratchet_Commit` — версія у Flash-KV, ПОТІМ ключ і re-key CRYP, і лише після успіху DLFC (⚖️ 2026-09-29, §2.5); порядок пінить `test_key_ratchet.c`, голий `Key_Ratchet_Advance(` у Солдаті червонить `make -C firmware/test key_ratchet`) + mount Flash-KV (сторінки 122-123; спільний гейт із FW.8 — **K_ota тому переїхав на сторінку 125**, первісний `0x0803E800`-попередник `0x0803D000` колідував із KV-регіоном; з 2026-10-06 той слот несе публічний ключ печатки, KPUB) + boot re-derive `Key_Ratchet_Apply`. **Queen-реле ✅ (2026-06-12; переписано 2026-09-29 під адресні CCM-кадри §2.5 — лише структура, постріл за почутим DID, порядок за DLFC):** `soldier_cmd_queue` (FW.20-Q2), інертне за `FW20_Q2_CMD_RELAY_ENABLED 0`; канон реле — [`03_02 §5б`](03_02_Queen_Gateway_Firmware).

**Residual ([`00_07` — FW.17](00_07_Action_Plan_Tracker)):** фліп трьох гейтів після FW.2 CCM (Soldier `FW17_RATCHET_ENABLED` + Queen `FW20_Q2_CMD_RELAY_ENABLED` + backend ENV; обидва firmware-гейти з 2026-09-27 `#ifndef`-форми, і їхні ON-гілки компілює проти WL-HAL `hal_check_ccm` — доти голий `#define` лишав їх поза компілятором) + bench (re-key CRYP та Flash-KV erase/program на кремнії); глибина `soldier_cmd_queue` під per-device CCM-батч cluster-wide ротації — разом із CCM-flip дизайном; ⚖️ активація — до першого field-deploy (founder 2026-07-11): OTA C-прошивку не оновлює, тож флот застиг би на статичному KEYL, а міграція означала б SWD-візити.

---

## 🎲 4. Генерація Вектора Ініціалізації (IV)

### 4.1 Soldier: IV відсутній (ECB Mode)

Soldier використовує ECB — цей режим не потребує IV. `pInitVect = NULL` при ініціалізації `MX_CRYP_Init()`.

### 4.2 Queen: HRNG IV для CBC Batch (Queen_Send_Batch)

**Джерело ентропії:** Апаратний RNG (HRNG) STM32WLE5JC — базується на тепловому шумі аналогової периферії.

```c
uint32_t batch_iv[4];                   // 128-бітний IV (4 × 32-бітних слова)

hrng.Instance = RNG;
HAL_RNG_Init(&hrng);                    // Ініціалізуємо апаратний RNG

uint8_t hrng_ok = 1U;
for (uint8_t i = 0U; i < 4U; i++) {
    if (HAL_RNG_GenerateRandomNumber(&hrng, &batch_iv[i]) != HAL_OK) { hrng_ok = 0U; break; }
}
if (!hrng_ok) {
    // [SEC.12] увесь IV — ключова PRF (дім: firmware/queen/coap_iv.h):
    // HMAC-SHA256(coap_key, label ‖ uid_hash ‖ unix_ts ‖ flush_seq ‖ tick)[0:16] —
    // унікальний І непередбачуваний без ключа; host-тести test_encryption.c
    coap_fallback_iv((uint8_t *)batch_iv, (const uint8_t *)coap_key, sizeof(coap_key),
                     HAL_GetTick(), djb2_hash(queen_uid, strlen(queen_uid)),
                     queen_unix_ts, coap_flush_seq);
}

HAL_RNG_DeInit(&hrng);                  // Де-ініціалізація: нульове споживання у сні

// IV лягає на свій зсув спільного конверта (розкладка: common/queen_attest.h), і звідти ж
// його бере прохід: у регістри — словами зі старшим байтом попереду (common/cryp_hal.h).
memcpy(batch_attest_buffer + QATT_IV_OFFSET, batch_iv, 16);
Silken_Cbc256_Run(&hcryp, coap_key, 1 /* шифрувати */, batch_attest_buffer + QATT_IV_OFFSET,
                  (uint32_t*)binary_batch_buffer,
                  (uint32_t*)(batch_attest_buffer + QATT_CT_OFFSET), padded_size / 4);
// далі Restore_ECB_Mode(); відмова шифрування → флаш спиняється, слоти живі (FW.51)
```

**Характеристики IV:**

| Параметр | Значення |
|----------|---------|
| Розмір | 128 біт (4 × uint32_t) |
| Джерело | HRNG (тепловий шум) — при успіху |
| Fallback | `coap_fallback_iv(…)` — HMAC-SHA256 під `coap_key` (`coap_iv.h`, SEC.12): увесь IV однією PRF, унікальний І непередбачуваний без ключа (§HRNG Fallback) |
| Унікальність | Новий IV на кожен батч, скільки б їх не віз один флаш (не перевикористовується) |
| Передача | Prepend до ciphertext: `[IV:16][Encrypted:N×16]`; при L1 QATT — усередині підписаного конверта (§2.2) |

### 4.3 Queen: CBC IV для CoAP Command Downlink (Handle_CoAP_Command)

> **[FW.60]** Гілка виконується всередині poll-відповіді (Королева питає
> `poll/<uid>` після флашу — [`03_02 §4а`](03_02_Queen_Gateway_Firmware)).

IV надходить від Rails Backend як перші 16 байтів payload:

```c
Silken_Cbc256_Run(&hcryp, coap_key, 0 /* розшифрувати */, payload /* IV — перші 16 байт */,
                  (uint32_t*)(payload + 16), (uint32_t*)cmd_decrypt_buf, aligned / 4);
```

---

## 🔄 5. Діаграма Криптографічного Пайплайну

```
SOLDIER (STM32WLE5CC)
──────────────────────────────────────────────────────
Phase 2: Pack Payload
  lora_payload[16] = [DID:4][Vcap:2][Temp:1][Acoustic:1]
                     [ΔT:2][Growth:1][TTL:1][FwRep:2][Gossip:1][PAD:1]

Phase 4: Encrypt & TX
  HAL_CRYP_Encrypt(ECB, lora_payload, 4 words, encrypted_payload)
  Radio.Send(encrypted_payload, 16)
         │
         │ LoRa 868 MHz (AES-128-ECB, 16 bytes, no IV, no MAC)
         ▼
QUEEN (STM32WLE5JC)
──────────────────────────────────────────────────────
Main Loop: RX & Decrypt
  HAL_CRYP_Decrypt(ECB, incoming_lora_payload, 4 words, decrypted_payload)
  Process_And_Cache_Data(DID, decrypted_payload, rssi)

CIFO Cache (50 entries max)
  [DID | Vcap | Temp | Acoustic | ΔT | Growth | RSSI | FwRep]

Flush_Cache_To_Rails() → Queen_Send_Batch() на кожен батч (03_02 §4):
  1. Pack to binary_batch_buffer (50 × 21 bytes = 1050 bytes)
  2. Pad to multiple of 16: padded_size
  3. Generate IV via HRNG (4 × HAL_RNG_GenerateRandomNumber)
  4. hcryp → CBC mode → encrypt у batch_attest_buffer (IV+ct на своїх зсувах)
  5. Restore: hcryp → ECB mode (ОДРАЗУ після encrypt, ДО модемної розмови — FW.3)
  6. [L1 QATT, якщо EDSK-сім'я прошита] Ed25519-підпис конверта (§2.2)
  7. AT+CASEND (сирий UDP) → SIM7070G → CoAP PUT /telemetry/batch/<queen_uid>
         │
         │ CoAP/UDP (AES-256-CBC; legacy [IV:16][ct] або підписаний
         │ [header:17][IV:16][ct][sig:64] — §2.2) via SIM7070G → Rails
         ▼
RAILS BACKEND
  UnpackTelemetryWorker: [L1 QATT] verify-до-decrypt → strip конверта
  TelemetryUnpackerService.decrypt_and_parse(payload)
         │
         │ CoAP Downlink (AES-256-CBC, [IV:16][Ciphertext][Tag:16]) —
         │ їде відповіддю на Королевин poll/<uid> [FW.60], НЕ push/сервер
         ▼
Pull_Mac_Reply_Verify(): тег над [IV][ct] під K_rmac, прив'язаний до m= запиту — чужий → відмова
Handle_CoAP_Command():
  1. IV = payload[0..15]
  2. Silken_Cbc256_Run: CBC-256, coap_key, IV
  3. розшифрування payload+16 → cmd_decrypt_buf
  4. Restore_ECB_Mode(): блок AES назад на LoRa
  5. Конверт часу 0x9C зняти; далі CMD:* → дедуп і луна токена (ACTION Королева не виконує, 03_02 §6) | 0x99/0x9B → OTA | 0x9F → OTA-hint | 0x9E → черга адресних команд (за FW20_Q2_CMD_RELAY_ENABLED, сьогодні 0)
```

---

## 📊 6. Зведена Таблиця Криптографічних Каналів

| Канал | Алгоритм | Режим | Ключ (CCM-ера — §3.1) | IV / Nonce | MAC/MIC | Примітка |
|-------|----------|-------|----------------------|-----------|---------|---------|
| **Soldier → Queen** (LoRa, 16B) | AES-128 | ECB | (ECB-ера: єдиний спільний) | ❌ Відсутній | ❌ Відсутній | ⚠️ Replay вразливість |
| **EwsAlert / Panic → Queen** (LoRa, 16B) | AES-128 | ECB | (ECB-ера: єдиний спільний) | ❌ Відсутній | ❌ Відсутній | ⚠️ Критичні пакети без автентифікації; з HW.30 викликача немає (транспорт лишено для HW.52) |
| **Soldier → Queen** (LoRa, 30B rev2.2 — target FW.2, INERT за `FW2_CCM_ENABLED`) | AES-128 | CCM | **KEYL session (per-device)** | ✅ Nonce = DID‖FC24 (DR15 + Flash high-water) | ✅ 8B MIC (64-bit) | wire-rev2 §2.1; integration authored 2026-07-03; єдиним у коді стає зі зрізом ECB, що йде зараз, а bench-атестація тримає виїзд у поле (⚖️ 2026-12-28, §2.1) |
| **Soldier → Queen** (`0x55`/`0x56` control-запити, 16B) | AES-128 | ECB | **KEYB cluster** (Королева читає сама) | ❌ Відсутній | ❌ Відсутній | control-plane; лишається ECB і в CCM-еру |
| **Queen → Rails** (CoAP Batch) | AES-256 | CBC | KEYC (per-gateway) | ✅ HRNG (128-bit) | 🟡 **Ed25519 batch-sig (L1 QATT, §2.2)** — detached, encrypt-then-sign; legacy L0 без підпису приймається | IV prepend; sig хвостом |
| **Rails → Queen** (CoAP Command) | AES-256 | CBC | KEYC (per-gateway); тег — підключ `K_rmac = HMAC-SHA256(KEYC, "silken-reply-mac-v1")` | ✅ Від Backend | ✅ **HMAC-SHA256, 128 біт** хвостом над конвертом, прив'язаний до тегу `m=` свого запиту (FW.60 ⚖️ делеговано 2026-10-09) | IV в перших 16 байтах, тег — в останніх; чужий тег Королева читає як транспортний збій (лічильник SWD); свіжість — nonce `n=` у запиті; тегу не несуть статусні відповіді без тіла — 4.xx на poll/фетч і 2.04/2.xx на PUT батча й подій (підроблена 2.04 звільняє CIFO), а для CON/NON-відповідей MID не звіряється ([`03_02 §4а`](03_02_Queen_Gateway_Firmware)); транспорт = poll-після-флашу [FW.60] ([`03_02 §4а`](03_02_Queen_Gateway_Firmware)) |
| **Queen → Rails** (pull-запит `poll/<uid>` · `ota/<uid>`) | — (запит відкритий) | — | підключ `K_mac = HMAC-SHA256(KEYC, "silken-poll-mac-v1")` | — | ✅ **HMAC-SHA256, 128 біт** над маршрутом · uid · MID · query (`m=`, SEC.38 ⚖️ founder 2026-09-27) | без MAC — 4.01 до будь-якої зміни стану; ⚠️ свіжості не дає: повтор перехопленого запиту перевидає голову черги, а старий `fw=` ще й закриває кампанію, повернену Королеві після ребуту ([`03_02 §4а`](03_02_Queen_Gateway_Firmware)) |
| **Queen → Soldier** (downlink LoRa: OTA/beacon/CMD) | AES-128 | ECB | **KEYB cluster** | ❌ Відсутній | ❌ MAC відсутній (стеля — §2.4); OTA-image гейтований Ed25519-печаткою кластера (FW.23, [`03_06 §4`](03_06_Factory_Flashing_and_Key_Provisioning)) | broadcast-структурний; ротації FW.17 цей канал не несе — `0x9E` іде адресно під CCM сесійного ключа (§2.5) |

---

## ⚡ 7. Відновлення Стану CRYP (ECB Restoration Pattern)

Queen динамічно перемикається між ECB та CBC в залежності від операції. Після кожної CBC-операції модуль явно відновлюється до ECB:

```c
// Після CBC у Queen_Send_Batch() і Handle_CoAP_Command() (poll-цикл [FW.60]):
Restore_ECB_Mode();  // три поля разом: ECB · CRYP_KEYSIZE_128B · aes_key — «Захист від ECB Restoration Race» ↑
```

Це виправлено (`[FIX: CRITICAL — ECB Restoration]`). Без цього виправлення всі наступні `HAL_CRYP_Decrypt()` від Солдатів повертали б сміття, що призводило б до втрати всієї телеметрії до наступного перезапуску Queen — висновок із коду, не спостереження на кремнії.

---

## 🧪 8. Тестове Покриття (Host-Based Tests)

> Методологія / гейт / тріаж покриття (cross-cutting) — канон [`04_06`](04_06_Testing_Guide_and_Coverage); тут — лише per-subsystem інвентар host-тестів крипто-пайплайну (One-Home: інвентар біля підсистеми). Лічильники не ведемо (drift) — істина = вивід `make -C firmware/test`.

| Тест | Файл | Покриття |
|------|------|---------|
| AES-128-ECB (LoRa) і AES-256-CBC (CoAP) — NIST SP 800-38A [ARCH.42] | `firmware/test/test_sym_selftest.c` (мок блока AES за RM0461; той самий код — самотест на платі) | ✅ host / 🟡 bench silicon-confirm |
| IV у конверті батча, перед шифротекстом [Queen only] | `firmware/test/test_queen_attest.c` (зсуви й збірка → backend-розбір); сам CBC — рядок вище | ✅ |
| Load_AES_Key() Flash magic guard | `firmware/test/test_soldier_logic.c::test_load_key_unprovisioned_flash_error` (читач слота) + піни `Error_Handler` і порядку старту (цілі `soldier` · `queen`) | ✅ |
| Emergency TX format | CCM-кадр — `firmware/test/test_ccm.c::test_panic_marshalling_ccm` (справжній пакувальник); ECB-кадр — копія в `test_soldier_logic.c` (`test_panic_*`): прошивки не доводить, викликача в неї немає з HW.30 | ✅ CCM |
| HRNG fallback behavior | `firmware/test/test_encryption.c` (`test_coap_fallback_iv_*` — parity з OpenSSL) + піни його викликів у `main.c` Королеви (ціль `queen`) | ✅ |
| Key hardcoding detection | `app/services/security/weak_key_detector.rb` + boot guard | ✅ Backend |
| **AES-128-CCM encrypt + MIC verify [FW.2 target]** | `firmware/test/test_ccm.c` (польовий прохід `Silken_Ccm_Run` на моку блока AES за RM0461 + tamper-bank + Phase-4/panic маршалінг e2e) + `test_ccm_selftest.c` (POST) + піни цілі `soldier` (котре живе значення в котрому байті plaintext; новий лічильник у nonce, збереження його лише після шифру, межа `0x14` на старті й у КЕНОЗИСІ) + `spec/services/cryptography/lora_ccm_spec.rb` — KAT-parity з OpenSSL | ✅ host / 🟡 bench silicon-confirm |
| **Queen RX-роутинг + 31B CoAP-запис (air+1) [FW.2]** | `firmware/test/test_queen_rx_route.c` (класифікація 16/30/шум, cleartext-DID, golden-звірка запису проти backend-контракту) + fmt-aware CIFO у `test_queen_logic.c` + ворота Солдата «16 Б до розшифрування» — пін тексту `main.c` у цілі `soldier` | ✅ host |
| **Двоключова модель [FW.2 (в)]: KEYB-load + key-scoping** | `test_soldier_logic.c` (KEYB provisioned/fallback/wrong-magic/zero-key/magic-value) + `test_ccm.c::test_two_key_scoping_contract` (session у CCM-проході ≡ golden-KAT, «липкий ключ» ловиться, Init лишається без висячих вказівників) + `spec/services/hardware_key_service_spec.rb` (derive_broadcast_key: детермінізм, per-cluster ізоляція, domain-sep від KEYL/ключа печатки OTA) + `command_builder_spec.rb` (KEYB-блок Tree, KEYL-broadcast Gateway) | ✅ host |

**Загальний статус:** host-based тести проходять (`make -C firmware/test`). HRNG fallback, panic-кадр і CCM-флоу покриті host-тестами (рядки вище); відкритою лишається кремнієва звірка всіх трьох режимів — ECB, CBC і CCM (RUNBOOK 2.1).

---

## 📋 9. Резюме Аудиту Безпеки

| Категорія | Стан | Деталі |
|-----------|------|--------|
| **Алгоритм LoRa** | ✅ AES-128 [ARCH.42] | Відповідає FIPS 197, IEEE 802.15.4 / LoRaWAN industry standard |
| **Алгоритм CoAP** | ✅ AES-256 | Без змін — Queen MCU зберігає 256-bit key у Protected Flash (немає SE-constraint на цьому каналі) |
| **Розмір ключа LoRa** | ✅ 128 біт | ARCH.42 — свідомий вибір (golden-standard LoRaWAN/Zigbee/BLE), **не** SE-constraint (SE050 вміє і 256; §3.7) |
| **Розмір ключа CoAP** | ✅ 256 біт | Без змін |
| **Апаратне прискорення** | ✅ STM32 AES Block | Без програмної крипто-бібліотеки; підтримує і 128B, і 256B через runtime re-init |
| **CBC IV для CoAP** | ✅ HRNG-шлях у коді (виклик тримає пін цілі `queen`; шуму справжнього HRNG на кремнії не міряли — стенд) + HMAC-fallback при відмові RNG (SEC.12) | Унікальний IV на кожен батч |
| **Зберігання ключа** | ✅ Protected Flash Sector (session `"KEYL"`, cluster control-plane `"KEYB"`, CoAP `"KEYC"`, L1-сім'я `"EDSK"`), RDP Level 1/2 — ціль, не поточний стан: кремнію ще немає; стенд палить лише L1 (RUNBOOK 1.4), а незворотний L2 — останній крок mass-deploy під pre-L2 hard-gate (RUNBOOK §1; SEC.2 🟡); розкладку слотів перевірено host-тестами й dry-run конвеєра, на кремнії не записувалась. SE050 Slot 0 (Гілка B, §3.7) ⚫ **RESERVED і НЕ використовується** — post-SEC.14 ключ лишається у Protected Flash в обох гілках |
| **Унікальність ключа** | ✅ Двоключова модель (FW.2 (в), §3.1) | Session per-device: `HKDF(MASTER, uid, "silken-aes-128-lora-key")` — злам 1 вузла ≠ підробка телеметрії сусідів (CCM-ера; сьогодні, в ECB-ері, ключ один на кластер — §3.1); control-plane per-cluster: `HKDF(MASTER, "cluster:<id>", "silken-aes-128-broadcast-key")` — свідомий broadcast-структурний per-cluster секрет; CoAP per-gateway. Domain separation 03_06 §2 |
| **ECB для LoRa** | 🟡 Transitional після ARCH.42 | AES-128-ECB → AES-128-CCM (target FW.2, 30B wire-rev2.2 packet + Frame Counter + 8B MIC) |
| **MAC/MIC (LoRa)** | 🟡 OPEN — закривається з FW.2 CCM | 8-byte MIC (64-bit, forge probability $5.4×10^{-20}$) |
| **CoAP batch origin + integrity** | 🟡 **L1 QATT shipped** (2026-06-07) | Ed25519 batch-підпис Королеви (§2.2): закриває CBC-malleability/injection + anti-replay у nonce-вікні; legacy L0 без підпису ще приймається (fleet-перехід); 👤 bench: EDSK на кремнії. Ladder → [`05_02`](05_02_Proof_of_Growth_Pipeline) |
| **RDP Protection** | 🟡 OPEN | Level 0 (розробка). Level 1/2 — фінальний крок Factory Flashing (розділ 3.3). Pre-flight checklist та незворотна процедура задокументовані у §3.6 🤖 |
| **Factory Flashing Pipeline** | 🟡 PARTIAL (SEC.3) | ✅ Архітектура (03_06 §1) + HKDF (03_06 §2) + Operations Security threat model + tool implementation + master-key DI + one-pass UID→DID (FW.54: `TreeResolver` + wrong-board guard) (03_06 §5 — `app/services/factory_flashing/*`, `lib/tasks/factory.rake`, RSpec-покрито, dry-run default). Residuals → [`00_07`](00_07_Action_Plan_Tracker) SEC.3 (bench SWD + `-r32`-формат · Bitwarden live · SE-I²C — SE050 eval-kit) |
| **Shipping Mode (Геркон)** | ✂️ PRUNED | Не потрібен (SEC.4 RESOLVED 2026-07-03) — фізика проти компонента; decision-record + reopen-умови → розділ 3.5. ⊕ 2026-12-10: рядок описує вузол до Б3; долю присуду перенесено в подання капсули — позначка в розділі 3.5 |
| **Secure Element (SE050)** | ✅ SEC.6 RESOLVED (true-DePIN) | §3.7 ADR — SE = **SE050** (Ed25519 on-chip keygen; реверс ATECC), soft-freeze DNP, populate post-FW.2; slot-map §3.7. Residuals → [`00_07` — SE050-MIGRATION](00_07_Action_Plan_Tracker). ⊕ ⚖️ 2026-12-09: підставу (крива peaq/Solana) зняв W5 — сімейство SE відкрито, SE05x — кандидат (§3.7 ⊕) |
| **Key Rotation** | 🟡 host-готово | Hash-Ratchet freeze-contract §3.8 (backward secrecy, ключ не летить ефіром); активація CCM-gated — `[FW.17]` |
| **HRNG Fallback** | ✅ Harden (SEC.12) | `coap_fallback_iv` (HMAC-SHA256 під `coap_key`, `coap_iv.h`) — унікальність І непередбачуваність; §4.2 |
| **Runtime memory-safety** | 🟡 PARTIAL (SEC.21) | ✅ `-fstack-protector-strong` (`arm-none-eabi.cmake`) інструментує canary на attacker-reachable парсери (LoRa-RX / AT-токенайзер жують untrusted байти в сирому C ДО MIC-чеку); CI flag-gate (`firmware_arm_build`) стереже прапор. ✅ **Варта в коді (2026-07-12):** власні strong `__stack_chk_fail`/`__stack_chk_guard` в обох main.c перекривають newlib (lazy-archive; дефолт був guard=0x00000000 з .bss — `__stack_chk_init` ніхто не кличе — і fail→abort→вічний wfi-hang): Soldier = слід у DR0 (залишок пострілів `0x57`, пряме `TAMP->BKP0R`; [`03_01 §2`](03_01_Firmware_Lifecycle_and_DMA)) + `NVIC_SystemReset`, Queen = reset-only (backup-domain нема; persist-слід → QATT-health, bench); HRNG-сів guard'а at-boot (`common/stack_canary.h`, I-CG: ніколи не нуль, NUL-LSB; Queen — Wu-Wei ДО старту UART-кільця) + CI source-gate обох TU. ✅ **MPU-draft:** NX-stack (SRAM 64K XN) + RO-code (Flash 256K RO, RW-хвіст стор. 122-127 через 16K-вікно+SRD — `common/mpu_regions.h`, golden-host-тести) за гейтом `SEC21_MPU_ENABLED` (компайл = `hal_check_ccm`; PRIVDEFENA=1, HFNMIENA=0 — canary-варта пише TAMP без trap'а). Residuals → [`00_07`](00_07_Action_Plan_Tracker) SEC.21: MPU-АКТИВАЦІЯ (реальний MemManage-trap; QEMU не моделює) [bench] (canary wire-винос ✅ L1 device-event — §2.2а) |
| **PQC Migration Roadmap** | ✅ Документовано | §10 — TRL-stratified layering (2026 → 2028 → 2035); LoRa поточно квантово-стійкий через симетрію + ratchet, асиметричні шари мігрують через hybrid Cloudflare X25519+Kyber → ML-KEM/ML-DSA |

---

## 🛡️ 10. PQC Migration Roadmap (TRL-Stratified Post-Quantum Layering)

> **Cross-ref:** [ARCH.42](00_07_Action_Plan_Tracker) (ARCH-decision цього документа), [FW.17](00_07_Action_Plan_Tracker) (Hash Ratchet KDF — Perfect Forward Secrecy bridge), тег `pre-web3-cut-2026-11-30` (рівні peaq DID + IoTeX W3bstream у `05_01` — знято зрізом W5), [INF.4](00_07_Action_Plan_Tracker) (Cloudflare TLS termination).

### 10.1 Чому це **не** аварійне питання, але **обов'язково** має план

Квантовий комп'ютер достатньої потужності для злому ECC/RSA через алгоритм Шора — реальний ризик на горизонті 2035–2045. Для нашого 20–25-річного deployment-горизонту (2026–2046+) ми **зобов'язані** мати міграційний шлях, але **не зобов'язані** ламати поточну архітектуру зараз.

**Ключове рознесення:**

| Тип крипто | Уразливість до квантовості | Наша поточна позиція |
|------------|----------------------------|----------------------|
| **Симетричне (AES)** | Лише **квадратний корінь** ослаблення через Гровера (Grover's algorithm). AES-128 → ефективна стійкість $2^{64}$; AES-256 → $2^{128}$. | LoRa AES-128 — `[FW.17]` Hash Ratchet KDF (вимкнено власними гейтами, фліп — окремо після FW.2, §3.8; викликача ротації в коді немає) міг би обмежити шифротекст на один ключ; CoAP AES-256 — повний імунітет ($2^{128}$ під Grover'ом — більше енергії ніж є у всесвіті) |
| **Хеш-функції (SHA-256, HMAC-SHA256)** | Гровер ослаблює аналогічно, але NIST SP 800-208 (LMS/XMSS) вже стандартизує stateful hash-based signatures для довгого життя | HMAC-SHA256 лишається в симетричних ролях (seed FW.30, ratchet FW.17, CoAP-IV SEC.12, poll-MAC SEC.38). OTA-печатка `[FW.23]` з 2026-10-06 — Ed25519 (рядок нижче): доти HMAC-SHA256 тут був Grover-стійким, але ключ перевірки дорівнював ключу підпису на кожному вузлі |
| **Асиметричне (ECC P-256, Ed25519, RSA)** | **Повний злам Шор'ом за хвилини** на квантовому комп'ютері достатнього розміру | Polygon і якір L1 (ECDSA secp256k1; peaq DID, IoTeX ZK-proof і Chainlink — знято зрізом W5) — usual асиметрія, мігрує через стандарти L1/L2 networks; **OTA-печатка `[FW.23]` (Ed25519, з 2026-10-06) — наша власна, мігрує НАШИМ кроком** (Етап 3) |

### 10.2 Триетапна міграція (TRL-stratified)

#### **Етап 1 (TRL 4–6, 2026–2028 — поточний)** — Криптографічний Схов

| Контур | Алгоритм | Постквантова позиція |
|--------|----------|----------------------|
| Soldier ↔ Queen (LoRa) | **AES-128-CCM** (post-FW.2) | Стійкий через симетричну природу; Hash Ratchet `[FW.17]` вимкнено власними гейтами (їх фліпають окремо, вже після FW.2, — §3.8), тож ротації ключа сьогодні немає |
| Queen ↔ Rails (CoAP magistral) | **AES-256-CBC** | Повний квантовий імунітет ($2^{128}$ під Grover'ом) |
| Браузер / API-клієнт ↔ Cloudflare (TLS, INF.4; ⛔ не Королева — її CoAP/UDP іде без TLS) | **TLS 1.3 X25519** [поточний] → **X25519 + Kyber-768 hybrid** [Cloudflare default 2024+] | Cloudflare Edge Network вже proxies TLS handshake з гібридним PQC за замовчуванням — 0 коду для нас |
| OTA Firmware Verification | **Ed25519** (FW.23 dual-gate, з 2026-10-06; доти HMAC-SHA256) | ⚠️ Шор-уразлива — ціна будь-якої асиметрії (ECDSA подання 2026-10-05 теж), названа при застосуванні 2026-10-06: симетричний HMAC був Grover-стійким, але його ключ лежав на кожному вузлі й підписував контракт для кластера; асиметрія закриває витягнутий вузол сьогодні ціною PQ-горизонту (міграція — Етап 3, [`03_06 §4`](03_06_Factory_Flashing_and_Key_Provisioning)) |
| ~~peaq DID (machine identity)~~ | — | ⚫ Знято зрізом W5 ([`00_07`](00_07_Action_Plan_Tracker) DOC-T.131); тіло — тег `pre-web3-cut-2026-11-30` |
| ~~Polygon SCC mint~~ | — | ⚫ знято зрізом W1 (⚖️ «П4 — W1», [`01_03 §4`](01_03_Node_Rulings)); той самий підпис **ECDSA secp256k1** лишився в тижневому якорі Ethereum L1 ([`05_04`](05_04_Ethereum_L1_State_Anchor)) — PQ-позицію делегуємо Ethereum |

**Що ми НЕ робимо у TRL 4–6:**
- ❌ НЕ пишемо жодного рядка PQC коду на Soldier (Dilithium підпис — 2420 байт, не вміщається у 30B LoRa packet; Kyber публічний ключ — 1184 байти, не вміщається у LoRa airtime budget)
- ❌ НЕ міняємо STM32WLE5JC на чіп з апаратним Kyber acceleration (такі чіпи ще не існують у TRL 9 silicon @ low-power profile)
- ❌ НЕ форсуємо PQC-міграцію EVM-ланцюга (тижневий якір L1; Polygon-мінт знято зрізом W1, peaq DID — W5) — це залежить від upstream blockchain ecosystems

#### **Етап 2 (TRL 7–8, 2028–2030)** — Hybrid Layering на Edge

| Зміна | Контур | Деталі |
|-------|--------|--------|
| **Cloudflare PQC TLS** | Браузер / API-клієнт ↔ Cloudflare (не Королева: її CoAP/UDP іде без TLS, повз Cloudflare) | Нічого не робимо — Cloudflare auto-rolls hybrid Kyber-768 + X25519. Документація у [`06_01 §TLS`](06_01_Deployment_Kamal_Terraform) (INF.4) |
| **Hash Ratchet KDF** | LoRa AES-128 | `[FW.17]` — ротація за адресною командою `0x9E`: `K_{v+1}` = HMAC-KDF(`K_v`) (NIST SP 800-108, §3.8). Backward secrecy: витік поточного ключа не розкриває минулих пакетів |
| ~~**W3bstream PQC anchoring**~~ | — | ⚫ Знято зрізом W5 ([`00_07`](00_07_Action_Plan_Tracker) DOC-T.131); тіло — тег `pre-web3-cut-2026-11-30` |
| ~~**Hybrid signature на provisioning**~~ (peaq DID) | — | ⚫ Знято зрізом W5 ([`00_07`](00_07_Action_Plan_Tracker) DOC-T.131); тіло — тег `pre-web3-cut-2026-11-30` |

#### **Етап 3 (TRL 9+, 2032–2035)** — Кристалічні Ґратки на Edge

Коли silicon-вендори (STMicroelectronics, Microchip, NXP) випустять ультранизьковольтні MCU з апаратним прискоренням PQC ML-KEM/ML-DSA (приблизно 2032–2035 за поточним NIST roadmap):

| Зміна | Як зробимо |
|-------|------------|
| **Заміна STM32WLE5JC на STM32 серії з апаратним Kyber** | Нова revision PCB Soldier; капсула — окремим кріпленням (⚖️ Б2, [`01_03 §4`](01_03_Node_Rulings)), тож міняють PEEK-капсулу, а Ti-стрижень лишається в дереві |
| **AES-128 LoRa → AES-256 (post-Grover margin)** | SE050 (чинний SE, §3.7 [⊕ ⚖️ 2026-12-09: сімейство SE відкрито, SE05x — кандидат; «без заміни SE» тримається для SE05x, а ATECC апаратно вміє лише AES-128 (§3.2), для решти кандидатів — не звірено]) вже підтримує AES-128/192/256 hardware — апгрейд = key-size flip без заміни SE (AES-128 наразі свідомий вибір, не constraint) |
| **OTA Ed25519 → LMS/XMSS (stateful hash-based signature)** | NIST SP 800-208 стандарт; для billion-tree fleet — wholesale upgrade через factory re-flash під час planned maintenance windows. ⚠️ Stateful-підпис не відтворюється між пакуваннями (кожен підпис палить новий одноразовий лист) — печатку тоді рахувати РАЗ на кампанію й зберігати, а не перераховувати при кожному `prepare` (детермінізм несучий — [`03_06 §4`](03_06_Factory_Flashing_and_Key_Provisioning)) |
| ~~**peaq DID Ed25519 → ML-DSA (Dilithium)**~~ | ⚫ Знято зрізом W5 ([`00_07`](00_07_Action_Plan_Tracker) DOC-T.131); тіло — тег `pre-web3-cut-2026-11-30` |

### 10.3 Чому **не** робимо arithmetic compression / ASCON / повний PQC у Soldier зараз

| Технологія | Перевага | Чому не зараз |
|------------|----------|----------------|
| **Arithmetic Coding** (Shannon-optimal compression) | Стискання payload з 21B → ~14B (34% airtime saving) | Потребує big-integer math на кожен біт → з'їдає більше мікроамперів CPU ніж економить на LoRa TX. Bit-flip в ефірі руйнує весь пакет (no FEC). Наш bit-packing у [`03_01`](03_01_Firmware_Lifecycle_and_DMA) ефективніший за енергією. |
| **ASCON** (NIST Lightweight Crypto winner 2023) | Швидший за програмний AES на 8/32-bit MCU | STM32WLE5JC має **апаратний** AES (0 CPU cycles) — ASCON у софті повільніший за наш HW-AES. ASCON стане конкурентним лише коли silicon-вендори додадуть apparatне acceleration. |
| **Dilithium-2 signature** (PQC) | Квантова невідрікальність на per-packet рівні | Підпис 2420 байт vs наш 30-byte LoRa packet → fundamental fit problem. Якщо рамку розширити — duty cycle EU868 (1%) порушиться на 2 порядки. |
| **Kyber-768 KEM** (PQC key encapsulation) | Постквантовий ephemeral key exchange | Публічний ключ 1184 байти, ciphertext 1088 байт — LoRa SF10 payload max ~255 байт. Технологічно несумісно з constrained radio link. |

### 10.4 SSOT-карта: де читати про PQC

| Питання | Документ |
|---------|----------|
| Чому AES-128 LoRa достатньо на 25-річний горизонт | Цей §10 + ARCH.42 у [`00_07`](00_07_Action_Plan_Tracker) |
| Де термінується TLS (про гібридний Kyber+X25519 там нічого немає — лише §10.2 тут) | [`06_01 §TLS`](06_01_Deployment_Kamal_Terraform) (INF.4) |
| Hash Ratchet KDF дизайн | §3.8 (активація — `[FW.17]` у [`00_07`](00_07_Action_Plan_Tracker)) |
| ~~peaq DID міграція на Substrate-PQC~~ | ⚫ Знято зрізом W5 ([`00_07`](00_07_Action_Plan_Tracker) DOC-T.131); тіло — тег `pre-web3-cut-2026-11-30` |
| OTA-печатка Ed25519 (dual-gate) | [`03_06 §4`](03_06_Factory_Flashing_and_Key_Provisioning) + `[FW.23]` у [`00_07`](00_07_Action_Plan_Tracker) |
| ~~Chainlink HMAC vs ECDSA migration~~ | ⚫ Знято зрізом W5 ([`00_07`](00_07_Action_Plan_Tracker) DOC-T.131); тіло — тег `pre-web3-cut-2026-11-30` |

### 10.5 Висновок

> **Наше поточне рішення** — 30-байтний LoRa packet (wire-rev2.2) з AES-128-CCM + 8-байтним MIC + Hash Ratchet rotation — це ідеальна **інженерна точка паритету** (Sweet Spot) для фізичної реальності поля:
>
> ```
> [Абсолютна теорія: PQC + Ed25519 на кожен пакет + Arithmetic] ─── Несумісно з 30-байтним LoRa-кадром, duty cycle EU868 (§10.3) та 64KB SRAM
>                      │
>                      ▼ [Суворий інженерний компроміс]
> [Наше рішення: 30B AES-128-CCM + 8B MIC] ─── ціль: 20 років автономності, 0% CPU overhead,
>                                                  криптографічний anti-replay та anti-tamper.
>                      │
>                      ▼ [TRL 7-8 hybrid layering, 2028+]
> [Cloudflare PQC TLS + Hash Ratchet PFS] ─── ✅ Edge-side post-quantum шар без firmware change.
>                      │
>                      ▼ [TRL 9+ silicon evolution, 2032+]
> [STM32 PQC + LMS OTA] ─── ✅ Wholesale crypto refresh via PCB revision.
> ```
>
> ARCH.42 (AES-128 baseline) + FW.2 (CCM upgrade) + §10 PQC layering plan разом утворюють криптографічну дорожню карту, яка **не зачіпає поточної прошивки**, але повного квантового імунітету не обіцяє: OTA-печатка Ed25519 Шор-уразлива до Етапу 3 (§10.2).
