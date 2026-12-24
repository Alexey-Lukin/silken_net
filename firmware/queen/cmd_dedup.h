// SPDX-License-Identifier: AGPL-3.0-or-later
/*
 * cmd_dedup.h — [FW.60 · FW.63] Кільце дедупу наказів Королеви: DJB2-хеші останніх
 * CMD_DEDUP_SIZE токенів, щоб не виконати вдруге наказ, який Rails видав знову, не
 * дочекавшись луни `?cmd=` (03_02 §6). Токен дає cmd_token.h.
 *
 * ⚠️ Лише до ребуту: кільце — звичайна RAM і гине разом із токеном луни, тож наказ,
 * виконаний перед скидом і ще не підтверджений, прийде як новий. Виконавця ще немає;
 * вимога до нього — 03_02 §6 «Ребут».
 *
 * Pure header (без HAL): цей самий код компілюють main.c і test_queen_logic.c. Стан
 * статичний — включати рівно в одну одиницю трансляції образу.
 */
#ifndef QUEEN_CMD_DEDUP_H
#define QUEEN_CMD_DEDUP_H

#include <stdint.h>

#define CMD_DEDUP_SIZE 16             /* місткість кільця */

static uint32_t cmd_dedup_ring[CMD_DEDUP_SIZE];
static uint8_t  cmd_dedup_idx  = 0;   /* куди ляже наступний */
static uint8_t  cmd_dedup_used = 0;   /* заповнених слотів (≤ CMD_DEDUP_SIZE) */

/* Кінець — NUL або len. Ним же main.c хешує UID для джитера й запасного IV. */
static inline uint32_t djb2_hash(const char* str, uint8_t len)
{
    uint32_t h = 5381;
    for (uint8_t i = 0; i < len && str[i] != '\0'; i++) {
        h = ((h << 5) + h) + (uint8_t)str[i]; /* h * 33 + c */
    }
    return h;
}

/* 0 — новий (записано, виконувати), 1 — дублікат (не виконувати). */
static inline uint8_t Cmd_Dedup_Check(uint32_t hash)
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

#endif /* QUEEN_CMD_DEDUP_H */
