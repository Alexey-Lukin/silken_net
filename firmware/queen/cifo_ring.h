// SPDX-License-Identifier: AGPL-3.0-or-later
/*
 * cifo_ring.h — [ARCH.35 · FW.2] шов між edge-кешем Королеви (cifo_cache.h) і кільцем у флеші
 *               (common/flash_ring.h): що кеш віддає кільцю, що бере назад і що списує.
 *
 * Pure header (без HAL): цей самий код компілюють main.c і host-тест (test_cifo_ring.c). У main.c
 * лишаються SPI-команди W25Q32 і мить, коли кого кликати.
 *
 * Правило шва: кожен запис кільця доставлено рівно раз, доки чип відповідає, а обрив живлення чи
 * мовчання чипа посеред списання дає дубль, не втрату. Тримається воно на трьох речах:
 *   • перелиті слоти (is_active == 2) — завжди ПОЧАТОК кільця, за зростанням: refill кладе їх у
 *     порожній кеш, а жертвою стає найновіший із них (Cifo_Pick_Victim);
 *   • списують за рахунком — рівно стільки найстаріших, скільки перелитих поїхало підтвердженим батчем;
 *   • у кільце пишуть лише тоді, коли перелитих у кеші немає: повне кільце, даючи місце новому, скидає
 *     найстаріше, а воно мало б списуватись доставкою. Обидва писачі це дотримують самі: Spill бере
 *     свіжого лише тоді, коли перелитих не лишилось, а Park спершу їх знімає.
 */
#ifndef QUEEN_CIFO_RING_H
#define QUEEN_CIFO_RING_H

#include "../common/flash_ring.h"
#include "cifo_cache.h"
#include "rx_route.h"

/* Запис кільця — запис CCM-батча (rx_route.h): слот складає Cifo_Write_Record для обох. */
_Static_assert(FLASH_RING_RECORD_SIZE == QUEEN_CCM_RECORD_LEN, "запис кільця й батча розійшлись");
_Static_assert(EDGE_SLOT_PAYLOAD_MAX + 5u == FLASH_RING_RECORD_SIZE, "кільце везе лише CCM-слот");

typedef struct {
    FlashRing ring;
    uint8_t   inflight; /* перелиті слоти кеша, чиї копії ще лежать на початку кільця */
} CifoRing;

/* Запис → слот. SNR у записі немає, а він лише розсуджує нічию у витісненні. */
static inline void Cifo_Ring_Load_Slot(const uint8_t rec[FLASH_RING_RECORD_SIZE], EdgeCache *slot)
{
    slot->uid  = ((uint32_t)rec[0] << 24) | ((uint32_t)rec[1] << 16) | ((uint32_t)rec[2] << 8) | (uint32_t)rec[3];
    slot->rssi = (int8_t)(-(int16_t)rec[4]);
    slot->snr  = 0;
    memcpy(slot->payload, &rec[5], FLASH_RING_RECORD_SIZE - 5u);
    slot->fmt       = EDGE_FMT_CCM_AIR;
    slot->is_active = 2u;
}

static inline int Cifo_Ring_Store(CifoRing *q, const EdgeCache *slot)
{
    uint8_t rec[FLASH_RING_RECORD_SIZE];
    if (slot->fmt != EDGE_FMT_CCM_AIR) return 0;
    (void)Cifo_Write_Record(slot, rec);
    return FlashRing_Append(&q->ring, rec);
}

/* Жертва витіснення, ДО перезапису (CifoSpillFn). Перелитий уже лежить у кільці й повернеться наступним
 * refill'ом — досить не списати його цим флашем. Відмова кільця — той самий лосс, що й без нього. */
static inline void Cifo_Ring_Spill(CifoRing *q, const EdgeCache *victim)
{
    if (victim->is_active != 2u) (void)Cifo_Ring_Store(q, victim);
    else if (q->inflight > 0u) q->inflight--;
}

/* Сервер підтвердив батч; from_ring віддав Cifo_Release_Batch. */
static inline void Cifo_Ring_Delivered(CifoRing *q, uint8_t from_ring)
{
    if (from_ring == 0u) return;
    (void)FlashRing_Consume(&q->ring, from_ring);
    q->inflight = (uint8_t)(q->inflight - from_ring);
}

/* Флаш доїхав увесь, кеш порожній: найстаріші з недоставлених їдуть наступним флашем. ⛔ Не між
 * батчами: флаш, що доливає сам себе, дренував би весь бэклог, не слухаючи лісу. */
static inline void Cifo_Ring_Refill(CifoRing *q, EdgeCache c[CACHE_MAX_ENTRIES], uint8_t *count)
{
    uint8_t rec[FLASH_RING_RECORD_SIZE];
    for (int i = 0; i < CACHE_MAX_ENTRIES; i++) {
        if (c[i].is_active) continue;
        if (FlashRing_Count(&q->ring) <= q->inflight || !FlashRing_Read_Tail(&q->ring, q->inflight, rec)) return;
        Cifo_Ring_Load_Slot(rec, &c[i]);
        (*count)++;
        q->inflight++;
    }
}

/* Флаш не доїхав: свіже — у флеш, місце в RAM — новій годині лісу. Кільце відмовило — решта лишається
 * в кеші до наступного флашу: кожна відмова мертвого чипа коштує таймауту, а пес чекає. */
static inline void Cifo_Ring_Park(CifoRing *q, EdgeCache c[CACHE_MAX_ENTRIES], uint8_t *count)
{
    for (int i = 0; i < CACHE_MAX_ENTRIES; i++) {
        if (c[i].is_active != 2u) continue;
        c[i].is_active = 0;
        (*count)--;
    }
    q->inflight = 0;
    for (int i = 0; i < CACHE_MAX_ENTRIES; i++) {
        if (!c[i].is_active) continue;
        if (!Cifo_Ring_Store(q, &c[i])) return;
        c[i].is_active = 0;
        (*count)--;
    }
}

#endif /* QUEEN_CIFO_RING_H */
