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
#include "../common/ccm_kat_vectors.h"
#include "../common/device_event.h"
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
    ASSERT_EQ(Queen_Ccm_Frame_Did(air), 0u); /* DID=0 → викликач дропає (Sentinel-спуф) */
    printf("  test_cleartext_did_extraction                              ✅\n");
    return 0;
}

static int test_record_layout_synthetic(void) {
    /* air[i]=i → запис мусить бути [0,1,2,3][|rssi|][4..27] байт-у-байт. */
    uint8_t air[FW2_CCM_AIR_PACKET_LEN];
    uint8_t rec[QUEEN_CCM_RECORD_LEN];
    for (unsigned i = 0; i < sizeof air; i++) air[i] = (uint8_t)i;

    Queen_Ccm_Build_Record(air, -85, rec);
    ASSERT_MEM_EQ(&rec[0], &air[0], 4);
    ASSERT_EQ(rec[4], 85);
    ASSERT_MEM_EQ(&rec[5], &air[4], FW2_CCM_AIR_PACKET_LEN - 4u);
    printf("  test_record_layout_synthetic                               ✅\n");
    return 0;
}

static int test_rssi_convention(void) {
    /* Та сама конвенція, що 21B-legacy: |RSSI| як uint8; -128 без UB. */
    uint8_t air[FW2_CCM_AIR_PACKET_LEN] = {0};
    uint8_t rec[QUEEN_CCM_RECORD_LEN];

    Queen_Ccm_Build_Record(air, 0, rec);
    ASSERT_EQ(rec[4], 0);
    Queen_Ccm_Build_Record(air, -1, rec);
    ASSERT_EQ(rec[4], 1);
    Queen_Ccm_Build_Record(air, -128, rec);
    ASSERT_EQ(rec[4], 128);
    printf("  test_rssi_convention                                       ✅\n");
    return 0;
}

static int test_record_builders_equivalent(void) {
    /* Обидва шляхи (з ефіру та з CIFO-слота) мусять дати ІДЕНТИЧНІ 31B —
     * flush пакує з кешу, а golden-контракт доведений для air-білдера. */
    uint8_t air[FW2_CCM_AIR_PACKET_LEN];
    uint8_t rec_air[QUEEN_CCM_RECORD_LEN];
    uint8_t rec_cache[QUEEN_CCM_RECORD_LEN];
    for (unsigned i = 0; i < sizeof air; i++) air[i] = (uint8_t)(0xA0u + i);

    Queen_Ccm_Build_Record(air, -101, rec_air);
    Queen_Ccm_Build_Record_From_Cache(Queen_Ccm_Frame_Did(air), &air[4], -101, rec_cache);
    ASSERT_MEM_EQ(rec_air, rec_cache, QUEEN_CCM_RECORD_LEN);
    printf("  test_record_builders_equivalent                            ✅\n");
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
    uint8_t rec[QUEEN_CCM_RECORD_LEN];

    Build_CCM_AAD(G_DID, G_GOSSIP, G_FC, aad);
    memcpy(&air[0], aad, FW2_CCM_AAD_LEN);
    memcpy(&air[FW2_CCM_AAD_LEN], G_CT, FW2_CCM_PLAINTEXT_LEN);
    memcpy(&air[FW2_CCM_AAD_LEN + FW2_CCM_PLAINTEXT_LEN], G_TAG, FW2_CCM_MIC_LEN);

    Queen_Ccm_Build_Record(air, -77, rec);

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

static int test_reflex_only_for_the_authors_own_frame(void) {
    /* Телеметрія, якою її пакує Солдат, — так; те саме, ретрансльоване сусідом (0..2), і зойк
     * PANIC (5) — ні: після них ніхто не слухає. */
    uint8_t p[16] = { 0x31, 0x41, 0x59, 0x26 };
    p[11] = Ttl_Byte_Pack(TTL_BYTE_ORIGIN, 0u);
    ASSERT_EQ(Queen_Rx_First_Hand(p), 1);
    for (uint8_t relayed = Ttl_Byte_Decrement(p[11]);; relayed = Ttl_Byte_Decrement(relayed)) {
        p[11] = relayed;
        ASSERT_EQ(Queen_Rx_First_Hand(p), 0);
        if (relayed == 0u) break;
    }
    p[11] = Ttl_Byte_Pack(5u, 0u);
    ASSERT_EQ(Queen_Rx_First_Hand(p), 0);

    /* Кадр чужого кластера після розшифрування — шум: з 256 значень байта 11 проходить одне. */
    int passed = 0;
    for (int b = 0; b < 256; b++) {
        p[11] = (uint8_t)b;
        passed += Queen_Rx_First_Hand(p);
    }
    ASSERT_EQ(passed, 1);

    /* 0x57 несе той самий TTL автора — тож відсіяти його мусить порядок у дренажі, не цей байт
     * (пін порядку — ціль queen у Makefile). */
    uint8_t evt[16];
    Device_Event_Build(evt, 0x31415926u, DEVICE_EVT_CANARY_TRIP, 0u, 1u, 3300u);
    ASSERT_EQ(Queen_Rx_First_Hand(evt), 1);
    ASSERT_EQ(Device_Event_Is(evt), 1);
    printf("  test_reflex_only_for_the_authors_own_frame                 ✅\n");
    return 0;
}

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

/* ── [FW.68] Downlink іншої Королеви того самого кластера ─────────────── */

static int test_neighbor_queen_downlink_is_not_a_tree(void) {
    uint8_t p[16];

    /* маяк — прямий і перенесений Провідником */
    memset(p, 0, sizeof p);
    p[0] = SILKEN_BEACON_MARKER; p[1] = 0x69; p[2] = 0x4C; p[3] = 0x12; p[4] = 0x34;
    p[9] = SILKEN_BEACON_AUTH_FLAG | 2u;
    p[10] = SILKEN_BEACON_MAGIC_BYTE;
    ASSERT_EQ(Queen_Rx_Is_Downlink(p), 1);
    p[9] = 1u;
    ASSERT_EQ(Queen_Rx_Is_Downlink(p), 1);

    /* чанк тіла — межі індексу й total */
    static const struct { uint16_t idx, total; uint8_t is; } body[] = {
        { 0, 1, 1 }, { 67, 68, 1 }, { OTA_REQ_BODY_CAP - 1u, OTA_REQ_BODY_CAP, 1 },
        { 68, 68, 0 }, { 0, 0, 0 }, { 0, OTA_REQ_BODY_CAP + 1u, 0 },
    };
    for (unsigned i = 0; i < sizeof body / sizeof body[0]; i++) {
        memset(p, 0xA5, sizeof p);
        p[0] = OTA_MARKER;
        p[1] = (uint8_t)(body[i].idx >> 8);   p[2] = (uint8_t)body[i].idx;
        p[3] = (uint8_t)(body[i].total >> 8); p[4] = (uint8_t)body[i].total;
        ASSERT_EQ(Queen_Rx_Is_Downlink(p), body[i].is);
    }

    /* блок печатки: рівно ті номери, які приймає й Солдат */
    for (uint16_t seg = 0; seg <= OTA_SEAL_TRAILER_CHUNKS + 1u; seg++) {
        uint8_t sig[OTA_SEAL_SIG_BYTES], segs = 0;
        uint32_t version = 0;
        memset(p, 0xA5, sizeof p);
        p[0] = OTA_SEAL_MARKER; p[1] = 0; p[2] = (uint8_t)seg; p[3] = 0; p[4] = 68;
        ASSERT_EQ(Queen_Rx_Is_Downlink(p), Ota_Seal_Parse_Chunk(p, 16, sig, &version, &segs) == 1);
    }
    printf("  test_neighbor_queen_downlink_is_not_a_tree                 ✅\n");
    return 0;
}

static int test_own_tree_with_a_marker_did_stays_a_tree(void) {
    /* DID = f(UID) маркерів не виключає, тож телеметрія такого дерева мусить лишитись деревом: з усіх
     * статусів байта 10 маяком прочитався б лише 'B' (аномалія з балами — контракт її не видає). */
    static const uint8_t marker[] = { SILKEN_BEACON_MARKER, OTA_MARKER, OTA_SEAL_MARKER };
    for (unsigned m = 0; m < sizeof marker; m++) {
        for (int status = 0; status < 256; status++) {
            const uint8_t p[16] = { marker[m], 0xAB, 0xCD, 0xEF, 0x0C, 0xE4, 21, 0, 0x1C, 0x20,
                                    (uint8_t)status, 3, 0x80, 1, 0, 0 };
            ASSERT_EQ(Queen_Rx_Is_Downlink(p), m == 0 && status == SILKEN_BEACON_MAGIC_BYTE);
        }
    }
    /* звичайне дерево — ніколи */
    const uint8_t tree[16] = { 0x31, 0, 1, 0, 0x0C, 0xE4, 21, 0, 0x1C, 0x20, SILKEN_BEACON_MAGIC_BYTE, 3, 0x80, 1, 0, 0 };
    ASSERT_EQ(Queen_Rx_Is_Downlink(tree), 0);
    /* названа стеля: DID, що сам є чинним заголовком чанка */
    const uint8_t ceiling[16] = { OTA_MARKER, 0, 0, 0, 0x0C, 0xE4, 21, 0, 0x1C, 0x20, 0x1F, 3, 0x80, 1, 0, 0 };
    ASSERT_EQ(Queen_Rx_Is_Downlink(ceiling), 1);
    printf("  test_own_tree_with_a_marker_did_stays_a_tree               ✅\n");
    return 0;
}

#define RUN(test) do { \
    if (test()) { failed++; } else { passed++; } \
} while (0)

int main(void) {
    int passed = 0, failed = 0;
    printf("════════════════════════════════════════════════════════════════════\n");
    printf("  [FW.2] Queen RX-маршрутизація + 31B CoAP-запис (wire-rev2.1)\n");
    printf("════════════════════════════════════════════════════════════════════\n");

    RUN(test_classify_sizes);
    RUN(test_cleartext_did_extraction);
    RUN(test_record_layout_synthetic);
    RUN(test_rssi_convention);
    RUN(test_record_builders_equivalent);
    RUN(test_record_golden_vs_backend_contract);
    RUN(test_reflex_only_for_the_authors_own_frame);
    RUN(test_reflex_too_late_after_a_flush);
    RUN(test_neighbor_queen_downlink_is_not_a_tree);
    RUN(test_own_tree_with_a_marker_did_stays_a_tree);

    printf("════════════════════════════════════════════════════════════════════\n");
    printf("Passed: %d   Failed: %d\n", passed, failed);
    return failed == 0 ? 0 : 1;
}
