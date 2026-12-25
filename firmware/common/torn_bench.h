// SPDX-License-Identifier: AGPL-3.0-or-later
/*
 * torn_bench.h — [FW.70 · ARCH.28] стенд обривів: плата сама рве власний запис у Flash і звіряє, що вціліло.
 *
 * Навіщо. Один dw програмується ≈ 82 мкс, і рукою (RST чи дріт) у це вікно не влучити, а журнал логера й
 * Flash-KV стоять на твердженні «обрив коштує один запис, а не історію». Тут обриває пес: строк короткий і
 * випадковий, рахує його LSI, тож укус не привʼязаний до фази запису. Ядро під час програмування стоїть (код — у тій самій
 * Flash), тому обробник переривання чи програмний скид у вікно не влучили б ніколи, а пес — окреме залізо.
 *
 * Коло. Старт (Torn_Start: чий це скид) → монтування обох сховищ → звірка (Torn_Judge) → рядок `#T` → пес на
 * 64–192 мс → запис без упину (Torn_Step), доки не вкусить. Парна серія — журнал, непарна — Flash-KV з ущільненням.
 *
 * Звідки правда. Вимір несе власний номер: час — n × каденс, показ і температура — функції n. Тож кожен рядок
 * журналу сам каже, чи він правдивий. Номер, чий запис не повернувся до укусу, пишеться знову, тому підтверджені
 * йдуть поспіль, і звірка судить усю історію, а не лише останній: скид посеред операції робить сумнівним вміст Flash, а
 * не самого обірваного dw (RM0461 §3.3.6). У KV значення — підтверджене або наступне за ним, а давній запис, зроблений
 * раз до першого обриву, береже лише ущільнення.
 *
 * Поза вироком — два числа про припущення коду (flash_kv.c, I4 · logger_journal.h, logj_rd · flash_eccd.h): скільки обірваних dw
 * читались по-різному і скільки разів справний, прочитаний одразу після такого, став нулем, бо на нього ліг запізнілий NMI. Їх
 * лічить torn_reread, і сховища таке витримують. Але друге число бачить лише NMI, що влучив у наступне читання. Той, що спізнився
 * за витримку вікна (flash_eccd.h) і прийшов між читаннями, застає обробник поза вікном, і старт крутиться до пса, здебільшого
 * вже на монтуванні. Тож запізнілий NMI — це насамперед код 4 чи рядки, що стали, а нуль у другому числі щось каже лише разом
 * із PASS.
 *
 * PASS стверджує все разом: кожна серія підтвердила не менше записів, ніж вимагає TORN_WROTE · на кожному старті все
 * підтверджене на місці · кожен скид — укус пса в серії, а не кнопка, збій чи старт, що завис · порваний dw читався
 * нечитабельним в обох сховищах. Чого бракує, каже інше слово (Torn_Format).
 *
 * Стелі. Рве СКИД, не втрата живлення — напруга тут не сповзає. USB посеред прогону висмикують руками: лічба тоді
 * починається з нуля, а знайдену доти втрату й код збою памʼятає сама Flash-KV (кнопку й просіле живлення вимкнення
 * прощає). Чого після нього не знає ніхто, крім рядка на екрані, — чи не зникло все разом (порожні сховища — як на
 * чистій платі) і чи дожили найновіші записи; тому останній вимір і значення KV людина звіряє сама. Старт, що завис,
 * видно лише з тиші, доки його не розбудить пес (а завис ще до пса — то й завжди), і вимкнення тієї миті стирає
 * слід: від вимкнення посеред справного старту його не відрізнити. Серія, що зависла вже після свого мінімуму
 * записів, від обірваної не відрізняється — будить її той самий короткий пес. «Сміття» в KV ловить crc16, і окремо
 * його тут не лічать. Плату дерева на це не беруть — сторінки зношуються.
 *
 * One-Home: образ стенда й host-тест (`make -C firmware/test torn_bench`) компілюють цей самий код. Кроки — RUNBOOK §6.
 */
#ifndef SILKEN_TORN_BENCH_H
#define SILKEN_TORN_BENCH_H

#include "flash_kv.h"
#include "logger_journal.h"
#include "reset_cause.h"

#define TORN_MAGIC   0x544F524Eu   /* "TORN" */
#define TORN_TARGET  400u
#define TORN_KV_KEY  0xF0u         /* поза реєстром 03_01 §2.3.1: лише стенд, сторінки після нього стирають */
#define TORN_KV_OLD  0xF1u         /* там само; давній запис: TORN_MAGIC, після збою — плюс його код, після втрати — 0 */
#define TORN_CAD_MIN 1u            /* найменший: час n × каденс у u32 вистачає довше, ніж служать сторінки */
#define TORN_REREADS 8u

/* Фаза: старт іще йде · пес озброєний, далі +1 за кожен підтверджений запис · серія писала, а не зависла на початку.
 * Поріг — у кілька разів менший за найкоротшу здорову серію. */
enum { TORN_BOOT, TORN_ARMED, TORN_WROTE = TORN_ARMED + 32 };

/* Стан між скидами: вісім слів, у прошивці — регістри RTC. */
typedef struct {
    uint32_t build;       /* чий прогін (Torn_Build): регістри переживають і перепрошивку */
    uint16_t tears;       /* обривів звірено — номер рядка; парний — далі пише журнал, непарний — KV */
    uint8_t  phase;
    uint8_t  odd_cause;   /* код чужого скиду (reset_cause.h): останнього, а якщо був збій — його */
    uint32_t n_ok;        /* останній вимір, чия пара записалась до кінця */
    uint32_t kv_ok;       /* останнє значення KV, чий запис повернувся */
    uint8_t  unread[2];   /* обривів, що лишили нечитабельний dw (ECCD → 0): журнал · KV */
    uint16_t garbage;     /* обривів, що лишили в журналі сміття без ECCD: рядок, який бреше */
    uint16_t odd;         /* скидів, що не укус пса в серії */
    uint16_t lost;        /* звірок, де зникло підтверджене, і серій, що не дійшли TORN_WROTE: має бути 0 */
    uint16_t fickle;      /* обірваних dw, що читались по-різному */
    uint16_t late;        /* разів, коли справний dw одразу після обірваного прочитався нулем */
    uint32_t nmi;         /* повернень NMI_Handler за весь прогін */
} Torn;
_Static_assert(sizeof(Torn) == 32u && TORN_TARGET / 2u <= UINT8_MAX, "[FW.70] стан стенда — рівно вісім регістрів");

/* Що звірка побачила на цьому старті. */
typedef struct {
    uint32_t last_n;      /* останній правдивий вимір журналу; 0 — жодного */
    uint32_t run;         /* скільки їх поспіль, від last_n назад */
    uint32_t lies;        /* рядків виміру, що брешуть */
    uint32_t broken;      /* рядків `#X` */
    uint32_t kv;          /* значення KV; 0 — немає */
} TornScan;

static inline uint32_t Torn_Time(uint32_t n)    { return n * TORN_CAD_MIN * 60u; }
static inline uint16_t Torn_Reading(uint32_t n) { return (uint16_t)(n % 60000u); }
static inline int8_t   Torn_Temp(uint32_t n)    { return (int8_t)((int32_t)((n * 7u) % 200u) - 80); }

static inline int torn_true(const LogJRec *r)
{
    uint32_t n = r->t_s / Torn_Time(1u);
    return Torn_Time(n) == r->t_s && r->reading == Torn_Reading(n) && r->temp == Torn_Temp(n);
}

/* Відбиток образу, FNV-1a по словах: інша збірка починає свій прогін, а не друкує вирок попередньої. */
static inline uint32_t Torn_Build(const uint32_t *image, uint32_t words)
{
    uint32_t h = TORN_MAGIC;
    for (uint32_t i = 0; i < words; i++) h = (h ^ image[i]) * 16777619u;
    return h | 1u;                       /* нуль — регістри після ввімкнення */
}

/* Чужий скид, з яким прогін спиняють. Кнопка й просіле живлення — не він: то рука людини. */
static inline int torn_fault(uint32_t cause) { return cause > SILKEN_RESET_PIN; }

/* Перша дія старту, ще до пса: старт, що зависне далі, лишить у регістрах TORN_BOOT, і наступний, кого пес таки
 * розбудить, прочитає це як чужий скид. 1 — цей прогін іще не писав: за еталон беруть, що є. */
static inline uint8_t Torn_Start(Torn *t, uint32_t build, uint8_t cause)
{
    if (t->build != build) { *t = (Torn){ .build = build }; return 1u; }
    if (t->tears >= TORN_TARGET) return 0u;                       /* вирок сказано: RST лише друкує його знову */
    const uint8_t fresh = t->tears == 0u && t->phase == TORN_BOOT;
    if (cause != SILKEN_RESET_IWDG || t->phase == TORN_BOOT) {
        t->odd++;
        if (!torn_fault(t->odd_cause)) t->odd_cause = cause;
    } else if (t->phase < TORN_WROTE) t->lost++;                  /* сховище мовчало, або серія зависла на початку */
    t->phase = TORN_BOOT;
    return fresh;
}

static inline void Torn_Scan(const LogJ *j, const FlashKv *kv, TornScan *s)
{
    LogJIter it;
    LogJRec  r;
    uint32_t first = 1u;
    *s = (TornScan){0};
    LogJ_Iter_Begin(&it, j);
    while (LogJ_Iter_Next(&it, &r)) {
        if (r.kind == LOGJ_REC_CORRUPT) { s->broken++; continue; }
        if (r.kind != LOGJ_REC_MEAS) continue;
        if (!torn_true(&r)) { s->lies++; continue; }
        const uint32_t n = r.t_s / Torn_Time(1u);
        if (n > s->last_n + 1u) first = n;                        /* пропуск: поспіль — лише звідси */
        if (n > s->last_n) s->last_n = n;
    }
    s->run = s->last_n + 1u - first;
    (void)FlashKv_Get32(kv, TORN_KV_KEY, &s->kv);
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

static inline uint8_t torn_kv_tail(const FlashKv *kv)
{
    if (kv->write_idx == 0u) return 0u;
    return kv->ops->read_dw(kv->io, ((uint32_t)kv->active * kv->page_dws + kv->write_idx - 1u) * 8u) == 0u;
}

/* Обірваний dw — останній зайнятий, а коли обрив лишив його стертим, то перший вільний; справний — заголовок тієї ж сторінки, бо
 * його монтування щойно прийняло. Читають повз сховище, по разу, навпереміну: NMI, що запізнився рівно на читання, лягає так лише
 * на заголовок, а обірваний щоразу береться з Flash наново. Кеш даних образ на цей час вимикає (RM0461 §3.3.5) — сміття без ECC-помилки він
 * віддавав би тим самим. */
static inline void torn_reread(Torn *t, uint64_t (*read_dw)(void *io, uint32_t byte_off), void *io, uint32_t head, uint32_t widx, uint32_t page_dws)
{
    for (uint32_t i = widx - 1u; i <= widx && i < page_dws; i++) {
        uint64_t first = 0u;
        uint16_t fickle = 0u;
        (void)read_dw(io, head * 8u);
        for (uint32_t r = 0u; r < TORN_REREADS; r++) {
            const uint64_t dw = read_dw(io, (head + i) * 8u);
            if (read_dw(io, head * 8u) == 0u) t->late++;
            if (r == 0u) first = dw;
            else if (dw != first) fickle = 1u;
        }
        t->fickle += fickle;
    }
}

/* Чи все підтверджене в журналі на місці. Кільце тримає всі сторінки, крім тієї, яку саме стирає; пів сторінки
 * запасу — на якорі стартів і порвані dw. Ще одну може забрати сміття, що назвалось рівно «наступною» сторінкою (межа
 * logger_journal.h): історія ціла, а вирок — LOST. Ознака — сотні рядків `#X`; на моделі — раз на тисячі прогонів. Так само —
 * плата, чиєї сторінки журнал не бере й обходить: виміри цілі, а обіцяного кільця немає. */
static inline int torn_whole(const LogJ *j, uint32_t n_ok, const TornScan *s)
{
    const uint32_t kept = LOGJ_GUARANTEED_MEAS(j->n_pages, j->page_dws) - j->page_dws;
    return s->last_n >= n_ok && s->run >= s->last_n - n_ok + (n_ok < kept ? n_ok : kept);
}

static inline int torn_put(FlashKv *kv, uint8_t key, uint32_t v)
{
    if (FlashKv_NeedsCompact(kv, 8u)) (void)FlashKv_Compact(kv);
    return FlashKv_Put32(kv, key, v);
}

/* Звірка після скиду. Обидва сховища вже змонтовано; *nmi росте й на цих читаннях, тож додається наприкінці. */
static inline void Torn_Judge(Torn *t, uint8_t fresh, const LogJ *j, FlashKv *kv, const volatile uint32_t *nmi, TornScan *s)
{
    uint32_t old = 0u;
    Torn_Scan(j, kv, s);
    if (t->tears >= TORN_TARGET) return;
    if (fresh) {
        /* Останнє прочитане міг порвати саме цей скид, тож підтвердженим беремо те, що перед ним. KV пишуть лише
         * після журналу: порожній журнал при живому KV — теж утрата. */
        t->n_ok  = s->last_n > 2u ? s->last_n - 2u : (s->kv != 0u);
        t->kv_ok = s->kv ? s->kv - 1u : 0u;
        if (s->last_n == 0u && s->kv == 0u) (void)torn_put(kv, TORN_KV_OLD, TORN_MAGIC);
    } else {
        const uint8_t store = t->tears & 1u;
        const uint8_t tail  = store ? torn_kv_tail(kv) : torn_tail(j);
        if (tail == 1u) t->unread[store]++;
        if (tail == 2u) t->garbage++;
        if (store && kv->write_idx) torn_reread(t, kv->ops->read_dw, kv->io, (uint32_t)kv->active * kv->page_dws, kv->write_idx, kv->page_dws);
        if (!store && j->open)      torn_reread(t, j->ops->read_dw, j->io, (uint32_t)j->cur * j->page_dws, j->widx, j->page_dws);
        t->tears++;
    }
    (void)FlashKv_Get32(kv, TORN_KV_OLD, &old);
    const uint32_t code = old - TORN_MAGIC;                       /* 0 — чисто; код — збій, що стався ще до вимкнення */
    if (code > SILKEN_RESET_CAUSE_MAX || s->kv - t->kv_ok > 1u || !torn_whole(j, t->n_ok, s)) t->lost++;
    else if (code != 0u && !torn_fault(t->odd_cause)) { t->odd++; t->odd_cause = (uint8_t)code; }
    const uint32_t note = t->lost ? 0u : torn_fault(t->odd_cause) ? TORN_MAGIC + t->odd_cause : old;
    if (note != old) (void)torn_put(kv, TORN_KV_OLD, note);       /* регістри зітре вимкнення, а це — лише стирання */
    /* Порожньо геть усе, хоч регістри памʼятають записи: історія зникла — або сторінки стерто під повторний прогін, а
     * живлення ще не знімали. Вирок сказано, і писати далі не можна: на чистих сховищах прогін після POR почнеться наново. */
    if (!fresh && old == 0u && s->last_n == 0u && s->kv == 0u) t->tears = TORN_TARGET;
    t->nmi += *nmi;
}

/* Один запис. save кладе стан у регістри, щойно запис підтверджено, — після укусу він і є правдою. */
static inline void Torn_Step(Torn *t, uint32_t *n, LogJ *j, FlashKv *kv, void (*save)(void *io, const Torn *t), void *io)
{
    if (t->tears & 1u) {
        if (!torn_put(kv, TORN_KV_KEY, t->kv_ok + 1u)) return;
        t->kv_ok++;
    } else {
        ++*n;
        if (!LogJ_Record(j, Torn_Time(*n), Torn_Reading(*n), Torn_Temp(*n))) { *n = t->n_ok; return; }
        if (j->pend) return;
        t->n_ok = *n;
    }
    if (t->phase < TORN_WROTE) t->phase++;
    save(io, t);
}

/* «#T,<рядок>,<нечитабельних: журнал>,<KV>,<сміття>,<втрат>,<чужих скидів>,<код>,<NMI>,<останній вимір>,
 *  <поспіль>,<значення KV>,<хибних рядків>,<#X>,<через раз>,<нулем після порваного>[,END,<вирок>]\n». Що каже кожне слово
 *  людині — RUNBOOK §6, крок (6).
 * Нечитабельні при нулі NMI — теж PASS: ECCD погасило саме читання (flash_eccd.h). */
#define TORN_FORMAT_CAP 160u
static inline size_t Torn_Format(char *o, const Torn *t, const TornScan *s)
{
    const uint32_t f[] = { t->tears, t->unread[0], t->unread[1], t->garbage, t->lost, t->odd, t->odd_cause, t->nmi,
                           s->last_n, s->run, s->kv, s->lies, s->broken, t->fickle, t->late };
    const char *end = t->tears < TORN_TARGET ? ""
                    : t->lost ? ",END,LOST"
                    : t->odd ? ",END,RESET"
                    : t->unread[0] && t->unread[1] ? ",END,PASS" : ",END,NO-ECCD";
    size_t n = 0;
    o[n++] = '#'; o[n++] = 'T';
    for (size_t i = 0; i < sizeof f / sizeof f[0]; i++) { o[n++] = ','; n += logj_u32(o + n, f[i]); }
    while (*end) o[n++] = *end++;
    o[n++] = '\n';
    return n;
}

#endif /* SILKEN_TORN_BENCH_H */
