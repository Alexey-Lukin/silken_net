// SPDX-License-Identifier: AGPL-3.0-or-later
/*
 * ccm_selftest.h — On-target AES-128-CCM Power-On Self-Test (POST).
 *
 * [FW.2 / ARCH.42 Variant B] Industrial bench-attestation for the silicon
 * CRYP CCM engine. Runs Known-Answer Tests (KAT, see ccm_kat_vectors.h)
 * through Silken_Ccm_Run (cryp_hal.h) — the SAME pass the field frames take,
 * so a green POST speaks about the shipping path, not about a copy of it:
 *   - on STM32WLE5JC  → the real on-chip AES block (what stays unknown until the
 *                       bench: the silicon and its errata);
 *   - on host (CI)    → a mock that computes what RM0461 says the block computes
 *                       from the same Init words (hal_mock.h), so byte-order and
 *                       header-block mistakes already red here.
 *
 * FIPS-140-style usage: call Ccm_Run_Self_Test() at boot; if it returns
 * non-zero, REFUSE to enable CCM transmit (do not ship telemetry encrypted
 * by an engine that failed its KAT). A return of 0 is the attestation that
 * a radio node needs before it goes to the field (03_05 §2.1, 2026-12-28); the code does not wait for it.
 *
 * Header-only (static inline) so it compiles into both the firmware build
 * and the host harness with no extra Makefile object. Requires a HAL
 * (real or hal_mock.h) + lora_ccm.h to be included by the caller first.
 *
 * [FW.17 · 03_05 §2.5] Downlink-вектори (адресна команда Rails → Солдат) —
 * окремий прохід: AAD 7 Б і тіло 2 Б — інший кадр, ніж 14-байтне тіло
 * аплінку, тож атестація аплінку про нього нічого не каже. Крім KAT-раннера,
 * кожен вектор відкриває сама польова Dl_Ccm_Open.
 */
#ifndef CCM_SELFTEST_H
#define CCM_SELFTEST_H

#include <string.h>
#include "cryp_hal.h"
#include "ccm_kat_vectors.h"
#include "downlink_ccm_open.h"

/* Caller-provided reporter: vector name + pass flag (1 = pass, 0 = fail).
 * On target wire it to UART/SWO; on host to printf. May be NULL. */
typedef void (*ccm_selftest_report_fn)(const char *name, int pass);

/* Один вектор крізь польовий прохід Silken_Ccm_Run:
 *   (1) шифрування — ciphertext і MIC байт-збігаються з oracle;
 *   (2) розшифрування — plaintext і ОБЧИСЛЕНИЙ MIC збігаються з oracle;
 *   (3) tamper: біт у ciphertext → обчислений MIC МУСИТЬ розійтися (на WL HAL тег не
 *       звіряє, тож саме цією звіркою польовий код відкидає підробку).
 * Довжини AAD і тіла — параметри: аплінк 8/14, downlink 7/2. 1 — усе зійшлося. */
// cppcheck-suppress shadowVariable
static inline int Ccm_Kat_Run_One(CRYP_HandleTypeDef *hcryp,
                                  const uint8_t key[16], const uint8_t nonce[12],
                                  const uint8_t *aad, uint8_t aad_len,
                                  const uint8_t *pt, const uint8_t *ct, uint8_t pt_len,
                                  const uint8_t tag[FW2_CCM_MIC_LEN]) {
    uint32_t key_w[4];
    uint8_t  out[FW2_CCM_PLAINTEXT_LEN];
    uint8_t  bad[FW2_CCM_PLAINTEXT_LEN];
    uint8_t  mic[FW2_CCM_MIC_LEN];
    if (pt_len == 0u || pt_len > FW2_CCM_PLAINTEXT_LEN) return 0;
    Silken_Cryp_Words(key_w, key, 4u);

    if (Silken_Ccm_Run(hcryp, key_w, 1, nonce, aad, aad_len, pt, out, pt_len, mic) != HAL_OK) return 0;
    if (memcmp(out, ct, pt_len) != 0) return 0;
    if (memcmp(mic, tag, FW2_CCM_MIC_LEN) != 0) return 0;

    if (Silken_Ccm_Run(hcryp, key_w, 0, nonce, aad, aad_len, ct, out, pt_len, mic) != HAL_OK) return 0;
    if (memcmp(out, pt, pt_len) != 0) return 0;
    if (!Fw2_Ccm_Tag_Equal(mic, tag)) return 0;

    memcpy(bad, ct, pt_len);
    bad[0] ^= 0x01u;
    if (Silken_Ccm_Run(hcryp, key_w, 0, nonce, aad, aad_len, bad, out, pt_len, mic) != HAL_OK) return 0;
    return !Fw2_Ccm_Tag_Equal(mic, tag);
}

/* POST: golden vector + all extras. Returns count of FAILED vectors
 * (0 = attestation OK → one of the conditions for a radio node to go to the field).
 * `hcryp` injected (see Ccm_Kat_Run_One) — mirrors the HAL global name. */
// cppcheck-suppress shadowVariable
static inline int Ccm_Run_Self_Test(CRYP_HandleTypeDef *hcryp,
                                    ccm_selftest_report_fn report) {
    int failed = 0;

    /* Golden — nonce/AAD built from DID/gossip/FC exactly like field TX. */
    uint8_t g_nonce[FW2_CCM_NONCE_LEN];
    uint8_t g_aad[FW2_CCM_AAD_LEN];
    Build_CCM_Nonce(G_DID, G_FC, g_nonce);
    Build_CCM_AAD(G_DID, G_GOSSIP, G_FC, g_aad);
    int g_pass = Ccm_Kat_Run_One(hcryp, G_ZERO_KEY, g_nonce, g_aad, FW2_CCM_AAD_LEN,
                                 G_PT, G_CT, FW2_CCM_PLAINTEXT_LEN, G_TAG);
    if (!g_pass) failed++;
    if (report) report("golden: zero-key DID=01020304 FC=5", g_pass);

    for (unsigned i = 0; i < CCM_KAT_EXTRA_COUNT; i++) {
        const CcmKatVector *v = &CCM_KAT_EXTRA[i];
        int pass = Ccm_Kat_Run_One(hcryp, v->key, v->nonce, v->aad, FW2_CCM_AAD_LEN,
                                   v->pt, v->ct, FW2_CCM_PLAINTEXT_LEN, v->tag);
        if (!pass) failed++;
        if (report) report(v->name, pass);
    }

    /* [FW.17 · 03_05 §2.5] Downlink: KAT-раннер на кадрі команди, далі сама
     * польова Dl_Ccm_Open — з last_dlfc = dlfc−1 кадр мусить відкритись і
     * віддати тіло oracle. Нонс будується польовим білдером, не береться з
     * таблиці: атестація має говорити про той самий кадр, що летить у полі. */
    for (unsigned i = 0; i < CCM_KAT_DOWNLINK_COUNT; i++) {
        const CcmDownlinkKatVector *v = &CCM_KAT_DOWNLINK[i];
        const uint8_t body_len = Dl_Ccm_Body_Len(v->frame[0]);
        uint8_t nonce[FW2_CCM_NONCE_LEN];
        Build_DL_CCM_Nonce(v->did, v->dlfc, nonce);
        int pass = body_len != 0u &&
                   Ccm_Kat_Run_One(hcryp, v->key, nonce, v->frame, DL_CCM_AAD_LEN,
                                   v->body, &v->frame[DL_CCM_AAD_LEN], body_len,
                                   &v->frame[DL_CCM_AAD_LEN + body_len]);
        if (pass) {
            uint32_t key_w[4];
            uint8_t  body[DL_CCM_BODY_MAX];
            uint32_t dlfc = 0;
            Silken_Cryp_Words(key_w, v->key, 4u);
            pass = Dl_Ccm_Open(hcryp, key_w, v->frame, Dl_Ccm_Frame_Len(v->frame[0]),
                               v->did, v->dlfc - 1u, body, &dlfc) == DL_CCM_OK &&
                   dlfc == v->dlfc && memcmp(body, v->body, body_len) == 0;
        }
        if (!pass) failed++;
        if (report) report(v->name, pass);
    }
    return failed;
}

#endif /* CCM_SELFTEST_H */
