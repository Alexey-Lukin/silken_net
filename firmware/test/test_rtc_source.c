// SPDX-License-Identifier: AGPL-3.0-or-later
/*
 * test_rtc_source.c — [FW.49 · FW.70] вибір джерела годинника логера (rtc_source.h) на підставному
 * backup-домені: без LSECSS RTCSEL міняє лише скид домену, а скид стирає календар і ознаку (RM0461 §6.1.3,
 * §6.4.30).
 *
 * Що ловить: зайвий скид домену (календар стерто там, де кварц живий чи відмову вже записано); відмову, якої
 * не запам'ятали; зміну RTCSEL без скиду; кварц, якого не спробували на платі після образу на LSI чи після
 * зняття живлення. Банк RTC-фічі за 03_01 §2.2 п. 6: порожній домен · крізь скид · бітфліп ознаки.
 * Чого не ловить: рук (привід, дільники, тайм-аут, чи HAL справді це робить) — їх судить зібраний образ на
 * віртуальній платі (tools/firmware/virtual_board, сцена quartz), а кварц модуля — лише стенд.
 *
 * Build: make -C firmware/test rtc_source
 */
#include <stdio.h>
#include <string.h>

#include "../common/rtc_source.h"

static int tests_passed = 0;
static int tests_failed = 0;

#define CHECK(cond, msg) do { \
    if (cond) { tests_passed++; } \
    else { tests_failed++; printf("  ❌ %s\n", msg); } \
} while (0)

/* Плата: домен (RTCSEL · ознака · котра епоха календаря) і кварц. */
static struct { uint32_t rtcsel, mark; int epoch, crystal; char log[16]; } B;
static int illegal;   /* запис RTCSEL без скиду домену: без LSECSS на кремнії не ліг би */

static void note(char c) { const size_t n = strlen(B.log); if (n + 1u < sizeof B.log) { B.log[n] = c; B.log[n + 1u] = '\0'; } }
static void select_source(uint32_t rtcsel)
{
    if (B.rtcsel != 0u && B.rtcsel != rtcsel) illegal++;
    else B.rtcsel = rtcsel;
}
static void    op_wipe(void)    { note('W'); B.rtcsel = 0u; B.mark = 0u; B.epoch++; }
static uint8_t op_run_lse(void) { note('E'); select_source(1u); return (uint8_t)B.crystal; }
static void    op_mark(void)    { note('M'); B.mark = SILKEN_RTC_LSE_DEAD_MAGIC; }
static void    op_run_lsi(void) { note('I'); select_source(2u); }
static const SilkenRtcOps ops = { .wipe = op_wipe, .run_lse = op_run_lse, .mark_dead = op_mark, .run_lsi = op_run_lsi };

/* Старт плати → що веде годинник; журнал рук — у B.log. */
static uint8_t boot(void)
{
    B.log[0] = '\0';
    Silken_Rtc_Start(Silken_Rtc_Source(B.rtcsel, B.mark), &ops);
    return Silken_Rtc_Source(B.rtcsel, B.mark);
}
static void board(uint32_t rtcsel, int crystal) { memset(&B, 0, sizeof B); B.rtcsel = rtcsel; B.crystal = crystal; }

static void test_source_table(void)
{
    const uint32_t m = SILKEN_RTC_LSE_DEAD_MAGIC;
    CHECK(Silken_Rtc_Source(0u, 0u) == SILKEN_RTC_LSI, "порожній домен — ще не кварц, відмови немає");
    CHECK(Silken_Rtc_Source(1u, 0u) == SILKEN_RTC_LSE, "RTCSEL = 01 — кварц");
    CHECK(Silken_Rtc_Source(2u, 0u) == SILKEN_RTC_LSI, "RTCSEL = 10 без ознаки — LSI, кварцу не пробували");
    CHECK(Silken_Rtc_Source(2u, m) == SILKEN_RTC_LSE_DEAD, "RTCSEL = 10 з ознакою — LSI після відмови кварцу");
    CHECK(Silken_Rtc_Source(1u, m) == SILKEN_RTC_LSE, "RTC на кварці — ознака нічого не важить");
    CHECK(Silken_Rtc_Source(0u, m) == SILKEN_RTC_LSI, "ознака без обраного джерела — старт обірвано, пробуємо наново");
    CHECK(Silken_Rtc_Source(3u, m) == SILKEN_RTC_LSI, "HSE32/32 наш образ не ставить — не джерело, домен буде скинуто");
}

static void test_first_power_on_takes_the_crystal_and_keeps_it(void)
{
    board(0u, 1);
    CHECK(boot() == SILKEN_RTC_LSE && !strcmp(B.log, "WE"), "перше ввімкнення: домен, кварц");
    const int epoch = B.epoch;
    for (int i = 0; i < 3; i++) CHECK(boot() == SILKEN_RTC_LSE && !strcmp(B.log, "E"), "скид плати: кварц лишився, домену не чіпали");
    CHECK(B.epoch == epoch, "календар іде крізь скиди плати");
}

static void test_board_from_an_lsi_image_moves_to_the_crystal(void)
{
    board(2u, 1);
    CHECK(boot() == SILKEN_RTC_LSE && !strcmp(B.log, "WE"), "після образу на LSI перший же старт переходить на кварц");
}

static void test_dead_crystal_is_remembered(void)
{
    for (uint32_t before = 0u; before <= 2u; before += 2u) {   /* перше ввімкнення · плата після образу на LSI */
        board(before, 0);
        CHECK(boot() == SILKEN_RTC_LSE_DEAD && !strcmp(B.log, "WEWMI"), "кварцу немає: LSI й ознака");
        const int epoch = B.epoch;
        for (int i = 0; i < 3; i++) CHECK(boot() == SILKEN_RTC_LSE_DEAD && !strcmp(B.log, "I"), "далі кварцу не пробують");
        CHECK(B.epoch == epoch, "календаря щоразу не стирають");
    }
}

static void test_crystal_that_stops_mid_season(void)
{
    board(0u, 1);
    (void)boot();
    B.crystal = 0;
    CHECK(boot() == SILKEN_RTC_LSE_DEAD && !strcmp(B.log, "EWMI"), "кварц став: LSI новою епохою");
    const int epoch = B.epoch;
    B.crystal = 1;                                             /* ожив — до зняття живлення лишаємось на LSI */
    CHECK(boot() == SILKEN_RTC_LSE_DEAD && B.epoch == epoch, "ожилий кварц календаря не рве");
    B.rtcsel = B.mark = 0u;                                    /* елемент міняли: домен порожній */
    CHECK(boot() == SILKEN_RTC_LSE, "з новим елементом кварц пробують знову");
}

static void test_mark_bit_flip_is_not_a_mark(void)
{
    for (int bit = 0; bit < 32; bit++)
        CHECK(Silken_Rtc_Source(2u, SILKEN_RTC_LSE_DEAD_MAGIC ^ (1UL << bit)) == SILKEN_RTC_LSI, "бітфліп ознаки → кварц пробують знову");
}

int main(void)
{
    printf("[FW.49 · FW.70] rtc_source.h — кварц чи LSI\n");
    test_source_table();
    test_first_power_on_takes_the_crystal_and_keeps_it();
    test_board_from_an_lsi_image_moves_to_the_crystal();
    test_dead_crystal_is_remembered();
    test_crystal_that_stops_mid_season();
    test_mark_bit_flip_is_not_a_mark();
    CHECK(illegal == 0, "RTCSEL не міняли без скиду домену");
    printf("  %d passed, %d failed\n", tests_passed, tests_failed);
    return tests_failed == 0 ? 0 : 1;
}
