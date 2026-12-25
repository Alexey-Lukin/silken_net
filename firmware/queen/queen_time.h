// SPDX-License-Identifier: AGPL-3.0-or-later
/*
 * queen_time.h — [FW.20 · FW.46] UTC Королеви: конверт, у якому його несе кожен downlink, і мітка
 * сервера плюс власний такт, доки мітка свіжа; [ARCH.54 · ARCH.34] аптайм у хвилинах — для всього,
 * що буває довшим за оберт тіка (внизу).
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
 * Pure header (без HAL) — host-тести test_queen_logic.c (UTC) і test_helium_sos.c (аптайм).
 */
#ifndef QUEEN_TIME_H
#define QUEEN_TIME_H

#include <stdint.h>

/* [FW.20] Конверт CMD_TIME_SYNC: [0x9C][unix_ts_be:u32][inner_payload] — ним Rails обгортає КОЖЕН
 * downlink (SSOT: app/workers/concerns/coap_encryption.rb). Повертає довжину конверта, а мітку
 * сервера кладе в *server_ts; 0 — конверта немає, і *server_ts не чіпано. */
#define CMD_TIME_SYNC_MARKER       0x9Cu
#define CMD_TIME_SYNC_HEADER_SIZE  5u

static inline uint16_t Queen_Time_Envelope(const uint8_t *buf, uint16_t len, uint32_t *server_ts)
{
    if (len < CMD_TIME_SYNC_HEADER_SIZE || buf[0] != CMD_TIME_SYNC_MARKER) return 0u;
    *server_ts = ((uint32_t)buf[1] << 24) | ((uint32_t)buf[2] << 16) |
                 ((uint32_t)buf[3] << 8)  | (uint32_t)buf[4];
    return CMD_TIME_SYNC_HEADER_SIZE;
}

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

/* Королева живе без ребута місяцями, а різниця тіків на 49,7-й добі починається з нуля. Тут
 * складаються прирости, тож обертів лічильник не знає: пульс у конверті несе справжній аптайм, а
 * тиша без звʼязку, яку лічить SOS, не обривається. Питає щонайменше кожен оберт головного циклу.
 * Різниця двох міток буває майже на хвилину більша за справжній інтервал, тож із порогом її
 * порівнюють строго (Helium_Sos_Should_Fire). */
typedef struct {
    uint32_t minutes;
    uint32_t residue_ms;   /* недоміряні мс між викликами */
    uint32_t last_tick;    /* нуль — скид: перший виклик бере весь час від нього */
} QueenUptime;

static inline uint32_t Queen_Uptime_Minutes(QueenUptime *u, uint32_t now_tick)
{
    u->residue_ms += now_tick - u->last_tick;
    u->last_tick   = now_tick;
    u->minutes    += u->residue_ms / 60000u;
    u->residue_ms %= 60000u;
    return u->minutes;
}

#endif /* QUEEN_TIME_H */
