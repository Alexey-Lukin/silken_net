// SPDX-License-Identifier: AGPL-3.0-or-later
/*
 * test_bytecode_vm.c — [FW.46 · FW.66 S4] Run the committed mruby bytecode in a MINIMAL VM.
 *
 * Loads firmware/common/ccm_bytecode.h via mrb_load_irep — the real on-device path (NOT the .rb
 * source) — into an mruby built with the firmware's minimal gembox (core + mruby-compar-ext) and
 * calls `ccm_state(pt)` over the 14 plaintext bytes the REAL Pack_CCM_Sensor_Payload (lora_ccm.h)
 * lays out. Proves that the bytecode loads and executes, that the minimal gembox resolves every
 * method the contract uses, and that the status byte is [0 | gp] on the Δt boundaries.
 *
 * Build/run: tools/firmware/run_bytecode_vm.sh
 */
#include <stdio.h>

#include <mruby.h>
#include <mruby/irep.h>
#include <mruby/string.h>

#include "ccm_bytecode.h"      /* -I firmware/common */
#include "lora_ccm.h"          /* Pack_CCM_Sensor_Payload — той самий складальник, що в main.c */

/* Контракт на межах Δt. Очікування — числа серверної формули
 * (`SilkenNet::GrowthPoints.expected_homeostasis_gp`; її паритет із контрактом на всьому
 * діапазоні судить spec/services/silken_net/growth_points_spec.rb), статус — 0. */
int main(void)
{
    static const struct { uint16_t ema; long gp; } cases[] = {
        { 0, 0 }, { 599, 31 }, { 600, 31 }, { 601, 31 }, { 3600, 19 },
        { 7199, 5 }, { 7200, 5 }, { 7201, 5 }, { 0xFFFF, 5 },
        { 2250, 25 }, { 5550, 12 },   /* єдині точні півцілі: 24.5 → 25 · 11.5 → 12 */
    };
    mrb_state *mrb = mrb_open();
    if (!mrb) { fprintf(stderr, "❌ mrb_open failed\n"); return 2; }
    mrb_load_irep(mrb, ccm_bytecode);
    if (mrb->exc) { fprintf(stderr, "❌ mrb_load_irep(ccm_bytecode) raised\n"); return 3; }

    for (size_t i = 0; i < sizeof cases / sizeof cases[0]; i++) {
        uint8_t pt[FW2_CCM_PLAINTEXT_LEN];
        Pack_CCM_Sensor_Payload(3300, 25, 0x2A, 600, 0u, 0x31, 0u,
                                Pack_FW2_Diag(0u, 0u, 0u, 0u), 0u, cases[i].ema, pt);
        mrb_value arg = mrb_str_new(mrb, (const char *)pt, sizeof pt);
        mrb_value r = mrb_funcall_argv(mrb, mrb_top_self(mrb), mrb_intern_lit(mrb, "ccm_state"), 1, &arg);
        if (mrb->exc || !mrb_integer_p(r) || mrb_integer(r) != cases[i].gp) {
            fprintf(stderr, "❌ ccm_state(ema=%u) → %ld, expected status 0 | gp %ld\n", cases[i].ema,
                    (long)(mrb->exc || !mrb_integer_p(r) ? -1 : mrb_integer(r)), cases[i].gp);
            return 4;
        }
    }
    mrb_close(mrb);

    printf("✅ [FW.66 S4] minimal VM ran ccm_bytecode: ccm_state over the Δt boundaries\n");
    return 0;
}
