// SPDX-License-Identifier: AGPL-3.0-or-later
/*
 * test_flash_kv_model.c — [ARCH.28] модель двох сторінок Flash-KV: кожна біда на кожній операції.
 *
 * test_flash_kv.c тримає сценарії з іменами, стенд обривів — випадкову бурю; тут повний перебір. Сторінка мала й
 * ущільнюється що кілька записів, тож біди можна перебрати всі: обрив будь-якої операції (програмування лишає
 * один із пʼяти слідів, стирання — будь-яку підмножину dw, цілих чи зіпсованих), другий обрив на відновленні, хибне
 * читання, операція, що лягла попри «ні», мертва комірка обох родів (не бере запису · не стирається), відмова, FINI, що
 * читається через раз, комірка, чий запис прочитається аж із наступного старту.
 *
 * Оракул. Підтверджене — те, про що Put32 сказав 1. Після будь-якої біди Mount вдається, а Get32 віддає
 * підтверджене або новіше, яке встигли спробувати; старішого — ніколи.
 *
 * Мутація, що вбиває кожен інваріант flash_kv.c (найвужчий тест, який червоніє):
 *   I1  курсор стає на перший стертий dw, а не за останній зайнятий → test_a_cut_at_any_operation
 *   I2  FINI програмується до записів                               → test_a_cut_at_any_operation
 *   I3  стару сторінку стирають до побудови нової                   → test_a_cut_at_any_operation
 *   I4  kv_read вірить першому читанню                              → test_one_misread_anywhere
 *
 * Кремнію не атестує: які сліди лишає обрив насправді, судить стенд (RUNBOOK §6), а читання тут незалежні, тоді як
 * на чипі повтор може віддати кеш (flash_kv.c, I4).
 *
 * Build: make -C firmware/test flash_kv
 */
#include <stdio.h>
#include <string.h>

#include "../common/flash_kv.h"

static int tests_passed = 0;
static int tests_failed = 0;

#define RUN(name) do { \
    int _f = tests_failed; \
    late_nmi = 0; \
    margin = 1; \
    scar = -1; \
    printf("  %-58s", #name); \
    name(); \
    if (tests_failed == _f) { printf(" ✅\n"); tests_passed++; } \
} while (0)
#define ASSERT_TRUE(e) do { if (!(e)) { printf(" ❌ FAIL (line %d)\n", __LINE__); tests_failed++; return; } } while (0)

/* ── Дві сторінки ── */
enum { DWS = 8, OPS = 256 };
#define ERASED UINT64_MAX
#define UNDONE 0x0000FF0000000000ull    /* біти, яких обрив не встиг запрограмувати: ключ цілий, значення — ні */
#define SEQGONE 0x00000000FFFF0000ull   /* у заголовка стерлось саме поле seq: магія ціла, а seq — найвища */

typedef enum {
    WHOLE,
    GHOST,          /* читається стертим, а запису не бере */
    UNREADABLE,     /* ECCD → 0 (flash_eccd.h) */
    FADES,          /* ліг, та з другого старту вже не читається */
    WAKES,          /* навпаки: на першому старті не читається, далі — так */
    DEAD,           /* GHOST, якого не лікує й стирання */
    ASLEEP          /* запис бере, та показує його аж із наступного старту; стирання не лікує */
} Trace;
typedef struct { uint64_t v; uint8_t trace, born; } Dw;

/* Що лишає обірване програмування; обірване стирання — маска dw, що вціліли, і їхній слід (KEPT · TORN · STUCK · JUNK). */
enum { NOTHING, GHOSTLY, BROKEN, SPOILT, LANDED, FADING, WAKING, HOWS = FADING };
enum { KEPT = 0, TORN = 1 << DWS, STUCK = 2 << DWS, JUNK = 3 << DWS, MASKS = 4 << DWS };

/* Біда одного старту: номер операції чи читання; -1 — немає. */
typedef struct { int cut, how, refuse, landed, misread; uint64_t as; } Fault;
static const Fault NONE = { -1, 0, -1, -1, -1, 0 };
static Fault cut_at(Fault f, int n, int how)  { f.cut = n; f.how = how; return f; }
static Fault misread_at(int n, uint64_t as)   { Fault f = NONE; f.misread = n; f.as = as; return f; }
static Fault refuse_at(int n)                 { Fault f = NONE; f.refuse = n; return f; }
static Fault landed_at(int n)                 { Fault f = NONE; f.landed = n; return f; }

static Dw      flash[2 * DWS];
static Fault   fault;
static int     op, rd, dead, boots;
static int     late_nmi, nmi;       /* NMI запізнюється: нулем стає й наступне читання; 2 — а порваний dw віддає свій вміст */
static int     scar = -1;           /* dw, якого стирання не бере: тримає, що на ньому лежало; -1 — немає */
static uint16_t margin;             /* скільки вільних dw кличе ущільнення; 0 — сторінку пишуть до останнього */
static uint8_t erases[OPS];         /* котрі операції цього старту — стирання */

static uint64_t flash_read(void *io, uint32_t off)
{
    (void)io;
    const Dw *d = &flash[off / 8u];
    const int unreadable = d->trace == UNREADABLE || (d->trace == FADES && boots > d->born + 1) || (d->trace == WAKES && boots == d->born + 1)
                         || (d->trace == ASLEEP && d->v != ERASED && boots == d->born);
    uint64_t v = (d->trace == GHOST || d->trace == DEAD) ? ERASED : unreadable && late_nmi < 2 ? 0u : d->v;
    if (nmi) v = 0u;
    nmi = late_nmi && unreadable;
    return rd++ == fault.misread ? fault.as : v;
}

static int flash_program(void *io, uint32_t off, uint64_t v)
{
    (void)io;
    Dw *d = &flash[off / 8u];
    if (dead) return 0;
    const int n = op++;
    erases[n % OPS] = 0;
    dead = n == fault.cut;
    if (n == fault.refuse || (d->trace != WHOLE && d->trace != ASLEEP) || (d->v != ERASED && v)) return 0;   /* PROGERR: поверх записаного — лише нуль (RM0461 §3.3.8) */
    if (d->trace == ASLEEP) d->born = (uint8_t)boots;
    if (dead && fault.how == NOTHING) return 0;
    d->v = (dead && fault.how == SPOILT) ? v | UNDONE : v;
    if (dead && fault.how == GHOSTLY) d->trace = GHOST;
    if (dead && fault.how == BROKEN)  d->trace = UNREADABLE;
    if (dead && fault.how >= FADING)  { d->trace = fault.how == FADING ? FADES : WAKES; d->born = (uint8_t)boots; }
    return !dead && n != fault.landed;
}

static int flash_erase(void *io, uint8_t page)
{
    (void)io;
    if (dead) return 0;
    const int n = op++;
    erases[n % OPS] = 1;
    dead = n == fault.cut;
    if (n == fault.refuse) return 0;
    for (int i = 0; i < DWS; i++) {
        if (page * DWS + i == scar) continue;
        Dw *d = &flash[page * DWS + i];
        if (dead && (fault.how >> i & 1)) {
            const int left = fault.how >> DWS << DWS;
            if (d->v == ERASED) continue;
            if (left == TORN)  d->trace = UNREADABLE;
            if (left == STUCK) d->trace = GHOST;
            if (left == JUNK)  d->v |= i < 2 ? SEQGONE : UNDONE;
            continue;
        }
        d->v = ERASED;
        if (d->trace != DEAD && d->trace != ASLEEP) d->trace = WHOLE;
    }
    return !dead && n != fault.landed;
}
static const FlashKvOps flash_ops = { flash_read, flash_program, flash_erase };

/* ── Вузол і оракул ── */
static const uint8_t KEY[] = { 0x13, 0x14, 0x15 };   /* перший пишуть раз: далі його носить лише ущільнення */
enum { ONCE, RARE, OFTEN, KEYS };
static FlashKv     kv;
static uint32_t    sure[KEYS], tried[KEYS];
static int         put_no, compact_no;               /* відмови за живого живлення */
static const char *broken;

static void put(int k)
{
    if (dead) return;
    const int ok = FlashKv_Put32(&kv, KEY[k], ++tried[k]);
    if (dead) return;
    if (ok) sure[k] = tried[k]; else put_no++;
}

static void judge(void)
{
    for (int k = 0; k < KEYS && !dead; k++) {
        uint32_t v = 0;
        if (!FlashKv_Get32(&kv, KEY[k], &v)) v = 0;
        if (v < sure[k]) broken = "підтверджене зникло";
        if (v > tried[k]) broken = "віддано те, чого не писали";
    }
}

static void life(Fault f, int puts)
{
    fault = f;
    op = rd = dead = nmi = 0;
    boots++;
    memset(&kv, 0, sizeof kv);   /* скид: .bss у нулях — поле, якого Mount не виставив, не сміє вціліти з минулого життя */
    if (!FlashKv_Mount(&kv, &flash_ops, NULL, DWS) && !dead) broken = "не змонтувалось";
    if (broken) return;
    judge();
    if (sure[ONCE] == 0u) put(ONCE);
    for (int i = 0; i < puts && !dead; i++) {
        put(OFTEN);
        if (i % 3 == 0) put(RARE);
        if (!dead && FlashKv_NeedsCompact(&kv, margin) && !FlashKv_Compact(&kv) && !dead) compact_no++;
    }
    judge();
}

/* Свіжий вузол: журнал уже відформатовано, записів немає. */
static void factory(void)
{
    for (int i = 0; i < 2 * DWS; i++) flash[i] = (Dw){ ERASED, WHOLE, 0 };
    memset(sure, 0, sizeof sure);
    memset(tried, 0, sizeof tried);
    boots = 0;
    broken = NULL;
    fault = NONE;
    op = rd = dead = nmi = 0;
    if (!FlashKv_Mount(&kv, &flash_ops, NULL, DWS)) broken = "не відформатувалось";
    put_no = compact_no = 0;
}

/* Старт із бідою a, старт із бідою b, далі справне життя. 1 — усе підтверджене на місці. Довжину життя перебирають
 * там, де скид одразу після біди гірший за спокій: дальші ущільнення прибрали б її слід. */
enum { PUTS = 7, FEW = 3 };
static int survives(Fault a, int puts_a, Fault b, int puts_b)
{
    factory();
    life(a, puts_a);
    life(b, puts_b);
    life(NONE, FEW);
    life(NONE, 0);
    if (broken) printf(" %s: обрив %d/%x відмова %d лягла %d читання %d · потім обрив %d/%x відмова %d читання %d",
                       broken, a.cut, a.how, a.refuse, a.landed, a.misread, b.cut, b.how, b.refuse, b.misread);
    return !broken;
}

/* План старту: скільки в ньому операцій, читань і котрі операції — стирання. puts_b < 0 — план самого життя a. */
typedef struct { int ops, reads; uint8_t erase[OPS]; } Plan;
static Plan plan_of(Fault a, int puts_a, int puts_b)
{
    Plan p;
    factory();
    life(a, puts_a);
    if (puts_b >= 0) life(NONE, puts_b);
    p.ops = op;
    p.reads = rd;
    memcpy(p.erase, erases, sizeof p.erase);
    return p;
}

/* Підмножини вцілілих dw для подвійних бід: ніщо · усе · лише заголовок · лише тіло · верх · низ · тіло
 * нечитабельне · dw 0 лише читається стертим. */
static const int MASK[] = { 0x00, 0xFF, 0x03, 0xFC, 0xF0, 0x0F, 0xFC | TORN, 0x01 | STUCK };
enum { N_MASKS = sizeof MASK / sizeof MASK[0] };
static int hows(const Plan *p, int n)         { return p->erase[n] ? N_MASKS : HOWS; }
static int how(const Plan *p, int n, int i)   { return p->erase[n] ? MASK[i] : i; }

/* ── Біди ── */
static void test_a_cut_at_any_operation(void)
{
    for (margin = 0; margin < 2u; margin++)
        for (late_nmi = 0; late_nmi < 3; late_nmi++) {
            const Plan p = plan_of(NONE, PUTS, -1);
            ASSERT_TRUE(!broken && kv.seq > 2u && p.ops < OPS);    /* у житті, що перебирають, кілька ущільнень */
            for (int n = 0; n < p.ops; n++)
                for (int h = 0; h < (p.erase[n] ? (int)MASKS : (int)HOWS); h++) ASSERT_TRUE(survives(cut_at(NONE, n, h), PUTS, NONE, FEW));
        }
}

static void test_a_second_cut_during_recovery(void)
{
    const Plan p = plan_of(NONE, PUTS, -1);
    for (int n = 0; n < p.ops; n++)
        for (int i = 0; i < hows(&p, n); i++) {
            const Fault a = cut_at(NONE, n, how(&p, n, i));
            const Plan  q = plan_of(a, PUTS, FEW);
            for (int m = 0; m < q.ops; m++)
                for (int j = 0; j < hows(&q, m); j++) ASSERT_TRUE(survives(a, PUTS, cut_at(NONE, m, how(&q, m, j)), FEW));
        }
}

/* Хибне читання будь-де: у справному житті й після кожного обриву. */
static void test_one_misread_anywhere(void)
{
    static const uint64_t AS[] = { 0u, ERASED, UNDONE };
    for (int puts = 1; puts <= PUTS; puts++) {
        const Plan p = plan_of(NONE, puts, -1);
        for (int r = 0; r < p.reads; r++)
            for (int k = 0; k < 3; k++) ASSERT_TRUE(survives(misread_at(r, AS[k]), puts, NONE, FEW));
    }
    const Plan p = plan_of(NONE, PUTS, -1);
    for (int n = 0; n < p.ops; n++)
        for (int i = 0; i < hows(&p, n); i++) {
            const Fault a = cut_at(NONE, n, how(&p, n, i));
            const Plan  q = plan_of(a, PUTS, FEW);
            for (int r = 0; r < q.reads; r++) ASSERT_TRUE(survives(a, PUTS, misread_at(r, AS[r % 3]), FEW));
        }
}

/* Операція лягла, а сказано «ні» — HAL чи хибне перечитування. Обрив наступного стирання не сміє цього допекти. */
static void test_a_landed_write_is_not_a_refusal(void)
{
    const Plan p = plan_of(NONE, PUTS, -1);
    for (int n = 0; n < p.ops + p.reads; n++) {
        const Fault a = n < p.ops ? landed_at(n) : misread_at(n - p.ops, 0u);
        const Plan  q = plan_of(a, PUTS, -1);
        for (int m = n < p.ops ? n + 1 : 0; m < q.ops; m++)
            for (int j = 0; q.erase[m] && j < N_MASKS; j++) ASSERT_TRUE(survives(cut_at(a, m, MASK[j]), PUTS, NONE, FEW));
    }
}

/* Мертва комірка тіла не коштує нічого, хоч би якого роду: одна читається стертою, а запису не бере, другу не бере
 * стирання — і вона тримає старий запис. Мертвий заголовок спиняє ущільнення на свою сторінку — стеля шапки
 * flash_kv.c: журнал замовкає, а підтверджене ціле. (Заголовок сторінки 0 заводський старт уже записав, тож там
 * лишається тільки другий рід.) */
static void test_a_dead_cell_stops_nothing_but_a_header(void)
{
    for (int kind = 0; kind < 2; kind++)
        for (int c = kind ? 0 : 2; c < 2 * DWS; c++) {
            factory();
            if (kind) scar = c; else flash[c].trace = DEAD;
            life(NONE, 4 * PUTS);
            life(NONE, FEW);
            life(NONE, 0);
            if (kind && c % DWS < 2) {           /* спроба на мертвий заголовок — два стирання й жодного запису */
                op = 0;
                ASSERT_TRUE(!FlashKv_Compact(&kv) && op == 2 && erases[0] && erases[1]);
            }
            scar = -1;
            if (broken || (c % DWS >= 2 && (put_no || compact_no)))
                printf(" %s, комірка %d: %s, відмов запису %d, ущільнення %d", kind ? "не стирається" : "не бере запису", c, broken ? broken : "ціле", put_no, compact_no);
            ASSERT_TRUE(!broken);
            if (c % DWS >= 2) ASSERT_TRUE(put_no == 0 && compact_no == 0);
            else              ASSERT_TRUE(compact_no > 0);
        }
}

/* Обрив чи відмова поруч із коміркою, якої стирання не бере: вона тримає підтверджене колись, і недогашена не сміє ожити. */
static void test_a_fault_beside_a_cell_that_never_erases(void)
{
    for (int c = 0; c < 2 * DWS; c++) {
        if (c % DWS < 2) continue;
        scar = c;
        const Plan p = plan_of(NONE, PUTS, -1);
        ASSERT_TRUE(!broken && kv.seq > 2u && p.ops < OPS);
        for (int n = 0; n < p.ops; n++)
            for (int i = 0; i < hows(&p, n); i++) ASSERT_TRUE(survives(cut_at(NONE, n, how(&p, n, i)), PUTS, NONE, FEW));
        for (int puts = 1; puts <= PUTS; puts++) {        /* довжину життя перебирають: наступний запис сховав би слід */
            const Plan q = plan_of(NONE, puts, -1);
            for (int n = 0; n < q.ops; n++) ASSERT_TRUE(survives(refuse_at(n), puts, NONE, FEW));
        }
    }
}

/* Нулем гасять лише те, що пережило вдале стирання. Слід ОБІРВАНОГО стирання спершу стирають: dw, що лише читається
 * стертим, рятує тільки воно, і складати журнал поверх такої сторінки не можна. */
static void test_a_half_erased_page_is_erased_again_before_use(void)
{
    int seen = 0;
    const Plan p = plan_of(NONE, PUTS, -1);
    for (int n = 0; n < p.ops; n++)
        for (int left = KEPT; p.erase[n] && left < MASKS; left += TORN) {
            factory();
            life(cut_at(NONE, n, 0xFC | left), PUTS);     /* заголовок стерся, тіло — ні */
            life(NONE, 0);
            if (left == STUCK) continue;                  /* читається стертим: сліду не видно нікому */
            op = 0;
            ASSERT_TRUE(!broken && FlashKv_Compact(&kv) && erases[0]);
            seen++;
        }
    ASSERT_TRUE(seen > 0);
}

/* Чистий чип, а заголовок сторінки 0 мертвий: журнал береться з другої, а не мовчить від першого дня. */
static void test_first_life_takes_the_other_page_when_the_first_is_dead(void)
{
    for (int c = 0; c < 2; c++)
        for (int kind = 0; kind < 2; kind++) {
            for (int i = 0; i < 2 * DWS; i++) flash[i] = (Dw){ ERASED, WHOLE, 0 };
            memset(sure, 0, sizeof sure);
            memset(tried, 0, sizeof tried);
            boots = put_no = compact_no = 0;
            broken = NULL;
            flash[c] = kind ? (Dw){ UNDONE, WHOLE, 0 } : (Dw){ ERASED, DEAD, 0 };
            scar = kind ? c : -1;
            life(NONE, 1);
            life(NONE, 0);
            if (broken) printf(" заголовок %d: %s", c, broken);
            ASSERT_TRUE(!broken && put_no == 0 && sure[OFTEN] == 1u);
        }
}

/* Комірка, чий запис на перевірці мовчить, а зі старту читається. Небезпечна вона на місці FINI: ущільнення не вдалось, запис
 * пішов далі на стару сторінку, а недобудова з вищою seq після старту виграла б і поховала його. */
static void test_a_cell_that_reads_only_after_a_boot_costs_nothing(void)
{
    for (int c = 0; c < 2 * DWS; c++)
        for (int puts = 1; puts <= 4 * PUTS; puts++)
            for (int more = 0; more < 2; more++) {               /* підтверджене вже після невдалого ущільнення */
                factory();
                flash[c].trace = ASLEEP;
                life(NONE, puts);
                if (more) put(OFTEN);
                life(NONE, 0);
                if (broken) printf(" комірка %d, записів %d+%d: %s", c, puts, more, broken);
                ASSERT_TRUE(!broken);
            }
}

/* Гасять лише своє: монтування прочитало останній запис стертим, курсор став на нього, мікросхема відмовляє, бо там уже
 * записано, — і підтверджене мусить лишитись. */
static void test_a_slot_that_refused_is_not_zeroed(void)
{
    for (int puts = 1; puts <= PUTS; puts++) {
        factory();
        life(NONE, puts);
        Dw *last = &flash[kv.active * DWS + kv.write_idx - 1];
        ASSERT_TRUE(!broken && kv.write_idx > 2u && kv.write_idx < DWS);
        last->trace = GHOST;
        ASSERT_TRUE(FlashKv_Mount(&kv, &flash_ops, NULL, DWS) && &flash[kv.active * DWS + kv.write_idx] == last);
        last->trace = WHOLE;
        for (int k = 0; k < KEYS; k++) if (sure[k] && (uint8_t)(last->v >> 24) != KEY[k]) { put(k); break; }   /* інший ключ */
        judge();
        if (broken) printf(" записів %d: %s", puts, broken);
        ASSERT_TRUE(!broken);
    }
}

/* Після обриву стирання dw може читатись стертим, а запису не брати: ущільнення стирає сторінку вдруге й не
 * відкладається. */
static void test_compaction_after_a_cut_succeeds_at_once(void)
{
    const Plan p = plan_of(NONE, PUTS, -1);
    for (int n = 0; n < p.ops; n++)
        for (int h = 0; h < (p.erase[n] ? (int)MASKS : (int)HOWS); h++) {
            ASSERT_TRUE(survives(cut_at(NONE, n, h), PUTS, NONE, FEW));
            if (compact_no) printf(" обрив %d/%x: відмов ущільнення %d", n, h, compact_no);
            ASSERT_TRUE(compact_no == 0);
        }
}

/* Заголовків не читається жодного: журнал починають з нуля — вцілілих значень не віддають, бо вони старіші за
 * втрачені, — і одна відмова на цьому старті не вирок. */
static void test_one_refusal_on_ruined_pages_still_mounts(void)
{
    for (int n = 0; n < 5; n++)
        for (int landed = 0; landed < 2; landed++) {
            factory();
            life(cut_at(NONE, 9, NOTHING), PUTS);           /* обидві сторінки не чисті: недобудова поруч із головою */
            flash[0].trace = flash[DWS].trace = UNREADABLE;
            memset(sure, 0, sizeof sure);
            memset(tried, 0, sizeof tried);
            life(landed ? landed_at(n) : refuse_at(n), 0);
            life(NONE, FEW);
            life(NONE, 0);
            if (broken) printf(" операція %d: %s", n, broken);
            ASSERT_TRUE(!broken);
        }
}

/* FINI читається через раз: на першому старті так, далі — ні, або навпаки. Рятує сам старт: переносить журнал на свіжу
 * сторінку — чи прибирає недобудову, поки її FINI мовчить. Тож другий прохід дає після нього один запис без ущільнення:
 * воно зробило б те саме замість старту й сховало б, що той не зробив нічого. */
static void a_fini_that_flickers(int how)
{
    const Plan p = plan_of(NONE, PUTS, -1);
    for (int n = 0; n < p.ops; n++) {
        if (p.erase[n]) continue;
        const Fault a = cut_at(NONE, n, how);
        for (int puts = 0; puts < 2; puts++) ASSERT_TRUE(survives(a, PUTS, NONE, puts));
        factory();
        life(a, PUTS);
        life(NONE, 0);
        put(OFTEN);
        life(NONE, 0);
        if (broken) printf(" %s: обрив %d/%x, далі один запис без ущільнення", broken, n, a.how);
        ASSERT_TRUE(!broken);
    }
}
static void test_a_fini_that_fades_costs_nothing(void) { a_fini_that_flickers(FADING); }
static void test_a_fini_that_wakes_costs_nothing(void) { a_fini_that_flickers(WAKING); }

/* Операція не відбулась: у справному житті й після кожного обриву. */
static void test_one_refusal_anywhere(void)
{
    for (int puts = 1; puts <= PUTS; puts++) {
        const Plan p = plan_of(NONE, puts, -1);
        for (int n = 0; n < p.ops; n++) ASSERT_TRUE(survives(refuse_at(n), puts, NONE, FEW));
    }
    const Plan p = plan_of(NONE, PUTS, -1);
    for (int n = 0; n < p.ops; n++)
        for (int i = 0; i < hows(&p, n); i++) {
            const Fault a = cut_at(NONE, n, how(&p, n, i));
            for (int puts = 0; puts <= FEW; puts++) {
                const Plan q = plan_of(a, PUTS, puts);
                for (int m = 0; m < q.ops; m++) ASSERT_TRUE(survives(a, PUTS, refuse_at(m), puts));
            }
        }
}

int main(void)
{
    printf("\n[ARCH.28] Flash-KV — модель сторінки: кожна біда на кожній операції\n");
    RUN(test_a_cut_at_any_operation);
    RUN(test_a_second_cut_during_recovery);
    RUN(test_one_misread_anywhere);
    RUN(test_a_landed_write_is_not_a_refusal);
    RUN(test_a_dead_cell_stops_nothing_but_a_header);
    RUN(test_a_fault_beside_a_cell_that_never_erases);
    RUN(test_a_half_erased_page_is_erased_again_before_use);
    RUN(test_first_life_takes_the_other_page_when_the_first_is_dead);
    RUN(test_a_cell_that_reads_only_after_a_boot_costs_nothing);
    RUN(test_a_slot_that_refused_is_not_zeroed);
    RUN(test_compaction_after_a_cut_succeeds_at_once);
    RUN(test_one_refusal_on_ruined_pages_still_mounts);
    RUN(test_a_fini_that_fades_costs_nothing);
    RUN(test_a_fini_that_wakes_costs_nothing);
    RUN(test_one_refusal_anywhere);
    printf("\n  %d passed, %d failed\n\n", tests_passed, tests_failed);
    return tests_failed ? 1 : 0;
}
