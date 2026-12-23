// SPDX-License-Identifier: AGPL-3.0-or-later
/*
 * logger_run.h — [FW.70] один тік власного циклу логера П3: пес → вимір за сіткою → сон.
 *
 * ⚖️ founder 2026-11-26 «(А) Власний цикл» · ⚖️ founder 2026-12-23 «Писати за гейтом» (03_01 §1.10 ·
 * §12.4). Порядок кроків живе тут, а не в soldier/main.c, бо того host не компілює; main.c дає
 * лише руки (ops). Host-тест — make -C firmware/test logger_journal.
 *
 * Правила, які тримає порядок:
 *   · сон — лише за армованого WUT. Не армувався — плата чекає тік наяву й пробує знову: сон без
 *     джерела пробудження за замороженого пса (IWDG_STOP = 0) не кінчається ніколи. Ціна — струм
 *     бадьорого ядра, доки армінг не вдасться; виміри йдуть, поки йде календар (HAL відмовляє
 *     здебільшого тоді, коли такт RTC стоїть, — а тоді стоїть і він);
 *   · армінг — один раз на втілення: далі таймер тікає автоперезавантаженням, а кожен перезапис
 *     гасить його й може повернутись із вимкненим (03_01 §12.4 ⊕ 2026-12-23);
 *   · секунда, з якою LogCy_Due віддав вимір, і є секунда запису (контракт сіток — logger_cycle.h);
 *   · календар, що не прочитався (0), — не час: тік без виміру, сітка на місці. Нуль, поданий у
 *     LogCy_Due, читався б годинником, що відступив, і зсунув би сітку на весь сезон. Це контракт
 *     Wall_Seconds_Now; вендорний HAL такої відмови сьогодні не віддає.
 *
 * Стелі, яких звідси не видно: армований таймер, що згодом замовк (плата спить, доки її не скине
 * пес — IWDG_STOP = 1 — чи візит); календар, що застиг ненульовим (вимірів немає); сон, що вертається
 * одразу (виміри цілі, елемент сідає). Їх, саме пробудження й хід на морозі судить лише стенд.
 */
#ifndef SILKEN_LOGGER_RUN_H
#define SILKEN_LOGGER_RUN_H

#include <stdint.h>

#include "logger_cycle.h"
#include "logger_measure.h"

typedef struct {
    void     (*dog)(void *io);                      /* оновити пса */
    uint32_t (*now)(void *io);                      /* секунди календаря; 0 — не прочитався */
    void     (*measure)(void *io, LogCMeas *m);
    uint8_t  (*arm)(void *io, uint32_t period_s);   /* 1 — WUT тікає з цим періодом */
    void     (*sleep)(void *io);                    /* до пробудження; календар після неї свіжий */
    void     (*wait)(void *io, uint32_t s);         /* наяву */
} LogRunOps;

typedef struct {
    LogCy   cy;
    uint8_t armed;
} LogRun;

static inline void LogRun_Init(LogRun *r)
{
    LogCy_Init(&r->cy, LOGGER_CADENCE_MIN * 60u);
    r->armed = 0u;
}

static inline void LogRun_Tick(LogRun *r, LogJ *j, const LogRunOps *ops, void *io)
{
    ops->dog(io);
    const uint32_t now_s = ops->now(io);
    if (now_s != 0u && LogCy_Due(&r->cy, now_s)) {
        LogCMeas m;
        ops->measure(io, &m);
        (void)LogM_Record(j, now_s, &m);            /* відмову Flash журнал веде сам */
    }
    if (!r->armed) r->armed = ops->arm(io, LOGGER_TICK_S);
    if (r->armed) ops->sleep(io);
    else          ops->wait(io, LOGGER_TICK_S);
}

#endif /* SILKEN_LOGGER_RUN_H */
