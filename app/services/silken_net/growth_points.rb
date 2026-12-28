# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

module SilkenNet
  # Бали кадру — серверна половина формули `m(delta_t)` [E.63]; дім формули — `03_04 §4.3`, пристроєва —
  # `firmware/bio_contracts/metabolic_core.rb`.
  #
  # Кадр везе EMA `delta_t` — рівно те число, яке зʼїв контракт пристрою («wire = вхід GP»), — тож перерахунок точний і
  # без стану. Він і ВИРІШУЄ бали, а заява пристрою — лише тест відповідності (`TelemetryUnpackerService#ccm_growth_points`).
  class GrowthPoints
    GP_HOMEO_MIN = 5
    GP_HOMEO_MAX = 31

    # [ARCH.102 / SILENCE-1] ВИХІДНА половина сентинела «метаболізм не виміряно»; ВХІД називає `DELTA_T_UNKNOWN_S`
    # нижче. На дроті ця відмова — пара `status = 0, GP = 0`, оголошений РЕГІСТР «я тут, але нічого не міряв»
    # (00_05 §7 — регістр оголошують синтаксисом, не приміткою): чесна відмова, а не порушення відповідності.
    GP_UNMEASURED = 0

    # [E.63 (г)] Byte-identical mirror of firmware Metabolic.homeostasis_gp (metabolic_core.rb;
    # parity with the REAL CCM contract — growth_points_spec, FW.66 S4) →
    # growth_points quantization (firmware/bio_contracts/metabolic_core.rb — the One-Home
    # of the formula and the frozen placeholder thresholds [transitional], 03_04 §4.3; edit THERE first).
    DELTA_T_FAST_S = 600
    DELTA_T_SLOW_S = 7200

    # [ARCH.102] «Метаболізм не виміряно» — сентинел, не число (дім значення й
    # підстави — `firmware/bio_contracts/metabolic_core.rb`). Пристрій віддає його, коли guard'и wall-time
    # спрацювали або EMA ще не прогрілась; тоді при `status = 0` на дроті стоїть
    # `growth_points = 0`. Дзеркало мусить давати ТЕ САМЕ, інакше тест відповідності
    # оголосив би розходженням якраз чесну відмову.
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
