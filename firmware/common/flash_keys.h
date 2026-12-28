// SPDX-License-Identifier: AGPL-3.0-or-later
/*
 * flash_keys.h — [FW.1 · SEC.11 · FW.2 (в) · ARCH.27 · ARCH.42] слоти ключів у Protected Flash:
 *                розкладка обох вузлів і єдиний читач.
 *
 * Слот — [магія:4][слова]. Пише його завод (FactoryFlashing::CommandBuilder, `-w32`), тож слово у Flash —
 * те саме число, що в його транскрипті. Ключ AES — слова, і в блок він іде як є. Сімʼя (K_seed, Ed25519) і
 * публічний ключ печатки — байти, старший уперед (FW.30): memcpy на LE Cortex-M4 перевернув би кожне слово,
 * і печатка не зійшлася б ніколи — тихий вічний REJECT.
 *
 * Порожній слот — стерта сторінка, чужа магія або самі нулі (провіжн, що обірвався). Що тоді робити, вирішує
 * викликач: без KEYL плата скидається, без KEYB Солдат живе на ключі сесії, решта лишає «немає».
 *
 * Читач бере вказівник на слот, а не адресу, тож host-тести ганяють цей самий код і цю розкладку на словах,
 * які пише конвеєр: test_soldier_logic.c · test_queen_logic.c · test_ota_seal.c ⟷ command_builder_spec.rb.
 * Канон — docs/03_06 §2–§4, модель двох ключів — 03_05 §3.1.
 */
#ifndef SILKEN_FLASH_KEYS_H
#define SILKEN_FLASH_KEYS_H

#include <stdint.h>

/* ── Сторінка 124: ключі самого вузла ──────────────────────────────────────── */
#define FLASH_KEY_ADDR            0x0803E000UL
#define FLASH_KEY_WORDS           4             /* AES-128 LoRa (ARCH.42): Солдат — ключ сесії, Королева — значення KEYB */
#define FLASH_KEY_MAGIC           0x4B45594CUL  /* "KEYL" */

/* Солдат. K_seed пише завод, а прошивка не читає (00_07 FW.2, крок 6); роль — одне слово-магія без ключа. */
#define FLASH_SEED_ADDR           (FLASH_KEY_ADDR + 20)
#define FLASH_SEED_WORDS          8
#define FLASH_SEED_MAGIC          0x4C534544UL  /* "LSED" */
#define FLASH_ROLE_ADDR           (FLASH_KEY_ADDR + 56)
#define ROLE_SOLDIER_MAGIC        0x534F4C44UL  /* "SOLD" — звичайний Солдат-датчик */
#define ROLE_PROVISIONER_MAGIC    0x50524F56UL  /* "PROV" — Провідник (ARCH.26) */
#define ROLE_SOLDIER              0
#define ROLE_PROVISIONER          1

/* Королева. Ключ магістралі CoAP і сімʼя її голосу (L1 QATT): її ГЕНЕРУЄ фабричний хост, не HKDF від
 * майстра, — інакше зламаний бекенд підробляв би підпис, від якого рунг L1 і захищає (05_02). */
#define FLASH_COAP_KEY_ADDR       0x0803E040UL
#define FLASH_COAP_KEY_WORDS      8             /* AES-256 */
#define FLASH_COAP_KEY_MAGIC      0x4B455943UL  /* "KEYC" */
#define FLASH_ED25519_SEED_ADDR   0x0803E064UL
#define FLASH_ED25519_SEED_WORDS  8
#define FLASH_ED25519_SEED_MAGIC  0x4544534BUL  /* "EDSK" */

/* ── Сторінка 125 Солдата: належність до кластера (KPUB + KEYB) ─────────────
 * Переїзд дерева між кластерами стирає/пише ЛИШЕ її, per-device identity (стор. 124) живе.
 *
 * ⚖️ [FW.23, founder 2026-10-05/06] ПУБЛІЧНИЙ Ed25519-ключ печатки OTA кластера. Окрема
 * Protected Flash сторінка 125 (0x0803E800, одразу після per-device key-сторінки 124),
 * бо ключ — per-КЛАСТЕР, тоді як LoRa AES-key — per-DEVICE: заміна стирає СВОЮ сторінку,
 * не чіпаючи per-device ключі. Сторінка 125 = канонічний «буфер росту key-блоку»
 * (03_01 §2.3). Factory Flashing пише публічний ключ пари, чий seed =
 * HKDF-SHA256(master, salt="cluster:<id>", info="silken-ota-ed25519-v1"); приватний
 * ключ вузла не покидає бекенд. Доти тут лежав симетричний K_ota (magic "KOTA"), і
 * витягнутий вузол підписував контракт для всього кластера; новий magic — версія
 * формату: стара прошивка не прочитає ключ як K_ota, нова — K_ota як ключ.
 * Якщо magic відсутній — ota_seal_pubkey_valid=0: вузол НЕ застосує жоден OTA (fail-
 * safe — без ключа нема як довести походження). НЕ Error_Handler() (телеметрія
 * працює без нього). Канон: docs/03_06 §4. */
#define FLASH_OTA_KEY_ADDR        0x0803E800UL
#define FLASH_OTA_PUBKEY_WORDS    8
#define FLASH_OTA_PUBKEY_MAGIC    0x4B505542UL  /* "KPUB" */

/* [FW.2 гейт (в), двоключова модель] Ключ кластера (KEYB) — спільний AES-128 для ВСЬОГО, що не є
 * телеметрією/panic: downlink-broadcast Королеви (один TX на всіх → один ключ by construction) + uplink-
 * запити 0x55/0x56, які вона читає сама. Деривація — HKDF(master, "cluster:<id>",
 * "silken-aes-128-broadcast-key"), дзеркало HardwareKeyService.derive_broadcast_key; ротація = re-provision.
 * Зсув +40, не +36: KPUB займає 36 Б, а WL програмує Flash 64-бітними doubleword'ами — старт KEYB у другій
 * половині недописаного dw спричинив би ECC-fault при фабричному -w32. */
#define FLASH_BCAST_KEY_ADDR      (FLASH_OTA_KEY_ADDR + 40)
#define FLASH_BCAST_KEY_WORDS     4
#define FLASH_BCAST_KEY_MAGIC     0x4B455942UL  /* "KEYB" */

/* 1 — слот прошито: магія своя і хоч одне слово ненульове. */
static inline uint8_t Flash_Key_Present(const uint32_t *slot, uint32_t magic, uint32_t n_words)
{
    uint32_t any = 0;
    if (slot[0] != magic) return 0;
    for (uint32_t i = 0; i < n_words; i++) any |= slot[1u + i];
    return (uint8_t)(any != 0u);
}

/* Ключ AES словами. 1 — ліг у out; 0 — слот порожній, out не чіпали. */
static inline uint8_t Flash_Key_Read(const uint32_t *slot, uint32_t magic, uint32_t *out, uint32_t n_words)
{
    if (!Flash_Key_Present(slot, magic, n_words)) return 0;
    for (uint32_t i = 0; i < n_words; i++) out[i] = slot[1u + i];
    return 1;
}

/* Той самий ключ, а за порожнього слота — запасний. 1 — узято запасний. */
static inline uint8_t Flash_Key_Read_Or(const uint32_t *slot, uint32_t magic, const uint32_t *fallback,
                                        uint32_t *out, uint32_t n_words)
{
    if (Flash_Key_Read(slot, magic, out, n_words)) return 0;
    for (uint32_t i = 0; i < n_words; i++) out[i] = fallback[i];
    return 1;
}

/* Те саме байтами. Просто зі слота, без проміжної копії: решток сімені на стеку ніхто не витер би. */
static inline uint8_t Flash_Key_Read_Bytes(const uint32_t *slot, uint32_t magic, uint8_t *out, uint32_t n_words)
{
    if (!Flash_Key_Present(slot, magic, n_words)) return 0;
    for (uint32_t i = 0; i < n_words; i++) {
        const uint32_t word = slot[1u + i];
        out[4u * i]      = (uint8_t)(word >> 24);
        out[4u * i + 1u] = (uint8_t)(word >> 16);
        out[4u * i + 2u] = (uint8_t)(word >> 8);
        out[4u * i + 3u] = (uint8_t)word;
    }
    return 1;
}

/* Роль за словом слота. Усе, крім "PROV", — Солдат: непрошите чи зіпсоване слово не сміє ввімкнути
 * слабкому вузлові енергоголодне вухо Провідника. */
static inline uint8_t Flash_Node_Role(uint32_t role_word)
{
    return (role_word == ROLE_PROVISIONER_MAGIC) ? ROLE_PROVISIONER : ROLE_SOLDIER;
}

#endif /* SILKEN_FLASH_KEYS_H */
