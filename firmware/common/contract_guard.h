// SPDX-License-Identifier: AGPL-3.0-or-later
/*
 * contract_guard.h — [SEC.20] коли контракт OTA винен і коли його стирають.
 *
 * Збій контракту буває двох родів. Той, що ВЕРНУВСЯ (виняток, невалідний результат), бачить C-код
 * одразу. Той, що НЕ вернувся (нескінченний цикл, abort() у mrb_load_irep, стрибок за таблицю
 * опкодів), бачить лише наступне втілення: плату скинув пес, HardFault чи канарка, а біт
 * contract_open у DR0 (soldier_dr0.h) каже, що сталося це всередині VM. Без другого роду ціле й
 * підписане тіло з такою вадою зациклювало б вузол до вікна прийому, і нове OTA до нього не дійшло б.
 *
 * Обидва роди рухають один лічильник; CONTRACT_FAIL_LIMIT поспіль — сторінку стирають, і вузол
 * стартує на вбудованому контракті. Успішне коло лічильник гасить.
 *
 * Чистий, без HAL: кличуть soldier/main.c і host-тест (make -C firmware/test soldier).
 */
#ifndef SILKEN_CONTRACT_GUARD_H
#define SILKEN_CONTRACT_GUARD_H

#include <stdint.h>

#include "reset_cause.h"

#define CONTRACT_FAIL_LIMIT 3u   /* поспіль; лежить у двох бітах DR0 */

/* Чи загинуло попереднє втілення від контракту. SOFTWARE у переліку свідомо: у вікні VM законного
 * програмного скиду немає (кома PVD і відкат біт гасять, застосування OTA — поза вікном), а лишають
 * цей прапорець канарка стека й HardFault, чий маркер у RAM не вцілів. Живлення (POWER_ON), ніжка
 * NRST і нелегальний сон контрактові не приписуються.
 * ⚠️ Ціна: завислий у цьому вікні обробник переривання теж лічиться контрактом. */
static inline uint8_t Contract_Crash_Blamed(uint8_t contract_open, uint8_t woke_from_standby, uint8_t cause)
{
    if (!contract_open || woke_from_standby) return 0u;   /* пробудження — не скид, причина там стара */
    return (uint8_t)(cause == SILKEN_RESET_IWDG || cause == SILKEN_RESET_WWDG ||
                     cause == SILKEN_RESET_HARDFAULT || cause == SILKEN_RESET_SOFTWARE);
}

/* Ще один збій поспіль. 1 — межа: сторінку контракту стирають, лічильник уже нуль. */
static inline uint8_t Contract_Fail_Count(uint8_t *streak)
{
    if (++*streak < CONTRACT_FAIL_LIMIT) return 0u;
    *streak = 0u;
    return 1u;
}

#endif /* SILKEN_CONTRACT_GUARD_H */
