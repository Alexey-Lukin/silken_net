// SPDX-License-Identifier: AGPL-3.0-or-later
/*
 * sim7070_coap.h — [FW.3/FW.56] короткі AT-розмови з SIM7070G довкола сокета
 * (pure): DNS, сила сигналу, ворота «лише LTE», активація PDP. Сам CoAP-обмін
 * (батч, device-event, poll, OTA-фетч) — сирий UDP, sim7070_udp.h.
 *
 * Усе — над callback'ами TX/RX, без HAL: main.c дає лише UART-клей, host-тести
 * підставляють скриптований модем і ганяють ті самі байти.
 *
 * Канон: 03_02 §4 + 00_07 FW.3/FW.56.
 */
#ifndef SILKEN_SIM7070_COAP_H
#define SILKEN_SIM7070_COAP_H

#include <stdio.h>

#include "at_engine.h"

/* UART TX: 1 = передано, 0 = відмова транспорту. */
typedef int (*AtSink)(void *io, const uint8_t *bytes, uint16_t n);

typedef struct {
    AtByteSource src; /* RX: володіє годинником (тиша · дедлайн розмови) */
    AtSink       sink;
    void        *io;
} Sim7070Io;

static inline int Sim7070_Send_Str(Sim7070Io *m, const char *s)
{
    return m->sink(m->io, (const uint8_t *)s, (uint16_t)strlen(s));
}

/* ── Час розмов ──────────────────────────────────────────────────────────
 * Дві межі тиші, бо чекаємо на різне. Локальна команда (init, режим, CSQ) відповідає
 * одразу: мовчить AT_INIT_BUDGET_MS — відповідь загублено, а наступній команді тієї ж
 * розмови лишився її власний час. Розмова з мережею (сервер, DNS, активація PDP) терпить
 * AT_SILENCE_TIMEOUT_MS: довше за відомі RTT (Starlink DTC ≤ 2,4 с, LTE-M ≤ 0,5 с; NB-IoT не
 * міряно — RUNBOOK 5.2) і коротше за бюджет, щоб лишився час закрити сокет. Числа наші:
 * «Max Response Time» цих команд мануал не називає. */
#define AT_INIT_BUDGET_MS      2000u
#define AT_SILENCE_TIMEOUT_MS 10000u
#define COAP_CONV_BUDGET_MS   15000u  /* < вікно IWDG; пса годує викликач перед розмовою */

/* AtLimits розмови — з цього дому і для main.c, і для host-тестів. */
#define AT_LIMITS_LOCAL(now, cmds) { (now) + (cmds) * AT_INIT_BUDGET_MS, AT_INIT_BUDGET_MS }
#define AT_LIMITS_NET(now)         { (now) + COAP_CONV_BUDGET_MS, AT_SILENCE_TIMEOUT_MS }

/* [FW.56] Індекс APP-мережі SIMCom — ОДИН на активацію (CNACT), її APN (CNCFG), DNS
 * (CDNSPDPID) і сокет (CAOPEN): для сокета на неактивному індексі мануал має код 21
 * «Network not active» (V1.03 §12.2.3). 0 — як у кожному прикладі нот SIMCom. Це не cid
 * із CGDCONT: простори номерів різні (sim7070_init.h). */
#define SIM7070_PDP "0"

/* action 1 = Active (V1.03 §7.2.1), режим NO_SAVE. action 2 (Auto Active — модем сам
 * повторює невдалу активацію) не взято: повторює Sim7070_Ensure_Pdp, на кожному флаші, а
 * фоновий повтор модема коштує енергії, якої ніхто не міряв. */
#define SIM7070_CMD_PDP_ACTIVATE "AT+CNACT=" SIM7070_PDP ",1\r\n"
#define SIM7070_CMD_PDP_READ     "AT+CNACT?\r\n"

/* Другий int лінії: `+CAOPEN: <cid>,<result>` · `+CNACT: <pdpidx>,<status>,"<ip>"`. */
static inline int32_t Sim7070_Second_Int(const char *line, int32_t fallback)
{
    const char *c = strchr(line, ',');
    if (!c) return fallback;
    char *end = NULL;
    long v = strtol(c + 1, &end, 10);
    return (end == c + 1) ? fallback : (int32_t)v;
}

/* Стан APP-мережі зі слів модема: 1 — «+CNACT: 0,1,…» (V1.03 §7.2.1, <statusx> 1). */
static inline int Sim7070_Pdp_Active(Sim7070Io *m, AtEngine *e)
{
    AtTransact t;
    At_Transact_Init(&t, "+CNACT: " SIM7070_PDP ",");
    return Sim7070_Send_Str(m, SIM7070_CMD_PDP_READ) &&
           At_Transact_Run(e, &t, m->src, m->io) == AT_TX_OK &&
           Sim7070_Second_Int(t.urc, 0) == 1;
}

/* [FW.56 · HW.41] APP-мережа перед DNS і сокетом; 1 — активна. OK на CNACT=0,1 каже лише
 * «команду взято», про активацію — URC `+APP PDP: 0,ACTIVE` (NOTE того ж §7.2.1), DEACTIVE —
 * відмова. ERROR чи тиша вироком не є: що модем відповідає на CNACT=0,1 уже активній мережі,
 * мануал не каже, а відповідь на перше читання могла загубитись, — тож судить знову стан. */
static inline int Sim7070_Ensure_Pdp(Sim7070Io *m, AtEngine *e)
{
    if (Sim7070_Pdp_Active(m, e)) return 1;

    AtTransact t;
    At_Transact_Init(&t, "+APP PDP: " SIM7070_PDP ",");
    if (Sim7070_Send_Str(m, SIM7070_CMD_PDP_ACTIVATE) &&
        At_Transact_Run(e, &t, m->src, m->io) == AT_TX_OK &&
        (t.urc_seen || At_Await_Urc(e, t.urc_prefix, t.urc, m->src, m->io))) {
        return strstr(t.urc, ",ACTIVE") != NULL;
    }
    return Sim7070_Pdp_Active(m, e);
}

/* [FW.56] AT+CDNSGIP=<URL>,<recount 0…10>,<timeout 0…60000 мс>: мануал пише всі три
 * параметри без дужок, якими позначає необовʼязкове (V1.03 §19.2.3); коротку форму, з самим
 * доменом, приймав живий SIM7080G, про SIM7070G даних немає. Інтервал довший за RTT
 * супутника, а вся серія коротша за тишу, яку терпить розмова. */
#define SIM7070_DNS_RECOUNT    2
#define SIM7070_DNS_TIMEOUT_MS 3000
#define SIM7070_CMD_DNS_PDP    "AT+CDNSPDPID=" SIM7070_PDP "\r\n"

_Static_assert((1 + SIM7070_DNS_RECOUNT) * SIM7070_DNS_TIMEOUT_MS < AT_SILENCE_TIMEOUT_MS &&
               AT_SILENCE_TIMEOUT_MS < COAP_CONV_BUDGET_MS,
               "FW.56: DNS retry series < UART silence limit < conversation budget");

/* Домен → URC `+CDNSGIP: 1,"host","ip"`. CAOPEN узяв би й домен, але адресу
 * тримаємо самі: її інвалідація — наш failover (Coap_Reresolve_Due нижче).
 * Мережу перед запитом обираємо: NOTE §19.2.3 вимагає активної і ОБРАНОЇ, а яка стоїть
 * за дефолтним індексом 4, мануал не каже. Вибір — best-effort: живому SIM7080G DNS
 * відповідав і без нього. 1 = ip заповнено. */
static inline int Sim7070_Resolve_Host(Sim7070Io *m, AtEngine *e,
                                       const char *host, char *ip, uint16_t ip_max)
{
    char cmd[96];
    if (snprintf(cmd, sizeof cmd, "AT+CDNSGIP=\"%s\",%d,%d\r\n", host,
                 SIM7070_DNS_RECOUNT, SIM7070_DNS_TIMEOUT_MS) >= (int)sizeof cmd) return 0;

    AtTransact t;
    At_Transact_Init(&t, NULL);
    if (Sim7070_Send_Str(m, SIM7070_CMD_DNS_PDP)) (void)At_Transact_Run(e, &t, m->src, m->io);

    if (!Sim7070_Send_Str(m, cmd)) return 0;
    At_Transact_Init(&t, "+CDNSGIP:");
    AtTxResult r = At_Transact_Run(e, &t, m->src, m->io);
    if (r != AT_TX_OK) return 0;

    /* URC буває й після OK — дочекаємось, якщо дорогою не впіймали. */
    if (!t.urc_seen && !At_Await_Urc(e, "+CDNSGIP:", t.urc, m->src, m->io)) return 0;
    return At_Extract_Quoted(t.urc, 2, ip, ip_max);
}

/* [ARCH.54 Шар 1] AT+CSQ → `+CSQ: <rssi>,<ber>` — сила стільникового
 * сигналу для health-блоку QATT-v2. 3GPP: 0..31 = -113..-51 дБм,
 * 99 = невідомо/нема мережі. Повертає 1 + *csq_out при успіху; 0 =
 * розмова провалилась (модем спить/ефір мовчить) — викликач лишає
 * попереднє значення (сентинель 0xFF до першого успіху). CSQ — рядок
 * ВІДПОВІДІ (не URC-подія), тож він приходить ДО фіналу OK і читається
 * з capture-слоту тим самим механізмом, що +CDNSGIP. */
static inline int Sim7070_Read_Csq(Sim7070Io *m, AtEngine *e, uint8_t *csq_out)
{
    if (!Sim7070_Send_Str(m, "AT+CSQ\r\n")) return 0;

    AtTransact t;
    At_Transact_Init(&t, "+CSQ:");
    if (At_Transact_Run(e, &t, m->src, m->io) != AT_TX_OK) return 0;
    if (!t.urc_seen) return 0;

    int32_t rssi = At_Int_After_Colon(t.urc, 0);
    if (rssi < 0 || rssi > 99) return 0; /* поза 3GPP-довідником = сміття */
    *csq_out = (uint8_t)rssi;
    return 1;
}

/* [HW.31] «Лише LTE» — УМОВА передачі, не налаштування. AT+CNMP=38 вимикає GSM
 * (SIMCom AT Manual V1.03 §5.2.16), а GSM-стелі підсилення модуля нижчі за пік
 * антени поз. 11 (queen_antenna_shortlist §2.1): у 2G Королева вийшла б за межі,
 * під які модуль сертифіковано. Рядок команди — один дім для init і воріт. */
#define SIM7070_CMD_LTE_ONLY "AT+CNMP=38\r\n"
#define SIM7070_CMD_READ_MODE "AT+CNMP?\r\n"
#define SIM7070_MODE_LTE_ONLY 38  /* той самий 38, що в рядку команди вище */

/* Ворота перед першою RF-командою flush'у; 1 — передавати можна. Режим — стан ЗАЛІЗА,
 * тож ознаку, поставлену раз за boot, щофлешу ПЕРЕЧИТУЄМО (`AT+CNMP?`): «+CNMP: 38» —
 * і більше нічого не шлемо. Режим інший, нечитаний або ознаки ще немає → AT+CNMP=38, і лише
 * OK відчиняє. ERROR · +CME · тиша → 0: викликач НЕ передає, слоти живі (FW.51), наступний
 * flush повторить. Команд до двох, тож і межі розмови — на дві (AT_LIMITS_LOCAL).
 * ⚠️ Дві стелі. (1) Реєстрацію в мережі модем робить сам, тож ворота тримають ДАНІ
 * (і PDP init'у — main.c), не сигналізацію реєстрації: на свіжому модемі до першого OK
 * вона може піти GSM-ом. (2) Режим AUTO_SAVE (V1.03 §5.2.16) — самочинний ребут
 * модема його НЕ скидає; readback ловить те, чого AUTO_SAVE не обіцяє: втрату NVRAM
 * чи заводський скид модема без ребута Королеви (00_07 HW.31). */
static inline int Sim7070_Ensure_Lte_Only(Sim7070Io *m, AtEngine *e, uint8_t *confirmed)
{
    AtTransact t;
    if (*confirmed) {
        At_Transact_Init(&t, "+CNMP:");
        if (Sim7070_Send_Str(m, SIM7070_CMD_READ_MODE) &&
            At_Transact_Run(e, &t, m->src, m->io) == AT_TX_OK &&
            t.urc_seen && At_Int_After_Colon(t.urc, -1) == SIM7070_MODE_LTE_ONLY) {
            return 1;
        }
    }

    At_Transact_Init(&t, NULL);
    *confirmed = (uint8_t)(Sim7070_Send_Str(m, SIM7070_CMD_LTE_ONLY) &&
                           At_Transact_Run(e, &t, m->src, m->io) == AT_TX_OK);
    return *confirmed;
}

/* [FW.58] Скільки flush-РОЗМОВ поспіль (де ВСІ retry впали) до інвалідації
 * CDNSGIP-кешу. Мертвий CoAP-IP (A-запис flip на бекенді = єдиний zero-infra
 * глобальний failover) інакше довбеться до IWDG-ребута. 3 розмови × COAP_MAX_RETRIES
 * = ~9 доказів «IP мертвий» перед витратою DNS-раунду. Стрік окремий від
 * g_coap_fail_count (той — lifetime health-одометр), reset на першому success. */
#ifndef COAP_RERESOLVE_THRESHOLD
#define COAP_RERESOLVE_THRESHOLD 3u
#endif
static inline int Coap_Reresolve_Due(uint8_t consec_fail)
{
    return consec_fail >= COAP_RERESOLVE_THRESHOLD;
}

#endif /* SILKEN_SIM7070_COAP_H */
