// SPDX-License-Identifier: AGPL-3.0-or-later
/*
 * sym_selftest.h — On-target AES-128-ECB + AES-256-CBC Power-On Self-Test.
 *
 * [ARCH.42] Брат-близнюк ccm_selftest.h для ТРАНЗИТНИХ шляхів
 * ARCH.42: LoRa AES-128-ECB (Soldier↔Queen) та CoAP AES-256-CBC
 * (Queen↔Rails). Визначає правильність як «байти HAL == байти OpenSSL»
 * (NIST SP 800-38A вектори) — саме це потрібно бекенду.
 *
 * НАВІЩО: бекенд розшифровує OpenSSL-ом, а Солдат і Королева між собою зійшлися б і на
 * хибному порядку байтів (обидві помиляються однаково) — розходження побачив би лише
 * Rails. KAT міряє БОЙОВУ конфігурацію: ECB — амбієнтний DataType з MX_CRYP_Init
 * (SILKEN_CRYP_DATATYPE), CBC — той самий Silken_Cbc256_Run, яким Королева пакує конверт
 * CoAP. Правила порядку байтів — cryp_hal.h. FAIL на платі за зеленого host — або наше
 * звернення до CRYP не таке, як у RM0461 (мок писали ми ж), або HAL, або кремній; ⛔ DataType
 * навмання не перемикай — RUNBOOK 2.1.
 *
 * Використання: як Ccm_Run_Self_Test — у CCM_SELFTEST-збірці, результат
 * читати через SWD (0 = PASS: кремній == OpenSSL == backend).
 */
#ifndef SYM_SELFTEST_H
#define SYM_SELFTEST_H

#include <string.h>
#include "cryp_hal.h"
#include "sym_kat_vectors.h"

typedef void (*sym_selftest_report_fn)(const char *name, int pass);

/* ECB-128 KAT: encrypt → байт-збіг з NIST CT; decrypt → roundtrip.
 * Розміри HAL — у 32-бітних СЛОВАХ (16 байт = 4), як у бойових викликах. */
// cppcheck-suppress shadowVariable
static inline int Sym_Kat_Ecb128(CRYP_HandleTypeDef *hcryp) {
    uint32_t key_w[4];
    uint32_t pt_w[4], ct_w[4], rec_w[4];
    Silken_Cryp_Words(key_w, SYM_ECB128_KEY, 4u);
    memcpy(pt_w, SYM_ECB128_PT, 16);

    hcryp->Init.Algorithm = CRYP_AES_ECB;
    hcryp->Init.KeySize   = CRYP_KEYSIZE_128B;
    hcryp->Init.pKey      = key_w;
    hcryp->Init.pInitVect = NULL;
    if (HAL_CRYP_Init(hcryp) != HAL_OK) return 0;

    if (HAL_CRYP_Encrypt(hcryp, pt_w, 4, ct_w, 1000) != HAL_OK) return 0;
    if (memcmp(ct_w, SYM_ECB128_CT, 16) != 0) return 0;

    if (HAL_CRYP_Decrypt(hcryp, ct_w, 4, rec_w, 1000) != HAL_OK) return 0;
    if (memcmp(rec_w, SYM_ECB128_PT, 16) != 0) return 0;
    return 1;
}

/* CBC-256 KAT (CoAP magistral): encrypt → байт-збіг з NIST CT; roundtrip. */
// cppcheck-suppress shadowVariable
static inline int Sym_Kat_Cbc256(CRYP_HandleTypeDef *hcryp) {
    uint32_t key_w[8];
    uint32_t pt_w[4], ct_w[4], rec_w[4];
    Silken_Cryp_Words(key_w, SYM_CBC256_KEY, 8u);
    memcpy(pt_w, SYM_CBC256_PT, 16);

    if (Silken_Cbc256_Run(hcryp, key_w, 1, SYM_CBC256_IV, pt_w, ct_w, 4u) != HAL_OK) return 0;
    if (memcmp(ct_w, SYM_CBC256_CT, 16) != 0) return 0;

    if (Silken_Cbc256_Run(hcryp, key_w, 0, SYM_CBC256_IV, ct_w, rec_w, 4u) != HAL_OK) return 0;
    if (memcmp(rec_w, SYM_CBC256_PT, 16) != 0) return 0;
    return 1;
}

/* POST обох транзитних шляхів. Повертає кількість FAILED (0 = атестація OK).
 * УВАГА: лишає hcryp у CBC-конфігурації — викликач відновлює бойовий
 * контекст (Soldier: MX_CRYP_Init; Queen: Restore_ECB_Mode). */
// cppcheck-suppress shadowVariable
static inline int Sym_Run_Self_Test(CRYP_HandleTypeDef *hcryp,
                                    sym_selftest_report_fn report) {
    int failed = 0;

    int ecb_pass = Sym_Kat_Ecb128(hcryp);
    if (!ecb_pass) failed++;
    if (report) report("ECB-128 LoRa path (SP 800-38A F.1.1)", ecb_pass);

    int cbc_pass = Sym_Kat_Cbc256(hcryp);
    if (!cbc_pass) failed++;
    if (report) report("CBC-256 CoAP path (SP 800-38A F.2.5)", cbc_pass);

    return failed;
}

#endif /* SYM_SELFTEST_H */
