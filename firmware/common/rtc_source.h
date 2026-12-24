// SPDX-License-Identifier: AGPL-3.0-or-later
/*
 * rtc_source.h — [FW.49 · FW.70] від чого йде годинник логера: кварц (LSE) чи LSI. Рішення одне, на старті.
 *
 * RTCSEL міняємо скидом backup-домену, а він стирає й календар, і DR0..DR19. Зайвий скид — нова епоха
 * журналу без UTC, пропущений — годинник, що стоїть. Тому:
 *   · RTC на кварці, і календар іде — нічого не чіпати, ні домену, ні INIT: крізь скид плати він іде далі;
 *   · RTC не на кварці, а ознаки відмови немає (перше ввімкнення · плата після образу на LSI) — скид
 *     домену, і пробуємо кварц;
 *   · кварц не став за відведений час або став посеред сезону — скид домену, ознака, LSI. З ознакою
 *     наступні скиди плати кварцу не пробують, тож календаря щоразу не стирають. Живе вона, доки живий
 *     домен: після зняття живлення кварц пробуємо знову.
 *
 * Чи кварц живий, судить ХІД календаря, а не LSERDY: що стає з прапорцем, коли кварц зупиняється, RM0461 не
 * каже, а прапорець, що лишився, дав би петлю скидів до вікна консолі. Хід питаємо весь строк старту, не раз:
 * після просідання живлення домен живий, а кварц розгойдується наново.
 * Апаратного сторожа кварцу, LSECSS, не взято: чому й коли повернутись — 03_01 §12.4. Лише він дозволив би змінити
 * RTCSEL без скиду домену (RM0461 §6.4.30, §6.2.11; §6.2.15 цього винятку не знає). Без нього з мертвим RTC мовчить
 * таймер пробудження, і плату скидає пес — він на LSI: у сні лише за IWDG_STOP = 1 (RUNBOOK §6), наяву завжди, бо
 * тік, що застав календар на місці, пса не годує (logger_run.h).
 * Стеля: кварц, що стає коротше, ніж чекає пес (≈ 31–36 с), або знову йде на старті, лишається джерелом — його
 * відставання видно лише швидкістю годинника у мапі 08_logger_readout.py (межа кварцу — ±200 ppm).
 *
 * Руки — glue плати (hal_glue/boards/lora_e5/soldier_lora_e5.c). Host-тест — make -C firmware/test rtc_source.
 * Канон: 03_01 §12.4 · ознака — §2 (DR17).
 */
#ifndef SILKEN_RTC_SOURCE_H
#define SILKEN_RTC_SOURCE_H

#include <stdint.h>

/* Джерело секунд — воно ж останнє поле `#S` консолі (logger_console.h). */
#define SILKEN_RTC_LSI      0u
#define SILKEN_RTC_LSE      1u
#define SILKEN_RTC_LSE_DEAD 2u                   /* LSI після відмови кварцу */

#define SILKEN_RTC_LSE_DEAD_MAGIC 0x4C534558UL   /* "LSEX" */

/* rtcsel — поле RCC_BDCR.RTCSEL: 01 — LSE, 10 — LSI (RM0461 §6.4.30); mark — слово регістра ознаки. */
static inline uint8_t Silken_Rtc_Source(uint32_t rtcsel, uint32_t mark)
{
    if (rtcsel == 1u) return SILKEN_RTC_LSE;
    return (rtcsel == 2u && mark == SILKEN_RTC_LSE_DEAD_MAGIC) ? SILKEN_RTC_LSE_DEAD : SILKEN_RTC_LSI;
}

typedef struct {
    void    (*wipe)(void);        /* скид backup-домену */
    uint8_t (*run_lse)(void);     /* увімкнути кварц і вести RTC від нього; 1 — календар іде */
    void    (*mark_dead)(void);   /* ознака відмови — у backup-регістр */
    void    (*run_lsi)(void);
} SilkenRtcOps;

/* was — що стояло в домені на старті (Silken_Rtc_Source). */
static inline void Silken_Rtc_Start(uint8_t was, const SilkenRtcOps *ops)
{
    if (was != SILKEN_RTC_LSE_DEAD) {
        if (was != SILKEN_RTC_LSE) ops->wipe();
        if (ops->run_lse()) return;
        ops->wipe();
        ops->mark_dead();
    }
    ops->run_lsi();
}

#endif /* SILKEN_RTC_SOURCE_H */
