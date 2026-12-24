// SPDX-License-Identifier: AGPL-3.0-or-later
/*
 * logger_run.h — [FW.70] один тік власного циклу логера П3: пес, якщо календар зрушив → вимір за сіткою → сон.
 *
 * ⚖️ founder 2026-11-26 «(А) Власний цикл» · ⚖️ founder 2026-12-23 «Писати за гейтом» (03_01 §1.10 ·
 * §12.4). Порядок кроків живе тут, а не в soldier/main.c, бо того host не компілює; main.c дає
 * лише руки (ops). Host-тест — make -C firmware/test logger_journal.
 *
 * Правила, які тримає порядок:
 *   · пса годує лише тік, що застав календар зрушеним. Календар, що став, лікує тільки скид: на старті кварц
 *     поступається LSI (rtc_source.h), — а наяву пес лічить за будь-якого IWDG_STOP;
 *   · сон — лише за армованого WUT: без джерела пробудження й за замороженого пса (IWDG_STOP = 0) він не
 *     кінчається ніколи. Не армувався — плата чекає тік наяву й пробує знову, і виміри йдуть; але не довше
 *     доби на один старт (LOGRUN_AWAKE_TICKS): далі пса не годує ніхто, бо наяву елемента вистачає на
 *     тижні, а скид — єдине, чого ще не пробували;
 *   · армінг — один раз на втілення: далі таймер тікає автоперезавантаженням, а кожен перезапис
 *     гасить його й може повернутись із вимкненим (03_01 §12.4 ⊕ 2026-12-23);
 *   · секунда, з якою LogCy_Due віддав вимір, і є секунда запису (контракт сіток — logger_cycle.h);
 *   · календар, що не прочитався (0), — не час: тік без виміру, сітка на місці. Нуль, поданий у
 *     LogCy_Due, читався б годинником, що відступив, і зсунув би сітку на весь сезон. Це контракт
 *     Wall_Seconds_Now; вендорний HAL такої відмови сьогодні не віддає. Два такі тіки поспіль для пса —
 *     календар, що став.
 *
 * Стелі, яких звідси не видно: армований таймер, що згодом замовк (плата спить, доки її не скине
 * пес — IWDG_STOP = 1 — чи візит); відмова армінгу, якої скид не лікує (плата не спить зовсім: ряд іде, скид раз
 * на добу, елемент сідає за тижні); сон, що вертається одразу (виміри цілі, елемент сідає). Їх, саме пробудження й
 * хід на морозі судить лише стенд.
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

/* Межа тіків наяву — доба. Коротша коштувала б журналу: кожен старт кладе якір, і за стійкої відмови часті скиди
 * затирали б іще не зчитане (logger_journal.h, «Скиди, рідші за каденс»). */
#define LOGRUN_AWAKE_TICKS (86400u / LOGGER_TICK_S)

typedef struct {
    LogCy    cy;
    uint32_t seen_s;    /* секунда календаря, з якою пса годували востаннє */
    uint16_t awake;     /* тіків наяву */
    uint8_t  armed;
} LogRun;

static inline void LogRun_Init(LogRun *r)
{
    LogCy_Init(&r->cy, LOGGER_CADENCE_MIN * 60u);
    r->seen_s = 0u;
    r->awake = 0u;
    r->armed = 0u;
}

static inline void LogRun_Tick(LogRun *r, LogJ *j, const LogRunOps *ops, void *io)
{
    const uint32_t now_s = ops->now(io);
    if (now_s != r->seen_s && r->awake < LOGRUN_AWAKE_TICKS) {
        ops->dog(io);
        r->seen_s = now_s;
    }
    if (now_s != 0u && LogCy_Due(&r->cy, now_s)) {
        LogCMeas m;
        ops->measure(io, &m);
        (void)LogM_Record(j, now_s, &m);            /* відмову Flash журнал веде сам */
    }
    if (!r->armed) r->armed = ops->arm(io, LOGGER_TICK_S);
    if (r->armed) { ops->sleep(io); return; }
    r->awake++;
    ops->wait(io, LOGGER_TICK_S);
}

#endif /* SILKEN_LOGGER_RUN_H */
