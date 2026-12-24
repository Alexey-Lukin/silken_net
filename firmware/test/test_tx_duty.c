// SPDX-License-Identifier: AGPL-3.0-or-later
/*
 * test_tx_duty.c — [FW.61] лімітер робочого циклу TX Королеви (≤ 1 % / година).
 *
 * Головний пін — ВЛАСТИВІСТЬ, а не приклад: жадібний відправник дванадцять
 * годин стукає в лімітер щосекунди, і після КОЖНОГО дозволеного кадру точна
 * сума ефіру за останню годину (з власного журналу тесту, не з лімітера) не
 * перевищує 36 с. Дзеркальний пін — невакуумність: лімітер, що не пускає
 * нічого, пройшов би першу перевірку зеленим, тож окремо вимірюємо, що
 * пропускна здатність не нижча за чесну (бюджет мінус резерв маяка, за
 * вирахуванням 5-хв запасу кошика).
 *
 * Збірка/прогін: make -C firmware/test tx_duty
 */

#include <stdio.h>
#include <stdint.h>

#include "../common/ota_rerequest_wire.h"   /* скільки блоків у найдовшій кампанії */
#include "../queen/tx_duty.h"

static int g_tests_run = 0;
static int g_tests_failed = 0;

#define ASSERT_EQ(actual, expected) do { \
    long long a_ = (long long)(actual); \
    long long e_ = (long long)(expected); \
    g_tests_run++; \
    if (a_ != e_) { \
        printf("  FAIL %s:%d — %s: отримано %lld, очікувано %lld\n", \
               __FILE__, __LINE__, #actual, a_, e_); \
        g_tests_failed++; \
    } \
} while (0)

#define ASSERT_TRUE(cond) ASSERT_EQ(!!(cond), 1)

/* Стеля: на відміну від ASSERT_TRUE друкує, СКІЛЬКИ вийшло. */
#define ASSERT_AT_MOST(actual, limit) do { \
    long long a_ = (long long)(actual); \
    long long l_ = (long long)(limit); \
    g_tests_run++; \
    if (a_ > l_) { \
        printf("  FAIL %s:%d — %s: отримано %lld, стеля %lld\n", \
               __FILE__, __LINE__, #actual, a_, l_); \
        g_tests_failed++; \
    } \
} while (0)

/* Ефір 16-Б кадру @ SF9 — те, що віддає драйвер (`Lora_Phy_Time_On_Air_Ms`);
 * лімітеру число байдуже, тест бере реальне, щоб лічба кадрів була впізнавана. */
#define AIR16 165u

#define MIN_MS (60u * 1000u)

/* Порожнім журнал буває не від старту, а через 65 хв після нього. */
static void ledger_empty_at(TxDutyLedger *l, uint32_t t)
{
    Tx_Duty_Init(l, t - 65u * MIN_MS);
}

static unsigned send_greedy(TxDutyLedger *l, uint32_t now, TxDutyClass cls, unsigned max)
{
    unsigned n = 0;
    while (n < max && Tx_Duty_Allows(l, now, AIR16, cls)) {
        Tx_Duty_Charge(l, now, AIR16);
        n++;
    }
    return n;
}

/* BULK зупиняється на бюджеті мінус резерв; резерв лишається маякові. */
static void test_bulk_stops_before_beacon_reserve(void)
{
    TxDutyLedger l;
    uint32_t t = 1000u;
    ledger_empty_at(&l, t);

    unsigned bulk = send_greedy(&l, t, TX_DUTY_BULK, 1000u);
    ASSERT_EQ(bulk, (TX_DUTY_BUDGET_MS - TX_DUTY_BEACON_RESERVE_MS) / AIR16);   /* 196 */
    ASSERT_EQ(Tx_Duty_Allows(&l, t, AIR16, TX_DUTY_BULK), 0);

    unsigned beacons = send_greedy(&l, t, TX_DUTY_BEACON, 1000u);
    ASSERT_EQ(bulk * AIR16 + beacons * AIR16 <= TX_DUTY_BUDGET_MS, 1);
    ASSERT_EQ(beacons, (TX_DUTY_BUDGET_MS - bulk * AIR16) / AIR16);             /* 22 */
    ASSERT_EQ(Tx_Duty_Allows(&l, t, AIR16, TX_DUTY_BEACON), 0);
}

/* Відмова нічого не списує — інакше стукіт у зачинені двері сам би їх тримав. */
static void test_denied_frame_charges_nothing(void)
{
    TxDutyLedger l;
    uint32_t t = 5000u;
    ledger_empty_at(&l, t);
    (void)send_greedy(&l, t, TX_DUTY_BEACON, 1000u);
    uint32_t before = Tx_Duty_Spent_Ms(&l, t);
    for (int i = 0; i < 50; i++) ASSERT_EQ(Tx_Duty_Allows(&l, t, AIR16, TX_DUTY_BULK), 0);
    ASSERT_EQ(Tx_Duty_Spent_Ms(&l, t), before);
}

/* Бюджет повертається лише тоді, коли кошик із витратою виїхав за кільце:
 * на 60-й хвилині він ще в історії (5-хв запас — ціна ковзного вікна),
 * на 65-й — уже ні. */
static void test_budget_returns_only_after_ring(void)
{
    TxDutyLedger l;
    uint32_t t0 = 777u;
    ledger_empty_at(&l, t0);
    (void)send_greedy(&l, t0, TX_DUTY_BULK, 1000u);

    ASSERT_EQ(Tx_Duty_Allows(&l, t0 + 30u * MIN_MS, AIR16, TX_DUTY_BULK), 0);
    ASSERT_EQ(Tx_Duty_Allows(&l, t0 + 60u * MIN_MS, AIR16, TX_DUTY_BULK), 0);
    ASSERT_EQ(Tx_Duty_Allows(&l, t0 + 65u * MIN_MS, AIR16, TX_DUTY_BULK), 1);
    ASSERT_EQ(Tx_Duty_Spent_Ms(&l, t0 + 65u * MIN_MS), 0u);
}

/* HAL_GetTick розгортається раз на 49.7 доби — межа не сміє ані відкрити
 * бюджет передчасно, ані замкнути його назавжди. */
static void test_tick_wraparound(void)
{
    TxDutyLedger l;
    uint32_t t0 = 0xFFFFFFFFu - 1000u;   /* за секунду до wrap */
    ledger_empty_at(&l, t0);
    (void)send_greedy(&l, t0, TX_DUTY_BULK, 1000u);

    ASSERT_EQ(Tx_Duty_Allows(&l, t0 + 30u * MIN_MS, AIR16, TX_DUTY_BULK), 0); /* після wrap */
    ASSERT_EQ(Tx_Duty_Allows(&l, t0 + 65u * MIN_MS, AIR16, TX_DUTY_BULK), 1);
}

/* Довга тиша (понад кільце за одним кроком) чистить усе. */
static void test_long_silence_clears_ring(void)
{
    TxDutyLedger l;
    ledger_empty_at(&l, 42u);
    (void)send_greedy(&l, 42u, TX_DUTY_BEACON, 1000u);
    ASSERT_EQ(Tx_Duty_Spent_Ms(&l, 42u + 10u * 60u * MIN_MS), 0u);
    ASSERT_EQ(send_greedy(&l, 42u + 10u * 60u * MIN_MS, TX_DUTY_BULK, 1000u),
              (TX_DUTY_BUDGET_MS - TX_DUTY_BEACON_RESERVE_MS) / AIR16);
}

/* 🔴 Серце файлу — стеля ковзного вікна на довільному трафіку. Журнал кадрів
 * веде ТЕСТ, а не лімітер, тож лімітер не атестує сам себе. Трафік: жадібний
 * BULK щосекунди + маяк щоп'ятнадцять хвилин + LCG-сплески «hello» (перемотка
 * маяка) — дванадцять годин. */
#define LOG_MAX 4096u
static uint32_t g_log_t[LOG_MAX];
static unsigned g_log_n;

static uint32_t air_in_last_hour(uint32_t now)
{
    uint32_t sum = 0u;
    for (unsigned i = 0; i < g_log_n; i++) {
        if (now - g_log_t[i] < TX_DUTY_WINDOW_MS) sum += AIR16;
    }
    return sum;
}

/* tick — те, що бачить лімітер; wall — те, що бачить регулятор. Розходяться вони на скиді. */
static void try_send(TxDutyLedger *l, uint32_t tick, uint32_t wall, TxDutyClass cls, uint32_t *worst)
{
    if (!Tx_Duty_Allows(l, tick, AIR16, cls)) return;
    Tx_Duty_Charge(l, tick, AIR16);
    if (g_log_n < LOG_MAX) g_log_t[g_log_n++] = wall;
    uint32_t h = air_in_last_hour(wall);
    if (h > *worst) *worst = h;
}

static void test_sliding_hour_never_exceeds_budget(void)
{
    TxDutyLedger l;
    g_log_n = 0u;
    uint32_t worst = 0u;
    uint32_t lcg = 12345u;
    const uint32_t t0 = 3u;
    ledger_empty_at(&l, t0);

    for (uint32_t s = 0; s < 12u * 3600u; s++) {
        uint32_t now = t0 + s * 1000u;
        try_send(&l, now, now, TX_DUTY_BULK, &worst);
        if (s % 900u == 0u) try_send(&l, now, now, TX_DUTY_BEACON, &worst);
        lcg = lcg * 1103515245u + 12345u;
        if ((lcg >> 16) % 97u == 0u) try_send(&l, now, now, TX_DUTY_BEACON, &worst);
    }
    ASSERT_TRUE(g_log_n < LOG_MAX);            /* журнал не обрізано — вимір повний */
    ASSERT_TRUE(worst <= TX_DUTY_BUDGET_MS);   /* стеля ковзного вікна */
    /* Невакуумність: маяки теж сидять у сумі, яку бачить BULK (резерв — це
     * «останні 3.6 с лише маякові», не окремий рахунок), тож за першу годину
     * ефіру пройшло не менше за стелю BULK, округлену до цілого кадру. */
    ASSERT_TRUE(air_in_last_hour(t0 + 3599u * 1000u) >=
                ((TX_DUTY_BUDGET_MS - TX_DUTY_BEACON_RESERVE_MS) / AIR16) * AIR16);
}

/* Регулятор лічить годину стінним часом і скидів не бачить, а журнал лімітера — в RAM. Жадібний
 * відправник переживає скиди: тік щоразу з нуля, журнал тесту — далі. Повертає найгіршу годину. */
static uint32_t worst_hour_with_resets(uint32_t every_min, uint32_t hours)
{
    TxDutyLedger l;
    uint32_t worst = 0u, boot_s = 0u;
    g_log_n = 0u;
    Tx_Duty_Init(&l, 0u);
    for (uint32_t s = 0; s < hours * 3600u; s++) {
        if (s - boot_s == every_min * 60u) {
            boot_s = s;
            Tx_Duty_Init(&l, 0u);
        }
        try_send(&l, (s - boot_s) * 1000u, s * 1000u, TX_DUTY_BULK, &worst);
        try_send(&l, (s - boot_s) * 1000u, s * 1000u, TX_DUTY_BEACON, &worst);
    }
    return worst;
}

static void test_reset_does_not_open_a_second_budget(void)
{
    ASSERT_AT_MOST(worst_hour_with_resets(150u, 12u), TX_DUTY_BUDGET_MS);
    ASSERT_TRUE(g_log_n > (TX_DUTY_BUDGET_MS / AIR16));      /* між скидами ефір живий */
    ASSERT_AT_MOST(worst_hour_with_resets(66u, 12u), TX_DUTY_BUDGET_MS);
    ASSERT_AT_MOST(worst_hour_with_resets(7u, 12u), TX_DUTY_BUDGET_MS);   /* петля скидів */
}

/* Ціна того самого: після старту ефіру немає ні в кого, але й не довше за кільце. */
static void test_air_is_closed_for_an_hour_after_start(void)
{
    TxDutyLedger l;
    const uint32_t t0 = 20000u;
    Tx_Duty_Init(&l, t0);
    ASSERT_EQ(Tx_Duty_Allows(&l, t0, AIR16, TX_DUTY_BEACON), 0);
    ASSERT_EQ(Tx_Duty_Allows(&l, t0 + 60u * MIN_MS, AIR16, TX_DUTY_BEACON), 0);
    ASSERT_EQ(Tx_Duty_Allows(&l, t0 + 65u * MIN_MS, AIR16, TX_DUTY_BEACON), 1);
    ASSERT_EQ(Tx_Duty_Allows(&l, t0 + 65u * MIN_MS, AIR16, TX_DUTY_BULK), 1);
}

/* Хвиля найдовшої кампанії — тіло й печатка поспіль — лімітера не торкається. */
static void test_longest_campaign_is_not_paced(void)
{
    TxDutyLedger l;
    ledger_empty_at(&l, 11u);
    ASSERT_EQ(send_greedy(&l, 11u, TX_DUTY_BULK, OTA_REQ_BODY_CAP + OTA_SEAL_TRAILER_CHUNKS),
              OTA_REQ_BODY_CAP + OTA_SEAL_TRAILER_CHUNKS);
}

/* Ціна лімітера: попит, довший за бюджет (борги рою, FW.68), розтягується. 749 блоків
 * поспіль закінчуються не раніше ніж за три години — чотири годинні порції по 196.
 * Верхня межа — невакуумність: кільце з 5-хв кошиків додає до кожної порції ≤ 5 хв. */
static void test_sustained_demand_is_paced_over_hours(void)
{
    TxDutyLedger l;
    ledger_empty_at(&l, 11u);
    const unsigned frames = 749u;
    unsigned sent = 0u;
    uint32_t done_s = 0u;
    for (uint32_t s = 0; s < 6u * 3600u && sent < frames; s++) {
        uint32_t now = 11u + s * 1000u;
        if (Tx_Duty_Allows(&l, now, AIR16, TX_DUTY_BULK)) {
            Tx_Duty_Charge(&l, now, AIR16);
            if (++sent == frames) done_s = s;
        }
    }
    ASSERT_EQ(sent, frames);
    ASSERT_TRUE(done_s >= 3u * 3600u);               /* ≥ 3 год: стеля тримає */
    ASSERT_TRUE(done_s <= 3u * 3600u + 25u * 60u);   /* ≤ 3 год 25 хв: не зайва суворість */
}

int main(void)
{
    printf("── test_tx_duty: FW.61 лімітер робочого циклу TX Королеви ──\n");

    printf("test_bulk_stops_before_beacon_reserve\n");  test_bulk_stops_before_beacon_reserve();
    printf("test_denied_frame_charges_nothing\n");      test_denied_frame_charges_nothing();
    printf("test_budget_returns_only_after_ring\n");    test_budget_returns_only_after_ring();
    printf("test_tick_wraparound\n");                   test_tick_wraparound();
    printf("test_long_silence_clears_ring\n");          test_long_silence_clears_ring();
    printf("test_sliding_hour_never_exceeds_budget\n"); test_sliding_hour_never_exceeds_budget();
    printf("test_reset_does_not_open_a_second_budget\n");   test_reset_does_not_open_a_second_budget();
    printf("test_air_is_closed_for_an_hour_after_start\n"); test_air_is_closed_for_an_hour_after_start();
    printf("test_longest_campaign_is_not_paced\n");        test_longest_campaign_is_not_paced();
    printf("test_sustained_demand_is_paced_over_hours\n"); test_sustained_demand_is_paced_over_hours();

    printf("──────────────────────────────────────────────────────────\n");
    printf("PASS: %d  FAIL: %d\n", g_tests_run - g_tests_failed, g_tests_failed);
    return g_tests_failed == 0 ? 0 : 1;
}
