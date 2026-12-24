// SPDX-License-Identifier: AGPL-3.0-or-later
/*
 * downlink_ccm_open.h — HAL-половина downlink_ccm.h: відкрити адресний
 * командний кадр Rails → Солдат (docs/03_05 §2.5).
 *
 * Той самий прохід, що й аплінк, — Silken_Ccm_Run (cryp_hal.h), а звірка тегу — тут,
 * константним часом (WL-HAL тег сам не звіряє). Відмінності від аплінку лише дві: AAD
 * 7 Б, а не 8 (блок B1 не кратний слову — його атестує downlink-вектор самотесту,
 * ccm_selftest.h), і байт напрямку в нонсі.
 *
 * Header-only, `hcryp` інжектується (host — мок hal_mock.h, кремній —
 * глобальний &hcryp), як у ccm_selftest.h. Викликач включає HAL (або мок)
 * ДО цього файлу.
 *
 * ⚠️ Після неї CRYP лишається в CCM із ключем викликача: базову лінію ECB він відновлює
 * одразу після виклику — на Солдаті це MX_CRYP_Init() (firmware-скіл, гоча 1).
 */
#ifndef SILKEN_DOWNLINK_CCM_OPEN_H
#define SILKEN_DOWNLINK_CCM_OPEN_H

#include <string.h>

#include "cryp_hal.h"
#include "downlink_ccm.h"

typedef enum {
    DL_CCM_OK = 0,
    DL_CCM_MALFORMED,       /* не командний опкод або не його довжина */
    DL_CCM_NOT_MINE,        /* DID чужий — відкинуто до криптографії */
    DL_CCM_DLFC_EXHAUSTED,  /* реконструкція переповнилась (див. шапку downlink_ccm.h) */
    DL_CCM_HAL_ERROR,
    DL_CCM_BAD_MIC,         /* підробка, чужий ключ або повтор (інший нонс) */
} DlCcmResult;

/* Відкрити кадр. key_w — сесійний ключ вузла (KEYL / K_v), last_dlfc —
 * останній прийнятий DLFC. DL_CCM_OK → body_out несе Dl_Ccm_Body_Len(frame[0])
 * байт відкритого тіла, *dlfc_out — реконструйований DLFC (його й писати в
 * журнал ПЕРЕД застосуванням). Будь-яка інша відповідь — стан незмінний. */
// cppcheck-suppress shadowVariable
static inline DlCcmResult Dl_Ccm_Open(CRYP_HandleTypeDef *hcryp, uint32_t key_w[4],
                                      const uint8_t *frame, uint16_t frame_len,
                                      uint32_t self_did, uint32_t last_dlfc,
                                      uint8_t body_out[DL_CCM_BODY_MAX],
                                      uint32_t *dlfc_out)
{
    if (!Dl_Ccm_Frame_Well_Formed(frame, frame_len)) return DL_CCM_MALFORMED;
    if (Dl_Ccm_Frame_Did(frame) != self_did)         return DL_CCM_NOT_MINE;

    uint32_t dlfc = Dl_Ccm_Reconstruct_Dlfc(last_dlfc, Dl_Ccm_Frame_Dlfc_Lsb(frame));
    if (dlfc == 0u) return DL_CCM_DLFC_EXHAUSTED;

    const uint8_t body_len = Dl_Ccm_Body_Len(frame[0]);

    uint8_t nonce[FW2_CCM_NONCE_LEN];
    uint8_t body[DL_CCM_BODY_MAX];
    uint8_t mic[FW2_CCM_MIC_LEN];
    Build_DL_CCM_Nonce(Dl_Ccm_Frame_Did(frame), dlfc, nonce);
    if (Silken_Ccm_Run(hcryp, key_w, 0, nonce, frame, DL_CCM_AAD_LEN,
                       &frame[DL_CCM_AAD_LEN], body, body_len, mic) != HAL_OK) return DL_CCM_HAL_ERROR;
    if (!Fw2_Ccm_Tag_Equal(mic, &frame[DL_CCM_AAD_LEN + body_len])) return DL_CCM_BAD_MIC;

    memcpy(body_out, body, body_len);
    *dlfc_out = dlfc;
    return DL_CCM_OK;
}

#endif /* SILKEN_DOWNLINK_CCM_OPEN_H */
