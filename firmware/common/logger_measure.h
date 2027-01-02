// SPDX-License-Identifier: AGPL-3.0-or-later
/*
 * logger_measure.h — [FW.70] шов логера пілота П3: датчики → вимір → запис журналу, і сталі
 * пілота, які той журнал тримають (каденс, сторінки).
 *
 * Навіщо окремо: драйвери (pot_dendro.h · bme280.h), журнал і консоль мають свої тести, а
 * перехід між ними жив у тілі soldier/main.c, якого host не компілює. Саме в таких переходах
 * відсутність стає числом: Bme280_Sense на збої лишає t_centi = 0, тож вимір без погляду на rc
 * писав би рівно 0.0 °C. Прошивка (Logger_Measure і цикл на період WUT) і сезон пілота
 * (test_logger_journal --pilot-season) кличуть цей самий код.
 *
 * Канон: 00_07 FW.70 · 03_01 §12.4 · склад пілота — 01_03 §4 ⊕ «П3 — склад пілота».
 */
#ifndef SILKEN_LOGGER_MEASURE_H
#define SILKEN_LOGGER_MEASURE_H

#include <stdint.h>

#include "bme280.h"
#include "logger_console.h"
#include "logger_cycle.h"
#include "logger_journal.h"
#include "pot_dendro.h"

#define LOGGER_CADENCE_MIN   30u   /* каденс пілота, хв */
#define LOGGER_TICK_S        25u   /* тік власного циклу, с: пес живий, вимір — за сіткою каденсу */
#define LOGGER_JOURNAL_PAGES 18u   /* кільце: 17 повних сторінок — ≈ 180 діб на цьому каденсі */

_Static_assert(LOGGER_TICK_S <= LOGCY_TICK_MAX_S, "[FW.70] тік довший за вікно пса");
_Static_assert(LOGGER_CADENCE_MIN * 60u >= 4u * LOGGER_TICK_S,
               "[FW.70] каденс < 4 тіків: запізнення на тік писало б якір розриву на кожному записі");
_Static_assert(POT_DENDRO_NONE == LOGJ_READING_NONE && POT_DENDRO_FULL < LOGJ_READING_CLOSED,
               "[FW.70] показ датчика мусить лягати в шкалу журналу, не торкаючись сентинелів");

static inline void LogM_From_Sensors(LogCMeas *m, const PotDendroReading *pr, const Bme280_Reading *br)
{
    m->reading   = pr->reading;              /* на збої — POT_DENDRO_NONE = NA */
    m->rc        = (int16_t)pr->rc;
    m->raw_exc   = pr->exc_sum;
    m->raw_wiper = pr->wiper_sum;
    m->exc_lo    = pr->exc_lo;    m->exc_hi   = pr->exc_hi;
    m->wiper_lo  = pr->wiper_lo;  m->wiper_hi = pr->wiper_hi;
    m->t_centi   = (br->rc == BME280_OK) ? br->t_centi : LOGC_T_NONE;
}

/* now_s — та сама секунда, з якою LogCy_Due віддав вимір (контракт сіток — logger_cycle.h). */
static inline int LogM_Record(LogJ *j, uint32_t now_s, const LogCMeas *m)
{
    return LogJ_Record(j, now_s, m->reading, LogJ_Temp_From_Centi(m->t_centi));
}

#endif /* SILKEN_LOGGER_MEASURE_H */
