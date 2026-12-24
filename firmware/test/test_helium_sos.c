// SPDX-License-Identifier: AGPL-3.0-or-later
/*
 * test_helium_sos.c — [ARCH.34 L3] Pure-половина Helium SOS-маяка Королеви.
 *
 * Build & run: make -C firmware/test helium
 *
 * Головний вектор — БАЙТ-У-БАЙТ фікстура бекенд-спеки
 * (spec/workers/helium_sos_worker_spec.rb#sos_payload: did=0xA1B2C3D4,
 * vcap=11800, err=1, uptime=5310, flags=0 → unpack "N n C C3 C"):
 * ті самі октети, які HeliumSosWorker#decode_sos розбере на бекенді.
 * Решта — тригер-таблиця канону 02_05 §6.1, його годинник за обертом тіка,
 * бюджет сліпоти (wrap-safe) і DID-парсер uid-рядка.
 */

#include "../queen/helium_sos.h"
#include "../queen/queen_time.h"   /* аптайм у хвилинах — ним лічать тишу й паузу */
#include <stdio.h>
#include <string.h>
#include <stdint.h>

#define ASSERT_EQ(a, b) do { \
    if ((a) != (b)) { \
        fprintf(stderr, "FAIL %s:%d  expected %lu got %lu\n", \
                __FILE__, __LINE__, (unsigned long)(b), (unsigned long)(a)); \
        return 1; \
    } \
} while (0)

#define ASSERT_MEM_EQ(a, b, n) do { \
    if (memcmp((a), (b), (n)) != 0) { \
        fprintf(stderr, "FAIL %s:%d  memory mismatch (%zu bytes)\n", \
                __FILE__, __LINE__, (size_t)(n)); \
        return 1; \
    } \
} while (0)

/* MAC-шов лінкується лише в adapter-TU (bench-фаза) — тут стаб, щоб TU
 * зібрався, якщо хтось потягне символ. Pure-тести його не кличуть. */
int Helium_Mac_SendSos(const uint8_t sos_frame[HELIUM_SOS_WIRE_LEN],
                       uint32_t deadline_ms)
{
    (void)sos_frame; (void)deadline_ms;
    return 0;
}

static int test_pack_backend_fixture(void) {
    /* Дзеркало sos_payload() бекенд-спеки: 11800 = 0x2E18, 5310 = 0x0014BE. */
    static const uint8_t expected[HELIUM_SOS_WIRE_LEN] = {
        0xA1, 0xB2, 0xC3, 0xD4,  /* queen_did BE   */
        0x2E, 0x18,              /* vcap_mv BE     */
        0x01,                    /* starlink_down  */
        0x00, 0x14, 0xBE,        /* uptime u24 BE  */
        0x00,                    /* flags          */
        0x00                     /* rsv            */
    };
    uint8_t out[HELIUM_SOS_WIRE_LEN];
    memset(out, 0xAA, sizeof out);
    Helium_Sos_Pack(out, 0xA1B2C3D4u, 11800u, HELIUM_ERR_STARLINK_DOWN,
                    5310u, 0u);
    ASSERT_MEM_EQ(out, expected, HELIUM_SOS_WIRE_LEN);
    printf("  test_pack_backend_fixture                                  ✅\n");
    return 0;
}

static int test_pack_uptime_saturates_u24(void) {
    uint8_t out[HELIUM_SOS_WIRE_LEN];
    Helium_Sos_Pack(out, 1u, 0u, HELIUM_ERR_LTE_DOWN, 0x01000000u, 0u);
    ASSERT_EQ(out[7], 0xFFu);
    ASSERT_EQ(out[8], 0xFFu);
    ASSERT_EQ(out[9], 0xFFu);
    /* Рівно стеля — без сатурації. */
    Helium_Sos_Pack(out, 1u, 0u, HELIUM_ERR_LTE_DOWN, 0x00FFFFFFu, 0u);
    ASSERT_EQ(out[7], 0xFFu);
    ASSERT_EQ(out[9], 0xFFu);
    printf("  test_pack_uptime_saturates_u24                             ✅\n");
    return 0;
}

static int test_should_fire_canon_gates(void) {
    /* Усі три умови канону + пауза ретрансміту — кожна поодинці глушить. T і R — найменші різниці
     * міток, за яких поріг справді минув: рівно на порозі ще могло бракувати до хвилини. */
    const uint32_t T = HELIUM_FALLBACK_THRESHOLD_MIN + 1u;
    const uint32_t R = HELIUM_SOS_REPEAT_MIN + 1u;
    ASSERT_EQ(Helium_Sos_Should_Fire(T, R, 50, 1), 1);     /* усе дозріло   */
    ASSERT_EQ(Helium_Sos_Should_Fire(T - 1, R, 50, 1), 0); /* тиша < порога */
    ASSERT_EQ(Helium_Sos_Should_Fire(T, R - 1, 50, 1), 0); /* ретрансміт-пауза */
    ASSERT_EQ(Helium_Sos_Should_Fire(T, R, 49, 1), 0);     /* буфер < 50%   */
    ASSERT_EQ(Helium_Sos_Should_Fire(T, R, 50, 0), 0);     /* Q2Q ще дихає  */
    ASSERT_EQ(Helium_Sos_Should_Fire(0, 0, 0, 0), 0);
    ASSERT_EQ(Helium_Sos_Should_Fire(1000, 1000, 100, 1), 1);
    /* ⚖️ ARCH.34 2026-09-10: здорова Королева мовчить рівно один каденс флашу
     * (+jitter) між двома успішними флашами — з ПОВНИМ буфером це ще не SOS.
     * Доти поріг 30 < 60 хв кричав на живому модемі при N ≈ 45–160 Солдатів. */
    ASSERT_EQ(Helium_Sos_Should_Fire(HELIUM_FLUSH_CADENCE_MIN, R, 100, 1), 0);
    ASSERT_EQ(Helium_Sos_Should_Fire(HELIUM_FLUSH_CADENCE_MIN + 1, R, 100, 1), 0);
    ASSERT_EQ(HELIUM_FALLBACK_THRESHOLD_MIN > HELIUM_FLUSH_CADENCE_MIN, 1);
    printf("  test_should_fire_canon_gates                               ✅\n");
    return 0;
}

/* Доставка раз на каденс флашу, востаннє о last_ok (0 — ні разу від старту), кеш повний від full_at. Мітки —
 * як у main.c, крок циклу хвилині не кратний, а судить справжній час у мілісекундах, без обертів тіка: крик
 * не стає раніше порога тиші чи паузи, а запізнюється щонайбільше на хвилину — ціна цілих хвилин у мітках. */
static int sos_keeps_true_time(uint64_t last_ok, uint64_t full_at, uint32_t days)
{
    const uint64_t minute = 60000u, step = 7919u;
    const uint64_t quiet_min = HELIUM_FALLBACK_THRESHOLD_MIN * minute;
    const uint64_t pause_min = HELIUM_SOS_REPEAT_MIN * minute;
    QueenUptime uptime = { 0 };
    uint32_t uplink_ok_min = 0u, sos_min = 0u;
    uint64_t uplink_ok_ms = 0u, sos_ms = 0u;

    for (uint64_t ms = 35000u; ms < (uint64_t)days * 86400000u; ms += step) {
        const uint32_t now = Queen_Uptime_Minutes(&uptime, (uint32_t)ms);
        ASSERT_EQ(now, ms / minute);

        if (ms <= last_ok && (last_ok - ms) % (HELIUM_FLUSH_CADENCE_MIN * minute) < step) {
            uplink_ok_min = now;
            uplink_ok_ms  = ms;
        }
        const uint64_t quiet = ms - uplink_ok_ms, pause = ms - sos_ms;
        const uint8_t  fill  = (ms >= full_at) ? 100u : 0u;
        const int      early = quiet < quiet_min || pause < pause_min;
        const int      late  = fill && quiet >= quiet_min + minute && pause >= pause_min + minute;
        const int      cries = Helium_Sos_Should_Fire(now - uplink_ok_min, now - sos_min, fill, 1);
        if (cries ? early : late) {
            fprintf(stderr, "FAIL %s: %s о %.2f хв — тиші %.2f хв, від минулого крику %.2f хв\n", __FILE__,
                    cries ? "крик зарано" : "крику немає", ms / 60000.0, quiet / 60000.0, pause / 60000.0);
            return 1;
        }
        if (cries) {
            sos_min = now;
            sos_ms  = ms;
        }
    }
    return 0;
}

static int test_dead_uplink_cries_past_the_tick_wrap(void) {
    /* Різниця тіків uint32 на 49,7-й добі тиші почалась би з нуля, і крик мовчав би 144 хв замість 30. */
    if (sos_keeps_true_time(0u, 0u, 120u)) return 1;
    /* Пауза — той самий оберт, лічений від старту: Королева, що оглухла за дві години до нього,
     * закричала б на 20 хв пізніше. */
    if (sos_keeps_true_time(71441u * 60000u, 0u, 60u)) return 1;
    printf("  test_dead_uplink_cries_past_the_tick_wrap                  ✅\n");
    return 0;
}

static int test_whole_minutes_never_cry_early(void) {
    /* Доставка й крик посеред хвилини: мітки губили б до 59 с, і крик ставав би за 121 хв тиші
     * замість 122, а пауза між криками — за 29 хв замість 30. */
    if (sos_keeps_true_time(10u * 60000u + 59900u, 0u, 1u)) return 1;
    if (sos_keeps_true_time(0u, 200u * 60000u + 59000u, 1u)) return 1;
    printf("  test_whole_minutes_never_cry_early                         ✅\n");
    return 0;
}

static int test_uptime_counts_a_long_turn(void) {
    /* Оберт циклу з флашем і його повторами триває хвилини — лічаться всі, а не одна. */
    QueenUptime uptime = { 0 };
    ASSERT_EQ(Queen_Uptime_Minutes(&uptime, 10u * 60000u + 30000u), 10u);
    ASSERT_EQ(Queen_Uptime_Minutes(&uptime, 11u * 60000u), 11u);
    printf("  test_uptime_counts_a_long_turn                             ✅\n");
    return 0;
}

static int test_error_code_at_trigger(void) {
    /* Причину питають лише ПІСЛЯ тригера, тож судимо її на заповненнях, на яких він стріляє:
     * доти обидва брали один поріг 50 %, і lte_down був недосяжний. */
    const uint32_t T = HELIUM_FALLBACK_THRESHOLD_MIN + 1u;
    const uint32_t R = HELIUM_SOS_REPEAT_MIN + 1u;
    uint8_t fill;
    for (fill = HELIUM_BUFFER_FILL_MIN_PCT; fill < 100u; fill++) {
        ASSERT_EQ(Helium_Sos_Should_Fire(T, R, fill, 1), 1);
        ASSERT_EQ(Helium_Sos_Error_Code(fill), HELIUM_ERR_LTE_DOWN);
    }
    ASSERT_EQ(Helium_Sos_Should_Fire(T, R, 100, 1), 1);
    ASSERT_EQ(Helium_Sos_Error_Code(100), HELIUM_ERR_BUFFER_PRESSURE);
    printf("  test_error_code_at_trigger                                 ✅\n");
    return 0;
}

static int test_blind_budget_wrap_safe(void) {
    ASSERT_EQ(Helium_Blind_Budget_Ok(1000u, 1000u + 19999u), 1);
    ASSERT_EQ(Helium_Blind_Budget_Ok(1000u, 1000u + 20000u), 0);
    /* HAL_GetTick wrap (49.7 діб): старт перед переповненням, кінець після. */
    ASSERT_EQ(Helium_Blind_Budget_Ok(0xFFFFFF00u, 0xFFFFFF00u + 5000u), 1);
    ASSERT_EQ(Helium_Blind_Budget_Ok(0xFFFFFFF0u, 0x00004E10u), 0); /* 20с рівно */
    ASSERT_EQ(Helium_Blind_Budget_Ok(0xFFFFFFF0u, 0x00000010u), 1); /* 32 мс     */
    printf("  test_blind_budget_wrap_safe                                ✅\n");
    return 0;
}

static int test_did_from_uid(void) {
    ASSERT_EQ(Helium_Did_From_Uid("SNET-Q-A1B2C3D4"), 0xA1B2C3D4u);
    ASSERT_EQ(Helium_Did_From_Uid("SNET-Q-00000001"), 0x00000001u);
    ASSERT_EQ(Helium_Did_From_Uid("UNPROV-DEADBEEF"), 0xDEADBEEFu);
    ASSERT_EQ(Helium_Did_From_Uid("snet-q-a1b2c3d4"), 0xA1B2C3D4u); /* lower hex */
    ASSERT_EQ(Helium_Did_From_Uid("SNET-Q-XYZ"), 0u);       /* не hex        */
    ASSERT_EQ(Helium_Did_From_Uid("SNET-Q-A1B2C3"), 0u);    /* короткий хвіст */
    ASSERT_EQ(Helium_Did_From_Uid("SNET-Q-A1B2C3D4E"), 0u); /* довгий хвіст  */
    ASSERT_EQ(Helium_Did_From_Uid("NODASH"), 0u);
    ASSERT_EQ(Helium_Did_From_Uid(""), 0u);
    ASSERT_EQ(Helium_Did_From_Uid(NULL), 0u);
    printf("  test_did_from_uid                                          ✅\n");
    return 0;
}

int main(void) {
    int fails = 0;
    printf("test_helium_sos — [ARCH.34] pure-половина SOS-маяка:\n");
    fails += test_pack_backend_fixture();
    fails += test_pack_uptime_saturates_u24();
    fails += test_should_fire_canon_gates();
    fails += test_dead_uplink_cries_past_the_tick_wrap();
    fails += test_whole_minutes_never_cry_early();
    fails += test_uptime_counts_a_long_turn();
    fails += test_error_code_at_trigger();
    fails += test_blind_budget_wrap_safe();
    fails += test_did_from_uid();
    if (fails) {
        fprintf(stderr, "❌ test_helium_sos: %d failed\n", fails);
        return 1;
    }
    printf("✅ test_helium_sos: всі тести зелені\n");
    return 0;
}
