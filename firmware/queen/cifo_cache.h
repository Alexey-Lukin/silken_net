// SPDX-License-Identifier: AGPL-3.0-or-later
/*
 * cifo_cache.h — [FW.3 · E.8 · FW.2] ядро edge-кешу Королеви: дедуп (ECB — за DID,
 *                CCM — за цілим кадром), вставка у вільний слот, priority-aware витіснення (CIFO),
 *                батчі флашу: що їде одним PDU і які слоти він звільняє.
 *
 * Pure header (без HAL): цей самий код компілюють main.c і host-тести
 * (test_queen_logic.c). ⛔ Не повертай у тест рукописну копію цих функцій:
 * копія вже раз розійшлась із прошивкою так, що сюїта зеленіла, поки
 * прошивка не рахувала вставок, — лічильник стояв на нулі, а після першого
 * флашу `cache_count -= cleared` загортав uint8_t, і тригер «кеш повний»
 * та гілка вставки брехали разом. Тому весь облік (інкремент при вставці,
 * порядок «спіл жертви → перезапис») живе ТУТ, а не в каллера.
 *
 * Лічильник — не прикраса: він тригерить флаш (Flush_Due внизу) і дає
 * fill_pct у health-блоці QATT.
 */
#ifndef QUEEN_CIFO_CACHE_H
#define QUEEN_CIFO_CACHE_H

#include <stdint.h>
#include <string.h>
/* FW2_CCM_AIR_PACKET_LEN — у гейтованій гілці ширини слота нижче */
#include "../common/lora_ccm.h" // IWYU pragma: keep
#include "../common/queen_attest.h"
#include "coap_pdu.h"

#define CACHE_MAX_ENTRIES 50 /* місткість RAM-кешу (слотів) */

/* [FW.2] Формат слота: ECB-ера тримає РОЗШИФРОВАНІ 16B (Королева = ключ
 * кластера); CCM-ера — ОПАКОВИЙ air-хвіст ефіру (gossip‖FC‖ct‖MIC, довжина
 * похідна = air−4) — інверсія довіри wire-rev2: розшифрує лише Rails
 * per-DID (rx_route.h). */
#define EDGE_FMT_ECB16    0u /* payload[0..15] = розшифрований legacy-блок */
#define EDGE_FMT_CCM_AIR  1u /* payload[0..air-5] = air[4..кінець] як є (опак) */

/* Ширина payload гейтована: бойовий .bss інертного CCM-гейта її не платить
 * (ціна — budget-ledger 03_05 §2.1); fmt-байт живе завжди заради одного
 * код-шляху CIFO/flush. Host-тест, що міряє обидві ери, визначає ширину сам
 * (суперсет) ДО include. */
#ifndef EDGE_SLOT_PAYLOAD_MAX
#if FW2_CCM_ENABLED
#define EDGE_SLOT_PAYLOAD_MAX  (FW2_CCM_AIR_PACKET_LEN - 4u)
#else
#define EDGE_SLOT_PAYLOAD_MAX  16u
#endif
#endif

typedef struct {
    uint32_t uid;                            /* DID дерева */
    uint8_t  payload[EDGE_SLOT_PAYLOAD_MAX]; /* розкладку й довжину диктує fmt */
    int8_t   rssi;                           /* сила сигналу */
    int8_t   snr;                            /* [E.8] tiebreaker витіснення */
    uint8_t  is_active;                      /* 0 вільний · 1 свіжий LoRa · 2 перелитий із ring (ARCH.35) */
    uint8_t  fmt;                            /* EDGE_FMT_* */
} EdgeCache;

typedef enum { CIFO_DEDUP = 0, CIFO_INSERT = 1, CIFO_EVICT = 2 } CifoOutcome;

/* Хук між вибором жертви й її перезаписом (main.c: ARCH.35-спіл у ring). */
typedef void (*CifoSpillFn)(EdgeCache *victim);

/* fmt диктує і розкладку, і ДОВЖИНУ: у бойовому ECB-білді CCM-кадр не
 * доходить до кешу (ISR тримає size-гейт), тож стеля ширини тут не ріже. */
static inline uint8_t Cifo_Payload_Len(uint8_t fmt)
{
    return (fmt == EDGE_FMT_CCM_AIR) ? (uint8_t)EDGE_SLOT_PAYLOAD_MAX : 16u;
}

/* [FW.29-PACK] bio_status = біти [6:5] байта 10 (біт 7 — PANIC_FLAG_BIT).
 * Розкладка дійсна ЛИШЕ для ECB16: у CCM-слоті byte 10 — опаковий шифртекст
 * (diag), тож сліпий кур'єр чесно ставить 0, і CCM-запис живе в пулі
 * preferred-evict — свідома стеля, довгий лік — ARCH.35 overflow-ринг. */
static inline uint8_t Cifo_Bio_Status(const EdgeCache *s)
{
    return (s->fmt == EDGE_FMT_ECB16) ? (uint8_t)((s->payload[10] >> 5) & 0x03u) : 0u;
}

/* Свіжий слот дерева — останній за індексом: слоти заповнюють за зростанням, тож із кількох
 * (CCM-ера) це зазвичай найновіший. З `tail` — лише той, де лежить цей самий кадр.
 * Перелитий (2) не годиться — він копія запису кільця: якби живий кадр ліг поверх, після
 * доставки списався б запис, якого сервер не бачив, а після провалу зник би сам кадр — слот
 * чистять як уже збережений у флеші. */
static inline int Cifo_Find(const EdgeCache c[CACHE_MAX_ENTRIES], uint32_t uid, const uint8_t *tail)
{
    for (int i = CACHE_MAX_ENTRIES - 1; i >= 0; i--)
        if (c[i].is_active == 1u && c[i].uid == uid &&
            (tail == NULL || memcmp(c[i].payload, tail, sizeof c[i].payload) == 0)) return i;
    return -1;
}

/* Жертва витіснення. Спершу перелитий (2) з найвищим індексом: refill кладе записи за
 * зростанням, тож він найновіший, а решта лишається початком кільця — рівно тим, що списує
 * FlashRing_Consume(n). Його копія ціла в кільці. ⛔ Не навпаки: у щойно долитому кеші
 * свіжий слот один, і кожен новий голос виганяв би попередній, навіть критичний, у хвіст
 * кільця — за весь бэклог.
 * Перелитих немає, а дерево вже має слот (`own`, лише CCM-ера) — він, останній із його
 * слотів: сусідів кадри цього DID не виганяють, а почуте раніше лишається.
 * Інакше — некритичне (status 0) дерево з найгіршим RSSI, бо
 * дерево з найгіршим RSSI може стояти на межі пожежі; якщо критичні ВСІ —
 * абсолютно найгірший RSSI. [E.8] При рівному RSSI виграє нижчий SNR
 * (шумніший канал). Неактивні слоти не порівнюються (їхній RSSI — сміття). */
static inline int Cifo_Pick_Victim(const EdgeCache c[CACHE_MAX_ENTRIES], int own)
{
    for (int i = CACHE_MAX_ENTRIES - 1; i >= 0; i--)
        if (c[i].is_active == 2u) return i;
    if (own >= 0) return own;

    int best = -1, fallback = 0;
    int8_t best_rssi = 127, best_snr = 127, fb_rssi = 127, fb_snr = 127;

    for (int i = 0; i < CACHE_MAX_ENTRIES; i++) {
        if (!c[i].is_active) continue;
        if (c[i].rssi < fb_rssi || (c[i].rssi == fb_rssi && c[i].snr < fb_snr)) {
            fb_rssi = c[i].rssi;
            fb_snr  = c[i].snr;
            fallback = i;
        }
        if (Cifo_Bio_Status(&c[i]) == 0 &&
            (c[i].rssi < best_rssi || (c[i].rssi == best_rssi && c[i].snr < best_snr))) {
            best_rssi = c[i].rssi;
            best_snr  = c[i].snr;
            best = i;
        }
    }
    return (best >= 0) ? best : fallback;
}

static inline uint8_t Cifo_Count_Active(const EdgeCache c[CACHE_MAX_ENTRIES])
{
    uint8_t n = 0;
    for (int i = 0; i < CACHE_MAX_ENTRIES; i++)
        if (c[i].is_active) n++;
    return n;
}

/* Голос дерева → кеш. В ECB-ері DID знято ключем кластера, тож новіше слово дерева лягає
 * поверх старішого. [FW.2] У CCM-ері DID відкритий, а MIC звіряє лише Rails: дубль — це той
 * самий DID з УСІМ хвостом (FC підробка скопіює), а інший хвіст може бути й чужим, тож бере
 * вільний слот і почутого не стирає (межі — 03_02 §2).
 * Вставка шукає вільний слот незалежно від лічильника; витіснення спершу віддає жертву хуку
 * (spill може бути NULL) і лише тоді перезаписує. Після виклику слот завжди свіжий
 * (is_active = 1), навіть на місці перелитого: інакше fail-спіл «почистив би» його як уже
 * збережений у флеші. */
static inline CifoOutcome Cifo_Upsert(EdgeCache c[CACHE_MAX_ENTRIES], uint8_t *count,
                                      uint32_t uid, const uint8_t *payload,
                                      int8_t rssi, int8_t snr, uint8_t fmt,
                                      CifoSpillFn spill)
{
    CifoOutcome out = CIFO_DEDUP;
    const int own = Cifo_Find(c, uid, NULL);
    int i = (fmt == EDGE_FMT_CCM_AIR) ? Cifo_Find(c, uid, payload) : own;

    if (i < 0) {
        for (int k = 0; k < CACHE_MAX_ENTRIES; k++) {
            if (!c[k].is_active) { i = k; out = CIFO_INSERT; break; }
        }
    }
    if (i < 0) {
        i = Cifo_Pick_Victim(c, own);
        out = CIFO_EVICT;
        if (spill) spill(&c[i]);
    }

    c[i].uid  = uid;
    memcpy(c[i].payload, payload, Cifo_Payload_Len(fmt));
    c[i].rssi = rssi;
    c[i].snr  = snr;
    c[i].fmt  = fmt;
    if (out != CIFO_DEDUP) c[i].is_active = 1;
    if (out == CIFO_INSERT) (*count)++;
    return out;
}

/* ── Батч: що їде одним PDU ──────────────────────────────────────────────
 * PDU йде одним AT+CASEND, а модем бере за раз менше, ніж важить повний CCM-кеш, — тож один флаш шле стільки повних
 * батчів, скільки треба. Межа — один IP-пакет там, де MTU шляху невідомий: 1280 Б (RFC 7252 §4.6) без заголовків IPv6 і
 * UDP. Більший їхав би фрагментами, а губляться вони — перший, найповніший, батч спиняв би кожен флаш. Стеля команди й
 * найменший вільний буфер живих модемів вищі (03_02 §3), і жодного батча менше впритул до них не вийшло б. */
#define FLUSH_PDU_MAX (1280u - 40u - 8u)

/* Записів в одному PDU: підписаний конверт (queen_attest.h) під найдовшим іменем Королеви. */
#define FLUSH_PDU_OVERHEAD \
    (COAP_PUT_OVERHEAD(sizeof("telemetry") - 1u, sizeof("batch") - 1u, QATT_UID_MAX) + \
     QATT_HEADER_LEN + QATT_IV_LEN + QATT_SIG_LEN)
#define FLUSH_BATCH_RECORDS(rec_len) ((FLUSH_PDU_MAX - FLUSH_PDU_OVERHEAD) / 16u * 16u / (rec_len))

/* Слот → запис [DID:4 BE][|RSSI|][payload]: 21 Б у ECB-ері, 31 (air+1, хвіст ефіру незайманим) у CCM. Один
 * на батч і на кільце у флеші (cifo_ring.h). Повертає довжину. */
static inline uint8_t Cifo_Write_Record(const EdgeCache *s, uint8_t *out)
{
    const uint8_t tail = Cifo_Payload_Len(s->fmt);
    out[0] = (uint8_t)(s->uid >> 24);
    out[1] = (uint8_t)(s->uid >> 16);
    out[2] = (uint8_t)(s->uid >> 8);
    out[3] = (uint8_t)(s->uid);
    out[4] = (uint8_t)(-(int16_t)s->rssi);   /* int16: -128 без UB */
    memcpy(&out[5], s->payload, tail);
    return (uint8_t)(5u + tail);
}

/* Наступний батч: перші активні слоти за зростанням, скільки везе один PDU. Слотів тут НЕ звільняють: до підтвердження вони — єдина копія
 * (FW.51). Батч однорідний, бо Rails тримає один крок на весь буфер; слот іншого формату за побудовою неможливий, та
 * лишений активним він не поїхав би ніколи й збив би звільнення нижче, — тож його гасимо.
 * Повертає довжину, *packed — скільки слотів. */
static inline uint16_t Cifo_Pack_Batch(EdgeCache c[CACHE_MAX_ENTRIES], uint8_t *count, uint8_t fmt,
                                       uint8_t *out, uint8_t *packed)
{
    uint16_t len = 0;
    uint8_t  n   = 0;

    for (int i = 0; i < CACHE_MAX_ENTRIES && n < FLUSH_BATCH_RECORDS(5u + Cifo_Payload_Len(fmt)); i++) {
        if (!c[i].is_active) continue;
        if (c[i].fmt != fmt) {
            c[i].is_active = 0;
            (*count)--;
            continue;
        }
        len = (uint16_t)(len + Cifo_Write_Record(&c[i], &out[len]));
        n++;
    }
    *packed = n;
    return len;
}

/* Сервер підтвердив: звільнити рівно той батч — перші `packed` активних слотів, бо від пакування кеша ніхто не чіпав.
 * Повертає, скільки з них перелито з кільця (ARCH.35): слоти стоять за зростанням записів, тож це найстаріші з них. */
static inline uint8_t Cifo_Release_Batch(EdgeCache c[CACHE_MAX_ENTRIES], uint8_t *count, uint8_t packed)
{
    uint8_t from_ring = 0;
    for (int i = 0; i < CACHE_MAX_ENTRIES && packed > 0u; i++) {
        if (!c[i].is_active) continue;
        if (c[i].is_active == 2u) from_ring++;
        c[i].is_active = 0;
        (*count)--;
        packed--;
    }
    return from_ring;
}

/* ── Коли кеш їде на сервер ──────────────────────────────────────────────
 * Сплив інтервал від кінця минулого флашу, кеш повний (лишилось FLUSH_HEADROOM слотів)
 * або минулий флаш не доставлено. Провал слотів не чистить (FW.51), а кожен невдалий флаш —
 * десятки секунд, коли Королева не відповідає почутому кадру рефлексом, тож повтор чекає 1,
 * 2, 4, 8, 16 хв і далі по 16; доставка паузу скидає. Години повтор не чекає й за неповного
 * кешу: одна діра LTE давала б дві години тиші, а вікно живості на сервері
 * (Gateway::LIVENESS_WINDOW_S) коротше — живу Королеву читали б мертвою. */
#define FLUSH_HEADROOM 5u

/* fails — лічба з Flush_Fails_Next. */
static inline uint32_t Flush_Pause_Ms(uint8_t fails)
{
    static const uint8_t minutes[] = { 0, 1, 2, 4, 8, 16 };
    return 60000u * minutes[fails < sizeof minutes ? fails : sizeof minutes - 1u];
}

/* Лічба провалів після флашу: `delivered` — скільки батчів сервер узяв, `all` — чи доїхало все. Узяв хоч один — канал
 * живий, і лічба починається наново: решту везе флаш за хвилину, а не за паузою, яку назбирали давніші провали. */
static inline uint8_t Flush_Fails_Next(uint8_t fails, uint8_t delivered, uint8_t all)
{
    if (all) return 0u;
    if (delivered > 0u) return 1u;
    return (fails < 255u) ? (uint8_t)(fails + 1u) : fails;
}

static inline int Flush_Due(uint8_t count, uint8_t fails, uint32_t since_ms, uint32_t interval_ms)
{
    return since_ms > interval_ms ||
           ((fails != 0u || count >= CACHE_MAX_ENTRIES - FLUSH_HEADROOM) &&
            since_ms >= Flush_Pause_Ms(fails));
}

#endif /* QUEEN_CIFO_CACHE_H */
