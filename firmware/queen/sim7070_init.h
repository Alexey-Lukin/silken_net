// SPDX-License-Identifier: AGPL-3.0-or-later
/*
 * sim7070_init.h — [HW.41] init-послідовність SIM7070G: ОДИН дім для
 * `main.c` і host-тесту (`test_queen_logic.c` §13 кличе цю саму таблицю).
 *
 * ЧОМУ таблиця, а не рядок викликів у main(): main.c HAL-залежний і host-сюїтою
 * не компілюється, тож тест тримав власну КОПІЮ послідовності — і копія доводила
 * себе, а не прошивку (`firmware`-скіл гоча #19). Тепер обидва читають цей масив.
 *
 * Граматику кожної команди звірено текстом із SIMCom SIM7070_SIM7080_SIM7090
 * Series AT Command Manual V1.03 (2026-09-27): CNMP §5.2.16 · CMNB §5.2.17 ·
 * CPSMS §5.2.18 · CEDRXS §5.2.42 · CGDCONT §6.2.2 · CNCFG §7.2.2.
 * Режими збереження: усе AUTO_SAVE, крім ATE (NO_SAVE, §2.2.3; ехо токенайзер
 * минає) і CNCFG (мануал режиму не називає).
 * ⚠️ Мануал ≠ модем: живий транскрипт — firmware/scripts/bench/RUNBOOK.md 5.2.
 *
 * Pure C, без HAL. Канон — 03_02 §4 (таблиця init-команд).
 */
#ifndef SILKEN_SIM7070_INIT_H
#define SILKEN_SIM7070_INIT_H

#include <stddef.h>
#include <stdint.h>

#include "sim7070_coap.h"   /* SIM7070_CMD_LTE_ONLY · SIM7070_PDP */

/* [HW.41] APN — build-time config, НЕ хардкод одного оператора: `#ifndef`-гейт
 * (голий #define клобберить `-D`, клас FW2_CCM_ENABLED/ARCH34_HELIUM_ENABLED)
 * override'иться при білді: `-DQUEEN_APN='"<carrier-apn>"'`. Дефолт `""` — не
 * здогадка «internet», а 3GPP-порожній APN (TS 27.007 §10.1.1: мережа сама добирає
 * профіль SIM'и), тож неконфігурований білд behavior-identical з auto-APN. */
#ifndef QUEEN_APN
#define QUEEN_APN  ""
#endif

/* Дві сім'ї PDP-контекстів, і номери в них — РІЗНІ простори: 3GPP `cid`
 * (CGDCONT, 1…15) ⊥ SIMCom APP-мережа `pdpidx` (CNACT/CNCFG, 0…3; наш —
 * SIM7070_PDP, його ж бере сокет). Відповідності між ними мануал не стверджує — тож
 * APN APP-мережі задаємо ЯВНО її власною командою, а не сподіваємось, що модем візьме
 * його з CGDCONT. */
#define SIM7070_CMD_CGDCONT(apn) ("AT+CGDCONT=1,\"IP\",\"" apn "\"\r\n")
/* CNCFG=<pdpidx>,<ip_type>,<APN>: ip_type 1 = IPv4 (той самий «IP», що CGDCONT).
 * APN null/відсутній → модем просить підписочний (V1.03 §7.2.2, дефолт NULL). */
#define SIM7070_CMD_CNCFG(apn)   ("AT+CNCFG=" SIM7070_PDP ",1,\"" apn "\"\r\n")

typedef enum {
    SIM7070_INIT_PLAIN      = 0,
    SIM7070_INIT_APP_APN    = 1   /* лише коли APN задано (див. Sim7070_Init_Step_Enabled) */
} Sim7070InitRole;

typedef struct {
    const char *cmd;
    uint8_t     role;
} Sim7070InitStep;

/* Порядок несучий: радіо (режим, RAT) → APN → енергоповедінка. */
static const Sim7070InitStep kSim7070Init[] = {
    /* Ехо геть (токенайзер його переживає, але ефір чистіший) і перевірка зв'язку. */
    { "ATE0\r\n", SIM7070_INIT_PLAIN },
    { "AT\r\n",   SIM7070_INIT_PLAIN },
    /* [HW.31] «Лише LTE» несе й відповідність антени поз. 11: GSM-стелі
     * підсилення модуля нижчі за пік рекомендованої антени (queen_antenna_shortlist
     * §2.1). Чи режим справді такий, судять ворота flush'у (Sim7070_Ensure_Lte_Only). */
    { SIM7070_CMD_LTE_ONLY, SIM7070_INIT_PLAIN },
    /* [HW.41] Cat-M ⊥ NB-IoT — ЯВНО (⚖️ founder 2026-09-26): =3 обидва, бо Kyivstar
     * публічно заявляє NB-IoT, а зі збереженим =1 Королева не підʼєдналась би. */
    { "AT+CMNB=3\r\n", SIM7070_INIT_PLAIN },
    /* [HW.41] Явний 3GPP PDP-контекст cid=1 (той самий, що живий транскрипт
     * RUNBOOK 5.2 набирає вручну). */
    { SIM7070_CMD_CGDCONT(QUEEN_APN), SIM7070_INIT_PLAIN },
    /* [HW.41] APN APP-мережі — її власною командою (див. вище). */
    { SIM7070_CMD_CNCFG(QUEEN_APN), SIM7070_INIT_APP_APN },
    /* [HW.10] PSM вимкнено, доки прошивка не керує PWRKEY: із PSM модем виводять лише
     * PWRKEY або таймер TAU, UART його не будить (Hardware Design V1.05 §5.3.4 · Low Power
     * App Note V1.02 §3.1), тож флаш застав би його німим. Команда ЯВНА, бо режим —
     * AUTO_SAVE: промовчати означало б лишити те, що модем зберіг. ⚠️ Про ввімкнення той
     * самий §5.3.4 каже, що воно діє після перезапуску модема; чи вимкнення теж — мануал
     * мовчить (RUNBOOK 5.1). */
    { "AT+CPSMS=0\r\n", SIM7070_INIT_PLAIN },
    /* eDRX для ОБОХ AcT (4 = CAT-M, 5 = NB-IoT), бо RAT обирає мережа (CMNB=3);
     * "0010" = 20.48 с — короткий цикл для downlink-сприйнятливості. */
    { "AT+CEDRXS=1,4,\"0010\"\r\n", SIM7070_INIT_PLAIN },
    { "AT+CEDRXS=1,5,\"0010\"\r\n", SIM7070_INIT_PLAIN },
};
#define SIM7070_INIT_STEPS (sizeof(kSim7070Init) / sizeof(kSim7070Init[0]))

/* CNCFG — лише за ЗАДАНОГО APN: порожній рядок модем може прочитати інакше, ніж
 * «null/відсутній», тож неконфігурований білд лишає підписочний дефолт недоторканим
 * (V1.03 §7.2.2). Решта кроків — завжди. APN — аргумент, щоб host-тест судив обидві
 * гілки в одному TU; прошивка подає QUEEN_APN. */
static inline int Sim7070_Init_Step_Enabled(const Sim7070InitStep *s, const char *apn)
{
    if (s->role == SIM7070_INIT_APP_APN) return apn[0] != '\0';
    return 1;
}

/* Одна AT-розмова з бюджетом init'у — її подає викликач (main.c: SIM7070_Transact). */
typedef void (*Sim7070InitTransactFn)(void *ctx, const char *cmd);

/* Прогнати таблицю. Вердикту звідси немає: модем може ще прокидатись, і тоді OK на одну
 * команду приходить уже на наступну. Режим і APP-мережу судить flush — за рядками стану
 * (Sim7070_Ensure_Lte_Only · Sim7070_Ensure_Pdp), тож і активацію шле лише він: до
 * «+CNMP: 38» вона могла б піти 2G (HW.31). */
static inline void Sim7070_Init_Run(Sim7070InitTransactFn tx, void *ctx)
{
    for (size_t i = 0; i < SIM7070_INIT_STEPS; i++)
        if (Sim7070_Init_Step_Enabled(&kSim7070Init[i], QUEEN_APN)) tx(ctx, kSim7070Init[i].cmd);
}

#endif /* SILKEN_SIM7070_INIT_H */
