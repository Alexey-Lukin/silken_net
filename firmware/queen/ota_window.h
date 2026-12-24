// SPDX-License-Identifier: AGPL-3.0-or-later
#ifndef OTA_WINDOW_H
#define OTA_WINDOW_H

#include <stdint.h>
#include <string.h>
#include "../common/ota_rerequest_wire.h"   /* OTA_BODY_MAX_BYTES */
#include "../common/ota_seal_wire.h"   /* OTA_SEAL_ALL_RECEIVED — повна маска трейлера */
#include "../common/silken_crc.h"
#include "rx_route.h"                  /* OTA_MARKER */

// Скільки CoAP-чанків тіла тримає Королева — рівно на найдовшу кампанію, яку рій здатен добрати
// (OTA_BODY_MAX_BYTES), і ні чанка більше: ширший буфер — мертва статика, якої під CCM бюджет не
// вміщує (03_05 §2.1). Дзеркало в Rails — QUEEN_MAX_BYTECODE_CHUNKS; пару тримає спека диспетчера.
#define MAX_OTA_CHUNK_PAYLOAD 512u   // байт тіла в чанку — дзеркало OtaChunkable::CHUNK_SIZE
#define OTA_MAX_CHUNKS        2u
_Static_assert(OTA_MAX_CHUNKS == (OTA_BODY_MAX_BYTES + MAX_OTA_CHUNK_PAYLOAD - 1u) / MAX_OTA_CHUNK_PAYLOAD,
               "OTA_MAX_CHUNKS — рівно під найдовше тіло (ota_rerequest_wire.h)");
_Static_assert(OTA_MAX_CHUNKS <= 16u, "мапа прийнятих чанків — uint16_t");

// = =========================================================================
// 🕯️ Ota_Late_Trailer_Resurrects — воскресіння OTA-вікна запізнілою печаткою
// = =========================================================================
//
// [FW.52б, рішення founder 2026-06-12] Печатка (7 × 0x9B трейлер-блоків, FW.23 Ed25519) їде
// від Rails ОКРЕМИМИ CoAP-чанками — порядок відносно тіла не гарантований,
// а downlink-нагоди прив'язані до flush-циклів. Якщо тіло відлунало раніше,
// Королева слушно гасить вікно ([PLAN 2.5] — не проповідувати в пустоту),
// але БЕЗ цього предиката запізніла печатка лягала в пам'ять мовчки: тіло
// в RAM ціле, печатка зібрана, Солдати кричать re-request — а вікно мертве
// до повторного повного push з Rails (канон 03_02 §5.1.6 п.2).
//
// Предикат істинний рівно тоді, коли останній блок довершив трейлер
// (all_mask), вікно згасло, тіло повністю зібране (збірка idle: bitmap і
// лічильник нульові — інакше re-request міг би служити недозібране), і є
// що казати (pending_ota_size > 0). Тоді викликач воскрешає вікно одразу
// у фазу печатки — анти-проповідь збережена, re-request знову почутий.
//
// Pure: host-тести firmware/test/test_queen_logic.c. Викликач — 0x9B
// хендлер main.c (мутація стану там, рішення — тут, One-Home).
static inline uint8_t Ota_Late_Trailer_Resurrects(uint8_t  trailer_seg_mask,
                                                  uint8_t  trailer_all_mask,
                                                  uint8_t  window_active,
                                                  uint16_t body_size,
                                                  uint16_t assembly_bitmap,
                                                  uint16_t assembly_received)
{
    return (uint8_t)((trailer_seg_mask == trailer_all_mask) &&
                     (window_active == 0u) &&
                     (body_size > 0u) &&
                     (assembly_bitmap == 0u) &&
                     (assembly_received == 0u));
}

// =========================================================================
// 🧭 Збирання кампанії й курсор фетчу (⚖️ FW.60, делеговано 2026-10-09)
// =========================================================================
//
// Тіло зібране, коли розмір є, а мапа й лічильник обнулені завершенням (Ota_Body_Accept
// нижче обнуляє їх саме тоді). Стан липкий до світанку нової кампанії, а світанок
// робить лише зміна fw у хінті (Queen_Ota_Campaign_Dawn): кожна кампанія приходить
// після свого hint'а. Тому пакет тіла, що прийшов після завершення, — дубль тієї ж
// кампанії (повторний фетч), а не світанок: інакше він стирав би щойно зібране.
static inline uint8_t Ota_Body_Complete(uint16_t body_size, uint16_t assembly_bitmap,
                                        uint16_t assembly_received)
{
    return (uint8_t)(body_size > 0u && assembly_bitmap == 0u && assembly_received == 0u);
}

static inline uint8_t Ota_Body_Is_Duplicate(uint16_t body_size, uint16_t assembly_bitmap,
                                            uint16_t assembly_received, uint16_t chunk_bit)
{
    if (Ota_Body_Complete(body_size, assembly_bitmap, assembly_received)) return 1;
    return (uint8_t)((assembly_bitmap & chunk_bit) != 0u);
}

// Що тягнути наступним, каже збирання, а не курсор: перший пакет, якого бракує,
// починаючи з `from` і по колу. Пакети кампанії нумеровані, як їх видає
// OtaPackagerService: тіло (0..body_n−1), тоді trailer_n блоків печатки. Тіло, поки не
// зібране, — бітмап CoAP-чанків; печатка — маска трейлера. Відкинутий пакет (транзитна
// CRC тіла, блок печатки з номером поза межею) лишає діру, і курсор вертається до неї
// на наступному колі;
// зібране вдруге не тягнеться. Повертає fetch_total — бракує нічого.
// ⚠️ «Битий блок» трейлера діри не лишає: Королева приймає 0x9B за маркером і номером,
// цілісності блоку не звіряючи, тож спотворений блок лічиться прийнятим, а відкидає його
// вже Солдат печаткою (fail-closed — кампанія не пройде, а не пройде непідписаною).
// Межу повторів дає не лічильник, а сторож ARCH.59: знята кампанія відповідає 4.04, і
// викликач гасить pending (канон 03_02 §4а).
//
// Pure: host-тести firmware/test/test_queen_logic.c. Викликач — Queen_Poll_Downlink.
static inline uint16_t Ota_Fetch_Next_Missing(uint16_t from, uint16_t fetch_total,
                                              uint16_t trailer_n, uint8_t body_complete,
                                              uint16_t body_bitmap, uint8_t seal_mask)
{
    if (fetch_total <= trailer_n) return fetch_total;
    const uint16_t body_n = (uint16_t)(fetch_total - trailer_n);
    /* тіло, що не вміститься в буфер, не тягнемо зовсім: такої кампанії диспетчер не видає, а
     * тягнути те, що не ляже, крутилось би щофлашу до сторожа ARCH.59 */
    if (body_n > OTA_MAX_CHUNKS) return fetch_total;
    if (from >= fetch_total) from = 0;
    for (uint16_t k = 0; k < fetch_total; k++) {
        const uint16_t i = (uint16_t)((from + k) % fetch_total);
        if (i < body_n) {
            if (!body_complete && !(body_bitmap & (uint16_t)(1u << i))) return i;
        } else {
            const uint16_t s = (uint16_t)(i - body_n);
            if (s < 8u && !(seal_mask & (uint8_t)(1u << s))) return i;
        }
    }
    return fetch_total;
}

// Кампанію почато, коли hint несе НОВИЙ fw: той самий fw — повтор hint'а (курсор і
// збирання тримаються), нуль — не кампанія.
static inline uint8_t Ota_Hint_Starts_Campaign(uint32_t hint_fw, uint32_t fetch_fw)
{
    return (uint8_t)(hint_fw != 0u && hint_fw != fetch_fw);
}

// Доставлено — коли зібрано тіло й увесь трейлер САМЕ тієї кампанії, яку тягнемо.
// Збирання липке до світанку (Ota_Body_Complete вище), тож без звірки fw пропущений
// світанок оголосив би нову кампанію доставленою без жодного фетчу: Rails згасив би
// hint, а ліс прошивки не дістав би. Зі звіркою той самий збій мовчить — і сторож
// ARCH.59 чесно знімає кампанію як FAILED.
static inline uint8_t Ota_Campaign_Delivered(uint32_t assembly_fw, uint32_t fetch_fw,
                                             uint8_t body_complete, uint8_t seal_mask)
{
    return (uint8_t)(fetch_fw != 0u && assembly_fw == fetch_fw && body_complete &&
                     seal_mask == OTA_SEAL_ALL_RECEIVED);
}

// =========================================================================
// 📦 Тіло контракту в RAM: прийняти CoAP-чанк від Rails, віддати LoRa-блок Солдатові
// =========================================================================
//
// Стан статичний, тож файл включають рівно в одну одиницю трансляції образу (як
// lora_rx_ring.h): main.c і test_queen_logic.c ганяють той самий код, а не копію.
#define OTA_COAP_HEADER_SIZE  7      // [0x99][index:2][total:2][len:2]
#define OTA_CRC_SIZE          2      // CRC16-CCITT у хвості чанка
#define OTA_COAP_MIN_FRAME    (OTA_COAP_HEADER_SIZE + 1 + OTA_CRC_SIZE)

static uint8_t  pending_ota_bytecode[OTA_MAX_CHUNKS * MAX_OTA_CHUNK_PAYLOAD];
static uint16_t pending_ota_size = 0;           // найдальший зібраний байт
static uint16_t ota_total_expected_chunks = 0;  // total із заголовка чанка
static uint16_t ota_chunks_received = 0;
static uint16_t ota_chunk_bitmap = 0;           // повтор чанка не лічиться вдруге: вікно не відкриється з діркою

typedef enum {
    OTA_CHUNK_REJECTED = 0,  // кривий, битий чи не вміщається: буфера не торкнулись
    OTA_CHUNK_STORED,
    OTA_CHUNK_DUPLICATE,     // уже є; після завершення тіла — будь-який (Ota_Body_Is_Duplicate)
    OTA_CHUNK_COMPLETED      // ліг, і тіло зібране
} OtaChunkOutcome;

// Кадр 0x99 без конверта часу (маркер звірив викликач), усе BE:
//   [0x99][index:2][total:2][len:2][bytecode:len][crc16:2]
// [FW.53] Довжина явна: вгадана з CBC-вирівнювання, вона обрізала хвіст кожного чанка. CRC16 —
// над заголовком і байткодом, дзеркало OtaPackagerService.crc16_ccitt: біт, що збрехав у
// LTE чи Starlink, гине тут, а не у Flash Солдата.
static inline OtaChunkOutcome Ota_Body_Accept(const uint8_t *frame, uint16_t avail)
{
    if (avail < OTA_COAP_MIN_FRAME) return OTA_CHUNK_REJECTED;

    const uint16_t index = (uint16_t)(((uint16_t)frame[1] << 8) | frame[2]);
    const uint16_t total = (uint16_t)(((uint16_t)frame[3] << 8) | frame[4]);
    const uint16_t len   = (uint16_t)(((uint16_t)frame[5] << 8) | frame[6]);
    if (total > OTA_MAX_CHUNKS || index >= total) return OTA_CHUNK_REJECTED;   // і total = 0
    if (len == 0u || len > MAX_OTA_CHUNK_PAYLOAD) return OTA_CHUNK_REJECTED;

    const uint32_t crc_at = (uint32_t)OTA_COAP_HEADER_SIZE + len;
    if (crc_at + OTA_CRC_SIZE > avail) return OTA_CHUNK_REJECTED;   // len бреше за межі розшифрованого
    const uint16_t crc = (uint16_t)(((uint16_t)frame[crc_at] << 8) | frame[crc_at + 1u]);
    if (Silken_Crc16_Ccitt(frame, (uint16_t)crc_at) != crc) return OTA_CHUNK_REJECTED;

    const uint32_t offset = (uint32_t)index * MAX_OTA_CHUNK_PAYLOAD;
    if (offset + len > sizeof(pending_ota_bytecode)) return OTA_CHUNK_REJECTED;

    const uint16_t chunk_bit = (uint16_t)(1u << index);
    if (Ota_Body_Is_Duplicate(pending_ota_size, ota_chunk_bitmap, ota_chunks_received, chunk_bit)) {
        return OTA_CHUNK_DUPLICATE;
    }

    memcpy(&pending_ota_bytecode[offset], &frame[OTA_COAP_HEADER_SIZE], len);
    ota_total_expected_chunks = total;
    ota_chunk_bitmap |= chunk_bit;
    ota_chunks_received++;
    if (offset + len > pending_ota_size) pending_ota_size = (uint16_t)(offset + len);
    if (ota_chunks_received < ota_total_expected_chunks) return OTA_CHUNK_STORED;

    ota_chunks_received = 0;         // нуль мапи й лічильника за ненульового розміру —
    ota_total_expected_chunks = 0;   // мітка «тіло зібране» (Ota_Body_Complete)
    ota_chunk_bitmap = 0;
    return OTA_CHUNK_COMPLETED;
}

// [FW.27 · FW.68] Один LoRa-блок тіла: [0x99][idx:2 BE][total:2 BE][≤ 11 Б байткоду]. Його
// стріляють і глобальний курсор, і адресний борг — одна розкладка. 0 — індекс поза зібраним.
static inline uint8_t Queen_Ota_Body_Block(uint16_t idx, uint8_t out[16])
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
// 🕯️ Печатка в RAM: сім готових LoRa-блоків трейлера
// =========================================================================
//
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
static uint8_t pending_ota_seal_chunks[OTA_SEAL_TRAILER_CHUNKS][16];
static uint8_t seal_segments_received = 0;

// Кладе блок (маркер і 16 байт звірив викликач). 1 — саме він довершив трейлер. Трейлер тримається до
// світанку наступної кампанії, тож дубль повного — 0: він не воскрешає вже промовлене вікно.
static inline uint8_t Ota_Seal_Accept(const uint8_t *block)
{
    const uint16_t seg = (uint16_t)(((uint16_t)block[1] << 8) | block[2]);
    if (seg < 1u || seg > OTA_SEAL_TRAILER_CHUNKS) return 0;
    const uint8_t was_complete = (uint8_t)(seal_segments_received == OTA_SEAL_ALL_RECEIVED);
    memcpy(pending_ota_seal_chunks[seg - 1u], block, 16);
    seal_segments_received |= (uint8_t)(1u << (seg - 1u));
    return (uint8_t)(!was_complete && seal_segments_received == OTA_SEAL_ALL_RECEIVED);
}

#endif // OTA_WINDOW_H
