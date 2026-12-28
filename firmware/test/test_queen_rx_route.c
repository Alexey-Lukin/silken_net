// SPDX-License-Identifier: AGPL-3.0-or-later
/*
 * test_queen_rx_route.c — [FW.2 · FW.68] Маршрутизація RX Королеви, межі рефлексу + 31B-запис.
 *
 * Build & run: make -C firmware/test rx_route
 *
 * Pure-байтовий контракт (без OpenSSL): класифікація за розміром,
 * cleartext-DID демукс, 31B-запис проти ЖИВОГО golden-вектора
 * (ccm_kat_vectors.h — ті самі байти, що ганяє Rails-спека
 * Cryptography::LoraCcm) — тобто звірка саме тих октетів, які
 * process_ccm_chunk розпакує на бекенді.
 */

#include "../queen/rx_route.h"
#include "../queen/lora_rx_ring.h"
#include "../queen/cifo_cache.h"
#include "../common/ccm_kat_vectors.h"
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

static int test_classify_sizes(void) {
    /* Єдині два легальні розміри ефіру; все інше — шум. Сусіди air-довжини
     * (±1) — похідні, щоб тест переживав wire-ревізії. */
    ASSERT_EQ(Queen_Rx_Classify(16), QUEEN_RX_CONTROL_16B);
    ASSERT_EQ(Queen_Rx_Classify(FW2_CCM_AIR_PACKET_LEN), QUEEN_RX_CCM_AIR);
    ASSERT_EQ(Queen_Rx_Classify(0), QUEEN_RX_DROP);
    ASSERT_EQ(Queen_Rx_Classify(1), QUEEN_RX_DROP);
    ASSERT_EQ(Queen_Rx_Classify(15), QUEEN_RX_DROP);
    ASSERT_EQ(Queen_Rx_Classify(17), QUEEN_RX_DROP);
    ASSERT_EQ(Queen_Rx_Classify(FW2_CCM_AIR_PACKET_LEN - 1), QUEEN_RX_DROP);
    ASSERT_EQ(Queen_Rx_Classify(FW2_CCM_AIR_PACKET_LEN + 1), QUEEN_RX_DROP);
    ASSERT_EQ(Queen_Rx_Classify(255), QUEEN_RX_DROP);
    printf("  test_classify_sizes                                        ✅\n");
    return 0;
}

static int test_cleartext_did_extraction(void) {
    uint8_t air[FW2_CCM_AIR_PACKET_LEN] = {0};
    air[0] = 0x53; air[1] = 0x4E; air[2] = 0x45; air[3] = 0x54; /* "SNET" */
    ASSERT_EQ(Queen_Ccm_Frame_Did(air), 0x534E4554u);

    memset(air, 0, sizeof air);
    ASSERT_EQ(Queen_Ccm_Frame_Did(air), 0u); /* DID=0 → викликач дропає (спуф) */
    printf("  test_cleartext_did_extraction                              ✅\n");
    return 0;
}

/* Запис шляхом прошивки: ефір → слот кеша (DID окремо, хвіст як є) → батч. Повертає довжину. */
static uint16_t record_from_air(const uint8_t air[FW2_CCM_AIR_PACKET_LEN], int8_t rssi,
                                uint8_t rec[EDGE_RECORD_LEN]) {
    EdgeCache cache[CACHE_MAX_ENTRIES];
    uint8_t count = 0, packed;
    memset(cache, 0, sizeof cache);
    (void)Cifo_Upsert(cache, &count, Queen_Ccm_Frame_Did(air), &air[4], rssi, 0, NULL);
    return Cifo_Pack_Batch(cache, rec, &packed);
}

static int test_record_layout_synthetic(void) {
    /* air[i]=i → запис мусить бути [0,1,2,3][|rssi|][4..27] байт-у-байт. */
    uint8_t air[FW2_CCM_AIR_PACKET_LEN];
    uint8_t rec[EDGE_RECORD_LEN];
    for (unsigned i = 0; i < sizeof air; i++) air[i] = (uint8_t)i;

    ASSERT_EQ(record_from_air(air, -85, rec), EDGE_RECORD_LEN);
    ASSERT_MEM_EQ(&rec[0], &air[0], 4);
    ASSERT_EQ(rec[4], 85);
    ASSERT_MEM_EQ(&rec[5], &air[4], FW2_CCM_AIR_PACKET_LEN - 4u);
    printf("  test_record_layout_synthetic                               ✅\n");
    return 0;
}

static int test_rssi_convention(void) {
    /* |RSSI| як uint8; -128 без UB. */
    uint8_t air[FW2_CCM_AIR_PACKET_LEN] = {0};
    uint8_t rec[EDGE_RECORD_LEN];

    (void)record_from_air(air, 0, rec);
    ASSERT_EQ(rec[4], 0);
    (void)record_from_air(air, -1, rec);
    ASSERT_EQ(rec[4], 1);
    (void)record_from_air(air, -128, rec);
    ASSERT_EQ(rec[4], 128);
    printf("  test_rssi_convention                                       ✅\n");
    return 0;
}

static int test_record_golden_vs_backend_contract(void) {
    /* e2e-зерно: air-кадр з golden-вектора → запис (air+1) мусить лягти РІВНО
     * у розкладку, яку читає process_ccm_chunk (telemetry_unpacker):
     *   chunk[0..3]=DID, [4]=|RSSI|, [5]=gossip, [6..8]=FC24,
     *   [9..9+PT-1]=ciphertext, [9+PT..кінець]=MIC (rev2.1: [9..22] + [23..30]).
     * G_* — ті самі байти, що у spec/services/cryptography/lora_ccm_spec.rb. */
    uint8_t aad[FW2_CCM_AAD_LEN];
    uint8_t air[FW2_CCM_AIR_PACKET_LEN];
    uint8_t rec[EDGE_RECORD_LEN];

    Build_CCM_AAD(G_DID, G_GOSSIP, G_FC, aad);
    memcpy(&air[0], aad, FW2_CCM_AAD_LEN);
    memcpy(&air[FW2_CCM_AAD_LEN], G_CT, FW2_CCM_PLAINTEXT_LEN);
    memcpy(&air[FW2_CCM_AAD_LEN + FW2_CCM_PLAINTEXT_LEN], G_TAG, FW2_CCM_MIC_LEN);

    (void)record_from_air(air, -77, rec);

    ASSERT_EQ(((uint32_t)rec[0] << 24) | ((uint32_t)rec[1] << 16) |
              ((uint32_t)rec[2] << 8)  | (uint32_t)rec[3], G_DID);
    ASSERT_EQ(rec[4], 77);
    ASSERT_EQ(rec[5], G_GOSSIP);
    ASSERT_EQ(((uint32_t)rec[6] << 16) | ((uint32_t)rec[7] << 8) | (uint32_t)rec[8], G_FC);
    ASSERT_MEM_EQ(&rec[9], G_CT, FW2_CCM_PLAINTEXT_LEN);
    ASSERT_MEM_EQ(&rec[9 + FW2_CCM_PLAINTEXT_LEN], G_TAG, FW2_CCM_MIC_LEN);
    printf("  test_record_golden_vs_backend_contract                     ✅\n");
    return 0;
}

/* ── [FW.68] Рефлекс: за яким кадром стріляти ─────────────────────────── */

static int test_reflex_too_late_after_a_flush(void) {
    /* П'ятеро озвались, поки Королева була у флаші; останній — щойно. Відповідь дістає він один. */
    uint8_t frame[16] = { 0x31, 0x41, 0x59, 0x26 };
    const uint32_t flush_end = 30000u;
    static const uint32_t heard[] = { 1000u, 7000u, 15000u, 29699u, 29700u };
    for (unsigned i = 0; i < sizeof heard / sizeof heard[0]; i++) LoRa_Rx_Accept(frame, 16, -70, 9, heard[i]);

    uint8_t out[LORA_RX_SLOT_PAYLOAD_MAX], len;
    int8_t rssi, snr;
    uint32_t heard_ms = 0;
    int shots = 0;
    while (LoRa_Rx_Ring_Pop(out, &len, &rssi, &snr, &heard_ms)) shots += Queen_Reflex_In_Time(heard_ms, flush_end);
    ASSERT_EQ(shots, 1);
    ASSERT_EQ(heard_ms, 29700u);

    ASSERT_EQ(Queen_Reflex_In_Time(500u, 500u), 1);
    ASSERT_EQ(Queen_Reflex_In_Time(0xFFFFFF00u, 10u), 1);     /* тік переповнився між прийомом і пострілом */
    ASSERT_EQ(Queen_Reflex_In_Time(0xFFFFFF00u, 100u), 0);
    printf("  test_reflex_too_late_after_a_flush                         ✅\n");
    return 0;
}

#define RUN(test) do { \
    if (test()) { failed++; } else { passed++; } \
} while (0)

int main(void) {
    int passed = 0, failed = 0;
    printf("════════════════════════════════════════════════════════════════════\n");
    printf("  [FW.2] Queen RX-маршрутизація + 31B CoAP-запис\n");
    printf("════════════════════════════════════════════════════════════════════\n");

    RUN(test_classify_sizes);
    RUN(test_cleartext_did_extraction);
    RUN(test_record_layout_synthetic);
    RUN(test_rssi_convention);
    RUN(test_record_golden_vs_backend_contract);
    RUN(test_reflex_too_late_after_a_flush);

    printf("════════════════════════════════════════════════════════════════════\n");
    printf("Passed: %d   Failed: %d\n", passed, failed);
    return failed == 0 ? 0 : 1;
}
