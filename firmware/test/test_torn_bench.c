// SPDX-License-Identifier: AGPL-3.0-or-later
/*
 * test_torn_bench.c — [FW.70 · ARCH.28] стенд обривів (torn_bench.h) на Flash, що рветься посеред операції.
 *
 * Мікросхема-мок вмирає на випадковій операції: dw лишається стертим, нечитабельним (0), сміттям або цілим без
 * відповіді; стирання — непочатим, напівстертим чи цілим без відповіді. Далі старт: обидва сховища монтують, звіряють,
 * пишуть знову — тисячі обривів поспіль. Доводить: журнал і Flash-KV не гублять підтвердженого за жодного обриву; а якщо
 * мікросхема таки губить (два зіпсовані моки), стенд це каже — тобто його PASS щось означає.
 *
 * Build: make -C firmware/test torn_bench
 */
#include <stdio.h>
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

enum { PAGES = 18, DWS = 256 };
enum { HONEST, FORGETS_JOURNAL, FORGETS_KV };   /* зіпсована мікросхема губить і попередній, підтверджений dw */

typedef struct { uint64_t dw[PAGES * DWS]; uint8_t ghost[PAGES * DWS]; int kv; } Chip;   /* ghost: читається стертим, запису не бере */
static Chip     journal_chip, kv_chip;
static int      fuse, dead, flaw;
static uint32_t rnd_state;

static uint32_t rnd(void) { rnd_state ^= rnd_state << 13; rnd_state ^= rnd_state >> 17; return rnd_state ^= rnd_state << 5; }
static uint64_t rnd64(void) { return ((uint64_t)rnd() << 32) | rnd(); }
static int dies(void) { if (dead) return 1; if (fuse-- > 0) return 0; dead = 1; return 1; }

static uint64_t chip_read(void *io, uint32_t off) { return ((Chip *)io)->dw[off / 8u]; }
static int chip_program(void *io, uint32_t off, uint64_t v)
{
    Chip *c = io;
    uint64_t *d = &c->dw[off / 8u];
    if (dead) return 0;
    if (*d != UINT64_MAX || c->ghost[off / 8u]) return 0;   /* PROGERR: удруге не пишуть; ghost — flash_kv.c, I1 */
    if (!dies()) { *d = v; return 1; }
    switch (rnd() % 4u) {
    case 0:  c->ghost[off / 8u] = rnd() & 1u; break;   /* читається стертим, і чи візьме запис — невідомо */
    case 1:  *d = 0u; break;                    /* ECCD → 0 */
    case 2:  *d = v | rnd64(); break;           /* недописаний, ECC «зійшовся» */
    default: *d = v;                            /* дописаний, а відповіді вже немає */
    }
    if (flaw == (c->kv ? FORGETS_KV : FORGETS_JOURNAL) && off >= 16u) d[-1] = UINT64_MAX;
    return 0;
}
static int chip_erase(void *io, uint8_t page)
{
    Chip *c = io;
    uint64_t *d = &c->dw[(uint32_t)page * DWS];
    if (dead) return 0;
    if (!dies()) { memset(d, 0xFF, DWS * 8u); memset(&c->ghost[(uint32_t)page * DWS], 0, DWS); return 1; }
    switch (rnd() % 3u) {
    case 0:  break;
    case 1:  for (int i = 0; i < DWS; i++) d[i] = rnd() % 4u ? d[i] | rnd64() : 0u; break;
    default: memset(d, 0xFF, DWS * 8u);
    }
    return 0;
}
static void blank(Chip *c, int kv) { memset(c->dw, 0xFF, sizeof c->dw); memset(c->ghost, 0, sizeof c->ghost); c->kv = kv; }

static const LogJOps    journal_ops = { chip_read, chip_program, chip_erase };
static const FlashKvOps kv_ops      = { chip_read, chip_program, chip_erase };

static void save(void *io, const Torn *t) { if (!dead) *(Torn *)io = *t; }   /* регістри RTC: після смерті не пишуться */

/* Прогін: tears обривів; кожні por — ще й втрата живлення (регістри чисті, сховища лишились). */
static Torn storm(uint32_t seed, uint32_t tears, uint32_t por, int chip_flaw, TornScan *last)
{
    Torn regs = {0};
    LogJ j;
    FlashKv kv;
    blank(&journal_chip, 0);
    blank(&kv_chip, 1);
    rnd_state = seed; flaw = chip_flaw;
    uint32_t lost = 0;
    for (uint32_t i = 0; i <= tears; i++) {
        fuse = 1 << 30; dead = 0;
        if (por && i % por == por - 1u) { lost += regs.lost; memset(&regs, (int)(rnd() & 0xFFu), sizeof regs); }
        Torn t = regs;
        LogJ_Mount(&j, &journal_ops, &journal_chip, DWS, PAGES, TORN_CAD_MIN);
        if (!FlashKv_Mount(&kv, &kv_ops, &kv_chip, DWS)) { t.lost++; }
        Torn_Judge(&t, &j, &kv, last);
        save(&regs, &t);
        LogJ_Arm_Boot(&j, 0u, 0u);
        uint32_t n = t.n_ok;
        fuse = (int)(rnd() % 700u);
        while (!dead) Torn_Step(&t, &n, &j, &kv, save, &regs);
    }
    regs.lost += lost;
    return regs;
}

static void test_no_tear_costs_a_confirmed_record(void)
{
    for (uint32_t seed = 1; seed <= 4; seed++) {
        TornScan s;
        Torn t = storm(seed, 3000, 0, HONEST, &s);
        ASSERT_EQ(t.lost, 0);
        ASSERT_EQ(t.tears, 3000);
        ASSERT_TRUE(t.unread > 200 && t.garbage > 100);   /* обриви справді лишають обидва сліди */
        ASSERT_TRUE(s.good > 6000);                       /* і кільце лишається повним */
    }
}

static void test_power_loss_restarts_the_count_not_the_history(void)
{
    TornScan s;
    Torn t = storm(77, 3000, 7, HONEST, &s);
    ASSERT_EQ(t.lost, 0);
    ASSERT_TRUE(t.tears < 7);
    ASSERT_TRUE(s.good > 6000);
}

static void test_a_forgetful_chip_is_caught(void)
{
    TornScan s;
    ASSERT_TRUE(storm(5, 400, 0, FORGETS_JOURNAL, &s).lost > 0);
    ASSERT_TRUE(storm(5, 400, 0, FORGETS_KV, &s).lost > 0);
}

static void test_a_lying_row_is_counted_as_a_lie(void)
{
    LogJ j;
    TornScan s;
    blank(&journal_chip, 0);
    fuse = 1 << 30; dead = 0; flaw = HONEST;
    LogJ_Mount(&j, &journal_ops, &journal_chip, DWS, PAGES, TORN_CAD_MIN);
    for (uint32_t n = 1; n <= 40; n++) LogJ_Record(&j, Torn_Time(n), Torn_Reading(n), Torn_Temp(n));
    Torn_Scan(&j, 40, &s);
    ASSERT_EQ(s.good, 40);
    ASSERT_EQ(s.lies, 0);
    ASSERT_EQ(s.found, 1);
    journal_chip.dw[10] ^= 1u;                            /* один біт показу A */
    Torn_Scan(&j, 40, &s);
    ASSERT_EQ(s.lies, 1);
    ASSERT_EQ(s.good, 39);
}

static void test_the_line_says_the_verdict_only_at_the_end(void)
{
    char o[TORN_FORMAT_CAP + 1];
    TornScan s = { .good = 4294967295u, .lies = 4294967295u, .unread = 4294967294u, .junk = 1u };
    Torn t = { .tears = TORN_TARGET - 1u, .unread = 3, .garbage = 2, .lost = 0, .nmi = 9 };
    o[Torn_Format(o, &t, &s)] = '\0';
    ASSERT_EQ(strcmp(o, "#T,399,3,2,0,9,4294967295,4294967295,4294967295\n"), 0);
    t.tears = TORN_TARGET;
    o[Torn_Format(o, &t, &s)] = '\0';
    ASSERT_TRUE(strstr(o, ",END,PASS\n") != NULL);
    t.unread = 0;
    o[Torn_Format(o, &t, &s)] = '\0';
    ASSERT_TRUE(strstr(o, ",END,NO-ECCD\n") != NULL);
    t = (Torn){ .tears = UINT32_MAX, .unread = UINT32_MAX, .garbage = UINT32_MAX, .lost = UINT32_MAX, .nmi = UINT32_MAX };
    size_t n = Torn_Format(o, &t, &s);
    o[n] = '\0';
    ASSERT_TRUE(strstr(o, ",END,LOST\n") != NULL);
    ASSERT_TRUE(n <= TORN_FORMAT_CAP);
}

int main(void)
{
    printf("\n[FW.70] torn_bench — стенд обривів запису Flash\n");
    RUN(test_no_tear_costs_a_confirmed_record);
    RUN(test_power_loss_restarts_the_count_not_the_history);
    RUN(test_a_forgetful_chip_is_caught);
    RUN(test_a_lying_row_is_counted_as_a_lie);
    RUN(test_the_line_says_the_verdict_only_at_the_end);
    printf("\n  %d passed, %d failed\n\n", tests_passed, tests_failed);
    return tests_failed ? 1 : 0;
}
