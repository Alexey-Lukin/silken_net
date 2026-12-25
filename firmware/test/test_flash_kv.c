// SPDX-License-Identifier: AGPL-3.0-or-later
/*
 * test_flash_kv.c — [ARCH.28/FW.54] host-тести журнального Flash-KV.
 *
 * RAM-мок двох 2КБ-сторінок + fault-injection (program/erase «помирає»
 * після N операцій = power-cut): сценарії з іменами на інваріанти I1–I4
 * (flash_kv.c) і споживачі журналу. Повний перебір бід —
 * test_flash_kv_model.c, та сама ціль.
 *
 * Build: make -C firmware/test flash_kv
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>

#include "../common/flash_kv.h"

/* ════════════════════════════════════════════════════════════════════
 * TEST FRAMEWORK (house pattern)
 * ════════════════════════════════════════════════════════════════════ */
static int tests_passed = 0;
static int tests_failed = 0;

#define TEST(name) static void name(void)
#define RUN(name) do { \
    printf("  %-58s", #name); \
    name(); \
    printf(" ✅\n"); \
    tests_passed++; \
} while(0)

#define ASSERT_EQ(a, b) do { \
    long long _a = (long long)(a), _b = (long long)(b); \
    if (_a != _b) { \
        printf(" ❌ FAIL (line %d: got %lld, expected %lld)\n", __LINE__, _a, _b); \
        tests_failed++; return; \
    } \
} while(0)

#define ASSERT_TRUE(expr) ASSERT_EQ(!!(expr), 1)
#define ASSERT_FALSE(expr) ASSERT_EQ(!!(expr), 0)

/* ════════════════════════════════════════════════════════════════════
 * RAM-мок флешу: 2 сторінки × 256 dw, лічильники wear + fault-injection
 * ════════════════════════════════════════════════════════════════════ */
#define MOCK_PAGE_DWS 256u

typedef struct {
    uint64_t mem[2][MOCK_PAGE_DWS];
    int      erase_count[2];
    int      program_count;
    int      die_after_programs; /* -1 = ніколи; інакше відмова після N */
    int      ghost, liar;        /* dw на сторінці 0: читається стертим, а запису не бере · приймає, та пише інше; -1 = немає */
    int      blind;              /* біт сторінки: наступне читання її заголовка віддасть 0 (запізнілий NMI) */
    int      erase_dead;         /* 1 = стирання відмовляє */
} MockFlash;

static void mock_init(MockFlash *f)
{
    memset(f, 0xFF, sizeof f->mem);
    f->erase_count[0] = f->erase_count[1] = 0;
    f->program_count = 0;
    f->die_after_programs = -1;
    f->ghost = f->liar = -1;
    f->blind = f->erase_dead = 0;
}

static uint64_t mock_read(void *io, uint32_t byte_off)
{
    MockFlash *f = (MockFlash *)io;
    uint32_t dw = byte_off / 8u;
    int bit = 1 << (dw / MOCK_PAGE_DWS);
    if (dw % MOCK_PAGE_DWS == 0u && (f->blind & bit)) { f->blind &= ~bit; return 0; }
    return f->mem[dw / MOCK_PAGE_DWS][dw % MOCK_PAGE_DWS];
}

static int mock_program(void *io, uint32_t byte_off, uint64_t v)
{
    MockFlash *f = (MockFlash *)io;
    if (f->die_after_programs == 0) return 0; /* power-cut: dw лишився FF */
    if (f->die_after_programs > 0) f->die_after_programs--;
    uint32_t dw = byte_off / 8u;
    if (v && f->mem[dw / MOCK_PAGE_DWS][dw % MOCK_PAGE_DWS] != 0xFFFFFFFFFFFFFFFFull) return 0; /* PROGERR: поверх записаного — лише нуль */
    if ((int)dw == f->ghost) return 0;                        /* лише читається стертим — flash_kv.c, I1 */
    if ((int)dw == f->liar) { f->liar = -1; v &= ~1ull << 40; }
    f->mem[dw / MOCK_PAGE_DWS][dw % MOCK_PAGE_DWS] = v;
    f->program_count++;
    return 1;
}

static int mock_erase(void *io, uint8_t page)
{
    MockFlash *f = (MockFlash *)io;
    if (f->die_after_programs == 0 || f->erase_dead) return 0; /* живлення зникло · стирання відмовило */
    memset(f->mem[page], 0xFF, sizeof f->mem[page]);
    f->erase_count[page]++;
    return 1;
}

static const FlashKvOps mock_ops = { mock_read, mock_program, mock_erase };

static MockFlash flash;
static FlashKv kv;

static void fresh_mount(void)
{
    mock_init(&flash);
    ASSERT_TRUE(FlashKv_Mount(&kv, &mock_ops, &flash, MOCK_PAGE_DWS));
}

/* ════════════════════════════════════════════════════════════════════
 * 1. MOUNT + БАЗОВИЙ ЦИКЛ
 * ════════════════════════════════════════════════════════════════════ */
TEST(test_mount_blank_formats) {
    mock_init(&flash);
    ASSERT_TRUE(FlashKv_Mount(&kv, &mock_ops, &flash, MOCK_PAGE_DWS));
    uint32_t v;
    ASSERT_FALSE(FlashKv_Get32(&kv, 0x10, &v));
    ASSERT_EQ(FlashKv_FreeSlots(&kv), MOCK_PAGE_DWS - 2);
}

TEST(test_put_get_roundtrip) {
    fresh_mount();
    ASSERT_TRUE(FlashKv_Put32(&kv, 0x10, 0xDEADBEEFu));
    ASSERT_TRUE(FlashKv_Put32(&kv, 0x20, 12345u));
    uint32_t v = 0;
    ASSERT_TRUE(FlashKv_Get32(&kv, 0x10, &v));
    ASSERT_EQ(v, 0xDEADBEEFu);
    ASSERT_TRUE(FlashKv_Get32(&kv, 0x20, &v));
    ASSERT_EQ(v, 12345u);
}

TEST(test_update_latest_wins) {
    fresh_mount();
    for (uint32_t i = 0; i < 10; i++) ASSERT_TRUE(FlashKv_Put32(&kv, 0x42, i));
    uint32_t v = 0;
    ASSERT_TRUE(FlashKv_Get32(&kv, 0x42, &v));
    ASSERT_EQ(v, 9u);
}

TEST(test_key_bounds_rejected) {
    fresh_mount();
    ASSERT_FALSE(FlashKv_Put32(&kv, 0x00, 1u)); /* зарезервовано */
    ASSERT_FALSE(FlashKv_Put32(&kv, 0xFF, 1u)); /* стертий флеш */
    ASSERT_TRUE(FlashKv_Put32(&kv, FLASH_KV_KEY_MIN, 1u));
    ASSERT_TRUE(FlashKv_Put32(&kv, FLASH_KV_KEY_MAX, 2u));
}

TEST(test_persistence_across_remount) {
    fresh_mount();
    ASSERT_TRUE(FlashKv_Put32(&kv, 0x31, 777u));
    /* «Ребут»: новий Mount на тому ж флеші */
    FlashKv kv2;
    ASSERT_TRUE(FlashKv_Mount(&kv2, &mock_ops, &flash, MOCK_PAGE_DWS));
    uint32_t v = 0;
    ASSERT_TRUE(FlashKv_Get32(&kv2, 0x31, &v));
    ASSERT_EQ(v, 777u);
    /* write-курсор став ПІСЛЯ запису, не поверх нього */
    ASSERT_TRUE(FlashKv_Put32(&kv2, 0x32, 888u));
    ASSERT_TRUE(FlashKv_Get32(&kv2, 0x31, &v));
    ASSERT_EQ(v, 777u);
}

/* ════════════════════════════════════════════════════════════════════
 * 2. FULL + COMPACT
 * ════════════════════════════════════════════════════════════════════ */
TEST(test_full_page_rejects_put) {
    fresh_mount();
    uint16_t free0 = FlashKv_FreeSlots(&kv);
    for (uint16_t i = 0; i < free0; i++) {
        ASSERT_TRUE(FlashKv_Put32(&kv, 0x50, i));
    }
    ASSERT_EQ(FlashKv_FreeSlots(&kv), 0);
    ASSERT_FALSE(FlashKv_Put32(&kv, 0x50, 9999u));
    ASSERT_TRUE(FlashKv_NeedsCompact(&kv, 4));
}

TEST(test_remount_full_page_scans_to_end) {
    /* Сторінка заповнена вщент (write_idx = page_dws) і ребут ДО Compact:
     * mount-скан не знаходить жодного стертого dw → курсор чесно стає на
     * кінець сторінки. Повна → Put відмовляє, але останнє значення живе. */
    fresh_mount();
    uint16_t free0 = FlashKv_FreeSlots(&kv);
    for (uint16_t i = 0; i < free0; i++) ASSERT_TRUE(FlashKv_Put32(&kv, 0x50, i));
    ASSERT_EQ(FlashKv_FreeSlots(&kv), 0);

    FlashKv kv2;
    ASSERT_TRUE(FlashKv_Mount(&kv2, &mock_ops, &flash, MOCK_PAGE_DWS));
    ASSERT_EQ(FlashKv_FreeSlots(&kv2), 0);        /* курсор на кінці */
    ASSERT_FALSE(FlashKv_Put32(&kv2, 0x50, 1u));  /* повна → Compact спершу */
    uint32_t v = 0;
    ASSERT_TRUE(FlashKv_Get32(&kv2, 0x50, &v));
    ASSERT_EQ(v, (uint32_t)(free0 - 1));
}

TEST(test_compact_collapses_duplicates) {
    fresh_mount();
    for (uint32_t i = 0; i < 100; i++) ASSERT_TRUE(FlashKv_Put32(&kv, 0x60, i));
    ASSERT_TRUE(FlashKv_Put32(&kv, 0x61, 4242u));
    ASSERT_TRUE(FlashKv_Compact(&kv));
    /* 2 живі ключі → 2 елементи у свіжому поколінні */
    ASSERT_EQ(FlashKv_FreeSlots(&kv), MOCK_PAGE_DWS - 2 - 2);
    uint32_t v = 0;
    ASSERT_TRUE(FlashKv_Get32(&kv, 0x60, &v));
    ASSERT_EQ(v, 99u);
    ASSERT_TRUE(FlashKv_Get32(&kv, 0x61, &v));
    ASSERT_EQ(v, 4242u);
}

TEST(test_compact_erases_old_generation) {
    fresh_mount();
    ASSERT_TRUE(FlashKv_Put32(&kv, 0x70, 1u));
    int erases_before = flash.erase_count[0];
    ASSERT_TRUE(FlashKv_Compact(&kv)); /* active 0 → 1 */
    ASSERT_EQ(flash.erase_count[0], erases_before + 1);
    /* і назад: ще один compact повертає на сторінку 0 */
    ASSERT_TRUE(FlashKv_Compact(&kv));
    uint32_t v = 0;
    ASSERT_TRUE(FlashKv_Get32(&kv, 0x70, &v));
    ASSERT_EQ(v, 1u);
}

/* ════════════════════════════════════════════════════════════════════
 * 3. POWER-CUT (інваріанти I1–I4)
 * ════════════════════════════════════════════════════════════════════ */
TEST(test_powercut_midcopy_old_page_authoritative) {
    fresh_mount();
    ASSERT_TRUE(FlashKv_Put32(&kv, 0x10, 111u));
    ASSERT_TRUE(FlashKv_Put32(&kv, 0x20, 222u));
    /* Смерть посеред переносу: header нової встигне, FINI — ні */
    flash.die_after_programs = 2; /* hdr + 1 елемент, далі темрява */
    ASSERT_FALSE(FlashKv_Compact(&kv));

    flash.die_after_programs = -1; /* живлення повернулось */
    FlashKv kv2;
    ASSERT_TRUE(FlashKv_Mount(&kv2, &mock_ops, &flash, MOCK_PAGE_DWS));
    uint32_t v = 0;
    ASSERT_TRUE(FlashKv_Get32(&kv2, 0x10, &v));
    ASSERT_EQ(v, 111u);
    ASSERT_TRUE(FlashKv_Get32(&kv2, 0x20, &v));
    ASSERT_EQ(v, 222u);
    /* недобудову прибрано → compact можна повторити */
    ASSERT_TRUE(FlashKv_Compact(&kv2));
    ASSERT_TRUE(FlashKv_Get32(&kv2, 0x20, &v));
    ASSERT_EQ(v, 222u);
}

TEST(test_powercut_after_fini_before_erase) {
    fresh_mount();
    ASSERT_TRUE(FlashKv_Put32(&kv, 0x33, 333u));
    /* Симуляція: FINI встиг, erase старої — ні → дві повні валідні.
     * Звіряємо вручну: компакт без останнього erase. */
    uint64_t snapshot[2][MOCK_PAGE_DWS];
    memcpy(snapshot, flash.mem, sizeof snapshot);
    ASSERT_TRUE(FlashKv_Compact(&kv));
    ASSERT_TRUE(FlashKv_Put32(&kv, 0x33, 334u)); /* новіше — лише на свіжій */
    /* повертаємо стару сторінку з могили — наче erase не відбувся */
    memcpy(flash.mem[0], snapshot[0], sizeof flash.mem[0]);
    const int e0 = flash.erase_count[0];

    FlashKv kv2;
    ASSERT_TRUE(FlashKv_Mount(&kv2, &mock_ops, &flash, MOCK_PAGE_DWS));
    uint32_t v = 0;
    ASSERT_TRUE(FlashKv_Get32(&kv2, 0x33, &v)); /* вища seq виграла */
    ASSERT_EQ(v, 334u);
    ASSERT_EQ(flash.erase_count[0], e0 + 1);     /* нижчу прибрано */
}

TEST(test_torn_record_skipped_scan_continues) {
    fresh_mount();
    ASSERT_TRUE(FlashKv_Put32(&kv, 0x11, 1u));
    /* Скид посеред запису лишив сміття з узгодженим ECC: старт ставить курсор ЗА ним,
     * і валідний запис після сміття читається */
    flash.mem[0][kv.write_idx] = 0x1234567890ABCDEFull;
    ASSERT_TRUE(FlashKv_Mount(&kv, &mock_ops, &flash, MOCK_PAGE_DWS));
    ASSERT_TRUE(FlashKv_Put32(&kv, 0x12, 2u));
    FlashKv kv2;
    ASSERT_TRUE(FlashKv_Mount(&kv2, &mock_ops, &flash, MOCK_PAGE_DWS));
    uint32_t v = 0;
    ASSERT_TRUE(FlashKv_Get32(&kv2, 0x11, &v));
    ASSERT_EQ(v, 1u);
    ASSERT_TRUE(FlashKv_Get32(&kv2, 0x12, &v));
    ASSERT_EQ(v, 2u);
}

TEST(test_powercut_during_put_record_invisible) {
    fresh_mount();
    ASSERT_TRUE(FlashKv_Put32(&kv, 0x21, 1u));
    flash.die_after_programs = 0; /* power-cut: запис не стався (dw = FF) */
    ASSERT_FALSE(FlashKv_Put32(&kv, 0x21, 2u));

    flash.die_after_programs = -1; /* живлення повернулось */
    FlashKv kv2;
    ASSERT_TRUE(FlashKv_Mount(&kv2, &mock_ops, &flash, MOCK_PAGE_DWS));
    uint32_t v = 0;
    ASSERT_TRUE(FlashKv_Get32(&kv2, 0x21, &v));
    ASSERT_EQ(v, 1u); /* попереднє покоління значення живе */
}

/* Відмова без скиду: dw лишився недописаним, і вдруге його не програмують. Курсор мусить піти далі —
 * інакше кожен наступний запис (межа лічильника кадрів, версія OTA) падав би сюди до самого скиду. */
TEST(test_failed_put_does_not_block_the_next_one) {
    fresh_mount();
    uint16_t at = kv.write_idx;
    flash.die_after_programs = 0;
    ASSERT_FALSE(FlashKv_Put32(&kv, 0x14, 1u));
    flash.die_after_programs = -1;
    flash.mem[0][at] = 0x0123456789ABCDEFull;  /* сміття недописаного dw */
    ASSERT_TRUE(FlashKv_Put32(&kv, 0x14, 2u));
    uint32_t v = 0;
    ASSERT_TRUE(FlashKv_Get32(&kv, 0x14, &v));
    ASSERT_EQ(v, 2u);
}

/* Дірка посередині — слід відмови чи обриву, що читається стертим. Старт не сміє стати на неї: усе новіше
 * за нею зникло б. */
TEST(test_a_hole_does_not_hide_newer_records) {
    fresh_mount();
    ASSERT_TRUE(FlashKv_Put32(&kv, 0x14, 1u));
    kv.write_idx++;
    ASSERT_TRUE(FlashKv_Put32(&kv, 0x14, 2u));
    uint16_t end = kv.write_idx;
    FlashKv kv2;
    ASSERT_TRUE(FlashKv_Mount(&kv2, &mock_ops, &flash, MOCK_PAGE_DWS));
    uint32_t v = 0;
    ASSERT_TRUE(FlashKv_Get32(&kv2, 0x14, &v));
    ASSERT_EQ(v, 2u);
    ASSERT_EQ(kv2.write_idx, end);
}

/* Dw, що читається стертим, а запису не бере, — і dw, що «прийняв», та записав інше: HAL_OK не доказ. */
TEST(test_put_checks_what_it_wrote_and_tries_the_next_slot) {
    fresh_mount();
    flash.ghost = kv.write_idx;
    ASSERT_TRUE(FlashKv_Put32(&kv, 0x14, 5u));
    flash.liar = kv.write_idx;
    ASSERT_TRUE(FlashKv_Put32(&kv, 0x14, 6u));
    FlashKv kv2;
    ASSERT_TRUE(FlashKv_Mount(&kv2, &mock_ops, &flash, MOCK_PAGE_DWS));
    uint32_t v = 0;
    ASSERT_TRUE(FlashKv_Get32(&kv2, 0x14, &v));
    ASSERT_EQ(v, 6u);
}

/* Одне хибне читання заголовка — не «перше життя» і не привід стати на стару сторінку. */
TEST(test_one_blind_header_read_costs_nothing) {
    uint32_t v = 0;
    FlashKv kv2;
    fresh_mount();
    ASSERT_TRUE(FlashKv_Put32(&kv, 0x14, 7u));
    flash.blind = 3;                            /* обидва заголовки раз прочитались нулем */
    ASSERT_TRUE(FlashKv_Mount(&kv2, &mock_ops, &flash, MOCK_PAGE_DWS));
    ASSERT_TRUE(FlashKv_Get32(&kv2, 0x14, &v));
    ASSERT_EQ(v, 7u);

    flash.erase_dead = 1;                       /* дві валідні сторінки: нова голова, стара не стерлась */
    ASSERT_TRUE(FlashKv_Compact(&kv2));
    ASSERT_TRUE(FlashKv_Put32(&kv2, 0x14, 8u));
    flash.blind = 3;
    ASSERT_TRUE(FlashKv_Mount(&kv, &mock_ops, &flash, MOCK_PAGE_DWS));
    ASSERT_TRUE(FlashKv_Get32(&kv, 0x14, &v));
    ASSERT_EQ(v, 8u);
}

/* Стара сторінка не стерлась: записи далі мусять іти туди, куди дивиться старт. */
TEST(test_dead_erase_after_compact_loses_no_later_record) {
    fresh_mount();
    ASSERT_TRUE(FlashKv_Put32(&kv, 0x14, 1u));
    flash.erase_dead = 1;
    ASSERT_TRUE(FlashKv_Compact(&kv));
    ASSERT_TRUE(FlashKv_Put32(&kv, 0x14, 2u));
    FlashKv kv2;
    ASSERT_TRUE(FlashKv_Mount(&kv2, &mock_ops, &flash, MOCK_PAGE_DWS)); /* і старт через неї не здається */
    uint32_t v = 0;
    ASSERT_TRUE(FlashKv_Get32(&kv2, 0x14, &v));
    ASSERT_EQ(v, 2u);
}

/* Заголовок ліг хибно, а оминути його наступним слотом, як запис, не можна: ущільнення стирає сторінку й пробує ще.
 * Не вдалось тричі — стара ціла. */
TEST(test_compact_retries_on_a_bad_header) {
    uint32_t v = 0;
    fresh_mount();
    ASSERT_TRUE(FlashKv_Put32(&kv, 0x11, 1u));
    ASSERT_TRUE(FlashKv_Compact(&kv));          /* голова — сторінка 1, далі будуємо на сторінці 0 */
    ASSERT_TRUE(FlashKv_Put32(&kv, 0x11, 2u));
    flash.liar = 0;                             /* перша спроба: SKV1 сторінки 0 ліг хибно */
    ASSERT_TRUE(FlashKv_Compact(&kv));
    ASSERT_EQ(kv.active, 0);
    ASSERT_TRUE(FlashKv_Get32(&kv, 0x11, &v));
    ASSERT_EQ(v, 2u);

    ASSERT_TRUE(FlashKv_Compact(&kv));
    flash.ghost = 1;                            /* FINI не лягає ніколи */
    ASSERT_FALSE(FlashKv_Compact(&kv));
    FlashKv kv2;
    ASSERT_TRUE(FlashKv_Mount(&kv2, &mock_ops, &flash, MOCK_PAGE_DWS));
    ASSERT_TRUE(FlashKv_Get32(&kv2, 0x11, &v));
    ASSERT_EQ(v, 2u);
}

/* [FW.70 · ARCH.28] Скид посеред програмування лишає dw, що на WL читається з ECC double
 * error і NMI; глю віддає його як 0 (common/flash_eccd.h). Нуль — ні запис, ні стерте. */
TEST(test_unreadable_record_skipped_cursor_moves_past) {
    fresh_mount();
    ASSERT_TRUE(FlashKv_Put32(&kv, 0x11, 1u));
    uint16_t torn = kv.write_idx;
    flash.mem[0][torn] = 0;                    /* обірваний Put32 */
    FlashKv kv2;
    ASSERT_TRUE(FlashKv_Mount(&kv2, &mock_ops, &flash, MOCK_PAGE_DWS));
    ASSERT_EQ(kv2.write_idx, torn + 1u);       /* курсор за нечитабельним, не на ньому */
    uint32_t v = 0;
    ASSERT_TRUE(FlashKv_Get32(&kv2, 0x11, &v));
    ASSERT_EQ(v, 1u);
    ASSERT_TRUE(FlashKv_Put32(&kv2, 0x12, 2u));
    ASSERT_EQ(flash.mem[0][torn], 0u);         /* поверх нечитабельного не писано */
    ASSERT_TRUE(FlashKv_Get32(&kv2, 0x12, &v));
    ASSERT_EQ(v, 2u);
}

TEST(test_unreadable_compact_fini_page_not_authoritative) {
    fresh_mount();
    ASSERT_TRUE(FlashKv_Put32(&kv, 0x11, 7u));
    flash.die_after_programs = 2;              /* компакт: заголовок і запис, FINI — ні */
    ASSERT_FALSE(FlashKv_Compact(&kv));
    flash.die_after_programs = -1;
    flash.mem[1][1] = 0;                       /* FINI обірвано посеред програмування */
    int e1 = flash.erase_count[1];
    FlashKv kv2;
    ASSERT_TRUE(FlashKv_Mount(&kv2, &mock_ops, &flash, MOCK_PAGE_DWS));
    ASSERT_EQ(kv2.active, 0);
    ASSERT_EQ(flash.erase_count[1], e1 + 1);   /* недобудову з нечитабельним FINI прибрано */
    uint32_t v = 0;
    ASSERT_TRUE(FlashKv_Get32(&kv2, 0x11, &v));
    ASSERT_EQ(v, 7u);
}

/* ════════════════════════════════════════════════════════════════════
 * 4. WEAR-видимість
 * ════════════════════════════════════════════════════════════════════ */
TEST(test_wear_one_erase_per_compact_per_page) {
    fresh_mount();
    ASSERT_TRUE(FlashKv_Put32(&kv, 0x55, 5u));
    int e0 = flash.erase_count[0], e1 = flash.erase_count[1];
    for (int i = 0; i < 10; i++) ASSERT_TRUE(FlashKv_Compact(&kv));
    /* 10 компактів = по 10 erase на кожну сторінку сумарно (ping-pong) */
    ASSERT_EQ((flash.erase_count[0] - e0) + (flash.erase_count[1] - e1), 10);
}

/* Справний старт не стирає й не пише, котра сторінка не була б головою: у Standby (FW.54) старт — кожне пробудження. */
TEST(test_wear_a_healthy_boot_costs_nothing) {
    fresh_mount();
    ASSERT_TRUE(FlashKv_Put32(&kv, 0x55, 5u));
    for (int head = 0; head < 2; head++) {
        const MockFlash before = flash;
        FlashKv kv2;
        ASSERT_TRUE(FlashKv_Mount(&kv2, &mock_ops, &flash, MOCK_PAGE_DWS));
        ASSERT_EQ(kv2.active, head);
        ASSERT_EQ(memcmp(&before, &flash, sizeof flash), 0);
        ASSERT_TRUE(FlashKv_Compact(&kv));
    }
}

/* ════════════════════════════════════════════════════════════════════
 * 6. [FW.2 TRL-7] FC high-water поверх KV (fc_hiwater.h, ключ 0x14)
 *
 * Інваріант I-HW: переданий FC строго менший за межу у Flash на момент
 * TX → floor після cold-boot не може повторити nonce. Дисципліна
 * викликача (КЕНОЗИС-advance, атомарний floor+advance на cold-boot) —
 * шапка fc_hiwater.h; тут вона прогоняється як сценарій.
 * ════════════════════════════════════════════════════════════════════ */
#include "../common/fc_hiwater.h"

TEST(test_fw2_load_empty_kv_no_floor) {
    fresh_mount();
    ASSERT_EQ(Fc_Hiwater_Load(&kv), 0u); /* нема якоря → HRNG-шлях */
}

TEST(test_fw2_advance_load_roundtrip) {
    fresh_mount();
    uint32_t cache = 0;
    ASSERT_TRUE(Fc_Hiwater_Advance(&kv, 1257u, &cache));
    ASSERT_EQ(cache, 1257u);
    ASSERT_EQ(Fc_Hiwater_Load(&kv), 1257u);
}

TEST(test_fw2_load_rejects_garbage) {
    /* Значення поза 24-bit вікном FC = сміття (не наше покоління запису)
     * → floor відсутній, без отруєння лічильника. */
    fresh_mount();
    ASSERT_TRUE(FlashKv_Put32(&kv, FW2_FC_KV_KEY_HIWATER,
                              FW2_FC_VALUE_MASK + 1u));
    ASSERT_EQ(Fc_Hiwater_Load(&kv), 0u);
    ASSERT_TRUE(FlashKv_Put32(&kv, FW2_FC_KV_KEY_HIWATER, 0u));
    ASSERT_EQ(Fc_Hiwater_Load(&kv), 0u);
}

TEST(test_fw2_should_advance_semantics) {
    /* Ключа ще нема (hiwater 0) → перший запис "час" завжди. */
    ASSERT_TRUE(Fc_Hiwater_Should_Advance(0u, 1u));
    /* Далеко від межі → спимо. */
    ASSERT_FALSE(Fc_Hiwater_Should_Advance(1000u, 100u));
    /* Рівно MARGIN до межі → вже час (включно). */
    ASSERT_TRUE(Fc_Hiwater_Should_Advance(1000u,
                                          1000u - FW2_FC_HIWATER_MARGIN));
    ASSERT_FALSE(Fc_Hiwater_Should_Advance(1000u,
                                           999u - FW2_FC_HIWATER_MARGIN));
}

TEST(test_fw2_target_clamps_at_ceiling_no_wear) {
    /* Біля стелі 24-bit межа клемпиться; повторний Advance на ту саму
     * стелю ідемпотентний — нуль зайвих program (epoch-край без wear). */
    fresh_mount();
    uint32_t cache = 0;
    uint32_t t = Fc_Hiwater_Target(FW2_FC_VALUE_MASK - 10u);
    ASSERT_EQ(t, FW2_FC_VALUE_MASK);
    ASSERT_TRUE(Fc_Hiwater_Advance(&kv, t, &cache));
    int programs_before = flash.program_count;
    ASSERT_TRUE(Fc_Hiwater_Advance(&kv, t, &cache)); /* no-op */
    ASSERT_EQ(flash.program_count, programs_before);
}

TEST(test_fw2_advance_fail_cache_untouched) {
    /* Мертвий program → Advance чесно відмовляє, кеш недоторканий —
     * cold-boot-викликач відкочується на HRNG-reseed, не на сирий floor. */
    fresh_mount();
    uint32_t cache = 0;
    ASSERT_TRUE(Fc_Hiwater_Advance(&kv, 500u, &cache));
    flash.die_after_programs = 0;
    ASSERT_FALSE(Fc_Hiwater_Advance(&kv, 756u, &cache));
    ASSERT_EQ(cache, 500u);
}

TEST(test_fw2_coldboot_floor_above_all_sent) {
    /* Життя вузла: reseed → сотні TX з КЕНОЗИС-advance за дисципліною →
     * смерть VBAT. Інваріант: floor у Flash > максимального переданого FC. */
    fresh_mount();
    uint32_t fc = 1000u;          /* HRNG-reseed першого втілення */
    uint32_t hiwater = Fc_Hiwater_Load(&kv); /* 0 — якоря ще нема */
    uint32_t max_sent = 0;
    for (int cycle = 0; cycle < 600; cycle++) {
        fc = (fc + 1u) & FW2_FC_VALUE_MASK;  /* TX циклу */
        max_sent = fc;
        /* КЕНОЗИС: проактивний advance із запасом MARGIN */
        if (Fc_Hiwater_Should_Advance(hiwater, fc + 1u)) {
            ASSERT_TRUE(Fc_Hiwater_Advance(&kv, Fc_Hiwater_Target(fc),
                                           &hiwater));
        }
        ASSERT_TRUE(fc < hiwater); /* I-HW тримається щоцикл */
    }
    /* VBAT-смерть → нове втілення монтує той самий Flash */
    ASSERT_TRUE(FlashKv_Mount(&kv, &mock_ops, &flash, MOCK_PAGE_DWS));
    uint32_t floor_fc = Fc_Hiwater_Load(&kv);
    ASSERT_TRUE(floor_fc > max_sent); /* повтор nonce неможливий */
}

TEST(test_fw2_double_coldboot_no_reuse) {
    /* Brownout одразу після brownout: floor застосовний лише разом з
     * НЕГАЙНИМ advance (атомарність) → другий cold-boot стартує вище
     * за все, що перше коротке втілення встигло передати. */
    fresh_mount();
    uint32_t cache = 0;
    ASSERT_TRUE(Fc_Hiwater_Advance(&kv, 1000u, &cache)); /* якір минулого */

    /* cold-boot #1: floor + атомарний advance, кілька TX, раптова смерть */
    ASSERT_TRUE(FlashKv_Mount(&kv, &mock_ops, &flash, MOCK_PAGE_DWS));
    uint32_t floor1 = Fc_Hiwater_Load(&kv);
    ASSERT_EQ(floor1, 1000u);
    uint32_t hiwater = floor1;
    ASSERT_TRUE(Fc_Hiwater_Advance(&kv, Fc_Hiwater_Target(floor1), &hiwater));
    uint32_t last_sent = floor1 + 3u; /* TX floor+1 .. floor+3 */

    /* cold-boot #2 */
    ASSERT_TRUE(FlashKv_Mount(&kv, &mock_ops, &flash, MOCK_PAGE_DWS));
    uint32_t floor2 = Fc_Hiwater_Load(&kv);
    ASSERT_TRUE(floor2 > last_sent); /* перший TX = floor2+1 — без повтору */
}

TEST(test_fw2_hiwater_survives_remount_and_compact) {
    fresh_mount();
    uint32_t cache = 0;
    ASSERT_TRUE(Fc_Hiwater_Advance(&kv, 4242u, &cache));
    ASSERT_TRUE(FlashKv_Compact(&kv));
    ASSERT_TRUE(FlashKv_Mount(&kv, &mock_ops, &flash, MOCK_PAGE_DWS));
    ASSERT_EQ(Fc_Hiwater_Load(&kv), 4242u);
}

/* ════════════════════════════════════════════════════════════════════
 * 7. [FW.20-S2 4/5] Журнал поколінь маяка (beacon_dedup.h, ключ 0x20)
 *
 * Anti-storm повного mesh-relay: ≤1 ретрансляція на покоління (unix_ts/900)
 * на Провідника. Один dw [gen:24|window:8] — пара gen↔window не розходиться
 * між двома записами конструкцією. Тут — persistence-банк; relay-сценарії
 * (auth=0 / пінг-понг / DUPLICATE) — test_soldier_logic.c.
 * ════════════════════════════════════════════════════════════════════ */
#include "../common/beacon_dedup.h"

TEST(test_fw20s2_dedup_load_empty_nothing_seen) {
    fresh_mount();
    BeaconDedup bd;
    Beacon_Dedup_Load(&kv, &bd);
    ASSERT_EQ(bd.gen_hi, 0u);
    ASSERT_FALSE(Beacon_Dedup_Seen(&bd, Beacon_Dedup_Gen(1714000000u)));
}

TEST(test_fw20s2_dedup_mark_persist_reload_roundtrip) {
    fresh_mount();
    uint32_t gen = Beacon_Dedup_Gen(1714000000u);
    BeaconDedup bd;
    Beacon_Dedup_Load(&kv, &bd);
    Beacon_Dedup_Mark(&bd, gen);
    ASSERT_TRUE(bd.dirty);
    ASSERT_TRUE(Beacon_Dedup_Persist(&kv, &bd));
    ASSERT_FALSE(bd.dirty);
    /* Нове втілення (cold-boot) бачить журнал */
    BeaconDedup bd2;
    Beacon_Dedup_Load(&kv, &bd2);
    ASSERT_EQ(bd2.gen_hi, gen);
    ASSERT_TRUE(Beacon_Dedup_Seen(&bd2, gen));
    ASSERT_FALSE(Beacon_Dedup_Seen(&bd2, gen + 1u));
}

TEST(test_fw20s2_dedup_window_slides_preserving_recent) {
    /* Mark G, потім G+3: вікно зсувається, G лишається видимим (біт 3),
     * G+1/G+2 — ні (не ретранслювались), G-5 — за вікном після зсуву. */
    fresh_mount();
    uint32_t g = Beacon_Dedup_Gen(1714000000u);
    BeaconDedup bd;
    Beacon_Dedup_Load(&kv, &bd);
    Beacon_Dedup_Mark(&bd, g);
    Beacon_Dedup_Mark(&bd, g + 3u);
    ASSERT_TRUE(Beacon_Dedup_Persist(&kv, &bd));
    BeaconDedup bd2;
    Beacon_Dedup_Load(&kv, &bd2);
    ASSERT_TRUE(Beacon_Dedup_Seen(&bd2, g + 3u));
    ASSERT_TRUE(Beacon_Dedup_Seen(&bd2, g));
    ASSERT_FALSE(Beacon_Dedup_Seen(&bd2, g + 1u));
    ASSERT_FALSE(Beacon_Dedup_Seen(&bd2, g + 2u));
    ASSERT_TRUE(Beacon_Dedup_Seen(&bd2, g - 5u)); /* делта 8 ≥ вікно → стале */
}

TEST(test_fw20s2_dedup_big_jump_resets_window) {
    /* Стрибок ≥ 8 поколінь (≥2 год тиші) — старі біти беззмістовні,
     * вікно починається з чистого аркуша + біт нового покоління. */
    fresh_mount();
    uint32_t g = Beacon_Dedup_Gen(1714000000u);
    BeaconDedup bd;
    Beacon_Dedup_Load(&kv, &bd);
    Beacon_Dedup_Mark(&bd, g);
    Beacon_Dedup_Mark(&bd, g + 12u);
    ASSERT_EQ(bd.window, 1u);
    ASSERT_EQ(bd.gen_hi, g + 12u);
    /* g тепер делта 12 ≥ вікно → «стале» = seen (не ретранслюємо) */
    ASSERT_TRUE(Beacon_Dedup_Seen(&bd, g));
    /* а g+5 (делта 7, ніколи не несли) — у вікні і чисте */
    ASSERT_FALSE(Beacon_Dedup_Seen(&bd, g + 5u));
}

TEST(test_fw20s2_dedup_clean_persist_no_wear) {
    /* Повторний Mark того самого покоління не бруднить стан → Persist
     * no-op без program (wear тільки за реальні зміни). */
    fresh_mount();
    uint32_t gen = Beacon_Dedup_Gen(1714000000u);
    BeaconDedup bd;
    Beacon_Dedup_Load(&kv, &bd);
    Beacon_Dedup_Mark(&bd, gen);
    ASSERT_TRUE(Beacon_Dedup_Persist(&kv, &bd));
    int programs_before = flash.program_count;
    Beacon_Dedup_Mark(&bd, gen); /* дубль — стан не змінився */
    ASSERT_FALSE(bd.dirty);
    ASSERT_TRUE(Beacon_Dedup_Persist(&kv, &bd));
    ASSERT_EQ(flash.program_count, programs_before);
}

TEST(test_fw20s2_dedup_persist_fail_ram_still_dedups) {
    /* Мертвий program → Persist чесно відмовляє, dirty лишається, але
     * RAM-копія тримає дедуп до сну; оживлений Flash доганяє наступним
     * КЕНОЗИСОМ. */
    fresh_mount();
    uint32_t gen = Beacon_Dedup_Gen(1714000000u);
    BeaconDedup bd;
    Beacon_Dedup_Load(&kv, &bd);
    Beacon_Dedup_Mark(&bd, gen);
    flash.die_after_programs = 0;
    ASSERT_FALSE(Beacon_Dedup_Persist(&kv, &bd));
    ASSERT_TRUE(bd.dirty);
    ASSERT_TRUE(Beacon_Dedup_Seen(&bd, gen)); /* RAM-дедуп живий */
    flash.die_after_programs = -1;
    ASSERT_TRUE(Beacon_Dedup_Persist(&kv, &bd));
    BeaconDedup bd2;
    Beacon_Dedup_Load(&kv, &bd2);
    ASSERT_TRUE(Beacon_Dedup_Seen(&bd2, gen));
}

TEST(test_fw20s2_dedup_load_rejects_garbage) {
    /* gen=0 із ненульовим вікном — не наше покоління запису → порожній
     * журнал (перший маяк піде в ефір, шторм-ризик нульовий). */
    fresh_mount();
    ASSERT_TRUE(FlashKv_Put32(&kv, FW20_DEDUP_KV_KEY, 0x000000ABu));
    BeaconDedup bd;
    Beacon_Dedup_Load(&kv, &bd);
    ASSERT_EQ(bd.gen_hi, 0u);
    ASSERT_FALSE(Beacon_Dedup_Seen(&bd, Beacon_Dedup_Gen(1714000000u)));
}

TEST(test_fw20s2_dedup_survives_remount_and_compact) {
    fresh_mount();
    uint32_t gen = Beacon_Dedup_Gen(1714000000u);
    BeaconDedup bd;
    Beacon_Dedup_Load(&kv, &bd);
    Beacon_Dedup_Mark(&bd, gen);
    ASSERT_TRUE(Beacon_Dedup_Persist(&kv, &bd));
    ASSERT_TRUE(FlashKv_Compact(&kv));
    ASSERT_TRUE(FlashKv_Mount(&kv, &mock_ops, &flash, MOCK_PAGE_DWS));
    BeaconDedup bd2;
    Beacon_Dedup_Load(&kv, &bd2);
    ASSERT_TRUE(Beacon_Dedup_Seen(&bd2, gen));
}

/* ════════════════════════════════════════════════════════════════════
 * 8. [SEC.20] OTA anti-rollback high-water поверх KV (ключ 0x15)
 *
 * dual-gate доводить справжність образу, приплив — свіжість. Приплив мусить
 * пережити повну смерть живлення (на відміну від RTC), інакше replay старої
 * версії проходив би щозими. Дисципліна викликача (Write→Commit, degraded-
 * allow при !mounted) — шапка ota_antirollback.h.
 * ════════════════════════════════════════════════════════════════════ */
#include "../common/ota_antirollback.h"

/* ════════════════════════════════════════════════════════════════════
 * [FW.17] ОБРАЗ ЖУРНАЛУ, ЯКИЙ ПИШЕ КОНВЕЄР ПРИ RE-PROVISION (⚖️ 2026-09-28,
 * 03_05 §3.8). Golden-пін обабіч: ці чотири doubleword'и видає Ruby-будівник
 * `FactoryFlashing::FlashKvImage.dws(ota_hiwater: 0x2A)` — його спека пінить ті
 * самі числа. Тут доводимо, що справжній flash_kv.c цей образ МОНТУЄ і що образ
 * дорівнює журналу, який прошивка лишила б сама («перше життя» + Put32).
 * ════════════════════════════════════════════════════════════════════ */
#define FW17_GOLDEN_HIWATER 0x2Au
#define FW17_GOLDEN_DWS 4u
static const uint64_t FW17_GOLDEN_IMAGE[FW17_GOLDEN_DWS] = {
    0x534B56310001FDE5ull, /* SKV1 | seq 1 | crc */
    0x46494E4900010F2Eull, /* FINI | seq 1 | crc */
    0x0000002A15A556DEull, /* 0x15 = 42 | flags A5 | crc */
    0x0000000114A513D8ull, /* [SEC.41] 0x14 = 1 — якір FC: старт біля нуля, не з HRNG */
};
#define FW17_KV_KEY_VERSION_TEST 0x13u /* main.c: FW17_KV_KEY_VERSION */
#define SEC41_FC_KV_KEY_TEST     0x14u /* fc_hiwater.h: FW2_FC_KV_KEY_HIWATER */

static void load_factory_image(void)
{
    mock_init(&flash); /* обидві сторінки стерто — `-e 122 123` */
    for (unsigned i = 0; i < FW17_GOLDEN_DWS; i++) flash.mem[0][i] = FW17_GOLDEN_IMAGE[i];
}

TEST(test_fw17_factory_journal_mounts_with_ota_hiwater_and_fc_floor) {
    load_factory_image();
    ASSERT_TRUE(FlashKv_Mount(&kv, &mock_ops, &flash, MOCK_PAGE_DWS));
    uint32_t v = 0;
    ASSERT_TRUE(FlashKv_Get32(&kv, SEC20_OTA_VER_KV_KEY, &v));
    ASSERT_EQ(v, FW17_GOLDEN_HIWATER);
    ASSERT_FALSE(FlashKv_Get32(&kv, FW17_KV_KEY_VERSION_TEST, &v)); /* версії ратчета немає → v = 0, корінь K0_e */
    ASSERT_TRUE(FlashKv_Get32(&kv, SEC41_FC_KV_KEY_TEST, &v));      /* якір FC — 1: перший TX = FC 2 */
    ASSERT_EQ(v, 1u);
    ASSERT_EQ(FlashKv_FreeSlots(&kv), MOCK_PAGE_DWS - FW17_GOLDEN_DWS);
    ASSERT_FALSE(Ota_Version_Is_Fresh(&kv, 1, FW17_GOLDEN_HIWATER));      /* повтор OTA кластера — ні */
    ASSERT_TRUE(Ota_Version_Is_Fresh(&kv, 1, FW17_GOLDEN_HIWATER + 1u));  /* наступна кампанія — так */
}

/* [FW.2 I-HW] Сторожа межі перед пакуванням (Fc_Hiwater_Guard): вузол як послідовність пробуджень.
 * Журнал, межа і сторожа — справжні; порядок кроків повторює main.c (старт → сторожа → кадр → КЕНОЗИС),
 * а місця виклику тримає awk-пін цілі `soldier`. ram_dies = 1 — Standby: кеш межі щоразу з Flash.
 * Оракул — сам Flash: біт кадру мусить дорівнювати «кадр пішов поза межею, що лежить у журналі». */
typedef struct {
    uint32_t fc, cache;
    uint8_t  mounted, ram_dies;
    int      flagged, above, lies;
} FcNode;
static void fc_boot(FcNode *n) {
    memset(&kv, 0, sizeof kv);                                                     /* скид: .bss у нулях */
    n->mounted = (uint8_t)FlashKv_Mount(&kv, &mock_ops, &flash, MOCK_PAGE_DWS);
    n->cache = n->mounted ? Fc_Hiwater_Load(&kv) : 0u;
}
static void fc_wake(FcNode *n) {
    if (n->ram_dies) fc_boot(n);
    const uint8_t bit = Fc_Hiwater_Guard(&kv, n->mounted, n->fc + 1u, &n->cache);
    n->fc++;                                                                       /* TX */
    const int above = n->fc >= (n->mounted ? Fc_Hiwater_Load(&kv) : 0u);
    n->flagged += bit;
    n->above += above;
    n->lies += (bit != above);
    if (n->mounted && Fc_Hiwater_Should_Advance(n->cache, n->fc + 1u))
        (void)Fc_Hiwater_Advance(&kv, Fc_Hiwater_Target(n->fc), &n->cache);
    if (n->mounted && FlashKv_NeedsCompact(&kv, 8)) (void)FlashKv_Compact(&kv);
}
/* Прогін: journal 1 — заводський (0x14 = 1), 0 — чисті сторінки; Flash мертвий на кадрах [dead_from, dead_to). */
static FcNode fc_life(uint8_t ram_dies, int journal, uint32_t dr15, int frames, int dead_from, int dead_to) {
    if (journal) load_factory_image(); else mock_init(&flash);
    FcNode n = { .fc = dr15, .ram_dies = ram_dies };
    for (int i = 0; i < frames; i++) {
        flash.die_after_programs = (i >= dead_from && i < dead_to) ? 0 : -1;
        if (i == 0) fc_boot(&n);
        fc_wake(&n);
    }
    return n;
}

TEST(test_fw2_guard_healthy_node_never_cries) {
    for (uint8_t standby = 0; standby < 2; standby++) {
        FcNode n = fc_life(standby, 1, 0u, 5000, 0, 0);
        ASSERT_EQ(n.lies, 0);
        ASSERT_EQ(n.flagged, 0);
        /* Чиста сторінка, якоря ще немає: сторожа ставить межу ДО першого кадру. */
        n = fc_life(standby, 0, 777000u, 300, 0, 0);
        ASSERT_EQ(n.lies, 0);
        ASSERT_EQ(n.flagged, 0);
        /* Re-provision: журнал свіжий, а DR15 живий — справний вузол, не тривога. */
        n = fc_life(standby, 1, 5000u, 1000, 0, 0);
        ASSERT_EQ(n.lies, 0);
        ASSERT_EQ(n.flagged, 0);
    }
}

TEST(test_fw2_guard_flags_every_frame_past_the_boundary) {
    for (uint8_t standby = 0; standby < 2; standby++) {
        FcNode n = fc_life(standby, 1, 0u, 1000, 100, 1000);       /* журнал перестав писати */
        ASSERT_EQ(n.lies, 0);
        ASSERT_EQ(n.flagged, 744);                                 /* від межі 257 і далі — кожен */
        n = fc_life(standby, 0, 0u, 1000, 0, 1000);                /* журнал не змонтовано зовсім */
        ASSERT_EQ(n.mounted, 0);
        ASSERT_EQ(n.lies, 0);
        ASSERT_EQ(n.flagged, 1000);
    }
}

/* Монтування не вдалось, а далі Flash пише. Кричить саме незмонтований журнал, не відмова запису: без
 * перевірки mounted сторожа поклала б межу на місце заголовка сторінки й замовкла. У Standby журнал монтує
 * наступний старт. */
TEST(test_fw2_guard_unmounted_journal_cries_and_is_not_written) {
    FcNode n = fc_life(0, 0, 0u, 1000, 0, 1);
    ASSERT_EQ(n.mounted, 0);
    ASSERT_EQ(n.flagged, 1000);
    ASSERT_EQ(flash.program_count, 0);
    n = fc_life(1, 0, 0u, 1000, 0, 1);
    ASSERT_EQ(n.flagged, 1);
    ASSERT_EQ(n.lies, 0);
}

TEST(test_fw2_guard_falls_silent_once_the_flash_writes_again) {
    for (uint8_t standby = 0; standby < 2; standby++) {
        /* Перше пробудження живої Flash може ще кричати, і по правді: провали спалили слоти сторінки, а
         * ущільнює її лише КЕНОЗИС. Далі — тиша: прапорець не залипає. */
        FcNode n = fc_life(standby, 1, 0u, 401, 100, 400);
        const int cried = n.flagged;
        ASSERT_TRUE(cried >= 144);
        for (int i = 0; i < 600; i++) fc_wake(&n);
        ASSERT_EQ(n.flagged, cried);
        ASSERT_EQ(n.lies, 0);
    }
}

TEST(test_fw2_guard_at_the_epoch_edge_spends_no_flash) {
    load_factory_image();
    FcNode n = { .fc = 0u };
    fc_boot(&n);
    ASSERT_TRUE(Fc_Hiwater_Advance(&kv, FW2_FC_VALUE_MASK, &n.cache));
    const int programs = flash.program_count;
    ASSERT_EQ(Fc_Hiwater_Guard(&kv, n.mounted, FW2_FC_VALUE_MASK + 1u, &n.cache), 0); /* простір вичерпано: TX відмовить сам */
    ASSERT_EQ(flash.program_count, programs);
}

TEST(test_fw17_factory_journal_equals_firmware_first_life) {
    /* Образ ≡ те, що прошивка сама лишає на чистому флеші після Put32(0x15) + Put32(0x14, 1). */
    fresh_mount();
    ASSERT_TRUE(FlashKv_Put32(&kv, SEC20_OTA_VER_KV_KEY, FW17_GOLDEN_HIWATER));
    ASSERT_TRUE(FlashKv_Put32(&kv, SEC41_FC_KV_KEY_TEST, 1u));
    for (unsigned i = 0; i < FW17_GOLDEN_DWS; i++) ASSERT_TRUE(flash.mem[0][i] == FW17_GOLDEN_IMAGE[i]);
    ASSERT_TRUE(flash.mem[0][FW17_GOLDEN_DWS] == 0xFFFFFFFFFFFFFFFFull);
    for (unsigned i = 0; i < MOCK_PAGE_DWS; i++) ASSERT_TRUE(flash.mem[1][i] == 0xFFFFFFFFFFFFFFFFull);
}

TEST(test_fw17_factory_journal_loses_to_unerased_sibling) {
    /* Чому конвеєр стирає ОБИДВІ сторінки: вціліла сусідка з вищою seq виграє
     * Mount, і стара версія ратчета воскресає — вузол деривував би ratchet^v(K0_e). */
    mock_init(&flash);
    ASSERT_TRUE(FlashKv_Mount(&kv, &mock_ops, &flash, MOCK_PAGE_DWS));
    ASSERT_TRUE(FlashKv_Put32(&kv, FW17_KV_KEY_VERSION_TEST, 3u));
    ASSERT_TRUE(FlashKv_Compact(&kv)); /* журнал старого життя живе на сторінці 1, seq 2 */
    for (unsigned i = 0; i < FW17_GOLDEN_DWS; i++) flash.mem[0][i] = FW17_GOLDEN_IMAGE[i]; /* образ БЕЗ стирання сторінки 1 */
    ASSERT_TRUE(FlashKv_Mount(&kv, &mock_ops, &flash, MOCK_PAGE_DWS));
    uint32_t v = 0;
    ASSERT_TRUE(FlashKv_Get32(&kv, FW17_KV_KEY_VERSION_TEST, &v));
    ASSERT_EQ(v, 3u);
}

TEST(test_sec20_first_ota_any_version_fresh) {
    /* Ключа ще нема (перший OTA) → будь-яка версія > 0 свіжа. */
    fresh_mount();
    ASSERT_TRUE(Ota_Version_Is_Fresh(&kv, 1, 5u));
    ASSERT_TRUE(Ota_Version_Is_Fresh(&kv, 1, 1u));
    ASSERT_EQ(Ota_Version_Load(&kv), 0u);
}

TEST(test_sec20_commit_then_replay_and_downgrade_rejected) {
    /* Ядро: застосована версія → той самий (replay) і нижчий (downgrade)
     * образ відкидаються, лише строго вищий свіжий. */
    fresh_mount();
    ASSERT_TRUE(Ota_Version_Is_Fresh(&kv, 1, 9u));
    Ota_Version_Commit(&kv, 1, 9u);
    ASSERT_FALSE(Ota_Version_Is_Fresh(&kv, 1, 9u)); /* replay */
    ASSERT_FALSE(Ota_Version_Is_Fresh(&kv, 1, 4u)); /* downgrade */
    ASSERT_TRUE(Ota_Version_Is_Fresh(&kv, 1, 10u)); /* свіжий */
}

TEST(test_sec20_hiwater_survives_vbat_loss) {
    /* Приплив переживає повну смерть живлення — на відміну від RTC-слота,
     * що обнулявся б щозими й пускав перший же replay. */
    fresh_mount();
    Ota_Version_Commit(&kv, 1, 42u);
    FlashKv kv2;
    ASSERT_TRUE(FlashKv_Mount(&kv2, &mock_ops, &flash, MOCK_PAGE_DWS));
    ASSERT_EQ(Ota_Version_Load(&kv2), 42u);
    ASSERT_FALSE(Ota_Version_Is_Fresh(&kv2, 1, 42u)); /* replay після ребуту */
    ASSERT_FALSE(Ota_Version_Is_Fresh(&kv2, 1, 40u)); /* downgrade після ребуту */
    ASSERT_TRUE(Ota_Version_Is_Fresh(&kv2, 1, 43u));
}

TEST(test_sec20_degraded_unmounted_allows) {
    /* KV не змонтований (Flash мертвий) → degraded-allow: оновлення дорожче
     * за теоретичний replay на вже-мертвому Flash (дзеркало fc_hiwater). */
    fresh_mount();
    ASSERT_TRUE(Ota_Version_Is_Fresh(&kv, 0, 1u));
    ASSERT_TRUE(Ota_Version_Is_Fresh(&kv, 0, 0u));
    const int programs = flash.program_count;
    Ota_Version_Commit(&kv, 0, 5u);
    ASSERT_EQ(flash.program_count, programs); /* no-op: у незмонтований журнал не пишемо */
}

TEST(test_sec20_heal_only_raises) {
    /* Живлення зникло між записом сторінки й Commit: старт підтягує приплив до версії сторінки,
     * нижча й рівна його не чіпають (і зайвого dw не пишуть), без KV — no-op. */
    fresh_mount();
    Ota_Version_Heal(&kv, 1, 7u);
    ASSERT_EQ(Ota_Version_Load(&kv), 7u);
    ASSERT_FALSE(Ota_Version_Is_Fresh(&kv, 1, 7u)); /* повтор тієї ж кампанії — ні */
    MockFlash before = flash;
    Ota_Version_Heal(&kv, 1, 7u);
    Ota_Version_Heal(&kv, 1, 3u);
    ASSERT_EQ(Ota_Version_Load(&kv), 7u);
    ASSERT_EQ(memcmp(&before.mem, &flash.mem, sizeof flash.mem), 0);
    Ota_Version_Heal(&kv, 0, 99u);
    ASSERT_EQ(Ota_Version_Load(&kv), 7u);
}

TEST(test_sec20_hiwater_survives_compact) {
    /* Приплив живе через compact (перенос живих ключів на нову сторінку). */
    fresh_mount();
    Ota_Version_Commit(&kv, 1, 77u);
    ASSERT_TRUE(FlashKv_Compact(&kv));
    ASSERT_TRUE(FlashKv_Mount(&kv, &mock_ops, &flash, MOCK_PAGE_DWS));
    ASSERT_EQ(Ota_Version_Load(&kv), 77u);
}

/* ════════════════════════════════════════════════════════════════════ */
int main(void)
{
    printf("════════════════════════════════════════════════════════════════════\n");
    printf("  [ARCH.28/FW.54] Flash-KV журнал — host (RAM-мок + power-cut)\n");
    printf("════════════════════════════════════════════════════════════════════\n");

    printf("\n— Mount + базовий цикл —\n");
    RUN(test_mount_blank_formats);
    RUN(test_put_get_roundtrip);
    RUN(test_update_latest_wins);
    RUN(test_key_bounds_rejected);
    RUN(test_persistence_across_remount);

    printf("\n— Full + compact —\n");
    RUN(test_full_page_rejects_put);
    RUN(test_remount_full_page_scans_to_end);
    RUN(test_compact_collapses_duplicates);
    RUN(test_compact_erases_old_generation);

    printf("\n— Power-cut (I1–I4) —\n");
    RUN(test_powercut_midcopy_old_page_authoritative);
    RUN(test_powercut_after_fini_before_erase);
    RUN(test_torn_record_skipped_scan_continues);
    RUN(test_powercut_during_put_record_invisible);
    RUN(test_failed_put_does_not_block_the_next_one);
    RUN(test_a_hole_does_not_hide_newer_records);
    RUN(test_put_checks_what_it_wrote_and_tries_the_next_slot);
    RUN(test_one_blind_header_read_costs_nothing);
    RUN(test_dead_erase_after_compact_loses_no_later_record);
    RUN(test_compact_retries_on_a_bad_header);
    RUN(test_unreadable_record_skipped_cursor_moves_past);
    RUN(test_unreadable_compact_fini_page_not_authoritative);

    printf("\n— Wear —\n");
    RUN(test_wear_one_erase_per_compact_per_page);
    RUN(test_wear_a_healthy_boot_costs_nothing);

    printf("\n— [FW.2 TRL-7] FC high-water поверх KV (0x14) —\n");
    RUN(test_fw2_load_empty_kv_no_floor);
    RUN(test_fw2_advance_load_roundtrip);
    RUN(test_fw2_load_rejects_garbage);
    RUN(test_fw2_should_advance_semantics);
    RUN(test_fw2_target_clamps_at_ceiling_no_wear);
    RUN(test_fw2_advance_fail_cache_untouched);
    RUN(test_fw2_coldboot_floor_above_all_sent);
    RUN(test_fw2_double_coldboot_no_reuse);
    RUN(test_fw2_hiwater_survives_remount_and_compact);

    printf("\n— [FW.20-S2 4/5] Журнал поколінь маяка поверх KV (0x20) —\n");
    RUN(test_fw20s2_dedup_load_empty_nothing_seen);
    RUN(test_fw20s2_dedup_mark_persist_reload_roundtrip);
    RUN(test_fw20s2_dedup_window_slides_preserving_recent);
    RUN(test_fw20s2_dedup_big_jump_resets_window);
    RUN(test_fw20s2_dedup_clean_persist_no_wear);
    RUN(test_fw20s2_dedup_persist_fail_ram_still_dedups);
    RUN(test_fw20s2_dedup_load_rejects_garbage);
    RUN(test_fw20s2_dedup_survives_remount_and_compact);

    printf("\n— [SEC.20] OTA anti-rollback high-water поверх KV (0x15) —\n");
    RUN(test_sec20_first_ota_any_version_fresh);
    RUN(test_sec20_commit_then_replay_and_downgrade_rejected);
    RUN(test_sec20_hiwater_survives_vbat_loss);
    RUN(test_sec20_degraded_unmounted_allows);
    RUN(test_sec20_heal_only_raises);
    RUN(test_sec20_hiwater_survives_compact);
    RUN(test_fw17_factory_journal_mounts_with_ota_hiwater_and_fc_floor);
    RUN(test_fw17_factory_journal_equals_firmware_first_life);
    RUN(test_fw17_factory_journal_loses_to_unerased_sibling);

    printf("\n— [FW.2 I-HW] Сторожа межі перед пакуванням —\n");
    RUN(test_fw2_guard_healthy_node_never_cries);
    RUN(test_fw2_guard_flags_every_frame_past_the_boundary);
    RUN(test_fw2_guard_unmounted_journal_cries_and_is_not_written);
    RUN(test_fw2_guard_falls_silent_once_the_flash_writes_again);
    RUN(test_fw2_guard_at_the_epoch_edge_spends_no_flash);

    printf("\n════════════════════════════════════════════════════════════════════\n");
    printf("Passed: %d, Failed: %d\n", tests_passed, tests_failed);
    return tests_failed == 0 ? 0 : 1;
}
