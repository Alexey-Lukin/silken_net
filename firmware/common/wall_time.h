// SPDX-License-Identifier: AGPL-3.0-or-later
/*
 * wall_time.h — wall-clock delta/elapsed helpers (One-Home: Soldier firmware
 * ТА host-тести компілюють цей самий код — без копій).
 *
 * [FW.49] `HAL_GetTick()` (SysTick) заморожений у STOP2 → будь-яка tick-різниця
 * міряє лише active-час циклу, а НЕ wall-інтервал між пробудженнями. Це
 * фальсифікувало delta_t (вхід балів m(delta_t)): active-час ~секунди
 * → бал m(delta_t) притиснутий біля максимуму → усі вузли на максимумі балів
 * → over-mint. Лік — читати free-running RTC-календар (LSE йде у STOP2) як
 * wall-секунди, а різницю рахувати через guard'и тут. Чиста арифметика, без HAL.
 *
 * Канон wake-семантики/часу — `03_01 §1.10` + `00_07` FW.49.
 */

#ifndef SILKEN_WALL_TIME_H
#define SILKEN_WALL_TIME_H

#include <stdint.h>

/*
 * delta_t між двома відліками wall-секунд із захистами:
 *   - cold-start (last == 0): попереднього циклу не було → unknown;
 *   - назад (now < last): годинник зсунули назад / RTC-аномалія → unknown;
 *   - неправдоподібно вперед (> max_plausible): календар щойно виставлено з
 *     beacon-UTC (стрибок епохи) або wrap → unknown (наступний цикл зміряє
 *     справжню різницю);
 *   - інакше: now − last.
 * unknown та max_plausible передаються параметром, щоб хедер лишався
 * config-free. Солдат передає сентинел «не виміряно» DELTA_T_UNKNOWN_S
 * (ARCH.102): «нейтральні» 60 с, що стояли тут доти, mruby мапить у
 * growth_points = МАКСИМУМ, тож відмова виміряти мінтила б найбільше.
 */
static inline uint32_t Silken_Wall_Delta_Seconds(uint32_t wall_now, uint32_t last_wall,
                                                 uint32_t unknown, uint32_t max_plausible)
{
    if (last_wall == 0u)       return unknown;    /* cold-start: немає попереднього */
    if (wall_now < last_wall)  return unknown;    /* зсув назад */
    uint32_t d = wall_now - last_wall;
    if (d > max_plausible)     return unknown;    /* стрибок епохи / wrap */
    return d;
}

/*
 * delta_t пробудження: кожне пробудження рухає базу на свій wall-відлік.
 */
static inline uint32_t Silken_Wake_Delta_Seconds(uint32_t wall_now, uint32_t *base_wall,
                                                 uint32_t unknown, uint32_t max_plausible)
{
    uint32_t d = Silken_Wall_Delta_Seconds(wall_now, *base_wall, unknown, max_plausible);
    *base_wall = wall_now;
    return d;
}

/*
 * Що йде в mruby і на дріт як вхід балів (контракт «wire = вхід GP», E.63 (г)):
 * EMA — лише прогріта, інакше сентинел (пара status 0 / GP 0 — 03_04 §4.3).
 * Сатурація u16 — ширина поля на дроті.
 */
static inline uint32_t Silken_Wake_Lorenz_Delta_T(uint8_t ema_warm, uint32_t ema_s,
                                                  uint32_t unknown)
{
    if (!ema_warm) return unknown;
    return (ema_s > 0xFFFFu) ? 0xFFFFu : ema_s;
}

/*
 * Скільки wall-секунд минуло від маркера (0 = маркер ще не виставлено → 0).
 * Monotonic-safe: зсув назад → 0. Для тривалостей-сторожів (FW.20-S2 drift
 * «давно не чули Королеву», FW.27-B «тиша у ефірі»), які раніше стояли на tick.
 */
static inline uint32_t Silken_Wall_Elapsed_Seconds(uint32_t wall_now, uint32_t since_wall)
{
    if (since_wall == 0u)      return 0u;   /* маркер не виставлено */
    if (wall_now < since_wall) return 0u;   /* зсув назад */
    return wall_now - since_wall;
}

/*
 * [SEC.42] Межа кроку годинника НАЗАД за маяком часу: підлога (ціла секунда маяка й
 * латентність ефіру) + дрейф від останнього синку. 100 ppm — допуск кварцу LSE (±20 ppm)
 * плюс його тягнення навантаженням («десятки ppm», 02_01 §3.1) із запасом; ⚠️ передумова —
 * RTC на LSE: на LSI (відсотки) чесний маяк клемпився б щоразу. Мітку синку губить кожен
 * скид SRAM, а календар у backup-домені тим часом несе дрейф від синку, тож без мітки межа
 * бере найдовшу тишу, яку дозволяє сторож синку на каденсі CCM-ери (1440 пробуджень ×
 * ≈ 1.8 год ≈ 108 діб), із запасом. Межа обмежує КРОК, не суму кроків.
 */
#define SILKEN_BEACON_BACKSTEP_FLOOR_S      2u
#define SILKEN_BEACON_BACKSTEP_DRIFT_DIV    10000u            /* 1 с на 10 000 с = 100 ppm */
#define SILKEN_BEACON_UNKNOWN_SINCE_S       (180u * 86400u)   /* мітку загублено скидом */

/*
 * [SEC.42] Куди ставити календар за маяком часу (03_05 §2.4). Уперед — як є: повтор дає
 * лише старі мітки, а майбутньої без KEYB не підробити. Назад — не далі за межу вище:
 * більший крок КЛЕМПИТЬСЯ до неї, а не ігнорується, тож Солдат, що побіг уперед,
 * сходиться до UTC. since_sync_wall — мітка останнього синку в часі календаря.
 */
static inline uint32_t Silken_Beacon_Clock_Target(uint32_t wall_now, uint32_t beacon_ts,
                                                  uint32_t since_sync_wall)
{
    if (beacon_ts >= wall_now) return beacon_ts;
    uint32_t elapsed = (since_sync_wall == 0u) ? SILKEN_BEACON_UNKNOWN_SINCE_S
                                               : Silken_Wall_Elapsed_Seconds(wall_now, since_sync_wall);
    uint32_t max_back = SILKEN_BEACON_BACKSTEP_FLOOR_S + elapsed / SILKEN_BEACON_BACKSTEP_DRIFT_DIV;
    uint32_t back = wall_now - beacon_ts;
    return (back <= max_back) ? beacon_ts : (wall_now - max_back);
}

/* Шов календаря: читання (0 = RTC не прочитано — на запіненому WL-HAL недосяжно, гілки на ньому
 * стоять на майбутнє й помиляються в бік довшого delta_t) і best-effort запис, який судить перечитування. */
typedef struct {
    uint32_t (*read_wall)(void);
    void     (*write_wall)(uint32_t unix_ts);
} SilkenCalendarOps;

/*
 * [SEC.42] Застосування маяка — ОДНА функція для main.c і host-тестів, разом зі станом,
 * який воно рухає. База delta_t іде за ФАКТИЧНИМ кроком календаря, перечитаним після
 * запису, а не за наміром: невдалий чи частковий запис (SetTime так, SetDate ні) гроші не
 * зачіпає, а наступний delta_t міряє справжній проміжок, хоч би звідки прийшов крок.
 * ⚠️ Залишок — до секунди на маяк (до двох, якщо секунда тікнула між читанням і записом), а
 * більше — коли між читанням до запису й перечитуванням після нього ядро стоїть понад
 * секунду (довге переривання, налагоджувач) чи збоїть RTCCLK: календар судиться цілими
 * секундами. Мітку синку й сторож рухає запис, що ліг (календар у
 * [ціль, ціль + 1]); сторож скидає лише повний синк — обрізаний крок не скидає.
 * Повертає 1, коли запис ліг.
 */
static inline uint8_t Silken_Beacon_Commit(const SilkenCalendarOps *ops, uint32_t beacon_ts,
                                           volatile uint32_t *sync_mark, uint32_t *wake_base,
                                           uint16_t *watchdog_wakeups)
{
    const uint32_t before = ops->read_wall();
    if (before == 0u) return 0u;
    const uint32_t target = Silken_Beacon_Clock_Target(before, beacon_ts, *sync_mark);
    ops->write_wall(target);
    const uint32_t after = ops->read_wall();
    // cppcheck-suppress identicalConditionAfterEarlyExit // між читаннями write_wall; 2.13 бере непрямий виклик за чистий
    if (after == 0u) {                          /* кроку не зміряти: вважаємо, що крок НАЗАД ліг */
        if (*wake_base != 0u && target < before) *wake_base -= before - target;
        return 0u;
    }
    // cppcheck-suppress duplicateExpression // те саме: after — перечитування ПІСЛЯ запису
    if (*wake_base != 0u) *wake_base += after - before;
    if (after != target && after != target + 1u) return 0u;   /* запис не ліг */
    *sync_mark = target;
    if (target == beacon_ts) *watchdog_wakeups = 0u;
    return 1u;
}

/*
 * [SEC.42] Маяк часу Королеви на дроті (16 Б ECB-плейнтексту). Складає його Silken_Beacon_Build,
 * читає Silken_Beacon_Receive — один дім розкладки на обидва боки ефіру:
 * [0x9C][unix_ts_be:u32][TDMA:4][auth|TTL][магія 'B'][padding:5].
 */
#define SILKEN_BEACON_MARKER          0x9Cu
#define SILKEN_BEACON_MAGIC_BYTE      0x42u   /* 'B' */
#define SILKEN_BEACON_PLAINTEXT_SIZE  16u
#define SILKEN_BEACON_AUTH_FLAG       0x80u   /* біт 7 байту 9: 1 — пряма трансляція Королеви, 0 — relay чи легасі */
#define SILKEN_BEACON_TTL_MASK        0x7Fu   /* нижні 7 біт байту 9 */
#define SILKEN_BEACON_QUEEN_TTL       2u      /* 1 relay-хоп (03_02 §5а) */

/* Байти 5..8 лишає нулями — «TDMA вимкнено»; розкладку вікон під гейтом дописує викликач.
 * Мовчати, коли часу немає, — теж його справа. */
static inline void Silken_Beacon_Build(uint8_t plain[SILKEN_BEACON_PLAINTEXT_SIZE], uint32_t unix_ts)
{
    for (uint8_t i = 0u; i < SILKEN_BEACON_PLAINTEXT_SIZE; i++) plain[i] = 0u;
    plain[0]  = SILKEN_BEACON_MARKER;
    plain[1]  = (uint8_t)(unix_ts >> 24);
    plain[2]  = (uint8_t)(unix_ts >> 16);
    plain[3]  = (uint8_t)(unix_ts >> 8);
    plain[4]  = (uint8_t)(unix_ts & 0xFFu);
    plain[9]  = (uint8_t)(SILKEN_BEACON_AUTH_FLAG | SILKEN_BEACON_QUEEN_TTL);
    plain[10] = SILKEN_BEACON_MAGIC_BYTE;
}

typedef struct {
    uint8_t  is_beacon;      /* кадр — маяк часу (довжина, маркер, магія) */
    uint8_t  committed;      /* календар поставлено, і запис ліг (Silken_Beacon_Commit) */
    uint8_t  authoritative;  /* біт авторитетності */
    uint32_t beacon_ts;      /* 0 — Королева ще не знала часу: розібрано, не застосовано */
} SilkenBeaconRx;

/*
 * [SEC.42] RX-гілка маяка ЦІЛКОМ — розбір і застосування — одна функція для main.c і host-тестів.
 * Доти розбір жив у main.c, а тест носив його ручну копію, тож дисципліну гілки тримав лише
 * текстовий носій (`check_sec42_calendar.py`), і п'ять раундів адверсара над ним щоразу
 * знаходили нові форми. Тепер носій пінить один виклик із тим самим станом.
 * Увесь коміт — від запису календаря до зсуву бази (init-режим RTC: мілісекунди, на збої
 * RTCCLK — до таймаутів HAL) — база в RAM неузгоджена з календарем; брауноут у цьому вікні
 * прапорця не потребує: PVD-рятівник пише в DR1 сентинел «не виміряно» ЗАВЖДИ (FW.49).
 */
static inline SilkenBeaconRx Silken_Beacon_Receive(const SilkenCalendarOps *ops, const uint8_t *plain,
                                                   uint16_t size, volatile uint32_t *sync_mark,
                                                   uint32_t *wake_base, uint16_t *watchdog_wakeups)
{
    SilkenBeaconRx rx = { 0u, 0u, 0u, 0u };
    if (size != SILKEN_BEACON_PLAINTEXT_SIZE || plain[0] != SILKEN_BEACON_MARKER ||
        plain[10] != SILKEN_BEACON_MAGIC_BYTE) {
        return rx;
    }
    rx.is_beacon     = 1u;
    rx.authoritative = (plain[9] & SILKEN_BEACON_AUTH_FLAG) ? 1u : 0u;
    rx.beacon_ts     = ((uint32_t)plain[1] << 24) | ((uint32_t)plain[2] << 16) |
                       ((uint32_t)plain[3] << 8)  | (uint32_t)plain[4];
    if (rx.beacon_ts != 0u) {
        rx.committed = Silken_Beacon_Commit(ops, rx.beacon_ts, sync_mark, wake_base, watchdog_wakeups);
    }
    return rx;
}

/*
 * [FW.20-S2 · ARCH.41-C] Зойк Солдата «Королево, час!» — uplink 0x56, один wire на два випадки: hello
 * холодного старту (ЗАМІСТЬ телеметрії, щопробудження, доки маяка не чули) і сторож тиші (ПОВЕРХ
 * телеметрії, з cooldown'ом). Королева відповідає маяком. SSOT опкодів — 03_01 §4.5а.
 *
 *   Byte 0     : SYNC_REQ_MARKER (0x56)
 *   Byte 1..4  : DID big-endian
 *   Byte 5..8  : secs_since_sync big-endian (uint32; 0 = ніколи не чули)
 *   Byte 9     : TTL (PANIC_TTL — пакет повинен пробитися через mesh)
 *   Byte 10    : SYNC_REQ_MAGIC_BYTE ('S' = 0x53): маркер — це й старший байт чийогось DID, тож
 *                Королева впізнає зойк лише за обома
 *   Byte 11..12: vcap_mv big-endian [ARCH.41-C] — мВ VDDA у hello
 *                (бекенд бачить шину й коли телеметрія відкладена; що вона
 *                каже про запас елемента, залежить від тракту — 03_01 §1.4)
 *   Byte 13..15: PAD = 0 (резерв під майбутні поля: pkt_seq, last_known_ts, ...)
 */
#define SYNC_REQ_MARKER                  0x56u
#define SYNC_REQ_MAGIC_BYTE              0x53u
#define SYNC_REQ_PACKET_SIZE             16u   /* Один AES-128-ECB блок (post-ARCH.42) */

/* Час-пороги — у ПРОБУДЖЕННЯХ, не мілісекундах: HAL_GetTick заморожений у
 * STOP2, tick-різниця міряла лише active-час (~2-5 с/цикл) і розтягувала
 * інтервали у ~6-15× wall (та сама пастка, що FW.27-B тиша). Цикл 26-32 с
 * (IWDG-вікно) → пробудження і є wall-квант Солдата. ⚠️ Правдиві ці пороги лише там, де
 * SRAM живе між пробудженнями І цикл ≈ 30 с, — такого режиму немає: цикл IWDG — це скид
 * (лічильники обнуляються щоразу), а WUT/STOP2 і Standby мають інший каденс; переведення
 * на wall-мітки — 00_07 FW.54. */
#define TIME_SYNC_DRIFT_THRESHOLD_WAKEUPS  1440u   /* ≈12 год без beacon'а → панікуємо */
#define TIME_SYNC_REQUEST_COOLDOWN_WAKEUPS 120u    /* ≈1 год між повторними зойками */
#ifndef TIME_SYNC_COLD_BOOT_GRACE_WAKEUPS          /* 0 — лише образ дня першого кадру (firmware/CMakeLists.txt) */
#define TIME_SYNC_COLD_BOOT_GRACE_WAKEUPS  20u     /* ≈10 хв після boot перш ніж панікувати */
#endif
#define SOLDIER_NOMINAL_CYCLE_S            30u     /* номінал циклу для wire-конверсії wakeups→сек */

/* Grace холодного старту: маяка ще не чули (sync_ts == 0), і вікно не вийшло — летить hello. */
static inline uint8_t Soldier_Grace_Hello(uint32_t sync_ts, uint16_t since_boot)
{
    return (uint8_t)(sync_ts == 0u && since_boot < TIME_SYNC_COLD_BOOT_GRACE_WAKEUPS);
}

/* Чи варто Солдату просити re-broadcast beacon'а? (wall-кванти = пробудження) 1 — просити.
 *   1. Ще не чули жодного beacon'а: перші TIME_SYNC_COLD_BOOT_GRACE_WAKEUPS терпимо тишу
 *      (замість телеметрії йде hello), після grace — просимо.
 *   2. Чули, але тиша вже ≈12 год пробуджень → просимо.
 *   3. Cooldown: просили <≈1 год пробуджень тому — не спамимо ефір; перше прохання
 *      (requested_ever == 0) проходить завжди. */
static inline uint8_t Soldier_Should_Request_Time_Sync(uint32_t sync_ts, uint16_t since_boot,
                                                       uint16_t since_sync, uint8_t requested_ever,
                                                       uint16_t since_request)
{
    if (requested_ever && since_request < TIME_SYNC_REQUEST_COOLDOWN_WAKEUPS) return 0u;
    if (sync_ts == 0u) return (uint8_t)(since_boot >= TIME_SYNC_COLD_BOOT_GRACE_WAKEUPS);
    return (uint8_t)(since_sync >= TIME_SYNC_DRIFT_THRESHOLD_WAKEUPS);
}

/* Приблизні секунди тиші від останнього beacon'а (0 якщо ще не чули) —
 * wire-поле 0x56 для масштабу дрейфу у Grafana: wakeups × номінал циклу.
 * Точність ±20% (цикл 26-32 с) — для алерту «не чув Королеву Y годин» досить. */
static inline uint32_t Soldier_Seconds_Since_Last_Sync(uint32_t sync_ts, uint16_t since_sync)
{
    if (sync_ts == 0u) return 0u;
    return (uint32_t)since_sync * SOLDIER_NOMINAL_CYCLE_S;
}

/* Перед TX плейн обгортають в AES-128-ECB як звичайний LoRa-пакет (post-ARCH.42). */
static inline void Build_Time_Sync_Request_Payload(uint8_t out[SYNC_REQ_PACKET_SIZE], uint32_t did,
                                                   uint32_t secs_since_sync, uint8_t ttl,
                                                   uint16_t vcap_mv)
{
    out[0]  = SYNC_REQ_MARKER;
    out[1]  = (uint8_t)(did >> 24);
    out[2]  = (uint8_t)(did >> 16);
    out[3]  = (uint8_t)(did >> 8);
    out[4]  = (uint8_t)(did & 0xFFu);
    out[5]  = (uint8_t)(secs_since_sync >> 24);
    out[6]  = (uint8_t)(secs_since_sync >> 16);
    out[7]  = (uint8_t)(secs_since_sync >> 8);
    out[8]  = (uint8_t)(secs_since_sync & 0xFFu);
    out[9]  = ttl;
    out[10] = SYNC_REQ_MAGIC_BYTE;
    out[11] = (uint8_t)(vcap_mv >> 8);
    out[12] = (uint8_t)(vcap_mv & 0xFFu);
    for (uint8_t i = 13; i < SYNC_REQ_PACKET_SIZE; i++) out[i] = 0;
}

/*
 * [FW.49 S1] Чи несе wall-значення справжній UTC? Незсинхований календар
 * біжить від RTC-default 2000-01-01 (946684800) — щоб перетнути цей поріг
 * (2020-09) без time-sync, вузол мусив би пропрацювати ~20 років. Дельтам
 * UTC не потрібен (календар free-running і так); абсолютність потрібна
 * epoch_day (SEC.11 cold-start деривація).
 */
#define SILKEN_WALL_UTC_MIN 1600000000u

static inline uint8_t Silken_Wall_Is_Utc(uint32_t wall_seconds)
{
    return (uint8_t)(wall_seconds >= SILKEN_WALL_UTC_MIN);
}

#define SILKEN_EPOCH_SECONDS     86400u

/* Дні від 1970-01-01 для громадянської дати (алгоритм Говарда Гіннанта,
 * days_from_civil) — точний, з високосними роками; валідний далеко за межі
 * RTC-діапазону STM32 (2000..2099). 2000-01-01 → 10957. */
static inline int32_t Silken_Days_From_Civil(int32_t y, uint32_t m, uint32_t d)
{
    y -= (m <= 2u) ? 1 : 0;
    int32_t  era = (y >= 0 ? y : y - 399) / 400;
    uint32_t yoe = (uint32_t)(y - era * 400);                /* [0, 399] */
    uint32_t mp  = (m + 9u) % 12u;                           /* Mar=0 .. Feb=11 */
    uint32_t doy = (153u * mp + 2u) / 5u + d - 1u;           /* [0, 365] */
    uint32_t doe = yoe * 365u + yoe / 4u - yoe / 100u + doy; /* [0, 146096] */
    return era * 146097 + (int32_t)doe - 719468;
}

/* [FW.49] Громадянський RTC-календар (BIN-поля) → unix-секунди. RTC STM32 —
 * 2000-based, тож year = RTC_DateTypeDef.Year + 2000. Дзеркалить
 * Days_From_Civil; 2000-01-01 00:00:00 → 946684800. Дає free-running
 * wall-clock (LSE йде у STOP2) для delta_t/drift без замороженого HAL_GetTick. */
static inline uint32_t Silken_Unix_From_Calendar(int32_t year, uint32_t month, uint32_t day,
                                                 uint32_t hh, uint32_t mm, uint32_t ss)
{
    int32_t days = Silken_Days_From_Civil(year, month, day);
    if (days < 0) days = 0;
    return (uint32_t)days * SILKEN_EPOCH_SECONDS + hh * 3600u + mm * 60u + ss;
}

/*
 * [FW.49 S1] unix-секунди → громадянський календар (інверсія, civil_from_days
 * Говарда Гіннанта). Пряма пара — Silken_Unix_From_Calendar вище; обидві тримають
 * roundtrip host-тести — розійтись мовчки не можуть. Споживач: запис
 * beacon-UTC у RTC-календар (HAL_RTC_SetDate/SetTime BIN), після чого
 * календар = абсолютний timebase для delta_t/epoch_day.
 */
static inline void Silken_Civil_From_Unix(uint32_t unix_ts,
                                          int32_t *year, uint32_t *month, uint32_t *day,
                                          uint32_t *hh, uint32_t *mm, uint32_t *ss)
{
    uint32_t secs_of_day = unix_ts % 86400u;
    *hh = secs_of_day / 3600u;
    *mm = (secs_of_day % 3600u) / 60u;
    *ss = secs_of_day % 60u;

    int32_t  z   = (int32_t)(unix_ts / 86400u) + 719468;
    int32_t  era = (z >= 0 ? z : z - 146096) / 146097;
    uint32_t doe = (uint32_t)(z - era * 146097);                              /* [0, 146096] */
    uint32_t yoe = (doe - doe / 1460u + doe / 36524u - doe / 146096u) / 365u; /* [0, 399] */
    int32_t  y   = (int32_t)yoe + era * 400;
    uint32_t doy = doe - (365u * yoe + yoe / 4u - yoe / 100u);                /* [0, 365] */
    uint32_t mp  = (5u * doy + 2u) / 153u;                                    /* [0, 11] */
    *day   = doy - (153u * mp + 2u) / 5u + 1u;                                /* [1, 31] */
    *month = (mp < 10u) ? (mp + 3u) : (mp - 9u);                              /* [1, 12] */
    *year  = y + ((*month <= 2u) ? 1 : 0);
}

/*
 * [FW.20-S2 #5] Молодший байт часу в CCM-кадрі — AAD, байт 4 (lora_ccm.h); 0 — час невідомий. Їде відкрито, бо
 * призначений сусідам, а читача на Солдатах немає: бекенд лише звіряє його MIC'ом. ⛔ [SEC.42] Годинника за ним
 * не ставити — ні назад, ні вперед (docs/03_05 §2.4, (ж) і (з)): байт повторюється кожні 256 с, тож старий кадр
 * зсував би час аж на 127 с у будь-який бік, а без ключа відправника його не автентифікувати.
 */
static inline uint8_t Soldier_Pack_Gossip_Ts_Byte(uint32_t unix_ts)
{
    return (uint8_t)(unix_ts & 0xFFu);
}

#endif /* SILKEN_WALL_TIME_H */
