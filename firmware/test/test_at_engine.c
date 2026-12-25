// SPDX-License-Identifier: AGPL-3.0-or-later
/*
 * test_at_engine.c — [FW.3/FW.56/FW.60] host-тести AT-токенайзера, CoAP PDU та
 * повних розмов із SIM7070G (uplink-PUT і poll) на скриптованому модемі.
 *
 * Модем-симулятор — транскрипт-driven: стейджі «команда → відповідь» у
 * граматиці SIMCom SIM7070_SIM7080_SIM7090 (AT Manual V1.03 §12.2 · §19.2.3,
 * TCPUDP-нота §5.1.1). ⚠️ Модем тут відповідає тим, що ми йому написали: сюїта
 * доводить оркестратор, а не модем — живий транскрипт — bench-runbook 5.2.
 *
 * Build: make -C firmware/test at_engine
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>

#include "../queen/at_engine.h"
#include "../queen/coap_pdu.h"
#include "../queen/sim7070_coap.h"
#include "../queen/sim7070_udp.h"
/* Батчі флашу проти стелі CASEND; ширина слота — суперсет обох ер */
#define EDGE_SLOT_PAYLOAD_MAX (FW2_CCM_AIR_PACKET_LEN - 4u)
#include "../queen/cifo_cache.h"
#include "../queen/rx_route.h"
#include "../common/queen_attest.h"

/* NB: старі FW.9-тести (підстроковий пошук "OK" у 128B-буфері) жили в
 * test_queen_logic.c і дзеркалили видалену реалізацію — закриті тут
 * повним покриттям токенайзера (включно з анти-кейсом "BROKEN"). */

/* ════════════════════════════════════════════════════════════════════
 * TEST FRAMEWORK (house pattern — test_queen_logic.c)
 * ════════════════════════════════════════════════════════════════════ */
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

#define ASSERT_STREQ(a, b) do { \
    if (strcmp((a), (b)) != 0) { \
        printf(" ❌ FAIL (line %d: got \"%s\", expected \"%s\")\n", __LINE__, (a), (b)); \
        tests_failed++; return; \
    } \
} while(0)

/* ════════════════════════════════════════════════════════════════════
 * SCRIPTED MODEM — транскрипт-driven SIM7070G
 * ════════════════════════════════════════════════════════════════════ */
typedef struct {
    const char *expect; /* підстрока TX, що активує відповідь */
    const char *reply;  /* байти модем→MCU (включно з \r\n-обрамленням) */
} Stage;

#define LATER "\v"      /* у reply: решта прийде через pause_ms */

/* Час віртуальний (мс), а коли здатись, вирішує той самий At_Keep_Waiting із тими самими
 * межами, що й у main.c: тиша тут триває стільки, скільки на кремнії. Відповіді стоять у
 * черзі, як в UART: недочитане чи пізнє дістається наступній команді. */
typedef struct {
    const Stage *stages;
    int          n_stages;
    int          armed;        /* скільки стейджів уже активовано */
    size_t       match_off;    /* стейджі матчаться по черзі, без повторів */
    int          rd;           /* чию відповідь дочитуємо */
    size_t       rx_pos;
    char         tx[8192];
    size_t       tx_len;
    int          silences;     /* скільки разів розмова дочекалась тиші, а не відповіді */
    AtLimits     limits;
    uint32_t     now;
    uint32_t     rx_at;        /* коли прийде наступний байт */
    uint32_t     pause_ms;
} ModemSim;

static void modem_init(ModemSim *m, const Stage *stages, int n)
{
    memset(m, 0, sizeof *m);
    m->stages = stages;
    m->n_stages = n;
    m->limits = (AtLimits)AT_LIMITS_NET(0u);
}

/* Недочитане з черги; "" — розмова не лишила хвоста. */
static const char *modem_unread(ModemSim *m)
{
    while (m->rd < m->armed && m->stages[m->rd].reply[m->rx_pos] == '\0') {
        m->rd++;
        m->rx_pos = 0;
    }
    return m->rd < m->armed ? m->stages[m->rd].reply + m->rx_pos : "";
}

static int modem_src(void *io, uint8_t *b)
{
    ModemSim *m = (ModemSim *)io;
    const uint32_t quiet_since = m->now;
    while (At_Keep_Waiting(&m->limits, m->now, quiet_since)) {
        const char *rx = modem_unread(m);
        if (*rx == LATER[0]) {
            rx++;
            m->rx_pos++;
            m->rx_at = m->now + m->pause_ms;
        }
        if (*rx != '\0' && m->now >= m->rx_at) {
            *b = (uint8_t)*rx;
            m->rx_pos++;
            return 1;
        }
        m->now++;
    }
    m->silences++;
    return 0;
}

/* Не strstr: PDU несе нулі, і рядковий пошук за ними вже нічого не бачить. */
static const char *find_bytes(const char *hay, size_t hay_len, const char *needle)
{
    size_t n = strlen(needle);
    for (; hay_len >= n; hay++, hay_len--)
        if (memcmp(hay, needle, n) == 0) return hay;
    return NULL;
}

static int modem_sink(void *io, const uint8_t *bytes, uint16_t n)
{
    ModemSim *m = (ModemSim *)io;
    if (m->tx_len + n + 1u > sizeof m->tx) return 0;
    memcpy(m->tx + m->tx_len, bytes, n);
    m->tx_len += n;
    m->tx[m->tx_len] = '\0';

    /* Чергова команда впізнана → озброїти її відповідь */
    if (m->armed < m->n_stages) {
        const char *hit = find_bytes(m->tx + m->match_off, m->tx_len - m->match_off,
                                     m->stages[m->armed].expect);
        if (hit) {
            m->match_off = (size_t)(hit - m->tx) + strlen(m->stages[m->armed].expect);
            m->armed++;
        }
    }
    return 1;
}

/* Hex — лише щоб golden-вектори читались так само, як у Ruby-спеках: у розмові з
 * модемом hex'у немає. */
static void to_hex(char *dst, const uint8_t *src, uint16_t n)
{
    for (uint16_t i = 0; i < n; i++) sprintf(dst + 2 * i, "%02X", src[i]);
}

static uint16_t from_hex(uint8_t *dst, const char *hex)
{
    uint16_t n = 0;
    unsigned v;
    while (sscanf(hex + 2 * n, "%2x", &v) == 1) dst[n++] = (uint8_t)v;
    return n;
}

/* Зручність: прогнати ланцюжок байтів крізь токенайзер, зібрати події */
static int feed_str(AtEngine *e, const char *s, AtEvent *events, int max_events)
{
    int n = 0;
    for (const char *p = s; *p; p++) {
        AtEvent evt = At_Engine_Feed(e, (uint8_t)*p);
        if (evt != AT_EVT_NONE && n < max_events) events[n++] = evt;
    }
    return n;
}

/* ════════════════════════════════════════════════════════════════════
 * 1. ТОКЕНАЙЗЕР
 * ════════════════════════════════════════════════════════════════════ */
TEST(test_tok_ok_with_framing) {
    AtEngine e; At_Engine_Reset(&e);
    AtEvent evts[4];
    int n = feed_str(&e, "\r\nOK\r\n", evts, 4);
    ASSERT_EQ(n, 1);
    ASSERT_EQ(evts[0], AT_EVT_FINAL_OK);
}

TEST(test_tok_error) {
    AtEngine e; At_Engine_Reset(&e);
    AtEvent evts[4];
    int n = feed_str(&e, "\r\nERROR\r\n", evts, 4);
    ASSERT_EQ(n, 1);
    ASSERT_EQ(evts[0], AT_EVT_FINAL_ERROR);
}

TEST(test_tok_cme_error_code) {
    AtEngine e; At_Engine_Reset(&e);
    AtEvent evts[4];
    int n = feed_str(&e, "\r\n+CME ERROR: 53\r\n", evts, 4);
    ASSERT_EQ(n, 1);
    ASSERT_EQ(evts[0], AT_EVT_FINAL_CME);
    ASSERT_EQ(e.cme_code, 53);
}

TEST(test_tok_echo_then_urc_then_ok) {
    AtEngine e; At_Engine_Reset(&e);
    AtEvent evts[8];
    int n = feed_str(&e, "AT+CAOPEN=0,0,\"UDP\",\"1.2.3.4\",5683\r\r\n+CAOPEN: 0,0\r\n\r\nOK\r\n",
                     evts, 8);
    ASSERT_EQ(n, 3); /* echo-лінія + URC-лінія + фінал */
    ASSERT_EQ(evts[0], AT_EVT_LINE);
    ASSERT_EQ(evts[1], AT_EVT_LINE);
    ASSERT_EQ(evts[2], AT_EVT_FINAL_OK);
}

TEST(test_tok_long_line_truncated_but_classified) {
    AtEngine e; At_Engine_Reset(&e);
    char long_line[300];
    memset(long_line, 'A', sizeof long_line);
    long_line[298] = '\n';
    long_line[299] = '\0';
    AtEvent evts[4];
    int n = feed_str(&e, long_line, evts, 4);
    ASSERT_EQ(n, 1);
    ASSERT_EQ(evts[0], AT_EVT_LINE);
    ASSERT_TRUE(e.truncated);
    ASSERT_EQ((int)strlen(e.line), AT_LINE_MAX - 1);
}

TEST(test_tok_ok_inside_word_is_not_final) {
    AtEngine e; At_Engine_Reset(&e);
    AtEvent evts[4];
    /* стара impl шукала "OK" підстрокою будь-де — "BROKEN" хибно final'ився */
    int n = feed_str(&e, "\r\nBROKEN\r\n", evts, 4);
    ASSERT_EQ(n, 1);
    ASSERT_EQ(evts[0], AT_EVT_LINE);
}

/* ════════════════════════════════════════════════════════════════════
 * 2. ТРАНЗАКЦІЇ
 * ════════════════════════════════════════════════════════════════════ */
TEST(test_transact_urc_before_ok) {
    static const Stage st[] = { { "AT+X", "\r\n+CNMP: 38\r\n\r\nOK\r\n" } };
    ModemSim m; modem_init(&m, st, 1);
    modem_sink(&m, (const uint8_t *)"AT+X\r\n", 6);

    AtEngine e; At_Engine_Reset(&e);
    AtTransact t; At_Transact_Init(&t, "+CNMP:");
    ASSERT_EQ(At_Transact_Run(&e, &t, modem_src, &m), AT_TX_OK);
    ASSERT_TRUE(t.urc_seen);
    ASSERT_EQ(At_Int_After_Colon(t.urc, -1), 38);
}

TEST(test_transact_error_and_cme) {
    static const Stage st[] = { { "AT+X", "\r\nERROR\r\n" } };
    ModemSim m; modem_init(&m, st, 1);
    modem_sink(&m, (const uint8_t *)"AT+X\r\n", 6);
    AtEngine e; At_Engine_Reset(&e);
    AtTransact t; At_Transact_Init(&t, NULL);
    ASSERT_EQ(At_Transact_Run(&e, &t, modem_src, &m), AT_TX_ERROR);

    static const Stage st2[] = { { "AT+Y", "\r\n+CME ERROR: 30\r\n" } };
    ModemSim m2; modem_init(&m2, st2, 1);
    modem_sink(&m2, (const uint8_t *)"AT+Y\r\n", 6);
    At_Engine_Reset(&e);
    At_Transact_Init(&t, NULL);
    ASSERT_EQ(At_Transact_Run(&e, &t, modem_src, &m2), AT_TX_ERROR);
    ASSERT_EQ(e.cme_code, 30);
}

TEST(test_transact_silence_is_timeout) {
    ModemSim m; modem_init(&m, NULL, 0); /* модем мовчить */
    AtEngine e; At_Engine_Reset(&e);
    AtTransact t; At_Transact_Init(&t, NULL);
    ASSERT_EQ(At_Transact_Run(&e, &t, modem_src, &m), AT_TX_TIMEOUT);
}

/* Дві межі джерела. Дедлайн чинний і тоді, коли модем говорить без упину; лік
 * переживає перехід HAL_GetTick через нуль (≈ 49,7 доби). */
TEST(test_keep_waiting_deadline_and_silence) {
    const AtLimits l = { 15000u, 10000u };
    ASSERT_TRUE(At_Keep_Waiting(&l, 9999u, 0u));
    ASSERT_FALSE(At_Keep_Waiting(&l, 10000u, 0u));
    ASSERT_TRUE(At_Keep_Waiting(&l, 14999u, 14990u));
    ASSERT_FALSE(At_Keep_Waiting(&l, 15000u, 14999u));

    const AtLimits wrap = { 5000u, 10000u };
    ASSERT_TRUE(At_Keep_Waiting(&wrap, 0xFFFFFFF0u, 0xFFFFFF00u));
    ASSERT_TRUE(At_Keep_Waiting(&wrap, 100u, 0xFFFFFFF0u));
    ASSERT_FALSE(At_Keep_Waiting(&wrap, 5000u, 4999u));
}

TEST(test_transact_noise_lines_skipped) {
    static const Stage st[] = { { "AT+X", "\r\nRDY\r\n\r\n+QIND: noise\r\n\r\nOK\r\n" } };
    ModemSim m; modem_init(&m, st, 1);
    modem_sink(&m, (const uint8_t *)"AT+X\r\n", 6);
    AtEngine e; At_Engine_Reset(&e);
    AtTransact t; At_Transact_Init(&t, NULL);
    ASSERT_EQ(At_Transact_Run(&e, &t, modem_src, &m), AT_TX_OK);
}

TEST(test_await_urc_after_final) {
    static const Stage st[] = { { "AT+X", "\r\nOK\r\n\r\n+APP PDP: 0,ACTIVE\r\n\r\n+CADATAIND: 0\r\n" } };
    ModemSim m; modem_init(&m, st, 1);
    modem_sink(&m, (const uint8_t *)"AT+X\r\n", 6);
    AtEngine e; At_Engine_Reset(&e);
    AtTransact t; At_Transact_Init(&t, NULL);
    ASSERT_EQ(At_Transact_Run(&e, &t, modem_src, &m), AT_TX_OK);
    char urc[AT_LINE_MAX];
    ASSERT_TRUE(At_Await_Urc(&e, "+CADATAIND:", urc, modem_src, &m)); /* чужий URC проминули */
    ASSERT_STREQ(urc, "+CADATAIND: 0");
}

/* ════════════════════════════════════════════════════════════════════
 * 3. ПАРСЕРИ ЛІНІЙ
 * ════════════════════════════════════════════════════════════════════ */
TEST(test_extract_quoted_dnsgip) {
    char out[40];
    const char *l = "+CDNSGIP: 1,\"api.silkennet.com\",\"10.20.30.40\"";
    ASSERT_TRUE(At_Extract_Quoted(l, 2, out, sizeof out));
    ASSERT_STREQ(out, "10.20.30.40");
    ASSERT_TRUE(At_Extract_Quoted(l, 1, out, sizeof out));
    ASSERT_STREQ(out, "api.silkennet.com");
    ASSERT_FALSE(At_Extract_Quoted(l, 3, out, sizeof out));
    char tiny[4];
    ASSERT_FALSE(At_Extract_Quoted(l, 2, tiny, sizeof tiny));
    ASSERT_FALSE(At_Extract_Quoted(l, 0, out, sizeof out)); /* n рахується з 1 — 0 поза контрактом */
}

TEST(test_int_after_colon) {
    ASSERT_EQ(At_Int_After_Colon("+CNMP: 2", -1), 2);
    ASSERT_EQ(At_Int_After_Colon("+CNMP: 38", -1), 38);
    ASSERT_EQ(At_Int_After_Colon("garbage", -1), -1);
    ASSERT_EQ(At_Int_After_Colon("+X: junk", 7), 7);
}

/* ════════════════════════════════════════════════════════════════════
 * 4. CoAP PDU
 * ════════════════════════════════════════════════════════════════════ */
TEST(test_coap_build_golden_layout) {
    /* /telemetry/batch/SNET-Q-AABBCCDD (15 симв. → len-нібл 13 + ext 2) */
    uint8_t pdu[128];
    const uint8_t payload[] = { 0xDE, 0xAD };
    uint16_t n = Coap_Build_Put(pdu, sizeof pdu, 0xBEEF,
                                "telemetry", "batch", "SNET-Q-AABBCCDD",
                                payload, 2);
    ASSERT_EQ(n, 4 + (1 + 9) + (1 + 5) + (2 + 15) + 1 + 2);

    char hex[2 * 64 + 1];
    to_hex(hex, pdu, n);
    ASSERT_STREQ(hex,
        "4003BEEF"                              /* CON PUT MID=0xBEEF      */
        "B974656C656D65747279"                  /* δ=11 len=9 "telemetry"  */
        "056261746368"                          /* δ=0  len=5 "batch"      */
        "0D02534E45542D512D4141424243434444"    /* δ=0  len=13+2 UID       */
        "FF" "DEAD");
}

TEST(test_coap_build_golden_mid_ff) {
    /* [FW.56 e2e] Пін-кейс бага бекенд-Брами: 0xFF у MID та в payload.
     * Маркер payload легітимний лише на МЕЖІ опцій — глобальний пошук
     * 0xFF у lib/daemons/coap_listener ламався на кожному 256-му
     * coap_mid (ACK 2.04 летів, батч губився → FW.51 чистив кеш дарма).
     * Той самий hex заморожено у spec/lib/coap_server_pdu_spec.rb —
     * крос-імпл freeze-contract C-білдер ↔ Rails-парсер. */
    uint8_t pdu[128];
    const uint8_t payload[] = { 0xFF, 0x01, 0xFF };
    uint16_t n = Coap_Build_Put(pdu, sizeof pdu, 0x00FF,
                                "telemetry", "batch", "SNET-Q-00FF00FF",
                                payload, 3);
    ASSERT_EQ(n, 4 + (1 + 9) + (1 + 5) + (2 + 15) + 1 + 3);

    char hex[2 * 64 + 1];
    to_hex(hex, pdu, n);
    ASSERT_STREQ(hex,
        "400300FF"                              /* CON PUT MID=0x00FF      */
        "B974656C656D65747279"                  /* δ=11 len=9 "telemetry"  */
        "056261746368"                          /* δ=0  len=5 "batch"      */
        "0D02534E45542D512D3030464630304646"    /* δ=0  len=13+2 UID       */
        "FF" "FF01FF");

    /* ACK Брами на цей PDU (2.04, MID луною) — Ruby build_ack емітить
     * рівно ці байти, ми їх тут зараховуємо як доставку. */
    uint8_t ack[8];
    uint16_t an = from_hex(ack, "604400FF");
    ASSERT_TRUE(Coap_Reply_Confirms(ack, an, 0x00FF));
}

TEST(test_coap_build_guards) {
    uint8_t pdu[16]; /* замалий */
    ASSERT_EQ(Coap_Build_Put(pdu, sizeof pdu, 1, "telemetry", "batch", "X",
                             NULL, 0), 0);
    uint8_t big[128];
    ASSERT_EQ(Coap_Build_Put(big, sizeof big, 1, "telemetry", "", "X",
                             NULL, 0), 0); /* порожній сегмент */
}

/* Відповідь ДОСЛІВНО з CoAP-ноти SIM7020 (V1.02, гл. 4): ACK 2.05 Content, MID
 * 0x7233, payload "024" — чужі байти RFC 7252, яких наш білдер не складав. Про
 * граматику SIM7070 вона не свідчить: родина інша (03_02 §4). */
#define SIM7020_NOTE_REPLY "60457233c02105ff303234"

TEST(test_coap_parse_foreign_golden_reply) {
    uint8_t reply[32];
    uint16_t n = from_hex(reply, SIM7020_NOTE_REPLY);
    CoapHead h;
    ASSERT_TRUE(Coap_Parse_Head(reply, n, &h));
    ASSERT_EQ(h.version, 1);
    ASSERT_EQ(h.type, 2);            /* ACK */
    ASSERT_EQ(Coap_Code_Class(h.code), 2);
    ASSERT_EQ(h.message_id, 0x7233);
    ASSERT_TRUE(Coap_Reply_Confirms(reply, n, 0x7233));
    ASSERT_FALSE(Coap_Reply_Confirms(reply, n, 0x1111)); /* чужий ACK */
}

TEST(test_coap_reply_client_error_names_refusal_not_transport) {
    /* [FW.60] 4.xx на наш MID — відмова по суті: Королева гасить OTA-pending. */
    uint8_t r[8];
    uint16_t n = from_hex(r, "60841234");                     /* ACK 4.04 */
    ASSERT_TRUE(Coap_Reply_Client_Error(r, n, 0x1234));
    ASSERT_FALSE(Coap_Reply_Client_Error(r, n, 0x9999));      /* чужий ACK */
    n = from_hex(r, "60811234");                              /* ACK 4.01 (MAC) */
    ASSERT_TRUE(Coap_Reply_Client_Error(r, n, 0x1234));
    n = from_hex(r, "60451234");                              /* 2.05 — не відмова */
    ASSERT_FALSE(Coap_Reply_Client_Error(r, n, 0x1234));
    n = from_hex(r, "70001234");                              /* RST — транспорт */
    ASSERT_FALSE(Coap_Reply_Client_Error(r, n, 0x1234));
    ASSERT_FALSE(Coap_Reply_Client_Error(r, 3, 0x1234));       /* куций */
}

TEST(test_coap_reply_rejects) {
    uint8_t r[8];
    uint16_t n = from_hex(r, "60841234");                    /* ACK 4.04 */
    ASSERT_FALSE(Coap_Reply_Confirms(r, n, 0x1234));
    n = from_hex(r, "70001234");                             /* RST */
    ASSERT_FALSE(Coap_Reply_Confirms(r, n, 0x1234));
    ASSERT_FALSE(Coap_Reply_Confirms(r, 3, 0x1234));         /* куций */
    /* NON 2.05 (separate response, TKL=0 → MID не звіряємо) — приймаємо */
    n = from_hex(r, "50450001");
    ASSERT_TRUE(Coap_Reply_Confirms(r, n, 0x1234));
}

/* ════════════════════════════════════════════════════════════════════
 * 5. UPLINK-PUT (Sim7070_Coap_Put × скриптований модем)
 * ════════════════════════════════════════════════════════════════════ */
#define UP_IP    "10.0.0.1"
#define UP_MID   0x1234
#define UP_HEAD  "\x40\x03\x12\x34"  /* CON PUT, MID 0x1234 — початок PDU на дроті */
#define UP_ACK   "\x60\x44\x12\x34"  /* ACK 2.04, наш MID (golden Rails build_ack) */

#define ST_OPEN  { "AT+CAOPEN=0,0,\"UDP\",\"10.0.0.1\",5683\r\n", "\r\n+CAOPEN: 0,0\r\n\r\nOK\r\n" }
/* V1.03/V1.04 друкують перед промптом ще рядок «+CASEND: <cid>,<datalen>»; з V1.05 — ні */
#define ST_SEND  { "AT+CASEND=0,", "\r\n+CASEND: 0,78\r\n>" }
#define ST_PDU   { UP_HEAD, "\r\nOK\r\n\r\n+CADATAIND: 0\r\n" }
#define ST_READ  { "AT+CARECV=0,16\r\n", "\r\n+CARECV: 4," UP_ACK "\r\n\r\nOK\r\n" }
#define ST_CLOSE { "AT+CACLOSE=0\r\n", "\r\nOK\r\n" }

static uint16_t build_test_pdu(uint8_t *pdu, uint16_t max, uint16_t mid)
{
    static const uint8_t batch[40] = { 0x11, 0x22, 0x33 }; /* «батч» */
    return Coap_Build_Put(pdu, max, mid, "telemetry", "batch",
                          "SNET-Q-AABBCCDD", batch, sizeof batch);
}

/* Рівно ці байти й нічого понад: команди, лічені байти PDU, прибраний сокет. */
static int tx_is(const ModemSim *m, const uint8_t *pdu, uint16_t n)
{
    char want[2048];
    size_t w = (size_t)snprintf(want, sizeof want,
                                "AT+CAOPEN=0,0,\"UDP\",\"" UP_IP "\",5683\r\nAT+CASEND=0,%u\r\n",
                                (unsigned)n);
    memcpy(want + w, pdu, n);
    w += n;
    w += (size_t)snprintf(want + w, sizeof want - w, "AT+CARECV=0,16\r\nAT+CACLOSE=0\r\n");
    return m->tx_len == w && memcmp(m->tx, want, w) == 0;
}

TEST(test_uplink_happy_path) {
    static const Stage st[] = { ST_OPEN, ST_SEND, ST_PDU, ST_READ, ST_CLOSE };
    ModemSim m; modem_init(&m, st, 5);
    Sim7070Io io = { modem_src, modem_sink, &m };
    AtEngine e; At_Engine_Reset(&e);

    uint8_t pdu[128];
    uint16_t n = build_test_pdu(pdu, sizeof pdu, UP_MID);
    ASSERT_EQ(n, 78);
    ASSERT_TRUE(Sim7070_Coap_Put(&io, &e, UP_IP, 5683, pdu, n, UP_MID));
    ASSERT_TRUE(tx_is(&m, pdu, n));
    ASSERT_EQ(m.silences, 0);   /* кожен крок скінчився відповіддю: тиша коштує секунд */
    ASSERT_STREQ(modem_unread(&m), "");   /* і жоден OK не лишився чужій команді */
}

/* Найбільший батч ECB-ери сирими байтами: усі значення 0x00…0xFF (і '>', і 0x0A,
 * і Ctrl-Z) доходять до модема незайманими, одним ліченим шматком. */
TEST(test_uplink_carries_the_largest_ecb_batch_raw) {
    static const Stage st[] = { ST_OPEN, ST_SEND, ST_PDU, ST_READ, ST_CLOSE };
    ModemSim m; modem_init(&m, st, 5);
    Sim7070Io io = { modem_src, modem_sink, &m };
    AtEngine e; At_Engine_Reset(&e);

    uint8_t batch[QATT_HEADER_LEN + QATT_IV_LEN + 1056u + QATT_SIG_LEN]; /* 50 × 21 Б → 66 блоків */
    uint8_t pdu[sizeof batch + 64u];
    for (size_t i = 0; i < sizeof batch; i++) batch[i] = (uint8_t)i;
    uint16_t n = Coap_Build_Put(pdu, sizeof pdu, UP_MID, "telemetry", "batch",
                                "SNET-Q-AABBCCDD", batch, sizeof batch);
    ASSERT_TRUE(n > sizeof batch);
    ASSERT_TRUE(Sim7070_Coap_Put(&io, &e, UP_IP, 5683, pdu, n, UP_MID));
    ASSERT_TRUE(tx_is(&m, pdu, n));
}

/* Відповідь за 9 с ще доставка: розмова з мережею терпить тишу, якої локальна команда не
 * терпить. */
TEST(test_uplink_waits_for_a_slow_server) {
    static const Stage st[] = {
        ST_OPEN, ST_SEND,
        { UP_HEAD, "\r\nOK\r\n" LATER "\r\n+CADATAIND: 0\r\n" },
        ST_READ, ST_CLOSE,
    };
    ModemSim m; modem_init(&m, st, 5);
    m.pause_ms = 9000u;
    Sim7070Io io = { modem_src, modem_sink, &m };
    AtEngine e; At_Engine_Reset(&e);
    uint8_t pdu[128];
    uint16_t n = build_test_pdu(pdu, sizeof pdu, UP_MID);
    ASSERT_TRUE(Sim7070_Coap_Put(&io, &e, UP_IP, 5683, pdu, n, UP_MID));
    ASSERT_EQ(m.now, 9000);
    ASSERT_EQ(m.silences, 0);
}

/* URC немає, а відповідь у модемі лежить: тиша — привід прочитати наосліп, а не вирок. */
TEST(test_uplink_reads_even_without_the_data_indication) {
    static const Stage st[] = { ST_OPEN, ST_SEND, { UP_HEAD, "\r\nOK\r\n" }, ST_READ, ST_CLOSE };
    ModemSim m; modem_init(&m, st, 5);
    Sim7070Io io = { modem_src, modem_sink, &m };
    AtEngine e; At_Engine_Reset(&e);
    uint8_t pdu[128];
    uint16_t n = build_test_pdu(pdu, sizeof pdu, UP_MID);
    ASSERT_TRUE(Sim7070_Coap_Put(&io, &e, UP_IP, 5683, pdu, n, UP_MID));
    ASSERT_EQ(m.now, AT_SILENCE_TIMEOUT_MS);
    ASSERT_STREQ(modem_unread(&m), "");
}

/* Транспортний OK ≠ доставка: сервер мовчить → 0 (кеш житиме, FW.51), сокет закрито. Що модем
 * друкує на порожній буфер, мануал не показує, тож хоч би що з цього — тиша в розмові одна, і
 * хвоста вона не лишає: чужий OK дістався б наступній команді. */
TEST(test_uplink_ok_without_reply_is_not_delivery) {
    static const char *const empty[] = {
        "\r\n+CARECV: 0\r\n\r\nOK\r\n", "\r\n+CARECV: 0,\r\n\r\nOK\r\n",
        "\r\nERROR\r\n", "\r\n+CME ERROR: 3\r\n",
    };
    for (size_t i = 0; i < sizeof empty / sizeof empty[0]; i++) {
        const Stage st[] = { ST_OPEN, ST_SEND, { UP_HEAD, "\r\nOK\r\n" },
                             { "AT+CARECV=0,16\r\n", empty[i] }, ST_CLOSE };
        ModemSim m; modem_init(&m, st, 5);
        Sim7070Io io = { modem_src, modem_sink, &m };
        AtEngine e; At_Engine_Reset(&e);
        uint8_t pdu[128];
        uint16_t n = build_test_pdu(pdu, sizeof pdu, UP_MID);
        ASSERT_FALSE(Sim7070_Coap_Put(&io, &e, UP_IP, 5683, pdu, n, UP_MID));
        ASSERT_EQ(m.armed, 5);
        ASSERT_EQ(m.silences, 1);
        ASSERT_STREQ(modem_unread(&m), "");
    }
}

TEST(test_uplink_reply_must_be_ours_and_2xx) {
    static const char *const replies[] = {
        "\r\n+CARECV: 4,\x60\x84\x12\x34\r\n\r\nOK\r\n",  /* 4.04 — маршрут невідомий */
        "\r\n+CARECV: 4,\x60\x44\x12\x35\r\n\r\nOK\r\n",  /* 2.04 на чужий MID */
        "\r\n+CARECV: 3,\x60\x44\x12\r\n\r\nOK\r\n",      /* куций заголовок */
    };
    for (size_t i = 0; i < sizeof replies / sizeof replies[0]; i++) {
        const Stage st[] = { ST_OPEN, ST_SEND, ST_PDU, { "AT+CARECV=0,", replies[i] }, ST_CLOSE };
        ModemSim m; modem_init(&m, st, 5);
        Sim7070Io io = { modem_src, modem_sink, &m };
        AtEngine e; At_Engine_Reset(&e);
        uint8_t pdu[128];
        uint16_t n = build_test_pdu(pdu, sizeof pdu, UP_MID);
        ASSERT_FALSE(Sim7070_Coap_Put(&io, &e, UP_IP, 5683, pdu, n, UP_MID));
        ASSERT_EQ(m.armed, 5);  /* розмова дійшла до кінця: відмовив вердикт, не транспорт */
    }
}

/* Сокет не відкрився → PDU не летить, але cid звільняємо: його міг лишити відкритим
 * ребут Королеви посеред розмови, і тоді наступна спроба вже відкриється. */
TEST(test_uplink_failed_open_frees_the_socket) {
    static const char *const answers[] = {
        "\r\n+CAOPEN: 0,21\r\n\r\nOK\r\n",  /* 21 = Network not active (V1.03 §12.2.3) */
        "\r\nERROR\r\n",
        "\r\nOK\r\n",                         /* результату немає — сокета теж */
    };
    for (size_t i = 0; i < sizeof answers / sizeof answers[0]; i++) {
        const Stage st[] = { { "AT+CAOPEN=0,0,", answers[i] }, ST_CLOSE };
        ModemSim m; modem_init(&m, st, 2);
        Sim7070Io io = { modem_src, modem_sink, &m };
        AtEngine e; At_Engine_Reset(&e);
        uint8_t pdu[128];
        uint16_t n = build_test_pdu(pdu, sizeof pdu, UP_MID);
        ASSERT_FALSE(Sim7070_Coap_Put(&io, &e, UP_IP, 5683, pdu, n, UP_MID));
        ASSERT_STREQ(m.tx, "AT+CAOPEN=0,0,\"UDP\",\"" UP_IP "\",5683\r\nAT+CACLOSE=0\r\n");
    }
}

/* Відмова замість промпту: PDU не летить у командний режим. І її, і відмову після
 * даних видно одразу, без чекання тиші. */
TEST(test_uplink_refused_send_is_seen_at_once) {
    static const char *const answers[] = { "\r\nERROR\r\n", "\r\n+CME ERROR: 3\r\n" };
    for (size_t i = 0; i < sizeof answers / sizeof answers[0]; i++) {
        const Stage st[] = { ST_OPEN, { "AT+CASEND=0,78\r\n", answers[i] }, ST_CLOSE };
        ModemSim m; modem_init(&m, st, 3);
        Sim7070Io io = { modem_src, modem_sink, &m };
        AtEngine e; At_Engine_Reset(&e);
        uint8_t pdu[128];
        uint16_t n = build_test_pdu(pdu, sizeof pdu, UP_MID);
        ASSERT_FALSE(Sim7070_Coap_Put(&io, &e, UP_IP, 5683, pdu, n, UP_MID));
        ASSERT_EQ(m.armed, 3);
        ASSERT_TRUE(find_bytes(m.tx, m.tx_len, UP_HEAD) == NULL);
        ASSERT_EQ(m.silences, 0);
    }
    static const Stage after[] = { ST_OPEN, ST_SEND, { UP_HEAD, "\r\nERROR\r\n" }, ST_CLOSE };
    ModemSim m; modem_init(&m, after, 4);
    Sim7070Io io = { modem_src, modem_sink, &m };
    AtEngine e; At_Engine_Reset(&e);
    uint8_t pdu[128];
    uint16_t n = build_test_pdu(pdu, sizeof pdu, UP_MID);
    ASSERT_FALSE(Sim7070_Coap_Put(&io, &e, UP_IP, 5683, pdu, n, UP_MID));
    ASSERT_EQ(m.armed, 4);
    ASSERT_EQ(m.silences, 0);
}

/* Модем замовк до читання — у будь-якій фазі. Розмова здається за тишею, але сокет закриває:
 * модем міг відкрити його й промовчати. */
TEST(test_uplink_silence_in_any_phase_closes_the_socket) {
    static const Stage open[]   = { { "AT+CAOPEN=0,0,", "" }, ST_CLOSE };
    static const Stage prompt[] = { ST_OPEN, { "AT+CASEND=0,", "" }, ST_CLOSE };
    static const Stage final[]  = { ST_OPEN, ST_SEND, { UP_HEAD, "" }, ST_CLOSE };
    static const struct { const Stage *st; int n; } phases[] = { { open, 2 }, { prompt, 3 }, { final, 4 } };
    for (size_t i = 0; i < sizeof phases / sizeof phases[0]; i++) {
        ModemSim m; modem_init(&m, phases[i].st, phases[i].n);
        Sim7070Io io = { modem_src, modem_sink, &m };
        AtEngine e; At_Engine_Reset(&e);
        uint8_t pdu[128];
        uint16_t n = build_test_pdu(pdu, sizeof pdu, UP_MID);
        ASSERT_FALSE(Sim7070_Coap_Put(&io, &e, UP_IP, 5683, pdu, n, UP_MID));
        ASSERT_EQ(m.armed, phases[i].n);
        ASSERT_EQ(m.silences, 1);
        ASSERT_STREQ(modem_unread(&m), "");
    }
}

/* Читання відповіді теж уміє відмовити, і відмову видно одразу; мовчанку — за тишею, а
 * дедлайн розмови лишає час закрити сокет. */
TEST(test_uplink_failed_read_closes_the_socket) {
    static const struct { const char *answer; int silences; } reads[] = {
        { "\r\nERROR\r\n", 0 },
        { "\r\n+CME ERROR: 3\r\n", 0 },
        { "", 1 },
    };
    for (size_t i = 0; i < sizeof reads / sizeof reads[0]; i++) {
        const Stage st[] = { ST_OPEN, ST_SEND, ST_PDU,
                             { "AT+CARECV=0,16\r\n", reads[i].answer }, ST_CLOSE };
        ModemSim m; modem_init(&m, st, 5);
        Sim7070Io io = { modem_src, modem_sink, &m };
        AtEngine e; At_Engine_Reset(&e);
        uint8_t pdu[128];
        uint16_t n = build_test_pdu(pdu, sizeof pdu, UP_MID);
        ASSERT_FALSE(Sim7070_Coap_Put(&io, &e, UP_IP, 5683, pdu, n, UP_MID));
        ASSERT_EQ(m.armed, 5);
        ASSERT_EQ(m.silences, reads[i].silences);
        ASSERT_EQ(m.now, (uint32_t)reads[i].silences * AT_SILENCE_TIMEOUT_MS);
    }
}

/* Довжину в `+CARECV:` називає модем, і шле він справді більше, ніж просили. У буфер не
 * лягає ні байта, памʼять за ним ціла, сокет закрито. Перші байти — справжній ACK на
 * наш MID: без гарда довжини uplink іще й зарахував би доставку. Рівно повний буфер —
 * законна відповідь. */
#define X12 "XXXXXXXXXXXX"
#define X20 "XXXXXXXXXXXXXXXXXXXX"
TEST(test_oversized_reply_never_reaches_the_buffer) {
    static const Stage st[] = {
        ST_OPEN, ST_SEND, ST_PDU,
        { "AT+CARECV=0,16\r\n", "\r\n+CARECV: 64," UP_ACK X20 X20 X20 "\r\n\r\nOK\r\n" },
        ST_CLOSE,
    };
    uint8_t pdu[128];
    uint16_t n = build_test_pdu(pdu, sizeof pdu, UP_MID);

    uint8_t area[80];                      /* буфер — перші 16 Б, решта — канарка */
    memset(area, 0xA5, sizeof area);
    ModemSim m; modem_init(&m, st, 5);
    Sim7070Io io = { modem_src, modem_sink, &m };
    AtEngine e; At_Engine_Reset(&e);
    ASSERT_EQ(Sim7070_Udp_Fetch(&io, &e, UP_IP, 5683, pdu, n, area, 16), 0);
    for (size_t i = 0; i < sizeof area; i++) ASSERT_EQ(area[i], 0xA5);
    ASSERT_EQ(m.armed, 5);

    ModemSim m2; modem_init(&m2, st, 5);
    Sim7070Io io2 = { modem_src, modem_sink, &m2 };
    At_Engine_Reset(&e);
    ASSERT_FALSE(Sim7070_Coap_Put(&io2, &e, UP_IP, 5683, pdu, n, UP_MID));
    ASSERT_EQ(m2.armed, 5);

    static const Stage exact[] = {
        ST_OPEN, ST_SEND, ST_PDU,
        { "AT+CARECV=0,16\r\n", "\r\n+CARECV: 16," UP_ACK X12 "\r\n\r\nOK\r\n" },
        ST_CLOSE,
    };
    ModemSim m3; modem_init(&m3, exact, 5);
    Sim7070Io io3 = { modem_src, modem_sink, &m3 };
    At_Engine_Reset(&e);
    ASSERT_EQ(Sim7070_Udp_Fetch(&io3, &e, UP_IP, 5683, pdu, n, area, 16), 16);
    ASSERT_EQ(area[15], 'X');
    ASSERT_EQ(area[16], 0xA5);
}

/* Що модем ставить між тілом і фіналом, мануал не показує: OK упритул до останнього байта —
 * теж фінал, а не хвіст лінії `+CARECV:`, і тиші коштувати не сміє. */
TEST(test_uplink_final_ok_right_after_the_body) {
    static const Stage st[] = {
        ST_OPEN, ST_SEND, ST_PDU,
        { "AT+CARECV=0,16\r\n", "\r\n+CARECV: 4," UP_ACK "OK\r\n" },
        ST_CLOSE,
    };
    ModemSim m; modem_init(&m, st, 5);
    Sim7070Io io = { modem_src, modem_sink, &m };
    AtEngine e; At_Engine_Reset(&e);
    uint8_t pdu[128];
    uint16_t n = build_test_pdu(pdu, sizeof pdu, UP_MID);
    ASSERT_TRUE(Sim7070_Coap_Put(&io, &e, UP_IP, 5683, pdu, n, UP_MID));
    ASSERT_EQ(m.silences, 0);
}

/* `+CADATAIND` буває й до фінала CASEND — відповідь не губимо. */
TEST(test_uplink_early_data_indication_is_kept) {
    static const Stage st[] = {
        ST_OPEN, ST_SEND,
        { UP_HEAD, "\r\n+CADATAIND: 0\r\n\r\nOK\r\n" },
        ST_READ, ST_CLOSE,
    };
    ModemSim m; modem_init(&m, st, 5);
    Sim7070Io io = { modem_src, modem_sink, &m };
    AtEngine e; At_Engine_Reset(&e);
    uint8_t pdu[128];
    uint16_t n = build_test_pdu(pdu, sizeof pdu, UP_MID);
    ASSERT_TRUE(Sim7070_Coap_Put(&io, &e, UP_IP, 5683, pdu, n, UP_MID));
    ASSERT_EQ(m.silences, 0);
}

/* PDU найбільшого підписаного батча: records записів по rec_len, UID максимальної довжини. */
static uint16_t batch_pdu_len(uint16_t records, uint16_t rec_len)
{
    static uint8_t payload[QATT_BUFFER_SIZE], pdu[QATT_BUFFER_SIZE + 64];
    char uid[QATT_UID_MAX + 1u];
    memset(uid, 'Q', QATT_UID_MAX);
    uid[QATT_UID_MAX] = '\0';
    uint16_t ct = (uint16_t)((records * rec_len + 15u) / 16u * 16u);  /* CBC-вирівнювання */
    return Coap_Build_Put(pdu, sizeof pdu, 1, "telemetry", "batch", uid, payload,
                          (uint16_t)(QATT_HEADER_LEN + QATT_IV_LEN + ct + QATT_SIG_LEN));
}

/* Межа батча — зі справжнього білдера PDU, а не з припущення: на запис більше — і вона вже перевищена. Батч їде одним
 * IP-пакетом і там, де MTU 1280 (RFC 7252 §4.6), хоч би заголовок був довшим, IPv6. ECB везе повний кеш одним батчем;
 * CCM — ні, а одним PDU він довший і за стелю команди (числа — 03_02 §3). */
TEST(test_batch_against_casend_ceiling) {
    ASSERT_EQ(SIM7070_CASEND_MAX, 1459);
    ASSERT_TRUE(FLUSH_PDU_MAX <= SIM7070_CASEND_MAX);
    ASSERT_TRUE(FLUSH_PDU_MAX + 40u + 8u <= 1280u);
    ASSERT_EQ(batch_pdu_len(0, 21), FLUSH_PDU_OVERHEAD);

    ASSERT_TRUE(FLUSH_BATCH_RECORDS(21u) >= CACHE_MAX_ENTRIES);
    ASSERT_EQ(batch_pdu_len(CACHE_MAX_ENTRIES, 21), 1207);

    const uint16_t ccm = (uint16_t)FLUSH_BATCH_RECORDS(QUEEN_CCM_RECORD_LEN);
    ASSERT_EQ(batch_pdu_len(ccm, QUEEN_CCM_RECORD_LEN), 1207);
    ASSERT_TRUE(batch_pdu_len(ccm, QUEEN_CCM_RECORD_LEN) <= FLUSH_PDU_MAX);
    ASSERT_TRUE(batch_pdu_len((uint16_t)(ccm + 1u), QUEEN_CCM_RECORD_LEN) > FLUSH_PDU_MAX);
    ASSERT_TRUE(batch_pdu_len(CACHE_MAX_ENTRIES, QUEEN_CCM_RECORD_LEN) > SIM7070_CASEND_MAX);

    /* Понад стелю модема не чіпаємо взагалі. */
    ModemSim m; modem_init(&m, NULL, 0);
    Sim7070Io io = { modem_src, modem_sink, &m };
    AtEngine e; At_Engine_Reset(&e);
    static const uint8_t big[SIM7070_CASEND_MAX + 1u];
    ASSERT_FALSE(Sim7070_Coap_Put(&io, &e, UP_IP, 5683, big, sizeof big, UP_MID));
    ASSERT_EQ(m.tx_len, 0);
}

/* [FW.2] Повний CCM-кеш доїжджає. Одним PDU він довший за AT+CASEND: розмова відмовляла щофлашу, кеш стояв, а з ним
 * пульс і poll. Цикл — той самий, що у Flush_Cache_To_Rails: пакування → PUT → звільнення, кожен батч під власним MID. */
TEST(test_full_ccm_cache_reaches_the_server) {
    static const Stage st[] = {
        ST_OPEN, ST_SEND, ST_PDU, ST_READ, ST_CLOSE,
        ST_OPEN, ST_SEND,
        { "\x40\x03\x12\x35", "\r\nOK\r\n\r\n+CADATAIND: 0\r\n" },
        { "AT+CARECV=0,16\r\n", "\r\n+CARECV: 4,\x60\x44\x12\x35\r\n\r\nOK\r\n" },
        ST_CLOSE,
    };
    ModemSim m; modem_init(&m, st, 10);
    Sim7070Io io = { modem_src, modem_sink, &m };
    AtEngine e; At_Engine_Reset(&e);

    static EdgeCache cache[CACHE_MAX_ENTRIES];
    uint8_t count = 0, delivered[CACHE_MAX_ENTRIES + 1] = {0};
    memset(cache, 0, sizeof cache);
    for (uint8_t did = 1; did <= CACHE_MAX_ENTRIES; did++) {
        uint8_t tail[EDGE_SLOT_PAYLOAD_MAX];
        memset(tail, did, sizeof tail);
        (void)Cifo_Upsert(cache, &count, did, tail, -80, 0, EDGE_FMT_CCM_AIR, NULL);
    }

    char uid[QATT_UID_MAX + 1u];
    memset(uid, 'Q', QATT_UID_MAX);
    uid[QATT_UID_MAX] = '\0';
    uint16_t mid = UP_MID;
    int ok;
    do {
        static uint8_t payload[QATT_BUFFER_SIZE], pdu[QATT_BUFFER_SIZE + 64];
        uint8_t *ct = &payload[QATT_HEADER_LEN + QATT_IV_LEN], packed;
        const uint16_t len = Cifo_Pack_Batch(cache, &count, EDGE_FMT_CCM_AIR, ct, &packed);
        const uint16_t n = Coap_Build_Put(pdu, sizeof pdu, mid, "telemetry", "batch", uid, payload,
                                          (uint16_t)(QATT_HEADER_LEN + QATT_IV_LEN + (len + 15u) / 16u * 16u + QATT_SIG_LEN));
        ok = Sim7070_Coap_Put(&io, &e, UP_IP, 5683, pdu, n, mid++);
        if (ok) {
            for (uint8_t r = 0; r < packed; r++) delivered[ct[r * QUEEN_CCM_RECORD_LEN + 3]]++;
            (void)Cifo_Release_Batch(cache, &count, packed);
        }
    } while (ok && count > 0u);

    ASSERT_EQ(count, 0);
    for (uint8_t did = 1; did <= CACHE_MAX_ENTRIES; did++) ASSERT_EQ(delivered[did], 1);
    ASSERT_EQ(m.armed, 10);
    ASSERT_EQ(m.silences, 0);
    ASSERT_STREQ(modem_unread(&m), "");
}

#define ST_DNS_PDP { "AT+CDNSPDPID=0\r\n", "\r\nOK\r\n" }

TEST(test_resolve_host_urc_before_and_after_ok) {
    static const Stage before[] = {
        ST_DNS_PDP,
        { "AT+CDNSGIP=\"api.silkennet.com\",2,3000\r\n",
          "\r\n+CDNSGIP: 1,\"api.silkennet.com\",\"10.20.30.40\"\r\n\r\nOK\r\n" },
    };
    ModemSim m; modem_init(&m, before, 2);
    Sim7070Io io = { modem_src, modem_sink, &m };
    AtEngine e; At_Engine_Reset(&e);
    char ip[16];
    ASSERT_TRUE(Sim7070_Resolve_Host(&io, &e, "api.silkennet.com", ip, sizeof ip));
    ASSERT_STREQ(ip, "10.20.30.40");
    /* мережу обрано ДО запиту, і запит несе всі три параметри (V1.03 §19.2.3) */
    ASSERT_STREQ(m.tx, "AT+CDNSPDPID=0\r\nAT+CDNSGIP=\"api.silkennet.com\",2,3000\r\n");

    /* Адреса — з третьої спроби самого модема: серія в 9 с, і розмова її дочікується */
    static const Stage after[] = {
        ST_DNS_PDP,
        { "AT+CDNSGIP=\"api.silkennet.com\"",
          "\r\nOK\r\n" LATER "\r\n+CDNSGIP: 1,\"api.silkennet.com\",\"10.20.30.41\",\"2a00::1\"\r\n" },
    };
    ModemSim m2; modem_init(&m2, after, 2);
    m2.pause_ms = (1u + SIM7070_DNS_RECOUNT) * SIM7070_DNS_TIMEOUT_MS;
    Sim7070Io io2 = { modem_src, modem_sink, &m2 };
    At_Engine_Reset(&e);
    ASSERT_TRUE(Sim7070_Resolve_Host(&io2, &e, "api.silkennet.com", ip, sizeof ip));
    ASSERT_STREQ(ip, "10.20.30.41");

    /* DNS впав → 0 (флеш цього кола пропускається, кеш живе — FW.51). Відмова на сам
     * вибір мережі запиту не спиняє: SIM7080G відповідав і без нього. */
    static const Stage fail[] = { { "AT+CDNSPDPID", "\r\nERROR\r\n" }, { "AT+CDNSGIP", "\r\nERROR\r\n" } };
    ModemSim m3; modem_init(&m3, fail, 2);
    Sim7070Io io3 = { modem_src, modem_sink, &m3 };
    At_Engine_Reset(&e);
    ASSERT_FALSE(Sim7070_Resolve_Host(&io3, &e, "api.silkennet.com", ip, sizeof ip));
    ASSERT_EQ(m3.armed, 2);

    /* OK і «+CDNSGIP: 0,<err>» — модем відмовив, адреси немає */
    static const Stage refused[] = { ST_DNS_PDP, { "AT+CDNSGIP", "\r\nOK\r\n\r\n+CDNSGIP: 0,3\r\n" } };
    ModemSim m4; modem_init(&m4, refused, 2);
    Sim7070Io io4 = { modem_src, modem_sink, &m4 };
    At_Engine_Reset(&e);
    ASSERT_FALSE(Sim7070_Resolve_Host(&io4, &e, "api.silkennet.com", ip, sizeof ip));
    ASSERT_EQ(m4.silences, 0);
}

/* [FW.58] Предикат re-resolve: стрік провалів < поріг → тримаємо IP; >= поріг →
 * інвалідація CDNSGIP-кешу (наступний flush ре-резолвить — A-запис flip failover). */
TEST(test_fw58_reresolve_predicate) {
    ASSERT_FALSE(Coap_Reresolve_Due(0u));
    ASSERT_FALSE(Coap_Reresolve_Due((uint8_t)(COAP_RERESOLVE_THRESHOLD - 1u)));
    ASSERT_TRUE(Coap_Reresolve_Due(COAP_RERESOLVE_THRESHOLD));
    ASSERT_TRUE(Coap_Reresolve_Due(255u));
}

/* [HW.31] «Лише LTE» — умова передачі: GSM-стелі підсилення модуля нижчі за пік
 * антени поз. 11 (queen_antenna_shortlist §2.1). Режим — стан ЗАЛІЗА: ворота читають його
 * щофлешу й відчиняють лише на рядок «+CNMP: 38»; OK рядком не є. Про мережу вони мовчать —
 * її судить Sim7070_Ensure_Pdp. */
#define CNMP_ASK "AT+CNMP?\r\n"
#define CNMP_SET "AT+CNMP=38\r\n"
#define CNMP_IS(mode) "\r\n+CNMP: " mode "\r\n\r\nOK\r\n"
#define OK_ "\r\nOK\r\n"

TEST(test_hw31_lte_only_gate) {
    /* 38 = «лише LTE» (SIMCom AT Manual V1.03 §5.2.16); 2 (auto) чи 51 (GSM+LTE)
     * тихо повернули б 2G — і вихід за стелю антени. */
    ASSERT_STREQ(SIM7070_CMD_LTE_ONLY, CNMP_SET);
    ASSERT_STREQ(SIM7070_CMD_READ_MODE, CNMP_ASK);
    ASSERT_EQ(SIM7070_MODE_LTE_ONLY, 38);

    static const struct { const char *read, *set, *again; int open; } cases[] = {
        { CNMP_IS("2"),    OK_,                       CNMP_IS("38"), 1 },  /* режим забуто: NVRAM, заводський скид */
        { "\r\nERROR\r\n", OK_,                       CNMP_IS("38"), 1 },
        { CNMP_IS("2"),    OK_,                       CNMP_IS("2"),  0 },  /* OK є, а режим той самий */
        { CNMP_IS("51"),   "\r\nERROR\r\n",           CNMP_IS("51"), 0 },
        { CNMP_IS("13"),   "\r\n+CME ERROR: 3\r\n",   "\r\nERROR\r\n", 0 },
        { "",              "",                        "",            0 },
    };
    for (size_t i = 0; i < sizeof cases / sizeof cases[0]; i++) {
        const Stage st[] = { { CNMP_ASK, cases[i].read }, { CNMP_SET, cases[i].set }, { CNMP_ASK, cases[i].again } };
        ModemSim m; modem_init(&m, st, 3);
        m.limits = (AtLimits)AT_LIMITS_LOCAL(0u, 3u);
        Sim7070Io io = { modem_src, modem_sink, &m };
        AtEngine e; At_Engine_Reset(&e);
        ASSERT_EQ(Sim7070_Ensure_Lte_Only(&io, &e), cases[i].open);
        ASSERT_STREQ(m.tx, CNMP_ASK CNMP_SET CNMP_ASK);
    }

    /* Режим стоїть → одне читання, і більше нічого */
    static const Stage held[] = { { CNMP_ASK, CNMP_IS("38") } };
    ModemSim m; modem_init(&m, held, 1);
    Sim7070Io io = { modem_src, modem_sink, &m };
    AtEngine e; At_Engine_Reset(&e);
    ASSERT_TRUE(Sim7070_Ensure_Lte_Only(&io, &e));
    ASSERT_STREQ(m.tx, CNMP_ASK);
}

/* [HW.31] Загублені відповіді флашу не коштують, доки режим стоїть: кожна команда має свій
 * час, і досить одного прочитаного рядка. Межі — ті, що дає воротам main.c. */
TEST(test_hw31_gate_survives_lost_answers) {
    static const Stage lost[] = { { CNMP_ASK, "" }, { CNMP_SET, "" }, { CNMP_ASK, LATER CNMP_IS("38") } };
    ModemSim m; modem_init(&m, lost, 3);
    m.limits = (AtLimits)AT_LIMITS_LOCAL(0u, 3u);
    m.pause_ms = AT_INIT_BUDGET_MS / 2u;
    Sim7070Io io = { modem_src, modem_sink, &m };
    AtEngine e; At_Engine_Reset(&e);
    ASSERT_TRUE(Sim7070_Ensure_Lte_Only(&io, &e));
    ASSERT_EQ(m.silences, 2);
    ASSERT_EQ(m.now, 2u * AT_INIT_BUDGET_MS + AT_INIT_BUDGET_MS / 2u);
}

/* 🔴 [HW.31] Відповідь не загублена, а ПІЗНЯ: вона приходить уже на наступну команду. Її OK —
 * не згода на CNMP=38: тут модем стоїть у режимі 2 і на нього відмовляє. А пізній рядок «38»
 * лишається правдою про режим, хоч би на яку команду прийшов. */
TEST(test_hw31_late_answer_is_not_consent) {
    static const Stage refused[] = {
        { CNMP_ASK, LATER CNMP_IS("2") }, { CNMP_SET, "\r\nERROR\r\n" }, { CNMP_ASK, CNMP_IS("2") },
    };
    static const Stage held[] = { { CNMP_ASK, LATER CNMP_IS("38") }, { CNMP_SET, OK_ } };
    static const struct { const Stage *st; int n, open; } cases[] = { { refused, 3, 0 }, { held, 2, 1 } };
    for (size_t i = 0; i < sizeof cases / sizeof cases[0]; i++) {
        ModemSim m; modem_init(&m, cases[i].st, cases[i].n);
        m.limits = (AtLimits)AT_LIMITS_LOCAL(0u, 3u);
        m.pause_ms = AT_INIT_BUDGET_MS + 100u;
        Sim7070Io io = { modem_src, modem_sink, &m };
        AtEngine e; At_Engine_Reset(&e);
        ASSERT_EQ(Sim7070_Ensure_Lte_Only(&io, &e), cases[i].open);
        ASSERT_EQ(m.armed, cases[i].n);
    }
}

/* [FW.56 · HW.41] APP-мережа: стан каже модем. Приклад відповіді — TCPUDP-нота V1.03, гл. 4. */
#define CNACT_IS(status) "\r\n+CNACT: 0," status ",\"10.94.36.44\"\r\n+CNACT: 1,0,\"0.0.0.0\"\r\n" \
                         "+CNACT: 2,0,\"0.0.0.0\"\r\n+CNACT: 3,0,\"0.0.0.0\"\r\n\r\nOK\r\n"
#define PDP_ASK "AT+CNACT?\r\n"
#define PDP_ON  "AT+CNACT=0,1\r\n"

/* Активна → жодної зайвої команди. Активна ЧУЖА (індекс 1) — не наша. */
TEST(test_pdp_active_needs_no_command) {
    static const Stage up[] = { { PDP_ASK, CNACT_IS("1") } };
    ModemSim m; modem_init(&m, up, 1);
    Sim7070Io io = { modem_src, modem_sink, &m };
    AtEngine e; At_Engine_Reset(&e);
    ASSERT_TRUE(Sim7070_Ensure_Pdp(&io, &e));
    ASSERT_STREQ(m.tx, PDP_ASK);

    static const Stage other[] = {
        { PDP_ASK, "\r\n+CNACT: 1,1,\"10.94.36.44\"\r\n+CNACT: 0,0,\"0.0.0.0\"\r\n\r\nOK\r\n" },
        { PDP_ON,  "\r\nOK\r\n\r\n+APP PDP: 0,ACTIVE\r\n" },
    };
    ModemSim m2; modem_init(&m2, other, 2);
    Sim7070Io io2 = { modem_src, modem_sink, &m2 };
    At_Engine_Reset(&e);
    ASSERT_TRUE(Sim7070_Ensure_Pdp(&io2, &e));
    ASSERT_STREQ(m2.tx, PDP_ASK PDP_ON);
}

/* OK → пауза → ACTIVE: активація скінчилась аж на URC, і саме його чекаємо. */
TEST(test_pdp_ok_is_not_yet_activation) {
    static const Stage slow[] = {
        { PDP_ASK, CNACT_IS("0") },
        { PDP_ON,  "\r\nOK\r\n" LATER "\r\n+APP PDP: 0,ACTIVE\r\n" },
    };
    ModemSim m; modem_init(&m, slow, 2);
    m.pause_ms = 8000u;
    Sim7070Io io = { modem_src, modem_sink, &m };
    AtEngine e; At_Engine_Reset(&e);
    ASSERT_TRUE(Sim7070_Ensure_Pdp(&io, &e));
    ASSERT_EQ(m.now, 8000);
    ASSERT_STREQ(m.tx, PDP_ASK PDP_ON);
}

/* URC буває й до фінала — це та сама відповідь: ні тиші, ні зайвого читання. */
TEST(test_pdp_active_before_ok_is_kept) {
    static const Stage early[] = {
        { PDP_ASK, CNACT_IS("0") },
        { PDP_ON,  "\r\n+APP PDP: 0,ACTIVE\r\n\r\nOK\r\n" },
    };
    ModemSim m; modem_init(&m, early, 2);
    Sim7070Io io = { modem_src, modem_sink, &m };
    AtEngine e; At_Engine_Reset(&e);
    ASSERT_TRUE(Sim7070_Ensure_Pdp(&io, &e));
    ASSERT_STREQ(m.tx, PDP_ASK PDP_ON);
    ASSERT_EQ(m.silences, 0);
}

/* OK, а URC так і немає: судить стан, і відмова — лише коли модем сам каже «0». Незнайомий
 * стан (2 «In operation», з V1.04) і рядок не за мануалом мережі не спростовують: на
 * неактивній відмовить сокет, а відмова тут спинила б кожен флаш. */
TEST(test_pdp_refuses_only_on_the_modems_word) {
    static const struct { const char *state; int go; } cases[] = {
        { CNACT_IS("0"), 0 },
        { CNACT_IS("2"), 1 },
        { "\r\n+CNACT:0,1,\"10.94.36.44\"\r\n\r\nOK\r\n", 1 },
        { "\r\nERROR\r\n", 1 },
        { "", 1 },
    };
    for (size_t i = 0; i < sizeof cases / sizeof cases[0]; i++) {
        const Stage st[] = { { PDP_ASK, cases[i].state }, { PDP_ON, "\r\nOK\r\n" }, { PDP_ASK, cases[i].state } };
        ModemSim m; modem_init(&m, st, 3);
        Sim7070Io io = { modem_src, modem_sink, &m };
        AtEngine e; At_Engine_Reset(&e);
        ASSERT_EQ(Sim7070_Ensure_Pdp(&io, &e), cases[i].go);
        ASSERT_STREQ(m.tx, PDP_ASK PDP_ON PDP_ASK);
    }
}

/* DEACTIVE — відмова мережі: одразу, без чекання й без нових команд. */
TEST(test_pdp_deactive_is_refusal) {
    static const Stage no[] = {
        { PDP_ASK, CNACT_IS("0") },
        { PDP_ON,  "\r\nOK\r\n\r\n+APP PDP: 0,DEACTIVE\r\n" },
    };
    ModemSim m; modem_init(&m, no, 2);
    Sim7070Io io = { modem_src, modem_sink, &m };
    AtEngine e; At_Engine_Reset(&e);
    ASSERT_FALSE(Sim7070_Ensure_Pdp(&io, &e));
    ASSERT_STREQ(m.tx, PDP_ASK PDP_ON);
    ASSERT_EQ(m.silences, 0);
}

/* ERROR на активацію — ще не вирок: відповідь на перше читання загубилась, мережа вже
 * активна, і судить друге. Неактивна й удруге — відмова. */
TEST(test_pdp_error_is_judged_by_state) {
    static const struct { const char *state; int active; } second[] = {
        { CNACT_IS("1"), 1 }, { CNACT_IS("0"), 0 },
    };
    for (size_t i = 0; i < sizeof second / sizeof second[0]; i++) {
        const Stage st[] = { { PDP_ASK, "" }, { PDP_ON, "\r\nERROR\r\n" }, { PDP_ASK, second[i].state } };
        ModemSim m; modem_init(&m, st, 3);
        Sim7070Io io = { modem_src, modem_sink, &m };
        AtEngine e; At_Engine_Reset(&e);
        ASSERT_EQ(Sim7070_Ensure_Pdp(&io, &e), second[i].active);
        ASSERT_STREQ(m.tx, PDP_ASK PDP_ON PDP_ASK);
        ASSERT_EQ(m.silences, 1);
    }
}

/* ════════════════════════════════════════════════════════════════════
 * 6. [FW.60] POLL-ПРИМІТИВИ — GET-білдер, payload-екстрактор, binary-read,
 *    сира UDP-розмова CA*-сім'ї
 * ════════════════════════════════════════════════════════════════════ */
/* Freeze-contract з Rails-боком: той самий hex заморожено у
 * spec/lib/coap_server_pdu_spec.rb (golden GET poll) — C-білдер ↔ Rails-парсер.
 * GET poll/SNET-Q-00000001?fw=42, MID 0x1234:
 * 40011234 B4 "poll" 0D02 <uid:15> 45 "fw=42" */
TEST(test_fw60_coap_build_get_golden) {
    uint8_t pdu[96];
    uint16_t n = Coap_Build_Get(pdu, sizeof pdu, 0x1234,
                                "poll", "SNET-Q-00000001", "fw=42", NULL, NULL, NULL);
    static const uint8_t expected[] = {
        0x40, 0x01, 0x12, 0x34,
        0xB4, 'p', 'o', 'l', 'l',
        0x0D, 0x02, 'S','N','E','T','-','Q','-','0','0','0','0','0','0','0','1',
        0x45, 'f','w','=','4','2'
    };
    ASSERT_EQ(n, (uint16_t)sizeof expected);
    ASSERT_TRUE(memcmp(pdu, expected, sizeof expected) == 0);
}

TEST(test_fw60_coap_build_get_two_queries_and_guards) {
    uint8_t pdu[96];
    /* Друга query-пара — окрема опція 15 з delta 0 (RFC 7252). */
    uint16_t n = Coap_Build_Get(pdu, sizeof pdu, 0x0001,
                                "ota", "X", "v=7", "ch=3", NULL, NULL);
    ASSERT_TRUE(n > 0u);
    /* ... B3"ota" 01"X" 43"v=7" 03"ch=3" — друга query delta=0, len=4 */
    ASSERT_EQ(pdu[4], 0xB3);              /* Uri-Path delta 11 len 3 */
    ASSERT_EQ(pdu[10], 0x43);             /* Uri-Query delta 4 len 3 */
    ASSERT_EQ(pdu[14], 0x04);             /* друга query: delta 0 len 4 */
    ASSERT_EQ(Coap_Build_Get(pdu, sizeof pdu, 1, "", "X", "q", NULL, NULL, NULL), 0);   /* порожній сегмент */
    ASSERT_EQ(Coap_Build_Get(pdu, 8, 1, "poll", "LONG-UID-123456", "q=1", NULL, NULL, NULL), 0); /* не влізло */
    /* [SEC.38] Третя query (MAC) — теж окрема опція з delta 0, останньою. */
    n = Coap_Build_Get(pdu, sizeof pdu, 0x0001, "ota", "X", "v=7", "ch=3", NULL, "m=ab");
    ASSERT_TRUE(n > 0u);
    ASSERT_EQ(pdu[19], 0x04);             /* третя query: delta 0 len 4 */
    ASSERT_TRUE(memcmp(pdu + 20, "m=ab", 4) == 0);
    ASSERT_EQ(n, (uint16_t)24);
}

/* Той самий чужий golden: 2.05 Content із payload "024" за опцією Observe-класу. */
TEST(test_fw60_extract_payload_foreign_golden) {
    uint8_t reply[32];
    uint16_t n = from_hex(reply, SIM7020_NOTE_REPLY);
    const uint8_t *pl = NULL;
    uint16_t pl_len = 0;
    ASSERT_TRUE(Coap_Reply_Extract_Payload(reply, n, 0x7233, &pl, &pl_len));
    ASSERT_EQ(pl_len, 3);
    ASSERT_TRUE(memcmp(pl, "024", 3) == 0);
}

TEST(test_fw60_extract_payload_edges) {
    const uint8_t *pl = NULL;
    uint16_t pl_len = 9;
    /* 2.04 ACK без payload — валідно, тіла нема. */
    static const uint8_t ack[] = { 0x60, 0x44, 0x00, 0x07 };
    ASSERT_TRUE(Coap_Reply_Extract_Payload(ack, 4, 0x0007, &pl, &pl_len));
    ASSERT_EQ(pl_len, 0);
    /* Чужий MID на ACK → відмова. */
    ASSERT_FALSE(Coap_Reply_Extract_Payload(ack, 4, 0x0008, &pl, &pl_len));
    /* RST → відмова. */
    static const uint8_t rst[] = { 0x70, 0x00, 0x00, 0x07 };
    ASSERT_FALSE(Coap_Reply_Extract_Payload(rst, 4, 0x0007, &pl, &pl_len));
    /* TKL=2: токен проминається, payload після маркера на межі опцій. */
    static const uint8_t tkl2[] = { 0x62, 0x45, 0x00, 0x07, 0xAA, 0xBB, 0xFF, 0x01, 0x02 };
    ASSERT_TRUE(Coap_Reply_Extract_Payload(tkl2, sizeof tkl2, 0x0007, &pl, &pl_len));
    ASSERT_EQ(pl_len, 2);
    ASSERT_EQ(pl[0], 0x01);
    /* Маркер без тіла → format error (дзеркало Rails-парсера). */
    static const uint8_t bare[] = { 0x60, 0x45, 0x00, 0x07, 0xFF };
    ASSERT_FALSE(Coap_Reply_Extract_Payload(bare, sizeof bare, 0x0007, &pl, &pl_len));
    /* 0xFF ВСЕРЕДИНІ опції ≠ маркер (клас бага FW.56): опція 11 len 1
     * зі значенням 0xFF, справжній payload далі. */
    static const uint8_t ff_opt[] = { 0x60, 0x45, 0x00, 0x07, 0xB1, 0xFF, 0xFF, 0x5A };
    ASSERT_TRUE(Coap_Reply_Extract_Payload(ff_opt, sizeof ff_opt, 0x0007, &pl, &pl_len));
    ASSERT_EQ(pl_len, 1);
    ASSERT_EQ(pl[0], 0x5A);
}

/* Binary-read повз токенайзер: 0x0A всередині сирих байтів НЕ ламає читання. */
TEST(test_fw60_at_read_n_binary_safe) {
    static const Stage st[] = { { "PING", "\x01\x0A\xFF\x0D\x05rest" } };
    ModemSim m; modem_init(&m, st, 1);
    Sim7070Io io = { modem_src, modem_sink, &m };
    ASSERT_TRUE(io.sink(io.io, (const uint8_t *)"PING", 4)); /* озброїти reply */
    uint8_t buf[8];
    ASSERT_EQ(At_Read_N(io.src, io.io, buf, 5), 5);
    ASSERT_EQ(buf[1], 0x0A); /* лічене читання, не line-based */
    ASSERT_EQ(buf[2], 0xFF);
    /* Тиша після вичерпання reply → недочит. */
    ASSERT_EQ(At_Read_N(io.src, io.io, buf, 8), 4); /* "rest" */
}

/* Повна сира UDP-розмова: CAOPEN → '>' → PDU → OK → +CADATAIND → CARECV
 * (заголовок посимвольно + сирі байти З 0x0A всередині) → CACLOSE. */
TEST(test_fw60_udp_fetch_happy_path) {
    /* Відповідь: 2.05 (MID 0x1234) + 0xFF + 5 байт тіла (з \n усередині). */
    static const Stage st[] = {
        { "AT+CAOPEN=0,0,\"UDP\",\"10.0.0.1\",5683",
          "\r\n+CAOPEN: 0,0\r\n\r\nOK\r\n" },
        { "AT+CASEND=0,", "\r\n> " },
        { "\x40\x01\x12\x34", "\r\nOK\r\n\r\n+CADATAIND: 0\r\n" },
        { "AT+CARECV=0,",
          "\r\n+CARECV: 10,\x60\x45\x12\x34\xFF\x21\x0A\x22\x0D\x23\r\nOK\r\n" },
        { "AT+CACLOSE=0", "\r\nOK\r\n" },
    };
    ModemSim m; modem_init(&m, st, 5);
    Sim7070Io io = { modem_src, modem_sink, &m };
    AtEngine e; At_Engine_Reset(&e);

    static const uint8_t pdu[] = { 0x40, 0x01, 0x12, 0x34 };
    uint8_t reply[64];
    uint16_t got = Sim7070_Udp_Fetch(&io, &e, "10.0.0.1", 5683,
                                     pdu, sizeof pdu, reply, sizeof reply);
    ASSERT_EQ(got, 10);
    const uint8_t *pl = NULL;
    uint16_t pl_len = 0;
    ASSERT_TRUE(Coap_Reply_Extract_Payload(reply, got, 0x1234, &pl, &pl_len));
    ASSERT_EQ(pl_len, 5);
    ASSERT_EQ(pl[1], 0x0A); /* сирий 0x0A пережив увесь тракт */
    ASSERT_EQ(m.silences, 0);
}

TEST(test_fw60_udp_fetch_failures) {
    uint8_t reply[32];
    static const uint8_t pdu[] = { 0x40, 0x01, 0x01, 0x01 };

    /* CAOPEN result != 0 → сокет не відкрився. */
    static const Stage bad_open[] = {
        { "AT+CAOPEN=0,", "\r\n+CAOPEN: 0,23\r\n\r\nOK\r\n" },
        { "AT+CACLOSE=0", "\r\nOK\r\n" },
    };
    ModemSim m1; modem_init(&m1, bad_open, 2);
    Sim7070Io io1 = { modem_src, modem_sink, &m1 };
    AtEngine e1; At_Engine_Reset(&e1);
    ASSERT_EQ(Sim7070_Udp_Fetch(&io1, &e1, "10.0.0.1", 5683, pdu, 4, reply, sizeof reply), 0);
    ASSERT_EQ(m1.armed, 2);

    /* Тиша замість +CADATAIND (сервер не відповів) → 0, сокет прибрано. */
    static const Stage no_data[] = {
        { "AT+CAOPEN=0,", "\r\n+CAOPEN: 0,0\r\n\r\nOK\r\n" },
        { "AT+CASEND=0,", "\r\n> " },
        { "\x40\x01\x01\x01", "\r\nOK\r\n" },
        { "AT+CARECV=0,", "\r\n+CARECV: 0\r\n\r\nOK\r\n" },
        { "AT+CACLOSE=0", "\r\nOK\r\n" },
    };
    ModemSim m2; modem_init(&m2, no_data, 5);
    Sim7070Io io2 = { modem_src, modem_sink, &m2 };
    AtEngine e2; At_Engine_Reset(&e2);
    ASSERT_EQ(Sim7070_Udp_Fetch(&io2, &e2, "10.0.0.1", 5683, pdu, 4, reply, sizeof reply), 0);
    ASSERT_EQ(m2.armed, 5); /* best-effort прибирання */

    /* Тіло урвалось на півслові → довжина не зійшлась, відповіді немає, сокет прибрано. */
    static const Stage cut[] = {
        { "AT+CAOPEN=0,", "\r\n+CAOPEN: 0,0\r\n\r\nOK\r\n" },
        { "AT+CASEND=0,", "\r\n> " },
        { "\x40\x01\x01\x01", "\r\nOK\r\n\r\n+CADATAIND: 0\r\n" },
        { "AT+CARECV=0,", "\r\n+CARECV: 20,junk" },
        { "AT+CACLOSE=0", "\r\nOK\r\n" },
    };
    ModemSim m3; modem_init(&m3, cut, 5);
    Sim7070Io io3 = { modem_src, modem_sink, &m3 };
    AtEngine e3; At_Engine_Reset(&e3);
    ASSERT_EQ(Sim7070_Udp_Fetch(&io3, &e3, "10.0.0.1", 5683, pdu, 4, reply, sizeof reply), 0);
    ASSERT_EQ(m3.armed, 5);
}

/* ════════════════════════════════════════════════════════════════════ */
int main(void)
{
    printf("════════════════════════════════════════════════════════════════════\n");
    printf("  [FW.3/FW.56/FW.60] AT-engine + CoAP PDU + розмови з SIM7070G (host)\n");
    printf("════════════════════════════════════════════════════════════════════\n");

    printf("\n— Токенайзер —\n");
    RUN(test_tok_ok_with_framing);
    RUN(test_tok_error);
    RUN(test_tok_cme_error_code);
    RUN(test_tok_echo_then_urc_then_ok);
    RUN(test_tok_long_line_truncated_but_classified);
    RUN(test_tok_ok_inside_word_is_not_final);

    printf("\n— Транзакції —\n");
    RUN(test_transact_urc_before_ok);
    RUN(test_transact_error_and_cme);
    RUN(test_transact_silence_is_timeout);
    RUN(test_keep_waiting_deadline_and_silence);
    RUN(test_transact_noise_lines_skipped);
    RUN(test_await_urc_after_final);

    printf("\n— Парсери —\n");
    RUN(test_extract_quoted_dnsgip);
    RUN(test_int_after_colon);

    printf("\n— CoAP PDU —\n");
    RUN(test_coap_build_golden_layout);
    RUN(test_coap_build_golden_mid_ff);
    RUN(test_coap_build_guards);
    RUN(test_coap_parse_foreign_golden_reply);
    RUN(test_coap_reply_rejects);
    RUN(test_coap_reply_client_error_names_refusal_not_transport);

    printf("\n— Uplink-PUT —\n");
    RUN(test_uplink_happy_path);
    RUN(test_uplink_carries_the_largest_ecb_batch_raw);
    RUN(test_uplink_waits_for_a_slow_server);
    RUN(test_uplink_reads_even_without_the_data_indication);
    RUN(test_uplink_ok_without_reply_is_not_delivery);
    RUN(test_uplink_reply_must_be_ours_and_2xx);
    RUN(test_uplink_failed_open_frees_the_socket);
    RUN(test_uplink_refused_send_is_seen_at_once);
    RUN(test_uplink_silence_in_any_phase_closes_the_socket);
    RUN(test_uplink_failed_read_closes_the_socket);
    RUN(test_oversized_reply_never_reaches_the_buffer);
    RUN(test_uplink_final_ok_right_after_the_body);
    RUN(test_uplink_early_data_indication_is_kept);
    RUN(test_batch_against_casend_ceiling);
    RUN(test_full_ccm_cache_reaches_the_server);

    printf("\n— DNS · ворота LTE · PDP —\n");
    RUN(test_resolve_host_urc_before_and_after_ok);
    RUN(test_fw58_reresolve_predicate);
    RUN(test_hw31_lte_only_gate);
    RUN(test_hw31_gate_survives_lost_answers);
    RUN(test_hw31_late_answer_is_not_consent);
    RUN(test_pdp_active_needs_no_command);
    RUN(test_pdp_ok_is_not_yet_activation);
    RUN(test_pdp_active_before_ok_is_kept);
    RUN(test_pdp_refuses_only_on_the_modems_word);
    RUN(test_pdp_deactive_is_refusal);
    RUN(test_pdp_error_is_judged_by_state);

    printf("\n— [FW.60] Poll-примітиви + сира UDP-розмова —\n");
    RUN(test_fw60_coap_build_get_golden);
    RUN(test_fw60_coap_build_get_two_queries_and_guards);
    RUN(test_fw60_extract_payload_foreign_golden);
    RUN(test_fw60_extract_payload_edges);
    RUN(test_fw60_at_read_n_binary_safe);
    RUN(test_fw60_udp_fetch_happy_path);
    RUN(test_fw60_udp_fetch_failures);

    printf("\n════════════════════════════════════════════════════════════════════\n");
    printf("Passed: %d, Failed: %d\n", tests_passed, tests_failed);
    return tests_failed == 0 ? 0 : 1;
}
