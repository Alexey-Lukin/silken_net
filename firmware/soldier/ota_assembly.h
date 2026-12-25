// SPDX-License-Identifier: AGPL-3.0-or-later
/*
 * ota_assembly.h — [FW.23 · FW.27-B · FW.53 · FW.68 · SEC.20] збирання OTA-контракту на Солдаті.
 *
 * Тіло (0x99) і печатка (0x9B) приходять різними 16-байтними кадрами — по одному за пробудження, у
 * будь-якому порядку, з повторами й упереміш із чужими. Soldier_Ota_Accept кладе кадр на місце й
 * одразу питає вердикт: справжність — Ota_Seal_Try_Finalize (ota_seal.h), свіжість версії — приплив
 * (ota_antirollback.h). Викликачеві лишається тільки APPLY: запис сторінки, приплив, скид.
 *
 * Стан статичний, тож файл включають рівно в одну одиницю трансляції образу (як queen/ota_window.h):
 * main.c і test_soldier_logic.c ганяють той самий код, а не копію. Живе він у SRAM: STOP2 переживає,
 * скид — ні (docs/03_01 §2.3.1).
 */
#ifndef SILKEN_OTA_ASSEMBLY_H
#define SILKEN_OTA_ASSEMBLY_H

#include <stdint.h>
#include <string.h>

#include "../common/ota_seal.h"            // [FW.23] Ed25519-печатка OTA: розбір трейлера + вердикт
#include "../common/ota_rerequest_wire.h"  // [FW.27-B · FW.68] зойк 0x55: розкладка й будівники
#include "../common/ota_antirollback.h"    // [SEC.20] версійний anti-rollback приплив (Flash-KV 0x15)

// [FIX: AUDIT MISRA] Іменовані константи замість магічних чисел
#define OTA_MARKER                0x99       // Маркер OTA-пакета (перший байт)
#define OTA_HEADER_SIZE           5          // [0x99][index:2][total:2]
#define MIN_OTA_PACKET_SIZE       6          // OTA_HEADER_SIZE + 1 байт даних мінімум
// [FW.23] Трейлер печатки OTA (маркер 0x9B, 6 сегментів підпису + версія) — формат і
// константи живуть у ../common/ota_seal_wire.h, перевірка — у ../common/ota_seal.h.
#define OTA_MISMATCH_RESET_THRESHOLD 3       // [FW.53] N поспіль чужих total → відпустити мертву кампанію

// Буфер для збирання байт-коду по шматочках (OTA)
static uint8_t ota_buffer[1024];
static uint16_t ota_bytes_received = 0;
static uint16_t ota_total_chunks = 0;
static uint16_t ota_chunks_received = 0;
// Масив прапорців для захисту від дублікатів OTA
static uint8_t ota_chunk_received[256] = {0};

// [FW.27-B] Magic Re-Request: tick останнього прийнятого OTA-чанку.
// 0 = ніколи не чули OTA (чекаємо першої проповіді) — лишається маркером
// «вже чули»; саму тишу міряє ota_silent_wakeups (tick мертвий у STOP2).
static uint32_t ota_last_chunk_rx_tick = 0;

// [FW.27-B] Лічильник пробуджень із відкритим вухом БЕЗ нового OTA-слова.
// Скидається кожним прийнятим чанком (0x99/0x9B) і після відправленого
// зойку (даємо Королеві стільки ж часу на ретрансляцію). SRAM: переживає
// STOP2, гине разом із OTA-буфером при VBAT-loss — узгоджено.
static uint8_t ota_silent_wakeups = 0;
static uint8_t ota_rereq_backoff  = 0;   // [FW.68] зойк без відповіді подвоює паузу; новий блок — у нуль

// [FW.53] Сторожовий лічильник зміни кампанії: якщо Солдат
// застряг із недозібраною прошивкою (total=X), а Королева вже проповідує
// нову (total=Y), стара пам'ять блокувала б нове слово ДОВІКУ (reset був
// лише при завершенні збірки). N поспіль чужих total → жертовно стираємо
// стару незавершену кампанію і відкриваємось новій.
static uint8_t ota_total_mismatch_streak = 0;

// [FW.23] Ed25519-печатка OTA — 64-байтний підпис, що надходить після тіла прошивки
// у 7-ми 16-байтних LoRa-блоках з маркером 0x9B: seg 1..6 несуть підпис (11 байт на
// блок, seg 6 — 9 байт + PAD), seg 7 — version_id (BE). Бітмаска
// ota_seal_segments_received: біти 0..5 = печатка, біт 6 = версія. Усі 7 блоків
// (== OTA_SEAL_ALL_RECEIVED 0x7F) ⇒ є і підпис, і version_id, що входить у підписане.
static uint8_t  received_ota_seal[OTA_SEAL_SIG_BYTES] = {0};
static uint8_t  ota_seal_segments_received = 0;        // Bitmask seg 1..6 + version (біт 6)
static uint32_t received_ota_version = 0;              // [FW.23] version_id з seg_idx=7 (частина підписаного)

// [FW.23] Публічний Ed25519-ключ печатки OTA кластера (слот "KPUB", стор. 125).
// Завантажується з Protected Flash через Load_Ota_Seal_Pubkey() при boot.
// ota_seal_pubkey_valid==0 (не provisioned) ⇒ жоден OTA не застосовується (fail-safe).
static uint8_t  ota_seal_pubkey[OTA_SEAL_PUBKEY_BYTES] = {0};
static uint8_t  ota_seal_pubkey_valid = 0;

// [FW.23] Повне скидання збірки OTA — тіло, печатка, версія, лічильники.
// Єдине джерело: і deadlock-guard (чужий total), і відмова фіналізації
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

// Чанк тіла. 1 — ліг на своє місце; 0 — шум: короткий, чужий, повтор або поза межами.
static uint8_t Ota_Body_Chunk_Accept(const uint8_t *frame, uint16_t size, uint32_t now_ms)
{
    // [FIX: AUDIT] Перевірка мінімального розміру пакета (5 байт заголовок + 1 байт даних)
    if (size < MIN_OTA_PACKET_SIZE) return 0;

    // 16-bit big-endian index та total (5 байт заголовок: 1 маркер + 2 index + 2 total)
    uint16_t chunk_idx = (uint16_t)(((uint16_t)frame[1] << 8) | frame[2]);
    uint16_t incoming_total = (uint16_t)(((uint16_t)frame[3] << 8) | frame[4]);
    uint8_t chunk_size = (uint8_t)(size - OTA_HEADER_SIZE);

    // Номер не менший за власний total (total = 0 — теж такий) — шум: записаний, він зайняв би
    // місце справжнього чанка, і чесна кампанія дістала б REJECT. До лічби чужих total нижче:
    // та рахує кампанії, а не шум.
    if (chunk_idx >= incoming_total) return 0;

    // [FIX: AUDIT] Валідація: total_chunks не повинно змінюватися між пакетами.
    // [FW.53] ...але мертва кампанія не має права блокувати живу:
    // N поспіль чужих total → стираємо незавершену збірку (deadlock-захист).
    if (ota_total_chunks != 0 && incoming_total != ota_total_chunks) {
        if (++ota_total_mismatch_streak >= OTA_MISMATCH_RESET_THRESHOLD) {
            Reset_Ota_Assembly();  // [FW.23] повне скидання (вкл. version/streak)
        }
        return 0; // Цей чанк ігноруємо; наступні почнуть нову збірку
    }
    ota_total_mismatch_streak = 0;

    ota_total_chunks = incoming_total;

    // Явне приведення типів для розрахунку зміщення (MISRA C)
    uint32_t offset = (uint32_t)chunk_idx * (uint32_t)chunk_size;

    // [FIX: AUDIT CRITICAL] Повна перевірка меж:
    // 1. chunk_idx < 256 (розмір бітової карти)
    // 2. Не дублікат
    // 3. offset + chunk_size <= 1024 (розмір ota_buffer)
    if (chunk_idx >= sizeof(ota_chunk_received) ||
        ota_chunk_received[chunk_idx] ||
        (offset + chunk_size) > sizeof(ota_buffer)) return 0;

    memcpy(&ota_buffer[offset], &frame[OTA_HEADER_SIZE], chunk_size);
    ota_chunk_received[chunk_idx] = 1; // Цей шматок прошивки тепер наш
    ota_chunks_received++;
    ota_bytes_received = (uint16_t)(ota_bytes_received + chunk_size);
    // [FW.27-B] Солдат пам'ятає, що чув голос Королеви: tick = маркер «вже чули».
    ota_last_chunk_rx_tick = now_ms;
    return 1;
}

// Блок печатки (0x9B): 6 несуть 64-байтний підпис, 7-й — version_id. 1 — новий блок; 0 — шум чи повтор.
static uint8_t Ota_Seal_Block_Accept(const uint8_t *frame, uint16_t size)
{
    // Номер поза 1..7 чи total = 0 — шум, а не чужа кампанія: теж до лічби нижче.
    const uint16_t seg = (uint16_t)(((uint16_t)frame[1] << 8) | frame[2]);
    if (seg < 1u || seg > OTA_SEAL_TRAILER_CHUNKS || (frame[3] | frame[4]) == 0u) return 0;

    // [FW.68] Трейлер чужої кампанії (total ≠ total нашого збирання тіла) —
    // шум: інакше він мовчки перезаписав би печатку, і чесне тіло дістало б REJECT.
    // Іде в той самий streak, що й чужий чанк тіла (FW.53): дерево, яке проспало
    // свою печатку, на N поспіль чужих блоках відпускає мертву кампанію й може
    // приєднатись до нової, а не чекає вічно.
    if (!Ota_Seal_Block_Belongs(frame, size, ota_total_chunks)) {
        if (ota_total_chunks != 0 &&
            ++ota_total_mismatch_streak >= OTA_MISMATCH_RESET_THRESHOLD) {
            Reset_Ota_Assembly();
        }
        return 0;
    }
    ota_total_mismatch_streak = 0;
    const uint8_t segs_before = ota_seal_segments_received;
    // Невалідна (size/seg_idx) маски не змінить — мовчки відкидаємо, як ефірний шум.
    (void)Ota_Seal_Parse_Chunk(frame, size, received_ota_seal, &received_ota_version,
                               &ota_seal_segments_received);
    return (uint8_t)(ota_seal_segments_received != segs_before);
}

// Кадр OTA (OTA_MARKER чи OTA_SEAL_MARKER) → вердикт. APPLY — ota_buffer[0..data_len) і
// received_ota_version можна писати у Flash. WAIT — ще не все або шум. REJECT — уже прибрано.
//
// [FW.23] Останнім може прийти і чанк тіла, і блок печатки, тож вердикт питають після кожного нового
// слова: WAIT нічого не чіпає, і зібрана половина чекає на другу.
static OtaFinalizeVerdict Soldier_Ota_Accept(const uint8_t *frame, uint16_t size, uint32_t now_ms,
                                             const FlashKv *kv, int kv_mounted, uint16_t *data_len)
{
    const uint8_t new_word = (frame[0] == OTA_SEAL_MARKER) ? Ota_Seal_Block_Accept(frame, size)
                                                           : Ota_Body_Chunk_Accept(frame, size, now_ms);
    if (!new_word) return OTA_FINALIZE_WAIT;

    // Нове слово — тіло чи печатка: лічильник тиші й відступ зойку — у нуль.
    ota_silent_wakeups = 0;
    ota_rereq_backoff  = 0;

    OtaFinalizeVerdict verdict = Ota_Seal_Try_Finalize(
        ota_buffer, ota_bytes_received,
        ota_chunks_received, ota_total_chunks,
        ota_seal_segments_received,
        ota_seal_pubkey, ota_seal_pubkey_valid,
        received_ota_version, received_ota_seal,
        data_len);

    // [SEC.20] Печатка довела справжність, але не свіжість:
    // старе валідно-підписане слово (replay/downgrade) чекає
    // тієї ж жертви лжемагії, що й крипто-відмова — bio_contract
    // тече лише вперед.
    if (verdict == OTA_FINALIZE_APPLY &&
        !Ota_Version_Is_Fresh(kv, kv_mounted, received_ota_version)) {
        verdict = OTA_FINALIZE_REJECT;
    }
    if (verdict == OTA_FINALIZE_REJECT) {
        // Жертовне знищення лжемагії: CRC/брама/ключ впали —
        // стираємо magic у RAM-bytecode. Прибирання, не захист:
        // boot контракт бере лише з Flash, а .bss скидається;
        // захищає те, що запис у Flash стоїть лише за APPLY.
        memset(ota_buffer, 0, 4);
        Reset_Ota_Assembly();
    }
    return verdict;
}

// [FW.27-B · FW.68] Епілог вуха, що не почуло нового слова. 1 — час зойкнути, і req — готовий блок 0x55:
// бітмап тіла або сентинел печатки з маскою; паузу до наступного зойку вже подвоєно. Лічильник у нуль:
// Королева віддаватиме борг по блоку на наступних кадрах; блок, що загубиться, перепитає наступна
// тиха серія. Без відповіді серія подвоюється (OTA_REREQUEST_BACKOFF_MAX), новий блок скидає відступ.
static uint8_t Soldier_Ota_Silent_Wakeup(uint32_t did, uint8_t req[OTA_REQ_PACKET_SIZE])
{
    const OtaReqKind req_kind = Ota_Req_Kind(ota_total_chunks, ota_chunks_received,
                                             ota_seal_segments_received);
    if (!Ota_Req_Silence_Due(req_kind, (uint8_t)(ota_last_chunk_rx_tick != 0),
                             &ota_silent_wakeups, ota_rereq_backoff)) return 0;

    const uint8_t any_missing = (req_kind == OTA_REQ_BODY)
        ? Ota_Req_Build_Body(did, ota_total_chunks, ota_chunk_received,
                             sizeof(ota_chunk_received), req)
        : Ota_Req_Build_Seal(did, ota_seal_segments_received, ota_total_chunks, req);
    if (!any_missing) return 0;
    ota_silent_wakeups = 0;
    if (ota_rereq_backoff < OTA_REREQUEST_BACKOFF_MAX) ota_rereq_backoff++;
    return 1;
}

#endif /* SILKEN_OTA_ASSEMBLY_H */
