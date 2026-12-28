// SPDX-License-Identifier: AGPL-3.0-or-later
/*
 * test_sha256.c — silken_sha256.h (чистий C, без mbedTLS і HAL) проти векторів FIPS 180-4 і
 * RFC 4231 та проти OpenSSL. На ньому стоять ратчет ключа, IV батча й MAC poll-запиту: розійдись
 * він із бекендом хоч бітом — ці тести впадуть першими.
 *
 * Build: make -C firmware/test sha256 (host-OpenSSL — libcrypto)
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <ctype.h>
#include <openssl/hmac.h>
#include <openssl/evp.h>

#include "../common/silken_sha256.h"

#define KEY_BYTES 32

/* ========================================================================
 * Test harness
 * ======================================================================== */
static int tests_passed = 0;
static int tests_failed = 0;

#define ASSERT(cond, msg) do {                                              \
    if (!(cond)) {                                                          \
        printf("  %-58s ❌  FAIL\n", msg);                                  \
        tests_failed++;                                                     \
    } else {                                                                \
        printf("  %-58s ✅\n", msg);                                        \
        tests_passed++;                                                     \
    }                                                                       \
} while (0)

/* Регістр hex-рядка байдужий. */
static int hex_eq(const uint8_t *bytes, size_t n, const char *expected_hex) {
    for (size_t i = 0; i < n; i++) {
        char buf[3];
        snprintf(buf, sizeof buf, "%02X", bytes[i]);
        if (buf[0] != (char)toupper((unsigned char)expected_hex[i*2]) ||
            buf[1] != (char)toupper((unsigned char)expected_hex[i*2+1])) {
            return 0;
        }
    }
    return 1;
}

static void test_silken_sha256_fips_kat(void) {
    uint8_t d[32];

    /* FIPS 180-4 "abc" */
    Silken_Sha256((const uint8_t *)"abc", 3, d);
    ASSERT(hex_eq(d, 32,
        "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"),
        "test_silken_sha256_abc_matches_fips");

    /* Порожнє повідомлення */
    Silken_Sha256((const uint8_t *)"", 0, d);
    ASSERT(hex_eq(d, 32,
        "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"),
        "test_silken_sha256_empty_matches_fips");

    /* Двоблокове повідомлення (56 байт — паддінг через межу блоку) */
    const char *m2 = "abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq";
    Silken_Sha256((const uint8_t *)m2, strlen(m2), d);
    ASSERT(hex_eq(d, 32,
        "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1"),
        "test_silken_sha256_two_block_matches_fips");
}

static void test_silken_sha256_streaming_equals_oneshot(void) {
    /* 200-байтовий буфер, згодований по 1/7/33 байти, == one-shot. */
    uint8_t msg[200];
    for (size_t i = 0; i < sizeof msg; i++) msg[i] = (uint8_t)(i * 31u + 7u);

    uint8_t d_once[32], d_stream[32];
    Silken_Sha256(msg, sizeof msg, d_once);

    SilkenSha256Ctx ctx;
    Silken_Sha256_Init(&ctx);
    size_t off = 0; size_t steps[] = {1, 7, 33, 64, 95};
    for (int s = 0; s < 5 && off < sizeof msg; s++) {
        size_t take = steps[s];
        if (off + take > sizeof msg) take = sizeof msg - off;
        Silken_Sha256_Update(&ctx, msg + off, take);
        off += take;
    }
    Silken_Sha256_Update(&ctx, msg + off, sizeof msg - off);
    Silken_Sha256_Final(&ctx, d_stream);

    ASSERT(memcmp(d_once, d_stream, 32) == 0,
           "test_silken_sha256_streaming_equals_oneshot");
}

static void test_silken_hmac_rfc4231_kat(void) {
    uint8_t d[32];

    /* RFC 4231 TC1: key = 0x0b × 20, data = "Hi There" */
    uint8_t k1[20]; memset(k1, 0x0b, sizeof k1);
    Silken_Hmac_Sha256(k1, sizeof k1, (const uint8_t *)"Hi There", 8, d);
    ASSERT(hex_eq(d, 32,
        "b0344c61d8db38535ca8afceaf0bf12b881dc200c9833da726e9376c2e32cff7"),
        "test_silken_hmac_rfc4231_tc1");

    /* RFC 4231 TC2: key = "Jefe" */
    Silken_Hmac_Sha256((const uint8_t *)"Jefe", 4,
        (const uint8_t *)"what do ya want for nothing?", 28, d);
    ASSERT(hex_eq(d, 32,
        "5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843"),
        "test_silken_hmac_rfc4231_tc2");

    /* RFC 4231 TC6: key = 0xaa × 131 (> block) → K' = H(K) гілка */
    uint8_t k6[131]; memset(k6, 0xaa, sizeof k6);
    const char *m6 = "Test Using Larger Than Block-Size Key - Hash Key First";
    Silken_Hmac_Sha256(k6, sizeof k6, (const uint8_t *)m6, strlen(m6), d);
    ASSERT(hex_eq(d, 32,
        "60e431591ee0b67f0d8a26aacbf5b77f8e0bc6213728c5140546040f0ee37f54"),
        "test_silken_hmac_rfc4231_tc6_long_key");
}

static void test_silken_hmac_matches_openssl_random_vectors(void) {
    /* Крос-перевірка проти OpenSSL на «живих» довжинах повідомлень. */
    uint8_t key[KEY_BYTES];
    for (int i = 0; i < KEY_BYTES; i++) key[i] = (uint8_t)(i * 13 + 1);

    int all_match = 1;
    for (size_t len = 0; len <= 130; len += 13) {
        uint8_t msg[130];
        for (size_t i = 0; i < len; i++) msg[i] = (uint8_t)(i ^ (len * 7));

        uint8_t d_silken[32], d_openssl[32];
        unsigned int dl = 32;
        Silken_Hmac_Sha256(key, KEY_BYTES, msg, len, d_silken);
        HMAC(EVP_sha256(), key, KEY_BYTES, msg, len, d_openssl, &dl);
        if (memcmp(d_silken, d_openssl, 32) != 0) all_match = 0;
    }
    ASSERT(all_match, "test_silken_hmac_matches_openssl_0_to_130_bytes");
}

/* Королева складає HMAC із двох шматків без суцільного буфера (coap_iv.h, pull_mac.h). */
static void test_silken_hmac_concat_equals_oneshot(void) {
    uint8_t key[KEY_BYTES], body[46], a[32], b[32];
    for (int i = 0; i < KEY_BYTES; i++) key[i] = (uint8_t)(i * 5 + 9);
    for (int i = 0; i < 46; i++) body[i] = (uint8_t)(i * 3 + 1);

    Silken_Hmac_Sha256_Concat(key, KEY_BYTES, body, 40, &body[40], 6, a);
    Silken_Hmac_Sha256(key, KEY_BYTES, body, 46, b);
    ASSERT(memcmp(a, b, 32) == 0, "test_silken_hmac_concat_equals_oneshot");

    Silken_Hmac_Sha256_Concat(key, KEY_BYTES, body, 40, NULL, 0, a);
    Silken_Hmac_Sha256(key, KEY_BYTES, body, 40, b);
    ASSERT(memcmp(a, b, 32) == 0, "test_silken_hmac_concat_empty_tail");
}

int main(void) {
    printf("\n🔑 SHA-256 / HMAC-SHA256 — silken_sha256.h\n");
    printf("════════════════════════════════════════════════════════════════════\n");

    test_silken_sha256_fips_kat();
    test_silken_sha256_streaming_equals_oneshot();
    test_silken_hmac_rfc4231_kat();
    test_silken_hmac_matches_openssl_random_vectors();
    test_silken_hmac_concat_equals_oneshot();

    printf("════════════════════════════════════════════════════════════════════\n");
    printf("Passed: %d   Failed: %d\n", tests_passed, tests_failed);
    return tests_failed == 0 ? 0 : 1;
}
