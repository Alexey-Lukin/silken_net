// SPDX-License-Identifier: AGPL-3.0-or-later
/*
 * sim7070_udp.h — [FW.56 · FW.60] CoAP-обмін сирим UDP-сокетом SIM7070G
 * (pure-оркестратор): ОДНА розмова CA*-сім'ї на обидва напрямки — uplink
 * (батч і device-event, Sim7070_Coap_Put) та downlink (poll і OTA-фетч,
 * Sim7070_Udp_Fetch напряму).
 *
 * Чому не CoAP-команди модема: власний CoAP-клієнт SIM7070 складає пакет сам
 * із іменованих частин і готового PDU не приймає, а CCOAPNEW/CCOAPSEND, якими
 * uplink їхав до 2026-12-24, — граматика родини SIM7020: у мануалах SIM7070
 * таких команд немає (03_02 §4).
 *
 * `CAOPEN` (UDP-сокет, DNS уміє сам — але даємо кешований IP) → `CASEND`
 * (промпт '>' → сирі байти PDU) → URC `+CADATAIND: <cid>` (вхідне
 * буферизовано) → `CARECV` (СИРІ лічені байти — повний PDU одним читанням)
 * → `CACLOSE`. Модем-факти звірено з AT Manual V1.03 і TCPUDP-нотою V1.03;
 * мануал ≠ модем: живий транскрипт — firmware/scripts/bench/RUNBOOK.md 5.2.
 *
 * FW.3-клас акуратності: заголовок `+CARECV: <n>,` читається посимвольно
 * ПОВЗ токенайзер (сирі байти після коми можуть нести 0x0A — line-збирання
 * зламалось би), тіло — ліченим At_Read_N.
 *
 * One-Home: Queen firmware ТА host-тести компілюють цей самий код.
 * Канон: 03_02 §4 + 00_07 FW.60.
 */
#ifndef SILKEN_SIM7070_UDP_H
#define SILKEN_SIM7070_UDP_H

#include "coap_pdu.h"
#include "sim7070_coap.h"

/* Один сокет за раз — фіксований cid 0 (пул модема 0..12 нам не потрібен). */
#define SIM7070_UDP_CID 0

/* Стеля <datalen> в AT+CASEND: V1.03 §12.2.5 дає 1459, з V1.04 — 1460; беремо
 * меншу. Найбільший батч проти неї, обидві ери — 03_02 §3; host-пін
 * test_batch_against_casend_ceiling. */
#define SIM7070_CASEND_MAX 1459u

/* Другий int лінії `+CAOPEN: <cid>,<result>` — 0 = сокет відкрито. */
static inline int32_t Sim7070_Second_Int(const char *line, int32_t fallback)
{
    const char *c = strchr(line, ',');
    if (!c) return fallback;
    char *end = NULL;
    long v = strtol(c + 1, &end, 10);
    return (end == c + 1) ? fallback : (int32_t)v;
}

/* Промпт CASEND — голий '>' БЕЗ \n (токенайзер його не побачить ніколи):
 * читаємо посимвольно до '>'. Решту лінії віддаємо токенайзеру, щоб відмова
 * (ERROR · +CME) обірвала чекання одразу, а не за тишею. */
static inline int Sim7070_Await_Prompt(Sim7070Io *m, AtEngine *e)
{
    uint8_t b;
    while (m->src(m->io, &b)) {
        if (b == (uint8_t)'>') return 1;
        AtEvent evt = At_Engine_Feed(e, b);
        if (evt == AT_EVT_FINAL_ERROR || evt == AT_EVT_FINAL_CME) return 0;
    }
    return 0;
}

/* Заголовок відповіді читання: `+CARECV: <n>,` посимвольно (без токенайзера —
 * далі йдуть сирі байти). Повертає 1 + *n_out; 0 = тиша/чужа лінія. */
static inline int Sim7070_Read_Carecv_Header(Sim7070Io *m, uint16_t *n_out)
{
    static const char prefix[] = "+CARECV: ";
    uint8_t b;
    uint8_t matched = 0;
    /* Фаза 1: знайти префікс у потоці (echo/\r\n/чужі URC проминаються). */
    while (matched < (uint8_t)(sizeof prefix - 1u)) {
        if (!m->src(m->io, &b)) return 0;
        if ((char)b == prefix[matched]) matched++;
        else matched = ((char)b == prefix[0]) ? 1u : 0u;
    }
    /* Фаза 2: цифри довжини до коми. */
    uint32_t n = 0;
    uint8_t digits = 0;
    while (m->src(m->io, &b)) {
        if (b == (uint8_t)',') {
            if (digits == 0u) return 0;
            *n_out = (uint16_t)n;
            return 1;
        }
        if (b < (uint8_t)'0' || b > (uint8_t)'9' || n > 6553u) return 0;
        n = n * 10u + (uint32_t)(b - (uint8_t)'0');
        digits++;
    }
    return 0;
}

/* Повна UDP-розмова один запит → одна відповідь. Повертає довжину відповіді
 * у reply (0 = провал будь-якої фази). Сокет прибирається best-effort і після
 * невдалого відкриття: ребут Королеви посеред розмови лишає його відкритим у
 * модемі, і наступні спроби могли б упертись у зайнятий cid.
 * Дедлайн усієї розмови тримає джерело (UartAtIo). */
static inline uint16_t Sim7070_Udp_Fetch(Sim7070Io *m, AtEngine *e,
                                         const char *server_ip, uint16_t port,
                                         const uint8_t *pdu, uint16_t pdu_len,
                                         uint8_t *reply, uint16_t reply_max)
{
    char cmd[96];
    AtTransact t;
    uint16_t got = 0;

    if (pdu_len > SIM7070_CASEND_MAX) return 0; /* модем відхилив би — сокета не чіпаємо */

    /* 1. Сокет: `+CAOPEN: <cid>,<result>` (result 0 = success) + OK. */
    if (snprintf(cmd, sizeof cmd, "AT+CAOPEN=%d," SIM7070_PDP ",\"UDP\",\"%s\",%u\r\n",
                 SIM7070_UDP_CID, server_ip, (unsigned)port) >= (int)sizeof cmd) return 0;
    if (!Sim7070_Send_Str(m, cmd)) return 0;
    At_Transact_Init(&t, "+CAOPEN:");
    if (At_Transact_Run(e, &t, m->src, m->io) != AT_TX_OK) goto close;
    if (!t.urc_seen && !At_Await_Urc(e, "+CAOPEN:", t.urc, m->src, m->io)) goto close;
    if (Sim7070_Second_Int(t.urc, -1) != 0) goto close;

    /* 2. Запит: CASEND → промпт '>' → сирі байти PDU → OK. */
    if (snprintf(cmd, sizeof cmd, "AT+CASEND=%d,%u\r\n",
                 SIM7070_UDP_CID, (unsigned)pdu_len) >= (int)sizeof cmd) goto close;
    if (!Sim7070_Send_Str(m, cmd)) goto close;
    if (!Sim7070_Await_Prompt(m, e)) goto close;
    if (!m->sink(m->io, pdu, pdu_len)) goto close;

    /* 3. OK = модем прийняв; відповідь він буферизує і будить коротким URC
     * `+CADATAIND` — до фінала чи після нього, ловимо обидва порядки. */
    At_Transact_Init(&t, "+CADATAIND:");
    if (At_Transact_Run(e, &t, m->src, m->io) != AT_TX_OK) goto close;
    if (!t.urc_seen && !At_Await_Urc(e, "+CADATAIND:", t.urc, m->src, m->io)) goto close;

    /* 4. Читання: заголовок посимвольно, тіло — ліченим binary-read. */
    if (snprintf(cmd, sizeof cmd, "AT+CARECV=%d,%u\r\n",
                 SIM7070_UDP_CID, (unsigned)reply_max) >= (int)sizeof cmd) goto close;
    if (!Sim7070_Send_Str(m, cmd)) goto close;
    {
        uint16_t n = 0;
        if (!Sim7070_Read_Carecv_Header(m, &n) || n == 0u || n > reply_max) goto close;
        if (At_Read_N(m->src, m->io, reply, n) != n) { got = 0; goto close; }
        got = n;
    }
    /* Фінал OK після тіла — доїдаємо, щоб кільце не тримало хвіст. */
    At_Transact_Init(&t, NULL);
    (void)At_Transact_Run(e, &t, m->src, m->io);

close:
    /* 5. Прибрати сокет (best-effort — вердикт уже у got). */
    if (snprintf(cmd, sizeof cmd, "AT+CACLOSE=%d\r\n", SIM7070_UDP_CID) < (int)sizeof cmd &&
        Sim7070_Send_Str(m, cmd)) {
        At_Transact_Init(&t, NULL);
        (void)At_Transact_Run(e, &t, m->src, m->io);
    }
    return got;
}

/* Uplink: CON PUT тим самим обміном. 1 — лише за підтвердженої доставки:
 * відповідь сервера 2.xx на наш MID (Coap_Reply_Confirms), НЕ транспортний OK —
 * саме на цьому ключується звільнення кешу (FW.51). ACK Брами — голий
 * CoAP-заголовок (lib/coap_server_pdu.rb, build_ack), буфер із запасом. */
static inline int Sim7070_Coap_Put(Sim7070Io *m, AtEngine *e,
                                   const char *server_ip, uint16_t port,
                                   const uint8_t *pdu, uint16_t pdu_len, uint16_t mid)
{
    uint8_t reply[16];
    uint16_t n = Sim7070_Udp_Fetch(m, e, server_ip, port, pdu, pdu_len, reply, sizeof reply);
    return Coap_Reply_Confirms(reply, n, mid);
}

#endif /* SILKEN_SIM7070_UDP_H */
