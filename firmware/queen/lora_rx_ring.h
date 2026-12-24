// SPDX-License-Identifier: AGPL-3.0-or-later
/*
 * lora_rx_ring.h — [FW.3 · E.8 · FW.2 · FW.68] ринг LoRa-кадрів між ISR радіо (OnRxDone,
 *                  продюсер) і головним циклом Королеви (споживач).
 *
 * Навіщо ринг: під час флашу приймач слухає, а цикл кадрів не забирає — один буфер лишав би
 * з усього почутого тільки останній кадр.
 *
 * Продюсер і споживач по одному, тож head і tail — окремі лічильники без замка (запис uint8_t
 * на Cortex-M4 атомарний). Місткість — розмір мінус один: порожній слот розрізняє «повний» і
 * «порожній». Зайвий кадр нічого не перезаписує, а лишає слід у `lora_rx_drops` — він їде на
 * сервер у health-блоці QATT.
 *
 * Слот несе МИТЬ прийому: автор кадру, що перечекав флаш у рингу, давно спить, і відповідати
 * йому рефлексом пізно (Queen_Reflex_In_Time, rx_route.h).
 *
 * Pure header (без HAL): цей самий код компілюють main.c і test_queen_logic.c. Стан
 * статичний — включати рівно в одну одиницю трансляції образу.
 */
#ifndef QUEEN_LORA_RX_RING_H
#define QUEEN_LORA_RX_RING_H

#include <stdint.h>
#include <string.h>
/* FW2_CCM_AIR_PACKET_LEN — у гейтованій гілці ширини слота нижче */
#include "../common/lora_ccm.h" // IWYU pragma: keep

#define LORA_RX_RING_SIZE      16U                   /* степінь двійки → дешеве modulo */
#define LORA_RX_RING_MASK      (LORA_RX_RING_SIZE - 1U)

/* [FW.2] Ширина слота гейтована, щоб бойовий .bss не платив за інертний CCM-гейт
 * (ціна — budget-ledger 03_05 §2.1). */
#if FW2_CCM_ENABLED
#define LORA_RX_SLOT_PAYLOAD_MAX  FW2_CCM_AIR_PACKET_LEN
#else
#define LORA_RX_SLOT_PAYLOAD_MAX  16u
#endif

typedef struct {
    uint32_t heard_ms;                            /* тік RxDone, тобто кінець кадру */
    uint8_t  payload[LORA_RX_SLOT_PAYLOAD_MAX];
    uint8_t  len;                                 /* фактична довжина: 16 (ECB) чи air-кадр (CCM) */
    int8_t   rssi;
    int8_t   snr;                                 /* [E.8] tiebreaker витіснення в CIFO */
} LoRaRxSlot;

static volatile LoRaRxSlot lora_rx_ring[LORA_RX_RING_SIZE];
static volatile uint8_t    lora_rx_head  = 0;     /* куди ISR кладе наступний кадр */
static volatile uint8_t    lora_rx_tail  = 0;     /* звідки його забирає головний цикл */
static volatile uint16_t   lora_rx_drops = 0;     /* кадри, що не вмістились */

static inline uint8_t LoRa_Rx_Ring_Empty(void) {
    return (uint8_t)(lora_rx_head == lora_rx_tail);
}

static inline uint8_t LoRa_Rx_Ring_Count(void) {
    return (uint8_t)((lora_rx_head - lora_rx_tail) & LORA_RX_RING_MASK);
}

/* ISR-сторона. len ≤ LORA_RX_SLOT_PAYLOAD_MAX гарантує LoRa_Rx_Accept — єдиний продюсер. */
static inline void LoRa_Rx_Ring_Push(const uint8_t *payload, uint8_t len,
                                     int8_t rssi, int8_t snr, uint32_t heard_ms) {
    uint8_t next = (uint8_t)((lora_rx_head + 1U) & LORA_RX_RING_MASK);
    if (next == lora_rx_tail) {
        lora_rx_drops++;
        return;
    }
    /* каст знімає volatile безпечно: у head-слот пише лише ISR */
    memcpy((void*)lora_rx_ring[lora_rx_head].payload, payload, len);
    lora_rx_ring[lora_rx_head].len      = len;
    lora_rx_ring[lora_rx_head].rssi     = rssi;
    lora_rx_ring[lora_rx_head].snr      = snr;
    lora_rx_ring[lora_rx_head].heard_ms = heard_ms;
    lora_rx_head = next;
}

/* Сторона головного циклу: 1 — кадр забрано, 0 — ринг порожній. out_payload мусить
 * вміщати LORA_RX_SLOT_PAYLOAD_MAX байт. */
static inline uint8_t LoRa_Rx_Ring_Pop(uint8_t *out_payload, uint8_t *out_len,
                                       int8_t *out_rssi, int8_t *out_snr,
                                       uint32_t *out_heard_ms) {
    if (lora_rx_head == lora_rx_tail) return 0;
    uint8_t len = lora_rx_ring[lora_rx_tail].len;
    memcpy(out_payload, (const void*)lora_rx_ring[lora_rx_tail].payload, len);
    *out_len      = len;
    *out_rssi     = lora_rx_ring[lora_rx_tail].rssi;
    *out_snr      = lora_rx_ring[lora_rx_tail].snr;
    *out_heard_ms = lora_rx_ring[lora_rx_tail].heard_ms;
    lora_rx_tail = (uint8_t)((lora_rx_tail + 1U) & LORA_RX_RING_MASK);
    return 1;
}

/* Кадр від радіо → ринг. Довжина, якої в нашому ефірі не буває, гине тут: ані розшифрування
 * сміття, ані слота (та сама межа, що в Queen_Rx_Classify). RSSI радіо віддає й нижчим за
 * −128 — без затискання −130 став би +126 і отруїв би вибір жертви в CIFO. */
static inline void LoRa_Rx_Accept(const uint8_t *payload, uint16_t size,
                                  int16_t rssi, int8_t snr, uint32_t now_ms) {
#if FW2_CCM_ENABLED
    if (size != 16u && size != FW2_CCM_AIR_PACKET_LEN) return;
#else
    if (size != 16u) return;
#endif
    if (rssi < -128) rssi = -128;
    if (rssi > 127)  rssi = 127;
    LoRa_Rx_Ring_Push(payload, (uint8_t)size, (int8_t)rssi, snr, now_ms);
}

#endif /* QUEEN_LORA_RX_RING_H */
