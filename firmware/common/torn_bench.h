// SPDX-License-Identifier: AGPL-3.0-or-later
/*
 * torn_bench.h — [FW.70 · ARCH.28] стенд обривів: плата сама рве власний запис у Flash і звіряє, що вціліло.
 *
 * Навіщо. Один dw програмується ≈ 82 мкс, і рукою (RST чи дріт) у це вікно не влучити, а журнал логера й
 * Flash-KV стоять на твердженні «обрив коштує один запис, а не історію». Тут обриває пес: строк короткий і
 * випадковий, рахує його LSI, тож укус не привʼязаний до фази запису. Ядро під час програмування стоїть (код — у тій самій
 * Flash), тому обробник переривання чи програмний скид у вікно не влучили б ніколи, а пес — окреме залізо.
 *
 * Коло. Старт → монтування обох сховищ → звірка (Torn_Judge) → рядок `#T` → пес на 50–180 мс → запис без
 * упину (Torn_Step), доки не вкусить. Парний обрив — журнал, непарний — Flash-KV з ущільненням.
 *
 * Звідки правда. Вимір несе власний номер: час — n × каденс, показ і температура — функції n. Тож кожен рядок
 * журналу сам каже, чи він правдивий, а підтверджений (запис повернувся до укусу) мусить знайтись після нього.
 * Те саме в KV: значення — підтверджене або наступне за ним (обрив між записом і підтвердженням).
 *
 * Стелі: рве СКИД, не втрата живлення — напруга тут не сповзає (USB посеред прогону висмикують руками, стан тоді
 * починається з нуля, сховища — ні); «сміття» в KV ловить crc16, і окремо його тут не лічать; знос — ≈ 1 стирання кожної
 * сторінки журналу на 9 обривів, тож плату дерева на це не беруть.
 *
 * One-Home: образ стенда й host-тест (`make -C firmware/test torn_bench`) компілюють цей самий код. Кроки — RUNBOOK §6.
 */
#ifndef SILKEN_TORN_BENCH_H
#define SILKEN_TORN_BENCH_H

#include "flash_kv.h"
#include "logger_journal.h"

#define TORN_MAGIC   0x544F524Eu   /* "TORN": лічильники пережили скид; інакше плату щойно ввімкнули */
#define TORN_TARGET  400u
#define TORN_KV_KEY  0xF0u         /* поза реєстром 03_01 §2.3.1: лише стенд, сторінки після нього стирають */
#define TORN_CAD_MIN 30u

/* Стан між скидами: вісім слів, у прошивці — регістри RTC. */
typedef struct {
    uint32_t magic;
    uint32_t tears;     /* обривів пережито */
    uint32_t n_ok;      /* останній вимір, чия пара записалась до кінця */
    uint32_t kv_ok;     /* останнє значення KV, чий запис повернувся */
    uint32_t unread;    /* обривів, що лишили нечитабельний dw (ECCD → 0) */
    uint32_t garbage;   /* обривів, що лишили сміття без ECCD: рядок, який бреше */
    uint32_t lost;      /* звірок, де підтвердженого не знайшли чи сховище стало: має бути 0 */
    uint32_t nmi;       /* повернень NMI_Handler за весь прогін */
} Torn;

/* Що звірка побачила в журналі цього старту. */
typedef struct {
    uint32_t good, lies, unread, junk;   /* виміри правдиві · хибні · `#X` нулем · `#X` іншим сміттям */
    uint32_t last_n;
    uint8_t  found;                      /* підтверджений n_ok на місці */
} TornScan;

static inline uint32_t Torn_Time(uint32_t n)    { return n * TORN_CAD_MIN * 60u; }
static inline uint16_t Torn_Reading(uint32_t n) { return (uint16_t)(n % 60000u); }
static inline int8_t   Torn_Temp(uint32_t n)    { return (int8_t)((int32_t)((n * 7u) % 200u) - 80); }

static inline int torn_true(const LogJRec *r)
{
    uint32_t n = r->t_s / Torn_Time(1u);
    return Torn_Time(n) == r->t_s && r->reading == Torn_Reading(n) && r->temp == Torn_Temp(n);
}

static inline void Torn_Scan(const LogJ *j, uint32_t n_ok, TornScan *s)
{
    LogJIter it;
    LogJRec  r;
    *s = (TornScan){0};
    LogJ_Iter_Begin(&it, j);
    while (LogJ_Iter_Next(&it, &r)) {
        if (r.kind == LOGJ_REC_CORRUPT) {
            if (r.raw == LOGJ_UNREADABLE_DW) s->unread++; else s->junk++;
        } else if (r.kind == LOGJ_REC_MEAS) {
            if (!torn_true(&r)) { s->lies++; continue; }
            uint32_t n = r.t_s / Torn_Time(1u);
            s->good++;
            if (n > s->last_n) s->last_n = n;
            if (n == n_ok) s->found = 1u;
        }
    }
}

/* Останній зайнятий dw журналу — саме його й писали, коли вкусив пес: 0 — цілий, 1 — нечитабельний, 2 — сміття. */
static inline uint8_t torn_tail(const LogJ *j)
{
    if (!j->open || j->widx < 2u) return 0u;
    uint64_t dw = logj_rd(j, j->cur, (uint16_t)(j->widx - 1u));
    if (dw == LOGJ_UNREADABLE_DW) return 1u;
    if (LogJ_Type(dw) == LOGJ_TYPE_RESUME) return 0u;   /* якір старту; сміття з його ніблем видно по рядках за ним */
    if (LogJ_Type(dw) != LOGJ_TYPE_DATA) return 2u;
    LogJRec a = { .t_s = j->anchor_s + (uint32_t)((dw >> 48) & LOGJ_SLOT_MAX) * Torn_Time(1u),
                  .reading = (uint16_t)dw, .temp = (int8_t)(uint8_t)(dw >> 16) };
    LogJRec b = { .t_s = a.t_s + Torn_Time(1u),
                  .reading = (uint16_t)(dw >> 24), .temp = (int8_t)(uint8_t)(dw >> 40) };
    return (torn_true(&a) && torn_true(&b)) ? 0u : 2u;
}

/* Звірка після скиду. Обидва сховища вже змонтовано; NMI додає викликач — його лічильник росте й на цих читаннях. */
static inline void Torn_Judge(Torn *t, const LogJ *j, const FlashKv *kv, TornScan *s)
{
    uint32_t v = 0u;
    int      have_kv = FlashKv_Get32(kv, TORN_KV_KEY, &v);
    if (t->magic != TORN_MAGIC) {          /* щойно ввімкнули: лічба нова, а сховища — які є */
        *t = (Torn){ .magic = TORN_MAGIC };
        Torn_Scan(j, 0u, s);
        t->n_ok  = s->last_n;
        t->kv_ok = have_kv ? v : 0u;
        return;
    }
    Torn_Scan(j, t->n_ok, s);
    if (t->tears & 1u) {
        if (kv->write_idx > 0u &&
            kv->ops->read_dw(kv->io, ((uint32_t)kv->active * kv->page_dws + kv->write_idx - 1u) * 8u) == 0u) t->unread++;
        /* Повна сторінка на старті — ущільнення мертве: справне тримає запас. Нічого не «втрачено», бо нічого й не пишеться. */
        if (FlashKv_FreeSlots(kv) == 0u) t->lost++;
    } else {
        uint8_t tail = torn_tail(j);
        if (tail == 1u) t->unread++;
        if (tail == 2u) t->garbage++;
    }
    if (t->n_ok != 0u && !s->found) t->lost++;
    if (t->kv_ok != 0u && (!have_kv || (v != t->kv_ok && v != t->kv_ok + 1u))) t->lost++;
    if (s->last_n > t->n_ok) t->n_ok = s->last_n;
    if (have_kv) t->kv_ok = v;
    t->tears++;
}

/* Один запис. save кладе стан у регістри, щойно запис підтверджено, — після укусу він і є правдою. */
static inline void Torn_Step(Torn *t, uint32_t *n, LogJ *j, FlashKv *kv, void (*save)(void *io, const Torn *t), void *io)
{
    if (t->tears & 1u) {
        if (FlashKv_NeedsCompact(kv, 8u)) (void)FlashKv_Compact(kv);
        if (FlashKv_Put32(kv, TORN_KV_KEY, t->kv_ok + 1u)) { t->kv_ok++; save(io, t); }
        return;
    }
    ++*n;
    if (LogJ_Record(j, Torn_Time(*n), Torn_Reading(*n), Torn_Temp(*n)) && !j->pend) { t->n_ok = *n; save(io, t); }
}

/* «#T,<обривів>,<нечитабельних>,<сміття>,<втрат>,<NMI>,<правдивих у кільці>,<хибних>,<#X>[,END,<вирок>]\n».
 * PASS — підтвердженого не зникло, а порваний dw справді читався нечитабельним, і старт це пережив; NO-ECCD — жоден
 * обрив такого dw не дав. Нечитабельні при нулі NMI — теж PASS: ECCD погасило саме читання (flash_eccd.h), число записати. */
#define TORN_FORMAT_CAP 112u
static inline size_t Torn_Format(char *o, const Torn *t, const TornScan *s)
{
    const uint32_t f[] = { t->tears, t->unread, t->garbage, t->lost, t->nmi, s->good, s->lies, s->unread + s->junk };
    const char *end = t->tears < TORN_TARGET ? "" : t->lost ? ",END,LOST" : t->unread ? ",END,PASS" : ",END,NO-ECCD";
    size_t n = 0;
    o[n++] = '#'; o[n++] = 'T';
    for (size_t i = 0; i < sizeof f / sizeof f[0]; i++) { o[n++] = ','; n += logj_u32(o + n, f[i]); }
    while (*end) o[n++] = *end++;
    o[n++] = '\n';
    return n;
}

#endif /* SILKEN_TORN_BENCH_H */
