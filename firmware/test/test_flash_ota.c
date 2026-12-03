// SPDX-License-Identifier: AGPL-3.0-or-later
/*
 * test_flash_ota.c — [FW.52-г] host-тести Flash_Write_Contract (flash_ota.c).
 *
 * RAM-мок contract-сторінки (256 dw) + fault-injection (erase/program «помирає»
 * = power-cut). Доводить: round-trip, **magic-LAST** порядок (power-cut перед
 * magic → dw[0]=0xFF → boot не бачить RITE → fallback на embedded безпечний),
 * erase-fail, undersize/NULL reject. [SEC.20] Flash_Contract_Page_Readable — прохід сторінки
 * перевіреним читанням до VM (мок «нечитабельного» dw віддає 0 і крокує лічильник, як
 * Silken_Flash_Read_Dw) — і Flash_Contract_Boot_Usable: вердикт старту й дотирання порваної
 * сторінки. Компілюється x86 gcc, без ARM toolchain.
 */
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include "../common/flash_ota.h"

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

/* ── RAM-мок contract-сторінки + fault-injection ── */
#define OTA_PAGE_DWS 256u
typedef struct {
    uint64_t mem[OTA_PAGE_DWS];
    int erase_count;
    int program_count;
    int die_after_programs; /* -1 = ніколи; інакше відмова після N program */
    int die_on_erase;       /* 1 = erase повертає 0 */
    int unreadable_dw;      /* -1 = немає; інакше цей dw читається з ECC double error: 0 і крок лічильника */
    int unreadable_reads;   /* -1 = на кожному читанні (порваний dw); N = лише перші N читань (разовий збій) */
    int wrong_page_erases;  /* стирання не сторінки контракту — мок його не виконує */
    int read_count;
    volatile uint32_t eccd_hits; /* лічильник носія — на MCU silken_flash_eccd_hits */
} MockOta;

static void mock_init(MockOta *f) {
    memset(f->mem, 0xFF, sizeof f->mem);
    f->erase_count = 0;
    f->program_count = 0;
    f->die_after_programs = -1;
    f->die_on_erase = 0;
    f->unreadable_dw = -1;
    f->unreadable_reads = -1;
    f->wrong_page_erases = 0;
    f->read_count = 0;
    f->eccd_hits = 0;
}
static uint64_t ota_read(void *io, uint32_t byte_off) {
    MockOta *f = (MockOta *)io;
    f->read_count++;
    if ((int)(byte_off / 8u) == f->unreadable_dw && f->unreadable_reads != 0) {
        if (f->unreadable_reads > 0) f->unreadable_reads--;
        f->eccd_hits++;
        return 0u;                                /* flash_eccd.h: ECCD → 0 */
    }
    return f->mem[byte_off / 8u];
}
static int ota_program(void *io, uint32_t byte_off, uint64_t v) {
    MockOta *f = (MockOta *)io;
    if (f->die_after_programs == 0) return 0; /* power-cut: dw лишився 0xFF */
    if (f->die_after_programs > 0) f->die_after_programs--;
    f->mem[byte_off / 8u] = v;
    f->program_count++;
    return 1;
}
static int ota_erase(void *io, uint8_t page) {
    MockOta *f = (MockOta *)io;
    if (page != OTA_CONTRACT_PAGE) { f->wrong_page_erases++; return 0; }
    if (f->die_on_erase) return 0;
    memset(f->mem, 0xFF, sizeof f->mem);
    f->unreadable_dw = -1;                    /* стирання знімає й нечитабельний dw */
    f->erase_count++;
    return 1;
}
static const FlashKvOps ota_ops = { ota_read, ota_program, ota_erase };

static MockOta flash;
#define FF64 0xFFFFFFFFFFFFFFFFull

/* Тестовий байткод: RITE magic (LE) + 16 байт тіла → 20 байт = 3 dw (8+8+4). */
static const uint8_t kBytecode[20] = {
    0x52, 0x49, 0x54, 0x45,  /* "RITE" → uint32 LE 0x45544952 */
    0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08,
    0x09, 0x0A, 0x0B, 0x0C, 0x0D, 0x0E, 0x0F, 0x10
};

TEST(test_write_roundtrip) {
    mock_init(&flash);
    ASSERT_TRUE(Flash_Write_Contract(&ota_ops, &flash, kBytecode, sizeof kBytecode));
    ASSERT_EQ(flash.erase_count, 1);
    ASSERT_EQ((uint32_t)flash.mem[0], OTA_CONTRACT_MAGIC); /* перші 4 байти LE = RITE */
    uint8_t out[20];
    memcpy(out, flash.mem, sizeof out);                   /* байткод збережено побайтово */
    ASSERT_EQ(memcmp(out, kBytecode, sizeof kBytecode), 0);
}

TEST(test_full_write_dw_count) {
    mock_init(&flash);
    ASSERT_TRUE(Flash_Write_Contract(&ota_ops, &flash, kBytecode, sizeof kBytecode));
    ASSERT_EQ(flash.program_count, 3);                    /* 20 байт → 3 dw */
}

TEST(test_magic_written_last) {
    /* Дозволити 2 body-dw, тоді вбити magic-program → dw[0] лишається 0xFF. */
    mock_init(&flash);
    flash.die_after_programs = 2;
    ASSERT_FALSE(Flash_Write_Contract(&ota_ops, &flash, kBytecode, sizeof kBytecode));
    ASSERT_EQ(flash.mem[0], FF64);                        /* magic НЕ записаний → boot fallback */
    ASSERT_FALSE(flash.mem[1] == FF64);                   /* тіло встигло лягти */
}

TEST(test_powercut_midbody_no_magic) {
    mock_init(&flash);
    flash.die_after_programs = 1;                         /* помирає посеред тіла */
    ASSERT_FALSE(Flash_Write_Contract(&ota_ops, &flash, kBytecode, sizeof kBytecode));
    ASSERT_EQ(flash.mem[0], FF64);                        /* magic ніколи не дійшов */
}

TEST(test_powercut_first_program_no_magic) {
    mock_init(&flash);
    flash.die_after_programs = 0;                         /* перший program падає */
    ASSERT_FALSE(Flash_Write_Contract(&ota_ops, &flash, kBytecode, sizeof kBytecode));
    ASSERT_EQ(flash.mem[0], FF64);
}

TEST(test_erase_failure_aborts) {
    mock_init(&flash);
    flash.die_on_erase = 1;
    ASSERT_FALSE(Flash_Write_Contract(&ota_ops, &flash, kBytecode, sizeof kBytecode));
    ASSERT_EQ(flash.program_count, 0);                    /* не програмували після erase-fail */
}

TEST(test_rejects_undersize) {
    mock_init(&flash);
    uint8_t tiny[3] = { 0x52, 0x49, 0x54 };
    ASSERT_FALSE(Flash_Write_Contract(&ota_ops, &flash, tiny, sizeof tiny));
    ASSERT_EQ(flash.erase_count, 0);                      /* навіть не стирали */
}

TEST(test_rejects_null) {
    mock_init(&flash);
    ASSERT_FALSE(Flash_Write_Contract(&ota_ops, &flash, NULL, 20));
    ASSERT_FALSE(Flash_Write_Contract(NULL, &flash, kBytecode, 20));
}

/* ── [SEC.20] сторінка контракту проходить перевіреним читанням до VM ── */
#define OTA_PAGE_BYTES (OTA_PAGE_DWS * 8u)

TEST(test_page_readable_reads_every_dw_of_the_page) {
    mock_init(&flash);
    ASSERT_TRUE(Flash_Write_Contract(&ota_ops, &flash, kBytecode, sizeof kBytecode));
    ASSERT_TRUE(Flash_Contract_Page_Readable(&ota_ops, &flash, OTA_PAGE_BYTES, &flash.eccd_hits));
    ASSERT_EQ(flash.read_count, OTA_PAGE_DWS);            /* уся сторінка, не лише тіло */
}

TEST(test_page_with_unreadable_body_dw_is_refused) {
    mock_init(&flash);
    ASSERT_TRUE(Flash_Write_Contract(&ota_ops, &flash, kBytecode, sizeof kBytecode));
    ASSERT_EQ((uint32_t)flash.mem[0], OTA_CONTRACT_MAGIC); /* RITE цілий — старт пішов би у VM */
    flash.unreadable_dw = 1;                              /* обірване стирання: dw тіла з ECCD */
    ASSERT_FALSE(Flash_Contract_Page_Readable(&ota_ops, &flash, OTA_PAGE_BYTES, &flash.eccd_hits));
}

TEST(test_page_with_unreadable_tail_dw_is_refused) {
    /* За тілом VM не читає, але ECCD під RITE лишає обірване стирання — тілу тоді віри немає. */
    mock_init(&flash);
    ASSERT_TRUE(Flash_Write_Contract(&ota_ops, &flash, kBytecode, sizeof kBytecode));
    flash.unreadable_dw = (int)OTA_PAGE_DWS - 1;          /* останній dw сторінки */
    ASSERT_FALSE(Flash_Contract_Page_Readable(&ota_ops, &flash, OTA_PAGE_BYTES, &flash.eccd_hits));
}

TEST(test_zero_dw_in_body_is_data_not_a_fault) {
    /* Вісім нульових байтів поспіль у байткоді законні: судить лічильник носія, не значення. */
    static const uint8_t with_zero_dw[24] = { 0x52, 0x49, 0x54, 0x45, 0x30, 0x33, 0x30, 0x30 };
    mock_init(&flash);
    ASSERT_TRUE(Flash_Write_Contract(&ota_ops, &flash, with_zero_dw, sizeof with_zero_dw));
    ASSERT_EQ(flash.mem[1], 0);
    ASSERT_TRUE(Flash_Contract_Page_Readable(&ota_ops, &flash, OTA_PAGE_BYTES, &flash.eccd_hits));
}

TEST(test_earlier_unreadable_reads_are_not_blamed_on_the_page) {
    /* Лічильник живе від старту: нечитабельний dw журналу чи Flash-KV до проходу — не вина контракту. */
    mock_init(&flash);
    ASSERT_TRUE(Flash_Write_Contract(&ota_ops, &flash, kBytecode, sizeof kBytecode));
    flash.eccd_hits = 7u;
    ASSERT_TRUE(Flash_Contract_Page_Readable(&ota_ops, &flash, OTA_PAGE_BYTES, &flash.eccd_hits));
    ASSERT_EQ(flash.eccd_hits, 7);
}

TEST(test_page_readable_fails_closed_without_a_reader_or_a_counter) {
    static const FlashKvOps no_read = { NULL, ota_program, ota_erase };
    mock_init(&flash);
    ASSERT_FALSE(Flash_Contract_Page_Readable(NULL, &flash, OTA_PAGE_BYTES, &flash.eccd_hits));
    ASSERT_FALSE(Flash_Contract_Page_Readable(&no_read, &flash, OTA_PAGE_BYTES, &flash.eccd_hits));
    ASSERT_FALSE(Flash_Contract_Page_Readable(&ota_ops, &flash, OTA_PAGE_BYTES, NULL));
}

TEST(test_page_readable_refuses_a_span_shorter_than_one_dw_and_never_reads_past_it) {
    mock_init(&flash);
    ASSERT_FALSE(Flash_Contract_Page_Readable(&ota_ops, &flash, 0u, &flash.eccd_hits));   /* не «читабельна» */
    ASSERT_FALSE(Flash_Contract_Page_Readable(&ota_ops, &flash, 7u, &flash.eccd_hits));
    ASSERT_EQ(flash.read_count, 0);
    ASSERT_TRUE(Flash_Contract_Page_Readable(&ota_ops, &flash, 20u, &flash.eccd_hits));   /* 2 повні dw */
    ASSERT_EQ(flash.read_count, 2);                       /* третій, неповний, — за межею */
}

/* ── [SEC.20] вердикт старту: брати контракт із Flash чи ні; порвану сторінку — дотерти ── */
TEST(test_boot_takes_a_whole_contract_and_leaves_the_page_alone) {
    mock_init(&flash);
    ASSERT_TRUE(Flash_Write_Contract(&ota_ops, &flash, kBytecode, sizeof kBytecode));
    ASSERT_TRUE(Flash_Contract_Boot_Usable(&ota_ops, &flash, OTA_PAGE_BYTES, &flash.eccd_hits));
    ASSERT_EQ(flash.erase_count, 1);                      /* лише стирання запису */
}

TEST(test_boot_without_rite_is_embedded_and_never_erases) {
    mock_init(&flash);                                    /* стерта сторінка: вузол без OTA */
    ASSERT_FALSE(Flash_Contract_Boot_Usable(&ota_ops, &flash, OTA_PAGE_BYTES, &flash.eccd_hits));
    ASSERT_EQ(flash.erase_count, 0);
    ASSERT_EQ(flash.read_count, 1);                       /* лише dw0 — проходу сторінки немає */
    ASSERT_TRUE(Flash_Write_Contract(&ota_ops, &flash, kBytecode, sizeof kBytecode));
    flash.unreadable_dw = 0;                              /* dw0 нечитабельний → 0, не RITE */
    ASSERT_FALSE(Flash_Contract_Boot_Usable(&ota_ops, &flash, OTA_PAGE_BYTES, &flash.eccd_hits));
    ASSERT_EQ(flash.erase_count, 1);                      /* без RITE старт сторінки не чіпає */
}

TEST(test_boot_erases_a_torn_page_under_rite_and_the_next_boot_is_quiet) {
    mock_init(&flash);
    ASSERT_TRUE(Flash_Write_Contract(&ota_ops, &flash, kBytecode, sizeof kBytecode));
    flash.unreadable_dw = 2;                              /* обірване стирання під уцілілим RITE */
    ASSERT_FALSE(Flash_Contract_Boot_Usable(&ota_ops, &flash, OTA_PAGE_BYTES, &flash.eccd_hits));
    ASSERT_EQ(flash.erase_count, 2);                      /* дотерто */
    ASSERT_EQ(flash.wrong_page_erases, 0);                /* саме сторінку контракту */
    ASSERT_EQ(flash.mem[0], FF64);                        /* RITE зник — VM цього тіла не побачить */
    flash.read_count = 0;
    ASSERT_FALSE(Flash_Contract_Boot_Usable(&ota_ops, &flash, OTA_PAGE_BYTES, &flash.eccd_hits));
    ASSERT_EQ(flash.erase_count, 2);                      /* наступний старт: без стирання … */
    ASSERT_EQ(flash.read_count, 1);                       /* … і без проходу */
}

TEST(test_boot_survives_a_refused_erase_and_retries_on_the_next_boot) {
    mock_init(&flash);
    ASSERT_TRUE(Flash_Write_Contract(&ota_ops, &flash, kBytecode, sizeof kBytecode));
    flash.unreadable_dw = 2;
    flash.die_on_erase = 1;
    ASSERT_FALSE(Flash_Contract_Boot_Usable(&ota_ops, &flash, OTA_PAGE_BYTES, &flash.eccd_hits));
    ASSERT_EQ((uint32_t)flash.mem[0], OTA_CONTRACT_MAGIC); /* стирання відмовило — RITE на місці */
    flash.die_on_erase = 0;
    ASSERT_FALSE(Flash_Contract_Boot_Usable(&ota_ops, &flash, OTA_PAGE_BYTES, &flash.eccd_hits));
    ASSERT_EQ(flash.mem[0], FF64);                        /* наступний старт дотер */
}

TEST(test_boot_keeps_a_contract_after_one_unreadable_read) {
    /* Разовий збій чи чужий ECCD у вікні читання: цей старт — на вбудованому, сторінка ціла. */
    mock_init(&flash);
    ASSERT_TRUE(Flash_Write_Contract(&ota_ops, &flash, kBytecode, sizeof kBytecode));
    flash.unreadable_dw = 2;
    flash.unreadable_reads = 1;
    ASSERT_FALSE(Flash_Contract_Boot_Usable(&ota_ops, &flash, OTA_PAGE_BYTES, &flash.eccd_hits));
    ASSERT_EQ(flash.erase_count, 1);                      /* не стерто */
    ASSERT_EQ((uint32_t)flash.mem[0], OTA_CONTRACT_MAGIC);
    ASSERT_TRUE(Flash_Contract_Boot_Usable(&ota_ops, &flash, OTA_PAGE_BYTES, &flash.eccd_hits)); /* наступний старт */
}

TEST(test_boot_takes_a_whole_contract_when_the_counter_already_moved) {
    /* Нечитабельні dw журналу чи Flash-KV до цього місця старту — не вина контракту. */
    mock_init(&flash);
    ASSERT_TRUE(Flash_Write_Contract(&ota_ops, &flash, kBytecode, sizeof kBytecode));
    flash.eccd_hits = 7u;
    ASSERT_TRUE(Flash_Contract_Boot_Usable(&ota_ops, &flash, OTA_PAGE_BYTES, &flash.eccd_hits));
    ASSERT_EQ(flash.erase_count, 1);
}

TEST(test_boot_with_empty_arguments_never_erases_a_good_contract) {
    static const FlashKvOps no_read = { NULL, ota_program, ota_erase };
    mock_init(&flash);
    ASSERT_TRUE(Flash_Write_Contract(&ota_ops, &flash, kBytecode, sizeof kBytecode));
    ASSERT_FALSE(Flash_Contract_Boot_Usable(&ota_ops, &flash, OTA_PAGE_BYTES, NULL));
    ASSERT_FALSE(Flash_Contract_Boot_Usable(&ota_ops, &flash, 0u, &flash.eccd_hits));
    ASSERT_FALSE(Flash_Contract_Boot_Usable(&no_read, &flash, OTA_PAGE_BYTES, &flash.eccd_hits));
    ASSERT_FALSE(Flash_Contract_Boot_Usable(NULL, &flash, OTA_PAGE_BYTES, &flash.eccd_hits));
    ASSERT_EQ(flash.erase_count, 1);                      /* помилка викликача — не вирок сторінці */
    ASSERT_EQ((uint32_t)flash.mem[0], OTA_CONTRACT_MAGIC);
}

int main(void) {
    printf("\n[FW.52-г] Flash_Write_Contract — OTA contract blob writer\n");
    printf("══════════════════════════════════════════════════════════════\n");
    printf("\n— Запис + лічення —\n");
    RUN(test_write_roundtrip);
    RUN(test_full_write_dw_count);
    printf("\n— Power-cut (magic-LAST safety) —\n");
    RUN(test_magic_written_last);
    RUN(test_powercut_midbody_no_magic);
    RUN(test_powercut_first_program_no_magic);
    RUN(test_erase_failure_aborts);
    printf("\n— Валідація входу —\n");
    RUN(test_rejects_undersize);
    RUN(test_rejects_null);
    printf("\n— [SEC.20] Читабельність сторінки до VM —\n");
    RUN(test_page_readable_reads_every_dw_of_the_page);
    RUN(test_page_with_unreadable_body_dw_is_refused);
    RUN(test_page_with_unreadable_tail_dw_is_refused);
    RUN(test_zero_dw_in_body_is_data_not_a_fault);
    RUN(test_earlier_unreadable_reads_are_not_blamed_on_the_page);
    RUN(test_page_readable_fails_closed_without_a_reader_or_a_counter);
    RUN(test_page_readable_refuses_a_span_shorter_than_one_dw_and_never_reads_past_it);
    printf("\n— [SEC.20] Вердикт старту —\n");
    RUN(test_boot_takes_a_whole_contract_and_leaves_the_page_alone);
    RUN(test_boot_without_rite_is_embedded_and_never_erases);
    RUN(test_boot_erases_a_torn_page_under_rite_and_the_next_boot_is_quiet);
    RUN(test_boot_survives_a_refused_erase_and_retries_on_the_next_boot);
    RUN(test_boot_keeps_a_contract_after_one_unreadable_read);
    RUN(test_boot_takes_a_whole_contract_when_the_counter_already_moved);
    RUN(test_boot_with_empty_arguments_never_erases_a_good_contract);
    printf("\n══════════════════════════════════════════════════════════════\n");
    printf("Passed: %d, Failed: %d\n", tests_passed, tests_failed);
    return tests_failed == 0 ? 0 : 1;
}
