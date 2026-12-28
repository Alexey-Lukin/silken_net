# 03_01: Життєвий Цикл Прошивки та DMA (Фази 0–5, Watchdog, STOP2)

## 🎯 Мета

Зафіксувати детермінований життєвий цикл (Main Loop) вузлів **Soldier** (датчик дерева) та **Queen** (шлюз-агрегатор), переходи між станами сну та апаратні переривання (ISR) мікроконтролера родини STM32WLE5 (плата вузла — `CC`, стенд — `JC`, §1.1; Королева — `JC`, [`02_05`](02_05_Queen_Hardware_and_Starlink)). Заводська прошивка й ключі — [`03_06`](03_06_Factory_Flashing_and_Key_Provisioning); доставка OTA — [`03_02 §5`](03_02_Queen_Gateway_Firmware), печатка OTA — [`03_06 §4`](03_06_Factory_Flashing_and_Key_Provisioning).

---

## ✅ Статус

- 🧭 **Пілотові — логеру без радіо — з цієї сторінки потрібні лише §12.4 (образ, журнал, цикл) і пін-мапа LoRa-E5 mini в «Інструментарії Розробки».** Решта описує радіо-вузол: в образах пілота радіо — заглушка, а образ зі справжнім драйвером (`soldier_lora_e5_radio`) — лише для дня першого кадру, на плату «2 — друга» (RUNBOOK 2.1a); на дерево він не їде (§12.4). ⚠️ `soldier_lora_e5` без циклу запису журналу не веде: на дерево їде образ із циклом — до фліпу `FW70_LOGGER_CYCLE_ENABLED` це `soldier_lora_e5_cycle` (`firmware/scripts/bench/RUNBOOK.md` §6, «Який образ»).
- **Поточний TRL:** TRL 4 (⚖️ founder 2026-11-03, 6→4 — [`00_03 §1`](00_03_TRL_Matrix_HIL_and_Beyond)) — логіку Soldier+Queen реалізовано й перевірено host-тестами (`make -C firmware/test`); тіла board-freeze плати вузла (`MX_*`, RTC, `Standby_Load_Pulls`) порожні до `.ioc`, а WUT цикл Солдата ще не армить (FW.46 · FW.49 · SEC.15), а на кремнії прошивка ще не працювала. Відкриті обмеження (чому не вище): silicon-bench UART/CoAP (`FW.3`, AT/DMA закрито host-рівнем), key-rotation активація (`FW.17`, gated FW.2 CCM), RDP-2 (`SEC.2`) — реєстр у [`00_07 §03a`](00_07_Action_Plan_Tracker)

---

## 🔗 Cross-references

| Ресурс | Опис |
|--------|------|
| `firmware/soldier/main.c` · `firmware/queen/main.c` · `firmware/bio_contracts/bio_contract.rb` | Джерела: C-код Soldier/Queen + mruby bio-contract |
| `firmware/test/` | Host-based x86 тести (`make -C firmware/test`) |
| [`03_02` — Queen Gateway Firmware](03_02_Queen_Gateway_Firmware) | Queen: LoRa RX, CIFO, SIM7070G modem |
| [`03_03` — TinyML Acoustic Inference](03_03_TinyML_Acoustic_Inference) | TinyML класифікатор звуку — паркований з HW.30: актив без call-site на Солдаті |
| [`03_04` — mruby Lorenz Attractor](03_04_mruby_Lorenz_Attractor) | Математика Атрактора Лоренца |
| [`03_05` — Hardware Symmetric Crypto and Security](03_05_Hardware_Symmetric_Crypto_and_Security) | Шифрування, ключі, RDP |
| [`02_03` — BQ25570 MPPT Nano Power](02_03_BQ25570_MPPT_Nano_Power) | Струми сну й радіо, ціна циклу (§9.4 · §9.6), ⚖️ режим сну (§9.8); гейт `VBAT_OK` (§7) спить із гібридом |
| [`00_07` — Action Plan Tracker](00_07_Action_Plan_Tracker) | **Відкриті блокери модуля 03** (SSOT): `FW.3` silicon-bench, `FW.17` key-rotation активація, `SEC.2` RDP-2, `SEC.3` factory |

---

## 📑 Зміст

<!-- TOC:AUTO:START -->
- [Інструментарій Розробки](#-інструментарій-розробки)
- [1. Soldier — Архітектура Вузла-Датчика](#-1-soldier--архітектура-вузла-датчика)
- [2. Soldier RTC Backup Register Map (DR0..DR19) — Canonical SSOT](#-2-soldier-rtc-backup-register-map-dr0dr19--canonical-ssot-doc3)
- [3. Soldier RAM Budget (~2 KB з 64 KB SRAM)](#-3-soldier-ram-budget-2-kb-з-64-kb-sram)
- [4. Queen — Архітектура Шлюзу-Агрегатора](#-4-queen--архітектура-шлюзу-агрегатора)
- [5. Queen RAM Budget](#-5-queen-ram-budget)
- [6. ISR Map (Апаратні Рефлекси)](#-6-isr-map-апаратні-рефлекси)
- [7. DID Derivation (Ім'я з кремнію)](#-7-did-derivation-імя-з-кремнію)
- [8. Binary Packet Format (Зовнішній фрейм, 21 байт)](#-8-binary-packet-format-зовнішній-фрейм-21-байт)
- [9. Encryption Architecture](#-9-encryption-architecture)
- [10. Покриття Host-Based Тестами](#-10-покриття-host-based-тестами)
- [11. Bio-Contract Specification](#-11-bio-contract-specification-firmwarebio_contractsbio_contractrb)
- [12. Тестова Інфраструктура](#-12-тестова-інфраструктура-firmwaretest)
- [13. EMA (Exponential Moving Average) на Soldier — FW.21](#-13-ema-exponential-moving-average-на-soldier--fw21-)
<!-- TOC:AUTO:END -->

---

## 🛠️ Інструментарій Розробки

### STM32CubeIDE

| Аспект | Деталі |
|--------|--------|
| **Призначення** | Повноцінна C/C++ IDE для STM32WLE5xx (ARM Cortex-M4 + радіо SX126x на кристалі) |
| **Включає** | STM32CubeMX — графічний конфігуратор GPIO, тактових дерев, периферії |
| **Порт** | Налаштування GPIO pinout (PA9/PA10 UART, ADC, DMA USART1-RX Королеви, RNG, CRYP) до отримання плат |
| **Clock Tree** | Конфігурація HSE/LSE для ultra-low-power сну (ціль — Standby з RTC на LSE low drive, ≈ 300 nA — [`02_03 §9.6`](02_03_BQ25570_MPPT_Nano_Power), ⚖️ 2026-10-05 — §1.10; до фліпу FW.54 baseline: STOP2, 1.07 µA за паспортом) |
| **HAL drivers** | Auto-генерація ініціалізаційного коду для I2C/SPI/ADC/UART/RTC/CRYP |
| **Debugger** | Інтеграція з STLINK-V3MINIE: breakpoints, live variable watch, SWO trace |
| **Збірка** | GCC ARM Embedded toolchain (вбудований у CubeIDE); той самий компілятор що й для host-тестів |

**Що можна зробити до отримання фізичних плат:**
1. Налаштувати повний Pinout у STM32CubeMX для обох прошивок (Soldier та Queen)
2. Сконфігурувати Clock Tree Солдата: MSI 48 MHz, як в образі mini (такт ядра плати вузла ще не обрано — «Крок 3: Clock Configuration» нижче), і LSE 32.768 kHz для RTC
3. Підготувати HAL-ініціалізацію для всіх периферій (ADC, DMA USART1-RX Королеви, IWDG, RNG, CRYP, SUBGHZ)
4. Запустити host-based тести (make -C firmware/test) без будь-якого ARM toolchain
5. Прогнати QEMU-паритет ARM-коду ([`03_01 §12.7`](03_01_Firmware_Lifecycle_and_DMA), клас B — [`00_03 §3.5`](00_03_TRL_Matrix_HIL_and_Beyond)); ⛔ Wokwi сюди не годиться — STM32WL у ньому немає ([`02_01 §7`](02_01_Hardware_Architecture_and_BOM))

### Конфігурація Pinout STM32CubeMX (5 Каналів Сенсора + SWD)

#### Канальна Карта (Channel Map)

| # | Назва Каналу | Периферія CubeMX | Шлях у CubeMX | Налаштування |
|---|---|---|---|---|
| SWD | Програматор (Оптичний Нерв) | SYS | `System Core → SYS → Debug` | **Serial Wire** (PA13=SWDIO, PA14=SWCLK → зелені) |
| 1 | Delta T (Алгоритм Часу) | RTC | `Timers → RTC` | **Activate Clock Source** + **WakeUp** (STOP2 wake) |
| 2 | Температура Кристала | ADC | `Analog → ADC` | **Temperature Sensor Channel** ✓ |
| 3 | ⛔ *знято* — п'єзодиск зрізано з Солдата ([`00_07`](00_07_Action_Plan_Tracker) HW.30, 2026-09-29) | — | — | PA0 / EXTI0 не конфігуруються; решта каналів тримає свої номери |
| 4 | Глибина Резервуара (Vcap) | ADC | `Analog → ADC` | **Vrefint Channel** ✓ (одночасно з каналом 2; FW.50: конвертується у чесні мВ VDDA = проксі заряду; реальний Vcap — окремий канал+дільник, §1.4 [⊕ 2026-11-27: дільник знято — §1.4 ⊕]) |
| 5 | RSSI Біомаса / Фенологія | — | *Без конфігурації на вузлі* | Zero-Energy: вимірюється Queen на стороні Gateway |
| 6 | Квантовий Шум (TRNG seed) | RNG | `Security → RNG` або `Computing → RNG` | **Activated** ✓ |

> **Канал 5 (RSSI):** 868 МГц LoRa-хвилі поглинаються водою в листі. Чи видно листяний покрив у RSSI — гіпотеза: ні польового виміру, ні коду, що рахував би з нього фенологію, немає; бекенд лише зберігає `rssi` кадру. Значення RSSI автоматично фіксується SX1262 при кожному RX-пакеті.

#### Пін-бюджет STM32WLE5CC (UFQFPN48) — звірено з DS13105 Rev 12, табл. 20 (2026-09-25)

Плата вузла несе 48-пінний корпус, а не UFBGA73 модуля, тож частини GPIO просто немає. **Є:** PA0–PA15 · PB0 (він же `VDD_TCXO` — живлення TCXO) · PB2–PB8 · PB12 · PC13 · PC14/PC15 (LSE) · PH3-BOOT0. **Немає:** PB1 · PB9–PB11 · PB13–PB15 · PC0–PC6. ⛔ **PC13 не розводити й не перемикати — ні виходом, ні входом:** у корпусі UFQFPN це може збити частоту LSE, і ліку немає — «Avoid toggling PC13 when LSE is used on UFQFPN packages» (ES0500 Rev 6 §2.2.24, ревізії Z і Y; errata самого WLE5, ES0506 Rev 5, про це мовчить, а що кристал той самий, каже PCN ST MDG/21/12623). Разом із піном відпадають `TAMP_IN1` · `RTC_OUT1` · `RTC_TS` · `WKUP2`; запасний WKUP, крім PA0, — PB3.

| Функція | Пін | У QFN48 |
|---|---|---|
| SWD | PA13 / PA14 | ✅ |
| *резерв — лишити незайнятим (⚖️ 2026-11-01, [`02_01 §6`](02_01_Hardware_Architecture_and_BOM); задум — подієвий WKUP-вхід); ⛔ не розводити під інше без ⚖️ — і `SW_CTRL3` ключа RF, який зразок ST кладе саме сюди, перенести (пʼєзо зрізано — [`00_07`](00_07_Action_Plan_Tracker) HW.30)* | PA0 (WKUP1) | ✅ |
| I²C1 — BME280 + SE05x ([`03_05`](03_05_Hardware_Symmetric_Crypto_and_Security); ⊕ ⚖️ 2026-12-09: сімейство SE не обрано, SE05x — кандидат, [`03_05 §3.7`](03_05_Hardware_Symmetric_Crypto_and_Security) ⊕) | PB6 (SCL) / PB7 (SDA) | ✅ |
| Консоль (FT232RL) | PA2 / PA3 — USART2 або LPUART1 (USART1 на PB6/PB7 зайнятий I²C) | ✅ |
| TCXO · LSE | PB0-VDD_TCXO · PC14/PC15 | ✅ |
| АЦП-входи | PB2 (IN4) · PB3 (IN2) · PB4 (IN3) · PA10 (IN6) · PA11 (IN7) · PA12 (IN8) · PA15 (IN11); PA13/PA14 теж АЦП, але зайняті SWD | ✅ сім вільних |
| RF-ключ поз. 19 `BGS12WN6` — CTRL + VDD-гейт (⚖️ founder 2026-09-30, [`02_01 §3.1`](02_01_Hardware_Architecture_and_BOM)) | 2 × GPIO з вільних PA/PB — призначає розкладка ([`00_07`](00_07_Action_Plan_Tracker) HW.9) | ✅ |
| `V_OC` EBFC (напрям ⚖️ founder 2026-09-10; фізика — гіпотеза до стенда, [`02_03 §12.4.2`](02_03_BQ25570_MPPT_Nano_Power)) ⛔ **2026-11-24 — не призначати: предмет знято** — VOC-діагностику комірки за П1 не будуємо, підсилювального харвестера за Б3 немає (гібрид із PV — 🌿), обидва — [`01_03 §4`](01_03_Node_Rulings); [`00_07`](00_07_Action_Plan_Tracker) HW.19 — в архіві; звільнений АЦП-вхід — вхід розводки HW.9, а кандидат на нього — потенціометричний дендрометр пілота (прочитання машини, не присуд; нога «склад пілота» HW.54) [⊕ 2026-11-25: потенціометр ратифіковано для логера на mini, не для плати вузла — основна лінія продукту TMAG3001A1 (I²C), [`01_03 §4`](01_03_Node_Rulings) ⊕ «П3 — склад пілота»]; решта рядка — стан до присудів | 1 АЦП-вхід із семи вільних, `VIN_DC` напряму (дільник 1:1), довгий sample-time — призначає розкладка ([`00_07`](00_07_Action_Plan_Tracker) HW.9; HAL — FW.46) | ✅ |
| Vcap-sense ⛔ **2026-11-27 — предмет знято** («Архів + поділ», §1.4 ⊕; застереження про `ON` нижче лишається чинним для поз. 21) (⚖️ делеговано 2026-09-27, [`02_01 §7.1`](02_01_Hardware_Architecture_and_BOM), тіло — тег `pre-02_01-cut-2026-12-24`; [`00_07`](00_07_Action_Plan_Tracker) FW.50) | 1 АЦП-вхід + 1 GPIO гейта TPS22860 (поз. 23) — призначає розкладка ([`00_07`](00_07_Action_Plan_Tracker) HW.9); ⊕ `ON` обох TPS22860 (поз. 21 і 23) — не на JTAG-піні PA15 · PB3 · PB4: HAL віддає їх після reset НЕ плаваючими, тож pull-down `ON` ([`02_01 §3.1`](02_01_Hardware_Architecture_and_BOM), ⚖️ 2026-11-08) там нічого не гарантує (застосування машини) [⊕ 2026-12-24: PA15 і PB4 після reset мають внутрішній pull-up, а PB3 — Hi-Z без підтяжки (RM0461 Rev 11 §8.3.1), тож для нього заборона із запасом] | ✅ |

⚠️ **Акустичних пінів на Солдаті немає** ([`00_07`](00_07_Action_Plan_Tracker) HW.30, 2026-09-29): ні EXTI-пробудження від пʼєзо на PA0, ні аудіо-входу АЦП — сім АЦП-входів вище вільні для розкладки, а PA0 — резерв під подієвий WKUP-вхід (⚖️ 2026-11-01, [`02_01 §6`](02_01_Hardware_Architecture_and_BOM)) ([`00_07`](00_07_Action_Plan_Tracker) HW.9). ⚠️ Керування RF-ключем фронтенду — два звичайні GPIO (`BGS12WN6`, ⚖️ 2026-09-30: CTRL — 0 → RF1, 1 → RF2; VDD-гейт — ключ живиться лише на час TX/RX, бо при поданому VDD тягне 63 мкА typ, а встановлення після подачі — 5–15 мкс, [`rf_switch_shortlist`](protocols/hardware/rf_switch_shortlist.md) §3); референс-плати ST на UFBGA73 можуть тримати його на PC-пінах, яких QFN48 не має, тож при перенесенні референс-розкладки ці піни перепризначаються ([`00_07`](00_07_Action_Plan_Tracker) HW.9). `.ioc` плати вузла ([`00_07`](00_07_Action_Plan_Tracker) FW.46) — на `STM32WLE5CC`.

#### Покрокова Конфігурація у STM32CubeIDE

**Крок 1: Створення проєкту**
1. `File → New → STM32 Project`
2. Part Number: `STM32WLE5CC` (плата вузла) — або `STM32WLE5JC` для стенду на LoRa-E5 mini → вибрати чип → Next
3. Назва: `snet_core`, мова: **C**, тип: **STM32Cube** → Finish

**Крок 2: Pinout & Configuration**

```
SWD Debugger:  System Core → SYS → Debug = "Serial Wire"
               PA13 (SWDIO) та PA14 (SWCLK) стануть зеленими

ADC Канали:    Analog → ADC
               ☑ Temperature Sensor Channel  (Канал 2: внутр. температура)
               ☑ Vrefint Channel             (Канал 4: внутр. опора → VDDA, FW.50)

RNG:           Security → RNG → ☑ Activated  (Канал 6: квантовий шум)

SUBGHZ (LoRa): Connectivity → SUBGHZ → ☑ Activated  (внутрішня шина LoRa SX1262)

RTC (Delta T): Timers → RTC
               ☑ Activate Clock Source
               ☑ WakeUp  (дозволяє STOP2 + RTC wake-up на мікроамперах)
```

**Крок 3: Clock Configuration**
- Вкладка **Clock Configuration** → переконатися що джерело **MSI** (Multispeed Internal RC Oscillator)
- Цільова частота: **48 MHz** (`RCC_MSIRANGE_11`, `FLASH_LATENCY_2`; від того самого MSI тактується RNG) — як в образі mini, `SystemClock_Config` у `firmware/hal_glue/boards/lora_e5/soldier_lora_e5.c`; такт ядра плати вузла ще не обрано ([`02_03 §9.4`](02_03_BQ25570_MPPT_Nano_Power))
- Кнопка **Resolve Clock Issues** якщо з'явиться попередження

**Крок 4: Генерація коду (Кенозис)**
- `Ctrl+S` → "Do you want to generate code?" → **Yes**
- Генерується `Core/Src/main.c` з HAL-ініціалізацією (~3000 рядків)

#### USER CODE Zones — Дисципліна Розробки

```c
/* USER CODE BEGIN 2 */
// Ваша логіка ініціалізації: ДІД-генерація, mruby VM init, завантаження ключів
/* USER CODE END 2 */

/* USER CODE BEGIN 3 */
// Головний цикл: sense → pack → lorenz → encrypt → TX → STOP2
/* USER CODE END 3 */
```

> ⚠️ **Критично:** Код поза `USER CODE BEGIN/END` зонами буде **стертий** при наступній регенерації конфігурації CubeMX. Уся наша логіка обох `main.c` стоїть у мітках, і стереже це ціль `soldier` (`firmware/test/Makefile`): поза ними — лише рядки, які генератор відтворить сам, а мітка парна й відома йому. Половина втрати була б тиха: зниклу константу скаже збірка, а зниклий виклик — лише попередження «defined but not used».
> - Рукописний старт — у мітці `2`, після згенерованих `MX_*_Init()`: першим `Silken_Rtc_Resync()`, далі датчики, канарка, POST, логер, ключі й `MX_CRYP_Init()` за ними. У Королеви канарка стоїть у `SysInit`, до вух модема.
> - Тіла `MX_CRYP_Init()` обох вузлів і `MX_IWDG_Init()` Королеви наші, у мітці `4`, тож генерацію цих функцій у `.ioc` треба вимкнути: згенероване поруч — подвійна дефініція, тобто помилка збірки. Вимкнена функція може не лишити від генератора ні прототипу, ні виклику, ні дескриптора, тому все це теж стоїть у мітках (`PFP` · `2` · `PV`), і виклик `MX_CRYP_Init()` іде там за ключами (гоча `firmware` #3).

### Host-Based Тести (без CubeIDE, без плат)

```bash
# Запуск усіх host-based тестів на x86 (не потрібен ARM toolchain)
make -C firmware/test

# Тільки Soldier:
make -C firmware/test soldier

# Тільки Queen:
make -C firmware/test queen
```

Компілятор: `gcc` (системний x86). Тести покривають: CIFO, AES, Lorenz, OTA, Mesh, CRC32, DID-генерацію.

### Фізичне Підключення Апаратного Відладчика (STLINK-V3MINIE + FT232RL)

#### Фаза 0: Заземлення (The Shield — Спільна Земля)

**Правило спільної землі:** Перед підключенням будь-яких інформаційних каналів — всі GND на одній шині.

```
ST-LINK GND  ──────┐
FT232RL GND  ──────┼──── Синя лінія Breadboard (─ GND)
LoRa-E5 GND  ──────┘
Живлення GND ──────┘
```

#### Канал 1: STLINK-V3MINIE (SWD — Завантаження Коду)

| ST-LINK пін | LoRa-E5 mini пін | Призначення |
|---|---|---|
| **SWCLK** | **CLK** | Тактовий сигнал SWD (синхронізація) |
| **SWDIO** | **DIO** | Двонаправлений канал даних (код/регістри) |
| **NRST** | **RST** | Апаратний скид — **обовʼязковий** на фабричному джизі: кожен рядок конвеєра й стендових скриптів підключається під скидом (`mode=UR`), а ST вимагає NRST, підʼєднаний до MCU, для апаратного скиду ([`03_06 §2`](03_06_Factory_Flashing_and_Key_Provisioning), STEP 2 d) |
| **T_VCC** | **3V3** | Референсна напруга (ST-LINK не живить плату, лише "чує" рівень) |

> ⚠️ **T_VCC ≠ живлення:** ST-LINK через T_VCC тільки перевіряє рівень логіки. Плата LoRa-E5 має власне живлення — Type-C під час прошивки, далі «+»/«−» ([`02_04 §3.3`](02_04_Bench_Build_Guide)). Дріт T_VCC (на розводці — «Vref») → 3V3 обовʼязковий: це вхід, яким зонд лише міряє напругу плати; виводу живлення в STLINK-V3MINIE немає (UM2910, розділ 1). Без цього дроту CLI покаже `Voltage : 0.00V`.
>
> 🔌 **Як дроти дістаються гребінки mini: у STLINK-V3MINIE гребінки 2.54 мм немає.** На зонді — роз'єм STDC14 (2 × 7, крок 1.27 мм, Samtec FTSH-107; первинка ST UM2910, розділ 6.3) і пади під card-edge 2.0 мм, а в комплекті — плата зонда й плоский кабель STDC14–STDC14 (UM2910, розділи 2, 4 і 5.3). **Шлях стенда:** рідний плоский кабель зонда (14 на 14) → розводка Adafruit 2743, на якій тонкими кусачками зрізано обидві КОРОТКІ стінки чорного роз'єму (довгі, з вирізом, лишити: вони тримають центр, і з кожного краю колодки звисає порожня пара гнізд) → дроти до пінів таблиці вище. **Перевірка, USB усюди вийнято:** пищалка між двома отворами «GND» розводки пищить — кабель стоїть правильно з обох кінців (це піни 5 і 7 зонда, на самій розводці ці отвори не з'єднані); мовчить — зсув чи перевернуто. Піни STDC14 (UM2910, табл. 4): 3 — T_VCC · 4 — SWDIO · 5 і 7 — GND · 6 — SWCLK · 12 — NRST · 13/14 — VCP RX/TX · 1, 2 і 9 — не підключати. ⚠️ 10-пінова колодка (Adafruit 1675) на зонд, найімовірніше, не сяде: там `FTSH-107-01-L-DV-K-A` із кожухом-ключем (UM2910, розділ 6.3), а її глухі торці впираються в кутові штирі 1, 2, 13, 14. Прикласти можна, тиснути — ні: зонд один. На залізі не перевірено жодного з двох шляхів; не вийшло — стоп, запасний хід — п'ять дротів на площадки краю зонда (UM2910, табл. 3: 3 — SWDIO · 4 — SWCLK · 6 — GND · 9 — NRST · 10 — T_VCC).

#### Канал 2: FT232RL (UART — Читання Логів та Serial Console)

> ⚠️ **КРИТИЧНО:** Перед підключенням переконатися, що перемичка (jumper) на FT232RL стоїть у позиції **3.3V** (не 5V). 5V миттєво пошкодить GPIO STM32WLE5JC.

| FT232RL пін | LoRa-E5 mini пін | Призначення |
|---|---|---|
| **RX** | **TX2** — `PA2`, J1-13 | Мікроконтролер передає → адаптер отримує |
| **TX** | **RX2** — `PA3`, J1-14 | Адаптер передає → мікроконтролер отримує |
| **VCC** | *не підключати* | Залишити порожнім — LoRa-E5 має власне живлення |

> ⛔ Не на **TX/RX** гребінки (J1-18/19): це `PB6`/`PB7` — USART1 бортового моста CP2102N, а за схемою міст живиться лише від USB, тож без USB FT232RL подавав би напругу на виводи знеструмленого чипа. USART2 — той самий периферійний блок, що консоль у пін-бюджеті вузла (таблиця вище). Самотест читається по SWD (RUNBOOK §2.1): консоль на USART2 є лише в образі логера mini (`soldier_lora_e5`; у самотесті її немає) — вікно логера П3 на старті (дамп журналу, [`00_07`](00_07_Action_Plan_Tracker) FW.70, §12.4), і POST вона не друкує.

**Налаштування Serial Monitor (Mac/Linux):** baudrate = 115200, 8N1.

#### Пін-мапа LoRa-E5 mini (первинка Seeed: схема «LoRa-E5 mini v1.0» + паспорт модуля Wio-E5 V1.1, звірено 2026-10-06; RF-тракт модуля Wio-E5-LE — абзац під таблицею, 2026-11-30)

Bench-carrier — STM32WLE5JC у модулі, і його виводи НЕ ті, що на платі вузла STM32WLE5CC (скіл `firmware` #16): у QFN48 вузла немає `PB13–PB15` і `PC0–PC6`, тож, наприклад, I²C стенда тут сидить на I2C2. Образ для mini — рукописний `hal_glue/boards/lora_e5/` (§12.4).

| Функція | Пін MCU | Гребінка J1 | Що ще на лінії |
|---|---|---|---|
| SWD | `PA13` SWDIO · `PA14` SWCLK | 3 · 4 | — |
| Скид | NRST | 5 (RST) | кнопка K2 на землю; DTR моста — через 100 нФ |
| USART1 | `PB6` TX · `PB7` RX | 18 · 19 | бортовий міст CP2102N → USB-C, через 20 Ом; за схемою міст живиться лише від USB (його VDD — власний регулятор від 5 В) |
| USART2 | `PA2` TX2 · `PA3` RX2 | 13 · 14 | — (консоль FT232RL ↑) |
| LPUART1 | `PC1` TX1 · `PC0` RX1 | 15 · 16 | — |
| I2C2 | `PB15` SCL · `PA15` SDA | 23 · 22 | підтяжки R15/R16 4.7 кОм до 3V3 на платі mini (BME280 стенда) |
| SPI2 | `PB13` SCK · `PB14` MISO · `PA10` MOSI · `PB9` NSS | 10 · 8 · 7 · 9 | `PB13` — ще й кнопка BOOT K3 на землю через 470 Ом |
| Світлодіод | `PB5` | — | червоний D6, **активний низьким** (анод через 1 кОм на 3V3) |
| Аналог і GPIO | `PB3` A3 · `PB4` A4 · `PA0` D0 · `PA9` D9 | 20 · 21 · 17 · 12 | логер П3 (образ логера mini, [`00_07`](00_07_Action_Plan_Tracker) FW.70): `PA0` — ключ збудження датчика дендрометра, `PB3` = ADC_IN2 — повзунок, `PB4` = ADC_IN3 — верх доріжки (`firmware/common/pot_dendro.h`); канали — пін-бюджет вище (DS13105, ряд «АЦП-входи»; кристал той самий), а pinctrl STM32WLE5JC у Zephyr `hal_stm32` каже те саме; `PA0` і `PA9` в АЦП не заведені, а `PB3`/`PB4` — JTAG-піни з власним станом після скиду (`PB4` — pull-up, `PB3` — Hi-Z без підтяжки; RM0461 Rev 11 §8.3.1), тож ключ — на `PA0` (скіл `firmware` #16 (d)); `PA9` вільний |
| Ключ BME280 | `PB10` D10 | 11 | `ON` TPS22860 + pull-down 1 МΩ на макетці ([`02_04 §3.4`](02_04_Bench_Build_Guide)); у коді — `BME280_PWR_*` glue стенда ([`00_07`](00_07_Action_Plan_Tracker) HW.32) ⊕ 2026-12-05: на стенді з платою Adafruit 2652 `PB10` не підключається — [`02_04 §3.4`](02_04_Bench_Build_Guide) п. 5 |
| Живлення | 3V3 · USB 5V · GND | 2 · 1 · 6 і 24 | ⛔ не живити одночасно через USB-C і 3V3 від іншого джерела — [`02_04`](02_04_Bench_Build_Guide), крок прошивки |
| Тактування | LSE 32.768 кГц · 32 МГц | усередині модуля | паспорт V1.1, Figure 1: обидва вузли тактування на платі модуля (32 МГц блок-схема малює «XTAL», а функційно це TCXO — [`rf_frontend_forks`](protocols/hardware/rf_frontend_forks.md)), `PC14`/`PC15` серед виводів модуля немає (Table 1); живлення 32-МГц TCXO — `PB0` модуля (ніжка 28 → TP2), і паспорт велить лишати його плаваючим — не підтягувати й не заземлювати; CL і ESR кварцу LSE паспорт не дає — `LSEDRV` обирається запасом і перевіряється на стенді |
| RF-тракт | `PA4` CTRL1 · `PA5` CTRL2 (перемикач) · `PB0` (живлення TCXO) | `PA4`/`PA5` — усередині модуля, назовні не виведені (паспорт Wio-E5-LE V1.1, Table 1); `PB0` — ніжка 28 (рядок вище) | перемикач веде лише образ із радіо — хуки `RBI_*` у `hal_glue/boards/lora_e5/soldier_lora_e5.c`; факти й їхня сила — абзац нижче |

**RF-тракт модуля Wio-E5-LE — факти ЗА СТОЛОМ (2026-11-30), стендом radio-phy ще не прийняті** ([`00_07`](00_07_Action_Plan_Tracker) FW.70 · FW.61). Плата в кошику пілота — Wio-E5-LE mini (`113991156`, [`02_04 §1`](02_04_Bench_Build_Guide)); паспорт модуля — Seeed «Wio-E5-LE Datasheet V1.1» (2024-07-19), файл `files.seeedstudio.com/products/114993120/Wio-E5-LE module datasheet_v1.0.pdf` (імʼя файлу — v1.0, вміст — V1.1; SHA-256 `8c021753…1eb7d`). Його блок-схема (Figure 1, з «XTAL 32.000MHz») і таблиця пінів не називають ні плеча PA, ні пінів перемикача, ні напруги TCXO — тож чотири факти нижче виведено з його ж чисел або з інших свідків, і сила в кожного своя:
- **Плече PA — `RFO_LP`, стеля 14 дБм** — найсильніший: паспорт — «14dBm max» і 26.22 мА на налаштуванні 14 дБм за виходу 13.46 дБм (868 МГц, Table 4; струм «Transmitter+MCU», Table 6), що сходиться з LP-плечем зі SMPS — 23.5 мА самого радіо (DS13105 Табл. 29) плюс ≈ 2.7 мА MCU (Табл. 25 дає 26 мА, але ST там розходиться сама з собою; LDO — 45.5 мА, Табл. 29 — [`rf_frontend_forks`](protocols/hardware/rf_frontend_forks.md) §3.1; рядка HP-плеча STM32WL на 14 дБм у дереві немає). Слово спільноти про плече й ефірний тест про стан перемикача: на форумі MySensors (тема «Wio-E5 (STM32 and SX1262)», пост 114620, сирий HTML) користувач із LE пише «The LE version uses only the low power PA, +14dBm max», а при LP-плечі зі станом `{HIGH, HIGH}` отримав RSSI, що росте з налаштуванням потужності, і понад 500 м — проти «similar -100 RSSI at all power settings» з протилежним станом. Отже хибний стан перемикача дає слабкий вихід, а не нуль; на скільки дБ — пост не каже, а HP на LE там ніхто не пробував. Вимір струму з форуму Seeed — ≈ 25 мА на 13 дБм у LoRa-E5-LE mini проти ≈ 85 мА у 22-дБм LoRa-E5 (тема 274869, 2024-02-06) — той самий напрям, але відомий лише за зведенням WebFetch (`curl` зупиняє перевірка Cloudflare), тож висновок на ньому не стоїть.
- **Перемикач — `PA4` CTRL1, `PA5` CTRL2; стани OFF `00` · RX `10` · RFO_LP `11` · RFO_HP `01`:** таблиця — вендорний код Seeed для сиблінга LoRa-E5 mini (`Seeed-Studio/LoRaWan-E5-Node`, `Drivers/BSP/STM32WLxx_LoRa_E5_mini/stm32wlxx_LoRa_E5_mini_radio.{c,h}` — стан LP у ньому є, хоч сам BSP віддає HP). Що LP-плече LE розведено саме на `11`, свідчить ефірний тест MySensors ↑ (його таблиця: `{HIGH, HIGH}` «For the E5-LE», `{LOW, HIGH}` «For the regular E5»); відкритий проєкт під LE `Erlkoenig90/WioE5-Demo` ставить те саме, але піни бере з того ж BSP Seeed і шле на −17 дБм, тож незалежним свідком не є, а `karu2003/meshtastic_mini` (LE mini) шле через HP зі станом `01` — портом чужого проєкту, і настільний обмін двох плат плече не розрізняє. Паспорт лише підтверджує, що це внутрішні лінії: §5.2 — «GPIO ports … used for internal RF transceiver control».
- **SMPS (DCDC) є:** паспорт дає прийом 6.7 мА разом із MCU (Table 6), тоді як саме радіо на LDO бере 8.90 мА (DS13105 Табл. 28) — без SMPS паспортне число неможливе (BSP «Seeed» теж віддає DCDC, але файл — перейменований `stm32wlxx_nucleo_radio.c` від ST, як каже його шапка, тож свідчить слабко). `CLKDE` ставить хук: DS13105 §3.9.1 велить ставити його до старту SMPS ([`rf_frontend_forks`](protocols/hardware/rf_frontend_forks.md) §5 п. 4), а `SetRegulatorMode` лише ВИБИРАЄ DCDC — фізично SMPS працює в XOSC/FS/RX/TX, тобто вперше вже після теплого сну, яким закінчується `RadioInit`. Чи переживає `SUBGHZ_SMPSC0R` теплий сон, RM0461 Rev 11 прямо не каже: на теплому старті «the configuration registers are restored with their retained value» (§4.7.2), але опис §4.10.57 не має рядка «retained in Sleep mode», який несуть сусіди §4.10.55–56 і §4.10.58–60; тож хук ставить CLKDE і в `RBI_Init`, і перед кожним RX/TX; ⚠️ калібрування образу на першому `SetChannel` цим не покрите. Чи пережив регістр сон, стенд читає по SWD зі знімка `lora_e5_smpsc0r_seen` — лише перше значення до повторного запису після першого теплого сну, біт 6 = пережив (сентинел `0xFFFF` — не записано).
- **TCXO 1.7 В** — найслабший із чотирьох: паспорт LE не малює TCXO (Figure 1 — «XTAL») і напруги не називає, лише велить лишати `PB0` (ніжка 28) плаваючим, як і паспорт LoRa-E5. Що `PB0` живить TCXO — BSP Seeed (`RF_TCXO_VCC` = `PB0`) і README `Erlkoenig90/WioE5-Demo`; що в LE саме TCXO — ті самі відкриті проєкти під LE і аналогія з LoRa-E5 ([`rf_frontend_forks`](protocols/hardware/rf_frontend_forks.md) §2.2); 1.7 В — Zephyr `lora-e5.dtsi` для LoRa-E5 (там само, [S10]) і обидва відкриті проєкти під LE. **Час старту TCXO** (`RF_WAKEUP_TIME` 5 мс — оцінка Zephyr для LoRa-E5) для LE паспортного числа не має (у `Erlkoenig90/WioE5-Demo` — шаблонна 1 мс) і лишається заглушкою. Стенд перевіряє лише, що TCXO стартує за 5 мс при 1.7 В (знімок `lora_e5_radio_dev_errors`, поле `XoscStart`; з TCXO цей прапорець защіпається вже при скиді радіо, тож хук чистить помилки перед `SetTcxoMode` — драйвер їх не читає й не чистить), — номіналу TCXO це не доводить.

⚠️ **Варіант модуля звіряють за маркуванням на екрані до першого прогону:** Seeed робить дві підмоделі на тому самому кристалі — LE (14 дБм) і Wio-E5 (22 дБм; паспорт LE, §2), а на форумі Seeed плата, куплена як LE, несла модуль `…LORAE5-HF` (тема 284969, 2025-11-14, за зведенням WebFetch). ⊕ 2026-12-25 — чим маркується справжній LE: на фото Seeed саме цієї плати кришка каже `Wio-E5-LE-HF` і `FCC ID:Z4T-WIO-E5-LE` (`files.seeedstudio.com/Bazaar/product_pdf/113991156.pdf`, с. 4; SHA-256 `3c723869…75d69`). Без «LE» на кришці — інша підмодель, цих хуків на ній не ганяти. Пастка `LORA_E5_RADIO_FACTS_VERIFIED` (`radio/radio_conf.h`) стоїть, доки перший прогін radio-phy — він знімає її у своїй збірці — не звірить маркування й не перевірить старт TCXO, CLKDE після теплого сну, потужність на виході й струм (RUNBOOK §6).


#### Фінальне Підключення до Mac

```
Mac USB-C ── USB-C самої mini                       ← живить плату
Mac USB-C ── STLINK-V3MINIE ── плоский кабель ── розводка: Vref→3V3 · SWIO→DIO · CLK→CLK · RST→RST · GND→GND
Mac USB-C ── FT232RL: RX→TX2 · TX→RX2 · GND→GND     (VCC — порожній)
```

Кабелів три, і вони займають усі три гнізда Mac (зарядка — MagSafe). Зонд плату не живить: без першого кабелю вона мертва. Порядок і перевірка напруги — RUNBOOK §6, «День плати mini», (1б) і (1в). STM32CubeIDE автоматично знаходить ST-LINK; для логів — `pyserial-miniterm /dev/cu.usbserial-XXX 115200 -e` (чи плата жива — там само, (2а); імʼя FT232RL — з `ls /dev/cu.*` до й після його підключення: коли mini живиться від USB-C, її міст теж USB-UART, і глоб розкрився б у два аргументи) або Serial Monitor у CubeIDE.

---

## 🌲 1. Soldier — Архітектура Вузла-Датчика

### 1.1 Апаратна Платформа

**MCU:** STM32WLE5CC на платі вузла (UFQFPN48; ⚖️ founder 2026-09-25 ратифікував чіп у QFN 7 × 7, P/N `CC` — наша поправка корпусу, [`02_01 §3`](02_01_Hardware_Architecture_and_BOM) поз. 1) · на стенді — STM32WLE5JC у модулі LoRa-E5 mini. Ядро (ARM Cortex-M4 @ 48 MHz) і вбудоване радіо SX126x ті самі, а збірка таргетує родину `STM32WLE5xx`, тож для прошивки різниця — лише в пінах (пін-бюджет вище)

| HAL Handle | Периферія | Призначення |
|------------|-----------|-------------|
| `hadc` | ADC | Цикл читає рівно два канали: температура кристала + VREFINT → VDDA (FW.50); образ логера П3 на mini — ще два зовнішні, датчик дендрометра `PB3`/`PB4` ([`00_07`](00_07_Action_Plan_Tracker) FW.70, §12.4). ⚠️ [ARCH.99] Поле `Vcap` на дроті несе напругу шини VDDA, а не запас: накопичувача у вузлі немає (⚖️ Б3 «тракт», [`01_03 §4`](01_03_Node_Rulings)) |
| `hiwdg` | IWDG | Апаратний Watchdog (auto-reset при зависанні mruby/HardFault) |
| `hrng` | RNG/TRNG | Істинна випадковість (тепловий шум кристала) |
| `hrtc` | RTC | Real-time clock + Backup Domain (персистентний стан після STOP2) |
| `hsubghz` | SUBGHZ | Інтегрований LoRa трансивер SX1262 (868 МГц) |
| `hi2c_sense` | I2C | BME280 ([`00_07`](00_07_Action_Plan_Tracker) HW.32) — CCM-образ, бенч-POST і логер П3 (температура біля рами, FW.70) (`BME280_GLUE_ENABLED` = `FW2_CCM_ENABLED` ∨ `BME280_SELFTEST` ∨ `FW70_LOGGER_ENABLED`); інстанс і піни дає glue плати: стенд — I2C2, вузол — I2C1 (.ioc) |
| `hcryp` | AES | Апаратний AES (Hardware Crypto Engine). **LoRa-канал: AES-128-ECB** (post-ARCH.42 transitional → CCM target FW.2). Queen додатково динамічно re-init'ить на AES-256-CBC для CoAP-batch flush. |

**Примітка:** Soldier — єдиний вузол, що має ADC та RTC. Queen — не має ADC та RTC (має RNG, AES та IWDG). Таймера й DMA на Солдаті з HW.30 немає (їх тримав лише аудіо-тракт пʼєзо); єдиний DMA-канал прошивки — USART1-RX Королеви (§6.2).

### 1.2 Загальний Lifecycle

```
Народження (Power-On) → DID Generation → mruby VM Init → Infinite Loop:
┌─────────────────────────────────────────────────────────┐
│  Phase 0: IWDG Refresh (Watchdog)                       │
│  Phase 1: Sensor Acquisition (ADC × 2 cycles)          │
│  Phase 2: Bit-Pack (lora_payload[16])                   │
│  Phase 3: mruby Lorenz Attractor (bio-contract)         │
│  Phase 4: AES-128-ECB Encrypt → Radio.Send [ARCH.42]   │
│      [optional] 0x57 first, then Mesh Relay TX          │
│  Phase 4.5: RX Window (only if Vcap > 2800 mV)         │
│      Scenario A: OTA (0x99 marker) → Flash write        │
│      Scenario B: Mesh relay (16 bytes, TTL > 0)         │
│  Phase 5: Save to RTC Backup Domain → STOP2 (1.07 µA)  │
└─────────────────────────────────────────────────────────┘
       ↑ Wake on RTC (канон wake-source — §1.10)
```

---

### 1.3 Phase 0: IWDG Watchdog Refresh

```c
HAL_IWDG_Refresh(&hiwdg);
```

Перша інструкція кожного циклу. Якщо mruby VM або будь-який інший блок зависне і цей рядок не виконається протягом IWDG timeout (prescaler 256 · reload 4095: ≈ 32.8 с на LSI 32 кГц в образі mini; ≈ 26.6 с — у Королеви), MCU автоматично перезавантажиться. Усі критичні дані зберігаються в RTC Backup Domain.

### 1.3.1 Error_Handler: Soft Reset замість Вічного Циклу (FW.14)

При критичній помилці HAL викликається `Error_Handler()` (HardFault — інший шлях: власний handler, §6.1, FW.59). До виправлення (FW.14) він входив у нескінченний цикл — вузол зависав назавжди. Тепер в обох — soft reset (у Королеви — з 2026-12-24):

```c
void Error_Handler(void) {
  __disable_irq();
  for (volatile uint32_t i = 0; i < 3200000; i++) { } // ~100 мс на 32 МГц за коментарем коду; не HAL_Delay: при вимкнених IRQ тік стоїть
  NVIC_SystemReset(); // ARM CoreSight System Reset Request → перезавантаження за ~1 мс
}
```

`NVIC_SystemReset()` — стандартний ARM CoreSight System Reset. Вузол перезавантажується автоматично і повертається до нормальної роботи. Затримка 100 мс запобігає обриву незавершених UART-транзакцій перед скиданням.

---

### 1.4 Phase 1: Sensor Acquisition

**Перезаряд (delta_t):**
```c
// [FW.49 S1] wall-секунди з free-running RTC-календаря (LSE йде у STOP2)
uint32_t current_time = Wall_Seconds_Now();
// кожне пробудження рухає базу на свій wall-відлік (wall_time.h)
delta_t_seconds = Silken_Wake_Delta_Seconds(current_time, &last_wakeup_timestamp,
                                            DELTA_T_UNKNOWN_S,         // 0 = сентинел «не виміряно»
                                            DELTA_T_MAX_PLAUSIBLE_S);  // 7 діб
```

`delta_t_seconds` — час між пробудженнями в секундах; базу рухає кожне пробудження, а сентинел «не виміряно» дають лише гарди дельти нижче (EXTI-пробудження, що базу не рухало, пішло з пʼєзо — §1.10). Енергогейта за Б3 немає, тож це період пробудження — ні заряд, ні стан дерева (⚖️ Б4, [`01_03 §4`](01_03_Node_Rulings); ADR wake-source §1.10); у Лоренц не входить з E.63, а бали з нього рахує `m(delta_t)` — `[transitional]` до свідка росту ([`03_04 §4.3`](03_04_mruby_Lorenz_Attractor)).

> **🟡 tick ≠ wall-time у STOP2 — S1-wiring ✅ (2026-06-12), bench bring-up 👤.** `HAL_GetTick()` (SysTick) **заморожений** у STOP2 — стара tick-різниця міряла лише active-час (~секунди) замість wall-інтервалу заряджання → `m(delta_t)` ≈ максимум у всіх дерев → over-mint Proof-of-Growth. Тепер: `Wall_Seconds_Now()` читає RTC-календар (`Silken_Unix_From_Calendar`, FW.30-арифметика) — він free-running від 2000-01-01 ще ДО першого синку (дельтам цього досить), а beacon-UTC робить його абсолютним (`Wall_Calendar_Set`: `Silken_Civil_From_Unix`-інверсія, roundtrip host-пара з прямою функцією). Guard-и дельти (cold-start / зсув назад / стрибок епохи при першому синку → сентинел «не виміряно» `DELTA_T_UNKNOWN_S`, ARCH.102: «нейтральні» 60 с мінтили максимум) — `wall_time.h`. Wire `dT:2` сатурується @0xFFFF (wall-дельти бувають добами; wrap збрехав би бекенду). Cold-start `epoch_day` (SEC.11) — wall-first з `Silken_Wall_Is_Utc`-предикатом; tick-екстраполяція лишилась фолбеком (бекенд-кандидати — [`03_04`](03_04_mruby_Lorenz_Attractor) Mitigation A). Tick-таймери порогів (FW.27-B/FW.20-S2) ще раніше мігрували на лічильники пробуджень. **Wake-source ВИРІШЕНО** — RTC WUT (ADR §1.10, founder 2026-06-07; Vcap-енергогейта за Б3 немає, ⚖️ Б4); 👤 лишається bench bring-up: LSE clock-tree + `MX_RTC_Init` (календар/WUT) + верифікація `Wall_Seconds_Now` на кремнії (RUNBOOK §4). ⊕ 2026-12-06: `Wall_Seconds_Now` читає ТІНЬОВІ регістри, тож перед першим читанням після скиду й після пробудження зі STOP2 — `Silken_Rtc_Resync` (RM0461 §30, RSF; ⚠️ врізка «Аналог АЦП» у §1.10).

> **`BASELINE_DELTA_T_S` = 60 с — лише дефолт-аргумент хаос-частини** ([`03_04`](03_04_mruby_Lorenz_Attractor)), не фізичне твердження: висновок кінетичної моделі, що мав його обґрунтувати, спростовано 2026-09-27, а саму модель знято разом з EBFC (⚖️ П1, [`01_03 §4`](01_03_Node_Rulings); тіло — тег `pre-reroot-2026-11-22`).

**АЦП (два читання з явним вибором каналу — `Soldier_Adc_Read`):**

```c
// Канал стає на ранг 1 перед кожним стартом (MX_ADC_Init: ADC_SCAN_DISABLE);
// у циклі аналог АЦП живий лише в дужці Power_Up/Down (Stop 2 його скидає) — §1.10, ⚠️ перед нотою IWDG
Soldier_Adc_Power_Up();
uint8_t temp_read_ok = Soldier_Adc_Read(ADC_CHANNEL_TEMPSENSOR, &internal_temp);
uint16_t vrefint_raw = 0;   // VREFINT → справжні мВ VDDA (проксі заряду — FW.50 нижче)
const uint8_t vrefint_read_ok = Soldier_Adc_Read(ADC_CHANNEL_VREFINT, &vrefint_raw);
Soldier_Adc_Power_Down();
if (vrefint_read_ok)
    vcap_voltage = Adc_Vdda_Mv(vrefint_raw, *(volatile const uint16_t*)ADC_VREFINT_CAL_ADDR);
// …
uint16_t temp_vref_mv = Adc_Temp_Ref_Mv(vcap_voltage);   // опора датчика — виміряна VDDA (Б3 ↓)
```

> ⚠️ **Чому канал обирається явно (2026-10-09, знайдено розвідкою образу для mini — [`00_07` FW.46](00_07_Action_Plan_Tracker)).** Доти цикл читав два канали двома парами `HAL_ADC_Start`/`Poll`/`Stop` без вибору каналу, покладаючись на те, що позиція в послідовності ранґів переживе `HAL_ADC_Stop`, а той щоразу вимикає АЦП (ADDIS). Такої пам'яті не обіцяють ні HAL WL, ні RM0461; якби її не було, друге читання знову брало б температуру, і `vcap` рахувався б із неї. Тепер `Soldier_Adc_Read` ставить канал на ранг 1 перед кожним стартом, і відповідь кремнію на те питання ролі не грає. **Межа покриття:** `main.c` хост не компілює — лише ARM compile-lane; чи читає кожен виклик саме названий канал, покаже стенд (RUNBOOK §3.4). ⚠️ **Відоме обмеження ECB-збірки:** ознаку успіху читання температури вона відкидає, тож на відмові АЦП нуль іде у кадр і в `Should_Defer_TX` як правдоподібні °C — у ECB-ері байт є входом ρ Лоренца (§1.8а), і сентинела вона не має ([`00_07`](00_07_Action_Plan_Tracker) FW.50); у поле ця ера не йде — фліп FW.2 стоїть до першого польового деплою (🚦 «Перед польовим деплоєм», [`00_07`](00_07_Action_Plan_Tracker)). CCM-збірка на тій самій відмові пише сентинел «не виміряно» (`Adc_Temp_Wire_C`, ревізія (Б)). 🔑 **Опора датчика температури — ЗМІРЯНА VDDA в обох ерах** (Б3, 2026-11-23, [`00_07`](00_07_Action_Plan_Tracker) DOC-T.131): `Adc_Temp_C` (`firmware/common/adc_convert.h`) — формула вендорського `__LL_ADC_CALC_TEMPERATURE` з VDDA параметром, а не пришпиленими 3300 мВ. Відлік датчика обернено пропорційний опорі — ≈ 2.3–3.1 °C на 1 % відхилу VDDA у −40…+30 °C (типові паспортні значення датчика; таблицю DS13105 не перечитано): на тракті з VDDA 3.0 В пришпилена опора завищувала б температуру на ≈ +23…+30 °C у діапазоні −40…+30 °C, FW.10 відкладав би TX лише за ≈ −39 °C справжніх (§1.8а), а `fire_detected` із дефолтним порогом 60 °C спрацьовував би вже за ≈ 30 °C. Пристрій на такому тракті не працював ніколи — це прогноз за паспортом, не вимір. `[transitional]` Коли VREFINT не прочитався чи дав VDDA поза межами живого МК (1.8–3.9 В — `Adc_Temp_Ref_Mv`), обидві ери беруть давню опору 3300, як до Б3, тож підстава присуду 2026-10-10 нижче («читання температури й VREFINT — незалежні») тримається для збоїв читання; сентинел замість 3300 — розвилка (CCM) ноги тракту DOC-T.131, бо правильна сторона залежить від тракту [⊕ 2026-11-24: розвилку закрито правилом тракту ([`01_03 §4`](01_03_Node_Rulings) ⊕ Б3 «тракт»): за LDO 3.3 В (Li-SOCl₂) опора 3300 правдива ±1.5 % і лишається; сентинел — лише якщо хімію поставлять на пряму шину, і тоді це робота ноги «склад пілота» [⊕ 2026-11-25: елемент логера пілота — LS 14500 за бортовим LDO mini; хімію продукту — нога «Б2 — подання», [`01_03 §4`](01_03_Node_Rulings) ⊕ «П3 — склад пілота»]]. **Ціна виміряної опори — довіра до ЗНАЧЕННЯ VREFINT:** грубий збій ловить вікно, а тонкий (кілька відсотків усередині вікна) зсуває °C так само, як пришпилена опора, — його судить стенд (RUNBOOK §3.4: «VREFINT дає ≈ VDDA»); похибка здорового відліку — оцінка до ≈ 1 °C (≈ 0.2 °C на LSB відліку VREFINT плюс його температурний дрейф). Рівність точок каліброванки вендорським тримає `_Static_assert` у `main.c`; host-вектори виведено з фізики датчика, а не з формули, і вони судять функції — call-site у `main.c` не стереже ніщо (ARM-компайл доводить лише, що він збирається): ні повернення пришпиленої опори, ні «спрощення» до голого `vcap_voltage`, що віддало б CCM-сентинел на збої VREFINT, не почервонять нічого (гейт на клас з одного сайту не будуємо — ця ціна відмови).

> **🟡 `vcap_voltage` = VDDA-проксі у справжніх мВ [FW.50, рішення founder 2026-06-12].** **Чинне:** це мВ шини VDDA; за LDO вона про запас елемента мовчить (крім холодного dropout), а на прямій шині це сама напруга елемента; поза 1.8–3.9 В іде `0` «не виміряно», окремого Vcap-каналу немає (⚖️ 2026-11-27 і 2026-12-03 нижче). До фіксу сирий 12-bit VREFINT-відлік (~1500) трактувався ЯК мілівольти: RX-вікно (`VCAP_LISTEN_THRESHOLD=2800`) **не відкривалось ніколи** — на кремнії Солдат був би глухий до OTA/mesh/time-sync/ротації ключа, а Vcap-енергогейти працювали з фейкових величин. Тепер call-site конвертує через `Adc_Vdda_Mv()` (factory VREFINT-cal, `firmware/common/adc_convert.h`, One-Home + host-тести): `vcap_voltage` = чесні мВ VDDA (≈3300, поки buck тримає; сідає лише при брауноуті). ⊕ 2026-10-10: чесними вони стали лише з виправленням опорної напруги каліброванки — `ADC_VREFINT_CAL_MV` стояв 3000 (значення L4/G4), а WL знімає `VREFINT_CAL` при Vref+ = 3.3 В (`VREFINT_CAL_VREF` = 3300 у вендорському `stm32wlxx_ll_adc.h`), тож на кремнії 3.3 В читались би як ≈3000 мВ; рівність тепер тримає `_Static_assert` у `firmware/soldier/main.c`. Пороги нижче від цього не перевертаються — 2800 відчинений, 4000 і 4500 вироджені за обох значень. Семантика гейтів до живого Vcap-каналу — **порогів на цій шині ТРИ на ТРЬОХ сайтах порівняння** (перелік [ARCH.99] 2026-08-13 був неповний на один, дописано 2026-09-27; ⊕ 2026-09-29 fauna-гейт пішов із пʼєзо, HW.30; ⊕ 2026-12-24 пішли й ворота FC-hiwater — межу FC просувають за будь-якої напруги, [`03_05 §2.1`](03_05_Hardware_Symmetric_Crypto_and_Security) 📐): «слухай» (`VCAP_LISTEN_THRESHOLD=2800`) = живлення здорове (3300 > 2800 — вухо відкрите); CAD panic-преамбула (`CAD_PANIC_PREAMBLE_VCAP_MIN_MV=4500`) чесно зачинена (стеля VREFINT-тракту < 4500), extended-half fail-closed — а сам panic-транспорт з HW.30 викликача не має; 🔴 **cold-TX-defer (`COLD_TX_DEFER_VCAP_MV=4000`) — істинний завжди, тож кон'юнкція `Should_Defer_TX` згортається до самої температури** (§1.8а). **Залишок hardware:** VREFINT міряє VDDA, НЕ напругу EDLC — реальний Vcap = окремий ADC-канал з дільником за TPS22860-гейтом (⚖️ делеговано 2026-09-27; цільовий тракт = вузол VBAT/VSTOR BQ25570 через дільник — `VBAT_SEC` є піном BQ25505, не BQ25570; [`02_01 §7.1`](02_01_Hardware_Architecture_and_BOM), тіло — тег `pre-02_01-cut-2026-12-24`); конверсія та сама (`Adc_Raw_To_Mv`, дільник-параметр [⊕ 2026-12-22: функцію знято — тег `pre-b3-dead-cut-2026-12-22`]), номінали узгодити з [`02_03`](02_03_BQ25570_MPPT_Nano_Power) — трекінг [`00_07` — FW.50](00_07_Action_Plan_Tracker). ⊕ ⚖️ **2026-11-27 — цей залишок hardware знято:** «Архів + поділ» (дослівно — [`01_03 §4`](01_03_Node_Rulings) ⊕ Б3 «тракт»: «FW.50: дільник і ключ поз. 23 знято (прочитання машини), сюди — кінець життя елемента (петля релаксації з HW.44)»). Прочитання машини з подання 2026-11-27 (§5): накопичувача у вузлі немає, а за LDO (Li-SOCl₂) дільник додав би до VDDA лише смугу 3.3–3.67 В, де плато майже не залежить від глибини розряду; нижче ≈ 3.3 В LDO у dropout, і VDDA ≈ напруга елемента; на прямій шині VDDA і є напругою елемента. **Висновок машини, не подання:** канал стану елемента — сама VDDA; за LDO вона мовчить про запас, крім холодного dropout; на прямій шині з порогів на ній оживає лише 2800 (`VCAP_LISTEN_THRESHOLD`, гоча `firmware` #9), а пороги виводяться заново з вибором хімії (нога «Б2 — подання» [`00_07`](00_07_Action_Plan_Tracker) DOC-T.131); чи стане VDDA на прямій шині тим «живим Vcap-каналом», що поверне `Tree#charge_percentage`, — умовно, з тим самим вибором; відсоток заряду з пласкої кривої Li-SOCl₂ — фабрикація. ⚠️ Вказівники «до живого Vcap-каналу (FW.50)» у коді й каноні (`tree.rb`, `alert_dispatch_service.rb`, `cad_sniff.h`, `main.c`, `tx_defer.h`, `adc_convert.h`, [`04_01`](04_01_Data_Models_and_Entities)) писано під дільник — це стан до звуження, переписує їх периметр видалення Б3 (DOC-T.131); енергогейт пробудження [`03_01 §1.10`](03_01_Firmware_Lifecycle_and_DMA) подання не вирішує (він міряв перезаряд, якого первинний елемент не має за жодної хімії); поріг 4500 (`cad_sniff`) на VDDA недосяжний за будь-якого тракту. «Залишок hardware» вище — стан до звуження. ⊕ 2026-12-03: вказівники в прошивці — `cad_sniff.h`, `main.c`, `tx_defer.h`, `adc_convert.h` — переписано (клауза «змінюються лише коментарі» присуду тракту, [`01_03 §4`](01_03_Node_Rulings) ⊕ Б3 «тракт»); під дільник і далі писані `tree.rb`, `alert_dispatch_service.rb` і [`04_01`](04_01_Data_Models_and_Entities) [⊕ 2026-12-22: переписано й їх]. ⊕ ⚖️ **2026-12-03 — відлік VDDA поза вікном живого МК стає «не виміряно»** (founder, обрано «Поза вікном → «не виміряно» (Recommended)» — на подання закритим списком; «Recommended» — рекомендація машини; знахідка адверсара застосування коментарів Б3, звірена з кодом, — нога «відлік VDDA зі збійного VREFINT іде далі без меж» [`00_07`](00_07_Action_Plan_Tracker) FW.50, знята цим застосуванням). **Питання, дослівно:** «Відлік VDDA зі збійного VREFINT у прошивці Солдата — що з ним робити? Зараз Adc_Vdda_Mv рахує 3300 × cal / raw і зводить до 16 біт без меж: занижений відлік дає «напругу» понад 3.9 В (якої живий МК мати не може), а зовсім малий загортається за модулем і може впасти всередину правдоподібних 1.8–3.9 В. Це значення йде в EMA, в обидва кадри, у hello й у гейти. Сьогодні: від 4000 мВ знімається морозний пропуск TX; понад 5000 бекенд відкидає кадр цілком і рахує fraud; до 5000 — пише як справжню напругу. Нуль у цьому каналі вже є оголошеним «не виміряно»: при raw = 0 прошивка шле 0, бекенд пише NULL і кадр приймає.» **Текст опції дослівно:** «Межу судити до зведення типу: результат поза 1.8–3.9 В стає нулем — тим самим сентинелом, що й при мовчазному АЦП. Підстава: значення, якого живий МК мати не може, — не вимір; так уже зроблено для опори температури (Adc_Temp_Ref_Mv). Ціна: кадр зі збійним відліком бекенд тепер ПРИЙМАЄ з напругою NULL (бали за ним рахуються з delta_t, як за будь-яким кадром), а не відкидає як fraud; на такому пробудженні вухо прийому зачинене й ворота FC-hiwater не проходяться [⊕ 2026-12-24: воріт більше немає, ціна — саме вухо]; кілька байтів Flash. Окремий коміт із host-тестом і адверсаром. Найслабша ланка: тонкий збій усередині вікна (відлік хибний на кілька відсотків) не ловиться ніяк — його судить лише стенд.» Відкинуто: «Лише сатурація, без сентинела» (прибрати загортання, сміття їде як сміття; ціна — 3.9–5.0 В і далі пишуться в базу напругою, а чесний вузол зі збійним АЦП потрапляє в лічильник fraud) ⊥ «Не чіпати до вибору хімії» (ціна — загорнуте значення всередині вікна лишається невідрізненним від справжнього). ⊕ **Застосування того ж дня (машинне):** `Adc_Vdda_Mv` (`firmware/common/adc_convert.h`) рахує результат у 32 бітах і віддає 0, коли він поза `ADC_VDDA_LIVE_MIN_MV`…`ADC_VDDA_LIVE_MAX_MV`; host-тести — межі вікна включно, відлік поза вікном, випадок загортання (330 000 мВ, що 16-бітне зведення зробило б 2320). Наслідки, яких текст опції не називає: `vcap × 10` тепер не перевищує 39000 і 16 біт DR12 тримають його завжди; морозний пропуск TX на збійному відліку більше не знімається (нуль менший за 4000, тож предикат судить сама температура, як на справному вузлі); нуль VDDA, як і доти при мовчазному АЦП, входить у EMA `vcap` — споживача, що рахував би з нього, немає (ECB-контракт тримає `vcap_mv` зарезервованим, CAD-гейт преамбули без викликача); у випадку загортання опорою температури тепер є 3300, а не загорнуте число; чесна VDDA між порогом BOR0 і 1.8 В теж дає нуль — кадру там практично немає, PVD1 спрацьовує раніше; рядок із NULL не оновлює `latest_voltage_mv`, тож за застряглого збою дашборд показує останній добрий відлік як поточний (клас існував і для мовчазного АЦП). 🔴 **Ціна, ширша за текст опції:** опція каже «на такому пробудженні вухо прийому зачинене», а за ЗАСТРЯГЛОГО збою VREFINT такою є кожна побудка — нуль не проходить воріт `VCAP_LISTEN_THRESHOLD`, і вузол глухий до маяка часу, OTA й ротації ключа постійно; доти застрягле сміття від 2800 мВ тримало вухо відчиненим (для мовчазного АЦП так було й раніше). ⚖️ **Founder 2026-12-03 — лишити як є.** Ціну подано йому окремим пунктом переліку відкритого наприкінці сесії: «⚖️ FW.50 «вухо прийому на невимір VDDA» — ціна твого присуду, ширша за текст опції: за застряглого збою АЦП вузол постійно глухий. Моя рекомендація — лишити як є.»; відповідь founder-а дослівно: «⚖️ FW.50 «вухо прийому на невимір VDDA» - Моя рекомендація — лишити як є.» Слово founder-а — саме це; прочитання машини: відповідь, що повторює пункт разом із рекомендацією, приймає її, тож на невимірі VDDA вухо прийому лишається зачиненим і за застряглого збою VREFINT. Коду присуд не міняє. Решта — машинне, не його: підстава рекомендації (застряглий збій АЦП — несправний вузол, а слухати на невиміряній напрузі на прямій шині — витрачати енергію наосліп); альтернатива, якої в поданні не було й яку машина відкинула сама, — читати нуль як «невідомо → слухаємо» (за LDO шина 3.3 В за побудовою, але це зміна й для мовчазного АЦП); і подія повернення — пороги на VDDA виводяться заново разом із вибором класу хімії (нога «Б2 — подання» [`00_07`](00_07_Action_Plan_Tracker) DOC-T.131), тоді це питання постане знову. «Ротація ключа» в переліку глухоти — про гейтовану збірку: у живій адресних команд немає. Поведінки бекенда не змінено (оновлено коментар): нуль він уже пише NULL (`TelemetryUnpackerService#supply_mv`).

**Початковий стан Лоренца — не з HRNG [SEC.11 / FW.30]:** `(x₀,y₀,z₀)` деривується з per-device K_seed (Flash `FLASH_SEED_ADDR`) через HKDF/HMAC. У самому циклі HRNG потрібен лише джитеру TX (§1.8), а в CCM-збірці — ще й зерну лічильника кадрів, коли його межі у Flash немає (`Load_Frame_Counter`).

**BME280 (мікроклімат — HW.32, ADR [`02_01 §3.4`](02_01_Hardware_Architecture_and_BOM)):**
Замір — `Bme280_Sense_Vpd_Index` (`firmware/common/bme280.h`, host-тести `make -C firmware/test bme280`): ключ TPS22860 `ON` → settle `BME280_SETTLE_MS` → калібрування NVM → forced-mode read → ключ `OFF` на кожній гілці. Збій шини повторюють один раз (`Bme280_Sense`); далі збій будь-якого кроку дає сентинель `0` «немає BME280», ніколи минуле значення; калібрування читається щоразу, бо гейт дає POR на кожен замір, а Standby стирає SRAM (скіл `firmware` #22). Кличе його один сайт — аргумент `vpd_index` у `Pack_CCM_Sensor_Payload` CCM-тракту `main.c` (гейт `FW2_CCM_ENABLED`), і лише для кадру, що полетить: пакування біжить на кожному пробудженні, тож на grace-hello й морозній відмові (`tx_deferred`, FW.10) сенсор не будиться, а в байт іде `0`; панічний кадр пише власний `0` (скіл `firmware` #25). Опси шини (`HAL_I2C_Mem_Read/Write`, адреса `BME280_I2C_ADDR_7BIT`, дефолт 0x76 — SDO на GND) і `HAL_Delay` — у `main.c`; шину (`MX_I2C_Sense_Init`) і пін ключа (`BME280_PWR_*`) дає glue плати ДО `#include` — стенд: I2C2 + `PB10` (пін-мапа mini вище), вузол: I2C1 на `PB6`/`PB7` і пін .ioc. Бенч-POST `BME280_SELFTEST` (образ-самотест mini `soldier_lora_e5_selftest`, [`03_01 §12.4`](03_01_Firmware_Lifecycle_and_DMA)) кличе той самий `Bme280_Sense` і кладе код збою, t°, тиск, RH та індекс у глобали для SWD — живе читання стенда не чекає радіо й CCM-дня (`firmware/scripts/bench/RUNBOOK.md`, 2.2б). Ціна заміру — [`02_01 §3.4`](02_01_Hardware_Architecture_and_BOM), «Енергетика».

> **[HW.32] Реалізовано як pure-модуль `firmware/common/bme280.h`** (компенсація datasheet Bosch §8.2 + VPD FAO-56, host-golden `firmware/test/test_bme280.c` — int-шлях звірено проти незалежної float-копії §8.1). Транспорт forced-mode (`Bme280_Read_Calib` / `Bme280_Forced_Read`) — у тому ж `bme280.h` через шов `Bme280_Ops`, host-тестований проти фейка регістрів (`make -C firmware/test bme280`); HAL-опси й SENSE call-site написано під гейтом **CCM-флипу** (`FW2_CCM_ENABLED`, ↑), бо `vpd_index` живе тільки у CCM wire-rev2 (байт 19) — у транзитному 16B-кадрі місця нема; на стенді лишається живе читання ([`02_04 §3.4`](02_04_Bench_Build_Guide)). Канон формули — [`02_01 §3.4`](02_01_Hardware_Architecture_and_BOM).

> **VPD (Vapor Pressure Deficit)** обчислюється на вузлі з t°+RH і пакується **1 байтом** (канонічний дім — **CCM wire-rev2 byte 19 `vpd_index`**, [`03_05 §2.1`](03_05_Hardware_Symmetric_Crypto_and_Security) wire-budget ledger; ⊕ з wire-rev2.2 (⚖️ 2026-10-08, застосовано 2026-10-10 — [`00_07`](00_07_Action_Plan_Tracker) FW.66) байт несе лише VPD (`0` = «немає сенсора»), а SEC.20-звіт відкату переїхав у байт 11, тож call-site VPD більше нічого не стирає; у транзитному 21B-кадрі VPD НЕ передається — байт 14 там нуль, а в кадрі паніки — лічильник SEC.10) як **прямий погодний confounder** — backend-гейт, що за задумом не штрафує за погоду, сьогодні wired no-op і структурно інертний ([`04_02`](04_02_Business_Logic_and_Services), врізка VPD-гейта; погода не мусить читатись хворобою, [`05_05 §7`](05_05_Slashing_and_Risk_Policy)). Сирі RH/тиск (для клімат-оракула, [`02_01 §3.4`](02_01_Hardware_Architecture_and_BOM)) — у періодичному **climate frame** (окремий кадр іншої довжини — формату ще немає, [`03_05 §2.1`](03_05_Hardware_Symmetric_Crypto_and_Security); транзитний 16B-кадр місця не має). Тригер climate frame: кожні N uplink'ів або значна Δтиску (раннє попередження про шторм). Енергія: за TPS22860-гейтом ≈8нА avg ([`02_01 §3.4`](02_01_Hardware_Architecture_and_BOM), [`02_03 §9.6`](02_03_BQ25570_MPPT_Nano_Power)). 🚨 **DCI-guard:** BME280-дані (VPD/RH/тиск) **НЕ** входять у входи Атрактора Лоренца (ті — temp/acoustic; delta_t і vcap з E.63 Z не рухають) → firmware↔backend bit-identity не зачіпається.

**RSSI (Канал 5 — Zero-Energy Фенологія):**

> RSSI не вимірюється Soldier напряму. Значення RSSI (`rssi_byte`) автоматично фіксується на стороні **Queen (Gateway)** при кожному прийнятому пакеті SX1262. Без жодного додаткового датчика на дереві або мікроватів витрат:
>
> - **Взимку** (голе дерево): RSSI ≈ −80 dBm (сигнал майже ідеальний)
> - **Навесні при розпусканні листя**: RSSI падає до ≈ −105 dBm — соковите листя (80% вода) поглинає 868 МГц хвилі
> - **Аналізу на сервері немає**: бекенд лише зберігає `rssi` кадру, індексу листяного покриву не рахує ніхто
>
> Числа −80 / −105 dBm — оцінка: ні польового виміру, ні джерела для них у дереві немає, тож сигналом стану біомаси RSSI поки не є.

---

### 1.5 Phase 1.5 — ⛔ знято разом із пʼєзо (HW.30)

⛔ **Фази 1.5 у циклі Солдата немає з 2026-09-29** — пʼєзо зрізано (⚖️ founder, [`02_01 §6`](02_01_Hardware_Architecture_and_BOM)), і з ним пішли EXTI0/PA0-пробудження, `vibration_detected`, аудіо-вікно TIM2 + ADC-DMA (`MX_TIM2_Init` · `MX_DMA_Init` · `HAL_ADC_ConvCpltCallback`), аудіо-буфери, виклик інференсу й пороги DR13/DR14. Модель, INT8-рантайм і log-mel-контракт лишаються активом без носія на вузлі ([`03_03`](03_03_TinyML_Acoustic_Inference) паркований); HAL-урок вікна (`HAL_ADC_Start_DMA` без злінкованого DMA — HardFault, не `HAL_ERROR`) — `firmware`-гоча #14. ⛔ Не повертати акустику на Солдата: звук — властивість ділянки, а не дерева, і чесний носій, якщо знадобиться, — прилад Королеви ([`00_07`](00_07_Action_Plan_Tracker) HW.52 — далека опція, не план).

---

### 1.6 Phase 2: Bit-Pack (lora_payload[16])

Фаза формує 16-байтний payload для AES-128 (LoRa, post-ARCH.42) і віддає його Фазі 3. **Тут — сама фаза: коли вона біжить і яка критична секція її захищає.**

> 🏠 **One-Home: побайтова розкладка й бітова семантика — НЕ тут.** Wire-структура шифрованого пакета (усі 16 байтів, обидві ери — 16B ECB і 30B CCM rev2.2) — [`03_05 §2.1`](03_05_Hardware_Symmetric_Crypto_and_Security), і саме туди реєстр [`00_06 §2`](00_06_SSOT_Documentation_Standard) призначає байт-позиції. Логіка й пакування самого StatusByte (байт 10) — [`03_04`](03_04_mruby_Lorenz_Attractor). ⚖️ **Присуд про напрямок 2026-09-04 (DOC-T.98):** кільце «дім віддає байт 11 сюди ⊥ реєстр віддає байт-позиції туди» розвʼязано на користь [`03_05 §2.1`](03_05_Hardware_Symmetric_Crypto_and_Security) — його Мета дослівно оголошує «структуру зашифрованих пакетів», тоді як Мета цієї сторінки є «життєвий цикл · переходи сну · ISR», і байтової мапи в ній немає.
>
> ⛔ **Не відновлювати таблицю тут — виміряно й відкинуто.** Поки копій було дві, вони розійшлися на трьох байтах (12/13/14), і **кожна сторона мала свою половину правди**: тут була точна семантика `FwContractReport` і `gossip_ts_lsb`, а в домі — хибне «`Vcap` = напруга суперконденсатора», тобто порушення інваріанта [ARCH.99], який `CLAUDE.md §6` тримає інлайн. Обидві половини зведено в дім тим самим проходом.

Після пакування:

```c
// [FW.28] Атомарне зчитування — критична секція проти PVD/panic-контекстів,
// що читають лічильник. [ARCH.102] Знімок БЕЗ обнулення: споживає лише
// успішна передача (Фаза 4), відніманням знімка.
__disable_irq();
uint8_t acoustic_snapshot = acoustic_events;
__enable_irq();

lora_payload[7] = Soldier_Acoustic_Wire_Value(acoustic_snapshot, time_uncertain);
```

**Насичення acoustic_events (FW.22) та атомарне зчитування (FW.28):** лічильник `acoustic_events` — **`uint8_t`** із saturating increment:
```c
uint8_t acoustic_events = 0;                        // [FW.22] Saturating uint8_t
if (acoustic_events < 255) acoustic_events++;        // Saturating increment (no overflow)
```
При пакуванні — атомарне зчитування (FW.28); споживання перенесено на успішний TX ([ARCH.102](00_07_Action_Plan_Tracker)):
```c
// [FW.28] __disable_irq() guard — критична секція проти читачів з PVD/panic
__disable_irq();
uint8_t acoustic_snapshot = acoustic_events;         // [ARCH.102] без обнулення
__enable_irq();
lora_payload[7] = Soldier_Acoustic_Wire_Value(acoustic_snapshot, time_uncertain); // [ARCH.41-B] сентинел часу
```
FW.22 переміщає захист від overflow на рівень інкременту (тип `uint8_t` фізично не може перевищити 255). FW.28 гарантує, що подія не втрачається між читанням і пакуванням. **[ARCH.102]** Обнулення тут більше НЕ стоїть: доти воно спрацьовувало на кожному проході циклу — до того, як стане відомо, чи кадр узагалі поїде, — тож подія, зафіксована в циклі з відкладеним TX або grace-hello, зникала, а на дроті величина зводилась до 0/1. Тепер лічильник — **ледж**: споживає рівно доставлене (`firmware/common/acoustic_ledger.h`), решта доживає до наступного успішного uplink'а й переживає STOP2 у DR0.

> ⊕ **2026-09-29 ([`00_07`](00_07_Action_Plan_Tracker) HW.30): інкременту вище в прошивці більше немає** — писачем лічильника був інференс, і він пішов разом із пʼєзо. `acoustic_events` завжди 0, тож байт 7 несе 0 або сентинел часу `0xFE` (ARCH.41-B); знімок і леджер у коді лишились; ECB-кадр лишається як є, а CCM-байт віддає пакет wire-rev2.2 ([`03_05 §2.1`](03_05_Hardware_Symmetric_Crypto_and_Security), реалізація [`00_07`](00_07_Action_Plan_Tracker) FW.66).

---

### 1.7 Phase 3: mruby Lorenz Attractor Bio-Contract

```c
mrb_state *mrb = mrb_open();         // ОДНОРАЗОВО при старті
mrb_load_irep(mrb, lorenz_bytecode); // Завантажуємо байт-код

// В кожному циклі:
int arena_idx = mrb_gc_arena_save(mrb);   // Зберігаємо стан GC
mrb_value result = mrb_funcall_argv(mrb, ...);
if (!mrb->exc) {
    lora_payload[10] = (uint8_t)mrb_fixnum(mrb_ary_entry(result, 0)); // ECB: [байт, x, y, z]; CCM: ccm_state віддає сам байт
} else {
    lora_payload[10] = BIO_STATUS_VM_ERROR; // 0x60: status=3=vm_error (НЕ tamper — SLASH-1; наш софт-збій)
    mrb->exc = NULL;
}
mrb_gc_arena_restore(mrb, arena_idx);     // Відновлюємо GC arena
mrb_full_gc(mrb);                         // [FW.55] VM вічна → повний GC щопробудження:
                                          // купа до живого мінімуму ДО сну (не reactive
                                          // OOM→GC→retry). Деталь WHY — коментар main.c + §12.7
```

**Вибір байт-коду при старті:**
```c
// "RITE" і контрольне слово сторінки (SEC.20, §2.3)
if (Flash_Contract_Boot_Usable(&g_ota_flash_ops, 0, FLASH_PAGE_SIZE, &silken_flash_eccd_hits, &live_contract_version)) {
    current_contract_bytecode = (uint8_t*)MRUBY_CONTRACT_FLASH_ADDR; // OTA-оновлений
} else {
    current_contract_bytecode = (uint8_t*)SOLDIER_EMBEDDED_CONTRACT; // вбудований контракт ери (FW.66 S4)
}
```

> Детальна математика Атрактора Лоренца (σ=10, ρ=28, β=8/3, 250 ітерацій) описана в [`03_04`](03_04_mruby_Lorenz_Attractor).

---

### 1.8 Phase 4: AES-128-ECB Encrypt + LoRa TX [post-ARCH.42]

```c
// Anti-Collision Jitter (0-500 ms)
HAL_RNG_GenerateRandomNumber(&hrng, &random_jitter);
HAL_Delay(random_jitter % TX_JITTER_MAX_MS);

// [SEC.21] Слід канарки — 0x57 першим кадром пробудження (чому — врізка ↓)
if (canary_evt_shots > 0u) { /* Device_Event_Build → AES → Lora_Phy_Send; залишок одразу в DR0 */ }

// Mesh Relay (чужий пакет — перед власним)
if (has_mesh_relay) {
    HAL_Delay(Lora_Phy_Send(mesh_relay_payload, 16, LORA_PHY_PREAMBLE_SYMBOLS));
    has_mesh_relay = 0;
}

// Шифруємо власні дані
HAL_CRYP_Encrypt(&hcryp, (uint32_t*)lora_payload, 4, (uint32_t*)encrypted_payload, 1000);
HAL_Delay(Lora_Phy_Send(encrypted_payload, 16, LORA_PHY_PREAMBLE_SYMBOLS));
```

> 🔴 **Кожен `Send` дочікує свого ефіру, перш ніж радіо дістане наступну команду** ([`00_07`](00_07_Action_Plan_Tracker) FW.61): `Lora_Phy_Send` повертає ефір кадру + запас, і саме стільки чекає Фаза 4 — інакше прийом Фази 4.5 обірвав би телеметрію за мікросекунди після старту. 🔴 **І слухає вузол лише через `Lora_Phy_Listen`:** у чипа один параметр довжини на передачу й прийом, драйвер лишає там довжину власного кадру, тож голий `Radio.Rx` після 16-байтного маяка брав би лише кадри до 16 Б (знайдено 2026-12-24). Механізм, носії й стеля — дім профілю [`03_05 §2.1`](03_05_Hardware_Symmetric_Crypto_and_Security) (врізка під airtime-таблицею).

> 🔴 **Кадр услід за кадром, на який Королева відповідає, гине разом із її відповіддю** ([`00_07`](00_07_Action_Plan_Tracker) SEC.21): на hello вона одразу шле маяк, на телеметрію — рефлекс ([`03_02 §5`](03_02_Queen_Gateway_Firmware)), а LoRa напівдуплексна. Тож порядок пробудження: `0x57` — першим (на нього Королева не відповідає), тоді чужий кадр, тоді hello або телеметрія — і вухо; зойк `0x55` — вже після вуха. Після скиду від канарки перші пробудження завжди hello, тож услід за ним не дійшов би жоден із трьох пострілів. Виняток із названою ціною — дрейфовий `0x56` поверх телеметрії ([`03_02 §5а.1`](03_02_Queen_Gateway_Firmware) ③). Порядок пінить `make -C firmware/test soldier`.

**Mesh Relay:** Якщо `has_mesh_relay == 1`, Soldier відправляє чужий зашифрований пакет (зі зменшеним TTL) перед власним. Це забезпечує ретрансляцію для дерев поза прямою видимістю Queen.

#### 1.8а Cold-Temperature TX Deferral (FW.10)

> **Кенозис холодом:** при `temp < -15°C` AND `vcap < 4000 mV` Soldier свідомо пропускає TX-вікно (Should_Defer_TX повертає 1). Підстава стояла на EBFC й іоністорі, яких у вузлі немає (⚖️ П1 · Б3 «тракт», [`01_03 §4`](01_03_Node_Rulings)); предикат лишено без змін (шапка `firmware/common/tx_defer.h`). Поріг температури суворо `<` (не `<=`), тому рівно `-15°C` не вважається холодом — це freeze-contract проти випадкової зміни оператора порівняння.

> 🔴 **[ARCH.99] Vcap-половина кон'юнкції у полі не розрізняє — і це ЧЕТВЕРТИЙ гейт на шині VDDA, чиє виродження доти не було оголошене.** `vcap` тут — той самий `Adc_Vdda_Mv()` ([FW.50](00_07_Action_Plan_Tracker) вище), а шину BQ25570 тримає стабілізованою на 3.3 В ([`02_03 §7`](02_03_BQ25570_MPPT_Nano_Power)), тож `< 4000` істинне завжди, поки buck живий, і предикат зводиться до `temp < -15°C`. Клауза «холодне, але заряджене дерево передає» — рядки таблиці нижче з vcap 4001/5000/5500 — недосяжна за побудовою: **host-тести розрізняють, поле ні.** ⊕ Сусідні три гейти на тій самій шині свою виродженість називають (listen 2800 «вухо відкрите» · fauna 4500 «свідомо fail-closed» · CAD panic-преамбула 4500 «extended-half чесно fail-closed») — цей мовчав, а його заголовок стверджував протилежне. Напрямок безпечний (вузол мовчить там, де міг би передати: втрата зимової телеметрії, не шкода залізу); панічний кадр іде окремою функцією повз цей предикат (⊕ 2026-09-29, HW.30: fauna-гейт пішов із пʼєзо, тож сусідів лишилось два, а панічна функція лишилась без викликача). Присуд ARCH.99 ратифіковано (варіант A — дзеркало в прошивці лишено свідомо; архівний рядок ARCH.99 у [`00_07`](00_07_Action_Plan_Tracker)); відкрита робота — живий Vcap-канал: топологію делеговано 2026-09-27 (TPS22860-гейт, [`02_01 §7.1`](02_01_Hardware_Architecture_and_BOM), тіло — тег `pre-02_01-cut-2026-12-24`), каналу ще немає ([`00_07`](00_07_Action_Plan_Tracker) FW.50) [⊕ 2026-11-27: дільник знято («Архів + поділ») — §1.4 ⊕] [⊕ 2026-12-22: BQ25570 із вузла вийшов (⚖️ Б3 «тракт», [`01_03 §4`](01_03_Node_Rulings)), а виродження стоїть за будь-якого тракту: понад 3900 мВ `Adc_Vdda_Mv` не віддає].

> ⚖️ **На сентинелі «температуру не виміряно» TX НЕ відкладається — ДЕЛЕГОВАНО 2026-10-10** (технічний вибір за мандатом founder-а; провенанс: рекомендація й ратифікація того самого дня, нога [`00_07`](00_07_Action_Plan_Tracker) FW.50 вимагала обрати сторону явно). **Присуд:** `Should_Defer_TX(ADC_TEMP_UNMEASURED_C, …)` = 0. **Підстава:** Vcap-половина кон'юнкції на шині VDDA істинна завжди (ARCH.99 ↑), тож кон'юнкція була б істинна на КОЖНІЙ відмові температурного відліку (читання температури й VREFINT — незалежні), і вузол мовчав би саме тоді, коли кадр — єдиний канал, яким відмова доходить до бекенду (а тишу бекенд читає як смерть енергії, `Tree.silent`). **Ціна:** TX за невідомої температури, а за застряглого каналу — на кожному пробудженні всю зиму: у справжній мороз це ризик браунаут-ресету, не шкода залізу (той самий напрямок, що FW.10 і так приймає вище −15 °C); предикат спільний з ECB-збіркою, де −128 досяжний лише wraparound-ом сміттєвого відліку — такий кадр тепер летить, і ECB-розбір відкидає його межею `SAFE_TEMP_RANGE`, як і раніше. **Найслабша ланка:** поведінка TX у мороз на ESR іоністора не зміряна — процедура — RUNBOOK 3.7, нога — [`00_07`](00_07_Action_Plan_Tracker) FW.50 [⊕ 2026-11-27: нога тепер — стенд холодного першого кадру [`00_07`](00_07_Action_Plan_Tracker) HW.57, машинне застосування з подання «Архів + поділ» §5]. ⊕ 2026-10-27: і не лише в мороз — на паспортному максимумі ESR кадр тягне `VSTOR` під `OK_PROG` уже при +25 °C зі старту нижче ≈ 4.77 В ([`02_03 §12.1`](02_03_BQ25570_MPPT_Nano_Power), рядок ESR). Сентинел пише лише CCM-збірка (`Adc_Temp_Wire_C`, `firmware/common/adc_convert.h`); ECB не латається — там байт є входом ρ Лоренца.

**Граничні випадки** (`firmware/test/test_soldier_logic.c` §FW.10, 14 host-тестів):

| Сценарій | T (°C) | vcap (mV) | Defer? | Тест |
|---------|--------|-----------|--------|------|
| Звичайна робота | +20 | 3500 | ❌ | `test_tx_defer_warm_and_low_vcap` |
| Boundary @ -15°C, low vcap | -15 | 0 | ❌ | `test_tx_defer_boundary_minus15_zero_vcap` (✨ 2026-05-03) |
| Холод -16°C, low vcap | -16 | 3999 | ✅ | `test_tx_defer_minus16_low_vcap` |
| Холод -16°C, threshold vcap | -16 | 4001 | ❌ | `test_tx_defer_boundary_vcap_4001` |
| Холод + battery-backed | -30 | 5000 | ❌ | `test_tx_defer_cold_but_very_high_vcap` |
| Екстремальний холод + battery | -40 | 5500 | ❌ | `test_tx_defer_extreme_cold_high_vcap_battery_backed` (✨ 2026-05-03) |
| Warm -5°C + low vcap | -5 | 1000 | ❌ | `test_tx_defer_warm_minus5_low_vcap` (✨ 2026-05-03) |
| Відмова АЦП: сентинел температури, VDDA 0 | −128 (сентинел) | 0 | ❌ | `test_tx_defer_unmeasured_temp_transmits` (⚖️ 2026-10-10) |

> **Cross-ref:** `00_07 FW.10` — закрито через цю секцію.

---

### 1.9 Phase 4.5: RX Window (OTA + Mesh)

Відкривається **тільки** якщо `vcap_voltage > 2800 mV` (це VDDA, не запас енергії — §1.4) — і лише ПІСЛЯ того, як власний кадр Фази 4 відлетів цілком (§1.8).

```
Radio.Rx(500ms) → Максимум 600ms очікування
       ↓
[якщо lora_rx_flag == 1]
       ↓
AES-128-ECB Decrypt → decrypted_rx_payload
       ↓
Сценарій 0: [0] == 0x9C → маяк часу (Silken_Beacon_Receive) → спати
Сценарій А: decrypted_rx_payload[0] == OTA_MARKER (0x99)
  → Валідація мінімального розміру (>= 6 байт)
  → chunk_idx, total_chunks (big-endian); chunk_idx ≥ total_chunks (і total = 0) — шум
  → total-mismatch streak (3 поспіль чужих total → wipe мертвої кампанії) [FW.53]
  → Bounds check: offset + chunk_size <= 1024
  → Dedup check: ota_chunk_received[chunk_idx]
  → memcpy → ota_buffer[]
  → Якщо всі чанки → чекати трейлер печатки 0x9B (7 блоків; номер поза 1..7 чи total = 0 — шум,
    чужий total — той самий streak) → Ota_Seal_Try_Finalize:
    CRC32 (хвіст wire-потоку: OtaPackagerService паддить bytecode до
    (len+4) % 11 == 0 і додає CRC32 BE — §4.6) + Ed25519-печатка під KPUB
    (FW.23, [`03_06 §4`](03_06_Factory_Flashing_and_Key_Provisioning))
    → версія > high-water 0x15 (SEC.20 anti-rollback, строго `>`)
    → Write to Flash → commit high-water → NVIC_SystemReset()

Сценарій Б: incoming_lora_size == 16 (Mesh Relay)
  → TTL > 0?
  → incoming_did == tree_did? → break (власне відлуння)
  → recent_mesh_dids[3] check (anti-pingpong, FW.21: 3 слоти DR8/DR9/DR11)
  → Decrement TTL → Re-encrypt → store mesh_relay_payload
  → has_mesh_relay = 1
```

#### Проблема Рандеву та Поточне Рішення

> **Проблема Рандеву (Rendezvous Problem):** Якщо Солдат прокинеться і "вистрілить" пакетом, а приймач у цей момент перебуває в STOP2, пакет розчиниться в ефірі. SX1262 у режимі RX споживає ~4.5 мА: безперервний прийом вичерпав би елемент класу LS 14500 (2.6 А·год; елемент вузла ще не обрано) за ≈ 24 доби.

**Поточне рішення** складається з двох механізмів:

1. **Queen Always-On:** Королева має зовнішнє живлення (сонячна панель / акумулятор) і **ніколи не спить**. Її SX1262 завжди у `Radio.Rx(LORA_RX_INFINITE)`. Будь-який Солдат у радіусі 150–200 м може передати дані в будь-яку секунду — Королева слухає весь час, крім власних передач (маяк, OTA, команди) і глухих вікон LTE-флашу, де слабкий кадр губиться ([`02_05 §7`](02_05_Queen_Hardware_and_Starlink)). Це вирішує Рандеву для прямої видимості.

2. **Post-TX RX Window (600 мс):** Солдат після власного TX слухає ефір протягом 600 мс (`LORA_RX_LOOP_MS`), але **тільки** якщо `vcap > 2800 mV`. Це вікно дозволяє:
   - Прийом OTA-чанків від Королеви ("Рефлекторний Постріл")
   - Прийом mesh-пакетів від інших Солдатів для ретрансляції

**Обмеження:** Mesh relay між Солдатами працює **стохастично** — лише якщо два Солдати випадково мають перетин TX/RX вікон. Без синхронізації годинників (FW.20) та TDMA (ARCH.26) це ненадійно.

**Цільова архітектура (TRL 7+)** — три рівні Рандеву:

| Рівень | Механізм | Статус | Задача |
|--------|----------|--------|--------|
| L1: Зона Королеви | `Radio.Rx(LORA_RX_INFINITE)` — Queen завжди слухає | ✅ Реалізовано | — |
| L2: Синхронні Вікна (TDMA) | RTC-координоване пробудження: кожні N хвилин, ~2 сек RX. Queen beacon → Time Sync → спільний розклад | 🟡 Host-half (2026-07-02): слот-розкладка у маяку + parse + математика вікон/слотів (`common/tdma_schedule.h`, wire-дім [`03_02 §5а.2а`](03_02_Queen_Gateway_Firmware)) INERT за `ARCH26_TDMA_ENABLED`; фліп — за передумовами детермінованості й пускачем потреби ARCH.26 (🌿, ⚖️ 2026-12-19: `ts_frac`, флаш поступається вікнам, місткість слотів — і колізій зі зсувом періоду забагато; армінг WUT SEC.15/FW.49 — умова можливості, не пускач). Енерго-політика ролей — ⚠️-блок нижче | [ARCH.26](00_07_Action_Plan_Tracker), [FW.20](00_07_Action_Plan_Tracker) |
| L3: CAD Preamble Detection | SX1262 `Radio.StartCad()` — короткий «нюх» ефіру на LoRa-преамбулу, **прив'язаний до TDMA-вікон L2 / грубого інтервалу** (НЕ щосекунди — див. ⚠️ нижче). Миттєвий PANIC (з HW.30 без викликача — транспорт лишено для [`00_07`](00_07_Action_Plan_Tracker) HW.52) ініціює **відправник** через extended-preamble (preamble sampling), а не постійний RX приймача. | 🟡 Host-half (2026-07-02): роль-гейтований нюх + «останній зойк» PANIC (973 симв @SF9, дворівневий V_cap-гейт + обов'язковий restore-8) — математика/пороги `common/cad_sniff.h`, глю INERT за `ARCH26_CAD_ENABLED` (окремий від L2-гейта); фліп — тим самим пускачем ARCH.26 (🌿, ⚖️ 2026-12-19), @ T_sniff + PPK2 CAD-профіль. Енерго-double-bind → [`02_03 §9.10`](02_03_BQ25570_MPPT_Nano_Power) | [ARCH.26](00_07_Action_Plan_Tracker) |

> **⚠️ Енергетична корекція CAD (2026-05-28; рахована проти харвесту EBFC й іоністора, яких у вузлі немає, — на елементі не перераховано, [`00_07`](00_07_Action_Plan_Tracker) ARCH.26):** «прокидатися ~2 мс щосекунди» **недооцінює вартість** і енергетично нежиттєздатне для µW-вузла на EBFC. Реальний цикл — не лише радіо: wake MCU зі STOP2 → init SPI → конфіг SX1262 на CAD → очікування результату → знову сон. Активна фаза ≈ кілька мс при ~5 мА (MCU+SX1262), тобто десятки–сотні µJ **на один цикл**. ×86,400 циклів/добу → одиниці джоулів/добу, що **багатократно перевищує** і добовий харвест EBFC, і запас EDLC (½·0.47F·3.3² ≈ 2.56 J). Тому CAD НЕ можна робити щосекунди: правильно — CAD **у синхронних TDMA-вікнах L2** (кожні ~15 хв) або з грубим інтервалом; для миттєвого PANIC — **відправник** подовжує преамбулу довше за період сну приймача (LoRa preamble sampling), і низько-duty-cycle CAD-приймач її зловить. Живі рішення CAD — [`02_03 §9.10`](02_03_BQ25570_MPPT_Nano_Power): нюхає лише Провідник, baseline-пара 3 с ↔ 4 с.

> **⚠️ Та сама арифметика обмежує і L2-вікна (host-half знахідка, 2026-07-02):** суцільний RX у кожному вікні — 2 с × ~4.5 мА × 3.3 В ≈ **30 мДж/вікно**, ×96 вікон/добу (15-хв період) ≈ **2.9 Дж/добу** — у рази більше добового EBFC-харвесту. [⊕ 2026-12-19: предмети, проти яких рахувались ця арифметика, CAD-корекція вище й мотивація Проблеми Рандеву, зняли присуди — харвест EBFC зняв П1, EDLC-накопичувач — Б3 «тракт» ([`01_03 §4`](01_03_Node_Rulings)); на первинному елементі не перераховано — TDMA-нога [`00_07`](00_07_Action_Plan_Tracker) ARCH.26, перерахунок — коли вона прокинеться.] Тому L2-розклад НЕ означає «всі слухають»: **політика ролей** — повний RX у вікні дозволений лише **Провіднику** (ARCH.27, надлишок енергії); рядовий Солдат використовує розклад як **TX-таймінг** (slotted uplink — слот `DID % slot_count`, примітив для FW.27-A ACK-aggregation) і як каденцію майбутнього **L3 CAD-нюху** (~сотні µJ/вікно ≈ десятки мДж/добу — вміщається). Wire-формат розкладки (байти 5..8 маяка) + стеля фазової точності ±1 с + `ts_frac`-апгрейд — [`03_02 §5а.2а`](03_02_Queen_Gateway_Firmware) (один дім, тут не дублюється).

---

### 1.9.1 Mesh Relay Anti-Pingpong Algorithm [DOC.2]

> **SSOT:** алгоритм описано тут; персистенція кешу — у §2 (RTC Backup Domain Layout, регістри `DR8 / DR9 / DR11`).

Mesh-relay у §1.9 повторює прийнятий 16-байтний шифрований пакет від іншого Солдата, але **тільки якщо** його DID не "вже бачили" у недавньому минулому. Без цього два Солдати у радіусі прямої видимості один одного утворюють `pingpong`-цикл (TTL зменшується до 0, але кожна сторона ретранслює ту саму DID нескінченно за рахунок дрейфу годинника).

> **⚠️ Передумова (per-device crypto):** релей розшифровує чужий пакет → `TTL--` → перешифровує — коректно лише за **спільного** LoRa-ключа (ECB-ера). **CCM-ера (FW.2 (в), 2026-07-03): Сценарій Б гейтовано `#if !FW2_CCM_ENABLED`** — телеметрія/panic сусідів = air-кадри (30B rev2.2) на per-device session-ключах (гинуть на RX-guard до декрипту), TTL живе у ciphertext → **star-only прийнято** (ухвала гейту (а), [`03_05 §2.1`](03_05_Hardware_Symmetric_Crypto_and_Security)); mesh повертається лише з wire-rev3-класом (cleartext TTL/адресація + opaque pass-through) → [`00_07` — ARCH.43](00_07_Action_Plan_Tracker) (mesh-вісь).

> **⚠️ Стеля масштабу (незалежна від crypto-ери):** «>1000 дерев через одну Queen» mesh НЕ дає навіть в ECB-ері: (1) `DEFAULT_TTL=3` → ≤3 хопи ≈ ~450–600 м ефективного радіусу; (2) один relay-буфер store-and-forward — релей повторює кадри поштучно, агрегації немає; (3) Queen CIFO — 50 слотів на ~100 (стеля ~200) Солдатів, переповнення без uplink за ≈ 46 (23) хв при каденсі 1,54 год сценарію C ([`02_05 §2.1`](02_05_Queen_Hardware_and_Starlink)). Масштаб до тисяч дерев = більше Queen, не довший mesh ([`00_07` — ARCH.1](00_07_Action_Plan_Tracker) fractal L2 / ARCH.10 Q2Q).

> 🔬 **Math-обґрунтування TTL-глибини (ARCH.74, Monte Carlo — `tools/mesh/ttl_flood_monte_carlo.py`; N=100 [1 Королева always-on + 99 Солдатів], disk-радіо-модель r=150 м/1 км² кластер, q∈{0.20,0.25,0.30} одночасних відмов, TTL 1..7, 10⁴ реалізацій/топологію RGG+ER):** на **реалістичній просторовій топології (RGG)** `P_delivery` НІКОЛИ не досягає цілі 0.99 у межах TTL≤7 для жодного q (TTL=3: ≈0.27–0.29 · TTL=5 [=`PANIC_TTL`]: ≈0.51–0.59 · TTL=7: ≈0.64–0.74); ER null-модель (та сама щільність, БЕЗ просторової локальності) досягає порогу лише при q≤0.25/TTL=5, і не досягає його НІКОЛИ при q=0.30. 🔑 **Кількісно підтверджує стелю масштабу вище:** брак «довгих» ребер у фізичному radio-graph (на відміну від ER) робить глибший TTL недостатнім лікуванням — лік і далі fractal L2/більше Queen, не довший TTL. ⚠️ **Це НЕ виправдання живих `PANIC_TTL=5`/`DEFAULT_TTL=3`** — той шлях у CCM-ері, після фліпу FW.2, star-only (передумова вище: CCM-ера робить Сценарій Б мертвим `#if !FW2_CCM_ENABLED`); ці числа — ARCH.43-readiness math-фундамент для mesh, який повертається post-TRL 6 разом із wire-rev3. Ідеалізації (isotropic disk-радіо без крон-затінення/рельєфу, рандомізовані щореалізації позиції) названі в докстрінгу скрипта — результати є оптимістичною верхньою межею, не польовою валідацією. Percolation-теорія (`q_c`/Markov) лишається Open Research ([`06_08`](06_08_Resilience_and_Failover_Policy)).

**Структура кешу (LIFO, 3 слоти, FW.21):**

| Слот | RTC регістр | Заповнюється коли |
|------|-------------|-------------------|
| `recent_mesh_dids[0]` | `DR8` | LIFO push — найновіший acceptance |
| `recent_mesh_dids[1]` | `DR9` | shift з [0] |
| `recent_mesh_dids[2]` | `DR11` | shift з [1] (eviction) |

> **Чому 3 слоти, а не 8 (як було у v1.x):** EMA-блок `FW.21` ([§13](#-13-ema-exponential-moving-average-на-soldier--fw21-)) забрав DR10/DR12 під `delta_t_x100` і запакований `vcap_x10` (стан `soldier_ema`). Скорочення кешу до 3-х слотів вистачає для типової щільності 2-3 сусідні Солдати в радіусі — більше слотів давало б маргінальний appendix, але блокувало EMA.

**Псевдокод (виконується у фазі 1.9, гілка "Сценарій Б: Mesh Relay"):**

```text
on_lora_rx(payload, did_from_packet):
    if ttl <= 0:                              return  # видалити: пакет догорів
    if did_from_packet == tree_did:           return  # власне відлуння
    for slot in 0..2:                         # anti-pingpong cache
        if recent_mesh_dids[slot] == did_from_packet:
            return                            # вже ретранслювали → drop
    # acceptance: записуємо у LIFO (slot[2] витісняється)
    recent_mesh_dids[2] = recent_mesh_dids[1]
    recent_mesh_dids[1] = recent_mesh_dids[0]
    recent_mesh_dids[0] = did_from_packet
    decrement(ttl)
    re_encrypt(payload)                       # AES-128-ECB з нашим ключем [post-ARCH.42]
    has_mesh_relay = 1                        # → буде відправлено у фазі 4
    persist_to_rtc(DR8, recent_mesh_dids[0])
    persist_to_rtc(DR9, recent_mesh_dids[1])
    persist_to_rtc(DR11, recent_mesh_dids[2])
```

**Властивості:**
- **LIFO eviction** замість FIFO/LRU обрано через простоту (3 mov-операції замість циклу пошуку).
- **Persistence через сон:** кеш лежить у RTC backup domain, а той живий і в STOP2, і в цільовому Standby. 🔴 **Другий стан — «знеструмлення при живому RTC Backup» — у НАШОМУ залізі не існує:** окремого VBAT-джерела під backup-домен немає (coin cell у BOM Солдата відсутній), домен живиться від того самого buck'а, тож будь-яка справжня втрата живлення є full power-loss і кеш скидається у нулі — дзеркало [§13.3](#133-persistence--rtc-backup-registers-dr10--dr12-packed) («при втраті живлення RTC backup domain очищається → cold-start»). Розрізняти два стани має сенс лише як опис МОЖЛИВОСТІ кремнію, не нашої плати. При full power-loss — захист від ретрансляції власних пакетів = порівняння `did_from_packet == tree_did`, де `tree_did` деривується з UID на кожному boot ([§7](#-7-did-derivation-імя-з-кремнію), FW.54 — у RTC DID зберігати нічого; DR7 відтоді — маркер пробудження Standby, §2).
- **Невразливість до DID-spoofing у короткому вікні:** якщо зловмисник інжектує пакети з DID реального сусіднього дерева, перший пройде, але всі наступні будуть drop'нуті. Atttacker мусить сатурувати весь radio space — ⊕ з HW.30 цього не показує ні `acoustic_events` (завжди 0), ні panic-TX (SEC.10; викликача немає).

---

### 1.10 Phase 5: Deep Sleep — ціль Standby з RTC на LSE без SRAM2 (⚖️ 2026-10-05); відвантажено — STOP2

> ⚖️ **Ціль сну — Standby з RTC на LSE (low drive), без утримання SRAM2: ратифіковано founder 2026-10-05** (поправка Сценарію C; повна форма — врізка «⚖️ Режим сну» [`02_03 §9.8`](02_03_BQ25570_MPPT_Nano_Power), трекер — [`00_07`](00_07_Action_Plan_Tracker) FW.54). Серед режимів, що тримають BOR і RTC на LSE, клас ≈ 300 нА дає лише він (≈ 0.31 µA на 3.3 В — різниця рядків DS13105 Табл. 49; окремого рядка паспорт не має). **Відвантажена прошивка до фліпу FW.54 спить у STOP2** (`HAL_PWREx_EnterSTOP2Mode`, 1.07 µA). Шлях Standby — за гейтом `FW54_STANDBY_ENABLED` (0): рішення «пробудження зі Standby ⊥ холодний старт» за C1SBF і власним одноразовим маркером пробудження (DR7, §2; до FW.66 (Б) · S5 — маркер DR19 стану Лоренца) та порядок входу — `firmware/common/standby_wake.h` (host-тест `make -C firmware/test standby_wake`), проводка — `firmware/soldier/main.c` (гілка на старті, обидва місця сну — цикл і PVD), compile-lane `hal_check_ccm` збирає її увімкненою проти WL-HAL (зроблено 2026-10-05). **Фліп чекає трьох умов:** ⚖️ RAM-стану FW.54 — без нього RAM-only лічильники пробуджень і `soldier_unix_ts` щопробудження стартували б з нуля, і прохання синхронізації замовкло б (⊕ живий набір — у RTC, ⚖️ founder 2026-10-13, §2.3.2; лишились сторожі на wall-мітках, яких гейтує календар на кремнії, [`03_02 §5а`](03_02_Queen_Gateway_Firmware), і відкладений OTA-буфер); пін-мапи ключів навантажень (`.ioc`, FW.46); виміряного сну на стенді (RUNBOOK 3.1). ⚖️ **Сам фліп — гейт першого польового деплою: ДЕЛЕГОВАНО 2026-10-06** (подання 2026-10-05, рекомендація «так» незмінна; founder того дня делегував ратифікацію відкритих присудів за рекомендацією). **Підстава** (як подано): у відвантаженому STOP2 на 15 µW обидві ери кадру за метаболічною підлогою вже на моделі — wire-GP сідає на підлогу гомеостазу, SCC ≈ 0.89/дерево/рік (−93.5 %, [`02_06`](02_06_Unit_Economics_and_BOM), SCC-rate модель), тобто поле зі STOP2-прошивкою мінтить на підлозі незалежно від CCM-розвилки [`ARCH.8`](00_07_Action_Plan_Tracker). [⊕ 2026-12-24: мінт SCC знято зрізом W1 (⚖️ 2026-12-04, [`01_03 §4`](01_03_Node_Rulings)), тож SCC-числа тут — стан до нього; гейт поля стоїть ([`00_07`](00_07_Action_Plan_Tracker), рядок 🚦).] **Ціна** (як подано): перший field-deploy чекає ще й трьох умов фліпу ([`03_01 §1.10`](03_01_Firmware_Lifecycle_and_DMA): ⚖️ RAM-стану · пін-мапа `.ioc` · виміряний сон). **Найслабша ланка** (як подано): 300 нА — число моделі; канонна оцінка сну після фліпу (≈ 0.31 µA + радіо ≈ 50 нА) лишає CCM-ері ≤ 40 нА запасу стоку, тож фліп необхідний, але для CCM може виявитись недостатнім — вирок дає стенд. ⊕ **Дописано при ратифікації — не частина купленого:** (а) подання питало «як FW.2-фліп» і лише відсилало до його піна — «rollback до поля = хвилини, після = SWD-візити на статичний KEYL» ([`00_07`](00_07_Action_Plan_Tracker), рядок 🚦; ⊕ з 2026-11-21 рядок 🚦 — лише вказівник, а правило FW.2 «фліп ДО першого field-deploy … rollback до поля = хвилини» несе чекліст фліпу FW.2 у [`03_05`](03_05_Hardware_Symmetric_Crypto_and_Security), п. (а); KEYL-половину — пін активації FW.17, [`03_05 §3.8`](03_05_Hardware_Symmetric_Crypto_and_Security)); для сну це розгортається так: режим — константа компіляції C-образу (`FW54_STANDBY_ENABLED`), а OTA латає лише mruby-байткод (печатка — [`03_06 §4`](03_06_Factory_Flashing_and_Key_Provisioning)); BFU, що верифікував би C-образ при старті, ще немає (SEC.24 ⚪), а будь-який локальний завантажувач потребує доступу до плати; на L1-пілоті SWD-запис заборонено, і вихід у L0 стирає Flash разом із ключами (RUNBOOK 1.3), а після L2 «C-firmware замерзає назавжди» (RUNBOOK, нота pre-L2) — тож фліп після поля коштує візиту до кожного вузла. (б) Усі три умови вже стояли на шляху до поля: FW.2-фліп — гейт поля (той самий пін), а фліп сну — пʼята передумова розвилки ARCH.8, що його гейтує [⊕ ⚖️ 2026-11-27: розвилку з пʼятою передумовою знято — [`03_05`](03_05_Hardware_Symmetric_Crypto_and_Security) (ґ) ⊕; присуд про режим сну стоїть]; новизна присуду — гейт більше не залежить від того, як розсудять розвилку. (в) Числа подання відтворено моделлю: «обидві ери за підлогою» — `m` 0.000 / 0.000 (`tools/firmware/tx_cadence_budget.rb i_stm32_sleep_na=1070`), «≤ 40 нА» — на 0.31 µA + 50 нА (`i_stm32_sleep_na=360`). (г) Найслабшу ланку зміряно точніше: «радіо ≈ 50 нА» — це сон радіо в cold start ([`02_03 §9.6`](02_03_BQ25570_MPPT_Nano_Power)), а `Radio.Sleep()` ставить `WarmStart = 1` (`firmware/extern/subghz-phy/radio_driver/radio.c`), тобто ≈ 140 нА: на ≈ 0.45 µA CCM уже за підлогою (бракує 92 нА — `i_stm32_sleep_na=450`). Після пробудження зі Standby `main()` ініціалізує радіо наново, тож утримання конфігурації там нічого не купує — лік: cold start на сайтах сну радіо в Standby-збірці ([`00_07`](00_07_Action_Plan_Tracker) FW.54, 🤖-нога). Тим самим ревʼю знайдено гірше й виправлено в коді 2026-10-06–07: на шляхах морозу (FW.10 — `goto` повз сон), низького vcap (прослуховування Фази 4.5 пропущене разом зі сном) і зойку OTA (FW.27-B — TX після сну) радіо засинало в STDBY_RC, 0.7 мА проти 140 нА (DS13105 Табл. 28); тепер на шляхах циклу сон радіо один — на вході у Фазу 5 (другий сайт — PVD-колбек, теж зі Standby), приймач наприкінці вікна гасить `Radio.Standby()`, бо `Set_Sleep` радіо приймає лише зі Standby (RM0461 Rev 11 §4.8.3; код до виправлення, найімовірніше, засинав і на звичайному шляху з живим приймачем — 4.82 мА), а інваріант стереже `make -C firmware/test standby_wake`. Історія цілі: документ спершу декларував STOP2 2.1 µA, з якими баланс ішов у мінус навіть на +14 dBm SF9 ([`02_03 §9.5`](02_03_BQ25570_MPPT_Nano_Power)), потім — «STOP2 RTC-only 300 нА» через біт `RRSTP`, і цей механізм на WL не існує (нота нижче).

> 🔴 **Механізм `PWR.CR1 RRSTP=1` у STOP2 на STM32WLE5 не існує — спростовано первинкою 2026-10-05** ([`00_07`](00_07_Action_Plan_Tracker) FW.54). `PWR_CR1` WL несе LPMS · SUBGHZSPINSSSEL · FPDR · FPDS · DBP · VOS · LPR і біта `RRSTP` не має (`firmware/extern/cmsis-device-wl/Include/stm32wle5xx.h`); `PWR_CR3_RRS` керує утриманням SRAM2 лише в **Standby**, а в STOP2 SRAM1 і SRAM2 зберігаються завжди (DS13105 Rev 12, опис режимів). Тож у STOP2 «−800 нА» взяти нізвідки: паспорт дає Stop2 (+RTC) 1.07 µA при 3 В і 25 °C, а клас ≈ 300 нА — це Standby без SRAM2, де VCORE вимкнено й пробудження йде через reset (числа й обидва прочитання ланцюга — врізка під Сценарієм C [`02_03 §9.6`](02_03_BQ25570_MPPT_Nano_Power)). Інвентар §2.3.1 уже написано під цю семантику — він вважає втраченим увесь RAM-стан, не лише SRAM2. Прошивка входить у STOP2 (`HAL_PWREx_EnterSTOP2Mode` у `firmware/soldier/main.c`), тож ціль цієї секції без зміни режиму недосяжна; який режим брати — ⚖️ FW.54. ⊕ Ратифіковано 2026-10-05: Standby без утримання SRAM2 (абзац «⚖️ Ціль сну» цієї секції), фліп — FW.54.

```c
// ЦІЛЬОВИЙ сон — Standby (⚖️ 2026-10-05). VCORE вимкнено: SRAM1 гине завжди, SRAM2 — бо RRS = 0;
// пробудження = reset, тобто main() з початку. До фліпу FW.54 відвантажена прошивка спить у STOP2
// (HAL_SuspendTick → HAL_PWREx_EnterSTOP2Mode(PWR_STOPENTRY_WFI) → продовження після WFI).
// Імена API — з вендорованого stm32wlxx-hal-driver (не L4: там SRAM2-функції звуться інакше).

// 1. Стан, що мусить пережити сон, — у RTC Backup Domain (DR0..DR19, §2) і Flash-KV (група C, §2.3.1)
HAL_RTCEx_BKUPWrite(&hrtc, RTC_BKP_DR0, Soldier_Dr0_Word()); // усі 6 полів DR0 одним пакувальником (§2, soldier_dr0.h)
HAL_RTCEx_BKUPWrite(&hrtc, RTC_BKP_DR1, last_wakeup_timestamp);
// ... DR2..DR19 (mesh state, EMA, Lorenz state ECB-збірки — розкладка §2)
// 1а. Маркер пробудження — першим кроком Silken_Standby_Enter, ПІСЛЯ стану (DR7, §2; FW.66 (Б) · S5)
HAL_RTCEx_BKUPWrite(&hrtc, RTC_BKP_DR7, SILKEN_STANDBY_WAKE_MAGIC);

// 2. Ключі навантажень: у Standby GPIO рівня не тримають — його тримають pull-и PWR (APC); `ON` обох TPS22860
//    тримає ще й зовнішній pull-down (02_01 §3.1, ⚖️ 2026-11-08) — єдиний, коли MCU без живлення
HAL_PWREx_EnableGPIOPullDown(PWR_GPIO_x, PWR_GPIO_BIT_y); // кожен load-switch — вимкнено; пін-мапа — .ioc (FW.46)
HAL_PWREx_EnablePullUpPullDownConfig();                   // APC = 1

// 3. Клас 300 нА: SRAM2 без утримання; будить RTC WUT на LSE (low drive — кварц поз. 17, ⚖️ 2026-10-05)
HAL_PWREx_DisableSRAMRetention();  // PWR_CR3_RRS = 0 (біта RRSTP у WL немає — нота вище)
__HAL_PWR_CLEAR_FLAG(PWR_FLAG_WU); // стара wake-подія не дала б заснути
// Watchdog: IWDG у Standby ЗАМОРОЖЕНО (option byte IWDG_STDBY=0, SEC.15) — нота нижче
HAL_PWR_EnterSTANDBYMode();        // повернення — лише через reset

// Після reset — ПЕРША дія main() (разом із RCC_CSR, FW.59): C1SBF знімається й гаситься
const uint8_t boot_from_standby = (__HAL_PWR_GET_FLAG(PWR_FLAG_SB) != 0U);  // C1SBF
__HAL_PWR_CLEAR_FLAG(PWR_FLAG_SB);                                       // знімається через C1CSSF
// … після HAL_PWR_EnableBkUpAccess: пробудження = C1SBF AND цілий маркер (standby_wake.h)
woke = Silken_Wake_From_Standby(boot_from_standby, HAL_RTCEx_BKUPRead(&hrtc, RTC_BKP_DR7));
HAL_RTCEx_BKUPWrite(&hrtc, RTC_BKP_DR7, 0u);   // маркер одноразовий
/* відновлення з DR0..DR19 і Flash-KV — замість продовження після WFI (споживач — живий набір, §2.3.2) */
```

**Що ціль коштує і що в ній гине (Standby без SRAM2):** гине весь SRAM — OTA-буфер збирання, RAM-only лічильники, scratch RX/TX; виживає увесь DR0..DR19 (mesh-кеш `recent_mesh_dids`, EMA, Lorenz-стан ECB-збірки, маркер пробудження DR7 — §2 канонічна таблиця) і Flash-KV. Повний інвентар трьох груп + key→поле map того, що рятувати, — §2.3.1; що мусить пережити сон і **не** влазить у RTC, іде у Flash-KV (§2.3) або в реклемований RTC (§2.3.2), і вибір між ними та SRAM2-retain — ⚖️ RAM-стану FW.54 (у Standby утримання SRAM2 коштує ≈ 0.18 µA, тобто ≈ 4.3 мДж/год з VSTOR за η_buck 0.5, DS13105 Табл. 49). Виграш проти STOP2: (1.07 − ≈ 0.31) µA × 3.3 В × 3600 с / η_buck 0.5 ≈ 18 мДж/год. Ціна (повна форма — [`02_03 §9.8`](02_03_BQ25570_MPPT_Nano_Power)): reset на кожному пробудженні — clock tree, AES, радіо, mruby щоразу, — тож кожен WUT-тик енерговоріт FW.50 платить повний старт. ⚠️ «~800 нА → 19 мДж/год» — різниця STOP2 → Standby, а не ціна SRAM2.

> ⚠️ **Аналог АЦП у циклі живе лише в дужці навколо читань** (FW.54 · FW.70; дефект знайшли адверсари 2026-12-06): Stop 2 скидає АЦП разом з усією периферією поза переліком RM0461 Rev 11 §5.4.9 («The content of all other peripherals is reset and must be reprogrammed»; Табл. 37 — ADC «–» у Stop 2), тож після кожного пробудження немає ні конфігурації `MX_ADC_Init`, ні такту, ні калібрування (§16.3.3: «The calibration factor is lost in the following cases: … The ADC peripheral is reset»). Ініціалізований лише на старті, АЦП після першого пробудження на mini лишався б без такту (ADCSEL у дереві не задає ніхто) — читання відмовляли б, vcap = 0, і RX-вікно (гейт `vcap_voltage > VCAP_LISTEN_THRESHOLD`) не відкрилось би більше ніколи; на кремнії зі STOP2 ще не прокидався жоден образ, тож цього ніхто не бачив. Гасити аналог перед сном велить §16.9, Note (TSEN/VREFEN — «must be disabled» перед будь-яким Stop), радить §16.3.2 (регулятор), а §5.4.9 каже і «ADC, temperature sensor and VREFBUF buffer can consume power during Stop 2 mode, unless they are disabled before entering this mode», і «All the peripherals that cannot be used in Stop 2 mode are powered down» — чи є витік, вирішує A/B нижче; `HAL_ADC_Stop` знімає лише ADEN. Тому два читання Фази 1 (§1.4) стоять у дужці: `Soldier_Adc_Power_Up()` — `HAL_ADC_Init` з ручки в RESET (такт, конфігурація, регулятор із паузою tADCVREG_STUP) · калібрування · шляхи TSEN+VREFEN · `HAL_Delay(1)` (1–2 мс: `HAL_ADC_ConfigChannel` чекає стабілізації лише за TSEN, за VREFEN — ні, а з VREFINT рахуються vcap і опора температури); `Soldier_Adc_Power_Down()` — `HAL_ADC_DeInit`: зупиняє й вимикає АЦП, гасить регулятор і TSEN/VREFEN і лишає ручку в RESET, бо засувку `HAL_ADC_STATE_ERROR_INTERNAL` (тайм-аут ADRDY чи калібрування) знімає лише він — з нею `HAL_ADC_Init` мовчки пропускав би конфігурацію на кожному наступному пробудженні. Дужка — пряма лінія й закривається раніше за будь-який шлях у Фазу 5, тож ні гілка STOP2, ні Standby-гейт, ні `goto` морозу її не оминають; на старті аналог гаситься до озброєння PVD (у логера — ще до вікна консолі, ⊕ 2026-12-23), тож кома PVD на старті спить без нього, а калібрування на старті немає ні в Солдата, ні в логера — його робить дужка. Носій — `make -C firmware/test standby_wake`: рівно по одній дефініції, тіла — дослівно ці оператори, `hadc` — лише в `Soldier_Adc_Read`, `Logger_Adc_Sum` і тілах дужки, обидва виклики в циклі Солдата — не під `#if`, а логер (⊕ 2026-12-23) — `Logger_Measure` рівно «`Power_Up` → `PotDendro_Sense` → `Power_Down`» і `Power_Down` першим оператором `Logger_Boot`; жодного входу в сон із живим аналогом (від `MX_ADC_Init` і від `Power_Up` до `Power_Down`), кожен `Soldier_Adc_Read(` у дужці, без розгалужень у ній. Сон власного циклу логера (за гейтом, §12.4) судить окремий прохід того самого піна: тіла й однорядкові руки циклу — рівно задані оператори, писач WUTR і WUTE один, дефолт гейта — 0. ⚠️ Стелі: піни читають текст, не кремній; пропущена `Power_Down` видна лише струмом, а звертання до `hadc` поза дужкою відмовляє (після `HAL_ADC_DeInit` і після пробудження АЦП без такту) і засуває ручку — отруєний і наступний цикл; PVD-кома, що перервала б дужку посередині, засинає з аналогом. Решту того, що Stop 2 скидає чи застигає, повертає блок пробудження STOP2: тіньові регістри календаря (RTC зберігається, але після сну RM0461 §30 велить скинути RSF і дочекатися копії, а після скиду — дочекатися, бо скид сам гасить RSF; обидва робить `Silken_Rtc_Resync` — першим кроком після пробудження й першим за згенерованими `MX_*_Init` на старті) · RNG · такт AES до CRYP · SPI радіо (з ручки в READY `HAL_SUBGHZ_Init` радіо не скидає й не говорить із ним; чи скидає Stop 2 сам SPI, джерела розходяться — повторний ініт правий в обох випадках) · шина BME280; PVD, що будить і зі STOP2, відновлює SPI радіо до свого сну. Інвентар пінить той самий носій (гоча `firmware` #33). Скільки дужка знімає зі STOP2-floor, у дереві немає, і одне число заміру дня плати її не приймає: бази в нього немає, а образ без WUT спить після першого циклу, тож відновлення після пробудження там не виконується. Приймання — A/B струму на STOP2-збірці (рядок 3.1 `firmware/scripts/bench/RUNBOOK.md`; у Standby АЦП знеструмлений, і різниця там нульова) і перший вимір після сну з армованим WUT (нога циклу FW.70).

> **IWDG заморожено у STOP2 (SEC.15 — 📐 freeze-rationale):** За замовчуванням Independent Watchdog тактується LSI і **продовжує лічити у Stop**; max період ~32.7 с (LSI 32 kHz / prescaler 256 / reload 4095). Soldier спить між energy-sufficient циклами значно довше (`delta_t` до ~18 год), тож незаморожений пес дав би **spurious reset посеред сну** = позаплановий повний reboot (марна енергія + збита RTC-WUT-каденція + втрата OTA-буфера збирання й RAM-only лічильників). Тому factory flashing виставляє option byte **`IWDG_STOP=0`** (freeze у Stop; `IWDG_STDBY=0` — у цільовому Standby, ⚖️ 2026-10-05, операційний саме він) — заскриптовано поряд з RDP у `firmware/scripts/bench/01_option_bytes.sh` (чекліст RUNBOOK §1.2) і пишеться самим фабричним конвеєром `factory:execute` перед RDP ([`03_06 §2`](03_06_Factory_Flashing_and_Key_Provisioning), STEP 2 d). Заморожений пес **не входить** в енергобюджет сну — ні STOP2, ні цільового Standby (звідси ціль ≈ 300 нА вище). Свідомий side-path: PVD-кома (`HAL_PWR_PVDCallback`) теж спить у STOP2 — freeze дозволяє їй тривати, поки напруга не підніметься; ⊕ з [`FW.69`](00_07_Action_Plan_Tracker) (2026-10-09) кома кінчається не поверненням у цикл, а скидом на підйомі VDD (§6.1), тож «hang із suspended-tick після PVD-wake» більше не настає — для образу із заглушкою радіо; ⚠️ на вузлі зі справжнім драйвером `Radio.Sleep()` у цьому перериванні кличе `RADIO_DELAY_MS(2)` = `HAL_Delay`, що не повернеться (гоча `firmware` #21), тож до `radio_conf.h` виходом лишається саме IWDG-rescue. Bench (1 год сну, нуль spurious reset, RUNBOOK §4.4). **⚠️ Frozen IWDG → RTC WUT стає ЄДИНИМ backstop живучості** (немає watchdog-rescue посеред сну; × SEC.2 RDP-L2 = немає SWD-recovery) → bench мусить ще й (а) аудитнути CubeMX `MX_RTC_Init` на WUT **auto-reload + IT enabled** (у repo — навмисний порожній stub `firmware/hal_glue/soldier_hal_check.c` «календар/WUT FW.49 — bench»; конфіг = board-freeze, не код), (б) верифікувати **reliable WAKE** за багатогодинний сон, не лише no-spurious-reset. [⊕ 2026-12-19: за ⚖️ «Зсув періоду WUT» нижче армінг перезаписує WUTR щоциклу — аудит (а) судить перезапис і IT, а не auto-reload; ⊕ 2026-12-23: логер пілота — поза цим, він армить один раз, §12.4.] **Послідовність-гейт (× SEC.2):** оскільки RDP-L2 необоротний (нема SWD-recovery), а IWDG заморожений (нема watchdog-rescue) — армінг WUT мусить стати **версійованою ревʼюйованою функцією** (не лише .ioc-секцією, яку CubeMX-реген тихо перезапише) **і** bench-верифікованим на багатогодинне пробудження **ДО** будь-якого RDP-L2 burn; інакше реген, що мовчки вимкне WUT-IT, цеглить польовий L2-вузол без шляху відновлення. Армінг авторюється на bench-день (LSE clock-tree реальний, період вимірюваний), не раніше — committed-fn без свого clock-tree доводить лише compile, не WAKE. → [`00_07` — SEC.15](00_07_Action_Plan_Tracker). ⊕ ⚖️ **founder 2026-12-23 — «Писати за гейтом (Recommended)»: для логера пілота строк письма перевернуто** (подання закритим списком після read-only адверсара; привід — слова founder-а «⚖️ 2026-06-15 - дата давненько - може перевірити»; «Recommended» — рекомендація машини; друга опція — «Лишити на день плати»). **Текст опції дослівно:** «Пишу армінг таймера й цикл логера за вимкненим гейтом; образ, що йде на стенд і дерево, не міняється. Кварц чи внутрішній генератор вирішує стенд. Заборона RDP-L2 до перевіреного пробудження лишається. Ціна: частина коду може не пережити першого дня на платі. Найслабша ланка: виграш — дні, не тижні; він у тому, що перший сеанс із циклом буде прийманням, а не розробкою.» **Підстава, з тексту питання:** «шлях сну Standby ми 2026-10-05 написали до плати, за вимкненим гейтом, і стенд його зніме»; там же — що умова речення вище НЕ настала: «Дві стоять: без плати не довести пробудження і не зміряти період», тож це «переворот обох текстів» — цього речення й «армінг WUT і глю — на стенд-день» опції 2026-11-26 (§12.4). Чого присуд не торкається: гейта «жоден RDP-L2 до стенда» і (прочитання машини — опція називає лише логер) строку армінгу в циклі Солдата. Застосування — §12.4, ⊕ «цикл логера за гейтом». ⊕ 2026-12-06 — виняток (прочитання машини): плата логера пілота П3 на дереві повертає `IWDG_STOP=1` — тік її циклу ≤ 25 с живить пса за будь-якого значення, але бекстопом мертвого WUT пес лишається лише живим у сні, а це та перевага, якою ⚖️ «(А) Власний цикл» виграло в (Б) (§12.4) [⊕ 2026-12-23: бекстоп лікує минущий збій; за стійкого пес дає петлю скидів, коротшу за каденс, — ряд стає, а записаного вона вже не затирає, §12.4]; крок «Встановлення» — RUNBOOK §6, буліт «Журнал логера на кремнії».

**Джерела пробудження (📐 КАНОН wake-source — FW.49):**
- **RTC WUT** (періодичний fine-tick; LSE і RTC живі і в STOP2, і в цільовому Standby) — ОСНОВНИЙ wake. Вузол прокидається за розкладом, і кожне пробудження — повний sense→Lorenz→TX цикл: енергогейта за Б3 немає (⚖️ Б4, ADR нижче), а TX на морозі пропускає FW.10 (§1.8а). `delta_t` = wall-різниця між пробудженнями через `Wall_Seconds_Now()` (RTC-календар), а НЕ active-tick; період — P ± зсув щоциклу (⚖️ «Зсув періоду WUT» нижче). ⚠️ У циклі Солдата WUT ще не армить ніхто ([`00_07`](00_07_Action_Plan_Tracker) SEC.15).
- **PVD Callback** (VDD < 2.2 В, поріг VPVD1 — аварійне, не пробудження; ⊕ 2026-10-09: доти код ставив `PWR_PVDLEVEL_7`, а це в WL зовнішній вхід проти VREFINT, якого жодна ніжка WLE5 не виводить — DS13105 Rev 12 знає лише VPVD0..VPVD6; виправлено на `PWR_PVDLEVEL_1`; ⊕ того ж дня [`FW.69`](00_07_Action_Plan_Tracker): рефлекс діє лише на спад, а сон із нього має вихід — §6.1).
- **VBAT_OK** — не джерело пробудження: у вузлі на елементі ні buck BQ25570, ні цього гейта немає (⚖️ Б3 «тракт», [`01_03 §4`](01_03_Node_Rulings)); спить із гібридом — [`02_03 §7`](02_03_BQ25570_MPPT_Nano_Power).

> **Порогів запасу енергії у вузлі на елементі немає (FW.49):** `VBAT_OK` вийшов разом із BQ25570 (⚖️ Б3 «тракт», [`01_03 §4`](01_03_Node_Rulings)), енергогейт — за ⚖️ Б4 (ADR нижче). Що робить кожен поріг на VDDA — §1.4 [FW.50](00_07_Action_Plan_Tracker).

> **ADR wake-source (FW.49, founder 2026-06-07):** RTC WUT + Vcap-енергогейт + RTC-календар як timebase — обрано замість (а) чистого RTC-розкладу (`delta_t`=константа → мертвий біосигнал) і (б) VBAT_OK-edge (залипання HIGH + квантований `delta_t` + потреба HW-траси VBAT_OK→EXTI). `delta_t` як час перезаряду = метаболізм живе через Vcap-гейт, вимірюється wall-time. Staged-план + bench bring-up (LSE/RTC clock-tree у repo відсутній) — [`00_07` FW.49](00_07_Action_Plan_Tracker). ⊕ HW.54 Р7 (2026-10-25): «біосигнал» і «= метаболізм» вище знято як властивість — `delta_t` міряє стан комірки ([`01_03 §4`](01_03_Node_Rulings)); вибір стоїть на тій самій підставі, лише її предмет тепер зонд комірки й каденс: константний `delta_t` — мертвий зонд. ⊕ ⚖️ 2026-11-27 — Б4 ([`01_03 §4`](01_03_Node_Rulings) ⊕ Б4): за Б3 енергогейта немає (дільник Vcap знято, [`00_07` FW.50](00_07_Action_Plan_Tracker)), тож відкинутий стан (а) — `delta_t` = період пробудження — фактичний, доки стоїть Б3 без гібрида; бали з нього — функція каденсу ([`03_04 §4.3`](03_04_mruby_Lorenz_Attractor)). ⊕ 2026-12-19: період WUT зсувається щоциклу (⚖️ «Зсув періоду WUT» нижче) — `delta_t` і далі вимірюваний інтервал, але сталим його більше не вважати.

> ⚖️ **Зсув періоду WUT щоциклу — founder 2026-12-19, «(А) Зсув періоду (Recommended)»** на подання фази TX за фіксованим періодом ([`00_07`](00_07_Action_Plan_Tracker) ARCH.26; чернетка й модель — корпус естафет, `2026-12-19_arch26_phase_submission_v4.md`). Нижче — повна форма опції (А) подання з його фактами; 📌 позначено дописки машини при застосуванні. **Вимога до функції армінгу WUT** (коду ще немає — [`00_07`](00_07_Action_Plan_Tracker) SEC.15 · FW.49, стенд-день [⊕ 2026-12-23: функція є за гейтом циклу логера; виклику з циклу Солдата зі зсувом періоду й далі немає]): наступний період = P + U(−J, +J), J = min(180 с, P/8) — число з моделі, остаточне разом із періодом (SILENCE-1 · FW.49); зсув береться з HRNG до `HAL_RNG_DeInit`; помилка HAL чи RNG → рівно P, без сміття й без блокування; гілка PVD-коми армить P без RNG; WUTR пише одна функція на всіх шляхах, і на скиді після Standby теж (там `MX_RTC_Init` його не перезаписує); поза TDMA (ARCH.26, гейтований `unix_ts % period == phase` у `firmware/common/tdma_schedule.h`) сітку пробуджень на календар маяка не вирівнювати. **Підстава:** таймерний флаш Королеви фазу вже розводить — він іде через 3600 с + 0–60 с від кінця попереднього ([`03_02 §2`](03_02_Queen_Gateway_Firmware)), тож подільність періоду не важить; фазу замикає тригер «кеш повний» (45 різних DID — кеш дедупить за DID): за фіксованих періодів глухе вікно LTE ([`02_05 §7`](02_05_Queen_Hardware_and_Starlink)) щоразу накриває тих самих наступників — модель (Монте-Карло, 20 насінь, константи коду; глухе вікно 10–30 с): від ≈ 60 дерев на Королеву при P = 1,5 год, ≈ 70–80 при 2 год, а канонічна точка — ~100 ([`02_05 §2.1`](02_05_Queen_Hardware_and_Starlink)); у замку середня втрата та сама, але зібрана на кількох деревах — медіана максимуму 6–14 % кадрів дерева при N = 100. Зсув ±180 с повертає розподіл до майже рівномірного (на 10 % найураженіших дерев припадає 25–34 % усіх втрат і в найгіршому, змішаному режимі — рівномірно 10–20 %; максимум на дерево 1,2–2,4 %), серії колізій Солдат ⊥ Солдат — з медіани 7–10 (p90 11–15) кадрів поспіль до 2–3 (колізії моделювались при ±60 і ±300 с); рефлекс-постріли Королеви під час OTA-кампанії (після кожного почутого кадру) — той самий клас, той самий лік. Енергетично зсув безкоштовний (він у сні, а не в очікуванні наяву; HRNG і так вмикається щопробудження); бали майже не рухає (P = 1,5 і 2 год — без змін; біля межі округлення — дизер до неокругленого значення формули); 📌 ⛔ Б4 «ні період WUT (FW.49), ні каденс TX (ARCH.8) не обирають за впливом на бали чи відро» ([`01_03 §4`](01_03_Node_Rulings)) — зсув обрано за фазою, тож ⛔ тримається (прочитання машини, адверсар подання). **Ціна:** перезапис WUTR щоциклу на ЄДИНОМУ backstop живучості (IWDG заморожено × RDP-L2 — абзац вище) — звідси безпечна форма вимоги й стендове багатогодинне пробудження; шум рекурентності EMA на пробудженнях без кадру ([`00_07`](00_07_Action_Plan_Tracker) SEC.42 (б)): σ ≈ 17 с, до ≈ ±58 с — присуд строгості мусить його поглинути або судити лише пари без прихованих пробуджень, інакше морозна серія чесного вузла читатиметься як підробка ([`05_05 §1`](05_05_Slashing_and_Risk_Policy)); `delta_t` перестає бути сталим (±J/P ≈ ±2,5–3,3 %); TDMA, якщо його збудують, заміняє зсув, не складається з ним; користі до польового радіо — нуль ([`00_07`](00_07_Action_Plan_Tracker) FW.70). **Найслабша ланка:** J узято з моделі, де глухе вікно й сесія флашу не зміряні ([`00_07`](00_07_Action_Plan_Tracker) HW.31, RUNBOOK 5.8) — за довшого вікна J ростиме, а з ним шум SEC.42 (б); і носій вимоги — цей абзац, нога SEC.15 і (📌) гоча `firmware` #34, які мусить відкрити автор армінгу на стенд-день: шаблон ST (`HAL_RTCEx_SetWakeUpTimer_IT`, auto-reload) веде повз неї так само тихо, як `RF_WAKEUP_TIME` (гоча `firmware` #21). ⊕ 2026-12-23 (прочитання машини, не присуд): предмет присуду — період пробудження вузла, що передає; тік логера пілота TX не має і лишається на автоперезавантаженні — підстава й ціна в §12.4, ⊕ 2026-12-23. ⊕ 2026-12-25 (прочитання машини, не присуд): «45 різних DID — кеш дедупить за DID» — про ECB-еру. У CCM-ері дубль — лише той самий кадр, тож тригер лічить 45 різних кадрів ([`03_02 §2`](03_02_Queen_Gateway_Firmware)); на каденсі в години при живому LTE без нападника це ті самі 45 дерев, і підстава присуду стоїть.

> ⚖️ **EXTI-кадр і `delta_t` — ратифіковано ДЕЛЕГОВАНО 2026-09-28** (founder доручив делеговану ратифікацію відкритих присудів §02–§03 за рекомендацією; [`00_07` FW.49](00_07_Action_Plan_Tracker)). Кадр, народжений п'єзо-пробудженням, пакує сентинел «не виміряно» — і в EMA-вхід Лоренца та дроту, і в сирий `delta_t` (байти 8–9), — а базу `delta_t` рухає лише не-EXTI цикл; TX на EXTI не змінено (тракт пилки й panic той самий). **Підстава:** напрямок похибки — EXTI-база вкорочує виміряний перезаряд, а коротший перезаряд `m(delta_t)` читає як здоровіший метаболізм, тобто over-mint; вимір, отруєний вітром, того ж роду, що й відсутній — прецедент «немає виміру → нуль, не максимум» ([`03_04 §4.3`](03_04_mruby_Lorenz_Attractor), делеговано 2026-08-16). Наступний не-EXTI кадр міряє від попереднього не-EXTI й несе в собі енергію EXTI-циклів, тобто читає перезаряд повільнішим за справжній — безпечний бік; так само цикл, де збіглись таймер і п'єзо (його судить прапорець: він EXTI, і вимір розтягується на два періоди). **Ціна:** EXTI-кадри не нараховують балів (під частим вітром вузол шле частину кадрів без GP); енергію EXTI-циклів ніхто не компенсує, тож перезаряд не-EXTI кадра після них виглядає повільнішим за справжній. **Найслабша ланка:** частоти EXTI в полі ніхто не міряв (друга лінія SW — [`00_07` HW.30](00_07_Action_Plan_Tracker)); якщо вона висока, недонарахування помітне. Носії — `firmware/common/wall_time.h` (`Silken_Wake_Delta_Seconds` · `Silken_Wake_Lorenz_Delta_T`: їх кличуть і Фази 1/3 `soldier/main.c`, і host-тест `test_soldier_logic.c`, обидва мутаційно перевірені). ⚠️ Енергогейт S2 (`delta_t` між ENERGY-SUFFICIENT циклами) цим не закрито — до нього базу рухає кожен не-EXTI цикл.
>
> ⊕ **2026-09-29 ([`00_07`](00_07_Action_Plan_Tracker) HW.30): предмет цього присуду пішов разом із пʼєзо.** EXTI-пробудження на Солдаті більше немає, аргумент `exti_born` знято з `wall_time.h` (`Silken_Wake_Delta_Seconds` · `Silken_Wake_Lorenz_Delta_T`), тож базу `delta_t` рухає КОЖНЕ пробудження, а сентинел дають лише гарди дельти (§1.4). Присуд лишається прецедентом «вимір, отруєний стороннім пробудженням, = не виміряно» для майбутнього EXTI-носія ([`00_07`](00_07_Action_Plan_Tracker) HW.52 — датчик нахилу, не вирішено). ⊕ HW.54 Р7 (2026-10-25): «здоровіший метаболізм» у підставі читати «більше балів» — over-mint стоїть, доки `GP = m(delta_t)` ([`03_04 §4.3`](03_04_mruby_Lorenz_Attractor)); і без грошей прецедент тримається, бо той самий вимір показав би зонду хибно-здорову комірку ([`01_03 §4`](01_03_Node_Rulings)).

---

### 1.11 Node Role Flag (ARCH.27) — Soldier vs Provisioner

ARCH.26 (TDMA / CAD; mesh relay — ARCH.43) вимагає рольової диференціації: **Soldier** = TX-only (глухий між вікнами), **Provisioner** = TX + CAD (елітний вузол з надлишком енергії, ловить преамбули). Прошивка компілюється **ідентично** для обох — роль персистується даними, не білдом.

**Зберігання — Protected Flash, не RTC.** `FLASH_ROLE_ADDR = FLASH_KEY_ADDR + 56` (`0x0803E000 + 56 = 0x0803E038`) — у тому ж WRPROT-захищеному 4 KB Protected Flash Sector, що LoRa AES-128 key (`+0`, magic `"KEYL"`, 20-байт блок post-ARCH.42) та K_seed (`+20`, magic `"LSED"` [SEC.11], 36-байт блок), **без створення нового сектора**. Роль живе у Flash, бо при cold-boot / VBAT-loss вона **не повинна змінюватися** — RTC було б помилкою (стирається при повному знеструмленні; див. §2.1).

**Формат — один `uint32` magic-word:**

| Значення | Роль |
|----------|------|
| `0x534F4C44` (`"SOLD"`) | `ROLE_SOLDIER` |
| `0x50524F56` (`"PROV"`) | `ROLE_PROVISIONER` |
| `0xFFFFFFFF` (unprovisioned) / `0x00000000` (erased) / інше (корупція) | fallback → `ROLE_SOLDIER` |

Fallback на `ROLE_SOLDIER` безпечний — переважна більшість вузлів є звичайними датчиками. ⚠️ Заводський конвеєр роль не пише, а його повторний прогін стирає записану раніше: Провідника роблять уручну після кожного прогону, до WRP ([`03_05 §3.6`](03_05_Hardware_Symmetric_Crypto_and_Security)).

**Runtime.** Глобальний `volatile uint8_t g_node_role` встановлюється `Load_Node_Role()` у `main()` після завантаження ключів (останнім — `Load_Ota_Seal_Pubkey()`; `Load_Lorenz_Seed()` перед ним — лише ECB-збірка, FW.66 (Б) · S5). Споживачі: **ARCH.26 L3** — роль-гейт CAD-нюху (`Cad_Sniff_Due` першим аргументом, Phase 4.5 за `ARCH26_CAD_ENABLED`) та повний FW.20-S2 (mesh time-sync relay, guard 1 `Soldier_Try_Relay_Time_Beacon`). Backend `HardwareKeyService` не зачіпається — це чистий firmware-flag (інкрементальний патч, 2026-05-03).

**Тести.** Host-тести `test_arch27_*` (`firmware/test/test_soldier_logic.c`, справжній `Flash_Node_Role`): `"SOLD"` / `"PROV"` / unprovisioned `0xFFFFFFFF` / zero / corrupted magic → коректний fallback.

**Cross-ref:** ARCH.26 ([`00_07` — ARCH.26](00_07_Action_Plan_Tracker); §1.9 RX-вікно), [SEC.11] K_seed Flash layout, §2.1 (чому роль у Flash, не RTC).

---

## 🗺️ 2. Soldier RTC Backup Register Map (DR0..DR19) — Canonical SSOT [DOC.3]

> **SSOT (єдина точка істини):** ця таблиця — **єдине** канонічне джерело розкладки RTC Backup Domain Soldier'а. Будь-яка зміна (додавання нового поля, перепакування біт-полів, новий магічний маркер) **повинна** починатися з оновлення цієї таблиці. Документація [`03_04`](03_04_mruby_Lorenz_Attractor) (Lorenz state), [`03_03`](03_03_TinyML_Acoustic_Inference) (TinyML EMA) та firmware-код посилаються на цю таблицю, а не дублюють її.

> **Політика розширення (cross-ref [ARCH.28](00_07_Action_Plan_Tracker)):** STM32WLE5 має лише 20 backup регістрів (DR0..DR19). Після **[FW.2 freeze-contract, 2026-05-24]** (DR15 → CCM Frame Counter) **DR13/DR14 зарезервовано FW.54** (⚖️ founder 2026-10-13, §2.3.2; звільнені HW.30), а **в CCM-збірці DR16 — теж FW.54** (з гасінням DR19), тож у ній без власника лишились DR17/DR18 (FW.66 (Б) · S5, 2026-10-11: стан Лоренца — лише ECB-збірка, рядки нижче); DR7, звільнений FW.54, з того ж дня — маркер пробудження Standby обох збірок. Вільні витрачають за процедурою §2.2, а далі нова RTC-resident фіча йде у Flash-KV (§2.3; так уже маршрутизовано FW.20-S2 anti-storm bitmap). Перед будь-якою зміною RTC: (1) огляд цієї таблиці на конфлікти, (2) ASCII bit-field діаграма для будь-якого packed-регістру, (3) новий магічний маркер у §2.1, (4) обов'язковий `isfinite()`/magic check при відновленні. DR0-розкладку додатково стереже compile-time `_Static_assert` non-overlap усіх полів (`firmware/common/soldier_dr0.h` — там же пакувальник, яким пишуть УСІ писачі DR0 і який кличуть host-тести, FW.59) — фіча, що вкраде зайнятий біт-слот, впаде на компіляції, не тихо перекриє money-path-лічильник у полі.

RTC Backup Domain не скидається при STOP2 та більшості реботів (окрім повного знеструмлення або `HAL_RTCEx_BKUPWrite` з нулями). ⚠️ По SWD ці регістри читають лише на RDP L0: на L1 вони й SRAM2 у режимі відладки «totally inaccessible» (RM0461 Rev 11 §3.5.1), а сам доступ, найімовірніше, їх стирає — внутрішній тампер `tamp_itamp6` («JTAG access in RDP level 1», табл. 207; §2.3, табл. 2, прим. 5) після скиду backup-домену ввімкнено; на кремнії не звірено (RUNBOOK 1.4).

| Регістр | Змінна | Тип | Опис |
|---------|--------|-----|------|
| `DR0` | `[panic_frame_counter:16 \| canary_hi:1 \| contract_open:1 \| reset_cause:3 \| canary_lo:1 \| vm_err_streak:2 \| acoustic_events:8]` | uint32 packed | **[SEC.10 + FW.22]** Спакована плоть: лічильник panic-кадрів anti-replay (uint16, monotonic + saturating @ 0xFFFF) у high 16 біт + лічильник акустичних подій (uint8, saturating [0,255]) у low 8 біт — з HW.30 писача немає, поле завжди 0 (у кадр поле не йде: CCM-кадр wire-rev2.2 акустики не несе — [`03_05 §2.1`](03_05_Hardware_Symmetric_Crypto_and_Security); біти DR0 не звільнено). **[SEC.20]** `vm_err_streak` (uint2, `DR0[9:8]`): N=3 поспіль збоїв контракту → erase contract → auto-fallback на embedded baseline (не лічить no-seed і невдалий `mrb_open`; переживає STOP2, cold-boot=0 природно; застосування OTA його гасить — збої старого контракту новому не спадають). **[SEC.20, 2026-12-23]** `contract_open` (`DR0[14]`): стоїть рівно доти, доки біжить байткод контракту (`mrb_load_irep` і коло Фази 3 разом із GC), тож скид пса, HardFault чи канарки всередині VM лишає його, і наступний старт лічить збій тим самим лічильником — вирок `Contract_Crash_Blamed` (`firmware/common/contract_guard.h`); межі й ціна — §2.3. **[SEC.21]** `canary_shots` (старший біт — `DR0[15]`, молодший — `DR0[10]`): залишок пострілів event-кадру 0x57 (`device_event.h`) про власний `__stack_chk_fail`, 0..3. Спрацювання АБО-ить обидва біти напряму в `TAMP->BKP0R` перед `NVIC_SystemReset` — це три постріли; кожне пробудження шле один і одразу кладе залишок назад, решта писачів слова його зберігають; доки не нуль — sticky, видимий і SWD'ом. Лічба в регістрі, а не в RAM, бо пробудження зі Standby й укус пса — скид: лічильник у RAM щоразу починав би з трьох, і слід не гас би ніколи. **[FW.59]** `reset_cause` (`DR0[13:11]`, коди `firmware/common/reset_cause.h`): причина останнього СПРАВЖНЬОГО ребуту — стан, який несе кожен CCM-кадр (`diag[7..5]`, [`03_05 §2.1`](03_05_Hardware_Symmetric_Crypto_and_Security)). На справжньому ребуті її каже `RCC_CSR` разом із маркером HardFault у `.noinit`; пробудження зі Standby ребутом не є, і причину тоді дає це поле — вихід зі Standby відрізняє прапорець C1SBF, знятий першою дією `main()` разом із `RCC_CSR` (системний скид його не гасить, тож пізнє читання видало б за пробудження збій ініціалізації), — `Silken_Reset_Cause_Resolve`. Маркер пробудження тут свідомо не береться: DR0 пишуть безумовно перед кожним входом у Standby, тож довіру йому дає сам C1SBF: власного маркера поле не має (POR гасить прапорець, тож сміття в DR0 після холодного старту не читається); код поза діапазоном пакувальник пише `0` «не повідомлено», а не маскою. Вільних бітів у слові немає. Пакетне збереження економить регістр — без packing знадобився б новий слот, тобто один із вільних регістрів (рядки нижче). Cold-boot DR0=0 → `panic_frame_counter` пересіюється з HRNG (range 0x0001..0xFFFF) для уникнення колізії з ще-не-протухлими replay-ключами `ReplayNonce` (TTL 25 год, SEC.39) попереднього втілення. |
| `DR1` | `last_wakeup_timestamp` | uint32 | **[FW.49 S1]** Wall-маркер останнього пробудження — з HW.30 його рухає кожне пробудження (§1.4; EXTI-пробудження пішло з пʼєзо, §1.10) (`Wall_Seconds_Now()`, unix-секунди RTC-календаря; до 2026-06-12 — заморожений у STOP2 `HAL_GetTick/1000`). Перехід tick→wall значень поглинають guard-и `wall_time.h` (стрибок → сентинел «не виміряно», ARCH.102). [ARCH.21] При PVD-брауноуті рятівник пише сюди `0` — сентинел «не виміряно», не базу перерваного пробудження (⚖️ founder 2026-11-03, §6.1). |
| `DR2` | `has_mesh_relay` | uint8 | Прапорець: 1 = є пакет для ретрансляції |
| `DR3` | `mesh_relay_payload[0..3]` | uint32 | Транзитний пакет, байти 0-3 |
| `DR4` | `mesh_relay_payload[4..7]` | uint32 | Транзитний пакет, байти 4-7 |
| `DR5` | `mesh_relay_payload[8..11]` | uint32 | Транзитний пакет, байти 8-11 |
| `DR6` | `mesh_relay_payload[12..15]` | uint32 | Транзитний пакет, байти 12-15 |
| `DR7` | `SILKEN_STANDBY_WAKE_MAGIC` | uint32 | **[FW.54 · FW.66 (Б) · S5, 2026-10-11]** Маркер пробудження зі Standby, обидві збірки: пише перший крок `Silken_Standby_Enter` (`firmware/common/standby_wake.h`) на КОЖНОМУ вході — кінець циклу й рятувальний шлях PVD, — читає `Silken_Wake_From_Standby` разом із C1SBF. Доти маркером був DR19 стану Лоренца, який пишуть лише за валідного стану: до першого маяка й без `K_seed` кожне пробудження читалось холодним стартом, а CCM-збірка без Лоренца маркера не мала б зовсім. Маркер ОДНОРАЗОВИЙ: `main()` гасить його одразу після читання, тож він означає «цей сон почався з `Silken_Standby_Enter` у цьому втіленні» — понад C1SBF ловить вхід повз шов, бітфліп і стендовий скид домену при зміні джерела годинника RTC (уже після зняття C1SBF); вмісту DR він не засвідчує (рятувальний шлях PVD може поставити його на частково переписаний Фазою 5 домен). ⚠️ Читача поки немає: `soldier_woke_from_standby` споживе відновлення живого набору з RTC (⚖️ founder 2026-10-13, §2.3.2) разом зі сторожами на wall-мітках, а доти кожен блок DR відновлюється за власним гардом, і маркер поведінки не змінює. Проводку в `main.c` стереже awk-пін `make -C firmware/test standby_wake`. **Аудит пакування (§2.2 п. 2):** у `DR0` вільних бітів немає, та й двох було замало — маркер мусить відрізняти і нуль, і `0xFFFFFFFF` стертого домену; `DR2[31:8]` вільні, але DR2 пише Фаза 5 цілим словом (`has_mesh_relay`), тож спільний регістр зробив би маркер залежним від порядку двох писачів; `DR12` повний — отже вільний регістр, і саме DR7, який звільнив той самий FW.54. До фліпу FW.54 (сон STOP2) не пишеться. Історія регістра: до 2026-06-12 — `tree_did` (FW.54 Вісь 2, нота нижче) |
| `DR8` | `recent_mesh_dids[0]` | uint32 | Anti-pingpong DID cache, слот 0 |
| `DR9` | `recent_mesh_dids[1]` | uint32 | Anti-pingpong DID cache, слот 1 |
| `DR10` | `soldier_ema.delta_t_x100` | uint32 | [FW.21] EMA delta_t × 100 (fixed-point 0.01 с) |
| `DR11` | `recent_mesh_dids[2]` | uint32 | Anti-pingpong DID cache, слот 2 (FW.21 fallback: vcap_x10 запаковано в DR12) |
| `DR12` | `[valid:8 \| count:8 \| vcap_x10:16]` | uint32 | [FW.21] Метадані EMA + упакований vcap_x10 (max 39000 ≤ 2^16 — `Adc_Vdda_Mv` віддає не більше 3900 мВ, §1.4); стан `soldier_ema`, слово пакує `EMA_Pack_Dr12` |
| `DR13` | **(зарезервовано FW.54)** — мітка останнього ПОВНОГО синку (wall-сек) | uint32 | **[FW.54, ⚖️ founder 2026-10-13, §2.3.2]** Сторож дрейфу на wall-мітках, обидві збірки; пише реалізація сторожів, яку гейтує календар на кремнії ([`03_02 §5а`](03_02_Queen_Gateway_Firmware)), — доти регістр не пишеться. 0 = мітки немає (cold-boot після VBAT-loss), restore-гард — діапазон UTC і не в майбутньому. До HW.30 (2026-09-29) тримав TinyML-поріг WARNING, FW.18 |
| `DR14` | **(зарезервовано FW.54)** — мітка останнього зойку `0x56` (wall-сек) | uint32 | **[FW.54, ⚖️ founder 2026-10-13, §2.3.2]** Cooldown зойку на wall-мітці, обидві збірки; та сама реалізація й той самий гард, що DR13. До HW.30 тримав TinyML-поріг CRITICAL, FW.18 |
| `DR15` | `[FW2_FC_MAGIC:8 \| frame_counter:24]` | uint32 packed | **[FW.2 / ARCH.42, freeze-contract 2026-05-24]** CCM LoRa Frame Counter (uint24, monotonic, ~16.7M cycles ≈ 64× longevity @ 1 TX/h × 25y). Magic `0x46` ("F") у high 8 бітах захищає від cold-boot junk; невалідний magic → cold-boot політика [`03_05 §2.1`](03_05_Hardware_Symmetric_Crypto_and_Security) 📐 (Flash high-water floor з KV `0x14`, §2.3.1; fallback — HRNG reseed). Активний лише при `#define FW2_CCM_ENABLED 1` (прапор знімає крок (3) зрізу ECB, [`00_07`](00_07_Action_Plan_Tracker) FW.2; стенда код не чекає, ⚖️ 2026-12-28) — доти DR15 залишається 0 та panic anti-replay тримається на DR0[31:16] (SEC.10 transitional). |
| `DR16` | `lorenz_x` | float32→uint32 | [FW.6] X-координата атрактора Лоренца (IEEE 754 bit-copy). DR16–DR19 — лише ECB-збірка: CCM-збірка Лоренца не пише й не читає (FW.66 (Б) · S5, 2026-10-11). ⊕ **[FW.54, ⚖️ founder 2026-10-13, §2.3.2] у CCM-збірці DR16 зарезервовано під `soldier_unix_ts`** (мітку синку, якою SEC.42 обмежує крок годинника) — разом із гасінням DR19 ⚠️ ноти нижче; DR17/DR18 у ній лишаються без власника |
| `DR17` | `lorenz_y` | float32→uint32 | [FW.6] Y-координата атрактора Лоренца. ⊕ **[FW.49 · FW.70, 2026-12-24] в образі логера з кварцом** (`FW70_LOGGER_LSE_ENABLED`, §12.4) — ознака відмови кварцу `SILKEN_RTC_LSE_DEAD_MAGIC`: пишуть її одразу після скиду домену, коли кварц не став, і вона каже наступним стартам лишатись на LSI й календаря не стирати; гине разом із доменом. Грошового циклу в тому образі немає, а DR19 після скиду порожній, тож за координату її не прочитає жодна збірка, і ECB-цикл Солдата її перезаписує. Аудит пакування (§2.2 п. 2): у `DR0` вільних бітів немає, та й одного замало — ознака мусить відрізнити себе від сміття |
| `DR18` | `lorenz_z` | float32→uint32 | [FW.6] Z-координата атрактора (інтенсивність конвекції) |
| `DR19` | `LORENZ_STATE_MAGIC` | uint32 | [FW.6] Маркер валідності: `0x4C5A5354` ("LZST"). Захист від RTC-корупції |

> **DR7 — звільнений [FW.54 Вісь 2]:** до 2026-06-12 тримав write-once `tree_did` (стара схема `UID⊕random`). DID тепер деривується з UID на кожному boot (§7) — ідентичність пережила б і повний VBAT-loss, і OTA-ребут без жодного збереженого слова. ⊕ 2026-10-11 регістр знову зайнято — маркером пробудження Standby (рядок DR7, FW.66 (Б) · S5, 2026-10-11).

> **DR16-DR19 — Стан Лоренца (FW.6):** (⊕ 2026-10-06: під ратифікованою гілкою (Б) Лоренц іде з пристрою разом із фліпом FW.2 — ці чотири регістри стануть кандидатами на звільнення з її реалізацією — рішення за зміною мапи цієї секції; [`00_07`](00_07_Action_Plan_Tracker) FW.66; доти мапа як є. ⚠️ DR19 несе не лише Лоренца: за ним `Silken_Wake_From_Standby` (`firmware/common/standby_wake.h`) відрізняє пробудження зі Standby від ребуту для відновлення стану (FW.54). Звільняючи регістри стану Лоренца, маркер пробудження треба зберегти — або замінити власним, що пишеться при КОЖНОМУ вході в Standby: сьогодні DR19 пишуть лише за валідного стану Лоренца, тож до першого маяка й без `K_seed` кожне пробудження читається холодним стартом. Причина ребуту (FW.59, рядок DR0) від цього маркера не залежить — вона бере C1SBF. ⊕ FW.66 (Б) · S5, 2026-10-11: виконано — CCM-збірка стану Лоренца не має (DR16–DR19 не пише й не читає, `K_seed` не вантажить), а маркер пробудження — власний DR7 обох збірок, що пишеться при КОЖНОМУ вході в Standby (рядок DR7); ECB-збірка DR16–DR19 тримає як є.) Зберігається/відновлюється при кожному циклі сну (STOP2; у цільовому Standby так само — DR живі). При первинному старті або після повного знеструмлення (DR19 ≠ `0x4C5A5354`) система переходить у режим cold-start від K_seed через HKDF/HMAC деривацію `(x₀,y₀,z₀)` (**[SEC.11 / FW.30]** — замість старого `chaos_seed`). K_seed зчитується з Protected Flash Sector (`FLASH_SEED_ADDR = FLASH_KEY_ADDR + 20` post-ARCH.42, magic `"LSED"` = `0x4C534544`). NaN/Inf перевірка через `isfinite()` захищає від бітових помилок у Backup Domain. STM32WLE5 підтримує 20 backup registers (DR0-DR19). **Після FW.2 freeze-contract (2026-05-24) DR15 зайнято CCM Frame Counter** (24-bit + 8-bit magic); вільні DR13/DR14 (HW.30), а в CCM-збірці ще DR16–DR19; DR7 — маркер пробудження Standby (рядки вище). ⚠️ Претендент на DR16–DR18 у CCM-збірці мусить узяти й DR19 (або гасити його): плата, перешита з ECB на CCM із живим backup-доменом, лишає `LZST` у DR19, а CCM-образ його не гасить, тож відкат на ECB-образ (до поля — «хвилини») прийняв би чужі дані за траєкторію Лоренца.

> **DR13/DR14 — звільнено [HW.30, 2026-09-29], з 2026-10-13 зарезервовано FW.54 (рядки вище):** тримали два TinyML confidence-пороги FW.18 (WARNING/CRITICAL), які ставив OTA-опкод `0x9D`. Разом із пʼєзо пішли Фаза 1.5 (§1.5), пороги з їхнім writeback і сам опкод — `0x9D` RETIRED у прошивці й Rails, байт не перевикористовується (§4.5а).

### 2.1 Magic Markers (Канонічна Таблиця) [DOC.3]

Маркери валідності використовуються для розрізнення "регістр містить осмислені дані з попереднього циклу" vs "регістр у defaulted-стані після cold boot / RTC корупції / `HAL_RTCEx_BKUPWrite(0)`". Якщо маркер не збігається — відповідний блок ініціалізується з нуля.

| Магічний маркер | Значення (hex) | ASCII | Регістр-прапор | Захищає блок | Документ |
|-----------------|----------------|-------|----------------|--------------|----------|
| `SILKEN_STANDBY_WAKE_MAGIC` | `0x5342574B` | `"SBWK"` | `DR7` | що сон почався з `Silken_Standby_Enter` у цьому втіленні (одноразовий — `main()` гасить після читання); вмісту DR не засвідчує, Flash-KV — тим паче; обидві збірки | `firmware/common/standby_wake.h`, §1.10 |
| `LORENZ_STATE_MAGIC` | `0x4C5A5354` | `"LZST"` | `DR19` | `DR16/DR17/DR18` (lorenz_x/y/z) — лише ECB-збірка | [`03_04 §2.1`](03_04_mruby_Lorenz_Attractor#21-звідки-беруться-вхідні-параметри) |
| `SILKEN_RTC_LSE_DEAD_MAGIC` | `0x4C534558` | `"LSEX"` | `DR17` | що кварц відмовив і RTC свідомо йде від LSI — чинна лише разом із `RTCSEL` = `10`; лише образ логера з кварцом | `firmware/common/rtc_source.h`, §12.4 |
| `EMA_VALID_MAGIC` (8 біт у DR12) | `0x45` ('E', high byte) | — | `DR12[31:24]` | `DR10` (delta_t_x100), `DR12[15:0]` (vcap_x10) | [§13.3](#133-persistence--rtc-backup-registers-dr10--dr12-packed) |

> Маркер `tree_did != 0` (захист DID у DR7) знято [FW.54 Вісь 2]: DID тепер деривується з UID на кожному boot ([§7](#-7-did-derivation-імя-з-кремнію)) — захищати в RTC нічого.

> **DR12 packed format (FW.21):** `[valid:8 | count:8 | vcap_x10:16]`. `valid == 0x45` (`EMA_VALID_MAGIC`, 'E') означає що EMA fields ініціалізовано та накопичено ≥1 семпл. При cold boot DR12 == 0 → `valid != 0x45` → EMA reset.

> **Чому різні маркери:** Lorenz (`"LZST"`) використовує цілий 32-бітний маркер у виділеному регістрі тому що `(0.0, 0.0, 0.0)` — валідний (хоч і нетиповий) стан атрактора, тому zero-check недостатній. EMA використовує 8-бітний sentinel у packed-регістрі через дефіцит DR-простору.

### 2.2 Procedure для додавання нової RTC Backup фічі [ARCH.28]

> **Кенозис інженерії:** перш ніж претендувати на регістр — перевір, чи можна щільніше упакувати існуючий, або **звільнити** під-використаний/mis-allocated DR (§2.3.2 reclamation menu — ширина/частота-запису/durability-клас). STM32WLE5 (обидва корпуси) має ЛИШЕ 20 backup-регістрів (`DR0..DR19`); після `[SEC.10]` + `[FW.2]` (DR15 → CCM Frame Counter, freeze-contract) DR13/DR14 і в CCM-збірці DR16 зарезервовано FW.54 (⚖️ 2026-10-13, §2.3.2), тож без власника лишились лише **DR17/DR18 CCM-збірки** (FW.66 (Б) · S5, 2026-10-11); DR7 — маркер пробудження Standby. Реальні приклади того, як ми відмовилися від нового регістра на користь packing'у:
>
> - **`[SEC.10]` panic frame counter (uint16) → DR0[31:16]** — спакували поряд з `acoustic_events` у DR0[7:0]. Без packing'у пішов би DR15, і ми залишилися б без жодного резерву.
> - **`[FW.21]` EMA `vcap_x10` (max 39000 ≤ 2¹⁶ — `Adc_Vdda_Mv` віддає не більше 3900 мВ, §1.4) → DR12[15:0]** — спакували разом з `valid:8 | count:8`. Це звільнило DR11 під 3-й слот anti-pingpong (без packing'у `MESH_DID_CACHE_SIZE` упав би з 3 до 2).
> - **`[ARCH.27]` Node Role flag → Flash, не RTC** — magic-word `"SOLD"`/`"PROV"` живе у Protected Flash sector (`FLASH_KEY_ADDR + 56`), бо при cold-boot/VBAT-loss роль не повинна змінюватися. RTC було б помилкою. Повний спец — **§1.11**.

**Чек-листа ПЕРЕД тим, як просити регістр:**

1. **SSOT-рев'ю.** Прочитати §2 (цю таблицю) ПОВНІСТЮ. Чи поле справді потребує переживання STOP2? Якщо ні — RAM-only достатньо. Якщо так, але переживає лише warm-boot, а не VBAT-loss → теж RAM (SRAM зберігається у STOP2). ⊕ 2026-10-05: у цільовому Standby (⚖️, §1.10) SRAM гине на кожному пробудженні, тож там «теж RAM» не тримається — гоча `firmware` #22.
2. **Packing-аудит.** Перевірити для кожного існуючого packed-регістру (DR0, DR12), чи є вільні бітові щілини для нового поля. Реальні розміри:
   - `DR0` — вільних бітів немає (`[15]` і `[10]` = `canary_shots` SEC.21, `[14]` = `contract_open` SEC.20, `[13:11]` = `reset_cause` FW.59, `[9:8]` = `vm_err_streak` SEC.20 — див. §2 DR0-рядок); писача не має лише байт `acoustic_events` (`[7:0]`, HW.30).
   - `DR12[31:24]` — `valid:8` зайнято, але вільних бітів немає.
   - Більшість «full uint32» регістрів використовують лише частину діапазону (але НЕ `last_wakeup_timestamp` у DR1: це unix-секунди RTC-календаря — ≥ 946 684 800, тобто 30+ біт, і будь-яке звуження обрізало б базу delta_t, що годує GP).
3. **ASCII bit-field діаграма.** ОБОВ'ЯЗКОВО для будь-якого packed-регістру. Приклад з DR0:
   ```
   DR0 = [panic_frame_counter:16][canary_hi:1][contract_open:1][reset_cause:3][canary_lo:1][vm_err_streak:2][acoustic_events:8]
          ↑              MSB      [15]=SEC.21  [14]=SEC.20      [13:11]=FW.59  [10]=SEC.21  [9:8]=SEC.20     LSB ↑
          PANIC_COUNTER_DR0_SHIFT=16                                                                      raw uint8
   ```
   Без діаграми наступна людина (або ти за рік) не зрозумієш порядок бітів.
4. **Magic marker policy.** Якщо `0` — валідне значення поля (як `(0.0, 0.0, 0.0)` для Lorenz state), то ОБОВ'ЯЗКОВО потрібен окремий 32-бітний marker у сусідньому регістрі АБО 8-бітний sentinel у packed-регістрі. Маркер додати у §2.1. Якщо `0` валідно інтерпретується як «cold-boot default» (як колишні TinyML-пороги DR13/DR14 до HW.30: `0.0f` → fallback на дефолт), маркер не потрібен — достатньо range-check.
5. **Restore guard.** При читанні з RTC ПЕРЕД використанням — `isfinite()` для float, magic-check для structured fields, range-validation для цілочисельних. Захищає від bit-flip у backup domain (рідкісне, але документоване ST явище у high-radiation environments).
6. **Host-test bank.** Кожна нова фіча, що торкається RTC, повинна мати ≥3 host-тести на слово регістра: (a) cold-boot fallback, (b) warm-boot roundtrip, (c) corruption/bit-flip відкочується на default — і кличуть вони справжній пакувальник із заголовка, а не копію. Приклади: `test_sec10_dr0_*` (`soldier_dr0.h`), `test_ema_rtc_*` (`ema_filter.h`). Котрий регістр пишуть перед сном і в брауноуті, а котрий читають на старті, тримають піни тексту `main.c` у цілі `soldier`.
7. **Doc update.** Оновити §2 канонічну таблицю + §2.1 magic markers + cross-link з 00_07 (відповідний ID).

**DR15 зайнято FW.2 (freeze-contract), DR7 — маркер пробудження Standby (FW.66 (Б) · S5, 2026-10-11), DR13/DR14 і DR16 CCM-збірки — FW.54 (⚖️ 2026-10-13) — без власника лише DR17/DR18 CCM-збірки:** нова RTC-resident фіча після них йде у §2.3 (Flash-based KV store). FW.20-S2 anti-storm bitmap уже так маршрутизовано (resolution 2026-05-30).

### 2.3 Overflow strategy: Flash-based KV store [ARCH.28]

> **DR15 вже зайнято (FW.2 CCM Frame Counter, freeze-contract):** наступна фіча, що потребує RTC-resident state з переживанням VBAT-loss, не отримає **нового** регістра — але спершу зваж **реклемацію** під-використаного/mis-allocated DR (**§2.3.2**: часто дешевше за Flash-wear). Якщо реклемація не підходить — нижче три Flash-шляхи; **шлях A — ✅ host-імплементовано (2026-06-07)**, бо на нього вже маршрутизовано два споживачі (FW.54 wall-маркери/EMA, FW.20-S2 bitmap; FW.49 — ні: його wall-маркер `delta_t` — DR1, врізка §2.3.1). ⊕ 2026-10-13: перший із них сюди вже не їде — мітки сторожів синку FW.54 у RTC (⚖️ founder, §2.3.2), EMA — теж RTC (§2.3.1, група A); від FW.54 сюди в плані лишається хіба мітка тиші OTA `0x03`, а її дім (RTC-реклемація · Flash-KV · SRAM2-retain) той присуд не покрив — його тримає відкладення до bench (founder 2026-06-12, ⚠️ про OTA-буфер нижче).

> **✅ Шлях A — імплементація (host-first):** `firmware/common/flash_kv.{h,c}` + power-cut тести `firmware/test/test_flash_kv.c` (`make -C firmware/test flash_kv`). Дизайн AN4894-патерну під ECC WLE5: **елемент = один doubleword** `[value:32][key:8][flags:8][crc16:16]` (⚠️ корекція 2026-11-25: «програмування dw атомарне щодо ECC → порваного запису не існує» — для WL хибно. Dw, обірваний скидом чи втратою живлення посеред програмування чи стирання сторінки, може читатися стертим, сміттям, яке ловить `crc16`, або з ECC double error — `FLASH_ECCR.ECCD` і NMI, а вендорний `Default_Handler` — вічна петля; первинка — порт X-CUBE-EEPROM 3.0.0 для STM32WL, чий `EE_Init` перечитує кожен рядок своїх сторінок «to delete corrupted lines detectable through NMI». Лік — `firmware/common/flash_eccd.h`: під час перевіреного читання обробник NMI гасить ECCD і повертається, а читання віддає такий dw як 0 (поза ним — петля до пса, як доти), а 0 у форматі не є ні записом, ні заголовком, ні стертим — I1 у `flash_kv.c`; той самий обробник стоїть в образі Королеви, чия Flash-KV читає через нього ж; [`00_07`](00_07_Action_Plan_Tracker) FW.70), append-only «останній виграє», дві сторінки ping-pong із заголовками `SKV1|seq` + `FINI|seq` — **FINI програмиться останнім**, тож power-cut посеред compact лишає стару сторінку авторитетною; одне хибне читання (нуль від запізнілого NMI — припущення, судить стенд обривів) не вирок — кожен dw читають двічі, а розійшлось — судить третє; запис, що ліг не тим, гасять нулем — єдиним, що WL бере поверх записаного (RM0461 Rev 11 §3.3.8), — інакше `FINI` невдалого ущільнення, прочитавшись згодом, поховав би підтверджене після нього; тим самим нулем гасять і dw тіла, якого вже не бере стирання, а запис його обминає — до 2026-12-25 один такий dw спиняв журнал назавжди, бо ущільнення вимагало сторінки, стертої до останнього (мертвий заголовок спиняє й тепер — стелі в шапці `flash_kv.c`) (інваріанти I1–I4 там само; судить їх модель сторінки `firmware/test/test_flash_kv_model.c` — біда на кожній операції, і кожен інваріант має мутацію, що його вбиває; кремнію вона не атестує). Compact пропускає erase уже-чистої цілі (wear ÷2 у steady-state). Залізні примітиви ізольовано у `FlashKvOps` — host підставляє RAM-мок, MCU підставить `HAL_FLASH_Program/Erase` при HAL-фазі.
>
> **✅ Sibling — OTA contract blob writer (FW.52-г · SEC.20):** `firmware/common/flash_ota.{h,c}` reuse'ить ту саму `FlashKvOps`-абстракцію, але пише **простий blob** (не KV-журнал) — зібраний OTA-байткод у contract-сторінку **126** (`MRUBY_CONTRACT_FLASH_ADDR`). **Формат сторінки:** тіло від початку, далі стерті байти, а останній doubleword — контрольне слово `[CRC32:32 | версія:32]`; CRC32 (ISO 3309) — над усіма 2 040 байтами перед словом і над версією (LE). **Запис** (`Flash_Write_Contract`): стирання → тіло → контрольне слово → doubleword із RITE ОСТАННІМ → перечитати сторінку; `Flash_Contract_Install` повторює невдалий запис ще до двох разів із того самого RAM-буфера, без ефіру (перед кожною спробою — пес; за `PVDO` повтору немає). **Старт** (`Flash_Contract_Boot_Usable`) під повним RITE судить сторінку тією самою функцією (`Flash_Contract_Page_Valid`): перевірене читання `flash_eccd.h` кожного dw, лічильник нечитабельних читань (нуль у байткоді законний, тож судить лічильник, не значення) і сума; зійшлось — VM бере контракт, ні — вбудований контракт ери, а сторінку, що не зійшлась двічі поспіль, старт дотирає (разовий збій чи чужий ECCD, приписаний вікну читання, контракту не коштує). Версію живого контракту каже сама сторінка: її несе кадр ([`03_05 §2.1`](03_05_Hardware_Symmetric_Crypto_and_Security)), і до неї старт підтягує відсталий приплив `0x15` ([`03_06 §4`](03_06_Factory_Flashing_and_Key_Provisioning)). **Чого форма не лікує:** сторінка одна, тож невдача після стирання губить і стару програму; стійка помилка читання dw, якого стирання не рвало (дефект комірки — питання стенду), коштує валідного контракту, лік — новий OTA; стирання, що повернуло успіх, але лишило dw0 (знос), повторюється кожним стартом; без змонтованого KV чи з припливом 0 кадр про відкат не каже; ціле тіло з поганим кодом ловить лічильник трьох збоїв, і з 2026-12-23 — обох родів: виняток чи невалідний результат бачить саме коло, а зависання, `abort()` чи HardFault усередині VM — наступний старт за бітом `contract_open` (§2, рядок DR0). Третій поспіль — старт стирає сторінку й тим самим втіленням біжить на вбудованому контракті; SWD не потрібен. Прочитання машини під ратифікованим N=3, не новий присуд: винними лічаться скиди пса, HardFault і програмний (у вікні VM законного програмного скиду немає, а лишають його канарка й HardFault, чий маркер у RAM не вцілів); живлення, NRST і кома PVD — ні. **Ціна:** завислий у цьому вікні обробник переривання теж лічиться контрактом; два записи DR0 на коло. Полічений збій старт кладе в DR0 до озброєння PVD, тож кома чи чужий скид перед вироком його не губить і нового не вигадує. **Чого це не ловить:** контракт, що псує пам'ять, а падає вже поза вікном; байткод, що біжить довго, але не довше за пса; зависання, під яким щоразу сідає шина, — кома гасить біт раніше за пса. ⚠️ Лічильник гасить лише успішне коло: доки коло не біжить (grace до маяка, немає K_seed), «поспіль» рахує самі завантаження, — у Standby до живого набору (FW.54, умова 1 фліпу) це кожне пробудження. Біт живе в DR0, а backup-регістри «are not reset by system reset» (RM0461 Rev 11 §31.3.4); увесь ланцюг «зависання → пес → біт → лічильник → стирання» приймає стенд (RUNBOOK 2.5). Вендор порваних рядків теж не лишає (`EE_Init` у X-CUBE-EEPROM перечитує рядки своїх сторінок, «to delete corrupted lines detectable through NMI»). Host-тести — `test_flash_ota.c`, серед них випадкові поломки стирання й запису; HAL-glue `g_ota_flash_ops` у `main.c` (bench-фаза).
>
> ⚖️ **[SEC.20] Оновлення мусить довести, що записалось** (founder 2026-12-23 — «так» на питання «Робимо так: контрольне слово на сторінці, до трьох спроб запису на місці й версія у звіті зі сторінки?»; подано прозою в чаті, рекомендація машини; повна форма, моделі й два раунди адверсара — корпус естафет, `handoff/2026-12-23_sec20_contract_page_submission_v2.md`). **Подане дослівно:** (1) «**Контрольне слово.** У кінець сторінки з програмою дописуємо 8 байтів: суму всього записаного й номер версії. Після запису й на кожному старті сума має зійтись. Не зійшлась, і дерево працює на вбудованій програмі.» (2) «**Повтор на місці.** Запис не вдався — ще до двох спроб одразу, з власної памʼяті, без радіо. Не вийшло й тоді — версія вважається використаною, як і зараз.» (3) «**Чесний звіт.** Дерево називає версію, яка справді лежить на сторінці, а не ту, що в лічильнику.» «Правило захисту від старих версій не міняється.» **Підстава** — модель, «по 20 000 прогонів; частоту поломок задав я, на чипі цього ніхто не міряв»: за випадкових збоїв 20 % оновлення дійшло 19 386 проти 13 777 сьогодні, запустило сміття 0 проти 256, назвало не ту версію 0 проти 2 042. **Ціна:** «До двох зайвих стирань на невдалий запис.» · «Трохи роботи на старті після оновлення: рахувати суму 2 КБ. Час оцінено, не зміряно.» · «Трохи місця під код, скільки саме, покаже збірка.» · «Завод при прошиванні мусить стирати й цю сторінку, зараз не стирає.» **Чого не лікує:** «Стійко зіпсовану сторінку: повтор там майже не допомагає. Дерево лишиться на вбудованій програмі, і прийде тривога.» · «Якщо відмовить саме стирання, дерево чесно скаже стару версію, але тривоги не буде.» · «Сторінка одна, тож після невдалого запису стара програма теж зникає.» **Найслабше місце:** «обриви запису лише змодельовано. Справжній чип перевірить стенд у день першого оновлення.» **Чому зараз:** «сторінку читає основна прошивка, а оновлення по радіо її не міняє. Після остаточного блокування чипа формат уже не виправити.» 📌 **Машинне, не частина присуду:** сума — CRC32, бо загроза — порвані й зношені комірки, не атакер: справжність тіла довела печатка Ed25519 до запису, а хто може писати в сторінку 126 (WRP на неї не ставлять — її пише прошивка), перерахує й SHA без ключа. Старт підтягує відсталий приплив і дотирає сторінку лише після двох незбігів — повний текст v2, у чаті founder-у не названо. Відкинуто: не палити версію після невдалого запису — після скиду вузол кампанії не перепитує, перше невдале оновлення мовчало б, а версії між старою й новою лишались би прийнятними для повтору. Місце під код зміряно лінком (Arm GNU 13.2.Rel1, локально): +680 Б в образі логера, +720 Б в образі з радіо, RAM без змін.
>
> **Розміщення (freeze-contract):** сторінки **122-123** (`0x0803D000`-`0x0803DFFF`) — хвіст зайнятий: 124 = **per-device identity** (KEYL-session/K_seed/роль — `FLASH_KEY_ADDR`), 125 = **cluster membership** (KPUB — публічний ключ печатки OTA, `FLASH_OTA_KEY_ADDR 0x0803E800` + **KEYB `FLASH_BCAST_KEY_ADDR` @+40, dw-align** — FW.2 (в) двоключова модель [`03_05 §3.1`](03_05_Hardware_Symmetric_Crypto_and_Security); окрема сторінка, бо обидва per-cluster (⚠️ інструмента, що стирав би лише її, немає: заводський конвеєр стирає й переписує 124 і 125 разом — [`03_06 §2`](03_06_Factory_Flashing_and_Key_Provisioning)); первісний слот OTA-ключа `0x0803D000` мовчки колідував із цим KV-регіоном — mount стер би ключ), 126(-127) = OTA contract (`MRUBY_CONTRACT_FLASH_ADDR`), 127 = Queen UID. ⊕ **Лише образ логера mini (П3 — `soldier_lora_e5` і його гейтований близнюк; у самотесті журналу немає, [`00_07`](00_07_Action_Plan_Tracker) FW.70): сторінки 104–121** (`0x08034000`–`0x0803CFFF`) — сторінковий журнал логера (`LOGGER_JOURNAL_*` у `soldier/main.c`, формат — `firmware/common/logger_journal.h`); лінкер-карта mini кінчає образ перед сторінкою 104 (`LENGTH` і `ASSERT` у `stm32wle5jc_soldier.ld`), а MPU-розкладка образу логера лишає записуваними рівно 104–127 (`firmware/common/mpu_regions.h`) — діє, коли MPU увімкнено (SEC.21): сьогодні прошиваний образ іде без MPU, а розкладку компілює й лінкує лише gated-близнюк. На платі вузла ці сторінки лежать під кодом, тож розширення page-set Flash-KV «вниз від 122» (wear-бюджет нижче) на mini впирається в журнал. Mount + HAL-глю ✅ написано у `main.c` під One-Home гейтом `FLASH_KV_BASE_ENABLED` — через SEC.20 він живий у бойовому білді, тож журнал монтується вже сьогодні (`firmware`-гоча #18; `!mounted` → anti-rollback degraded-allow); верифікація erase/program — bench.
>
> **Wear-бюджет (зчеплений із каденсом пробуджень — за Б3 період WUT, FW.49):** 2 КБ сторінка = 254 елементи; запис «снапшот циклу» = K елементів/пробудження → erase раз на ⌊254/K⌋ циклів; 10k endurance × 2 сторінки. При K=4 це ⌊254/4⌋ = 63 пробудження на erase × 20 000 erase = 1.26 млн пробуджень: при realistic ≈ 2 год ([`02_03 §9.6`](02_03_BQ25570_MPPT_Nano_Power)) → століття. 🔴 **А оптимістичного кута в цього бюджету НЕМАЄ — і L4 його не дає:** відкинуті тези — «delta_t = 19.9 с → ~0.8 року» і (зведення ціни циклу 2026-09-27) «171.7 с → ~6.9 року»: обидва числа КУПОННІ (2 см²), а шапка `30_kinetics_delta_t.py` (тег `pre-reroot-2026-11-22`) прямо забороняє читати їх як інтервал вузла: на площі анкера (65–123 см²) та сама лаб-стеля дала б ≈ 3–5 с, і тоді 1.26 млн пробуджень минули б за 1.5–2.5 місяці. Швидкий край задає не енергія, а підлога каденсу — період WUT, якого в коді ще немає ([`00_07`](00_07_Action_Plan_Tracker) FW.49). ⚠️ Підсумок свідомо КОНСЕРВАТИВНИЙ — він не бере «compact пропускає erase уже-чистої цілі» з блоку вище, який у steady-state подвоює ресурс. ⛔ Підсумок писати РАЗОМ із множниками: голе число в цьому рядку неперевірне. Якщо польова delta_t впаде під ~5 хв стабільно — розширити page-set (4-8 сторінок, адреси вниз від 122) або лишити SRAM2-retain (≈ +0.18 µA у Standby — §1.10) свідомим trade-off (FW.54).
>
> **Bench-residual:** реальні `HAL_FLASH_*` глю + ECCD-шлях на кремнії + вимір erase-стійкості до LoRa RX-вікна. Рішення про ECCD-читання — у коді (2026-11-25, `firmware/common/flash_eccd.h`, обидва образи): під час перевіреного читання NMI повертається, читання віддає 0, кеш даних Flash скидається [⊕ 2026-12-24, за RM0461 Rev 11 §3.3.3 і ES0506 Rev 5 §2.2.5: перед читанням гасяться ОБИДВА прапорці — ECCC теж глушить нову помилку, — а у вікні нечитабельний кожен NMI, без огляду на біт ECCD; ⊕ 2026-12-25: вікно після читання тримають із запасом (`SILKEN_FLASH_NMI_HOLD`) — коли саме приходить NMI, довідник не каже, а той, що спізнився б за вікно, крутив би старт на порваному dw щоразу]; через нього читають Flash-KV, журнал логера й перевірку RITE контракту, а сирими лишились заводські сторінки 124 · 125 · 127 і ключі та UID Королеви — там ECCD, як і доти, зациклює старт — і тіло контракту під VM, яке старт тому спершу проходить перевіреним читанням (блок про `Flash_Write_Contract` ↑). Обірване стирання сторінки журналу логера: монтування й дамп беруть лише сторінку з валідним CRC-8 заголовка на своєму місці в кільці, а заголовок лягає лише на перевірено стерту сторінку; кожен dw журнал, як і Flash-KV, читає двічі, а розійшлось — судить третє; чи ліг запис, теж каже перечитане, тож мертва комірка вимірів не коштує: пара йде в наступний dw, а те, що лягло не тим, гаситься нулем (у дампі — `#X`), бо друга пара з тією самою міткою ділила б епоху; сторінку, що не бере заголовка, журнал обходить, і кільце тоді коротше на неї (межі — шапка `logger_journal.h`). Що про це каже довідник і що лишається кремнію (які дані віддає ECCD-читання, коли саме приходить NMI, чи ставить ECCC справді стертий dw) — шапка `flash_eccd.h`, там же стелі; судить стенд за словами `silken_flash_eccd_hits` · `silken_flash_eccd_nmi` · `silken_flash_eccr_nmi` (RUNBOOK §6).

| Шлях | Опис | Плюси | Мінуси | Коли вибирати |
|------|------|-------|--------|--------------|
| **A. STM32 Flash sector emulated EEPROM** ✅ host-impl | Дві 2 КБ-сторінки ping-pong під key-value store (журнальний append + compact) — реалізацію див. блок вище (`flash_kv.c`, key u8 → value u32; багатословний стан = кілька ключів). | Безкоштовно (Flash вже є), ємність сотні елементів/сторінку. | Erase блокує шину → `FlashKv_NeedsCompact()` назовні: викликач ущільнює поза LoRa RX-вікном. Wear ~10k cycles/сторінку — бюджет у блоці вище. | Стан, що мусить пережити VBAT-loss/SRAM2-off: мітка тиші OTA `0x03` у плані (її дім відкладено до bench; мітки сторожів синку FW.54 тримає RTC — ⚖️ 2026-10-13, §2.3.2), FW.20-S2 bitmap, config/calibration. |
| **B. SE050 secure objects** | Якщо `[SEC.6]`/SE050 на платі — SE secure objects + HW monotonic counters (сімейство SE не обрано, SE05x — кандидат, ⚖️ 2026-12-09: [`03_05 §3.7`](03_05_Hardware_Symmetric_Crypto_and_Security)). | Tamper-protected, не впливає на main Flash. Counters апаратно monotonic — ідеально для anti-replay. | +$2.40–3.25/unit BOM. I²C latency. | Security-sensitive state: rotation counters, signing certificates, key versions. Synergy з `[FW.17]` Hash Ratchet. |
| **C. Bit-перепакування** | Перейти на 16-бітні розрядні поля для тих uint32, що використовують реально <2¹⁶ діапазон (DR1 `last_wakeup_timestamp` сюди НЕ належить — unix-секунди, 30+ біт). | Нульова BOM-вартість, нульова latency. | Ризикує overflow'ом при патологічних сценаріях (вузол прокинувся у режимі OTA на >18 год, потрапив у IWDG storm, тощо). Складніше debug'ити. | Останній крок перед Flash-KV: коли packing може дати +1-2 регістри на дешеві поля. |

**Рекомендований порядок при наступній витрати DR15:** (1) спершу аудит packing'у (§2.2 крок 2) → (2) шлях C якщо є кандидати → (3) шлях A для рідко-оновлюваних → (4) шлях B якщо SE050 вже на платі. Ніколи не дублювати дані між RTC і Flash «про всяк випадок» — це джерело розсинхронізації.

#### 2.3.1 FW.54 RAM-state inventory — що пережити SRAM2-off (key→поле map)

> **Передумова.** У цільовому RTC-only режимі (§1.10, 300 нА) **RTC Backup Domain (DR0..DR19) виживає** — це його суть. Втрачається лише runtime-стан у SRAM. Тому інвентар ділить увесь file-scope стан `firmware/soldier/main.c` на три групи; у Flash-KV їде **лише** група C (RTC повний — §2).

**Група A — RTC-resident (вже безпечне, нічого не робимо).** Усе, що Phase 5 (Кенозис) пише у DR0..DR19: panic/acoustic, причина останнього ребуту `soldier_reset_cause` (`DR0[13:11]`, FW.59 — на пробудженні зі Standby читається звідси, а не з `RCC_CSR`), залишок пострілів про канарку `canary_evt_shots` (`DR0[15]`·`[10]`, SEC.21), `last_wakeup_timestamp`, mesh-relay payload+flag, `recent_mesh_dids` (mesh-кеш!), EMA (`ema_*`), Lorenz `(x,y,z)`+magic (лише ECB-збірка — FW.66 (Б) · S5, 2026-10-11), маркер пробудження (DR7, пише сам вхід у Standby), FW.2 Frame Counter (`tree_did` RTC більше не несе — `f(UID)` на boot, §7). Точна розкладка — §2 (не дублюємо). Виживає у RTC-only без жодних змін.

**Група B — ефемерне (per-wake, втрата НЕ важлива).** Scratch-буфери, що наповнюються щоциклу до використання й не несуть сенсу між пробудженнями: `lora_payload`/`encrypted_payload` (TX), `incoming_lora_payload`/`decrypted_rx_payload` (RX), ISR-прапорець `lora_rx_flag`, `delta_t_seconds` (рахується щоциклу), `current_contract_bytecode` (вказівник, ставиться на boot), `g_node_role`/`lorenz_seed[]` (читаються з Protected Flash на boot — §1.11/SEC.11), `fc_hiwater_cache` (межа FC — з Flash-KV `0x14` на boot; окремого прапорця її втрати немає — вирок рахують перед кожним кадром), маркер HardFault `soldier_fault_marker` (`.noinit`; переживає лише теплий скид, читається й гаситься першою дією `main()` — FW.59), прапорці перевіреного читання Flash `silken_flash_reading` · `silken_flash_eccd` (живуть одне читання) і лічильники `silken_flash_eccd_hits` · `silken_flash_eccd_nmi` · `silken_flash_eccr_nmi` для стенду (`common/flash_eccd.h`, FW.70). Персистити нічого.

⊕ **Логер П3 — RAM-only свідомо (лише образ логера mini, [`00_07`](00_07_Action_Plan_Tracker) FW.70).** `logger_journal` (`LogJ`, `soldier/main.c`): курсор, seq і останній якір монтування відновлює з Flash на кожному старті; у RAM живуть лише (1) перша половина пари — скид губить ≤ один вимір; (2) заряджений якір BOOT — новий на кожному старті за визначенням, лягає у Flash разом із першою парою (⊕ 2026-12-23, §12.4); (3) `write_fail` і пауза після провалу програмування — діагностика поточного втілення (рядок стану консолі); (4) лічильник серії мертвих сторінок від голови (`dead_run`) — скид обнуляє його разом зі зсувом курсора й seq, бо монтування бере голову з найновішого валідного заголовка; голову кільце не стирає й через скид. Межі — шапка `firmware/common/logger_journal.h`. Образ mini спить у STOP2, де SRAM живе; під Standby (FW.54) половина пари гинула б на кожному пробудженні, тож логера під Standby немає — вікно консолі й якір BOOT на пробудженні зі Standby не відкриваються (шапка `Logger_Boot`).

**Група C — must-survive, але RAM-only → Flash-KV ключі.** Стан, що мусить нести значення **між** циклами, але якому нема місця у RTC (DR0..DR19 практично повні — DR13/DR14 і DR16 CCM-збірки з 2026-10-13 тримає живий набір FW.54, без власника лише DR17/DR18 CCM-збірки, §2):

| Ключ | Поле(я) | Пакування (u32) | Споживач | Статус |
|------|---------|-----------------|----------|--------|
| `0x01` | *(не видано)* | — | — | ⛔ план WARN_ESC (FW.54) втратив предмет з HW.30: усі три його лічильники (`warning_counter` · `tinyml_threshold_invalid_count` · `fauna_skipped_low_vcap`) пішли разом із пʼєзо; ключа в коді не було ніколи, тож він вільний |
| `0x02` SYNC_WALL | *(не видається)* | — | — | ⚖️ founder 2026-10-13: мітка зойку живого набору — DR14 (§2, §2.3.2), Flash-KV їй не потрібен; ключа в коді не було ніколи |
| `0x03` OTA_SILENCE_WALL | `ota_last_chunk_rx` (wall-сек) | u32 | FW.27-B OTA re-request silence | план FW.54 (лише під OTA) — ключа в коді немає |
| `0x10`–`0x11` | *(вільні)* | — | — | Знято 2026-10-10 разом із видачею смуги FW.8 (гілка (Б), [`00_07`](00_07_Action_Plan_Tracker) FW.66): журнал Z-порогів записувався лише за гейтом, який не вмикала жодна злінкована чи прошита збірка (з 2026-09-27 його вмикав лише compile-only `hal_check_ccm`, а фабричний образ пише тільки `0x14`/`0x15`), тож записів під цими ключами немає в жодному журналі — ключі вільні, а не виведені |
| `0x12` DL_DLFC (видано 2026-09-29) | останній прийнятий DLFC адресних команд Rails → Солдат ([`03_05 §2.5`](03_05_Hardware_Symmetric_Crypto_and_Security)); пишеться в КЕНОЗИСІ ПІСЛЯ того, як ефект команди вже в журналі (at-least-once — ⚖️ founder 2026-09-29, врізка [`03_05 §2.5`](03_05_Hardware_Symmetric_Crypto_and_Security)) | u32 — DLFC цілком | FW.17 downlink-ревізія: `DL_CCM_KV_KEY_DLFC` (`firmware/common/downlink_ccm.h`), секція 1.14 `soldier/main.c`; свіжий журнал провіжну — першого й повторного (⚖️ 2026-09-29) — його не несе → DLFC 0 | gated (`DL_CCM_RX_ENABLED` = FW17). Процедура §2.3: лічильник безпеки, реклемації RTC під нього немає, SE050 на платі немає, запис — лише на прийняту команду |
| `0x13` FW17_KEYVER | ratchet `key_version` (САМ ключ у Flash-KV НЕ їде — append-журнал не стирає; boot re-derive з K0). Пишеться ПЕРШ ніж ключ зміниться (`Key_Ratchet_Commit`): без запису ротації нема | `[rsv:16 \| version:16]` — версія в молодших бітах, як її пише й читає код | FW.17 ротація ключа ([`03_05 §3.8`](03_05_Hardware_Symmetric_Crypto_and_Security)) | gated (`FW17_RATCHET_ENABLED=0`); споживач ✅ у `main.c` — RX 0x9E → КЕНОЗИС-write, boot `Key_Ratchet_Apply`; активація після FW.2 CCM |
| `0x14` FW2_FC_HIWATER | монотонна межа Frame Counter (high-water > усіх переданих FC; політика — [`03_05 §2.1`](03_05_Hardware_Symmetric_Crypto_and_Security) 📐) | `[frame_counter:24 \| rsv:8]` (значення ≤ `0xFFFFFF`; інше = сміття → floor відсутній) | FW.2 безумовна nonce-унікальність через cold-boot (`common/fc_hiwater.h`) | gated (`FW2_CCM_ENABLED=0`); споживач ✅ у `main.c` — boot-кеш після mount'а, КЕНОЗИС-advance, сторожа `Fc_Hiwater_Guard` перед пакуванням кадру, floor у `Load_Frame_Counter`; host-тести `test_flash_kv.c`; заводський журнал SEC.3 пише `1` — FC стартує біля нуля ([`00_07`](00_07_Action_Plan_Tracker) SEC.41) |
| `0x15` SEC20_OTA_VER | OTA version high-water — монотонна межа застосованої версії (кожен APPLY мусить > неї, інакше REJECT); кожен провіжн дерева — перший теж (⚖️ 2026-09-29) — пише її конвеєром = `clusters.ota_version_hiwater` у свіжий журнал, де поруч лише якір FC `0x14` = 1 (SEC.41) (`FactoryFlashing::FlashKvImage`, FW.17 — [`03_05 §3.8`](03_05_Hardware_Symmetric_Crypto_and_Security)) | u32 (0 = ще не застосовано → перший OTA свіжий) | SEC.20 anti-rollback (`common/ota_antirollback.h`); споживач ✅ у `main.c` — OTA APPLY-гейт + Commit, compact у КЕНОЗИСІ | **live (НЕ-gated — перший не-gated Flash-KV споживач)** |
| `0x20` S2_BITMAP | anti-storm журнал поколінь маяка (sliding window; покоління = `unix_ts/900`) | 1 dw: `[gen_hi:24 \| window:8]` (один dw — пара gen↔window не розходиться між двома записами; обірваний dw нечитабельний (перевірене читання віддає 0), стертий чи сміття, яке ловить `crc16`, — і тоді діє попереднє покоління — §2.3, корекція 2026-11-25; gen завжди ≤ 2²⁴) | FW.20-S2 повний mesh-relay ([`03_02 §5а`](03_02_Queen_Gateway_Firmware)) | gated (`FW20_MESH_RELAY_ENABLED=0`); persist ✅ host (`common/beacon_dedup.h` + power-cut тести); споживач ✅ у `main.c` — boot-load після mount'а, Mark у RX, КЕНОЗИС-persist |
| `0xF0` · `0xF1` *(лише стенд)* | номер запису стенда обривів · його давній запис: пишеться раз, до першого обриву; після збою несе його код, після втрати — нуль | u32 | `firmware/common/torn_bench.h`, образ `soldier_lora_e5_torn` | вузлові не видано: після стенда сторінки 122–123 стирають (RUNBOOK §6) |

> **Головний wall-маркер delta_t — НЕ Flash-KV ключ.** «Wall-секунди останнього energy-sufficient циклу» (базу рухає `Silken_Wake_Delta_Seconds`, `firmware/common/wall_time.h`; до енергогейта S2 — останнього пробудження, бо з HW.30 базу рухає кожне) [⊕ 2026-12-19: енергогейта за Б3 немає (⚖️ Б4, ADR wake-source вище), тож маркер — wall-секунди останнього пробудження] переселяє **семантику** `last_wakeup_timestamp` (DR1: tick-сек → wall-сек) — реюз наявного RTC-регістру, а не нова Flash-фіча. Тож FW.49 timebase **не** додає Flash-write/цикл; у Flash-KV їдуть лише вторинні маркери (`0x03` під OTA; `0x02` не видається — мітка зойку в DR14, ⚖️ founder 2026-10-13), що деградують м'яко (втрата → м'який re-ask після grace).

**K (елементів/пробудження) + звірка wear-бюджету.** (Спершу: чи треба Flash для live-набору взагалі — **ні**, він вміщується у RTC-headroom, **§2.3.2** — ⊕ ⚖️ founder 2026-10-13: живий набір туди й іде, тож бюджет нижче лишається для `0x03` під OTA і gated bulk. Нижче — бюджет на випадок, якщо headroom свідомо лишають Lorenz/іншому стану й live-набір таки їде у Flash.) Live-набір групи C = {`0x02`, `0x03`} (`0x01` з HW.30 предмета не має). Консервативно (snapshot-every-cycle = пишемо КОЖЕН live-ключ щоциклу) → **K=2 < K=4** припущення бюджету (вище). Реалістично (write-on-change — Flash-KV append-only «останній виграє») у steady-state не змінюється майже нічого: `0x02` пишеться лише на sync-запит, `0x03` — лише під OTA → **K ≲ 1**. Отже для каденсу ≈ 2 год (realistic) бюджет — століття, і це **безпечна нижня межа**; швидкого краю бюджет не має, доки не задано підлогу каденсу WUT (FW.49) — купонні числа L4 його не заміняють. Якщо FW.8 + FW.20-S2 активуються разом (⊕ 2026-10-06: FW.8 ⚫ — не активується, тож сценарій звужується до FW.20-S2, а «~6–8» нижче пораховано з двома ключами FW.8 — без них не перераховано) і знадобиться snapshot-every-cycle, K зросте у бік ~6–8 → erase раз на ⌊254/K⌋ циклів; навіть тоді при realistic delta_t це десятиліття, а за каденсу в хвилини й швидше — роки й місяці → застосувати «розширити page-set» (вище), рішення — разом із підлогою WUT.

> **⚠️ OTA-буфер збирання — окремий випадок (НЕ Flash-KV).** Стан OTA (`ota_buffer` + `ota_chunk_received` + `received_ota_seal` + лічильники чанків) — порядку КБ, і він **мусить** пережити STOP2 (⊕ ціль — Standby, ⚖️ 2026-10-05: там RAM гине щопробудження, тож пережити мусить уже його — §1.10), бо FW.27-B re-request добирає пропущені чанки **між** пробудженнями (Солдат у STOP2 пропускає частину broadcast — §4.6). Класти ~КБ у Flash-KV щоциклу = K у сотні dw → wear-смерть за дні: **неприйнятно**. Висновок для 👤-розвилки (persist-кожен-цикл vs SRAM2-retain): SRAM2-retain — рішення **per-mode, не глобальне**. Steady-state = RTC-only (300 нА); на час активної OTA-кампанії — тимчасово SRAM2 retention ON, потім назад у RTC-only. Кампанія рідкісна, але не коротка: збирання на дереві триває тиждень-два (модель, не кремній — [`03_02 §5.1.1`](03_02_Queen_Gateway_Firmware)). Висновок це переживає: ≈ 0.18 µA утримання (§1.10) за два тижні — ≈ 0.2 Кл із ≈ 259 Кл на рік (`tools/firmware/primary_cell_life.rb`). Це знімає і wear, і відмову «OTA ніколи не збереться під SRAM2-off».

#### 2.3.2 RTC headroom — чи можна звільнити DR замість Flash (FW.54 reclamation)

> **Виклик премісі.** §2/§2.2/§2.3 кажуть «20 регістрів зайнято → нова фіча у Flash». Це правда про **allocation**, але НЕ про **utilization**: кілька DR несуть жменю реальних біт у 32-бітному слоті, а один тримає write-once стан там, де він не потрібен. Перш ніж платити Flash-wear (§2.3) — є дешевший RTC-headroom. Реклемація розкладена по трьох осях.

**Вісь 1 — ширина (під-використані біти).** Кілька слотів несуть <8 біт корисного:

| DR | Реальні біти | Реклемація | Ціна |
|----|--------------|------------|------|
| `DR2` `has_mesh_relay` | **1** (прапорець 0/1) | → біт у DR0 ⇒ **DR2 вільний**; вільного там немає (`[14]` — `contract_open` SEC.20, `[15]` — залишок пострілів SEC.21), тож спершу звільнити байт `acoustic_events` (`DR0[7:0]`, писача з HW.30 немає) | нуль, mode-independent |
| `DR13` / `DR14` | 0 — з HW.30 не несуть нічого | реклемація не потрібна: TinyML-пороги пішли з пʼєзо ⇒ звільнені, з 2026-10-13 зарезервовано FW.54 (§2) | нуль |
| `DR19` `LORENZ_STATE_MAGIC` | 32 (чистий маркер) | ~~5-біт sentinel у `DR0[15:11]`~~ — ⊕ 2026-10-10 не вміщається: `[13:11]` зайняла причина ребуту (FW.59), `[14]` — `contract_open` (SEC.20), `[15]` — залишок пострілів канарки (SEC.21); і DR19 тепер несе ще рішення пробудження зі Standby (рядок DR16-DR19 §2). Тиску звільняти його немає: гілка (Б) звільняє DR16–DR18. ⊕ FW.66 (Б) · S5, 2026-10-11: рішення пробудження з DR19 знято (власний маркер — DR7), а CCM-збірка не тримає жодного з DR16–DR19 | — |

> `has_mesh_relay` (1 біт) сідає в DR0 **без жодного нового регістру**, щойно там звільнять байт `acoustic_events`. ⊕ 2026-09-29 (HW.30): `warning_counter`, головний live-споживач FW.54, що мав сісти туди ж, пішов разом із пʼєзо.

**Вісь 2 — частота запису (інверсія RTC↔Flash).** RTC backup безкоштовний щодо wear; Flash має wear + erase-блокує-шину. Оптимум: **write-ONCE → Flash** (нуль wear, ідеально), **часто-оновлюване → RTC**. Зараз **навпаки**:

- `DR7` `tree_did` — **write-once identity** у дефіцитному wear-free RTC; а часто-оновлюваний FW.54-стан (§2.3) виштовхується у wear-prone Flash. Інверсія.
- DID уже відомий провіженінгу: K_seed деривується **з DID** (`SilkenNet::SeedDerivation`, `info = "silken-lorenz-seed|<DID>"`; firmware-дзеркало — SEC.11 / §2) → щоб запекти K_seed у Protected Flash, host **мусить** знати DID на провіженінгу.
- ⚠️ Firmware до 2026-06-12 **самогенерував** DID з UID **⊕ true_random** і тримав лише в DR7. Наслідки: (1) DID **не VBAT-durable** → повний розряд EDLC (зимовий голод Солдата — [`02_03 §9.8а`](02_03_BQ25570_MPPT_Nano_Power), HW.44 — а cold-start machinery саме й існує, бо VBAT-loss очікуваний) **сиротив identity/гаманець** новим random-DID; (2) DID **не відтворюваний** → провіженінг не міг його передбачити, лише device-first (пристрій репортить → host деривує K_seed 2-м проходом).
- ✅ **ВИРІШЕНО (founder 2026-06-12): детермінований DID = f(UID)** без random — recompute на boot з always-present UID `0x1FFF7590`, зберігати нічого (кеш теж не потрібен) ⇒ **DR7 вільний** (⊕ 2026-10-11 — зайнятий знову маркером пробудження Standby, FW.66 (Б) · S5) + DID VBAT-durable + однопрохідна фабрика. Канон механізму — **§7** (`did_derive.h` + Ruby-дзеркало `SilkenNet::DidDerivation`, golden freeze-contract обабіч). Альтернативу backend-assigned→Protected Flash відхилено (без self-derivation пристрій не має identity поза фабричним транскриптом; Flash-write на провіженінгу зайвий). Колізії ловить фабрична DB-unique-перевірка — деталі §7.

**Вісь 3 — durability-клас (transient operational).** RTC backup = VBAT-durable. Та частина стану потребує лише warm-STOP2-виживання, не VBAT-durability, і має прийнятну loss-on-power-cut семантику:

- `DR3`–`DR6` mesh-relay payload + `DR8`/`DR9`/`DR11` anti-pingpong кеш — транзитний/операційний (чужий пакет у транзиті; recent-DID дедуп). Втрата на cold-path безпечна (мережа має TTL/retry). У RTC лише щоб пережити майбутній SRAM2-off.
- **Реклемація (mode-coupled):** під per-mode SRAM2 (§2.3.1 OTA-висновок: SRAM2 ON лише на час кампанії, RTC-only у steady-state) цей клас живе у SRAM → до **~8 регістрів** звільняється. Ціна: зчеплено з per-mode рішенням + втрата mesh-стану на холодних шляхах. `recent_mesh_dids` додатково стискається до 16-біт DID-хешів (3 у ~1.5 рег) ціною рідких хеш-колізій.

**Синтез + bottom-line для FW.54.** Усі 20 *allocated*, але мапа mis-allocated по трьох осях. Дешева реклемація (Вісь 1: DR2; `warning_counter` у `DR0[15:11]` — ці біти відтоді зайняли FW.59, SEC.20 і SEC.21) **повністю розміщує live-набір FW.54 у RTC — Flash-KV для нього НЕ потрібен**. ⊕ 2026-09-29 (HW.30): live-набір звузився до двох wall-маркерів (`0x02`/`0x03`), а вільних регістрів уже без жодної реклемації три (DR7 · DR13 · DR14) (⊕ FW.66 (Б) · S5, 2026-10-11: DR7 зайняв маркер пробудження Standby, зате CCM-збірка звільнила DR16–DR19). ⊕ ⚖️ founder 2026-10-13 (врізка нижче): живий набір — у DR13 · DR14 (і DR16 CCM-збірки) без пакування Вісі 1, тож в ECB-збірці `soldier_unix_ts` Standby не переживає. Flash-KV (§2.3) лишається виправданим лише для (а) gated bulk (FW.20-S2 bitmap; FW.8 config — ⚫ 2026-10-06) ЯКЩО активуються, і (б) **не** OTA-буфера (це per-mode SRAM2, §2.3.1). Найбільший одиничний чистий виграш — **Вісь 2 (DR7/DID)**, що заразом закриває latent identity-orphaning. Порядок при наступній витраті регістру (доповнює §2.3): **(0) реклемація DR — Вісь 1 → Вісь 2 → Вісь 3 перед будь-яким Flash**.

> ⚖️ **Живий набір FW.54 — у RTC, не у Flash-KV і не в SRAM2: founder 2026-10-13 («FW.54 - так на рекомендацію»; подання — [`00_07`](00_07_Action_Plan_Tracker) FW.54).** **Присуд:** мітки, якими сторожі синку замінять лічильники пробуджень ([`03_02 §5а`](03_02_Queen_Gateway_Firmware) ⚠️), живуть у RTC — CCM-збірка: DR13 (останній ПОВНИЙ синк) · DR14 (останній зойк) · DR16 (`soldier_unix_ts`, із гасінням DR19); ECB-збірка: DR13 · DR14, а `soldier_unix_ts` у ній Standby не переживає; ключ Flash-KV `0x02` не видається, пакування Вісі 1 для живого набору не робиться (відкладення 06-12 чинне). Рішення записане зараз, реклемацію й слоти робить реалізація сторожів, яку гейтує календар на кремнії. OTA-буфер збирання й мітка тиші OTA (`0x03`) у присуд НЕ входять — їх і далі тримає відкладення до bench (founder 2026-06-12; §2.3.1, ⚠️ про OTA-буфер). **Підстава:** перша половина того відкладення — «приймати з виміряним floor» — варіантів для живого набору не розрізняє: RTC-домен живий у Standby за будь-якого floor (ні енергії, ні зносу), Flash-KV платить знос і блок шини на erase, а SRAM2-retain режим 2026-10-05 лишив свідомою ціною +0.18 µA; другу — «Вісь-1 пакування … churn DR-розкладки без підтвердженої економії передчасний» — присуд не зачіпає: наявні поля не пакуються, мітки лягають у регістри, яких розкладка не тримала. **Ціна:** в ECB+Standby межа кроку SEC.42 брала б кап після кожного пробудження (ціна, не заборона ECB+Standby); у CCM-збірці без власника лишились DR17/DR18, в ECB — жодного; розкладку вирішено до виміряної економії Standby. **Найслабша ланка (дослівно з подання):** склад набору виведено з плану сторожів, не з реалізації — четвертій мітці в ECB-збірці слота не буде. ⚠️ **Виправлено ПІСЛЯ «так» (адверсар 2026-10-13):** «четверта» — рахунок редакції з трьома слотами; у застосованій редакції без пакування в ECB-збірці регістра немає вже третій мітці (`soldier_unix_ts`), а запас CCM-збірки для четвертої (DR17/DR18) — машинне читання карти §2, founder його не бачив. ⚠️ Застосовано редакцію подання без пакування Вісі 1 (коміт `5f9b52a9a`); попередня редакція (`5071c282e`) брала третій слот ECB саме цим пакуванням — «так» ядру обох редакцій (живий набір у RTC) спільне.

### 2.4 Helper macros sketch (RTC_BKUP_Read32 / Write32) [ARCH.28]

Поточний код використовує `HAL_RTCEx_BKUPRead(&hrtc, RTC_BKP_DRn)` / `HAL_RTCEx_BKUPWrite(&hrtc, RTC_BKP_DRn, val)` напряму у ~12 місцях `firmware/soldier/main.c` + ~3 у `firmware/queen/main.c`. Це робоче рішення для нинішньої стадії, але втрачаємо логування. Майбутній рефакторинг (deferred):

```c
// Запропоновані обгортки (ще НЕ застосовані — це freeze-контракт SSOT для §2):
#define RTC_BKUP_READ32(reg)         HAL_RTCEx_BKUPRead(&hrtc, (reg))
#define RTC_BKUP_WRITE32(reg, val)   HAL_RTCEx_BKUPWrite(&hrtc, (reg), (uint32_t)(val))
// Опційно — debug-build trace:
#if RTC_BKUP_TRACE_ENABLED
  #define RTC_BKUP_WRITE32(reg, val) do { \
      DBG_RTC("DR" #reg " <- 0x%08lX", (uint32_t)(val)); \
      HAL_RTCEx_BKUPWrite(&hrtc, (reg), (uint32_t)(val)); \
  } while (0)
#endif
```

> **Чому НЕ застосовуємо зараз:** заміна 15 викликів торкається hot path (Phase 5 STOP2-write і ARCH.21 PVD callback) — кожне торкання переписує піни цілі `soldier`, які тримають ці рядки дослівно, і потребує перевірки родини `test_sec10_*` + усього існуючого test-bank. Користь — лише консистентність + опційне трасування. ROI на нинішній стадії негативний; повернутися до цього при рефакторингу під RTOS (ARCH.29) або при першому реальному debug-сесії з польового пристрою.

> **Cross-link:** `00_07 ARCH.28` — RTC Backup Domain allocation policy.

---

## 💾 3. Soldier RAM Budget (~2 KB з 64 KB SRAM)

| Змінна | Тип | Розмір | Призначення |
|--------|-----|--------|-------------|
| `aes_key[4]` | `uint32_t` | 16 B | AES-128 LoRa ключ (post-ARCH.42; Soldier; per-device через HKDF) |
| `lora_payload[16]` | `uint8_t` | 16 B | Вихідний payload перед шифруванням |
| `encrypted_payload[16]` | `uint8_t` | 16 B | Зашифрований payload для Radio.Send |
| `mesh_relay_payload[16]` | `uint8_t` | 16 B | Транзитний зашифрований mesh-пакет |
| `recent_mesh_dids[3]` | `uint32_t` | 12 B | Кеш DID для anti-pingpong (FW.21: shrunk 8→3, vcap_x10 запаковано у low 16 біт DR12 щоб звільнити DR11) |
| `incoming_lora_payload[256]` | `uint8_t` | 256 B | Вхідний LoRa буфер (volatile) |
| `decrypted_rx_payload[256]` | `uint8_t` | 256 B | Розшифрований вхідний потік |
| `ota_buffer[1024]` | `uint8_t` | 1024 B | OTA байт-код (assembly buffer) |
| `ota_chunk_received[256]` | `uint8_t` | 256 B | OTA dedup — байт-прапорець на чанк (не біт); індексів 256, але тіло коротше: в `ota_buffer` влазить 93 чанки по 11 Б, а найдовша кампанія — 72 (бітмапа перезапиту, [`03_06 §4`](03_06_Factory_Flashing_and_Key_Provisioning)) |
| **Всього** | | **~2 KB** | Лише перелічені змінні (аудіо-буферів з HW.30 немає); повну статику TU міряє CI-гейт [FW.26] (`firmware/scripts/check_ram_budget.sh --hal-objects`) |

**Стек — окремо від статики:** перевірка печатки OTA бере пік ≈2.0 КБ (FW.23, статичний граф GCC, [`03_06 §4`](03_06_Factory_Flashing_and_Key_Provisioning)) — проти 12 КБ стек-резерву, чий One-Home до продового `.ld` — `firmware/sim/wle5_bench/stm32wle5.ld` (`__stack_reserve__`); ⊕ 2026-10-09: карта образу для mini (`hal_glue/boards/lora_e5/stm32wle5jc_soldier.ld`) несе його дзеркало, і рівність судить CI (крок FW.26), а ELF образу проходить той самий бюджет статики Солдата. Рахується поверх глибини місця виклику (RX-гілка головного циклу), а не від нуля. Окремий вимір — слід стеку прогону mruby-контракту ECB-ери від входу раннера: 2 896 Б (QEMU, FW.55, 2026-06-11).

**Купа mruby — третя частина SRAM, поза статикою й стеком:** виміряне плато `_sbrk` прогону контракту ECB-ери (FW.55, QEMU, newlib-nano; 2026-06-11) — **38 392 Б** консервативно (із зонд-оверхедом ~+4–5 КБ; чистий ~34 КБ; live-set ~27 КБ — простір для жорсткого капу `_sbrk`, GC-on-OOM ціною GC-тиску); метод — фіт-гейт §12.7. Що лишається з 64 КБ після статики, стеку й купи, — стеля, під яку TinyML-актив обирав топологію ([`03_03 §4.3`](03_03_TinyML_Acoustic_Inference)).

---

## 👑 4. Queen — Архітектура Шлюзу-Агрегатора

### 4.1 Апаратна Платформа — дім [`03_02 §10`](03_02_Queen_Gateway_Firmware)

Повна HAL-периферія Королеви (включно з `hspi1` → W25Q32JV NOR Flash, ARCH.35 Overflow Tier) — [`03_02 §10`](03_02_Queen_Gateway_Firmware). Тут лишається лише те, що Queen ділить із Soldier ту саму MCU-платформу — родину STM32WLE5 (Queen — `JC`, [`02_05`](02_05_Queen_Hardware_and_Starlink); вузол — `CC`, §1.1), а отже й той самий ISR-каркас (§6 нижче).

### 4.2 Загальний Lifecycle

```
Init → Radio.Init → Radio.SetChannel → Lora_Phy_Apply_Tx/Rx [FW.61] → Radio.Rx(0xFFFFFF) [infinite]
┌─────────────────────────────────────────────────────────┐
│  while LoRa_Rx_Ring_Pop(rx_payload, &rx_rssi):  [FW.3]  │
│    1. AES-128-ECB Decrypt (16 bytes) [post-ARCH.42]    │
│    2. OTA Reflex Shot (if ota_is_active)               │
│    3. Extract sender DID (bytes 0-3)                   │
│    4. Process_And_Cache_Data(DID, payload, RSSI)       │
│    5. Radio.Rx(0xFFFFFF) → next pop                    │
│                                                         │
│  if Flush_Due(…) — кеш ≥ 45, 1 год або повтор:         │
│    Health-блок у QATT-v2 header (ARCH.54; DID=0 retired)│
│    [MX_CRYP re-init → CRYP_KEYSIZE_256B + coap_key]   │
│    Flush_Cache_To_Rails() → CoAP PUT (AES-256-CBC)     │
│    [restore → CRYP_KEYSIZE_128B + LoRa aes_key — SEC.8]│
└─────────────────────────────────────────────────────────┘
```

### 4.3–4.5 CIFO-кеш · Flush до Rails · OTA Reflex Shot — дім [`03_02`](03_02_Queen_Gateway_Firmware)

Три ланки Queen-конвеєра описані в її власному домі, і кожна там **повніша**: `struct EdgeCache` + алгоритм евікції — [`03_02 §2`](03_02_Queen_Gateway_Firmware) · flush до Rails і повний цикл AT-взаємодії з модемом — [`03_02 §3`](03_02_Queen_Gateway_Firmware) + [`03_02 §4`](03_02_Queen_Gateway_Firmware) · OTA-бродкаст — [`03_02 §5`](03_02_Queen_Gateway_Firmware).

> ⛔ **Не відтворювати їх тут — виміряно й відкинуто 2026-09-04 (DOC-T.98), і копія була НЕБЕЗПЕЧНА, а не просто зайва.** Оголошений периметр цієї сторінки — «життєвий цикл, переходи сну, ISR»; евікційна політика кешу, AT-послідовність модема й парсер OTA-чанка не є жодним із трьох. Три виміряні розходження: `struct EdgeCache` стояв **без поля `int8_t snr`** [E.8], але з підсумком дому (`50 слотів = 1150 байт` — при чотирьох полях це 22 Б × 50 = 1100, тобто арифметика ламалась на власному рядку) · крок flush вчив граматики `AT+CCOAPNEW`/`AT+CCOAPSEND`, яка, за домом, належить родині SIM7020, а в документах SIM7070 її немає (FW.56 додав обовʼязковий `AT+CDNSGIP`, FW.3 замінив блокувальний `HAL_Delay` на response-driven токенайзер) — тобто послідовності, якої документи нашого модема не знають · HAL-таблиця не знала `hspi1` → W25Q32JV (ARCH.35 Overflow Tier).

### 4.5а Downlink Opcode Map — Canonical SSOT [DOC.4]

Карта маркерів downlink-пакетів (CoAP Rails→Queen та LoRa Queen→Soldier). Будь-який новий downlink-CMD **повинен** додаватися сюди до імплементації, щоб уникнути колізій. Опкоди розташовані у безпечному діапазоні `0x99..0x9F` (значення байтів, що не зустрічаються як прийнятні DID-prefixes у telemetry uplink — DID = murmur3-fmix32 від UID (§7) — старший байт `0x99..0x9F` так само малоймовірний).

| Опкод | Назва | Напрямок | Лінк | Документ | Статус |
|-------|-------|----------|------|----------|--------|
| `0x55` | OTA_REQ_MARKER (Magic Re-Request) | Soldier→Queen | LoRa **uplink** | [`03_02 §5.1.3`](03_02_Queen_Gateway_Firmware) | ✅ FW.27-B (2026-05-02) · ✅ [FW.68] 2026-10-09: `total = 0xFFFF` — перезапит трейлера печатки (маска відсутніх блоків — перший байт bitmap); Королева зойк лише записує й віддає боргом — рефлекс-пострілом на наступні кадри того ж DID; розкладка — `firmware/common/ota_rerequest_wire.h` |
| `0x56` | SYNC_REQ_MARKER («Королево, час!» / cold-boot hello: DID + secs_since_sync + 'S' + vcap_mv у байтах 11..12) | Soldier→Queen | LoRa **uplink** | [`03_04 §2.1`](03_04_mruby_Lorenz_Attractor) (ARCH.41-C) | ✅ hello + Queen-перемотка маяка; drift-watchdog re-request вшито у ФАЗУ 4 — 0x56 ПОВЕРХ телеметрії за cooldown-гейтом (2026-07-12, [`03_02 §5а.1`](03_02_Queen_Gateway_Firmware) ③) |
| `0x57` | DEVICE_EVT_MARKER (device-event: `[code:1\|arg:4\|'E':1\|TTL:1\|seq:2\|vcap:2]`; code 0x02=canary-trip) | Soldier→Queen→Rails | LoRa **uplink** + CoAP `device/event/<uid>` | `firmware/common/device_event.h` + [`03_05 §2.2а`](03_05_Hardware_Symmetric_Crypto_and_Security) | ✅ SEC.21 L1 (Королева витягує cleartext → підписує EDSK тегом QEVT1 → `DeviceEventWorker` verify gateway-origin; trust L1-observational, ніколи не money-path) |
| `0x99` | OTA_MARKER (bytecode chunks) | Rails→Queen→Soldier | CoAP (poll-fetch [FW.60])/LoRa | [`03_02 §5`](03_02_Queen_Gateway_Firmware) | ✅ |
| `0x9A` | ⛔ **RETIRED** — колишній CMD_SET_THRESHOLDS (Lorenz Z per-tree, FW.8) | — | — | [`03_04 §5.3`](03_04_mruby_Lorenz_Attractor) | ⛔ виведено 2026-10-10 гілкою (Б) ([`00_07`](00_07_Action_Plan_Tracker) FW.66) лок-степом: приймача в прошивці й кадру в Rails немає (`downlink_ccm.h` · `Downlink::CommandFrame`); байт **НЕ перевикористовувати** — виведений, але не вільний |
| `0x9B` | CMD_OTA_SEAL (Ed25519-печатка OTA: 6 сегментів підпису + версія) | Rails→Queen→Soldier | CoAP/LoRa | [`03_06 §4`](03_06_Factory_Flashing_and_Key_Provisioning) | ✅ FW.23 (2026-05-02; Ed25519 — 2026-10-06) |
| `0x9C` | CMD_TIME_SYNC (envelope) | Rails→Queen | CoAP (кожна poll-відповідь [FW.60]) | [`03_02 §5а`](03_02_Queen_Gateway_Firmware) | ✅ FW.20 |
| `0x9F` | OTA_FETCH_HINT (анонс кампанії: `[0x9F][fw_id:4 BE][total:2 BE]`) | Rails→Queen | CoAP (poll-відповідь) | [`03_02 §4а`](03_02_Queen_Gateway_Firmware) | ✅ FW.60 |
| `0x9D` | ⛔ **RETIRED** — колишній CMD_SET_AUDIO_THRESHOLDS (TinyML per-Soldier) | — | — | [`03_05 §2.5`](03_05_Hardware_Symmetric_Crypto_and_Security) | ⛔ виведено 2026-09-29 разом із пʼєзо (HW.30) лок-степом: приймача в прошивці й кадру в Rails немає (`downlink_ccm.h` · `Downlink::CommandFrame`); байт **НЕ перевикористовувати** — виведений, але не вільний |
| `0x9E` | CMD_ROTATE_KEY (hash-ratchet advance-to-version) | Rails→Queen→Soldier — адресний CCM-кадр 17 Б ([`03_05 §2.5`](03_05_Hardware_Symmetric_Crypto_and_Security)) | CoAP/LoRa | [`03_05 §3.8`](03_05_Hardware_Symmetric_Crypto_and_Security) | 🟡 FW.17 (приймач Солдата й черга — CCM-форма; активація — після FW.2 CCM; Rails-ногу ревізії реалізовано 2026-09-29) |
> 🔴 **Політика розширення — і простір `0x99..0x9F` ВИЧЕРПАНО: вільних значень у ньому НЕМА жодного** (усі сім зайняті таблицею вище — RETIRED `0x9D` і `0x9A` теж, бо виведений байт не повертається в обіг; плюс `0x55`/`0x56`/`0x57` на uplink-боці). Тобто гілка «обговорити перепакування або новий безпечний діапазон» більше не запасна — вона єдина. Перед додаванням нового опкоду: (1) перевірити цю таблицю, (2) **обрати діапазон, а не значення** — і обґрунтувати, чому нове старше-байтове вікно не колідує з DID-префіксами телеметрії (саме ця властивість і зробила `0x99..0x9F` безпечним), (3) задокументувати тут І у відповідному функціональному документі (03_02/03_05/05_02). ⚠️ Зайнятість перевіряй ТАБЛИЦЕЮ, не цим абзацом: припис, що називає конкретне вільне значення, стає невиконуваним рівно тоді, коли хтось те значення займе — а зайняти його приходять сюди ж.
>
> **Ключ LoRa-шару (CCM-ера, FW.2 (в)):** кластерні опкоди цієї карти — downlink-broadcast (`0x99` · `0x9B` · `0x9C`) та uplink-кадри (`0x55`/`0x56`/**`0x57`**) — їдуть 16B ECB на **cluster control-plane KEYB**; адресна команда `0x9E` — з 2026-09-29 лише CCM сесійним ключем цілі (17 Б; `0x9D` того ж дня виведено з пʼєзо, HW.30, `0x9A` — 2026-10-10 гілкою (Б); [`03_05 §2.5`](03_05_Hardware_Symmetric_Crypto_and_Security)), бо живий приймач під KEYB = підробка на весь кластер ([`03_05 §3.1`](03_05_Hardware_Symmetric_Crypto_and_Security) двоключова модель); session KEYL носить лише телеметрію/panic (30B CCM rev2.2). ECB-ера — єдиний спільний ключ, і з 2026-09-28 це саме KEYB: на ньому їде й ECB-телеметрія ([`03_05 §3.1`](03_05_Hardware_Symmetric_Crypto_and_Security), врізка «ECB-ера»).

### 4.6 CoAP Downlink → OTA RAM Assembly — дім [`03_02 §5`](03_02_Queen_Gateway_Firmware)

Збірка OTA-образу в RAM із CoAP-downlink (шість guard'ів парсера чанка, явний `len`, CRC16, поведінка при дірі в бітмапі) — [`03_02 §5`](03_02_Queen_Gateway_Firmware). Карта опкодів, якими цей тракт керується, лишається тут — §4.5а вище (`[DOC.4]`, канонічний дім).

### 4.7 Actuator Command Dedup — дім [`03_02 §6`](03_02_Queen_Gateway_Firmware)

Ідемпотентність actuator-наказів на Королеві (MID-вікно, евікція, поведінка при повторі) описана в її власному домі — [`03_02 §6`](03_02_Queen_Gateway_Firmware). Тут лишається лише те, що ця дедуплікація є частиною Queen-lifecycle (§4.2 вище).

## 💾 5. Queen RAM Budget

Повний бюджет RAM Королеви — канон [`03_02 §9`](03_02_Queen_Gateway_Firmware) (з усіма FW.3/E.8-буферами: `lora_rx_ring`, `batch_attest_buffer`, OTA-скаляри). 03_01 — дім лише **Soldier** RAM (§3); ⛔ Queen-таблицю тут не відтворювати: копія вже раз тихо розійшлась із домом (stale pre-FW.3 буфери, неузгоджений підсумок).

---

## ⚡ 6. ISR Map (Апаратні Рефлекси)

### 6.1 Soldier ISR

| Callback | Тригер | Дія | Пріоритет |
|----------|--------|-----|-----------|
| `OnRxDone(payload, size, rssi, snr)` | LoRa RX complete (SX1262) | битий CRC → викинути (драйвер віддає й такий кадр — [`03_02 §1`](03_02_Queen_Gateway_Firmware)); кадр у межах буфера (1–256 Б) → `memcpy` у volatile-буфер, довжина, `lora_rx_flag = 1` — останнім (`rssi`/`snr` Солдат не читає) | Апаратний |
| `HAL_PWR_PVDCallback()` | VDD < 2.2 В (VPVD1; VDD живить первинний елемент — через LDO 3.3 В чи напряму, §1.4) | **[ARCH.21]** BKUPWrite packed DR0 (усі 6 полів одним пакувальником `soldier_dr0.h`: panic · contract_open · reset_cause · canary · vm_err_streak · acoustic) + DR1 (`0` — «не виміряно», FW.49) + DR16-DR19 (Lorenz state + magic — лише ECB-збірка, FW.66 (Б) · S5), `MX_SUBGHZ_Init` → Radio.Standby → Radio.Sleep (PVD будить і зі STOP2 раніше, ніж блок пробудження поверне SPI радіо — гоча `firmware` #33; `Set_Sleep` радіо приймає лише зі Standby — RM0461 Rev 11 §4.8.3), кома: STOP2 через sleep-on-exit, кінець — скид на підйомі VDD (за `FW54_STANDBY_ENABLED` — Standby, вихід лише через WUT); спад — за PVDO ([`FW.69`](00_07_Action_Plan_Tracker)) | пріоритет 0 — найвищий налаштовний, не NMI |
| `HardFault_Handler` | апаратний fault | **[FW.59]** магія в `soldier_fault_marker` (`.noinit` — RAM поза зоною обнулення; розміщення стереже `ASSERT` лінкер-карти образу mini) → `NVIC_SystemReset`; наступний boot декодує `HARDFAULT` (маркер ∧ `SFTRSTF`) у `diag[7..5]` CCM-кадру. Доти Солдат падав у вендорний `Default_Handler` (вічний цикл), і через ≈ 32 с кусав пес — HardFault читався б як `iwdg` (MemManage під `SEC21_MPU_ENABLED` досі йде туди — тіло MemManage є рішенням SEC.21; NMI має власний обробник, рядок нижче) | фіксований (−1) |
| `NMI_Handler` | ECC double error внутрішньої Flash (`FLASH_ECCR.ECCD`) · інші джерела NMI | **[FW.70]** будь-який NMI під час перевіреного читання `Silken_Flash_Read_Dw` → прапорець, гасіння, повернення, і читання віддає такий dw як 0 (`common/flash_eccd.h`, §2.3; той самий обробник в образі Королеви); поза ним (сирий вказівник, вибірка інструкції) — петля до пса, як у вендорного `Default_Handler` | фіксований (−2) |

> ⛔ **EXTI- і DMA-рефлексів у Солдата з HW.30 (2026-09-29) немає:** `HAL_GPIO_EXTI_Callback` + `EXTI0_IRQHandler` і `HAL_ADC_ConvCpltCallback` / `HAL_ADC_ErrorCallback` + `DMA1_Channel1_IRQHandler` пішли разом із пʼєзо й аудіо-вікном (§1.5). `DMA1_Channel1_IRQHandler` Королеви (§6.2) — інший чіп і власний USART1-RX, до цього не причетний. Урок про вектори (власного `stm32wlxx_it.c` репо не має — вектори живуть у `main.c`, і board-freeze [`FW.46`](00_07_Action_Plan_Tracker) зведе їх із `.ioc`-івським `_it.c` гучно, на лінку) — `firmware`-гоча #14.

**PVD — аварійний рефлекс смерті [ARCH.21]:**
```c
static volatile uint8_t pvd_coma = 0;   // [FW.69] кома триває: наступний підйом VDD — її кінець
void PVD_PVM_IRQHandler(void) { HAL_PWREx_PVD_PVM_IRQHandler(); }  // вектор — у main.c, не в .ioc

void HAL_PWR_PVDCallback(void) {
    if (!__HAL_PWR_GET_FLAG(PWR_FLAG_PVDO)) {   // підйом
        if (pvd_coma) NVIC_SystemReset();      // кінець коми: продовження через скид, стан у DR
        return;
    }
    if (pvd_coma) return;                      // ще один спад посеред коми
    // [SEC.10 · SEC.20 · SEC.21 · FW.59] Спакована DR0 — усі писачі кличуть один
    // пакувальник (soldier_dr0.h), тож поле, додане в нього, не загубить жоден сайт
    HAL_RTCEx_BKUPWrite(&hrtc, RTC_BKP_DR0, Soldier_Dr0_Word());
    HAL_RTCEx_BKUPWrite(&hrtc, RTC_BKP_DR1, 0u); // [FW.49] сентинел «не виміряно», не база перерваного пробудження
    // [ARCH.21] Сторожовий пес траєкторії — рятуємо Lorenz state симетрично до Phase 5.
    // Без цього rescue брауноут = втрата траєкторії = cold-start через HKDF на наступному
    // boot'і = розрив growth_points streak і ризик хибного DCI-мисматчу проти живого здорового дерева.
#if !FW2_CCM_ENABLED                       // [FW.66 (Б) · S5] CCM-збірка Лоренца не має
    if (lorenz_state_valid) {
        HAL_RTCEx_BKUPWrite(&hrtc, RTC_BKP_DR16, float_to_uint32(lorenz_x));
        HAL_RTCEx_BKUPWrite(&hrtc, RTC_BKP_DR17, float_to_uint32(lorenz_y));
        HAL_RTCEx_BKUPWrite(&hrtc, RTC_BKP_DR18, float_to_uint32(lorenz_z));
        HAL_RTCEx_BKUPWrite(&hrtc, RTC_BKP_DR19, LORENZ_STATE_MAGIC);
    }
#endif
    MX_SUBGHZ_Init();  // PVD будить і зі STOP2 раніше за блок пробудження: спершу SPI радіо (з READY — без скиду радіо)
    Radio.Standby();   // Set_Sleep радіо приймає лише зі Standby (RM0461 Rev 11 §4.8.3)
    Radio.Sleep();
#if FW54_STANDBY_ENABLED
    Silken_Standby_Enter(&g_standby_ops);
#else
    pvd_coma = 1;                                   // [FW.69] не спимо В перериванні —
    /* NVIC: замаскувати все, крім PVD (його pending не чіпати) */  // ядро засне на ВИХОДІ з нього
    Soldier_Stop2_Prepare();   // I²C2 PE = 0 · LDORDY · HAL_SuspendTick
    MODIFY_REG(PWR->CR1, PWR_CR1_LPMS, PWR_LOWPOWERMODE_STOP2);
    SET_BIT(SCB->SCR, SCB_SCR_SLEEPDEEP_Msk);
    HAL_PWR_EnableSleepOnExit();
#endif
}
// Старт уже нижче порогу (PVDO під час озброєння в main): колбек, потім
// for (;;) { if (!PVDO) NVIC_SystemReset(); __WFI(); } — PVDO перед кожним сном
```

> ⚖️ **[FW.69] Рефлекс брауноуту засинав у перериванні без виходу — ДЕЛЕГОВАНО 2026-10-09** (мандат founder-а на §03a/§03b; знайшов адверсар образу для mini, [`00_07`](00_07_Action_Plan_Tracker) FW.69). **Дефект:** колбек викликається з переривання PVD з найвищим пріоритетом і засинав там через WFI, а WFI будить лише переривання, що може ПЕРЕВИЩИТИ поточне, — тобто ніщо: плата спала б до NRST чи вмикання живлення (IWDG у STOP2 конвеєр 1.3 заморожує), хоча коментар обіцяв «поки напруга не підніметься». Підйом VDD приходить тим самим IRQ і знову запускав «смерть», `HAL_ResumeTick` не стояло ніде, а PVD озброювали ДО відновлення стану з DR — ранній брауноут записав би в DR нулі з RAM (лічильники SEC.10/SEC.20/SEC.21, `last_wakeup`). **Присуд:** (1) колбек діє лише на спад — PVDO; (2) сон у STOP2 — через WFE із SEVONPEND (⊕ ХИБНО — першу форму того ж дня спростував адверсар, чинна — абзац ⊕ нижче), тож подією стає будь-яке очікуване переривання незалежно від пріоритету: і підйом VDD (той самий IRQ PVD — HAL знімає його pending перед колбеком), і майбутній WUT ([`SEC.15`](00_07_Action_Plan_Tracker)); прокинувшись — `NVIC_SystemReset`, продовження через уже збережений стан, як у Standby-гілці; (3) PVD озброюється ПІСЛЯ відновлення DR, хибний pending знімається, NVIC вмикає сам `main.c`, а не згенерований `HAL_MspInit` (той озброїв би його задовго до відновлення — вимога до `.ioc` на board-freeze); (4) старт, що вже нижче порогу, фронту не дасть — рефлекс тоді кличе сам `main.c` за PVDO. **Відкинуто:** прапор у колбеку й сон у Phase 5 — цикл ще мілісекунди працює на просілій шині й потребує перевірок у кількох фазах; знизити пріоритет PVD під джерело пробудження — пробудження поверталося б посеред перерваної фази зі зміненим тактом, а без WUT будити однаково нікому. **Ціна:** кожен брауноут — повний старт, як у Standby-ері. **Найслабша ланка:** SEVONPEND будить БУДЬ-ЯКЕ очікуване переривання: увімкнене IRQ, що спрацює до підйому, дасть скид на ще просілій шині, і старт за PVDO засне знову — петля коротких стартів коштує енергії, не стану; на кремнії не перевірено. **Межа покриття:** HAL-половина — ARM compile-lane (`hal_check` · `hal_check_ccm` · `soldier_lora_e5`), без виконання; стенд — RUNBOOK 3.6.

> ⊕ **Адверсар застосування (2026-10-09) — перша форма (WFE із SEVONPEND) лишала той самий дефект, який закривала; переписано тим самим днем.** (1) **Перегони:** SEVONPEND робить подією ПЕРЕХІД у очікування, а не сам стан; підйом VDD між читанням PVDO і першим WFE — імовірний, бо `Radio.Standby()` саме знімає навантаження, що просадило шину, — лишав IRQ PVD очікуваним без події, а `SEV; WFE; WFE` ковтав і подію, що прийшла у вікно, — і плата знову спала до скиду. (2) **Недоведене:** чи стає подією повторне очікування того САМОГО активного переривання, архітектура не гарантує — а саме на цьому стояв головний вихід. **Чинна форма — кома через sleep-on-exit:** колбек рятує стан, присипляє радіо, ставить `pvd_coma`, STOP2, SLEEPDEEP і SLEEPONEXIT — і ПОВЕРТАЄТЬСЯ; ядро засинає на виході з ISR. Підйом посеред тіла лишає IRQ PVD очікуваним, і воно ланцюжком входить знову; пізніший підйом — неактивне переривання, і воно витісняє сон, як будь-яке інше; в обох випадках колбек бачить PVDO = 0 при `pvd_coma` і робить скид. Решту переривань на час коми замасковано в NVIC (усі, крім PVD, чий pending не чіпається) — петлі коротких стартів, названої найслабшою ланкою вище, немає. Старт уже нижче порогу — колбек і цикл `if (!PVDO) скид; __WFI();` у `main`: у thread mode sleep-on-exit не спрацює, а PVDO перед кожним сном потрібен, бо там ланцюжкового входу немає (⊕ 3-й раунд, нижче). **Вектор `PVD_PVM_IRQHandler` переїхав у `main.c`:** якщо його не позначити в `.ioc`, слабкий псевдонім стартового файлу впав би в `Default_Handler` — нескінченну петлю на пріоритеті 0, без жодного запису в DR; згенерований дубль тепер дасть помилку лінку, а не тихий злам. **Що лишилось відкритим:** Standby-гілка (`FW54_STANDBY_ENABLED`) має той самий клас — у Standby PVD будить лише спад (DS13105), тож вихід із коми там — тільки WUT ([`SEC.15`](00_07_Action_Plan_Tracker)) — нога [`FW.69`](00_07_Action_Plan_Tracker); а справжній драйвер радіо в цьому ISR кличе `RADIO_DELAY_MS(2)`, тобто `HAL_Delay`, який тут не повернеться (гоча `firmware` #21), — до `radio_conf.h` вузол до коми не дійде. **Найслабша ланка нової форми:** поведінка STOP2 через sleep-on-exit на WL кремнії не міряна — RUNBOOK 3.6.

> ⊕ **Третій раунд адверсара (2026-10-09) — шлях через ISR тримається в усіх розібраних перегонах; діра лишалась у старті та в «інших перериваннях».** (1) **Старт у thread mode:** аргумент про ланцюжковий вхід там не діє — підйом, що прийшов, поки колбек ще не поставив коми, поглинало саме переривання PVD (без коми воно лише повертається), і `for (;;) __WFI();` спав би на здоровій шині без виходу; а старт на слабкому живленні — звичайний холодний старт (скид знімає BOR0 ≈ 1.8 В, і VDD саме росте крізь поріг). Лік — PVDO перед КОЖНИМ WFI і скид, щойно він нуль. (2) **Інші переривання при sleep-on-exit біжать, поки потік заморожений:** обробник радіо розбудив би радіо зі сну на шині, що й так падає, а транзакція SUBGHZ, перервана посередині, лишила б HAL у BUSY — неочищуване переривання крутилось би без сну. Лік — на час коми замаскувати в NVIC усе, крім PVD (його pending не чіпати). **Що лишилось:** справжній драйвер радіо в цьому ISR кличе `RADIO_DELAY_MS(2)` (гоча `firmware` #21), тож на вузлі до `radio_conf.h` виходом із брауноуту лишається скид IWDG; WUT ([`SEC.15`](00_07_Action_Plan_Tracker)) у STOP2-комі замаскований — якщо його схочуть бекстопом, обробник мусить сам перевіряти «кома й PVDO = 0 → скид». [⊕ 2026-12-24: замаскований лише в NVIC. Обробник не біжить, але за RM0461 Rev 11 табл. 45 (§5.4.9) зі Stop 2 систему виводить будь-яка відкрита лінія EXTI, «regardless if the corresponding EXTI interrupt vector is enabled in the NVIC» (табл. 43–44 для Stop 0/1 кажуть інакше, тож судить стенд): ядро спить далі, а струм росте. Не беруть WUT бекстопом — кома мусить закрити лінію 20 і погасити WUTF; робити це разом із викликом армінгу Солдата, сьогодні його немає.] **Найслабша ланка цього раунду:** уся ISR-гілка вважає, що PVDO, прочитаний після зняття EXTI-прапорця, не старший за фронт, що цей прапорець поставив; у дереві це не підтверджено — RUNBOOK 3.6.

> ⊕ **[FW.49] Що рятівник пише в DR1 — ⚖️ founder 2026-11-03, «так» за рекомендацією.** Доти рятівник клав у DR1 базу ПЕРЕРВАНОГО пробудження (Фаза 1 уже зсунула її, `Silken_Wake_Delta_Seconds`), а EMA в DR10/DR12 лишав із попереднього сну (їх пише лише Фаза 5), тож перше пробудження після скиду міряло `delta_t` = тривалість коми й годувало нею фільтр: коротка кома (секунди — провал під TX на кволому буфері) вкорочувала EMA ≈ на 20 % і піднімала бали ≈ десятка наступних кадрів (`m` ≈ 0.11 → ≈ 0.26 на CCM-точці моделі) — бали чесному вузлу за брауноут. **Присуд:** рятівник пише в DR1 сентинел «не виміряно» (ARCH.102) ЗАВЖДИ. **Підстава:** інтервал, перерваний брауноутом, не є виміряним перезарядом — кома кінчається на порозі PVD, а не на енергодостатньому циклі, за яким визначено `delta_t` (§1.10); той самий нуль доти стояв лише у вікні коміту маяка ([`03_05 §2.4`](03_05_Hardware_Symmetric_Crypto_and_Security), SEC.42), і загальне правило його поглинуло — прапорець «коміт триває» знято разом із його пінами. **Ціна (переміряно застосуванням):** перерваний інтервал не виміряно, і EMA його не бачить; балів кадр не втрачає — в обох ерах їх рахують з EMA, а сирий сентинел лише пропускає частку Σ SEC.42 (б) (⊕ 2026-11-03, адверсари цементації: так — у цілі Standby, де `soldier_unix_ts` живе в живому наборі RTC і hello після коми немає; у нинішній STOP2-збірці сентинел до дроту не доходить — перше пробудження після скиду шле hello `0x56`, а наступне міряє вже від бази, записаної Фазою 5 того пробудження); реальний темп перезаряду EMA бачить уже з наступного інтервалу. **Найслабша ланка:** довга кома (години справжнього перезаряду) теж стає «не виміряно»; частоту коротких і довгих ком дасть стенд RUNBOOK 3.6 і поле (⊕ 2026-11-03, цементація і два її адверсари — звужено: стенд 3.6 частоти не дає, бо тривалість коми задає сам, регульованим джерелом; нинішня STOP2-збірка коми в полі не показує — перше пробудження після скиду шле hello `0x56` (`soldier_unix_ts` у SRAM, grace ARCH.41-C), а причина скиду падає в спільний кошик `SILKEN_RESET_SOFTWARE`; ціль Standby слід несе — присуд (а) нижче). Носії: рядок рятівника дослівно — `tools/firmware/check_sec42_calendar.py` (мутаційно в обидва боки), нульова база → сентинел — host-тест гарду `Silken_Wall_Delta_Seconds`.

> ⊕ **[FW.49] Шлях виміру ком — ⚖️ founder 2026-11-03, «(а)» за рекомендацією.** Переподання: першу редакцію, де рекомендувалось (б), спростував верифікатор до застосування. **Присуд:** прошивку не чіпаємо — ціль сну (Standby, `soldier_unix_ts` у живому наборі RTC, ⚖️ 2026-10-13, §2.3.2) слід коми вже несе: перший кадр після коми має сирий сентинел `delta_t` при `time_uncertain = 0`, а проміжок прибуття дає верхню межу тривалості [⊕ 2026-12-15: строгої межі не дає — фаза флашу й порядок обробки, ⊕ наприкінці абзацу]; шлях виміру — спостережна бекенд-нога (лічильник таких кадрів і гістограма проміжку, без алерту й грошової дії) разом із фліпом FW.54, до першого field-deploy. **Підстава:** дані для виміру ціль уже несе, і бекенд їх зберігає — сирий `delta_t` лягає в `metabolism_s`, поруч `time_unsynced_fallback` і `created_at`; бракує лише лічильника, бо як слід коми цих колонок ніхто не читає (⚠️ виправлено після «(а)»: подання казало, що сирого `delta_t` бекенд не зберігає, — на вибір це не впливає, ціна лише меншає). **Ціна:** невелика зміна бекенда — запит чи метрика над наявними колонками. **Найслабша ланка:** сентинел дають і інші гарди `delta_t` (крок календаря назад, понад сім діб, збій HAL), тож частота — лише верхня межа [⊕ 2026-12-15: радше нижня — названі гарди крок назад і збій HAL сентинела не дають, а прилад пропускає коми, ⊕ наприкінці абзацу]; якщо перший field-deploy піде у STOP2, до фліпу FW.54, коми в полі не видно. **Відкинуто — (б)**, перепризначити код скиду `SILKEN_RESET_WWDG` під «кінець PVD-коми»: причина скиду — стан бут-сеансу, а алерт — на переході, тож видно лише першу кому сеансу й без тривалості; ціна — прошивка обох пристроїв (код спільний із Королевою, а розкол кодів `firmware/common/reset_cause.h` сам відкладає до wire-ревізії), перекласифікація «збою» з обох боків і `.noinit`-маркер, якого не перевіряє ніщо, крім стенда. Нога — [`00_07`](00_07_Action_Plan_Tracker) FW.49. ⊕ **Застосовано 2026-12-15 (машиною, присуду не міняє):** лічильник — гістограма `silkennet_telemetry_coma_trace_gap_seconds` у розпакувальнику (`_count` — сліди коми з відомим попереднім прийомом дерева, значення — час від нього); механізм і межі приладу — рядок «[FW.49] Слід коми» картки `TelemetryUnpackerService` у [`04_02`](04_02_Business_Logic_and_Services). Предикат вужчий за ногу на одну умову — виміряна EMA: pulse SILENCE-1 — сентинел у вході балів ([`06_08 §1.3`](06_08_Resilience_and_Failover_Policy)), і його пін будує кадр ще й із сирим нулем, а слід коми після прогріву EMA сентинела в ній не має, бо рятівник пише його лише в базу DR1, а стан EMA з прогрівом лишає в RTC (присуд рятівника абзацом вище). Що застосування знайшло про найслабшу ланку: названі в ній гарди (крок календаря назад, збій HAL) на сьогоднішньому коді сентинела не дають, а досяжної домішки на цілі Standby не показано (застиглий календар, найімовірніше, глушить вузол цілком — WUT тактується від того самого RTCCLK), зате прилад пропускає морозне відкладення TX, кілька ком між двома передачами, кому до прогріву EMA й кому до повної втрати живлення — тож лічба не «лише верхня межа», а радше нижня; проміжок прибуття (фаза флашу Королеви, порядок обробки, пробудження Standby лише з наступним WUT) каже, чи бувають коми і чи бувають довгі, але частоти коротких не дає — як і стенд RUNBOOK 3.6 (абзац вище), тож коротка половина найслабшої ланки присуду рятівника приладу поки не має.

> ⚠️ `RadioSleep()` закінчується `RADIO_DELAY_MS(2)`, а в шаблоні ST це `HAL_Delay`, який у цьому перериванні не повернеться (SysTick — найнижчий пріоритет): створюючи `radio_conf.h`, див. гоча `firmware` #21.

**Trigger_Emergency_LoRa_TX (Panic Payload + SEC.10 Frame Counter)** — з HW.30 викликача немає: транспорт лишено як можливого носія сигналу «моє дерево впало» ([`00_07`](00_07_Action_Plan_Tracker) HW.52; ⛔ прибирається лише разом із його присудом):
```c
// [SEC.10] Інкрементуємо лічильник panic-кадрів (saturating @ 0xFFFF) ПЕРЕД пакуванням.
if (panic_frame_counter < 0xFFFF) panic_frame_counter++;

panic_payload[7]  = 0xFF;          // Acoustic = 0xFF = насичений лічильник паніки
panic_payload[10] = PANIC_FLAG_BIT; // [FW.29] bit 7 = 1 → однозначний маркер panic
panic_payload[11] = Ttl_Byte_Pack(5, 0u);  // [FW.18b] TTL=5 у нижніх 3 бітах; верхні 5 з HW.30 — 0
// [SEC.10] Counter BE у байтах 14..15 (вільні PAD bytes після firmware_id у 12..13)
panic_payload[14] = (uint8_t)(panic_frame_counter >> 8);
panic_payload[15] = (uint8_t)(panic_frame_counter & 0xFF);
// Persist негайно у DR0 — до Phase 5 могло не дійти при PVD/reset (усі поля, §2)
HAL_RTCEx_BKUPWrite(&hrtc, RTC_BKP_DR0, Soldier_Dr0_Word());
// AES-128-ECB Encrypt → HAL_Delay(Lora_Phy_Send(…)) на весь ефір кадру, не стала пауза [FW.61] → Radio.Sleep
```

> **[FW.29] Навіщо окремий PANIC_FLAG_BIT?** До FW.29 backend розрізняв паніку лише за `acoustic_events == 0xFF`. Але `0xFF` може означати і реальне насичення кавітаційних подій за тривалий час. `PANIC_FLAG_BIT` у байті 10 (StatusByte, bit 7) є однозначним машинним маркером: у нормальному пакеті він завжди `0` (`lora_payload[10] &= ~PANIC_FLAG_BIT`), у panic-пакеті — завжди `1`.

### 6.2 Queen ISR

| Callback | Тригер | Дія |
|----------|--------|-----|
| `OnRxDone(payload, size, rssi, snr)` | LoRa RX (16 Б; у CCM-ері — ще air-кадр) | битий CRC → викинути; RSSI clamp → `LoRa_Rx_Ring_Push` (FIFO 15-slot, FW.3) → лічильник `lora_rx_drops` при переповненні |
| `HAL_UART_RxCpltCallback` (через `DMA1_Channel1_IRQHandler`) | USART1-RX circular DMA, повний оберт кільця (TC) | `uart_rx_wraps++` — позицію пера дає NDTR (`uart_rx_ring.h`) |
| `HardFault_Handler` | апаратний fault | `g_fault_marker` у RAM → `NVIC_SystemReset` (reset-cause у QATT) |

Queen не має PVD, EXTI чи IWDG ISR. Мінімальний ISR-footprint + **single-producer ring buffer** дозволяють Queen залишатися "завжди активною" без race conditions і без втрати голосів рою під час 25-секундного CoAP-flush'у (FW.3 — закрито архітектурно host-рівнем: ring buffer + circular-DMA RX; silicon-bench residual → [`00_07 §03a`](00_07_Action_Plan_Tracker)).

---

## 🔐 7. DID Derivation (Ім'я з кремнію)

> **[FW.54 Вісь 2, рішення founder 2026-06-12]** DID **детермінований**:
> `f(96-біт UID)` без random, recompute на кожному boot — зберігати нічого
> (DR7 звільнено, §2). Попередня схема (`UID⊕random` з FW.24-fallback'ом,
> write-once у DR7) мала дві системні вади: DID **не VBAT-durable** (повний
> розряд EDLC — очікувана подія зимового голоду Солдата (HW.44) — сиротив identity/гаманець новим
> random-DID) і **не відтворюваний** (провіженінг був приречений на
> device-first два проходи, хоча K_seed деривується саме з DID). Аналіз —
> §2.3.2 Вісь 2.

```c
// Кожен boot (firmware/soldier/did_derive.h — pure, host-тестований):
tree_did = Did_Derive_From_Uid(*(uint32_t*)(0x1FFF7590),   // STM32 factory
                               *(uint32_t*)(0x1FFF7594),   // UID, 96 біт,
                               *(uint32_t*)(0x1FFF7598));  // read-only
```

Мікс — murmur3-fmix32 ланцюгом (повний avalanche: один біт UID перемішує
весь DID). `DID == 0` неможливий: нуль зарезервовано, бекенд відкидає нульовий DID в
обох ерах (ARCH.54, [`03_02 §7`](03_02_Queen_Gateway_Firmware)) — нуль-хеш
відображається у `"SNET"`-константу. Ruby-дзеркало для фабрики — `SilkenNet::DidDerivation`;
golden-вектори заморожені обабіч (`test_soldier_logic.c` ↔
`spec/services/silken_net/did_derivation_spec.rb`).

> **Колізії та дефектні UID (доля FW.24).** Birthday-математика 32-бітного
> DID однакова для random- і деривованої схеми, але детермінізм робить
> колізію **видимою на фабриці** (DB-unique на `trees.did` при провіженінгу
> → quarantine юніта) замість тихого злиття двох дерев у полі. HRNG-fallback
> FW.24 знято разом з random-схемою: дефектний UID (все-нулі) дає
> детермінований заприсяжений DID (golden g2), і дублікат такого юніта
> впаде на тій самій фабричній перевірці. «Самонародження» без фабрики було
> ілюзією: без SEC.3-провіженінгу пристрій не має ні AES-ключа, ні K_seed.

**Зшито обабіч (2026-07-03):** фабрика (SEC.3) читає UID по SWD ще **до**
прошивки → `FactoryFlashing::TreeResolver` (create / re-flash / bind;
`trees.silicon_uid_hex` відрізняє re-flash того самого чипа від
birthday-колізії → quarantine) → Tree + HardwareKey + K_seed
**однопрохідно**; live wrong-board guard звіряє паспорт плати до першого
`-w32`. Польовий `POST /provisioning/register` — той самий
`wire_did` від 24-hex UID.
Механіка конвеєра — [`03_06 §2/§5`](03_06_Factory_Flashing_and_Key_Provisioning).

---

## 📦 8. Binary Packet Format (Зовнішній фрейм, 21 байт)

Queen загортає кожен Soldier-пакет у 21-байтний outer frame перед відправкою в CoAP batch:

```
[DID:4][RSSI:1][Payload:16]
```

| Поле | Байти | Тип | Опис |
|------|-------|-----|------|
| DID | 0-3 | uint32 BE | Tree Device ID |
| RSSI | 4 | uint8 | Інвертований сигнал: `(uint8_t)(-(int16_t)rssi)` |
| Payload | 5-20 | uint8[16] | Розшифрований inner payload |

> **RSSI кодування:** `-85 dBm → 85` (uint8). Інверсія через `(int16_t)` cast захищає від UB при rssi == -128.

---

## 🔒 9. Encryption Architecture

Soldier↔Queen LoRa = **AES-128** (ECB transitional → CCM FW.2), Queen↔Rails CoAP = **AES-256-CBC** [post-ARCH.42]. Повна per-channel таблиця (напрямки · режими · IV/nonce) — канон [`03_05 §6`](03_05_Hardware_Symmetric_Crypto_and_Security). Нижче — firmware-специфічні impl-патерни цього вузла (їхній дім — тут).

**ECB Restoration — критичний паттерн:**
Функції `Queen_Send_Batch()` та `Handle_CoAP_Command()` перемикають `hcryp` на CBC для роботи з server-bound трафіком. Після завершення **обов'язково** відновлюють ECB:

```c
Restore_ECB_Mode();   // Silken_Ecb128_Init(&hcryp, aes_key); відмова → RCC-reset AES → retry → NVIC_SystemReset
```

Без цього відновлення всі наступні LoRa-пакети від Soldiers будуть розшифровані неправильно до наступного ребуту Queen — і відновити треба ВСІ поля: сам режим без `KeySize`/`pKey` лишив би 256-бітний CoAP-ключ. Тому конфігурацію ставить одна функція — та сама, що в `MX_CRYP_Init` обох вузлів (`firmware/common/cryp_hal.h`); дім відновлення — `Restore_ECB_Mode()` у `firmware/queen/main.c`.

**CoAP batch-IV — дім [`03_05 §4`](03_05_Hardware_Symmetric_Crypto_and_Security) (механіка) + [`03_05 §HRNG Fallback`](03_05_Hardware_Symmetric_Crypto_and_Security) (присуд), тут НЕ дублюється.**

Нормальний шлях — апаратний HRNG (CSPRNG): `HAL_RNG_Init` безпосередньо перед використанням, `HAL_RNG_DeInit` одразу після (нульовий струм сну) — це firmware-специфічна частина, і вона лишається тут. **Сам fallback при відмові HRNG — не тут:** чинна конструкція є **key-derived PRF** `coap_fallback_iv()` (HMAC-SHA256 над `label ‖ uid_hash ‖ unix_ts ‖ flush_seq ‖ tick`, `firmware/queen/coap_iv.h`).

> ⛔ **Не відтворювати тут XOR-маску `tick ^ (i * 0x5A5A5A5A)` — виміряно й відкинуто [SEC.12, 2026-06-15].** Вона давала IV **унікальність**, але не **непередбачуваність**: `HAL_GetTick` спостережуваний, маски константні, тож зловмисник без ключа вгадував IV. Ключ-деривована форма дає обидві властивості в чистому софті (`silken_sha256.h`, FW.30) — без AES-engine, без SEC.8 ECB-restore-танцю і без bench-гейта. **Опис із розділом «чому саме так» тут коштує найдорожче: він читається як чинна рекомендація на грошовому CoAP-каналі.**

---

## 🧪 10. Покриття Host-Based Тестами

Firmware логіка тестується на x86 з GCC (не потребує ARM toolchain):

```bash
make -C firmware/test             # Усі host-based тести (soldier / queen / bio_contract / logmel / audio_model / encryption / …)
make -C firmware/test queen       # Queen-only
make -C firmware/test soldier     # Soldier-only
make -C firmware/test bio_contract # Bio-Contract
make -C firmware/test audio_model # INT8-модель проти golden-векторів silken_ml (актив без call-site з HW.30)
make -C firmware/test encryption  # AES encryption
make -C firmware/test asan        # ASan+UBSan dynamic memory-safety lane (TEST.5; канон 04_06 §B.1.1)
```

**CI:** Firmware тести інтегровані в GitHub Actions (`firmware_test` job у `.github/workflows/ci.yml`).

> Методологія / гейт / тріаж покриття (cross-cutting) — канон [`04_06`](04_06_Testing_Guide_and_Coverage); тут — лише інвентар host-тестів цієї підсистеми (Soldier нижче, Queen — [`03_02 §11`](03_02_Queen_Gateway_Firmware)).

### Тести Queen

Повна Queen host-test-matrix (вкл. FW.1 Flash-key / FW.20 / FW.20-S2 / FW.27-B) — канон [`03_02 §11`](03_02_Queen_Gateway_Firmware). Дублювати тут означало drift (ця копія відставала від дому).

### Тести Soldier

| Модуль | Що покривається |
|--------|-----------------|
| Payload Packing | Всі поля, signed temp, max/zero, pack-unpack roundtrip, reserved=0 |
| DID Derivation | [FW.54 Вісь 2] golden-вектори g1-g4 (freeze-contract з `DidDerivation`-дзеркалом), avalanche, нуль-неможливість + детермінізм на LCG-sweep |
| Mesh Dedup | 3-slot cache (FW.21), eviction, pingpong scenario, relay decisions (OK/echo/known/ttl_zero) |
| OTA Assembly (Soldier) | Справжній `firmware/soldier/ota_assembly.h` разом зі станом: тіло й печатка в будь-якому порядку, дублікати, чанк поза буфером чи картою, чужа кампанія, повтор старої версії, чистий стан після відмови |
| CRC32 | Відоме значення ISO 3309 (`0xCBF43926`) на спільному `Silken_Crc32_Step`; псування — у збиранні OTA |
| Bio-Contract Byte | All statuses, clamping, full 256-combination roundtrip, `0x60`=VM error |
| Panic Payload | DID, acoustic=0xFF marker, TTL=5, zero fields; **[FW.29]** PANIC_FLAG_BIT встановлений у panic, відсутній у звичайному пакеті |
| Прийом (`OnRxDone`, ворота 16 Б) | Текст `main.c`, не приклад: битий CRC — геть (саму перевірку судить `test_lora_phy.c`), межі буфера, прапорець — останнім, кадр не на 16 Б не розшифровується (піни цілі `soldier`) |
| Пам'ять між пробудженнями (FW.6 · FW.21 · ARCH.21) | Текст `main.c`, не приклад: стан Лоренца (DR16–DR19) і EMA (DR10 · DR12) — ті самі регістри перед сном, у брауноуті й на старті, без магії чи з NaN/Inf стан не відновлюється (піни цілі `soldier`) |
| Акустичний байт (ARCH.102 · ARCH.41-B) | Справжній `common/acoustic_ledger.h`: споживає лише доставлене; сентинел невідомого часу, 0xFE лічильника ним не стає |
| EMA Filter (FW.21) | Cold start, smoothing (α=0.2), convergence, noise rejection, warmup flag, count saturation, zero inputs, overflow max, слова RTC (пакування й відновлення), cold boot |
| ADC→mV (FW.50) | VDDA recovery, вікно живого МК 1.8–3.9 В і загортання 16 біт, div-by-zero guard, сентинел температури й °C за зміряною VDDA (helper `common/adc_convert.h`) |
| [решта] | Lorenz state + mesh + misc |

> **Що НЕ покривається тестами:** STOP2 wakeup sequence, IWDG timeout, PVD voltage threshold, реальний Radio.Send/Rx, SIM7070G AT-команди. Ці компоненти потребують Hardware-in-the-Loop (HIL) тестування.

---

## 🌿 11. Bio-Contract Specification (`firmware/bio_contracts/bio_contract.rb`)

Цей файл є мостом між C-ядром та математикою Атрактора Лоренца — контрактом **ECB-ери**. ⚖️ [FW.66 S4] CCM-ера має власний контракт без Лоренца — `firmware/bio_contracts/ccm_contract.rb` (`ccm_state(pt)`: 14 байт plaintext → байт статусу; ABI — [`03_04 §6`](03_04_mruby_Lorenz_Attractor)), а метаболічна формула в обох одна — `firmware/bio_contracts/metabolic_core.rb`, яку `mrbc` компілює першою в кожен контракт. Компілюється `mrbc` у байт-код (committed mirrors `firmware/common/lorenz_bytecode.h` (ECB) і `firmware/common/ccm_bytecode.h` (CCM), генерує `tools/firmware/gen_bytecode.sh`, drift-gated — §12.4), який:
- Вбудовується у `lorenz_bytecode[]` через `#include` (FW.46)
- Або оновлюється через OTA → Flash-сектор `0x0803F000`

### 11.1 Структура модуля

```ruby
module SilkenNet
  class Attractor     # Математичне ядро (ізольований хаос)
  class BioContract   # Бізнес-логіка (токеноміка + статуси)
end

# C bridge ECB-ери — точка входу (9-арг сигнатура: SEC.11 cutover + FW.8 смуга; owner [`03_04 §6`](03_04_mruby_Lorenz_Attractor)); CCM-ера — ccm_state(pt):
def calculate_state(x_prev, y_prev, z_prev, temp, acoustic, delta_t_s, vcap_mv, z_min, z_max)
  SilkenNet::BioContract.evaluate_and_pack(...)   # логіка status/GP — 03_04 §4/§4.3
end
```

C-код знає **тільки** про `calculate_state` (через `mrb_intern_lit`). Вся логіка всередині `SilkenNet::*` невидима для firmware. `(x_prev, y_prev, z_prev)` — RTC continuation (§2) або K_seed cold-start; `delta_t_s`/`vcap_mv` — EMA з RTC (FW.21).

### 11.2 Attractor — Математичне Ядро (firmware-дзеркало; owner 03_04)

> **Константи (σ=10 / ρ=28 / β=`8.0/3.0` / DT=0.01 / N=250 + clamps SIGMA/RHO), σ/ρ-пертурбація сенсорами (acoustic→σ, temp→ρ) і 250 кроків Ейлера — owner [`03_04 §1.2`](03_04_mruby_Lorenz_Attractor) (firmware↔backend таблиця) + [`03_04 §3`](03_04_mruby_Lorenz_Attractor) (алгоритм крок-за-кроком); тут НЕ дублюємо (One-Home; β=BASE_BETA фіксований після [E.63]).**

**Firmware-специфіка:** початковий стан `(x,y,z)` — НЕ наївний `seed%1000`, а детермінована деривація з per-device **K_seed** через HMAC-SHA256 ([SEC.11 / FW.30], §1.4 + [`03_06 §3`](03_06_Factory_Flashing_and_Key_Provisioning)). Детермінізм критичний: сервер мусить відтворити той самий Z для **Dual Computation Integrity** (це НЕ HRNG-per-wake). Між пробудженнями стан продовжується з RTC DR16-DR19 (§2, FW.6 continuation > 99.9% циклів); cold-start — з K_seed. Серверне дзеркало `app/services/silken_net/attractor.rb` рахує ідентично (DCI крос-верифікація).

### 11.3 BioContract — Статуси та Wire-Пакування

> **Пороги (смуга `z_min`/`z_max` — аргументи C-моста [FW.8], у бойовій збірці дефолти `CRITICAL_Z_MIN`=2.0 / `CRITICAL_Z_MAX`: stress `z < z_min`; anomaly-стеля **ρ-relative** [E.64]: `ρ + (z_max−BASE_RHO)` ≈45 @ ρ=28 і дефолтах) та логіка Z→status→growth_points — owner [`03_04 §4`](03_04_mruby_Lorenz_Attractor); growth_points-формула `m(delta_t)` — [`03_04 §4.3`](03_04_mruby_Lorenz_Attractor) (One-Home). [E.63]: у гомеостазі GP = метаболічна жвавість `m(delta_t)`, НЕ `|29−z|`; Лоренц лишився лише status-гейтом.**

**Firmware-специфіка — StatusByte wire-пакування** (байт 10 payload, FW.29-PACK):

```ruby
# Layout: [PanicFlag:1 (bit 7) | Status:2 (bits 6..5) | GrowthPoints:5 (bits 4..0)]
# Status переїхав з bits 7..6 → 6..5 (bit 7 = panic-frame marker, FW.29).
payload_byte = (status << 5) | growth_points
```

Status: 0 homeostasis / 1 stress / 2 anomaly / 3 vm_error (mruby VM-збій → `BIO_STATUS_VM_ERROR=0x60`, виживає `& 0x7F` як status=3, **GP=0**; **НЕ** tamper — SLASH-1 P0, фізичний tamper → PANIC_FLAG-канал, з HW.30 без пускача — пʼєзо зрізано). Wire-GP 5-біт (5..31) масштабується ÷2; backend ×2 upscale при unpack (tokenomic invariant). Серверне дзеркало `attractor.rb` звіряє z-val (розходження → DCI Alert).


## 🛠️ 12. Тестова Інфраструктура (`firmware/test/`)

### 12.1 Архітектура x86 Тестів

Тести компілюються GCC на x86/x64 без ARM toolchain:

```
firmware/test/
  test_*.c             — сюїти: кличуть справжні заголовки firmware/{common,soldier,queen}
  hal_mock.h           — мок блока AES за RM0461 (§12.2); решти HAL сюїтам не треба
  Makefile             — gcc, -Wall -Wextra -Wpedantic -std=c11 -O2, і піни тексту обох main.c
```

**Принцип:** тести **не включають** `main.c` жодного вузла. Чиста логіка живе в заголовках One-Home (`firmware/common/*.h`, `firmware/soldier/*.h`, `firmware/queen/*.h`), і тест кличе **справжній код**. Самого `main.c` хост не компілює: послідовності викликів, які тест мусить повторити, тримають дослівні піни тексту в цілях `soldier` · `queen` · `ccm` · `standby_wake` (`firmware/test/Makefile`; стеля — текст, не поведінка), а решту — збірка під чип (§12.4), віртуальна плата (§12.8) і стенд. ⛔ Не копіюй логіку в тест: копія розходиться мовчки (скіл `firmware` #19). Копій лишилось кілька, і доводять вони копію, а не прошивку, — котрі й чому, каже шапка `test_soldier_logic.c`. Що дає ця конструкція:
- Компілювати на x86 без ARM HAL бібліотек
- Тестувати ізольовану логіку без hardware state
- Запускати в CI (GitHub Actions) без фізичного MCU

### 12.2 HAL Mock — Важливі деталі

**AES Encrypt/Decrypt — один мок, блок AES за RM0461:** режим, розмір ключа й тип даних защіпає `HAL_CRYP_Init`, ключ, IV і B0 читаються словами, довжину AAD ніхто не додає. Режими сюїта вмикає сама (`HAL_MOCK_SYM_ENABLED` — ECB і CBC, `HAL_MOCK_CCM_ENABLED` — CCM); той, якого не вмикала, — відмова, а не копія входу. Сюїти `selftest` · `sym_selftest` · `ccm` · `downlink_ccm` ганяють на ньому той самий код, що летить у поле ([`03_05 §2.1`](03_05_Hardware_Symmetric_Crypto_and_Security)); сюїтам логіки (`soldier` · `queen`) шифр не потрібен.

> ⚠️ **Стеля:** мок — наше прочитання RM0461, тож кремнію він не атестує — це робить самотест на платі (RUNBOOK 2.1).

**HRNG — без мока:** випадковості хост не судить. На відмову HRNG запасний IV батча й nonce poll-у виводить `coap_fallback_iv`: саму деривацію судить `test_encryption.c`, а її виклики в `main.c` Королеви тримають піни цілі `queen`.

**Температура — без мока:** формулу датчика хост ганяє справжню — `Adc_Temp_C` у `firmware/common/adc_convert.h`, з VDDA параметром; golden-вектори виведено з фізики датчика, а не з формули (`test_soldier_logic`). ⛔ Мок `__LL_ADC_CALC_TEMPERATURE` не повертати: він ігнорував опорну напругу, тож тест на ньому довів би мок, а не формулу кадру (`main.c` хост не компілює — скіл `firmware` #19).

### 12.3 Makefile Деталі

```makefile
CC     = gcc
CFLAGS = -Wall -Wextra -Wpedantic -std=c11 -I. -O2
```

Усі warnings увімкнені (`-Wall -Wextra -Wpedantic`). `-std=c11` забезпечує MISRA-сумісні конструкції (наприклад, explicit casts). `-O2` дозволяє компілятору виявляти dead code та UB під час оптимізації.

**Команди:**
```bash
make -C firmware/test         # Build & run all (default target: queen + soldier)
make -C firmware/test queen   # Queen tests only
make -C firmware/test soldier # Soldier tests only
make -C firmware/test clean   # Remove test_queen, test_soldier binaries
```

### 12.4 ARM cross-compile build (FW.46)

**Дім build-системи прошивки.** Відтворюваний CMake-крос-компайл того, що ми **володіємо**, живе в репо й гейтиться в CI (`ci.yml › firmware_arm_build`). Повний HAL-лінкований `.elf` плати вузла — наступний крок (👤 board-freeze, [`00_07` — FW.46](00_07_Action_Plan_Tracker)); для bench-carrier mini він є (⊕ нижче). ⚖️ **Образ для bench-carrier LoRa-E5 mini — рукописний `hal_glue/boards/lora_e5/`, не bench-`.ioc`: ДЕЛЕГОВАНО 2026-10-06** (подання 2026-10-05; founder того дня делегував ратифікацію відкритих присудів за рекомендацією). **Підстава** (як подано): SEC.15 вимагає committed reviewed fn для армінгу WUT ([`03_05`](03_05_Hardware_Symmetric_Crypto_and_Security) SEC.15) — регенерований `.ioc` цього не задовольняє за побудовою. ⊕ 2026-10-05: `LSEDRV` low присуджено як вхід `.ioc` вузла (кварц плати ABS06, CL 4 pF, поз. 17) — образ для mini його наосліп не успадковує, бо кварц модуля LoRa-E5 не звірено. **Ціна** (як подано): пін-мапу mini треба зняти з датащита Seeed (у дереві її немає — перша нога при «так»), без CubeMX-валідації; два образи з різними пін-мапами (mini JC ⊥ вузол CC — скіл `firmware` #16). **Найслабша ланка** (як подано): LSE-кварц у модулі mini з датащитом Seeed не звірено — зріз LSE/WUT може не піднятись. ⊕ **Дописано при ратифікації — не частина купленого:** (а) стенд на mini мусить довести пробудження саме тієї функції армінгу, тож образ на коді CubeMX довів би чужу; (б) найслабшу ланку зміряно: кварц LSE 32.768 кГц у модулі є (паспорт Wio-E5 V1.1, Figure 1 — [S8] у [`rf_frontend_forks`](protocols/hardware/rf_frontend_forks.md)), а `PC14`/`PC15` серед виводів модуля немає (Table 1); CL і ESR паспорт не дає — тож `LSEDRV` для mini обирається запасом і перевіряється на стенді, а не успадковується від `LSEDRV` low вузла; (в) пін-мапу знято при застосуванні — таблиця «Пін-мапа LoRa-E5 mini» в розділі «Фізичне Підключення Апаратного Відладчика» на початку цього доку. ⊕ **Образ для mini є — 2026-10-09: таргет `soldier_lora_e5`** (`hal_glue/boards/lora_e5/`: TU-обгортка `main.c` зі справжніми тілами MX_* і MSP, лінкер-карта `stm32wle5jc_soldier.ld`, заглушка радіо з усіма полями `Radio_s`; збірка з `CCM_SELFTEST`) — перший злінкований `.elf` Солдата в історії репо, і саме лінк, а не компіляція, — його гейт у CI-лейні HAL. **Що він дає:** такт MSI 48 МГц; RTC на LSI (календар і backup-регістри живуть, точність — відсотки); АЦП синхронно від PCLK, лише ранг 1; RNG на MSI (скидний PLLQ мовчить); IWDG з найдовшим вікном ≈ 31–35.5 с (LSI 29.5–34 кГц, DS13105); `SysTick_Handler`, без якого HAL-таймаути не спливали б; вектор PVD і його NVIC — у самому `main.c`, NVIC вмикається після відновлення стану ([`FW.69`](00_07_Action_Plan_Tracker)). POST іде ДО завантаження ключів, тож самотест конвеєра 1.3 не потребує: на порожній сторінці ключа `Load_AES_Key` кличе `Error_Handler` → скид, і результат POST переписується на кожному старті — його й читає SWD під скидом (лише з option-бітом `SRAM_RST` = 1: з нулем системний скид стирає SRAM разом із результатом — `firmware/scripts/bench/RUNBOOK.md`, рядки 1.2 і 2.1). **Чого не дає — свідомо:** LSE і армінгу WUT (SEC.15), тож цикл після стартових кроків (POST самотесту чи вікна консолі логера) засинає без джерела пробудження, і плату перезапускає IWDG — лише якщо option byte `IWDG_STOP` його не заморозив; конвеєр 1.3 пише `IWDG_STOP=0`, і тоді плата спить до скиду (на платі без ключів до сну цикл не доходить зовсім — див. вище); радіо — заглушка; GPIO — ключ BME280 на PB10 разом з I²C2, лише під `BME280_GLUE_ENABLED` (самотест — через `BME280_SELFTEST`, логер і близнюк — через `FW70_LOGGER_ENABLED`, близнюк ще й через `FW2_CCM_ENABLED`, а образ дня першого кадру — лише через нього — [`00_07`](00_07_Action_Plan_Tracker) HW.32), піни консолі USART2 на PA2/PA3 і пін-трійка датчика дендрометра під `FW70_LOGGER_ENABLED` (логер і близнюк); розділ образів і драйвер — нижче, ⊕ 2026-11-26. ⊕ ⚖️ 2026-11-25: образ стає носієм логера П3 — сенсор · LSE/WUT · запис у Flash ([`00_07`](00_07_Action_Plan_Tracker) FW.70; присуд — [`01_03 §4`](01_03_Node_Rulings) ⊕ «П3 — пілот цієї зими»). ⊕ Носій запису — сторінковий журнал `firmware/common/logger_journal.h` (формат і межі — його шапка); вимір 2026-11-25: кільце на 180 діб — 18 сторінок (17 повних і одна, що стирається перед відкриттям, — `LOGJ_GUARANTEED_MEAS`) із 22 вільних під сторінкою 122; запас понад 180 діб — 30 вимірів, тобто 15 dw: кожен якір відновлення (скид · виставлення часу · розрив) зʼїдає dw, а пара, яку він обриває, — ще пів dw, тож гарантія тримається за 10–15 якорів на сезон (два з них — старт і виставлення часу — стоять ще вдома) [⊕ 2026-11-26: якоря виставлення часу логер пілота не пише — ⚖️ «(г) Якорі зчитування» нижче, тож удома стоїть один — старт], далі гинуть найстаріші доби; підсумок — за справної Flash і періоду WUT, рівного каденсу: відмова стирання чи заголовка коштує сторінку ємності кільця й сама рве гарантію, а розбіжність періоду з каденсом понад чверть пише якір на кожному пробудженні [⊕ 2026-11-26: з власним циклом (⚖️ «(А) Власний цикл» нижче) тік WUT коротший за каденс, а запис лягає лише на мітці сітки (`firmware/common/logger_cycle.h`), тож умову читати як «записи на сітці каденсу»]. ⊕ 2026-11-25 — журнал у образі (нога «запис логера» FW.70): сторінки 104–121 (§2.3), образ mini кінчається перед ними; на старті — монтування, заряджений якір BOOT (ляже з першою парою вимірів старту, тож петля скидів, коротша за каденс, журналу не торкається; ⊕ 2026-12-23 нижче) і вікно консолі на USART2 (`firmware/common/logger_console.h`) — ДО ключів, бо плата без конвеєра скидається в `Load_AES_Key`. Консоль образу лише читає (`D` · `S` · `Q`) [⊕ 2026-11-26: і `M` — вимір датчика для стенда, журналу не торкається, ⊕ нижче]: команду `T` чистий шар уміє, але календар Солдата — база `delta_t`, і писати його можна лише разом із базою через `Silken_Beacon_Commit` (SEC.42, [`03_05 §2.4`](03_05_Hardware_Symmetric_Crypto_and_Security)), тоді як вікно стоїть ще до відновлення бази з DR1 — тож запис календаря не підʼєднано. ⊕ ⚖️ **founder 2026-11-26 — «(г) Якорі зчитування (Recommended)»: «Календар не пишемо»** — на подання закритим списком у чаті; «Recommended» — рекомендація машини; решта опцій — описами з питання, скорочено: «(б) T із сентинелом бази» (`T` у вікні до ключів пише календар, а в DR1 кладе нуль «не виміряно», як PVD-рятівник; журнал в UTC, писач для стенда вже зараз, ключі не потрібні; ціна — третій писач DR1 і запис календаря повз маяк, тобто зміна грошового гейта, соло й з адверсаром, проти прочитання П4; радіо-образ із журналом мусить переприсудити) ⊥ «(а) T через маяк, з ключами» (`T` — другим санкціонованим викликом `Silken_Beacon_Commit` після відновлення бази, із тим самим станом; журнал в UTC, база зсувається чесно; ціна — плата з ключами, конвеєр RUNBOOK 1.3, і зміна грошового гейта) ⊥ «(в) Образ без грошового циклу» (`T` не залежить від `delta_t`; ціна — розвилка переїжджає в ногу циклу на WUT, а з нею й перебудова образу); (а)–(в) — прочитання машини з ноги FW.70, і всі три, за нею, міняють грошовий гейт; (г) додало подання. Текст опції дослівно: «Календар не пишемо. Хост ставить UTC біля рядка #S на встановленні й на кожному зчитуванні, мапер на хості переводить у UTC. Гейт SEC.42 не чіпаємо, байтів образу нуль. Ціна: запис журналу на кремнії чекає циклу WUT; UTC живе у файлі, не в журналі; два хостові скрипти. При «так»: нога закривається, процедура в RUNBOOK §6, скрипт захоплення й мапера, `T` лишається як шлях відмови.» Найслабша ланка, як подано в питанні: «запис Flash уперше торкнеться кремнію лише разом із циклом на WUT, тож два ризики зливаються в один». **Підстава** (з подання): гейта `tools/firmware/check_sec42_calendar.py` не торкається — ні нового писача календаря, бази чи DR1, тож П4 не перепитується (його підстава — «Бали досі рахуються з `delta_t`», [`01_03 §4`](01_03_Node_Rulings)); інформація про час та сама, що з `T`, якщо хостовий якір уцілів: дрейф лікує пара якорів, а не запис календаря, і епоху після втрати живлення в будь-якому варіанті якорить лише зчитування; календар переживає скиди — `HAL_RTC_Init` не пише TR/DR, а backup-домен скидає зміна джерела RTC або втрата живлення. **Ціна, ширша за текст опції** (з подання): до циклу на WUT писача журналу немає — підʼєднаний `T` був би ним (`logc_set_time` кличе `LogJ_Settle_Boot` і `LogJ_Anchor`); прапорець «час виставлено» в якорях пілота — 0 (календар в образі mini не пише ніхто), а на LSE `T` дав би журнал в UTC на весь сезон без файлу; доки рік у RTC = 00, біт `INITS` не стоїть і `HAL_RTC_Init` входить в INIT на кожному старті — значення календаря цілі, а дробова секунда, за семантикою RM0461 (у дереві його немає), губиться: ≤ 1 с на скид (стенд — RUNBOOK §6, крок (5а)) [⊕ 2026-12-24, за RM0461 Rev 11: сам лічильник скид не чіпає — «not affected by a system reset: the RTC current calendar registers» (§30.3.11), — а RTC_SSR на кожному вході в INIT «is initialized with» PREDIV_S (§30.3.9), тобто 0…1 с на скид; чи лишає INIT без запису TR/DR час і дату цілими, довідник прямо не каже, тож підкріплено, не закрито — судить той самий крок]. Друга найслабша ланка, спільна для всіх опцій: на LSI лінійна мапа між якорями крізь зимові температури бреше посередині інтервалу, а LSI(T) ніхто не міряв — дешевий вимір: `07_ktr_stand.py` із mini в морозилці (рядки `#M` — пари «UTC хоста ↔ секунди плати»). Провенанс — подання після одного раунду read-only адверсара (вердикт «подавати після правок», знахідки взято), корпус естафет `handoff/2026-11-26_time_anchor_submission_v2.md`. Застосування (2026-11-26): прилад — `firmware/scripts/bench/08_logger_readout.py` (захоплення з UTC хоста на рядку `#S` · мапа епох живлення · `--selftest`; стелі — його шапка), процедура — RUNBOOK §6, буліт «Журнал логера на кремнії»; `T` лишився шляхом відмови (`ERR,T`, host-тест). 📌 Машинне, не частина присуду (другий адверсар — на застосування): втрата живлення до першого запису епохи слідів у журналі не лишає (якір BOOT лягає лише перед записом), а перший вимір живе в RAM до другого, тож якір встановлення беруть повним захопленням ПІСЛЯ першої пари вимірів із показом тієї епохи живлення, що їде на дерево, і живлення далі не переривають (третій раунд адверсара); ранній якір мапер призначає лише епосі, де стоїть остання пара його ж захоплення разом із seq сторінки, на якій вона лежить, якір зчитування — лише за цілого дампа (четвертий раунд: обрізаний дамп міг не дійти до епохи, якій якір належить), лінію будує лише через крайні якорі епохи, рознесені ≥ 6 год [⊕ 2026-12-23: ламану через усі доведені якорі, рознесені ≥ 6 год, — пряма крізь крайні не давала частішим візитам звузити похибку LSI; тим самим рухом мапер зшиває дампи всіх візитів в один ряд за спільними вимірами — доти друкував лише останній, і старше за ≈ 180 діб гинуло б разом із початком росту], і відкидає її, якщо швидкість годинника між ними неправдоподібна для джерела (LSI 29.5–34 кГц → −7.8…+6.25 %; LSE ±200 ppm) — тоді `NA`; на LSI один якір UTC не ставить (`--clock lse` дозволяє сталий зсув). Тож до циклу запису журнал на кремнії не має чим писати — приймання запису Flash чекає ноги FW.70 «цикл на період WUT». ⊕ ⚖️ **founder 2026-11-26 (ніч) — «(А) Власний цикл (Recommended)»: цикл запису журналу живе у власному циклі логера, не в грошовому циклі Солдата** — на подання закритим списком у чаті; «Recommended» — рекомендація машини; решта опцій — описами з питання, скорочено: «(Б) У грошовому циклі Солдата» (вимір і запис — у Фазах Солдата, період WUT Солдата = каденс журналу; підстава — сезон на кремнії для фаз Солдата й носій SILENCE-1; ціна — dev-ключ одним SWD-записом, `IWDG_STOP=0` і WUT як єдиний бекстоп на зиму, морозна гілка й кома FW.69 у шляху запису, грошовий цикл щопробудження на заглушці радіо, Flash 3 084 − ≈ 330 Б; найслабша ланка — надійність пілота залежить від усіх гілок циклу Солдата) ⊥ «(В) Відкласти до стенда WUT» (рішення, яке від стенда не залежить, чекало б його). Текст опції дослівно: «Після вікна консолі логер: тік WUT ≤25 с із живим псом → кожен N-й тік вимір і запис → STOP2; до ключів і грошового циклу не доходить. Підстава: пілот судить ланцюг логера, а не невипробуваний на кремнії цикл Солдата з морозною гілкою; П4; option byte не потрібен. Ціна: фази Солдата сезону на кремнії не дістають; SILENCE-1 без носія в пілоті; без рефлексу брауноуту; другий вхід у сон; окремий гейт, щоб близнюк лишився доказом лінку. Сьогодні — чиста логіка тіків і host-тест; армінг WUT і глю — на стенд-день.» [⊕ 2026-12-23: останнє речення перевернуто — ⚖️ «Писати за гейтом», §1.10] Питання «коли писати армінг WUT» не ставилось: присуд 2026-06-15 (§1.10, «авторюється на bench-день») стоїть — перша чернетка подання його переглядала, read-only адверсар показав, що умова присуду («LSE clock-tree is real and the period is measurable» — плата на стенді) не змінилась, і питання знято. **Підстава** (з подання): грошовий цикл Солдата на кремнії не біг жодного разу й несе власні гілки — морозне `goto phase5_kenosis` (FW.10) саме в сезон пілота, кому PVD (FW.69), у ECB-збірці mruby-контракт щопробудження, ключі; грошовий шлях в образі пілота не виконується зовсім (П4); тік ≤ 25 с при живому псі не залежить від option byte `IWDG_STOP`; Flash, найімовірніше, звільниться (не міряно). **Ціна, ширша за текст опції** (з подання): фази Солдата, що сезону на кремнії не дістають, — Flash-KV, рятівник PVD, mruby-контракт, Фаза 5 (на кремнії вони потребують ключів у будь-якому образі); рефлексу брауноуту немає, бо PVD озброюється після ключів (від порваних записів журнал захищають ECCD і CRC заголовка); другий вхід у сон стоїть до ключів, поза Фазою 5 (гоча firmware #24), і awk-пін `standby_wake` його не бачить; гейтований близнюк лінкує гейтовані гілки, але головним шляхом прошиваного логера вже не є; тіки будять плату ≈ 3 500 разів на добу (оцінка машини: мізерно проти струму спокою AP2112). **Найслабша ланка** (з подання): якщо радіо з дерева ляже на цей самий образ, цикл доведеться зшивати з грошовим — питання подання «радіо з дерева»; другий вхід у сон — новий код, який перевірить лише стенд. Провенанс — подання після read-only адверсара (вердикт «подавати після правок»; обидва BLOCKER-и взято — окремий гейт для близнюка, зняте питання про строк армінгу), корпус естафет `handoff/2026-11-26_logger_cycle_submission_v2.md`. 📌 Машинне, не частина присуду (адверсар застосування — «комітити після правок», знахідки взято): розклад — часовий, не лічильний: вимір настає, коли секунди календаря дійшли до мітки сітки, тож загублений тік сітки не зсуває, а запізнення не більше за проміжок між тіками; «кожен N-й тік» опції — та сама сітка без загублених тіків і при тіку, що ділить каденс; ціна прочитання — календар читається щотіку, і розклад тримається, доки календар у межах епохи живлення не пише ніхто (⚖️ «(г)» вище); сітка циклу народжується з першого виміру — тієї самої секунди, з якої журнал рахує свою (якір BOOT), інакше дві сітки розійшлись би на зсув < каденс/4, якого журнал якорем не позначає; каденс ≥ 4 × тік; окремий гейт циклу, що в поданні стояв у «сьогодні», переїхав на глю — без глю йому нема чого гейтувати; після глю логер після вікна вже не скидається, тож домашній стенд KTR (аркуш, `07_ktr_stand.py`, ⚖️ «2σ усередині вікон») і крок (5а) RUNBOOK §6 — на збірці логера без гейта циклу. Застосування (ніч 2026-11-26): розклад — `firmware/common/logger_cycle.h` (host-тест `make -C firmware/test logger_journal`: сезон тіків по 25 с, частину загублено, на справжньому журналі — сітка точна до секунди, якоря розриву немає); глю — нога FW.70 «цикл логера» на стенд-день. ⊕ **2026-12-23 — дві розбіжності вимог до глю розсуджено за столом** (прочитання машини, не присуд; коду годинника це не пише). **(1) Зсув періоду ⚖️ 2026-12-19 (§1.10) логера не стосується.** Його предмет — фаза кадрів проти флашу Королеви (важіль подання, п. 7, дослівно: «випадковий зсув ПЕРІОДУ WUT Солдата»), а логер кадрів не шле. Перенести його на логер було б не лише зайвим: `HAL_RTCEx_SetWakeUpTimer_IT` на кожному переармуванні гасить WUTE і на тайм-ауті WUTWF повертається з вимкненим таймером — Солдатові цей ризик окупає зсув, логерові нічим; а P/8 від тіку 25 с дає до ≈ 28 с, тобто за `LOGCY_TICK_MAX_S` (на LSE запас до пса, ≈ 31 с на верхньому краю LSI, став би вдвічі меншим; коротший тік це обійшов би, тож підстава — не тут). Вимога «WUTR пише одна функція на всіх шляхах» стоїть: функція пише рівно той період, який дістала, зсуву всередині не має; цикл Солдата рахує P ± зсув перед кожним викликом, гілка PVD-коми дає їй P, а логер кличе її один раз перед першим сном — далі тікає автоперезавантаження. Ціна: сезон логера перезапису WUTR щоциклу не доводить — RUNBOOK 4.6 і нога аудиту SEC.15 чекають прогону саме того шляху. **(2) Гейт циклу вмикає `soldier_lora_e5`, а стендові потреби дістають новий таргет без нього — `soldier_lora_e5_bench`:** домашній стенд KTR і крок (5а) RUNBOOK §6 (вікно → скид → нове вікно) та сеанси на циклі Солдата — струм сну з dev-ключем («День плати mini», рядок 3.1), рядки 4.4–4.6, бенч-нога heartbeat SILENCE-1. Підстава — куди падає помилка: на стенді KTR і в кроці (5а) образ із циклом замовкає після першого вікна, і це видно одразу, а стендовий образ на дереві не записав би за сезон нічого; назва, що вже всюди значить «той, що їде на дерево», там і лишається. ⚠️ У замірах сну Солдата підміна тиха: образ із циклом теж спить і дає правдоподібне число не того циклу. Ознака на платі, за стертого журналу, — банер після сну й RST: у стендового образу поле «сторінка відкрита» лишається 0, образ із циклом відкриває сторінку першою ж парою вимірів (≥ 30 хв). Якщо сплутають усе ж на дереві, це показує крок «Встановлення» (він і вимагає стертого журналу): `capture` попереджає, а `map` не бере за якір файл без жодного показу. Тим самим комітом — свіп `git grep soldier_lora_e5` (CMake, обидва переліки в `ci.yml`, RUNBOOK із дефолтом «Який образ шити», шапки `07_ktr_stand.py` й аркуша KTR, речення «дзеркало прошиваного образу» про близнюка нижче, скіл). **Розмір, зміряний скретч-збіркою** (Arm GNU 13.2.Rel1, локально; армінг, `LogCy_Due`, `Logger_Measure`, `LogJ_Record`, STOP2 — у дерево не йшла): 24 528 Б проти 207 912 Б образу на `367ccbc8c` — цикл не повертається, тож з образу йде весь цикл Солдата разом із mruby (471 символ `mrb_` → 0). Наслідків два: тіснота Flash, заради якої ділили образи, логера з циклом не стосується; а близнюк із тим самим гейтом став би 24 584 Б, де з гейтованих гілок лишились би Standby у PVD-колбеку й MPU, а CCM, CAD, TDMA, ratchet і mesh із лінку зникли б (`nm`), — саме тому він гейта не вмикає (цикл Солдата в лінку далі тримають стендовий образ, близнюк, самотест і образ радіо). ⊕ **2026-12-23 — петля скидів, коротша за каденс, більше не стирає сезону** (дефект знайшов адверсар, відтворено сезоном на хості). Якір BOOT лягав із першим виміром старту, а вимір настає одразу, тож пес над мертвим WUT (≈ 38 с на коло), мокрий порт коробки чи елемент, що просідає під навантаженням, клали по dw на кожен старт: 4 590 dw кільця — ≈ 2 доби, і весь записаний ряд зникав, а `judge` пояснював це рідкими візитами («логера за це не судимо»). Тепер якір чекає в RAM разом із половиною A і лягає її секундою, коли пара готова (`LogJ_Record`, `LogJ_Settle_Boot`); числа скидів у такій петлі журнал не має — лише перерву й код останнього; скиди, рідші за каденс, і далі пишуть якір на кожну пару, тобто їдять місце кільця до ≈ 4× (межі — шапка `logger_journal.h`). Перехід «датчики → вимір → запис» — `firmware/common/logger_measure.h`: доти він жив у тілі `main.c`, і мовчазний BME280 лягав би в журнал числом. Носій обох — `make -C firmware/test logger_readout`: сезони пілота кодом прошивки до вироку `judge` (справний · без BME280 · датчик із пропусками й з обірваною землею · місяць без запису · три петлі скидів · дві втрати живлення між візитами); `judge` друкує й скиди вікна, а епоху живлення без якоря затискає між сусідніми (вирок — лише спільний для крайніх місць і рівного поділу) [⊕ 2026-12-25: останню — до миті, коли плату ввімкнено знову (її дає якір зчитування); на LSI з одним якорем вирок мусить бути той самий для всієї паспортної смуги, а за молодої попередньої епохи (до двох діб) — і для календаря, що тривав, і для нового, що її переріс: якір BOOT чекає першої пари, тож у петлі скидів новий календар може початись у журналі пізніше, ніж скінчилась попередня епоха; межі — шапка скрипта] [⊕ 2026-12-25: плату замінено запасною — до останнього цілого дампа старої дерево її, разом із тишею, а що нова записала до тієї миті, те домашнє й у ряд не йде; журнал, що починається не зі сторінки 0, — та сама плата, чиє спільне затерло кільце, і в ньому все з дерева]. Сам журнал судить ще й оракул — `test_random_histories_…` у `test_logger_journal.c`: випадкові історії зі скидами, відмовами Flash і смертю чипа посеред запису проти списку поданого (за відмов Flash — лише «не бреше»: втрат там не судить). Виміряно лінкером (Arm GNU 13.2.Rel1, локально): образ із логером, обробником NMI для ECCD і CRC-8 заголовка сторінки журналу — 209 688 Б із 212 992 під сторінкою 104 (98.45 %, запас 3 304 Б ≈ 3.3 КБ; що скільки коштує — рядок образу в таблиці бюджету Flash нижче), той самий образ без бенч-POST-ів `CCM_SELFTEST` + `BME280_SELFTEST` — 202 072 Б (вимір до обробника й CRC). Тож POST-и коштують ≈ 7.3 КБ, і коли наступна нога FW.70 (драйвер датчика, цикл на WUT) не влізе, лік — образ логера без бенч-POST-ів (вони для RUNBOOK 2.1, не для пілота), а не зсув журналу. ⊕ 2026-11-26 — 🔴 **запас судить тулчейн CI, а не локальний** (числа вище — локальні): той самий образ на apt `arm-none-eabi-gcc` 14.2.1 гейта `ci.yml › firmware_arm_build` — 212 356 Б із 212 992, запас **636 Б** (прогони на 070a12348 і 82840b2e0); локальний Arm GNU 13.2.Rel1 занижує образ на ≈ 2.7 КБ. Драйвер датчика пілота (нога FW.70) додав на CI +840 Б (локально +952), переповнив FLASH на 204 Б і відкочений — 6fddfba3d → bb8d861f8; і «≈ 7.3 КБ» POST-ів — теж локальне число й до того, як логер сам тримав би руки BME280 (із драйвером, локально: ≈ 3.3 КБ). Перемір запасу — рядком `FLASH:` у лозі прогону CI (`gh run view <id> --log`), не лише локально; з розділу образів таких рядків три — парування нижче. ⊕ ⚖️ **founder 2026-11-26 — «Розділити образи (Recommended)»** — лік від тісноти образу mini, на подання закритим списком у чаті (опції: «Розділити образи» ⊥ «Логер без циклу Солдата» ⊥ «Шукати байти»; «Recommended» — рекомендація машини). Текст опції дослівно: «Логер — без бенч-POST-ів CCM/BME280, а для RUNBOOK 2.1/2.2б — окремий образ-самотест. Підстава: POST-и потрібні стенду, не пілоту; локально ≈ 3.3 КБ. Ціна: ще один образ у CI-лінку й рядок RUNBOOK «який образ шити». При «так» — роблю розділ, переміряю на CI, повертаю драйвер. Найслабша ланка: на CI економію ще не міряно.» 📌 Машинне, не частина присуду: лік — розділ образів, а не зсув журналу (так і передбачав абзац 2026-11-25 вище; зсуву серед опцій не було); «≈ 3.3 КБ» у підставі виміряно на драйвері, де логер сам тримав руки BME280; без драйвера POST-и коштують 7 256 Б (вимір нижче) — підстава від цього не слабшає. Застосування (2026-11-26): з плати `hal_glue/boards/lora_e5/` лінкуються три образи [⊕ 2026-11-29: четвертий — образ із радіо `soldier_lora_e5_radio`, рядок таблиці footprint вище; ⊕ 2026-12-25 — він і є образом дня першого кадру, RUNBOOK 2.1a], різниця — лише набір дефайнів (`firmware/CMakeLists.txt`, після `foreach`). **`soldier_lora_e5`** — логер пілота П3, що поїде на дерево після фліпу `FW70_LOGGER_CYCLE_ENABLED`, **без** бенч-POST-ів; ⚠️ доти циклу запису в ньому немає, і на дерево їде `soldier_lora_e5_cycle` (RUNBOOK §6, «Який образ»); **`soldier_lora_e5_selftest`** — образ-самотест RUNBOOK 2.1 · 2.2 · 2.2б (`CCM_SELFTEST` + `BME280_SELFTEST`, логера не несе — інакше ріс би разом із ним); **`soldier_lora_e5_gated`** — логер із гейтованим набором (дзеркало прошиваного образу, бо саме логер має з гейтами спільну гілку — MPU-розкладку журналу під `SEC21_MPU_ENABLED`). Пару «POST + гейти» не лінкує жоден — свідомо: гейтованих гілок POST не має (`ccm_selftest.h` · `sym_selftest.h` жодного `_ENABLED` не читають), а `hal_check`/`hal_check_ccm` POST-ів не компілюють. Виміряно лінкером тим самим прогоном, що й HEAD (Arm GNU 13.2.Rel1, локально): логер 202 432 Б (−7 256 Б проти 209 688 Б HEAD; тож POST-и без рук BME280 у логері коштують 7 256 Б, а не 3 384 Б — те число (210 640 − 207 256, тіло 6fddfba3d) стояло на драйвері, де логер тримав руки BME280 сам), самотест 204 984 Б, близнюк 205 528 Б (−2 728 Б проти 208 256 Б HEAD). Стеля 208 КБ — одна лінкер-карта на всі три, тож переповнення будь-якого валить лінк, і до повернення драйвера найтісніший — близнюк, а не логер. Драйвер на розділеному логері коштуватиме +4 824 Б локально (207 256 − 202 432), а не +952 Б: повертаючись, він приносить логерові руки BME280, які доти ніс `BME280_SELFTEST` (тіло 6fddfba3d: логер із драйвером без POST-ів — 207 256 Б). Найслабшу ланку судять рядки `FLASH:` CI — у лозі образ називає рядок `Linking C executable <образ>.elf` над кожним, лінки паралельні й порядок довільний. 📌 Дописка 2026-11-26 — найслабшу ланку зміряно (`ci.yml › firmware_arm_build`, apt `arm-none-eabi-gcc` 14.2.1, прогін на 32367090e; текст присуду вище не переписано): логер 205 140 Б — запас **7 852 Б** замість 636 (−7 216 Б проти 212 356 Б прогону на bb8d861f8), самотест 207 708 Б (запас 5 284 Б), близнюк 208 132 Б (запас 4 860 Б — найтісніший і на CI; −2 776 Б проти 210 908 Б); розрив тулчейнів на трьох образах — 2 604…2 724 Б. Прогноз машини, не вимір: логер із драйвером ≈ 209 964 Б на CI (запас ≈ 3 028 Б), і цикл на WUT (≈ +330 Б) ще вміщається. ⊕ 2026-11-26 — **драйвер датчика пілота повернено на розділений логер** (нога FW.70; написаний у 6fddfba3d, відкочений bb8d861f8, бо переповнив FLASH нерозділеного образу; клас KTR-10, `firmware/common/pot_dendro.h`, host-тест `make -C firmware/test pot_dendro`): ключ збудження — `PA0`, повзунок і верх доріжки — два входи АЦП (`PB3`/`PB4`, пін-мапа mini вище); показ — частка повзунка в збудженні у шкалі журналу (0…65520), тож падіння на ключі й VDDA скорочуються, а без другого входу температурний хід ключа став би фальшивою тепловою петлею (оцінка — шапка `pot_dendro.h`). Вимір — 256 вибірок на канал із довгою вибіркою (`ADC_SAMPLETIME_160CYCLES_5` — струм повзунка < 1 мкА, вимога ноги драйвера), збудження двома половинами довкола блоку повзунка, тож і лінійне просідання живлення за час виміру скорочується; під ключем, за оцінкою машини, ≈ 10 мс при 0.66 мА. Входи `PB3`/`PB4` ставить у аналоговий режим `HAL_GPIO_DeInit`, бо `HAL_GPIO_Init` у цьому режимі не пише PUPDR, і скидова підтяжка JTAG-піна лишилась би записаною. Сьогодні вимір кличе лише консоль: `M` друкує рядок для домашнього стенда й журналу не торкається (аркуш [`ktr_home_stand_sheet`](protocols/hardware/ktr_home_stand_sheet.md)); ряд у журнал ляже з циклом на WUT через той самий `Logger_Measure`. ⊕ 2026-12-23: дужку аналогу (§1.10) несе сам `Logger_Measure`, тож `M` на стенді й цикл на дереві калібрують АЦП однаково — перед кожним виміром; доти `Logger_Boot` калібрував раз на вікно, і стенд не бачив би складової, яку дерево має в кожному вимірі: HAL округлює усереднений код калібрування до цілого, і від виміру до виміру нуль може скакнути на крок (якщо крок — один відлік АЦП, це ≈ 1.6 мкм посеред ходу KTR-10 і ≈ 3 мкм біля низу проти межі 5 мкм — оцінка машини, вагу кроку не зміряно). Ціна — +40 Б образу логера (207 872 → 207 912 Б, локально). Руки BME280 (температура біля рами) логер вмикає сам — після розділу їх більше не приносить `BME280_SELFTEST`, і саме вони, а не код датчика, — більша частина ціни повернення. Виміряно лінкером тим самим прогоном (Arm GNU 13.2.Rel1, локально): логер 207 256 Б (+4 824 Б проти розділеного; те саме число, що «без бенч-POST-ів» у тілі 6fddfba3d), самотест 204 984 Б (без змін — драйвер під гейтом логера), близнюк 206 912 Б (+1 384 Б) — найтісніший знову логер. 📌 Дописка 2026-11-26 — CI зміряв повернення (`ci.yml › firmware_arm_build`, прогін на 1b0012d8d; рядки `FLASH:` паровані з `Linking` — цього разу близнюк злінкувався першим): логер 209 908 Б, 98.55 % — запас **3 084 Б** (+4 768 Б проти 205 140 Б розділеного), близнюк 209 476 Б (запас 3 516 Б), самотест 207 708 Б (без змін); прогноз за розривом тулчейнів (209 964 · 209 516) влучив у межах 56 Б. Цикл на WUT (≈ +330 Б) у запас логера вміщається. ⚠️ Джерело RTC живе в backup-домені: перший образ із LSE на тій самій платі змінить його, і HAL при цьому скидає домен разом із DR0..DR19. **Що розвідка образу знайшла у вузловому коді — виправлено того ж дня:** АЦП читав два канали без вибору каналу (§1.4) і «Датчик смерті» ставив зовнішній вхід замість порогу 2.2 В (§1.10, PVD). ⚠️ Стеля compile-lanes до того: OBJECT-lib **компілює, не лінкує** → ungated-референс gated-символу (клас OnCadDone link-бомби ARCH.26, знято гейт-симетрією 2026-07-11) невидимий CI аж до повного `.elf` — нова гейтована гілка мусить бути **гейт-симетричною** (прототип + реєстрація + дефініція під одним `#if`). ⊕ 2026-10-09: бойову конфігурацію Солдата (+ `CCM_SELFTEST`) тепер лінкує `soldier_lora_e5`, а гейтовані гілки лінку досі не бачить ніхто [⊕ гейтовані гілки лінкує `soldier_lora_e5_gated` з 2026-10-15; POST з 2026-11-26 — у `soldier_lora_e5_selftest`].

⊕ **2026-12-23 — цикл логера за гейтом** (застосування ⚖️ «Писати за гейтом», §1.10; **на кремнії не бігло**). Гейт — `FW70_LOGGER_CYCLE_ENABLED` (`firmware/soldier/main.c`, дефолт 0): жоден із чотирьох попередніх образів не змінився — звірено побайтово проти перезбірки з `HEAD` (Arm GNU 13.2.Rel1, локально). Порядок тіка — `firmware/common/logger_run.h`: пес, якщо календар зрушив, → вимір за сіткою → армінг, якщо таймер ще не тікає, → сон. Руки — `main.c`: `Soldier_Wut_Arm` (єдиний писач WUTR), вектор `RTC_WKUP_IRQHandler`, вхід у STOP2, `Logger_Run` одразу за `Logger_Boot` і до ключів. Період у регістр переводить `firmware/common/wut.h` (P секунд — це P − 1); відлік — від секунди календаря, тож перехід LSI → LSE міняє дільники `MX_RTC_Init` плати, а не цей код. **Вибори машини:** армінг не вдався — плата чекає тік наяву й пробує знову (ціна — струм бадьорого ядра; виміри йдуть, поки йде календар), але не довше доби на один старт: далі пса не годує ніхто, і плату забирає скид. Стеля: відмови, що переживає скид, це не лікує — плата не спить зовсім, елемент сідає за тижні, у журналі видно `#R,0,4` раз на добу; до дерева її ловить струм (RUNBOOK §6, крок (8)); календар став — пес голодний одразу, бо лікує його тільки скид (на кварці — відступ на LSI, ⊕ нижче); календар не прочитався — тік без виміру, сітка на місці. **Чим судиться без плати:** `make -C firmware/test logger_journal` (порядок, відмови армінгу, календар, що став чи не прочитався, сезон 180 діб), прохід `standby_wake` (тіла рук), лінк `soldier_lora_e5_cycle` у CI і звірка, що вектор у ньому — наш. **Чого це не доводить:** самого пробудження, гасіння WUTF, відновлення після STOP2, струму, ходу LSI на морозі — RUNBOOK §6, «Журнал логера на кремнії», крок (8). **Фліп** — після стенда, за поділом образів вище ((2), ⊕ 2026-12-23): гейт дістає `soldier_lora_e5`, стендові потреби — новий `soldier_lora_e5_bench`, а `soldier_lora_e5_cycle` зливається; ⚠️ доти на домашній стенд KTR його не шити — після вікна консолі він назад не повертається.

⊕ **2026-12-24 — кварц за власним гейтом** (`FW70_LOGGER_LSE_ENABLED`, дефолт 0; без гейта циклу — `#error`, бо зміна джерела стирає DR0..DR19; **на кремнії не бігло**). Прочитання машини, не присуд: котрий генератор їде на дерево, вирішує стенд (опція 2026-12-23, §1.10), а годинник пілота судимо лише на кварці ([`01_03 §4`](01_03_Node_Rulings) ⊕ «П3 — критерій провалу логера й дати монтажу пілота»), тож стендові потрібен код обох. Образ-доказ — `soldier_lora_e5_cycle_lse`; обере стенд кварц — `soldier_lora_e5` дістає обидва гейти, а обидва образи циклу зливаються. **Правила** — `firmware/common/rtc_source.h` (host-тест `make -C firmware/test rtc_source`), руки — `MX_RTC_Init` плати. Джерело вибирають один раз, на старті: RTC уже на кварці й календар іде — не чіпають ні домену, ні самого RTC: `HAL_RTC_Init` за року 00 входив би в INIT на кожному старті, і вісім зайвих RST за 6 год уже виводили справний кварц за ±200 ppm зчитувача (стеля: дільника й формату годин чужого домену на кварці старт теж не звіряє, тож після чужого образу перший старт — із POR); інакше — скид домену, привід `LSEDRV` = 11 до `LSEON` (RM0461 §6.2.5; ≈ 0.4 мкА понад найменший — DS13105 Table 60), і хід календаря питають до ≈ 5 с, а не раз: після просідання живлення домен живий, а кварц розгойдується наново. Скид домену вмикає внутрішній тампер 3, і зупинка LSE через нього стирає backup-регістри (ES0506 §2.6.4) та SRAM2 (RM0461 Table 2), де в образу стек, тож його гасять одразу; чи діє він без LSECSS, довідник не каже. Не став — LSI й ознака в DR17 (§2), тож наступні скиди календаря не стирають; знову кварц пробують після зняття живлення. Плата після образу на LSI переходить на кварц першим же стартом, новою епохою журналу. **Кварц, що став посеред сезону:** RTC стоїть, таймер пробудження мовчить, пес скидає плату (у сні — лише за `IWDG_STOP` = 1; наяву — завжди: без такту RTC таймера не переармувати, а тік, що застав календар на місці, пса не годує), і старт іде на LSI новою епохою. Живий кварц чи ні, судить хід календаря (RSF, RM0461 §30.3.10), а не `LSERDY`: що стає з прапорцем, коли кварц зупиняється, довідник не каже, а прапорець, що лишився, дав би петлю скидів до вікна консолі. **Не обрано — LSECSS**, апаратний сторож кварцу (прочитання машини): він сам ловить зупинку, будить зі Stop 2 (RM0461 Table 37) і дає перейти на LSI без скиду домену (§6.4.30, §6.2.11; §6.2.15 цього винятку не згадує, тож судить стенд) — без нової епохи й без чекання пса. Ціна — переривання, якого сон логера не знає, і епоха з двома швидкостями: мапер судить епоху за одним джерелом, тож журналові потрібен був би якір зміни джерела. Повернутись, якщо стенд (RUNBOOK 4.1–4.3) покаже кварц, що стартує, а потім стає. **Джерело видно** в останньому полі `#S` обох образів із циклом (0 — LSI, 1 — кварц, 2 — LSI після відмови кварцу): `08_logger_readout.py` бере його для кожної епохи сам; `--clock lse` поверх LSI він відкидає, а `--clock lsi` поверх кварцу `map` приймає з позначкою `@lsi`: так дістає UTC ряд, де кварц часом стояв (швидкість поза ±200 ppm), і судить його `11_tomst_rhythm.py` — присуд пропускає до години. **Чим судиться без плати** — сцена `quartz` віртуальної плати (§12.8). **Чого це не доводить:** чи кварц модуля стартує, зокрема на морозі, який привід йому потрібен і як він іде, — RUNBOOK 4.1–4.3.

⊕ **2026-12-24 — чотири пастки кремнію, закриті до плат.** Образ `soldier_lora_e5_cycle` прогнано на моделі чипа, а глю mini звірено з RM0461 Rev 11, DS13105 Rev 12 і ES0506 Rev 5; ⛔ кремнію це не атестує — судить стенд, RUNBOOK §6. (1) **Сон.** RM0461 §32.4.16 вимагає вимкненого I2C перед Stop 2, а `HAL_I2C_Init` лишає його ввімкненим: підготовка тепер одна — `Soldier_Stop2_Prepare`: крізь `Soldier_Stop2_Enter` у циклі логера й Фазі 5 і напряму в комі PVD (гоча `firmware` #33; прохід `standby_wake` ловить виклик `HAL_PWREx_EnterSTOP2Mode` повз неї, а входу голими регістрами не бачить). (2) **Температура.** Вендорний HAL кидає обмін на першому BERR, хоч ES0506 §2.7.2 каже, що хибний обміну не псує; `Bme280_Sense` повторює замір один раз — і для логера, і для кадру CCM, і для POST. (3) **Консоль.** Поза 0…85 °C MSI може відійти до −8…+6 % (DS13105 Table 63; з якого боку мороз, паспорт не каже), а приймач терпить ≤ 3.88 % (RM0461 Table 233, один відлік на біт), тож узимку біля дерева консоль могла б не відповісти; USART2 тепер іде від HSI16, увімкненого лише на вікно, а якщо він не встав — від PCLK1, і журнал пише далі. (4) **Порваний запис Flash.** Давня виправлена помилка (ECCC) глушила нову, і сміття лягало в журнал виміром — гоча #31; сміття, яке кремній видав за справне, відкидає зчитувач `08_logger_readout.py` за стрибком слота (межі — його шапка).

```
firmware/
  CMakeLists.txt              — owned-код (logmel.c) + CMSIS-DSP + size + guarded HAL
  cmake/arm-none-eabi.cmake   — toolchain-file (Cortex-M4 soft-float; pin Arm GNU 13.2.Rel1)
  mruby/build_config.rb       — mruby builds (host mrbc / host-min / arm minimal)
  extern/                     — pinned submodules (перелік — `.gitmodules`; ролі й піни — §12.5)
tools/firmware/
  gen_bytecode.sh             — mrbc: metabolic_core.rb + bio_contract.rb → lorenz_bytecode.h · + ccm_contract.rb → ccm_bytecode.h (+ --check drift)
  check_bytecode.py           — light stdlib stamp-gate (CI firmware_test)
  run_bytecode_vm.sh          — minimal-VM harness: ганяє committed bytecode (mrb_load_irep)
```

Детальні recipe (env, локальний прогін, регенерація) — скіл `ml-engineering`. Локально:

```bash
cmake -B firmware/build -S firmware --toolchain $PWD/firmware/cmake/arm-none-eabi.cmake \
  -DCMSISCORE=$PWD/firmware/extern/CMSIS_6/CMSIS/Core   # toolchain path must be absolute
cmake --build firmware/build --target size        # arm-none-eabi-size logmel.o
tools/firmware/gen_bytecode.sh --check            # bytecode mirror == bio_contract.rb
tools/firmware/run_bytecode_vm.sh                 # minimal VM runs the bytecode
```

**ABI-інваріант:** STM32WL Cortex-M4 — **без FPU**
(слово "FPU" відсутнє у DS13105/RM0461; рання версія цього розділу і
toolchain-файлів помилково пінила апаратний FPv4 hard-float — такий `.elf` на
кремнії впав би в UsageFault на першій VFP-інструкції). Тому **всі** ARM-збірки
(toolchain-file, mruby `build_config.rb`, обидві QEMU-ноги §12.7) —
`-mfloat-abi=soft`: float і double йдуть software `__aeabi_*`. QEMU-startup
свідомо не вмикає CPACR — випадкове повернення hard-float ловиться як
`PARITY-ABORT fault` (ABI-tripwire), а повернення hard-float токенів у канон
блокує `deprecated_terms`-гейт.

**Виміряний footprint:**

| Артефакт | Flash (.text) | Static RAM |
|---|---|---|
| mruby core (bytecode-only, `libmruby_core.a`) | ~117 KB | 0 — mruby 4.0.0 ROM-таблиці у `.rodata` |
| logmel.c (наш DSP, `LOGMEL_USE_CMSIS`) | ~6.3 KB | 28 B |
| lorenz_bytecode (mrbc) | ~2.5 KB | 0 |
| Ed25519-перевірка печатки OTA (Monocypher + SHA-512, FW.23, 2026-10-06) | ~10.8 KB | 0 (пік стеку ≈2.0 КБ) |
| **Повний злінкований образ Солдата** — LoRa-E5 mini, `CCM_SELFTEST` (`soldier_lora_e5`, 2026-10-09; ⊕ `BME280_SELFTEST` з 2026-11-09; ⊕ з 2026-11-26 — логер без бенч-POST-ів, POST-и — рядок образу-самотесту нижче) | ⊕ без бенч-POST-ів (розділ образів, 2026-11-26): 202 432 Б, 95.04 % (Arm GNU 13.2.Rel1, локально; −7 256 Б проти 209 688 Б HEAD тим самим прогоном) · 205 140 Б, 96.31 % (apt-тулчейн CI, прогін на 32367090e; −7 216 Б); ⊕ із драйвером датчика KTR-10, поверненим на розділений логер (2026-11-26): 207 256 Б, 97.31 % (Arm GNU 13.2.Rel1, локально) · 209 908 Б, 98.55 % (apt-тулчейн CI, прогін на 1b0012d8d; +4 768 Б), а локально +4 824 Б (проти розділеного логера тим самим прогоном — здебільшого руки BME280, які доти ніс `BME280_SELFTEST`; нові функції драйвера — 446 Б за `nm`, тіло 6fddfba3d); далі в клітинці — образ із POST-ами: з логером FW.70 (з 2026-11-25; регіон образу — під сторінкою 104, 208 КБ): 209 688 Б, 98.45 % (Arm GNU 13.2.Rel1, локально, 2026-11-25): перевірка CRC-8 заголовка сторінки журналу на монтуванні й у дампі коштує 144 Б (шлях відкриття сторінки — стирання, перевірка стертості, заголовок — в образ ще не лягає: запису образ не має, його ціну несе рядок журналу нижче), обробник NMI для ECCD — 200 Б, кожне проти перезбірки без нього тим самим прогоном; «стала 8 Б» між сесіями — два прилади (зʼясовано 2026-11-26): тут публікують рядок `FLASH:` лінкера, а `arm-none-eabi-size` (text + data) не рахує щілини вирівнювання між `.isr_vector` (0x138 Б) і `.text`, що починається з 0x08000140; ⊕ apt-тулчейн CI (прогін на 070a12348) — 212 356 Б, 99.70 %, запас 636 Б; число залежить від тулчейну; до логера: 204 776 Б (той самий тулчейн, 2026-11-25) · 200 960 Б (apt-тулчейн CI, вимір 2026-10-09 — після нього не переміряно) ⊕ 2026-12-15 — переміряно рядком `FLASH:`: 210 420 Б, 98.79 % (apt-тулчейн CI, прогін на 921072218 — останній коміт джерел прошивки; запас 2 572 Б) · 207 776 Б, 97.55 % (Arm GNU 13.2.Rel1, локально, HEAD 92ef503f0); статика 3 824 Б (крок FW.26 того прогону) | ⊕ без POST-ів — 3 744 Б (2026-11-26), із драйвером — 3 832 Б; із POST-ами — 3 864 Б статики з логером і станом перевіреного читання Flash (+ купа `_sbrk` до стек-резерву 12 КБ) |
| Той самий образ із гейтованим набором `hal_check_ccm` (`soldier_lora_e5_gated`, 2026-10-15) — доказ лінку гейтованих гілок, не образ для прошивки; ⊕ з 2026-11-26 — дзеркало логера без POST-ів | ⊕ дзеркало логера без POST-ів (2026-11-26): 205 528 Б (Arm GNU 13.2.Rel1, локально; −2 728 Б проти 208 256 Б HEAD тим самим прогоном) · 208 132 Б, 97.72 % (apt-тулчейн CI, прогін на 32367090e; −2 776 Б проти 210 908 Б); ⊕ із драйвером датчика — 206 912 Б (локально, +1 384 Б; RAM — 3 840 Б) · 209 476 Б, 98.35 % (CI, прогін на 1b0012d8d); раніше — 197 416 Б проти 199 032 Б бази того самого прогону (Arm GNU 13.2.Rel1, локально, 2026-10-15); ⊕ з логером, обробником NMI для ECCD і CRC-8 заголовка журналу — 208 256 Б (2026-11-25; перевірка CRC заголовка +152 Б, обробник +200 Б — кожне проти перезбірки без нього тим самим прогоном; та сама стала 8 Б між сесіями, що й у рядку вище) ⊕ 2026-12-15 — 209 940 Б, 98.57 % (apt-тулчейн CI, прогін на 921072218 — останній коміт джерел прошивки) | 3 544 Б статики (з логером — 3 856 Б; з обробником — 3 872 Б; ⊕ дзеркало логера без POST-ів — 3 840 Б, 2026-11-26) |
| Образ-самотест RUNBOOK 2.1 · 2.2 · 2.2б — `CCM_SELFTEST` + `BME280_SELFTEST`, без логера (`soldier_lora_e5_selftest`, 2026-11-26) | 204 984 Б, 96.24 % (Arm GNU 13.2.Rel1, локально, 2026-11-26) · 207 708 Б, 97.52 % (apt-тулчейн CI, прогін на 32367090e) ⊕ 2026-12-15 — 208 212 Б, 97.76 % (apt-тулчейн CI, прогін на 921072218 — останній коміт джерел прошивки) | 3 664 Б статики |
| Образ дня першого кадру зі справжнім SubGHz-драйвером замість заглушки, без логера й POST-ів (`soldier_lora_e5_radio`, 2026-11-29; лише на плату «2 — друга», RUNBOOK 2.1a — факти модуля звірені лише за столом, абзац «RF-тракт» під пін-мапою mini, [`00_07`](00_07_Action_Plan_Tracker) FW.70) | ⊕ 2026-12-25 — CCM, телеметрія з першого старту й сторож ключа кластера: 209 112 Б, 98.18 % (Arm GNU 13.2.Rel1, локально), +304 Б проти перезбірки без них тим самим прогоном: пішли контракт і насіння Лоренца (≈ 5.3 КБ), прийшли CCM і рука BME280 — I2C2 і ключ `PB10` (≈ 3.3 КБ разом із `exp`), якої той день не потребує; apt-тулчейн CI — 211 604 Б, 99.35 %, запас 1 388 Б (прогін на 7acc15005). ⊕ 2026-11-30: хуки модуля Wio-E5-LE (керування RF-ключем на `PA4`/`PA5`, CLKDE, плече LP) — 207 448 Б, 97.40 % (Arm GNU 13.2.Rel1, локально), тобто +752 Б проти бази з HEAD тим самим тулчейном: `HAL_GPIO_Init` 344 Б і `HAL_GPIO_WritePin` 10 Б (образ доти GPIO не налаштовував), решта — тіла `RBI_Init` · `RBI_ConfigRFSwitch` · `Silken_Radio_Subghz_Init`, помічника CLKDE, а з драйвера — `SUBGRF_ClearDeviceErrors` · `SUBGRF_GetDeviceErrors`, яких образ доти не кликав; два знімки-свідки для стенда (`lora_e5_radio_dev_errors` · `lora_e5_smpsc0r_seen`) — у `.data` із сентинелами; рядок RAM лінкера без змін, три інші образи mini — побайтово ті самі (локально й у CI); на apt-тулчейні CI — 210 164 Б, 98.67 % (прогін на 5c08ad69e, рядок `FLASH:`), той самий +752 Б, запас 2 828 Б. ⊕ 2026-12-03, прогін на 415b2ad3f (SEC.20 — прохід сторінки контракту до VM, §2.3): 210 356 Б, 98.76 % — запас 2 636 Б (+192 Б); логер тим самим прогоном — 210 108 Б (+200 Б). ⊕ 2026-12-23 — контрольне слово сторінки контракту (SEC.20, §2.3): +720 Б локально (Arm GNU 13.2.Rel1; логер, самотест і гейтований — +680 · +680 · +536); до зміни на CI — 210 732 Б, запас 2 260 Б (прогін на e238173b3). Далі — замір 2026-11-29, без цих хуків: 206 696 Б, 97.04 % (Arm GNU 13.2.Rel1, локально, 2026-11-29) · 209 412 Б, 98.32 % (apt-тулчейн CI, прогін на 1b22e1677); той самий образ із заглушкою радіо — 196 696 Б тим самим прогоном, тож драйвер у нашому лінку коштує 10 000 Б (`radio.c` · `radio_driver.c` · HAL SUBGHZ · 64-бітне ділення libgcc · клей плати · мʼякий таймер; вендорні Sigfox і узагальнену конфігурацію вимкнено в `radio_conf.h` — з їхніми дефолтами було 11 712 Б; без LR-FHSS, довгих пакетів, диспетчера таймерів і керування RF-ключем) — більше за запас образу логера за обома тулчейнами ⊕ 2026-12-15 — 210 732 Б, 98.94 % (apt-тулчейн CI, прогін на 921072218 — останній коміт джерел прошивки) — найтісніший із чотирьох образів того прогону | ⊕ 2026-12-25 — 4 056 Б статики; доти 4 016 Б (із заглушкою — 3 544 Б, +472 Б) |
| Логер із власним циклом на таймері пробудження (`soldier_lora_e5_cycle`, 2026-12-23; доказ лінку, гейт у 0) | 24 848 Б, 11.67 % (Arm GNU 13.2.Rel1, локально) · 25 304 Б, 11.88 % (apt-тулчейн CI, прогін на 388b48067) ⊕ 2026-12-24 — 25 440 Б, 11.94 % (CI на 9715022a1); 2026-12-25 — 25 888 Б, 12.15 % (CI на 7acc15005): цикл не повертається, тож лінкер викидає цикл Солдата разом із mruby (символів `mrb_` — жодного) | — |
| Той самий логер, RTC від кварцу (`soldier_lora_e5_cycle_lse`, 2026-12-24; доказ лінку, гейт у 0) | 25 400 Б, 11.93 % (Arm GNU 13.2.Rel1, локально; `soldier_lora_e5_cycle` тим самим прогоном — 25 104 Б) · 26 176 Б, 12.29 % (apt-тулчейн CI, прогін на 7acc15005) | — |
| Стенд обривів запису Flash (`soldier_lora_e5_torn`, 2026-12-24; лише стенд, RUNBOOK §6, «Журнал логера на кремнії», крок (6)) | 28 328 Б, 13.30 % (Arm GNU 13.2.Rel1, локально) · 29 792 Б, 13.99 % (apt-тулчейн CI, прогін на 7acc15005): стенд не повертається, тож цикл Солдата й mruby лінкер викидає | 1 016 Б статики |
| Сторінковий журнал логера П3 (`logger_journal.h`, FW.70) — увесь API в окремому TU, прапорці образу (`-Os`, `-fstack-protector-strong`); з 2026-11-25 в образ логера і його гейтованого близнюка лягають лише монтування й дамп (з консоллю `logger_console.h` і USART2-HAL — їхню ціну несе рядок образу вище), а шлях запису — відкриття сторінки, якорі, виміри — ляже з циклом на WUT | 2 464 Б — TU з обгортками всього API, `-Os -mthumb -fstack-protector-strong` (Arm GNU 13.2.Rel1, 2026-11-25); той самий TU на коді до CRC заголовка й повернення до голови — 2 134 Б, а не опубліковані перед тим 2 017 Б: метод того виміру не записано | 0 — стан `LogJ` тримає викликач |

> ⚠️ **Запас Flash на 2026-12-25** (прогін CI на 7acc15005, стеля образу 212 992 Б): образ радіо — 211 604 Б, запас 1 388 Б (найтісніший); логер — 211 476 Б, запас 1 516 Б; гейтований — 211 180 Б; самотест — 209 012 Б. ⊕ Того ж дня два ліки (кадр із битим CRC, dw Flash-KV, що не стирається) додали радіо 168 Б, логеру 144 Б (Arm GNU 13.2.Rel1, локально, той самий прогін до й після), тож у CI запас радіо — близько 1 220 Б. Прочитання машини: наступний помітний приріст коду Солдата спершу мусить звільнити місце. З фліпом циклу mruby йде з образу, що їде на дерево, але стендовий `soldier_lora_e5_bench` його лишає — і запас там той самий.

> mruby ≈ 46% від 256 KB Flash — інherentна ціна за **OTA-оновлюваний bio-contract** (байткод OTA'ється без reflash). Тримати в бюджеті при HAL-інтеграції. ⊕ 2026-11-29 — у злінкованому образі частка більша: за картою лінку образу логера (Arm GNU 13.2.Rel1, локально) рядки `libmruby.a` — ≈ 146 КБ адресним розбором (≈ 148 КБ грубою сумою рядків) і ще ≈ 11 КБ бібліотек, які тягне лише VM, тобто близько 70–75 % образу в 207 256 Б; «46 %» вище — архів ядра проти всієї Flash, інший знаменник. Наслідок: з VM радіо (10 000 Б) не стає в один образ поруч із журналом і датчиком, а без VM такий образ — у межах ≈ 49–71 КБ (оцінка з карт, не збірка). Чи вузол із радіо несе VM — не вирішено й не подано: [`00_07`](00_07_Action_Plan_Tracker) FW.70. TinyML-модель (baseline 972 B) з HW.30 в образ Солдата не лягає — актив без call-site ([`00_07` — FW.4](00_07_Action_Plan_Tracker), архів).

**mruby build-інваріанти** (verified проти `doc/mruby4.0.md`; джерело — `build_config.rb`):
- **double, не float32:** НЕ ставимо `MRB_USE_FLOAT32` (флаг перейменовано з `MRB_USE_FLOAT` у mruby ≥3.0 — [`00_07` — FW.19](00_07_Action_Plan_Tracker)) → `mrb_float` = double, потрібно для DCI numeric parity ([`03_04 §5`](03_04_mruby_Lorenz_Attractor)).
- **NO_BOXING — ЯВНИЙ пін (2026-06-11):** `MRB_NO_BOXING` у `SILKEN_MIN_GEMS` — бо **дефолт mruby 4.0 = `MRB_WORD_BOXING`** (mrbconf.h), а не no-boxing. На 64-bit host word-boxing тримає double інлайн (виглядає чисто), на 32-bit WLE5 кожен Lorenz-double йде в heap RFloat'ом — фіт-гейт §12.7 зловив ~20 КБ транзієнту на один `calculate_state`. Відтепер фіт-гейт і є CI-enforcement цього піна (word-boxing на 32-bit одразу рве heap-бюджет). TU, що інклудять mruby-хедери, дзеркалять defines (`MRB_DEFS` у `qemu_parity.sh`, `run_bytecode_vm.sh`).
- **MCU-профіль:** `MRB_CONSTRAINED_BASELINE_PROFILE` (рідний upstream-профіль: heap-сторінки 256 об'єктів замість 1024, без method-cache, малий khash) — з дефолтними сторінками `mrb_open()` не вліз би у 64 КБ SRAM.
- **minimal gembox:** core + лише `mruby-compar-ext` (для `clamp`); core дає `abs`/`round`/`times`. `default-no-stdio` (~254 KB) не влазить у Flash.

**HAL compile-lane (`-DSILKEN_WITH_HAL=ON`, 2026-06-11):** WL-HAL завендорено pinned submodules (`stm32wlxx-hal-driver` v1.6.0 + `cmsis-device-wl` v1.4.0 — консистентна пара за актуальним STM32CubeWL), і CI компілює **обидва** `main.c` (ARM soft-float) проти справжнього HAL. Анатомія: `firmware/hal_glue/` — owned CubeMX-замінники (`main.h`, `stm32wlxx_hal_conf.h` з рівно нашим периферійним набором; `radio.h` тепер вендорний Semtech `extern/subghz-phy/radio_driver` — owned-stub видалено Шляхом A, §12.5) + wrapper-TU (`{soldier,queen}_hal_check.c` `#include`'ять main.c дослівно і докладають порожні MX-заглушки в той самий TU — main.c-фрагменти незаймані, merge-модель CubeMX збережена). Перший прогін зловив: `__HAL_RCC_CRYP_*` (F4-стиль) не існує на WL → `__HAL_RCC_AES_*` (Soldier STOP2-цикл + Queen `Restore_ECB_Mode`).

**Scope-межа (залишок 👤):** повний `.elf` потребує те, чого не можна вигадати без board-freeze: `.ioc` → тіла `MX_*`/`SystemClock_Config` (пін-мапа, клок-дерево, ADC-канали, LSE — [`00_07` — FW.49/FW.50](00_07_Action_Plan_Tracker)) + компіляція SubGHz_Phy `radio.c` middleware (`radio_conf.h` з .ioc; сам submodule + `RadioEvents_t`-реєстрація обабіч уже ✅ — Шлях A 2026-07-04, §12.5; латентний `Radio.Init(NULL)` Queen-RX баг закрито тоді ж) + startup/ld → link → `check_ram_budget.sh` дає істинний повний [`00_07` — FW.26](00_07_Action_Plan_Tracker) розмір.

### 12.5 Vendor / dependency pin-policy (FW.47)

**Дім pin-політики зовнішніх залежностей.** FW.46 завендорив CMSIS-DSP/CMSIS_6/mruby/monocypher + (2026-06-11) `stm32wlxx-hal-driver` v1.6.0 / `cmsis-device-wl` v1.4.0 як pinned submodules (§12.4); FW.47 — аудит решти vendor-поверхні + єдина політика, щоб «assumed / вставлене вручну» не протікало в білд.

**Конвенція:** кожна firmware-native залежність → **pinned git-submodule `firmware/extern/<dep>` на release-tag** (як §12.4). CubeMX-glue (`*_hal_msp.c`, `main.h`/`radio.h`-config) лишається owned in-repo — submodule тягне лише upstream-драйвери.

| Залежність | Роль | Статус | Pin-план |
|---|---|---|---|
| CMSIS-DSP · CMSIS_6 · mruby | logmel FFT · Core · bio-contract VM | ✅ завендорено (§12.4) | submodule@tag |
| Monocypher | [L1 QATT] software-Ed25519 — підпис CoAP-батчів Queen ([`03_05 §2.2`](03_05_Hardware_Symmetric_Crypto_and_Security)) · [FW.23] перевірка печатки OTA на Солдаті (`common/ota_seal.h`, [`03_06 §4`](03_06_Factory_Flashing_and_Key_Provisioning); з 2026-10-06) | ✅ завендорено (2026-06-07) | `extern/monocypher`@4.0.3 (+ optional `monocypher-ed25519` — стандартний SHA-512 EdDSA, parity з ruby `ed25519` gem host-tested) |
| OpenSSL | host-тест crypto (AES/HKDF/HMAC) | system host-dep; НЕ target | host-build, не вендориться |
| ~~mbedTLS~~ | target HMAC-SHA256 | ✅ **не потрібен** — FW.30 cold-start seed-HMAC закрито pure-C `silken_sha256.h` (byte-parity vs OpenSSL, KAT FIPS/RFC 4231); печатка OTA (FW.23) з 2026-10-06 — Ed25519 через Monocypher ↑, тож HMAC їй більше не потрібен | own-code `firmware/common/silken_sha256.h` |
| STM32 HAL + CMSIS-Device-WL | HAL · SUBGHZ/SX1262-периферія · CRYP | ✅ завендорено (2026-06-11, §12.4 — CI компілює обидва `main.c` під `-DSILKEN_WITH_HAL=ON`); host = `hal_mock.h` | `extern/stm32wlxx-hal-driver`@v1.6.0 + `extern/cmsis-device-wl`@v1.4.0 — пара ОДНОГО релізу STM32CubeWL, бампається лише разом (перевірка — скіл `dependency-update`, рядок firmware C) |
| **SubGHz_Phy (Radio_s middleware)** | `Radio.Init/Rx/Send` + `RadioEvents_t` (radio.c/radio_driver.c/radio_fw.c) — те, що кличуть обидва `main.c` | ✅ завендорено (2026-07-04, Шлях A: `RadioEvents_t` зареєстровано в обох `main.c`, owned-stub видалено; `radio.c` не компілюється до `radio_conf.h` з .ioc [⊕ 2026-11-29: для mini — компілюється й лінкується образом `soldier_lora_e5_radio`, §12.4; для плати вузла — як було]). Шлях B — переписати `main.c` на прямий `HAL_SUBGHZ_*` — відкинуто: він викинув би errata-обходи STM32WL, які живуть у `radio.c` і `radio_driver.c` (Inverted IQ, 500 кГц, implicit-header timeout, RFO-HP mismatch), а не в `radio_fw.c` | `extern/subghz-phy`@v1.5.0 (`stm32-mw-subghz-phy`, BSD-3-Clause ST + Clear BSD Semtech; SHA `7dc059f3` = трійка з HAL v1.6.0+CMSIS v1.4.0). Click-through **SLA0044** пакета STM32CubeWL покриває KMS · Secure Engine · Sigfox і `Projects/` (BSD-3 там лише basic Examples), а НЕ SubGHz_Phy/LoRaWAN — джерело: `LICENSE.md` STM32CubeWL; ⚠️ тож `radio_conf.h` для board-freeze роби з `Conf/radio_conf_template.h` цього submodule, а не копією з `Projects/` |
| **LoRaMac-node (LoRaWAN MAC)** | ARCH.34 Helium SOS: OTAA + DevNonce + EU868 — те, що кличе adapter `Helium_Mac_SendSos` (owned-обв'язка ✅ у `queen/main.c`+`helium_sos.h`) |  ✅ завендорено 2026-07-05, форк-пін (⚠️ `subghz-phy/lorawan/` то LBM radio-шар SWL2001, НЕ MAC — окремий submodule). ⚠️ Upstream-статус: Semtech перевів LoRaMac-node у **maintenance mode** (critical-fixes-only; нові фічі → LBM) — для SOS-профілю Class-A/1.0.4 прийнятно: замерзлий стабільний стек, наш UB-фікс = critical-клас (PR [#1648](https://github.com/Lora-net/LoRaMac-node/pull/1648)); LBM-міграція = лише якщо ARCH.34 виросте за SOS (міст уже vendored — subghz-phy/lorawan/) | `extern/stm32-mw-lorawan` @ **наш форк `Alexey-Lukin/...` tag `v2.6.2-silken.1`** (= upstream v2.6.2 + SF11/12 UB-фікс; тег = SSOT-пін, SHA не цитуємо — дрейфить; BSD-3; той самий Radio_s API; `Conf/*_template.h` → owned-glue) |
| CMSIS-NN | TinyML `Run_Inference` (опц. ARM-прискорення) | ✅ baseline = pure-C forward pass (FW.4, нуль нового vendoring); з HW.30 модель — актив без call-site на Солдаті, тож і прискорювачу нема споживача | `extern/CMSIS-NN`@tag — ЛИШЕ якщо більша модель захоче ARM-kernels ([`00_07` — FW.4](00_07_Action_Plan_Tracker)) |

> **SX1262 — два шари, не плутати:** низькорівнева HAL SUBGHZ-периферія (`HAL_SUBGHZ_*`, `SUBGHZ_HandleTypeDef`) живе у HAL-submodule ✅; але `Radio_s` API (`Radio.Init/Rx/Send`), який реально кличуть `main.c`, — це окремий **SubGHz_Phy middleware** (`radio.c` кличе `HAL_SUBGHZ_*` під собою): НЕ частина HAL-піна, а окрема залежність — власний submodule `extern/subghz-phy` (↑ таблиця). Chip-драйвер `sx126x.c` у дереві Є, але лише всередині LBM-шару `extern/subghz-phy/lorawan/radio_drivers/sx126x_driver/` (SWL2001, адаптований під WL5 HAL — не наш `Radio_s`-шлях): наш шлях іде через `radio_driver/`. Вендоринг = Шлях A (↑ таблиця).

**Toolchain (окрема вісь):** ARM GCC + newlib у CI = apt (unpinned); bytecode-детермінізм рідить на pinned mruby submodule, не на toolchain. Pin через ARM-tarball (як локально) — far-future build-attestation ([`00_07` — FW.46](00_07_Action_Plan_Tracker)).

**Contracts (Solidity):** OZ + forge-std → npm + committed `package-lock.json`; CI = `npm ci` (пінить точно, не SemVer-range) → відтворювано. Лишаємо npm — міграція на `forge install`-submodules нічого не дає для reproducibility (FW.47-рішення). Backend/frontend — bundler (`Gemfile.lock`) + importmap, lockfile-managed.

**Python scientific envs (conda):** `tools/in_silico` (`silken_md`: numpy/scipy; хімстек OpenMM/RDKit/OpenFF/PySCF знято Б1 — [`00_07`](00_07_Action_Plan_Tracker) DOC-T.131) і `tools/ml` (`silken_ml`: librosa/scikit-learn). `environment.yml` — human-editable джерело, але `>=`-діапазони → fresh-solve бере найновіший сумісний білд → числа TRL-доказового пайплайну можуть тихо зсунутися між прогонами. **`in_silico` запінено** committed `conda-lock.yml` (точні версії+хеші, `linux-64`+`osx-arm64`); CI ставить env з lock, окремий job `lock_sync` гейтить lock↔`environment.yml` (`conda-lock --check-input-hash`). **`ml` свідомо НЕ пінимо** — його gate само-перевірний (librosa ≡ stdlib parity 1e-6 + `emit_c --check`), version-drift ловиться парністю → lock дав би менше за вартість підтримки. Регенерація — `tools/in_silico/README.md`.

### 12.6 Static-analysis gate — cppcheck (the "ruff/rubocop for C")

**Дім cppcheck-гейту owned firmware C** (`soldier` + `queen` + `common` + `sim` — FW.55 bare-metal-нога, §12.7; vendored `extern/` + `.toolchain/` виключені). Аналог `lint` (RuboCop) / `python_lint` (ruff) — job `firmware_lint` у `.github/workflows/ci.yml`. cppcheck парсить джерела напряму (без крос-компіляції/HAL-хедерів) → ловить null-deref, buffer-overrun, uninit-read, знакові/цілочисельні сюрпризи й мертві умови ще до bench.

**Єдиний вхід (DRY):** `firmware/scripts/cppcheck.sh` — той самий скрипт ганяють CI і розробник локально (`--deep` = `+ --inconclusive`; `--misra` = MISRA C:2012 advisory, non-gating, лише де є `misra.py`-addon — apt-build, не conda-forge).

**Конфіг:**
- **Кастомна Cortex-M4 платформа** `firmware/.cppcheck/stm32wle5.xml`: `char` **unsigned** (Arm EABI; `unix32` хибно дав би signed) → знак-залежні перевірки коректні; ILP32-розміри (long/pointer/wchar_t = 4).
- **Gating-набір** `warning,performance,portability,style` на `--check-level=exhaustive`. cppcheck пінить ubuntu-24.04 (apt); локально — `conda create -n silken_lint -c conda-forge cppcheck`.

**Suppressions — задокументовані false-positives нашої архітектури, не сховані баги:**
- **Project-wide** (у runner): `missingInclude`/`missingIncludeSystem` (HAL/CMSIS/mruby-хедери лише в ARM-контексті); `staticFunction` (firmware = один TU `main.c`, host-тести компілюють **витягнуту** логіку → linkage-поради = шум; справжні мертві функції ловить рев'ю + ARM `-Wunused`).
- **Inline** `// cppcheck-suppress` з причиною на місці: radio `OnRxDone` (= Semtech `RadioEvents_t.RxDone`, ABI-фіксована сигнатура) і HAL weak-symbol callback'и (`HAL_UART_RxCpltCallback` Королеви: `const`/перейменування зламали б перекриття слабкого символа).

**Scope:** `firmware/test/` **свідомо виключено** (host-scaffolding — знахідки = const-шум на тест-локалах + навмисні boundary/clamp/overflow-патерни, 0 реальних багів, дослідження 2026-06-07). MISRA C:2012 доступна як advisory (`--misra`, apt `misra.py`-addon, non-gating); ескалація до gating — optional far-future. Контекст — [`00_07` — FW.48](00_07_Action_Plan_Tracker).

### 12.7 QEMU-M4 bit-parity lane — ISA-емуляція замість bench (FW.55)

**Що це:** committed-байткод `lorenz_bytecode.h` виконується реальним **Cortex-M4 код-шляхом** (minimal-gembox `libmruby.a` із `SILKEN_ARM_BUILD`, software-double `__aeabi_d*` — той самий машинний код, що піде на STM32WLE5 — вузловий `CC` і стендовий `JC` мають одне ядро) на `qemu-system-arm -M mps2-an386`, і дамп порівнюється **byte-exact** із host-голденом. Закриває FW.7/FW.19 residual «ARM↔x86 Float drift» до тонкого silicon-confirm (один прогін selftest на платі).

**Чому бітова рівність — правильний гейт:** Lorenz = лише `+−×÷` (correctly-rounded за IEEE 754), VM виконує той самий байткод у тому ж порядку, double на M4 (WLE5 без FPU — ABI-інваріант §12.4) — детермінований software-шлях `__aeabi_d*`. Розбіжність = справжня знахідка, не шум. Кейси **зчеплені** (вихід N → вхід N+1, RTC-continuation патерн) — одиничний ULP-дрейф ампліфікується хаосом і не сховається.

**Анатомія (One-Home):**
- `firmware/sim/parity_core.h` — спільний runner (host і ARM компілюють той самий код); краєві піни (temp/acoustic/delta_t/vcap) + LCG-розгортка.
- `firmware/sim/host_main.c` — host-голден; `firmware/sim/qemu_m4/{main,startup,syscalls}.c` + `mps2_an386.ld` — bare-metal нога (CMSDK UART0 → stdout, semihosting-вихід; карта пам'яті СИМУЛЯТОРА, не Солдата).
- `firmware/sim/wle5_bench/{main,startup,syscalls}.c` + `stm32wle5.ld` — **кремнієва нога** (silicon-confirm, RUNBOOK 2.3): той самий `parity_core.h` + той самий `libmruby.a` на РЕАЛЬНІЙ карті WLE5 (FLASH 256K @ 0x0800_0000 / SRAM 64K, .data копіюється startup'ом; LPUART1 PA2 AF8 → J1-13 LoRa-E5 mini → FT232RL (на NUCLEO-WL55JC — ST-LINK VCP), голий RM0461 без HAL — дамп не чекає CubeMX-vendoring). Раунди стрімляться нескінченно (`PARITY-BEGIN`→кейси→`PARITY-COMPLETE`→фіт-звіт) — знімач дампу не грає в «хто перший: reset чи порт».
- `firmware/sim/stack_paint.h` — спільний paint/scan стек-вотермарки всіх ARM-ніг.
- `firmware/scripts/qemu_parity.sh` — єдиний вхід (DRY, патерн `cppcheck.sh`): локально без qemu → host+ARM+wle5-build і чесний skip; CI з `REQUIRE_QEMU=1` — відсутній qemu = fail.
- `firmware/scripts/bench/05_parity_dump.py` — bench-день: дамп із плати через FT232RL ↔ host-голден, вердикт byte-exact (`--plan` дає кроки).
- CI: крок `[FW.55]` у job `firmware_arm_build` (`ci.yml`) — реюзає вже зібрані mruby-ліби.

**Фіт-гейт 64КБ (pre-flight кремнієвої ноги):** QEMU-mruby-нога друкує heap/stack high-water прогону (`PARITY-HEAP`/`PARITY-STACK`) + розклад фаз (`PARITY-MEM` open/irep/cases, чисті mruby-запити через лічильний allocf) + сирий SBRK-трас, а `qemu_parity.sh` гейтить high-water проти бюджету wle5-карти — 64КБ мінус static RAM реального `parity_wle5.elf` мінус стек-резерв (One-Home числа резерву — `stm32wle5.ld`). Ноги лінкують **newlib-nano** (CubeMX-дефолт майбутнього Солдата — повний newlib-dlmalloc давав +24КБ нерепрезентативного sbrk-роздуву). Числа переносяться на кремній чесно: той самий `libmruby.a`/libc ⇒ ідентична послідовність malloc'ів. «mruby-прогін не влазить у Солдата» — знахідка CI, не bench-дня: перший же тиждень гейта зловив **чотири** девайс-знахідки (арена-дисципліна, MCU-профіль, nano-libc, WORD_BOXING-дефолт 4.0 — хронологія в [`00_07` — FW.55](00_07_Action_Plan_Tracker)).

**Друга нога — log-mel DSP ([FW.4], 2026-06-10):** та сама машина, той самий
метод, інший вантаж: `Compute_LogMel` (`silken_common`, `LOGMEL_USE_CMSIS` —
справжній `arm_rfft_fast_f32` код-шлях, soft-float ABI WLE5) ганяє golden-вектори
спільним ядром `firmware/sim/logmel_parity_core.h` (One-Home з host-ctest
`test_logmel_cmsis`). Гейт тут — **толеранс проти double-оракула** (1e-3, не
byte-exact: float32 ≠ binary64) + **stack high-water**: вікно під SP фарбується,
після чистих викликів (вхід/вихід static) сканується;
перевищення бюджету-tripwire = fail. Вхід — `firmware/scripts/qemu_logmel.sh`
(локально без qemu → cross-build і чесний skip; CI `REQUIRE_QEMU=1`, крок
`[FW.4]` у `firmware_arm_build` — реюзає `firmware/build` з кроку FW.46).
Latency QEMU **не** міряє (не цикло-точний) — то клас C.

**Межі чесності:** QEMU виконує ISA, а не кремній — він **не** відповідає за периферію (RTC/AES/SUBGHZ), споживання чи таймінги. Це шар B класифікації симуляції ([`00_03 §3`](00_03_TRL_Matrix_HIL_and_Beyond)); кремнієвий клас C живе у bench-runbook. Статус — [`00_07` — FW.55](00_07_Action_Plan_Tracker).

### 12.8 Віртуальна плата mini — зібраний образ проти довідника (FW.70)

`tools/firmware/virtual_board/run.py --build firmware/build` запускає ті самі `.elf`, що підуть у чип, на моделі STM32WLE5 (ядро Thumb-2 і периферія наших образів) і дає вирок кодом виходу; у CI — крок після HAL-лейну `firmware_arm_build`. ⛔ Кремнію не атестує ([`00_03 §3.5`](00_03_TRL_Matrix_HIL_and_Beyond), клас B′): зелене не скасовує жодного кроку RUNBOOK. Сцени, межі моделі, рецепт нової сцени й **репетиція дня плати** (той самий порт для справжніх bench-скриптів, лише віртуальний) — [README](../tools/firmware/virtual_board/README.md).

**Навіщо поруч із host-тестами й QEMU:** host-мок відповідає так, як чекає викликач, а QEMU-лейн не має периферії WL; помилку «наш код проти вимоги довідника» до плати не бачив ніхто. За перший день (2026-12-24) плата знайшла чотири хиби порядку байтів AES ([`03_05 §2.1`](03_05_Hardware_Symmetric_Crypto_and_Security)) і чотири пастки пілота (§12.4 ⊕ 2026-12-24). **Ціна:** ≈ 4 тисячі рядків C, які живуть із периферією наших образів: нова периферія в `main.c` — новий блок моделі, інакше сцена скаже «звернення, якого модель не знає».

---

## 📈 13. EMA (Exponential Moving Average) на Soldier — FW.21 🤖

> **Cross-ref:** [`00_07` — FW.21](00_07_Action_Plan_Tracker) — ✅ реалізовано: фільтр живе в `firmware/common/ema_filter.h` (One-Home: його кличуть `firmware/soldier/main.c` і host-тести `firmware/test/test_soldier_logic.c`, а теплу гілку дзеркалить сервер — `Telemetry::EmaRecurrence`, §13.6)

### 13.1 Мета та контекст

**Проблема:** Сигнали `delta_t` та `vcap` мають значний шум при вимірюванні:
- `delta_t` (проміжок між пробудженнями): ±8% через RTC jitter, кварцевий drift та нерегулярні прокидання
- `vcap` (мВ VDDA, §1.4): ±2–5% через 12-bit ADC noise

Без фільтрації шум `delta_t` ішов би прямо в `growth_points` (`m(delta_t)`, E.63); у Лоренц ні `delta_t`, ні `vcap` не входять (§13.6).

**Рішення:** Lightweight EMA (Exponential Moving Average) — **O(1) пам'ять, O(1) обчислення**, ідеально для STM32 embedded.

⛔ **Kalman над `delta_t` не будуємо — ⚖️ founder 2026-10-25 ([`00_07`](00_07_Action_Plan_Tracker) HW.54 Р6):** точніший фільтр робив би кращим свідка росту з величини, яка свідком не є — `delta_t` міряє стан комірки ([`01_03 §4`](01_03_Node_Rulings)). EMA лишається входом формули балів, доки та живе.

### 13.2 Математика EMA

```
EMA_t = α × x_t + (1−α) × EMA_{t-1}

Де:
  x_t     = поточне вимірювання (delta_t або vcap)
  EMA_{t-1} = попереднє значення EMA (зберігається між wakeup циклами)
  α       = 0.2 (smoothing factor — 0.1=сильне згладжування, 0.5=менше)
```

**Ефективна "пам'ять" EMA:** `N_eff = 2/α − 1 = 2/0.2 − 1 = 9` точок. Тобто EMA "пам'ятає" останні ~9 TX-циклів (при 1 пакеті/год ≈ 9 годин).

**Шумова характеристика:** при α=0.2 та вхідному noise σ_x:
- σ_EMA = σ_x × √(α / (2−α)) = σ_x × √(0.2/1.8) ≈ **0.33 × σ_x** (зменшення шуму в 3×)
- Для delta_t: ±8% → ±2.7%; для vcap: ±5% → ±1.7%

### 13.3 Persistence — RTC Backup Registers DR10 + DR12 (packed)

> **🔄 Дизайн уточнено під час імплементації (FW.21 fallback):** STM32WLE5 має лише 20 RTC backup регістрів (DR0..DR19). Оригінальна специфікація (DR24-DR26) фізично неможлива. Перша ітерація FW.21 звільнила 6 регістрів через `MESH_DID_CACHE_SIZE` 8→2 (DR8..DR9 mesh, DR10..DR12 EMA). Подальший аналіз показав: `vcap_x10` має максимум **3900 × 10 = 39 000 ≤ 2¹⁶** (`Adc_Vdda_Mv` віддає не більше 3900 мВ, §1.4) і вкладається в **16 біт**, тому ми пакуємо його в low 16 біт DR12, звільняючи DR11 під 3-й mesh-слот. Поточна розкладка:
>
> | DR | Власник |
> |----|---------|
> | DR8, DR9, **DR11** | `recent_mesh_dids[3]` (3 слоти, fallback від 8→3) |
> | DR10 | `delta_t_x100` (full uint32) |
> | **DR12** | `[valid:8 \| count:8 \| vcap_x10:16]` (packed) |
>
> (DR15..DR19 пізніше зайнято FW.2 Frame Counter / Lorenz-станом — канонічна розкладка §2; DR13/DR14, що тримали TinyML-пороги до HW.30, і DR16 CCM-збірки з 2026-10-13 зарезервовано FW.54, у CCM-збірці без власника — DR17/DR18; DR7, звільнений FW.54, з 2026-10-11 — маркер пробудження Standby.)

**Trade-off ping-pong (8 → 3 слоти, FW.21 fallback):**
- 2 слотів достатньо для immediate echo A→B→A; **3 слоти додатково покривають короткі кільця A→B→C→A** (B та C ще в кеші коли пакет повертається).
- Глибші ring-и (4+ унікальних реле) захищаються через TTL (DEFAULT_TTL=3, PANIC_TTL=5).
- При 100 деревах у кластері частота 4-relay колізій вкрай низька (TTL=3 уже обмежує глибину); ризик прийнятний.

**Розкладка DR10 + DR12** (поля `SilkenEma`, `firmware/common/ema_filter.h`):
| RTC Reg | Поле | Тип | Призначення |
|---------|------|-----|-------------|
| DR10 | `delta_t_x100` | uint32 | EMA delta_t × 100 (fixed-point 0.01 с, full 32 bits) |
| DR12 [31:24] | `valid` | uint8 | Magic `0x45` ('E') — маркер ініціалізованого фільтра |
| DR12 [23:16] | `count` | uint8 | Saturating counter @ 255 (warmup після ≥ `EMA_WARMUP_CYCLES`) |
| DR12 [15:0] | `vcap_x10` | uint16 | EMA vcap × 10 (fixed-point 0.1 мВ; max 39000 ≤ 2¹⁶ — `Adc_Vdda_Mv` віддає не більше 3900 мВ, §1.4) |

**Cross-VBAT поведінка:** при втраті живлення RTC backup domain очищається → `valid != 0x45` на boot → cold-start → 3 цикли warmup перед `EMA_Is_Warmed_Up`. Споживач ([E.63] метаболізм: `delta_t`→`growth_points`) у ці 3 цикли дістає **дві РІЗНІ відповіді на дві різні відсутності**: `delta_t` = `DELTA_T_UNKNOWN_S` (сентинел `0` → GP=0), `vcap` = nominal 3300 мВ. Після прогріву — з EMA: **передавання у mruby `calculate_state()` wired** (FW.49-S1: `delta_t_for_lorenz` = `EMA_Get_DeltaT_Sec` при `EMA_Is_Warmed_Up`, крізь селектор `Silken_Wake_Lorenz_Delta_T`). 🔴 **Асиметрія навмисна й несуча:** метаболізм не виміряно взагалі, тож будь-яке число тут = вигаданий GP (`BASELINE_DELTA_T_S` давав рівно `GP_HOMEO_MAX` — максимум балів за відмову міряти, [ARCH.102](00_07_Action_Plan_Tracker)); шину живлення натомість тримає LDO 3.3 В, тож 3300 — не здогад, а специфікація; на прямій шині елемента — вже ні (⚖️ Б3 «тракт», [`01_03 §4`](01_03_Node_Rulings)). silicon-residual: на незатактованому календарі застигла мітка RTC дає `delta_t` = 0, тобто сентинел, кожен цикл (FW.49 bench; механізм — [`03_04 §4.3`](03_04_mruby_Lorenz_Attractor)). `SilkenNet::Attractor` backend-mirror вже E.63-compliant (β фіксований, метаболізм → `growth_points`).

### 13.4 Firmware — реалізація

Один дім фільтра — `firmware/common/ema_filter.h`: стан `SilkenEma` (`delta_t_x100` · `vcap_x10` · `valid` · `count`), `EMA_Update` (холодна гілка — EMA = зразок; тепла — `(2·x + 8·EMA) / 10` у цілих ×100 / ×10), `EMA_Feed` (сентинел «не виміряно» у фільтр не йде, [ARCH.102](00_07_Action_Plan_Tracker)), гетери, `EMA_Is_Warmed_Up` і слово DR12 (`EMA_Pack_Dr12` / `EMA_Restore`; без маркера — холодний стан). ⛔ **Коду фільтра в каноні не тримаємо:** копія не компілюється й розходиться з прошивкою мовчки (виміряно 2026-11-03: копія фази SENSE не мала гарда сентинела ARCH.102, а BOOT стояв не на своєму місці в порядку відновлення; той самий клас для host-тестів — гоча `firmware` #19). Читай заголовок.

`firmware/soldier/main.c` тримає лише стан `soldier_ema` і три точки його життя: **BOOT** (Фаза 0) — `EMA_Restore` з DR10/DR12 одразу після відновлення mesh-кешу (⚠️ DR11 належить `recent_mesh_dids[2]`, §2); **SENSE** (Фаза 1) — `EMA_Feed(&soldier_ema, delta_t_seconds, vcap_voltage, DELTA_T_UNKNOWN_S)` після зчитування `vcap_voltage`; **SAVE** (Фаза 5, перед сном) — DR10 і `EMA_Pack_Dr12` одразу після збереження mesh-кешу. Усі три точки, вибір входу балів і байти, що йдуть на дріт, тримають дослівні піни цілі `soldier`.

> Згладжені значення їдуть у контракт: прогрітий фільтр віддає `EMA_Get_DeltaT_Sec` крізь селектор `Silken_Wake_Lorenz_Delta_T` (`firmware/common/wall_time.h`; до прогріву — сентинел), і в CCM-кадрі це те саме число, що в байтах EMA (§13.3; E.63 — вхід GP).

### 13.5 RAM Footprint

| Компонент | RAM | Коментар |
|-----------|-----|---------|
| Стан `soldier_ema` (`SilkenEma`) | **12 байтів** SRAM (2 × uint32 + 2 × uint8 + 2 байти вирівнювання структури — `arm-none-eabi-nm` на образі mini) | Статичний, BSS |
| 2 RTC регістри (DR10, DR12) | 8 байтів у RTC backup domain (≠ SRAM; DR11 — mesh, §2) | Survives STOP2 + VBAT (поки RTC живиться) |
| Локальні в `EMA_Update` | ~16 байтів стек | Звільняються після виклику |
| CPU code | ~250 байтів Flash | inline-функції `ema_filter.h` + load/save у `main.c` |
| **Net SRAM impact** | **12 байтів** | 0.018% від 64KB SRAM |

### 13.6 Вплив на Backend

**TelemetryLog:** поле `metabolism_s` (`delta_t`) лишається **raw** значенням (не EMA); EMA CCM-кадр несе окремим полем `ema_delta_t_s` (абзац нижче). Пара дає backend:
- реальний raw `delta_t` для діагностики й частки Σ SEC.42 (б);
- звірку EMA кадру з потоком сирих — друга вісь SEC.42 (б): `Telemetry::EmaRecurrence` дзеркалить теплу гілку `EMA_Update` і судить пари кадрів дерева із суміжним FC; спостереження без алерту й грошової дії (⊕ SEC.42 у [`03_05 §2.4`](03_05_Hardware_Symmetric_Crypto_and_Security)), механізм і стеля — картка `TelemetryUnpackerService` у [`04_02`](04_02_Business_Logic_and_Services).

**Dual Computation Integrity (метаболічний канал):** [E.63] FW.5 B+ β-пертурбацію **реверсовано** — raw `delta_t` більше не входить у Z. Wire несе **raw** `delta_t` (діагностика + server-side EMA), а `growth_points` пакуються з **EMA-згладженого**. **✅ Розрив закрито wire-rev2.1 (30B CCM, founder 2026-07-03, E.63 гейт (г)):** wire ДОДАТКОВО несе `ema_delta_t_s` (bytes 20..21) за контрактом **«wire = вхід GP»** — Soldier сатурує EMA до wire-u16 ПЕРЕД викликом mruby (Фаза 3, до гілкування — VM_ERROR-кадр теж несе чесне поточне значення) і пакує ТЕ САМЕ число → backend `Attractor.expected_homeostasis_gp(ema)` перераховує GP **stateless байт-точно**. У CCM-ері перерахунок вирішує бали сам — `ccm_growth_points` (⚖️ «утримання» GP, FW.66 (Б), застосовано 2026-10-11, [`03_04 §7.3`](03_04_mruby_Lorenz_Attractor)): заява пристрою, що розійшлась, лишає кадр без балів і лічиться `silkennet_gp_conformance_mismatch_total`; структурний band-check `check_metabolic_divergence!` лишається для ECB-шляху (ema відсутній, observational). Wire-дім + ухвала — [`03_05 §2.1`](03_05_Hardware_Symmetric_Crypto_and_Security); трекер — [`00_07` — E.63](00_07_Action_Plan_Tracker).

### 13.7 Тести (`firmware/test/test_soldier_logic.c` — секція FW.21)

Host-тести (x86 gcc, без ARM toolchain) судять сам `firmware/common/ema_filter.h`, не його копію:

| # | Тест | Перевірка |
|---|------|----------|
| 1 | `test_ema_cold_start` | Перший виклик: EMA = raw value, valid=MAGIC, count=1, не warmed up |
| 2 | `test_ema_second_cycle_smoothing` | Точна формула α=0.2: 3600→4000 дає EMA=3680, 4500→5000 дає 4600 |
| 3 | `test_ema_convergence` | Після 20 ітерацій з константним input EMA в межах ±1% від input |
| 4 | `test_ema_noise_rejection` | Spike 5× → EMA рухається лише ~1.8× від baseline (3× rejection) |
| 5 | `test_ema_warmup_flag` | count<3 → false; count=3 → true |
| 6 | `test_ema_count_saturates_at_255` | 300 ітерацій → count=255 (no wraparound) |
| 7 | `test_ema_zero_inputs_are_valid` | delta_t=0, vcap=0 не викликає overflow / NaN |
| 8 | `test_ema_no_overflow_at_max_inputs` | delta_t=86400s (24h), vcap=5500mV — fixed-point не переповнюється |
| 9 | `test_ema_rtc_save_load_roundtrip` | Save до DR10-12 → wipe RAM → load назад → значення збігаються |
| 10 | `test_ema_rtc_first_boot_no_magic` | Порожній RTC → load повертає cold state, не warmed up |
| 11 | `test_ema_feed_skips_unmeasured` | Сентинел «не виміряно» стану не змінює — ні холодного, ні теплого (ARCH.102) |
| 12 | `test_ema_golden_wire_sequence` | Golden-послідовність прогрів · сентинел · сатурований сирий — її читає звідси `spec/services/telemetry/ema_recurrence_spec.rb` (паритет із серверним дзеркалом) |
| 13 | `test_ema_warm_step_pins` | Піни теплого кроку ×100 для серверного дзеркала (читає той самий спек), з межею зрізання дроту й стелею 7 діб |

Поруч — mesh-тести під 3 слоти (`test_mesh_3_slots_all_known`, `test_mesh_4th_evicts_oldest`, `test_mesh_pingpong_scenario`).
