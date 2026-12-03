# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

module SilkenNet
  # =========================================================================
  # 1. МАТЕМАТИЧНЕ ЯДРО (Теорія Хаосу)
  # =========================================================================
  # [SEC.11] After the Lorenz Seed Provenance hard cutover, the
  # attractor has NO concept of `chaos_seed` or DID-derived initial
  # coordinates. The C-side supplies (x₀, y₀, z₀) directly — either:
  #   * (x, y, z) restored from RTC DR16-DR18 (warm STOP2 continuation,
  #     FW.6), or
  #   * (x₀, y₀, z₀) derived on-device from per-device K_seed via
  #     pure-C silken_sha256.h HKDF-SHA256 → HMAC-SHA256 → signed-unit-float unpack
  #     (SEC.11 cold start after VBAT loss).
  # Both branches yield byte-identical (x, y, z) on backend (Ruby) and
  # firmware (mruby) for the same inputs — that is what makes Dual
  # Computation Integrity numerically comparable on top of the
  # categorical bio_status check.
  # =========================================================================
  class Attractor
    BASE_SIGMA = 10.0
    BASE_RHO   = 28.0
    BASE_BETA  = 8.0 / 3.0  # 2.6666666666666665 — bit-identical to backend

    DT = 0.01
    ITERATIONS = 250

    # Межі стабільності (Chaos Clamps) — ідентичні серверу
    # (app/services/silken_net/attractor.rb). Без clamp при екстремальних
    # показниках температури/акустики система вилітає в нескінченність.
    SIGMA_MIN = 5.0
    SIGMA_MAX = 30.0
    RHO_MIN   = 10.0
    RHO_MAX   = 50.0

    # [E.63] β БІЛЬШЕ НЕ збурюється метаболізмом. Раніше [FW.5] мапив
    # delta_t/vcap на β, але β НЕ рухає z-нерухому точку Лоренца
    # (z_eq = ρ−1 залежить від ρ, не від β) → delta_t-сигнал виходив
    # економічно нульовий, а vcap — інвертований (здорове дерево → менше
    # балів). `delta_t` тепер задає growth_points НАПРЯМУ та МОНОТОННО
    # (Metabolic.homeostasis_gp, metabolic_core.rb); Лоренц лишається чистим хаос-детектором
    # стану. Емпіричний присуд + докази — 00_07 E.63 / 03_04.
    # BASELINE_DELTA_T_S / NOMINAL_VCAP_MV лишаються лише як default-аргументи
    # сигнатур; на Z вони більше не впливають. C-міст передає 9 аргументів (FW.8):
    # ⛔ OTA-контракт із меншою арністю впав би ArgumentError → VM_ERROR ×3 → SEC.20
    # erase, бо C-прошивку OTA не оновлює — арність ≥ 9 є ABI-підлогою (03_04 §6).
    BASELINE_DELTA_T_S = 60
    NOMINAL_VCAP_MV    = 3300

    # [ARCH.102] «Метаболізм не виміряно» — дім сентинела й підстава — metabolic_core.rb
    # (спільний для обох контрактів, FW.66 S4); тут аліас для наявних посилань.
    DELTA_T_UNKNOWN_S  = Metabolic::DELTA_T_UNKNOWN_S

    # Sole entry-point: takes initial (x, y, z) directly. Returns
    # [z, x_final, y_final, z_final] for RTC persistence. [E.63] Чистий
    # хаос — без delta_t/vcap (метаболізм перенесено у growth_points).
    def self.calculate_z_axis(x_prev, y_prev, z_prev, temp, acoustic)
      x, y, z = iterate(x_prev, y_prev, z_prev, temp, acoustic)
      [ z, x, y, z ]
    end

    # Спільне ядро ітерацій Лоренца. β = BASE_BETA (фіксований).
    def self.iterate(x, y, z, temp, acoustic)
      local_sigma = BASE_SIGMA + (acoustic * 0.1)
      local_rho   = BASE_RHO + (temp * 0.2)

      # [FIX: Attractor Sync] Clamp — запобігаємо вибуху при екстремальних вхідних
      local_sigma = SIGMA_MIN if local_sigma < SIGMA_MIN
      local_sigma = SIGMA_MAX if local_sigma > SIGMA_MAX
      local_rho = RHO_MIN if local_rho < RHO_MIN
      local_rho = RHO_MAX if local_rho > RHO_MAX

      ITERATIONS.times do
        dx = local_sigma * (y - x)
        dy = x * (local_rho - z) - y
        dz = (x * y) - (BASE_BETA * z)

        x += dx * DT
        y += dy * DT
        z += dz * DT
      end

      [ x, y, z ]
    end
  end

  # =========================================================================
  # 2. ЛОГІКА ПРИЙНЯТТЯ РІШЕНЬ ТА ТОКЕНОМІКА (Біо-Контракт)
  # =========================================================================
  class BioContract
    CRITICAL_Z_MIN = 2.0   # Нижче → stress (у ранній моделі — «втрата тургору / посуха»; стану дерева Z не свідчить, E.64)
    CRITICAL_Z_MAX = 45.0  # База ρ-відносної стелі anomaly (у ранній моделі — «аномальний стрес / втручання»)
    # +2 від рівноваги z = ρ−1 (у ранній моделі — «здоровий центр атрактора»; фізіологічного
    # змісту не несе). Читачів на пристрої й у бекенді не має (on-chain — ключ-резерв,
    # 03_04 §4.1). [E.63] БІЛЬШЕ не входить у формулу growth_points (та була
    # хаотичним шумом, не сигналом).
    OPTIMAL_Z_TARGET = 29.0

    # [E.63] Метаболічна винагорода (проміжок між пробудженнями → growth_points) — дім
    # формули й порогів — metabolic_core.rb (`SilkenNet::Metabolic`, спільний для обох
    # контрактів, FW.66 S4). Лоренц тут лише гейтить статус (стрес / аномалія / гомеостаз).

    # Sole evaluation entry-point. Returns [payload_byte, x, y, z] —
    # C-side persists the trajectory tail back to RTC DR16-DR18.
    # [FW.8] z_min/z_max — смуга, ЧИННА на пристрої: C-міст передає глобалки,
    # які міняє лише парсер 0x9A і boot-restore з Flash-KV — обидва під
    # FW8_PARSER_ENABLED, тож у бойовій збірці тут завжди дефолти нижче.
    def self.evaluate_and_pack(x_prev, y_prev, z_prev, temp, acoustic, delta_t_s = Attractor::BASELINE_DELTA_T_S, vcap_mv = Attractor::NOMINAL_VCAP_MV, z_min = CRITICAL_Z_MIN, z_max = CRITICAL_Z_MAX)
      _ = vcap_mv  # [E.63] vcap прибрано з винагороди (FW.50 raw-ADC); reserved
      z_val, x_final, y_final, z_final = Attractor.calculate_z_axis(x_prev, y_prev, z_prev, temp, acoustic)
      # [E.64] ρ для ρ-відносної anomaly — той самий вираз і clamp, що в Attractor.iterate
      # (DCI: backend рахує ідентично з temp у пакеті).
      local_rho = Attractor::BASE_RHO + (temp * 0.2)
      local_rho = Attractor::RHO_MIN if local_rho < Attractor::RHO_MIN
      local_rho = Attractor::RHO_MAX if local_rho > Attractor::RHO_MAX
      payload_byte = pack_status_byte(z_val, delta_t_s, local_rho, z_min, z_max)
      [ payload_byte, x_final, y_final, z_final ]
    end

    # [FW.29-PACK] Z → status (Лоренц-гейт), delta_t → growth_points (метаболізм).
    # Wire-формат байту 10: [PanicFlag:1 (bit 7) | Status:2 (bits 6..5) | GrowthPoints:5 (bits 4..0)].
    # PanicFlag заповнюється C-side; нормальні пакети завжди роблять
    # `lora_payload[10] &= ~PANIC_FLAG_BIT`. Тому pack_status_byte НІКОЛИ не
    # ставить bit 7 — status (2 біти) у bits 6..5, growth_points (5 біт) у 4..0.
    def self.pack_status_byte(z_val, delta_t_s = Attractor::BASELINE_DELTA_T_S, local_rho = Attractor::BASE_RHO, z_min = CRITICAL_Z_MIN, z_max = CRITICAL_Z_MAX)
      # [E.64] Аномалія — ρ-ВІДНОСНА: z поза temp-очікуваною обвідною. Поріг
      # anomaly_ceiling = ρ + (CRITICAL_Z_MAX − BASE_RHO) (offset 17 → зберігає 45 при
      # ρ=28). Раніше absolute z>45 → теплий день (високий z_eq=ρ−1) хибно тригерив
      # anomaly й обнуляв growth_points. Присуд + докази — 00_07 E.64. Stress (колапс
      # конвекції до ~origin) лишається absolute (z<2) — справжній зрив, рідкісний.
      anomaly_ceiling = local_rho + (z_max - Attractor::BASE_RHO)
      if z_val < z_min
        status = 1            # stress: колапс конвекції (у ранній моделі — «посуха / втрата тургору»)
        growth_points = 1     # Мінімальний бал; про стан дерева статус не свідчить
      elsif z_val > anomaly_ceiling
        status = 2            # Аномалія (вихід за temp-обвідну — справжній зрив)
        growth_points = 0     # Емісія зупиняється
      elsif delta_t_s == Attractor::DELTA_T_UNKNOWN_S
        # [ARCH.102] Гомеостаз ВИМІРЯНО (Лоренц-гейт відпрацював на живих
        # temp/acoustic), а `delta_t` — НІ. Емісія без виміру не
        # нараховується: `growth_points = 0` при `status = 0` — вільна пара,
        # бо виміряний гомеостаз починається з `GP_HOMEO_MIN`, а нуль у полі
        # балів доти належав лише аномалії (`status = 2`). Тож бекенд і людина
        # розрізняють «зрив» від «не міряли» за СТАТУСОМ, не за балами.
        status = 0
        growth_points = 0
      else
        status = 0            # homeostasis: Z у смузі (у ранній моделі — «здоровий хаос»)
        # [E.63] growth_points = m(delta_t) — «метаболічна жвавість» лише назвою;
        # монотонно: коротший проміжок між пробудженнями → більше балів. 5-бітний wire (5..31).
        growth_points = Metabolic.homeostasis_gp(delta_t_s)
      end

      # Захист від переповнення для 5-бітного wire-простору (максимум 31).
      growth_points = 0 if growth_points < 0
      growth_points = 31 if growth_points > 31

      (status << 5) | growth_points
    end
  end
end

# =========================================================================
# 3. ТОЧКА ВХОДУ (Міст між C та Ruby)
# =========================================================================
# [SEC.11] Sole entry-point. C-side passes (x, y, z) — either restored
# from RTC DR16-DR18 (FW.6 warm continuation) or freshly derived from
# K_seed via pure-C silken_sha256.h HKDF/HMAC (SEC.11 cold start). Returns
# [payload_byte, x_final, y_final, z_final] for RTC persistence.
# delta_t_s → growth_points (метаболізм, E.63); vcap_mv reserved; z_min/z_max —
# смуга, чинна на пристрої (FW.8, дефолти = BioContract::CRITICAL_Z_MIN/MAX).
def calculate_state(x_prev, y_prev, z_prev, temp, acoustic, delta_t_s = SilkenNet::Attractor::BASELINE_DELTA_T_S, vcap_mv = SilkenNet::Attractor::NOMINAL_VCAP_MV, z_min = SilkenNet::BioContract::CRITICAL_Z_MIN, z_max = SilkenNet::BioContract::CRITICAL_Z_MAX)
  SilkenNet::BioContract.evaluate_and_pack(x_prev, y_prev, z_prev, temp, acoustic, delta_t_s, vcap_mv, z_min, z_max)
end
