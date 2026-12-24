/* USER CODE BEGIN Header */
// SPDX-License-Identifier: AGPL-3.0-or-later
/**
  ******************************************************************************
  * @file           : main.c
  * @brief          : Прошивка вузла Silken Net (Стан Нульового Лагу + DID + Directed Mesh)
  * @processor      : STM32WLE5CC (node board, UFQFPN48; the bench runs the same image on the
  *                  STM32WLE5JC inside LoRa-E5 — same core and radio, pins differ, 03_01 Pinout)
  ******************************************************************************
  */
/* USER CODE END Header */

/* Includes ------------------------------------------------------------------*/
#include "main.h"

/* USER CODE BEGIN Includes */
// Флюси для плавки: Підключаємо віртуальну машину mruby
#include <mruby.h>

// [FW.2] Бенч-атестація CCM-двигуна (POST). Компілюється ЛИШЕ у CCM_SELFTEST-збірці
// (у бойовій прошивці вимкнено). Header-only, сам підтягує lora_ccm.h.
#if defined(CCM_SELFTEST)
#include "../common/ccm_selftest.h"
// [ARCH.42] + POST транзитних шляхів ARCH.42 (ECB LoRa / CBC CoAP):
// симетричний обмін Солдат ↔ Королева збігся б і на хибних байтах, а бекенд
// на OpenSSL — ні (cryp_hal.h).
#include "../common/sym_selftest.h"
volatile int g_ccm_selftest_failed = -1;  // читати через SWD: 0 = PASS (silicon == OpenSSL == backend)
volatile int g_sym_selftest_failed = -1;  // читати через SWD: 0 = PASS (ECB-128 + CBC-256 KAT)
#endif
#include <mruby/irep.h>
#include <mruby/array.h>
#if !FW2_CCM_ENABLED
#include <math.h>     // [FW.6] isfinite() для валідації RTC Lorenz state (лише ECB-збірка)
#endif
// [SEC.11 / FW.30] Pure-C HMAC-SHA256 деривація cold-start
// стану Лоренца — повний parity з backend SeedDerivation (без mbedTLS).
#include "../common/lorenz_seed.h"
#include "../common/ttl_byte.h"   // [FW.18b] бітфілд байта 11: [thr_invalid:5|TTL:3]
#include "did_derive.h"           // [FW.54 Вісь 2] DID = f(UID), recompute на boot
#include "../common/adc_convert.h" // [FW.50] VREFINT-калібровані мВ (One-Home з host-тестами)
// [FW.50] Каліброванку VREFINT на WL знято при Vref+ = 3.3 В: рівність із вендорською
// константою тримає компілятор, бо 3.0 В інших родин занижувало б кожен відлік на ~9 %.
_Static_assert(ADC_VREFINT_CAL_MV == VREFINT_CAL_VREF,
               "[FW.50] ADC_VREFINT_CAL_MV мусить дорівнювати VREFINT_CAL_VREF (stm32wlxx_ll_adc.h)");
_Static_assert(ADC_TEMP_CALC_ERROR_C == LL_ADC_TEMPERATURE_CALC_ERROR,
               "[FW.50] ADC_TEMP_CALC_ERROR_C мусить дорівнювати LL_ADC_TEMPERATURE_CALC_ERROR");
_Static_assert(ADC_TS_CAL1_TEMP_C == TEMPSENSOR_CAL1_TEMP && ADC_TS_CAL2_TEMP_C == TEMPSENSOR_CAL2_TEMP
               && ADC_TS_CAL_VREF_MV == TEMPSENSOR_CAL_VREFANALOG,
               "[Б3] Adc_Temp_C мусить мати точки каліброванки stm32wlxx_ll_adc.h");
#include "../common/wall_time.h"   // [FW.49] wall-clock guards + civil-інверсія (One-Home)
#include "../common/stack_canary.h" // [SEC.21] сів вартової канарки (One-Home з host-тестами)
#include "../common/fw_report.h"    // [SEC.20] wire-звіт contract-стану (байти 12..13 / CCM байт 11)
#include "../common/reset_cause.h"  // [FW.59] причина ребуту: декодер RCC_CSR + рішення «стан під Standby» → diag[7..5] CCM-кадру
#include "../common/soldier_dr0.h"  // розкладка DR0 — один пакувальник на всіх писачів (03_01 §2)
#include "../common/mpu_regions.h"  // [SEC.21] MPU NX-stack/RO-code розкладка (draft)
#include "../common/device_event.h" // [SEC.21] uplink 0x57 device-event (canary-слід → Rails)
#include "../common/tdma_schedule.h" // [ARCH.26 L2] розклад синхронних вікон з маяка (One-Home)
#include "../common/lora_phy.h"      // [FW.61] базлайн модуляції raw-LoRa P2P (One-Home)
#include "../common/cryp_hal.h"      // [FW.2 · ARCH.42] проходи CCM і CBC крізь блок AES — один дім на поле й самотест
#include "../common/cad_sniff.h"     // [ARCH.26 L3] CAD-нюх + PANIC-преамбула (One-Home)
#include "../common/tx_defer.h"      // [FW.10] зимовий кенозис TX: Should_Defer_TX (One-Home)
#include "../common/acoustic_ledger.h" // [ARCH.102] ледж акустики: споживає лише доставлене (One-Home)
#include "../common/ota_seal.h"       // [FW.23] Ed25519-печатка OTA: розбір трейлера + вердикт (One-Home з host-тестами)
#include "../common/ota_rerequest_wire.h" // [FW.27-B · FW.68] зойк 0x55: розкладка й будівники (One-Home з Королевою й host-тестами)

// Підключаємо низькорівневий драйвер радіо (Radio Middleware)
#include "radio.h"
// [FW.61] Шов базлайну модуляції у драйвер (потребує radio.h — тому тут,
// а не поруч із pure-заголовками вище; сам lora_phy.h лишається pure).
#include "../common/lora_phy_apply.h"
// [FW.70 · ARCH.28] NMI на ECC double error внутрішньої Flash + перевірене читання dw
// (HAL-половина; визначає вектор NMI_Handler — тому лише тут, один раз).
#include "../common/flash_eccd.h"
/* USER CODE END Includes */

/* Private typedef -----------------------------------------------------------*/
/* USER CODE BEGIN PTD */
/* USER CODE END PTD */

/* Private define ------------------------------------------------------------*/
#define MRUBY_CONTRACT_FLASH_ADDR 0x0803F000 // Адреса для OTA оновлень
// Версія C-ОБРАЗУ (compile-time; жива лише у CCM mesh_ctrl fw-nibble).
// ⚠️ bytecode-OTA її НЕ міняє — contract-версію на дріт несе fw_contract_report
// (байти 12..13, семантика common/fw_report.h; SEC.20).
#define FIRMWARE_VERSION_ID       0x0001

// [FIX: AUDIT MISRA] Іменовані константи замість магічних чисел
#define OTA_MARKER                0x99       // Маркер OTA-пакета (перший байт)
#define OTA_HEADER_SIZE           5          // [0x99][index:2][total:2]
#define MIN_OTA_PACKET_SIZE       6          // OTA_HEADER_SIZE + 1 байт даних мінімум
// [FW.23] Трейлер печатки OTA (маркер 0x9B, 6 сегментів підпису + версія) — формат і
// константи живуть у ../common/ota_seal_wire.h, перевірка — у ../common/ota_seal.h.
#define OTA_MISMATCH_RESET_THRESHOLD 3       // [FW.53] N поспіль чужих total → відпустити мертву кампанію
// Мітка помилки mruby VM на дроті: [panic:0|status:11=vm_error|growth:00000].
// [FW.29] Було 0xFF — після FW.29-маски (&~0x80) ставало 0x7F =
// status=3 + growth_points 31 → бекенд (×2) карбував 62 бали за КОЖЕН error-пакет.
// 0x60 переживає маску незмінним і чесно каже: довіри нема, емісії нема.
// [SLASH-1] status=3 — це НАШ софт-збій, не tamper: бекенд декодує його як
// vm_error → firmware_fault (ops-тріаж); фізичний tamper — не статус-біти, а з HW.30 каналу
// tamper на Солдаті немає зовсім: PANIC_FLAG без писача, вимикача на платі не закладено (02_01 §6).
#define BIO_STATUS_VM_ERROR       0x60
#define VCAP_LISTEN_THRESHOLD     2800       // Поріг напруги для прослуховування ефіру (мВ)
// [FW.49 S1] delta_t — wall-секунди з RTC-календаря (LSE йде у STOP2);
// заморожений HAL_GetTick міряв лише active-час → m(delta_t) ≈ максимум
// у ВСІХ дерев → over-mint Proof-of-Growth. Guard-пороги дельти:
// [ARCH.102] «Метаболізм не виміряно» — сентинел, дзеркало mruby
// Attractor::DELTA_T_UNKNOWN_S. Нуль секунд між пробудженнями не є виміряним
// проміжком у жодному прочитанні, тож значення вільне. Guard-и wall-time і
// непрогріта EMA віддають САМЕ його: доти вони віддавали baseline 60, який
// mruby мапить у growth_points = МАКСИМУМ (див. bio_contracts/metabolic_core.rb).
#define DELTA_T_UNKNOWN_S         0u
#define DELTA_T_MAX_PLAUSIBLE_S   604800u    // 7 діб: довше = стрибок епохи (перший sync) / wrap
#define LORA_RX_TIMEOUT_MS        500        // Таймаут прийому LoRa (мс)
#define LORA_RX_LOOP_MS           600        // Максимальний час очікування пакета (мс)
#define TX_JITTER_MAX_MS          500        // Максимальна рандомізована затримка TX (мс)
#define PANIC_TTL                 5          // TTL для екстрених пакетів
#define DEFAULT_TTL               TTL_BYTE_ORIGIN  // TTL автора кадру (../common/ttl_byte.h — Королева ним відрізняє кадр із перших рук)
#define PANIC_FLAG_BIT            0x80       // [FW.29] Bit 7 of StatusByte: panic disambiguation

// [SEC.10] Frame Counter anti-replay для panic packets.
// Кенозис лічильника: панічна плоть несе монотонне число у байтах 14..15
// (BE), а Королева бачить його як nonce. Сервер рубає replay унікальним записом у Postgres.
// Сторожовий пес вмирає при cold boot — перший boot після VBAT-loss заново
// сіє лічильник з HRNG (range 0x0001..0xFFFF), щоб після відродження старі
// nonce'и не закрили нову трансляцію.
// Розкладка DR0 — firmware/common/soldier_dr0.h (поля, non-overlap static-assert і
// пакувальник, який кличуть усі писачі DR0 нижче); тут лише логіка навколо полів.
// [SEC.20] Поспіль збоїв контракту (DR0[9:8]) → auto-fallback на embedded baseline: межа й вирок «чи
// винен контракт» — contract_guard.h.
#include "../common/contract_guard.h"
// [SEC.21] DR0[10] = canary_tripped: __stack_chk_fail лишає слід перед
// перевтіленням — переписаний кадр стека то потенційний слід атаки, він
// мусить пережити reset (RAM-слід згорів би разом зі стеком). Гасить його
// wire-винос: три best-effort постріли event-кадру 0x57 (device_event.h),
// після третього Фаза 5 пише DR0[10]=0; доти — sticky, видимий і SWD'ом.
#define PANIC_COUNTER_MAX         0xFFFFu     // Saturating maximum
#define PANIC_COUNTER_PAD_HI      14          // panic_payload[14] = counter MSB
#define PANIC_COUNTER_PAD_LO      15          // panic_payload[15] = counter LSB

// [FW.1 + ARCH.42 Variant B, 2026-05-23] Flash-based LoRa AES-128 key provisioning.
// Per-device unique key derived via HKDF-SHA256 on backend with info
// "silken-aes-128-lora-key" (HardwareKeyService.derive_lora_key). 16 bytes
// (4 × uint32_t). Узгоджено з SE050 Secure Element Slot 0 (AES-128 LoRa вибір,
// не SE-constraint). See docs/03_05 §3.7 (SE), §3.1 + docs/03_06 §2 (HKDF protocol).
//
// Factory Flashing writes lora_key to protected Flash sector 0x0803E000 via SWD
// (STM32CubeProgrammer). Magic marker "KEYL" guards against unprovisioned chips.
#define FLASH_KEY_ADDR            0x0803E000UL  // Protected Flash sector for LoRa AES-128 key
#define FLASH_KEY_WORDS           4             // 4 × uint32_t = 16 bytes = 128 bits (ARCH.42)
#define FLASH_KEY_MAGIC           0x4B45594CUL  // "KEYL" — LoRa key magic (post-ARCH.42; was "SKEY")

// [SEC.11 / FW.30] Flash-based Lorenz K_seed provisioning — per-device secret seed
// for HKDF-derived (x₀,y₀,z₀) cold start. Stored in the same Protected Flash Sector
// right after the AES key: [MAGIC:4][lora_key:16] | [SEED_MAGIC:4][seed[0]:4]...[seed[7]:4]
// = 20 + 36 = 56 bytes total before role byte (post-ARCH.42 layout, was 4+32=36 for AES-256).
// Factory Flashing writes K_seed via HardwareKeyService.provision (HKDF-SHA256).
// See docs/03_06 §3 for full protocol design.
#define FLASH_SEED_ADDR           (FLASH_KEY_ADDR + 20)  // After LoRa key (4 magic + 16 key = 20 bytes)
#define FLASH_SEED_WORDS          8             // 8 × uint32_t = 32 bytes
#define FLASH_SEED_MAGIC          0x4C534544UL  // "LSED" — Lorenz Seed magic marker
// EPOCH_SECONDS видалено [FW.30]: epoch_day тепер рахує
// lorenz_seed.h (SILKEN_EPOCH_SECONDS) — One-Home, без дубля константи.

// ⚖️ [FW.23, founder 2026-10-05/06] ПУБЛІЧНИЙ Ed25519-ключ печатки OTA кластера. Окрема
// Protected Flash сторінка 125 (0x0803E800, одразу після per-device key-сторінки 124),
// бо ключ — per-КЛАСТЕР, тоді як LoRa AES-key — per-DEVICE: заміна стирає СВОЮ сторінку,
// не чіпаючи per-device ключі. Сторінка 125 = канонічний «буфер росту key-блоку»
// (03_01 §2.3). Factory Flashing пише публічний ключ пари, чий seed =
// HKDF-SHA256(master, salt="cluster:<id>", info="silken-ota-ed25519-v1"); приватний
// ключ вузла не покидає бекенд. Доти тут лежав симетричний K_ota (magic "KOTA"), і
// витягнутий вузол підписував контракт для всього кластера; новий magic — версія
// формату: стара прошивка не прочитає ключ як K_ota, нова — K_ota як ключ.
// Якщо magic відсутній — ota_seal_pubkey_valid=0: вузол НЕ застосує жоден OTA (fail-
// safe — без ключа нема як довести походження). НЕ Error_Handler() (телеметрія
// й Lorenz працюють без нього). Канон: docs/03_06 §4.
#define FLASH_OTA_KEY_ADDR        0x0803E800UL  // Сторінка 125 — за per-device key-сторінкою
#define FLASH_OTA_PUBKEY_MAGIC    0x4B505542UL  // "KPUB" — OTA seal public key magic marker

// [FW.2 гейт (в), двоключова модель] Cluster control-plane ключ (KEYB) —
// спільний AES-128 всього кластера для ВСЬОГО, що не є телеметрією/panic:
// downlink-broadcast Королеви (0x99/0x9B/0x9C — один TX на
// всіх → один ключ by construction) + uplink-запити 0x55/0x56 (Королева
// читає їх сама, session-ключів вона не тримає — 03_05 §3.1). Телеметрія й
// panic натомість їдуть CCM'ом на per-device session-ключі (KEYL вище).
// Сторінка 125 = cluster-membership (KPUB+KEYB): переїзд дерева між
// кластерами стирає/пише ЛИШЕ її, per-device identity (стор. 124) живе.
// Зсув +40, не +36: KPUB займає 36 Б, а WL програмує Flash 64-бітними
// doubleword'ами — старт KEYB у другій половині недописаного dw
// спричинив би ECC-fault при фабричному -w32. Деривація —
// HKDF(master, "cluster:<id>", "silken-aes-128-broadcast-key") — дзеркало
// HardwareKeyService.derive_broadcast_key; ротація = re-provision (як
// ключ печатки OTA; FW.17-ратчет цього ключа СВІДОМО не торкається). Канон: 03_05 §2.1
// flip-checklist (в) + §3.1.
#define FLASH_BCAST_KEY_ADDR      (FLASH_OTA_KEY_ADDR + 40)  // після KPUB (36 Б) + dw-паддінг
#define FLASH_BCAST_KEY_WORDS     4             // 4 × uint32_t = 16 bytes = AES-128
#define FLASH_BCAST_KEY_MAGIC     0x4B455942UL  // "KEYB" — cluster broadcast/control key

// [ARCH.27] Node Role Differentiation — плоть і кров mesh-розшарування.
// Один і той самий бінарник прошивки тече венами Солдата та Провідника;
// роль розрізняється єдиним 32-бітним словом у тій самій Protected Flash
// сторінці одразу після K_seed (теж під WRPROT). Magic-слово саме служить
// носієм ролі — без додаткового sentinel-байту. Сторінка не provisioned
// або корумпована → fallback на ROLE_SOLDIER (безпечний дефолт).
//
// Layout (post-ARCH.42 Variant B):
//   [LORA_KEY_MAGIC:4][AES_KEY:16] | [SEED_MAGIC:4][K_SEED:32] | [ROLE_WORD:4]
//   ^FLASH_KEY_ADDR (0x0803E000)     ^FLASH_SEED_ADDR (+20)      ^FLASH_ROLE_ADDR (+56)
// Total: 4 + 16 + 4 + 32 + 4 = 60 bytes (was 4+32+4+32+4 = 76 before ARCH.42).
#define FLASH_ROLE_ADDR           (FLASH_KEY_ADDR + 56)  // After K_seed (20 LoRa key block + 36 seed block = 56 bytes)
#define ROLE_SOLDIER_MAGIC        0x534F4C44UL  // "SOLD" — звичайний Солдат-датчик
#define ROLE_PROVISIONER_MAGIC    0x50524F56UL  // "PROV" — Провідник для CAD relay (ARCH.26)
#define ROLE_SOLDIER              0
#define ROLE_PROVISIONER          1
/* USER CODE BEGIN PD */
/* USER CODE END PD */

/* Private macro -------------------------------------------------------------*/
/* USER CODE BEGIN PM */
/* USER CODE END PM */

/* Private variables ---------------------------------------------------------*/
ADC_HandleTypeDef hadc;
IWDG_HandleTypeDef hiwdg; // Апаратний сторожовий пес
RNG_HandleTypeDef hrng;
RTC_HandleTypeDef hrtc;
SUBGHZ_HandleTypeDef hsubghz;
CRYP_HandleTypeDef hcryp; // Апаратний криптопроцесор AES

/* USER CODE BEGIN PV */

// === 0. КЛЮЧІ ОХОРОНИ (Trading Post) ===
// [FW.1 + ARCH.42 Variant B, 2026-05-23] LoRa AES-128 key — завантажується з
// Protected Flash Sector при boot. Factory Flashing записує per-device ключ
// (HKDF-SHA256 з info "silken-aes-128-lora-key") на адресу FLASH_KEY_ADDR через
// SWD. Формат Flash: [FLASH_KEY_MAGIC:4][key[0]:4]...[key[3]:4] = 20 байт
// (post-ARCH.42; було 36 байт для AES-256).
// Якщо ключ не provisioned — Error_Handler() (пристрій не може працювати без ключа).
// Hardcoded значення нижче — ТІЛЬКИ для ініціалізації змінної до виклику Load_AES_Key().
uint32_t aes_key[4] = {0};   // 16 bytes = AES-128 (ARCH.42 LoRa-вибір; SE = SE050 — 03_05 §3.7)

// [SEC.11 / FW.30] K_seed — per-device Lorenz seed for cold-start derivation.
// Loaded from Protected Flash Sector via Load_Lorenz_Seed().
// Format: HKDF-SHA256(PROVISIONING_MASTER_KEY, salt="silken-lorenz-v1",
//         info="silken-lorenz-seed|<DID>", len=32).
// ⚖️ [FW.66 (Б) · S5] Лише ECB-збірка: CCM-збірка Лоренца не рахує, тож і K_seed не читає —
// секрет, якого образ не потребує, не лежить у його RAM. Блок "LSED" у Flash лишається
// (фабрика пише його до зносу ECB-ланцюга — 00_07 FW.66), CCM-образ його просто не торкається.
#if !FW2_CCM_ENABLED
uint8_t lorenz_seed[32] = {0};
uint8_t lorenz_seed_valid = 0;  // 1 = loaded from Flash, 0 = not provisioned
#endif

// === 1. ОРГАНИ ЧУТТЯ ТА ПАМ'ЯТЬ ===
uint8_t acoustic_events = 0;           // З HW.30 (пʼєзо зрізано) не інкрементується — 0; CCM-байт віддає wire-rev2.2 — реалізація FW.66 (03_05 §2.1)
uint32_t last_wakeup_timestamp = 0;    // Час попереднього пробудження
uint32_t delta_t_seconds = 0;          // Проміжок між пробудженнями, с
uint32_t tree_did = 0;                 // Decentralized Identity (Гаманець Дерева)

// [SEC.10] Лічильник panic-кадрів — пакується у DR0[31:16] поряд з
// acoustic_events у DR0[7:0]; решта бітів DR0 — за картою 03_01 §2, тут не
// дублюється (дубль уже раз протух і заходив на чужий біт). Сторожовий пес
// панічного каналу: інкрементується (saturating) перед кожним
// Trigger_Emergency_LoRa_TX, передається у байтах 14..15 panic_payload (BE),
// сервер рубає replay унікальним записом у Postgres. Cold-boot RTC reset
// → 0 → код Phase 0 пересіє з HRNG (range 0x0001..0xFFFF), щоб не
// зіткнутися з ще-не-протухлими nonce'ами попереднього втілення.
uint16_t panic_frame_counter = 0;

// [ARCH.27] Роль вузла — читається з FLASH_ROLE_ADDR при boot.
// Глобальний прапорець, який ARCH.26 (CAD relay) і FW.20-S2 (mesh time
// authoritativeness) будуть споживати без додаткової логіки тут.
volatile uint8_t g_node_role = ROLE_SOLDIER;  // Безпечний дефолт

// [FW.20-S2] Authoritativeness flag останнього прийнятого Queen-маяку.
// Біт 7 байту 9 у beacon-плейтексті: 1 = пряма трансляція від Королеви,
// 0 = relay-маяк (deferred TRL-7) або cold-boot. Зберігається у RAM
// (не персистимо у RTC — beacon приходить регулярно, ~15 хв). Логіки
// арбітражу між двома Queen ще НЕ додано — це повний FW.20-S2.
volatile uint8_t time_source_authoritative = 0;

// Пейлоад залишається 16 байтів (бо розмір блоку AES завжди 128 біт)
// [DID:4] [Vcap:2] [Temp:1] [Acoustic:1] [Time:2] [Chaos:1] [TTL:1] [Pad:4]
uint8_t lora_payload[16] = {0};
uint8_t encrypted_payload[16] = {0}; // Буфер для зашифрованих даних перед відправкою

uint8_t ota_vm_error_streak       = 0;   // [SEC.20] DR0[9:8]-persist: N поспіль збоїв контракту → fallback
uint8_t contract_window_open      = 0;   // [SEC.20] DR0[14]: біжить байткод; пише лише Soldier_Contract_Window
uint8_t canary_tripped            = 0;   // [SEC.21] DR0[10]-persist: слід __stack_chk_fail з минулого втілення
uint8_t canary_evt_shots          = 0;   // [SEC.21] залишок 0x57-пострілів (RAM — живе крізь STOP2)
uint16_t canary_evt_seq           = 0;   // [SEC.21] per-boot seq 0x57 (дедуп — `ReplayNonce` у Rails)
// [SEC.20] Wire-звіт contract-стану (fw_report.h): рахується раз на boot у
// contract-select. Дефолт = legacy C-image константа (semantic=0) — чесна
// деградація, доки KV/contract не оглянуті.
uint16_t fw_contract_report       = FIRMWARE_VERSION_ID;

// === 1.8. ПАМ'ЯТЬ ЕСТАФЕТИ (Directed Mesh) ТА OTA ===
uint8_t mesh_relay_payload[16] = {0}; // Буфер для чужого 16-байтного пакета
uint8_t has_mesh_relay = 0;           // Прапорець: 1 - є пакет для ретрансляції

// Кеш "пліток" (Wall to Wall Cobwebs). Пам'ятаємо останні чужі DID,
// щоб не ганяти їхні дані по колу (захист від пінг-понгу).
// [FW.21] 3 слоти. Зменшено з 8 до 3 (DR8, DR9, DR11): 5 регістрів (DR10, DR12-DR15)
// віддано під EMA-стан та резерв. 3 слоти достатньо для блокування echo A→B→A
// та найкоротшого циклу A→B→C→A; глибший mesh-ring контролюється TTL.
#define MESH_DID_CACHE_SIZE 3
uint32_t recent_mesh_dids[MESH_DID_CACHE_SIZE] = {0};

volatile uint8_t lora_rx_flag = 0;
// [FIX: AUDIT] volatile — записуються в OnRxDone ISR, читаються в main loop
volatile uint8_t incoming_lora_payload[256];
uint8_t decrypted_rx_payload[256]; // Розшифрований вхідний потік
volatile uint16_t incoming_lora_size = 0;

// Буфер для збирання байт-коду по шматочках (OTA)
uint8_t ota_buffer[1024];
uint16_t ota_bytes_received = 0;
uint16_t ota_total_chunks = 0;
uint16_t ota_chunks_received = 0;
// Масив прапорців для захисту від дублікатів OTA
uint8_t ota_chunk_received[256] = {0};

// [FW.27-B] Magic Re-Request: tick останнього прийнятого OTA-чанку.
// 0 = ніколи не чули OTA (чекаємо першої проповіді) — лишається маркером
// «вже чули»; саму тишу міряє ota_silent_wakeups (tick мертвий у STOP2).
uint32_t ota_last_chunk_rx_tick = 0;

// [FW.27-B] Лічильник пробуджень із відкритим вухом БЕЗ нового OTA-слова.
// Скидається кожним прийнятим чанком (0x99/0x9B) і після відправленого
// зойку (даємо Королеві стільки ж часу на ретрансляцію). SRAM: переживає
// STOP2, гине разом із OTA-буфером при VBAT-loss — узгоджено.
uint8_t ota_silent_wakeups = 0;
uint8_t ota_rereq_backoff  = 0;   // [FW.68] зойк без відповіді подвоює паузу; новий блок — у нуль

// [FW.53] Сторожовий лічильник зміни кампанії: якщо Солдат
// застряг із недозібраною прошивкою (total=X), а Королева вже проповідує
// нову (total=Y), стара пам'ять блокувала б нове слово ДОВІКУ (reset був
// лише при завершенні збірки). N поспіль чужих total → жертовно стираємо
// стару незавершену кампанію і відкриваємось новій.
uint8_t ota_total_mismatch_streak = 0;

// [FW.23] Ed25519-печатка OTA — 64-байтний підпис, що надходить після тіла прошивки
// у 7-ми 16-байтних LoRa-блоках з маркером 0x9B: seg 1..6 несуть підпис (11 байт на
// блок, seg 6 — 9 байт + PAD), seg 7 — version_id (BE). Бітмаска
// ota_seal_segments_received: біти 0..5 = печатка, біт 6 = версія. Усі 7 блоків
// (== OTA_SEAL_ALL_RECEIVED 0x7F) ⇒ є і підпис, і version_id, що входить у підписане.
uint8_t  received_ota_seal[OTA_SEAL_SIG_BYTES] = {0};
uint8_t  ota_seal_segments_received = 0;        // Bitmask seg 1..6 + version (біт 6)
uint32_t received_ota_version = 0;              // [FW.23] version_id з seg_idx=7 (частина підписаного)

// [FW.23] Публічний Ed25519-ключ печатки OTA кластера (слот "KPUB", стор. 125).
// Завантажується з Protected Flash через Load_Ota_Seal_Pubkey() при boot.
// ota_seal_pubkey_valid==0 (не provisioned) ⇒ жоден OTA не застосовується (fail-safe).
uint8_t  ota_seal_pubkey[OTA_SEAL_PUBKEY_BYTES] = {0};
uint8_t  ota_seal_pubkey_valid = 0;

uint8_t* current_contract_bytecode;

// === 1.9. СТАН АТРАКТОРА ЛОРЕНЦА (FW.6: State Persistence) ===
// Зберігаємо (x, y, z) між циклами STOP2 через RTC Backup Registers DR16-DR18.
// DR19 = маркер валідності (LORENZ_STATE_MAGIC = 0x4C5A5354 "LZST").
// [SEC.11 / FW.30] При першому старті (DR19 != MAGIC) — cold-start з K_seed
// через HKDF-SHA256/HMAC-SHA256 деривацію.
// При наступних — продовження безперервної траєкторії на атракторі.
// ⚖️ [FW.66 (Б) · S5] Лише ECB-збірка: у CCM-збірці стану Лоренца немає, і DR16–DR19 вона не
// пише й не читає (мапа — docs/03_01 §2). Маркер пробудження FW.54 від DR19 не залежить — свій.
#if !FW2_CCM_ENABLED
#define LORENZ_STATE_MAGIC 0x4C5A5354  // "LZST" — маркер збереженого стану
float lorenz_x = 0.0f, lorenz_y = 0.0f, lorenz_z = 0.0f;
uint8_t lorenz_state_valid = 0;  // 1 = відновлено з RTC, 0 = перший старт

// IEEE 754 float ↔ uint32_t конвертація (бітова копія, без втрат)
static inline uint32_t float_to_uint32(float f) {
    uint32_t u;
    memcpy(&u, &f, sizeof(u));
    return u;
}

static inline float uint32_to_float(uint32_t u) {
    float f;
    memcpy(&f, &u, sizeof(f));
    return f;
}
#endif // !FW2_CCM_ENABLED — стан Лоренца

// [FW.20-S1] LoRa-маяк синхронізації часу від Королеви.
// 16-байтний відкритий текст (після AES-128-ECB decrypt, post-ARCH.42):
//   [0x9C][unix_ts_be:u32][резерв:0×4][TTL][магія 'B'][padding:0×5]
// Солдат дивиться на байт 0 розшифрованого RX-payload — відрізняється від
// OTA (0x99), телеметрії (починається з DID, ніколи не 0x9C) та текстового
// CMD:. Маяк споживаємо локально (дрейф RTC); Провідник може понести його
// далі — mesh-relay з anti-storm журналом (FW.20-S2, гейт нижче).
// [SEC.42] Дім розкладки — wall_time.h (там і розбір маяка); тут лише імена relay-гілки.
#define BEACON_MARKER             SILKEN_BEACON_MARKER
#define BEACON_MAGIC_BYTE         SILKEN_BEACON_MAGIC_BYTE
#define BEACON_PLAINTEXT_SIZE     SILKEN_BEACON_PLAINTEXT_SIZE
// [FW.20-S2] Біт 7 байту 9: 1 = маяк прямо від Королеви (authoritative),
// 0 = relay-маяк через Провідника або легасі-формат. TTL фактично займає
// нижні 7 біт (max 127); Королева транслює TTL=2 (1 relay-хоп).
#define BEACON_AUTH_FLAG          SILKEN_BEACON_AUTH_FLAG
#define BEACON_TTL_MASK           0x7F

// [FW.20-S1] Солдатські UTC-секунди як єдине джерело істини + локальний tick
// останньої синхронізації для розрахунку дрейфу. Використовується
// Derive_Cold_Start_State() для детермінованого epoch_day (точно як у
// бекенді SilkenNet::SeedDerivation). Без синхронізованого значення
// фолбек на застарілу RTC-date-апроксимацію.
volatile uint32_t soldier_unix_ts            = 0;
volatile uint32_t soldier_unix_ts_local_tick = 0;

// [ARCH.26 L2] Кеш TDMA-розкладки з байтів 5..8 маяка. RAM-only derived
// state (як soldier_unix_ts сьогодні; під soldier_unix_ts у Standby CCM-збірки
// зарезервовано DR16 — ⚖️ 2026-10-13, 03_01 §2.3.2): гине з SRAM у RTC-only сні (клас Standby, 00_07 FW.54) / VBAT-loss і
// відновлюється наступним маяком (≤15 хв) — RTC DR і Flash-KV не потрібні
// (бюджет DR практично повний, 03_01 §2). Гейт INERT: фліп — за передумовами
// детермінованості (ts_frac, флаш поступається вікнам, місткість слотів) і
// пускачем потреби 00_07 ARCH.26 (🌿, ⚖️ 2026-12-19); армінг WUT SEC.15/FW.49 —
// умова можливості; TDMA тоді заміняє зсув періоду WUT (03_01 §1.10);
// математика вікон/слотів — common/tdma_schedule.h.
#ifndef ARCH26_TDMA_ENABLED
#define ARCH26_TDMA_ENABLED       0
#endif
#if ARCH26_TDMA_ENABLED
static TdmaSchedule g_tdma_schedule = {0u, 0u, 0u, 0u};
#endif

// [ARCH.26 L3] CAD-нюх Провідника + PANIC extended-preamble. Політика —
// 03_01 §1.9; енерго-double-bind — 02_03 §9.10, рахований під харвестер з
// іоністором: нюх коштує одиниці Дж/добу, тому він — привілей
// surplus-Провідника (ARCH.27, роль-гейт у cad_sniff.h), а відправник
// мінімізує СВІЙ бік — преамбула 4 с ≈ 0.6 Дж («останній зойк») за
// дворівневим Vcap-гейтом (FW.42-патерн). Поріг 4500 на VDDA живого МК недосяжний
// за будь-якого тракту живлення (03_01 §1.4) → extended-half чесно fail-closed.
// Гейт INERT (окремий від L2 — гейти розведені, пускач спільний): фліп —
// за пускачем 00_07 ARCH.26 (🌿), @ T_sniff + PPK2 CAD-профіль. OnCadDone стрельне лише
// після реєстрації RadioEvents_t на HAL-фазі (FW.46, доля OnRxDone).
#ifndef ARCH26_CAD_ENABLED
#define ARCH26_CAD_ENABLED        0  // 🌿 фліп — пускач ARCH.26 (compile-lane: -D через hal_check_ccm)
#endif
#if ARCH26_CAD_ENABLED
// [FW.61] Власних LORA_PANIC_{SF,BW,CR,TX_POWER} тут БІЛЬШЕ НЕМА — PANIC їде
// базлайном `lora_phy.h` і відрізняється від звичайного TX рівно ОДНИМ
// аргументом: преамбулою. Доти це була окрема четвірка, яка дорівнювала
// канону ВИПАДКОВО, і саме вона робила «часткове відновлення» схожим на повне
// (`firmware`-скіл гоча #1, нога «в»).
static uint32_t g_last_cad_sniff_wall = 0u;  // RAM-only маркер (як g_tdma_schedule)
volatile uint8_t g_cad_activity = 0u;        // ставить OnCadDone; читач = bench
                                             // WUT-цикл «нюх-замість-RX» (RUNBOOK)
#endif

// Смуга Лоренца, якою контракт судить статус кадру, — заводські константи
// LORENZ_DEFAULT_Z_{MIN,MAX}_X100 (../common/lorenz_thresholds.h). Інших Солдат не
// приймає й не тримає: видачу смуги FW.8 (0x9A) разом із її журналом Flash-KV
// знято гілкою (Б) (00_07 FW.66), тож міст нижче передає лише ці константи. Лише ECB-збірка:
// контракт CCM-ери смуги не має.
#if !FW2_CCM_ENABLED
#include "../common/lorenz_thresholds.h"
#endif

// CRC-16/CCITT-FALSE — One-Home у common/silken_crc.h [FW.53]
// (спільний з Queen та host-тестами; дзеркало OtaPackagerService.crc16_ccitt).
#include "../common/silken_crc.h"

// =========================================================================
// [FW.17] Hash-Ratchet ротація LoRa-ключа (CMD_ROTATE_KEY 0x9E)
// =========================================================================
// Ключ ніколи не летить ефіром: кадр каже лише «дожени версію N», обидва
// кінці синхронно деривують K_{v+1} (NIST SP 800-108 HMAC-KDF; One-Home:
// ../common/key_ratchet.h ↔ Cryptography::KeyRatchet, golden-KAT parity у
// test_key_ratchet.c). Persist — ЛИШЕ версія у Flash-KV (ключ 0x13): журнал
// append-only не сміє тримати ключового матеріалу; boot re-derive
// K_current = ratchet^v(K0 з Protected Flash).
//
// 🟡 СТАТУС: гілка ВИМКНЕНА (FW17_RATCHET_ENABLED 0) — фліп після FW.2 CCM
// (grace закриває MIC аплінку — #error нижче). 0x9E приходить лише спільним
// CCM-шляхом адресних команд (03_05 §2.5, секція 1.14): MIC сесійним ключем
// цього вузла + DID + DLFC, тож, маючи кластерний KEYB, ротацію більше не
// підробити. Другий передзамок — Flash-KV mount: ключ перемикається лише
// ПІСЛЯ запису версії (Key_Ratchet_Commit), тож без KV вузол не ротується
// взагалі — лишається на старому ключі, а бекенд тримає grace.
// Канон: 03_05 §3.8; реєстр KV-ключів — 03_01 §2.3.1.
#include "../common/key_ratchet.h"
#include "../common/flash_kv.h"

#ifndef FW17_RATCHET_ENABLED
#define FW17_RATCHET_ENABLED   0      // 🟡 фліп після FW.2 CCM + KV mount (bench)
#endif
#define FW17_KV_KEY_VERSION    0x13u  // Flash-KV: [rsv:16 | version:16] — версія в молодших бітах (03_01 §2.3.1)

// [ARCH.28 шлях A] Flash-KV журнал: сторінки 122-123 (freeze-contract
// 03_01 §2.3; ключ OTA тому переїхав на сторінку 125 — первісний 0x0803D000
// колідував із цим регіоном). Mount спільний для споживачів FW.17 (версія
// ratchet'а) та FW.2 (FC high-water, ../common/fc_hiwater.h) — його вмикає
// будь-який із флагів.
#define FLASH_KV_BASE_ADDR     0x0803D000UL
#define FLASH_KV_FIRST_PAGE    122u
#define FLASH_KV_PAGE_DWS      256u   // 2 КБ / 8 Б на dw-елемент

// [FW.2] Гейт усієї CCM-гілки (сама гілка — секція внизу файла). Define
// живе тут, бо KV-mount спільний: FC high-water (TRL-7 монотонна межа,
// політика 03_05 §2.1) їде у Flash-KV ключем 0x14 і мусить вмикати mount.
// #ifndef — щоб CI compile-варіант міг зібрати гілку `-DFW2_CCM_ENABLED=1`
// проти справжнього WL-HAL, не чіпаючи бойового дефолту 0.
#ifndef FW2_CCM_ENABLED
#define FW2_CCM_ENABLED  0  // freeze-contract — flip після HAL verification (RUNBOOK §2)
#endif

// [FW.54] Ціль сну — Standby з RTC на LSE без утримання SRAM2 (⚖️ founder 2026-10-05; 03_01 §1.10,
// 02_03 §9.8). До фліпу прошивка спить у STOP2. Фліп чекає ТРЬОХ речей, а не стенда лише:
//   (1) живого набору в RTC (03_01 §2.3.2) разом зі сторожами на wall-мітках (03_02 §5а) — у Standby
//       гине весь SRAM, тож RAM-only лічильники пробуджень (wakeups_since_*, ota_silent_wakeups) і
//       soldier_unix_ts щопробудження стартували б з нуля: grace холодного старту не дораховувався б
//       ніколи, і прохання синхронізації (0x56) замовкло б; OTA-буфер і ota_silent_wakeups (0x03) —
//       відкладені до bench (founder 2026-06-12, 03_01 §2.3.1), а в ECB-збірці soldier_unix_ts Standby не переживає (ціна §2.3.2);
//   (2) пін-мапи ключів навантажень (.ioc, 00_07 FW.46) — без неї Standby_Load_Pulls порожній;
//   (3) виміряного сну на стенді (RUNBOOK 3.1).
// #ifndef — щоб compile-lane hal_check_ccm збирав гілку `-DFW54_STANDBY_ENABLED=1` проти WL-HAL.
#ifndef FW54_STANDBY_ENABLED
#define FW54_STANDBY_ENABLED  0  // 🟡 фліп — три умови вище (00_07 FW.54)
#endif
#include "../common/standby_wake.h"
#if FW54_STANDBY_ENABLED
static uint8_t soldier_woke_from_standby = 0;   // споживач — відновлення живого набору з RTC (умова 1)
// [FW.54 · FW.66 (Б) · S5] Маркер пробудження — власний регістр DR7 (мапа docs/03_01 §2), не DR19
// стану Лоренца: той пишуть лише за валідного стану, а в CCM-збірці його немає зовсім. Регістр —
// літералом, не макросом: лічба записів backup-регістрів (tools/firmware/check_sec42_calendar.py)
// бачить лише літерал RTC_BKP_DRn.
static void Standby_Write_Wake_Marker(void)  { HAL_RTCEx_BKUPWrite(&hrtc, RTC_BKP_DR7, SILKEN_STANDBY_WAKE_MAGIC); }
static void Standby_Load_Pulls(void)
{
    // Кожен ключ навантаження → HAL_PWREx_EnableGPIOPullDown(PWR_GPIO_<порт>, PWR_GPIO_BIT_<n>):
    // у Standby GPIO рівня не тримає, ключ тримає pull PWR; `ON` обох TPS22860 тримає ще й зовнішній pull-down
    // (02_01 §3.1, ⚖️ 2026-11-08) — він єдиний, коли MCU без живлення. Пін-мапа — .ioc (00_07 FW.46, умова 2).
}
static void Standby_Pull_Config(void)        { HAL_PWREx_EnablePullUpPullDownConfig(); }   // APC = 1
static void Standby_No_Sram_Retention(void)  { HAL_PWREx_DisableSRAMRetention(); }        // RRS = 0
static void Standby_Clear_Wakeup(void)   // невгашений прапорець — і вхід у сон пропускається мовчки (RM0461 §5.4.10, табл. 46)
{
    __HAL_PWR_CLEAR_FLAG(PWR_FLAG_WU);
    __HAL_PWR_CLEAR_FLAG(PWR_FLAG_WPVD);
    __HAL_PWR_CLEAR_FLAG(PWR_FLAG_WRFBUSY);
    __HAL_RTC_WAKEUPTIMER_CLEAR_FLAG(&hrtc, RTC_FLAG_WUTF);
}
static void Standby_Enter_Hw(void)           { HAL_SuspendTick(); HAL_PWR_EnterSTANDBYMode(); HAL_ResumeTick(); }   // живий SysTick під зондом — HardFault (ES0506 §2.2.9); тік вертається, лише коли сон не настав
// Поля — іменами: усі вони `void (*)(void)`, і переставлені позиційні записи компілювались би мовчки.
static const SilkenStandbyOps g_standby_ops = {
    .write_wake_marker      = Standby_Write_Wake_Marker,
    .set_load_pulls         = Standby_Load_Pulls,
    .enable_pull_config     = Standby_Pull_Config,
    .disable_sram_retention = Standby_No_Sram_Retention,
    .clear_wakeup_flags     = Standby_Clear_Wakeup,
    .enter_standby          = Standby_Enter_Hw,
};
#endif
// [FW.17] Ратчет живий лише з CCM: в ECB-ері LoRa-шар знімає Королева, Rails
// ключа вузла не бачить, тож grace ротації не закрилось би ніколи, а 0x9E
// перевидавався б на кожному poll'і (03_05 §3.8).
#if FW17_RATCHET_ENABLED && !FW2_CCM_ENABLED
#error "[FW.17] FW17_RATCHET_ENABLED потребує FW2_CCM_ENABLED"
#endif
#include "../common/fc_hiwater.h"

#if FW2_CCM_ENABLED || defined(HAL_MOCK_CCM_ENABLED)
// Прототип: тіло живе у freeze-contract секції внизу файла, а call-sites
// (Фаза 4 TX + Trigger_Emergency_LoRa_TX) — вище за течією.
int Soldier_Build_CCM_LoRa_Packet(
    uint32_t did, const uint8_t pt[FW2_CCM_PLAINTEXT_LEN], uint8_t gossip_ts_lsb,
    uint8_t out_packet[FW2_CCM_AIR_PACKET_LEN]);
#endif

#if FW2_CCM_ENABLED
static uint32_t fc_hiwater_cache    = 0; // RAM-кеш межі; істина — Flash-KV 0x14
static uint8_t  fc_hiwater_degraded = 0; // TX перетнув межу, Flash мовчить —
                                         // діагностика; wire-транспорту поки
                                         // нема (PAD повний — патерн FW.42)
#endif

// [FW.2 гейт (в), двоключова модель] Cluster control-plane ключ (KEYB,
// стор. 125) — амбієнтний ECB-ключ ОБОХ ер: RX-decrypt усього downlink'а +
// TX 0x55/0x56 (Королева читає їх сама — session-ключів вона не тримає).
// CCM-ера: телеметрія й panic беруть session (aes_key) всередині
// Soldier_Build_CCM_LoRa_Packet. ECB-ера: на KEYB їде й вона — ECB-шар знімає
// Королева своїм єдиним ключем, а конвеєр кладе їй у KEYL-слот саме значення
// KEYB. До 2026-09-28 бойовий білд брав амбієнтом KEYL, тож пара, провіжнута
// конвеєром, не мала звʼязку взагалі. Ціна — +17 Б .bss бойового білда.
// Канон: 03_05 §3.1.
uint32_t bcast_key[4] = {0};
uint8_t  bcast_key_is_fallback = 0xFF; // 0 = KEYB; 1 = KEYB-слот порожній → живемо на KEYL
                                       // (bench-плата, прошита до KEYB-ери); 0xFF = Load_Broadcast_Key
                                       // не бігла. Читає лише SWD (RUNBOOK 1.3), тож ініціалізатор не
                                       // збігається з жодним станом, який він мусить розрізнити.

#if FW2_CCM_ENABLED || defined(HAL_MOCK_CCM_ENABLED)
// [E.63 (г)] Wire-байти 20..21: EMA-delta_t, ЯК він пішов у Metabolic.homeostasis_gp
// цього циклу (контракт «wire = вхід GP» — Фаза 3 виставляє ДО гілкування,
// VM_ERROR-кадр несе чесне поточне значення). Panic-шлях шле 0 (не-homeostasis,
// recompute скипається бекендом).
static uint16_t wire_ema_delta_t_s = 0;
#endif

// [FW.20-S2 4/5] Гейт повного mesh-relay Time Beacon'а: Провідник несе далі
// й relay'ні маяки (auth=0), шторм гасить журнал поколінь у Flash-KV 0x20
// (../common/beacon_dedup.h — політика й чому Flash, не SRAM). Фліп ЛИШЕ
// після bench-верифікації Flash-KV HAL-глю (та сама умова, що FW.17):
// без журналу дедуп тримається тільки на auth-біті (2-hop стеля, NULL-гілка
// Soldier_Try_Relay_Time_Beacon). Королева вже транслює TTL=2 (03_02 §5а).
#ifndef FW20_MESH_RELAY_ENABLED
#define FW20_MESH_RELAY_ENABLED 0
#endif
// [FW.17 · 03_05 §2.5] Приймач адресних команд Rails → Солдат (0x9E)
// — лише CCM сесійним ключем цього вузла; ECB-шлях їх не приймає
// взагалі (живий приймач під кластерним KEYB = підробка на весь кластер).
// Живий, коли живий бодай один опкод; DLFC — Flash-KV 0x12 (секція 1.14).
#define DL_CCM_RX_ENABLED (FW17_RATCHET_ENABLED)
// [SEC.20] Anti-rollback — перший НЕ-gated споживач journal Flash-KV: база
// (ops+mount+compact) мусить жити НЕЗАЛЕЖНО від фліп-гейтів фіч (OTA живий завжди).
#define SEC20_OTA_ANTIROLLBACK_ENABLED 1
// [SEC.20 · ARCH.28] Один вираз бази журналу на ТРИ сайти — оголошення,
// mount, compact. Новий споживач Flash-KV дописується СЮДИ, а не в окремий
// сайт: сайт, що відстав, мовчки лишить журнал без ущільнення, і після
// ~254 APPLY high-water замерзне — анти-rollback обернеться на replay-downgrade.
#define FLASH_KV_BASE_ENABLED (FW17_RATCHET_ENABLED || DL_CCM_RX_ENABLED || FW2_CCM_ENABLED || FW20_MESH_RELAY_ENABLED || SEC20_OTA_ANTIROLLBACK_ENABLED)
#if SEC20_OTA_ANTIROLLBACK_ENABLED && !FLASH_KV_BASE_ENABLED
#error "[SEC.20] anti-rollback живе на журналі Flash-KV — FLASH_KV_BASE_ENABLED мусить містити SEC20_OTA_ANTIROLLBACK_ENABLED"
#endif
#if DL_CCM_RX_ENABLED && !FLASH_KV_BASE_ENABLED
#error "[FW.17] DLFC адресних команд живе на журналі Flash-KV — FLASH_KV_BASE_ENABLED мусить містити DL_CCM_RX_ENABLED"
#endif
#include "../common/beacon_dedup.h"

#if FW20_MESH_RELAY_ENABLED
static BeaconDedup beacon_dedup; // RAM-кеш журналу; істина — Flash-KV 0x20
#endif

#if FLASH_KV_BASE_ENABLED
// Збірка при фліпі: + ../common/flash_kv.c (як test_flash_kv). Тут — реальні
// залізні примітиви; host-тести ганяють ту саму журнальну логіку на RAM-моці
// з fault-injection (power-cut посеред compact), HAL-глю верифікує bench.
static uint64_t Soldier_KvReadDw(void *io, uint32_t byte_off)
{
    (void)io;
    return Silken_Flash_Read_Dw(FLASH_KV_BASE_ADDR + byte_off); // ECCD → 0 (flash_eccd.h)
}

static int Soldier_KvProgramDw(void *io, uint32_t byte_off, uint64_t v)
{
    (void)io;
    return Silken_Flash_Program_Dw(FLASH_KV_BASE_ADDR + byte_off, v);
}

static int Soldier_KvErasePage(void *io, uint8_t page)
{
    (void)io;
    FLASH_EraseInitTypeDef erase = {0};
    uint32_t page_error = 0;
    erase.TypeErase = FLASH_TYPEERASE_PAGES;
    erase.Page      = FLASH_KV_FIRST_PAGE + page;
    erase.NbPages   = 1;
    HAL_FLASH_Unlock();
    __HAL_FLASH_CLEAR_FLAG(FLASH_FLAG_SR_ERRORS);   // чужий слід не валить цю операцію (гоча firmware #30)
    HAL_StatusTypeDef st = HAL_FLASHEx_Erase(&erase, &page_error);
    HAL_FLASH_Lock();
    return st == HAL_OK;
}

static const FlashKvOps soldier_kv_ops = {
    Soldier_KvReadDw, Soldier_KvProgramDw, Soldier_KvErasePage
};
static FlashKv soldier_kv;
static uint8_t soldier_kv_mounted = 0;
#endif // FLASH_KV_BASE_ENABLED

#if FW17_RATCHET_ENABLED
static void MX_CRYP_Init(void); // повний прототип нижче — потрібен re-key'ю

static uint16_t lora_key_version        = 0; // RAM-копія; істина — Flash-KV 0x13
static uint16_t lora_key_target_version = 0; // ціль 0x9E, що чекає на коміт
static uint8_t  lora_key_version_dirty  = 0; // коміт у КЕНОЗИСІ, не під RX-вікном

// Персист для Key_Ratchet_Commit: версія — у Flash-KV 0x13 (03_01 §2.3.1).
static int Soldier_Persist_Key_Version(void *ctx, uint16_t version)
{
    (void)ctx;
    return FlashKv_Put32(&soldier_kv, FW17_KV_KEY_VERSION, (uint32_t)version);
}

// Boot-restore: версія з Flash-KV → K_current = ratchet^v(K0). Викликати
// ПІСЛЯ Load_AES_Key (K0 вже у aes_key) і ПІСЛЯ генерації tree_did (DID =
// Context у KDF). Mount-fail / порожній KV → лишаємось на K0: target у 0x9E
// абсолютний, тож бекендова команда дожене вузол при наступному downlink'у.
static void FW17_Restore_Key_Version(uint32_t did)
{
    uint32_t stored = 0;
    if (!soldier_kv_mounted) return;
    if (!FlashKv_Get32(&soldier_kv, FW17_KV_KEY_VERSION, &stored)) return;

    lora_key_version = (uint16_t)(stored & 0xFFFFu);
    if (lora_key_version == 0) return;

    uint8_t key_bytes[KEY_RATCHET_KEY_LEN];
    Key_Ratchet_Words_To_Bytes(aes_key, key_bytes);
    Key_Ratchet_Apply(key_bytes, lora_key_version, did);
    Key_Ratchet_Bytes_To_Words(key_bytes, aes_key);
    MX_CRYP_Init(); // амбієнт лишається KEYB; K_v бере лише CCM-скоуп (Silken_Ccm_Run ставить pKey явно)
}
#endif // FW17_RATCHET_ENABLED

// =========================================================================
// [FW.20-S2] Drift-monitor + panic time-sync request
// =========================================================================
// Кенозис часу: Солдат отримує UTC лише з beacon'а Королеви (FW.20-S1, кожні
// 15 хв). Якщо Королева мовчить занадто довго (LTE-обрив, мобілізація живлення,
// антена впала на голову лісника) — Солдатський годинник плавно відстає, а
// `Derive_Cold_Start_State()` (HKDF за `epoch_day = unix_ts/86400`) перестає
// синхронізуватися з backend'ом → майбутнє відновлення Lorenz-стану після
// VBAT-loss піде з неправильної точки → ризик хибного DCI-мисматчу проти чесного дерева.
//
// Сторожовий пес часу: коли тиша від останнього beacon'а перевищує
// TIME_SYNC_DRIFT_THRESHOLD_WAKEUPS (≈12 год пробуджень — tick мертвий у
// STOP2, wall-квант = пробудження), Солдат подає голос — uplink LoRa-плейн
// з опкодом 0x56, щоб Королева повторила beacon. Cooldown (≈1 год
// пробуджень) запобігає спаму при тривалій тиші Королеви.
//
// SSOT для опкодів: 03_01 §4.5а Downlink Opcode Map. 0x56 — uplink-діапазон
// поряд з 0x55 (FW.27-B OTA Re-Request); 0x9C beacon — downlink і не
// перетинається. Магія 'S' у байті 10 — миттєва дезамбігвація з 0x55 magic 'R'.
//
// Вшито у hot path обабіч ФАЗИ 4: cold-boot hello (ARCH.41-C — 0x56 ЗАМІСТЬ
// телеметрії у grace-вікні, щоциклово) та warm-зойк watchdog'а (0x56 ПОВЕРХ
// телеметрії, cooldown-гейт). Mesh-relay маяка між Солдатами — RX-гілка
// Сценарію 0 за гейтом FW20_MESH_RELAY_ENABLED (фліп = bench Flash-KV HAL).
#define SYNC_REQ_MARKER                  0x56       // [FW.20-S2] Uplink: «Королево, час!»
#define SYNC_REQ_MAGIC_BYTE              0x53       // [FW.20-S2] 'S' = sync — у байті 10
#define SYNC_REQ_PACKET_SIZE             16         // Один AES-128-ECB блок (post-ARCH.42)
// Час-пороги — у ПРОБУДЖЕННЯХ, не мілісекундах: HAL_GetTick заморожений у
// STOP2, tick-різниця міряла лише active-час (~2-5 с/цикл) і розтягувала
// інтервали у ~6-15× wall (та сама пастка, що FW.27-B тиша). Цикл 26-32 с
// (IWDG-вікно) → пробудження і є wall-квант Солдата. ⚠️ Правдиві ці пороги лише там, де
// SRAM живе між пробудженнями І цикл ≈ 30 с, — такого режиму немає: цикл IWDG — це скид
// (лічильники обнуляються щоразу), а WUT/STOP2 і Standby мають інший каденс; переведення
// на wall-мітки — 00_07 FW.54.
#define TIME_SYNC_DRIFT_THRESHOLD_WAKEUPS 1440u     // ≈12 год без beacon'а → панікуємо
#define TIME_SYNC_REQUEST_COOLDOWN_WAKEUPS 120u     // ≈1 год між повторними зойками
#define TIME_SYNC_COLD_BOOT_GRACE_WAKEUPS  20u      // ≈10 хв після boot перш ніж панікувати
                                                    // (Soldier ще чекає першого beacon'а)
#define SOLDIER_NOMINAL_CYCLE_S          30u        // номінал циклу для wire-конверсії wakeups→сек
#define TIME_SYNC_REQ_PAD_BYTES          5          // [11..15] — резерв під майбутні поля

// Wall-кванти Солдата (SRAM: переживають STOP2, гинуть з VBAT — і це
// правильно: cold-boot перезапускає grace). Сатуруються, не обертаються.
uint16_t wakeups_since_boot         = 0; // [ARCH.41-C] grace-вікно cold-boot
uint16_t wakeups_since_sync         = 0; // тиша від останнього beacon'а (drift-watchdog)
uint16_t wakeups_since_sync_request = 0; // cooldown зойків 0x56
uint8_t  sync_request_ever          = 0; // 0 = ще не просили (перший зойк без cooldown)

// Чи варто Солдату просити re-broadcast beacon'а? (wall-кванти = пробудження)
// Інваріанти:
//   1. Якщо ще не отримували жодного beacon'а (soldier_unix_ts == 0):
//      - Перші TIME_SYNC_COLD_BOOT_GRACE_WAKEUPS — терпимо тишу,
//        Королева могла ще не вийти на TX-вікно.
//      - Після grace — просимо.
//   2. Якщо отримували beacon, але тиша вже ≈12 год пробуджень → просимо.
//   3. Cooldown: якщо вже просили <≈1 год пробуджень тому — не спамимо ефір.
// Повертає 1 (треба просити) або 0 (мовчати).
static uint8_t Soldier_Should_Request_Time_Sync(void)
{
    // Cooldown guard: перше прохання (sync_request_ever == 0) проходить завжди.
    if (sync_request_ever &&
        wakeups_since_sync_request < TIME_SYNC_REQUEST_COOLDOWN_WAKEUPS) {
        return 0;
    }

    if (soldier_unix_ts == 0) {
        // Cold-boot: ще ніколи не чули beacon'а. Дочекаємося grace.
        return (wakeups_since_boot >= TIME_SYNC_COLD_BOOT_GRACE_WAKEUPS) ? 1 : 0;
    }

    // Warm: тиша від останнього beacon'а у пробудженнях.
    return (wakeups_since_sync >= TIME_SYNC_DRIFT_THRESHOLD_WAKEUPS) ? 1 : 0;
}

// Приблизні секунди тиші від останнього beacon'а (0 якщо ще не чули) —
// wire-поле 0x56 для масштабу дрейфу у Grafana: wakeups × номінал циклу.
// Точність ±20% (цикл 26-32 с) — для алерту «не чув Королеву Y годин» досить.
static uint32_t Soldier_Seconds_Since_Last_Sync(void)
{
    if (soldier_unix_ts == 0) return 0;
    return (uint32_t)wakeups_since_sync * SOLDIER_NOMINAL_CYCLE_S;
}

// Збираємо 16-байтний uplink-плейн «панічний sync-запит» / cold-boot hello
// (ARCH.41-C — той самий wire, hello шле secs_since_sync=0). Wire-формат:
//
//   Byte 0     : SYNC_REQ_MARKER (0x56)
//   Byte 1..4  : DID big-endian
//   Byte 5..8  : secs_since_sync big-endian (uint32; 0 = ніколи не чули)
//   Byte 9     : TTL (PANIC_TTL=5 — пакет повинен пробитися через mesh)
//   Byte 10    : SYNC_REQ_MAGIC_BYTE ('S' = 0x53) — миттєва дезамбігвація
//                від 0x55 OTA_REQ (де байт 10 не визначений)
//   Byte 11..12: vcap_mv big-endian [ARCH.41-C] — мВ VDDA у hello
//                (бекенд бачить шину й коли телеметрія відкладена; що вона
//                каже про запас елемента, залежить від тракту — 03_01 §1.4)
//   Byte 13..15: PAD = 0 (резерв під майбутні поля: pkt_seq, last_known_ts, ...)
//
// Перед TX обгортаємо в AES-128-ECB як звичайний LoRa-пакет (post-ARCH.42).
static void Build_Time_Sync_Request_Payload(uint8_t* out, uint32_t did,
                                              uint32_t secs_since_sync,
                                              uint16_t vcap_mv)
{
    out[0]  = SYNC_REQ_MARKER;
    out[1]  = (uint8_t)(did >> 24);
    out[2]  = (uint8_t)(did >> 16);
    out[3]  = (uint8_t)(did >> 8);
    out[4]  = (uint8_t)(did & 0xFFu);
    out[5]  = (uint8_t)(secs_since_sync >> 24);
    out[6]  = (uint8_t)(secs_since_sync >> 16);
    out[7]  = (uint8_t)(secs_since_sync >> 8);
    out[8]  = (uint8_t)(secs_since_sync & 0xFFu);
    out[9]  = PANIC_TTL;
    out[10] = SYNC_REQ_MAGIC_BYTE;
    out[11] = (uint8_t)(vcap_mv >> 8);
    out[12] = (uint8_t)(vcap_mv & 0xFFu);
    for (uint8_t i = 13; i < SYNC_REQ_PACKET_SIZE; i++) out[i] = 0;
}

// =========================================================================
// [ARCH.41-B] Sentinel «час невідомий» в acoustic-байті
// =========================================================================
// Поки Солдат не чув жодного beacon'а (soldier_unix_ts == 0), його epoch_day
// після VBAT-loss застарілий (RTC default 2000-01-01) — сервер ловив би DCI
// false-positive. Повний пакет тоді несе 0xFE замість лічильника, а Лоренц
// на ОБОХ сторонах рахується з acoustic=0 (дзеркало: TelemetryUnpackerService
// нейтралізує 0xFE→0 ДО DCI). 0xFF лишається легальною FW.22-сатурацією;
// реальні 0xFE притискаються до 0xFD, щоб лічильник ніколи не імітував
// sentinel. Канон: 03_04 §2.1.
#define ACOUSTIC_TIME_UNCERTAIN_SENTINEL  0xFEu

static uint8_t Soldier_Acoustic_Wire_Value(uint8_t snapshot, uint8_t time_uncertain)
{
    if (time_uncertain) return ACOUSTIC_TIME_UNCERTAIN_SENTINEL;
    if (snapshot == ACOUSTIC_TIME_UNCERTAIN_SENTINEL) return 0xFDu;
    return snapshot;
}

// =========================================================================
// [FW.20-S2] Mesh-Relay: голос Королеви через Провідника (per-hop drift)
// =========================================================================
// Кенозис маяка: Солдати поза прямою радіозоною Королеви ніколи не чують
// її голосу. Провідник (ARCH.27, роль PROV у Protected Flash) — еліта рою
// з надлишком vcap — приймає маяк, додає до `unix_ts` секунди, що минули
// від RX до власного TX (per-hop drift compensation), декрементує TTL,
// гасить authoritativeness-біт і ретранслює.
//
// Два режими anti-storm (вибирає аргумент `dedup`):
//   • dedup == NULL (KV не змонтовано / гейт off): ретранслюємо лише прямі
//     маяки Королеви (auth=1) — 2-hop стеля, шторм-безпечно конструкцією.
//   • dedup != NULL: повний mesh — auth=0 теж relay-able, а обсяг шторму
//     гасить журнал поколінь (Flash-KV 0x20, beacon_dedup.h): ≤1
//     ретрансляція на покоління на Провідника. TTL обмежує лише глибину.
//     Це глушить і подвійний маяк Королеви (15-хв такт + reflex-перемотка
//     на зойк 0x56), і луну Провідник↔Провідник при TTL≥3.
//
// Вшито у RX-гілку Сценарію 0 за гейтом FW20_MESH_RELAY_ENABLED (фліп =
// bench-верифікація Flash-KV HAL). Сторожовий пес часу (drift-monitor)
// закриває розрив для не-PROV Солдатів через панічний sync request.
//
// Wire-формат relayed beacon (16 байт ECB plaintext, дзеркало Queen):
//   Byte 0     : BEACON_MARKER (0x9C)
//   Byte 1..4  : unix_ts_be — original_ts + (now_tick - rx_tick)/1000 (sec)
//   Byte 5..8  : TDMA слот-розкладка (ARCH.26 L2, wire-дім 03_02 §5а.2а) —
//                копіюємо as-is: Провідник ретранслює розклад, не переписує
//   Byte 9     : [auth=0 | TTL_decremented:7] — auth-біт ОБОВ'ЯЗКОВО гасимо
//   Byte 10    : BEACON_MAGIC_BYTE ('B' = 0x42)
//   Byte 11..15: padding — копіюємо as-is (зараз 0; майбутні поля переживуть
//                hop без втрати, якщо Королева почне їх писати)
//
// SSOT для опкодів: 03_01 §4.5а; для wire-формату маяка/байту 9: 03_02 §5а.

// Sanity cap: hold-час від RX до relay-TX не повинен перевищувати 1 годину.
// Більший — означає що Провідник був зайнятий OTA / IWDG-шторм / зависнув
// у RX-вікні; ретранслювати такий «застарілий час» = шкодити синхронізації
// рою. Дроп — безпечніший за обман.
#define BEACON_RELAY_MAX_HOP_DELAY_SEC   3600UL
#define BEACON_RELAY_MIN_TTL             2u   // TTL=1 не підлягає relay (decrement → 0)
#define BEACON_FRAME_SIZE                16u  // Розмір AES блоку (128-bit fixed; post-ARCH.42 AES-128 LoRa)

// Атомарне рішення «ретранслювати чи ні» з явною причиною дропу.
// Готові точки для майбутніх Prometheus counters (`silkennet_beacon_relay_*_total`)
// при інтеграції у hot path — поки що host-тести різнять reason'и.
typedef enum {
    BEACON_RELAY_OK = 0,                  // out_plain заповнено, шли його далі
    BEACON_RELAY_NOT_PROVISIONER,         // Звичайний Солдат — не наша справа
    BEACON_RELAY_BAD_FRAME,               // Wrong marker або magic — не beacon
    BEACON_RELAY_NULL_TS,                 // unix_ts == 0 — Королева ще не знала часу
    BEACON_RELAY_NOT_AUTHORITATIVE,       // relay-маяк без dedup-журналу — auth-гейт
    BEACON_RELAY_TTL_EXHAUSTED,           // TTL у нижніх 7 бітах < MIN_TTL (=2)
    BEACON_RELAY_HOP_TOO_LONG,            // Hold-delay > MAX_HOP_DELAY_SEC
    BEACON_RELAY_DUPLICATE                // Покоління вже несли — журнал 0x20
} BeaconRelayResult;

// Спроба зібрати ретрансльований маяк з drift-компенсацією.
//
// Параметри:
//   in_plain   — оригінальний 16-байтний beacon plaintext (після ECB decrypt)
//   role       — g_node_role (ROLE_SOLDIER або ROLE_PROVISIONER)
//   in_rx_tick — HAL_GetTick() у момент прийому маяка (мс)
//   now_tick   — HAL_GetTick() зараз, перед TX (мс)
//   dedup      — журнал поколінь (NULL → auth-гейт, 2-hop режим).
//                ЧИТАЄТЬСЯ тут; Mark — справа викликача ПІСЛЯ Radio.Send
//                (невідправлене покоління не випалюється з журналу).
//   out_plain  — буфер ≥16 байт під вихідний beacon plaintext.
//                Модифікується ВИКЛЮЧНО при поверненні BEACON_RELAY_OK.
//
// Drift-формула: relayed_ts = original_ts + (now_tick - in_rx_tick)/1000.
// 32-бітне віднімання тіків wrap-safe для unsigned (раз у 49.7 днів) —
// стандартна C modular arithmetic.
//
// Викликач:
//     BeaconRelayResult r = Soldier_Try_Relay_Time_Beacon(...);
//     if (r == BEACON_RELAY_OK) { AES-ECB encrypt + Radio.Send(16 bytes);
//                                 Beacon_Dedup_Mark(...); }
//     else                       { reason'ом логується для діагностики; }
static BeaconRelayResult Soldier_Try_Relay_Time_Beacon(
    const uint8_t*     in_plain,
    uint8_t            role,
    uint32_t           in_rx_tick,
    uint32_t           now_tick,
    const BeaconDedup* dedup,
    uint8_t*           out_plain)
{
    // Guard 1: Звичайні Солдати не транслюють — енергобюджет.
    if (role != ROLE_PROVISIONER)               return BEACON_RELAY_NOT_PROVISIONER;

    // Guard 2: Wire-структура — marker + magic. Захист від випадкового CMD.
    if (in_plain[0]  != BEACON_MARKER)          return BEACON_RELAY_BAD_FRAME;
    if (in_plain[10] != BEACON_MAGIC_BYTE)      return BEACON_RELAY_BAD_FRAME;

    // Guard 3: Беззмістовна епоха — Королева не транслює, але захист.
    uint32_t orig_ts = ((uint32_t)in_plain[1] << 24) | ((uint32_t)in_plain[2] << 16) |
                       ((uint32_t)in_plain[3] << 8)  | (uint32_t)in_plain[4];
    if (orig_ts == 0)                           return BEACON_RELAY_NULL_TS;

    // Guard 4: Anti-storm без журналу — лише прямі маяки Королеви (auth=1).
    // З журналом auth=0 relay-able (повний mesh) — шторм гасить Guard 7.
    uint8_t in_byte9 = in_plain[9];
    if (dedup == NULL && !(in_byte9 & BEACON_AUTH_FLAG))
        return BEACON_RELAY_NOT_AUTHORITATIVE;

    // Guard 5: TTL у нижніх 7 бітах має бути ≥ 2 (decrement не дасть 0).
    uint8_t in_ttl = in_byte9 & BEACON_TTL_MASK;
    if (in_ttl < BEACON_RELAY_MIN_TTL)          return BEACON_RELAY_TTL_EXHAUSTED;

    // Guard 6: Sanity cap — hold-delay не перевищує 1 год.
    uint32_t hold_sec = (now_tick - in_rx_tick) / 1000u;
    if (hold_sec > BEACON_RELAY_MAX_HOP_DELAY_SEC) return BEACON_RELAY_HOP_TOO_LONG;

    // Guard 7: Покоління вже несли (подвійний маяк Королеви у межах такту,
    // луна іншого Провідника) — мовчимо. Останнім: DUPLICATE означає
    // «поніс би, якби не журнал» — чесна метрика придушеного шторму.
    if (dedup != NULL && Beacon_Dedup_Seen(dedup, Beacon_Dedup_Gen(orig_ts)))
        return BEACON_RELAY_DUPLICATE;

    // Усі guard'и пройшли — складаємо ретрансльований маяк.
    // Спочатку повна копія: майбутні поля у байтах 5..8 (TDMA) і 11..15
    // переживуть hop без втрати, навіть якщо Королева їх ще не пише.
    for (uint8_t i = 0; i < BEACON_FRAME_SIZE; i++) out_plain[i] = in_plain[i];

    // Per-hop drift compensation: прокладаємо «час лежання» у часі дерева.
    uint32_t relayed_ts = orig_ts + hold_sec;
    out_plain[1] = (uint8_t)(relayed_ts >> 24);
    out_plain[2] = (uint8_t)(relayed_ts >> 16);
    out_plain[3] = (uint8_t)(relayed_ts >> 8);
    out_plain[4] = (uint8_t)(relayed_ts & 0xFFu);

    // Byte 9: auth-біт явно 0 (це relay), TTL мінус 1.
    out_plain[9] = (uint8_t)((in_ttl - 1u) & BEACON_TTL_MASK);
    return BEACON_RELAY_OK;
}

// =====================================================================
// === 1.10г. FW.20-S2 — Gossip-Piggyback (5 з 5) ======================
// =====================================================================
// Найдешевший канал часо-синхронізації: «голос Королеви через сусіда».
// Доповнення до beacon-relay (він — окремий TX Провідника; тут нуль
// airtime): ми вшиваємо 1 байт `unix_ts & 0xFFu` у звичайний
// telemetry-uplink — байт PAD позиції 14 normal-плейту (НЕ панічного, де
// байт 14..15 уже зайнятий лічильником SEC.10). FW.29 PANIC_FLAG_BIT у
// StatusByte (байт 10 біт 7) — однозначний дезамбігватор: бекенд читає
// gossip-байт лише коли panic_flag == 0.
//
// Кенозис байта: один октет несе «ц.с.» — церковнослов'янське «нинішня
// година» — що дозволяє сусіднім Солдатам, які чують uplink одне одного
// (1-hop без mesh-relay), уточнити свій soldier_unix_ts на ±128 секунд
// без участі Королеви. Гібрид з beacon-relay (FW.20-S2 #3) дає 3-хоповий
// reach без нового RTC регістра.
//
// Trade-off freeze-контракту:
//   + 1 байт payload — нульова вартість airtime (вже передавали 0 у PAD)
//   + 1-hop gossip сягає сусідів, до яких не доходить Queen beacon
//   + Не потребує дозволу TX (це side-effect telemetry, що і так буде)
//   - Точність ±128 сек — недостатньо для TDMA (ARCH.26 потребує ±10 мс),
//     достатньо для FW.30 cold-start `epoch_day = unix_ts / 86400` (24-год
//     гранулярність) і для freshness-перевірки (HMAC nonce window).
//   - Receiver має знати approx-таймштамп (свій soldier_unix_ts ± дрейф
//     <128 сек) щоб реконструювати full ts — тобто це **уточнення** local
//     drift'у, а не cold-start sync. Cold-start Soldier і досі чекає
//     beacon (FW.20 §1) або relay (FW.20-S2 #3).
//
// Wire-формат gossip-байта у normal-telemetry plaintext (ECB-блок 16 B):
//   Byte 0..3   DID
//   Byte 4..5   vcap_mv
//   Byte 6      temp
//   Byte 7      acoustic
//   Byte 8..9   delta_t
//   Byte 10     StatusByte (PANIC_FLAG_BIT==0 — це гарантія normal-frame'у)
//   Byte 11     TTL
//   Byte 12..13 firmware_version_id
//   Byte 14     [FW.20-S2#5] gossip_ts_lsb = (soldier_unix_ts & 0xFFu)  ← НОВЕ
//   Byte 15     PAD (резерв)
//
// Активація потребує: (а) hot-path виклик `Soldier_Pack_Gossip_Ts_Byte` у
// Phase 2 для normal-plaintext'у (1 рядок), (b) RX-гілка для застосування
// gossip'у — тільки коли source-Soldier також має recent beacon (потребує
// додаткового біта в payload або довіри до сусіда у тому ж кластері), (c)
// бекенд `TelemetryUnpackerService` буде ігнорувати байт 14 — він вже
// інертний у production (PAD=0). НЕ ламає FW.22 (acoustic) і SEC.10 (panic
// counter живе у byte 14..15 ЛИШЕ для panic_payload, normal буде використано).
#define GOSSIP_TS_PAYLOAD_OFFSET   14u   // байт 14 у normal-telemetry plaintext
#define GOSSIP_TS_MAX_DRIFT_SEC    127u  // ±128 секунд window (bytewise unwrap)

// Витягує LSB з unix_ts для embed'у у telemetry. Якщо Солдат ще не чув
// beacon (`unix_ts == 0`) — повертаємо 0 (бекенд інтерпретує як «no fresh
// gossip»). Чисто арифметична функція без побічних ефектів.
static inline uint8_t Soldier_Pack_Gossip_Ts_Byte(uint32_t unix_ts)
{
    return (uint8_t)(unix_ts & 0xFFu);
}

// Уточнюємо local_ts на основі gossip'у від сусіда. Інваріант: ми ВЖЕ маємо
// approximate ts (last beacon або попередній gossip), і drift від тоді не
// перевищує GOSSIP_TS_MAX_DRIFT_SEC. Якщо local_ts == 0 — Солдат у cold-boot
// і не довіряє байту gossip (треба beacon). Повертаємо refined_ts:
//
//   candidate_low = (local_ts & ~0xFFu) | gossip_lsb
//   if candidate_low > local_ts + 127u  → відкот на 256 (gossip був раніше
//                                          у попередньому 256-сек вікні)
//   if candidate_low + 127u < local_ts  → стрибок на 256 (gossip — у наступному)
//   else                                → candidate_low = refined
//
// Wrap-safe для unsigned modular arithmetic. Якщо різниця >127 в обидві
// сторони після вибору вікна — gossip недостовірний (стрибок >128 сек =
// сусід має ще старіший дрейф), повертаємо local_ts без змін.
// ⛔ [SEC.42] Календаря цей годинник сусіда НЕ пише — ні назад, ні вперед: байт LSB
// повторюється кожні 256 с, тож старий кадр декодується зсувом до ±127 с, а в CCM-ері він
// ще й AAD, якого сусід без ключа відправника не автентифікує. Безпечного вживання для
// календаря в нього немає: без локального UTC (local_ts = 0 → 0) доби він не несе, а з ним
// — підробний; Silken_Beacon_Commit він не годиться, бо та бере крок уперед як є.
static uint32_t Soldier_Try_Apply_Gossip_Ts(uint32_t local_ts, uint8_t gossip_lsb)
{
    if (local_ts == 0) return 0;  // cold-boot: gossip недостатньо

    uint32_t base       = local_ts & ~((uint32_t)0xFFu);
    uint32_t candidate  = base | (uint32_t)gossip_lsb;

    // Вибираємо найближчу кандидатку у 3 сусідніх 256-сек вікнах:
    // [base-256], [base], [base+256]. Беремо ту, що ближче до local_ts.
    uint32_t cand_prev  = candidate - 256u;
    uint32_t cand_next  = candidate + 256u;

    int32_t  diff_curr  = (int32_t)(candidate - local_ts);
    int32_t  diff_prev  = (int32_t)(cand_prev - local_ts);
    int32_t  diff_next  = (int32_t)(cand_next - local_ts);

    int32_t  abs_curr   = (diff_curr < 0) ? -diff_curr : diff_curr;
    int32_t  abs_prev   = (diff_prev < 0) ? -diff_prev : diff_prev;
    int32_t  abs_next   = (diff_next < 0) ? -diff_next : diff_next;

    uint32_t refined    = candidate;
    int32_t  best_abs   = abs_curr;
    if (abs_prev < best_abs) { refined = cand_prev; best_abs = abs_prev; }
    if (abs_next < best_abs) { refined = cand_next; best_abs = abs_next; }

    // Якщо навіть найближча кандидатка >127 сек від local — gossip undefined.
    if ((uint32_t)best_abs > GOSSIP_TS_MAX_DRIFT_SEC) return local_ts;
    return refined;
}

// [FW.21] Пульс крізь EMA — delta_t (проміжок між пробудженнями) і vcap (мВ VDDA). Сам фільтр живе в
// ../common/ema_filter.h (One-Home з host-тестами й серверним дзеркалом SEC.42 (б)); тут —
// лише його стан, що між пробудженнями спить у RTC: DR10 = delta_t × 100,
// DR12 = [valid | count | vcap × 10] (карта — docs/03_01 §2).
#include "../common/ema_filter.h"

SilkenEma soldier_ema = {0};

// =====================================================================
// === 1.12. FW.27-B · FW.68 Magic Re-Request — голос Солдата у бік Королеви ===
// =====================================================================
// Розкладка зойку 0x55 і будівники (тіло · сентинел печатки) — спільні з Королевою й
// host-тестами: ../common/ota_rerequest_wire.h. Коли саме зойкати — Фаза 4.5.

// [FW.68] Службові uplink-кадри (0x55 · 0x56 · 0x57) mesh-естафета не пересилає: байт
// 11 у них — не TTL (у зойку 0x55 це бітмап чанків 32..39), і декремент «TTL» мовчки
// псував би запит. Класифікація та сама, що в Королеви: маркер, а для 0x56/0x57 —
// маркер із магією.
static inline uint8_t Soldier_Is_Uplink_Control(const uint8_t p[16])
{
    return (uint8_t)(p[0] == OTA_REQ_MARKER ||
                     (p[0] == SYNC_REQ_MARKER && p[10] == SYNC_REQ_MAGIC_BYTE) ||
                     Device_Event_Is(p));
}

// =====================================================================
// === 1.13. FW.23 Печатка OTA (Ed25519) перед Flash ====================
// =====================================================================
// Розбір трейлера — Ota_Seal_Parse_Chunk (../common/ota_seal_wire.h); вердикт
// фіналізації (CRC32 · magic "RITE" · Ed25519-печатка ключем кластера) —
// Ota_Seal_Try_Finalize (../common/ota_seal.h). Обидва pure і спільні з host-тестом
// (firmware/test/test_soldier_logic.c), тож тест судить цей код, а не копію.
// ⚖️ founder 2026-10-05/06: печатка асиметрична — вузол тримає лише публічний ключ;
// доти тут жили HMAC-трейлер і K_ota, однакові на кожному вузлі кластера.

// [FW.23] Повне скидання збірки OTA — тіло, печатка, версія, лічильники.
// Єдине джерело: і deadlock-guard (чужий total), і успіх/відмова фіналізації
// кличуть його, щоб жодне поле (зокрема received_ota_version) не лишилось
// «брудним» між кампаніями.
static void Reset_Ota_Assembly(void) {
    memset(ota_chunk_received, 0, sizeof(ota_chunk_received));
    memset(received_ota_seal, 0, sizeof(received_ota_seal));
    received_ota_version       = 0;
    ota_chunks_received        = 0;
    ota_bytes_received         = 0;
    ota_total_chunks           = 0;
    ota_seal_segments_received = 0;
    ota_last_chunk_rx_tick     = 0;
    ota_total_mismatch_streak  = 0;
    ota_rereq_backoff          = 0;
}

// =====================================================================
// === 1.14. [FW.17 · 03_05 §2.5] Адресні команди Rails → Солдат (CCM) ===
// =====================================================================
// 0x9E ротацію ключа (FW.17) підписує Rails сесійним ключем САМЕ цього вузла;
// кадр і його відкриття —
// ../common/downlink_ccm{,_open}.h. Два такти, як у ратчета:
//   RX-вікно — лише відкриття (MIC, DID, DLFC); стан не змінюється;
//   КЕНОЗИС  — зміст, потім дія, і лише після її успіху DLFC у Flash-KV
//              (⚖️ 2026-09-29, at-least-once): невалідне тіло лічильника не
//              палить, а струм, що зник між дією й DLFC, дає повтор, не втрату.
#if DL_CCM_RX_ENABLED
#include "../common/downlink_ccm_open.h"

static uint32_t dl_last_dlfc   = 0; // RAM-кеш; істина — Flash-KV 0x12 (0 = жодної)
static uint8_t  dl_cmd_pending = 0; // відкрито у вікні, чекає КЕНОЗИСУ
static uint8_t  dl_cmd_op      = 0;
static uint32_t dl_cmd_dlfc    = 0;
static uint32_t dl_dlfc_settle = 0; // DLFC команди, чий ефект ще не в журналі; 0 = немає
static uint8_t  dl_cmd_body[DL_CCM_BODY_MAX];


// Опкод, чий приймач у цій збірці живий; решту кадрів навіть не відкриваємо.
static uint8_t Soldier_Dl_Opcode_Live(uint8_t op)
{
    return (uint8_t)(FW17_RATCHET_ENABLED && op == DL_CCM_OP_ROTATE_KEY);
}

static void MX_CRYP_Init(void); // повний прототип нижче — базова лінія після проходу
// RX-вікно: відкрити кадр сесійним ключем (KEYL / K_v). Відмова будь-якого
// роду — чужий DID, підробка, повтор — мовчить, як ефірний шум.
static void Soldier_Dl_Cmd_Receive(const uint8_t *frame, uint16_t len)
{
    if (len == 0u || !Soldier_Dl_Opcode_Live(frame[0])) return;
    uint32_t dlfc = 0;
    DlCcmResult r = Dl_Ccm_Open(&hcryp, aes_key, frame, len, tree_did,
                                dl_last_dlfc, dl_cmd_body, &dlfc);
    MX_CRYP_Init(); // ECB + KEYB назад (гоча 1), і на відмові теж
    if (r != DL_CCM_OK) return;
    dl_cmd_op      = frame[0];
    dl_cmd_dlfc    = dlfc;
    dl_cmd_pending = 1;
}

// DLFC у журнал — ПІСЛЯ того, як ефект команди вже записано (at-least-once,
// ⚖️ founder 2026-09-29, 03_05 §2.5). Струм, що зник між ними, лишає команду
// неспожитою, і перевиданий Rails той самий кадр застосується ще раз: 0x9E
// ідемпотентна (новий опкод мусить бути таким самим, перш ніж стане сюди), тож
// повтор нешкідливий, а втрата — ні. Невдалий запис
// DLFC — те саме: RAM-кеш не рухається, повтор прийметься.
static void Soldier_Dl_Persist_Dlfc(uint32_t dlfc)
{
    if (FlashKv_Put32(&soldier_kv, DL_CCM_KV_KEY_DLFC, dlfc)) dl_last_dlfc = dlfc;
}

// Для 0x9E ефект комітить блок FW.17 нижче в КЕНОЗИСІ, тож DLFC чекає його
// успіху тут і пишеться лише з його гілки успіху.
static void Soldier_Dl_Settle_Dlfc(void)
{
    if (dl_dlfc_settle == 0u) return;
    Soldier_Dl_Persist_Dlfc(dl_dlfc_settle);
    dl_dlfc_settle = 0u;
}

// КЕНОЗИС, першою дією. 0x9E лише виставляє dirty — блок FW.17 нижче в цьому ж
// КЕНОЗИСІ комітить її звичним шляхом і лише тоді записує DLFC
// (Soldier_Dl_Settle_Dlfc).
static void Soldier_Dl_Cmd_Commit(void)
{
    if (!dl_cmd_pending) return;
    dl_cmd_pending = 0;
    if (!soldier_kv_mounted) return; // без журналу DLFC немає й дії

    switch (dl_cmd_op) {
#if FW17_RATCHET_ENABLED
    case DL_CCM_OP_ROTATE_KEY: {
        uint16_t target = Dl_Cmd_Rotate_Target(dl_cmd_body);
        // replay / rollback / runaway-стрибок — як ефірний шум
        if (Key_Ratchet_Steps(lora_key_version, target) == 0u) return;
        lora_key_target_version = target;
        lora_key_version_dirty  = 1;
        dl_dlfc_settle          = dl_cmd_dlfc;
        return;
    }
#endif
    default:
        return;
    }
}
#endif // DL_CCM_RX_ENABLED

// === 2. РУДА СВІДОМОСТІ (Байт-код mruby) ===
// Вбудований контракт ери — committed-дзеркало mrbc, drift-gated (FW.46; регенерація:
// tools/firmware/gen_bytecode.sh · гейт: check_bytecode.py). ⚖️ [FW.66 S4] Ера має ВЛАСНИЙ
// контракт і власну точку входу: CCM — `ccm_state` (bio_contracts/ccm_contract.rb, 14 байт
// plaintext → байт статусу, без Лоренца), ECB — `calculate_state` (bio_contract.rb, Лоренц).
// Метаболічна формула в обох — одна (bio_contracts/metabolic_core.rb).
#if FW2_CCM_ENABLED
#include "../common/ccm_bytecode.h"
#define SOLDIER_EMBEDDED_CONTRACT ccm_bytecode
#else
#include "../common/lorenz_bytecode.h"
#define SOLDIER_EMBEDDED_CONTRACT lorenz_bytecode
#endif
#include "../common/flash_ota.h"  // [FW.52-г] OTA contract blob writer (host-tested logic)
#include "../common/ota_antirollback.h"  // [SEC.20] версійний anti-rollback приплив (Flash-KV 0x15)

/* USER CODE END PV */

/* Private function prototypes -----------------------------------------------*/
void SystemClock_Config(void);
static void MX_GPIO_Init(void);
static void MX_ADC_Init(void);
static void MX_IWDG_Init(void); // Ініціалізація IWDG
static void MX_RNG_Init(void);
static void MX_RTC_Init(void);
static void MX_SUBGHZ_Init(void);
static void MX_CRYP_Init(void); // Ініціалізація шифрування

// [HW.32] Руки BME280 потрібні трьом: CCM-кадру (байт vpd_index), бенч-POST `BME280_SELFTEST`
// (образ-самотест mini) і логеру П3 (температура біля рами, FW.70) — логер вмикає їх сам, бо образ без
// бенч-POST-ів (лік від тісноти Flash, 03_01 §12.4) інакше мовчки лишився б без температури.
// Один вираз на всі сайти — декларації тут, init у main(), тіла в glue плати. Дефолт гейта логера
// стоїть ТУТ, над виразом, що його читає: стань він нижче, увімкнений на місці логер зламав би збірку.
#ifndef FW70_LOGGER_ENABLED
#define FW70_LOGGER_ENABLED 0
#endif
// [FW.70 · SEC.15] Власний цикл логера на таймері пробудження RTC. ⚖️ founder 2026-12-23 «Писати за
// гейтом»: код є до плати, гейт у 0, доки стенд не доведе пробудження (03_01 §1.10; RUNBOOK §6,
// «Журнал логера на кремнії»). Лінкують його лише образи-докази soldier_lora_e5_cycle і …_cycle_lse.
#ifndef FW70_LOGGER_CYCLE_ENABLED
#define FW70_LOGGER_CYCLE_ENABLED 0
#endif
#if FW70_LOGGER_CYCLE_ENABLED && (!FW70_LOGGER_ENABLED || FW54_STANDBY_ENABLED)
#error "[FW.70] цикл логера живе лише в образі логера і лише в STOP2: половина пари вимірів — у RAM"
#endif
// [FW.49 · FW.70] Годинник логера від кварцу (LSE), а не від LSI: рішення — rtc_source.h, руки — MX_RTC_Init
// плати. Котрий поїде на дерево, скаже стенд; лінкує це лише образ-доказ soldier_lora_e5_cycle_lse.
#ifndef FW70_LOGGER_LSE_ENABLED
#define FW70_LOGGER_LSE_ENABLED 0
#endif
#if FW70_LOGGER_LSE_ENABLED && !FW70_LOGGER_CYCLE_ENABLED
#error "[FW.70] кварц — лише з власним циклом логера: зміна джерела стирає DR0..DR19, а в Солдата там база delta_t і лічильник кадрів"
#endif
// [FW.70 · ARCH.28] Стенд обривів запису (torn_bench.h): плата рве власний запис псом і звіряє, що вціліло.
// Лише образ soldier_lora_e5_torn, лише на стенді — він затирає журнал і Flash-KV.
#ifndef FW70_TORN_BENCH_ENABLED
#define FW70_TORN_BENCH_ENABLED 0
#endif
#if FW70_TORN_BENCH_ENABLED && (!FW70_LOGGER_ENABLED || FW70_LOGGER_CYCLE_ENABLED)
#error "[FW.70] стенд обривів — окремий образ на консолі логера, без його циклу"
#endif
#if FW2_CCM_ENABLED || defined(BME280_SELFTEST) || FW70_LOGGER_ENABLED
#define BME280_GLUE_ENABLED 1
#else
#define BME280_GLUE_ENABLED 0
#endif
#if BME280_GLUE_ENABLED
// [HW.32] Подих лісу — BME280 дає кадру CCM байт VPD. Сам замір живе в bme280.h (host-тест
// кличе той самий код); тут лише руки: три опси шини й ключ живлення. Шина в кожної плати
// своя (стенд mini — I2C2 на PB15/PA15, вузол — I2C1 на PB6/PB7, .ioc), тож тіло
// MX_I2C_Sense_Init і пін ключа BME280_PWR_* дає glue плати — ДО #include цього файлу.
#include "../common/bme280.h"
static void MX_I2C_Sense_Init(void);
I2C_HandleTypeDef hi2c_sense;
#ifndef BME280_I2C_ADDR_7BIT
#define BME280_I2C_ADDR_7BIT  0x76u  // SDO на GND; 0x77 — SDO на VDDIO (§6.2): адресу задає breakout
#endif
#define BME280_I2C_TIMEOUT_MS 10u
static int Bme280_Hal_Read(void *io, uint8_t reg, uint8_t *buf, uint16_t len)
{
  return HAL_I2C_Mem_Read((I2C_HandleTypeDef *)io, (uint16_t)(BME280_I2C_ADDR_7BIT << 1), reg,
                          I2C_MEMADD_SIZE_8BIT, buf, len, BME280_I2C_TIMEOUT_MS) == HAL_OK;
}
static int Bme280_Hal_Write(void *io, uint8_t reg, uint8_t val)
{
  return HAL_I2C_Mem_Write((I2C_HandleTypeDef *)io, (uint16_t)(BME280_I2C_ADDR_7BIT << 1), reg,
                           I2C_MEMADD_SIZE_8BIT, &val, 1u, BME280_I2C_TIMEOUT_MS) == HAL_OK;
}
static void Bme280_Hal_Delay(void *io, uint32_t ms) { (void)io; HAL_Delay(ms); }
static void Bme280_Hal_Power(void *io, int on)
{
  (void)io;
  HAL_GPIO_WritePin(BME280_PWR_GPIO_Port, BME280_PWR_Pin, on ? GPIO_PIN_SET : GPIO_PIN_RESET);
}
// Після збою шини: пауза дає майстрові дотягти байт до розтягування такту — лише там PE = 0 (його
// ставить HAL_I2C_Init) відпускає датчик, а не лишає його тримати SDA (RM0461 §32.4.7).
// ⚠️ Датчик, якого на постійному живленні застав посеред байта СКИД плати, цим не відпустити: без
// зняття живлення треба 9 тактів SCL (00_07 FW.70, подання про живлення BME280 на дереві).
volatile uint32_t g_bme280_bus_errors;   // повтор ховає збій шини — стенд (RUNBOOK 2.2б) вимагає тут 0
static void Bme280_Hal_Recover(void *io) { (void)io; g_bme280_bus_errors++; HAL_Delay(1u); MX_I2C_Sense_Init(); }
static const Bme280_Ops g_bme280_ops = { Bme280_Hal_Read, Bme280_Hal_Write, Bme280_Hal_Delay, Bme280_Hal_Recover };
#endif
#if defined(BME280_SELFTEST)
// [HW.32] Бенч-POST: один замір на старті тим самим Bme280_Sense, що й кадр, у слова, які
// firmware/scripts/bench/02_selftest_attest.py --bme читає через SWD (mode=UR). Вивід
// бенч-образу, не стан циклу (як g_ccm_selftest_failed): переписується на кожному старті.
// rc = 1 — POST не біг; 0 — BME280_OK; < 0 — код кроку, на якому впала остання спроба (bme280.h).
volatile int32_t g_bme280_post_rc = 1;
volatile int32_t g_bme280_post_t_centi;
volatile int32_t g_bme280_post_p_pa;
volatile int32_t g_bme280_post_rh_q10;
volatile int32_t g_bme280_post_vpd;
#endif

/* USER CODE BEGIN PFP */
void Trigger_Emergency_LoRa_TX(void);
void Write_OTA_Contract_To_Flash(const uint8_t* data, uint16_t size, uint32_t version);

// [FW.1 + ARCH.42] Завантаження LoRa AES-128 ключа з Protected Flash Sector.
// Викликається в main() ПЕРЕД MX_CRYP_Init().
static void Load_AES_Key(void);

// [FW.2 (в)] Cluster control-plane KEYB — викликається в main() ПІСЛЯ
// Load_AES_Key (fallback читає K0) і ПЕРЕД MX_CRYP_Init (амбієнт = bcast).
static void Load_Broadcast_Key(void);

// [SEC.11 / FW.30] Завантаження Lorenz K_seed з Protected Flash Sector.
// Викликається в main() при ініціалізації. K_seed використовується для
// cold-start деривації (x₀,y₀,z₀) через HMAC-SHA256.
#if !FW2_CCM_ENABLED  // [FW.66 (Б) · S5] CCM-збірка K_seed не читає
static void Load_Lorenz_Seed(void);
#endif
static void Load_Ota_Seal_Pubkey(void);  // [FW.23] Прочитати публічний ключ печатки OTA з Flash
static void Load_Node_Role(void);  // [ARCH.27] Прочитати роль вузла з Flash

// [SEC.11 / FW.30] Деривація початкового стану Лоренца при cold-start
// (VBAT loss → DR19 != LORENZ_STATE_MAGIC). Використовує K_seed з Flash
// + epoch_day (UTC unix_time / 86400). Дзеркало firmware/test/test_seed_derivation.c.
#if !FW2_CCM_ENABLED  // [FW.66 (Б)] CCM-збірка Лоренца не рахує
static void Derive_Cold_Start_State(float *x0, float *y0, float *z0);
#endif
static uint32_t Wall_Seconds_Now(void);          // [FW.49 S1] RTC-календар → unix-секунди
static void Wall_Calendar_Set(uint32_t unix_ts); // [FW.49 S1] beacon-UTC → RTC-календар
static void Silken_Rtc_Resync(void);             // [FW.49 · FW.54] тіньові регістри календаря — до читання
#if !FW54_STANDBY_ENABLED
static void Soldier_Stop2_Prepare(void);         // [FW.54 · FW.70] чого вимагає вхід у Stop 2, а HAL не робить
static void Soldier_Stop2_Enter(void);
#endif
// [SEC.42] Шов календаря для Silken_Beacon_Commit (wall_time.h): запис судить перечитування.
static const SilkenCalendarOps soldier_calendar_ops = { Wall_Seconds_Now, Wall_Calendar_Set };
/* USER CODE END PFP */

/* Private user code ---------------------------------------------------------*/
/* USER CODE BEGIN 0 */

// [FW.52-г] Запис зібраного OTA-байткоду у contract-сторінку Flash, щоб boot
// magic-check (RITE @ MRUBY_CONTRACT_FLASH_ADDR) завантажив його наступним reset'ом.
// Чиста логіка (erase + dw-program + контрольне слово + magic-dw ОСТАННІМ + перечитування) живе у
// flash_ota.c (host-тести test_flash_ota.c). Тут — лише HAL-фаза (HAL_FLASH),
// що компілюється/виконується на STM32 bench. MRUBY_CONTRACT_FLASH_ADDR=0x0803F000
// = сторінка OTA_CONTRACT_PAGE (126).
_Static_assert(FLASH_BASE + OTA_CONTRACT_PAGE * FLASH_PAGE_SIZE == MRUBY_CONTRACT_FLASH_ADDR,
               "OTA_CONTRACT_PAGE (flash_ota.h) мусить бути сторінкою MRUBY_CONTRACT_FLASH_ADDR");
static int Ota_Hal_Erase(void *io, uint8_t page)
{
    (void)io;
    if (page != OTA_CONTRACT_PAGE) return 0;   // ця обв'язка стирає лише сторінку контракту (старт кличе її сам)
    FLASH_EraseInitTypeDef ei = { .TypeErase = FLASH_TYPEERASE_PAGES, .Page = page, .NbPages = 1 };
    uint32_t page_err = 0;
    HAL_FLASH_Unlock();
    __HAL_FLASH_CLEAR_FLAG(FLASH_FLAG_SR_ERRORS);   // чужий слід не валить цю операцію (як у журналу логера)
    HAL_StatusTypeDef st = HAL_FLASHEx_Erase(&ei, &page_err);
    HAL_FLASH_Lock();
    return (st == HAL_OK && page_err == 0xFFFFFFFFu) ? 1 : 0;
}

static int Ota_Hal_Program(void *io, uint32_t byte_off, uint64_t v)
{
    (void)io;
    return Silken_Flash_Program_Dw(MRUBY_CONTRACT_FLASH_ADDR + byte_off, v);
}

static uint64_t Ota_Hal_Read(void *io, uint32_t byte_off)
{
    (void)io;
    return Silken_Flash_Read_Dw(MRUBY_CONTRACT_FLASH_ADDR + byte_off); // ECCD → 0 (flash_eccd.h)
}

static const FlashKvOps g_ota_flash_ops = { Ota_Hal_Read, Ota_Hal_Program, Ota_Hal_Erase };

// Тіло forward-declared (вище) Write_OTA_Contract_To_Flash. На host-тестах
// soldier-логіки натомість лінкується порожній hal_mock-стаб (main.c не
// компілюється на хості) — реальний запис іде лише на MCU.
_Static_assert(sizeof ota_buffer <= FLASH_PAGE_SIZE - OTA_CONTRACT_TRAILER_BYTES,
               "тіло OTA мусить лишати місце контрольному слову сторінки (flash_ota.h)");

// [SEC.20] Дозвіл на спробу запису: пес — перед кожною (очікування HAL — до 1 с на операцію), а
// повтор — лише за живої шини: під порогом PVD друга спроба рвала б сторінку так само, як перша.
static uint32_t Soldier_Dr0_Word(void);
static int Ota_Write_May_Try(void *ctx, uint8_t attempt)
{
    (void)ctx;
    HAL_IWDG_Refresh(&hiwdg);
    return attempt == 0u || !__HAL_PWR_GET_FLAG(PWR_FLAG_PVDO);
}

// Результат свідомо не читаємо: викликач палить версію й скидається за будь-якого (03_06 §4), а чи
// лягла сторінка, скаже старт — тією самою перевіркою.
void Write_OTA_Contract_To_Flash(const uint8_t *data, uint16_t size, uint32_t version)
{
    // Збої старого контракту новому не спадають. ДО запису сторінки: брауноут одразу після неї лишив би
    // новому чужий лічильник, а викликач скидає плату раніше за Фазу 5.
    ota_vm_error_streak = 0;
    HAL_RTCEx_BKUPWrite(&hrtc, RTC_BKP_DR0, Soldier_Dr0_Word());
    (void)Flash_Contract_Install(&g_ota_flash_ops, (void *)0, FLASH_PAGE_SIZE, &silken_flash_eccd_hits,
                                 data, size, version, Ota_Write_May_Try, (void *)0);
}

// ════════════════════════════════════════════════════════════════════════
// [FW.70] ЛОГЕР П3 — журнал у внутрішній Flash mini + консоль UART
// ════════════════════════════════════════════════════════════════════════
// Журнал і консоль — чисті заголовки (host-тест `make -C firmware/test logger_journal`); тут
// лише руки: Flash-опси журналу, консоль на USART2 і крок старту в main(). Гейт вмикають
// образ логера mini і його гейтований близнюк (firmware/CMakeLists.txt); плата вузла журналу не несе — там сторінки 104-121
// можуть бути кодом. Цикл запису на період WUT — за гейтом FW70_LOGGER_CYCLE_ENABLED, нижче. Дефолти
// обох гейтів — над виразом гейта BME280 (вище), бо той читає гейт логера.
#if FW70_LOGGER_ENABLED
#include "../common/logger_journal.h"
#if FW70_LOGGER_CYCLE_ENABLED
#include "../common/rtc_source.h"
// [FW.49] Від чого йдуть секунди журналу — останнє поле `#S`. Читаємо самі регістри, не RAM: ознаку відмови
// кварцу (DR17 — мапа 03_01 §2) міг лишити й інший образ на цій платі.
static uint8_t Soldier_Rtc_Source(void)
{
    return Silken_Rtc_Source(READ_BIT(RCC->BDCR, RCC_BDCR_RTCSEL) >> RCC_BDCR_RTCSEL_Pos,
                             HAL_RTCEx_BKUPRead(&hrtc, RTC_BKP_DR17));
}
#define LOGC_CLOCK_SOURCE Soldier_Rtc_Source
#endif
#include "../common/logger_console.h"
#include "../common/pot_dendro.h"
#include "../common/logger_measure.h"   // шов датчики → вимір → запис; каденс і число сторінок
// Розміщення (03_01 §2.3): 18 сторінок під Flash-KV — 104-121. Ту саму межу тримають лінкер-
// карта mini (образ кінчається перед 0x08034000: LENGTH і ASSERT) і MPU-розкладка логера
// (записувані рівно 104-127; діє, коли MPU увімкнено — SEC.21, сьогодні лише gated-близнюк) —
// обидві звіряються з цими числами нижче.
#define LOGGER_JOURNAL_FIRST_PAGE (FLASH_KV_FIRST_PAGE - LOGGER_JOURNAL_PAGES)
#define LOGGER_JOURNAL_BASE_ADDR  (FLASH_BASE + LOGGER_JOURNAL_FIRST_PAGE * FLASH_PAGE_SIZE)
#define LOGGER_JOURNAL_PAGE_DWS   (FLASH_PAGE_SIZE / 8u)
#define LOGGER_CONSOLE_IDLE_MS    5000u    // вікно на старті, якщо ніхто нічого не шле
#define LOGGER_CONSOLE_ACTIVE_MS  60000u   // після кожного байта — стільки ще слухати
#define LOGGER_CONSOLE_MAX_MS     600000u  // і не довше за це загалом: потік байтів не тримає логер
#define LOGGER_UART_TX_TIMEOUT_MS 100u
_Static_assert(LOGGER_JOURNAL_FIRST_PAGE == SEC21_MPU_LOGGER_FIRST_RW_PAGE,
               "[FW.70] журнал мусить починатись там, де MPU образу логера відкриває запис");
_Static_assert(LOGGER_JOURNAL_BASE_ADDR == 0x08034000UL,
               "[FW.70] журнал зсунувся — зсунь і кінець образу в stm32wle5jc_soldier.ld (LENGTH + ASSERT)");

// Застарілий прапорець помилки у FLASH->SR (з будь-якого джерела поза цією операцією) HAL
// читає як провал НАСТУПНОЇ операції й не виконує її (FLASH_WaitForLastOperation на вході):
// журналові це коштувало б сторінку ємності на стиранні чи дірку на записі за кожним таким
// стартом — тож прапорці гасяться перед кожною операцією. Межі — захист сусіда згори (Flash-KV).
static uint64_t Logger_ReadDw(void *io, uint32_t byte_off)
{
    (void)io;
    return Silken_Flash_Read_Dw(LOGGER_JOURNAL_BASE_ADDR + byte_off); // ECCD → 0 = «#X» у дампі (flash_eccd.h)
}

static int Logger_ProgramDw(void *io, uint32_t byte_off, uint64_t v)
{
    (void)io;
    if (byte_off >= LOGGER_JOURNAL_PAGES * FLASH_PAGE_SIZE) return 0;
    return Silken_Flash_Program_Dw(LOGGER_JOURNAL_BASE_ADDR + byte_off, v);
}

static int Logger_ErasePage(void *io, uint8_t page)
{
    (void)io;
    if (page >= LOGGER_JOURNAL_PAGES) return 0;
    FLASH_EraseInitTypeDef ei = { .TypeErase = FLASH_TYPEERASE_PAGES,
                                  .Page = LOGGER_JOURNAL_FIRST_PAGE + page, .NbPages = 1 };
    uint32_t page_err = 0;
    HAL_FLASH_Unlock();
    __HAL_FLASH_CLEAR_FLAG(FLASH_FLAG_SR_ERRORS);
    HAL_StatusTypeDef st = HAL_FLASHEx_Erase(&ei, &page_err);
    HAL_FLASH_Lock();
    return (st == HAL_OK && page_err == 0xFFFFFFFFu) ? 1 : 0;
}

static const LogJOps logger_journal_ops = { Logger_ReadDw, Logger_ProgramDw, Logger_ErasePage };
static LogJ logger_journal;   // RAM-стан журналу — 03_01 §2.3.1 ⊕ «Логер П3»

// Консоль — USART2 (mini: PA2 TX2 · PA3 RX2, 115200 8N1); тіло ініції дає glue плати.
// 1 = готово. Без Error_Handler: крок стоїть до ключів, і скид на відмові UART дав би петлю,
// а журнал мусить писати й без консолі.
static int MX_Console_Uart_Init(void);
UART_HandleTypeDef huart_console;

static uint32_t Logger_Con_Now(void *io) { (void)io; return Wall_Seconds_Now(); }
static void Logger_Con_Emit(void *io, const char *s, size_t n)
{
    (void)io;
    HAL_IWDG_Refresh(&hiwdg);   // дамп кільця на 115200 — ≈ 20 с, а пес чекає ≈ 32 с
    (void)HAL_UART_Transmit(&huart_console, (const uint8_t *)s, (uint16_t)n, LOGGER_UART_TX_TIMEOUT_MS);
}
// Датчик дендрометра пілота (pot_dendro.h): пін збудження й два канали АЦП дає glue плати —
// POT_EXC_* · POT_WIPER_ADC_CHANNEL · POT_EXC_ADC_CHANNEL, ДО #include цього файлу; init — MX_Pot_Init.
static void MX_Pot_Init(void);

// Сума n вибірок одного каналу: канал — на ранг 1 явно (як Soldier_Adc_Read нижче), АЦП лишається
// ввімкненим між вибірками (повторний HAL_ADC_Start лише ставить ADSTART) і вимикається в кінці.
// Живе лише в дужці Logger_Measure (гоча firmware #32): конфігурацію щоразу ставить Power_Up.
static int Logger_Adc_Sum(uint32_t channel, uint16_t n, uint32_t *sum)
{
    ADC_ChannelConfTypeDef ch = {0};
    ch.Channel      = channel;
    ch.Rank         = ADC_REGULAR_RANK_1;
    ch.SamplingTime = ADC_SAMPLINGTIME_COMMON_1;
    if (HAL_ADC_ConfigChannel(&hadc, &ch) != HAL_OK) return 0;
    uint32_t s = 0;
    int ok = 1;
    for (uint16_t i = 0; i < n && ok; i++) {
        ok = HAL_ADC_Start(&hadc) == HAL_OK && HAL_ADC_PollForConversion(&hadc, 10) == HAL_OK;
        if (ok) s += HAL_ADC_GetValue(&hadc);
    }
    HAL_ADC_Stop(&hadc);
    if (ok) *sum = s;   /* на відмові — нічого: часткова сума виглядала б виміром (контракт PotDendroOps) */
    return ok;
}

static void Pot_Hal_Power(void *io, int on)
{
    (void)io;
    HAL_GPIO_WritePin(POT_EXC_GPIO_Port, POT_EXC_Pin, on ? GPIO_PIN_SET : GPIO_PIN_RESET);
}
static void Pot_Hal_Delay(void *io, uint32_t ms) { (void)io; HAL_Delay(ms); }
static int Pot_Hal_Sum(void *io, uint8_t ch, uint16_t n, uint32_t *sum)
{
    (void)io;
    return Logger_Adc_Sum(ch == POT_CH_WIPER ? POT_WIPER_ADC_CHANNEL : POT_EXC_ADC_CHANNEL, n, sum);
}
static const PotDendroOps logger_pot_ops = { Pot_Hal_Power, Pot_Hal_Delay, Pot_Hal_Sum };

// Один вимір логера: датчик дендрометра й температура біля рами. Кличуть його консоль (M — рядок
// для домашнього стенда, журналу не торкається) і, за гейтом, цикл на період WUT — той кладе його в
// журнал через LogM_Record (logger_measure.h), і мовчазний датчик лягає як NA.
// Дужка аналогу — тут, а не в того, хто кличе: на дереві Stop 2 скидає АЦП, і калібрується він
// перед кожним виміром, а код калібрування цілий — зсув нуля може скакнути на крок від виміру до
// виміру. Стенд мусить бачити цей крок у своїй σ, тож M міряє рівно тим шляхом, що й цикл.
static void Soldier_Adc_Power_Up(void);
static void Soldier_Adc_Power_Down(void);
static void Logger_Measure(void *io, LogCMeas *m)
{
    (void)io;
    PotDendroReading pr;
    Soldier_Adc_Power_Up();
    PotDendro_Sense(&logger_pot_ops, NULL, &pr);
    Soldier_Adc_Power_Down();
    Bme280_Reading br;
    MX_I2C_Sense_Init();   // Stop 2 скидає I2C2 (гоча firmware #33), і попередній вимір лишив його погашеним
    Bme280_Sense(&g_bme280_ops, &hi2c_sense, Bme280_Hal_Power, &br);
    __HAL_I2C_DISABLE(&hi2c_sense);
    LogM_From_Sensors(m, &pr, &br);
}

// Запис календаря консоллю свідомо НЕ підʼєднано (set_time = NULL → T відповідає ERR): календар —
// база delta_t, і крок годинника повз Silken_Beacon_Commit дав би вигаданий delta_t, а консоль
// стоїть ще до відновлення бази з DR1 (гейт — tools/firmware/check_sec42_calendar.py). Логер його
// не пише: UTC журналу дають якорі зчитування (⚖️ 03_01 §12.4, firmware/scripts/bench/08_logger_readout.py).
static const LogCOps logger_console_ops = { Logger_Con_Now, NULL, Logger_Con_Emit, Logger_Measure };

// Крок старту логера — ДО ключів: плата без конвеєра (сторінка ключа порожня) скидається в
// Load_AES_Key, і крок після нього не настав би ніколи. Якір BOOT лише заряджається (ляже
// з першою парою вимірів старту), тож петля скидів, коротша за каденс, журналу не торкається. Вікно
// консолі — лише на справжньому старті: пробудження зі Standby теж скид, але не подія, а
// логера під Standby немає (половина пари живе в RAM — firmware #22; образ mini спить у STOP2).
static void Logger_Boot(uint8_t from_standby, uint8_t reset_cause)
{
    // Аналог від MX_ADC_Init гасне першим: далі АЦП живе лише в дужці Logger_Measure, тож і
    // перший сон циклу логера, що стане одразу за вікном, застане його погашеним (гоча firmware #32).
    Soldier_Adc_Power_Down();
    (void)LogJ_Mount(&logger_journal, &logger_journal_ops, NULL,
                     LOGGER_JOURNAL_PAGE_DWS, LOGGER_JOURNAL_PAGES, LOGGER_CADENCE_MIN);
    if (from_standby) return;
    LogJ_Arm_Boot(&logger_journal, reset_cause, Silken_Wall_Is_Utc(Wall_Seconds_Now()));

    if (!MX_Console_Uart_Init()) { (void)HAL_UART_DeInit(&huart_console); return; }
    LogC_Status(&logger_journal, &logger_console_ops, NULL);   // банер: вікно відкрито
    LogCLine line = {0};
    const uint32_t opened = HAL_GetTick();
    uint32_t deadline = opened + LOGGER_CONSOLE_IDLE_MS;
    while ((int32_t)(HAL_GetTick() - deadline) < 0 && HAL_GetTick() - opened < LOGGER_CONSOLE_MAX_MS) {
        HAL_IWDG_Refresh(&hiwdg);
        uint8_t c;
        if (HAL_UART_Receive(&huart_console, &c, 1u, 50u) != HAL_OK) continue;
        deadline = HAL_GetTick() + LOGGER_CONSOLE_ACTIVE_MS;
        if (LogC_Feed(&line, (char)c) &&
            LogC_Exec(&logger_journal, &logger_console_ops, NULL, &line) == LOGC_QUIT) break;
    }
    (void)HAL_UART_DeInit(&huart_console);   // консоль живе лише у вікні
}

#if FW70_LOGGER_CYCLE_ENABLED
#include "../common/logger_run.h"   // порядок тіка — host-тест logger_journal
#include "../common/wut.h"

// [SEC.15] ЄДИНИЙ писач WUTR: пише рівно той період, який дістав (зсув періоду — арифметика циклу
// Солдата ДО виклику, гоча firmware #34; у логера його немає). Дозвіл запису в домен RTC відкриваємо
// тут самі: main() робить це після ключів, а цикл логера стоїть до них. WUTOCLR = 0 — прапорець
// гасить обробник нижче. 1 — таймер тікає; на відмові HAL цього ніхто не обіцяє, і спати не можна.
static uint8_t Soldier_Wut_Arm(uint32_t period_s)
{
    uint32_t counter;
    if (!Silken_Wut_Counter(period_s, &counter)) return 0u;
    HAL_PWR_EnableBkUpAccess();
    HAL_NVIC_SetPriority(RTC_WKUP_IRQn, 1, 0);   // нижче за PVD (0)
    HAL_NVIC_EnableIRQ(RTC_WKUP_IRQn);
    return (HAL_RTCEx_SetWakeUpTimer_IT(&hrtc, counter, RTC_WAKEUPCLOCK_CK_SPRE_16BITS, 0u) == HAL_OK) ? 1u : 0u;
}
// Вектор — тут, не в .ioc: у вендорному стартапі він слабкий псевдонім Default_Handler, тобто
// вічної петлі. Обробник HAL гасить WUTF; будити більше нічого.
void RTC_WKUP_IRQHandler(void) { HAL_RTCEx_WakeUpTimerIRQHandler(&hrtc); }

static void Logger_Cycle_Dog(void *io) { (void)io; HAL_IWDG_Refresh(&hiwdg); }
static uint8_t Logger_Cycle_Arm(void *io, uint32_t period_s) { (void)io; return Soldier_Wut_Arm(period_s); }
static void Logger_Cycle_Sleep(void *io)
{
    (void)io;
    Soldier_Stop2_Enter();
}
static void Logger_Cycle_Wait(void *io, uint32_t s) { (void)io; HAL_Delay(s * 1000u); }
// Поля — іменами: dog і sleep мають один тип, і переставлену пару компілятор пропустив би.
static const LogRunOps logger_run_ops = {
    .dog = Logger_Cycle_Dog,     .now = Logger_Con_Now,         .measure = Logger_Measure,
    .arm = Logger_Cycle_Arm,     .sleep = Logger_Cycle_Sleep,   .wait = Logger_Cycle_Wait };

// Не повертається: ключів, грошового циклу й рефлексу PVD образ логера не бачить (⚖️ 03_01 §12.4).
__attribute__((noreturn)) static void Logger_Run(void)
{
    HAL_RNG_DeInit(&hrng);   // потрібен був лише канарці на старті; у сні він тягне струм
    LogRun run;
    LogRun_Init(&run);
    for (;;) LogRun_Tick(&run, &logger_journal, &logger_run_ops, NULL);
}
#endif // FW70_LOGGER_CYCLE_ENABLED

#if FW70_TORN_BENCH_ENABLED
#include "../common/torn_bench.h"
// Стан — DR8..DR15: до циклу Солдата, який там тримає своє (мапа 03_01 §2), цей образ не доходить, а втрата живлення їх стирає.
// Регістри — поіменно: так їх лічить гейт SEC.42.
static void Torn_Save(void *io, const Torn *t)
{
    (void)io;
    uint32_t w[8];
    memcpy(w, t, sizeof w);
    HAL_RTCEx_BKUPWrite(&hrtc, RTC_BKP_DR8,  w[0]);
    HAL_RTCEx_BKUPWrite(&hrtc, RTC_BKP_DR9,  w[1]);
    HAL_RTCEx_BKUPWrite(&hrtc, RTC_BKP_DR10, w[2]);
    HAL_RTCEx_BKUPWrite(&hrtc, RTC_BKP_DR11, w[3]);
    HAL_RTCEx_BKUPWrite(&hrtc, RTC_BKP_DR12, w[4]);
    HAL_RTCEx_BKUPWrite(&hrtc, RTC_BKP_DR13, w[5]);
    HAL_RTCEx_BKUPWrite(&hrtc, RTC_BKP_DR14, w[6]);
    HAL_RTCEx_BKUPWrite(&hrtc, RTC_BKP_DR15, w[7]);
}

// Стан минулого старту → чий це скид. Кличуть ДО пса: кожен старт, що зависне далі, розбудить уже він, і наступний
// мусить застати в регістрах TORN_BOOT. Доступ до них відкриваємо самі — MX_RTC_Init ще попереду. 1 — прогін новий.
static uint8_t Torn_Enter(Torn *t, uint8_t reset_cause)
{
    extern const uint8_t _sidata, _sdata, _edata;   // лінкер-карта: образ — від FLASH_BASE до кінця .data
    const uint32_t image_bytes = (uint32_t)&_sidata - FLASH_BASE + ((uint32_t)&_edata - (uint32_t)&_sdata);
    __HAL_RCC_RTCAPB_CLK_ENABLE();
    HAL_PWR_EnableBkUpAccess();
    const uint32_t w[8] = { HAL_RTCEx_BKUPRead(&hrtc, RTC_BKP_DR8),  HAL_RTCEx_BKUPRead(&hrtc, RTC_BKP_DR9),
                            HAL_RTCEx_BKUPRead(&hrtc, RTC_BKP_DR10), HAL_RTCEx_BKUPRead(&hrtc, RTC_BKP_DR11),
                            HAL_RTCEx_BKUPRead(&hrtc, RTC_BKP_DR12), HAL_RTCEx_BKUPRead(&hrtc, RTC_BKP_DR13),
                            HAL_RTCEx_BKUPRead(&hrtc, RTC_BKP_DR14), HAL_RTCEx_BKUPRead(&hrtc, RTC_BKP_DR15) };
    memcpy(t, w, sizeof *t);
    const uint8_t fresh = Torn_Start(t, Torn_Build((const uint32_t *)FLASH_BASE, image_bytes / 4u), reset_cause);
    Torn_Save(NULL, t);
    return fresh;
}

// Далі коло стенда: звірка після обриву → рядок → короткий пес → запис без упину. Останнє коло лишає звичайну
// консоль логера: `D` віддає журнал, що пережив усі обриви.
__attribute__((noreturn)) static void Torn_Run(Torn *t, uint8_t fresh, uint8_t reset_cause)
{
    TornScan s;
    (void)LogJ_Mount(&logger_journal, &logger_journal_ops, NULL,
                     LOGGER_JOURNAL_PAGE_DWS, LOGGER_JOURNAL_PAGES, TORN_CAD_MIN);
    (void)FlashKv_Mount(&soldier_kv, &soldier_kv_ops, NULL, LOGGER_JOURNAL_PAGE_DWS);   // відмову судить Torn_Judge: записів не знайде
    Torn_Judge(t, fresh, &logger_journal, &soldier_kv, &silken_flash_eccd_nmi, &s);
    Torn_Save(NULL, t);
    if (MX_Console_Uart_Init()) {
        char line[TORN_FORMAT_CAP];
        Logger_Con_Emit(NULL, line, Torn_Format(line, t, &s));
    }
    (void)HAL_UART_DeInit(&huart_console);
    while (t->tears >= TORN_TARGET) Logger_Boot(0u, reset_cause);

    // Строк випадковий, а рахує його LSI: фаза укусу не залежить від фази запису. Найкоротша серія вміщує два
    // стирання (по 24.5 мс — DS13105 Table 66) і за найшвидшого LSI, інакше й справне сховище не встигло б записати свого мінімуму (TORN_WROTE).
    uint32_t r = 0, n = t->n_ok;
    (void)HAL_RNG_GenerateRandomNumber(&hrng, &r);
    LogJ_Arm_Boot(&logger_journal, reset_cause, 0u);
    t->phase = TORN_ARMED;
    Torn_Save(NULL, t);
    hiwdg.Init.Prescaler = IWDG_PRESCALER_4;
    hiwdg.Init.Reload    = 512u + (r & 0x3FFu);
    (void)HAL_IWDG_Init(&hiwdg);
    for (;;) Torn_Step(t, &n, &logger_journal, &soldier_kv, Torn_Save, NULL);
}
#endif // FW70_TORN_BENCH_ENABLED
#endif // FW70_LOGGER_ENABLED

// [FW.46 Шлях A] Прототипи radio-колбеків для events-реєстрації в main():
// тіла живуть унизу файла (ISR-зона), Semtech-драйвер кличе їх через таблицю.
void OnRxDone(uint8_t *payload, uint16_t size, int16_t rssi, int8_t snr);
#if ARCH26_CAD_ENABLED
void OnCadDone(bool channelActivityDetected);  // ARCH.26 L3 — гейт дзеркалить дефініцію `OnCadDone` + реєстрацію
#endif

// [SEC.21] MPU: NX-stack + RO-code (розкладка/математика — mpu_regions.h).
// #ifndef — щоб hal_check_ccm міг зібрати гілку `-DSEC21_MPU_ENABLED=1`
// проти справжнього CMSIS, не чіпаючи бойового дефолту 0. АКТИВАЦІЯ (реальний
// MemManage-trap) bench-gated: QEMU mps2 MPU не моделює вірогідно.
#ifndef SEC21_MPU_ENABLED
#define SEC21_MPU_ENABLED 0
#endif
#if SEC21_MPU_ENABLED
static void Silken_Mpu_Apply(void)
{
    MpuRegionWord regions[3];
    Mpu_Build_Region_Table_For(regions, FW70_LOGGER_ENABLED); // [FW.70] у логера записуваний і журнал
    MPU->CTRL = 0u; // програмуємо з вимкненим MPU
    for (uint32_t i = 0; i < 3u; i++) {
        MPU->RBAR = regions[i].rbar; // VALID-біт несе номер регіону
        MPU->RASR = regions[i].rasr;
    }
    // PRIVDEFENA — фонова мапа периферії/System (код повністю privileged);
    // HFNMIENA=0 — у HardFault/NMI MPU спить: canary-варта пише TAMP без trap'а.
    MPU->CTRL = MPU_CTRL_PRIVDEFENA_Msk | MPU_CTRL_ENABLE_Msk;
    SCB->SHCSR |= SCB_SHCSR_MEMFAULTENA_Msk; // окремий вектор (тіло — board-freeze .ioc)
    __DSB();
    __ISB();
}
#endif

// [SEC.21] Власна варта канарки замість newlib'ової. Strong-символи цього TU
// перекривають libc_a-stack_protector.o (архів лінкується ліниво — member не
// витягується, конфлікту немає). Дефолт newlib: guard = 0x00000000 (.bss,
// __stack_chk_init ніхто не кличе) і fail → abort → вічний wfi-hang без сліду.
// Компайл-тайм значення guard'а живе лише до HRNG-сіву в main().
uintptr_t __stack_chk_guard = CANARY_GUARD_LAST_RESORT;

__attribute__((noreturn)) void __stack_chk_fail(void)
{
    // Канарка мертва — кадр стека переписано (LoRa-RX/AT-парсери жують
    // untrusted байти ДО MIC-чеку; це потенційний слід атаки). Стеку більше
    // не віримо: мінімум рухів, прямі регістри без HAL-хендлів.
    // DBP ідемпотентно (fail міг статись до main-init), слід у DR0[10],
    // негайне перевтілення — замість hang'у чекати ласки Сторожового Пса.
    SET_BIT(PWR->CR1, PWR_CR1_DBP);
    TAMP->BKP0R |= ((uint32_t)CANARY_TRIP_MASK << CANARY_TRIP_DR0_SHIFT);
    NVIC_SystemReset();
    for (;;) { } // недосяжно: заспокоює noreturn-аналіз
}

// ════════════════════════════════════════════════════════════════════════
// [FW.59] RESET-CAUSE: чому Солдат перевтілився (diag[7..5] CCM-кадру wire-rev2.2)
// ════════════════════════════════════════════════════════════════════════
// Маркер HardFault'а: наш handler виходить через NVIC_SystemReset, тобто в кремнії лишає
// той самий SFTRSTF, що й штатний ребут, — розрізняє їх лише RAM поза зоною обнулення.
// Секцію дає лінкер-карта образу (stm32wle5jc_soldier.ld), а її ASSERT валить лінк, якщо
// маркер ліг поза неї; тому символ глобальний — статичного лінкер-скрипт не бачить.
SILKEN_NOINIT volatile uint32_t soldier_fault_marker;

// Причина останнього СПРАВЖНЬОГО ребуту — стан, який несе кожен кадр. Під Standby
// переживає пробудження в DR0[13:11] (soldier_dr0.h), бо пробудження теж є скидом.
static uint8_t soldier_reset_cause = SILKEN_RESET_UNKNOWN;

// Справжній HardFault замість вендорного Default_Handler: той крутить вічний цикл, і через
// ≈ 32 с вузол кусав пес — тобто HardFault читався б як IWDG, «завис головний цикл», а це вже
// підміна причини, не її відсутність. (MemManage під SEC21_MPU_ENABLED досі падає в
// Default_Handler — тіло MemManage є board-freeze-рішенням SEC.21, не цього зрізу; NMI має власний
// обробник у common/flash_eccd.h: у вікні перевіреного читання Flash — повернення, поза ним — та
// сама петля до пса.) Тіло мінімальне: стек у fault-контексті може бути
// зіпсований, тож один запис у RAM і скид.
__attribute__((noreturn)) void HardFault_Handler(void)
{
    soldier_fault_marker = SILKEN_RESET_FAULT_MAGIC;
    NVIC_SystemReset();
    for (;;) { } // недосяжно: заспокоює noreturn-аналіз
}

// Слово DR0 зі стану в RAM — єдиний вираз для всіх писачів регістра (soldier_dr0.h).
static uint32_t Soldier_Dr0_Word(void)
{
    SoldierDr0 dr0 = {
        .panic_counter   = panic_frame_counter,
        .contract_open   = contract_window_open,
        .reset_cause     = soldier_reset_cause,
        .canary_tripped  = canary_tripped,
        .vm_err_streak   = ota_vm_error_streak,
        .acoustic_events = acoustic_events,
    };
    return Soldier_Dr0_Pack(&dr0);
}

// [SEC.20] Вікно контракту: DR0[14] стоїть рівно доти, доки біжить його байткод (завантаження й
// коло Фази 3 разом із GC). Скид усередині лишає біт, і старт лічить збій (contract_guard.h).
static void Soldier_Contract_Window(uint8_t open)
{
    contract_window_open = open;
    HAL_RTCEx_BKUPWrite(&hrtc, RTC_BKP_DR0, Soldier_Dr0_Word());
}

// Збій контракту (виняток mruby чи невалідний результат) — чесний VM_ERROR (бекенд: vm_error →
// firmware_fault, НЕ вандалізм), спільний для обох ер (FW.66 S4). Збій, що НЕ вернувся, лічить
// старт за бітом DR0[14] (Soldier_Contract_Window). [SEC.20] N поспіль збоїв
// байткоду → OTA-версія стабільно бита: стираємо contract-сторінку (magic зникне) → наступний
// boot падає на вбудований контракт ери — «не карати жертву» на firmware-рівні замість вічного
// vm_error. Лічимо збій байткоду, а не брак K_seed чи невдалий mrb_open (fallback їх не лікує, лише
// зітер би валідний OTA даремно), тож їхні гілки цю функцію не кличуть. OOM усередині VM — збій
// контракту: він кінчається винятком або abort(), і обидва лічаться.
static void Soldier_Contract_Failed(mrb_state *mrb)
{
    lora_payload[10] = BIO_STATUS_VM_ERROR;
    if (mrb->exc) mrb->exc = NULL;
    Contract_Fail_Add(&ota_vm_error_streak);
    // Біжить вбудований — межа лічильник гасить, а стирати й скидати нічого.
    if (Contract_Fail_Verdict((uint8_t)(current_contract_bytecode == (uint8_t*)MRUBY_CONTRACT_FLASH_ADDR), &ota_vm_error_streak)) {
        Ota_Hal_Erase((void *)0, OTA_CONTRACT_PAGE);
        // NVIC_SystemReset зберігає DR0 (не VBAT-loss) → персистимо streak=0 ЯВНО, інакше boot
        // прочитав би старе значення й erase-нув би передчасно ще раз; вікно закриваємо тим самим
        // записом — цей скид законний. Решту слова пакувальник бере з RAM як є.
        Soldier_Contract_Window(0u);
        NVIC_SystemReset();
    }
}

/* USER CODE END 0 */

// [FW.46 · FW.50] Одне читання внутрішнього каналу АЦП: канал стає на ранг 1 ЯВНО перед
// кожним стартом (MX_ADC_Init — ScanConvMode = ADC_SCAN_DISABLE, лише ранг 1). Цикл доти
// читав два канали двома парами Start/Stop без вибору каналу, тобто покладався на те,
// що позиція в послідовності ранґів переживе HAL_ADC_Stop, — а той щоразу вимикає АЦП
// (ADDIS), і такої пам'яті не обіцяють ні HAL WL, ні RM0461. Якби вона не пережила,
// друге читання знову брало б температуру, а vcap рахувався б із неї; з явним вибором
// відповідь кремнію на це питання ролі не грає. 1 — відлік у *out.
static uint8_t Soldier_Adc_Read(uint32_t channel, uint16_t *out)
{
    ADC_ChannelConfTypeDef ch = {0};
    ch.Channel      = channel;
    ch.Rank         = ADC_REGULAR_RANK_1;
    ch.SamplingTime = ADC_SAMPLINGTIME_COMMON_1;
    if (HAL_ADC_ConfigChannel(&hadc, &ch) != HAL_OK) return 0;

    uint8_t ok = 0;
    HAL_ADC_Start(&hadc);
    if (HAL_ADC_PollForConversion(&hadc, 10) == HAL_OK) {
        *out = (uint16_t)HAL_ADC_GetValue(&hadc);
        ok = 1;
    }
    HAL_ADC_Stop(&hadc);
    return ok;
}

// [FW.54 · FW.70] Аналог АЦП у циклі живе лише в дужці навколо читань (гоча firmware #32).
// Stop 2 скидає АЦП разом з усією периферією поза переліком RM0461 Rev 11 §5.4.9 (Табл. 37:
// ADC — «–» у Stop 2), тож після пробудження немає ні конфігурації, ні такту, ні калібрування.
// HAL_ADC_Init — з ручки в RESET (її лишає Power_Down), тож повний: такт, конфігурація,
// регулятор із паузою tADCVREG_STUP; калібрування — заново. Пауза в кінці — на старт буферів:
// HAL_ADC_ConfigChannel чекає лише за TSEN, за VREFEN — ні, а з VREFINT рахуються vcap і опора
// температури.
static void Soldier_Adc_Power_Up(void)
{
    (void)HAL_ADC_Init(&hadc);                  // відмова → читання вертають 0, кадр — як за збою АЦП
    (void)HAL_ADCEx_Calibration_Start(&hadc);
    LL_ADC_SetCommonPathInternalCh(__LL_ADC_COMMON_INSTANCE(hadc.Instance), LL_ADC_PATH_INTERNAL_TEMPSENSOR | LL_ADC_PATH_INTERNAL_VREFINT);
    HAL_Delay(1);
}

// Вендорний де-ініт: сам зупиняє й вимикає АЦП, гасить регулятор і TSEN/VREFEN (CCR) і лишає
// ручку в RESET — тож засувка HAL_ADC_STATE_ERROR_INTERNAL від одного тайм-ауту не змусить
// наступний HAL_ADC_Init мовчки пропустити конфігурацію. Гасити — бо «ADC, temperature sensor and
// VREFBUF buffer can consume power during Stop 2 mode, unless they are disabled before entering
// this mode» (§5.4.9; також §16.3.2 і §16.9, Note), а HAL_ADC_Stop знімає лише ADEN.
static void Soldier_Adc_Power_Down(void)
{
    (void)HAL_ADC_DeInit(&hadc);
}

/**
  * @brief  The application entry point.
  * @retval int
  */
int main(void)
{
  /* USER CODE BEGIN 1 */
  // [FW.59] ПЕРШОЮ дією, як у Королеви: прапорці RCC_CSR накопичуються до RMVF (незгашені
  // перетворили б кожен наступний ребут на вічний «IWDG»), а .noinit-маркер живий лише доти,
  // доки його ніхто не переписав. Яку причину несе кадр, вирішує Silken_Reset_Cause_Resolve
  // нижче, після читання DR0.
  const uint32_t boot_rcc_csr = RCC->CSR;
  const uint8_t boot_fault_marker =
      (soldier_fault_marker == SILKEN_RESET_FAULT_MAGIC) ? 1u : 0u;
  soldier_fault_marker = 0u;
  __HAL_RCC_CLEAR_RESET_FLAGS();
#if FW54_STANDBY_ENABLED
  // [FW.54 · FW.59] C1SBF — теж першою дією: системний скид його НЕ гасить (лише запис C1CSSF
  // або POR), тож збій ініціалізації нижче (HardFault · Error_Handler · канарка) одразу після
  // пробудження, якби прапорець ще стояв, наступний boot прочитав би пробудженням — і кадр поніс
  // би позаминулу причину замість виміряного HardFault. Регістр PWR на WL тактується завжди.
  const uint8_t boot_from_standby = (uint8_t)(__HAL_PWR_GET_FLAG(PWR_FLAG_SB) != 0U);
  __HAL_PWR_CLEAR_FLAG(PWR_FLAG_SB);
#else
  const uint8_t boot_from_standby = 0u;   // STOP2 пробуджується без скиду
#endif
  /* USER CODE END 1 */

  /* MCU Configuration--------------------------------------------------------*/
  HAL_Init();
  SystemClock_Config();
#if FW70_TORN_BENCH_ENABLED
  Torn torn;
  const uint8_t torn_cause = Silken_Reset_Cause_Decode(boot_rcc_csr, boot_fault_marker);
  const uint8_t torn_fresh = Torn_Enter(&torn, torn_cause);   // [FW.70] ДО MX_IWDG_Init
#endif

  /* Initialize all configured peripherals */
  MX_GPIO_Init();
  MX_ADC_Init();
  MX_IWDG_Init(); // Ініціалізуємо Сторожового Пса
  MX_RNG_Init();
  MX_RTC_Init();
  Silken_Rtc_Resync(); // [FW.49] тіньові регістри календаря після скиду — до першого читання
  MX_SUBGHZ_Init();
#if BME280_GLUE_ENABLED
  MX_I2C_Sense_Init(); // [HW.32] шина BME280 і ключ його живлення — у нулі до першого заміру
#endif
#if FW70_LOGGER_ENABLED
  MX_Pot_Init();       // [FW.70] ключ збудження датчика — у нулі, входи АЦП — аналогові
#endif
#if defined(BME280_SELFTEST)
  // [HW.32] POST — до завантаження ключів, як і POST CCM нижче: на порожній сторінці ключа
  // плата скидається одразу після них, тож результат переписується на кожному старті.
  {
    Bme280_Reading r;
    Bme280_Sense(&g_bme280_ops, &hi2c_sense, Bme280_Hal_Power, &r);
    g_bme280_post_t_centi = r.t_centi;
    g_bme280_post_p_pa    = (int32_t)(r.p_q24_8 >> 8);
    g_bme280_post_rh_q10  = (int32_t)r.rh_q10;
    g_bme280_post_vpd     = r.vpd_index;
    g_bme280_post_rc      = r.rc;   // останнім: rc ≠ 1 каже, що решта слів уже записана
  }
#endif

  // [SEC.21] Сіємо вартову канарку з теплового шуму — якнайраніше, ДО того
  // як парсери торкнуться першого untrusted-байта. main() не повертається
  // (вічний цикл Фаз), тож зміна guard'а посеред власного кадру безпечна —
  // epilogue-звірка main'а не настане ніколи.
  {
      uint32_t canary_r = 0;
      if (HAL_RNG_GenerateRandomNumber(&hrng, &canary_r) != HAL_OK) canary_r = 0;
      __stack_chk_guard = Canary_Guard_Derive(
          canary_r, HAL_GetTick() ^ (uint32_t)(uintptr_t)&canary_r);
  }

#if SEC21_MPU_ENABLED
  Silken_Mpu_Apply(); // [SEC.21] NX-stack + RO-code (draft; активація bench)
#endif

#if defined(CCM_SELFTEST)
  // [FW.46 · FW.2, 2026-10-09] POST — ДО завантаження ключів: KAT-и ставлять власні ключі,
  // а Load_AES_Key на порожній сторінці ключа (плата без конвеєра RUNBOOK 1.3) кличе
  // Error_Handler → скид, і POST не виконався б ніколи. MX_CRYP_Init тут лише дає
  // периферію (Instance, DataType); амбієнтний ключ ще нульовий — KAT його не читає.
  MX_CRYP_Init();
  // [FW.2] POST: бенч-атестація CCM-двигуна на реальному кремнії. Результат у
  // g_ccm_selftest_failed (читати через SWD): 0 → кремній == OpenSSL == backend
  // → дозволено flip FW2_CCM_ENABLED; >0 → CCM не вмикати, де шукати — RUNBOOK 2.1.
  // KAT-вектори: firmware/common/ccm_kat_vectors.h (єдине джерело, спільне з host).
  g_ccm_selftest_failed = Ccm_Run_Self_Test(&hcryp, NULL);
  MX_CRYP_Init(); // бойова конфігурація ECB ПЕРЕД sym-KAT — саме її він і міряє
  // [ARCH.42] POST транзитних шляхів: ECB-128 (LoRa) + CBC-256 (CoAP)
  // проти NIST SP 800-38A. FAIL = байти НЕ ті, що в OpenSSL, і бекенд бачив би
  // сміття. Після POST відновлюємо бойовий ECB-контекст.
  g_sym_selftest_failed = Sym_Run_Self_Test(&hcryp, NULL);
  MX_CRYP_Init();
#endif

#if FW70_TORN_BENCH_ENABLED
  Torn_Run(&torn, torn_fresh, torn_cause);   // [FW.70] стенд обривів — звідси не повертається
#endif

#if FW70_LOGGER_ENABLED
  // [FW.70] Журнал і вікно консолі — ДО ключів (чому — шапка Logger_Boot). Код скиду — той
  // самий декодер, що й у кадрі: на справжньому старті Silken_Reset_Cause_Resolve віддає його.
  Logger_Boot(boot_from_standby, Silken_Reset_Cause_Decode(boot_rcc_csr, boot_fault_marker));
#if FW70_LOGGER_CYCLE_ENABLED
  Logger_Run();   // [FW.70] власний цикл — звідси не повертається
#endif
#endif

  Load_AES_Key();  // [FW.1] Завантажити per-device ключ з Flash ПЕРЕД ініціалізацією CRYP
  Load_Broadcast_Key(); // [FW.2 (в)] Cluster-plane KEYB (після KEYL — fallback читає aes_key)
#if !FW2_CCM_ENABLED
  Load_Lorenz_Seed();  // [SEC.11 / FW.30] Завантажити K_seed для cold-start Lorenz derivation
#endif
  Load_Ota_Seal_Pubkey(); // [FW.23] Публічний ключ Ed25519-печатки OTA кластера ("KPUB")
  Load_Node_Role();    // [ARCH.27] Завантажити роль вузла (Soldier/Provisioner) з Flash
  MX_CRYP_Init(); // Вмикаємо апаратний AES (амбієнт = bcast_key в обох ерах)

  /* USER CODE BEGIN 2 */

  // 1. Відкриваємо доступ до Backup Domain (дозволяємо запис у вічну пам'ять)
  HAL_PWR_EnableBkUpAccess();
#if FW54_STANDBY_ENABLED
  // [FW.54] Пробудження зі Standby — це reset: відрізняє його лише C1SBF (знятий першою дією
  // main()) + цілий маркер пробудження в DR7, який пише кожен вхід у Standby (standby_wake.h,
  // мапа 03_01 §2) — для довіри до стану в DR.
  soldier_woke_from_standby = Silken_Wake_From_Standby(
      boot_from_standby, HAL_RTCEx_BKUPRead(&hrtc, RTC_BKP_DR7));
  // Маркер одноразовий: гасимо одразу після читання. Інакше після першого входу в Standby він
  // стояв би вічно, і пробудження після входу ПОВЗ Silken_Standby_Enter (без запису стану) теж
  // читалося б пробудженням — довіра до DR, яких той вхід не писав.
  HAL_RTCEx_BKUPWrite(&hrtc, RTC_BKP_DR7, 0u);
#endif

  // 2. Відновлюємо пам'ять з RTC (якщо було перезавантаження)
  // [SEC.10/SEC.20/SEC.21/FW.59] DR0 — розкладка й пакувальник у soldier_dr0.h.
  // При cold-boot DR0 == 0 → лічильник пересіємо з HRNG нижче, щоб уникнути
  // колізії з nonce'ами попереднього втілення вузла.
  {
      const SoldierDr0 dr0 = Soldier_Dr0_Unpack(HAL_RTCEx_BKUPRead(&hrtc, RTC_BKP_DR0));
      acoustic_events     = dr0.acoustic_events;
      panic_frame_counter = dr0.panic_counter;
      // [SEC.20] Streak bytecode-збоїв переживає STOP2 у DR0[9:8] (RAM-only
      // згорів би щоцикл у RTC-only сні — клас Standby, 00_07 FW.54). Cold-boot DR0=0 → streak=0 природно.
      ota_vm_error_streak = dr0.vm_err_streak;
      // [SEC.21] Слід канарки з минулого втілення: sticky до wire-виносу.
      // Cold-boot DR0=0 → чисто природно. Слід є → заряджаємо 3 постріли
      // 0x57 (LoRa губить кадри; повтори в наступних циклах best-effort).
      canary_tripped = dr0.canary_tripped;
      if (canary_tripped) canary_evt_shots = 3u;
      // [FW.59] Справжній ребут — причину каже RCC_CSR (+ маркер HardFault'а); вихід зі Standby
      // ребутом не є, і причину несе DR0. Маркер пробудження тут НЕ потрібен: DR0 пишуть
      // безумовно перед кожним входом у Standby (Фаза 5 і рятувальний шлях PVD), тож довіру
      // йому дає сам C1SBF.
      soldier_reset_cause = Silken_Reset_Cause_Resolve(boot_from_standby, boot_rcc_csr,
                                                       boot_fault_marker, dr0.reset_cause);
      Contract_Boot_Count(dr0.contract_open, boot_from_standby, soldier_reset_cause, &ota_vm_error_streak);
      if (panic_frame_counter == 0) {
          // [SEC.10] Cold-boot resync: HRNG-сів значення у [1, 0xFFFF],
          // щоб panic-stream після перезавантаження не зустрів живі
          // nonce-ключі попереднього циклу.
          uint32_t r = 0;
          if (HAL_RNG_GenerateRandomNumber(&hrng, &r) == HAL_OK) {
              panic_frame_counter = (uint16_t)((r & PANIC_COUNTER_MASK) | 0x0001u);
          } else {
              // HRNG fallback: time-based seed; колізія з попередніми
              // nonce-ключами малоймовірна (1/65535) і деградує лише
              // частково — replay-вікно скорочується, не зникає.
              panic_frame_counter = (uint16_t)((HAL_GetTick() & PANIC_COUNTER_MASK) | 0x0001u);
          }
      }
  }
  Soldier_Contract_Window(0u);   // [SEC.20] полічений збій і закрите вікно — у DR0 до озброєння PVD
  last_wakeup_timestamp = HAL_RTCEx_BKUPRead(&hrtc, RTC_BKP_DR1);
  has_mesh_relay = (uint8_t)HAL_RTCEx_BKUPRead(&hrtc, RTC_BKP_DR2); // Відновлюємо прапорець естафети

  // Відновлюємо транзитний пакет з 4-х Backup-регістрів (16 байтів)
  if (has_mesh_relay) {
      uint32_t r3 = HAL_RTCEx_BKUPRead(&hrtc, RTC_BKP_DR3);
      uint32_t r4 = HAL_RTCEx_BKUPRead(&hrtc, RTC_BKP_DR4);
      uint32_t r5 = HAL_RTCEx_BKUPRead(&hrtc, RTC_BKP_DR5);
      uint32_t r6 = HAL_RTCEx_BKUPRead(&hrtc, RTC_BKP_DR6);

      mesh_relay_payload[0] = r3>>24; mesh_relay_payload[1] = r3>>16; mesh_relay_payload[2] = r3>>8; mesh_relay_payload[3] = r3;
      mesh_relay_payload[4] = r4>>24; mesh_relay_payload[5] = r4>>16; mesh_relay_payload[6] = r4>>8; mesh_relay_payload[7] = r4;
      mesh_relay_payload[8] = r5>>24; mesh_relay_payload[9] = r5>>16; mesh_relay_payload[10] = r5>>8; mesh_relay_payload[11] = r5;
      mesh_relay_payload[12] = r6>>24; mesh_relay_payload[13] = r6>>16; mesh_relay_payload[14] = r6>>8; mesh_relay_payload[15] = r6;
  }

  // Відновлюємо пам'ять останніх почутих DID з вічних регістрів
  // [FW.21] 3 слоти: DR8, DR9, DR11 (DR10/DR12 — EMA). Повна розкладка — 03_01 §2.
  recent_mesh_dids[0] = HAL_RTCEx_BKUPRead(&hrtc, RTC_BKP_DR8);
  recent_mesh_dids[1] = HAL_RTCEx_BKUPRead(&hrtc, RTC_BKP_DR9);
  recent_mesh_dids[2] = HAL_RTCEx_BKUPRead(&hrtc, RTC_BKP_DR11);

  // =========================================================================
  // [FW.21] ВІДНОВЛЕННЯ EMA-ФІЛЬТРА (RTC DR10 + DR12 packed)
  // =========================================================================
  // Є маркер 'E' у DR12 — продовжуємо згладжувати з попередніх пробуджень; немає —
  // холодний старт на першому зразку, далі прогрів (EMA_Restore, ema_filter.h).
  {
      uint32_t ema_meta = HAL_RTCEx_BKUPRead(&hrtc, RTC_BKP_DR12);
      EMA_Restore(&soldier_ema, HAL_RTCEx_BKUPRead(&hrtc, RTC_BKP_DR10), ema_meta);
  }

#if !FW2_CCM_ENABLED  // [FW.66 (Б) · S5] стан Лоренца — лише ECB-збірка
  // =========================================================================
  // [FW.6] ВІДНОВЛЕННЯ СТАНУ АТРАКТОРА ЛОРЕНЦА (RTC DR16-DR19)
  // =========================================================================  // Перевіряємо маркер валідності в DR19. Якщо LORENZ_STATE_MAGIC —
  // відновлюємо (x, y, z) з попереднього циклу для безперервної траєкторії.
  // [SEC.11 / FW.30] Інакше — cold-start з K_seed (HKDF/HMAC derivation).
  {
      uint32_t lorenz_magic = HAL_RTCEx_BKUPRead(&hrtc, RTC_BKP_DR19);
      if (lorenz_magic == LORENZ_STATE_MAGIC) {
          lorenz_x = uint32_to_float(HAL_RTCEx_BKUPRead(&hrtc, RTC_BKP_DR16));
          lorenz_y = uint32_to_float(HAL_RTCEx_BKUPRead(&hrtc, RTC_BKP_DR17));
          lorenz_z = uint32_to_float(HAL_RTCEx_BKUPRead(&hrtc, RTC_BKP_DR18));

          // Захист від NaN/Inf після збою RTC або бітових помилок
          if (isfinite(lorenz_x) && isfinite(lorenz_y) && isfinite(lorenz_z)) {
              lorenz_state_valid = 1;
          } else {
              // Корупція даних — скидаємо до першого старту
              lorenz_state_valid = 0;
              lorenz_x = lorenz_y = lorenz_z = 0.0f;
          }
      }
  }
#endif

  // =========================================================================
  // ДЕРИВАЦІЯ DECENTRALIZED IDENTITY (DID)
  // =========================================================================
  // [FW.54 Вісь 2] Ім'я дерева детерміноване: f(96-біт кремнієвого паспорта),
  // recompute на кожному boot — зберігати нічого (DR7 відтоді — маркер пробудження Standby, 03_01 §2).
  // VBAT-loss більше не сиротить identity/гаманець; фабрика (SEC.3) деривує
  // той самий DID з UID по SWD ще до прошивки — однопрохідний провіженінг.
  // DID виводиться з кремнію детерміновано, тож колізії ловить фабрика
  // DB-unique-перевіркою ще до поля, а не HRNG на борту.
  // DID==0 неможливий (did_derive.h): бекенд відкидає нульовий DID в обох ерах (ARCH.54).
  tree_did = Did_Derive_From_Uid(*(uint32_t*)(0x1FFF7590),
                                 *(uint32_t*)(0x1FFF7594),
                                 *(uint32_t*)(0x1FFF7598));

#if FLASH_KV_BASE_ENABLED
  // [ARCH.28] Mount Flash-KV (сторінки 122-123). Невдача (обидві сторінки
  // биті) → mounted=0: споживачі живуть на дефолтах/K0 — деградація, не смерть.
  soldier_kv_mounted = FlashKv_Mount(&soldier_kv, &soldier_kv_ops, NULL,
                                     FLASH_KV_PAGE_DWS);
#endif
#if FW20_MESH_RELAY_ENABLED
  // [FW.20-S2 4/5] Журнал поколінь маяка з Flash: без нього (mount-fail)
  // relay падає на NULL-гілку (auth-гейт, 2-hop) — шторм-безпечно завжди.
  if (soldier_kv_mounted) {
      Beacon_Dedup_Load(&soldier_kv, &beacon_dedup);
  }
#endif
#if FW2_CCM_ENABLED
  // [FW.2 TRL-7] Кеш межі FC: один Get32 на boot, далі Load_Frame_Counter
  // та КЕНОЗИС працюють з RAM-кешем (Flash читається лише тут).
  if (soldier_kv_mounted) {
      fc_hiwater_cache = Fc_Hiwater_Load(&soldier_kv);
  }
#endif
#if FW17_RATCHET_ENABLED
  // [FW.17] ПІСЛЯ Load_AES_Key (K0) і DID-блоку (Context KDF): якщо KV має
  // версію — доганяємо K_current і ре-ініціалізуємо CRYP.
  FW17_Restore_Key_Version(tree_did);
#endif
#if DL_CCM_RX_ENABLED
  // [FW.17 · 03_05 §2.5] Останній прийнятий DLFC: запису немає (свіжий журнал
  // re-provision, новий чип) → 0, і перша команда відкривається з DLFC 1;
  // mount-fail → приймач живий, але КЕНОЗИС без журналу нічого не застосує.
  if (soldier_kv_mounted) {
      uint32_t v = 0;
      if (FlashKv_Get32(&soldier_kv, DL_CCM_KV_KEY_DLFC, &v)) dl_last_dlfc = v;
  }
#endif

  // [FW.49 S1] Найперший старт (DR1 == 0) НЕ засіюється тут: guard
  // Silken_Wall_Delta_Seconds трактує last==0 як cold-start → сентинел
  // «не виміряно» (DELTA_T_UNKNOWN_S, ARCH.102) для першого циклу,
  // а Phase 1 сама виставить wall-маркер.

  // Ініціалізація Датчика Смерті (PVD - Programmable Voltage Detector)
  // PVD стежить за VDD — шиною, яку живить первинний елемент (через LDO 3.3 В чи напряму,
  // за класом хімії): VDD < 2.2 В означає, що під навантаженням елемент її вже не тримає.
  // ⛔ До PVD4 і вище не підіймати: PVD5/PVD6 лежать на холодному кадрі Li-SOCl₂ (оцінка
  // ≈ 2.7 В при −40 °C), PVD4 — у межах її похибки, тож рятівник бив би посеред кадру в
  // лютий мороз (01_03 §4, Б3 «тракт»).
  // [FW.46, 2026-10-09] Доти тут стояв PWR_PVDLEVEL_7 — у WL це не
  // поріг, а зовнішній аналоговий вхід, порівняний із VREFINT, і жодна ніжка WLE5 його не
  // виводить (DS13105 Rev 12: пороги лише VPVD0..VPVD6, у PB7 додаткових функцій немає).
  // [FW.69 ⚖️ делеговано 2026-10-09] Озброюємо ПІСЛЯ відновлення стану з DR вище: колбек
  // пише в DR саме цей стан, і раніший брауноут затер би його нулями з RAM. Хибний pending,
  // що міг набігти, поки компаратор вставав, знімаємо до NVIC; NVIC вмикає саме цей код
  // (не згенерований HAL_MspInit — той озброїв би його задовго до відновлення).
  // [FW.54] Аналог АЦП — геть ДО озброєння PVD: регулятор від MX_ADC_Init не спить ні з комою
  // PVD, ні до першої дужки циклу (гоча firmware #32). У логера його вже погасив Logger_Boot.
  Soldier_Adc_Power_Down();
  PWR_PVDTypeDef sConfigPVD = {0};
  sConfigPVD.PVDLevel = PWR_PVDLEVEL_1; // VPVD1: спад 2.15–2.25 В (DS13105)
  sConfigPVD.Mode = PWR_PVD_MODE_IT_RISING_FALLING; // спад — рефлекс; підйом — пробудження з нього
  HAL_PWR_ConfigPVD(&sConfigPVD);
  HAL_PWR_EnablePVD();
  __HAL_PWR_PVD_EXTI_CLEAR_FLAG();
  HAL_NVIC_ClearPendingIRQ(PVD_PVM_IRQn);
  HAL_NVIC_SetPriority(PVD_PVM_IRQn, 0, 0);
  HAL_NVIC_EnableIRQ(PVD_PVM_IRQn);
  // Переривання — на ФРОНТ: старт, що вже нижче порогу, фронту не дасть, тож рефлекс сам.
  // У thread mode sleep-on-exit не спрацює (виходу з ISR немає) — спимо тут. PVDO — перед
  // КОЖНИМ WFI: підйом, що прийшов, поки колбек ще не поставив коми, поглинуло б саме
  // переривання PVD (без коми воно лише повертається), і WFI спав би на здоровій шині без виходу.
  if (__HAL_PWR_GET_FLAG(PWR_FLAG_PVDO)) {
      HAL_PWR_PVDCallback();
      for (;;) {
          if (!__HAL_PWR_GET_FLAG(PWR_FLAG_PVDO)) NVIC_SystemReset();
          __WFI();
      }
  }

  // 3. Калібрування АЦП — у дужці Фази 1 (Soldier_Adc_Power_Up), щоциклу: Stop 2 його скидає.

  // 4. Ініціалізація низькорівневого радіодрайвера.
  // [FW.46 Шлях A] Events-таблиця (static — Semtech-драйвер тримає вказівник
  // довше за цей скоуп): реальний драйвер кличе колбеки ЧЕРЕЗ неї — з NULL
  // вухо OnRxDone (беакон/OTA/downlink) і вердикт OnCadDone (ARCH.26 CAD-нюх)
  // не стрельнули б ніколи. Поля, яких Солдат не слухає, — NULL (драйвер
  // перевіряє перед викликом).
  static RadioEvents_t radio_events;
  radio_events.RxDone  = OnRxDone;
#if ARCH26_CAD_ENABLED
  // ARCH.26 L3: реєстрація йде ЛИШЕ з дефініцією `OnCadDone` — інакше ungated-референс
  // gated-функції зривав би лінк повного .elf на FW.46 board-freeze день (той самий,
  // що фліпає гейт). Gate off → CadDone лишається NULL (static zero-init), драйвер її не кличе.
  radio_events.CadDone = OnCadDone;
#endif
  Radio.Init(&radio_events);
  Radio.SetChannel(LORA_PHY_FREQ_HZ); // 868.2 МГц — raw-LoRa P2P (lora_phy.h)

  // [FW.61] Базлайн модуляції. ⛔ Не прибирати як «драйвер і так дефолтить»:
  // `RadioInit` ставить лише таймери/IRQ і `SUBGRF_SetTxParams(RFO_LP, 0, …)`
  // — тобто низькопотужний PA на 0 дБм; SF/BW/CR/преамбулу/CRC не чіпає ніхто.
  // Доти єдиний `SetTxConfig` жив у panic-шляху ЗА гейтом ARCH.26 (у бойовій
  // збірці нуль), тож базлайн не існував як стан — повертати не було куди.
  // Порядок TX→RX навмисний: обидва виклики ділять одну пару структур драйвера,
  // і останній лишає чіп готовим слухати; довжину payload'у `RadioSend`
  // переписує на кожен кадр. Дім номіналів — 03_05 §2.1.
  Lora_Phy_Apply_Sync_Word();
  Lora_Phy_Apply_Tx(LORA_PHY_TX_POWER_DBM_SOLDIER, LORA_PHY_PREAMBLE_SYMBOLS);
  Lora_Phy_Apply_Rx(LORA_PHY_RX_CONTINUOUS_SOLDIER);

  // 5. Вибір контракту: Перевіряємо, чи є в Flash-пам'яті оновлений код
  // Магію "RITE" (ознака mruby-байткоду) читає перевірене читання (flash_eccd.h): нечитабельний
  // dw0 — 0, тобто вбудований контракт.
  // [SEC.20] Повний RITE ще не означає ціле тіло: обірване чи зношене стирання сторінки може лишити
  // його над чужими dw, а VM бере тіло сирим вказівником. Тож до VM уся сторінка проходить
  // перевіреним читанням і сходиться з контрольним словом [CRC32 | версія] у своєму кінці
  // (Flash_Contract_Boot_Usable, flash_ota.h — там і ціна); ні — вбудований контракт, а сторінку, що
  // не зійшлась двічі поспіль, старт дотирає. Кадр каже про це бітом reverted лише за спаленого
  // припливу (Fw_Report_Compose: без змонтованого KV чи з припливом 0 звіт від живого контракту не
  // відрізняється). Під RITE перевірка йде щостарту, без нього — ні. Порвана сторінка на кремнії —
  // стенд, крок OTA-дня (RUNBOOK 2.5).
  uint32_t live_contract_version = 0u;
  int contract_live =
      Flash_Contract_Boot_Usable(&g_ota_flash_ops, (void *)0, FLASH_PAGE_SIZE, &silken_flash_eccd_hits,
                                 &live_contract_version);
  // [SEC.20] Контракт, що завісив чи поклав ядро, C-коду не вертається — його збій полічив цей старт
  // (Contract_Boot_Count вище). Межа — сторінку стираємо й біжимо на вбудованому вже цим стартом.
  // Погашений лічильник у DR0 кладе відкриття вікна перед mrb_load_irep.
  if (Contract_Fail_Verdict((uint8_t)contract_live, &ota_vm_error_streak)) {
      (void)Ota_Hal_Erase((void *)0, OTA_CONTRACT_PAGE);
      contract_live = 0;
      live_contract_version = 0u;
  }
  if (contract_live) {
      // [SEC.20] Живлення зникло між записом сторінки й позначкою версії (чи журнал її не взяв) —
      // приплив відстав від того, що біжить: підтягуємо. Лише вгору, без змонтованого KV — no-op.
      Ota_Version_Heal(&soldier_kv, soldier_kv_mounted, live_contract_version);
      current_contract_bytecode = (uint8_t*)MRUBY_CONTRACT_FLASH_ADDR;
  } else {
      current_contract_bytecode = (uint8_t*)SOLDIER_EMBEDDED_CONTRACT;
  }

  // [SEC.20] Wire-звіт contract-стану: спалений приплив (0x15) при зниклому
  // "RITE" чи сторінці, що не зійшлась, = сигнатура auto-fallback — саме той факт, що інакше
  // розчинявся б у здоровій baseline-телеметрії. Rails бачить його з кожного кадру. Версію живого
  // контракту каже сама сторінка, не приплив.
  fw_contract_report = Fw_Report_Compose(
      soldier_kv_mounted,
      soldier_kv_mounted ? Ota_Version_Load(&soldier_kv) : 0u,
      contract_live,
      live_contract_version,
      FIRMWARE_VERSION_ID);

  // =========================================================================
  // ІНІЦІАЛІЗАЦІЯ RUBY (Запуск VM один раз на все життя)
  // =========================================================================
  // Це рятує нас від OOM (Out Of Memory) та фрагментації купи в циклі
  mrb_state *mrb = mrb_open();
  if (mrb) {
      Soldier_Contract_Window(1u);
      mrb_load_irep(mrb, current_contract_bytecode);
      Soldier_Contract_Window(0u);
  }

  /* USER CODE END 2 */

  /* Infinite loop */
  /* USER CODE BEGIN WHILE */
  while (1)
  {
    // =========================================================================
    // ФАЗА 0: СИГНАЛ ЖИТТЯ (IWDG)
    // =========================================================================
    // Гладимо Сторожового Пса. Якщо ядро зависне і не виконає цю команду,
    // система автоматично перезавантажиться і відновить дані з RTC.
    HAL_IWDG_Refresh(&hiwdg);

    // Wall-кванти Солдата: одне пробудження = один тік цих лічильників
    // (tick заморожений у STOP2 — пробудження і є наш годинник; сатурація
    // проти wrap). Скидання: wakeups_since_sync — beacon RX; _request — зойк.
    if (wakeups_since_boot < 0xFFFFu)         wakeups_since_boot++;
    if (wakeups_since_sync < 0xFFFFu)         wakeups_since_sync++;
    if (wakeups_since_sync_request < 0xFFFFu) wakeups_since_sync_request++;

    // =========================================================================
    // ФАЗА 1: ЗБІР ФІЗИЧНИХ ДАНИХ (Нульова ентропія)
    // =========================================================================

    // 1. Метаболізм (Час) — [FW.49 S1] wall-секунди з RTC-календаря, НЕ tick:
    // SysTick заморожений у STOP2, тож tick-різниця міряла лише active-час
    // (~секунди) → m(delta_t) ≈ максимум у всіх → over-mint. Guard-и дельти
    // (cold-start / зсув назад / стрибок епохи при першому sync) — wall_time.h.
    // wall_now == 0 (HAL-збій) → гілка «назад» чи cold-start guard'а → сентинел ↓.
    // [ARCH.102] Guard'и віддають СЕНТИНЕЛ «не виміряно», а не «нейтральні» 60 с:
    // ті 60 мапились у `Metabolic.homeostasis_gp` = 1.0, тобто відмова виміряти мінтила
    // МАКСИМУМ балів. Дім значення й підстави — `bio_contracts/metabolic_core.rb`.
    uint32_t current_time = Wall_Seconds_Now();
    delta_t_seconds = Silken_Wake_Delta_Seconds(current_time, &last_wakeup_timestamp,
                                                DELTA_T_UNKNOWN_S,
                                                DELTA_T_MAX_PLAUSIBLE_S);

    // 2. Внутрішні метрики (Температура та напруга шини)
    uint16_t internal_temp = 0;
    uint16_t vcap_voltage = 0;

    // Два канали — два читання з ЯВНИМ вибором каналу (Soldier_Adc_Read), у дужці аналогу:
    // вона відновлює скинутий Stop 2 АЦП і гасить його перед сном; дужка — пряма лінія,
    // без розгалужень усередині (гоча firmware #32, пін standby_wake).
    Soldier_Adc_Power_Up();
    uint8_t temp_read_ok = Soldier_Adc_Read(ADC_CHANNEL_TEMPSENSOR, &internal_temp);
    uint16_t vrefint_raw = 0;
    const uint8_t vrefint_read_ok = Soldier_Adc_Read(ADC_CHANNEL_VREFINT, &vrefint_raw);
    Soldier_Adc_Power_Down();

    if (vrefint_read_ok) {
        // [FW.50, рішення founder 2026-06-12] VREFINT + заводська каліброванка
        // → справжні мВ VDDA. За LDO 3.3 В це ≈3300, і про запас елемента шина
        // мовчить (крім холодного dropout); на прямій шині це сама напруга
        // елемента. Без конверсії сирий відлік ~1500 < 2800 тримав вухо
        // RX-вікна зачиненим НАЗАВЖДИ (OTA/mesh/time-sync глухі на кремнії).
        // Окремого каналу запасу немає: накопичувача у вузлі на елементі
        // немає, канал стану елемента — сама VDDA (03_01 §1.4).
        vcap_voltage = Adc_Vdda_Mv(vrefint_raw,
                                   *(volatile const uint16_t*)ADC_VREFINT_CAL_ADDR);
    }

    // [FW.21] Оновлюємо фільтр пульсу (delta_t / vcap) — стан живе в RTC DR10-12,
    // зчитано в Phase 0 (BOOT). delta_t чесний лише після FW.49 (wall-clock);
    // vcap — мВ VDDA (03_01 §1.4).
    // [ARCH.102] Невимір фільтр пропускає сам (EMA_Feed): інакше EMA «прогрівалась» би на
    // сентинелі й віддавала число, за яким виміру не стояло — фабрикація на крок пізніше.
    EMA_Feed(&soldier_ema, delta_t_seconds, vcap_voltage, DELTA_T_UNKNOWN_S);

    // =========================================================================
    // ФАЗА 2: БІТОВЕ ПАКУВАННЯ (DID та Mesh-маршрутизація)
    // =========================================================================

    // Байти 0-3: Криптографічний гаманець дерева (DID) замість простого серійника
    lora_payload[0] = (uint8_t)(tree_did >> 24);
    lora_payload[1] = (uint8_t)(tree_did >> 16);
    lora_payload[2] = (uint8_t)(tree_did >> 8);
    lora_payload[3] = (uint8_t)(tree_did & 0xFF);

    // Байти 4-5: vcap_mv — мВ VDDA (імʼя поля — спадок іоністора; що шина каже про запас — 03_01 §1.4)
    lora_payload[4] = (uint8_t)(vcap_voltage >> 8);
    lora_payload[5] = (uint8_t)(vcap_voltage & 0xFF);

    // Байт 6: Температура (°C)
    // [Б3] Опора датчика — ЗМІРЯНА VDDA (vcap_voltage ↑), не пришпилені 3300 мВ: відлік обернено
    // пропорційний опорі, ≈ 2.3–3.1 °C на 1 % відхилу VDDA (тип.) — без точного регулятора 3.3 В це
    // до десятків градусів у FW.10 і fire_detected. Збій VREFINT → давні 3300 (Adc_Temp_Ref_Mv), тож
    // підстава ⚖️ 2026-10-10 «читання незалежні» тримається (03_01 §1.8а). ⛔ Не «спрощувати» до
    // голого vcap_voltage: нуль VDDA дав би CCM-сентинел, що передає на морозі.
    uint16_t temp_vref_mv = Adc_Temp_Ref_Mv(vcap_voltage);
#if FW2_CCM_ENABLED
    // [FW.50 · FW.66 (Б)] CCM-ера: невдалий відлік датчика — сентинел «не виміряно» (adc_convert.h),
    // а не °C, які формула зробила б із сирого нуля. Лоренца в CCM-збірці немає;
    // −128 читають дріт і `Should_Defer_TX` — на ньому передача не відкладається (tx_defer.h).
    lora_payload[6] = (uint8_t)Adc_Temp_Wire_C(temp_read_ok,
        Adc_Temp_C(internal_temp, temp_vref_mv, *TEMPSENSOR_CAL1_ADDR, *TEMPSENSOR_CAL2_ADDR));
#else
    // ECB-ера сентинела не має (00_07 FW.50) і в поле не йде: FW.2-фліп — до першого
    // field-deploy (00_07 🚦 «Перед польовим деплоєм»).
    (void)temp_read_ok;
    lora_payload[6] = (int8_t)Adc_Temp_C(internal_temp, temp_vref_mv,
                                         *TEMPSENSOR_CAL1_ADDR, *TEMPSENSOR_CAL2_ADDR);
#endif

    // [FW.28] Атомарне хапання звуку: замикаємо вікно між ISR та пакуванням
    // на один міг. Жоден крик ксилеми не розчиниться між читанням і обнуленням —
    // переривання вимкнені рівно на два рядки, а потім одразу відчиняються.
    // [ARCH.102] Знімок БЕЗ обнулення. Обнуляє лише УСПІШНА передача телеметрії
    // (нижче, Фаза 4) — доти лічильник тут скидався на КОЖНОМУ проході, тобто
    // (а) на дроті він завжди був 0 або 1, хоч і σ-таблиця `03_04`, і бекендні
    // пороги писалися під семантику «подій за інтервал»; (б) події, зафіксовані
    // в циклі, який відклав TX по морозу (`Should_Defer_TX`) або відправив
    // grace-hello замість телеметрії, ЗНИКАЛИ безслідно. Тепер незʼїдений
    // залишок доживає до Кенозису й лягає в DR0 разом із рештою стану.
    __disable_irq();
    uint8_t acoustic_snapshot = acoustic_events;
    __enable_irq();

    // [ARCH.41-B/C] Час невідомий: ні beacon'а від народження (cold-boot після
    // VBAT-loss, або Королева ще мовчить). У grace-вікні (C) шлемо hello 0x56
    // замість телеметрії зі застарілим epoch_day; після grace (B) телеметрія
    // йде, але з sentinel 0xFE в acoustic і Лоренцом від acoustic=0 (ECB-кадр; CCM-кадр
    // wire-rev2.2 несе той самий сигнал бітом diag `time_uncertain`, FW.66).
    uint8_t time_uncertain = (soldier_unix_ts == 0u) ? 1u : 0u;
    // Grace — у пробудженнях (tick мертвий у STOP2: 10 хв tick-grace тривали б
    // ~1-2 год wall, відкладаючи телеметрію у стільки ж разів).
    uint8_t grace_hello = (time_uncertain &&
                           wakeups_since_boot < TIME_SYNC_COLD_BOOT_GRACE_WAKEUPS) ? 1u : 0u;
    // [FW.10] Морозна відмова від TX — ОДНЕ рішення пробудження на двох споживачів: Фаза 4
    // падає по ньому в Кенозис, а SENSE не будить BME280 для кадру, що не полетить (HW.32).
    // Входи — temp і vcap вище; після цього рядка їх ніхто не пише.
    uint8_t tx_deferred = Should_Defer_TX((int8_t)lora_payload[6], vcap_voltage) ? 1u : 0u;

    // Байт 7: акустичний слот ECB-кадру (з HW.30 лічильник завжди 0). CCM-кадр wire-rev2.2
    // цей байт не везе — на його місці (байт 11) SEC.20-звіт (FW.66).
    // [FW.22] saturating uint8: значення вже у [0..255] — затискати нічого.
    // [ARCH.41-B] sentinel-підміна при невідомому часі (реальний лічильник
    // цього пробудження жертвується — час важливіший за один відлік).
    lora_payload[7] = Soldier_Acoustic_Wire_Value(acoustic_snapshot, time_uncertain);

    // Байти 8-9: проміжок між пробудженнями (с). [FW.49] Wall-дельта може сягати діб
    // (стеля правдоподібності — 7 діб), а wire-поле — uint16, тож сатуруємо: 0xFFFF = «≥18.2 год»
    // (wrap збрехав би бекенду, 200000 с → 3392 с).
    uint32_t dt_wire = (delta_t_seconds > 0xFFFFu) ? 0xFFFFu : delta_t_seconds;
    lora_payload[8] = (uint8_t)(dt_wire >> 8);
    lora_payload[9] = (uint8_t)(dt_wire & 0xFF);

    // Байт 11 [FW.18b]: бітфілд [thr_invalid:5 | TTL:3] (../common/ttl_byte.h).
    // TTL = 3 стрибки; thr_invalid з HW.30 завжди 0 (ECB-кадр лишається як є; CCM-біти віддає wire-rev2.2, реалізація FW.66),
    // тож байт бітово ідентичний старому чистому TTL.
    lora_payload[11] = Ttl_Byte_Pack(DEFAULT_TTL, 0u);

    // [FIX: Firmware Version] Байти 12-13: версія прошивки (big-endian).
    // Дозволяє серверу знати яка прошивка на кожному дереві, для OTA targeting.
    // [SEC.20] Байти 12..13 = contract-звіт (fw_report.h), НЕ C-image
    // константа: semantic-біт відрізняє нову семантику від legacy-прошивок.
    lora_payload[12] = (uint8_t)(fw_contract_report >> 8);
    lora_payload[13] = (uint8_t)(fw_contract_report & 0xFF);

    // =========================================================================
    // ФАЗА 3: ПЛАВКА (Запуск Ruby та Атрактора Лоренца)
    // [SEC.11 / FW.30] Єдина сигнатура: calculate_state(x, y, z, temp, acoustic, delta_t_s, vcap_mv, z_min, z_max)
    // ECB-збірка — Warm path: (x,y,z) з RTC DR16-DR18 (FW.6 state continuation);
    // Cold path: (x₀,y₀,z₀) з K_seed via HKDF/HMAC (SEC.11 seed derivation).
    // CCM-збірка — контракт `ccm_state(pt)` без Лоренца і без стану (FW.66 (Б)).
    // delta_t_s/vcap_mv у mruby: EMA-згладжені після прогріву (FW.49-S1 wired);
    // до прогріву — delta_t СЕНТИНЕЛ (DELTA_T_UNKNOWN_S), vcap nominal 3300
    // (03_01 §13.3). Дві різні відповіді на дві різні відсутності: метаболізм
    // не виміряно взагалі → GP=0, а шина VDDA за LDO 3.3 В номінально 3300 (на
    // прямій шині елемента 3300 уже не специфікація шини — 03_01 §1.4).
    // =========================================================================

    // [E.63 (г)] КОНТРАКТ «wire = вхід GP»: одне число на обидва споживачі —
    // сатуроване до wire-u16 EMA (чи сентинел до прогріву) йде і в mruby
    // Metabolic.homeostasis_gp, і у wire-байти 20..21. Обчислюється ДО гілкування:
    // VM_ERROR-кадр (mruby скип) теж мусить нести чесне поточне значення,
    // а не залишок минулого циклу.
    // [ARCH.102] До прогріву EMA метаболізм НЕ виміряно — і це сентинел, а не
    // baseline: `BASELINE_DELTA_T_S` тут давав GP = максимум на кожному вузлі,
    // що ще не набрав `EMA_WARMUP_CYCLES` зразків.
    uint32_t delta_t_for_lorenz = Silken_Wake_Lorenz_Delta_T(EMA_Is_Warmed_Up(&soldier_ema),
                                                             EMA_Get_DeltaT_Sec(&soldier_ema),
                                                             DELTA_T_UNKNOWN_S);
#if !FW2_CCM_ENABLED
    // vcap — аргумент лише ECB-контракту (reserved); CCM-контракт бачить plaintext (FW.66 S4).
    uint16_t vcap_for_lorenz    = EMA_Is_Warmed_Up(&soldier_ema) ? EMA_Get_Vcap_Mv(&soldier_ema)
                                                                 : 3300u;  // nominal (NOMINAL_VCAP_MV; reserved)
#endif
#if FW2_CCM_ENABLED
    wire_ema_delta_t_s = (uint16_t)delta_t_for_lorenz;
    // ⚖️ [FW.66 S4 (а)] CCM-plaintext (wire-rev2.2, розкладка — lora_ccm.h, ledger 03_05 §2.1)
    // складається ОДИН раз — ДО контракту: контракт CCM-ери бачить рівно ті байти, які підуть в
    // ефір і які сервер розпакує (байт статусу — 0: його повертає сам контракт), а Фаза 4 лише
    // вписує статус (Ccm_Pt_Set_Status). Два складання могли б розійтись мовчки (гоча firmware
    // #25). Джерела — ті САМІ живі значення, що вже лягли в lora_payload (байт-парність
    // семантики): сирий vcap_voltage, dt_wire із сатурацією 0xFFFF. mesh_ctrl = [TTL:4|fw_low:4]
    // (low-nibble — молодші біти FIRMWARE_VERSION_ID; OTA їх не міняє). Байт 11 — SEC.20-звіт (акустики й коду
    // 0xFE у CCM-кадрі більше немає: час невідомий їде бітом diag). Поля без джерела пишуться
    // власним «не виміряно», а не вигаданим числом: voc_mv — зонда V_OC немає (знято).
    // vpd_index — замір BME280 цього циклу (HW.32): збій будь-якого кроку дає «немає сенсора»,
    // ніколи минуле значення; кадр, що не полетить (grace-hello · морозна відмова), сенсор не
    // будить — пакування біжить і тоді, а 19 мс бадьорого ядра на мовчазному морозі — найдорожчі.
    // reset_cause — стан (FW.59): причина
    // останнього справжнього ребуту, вирішена на boot.
    uint8_t ccm_pt[FW2_CCM_PLAINTEXT_LEN];
    Pack_CCM_Sensor_Payload(vcap_voltage, (int8_t)lora_payload[6],
                            Fw_Report_To_Ccm7(fw_contract_report),
                            (uint16_t)dt_wire, 0u /* статус — від контракту ↓ */,
                            (uint8_t)(((DEFAULT_TTL & FW2_MESH_TTL_MASK) << FW2_MESH_TTL_SHIFT) |
                                      (FIRMWARE_VERSION_ID & FW2_MESH_FW_NIBBLE_MASK)),
                            (uint16_t)FW2_VOC_MV_UNKNOWN,
                            Pack_FW2_Diag(soldier_reset_cause, time_uncertain,
                                          0u /* voc_attempt */, fc_hiwater_degraded),
                            (grace_hello || tx_deferred)
                                ? (uint8_t)FW2_VPD_INDEX_NONE
                                : Bme280_Sense_Vpd_Index(&g_bme280_ops, &hi2c_sense,
                                                         Bme280_Hal_Power) /* vpd_index */,
                            wire_ema_delta_t_s /* [E.63 (г)] = вхід GP */,
                            ccm_pt);
#endif

    if (grace_hello) {
      // [ARCH.41-C] Лоренц відкладено до першого beacon'а: cold-start
      // деривація від застарілого epoch_day отруїла б RTC-ланцюг траєкторії.
      // lorenz_state_valid (ECB-збірка) лишається 0 → стан у RTC не пишеться; після синку
      // перша деривація піде з ПРАВИЛЬНОЇ доби — серверу не доведеться
      // вгадувати кандидатів. ⚠️ [FW.66] Але серверу, що має хвіст цього дерева,
      // доба не допоможе: він не ре-якориться (біта cold-start на дроті немає) —
      // docs/03_04 §7.3 (в).
    } else if (mrb) {
      Soldier_Contract_Window(1u);   // [SEC.20] закриває рядок після mrb_full_gc
      // [FIX: mruby Heap Fragmentation] Зберігаємо стан арени GC перед кожним
      // виконанням. Після отримання результату — відновлюємо. Це запобігає
      // повільному «витоку» пам'яті через тижні безперервної роботи.
      int arena_idx = mrb_gc_arena_save(mrb);

#if FW2_CCM_ENABLED
      {
          // ⚖️ [FW.66 S4] Контракт CCM-ери (bio_contracts/ccm_contract.rb): без Лоренца, ABI
          // (заморожений фліпом — C-міст OTA не оновлює) — `ccm_state(pt)`, 14 байт plaintext →
          // байт статусу [status:2 = 0 | growth_points:5]. Контракт ECB-ери (лише
          // `calculate_state`) тут падає NoMethodError-ом → VM_ERROR, а не біжить із чужими
          // аргументами.
          mrb_value pt_str = mrb_str_new(mrb, (const char *)ccm_pt, FW2_CCM_PLAINTEXT_LEN);
          mrb_value ruby_result = mrb_funcall_argv(mrb, mrb_top_self(mrb),
              mrb_intern_lit(mrb, "ccm_state"), 1, &pt_str);
          if (!mrb->exc && mrb_integer_p(ruby_result) &&
              Ccm_Contract_Status_Ok((long long)mrb_integer(ruby_result))) {
              lora_payload[10] = (uint8_t)mrb_integer(ruby_result);
              ota_vm_error_streak = 0; // [SEC.20] успіх — ланцюг збоїв обірвано
          } else {
              Soldier_Contract_Failed(mrb);
          }
      }
#else
      // [SEC.11 / FW.30] Cold-start: якщо стан не відновлено з RTC — деривуємо
      // початкові координати з K_seed. Потрібен валідний lorenz_seed.
      if (!lorenz_state_valid) {
          if (lorenz_seed_valid) {
              Derive_Cold_Start_State(&lorenz_x, &lorenz_y, &lorenz_z);
              lorenz_state_valid = 1;
          }
          // Якщо seed теж невалідний — lorenz_state_valid залишається 0,
          // і нижче буде BIO_STATUS_VM_ERROR (пристрій не provisioned).
      }

      if (lorenz_state_valid) {
          // [SEC.11 / FW.30] Єдиний виклик calculate_state (9 аргументів — ABI-підлога, 03_04).
          // Повертає [payload_byte, x_final, y_final, z_final].
          // [E.63] delta_t_for_lorenz/vcap_for_lorenz обчислені над гілкуванням
          // Фази 3 (контракт «wire = вхід GP» — те саме сатуроване число йде
          // у wire-байти 20..21). delta_t живить growth_points напряму
          // (Metabolic.homeostasis_gp, 03_04 §4.3); β лишається фіксованим (BASE_BETA) —
          // стара FW.5 β-перетурбація реверсована.
          mrb_value args[9];
          args[0] = mrb_float_value(mrb, (double)lorenz_x);
          args[1] = mrb_float_value(mrb, (double)lorenz_y);
          args[2] = mrb_float_value(mrb, (double)lorenz_z);
          args[3] = mrb_fixnum_value((int8_t)lora_payload[6]); // Температура
          // [ARCH.41-B] sentinel ⇒ Лоренц рахується з acoustic=0 на ОБОХ
          // сторонах (сервер нейтралізує 0xFE→0 до DCI) — інакше 0xFE=254
          // штовхав би σ у clamp і спотворював біостатус.
          args[4] = mrb_fixnum_value(time_uncertain ? 0 : lora_payload[7]); // Акустика
          args[5] = mrb_fixnum_value((mrb_int)delta_t_for_lorenz); // [E.63] delta_t → growth_points
          args[6] = mrb_fixnum_value((mrb_int)vcap_for_lorenz);    // [E.63] vcap (reserved)
          // Смуга — заводські константи (= BioContract::CRITICAL_Z_MIN/MAX): інших
          // Солдат не приймає й не тримає (FW.66, ../common/lorenz_thresholds.h).
          double band[2];
          Lorenz_Band_Args(LORENZ_DEFAULT_Z_MIN_X100, LORENZ_DEFAULT_Z_MAX_X100, band);
          args[7] = mrb_float_value(mrb, band[0]);
          args[8] = mrb_float_value(mrb, band[1]);

          mrb_value ruby_result = mrb_funcall_argv(mrb, mrb_top_self(mrb),
              mrb_intern_lit(mrb, "calculate_state"), 9, args);

          if (!mrb->exc && mrb_array_p(ruby_result) && RARRAY_LEN(ruby_result) == 4) {
              // Витягуємо payload_byte та оновлений стан траєкторії
              lora_payload[10] = (uint8_t)mrb_fixnum(mrb_ary_entry(ruby_result, 0));
              lorenz_x = (float)mrb_float(mrb_ary_entry(ruby_result, 1));
              lorenz_y = (float)mrb_float(mrb_ary_entry(ruby_result, 2));
              lorenz_z = (float)mrb_float(mrb_ary_entry(ruby_result, 3));
              ota_vm_error_streak = 0; // [SEC.20] успіх — ланцюг збоїв обірвано
          } else {
              lorenz_state_valid = 0; // Скидаємо для наступного циклу
              Soldier_Contract_Failed(mrb);
          }
      } else {
          // [SEC.11 / FW.30] Ні RTC state, ні K_seed не доступні.
          // Пристрій не provisioned або Flash пошкоджений.
          lora_payload[10] = BIO_STATUS_VM_ERROR;
      }

#endif

      mrb_gc_arena_restore(mrb, arena_idx);

      // [FW.55] Детерміністичне прибирання: VM живе вічно (один mrb_open на
      // життя), тож сміття викликів копичилось би до GC-порогу (~2×live) —
      // на 64КБ SRAM це майже стеля, і доля купи залежала б від reactive
      // OOM→GC→retry. Повний GC тут — субмілісекунди раз на пробудження:
      // купа повертається до живого мінімуму ще ДО сну. Зловлено фіт-гейтом
      // QEMU-ноги (03_01 §12.7).
      mrb_full_gc(mrb);
      Soldier_Contract_Window(0u);
    } else {
      // Якщо VM не запустилася при старті через нестачу пам'яті
      lora_payload[10] = BIO_STATUS_VM_ERROR;
    }

    // [FW.29] Clear PANIC_FLAG_BIT in normal packets — bit 7 is reserved for panic only
    lora_payload[10] &= ~PANIC_FLAG_BIT;

    // =========================================================================
    // ФАЗА 4: ПЕРЕДАЧА ДАНИХ (AES-128 LoRa post-ARCH.42 + Mesh)
    // =========================================================================

    // [FW.10] Зимовий кенозис передачі: при лютому морозі (нижче −15°C, строге `<`)
    // краще промовчати й зберегти тепло: пропускаємо Фази 4–4.5 і одразу падаємо у
    // Кенозис. Передумова гейта стояла на іоністорі-накопичувачі, чий ESR на морозі
    // зростав; у вузлі на первинному елементі такого накопичувача немає, а сам гейт
    // лишено без змін — прошивка за LDO поводиться як раніше (01_03 §4, Б3 «тракт»).
    // Предикат і його стеля (Vcap-половина у полі вироджена, ARCH.99) — tx_defer.h;
    // рішення взято у Фазі 1 (`tx_deferred`).
    if (tx_deferred) {
        goto phase5_kenosis;
    }

    // [FIX: LoRa Collision Storm] Рандомізована затримка 0-500 мс перед TX.
    // Якщо 100 дерев прокинуться одночасно (грім, землетрус), без jitter
    // вони заб'ють ефір колізіями. HRNG дає апаратну ентропію з теплового шуму.
    {
        uint32_t random_jitter = 0;
        HAL_RNG_GenerateRandomNumber(&hrng, &random_jitter);
        HAL_Delay(random_jitter % TX_JITTER_MAX_MS);
    }

    // 1. Якщо у нас є чужий зашифрований пакет (Mesh), спочатку відправляємо його
    if (has_mesh_relay) {
        // [FW.61] Чужий кадр відлітає цілком (16 Б @ SF9 ≈ 165 мс + запас) —
        // лише тоді власний Send: інакше він переписав би буфер, з якого модем
        // ще читає.
        HAL_Delay(Lora_Phy_Send(mesh_relay_payload, 16, LORA_PHY_PREAMBLE_SYMBOLS));
        has_mesh_relay = 0; // Пакет відправлено, очищаємо пам'ять
    }

    // 2-3. Шифруємо і відправляємо. [ARCH.41-C] У grace-вікні замість
    // телеметрії летить hello 0x56 (DID + Vcap + TIME_REQ): Королева
    // відповість маяком (перемотка last_beacon_time) — і лише ним: рефлексу
    // на hello вона не стріляє (FW.68), бо вухо бере один пакет, і першим мусить
    // бути маяк. Вікно слухання (Фаза 4.5) спільне — маяк буде почуто цим же
    // пробудженням; OTA чекає кінця grace.
    if (grace_hello) {
        uint8_t hello_plain[SYNC_REQ_PACKET_SIZE];
        Build_Time_Sync_Request_Payload(hello_plain, tree_did,
                                        0u /* ніколи не чули */, vcap_voltage);
        HAL_CRYP_Encrypt(&hcryp, (uint32_t*)hello_plain, 4, (uint32_t*)encrypted_payload, 1000);
        HAL_Delay(Lora_Phy_Send(encrypted_payload, 16, LORA_PHY_PREAMBLE_SYMBOLS));
        // Cooldown НЕ чіпаємо: grace-hello летить КОЖНЕ пробудження навмисно
        // (замість телеметрії — щоб кожне пробудження дало Королеві привід
        // перемотати маяк); cooldown належить сплячому drift-watchdog'у
        // (0x56 ПОВЕРХ телеметрії).
    } else {
        // [ARCH.102] Прапорець спільний для обох збірок: у CCM-гілці передача
        // умовна (білд кадру може не вдатись), у ECB — безумовна, а лічильник
        // мусить споживатись рівно там, де кадр справді пішов.
        uint8_t telemetry_sent = 0u;
#if FW2_CCM_ENABLED
        // [FW.2 · FW.66] Wire-rev2.2: телеметрія = 30B CCM замість 16B ECB. Plaintext уже
        // складено у Фазі 3 (той самий, що бачив контракт, FW.66 S4) — лишається вписати
        // StatusByte після FW.29-маски. Збій збірки (HAL захрип) → мовчимо цей цикл: 16B-фолбек
        // у CCM-ері Королева однаково дропне (atomic-cutover).
        uint8_t ccm_air[FW2_CCM_AIR_PACKET_LEN];
        Ccm_Pt_Set_Status(ccm_pt, lora_payload[10]);
        if (Soldier_Build_CCM_LoRa_Packet(tree_did, ccm_pt,
                                          Soldier_Pack_Gossip_Ts_Byte(soldier_unix_ts),
                                          ccm_air) == HAL_OK) {
            HAL_Delay(Lora_Phy_Send(ccm_air, FW2_CCM_AIR_PACKET_LEN, LORA_PHY_PREAMBLE_SYMBOLS));
            telemetry_sent = 1u;
        }
#else
        HAL_CRYP_Encrypt(&hcryp, (uint32_t*)lora_payload, 4, (uint32_t*)encrypted_payload, 1000);
        // [FW.61] Чекаємо, доки кадр відлетить: наступна команда радіо тут —
        // `Radio.Rx` Фази 4.5, і посеред ефіру вона обриває телеметрію.
        HAL_Delay(Lora_Phy_Send(encrypted_payload, 16, LORA_PHY_PREAMBLE_SYMBOLS));
        telemetry_sent = 1u;
#endif

        // ⚠️ [FW.66] CCM-кадр wire-rev2.2 акустики не везе (байт 11 — SEC.20-звіт), тож у
        // CCM-збірці «поїхало» на дріт рівно нуль; споживати знімок тут не губить нічого
        // лише тому, що з HW.30 інкременту немає і знімок завжди 0.
        // [ARCH.102] Спожити рівно СТІЛЬКИ, скільки поїхало на дріт. Віднімання,
        // не обнулення: між знімком і передачею лічильник не росте (з HW.30
        // інкременту немає взагалі), але віднімання лишається правдивим і
        // тоді, коли це зміниться. Незʼїдений залишок доживає до наступного TX.
        //
        // Гард несе ВАРІАНТ ЗБІРКИ, а не поточну гілку: під `FW2_CCM_ENABLED`
        // передача умовна (пак може віддати не HAL_OK), тож лічильник не сміє
        // з'їстися на кадрі, що НЕ поїхав. У живій ECB-збірці `Radio.Send`
        // безумовний, отже прапорець тут завжди 1 — саме це й бачить cppcheck,
        // аналізуючи одну конфігурацію. Прибрати гард не можна: він оживає рівно
        // тоді, коли CCM знімуть зі стенда, а дублювати виклик у обидві гілки
        // означало б два доми одного споживання.
        // cppcheck-suppress knownConditionTrueFalse
        if (telemetry_sent) {
            __disable_irq();
            acoustic_events = Acoustic_Ledger_Consume(acoustic_events, acoustic_snapshot);
            __enable_irq();
        }

        // [FW.20-S2 3/5] Сторожовий пес часу подає голос: ≈12 год пробуджень
        // без голосу Королеви → зойк 0x56 ПОВЕРХ телеметрії (перший — одразу,
        // далі cooldown ≈1 год). Королева перемотує такт маяка → re-sync цим
        // же пробудженням (вікно Фази 4.5 нижче вже відкрите). Пасивний шлях
        // сам не гарантує: вухо 600 мс/цикл проти 15-хв такту ловить маяк у
        // середньому раз на ~12 год — впритул до порога watchdog'а. У grace-
        // вікні сюди не потрапляємо (гілка hello вище), а після нього при
        // німому часі зойк і є rate-limited продовженням hello.
        if (Soldier_Should_Request_Time_Sync()) {
            uint8_t sync_plain[SYNC_REQ_PACKET_SIZE];
            Build_Time_Sync_Request_Payload(sync_plain, tree_did,
                                            Soldier_Seconds_Since_Last_Sync(),
                                            vcap_voltage);
            // Телеметрія вже відлетіла цілком (Send вище дочекався свого ефіру).
            HAL_CRYP_Encrypt(&hcryp, (uint32_t*)sync_plain, 4, (uint32_t*)encrypted_payload, 1000);
            HAL_Delay(Lora_Phy_Send(encrypted_payload, 16, LORA_PHY_PREAMBLE_SYMBOLS));
            wakeups_since_sync_request = 0; // мітка зойка — cooldown пішов
            sync_request_ever = 1;
        }
    }

    // [SEC.21] Слід канарки → ефір: 0x57 ПОВЕРХ телеметрії (патерн
    // drift-watchdog'а 0x56), по одному пострілу на пробудження, всього 3.
    // Після третього слід гаситься — Phase 5 понесе DR0[10]=0; Королева
    // читає кадр сама (транзишн-ключ, дзеркало 0x55/0x56) → ring → Rails.
    if (canary_evt_shots > 0u) {
        uint8_t evt_plain[DEVICE_EVT_PACKET_SIZE];
        Device_Event_Build(evt_plain, tree_did, DEVICE_EVT_CANARY_TRIP,
                           0u /* arg — резерв (PC/LR-фрагмент) */,
                           ++canary_evt_seq, vcap_voltage);
        // Попередній кадр уже відлетів цілком (кожен Send дочікує свого ефіру).
        HAL_CRYP_Encrypt(&hcryp, (uint32_t*)evt_plain, 4, (uint32_t*)encrypted_payload, 1000);
        HAL_Delay(Lora_Phy_Send(encrypted_payload, 16, LORA_PHY_PREAMBLE_SYMBOLS));
        if (--canary_evt_shots == 0u) canary_tripped = 0;
    }

    // =========================================================================
    // ФАЗА 4.5: ЕНЕРГОЕФЕКТИВНИЙ СЛУХ (Directed Mesh & OTA)
    // =========================================================================

    // Слухаємо ефір ТІЛЬКИ якщо ми багаті на енергію (напруга > 2.8В)
    if (vcap_voltage > VCAP_LISTEN_THRESHOLD) {
#if ARCH26_CAD_ENABLED
        // [ARCH.26 L3] Нюх Провідника: кожні CAD_SNIFF_PERIOD_S — мс-CAD.
        // Host-half wiring: справжня економія (нюх-ЗАМІСТЬ-повного-RX у
        // WUT-циклі, g_cad_activity як воротар вуха) — bench; тут глю
        // під тим самим vcap-гейтом, що й вухо, яке нюх відкриває.
        if (Cad_Sniff_Due((uint8_t)(g_node_role == ROLE_PROVISIONER),
                          Wall_Seconds_Now(), g_last_cad_sniff_wall,
                          CAD_SNIFF_PERIOD_S_DEFAULT)) {
            g_cad_activity = 0u;
            Radio.StartCad();                 // вердикт прийде в OnCadDone
            g_last_cad_sniff_wall = Wall_Seconds_Now();
        }
#endif
        lora_rx_flag = 0;
        Lora_Phy_Listen(LORA_RX_TIMEOUT_MS);

        uint32_t rx_start_time = HAL_GetTick();
        while((HAL_GetTick() - rx_start_time) < LORA_RX_LOOP_MS) {
            if(lora_rx_flag == 1) {
                // [FW.2 · FW.17] Розрізнення за довжиною ДО будь-якого декрипту
                // (ungated — вірно в обох ерах): 16 Б — ECB-кадри Королеви на
                // KEYB (маяк / OTA / печатка / mesh); будь-яка інша — лише
                // адресна команда під сесійним ключем цього вузла (03_05 §2.5,
                // секція 1.14), а решта (30-Б CCM-кадр сусіда тощо) гине там же:
                // не та довжина для опкоду або чужий DID. 30-Б кадр, прогнаний
                // ECB'ом, давав ~1/256 шанс хибно зійтися на 0x99/0x9B і отруїти
                // ota_buffer/печатку. CCM-телеметрію Солдат свідомо НЕ
                // ретранслює: mesh-TTL живе у шифртексті — рішення відкладено
                // до ARCH.26 (03_05 §2.1 «Відкриті спостереження»).
                if (incoming_lora_size != 16) {
#if DL_CCM_RX_ENABLED
                    Soldier_Dl_Cmd_Receive((const uint8_t*)incoming_lora_payload,
                                           incoming_lora_size);
#endif
                    break; // один пакет за пробудження (re-request Фази 4.5 живий)
                }

                // МИ ЗЛОВИЛИ ПАКЕТ! Розшифровуємо його.
                uint16_t blocks = incoming_lora_size / 4;
                HAL_CRYP_Decrypt(&hcryp, (uint32_t*)incoming_lora_payload, blocks, (uint32_t*)decrypted_rx_payload, 1000);

                // Сценарій 0: [FW.20-S1] Маяк синхронізації часу від Королеви (0x9C).
                // [SEC.42] Розбір і застосування — одна функція (wall_time.h), спільна з host-тестами:
                // маяк без MAC і FC, тож повтор старого ставив би годинник назад і вкорочував наступний
                // delta_t; назад календар іде не далі за дрейф від синку, база delta_t — за ФАКТИЧНИМ
                // кроком, мітка синку й сторож — лише за записом, що ліг. [FW.49 S1] UTC у RTC-календар:
                // delta_t/epoch_day переживають STOP2 без tick-екстраполяції.
                // 🔒 Брауноут посеред коміту безпечний без прапорця: PVD-рятівник пише в DR1 нуль ЗАВЖДИ
                // (HAL_PWR_PVDCallback, FW.49) — не нескориговану базу й не пропуск запису.
                const SilkenBeaconRx beacon = Silken_Beacon_Receive(&soldier_calendar_ops, decrypted_rx_payload,
                                                                    incoming_lora_size, &soldier_unix_ts,
                                                                    &last_wakeup_timestamp, &wakeups_since_sync);

                if (beacon.is_beacon) {
                    if (beacon.committed) soldier_unix_ts_local_tick = HAL_GetTick();

                    // [FW.20-S2] Біт 7 байту 9: 1 = пряма трансляція від Королеви; 0 = relay
                    // або легасі-маяк. Арбітражу між двома маяками ще НЕМАЄ (повний FW.20-S2) —
                    // лише фіксуємо у RAM, щоб upper layers (CAD relay) могли консультуватись.
                    time_source_authoritative = beacon.authoritative;

#if ARCH26_TDMA_ENABLED
                    // [ARCH.26 L2] Байти 5..8 — слот-розкладка синхронних
                    // вікон. Parse fail-closed (нулі/сміття → disabled);
                    // наступне вікно = Tdma_Next_Window_Start(&g_tdma_schedule,
                    // Wall_Seconds_Now()) → вхід для WUT-армінгу, коли TDMA прокинеться
                    // (00_07 ARCH.26; тоді він заміняє зсув періоду WUT — 03_01 §1.10).
                    (void)Tdma_Parse_Beacon_Bytes(&decrypted_rx_payload[5],
                                                  &g_tdma_schedule);
#endif

#if FW20_MESH_RELAY_ENABLED
                    // [FW.20-S2 4/5] Провідник несе голос далі. Енергогейт
                    // успадковано: ця гілка живе лише при vcap > LISTEN-
                    // порога, а роль PROV — еліта з надлишком (ARCH.27).
                    // Mark — RAM одразу після TX; запис 0x20 у Flash — у
                    // КЕНОЗИСІ (program не сміє лягати під RX-вікно).
                    if (beacon.beacon_ts != 0) {
                        uint8_t  relay_plain[BEACON_PLAINTEXT_SIZE];
                        uint32_t relay_now = HAL_GetTick();
                        BeaconRelayResult rr = Soldier_Try_Relay_Time_Beacon(
                            decrypted_rx_payload, g_node_role,
                            relay_now, relay_now,
                            soldier_kv_mounted ? &beacon_dedup : NULL,
                            relay_plain);
                        if (rr == BEACON_RELAY_OK) {
                            HAL_CRYP_Encrypt(&hcryp, (uint32_t*)relay_plain, 4,
                                             (uint32_t*)encrypted_payload, 1000);
                            // Після `break` нижче — кінець прийому (Radio.Standby), а сон радіо —
                            // на вході у Фазу 5: кадр мусить відлетіти ДО обох.
                            HAL_Delay(Lora_Phy_Send(encrypted_payload, BEACON_PLAINTEXT_SIZE,
                                                    LORA_PHY_PREAMBLE_SYMBOLS));
                            Beacon_Dedup_Mark(&beacon_dedup,
                                              Beacon_Dedup_Gen(beacon.beacon_ts));
                        }
                    }
#endif
                    // Один RX-пакет за пробудження (FW.52 ADR) — спати.
                    break;
                }

                // [FW.17 · 03_05 §2.5] Адресних команд (0x9E) на
                // 16-байтному ECB-шляху НЕМАЄ і не повертати: живий приймач під
                // кластерним KEYB дав би будь-кому з вкраденою платою командувати
                // кожним вузлом. Їх несе лише CCM-кадр (гілка довжини ≠ 16 вище).

                // Сценарій А1: [FW.23] Ed25519-печатка OTA (0x9B) — 7 LoRa-блоків
                // після тіла прошивки: 6 несуть 64-байтний підпис, 7-й — version_id
                // над (bytecode || version_id_be || total_chunks_be).
                if (decrypted_rx_payload[0] == OTA_SEAL_MARKER) {
                    // [FW.68] Трейлер чужої кампанії (total ≠ total нашого збирання тіла) —
                    // шум: інакше він мовчки перезаписав би печатку, і чесне тіло дістало б REJECT.
                    // Іде в той самий streak, що й чужий чанк тіла (FW.53): дерево, яке проспало
                    // свою печатку, на N поспіль чужих блоках відпускає мертву кампанію й може
                    // приєднатись до нової, а не чекає вічно.
                    if (!Ota_Seal_Block_Belongs((const uint8_t*)decrypted_rx_payload,
                                                incoming_lora_size, ota_total_chunks)) {
                        if (ota_total_chunks != 0 &&
                            ++ota_total_mismatch_streak >= OTA_MISMATCH_RESET_THRESHOLD) {
                            Reset_Ota_Assembly();
                        }
                        break;
                    }
                    ota_total_mismatch_streak = 0;
                    const uint8_t segs_before = ota_seal_segments_received;
                    int rc = Ota_Seal_Parse_Chunk((const uint8_t*)decrypted_rx_payload,
                                                  incoming_lora_size,
                                                  received_ota_seal,
                                                  &received_ota_version,
                                                  &ota_seal_segments_received);
                    // rc=1 ⇒ печатка/версія лягли на місце; rc=0 ⇒ не наш marker
                    // (сюди ми б не зайшли); rc=-1 ⇒ невалідна (size/seg_idx) —
                    // мовчки відкидаємо, як ефірний шум.
                    (void)rc;
                    // Новий блок печатки — теж нове слово: лічильник тиші й відступ — у нуль.
                    if (ota_seal_segments_received != segs_before) {
                        ota_silent_wakeups = 0;
                        ota_rereq_backoff  = 0;
                    }

                    // [FW.23] Печатка могла прийти ПІСЛЯ останнього чанка тіла —
                    // тоді саме вона довершує OTA. Якщо тіло вже зібране й тепер є
                    // всі 7 трейлер-блоків → фіналізуємо тут (дзеркало 0x99-гілки).
                    uint16_t data_len = 0;
                    OtaFinalizeVerdict verdict = Ota_Seal_Try_Finalize(
                        ota_buffer, ota_bytes_received,
                        ota_chunks_received, ota_total_chunks,
                        ota_seal_segments_received,
                        ota_seal_pubkey, ota_seal_pubkey_valid,
                        received_ota_version, received_ota_seal,
                        &data_len);

                    // [SEC.20] Печатка довела справжність, але не свіжість:
                    // старе валідно-підписане слово (replay/downgrade) чекає
                    // тієї ж жертви лжемагії, що й крипто-відмова — bio_contract
                    // тече лише вперед.
                    if (verdict == OTA_FINALIZE_APPLY &&
                        !Ota_Version_Is_Fresh(&soldier_kv, soldier_kv_mounted, received_ota_version)) {
                        verdict = OTA_FINALIZE_REJECT;
                    }
                    if (verdict == OTA_FINALIZE_APPLY) {
                        Write_OTA_Contract_To_Flash(ota_buffer, data_len, received_ota_version);
                        Ota_Version_Commit(&soldier_kv, soldier_kv_mounted, received_ota_version);
                        NVIC_SystemReset();
                    } else if (verdict == OTA_FINALIZE_REJECT) {
                        if (ota_bytes_received >= 4) {
                            ota_buffer[0] = 0;
                            ota_buffer[1] = 0;
                            ota_buffer[2] = 0;
                            ota_buffer[3] = 0;
                        }
                        Reset_Ota_Assembly();
                    }
                    // WAIT: тіло ще не зібране — печатка чекає на свої чанки тіла.
                    break;  // Не ретранслюємо печатку (TTL=1 для downlink)
                }

                // Сценарій А: OTA Оновлення від Королеви (Пакет починається з OTA_MARKER)
                if (decrypted_rx_payload[0] == OTA_MARKER) {                    // [FIX: AUDIT] Перевірка мінімального розміру пакета (5 байт заголовок + 1 байт даних)
                    if (incoming_lora_size < MIN_OTA_PACKET_SIZE) {
                        lora_rx_flag = 0;
                        break;
                    }

                    // 16-bit big-endian index та total (5 байт заголовок: 1 маркер + 2 index + 2 total)
                    uint16_t chunk_idx = ((uint16_t)decrypted_rx_payload[1] << 8) | decrypted_rx_payload[2];
                    uint16_t incoming_total = ((uint16_t)decrypted_rx_payload[3] << 8) | decrypted_rx_payload[4];
                    uint8_t chunk_size = (uint8_t)(incoming_lora_size - OTA_HEADER_SIZE);

                    // [FIX: AUDIT] Валідація: total_chunks не повинно змінюватися між пакетами.
                    // [FW.53] ...але мертва кампанія не має права блокувати живу:
                    // N поспіль чужих total → стираємо незавершену збірку (deadlock-захист).
                    if (ota_total_chunks != 0 && incoming_total != ota_total_chunks) {
                        if (++ota_total_mismatch_streak >= OTA_MISMATCH_RESET_THRESHOLD) {
                            Reset_Ota_Assembly();  // [FW.23] повне скидання (вкл. version/streak)
                        }
                        break; // Цей чанк ігноруємо; наступні почнуть нову збірку
                    }
                    ota_total_mismatch_streak = 0;

                    ota_total_chunks = incoming_total;

                    // Явне приведення типів для розрахунку зміщення (MISRA C)
                    uint32_t offset = (uint32_t)chunk_idx * (uint32_t)chunk_size;

                    // [FIX: AUDIT CRITICAL] Повна перевірка меж:
                    // 1. chunk_idx < 256 (розмір бітової карти)
                    // 2. Не дублікат
                    // 3. offset + chunk_size <= 1024 (розмір ota_buffer)
                    if (chunk_idx < sizeof(ota_chunk_received) &&
                        !ota_chunk_received[chunk_idx] &&
                        (offset + chunk_size) <= sizeof(ota_buffer)) {

                        memcpy(&ota_buffer[offset], &decrypted_rx_payload[OTA_HEADER_SIZE], chunk_size);
                        ota_chunk_received[chunk_idx] = 1; // Цей шматок прошивки тепер наш
                        ota_chunks_received++;
                        ota_bytes_received += chunk_size;
                        // [FW.27-B] Солдат пам'ятає, що чув голос Королеви:
                        // tick = маркер «вже чули», лічильник тиші — в нуль.
                        // Достатньо тихих пробуджень — і він озветься
                        // перепитати про пропуски.
                        ota_last_chunk_rx_tick = HAL_GetTick();
                        ota_silent_wakeups = 0;
                        ota_rereq_backoff  = 0;

                        // [FW.23] Останній чанк ТІЛА міг прийти раніше за печатку
                        // (Королева шле тіло → потім печатку). Ota_Seal_Try_Finalize
                        // дає WAIT, якщо ще нема всіх 7 трейлер-блоків — тоді НІЧОГО
                        // не чіпаємо: зібране тіло чекає, а фіналізацію довершить
                        // 0x9B-гілка, коли долетить остання печатка. Запис у Flash і
                        // ребут — лише коли magic і Ed25519-печатка розчинились.
                        uint16_t data_len = 0;
                        OtaFinalizeVerdict verdict = Ota_Seal_Try_Finalize(
                            ota_buffer, ota_bytes_received,
                            ota_chunks_received, ota_total_chunks,
                            ota_seal_segments_received,
                            ota_seal_pubkey, ota_seal_pubkey_valid,
                            received_ota_version, received_ota_seal,
                            &data_len);

                        // [SEC.20] Свіжість поверх справжності — див. 0x9B-гілку.
                        if (verdict == OTA_FINALIZE_APPLY &&
                            !Ota_Version_Is_Fresh(&soldier_kv, soldier_kv_mounted, received_ota_version)) {
                            verdict = OTA_FINALIZE_REJECT;
                        }
                        if (verdict == OTA_FINALIZE_APPLY) {
                            Write_OTA_Contract_To_Flash(ota_buffer, data_len, received_ota_version);
                            Ota_Version_Commit(&soldier_kv, soldier_kv_mounted, received_ota_version);
                            NVIC_SystemReset();
                        } else if (verdict == OTA_FINALIZE_REJECT) {
                            // Жертовне знищення лжемагії: CRC/брама/ключ впали —
                            // стираємо magic у RAM-bytecode. Прибирання, не захист:
                            // boot контракт бере лише з Flash, а .bss скидається;
                            // захищає те, що запис у Flash стоїть лише за APPLY.
                            if (ota_bytes_received >= 4) {
                                ota_buffer[0] = 0;
                                ota_buffer[1] = 0;
                                ota_buffer[2] = 0;
                                ota_buffer[3] = 0;
                            }
                            Reset_Ota_Assembly();
                        }
                        // OTA_FINALIZE_WAIT: тіло зібране, печатка ще летить — чекаємо.
                    }
                }
#if !FW2_CCM_ENABLED
                // Сценарій Б: Mesh Естафета (Чужі дані на 16 байт)
                // [FW.2 (в)] CCM-ера ховає естафету ЗА ГЕЙТ: телеметрія й
                // panic сусідів стають 30B (гинуть на RX-guard вище до
                // декрипту), а session-ключі per-device — чужий кадр однаково
                // нечитний. 16B тут лишився б тільки легасі/чужий ефір —
                // релей сміття марнує мДж. Star-only = свідома ціна фліпа
                // (ARCH.43 резолюція «прийняти на поточному TRL»); mesh
                // повертається лише з addressing-шаром ARCH.43.
                else if (incoming_lora_size == 16 &&
                         !Soldier_Is_Uplink_Control((const uint8_t*)decrypted_rx_payload)) {
                    // [FW.18b] Байт 11 — бітфілд: живість пакета = лише
                    // нижні 3 біти TTL, верхні 5 — лічильник origin-Солдата
                    // (інакше чужий ненульовий лічильник = вічний релей).
                    uint8_t incoming_ttl = Ttl_Byte_Ttl(decrypted_rx_payload[11]);

                    if (incoming_ttl > 0) {
                        // Витягуємо DID відправника (перші 4 байти)
                        uint32_t incoming_did = ((uint32_t)decrypted_rx_payload[0] << 24) |
                            ((uint32_t)decrypted_rx_payload[1] << 16) |
                            ((uint32_t)decrypted_rx_payload[2] << 8)  |
                            (uint32_t)decrypted_rx_payload[3];

                        // Захист від власного відлуння (Ігноруємо свій голос)
                        if (incoming_did == tree_did) {
                            break; // Миттєво припиняємо слухати ефір, йдемо спати
                        }

                        // Логіка Checkerboard (Захист від пінг-понгу)
                        // [FW.21] Перевіряємо всі 3 слоти кешу пліток
                        uint8_t is_known_did = 0;
                        for(int i = 0; i < MESH_DID_CACHE_SIZE; i++) {
                            if (recent_mesh_dids[i] == incoming_did) {
                                is_known_did = 1;
                                break;
                            }
                        }

                        // Якщо пакет ще "живий", І ми його ще не пересилали
                        if (!is_known_did) {
                            // Зменшуємо TTL (лічильник origin'а — недоторканий)
                            decrypted_rx_payload[11] = Ttl_Byte_Decrement(decrypted_rx_payload[11]);

                            // Зашифровуємо змінений пакет назад для зберігання
                            HAL_CRYP_Encrypt(&hcryp, (uint32_t*)decrypted_rx_payload, 4, (uint32_t*)mesh_relay_payload, 1000);
                            has_mesh_relay = 1;

                            // Оновлюємо кеш "пліток" (зсуваємо старі записи, додаємо новий)
                            // [FW.21] Зсув на 2 слоти
                            for (int i = MESH_DID_CACHE_SIZE - 1; i > 0; i--)
                                recent_mesh_dids[i] = recent_mesh_dids[i - 1];
                            recent_mesh_dids[0] = incoming_did;
                        }
                    }
                }
#endif // !FW2_CCM_ENABLED — Сценарій Б (естафета) живе лише в ECB-еру

                break; // Виходимо з циклу
            }
            HAL_IWDG_Refresh(&hiwdg);
        }
        // Кінець прийому. Вікно — лише програмний таймер (RxTimeout у Солдата
        // NULL, апаратний тайм-аут ≈ 65 с), а Set_Sleep радіо приймає ЛИШЕ зі
        // Standby (RM0461 Rev 11 §4.8.3) — без цього сон Фази 5 не спрацював би й
        // радіо слухало б далі (4.82 мА), а FW.27-B нижче передавав би з того ж буфера.
        Radio.Standby();

        // =====================================================================
        // [FW.27-B · FW.68] Magic Re-Request: Солдат подає голос про пропуски
        // =====================================================================
        // Збирання відкрите — бракує чанків тіла АБО, за повного тіла, блоків печатки, —
        // а вухо цього пробудження не почуло нового слова: ще одна тиха ніч у
        // лічильник. Десята (≈5 хв wall при циклі 26-32 с) — і Солдат стріляє зойком
        // (бітмап тіла або сентинел печатки з маскою). Королева зойк лише ЗАПИСУЄ, а
        // блоки віддає рефлекс-пострілом на наступні кадри цього дерева — по одному за
        // пробудження, у вухо, що вже слухає (⚖️ FW.68, 03_02 §5.1.3).
        const OtaReqKind req_kind = Ota_Req_Kind(ota_total_chunks, ota_chunks_received,
                                                 ota_seal_segments_received);
        if (Ota_Req_Silence_Due(req_kind, (uint8_t)(ota_last_chunk_rx_tick != 0),
                                &ota_silent_wakeups, ota_rereq_backoff)) {
            uint8_t req_payload[OTA_REQ_PACKET_SIZE] = {0};

            uint8_t any_missing = (req_kind == OTA_REQ_BODY)
                ? Ota_Req_Build_Body(tree_did, ota_total_chunks, ota_chunk_received,
                                     sizeof(ota_chunk_received), req_payload)
                : Ota_Req_Build_Seal(tree_did, ota_seal_segments_received, ota_total_chunks,
                                     req_payload);
            if (any_missing) {
                uint8_t encrypted_req[OTA_REQ_PACKET_SIZE] = {0};
                // Шифруємо запит (1 AES-128-ECB block = 16 байт = 4 слова, post-ARCH.42)
                HAL_CRYP_Encrypt(&hcryp, (uint32_t*)req_payload, 4,
                                  (uint32_t*)encrypted_req, 1000);
                // Далі Фаза 5 гасить радіо (Radio.Sleep) — зойк мусить відлетіти ДО.
                HAL_Delay(Lora_Phy_Send(encrypted_req, OTA_REQ_PACKET_SIZE,
                                        LORA_PHY_PREAMBLE_SYMBOLS));
                // Лічильник у нуль: Королева віддаватиме борг по блоку на наступних
                // кадрах; блок, що загубиться, перепитає наступна тиха серія. Без відповіді
                // серія подвоюється (OTA_REREQUEST_BACKOFF_MAX), новий блок скидає відступ.
                ota_silent_wakeups = 0;
                if (ota_rereq_backoff < OTA_REREQUEST_BACKOFF_MAX) ota_rereq_backoff++;
            }
        }
    }

    phase5_kenosis:
    // =========================================================================
    // ФАЗА 5: КЕНОЗИС (Абсолютний сон та збереження)
    // =========================================================================
    // [FW.54] Радіо спить на КОЖНОМУ шляху входу сюди: мороз (FW.10) стрибає
    // повз приймач, за vcap ≤ VCAP_LISTEN_THRESHOLD приймача немає зовсім, а
    // зойк OTA (FW.27-B) після TX лишає радіо в STDBY_RC — 0.7 мА проти 140 нА
    // сну (DS13105 Табл. 28). Set_Sleep приймається лише зі Standby (RM0461 Rev 11
    // §4.8.3), тож сюди радіо приходить у STDBY_RC (кінець прийому, TX_DONE,
    // стартова конфігурація) або вже сплячим (HAL будить його імпульсом NSS). Між
    // цим рядком і входом у сон радіо не будити; обидва правила стереже
    // `make -C firmware/test standby_wake`.
    Radio.Sleep();
#if DL_CCM_RX_ENABLED
    // [FW.17] Прийнята у вікні команда — першою: її ефект мусить устигнути в
    // блок FW.17 нижче в цьому ж КЕНОЗИСІ (секція 1.14).
    Soldier_Dl_Cmd_Commit();
#endif
    // [SEC.10/SEC.20/SEC.21/FW.59] DR0 — розкладка в soldier_dr0.h
    HAL_RTCEx_BKUPWrite(&hrtc, RTC_BKP_DR0, Soldier_Dr0_Word());
    HAL_RTCEx_BKUPWrite(&hrtc, RTC_BKP_DR1, last_wakeup_timestamp);
    HAL_RTCEx_BKUPWrite(&hrtc, RTC_BKP_DR2, has_mesh_relay);

    // Якщо є транзитний пакет (16 байтів), розкидаємо його на 4 регістри по 32 біти
    if (has_mesh_relay) {
        uint32_t r3 = ((uint32_t)mesh_relay_payload[0] << 24) | ((uint32_t)mesh_relay_payload[1] << 16) | ((uint32_t)mesh_relay_payload[2] << 8) | (uint32_t)mesh_relay_payload[3];
        uint32_t r4 = ((uint32_t)mesh_relay_payload[4] << 24) | ((uint32_t)mesh_relay_payload[5] << 16) | ((uint32_t)mesh_relay_payload[6] << 8) | (uint32_t)mesh_relay_payload[7];
        uint32_t r5 = ((uint32_t)mesh_relay_payload[8] << 24) | ((uint32_t)mesh_relay_payload[9] << 16) | ((uint32_t)mesh_relay_payload[10] << 8) | (uint32_t)mesh_relay_payload[11];
        uint32_t r6 = ((uint32_t)mesh_relay_payload[12] << 24) | ((uint32_t)mesh_relay_payload[13] << 16) | ((uint32_t)mesh_relay_payload[14] << 8) | (uint32_t)mesh_relay_payload[15];

        HAL_RTCEx_BKUPWrite(&hrtc, RTC_BKP_DR3, r3);
        HAL_RTCEx_BKUPWrite(&hrtc, RTC_BKP_DR4, r4);
        HAL_RTCEx_BKUPWrite(&hrtc, RTC_BKP_DR5, r5);
        HAL_RTCEx_BKUPWrite(&hrtc, RTC_BKP_DR6, r6);
    }

    // Зберігаємо кеш DID-ів у вічну пам'ять перед сном
    // [FW.21] 3 слоти (DR8, DR9, DR11); DR10/DR12 — EMA. Повна розкладка — 03_01 §2
    HAL_RTCEx_BKUPWrite(&hrtc, RTC_BKP_DR8, recent_mesh_dids[0]);
    HAL_RTCEx_BKUPWrite(&hrtc, RTC_BKP_DR9, recent_mesh_dids[1]);
    HAL_RTCEx_BKUPWrite(&hrtc, RTC_BKP_DR11, recent_mesh_dids[2]);

    // [FW.21] Стан EMA-фільтра — у RTC перед сном. Без перевірки маркера: холодний стан
    // пишеться так само, а на старті його впізнає відсутній 'E' (EMA_Pack_Dr12).
    HAL_RTCEx_BKUPWrite(&hrtc, RTC_BKP_DR10, soldier_ema.delta_t_x100);
    HAL_RTCEx_BKUPWrite(&hrtc, RTC_BKP_DR12, EMA_Pack_Dr12(&soldier_ema));

#if !FW2_CCM_ENABLED
    // [FW.6] Зберігаємо стан Атрактора Лоренца перед STOP2 (лише ECB-збірка — FW.66 (Б) · S5)
    // Якщо стан валідний — записуємо (x, y, z) + маркер LORENZ_STATE_MAGIC
    if (lorenz_state_valid) {
        HAL_RTCEx_BKUPWrite(&hrtc, RTC_BKP_DR16, float_to_uint32(lorenz_x));
        HAL_RTCEx_BKUPWrite(&hrtc, RTC_BKP_DR17, float_to_uint32(lorenz_y));
        HAL_RTCEx_BKUPWrite(&hrtc, RTC_BKP_DR18, float_to_uint32(lorenz_z));
        HAL_RTCEx_BKUPWrite(&hrtc, RTC_BKP_DR19, LORENZ_STATE_MAGIC);
    }
#endif

#if FW17_RATCHET_ENABLED
    // [FW.17] Ротація комітиться саме тут, у КЕНОЗИСІ: erase/program не сміє
    // лягти під LoRa RX-вікно (03_01 §2.3). Key_Ratchet_Commit пише версію
    // ПЕРШ ніж перемкнути ключ, тож перший кадр новим ключем означає, що boot
    // уже відтворить новий, — і бекенд закриває Dual-Key Grace саме на ньому.
    // Запис не вдався → вузол лишається на старому ключі, який бекенд у grace
    // ще тримає, і наступний КЕНОЗИС повторить. Power-cut після запису, до
    // перемикання, безпечний: boot відтворить ratchet^target(K0).
    if (lora_key_version_dirty && soldier_kv_mounted) {
        uint8_t key_bytes[KEY_RATCHET_KEY_LEN];
        Key_Ratchet_Words_To_Bytes(aes_key, key_bytes);
        if (Key_Ratchet_Commit(key_bytes, &lora_key_version, lora_key_target_version,
                               tree_did, Soldier_Persist_Key_Version, NULL)) {
            Key_Ratchet_Bytes_To_Words(key_bytes, aes_key);
            // [FW.2 (в)] Ратчет ротує ЛИШЕ session (KEYL): MX_CRYP_Init
            // повертає амбієнт = bcast_key, тож downlink НЕ глухне від ротації
            // (двоключова розв'язка); новий K_v застосує наступний
            // Silken_Ccm_Run. KEYB ратчет НЕ торкається — його ротація =
            // re-provision (як ключ печатки OTA).
            MX_CRYP_Init();
            lora_key_version_dirty = 0;
            Soldier_Dl_Settle_Dlfc(); // ефект уже в журналі — тепер і DLFC
        }
    }
#endif
#if FW2_CCM_ENABLED
    // [FW.2 TRL-7] Проактивне просування межі FC — у тій самій безпечній
    // фазі. Наступний TX підбирається до межі ближче ніж на MARGIN →
    // один dw-program ставить її на STRIDE уперед, і сторожа у Build_CCM
    // лишається мертвим кодом. fc_now == 0 — CCM у цьому втіленні ще не
    // передавав (магія DR15 не зведена), межі нічого не загрожує.
    if (soldier_kv_mounted) {
        uint32_t fc_now = Unpack_FW2_Frame_Counter(
            HAL_RTCEx_BKUPRead(&hrtc, RTC_BKP_DR15));
        if (fc_now != 0 &&
            Fc_Hiwater_Should_Advance(fc_hiwater_cache, fc_now + 1u) &&
            Fc_Hiwater_Advance(&soldier_kv, Fc_Hiwater_Target(fc_now),
                               &fc_hiwater_cache)) {
            fc_hiwater_degraded = 0; // межа знову попереду всіх переданих
        }
    }
#endif
#if FW20_MESH_RELAY_ENABLED
    // [FW.20-S2 4/5] Журнал поколінь маяка — у тій самій безпечній фазі.
    // Відмова запису не критична: dirty лишається, RAM-копія тримає дедуп
    // до сну, power-cut коштує однієї зайвої ретрансляції після ребуту.
    if (soldier_kv_mounted) {
        Beacon_Dedup_Persist(&soldier_kv, &beacon_dedup);
    }
#endif
#if FLASH_KV_BASE_ENABLED
    // [ARCH.28] Ущільнення журналу — спільне для всіх KV-споживачів, лише
    // у цій безпечній фазі (після TX, перед сном; erase ~десятки мс не
    // сміє лягти під LoRa RX-вікно). [SEC.20] version-hiwater пише 0x15 щоразу
    // на OTA APPLY — без compact сторінка переповниться (~254 APPLY), Put32
    // замерзне приплив і Get32 віддаватиме стару версію → replay-downgrade.
    if (soldier_kv_mounted && FlashKv_NeedsCompact(&soldier_kv, 8)) {
        FlashKv_Compact(&soldier_kv);
    }
#endif

    // [FIX: AUDIT Energy] Вимикаємо периферію перед STOP2 для мінімального споживання.
    // Без де-ініціалізації ці модулі тягнуть мікроампери навіть у STOP2.
    // [FW.46] RCC-гейт криптоблока на WL зветься AES, не CRYP (F4/F7-стиль
    // __HAL_RCC_CRYP_CLK_* у WL-HAL не існує — зловив HAL compile-lane).
    HAL_RNG_DeInit(&hrng);
    __HAL_RCC_AES_CLK_DISABLE();

#if FW54_STANDBY_ENABLED
    // [FW.54] Ціль: Standby. Не повертається — наступне пробудження йде через reset у main().
    Silken_Standby_Enter(&g_standby_ops);
#else
    Soldier_Stop2_Enter();

    // [FIX: AUDIT Energy] Відновлюємо периферію після пробудження. Stop 2 скидає все поза
    // переліком RM0461 §5.4.9 (гоча firmware #33): АЦП вертає дужка Фази 1, решту — тут.
    HAL_RNG_Init(&hrng);
    __HAL_RCC_AES_CLK_ENABLE();
    HAL_CRYP_Init(&hcryp);
    // [FW.54] SPI радіо: Табл. 37 і коментар ST («SPIx» серед «not retained») кажуть «скинуто», а
    // код референсу ST його після Stop 2 не чіпає; з ручки в READY HAL_SUBGHZ_Init радіо не скидає
    // й не говорить із ним — переписує SUBGHZSPI, чистить прапор RFBUSY і код помилки, — тож він
    // правий в обох випадках; у образах із заглушкою радіо MX_SUBGHZ_Init порожній.
    MX_SUBGHZ_Init();
#if BME280_GLUE_ENABLED
    MX_I2C_Sense_Init();   // [HW.32] шина BME280 (I2C2 на mini): «–» у Stop 2, «i2Cx» у переліку ST
#endif
#endif

    /* USER CODE END WHILE */

    /* USER CODE BEGIN 3 */
  }
  /* USER CODE END 3 */
}

/* USER CODE BEGIN 4 */

// =========================================================================
// АПАРАТНИЙ РЕФЛЕКС РАДІО (Вуха Солдата)
// =========================================================================
// payload лишається не-const: сигнатуру диктує callback-контракт радіо
// (Semtech RadioEvents_t.RxDone, uint8_t*) — const зламав би тип реєстрації.
// cppcheck-suppress constParameterCallback
void OnRxDone(uint8_t *payload, uint16_t size, int16_t rssi, int8_t snr)
{
    // [FIX: AUDIT] size > 0 && size <= buffer: виправлено off-by-one (було size < 255)
    if (size > 0 && size <= sizeof(incoming_lora_payload)) {
        // Знімаємо volatile-мантію для memcpy: лише ISR пише у цей буфер,
        // і головний цикл не торкнеться його, поки не побачить lora_rx_flag.
        memcpy((void*)incoming_lora_payload, payload, size);
        incoming_lora_size = size;
        lora_rx_flag = 1;
    }
}

#if ARCH26_CAD_ENABLED
// =========================================================================
// АПАРАТНИЙ РЕФЛЕКС НЮХУ (Ніс Провідника) — ARCH.26 L3
// =========================================================================
// bool диктує callback-контракт Semtech RadioEvents_t.CadDone (як OnRxDone
// вище); інертний до реєстрації events-таблиці на HAL-фазі (FW.46).
void OnCadDone(bool channelActivityDetected)
{
    g_cad_activity = Cad_Should_Open_Rx((uint8_t)channelActivityDetected);
}
#endif

// =========================================================================
// АПАРАТНИЙ РЕФЛЕКС СМЕРТІ (PVD Interrupt) — ARCH.21
// =========================================================================
// Ця функція миттєво викликається апаратно, коли VDD перетинає поріг VPVD1 (PWR_PVDLEVEL_1):
// на спаді — 2.15–2.25 В, на підйомі — 2.26–2.36 В (DS13105). Рефлекс робить спад (PVDO),
// підйом закінчує його кому. Брауноут — то крик живлення, що задихається; ми маємо
// мікросекунди до того, як SRAM почне корумпуватись. Симетрія до Phase 5:
// ховаємо у RTC Backup Domain все, що дозволить наступному boot'у продовжити
// траєкторію Лоренца без "холодного" cold-start через HKDF (ECB-збірка; CCM-збірка Лоренца не має).
// [FW.69] Кома брауноуту триває: рефлекс приспав плату, і наступний підйом VDD — її кінець.
static volatile uint8_t pvd_coma = 0;

void PVD_PVM_IRQHandler(void) { HAL_PWREx_PVD_PVM_IRQHandler(); } // [FW.69] вектор — тут, не в .ioc

void HAL_PWR_PVDCallback(void)
{
    // [FW.69] PVDO = 1, поки VDD нижче порогу. Підйом (PVDO = 0) приходить тим самим IRQ: якщо
    // рефлекс уже приспав плату, це і є пробудження — продовжуємо через скид, стан у DR.
    if (!__HAL_PWR_GET_FLAG(PWR_FLAG_PVDO)) {
        if (pvd_coma) NVIC_SystemReset();
        return;
    }
    if (pvd_coma) return; // ще один спад посеред коми — вже спимо

    // 1. [SEC.10] Спакована плоть DR0 — рятуємо лічильник panic-кадрів (і решту
    //    полів слова) одним 32-бітним записом, щоб panic-replay захист
    //    не зник при брауноуті між Phase 5 циклами. Вікно контракту (SEC.20)
    //    гасимо: далі скид від живлення, і контрактові його не приписують.
    contract_window_open = 0u;
    HAL_RTCEx_BKUPWrite(&hrtc, RTC_BKP_DR0, Soldier_Dr0_Word());

    // 2. [FW.49 ⚖️ founder 2026-11-03] У DR1 — сентинел «не виміряно» (ARCH.102), а не база
    //    перерваного пробудження: інтервал, перерваний брауноутом, не є виміряним проміжком.
    //    З базою перше пробудження після скиду міряло б тривалість коми й годувало нею EMA —
    //    коротка кома вкорочувала її й давала чесному вузлу бали за брауноут. Нуль, не пропуск:
    //    пропуск лишив би в DR1 базу ПОПЕРЕДНЬОГО пробудження (DR1 пишуть лише Фаза 5 і рятівник),
    //    і delta_t двічі лічив би вже зарахований інтервал. Той самий нуль покриває вікно коміту
    //    маяка (SEC.42), де база в RAM неузгоджена з календарем, — окремого прапорця не треба.
    HAL_RTCEx_BKUPWrite(&hrtc, RTC_BKP_DR1, 0u);

    // 3. [ARCH.21] Зберігаємо стан Лоренца (DR16-DR19) симетрично до
    //    Phase 5. Без цього rescue брауноут = втрата траєкторії =
    //    cold-start через HKDF на наступному boot'і = розрив growth_points
    //    streak і ризик хибного DCI-мисматчу проти живого здорового дерева.
    //    Лише ECB-збірка: у CCM-збірці стану Лоренца немає (FW.66 (Б) · S5).
#if !FW2_CCM_ENABLED
    if (lorenz_state_valid) {
        HAL_RTCEx_BKUPWrite(&hrtc, RTC_BKP_DR16, float_to_uint32(lorenz_x));
        HAL_RTCEx_BKUPWrite(&hrtc, RTC_BKP_DR17, float_to_uint32(lorenz_y));
        HAL_RTCEx_BKUPWrite(&hrtc, RTC_BKP_DR18, float_to_uint32(lorenz_z));
        HAL_RTCEx_BKUPWrite(&hrtc, RTC_BKP_DR19, LORENZ_STATE_MAGIC);
    }
#endif

    // 4. Жорстко вимикаємо радіо (живиться окремо, але RX state-machine
    //    тримає піковий струм). Брауноут ловить радіо й посеред TX/RX, а Set_Sleep
    //    приймається ЛИШЕ зі Standby (RM0461 Rev 11 §4.8.3) — тож спершу Standby
    //    (без затримки, безпечний у перериванні). PVD будить і зі STOP2 — раніше, ніж блок
    //    пробудження поверне SPI радіо, тож спершу MX_SUBGHZ_Init (з ручки в READY — лише SPI,
    //    без скиду радіо; у образах із заглушкою — порожній; гоча firmware #33).
    MX_SUBGHZ_Init();
    Radio.Standby();
    Radio.Sleep();

    // 5. Падаємо у глибокий сон (Кома), поки напруга не підніметься знову
#if FW54_STANDBY_ENABLED
    // [FW.54] У Standby — ще нижчий струм; стан уже в DR (кроки 1–3), продовження — через reset.
    Silken_Standby_Enter(&g_standby_ops);
#else
    // [FW.69 ⚖️ делеговано 2026-10-09; форму переписано адверсаром того ж дня] Не спимо В
    // перериванні: звідти будить лише те, що здатне його ВИТІСНИТИ, а пріоритет тут найвищий.
    // Кома — через sleep-on-exit: STOP2, SLEEPDEEP і SLEEPONEXIT, і ядро засинає на виході з
    // цього ISR. Підйом VDD посеред тіла лишить IRQ PVD очікуваним — він ланцюжком увійде знову
    // й скине; пізніший — неактивне переривання, воно витісняє сон так само. Інші переривання
    // (майбутній WUT, SEC.15) не біжать зовсім: їх замасковано нижче — петлі скидів немає.
    pvd_coma = 1;
    // Під час коми не біжить ніщо, крім PVD: при sleep-on-exit обробник радіо чи RTC ланцюжком
    // розбудив би радіо зі сну, а транзакція SUBGHZ, перервана посередині, лишила б HAL у BUSY —
    // і неочищуване переривання крутилось би без сну. Кома кінчається скидом, тож відновлювати
    // нічого. Очікування самого PVD не чіпаємо: підйом, що вже прийшов, мусить скинути.
    for (uint32_t k = 0; k < (uint32_t)(sizeof NVIC->ICER / sizeof NVIC->ICER[0]); k++) {
        const uint32_t keep = (k == ((uint32_t)PVD_PVM_IRQn >> 5)) ?
                              (1u << ((uint32_t)PVD_PVM_IRQn & 31u)) : 0u;
        NVIC->ICER[k] = ~keep;
        NVIC->ICPR[k] = ~keep;
    }
    Soldier_Stop2_Prepare();
    MODIFY_REG(PWR->CR1, PWR_CR1_LPMS, PWR_LOWPOWERMODE_STOP2);
    SET_BIT(SCB->SCR, SCB_SCR_SLEEPDEEP_Msk);
    HAL_PWR_EnableSleepOnExit();
    __DSB(); // запис у PWR і SCB завершено до виходу з ISR
#endif
}

// =========================================================================
// АПАРАТНИЙ РЕФЛЕКС ПАНІКИ (Tamper Detection)
// =========================================================================
// З HW.30 (2026-09-29, пʼєзо зрізано) викликача немає: транспорт лишено як
// можливого носія сигналу реального часу (HW.52, далекий горизонт).
// ⛔ Прибирається лише разом із присудом HW.52.
void Trigger_Emergency_LoRa_TX(void)
{
    // [FW.61] Преамбула, з якою кадр ПІДЕ, — одна змінна і для SetTxConfig
    // («останній зойк» ARCH.26 її подовжує), і для очікування кінця ефіру.
    uint16_t panic_preamble = LORA_PHY_PREAMBLE_SYMBOLS;
#if FW2_CCM_ENABLED
    // [FW.2] Panic їде тим САМИМ CCM-потоком, що телеметрія: FC у нонсі =
    // anti-replay для ВСІХ кадрів (03_05 §2.1 — SEC.10 DR0[31:16]-лічильник
    // звільнено фліпом), а MIC не дає зліпити зойк із чужих байтів. Літерали
    // паніки живуть у Pack_CCM_Panic_Payload (lora_ccm.h, host-тест): байт 11 несе
    // той самий SEC.20-звіт, що й телеметрія — panic-код 0xFF у rev2.2 читався б
    // відкатом із critical-алертом (скіл firmware #25).
    uint8_t panic_air[FW2_CCM_AIR_PACKET_LEN];
    uint8_t panic_pt[FW2_CCM_PLAINTEXT_LEN];
    uint8_t panic_mesh_ctrl = (uint8_t)(((PANIC_TTL & FW2_MESH_TTL_MASK)
                                         << FW2_MESH_TTL_SHIFT) |
                                        (FIRMWARE_VERSION_ID & FW2_MESH_FW_NIBBLE_MASK));
    Pack_CCM_Panic_Payload(Fw_Report_To_Ccm7(fw_contract_report), panic_mesh_ctrl,
                           Pack_FW2_Diag(soldier_reset_cause,
                                         (soldier_unix_ts == 0u) ? 1u : 0u,
                                         0u /* voc_attempt */, fc_hiwater_degraded),
                           panic_pt);
    int panic_built = Soldier_Build_CCM_LoRa_Packet(tree_did, panic_pt,
                          Soldier_Pack_Gossip_Ts_Byte(soldier_unix_ts),
                          panic_air);
#else
    uint8_t panic_payload[16] = {0};
    uint8_t encrypted_panic[16] = {0};

    // [SEC.10] Інкрементуємо лічильник panic-кадрів (saturating @ 0xFFFF)
    // ПЕРЕД пакуванням, щоб кожен зойк ніс новий nonce. Перший виклик
    // після cold-boot отримає HRNG-сів значення з Phase 0, тому колізія
    // з nonce'ами попереднього втілення малоймовірна.
    if (panic_frame_counter < PANIC_COUNTER_MAX) {
        panic_frame_counter++;
    }
    // Сатурація на 0xFFFF — після 65535 panic-кадрів без cold-boot
    // лічильник застигає; це ознака "вузол під безперервною атакою/
    // катастрофою" і сама по собі є тривожним сигналом для backend.

    // 1. Пакуємо DID дерева
    panic_payload[0] = (uint8_t)(tree_did >> 24);
    panic_payload[1] = (uint8_t)(tree_did >> 16);
    panic_payload[2] = (uint8_t)(tree_did >> 8);
    panic_payload[3] = (uint8_t)(tree_did & 0xFF);

    // 2. Встановлюємо код паніки (0xFF у байт акустики)
    panic_payload[7] = 0xFF;

    // [FW.29] Set PANIC_FLAG in StatusByte for unambiguous panic detection
    panic_payload[10] = PANIC_FLAG_BIT;

    // 3. TTL = 5, щоб пакет вижив довше і точно дійшов; верхні 5 біт
    //    (бітфілд ttl_byte.h) з HW.30 — нуль, як у звичайному пакеті
    panic_payload[11] = Ttl_Byte_Pack(PANIC_TTL, 0u);

    // [SEC.10] Лічильник panic-кадрів у байтах PAD 14..15 (BE).
    // Бекенд читає `pad_data[2..3].unpack1("n")` як nonce (`ReplayNonce`).
    panic_payload[PANIC_COUNTER_PAD_HI] = (uint8_t)(panic_frame_counter >> 8);
    panic_payload[PANIC_COUNTER_PAD_LO] = (uint8_t)(panic_frame_counter & 0xFFu);

    // [SEC.10] Персистимо новий лічильник у DR0 НЕГАЙНО, до того як
    // PVD-брауноут або soft-reset встигне поглинути нас перед Phase 5.
    // Решту слова пакувальник бере з RAM — panic-запис не обнуляє ні streak, ні причину.
    HAL_RTCEx_BKUPWrite(&hrtc, RTC_BKP_DR0, Soldier_Dr0_Word());

    // 4. Шифруємо AES-128 (post-ARCH.42) і миттєво вистрілюємо
    HAL_CRYP_Encrypt(&hcryp, (uint32_t*)panic_payload, 4, (uint32_t*)encrypted_panic, 1000);
#endif

#if ARCH26_CAD_ENABLED
    // [ARCH.26 L3] «Останній зойк»: преамбула довша за період нюху
    // Провідника (гарантія T_pre > T_sniff — 02_03 §9.10), щоб PANIC
    // ловили й поза зоною Королеви. Дворівневий Vcap-гейт (EMA мВ VDDA,
    // DR12): нижче порога — дефолтні 8 симв, бо brownout ПОСЕРЕД
    // преамбули = не вилетіло НІЧОГО, а короткий зойк Королева (L1) ще
    // зловить. Контекст: main-loop — блокуючий SetTxConfig/HAL_Delay
    // безпечні; НЕ кликати цю функцію з ISR.
    panic_preamble = Cad_Panic_Preamble_Symbols(
        EMA_Get_Vcap_Mv(&soldier_ema), CAD_PANIC_PREAMBLE_VCAP_MIN_MV,
        Cad_Preamble_Symbols_For_Ms(CAD_PANIC_PREAMBLE_MS,
                                    CAD_T_SYM_SF9_BW125_US));
    Lora_Phy_Apply_Tx(LORA_PHY_TX_POWER_DBM_SOLDIER, panic_preamble);
#endif
    // 5. [FW.61] Шлемо й чекаємо ЦІЛИЙ кадр — з тією преамбулою, що пішла в
    // SetTxConfig. ⛔ Сталої паузи замість цього часу не ставити: кадр летить
    // ≥ 165 мс (а з «останнім зойком» — секунди преамбули), і відновлення
    // SetTxConfig та Radio.Sleep нижче посеред ефіру обривають зойк.
#if FW2_CCM_ENABLED
    // Збій збірки (HAL захрип) → мовчимо: підроблений/битий зойк гірший за
    // тишу, а L1-Королева все одно слухає наступне пробудження.
    if (panic_built == HAL_OK) {
        HAL_Delay(Lora_Phy_Send(panic_air, FW2_CCM_AIR_PACKET_LEN, panic_preamble));
    }
#else
    HAL_Delay(Lora_Phy_Send(encrypted_panic, 16, panic_preamble));
#endif

#if ARCH26_CAD_ENABLED
    // Обов'язкове відновлення дефолтної преамбули (дисципліна
    // Restore_ECB_Mode): липкі ~973 симв на наступному звичайному TX
    // мовчки з'їли б ~40× airtime і енергобюджет циклу.
    // [FW.61] Відновлюється ПОВНИЙ набір із базлайну, а не один аргумент із
    // шести: решта п'ять і далі проходили б повз, і правильними вони були
    // лише тому, що дорівнювали канону випадково.
    Lora_Phy_Apply_Tx(LORA_PHY_TX_POWER_DBM_SOLDIER, LORA_PHY_PREAMBLE_SYMBOLS);
#endif

    // 6. Примусово присипляємо радіо, щоб не садити батарею
    Radio.Sleep();
}

// =========================================================================
// [FW.1 + ARCH.42 Variant B, 2026-05-23] ЗАВАНТАЖЕННЯ LoRa AES-128 КЛЮЧА
// З PROTECTED FLASH SECTOR
// =========================================================================
// Формат Flash-регіону на FLASH_KEY_ADDR (0x0803E000) — post-ARCH.42:
//   [0] FLASH_KEY_MAGIC (0x4B45594C = "KEYL") — маркер provisioned LoRa-ключа
//   [1..4] aes_key[0..3] — 4 × uint32_t = 128 bits AES-128 key
//
// Загальний розмір регіону = 4 + 16 = 20 байт (раніше 4 + 32 = 36 байт для AES-256).
//
// Якщо magic відсутній або ключ нульовий — пристрій не provisioned,
// Error_Handler() викликає software reset. Пристрій не може працювати
// без валідного ключа (BLOCKER-1 mitigation).
//
// Записується при Factory Flashing через SWD — factory:execute: `-e` сторінки
//   ключів + `-w32` цілими doubleword-ами (docs/03_06 §2, STEP 2 d).
// Ключ деривується на backend: HKDF-SHA256(master_key, device_uid, "silken-aes-128-lora-key")
// — info-string відрізняється від CoAP-каналу (Gateway) "silken-aes-256-device-key"
// для domain separation. Див. docs/03_05 §3.1 + docs/03_06 §2 для повного протоколу.
static void Load_AES_Key(void)
{
    const uint32_t *flash_ptr = (const uint32_t *)FLASH_KEY_ADDR;

    // 1. Перевірка magic marker — чи ключ записаний при provisioning
    if (flash_ptr[0] != FLASH_KEY_MAGIC) {
        // Flash не provisioned (0xFFFFFFFF або стертий).
        // Пристрій не може шифрувати/дешифрувати без ключа.
        Error_Handler();
        return;  // unreachable (Error_Handler resets), але для static analysis
    }

    // 2. Перевірка що ключ не нульовий (magic є, але ключ порожній — corrupted provisioning)
    uint32_t key_or = 0;
    for (int i = 0; i < FLASH_KEY_WORDS; i++) {
        key_or |= flash_ptr[1 + i];
    }
    if (key_or == 0) {
        // Magic записано, але ключ = 0x00...00 — невалідний стан
        Error_Handler();
        return;
    }

    // 3. Копіюємо ключ з Flash у RAM (aes_key використовується MX_CRYP_Init)
    for (int i = 0; i < FLASH_KEY_WORDS; i++) {
        aes_key[i] = flash_ptr[1 + i];
    }
}

// [FW.2 гейт (в)] Завантаження cluster control-plane ключа (KEYB, стор. 125).
// НЕ Error_Handler(): відсутній KEYB — законна bench-плата, прошита до
// KEYB-ери, вона деградує до односхемної поведінки на KEYL і чесно
// позначає це прапорцем. Fail-open тут безпечний, бо fallback-ключ — той
// самий, на якому такий кластер і живе; конвеєр пише обидва слоти в
// будь-якій ері (command_builder), тож у полі прапорець мусить бути 0. Патерн — Load_Ota_Seal_Pubkey (fail-open + valid-флаг),
// НЕ Load_AES_Key (fatal). Порядок у main() несучий: виклик ПЕРЕДУЄ
// FW17_Restore_Key_Version — fallback бере K0, ратчений session не сміє
// текти в амбієнт. Канон: 03_05 §2.1 (в) + §3.1.
static void Load_Broadcast_Key(void)
{
    const uint32_t *flash_ptr = (const uint32_t *)FLASH_BCAST_KEY_ADDR;
    uint32_t key_or = 0;

    if (flash_ptr[0] == FLASH_BCAST_KEY_MAGIC) {
        for (int i = 0; i < FLASH_BCAST_KEY_WORDS; i++) {
            key_or |= flash_ptr[1 + i];
        }
    }

    if (key_or != 0) {
        for (int i = 0; i < FLASH_BCAST_KEY_WORDS; i++) {
            bcast_key[i] = flash_ptr[1 + i];
        }
        bcast_key_is_fallback = 0;
        return;
    }

    // Magic відсутній або ключ нульовий → fallback на session (KEYL).
    for (int i = 0; i < FLASH_BCAST_KEY_WORDS; i++) {
        bcast_key[i] = aes_key[i];
    }
    bcast_key_is_fallback = 1;
}

// [SEC.11 / FW.30] Завантаження Lorenz K_seed з Protected Flash Sector.
// Flash layout: [FLASH_SEED_MAGIC:4][seed_word[0]:4]...[seed_word[7]:4] = 36 bytes.
// Якщо seed не provisioned — lorenz_seed_valid = 0 (пристрій працює, але cold-start
// видасть BIO_STATUS_VM_ERROR замість деривованих координат).
// НЕ викликає Error_Handler() — на відміну від AES key, відсутність K_seed не є
// фатальною (warm continuation через RTC все ще працює).
#if !FW2_CCM_ENABLED  // [FW.66 (Б) · S5] CCM-збірка K_seed не читає
static void Load_Lorenz_Seed(void)
{
    const uint32_t *flash_ptr = (const uint32_t *)FLASH_SEED_ADDR;

    // 1. Перевірка magic marker
    if (flash_ptr[0] != FLASH_SEED_MAGIC) {
        lorenz_seed_valid = 0;
        return;
    }

    // 2. Перевірка що seed не нульовий
    uint32_t seed_or = 0;
    for (int i = 0; i < FLASH_SEED_WORDS; i++) {
        seed_or |= flash_ptr[1 + i];
    }
    if (seed_or == 0) {
        lorenz_seed_valid = 0;
        return;
    }

    // 3. Копіюємо seed з Flash у RAM (big-endian byte order for HMAC)
    for (int i = 0; i < FLASH_SEED_WORDS; i++) {
        uint32_t word = flash_ptr[1 + i];
        lorenz_seed[i * 4 + 0] = (uint8_t)(word >> 24);
        lorenz_seed[i * 4 + 1] = (uint8_t)(word >> 16);
        lorenz_seed[i * 4 + 2] = (uint8_t)(word >> 8);
        lorenz_seed[i * 4 + 3] = (uint8_t)(word & 0xFF);
    }
    lorenz_seed_valid = 1;
}
#endif

// [FW.23] Завантаження публічного Ed25519-ключа печатки OTA кластера з Protected Flash.
// Flash layout на FLASH_OTA_KEY_ADDR (0x0803E800, сторінка 125):
//   [FLASH_OTA_PUBKEY_MAGIC:4]["KPUB"][pub[0]:4]...[pub[7]:4] = 4 + 32 = 36 байт
// Якщо magic відсутній/стертий (зокрема старий "KOTA" — симетричний ключ, який ця
// прошивка свідомо не читає) або ключ нульовий — ota_seal_pubkey_valid=0: печатка
// не пройде ⇒ жоден OTA не запишеться (fail-safe; без ключа походження не довести).
// НЕ Error_Handler() — телеметрія й Lorenz працюють без нього; лише OTA-канал
// лишається замкненим до provisioning. Байтовий порядок — BE-слова → байти, як пише
// FactoryFlashing::CommandBuilder (`block_words`) з 64-hex публічного ключа.
static void Load_Ota_Seal_Pubkey(void)
{
    const uint32_t *flash_ptr = (const uint32_t *)FLASH_OTA_KEY_ADDR;

    // 1. Magic — чи публічний ключ записано при provisioning кластера
    if (flash_ptr[0] != FLASH_OTA_PUBKEY_MAGIC) {
        ota_seal_pubkey_valid = 0;
        return;
    }

    // 2. Ключ — BE-слова → байти, як пише фабрика; нульовий (magic є, ключа нема —
    //    зіпсований провіжн) ⇒ invalid. Розпак — common/ota_seal.h, пін наскрізь.
    ota_seal_pubkey_valid = (uint8_t)Ota_Seal_Pubkey_From_Words(&flash_ptr[1], ota_seal_pubkey);
}

// [ARCH.27] Завантаження ролі вузла з Protected Flash Sector.
// Flash layout: один uint32_t magic-word на FLASH_ROLE_ADDR.
//   0x534F4C44 ("SOLD") → ROLE_SOLDIER
//   0x50524F56 ("PROV") → ROLE_PROVISIONER
//   будь-що інше (0xFFFFFFFF unprovisioned, 0x00000000 erased, корупція) →
//   fallback на ROLE_SOLDIER (безпечний дефолт — більшість вузлів є датчиками).
//
// Не виконує Error_Handler() — навіть unprovisioned вузол має працювати
// як звичайний Солдат, поки factory flashing pipeline не запише роль.
//
// Прапорець читається при boot до MX_CRYP_Init, і ARCH.26 (CAD relay) разом
// з FW.20-S2 (mesh time authoritativeness) будуть споживати його через
// глобальний `g_node_role` без додаткової перевірки Flash.
static void Load_Node_Role(void)
{
    const uint32_t *flash_ptr = (const uint32_t *)FLASH_ROLE_ADDR;
    uint32_t role_word = flash_ptr[0];

    if (role_word == ROLE_PROVISIONER_MAGIC) {
        g_node_role = ROLE_PROVISIONER;
    } else if (role_word == ROLE_SOLDIER_MAGIC) {
        g_node_role = ROLE_SOLDIER;
    } else {
        // Unprovisioned (0xFFFFFFFF), erased (0x00000000), або корупція —
        // безпечний дефолт. Сторожовий пес ролі вибирає мовчання Солдата
        // замість непередбачуваної поведінки.
        g_node_role = ROLE_SOLDIER;
    }
}

// [SEC.11 / FW.30] Деривація початкового стану Лоренца при cold-start.
// [FW.30] Knuth-hash плейсхолдер + approx_days (Y*365+M*30 —
// без високосних) замінено повним контрактом SilkenNet::SeedDerivation:
//   epoch_day → HMAC-SHA256(K_seed, "init|" || epoch_day_be8) → signed-unit-float.
// Реалізація — pure-C silken_sha256.h / lorenz_seed.h, спільна з host-тестами;
// parity проти OpenSSL доведено у test_seed_derivation.c. mbedTLS для FW.30
// більше не потрібен (TODO закрито).
//
// epoch_day, пріоритетно:
//   1. soldier_unix_ts — UTC від Queen-маяка (FW.20), drift-компенсований
//      локальними тіками → збіг з backend-кандидатами today/yesterday (ARCH.41).
//      Саме цей шлях обіцяв коментар біля soldier_unix_ts, але стара
//      реалізація його ігнорувала.
//   2. Фолбек до першого маяка: RTC-календар через days_from_civil (точна
//      громадянська арифметика). RTC-default після VBAT-loss = 2000-01-01 →
//      epoch_day 10957 — бекенд тримає його кандидатом
//      FIRMWARE_RTC_DEFAULT_EPOCH_DAY у ARCH.41 time-sync recovery.
// [FW.49 S1] Єдине джерело wall-секунд: free-running RTC-календар (LSE йде
// у STOP2, на відміну від замороженого SysTick). До першого time-sync
// календар біжить від RTC-default 2000-01-01 — дельтам (delta_t) цього
// досить; абсолютним він стає, коли beacon-UTC записується у календар
// (Wall_Calendar_Set нижче). 0 = HAL-читання не вдалось — на запіненому WL-HAL недосяжне
// (GetTime/GetDate завжди HAL_OK): незатактований RTC дає застиглу НЕНУЛЬОВУ мітку, і
// delta_t = 0 стає сентинелом лише тому, що DELTA_T_UNKNOWN_S = 0. Кремнієва верифікація
// (LSE bring-up + MX_RTC_Init clock-tree) — bench, RUNBOOK §4.
static uint32_t Wall_Seconds_Now(void)
{
    RTC_TimeTypeDef t = {0};
    RTC_DateTypeDef d = {0};
    if (HAL_RTC_GetTime(&hrtc, &t, RTC_FORMAT_BIN) != HAL_OK) return 0u;
    // GetDate ОБОВ'ЯЗКОВО після GetTime — HAL розкриває shadow-регістри парою.
    if (HAL_RTC_GetDate(&hrtc, &d, RTC_FORMAT_BIN) != HAL_OK) return 0u;
    return Silken_Unix_From_Calendar((int32_t)d.Year + 2000, d.Month, d.Date,
                                     t.Hours, t.Minutes, t.Seconds);
}

// [FW.49 · FW.54] Wall_Seconds_Now читає ТІНЬОВІ регістри календаря, а RM0461 Rev 11 §30 велить:
// «After a system reset, the software must wait until RSF is set … a system reset resets the shadow
// registers to their default values» і «After waking up from low-power mode (Stop or Standby), RSF
// must be cleared by software. The software must then wait until it is set again». HAL_RTC_Init
// з уже ініціалізованим календарем синхронізації не чекає, тож — тут: після MX_RTC_Init і першим
// кроком після пробудження зі STOP2 (гоча firmware #33). ≤ 2 такти RTCCLK; захист запису — за
// приписом шапки HAL_RTC_WaitForSynchro.
static void Silken_Rtc_Resync(void)
{
    __HAL_RTC_WRITEPROTECTION_DISABLE(&hrtc);
    (void)HAL_RTC_WaitForSynchro(&hrtc);
    __HAL_RTC_WRITEPROTECTION_ENABLE(&hrtc);
}

#if !FW54_STANDBY_ENABLED   // під Standby у Stop 2 не входить ніхто: і Фаза 5, і кома PVD ідуть у Standby
// [FW.54 · FW.70] Перед Stop 2 — чого HAL не робить, а кремній вимагає: I2C2 з PE = 0
// (RM0461 §32.4.16) · LDORDY = 1 (ES0506 §2.2.11, ревізія Z: сон раніше ніж за 60 мкс після
// пробудження; чи коротший за це наш порожній тік, скаже лише стенд, тож це дешева страховка) ·
// тік погашено. Кличуть усі три входи: цикл логера, Фаза 5, кома PVD.
#define SOLDIER_LDORDY_POLLS 1000u
static void Soldier_Stop2_Prepare(void)
{
#if BME280_GLUE_ENABLED
    if (hi2c_sense.Instance != NULL) __HAL_I2C_DISABLE(&hi2c_sense);
#endif
    for (uint32_t n = 0u; n < SOLDIER_LDORDY_POLLS && READ_BIT(PWR->SR2, PWR_SR2_LDORDY) == 0u; n++) { }
    HAL_SuspendTick();
}
static void Soldier_Stop2_Enter(void)
{
    Soldier_Stop2_Prepare();
    HAL_PWREx_EnterSTOP2Mode(PWR_STOPENTRY_WFI);
    HAL_ResumeTick();
    Silken_Rtc_Resync();   // тіньові регістри застигли на мить сну — до першого читання календаря
}
#endif

// [FW.49 S1] Beacon-UTC → RTC-календар: відтепер wall-clock абсолютний, і
// epoch_day (SEC.11) переживає будь-який STOP2 без tick-екстраполяції.
// Best-effort: чи запис ліг, судить перечитування в Silken_Beacon_Commit (wall_time.h) —
// на невдалому записі мітка синку не рухається. ⚠️ HAL_RTC_SetTime ховає таймаут входу в
// INIT (його статус перезаписує вихід), тож можливий запис лише дати — базу delta_t це не
// зачіпає (вона йде за перечитаним), а абсолютний час до наступного синку хибить.
static void Wall_Calendar_Set(uint32_t unix_ts)
{
    int32_t year; uint32_t month, day, hh, mm, ss;
    Silken_Civil_From_Unix(unix_ts, &year, &month, &day, &hh, &mm, &ss);
    if (year < 2000 || year > 2099) return; // RTC STM32 — 2000-based вікно

    RTC_TimeTypeDef t = {0};
    RTC_DateTypeDef d = {0};
    t.Hours = (uint8_t)hh; t.Minutes = (uint8_t)mm; t.Seconds = (uint8_t)ss;
    d.Year  = (uint8_t)(year - 2000); d.Month = (uint8_t)month; d.Date = (uint8_t)day;
    d.WeekDay = RTC_WEEKDAY_MONDAY; // RTC вимагає валідне поле; для unix-математики байдуже
    if (HAL_RTC_SetTime(&hrtc, &t, RTC_FORMAT_BIN) != HAL_OK) return;
    (void)HAL_RTC_SetDate(&hrtc, &d, RTC_FORMAT_BIN);
}

#if !FW2_CCM_ENABLED  // [FW.66 S4] CCM-збірка Лоренца не рахує — знос ланцюга K_seed: S5
static void Derive_Cold_Start_State(float *x0, float *y0, float *z0)
{
    uint64_t epoch_day;
    uint32_t wall_now = Wall_Seconds_Now();

    if (wall_now != 0u && (Silken_Wall_Is_Utc(wall_now) || soldier_unix_ts == 0u)) {
        // Календар — головний timebase (sync пише його у Wall_Calendar_Set).
        // Незсинхований 2000-default дає epoch_day 10957+ — рівно той
        // кандидат, який бекенд тримає у Mitigation A (ARCH.41 recovery).
        epoch_day = Silken_Epoch_Day_From_Unix(wall_now);
    } else if (soldier_unix_ts != 0u) {
        // Синк ліг, а календар відтоді втратив UTC (скид backup-домену без втрати SRAM) — legacy
        // tick-екстраполяція (заморожена у STOP2 — відома вада; сервер
        // тримає кандидатів, 03_04 Mitigation A).
        uint32_t now_ts = soldier_unix_ts +
            ((HAL_GetTick() - soldier_unix_ts_local_tick) / 1000u);
        epoch_day = Silken_Epoch_Day_From_Unix(now_ts);
    } else {
        // Календар нечитабельний і синку не було: RTC-default кандидат —
        // бекенд упізнає його серед epoch_day-кандидатів recovery.
        epoch_day = 10957u; // 2000-01-01 (FIRMWARE_RTC_DEFAULT_EPOCH_DAY)
    }

    double dx = 0.0, dy = 0.0, dz = 0.0;
    Silken_Derive_Initial_State(lorenz_seed, epoch_day, &dx, &dy, &dz);

    // RTC Backup тримає float32 — звуження свідоме, і сервер мусить робити
    // те саме (`SilkenNet::Attractor.as_rtc_state`, FW.66): толерансом це не
    // покрити — хаос підсилює різницю за кілька кадрів (docs/03_04 §5).
    *x0 = (float)dx;
    *y0 = (float)dy;
    *z0 = (float)dz;
}
#endif

// Функція конфігурації апаратного AES (Створюється автоматично CubeMX)
// Post-ARCH.42 Variant B (2026-05-23): LoRa-канал на AES-128 (вибір; SE = SE050 — 03_05 §3.7).
// FW.2 target — `CRYP_AES_CCM` 30B wire-rev2.2 проходом Silken_Ccm_Run
// (cryp_hal.h); bench верифікує кремній проти OpenSSL (ccm_selftest).
static void MX_CRYP_Init(void)
{
  hcryp.Instance = AES;
  hcryp.Init.DataType = SILKEN_CRYP_DATATYPE;   // байтопотік, як OpenSSL на сервері — cryp_hal.h
  hcryp.Init.KeySize = CRYP_KEYSIZE_128B; // ARCH.42 Variant B — AES-128 LoRa (вибір; SE = SE050 — 03_05 §3.7)
  // [FW.2 гейт (в)] Амбієнтний ECB обох ер = cluster-plane (KEYB): RX-decrypt
  // downlink'а Королеви + TX 0x55/0x56, а в ECB-ері — і телеметрія. Session
  // (aes_key) живе ЛИШЕ всередині CCM-проходу (Silken_Ccm_Run), і цей Init
  // повертає сюди після нього. 03_05 §3.1.
  hcryp.Init.pKey = bcast_key;
  hcryp.Init.Algorithm = CRYP_AES_ECB;    // ECB transitional → TARGET: CRYP_AES_CCM (FW.2)
  HAL_CRYP_Init(&hcryp);
}

// ============================================================================
// [FW.2 / ARCH.42 Variant B] AES-128-CCM 30-byte LoRa packet (wire-rev2.2) — freeze-contract
// ============================================================================
// Гілка вмикається `#define FW2_CCM_ENABLED 1` після hardware bench
// атестації CCM-двигуна (ccm_selftest KAT) на STM32WLE5JC. До flip — функції
// нижче не викликаються з production cycle (Build_LoRa_Payload + ECB
// продовжує жити), але host-тести у `firmware/test/test_ccm.c` ганяють той самий
// прохід на моку блока AES за RM0461.
//
// Структура пакета, packing helpers та RTC_BKP_DR15 layout — SSOT у
// `firmware/common/lora_ccm.h`, сам прохід крізь CRYP — `cryp_hal.h`. Тут лише
// RTC FC management через HAL_RTCEx_BKUPRead/Write і складання кадру.

// FW2_CCM_ENABLED визначений угорі, біля Flash-KV гейтів — FC high-water
// (TRL-7) вмикає спільний KV-mount, тож define мусить жити до нього.

#if FW2_CCM_ENABLED || defined(HAL_MOCK_CCM_ENABLED)
// Load / Save Frame Counter to RTC_BKP_DR15.
// Returns the current FC (post-load, post-reseed if cold-boot).
static uint32_t Load_Frame_Counter(void)
{
    uint32_t packed = HAL_RTCEx_BKUPRead(&hrtc, RTC_BKP_DR15);
    uint32_t fc = Unpack_FW2_Frame_Counter(packed);
    if (fc == 0) {
        // Холодний старт після втрати VBAT: вічна пам'ять стерта, магія DR15
        // згасла. Першим словом озивається Flash-якір [FW.2 TRL-7]: межа з
        // KV-ключа 0x14 строго вища за все, що цей вузол будь-коли передав
        // (інваріант I-HW, fc_hiwater.h) → рестарт з неї монотонний без
        // жодної ентропії. Floor законний ЛИШЕ разом з негайним просуванням
        // межі (атомарність: повторний brownout до наступного КЕНОЗИСУ
        // інакше стартував би з того самого floor і повторив nonce).
#if FW2_CCM_ENABLED
        uint32_t floor_fc = fc_hiwater_cache;
        if (floor_fc != 0 && soldier_kv_mounted &&
            Fc_Hiwater_Advance(&soldier_kv, Fc_Hiwater_Target(floor_fc),
                               &fc_hiwater_cache)) {
            fc = floor_fc; // перший TX = floor+1 > усіх переданих
            HAL_RTCEx_BKUPWrite(&hrtc, RTC_BKP_DR15, Pack_FW2_Frame_Counter(fc));
            return fc;
        }
#endif
        // Якоря нема (перше втілення / Flash відмовив) → пересіваємо
        // рівномірно-випадковим зерном — стара імовірнісна політика, чесна
        // деградація (MEDIUM): docs/03_05 §2.1 (КАНОНІЧНЕ ДЖЕРЕЛО — FW.2
        // FC/nonce). HRNG з трьома спробами; кволого HAL_GetTick fallback
        // НЕМАЄ — на холодному старті tick дрібний і вгадуваний,
        // кластеризується між cold-boot'ами того ж вузла (саме там і
        // причаївся б повтор nonce).
        uint32_t hrng_word = 0;
        for (int i = 0; i < 3 && hrng_word == 0; i++) {
            if (HAL_RNG_GenerateRandomNumber(&hrng, &hrng_word) != HAL_OK) hrng_word = 0;
        }
        // Остання межа, лише якщо HRNG зовсім мертвий: підмішуємо per-device DID,
        // щоб зерно різнилося між вузлами (ламає крос-девайс кластеризацію);
        // залишковий ризик повтору приймаємо свідомо (див. SSOT).
        if (hrng_word == 0) hrng_word = tree_did ^ HAL_GetTick();
        fc = Reseed_FW2_Frame_Counter(hrng_word);
        HAL_RTCEx_BKUPWrite(&hrtc, RTC_BKP_DR15, Pack_FW2_Frame_Counter(fc));
    }
    return fc;
}

static void Save_Frame_Counter(uint32_t fc_24bit)
{
    HAL_RTCEx_BKUPWrite(&hrtc, RTC_BKP_DR15, Pack_FW2_Frame_Counter(fc_24bit));
}

// Зашифрувати готовий 14-байтний plaintext (wire-rev2.2) у 30-байтний CCM
// LoRa-пакет і просунути лічильник кадрів. Успіх: out_packet[0..29] — готовий до
// ефіру, HAL_OK. Збій HAL_CRYPEx: HAL_ERROR — TX заборонено, лічильник не рухаємо.
//
// Plaintext складають викликачі чистими функціями lora_ccm.h — Pack_CCM_Sensor_Payload
// (телеметрія) і Pack_CCM_Panic_Payload (паніка): розкладку кожного байта (золотий вектор,
// спільний із Ruby) і panic-літерали пінить host-сюїта (скіл firmware #19 · #25). ⚠️ Яке
// живе значення лягає в який аргумент телеметричного виклику — досі ЦЕЙ файл, а host його
// не компілює: сусідні uint8_t-аргументи (diag ⟷ vpd) переставляються без жодної помилки.
//   gossip_ts_lsb — Soldier_Pack_Gossip_Ts_Byte(soldier_unix_ts): їде у
//                cleartext-AAD, сусіди читають без ключа (FW.20-S2 #5)
int Soldier_Build_CCM_LoRa_Packet(
    uint32_t did, const uint8_t pt[FW2_CCM_PLAINTEXT_LEN], uint8_t gossip_ts_lsb,
    uint8_t out_packet[FW2_CCM_AIR_PACKET_LEN])
{
    uint32_t fc = Load_Frame_Counter();
    // [SEC.41] Насичений інкремент — справді насичений: на вичерпанні 24-бітного
    // простору TX відмовляє (лічильник не рухаємо), доки re-provision не відкриє
    // нову епоху nonce свіжим журналом (docs/03_05 §2.1; ратчет FW.17 якоря 0x14
    // не скидає). Доти тут стояв перехід через нуль, і після нього кожен cold
    // start повторював nonce під тим самим KEYL.
    uint32_t next_fc;
    if (!Fw2_Next_Frame_Counter(fc, &next_fc)) return HAL_ERROR;

    // [FW.2 TRL-7] Сторожа межі (інваріант I-HW, fc_hiwater.h): за
    // дисципліни КЕНОЗИС-advance (запас MARGIN) сюди не заходимо ніколи —
    // це останній рубіж, коли Flash відмовляв багато циклів поспіль.
    // Energy-gate: один dw-program дозволяємо лише при напрузі, якої
    // вистачає й на RX-вікно (vcap_mv — мВ, конверсія на боці викликача).
    // ⚠️ [ARCH.99] Задум, не поле: vcap_mv — мВ VDDA. За LDO 3.3 В це ≈3300 > 2800,
    // і гейт пропускає завжди — ще один вироджений сайт на цій шині; на прямій
    // шині елемента поріг 2800 оживає (03_01 §1.4).
    // Відмова → TX усе одно (телеметрія дорожча за теоретичний replay),
    // але інваріант чесно позначається втраченим до наступного advance.
    // (Гейт окремий від HAL_MOCK_CCM_ENABLED: host-мок живе без Flash-KV.)
#if FW2_CCM_ENABLED
    // Енергогейт читає Vcap самого кадру (plaintext-байти 0..1) — той самий, що доти
    // приходив окремим аргументом.
    uint16_t vcap_mv = (uint16_t)((pt[0] << 8) | pt[1]);
    if (fc_hiwater_cache != 0 && next_fc >= fc_hiwater_cache) {
        if (!soldier_kv_mounted || vcap_mv < VCAP_LISTEN_THRESHOLD ||
            !Fc_Hiwater_Advance(&soldier_kv, Fc_Hiwater_Target(next_fc),
                                &fc_hiwater_cache)) {
            fc_hiwater_degraded = 1;
        }
    }
#endif

    // Пакет до ефіру: AAD-заголовок || шифротекст || MIC-печатка — одразу на свої місця.
    uint8_t nonce[FW2_CCM_NONCE_LEN];
    Build_CCM_Nonce(did, next_fc, nonce);
    Build_CCM_AAD(did, gossip_ts_lsb, next_fc, out_packet);
    HAL_StatusTypeDef status = Silken_Ccm_Run(&hcryp, aes_key, 1, nonce, out_packet, FW2_CCM_AAD_LEN,
                                              pt, &out_packet[FW2_CCM_AAD_LEN], FW2_CCM_PLAINTEXT_LEN,
                                              &out_packet[FW2_CCM_AAD_LEN + FW2_CCM_PLAINTEXT_LEN]);
    // Відновлюємо ECB-режим негайно — LoRa control-frames чекають свого ключа.
    MX_CRYP_Init();
    if (status != HAL_OK) {
        return HAL_ERROR; // Збій шифрування — лічильник кадрів не просуваємо.
    }

    Save_Frame_Counter(next_fc);
    return HAL_OK;
}
#endif // FW2_CCM_ENABLED || HAL_MOCK_CCM_ENABLED

/* USER CODE END 4 */

/**
  * @brief  This function is executed in case of error occurrence.
  * @retval None
  */
void Error_Handler(void)
{
  /* USER CODE BEGIN Error_Handler_Debug */
  /* [FIX FW.14]: Soft reset замість вічного циклу.
   * Нескінченний цикл з вимкненими IRQ = повний зависання до ручного reset.
   * IWDG (Independent Watchdog) може бути не налаштований на ранніх стадіях
   * ініціалізації, тому explicit software reset — безпечніший варіант.
   * 100ms затримка дає час завершити UART TX буфер (для post-mortem логу). */
  __disable_irq();
  for (volatile uint32_t i = 0; i < 3200000; i++) { } // ~100ms @ 32MHz
  NVIC_SystemReset();
  /* USER CODE END Error_Handler_Debug */
}
