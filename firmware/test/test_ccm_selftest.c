// SPDX-License-Identifier: AGPL-3.0-or-later
/*
 * test_ccm_selftest.c — Host verification of the on-target CCM self-test.
 *
 * [FW.2 / ARCH.42 Variant B] Builds `firmware/common/ccm_selftest.h` against a mock that
 * computes what RM0461 says the AES block computes from the same Init words (hal_mock.h),
 * and asserts every KAT passes. A FAIL here is ours — a vector, the logic, or how our bytes
 * reach the registers (cryp_hal.h). A bench FAIL after a green host run is still not «the
 * silicon»: the mock is our reading of RM0461 (RUNBOOK 2.1 says where to look first).
 *
 * Build & run:  make -C firmware/test selftest
 */
#define HAL_MOCK_CCM_ENABLED

#include "hal_mock.h"
#include "../common/lora_ccm.h"
#include "../common/ccm_selftest.h"
#include <stdio.h>

static CRYP_HandleTypeDef hcryp;
static int g_any_fail = 0;

static void report(const char *name, int pass) {
    printf("  %-44s %s\n", name, pass ? "\xE2\x9C\x85" : "FAIL");
    if (!pass) g_any_fail = 1;
}

int main(void) {
    printf("════════════════════════════════════════════════════════════════════\n");
    printf("  [FW.2] CCM on-target self-test — host (AES за RM0461)\n");
    printf("════════════════════════════════════════════════════════════════════\n");

    int failed = Ccm_Run_Self_Test(&hcryp, report);

    /* Гігієна: сусідній sym-KAT мусить міряти бойову конфігурацію, а не лишки
     * CCM (width-unit'и BYTE, висячі B0/Header). */
    int hygiene = hcryp.Init.DataWidthUnit == CRYP_DATAWIDTHUNIT_WORD &&
                  hcryp.Init.HeaderWidthUnit == CRYP_HEADERWIDTHUNIT_WORD &&
                  hcryp.Init.B0 == NULL && hcryp.Init.Header == NULL;
    report("hygiene: WORD width-units, no dangling B0/Header", hygiene);

    printf("════════════════════════════════════════════════════════════════════\n");
    printf("KAT vectors failed: %d\n", failed);
    return (failed == 0 && !g_any_fail) ? 0 : 1;
}
