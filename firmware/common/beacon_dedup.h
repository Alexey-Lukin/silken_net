// SPDX-License-Identifier: AGPL-3.0-or-later
/*
 * beacon_dedup.h — [FW.20-S2 4/5] anti-storm журнал поколінь Time Beacon і рішення Провідника,
 * чи нести маяк далі (Soldier_Try_Relay_Time_Beacon, внизу).
 *
 * Навіщо: повний mesh-relay дозволяє Провіднику нести далі ВЖЕ relay'ні
 * маяки (auth=0) — auth-біт перестає бути єдиним глушником шторму.
 * Королева маячить і кожні ~15 хв, і reflex'ом на зойк 0x56 (перемотка
 * такту), тож одне покоління часу лунає в ефірі кілька разів; при TTL≥3 додається
 * луна Провідник↔Провідник. Без журналу «це покоління я вже ніс» кожен
 * Провідник помножував би кожен почутий маяк — O(N²) airtime на покоління.
 * З журналом обсяг шторму обмежений конструкцією: ≤1 ретрансляція на
 * покоління на Провідника, TTL відповідає лише за ГЛИБИНУ, не за обсяг.
 *
 * Чому Flash, не SRAM/RTC: у цільовому RTC-only режимі (03_01 §1.10,
 * 300 нА) SRAM гасне щоциклу — RAM-журнал забував би все до наступного
 * пробудження і шторм повертався б. RTC backup повний (DR15 зайнято FW.2),
 * тож стан їде у Flash-KV (ARCH.28 шлях A) — резолюція 2026-05-30.
 *
 * Дизайн — sliding window (анти-replay патерн IPsec), ОДИН dw:
 *   • Покоління = unix_ts / 900 (такт маяка Королеви). Воно стійке до
 *     per-hop drift-компенсації (+секунди hold'у); перетин 900-с межі
 *     дрейфом коштує щонайбільше однієї зайвої ретрансляції — не шторм.
 *   • KV-ключ 0x20, значення = [gen_hi:24 | window:8]. gen завжди
 *     вміщується: max uint32 ts / 900 = 4 772 185 < 2²⁴. Один dw замість
 *     multi-dw — пара gen↔window не розходиться між двома записами (обірваний
 *     dw flash_kv відкидає — crc16 або 0 від flash_eccd.h — і діє попереднє
 *     покоління), wear удвічі менший.
 *   • Вікно 8 поколінь = 2 год — глибше за max hop-delay (1 год, Guard 6
 *     relay'я). Старше за вікно = «бачили»: відмова ретранслювати
 *     застарілий час — фіча, не обмеження.
 *
 * Дисципліна викликача (soldier/main.c): Mark — чиста RAM-мутація,
 * безпечна під RX-вікном; Persist — окремо у КЕНОЗИСІ (Flash-program не
 * сміє лягати під LoRa RX). Power-cut між ними коштує однієї зайвої
 * ретрансляції після ребуту — деградація, не шторм.
 *
 * One-Home: журнальний Flash — flash_kv.h; розкладка маяка — wall_time.h (дріт — 03_02 §5а);
 * тут ЛИШЕ політика ретрансляції. Канон: 03_02 §5а + 03_01 §2.3.1
 * (реєстр KV-ключів) + 00_07 FW.20-S2.
 */
#ifndef SILKEN_BEACON_DEDUP_H
#define SILKEN_BEACON_DEDUP_H

#include <stddef.h>
#include <stdint.h>
#include "flash_keys.h"   /* ROLE_PROVISIONER */
#include "flash_kv.h"
#include "wall_time.h"    /* SILKEN_BEACON_* */

/* Реєстр KV-ключів — 03_01 §2.3.1 (0x14 = FW2_FC_HIWATER, 0x20 = цей). */
#define FW20_DEDUP_KV_KEY       0x20u

/* Такт покоління = номінальний період маяка Королеви (TIME_BEACON_INTERVAL).
 * Зміна періоду маяка міняє лише гранулярність дедупу, не коректність. */
#define FW20_DEDUP_GEN_SECONDS  900u

#define FW20_DEDUP_WINDOW_BITS  8u

typedef struct {
    uint32_t gen_hi;  /* найновіше марковане покоління; 0 = журнал порожній */
    uint8_t  window;  /* біт i = покоління (gen_hi − i) вже ретрансльовано */
    uint8_t  dirty;   /* RAM розійшовся з Flash → Persist у КЕНОЗИСІ */
} BeaconDedup;

static inline uint32_t Beacon_Dedup_Gen(uint32_t unix_ts)
{
    return unix_ts / FW20_DEDUP_GEN_SECONDS;
}

/* Boot-restore з Flash. Нема ключа / сміття (window без gen) → порожній
 * журнал — перший почутий маяк піде в ефір, далі дедуп тримає лінію. */
static inline void Beacon_Dedup_Load(const FlashKv *kv, BeaconDedup *bd)
{
    uint32_t v = 0;
    bd->gen_hi = 0;
    bd->window = 0;
    bd->dirty  = 0;
    if (!FlashKv_Get32(kv, FW20_DEDUP_KV_KEY, &v)) return;
    if ((v >> 8) == 0) return;
    bd->gen_hi = v >> 8;
    bd->window = (uint8_t)(v & 0xFFu) | 1u; /* інваріант: gen_hi марковано */
}

/* 1 = покоління вже несли (або воно старше за вікно — застарілий час не
 * ретранслюємо), 0 = свіже. Чисте читання — безпечно у guard-ланцюзі. */
static inline int Beacon_Dedup_Seen(const BeaconDedup *bd, uint32_t gen)
{
    if (bd->gen_hi == 0) return 0;
    if (gen > bd->gen_hi) return 0;
    uint32_t delta = bd->gen_hi - gen;
    if (delta >= FW20_DEDUP_WINDOW_BITS) return 1;
    return (bd->window >> delta) & 1u;
}

/* Зафіксувати «це покоління понесли» — ЛИШЕ RAM (під RX-вікном безпечно).
 * dirty стає 1 тільки коли стан справді змінився — повторний Mark того
 * самого покоління не коштує Flash-запису у КЕНОЗИСІ. */
static inline void Beacon_Dedup_Mark(BeaconDedup *bd, uint32_t gen)
{
    if (gen == 0) return; /* NULL_TS guard відсіює раніше; тут — захист */
    if (gen > bd->gen_hi) {
        uint32_t shift = gen - bd->gen_hi;
        bd->window = (bd->gen_hi != 0 && shift < FW20_DEDUP_WINDOW_BITS)
                         ? (uint8_t)((uint32_t)(bd->window << shift) | 1u)
                         : 1u;
        bd->gen_hi = gen;
        bd->dirty  = 1;
    } else {
        uint32_t delta = bd->gen_hi - gen;
        if (delta < FW20_DEDUP_WINDOW_BITS) {
            uint8_t bit = (uint8_t)(1u << delta);
            if (!(bd->window & bit)) {
                bd->window |= bit;
                bd->dirty   = 1;
            }
        }
    }
}

/* Скинути журнал у Flash (КЕНОЗИС). Чистий стан → no-op без wear.
 * Відмова program → 0, dirty лишається — RAM-копія тримає дедуп до сну,
 * наступний КЕНОЗИС спробує ще раз. */
static inline int Beacon_Dedup_Persist(FlashKv *kv, BeaconDedup *bd)
{
    if (!bd->dirty) return 1;
    if (!FlashKv_Put32(kv, FW20_DEDUP_KV_KEY,
                       (bd->gen_hi << 8) | bd->window)) return 0;
    bd->dirty = 0;
    return 1;
}

// =========================================================================
// [FW.20-S2] Mesh-Relay: голос Королеви через Провідника (per-hop drift)
// =========================================================================
// Кенозис маяка: Солдати поза прямою радіозоною Королеви ніколи не чують
// її голосу. Провідник (ARCH.27, роль PROV у Protected Flash) — еліта рою
// з надлишком vcap — приймає маяк, додає до `unix_ts` секунди, що минули
// від RX до власного TX (per-hop drift compensation), декрементує TTL,
// гасить authoritativeness-біт і ретранслює.
//
// Два режими anti-storm (вибирає аргумент `dedup`):
//   • dedup == NULL (KV не змонтовано / гейт off): ретранслюємо лише прямі
//     маяки Королеви (auth=1) — 2-hop стеля, шторм-безпечно конструкцією.
//   • dedup != NULL: повний mesh — auth=0 теж relay-able, а обсяг шторму
//     гасить журнал поколінь (Flash-KV 0x20, beacon_dedup.h): ≤1
//     ретрансляція на покоління на Провідника. TTL обмежує лише глибину.
//     Це глушить і подвійний маяк Королеви (15-хв такт + reflex-перемотка
//     на зойк 0x56), і луну Провідник↔Провідник при TTL≥3.
//
// Вшито у RX-гілку Сценарію 0 (soldier/main.c) за гейтом FW20_MESH_RELAY_ENABLED (фліп =
// bench-верифікація Flash-KV HAL). Сторожовий пес часу (drift-monitor)
// закриває розрив для не-PROV Солдатів через панічний sync request.
//
// Wire-формат relayed beacon (16 байт ECB plaintext, дзеркало Queen):
//   Byte 0     : SILKEN_BEACON_MARKER (0x9C)
//   Byte 1..4  : unix_ts_be — original_ts + (now_tick - rx_tick)/1000 (sec)
//   Byte 5..8  : TDMA слот-розкладка (ARCH.26 L2, wire-дім 03_02 §5а.2а) —
//                копіюємо as-is: Провідник ретранслює розклад, не переписує
//   Byte 9     : [auth=0 | TTL_decremented:7] — auth-біт ОБОВ'ЯЗКОВО гасимо
//   Byte 10    : SILKEN_BEACON_MAGIC_BYTE ('B' = 0x42)
//   Byte 11..15: padding — копіюємо as-is (зараз 0; майбутні поля переживуть
//                hop без втрати, якщо Королева почне їх писати)
//
// SSOT для опкодів: 03_01 §4.5а; для wire-формату маяка/байту 9: 03_02 §5а.

// Sanity cap: hold-час від RX до relay-TX не повинен перевищувати 1 годину.
// Більший — означає що Провідник був зайнятий OTA / IWDG-шторм / зависнув
// у RX-вікні; ретранслювати такий «застарілий час» = шкодити синхронізації
// рою. Дроп — безпечніший за обман.
#define BEACON_RELAY_MAX_HOP_DELAY_SEC   3600UL
#define BEACON_RELAY_MIN_TTL             2u   // TTL=1 не підлягає relay (decrement → 0)

// Атомарне рішення «ретранслювати чи ні» з явною причиною дропу.
// Готові точки для майбутніх Prometheus counters (`silkennet_beacon_relay_*_total`)
// при інтеграції у hot path — поки що host-тести різнять reason'и.
typedef enum {
    BEACON_RELAY_OK = 0,                  // out_plain заповнено, шли його далі
    BEACON_RELAY_NOT_PROVISIONER,         // Звичайний Солдат — не наша справа
    BEACON_RELAY_BAD_FRAME,               // Wrong marker або magic — не beacon
    BEACON_RELAY_NULL_TS,                 // unix_ts == 0 — Королева ще не знала часу
    BEACON_RELAY_NOT_AUTHORITATIVE,       // relay-маяк без dedup-журналу — auth-гейт
    BEACON_RELAY_TTL_EXHAUSTED,           // TTL у нижніх 7 бітах < MIN_TTL (=2)
    BEACON_RELAY_HOP_TOO_LONG,            // Hold-delay > MAX_HOP_DELAY_SEC
    BEACON_RELAY_DUPLICATE                // Покоління вже несли — журнал 0x20
} BeaconRelayResult;

// Спроба зібрати ретрансльований маяк з drift-компенсацією.
//
// Параметри:
//   in_plain   — оригінальний 16-байтний beacon plaintext (після ECB decrypt)
//   role       — g_node_role (ROLE_SOLDIER або ROLE_PROVISIONER)
//   in_rx_tick — HAL_GetTick() у момент прийому маяка (мс)
//   now_tick   — HAL_GetTick() зараз, перед TX (мс)
//   dedup      — журнал поколінь (NULL → auth-гейт, 2-hop режим).
//                ЧИТАЄТЬСЯ тут; Mark — справа викликача ПІСЛЯ Radio.Send
//                (невідправлене покоління не випалюється з журналу).
//   out_plain  — буфер ≥16 байт під вихідний beacon plaintext.
//                Модифікується ВИКЛЮЧНО при поверненні BEACON_RELAY_OK.
//
// Drift-формула: relayed_ts = original_ts + (now_tick - in_rx_tick)/1000.
// 32-бітне віднімання тіків wrap-safe для unsigned (раз у 49.7 днів) —
// стандартна C modular arithmetic.
//
// Викликач:
//     BeaconRelayResult r = Soldier_Try_Relay_Time_Beacon(...);
//     if (r == BEACON_RELAY_OK) { AES-ECB encrypt + Radio.Send(16 bytes);
//                                 Beacon_Dedup_Mark(...); }
//     else                       { reason'ом логується для діагностики; }
static inline BeaconRelayResult Soldier_Try_Relay_Time_Beacon(
    const uint8_t*     in_plain,
    uint8_t            role,
    uint32_t           in_rx_tick,
    uint32_t           now_tick,
    const BeaconDedup* dedup,
    uint8_t*           out_plain)
{
    // Guard 1: Звичайні Солдати не транслюють — енергобюджет.
    if (role != ROLE_PROVISIONER)               return BEACON_RELAY_NOT_PROVISIONER;

    // Guard 2: Wire-структура — marker + magic. Захист від випадкового CMD.
    if (in_plain[0]  != SILKEN_BEACON_MARKER)     return BEACON_RELAY_BAD_FRAME;
    if (in_plain[10] != SILKEN_BEACON_MAGIC_BYTE) return BEACON_RELAY_BAD_FRAME;

    // Guard 3: Беззмістовна епоха — Королева не транслює, але захист.
    uint32_t orig_ts = ((uint32_t)in_plain[1] << 24) | ((uint32_t)in_plain[2] << 16) |
                       ((uint32_t)in_plain[3] << 8)  | (uint32_t)in_plain[4];
    if (orig_ts == 0)                           return BEACON_RELAY_NULL_TS;

    // Guard 4: Anti-storm без журналу — лише прямі маяки Королеви (auth=1).
    // З журналом auth=0 relay-able (повний mesh) — шторм гасить Guard 7.
    uint8_t in_byte9 = in_plain[9];
    if (dedup == NULL && !(in_byte9 & SILKEN_BEACON_AUTH_FLAG))
        return BEACON_RELAY_NOT_AUTHORITATIVE;

    // Guard 5: TTL у нижніх 7 бітах має бути ≥ 2 (decrement не дасть 0).
    uint8_t in_ttl = in_byte9 & SILKEN_BEACON_TTL_MASK;
    if (in_ttl < BEACON_RELAY_MIN_TTL)          return BEACON_RELAY_TTL_EXHAUSTED;

    // Guard 6: Sanity cap — hold-delay не перевищує 1 год.
    uint32_t hold_sec = (now_tick - in_rx_tick) / 1000u;
    if (hold_sec > BEACON_RELAY_MAX_HOP_DELAY_SEC) return BEACON_RELAY_HOP_TOO_LONG;

    // Guard 7: Покоління вже несли (подвійний маяк Королеви у межах такту,
    // луна іншого Провідника) — мовчимо. Останнім: DUPLICATE означає
    // «поніс би, якби не журнал» — чесна метрика придушеного шторму.
    if (dedup != NULL && Beacon_Dedup_Seen(dedup, Beacon_Dedup_Gen(orig_ts)))
        return BEACON_RELAY_DUPLICATE;

    // Усі guard'и пройшли — складаємо ретрансльований маяк.
    // Спочатку повна копія: майбутні поля у байтах 5..8 (TDMA) і 11..15
    // переживуть hop без втрати, навіть якщо Королева їх ще не пише.
    for (uint8_t i = 0; i < SILKEN_BEACON_PLAINTEXT_SIZE; i++) out_plain[i] = in_plain[i];

    // Per-hop drift compensation: прокладаємо «час лежання» у часі дерева.
    uint32_t relayed_ts = orig_ts + hold_sec;
    out_plain[1] = (uint8_t)(relayed_ts >> 24);
    out_plain[2] = (uint8_t)(relayed_ts >> 16);
    out_plain[3] = (uint8_t)(relayed_ts >> 8);
    out_plain[4] = (uint8_t)(relayed_ts & 0xFFu);

    // Byte 9: auth-біт явно 0 (це relay), TTL мінус 1.
    out_plain[9] = (uint8_t)((in_ttl - 1u) & SILKEN_BEACON_TTL_MASK);
    return BEACON_RELAY_OK;
}

#endif /* SILKEN_BEACON_DEDUP_H */
