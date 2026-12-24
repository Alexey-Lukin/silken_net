// SPDX-License-Identifier: AGPL-3.0-or-later
/*
 * sim7070_udp.h — [FW.56 · FW.60] CoAP-обмін сирим UDP-сокетом SIM7070G
 * (pure-оркестратор): ОДНА розмова CA*-сім'ї на обидва напрямки — uplink
 * (батч і device-event, Sim7070_Coap_Put) та downlink (poll і OTA-фетч,
 * Sim7070_Udp_Fetch напряму).
 *
 * Чому не CoAP-команди модема: власний CoAP-клієнт SIM7070 складає пакет сам
 * із іменованих частин і готового PDU не приймає. ⛔ CCOAPNEW/CCOAPSEND, що його
 * приймають, — граматика родини SIM7020: у документах SIM7070 їх немає (03_02 §4).
 *
 * `CAOPEN` (UDP-сокет, DNS уміє сам — але даємо кешований IP) → `CASEND`
 * (промпт '>' → сирі байти PDU) → URC `+CADATAIND: <cid>` → `CARECV` (СИРІ
 * лічені байти — повний PDU одним читанням) → `CACLOSE`. Модем-факти звірено
 * з AT Manual V1.03 і TCPUDP-нотою V1.03; мануал ≠ модем: живий транскрипт —
 * firmware/scripts/bench/RUNBOOK.md 5.2.
 *
 * URC — будильник, а не умова читання: документи про нього розходяться. Мануал
 * (NOTE §12.2.3) обіцяє його на будь-які вхідні дані, а нота (§5.2.2, приклад
 * із SSL) каже, що після відправки модуль читає дані один раз і, коли їх ще
 * немає, URC не шле. Тому по тиші питаємо буфер наосліп.
 *
 * FW.3-клас акуратності: довжина з `+CARECV: <n>,` читається посимвольно, тіло —
 * ліченим At_Read_N, обидва ПОВЗ токенайзер: сирі байти після коми можуть нести
 * 0x0A, і line-збирання зламалось би.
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

/* Чекати маркера, який токенайзер лінією не бачить: промпт CASEND — голий '>' БЕЗ \n, а за
 * `+CARECV: ` ідуть лічені сирі байти. Усе до маркера (echo, чужі URC) віддаємо токенайзеру,
 * щоб відмова (ERROR · +CME) обірвала чекання одразу, а не за тишею. 1 — маркер прочитано,
 * і токенайзер чистий: початок лінії, спожитої маркером, до наступної не прилипне. */
static inline int Sim7070_Await_Marker(Sim7070Io *m, AtEngine *e, const char *marker)
{
    uint8_t b, matched = 0;
    while (m->src(m->io, &b)) {
        if ((char)b == marker[matched]) matched++;
        else matched = ((char)b == marker[0]) ? 1u : 0u;
        if (marker[matched] == '\0') {
            At_Engine_Reset(e);
            return 1;
        }
        AtEvent evt = At_Engine_Feed(e, b);
        if (evt == AT_EVT_FINAL_ERROR || evt == AT_EVT_FINAL_CME) return 0;
    }
    return 0;
}

/* Заголовок відповіді читання: `+CARECV: <n>,` і тіло. Порожній буфер — n = 0; що друкує тоді
 * модем, мануал не показує, тож «0» без коми теж беремо. Повертає 1 + *n_out; 0 = відмова,
 * тиша чи чужа форма. */
static inline int Sim7070_Read_Carecv_Header(Sim7070Io *m, AtEngine *e, uint16_t *n_out)
{
    if (!Sim7070_Await_Marker(m, e, "+CARECV: ")) return 0;
    uint8_t b;
    uint32_t n = 0;
    uint8_t digits = 0;
    while (m->src(m->io, &b)) {
        if (b == (uint8_t)',' || (b == (uint8_t)'\r' && n == 0u)) {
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
 * Межі всієї розмови тримає джерело (AtLimits). */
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
    if (!Sim7070_Await_Marker(m, e, ">")) goto close;
    if (!m->sink(m->io, pdu, pdu_len)) goto close;

    /* 3. OK = модем прийняв; про відповідь будить URC — до фінала чи після нього, ловимо
     * обидва порядки. Не розбудив — читаємо все одно (шапка). */
    At_Transact_Init(&t, "+CADATAIND:");
    if (At_Transact_Run(e, &t, m->src, m->io) != AT_TX_OK) goto close;
    if (!t.urc_seen) (void)At_Await_Urc(e, "+CADATAIND:", t.urc, m->src, m->io);

    /* 4. Читання: заголовок посимвольно, тіло — ліченим binary-read. */
    if (snprintf(cmd, sizeof cmd, "AT+CARECV=%d,%u\r\n",
                 SIM7070_UDP_CID, (unsigned)reply_max) >= (int)sizeof cmd) goto close;
    if (!Sim7070_Send_Str(m, cmd)) goto close;
    {
        uint16_t n = 0;
        if (!Sim7070_Read_Carecv_Header(m, e, &n) || n > reply_max) goto close;
        if (At_Read_N(m->src, m->io, reply, n) != n) goto close;
        got = n;
    }
    /* Фінал OK після тіла (і після порожнього) — доїдаємо: недочитаний став би відповіддю
     * на наступну команду. */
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
 * відповідь сервера 2.xx, для ACK — з нашим MID (Coap_Reply_Confirms), НЕ транспортний
 * OK — саме на цьому ключується звільнення кешу (FW.51). ACK Брами — голий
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
