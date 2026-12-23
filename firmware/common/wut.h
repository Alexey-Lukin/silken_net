// SPDX-License-Identifier: AGPL-3.0-or-later
/*
 * wut.h — [SEC.15 · FW.70] період таймера пробудження RTC (WUT) → значення лічильника WUTR.
 *
 * Лічильник іде від ck_spre — тієї самої секунди, що й календар; до 1 Гц її приводять дільники
 * MX_RTC_Init плати під СВОЄ джерело (образ mini — LSI). Перехід на LSE міняє дільники там, не
 * тут: зі старими «секунда» обох була б коротша на 2.3 %. Прапорець WUTF стає раз на
 * (WUTR + 1) тактів, тому період P секунд — це P − 1 у регістрі: без відніманого кожен тік довший
 * на секунду, і дізнатись про це можна лише на платі.
 *
 * Поза діапазоном 16-бітного лічильника — відмова, а не обрізання: зрізаний період дав би
 * правдоподібний, але чужий каденс. Пише регістр одна функція — Soldier_Wut_Arm (soldier/main.c).
 */
#ifndef SILKEN_WUT_H
#define SILKEN_WUT_H

#include <stdint.h>

#define SILKEN_WUT_PERIOD_MAX_S 65536u

/* 1 — *counter придатний для WUTR; 0 — періоду такий лічильник не вміщує, *counter не зачеплено. */
static inline uint8_t Silken_Wut_Counter(uint32_t period_s, uint32_t *counter)
{
    if (period_s == 0u || period_s > SILKEN_WUT_PERIOD_MAX_S) return 0u;
    *counter = period_s - 1u;
    return 1u;
}

#endif /* SILKEN_WUT_H */
