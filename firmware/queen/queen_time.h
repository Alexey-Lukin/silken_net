// SPDX-License-Identifier: AGPL-3.0-or-later
/*
 * queen_time.h — [FW.20 · FW.46] UTC Королеви: мітка сервера плюс власний такт, доки мітка свіжа.
 *
 * Календаря в Королеви немає: час приносить poll, а між poll-ами його добирає HAL_GetTick. Без
 * межі на 49,7-й добі без сервера різниця тіків uint32 почалася б із нуля, і час стрибнув би на
 * стільки ж назад — у маяк і в підписаний конверт.
 *
 * Тому застарілу мітку ЗАБУВАЮТЬ. Нуль — «часу не знаю», той самий стан, що до першого poll'а:
 * маяк мовчить, а сервер бере ts = 0 за доказ живості.
 *
 * ⚠️ Похибку такту це обмежує, а не знімає, і маяк розносить її кластером: уперед Солдат бере час
 * як є, назад — лише дрібними кроками (SEC.42), тобто віддає місяцями. За +6 % голого MSI (DS13105
 * Rev 12, Table 63) наприкінці доби без сервера це 86 хв.
 *
 * Pure header (без HAL) — host-тест test_queen_logic.c.
 */
#ifndef QUEEN_TIME_H
#define QUEEN_TIME_H

#include <stdint.h>

/* Скільки мітка сервера живе без підтвердження. [transitional] доба; остаточне число — допустима
 * похибка / дрейф такту, який обере board-freeze (00_07 FW.46): 10 хв за 6 % — ≈ 2,8 год, а на TCXO
 * межею стане вже оберт тіка. */
#define QUEEN_TIME_MAX_AGE_MS  86400000u
_Static_assert(QUEEN_TIME_MAX_AGE_MS <= 4000000000u,
               "мітка мусить застаріти раніше, ніж різниця тіків uint32 почнеться з нуля");

/* Кличе щонайменше маяк, раз на його такт, — тож старіння помічають задовго до оберту тіка. */
static inline uint32_t Queen_Time_Now(volatile uint32_t *server_ts, uint32_t server_tick,
                                      uint32_t now_tick)
{
    if (*server_ts == 0u) return 0u;
    const uint32_t elapsed_ms = now_tick - server_tick;
    if (elapsed_ms > QUEEN_TIME_MAX_AGE_MS) {
        *server_ts = 0u;   /* до наступної мітки: за обертом тіка різниця знову стала б малою */
        return 0u;
    }
    return *server_ts + elapsed_ms / 1000u;
}

#endif /* QUEEN_TIME_H */
