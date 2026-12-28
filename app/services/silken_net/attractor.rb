# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

module SilkenNet
  # Бали кадру — серверна половина формули `m(delta_t)` [E.63]; дім формули — `03_04 §4.3`, пристроєва —
  # `firmware/bio_contracts/metabolic_core.rb`. Імʼя історичне: ядро Лоренца знято зрізом ECB (00_07 FW.2).
  #
  # Кадр везе EMA `delta_t` — рівно те число, яке зʼїв контракт пристрою («wire = вхід GP»), — тож перерахунок точний і
  # без стану. Він і ВИРІШУЄ бали, а заява пристрою — лише тест відповідності (`TelemetryUnpackerService#ccm_growth_points`).
  class Attractor
    GP_HOMEO_MIN = 5
    GP_HOMEO_MAX = 31

    # [ARCH.102 / SILENCE-1] ВИХІДНА половина сентинела «метаболізм не виміряно».
    # `DELTA_T_UNKNOWN_S` нижче називає ВХІД; на дроті та сама відмова виглядає як
    # пара `status = 0, GP = 0`, і саме вона є оголошеним РЕГІСТРОМ «я тут, але
    # нічого не міряв» (00_05 §7 — регістр оголошують синтаксисом, не приміткою).
    #
    # 🔴 Чому окремою константою, а не літералом у гарді: доти виходу цієї пари не
    # мав імені ЖОДЕН бік, і `check_metabolic_divergence!` читав її як порушення
    # смуги — тобто оголошував чесну відмову ШАХРАЙСТВОМ (виміряно 2026-09-06:
    # `TELEMETRY_FRAUD_DETECTED_TOTAL` інкрементувався на кадрі `status_byte = 0`).
    # Ціна не гіпотетична, але й не вічна: fraud-інкремент на кожному кадрі гомеостазу до
    # прогріву EMA. Незатактований календар (FW.49) каналу вічно-червоним не робить: застигла
    # мітка дає `delta_t` = 0, тобто сентинел, щостарту, але без такту RTC немає й WUT — кожен
    # старт є скидом, і з нульовими лічильниками grace замість телеметрії йде hello 0x56. Емісії пара не дає за побудовою
    # (`emission_eligible_growth_points` множить нуль), тож приймання її гарду
    # money-path не відкриває.
    GP_UNMEASURED = 0

    # [E.63 (г)] Byte-identical mirror of firmware Metabolic.homeostasis_gp (metabolic_core.rb;
    # parity with the REAL CCM contract — attractor_spec, FW.66 S4) →
    # growth_points quantization (firmware/bio_contracts/metabolic_core.rb — the One-Home
    # of the formula and the frozen placeholder thresholds [transitional], 03_04 §4.3; edit THERE first).
    DELTA_T_FAST_S = 600
    DELTA_T_SLOW_S = 7200

    # [ARCH.102] «Метаболізм не виміряно» — сентинел, не число (дім значення й
    # підстави — `firmware/bio_contracts/metabolic_core.rb`). Пристрій віддає його, коли guard'и wall-time
    # спрацювали або EMA ще не прогрілась; тоді при `status = 0` на дроті стоїть
    # `growth_points = 0`. Дзеркало мусить давати ТЕ САМЕ, інакше DCI-звірка
    # оголосила б розходженням якраз чесну відмову.
    DELTA_T_UNKNOWN_S = 0

    def self.expected_homeostasis_gp(ema_delta_t_s)
      return GP_UNMEASURED if ema_delta_t_s == DELTA_T_UNKNOWN_S

      m  = (DELTA_T_SLOW_S - ema_delta_t_s).to_f / (DELTA_T_SLOW_S - DELTA_T_FAST_S)
      m  = m.clamp(0.0, 1.0)
      gp = (GP_HOMEO_MIN + (m * (GP_HOMEO_MAX - GP_HOMEO_MIN))).round
      gp.clamp(GP_HOMEO_MIN, GP_HOMEO_MAX)
    end
  end
end
