// SPDX-License-Identifier: AGPL-3.0-or-later
/*
 * test_logger_journal.c — [FW.70] host-тести сторінкового журналу логера П3.
 *
 * RAM-мок N сторінок × 256 dw + fault-injection program/erase. Доводить: стерте ⊥
 * валідне; пара в одному dw; явний слот (пропуск не зсуває міток); розриви → якір;
 * кільце губить НАЙСТАРІШЕ; монтування після скиду; 180 діб на 18 сторінках без втрат;
 * заголовок сторінки з CRC-8 — напівстерта сторінка не монтується й не йде в дамп, брудна після
 * стирання — мертва, серія мертвих сторінок не обертає 8-бітний seq;
 * одне хибне читання не міняє нічого, а мертва комірка не коштує жодного виміру;
 * якір BOOT лягає з першою парою старту, і петля скидів, коротша за каденс, Flash не торкається;
 * консоль (logger_console.h): виставлення часу судить перечитування, дамп = стан + записи.
 *
 * Build: make -C firmware/test logger_journal
 */
#include <stdio.h>
#include <stdlib.h>
#include <setjmp.h>
#include <string.h>
#include <stdint.h>

#include "../common/logger_journal.h"
#include "../common/rtc_source.h"
static uint8_t CLK_SOURCE;   /* від чого йде годинник — останнє поле `#S`, як в образі з власним циклом */
static uint8_t c_source(void) { return CLK_SOURCE; }
#define LOGC_CLOCK_SOURCE c_source
#include "../common/logger_console.h"
#include "../common/logger_cycle.h"
#include "../common/logger_measure.h"
#include "../common/logger_run.h"
#include "../common/wut.h"

static int tests_passed = 0;
static int tests_failed = 0;

#define TEST(name) static void name(void)
#define RUN(name) do { \
    int _f = tests_failed; \
    printf("  %-58s", #name); \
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
#define ASSERT_TRUE(e)  ASSERT_EQ(!!(e), 1)
#define ASSERT_STR(a, b) do { \
    if (strcmp((a), (b)) != 0) { \
        printf(" ❌ FAIL (line %d: got \"%s\", expected \"%s\")\n", __LINE__, (a), (b)); \
        tests_failed++; return; \
    } \
} while (0)

/* ── RAM-мок ───────────────────────────────────────────────────────── */
#define PG_DWS   256u
#define MAX_PG   18u

/* Мертва комірка: що каже мікросхема і що читається потім. Останні три — «ок», за яким лежить не те, що просили. Чи бувають
 * слабкі записи, що прочитаються аж згодом, скаже стенд; журнал мусить витримати й такі. */
enum { DEAD_REFUSES,      /* «ні» · стерта */
       DEAD_SILENT,       /* «ок» · стерта */
       DEAD_BREAKS,       /* «ні» · нечитабельна */
       DEAD_UNREADABLE,   /* «ок» · нечитабельна */
       DEAD_LIES,         /* «ок» · інше слово: три біти не програмуються, і код ECC «виправив одну помилку» */
       DEAD_WAKES,        /* «ок» · спершу нечитабельна, а згодом — записане */
       DEAD_WAKES_ERASED, /* «ок» · спершу стерта, а згодом — записане */
       DEAD_KINDS };
#define DEAD_BITS 0x7000u

typedef struct {
    uint64_t mem[MAX_PG][PG_DWS];
    int      erases[MAX_PG];
    int      programs;
    int      evictions;         /* стирань (і обірваних) сторінки з чинним заголовком — кільце губить найстаріше */
    int      fail_program_at;   /* -1 = ніколи; інакше відмова, починаючи з цього номера програмування */
    int      fail_program_n;    /* скільки програмувань поспіль відмовляють (за замовчуванням 1) */
    int      fail_lands;        /* 1 = відмова бреше: dw ліг, а сказано «ні» */
    int      fail_erase_page;   /* -1 = ніколи */
    uint32_t fail_erase_mask;   /* біт p = відмовляє стирання сторінки p */
    int      dirty_erase_page;  /* -1 = ніколи; інакше стирання «вдається», але лишає нестертий dw */
    int      reprogram_errors;  /* спроби писати поверх записаного не нуль (на WL — PROGERR) */
    uint32_t pg;                /* dw на сторінку — геометрія, з якою змонтовано журнал */
    int      die_in;            /* -1 = ніколи; 0 = чип гине на наступній операції Flash (longjmp у DIE) */
    uint32_t die_how;           /* що лишає по собі обірвана операція */
    int      reads;
    int      misread_at;        /* -1 = ніколи; інакше читання з цим номером бреше: віддає misread_as */
    uint64_t misread_as;
    uint32_t misread_every;     /* 0 = одне на прогін; інакше бреше раз на стільки читань, але не двічі на одному dw */
    uint32_t misread_x;         /* стан власного генератора: історія подій від брехні не залежить */
    int      dead[MAX_PG];      /* dw сторінки, що не береться ніколи, хоч скільки її стирай; -1 = немає */
    int      dead_n;            /* скільки їх поспіль від нього */
    int      dead_how;          /* DEAD_… */
    int      asleep[MAX_PG];    /* скільки ще читань DEAD_WAKES… не показує записаного */
} Mock;

static Mock M;
static jmp_buf DIE;

static void mock_init(void)
{
    memset(M.mem, 0xFF, sizeof M.mem);
    memset(M.erases, 0, sizeof M.erases);
    M.programs = 0; M.evictions = 0; M.fail_program_at = -1; M.fail_program_n = 1; M.fail_erase_page = -1; M.reprogram_errors = 0;
    M.fail_erase_mask = 0; M.dirty_erase_page = -1; M.pg = PG_DWS; M.die_in = -1; M.die_how = 0;
    M.reads = 0; M.misread_at = -1; M.misread_as = LOGJ_UNREADABLE_DW; M.misread_every = 0; M.misread_x = 1;
    for (int p = 0; p < (int)MAX_PG; p++) { M.dead[p] = -1; M.asleep[p] = 0; }
    M.dead_how = DEAD_REFUSES; M.dead_n = 1; M.fail_lands = 0;
}
static int m_dies(void) { return M.die_in >= 0 && M.die_in-- == 0; }
static uint64_t m_read(void *io, uint32_t off)
{
    (void)io; const uint32_t dw = off / 8u, p = dw / M.pg;
    if (M.reads++ != M.misread_at) {
        if (!M.asleep[p] || (int)(dw % M.pg) != M.dead[p]) return M.mem[p][dw % M.pg];
        M.asleep[p]--;
        return M.dead_how == DEAD_WAKES ? LOGJ_UNREADABLE_DW : UINT64_MAX;
    }
    if (M.misread_every) {
        M.misread_x ^= M.misread_x << 13; M.misread_x ^= M.misread_x >> 17; M.misread_x ^= M.misread_x << 5;
        M.misread_at = M.reads + 2 + (int)(M.misread_x % M.misread_every);
    }
    return M.misread_as;
}
static int m_program(void *io, uint32_t off, uint64_t v)
{
    (void)io; uint32_t dw = off / 8u;
    uint64_t *cell = &M.mem[dw / M.pg][dw % M.pg];
    int n = M.programs++;
    const int spot = M.dead[dw / M.pg], at = (int)(dw % M.pg);
    const int dead = spot >= 0 && at >= spot && at < spot + M.dead_n;
    if (*cell != UINT64_MAX && v) {                    /* поверх записаного — лише нуль (RM0461 §3.3.8) */
        M.reprogram_errors += !(dead && M.dead_how == DEAD_WAKES_ERASED);      /* з виду стертого журнал не впізнає */
        return 0;
    }
    if (dead) {
        const int dies = m_dies();
        if (M.dead_how == DEAD_BREAKS || M.dead_how == DEAD_UNREADABLE) *cell = LOGJ_UNREADABLE_DW;
        if (M.dead_how == DEAD_LIES) *cell = dies ? LOGJ_UNREADABLE_DW : v | DEAD_BITS;   /* обрив у саму мить хибного запису — стеля шапки */
        if (M.dead_how >= DEAD_WAKES) { *cell = v; M.asleep[dw / M.pg] = v ? 4 : 0; }
        if (dies) longjmp(DIE, 1);
        return M.dead_how != DEAD_REFUSES && M.dead_how != DEAD_BREAKS;
    }
    if (m_dies()) {                                    /* порваний dw: ще стертий · ліг цілим · ECCD → 0 */
        if (M.die_how % 3u == 1u) *cell = v;
        if (M.die_how % 3u == 2u) *cell = LOGJ_UNREADABLE_DW;
        longjmp(DIE, 1);
    }
    if (M.fail_program_at >= 0 && n >= M.fail_program_at && n < M.fail_program_at + M.fail_program_n) {
        if (M.fail_lands) *cell = v;
        return 0;                                      /* без fail_lands dw лишився стертим */
    }
    *cell = v;
    return 1;
}
static int m_erase(void *io, uint8_t page)
{
    (void)io;
    if (((M.fail_erase_mask >> page) & 1u) || (int)page == M.fail_erase_page) return 0;
    if (logj_page_ok(M.mem[page][0])) M.evictions++;
    if (m_dies()) {                                    /* обірване стирання: не почалось · завершилось · заголовок поповз */
        if (M.die_how % 3u == 1u) memset(M.mem[page], 0xFF, sizeof M.mem[page]);
        if (M.die_how % 3u == 2u) M.mem[page][0] |= 1ull << (M.die_how % 60u);
        longjmp(DIE, 1);
    }
    memset(M.mem[page], 0xFF, sizeof M.mem[page]);
    if ((int)page == M.dirty_erase_page) M.mem[page][M.pg / 2u] = 0xFFFFFFFF7FFFFFFFull; /* один біт не підвівся */
    M.erases[page]++;
    return 1;
}
static const LogJOps OPS = { m_read, m_program, m_erase };

#define CAD   30u
#define CAD_S (CAD * 60u)
/* 30 хв і 18 сторінок тут — числа присуду «П3 — склад пілота» (01_03 §4), не копія коду. */
_Static_assert(CAD == LOGGER_CADENCE_MIN && MAX_PG == LOGGER_JOURNAL_PAGES,
               "сталі пілота розійшлись із присудом: каденс чи кільце інші — інший і весь сезон");
#define T0    1764000000u   /* грудень 2025 — довільна точка з виставленим часом */

/* Зібрати всі виміри дампу (і порахувати якорі). */
typedef struct { uint32_t t[20000]; uint16_t r[20000]; int8_t c[20000]; int a[20000]; /* якорів до рядка */ int n; int anchors; int corrupt; } Dump;
static Dump D;
static void dump(const LogJ *j)
{
    LogJIter it; LogJRec r;
    D.n = 0; D.anchors = 0; D.corrupt = 0;
    LogJ_Iter_Begin(&it, j);
    while (LogJ_Iter_Next(&it, &r)) {
        if (r.kind == LOGJ_REC_MEAS) { D.t[D.n] = r.t_s; D.r[D.n] = r.reading; D.c[D.n] = r.temp; D.a[D.n] = D.anchors; D.n++; }
        else if (r.kind == LOGJ_REC_ANCHOR) D.anchors++;
        else D.corrupt++;
    }
}

/* 1 — десь у дампі поспіль лежать виміри from … to − 1 (показ — номер, час — T0 + номер × каденс). */
static int has_run(uint32_t from, uint32_t to)
{
    uint32_t i = from;
    for (int q = 0; q < D.n && i < to; q++) {
        if (D.r[q] != (uint16_t)i || D.t[q] != T0 + i * CAD_S) i = from;      /* рядок сміття міг удати початок */
        if (D.r[q] == (uint16_t)i && D.t[q] == T0 + i * CAD_S) i++;
    }
    return i == to;
}

/* ── тести ─────────────────────────────────────────────────────────── */

TEST(test_valid_record_is_never_erased_pattern)
{
    ASSERT_TRUE(LogJ_Pack_Data(LOGJ_SLOT_MAX, 0xFFFF, -1, 0xFFFF, -1) != UINT64_MAX);
    ASSERT_TRUE(LogJ_Pack_Anchor(LOGJ_TYPE_RESUME, 0xF, 0xFF, 0xFFFF, 0xFFFFFFFFu) != UINT64_MAX);
    ASSERT_EQ(LogJ_Type(UINT64_MAX), 0xF);
    ASSERT_EQ(LogJ_Type(LogJ_Pack_Data(7, 1, 2, 3, 4)), LOGJ_TYPE_DATA);
}

TEST(test_data_pack_layout_roundtrip)
{
    uint64_t dw = LogJ_Pack_Data(0x0ABC, 0x1234, -25, 0xBEEF, 63);
    ASSERT_EQ((dw >> 48) & 0xFFF, 0xABC);
    ASSERT_EQ((uint16_t)dw, 0x1234);
    ASSERT_EQ((int8_t)(uint8_t)(dw >> 16), -25);
    ASSERT_EQ((uint16_t)(dw >> 24), 0xBEEF);
    ASSERT_EQ((int8_t)(uint8_t)(dw >> 40), 63);
}

TEST(test_temp_from_centi_rounds_and_clamps)
{
    ASSERT_EQ(LogJ_Temp_From_Centi(0), 0);
    ASSERT_EQ(LogJ_Temp_From_Centi(2549), 51);      /* 25.49 °C → 25.5 */
    ASSERT_EQ(LogJ_Temp_From_Centi(2524), 50);      /* 25.24 → 25.0 */
    ASSERT_EQ(LogJ_Temp_From_Centi(-1226), -25);    /* −12.26 → −12.5 */
    ASSERT_EQ(LogJ_Temp_From_Centi(-4000), -80);    /* −40 °C */
    ASSERT_EQ(LogJ_Temp_From_Centi(8500), 127);     /* стеля, не сентинел */
    ASSERT_EQ(LogJ_Temp_From_Centi(-4001), LOGJ_TEMP_NONE); /* нижче діапазону датчика — не вимір */
    ASSERT_EQ(LogJ_Temp_From_Centi(8501), LOGJ_TEMP_NONE);
    ASSERT_EQ(LogJ_Temp_From_Centi(-2147483647), LOGJ_TEMP_NONE);
    ASSERT_EQ(LogJ_Temp_From_Centi(LOGJ_CENTI_NONE), LOGJ_TEMP_NONE);
}

TEST(test_fresh_mount_is_empty_and_first_anchor_opens_page0)
{
    mock_init();
    LogJ j;
    ASSERT_EQ(LogJ_Mount(&j, &OPS, NULL, PG_DWS, 4, CAD), 0);
    dump(&j); ASSERT_EQ(D.n + D.anchors, 0);
    ASSERT_TRUE(LogJ_Anchor(&j, T0, 1, LOGJ_REASON_BOOT, 1));
    ASSERT_EQ(LogJ_Type(M.mem[0][0]), LOGJ_TYPE_PAGE);
    ASSERT_TRUE(logj_page_ok(M.mem[0][0]));
    ASSERT_EQ(logj_page_seq(M.mem[0][0]), 0);                 /* seq 0 */
    ASSERT_TRUE(!logj_in_ring(&j, 0, 0));                     /* стерта сусідка читалась би seq 255, тобто «попередньою» */
    ASSERT_EQ(LogJ_Type(M.mem[0][1]), LOGJ_TYPE_RESUME);
    ASSERT_EQ((uint16_t)(M.mem[0][1] >> 32), (LOGJ_REASON_BOOT << 8) | 1);
    ASSERT_EQ((uint32_t)M.mem[0][1], T0);
    ASSERT_EQ(M.mem[0][2], UINT64_MAX);
}

TEST(test_two_measurements_share_one_dword)
{
    mock_init();
    LogJ j; LogJ_Mount(&j, &OPS, NULL, PG_DWS, 4, CAD);
    LogJ_Anchor(&j, T0, 1, LOGJ_REASON_BOOT, 1);
    ASSERT_TRUE(LogJ_Record(&j, T0, 1000, 10));
    ASSERT_EQ(M.mem[0][2], UINT64_MAX);                       /* A чекає в RAM */
    ASSERT_TRUE(LogJ_Record(&j, T0 + CAD_S + 7, 1001, -3));   /* 7 с дрейфу — той самий слот */
    ASSERT_EQ(M.mem[0][2], LogJ_Pack_Data(0, 1000, 10, 1001, -3));
    dump(&j);
    ASSERT_EQ(D.n, 2);
    ASSERT_EQ(D.t[0], T0); ASSERT_EQ(D.t[1], T0 + CAD_S);
    ASSERT_EQ(D.r[1], 1001); ASSERT_EQ(D.c[1], -3);
}

TEST(test_skipped_wake_keeps_later_timestamps_exact)
{
    mock_init();
    LogJ j; LogJ_Mount(&j, &OPS, NULL, PG_DWS, 4, CAD);
    LogJ_Anchor(&j, T0, 1, LOGJ_REASON_BOOT, 1);
    LogJ_Record(&j, T0, 1, 0);
    LogJ_Record(&j, T0 + 3 * CAD_S, 2, 0);                    /* слоти 1–2 пропущено */
    LogJ_Record(&j, T0 + 4 * CAD_S, 3, 0);
    dump(&j);
    ASSERT_EQ(D.n, 3);                                        /* пропуск — без вигаданого рядка */
    ASSERT_EQ(D.t[0], T0);                 ASSERT_EQ(D.r[0], 1);
    ASSERT_EQ(D.t[1], T0 + 3 * CAD_S);     ASSERT_EQ(D.r[1], 2);
    ASSERT_EQ(D.t[2], T0 + 4 * CAD_S);     ASSERT_EQ(D.r[2], 3);
    ASSERT_EQ(D.anchors, 2);                                  /* жодного зайвого якоря */
}

TEST(test_clock_backwards_and_same_slot_write_gap_anchor)
{
    mock_init();
    LogJ j; LogJ_Mount(&j, &OPS, NULL, PG_DWS, 4, CAD);
    LogJ_Anchor(&j, T0, 1, LOGJ_REASON_BOOT, 1);
    LogJ_Record(&j, T0, 1, 0);
    LogJ_Record(&j, T0 + 60, 2, 0);                           /* той самий слот */
    LogJ_Record(&j, T0 - 5000, 3, 0);                         /* годинник назад */
    LogJ_Record(&j, T0 - 5000 + CAD_S, 4, 0);
    dump(&j);
    ASSERT_EQ(D.anchors, 4);                                  /* сторінка · boot · два GAP */
    ASSERT_EQ(D.n, 4);                                        /* обірвані пари — без рядків NA */
    ASSERT_EQ(D.t[0], T0); ASSERT_EQ(D.r[0], 1);
    ASSERT_EQ(D.t[1], T0 + 60); ASSERT_EQ(D.r[1], 2);
    ASSERT_EQ(D.t[2], T0 - 5000); ASSERT_EQ(D.r[2], 3);
    ASSERT_EQ(D.t[3], T0 - 5000 + CAD_S); ASSERT_EQ(D.r[3], 4);
}

TEST(test_slot_overflow_writes_gap_anchor)
{
    mock_init();
    LogJ j; LogJ_Mount(&j, &OPS, NULL, PG_DWS, 4, CAD);
    LogJ_Anchor(&j, T0, 1, LOGJ_REASON_BOOT, 1);
    uint32_t far = T0 + (LOGJ_SLOT_MAX + 10u) * CAD_S;        /* ≈ 85 діб мовчання без скиду */
    LogJ_Record(&j, far, 7, 0);
    LogJ_Record(&j, far + CAD_S, 8, 0);
    dump(&j);
    ASSERT_EQ(D.n, 2);
    ASSERT_EQ(D.t[0], far); ASSERT_EQ(D.t[1], far + CAD_S);
    ASSERT_EQ(D.anchors, 3);
}

TEST(test_page_rotation_keeps_time_continuous)
{
    mock_init();
    LogJ j; LogJ_Mount(&j, &OPS, NULL, PG_DWS, 4, CAD);
    LogJ_Anchor(&j, T0, 1, LOGJ_REASON_BOOT, 1);
    int n = (int)(PG_DWS - 2u) * 2 + 6;                       /* переповнити сторінку 0 */
    for (int i = 0; i < n; i++) LogJ_Record(&j, T0 + (uint32_t)i * CAD_S, (uint16_t)i, 0);
    ASSERT_EQ(LogJ_Type(M.mem[1][0]), LOGJ_TYPE_PAGE);
    ASSERT_EQ(logj_page_seq(M.mem[1][0]), 1);                 /* seq 1 */
    dump(&j);
    ASSERT_EQ(D.n, n);
    for (int i = 0; i < n; i++) { ASSERT_EQ(D.t[i], T0 + (uint32_t)i * CAD_S); ASSERT_EQ(D.r[i], i); }
}

TEST(test_ring_drops_oldest_keeps_newest)
{
    mock_init();
    LogJ j; LogJ_Mount(&j, &OPS, NULL, PG_DWS, 3, CAD);
    LogJ_Anchor(&j, T0, 1, LOGJ_REASON_BOOT, 1);
    int n = 4 * (int)(PG_DWS - 1u) * 2;                       /* більше, ніж уміщають 3 сторінки */
    for (int i = 0; i < n; i++) LogJ_Record(&j, T0 + (uint32_t)i * CAD_S, (uint16_t)i, 0);
    dump(&j);
    ASSERT_TRUE((uint32_t)D.n >= LOGJ_GUARANTEED_MEAS(3u, PG_DWS));
    ASSERT_EQ(D.r[D.n - 1], n - 1);                           /* n парне — усі пари закриті */
    for (int i = 1; i < D.n; i++) ASSERT_EQ(D.t[i], D.t[i - 1] + CAD_S);
    ASSERT_EQ(D.r[0], n - D.n);                               /* перший = найстаріший уцілілий */
    LogJ_Record(&j, T0 + (uint32_t)n * CAD_S, 0xAAAA, 0);     /* непарний — чекає в RAM, у дамп не входить */
    dump(&j);
    ASSERT_EQ(D.r[D.n - 1], n - 1);
}

TEST(test_mount_after_reset_resumes_mid_page)
{
    mock_init();
    LogJ j; LogJ_Mount(&j, &OPS, NULL, PG_DWS, 4, CAD);
    LogJ_Anchor(&j, T0, 1, LOGJ_REASON_BOOT, 1);
    for (int i = 0; i < 9; i++) LogJ_Record(&j, T0 + (uint32_t)i * CAD_S, (uint16_t)i, 0);
    /* скид: RAM зникла, вимір 8 (непарний) загинув із нею */
    LogJ k;
    ASSERT_EQ(LogJ_Mount(&k, &OPS, NULL, PG_DWS, 4, CAD), 1);
    ASSERT_EQ(k.widx, 2 + 4);
    uint32_t t = T0 + 10u * CAD_S;
    ASSERT_TRUE(LogJ_Anchor(&k, t, 1, LOGJ_REASON_BOOT, 4));  /* IWDG */
    LogJ_Record(&k, t, 100, 0);
    LogJ_Record(&k, t + CAD_S, 101, 0);
    ASSERT_EQ(M.reprogram_errors, 0);
    dump(&k);
    ASSERT_EQ(D.n, 8 + 2);
    ASSERT_EQ(D.r[7], 7); ASSERT_EQ(D.t[8], t); ASSERT_EQ(D.r[9], 101);
}

TEST(test_mount_recovers_last_slot_so_replay_is_a_gap)
{
    mock_init();
    LogJ j; LogJ_Mount(&j, &OPS, NULL, PG_DWS, 4, CAD);
    LogJ_Anchor(&j, T0, 1, LOGJ_REASON_BOOT, 1);
    for (int i = 0; i < 4; i++) LogJ_Record(&j, T0 + (uint32_t)i * CAD_S, (uint16_t)i, 0);
    LogJ k; LogJ_Mount(&k, &OPS, NULL, PG_DWS, 4, CAD);
    /* без якоря відновлення (порушення протоколу) повтор слота 1 не перепише минуле */
    LogJ_Record(&k, T0 + CAD_S, 50, 0);
    LogJ_Record(&k, T0 + 2 * CAD_S, 51, 0);
    ASSERT_EQ(M.reprogram_errors, 0);
    dump(&k);
    ASSERT_EQ(D.r[0], 0); ASSERT_EQ(D.r[3], 3);
    ASSERT_EQ(D.anchors, 3);
}

/* Dw, що не взяв запису, пари не коштує: вона лягає в наступний, а монтування дірку переступає. */
TEST(test_failed_program_moves_the_pair_on_and_mount_skips_the_hole)
{
    mock_init();
    LogJ j; LogJ_Mount(&j, &OPS, NULL, PG_DWS, 4, CAD);
    LogJ_Anchor(&j, T0, 1, LOGJ_REASON_BOOT, 1);
    LogJ_Record(&j, T0, 1, 0);
    M.fail_program_at = M.programs;                           /* наступне програмування — відмова */
    ASSERT_TRUE(LogJ_Record(&j, T0 + CAD_S, 2, 0));
    ASSERT_EQ(j.write_fail, 1);
    LogJ_Record(&j, T0 + 2 * CAD_S, 3, 0);
    LogJ_Record(&j, T0 + 3 * CAD_S, 4, 0);
    ASSERT_EQ(M.mem[0][2], UINT64_MAX);                       /* дірка */
    LogJ k; LogJ_Mount(&k, &OPS, NULL, PG_DWS, 4, CAD);
    ASSERT_EQ(k.widx, 5);                                     /* за останнім непорожнім, не на дірці */
    LogJ_Anchor(&k, T0 + 5 * CAD_S, 1, LOGJ_REASON_BOOT, 1);
    ASSERT_EQ(M.reprogram_errors, 0);
    dump(&k);
    ASSERT_EQ(D.n, 4);
    for (int i = 0; i < 4; i++) { ASSERT_EQ(D.t[i], T0 + (uint32_t)i * CAD_S); ASSERT_EQ(D.r[i], i + 1); }
}

/* Мікросхема сказала «ні», а запис ліг: повторений, він дав би дві пари з однією міткою, а заголовок — обійдену сторінку. */
TEST(test_a_write_that_landed_despite_a_refusal_is_not_repeated)
{
    mock_init();
    LogJ j; LogJ_Mount(&j, &OPS, NULL, PG_DWS, 4, CAD);
    M.fail_program_at = 0; M.fail_program_n = 1000000; M.fail_lands = 1;
    LogJ_Arm_Boot(&j, 1, 1);
    const uint32_t n = PG_DWS * 2u + 100u;                    /* дві сторінки */
    for (uint32_t i = 0; i < n; i++) ASSERT_TRUE(LogJ_Record(&j, T0 + i * CAD_S, (uint16_t)i, 0));
    dump(&j);
    ASSERT_EQ(D.n, (int)n);
    ASSERT_TRUE(has_run(0, n));
    ASSERT_EQ(j.cur, 1); ASSERT_EQ(j.write_fail, 0);
}

/* Гасять лише своє. Монтування прочитало останню пару стертою й поставило курсор на неї: мікросхема відмовляє, бо там уже
 * записано, — і підтверджена пара мусить лишитись, а не стати нулем. */
TEST(test_a_dw_that_refused_is_not_zeroed)
{
    mock_init();
    LogJ j; LogJ_Mount(&j, &OPS, NULL, PG_DWS, 4, CAD);
    LogJ_Arm_Boot(&j, 1, 1);
    for (uint32_t i = 0; i < 20u; i++) LogJ_Record(&j, T0 + i * CAD_S, (uint16_t)i, 0);
    M.dead[0] = j.widx - 1; M.dead_how = DEAD_WAKES_ERASED; M.asleep[0] = 2;
    LogJ k; ASSERT_EQ(LogJ_Mount(&k, &OPS, NULL, PG_DWS, 4, CAD), 1);
    ASSERT_EQ(k.widx, j.widx - 1);                            /* обмануто: курсор — на записаному */
    for (uint32_t i = 20; i < 30u; i++) ASSERT_TRUE(LogJ_Record(&k, T0 + i * CAD_S, (uint16_t)i, 0));
    dump(&k);
    ASSERT_TRUE(has_run(0, 30));
    ASSERT_EQ(D.n, 30); ASSERT_EQ(D.corrupt, 0);
}

/* Програмування не діє кілька годин і вертається само: гинуть виміри тих годин, а сторінка й сусідня з нею — ні. Повторам
 * тому є межа: без неї перша ж пара перебрала б усі вільні dw, і кільце стерло б найстарішу сторінку завчасно. */
TEST(test_a_program_outage_costs_its_hours_not_the_page)
{
    mock_init();
    LogJ j; LogJ_Mount(&j, &OPS, NULL, PG_DWS, 4, CAD);
    LogJ_Arm_Boot(&j, 1, 1);
    uint32_t i = 0;
    for (; i < 40u; i++) LogJ_Record(&j, T0 + i * CAD_S, (uint16_t)i, 0);
    M.fail_program_at = M.programs; M.fail_program_n = 1000000;
    for (; i < 52u; i++) LogJ_Record(&j, T0 + i * CAD_S, (uint16_t)i, 0);
    M.fail_program_at = -1;
    for (; i < 90u; i++) LogJ_Record(&j, T0 + i * CAD_S, (uint16_t)i, 0);
    ASSERT_EQ(j.cur, 0); ASSERT_EQ(M.erases[1], 0);
    dump(&j);
    ASSERT_TRUE(has_run(0, 40)); ASSERT_TRUE(has_run(52, 90));
}

/* [FW.70] Скид посеред програмування лишає dw, що на WL читається з ECC double error і NMI;
 * глю віддає його як LOGJ_UNREADABLE_DW (common/flash_eccd.h). Двійник дірки від відмови. */
TEST(test_unreadable_dw_is_corrupt_in_dump_and_never_reprogrammed)
{
    mock_init();
    LogJ j; LogJ_Mount(&j, &OPS, NULL, PG_DWS, 4, CAD);
    LogJ_Anchor(&j, T0, 1, LOGJ_REASON_BOOT, 1);
    for (int i = 0; i < 4; i++) LogJ_Record(&j, T0 + (uint32_t)i * CAD_S, (uint16_t)i, 0);
    M.mem[0][j.widx] = LOGJ_UNREADABLE_DW;                    /* скид посеред наступної пари */
    LogJ k;
    ASSERT_EQ(LogJ_Mount(&k, &OPS, NULL, PG_DWS, 4, CAD), 1);
    ASSERT_EQ(k.widx, j.widx + 1);                            /* за нечитабельним, не на ньому */
    uint32_t t = T0 + 6u * CAD_S;
    LogJ_Arm_Boot(&k, 4, 1);
    LogJ_Record(&k, t, 100, 0);
    LogJ_Record(&k, t + CAD_S, 101, 0);
    ASSERT_EQ(M.reprogram_errors, 0);
    dump(&k);
    ASSERT_EQ(D.corrupt, 1);
    ASSERT_EQ(D.n, 4 + 2);
    ASSERT_EQ(D.r[3], 3); ASSERT_EQ(D.t[4], t); ASSERT_EQ(D.r[5], 101);
    LogJIter it; LogJRec r; char line[LOGJ_FORMAT_CAP];
    LogJ_Iter_Begin(&it, &k);
    while (LogJ_Iter_Next(&it, &r) && r.kind != LOGJ_REC_CORRUPT) { }
    ASSERT_EQ(r.kind, LOGJ_REC_CORRUPT);
    ASSERT_TRUE(LogJ_Format(line, sizeof line, &r) > 0);
    ASSERT_STR(line, "#X,0000000000000000\n");
}

/* Сторінку стерто під відкриття, а скид обірвав програмування її заголовка: такий заголовок
 * не стає сторінкою, а наступне відкриття стирає її знову, не пише поверх. Поточна сторінка —
 * на межі seq (0xFF): справжній наступний заголовок мав би seq 0, тобто стоїть там само, де
 * нуль від глю, і лише тут журнал, що прийняв би 0 за заголовок, взяв би рядок за найновішу. */
TEST(test_unreadable_page_header_is_not_mounted_and_is_erased_before_reuse)
{
    mock_init();
    LogJ j; LogJ_Mount(&j, &OPS, NULL, PG_DWS, 4, CAD);
    j.seq = 0xFEu;                                            /* перше відкриття — seq 0xFF */
    LogJ_Anchor(&j, T0, 1, LOGJ_REASON_BOOT, 1);
    for (uint32_t i = 0; j.widx < PG_DWS; i++) LogJ_Record(&j, T0 + i * CAD_S, (uint16_t)i, 0);
    M.mem[1][0] = LOGJ_UNREADABLE_DW;
    LogJ k;
    ASSERT_EQ(LogJ_Mount(&k, &OPS, NULL, PG_DWS, 4, CAD), 1);
    ASSERT_EQ(k.cur, 0); ASSERT_EQ(k.seq, 0xFF); ASSERT_EQ(k.widx, PG_DWS);
    int e1 = M.erases[1];
    ASSERT_TRUE(LogJ_Anchor(&k, T0 + 600u * CAD_S, 1, LOGJ_REASON_BOOT, 4));
    ASSERT_EQ(M.erases[1], e1 + 1);
    ASSERT_EQ(LogJ_Type(M.mem[1][0]), LOGJ_TYPE_PAGE);
    ASSERT_EQ(logj_page_seq(M.mem[1][0]), 0);                 /* 0xFF + 1 */
    ASSERT_EQ(M.reprogram_errors, 0);
}

/* Одне хибне читання будь-де в житті журналу — на монтуванні, після стирання, у дампі — не міняє нічого: Flash байт у байт
 * та сама, дамп той самий. Нуль замість справного dw міг би дати запізнілий NMI чужого порваного (common/flash_eccd.h); 0xFF і чинний
 * заголовок чужої сторінки — про запас. */
TEST(test_one_misread_anywhere_changes_nothing)
{
    static uint64_t mem[MAX_PG][PG_DWS];
    static Dump honest;
    const uint64_t as[3] = { LOGJ_UNREADABLE_DW, UINT64_MAX, LogJ_Pack_Page(1u, CAD, 77u, T0) };
    for (int r = -1, reads = 0; r < reads; r++)
        for (int k = 0; k < 3; k++) {
            mock_init();
            M.pg = 8u; M.misread_at = r; M.misread_as = as[k];
            LogJ j;
            uint32_t i = 0;
            for (int boot = 0; boot < 6; boot++) {              /* кільце обертається двічі, голова — щоразу на іншому dw */
                LogJ_Mount(&j, &OPS, NULL, 8u, 4, CAD);
                LogJ_Arm_Boot(&j, 4, 1);
                for (int n = 0; n < 18; n++, i++) LogJ_Record(&j, T0 + i * CAD_S, (uint16_t)i, 0);
            }
            LogJ_Mount(&j, &OPS, NULL, 8u, 4, CAD);
            dump(&j);
            if (r < 0) { reads = M.reads; memcpy(mem, M.mem, sizeof mem); honest = D; continue; }
            const int same = !memcmp(mem, M.mem, sizeof mem) && D.n == honest.n && D.anchors == honest.anchors && !D.corrupt
                          && !memcmp(D.t, honest.t, (size_t)D.n * sizeof D.t[0]) && !memcmp(D.r, honest.r, (size_t)D.n * sizeof D.r[0]);
            if (!same) printf(" [читання %d із %d, замість нього №%d: вимірів %d, а було %d]", r, reads, k, D.n, honest.n);
            ASSERT_TRUE(same);
        }
}

/* Живлення зникло в мить, коли лягав заголовок нової сторінки. Він дописався й прочитався цілим, але вмісту після
 * обірваної операції ніхто не обіцяє (RM0461 §3.3.6): не прочитайся він згодом, за ним зникли б усі записи сторінки.
 * Тож сторінку, де є лише заголовок, журнал відкриває знову. */
TEST(test_header_written_at_the_cut_is_written_again)
{
    static LogJ j;                                             /* static — переживають longjmp */
    static uint32_t i;
    mock_init();
    LogJ_Mount(&j, &OPS, NULL, PG_DWS, 4, CAD);
    LogJ_Anchor(&j, T0, 1, LOGJ_REASON_BOOT, 1);
    for (i = 0; j.widx < PG_DWS; i++) LogJ_Record(&j, T0 + i * CAD_S, (uint16_t)i, 0);
    LogJ_Record(&j, T0 + i * CAD_S, (uint16_t)i, 0);
    M.die_in = 1; M.die_how = 1;                               /* стирання пройшло; заголовок ліг цілим, але обірваним */
    if (!setjmp(DIE)) LogJ_Record(&j, T0 + (i + 1u) * CAD_S, (uint16_t)(i + 1u), 0);
    ASSERT_TRUE(logj_page_ok(M.mem[1][0]) && M.mem[1][1] == UINT64_MAX);
    const int e1 = M.erases[1];

    i += 2u;
    ASSERT_EQ(LogJ_Mount(&j, &OPS, NULL, PG_DWS, 4, CAD), 1);
    LogJ_Arm_Boot(&j, 4, 1);
    for (uint32_t n = 0; n < 10u; n++) LogJ_Record(&j, T0 + (i + n) * CAD_S, (uint16_t)(i + n), 0);
    ASSERT_EQ(j.cur, 1); ASSERT_EQ(j.seq, 1);
    if (M.erases[1] == e1) M.mem[1][0] = LOGJ_UNREADABLE_DW;   /* той самий обірваний dw одного дня не прочитався */
    ASSERT_EQ(LogJ_Mount(&j, &OPS, NULL, PG_DWS, 4, CAD), 1);
    dump(&j);
    ASSERT_TRUE(has_run(0, i - 2u));
    ASSERT_TRUE(has_run(i, i + 10u));
    ASSERT_EQ(M.reprogram_errors, 0);
}

TEST(test_erase_failure_moves_to_next_page)
{
    mock_init();
    LogJ j; LogJ_Mount(&j, &OPS, NULL, PG_DWS, 4, CAD);
    M.fail_erase_page = 0;
    ASSERT_TRUE(LogJ_Anchor(&j, T0, 1, LOGJ_REASON_BOOT, 1)); /* мертва сторінка 0 — друга спроба */
    ASSERT_EQ(j.write_fail, 1);
    ASSERT_EQ(LogJ_Type(M.mem[1][0]), LOGJ_TYPE_PAGE);
    ASSERT_EQ(logj_page_seq(M.mem[1][0]), 1);                 /* seq зрушив і на відмові */
    LogJ_Record(&j, T0 + CAD_S, 9, 0);
    LogJ_Record(&j, T0 + 2 * CAD_S, 10, 0);
    dump(&j);
    ASSERT_EQ(D.n, 2); ASSERT_EQ(D.r[1], 10);
}

TEST(test_time_set_anchor_marks_validity)
{
    mock_init();
    LogJ j; LogJ_Mount(&j, &OPS, NULL, PG_DWS, 4, CAD);
    LogJ_Anchor(&j, 1000, 0, LOGJ_REASON_BOOT, 1);            /* RTC не виставлено */
    LogJ_Record(&j, 1000, 1, 0);
    LogJ_Anchor(&j, T0, 1, LOGJ_REASON_TIME_SET, 0);
    LogJ_Record(&j, T0, 2, 0);
    LogJ_Record(&j, T0 + CAD_S, 3, 0);
    LogJIter it; LogJRec r; int meas = 0, valid = 0;
    LogJ_Iter_Begin(&it, &j);
    while (LogJ_Iter_Next(&it, &r))
        if (r.kind == LOGJ_REC_MEAS) { meas++; valid += r.time_valid; }
    ASSERT_EQ(meas, 3); ASSERT_EQ(valid, 2);                  /* пару до виставлення обірвано — без NA */
}

TEST(test_format_lines)
{
    char b[64];
    LogJRec r = {0};
    r.kind = LOGJ_REC_MEAS; r.t_s = 1764000000u; r.time_valid = 1; r.reading = 31207; r.temp = -25;
    LogJ_Format(b, sizeof b, &r); ASSERT_STR(b, "1764000000,1,31207,-12.5\n");
    r.reading = LOGJ_READING_NONE; r.temp = LOGJ_TEMP_NONE; r.time_valid = 0;
    LogJ_Format(b, sizeof b, &r); ASSERT_STR(b, "1764000000,0,NA,NA\n");
    r.reading = 0; r.temp = 7;
    LogJ_Format(b, sizeof b, &r); ASSERT_STR(b, "1764000000,0,0,3.5\n");
    LogJRec a = {0};
    a.kind = LOGJ_REC_ANCHOR; a.type = LOGJ_TYPE_RESUME; a.tag = (LOGJ_REASON_BOOT << 8) | 4;
    a.t_s = 42; a.time_valid = 1; a.cad_min = 30;
    LogJ_Format(b, sizeof b, &a); ASSERT_STR(b, "#R,0,4,42,1,30\n");
    a.type = LOGJ_TYPE_PAGE; a.tag = 17;
    LogJ_Format(b, sizeof b, &a); ASSERT_STR(b, "#P,17,42,1,30\n");
    LogJRec x = {0}; x.kind = LOGJ_REC_CORRUPT; x.raw = 0x0123456789abcdefULL;
    LogJ_Format(b, sizeof b, &x); ASSERT_STR(b, "#X,0123456789abcdef\n");
    r.reading = 31207; r.temp = -25; r.time_valid = 1;
    ASSERT_EQ(LogJ_Format(b, LOGJ_FORMAT_CAP, &r), strlen("1764000000,1,31207,-12.5\n"));
    ASSERT_EQ(LogJ_Format(b, LOGJ_FORMAT_CAP - 1u, &r), 0);
    a.type = LOGJ_TYPE_RESUME; a.tag = 0xFFFF; a.t_s = UINT32_MAX; a.cad_min = 255;
    ASSERT_EQ(LogJ_Format(b, LOGJ_FORMAT_CAP, &a), strlen("#R,255,255,4294967295,1,255\n"));
    ASSERT_TRUE(strlen("#R,255,255,4294967295,1,255\n") + 1u <= LOGJ_FORMAT_CAP);
}

TEST(test_corrupt_dword_is_reported_not_swallowed)
{
    mock_init();
    LogJ j; LogJ_Mount(&j, &OPS, NULL, PG_DWS, 4, CAD);
    LogJ_Anchor(&j, T0, 1, LOGJ_REASON_BOOT, 1);
    M.mem[0][2] = 0x5000000000000001ULL;                      /* тип 0x5 — не наш */
    LogJ k; LogJ_Mount(&k, &OPS, NULL, PG_DWS, 4, CAD);
    dump(&k);
    ASSERT_EQ(D.corrupt, 1);
}

TEST(test_sensor_failure_is_an_NA_row)
{
    mock_init();
    LogJ j; LogJ_Mount(&j, &OPS, NULL, PG_DWS, 4, CAD);
    LogJ_Anchor(&j, T0, 1, LOGJ_REASON_BOOT, 1);
    LogJ_Record(&j, T0, LOGJ_READING_NONE, LOGJ_TEMP_NONE);  /* прокинувся, не зміг поміряти */
    LogJ_Record(&j, T0 + CAD_S, 5, 2);
    dump(&j);
    ASSERT_EQ(D.n, 2);
    ASSERT_EQ(D.r[0], LOGJ_READING_NONE); ASSERT_EQ(D.c[0], LOGJ_TEMP_NONE);
    ASSERT_EQ(D.r[1], 5);
}

/* Три відмови поспіль — заголовок двічі й останній dw тієї ж сторінки — це вже не комірка, а програмування: пауза. */
#define NOTHING_TAKES 3
TEST(test_program_failure_pauses_then_resumes_by_itself)
{
    mock_init();
    LogJ j; LogJ_Mount(&j, &OPS, NULL, PG_DWS, 4, CAD);
    LogJ_Anchor(&j, T0, 1, LOGJ_REASON_BOOT, 1);
    int n = (int)(PG_DWS - 2u) * 2;                           /* сторінка 0 рівно повна */
    for (int i = 0; i < n; i++) LogJ_Record(&j, T0 + (uint32_t)i * CAD_S, (uint16_t)i, 0);
    LogJ_Record(&j, T0 + (uint32_t)n * CAD_S, (uint16_t)n, 0);
    M.fail_program_at = M.programs; M.fail_program_n = NOTHING_TAKES;   /* відкрити сторінку 1 нічим */
    LogJ_Record(&j, T0 + (uint32_t)(n + 1) * CAD_S, (uint16_t)(n + 1), 0);
    ASSERT_EQ(j.write_fail, NOTHING_TAKES);
    ASSERT_TRUE(LogJ_Holding(&j));                            /* пауза видна, не мімікрує під тишу */
    for (int i = n + 2; i < n + 5; i++) LogJ_Record(&j, T0 + (uint32_t)i * CAD_S, (uint16_t)i, 0);
    ASSERT_TRUE(!LogJ_Holding(&j));
    ASSERT_EQ(j.cur, 1);                                      /* та сама стерта сторінка — історія не тратиться */
    dump(&j);
    ASSERT_EQ(D.n, n + 2);                                    /* втрачено пару n, n+1 і вимір паузи */
    for (int i = 0; i < n; i++) { ASSERT_EQ(D.t[i], T0 + (uint32_t)i * CAD_S); ASSERT_EQ(D.r[i], i); }
    ASSERT_EQ(D.r[n], n + 3); ASSERT_EQ(D.t[n + 1], T0 + (uint32_t)(n + 4) * CAD_S);
    ASSERT_EQ(M.reprogram_errors, 0);
    /* між відмовами сторінка відкрилась — друга коштує знову найкоротшої паузи, а не подвоєної */
    for (int i = n + 5; j.cur == 1 && !LogJ_Holding(&j); i++) {
        LogJ before = j; Mock flash = M;
        LogJ_Record(&j, T0 + (uint32_t)i * CAD_S, (uint16_t)i, 0);
        if (j.cur == 1) continue;                             /* сторінка 1 ще не повна */
        j = before; M = flash;                                /* той самий вимір, але сторінки 2 відкрити нічим */
        M.fail_program_at = M.programs; M.fail_program_n = NOTHING_TAKES;
        LogJ_Record(&j, T0 + (uint32_t)i * CAD_S, (uint16_t)i, 0);
    }
    ASSERT_TRUE(LogJ_Holding(&j));
    ASSERT_EQ(j.hold_len, 1);
}

TEST(test_resume_program_failure_keeps_timestamps_true)
{
    mock_init();
    LogJ j; LogJ_Mount(&j, &OPS, NULL, PG_DWS, 4, CAD);
    LogJ_Anchor(&j, T0, 1, LOGJ_REASON_BOOT, 1);
    for (int i = 0; i < 96; i++) LogJ_Record(&j, T0 + (uint32_t)i * CAD_S, (uint16_t)i, 0);
    LogJ k; LogJ_Mount(&k, &OPS, NULL, PG_DWS, 4, CAD);      /* скид через дві доби */
    uint32_t t = T0 + 2u * 86400u + 777u;                     /* не на сітці старого якоря */
    M.fail_program_at = M.programs;                           /* якір відновлення — відмова */
    ASSERT_EQ(LogJ_Anchor(&k, t, 1, LOGJ_REASON_BOOT, 4), 0);
    ASSERT_EQ(k.open, 1);
    ASSERT_EQ(k.cur, 0);                                      /* повтор на тій самій сторінці, без стирання */
    for (int i = 0; i < 4; i++) LogJ_Record(&k, t + (uint32_t)i * CAD_S, (uint16_t)(200 + i), 0);
    dump(&k);
    ASSERT_EQ(D.n, 96 + 4);
    for (int i = 0; i < 4; i++) { ASSERT_EQ(D.t[96 + i], t + (uint32_t)i * CAD_S); ASSERT_EQ(D.r[96 + i], 200 + i); }
    ASSERT_EQ(M.erases[1], 0);
}

TEST(test_resume_double_failure_closes_page_and_dates_stay_true)
{
    mock_init();
    LogJ j; LogJ_Mount(&j, &OPS, NULL, PG_DWS, 4, CAD);
    LogJ_Anchor(&j, T0, 1, LOGJ_REASON_BOOT, 1);
    for (int i = 0; i < 96; i++) LogJ_Record(&j, T0 + (uint32_t)i * CAD_S, (uint16_t)i, 0);
    LogJ k; LogJ_Mount(&k, &OPS, NULL, PG_DWS, 4, CAD);
    uint32_t t = T0 + 2u * 86400u + 777u;
    M.fail_program_at = M.programs; M.fail_program_n = 2;     /* якір і його повтор */
    ASSERT_EQ(LogJ_Anchor(&k, t, 1, LOGJ_REASON_BOOT, 4), 0);
    ASSERT_EQ(k.open, 0);
    for (int i = 0; i < 4; i++) LogJ_Record(&k, t + (uint32_t)i * CAD_S, (uint16_t)(200 + i), 0);
    ASSERT_EQ(k.cur, 1);
    dump(&k);
    ASSERT_EQ(D.n, 96 + 4);
    for (int i = 0; i < 4; i++) { ASSERT_EQ(D.t[96 + i], t + (uint32_t)i * CAD_S); ASSERT_EQ(D.r[96 + i], 200 + i); }
}

TEST(test_resume_failure_after_rotation_erases_nothing_more)
{
    mock_init();
    LogJ j; LogJ_Mount(&j, &OPS, NULL, PG_DWS, 4, CAD);
    LogJ_Anchor(&j, T0, 1, LOGJ_REASON_BOOT, 1);
    int n = (int)(PG_DWS - 2u) * 2;                           /* сторінка 0 рівно повна */
    for (int i = 0; i < n; i++) LogJ_Record(&j, T0 + (uint32_t)i * CAD_S, (uint16_t)i, 0);
    LogJ k; LogJ_Mount(&k, &OPS, NULL, PG_DWS, 4, CAD);
    uint32_t t = T0 + (uint32_t)n * CAD_S + 600u;
    M.fail_program_at = M.programs + 1;                       /* заголовок стор. 1 — так, якір — ні */
    ASSERT_EQ(LogJ_Anchor(&k, t, 1, LOGJ_REASON_BOOT, 4), 0);
    ASSERT_EQ(k.open, 1); ASSERT_EQ(k.cur, 1);
    ASSERT_EQ(k.widx, 2);                                     /* заголовок уже якір — без повтору */
    ASSERT_EQ(M.erases[2], 0);                                /* і без стирання */
    LogJ_Record(&k, t, 300, 0);
    LogJ_Record(&k, t + CAD_S, 301, 0);
    dump(&k);
    ASSERT_EQ(D.n, n + 2);
    ASSERT_EQ(D.t[n], t); ASSERT_EQ(D.t[n + 1], t + CAD_S);
}

TEST(test_persistent_program_failure_backs_off_and_recovers_without_reset)
{
    mock_init();
    LogJ j; LogJ_Mount(&j, &OPS, NULL, PG_DWS, 18, CAD);
    LogJ_Anchor(&j, T0, 1, LOGJ_REASON_BOOT, 1);
    int n = (int)(PG_DWS - 2u) * 2 + 9 * (int)(PG_DWS - 1u) * 2;  /* сторінки 0…9 рівно повні */
    int i = 0;
    for (; i < n; i++) LogJ_Record(&j, T0 + (uint32_t)i * CAD_S, (uint16_t)i, 0);
    int e0 = 0; for (unsigned p = 0; p < 18; p++) e0 += M.erases[p];
    M.fail_program_at = M.programs; M.fail_program_n = 1000000; /* глю зламано: програмування — ніколи */
    for (int e = i + 4 * 48; i < e; i++) LogJ_Record(&j, T0 + (uint32_t)i * CAD_S, (uint16_t)i, 0);
    int e1 = 0; for (unsigned p = 0; p < 18; p++) e1 += M.erases[p];
    ASSERT_TRUE(e1 - e0 <= 18);                               /* ≈ 12 першої доби, далі дві на добу */
    ASSERT_EQ(M.erases[10], e1 - e0);                         /* і всі — тієї самої сторінки */
    ASSERT_TRUE(LogJ_Holding(&j));
    M.fail_program_at = -1;                                   /* відмова минула — скиду немає */
    for (int e = i + (int)LOGJ_HOLD_MAX + 4; i < e; i++) LogJ_Record(&j, T0 + (uint32_t)i * CAD_S, (uint16_t)i, 0);
    ASSERT_TRUE(!LogJ_Holding(&j));
    ASSERT_TRUE(j.open);
    dump(&j);
    int hist = 0; for (int q = 0; q < D.n; q++) hist += (D.r[q] < n);
    ASSERT_EQ(hist, n);                                       /* історія сторінок 0…9 ціла */
    ASSERT_TRUE(D.r[D.n - 1] > n);                            /* і запис відновився сам */
    for (int q = 1; q < D.n; q++) ASSERT_TRUE(D.t[q] > D.t[q - 1]);
}

TEST(test_mount_last_slot_honours_closed_half)
{
    mock_init();
    LogJ j; LogJ_Mount(&j, &OPS, NULL, PG_DWS, 4, CAD);
    LogJ_Anchor(&j, T0, 1, LOGJ_REASON_BOOT, 1);
    LogJ_Record(&j, T0, 1, 0);
    LogJ_Record(&j, T0 + 3 * CAD_S, 2, 0);                    /* пропуск: A записано з закритою B */
    LogJ k; LogJ_Mount(&k, &OPS, NULL, PG_DWS, 4, CAD);
    ASSERT_EQ(k.last_g, T0);                                  /* слот B не існував — не зайнятий */
    LogJ_Record(&k, T0 + CAD_S, 3, 0);
    LogJ_Record(&k, T0 + 2 * CAD_S, 4, 0);
    dump(&k);
    ASSERT_EQ(D.anchors, 2);                                  /* без зайвого якоря розриву */
    ASSERT_EQ(D.n, 3);
    ASSERT_EQ(D.t[1], T0 + CAD_S); ASSERT_EQ(D.t[2], T0 + 2 * CAD_S);
}

TEST(test_erase_failure_mid_pair_keeps_both_halves)
{
    mock_init();
    LogJ j; LogJ_Mount(&j, &OPS, NULL, PG_DWS, 4, CAD);
    LogJ_Anchor(&j, T0, 1, LOGJ_REASON_BOOT, 1);
    int n = (int)(PG_DWS - 2u) * 2;
    for (int i = 0; i < n + 1; i++) LogJ_Record(&j, T0 + (uint32_t)i * CAD_S, (uint16_t)i, 0);
    M.fail_erase_page = 1;
    LogJ_Record(&j, T0 + (uint32_t)(n + 1) * CAD_S, (uint16_t)(n + 1), 0);
    dump(&j);
    ASSERT_EQ(D.n, n + 2);
    ASSERT_EQ(D.r[n], n); ASSERT_EQ(D.r[n + 1], n + 1);
    ASSERT_EQ(j.cur, 2);
}

TEST(test_stale_page_after_erase_failure_is_not_dumped)
{
    mock_init();
    LogJ j; LogJ_Mount(&j, &OPS, NULL, PG_DWS, 3, CAD);
    LogJ_Anchor(&j, T0, 1, LOGJ_REASON_BOOT, 1);
    int per = (int)(PG_DWS - 1u) * 2, i = 0;
    for (; i < per * 3 - 2; i++) LogJ_Record(&j, T0 + (uint32_t)i * CAD_S, (uint16_t)i, 0);
    M.fail_erase_page = 0;                                    /* повернення на сторінку 0 — відмова */
    for (int e = i + 40; i < e; i++) LogJ_Record(&j, T0 + (uint32_t)i * CAD_S, (uint16_t)i, 0);
    ASSERT_EQ(LogJ_Type(M.mem[0][0]), LOGJ_TYPE_PAGE);        /* стара сторінка 0 лишилась */
    dump(&j);
    for (int q = 1; q < D.n; q++) ASSERT_TRUE(D.t[q] > D.t[q - 1]);
    ASSERT_TRUE(D.r[0] >= 508);                               /* стара сторінка 0 несла 0…507 — у дамп не йде */
}

TEST(test_mount_picks_newest_across_seq_wrap)
{
    mock_init();
    LogJ j; LogJ_Mount(&j, &OPS, NULL, PG_DWS, 4, CAD);
    j.seq = 0xFCu;                                            /* наступне відкриття — seq 0xFD */
    LogJ_Anchor(&j, T0, 1, LOGJ_REASON_BOOT, 1);
    int n = (int)(PG_DWS - 1u) * 2 * 4;                       /* FE · FF · 00 і знову стор. 0 = 01 */
    for (int i = 0; i < n; i++) LogJ_Record(&j, T0 + (uint32_t)i * CAD_S, (uint16_t)i, 0);
    ASSERT_EQ(logj_page_seq(M.mem[3][0]), 0x00);
    ASSERT_EQ(logj_page_seq(M.mem[0][0]), 0x01);
    LogJ k;
    ASSERT_EQ(LogJ_Mount(&k, &OPS, NULL, PG_DWS, 4, CAD), 1);
    ASSERT_EQ(k.cur, 0); ASSERT_EQ(k.seq, 1);                 /* найновіша — НИЖЧА за номером */
    dump(&k);
    for (int q = 1; q < D.n; q++) ASSERT_EQ(D.t[q], D.t[q - 1] + CAD_S);
    ASSERT_EQ(D.r[0], (int)(PG_DWS - 2u) * 2);                /* найстаріша вціліла — сторінка 1 */
    ASSERT_EQ(D.r[D.n - 1], n - 1);
}

/* Комірка, що не береться ніколи, — будь-де в кільці, хоч мікросхема відмовляє, хоч каже «ок», хоч бреше: у тілі сторінки
 * вона не коштує жодного виміру й не дає другого рядка з тією самою міткою, на місці заголовка — коштує самої сторінки, і
 * кільце коротше на неї. */
TEST(test_a_dead_cell_costs_no_measurement_wherever_it_sits)
{
    enum { DWS = 8, PAGES = 4, N = 400 };
    for (int c = 0; c < PAGES * DWS; c++)
        for (int how = 0; how < DEAD_KINDS; how++)
            for (uint32_t life = 50; life <= N; life += N - 50) {      /* зі скидами й без */
                mock_init();
                M.pg = DWS; M.dead[c / DWS] = c % DWS; M.dead_how = how;
                LogJ j;
                for (uint32_t i = 0; i < N; i++) {
                    if (i % life == 0u) { LogJ_Mount(&j, &OPS, NULL, DWS, PAGES, CAD); LogJ_Arm_Boot(&j, 4, 1); }
                    LogJ_Record(&j, T0 + i * CAD_S, (uint16_t)i, 0);
                }
                LogJ_Mount(&j, &OPS, NULL, DWS, PAGES, CAD);
                dump(&j);
                /* повні сторінки, крім відкритої; на них — щонайбільше один якір старту й мертвий dw */
                const uint32_t kept = 2u * ((c % DWS ? 3u : 2u) * (DWS - 1u) - 1u - (c % DWS != 0));
                if (!has_run(N - kept, N)) printf(" [комірка %d, рід %d, життя %u: останній вимір %d із %d]", c, how, (unsigned)life, D.n ? D.r[D.n - 1] : -1, N - 1);
                ASSERT_TRUE(has_run(N - kept, N));
                ASSERT_EQ(M.reprogram_errors, 0);
            }
}

/* Обійдена сторінка видна в дампі: номер `#P` перестрибує, а час рядків тече далі — ні сміття, ні нової епохи. */
TEST(test_a_skipped_page_shows_as_a_jump_of_the_page_number)
{
    mock_init();
    M.dead[2] = 0; M.dead_n = 32;                                      /* увесь рядок матриці — 32 dw (RM0461 §3.3.8) */
    LogJ j; LogJ_Mount(&j, &OPS, NULL, PG_DWS, 5, CAD);
    LogJ_Anchor(&j, T0, 1, LOGJ_REASON_BOOT, 1);
    const uint32_t n = 3u * (PG_DWS - 1u) * 2u - 2u;                   /* сторінки 0 · 1 · 3 рівно повні */
    for (uint32_t i = 0; i < n; i++) ASSERT_TRUE(LogJ_Record(&j, T0 + i * CAD_S, (uint16_t)i, 0));
    dump(&j);
    ASSERT_EQ(D.n, (int)n);
    ASSERT_TRUE(has_run(0, n));
    ASSERT_EQ(D.corrupt, 0);
    LogJIter it; LogJRec r; int page[4], pages = 0;
    LogJ_Iter_Begin(&it, &j);
    while (LogJ_Iter_Next(&it, &r)) if (r.kind == LOGJ_REC_ANCHOR && r.type == LOGJ_TYPE_PAGE && pages < 4) page[pages++] = r.tag;
    ASSERT_EQ(pages, 3);
    ASSERT_EQ(page[0], 0); ASSERT_EQ(page[1], 1); ASSERT_EQ(page[2], 3);
}

/* Стеля: дві сторінки без заголовка поспіль коштують однієї пари — за виклик пробують дві, — а журнал іде далі третьою. */
TEST(test_two_dead_pages_in_a_row_cost_one_pair)
{
    mock_init();
    M.dead[2] = M.dead[3] = 0;
    LogJ j; LogJ_Mount(&j, &OPS, NULL, PG_DWS, 8, CAD);
    LogJ_Anchor(&j, T0, 1, LOGJ_REASON_BOOT, 1);
    const uint32_t full = 2u * (PG_DWS - 1u) * 2u - 2u;                /* сторінки 0 і 1 рівно повні */
    for (uint32_t i = 0; i < full + 100u; i++) LogJ_Record(&j, T0 + i * CAD_S, (uint16_t)i, 0);
    ASSERT_EQ(j.cur, 4);
    dump(&j);
    ASSERT_EQ(D.n, (int)full + 98);
    ASSERT_TRUE(has_run(0, full)); ASSERT_TRUE(has_run(full + 2u, full + 100u));
}

/* Одна відмова заголовка — ще не мертва комірка: сторінку стирають і пробують удруге, і кільця вона не вкорочує. */
TEST(test_header_refused_once_costs_nothing)
{
    mock_init();
    LogJ j; LogJ_Mount(&j, &OPS, NULL, PG_DWS, 4, CAD);
    LogJ_Anchor(&j, T0, 1, LOGJ_REASON_BOOT, 1);
    const uint32_t n = (PG_DWS - 2u) * 2u;                             /* сторінка 0 рівно повна */
    for (uint32_t i = 0; i < n + 1u; i++) LogJ_Record(&j, T0 + i * CAD_S, (uint16_t)i, 0);
    M.fail_program_at = M.programs;
    ASSERT_TRUE(LogJ_Record(&j, T0 + (n + 1u) * CAD_S, (uint16_t)(n + 1u), 0));
    ASSERT_EQ(j.cur, 1); ASSERT_EQ(j.seq, 1);
    dump(&j);
    ASSERT_TRUE(has_run(0, n + 2u));
    ASSERT_EQ(M.reprogram_errors, 0);
}

/* Заголовок сторінки несе CRC-8: будь-яка зміна 1–3 біт — уже не заголовок (повний перебір,
 * 4 × 43 744 варіанти). Золоте значення пінить кодування на Flash: журнал, записаний пілотом,
 * мусить читатися наступною прошивкою. */
TEST(test_page_header_crc_catches_every_1_to_3_bit_change)
{
    ASSERT_EQ(LogJ_Pack_Page(1u, 30u, 0x5Au, 1764000000u), 0x311E5A2969248100ll);
    const uint64_t hs[4] = { LogJ_Pack_Page(1u, 30u, 0x5Au, 1764000000u),
                             LogJ_Pack_Page(0u, 255u, 0xFFu, UINT32_MAX),
                             LogJ_Pack_Page(0u, 0u, 0u, 0u),
                             LogJ_Pack_Page(1u, 30u, 0u, 946684877u) };
    for (int h = 0; h < 4; h++) {
        ASSERT_TRUE(logj_page_ok(hs[h]));
        for (int a = 0; a < 64; a++) {
            uint64_t ea = 1ull << a;
            ASSERT_TRUE(!logj_page_ok(hs[h] ^ ea));
            for (int b = a + 1; b < 64; b++) {
                uint64_t eb = ea | (1ull << b);
                ASSERT_TRUE(!logj_page_ok(hs[h] ^ eb));
                for (int c = b + 1; c < 64; c++) ASSERT_TRUE(!logj_page_ok(hs[h] ^ eb ^ (1ull << c)));
            }
        }
    }
    ASSERT_TRUE(!logj_page_ok(UINT64_MAX));                   /* стерте й нечитабельне — контракт */
    ASSERT_TRUE(!logj_page_ok(LOGJ_UNREADABLE_DW));           /* валідатора; тут судить нібл типу */
}

/* Голова — сторінка 0 (seq 4), повна; наступне відкриття стирає найстарішу — сторінку 1 (seq 1),
 * і живлення зникає посеред стирання. Три форми напівстертого заголовка на моделі
 * «стирання лише піднімає біти»: seq поповз у 5 = «найновіший + 1» — за самим місцем його не
 * відрізнити від щойно відкритої сторінки; у 3, seq живої сторінки 3; лишився своїм, а поповзли
 * секунди — дамп датував би сторінку хибно. Монтування бере справжню голову, дамп сміття не несе,
 * наступне відкриття стирає сторінку 1 знову. */
TEST(test_torn_erase_header_is_not_a_page)
{
    static const uint64_t creep[3]  = { 0x04ull << 40, 0x02ull << 40, 0u };
    static const uint8_t  claims[3] = { 5u, 3u, 1u };
    for (int v = 0; v < 3; v++) {
        mock_init();
        LogJ j; LogJ_Mount(&j, &OPS, NULL, PG_DWS, 4, CAD);
        LogJ_Anchor(&j, T0, 1, LOGJ_REASON_BOOT, 1);
        uint32_t i = 0;
        for (; i < 100000u && !(j.open && j.cur == 0 && j.seq == 4 && j.widx == PG_DWS); i++)
            LogJ_Record(&j, T0 + i * CAD_S, (uint16_t)i, 0);
        ASSERT_EQ(j.cur, 0); ASSERT_EQ(j.widx, PG_DWS);
        uint64_t old = M.mem[1][0];
        ASSERT_TRUE(logj_page_ok(old)); ASSERT_EQ(logj_page_seq(old), 1);
        uint64_t torn = old | creep[v] | 0x00F00F00ull;           /* і секунди піднялись */
        ASSERT_EQ(LogJ_Type(torn), LOGJ_TYPE_PAGE);
        ASSERT_EQ(logj_page_seq(torn), claims[v]);
        ASSERT_TRUE(!logj_page_ok(torn));
        M.mem[1][0] = torn;
        for (uint16_t d = 1; d < PG_DWS; d++)                     /* тіло — частково стерте */
            M.mem[1][d] = (d % 3u == 0u) ? UINT64_MAX : (M.mem[1][d] | 0x0F0000F000F0000Full);

        LogJ k;
        ASSERT_EQ(LogJ_Mount(&k, &OPS, NULL, PG_DWS, 4, CAD), 1);
        ASSERT_EQ(k.cur, 0); ASSERT_EQ(k.seq, 4); ASSERT_EQ(k.widx, PG_DWS);
        dump(&k);
        ASSERT_EQ(D.corrupt, 0);                                  /* сміття сторінки 1 у дамп не йде */
        ASSERT_EQ(D.n, (int)(PG_DWS - 1u) * 2 * 3);               /* сторінки 2 · 3 · 0, кожна повна */
        ASSERT_EQ(D.r[D.n - 1], (int)(i - 1u));
        for (int q = 1; q < D.n; q++) ASSERT_EQ(D.t[q], D.t[q - 1] + CAD_S);

        LogJ_Arm_Boot(&k, 4, 1);
        LogJ_Record(&k, T0 + i * CAD_S, (uint16_t)i, 0); i++;
        LogJ_Record(&k, T0 + i * CAD_S, (uint16_t)i, 0); i++;
        ASSERT_TRUE(logj_page_ok(M.mem[1][0]));
        ASSERT_EQ(logj_page_seq(M.mem[1][0]), 5);
        ASSERT_EQ(M.reprogram_errors, 0);
        dump(&k);
        ASSERT_EQ(D.corrupt, 0);
        ASSERT_EQ(D.r[D.n - 1], (int)(i - 1u));
        for (int q = 1; q < D.n; q++) ASSERT_EQ(D.t[q], D.t[q - 1] + CAD_S);
    }
}

/* CRC-8 пропускає ≈ 1 напівстертий заголовок на 256. Тут — саме такі, на тій самій моделі «стирання лише піднімає
 * біти»: сторінка стерта наполовину (0) чи ледь зачеплена, і тіло ще читається записами (1). Ким би заголовок не
 * назвався, три справжні сторінки лишаються в дампі, а наступне відкриття забирає щонайбільше одну, найстарішу. */
TEST(test_torn_erase_that_passes_crc_never_hides_the_ring)
{
    mock_init();
    LogJ j; LogJ_Mount(&j, &OPS, NULL, PG_DWS, 4, CAD);
    LogJ_Anchor(&j, T0, 1, LOGJ_REASON_BOOT, 1);
    uint32_t i = 0;
    for (; i < 100000u && !(j.open && j.cur == 0 && j.seq == 4 && j.widx == PG_DWS); i++)
        LogJ_Record(&j, T0 + i * CAD_S, (uint16_t)i, 0);
    static uint64_t whole[MAX_PG][PG_DWS];
    memcpy(whole, M.mem, sizeof whole);
    const uint32_t per = (PG_DWS - 1u) * 2u;
    uint64_t x = 0x9E3779B97F4A7C15ull;
    for (int slight = 0; slight < 2; slight++) {
        int newest = 0, live = 0, next = 0;                    /* ким назвався: найновішим · живою сторінкою · рівно «наступною» */
        while (newest < 20 || live < 3 || next < 3) {
            uint64_t up[PG_DWS], h = 0;
            for (unsigned d = 0; d < PG_DWS; d++) {
                up[d] = UINT64_MAX;                            /* піднявся кожен другий нульовий біт — або один із 32 */
                for (int k = 0; k < (slight ? 5 : 1); k++) { x ^= x << 13; x ^= x >> 7; x ^= x << 17; up[d] &= x; }
                if (d == 0u) h = whole[1][0] | up[0];
                if (h == whole[1][0] || !logj_page_ok(h)) break;
            }
            if (h == whole[1][0] || !logj_page_ok(h)) continue;
            const uint8_t q = logj_page_seq(h);
            newest += (int8_t)(uint8_t)(q - 5u) > 0; live += q >= 2u && q <= 4u; next += q == 5u;
            memcpy(M.mem, whole, sizeof whole);
            for (unsigned d = 0; d < PG_DWS; d++) M.mem[1][d] |= up[d];

            LogJ k;
            ASSERT_EQ(LogJ_Mount(&k, &OPS, NULL, PG_DWS, 4, CAD), 1);
            dump(&k);
            ASSERT_TRUE(has_run(i - 3u * per, i));             /* сторінки 2 · 3 · 0, кожна повна */
            LogJ_Arm_Boot(&k, 4, 1);
            for (uint32_t w = 0; w < 4u; w++) LogJ_Record(&k, T0 + (i + w) * CAD_S, (uint16_t)(i + w), 0);
            ASSERT_EQ(LogJ_Mount(&k, &OPS, NULL, PG_DWS, 4, CAD), 1);
            dump(&k);
            ASSERT_TRUE(has_run(i - 2u * per, i) && has_run(i, i + 4u));   /* між ними — сміття, що назвалось «наступною» */
        }
    }
}

/* Елемент, що просідає щоночі: старт за стартом рветься на першому ж записі, а вдень журнал пише. Порваних dw на
 * сторінці тоді більше, ніж записів, і вона однаково сторінка: зникнути не сміє жоден підтверджений вимір. */
TEST(test_torn_nights_cost_only_what_they_tore)
{
    static uint8_t sure[3000];
    static LogJ j;                                             /* static — переживають longjmp */
    static uint32_t i;
    static int night, k;
    mock_init();
    memset(sure, 0, sizeof sure);
    i = 0;
    for (night = 0; night <= 60; night++) {
        M.die_in = -1;
        LogJ_Mount(&j, &OPS, NULL, PG_DWS, MAX_PG, CAD);
        LogJ_Arm_Boot(&j, 4, 1);
        ASSERT_TRUE(i + 100u < sizeof sure);
        for (int n = night ? 10 : 40; n; n--, i++) { LogJ_Record(&j, T0 + i * CAD_S, (uint16_t)i, 0); sure[i] = 1; }
        for (k = night ? 14 : 40; k; k--, i += 2) {            /* перша ніч — довша за все, що сторінка встигла записати */
            LogJ_Mount(&j, &OPS, NULL, PG_DWS, MAX_PG, CAD);
            LogJ_Arm_Boot(&j, 4, 1);
            LogJ_Record(&j, T0 + i * CAD_S, (uint16_t)i, 0);
            M.die_in = 0; M.die_how = 2;
            if (!setjmp(DIE)) LogJ_Record(&j, T0 + (i + 1u) * CAD_S, (uint16_t)(i + 1u), 0);
        }
        if (night % 60) continue;
        LogJ_Mount(&j, &OPS, NULL, PG_DWS, MAX_PG, CAD);
        dump(&j);
        int q = 0;
        for (uint32_t n = 0; n < i; n++) {
            if (!sure[n]) continue;
            while (q < D.n && D.r[q] != n) q++;
            ASSERT_TRUE(q < D.n && D.t[q] == T0 + n * CAD_S);
        }
    }
}

/* Скид посеред програмування пари лишив DATA (нібл 0x1) недопрограмованим до ніблю заголовка
 * 0x3. Без CRC монтування взяло б його за якір (секунди — показ виміру) і писало б якір розриву,
 * а дамп датував би від нього все далі на сторінці; з CRC це «#X», а сітка тече далі. */
TEST(test_torn_dw_with_page_nibble_is_corrupt_not_an_anchor)
{
    mock_init();
    LogJ j; LogJ_Mount(&j, &OPS, NULL, PG_DWS, 4, CAD);
    LogJ_Anchor(&j, T0, 1, LOGJ_REASON_BOOT, 1);
    for (int i = 0; i < 4; i++) LogJ_Record(&j, T0 + (uint32_t)i * CAD_S, (uint16_t)i, 0);
    uint64_t torn = LogJ_Pack_Data(2, 4, 0, 5, 0) | (0x2ull << 60);
    ASSERT_EQ(LogJ_Type(torn), LOGJ_TYPE_PAGE);
    ASSERT_TRUE(!logj_page_ok(torn));
    M.mem[0][j.widx] = torn;
    LogJ k;
    ASSERT_EQ(LogJ_Mount(&k, &OPS, NULL, PG_DWS, 4, CAD), 1);
    ASSERT_EQ(k.widx, j.widx + 1);
    LogJ_Record(&k, T0 + 4u * CAD_S, 4, 0);                   /* та сама сітка, без якоря старту */
    LogJ_Record(&k, T0 + 5u * CAD_S, 5, 0);
    ASSERT_EQ(M.reprogram_errors, 0);
    dump(&k);
    ASSERT_EQ(D.corrupt, 1);
    ASSERT_EQ(D.anchors, 2);                                  /* заголовок + BOOT; розриву немає */
    ASSERT_EQ(D.n, 6);
    for (int q = 1; q < D.n; q++) ASSERT_EQ(D.t[q], D.t[q - 1] + CAD_S);
}

/* Стирання повернуло успіх, а dw лишився нестертим (знос у петлі скидів): заголовок на таку
 * сторінку не лягає — вона мертва, як за відмови стирання. */
TEST(test_erase_that_leaves_a_dirty_dw_is_a_dead_page)
{
    mock_init();
    LogJ j; LogJ_Mount(&j, &OPS, NULL, PG_DWS, 4, CAD);
    M.dirty_erase_page = 0;
    ASSERT_TRUE(LogJ_Anchor(&j, T0, 1, LOGJ_REASON_BOOT, 1)); /* брудна сторінка 0 — друга спроба */
    ASSERT_EQ(j.write_fail, 1);
    ASSERT_EQ(M.mem[0][0], UINT64_MAX);                       /* заголовок на брудну не ліг */
    ASSERT_TRUE(logj_page_ok(M.mem[1][0]));
    ASSERT_EQ(logj_page_seq(M.mem[1][0]), 1);                 /* мертва сторінка зсунула seq */
    LogJ_Record(&j, T0 + CAD_S, 9, 0);
    LogJ_Record(&j, T0 + 2 * CAD_S, 10, 0);
    ASSERT_EQ(M.reprogram_errors, 0);
    dump(&j);
    ASSERT_EQ(D.corrupt, 0); ASSERT_EQ(D.n, 2); ASSERT_EQ(D.r[1], 10);
}

/* Мертві всі сторінки, крім голови (0xFF — біля межі 8-бітного seq): без повернення розгортка
 * дійшла б до самої голови, і щойно стирання там спрацює, кільце стерло б найновішу повну
 * сторінку, а seq «голова + n» виніс би з вікна дампу неушкоджені сторінки. З поверненням голова
 * не стирається ніколи, журнал стоїть на паузі, а щойно стирання відновиться — відкривається
 * наступна за головою, і історія голови в дампі ціла. */
TEST(test_dead_erase_streak_never_erases_the_head)
{
    mock_init();
    LogJ j; LogJ_Mount(&j, &OPS, NULL, PG_DWS, 4, CAD);
    j.seq = 0xFEu;                                            /* перше відкриття — seq 0xFF */
    LogJ_Anchor(&j, T0, 1, LOGJ_REASON_BOOT, 1);
    uint32_t i = 0;
    for (; j.widx < PG_DWS; i++) LogJ_Record(&j, T0 + i * CAD_S, (uint16_t)i, 0);
    ASSERT_EQ(j.cur, 0); ASSERT_EQ(j.seq, 0xFF);
    int e0 = M.erases[0];
    M.fail_erase_mask = (1u << 1) | (1u << 2) | (1u << 3);   /* голова стирається, решта — ні */
    int holding = 0;
    for (int c = 0; c < 100; c++, i++) {
        LogJ_Record(&j, T0 + i * CAD_S, (uint16_t)i, 0);
        holding |= LogJ_Holding(&j);
        ASSERT_EQ(M.erases[0], e0);                           /* голову не стерто */
        ASSERT_TRUE((uint8_t)(j.seq - 0xFFu) <= 3u);          /* seq не відходить від голови далі n − 1 */
    }
    ASSERT_TRUE(holding);
    ASSERT_TRUE(j.write_fail >= 3u);
    for (int c = 0; c < 200 && !LogJ_Holding(&j); c++, i++) LogJ_Record(&j, T0 + i * CAD_S, (uint16_t)i, 0);
    ASSERT_TRUE(LogJ_Holding(&j));
    ASSERT_EQ(j.cur, 0); ASSERT_EQ(j.seq, 0xFF);              /* повернуто до голови */
    M.fail_erase_mask = 0;                                    /* стирання відновилось */
    for (int c = 0; c < 200 && !j.open; c++, i++) LogJ_Record(&j, T0 + i * CAD_S, (uint16_t)i, 0);
    ASSERT_TRUE(j.open);
    ASSERT_EQ(j.cur, 1); ASSERT_EQ(j.seq, 0x00);
    ASSERT_EQ(M.erases[0], e0);
    LogJ k;
    ASSERT_EQ(LogJ_Mount(&k, &OPS, NULL, PG_DWS, 4, CAD), 1);
    ASSERT_EQ(k.cur, 1); ASSERT_EQ(k.seq, 0x00);              /* найновіша — через межу 0xFF → 0x00 */
    dump(&k);
    ASSERT_EQ(D.r[0], 0);                                     /* історія голови в дампі ціла */
    ASSERT_TRUE(D.n >= (int)(PG_DWS - 2u) * 2);
}

/* Те саме, коли сторінки навколо голови стираються, а заголовка не беруть: кожна з них теж рахується мертвою, інакше серія
 * дійшла б до голови й стерла найновіше. */
TEST(test_dead_headers_all_around_never_erase_the_head)
{
    mock_init();
    M.dead[1] = M.dead[3] = 0; M.fail_erase_page = 2;
    LogJ j; LogJ_Mount(&j, &OPS, NULL, PG_DWS, 4, CAD);
    LogJ_Anchor(&j, T0, 1, LOGJ_REASON_BOOT, 1);
    uint32_t i = 0;
    for (; j.widx < PG_DWS; i++) LogJ_Record(&j, T0 + i * CAD_S, (uint16_t)i, 0);
    const uint32_t full = i;
    for (int c = 0; c < 100; c++, i++) LogJ_Record(&j, T0 + i * CAD_S, (uint16_t)i, 0);
    ASSERT_EQ(M.erases[0], 1);
    ASSERT_TRUE(LogJ_Holding(&j));
    LogJ_Mount(&j, &OPS, NULL, PG_DWS, 4, CAD);
    dump(&j);
    ASSERT_TRUE(has_run(0, full));
}

/* Серія мертвих стирань скидається вдалим відкриттям: інакше дві короткі серії в різні дні
 * склались би в «мертві всі, крім голови», і журнал став би на паузу при живій наступній сторінці. */
TEST(test_dead_run_resets_after_a_successful_open)
{
    mock_init();
    LogJ j; LogJ_Mount(&j, &OPS, NULL, PG_DWS, 4, CAD);
    LogJ_Anchor(&j, T0, 1, LOGJ_REASON_BOOT, 1);
    uint32_t i = 0;
    for (; j.widx < PG_DWS; i++) LogJ_Record(&j, T0 + i * CAD_S, (uint16_t)i, 0);
    M.fail_erase_mask = (1u << 1) | (1u << 2);               /* перша серія: дві мертві */
    for (int c = 0; c < 10 && !(j.open && j.cur == 3); c++, i++) LogJ_Record(&j, T0 + i * CAD_S, (uint16_t)i, 0);
    ASSERT_TRUE(j.open); ASSERT_EQ(j.cur, 3); ASSERT_EQ(j.seq, 3);
    M.fail_erase_mask = 0;
    for (; j.widx < PG_DWS; i++) LogJ_Record(&j, T0 + i * CAD_S, (uint16_t)i, 0);
    M.fail_erase_mask = 1u << 0;                              /* друга серія: одна мертва */
    uint32_t c0 = i;
    do { LogJ_Record(&j, T0 + i * CAD_S, (uint16_t)i, 0); i++; } while (!(j.open && j.cur != 3) && i < c0 + 6u);
    ASSERT_TRUE(j.open);
    ASSERT_EQ(j.cur, 1);
    ASSERT_TRUE(!LogJ_Holding(&j));
}

/* Провал заголовка посеред серії не скидає її: курсор і seq вертаються на попередню мертву
 * сторінку разом із лічильником, тож повернення й далі знаходить саму голову. Якби провал
 * заголовка обнуляв серію, розгортка дорахувала б лише дві мертві з трьох і стерла б голову. */
TEST(test_header_failure_mid_streak_still_rewinds_to_the_head)
{
    mock_init();
    LogJ j; LogJ_Mount(&j, &OPS, NULL, PG_DWS, 4, CAD);
    LogJ_Anchor(&j, T0, 1, LOGJ_REASON_BOOT, 1);
    uint32_t i = 0;
    for (; j.widx < PG_DWS; i++) LogJ_Record(&j, T0 + i * CAD_S, (uint16_t)i, 0);
    int e0 = M.erases[0];
    M.fail_erase_mask = 1u << 1;                              /* сторінка 1 мертва */
    M.fail_program_at = M.programs; M.fail_program_n = NOTHING_TAKES;   /* сторінку 2 відкрити нічим */
    for (int c = 0; c < 6 && !LogJ_Holding(&j); c++, i++) LogJ_Record(&j, T0 + i * CAD_S, (uint16_t)i, 0);
    ASSERT_TRUE(LogJ_Holding(&j));
    ASSERT_EQ(j.cur, 1);                                      /* повернуто на мертву, не на голову */
    M.fail_program_at = -1;
    M.fail_erase_mask = (1u << 1) | (1u << 2) | (1u << 3);
    int rewound = 0;
    for (int c = 0; c < 300 && !rewound; c++, i++) {
        LogJ_Record(&j, T0 + i * CAD_S, (uint16_t)i, 0);
        ASSERT_EQ(M.erases[0], e0);                           /* голову не стерто */
        rewound = (j.cur == 0 && LogJ_Holding(&j));
    }
    ASSERT_TRUE(rewound);
    ASSERT_EQ(j.seq, 0);
}

/* Порожній журнал, мертві всі сторінки: голови немає, і повернення стає на сторінку n − 1 із
 * seq 255; щойно стирання відновиться, перше відкриття — сторінка 0, seq 0. */
TEST(test_empty_journal_streak_rewinds_and_opens_page_0)
{
    mock_init();
    LogJ j; ASSERT_EQ(LogJ_Mount(&j, &OPS, NULL, PG_DWS, 4, CAD), 0);
    M.fail_erase_mask = 0xFu;
    ASSERT_TRUE(!LogJ_Anchor(&j, T0, 1, LOGJ_REASON_BOOT, 1));
    uint32_t i = 1;
    for (int c = 0; c < 200 && !LogJ_Holding(&j); c++, i++) LogJ_Record(&j, T0 + i * CAD_S, (uint16_t)i, 0);
    ASSERT_TRUE(LogJ_Holding(&j));
    ASSERT_EQ(j.cur, 3); ASSERT_EQ(j.seq, 255);
    M.fail_erase_mask = 0;
    for (int c = 0; c < 200 && !j.open; c++, i++) LogJ_Record(&j, T0 + i * CAD_S, (uint16_t)i, 0);
    ASSERT_TRUE(j.open);
    ASSERT_EQ(j.cur, 0); ASSERT_EQ(j.seq, 0);
    ASSERT_TRUE(logj_page_ok(M.mem[0][0]));
    ASSERT_EQ(M.reprogram_errors, 0);
}

TEST(test_mount_with_full_open_page_rotates_cleanly)
{
    mock_init();
    LogJ j; LogJ_Mount(&j, &OPS, NULL, PG_DWS, 4, CAD);
    LogJ_Anchor(&j, T0, 1, LOGJ_REASON_BOOT, 1);
    int n = (int)(PG_DWS - 2u) * 2;
    for (int i = 0; i < n; i++) LogJ_Record(&j, T0 + (uint32_t)i * CAD_S, (uint16_t)i, 0);
    LogJ k; LogJ_Mount(&k, &OPS, NULL, PG_DWS, 4, CAD);
    ASSERT_EQ(k.widx, PG_DWS);
    ASSERT_TRUE(LogJ_Anchor(&k, T0 + (uint32_t)n * CAD_S, 1, LOGJ_REASON_BOOT, 1));
    ASSERT_EQ(k.cur, 1);
    ASSERT_EQ(M.reprogram_errors, 0);
}

TEST(test_slots_use_anchor_cadence_not_config)
{
    mock_init();
    LogJ j; LogJ_Mount(&j, &OPS, NULL, PG_DWS, 4, 30);
    LogJ_Anchor(&j, T0, 1, LOGJ_REASON_BOOT, 1);
    for (int i = 0; i < 4; i++) LogJ_Record(&j, T0 + (uint32_t)i * 1800u, (uint16_t)i, 0);
    LogJ k; LogJ_Mount(&k, &OPS, NULL, PG_DWS, 4, 15);       /* прошивка з іншим каденсом */
    LogJ_Record(&k, T0 + 4u * 1800u, 4, 0);                   /* без якоря — сітка старого */
    LogJ_Record(&k, T0 + 5u * 1800u, 5, 0);
    uint32_t t = T0 + 6u * 1800u;
    LogJ_Anchor(&k, t, 1, LOGJ_REASON_BOOT, 1);
    LogJ_Record(&k, t, 6, 0);
    LogJ_Record(&k, t + 900u, 7, 0);
    dump(&k);
    ASSERT_EQ(D.n, 8);
    for (int q = 1; q < 6; q++) ASSERT_EQ(D.t[q], D.t[q - 1] + 1800u);
    ASSERT_EQ(D.t[7], D.t[6] + 900u);
}

TEST(test_corrupt_zero_cadence_anchor_does_not_divide)
{
    mock_init();
    M.mem[0][0] = LogJ_Pack_Page(1, 0, 0, T0);
    M.mem[0][1] = LogJ_Pack_Data(1, 1, 0, 2, 0);
    LogJ j;
    ASSERT_EQ(LogJ_Mount(&j, &OPS, NULL, PG_DWS, 4, CAD), 1);
    ASSERT_TRUE(LogJ_Record(&j, T0 + CAD_S, 9, 0));
    ASSERT_TRUE(LogJ_Record(&j, T0 + 2 * CAD_S, 10, 0));
    dump(&j);
    ASSERT_EQ(D.corrupt, 1);                                  /* DATA під якорем без каденсу — видно */
    ASSERT_EQ(D.n, 2);
}

TEST(test_invalid_config_is_refused)
{
    LogJ j;
    ASSERT_EQ(LogJ_Mount(&j, &OPS, NULL, PG_DWS, LOGJ_PAGES_MAX + 1u, CAD), -1); /* 8-бітний seq */
    ASSERT_EQ(LogJ_Mount(&j, &OPS, NULL, PG_DWS, 4, 0), -1);
    ASSERT_EQ(LogJ_Record(&j, T0, 1, 0), 0);
    ASSERT_EQ(LogJ_Anchor(&j, T0, 1, LOGJ_REASON_BOOT, 1), 0);
    dump(&j); ASSERT_EQ(D.n + D.anchors, 0);
    ASSERT_EQ(LogJ_Mount(&j, &OPS, NULL, PG_DWS, 1, CAD), -1);
    ASSERT_EQ(LogJ_Mount(&j, NULL, NULL, PG_DWS, 4, CAD), -1);
}

TEST(test_period_drift_reanchors_and_bounds_label_error)
{
    mock_init();
    LogJ j; LogJ_Mount(&j, &OPS, NULL, PG_DWS, 8, CAD);      /* 8 сторінок — без оберту кільця */
    LogJ_Anchor(&j, T0, 1, LOGJ_REASON_BOOT, 1);
    const int n = 2000; const uint32_t per = CAD_S + 3u;      /* WUT переармовують після роботи */
    for (int i = 0; i < n; i++) LogJ_Record(&j, T0 + (uint32_t)i * per, (uint16_t)i, 0);
    dump(&j);
    ASSERT_TRUE(D.n >= n - 1);                                /* останній може чекати в RAM */
    ASSERT_EQ(D.r[0], 0);
    ASSERT_TRUE(D.anchors > 3);                               /* розходження стало явним якорем */
    for (int q = 0; q < D.n; q++) {
        uint32_t truth = T0 + (uint32_t)D.r[q] * per;
        uint32_t err = D.t[q] > truth ? D.t[q] - truth : truth - D.t[q];
        ASSERT_TRUE(err <= CAD_S / 4u);
    }
    for (int q = 1; q < D.n; q++) ASSERT_EQ(D.r[q], D.r[q - 1] + 1);  /* жодного виміру не загублено */
}

/* Ретрай стирання маскує «сторінку без заголовка»: вада живе лише тоді, коли відмова
 * заголовка припадає на ОСТАННЮ спробу. Тут перша сторінка не стирається, а на другій
 * падає програмування заголовка — дані після цього мусять лягти на сторінку з якорем. */
TEST(test_header_failure_on_last_attempt_leaves_page_closed)
{
    mock_init();
    LogJ j; LogJ_Mount(&j, &OPS, NULL, PG_DWS, 4, CAD);
    LogJ_Anchor(&j, T0, 1, LOGJ_REASON_BOOT, 1);
    int n = (int)(PG_DWS - 2u) * 2;
    for (int i = 0; i < n + 1; i++) LogJ_Record(&j, T0 + (uint32_t)i * CAD_S, (uint16_t)i, 0);
    M.fail_erase_page = 1;
    M.fail_program_at = M.programs; M.fail_program_n = NOTHING_TAKES;   /* і сторінку 2 відкрити нічим */
    ASSERT_EQ(LogJ_Record(&j, T0 + (uint32_t)(n + 1) * CAD_S, (uint16_t)(n + 1), 0), 0);
    ASSERT_EQ(j.open, 0);
    M.fail_erase_page = -1;
    for (int i = n + 2; i < n + 6; i++) LogJ_Record(&j, T0 + (uint32_t)i * CAD_S, (uint16_t)i, 0);
    dump(&j);
    ASSERT_EQ(D.n, n + 2);                                    /* пара n, n+1 і вимір паузи — втрачено */
    ASSERT_EQ(D.r[n], n + 3); ASSERT_EQ(D.r[n + 1], n + 4);   /* решта — на сторінці з якорем */
    ASSERT_EQ(D.t[n + 1], T0 + (uint32_t)(n + 4) * CAD_S);
}

/* Присуд П3: 180 діб × 48 вимірів на 18 сторінках — без жодної втрати й з точним часом. */
TEST(test_pilot_season_180_days_on_18_pages)
{
    _Static_assert(LOGJ_GUARANTEED_MEAS(18u, 256u) >= 180u * 48u, "18 сторінок не тримають 180 діб");
    _Static_assert(LOGJ_GUARANTEED_MEAS(17u, 256u) <  180u * 48u, "межа: 17 сторінок уже замало");
    mock_init();
    LogJ j; LogJ_Mount(&j, &OPS, NULL, PG_DWS, 18, CAD);
    LogJ_Anchor(&j, T0, 1, LOGJ_REASON_BOOT, 1);
    const int n = 180 * 48;
    for (int i = 0; i < n; i++)
        LogJ_Record(&j, T0 + (uint32_t)i * CAD_S + (uint32_t)(i % 5), (uint16_t)(i & 0x7FFF), (int8_t)(i % 100 - 50));
    dump(&j);
    ASSERT_EQ(D.n, n);                                        /* n парне — остання пара закрита */
    for (int i = 0; i < n; i++) {
        ASSERT_EQ(D.t[i], T0 + (uint32_t)i * CAD_S);
        ASSERT_EQ(D.r[i], i & 0x7FFF);
        ASSERT_EQ(D.c[i], i % 100 - 50);
    }
    int max_erase = 0;
    for (unsigned p = 0; p < 18; p++) if (M.erases[p] > max_erase) max_erase = M.erases[p];
    ASSERT_EQ(max_erase, 1);                                  /* сезон — одне стирання на сторінку */
    ASSERT_EQ(M.reprogram_errors, 0);
}

/* ── якір BOOT: заряджають на старті, пишуть із першою парою старту ── */
/* Коди скиду — reset_cause.h: 1 power-on · 2 NRST · 3 software · 4 IWDG · 6 HardFault. */

static int erases_total(void)
{
    int n = 0;
    for (unsigned p = 0; p < MAX_PG; p++) n += M.erases[p];
    return n;
}

/* Теги якорів відновлення в порядку дампу (тег = (причина<<8) | код скиду). */
static int resume_tags(const LogJ *j, uint16_t *tags, uint8_t *tv, int cap)
{
    LogJIter it; LogJRec r; int n = 0;
    LogJ_Iter_Begin(&it, j);
    while (LogJ_Iter_Next(&it, &r))
        if (r.kind == LOGJ_REC_ANCHOR && r.type == LOGJ_TYPE_RESUME && n < cap) {
            tags[n] = r.tag; tv[n] = r.time_valid; n++;
        }
    return n;
}

TEST(test_reset_loop_without_a_write_never_touches_flash)
{
    mock_init();
    LogJ j; LogJ_Mount(&j, &OPS, NULL, PG_DWS, 4, CAD);
    LogJ_Arm_Boot(&j, 1, 1);
    for (int i = 0; i < 3; i++) LogJ_Record(&j, T0 + (uint32_t)i * CAD_S, (uint16_t)i, 0);
    int programs = M.programs, erases = erases_total();
    for (int boot = 0; boot < 10000; boot++) {            /* скид за скидом — до першого запису */
        LogJ k;
        ASSERT_EQ(LogJ_Mount(&k, &OPS, NULL, PG_DWS, 4, CAD), 1);
        LogJ_Arm_Boot(&k, 3, 1);
    }
    ASSERT_EQ(M.programs, programs);
    ASSERT_EQ(erases_total(), erases);
}

TEST(test_boot_anchor_lands_before_first_measurement_with_reset_code)
{
    mock_init();
    LogJ j; ASSERT_EQ(LogJ_Mount(&j, &OPS, NULL, PG_DWS, 4, CAD), 0);
    LogJ_Arm_Boot(&j, 6, 1);
    ASSERT_EQ(M.programs, 0);                             /* зарядити ≠ записати */
    LogJ_Record(&j, T0, 10, 2);
    LogJ_Record(&j, T0 + CAD_S, 11, 3);
    char all[256] = "", b[LOGJ_FORMAT_CAP];
    LogJIter it; LogJRec r;
    LogJ_Iter_Begin(&it, &j);
    while (LogJ_Iter_Next(&it, &r)) { LogJ_Format(b, sizeof b, &r); strcat(all, b); }
    ASSERT_STR(all, "#P,0,1764000000,1,30\n#R,0,6,1764000000,1,30\n"
                    "1764000000,1,10,1.0\n1764001800,1,11,1.5\n");
}

TEST(test_boot_anchor_after_reset_carries_its_code_mid_page)
{
    mock_init();
    LogJ j; LogJ_Mount(&j, &OPS, NULL, PG_DWS, 4, CAD);
    LogJ_Arm_Boot(&j, 1, 1);
    for (int i = 0; i < 4; i++) LogJ_Record(&j, T0 + (uint32_t)i * CAD_S, (uint16_t)i, 0);
    LogJ k; ASSERT_EQ(LogJ_Mount(&k, &OPS, NULL, PG_DWS, 4, CAD), 1);
    LogJ_Arm_Boot(&k, 4, 1);
    uint32_t t = T0 + 10u * CAD_S;
    LogJ_Record(&k, t, 100, 0);
    LogJ_Record(&k, t + CAD_S, 101, 0);
    uint16_t tags[8]; uint8_t tv[8];
    ASSERT_EQ(resume_tags(&k, tags, tv, 8), 2);
    ASSERT_EQ(tags[0], (LOGJ_REASON_BOOT << 8) | 1);
    ASSERT_EQ(tags[1], (LOGJ_REASON_BOOT << 8) | 4);
    dump(&k);
    ASSERT_EQ(D.n, 4 + 2);
    ASSERT_EQ(D.t[4], t); ASSERT_EQ(D.r[5], 101);
    ASSERT_EQ(M.reprogram_errors, 0);
}

TEST(test_anchor_puts_armed_boot_first_and_keeps_the_newer_validity)
{
    mock_init();
    LogJ j; LogJ_Mount(&j, &OPS, NULL, PG_DWS, 4, CAD);
    LogJ_Arm_Boot(&j, 2, 0);                              /* NRST, годинник ще не виставлено */
    ASSERT_TRUE(LogJ_Anchor(&j, T0, 1, LOGJ_REASON_TIME_SET, 0));
    LogJ_Record(&j, T0 + CAD_S, 5, 0);
    LogJ_Record(&j, T0 + 2u * CAD_S, 6, 0);
    uint16_t tags[8]; uint8_t tv[8];
    ASSERT_EQ(resume_tags(&j, tags, tv, 8), 2);
    ASSERT_EQ(tags[0], (LOGJ_REASON_BOOT << 8) | 2);     ASSERT_EQ(tv[0], 0);
    ASSERT_EQ(tags[1], LOGJ_REASON_TIME_SET << 8);         ASSERT_EQ(tv[1], 1);
    LogJIter it; LogJRec r; int meas = 0, valid = 0;
    LogJ_Iter_Begin(&it, &j);
    while (LogJ_Iter_Next(&it, &r))
        if (r.kind == LOGJ_REC_MEAS) { meas++; valid += r.time_valid; }
    ASSERT_EQ(meas, 2); ASSERT_EQ(valid, 2);
}

/* Петля скидів, коротша за каденс: кожен старт доходить до виміру й гине. Flash не торкається. */
TEST(test_reset_loop_with_one_measurement_per_boot_never_touches_flash)
{
    mock_init();
    LogJ j; LogJ_Mount(&j, &OPS, NULL, PG_DWS, 4, CAD);
    LogJ_Arm_Boot(&j, 1, 0);
    for (int i = 0; i < 6; i++) LogJ_Record(&j, T0 + (uint32_t)i * CAD_S, (uint16_t)i, 0);
    const int before = M.programs;
    uint32_t t = T0 + 6u * CAD_S;
    for (int k = 0; k < 20000; k++, t += 38u) {           /* ≈ 9 діб мертвого WUT під псом */
        ASSERT_EQ(LogJ_Mount(&j, &OPS, NULL, PG_DWS, 4, CAD), 1);
        LogJ_Arm_Boot(&j, 4, 0);
        ASSERT_EQ(LogJ_Record(&j, t, 9, 0), 1);
    }
    ASSERT_EQ(M.programs, before);
    LogJ_Record(&j, t - 38u + CAD_S, 77, 0);              /* петля скінчилась: пара лягає з якорем */
    dump(&j);
    ASSERT_EQ(D.n, 6 + 2);
    ASSERT_EQ(D.t[6], t - 38u); ASSERT_EQ(D.r[7], 77);
    uint16_t tags[8]; uint8_t tv[8];
    ASSERT_EQ(resume_tags(&j, tags, tv, 8), 2);
    ASSERT_EQ(tags[1], (LOGJ_REASON_BOOT << 8) | 4);
}

/* Друга половина не на сітці першої: якір BOOT — секундою A, A — закритою парою, далі розрив. */
TEST(test_boot_anchor_held_with_a_half_survives_an_off_grid_second)
{
    mock_init();
    LogJ j; LogJ_Mount(&j, &OPS, NULL, PG_DWS, 4, CAD);
    LogJ_Arm_Boot(&j, 2, 0);
    LogJ_Record(&j, T0, 10, 0);
    LogJ_Record(&j, T0 - 5000u, 11, 0);                   /* календар відступив */
    LogJ_Record(&j, T0 - 5000u + CAD_S, 12, 0);
    uint16_t tags[8]; uint8_t tv[8];
    ASSERT_EQ(resume_tags(&j, tags, tv, 8), 2);
    ASSERT_EQ(tags[0], (LOGJ_REASON_BOOT << 8) | 2);
    ASSERT_EQ(tags[1] >> 8, LOGJ_REASON_GAP);
    dump(&j);
    ASSERT_EQ(D.n, 3);
    ASSERT_EQ(D.t[0], T0); ASSERT_EQ(D.t[1], T0 - 5000u); ASSERT_EQ(D.r[2], 12);
    ASSERT_EQ(M.reprogram_errors, 0);
}

TEST(test_boot_anchor_gets_one_attempt_and_never_lands_late)
{
    mock_init();
    LogJ j; LogJ_Mount(&j, &OPS, NULL, PG_DWS, 4, CAD);
    LogJ_Arm_Boot(&j, 3, 0);
    M.fail_program_at = 0; M.fail_program_n = NOTHING_TAKES;   /* сторінки 0 відкрити нічим → пауза */
    ASSERT_EQ(LogJ_Record(&j, T0, 0, 0), 1);              /* половина A чекає разом із якорем */
    ASSERT_EQ(j.boot_pend, 1);
    ASSERT_EQ(M.erases[0], 0);
    ASSERT_EQ(LogJ_Record(&j, T0 + CAD_S, 1, 0), 0);
    ASSERT_EQ(j.boot_pend, 0);
    ASSERT_EQ(M.erases[0], 2);
    ASSERT_EQ(LogJ_Record(&j, T0 + 2u * CAD_S, 2, 0), 0); /* пауза тримає: тієї ж сторінки не стирає */
    ASSERT_EQ(M.erases[0], 2);
    for (int i = 3; i < 7; i++) LogJ_Record(&j, T0 + (uint32_t)i * CAD_S, (uint16_t)i, 0);
    uint16_t tags[8]; uint8_t tv[8];
    int n = resume_tags(&j, tags, tv, 8);
    ASSERT_TRUE(n >= 1);
    for (int i = 0; i < n; i++) ASSERT_TRUE((tags[i] >> 8) != LOGJ_REASON_BOOT);
    dump(&j);
    ASSERT_EQ(D.n, 4);                                    /* (3,4) · (5,6); 0, 1 — з якорем, 2 — у паузі */
    ASSERT_EQ(D.r[0], 3);
}

TEST(test_unmounted_journal_ignores_boot_arming)
{
    mock_init();
    LogJ j; ASSERT_EQ(LogJ_Mount(&j, &OPS, NULL, PG_DWS, 1, CAD), -1);
    LogJ_Arm_Boot(&j, 1, 1);
    ASSERT_EQ(j.boot_pend, 0);
    ASSERT_EQ(LogJ_Settle_Boot(&j, T0), 0);
    ASSERT_EQ(M.programs, 0);
}

/* ── консоль: шов LogCOps на моці годинника й виводу ───────────────── */
#define CLK_2000 946684800u   /* календар RTC після втрати живлення — 2000-01-01 */

static uint32_t CLK;
static int      CLK_FOLLOWS_SET;
static uint32_t CLK_SET_OFFSET;
static char     OUT[16384];
static size_t   OUTN;
static uint32_t c_now(void *io) { (void)io; return CLK; }
static void     c_set(void *io, uint32_t t) { (void)io; if (CLK_FOLLOWS_SET) CLK = t + CLK_SET_OFFSET; }
static void     c_emit(void *io, const char *s, size_t n)
{
    (void)io;
    if (OUTN + n < sizeof OUT) { memcpy(OUT + OUTN, s, n); OUTN += n; OUT[OUTN] = '\0'; }
}
static const LogCOps COPS = { c_now, c_set, c_emit, NULL };

static void console_init(uint32_t clk, int follows, uint32_t offset)
{
    CLK = clk; CLK_FOLLOWS_SET = follows; CLK_SET_OFFSET = offset; OUTN = 0; OUT[0] = '\0';
}
/* Згодувати байти; повертає, скільки разів консоль попросила закрити вікно. */
static int feed(LogJ *j, const char *s)
{
    LogCLine l = {0}; int quits = 0;
    for (; *s; s++)
        if (LogC_Feed(&l, *s)) quits += (LogC_Exec(j, &COPS, NULL, &l) == LOGC_QUIT);
    return quits;
}

TEST(test_console_crlf_and_blank_lines_frame_one_command)
{
    mock_init();
    LogJ j; LogJ_Mount(&j, &OPS, NULL, PG_DWS, 4, CAD);
    console_init(T0, 1, 0);
    ASSERT_EQ(feed(&j, "S\r\n\r\n\nq\n"), 1);
    ASSERT_STR(OUT, "#S,1764000000,1,1,0,255,0,0,0,0\nOK,Q\n");
}

TEST(test_console_status_ends_with_the_clock_source)
{
    mock_init();
    LogJ j; LogJ_Mount(&j, &OPS, NULL, PG_DWS, 4, CAD);
    console_init(T0, 1, 0);
    for (CLK_SOURCE = SILKEN_RTC_LSI; CLK_SOURCE <= SILKEN_RTC_LSE_DEAD; CLK_SOURCE++) feed(&j, "S\n");
    CLK_SOURCE = SILKEN_RTC_LSI;
    ASSERT_STR(OUT, "#S,1764000000,1,1,0,255,0,0,0,0\n#S,1764000000,1,1,0,255,0,0,0,1\n#S,1764000000,1,1,0,255,0,0,0,2\n");
}

TEST(test_console_time_set_writes_boot_then_time_anchor)
{
    mock_init();
    LogJ j; LogJ_Mount(&j, &OPS, NULL, PG_DWS, 4, CAD);
    console_init(CLK_2000 + 77u, 1, 0);
    LogJ_Arm_Boot(&j, 1, 0);
    feed(&j, "T1764000000\n");
    ASSERT_STR(OUT, "OK,T,1764000000,1\n");
    console_init(CLK, 1, 0);
    feed(&j, "D\n");
    ASSERT_STR(OUT, "#S,1764000000,1,1,1,0,3,0,0,0\n"
                    "#P,0,946684877,0,30\n#R,0,1,946684877,0,30\n#R,1,0,1764000000,1,30\n#E,3\n");
}

TEST(test_console_time_set_is_judged_by_the_reread)
{
    mock_init();
    LogJ j; LogJ_Mount(&j, &OPS, NULL, PG_DWS, 4, CAD);
    console_init(CLK_2000, 0, 0);                         /* запис календаря не ліг */
    feed(&j, "T1764000000\n");
    ASSERT_STR(OUT, "ERR,T,946684800\n");
    console_init(CLK_2000, 1, LOGC_SET_SLACK_S + 1u);     /* перечитування втекло вперед */
    feed(&j, "T1764000000\n");
    ASSERT_STR(OUT, "ERR,T,1764000003\n");
    ASSERT_EQ(M.programs, 0);                             /* нічого не заряджено — нічого не записано */
    console_init(CLK_2000, 1, LOGC_SET_SLACK_S);          /* межа допуску — ще правда */
    feed(&j, "T1764000000\n");
    ASSERT_STR(OUT, "OK,T,1764000002,1\n");
}

TEST(test_console_malformed_lines_answer_question_mark_and_write_nothing)
{
    mock_init();
    LogJ j; LogJ_Mount(&j, &OPS, NULL, PG_DWS, 4, CAD);
    console_init(T0, 1, 0);
    LogJ_Arm_Boot(&j, 1, 1);
    feed(&j, "T\nT17640x0000\nT99999999999\nT4294967296\nT1599999999\nT4102444800\n"
             "DD\nX\nT 1764000000\n0123456789012345678\n");
    ASSERT_STR(OUT, "?\n?\n?\n?\n?\n?\n?\n?\n?\n?\n");
    ASSERT_EQ(M.programs, 0);
    ASSERT_EQ(j.boot_pend, 1);                            /* жоден рядок не писав — якір чекає */
}

TEST(test_console_dump_is_status_then_every_record_then_count)
{
    mock_init();
    LogJ j; LogJ_Mount(&j, &OPS, NULL, PG_DWS, 4, CAD);
    LogJ_Arm_Boot(&j, 1, 1);
    for (int i = 0; i < 5; i++) LogJ_Record(&j, T0 + (uint32_t)i * CAD_S, (uint16_t)(100 + i), 0);
    char want[1024] = "#S,1764009000,1,1,1,0,4,0,0,0\n", b[LOGJ_FORMAT_CAP];
    LogJIter it; LogJRec r; int rows = 0;
    LogJ_Iter_Begin(&it, &j);
    while (LogJ_Iter_Next(&it, &r)) { LogJ_Format(b, sizeof b, &r); strcat(want, b); rows++; }
    ASSERT_EQ(rows, 6);                                   /* #P · #R · (0,1) · (2,3); вимір 4 у RAM */
    strcat(want, "#E,6\n");
    console_init(T0 + 5u * CAD_S, 1, 0);
    feed(&j, "d\n");
    ASSERT_STR(OUT, want);
}

TEST(test_console_status_reports_the_pause_after_a_program_failure)
{
    mock_init();
    LogJ j; LogJ_Mount(&j, &OPS, NULL, PG_DWS, 4, CAD);
    M.fail_program_at = 0; M.fail_program_n = NOTHING_TAKES;
    LogJ_Arm_Boot(&j, 1, 1);
    LogJ_Record(&j, T0 - CAD_S, 1, 0);                      /* половина A — у RAM, разом із якорем */
    LogJ_Record(&j, T0, 1, 0);
    ASSERT_TRUE(LogJ_Holding(&j));
    console_init(T0, 1, 0);
    feed(&j, "S\n");
    ASSERT_STR(OUT, "#S,1764000000,1,1,0,255,0,3,1,0\n");
}

TEST(test_console_on_unmounted_journal_still_sets_the_clock)
{
    mock_init();
    LogJ j; ASSERT_EQ(LogJ_Mount(&j, &OPS, NULL, PG_DWS, 1, CAD), -1);
    console_init(CLK_2000, 1, 0);
    feed(&j, "T1764000000\nD\n");
    ASSERT_STR(OUT, "OK,T,1764000000,0\n#S,1764000000,1,0,0,0,0,0,0,0\n#E,0\n");
    ASSERT_EQ(M.programs, 0);
}

TEST(test_console_without_calendar_right_refuses_time_and_writes_nothing)
{
    /* Образ mini: set_time = NULL — календар Солдата є базою delta_t (SEC.42). */
    static const LogCOps RO = { c_now, NULL, c_emit, NULL };
    mock_init();
    LogJ j; LogJ_Mount(&j, &OPS, NULL, PG_DWS, 4, CAD);
    LogJ_Arm_Boot(&j, 2, 0);
    console_init(CLK_2000 + 5u, 1, 0);
    LogCLine l = {0};
    for (const char *p = "T1764000000\n"; *p; p++) if (LogC_Feed(&l, *p)) LogC_Exec(&j, &RO, NULL, &l);
    ASSERT_STR(OUT, "ERR,T,946684805\n");
    ASSERT_EQ(CLK, CLK_2000 + 5u);
    ASSERT_EQ(M.programs, 0);
    ASSERT_EQ(j.boot_pend, 1);                            /* відмова — не запис: якір чекає далі */
}

/* M — вимір датчика для стенда (шов measure). */
static LogCMeas MEAS;
static void c_meas(void *io, LogCMeas *m) { (void)io; *m = MEAS; }
static const LogCOps MOPS = { c_now, NULL, c_emit, c_meas };
static void feed_ops(LogJ *j, const LogCOps *ops, const char *s)
{
    LogCLine l = {0};
    for (; *s; s++) if (LogC_Feed(&l, *s)) LogC_Exec(j, ops, NULL, &l);
}

TEST(test_console_measure_prints_one_line_and_never_touches_the_journal)
{
    mock_init();
    LogJ j; LogJ_Mount(&j, &OPS, NULL, PG_DWS, 4, CAD);
    LogJ_Arm_Boot(&j, 1, 0);
    console_init(CLK_2000 + 9u, 1, 0);
    MEAS = (LogCMeas){ 19656, 0, 1024000u, 307200u, -1825, 3990u, 4009u, 1196u, 1204u };
    feed_ops(&j, &MOPS, "M\nm\n");
    ASSERT_STR(OUT, "#M,946684809,19656,0,1024000,307200,-1825,3990,4009,1196,1204\n"
                    "#M,946684809,19656,0,1024000,307200,-1825,3990,4009,1196,1204\n");
    ASSERT_EQ(M.programs, 0);
    ASSERT_EQ(M.erases[0] + M.erases[1] + M.erases[2] + M.erases[3], 0);
    ASSERT_EQ(j.boot_pend, 1);                            /* вимір для стенда — не запис ряду */
}

TEST(test_console_measure_failure_prints_NA_and_the_code)
{
    mock_init();
    LogJ j; LogJ_Mount(&j, &OPS, NULL, PG_DWS, 4, CAD);
    console_init(T0, 1, 0);
    MEAS = (LogCMeas){ LOGJ_READING_NONE, -2, 512000u, 0u, LOGC_T_NONE, 2000u, 2000u, 0u, 0u };
    feed_ops(&j, &MOPS, "M\n");
    ASSERT_STR(OUT, "#M,1764000000,NA,-2,512000,0,NA,2000,2000,0,0\n");
    console_init(T0, 1, 0);                               /* крайні значення всіх полів — у буфер */
    MEAS = (LogCMeas){ 65520, INT16_MIN, UINT32_MAX, UINT32_MAX, INT32_MIN + 1, UINT16_MAX, UINT16_MAX, UINT16_MAX, UINT16_MAX };
    feed_ops(&j, &MOPS, "M\n");
    ASSERT_STR(OUT, "#M,1764000000,65520,-32768,4294967295,4294967295,-2147483647,65535,65535,65535,65535\n");
    ASSERT_EQ(strlen(OUT), 85u);                          /* найдовший можливий рядок … */
    ASSERT_TRUE(strlen(OUT) <= LOGC_M_CAP);               /* … вміщається в буфер консолі */
}

TEST(test_console_without_sensor_refuses_measure)
{
    mock_init();
    LogJ j; LogJ_Mount(&j, &OPS, NULL, PG_DWS, 4, CAD);
    console_init(T0, 1, 0);
    feed(&j, "M\nMM\nM1\n");
    ASSERT_STR(OUT, "ERR,M\n?\n?\n");
    ASSERT_EQ(M.programs, 0);
}

/* ── розклад власного циклу (logger_cycle.h): тік WUT → вимір за сіткою каденсу ── */
#define TICK  LOGCY_TICK_MAX_S
_Static_assert(CAD_S % LOGCY_TICK_MAX_S == 0u, "тік має ділити каденс — інакше вимір запізнюється змінно");

TEST(test_cycle_measures_on_entry_then_on_every_cadence_mark)
{
    LogCy c; LogCy_Init(&c, CAD_S);
    int due = 0;
    for (uint32_t t = T0; t < T0 + 86400u; t += TICK)
        if (LogCy_Due(&c, t)) { ASSERT_EQ((t - T0) % CAD_S, 0); due++; }
    ASSERT_EQ(due, 48);
}

TEST(test_cycle_lost_ticks_keep_the_count_and_lateness_under_the_gap)
{
    LogCy c; LogCy_Init(&c, CAD_S);
    int due = 0, k = 0;
    for (uint32_t t = T0; t < T0 + 86400u; t += TICK, k++) {
        if (k % 7 == 3 || k % 7 == 4) continue;               /* два тіки поспіль загублено */
        if (LogCy_Due(&c, t)) { ASSERT_TRUE((t - T0) % CAD_S < 3u * TICK); due++; }
    }
    ASSERT_EQ(due, 48);
}

TEST(test_cycle_long_gap_measures_once_then_returns_to_the_old_grid)
{
    LogCy c; LogCy_Init(&c, CAD_S);
    ASSERT_EQ(LogCy_Due(&c, T0), 1);
    ASSERT_EQ(LogCy_Due(&c, T0 + 10000u), 1);               /* тіки губились ≈ 2.8 год */
    ASSERT_EQ(LogCy_Due(&c, T0 + 10025u), 0);               /* пропущених не наздоганяє */
    ASSERT_EQ(LogCy_Due(&c, T0 + 10775u), 0);
    ASSERT_EQ(LogCy_Due(&c, T0 + 10800u), 1);               /* 6 × каденс — стара сітка */
}

TEST(test_cycle_clock_back_past_the_previous_mark_restarts_the_grid_from_now)
{
    LogCy c; LogCy_Init(&c, CAD_S);
    ASSERT_EQ(LogCy_Due(&c, T0), 1);
    ASSERT_EQ(LogCy_Due(&c, T0), 0);                         /* та сама секунда — вимір не дублюється */
    ASSERT_EQ(LogCy_Due(&c, T0 - 5000u), 1);               /* мітка була на 6800 с попереду */
    ASSERT_EQ(LogCy_Due(&c, T0 - 5000u + CAD_S - TICK), 0);
    ASSERT_EQ(LogCy_Due(&c, T0 - 5000u + CAD_S), 1);
}

/* Контракт сіток: Init рано (до вікна консолі), перший тік пізніше — сітка циклу народжується з
 * першого Due, тож секунда виміру = секунда в журналі, а не тихий зсув на весь сезон. */
TEST(test_cycle_grid_is_born_at_the_first_due_not_at_init)
{
    mock_init();
    LogJ j; LogJ_Mount(&j, &OPS, NULL, PG_DWS, 4, CAD);
    LogJ_Arm_Boot(&j, 1, 0);
    LogCy c; LogCy_Init(&c, CAD_S);                           /* Init о T0, вікно консолі — 300 с */
    uint32_t first = T0 + 300u;
    int n = 0;
    for (uint32_t t = first; n < 4; t += TICK)
        if (LogCy_Due(&c, t)) { ASSERT_EQ(t, first + (uint32_t)n * CAD_S); LogJ_Record(&j, t, (uint16_t)n, 0); n++; }
    dump(&j);
    ASSERT_EQ(D.n, 4);
    for (int i = 0; i < 4; i++) ASSERT_EQ(D.t[i], first + (uint32_t)i * CAD_S);
}

/* Шов «датчики → вимір → запис», яким піде цикл: мовчазний BME280 лишає t_centi = 0 і код збою, і в
 * дамп мусить лягти NA — ні 0.0 °C, ні стеля шкали з сентинела. */
TEST(test_measure_without_temperature_is_NA_in_the_journal_not_frost)
{
    mock_init();
    LogJ j; LogJ_Mount(&j, &OPS, NULL, PG_DWS, 4, CAD);
    const PotDendroReading pr[4] = { { .reading = 30000u, .exc_lo = 1u, .exc_hi = 2u, .wiper_lo = 3u, .wiper_hi = 4u }, { .reading = 30001u },
                                     { .rc = POT_ERR_EXCITE, .reading = POT_DENDRO_NONE }, { .reading = 30003u } };
    const Bme280_Reading br[4] = { { .rc = BME280_ERR_I2C }, { .rc = BME280_OK, .t_centi = -650 },
                                   { .rc = BME280_ERR_NO_DATA }, { .rc = BME280_OK, .t_centi = 0 } };
    for (uint32_t i = 0; i < 4u; i++) {
        LogCMeas m;
        LogM_From_Sensors(&m, &pr[i], &br[i]);
        ASSERT_EQ(m.rc, pr[i].rc);
        ASSERT_EQ(m.exc_lo, pr[i].exc_lo);      ASSERT_EQ(m.exc_hi, pr[i].exc_hi);
        ASSERT_EQ(m.wiper_lo, pr[i].wiper_lo);  ASSERT_EQ(m.wiper_hi, pr[i].wiper_hi);
        LogM_Record(&j, T0 + i * CAD_S, &m);
    }
    console_init(T0 + 4u * CAD_S, 1, 0);
    feed(&j, "D\n");
    ASSERT_TRUE(strstr(OUT, ",30000,NA\n") != NULL);
    ASSERT_TRUE(strstr(OUT, ",30001,-6.5\n") != NULL);
    ASSERT_TRUE(strstr(OUT, ",NA,NA\n") != NULL);
    ASSERT_TRUE(strstr(OUT, ",30003,0.0\n") != NULL);       /* справжній нуль лишається виміром */
}

TEST(test_cycle_zero_cadence_never_measures)
{
    LogCy c; LogCy_Init(&c, 0u);
    ASSERT_EQ(LogCy_Due(&c, T0), 0);
    ASSERT_EQ(LogCy_Due(&c, T0 + 86400u), 0);
}

/* Головне твердження розкладу — на справжньому журналі: сезон тіків по 25 с, частина тіків
 * загублена, а сітка журналу точна до секунди і якоря розриву не пишеться жодного разу. */
TEST(test_cycle_season_on_ticks_keeps_the_journal_grid_without_a_gap_anchor)
{
    const uint32_t t0 = 946684800u + 1234u;                  /* календар без виставлення — 2000 рік */
    mock_init();
    LogJ j; LogJ_Mount(&j, &OPS, NULL, PG_DWS, 18, CAD);
    LogJ_Arm_Boot(&j, 1, 0);
    LogCy c; LogCy_Init(&c, CAD_S);
    int n = 0, k = 0;
    for (uint32_t t = t0; n < 180 * 48; t += TICK, k++) {
        if (k % 13 == 5) continue;                            /* тік загублено */
        if (LogCy_Due(&c, t)) { LogJ_Record(&j, t, (uint16_t)(n & 0x7FFF), (int8_t)(n % 60 - 30)); n++; }
    }
    dump(&j);
    ASSERT_EQ(D.n, 180 * 48);
    for (int i = 0; i < D.n; i++) ASSERT_EQ(D.t[i], t0 + (uint32_t)i * CAD_S);
    uint16_t tags[8]; uint8_t tv[8];
    ASSERT_EQ(resume_tags(&j, tags, tv, 8), 1);               /* лише BOOT */
    ASSERT_EQ(tags[0] >> 8, LOGJ_REASON_BOOT);
    ASSERT_EQ(M.reprogram_errors, 0);
}

/* ── випадкові історії проти оракула ─────────────────────────────────────────────────────────────
 * Журнал має одну спробу на сезон, тож крім названих випадків — тисячі неназваних: виміри з
 * запізненням, дрейфом і поза сіткою, пропуски, скиди, петлі скидів, втрати живлення (календар із нуля), смерть чипа
 * посеред програмування чи стирання, відмови Flash. Кільце мале, щоб обернулось багато разів.
 * Оракул знає лише те, що подали в LogJ_Record, і питає два: (1) дамп не бреше — кожен рядок
 * є поданим виміром, у поданому порядку, мітка в межах каденс/4, а в сусідів під одним якорем — різна; (2) без відмов Flash загублено
 * тільки дозволене — половину пари, що жила в RAM на мить скиду (за смерті посеред запису — всю
 * пару), і найстаріше, що затерло кільце, а кільце при тому тримає n − 1 сторінку. Хибні читання й мертві комірки до цього
 * переліку не додають нічого, крім сторінки, чий заголовок не береться. */
#define RH_MAX 200     /* температура — номер виміру за модулем 200: рядок NA теж упізнаваний */
typedef struct { uint32_t t; uint16_t r; int8_t c; uint8_t may_lose; } RhRec;
static RhRec RH[RH_MAX];
static uint32_t RH_X;
static uint32_t rh(uint32_t n) { RH_X ^= RH_X << 13; RH_X ^= RH_X >> 17; RH_X ^= RH_X << 5; return RH_X % n; }

/* Біди історії: операції, що відмовляють, · читання, що бреше раз на два десятки, · мертві комірки — щонайбільше одна на
 * сторінку, і на місці заголовка — одна на кільце (дві мертві сторінки поспіль коштують пари — logj_room). */
enum { RH_FAILS = 1, RH_MISREADS = 2, RH_DEAD = 4 };

/* 0 = історія чесна; інакше — номер рядка, де оракул спіймав брехню чи зайву втрату. */
static int rh_story(uint32_t seed, int woes)
{
    const int flash_fails = woes & RH_FAILS;
    RH_X = seed * 2654435761u + 1u;
    mock_init();
    if (woes & RH_MISREADS) { M.misread_every = 40u; M.misread_x = seed; M.misread_at = 0; }
    M.pg = 6u + rh(20);
    const uint8_t pages = (uint8_t)(3u + rh(4));
    const uint32_t drift = rh(3) ? 0u : 1u + rh(CAD_S / 8u);  /* кожне пробудження запізнюється ще */
    static LogJ j;                       /* static — переживають longjmp */
    static uint32_t t;
    static int n, ev, boot, headless;
    headless = 0;
    if (woes & RH_DEAD) {
        M.dead_how = (int)rh(DEAD_KINDS);
        for (uint8_t p = 0; p < pages; p++) if (rh(2)) M.dead[p] = 1 + (int)rh(M.pg - 1u);
        if (rh(2)) { M.dead[rh(pages)] = 0; headless = 1; }
    }
    t = CLK_2000 + 2u + rh(1000); n = 0; boot = 0;
    LogJ_Mount(&j, &OPS, NULL, (uint16_t)M.pg, pages, CAD);
    LogJ_Arm_Boot(&j, 1, 0);
    for (ev = 0; ev < 260 && n < RH_MAX; ev++) {
        if (setjmp(DIE)) {               /* чип помер посеред Flash: пара, що писалась, — під дозволом */
            for (int k = n - 1; k >= 0 && k >= n - 2; k--) RH[k].may_lose = 1;
            boot = 4;
        }
        if (boot) {
            M.die_in = -1;
            if (n) RH[n - 1].may_lose = 1;
            LogJ_Mount(&j, &OPS, NULL, (uint16_t)M.pg, pages, CAD);
            LogJ_Arm_Boot(&j, (uint8_t)boot, 0);
            boot = 0;
        }
        if (n >= RH_MAX) break;          /* longjmp вертається всередину кроку, повз умову циклу */
        const uint32_t what = rh(100);
        if (flash_fails && rh(12) == 0u) { M.fail_program_at = M.programs + (int)rh(4); M.fail_program_n = 1 + (int)rh(3); M.fail_lands = (int)rh(2); }
        if (flash_fails) M.fail_erase_mask = rh(8) ? 0u : 1u << rh(pages);
        if (flash_fails) M.dirty_erase_page = rh(6) ? -1 : (int)rh(pages);
        if (what < 8u) { boot = 2; t += 1u + rh(CAD_S); continue; }                    /* скид, годинник іде */
        if (what < 11u) { boot = 1; t = CLK_2000 + 2u + rh(4u * CAD_S); continue; }     /* живлення зникло */
        if (what < 14u) {                                                               /* петля скидів */
            const int before = M.programs;
            for (uint32_t k = 5u + rh(40); k; k--, t += 20u + rh(60)) {
                LogJ_Mount(&j, &OPS, NULL, (uint16_t)M.pg, pages, CAD);
                LogJ_Arm_Boot(&j, 4, 0);
                (void)LogJ_Record(&j, t, 7u, 7);
            }
            if (n) RH[n - 1].may_lose = 1;
            if (M.programs != before) return __LINE__;
            boot = 4;
            continue;
        }
        t += drift + ((what < 17u) ? rh(CAD_S)                                          /* поза сіткою */
                    : (what < 23u) ? CAD_S * (1u + rh(5)) : CAD_S);                    /* пропуски · крок */
        const uint32_t late = (what % 5u == 0u) ? rh(CAD_S / 5u) : rh(25);
        RH[n] = (RhRec){ t + late, (rh(15) == 0u) ? (uint16_t)LOGJ_READING_NONE : (uint16_t)(100 + n),
                         (int8_t)(n - 80), 0 };
        n++;
        /* з мертвим заголовком відкриття — до девʼяти операцій: обидва стирання, проба, наступна сторінка */
        if (rh(25) == 0u) { M.die_in = (int)rh(woes & RH_DEAD ? 9u : 3u); M.die_how = rh(1000); }
        (void)LogJ_Record(&j, RH[n - 1].t, RH[n - 1].r, RH[n - 1].c);
        M.die_in = -1;
    }
    if (n) RH[n - 1].may_lose = 1;       /* остання половина ще в RAM */
    dump(&j);
    int k = 0;
    const int evicted = M.evictions > 0;
    for (int i = 0; i < D.n; i++, k++) {
        for (; k < n; k++) {
            const uint32_t d = RH[k].t > D.t[i] ? RH[k].t - D.t[i] : D.t[i] - RH[k].t;
            if (RH[k].r == D.r[i] && RH[k].c == D.c[i] && d <= CAD_S / 4u) break;
            if (!flash_fails && !RH[k].may_lose && !(i == 0 && evicted)) return __LINE__;
        }
        if (k == n) return __LINE__;     /* рядка дампа ніхто не подавав */
        if (i && D.t[i] == D.t[i - 1] && D.a[i] == D.a[i - 1]) return __LINE__;   /* два виміри — одна мітка */
    }
    for (; k < n; k++) if (!flash_fails && !RH[k].may_lose) return __LINE__;
    if (M.reprogram_errors) return __LINE__;
    if (!flash_fails && evicted) {
        int whole = 0;
        for (uint8_t p = 0; p < pages; p++) whole += logj_page_ok(M.mem[p][0]);
        if (whole < pages - 1 - headless) return __LINE__;
    }
    return 0;
}

TEST(test_random_histories_never_lie_and_lose_only_what_they_may)
{
    for (uint32_t seed = 1; seed <= 6000u; seed++) {
        const int line = rh_story(seed, seed % 3u == 0u ? RH_FAILS : 0);
        if (line) printf(" [насіння %u]", (unsigned)seed);
        ASSERT_EQ(line, 0);
        if (seed % 3u == 0u) continue;
        static uint64_t honest[MAX_PG][PG_DWS];
        memcpy(honest, M.mem, sizeof honest);
        const int misled = rh_story(seed, RH_MISREADS);          /* та сама історія, читання брешуть: ні втрат, ні іншої Flash */
        const int same = !memcmp(honest, M.mem, sizeof honest);
        if (misled || !same) printf(" [насіння %u, хибні читання: рядок %d, Flash %s]", (unsigned)seed, misled, same ? "та сама" : "інша");
        ASSERT_TRUE(!misled && same);
        const int worn = rh_story(seed, RH_DEAD | RH_MISREADS);
        if (worn) printf(" [насіння %u, мертві комірки й хибні читання]", (unsigned)seed);
        ASSERT_EQ(worn, 0);
    }
}

/* ── фікстура паритету зі зчитувачем (firmware/scripts/bench/08_logger_readout.py) ──────────────
 * `--console-visit` друкує те, що плата пілота віддала б у UART за два візити до дерева —
 * встановлення й зчитування. Кожен візит — скид кнопкою RST: монтування, заряджений якір BOOT,
 * банер `#S`, дамп `D`, `Q` — тим самим кодом консолі, що й образ (порядок кроків — Logger_Boot
 * у firmware/soldier/main.c). Рядки «# W,…» кажуть, що саме писали в журнал (вхід LogJ_Record):
 * перевірка звіряє дамп із записаним, а не з другою копією формату. Читає їх
 * logger_readout_parity.py (ціль `logger_readout`); зчитувач рядки «# …» пропускає. */
static void fx_emit(void *io, const char *s, size_t n) { (void)io; fwrite(s, 1u, n, stdout); fflush(stdout); }
static const LogCOps FX_OPS = { c_now, NULL, fx_emit, NULL };   /* логер пілота календаря не пише */

static void fx_record(LogJ *j, uint32_t t, uint16_t reading, int8_t temp)
{
    (void)LogJ_Record(j, t, reading, temp);
    printf("# W,%u,", (unsigned)t);
    if (reading == LOGJ_READING_NONE) printf("NA,"); else printf("%u,", (unsigned)reading);
    if (temp == LOGJ_TEMP_NONE) printf("NA\n"); else printf("%d\n", (int)temp);
}

static void fx_visit(LogJ *j, const char *name, uint32_t now)
{
    LogCLine l = {0};
    printf("# FILE,%s\n", name);
    fflush(stdout);
    CLK = now;
    (void)LogJ_Mount(j, &OPS, NULL, PG_DWS, MAX_PG, CAD);
    LogJ_Arm_Boot(j, 2u /* SILKEN_RESET_PIN */, Silken_Wall_Is_Utc(now));
    LogC_Status(j, &FX_OPS, NULL);                       /* банер: вікно відкрито */
    for (const char *c = "D\nQ\n"; *c; c++)
        if (LogC_Feed(&l, *c)) (void)LogC_Exec(j, &FX_OPS, NULL, &l);
}

static int console_visit_fixture(void)
{
    const uint32_t t0 = CLK_2000 + 120u;   /* календар не виставлено: годинник епохи живлення */
    LogJ j;
    uint32_t i = 0;
    mock_init();
    (void)LogJ_Mount(&j, &OPS, NULL, PG_DWS, MAX_PG, CAD);
    LogJ_Arm_Boot(&j, 1u /* SILKEN_RESET_POWER_ON */, Silken_Wall_Is_Utc(t0));
    for (; i < 4u; i++)
        fx_record(&j, t0 + i * CAD_S, (uint16_t)(1000u + i), (int8_t)(40 + (int)i));
    fx_visit(&j, "install", t0 + 3u * CAD_S + 60u);
    for (; i < 704u; i++) {                 /* сезон: сторінка повертається, є NA й мороз */
        uint16_t rd = (i == 50u) ? (uint16_t)LOGJ_READING_NONE : (uint16_t)(1000u + i);
        int8_t   tc = (i == 51u) ? (int8_t)LOGJ_TEMP_NONE : (int8_t)(40 - (int)(i % 90u));
        fx_record(&j, t0 + i * CAD_S, rd, tc);
    }
    fx_visit(&j, "readout", t0 + 703u * CAD_S + 60u);
    return 0;
}

/* ── тік власного циклу (logger_run.h): руки — підставна плата з WUT, псом і календарем ──────────
 * Сон кінчається на сітці автоперезавантаження (мить армінгу + k × період), а не через 25 с від
 * засинання: вимір триває, і саме так запізнюється тік на платі. Пса рахуємо найдовшим проміжком: сам
 * він тут не кусає, тож голод понад його найдовше вікно і є скид. */
#define DOG_MAX_S 36u   /* 4096 × 256 тактів LSI на нижньому краю паспорта, 29.5 кГц (DS13105 Table 64) */
typedef struct {
    uint32_t t, dog_at, dog_gap, armed_at, period, meas_s, dead_from, dead_to, stop_at;
    int      arms, arm_fails, slept, slept_unarmed, waited, measured, blinks, mute;
    char     log[32];
} RunFx;
static void rx_log(RunFx *f, char c) { size_t n = strlen(f->log); if (n + 1u < sizeof f->log) { f->log[n] = c; f->log[n + 1u] = 0; } }
static void rx_dog(void *io)
{
    RunFx *f = io;
    if (f->dog_at && f->t - f->dog_at > f->dog_gap) f->dog_gap = f->t - f->dog_at;
    f->dog_at = f->t;
    rx_log(f, 'D');
}
static uint32_t rx_hunger(const RunFx *f) { return f->t - f->dog_at > f->dog_gap ? f->t - f->dog_at : f->dog_gap; }
static uint32_t rx_now(void *io)
{
    const RunFx *f = io;
    if (f->stop_at && f->t >= f->stop_at) return f->stop_at;   /* такту немає: секунда та сама, не нуль */
    return (f->t >= f->dead_from && f->t < f->dead_to) ? 0u : f->t;
}
static void rx_measure(void *io, LogCMeas *m)
{
    RunFx *f = io;
    *m = (LogCMeas){ .reading = (uint16_t)(f->measured++ & 0x3FFF), .t_centi = 500 };
    if (f->mute) *m = (LogCMeas){ .reading = POT_DENDRO_NONE, .t_centi = LOGC_T_NONE };
    f->t += f->meas_s;
    rx_log(f, 'M');
}
static uint8_t rx_arm(void *io, uint32_t period_s)
{
    RunFx *f = io;
    uint32_t counter;
    f->arms++;
    rx_log(f, 'A');
    if (f->arm_fails > 0) { f->arm_fails--; return 0u; }
    if (!Silken_Wut_Counter(period_s, &counter)) return 0u;
    f->period = counter + 1u;                                 /* так лічить кремній: WUTR + 1 */
    f->armed_at = f->t;
    return 1u;
}
static void rx_sleep(void *io)
{
    RunFx *f = io;
    rx_log(f, 'S');
    f->slept++;
    if (!f->period) { f->slept_unarmed++; f->t += 86400u; return; }
    f->t += f->period - (f->t - f->armed_at) % f->period;
}
static void rx_wait(void *io, uint32_t s) { RunFx *f = io; rx_log(f, 'W'); f->waited++; f->t += s; }
static void rx_blink(void *io) { RunFx *f = io; rx_log(f, 'L'); f->blinks++; }
static const LogRunOps RX = { .dog = rx_dog, .now = rx_now, .measure = rx_measure,
                              .arm = rx_arm, .sleep = rx_sleep, .wait = rx_wait, .blink = rx_blink };

static LogJ run_journal(void)
{
    LogJ j;
    mock_init();
    (void)LogJ_Mount(&j, &OPS, NULL, PG_DWS, MAX_PG, CAD);
    LogJ_Arm_Boot(&j, 1, 0);
    return j;
}

TEST(test_run_tick_order_measures_before_first_sleep_and_arms_once)
{
    LogJ j = run_journal();
    RunFx f = { .t = T0, .meas_s = 1u };
    LogRun r; LogRun_Init(&r);
    LogRun_Tick(&r, &j, &RX, &f);
    LogRun_Tick(&r, &j, &RX, &f);
    LogRun_Tick(&r, &j, &RX, &f);
    ASSERT_STR(f.log, "DMASDSDS");
}

TEST(test_run_never_sleeps_unarmed_and_keeps_measuring_awake)
{
    LogJ j = run_journal();
    RunFx f = { .t = T0, .meas_s = 1u, .arm_fails = 100 };    /* ≈ 42 хв відмов — крізь другу мітку сітки */
    LogRun r; LogRun_Init(&r);
    for (int i = 0; i < 400; i++) LogRun_Tick(&r, &j, &RX, &f);
    ASSERT_EQ(f.slept_unarmed, 0);
    ASSERT_EQ(f.waited, 100);
    ASSERT_EQ(f.arms, 101);                                   /* вдалося — більше не чіпає */
    ASSERT_EQ(f.slept, 300);
    ASSERT_TRUE(rx_hunger(&f) <= 31u);
    dump(&j);
    ASSERT_TRUE(D.n >= 5);
    for (int i = 0; i < D.n; i++) ASSERT_EQ(D.t[i], T0 + (uint32_t)i * CAD_S);
}

TEST(test_run_stopped_calendar_starves_the_dog)
{
    LogJ j = run_journal();
    RunFx f = { .t = T0, .meas_s = 1u, .stop_at = T0, .arm_fails = 1000 };   /* кварц став до армінгу: WUT без такту теж */
    LogRun r; LogRun_Init(&r);
    for (int i = 0; i < 3; i++) LogRun_Tick(&r, &j, &RX, &f);
    ASSERT_TRUE(rx_hunger(&f) > DOG_MAX_S);
    /* календар перестав читатись назавжди: нуль — теж не рух, скільки б тіків їх не прийшло */
    LogJ k = run_journal();
    RunFx g = { .t = T0, .meas_s = 1u, .dead_from = T0 + TICK, .dead_to = UINT32_MAX };
    LogRun q; LogRun_Init(&q);
    for (int i = 0; i < 6; i++) LogRun_Tick(&q, &k, &RX, &g);
    ASSERT_TRUE(rx_hunger(&g) > DOG_MAX_S);
}

TEST(test_run_refused_arming_starves_the_dog_within_a_day_and_keeps_the_series)
{
    LogJ j = run_journal();
    RunFx f = { .t = T0, .dog_at = T0, .meas_s = 1u, .arm_fails = 100000 };  /* календар іде, а таймер — ні */
    LogRun r; LogRun_Init(&r);
    while (rx_hunger(&f) <= DOG_MAX_S && f.t < T0 + 7u * 86400u) LogRun_Tick(&r, &j, &RX, &f);
    ASSERT_TRUE(f.t >= T0 + 86400u && f.t < T0 + 86400u + CAD_S);
    dump(&j);
    ASSERT_EQ(D.n, 48);                                       /* доба наяву — у Flash; 49-й вимір — половина в RAM */
    ASSERT_TRUE(f.blinks > 3000);                             /* не спить, але пише — вогник блимає */
    for (int i = 0; i < D.n; i++) ASSERT_EQ(D.t[i], T0 + (uint32_t)i * CAD_S);
}

TEST(test_run_unreadable_calendar_is_not_a_time)
{
    LogJ j = run_journal();
    RunFx f = { .t = T0, .meas_s = 1u, .dead_from = T0 + 2u * CAD_S, .dead_to = T0 + 2u * CAD_S + TICK };   /* один тік */
    LogRun r; LogRun_Init(&r);
    while (f.t < T0 + 6u * CAD_S + 100u) LogRun_Tick(&r, &j, &RX, &f);
    ASSERT_TRUE(rx_hunger(&f) <= 31u);
    ASSERT_EQ(f.measured, 7);                                 /* мітка 2 — із запізненням, не загублена */
    LogJ_Record(&j, T0 + 7u * CAD_S, 1, 0);                   /* пара до сьомого виміру */
    dump(&j);
    ASSERT_EQ(D.n, 8);
    for (int i = 0; i < D.n; i++) ASSERT_EQ(D.t[i], T0 + (uint32_t)i * CAD_S);
}

TEST(test_run_season_keeps_the_grid_and_feeds_the_dog)
{
    LogJ j = run_journal();
    RunFx f = { .t = T0, .meas_s = 2u };
    LogRun r; LogRun_Init(&r);
    while (f.measured < 180 * 48) LogRun_Tick(&r, &j, &RX, &f);
    ASSERT_EQ(f.arms, 1);
    ASSERT_EQ(f.waited, 0);
    ASSERT_TRUE(rx_hunger(&f) <= 31u);
    dump(&j);
    ASSERT_EQ(D.n, 180 * 48);
    for (int i = 0; i < D.n; i++) ASSERT_EQ(D.t[i], T0 + (uint32_t)i * CAD_S);
}

/* Спалахів за `s` секунд цього прогону */
static int rx_lit(LogRun *r, LogJ *j, RunFx *f, uint32_t s)
{
    const int was = f->blinks;
    for (const uint32_t end = f->t + s; f->t < end; ) LogRun_Tick(r, j, &RX, f);
    return f->blinks - was;
}

TEST(test_run_light_needs_a_pair_in_flash_so_a_reset_loop_never_blinks)
{
    LogJ j = run_journal();
    RunFx f = { .t = T0, .meas_s = 1u };
    for (int i = 0; i < 20; i++) {                            /* скид що 29 хв: у Flash не лягло нічого */
        LogRun q; LogRun_Init(&q);
        (void)LogJ_Mount(&j, &OPS, NULL, PG_DWS, MAX_PG, CAD);
        LogJ_Arm_Boot(&j, 4, 0);
        ASSERT_EQ(rx_lit(&q, &j, &f, CAD_S - 60u), 0);
    }
    ASSERT_EQ(M.programs, 0);
    f = (RunFx){ .t = T0, .meas_s = 1u };
    j = run_journal();
    LogRun r; LogRun_Init(&r);
    ASSERT_EQ(rx_lit(&r, &j, &f, CAD_S), 0);                  /* половина в RAM — ще не запис */
    f.log[0] = 0;
    ASSERT_EQ(rx_lit(&r, &j, &f, 86400u), (int)(86400u / TICK));   /* далі — кожен тік, раз */
    f.log[8] = 0;
    ASSERT_STR(f.log, "DMLSDLSD");
}

TEST(test_run_light_dies_with_flash_and_returns_with_it)
{
    LogJ j = run_journal();
    RunFx f = { .t = T0, .meas_s = 1u };
    LogRun r; LogRun_Init(&r);
    (void)rx_lit(&r, &j, &f, 5u * CAD_S + 100u);              /* три пари лягли, черга за A четвертої */
    M.fail_program_at = M.programs; M.fail_program_n = 1 << 30;
    const int late = rx_lit(&r, &j, &f, 2u * CAD_S);
    ASSERT_TRUE(late > 0 && late < (int)(2u * CAD_S / TICK));     /* A — в RAM, B — перша відмова */
    ASSERT_EQ(rx_lit(&r, &j, &f, 3u * 86400u), 0);            /* і жодна «прийнята» половина не запалює знову */
    M.fail_program_at = -1;
    (void)rx_lit(&r, &j, &f, 2u * 86400u);                    /* пауза журналу — до доби (LOGJ_HOLD_MAX) */
    ASSERT_EQ(rx_lit(&r, &j, &f, 86400u), (int)(86400u / TICK));
}

TEST(test_run_light_shines_through_a_mute_sensor_not_through_an_unreadable_calendar)
{
    LogJ j = run_journal();
    RunFx f = { .t = T0, .meas_s = 1u, .mute = 1 };           /* NA — теж запис */
    LogRun r; LogRun_Init(&r);
    (void)rx_lit(&r, &j, &f, CAD_S + TICK);
    ASSERT_EQ(rx_lit(&r, &j, &f, 86400u), (int)(86400u / TICK));
    f.dead_from = f.t; f.dead_to = UINT32_MAX;                /* вимір не настане: секунд немає */
    ASSERT_EQ(rx_lit(&r, &j, &f, 3u * CAD_S), 0);
}

TEST(test_wut_counter_is_period_minus_one_and_refuses_what_it_cannot_hold)
{
    uint32_t c = 777u;
    ASSERT_EQ(Silken_Wut_Counter(LOGGER_TICK_S, &c), 1); ASSERT_EQ(c, 24u);
    ASSERT_EQ(Silken_Wut_Counter(1u, &c), 1);            ASSERT_EQ(c, 0u);
    ASSERT_EQ(Silken_Wut_Counter(65536u, &c), 1);        ASSERT_EQ(c, 0xFFFFu);
    c = 777u;
    ASSERT_EQ(Silken_Wut_Counter(0u, &c), 0);
    ASSERT_EQ(Silken_Wut_Counter(65537u, &c), 0);
    ASSERT_EQ(c, 777u);
}

/* ── фікстура сезону: увесь шлях даних пілота до вироку (`08_logger_readout.py judge`) ───────────
 * `--pilot-season <історія>` — тік розкладу (logger_cycle.h) → драйвери датчиків на підставній
 * шині → logger_measure.h → журнал → консоль на кожному візиті; вирок історії відомий наперед, і
 * звіряє його logger_readout_parity.py. Візит — скид: пара в RAM гине, сітка розкладу народжується
 * наново. Живий BME280 — готовий Bme280_Reading (його арифметику судить test_bme280), мертвий —
 * справжній Bme280_Sense на шині, що не відповідає. */
typedef struct { uint32_t wiper; int ok; } FxPot;
static void fx_pwr(void *io, int on) { (void)io; (void)on; }
static void fx_ms(void *io, uint32_t ms) { (void)io; (void)ms; }
static int fx_sum(void *io, uint8_t ch, uint16_t n, PotDendroBlock *b)
{
    const FxPot *p = io;
    const uint16_t x = (uint16_t)(ch == POT_CH_WIPER ? p->wiper : 3079u);   /* 1 кОм + 330 Ом: ≈ 75 % шкали */
    *b = (PotDendroBlock){ (uint32_t)n * x, x, x };
    return p->ok;
}
static int fx_whole(void *io) { (void)io; return 0; }          /* дроти цілі */
static const PotDendroOps FX_POT = { fx_pwr, fx_ms, fx_sum, fx_whole };
static int fx_no_rd(void *io, uint8_t reg, uint8_t *buf, uint16_t len) { (void)io; (void)reg; (void)buf; (void)len; return 0; }
static int fx_no_wr(void *io, uint8_t reg, uint8_t val) { (void)io; (void)reg; (void)val; return 0; }
static const Bme280_Ops FX_DEAD_BUS = { fx_no_rd, fx_no_wr, fx_ms, NULL };

static LogCMeas fx_sense(uint32_t wiper, int pot_ok, int bme_ok, int32_t t_centi)
{
    FxPot pot = { wiper, pot_ok };
    PotDendroReading pr;
    Bme280_Reading br = { .rc = BME280_OK, .t_centi = t_centi };
    LogCMeas m;
    PotDendro_Sense(&FX_POT, &pot, &pr);
    if (!bme_ok) Bme280_Sense(&FX_DEAD_BUS, NULL, fx_pwr, &br);
    LogM_From_Sensors(&m, &pr, &br);
    return m;
}

static int pilot_season_fixture(const char *story)
{
    static const struct { const char *name; uint32_t at_s; } VISIT[] = {
        { "install", 3u * 3600u }, { "readout_1", 23u * 86400u }, { "readout_2", 110u * 86400u }, { "readout_3", 185u * 86400u } };
    const int no_bme = !strcmp(story, "no-bme"), pot_na = !strcmp(story, "pot-na"), dead = !strcmp(story, "dead-month"),
              dog = !strcmp(story, "dog-loop"), wet = !strcmp(story, "wet-port"),
              cell = !strcmp(story, "dying-cell"), gnd = !strcmp(story, "gnd-open"),
              dark = !strcmp(story, "two-outages"), stops = !strcmp(story, "quartz-stops"), worn = !strcmp(story, "dead-cell"),
              lies = !strcmp(story, "lying-cell");
    if (!no_bme && !pot_na && !dead && !dog && !wet && !cell && !gnd && !dark && !stops && !worn && !lies && strcmp(story, "good") && strcmp(story, "quartz")) return 2;
    if (stops || !strcmp(story, "quartz")) CLK_SOURCE = SILKEN_RTC_LSE;
    const uint32_t t0 = CLK_2000 + 120u;
    uint32_t t = t0, n = 0;
    uint32_t off = 0, outages = 0;                             /* годинник пристрою = t − off */
    LogJ j;
    LogCy c;
    mock_init();
    if (worn) M.dead[2] = 0;                                   /* третя сторінка ніколи не візьме заголовка */
    if (lies) { M.dead[5] = 100; M.dead_how = DEAD_LIES; }     /* посеред шостої сторінки пара лягає не тим словом */
    (void)LogJ_Mount(&j, &OPS, NULL, PG_DWS, MAX_PG, CAD);
    LogJ_Arm_Boot(&j, 1u /* SILKEN_RESET_POWER_ON */, Silken_Wall_Is_Utc(t));
    for (size_t v = 0; v < sizeof VISIT / sizeof VISIT[0]; v++) {
        LogCy_Init(&c, CAD_S);
        for (; t < t0 + VISIT[v].at_s; t += TICK) {
            const uint32_t day = (t - t0) / 86400u;
            if (dead && day >= 60u && day < 90u) continue;     /* тіку немає, пес спить (IWDG_STOP = 0) */
            if (dark && outages < 2u && day >= 60u + 15u * outages) { /* живлення зникло на 2 доби: календар з нуля */
                outages++;
                t += 2u * 86400u;
                off = t - (CLK_2000 + 2u);
                (void)LogJ_Mount(&j, &OPS, NULL, PG_DWS, MAX_PG, CAD);
                LogJ_Arm_Boot(&j, 1u, 0u);
                LogCy_Init(&c, CAD_S);
            }
            if (stops && CLK_SOURCE == SILKEN_RTC_LSE && day >= 60u) { /* кварц став: пес, скид домену, LSI — календар з нуля */
                CLK_SOURCE = SILKEN_RTC_LSE_DEAD;
                off = t - (CLK_2000 + 6u);
                (void)LogJ_Mount(&j, &OPS, NULL, PG_DWS, MAX_PG, CAD);
                LogJ_Arm_Boot(&j, 4u /* SILKEN_RESET_IWDG */, 0u);
                LogCy_Init(&c, CAD_S);
            }
            /* Петля скидів: цикл доходить до першого виміру — і знову скид. dog — WUT мертвий, а пес живий
             * (IWDG_STOP = 1); wet — мокра плівка в порту смикає NRST; cell — елемент помирає: brownout
             * під навантаженням, і календар щоразу починається з нуля, як після BOR з утратою backup-домену. */
            const uint32_t loop_s = (dog && day >= 60u && day < 90u) ? 38u : (wet && day >= 60u && day < 63u) ? 60u
                                  : (cell && day >= 175u) ? 26u : 0u;
            if (loop_s) {
                (void)LogJ_Mount(&j, &OPS, NULL, PG_DWS, MAX_PG, CAD);
                const uint32_t dev = cell ? CLK_2000 + 6u : t;
                LogJ_Arm_Boot(&j, dog ? 4u /* SILKEN_RESET_IWDG */ : cell ? 1u : 2u, Silken_Wall_Is_Utc(dev));
                LogCy_Init(&c, CAD_S);
                const LogCMeas m = fx_sense(1500u, 1, 1, 500);
                if (LogCy_Due(&c, dev)) (void)LogM_Record(&j, dev, &m);
                t += loop_s - TICK;                            /* + TICK заголовка циклу */
                continue;
            }
            if (!LogCy_Due(&c, t - off)) continue;
            /* gnd: повзунок стоїть на напрузі верху — так писав обірваний синій до проби обриву, і так пише шток поза ходом */
            const LogCMeas m = fx_sense(gnd && day >= 60u ? 3079u : 1000u + n % 900u, !(pot_na && n % 10u == 9u), !no_bme, (int32_t)(day * 18u) - 900);
            (void)LogM_Record(&j, t - off, &m);
            n++;
        }
        printf("# NOW,%u\n", (unsigned)t);                     /* справжній хід часу: календар міг скинутись */
        fx_visit(&j, VISIT[v].name, (cell && t - t0 >= 175u * 86400u) ? CLK_2000 + 6u : t - off);
        t += 65u;                                              /* вікно консолі, тоді цикл */
    }
    return 0;
}

/* ── фікстура стенда (firmware/scripts/bench/07_ktr_stand.py) ───────────────────────────────────
 * `--console-serve` — консоль образу як співрозмовник: банер `#S`, далі байти зі stdin ідуть у
 * LogC_Feed/LogC_Exec, відповіді — у stdout. Після кожних FX_WINDOW_CMDS команд вікно «закривається»:
 * плата без ключів скидається й відкриває нове з банером — як на стенді. «# W,…» — секунди годинника
 * й те, що віддав шов measure (вхід рядка `#M`). `--console-serve-nosensor` — образ без датчика: M → «ERR,M».
 * Співрозмовник — ktr_stand_parity.py (ціль `ktr_stand`). */
#define FX_WINDOW_CMDS 4u
static uint32_t FX_K;
static void fx_meas(void *io, LogCMeas *m)
{
    (void)io;
    const uint32_t k = FX_K++;
    if (k == 5u) *m = (LogCMeas){ LOGJ_READING_NONE, -2, 512000u, 0u, LOGC_T_NONE, 1996u, 2004u, 0u, 1u };   /* збій датчика */
    else *m = (LogCMeas){ (uint16_t)(20000u + 7u * (k % 1000u)), 0, 1024000u, 307200u + k % 1000u,
                          2150 - 400 * (int32_t)(k % 16u), 3995u, (uint16_t)(4004u + k % 3u), 1197u, 1203u };
    printf("# W,%lu,", (unsigned long)CLK);
    if (m->reading == LOGJ_READING_NONE) printf("NA,"); else printf("%u,", (unsigned)m->reading);
    printf("%d,%lu,%lu,", (int)m->rc, (unsigned long)m->raw_exc, (unsigned long)m->raw_wiper);
    if (m->t_centi == LOGC_T_NONE) printf("NA"); else printf("%ld", (long)m->t_centi);
    printf(",%u,%u,%u,%u\n", m->exc_lo, m->exc_hi, m->wiper_lo, m->wiper_hi);
}

static int console_serve_fixture(int sensor)
{
    const LogCOps ops = { c_now, NULL, fx_emit, sensor ? fx_meas : NULL };
    LogJ j;
    LogCLine l = {0};
    uint32_t in_window = 0;
    mock_init();
    CLK = CLK_2000 + 5u;
    (void)LogJ_Mount(&j, &OPS, NULL, PG_DWS, MAX_PG, CAD);
    LogC_Status(&j, &ops, NULL);                         /* банер першого вікна */
    for (int c; (c = getchar()) != EOF; ) {
        if (!LogC_Feed(&l, (char)c)) continue;
        if (LogC_Exec(&j, &ops, NULL, &l) == LOGC_QUIT) break;
        CLK += 2u;
        if (++in_window == FX_WINDOW_CMDS) {             /* скид: нове вікно, новий банер */
            in_window = 0;
            l = (LogCLine){0};
            (void)LogJ_Mount(&j, &OPS, NULL, PG_DWS, MAX_PG, CAD);
            LogC_Status(&j, &ops, NULL);
        }
    }
    return 0;
}

int main(int argc, char **argv)
{
    if (argc > 1 && strcmp(argv[1], "--console-visit") == 0) return console_visit_fixture();
    if (argc > 2 && strcmp(argv[1], "--pilot-season") == 0) return pilot_season_fixture(argv[2]);
    if (argc > 1 && strcmp(argv[1], "--console-serve") == 0) return console_serve_fixture(1);
    if (argc > 1 && strcmp(argv[1], "--console-serve-nosensor") == 0) return console_serve_fixture(0);
    printf("\n[FW.70] logger_journal — сторінковий журнал логера П3\n");
    RUN(test_valid_record_is_never_erased_pattern);
    RUN(test_data_pack_layout_roundtrip);
    RUN(test_temp_from_centi_rounds_and_clamps);
    RUN(test_fresh_mount_is_empty_and_first_anchor_opens_page0);
    RUN(test_two_measurements_share_one_dword);
    RUN(test_skipped_wake_keeps_later_timestamps_exact);
    RUN(test_clock_backwards_and_same_slot_write_gap_anchor);
    RUN(test_slot_overflow_writes_gap_anchor);
    RUN(test_page_rotation_keeps_time_continuous);
    RUN(test_ring_drops_oldest_keeps_newest);
    RUN(test_mount_after_reset_resumes_mid_page);
    RUN(test_mount_recovers_last_slot_so_replay_is_a_gap);
    RUN(test_failed_program_moves_the_pair_on_and_mount_skips_the_hole);
    RUN(test_a_write_that_landed_despite_a_refusal_is_not_repeated);
    RUN(test_a_dw_that_refused_is_not_zeroed);
    RUN(test_a_program_outage_costs_its_hours_not_the_page);
    RUN(test_unreadable_dw_is_corrupt_in_dump_and_never_reprogrammed);
    RUN(test_unreadable_page_header_is_not_mounted_and_is_erased_before_reuse);
    RUN(test_one_misread_anywhere_changes_nothing);
    RUN(test_header_written_at_the_cut_is_written_again);
    RUN(test_erase_failure_moves_to_next_page);
    RUN(test_time_set_anchor_marks_validity);
    RUN(test_format_lines);
    RUN(test_corrupt_dword_is_reported_not_swallowed);
    RUN(test_sensor_failure_is_an_NA_row);
    RUN(test_program_failure_pauses_then_resumes_by_itself);
    RUN(test_resume_program_failure_keeps_timestamps_true);
    RUN(test_resume_double_failure_closes_page_and_dates_stay_true);
    RUN(test_resume_failure_after_rotation_erases_nothing_more);
    RUN(test_persistent_program_failure_backs_off_and_recovers_without_reset);
    RUN(test_mount_last_slot_honours_closed_half);
    RUN(test_erase_failure_mid_pair_keeps_both_halves);
    RUN(test_header_failure_on_last_attempt_leaves_page_closed);
    RUN(test_stale_page_after_erase_failure_is_not_dumped);
    RUN(test_mount_picks_newest_across_seq_wrap);
    RUN(test_a_dead_cell_costs_no_measurement_wherever_it_sits);
    RUN(test_a_skipped_page_shows_as_a_jump_of_the_page_number);
    RUN(test_two_dead_pages_in_a_row_cost_one_pair);
    RUN(test_header_refused_once_costs_nothing);
    RUN(test_page_header_crc_catches_every_1_to_3_bit_change);
    RUN(test_torn_erase_header_is_not_a_page);
    RUN(test_torn_erase_that_passes_crc_never_hides_the_ring);
    RUN(test_torn_nights_cost_only_what_they_tore);
    RUN(test_torn_dw_with_page_nibble_is_corrupt_not_an_anchor);
    RUN(test_erase_that_leaves_a_dirty_dw_is_a_dead_page);
    RUN(test_dead_erase_streak_never_erases_the_head);
    RUN(test_dead_headers_all_around_never_erase_the_head);
    RUN(test_dead_run_resets_after_a_successful_open);
    RUN(test_header_failure_mid_streak_still_rewinds_to_the_head);
    RUN(test_empty_journal_streak_rewinds_and_opens_page_0);
    RUN(test_mount_with_full_open_page_rotates_cleanly);
    RUN(test_slots_use_anchor_cadence_not_config);
    RUN(test_corrupt_zero_cadence_anchor_does_not_divide);
    RUN(test_invalid_config_is_refused);
    RUN(test_period_drift_reanchors_and_bounds_label_error);
    RUN(test_pilot_season_180_days_on_18_pages);
    RUN(test_reset_loop_without_a_write_never_touches_flash);
    RUN(test_boot_anchor_lands_before_first_measurement_with_reset_code);
    RUN(test_boot_anchor_after_reset_carries_its_code_mid_page);
    RUN(test_anchor_puts_armed_boot_first_and_keeps_the_newer_validity);
    RUN(test_reset_loop_with_one_measurement_per_boot_never_touches_flash);
    RUN(test_random_histories_never_lie_and_lose_only_what_they_may);
    RUN(test_boot_anchor_held_with_a_half_survives_an_off_grid_second);
    RUN(test_boot_anchor_gets_one_attempt_and_never_lands_late);
    RUN(test_unmounted_journal_ignores_boot_arming);
    printf("\n[FW.70] logger_console — консоль логера П3\n");
    RUN(test_console_crlf_and_blank_lines_frame_one_command);
    RUN(test_console_status_ends_with_the_clock_source);
    RUN(test_console_time_set_writes_boot_then_time_anchor);
    RUN(test_console_time_set_is_judged_by_the_reread);
    RUN(test_console_malformed_lines_answer_question_mark_and_write_nothing);
    RUN(test_console_dump_is_status_then_every_record_then_count);
    RUN(test_console_status_reports_the_pause_after_a_program_failure);
    RUN(test_console_on_unmounted_journal_still_sets_the_clock);
    RUN(test_console_without_calendar_right_refuses_time_and_writes_nothing);
    RUN(test_console_measure_prints_one_line_and_never_touches_the_journal);
    RUN(test_console_measure_failure_prints_NA_and_the_code);
    RUN(test_console_without_sensor_refuses_measure);
    RUN(test_cycle_measures_on_entry_then_on_every_cadence_mark);
    RUN(test_cycle_lost_ticks_keep_the_count_and_lateness_under_the_gap);
    RUN(test_cycle_long_gap_measures_once_then_returns_to_the_old_grid);
    RUN(test_cycle_clock_back_past_the_previous_mark_restarts_the_grid_from_now);
    RUN(test_cycle_grid_is_born_at_the_first_due_not_at_init);
    RUN(test_measure_without_temperature_is_NA_in_the_journal_not_frost);
    RUN(test_cycle_zero_cadence_never_measures);
    RUN(test_cycle_season_on_ticks_keeps_the_journal_grid_without_a_gap_anchor);
    RUN(test_run_tick_order_measures_before_first_sleep_and_arms_once);
    RUN(test_run_never_sleeps_unarmed_and_keeps_measuring_awake);
    RUN(test_run_stopped_calendar_starves_the_dog);
    RUN(test_run_refused_arming_starves_the_dog_within_a_day_and_keeps_the_series);
    RUN(test_run_unreadable_calendar_is_not_a_time);
    RUN(test_run_season_keeps_the_grid_and_feeds_the_dog);
    RUN(test_run_light_needs_a_pair_in_flash_so_a_reset_loop_never_blinks);
    RUN(test_run_light_dies_with_flash_and_returns_with_it);
    RUN(test_run_light_shines_through_a_mute_sensor_not_through_an_unreadable_calendar);
    RUN(test_wut_counter_is_period_minus_one_and_refuses_what_it_cannot_hold);
    printf("\n  %d passed, %d failed\n\n", tests_passed, tests_failed);
    return tests_failed ? 1 : 0;
}
