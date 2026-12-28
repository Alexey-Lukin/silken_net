// SPDX-License-Identifier: AGPL-3.0-or-later
/*
 * test_flash_ring.c — [ARCH.35] sector-ring W25Q32 (host).
 *
 * Мок — RAM з чесною NOR-семантикою (program лише 1→0, erase сектором)
 * + fault-injection двох родів: program/erase «гинуть» на k-тому виклику —
 * power-cut посеред операції — і погане місце назавжди: комірка, що застрягла
 * на своєму значенні, адреса, яку чип відмовляється писати, сектор, що не
 * стирається. Ring 4-секторний (параметр mount'а), щоб wrap/drop
 * ганялись швидко; геометрія слота/бітмапів — бойова.
 *
 * Build: make -C firmware/test flash_ring
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>

#include "../common/flash_ring.h"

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
 * RAM-мок NOR (4 сектори вистачає на всі сценарії)
 * ════════════════════════════════════════════════════════════════════ */
#define MOCK_SECTORS 4u
#define MOCK_CHIP    16u /* більше, ніж секторів, які голова переступає поспіль */

static uint32_t mock_reads;

typedef struct {
    uint8_t mem[MOCK_CHIP * FLASH_RING_SECTOR_SIZE];
    int     fail_program_after; /* -1 = вимкнено; 0 = наступний гине */
    uint32_t torn_bytes;        /* скільки байтів програми, що гине, встигло лягти */
    int     fail_erase_after;
    uint32_t torn_erase_off;    /* стирання, що гине, встигло підняти в 0xFF лише */
    uint32_t torn_erase_len;    /* ці байти сектора, решта лишилась старою */
    int64_t stuck_addr;         /* -1 = немає; комірка завжди читається stuck_val */
    uint8_t stuck_val;
    int64_t refuse_addr;        /* -1 = немає; програму, що її торкається, чип відмовляє */
    int     refuse_erase;       /* -1 = немає; стирання цього сектора чип відмовляє */
    int     frozen_sector;      /* -1 = немає; приймає команди, а вмісту не міняє */
    int     refused_ops;
    int     lie_after;          /* -1 = немає; операція з цим номером збреше раз, як каже lie */
    int     lie;                /* LIE_* */
    int     read_only;          /* чип читає, а писати відмовляється */
    int     mute_left;          /* скільки операцій чип іще мовчить */
} MockFlash;
#define LIE_NOT_DONE 0          /* «ні», і справді не зроблено */
#define LIE_DONE     1          /* зроблено, а відповідь — «ні» */
#define LIE_READ     2          /* зірвалось читання */
#define LIE_MUTE     3          /* зроблено, і чип замовк на кілька операцій */

static int lies_now(MockFlash *m, int is_read)
{
    if (m->lie == LIE_MUTE) {
        if (m->lie_after > 0 && !is_read) m->lie_after--;
        if (m->lie_after == 0 && !is_read) { m->lie_after = -1; m->mute_left = 4; return 1; }
        return 0;
    }
    if (m->lie_after < 0 || (m->lie == LIE_READ) != is_read) return 0;
    return m->lie_after-- == 0;
}

static int mock_read(void *io, uint32_t addr, uint8_t *buf, uint32_t len)
{
    MockFlash *m = (MockFlash *)io;
    if (m->mute_left > 0) { m->mute_left--; return 0; }
    if (lies_now(m, 1)) return 0;
    mock_reads++;
    memcpy(buf, m->mem + addr, len);
    if (m->stuck_addr >= addr && m->stuck_addr < (int64_t)addr + len) buf[m->stuck_addr - addr] = m->stuck_val;
    return 1;
}

static int mock_program(void *io, uint32_t addr, const uint8_t *buf, uint32_t len)
{
    MockFlash *m = (MockFlash *)io;
    int cut = (m->fail_program_after == 0);
    if (m->mute_left > 0) { m->mute_left--; return 0; }
    const int lie = lies_now(m, 0);
    if (m->read_only || (lie && m->lie == LIE_NOT_DONE)) return 0;
    if (m->refuse_addr >= addr && m->refuse_addr < (int64_t)addr + len) { m->refused_ops++; return 0; }
    if (m->frozen_sector == (int)(addr / FLASH_RING_SECTOR_SIZE)) return 1;
    if (cut && len > m->torn_bytes) len = m->torn_bytes;
    if (m->fail_program_after > 0) m->fail_program_after--;
    for (uint32_t i = 0; i < len; i++) m->mem[addr + i] &= buf[i]; /* NOR 1→0 */
    return !cut && !lie;
}

static int mock_erase(void *io, uint16_t sector)
{
    MockFlash *m = (MockFlash *)io;
    if (m->mute_left > 0) { m->mute_left--; return 0; }
    const int lie = lies_now(m, 0);
    if (m->read_only || (lie && m->lie == LIE_NOT_DONE)) return 0;
    if (m->refuse_erase == (int)sector) { m->refused_ops++; return 0; }
    if (m->frozen_sector == (int)sector) return 1;
    if (m->fail_erase_after == 0) {
        memset(m->mem + (uint32_t)sector * FLASH_RING_SECTOR_SIZE + m->torn_erase_off, 0xFF,
               m->torn_erase_len);
        return 0;
    }
    if (m->fail_erase_after > 0) m->fail_erase_after--;
    memset(m->mem + (uint32_t)sector * FLASH_RING_SECTOR_SIZE, 0xFF,
           FLASH_RING_SECTOR_SIZE);
    return !lie;
}

static const FlashRingOps mock_ops = { mock_read, mock_program, mock_erase };

static void mock_init(MockFlash *m)
{
    memset(m->mem, 0xFF, sizeof(m->mem)); /* цілинний/стертий флеш */
    m->fail_program_after = -1;
    m->torn_bytes         = 0;
    m->fail_erase_after   = -1;
    m->torn_erase_off     = 0;
    m->torn_erase_len     = 0;
    m->stuck_addr         = -1;
    m->stuck_val          = 0;
    m->refuse_addr        = -1;
    m->refuse_erase       = -1;
    m->frozen_sector      = -1;
    m->refused_ops        = 0;
    m->lie_after          = -1;
    m->lie                = LIE_NOT_DONE;
    m->read_only          = 0;
    m->mute_left          = 0;
}

/* Детермінований запис: усі байти = f(seed). */
static void make_rec(uint8_t rec[FLASH_RING_RECORD_SIZE], uint8_t seed)
{
    for (uint8_t i = 0; i < FLASH_RING_RECORD_SIZE; i++)
        rec[i] = (uint8_t)(seed ^ (i * 7u));
}

#define ASSERT_REC(r, idx, seed) do { \
    uint8_t _got[FLASH_RING_RECORD_SIZE], _exp[FLASH_RING_RECORD_SIZE]; \
    ASSERT_TRUE(FlashRing_Read_Tail((r), (idx), _got)); \
    make_rec(_exp, (seed)); \
    ASSERT_EQ(memcmp(_got, _exp, FLASH_RING_RECORD_SIZE), 0); \
} while(0)

/* ════════════════════════════════════════════════════════════════════
 * 1. Базові: mount цілини, append/read roundtrip
 * ════════════════════════════════════════════════════════════════════ */
TEST(test_mount_virgin_is_empty) {
    MockFlash m; mock_init(&m);
    FlashRing r;
    ASSERT_TRUE(FlashRing_Mount(&r, &mock_ops, &m, MOCK_SECTORS));
    ASSERT_EQ(FlashRing_Count(&r), 0);
}

TEST(test_append_read_roundtrip_fifo) {
    MockFlash m; mock_init(&m);
    FlashRing r;
    ASSERT_TRUE(FlashRing_Mount(&r, &mock_ops, &m, MOCK_SECTORS));
    uint8_t rec[FLASH_RING_RECORD_SIZE];
    for (uint8_t i = 0; i < 10; i++) {
        make_rec(rec, i);
        ASSERT_TRUE(FlashRing_Append(&r, rec));
    }
    ASSERT_EQ(FlashRing_Count(&r), 10);
    ASSERT_REC(&r, 0, 0); /* FIFO: 0 = найстаріший */
    ASSERT_REC(&r, 9, 9);
}

/* ════════════════════════════════════════════════════════════════════
 * 2. Mount-scan відновлює стан (замість RTC-покажчиків з ескізу)
 * ════════════════════════════════════════════════════════════════════ */
TEST(test_remount_recovers_pointers_and_count) {
    MockFlash m; mock_init(&m);
    FlashRing r;
    ASSERT_TRUE(FlashRing_Mount(&r, &mock_ops, &m, MOCK_SECTORS));
    uint8_t rec[FLASH_RING_RECORD_SIZE];
    /* 200 записів = перетин межі сектора. */
    for (uint16_t i = 0; i < 200; i++) {
        make_rec(rec, (uint8_t)i);
        ASSERT_TRUE(FlashRing_Append(&r, rec));
    }
    FlashRing r2;
    ASSERT_TRUE(FlashRing_Mount(&r2, &mock_ops, &m, MOCK_SECTORS));
    ASSERT_EQ(FlashRing_Count(&r2), 200);
    ASSERT_EQ(r2.head_sector, r.head_sector);
    ASSERT_EQ(r2.head_slot, r.head_slot);
    ASSERT_EQ(r2.tail_sector, r.tail_sector);
    ASSERT_EQ(r2.tail_slot, r.tail_slot);
    ASSERT_REC(&r2, 0, 0);
    ASSERT_REC(&r2, 199, (uint8_t)199);
}

TEST(test_sector_rollover_increments_generation) {
    MockFlash m; mock_init(&m);
    FlashRing r;
    ASSERT_TRUE(FlashRing_Mount(&r, &mock_ops, &m, MOCK_SECTORS));
    uint8_t rec[FLASH_RING_RECORD_SIZE];
    make_rec(rec, 1);
    for (uint16_t i = 0; i <= FLASH_RING_SLOTS_PER_SECTOR; i++)
        ASSERT_TRUE(FlashRing_Append(&r, rec));
    ASSERT_EQ(r.head_sector, 1);
    ASSERT_EQ(r.head_seq, 2); /* два сектори = дві генерації */
}

/* ════════════════════════════════════════════════════════════════════
 * 3. Wrap: повний ring FIFO-дропає найстаріший СЕКТОР (durable)
 * ════════════════════════════════════════════════════════════════════ */
TEST(test_wrap_drops_oldest_sector) {
    MockFlash m; mock_init(&m);
    FlashRing r;
    ASSERT_TRUE(FlashRing_Mount(&r, &mock_ops, &m, MOCK_SECTORS));
    uint8_t rec[FLASH_RING_RECORD_SIZE];
    /* Заповнюємо 4 сектори і ще 1 запис → head котиться у сектор tail'а → сектор 0
     * дропається цілим. */
    uint32_t cap = (uint32_t)MOCK_SECTORS * FLASH_RING_SLOTS_PER_SECTOR;
    for (uint32_t i = 0; i < cap; i++) {
        make_rec(rec, (uint8_t)(i & 0xFFu));
        ASSERT_TRUE(FlashRing_Append(&r, rec));
    }
    ASSERT_EQ(FlashRing_Count(&r), cap);
    make_rec(rec, 0xAA);
    ASSERT_TRUE(FlashRing_Append(&r, rec));
    ASSERT_EQ(FlashRing_Count(&r), cap - FLASH_RING_SLOTS_PER_SECTOR + 1u);
    /* Найстаріший тепер — перший запис сектора 1. */
    ASSERT_REC(&r, 0, (uint8_t)(FLASH_RING_SLOTS_PER_SECTOR & 0xFFu));

    /* Drop durable: remount не воскрешає дропнуте. */
    FlashRing r2;
    ASSERT_TRUE(FlashRing_Mount(&r2, &mock_ops, &m, MOCK_SECTORS));
    ASSERT_EQ(FlashRing_Count(&r2), cap - FLASH_RING_SLOTS_PER_SECTOR + 1u);
    ASSERT_REC(&r2, 0, (uint8_t)(FLASH_RING_SLOTS_PER_SECTOR & 0xFFu));
}

/* ════════════════════════════════════════════════════════════════════
 * 4. Consume: durable FIFO-підтвердження доставки
 * ════════════════════════════════════════════════════════════════════ */
TEST(test_consume_advances_tail_durably) {
    MockFlash m; mock_init(&m);
    FlashRing r;
    ASSERT_TRUE(FlashRing_Mount(&r, &mock_ops, &m, MOCK_SECTORS));
    uint8_t rec[FLASH_RING_RECORD_SIZE];
    for (uint8_t i = 0; i < 10; i++) {
        make_rec(rec, i);
        ASSERT_TRUE(FlashRing_Append(&r, rec));
    }
    ASSERT_TRUE(FlashRing_Consume(&r, 4));
    ASSERT_EQ(FlashRing_Count(&r), 6);
    ASSERT_REC(&r, 0, 4);

    FlashRing r2;
    ASSERT_TRUE(FlashRing_Mount(&r2, &mock_ops, &m, MOCK_SECTORS));
    ASSERT_EQ(FlashRing_Count(&r2), 6);
    ASSERT_REC(&r2, 0, 4);
}

TEST(test_consume_across_sector_boundary) {
    MockFlash m; mock_init(&m);
    FlashRing r;
    ASSERT_TRUE(FlashRing_Mount(&r, &mock_ops, &m, MOCK_SECTORS));
    uint8_t rec[FLASH_RING_RECORD_SIZE];
    for (uint16_t i = 0; i < FLASH_RING_SLOTS_PER_SECTOR + 8u; i++) {
        make_rec(rec, (uint8_t)i);
        ASSERT_TRUE(FlashRing_Append(&r, rec));
    }
    ASSERT_TRUE(FlashRing_Consume(&r, FLASH_RING_SLOTS_PER_SECTOR + 3u));
    ASSERT_EQ(FlashRing_Count(&r), 5);
    ASSERT_EQ(r.tail_sector, 1);
    ASSERT_REC(&r, 0, (uint8_t)(FLASH_RING_SLOTS_PER_SECTOR + 3u));
}

TEST(test_drain_everything_then_continue_lifecycle) {
    /* Повний життєвий цикл «усе доставлено»: consume до нуля → remount
     * (mount без жодного pending: tail=head) → подальші append'и, включно
     * з прокатом head'а у наступний сектор ПОРОЖНІМ (tail їде слідом). */
    MockFlash m; mock_init(&m);
    FlashRing r;
    ASSERT_TRUE(FlashRing_Mount(&r, &mock_ops, &m, MOCK_SECTORS));
    uint8_t rec[FLASH_RING_RECORD_SIZE];
    /* Рівно до межі сектора: наступний append котить голову. */
    for (uint16_t i = 0; i < FLASH_RING_SLOTS_PER_SECTOR; i++) {
        make_rec(rec, (uint8_t)i);
        ASSERT_TRUE(FlashRing_Append(&r, rec));
    }
    ASSERT_TRUE(FlashRing_Consume(&r, FLASH_RING_SLOTS_PER_SECTOR));
    ASSERT_EQ(FlashRing_Count(&r), 0);

    FlashRing r2;
    ASSERT_TRUE(FlashRing_Mount(&r2, &mock_ops, &m, MOCK_SECTORS));
    ASSERT_EQ(FlashRing_Count(&r2), 0);

    /* Append у порожній ring з повним head-сектором: head котиться,
     * порожній tail слідує за ним — записи знову читаються FIFO. */
    make_rec(rec, 0xB7);
    ASSERT_TRUE(FlashRing_Append(&r2, rec));
    ASSERT_EQ(FlashRing_Count(&r2), 1);
    ASSERT_REC(&r2, 0, 0xB7);
}

TEST(test_read_after_boot_does_not_walk_the_whole_chip) {
    /* Усе доставлено, рестарт, перший запис. Хвіст, забутий на початку чипа, лишив би читання вірним,
     * але на 1024 секторах кожне з півсотні читань доливу йшло б через увесь чип. */
    MockFlash m; mock_init(&m);
    FlashRing r;
    ASSERT_TRUE(FlashRing_Mount(&r, &mock_ops, &m, MOCK_SECTORS));
    uint8_t rec[FLASH_RING_RECORD_SIZE];
    make_rec(rec, 5);
    for (uint32_t i = 0; i < 3u * FLASH_RING_SLOTS_PER_SECTOR + 1u; i++) {
        ASSERT_TRUE(FlashRing_Append(&r, rec));
        ASSERT_TRUE(FlashRing_Consume(&r, 1));
    }
    ASSERT_TRUE(FlashRing_Mount(&r, &mock_ops, &m, MOCK_SECTORS));
    ASSERT_TRUE(FlashRing_Append(&r, rec));
    mock_reads = 0;
    ASSERT_REC(&r, 0, 5);
    ASSERT_EQ(mock_reads, 2);   /* сектор і сам запис */
}

TEST(test_consume_more_than_count_refused) {
    MockFlash m; mock_init(&m);
    FlashRing r;
    ASSERT_TRUE(FlashRing_Mount(&r, &mock_ops, &m, MOCK_SECTORS));
    uint8_t rec[FLASH_RING_RECORD_SIZE];
    make_rec(rec, 1);
    ASSERT_TRUE(FlashRing_Append(&r, rec));
    ASSERT_FALSE(FlashRing_Consume(&r, 2));
    ASSERT_EQ(FlashRing_Count(&r), 1);
}

/* ════════════════════════════════════════════════════════════════════
 * 5. Power-cut: чесні відмови без корупції
 * ════════════════════════════════════════════════════════════════════ */
TEST(test_powercut_before_used_bit_hides_slot) {
    MockFlash m; mock_init(&m);
    FlashRing r;
    ASSERT_TRUE(FlashRing_Mount(&r, &mock_ops, &m, MOCK_SECTORS));
    uint8_t rec[FLASH_RING_RECORD_SIZE];
    make_rec(rec, 1);
    ASSERT_TRUE(FlashRing_Append(&r, rec));
    /* Наступний Append: дані ляжуть (1-й program), used-біт — ні (2-й). */
    m.fail_program_after = 1;
    make_rec(rec, 2);
    ASSERT_FALSE(FlashRing_Append(&r, rec));
    m.fail_program_after = -1;

    FlashRing r2;
    ASSERT_TRUE(FlashRing_Mount(&r2, &mock_ops, &m, MOCK_SECTORS));
    ASSERT_EQ(FlashRing_Count(&r2), 1); /* напівзаписаний слот невидимий */
    ASSERT_REC(&r2, 0, 1);
    /* І слот не зрісся з наступним записом: новий append лягає поверх
     * сирітських байтів лише після erase нового покоління — а в межах
     * сектора head_slot з mount'а вказує на перший НЕ-used слот. */
    make_rec(rec, 3);
    ASSERT_TRUE(FlashRing_Append(&r2, rec));
    ASSERT_REC(&r2, 1, 3);
}

TEST(test_torn_slot_neither_returns_nor_hides_what_follows) {
    /* Обриви лишають дірки: дані без used-біта, двічі поспіль. Порваний слот не сміє ні
     * поїхати на сервер, ні сховати прийняте після нього: голова, яка по старті стала б на
     * першому вільному слоті, не бачила б записів за діркою. */
    MockFlash m; mock_init(&m);
    FlashRing r;
    ASSERT_TRUE(FlashRing_Mount(&r, &mock_ops, &m, MOCK_SECTORS));
    uint8_t rec[FLASH_RING_RECORD_SIZE];
    make_rec(rec, 1);
    ASSERT_TRUE(FlashRing_Append(&r, rec));
    for (uint8_t cut = 0; cut < 2; cut++) {
        m.fail_program_after = 1;             /* дані лягли, used-біт — ні */
        make_rec(rec, 0xEE);
        ASSERT_FALSE(FlashRing_Append(&r, rec));
        m.fail_program_after = -1;
        ASSERT_TRUE(FlashRing_Mount(&r, &mock_ops, &m, MOCK_SECTORS));
        ASSERT_EQ(FlashRing_Count(&r), 1u + cut);
        make_rec(rec, (uint8_t)(2u + cut));
        ASSERT_TRUE(FlashRing_Append(&r, rec));
    }
    ASSERT_TRUE(FlashRing_Mount(&r, &mock_ops, &m, MOCK_SECTORS));
    make_rec(rec, 4);
    ASSERT_TRUE(FlashRing_Append(&r, rec));
    ASSERT_EQ(FlashRing_Count(&r), 4);
    for (uint8_t i = 0; i < 4; i++) ASSERT_REC(&r, i, (uint8_t)(i + 1u));
}

TEST(test_erase_fail_refuses_append_state_intact) {
    MockFlash m; mock_init(&m);
    FlashRing r;
    ASSERT_TRUE(FlashRing_Mount(&r, &mock_ops, &m, MOCK_SECTORS));
    m.fail_erase_after = 0;
    uint8_t rec[FLASH_RING_RECORD_SIZE];
    make_rec(rec, 1);
    ASSERT_FALSE(FlashRing_Append(&r, rec)); /* erase свіжого сектора згорів */
    ASSERT_EQ(FlashRing_Count(&r), 0);
    m.fail_erase_after = -1;
    ASSERT_TRUE(FlashRing_Append(&r, rec)); /* retry після відновлення живлення */
    ASSERT_EQ(FlashRing_Count(&r), 1);
}

TEST(test_powercut_mid_consume_redelivers_not_loses) {
    MockFlash m; mock_init(&m);
    FlashRing r;
    ASSERT_TRUE(FlashRing_Mount(&r, &mock_ops, &m, MOCK_SECTORS));
    uint8_t rec[FLASH_RING_RECORD_SIZE];
    for (uint8_t i = 0; i < 6; i++) {
        make_rec(rec, i);
        ASSERT_TRUE(FlashRing_Append(&r, rec));
    }
    /* Power-cut після 2 consumed-бітів з 5. */
    m.fail_program_after = 2;
    ASSERT_FALSE(FlashRing_Consume(&r, 5));
    m.fail_program_after = -1;

    FlashRing r2;
    ASSERT_TRUE(FlashRing_Mount(&r2, &mock_ops, &m, MOCK_SECTORS));
    /* At-least-once: 2 підтверджені зникли, 4 лишились на повторну
     * доставку (дублікат можливий, втрата — ні). */
    ASSERT_EQ(FlashRing_Count(&r2), 4);
    ASSERT_REC(&r2, 0, 2);
}

TEST(test_powercut_on_new_sector_header_refuses) {
    /* Свіжий сектор: erase успішний, але program ЗАГОЛОВКА гине (power-cut
     * між erase і записом hdr) → Append чесно відмовляє, лічильник стоїть;
     * після відновлення живлення retry лягає чисто. */
    MockFlash m; mock_init(&m);
    FlashRing r;
    ASSERT_TRUE(FlashRing_Mount(&r, &mock_ops, &m, MOCK_SECTORS));
    m.fail_program_after = 0; /* найперший program (заголовок нового сектора) гине */
    uint8_t rec[FLASH_RING_RECORD_SIZE];
    make_rec(rec, 1);
    ASSERT_FALSE(FlashRing_Append(&r, rec));
    ASSERT_EQ(FlashRing_Count(&r), 0);
    m.fail_program_after = -1;
    ASSERT_TRUE(FlashRing_Append(&r, rec));
    ASSERT_EQ(FlashRing_Count(&r), 1);
    ASSERT_REC(&r, 0, 1);
}

TEST(test_cut_inside_sector_header_never_crowns_it) {
    /* Обрив на кожному байті кожної програми, що відкриває новий сектор. Дійсним
     * сектор робить магія: лягла раніше за номер — і він стає головою з недописаним номером,
     * наступний запис дає йому номер 0, а після старту найновіші записи йдуть під стирання
     * як найстаріші. */
    for (int op = 0; op < 3; op++) {   /* гасіння старої магії · номер · магія */
        for (uint32_t torn = 0; torn < FLASH_RING_HDR_SIZE; torn++) {
            MockFlash m; mock_init(&m);
            FlashRing r;
            ASSERT_TRUE(FlashRing_Mount(&r, &mock_ops, &m, MOCK_SECTORS));
            uint8_t rec[FLASH_RING_RECORD_SIZE];
            for (uint16_t i = 0; i < FLASH_RING_SLOTS_PER_SECTOR; i++) {
                make_rec(rec, (uint8_t)i);
                ASSERT_TRUE(FlashRing_Append(&r, rec));
            }
            m.fail_program_after = op;
            m.torn_bytes = torn;
            make_rec(rec, 0xC0);
            ASSERT_FALSE(FlashRing_Append(&r, rec));
            m.fail_program_after = -1;

            for (uint8_t k = 1; k <= 2; k++) {   /* два старти, на кожному — прийнятий запис */
                ASSERT_TRUE(FlashRing_Mount(&r, &mock_ops, &m, MOCK_SECTORS));
                make_rec(rec, (uint8_t)(0xC0u + k));
                ASSERT_TRUE(FlashRing_Append(&r, rec));
            }
            ASSERT_TRUE(FlashRing_Mount(&r, &mock_ops, &m, MOCK_SECTORS));
            ASSERT_EQ(FlashRing_Count(&r), FLASH_RING_SLOTS_PER_SECTOR + 2u);
            ASSERT_REC(&r, 0, 0);
            ASSERT_REC(&r, FLASH_RING_SLOTS_PER_SECTOR, 0xC1);
            ASSERT_REC(&r, FLASH_RING_SLOTS_PER_SECTOR + 1u, 0xC2);
        }
    }
}

TEST(test_cut_inside_erase_never_revives_sector) {
    /* Обірване стирання лишає сектор у будь-якому стані (та сама модель, що в журналі логера).
     * Під живою магією повернуті одиниці в consumed-бітмапі воскрешають списане, а в номері —
     * роблять найстаріший сектор головою, і наступний запис стирає справжню історію. */
    static const uint32_t raised[][2] = {
        { FLASH_RING_CONS_OFF, FLASH_RING_BMP_BYTES },
        { 4u, 4u } /* seq */
    };
    const uint32_t cap  = (uint32_t)MOCK_SECTORS * FLASH_RING_SLOTS_PER_SECTOR;
    const uint32_t left = cap - FLASH_RING_SLOTS_PER_SECTOR;
    for (unsigned t = 0; t < sizeof(raised) / sizeof(raised[0]); t++) {
        MockFlash m; mock_init(&m);
        FlashRing r;
        ASSERT_TRUE(FlashRing_Mount(&r, &mock_ops, &m, MOCK_SECTORS));
        uint8_t rec[FLASH_RING_RECORD_SIZE];
        for (uint32_t i = 0; i < cap; i++) {
            make_rec(rec, (uint8_t)(i & 0xFFu));
            ASSERT_TRUE(FlashRing_Append(&r, rec));
        }
        /* Повний ring: найстаріший сектор списано, і живлення зникає в його стиранні. */
        m.fail_erase_after = 0;
        m.torn_erase_off   = raised[t][0];
        m.torn_erase_len   = raised[t][1];
        make_rec(rec, 0xE0);
        ASSERT_FALSE(FlashRing_Append(&r, rec));
        m.fail_erase_after = -1;

        ASSERT_TRUE(FlashRing_Mount(&r, &mock_ops, &m, MOCK_SECTORS));
        ASSERT_EQ(FlashRing_Count(&r), left);
        make_rec(rec, 0xE1);
        ASSERT_TRUE(FlashRing_Append(&r, rec));
        ASSERT_TRUE(FlashRing_Mount(&r, &mock_ops, &m, MOCK_SECTORS));
        ASSERT_EQ(FlashRing_Count(&r), left + 1u);
        ASSERT_REC(&r, 0, (uint8_t)(FLASH_RING_SLOTS_PER_SECTOR & 0xFFu));
        ASSERT_REC(&r, left, 0xE1);
    }
}

TEST(test_powercut_on_data_write_refuses) {
    /* Посеред сектора (head_slot>0): probe-цілинність ок, але program самих
     * ДАНИХ гине → Append відмовляє ще ДО used-біта (інваріант порядку 1):
     * напівзаписаний слот лишається невидимим, старі записи цілі. */
    MockFlash m; mock_init(&m);
    FlashRing r;
    ASSERT_TRUE(FlashRing_Mount(&r, &mock_ops, &m, MOCK_SECTORS));
    uint8_t rec[FLASH_RING_RECORD_SIZE];
    make_rec(rec, 1);
    ASSERT_TRUE(FlashRing_Append(&r, rec)); /* slot 0 лягає, head_slot→1 */
    m.fail_program_after = 0;               /* data-program 2-го запису гине */
    make_rec(rec, 2);
    ASSERT_FALSE(FlashRing_Append(&r, rec));
    m.fail_program_after = -1;
    ASSERT_EQ(FlashRing_Count(&r), 1);
    ASSERT_REC(&r, 0, 1);
}

/* ════════════════════════════════════════════════════════════════════
 * 6. Погане місце назавжди: коштує місця, не кільця
 * ════════════════════════════════════════════════════════════════════ */
/* Три кола кільця, де черга тримається короткою, з рестартом посеред кожного: усе прийняте мусить доїхати по
 * порядку й цілим. Повертає 0 або рядок, на якому зламалось; *refused — скільки разів Append відмовив. */
static int laps_deliver_everything(MockFlash *m, uint32_t *refused)
{
    static uint32_t sent[64];
    uint32_t head = 0, tail = 0, seed = 0;
    FlashRing r;
    *refused = 0;
    if (!FlashRing_Mount(&r, &mock_ops, m, MOCK_SECTORS)) return __LINE__;
    for (uint32_t i = 0; i < 3u * MOCK_SECTORS * FLASH_RING_SLOTS_PER_SECTOR; i++) {
        uint8_t rec[FLASH_RING_RECORD_SIZE], got[FLASH_RING_RECORD_SIZE];
        make_rec(rec, (uint8_t)seed);
        if (FlashRing_Append(&r, rec)) sent[head++ % 64u] = seed; else (*refused)++;
        seed++;
        if (head - tail == 40u) {
            for (uint32_t k = 0; k < 30u; k++) {
                make_rec(rec, (uint8_t)sent[(tail + k) % 64u]);
                if (!FlashRing_Read_Tail(&r, k, got) || memcmp(rec, got, sizeof got) != 0) return __LINE__;
            }
            (void)FlashRing_Consume(&r, 30u);
            tail += 30u;
        }
        if (i % 97u == 96u && !FlashRing_Mount(&r, &mock_ops, m, MOCK_SECTORS)) return __LINE__;
        if (FlashRing_Count(&r) != head - tail) return __LINE__;
    }
    return 0;
}

TEST(test_stuck_cell_costs_a_place_not_the_ring) {
    /* Кожен байт заголовка, бітмапів і двох перших слотів, а далі з кроком — на всіх трьох
     * застряганнях. Єдине, що погана комірка сміє змінити, — consumed-біт, який не ляже:
     * списане вернеться після рестарту, тож ті байти судить сусідній тест. */
    for (uint32_t off = 0; off < FLASH_RING_SECTOR_SIZE; off += (off < FLASH_RING_DATA_OFF + 2u * FLASH_RING_RECORD_SIZE) ? 1u : 61u) {
        static const uint8_t vals[] = { 0x00u, 0xFFu, 0x5Au };
        for (unsigned v = 0; v < sizeof vals; v++) {
            if (off >= FLASH_RING_CONS_OFF && off < FLASH_RING_DATA_OFF && vals[v] == 0xFFu) continue;
            MockFlash m; mock_init(&m);
            uint32_t refused;
            m.stuck_addr = (int64_t)FLASH_RING_SECTOR_SIZE + off;
            m.stuck_val  = vals[v];
            int broke = laps_deliver_everything(&m, &refused);
            if (broke) printf(" [зсув %u, застрягла на %02X]", off, vals[v]);
            ASSERT_EQ(broke, 0);
            ASSERT_EQ(refused, 0);
        }
    }
}

TEST(test_refusing_place_is_stepped_over) {
    /* Чип не пише в адресу чи не стирає сектор: слот чи сектор минають, решта кола — без відмов. */
    static const uint32_t addrs[] = { 0u, 4u, FLASH_RING_USED_OFF + 3u, FLASH_RING_DATA_OFF,
                                      FLASH_RING_DATA_OFF + 5u * FLASH_RING_RECORD_SIZE + 7u };
    for (unsigned t = 0; t <= sizeof(addrs) / sizeof(addrs[0]); t++) {
        MockFlash m; mock_init(&m);
        uint32_t refused;
        if (t < sizeof(addrs) / sizeof(addrs[0])) m.refuse_addr = (int64_t)FLASH_RING_SECTOR_SIZE + addrs[t];
        else m.refuse_erase = 1;
        ASSERT_EQ(laps_deliver_everything(&m, &refused), 0);
        ASSERT_TRUE(m.refused_ops > 0);       /* погане місце справді траплялось */
        /* Удруге на колі голову вертає сюди лише рестарт одразу після відмови. */
        ASSERT_TRUE(refused <= 3u * 2u);
    }
}

TEST(test_refused_erase_costs_no_more_history_than_the_step_itself) {
    /* Повний ring стає на сектор, який чип не стирає: списано лише той, на який ступили. Наступний
     * піде під голову аж із новим записом — а доти його ще може забрати сервер. */
    MockFlash m; mock_init(&m);
    FlashRing r;
    ASSERT_TRUE(FlashRing_Mount(&r, &mock_ops, &m, MOCK_SECTORS));
    uint8_t rec[FLASH_RING_RECORD_SIZE];
    for (uint32_t i = 0; i < MOCK_SECTORS * FLASH_RING_SLOTS_PER_SECTOR; i++) {
        make_rec(rec, (uint8_t)i);
        ASSERT_TRUE(FlashRing_Append(&r, rec));
    }
    m.refuse_erase = 0;
    ASSERT_FALSE(FlashRing_Append(&r, rec));
    ASSERT_EQ(FlashRing_Count(&r), (MOCK_SECTORS - 1u) * FLASH_RING_SLOTS_PER_SECTOR);
    ASSERT_REC(&r, 0, (uint8_t)FLASH_RING_SLOTS_PER_SECTOR);
}

TEST(test_consumed_bit_that_never_lands_does_not_stall) {
    /* Списати не вдалося: до рестарту черга йде далі, після нього ті самі записи — ще раз. */
    MockFlash m; mock_init(&m);
    FlashRing r;
    ASSERT_TRUE(FlashRing_Mount(&r, &mock_ops, &m, MOCK_SECTORS));
    uint8_t rec[FLASH_RING_RECORD_SIZE];
    for (uint8_t i = 0; i < 20; i++) {
        make_rec(rec, i);
        ASSERT_TRUE(FlashRing_Append(&r, rec));
    }
    m.refuse_addr = FLASH_RING_CONS_OFF;      /* consumed-біти слотів 0..7 */
    ASSERT_FALSE(FlashRing_Consume(&r, 10));
    ASSERT_EQ(FlashRing_Count(&r), 10);
    ASSERT_REC(&r, 0, 10);
    ASSERT_TRUE(FlashRing_Mount(&r, &mock_ops, &m, MOCK_SECTORS));
    ASSERT_EQ(FlashRing_Count(&r), 18);
    ASSERT_REC(&r, 0, 0);
    ASSERT_REC(&r, 8, 10);
}

TEST(test_frozen_sector_never_serves_the_previous_lap) {
    /* Сектор приймає команди, а вмісту не міняє: під живою магією лежать записи минулого кола.
     * Видає його лише номер, який на цьому місці вже не має стояти. */
    MockFlash m; mock_init(&m);
    FlashRing r;
    ASSERT_TRUE(FlashRing_Mount(&r, &mock_ops, &m, MOCK_SECTORS));
    uint8_t rec[FLASH_RING_RECORD_SIZE];
    for (uint32_t i = 0; i < 2u * FLASH_RING_SLOTS_PER_SECTOR; i++) {
        make_rec(rec, 0xAA);                  /* сектори 0 і 1 — старе коло */
        ASSERT_TRUE(FlashRing_Append(&r, rec));
    }
    m.frozen_sector = 1;
    /* Голова проходить 2, 3, 0, ступає повз 1 і лишається в 2: живі — 3, 0 й початок 2. */
    for (uint32_t i = 0; i < 3u * FLASH_RING_SLOTS_PER_SECTOR + 5u; i++) {
        make_rec(rec, (uint8_t)i);
        ASSERT_TRUE(FlashRing_Append(&r, rec));
    }
    for (uint8_t boot = 0; boot < 2; boot++) {
        ASSERT_EQ(FlashRing_Count(&r), 2u * FLASH_RING_SLOTS_PER_SECTOR + 5u);
        for (uint32_t k = 0; k < FlashRing_Count(&r); k++)
            ASSERT_REC(&r, k, (uint8_t)(FLASH_RING_SLOTS_PER_SECTOR + k));
        ASSERT_TRUE(FlashRing_Mount(&r, &mock_ops, &m, MOCK_SECTORS));
    }
}

TEST(test_sector_gone_unreadable_does_not_freeze_the_queue) {
    /* Заголовок сектора зіпсувався, коли записи вже лежали: їх утрачено, а черга за ними живе. */
    MockFlash m; mock_init(&m);
    FlashRing r;
    ASSERT_TRUE(FlashRing_Mount(&r, &mock_ops, &m, MOCK_SECTORS));
    uint8_t rec[FLASH_RING_RECORD_SIZE], got[FLASH_RING_RECORD_SIZE];
    for (uint32_t i = 0; i < 2u * FLASH_RING_SLOTS_PER_SECTOR + 3u; i++) {
        make_rec(rec, (uint8_t)i);
        ASSERT_TRUE(FlashRing_Append(&r, rec));
    }
    m.stuck_addr = FLASH_RING_SECTOR_SIZE;    /* магія сектора 1 */
    m.stuck_val  = 0u;
    ASSERT_REC(&r, FLASH_RING_SLOTS_PER_SECTOR, (uint8_t)(2u * FLASH_RING_SLOTS_PER_SECTOR));
    ASSERT_FALSE(FlashRing_Read_Tail(&r, FLASH_RING_SLOTS_PER_SECTOR + 3u, got));
    ASSERT_EQ(FlashRing_Count(&r), FLASH_RING_SLOTS_PER_SECTOR + 3u);
}

TEST(test_one_lie_of_the_chip_never_leaves_a_ghost) {
    /* Кожна операція сценарію по черзі відповідає хибно: не зробив · зробив, а сказав «ні» · не прочиталось ·
     * зробив, сказав «ні» і замовк ще на чотири операції.
     * Прийняте мусить доїхати, а відмовлене — не стояти в черзі: такий привид зсуває лічбу, і замість нього
     * губиться останній прийнятий запис. Читання списаного посеред Consume — виняток: там дубль, не втрата. */
    for (int lie = LIE_NOT_DONE; lie <= LIE_MUTE; lie++) {
        uint32_t hit = 0;
        for (int at = 0; at < 6000; at++) {
            MockFlash m; mock_init(&m);
            FlashRing r;
            ASSERT_TRUE(FlashRing_Mount(&r, &mock_ops, &m, MOCK_CHIP));
            m.lie = lie;
            m.lie_after = at;
            static uint8_t accepted[2u * FLASH_RING_SLOTS_PER_SECTOR];
            uint32_t head = 0, tail = 0;
            uint8_t rec[FLASH_RING_RECORD_SIZE], got[FLASH_RING_RECORD_SIZE], want[FLASH_RING_RECORD_SIZE];
            for (uint32_t i = 0; i < FLASH_RING_SLOTS_PER_SECTOR + 40u; i++) {
                make_rec(rec, (uint8_t)i);
                if (FlashRing_Append(&r, rec)) accepted[head++] = (uint8_t)i;
                if (i % 25u != 24u) continue;
                const uint32_t before = FlashRing_Count(&r);
                (void)FlashRing_Consume(&r, 20u);
                tail += before - FlashRing_Count(&r);
            }
            const int spent = m.lie_after < 0;
            m.lie_after = -1;
            m.mute_left = 0;
            ASSERT_EQ(FlashRing_Count(&r), head - tail);
            for (uint32_t k = 0; k < head - tail; k++) {
                make_rec(want, accepted[tail + k]);
                ASSERT_TRUE(FlashRing_Read_Tail(&r, k, got));
                if (memcmp(got, want, sizeof got) != 0) printf(" [брехня %d, операція %d, запис %u]", lie, at, k);
                ASSERT_EQ(memcmp(got, want, sizeof got), 0);
            }
            hit += (uint32_t)spent;
            if (!spent) break;                /* сценарій коротший за номер операції: перебрано всі */
        }
        ASSERT_TRUE(hit > 300u);
    }
}

TEST(test_flipped_sequence_cell_costs_its_sector_only) {
    /* Одна комірка номера чи його контролю зіпсувалась під живою магією. Голову mount бере за найбільшим
     * номером, тож без контролю такий сектор ставав би головою, а решта кільця — чужою. */
    for (uint32_t off = 0; off < FLASH_RING_HDR_SIZE; off++) {
        for (uint8_t bit = 0; bit < 8u; bit++) {
            MockFlash m; mock_init(&m);
            FlashRing r;
            ASSERT_TRUE(FlashRing_Mount(&r, &mock_ops, &m, MOCK_SECTORS));
            uint8_t rec[FLASH_RING_RECORD_SIZE];
            make_rec(rec, 9);
            for (uint32_t i = 0; i < 3u * FLASH_RING_SLOTS_PER_SECTOR; i++) ASSERT_TRUE(FlashRing_Append(&r, rec));
            m.mem[FLASH_RING_SECTOR_SIZE + off] ^= (uint8_t)(1u << bit);
            ASSERT_TRUE(FlashRing_Mount(&r, &mock_ops, &m, MOCK_SECTORS));
            ASSERT_EQ(FlashRing_Count(&r), 2u * FLASH_RING_SLOTS_PER_SECTOR);
        }
    }
}

TEST(test_chip_that_only_reads_keeps_its_history) {
    /* Писати чип перестав, читати — ні. Кільце відмовляє, а історію сервер ще забере. */
    MockFlash m; mock_init(&m);
    FlashRing r;
    ASSERT_TRUE(FlashRing_Mount(&r, &mock_ops, &m, MOCK_CHIP));
    uint8_t rec[FLASH_RING_RECORD_SIZE];
    make_rec(rec, 3);
    for (uint32_t i = 0; i < 40u; i++) ASSERT_TRUE(FlashRing_Append(&r, rec));
    m.read_only = 1;
    for (uint32_t i = 0; i < 5000u; i++) ASSERT_FALSE(FlashRing_Append(&r, rec));
    ASSERT_TRUE(r.open_fails <= 8u);
    ASSERT_TRUE(r.head_seq <= 1u + 8u);       /* голова не пробігла чипа */
    ASSERT_REC(&r, 39, 3);
    ASSERT_EQ(FlashRing_Count(&r), 40);
    m.read_only = 0;
    ASSERT_TRUE(FlashRing_Append(&r, rec) || FlashRing_Append(&r, rec));
}

TEST(test_sector_gone_bad_under_the_head_is_left_at_once) {
    MockFlash m; mock_init(&m);
    FlashRing r;
    ASSERT_TRUE(FlashRing_Mount(&r, &mock_ops, &m, MOCK_SECTORS));
    uint8_t rec[FLASH_RING_RECORD_SIZE];
    make_rec(rec, 1);
    ASSERT_TRUE(FlashRing_Append(&r, rec));
    m.frozen_sector = 0;
    uint32_t refused = 0;
    for (uint8_t i = 2; i < 30u; i++) {
        make_rec(rec, i);
        refused += !FlashRing_Append(&r, rec);
    }
    ASSERT_EQ(refused, 1);
    ASSERT_EQ(FlashRing_Count(&r), 28);
    ASSERT_REC(&r, 0, 1);
    ASSERT_REC(&r, 1, 3);
}

TEST(test_one_dead_sector_is_forgiven_every_lap) {
    /* Лічба невдалих відкриттів — поспіль, а не за життя: інакше після восьми кіл повз той самий мертвий
     * сектор кільце стало б на ньому назавжди. */
    MockFlash m; mock_init(&m);
    FlashRing r;
    ASSERT_TRUE(FlashRing_Mount(&r, &mock_ops, &m, MOCK_SECTORS));
    m.refuse_erase = 1;
    uint8_t rec[FLASH_RING_RECORD_SIZE];
    make_rec(rec, 2);
    uint32_t refused = 0;
    for (uint32_t i = 0; i < 20u * 3u * FLASH_RING_SLOTS_PER_SECTOR; i++) {
        if (!FlashRing_Append(&r, rec)) { refused++; continue; }
        ASSERT_TRUE(FlashRing_Consume(&r, 1));
    }
    ASSERT_TRUE(refused >= 15u && refused <= 21u);   /* раз на коло */
}

TEST(test_torn_slots_never_block_a_boot_with_one_append) {
    /* Вісім обривів поспіль, а далі — щоразу старт, один запис і знову старт. */
    MockFlash m; mock_init(&m);
    FlashRing r;
    uint8_t rec[FLASH_RING_RECORD_SIZE];
    make_rec(rec, 1);
    for (uint8_t cut = 0; cut < 8u; cut++) {
        ASSERT_TRUE(FlashRing_Mount(&r, &mock_ops, &m, MOCK_SECTORS));
        if (cut == 0) ASSERT_TRUE(FlashRing_Append(&r, rec));
        m.fail_program_after = 0;
        m.torn_bytes = 9;
        ASSERT_FALSE(FlashRing_Append(&r, rec));
        /* Живлення зникло на цьому записі: далі чип не робив нічого. */
        m.fail_program_after = -1;
    }
    for (uint8_t boot = 0; boot < 5u; boot++) {
        ASSERT_TRUE(FlashRing_Mount(&r, &mock_ops, &m, MOCK_SECTORS));
        ASSERT_EQ(FlashRing_Count(&r), 1u + boot);
        ASSERT_TRUE(FlashRing_Append(&r, rec));
    }
}

TEST(test_old_record_width_reads_as_empty) {
    /* Чип зі столу, списаний записами іншої ширини: з чужим кроком його слоти — сміття. */
    MockFlash m; mock_init(&m);
    m.mem[0] = 0x5Cu; m.mem[1] = 0xA3u; m.mem[4] = 9u; m.mem[5] = m.mem[6] = m.mem[7] = 0u;
    memset(m.mem + 8, 0x00, 24);
    FlashRing r;
    ASSERT_TRUE(FlashRing_Mount(&r, &mock_ops, &m, MOCK_SECTORS));
    ASSERT_EQ(FlashRing_Count(&r), 0);
    uint8_t rec[FLASH_RING_RECORD_SIZE];
    make_rec(rec, 7);
    ASSERT_TRUE(FlashRing_Append(&r, rec));
    ASSERT_REC(&r, 0, 7);
}

/* ════════════════════════════════════════════════════════════════════ */
int main(void)
{
    printf("════════════════════════════════════════════════════════════════════\n");
    printf("  [ARCH.35] W25Q32 sector-ring — host NOR-мок + power-cut\n");
    printf("════════════════════════════════════════════════════════════════════\n");

    printf("\n— Базові + mount-scan —\n");
    RUN(test_mount_virgin_is_empty);
    RUN(test_append_read_roundtrip_fifo);
    RUN(test_remount_recovers_pointers_and_count);
    RUN(test_sector_rollover_increments_generation);

    printf("\n— Wrap / FIFO-drop —\n");
    RUN(test_wrap_drops_oldest_sector);

    printf("\n— Consume —\n");
    RUN(test_consume_advances_tail_durably);
    RUN(test_consume_across_sector_boundary);
    RUN(test_drain_everything_then_continue_lifecycle);
    RUN(test_read_after_boot_does_not_walk_the_whole_chip);
    RUN(test_consume_more_than_count_refused);

    printf("\n— Power-cut —\n");
    RUN(test_powercut_before_used_bit_hides_slot);
    RUN(test_torn_slot_neither_returns_nor_hides_what_follows);
    RUN(test_erase_fail_refuses_append_state_intact);
    RUN(test_powercut_mid_consume_redelivers_not_loses);
    RUN(test_powercut_on_new_sector_header_refuses);
    RUN(test_cut_inside_sector_header_never_crowns_it);
    RUN(test_cut_inside_erase_never_revives_sector);
    RUN(test_powercut_on_data_write_refuses);

    printf("\n— Погане місце назавжди —\n");
    RUN(test_stuck_cell_costs_a_place_not_the_ring);
    RUN(test_refusing_place_is_stepped_over);
    RUN(test_refused_erase_costs_no_more_history_than_the_step_itself);
    RUN(test_consumed_bit_that_never_lands_does_not_stall);
    RUN(test_frozen_sector_never_serves_the_previous_lap);
    RUN(test_sector_gone_unreadable_does_not_freeze_the_queue);
    RUN(test_flipped_sequence_cell_costs_its_sector_only);
    RUN(test_sector_gone_bad_under_the_head_is_left_at_once);
    RUN(test_one_dead_sector_is_forgiven_every_lap);
    RUN(test_torn_slots_never_block_a_boot_with_one_append);
    RUN(test_old_record_width_reads_as_empty);

    printf("\n— Чип бреше чи мовчить —\n");
    RUN(test_one_lie_of_the_chip_never_leaves_a_ghost);
    RUN(test_chip_that_only_reads_keeps_its_history);

    printf("\n════════════════════════════════════════════════════════════════════\n");
    printf("Passed: %d, Failed: %d\n", tests_passed, tests_failed);
    return tests_failed == 0 ? 0 : 1;
}
