// SPDX-License-Identifier: AGPL-3.0-or-later
/*
 * test_torn_bench.c — [FW.70 · ARCH.28] стенд обривів (torn_bench.h) на Flash, що рветься посеред операції.
 *
 * Мікросхема-мок вмирає за годинником, як від пса: стирання триває в сотні разів довше за запис, тож і рветься
 * відповідно часто. Обірваний dw лишається стертим, нечитабельним (0), сміттям або цілим без відповіді; обірване
 * стирання — непочатим, напівстертим чи завершеним без відповіді. Прогін — ті самі 400 обривів, що й на платі, а судять
 * його за словом у кінці рядка: здоровому — PASS, а зіпсованому сховищу, загубленій історії, чужому скиду чи
 * зниклому живленню — ні. Кожна ознака вироку має тут свій зіпсований випадок. Порядок старту повторює Torn_Enter і
 * Torn_Run (soldier/main.c); самі руки судить віртуальна плата, сцени storm і storm_control.
 *
 * Build: make -C firmware/test torn_bench
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "../common/torn_bench.h"

static int tests_passed = 0;
static int tests_failed = 0;

#define RUN(name) do { \
    int _f = tests_failed; \
    printf("  %-66s", #name); \
    name(); \
    if (tests_failed == _f) { printf(" ✅\n"); tests_passed++; } \
} while (0)
#define ASSERT_EQ(a, b) do { \
    long long _a = (long long)(a), _b = (long long)(b); \
    if (_a != _b) { \
        printf(" ❌ FAIL (line %d: got %lld, expected %lld)\n", __LINE__, _a, _b); \
        tests_failed++; return; \
    } \
} while (0)
#define ASSERT_TRUE(e) ASSERT_EQ(!!(e), 1)
#define ASSERT_ENDS(row, word) do { \
    if (!ends(row, word)) { printf(" ❌ FAIL (line %d: «%.*s», expected «%s»)\n", __LINE__, (int)strcspn(row, "\n"), row, word); \
        tests_failed++; return; } \
} while (0)

enum { PAGES = 18, DWS = 256 };
enum { PROGRAM_US = 82, ERASE_US = 22000, STEP_US = 20 };   /* DS13105 Table 66; STEP_US — ядро між операціями */
/* Що з мікросхемою: не пише · каже «ок» і не пише · не стирає · стирає ще й сусідню сторінку · зрідка чесно відмовляє. */
enum { NONE, PROGRAM_DEAD, PROGRAM_LIES, ERASE_DEAD, ERASE_WIDE, REFUSES };

typedef struct {
    uint64_t dw[PAGES * DWS];
    uint8_t  ghost[PAGES * DWS];     /* читається стертим, запису не бере */
    int      flaw, from;             /* вада й номер обриву, з якого вона діє */
    int      never_eccd;             /* обірваний dw ніколи не читається нечитабельним */
    int      flickers;               /* обірваний запис читається через раз: то цілим, то нечитабельним (1) чи стертим (2) */
    uint8_t  flick[PAGES * DWS];
    int      late;                   /* NMI нечитабельного dw приходить аж у наступне читання: 1 — сам він і тоді 0, 2 — віддає сміття.
                                      * NMI між читаннями host не має: плата тоді крутиться — судить storm_control віртуальної плати */
} Chip;

typedef struct {
    Torn     regs;                   /* регістри RTC: переживають скид, але не живлення */
    uint32_t build;
    uint8_t  cause;                  /* чим скінчився минулий старт */
    LogJ     j;
    FlashKv  kv;
    TornScan s;
    char     row[TORN_FORMAT_CAP + 1];
} Rig;

static Chip      J, K;               /* журнал · Flash-KV */
static Rig       G;
static int32_t   fuse;
static int       dead, weak_on, nmi_late;
static uint64_t *weak, *weak_old;    /* обірваний dw, що раз прочитається цілим, а згодом — ні */
static uint32_t  rnd_state, flicked;  /* flicked — скільки обірваних dw читаються через раз */

static uint32_t rnd(void) { rnd_state ^= rnd_state << 13; rnd_state ^= rnd_state >> 17; return rnd_state ^= rnd_state << 5; }
static uint64_t rnd64(void) { return ((uint64_t)rnd() << 32) | rnd(); }
static int dies(int32_t us) { if (dead) return 1; if (fuse > us) { fuse -= us; return 0; } dead = 1; return 1; }
static int ends(const char *row, const char *word) { const char *e = strstr(row, ",END,"); return e && !strncmp(e + 5, word, strlen(word)) && e[5 + strlen(word)] == '\n'; }
static int faulty(const Chip *c, int flaw) { return c->flaw == flaw && G.regs.tears >= c->from; }

static uint64_t chip_read(void *io, uint32_t off)
{
    const Chip *c = io;
    const uint64_t dw = c->dw[off / 8u];
    const int hit = nmi_late;
    nmi_late = c->late && dw == 0u;
    if (hit) return 0u;
    if (c->flick[off / 8u] && (rnd() & 1u)) return c->flickers == 2 ? UINT64_MAX : 0u;
    return (c->late == 2 && dw == 0u) ? 0x5A5A5A5A5A5A5A5Aull : dw;
}
static int chip_program(void *io, uint32_t off, uint64_t v)
{
    Chip *c = io;
    uint64_t *d = &c->dw[off / 8u];
    if (dead || faulty(c, PROGRAM_DEAD)) return 0;
    if (faulty(c, PROGRAM_LIES)) return !dies(PROGRAM_US);
    if (faulty(c, REFUSES) && rnd() % 500u == 0u) return 0;
    if (v && (*d != UINT64_MAX || c->ghost[off / 8u])) return 0;   /* PROGERR: поверх записаного — лише нуль (RM0461 §3.3.8); ghost: чи
                                                                    * візьме запис обірваний dw, що читається стертим, довідник
                                                                    * не каже — тут не бере */
    if (!dies(PROGRAM_US)) { *d = v; return 1; }
    switch (rnd() % 4u) {
    case 0:  c->ghost[off / 8u] = rnd() & 1u; break;
    case 1:  *d = c->never_eccd ? UINT64_MAX : 0u; break;  /* ECCD → 0 */
    case 2:  *d = v | rnd64(); break;                      /* недописаний, ECC «зійшовся» */
    default: *d = v;                                       /* дописаний, а відповіді вже немає */
        if (weak_on) weak = d;
        c->flick[off / 8u] = c->flickers && off / 8u % DWS >= 2u;   /* FINI через раз — стеля flash_kv.c, не про неї тут */
        flicked += c->flick[off / 8u];
    }
    return 0;
}
static int chip_erase(void *io, uint8_t page)
{
    Chip *c = io;
    uint64_t *d = &c->dw[(uint32_t)page * DWS];
    if (dead || faulty(c, ERASE_DEAD)) return 0;
    const int cut = dies(ERASE_US), how = cut ? (int)(rnd() % 3u) : 2;
    if (how == 1) for (int i = 0; i < DWS; i++) d[i] = rnd() % 4u ? d[i] | rnd64() : c->never_eccd ? UINT64_MAX : 0u;
    if (how == 2) {
        memset(d, 0xFF, DWS * 8u); memset(&c->ghost[(uint32_t)page * DWS], 0, DWS); memset(&c->flick[(uint32_t)page * DWS], 0, DWS);
        if (weak >= d && weak < d + DWS) weak = NULL;                /* стерта комірка обриву вже не памʼятає */
        if (weak_old >= d && weak_old < d + DWS) weak_old = NULL;
    }
    if (faulty(c, ERASE_WIDE)) memset(&c->dw[(page + 1u) % (c == &K ? 2u : PAGES) * DWS], 0xFF, DWS * 8u);
    return !cut;
}

static const LogJOps    journal_ops = { chip_read, chip_program, chip_erase };
static const FlashKvOps kv_ops      = { chip_read, chip_program, chip_erase };

static void save(void *io, const Torn *t) { if (!dead) *(Torn *)io = *t; }   /* після укусу регістрів уже не пишуть */

/* Чиста плата: сховища стерті, прошито збірку build. */
static void blank(uint32_t seed)
{
    memset(&J, 0, sizeof J); memset(&K, 0, sizeof K); memset(&G, 0, sizeof G);
    memset(J.dw, 0xFF, sizeof J.dw); memset(K.dw, 0xFF, sizeof K.dw);
    rnd_state = seed; weak_on = nmi_late = 0; weak = weak_old = NULL; flicked = 0;
    G.build = 0xB1D1u; G.cause = SILKEN_RESET_POWER_ON;
}

/* Старт до рядка включно; hang — ядро зависло одразу після першої дії, і будить його довгий пес. */
static void start(int hang)
{
    static const volatile uint32_t nmi = 3u;
    fuse = INT32_MAX; dead = 0;
    if (weak_old) *weak_old = 0u;
    weak_old = weak; weak = NULL;
    Torn t = G.regs;
    const uint8_t fresh = Torn_Start(&t, G.build, G.cause);
    save(&G.regs, &t);
    G.cause = SILKEN_RESET_IWDG;
    if (hang) return;
    (void)LogJ_Mount(&G.j, &journal_ops, &J, DWS, PAGES, TORN_CAD_MIN);
    (void)FlashKv_Mount(&G.kv, &kv_ops, &K, DWS);
    Torn_Judge(&t, fresh, &G.j, &G.kv, &nmi, &G.s);
    save(&G.regs, &t);
    G.row[Torn_Format(G.row, &t, &G.s)] = '\0';
}

/* Серія запису до укусу: 64–192 мс. Після stall підтверджених записів ядро зависає, і будить його той самий пес. */
static void series_with(uint32_t stall)
{
    Torn t = G.regs;
    uint32_t n = t.n_ok;
    const uint32_t enough = (t.tears & 1u) ? t.kv_ok + stall : t.n_ok + 2u * stall;
    LogJ_Arm_Boot(&G.j, G.cause, 0u);
    t.phase = TORN_ARMED;
    save(&G.regs, &t);
    fuse = 64000 + (int32_t)(rnd() % 128000u);
    while (!dead && ((t.tears & 1u) ? t.kv_ok : t.n_ok) < enough) { (void)dies(STEP_US); Torn_Step(&t, &n, &G.j, &G.kv, save, &G.regs); }
}
static void series(void) { series_with(1000000u); }

static void power_cut(void) { memset(&G.regs, 0, sizeof G.regs); G.cause = SILKEN_RESET_POWER_ON; }
static void go_on(uint32_t tears) { while (G.regs.tears < tears) { series(); start(0); } }
static const char *finish(void) { go_on(TORN_TARGET); return G.row; }
static const char *verdict(void) { start(0); return finish(); }

/* Число рядка `#T` за місцем, як його лічить людина з RUNBOOK §6, крок (6): перше — номер обриву. */
static uint32_t shown(const char *row, int place)
{
    while (place--) row = strchr(row, ',') + 1;
    return (uint32_t)strtoul(row, NULL, 10);
}

/* Сторінки журналу з чинним заголовком, від найстарішої. */
static int journal_pages(uint8_t out[PAGES])
{
    int n = 0;
    for (int age = PAGES - 1; age >= 0; age--)
        for (uint8_t p = 0; p < PAGES; p++)
            if (logj_page_ok(J.dw[p * DWS]) && logj_page_seq(J.dw[p * DWS]) == (uint8_t)(G.j.seq - age)) out[n++] = p;
    return n;
}

static void test_a_healthy_board_passes(void)
{
    for (uint32_t seed = 1; seed <= 6; seed++) {
        blank(seed);
        ASSERT_ENDS(verdict(), "PASS");
        ASSERT_EQ(G.regs.tears, TORN_TARGET);
        ASSERT_EQ(G.regs.odd, 0);
        ASSERT_TRUE(G.regs.garbage > 0);                    /* обриви справді лишають усі три сліди */
        ASSERT_TRUE(G.s.run > LOGJ_GUARANTEED_MEAS(PAGES, DWS) - DWS);
    }
}

/* Чого не підтверджено, того й не загублено: обірваний dw раз прочитався цілим, а через старт — ні; запис, про який
 * мікросхема чесно сказала «ні». */
static void test_an_unconfirmed_record_is_not_a_loss(void)
{
    for (uint32_t seed = 1; seed <= 4; seed++) {
        blank(seed);
        weak_on = 1;
        ASSERT_ENDS(verdict(), "PASS");
        blank(seed);
        J.flaw = K.flaw = REFUSES;
        ASSERT_ENDS(verdict(), "PASS");
    }
}

/* Німе сховище нічого й не губить — судить те, що воно мало писати в кожній серії; те, що стирає зайве, коротшає. */
static void test_a_broken_store_is_no_pass(void)
{
    for (int flaw = PROGRAM_DEAD; flaw <= ERASE_WIDE; flaw++)
        for (int from = 0; from <= 60; from += 60)
            for (int kv = 0; kv < 2; kv++) {
                blank((uint32_t)(flaw * 100 + from + kv + 1));
                (kv ? &K : &J)->flaw = flaw;
                (kv ? &K : &J)->from = from;
                ASSERT_ENDS(verdict(), "LOST");
                ASSERT_TRUE((kv ? G.s.last_n : G.s.kv) > 10000u);   /* друге сховище прогін і тоді перевіряє до кінця */
            }
}

/* Зникло підтверджене: давнє, за цілого останнього запису, або сам останній. */
static void test_a_lost_record_is_a_loss_however_old(void)
{
    uint8_t p[PAGES];
    for (int what = 0; what < 6; what++) {
        blank((uint32_t)what + 31u);
        start(0);
        go_on(201);
        ASSERT_EQ(G.regs.lost, 0);
        ASSERT_TRUE(journal_pages(p) >= PAGES - 1);
        if (what == 0) for (int i = 0; i < PAGES - 2; i++) J.dw[p[i] * DWS] = 0u;     /* майже вся історія */
        if (what == 1) J.dw[p[9] * DWS] = 0u;                                         /* одна сторінка посеред кільця */
        if (what == 2) {                                                              /* одна давня пара */
            int i = 100;
            while (LogJ_Type(J.dw[p[9] * DWS + i]) != LOGJ_TYPE_DATA) i++;
            J.dw[p[9] * DWS + i] = 0u;
        }
        if (what == 3)                                                                /* давній запис KV */
            for (int i = 0; i < 2 * DWS; i++) if (((K.dw[i] >> 24) & 0xFFu) == TORN_KV_OLD) K.dw[i] = 0u;
        series();
        if (what == 4) for (int i = 1; i <= 2; i++) J.dw[G.j.cur * DWS + G.j.widx - i] = 0u;   /* останні пари */
        if (what == 5)
            for (int i = 0; i < 2 * DWS; i++)                                         /* останні значення KV: вертається давніше */
                if (((K.dw[i] >> 24) & 0xFFu) == TORN_KV_KEY && (uint32_t)(K.dw[i] >> 32) + 3u > G.regs.kv_ok) K.dw[i] = 0u;
        start(0);
        ASSERT_EQ(G.regs.lost, 1);
        ASSERT_ENDS(finish(), "LOST");
    }
}

/* Кнопка, збій, просідання живлення чи старт, що завис, — не обрив: прогін такого не приймає й називає код. */
static void test_only_the_dogs_bite_counts(void)
{
    static const uint8_t cause[] = { SILKEN_RESET_PIN, SILKEN_RESET_HARDFAULT, SILKEN_RESET_SOFTWARE, SILKEN_RESET_POWER_ON };
    for (size_t i = 0; i < sizeof cause; i++) {
        blank((uint32_t)i + 41u);
        start(0);
        go_on(50 + (uint32_t)i);
        series();
        G.cause = cause[i];
        ASSERT_ENDS(verdict(), "RESET");
        ASSERT_EQ(G.regs.odd, 1);
        ASSERT_EQ(G.regs.odd_cause, cause[i]);
    }
    for (uint32_t at = 0; at <= 50; at += 50) {             /* завис перший же старт і старт посеред прогону */
        blank(at + 45u);
        if (at) { start(0); go_on(at); series(); }
        start(1);
        ASSERT_ENDS(verdict(), "RESET");
        ASSERT_EQ(G.regs.odd, 1);
        ASSERT_EQ(G.regs.odd_cause, SILKEN_RESET_IWDG);
    }
}

/* Серія зависла, щойно почавши писати: рве її той самий пес, а обриву запису в ній немає. */
static void test_a_series_that_stalls_early_is_no_tear(void)
{
    for (uint32_t at = 50; at < 52; at++)                   /* журнал · Flash-KV */
        for (uint32_t wrote = 1; wrote < 32; wrote += 10) {
            blank(at * 40u + wrote);
            start(0);
            go_on(at);
            series_with(wrote);
            start(0);
            ASSERT_EQ(G.regs.lost, 1);
            ASSERT_ENDS(finish(), "LOST");
        }
}

/* Один чужий скид на рядку at; IWDG — старт, що завис. */
static void foreign(uint32_t at, uint8_t why)
{
    go_on(at);
    series();
    if (why == SILKEN_RESET_IWDG) start(1);
    G.cause = why;
    start(0);
}

/* Збій — те, заради чого прогін спиняють, а рядок бачить людина аж наприкінці: кнопка, натиснута до збою чи після, його
 * коду не ховає. */
static void test_a_button_does_not_hide_a_fault(void)
{
    for (uint8_t why = SILKEN_RESET_SOFTWARE; why <= SILKEN_RESET_CAUSE_MAX; why++) {
        blank(why + 80u);
        start(0);
        foreign(10, SILKEN_RESET_PIN);
        ASSERT_EQ(G.regs.odd_cause, SILKEN_RESET_PIN);
        foreign(20, why);
        ASSERT_EQ(G.regs.odd_cause, why);
        foreign(30, SILKEN_RESET_PIN);
        ASSERT_EQ(G.regs.odd, 3);
        ASSERT_EQ(G.regs.odd_cause, why);
        ASSERT_ENDS(finish(), "RESET");
    }
}

/* Прогін із висмикуванням живлення складено з часткових, а регістри кожного гинуть разом із живленням: збій, що трапився
 * в одному з них, мусить дійти до останнього слова. Кнопку й просіле живлення вимкнення прощає — це рука людини. */
static void test_a_fault_before_a_power_cut_stays_a_fault(void)
{
    for (uint8_t why = SILKEN_RESET_POWER_ON; why <= SILKEN_RESET_CAUSE_MAX; why++) {
        const int fault = why > SILKEN_RESET_PIN;
        blank(why + 90u);
        start(0);
        foreign(20u + (why & 1u), why);
        for (int cut = 0; cut < 2; cut++) {
            go_on(25);
            series();
            power_cut();
            start(0);
            ASSERT_EQ(G.regs.odd, fault);
            ASSERT_EQ(G.regs.odd_cause, fault ? why : 0);
            ASSERT_EQ(G.regs.lost, 0);
        }
        ASSERT_ENDS(finish(), fault ? "RESET" : "PASS");
    }
}

static void test_both_stores_must_show_an_unreadable_dw(void)
{
    for (int who = 1; who <= 3; who++) {
        blank((uint32_t)who + 50u);
        J.never_eccd = who & 1;
        K.never_eccd = who >> 1;
        ASSERT_ENDS(verdict(), "NO-ECCD");
    }
}

/* Живлення знімають посеред запису: лічба з нуля, сховища лишаються, і прогін після того — чистий. Обірваний ним dw
 * теж може прочитатися цілим лише раз; на цьому насінні один із них — заголовок сторінки журналу. */
static void test_a_power_cut_restarts_the_count_not_the_history(void)
{
    int less = 0;
    blank(96);
    weak_on = 1;
    start(0);
    for (int cut = 0; cut < 100; cut++) {
        go_on(6u + (cut & 1));                              /* по черзі: обрив у журналі й у KV */
        const uint32_t was_n = shown(G.row, 9), was_kv = shown(G.row, 11);
        series();
        const uint32_t n = G.regs.n_ok, v = G.regs.kv_ok;
        power_cut();
        start(0);
        ASSERT_EQ(shown(G.row, 1), 0);
        ASSERT_EQ(G.regs.lost, 0);
        ASSERT_TRUE(G.s.last_n >= n && G.s.kv >= v);        /* підтверджене — на місці */
        /* Людина регістрів не бачить: вона порівнює рядки, з допуском на запис, що підтвердитись не встиг */
        const uint32_t now_n = shown(G.row, 9), now_kv = shown(G.row, 11);
        ASSERT_TRUE(now_n + 2u >= was_n && now_kv + 1u >= was_kv);
        less += now_n < was_n || now_kv < was_kv;
    }
    ASSERT_TRUE(less > 0);                                  /* без допуску здорову плату тут спинили б */
    ASSERT_ENDS(finish(), "PASS");
}

/* Втрата разом із живленням: регістри її не памʼятають, а сховища — так, і наступне зняття живлення її не прощає. */
static void test_a_loss_at_a_power_cut_stays_a_loss(void)
{
    uint8_t p[PAGES];
    for (int what = 0; what < 3; what++) {
        blank((uint32_t)what + 61u);
        start(0);
        go_on(105);
        ASSERT_EQ(G.regs.lost, 0);
        const int pages = journal_pages(p);
        if (what == 0) for (int i = 0; i < pages - 1; i++) J.dw[p[i] * DWS] = 0u;     /* журнал, крім останньої сторінки */
        if (what == 1) memset(J.dw, 0xFF, sizeof J.dw);                               /* увесь журнал */
        if (what == 2) memset(K.dw, 0xFF, sizeof K.dw);                               /* уся Flash-KV */
        power_cut();
        start(0);
        ASSERT_EQ(G.regs.lost, 1);
        go_on(30);
        power_cut();
        ASSERT_ENDS(verdict(), "LOST");
    }
}

/* Пункти 1–2 ранбука вдруге тим самим образом: сторінки стерто й прошито посеред прогону, а живлення знято аж потім.
 * Регістри праві — зникло все, і стенд каже це одразу. Але нічого більше не пише, тож після POR здорова плата починає
 * наново, а не дістає LOST за власні записи без давнього. */
static void test_pages_erased_mid_run_end_it_at_once(void)
{
    blank(501);
    start(0);
    go_on(57);
    series();
    memset(J.dw, 0xFF, sizeof J.dw); memset(J.ghost, 0, sizeof J.ghost);
    memset(K.dw, 0xFF, sizeof K.dw); memset(K.ghost, 0, sizeof K.ghost);
    G.cause = SILKEN_RESET_PIN;
    start(0);
    if (!strstr(G.row, ",END,")) { go_on(G.regs.tears + 5u); series(); }   /* стенд, що пише далі, псує сховища сам */
    power_cut();
    start(0);
    ASSERT_EQ(G.regs.lost, 0);
    ASSERT_ENDS(finish(), "PASS");
}

static void test_another_build_starts_its_own_run(void)
{
    blank(71);
    ASSERT_ENDS(verdict(), "PASS");
    G.build++;                                              /* прошито інше, живлення не знімали */
    G.cause = SILKEN_RESET_PIN;
    start(0);
    ASSERT_EQ(strncmp(G.row, "#T,0,0,0,0,0,0,0,3,", 19), 0);
    ASSERT_ENDS(finish(), "PASS");

    static const uint32_t image[3] = { 1u, 2u, 3u }, other[3] = { 1u, 6u, 3u };
    ASSERT_TRUE(Torn_Build(image, 3) != Torn_Build(other, 3) && Torn_Build(image, 3) != Torn_Build(image, 2));
    ASSERT_TRUE(Torn_Build(image, 3) != 0u);
}

static void test_rst_after_the_end_repeats_the_verdict(void)
{
    blank(72);
    char first[sizeof G.row];
    strcpy(first, verdict());
    for (int i = 0; i < 3; i++) {
        G.cause = SILKEN_RESET_PIN;
        start(0);
        ASSERT_EQ(strcmp(G.row, first), 0);
    }
}

/* Прогони без стирання складаються, і час n × каденс мусить уміститись у u32 далі, ніж служать сторінки: 10 тис.
 * стирань (DS13105 Table 67) — кілька десятків прогонів. Номер — із запасом. */
static void test_the_clock_outlives_the_pages(void)
{
    blank(73);
    start(0);
    LogJ_Arm_Boot(&G.j, 1u, 0u);
    uint32_t n = 12000000u;
    for (int i = 0; i < 9200; i++, n++) (void)LogJ_Record(&G.j, Torn_Time(n), Torn_Reading(n), Torn_Temp(n));
    power_cut();
    ASSERT_ENDS(verdict(), "PASS");
    ASSERT_TRUE(G.s.last_n > n && Torn_Time(G.s.last_n) / Torn_Time(1u) == G.s.last_n);
}

/* Чого довідник не каже, а код припускає: чи обірваний dw читається щоразу однаково і чи справний одразу після нього не
 * стає нулем. Стенд це лічить і нікого за це не судить: сховища мусять витримати й те, і те. */
static void test_the_two_open_questions_are_counted_and_never_judged(void)
{
    for (uint32_t seed = 81; seed < 84; seed++)
        for (int who = 0; who < 5; who++) {                 /* спокійна · через раз, двох родів · NMI запізнюється, двох родів */
            blank(seed);
            J.flickers = K.flickers = who < 3 ? who : 0;
            J.late = K.late = who < 3 ? 0 : who - 2;
            ASSERT_ENDS(verdict(), "PASS");
            /* майже кожен: недобудову обірваного ущільнення старт стирає раніше, ніж її прочитають */
            ASSERT_TRUE(shown(G.row, 14) <= flicked && shown(G.row, 14) * 10u >= flicked * 8u);
            ASSERT_EQ(flicked > 0u, who == 1 || who == 2);
            ASSERT_EQ(shown(G.row, 15) > 0u, who > 2);
        }
}

static void test_a_lying_row_is_counted_as_a_lie(void)
{
    blank(74);
    start(0);
    LogJ_Mount(&G.j, &journal_ops, &J, DWS, PAGES, TORN_CAD_MIN);
    for (uint32_t n = 1; n <= 40; n++) LogJ_Record(&G.j, Torn_Time(n), Torn_Reading(n), Torn_Temp(n));
    TornScan s;
    Torn_Scan(&G.j, &G.kv, &s);
    ASSERT_EQ(s.lies, 0); ASSERT_EQ(s.last_n, 40); ASSERT_EQ(s.run, 40);
    J.dw[10] ^= 1u;                                         /* один біт показу A у парі (17, 18) */
    Torn_Scan(&G.j, &G.kv, &s);
    ASSERT_EQ(s.lies, 1); ASSERT_EQ(s.last_n, 40); ASSERT_EQ(s.run, 23);
}

static void test_the_line_says_the_verdict_only_at_the_end(void)
{
    char o[TORN_FORMAT_CAP + 1];
    const uint32_t U = UINT32_MAX;
    TornScan s = { .last_n = 9, .run = 8, .lies = 7, .broken = 6, .kv = 5 };
    Torn t = { .tears = TORN_TARGET - 1u, .unread = { 3, 4 }, .garbage = 2, .nmi = 1, .fickle = 21, .late = 22 };
    o[Torn_Format(o, &t, &s)] = '\0';
    ASSERT_EQ(strcmp(o, "#T,399,3,4,2,0,0,0,1,9,8,5,7,6,21,22\n"), 0);
    t.tears = TORN_TARGET;
    o[Torn_Format(o, &t, &s)] = '\0';
    ASSERT_ENDS(o, "PASS");
    t.odd = 1; t.odd_cause = 2;
    o[Torn_Format(o, &t, &s)] = '\0';
    ASSERT_EQ(strcmp(o, "#T,400,3,4,2,0,1,2,1,9,8,5,7,6,21,22,END,RESET\n"), 0);
    t.lost = 1;
    o[Torn_Format(o, &t, &s)] = '\0';
    ASSERT_ENDS(o, "LOST");
    t = (Torn){ .tears = UINT16_MAX, .odd = UINT16_MAX, .odd_cause = UINT8_MAX, .garbage = UINT16_MAX, .lost = UINT16_MAX, .nmi = U,
                .unread = { UINT8_MAX, UINT8_MAX }, .fickle = UINT16_MAX, .late = UINT16_MAX };
    s = (TornScan){ .last_n = U, .run = U, .lies = U, .broken = U, .kv = U };
    ASSERT_TRUE(Torn_Format(o, &t, &s) + sizeof ",END,NO-ECCD" <= TORN_FORMAT_CAP);
}

int main(void)
{
    printf("\n[FW.70] torn_bench — стенд обривів запису Flash\n");
    RUN(test_a_healthy_board_passes);
    RUN(test_an_unconfirmed_record_is_not_a_loss);
    RUN(test_a_broken_store_is_no_pass);
    RUN(test_a_lost_record_is_a_loss_however_old);
    RUN(test_only_the_dogs_bite_counts);
    RUN(test_a_series_that_stalls_early_is_no_tear);
    RUN(test_a_button_does_not_hide_a_fault);
    RUN(test_a_fault_before_a_power_cut_stays_a_fault);
    RUN(test_both_stores_must_show_an_unreadable_dw);
    RUN(test_a_power_cut_restarts_the_count_not_the_history);
    RUN(test_a_loss_at_a_power_cut_stays_a_loss);
    RUN(test_pages_erased_mid_run_end_it_at_once);
    RUN(test_another_build_starts_its_own_run);
    RUN(test_rst_after_the_end_repeats_the_verdict);
    RUN(test_the_clock_outlives_the_pages);
    RUN(test_the_two_open_questions_are_counted_and_never_judged);
    RUN(test_a_lying_row_is_counted_as_a_lie);
    RUN(test_the_line_says_the_verdict_only_at_the_end);
    printf("\n  %d passed, %d failed\n\n", tests_passed, tests_failed);
    return tests_failed ? 1 : 0;
}
