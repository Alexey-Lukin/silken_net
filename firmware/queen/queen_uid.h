// SPDX-License-Identifier: AGPL-3.0-or-later
/*
 * queen_uid.h — [PLAN 2.4 · SEC.3] Ім'я Королеви з її заводської сторінки 127.
 *
 * Розкладка: [QUID:4][len:1][uid:len]. Магія — слово, решта — БАЙТИ підряд, тож
 * завод пише їх `-w32` little-endian-словами (`FactoryFlashing::CommandBuilder`),
 * а не BE, як ключі, котрі прошивка розгортає зі слова (FW.30): BE дав би ім'я,
 * переставлене четвірками, — тобто чуже.
 *
 * Без імені Королева говорить як `UNPROV-<HW UID>`: такого шлюзу бекенд не знає і
 * кожен її батч викидає вже ПІСЛЯ 2.04, а poll дістає 4.04.
 *
 * Читач бере вказівники, а не адреси, тож host-тест ганяє цей самий код на словах,
 * які пише конвеєр: test_queen_logic.c ⟷ command_builder_spec.rb (golden
 * SNET-Q-0000000A). Самі адреси — у main.c.
 */
#ifndef SILKEN_QUEEN_UID_H
#define SILKEN_QUEEN_UID_H

#include <stdint.h>
#include <stdio.h>
#include <string.h>

#define QUEEN_UID_MAX_LEN     32           /* буфер імені разом із NUL */
#define QUEEN_UID_MAGIC       0x51554944UL /* "QUID" — ім'я прошито; стерта Flash = 0xFFFFFFFF */

/* 1 = ім'я з Flash. 0 = магії немає або довжина не влазить у буфер: ім'я-фолбек із
 * третього слова 96-бітного HW UID — різне на кожному чипі, і плата не цеглиться. */
static inline uint8_t Queen_Uid_Read(const uint32_t *page, const uint32_t *hw_uid,
                                     char out[QUEEN_UID_MAX_LEN])
{
    const uint8_t *bytes = (const uint8_t *)page;
    const uint8_t  len   = bytes[4];

    if (page[0] != QUEEN_UID_MAGIC || len == 0 || len >= QUEEN_UID_MAX_LEN) {
        snprintf(out, QUEEN_UID_MAX_LEN, "UNPROV-%08lX", (unsigned long)hw_uid[2]);
        return 0;
    }
    memcpy(out, &bytes[5], len);
    out[len] = '\0';
    return 1;
}

#endif /* SILKEN_QUEEN_UID_H */
