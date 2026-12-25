// SPDX-License-Identifier: AGPL-3.0-or-later
/*
 * test_sym_selftest.c — Host verification of the on-target ECB/CBC self-test.
 *
 * [ARCH.42] Builds `firmware/common/sym_selftest.h` against a mock that computes what
 * RM0461 says the AES block computes from the same Init words (hal_mock.h) and asserts the
 * NIST SP 800-38A KATs pass. ECB ставить та сама Silken_Ecb128_Init, що в MX_CRYP_Init обох
 * прошивок і в Restore_ECB_Mode Королеви (їхні тіла тримають піни цілей soldier і queen).
 * A bench PASS = «кремній == OpenSSL == backend» для ECB LoRa та CBC CoAP; a bench FAIL after a
 * green host run — our call, the HAL or the silicon (RUNBOOK 2.1): the mock is our reading of RM0461.
 *
 * Build & run:  make -C firmware/test sym_selftest
 */
#define HAL_MOCK_SYM_ENABLED
#define HAL_MOCK_CCM_ENABLED   /* cryp_hal.h несе й CCM-прохід */

#include "hal_mock.h"
#include "../common/sym_selftest.h"
#include <stdio.h>

static CRYP_HandleTypeDef hcryp;
static int g_any_fail = 0;

static void report(const char *name, int pass) {
    printf("  %-44s %s\n", name, pass ? "\xE2\x9C\x85" : "FAIL");
    if (!pass) g_any_fail = 1;
}

int main(void) {
    printf("════════════════════════════════════════════════════════════════════\n");
    printf("  [ARCH.42] ECB/CBC on-target self-test — host (AES за RM0461)\n");
    printf("════════════════════════════════════════════════════════════════════\n");

    int failed = Sym_Run_Self_Test(&hcryp, report);

    /* Базова лінія ECB не вірить тому, що лишив чужий прохід: блок стоїть у CBC-256 після самотесту,
     * тип даних — чужий, а IV ще вказує на чийсь стек. */
    uint32_t stale_iv[4] = {1, 2, 3, 4};
    hcryp.Init.DataType  = CRYP_DATATYPE_32B;
    hcryp.Init.pInitVect = stale_iv;
    report("baseline: ECB-128 back from CBC-256, no stale IV",
           Sym_Kat_Ecb128(&hcryp) && hcryp.Init.pInitVect == NULL);

    /* CBC-прохід не вірить чужій конфігурації, не лишає вказівника на свій стек і не віддає
     * HAL_OK зі слідом тайм-ауту в ErrorCode (саме так HAL мовчить про мертвий блок). */
    uint32_t key_w[8], pt_w[4], ct_w[4];
    Silken_Cryp_Words(key_w, SYM_CBC256_KEY, 8u);
    memcpy(pt_w, SYM_CBC256_PT, 16);
    hcryp.Init.DataType = CRYP_DATATYPE_32B;
    report("hygiene: own DataType, no dangling IV",
           Silken_Cbc256_Run(&hcryp, key_w, 1, SYM_CBC256_IV, pt_w, ct_w, 4u) == HAL_OK &&
           memcmp(ct_w, SYM_CBC256_CT, 16) == 0 && hcryp.Init.pInitVect == NULL);
    hcryp.ErrorCode = 0x10u;
    report("verdict: ErrorCode after HAL_OK is an error", Silken_Cryp_Verdict(&hcryp, HAL_OK) == HAL_ERROR);

    printf("════════════════════════════════════════════════════════════════════\n");
    printf("SYM KAT vectors failed: %d\n", failed);
    /* Non-zero on host = a vector, logic or byte-order bug of ours — not silicon. */
    return (failed == 0 && !g_any_fail) ? 0 : 1;
}
