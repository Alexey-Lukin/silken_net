# 05_02: Пайплайн «Proof of Growth»

## 🎯 Мета

Зафіксувати повний trustless консенсусний пайплайн SilkenNet — від сигналів вузла на дереві (`delta_t` — зонд стану комірки, [`01_03 §4`](01_03_EBFC_Enzymatic_Bio_Fuel_Cell); Lorenz Z як DCI/anti-fraud сигнал ECB-ери — ⚖️ 2026-10-05 гілка (Б): Лоренц іде з пристрою, [`03_04 §7.3`](03_04_mruby_Lorenz_Attractor); гомеостаз-інтерпретація — недоведена гіпотеза, ⚠️ нижче) до on-chain облікових одиниць (SilkenCarbonCoin / SCC). Включає опис прошивок Солдата й Королеви, всіх кроків верифікації (peaq DID → IoTeX ZK → Chainlink → Polygon + Solana) та відкритих блокерів.

> **⚠️ [Lorenz de-risk]** Інтерпретація «Z-координата = гомеостаз/здоров'я» — **не просто недоведена, а емпірично degenerate + temp-confounded** (E.64 paired-ensemble; вирок + докази = дім [`03_04 §4`](03_04_mruby_Lorenz_Attractor), НЕ дублюю): `stress` (z<2) на cold-start не трапився (0 з 5 000; теплий ланцюг дає його рідко й холодом — [`03_04 §5.3`](03_04_mruby_Lorenz_Attractor)), `anomaly` (z>45) тригерився теплим днем. **[E.63] growth_points БІЛЬШЕ не Z-похідні** (магнітуда = `m(delta_t)` — потужність комірки, `[transitional]` до свідка росту); Лоренц лишився **status-гейтом** (anomaly-поріг ρ-відносний після E.64-фіксу) + **DCI (anti-fraud) валідний незалежно** (⊕ 2026-10-05: виміряно сліпим до фальсифікатора homeostasis — P0 знято, FW.66 нога 1; під (Б) Лоренц іде з пристрою). Ground-truth-протокол Z↔health → [`05_05 §8`](05_05_Slashing_and_Risk_Policy); slashing вимагає ≥1 прямого сигналу (сьогодні набір порожній; VPD — конфаундер, не сигнал), не лише Z ([`05_05 §7`](05_05_Slashing_and_Risk_Policy)). Пайплайн нижче коректний як механіка — роль Z уже демоутнута до status+DCI.

---

## ✅ Статус

- **Поточний TRL:** TRL 8 — Пайплайн повністю імплементовано.
- **Відкрите:** прямих блокерів немає (пайплайн імплементовано); залежні інтеграції (Hadron/Chainlink hybrid) трекаються в [`00_07`](00_07_Action_Plan_Tracker).

---

## 🔗 Cross-references

| Ресурс | Опис |
|--------|------|
| [`05_01` — Multichain Architecture](05_01_Multichain_Architecture) | Мультичейн (10-chain топологія) |
| [`05_03` — Tokenomics SCC and SFC](05_03_Tokenomics_SCC_and_SFC) | Токеноміка (мінтинг SCC/SFC) |
| [`04_01` — Data Models and Entities](04_01_Data_Models_and_Entities) | Моделі (TelemetryLog, Wallet, BlockchainTransaction) |
| [`04_02` — Business Logic and Services](04_02_Business_Logic_and_Services) | Сервіси (Unpacker, Verification, Minting) |
| [`03_04` — mruby Lorenz Attractor](03_04_mruby_Lorenz_Attractor) | Lorenz SSOT (константи, DCI parity) |
| [`00_07` — Action Plan Tracker](00_07_Action_Plan_Tracker) | Open backlog |

## 📑 Зміст

<!-- TOC:AUTO:START -->
- [Огляд](#-огляд)
- [Повна Архітектурна Схема](#повна-архітектурна-схема)
- [Детальний Опис Кожного Кроку](#детальний-опис-кожного-кроку)
- [Усі Шляхи до (Guard Inventory)](#усі-шляхи-до-walletlock_and_mint-guard-inventory-doc7)
- [Схема Полів БД (Proof of Growth State Machine)](#схема-полів-бд-proof-of-growth-state-machine)
- [Змінні Середовища та Credentials](#змінні-середовища-та-credentials)
- [SEC.11 — Lorenz Seed Provenance & Dual Computation Integrity](#-sec11--lorenz-seed-provenance--dual-computation-integrity)
- [Хто контролює ВИБІРКУ — реєстр оракулів](#-хто-контролює-вибірку--реєстр-оракулів-arch111)
- [Subgraph — зовнішня читацька поверхня](#-subgraph--зовнішня-читацька-поверхня-дім-ops36)
- [Статус пайплайну](#-статус-пайплайну)
<!-- TOC:AUTO:END -->

---

## 💡 Огляд

"Proof of Growth" — це консенсусний пайплайн SilkenNet (trustless — цільовий намір; поточна модель довіри — §Модель довіри нижче), що перетворює
сигнали вузла на дереві (Lorenz Z як DCI/anti-fraud сигнал; гомеостаз —
недоведена гіпотеза, ⚠️ §Мета) на верифіковані
on-chain активи (SilkenCarbonCoin / SCC). Пайплайн складається з двох
взаємопов'язаних частин:

1. **Firmware (Залізо + mruby)** — STM32WLE5CC Солдат обчислює Z-координату
   і пакує `status_byte` з `growth_points` на рівні дерева.
2. **Backend (Rails 8.1 + Sidekiq)** — сервер розпаковує, перевіряє, надсилає
   до peaq / IoTeX / Chainlink і мінтить токени на Polygon та Solana.

### Модель довіри пайплайну (trust model)

> **Чесна рамка** (verify-by-data 2026-06-28 → [`00_07`](00_07_Action_Plan_Tracker) ARCH.53). Мінт SCC **оптимістичний**: `growth_points` зараховуються при розпакуванні телеметрії (`credit_telemetry!` — у межах відра ліміту дерева, [`05_03`](05_03_Tokenomics_SCC_and_SFC) E.64), а pending-мінт створює tokenomics-шлях за порогом `available_balance ≥ EMISSION_THRESHOLD` (PATH 2, §DOC.7 нижче; **NET, не gross** — [ARCH.94]: сконвертоване лишається в `locked_balance` назавжди, тож поріг по `balance` після першого ж мінту переобирав гаманець, який змінтувати вже нічого не може). IoTeX-ZK + Chainlink-DON — це **асинхронна anti-fraud-провенанс-перевірка** (Lorenz Z = anti-fraud-сигнал, не health/gate — E.63), а **НЕ** синхронний gate перед кожним мінтом. Enforcement проти фроду = **ex-post reconcile + clawback** (device-Merkle-корінь ↔ намінтоване → `slash()`; політика [`05_05 §3.3`](05_05_Slashing_and_Risk_Policy)) — **наразі не збудований** (energy-gated L2). Trust-origin per-packet — драбина **L0** (приймається беззастережно) / **L1** (Queen-attest = soft-marker, не gate) / **L2** (per-tree device-voice, North-Star).

> **[ARCH.62] Interim defense-in-depth (поки clawback — North-Star).** Оскільки живий PATH 2 мінтить оптимістично, а ex-post clawback ще не збудований, агрегатний mint-volume detector (`Treasury::MonitorService` → gauge `silkennet_mint_volume_window_scc` + per-token inert circuit-break) обмежує blast-radius над-мінту **у вікні детекції**: per-tx guards + `MAX_SUPPLY` ловлять поодинокі аномалії, ARCH.62 — агрегатний сплеск обсягу (firmware/pipeline-баг чи зловжитий MINTER-ключ), який `chain_audit_delta` не бачить, коли DB↔chain згодні на аномальному числі, — а `mint-slo-breach` міряє ЧАСТКУ успіху, не обсяг, і `scc_minted_total` лишався лічильником без алерта. **Комплемент, не заміна** clawback (той лишається North-Star). Пороги inert-default → [`00_07` ARCH.62](00_07_Action_Plan_Tracker) + [`06_03 §2.8`](06_03_Prometheus_Observability).

**Oracle-driven gate (PATH 1) — повний trustless-ланцюг, що діє ЛИШЕ на цьому шляху (з `telemetry_log`):**

```
tree.peaq_did ≠ nil                        ← peaq Machine Identity
  && telemetry_log.verified_by_iotex       ← IoTeX W3bstream ZK-proof
    && telemetry_log.zk_proof_ref ≠ nil
      && telemetry_log.oracle_status_fulfilled?      ← Chainlink DON consensus
        → blockchain_transaction.status == :sent     ← Polygon EVM mint
          → solana micro-reward sent                 ← Solana SPL reward
```

⚠️ **PATH 1 наразі НЕ виконується у проді — ДЕМОУТНУТО [ARCH.53]** (founder-рішення 2026-07-03): on-chain `sendRequest` вилучено з `Chainlink::OracleDispatchService` (LINK-cost за callback, що не прилетить: DON Functions JS-source / consumer `fulfillRequest` / relayer відсутні; ще й tx_hash≠requestId — lookup не збігся б). Dispatch = local correlation-marker (Крок C); tokenomics-шлях (PATH 2) і `MintBatchCollector` мінтять **без** цього gate (KYC + balance + active-tree enforced; oracle — ні). Цей ланцюг — **latent-код + manual-fulfillment двері**: замикання PATH 1 **відмовлено остаточно** (founder-присуд 2026-07-19, ARCH.53 §🗄️ — Merkle-lineage [ARCH.12/MRV.1] дає аудитору сильніший доказ, ніж DON-переверифікація нашого ж обчислення); guard'и й callback-endpoint збережені.

---

## Повна Архітектурна Схема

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
║    Gateway.find_by(uid:) → mark_seen!(new_ip:)                      ║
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
║      ARCH.121: виняток → лог + Sentry, гроші йдуть далі]            ║
║    ──► IotexVerificationWorker.perform_async(id, created_at_iso)    ║
║    tree.wallet.credit_telemetry!(weighted gp)  (відро E.64)         ║
║                                                                      ║
║  ─────────── КРОК A: peaq DID (одноразово при Provisioning) ─────── ║
║  [ProvisioningController#register] POST /provisioning                ║
║    PeaqRegistrationWorker.perform_async(tree.id)                    ║
║    ▼ Peaq::DidRegistryService#register!                              ║
║    DID = "did:peaq:0x" + SHA256(did:id:created_at)[0:40]           ║
║    Ed25519::sign(peaq_signing_key, did_string) → proof              ║
║    POST {peaq_node_url}/did/register                                 ║
║    → tree.peaq_did saved (UNIQUE index)                              ║
║                                                                      ║
║  ─────────── КРОК B: IoTeX W3bstream ZK-Verification ────────────── ║
║  [IotexVerificationWorker] queue: web3_critical (prio 6), retry: 5  ║
║    Iotex::W3bstreamVerificationService#verify!                       ║
║    POST {iotex_w3bstream_url}/verify                                 ║
║    Body: { device_id, peaq_did, telemetry_log_id, hardware_sig,     ║
║            chaotic_data: { z_value, temp, acoustic, voltage, bio }}  ║
║    Response: { proof_id | receipt_id } → zk_proof_ref               ║
║    → log.update!(verified_by_iotex: true, zk_proof_ref:)            ║
║    → ChainlinkDispatchWorker.perform_async(id, created_at_iso)      ║
║                                                                      ║
║  ─────────── КРОК C: Chainlink Oracle Dispatch ───────────────────── ║
║  [ChainlinkDispatchWorker] queue: web3_critical (prio 6), retry: 5  ║
║    Guard: log.verified_by_iotex? == true                             ║
║    Chainlink::OracleDispatchService#dispatch!                        ║
║    dispatch! = local correlation-marker (ARCH.53 demote):           ║
║      request_id = "chainlink-req-{SecureRandom.hex(16)}"            ║
║      NO on-chain sendRequest / NO RPC (PATH 1 callback unwired)     ║
║    → log.update!(chainlink_request_id:, oracle_status: "dispatched")║
║                                                                      ║
║  ─────────── КРОК D: Oracle Callback → Minting ──────────────────── ║
║  POST /api/v1/oracle_callbacks                                       ║
║    { chainlink_request_id, success: true/false }                     ║
║    → log.update!(oracle_status: "fulfilled" | "failed")             ║
║    ├──► MintCarbonCoinWorker.perform_async (EVM Polygon SCC/SFC)    ║
║    └──► SolanaMicroRewardWorker.perform_async (Solana USDC)         ║
║                                                                      ║
║  ─────────── КРОК E: BlockchainMintingService (EVM) ─────────────── ║
║    Guard: verified_by_iotex? && oracle_status_fulfilled?             ║
║    Guard: wallet.hadron_kyc_status == "approved"                     ║
║    [batchMint path]:                                                 ║
║      eth_call dry-run → batch_dry_run_reverts?                       ║
║        ├── false → client.transact("batchMint") → Polygon Mainnet    ║
║        └── true  → fallback_to_individual_mints                      ║
║                     (кожен mint() окремо; "отруйний" запис ізольовано)║
║    [single mint path]: client.transact("mint") → Polygon Mainnet     ║
║    → blockchain_transaction.status = :sent, tx_hash saved            ║
║    → BlockchainConfirmationWorker.perform_in(30.seconds, tx_hash)   ║
║                                                                      ║
║  ─────────── КРОК F: Solana Micro-Reward (паралельно) ────────────── ║
║    Guard: verified_by_iotex? && oracle_status_fulfilled?             ║
║    POST {SOLANA_RPC_URL} sendTransaction (Ed25519-signed, base64)    ║
║    SPL Token Program: TokenkegQfeZyiNwAJbNbGKPFXCWuBvf9Ss623VQ5DA  ║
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

**Файл:** `firmware/bio_contracts/bio_contract.rb` (ECB-ера; метаболічна формула — спільне `metabolic_core.rb`). ⚖️ [FW.66 S4] CCM-ера має власний контракт без Лоренца — `ccm_contract.rb` (`ccm_state(pt)`: 14 байт plaintext → байт статусу, ABI — [`03_04 §6`](03_04_mruby_Lorenz_Attractor)); бали пристрій там лише ЗАЯВЛЯЄ — гроші рахує сервер, а розбіжність заяви «утримує» бали кадру ([`03_04 §7.3`](03_04_mruby_Lorenz_Attractor)).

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

**Модуль `SilkenNet::BioContract` (firmware) — токеноміка:**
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

**Шифрування:** **AES-128-ECB** апаратним модулем `CRYP` (`CRYP_KEYSIZE_128B`, post-ARCH.42 Variant B) → `HAL_CRYP_Encrypt`. **FW.2 target:** AES-128-CCM (30B wire-rev2.2 packet з 8-byte MIC + Frame Counter + SEC.20-звіт/voc_mv/diag/vpd, апаратно через `HAL_CRYPEx_AESCCM_Encrypt`; розкладка — [`03_05 §2.1`](03_05_Hardware_Symmetric_Crypto_and_Security)).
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

**[ARCH.77]** Тригер — форестерська POST-форма в браузері (не фабрика, не пристрій): межа проходить не за форматом відповіді, а за тим, хто відвантажує клієнта.

**Тригер:** `POST /provisioning` → `ProvisioningController#register`

**Файли:**
- `app/controllers/api/v1/provisioning_controller.rb`
- `app/workers/peaq_registration_worker.rb` — queue: `web3` (prio 7), retry: 5
- `app/services/peaq/did_registry_service.rb`
- `app/services/ed25519_crypto/signing_service.rb`

**Генерація DID:**
```ruby
hex_hash = SHA256("#{tree.did}:#{tree.id}:#{tree.created_at.to_i}")
peaq_did = "did:peaq:0x#{hex_hash[0, 40]}"
# Приклад: "did:peaq:0xa3f8...1e2c" (51 символ)
```

**HTTP-запит до peaq Substrate node:**
```
POST {credentials.peaq_node_url}/did/register
Content-Type: application/json
Timeout: connect=10s, read=30s

Body:
{
  "did": "did:peaq:0x{40hex}",
  "device_id": "SNET-XXXXXXXX",
  "metadata": { "type": "tree", "tree_id": ..., "cluster_id": ..., "registered_at": "ISO8601" },
  "proof": {                    ← опціонально (лише якщо peaq_signing_key є)
    "type": "Ed25519Signature2020",
    "verification_method": "did:peaq:0x...#key-1",
    "signature": "Ed25519::sign(peaq_signing_key, did_string)",
    "public_key": "Ed25519::public_key_from_seed(peaq_signing_key)"
  }
}
```

**Результат:** `tree.peaq_did` збережено в БД (UNIQUE index).
**Ідемпотентність:** `return if tree.peaq_did.present?` + `tree.with_lock`.

---

### Крок B: IoTeX W3bstream ZK-Верифікація

**Тригер:** `IotexVerificationWorker.perform_async(log.id_value, created_at_iso)`
з `TelemetryUnpackerService#commit_telemetry`

**Файли:**
- `app/workers/iotex_verification_worker.rb` — queue: `web3_critical` (prio 6), retry: 5
- `app/services/iotex/w3bstream_verification_service.rb`

**Статус (Wiki 05_01):** ✅ Real — HTTP POST через W3bstream API

🔑 **ACTIVATION-GATED з 2026-09-02 [OPS.37/ARCH.118]:** тригер вище стоїть під `if Iotex::W3bstreamVerificationService.configured?` (обидва значення `IOTEX_W3BSTREAM_URL`/`IOTEX_API_KEY`, ENV-first + credentials-фолбек — один дім «чи нога жива»); обидва воркери (`IotexVerificationWorker`, `IotexBackfillWorker`) виходять WARN-ом без raise, коли нога не сконфігурована (backfill називає лічбу неверифікованих у вікні). Підстава — трейс canopy з симулятором: кожен `TelemetryLog` купував 6 падаючих виконань + щогодинний ре-арм 200 — ~85 % джоб і Redis-команд слоту, невидимих Sentry (`VerificationError` в `excluded_exceptions`); жодна deploy-поверхня значень не несе, а хост із `.env.example` (`w3bstream-api.iotex.io`) не має DNS-запису (ARCH.118). ⚠️ «✅ Real» вище — про КОД (HTTP POST існує), не про живу ногу: у проді вона активується лише провіжном обох значень, і `verified_by_iotex` доти чесно `false` — це не mint-гейт (PATH 2 оптимістичний, «Чесна рамка»).

**Payload до W3bstream:**
```json
{
  "device_id":        "SNET-XXXXXXXX",
  "peaq_did":         "did:peaq:0x{40hex}",
  "telemetry_log_id": 12345,
  "timestamp":        1720000000,
  "hardware_signature": "Ed25519(derive_iotex_seed(did), '{did}:{log_id}:{created_at.to_i}')",
  "chaotic_data": {
    "z_value":        23.4521,
    "temperature_c":  22.5,
    "acoustic_events": 0,
    "voltage_mv":     4200,
    "bio_status":     "homeostasis"
  }
}
```

**HTTP-запит:**
```
POST {credentials.iotex_w3bstream_url}/verify
Authorization: Bearer {credentials.iotex_api_key}
Content-Type: application/json
Timeout: connect=10s, read=30s
```

**Обробка відповіді:**
```ruby
zk_proof_ref = body["proof_id"] || body["receipt_id"]
raise VerificationError if zk_proof_ref.blank?
log.update!(verified_by_iotex: true, zk_proof_ref: zk_proof_ref)
ChainlinkDispatchWorker.perform_async(telemetry_log_id, created_at_iso)
```

**Ідемпотентність:** `return if log.verified_by_iotex?` в воркері.

> **`hardware_signature` чесно:** primary = **Ed25519** окремим Iotex-seed (HKDF `derive_iotex_seed`, domain separation від AES/K_seed) — це **master-backed** (L0 custodial у ladder нижче), не device-bound. SHA256-fallback існує лише для legacy/dev і **fail-closed** у production / `WEB3_STRICT_MODE` (метрика `W3BSTREAM_SIGNATURE_FALLBACK_TOTAL`, S6.13).

---

### Trust-origin ladder — L0 → L1 → L2 [📐 КАНОН trust-походження]

> **One-Home:** це канонічний дім **trust-походження телеметрії** (наскільки криптографічно доведено, що дані прийшли від реального дерева). SE/крипто-частина (SE050, slot-map) — [`03_05 §3.7`](03_05_Hardware_Symmetric_Crypto_and_Security); L2-механізм — §E.60 нижче; залишки/міграція — [`00_07` — SE050-MIGRATION](00_07_Action_Plan_Tracker). Інші доки реферять цю секцію, не дублюють ladder.

**Чесна теза:** «дані з фізичного дерева» — це **мета (true-DePIN North-Star)**, а не сьогоднішній стан. Доказ-походження сходить трьома рунгами, і **зв'язуюче обмеження — ЕНЕРГІЯ, не крипта** (дерево має афордити передати підпис).

| Рунг | Хто підписує | Що доводить | Чого НЕ доводить | Гейт | Статус |
|------|--------------|-------------|------------------|------|--------|
| **L0** custodial | backend (HKDF-derived seed — `w3bstream_verification_service`) | цілісність pipeline + прив'язка до on-chain peaq DID (master-backed) | фізичне походження (backend сам генерує підпис) | — | **зараз** |
| **L1** Queen-attestation | Королева (software-Ed25519, Monocypher; сім'я `EDSK` у Protected Flash — генерується фабричним хостом, **НЕ HKDF-від-master**, інакше backend міг би підробити; backend-verify проти `HardwareKey.ed25519_public_key_hex` — той самий ключ-реєстр, що M2M-auth) | crypto gateway-origin: дані пройшли крізь **реальну** Королеву, не підроблені backend'ом / injection; + integrity CBC-батча (до L1 він був malleable — без MAC) + anti-replay у nonce-вікні | per-tree authenticity (оператор контролює Королеву); replay після nonce-TTL-вікна | — (не gated на анкер/енергію/SE; Queen на LiFePO4) | 🟡 **shipped 2026-06-07** (firmware sign + backend verify + host/RSpec golden-parity; wire-дім [`03_05 §2.2`](03_05_Hardware_Symmetric_Crypto_and_Security)) **+ HIL e2e soft-verified 2026-07-02** (`queen_simulator` signed-режим → повний worker-ланцюг до БД-маркерів, `spec/integration/qatt_hil_e2e_spec.rb`). **Той самий механізм атестує й окремий device-event canary-канал** (SEC.21, тег `SLKN-QEVT1` — [`03_05 §2.2а`](03_05_Hardware_Symmetric_Crypto_and_Security)), не лише телеметрійний батч. 👤 bench-residual: EDSK-flash + e2e на кремнії |
| **L2** per-tree device-voice | **дерево саме** (SE050 non-extractable Ed25519, щотижневий Merkle-корінь) | повне device-origin, **операторо-непідробне** («голос дерева») | — | анкер-TRL + енергія (1 TX ≈ 12.8 мДж SF9 +14 dBm `RFO_LP` — ⚠️ **ECB-ера, payload 16 Б**; CCM-кадр 30 Б ≈ 17.6 мДж; Scenario C з обраним фронтендом — **беззапасна точка**, тож weekly Merkle-корінь (підпис + ≈ 5 LoRa-кадрів на тиждень — [`00_07`](00_07_Action_Plan_Tracker) SE050-MIGRATION) у запас уже не «влазить»: його ціну — довший Δt або дефіцит на тій самій каденції — міряє перерахунок [`ARCH.8`](00_07_Action_Plan_Tracker), а не переписування тут; daily-cadence = відкритий energy-⚖️ — не «39 мДж→Scenario D» [deprecated +22dBm], бо cold-boot/headroom поза цим числом; повний бюджет [`02_03 §9.6`](02_03_BQ25570_MPPT_Nano_Power)) + SE050 populate | **North-Star** (механізм = §E.60 + [`03_05 §3.7`](03_05_Hardware_Symmetric_Crypto_and_Security)) |

> **Крипта доповнює, не замінює:** L0–L2 доводять, що голос **дерева** і **цілий**; але **ЗВТ-метрологія** (STK.5) доводить, що голос **точний** (legal carbon) — 🏠 **внутрішній бюджет цієї точності рахує модель `tools/firmware/uncertainty_budget.rb`** (pure Ruby, `--assert` = HARD-гейт `docs.yml`; канон посилається сюди, не restate'ить числа): у робочій точці Variant C (Δt ≈ 1.54 год — енергомодель з обраним радіо-фронтендом і без інференсу в циклі, ⚖️ founder 2026-09-26 · зріз пʼєзо 2026-09-29, [`02_06 §7.1`](02_06_Unit_Economics_and_BOM)) комбінована `u_c ≈ 6%`, розширена `U(k=2) ≈ 12%`, і **71% дисперсії дає одна складова — `delta_t`, підсилений відображенням `m(Δt)` у ×1.9**. ⚠️ **Точність тут є функцією РОБОЧОЇ ТОЧКИ, а не лише приладу:** біля швидкого краю `U ≈ 5%`, біля повільного — `≈ 30%`, тобто енергетичний оптимум (Variant C обрано за [`02_03 §9.6`](02_03_BQ25570_MPPT_Nano_Power) з енергії — нині це беззапасна точка) і метрологічний оптимум **не збігаються**, і це ⊥ треба назвати метрологу першим. ⛔ Ланцюг бюджету зупинено на `SCC`: крок `SCC → tCO₂` (2000:1) — облікова конвенція, не вимір, тож інструментальної невизначеності не має за побудовою. ⛔ **І з цього прямо випливає межа ЛЕГАЛІЗАЦІЇ, а не лише бюджету** (⚖️ founder 2026-09-05, [`00_07`](00_07_Action_Plan_Tracker) STK.5): **повірочного шляху для КОМПОЗИТНОГО measurand'а «метаболічна жвавість → SCC» не існує** — і не через брак національного еталона чи експертизи, а за **КОНСТРУКЦІЄЮ**: останній крок ланцюга є домовленістю, а над домовленістю ЗВТ не будується. Тому ЗВТ, якого потребує ladder, є **ПОКАНАЛЬНИМ** (`internal_temp` → термометр-еталон · `vcap`-VDDA → вольтметр · `delta_t`/RTC → частотно-часовий еталон), і саме це є всім реальним змістом контакту з метрологом. ⚠️ **Межа присуду вузька:** він знімає ЛЕГАЛІЗАЦІЮ композита, не ТОЧНІСТЬ — `U(k=2) ≈ 12%` лишається чинним внутрішнім числом, а SCC як був, так і лишається utility-токеном, не compliance-інструментом. ⚠️ Дрейф-складові є **апріорними межами при нулі виміряних значень** ([ARCH.84] — писачів калібрувальних колонок у дереві немає), а **slashing** ([`05_05 §3`](05_05_Slashing_and_Risk_Policy)) робить брехню **дорогою**: у чинній Моделі A слеш падає на ту саму організацію, що фінансує кластер, тож skin-in-game дає вертикальна інтеграція, а не bond (⚫ `operator-bond`/BIZ.13 відкликано ⚖️ 2026-08-24 разом із Моделлю B — [`05_05 §3.1`](05_05_Slashing_and_Risk_Policy)). 🔴 Третя нога при цьому **неповна**: у Моделі A бенефіціар є ще й свідком фізичної роботи, тож ціна брехні тримає лише в парі з правилом «атестатор ≠ бенефіціар», чия форма ще не обрана ([`00_07`](00_07_Action_Plan_Tracker) E.20). Трійця (origin + accuracy + skin-in-game) = довірений RWA. Жоден рунг ladder не знімає потреби у ЗВТ та економічному шарі — ⚠️ **але ЗВТ тут читається ПОКАНАЛЬНИМ**, не сертифікацією композита: та знята присудом вище.

> **Чому енергія, а не крипта, — гейт L2:** 21-байтний LoRa-кадр не має місця на підпис (Ed25519 = 64 Б) → per-record device-підпис неможливий; рішення — періодичний **Merkle-корінь** (§E.60), що амортизує один підпис на багато записів. Cadence голосу = скільки енергії дерево зібрало (сильніше дерево говорить частіше).

---

### 🔬 E.60 — Merkle CID-witness: bidirectional integrity bridge Polygon ↔ Filecoin

> **Статус:** ✅ leaf-рівень (2026-06-03) — `CidGenerator` (детермінований CIDv1: codec raw + sha2-256 → base32 multibase, golden-vector проти `ipfs add --raw-leaves --cid-version 1`) + content-CID guard у потоці архівації AuditLog: `ArchiveService` вбудовує самоописовий `content_cid`, `VerificationService` незалежно перераховує його (локально vs віддалено) і fail-fast при розбіжності → детект ex-post підміни архіву. ✅ **Фаза 1б SHIPPED 2026-07-19** — Polygon `archive_root`-нога жива (mint-anchored батч → `mint(bytes32)` → пін артефакту → стемп листя; механіка нижче). Трекер: [`00_07` — E.60](00_07_Action_Plan_Tracker).
> ⚖️ **Лист v2 — сирий CCM-запис: ратифіковано founder 2026-10-10 за рекомендацією (реалізація — нога [`00_07`](00_07_Action_Plan_Tracker) FW.66).** **Присуд:** лист v2 = сирий CCM-запис (DID ‖ FC ‖ шифртекст ‖ MIC) + хеш QATT-конверта, як велить ратифікована печатка (Б) — «якір сирих записів E.60» ([`03_04 §7.3`](03_04_mruby_Lorenz_Attractor)); версія листа — на рядку, не глобальна (ECB-рядки лишаються v1, мінти до фліпу не дістають хибної мітки); диспетчер версій — у свіп-воркері й офлайн-верифікаторі; підйом версії — у день фліпу FW.2. **Підстава:** під (Б) CCM-рядок z не має, тож лист v1 (`{id, did, z_value, bio_status, created_at}`) не комітив би для нього жодного виміру; сирий запис із публічною формулою робить amount виводимим краще, ніж GP у листі. **Ціна:** bytea ≈ 26–31 Б на рядок партиційованої `telemetry_logs`, два читачі вчаться версій, більший lineage-бандл; присуд 2026-07-19 «leaf-v2 (growth_points у листі) чекає фідбеку реєстру» поглинуто. **Найслабша ланка:** чи CCM-шлях зберігає QATT-конверт так, щоб хеш прив'язався до рядка, — не зміряно. ⊕ **2026-10-11 — застосовано, крім хеша QATT (FW.66 (Б) · S8):** версія на рядку, сирий кадр, диспетчер версій (`Mrv::TelemetryLeaf` — його успадковують свіп-воркер, тижневий L1, lineage й архів), обидва верифікатори (форма вище). Уточнення тексту присуду: сирий запис — повний кадр ефіру з байтом gossip (він в AAD CCM; без нього MIC не перевірити), 30 Б. «Підйом у день фліпу» виконує сам прапорець `TELEMETRY_CCM_ENABLED`: v2-рядки народжуються лише на CCM-шляху. ⚖️ **Повернуто founder-у дві ціни, знайдені застосуванням** ([`00_07`](00_07_Action_Plan_Tracker) FW.66): (1) **найслабшу ланку зміряно — конверт НЕ зберігається** (`UnpackTelemetryWorker` перевіряє підпис і відрізає конверт; у рядок доїжджає лише `gateway_attested`, `SHA256(sig)` живе 30 діб nonce'ом у Redis), тож хеш у листі зобовʼязував би щодо об'єкта, якого ніхто не тримає; (2) **підставу «amount виводимий із сирого запису» виправлено:** кадр — шифртекст сесійним ключем, який ратчет знищує (backward secrecy), тож після ротації MIC і вимір із кадру не відтворить ніхто — лист v2 зобовʼязує щодо ІДЕНТИЧНОСТІ кадру, не щодо виміру. ⛔ Вміст v2 — до фліпу FW.2: після першого заякореного v2-листа зміна = v3. ⚠️ Стеля публікації: артефакт архіву пінить кадри назавжди — шифртекст і DID; вміст розкриється лише разом зі злитим ключем сесії.
>
> ⊕ ⚖️ **2026-10-11 — обидві повернуті ціни ратифіковано за рекомендацією і застосовано (FW.66 (Б) · S8b).** Founder: «обидві ⚖️ так на рекомендацію, застосовуй». (1) **Конверт зберігається:** `qatt_envelopes` (sha256 байтів — ключ, ідентичність тримає CHECK; лише АТЕСТОВАНІ батчі з даними — неатестований нічого не доводить, heartbeat ніхто не посилає), рядок несе `qatt_envelope_sha256`, лист v2 — теж, а lineage-бандл — самі конверти, чий Ed25519-підпис офлайн-верифікатор перевіряє OpenSSL (строго S < L — ратифікований вміст спирається на SEC.43, знайдений тим самим застосуванням). (2) **Лист v2 несе виведене сервером:** вхід формули `ema_delta_t_s` (NULL — паніка; твердження сервера — розшифрований із шифртексту, якого аудитор не відкриє) і бали кадру `growth_points` до зважування (цілі; 0 або формула v2 від входу — верифікатор перевіряє їхню УЗГОДЖЕНІСТЬ, не вхід, а нуль при додатній формулі рахує «утриманням», причину лист не несе). **Формулу балів v2 ЗАМОРОЖЕНО разом із версією** (`LeafPayloadShape::V2_POINTS`, пін ≡ живій формулі на всьому u16): калібрування порогів E.63 означає лист v3, а не тихо «підроблені» старі листи — ціна, яку присуд не називав. Сума балів листя — БАЗА кредиту, не amount (коефіцієнт породи й денне відро E.64 — поза листом).
>
> ⊕ ⚖️ **2026-10-11 — дві нові ціни застосування, ДЕЛЕГОВАНО й ратифіковано.** Founder спершу «на обидва не знаю. продовжуй», далі «треба обидва ще проаналізувати, подумати і прийняти рішення, щоб не відкладати», після рішень — «обидва рішення влаштовують». **(А) Звідки аудитор знає, що ключ — Королевин.** Присуд: реєстрація й ротація Ed25519-ключа Королеви пишуться в ланцюг AuditLog організації (`HardwareKey#register_attestation_key!`, лише публічний ключ); lineage-бандл несе запис реєстрації поруч із конвертом, а верифікатор вимагає, щоб ключ був зареєстрований не пізніше за найраніший лист, що на конверт посилається. ⚠️ **Підставу звужено того ж дня ([`00_07`](00_07_Action_Plan_Tracker) ARCH.122, Opus-адверсар діфу):** «голову ланцюга щотижня запечатує L1-якір» правдиве лише для організації, що писала останньою перед якорем, — `leaf0` несе одну голову, не кожну; формулу якоря повернуто founder-у ⚖️ з рекомендацією, доти дата реєстрації для решти організацій — issuer-asserted. ⊕ **2026-10-24 звуження знято** ([`00_07`](00_07_Action_Plan_Tracker) ARCH.122, ⚖️ founder): `leaf0` несе корінь голів усіх ланцюгів, а бандл — шлях від голови своєї організації (`audit_chain_seals`); підстава «голову ланцюга щотижня запечатує L1-якір» знову правдива для кожної організації. Підстава: без незалежної точки підпис доводить лише самоузгодженість бандла — емітент, що вигадав рядки, вигадав би й ключ. Ціна: шлях доведення від запису до заякореної голови в бандл не входить — аудитор звіряє з експортом аудиту організації. Найслабша ланка: ключі, зареєстровані до зміни, історії не мають (живих Королев із ключами сьогодні немає). **(Б) Конверти — лише в lineage-бандлі (аудиторський канал), НЕ в публічному IPFS-артефакті архіву.** Підстава: публікація незворотна; підписаний заголовок не редагується, не зламавши підпис, і видає стан детектора спуфінгу (`CCM_SPOOF` / `LEGACY_DROPS`) та здоровʼя Королеви; шифртекст несе записи чужих організацій під ключем, похідним від майстра. Ціна: публіка бачить лише хеш конверта. Найслабша ланка: реєстр, що вимагатиме публічного доказу атестації, — тоді публікувати весь конверт (частково підпис не переживе).

> **🧭 Архітектурний контракт (ARCH.12 × E.60 × L2; Фаза 1а SHIPPED 2026-07-19).** Ця секція — **One-Home leaf-формули** (нижче) і структури Merkle-кореня для всіх трьох застосувань. (1) **Паралель, не вкладеність:** E.60 `archive_root` (Polygon, per-batch, archive-integrity) і тижневий `state_root` (Eth L1, [`05_04`](05_04_Ethereum_L1_State_Anchor) ARCH.12, supply-finality) — **два незалежні якорі**, що ділять ОДИН `MerkleTree` primitive + цю leaf-формулу; нуль крос-чейн зчеплення. (2) **leaf = Z** (не λ — λ many-to-one → слабший DCI, Beyond-TRL-9 [`03_04 §5`](03_04_mruby_Lorenz_Attractor)). (3) **hash = sha256** (One-Home з anchor + Filecoin CID; keccak/OZ-`MerkleProof` — upgrade-path лише за on-chain-verify споживача, YAGNI). (4) Примітив **ієрархічний** (cluster-subtree → root) — мапиться на L1/L2/L3 ([`00_07` ARCH.1](00_07_Action_Plan_Tracker)) і не впирається у scale ([`00_07`](00_07_Action_Plan_Tracker) ARCH.52). L2 device-voice clawback-policy при mismatch — [`05_05 §3.3`](05_05_Slashing_and_Risk_Policy).
>
> **✅ Фаза 1а (перший споживач = ISO-звіт/MRV.1, founder 2026-07-19):** примітив `lib/merkle_tree.rb` SHIPPED (RFC-6962 domain-sep 0x00/0x01 · promotion непарного вузла · hash-of-hex · двоярусність = композиція verify×2 у споживачах, примітив ярусів не знає) + **код-дім leaf-формули = `Mrv::TelemetryLeaf`** з піненою серіалізацією скалярів: `device_uid = tree.did` (`Tree#device_uid` НЕ існує — did під `attr_readonly`, лист не «переїжджає»), `z_value = BigDecimal#to_s("F")` (plain fixed-point, НЕ scientific-notation; NULL → JSON null — рядок ніколи не виключається), `bio_status` = сирий enum-integer (rename-proof), `created_at = utc.iso8601(6)`. Версія листа — на РЯДКУ (`telemetry_logs.leaf_version`, без дефолту схеми; пару «версія ⟷ кадр» тримає CHECK `telemetry_logs_leaf_version_shape`), тож зміна формули = нова версія, а історичні корені перераховуються формулою своїх рядків. ⊕ **Лист v2** (FW.66 (Б) · S8 + S8b, CCM-рядок — z немає): `{leaf_version: 2, telemetry_log_id, device_uid, raw_record, qatt_envelope_sha256, ema_delta_t_s, growth_points, created_at}`, де `raw_record` — сирий кадр ефіру 30 Б (DID ‖ gossip ‖ FC ‖ шифртекст ‖ MIC) у нижньому hex, `qatt_envelope_sha256` — хеш підписаного конверта батча (нижній hex | null — не атестовано), `ema_delta_t_s` — вхід формули балів (ціле | null — паніка; твердження сервера), `growth_points` — бали кадру до зважування породою й відра E.64 (ціле: 0 або формула v2, заморожена в `LeafPayloadShape::V2_POINTS`); v1-payload версії не декларує (його пінить золотий вектор), v2 — ключем. Форму обох версій офлайн судить `lib/leaf_payload_shape.rb` (точні ключі; DID у перших 4 байтах кадру = `device_uid`; дослівний повтор кадру; невідома версія — відмова; версія схеми/артефакту й мітки ⟷ версії листя) у обох верифікаторах; lineage ще й: один `telemetry_log_id` — один лист на весь бандл, лист не двоїться в кредиті, «sealed» виводиться з наявності кореня, а не з мітки файлу. ⊕ [DOC-T.131] Lineage-верифікатор відтоді кредитів і їхнього `seal` (sealed/unsealed) не знає: один `telemetry_log_id` — один лист, субкорінь вікна — з усього його листя, схема одна (`silken.mrv.windows.v1`), тож пара «версія схеми ⟷ версія листя» лишилась архівному верифікатору, а lineage-бандлу — відмова невідомої версії формою листа. Мітка tx `telemetry_lineage_version` і шапка артефакту кажуть НАЙВИЩУ версію листя вікна/батчу з тих самих рядків, що хешуються (мінт до фліпу — 1; порожнє вікно чи збій кореня — NULL, не вигадана). Живі споживачі: Eth-L1 `state_root` ([`05_04 §Merkle`](05_04_Ethereum_L1_State_Anchor)) + mint-lineage вікна (MRV.1) + Polygon `archive_root` (Фаза 1б нижче — реюз leaf-формули 1:1, «1 batchMint = 1 батч» істинне ЗА КОНСТРУКЦІЄЮ mint-anchored осі, не перегрупуванням collector'а).
>
> **✅ Leaf-guard озброєно (2026-07-04):** `FilecoinVerificationSweepWorker` (cron 04:40 UTC, queue `low`) кличе `VerificationService#verify!` двома вибірками — свіжо-заархівовані (24h-вікно, кожен архів звірено хоч раз) + **випадкова вибірка старших** (ex-post підміна можлива будь-коли — самі свіжі не покривають threat-model). Mismatch → ERROR-лог + `silkennet_filecoin_verification_failures_total{reason=cid_mismatch|chain_hash_mismatch}` ([`06_03 §2.8`](06_03_Prometheus_Observability)); integrity-fail не «лікується» retry, gateway-флейк = unreachable (не failure). Вибірка старших — `ORDER BY RANDOM()` O(n) `[transitional]`, апгрейд-шлях TABLESAMPLE при мільйонах архівів.

**Проблема (data-integrity gap):** Раніше Filecoin/IPFS pin відбувався **після** мінту в Polygon — блокчейн-транзакція не мала криптографічного зв'язку з архівом. Зловмисник міг ex-post підмінити archive у Pinata (новий CID), і ніхто би не помітив, що SCC-token посилається на інший набір даних.

> **⚠️ Чому batch-CID НЕ може бути witness для per-device ZK-proof:** W3bstream доводить ZK-факт для **окремого** пристрою (`device_uid`, його Z; ⊕ 2026-10-24: «його Z» — це `z_value` у payload Кроку B, тобто ДАНІ, а не обчислення Лоренца в circuit; ZK-доказ самого обчислення потребував би fixed-point int-math — [`03_04 §1.2`](03_04_mruby_Lorenz_Attractor), архівний ARCH.18). Якщо witness — це CID цілого batch (з `telemetry_log_ids` багатьох дерев), то: (а) CID змінюється, щойно в batch потрапляє будь-який інший лог; (б) per-device proof з batch-CID не доводить криптографічно, що payload **саме цього** дерева включений в архів — лише що пристрій «знав» CID.

**Рішення — Merkle-дерево (✅ Фаза 1б SHIPPED 2026-07-19, mint-anchored вісь):** батч ≔ **union lineage-вікон tx'ів одного мінт-диспатчу** (реюз MRV.1-вікон 1:1); листя = per-record CID (leaf-формула вище); корінь `archive_root` їде в `mint(bytes32)` і пінить артефакт. «1 batchMint = 1 телеметрія-батч» істинне за конструкцією — intake-шлях (Крок B, W3bstream per-log) НЕ чіпається.

**Механіка (код-доми: `Mrv::TelemetryArchiveBatchService` + `TelemetryArchiveBatchWorker` + модель `TelemetryArchiveBatch` — [`04_01`](04_01_Data_Models_and_Entities)/[`04_02`](04_02_Business_Logic_and_Services)):**
- **Побудова** (у `BlockchainMintingService`, per token-group, ПІСЛЯ KYC/SEC.13/circuit-фільтрів, ПОЗА oracle-локом): union вікон через `Mrv::LineageWindow` у **глобальному порядку `(created_at, id)`** → `archive_root = MerkleTree.root(leaf_cids)`. Batch-row + **set-once** `blockchain_transactions.archive_batch_id` для ВСІХ tx — в одній транзакції зі звіреним member-set (root-set ≡ bind-set СТРОГО): **partial-bind** (конкурент забрав частину tx між читанням членства і bind'ом) → rollback усього + до двох проходів перечитування, друга гонка поспіль → `build_failed` (fail-open); `create_or_find_by(archive_root, token_type)` → конкурентні build'и конвергують; re-dispatch групує по членству і реюзає stored root; transact-цикл — **per-підгрупою** («один on-chain виклик = один root» фізично, bisect у межах підгрупи), rescue живе пер-підгрупою (збій пізньої групи не чіпає вже-sent ранню), **claim під `FOR UPDATE`** бере лише вільні рядки — `:pending` і `:failed` без балів ([ARCH.62](00_07_Action_Plan_Tracker): retry після часткової multi-групової відмови й джоб зі застарілим статусом у памʼяті не сміють re-flip'ити чуже — double-mint guard).
- **Контракти:** `mint`/`batchMint` +`bytes32 archiveRoot` **симетрично SCC + SFC** (founder-рішення 2026-07-19 — один Ruby ABI, нуль per-token гілок; SCC-alias `mintForTree` несе той самий параметр — SFC такого entry-point не має, він кластерний); події `CarbonMinted`/`ForestMinted` +**indexed** archiveRoot (topic-lookup за root) + subgraph-поле.
- **Пін** (`TelemetryArchiveBatchWorker`, первинний enqueue при створенні; backstop = `FilecoinReconcileWorker`): rebuild артефакту **З ВІКОН** (ніколи зі стемп-фільтра `archive_root` — у стемп-щілині набір був би неповний) → звірка кореня → **стемп** `telemetry_logs.{archive_root, merkle_leaf}` (raw-SQL VALUES-join; seal-guard моделі тримає AR-шлях мутацій, sweeper-нога `FilecoinVerificationSweepWorker` семплить raw-шлях) → пін JSON-артефакту (**Pinata IPFS pinning — чесно НЕ Filecoin-deal**; авторитет мосту = корінь on-chain, не hosting) → CAS-термінал. Розбіжність кореня при живих логах → стан `mismatch` (integrity-алерт + runbook [`06_08 §4`](06_08_Resilience_and_Failover_Policy); **НЕ** `manual_review` — money-периметр недоторканий); листя < leaf_count (дроп партицій) → `retention_expired`; батч без tx → `superseded`. Збій build → `build_failed`-слід (NULL-root, reason, tx_ids) БЕЗ біндингу + мінт їде zero32 (fail-open: money liveness > optional witness). **Repair-нога** (воркер на `build_failed`): пізній rebuild незабраних tx вдався → `repair!` → `pending` → пін (root off-chain-only — легально, «zero32 = без клейму»); неможливий (tx розібрані / вікна порожні) → `abandon_repair!` → `superseded` (вихід із reconcile-скоупу).
- **Семантика кореня:** root = свідок evidence-набору **ДИСПАТЧУ** (N:1): bisect-/individual-/partial-KYC-мінти несуть той самий root; вікна не-мінтованих tx у бандлі легальні; insurance/celo/burn-tx у змішаному слайсі = член батчу з порожнім внеском. `bytes32(0)` = **«без witness-клейму»** (windowless-диспатч або build-збій), НЕ «порожньо»; zero32-мінт при непорожніх персистованих вікнах = інцидент (метрика+алерт). Перерахунок root із БД ПІСЛЯ піну = діагностика, не істина (істина = артефакт + chain). `ForestMinted(root)` = MRV-witness, **НЕ carbon-клейм** (токен-семантика живе в токені).
- **Верифікація:** артефакт самоописовий (leaf-payloads + leaf_cids + per-tx window-tuples + tree_did + tax_rate + verification_instructions) → офлайн `scripts/verify_archive_bundle.rb` (сіблінг lineage-верифікатора): leaf-CID + корінь у порядку масиву + **window-binding** (кожен лист ∈ рівно одне вікно свого дерева — smuggled-leaf/overlap детекція) + **форма листа за версією** (`lib/leaf_payload_shape.rb`; у v2 — DID кадру) + жоден сирий кадр і жоден `telemetry_log_id` не стоять двічі + версія артефакту й шапки ⟷ версії листя (артефакт із v2-листям — `artifact_version: 2`, бандл lineage — схема `silken.mrv.lineage.v2`: верифікатор, написаний до v2, на них падає, а не пропускає перевірки кадру; [FW.66 (Б) · S8]; ⊕ [DOC-T.131] схеми lineage `v1`/`v2` знято — бандл вікон має одну схему `silken.mrv.windows.v1`, старі верифікатор відкидає) + **[S8b]** бали v2 ⟷ заморожена формула від `ema_delta_t_s` (утримання рахується, третє значення — відмова). Конвертів QATT артефакт НЕ несе (⚖️ 2026-10-11 ↑ — лише хеш і лічба «з конвертом / без»); їх, із записом реєстрації ключа Королеви, несе lineage-бандл, і `scripts/verify_lineage_bundle.rb` перевіряє хеш, рамку й Ed25519-підпис кожного (OpenSSL, строго S < L — самоперевірка на векторі RFC 8032 перед першим), посилання листя на конверт в обидва боки, місткість конверта (листів на нього не більше, ніж 31-байтних CCM-записів уміщає шифртекст) і дати — прийом і реєстрацію ключа не пізніше за найраніший лист, що на конверт посилається, з допуском 5 хв на годинники хостів (час, запечатаний у самому листі, — єдиний, якого емітент заднім числом не пересуне). ⚠️ Дерево організації А, почуте Королевою організації Б, приносить у бандл А конверт Б із записом реєстрації з ланцюга Б: верифікатор рахує таких «Королев інших організацій», а ключ звіряється з експортом аудиту Б. Що ключ Королевин — звірка запису з експортом AuditLog організації; що кадр лежить усередині конверта — issuer-asserted (шифртекст під ключем Королеви). Issuer-asserted (чесно задекларовано в артефакті І скрипті): amount'и (v1 балів не несе — лише Z; у v2 сума балів листя — база, не amount: коефіцієнт породи й відро E.64 поза листом), повнота набору, root→ipfs_cid discovery; перевірка повтору ловить лише ДОСЛІВНИЙ повтор — ключі в емітента.

**Що лишається неархівованим (чесна межа):** телеметрія поза вікнами диспатчів — дерева нижче mint-порогу, хвіст після останнього мінту, неактивні дерева. ⊕ 2026-11-28: у продовому слоті без KYC-провайдера поза вікнами лишається вся телеметрія — гард мінту не пропускає жодного бенефіціара (`web3-pipeline` гоча #12); архів-батч Ф1б іде разом зі зрізом W1 (машинне прочитання ⚖️ [`01_03 §4`](01_03_EBFC_Enzymatic_Bio_Fuel_Cell) ⊕ П4 — перегляд). Тижневий `state_root` (гілка А) її **АНКОРИТЬ** (hash на Eth-L1, всі логи кластерів), але availability-ноги не має — впаде ретеншн, ці якорі стануть вакуумними. Weekly-archive нога = 🔗-gated founder-рішенням 2026-07-19 (свідомо чекаємо compliance-вимогу; [`00_07`](00_07_Action_Plan_Tracker) E.60-residual). (**Паралельний** якір тому самому `MerkleTree` primitive — тижневий state-root [`05_04`](05_04_Ethereum_L1_State_Anchor) ARCH.12: окремий чейн/таймскейл, не вкладений — архітектурний контракт вище. W3bstream/ZK-вісь Кроку B споживатиме той самий leaf/root — майбутній L2-рунг.)

---

### Крок C: Oracle-маркування (Chainlink demoted — ARCH.53)

**Тригер:** `ChainlinkDispatchWorker.perform_async` з `IotexVerificationWorker`

**Файли:**
- `app/workers/chainlink_dispatch_worker.rb` — queue: `web3_critical` (prio 6), retry: 5
- `app/services/chainlink/oracle_dispatch_service.rb`

**Статус:** ⚪ Demoted **[ARCH.53]** — on-chain `sendRequest` вилучено (LINK-cost за callback, що не прилетить: DON-нога unwired, tx_hash≠requestId). `dispatch!` = local correlation-marker, без RPC; єдиний ENV Chainlink-родини = `CHAINLINK_HMAC_SECRET` (callback-endpoint). On-chain гілка (Router ABI registry + bytecode probe + payload-builder) воскресає з git при замиканні PATH 1. Огляд моделі довіри — «Чесна рамка» вище + [`05_01` картка №9](05_01_Multichain_Architecture).

**Guard-перевірка:**
```ruby
raise DispatchError unless @log.verified_by_iotex?
```

**Що робить:**
```ruby
request_id = "chainlink-req-#{SecureRandom.hex(16)}"  # local correlation-marker
# oracle_status — enum з prefix (oracle_status_dispatched?, oracle_status_fulfilled? тощо)
log.update!(chainlink_request_id: request_id, oracle_status: "dispatched")
```

Маркер — dedup-ключ Solana-винагород ([ARCH.51]) + idempotency-guard dispatch/callback-шляхів; тому колонка жива й після демоуту. Демоут-інваріант пінить тест: dispatch не торкається `Web3::RpcConnectionPool`.

**Ідемпотентність:** `return if log.chainlink_request_id.present?` в воркері.

---

### Крок D: Oracle Callback — ⚪ latent [ARCH.53]

**Тригер:** `POST /api/v1/oracle_callbacks` (сьогодні не прилітає — DON unwired, dispatch = local marker; endpoint live для майбутнього PATH 1 / manual-fulfillment)

**Файл:** `app/controllers/api/v1/oracle_callbacks_controller.rb`

**Авторизація:** `skip_before_action :authenticate_user!`
— машинний ендпоінт (без сесійної автентифікації).

**Пошук TelemetryLog з partition pruning** — делегуванням у One-Home, не власною арифметикою:
```ruby
log = TelemetryLog.where(chainlink_request_id: params[:chainlink_request_id])
                  .partition_pruned(params[:created_at], metric_caller: "OracleCallbacksController")
                  .order(created_at: :desc).first!
```

> 🔴 **⛔ Точна рівність** (`where(created_at: Time.iso8601(params[:created_at]))`) — саме та форма, яку [`S6.16`](04_01_Data_Models_and_Entities) винищив із коду 2026-08-07: ISO-8601 несе СЕКУНДИ, колонка — мікросекунди, тож збіг можливий лише випадково, і промах на цьому шляху ТИХИЙ. Прунити вона таки прунить — не знаходить. Клас на майбутнє (S6.16): коли правило винищує форму, свіп мусить іти й по ПРИКЛАДАХ у доках, а не лише по `app/` — канонічний приклад учить копіювати дефект.

**Успішний callback:**
```ruby
log.update!(oracle_status: "fulfilled")
MintCarbonCoinWorker.perform_async(log.id_value, log.created_at.iso8601(6))
SolanaMicroRewardWorker.perform_async(log.id_value, log.created_at.iso8601(6))
```

**Невдалий callback:**
```ruby
log.update!(oracle_status: "failed")
```

---

### Крок E: EVM Мінтинг SCC/SFC на Polygon

**Файли:**
- `app/workers/mint_carbon_coin_worker.rb` — queue: `web3_critical` (prio 6), retry: 5
- `app/services/blockchain_minting_service.rb`

**Trustless Guard Clauses (oracle-гілки — лише при flow з telemetry_log):**
```ruby
raise "Security Breach: Data not verified by IoTeX"               unless telemetry_log.verified_by_iotex?
raise "Security Breach: Chainlink Oracle consensus not fulfilled"  unless telemetry_log.oracle_status_fulfilled?  # enum method
# TokenomicsEvaluatorWorker без log — оптимістичний мінт: growth_points зараховані
# credit! ДО/паралельно verify (НЕ downstream від нього), oracle-gate НЕ діє на
# tokenomics-шляху (anti-fraud = ex-post clawback) → §Модель довіри + ARCH.53.

# [KYC.1] KYC-гейт діє на ОБОХ шляхах, per-tx SKIP (S2 — не raise на весь батч;
# skipped tx лишається :pending до верифікації). Гейт = статус БЕНЕФІЦІАРА адреси:
@wallet_mapping.select { |_id, tx| !tx.wallet.kyc_approved_for_minting? }  # → skip
# Wallet#kyc_approved_for_minting?: власна адреса → власний hadron_kyc_status;
# custodial (без власної адреси, мінт на адресу організації) → успадковує
# organizations.hadron_kyc_status. Approval-шлях: біндинг/зміна crypto_public_address
# (Organization АБО Wallet) → after_commit → HadronKycVerificationWorker →
# HadronComplianceService (dev/no-key = simulate-approve; prod strict = реальний API);
# зміна адреси скидає статус у pending (KYC чіпляється до адреси, ре-верифікація).
# [ARCH.65] after_commit-enqueue разовий + retry:5 без exhausted-hook → вичерпані 5 =
# pending (тихий mint-skip); HadronKycReverifyWorker cron (:50) переозброює verify.
# ⚠️ [ARCH.118] це НЕ auto-heal: писач approved адресата не має, дренаж неможливий.
```

⛔ **Преміса цього блоку СПРОСТОВАНА [ARCH.118 · ARCH.119, 2026-09-04], і механіка від того не змінилась — змінилось, що вона ЗНАЧИТЬ.** Модель була «Hadron-простій», вимір дав **неіснування вендора**: `Polygon::HadronComplianceService` є єдиним рантайм-писачем `hadron_kyc_status = "approved"`, а адресата в нього немає. Отже «auto-heal» щогодини переозброює драбину, якій нема куди дійти, і «тихий mint-skip» є не рідкісним крайовим випадком, а **постійним станом кожного бенефіціара** — з власною адресою так само, як custodial (обидві гілки гарду чекають того самого писача). ✅ **Лік ухвалено й відвантажено [ARCH.119, ⚖️ 2026-09-04]: enqueue гейтований `verification_reachable?`** (`configured? || simulation_allowed?` — дім предикатів у сервісі, [`04_02`](04_02_Business_Logic_and_Services)). Три наслідки, які варто читати разом. (1) Обидва `after_commit`-хуки й крон-ре-арм більше не ставлять джоб у проді без ключа — драбина не будується взагалі, замість того щоб будуватись і падати. (2) **dev/test не змінився**: `simulation_allowed?` там істинний, тож заглушка апрувить і мінт-демо живе — саме тому гейт стоїть на `verification_reachable?`, а не на `configured?`. (3) 🔴 **Статус бенефіціара при цьому НЕ покращився ані на крок** — він і далі вічно `pending`, і mint-skip лишається постійним станом; гейт зняв марну роботу, а не причину. Причина одна — вибір провайдера, [`00_07`](00_07_Action_Plan_Tracker) `BIZ.20`.

**Oracle Balance Check:**
```ruby
balance = client.get_balance(oracle_key.address)
raise "🚨 Оракул НЕ ПРОВІЖИНЕНО (баланс 0)" if balance.zero?            # ⛔ нуль ≠ вичерпання
raise "🚨 Баланс Оракула НИЖЧИЙ ЗА МІНІМУМ" if balance < 0.05 * (10**18)  # 0.05 MATIC
```

**Rate Limiting:**
```ruby
Sidekiq::Limiter.window("web3_rpc", 50, :second, wait: 5)  # 50 RPC/sec global
```

**Мінтинг:**
- Одиночний: `client.transact(contract, "mint", to, amount, identifier, root_arg)`
- Пакетний: `client.transact(contract, "batchMint", recipients[], amounts[], identifiers[], root_arg)`
- Dynamic Tax: 2% до `DAO_TREASURY_ADDRESS` (якщо `insurance_pool_requires_funding?`)

**Solidity ABI контракту:**
```json
[
  { "name": "mint",      "inputs": ["address to", "uint256 amount", "string treeDid", "bytes32 archiveRoot"] },
  { "name": "batchMint", "inputs": ["address[] recipients", "uint256[] amounts", "string[] treeDids", "bytes32 archiveRoot"] }
]
```

> ⚠️ **`archiveRoot` — четвертий вхід ОБОХ функцій [ARCH.117]:** E.60-свідок, що привʼязує мінт до архівного кореня; виклик без нього дає хибний селектор, і той ревертить fail-closed — монет не втрачає. 🔴 **Гейт `solidity_signature_arity_check` тут PASS, і це не збій, а його оголошена форма:** він шукає токен `mint(` з типами, а JSON-запис `"name": "mint"` типи несе, але токена `mint(` — ні: це третя сліпа форма, і шапка `scripts/solidity_signature_arity_check.rb` називає її поіменно (популяція — цей блок і [`05_04`](05_04_Ethereum_L1_State_Anchor)). Після будь-якої зміни сигнатури цей блок звіряють руками.

**Rollback:** `MintingRollbackService.call(transactions:)` при вичерпанні 10 retry `BlockchainConfirmationWorker`
через `sidekiq_retries_exhausted` (~15-20 хвилин поллінгу мемпулу) — покриває **confirmation-failure** (tx застрягла в мемпул-лімбі). **[ARCH.45]** broadcast↔DB crash-window (on-chain пройшов, DB-запис впав до фіксації) — окремий клас, закритий durable intent-marker + `unsettled_within` reconcile-guard (Solana payout / burn / Etherisc; [`04_02 §4/§10`](04_02_Business_Logic_and_Services)).

---

### Крок F: Solana Мікро-Винагорода (паралельно з EVM)

**Файли:**
- `app/workers/solana_micro_reward_worker.rb` — queue: `web3` (prio 7), retry: 3
- `app/services/solana/minting_service.rb`

**Статус (Wiki 05_01):** ✅ Real — `sendTransaction` з Ed25519 підписом.

**Oracle Balance Guard:**
```ruby
verify_oracle_balance!(fee_payer_pubkey)
# raises при balance < MIN_ORACLE_BALANCE_LAMPORTS (0.05 SOL = 50M lamports)
```

**Розрахунок:**
```ruby
base  = 10_000          # 0.01 USDC у lamports
bonus = growth_points * 100   # 100 lamports / growth_point = 0.0001 USDC
total = base + bonus    # max: 10_000 + 62×100 = 16_200 lamports = 0.0162 USDC
# Stored max = 62 (Wire 5-bit max 31 × backend ×2 upscale, FW.29-PACK).
# Solana::MintingService ОЧІКУЄ growth_points у stored-діапазоні 10..62.
```

**Trustless Guards:** Ідентичні до EVM (`verified_by_iotex?` + `oracle_status_fulfilled?` — enum method).

---

## Усі Шляхи до `Wallet#lock_and_mint!` (Guard Inventory) [DOC.7]

> **Контекст:** `Wallet#lock_and_mint!(points, threshold, token_type)` — атомарна операція з `pessimistic_lock`, що конвертує `growth_points` у SCC (курс — [`05_03`](05_03_Tokenomics_SCC_and_SFC)). Схема нижче перелічує **п'ять шляхів** money-тракту з їхніми guard chain'ами. ⊕ **Дротовані спостерігачі money-тракту (2026-08-29):** `sn-alert-mint-chunk-errors` — per-wallet збої, ПРОКОВТНУТІ `EvaluateTreeBatchWorker` у `rescue StandardError` (джоба звітує успіх, retry немає, DeadSet порожній); `sn-alert-lineage-root-failed` — `attach_lineage_root` упав, мінт пройшов, `telemetry_merkle_root` лишився NULL, тобто **кредит виданий без witness-клейму**. ⚠️ Другий інкрементується ЛИШЕ в `rescue`: порожнє вікно віддає `nil` і проходить БЕЗ лічби, тож його зелене НЕ означає «доказ на місці» ([`00_07`](00_07_Action_Plan_Tracker) INF.26, відкрита ⚖️ про семантику порожнього вікна). ⚠️ **Але «викликають» тут завищення, і це виміряно `grep` по `app/`+`lib/` ([ARCH.94], 2026-08-12): сам метод має РІВНО ОДНОГО викликача — `EvaluateTreeBatchWorker` (PATH 2).** PATH 1 латентний за побудовою (oracle-callback не дротований — [ARCH.53]), PATH 3 звільняє резерв, а не конвертує, PATH 4 свідомо не торкається `balance`/`locked_balance` (нижче), тож перелік описує **периметр guard'ів money-тракту**, а не множину call-site'ів. Читай його так — інакше висновок «шляхів багато, отже інваріант перевіряється в багатьох місцях» хибний: інваріант конверсії сьогодні тримає одна функція й один її викликач. Ця секція — єдина точка істини; будь-який новий шлях повинен бути доданий сюди.

```
                                ┌─────────────────────────────────────┐
                                │  Wallet#lock_and_mint!(points,      │
                                │                       threshold,    │
                                │                       token_type)   │
                                │  • pessimistic_lock                 │
                                │  • atomic: locked += points         │
                                │    (RESERVE — balance untouched)    │
                                │            queue MintCarbonCoinJob  │
                                └──────────────┬──────────────────────┘
                                               ▲
        ┌─────────────────────────────────────┼─────────────────────────────────────┐
        │                                      │                                      │
   PATH 1                                  PATH 2                                  PATH 3
   Oracle-driven                           Tokenomics                              Slashing recovery
   (per-telemetry, hot path)               (hourly batch)                          (after burn rollback)
        │                                      │                                      │
   ▼                                      ▼                                          ▼
   MintCarbonCoinWorker          TokenomicsEvaluatorWorker            MintingRollbackService
   (web3_critical #6)            (default #5)                         (critical #3)
        │                                      │                                      │
   GUARDS:                       GUARDS:                              GUARDS:
   ✓ verified_by_iotex?          ✓ available_balance >= threshold     ✓ original burn TX confirmed
   ✓ oracle_status_fulfilled?    ✓ kyc_status == "approved"           ✓ rollback authorized by admin
   ✓ hadron_kyc_status==approved ✓ NOT in cooldown window              ✓ idempotency by tx_hash
   ✓ chainlink_request_id match  ✗ (does NOT need oracle)              ✗ (bypasses oracle)
   (raises if any fails)         (silently skips if any fails)         (raises + Sentry capture)

        │                                      │                                      │
        └──────────────────┬───────────────────┴──────────────────┬───────────────────┘
                           │                                      │
                    PATH 4                                  PATH 5
                    Solana micro-rewards                    Manual admin (super_admin only)
                    (parallel rail, NOT SCC)                (rake task, audit-logged)
                           │                                      │
                    SolanaMicroRewardWorker                MintingAdminController
                    (web3 #7)                              (admin/super_admin)
                           │                                      │
                    GUARDS:                                GUARDS:
                    ✓ wallet.solana_address present        ✓ Pundit policy: super_admin only
                    ✓ NOT main lock_and_mint! (parallel)   ✓ Confirmation token (re-typed)
                    ✗ (calls Solana::MintingService        ✓ AuditLog entry created
                       directly, NOT lock_and_mint!)
```

> **[SEC.13] `peaq_did_compromised` mint-skip** (cross-path guard у `BlockchainMintingService`, після `lock_and_mint!`): дерево з `tree.peaq_did_compromised?` **пропускається** (SKIP, не raise — одне скомпрометоване дерево не зриває весь батч; решта мінтиться) перед on-chain mint. Підроблений peaq signing-key міг би замінтити для фейкового DID. Застосовується до Path 1 + Path 2 (обидва через `BlockchainMintingService`); дім revocation-runbook — [`06_04 §5.4`](06_04_Secrets_Checklist).

### Інваріанти для всіх шляхів

| Інваріант | Path 1 | Path 2 | Path 3 | Path 5 | Контроль |
|-----------|--------|--------|--------|--------|----------|
| Pessimistic lock на Wallet | ✅ | ✅ | ✅ | ✅ | `Wallet#lock_and_mint!` сам бере lock |
| Idempotency (повторний виклик не подвоює) | ✅ за `chainlink_request_id` | ✅ за `evaluation_period_id` | ✅ за `original_tx_hash` | ✅ за `confirmation_token` | DB unique constraint |
| `BlockchainTransaction.aasm: pending` створено | ✅ | ✅ | ✅ | ✅ | `MintCarbonCoinJob` |
| Rate limit (per wallet, anti-DoS) | ✅ Sidekiq уніфікований | ✅ cron | ⚠️ unbounded (admin-driven) | ⚠️ unbounded | Sidekiq + Pundit |
| WEB3_STRICT_MODE respected (raises на missing Web3 ENV) | ✅ | ✅ | ✅ | ✅ | shared `web3_strict_check!` |

> **PATH 4 (Solana) НЕ викликає `lock_and_mint!`** — Solana — паралельна рейка з прямим SPL Transfer без локування growth_points. growth_points і SCC mint обробляються Path 1, Solana — окрема мікро-винагорода, що не торкається balance/locked_balance. **ОБИДВА Solana-шляхи** мають власну idempotency поза цією таблицею (Wallet-lock не застосовний): **[ARCH.45] batch** (поріг > 0) — durable intent-marker (`:pending`→`:sent`, signature до broadcast) + `reconcile_in_flight` + confirm-gated Kredis-settle; **[ARCH.51] per-event** (поріг 0, default) — sign-first `:pending` intent ДО broadcast + per-telemetry reconcile (`chainlink_request_id` + `unsettled_within`; `:not_found`→`manual_review`) замість колишнього broadcast-ПОТІМ-record double-pay ([`04_02 §10`](04_02_Business_Logic_and_Services)).

> **TokenomicsEvaluatorWorker bypass [S6.12] — фактичний інваріант:** Path 2 НЕ перевіряє `verified_by_iotex?` / `oracle_status_fulfilled?`. Це **навмисно**, але обґрунтування потребує точності:
>
> - `growth_points` зараховуються у `wallet.balance` через `Wallet#credit_telemetry!` (відро ліміту E.64) у `TelemetryUnpackerService.commit_telemetry` **до** проходження пакетом IoTeX/Chainlink. Тобто upstream-перевірка для Path 2 — це **AES-256-CBC decrypt CoAP batch (Gateway key) → AES-128-ECB decrypt per-record (Tree LoRa key) + `valid_sensor_data?`** (per-packet integrity perimeter, post-ARCH.42), а **не** повний oracle pipeline.
> - Path 1 (oracle-driven mint per-telemetry) і Path 2 (hourly tokenomics aggregate) — **окремі шляхи мінтингу для тих самих growth_points**: Path 1 мінтить за конкретним verified `telemetry_log`, Path 2 агрегує накопичений `wallet.balance`. Без розмежування — циклічна залежність "не можна нарахувати tokenomics-bonus, доки oracle не підтвердив сам bonus".
> - **Hadron KYC є справжнім security perimeter Path 2** — `BlockchainMintingService` per-tx SKIP (S2; tx лишається `:pending`) для будь-якого гаманця з `!kyc_approved_for_minting?` незалежно від присутності `telemetry_log`; гейт = статус **бенефіціара** адреси (власний або успадкований від custodial-організації — [KYC.1], Крок E). Це блокує ескалацію fake-`growth_points` (з compromised AES-key) у мінт через non-KYC wallet.
> - Spec coverage: `spec/services/blockchain_minting_service_spec.rb` → context "tokenomics flow without telemetry_log [S6.12]".
> - ⚖️ **Свіжість сигналу дерева НЕ є гейтом ЖОДНОГО шляху, і це ПРИСУД, а не пропуск** (SILENCE-1, 2026-09-04). `TokenomicsEvaluatorWorker.eligible_wallets` фільтрує лише `trees.status: :active`; `Wallet#lock_and_mint!` про `last_seen_at` не питає жодною гілкою; `Tree.silent`/`Tree#fresh_signal?` не читає ЖОДЕН money-path сайт. Підстава — гейт був би **порожній за побудовою**: `lock_and_mint!` блокує `(available/threshold).floor × threshold`, тож після кожного мінту залишок < порогу, а мовчазне дерево нового порогу не набере (воно перестало заробляти). ⛔ Утримувати мінт «про всяк випадок» відкинуто окремо: бали зароблені минулими кадрами, а тиша не є доказом смерті — машина знімає твердження про СИГНАЛ і не про світ за ним. 🔴 **Умова перегляду названа: поява будь-якого механізму, що накопичує хвіст ≥ порогу при мовчазному дереві** — і сьогодні такий існує (KYC-скіп: хвіст росте без стелі, при розблокуванні мінтиться ВЕСЬ, включно з періодом тиші). Тобто ризик несе не тиша, а ПАРА «тиша × заблокований мінт».
> - ⚖️ **ДЗЕРКАЛЬНА половина того самого присуду: тиша не ЗАРОБЛЯЄ — окремого time-weighted нарахування GP за pulse не буде** (SILENCE-1, 2026-09-04; кредит-половину — «неспостережувану тишу не кредитувати» — ратифіковано founder 2026-07-20, і коду вона не додала: присуд зафіксував поведінку, яка вже була). Це **підстава під ⛔ вище** («бали зароблені минулими кадрами»): телеметрія зараховує рівно ОДНИМ продовим викликом — `Wallet#credit_telemetry!` у `TelemetryUnpackerService#commit_telemetry` на ОТРИМАНИЙ кадр, тож нуль кадрів = нуль балів **за побудовою**, а не за політикою (відро ліміту E.64, [`05_03`](05_03_Tokenomics_SCC_and_SFC), наповнюється тишею як ДОЗВІЛ, не як баланс). ⊕ Відмова позитивна, не скупа: pulse засвідчує ІСНУВАННЯ, `m(delta_t)` міряє МЕТАБОЛІЗМ — довга тиша приходить великим `delta_t` і сама себе здешевлює, тож окремий шар рахував би той самий інтервал **удруге, ще й екстраполяцією замість виміру**. ⛔ Не відбудовувати: це заповнення прогалин ВЛАСНОЇ вибірки (контролер вибірки, не значень), тож повернути питання може лише новий ВИМІР, ніколи нова формула. ⚠️ **Межа прайсингу названа, щоб «інтервал уже все оплачує» не читалось сильніше за правду:** шкала `m` вироджується на `DELTA_T_SLOW_S` = 7200 с — далі бали стоять на підлозі `GP_HOMEO_MIN`, тобто дві години тиші й два тижні коштують ОДНАКОВО; вище того wire-`dT` ще й сатурується @0xFFFF (≈18.2 год). Формула, пороги й підлога — [`03_04 §4.3`](03_04_mruby_Lorenz_Attractor) (дім, тут не дублюємо). ⊕ HW.54 Р3 (2026-10-25): «МЕТАБОЛІЗМ» читати «`delta_t` — за задумом перезаряд комірки» ([`01_03 §4`](01_03_EBFC_Enzymatic_Bio_Fuel_Cell)); аргумент «інтервал уже оплачує тишу» стоїть. ⊕ ⚖️ 2026-11-27 — Б4 ([`01_03 §4`](01_03_EBFC_Enzymatic_Bio_Fuel_Cell) ⊕ Б4): на фіксованому каденсі (Б3: енергогейта немає, `delta_t` — період пробудження) підстава «довга тиша приходить великим `delta_t` і сама себе здешевлює» не стоїть — інтервал між кадрами константа, і пропущений кадр — лише пропущені бали; тож «аргумент … стоїть» у ⊕ Р3 для фіксованого каденсу нечинний (текст вище НЕ переписано). Друга підстава («екстраполяцією замість виміру»), сам присуд і ⛔ стоять, і «нуль кадрів = нуль балів за побудовою» — теж.
> - **Залишковий ризик (документований):** компрометація per-device LoRa AES-128 ключа конкретного дерева → fake `growth_points` зараховуються `Wallet#credit_telemetry!` (з 2026-10-06 — лише в межах відра ліміту дерева, E.64) → Path 2 щогодини мінтить SCC якщо wallet KYC-approved. Mitigation track: per-device HKDF key provisioning (FW.1 / SEC.3) + **AES-128-CCM** з 8-byte MIC + Frame Counter (FW.2 post-ARCH.42, P0; у 🚦 Critical Path до польового deploy); відновлення після компрометації ключа дерева дає re-provision у нову епоху ([`03_05 §3.8`](03_05_Hardware_Symmetric_Crypto_and_Security)) — на L0/L1-платі; серійна L2-плата re-provision не приймає, лише заміна. Ратчет FW.17 цього не дає: при витоку поточного ключа він береже минулий трафік, але не майбутній. ⊕ 2026-10-09: до того ж відра веде й безключовий шлях — повтор маяка часу вкорочує `delta_t` чесних кадрів, і CCM його не закриває, бо маяк лишається ECB на KEYB в обох ерах (⚖️ ліки ратифіковано, коду ще немає — [`03_05 §2.4`](03_05_Hardware_Symmetric_Crypto_and_Security), [`00_07`](00_07_Action_Plan_Tracker) SEC.42).

> **Path 3 raises замість silent-skip:** Slashing rollback — фінансово-критична операція. Беззвучне ігнорування призвело б до асиметрії "burn застосовано, mint-rollback пропущено → дисбаланс supply". Тому будь-який guard fail у Path 3 → exception + Sentry.

---

## Схема Полів БД (Proof of Growth State Machine)

```
trees
  └─ peaq_did             :string  UNIQUE    "did:peaq:0x{40hex}"

telemetry_logs  [PARTITION BY RANGE(created_at)]
  ├─ z_value              :decimal           Lorenz Z (BigDecimal 18 precision)
  ├─ growth_points        :integer           [FW.29-PACK] stored 0..62 = wire bits [4:0] (0..31) × 2 backend upscale; CCM — 2 × серверний перерахунок (FW.66 (Б))
  ├─ bio_status           :integer enum      0=homeostasis|1=stress|2=anomaly|3=vm_error
  ├─ verified_by_iotex    :boolean  NOT NULL DEFAULT false
  ├─ zk_proof_ref         :string            "proof_id" або "receipt_id" від W3bstream
  ├─ chainlink_request_id :string  INDEX     TX hash або stub request ID
  └─ oracle_status        :enum(string)  DEFAULT "pending"
                                   pending → dispatched → fulfilled | failed
                                   Rails enum з prefix: oracle_status_pending?, oracle_status_dispatched?, oracle_status_fulfilled?, oracle_status_failed?

Partial indexes (sparse, billions of rows):
  idx_telemetry_logs_oracle_dispatched  WHERE oracle_status = 'dispatched'
  idx_telemetry_logs_oracle_fulfilled   WHERE oracle_status = 'fulfilled'
  idx_telemetry_logs_oracle_failed      WHERE oracle_status = 'failed'
  index_telemetry_logs_on_chainlink_request_id

blockchain_transactions
  ├─ chainlink_request_id :string  INDEX    Audit trail on-chain ↔ off-chain
  └─ zk_proof_ref         :string           Незмінний ZK-доказ у TX записі
```

---

## Змінні Середовища та Credentials

> 🏠 **One-Home — [`06_04 §2.1`](06_04_Secrets_Checklist)** (семантика кожної runtime-змінної й чим коштує її відсутність) + [`06_04 §1`](06_04_Secrets_Checklist) (чек-лист заведення). Поіменного інвентаря тут не ведемо.
>
> ⛔ **Виміряно й відкинуто 2026-09-04 (DOC-T.98) — копія була хибна на ДВОХ осях одразу, і обидві ведуть у той самий бік «є запобіжник, якого нема».**
> (а) Вона іменувала ключі як `credentials.<x>`, тобто подавала vault **живим домом**. Це спростовано [SEC.22 Phase-2, 2026-09-02]: живий шлях кожного рядка є `ENV["X"].presence || credentials.x`, а `credentials.yml.enc` образ узагалі не несе — перелік у [`06_04`](06_04_Secrets_Checklist) є **локальним фолбеком, не продовим домом**.
> (б) Колонка «Обовʼязкова» стверджувала `✅ Так` для peaq/IoTeX, а рядок peaq додавав «raises при відсутності». Після [ARCH.118 · ARCH.119] обидві ноги **activation-gated**: без обох значень не робиться ані enqueue, ані виконання — воркер виходить WARN-ом, `peaq_did` чесно лишається `nil`, `verified_by_iotex` чесно `false`. **Несконфігурована зовнішня нога тут не гард, а вимкнений канал** — і сам цей файл документує гейт IoTeX за 340 рядків вище, тобто копія розходилась із власним доком.
>
> Що лишається несучим ТУТ і живе в кроках конвеєра вище: **[ARCH.47]** `ORACLE_MINTER_PRIVATE_KEY` і `ORACLE_SLASHER_PRIVATE_KEY` мусять резолвитись у РІЗНІ адреси ([E.2] — фізичний розділ blast-radius; мінтер не палить, слешер не емітує).

> **[ARCH.47]** `ORACLE_MINTER_PRIVATE_KEY` і `ORACLE_SLASHER_PRIVATE_KEY` мусять резолвитися в РІЗНІ адреси: однакові ключі дали б їм один Kredis-lock `lock:web3:oracle:<addr>` → mint стопорив би time-sensitive slash (а `LockTimeout` там тихо обриває burn). Під `WEB3_STRICT_MODE` `Security::Web3NetworkGuard` boot-енфорсить розділення + відмовляє значенню під retired-ім'ям `ORACLE_PRIVATE_KEY` (канон розділення ключів — [`00_04 §6`](00_04_Nature_as_a_Service_Contracts); INF.22).

---

## 🔬 SEC.11 — Lorenz Seed Provenance & Dual Computation Integrity

> **Cross-ref:** дизайн і threat model — [`03_06 §3`](03_06_Factory_Flashing_and_Key_Provisioning); сервіс — [`04_02` — SilkenNet::SeedDerivation](04_02_Business_Logic_and_Services#silkennetseedderivation--sec11); poetics — [`03_04 §2.1` , §3 Крок 1](03_04_mruby_Lorenz_Attractor); SEC.11 в трекері — [`00_07` — SEC.11](00_07_Action_Plan_Tracker).

### Чому це частина Proof of Growth, а не суто security task

`Wallet#lock_and_mint!` карбує SCC лише коли `bio_status == homeostasis` витримує ZK-верифікацію та oracle-консенсус. До SEC.11 атакер з знанням open-source формули Лоренца та публічного DID (їде відкритим текстом у `[DID:4]` префіксі LoRa-пакета) міг **підрахувати очікуваний Z для будь-якого дерева** і підробити телеметрію з валідним `status_byte`. `check_z_divergence!` мовчав, бо порівнював категорії (homeostasis/stress/anomaly), не саму величину Z — Float vs BigDecimal drift після 250 ітерацій Ейлера робив числове порівняння неможливим. Identifier-as-key антипатерн.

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

🔭 **Друга вісь, дорожча за першу й окрема від неї: хто може КАНАЛ ВІДІБРАТИ.** Контроль вибірки питає «що свідок побачить»; ця вісь питає «чи свідок узагалі лишиться нашим». Виміряний інстанс: пряме супутникове джерело, яким заміщають зрізаного посередника, є службою **одного іноземного уряду** — тобто каналом, який можна відібрати рішенням, що від нас не залежить. ⚠️ Посередник цю ставку **номінально** хеджував багатоджерельністю — номінально, бо ми того хеджу не тримали жодного дня, отже НЕ втрачаємо його, а лише перестаємо вдавати, що він є. 🔑 **Наслідок для форми майбутньої задачі, і він не «свап постачальника»:** за цим же ARCH.111 незалежність не є КРАЩИМ оракулом — вона є множиною, якої ніхто не добирає, тож пряме джерело є **ПЕРШИМ свідком набору**, а не заміною одного посередника іншим. Один птах, порахований двічі, лишається одним птахом. Стан роботи → [`00_07`](00_07_Action_Plan_Tracker) `S3.2`.

| Оракул / агрегат | Хто обирає вибірку | Що саме обирається | Стеля оголошена? |
|---|---|---|---|
| **dClimate / FIRMS** (`Dclimate::VerificationService`) — ⚫ **канал НЕ підключений з 2026-09-05** (вендора зрізано ⚖️; рядок лишається, бо питання про вибірку переживе зміну джерела) | **ми** | точка (`EwsAlert#coordinates`) + вікно `FIRMS_WINDOW_DAYS` довкола `alert.created_at.to_date`. Отже **хто керує моментом алерту, керує сценою**: дата деривується з того, коли МИ помітили, не коли ГОРІЛО | ✅ константа з підставою + пін на обидві межі вікна |
| **Субграф TheGraph** (`subgraph/subgraph.yaml`) | **ми** | `eventHandlers` — предмет індексу є **емісія і спалення** (`CarbonMinted`/`TokenSlashed`/`ForestMinted`/`GovernanceSlashed`) **плюс РІВНО ОДИН виняток — `ProtocolParameters.ParameterUpdated`**, і критерій його входу названий: без історії ставки поле `ProtocolFinancials.totalMintedTax`, яке індекс УЖЕ публікує, зовнішньо неперевірне. Поза вибіркою СВІДОМО: `StateRootStored`, успадковані `RoleGranted`/`RoleRevoked`, `Paused`/`Unpaused`, увесь Timelock і Governor — вони публічні on-chain і читаються будь-яким експлорером без нашої участі, тож їх невключення є чесною **межею предмета**, не приховуванням. ⚠️ Отже «закон, за яким видали гроші», видно рівно в тій частині, що годує вже опубліковане число, і не видно в решті — реєстр стоячих повноважень має власний дім [`ARCH.112`](00_07_Action_Plan_Tracker) | ✅ шапка самого `subgraph.yaml` — оголошена межа + ⛔-критерій розширення («без якого ВЖЕ ОПУБЛІКОВАНОГО числа читач не може обійтись»); ⚠️ компілятор у CI = `OPS.34` |
| **Денний зріз здоров'я** (`InsightGeneratorService`) | **ми** | UTC-доба `AiInsight.reporting_date` + популяція = кластери з ≥1 `TelemetryLog` у вікні (`prefetch_cluster_baselines`) | ✅ ARCH.84 (мовчазне дерево/кластер дістає ЯВНИЙ `nil`, а не пропуск) + ARCH.100 (One-Home дати) |
| **Знаменник частки шкоди** (`DailyHealthRouter#witnessing_trees`) | **ми** | свідки доби ⊥ усі `active`. ✅ Інстанс, що **купив цей клас** — мовчання рахувалось свідченням про виживання | ✅ [`05_05 §7`](05_05_Slashing_and_Risk_Policy) |
| **Стан пулу / податковий предикат** (`Web3::Erc20Reader`) | **ми** | МОМЕНТ семплювання балансу скарбниці: значення кешоване вікном, тож предикат `taxing?` судить не «зараз», а «коли впало перше читання у вікні» | ✅ тут; одну правду на диспатч тримає memo `taxing?` ([`05_03 §Dynamic Tax`](05_03_Tokenomics_SCC_and_SFC)) |
| **Детектор обсягу мінту** (`Treasury::MonitorService`) | **ми** | ширина ковзного вікна `MINT_VOLUME_WINDOW`. ⚠️ Отже детектор відповідає на «чи була ГОДИНА з обсягом понад стелю», ніколи на «скільки СУМАРНО»: рівномірна над-емісія трохи нижче стелі невиразна для нього **назавжди**, хоч би якою була сума | ✅ тут (дві сусідні стелі — prune-межа й самореферентність вікна — оголошені в коді) |
| **MRV-бандл** (`Mrv::LineageReportService`) | **ми** | `from`/`to` викликача + набір кластерів організації (ПОТОЧНА приналежність) + якорі (тижні), чиє вікно перетинає період, + мітка кластера кожного вікна (у корінь не хешується). ⚠️ У межах поданого вікна видавець кадру НЕПОМІТНО не викине: викинутий кадр робить вікно `subroot_diverged` — лічба, не відмова, і ту саму розбіжність дають ретеншн, переїзд чи знищення дерева [DOC-T.131] | ✅ `VERIFICATION_INSTRUCTIONS` називає issuer-asserted половину поіменно |
| **Архів-бандл** (`TelemetryArchiveBatchWorker`) | **ми** | множина tx диспатчу (N:1 — вікна незамінчених tx присутні легально) | ✅ `VERIFICATION_INSTRUCTIONS` |
| **IoTeX / W3bstream** | — | вибірки немає: предмет — один лог, множини не обирає ніхто | н/д (латентний тракт) |
| **Chainlink** | — | dispatch = локальний маркер [ARCH.53], callback не підключений | н/д (латентний тракт) |

🔑 **Як читати колонку «стеля»:** ✅ означає, що вибір **оголошений** — у константі з підставою, в `VERIFICATION_INSTRUCTIONS` або в цьому рядку, — а не що він правильний. Оголошення — це все, що можна зробити машинно; **винесення вибору з-під власного контролю є присудом**, і два перші ратифіковано 2026-08-27 (`ARCH.111` §🗄️): вікно FIRMS лишається нашим, але їде В ЗАПИСІ (`dclimate_ref` несе останнім сегментом те саме вікно, яким питали), а набір `eventHandlers` винесено з-під дискреції й звужено до арифметично необхідного. ⛔ **Найспокусливіша хибна відповідь названа там же: другий оракул із ТИМ САМИМ контролером вибірки незалежності не додає** — він рахує одного птаха двічі. Нові рядки цієї таблиці судяться тим самим критерієм.

---

## 🕸️ Subgraph — зовнішня читацька поверхня [дім: OPS.36]

> ⚖️ **Оголошений ДІМ субграфної поверхні (founder 2026-08-30): ЦЯ секція, не власна сторінка** — попит на окремий док не виміряний, а субграф і є зовнішнім читачем саме цього пайплайна, тож його контракт живе поруч із трактом, який він індексує. Розкидане доти по [`05_01`](05_01_Multichain_Architecture) / [`05_03`](05_03_Tokenomics_SCC_and_SFC) / [`05_04`](05_04_Ethereum_L1_State_Anchor) / [`06_07`](06_07_CICD_and_Runbook_Index) / [`06_08`](06_08_Resilience_and_Failover_Policy) зводиться сюди вказівниками; факти, що належать СУСІДНІМ домам, лишаються там: природа мінта й префікси ідентифікатора (секція «Префікси» у [`05_03`](05_03_Tokenomics_SCC_and_SFC) — токеноміка; субграф — споживач) · CI-воркфлоу `CI · Subgraph` — [`06_07 §1`](06_07_CICD_and_Runbook_Index) · межі індексу, чотири тиші і `prune`-присуд — шапка самого `subgraph/subgraph.yaml` (носій у місці дії).

🔇 **Читач власного мовчання: субграф його НЕ МАЄ ЗА ПОБУДОВОЮ, і лік тут — ОГОЛОШЕННЯ, а не новий механізм** (⚖️ founder 2026-08-30). Платформа скрізь читає тишу як відсутність, ніколи як здоровʼя — `Tree.silent` / `Tree#fresh_signal?` є буквальним носієм тієї осі ([`00_01 §1.1`](00_01_Vision_Mission_and_Roadmap); шевченкове «на всіх язиках все молчить, **бо благоденствує**» і є її іменем). Але субграфний аналог механізму **структурно неможливий**: пульс мусив би приходити з мережі, у якій субграф не індексує нічого. Тому чотири тиші оголошено текстом у шапці `subgraph/subgraph.yaml` (блок 🔇) — порожній індекс до деплою (закривається сама) · `StateRootStored` (структурна назавжди — якір в ІНШІЙ мережі) · порожній `ParameterChangeEvent` ≠ нульова ставка (genesis-ера = off-chain дефолт) · відсутність TAX-рядка ≠ звільнення (вісім untaxed-каналів ⊥ пул ⊥ fail-open ⊥ дефект — **чотири причини, один вигляд**). 🔑 Портативне звідси: коли поверхня не може мати вимірювача власної тиші, чесним ліком є названий перелік того, що її мовчання НЕ означає — інакше зовнішній читач (ESG-покупець, ISO/Verra-аудитор) прочитає порожнечу як твердження.

### Subgraph vs Контракт — Повна Матриця

| Event у subgraph.yaml | Подія у контракті | Статус |
|---|---|---|
| `CarbonMinted(indexed address,uint256,indexed bytes32,string,indexed bytes32)` | `CarbonMinted` | ✅ `treeDidHash` + `archiveRoot` (обидва bytes32, обидва indexed) |
| `TokenSlashed(indexed address,uint256,bytes32)` | `TokenSlashed` | ✅ Синхронізовано (contextHash — CONTRACT.1) |
| `ForestMinted(indexed address,uint256,indexed bytes32,string,indexed bytes32)` | `ForestMinted` (SFC) | ✅ Handler додано (S3.5) |
| `GovernanceSlashed(indexed address,uint256,bytes32)` | `GovernanceSlashed` (SFC) | ✅ Handler додано (S3.5; contextHash — CONTRACT.1) |

> ✅ SFC data source в `subgraph.yaml` стоїть на живій Amoy-адресі з 2026-09-01 (`startBlock` = блок деплою; нульова адреса = fail у `CI · Subgraph` з 2026-09-03). Mainnet-cutover — [`00_07`](00_07_Action_Plan_Tracker) DEPLOY-1 Фаза 2 (ex-S3.5): `network: polygon` + адреси Фази 2 + `graph deploy` у Studio.

🛡️ **Арність цих сигнатур гейтована** — `ruby scripts/solidity_signature_arity_check.rb` (HARD, `docs.yml`) звіряє КОЖЕН переказ параметричного списку в `docs/**` проти декларації в `contracts/*.sol`. ⛔ Стеля оголошена: гейт судить **лише кількість параметрів** — типи, порядок, імена й `indexed` лишаються на очах ревʼюера. Заведено [DOC-T.89] після того, як `archiveRoot` (E.60 Фаза 1б) прожив у контрактах і `subgraph.yaml`, а канон тримав чотирипараметричну форму у **двадцяти** місцях і ставив ✅ у цій самій матриці навпроти сигнатури, якої не вживає жоден бік — таблиця, що засвідчує згоду двох артефактів, є найвищим за довірою і найнижчим за доказовістю жанром канону (guard-craft #97), тож кожен її ✅ тримається гейтом, не собою.

---

## 📌 Статус пайплайну

> **One-Home:** відкриті блокери живуть у [`00_07`](00_07_Action_Plan_Tracker), не в каноні (00_06 §1). Для цього пайплайну:
> - **SEC.9** — master seed key може ще містити FIPS-197 тест-вектор → crypto-random перед польовим деплоєм ([`00_07`](00_07_Action_Plan_Tracker)).

**Закриті** (design-rationale у канон-домах + git-історії):
- AES-ключ hardcoded у прошивках → ✅ **FW.1** (per-device HKDF-LoRa-ключ у Protected Flash — [`03_05 §3.1`](03_05_Hardware_Symmetric_Crypto_and_Security); SEC.9 — залишковий хвіст вище).
- Lorenz Float↔BigDecimal divergence + DID-as-seed антипатерн → ✅ **FW.7** (Float-as-numeric-mirror) + **SEC.11** (K_seed-derived cold start) — дизайн у секції «SEC.11» вище.
- `CRITICAL_Z_MIN/MAX` firmware-hardcoded vs server per-species (невідповідність `bio_status`/`growth_points` firmware↔backend для не-сосни) → ⚫ **FW.8** — поглинуто гілкою (Б) 2026-10-06 ([`00_07`](00_07_Action_Plan_Tracker) FW.66): пороги переїжджають на сервер, де їх судитимуть прямі сигнали (нога E.64); пристроєву машинерію (видачу смуги, firmware-парсер, Flash-KV) знято 2026-10-10, пункт — у §🗄️. OTA-дизайн — ⚫-нота «FW.8 — per-species пороги Лоренца на пристрої» вище (історія).

**Висновок:** пайплайн повністю реалізовано та покрито RSpec; backend-шар готовий до Mainnet, залишкові блокери — firmware-bench (SEC.9), трекаються в [`00_07`](00_07_Action_Plan_Tracker).
