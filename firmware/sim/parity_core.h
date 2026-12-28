// SPDX-License-Identifier: AGPL-3.0-or-later
/*
 * parity_core.h — [FW.55] спільне ядро біт-parity прогону контракту mruby.
 *
 * One-Home: host-голден (x86, gcc), QEMU-M4 (arm-none-eabi, mps2-an386) і стендова
 * нога компілюють ЦЕЙ САМИЙ runner — реальний девайсний шлях mrb_load_irep по
 * committed-байткоду. CI порівнює дампи byte-exact. Частин дві, і судять вони різне:
 *   контракт — EMA-вхід → байт статусу, пороги й обидва точні півцілі поіменно;
 *   арифметика VM — ланцюг Float-методів, біти double на кожному кроці.
 *
 * Друга частина потрібна, бо бали — цілі: float32 замість double дає ті самі бали на всіх
 * 65536 входах, і хибний ULP угору — теж. Контракт сам такої VM не викриє, а OTA може
 * принести формулу, для якої це важить; C-образу з VM вона не оновлює.
 *
 * Чому рівність мусить бути точною: double на M4 — software (__aeabi_d*, детермінований
 * integer-код), тож розбіжність ARM↔x86 — справжня знахідка, не шум.
 *
 * Канон: 03_01 §12 + 00_07 FW.55 (метод-шар — 00_03 §3).
 */
#ifndef SILKEN_PARITY_CORE_H
#define SILKEN_PARITY_CORE_H

#include <stdio.h>
#include <stdint.h>
#include <string.h>

#include <mruby.h>
#include <mruby/irep.h>
#include <mruby/numeric.h>
#include <mruby/string.h>

#include "ccm_bytecode.h" /* -I firmware/common */
#include "lora_ccm.h"     /* Pack_CCM_Sensor_Payload — той самий складальник, що в main.c */

/* Зонд пам'яті для bare-metal ніг (хто скільки з'їв: open/irep/cases) —
 * no-op на host-голдені. Нога визначає PARITY_MEM_MARK ДО include
 * (друк через свій Sbrk_Highwater); лінії не ^C → diff не чіпають. */
#ifndef PARITY_MEM_MARK
#define PARITY_MEM_MARK(phase) ((void)0)
#endif

#define PARITY_N_CASES 64
/* Кроки ланцюга. Кожен лишає по чотири Float між двома повними GC: без MRB_NO_BOXING це
 * чотири обʼєкти в купі, і фіт-гейт qemu_parity.sh червоніє. Менша кількість цього не дасть. */
#define PARITY_N_FLOAT_STEPS 400

/* Дрібний детермінований LCG (Numerical Recipes) — однаковий на обох
 * таргетах, без libc rand(). */
static uint32_t parity_lcg(uint32_t *s)
{
    *s = (*s) * 1664525u + 1013904223u;
    return *s;
}

/* Логістичне відображення x' = (x / 0.2565)(1 − x) у хаотичному режимі: кожен зайвий ULP
 * росте далі сам. Множення, ділення, додавання й віднімання — на неточних двійкових числах. */
static int parity_float_chain(mrb_state *mrb)
{
    const mrb_value one = mrb_float_value(mrb, 1.0), div = mrb_float_value(mrb, 0.2565),
                    eps = mrb_float_value(mrb, 0.001);
    const int arena_idx = mrb_gc_arena_save(mrb);
    mrb_value x = mrb_float_value(mrb, 0.3);
    for (unsigned i = 0; i < PARITY_N_FLOAT_STEPS; i++) {
        mrb_value a = mrb_funcall(mrb, x, "/", 1, div);
        mrb_value b = mrb_funcall(mrb, one, "-", 1, x);
        mrb_value c = mrb_funcall(mrb, a, "*", 1, b);
        x = mrb_funcall(mrb, c, "+", 1, eps);
        if (mrb->exc || !mrb_float_p(x)) { printf("PARITY-ABORT float %u\n", i); return 1; }
        const double d = (double)mrb_float(x);
        uint64_t bits;
        memcpy(&bits, &d, sizeof bits);
        printf("C%u x=%08lX%08lX\n", PARITY_N_CASES + i, (unsigned long)(bits >> 32),
               (unsigned long)(bits & 0xFFFFFFFFu));
    }
    mrb_gc_arena_restore(mrb, arena_idx);
    mrb_full_gc(mrb);
    return 0;
}

/* 0 = усі кейси відпрацювали (parity вирішує зовнішній diff), 1 = VM-збій. */
static int Parity_Run(void)
{
    static const uint16_t pins[] = { 0, 1, 599, 600, 601, 2250, 5550, 7199, 7200, 7201, 0xFFFF };

    mrb_state *mrb = mrb_open();
    if (!mrb) { printf("PARITY-ABORT mrb_open\n"); return 1; }
    PARITY_MEM_MARK("open");

    mrb_load_irep(mrb, ccm_bytecode);
    if (mrb->exc) { printf("PARITY-ABORT load_irep\n"); return 1; }
    PARITY_MEM_MARK("irep");

    uint32_t seed = 0x53494C4Bu; /* "SILK" */
    for (unsigned i = 0; i < PARITY_N_CASES; i++) {
        /* За пінами — похила ділянка формули, між порогами, де байт залежить від кожного біта. */
        const uint16_t ema = (i < sizeof pins / sizeof pins[0]) ? pins[i]
                                                                : (uint16_t)(600u + parity_lcg(&seed) % 6600u);
        uint8_t pt[FW2_CCM_PLAINTEXT_LEN];
        Pack_CCM_Sensor_Payload(3300, 25, 0x2A, 600, 0u, 0x31, 0u, 0u, 0u, ema, pt);

        /* Арена й повний GC — як у Солдата навколо того ж виклику (main.c, Фаза 3): без них
         * heap-вотермарк міряв би накопичене сміття runner'а, а не профіль пристрою (фіт-гейт
         * qemu_parity.sh). Математики GC не чіпає. */
        int arena_idx = mrb_gc_arena_save(mrb);
        mrb_value arg = mrb_str_new(mrb, (const char *)pt, sizeof pt);
        mrb_value r = mrb_funcall_argv(mrb, mrb_top_self(mrb), mrb_intern_lit(mrb, "ccm_state"), 1, &arg);
        if (mrb->exc) { printf("PARITY-ABORT case %u raised\n", i); return 1; }
        if (!mrb_integer_p(r)) { printf("PARITY-ABORT case %u malformed\n", i); return 1; }
        const long status = (long)mrb_integer(r);
        mrb_gc_arena_restore(mrb, arena_idx);
        mrb_full_gc(mrb);
        if (i == 0) PARITY_MEM_MARK("case0");

        printf("C%02u ema=%u p=%02lX\n", i, (unsigned)ema, (unsigned long)status);
    }

    PARITY_MEM_MARK("cases");
    if (parity_float_chain(mrb) != 0) return 1;
    PARITY_MEM_MARK("float");
    mrb_close(mrb);
    printf("PARITY-COMPLETE n=%d\n", PARITY_N_CASES + PARITY_N_FLOAT_STEPS);
    return 0;
}

#endif /* SILKEN_PARITY_CORE_H */
