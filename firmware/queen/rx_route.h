// SPDX-License-Identifier: AGPL-3.0-or-later
/*
 * rx_route.h — [FW.2 · FW.68] Маршрутизація вхідних LoRa-кадрів Королеви: чий кадр,
 *              чи є кому відповідати рефлексом, + CoAP-запис CCM-телеметрії
 *              (довжина похідна: air+1).
 *
 * Інверсія довіри wire-rev2 (2026-07-03): per-device CCM-ключі несумісні
 * з decrypt-на-Королеві (03_05 §3.1 — вона не тримає чужих ключів), тож
 * hot path НЕ розшифровує CCM-кадри. Демукс = cleartext DID з AAD;
 * сирий хвіст кадру їде бекенду як є, MIC верифікує Rails per-DID
 * (`TelemetryUnpackerService#process_ccm_chunk`). Королева тут — сліпий
 * кур'єр: цілісність її не стосується, вона лише додає RSSI-мітку прийому.
 *
 * Запис батча (довжина ПОХІДНА: air+1; rev2.1 = 31B — контракт
 * process_ccm_chunk; канон 03_05 §2.1 cross-ref):
 *   [0..3]       DID (= air 0..3, BE)
 *   [4]          |RSSI| (Queen-injected; бекенд читає як -chunk[4])
 *   [5..air]     air 4..кінець як є: gossip(1) ‖ FC24(3) ‖
 *                ciphertext(FW2_CCM_PLAINTEXT_LEN) ‖ MIC(8)
 *
 * Pure header (без HAL) — host-тести test_queen_rx_route.c ганяють ці
 * байти напряму, без mirror-дрейфу.
 */
#ifndef QUEEN_RX_ROUTE_H
#define QUEEN_RX_ROUTE_H

#include <stdint.h>
#include <string.h>
#include "../common/lora_ccm.h"
#include "../common/ota_seal_wire.h"
#include "../common/ttl_byte.h"
#include "../common/wall_time.h"   /* маркер і магія маяка часу */

/* [DID:4][|RSSI|:1][air-хвіст: air_len-4] — похідне від wire-контракту,
 * щоб зміна довжини кадру (rev2→rev2.1) не лишала тут статичного дрейфу. */
#define QUEEN_CCM_RECORD_LEN  (FW2_CCM_AIR_PACKET_LEN + 1u)

/* Класи вхідного ефіру. Розмір — єдиний чесний дискримінатор ДО
 * будь-якого декрипту: 16B = ECB-світ (телеметрія/control-frames — далі
 * розбирає існуючий маркер-каскад), FW2_CCM_AIR_PACKET_LEN = CCM-телеметрія
 * (blind-forward), решта = шум/чужий формат → мовчазний дроп (жодного
 * ECB-декрипту сміття — та сама контамінаційна пастка, що Soldier-RX guard). */
typedef enum {
    QUEEN_RX_CONTROL_16B = 0,  /* ECB-тракт: decrypt → маркерний каскад */
    QUEEN_RX_CCM_AIR,          /* wire-rev2.1: cleartext-DID демукс, без decrypt */
    QUEEN_RX_DROP              /* невідома довжина — не наш ефір */
} QueenRxClass;

static inline QueenRxClass Queen_Rx_Classify(uint16_t size) {
    if (size == 16u)                    return QUEEN_RX_CONTROL_16B;
    if (size == FW2_CCM_AIR_PACKET_LEN) return QUEEN_RX_CCM_AIR;
    return QUEEN_RX_DROP;
}

/* ── Рефлекс: за яким кадром стріляти ────────────────────────────────────
 * Постріл Королеви чутний лише у вусі, відкритому ≈ 500 мс після ВЛАСНОГО кадру Солдата
 * (03_02 §5), а поки вона передає, сама глуха. Тож постріл за кадром, після якого ніхто не
 * слухає, коштує двічі: борг, спроба команди чи чанк хвилі списані в порожнечу — і заглушено
 * кадр, що летить одразу за почутим (власна телеметрія ретранслятора, пара 0x57 з телеметрією).
 * Службові кадри (0x55 · 0x56 · 0x57) відсіює дренаж main.c — ДО рефлексу. */

/* Кадр із перших рук: байт 11 рівно такий, з яким його пакує автор. Ретрансляція (TTL менший),
 * зойк PANIC (більший) і кадр під чужим KEYB (після розшифрування — випадковий байт; 1 з 256
 * таки пройде) відповіді не дістають. */
static inline uint8_t Queen_Rx_First_Hand(const uint8_t p[16]) {
    return (uint8_t)(p[11] == Ttl_Byte_Pack(TTL_BYTE_ORIGIN, 0u));
}

/* Кадр, що чекав у рингу кінця флашу: вухо вже закрите. Поріг — вухо мінус ефір відповіді
 * (165 мс) із запасом; різниця тіків uint32 переживає переповнення. */
#define QUEEN_REFLEX_MAX_AGE_MS  300u
static inline uint8_t Queen_Reflex_In_Time(uint32_t heard_ms, uint32_t now_ms) {
    return (uint8_t)((uint32_t)(now_ms - heard_ms) <= QUEEN_REFLEX_MAX_AGE_MS);
}

/* ── Downlink іншої Королеви того самого кластера ────────────────────────
 * KEYB, канал, sync word та IQ у них спільні, тож маяк, чанк тіла й блок печатки сусідки
 * (і маяк, що його переніс Провідник) розшифровуються тут чисто. Це не голос дерева: у кеші він
 * став би фантомним DID, який Rails лічить підробкою, а в CCM-ері — хибним LEGACY_DROPS.
 * Стелі: магію має лише маяк, а чанк і печатку видає заголовок, тож дерево, чий DID сам є чинним
 * заголовком (≈ одне з пʼяти мільйонів), пропало б; кадр ІНШОГО кластера після розшифрування —
 * шум, якого тут не впізнати (в ECB-ері він лягає в кеш фантомом). */
#define OTA_MARKER            0x99    /* чанк тіла: [0x99][index:2][total:2][≤ 11 Б] */
#define QUEEN_OTA_BLOCKS_MAX  745u    /* чанків у повному буфері збирання — звіряє _Static_assert в ota_window.h */

static inline uint8_t Queen_Rx_Is_Downlink(const uint8_t p[16]) {
    if (p[0] == SILKEN_BEACON_MARKER) return (uint8_t)(p[10] == SILKEN_BEACON_MAGIC_BYTE);

    const uint16_t idx   = (uint16_t)(((uint16_t)p[1] << 8) | p[2]);
    const uint16_t total = (uint16_t)(((uint16_t)p[3] << 8) | p[4]);
    if (total == 0u || total > QUEEN_OTA_BLOCKS_MAX) return 0u;
    if (p[0] == OTA_MARKER)      return (uint8_t)(idx < total);
    if (p[0] == OTA_SEAL_MARKER) return (uint8_t)(idx >= 1u && idx <= OTA_SEAL_TRAILER_CHUNKS);
    return 0u;
}

/* Cleartext DID з AAD (байти 0..3 BE) — демукс без ключа. DID==0
 * зарезервовано: бекенд відкидає нульовий DID в обох ерах (ARCH.54), тож
 * air-кадр із нулем — спуф, і викликач зобов'язаний дропнути його ще тут
 * (process_ccm_chunk дропає теж — defense-in-depth, але батч-місце шкода). */
static inline uint32_t Queen_Ccm_Frame_Did(const uint8_t air[FW2_CCM_AIR_PACKET_LEN]) {
    return ((uint32_t)air[0] << 24) | ((uint32_t)air[1] << 16) |
           ((uint32_t)air[2] << 8)  | (uint32_t)air[3];
}

/* Запис для CoAP-батча (QUEEN_CCM_RECORD_LEN = air+1): DID ‖ |RSSI| ‖ air-хвіст незайманим.
 * |RSSI| — та сама конвенція, що 21B-legacy запис ((uint8_t)(-(int16_t)rssi):
 * -85 дБм → 85; int16-каст знімає UB на -128). MIC лишається над
 * оригінальними байтами — Королева їх не торкається. */
static inline void Queen_Ccm_Build_Record(const uint8_t air[FW2_CCM_AIR_PACKET_LEN],
                                          int8_t rssi,
                                          uint8_t out[QUEEN_CCM_RECORD_LEN]) {
    memcpy(&out[0], &air[0], 4);
    out[4] = (uint8_t)(-(int16_t)rssi);
    memcpy(&out[5], &air[4], FW2_CCM_AIR_PACKET_LEN - 4u);
}

/* Той самий запис, але з CIFO-слота: DID і air-хвіст (air 4..кінець)
 * зберігаються там нарізно (DID не дублюється у payload — 4B економії
 * на слот). Байт-еквівалентність обох білдерів доводить host-тест. */
static inline void Queen_Ccm_Build_Record_From_Cache(uint32_t did,
                                                     const uint8_t tail[FW2_CCM_AIR_PACKET_LEN - 4u],
                                                     int8_t rssi,
                                                     uint8_t out[QUEEN_CCM_RECORD_LEN]) {
    out[0] = (uint8_t)(did >> 24);
    out[1] = (uint8_t)(did >> 16);
    out[2] = (uint8_t)(did >> 8);
    out[3] = (uint8_t)(did);
    out[4] = (uint8_t)(-(int16_t)rssi);
    memcpy(&out[5], tail, FW2_CCM_AIR_PACKET_LEN - 4u);
}

#endif /* QUEEN_RX_ROUTE_H */
