// SPDX-License-Identifier: AGPL-3.0-or-later
/*
 * test_flash_ota.c — [FW.52-г] host-тести Flash_Write_Contract (flash_ota.c).
 *
 * RAM-мок contract-сторінки (256 dw) + fault-injection (erase/program «помирає»
 * = power-cut). Доводить: round-trip, **magic-LAST** порядок (power-cut перед
 * magic → dw[0]=0xFF → boot не бачить RITE → fallback на embedded безпечний),
 * erase-fail, undersize/NULL reject. [SEC.20] Контрольне слово сторінки [CRC32 | версія]:
 * Flash_Contract_Page_Valid (мок «нечитабельного» dw віддає 0 і крокує лічильник, як
 * Silken_Flash_Read_Dw), повтор запису з RAM (Flash_Contract_Install) і вердикт старту з
 * дотиранням порваної сторінки (Flash_Contract_Boot_Usable); наприкінці — випадкові поломки. Компілюється x86 gcc, без ARM toolchain.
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
    int die_on_erase;       /* N = перші N стирань повертають 0; -1 = усі */
    int unreadable_dw;      /* -1 = немає; інакше цей dw читається з ECC double error: 0 і крок лічильника */
    int unreadable_reads;   /* -1 = на кожному читанні (порваний dw); N = лише перші N читань (разовий збій) */
    int stuck_dw;           /* -1 = немає; інакше цей dw стирання не бере, а каже «успіх» */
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
    f->stuck_dw = -1;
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
    if (f->mem[byte_off / 8u] != 0xFFFFFFFFFFFFFFFFull) return 0; /* WL: dw не стертий — PROGERR */
    if (f->die_after_programs > 0) f->die_after_programs--;
    f->mem[byte_off / 8u] = v;
    f->program_count++;
    return 1;
}
static int ota_erase(void *io, uint8_t page) {
    MockOta *f = (MockOta *)io;
    if (page != OTA_CONTRACT_PAGE) { f->wrong_page_erases++; return 0; }
    if (f->die_on_erase > 0) { f->die_on_erase--; return 0; }     /* N відмов поспіль */
    if (f->die_on_erase < 0) return 0;                            /* відмовляє завжди */
    memset(f->mem, 0xFF, sizeof f->mem);
    if (f->stuck_dw >= 0) f->mem[f->stuck_dw] = 0x1234u;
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

#define OTA_PAGE_BYTES (OTA_PAGE_DWS * 8u)
#define KVER 42u
static int write_ver(uint32_t ver) {
    return Flash_Write_Contract(&ota_ops, &flash, OTA_PAGE_BYTES, &flash.eccd_hits, kBytecode, sizeof kBytecode, ver);
}
static int write_ok(void) { return write_ver(KVER); }
static int valid(uint32_t *ver) {
    return Flash_Contract_Page_Valid(&ota_ops, &flash, OTA_PAGE_BYTES, &flash.eccd_hits, ver);
}
static int boot(uint32_t *ver) {
    return Flash_Contract_Boot_Usable(&ota_ops, &flash, OTA_PAGE_BYTES, &flash.eccd_hits, ver);
}

TEST(test_write_roundtrip) {
    mock_init(&flash);
    ASSERT_TRUE(write_ok());
    ASSERT_EQ(flash.erase_count, 1);
    ASSERT_EQ((uint32_t)flash.mem[0], OTA_CONTRACT_MAGIC); /* перші 4 байти LE = RITE */
    uint8_t out[20];
    memcpy(out, flash.mem, sizeof out);                   /* байткод збережено побайтово */
    ASSERT_EQ(memcmp(out, kBytecode, sizeof kBytecode), 0);
}

TEST(test_full_write_dw_count) {
    mock_init(&flash);
    ASSERT_TRUE(write_ok());
    ASSERT_EQ(flash.program_count, 4);                    /* 20 байт → 3 dw + контрольне слово */
}

TEST(test_trailer_is_crc32_of_the_page_and_the_version) {
    /* Незалежний еталон: побайтова CRC-32 (ISO 3309) над 2040 Б образу й версією LE. */
    uint8_t img[OTA_PAGE_BYTES];
    memset(img, 0xFF, sizeof img);
    memcpy(img, kBytecode, sizeof kBytecode);
    img[2040] = (uint8_t)KVER; img[2041] = 0; img[2042] = 0; img[2043] = 0;
    uint32_t crc = 0xFFFFFFFFu;
    for (uint32_t n = 0; n < 2044u; n++) {
        crc ^= img[n];
        for (int b = 0; b < 8; b++) crc = (crc >> 1) ^ (0xEDB88320u & (0u - (crc & 1u)));
    }
    mock_init(&flash);
    ASSERT_TRUE(write_ok());
    ASSERT_EQ((uint32_t)flash.mem[OTA_PAGE_DWS - 1u], KVER);
    ASSERT_EQ((uint32_t)(flash.mem[OTA_PAGE_DWS - 1u] >> 32), ~crc);
    ASSERT_EQ(~crc, 0x3F0BAFEBu);                         /* заморожено: формат сторінки в полі не міняється */
}

TEST(test_magic_written_last) {
    /* Дозволити тіло й контрольне слово, тоді вбити magic-program → dw[0] лишається 0xFF. */
    mock_init(&flash);
    flash.die_after_programs = 3;
    ASSERT_FALSE(write_ok());
    ASSERT_EQ(flash.mem[0], FF64);                        /* magic НЕ записаний → boot fallback */
    ASSERT_FALSE(flash.mem[1] == FF64);                   /* тіло встигло лягти */
    ASSERT_FALSE(flash.mem[OTA_PAGE_DWS - 1u] == FF64);   /* і контрольне слово — теж ДО magic */
}

TEST(test_powercut_midbody_no_magic) {
    mock_init(&flash);
    flash.die_after_programs = 1;                         /* помирає посеред тіла */
    ASSERT_FALSE(write_ok());
    ASSERT_EQ(flash.mem[0], FF64);                        /* magic ніколи не дійшов */
}

TEST(test_powercut_first_program_no_magic) {
    mock_init(&flash);
    flash.die_after_programs = 0;                         /* перший program падає */
    ASSERT_FALSE(write_ok());
    ASSERT_EQ(flash.mem[0], FF64);
}

TEST(test_erase_failure_aborts) {
    mock_init(&flash);
    flash.die_on_erase = -1;
    ASSERT_FALSE(write_ok());
    ASSERT_EQ(flash.program_count, 0);                    /* не програмували після erase-fail */
}

TEST(test_rejects_undersize) {
    mock_init(&flash);
    uint8_t tiny[3] = { 0x52, 0x49, 0x54 };
    ASSERT_FALSE(Flash_Write_Contract(&ota_ops, &flash, OTA_PAGE_BYTES, &flash.eccd_hits, tiny, sizeof tiny, KVER));
    ASSERT_EQ(flash.erase_count, 0);                      /* навіть не стирали */
}

TEST(test_body_must_leave_room_for_the_trailer) {
    static uint8_t big[OTA_PAGE_BYTES];
    memset(big, 0xA5, sizeof big);
    memcpy(big, "RITE", 4);
    mock_init(&flash);
    ASSERT_FALSE(Flash_Write_Contract(&ota_ops, &flash, OTA_PAGE_BYTES, &flash.eccd_hits, big, 2041u, KVER));
    ASSERT_EQ(flash.erase_count, 0);                      /* завелике тіло сторінки не чіпає */
    ASSERT_TRUE(Flash_Write_Contract(&ota_ops, &flash, OTA_PAGE_BYTES, &flash.eccd_hits, big, 2040u, KVER));
    ASSERT_TRUE(boot(NULL));
}

TEST(test_a_body_without_rite_is_never_proven) {
    /* Сума зійшлась би й над чужими байтами — «цілий контракт» починається з магії. */
    static const uint8_t alien[16] = { 'N', 'O', 'P', 'E', 1, 2, 3 };
    mock_init(&flash);
    ASSERT_FALSE(Flash_Write_Contract(&ota_ops, &flash, OTA_PAGE_BYTES, &flash.eccd_hits, alien, sizeof alien, KVER));
    ASSERT_FALSE(boot(NULL));
}

TEST(test_rejects_null) {
    static const FlashKvOps no_read = { NULL, ota_program, ota_erase };
    mock_init(&flash);
    ASSERT_FALSE(Flash_Write_Contract(&ota_ops, &flash, OTA_PAGE_BYTES, &flash.eccd_hits, NULL, 20, KVER));
    ASSERT_FALSE(Flash_Write_Contract(NULL, &flash, OTA_PAGE_BYTES, &flash.eccd_hits, kBytecode, 20, KVER));
    ASSERT_FALSE(Flash_Write_Contract(&no_read, &flash, OTA_PAGE_BYTES, &flash.eccd_hits, kBytecode, 20, KVER));
    ASSERT_FALSE(Flash_Write_Contract(&ota_ops, &flash, OTA_PAGE_BYTES, NULL, kBytecode, 20, KVER));
    ASSERT_EQ(flash.erase_count, 0);                      /* без перечитування запису не доводять — не стираємо */
}

/* ── [SEC.20] сторінка судиться цілком до VM ── */
TEST(test_page_valid_reads_every_dw_and_names_the_version) {
    uint32_t ver = 0;
    mock_init(&flash);
    ASSERT_TRUE(write_ok());
    flash.read_count = 0;
    ASSERT_TRUE(valid(&ver));
    ASSERT_EQ(ver, KVER);
    ASSERT_EQ(flash.read_count, OTA_PAGE_DWS);            /* уся сторінка, не лише тіло */
}

TEST(test_page_with_an_unreadable_dw_is_refused_wherever_it_sits) {
    static const int where[] = { 1, 2, 100, (int)OTA_PAGE_DWS - 2, (int)OTA_PAGE_DWS - 1 };
    for (unsigned k = 0; k < sizeof where / sizeof *where; k++) {
        mock_init(&flash);
        ASSERT_TRUE(write_ok());
        flash.unreadable_dw = where[k];
        ASSERT_FALSE(valid(NULL));
    }
}

TEST(test_unreadable_dw_is_refused_even_where_zero_is_the_true_content) {
    /* Dw з ECC double error віддається нулем: у тілі з нульовим dw сума зійшлась би — судить лічильник. */
    static const uint8_t with_zero_dw[24] = { 0x52, 0x49, 0x54, 0x45, 0x30, 0x33, 0x30, 0x30 };
    mock_init(&flash);
    ASSERT_TRUE(Flash_Write_Contract(&ota_ops, &flash, OTA_PAGE_BYTES, &flash.eccd_hits, with_zero_dw, sizeof with_zero_dw, KVER));
    ASSERT_EQ(flash.mem[1], 0);
    ASSERT_TRUE(valid(NULL));                             /* нульовий dw у байткоді — дані */
    flash.unreadable_dw = 1;
    ASSERT_FALSE(valid(NULL));
}

TEST(test_any_single_changed_bit_is_refused) {
    /* Сміття БЕЗ ECC-помилки: те, чого прохід «чи читається» не бачив. */
    for (uint32_t bit = 0; bit < OTA_PAGE_BYTES * 8u; bit += 61u) {
        mock_init(&flash);
        ASSERT_TRUE(write_ok());
        flash.mem[bit / 64u] ^= 1ull << (bit % 64u);
        ASSERT_FALSE(valid(NULL));
    }
}

TEST(test_earlier_unreadable_reads_are_not_blamed_on_the_page) {
    /* Лічильник живе від старту: нечитабельний dw журналу чи Flash-KV — не вина контракту. */
    mock_init(&flash);
    ASSERT_TRUE(write_ok());
    flash.eccd_hits = 7u;
    ASSERT_TRUE(valid(NULL));
    ASSERT_TRUE(boot(NULL));
    ASSERT_EQ(flash.eccd_hits, 7);
}

TEST(test_page_valid_fails_closed_on_empty_arguments) {
    static const FlashKvOps no_read = { NULL, ota_program, ota_erase };
    mock_init(&flash);
    ASSERT_TRUE(write_ok());
    ASSERT_FALSE(Flash_Contract_Page_Valid(NULL, &flash, OTA_PAGE_BYTES, &flash.eccd_hits, NULL));
    ASSERT_FALSE(Flash_Contract_Page_Valid(&no_read, &flash, OTA_PAGE_BYTES, &flash.eccd_hits, NULL));
    ASSERT_FALSE(Flash_Contract_Page_Valid(&ota_ops, &flash, OTA_PAGE_BYTES, NULL, NULL));
    ASSERT_FALSE(Flash_Contract_Page_Valid(&ota_ops, &flash, 8u, &flash.eccd_hits, NULL));
}

/* ── [SEC.20] запис доводять перечитуванням, а збій повторюють із RAM ── */
typedef struct { int asked; int deny_from; } Gate;
static int gate(void *ctx, uint8_t attempt) {
    Gate *g = (Gate *)ctx;
    g->asked++;
    return (int)attempt < g->deny_from;
}
static int install(Gate *g) {
    return Flash_Contract_Install(&ota_ops, &flash, OTA_PAGE_BYTES, &flash.eccd_hits, kBytecode, sizeof kBytecode, KVER, g ? gate : NULL, g);
}

TEST(test_write_is_refused_when_the_page_does_not_read_back) {
    mock_init(&flash);
    flash.stuck_dw = 200;                                 /* стирання «вдалось», а комірка поза тілом — ні */
    ASSERT_FALSE(write_ok());
    ASSERT_FALSE(boot(NULL));
}

TEST(test_install_retries_from_ram_and_stops_at_success) {
    Gate g = { 0, 9 };
    mock_init(&flash);
    flash.die_on_erase = 2;                               /* дві випадкові відмови, третя спроба лягає */
    ASSERT_TRUE(install(&g));
    ASSERT_EQ(g.asked, 3);
    ASSERT_TRUE(boot(NULL));
    mock_init(&flash);
    g.asked = 0;
    ASSERT_TRUE(install(&g));
    ASSERT_EQ(g.asked, 1);                                /* успіх зайвих стирань не коштує */
    ASSERT_EQ(flash.erase_count, 1);
    ASSERT_TRUE(install(NULL));                           /* без дозвільника — дозволено */
}

TEST(test_install_gives_up_after_three_writes) {
    Gate g = { 0, 9 };
    mock_init(&flash);
    flash.die_on_erase = -1;
    ASSERT_FALSE(install(&g));
    ASSERT_EQ(g.asked, OTA_CONTRACT_WRITE_TRIES);
}

TEST(test_install_does_not_repeat_when_the_gate_closes) {
    /* Просіле живлення: перша спроба — як завжди, повтору немає. */
    Gate g = { 0, 1 };
    mock_init(&flash);
    flash.die_on_erase = 1;
    ASSERT_FALSE(install(&g));
    ASSERT_EQ(g.asked, 2);
    ASSERT_EQ(flash.program_count, 0);
}

/* ── [SEC.20] вердикт старту: брати контракт із Flash чи ні; порвану сторінку — дотерти ── */
TEST(test_boot_takes_a_whole_contract_and_leaves_the_page_alone) {
    uint32_t ver = 0;
    mock_init(&flash);
    ASSERT_TRUE(write_ok());
    ASSERT_TRUE(boot(&ver));
    ASSERT_EQ(ver, KVER);
    ASSERT_EQ(flash.erase_count, 1);                      /* лише стирання запису */
}

TEST(test_boot_without_rite_is_embedded_and_never_erases) {
    mock_init(&flash);                                    /* стерта сторінка: вузол без OTA */
    ASSERT_FALSE(boot(NULL));
    ASSERT_EQ(flash.erase_count, 0);
    ASSERT_EQ(flash.read_count, 1);                       /* лише dw0 — суми старт не рахує */
    ASSERT_TRUE(write_ok());
    flash.unreadable_dw = 0;                              /* dw0 нечитабельний → 0, не RITE */
    ASSERT_FALSE(boot(NULL));
    ASSERT_EQ(flash.erase_count, 1);                      /* без RITE старт сторінки не чіпає */
}

TEST(test_boot_erases_a_torn_page_under_rite_and_the_next_boot_is_quiet) {
    /* Обидва роди рваного: нечитабельний dw і сміття, що читається. */
    for (int readable = 0; readable < 2; readable++) {
        mock_init(&flash);
        ASSERT_TRUE(write_ok());
        if (readable) flash.mem[2] ^= 0x10u; else flash.unreadable_dw = 2;
        ASSERT_FALSE(boot(NULL));
        ASSERT_EQ(flash.erase_count, 2);                  /* дотерто */
        ASSERT_EQ(flash.wrong_page_erases, 0);            /* саме сторінку контракту */
        ASSERT_EQ(flash.mem[0], FF64);                    /* RITE зник — VM цього тіла не побачить */
        flash.read_count = 0;
        ASSERT_FALSE(boot(NULL));
        ASSERT_EQ(flash.erase_count, 2);                  /* наступний старт: без стирання … */
        ASSERT_EQ(flash.read_count, 1);                   /* … і без суми */
    }
}

TEST(test_boot_survives_a_refused_erase_and_retries_on_the_next_boot) {
    mock_init(&flash);
    ASSERT_TRUE(write_ok());
    flash.unreadable_dw = 2;
    flash.die_on_erase = 1;
    ASSERT_FALSE(boot(NULL));
    ASSERT_EQ((uint32_t)flash.mem[0], OTA_CONTRACT_MAGIC); /* стирання відмовило — RITE на місці */
    ASSERT_FALSE(boot(NULL));
    ASSERT_EQ(flash.mem[0], FF64);                        /* наступний старт дотер */
}

TEST(test_boot_keeps_a_contract_after_one_bad_read) {
    /* Разовий збій чи чужий ECCD у вікні читання: цей старт — на вбудованому, сторінка ціла. */
    mock_init(&flash);
    ASSERT_TRUE(write_ok());
    flash.unreadable_dw = 2;
    flash.unreadable_reads = 1;
    ASSERT_FALSE(boot(NULL));
    ASSERT_EQ(flash.erase_count, 1);                      /* не стерто */
    ASSERT_TRUE(boot(NULL));                              /* наступний старт */
}

TEST(test_boot_with_empty_arguments_never_erases_a_good_contract) {
    static const FlashKvOps no_read = { NULL, ota_program, ota_erase };
    mock_init(&flash);
    ASSERT_TRUE(write_ok());
    ASSERT_FALSE(Flash_Contract_Boot_Usable(&ota_ops, &flash, OTA_PAGE_BYTES, NULL, NULL));
    ASSERT_FALSE(Flash_Contract_Boot_Usable(&ota_ops, &flash, 0u, &flash.eccd_hits, NULL));
    ASSERT_FALSE(Flash_Contract_Boot_Usable(&no_read, &flash, OTA_PAGE_BYTES, &flash.eccd_hits, NULL));
    ASSERT_FALSE(Flash_Contract_Boot_Usable(NULL, &flash, OTA_PAGE_BYTES, &flash.eccd_hits, NULL));
    ASSERT_EQ(flash.erase_count, 1);                      /* помилка викликача — не вирок сторінці */
    ASSERT_EQ((uint32_t)flash.mem[0], OTA_CONTRACT_MAGIC);
}

TEST(test_refused_erase_leaves_the_old_contract_and_the_page_says_so) {
    /* Стирання відмовило тричі: біжить стара версія — і сторінка каже саме її, хоч приплив уже новий. */
    uint32_t ver = 0;
    mock_init(&flash);
    ASSERT_TRUE(write_ver(41u));
    flash.die_on_erase = -1;
    ASSERT_FALSE(install(NULL));
    ASSERT_TRUE(boot(&ver));
    ASSERT_EQ(ver, 41u);
}

/* ── [SEC.20] випадкові поломки: VM ніколи не дістає чужого тіла, а сторінка не бреше про версію ── */
static uint64_t rng_state;
static uint64_t rng(void) { rng_state ^= rng_state << 13; rng_state ^= rng_state >> 7; rng_state ^= rng_state << 17; return rng_state; }
typedef struct { uint64_t m[OTA_PAGE_DWS]; uint8_t bad[OTA_PAGE_DWS]; int dead; int storm; volatile uint32_t hits; } Wild;
static uint64_t wild_read(void *io, uint32_t off) {
    Wild *w = (Wild *)io;
    if (w->bad[off / 8u]) { w->hits++; return 0u; }
    return w->m[off / 8u];
}
static int wild_program(void *io, uint32_t off, uint64_t v) {
    Wild *w = (Wild *)io; const uint32_t i = off / 8u;
    if (w->dead || w->bad[i] || w->m[i] != FF64) return 0;
    if (w->storm && rng() % 300u == 0u) {                 /* живлення зникло посеред dw */
        w->dead = 1;
        if (rng() & 1u) { w->m[i] = v | rng(); w->bad[i] = (uint8_t)(rng() & 1u); }
        return 0;
    }
    if (w->storm && rng() % 300u == 0u) return 0;         /* відмова HAL */
    w->m[i] = v;
    return 1;
}
static int wild_erase(void *io, uint8_t page) {
    Wild *w = (Wild *)io;
    if (w->dead || page != OTA_CONTRACT_PAGE) return 0;
    const uint64_t kind = w->storm ? rng() % 8u : 7u;     /* 0 відмова · 1 знос · 2 обрив · решта — чисто */
    if (kind == 0u) return 0;
    for (uint32_t i = 0; i < OTA_PAGE_DWS; i++) {
        if (kind <= 2u && rng() % 4u == 0u) {
            if (kind == 2u) { w->m[i] |= rng(); w->bad[i] = (uint8_t)(rng() % 64u == 0u); }
            continue;                                     /* стара комірка вціліла чи напівстерта */
        }
        w->m[i] = FF64; w->bad[i] = 0u;
    }
    if (kind == 2u) { w->dead = 1; return 0; }
    return 1;
}
static int wild_holds(const Wild *w, const uint8_t *b, uint16_t n) {
    for (uint32_t i = 0; i < OTA_PAGE_DWS - 1u; i++) {
        uint64_t v = FF64;
        for (uint32_t k = 0; k < 8u; k++) if (i * 8u + k < n) { v &= ~(0xFFull << (8u * k)); v |= (uint64_t)b[i * 8u + k] << (8u * k); }
        if (w->bad[i] || w->m[i] != v) return 0;
    }
    return 1;
}
TEST(test_random_faults_never_hand_garbage_to_the_vm_or_lie_about_the_version) {
    static const FlashKvOps ops = { wild_read, wild_program, wild_erase };
    static Wild w;
    int installed = 0, kept_old = 0, baseline = 0;
    rng_state = 0x20261223ull;
    for (int run = 0; run < 4000; run++) {
        uint8_t oldb[600], newb[1020];
        for (unsigned k = 0; k < sizeof oldb; k++) oldb[k] = (uint8_t)rng();
        for (unsigned k = 0; k < sizeof newb; k++) newb[k] = (uint8_t)rng();
        memcpy(oldb, "RITE", 4); memcpy(newb, "RITE", 4);
        const uint16_t n = (uint16_t)(200u + rng() % 820u);
        memset(&w, 0, sizeof w); memset(w.m, 0xFF, sizeof w.m);
        ASSERT_TRUE(Flash_Write_Contract(&ops, &w, OTA_PAGE_BYTES, &w.hits, oldb, sizeof oldb, 41u));
        w.storm = 1;
        const int said = Flash_Contract_Install(&ops, &w, OTA_PAGE_BYTES, &w.hits, newb, n, 42u, NULL, NULL);
        w.storm = 0; w.dead = 0;                          /* живлення повернулось — старт */
        uint32_t ver = 0;
        const int live = Flash_Contract_Boot_Usable(&ops, &w, OTA_PAGE_BYTES, &w.hits, &ver);
        if (said) ASSERT_TRUE(live && ver == 42u);        /* «записано» — отже, біжить */
        if (live && ver == 42u) { ASSERT_TRUE(wild_holds(&w, newb, n)); installed++; }
        else if (live) { ASSERT_EQ(ver, 41u); ASSERT_TRUE(wild_holds(&w, oldb, sizeof oldb)); kept_old++; }
        else baseline++;
    }
    ASSERT_TRUE(installed > 1000 && kept_old > 0 && baseline > 100);   /* усі три кінці справді траплялись */
}

int main(void) {
    printf("\n[FW.52-г · SEC.20] Flash_Write_Contract — OTA contract blob writer\n");
    printf("══════════════════════════════════════════════════════════════\n");
    printf("\n— Запис + лічення —\n");
    RUN(test_write_roundtrip);
    RUN(test_full_write_dw_count);
    RUN(test_trailer_is_crc32_of_the_page_and_the_version);
    printf("\n— Power-cut (magic-LAST safety) —\n");
    RUN(test_magic_written_last);
    RUN(test_powercut_midbody_no_magic);
    RUN(test_powercut_first_program_no_magic);
    RUN(test_erase_failure_aborts);
    printf("\n— Валідація входу —\n");
    RUN(test_rejects_undersize);
    RUN(test_body_must_leave_room_for_the_trailer);
    RUN(test_a_body_without_rite_is_never_proven);
    RUN(test_rejects_null);
    printf("\n— [SEC.20] Сторінка судиться цілком до VM —\n");
    RUN(test_page_valid_reads_every_dw_and_names_the_version);
    RUN(test_page_with_an_unreadable_dw_is_refused_wherever_it_sits);
    RUN(test_unreadable_dw_is_refused_even_where_zero_is_the_true_content);
    RUN(test_any_single_changed_bit_is_refused);
    RUN(test_earlier_unreadable_reads_are_not_blamed_on_the_page);
    RUN(test_page_valid_fails_closed_on_empty_arguments);
    printf("\n— [SEC.20] Запис доведено, збій повторено з RAM —\n");
    RUN(test_write_is_refused_when_the_page_does_not_read_back);
    RUN(test_install_retries_from_ram_and_stops_at_success);
    RUN(test_install_gives_up_after_three_writes);
    RUN(test_install_does_not_repeat_when_the_gate_closes);
    printf("\n— [SEC.20] Вердикт старту —\n");
    RUN(test_boot_takes_a_whole_contract_and_leaves_the_page_alone);
    RUN(test_boot_without_rite_is_embedded_and_never_erases);
    RUN(test_boot_erases_a_torn_page_under_rite_and_the_next_boot_is_quiet);
    RUN(test_boot_survives_a_refused_erase_and_retries_on_the_next_boot);
    RUN(test_boot_keeps_a_contract_after_one_bad_read);
    RUN(test_boot_with_empty_arguments_never_erases_a_good_contract);
    RUN(test_refused_erase_leaves_the_old_contract_and_the_page_says_so);
    printf("\n— [SEC.20] Випадкові поломки —\n");
    RUN(test_random_faults_never_hand_garbage_to_the_vm_or_lie_about_the_version);
    printf("\n══════════════════════════════════════════════════════════════\n");
    printf("Passed: %d, Failed: %d\n", tests_passed, tests_failed);
    return tests_failed == 0 ? 0 : 1;
}
