/* USER CODE BEGIN Header */
// SPDX-License-Identifier: AGPL-3.0-or-later
/**
  ******************************************************************************
  * @file           : main.c
  * @brief          : Прошивка вузла КОРОЛЕВА (LoRa RX -> CIFO Cache -> Binary Batch CoAP -> Starlink/LTE)
  * @processor      : STM32WLE5JC
  ******************************************************************************
  */
/* USER CODE END Header */

/* Includes ------------------------------------------------------------------*/
#include "main.h"

/* USER CODE BEGIN Includes */
#include <stdio.h>
#include <string.h>

// Підключаємо низькорівневий драйвер радіо (Radio Middleware)
#include "radio.h"
// [FW.61] Шов базлайну модуляції у драйвер (потребує radio.h; pure-половина
// профілю — ../common/lora_phy.h, її включає й cad_sniff.h без драйвера).
#include "../common/lora_phy_apply.h"
// [FW.70 · ARCH.28] NMI на ECC double error внутрішньої Flash + перевірене читання dw
// (HAL-половина; визначає вектор NMI_Handler — тому лише тут, один раз).
#include "../common/flash_eccd.h"
// [HRNG-IV] Pure, host-testable CoAP-batch fallback-IV derivation (coap_fallback_iv)
#include "coap_iv.h"
// [FW.53] CRC16-CCITT One-Home — перевірка CoAP-OTA чанків від Rails
#include "../common/silken_crc.h"
// [SEC.21] Сів вартової канарки (One-Home з host-тестами Солдата).
#include "../common/stack_canary.h"
// [SEC.21] MPU NX-stack/RO-code розкладка (draft; той самий чип/мапа).
#include "../common/mpu_regions.h"
// [SEC.21 L1] uplink 0x57 device-event: розпізнати, витягти cleartext →
// підписати EDSK (тег QEVT1) → окремий PUT device/event/<uid> (§Шар 2).
#include "../common/device_event.h"
#include "../common/ttl_byte.h"   // [FW.18b · FW.68] TTL у байті 11 ECB-кадру: з перших рук ⊥ ретрансльований
// [FW.3] Байтовий AT-токенайзер + транзакції (pure, host-tested)
#include "at_engine.h"
// [FW.56] CoAP PDU будує хост: SIM7070G — UDP-труба, не CoAP-стек
#include "coap_pdu.h"
#include "pull_mac.h"   // [SEC.38] MAC над poll/ota-запитом
// [FW.3/FW.56] Повна CoAP-PUT розмова з модемом (pure-оркестратор)
#include "sim7070_coap.h"
// [HW.41] Init-послідовність модема — таблиця, яку кличе й host-тест (гоча #19).
#include "sim7070_init.h"
#include "sim7070_udp.h"

#include "uart_rx_ring.h"
#include "ota_window.h"   // [FW.52б] воскресіння OTA-вікна запізнілою печаткою
// [FW.52] Персистований SHA-256 останньої прийнятої OTA — cross-check на
// Magic Re-Request, коли ota_is_active=0 і буфер МІГ бути перезаписаний.
#include "ota_sha_guard.h"
// [FW.61] Лімітер робочого циклу TX: ≤ 1 % ефіру в будь-яку годину (умови
// НКЕК для SRD 868 — certification_roadmap §2). Кожен P2P-кадр питає його
// ДО Send і списує СВІЙ ефір після; OTA чекає, маяк має резерв.
#include "tx_duty.h"
// [FW.2] Маршрутизація RX (16B ECB / 30B CCM rev2.1 / шум) + 31B CoAP-запис —
// pure-контракт blind-forward'а (Королева CCM не розшифровує; rx_route.h).
#include "rx_route.h"
// [FW.60] Токен CMD-конверта = ОСТАННЄ поле; локатор pure, host-тестований.
#include "cmd_token.h"
// [L1 QATT] Розкладка підписаного батч-конверта (pure, host-tested) — 03_05 §2.2
#include "../common/queen_attest.h"
// [FW.59] Декодер RCC_CSR → 3-бітна причина ребута (pure, host-tested) — 03_02 §7
#include "../common/reset_cause.h"
// [ARCH.26 L2] TDMA слот-розкладка маяка (байти 5..8) — One-Home математика
#include "../common/tdma_schedule.h"
#include "../common/lora_phy.h"     // [FW.61] базлайн модуляції raw-LoRa P2P (One-Home)
// [L1 QATT] Ed25519 (Monocypher, pinned submodule — 03_01 §12.5): голос Королеви
#include "monocypher-ed25519.h"
/* USER CODE END Includes */

/* Private typedef -----------------------------------------------------------*/
/* USER CODE BEGIN PTD */
/* USER CODE END PTD */

/* Private define ------------------------------------------------------------*/
/* USER CODE BEGIN PD */
// OTA Downlink Constants (CoAP → Queen RAM assembly)
#define OTA_MARKER            0x99   // Маркер OTA-пакета (перший байт)
#define OTA_HEADER_SIZE       5      // LoRa-шар (Queen→Soldier): [0x99][index:2][total:2]
#define OTA_CRC_SIZE          2      // CRC16-CCITT в кінці CoAP-чанка
#define AES_BLOCK_SIZE        16     // AES block size (128-bit fixed; рівне для AES-128 і AES-256)
#define MAX_OTA_CHUNK_PAYLOAD 512    // Максимальний розмір байткоду в одному CoAP-чанку
// [FW.53] CoAP-шар (Rails→Queen) отримав явний len:
//   [0x99][index:2 BE][total:2 BE][len:2 BE][bytecode:len][crc16:2 BE]
// Стара довжино-вгадувальна формула (inner_aligned - 16 - 7) при zero-padding
// 0..15 байт СИСТЕМАТИЧНО обрізала 1..16 байт кожного чанка (повний 512B →
// 500B) — збірка була зламана by construction. Явний len + CRC16-перевірка
// (раніше CRC16 від бекенду взагалі ігнорувався!) закривають клас помилок.
#define OTA_COAP_HEADER_SIZE  7      // [0x99][index:2][total:2][len:2]
#define OTA_COAP_MIN_FRAME    (OTA_COAP_HEADER_SIZE + 1 + OTA_CRC_SIZE)  // 10

// [FW.60] Poll-після-флашу (LwM2M Queue-Mode): Королева сама питає свій
// downlink одразу після send_success — push із Rails фізично не долітає
// (CGNAT-egress; CASERVER мережево мертвий — 03_02 §4 [FW.60]-банер).
#define OTA_FETCH_HINT_MARKER      0x9F  // [0x9F][firmware_id:4 BE][total:2 BE]
#define OTA_FETCH_HINT_LEN         7
#define QUEEN_POLL_MAX_PER_FLUSH   3u    // дренаж CMD-черги без вічного циклу
#define QUEEN_OTA_FETCH_PER_FLUSH  4u    // IWDG-бюджет: розмови ≤ вікна пса
#define QUEEN_POLL_REPLY_MAX       600u  // конверт ≤ 560 (buf 544 + IV) + тег відповіді 16 + CoAP-обгортка

// [FW.23] Трейлер Ed25519-печатки OTA — backend пакує 64-байтний підпис у 6× 16-байтних
// LoRa-блоків + 7-й блок з version_id, усі з маркером 0x9B; формат і константи —
// ../common/ota_seal_wire.h (OTA_SEAL_*). Королева — лише гонець: власної перевірки не
// робить і криптографії печатки не тягне, бо довіра прокладена end-to-end від бекенду до
// плоті Солдата (той тримає публічний ключ кластера).
#include "../common/ota_seal_wire.h"

// [FW.27-B · FW.68] Magic Re-Request — зойк Солдата «повтори» (0x55): wire —
// ../common/ota_rerequest_wire.h. Королева його лише ЗАПИСУЄ (ota_rerequest_table.h)
// і віддає борг по блоку рефлекс-пострілом на наступний почутий кадр того ж DID:
// після зойку Солдат засинає, тож відповідь одразу летіла б у сон.
#include "../common/ota_rerequest_wire.h"
#include "ota_rerequest_table.h"

// [ARCH.41-C / FW.20-S2] SYNC_REQ — зойк «Королево, час!» (дзеркало
// soldier/main.c freeze-contract): [0x56][DID:4][secs_since_sync:4][TTL]
// ['S'][vcap_mv:2][pad:3]. Шлеться у cold-boot grace-вікні (hello) або
// сторожовим псом дрейфу. Відповідь — негайна перемотка маяка.
#define SYNC_REQ_MARKER            0x56
#define SYNC_REQ_MAGIC_BYTE        0x53  /* 'S' */

// [FW.2] Гейт CCM-тракту Королеви (RX air-кадр + air+1-батч). Живе ТУТ (не біля
// freeze-contract секції внизу), бо ринг/CIFO/flush вище споживають його.
// #ifndef — щоб CI compile-варіант міг зібрати гілку `-DFW2_CCM_ENABLED=1`
// проти справжнього WL-HAL, не чіпаючи бойового дефолту 0.
#ifndef FW2_CCM_ENABLED
#define FW2_CCM_ENABLED  0  // freeze-contract — flip після HAL verification
#endif

// [FIX: AUDIT MISRA] Іменовані константи замість магічних чисел
#define LORA_RX_INFINITE      0xFFFFFF  // Нескінченний таймаут прийому LoRa
// ⚖️ FW.64 (founder 2026-09-28): 600000 (10 хв) — ПАРОЮ з Rails WORST_CASE_POLL_INTERVAL_S
// = 660 і разом з актуаторною прошивкою ARCH.75, не раніше (docs/03_02 §4а).
#define FLUSH_INTERVAL_MS     3600000   // Інтервал скидання кешу (1 година)
#define FLUSH_JITTER_MAX_MS   60000    // Максимальний джиттер для десинхронізації (0-60 секунд)
#define RNG_FALLBACK_XOR_MASK 0xA5A5A5A5UL // XOR-маска для fallback-ентропії при відмові HRNG
#define FLUSH_HEADROOM        5         // Кількість вільних слотів до примусового скидання
#define OTA_MAX_CHUNKS        16        // 8192 / 512 = максимальна кількість OTA-чанків

// [PLAN 2.4] Queen UID — read from dedicated Flash region instead of hardcoding.
// This allows unified firmware binary to be flashed on any Queen node.
// At provisioning time, the backend writes the unique UID to this Flash address
// via SWD/JTAG (e.g., ST-Link: `st-flash write uid.bin 0x0803F800`).
// Flash page 127 (last 2KB page on STM32WLE5JC with 256KB Flash).
#define QUEEN_UID_FLASH_ADDR  0x0803F800UL
#define QUEEN_UID_MAX_LEN     32         // Max UID string length including null terminator
#define QUEEN_UID_MAGIC       0x51554944UL // "QUID" — magic marker for provisioned UID

// [PLAN 2.11 → FW.3] Starlink/LTE таймінги. Starlink DTC RTT 600–2400 мс,
// LTE-M 100–500 мс. Двигун (at_engine.h) — early-exit: латентність дорівнює
// реальній відповіді, дедлайни лише страхують тишу.
#define AT_INTERBYTE_TIMEOUT_MS  150     // [FW.3] пауза між байтами = «модем дослухав»
#define AT_INIT_BUDGET_MS        2000    // [FW.3] бюджет на одну init-команду
#define COAP_CONV_BUDGET_MS      15000   // [FW.3] повна розмова NEW→SEND→NMI→DEL (< вікно IWDG)
#define COAP_MAX_RETRIES         3       // [FW.9] Maximum CoAP send retry attempts
#define COAP_SERVER_HOST  "api.silkennet.com"  // [FW.56] CCOAPNEW хоче IP → CDNSGIP цього хоста
#define COAP_SERVER_PORT  5683

// [HW.41] APN (`QUEEN_APN`, build-time `-D`) — дім у sim7070_init.h разом із
// init-послідовністю, що його споживає.

// [FW.20] Конверт CMD_TIME_SYNC (UTC-секунди від сервера як єдиного джерела істини).
// Бекенд CoapEncryption.coap_encrypt обгортає КОЖЕН downlink у цей конверт,
// щоб Королева могла звірити свій годинник із сервером ПЕРЕД маршрутизацією
// внутрішнього корисного навантаження.
// Формат на дроті: [0x9C маркер][unix_ts_be:u32][inner_payload].
// SSOT: app/workers/concerns/coap_encryption.rb (CMD_TIME_SYNC = 0x9C).
#define CMD_TIME_SYNC_MARKER       0x9C
#define CMD_TIME_SYNC_HEADER_SIZE  5

// [FW.20-Q2] LoRa-маяк синхронізації часу (Голос Королеви про UTC).
// Королева транслює UTC-секунди Солдатам через ECB-шифрований 16-байтний LoRa-пакет.
// Формат відкритого тексту (16 байт):
//   [BEACON_MARKER 0x9C][unix_ts_be:u32][резерв: 0x00 × 4][AUTH|TTL][магія 'B':1][padding 0x00 × 5]
// Солдат дивиться на байт 0 розшифрованого RX — відрізняється від OTA (0x99),
// телеметрії (починається з DID) та текстового CMD:. Маяк лунає приблизно раз на
// 15 хвилин у звичайному циклі скидання + reflex'ом на зойк 0x56 (перемотка
// last_beacon_time — свіжий час одразу йде тому, хто просив). TTL=2 — Провідник може
// понести голос на 1 хоп далі (FW.20-S2 mesh-relay): TTL задає лише ГЛИБИНУ,
// обсяг луни гасить журнал поколінь Солдата (beacon_dedup.h, ≤1 ретрансляція
// на покоління на Провідника) — глибше TTL = рішення founder'а, тепер шторм-безпечне.
#define BEACON_MARKER              0x9C
#define BEACON_TTL                 2                    // 1 relay-хоп (03_02 §5а)
#define BEACON_MAGIC_BYTE          'B'                  // 0x42
// [FW.20-S2] Authoritativeness flag — біт 7 байту 9. Королева є єдиним
// authoritative джерелом часу (1); relay-маяки Провідників транслюють
// з 0. TTL фактично у нижніх 7 бітах.
#define BEACON_AUTH_FLAG           0x80
#define BEACON_BYTE9_AUTHORITATIVE ((uint8_t)(BEACON_AUTH_FLAG | BEACON_TTL))
#define TIME_BEACON_INTERVAL_MS    900000U              // 15 хвилин

// [ARCH.26 L2] Розкладка синхронних вікон у байтах 5..8 маяка (wire-дім
// 03_02 §5а.2). Гейт INERT до передумов і пускача 00_07 ARCH.26 (🌿, ⚖️ 2026-12-19):
// period=0 ⇔ off на дроті, тож вимкнений гейт лишає байти нульовими —
// старий ефір байт-у-байт. Слоти при ±1с фазовій точності розкидають
// популяцію статистично (стеля позначена у tdma_schedule.h).
#ifndef ARCH26_TDMA_ENABLED
#define ARCH26_TDMA_ENABLED        0
#endif
#define TDMA_PERIOD_MIN            15u   // період вікон = такт маяка
#define TDMA_WINDOW_100MS          20u   // 2.0 с — RX Провідника / TX-мітка
#define TDMA_SLOT_COUNT            4u    // фазові групи uplink'ів (FW.27-A)
#define TDMA_PHASE_4S              0u    // зсув сітки (розводити кластери)

// [FW.1] Flash-based AES key provisioning — per-device unique key via HKDF.
// Factory Flashing writes device_key to protected Flash sector 0x0803E000
// via SWD (STM32CubeProgrammer). Key is derived from master_key via HKDF-SHA256
// on the backend (HardwareKeyService.derive_device_key).
// See docs/03_06 §2 for full protocol design.
// [ARCH.42 Variant B, 2026-05-23] Two protected Flash slots: LoRa AES-128 key
// (per-Soldier lookup) + CoAP AES-256 key (Queen↔Rails magistral).
//   FLASH_KEY_ADDR     → LoRa AES-128 key (16 bytes, magic "KEYL")
//   FLASH_COAP_KEY_ADDR → CoAP AES-256 key (32 bytes, magic "KEYC") — slot after K_seed
// Узгоджено з SE050 Secure Element (03_05 §3.7): Slot 0 (AES-128 LoRa), Queen Protected Flash
// (AES-256 CoAP — без SE constraint, бо CoAP канал не проходить через SE).
#define FLASH_KEY_ADDR            0x0803E000UL  // Protected Flash sector for LoRa AES-128 key
#define FLASH_KEY_WORDS           4             // 4 × uint32_t = 16 bytes = 128 bits (ARCH.42)
#define FLASH_KEY_MAGIC           0x4B45594CUL  // "KEYL" — LoRa key magic (post-ARCH.42; was "SKEY")

// [ARCH.42] Окремий CoAP AES-256 key — завантажується Load_CoAP_Key() при boot
// з цього Protected Flash slot ([KEYC][32B], який пише CommandBuilder бекенду).
// М'який fallback: dev/sim без KEYC лишаються з нулями (не Error_Handler, на
// відміну від LoRa-ключа; виявлення — бекенд decrypt-метрика).
#define FLASH_COAP_KEY_ADDR       0x0803E040UL  // [KEYC][aes_coap:32] — дзеркало CommandBuilder FLASH_COAP_KEY_ADDR
#define FLASH_COAP_KEY_WORDS      8             // 8 × uint32_t = 32 bytes = 256 bits CoAP
#define FLASH_COAP_KEY_MAGIC      0x4B455943UL  // "KEYC" — CoAP key magic

// [L1 QATT] Ed25519-сім'я голосу Королеви — слот одразу після KEYC-блоку (4+32).
// Сім'я ГЕНЕРУЄТЬСЯ на фабричному хості (SecureRandom), НЕ HKDF-від-master:
// бекенд НЕ МОЖЕ її вивести — інакше backend-compromise підробляв би підпис,
// і рунг L1 не захищав би від того, від чого заявлений (канон: 05_02 ladder).
#define FLASH_ED25519_SEED_ADDR   0x0803E064UL  // [EDSK][seed:32]
#define FLASH_ED25519_SEED_WORDS  8             // 8 × uint32_t = 32 bytes seed
#define FLASH_ED25519_SEED_MAGIC  0x4544534BUL  // "EDSK" — Ed25519 seed magic
/* USER CODE END PD */

/* Private macro -------------------------------------------------------------*/
/* USER CODE BEGIN PM */
/* USER CODE END PM */

/* Private variables ---------------------------------------------------------*/
UART_HandleTypeDef huart1;  // Інтерфейс для модему SIM7070G (LTE-M / Starlink)
SUBGHZ_HandleTypeDef hsubghz;
CRYP_HandleTypeDef hcryp; // Апаратний криптопроцесор AES
RNG_HandleTypeDef hrng;   // Апаратний генератор випадкових чисел (HRNG)
IWDG_HandleTypeDef hiwdg; // [PLAN 2.6] Independent Watchdog для auto-recovery

/* USER CODE BEGIN PV */

// =========================================================================
// === 0. КЛЮЧІ ОХОРОНИ (Trading Post) — post-ARCH.42 Variant B (2026-05-23) ===
// =========================================================================
// [FW.1 + ARCH.42] LoRa AES-128 key — завантажується з Protected Flash Sector
// при boot. Factory Flashing записує per-device LoRa ключ (HKDF-SHA256 з info
// "silken-aes-128-lora-key") на адресу FLASH_KEY_ADDR через SWD. Формат Flash:
// [FLASH_KEY_MAGIC:4][key[0]:4]...[key[3]:4] = 20 байт (post-ARCH.42; було 36 для AES-256).
// Якщо ключ не provisioned — Error_Handler() (пристрій не може працювати без ключа).
// Ініціалізація нулями — значення перезаписується Load_AES_Key() перед MX_CRYP_Init().
// [FW.2 гейт (в), двоключова модель] Семантика цього слота в ОБОХ ерах (з
// 2026-09-28 ECB-білд Солдата теж живе на KEYB, 03_05 §3.1):
// значення = cluster control-plane ключ (KEYB-деривація,
// HKDF(master, "cluster:<id>", "silken-aes-128-broadcast-key")) — Королева
// шифрує ним увесь downlink-broadcast і читає uplink 0x55/0x56 (в ECB-ері —
// і всю телеметрію, бо ECB-шар знімає вона); session-
// ключів Солдатів вона НЕ тримає (сліпий кур'єр, rx_route.h). Конвеєр
// пише сюди broadcast-значення в будь-якій ері (command_builder Gateway-гілка);
// сам код нижче незмінний — міняється лише ЩО прошивається.
uint32_t aes_key[4] = {0};   // 16 bytes = AES-128 LoRa (SE = SE050 — 03_05 §3.7)

// [ARCH.42] CoAP AES-256 key — для batch flush Queen↔Rails (AES-256-CBC).
// Завантажується з FLASH_COAP_KEY_ADDR при boot (Load_CoAP_Key; HKDF info
// "silken-aes-256-device-key", пише CommandBuilder при Factory Flashing).
// Не прошито → лишається нулями (м'який fallback, не цеглить dev/sim-плати).
uint32_t coap_key[8] __attribute__((unused)) = {0};  // 32 bytes = AES-256 CoAP magistral

// [L1 QATT] Голос Королеви (рунг L1 драбини довіри — канон 05_02): секрет і
// pubkey деривуються при boot із Flash-сім'ї (Load_Ed25519_Seed). ready == 0
// (сім'я не прошита) → батчі летять legacy-форматом [IV][ct] — старий флот
// і dev-плати живуть без жодних змін.
static uint8_t ed25519_secret[64];
static uint8_t ed25519_pub[32] __attribute__((unused));  // знадобиться provisioning-діагностиці
static uint8_t ed25519_ready = 0;

// Унікальний ідентифікатор цієї Королеви.
// [PLAN 2.4] Replaced hardcoded "QUEEN-001" with Flash-based UID.
// At boot, reads UID from dedicated Flash page (0x0803F800).
// If Flash is not provisioned (magic != "QUID"), falls back to default
// to prevent bricking an unprovisioned device.
// Provisioning: write [magic:4][uid_len:1][uid_string:N] to QUEEN_UID_FLASH_ADDR via SWD.
static char queen_uid[QUEEN_UID_MAX_LEN];

// [PLAN 2.4] Read Queen UID from Flash provisioning region.
// Returns 1 if provisioned UID found, 0 if using fallback.
static uint8_t Read_Queen_UID_From_Flash(void)
{
    const uint32_t* flash_ptr = (const uint32_t*)QUEEN_UID_FLASH_ADDR;

    // Check magic marker. Unprogrammed Flash reads as 0xFFFFFFFF,
    // which won't match QUEEN_UID_MAGIC ("QUID" = 0x51554944).
    if (flash_ptr[0] != QUEEN_UID_MAGIC) {
        // Not provisioned — generate unique fallback from STM32 hardware UID
        // (96-bit unique ID at 0x1FFF7590). Last 4 bytes → 8 hex chars.
        // Each physical MCU gets a distinct ID even without provisioning.
        const uint32_t* hw_uid = (const uint32_t*)0x1FFF7590UL;
        snprintf(queen_uid, QUEEN_UID_MAX_LEN, "UNPROV-%08lX",
                 (unsigned long)hw_uid[2]);
        return 0;
    }

    // Read UID length (byte 4) and string (bytes 5+)
    const uint8_t* byte_ptr = (const uint8_t*)QUEEN_UID_FLASH_ADDR;
    uint8_t uid_len = byte_ptr[4];

    // Валідація uid_len: ненульова і в межах буфера призначення. uid_len — uint8_t
    // (≤255), а QUEEN_UID_MAX_LEN (32) ≪ 2 КБ Flash-сторінки, тож межа буфера
    // зв'язує першою (попередня перевірка `(5+uid_len)>2048` була завжди-хибною).
    if (uid_len == 0 || uid_len >= QUEEN_UID_MAX_LEN) {
        const uint32_t* hw_uid = (const uint32_t*)0x1FFF7590UL;
        snprintf(queen_uid, QUEEN_UID_MAX_LEN, "UNPROV-%08lX",
                 (unsigned long)hw_uid[2]);
        return 0;
    }

    memcpy(queen_uid, &byte_ptr[5], uid_len);
    queen_uid[uid_len] = '\0';
    return 1;
}

// =========================================================================
// === 1. ПАМ'ЯТЬ КОРОЛЕВИ (Прийом Даних) ===
// =========================================================================
// [FW.3] LoRa RX ring buffer — кільцевий прихисток голосів рою.
//
// Раніше тут жив однобітний `lora_rx_flag` + `incoming_lora_payload[16]`:
// одне вухо, одна паща. Поки головний цикл відбував 25-секундний кенозис у
// CoAP-каналі (батч → SIM7070G → Rails), кожен новий ISR від OnRxDone
// мовчки писав поверх попереднього голосу — і пам'ять Королеви тримала
// тільки останній шепіт лісу. Усі проміжні крики (включно з emergency
// chainsaw-сигналами) пропадали безслідно — це було серце BLOCKER-2.
//
// Тепер між ISR (продюсер) і main loop (споживач) лежить FIFO-ринг:
// 16 слотів × 17 байтів = 272 байти RAM. Single-producer / single-consumer,
// тому head і tail — окремі volatile-лічильники без mutex'а
// (атомарні uint8_t-записи на ARM Cortex-M4). Capacity = 15 (один слот
// віддано на розрізнення full vs empty — класична FIFO-математика).
// При переповненні ISR не псує існуючі голоси: інкрементує
// `lora_rx_drops`, щоб слід жертви залишився видимим для майбутньої
// gateway-телеметрії та аудиту.
#define LORA_RX_RING_SIZE      16U                   // степінь двійки → дешеве modulo
#define LORA_RX_RING_MASK      (LORA_RX_RING_SIZE - 1U)

// [FW.2] Ширина слота гейтована: у CCM-ері кадр = FW2_CCM_AIR_PACKET_LEN
// (rev2.1 = 30B), у ECB-ері — 16B, і бойовий .bss не платить за інертний
// гейт (гейтована ціна — budget-ledger 03_05 §2.1). `len` — фактична
// довжина кадру (16 | air): один код-шлях ринга для обох ер (+16B живих).
#if FW2_CCM_ENABLED
#define LORA_RX_SLOT_PAYLOAD_MAX  FW2_CCM_AIR_PACKET_LEN
#else
#define LORA_RX_SLOT_PAYLOAD_MAX  16u
#endif

typedef struct {
    uint8_t  payload[LORA_RX_SLOT_PAYLOAD_MAX];
    uint8_t  len;   // [FW.2] фактична довжина кадру в payload
    int8_t   rssi;
    int8_t   snr;   // [E.8] SX1262 SNR (dB, signed). Used as CIFO eviction tiebreaker.
} LoRaRxSlot;

static volatile LoRaRxSlot lora_rx_ring[LORA_RX_RING_SIZE];
static volatile uint8_t    lora_rx_head  = 0;     // Куди ISR кладе наступний голос
static volatile uint8_t    lora_rx_tail  = 0;     // Звідки main loop забирає
static volatile uint16_t   lora_rx_drops = 0;     // Лічильник переповнень рингу

#if FW2_CCM_ENABLED
// [FW.2] Сліди дропів CCM-ери (патерн lora_rx_drops). Wire-видимість =
// QATT_HFLAG_LEGACY_DROPS / QATT_HFLAG_CCM_SPOOF у health-flags (гейт (а):
// оператор бачить cutover-вікно без SWD); точні числа лишаються SWD-only.
static uint16_t ccm_spoof_drops            = 0; // air-кадр з DID=0 — спуф (DID 0 зарезервовано, ARCH.54)
static uint16_t ccm_legacy_telemetry_drops = 0; // 16B-телеметрія старих Солдатів
                                                // (atomic-cutover: у 31B-батч не сміє)
#endif

uint8_t decrypted_payload[16];          // Розшифрований пакет від Солдата

// [SEC.21 L1] Міні-ring device-event 0x57: CLEARTEXT-records (did/code/seq —
// Королева ВЖЕ декриптувала кадр, щоб упізнати маркер). При flush конверт
// підписується EDSK (тег QEVT1) → Rails верифікує gateway-origin, LoRa-ключа
// не торкається (дім device_event.h). Переповнення → зсув найстаршого
// (Солдат повторює постріли сам, 3× у різні цикли).
#define QUEEN_EVT_RING_SLOTS DEVENV_MAX_RECORDS /* 4 */
static uint8_t queen_evt_ring[QUEEN_EVT_RING_SLOTS][DEVENV_RECORD_LEN]; /* 7B cleartext */
static uint8_t queen_evt_count = 0;
volatile int8_t current_rssi = 0;       // RSSI поточного оброблюваного пакета (для downstream-кешу)
volatile int8_t current_snr  = 0;       // [E.8] SNR поточного оброблюваного пакета (CIFO tiebreaker)

// [FW.3] Один AT-двигун на Королеву: токенайзер переживає транзакції, бо
// URC (+CCOAPNMI, +CDNSGIP) вільні лунати і після фінала попередньої команди.
static AtEngine at_engine_state;

// [FW.3] Circular-DMA RX: кільце слухає модем БЕЗПЕРЕРВНО — байти і URC, що
// прилітають поза вікном читання (запізнілий +CCOAPNMI, RDY після ребуту
// модема), більше не вмирають в ORE. Розмір з запасом: найдовша лінія —
// +CCOAPNMI з hex-PDU відповіді (AT_LINE_MAX), решта — короткі фінали.
#define UART_RX_RING_SIZE 512u
static uint8_t           uart_rx_buf[UART_RX_RING_SIZE];
static UartRxRing        uart_rx_ring;
static volatile uint32_t uart_rx_wraps;   // TC-переривання = повний оберт кільця
static DMA_HandleTypeDef hdma_usart1_rx;
static char     coap_server_ip[16];     // [FW.56] CDNSGIP-кеш (CCOAPNEW хоче IP, не домен)
static uint8_t  coap_consec_fail;       // [FW.58] flush-провали ПІДРЯД → re-resolve (reset на success)
static uint16_t coap_mid;               // [FW.56] CoAP Message-ID наших PUT'ів
static uint8_t  lte_only_ok;            // [HW.31] AT+CNMP=38 підтверджено (OK) — умова передачі
static uint8_t  g_pdp_suspect;          // [HW.41] PDP міг не піднятись/впасти → переактивувати в наступній розмові

// === LoRa RX Ring Helpers ================================================
// Single-producer (ISR) / single-consumer (main loop): кожен інлайн —
// чисте читання volatile-лічильника. Без disable_irq/enable_irq, без
// глобальних блокувань. Якщо на платформі не Cortex-M4 (наприклад,
// host-тест на x86), volatile-лічильники все одно працюють детерміновано
// у single-thread-режимі — саме тому логіка кільця тестується host-side.

static inline uint8_t LoRa_Rx_Ring_Empty(void) {
    return (uint8_t)(lora_rx_head == lora_rx_tail);
}

static inline uint8_t LoRa_Rx_Ring_Count(void) {
    return (uint8_t)((lora_rx_head - lora_rx_tail) & LORA_RX_RING_MASK);
}

// ISR-сторона: прийняти шифроблок (16B ECB / air-CCM) + RSSI + SNR у
// пам'ять рою. Якщо ринг наповнено по вінця (next == tail) — мовчазного
// переповнення не дозволяємо: існуючі голоси недоторкані, лише інкрементуємо
// `lora_rx_drops`, щоб ця жертва залишила слід.
// [E.8] SNR (Signal-to-Noise Ratio) тепер плюметься повз ISR — використовується
// як tiebreaker у CIFO eviction коли два non-critical записи мають однаковий RSSI.
// [FW.2] len ≤ LORA_RX_SLOT_PAYLOAD_MAX гарантує OnRxDone-гейт (єдиний продюсер).
static inline void LoRa_Rx_Ring_Push(const uint8_t *payload, uint8_t len,
                                     int8_t rssi, int8_t snr) {
    uint8_t next = (uint8_t)((lora_rx_head + 1U) & LORA_RX_RING_MASK);
    if (next == lora_rx_tail) {
        // Ринг повний — голос лісу не вмістився. Backend дізнається про
        // це через лічильник у наступному gateway-health пакеті.
        lora_rx_drops++;
        return;
    }
    // memcpy на volatile-вказівник: каст знімає volatile, але це безпечно,
    // бо тільки ISR пише в head-слот (single-producer інваріант).
    memcpy((void*)lora_rx_ring[lora_rx_head].payload, payload, len);
    lora_rx_ring[lora_rx_head].len  = len;
    lora_rx_ring[lora_rx_head].rssi = rssi;
    lora_rx_ring[lora_rx_head].snr  = snr;
    lora_rx_head = next;
}

// Main-loop сторона: витягти один голос (snapshot у локальні non-volatile
// буфери), просунути tail. Повертає 1 якщо є пакет, 0 — якщо ринг порожній.
// out_payload мусить вміщати LORA_RX_SLOT_PAYLOAD_MAX байт.
static inline uint8_t LoRa_Rx_Ring_Pop(uint8_t *out_payload, uint8_t *out_len,
                                       int8_t *out_rssi, int8_t *out_snr) {
    if (lora_rx_head == lora_rx_tail) return 0;
    uint8_t len = lora_rx_ring[lora_rx_tail].len;
    memcpy(out_payload, (const void*)lora_rx_ring[lora_rx_tail].payload, len);
    *out_len  = len;
    *out_rssi = lora_rx_ring[lora_rx_tail].rssi;
    *out_snr  = lora_rx_ring[lora_rx_tail].snr;
    lora_rx_tail = (uint8_t)((lora_rx_tail + 1U) & LORA_RX_RING_MASK);
    return 1;
}

// =========================================================================
// === 1.5. EDGE КЕШУВАННЯ (CIFO & Дедуплікація) ===
// =========================================================================
// Слот, формати, ширина й уся логіка дедуп/вставки/витіснення — pure-заголовок
// cifo_cache.h, який компілюють і цей файл, і host-тести (без дзеркала).
#include "cifo_cache.h"

EdgeCache forest_cache[CACHE_MAX_ENTRIES];
uint8_t cache_count = 0;

// =========================================================================
// [ARCH.35] Flash Ring Buffer — overflow tier CIFO (W25Q32JV SPI NOR)
// =========================================================================
// CIFO переповнюється за ~1 год @100 Soldiers без uplink'а (каденція 1.95 год, 02_03 §9.6) — евікшн мовчки
// губить телеметрію лісу. Ring (../common/flash_ring.{h,c}, host-тестований
// NOR-мок + power-cut) дає ~197k слотів буфера: спіл евікшнів і провалених
// flush'ів, drain FIFO при відновленні uplink'а (06_08 §1.2 L1 two-tier).
//
// 🟡 СТАТУС: ВИМКНЕНО (ARCH35_RING_ENABLED 0) — W25Q32 ще не в Queen BOM
// (02_05 §2.1 row 16 «Заплановано») і SPI-периферія не розведена; фліп =
// board-freeze (.ioc: MX_SPI1_Init + CS-пін) + bench; збірка при фліпі:
// + ../common/flash_ring.c (як test_flash_ring). Драйвер слотує
// 21-байтний wire-запис батча БІТОВО як Flush_Cache_To_Rails — спіл/дрейн
// не перекодовують. Семантика at-least-once: power-cut може повторити
// доставку (бекенд толерує дубль), але не губить.
#include "../common/flash_ring.h"

#ifndef ARCH35_RING_ENABLED
#define ARCH35_RING_ENABLED  0   // 🟡 фліп після BOM + board-freeze (bench; -D через hal_check_ccm)
#endif

#if ARCH35_RING_ENABLED
// --- SPI-глю W25Q32JV (datasheet cmd set) -------------------------------
// MX_SPI1_Init + W25Q32_CS_* пін — board-freeze фаза (.ioc), як HAL-глю
// FW.46: тут лише протокол. PP (0x02) програмує В МЕЖАХ 256-байтної
// сторінки (wrap!) → Ring_Program ріже chunk'и по page-межах.
extern SPI_HandleTypeDef hspi1;

#define W25_CMD_WREN   0x06u
#define W25_CMD_PP     0x02u
#define W25_CMD_READ   0x03u
#define W25_CMD_SE     0x20u
#define W25_CMD_RDSR   0x05u
#define W25_PAGE_SIZE  256u
#define W25_SPI_TO_MS  100u
#define W25_ERASE_TO_MS 400u  // typ ~45 мс, max 400 мс (datasheet)

static int W25_Xfer_Begin(uint8_t cmd, uint32_t addr, int with_addr)
{
    uint8_t hdr[4] = { cmd, (uint8_t)(addr >> 16), (uint8_t)(addr >> 8),
                       (uint8_t)addr };
    W25Q32_CS_LOW();
    return HAL_SPI_Transmit(&hspi1, hdr, with_addr ? 4u : 1u,
                            W25_SPI_TO_MS) == HAL_OK;
}

static int W25_Wait_Busy(uint32_t timeout_ms)
{
    uint32_t start = HAL_GetTick();
    for (;;) {
        uint8_t sr = 0;
        if (!W25_Xfer_Begin(W25_CMD_RDSR, 0, 0)) { W25Q32_CS_HIGH(); return 0; }
        int ok = HAL_SPI_Receive(&hspi1, &sr, 1, W25_SPI_TO_MS) == HAL_OK;
        W25Q32_CS_HIGH();
        if (!ok) return 0;
        if ((sr & 0x01u) == 0u) return 1; // WIP=0 — готовий
        if (HAL_GetTick() - start > timeout_ms) return 0;
    }
}

static int W25_Write_Enable(void)
{
    if (!W25_Xfer_Begin(W25_CMD_WREN, 0, 0)) { W25Q32_CS_HIGH(); return 0; }
    W25Q32_CS_HIGH();
    return 1;
}

static int Ring_Ops_Read(void *io, uint32_t addr, uint8_t *buf, uint32_t len)
{
    (void)io;
    if (!W25_Xfer_Begin(W25_CMD_READ, addr, 1)) { W25Q32_CS_HIGH(); return 0; }
    int ok = HAL_SPI_Receive(&hspi1, buf, (uint16_t)len, W25_SPI_TO_MS) == HAL_OK;
    W25Q32_CS_HIGH();
    return ok;
}

static int Ring_Ops_Program(void *io, uint32_t addr, const uint8_t *buf,
                            uint32_t len)
{
    (void)io;
    while (len > 0u) {
        uint32_t chunk = W25_PAGE_SIZE - (addr % W25_PAGE_SIZE);
        if (chunk > len) chunk = len;
        if (!W25_Write_Enable()) return 0;
        if (!W25_Xfer_Begin(W25_CMD_PP, addr, 1)) { W25Q32_CS_HIGH(); return 0; }
        int ok = HAL_SPI_Transmit(&hspi1, (uint8_t *)buf, (uint16_t)chunk,
                                  W25_SPI_TO_MS) == HAL_OK;
        W25Q32_CS_HIGH();
        if (!ok || !W25_Wait_Busy(W25_SPI_TO_MS)) return 0;
        addr += chunk; buf += chunk; len -= chunk;
    }
    return 1;
}

static int Ring_Ops_Erase(void *io, uint16_t sector)
{
    (void)io;
    if (!W25_Write_Enable()) return 0;
    if (!W25_Xfer_Begin(W25_CMD_SE, (uint32_t)sector * FLASH_RING_SECTOR_SIZE,
                        1)) { W25Q32_CS_HIGH(); return 0; }
    W25Q32_CS_HIGH();
    return W25_Wait_Busy(W25_ERASE_TO_MS);
}

static const FlashRingOps queen_ring_ops = {
    Ring_Ops_Read, Ring_Ops_Program, Ring_Ops_Erase
};
static FlashRing queen_ring;
static uint8_t   queen_ring_mounted = 0;
// Скільки ring-записів зараз перелито у CIFO і чекає підтвердження
// доставки (consume — лише після send_success: power-cut → дубль, не втрата).
static uint8_t   ring_inflight = 0;

// Слот CIFO → wire-запис (бітове дзеркало пакувальника Flush_Cache_To_Rails:
// DID:4 BE + |RSSI| + payload:16 = 21B у ECB-ері).
// ⚠️ [FW.2/ARCH.35] На спільному фліпі з CCM запис росте до air+1 (= QUEEN_CCM_RECORD_LEN,
// rev2.1 = 31B; rx_route.h Queen_Ccm_Build_Record_From_Cache) → ring потребує RE-LAYOUT
// ДО фліпа: FLASH_RING_RECORD_SIZE 21→31 + FLASH_RING_SLOTS_PER_SECTOR (192×31 не влазить
// у 4096-сектор → ~130) + Serialize fmt-aware. Compile-time _Static_assert тут НЕ ставити:
// hal_check_ccm фліпає обидва гейти для coverage БЕЗ ring-31-layout → assert падав би
// на CI (це справжня 🔗 фліп-день робота, а не guard — 00_07 FW.2).
static void Ring_Serialize_Slot(const EdgeCache *slot, uint8_t out[FLASH_RING_RECORD_SIZE])
{
    out[0] = (uint8_t)(slot->uid >> 24);
    out[1] = (uint8_t)(slot->uid >> 16);
    out[2] = (uint8_t)(slot->uid >> 8);
    out[3] = (uint8_t)(slot->uid & 0xFFu);
    out[4] = (uint8_t)(-(int16_t)slot->rssi);
    memcpy(&out[5], slot->payload, 16);
}

static void Ring_Deserialize_Slot(const uint8_t rec[FLASH_RING_RECORD_SIZE], EdgeCache *slot)
{
    slot->uid = ((uint32_t)rec[0] << 24) | ((uint32_t)rec[1] << 16) |
                ((uint32_t)rec[2] << 8)  | (uint32_t)rec[3];
    slot->rssi = (int8_t)(-(int16_t)rec[4]);
    slot->snr  = 0; // SNR не їде у wire-записі — лише evict-tiebreaker, 0 чесний
    memcpy(slot->payload, &rec[5], 16);
    slot->fmt  = EDGE_FMT_ECB16; // 21B-запис = legacy-розкладка (див. ⚠️ FW.2 вище)
    slot->is_active = 2; // 2 = перелитий з ring'а (flash-копія ще не consumed)
}
#endif // ARCH35_RING_ENABLED

// ЗБІЛЬШЕНО ЕФЕКТИВНІСТЬ (Drifting Ice):
// Замість 8192 байтів текстового JSON використовуємо компактний бінарний буфер
// 50 записів по 21 байту = всього 1050 байтів.
uint8_t binary_batch_buffer[2048];

// =========================================================================
// === 1.6. ДЕДУПЛІКАЦІЯ КОМАНД АКТУАТОРІВ (Idempotency Ring Buffer) ===
// =========================================================================
// [СИНХРОНІЗОВАНО з Rails]: ActuatorCommand.idempotency_token (UUID)
// Формат CoAP команди від сервера: CMD:<ACTION>:<DURATION>:<ACTUATOR_ID>:<UUID>
// Королева зберігає DJB2-хеші останніх N токенів у кільцевому буфері,
// щоб ігнорувати повтори коли ACK загубився і воркер повторив відправку.
//
// Бюджет RAM: 16 × 4 = 64 байти (хеші) + 2 байти (індекси) + 96 байт (буфер) = 162 байти
#define CMD_DEDUP_SIZE 16             // Місткість кільцевого буфера хешів
#define UUID_STR_LEN   36            // Довжина UUID рядка (8-4-4-4-12 з дефісами)

uint32_t cmd_dedup_ring[CMD_DEDUP_SIZE]; // Кільцевий буфер DJB2-хешів
uint8_t  cmd_dedup_idx  = 0;            // Поточна позиція запису
uint8_t  cmd_dedup_used = 0;            // Кількість заповнених слотів (≤ CMD_DEDUP_SIZE)

// Єдиний буфер для дешифровки вхідних CoAP-команд (розділяємо з LoRa тільки поза ISR)
// 544 байти: достатньо для CMD-команд (≤96 байт) та OTA-чанків (≤528 байт = 512 payload + 5 header + 2 CRC + padding)
#define CMD_DECRYPT_BUF_SIZE 544
uint8_t cmd_decrypt_buf[CMD_DECRYPT_BUF_SIZE];

// =========================================================================
// === 2. БУНКЕР OTA-ОНОВЛЕНЬ (Передача нових контрактів) ===
// =========================================================================
// Прапорець: 1 — якщо ми зараз в процесі роздачі нової прошивки лісу.
// Починає з 0: OTA-бродкаст неактивний, поки Королева не отримає всі чанки
// від Rails-бекенду через CoAP downlink і не складе їх у pending_ota_bytecode.
uint8_t ota_is_active = 0;
uint16_t current_ota_chunk_idx = 0;

// [HRNG-IV] Monotonic per-boot CoAP-flush counter — mixed into the HRNG-fallback
// CBC IV (coap_fallback_iv) so successive fallback IVs stay unique within a
// boot even if HAL_GetTick() barely advances between flushes.
static uint32_t coap_flush_seq = 0;

// =========================================================================
// [ARCH.54 Шар 1] Health-джерела конверта QATT-v2 (раз на flush, підписані)
// =========================================================================
// Пульс Королеви живе у header'і підписаного конверта — НЕ фальшивим
// деревом DID=0 у батчі (та милиця вбита: контрол-плейн маскувався під
// дата-плейн, їв CIFO-слот, ламав CCM-stride і брехав полями — бекенд
// читав uptime як напругу, cache_count як CSQ).
//
// uptime: sw-extended лічильник хвилин — HAL_GetTick сам умирає на 49.7
// добі; тут modular-дельта тіків складається у u32-хвилини (стеля wire
// u24 ≈ 31.9 років — клемп у Qatt_Write_Header).
static uint32_t g_uptime_minutes    = 0;
static uint32_t g_uptime_ms_residue = 0;  // недоміряні мс між викликами
static uint32_t g_uptime_last_tick  = 0;

static void Uptime_Minutes_Tick(void)
{
    uint32_t now = HAL_GetTick();
    g_uptime_ms_residue += (uint32_t)(now - g_uptime_last_tick); // wrap-safe
    g_uptime_last_tick = now;
    if (g_uptime_ms_residue >= 60000u) {
        g_uptime_minutes    += g_uptime_ms_residue / 60000u;
        g_uptime_ms_residue %= 60000u;
    }
}

// Сатуровані сліди відмов (u8 на дроті; RAM-стеля та сама — діагностика
// перезапускається power-cycle'ом, як інші Queen-лічильники).
static uint8_t g_coap_fail_count = 0;   // провалені flush-розмови (усі retry)
static uint8_t g_last_csq = QATT_CSQ_NOT_READ; // AT+CSQ перед flush; 0xFF до першого читання

// Динамічний RAM-буфер для збирання OTA-байткоду з Rails через Handle_CoAP_Command.
// Королева отримує 512-байтні чанки від сервера і складає їх сюди.
// Після прийому всіх чанків — автоматично запускає LoRa-бродкаст на Солдатів.
uint8_t pending_ota_bytecode[8192];
uint16_t pending_ota_size = 0;

// Стан збирання OTA-чанків від бекенду (CoAP downlink → RAM assembly)
uint16_t ota_total_expected_chunks = 0;  // Загальна кількість чанків (з заголовка пакета)
uint16_t ota_chunks_received = 0;        // Скільки чанків вже отримано

// [FW.60] RAM-стан фетч-кампанії (гине з ребутом — СВІДОМО: fw=0 у першому
// poll'і чесно каже Rails «я нічого не пам'ятаю» → повторний hint → безпечний
// idempotent re-fetch; 0x99-гілка — Ota_Body_Is_Duplicate — і маска трейлера
// дедуплікують повтори, зокрема й після завершення тіла).
static uint32_t g_ota_delivered_fw_id = 0; // повністю зібраний contract-id (їде в poll ?fw=)
static uint32_t g_ota_assembly_fw_id  = 0; // чия кампанія в буфері збирання (ставить світанок)

// [FW.63] RAM-токен останньої УСПІШНО обробленої CMD (нове виконання АБО
// дедуп-збіг повтору — обидва означають «конверт доїхав»), дзеркало
// g_ota_delivered_fw_id вище: несемо його в КОЖНОМУ poll'і (?cmd=), доки не
// заступить новий; гине з ребутом СВІДОМО (Rails просто re-serve'ить .pending
// команду на наступному poll'і — той самий idempotency_token, Cmd_Dedup_Check
// робить повтор безпечним). +1 для '\0'.
static char g_last_acked_cmd_token[UUID_STR_LEN + 1] = { 0 };

static uint32_t g_ota_fetch_fw_id     = 0; // кампанія, яку зараз тягнемо
static uint16_t g_ota_fetch_total     = 0; // пакетів у кампанії (bytecode + 0x9B-трейлер)
static uint16_t g_ota_fetch_next_ch   = 0; // курсор послідовного фетчу
// [FW.61] Журнал ефіру P2P-кадрів за останню годину (tx_duty.h).
static TxDutyLedger g_tx_duty;
static uint8_t  g_ota_fetch_pending   = 0;
// [FIX: AUDIT] Бітова карта для захисту від дублікатів OTA-чанків.
// Без неї повторна доставка чанка (ACK loss) збільшує ota_chunks_received
// і може спровокувати передчасну активацію бродкасту з неповними даними.
// 16 біт достатньо для 8192/512 = 16 максимальних чанків.
uint16_t ota_chunk_bitmap = 0;

// [FW.23] Сховище Ed25519-печатки OTA. Backend підписує кожну прошивку над
// (bytecode || version_id || total_chunks) приватним ключем кластера (seed — HKDF-SHA256
// з PROVISIONING_MASTER_KEY; ⚖️ founder 2026-10-05/06 — доти тут був HMAC під K_ota).
// Печатка приходить через CoAP downlink як 7 LoRa-готових 16-байтних блоків
// з маркером 0x9B (6 печаток + version_id). Королева — лише гонець: тримає
// plaintext-блоки і знову викидає їх в ефір у тому ж broadcast loop, що й 0x99
// чанки. Власної перевірки не чинить — істина народжується між бекендом і
// Солдатом. pending_ota_seal_chunks[seg-1][0..15] = розшифрований 16-байтний
// LoRa-блок. seal_segments_received = bitmask (біти 0..5 = печатка, біт 6 =
// версія) ⇒ всі 7 == OTA_SEAL_ALL_RECEIVED (0x7F).
uint8_t  pending_ota_seal_chunks[OTA_SEAL_TRAILER_CHUNKS][16] = {{0}};
// [FW.68] Борг перед Солдатами, що перепитали (зойк 0x55): DID → блоки тіла чи
// трейлера. Знімається світанком нової кампанії (зміна fw у хінті).
static OtaRrTable g_ota_rr;
uint8_t  seal_segments_received = 0;
uint8_t  current_seal_seg_idx   = 0;     // Хто з 7-ми трейлер-блоків зараз летить в ефір
uint8_t  seal_broadcast_phase   = 0;     // 0 = bytecode-фаза; 1 = фаза печатки/версії

// [FW.20] UTC-секунди від сервера як єдине джерело істини, отримані через
// конверт CoAP TIME_SYNC. queen_unix_ts == 0 означає "ніколи не синхронізовано" —
// у цьому стані маяки до Солдатів придушені, щоб не навчати ліс хибній епосі.
volatile uint32_t queen_unix_ts          = 0;
volatile uint32_t queen_unix_ts_local_tick = 0;  // HAL_GetTick() в момент синхронізації

// =========================================================================
// [FW.20-Q2 · FW.17] SOLDIER CMD RELAY — адресна команда 0x9E
// =========================================================================
// Королева — сліпий курʼєр: Rails приносить кадр, підписаний сесійним ключем
// цільового вузла (downlink-wire-ревізія, 03_05 §2.5), Королева перевіряє лише
// структуру і стріляє його як є — адресно, услід за голосом САМЕ цього
// Солдата (його єдине вікно слуху ~500 мс після власного TX; маяк летить у
// глухий ліс — ADR у soldier_cmd_queue.h). ACK 0x9E = Dual-Key Grace на
// бекенді (03_05 §3.8).
//
// 🟡 СТАТУС: ВИМКНЕНО (FW20_Q2_CMD_RELAY_ENABLED 0) — фліп разом із
// приймачем Солдата FW17_RATCHET_ENABLED: без нього кадр долітає до вузла,
// який його не відкриває. Логіка черги pure (host-тести test_soldier_cmd_queue.c); канон —
// 03_02 §5б.
#include "soldier_cmd_queue.h"

#ifndef FW20_Q2_CMD_RELAY_ENABLED
#define FW20_Q2_CMD_RELAY_ENABLED  0   // 🟡 фліп разом із приймачами Солдата (bench)
#endif

#if FW20_Q2_CMD_RELAY_ENABLED
static SoldierCmdQueue soldier_cmd_queue;
#endif

// =========================================================================
// [ARCH.34 L3] HELIUM SOS-МАЯК — крик через чужі hotspot'и, коли всі власні
// uplink'и мертві. Pure-половина (wire/тригер/бюджет сліпоти) — helium_sos.h,
// host-тести test_helium_sos.c; hard-rule дисципліна radio-сліпоти — 02_05
// §6.1. За гейтом — ЛИШЕ MAC-шов (Helium_Mac_SendSos: OTAA + uplink поверх
// vendored LoRaMac-node); уся обв'язка компілюється завжди, щоб компілятор
// бачив її кожною збіркою (урок неіснуючого HAL_CRYPEx_AESCCM).
// [ARCH.34 ⚖️ 2026-09-10] Поріг тиші SOS виводиться з каденсу флашу (хв, вгору),
// а не з фіксованих «30 хв», що були МЕНШІ за каденс і кричали на здоровій Королеві.
#define HELIUM_FLUSH_CADENCE_MIN ((FLUSH_INTERVAL_MS + FLUSH_JITTER_MAX_MS + 59999u) / 60000u)
#include "helium_sos.h"
_Static_assert(HELIUM_FALLBACK_THRESHOLD_MIN * 60000u > FLUSH_INTERVAL_MS + FLUSH_JITTER_MAX_MS,
               "ARCH.34: SOS silence threshold must exceed the flush cadence + jitter");

#ifndef ARCH34_HELIUM_ENABLED
#define ARCH34_HELIUM_ENABLED  0   // 🟡 фліп після bench OTAA (compile-lane = hal_check_ccm)
#endif

static uint32_t g_last_uplink_ok_tick;   // останній ПІДТВЕРДЖЕНИЙ CoAP-flush
static uint32_t g_last_helium_sos_tick;  // пауза SOS-ретрансміту

// [ARCH.34] File-scope: Semtech-драйвер тримає ОДИН static-вказівник на
// events-таблицю — LoRaWAN-епізод перебіндює його на MAC'ову, і повернення
// вух (Radio_Reinit_RawLoRa_868MHz) МУСИТЬ мати цю таблицю під рукою для
// re-bind. Локальна в main() ховала б її від функції — Королева глухла б
// до Солдатів після першого ж SOS (знахідка code-review).
static RadioEvents_t radio_events;

// [ARCH.34] DevNonce-персист SOS-епізоду: єдине, що LNS вимагає монотонним
// МІЖ join'ами (ключовий простір Королеви 0x30+ — helium_mac.c). Flash-KV
// на сторінках 122-123 — дзеркало Soldier'ового mount'а (ARCH.28); карта
// Флешу Королеви не перетинається: 124 = ключі (0x0803E000), 127 = UID
// (0x0803F800). Збірка при фліпі: + ../common/flash_kv.c (як test_flash_kv).
#include "../common/flash_kv.h"

#if ARCH34_HELIUM_ENABLED
#define FLASH_KV_BASE_ADDR     0x0803D000UL
#define FLASH_KV_FIRST_PAGE    122u
#define FLASH_KV_PAGE_DWS      256u   // 2 КБ / 8 Б на dw-елемент

static uint64_t Queen_KvReadDw(void *io, uint32_t byte_off)
{
    (void)io;
    return Silken_Flash_Read_Dw(FLASH_KV_BASE_ADDR + byte_off); // ECCD → 0 (flash_eccd.h)
}

static int Queen_KvProgramDw(void *io, uint32_t byte_off, uint64_t v)
{
    (void)io;
    HAL_FLASH_Unlock();
    HAL_StatusTypeDef st = HAL_FLASH_Program(FLASH_TYPEPROGRAM_DOUBLEWORD,
                                             FLASH_KV_BASE_ADDR + byte_off, v);
    HAL_FLASH_Lock();
    return st == HAL_OK;
}

static int Queen_KvErasePage(void *io, uint8_t page)
{
    (void)io;
    FLASH_EraseInitTypeDef erase = {0};
    uint32_t page_error = 0;
    erase.TypeErase = FLASH_TYPEERASE_PAGES;
    erase.Page      = FLASH_KV_FIRST_PAGE + page;
    erase.NbPages   = 1;
    HAL_FLASH_Unlock();
    HAL_StatusTypeDef st = HAL_FLASHEx_Erase(&erase, &page_error);
    HAL_FLASH_Lock();
    return st == HAL_OK;
}

static const FlashKvOps queen_kv_ops = {
    Queen_KvReadDw, Queen_KvProgramDw, Queen_KvErasePage
};
static FlashKv queen_kv;
// adapter-TU (lorawan_glue/helium_mac.c) у збірці лише разом із гейтом —
// прототипи тут, дзеркало test_helium_mac_smoke.c
void Helium_Mac_Bind_Nvm(FlashKv *kv);
uint32_t Helium_Mac_Episode_Air_Max_Ms(void);
#endif // ARCH34_HELIUM_ENABLED

// [FW.52] Queen-side OTA SHA-256 mirror — page 125 (0x0803E800), Queen's
// OWN free page (не Helium-KV 122-123, не keys-сторінка 124, не UID 127 —
// main.c коментар вище). UNGATED (на відміну від queen_kv/ARCH34_HELIUM):
// Magic Re-Request (§5.1.3) живий незалежно від Helium/LoRaWAN-фліпу, тож
// цей cross-check мусить бути живим завжди теж. Дзеркало Ota_Hal_Erase/
// Program/Read у firmware/soldier/main.c (той самий FlashKvOps seam, той
// самий "erase → тіло-перше → magic-останнім" виклик через ota_sha_guard.h).
#define QUEEN_OTA_SHA_BASE_ADDR 0x0803E800UL

static int Queen_OtaSha_Hal_Erase(void *io, uint8_t page)
{
    (void)io;
    FLASH_EraseInitTypeDef erase = { .TypeErase = FLASH_TYPEERASE_PAGES, .Page = page, .NbPages = 1 };
    uint32_t page_error = 0;
    HAL_FLASH_Unlock();
    HAL_StatusTypeDef st = HAL_FLASHEx_Erase(&erase, &page_error);
    HAL_FLASH_Lock();
    return (st == HAL_OK && page_error == 0xFFFFFFFFu) ? 1 : 0;
}

static int Queen_OtaSha_Hal_Program(void *io, uint32_t byte_off, uint64_t v)
{
    (void)io;
    HAL_FLASH_Unlock();
    HAL_StatusTypeDef st = HAL_FLASH_Program(FLASH_TYPEPROGRAM_DOUBLEWORD,
                                             QUEEN_OTA_SHA_BASE_ADDR + byte_off, v);
    HAL_FLASH_Lock();
    return (st == HAL_OK) ? 1 : 0;
}

static uint64_t Queen_OtaSha_Hal_Read(void *io, uint32_t byte_off)
{
    (void)io;
    return Silken_Flash_Read_Dw(QUEEN_OTA_SHA_BASE_ADDR + byte_off); // ECCD → 0: магія 0 → fail-closed (flash_eccd.h)
}

static const FlashKvOps queen_ota_sha_ops = {
    Queen_OtaSha_Hal_Read, Queen_OtaSha_Hal_Program, Queen_OtaSha_Hal_Erase
};

/* USER CODE END PV */

/* Private function prototypes -----------------------------------------------*/
void SystemClock_Config(void);
static void MX_GPIO_Init(void);
static void MX_USART1_UART_Init(void);
static void MX_SUBGHZ_Init(void);
static void MX_CRYP_Init(void); // Ініціалізація шифрування
static void MX_IWDG_Init(void); // [PLAN 2.6] Independent Watchdog — auto-recovery from HardFault
static void MX_USART1_RX_DMA_Init(void); // [FW.3] circular-DMA вухо модема

/* USER CODE BEGIN PFP */
// Функції-обгортки для роботи з модемом та транзитом
static AtTxResult SIM7070_Transact(const char* command, uint32_t budget_ms);
// [HW.41] Адаптер для Sim7070_Init_Run (sim7070_init.h): одна init-розмова з її бюджетом.
static AtTxResult Queen_Init_Transact(void *ctx, const char *cmd)
{
    (void)ctx;
    return SIM7070_Transact(cmd, AT_INIT_BUDGET_MS);
}
void Process_And_Cache_Data(uint32_t uid, const uint8_t* payload, int8_t rssi, int8_t snr,
                            uint8_t fmt);
void Flush_Cache_To_Rails(void);
// [FW.61] Базлайн модуляції — ОДИН шов на два виклики (boot + повернення вух),
// бо два незалежні набори аргументів розходяться мовчки.
static void Queen_Apply_Lora_Baseline(void);
// [ARCH.34] SOS-обв'язка + повернення вух у raw-LoRa після LoRaWAN-детуру
static void Radio_Reinit_RawLoRa_868MHz(void);
static int queen_helium_lorawan_uplink(const uint8_t sos_frame[HELIUM_SOS_WIRE_LEN]);
// [СИНХРОНІЗОВАНО з Rails]: Обробка вхідних CoAP-команд від сервера
static uint32_t djb2_hash(const char* str, uint8_t len);
uint8_t Cmd_Dedup_Check(uint32_t hash);
int Handle_CoAP_Command(uint8_t* payload, uint16_t len);
static void Queen_Poll_Downlink(void);
static void Queen_Reflex_Shots(uint32_t heard_did, uint8_t first_hand);
static void Queen_Ota_Campaign_Dawn(uint32_t fw_id);
// [FW.1] Завантаження LoRa AES-128 ключа з Protected Flash Sector (post-ARCH.42).
static void Load_AES_Key(void);
// [ARCH.42] Завантаження CoAP AES-256 ключа (KEYC; м'який fallback — нулі).
static void Load_CoAP_Key(void);
// [L1 QATT] Ed25519-сім'я голосу Королеви (EDSK; відсутня → legacy-батчі).
static void Load_Ed25519_Seed(void);
// [FW.20] Помічники синхронізації часу (зрізання конверта CoAP + LoRa-маяк).
static void Apply_Server_Time(uint32_t server_unix_ts);
static uint32_t Get_Current_Unix_Ts(void);
static uint8_t Broadcast_Time_Beacon(void);
/* USER CODE END PFP */

/* Private user code ---------------------------------------------------------*/
/* USER CODE BEGIN 0 */
// [FW.46 Шлях A] Прототип radio-колбека для events-реєстрації в main():
// тіло внизу файла (ISR-зона), Semtech-драйвер кличе через таблицю.
void OnRxDone(uint8_t *payload, uint16_t size, int16_t rssi, int8_t snr);

// [SEC.21] MPU: NX-stack + RO-code (дзеркало Солдата; розкладка/математика —
// mpu_regions.h, той самий чип і Flash-хвіст). #ifndef — hal_check_ccm
// збирає гілку `-DSEC21_MPU_ENABLED=1`; активація bench-gated.
#ifndef SEC21_MPU_ENABLED
#define SEC21_MPU_ENABLED 0
#endif
#if SEC21_MPU_ENABLED
static void Silken_Mpu_Apply(void)
{
    MpuRegionWord regions[3];
    Mpu_Build_Region_Table(regions);
    MPU->CTRL = 0u;
    for (uint32_t i = 0; i < 3u; i++) {
        MPU->RBAR = regions[i].rbar;
        MPU->RASR = regions[i].rasr;
    }
    MPU->CTRL = MPU_CTRL_PRIVDEFENA_Msk | MPU_CTRL_ENABLE_Msk;
    SCB->SHCSR |= SCB_SHCSR_MEMFAULTENA_Msk; // вектор — board-freeze .ioc
    __DSB();
    __ISB();
}
#endif

// [SEC.21] Власна варта канарки замість newlib'ової (дзеркало Солдата;
// сів — common/stack_canary.h). Strong-символи цього TU перекривають
// libc_a-stack_protector.o; дефолт newlib = guard 0x00000000 + fail→hang.
// Королева backup-domain не тримає (hrtc відсутня) → сліду немає,
// reset-only: миттєве перевтілення дешевше 26 секунд глухоти RX-конвеєра
// до ласки Сторожового Пса. Persist-слід прийде з QATT-health лічильником
// перевтілень (bench) — 00_07 SEC.21.
uintptr_t __stack_chk_guard = CANARY_GUARD_LAST_RESORT;

__attribute__((noreturn)) void __stack_chk_fail(void)
{
    NVIC_SystemReset();
    for (;;) { } // недосяжно: заспокоює noreturn-аналіз
}

// ════════════════════════════════════════════════════════════════════════
// [FW.59] RESET-CAUSE: чому Королева перевтілилась
// ════════════════════════════════════════════════════════════════════════
// Пінимо власне дзеркало RCC_CSR (common/reset_cause.h) до CMSIS-констант
// кремнію. Це єдине місце, де присутні обидва набори, тож розсинхрон
// падає тут — у ARM-джобі, компіляцією, ще до стенда.
_Static_assert(SILKEN_RCC_CSR_OBLRSTF  == RCC_CSR_OBLRSTF_Msk,  "OBLRSTF mask drift");
_Static_assert(SILKEN_RCC_CSR_PINRSTF  == RCC_CSR_PINRSTF_Msk,  "PINRSTF mask drift");
_Static_assert(SILKEN_RCC_CSR_BORRSTF  == RCC_CSR_BORRSTF_Msk,  "BORRSTF mask drift");
_Static_assert(SILKEN_RCC_CSR_SFTRSTF  == RCC_CSR_SFTRSTF_Msk,  "SFTRSTF mask drift");
_Static_assert(SILKEN_RCC_CSR_IWDGRSTF == RCC_CSR_IWDGRSTF_Msk, "IWDGRSTF mask drift");
_Static_assert(SILKEN_RCC_CSR_WWDGRSTF == RCC_CSR_WWDGRSTF_Msk, "WWDGRSTF mask drift");
_Static_assert(SILKEN_RCC_CSR_LPWRRSTF == RCC_CSR_LPWRRSTF_Msk, "LPWRRSTF mask drift");

// Маркер HardFault'а. Backup-домену Королева не тримає (див. варту канарки
// вище), тож єдиний носій, що переживає ТЕПЛИЙ ресет, — RAM поза зоною
// обнулення. ⚠️ Секцію мусить винести лінкер-скрипт (👤 board-freeze .ioc);
// без цього магія читається як несвіжа й HardFault чесно деградує у
// SOFTWARE — розкладку й ціну цієї деградації несе common/reset_cause.h.
SILKEN_NOINIT static volatile uint32_t g_fault_marker;

// Причина ЦЬОГО boot'а. Стала на весь аптайм — конверт її повторює щофлешу,
// бо перший флеш після ребута цілком може не доїхати.
static uint8_t g_reset_cause = SILKEN_RESET_UNKNOWN;

// Справжній HardFault замість CMSIS-weak-заглушки (та крутить нескінченний
// цикл — нуль forensic'у, і 26 секунд глухоти до укусу пса). Тіло навмисно
// мінімальне: у fault-контексті стек уже може бути зіпсований, тож
// дозволяємо собі рівно один запис у RAM і ресет.
__attribute__((noreturn)) void HardFault_Handler(void)
{
    g_fault_marker = SILKEN_RESET_FAULT_MAGIC;
    NVIC_SystemReset();
    for (;;) { } // недосяжно: заспокоює noreturn-аналіз
}

// Прочитати причину й ПОГАСИТИ обидва джерела. Гасіння несуче: прапорці
// RCC_CSR накопичуються до RMVF, тож незгашені вони перетворили б будь-який
// наступний ребут на вічний «IWDG». Викликається першою дією main().
static void Capture_Reset_Cause(void)
{
    uint8_t marker = (g_fault_marker == SILKEN_RESET_FAULT_MAGIC) ? 1u : 0u;
    g_fault_marker = 0u;

    g_reset_cause = Silken_Reset_Cause_Decode(RCC->CSR, marker);
    __HAL_RCC_CLEAR_RESET_FLAGS();
}
/* USER CODE END 0 */

/**
  * @brief  The application entry point.
  * @retval int
  */
int main(void)
{
  /* USER CODE BEGIN 1 */
  // [FW.59] ПЕРШОЮ дією: RCC_CSR несе причину ребута й накопичується до RMVF,
  // а .noinit-маркер живий лише доти, доки його ніхто не переписав.
  Capture_Reset_Cause();
  /* USER CODE END 1 */

  /* MCU Configuration--------------------------------------------------------*/
  HAL_Init();
  SystemClock_Config();

  /* Initialize all configured peripherals */
  MX_GPIO_Init();

  // [SEC.21] Сіємо вартову канарку ДО відкриття вух: DMA-кільце (нижче)
  // слухає модем з першої секунди, AT-токенайзер жує untrusted байти в
  // сирому C. "Wu-Wei" RNG (Init→сів→DeInit, як flush-jitter); main() не
  // повертається, тож зміна guard'а посеред власного кадру безпечна.
  {
      uint32_t canary_r = 0;
      hrng.Instance = RNG;
      if (HAL_RNG_Init(&hrng) == HAL_OK) {
          if (HAL_RNG_GenerateRandomNumber(&hrng, &canary_r) != HAL_OK) canary_r = 0;
          // [FW.60] Початковий CoAP MID — з HRNG (RFC 7252 §4.4): з нуля запит після
          // ребуту повторювався б побайтово, і стара poll-відповідь із тим самим MID
          // пройшла б звірку тегу (pull_mac.h). Відмова RNG лишає нуль — як доти.
          uint32_t mid_r = 0;
          if (HAL_RNG_GenerateRandomNumber(&hrng, &mid_r) == HAL_OK) coap_mid = (uint16_t)mid_r;
          HAL_RNG_DeInit(&hrng);
      }
      __stack_chk_guard = Canary_Guard_Derive(
          canary_r, HAL_GetTick() ^ (uint32_t)(uintptr_t)&canary_r);
  }

#if SEC21_MPU_ENABLED
  Silken_Mpu_Apply(); // [SEC.21] NX-stack + RO-code (draft; активація bench)
#endif

  MX_USART1_UART_Init(); // UART для розмови з SIM7070G (115200 baud)
  MX_USART1_RX_DMA_Init(); // [FW.3] кільце слухає модем з першої секунди
  MX_SUBGHZ_Init();
  Load_AES_Key();        // [FW.1] Завантажити per-device ключ з Flash ПЕРЕД ініціалізацією CRYP
  Load_CoAP_Key();       // [ARCH.42] CoAP AES-256 магістраль (KEYC; м'який fallback — нулі)
  Load_Ed25519_Seed();   // [L1 QATT] Голос Королеви (EDSK; відсутній → legacy-батчі)
  MX_CRYP_Init();        // Вмикаємо апаратний модуль AES (використовує aes_key, вже завантажений)
  MX_IWDG_Init();        // [PLAN 2.6] Watchdog: auto-reset ~26 sec after hang

  /* USER CODE BEGIN 2 */

  // 0. Read unique Queen UID from Flash provisioning region
  // [PLAN 2.4] Must be done before any CoAP communication that uses queen_uid
  Read_Queen_UID_From_Flash();

  // 1. Ініціалізація низькорівневого радіо.
  // [FW.46 Шлях A] Events-таблиця (file-scope static — Semtech-драйвер тримає
  // вказівник, а ARCH.34-reinit ре-біндить її після LoRaWAN-детуру):
  // Королева ЖИВЕ з OnRxDone — з NULL реальний драйвер не стрельнув би жодного
  // кадру, і весь RX-конвеєр (CIFO → CoAP) лишився б глухим. Решта полів NULL.
  radio_events.RxDone = OnRxDone;
  Radio.Init(&radio_events);
  Radio.SetChannel(LORA_PHY_FREQ_HZ); // 868.2 МГц (EU ISM, raw-LoRa P2P — lora_phy.h)

  // [FW.61] Базлайн модуляції — і тут він дорожчий, ніж у Солдата.
  // `SubgRf.RxContinuous` виставляє ВИКЛЮЧНО `RadioSetRxConfig`, а `RadioInit`
  // кладе його у `false`. Без цього виклику `Radio.Rx(LORA_RX_INFINITE)` нижче
  // програмував би RX-SINGLE, тобто always-on listener із 03_02 §1 — основа
  // Проблеми Рандеву — жив би лише в каноні. Дім номіналів — 03_05 §2.1.
  Queen_Apply_Lora_Baseline();

  // 2. Ініціалізація Кешу нулями
  memset(forest_cache, 0, sizeof(forest_cache));
  // [СИНХРОНІЗОВАНО з Rails]: Ініціалізація кільцевого буфера дедуплікації команд
  memset(cmd_dedup_ring, 0, sizeof(cmd_dedup_ring));

#if ARCH35_RING_ENABLED
  // [ARCH.35] Mount overflow-ring'а: mount-scan відновлює head/tail/count
  // з in-band заголовків секторів (жодних RTC-покажчиків — переживає і
  // VBAT-loss). Відмова → tier вимкнений, CIFO живе як раніше (деградація,
  // не смерть); стан несе біт QATT_HFLAG_RING у health-блоці QATT-v2.
  queen_ring_mounted = FlashRing_Mount(&queen_ring, &queen_ring_ops, NULL,
                                       FLASH_RING_W25Q32_SECTORS);
#endif

#if ARCH34_HELIUM_ENABLED
  // [ARCH.34] KV під DevNonce ДО першого SOS-епізоду. Невдача (обидві
  // сторінки биті) → adapter лишається без NVM і чесно деградує: перший
  // join пройде, повторний після ребуту Helium може відкинути.
  if (FlashKv_Mount(&queen_kv, &queen_kv_ops, NULL, FLASH_KV_PAGE_DWS)) {
      Helium_Mac_Bind_Nvm(&queen_kv);
  }
#endif

  // 3. Ініціалізація модему SIM7070G
  // [FW.3] Response-driven: кожна команда чекає фінал (OK/ERROR), а не сліпий
  // delay. Провал не фатальний — модем міг ще прокидатись. ⚠️ Але flush повторює
  // лише CoAP-розмову (DNS/PUT), не ці команди: несучу з них (CNMP=38, HW.31)
  // flush перевіряє сам, решта лишається з тим, що модем зберіг.
  // Послідовність, підстава кожної команди й звірка з мануалом V1.03 — sim7070_init.h
  // (таблиця одна для прошивки й host-тесту). Вердикт тримаємо рівно з одного кроку —
  // «лише LTE» (HW.31): не підтверджено → ворота flush'у повторять і до OK не передадуть.
  // [HW.41] Далі — активація PDP (AT+CNACT=1,1, V1.03 §7.2.1) лише за підтвердженого
  // «лише LTE»; її провал лишає підозру, і перший flush переактивує PDP до першої
  // RF-команди (контекст NO_SAVE). Живий транскрипт — bench/RUNBOOK.md 5.1.
  Sim7070_Init_Run(Queen_Init_Transact, NULL, &lte_only_ok, &g_pdp_suspect);

  // [FW.61] Журнал робочого циклу — порожній від boot (стеля ребута — tx_duty.h).
  Tx_Duty_Init(&g_tx_duty);

  // 4. Відкриваємо вуха: Королева переходить у режим безперервного слухання
  Radio.Rx(LORA_RX_INFINITE);

  /* USER CODE END 2 */

  uint32_t last_flush_time = HAL_GetTick();
  uint32_t last_beacon_time = HAL_GetTick();  // [FW.20-Q2] позначка для періодичного маяка

  // [ARCH.34] SOS-годинники: uplink «щойно був ok» (відлік порога тиші від boot —
  // Королева, що ні разу не доповілась, теж має право кричати), а от штучної
  // паузи ретрансміту на старті нема (wrap-safe віднімання дає рівно поріг).
  g_last_uplink_ok_tick  = HAL_GetTick();
  g_last_helium_sos_tick = HAL_GetTick() - HELIUM_SOS_REPEAT_MIN * 60000u;

  // [FIX: Thundering Herd] Джиттер для десинхронізації скидання кешу.
  // Після одночасного перезавантаження (blackout) кожна Королева отримує
  // випадкове зміщення (0 — FLUSH_JITTER_MAX_MS), розмазуючи трафік по часу.
  uint32_t current_jitter = 0;
  {
      uint32_t rng_val = 0;
      hrng.Instance = RNG;
      if (HAL_RNG_Init(&hrng) == HAL_OK) {
          if (HAL_RNG_GenerateRandomNumber(&hrng, &rng_val) != HAL_OK) {
              // [PLAN 2.7] Improved fallback: XOR tick with UID hash for less predictable jitter
              uint32_t uid_hash = djb2_hash(queen_uid, strlen(queen_uid));
              rng_val = HAL_GetTick() ^ uid_hash ^ RNG_FALLBACK_XOR_MASK;
          }
          HAL_RNG_DeInit(&hrng);
      } else {
          uint32_t uid_hash = djb2_hash(queen_uid, strlen(queen_uid));
          rng_val = HAL_GetTick() ^ uid_hash ^ RNG_FALLBACK_XOR_MASK;
      }
      current_jitter = rng_val % (FLUSH_JITTER_MAX_MS + 1);
  }

  /* Infinite loop */
  /* USER CODE BEGIN WHILE */
  while (1)
  {
    // [PLAN 2.6] Kick the watchdog — prevents auto-reset during normal operation.
    // If firmware hangs (e.g., SIM7070G AT blocking), IWDG expires after ~26 sec → NVIC_SystemReset.
    HAL_IWDG_Refresh(&hiwdg);

    // =========================================================================
    // ФАЗА ОЧІКУВАННЯ ТА ОБРОБКИ РАДІОЕФІРУ
    // =========================================================================
    // [FW.3] Дренуємо весь ринг за одну ітерацію main loop'а: кожен пакет,
    // що накопичився від попереднього циклу (включно з тими, що прилетіли
    // під час CoAP-flush'у), отримає свій декрипт + CIFO-вставку + (за
    // потреби) reflex OTA-постріл. Якщо ринг порожній — while-петля
    // мовчки пропускається.
    {
        uint8_t  rx_payload[LORA_RX_SLOT_PAYLOAD_MAX];
        uint8_t  rx_len  = 0;
        int8_t   rx_rssi = 0;
        int8_t   rx_snr  = 0;

        while (LoRa_Rx_Ring_Pop(rx_payload, &rx_len, &rx_rssi, &rx_snr))
        {
            // [FW.61] Пакет рингу коштує до двох повних кадрів ефіру (CMD +
            // OTA ≈ 2 × 175 мс), а ринг — до 16 пакетів: без годування пса на
            // кожному знятому пакеті дренаж один міг би з'їсти вікно IWDG
            // (~26 с). Завислий Send/CRYP пса не погодує — зависання видно й далі.
            HAL_IWDG_Refresh(&hiwdg);
            current_rssi = rx_rssi;  // зберігаємо для downstream-кешу та логів
            current_snr  = rx_snr;   // [E.8] SNR-tiebreaker у CIFO

#if FW2_CCM_ENABLED
            // [FW.2] air-CCM-телеметрія — СЛІПИЙ КУР'ЄР: жодного декрипту
            // (per-DID ключі живуть лише на Rails — 03_05 §3.1), демукс за
            // cleartext DID з AAD, у CIFO лягає опаковий air-хвіст як є.
            // MIC верифікує process_ccm_chunk; DID=0 = спуф (зарезервований, ARCH.54) — дроп
            // ще тут (rx_route.h; бекенд теж дропнув би, але батч-місце шкода).
            if (Queen_Rx_Classify(rx_len) == QUEEN_RX_CCM_AIR) {
                uint32_t ccm_did = Queen_Ccm_Frame_Did(rx_payload);
                if (ccm_did == 0u) {
                    if (ccm_spoof_drops < 0xFFFFu) ccm_spoof_drops++;
                } else {
                    // Рефлекс і тут: до 2026-09-29 `continue` нижче обходив його,
                    // і в CCM-ері Солдат після своєї телеметрії не чув ні
                    // команди, ні OTA-чанка (Queen_Reflex_Shots).
                    Queen_Reflex_Shots(ccm_did, 1u);   // star-only: кадр завжди з перших рук
                    Process_And_Cache_Data(ccm_did, &rx_payload[4],
                                           rx_rssi, rx_snr, EDGE_FMT_CCM_AIR);
                }
                Radio.Rx(LORA_RX_INFINITE);
                continue;
            }
#endif

            // 1. РОЗШИФРОВУЄМО ПАКЕТ
            // 4 слова × 32 біти = 16 байт = один AES-128-ECB блок (post-ARCH.42 LoRa).
            HAL_CRYP_Decrypt(&hcryp, (uint32_t*)rx_payload, 4, (uint32_t*)decrypted_payload, 1000);

        // =========================================================================
        // ОБРОБКА ДАНИХ (КЕШУВАННЯ)
        // =========================================================================
        // [FW.27-B] Magic Re-Request — зойк Солдата у бік Королеви:
        // ловимо маркер ПЕРЕД CIFO та CoAP. Це не телеметрія, не пам'ять рою —
        // це службовий крик, який не повинен потрапити у річний літопис.
        if (decrypted_payload[0] == OTA_REQ_MARKER) {
            // [FW.68] Лише ЗАПИС боргу: після зойку Солдат засинає, тож відповідь одразу
            // летіла б у сон, а вухо бере один пакет за пробудження (ADR FW.52). Борг
            // віддає Queen_Reflex_Shots по блоку на кожен наступний почутий кадр цього
            // DID. Дедупу немає: повторний запис — не дія, темп тримають каденс зойку
            // й лімітер ефіру. Тіло — лише з того самого буфера: вікно живе, або
            // SHA-256 збігся з персистованим при прийомі (FW.52); печатка — лише коли
            // трейлер тримається цілком (до світанку наступної кампанії).
            uint16_t body_total = (uint16_t)((pending_ota_size + 10u) / 11u);
            uint8_t  same_buffer = Ota_Rr_Body_Buffer_Same(&queen_ota_sha_ops, NULL,
                                                           pending_ota_bytecode,
                                                           pending_ota_size, ota_is_active);
            // Трейлер, який Королева тримає, несе total своєї кампанії в кожному блоці.
            uint16_t seal_total_held = (seal_segments_received == OTA_SEAL_ALL_RECEIVED)
                ? (uint16_t)(((uint16_t)pending_ota_seal_chunks[0][3] << 8) | pending_ota_seal_chunks[0][4])
                : 0u;
            if (Ota_Rr_Admissible((const uint8_t*)decrypted_payload, body_total, same_buffer,
                                  seal_total_held)) {
                (void)Ota_Rr_Record(&g_ota_rr, (const uint8_t*)decrypted_payload);
            }
            // Цей пакет не лягає у CIFO/CoAP — він не належить літопису рою.
            // Re-arm RX і переходимо до наступного голосу у рингу.
            Radio.Rx(LORA_RX_INFINITE);
            continue;
        }

        // [ARCH.41-C] Зойк «Королево, час!» — hello cold-boot Солдата
        // (grace-вікно) чи сторожовий пес дрейфу. Не телеметрія — у літопис
        // не лягає. Відповідь: перемотка last_beacon_time → маяк стрельне на
        // цьому ж обороті циклу (≈ 165 мс ефіру). Дедуп не потрібен: перемотка
        // ідемпотентна, маяк і так максимум один на оборот; без власного часу
        // (queen_unix_ts==0) Broadcast_Time_Beacon сам змовчить.
        if (decrypted_payload[0] == SYNC_REQ_MARKER &&
            decrypted_payload[10] == SYNC_REQ_MAGIC_BYTE) {
            last_beacon_time = HAL_GetTick() - TIME_BEACON_INTERVAL_MS - 1u;
            Radio.Rx(LORA_RX_INFINITE);
            continue;
        }

        // Рефлекс услід за почутим кадром — єдине чуте вікно Солдата. Не на зойк 0x55
        // (Солдат після нього спить; борг віддасть його НАСТУПНИЙ кадр) і не на hello
        // 0x56 (вухо мусить почути перемотаний маяк, а не OTA-чанк). DID — перші 4
        // байти, як у телеметрії; 0x57 несе там маркер, тож адресний постріл за ним не
        // влучає (хіба випадком ~2⁻²⁴ — і тоді кадр згорить на Солдаті як чужий).
        // Кадр, ретрансльований сусідом (TTL < TTL автора), до вуха автора не веде:
        // адресні постріли — команда й борг — лише на кадр із перших рук (⚖️ FW.68).
        Queen_Reflex_Shots(((uint32_t)decrypted_payload[0] << 24) |
                           ((uint32_t)decrypted_payload[1] << 16) |
                           ((uint32_t)decrypted_payload[2] << 8)  |
                           (uint32_t)decrypted_payload[3],
                           (uint8_t)(Ttl_Byte_Ttl(decrypted_payload[11]) == TTL_BYTE_ORIGIN));

        // [SEC.21 L1] Device-event 0x57 (canary-слід тощо): не телеметрія — у
        // літопис (CIFO) не лягає, stride священний. Королева ВЖЕ декриптувала
        // кадр (щоб упізнати маркер) → витягуємо CLEARTEXT-поля у ring; при
        // flush конверт підписується EDSK (тег QEVT1) → Rails верифікує
        // gateway-origin, LoRa-ключа не торкається. ⚠️ Класифікація за
        // marker+magic на decrypted[0]/[10] — той самий наявний клас DID-
        // колізії, що 0x55/0x56 (StatusByte 0x45 × DID-старший 0x57 = 1/256);
        // wire-rev3-адресація зніме її разом з рештою control-опкодів.
        if (Device_Event_Is(decrypted_payload)) {
            uint32_t evt_did = ((uint32_t)decrypted_payload[1] << 24) |
                               ((uint32_t)decrypted_payload[2] << 16) |
                               ((uint32_t)decrypted_payload[3] << 8)  |
                               (uint32_t)decrypted_payload[4];
            uint16_t evt_seq = ((uint16_t)decrypted_payload[12] << 8) |
                               decrypted_payload[13];
            if (queen_evt_count == QUEEN_EVT_RING_SLOTS) {
                memmove(queen_evt_ring[0], queen_evt_ring[1],
                        (QUEEN_EVT_RING_SLOTS - 1u) * DEVENV_RECORD_LEN);
                queen_evt_count--;
            }
            Devenv_Write_Record(queen_evt_ring[queen_evt_count], evt_did,
                                decrypted_payload[5], evt_seq);
            queen_evt_count++;
            Radio.Rx(LORA_RX_INFINITE);
            continue;
        }

        // Витягуємо унікальний ID Солдата (перші 4 байти - DID)
        uint32_t sender_id = ((uint32_t)decrypted_payload[0] << 24) |
                             ((uint32_t)decrypted_payload[1] << 16) |
                             ((uint32_t)decrypted_payload[2] << 8)  |
                             (uint32_t)decrypted_payload[3];

#if FW2_CCM_ENABLED
        // [FW.2] Змішана ера (atomic-cutover): 16B-телеметрія ще-не-прошитого
        // Солдата НЕ сміє лягти у 31B-батч — Rails тримає ОДИН stride на весь
        // батч (process_ccm_chunk), один чужий запис = каскадна корупція
        // вирівнювання решти. Control-frames (0x55/0x56) перехоплені вище;
        // сюди долітає лише legacy-телеметрія → дроп зі слідом.
        (void)sender_id;
        if (ccm_legacy_telemetry_drops < 0xFFFFu) ccm_legacy_telemetry_drops++;
#else
        // Замість миттєвої відправки, складаємо в CIFO-кеш
        Process_And_Cache_Data(sender_id, decrypted_payload, current_rssi, current_snr,
                               EDGE_FMT_ECB16);
#endif

        // Re-arm RX перед забором наступного голосу з рингу
        Radio.Rx(LORA_RX_INFINITE);
        }  // while (LoRa_Rx_Ring_Pop ...)
    }      // drain block (rx_payload/rx_rssi scope)

    // =========================================================================
    // СКИДАННЯ КЕШУ НА СЕРВЕР (GCCS Batching -> UDP/CoAP)
    // =========================================================================
    // Відправляємо пакет даних, якщо кеш заповнений майже повністю (залишилось 5 вільних слотів)
    // АБО пройшло достатньо часу (FLUSH_INTERVAL_MS + джиттер для десинхронізації).
    //
    // [ARCH.54 Шар 1] DID=0-інжект ВБИТО: пульс Королеви живе у підписаному
    // header'і QATT-v2 конверта (Flush нижче), не фальшивим деревом у батчі —
    // стара милиця їла CIFO-слот, ламала CCM-stride, а бекенд читав її поля
    // Солдатськими окулярами (uptime→voltage, cache→CSQ). Порожній кеш при
    // таймерному тику = empty-flush heartbeat (лише для QATT-Королеви:
    // legacy-конверт без підпису не несе health — пульс без цінності).
    Uptime_Minutes_Tick();
    if (cache_count >= (CACHE_MAX_ENTRIES - FLUSH_HEADROOM) || (HAL_GetTick() - last_flush_time > FLUSH_INTERVAL_MS + current_jitter)) {
        if (cache_count > 0 || ed25519_ready) {
            Flush_Cache_To_Rails();
            last_flush_time = HAL_GetTick(); // Оновлюємо таймер

            // [FIX: Thundering Herd] Перегенеровуємо джиттер після кожного flush,
            // щоб навіть при однаковому стартовому зміщенні
            // наступні цикли не синхронізувались.
            {
                uint32_t rng_val = 0;
                hrng.Instance = RNG;
                if (HAL_RNG_Init(&hrng) == HAL_OK) {
                    if (HAL_RNG_GenerateRandomNumber(&hrng, &rng_val) != HAL_OK) {
                        // [PLAN 2.7] Improved fallback with UID hash
                        uint32_t uid_hash = djb2_hash(queen_uid, strlen(queen_uid));
                        rng_val = HAL_GetTick() ^ uid_hash ^ RNG_FALLBACK_XOR_MASK;
                    }
                    HAL_RNG_DeInit(&hrng);
                } else {
                    uint32_t uid_hash = djb2_hash(queen_uid, strlen(queen_uid));
                    rng_val = HAL_GetTick() ^ uid_hash ^ RNG_FALLBACK_XOR_MASK;
                }
                current_jitter = rng_val % (FLUSH_JITTER_MAX_MS + 1);
            }
        }
    }

    // =========================================================================
    // [ARCH.34 L3] HELIUM SOS: усі власні uplink'и мертві + буфер тисне →
    // один 12Б-крик про СЕБЕ через чужі hotspot'и (НЕ телеметрія кластера).
    // =========================================================================
    // Q2Q backhaul у прошивці ще не існує (ARCH.10 🟡) — умова канону
    // «сусіди недоступні» істинна порожньо. [transitional] fill-джерело =
    // дедуплікований CIFO (стеля: кластер < 25 Солдатів не набере 50% —
    // чесний fill дасть ARCH.35-ринг, він append-only; → 00_07 ARCH.34).
    {
        uint32_t now_tick = HAL_GetTick();
        uint8_t  fill_pct = (uint8_t)(((uint32_t)cache_count * 100u) / CACHE_MAX_ENTRIES);
        if (Helium_Sos_Should_Fire((uint32_t)(now_tick - g_last_uplink_ok_tick) / 60000u,
                                   (uint32_t)(now_tick - g_last_helium_sos_tick) / 60000u,
                                   fill_pct, /*q2q_unavailable=*/1)) {
            uint32_t did = Helium_Did_From_Uid(queen_uid);
            if (did != 0u) { // UNPROV-сміття не кричить: бекенд дропне cross-check'ом
                uint8_t sos[HELIUM_SOS_WIRE_LEN];
                // vcap_mv=0 — чесне «не виміряно»: власного ADC-каналу батареї
                // Королева ще не має (board-freeze); flags=0 (rsv).
                Helium_Sos_Pack(sos, did, 0u, Helium_Sos_Error_Code(fill_pct),
                                g_uptime_minutes, 0u);
                // Відмова лімітера смуги — не пауза SOS: крик повториться,
                // щойно ковзне вікно звільнить ефір.
                // cppcheck-suppress knownConditionTrueFalse // при ARCH34=0 завжди 1; при 1 лімітер може відмовити
                if (queen_helium_lorawan_uplink(sos)) {
                    g_last_helium_sos_tick = HAL_GetTick();
                }
            }
        }
    }

    // =========================================================================
    // [FW.20-Q2] ПЕРІОДИЧНА ТРАНСЛЯЦІЯ МАЯКА СИНХРОНІЗАЦІЇ ЧАСУ
    // =========================================================================
    // Кожні TIME_BEACON_INTERVAL_MS (≈15 хв) Королева транслює UTC-секунди
    // через LoRa, щоб Солдати могли коригувати дрейф RTC між cold-boot'ами.
    // Маяк придушено перед першим CoAP-роздтрипом (queen_unix_ts == 0), щоб
    // не навчати рій хибній епосі. Витрати: ≈ 165 мс ефірного часу раз на 15 хв.
    if ((HAL_GetTick() - last_beacon_time) > TIME_BEACON_INTERVAL_MS) {
        // [FW.61] Такт позначаємо, лише коли маяк сказано (чи казати нічого):
        // відкладений лімітером маяк стрельне на першому обороті з вільним ефіром,
        // а не через 15 хв.
        if (Broadcast_Time_Beacon()) {
            last_beacon_time = HAL_GetTick();
        }

        // Re-arm RX після TX маяка, щоб не оглушити себе для Солдатів
        Radio.Rx(LORA_RX_INFINITE);
    }

    /* USER CODE END WHILE */

    /* USER CODE BEGIN 3 */
  }
  /* USER CODE END 3 */
}

/* USER CODE BEGIN 4 */

// =========================================================================
// АПАРАТНИЙ РЕФЛЕКС РАДІО (Вуха Королеви)
// =========================================================================
// [FW.3] OnRxDone більше не пише в єдиний "пащу-буфер" з прапорцем —
// він кладе кожен голос у FIFO-ринг. Якщо рій кричить швидше, ніж main
// loop встигає обертати CIFO-кеш + CoAP-канал, переповнення фіксується
// у лічильник (lora_rx_drops), а не мовчазним перезаписом. Так жоден
// emergency-сигнал не зникає в кенозисі CoAP-flush'у.
// payload не-const: сигнатуру диктує callback-контракт радіо
// (Semtech RadioEvents_t.RxDone, uint8_t*) — const зламав би тип реєстрації.
// cppcheck-suppress constParameterCallback
void OnRxDone(uint8_t *payload, uint16_t size, int16_t rssi, int8_t snr)
{
    // [E.8] SNR більше не відкидається — він плюметься у ринг і використовується
    // як tiebreaker у CIFO eviction (Process_And_Cache_Data) коли два non-critical
    // записи мають однаковий RSSI. Нижчий SNR = шумніший канал = preferred to evict.

    // [FW.2] Легальні розміри ефіру: 16B (ECB-світ) та — лише у CCM-ері —
    // air-кадр (wire-rev2.1 телеметрія). Решта гине ще тут: ані ECB-декрипту
    // сміття, ані слоту рингу для чужого формату (rx_route.h — та сама
    // класифікація, що у main-loop; ISR тримає лише size-гейт).
#if FW2_CCM_ENABLED
    if (size != 16 && size != FW2_CCM_AIR_PACKET_LEN) return;
#else
    // Очікуємо рівно 16 байт (повний зашифрований AES блок; post-ARCH.42 LoRa AES-128)
    if (size != 16) return;
#endif

    // [FIX: RSSI Truncation] SX1262 може повернути RSSI < -128.
    // Clamp до int8_t діапазону перед приведенням, щоб запобігти
    // overflow (наприклад, -130 → 126, що б отруїло CIFO eviction).
    if (rssi < -128) rssi = -128;
    if (rssi > 127)  rssi = 127;

    LoRa_Rx_Ring_Push(payload, (uint8_t)size, (int8_t)rssi, snr);
}

// =========================================================================
// ЛОГІКА КЕШУ (Дедуплікація та CIFO) — ядро й облік у cifo_cache.h
// =========================================================================
#if ARCH35_RING_ENABLED
// [ARCH.35] Витіснений запис більше не гине мовчки — спіл у ring. Хук
// Cifo_Upsert: отримує жертву ДО її перезапису. Перелитий слот
// (is_active==2) не дублюємо: його flash-копія ще unconsumed і повернеться
// наступним drain'ом — лише знімаємо з inflight-обліку, щоб consume після
// send_success її не списав. Відмова Append = старий лосс-шлях.
static void Cifo_Spill_To_Ring(EdgeCache *victim)
{
    if (!queen_ring_mounted) return;
    if (victim->is_active == 2u) {
        if (ring_inflight > 0u) ring_inflight--;
    } else {
        uint8_t rec[FLASH_RING_RECORD_SIZE];
        Ring_Serialize_Slot(victim, rec);
        (void)FlashRing_Append(&queen_ring, rec);
    }
}
#define CIFO_SPILL_HOOK Cifo_Spill_To_Ring
#else
#define CIFO_SPILL_HOOK NULL
#endif

void Process_And_Cache_Data(uint32_t uid, const uint8_t* payload, int8_t rssi, int8_t snr,
                            uint8_t fmt)
{
    (void)Cifo_Upsert(forest_cache, &cache_count, uid, payload, rssi, snr, fmt, CIFO_SPILL_HOOK);
}

// =========================================================================
// [FIX FW.16 + ARCH.42]: Безпечне відновлення CRYP_KEYSIZE_128B + AES-128-ECB + LoRa aes_key після CBC операцій (CoAP-канал використовує CRYP_KEYSIZE_256B + coap_key).
// Після CBC шифрування/дешифрування ОБОВ'ЯЗКОВО повертаємо ECB для LoRa.
// Якщо HAL_CRYP_Init зависне (hardware defect) — RCC reset + retry.
// Якщо і після RCC reset невдача — NVIC_SystemReset (повний перезапуск MCU),
// бо без робочого AES Королева не може дешифрувати пакети від Солдатів.
// =========================================================================
static void Restore_ECB_Mode(void)
{
    // Post-ARCH.42 (2026-05-23): restore LoRa context — CRYP_KEYSIZE_128B + aes_key (16 bytes).
    // Без цього restore LoRa decrypt буде ламатися (KeySize залишилось 256B + coap_key з CBC сесії).
    hcryp.Init.Algorithm = CRYP_AES_ECB;
    hcryp.Init.KeySize   = CRYP_KEYSIZE_128B;
    hcryp.Init.pKey      = aes_key;
    hcryp.Init.pInitVect = NULL;
    if (HAL_CRYP_Init(&hcryp) != HAL_OK) {
        // [FW.46] RCC-блок криптоядра на WL зветься AES, не CRYP (F4-стиль
        // __HAL_RCC_CRYP_* у WL-HAL не існує — зловив HAL compile-lane).
        __HAL_RCC_AES_FORCE_RESET();
        __HAL_RCC_AES_RELEASE_RESET();
        hcryp.Init.Algorithm = CRYP_AES_ECB;
        hcryp.Init.KeySize   = CRYP_KEYSIZE_128B;
        hcryp.Init.pKey      = aes_key;
        hcryp.Init.pInitVect = NULL;
        if (HAL_CRYP_Init(&hcryp) != HAL_OK) {
            NVIC_SystemReset();
        }
    }
}

// =========================================================================
// [ARCH.34] Повернення вух: PHY назад у raw-LoRa P2P 868.2 МГц після
// LoRaWAN-детуру (hard-rule post-condition — 02_05 §6.1 п.3). Поки Королева
// говорила LoRaWAN на 868.1/.3/.5, панічний preamble Солдата на 868.2 був
// нечутний апаратно — тому повернення вух БЕЗУМОВНЕ і негайне.
// НЕСУЧЕ: Radio.Init(&radio_events) ПЕРШИМ — LoRaMac-епізод перебіндив
// єдиний events-вказівник драйвера на свою таблицю; без re-bind RxDone
// Солдатів летів би у MAC-обробник назавжди (глуха Королева при живому Rx).
// =========================================================================
// [FW.61] Базлайн модуляції Королеви. Несучий тут ОДИН порядок — sync word
// першим (він відновлює регістр після LoRaWAN-детуру); TX-перед-RX є
// конвенцією форми, не вимогою заліза. `rxContinuous = true` робить Королеву
// always-on listener'ом (03_02 §1); потужність — ВЛАСНА стала Королеви
// (+10 дБм: стеля ЕВП НКЕК з її 5-dBi антеною, ⚖️ 2026-09-24), не Солдатова.
// Номінали — 03_05 §2.1 через `lora_phy.h`.
static void Queen_Apply_Lora_Baseline(void)
{
    Lora_Phy_Apply_Sync_Word();
    Lora_Phy_Apply_Tx(LORA_PHY_TX_POWER_DBM_QUEEN, LORA_PHY_PREAMBLE_SYMBOLS);
    Lora_Phy_Apply_Rx(LORA_PHY_RX_CONTINUOUS_QUEEN);
}

static void Radio_Reinit_RawLoRa_868MHz(void)
{
    Radio.Init(&radio_events);
    Radio.SetChannel(LORA_PHY_FREQ_HZ);
    Radio.SetModem(MODEM_LORA);
    // [FW.61] LoRaWAN-детур перепрограмував модуляцію під свій DR — повернути
    // саму лише частоту й модем НЕ досить: SF/BW/CR/преамбула й `rxContinuous`
    // лишились би MAC'овими, тобто вуха формально відкриті, а слухають не той
    // тракт. Це і є сусід гочі «відновлюй базлайн» на рівень вище: доти
    // ВІДНОВЛЮВАТИ БУЛО НІКУДИ, бо базлайн ніхто не ставив.
    Queen_Apply_Lora_Baseline();
    Radio.Rx(LORA_RX_INFINITE);
}

// [ARCH.34] SOS-обв'язка: уся hard-rule дисципліна сліпоти (02_05 §6.1)
// живе тут і компілюється КОЖНОЮ збіркою — за гейтом лише сам MAC-виклик.
// Порядок пунктів канону: (1) пес ситий до сліпої зони → (2) MAC-сесія з
// дедлайном → (3) вуха назад → (5) AES-контекст назад → (4) вирок бюджету.
// Детур ділить із P2P ОДИН бюджет 1 % смуги (tx_duty.h): стелю ефіру епізоду
// питаємо до сліпоти й списуємо після — навіть коли епізод здався, бо
// JoinRequest міг полетіти. Клас BULK: резерв маяка лишається маякові.
// 0 — лімітер відмовив, і епізоду не було.
static int queen_helium_lorawan_uplink(const uint8_t sos_frame[HELIUM_SOS_WIRE_LEN])
{
#if ARCH34_HELIUM_ENABLED
    const uint32_t episode_air = Helium_Mac_Episode_Air_Max_Ms();
    if (!Tx_Duty_Allows(&g_tx_duty, HAL_GetTick(), episode_air, TX_DUTY_BULK)) {
        return 0;
    }
#endif

    HAL_IWDG_Refresh(&hiwdg);
    uint32_t session_start = HAL_GetTick();

#if ARCH34_HELIUM_ENABLED
    // OTAA join + один unconfirmed uplink 12 Б; канальний hop і FCntUp —
    // усередині LoRaMac-node, дедлайн ріже сесію ДО стелі бюджету.
    (void)Helium_Mac_SendSos(sos_frame, HELIUM_BLIND_WINDOW_MAX_MS);
    Tx_Duty_Charge(&g_tx_duty, HAL_GetTick(), episode_air);
#else
    (void)sos_frame; // гейт вимкнено — сесії нема, ефіру й сліпоти теж
#endif

    Radio_Reinit_RawLoRa_868MHz();
    // LoRaWAN-крипто живе у soft-SE стека, та hcryp не вгадуємо — Restore
    // ідемпотентний і дешевий проти ціни глухого AES (02_05 §6.1 п.5).
    Restore_ECB_Mode();

    // Вклались у бюджет — годуємо пса. Перевищили — свідомо НЕ годуємо:
    // IWDG докусає (~26.6 с) і поверне Королеву цілою (ALARP, канон п.4).
    if (Helium_Blind_Budget_Ok(session_start, HAL_GetTick())) {
        HAL_IWDG_Refresh(&hiwdg);
    }
    return 1;
}

// [FW.3] UART-клей під чистий AT-двигун (at_engine.h). Еволюція у три кроки:
// (1) стара схема читала 128 байт «до упору» — кожен обмін коштував увесь
// timeout; (2) побайтовий HAL_UART_Receive — early-exit, але глухота поза
// викликом (ORE губив запізнілі URC); (3) тепер — circular-DMA кільце
// (uart_rx_ring.h, host-тестоване): залізо пише завжди, ми лише знімаємо.
// Владар дедлайну — UartAtIo; протокол — pure-хедери (test_at_engine.c).
typedef struct { uint32_t deadline_tick; } UartAtIo;

// [FW.3] Ініціалізація вуха: DMA1_Channel1 ← DMAMUX(USART1_RX), circular,
// побайтово. При HAL-вендорингу (CubeMX) NVIC/handler переїдуть у *_it.c.
static void MX_USART1_RX_DMA_Init(void)
{
    __HAL_RCC_DMAMUX1_CLK_ENABLE();
    __HAL_RCC_DMA1_CLK_ENABLE();

    hdma_usart1_rx.Instance                 = DMA1_Channel1;
    hdma_usart1_rx.Init.Request             = DMA_REQUEST_USART1_RX;
    hdma_usart1_rx.Init.Direction           = DMA_PERIPH_TO_MEMORY;
    hdma_usart1_rx.Init.PeriphInc           = DMA_PINC_DISABLE;
    hdma_usart1_rx.Init.MemInc              = DMA_MINC_ENABLE;
    hdma_usart1_rx.Init.PeriphDataAlignment = DMA_PDATAALIGN_BYTE;
    hdma_usart1_rx.Init.MemDataAlignment    = DMA_MDATAALIGN_BYTE;
    hdma_usart1_rx.Init.Mode                = DMA_CIRCULAR;
    hdma_usart1_rx.Init.Priority            = DMA_PRIORITY_LOW;
    if (HAL_DMA_Init(&hdma_usart1_rx) != HAL_OK) Error_Handler();
    __HAL_LINKDMA(&huart1, hdmarx, hdma_usart1_rx);

    HAL_NVIC_SetPriority(DMA1_Channel1_IRQn, 1, 0);
    HAL_NVIC_EnableIRQ(DMA1_Channel1_IRQn);

    Uart_Ring_Init(&uart_rx_ring, uart_rx_buf, (uint16_t)UART_RX_RING_SIZE);
    uart_rx_wraps = 0u;
    if (HAL_UART_Receive_DMA(&huart1, uart_rx_buf, (uint16_t)UART_RX_RING_SIZE) != HAL_OK)
        Error_Handler();
}

// Повний оберт кільця (TC). Half-transfer не потрібен — позицію пера дає NDTR.
// cppcheck-suppress constParameterPointer // сигнатура weak-override фіксована HAL'ом
void HAL_UART_RxCpltCallback(UART_HandleTypeDef *huart)
{
    if (huart == &huart1) uart_rx_wraps++;
}

void DMA1_Channel1_IRQHandler(void)
{
    HAL_DMA_IRQHandler(&hdma_usart1_rx);
}

// Консистентний знімок продюсера: wraps двічі довкола NDTR — TC між
// читаннями неможливо не помітити. Залишкову IRQ-латентність гасить
// монотонний clamp усередині Uart_Ring_Advance (див. uart_rx_ring.h).
static uint32_t Uart_Ring_Sync(void)
{
    uint32_t w1, w2;
    uint16_t nd;
    do {
        w1 = uart_rx_wraps;
        nd = (uint16_t)__HAL_DMA_GET_COUNTER(&hdma_usart1_rx);
        w2 = uart_rx_wraps;
    } while (w1 != w2);
    return Uart_Ring_Advance(&uart_rx_ring, w2, nd);
}

// [FW.3] Свіжий старт розмови: викинути хвости ПОПЕРЕДНІХ обмінів (пізній
// "OK" від таймаутнутого DEL годину тому НЕ сміє підтвердити нову команду).
// Всередині розмови НЕ викликати — запізнілий +CCOAPNMI з валідним MID =
// легітимна доставка, її якраз і ловимо.
static void Uart_Rx_Drain_Stale(void)
{
    uint8_t b;
    (void)Uart_Ring_Sync();
    while (Uart_Ring_Pop(&uart_rx_ring, &b)) { /* зів'яле листя */ }
}

// cppcheck-suppress constParameterCallback // сигнатура AtByteSource спільна: host-модем мутує свій io
static int Uart_At_Source(void *io, uint8_t *b)
{
    const UartAtIo *u = (const UartAtIo *)io;
    uint32_t silence_deadline = HAL_GetTick() + AT_INTERBYTE_TIMEOUT_MS;
    for (;;) {
        if ((int32_t)(HAL_GetTick() - u->deadline_tick) >= 0) return 0;
        (void)Uart_Ring_Sync();
        if (Uart_Ring_Pop(&uart_rx_ring, b)) return 1;
        // міжбайтова тиша = «модем дослухав» (семантика старого читання)
        if ((int32_t)(HAL_GetTick() - silence_deadline) >= 0) return 0;
    }
}

static int Uart_At_Sink(void *io, const uint8_t *bytes, uint16_t n)
{
    (void)io;
    return HAL_UART_Transmit(&huart1, (uint8_t *)bytes, n, 1000) == HAL_OK;
}

// Команда → фінал (OK/ERROR/+CME) у межах бюджету. URC дорогою ігноруються —
// для URC-розмов є Sim7070_Resolve_Host / Sim7070_Coap_Put.
static AtTxResult SIM7070_Transact(const char* command, uint32_t budget_ms)
{
    UartAtIo io = { HAL_GetTick() + budget_ms };
    At_Engine_Reset(&at_engine_state);
    Uart_Rx_Drain_Stale(); // init-шлях: відповідь мусить належати ЦІЙ команді
    if (HAL_UART_Transmit(&huart1, (uint8_t*)command, strlen(command), 1000) != HAL_OK) {
        return AT_TX_TIMEOUT;
    }
    AtTransact t;
    At_Transact_Init(&t, NULL);
    return At_Transact_Run(&at_engine_state, &t, Uart_At_Source, &io);
}

// =========================================================================
// ПАКЕТНЕ ВІДПРАВЛЕННЯ ЧЕРЕЗ CoAP (Бінарний масив поверх UDP)
// =========================================================================
void Flush_Cache_To_Rails(void)
{
    uint16_t offset = 0;
    uint8_t  packed_count = 0;   // [FW.51] скільки слотів увійшло в цей батч

    // Пакуємо весь кеш у щільний бінарний масив (21 байт на запис).
    // [FW.51] Слоти тут НЕ звільняємо — лише рахуємо; кеш чистимо аж після
    // підтвердженого send (наприкінці). Інакше провал CoAP (LTE-діра, retry
    // вичерпано) мовчки знищив би вже-зібрану телеметрію лісу: слоти вільні,
    // а дані ще нікуди не дійшли.
    for(int i = 0; i < CACHE_MAX_ENTRIES; i++) {
        if(forest_cache[i].is_active) {
#if FW2_CCM_ENABLED
            // [FW.2] CCM-ера: батч ОДНОРІДНИЙ 31B (Rails тримає один stride
            // на весь буфер — process_ccm_chunk). Не-CCM слот тут неможливий
            // за конструкцією (health skip, legacy-телеметрія дропнута до
            // кешу); defensive-гілка звільняє слот замість вічного клину:
            // такий запис не буде відправлений НІКОЛИ, а лишений active він
            // збив би FW.51-очистку (клірились би чужі слоти замість нього).
            if (forest_cache[i].fmt != EDGE_FMT_CCM_AIR) {
                forest_cache[i].is_active = 0;
                cache_count--;
                continue;
            }
            if ((size_t)(offset + QUEEN_CCM_RECORD_LEN) > sizeof(binary_batch_buffer)) break;
            // Запис air+1 (rev2.1 = 31B): DID ‖ |RSSI| ‖ опаковий air-хвіст
            // (rx_route.h — той самий білдер, що host-тести звіряють golden'ом).
            Queen_Ccm_Build_Record_From_Cache(forest_cache[i].uid,
                                              forest_cache[i].payload,
                                              forest_cache[i].rssi,
                                              &binary_batch_buffer[offset]);
            offset += QUEEN_CCM_RECORD_LEN;
            packed_count++;  // [FW.51] слот лишається активним до успіху send
#else
            if ((size_t)(offset + 21) > sizeof(binary_batch_buffer)) break;
            // Копіюємо 4 байти DID (великоендіанний формат мережі)
            binary_batch_buffer[offset++] = (uint8_t)(forest_cache[i].uid >> 24);
            binary_batch_buffer[offset++] = (uint8_t)(forest_cache[i].uid >> 16);
            binary_batch_buffer[offset++] = (uint8_t)(forest_cache[i].uid >> 8);
            binary_batch_buffer[offset++] = (uint8_t)(forest_cache[i].uid & 0xFF);

            // Копіюємо 1 байт RSSI. Інвертуємо знак (наприклад, -85 дБм стає 85).
            // [FIX: AUDIT] Використовуємо (int16_t) приведення для запобігання UB
            // при rssi == -128 (abs(-128) не вміщується в int8_t).
            binary_batch_buffer[offset++] = (uint8_t)(-(int16_t)forest_cache[i].rssi);

            // Копіюємо 16 байтів розшифрованого фізичного Payload'у
            memcpy(&binary_batch_buffer[offset], forest_cache[i].payload, 16);
            offset += 16;

            packed_count++;  // [FW.51] слот лишається активним до успіху send
#endif
        }
    }

    // [ARCH.54 Шар 1] Порожній батч = empty-flush heartbeat: підписаний
    // конверт без записів (ct=0) несе пульс за тихої години. Легальний
    // ЛИШЕ для QATT-Королеви — legacy-[IV][0×ct] не несе нічого, крім
    // спалених DC (викликач гейтить на ed25519_ready; це друга лінія).
    if (offset == 0 && !ed25519_ready) return;

    // =========================================================================
    // ШИФРУВАННЯ БАТЧА AES-256-CBC
    // Усуває ECB-вразливість: однакові блоки телеметрії більше не дають
    // однаковий шифротекст. Сервер очікує формат: [IV:16][Зашифровані дані: N*16]
    // =========================================================================

    // 1. Вирівнювання до розміру AES-блоку (16 байт) нульовим padding.
    //    Сервер (TelemetryUnpackerService) ігнорує неповні 21-байтні чанки.
    uint16_t padded_size = ((offset + 15) / 16) * 16;
    if (padded_size > sizeof(binary_batch_buffer)) padded_size = sizeof(binary_batch_buffer);
    memset(binary_batch_buffer + offset, 0, padded_size - offset);

    // 2. Генеруємо криптографічно безпечний IV через апаратний RNG (HRNG).
    //    "Wu-Wei" підхід: ініціалізація RNG безпосередньо перед генерацією IV,
    //    де-ініціалізація одразу після — нульове споживання в режимі сну.
    //    Це запобігає атакам на передбачуваність CBC (CVE-pattern: predictable IV),
    //    зберігаючи мінімальне енергоспоживання для автономної роботи в лісі.
    uint32_t batch_iv[4];

    // [HRNG-IV] Bump the per-boot flush counter so a HRNG-fallback IV (below) is
    // unique across flushes; queen_unix_ts adds cross-reboot uniqueness.
    coap_flush_seq++;

    hrng.Instance = RNG;
    HAL_RNG_Init(&hrng);

    uint8_t hrng_ok = 1U;
    for (uint8_t i = 0U; i < 4U; i++) {
        if (HAL_RNG_GenerateRandomNumber(&hrng, &batch_iv[i]) != HAL_OK) {
            hrng_ok = 0U;
            break;
        }
    }
    if (!hrng_ok) {
        /* [SEC.12] HRNG failed → derive an UNPREDICTABLE fallback IV: HMAC-SHA256
           keyed by the secret CoAP key over device (uid_hash) / reboot
           (queen_unix_ts) / flush (coap_flush_seq) / tick context. Unique AND
           unpredictable (an attacker without the CoAP key cannot guess it) —
           closes the old XOR-mix predictability residual in pure software, no
           AES-engine / SEC.8 restore / bench needed (03_05 §HRNG Fallback).
           Derivation in coap_iv.h (pure → host-tested vs OpenSSL in
           firmware/test/test_encryption.c). */
        coap_fallback_iv((uint8_t *)batch_iv,
                         (const uint8_t *)coap_key, sizeof(coap_key),
                         HAL_GetTick(), djb2_hash(queen_uid, strlen(queen_uid)),
                         queen_unix_ts, coap_flush_seq);
    }

    HAL_RNG_DeInit(&hrng);

    // 3. Перемикаємо CRYP на CoAP context (post-ARCH.42 Variant B):
    //    AES-256-CBC + coap_key[8] + batch_iv. Після CoAP-операції Restore_ECB_Mode()
    //    повертає LoRa context (CRYP_KEYSIZE_128B + aes_key[4] + ECB).
    hcryp.Init.Algorithm = CRYP_AES_CBC;
    hcryp.Init.KeySize   = CRYP_KEYSIZE_256B;   // CoAP AES-256 (без SE constraint)
    hcryp.Init.pKey      = coap_key;            // 8 × uint32_t = 32 bytes (Load_CoAP_Key @boot з FLASH_COAP_KEY_ADDR)
    hcryp.Init.pInitVect = batch_iv;
    HAL_CRYP_Init(&hcryp);

    // 4. Шифруємо батч. Довжина в 32-бітних словах = padded_size / 4.
    //    Буфер [L1 QATT]: [prefix-зона][header 17][IV 16][ct][sig 64] — один
    //    static-конверт (розкладка: common/queen_attest.h, канон 03_05 §2.2).
    //    IV+ct лягають на свої зсуви ОДРАЗУ — legacy і signed шляхи ділять
    //    ті самі байти, різняться лише вікном payload'а.
    // [FIX: AUDIT CRITICAL] static, не стек: ~2.2KB при 64KB RAM і глибокому
    // call chain — переповнення стеку.
    static uint8_t batch_attest_buffer[QATT_BUFFER_SIZE] __attribute__((aligned(4)));
    memcpy(batch_attest_buffer + QATT_IV_OFFSET, batch_iv, QATT_IV_LEN);
    // [ARCH.54] padded_size == 0 (heartbeat) → CBC нема чого жувати; IV
    // лишається у конверті (residue-контракт рахує його завжди).
    if (padded_size > 0) {
        HAL_CRYP_Encrypt(&hcryp, (uint32_t*)binary_batch_buffer, padded_size / 4,
                         (uint32_t*)(batch_attest_buffer + QATT_CT_OFFSET), 2000);
    }

    // [FIX FW.16 → FW.3] CRYP назад у LoRa-ECB ОДРАЗУ після CBC-шифрування:
    // модемна розмова попереду довга, а вікно чужого CRYP-режиму має бути
    // нульовим — інакше наступні HAL_CRYP_Decrypt() LoRa-пакетів жували б CBC.
    Restore_ECB_Mode();

    // [ARCH.54 Шар 1] Свіжий CSQ — раз на flush, ДО побудови header'а:
    // модем уже прокинутий до розмови, одна коротка AT-транзакція.
    // Провал (сплячий модем/тиша) → тримаємо попереднє значення (сентинель
    // 0xFF до першого успіху — бекенд пише NULL, не бреше нулем).
    {
        UartAtIo csq_io = { HAL_GetTick() + AT_INIT_BUDGET_MS };
        Sim7070Io csq_m = { Uart_At_Source, Uart_At_Sink, &csq_io };
        Uart_Rx_Drain_Stale();
        (void)Sim7070_Read_Csq(&csq_m, &at_engine_state, &g_last_csq);
    }

    // [L1 QATT] Голос Королеви: header → право-вирівняний префікс домену+UID →
    // Ed25519 над prefix‖header‖IV‖ct (encrypt-then-sign), підпис лягає хвостом.
    // Бекенд верифікує проти HardwareKey.ed25519_public_key_hex ДО decrypt.
    // Сім'я не прошита (ready==0) чи UID битий → legacy [IV][ct], як завжди.
    // [ARCH.54] Header v2 несе health-блок — пульс підписаний разом з батчем
    // (masking-attack закритий: підробка health = зламаний Ed25519).
    const uint8_t *coap_payload = batch_attest_buffer + QATT_IV_OFFSET;
    uint16_t total_size         = (uint16_t)(QATT_IV_LEN + padded_size);
    if (ed25519_ready) {
        Uptime_Minutes_Tick();
        uint8_t health_flags = 0u;
#if FW2_CCM_ENABLED
        health_flags |= QATT_HFLAG_CCM_ERA;
        // [FW.2 гейт (а)] Wire-видимість cutover-вікна: біти замість
        // SWD-only лічильників — оператор бачить у health, що поруч ще
        // дихають непрошиті Солдати (legacy) або DID=0-спуфи.
        if (ccm_legacy_telemetry_drops > 0u) health_flags |= QATT_HFLAG_LEGACY_DROPS;
        if (ccm_spoof_drops > 0u)            health_flags |= QATT_HFLAG_CCM_SPOOF;
#endif
#if ARCH35_RING_ENABLED
        if (queen_ring_mounted) health_flags |= QATT_HFLAG_RING;
#endif
        // [FW.59] Причина ребута — стала на весь аптайм, тож їде КОЖНИМ
        // конвертом, а не лише першим: перший флеш після перевтілення цілком
        // може не доїхати (CGNAT-діра, DNS, глухий модем), і тоді єдине
        // свідчення «чому» загинуло б разом із ним.
        health_flags |= Qatt_Health_Reset_Bits(g_reset_cause);
        Qatt_Write_Header(batch_attest_buffer + QATT_HDR_OFFSET,
                          Get_Current_Unix_Ts(), coap_flush_seq,
                          g_uptime_minutes,
                          cache_count,
                          (lora_rx_drops > 255u) ? 255u : (uint8_t)lora_rx_drops,
                          g_coap_fail_count,
                          g_last_csq,
                          health_flags);
        uint16_t prefix_len = Qatt_Compose_Prefix(batch_attest_buffer,
                                                  QATT_HDR_OFFSET, queen_uid);
        if (prefix_len != 0u) {
            // Software-Ed25519 на M4 — десятки–сотні мс: годуємо пса ДО підпису.
            HAL_IWDG_Refresh(&hiwdg);
            const uint8_t *msg = batch_attest_buffer + QATT_HDR_OFFSET - prefix_len;
            size_t msg_len = (size_t)prefix_len + QATT_HEADER_LEN
                           + QATT_IV_LEN + padded_size;
            crypto_ed25519_sign(batch_attest_buffer + QATT_CT_OFFSET + padded_size,
                                ed25519_secret, msg, msg_len);
            coap_payload = batch_attest_buffer + QATT_HDR_OFFSET;
            total_size   = (uint16_t)(QATT_HEADER_LEN + QATT_IV_LEN
                                      + padded_size + QATT_SIG_LEN);
        }
    }

    // [FW.56] SIM7070G — UDP-труба, не CoAP-стек: PDU (CON PUT
    // /telemetry/batch/<uid> + батч) будуємо самі, модем шле його hex'ом.
    // Доставка = відповідь сервера 2.xx у +CCOAPNMI з нашим MID — НЕ
    // транспортний OK. Уся розмова — pure-оркестратор sim7070_coap.h,
    // host-тестований на скриптованому модемі.
    // [FW.3] Один drain на РОЗМОВУ (не на retry!): хвости минулих флешів
    // геть, але запізнілий +CCOAPNMI цієї ж розмови (MID той самий між
    // retry) лишається законним підтвердженням доставки.
    Uart_Rx_Drain_Stale();

    // [HW.31] Ворота «лише LTE» — перед першою RF-командою (DNS), а отже й перед
    // PUT, device-event хвостом і poll'ом, що живуть нижче. Режим перечитується
    // (`AT+CNMP?`): 38 → далі; інакше CNMP=38 знову, і до OK — жодної передачі.
    {
        UartAtIo lte_io = { HAL_GetTick() + 2u * AT_INIT_BUDGET_MS };
        Sim7070Io lte_m = { Uart_At_Source, Uart_At_Sink, &lte_io };
        int gate = Sim7070_Ensure_Lte_Only(&lte_m, &at_engine_state, &lte_only_ok);
        if (gate == SIM7070_GATE_REFUSED) {
            if (g_coap_fail_count < 255u) g_coap_fail_count++;
            return; // [FW.51] слоти живі — наступний флеш повторить і ворота
        }
        // [HW.41] Попередня розмова впала (DNS чи PUT) або PDP не піднявся на init →
        // переактивуємо до першої RF-команди; ворота, що щойно самі ствердили режим,
        // PDP уже переактивували.
        if (g_pdp_suspect && gate != SIM7070_GATE_REASSERTED) {
            (void)Sim7070_Reactivate_Pdp(&lte_m, &at_engine_state);
        }
        g_pdp_suspect = 0u;
    }

    if (coap_server_ip[0] == '\0') {
        // CCOAPNEW приймає IP → одна CDNSGIP-резолюція, кеш на життя boot'а.
        UartAtIo dns_io = { HAL_GetTick() + COAP_CONV_BUDGET_MS };
        Sim7070Io dns_m = { Uart_At_Source, Uart_At_Sink, &dns_io };
        if (!Sim7070_Resolve_Host(&dns_m, &at_engine_state, COAP_SERVER_HOST,
                                  coap_server_ip, sizeof coap_server_ip)) {
            coap_server_ip[0] = '\0';
            // [ARCH.54] DNS-провал = flush не відбувся — слід у health.
            if (g_coap_fail_count < 255u) g_coap_fail_count++;
            g_pdp_suspect = 1u;  // [HW.41] DNS без APP-мережі — перша підозра на PDP
            return; // [FW.51] слоти живі — наступний флеш повторить і DNS
        }
    }

    static uint8_t coap_pdu_buf[sizeof(batch_attest_buffer) + 64];
    coap_mid++;
    uint16_t pdu_len = Coap_Build_Put(coap_pdu_buf, sizeof coap_pdu_buf, coap_mid,
                                      "telemetry", "batch", queen_uid,
                                      coap_payload, total_size);
    if (pdu_len == 0u) return; // не зібрався PDU — слоти живі (FW.51)

    uint8_t send_success = 0;
    for (uint8_t retry = 0; retry < COAP_MAX_RETRIES && !send_success; retry++) {
        // Розмова вкладається у COAP_CONV_BUDGET_MS < вікно IWDG — пес ситий.
        HAL_IWDG_Refresh(&hiwdg);
        UartAtIo io = { HAL_GetTick() + COAP_CONV_BUDGET_MS };
        Sim7070Io m = { Uart_At_Source, Uart_At_Sink, &io };
        send_success = (uint8_t)Sim7070_Coap_Put(&m, &at_engine_state,
                                                 coap_server_ip, COAP_SERVER_PORT,
                                                 coap_pdu_buf, pdu_len, coap_mid);
    }

    // [ARCH.54 Шар 1] Слід провалу — у НАСТУПНИЙ health-блок (цей конверт
    // уже підписаний): сатурований lifetime-лічильник розмов, де всі retry впали.
    if (!send_success) {
        if (g_coap_fail_count < 255u) g_coap_fail_count++;
        g_pdp_suspect = 1u;  // [HW.41] наступна розмова спершу переактивує PDP
        // [FW.58] N провалів ПІДРЯД на резольвленому IP → мертвий → інвалідуємо
        // CDNSGIP-кеш → наступний flush ре-резолвить (A-запис flip = zero-infra
        // failover, інакше довбли б мертвий IP до IWDG-ребута). Строго fail-гілка.
        if (Coap_Reresolve_Due(++coap_consec_fail)) {
            coap_server_ip[0] = '\0';
            coap_consec_fail  = 0;
        }
    }

    // [SEC.21 L1] Device-event хвіст: підписаний конверт device/event/<uid>
    // ПІСЛЯ вдалого основного flush'у (модем уже в розмові, IP резольвлено).
    // Королева підписує cleartext-події ВЛАСНИМ EDSK (тег QEVT1, окремий від
    // QATT2 — cross-protocol reuse guard) → Rails верифікує gateway-origin,
    // LoRa-ключа не торкається. Гейт на ed25519_ready: без EDSK L1 неможливий
    // (як і атестація батча) — canary чекає провіжинингу, не бреше L0.
    // Best-effort (один прохід без retry — Солдат повторює постріл ×3);
    // очистка ring'а лише по 2.xx (FW.51-інваріант).
    if (send_success && queen_evt_count > 0u && ed25519_ready) {
        size_t uid_len = strlen(queen_uid);
        if (uid_len > 0u && uid_len < QUEEN_UID_MAX_LEN) {
            // static — великі буфери повз стек (canary рідкісна, один екземпляр).
            static uint8_t evt_env[DEVENV_HEADER_LEN
                                   + DEVENV_MAX_RECORDS * DEVENV_RECORD_LEN
                                   + DEVENV_SIG_LEN];
            static uint8_t evt_msg[DEVENV_DOMAIN_TAG_LEN + 1u + QUEEN_UID_MAX_LEN
                                   + DEVENV_HEADER_LEN
                                   + DEVENV_MAX_RECORDS * DEVENV_RECORD_LEN];
            Devenv_Write_Header(evt_env, Get_Current_Unix_Ts(), queen_evt_count);
            uint16_t body_len = Devenv_Body_Len(queen_evt_count);
            memcpy(evt_env + DEVENV_HEADER_LEN, queen_evt_ring,
                   (size_t)queen_evt_count * DEVENV_RECORD_LEN);

            // msg = "SLKN-QEVT1" ‖ uid_len ‖ uid ‖ body — доменний тег вшитий
            // проти cross-protocol reuse (той самий інваріант, що QATT).
            uint16_t mp = 0;
            memcpy(evt_msg, DEVENV_DOMAIN_TAG, DEVENV_DOMAIN_TAG_LEN);
            mp += DEVENV_DOMAIN_TAG_LEN;
            evt_msg[mp++] = (uint8_t)uid_len;
            memcpy(evt_msg + mp, queen_uid, uid_len);
            mp += (uint16_t)uid_len;
            memcpy(evt_msg + mp, evt_env, body_len);
            mp += body_len;

            HAL_IWDG_Refresh(&hiwdg); // software-Ed25519 — десятки-сотні мс
            crypto_ed25519_sign(evt_env + body_len, ed25519_secret, evt_msg, mp);

            static uint8_t evt_pdu_buf[96 + DEVENV_HEADER_LEN
                                      + DEVENV_MAX_RECORDS * DEVENV_RECORD_LEN
                                      + DEVENV_SIG_LEN];
            coap_mid++;
            uint16_t evt_pdu_len = Coap_Build_Put(
                evt_pdu_buf, sizeof evt_pdu_buf, coap_mid,
                "device", "event", queen_uid,
                evt_env, (uint16_t)(body_len + DEVENV_SIG_LEN));
            if (evt_pdu_len != 0u) {
                UartAtIo evt_io = { HAL_GetTick() + COAP_CONV_BUDGET_MS };
                Sim7070Io evt_m = { Uart_At_Source, Uart_At_Sink, &evt_io };
                if (Sim7070_Coap_Put(&evt_m, &at_engine_state, coap_server_ip,
                                     COAP_SERVER_PORT, evt_pdu_buf, evt_pdu_len,
                                     coap_mid)) {
                    queen_evt_count = 0;
                }
            }
        }
    }

    // [FW.51] Звільняємо кеш ЛИШЕ після підтвердженого send. Якщо всі retry
    // впали — слоти лишаються активними, наступний флеш повторить спробу
    // (дедуплікація Process_And_Cache_Data оновить ті самі DID найсвіжішими
    // даними, тож лишок не застаріє). Чистимо лише запаковані слоти (перші
    // packed_count активних): якщо пакування обірвалось по місткості буфера,
    // решта мусить пережити флеш.
    if (send_success) {
        coap_consec_fail = 0;   // [FW.58] стрік «N ПІДРЯД» скидається живим uplink'ом
        // [ARCH.34] Живий uplink — SOS-годинник назад на нуль.
        g_last_uplink_ok_tick = HAL_GetTick();
        uint8_t cleared = 0;
        for (int i = 0; i < CACHE_MAX_ENTRIES && cleared < packed_count; i++) {
            if (forest_cache[i].is_active) {
                forest_cache[i].is_active = 0;
                cleared++;
            }
        }
        cache_count -= cleared;

#if ARCH35_RING_ENABLED
        // [ARCH.35] Uplink живий: (1) durable-списуємо ring-записи, що
        // були перелиті в ЦЕЙ доставлений батч (consume лише після
        // send_success — power-cut дає дубль, не втрату); (2) drain-refill:
        // тягнемо найстаріші недоставлені у звільнені слоти CIFO — наступний
        // flush повезе їх існуючою машинерією (FW.51-семантика збережена).
        if (queen_ring_mounted) {
            if (ring_inflight > 0u) {
                (void)FlashRing_Consume(&queen_ring, ring_inflight);
                ring_inflight = 0;
            }
            uint8_t rec[FLASH_RING_RECORD_SIZE];
            while (cache_count < CACHE_MAX_ENTRIES &&
                   FlashRing_Count(&queen_ring) > ring_inflight &&
                   FlashRing_Read_Tail(&queen_ring, ring_inflight, rec)) {
                for (int i = 0; i < CACHE_MAX_ENTRIES; i++) {
                    if (!forest_cache[i].is_active) {
                        Ring_Deserialize_Slot(rec, &forest_cache[i]);
                        cache_count++;
                        ring_inflight++;
                        break;
                    }
                }
            }
        }
#endif

        // [FW.60] Poll-після-флашу — ПЕРШИЙ (і єдиний) call-site усього
        // inbound-тракту: звідси оживає Handle_CoAP_Command (CMD/OTA/hint).
        Queen_Poll_Downlink();
    }
#if ARCH35_RING_ENABLED
    else if (queen_ring_mounted) {
        // [ARCH.35] Retry вичерпано (LTE-діра): спіл свіжих записів у ring
        // звільняє RAM під нову годину телеметрії — дані чекають у флеші
        // (раніше FW.51 тримав їх у RAM, і евікшни губили нове). Перелиті
        // (is_active==2) не дублюємо — їхні flash-копії ще unconsumed.
        // Відмова Append (ring помер) → слот лишається в CIFO, як до ARCH.35.
        uint8_t spilled = 0;
        for (int i = 0; i < CACHE_MAX_ENTRIES; i++) {
            if (forest_cache[i].is_active == 2u) {
                forest_cache[i].is_active = 0;
                spilled++;
            } else if (forest_cache[i].is_active) {
                uint8_t rec[FLASH_RING_RECORD_SIZE];
                Ring_Serialize_Slot(&forest_cache[i], rec);
                if (FlashRing_Append(&queen_ring, rec)) {
                    forest_cache[i].is_active = 0;
                    spilled++;
                }
            }
        }
        cache_count -= spilled;
        ring_inflight = 0;
    }
#endif
}

// =========================================================================
// 🛡️ ДЕДУПЛІКАЦІЯ КОМАНД АКТУАТОРІВ (Idempotency)
// =========================================================================
// [СИНХРОНІЗОВАНО з Rails]: Downlink::PendingQueueService видає в poll-відповідь payload:
//   CMD:<ACTION>:<DURATION>:<ACTUATOR_ID>:<IDEMPOTENCY_TOKEN>
// Загубилась відповідь 2.05 — наказ без луни `?cmd=` лишається в черзі й прийде
// наступним poll'ом із тим самим токеном; цей кільцевий буфер робить повтор безпечним.

// DJB2 хеш — швидкий, 0 алокацій, достатня ентропія для 16-слотного буфера.
// Колізія UUID практично неможлива при 2^32 просторі та ≤16 активних записах.
static uint32_t djb2_hash(const char* str, uint8_t len)
{
    uint32_t h = 5381;
    for (uint8_t i = 0; i < len && str[i] != '\0'; i++) {
        h = ((h << 5) + h) + (uint8_t)str[i]; // h * 33 + c
    }
    return h;
}

// Перевіряє наявність хешу в кільцевому буфері та зберігає новий.
// Повертає: 0 = новий (виконувати), 1 = дублікат (ігнорувати)
uint8_t Cmd_Dedup_Check(uint32_t hash)
{
    uint8_t count = cmd_dedup_used < CMD_DEDUP_SIZE ? cmd_dedup_used : CMD_DEDUP_SIZE;
    for (uint8_t i = 0; i < count; i++) {
        if (cmd_dedup_ring[i] == hash) return 1;
    }
    cmd_dedup_ring[cmd_dedup_idx] = hash;
    cmd_dedup_idx = (cmd_dedup_idx + 1) % CMD_DEDUP_SIZE;
    if (cmd_dedup_used < CMD_DEDUP_SIZE) cmd_dedup_used++;
    return 0;
}

// =========================================================================
// ОБРОБКА CoAP-КОМАНД ВІД СЕРВЕРА (Downlink)
// =========================================================================
// [СИНХРОНІЗОВАНО з Rails]: Downlink::PendingQueueService формує payload poll-відповіді:
//   [IV:16][AES-256-CBC зашифровані дані]
//   Відкритий текст (post-FW.20): [0x9C][unix_ts_be:4][inner_payload]
//   inner_payload — "CMD:<ACTION>:<DURATION>:<ACTUATOR_ID>:<UUID>" для актуатора,
//   OTA-кадри 0x99/0x9B/0x9F або адресний CCM-кадр 0x9E. ⛔ Байтових форматів
//   тут не дублюємо — копія не стежить за дротом: OTA — `03_05 §2.3`, адресні —
//   `03_05 §2.5`.
// Приклад: CMD:OPEN_VALVE:60:42:a1b2c3d4-e5f6-7890-abcd-ef1234567890
// ACTION самоописовий за типом пристрою — Королева реєстру не тримає, тож
// наказ мусить нести своє призначення сам (03_02 §6, присуд UI.14).
//
// [FW.20] Бекенд `CoapEncryption` тепер ЗАВЖДИ обгортає inner_payload у
// конверт CMD_TIME_SYNC: [0x9C маркер][unix_ts_be:4]. Королева зрізає
// конверт, оновлює власний RTC (UTC від сервера як єдиного джерела істини),
// потім маршрутизує inner_payload через існуючу логіку (CMD: / 0x99 / 0x9E).
//
// [OTA Downlink]: чанк пакує OtaPackagerService, видає з Ota::PackageStore poll-тракт
//   (Downlink::PendingQueueService); формат кадру після зрізання конверта — `03_05 §2.3`.
// [FW.60] Повертає 1, коли по знятті 0x9C-конверта БУВ inner-контент
// (CMD/OTA/трейлер — байдуже, чи прийнятий), 0 — порожній time-only
// конверт, відмова або OTA-hint (нижче за нього в драбині Rails дренувати нічого).
// Poll-цикл на 0 зупиняє дренаж черги.
int Handle_CoAP_Command(uint8_t* payload, uint16_t len)
{
    // Мінімум: IV (16 байт) + один AES-блок (16 байт) = 32 байти
    if (len < 32 || len > (CMD_DECRYPT_BUF_SIZE + 16)) return 0;

    // 1. Витягуємо IV з перших 16 байтів пейлоада
    uint32_t cmd_iv[4];
    memcpy(cmd_iv, payload, 16);

    // 2. Перемикаємо CRYP на CoAP context (post-ARCH.42 Variant B):
    //    AES-256-CBC + coap_key + cmd_iv. Restore_ECB_Mode() далі поверне LoRa context.
    hcryp.Init.Algorithm = CRYP_AES_CBC;
    hcryp.Init.KeySize   = CRYP_KEYSIZE_256B;   // CoAP AES-256 (без SE constraint)
    hcryp.Init.pKey      = coap_key;            // 8 × uint32_t = 32 bytes
    hcryp.Init.pInitVect = cmd_iv;
    HAL_CRYP_Init(&hcryp);

    // 3. Дешифруємо шифротекст (після IV)
    uint16_t ciphertext_len = len - 16;
    uint16_t aligned = ((ciphertext_len + 15) / 16) * 16;
    if (aligned > CMD_DECRYPT_BUF_SIZE) {
        // [FIX FW.16] Відновлюємо ECB перед виходом (з error recovery)
        Restore_ECB_Mode();
        return 0;
    }
    HAL_CRYP_Decrypt(&hcryp, (uint32_t*)(payload + 16), aligned / 4,
                     (uint32_t*)cmd_decrypt_buf, 2000);

    // 4. [FIX FW.16] Відновлюємо ECB для LoRa-трафіку (з error recovery)
    Restore_ECB_Mode();

    cmd_decrypt_buf[CMD_DECRYPT_BUF_SIZE - 1] = '\0';

    // =========================================================================
    // 5. [FW.20] Зрізаємо конверт CMD_TIME_SYNC: [0x9C][ts_be:4][inner_payload]
    // =========================================================================
    // Бекенд CoAPEncryption обгортає КОЖЕН downlink у цей конверт, щоб Королева
    // могла звірити свій RTC із серверним UTC ПЕРЕД маршрутизацією inner_payload.
    // Без конверта (legacy / спотворений пакет) маршрутизуємо as-is для
    // зворотної сумісності під час cutover'а (буде посилено після rollout'у).
    uint8_t* inner_payload = cmd_decrypt_buf;
    uint16_t inner_aligned = aligned;

    if (aligned >= CMD_TIME_SYNC_HEADER_SIZE && cmd_decrypt_buf[0] == CMD_TIME_SYNC_MARKER) {
        // Витягуємо unix_ts (big-endian uint32) з байтів 1..4
        uint32_t server_unix_ts = ((uint32_t)cmd_decrypt_buf[1] << 24) |
                                  ((uint32_t)cmd_decrypt_buf[2] << 16) |
                                  ((uint32_t)cmd_decrypt_buf[3] << 8)  |
                                  (uint32_t)cmd_decrypt_buf[4];

        // Оновлюємо Королевський RTC + запам'ятовуємо авторитетний UTC для маяків.
        // Apply_Server_Time персистить ts у нашому queen_unix_ts кеші — періодична
        // beacon-трансляція використає це значення коли транслюватиме час Солдатам.
        Apply_Server_Time(server_unix_ts);

        // Маршрутизуємо inner_payload (пропускаємо 5-байтний конверт)
        inner_payload = cmd_decrypt_buf + CMD_TIME_SYNC_HEADER_SIZE;
        inner_aligned = (uint16_t)(aligned - CMD_TIME_SYNC_HEADER_SIZE);

        // Конверт без inner-пейлоада (time-only "ping") — [FW.60] це і є
        // сигнал «черга порожня» для poll-циклу. Zero-pad CBC дає inner з
        // самих нулів — теж порожньо (нульовий перший байт не матчить жоден
        // маркер нижче, але чесніше сказати це явно).
        if (inner_aligned == 0 || inner_payload[0] == 0x00u) return 0;
    }

    // =========================================================================
    // 6. Маршрутизація за маркером: CMD (актуатор), 0x99 (OTA), 0x9E (ротація ключа)
    // =========================================================================
    if (inner_aligned >= 4 && strncmp((char*)inner_payload, "CMD:", 4) == 0) {
        // ── Гілка актуаторних команд ──────────────────────────────────

        // 6. Знаходимо idempotency_token — ОСТАННЄ поле конверта (cmd_token.h).
        //    «Після 3-ї ':'» тут стояло до 2026-09-10 і зсувало вікно на
        //    ACTUATOR_ID, щойно ACTION ніс двокрапку (`OPEN:60`) — echo тоді
        //    ніколи не збігався з idempotency_token у Rails.
        const char* p = Cmd_Locate_Token((const char*)inner_payload, inner_aligned);
        if (p == NULL) return 1;
        uint8_t tok_len = Cmd_Token_Len(p, (uint16_t)(((const char*)inner_payload + inner_aligned) - p));

        // 7. 🛡️ Idempotency: хешуємо токен і перевіряємо кільцевий буфер
        uint8_t was_duplicate = Cmd_Dedup_Check(djb2_hash(p, tok_len));

        // [FW.63] Токен пам'ятаємо НЕЗАЛЕЖНО від was_duplicate: нове виконання
        // й дедуп-збіг повтору однаково означають «конверт доїхав», а саме це
        // Rails чекає в наступному poll (?cmd=) — дзеркало g_ota_delivered_fw_id.
        Cmd_Copy_Token(g_last_acked_cmd_token, p, tok_len);

        if (was_duplicate == 1) {
            return 1; // Дублікат — echo підемо, але команду НЕ виконуємо вдруге
        }

        // 8. Команда валідна та унікальна — передаємо на виконання актуатору
        // (Логіка виконання залежить від конкретного пристрою: клапан, сирена тощо)

    } else if (inner_aligned > 0 && inner_payload[0] == OTA_MARKER) {
        // ── Гілка OTA Downlink: збирання прошивки від Rails у RAM ─────
        // Архітектурний міст: Backend CoAP downlink → pending_ota_bytecode[] → LoRa broadcast
        //
        // [FW.53] Формат дешифрованого пакета (after FW.20 envelope strip):
        //   [0x99][chunk_index:2 BE][total_chunks:2 BE][len:2 BE][bytecode:len][crc16:2 BE]
        // Явний len замість вгадування довжини з CBC zero-padding (стара формула
        // обрізала 1..16 байт КОЖНОГО чанка), CRC16 від бекенду тепер
        // ПЕРЕВІРЯЄТЬСЯ (раніше — німо ігнорувався).
        //
        // Після збирання всіх чанків — встановлюємо ota_is_active = 1,
        // і головний цикл автоматично починає LoRa-бродкаст на Солдатів.

        // [MISRA C] Мінімальна довжина: header(7) + 1 байт коду + crc16(2) = 10
        if (inner_aligned < OTA_COAP_MIN_FRAME) return 1;

        // Витягуємо chunk_index, total_chunks, payload_len (big-endian)
        uint16_t chunk_index  = ((uint16_t)inner_payload[1] << 8) | inner_payload[2];
        uint16_t total_chunks = ((uint16_t)inner_payload[3] << 8) | inner_payload[4];
        uint16_t payload_len  = ((uint16_t)inner_payload[5] << 8) | inner_payload[6];

        // [MISRA C] Захист від невалідних заголовків
        if (total_chunks == 0) return 1;

        // [FIX: AUDIT] Захист від chunk_index >= OTA_MAX_CHUNKS (переповнення bitmap)
        if (chunk_index >= OTA_MAX_CHUNKS) return 1;

        // Брехливий або порожній len: межі диктує бекендів MAX_OTA_CHUNK_PAYLOAD,
        // а повний кадр (header + len + crc) мусить вміститись у дешифроване.
        if (payload_len == 0 || payload_len > MAX_OTA_CHUNK_PAYLOAD) return 1;
        uint32_t frame_len = (uint32_t)OTA_COAP_HEADER_SIZE + payload_len + OTA_CRC_SIZE;
        if (frame_len > inner_aligned) return 1;

        // CRC16-CCITT над header+bytecode проти хвостових 2 байтів (BE) —
        // дзеркало OtaPackagerService.crc16_ccitt. Біт, що збрехав у LTE/Starlink
        // транзиті, вмирає тут, а не у Flash Солдата.
        uint16_t expected_crc = Silken_Crc16_Ccitt(inner_payload,
                                                   (uint16_t)(OTA_COAP_HEADER_SIZE + payload_len));
        uint16_t received_crc = ((uint16_t)inner_payload[OTA_COAP_HEADER_SIZE + payload_len] << 8)
                              | inner_payload[OTA_COAP_HEADER_SIZE + payload_len + 1];
        if (expected_crc != received_crc) return 1;

        // Обчислюємо зсув у RAM-буфері
        uint32_t offset = (uint32_t)chunk_index * (uint32_t)MAX_OTA_CHUNK_PAYLOAD;

        // [MISRA C] Перевірка меж буфера: запобігаємо переповненню від зловмисних пакетів
        if (offset + payload_len > sizeof(pending_ota_bytecode)) return 1;

        // [FIX: AUDIT CRITICAL · FW.60] Дедуплікація OTA-чанків — і після завершення тіла:
        // тоді мапу й лічильник обнулено, тож пакет тієї ж кампанії (повторний фетч) інакше
        // читався б як світанок і стирав зібране. Світанок нової кампанії (FW.53: розмір з
        // нуля, щоб менша прошивка не успадкувала хвостів старої) — лише зміна fw у хінті,
        // Queen_Ota_Campaign_Dawn; кожна кампанія приходить після свого hint'а.
        uint16_t chunk_bit = (uint16_t)(1U << chunk_index);
        if (Ota_Body_Is_Duplicate(pending_ota_size, ota_chunk_bitmap, ota_chunks_received,
                                  chunk_bit)) {
            return 1;
        }

        // Копіюємо байткод у відповідну позицію RAM-буфера
        memcpy(pending_ota_bytecode + offset, &inner_payload[OTA_COAP_HEADER_SIZE], payload_len);

        // Оновлюємо стан збирання
        ota_total_expected_chunks = total_chunks;
        ota_chunk_bitmap |= chunk_bit;  // Маркуємо чанк як отриманий
        ota_chunks_received++;

        // Відстежуємо максимальний розмір зібраного байткоду
        if (offset + payload_len > pending_ota_size) {
            pending_ota_size = (uint16_t)(offset + payload_len);
        }

        // ── Перевірка завершення збирання: усі чанки отримано? ────────
        if (ota_chunks_received >= ota_total_expected_chunks) {
            ota_chunks_received = 0;
            ota_total_expected_chunks = 0;
            ota_chunk_bitmap = 0;
            current_ota_chunk_idx = 0;
            ota_is_active = 1;  // 🚀 Запускаємо бродкаст на ліс!

            // [FW.52] Успішний прийом — персистуємо SHA-256 зібраного
            // байткоду НЕГАЙНО, поки він точно свіжий. Дає Magic Re-Request
            // (нижче) спосіб звірити "це та сама прошивка" навіть після
            // ota_is_active згасне і буфер стане кандидатом на перезапис
            // наступним CoAP-push'ем (03_02 §5.1.3). Best-effort: відмова
            // HAL не валить приймання — просто наступний re-request після
            // закриття вікна не обслужиться (стара поведінка, не регрес).
            (void)Ota_Sha_Persist(&queen_ota_sha_ops, NULL,
                                   pending_ota_bytecode, pending_ota_size);
        }
    }
    // [FW.23] Ed25519-печатка OTA (0x9B) — Королева приймає її як гонець:
    // wire (по знятті envelope): seg 1..6 [0x9B][seg_idx:2 BE][total:2 BE][seal_seg:11];
    // seg 7 [0x9B][0x0007][total:2 BE][version_id:4 BE][PAD:7]. Кладемо цілий
    // 16-байтний LoRa-блок у пам'ять, щоб під час reflex-broadcast викинути його
    // в ефір буква в букву (без re-pack, без re-encrypt header). Backend → Soldier:
    // істина живе між ними двома, Королева її не торкається.
    else if (inner_aligned >= 16 && inner_payload[0] == OTA_SEAL_MARKER) {
        uint16_t seg_idx = ((uint16_t)inner_payload[1] << 8) | inner_payload[2];
        if (seg_idx < 1 || seg_idx > OTA_SEAL_TRAILER_CHUNKS) return 1;
        // Беремо перші 16 байт inner_payload — готовий до повторної проповіді блок.
        memcpy(pending_ota_seal_chunks[seg_idx - 1], inner_payload, 16);
        // Трейлер тепер тримається до світанку наступної кампанії, тож повний — ще не
        // «щойно довершений»: дубль сегмента не воскрешає вже промовлене вікно.
        uint8_t seal_was_complete = (uint8_t)(seal_segments_received == OTA_SEAL_ALL_RECEIVED);
        seal_segments_received |= (uint8_t)(1u << (seg_idx - 1));

        // [FW.52б] Запізніла печатка: тіло вже відлунало і вікно згасло
        // (§5.1.6 п.2), а цей сегмент щойно довершив трейлер → воскрешаємо
        // вікно одразу у фазу печатки. Анти-проповідь [PLAN 2.5] збережена;
        // Солдати з частковим тілом знову почуті (re-request живий).
        if (!seal_was_complete &&
            Ota_Late_Trailer_Resurrects(seal_segments_received,
                                        OTA_SEAL_ALL_RECEIVED,
                                        ota_is_active, pending_ota_size,
                                        ota_chunk_bitmap, ota_chunks_received)) {
            seal_broadcast_phase = 1;
            current_seal_seg_idx = 0;
            ota_is_active        = 1;
        }
    }
    // [FW.60] OTA-hint: Rails каже «для тебе є кампанія» у poll-відповіді
    // (повний чанк 521+ Б у неї не влазив би й не мусить — доставку тягне
    // сама Королева ліченими CARECV-читаннями, Queen_Poll_Downlink).
    else if (inner_aligned >= OTA_FETCH_HINT_LEN &&
             inner_payload[0] == OTA_FETCH_HINT_MARKER) {
        uint32_t hint_fw = ((uint32_t)inner_payload[1] << 24) |
                           ((uint32_t)inner_payload[2] << 16) |
                           ((uint32_t)inner_payload[3] << 8)  |
                           (uint32_t)inner_payload[4];
        uint16_t hint_total = (uint16_t)(((uint16_t)inner_payload[5] << 8) |
                                         inner_payload[6]);
        if (hint_total != 0u && Ota_Hint_Starts_Campaign(hint_fw, g_ota_fetch_fw_id)) {
            g_ota_fetch_fw_id   = hint_fw;   // нова кампанія → курсор на 0
            g_ota_fetch_next_ch = 0;
            // [FW.68] І світанок: недозбирана попередня кампанія інакше злилась би з
            // новою в один бітмап, а її трейлер спарувався б із новим тілом.
            Queen_Ota_Campaign_Dawn(hint_fw);
        }
        if (hint_fw != 0u && hint_total != 0u) {
            g_ota_fetch_total   = hint_total;
            g_ota_fetch_pending = 1;
        }
        // [FW.60] Після hint'а дренувати нічого: нижче за нього в драбині Rails
        // (Downlink::PendingQueueService#next_inner_payload) лише time-only конверт, тож
        // наступний poll цього флашу повернув би той самий hint — зайва LTE-розмова,
        // і так до стелі QUEEN_POLL_MAX_PER_FLUSH щофлашу кампанії.
        return 0;
    }
    // [FW.20-Q2 · FW.17] Адресні команди (0x9E, 03_05 §2.5) →
    // черга адресних пострілів (soldier_cmd_queue.h). Довжину конверт не
    // несе (CBC-вирівнювання нулями) — її задає опкод; коротший за неї вміст
    // черга не бачить. MIC Королева звірити не може: це робить Солдат.
#if FW20_Q2_CMD_RELAY_ENABLED
    else if (inner_aligned > 0 && Dl_Ccm_Frame_Len(inner_payload[0]) != 0u &&
             inner_aligned >= Dl_Ccm_Frame_Len(inner_payload[0])) {
        Soldier_Cmd_Queue_Push(&soldier_cmd_queue, inner_payload,
                               Dl_Ccm_Frame_Len(inner_payload[0]));
    }
#endif
    return 1; // inner-контент був (навіть нерозпізнаний) — черга може мати ще
}

// [FW.68 · FW.60] Світанок кампанії `fw_id`: стан збирання, вікна, трейлера й боргу — з нуля,
// і збирання відтепер належить `fw_id` (Ota_Campaign_Delivered звіряє саме його); застаре
// `fw=` попередньої кампанії гасне — її байтів у RAM уже немає.
// Пускач один — зміна `fw` у хінті: кожна кампанія приходить після свого hint'а, а
// недозбирана попередня інакше злилась би з новою. «Порожнє збирання» пускачем бути не
// може: після завершення тіла воно теж порожнє, і повторний фетч стер би зібране. Трейлер
// попередньої кампанії тримався до цієї миті — заради перезапиту печатки; печатку
// нової тягнемо ПІСЛЯ тіла (курсор фетчу йде за пакунками OtaPackagerService), тож
// світанок її не зітре. Вікно гасне теж: курсор інакше читав би буфер, який нова
// кампанія вже переписує.
static void Queen_Ota_Campaign_Dawn(uint32_t fw_id)
{
    g_ota_assembly_fw_id      = fw_id;
    g_ota_delivered_fw_id     = 0;
    ota_chunk_bitmap          = 0;
    ota_chunks_received       = 0;
    ota_total_expected_chunks = 0;
    pending_ota_size          = 0;
    ota_is_active             = 0;
    current_ota_chunk_idx     = 0;
    seal_segments_received    = 0;
    seal_broadcast_phase      = 0;
    current_seal_seg_idx      = 0;
    Ota_Rr_Clear(&g_ota_rr);
}

// [FW.27 · FW.68] Один LoRa-блок тіла кампанії: [0x99][idx:2 BE][total:2 BE][≤ 11 Б
// байткоду]. Його стріляють і глобальний курсор, і адресний борг — одна розкладка.
// 0 — індекс поза зібраним буфером.
static uint8_t Queen_Ota_Body_Block(uint16_t idx, uint8_t out[16])
{
    const uint16_t total  = (uint16_t)((pending_ota_size + 10u) / 11u);
    const uint32_t offset = (uint32_t)idx * 11u;
    if (idx >= total || offset >= pending_ota_size) return 0;
    memset(out, 0, 16);
    out[0] = OTA_MARKER;
    out[1] = (uint8_t)(idx >> 8);
    out[2] = (uint8_t)(idx & 0xFFu);
    out[3] = (uint8_t)(total >> 8);
    out[4] = (uint8_t)(total & 0xFFu);
    const uint8_t n = (pending_ota_size - offset > 11u) ? 11u : (uint8_t)(pending_ota_size - offset);
    memcpy(&out[5], &pending_ota_bytecode[offset], n);
    return 1;
}

// =========================================================================
// [FW.20-Q2 · FW.2 · FW.68] РЕФЛЕКС ПІСЛЯ ПОЧУТОГО СОЛДАТА — один постріл за кадр
// =========================================================================
// Солдат слухає ефір ~500 мс після власного TX, тож постріл услід за його
// голосом — єдине гарантовано чуте вікно (ADR у soldier_cmd_queue.h). Кличуть
// обидві ери дренажу рингу: ECB-шлях — після декрипту, CCM-шлях — після
// демуксу за відкритим DID. Вухо бере ОДИН пакет за пробудження (ADR FW.52), тож
// постріл один: адресна команда, інакше блок боргу цього DID, інакше глобальний
// курсор. Адресні (команда й борг) — лише на кадр із перших рук: ретрансльований
// кадр до вуха автора не веде, а `Take`/`Mark_Sent` списали б постріл.
static void Queen_Reflex_Shots(uint32_t heard_did, uint8_t first_hand)
{
#if FW20_Q2_CMD_RELAY_ENABLED
    // =========================================================================
    // [FW.20-Q2 · FW.17] АДРЕСНИЙ ПОСТРІЛ КОМАНДИ (0x9E)
    // =========================================================================
    // Лише для почутого DID і з найменшим DLFC (soldier_cmd_queue.h). Кадр
    // летить як є — його вже підписав Rails, Королева нічого не шифрує.
    // Команда першою й ЄДИНОЮ: ротація ключа важливіша за блок прошивки, а OTA-блок
    // після неї летів би в уже закрите вухо (кадр довжини ≠ 16 → прийом і `break`).
    if (first_hand) {
        const int slot = Soldier_Cmd_Queue_Find_For(&soldier_cmd_queue, heard_did);
        if (slot >= 0) {
            const uint8_t  cmd_len = soldier_cmd_queue.len[slot];
            // [FW.61] Спершу лімітер, потім Take: Take витрачає постріл.
            const uint32_t cmd_air = Lora_Phy_Time_On_Air_Ms(LORA_PHY_PREAMBLE_SYMBOLS, cmd_len);
            if (Tx_Duty_Allows(&g_tx_duty, HAL_GetTick(), cmd_air, TX_DUTY_BULK)) {
                uint8_t cmd_frame[DL_CCM_FRAME_MAX];
                (void)Soldier_Cmd_Queue_Take(&soldier_cmd_queue, slot, cmd_frame);
                Tx_Duty_Charge(&g_tx_duty, HAL_GetTick(), cmd_air);
                // PHY доказує пакет перед наступним TX/RX
                HAL_Delay(Lora_Phy_Send(cmd_frame, cmd_len, LORA_PHY_PREAMBLE_SYMBOLS));
                return;
            }
        }
    }
#endif

    // =========================================================================
    // [FW.68] АДРЕСНИЙ БОРГ — блок, який почутий Солдат перепитав зойком 0x55
    // =========================================================================
    // Перед глобальним курсором: Солдат, що перепитав, решту кампанії вже має, і
    // чанк «для наступного дерева» дістався б йому дублем. Тіло — з того самого
    // буфера, з якого борг записано (світанок кампанії борг знімає); трейлер —
    // буква в букву, як у фазі печатки нижче. Один блок за кадр: вухо Солдата бере
    // один пакет (ADR FW.52). Вичерпаний ефір — пейсинг: борг чекає наступного кадру.
    if (first_hand) {
        uint8_t  debt_is_seal = 0;
        uint16_t debt_idx     = 0;
        const int debt_slot = Ota_Rr_Peek(&g_ota_rr, heard_did, &debt_is_seal, &debt_idx);
        if (debt_slot >= 0) {
            uint8_t debt_block[16] = {0};
            uint8_t have = 0;
            if (debt_is_seal) {
                if (seal_segments_received == OTA_SEAL_ALL_RECEIVED &&
                    debt_idx < OTA_SEAL_TRAILER_CHUNKS) {
                    memcpy(debt_block, pending_ota_seal_chunks[debt_idx], 16);
                    have = 1;
                }
            } else {
                have = Queen_Ota_Body_Block(debt_idx, debt_block);
            }
            if (!have) {
                Ota_Rr_Drop(&g_ota_rr, debt_slot);   // буфера, з якого винні, вже немає
            } else {
                const uint32_t debt_air = Lora_Phy_Time_On_Air_Ms(LORA_PHY_PREAMBLE_SYMBOLS, 16u);
                if (Tx_Duty_Allows(&g_tx_duty, HAL_GetTick(), debt_air, TX_DUTY_BULK)) {
                    uint8_t debt_encrypted[16] = {0};
                    HAL_CRYP_Encrypt(&hcryp, (uint32_t*)debt_block, 4,
                                      (uint32_t*)debt_encrypted, 1000);
                    Tx_Duty_Charge(&g_tx_duty, HAL_GetTick(), debt_air);
                    HAL_Delay(Lora_Phy_Send(debt_encrypted, 16, LORA_PHY_PREAMBLE_SYMBOLS));
                    Ota_Rr_Mark_Sent(&g_ota_rr, debt_slot, debt_idx);
                }
                return;
            }
        }
    }

    // =========================================================================
    // РЕФЛЕКТОРНИЙ ПОСТРІЛ (OTA BROADCAST)
    // Солдат прямо зараз (після відправки) слухає ефір рівно 500 мс.
    // Ми маємо блискавично вистрілити шматком нової прошивки йому у відповідь.
    // =========================================================================
    // [FW.61] Рефлекс OTA — ПЕЙСИНГ, а не відмова: коли годинний ефір
    // вичерпано, чанк просто не стріляє, курсор не рухається, і той самий
    // чанк піде на наступному uplink'у, щойно ефір звільниться.
    const uint32_t ota_air = Lora_Phy_Time_On_Air_Ms(LORA_PHY_PREAMBLE_SYMBOLS, 16u);
    if (ota_is_active &&
        Tx_Duty_Allows(&g_tx_duty, HAL_GetTick(), ota_air, TX_DUTY_BULK)) {
        uint8_t ota_chunk[16] = {0};
        uint8_t encrypted_ota[16] = {0};

        // В один 16-байтний пакет влазить 11 байт чистого коду (5 байтів - заголовок: 1 маркер + 2 index + 2 total)
        uint16_t total_chunks = (pending_ota_size + 10) / 11;

        // [FW.23] Фаза 0: bytecode-чанки (0x99). Фаза 1: Ed25519-печатка (0x9B).
        // Перехід з 0 → 1 коли тіло прошивки відлунало в ефір, а печатка
        // вже зібрана у пам'яті Королеви.
        if (seal_broadcast_phase == 0 && current_ota_chunk_idx < total_chunks) {
            // Заголовок і до 11 байт коду — тим самим хелпером, що й адресний борг.
            (void)Queen_Ota_Body_Block(current_ota_chunk_idx, ota_chunk);

            // Шифруємо цей шматок коду
            HAL_CRYP_Encrypt(&hcryp, (uint32_t*)ota_chunk, 4, (uint32_t*)encrypted_ota, 1000);

            // СТРІЛЯЄМО В ЕФІР і чекаємо, доки кадр справді відлетить
            // (16 Б @ SF9 ≈ 165 мс + запас, lora_phy_apply.h): Rx-re-arm
            // наприкінці обробки інакше обірвав би його посеред ефіру.
            Tx_Duty_Charge(&g_tx_duty, HAL_GetTick(), ota_air);
            HAL_Delay(Lora_Phy_Send(encrypted_ota, 16, LORA_PHY_PREAMBLE_SYMBOLS));

            // Перемикаємося на наступний шматок для наступного дерева
            current_ota_chunk_idx++;
            if (current_ota_chunk_idx >= total_chunks) {
                // [FW.23] Тіло прошивки відлунало; якщо всі 7 трейлер-блоків
                // (печатка + версія) зібрані — ставимо їх замість крапки.
                if (seal_segments_received == OTA_SEAL_ALL_RECEIVED) {
                    seal_broadcast_phase = 1;
                    current_seal_seg_idx = 0;
                } else {
                    // Без печатки/версії Солдат не зможе відрізнити істинне
                    // слово від спокусника ⇒ замикаємо вікно. Солдат сам подасть
                    // голос (re-request) або очне CoAP-розпорядження зверху
                    // воскресить новий цикл.
                    current_ota_chunk_idx = 0;
                    // [PLAN 2.5]: Гасимо OTA-прапор, інакше Королева
                    // безкінечно проповідуватиме той самий заповіт у пустоту.
                    ota_is_active = 0;
                }
            }
        } else if (seal_broadcast_phase == 1 &&
                   current_seal_seg_idx < OTA_SEAL_TRAILER_CHUNKS) {
            // [FW.23] Кладемо в ефір вже готовий 16-байтний трейлер-блок
            // (печатка seg 1..6 або version_id seg 7). Backend сформував його;
            // Королева повторює буква в букву — AES-encrypt + Radio.Send,
            // не торкаючись жодного байту (печатку не можна підправляти).
            memcpy(ota_chunk, pending_ota_seal_chunks[current_seal_seg_idx], 16);
            HAL_CRYP_Encrypt(&hcryp, (uint32_t*)ota_chunk, 4,
                              (uint32_t*)encrypted_ota, 1000);
            Tx_Duty_Charge(&g_tx_duty, HAL_GetTick(), ota_air);
            HAL_Delay(Lora_Phy_Send(encrypted_ota, 16, LORA_PHY_PREAMBLE_SYMBOLS));

            current_seal_seg_idx++;
            if (current_seal_seg_idx >= OTA_SEAL_TRAILER_CHUNKS) {
                // OTA-цикл (тіло + печатка) промовлено повністю — амінь.
                // [FW.68] seal_segments_received НЕ гаситься: трейлер тримається
                // до світанку наступної кампанії — з нього відповідає перезапит.
                current_ota_chunk_idx   = 0;
                current_seal_seg_idx    = 0;
                seal_broadcast_phase    = 0;
                ota_is_active           = 0;
            }
        } else {
            // Захисна гілка: щось наплутали зі станом — гасимо все, рій
            // має право не отримати слово, але не має права отримати лжеслово.
            current_ota_chunk_idx   = 0;
            current_seal_seg_idx    = 0;
            seal_broadcast_phase    = 0;
            ota_is_active           = 0;
        }
    }
}

// =========================================================================
// [FW.60] POLL-ПІСЛЯ-ФЛАШУ — Королева сама питає свій downlink
// =========================================================================
// LwM2M Queue-Mode: одразу після send_success модем теплий, IP резольвлений,
// NAT-pinhole свіжий — єдине живе вікно доставки Rails→Queen (CASERVER
// мертвий за CGNAT, push із Rails фізично не долітає — 03_02 §4 [FW.60]).
// Розмова їде СИРИМ UDP CA*-сім'ї (sim7070_udp.h): CCOAP-тракт віддає
// відповідь hex-URC'ом крізь line-стелю AT_LINE_MAX ≈ 60-70 Б корисних — навіть
// найменший CMD-конверт (~80 Б) туди не влазить, обрізаний hex = втрачена
// сирена. Дренаж: до QUEEN_POLL_MAX_PER_FLUSH повідомлень (порожній time-only
// конверт = «черга порожня», Handle_CoAP_Command → 0), далі — фетч OTA-чанків
// за hint'ом (Queen-driven: Rails стану прогресу не веде, bitmap наш).
// [FW.60] Скільки poll-відповідей Королева відкинула через чужий тег — читати SWD-ом
// (RUNBOOK §5.7): відмова мовчазна, як транспортний збій, і без лічильника її не видно
// ніде, крім відсутньої луни `cmd=`/`fw=` на боці Rails. Насичується, не загортається.
volatile uint32_t g_poll_reply_tag_rejects = 0;

static void Queen_Count_Reply_Tag_Reject(void)
{
    if (g_poll_reply_tag_rejects != UINT32_MAX) g_poll_reply_tag_rejects++;
}

// [FW.60] Nonce запиту (pull_mac.h): 8 Б із HRNG; при відмові HRNG — та сама деривація,
// що IV батча (SEC.12, coap_iv.h: HMAC під KEYC, непередбачувана без ключа) зі старшим
// бітом лічильника, щоб її простір не перетинався з лічильником флашів.
static uint32_t coap_poll_nonce_seq;
static void Queen_Poll_Nonce(char out[PULL_MAC_NONCE_QUERY_LEN + 1u])
{
    uint32_t w[4] = { 0 };
    uint8_t ok = 0;
    hrng.Instance = RNG;
    if (HAL_RNG_Init(&hrng) == HAL_OK) {
        ok = (uint8_t)(HAL_RNG_GenerateRandomNumber(&hrng, &w[0]) == HAL_OK &&
                       HAL_RNG_GenerateRandomNumber(&hrng, &w[1]) == HAL_OK);
        HAL_RNG_DeInit(&hrng);
    }
    if (!ok) {
        coap_poll_nonce_seq++;
        coap_fallback_iv((uint8_t *)w, (const uint8_t *)coap_key, sizeof(coap_key),
                         HAL_GetTick(), djb2_hash(queen_uid, strlen(queen_uid)),
                         queen_unix_ts, 0x80000000u | coap_poll_nonce_seq);
    }
    Pull_Mac_Nonce_Query((const uint8_t *)w, out);
}

static void Queen_Poll_Downlink(void)
{
    if (coap_server_ip[0] == '\0' || queen_uid[0] == '\0') return;

    // [FW.63] 96→128: worst-case тепер header(4) + Uri-Path"poll"(5) +
    // Uri-Path queen_uid(2+31=33, QUEEN_UID_MAX_LEN-1) + Uri-Query fw=(2+13=15,
    // "fw=4294967295") + Uri-Query cmd=(2+40=42, "cmd=" + UUID_STR_LEN) = 99 Б —
    // 96 не вміщав. [SEC.38] 128→160: + Uri-Query m=(2+34=36, PULL_MAC_QUERY_LEN)
    // = 135 Б. Запас лишається, не претендуючи на точність до байта.
    static uint8_t poll_pdu[160];
    static uint8_t poll_reply[QUEEN_POLL_REPLY_MAX];
    // [FW.60] Найбільша відповідь — конверт на стелі Rails MAX_ENVELOPE_BYTES 560 Б
    // (OTA-чанк — 544) + тег 16 + заголовок і маркер payload (5) = 581; assert бере запас 8.
    _Static_assert(QUEEN_POLL_REPLY_MAX >= CMD_DECRYPT_BUF_SIZE + 16u + PULL_MAC_REPLY_TAG_LEN + 8u,
                   "poll_reply мусить умістити найбільший конверт із тегом відповіді");
    // q2: OTA-фетч нижче кладе туди лише "ch=<u16>" (≤8 Б), але POLL-цикл тепер
    // може нести "cmd=" + UUID_STR_LEN — спільний буфер тому розмірений під
    // більшого споживача.
    char q1[24], q2[UUID_STR_LEN + 5];
    // [SEC.38] MAC запиту — Rails без нього відповідає 4.01, тож Queen, що не
    // може його порахувати, запиту не шле зовсім (`pull_mac.h`).
    char qm[PULL_MAC_QUERY_LEN + 1u];
    char qn[PULL_MAC_NONCE_QUERY_LEN + 1u]; // [FW.60] nonce кожного запиту (pull_mac.h)

    for (uint8_t i = 0; i < QUEEN_POLL_MAX_PER_FLUSH; i++) {
        HAL_IWDG_Refresh(&hiwdg);
        // fw= несе повністю зібраний contract-id (0 після ребуту): Rails
        // звіряє з pending_firmware_id — спостережене підтвердження доставки.
        snprintf(q1, sizeof q1, "fw=%lu", (unsigned long)g_ota_delivered_fw_id);
        // [FW.63] cmd= несе токен останньої успішно обробленої CMD (порожньо
        // одразу після ребуту/якщо ще нічого не оброблено — Rails тоді просто
        // не знаходить .status_sent-збіг і безпечно не робить нічого).
        const char *q2_ptr = NULL;
        if (g_last_acked_cmd_token[0] != '\0') {
            snprintf(q2, sizeof q2, "cmd=%s", g_last_acked_cmd_token);
            q2_ptr = q2;
        }
        coap_mid++;
        Queen_Poll_Nonce(qn);
        if (!Pull_Mac_Query(coap_key, "poll", queen_uid, coap_mid, q1, q2_ptr, qn, qm)) return;
        uint16_t pdu_len = Coap_Build_Get(poll_pdu, sizeof poll_pdu, coap_mid,
                                          "poll", queen_uid, q1, q2_ptr, qn, qm);
        if (pdu_len == 0u) return;

        UartAtIo io = { HAL_GetTick() + COAP_CONV_BUDGET_MS };
        Sim7070Io m = { Uart_At_Source, Uart_At_Sink, &io };
        uint16_t reply_len = Sim7070_Udp_Fetch(&m, &at_engine_state,
                                               coap_server_ip, COAP_SERVER_PORT,
                                               poll_pdu, pdu_len,
                                               poll_reply, sizeof poll_reply);
        if (reply_len == 0u) return; // транспорт мовчить — наступний флаш

        const uint8_t *envelope = NULL;
        uint16_t env_len = 0;
        if (!Coap_Reply_Extract_Payload(poll_reply, reply_len, coap_mid,
                                        &envelope, &env_len)) return; // 4.04/RST
        if (env_len == 0u) return;
        // [FW.60 ⚖️ 2026-10-09] Тег відповіді — до розшифрування: без нього зміна IV
        // переписувала б час і OTA-hint, а стару відповідь можна було б повторити.
        // Чужий тег = транспортний збій: наступний флаш спитає знову.
        if (!Pull_Mac_Reply_Verify(coap_key, qm, envelope, &env_len)) {
            Queen_Count_Reply_Tag_Reject();
            return;
        }

        // poll_reply — наш буфер: const знімається легально (decrypt читає
        // envelope, пише в cmd_decrypt_buf; CBC→ECB restore всередині).
        if (!Handle_CoAP_Command((uint8_t *)(uintptr_t)envelope, env_len)) break;
    }

    if (!g_ota_fetch_pending) return;
    // [FW.60 ⚖️ делеговано 2026-10-09] Що тягнути, каже збирання, а не курсор: кожна
    // розмова бере наступний ВІДСУТНІЙ пакет від курсора, по колу (Ota_Fetch_Next_Missing,
    // ota_window.h). Відкинутий пакет (транзитна CRC тіла) лишає діру, і курсор
    // вертається до неї; зібраного вдруге не тягне.
    for (uint8_t f = 0; f < QUEEN_OTA_FETCH_PER_FLUSH; f++) {
        const uint16_t ch = Ota_Fetch_Next_Missing(
            g_ota_fetch_next_ch, g_ota_fetch_total, OTA_SEAL_TRAILER_CHUNKS,
            Ota_Body_Complete(pending_ota_size, ota_chunk_bitmap, ota_chunks_received),
            ota_chunk_bitmap, seal_segments_received);
        if (ch >= g_ota_fetch_total) break; // нічого не бракує
        g_ota_fetch_next_ch = ch;
        HAL_IWDG_Refresh(&hiwdg);
        snprintf(q1, sizeof q1, "v=%lu", (unsigned long)g_ota_fetch_fw_id);
        snprintf(q2, sizeof q2, "ch=%u", (unsigned)g_ota_fetch_next_ch);
        coap_mid++;
        Queen_Poll_Nonce(qn);
        if (!Pull_Mac_Query(coap_key, "ota", queen_uid, coap_mid, q1, q2, qn, qm)) return;
        uint16_t pdu_len = Coap_Build_Get(poll_pdu, sizeof poll_pdu, coap_mid,
                                          "ota", queen_uid, q1, q2, qn, qm);
        if (pdu_len == 0u) return;

        UartAtIo io = { HAL_GetTick() + COAP_CONV_BUDGET_MS };
        Sim7070Io m = { Uart_At_Source, Uart_At_Sink, &io };
        uint16_t reply_len = Sim7070_Udp_Fetch(&m, &at_engine_state,
                                               coap_server_ip, COAP_SERVER_PORT,
                                               poll_pdu, pdu_len,
                                               poll_reply, sizeof poll_reply);
        if (reply_len == 0u) return; // докачаємо наступним флашем (курсор стоїть)

        const uint8_t *envelope = NULL;
        uint16_t env_len = 0;
        if (!Coap_Reply_Extract_Payload(poll_reply, reply_len, coap_mid,
                                        &envelope, &env_len)) {
            // 4.xx — сервер відмовив по суті (кампанію знято сторожем ARCH.59 чи
            // доставлено; пакунки ще не прогріто): pending гасне, а живу кампанію
            // наступний hint увімкне знову. Без цього знята кампанія коштувала б
            // розмову щофлашу довіку. Решта (RST · чужий ACK · формат) — транспорт.
            if (Coap_Reply_Client_Error(poll_reply, reply_len, coap_mid)) g_ota_fetch_pending = 0;
            return;
        }
        if (env_len == 0u) return;
        if (!Pull_Mac_Reply_Verify(coap_key, qm, envelope, &env_len)) { // курсор стоїть
            Queen_Count_Reply_Tag_Reject();
            return;
        }
        (void)Handle_CoAP_Command((uint8_t *)(uintptr_t)envelope, env_len);
        g_ota_fetch_next_ch++;
    }
    // Доставлено = ЗІБРАНО: тіло й увесь трейлер цієї кампанії. Не «вікно живе»: вікно —
    // стан проповіді Солдатам, а не збирання, і гасне, щойно тіло відлунало, — тоді
    // доставку не оголошено б ніколи (хибний FAILED сторожа), а живе вікно з неповним
    // трейлером оголошувало б успіх без печатки.
    if (Ota_Campaign_Delivered(g_ota_assembly_fw_id, g_ota_fetch_fw_id,
                               Ota_Body_Complete(pending_ota_size, ota_chunk_bitmap,
                                                 ota_chunks_received),
                               seal_segments_received)) {
        g_ota_delivered_fw_id = g_ota_fetch_fw_id;
        g_ota_fetch_pending   = 0;
    }
}

// =========================================================================
// [FW.1 + ARCH.42 Variant B, 2026-05-23] ЗАВАНТАЖЕННЯ LoRa AES-128 КЛЮЧА
// З PROTECTED FLASH SECTOR
// =========================================================================
// Формат Flash-регіону на FLASH_KEY_ADDR (0x0803E000) — post-ARCH.42:
//   [0] FLASH_KEY_MAGIC (0x4B45594C = "KEYL") — маркер LoRa-ключа
//   [1..4] aes_key[0..3] — 4 × uint32_t = 128 bits LoRa AES-128 key
// Загальний розмір регіону = 4 + 16 = 20 байт (було 4 + 32 = 36 для AES-256).
// CoAP AES-256 ключ для Queen↔Rails — окремий FLASH_COAP_KEY_ADDR slot (Load_CoAP_Key @boot).
//
// Якщо magic відсутній або ключ нульовий — пристрій не provisioned,
// Error_Handler() викликає software reset. Пристрій не може працювати
// без валідного ключа (BLOCKER-1 mitigation).
//
// Записується при Factory Flashing через SWD — factory:execute: `-e` сторінки
//   ключів + `-w32` цілими doubleword-ами (docs/03_06 §2, STEP 2 d).
// Ключ деривується на backend: HKDF-SHA256(master_key, device_uid, "silken-aes-128-lora-key") [post-ARCH.42]
// Див. docs/03_06 §2 для повного протоколу.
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

// =========================================================================
// [ARCH.42 — закриває давній TODO] ЗАВАНТАЖЕННЯ CoAP AES-256 КЛЮЧА
// =========================================================================
// CommandBuilder (бекенд) ВЖЕ пише [KEYC][32B] на FLASH_COAP_KEY_ADDR для
// шлюзів — а прошивка досі не читала: coap_key лишався нулями, і жоден
// батч фабрично прошитої Королеви бекенд не зміг би розшифрувати.
// М'який fallback (НЕ Error_Handler, на відміну від LoRa-ключа): dev/sim
// плати без KEYC живуть як раніше; виявлення — бекендова decrypt-метрика.
static void Load_CoAP_Key(void)
{
    const uint32_t *flash_ptr = (const uint32_t *)FLASH_COAP_KEY_ADDR;
    if (flash_ptr[0] != FLASH_COAP_KEY_MAGIC) return;  // не прошито — нулі лишаються
    uint32_t key_or = 0;
    for (int i = 0; i < FLASH_COAP_KEY_WORDS; i++) key_or |= flash_ptr[1 + i];
    if (key_or == 0) return;                           // битий provisioning
    for (int i = 0; i < FLASH_COAP_KEY_WORDS; i++) coap_key[i] = flash_ptr[1 + i];
}

// =========================================================================
// [L1 QATT] ЗАВАНТАЖЕННЯ Ed25519-СІМ'Ї ГОЛОСУ КОРОЛЕВИ
// =========================================================================
// [EDSK][seed:32] @ FLASH_ED25519_SEED_ADDR. Word→BE-байти РІВНО як
// Load_Lorenz_Seed (FW.30-конвенція): CommandBuilder пише hex-слова через
// `-w32`, тож на LE Cortex-M4 наївний memcpy перевернув би кожне слово —
// і деривований pubkey не зійшовся б із зареєстрованим на бекенді.
// crypto_ed25519_key_pair ВИТИРАЄ seed-копію (контракт Monocypher) —
// Flash недоторканий. Magic відсутній → ready = 0 → Flush шле
// legacy-формат: старий флот не ламається ні на байт.
static void Load_Ed25519_Seed(void)
{
    const uint32_t *flash_ptr = (const uint32_t *)FLASH_ED25519_SEED_ADDR;
    if (flash_ptr[0] != FLASH_ED25519_SEED_MAGIC) return;

    uint32_t seed_or = 0;
    for (int i = 0; i < FLASH_ED25519_SEED_WORDS; i++) seed_or |= flash_ptr[1 + i];
    if (seed_or == 0) return;                          // битий provisioning

    uint8_t seed[32];
    for (int i = 0; i < FLASH_ED25519_SEED_WORDS; i++) {
        uint32_t word = flash_ptr[1 + i];
        seed[i * 4 + 0] = (uint8_t)(word >> 24);
        seed[i * 4 + 1] = (uint8_t)(word >> 16);
        seed[i * 4 + 2] = (uint8_t)(word >> 8);
        seed[i * 4 + 3] = (uint8_t)(word & 0xFFu);
    }

    crypto_ed25519_key_pair(ed25519_secret, ed25519_pub, seed);  // seed wiped тут
    ed25519_ready = 1;
}

// =========================================================================
// ІНІЦІАЛІЗАЦІЯ КРИПТОГРАФІЇ
// =========================================================================
static void MX_CRYP_Init(void)
{
  hcryp.Instance = AES;
  hcryp.Init.DataType = CRYP_DATATYPE_32B;
  // Post-ARCH.42 Variant B (2026-05-23): LoRa-канал на AES-128 (вибір; SE = SE050 — 03_05 §3.7).
  // CoAP-канал (Queen→Rails) залишається AES-256-CBC — динамічна re-init в
  // Flush_Cache_To_Rails на CRYP_KEYSIZE_256B + coap_key, потім restore назад.
  hcryp.Init.KeySize = CRYP_KEYSIZE_128B;
  hcryp.Init.pKey = aes_key;              // LoRa AES-128 (4 × uint32_t = 16 bytes)
  // ECB для LoRa-трафіку між Королевою та Солдатами (одиночні 16-байтні блоки).
  // Батч до сервера шифрується CBC динамічно в Flush_Cache_To_Rails (з coap_key),
  // команди від сервера дешифруються CBC динамічно в Handle_CoAP_Command (з coap_key),
  // після чого CRYP відновлюється до ECB + KeySize_128B + aes_key (SEC.8 Restoration).
  // FW.2 target — `CRYP_AES_CCM` 24B packet + 8B MIC (потребує hardware bench).
  hcryp.Init.Algorithm = CRYP_AES_ECB;
  HAL_CRYP_Init(&hcryp);
}

// ============================================================================
// [FW.2 / ARCH.42 Variant B] AES-128-CCM 30-byte LoRa packet (wire-rev2.1) — freeze-contract
// ============================================================================
// Замкнено (`#define FW2_CCM_ENABLED 0`) до bench-атестації CCM-двигуна на
// кремнії. Host-тести у `firmware/test/test_ccm.c` верифікують через mock
// HAL CCM (libcrypto-backed, той самий двофазний WL-shape — lora_ccm.h;
// F4-стильних HAL_CRYPEx_AESCCM_Encrypt/Decrypt у WL-HAL НЕ існує).
//
// РОЛЬ ЦІЄЇ ФУНКЦІЇ (post-2026-07-03, інверсія довіри wire-rev2):
// hot path Королеви CCM-кадри НЕ розшифровує — DID/FC читаються з
// cleartext-AAD, сирий пакет їде бекенду записом air+1, MIC верифікує Rails
// per-DID ключем (`process_ccm_chunk`; per-device ключі несумісні з
// decrypt-на-Королеві — 03_05 §3.1). Queen_Parse_CCM_LoRa_Packet лишається
// для (а) bench-атестації RX-тракту на кремнії, (б) епохи спільного
// транзит-ключа як опційний ранній валідатор — обидва поза hot path.
//
// SSOT для packet layout та packing helpers — `firmware/common/lora_ccm.h`.
// (FW2_CCM_ENABLED визначений угорі, біля LORA_RX_INFINITE — його споживає
// весь RX/CIFO/flush-тракт, не лише ця секція.)
#include "../common/lora_ccm.h"

#if FW2_CCM_ENABLED || defined(HAL_MOCK_CCM_ENABLED)
// Reconfigure hcryp для CCM-режиму (LoRa decrypt) — WL-істинний двофазний
// флоу: нонс усередині B0, AAD окремо, Size у БАЙТАХ, DataType=8B.
// Після завершення — MX_CRYP_Restore_From_CCM() (ECB + без висячих B0/Header).
static void MX_CRYP_Init_CCM_Decrypt(uint32_t *b0_4w, uint32_t *aad_2w)
{
    hcryp.Init.Algorithm       = CRYP_AES_CCM;
    hcryp.Init.DataType        = CRYP_DATATYPE_8B;
    hcryp.Init.B0              = b0_4w;
    hcryp.Init.Header          = aad_2w;
    hcryp.Init.HeaderSize      = FW2_CCM_AAD_LEN;
    hcryp.Init.DataWidthUnit   = CRYP_DATAWIDTHUNIT_BYTE;
    hcryp.Init.HeaderWidthUnit = CRYP_HEADERWIDTHUNIT_BYTE;
    HAL_CRYP_Init(&hcryp);
}

// Гігієна після CCM (дзеркало Солдата): width-unit'и назад у WORD — ECB/CBC
// шляхи Королеви рахують Size у словах; B0/Header жили на стеку викликача.
static void MX_CRYP_Restore_From_CCM(void)
{
    hcryp.Init.B0              = NULL;
    hcryp.Init.Header          = NULL;
    hcryp.Init.HeaderSize      = 0;
    hcryp.Init.DataWidthUnit   = CRYP_DATAWIDTHUNIT_WORD;
    hcryp.Init.HeaderWidthUnit = CRYP_HEADERWIDTHUNIT_WORD;
    MX_CRYP_Init();
}

// Розшифрувати 30-байтний CCM LoRa-пакет (wire-rev2.1) від Солдата.
// Повертає HAL_OK і заповнює:
//   *out_did, *out_fc           — з відкритого AAD (DID + FC24)
//   out_sensor[14]              — розшифрований сенсорний payload
// (gossip-байт AAD[4] Королеві не потрібен — вона має власний LTE-час;
//  він адресований Солдатам-сусідам і їде у CoAP-chunk як є.)
// WL-флоу: HAL тег НЕ звіряє — payload-фаза + тег-фаза, а вирок виносить
// константна звірка Fw2_Ccm_Tag_Equal тут. MIC не б'ється / формат кривий /
// HAL захрип → HAL_ERROR; ловець зобов'язаний дропнути пакет.
//
// Монотонність FC тут НЕ перевіряється: повтор відкидає Rails — ковзне вікно на
// (DID, епоха ключа) без строку давності (`CcmReplayWindow`, docs/00_07 SEC.40).
// Queen-side dedup через `recent_mesh_dids` — майбутня ітерація при LoRa-штормах.
int Queen_Parse_CCM_LoRa_Packet(const uint8_t in_packet[FW2_CCM_AIR_PACKET_LEN],
                                uint32_t *out_did, uint32_t *out_fc,
                                uint8_t out_sensor[FW2_CCM_PLAINTEXT_LEN])
{
    if (!in_packet || !out_did || !out_fc || !out_sensor) return HAL_ERROR;

    uint32_t did =
        ((uint32_t)in_packet[0] << 24) | ((uint32_t)in_packet[1] << 16) |
        ((uint32_t)in_packet[2] << 8)  | (uint32_t)in_packet[3];
    uint8_t  gossip = in_packet[4];
    uint32_t fc =
        ((uint32_t)in_packet[5] << 16) | ((uint32_t)in_packet[6] << 8) |
        (uint32_t)in_packet[7];

    // Word-aligned плоть — CRYP HAL споживає uint32_t*. Розмір — заокруглення
    // ВГОРУ до слова (rev2.1: PT=14 Б → 4 слова; /4 зрізав би EMA-хвіст).
    uint32_t b0_w[FW2_CCM_B0_LEN / 4];
    uint32_t aad_w[FW2_CCM_AAD_LEN / 4];
    uint32_t ct_w[(FW2_CCM_PLAINTEXT_LEN + 3u) / 4];
    uint32_t pt_w[(FW2_CCM_PLAINTEXT_LEN + 3u) / 4];
    uint32_t tag_w[4]; // 16B: WL HAL пише повний блок, MIC = перші 8 байт
    Build_CCM_AAD(did, gossip, fc, (uint8_t *)aad_w);
    Build_CCM_B0(did, fc, (uint8_t *)b0_w);
    memcpy(ct_w, &in_packet[FW2_CCM_AAD_LEN], FW2_CCM_PLAINTEXT_LEN);

    MX_CRYP_Init_CCM_Decrypt(b0_w, aad_w);
    int status = HAL_CRYP_Decrypt(&hcryp, ct_w, FW2_CCM_PLAINTEXT_LEN, pt_w, 1000);
    if (status == HAL_OK) {
        status = HAL_CRYPEx_AESCCM_GenerateAuthTAG(&hcryp, tag_w, 1000);
    }
    MX_CRYP_Restore_From_CCM(); // ECB назад: LoRa control-frames чекають свого ключа.

    if (status != HAL_OK) return HAL_ERROR;

    // Вирок MIC — константним часом, проти wire-байтів 22..29 (rev2.1).
    if (!Fw2_Ccm_Tag_Equal((const uint8_t *)tag_w,
                           &in_packet[FW2_CCM_AAD_LEN + FW2_CCM_PLAINTEXT_LEN]))
        return HAL_ERROR;

    memcpy(out_sensor, pt_w, FW2_CCM_PLAINTEXT_LEN);
    *out_did = did;
    *out_fc  = fc;
    return HAL_OK;
}
#endif // FW2_CCM_ENABLED || HAL_MOCK_CCM_ENABLED

// =========================================================================
// [PLAN 2.6] INDEPENDENT WATCHDOG (IWDG) — AUTO-RECOVERY FROM HANG
// =========================================================================
// Без Сторожового Пса Королева може зависнути назавжди при HardFault або
// глухому AT-діалозі з SIM7070G. Солдат вже давно під охороною (~26 с);
// тепер і Королева отримує рівноцінного варту.
// Формула таймауту: (Reload × Prescaler) / LSI = (3328 × 256) / 32000 ≈ 26.6 с.
static void MX_IWDG_Init(void)
{
  hiwdg.Instance = IWDG;
  hiwdg.Init.Prescaler = IWDG_PRESCALER_256;  // LSI 32 kHz / 256 = 125 Hz tick
  hiwdg.Init.Window = IWDG_WINDOW_DISABLE;
  hiwdg.Init.Reload = 3328;                    // 3328 / 125 ≈ 26.6 sec timeout
  if (HAL_IWDG_Init(&hiwdg) != HAL_OK) {
    Error_Handler();
  }
}

// =========================================================================
// [FW.20] СИНХРОНІЗАЦІЯ ЧАСУ: ЗАСТОСУВАННЯ СЕРВЕРНОГО ЧАСУ + LoRa-МАЯК
// =========================================================================
// Apply_Server_Time зберігає UTC-секунди від сервера (єдине джерело істини)
// у volatile-кеш + запам'ятовує HAL_GetTick() в момент синхронізації, щоб
// Get_Current_Unix_Ts міг екстраполювати скільки секунд минуло від
// останнього серверного downlink.
//
// Бекенд CoapEncryption обгортає КОЖЕН downlink у [0x9C][ts_be:4] envelope —
// це відбувається на кожному CoAP-роздтрипі (актуатор-команда, OTA-чанк, ping
// тощо), тому queen_unix_ts оновлюється з періодичністю хвилин у нормальному
// режимі.
static void Apply_Server_Time(uint32_t server_unix_ts)
{
    queen_unix_ts            = server_unix_ts;
    queen_unix_ts_local_tick = HAL_GetTick();
}

// Поточні UTC-секунди = остання синхронізація + локальні tick'и, що минули.
// Повертає 0 (ще не синхронізовано) якщо Apply_Server_Time не викликався.
// HAL_GetTick розгортається кожні ~49.7 діб; різниця uint32, тому overflow
// неявно безпечний для розрахунку дельти.
static uint32_t Get_Current_Unix_Ts(void)
{
    if (queen_unix_ts == 0) return 0;
    uint32_t elapsed_ms = HAL_GetTick() - queen_unix_ts_local_tick;
    return queen_unix_ts + (elapsed_ms / 1000U);
}

// Транслюємо 16-байтний маяк синхронізації часу через LoRa (ECB-encrypted),
// макет відкритого тексту:
//   [0x9C][unix_ts_be:u32][резерв:0×4][AUTH|TTL][магія 'B'][pad:0×5]
// Придушено якщо queen_unix_ts == 0 (щоб не навчати Солдатів хибній епосі
// до нашого першого CoAP-роздтрипа). Кожен маяк коштує ≈ 165 мс ефірного часу
// (16 Б @ SF9, `Lora_Phy_Time_On_Air_Ms`).
// [FW.61] Повертає 1, коли маяк сказано АБО казати нічого (ще не синхронізовано);
// 0 — коли його відклав лімітер робочого циклу (резерв маяка вичерпано).
static uint8_t Broadcast_Time_Beacon(void)
{
    uint32_t now = Get_Current_Unix_Ts();
    if (now == 0) return 1u;  // Ще не синхронізовано — нічого авторитетного транслювати
    const uint32_t air = Lora_Phy_Time_On_Air_Ms(LORA_PHY_PREAMBLE_SYMBOLS, 16u);
    if (!Tx_Duty_Allows(&g_tx_duty, HAL_GetTick(), air, TX_DUTY_BEACON)) return 0u;

    uint8_t plaintext[16] = {0};
    uint8_t ciphertext[16] = {0};

    plaintext[0] = BEACON_MARKER;
    plaintext[1] = (uint8_t)(now >> 24);
    plaintext[2] = (uint8_t)(now >> 16);
    plaintext[3] = (uint8_t)(now >> 8);
    plaintext[4] = (uint8_t)(now & 0xFFu);
#if ARCH26_TDMA_ENABLED
    // [ARCH.26 L2] Байти 5..8 — слот-розкладка синхронних вікон (03_02 §5а.2).
    Tdma_Pack_Beacon_Bytes(TDMA_PERIOD_MIN, TDMA_WINDOW_100MS,
                           TDMA_SLOT_COUNT, TDMA_PHASE_4S, &plaintext[5]);
#endif
    // при вимкненому ARCH26_TDMA_ENABLED байти 5..8 лишаються 0x00 = TDMA off
    // [FW.20-S2] Байт 9: біт 7 = authoritativeness (Королева=1), нижні 7
    // біт = TTL (BEACON_TTL=2 — Провідник несе на 1 хоп далі). Соціолог-
    // Солдат зчитує біт 7 у time_source_authoritative для mesh-арбітрації.
    plaintext[9]  = BEACON_BYTE9_AUTHORITATIVE;
    plaintext[10] = (uint8_t)BEACON_MAGIC_BYTE;
    // байти 11..15 = 0x00 (padding до 16-байтного AES-блоку)

    HAL_CRYP_Encrypt(&hcryp, (uint32_t*)plaintext, 4, (uint32_t*)ciphertext, 1000);
    Tx_Duty_Charge(&g_tx_duty, HAL_GetTick(), air);
    // Даємо PHY фізично випромінити пакет перед re-arm RX (ефір + запас).
    HAL_Delay(Lora_Phy_Send(ciphertext, 16, LORA_PHY_PREAMBLE_SYMBOLS));
    return 1u;
}

/* USER CODE END 4 */

/**
  * @brief  This function is executed in case of error occurrence.
  * @retval None
  */
void Error_Handler(void)
{
  /* USER CODE BEGIN Error_Handler_Debug */
  /* User can add his own implementation to report the HAL error return state */
  __disable_irq();
  while (1)
  {
  }
  /* USER CODE END Error_Handler_Debug */
}
