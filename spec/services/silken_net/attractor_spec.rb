# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

RSpec.describe SilkenNet::Attractor do
  # [SEC.11] Post-cutover the attractor takes initial (x₀, y₀, z₀)
  # directly — no `chaos_seed`, no DID-as-seed shortcut. The little
  # `xyz_for(seed)` helper is just a deterministic generator for test
  # input fixtures; production code feeds (x₀, y₀, z₀) derived from
  # K_seed via SilkenNet::SeedDerivation.
  def xyz_for(seed)
    [
      ((seed % 1000) / 500.0) - 1.0,
      (((seed >> 4) % 1000) / 500.0) - 1.0,
      (((seed >> 8) % 1000) / 500.0) - 1.0
    ]
  end

  def calc_z(seed, temp, acoustic, dt = 60, vcap = 3300)
    x, y, z = xyz_for(seed)
    described_class.calculate_z_from_state(x, y, z, temp, acoustic, dt, vcap).first
  end

  # [FW.66] Звуження стану до float32 — дзеркало RTC DR16–DR18 Солдата. Пінимо точне
  # значення (float32-сусід 0.1, а не саме 0.1) та ідемпотентність: повторне звуження
  # хвоста, вже записаного float32, не сміє його рухати.
  describe ".as_rtc_state" do
    it "narrows each coordinate to the nearest float32, exactly as `(float)` in C" do
      expect(described_class.as_rtc_state([ 0.1, -2.5, 1.0 / 3 ]))
        .to eq([ 0.10000000149011612, -2.5, 0.3333333432674408 ])
    end

    it "is idempotent — a tail already stored as float32 does not move" do
      once = described_class.as_rtc_state([ 0.42, -0.17, 0.31 ])
      expect(described_class.as_rtc_state(once)).to eq(once)
    end
  end

  describe ".calculate_z_from_state" do
    it "returns [z_rounded, x_final, y_final, z_final] of finite Floats" do
      result = described_class.calculate_z_from_state(0.1, 0.2, 0.3, 20.0, 5)
      expect(result).to be_an(Array)
      expect(result.size).to eq(4)
      expect(result).to all(be_a(Float).and(be_finite))
    end

    it "is deterministic for identical inputs" do
      a = described_class.calculate_z_from_state(0.42, -0.17, 0.31, 18.5, 4, 55, 3290)
      b = described_class.calculate_z_from_state(0.42, -0.17, 0.31, 18.5, 4, 55, 3290)
      expect(a).to eq(b)
    end

    it "still computes when SilkenNet::Metrics is undefined (defined?-guarded observe)" do
      hide_const("SilkenNet::Metrics")
      result = described_class.calculate_z_from_state(0.1, 0.2, 0.3, 20.0, 5)
      expect(result).to all(be_a(Float).and(be_finite))
    end

    it "is sensitive to the initial state — different x₀ → different Z" do
      a = described_class.calculate_z_from_state(0.1, 0.2, 0.3, 20.0, 5)
      b = described_class.calculate_z_from_state(0.9, 0.2, 0.3, 20.0, 5)
      expect(a.first).not_to eq(b.first)
    end

    it "is sensitive to temperature" do
      a = calc_z(42, 10.0, 5)
      b = calc_z(42, 50.0, 5)
      expect(a).not_to eq(b)
    end

    it "[E.63] is INDEPENDENT of delta_t/vcap — metabolism no longer perturbs β/Z" do
      # Lorenz is now a pure chaos gate (β = BASE_BETA). Metabolism sets
      # growth_points directly on-device (`Metabolic`, metabolic_core.rb), so Z must
      # NOT move with delta_t/vcap — decoupled. 00_07 E.63.
      base = described_class.calculate_z_from_state(0.1, 0.2, 0.3, 20.0, 5, 60, 3300)
      fast = described_class.calculate_z_from_state(0.1, 0.2, 0.3, 20.0, 5, 10, 3500)
      slow = described_class.calculate_z_from_state(0.1, 0.2, 0.3, 20.0, 5, 7200, 2800)
      expect(fast.first).to eq(base.first)
      expect(slow.first).to eq(base.first)
    end

    it "stays finite under extreme inputs" do
      results = [
        described_class.calculate_z_from_state(0.0, 0.0, 0.0, 200.0, 5),
        described_class.calculate_z_from_state(0.0, 0.0, 0.0, 22.0, 500),
        described_class.calculate_z_from_state(0.0, 0.0, 0.0, 25.0, 10, 0, 65_535),
        described_class.calculate_z_from_state(-1.0, -1.0, -1.0, -40.0, 0)
      ]
      expect(results.flatten).to all(be_finite)
    end
  end

  describe ".homeostatic? [E.64 ρ-relative anomaly ceiling]" do
    let(:band) { { min: 5.0, max: 45.0 } }

    it "returns true when z within bounds (temp=0 → ρ=28 → ceiling=45)" do
      expect(described_class.homeostatic?(25.0, band, 0.0)).to be true
    end

    it "returns false below the band min (absolute stress floor)" do
      expect(described_class.homeostatic?(3.0, band, 0.0)).to be false
    end

    it "returns false above the ρ-relative anomaly ceiling (temp=0 → 45)" do
      expect(described_class.homeostatic?(50.0, band, 0.0)).to be false
    end

    it "returns true at boundary values (inclusive, temp=0)" do
      expect(described_class.homeostatic?(5.0, band, 0.0)).to be true
      expect(described_class.homeostatic?(45.0, band, 0.0)).to be true
    end

    it "[E.64] warm temp raises the ceiling — z=50 anomaly@temp=0, homeostatic@temp=60" do
      # temp=60 → ρ=40 → ceiling = 40 + (45-28) = 57; z=50 < 57 → homeostatic (not a warm-day false anomaly)
      expect(described_class.homeostatic?(50.0, band, 0.0)).to be false
      expect(described_class.homeostatic?(50.0, band, 60.0)).to be true
    end

    it "[E.64] anomaly_ceiling preserves the band max at ρ=BASE_RHO (temp=0)" do
      expect(described_class.anomaly_ceiling(0.0, 45.0)).to be_within(1e-9).of(45.0)
    end
  end

  describe ".generate_trajectory" do
    it "returns ITERATIONS * 3 finite Floats (flat x,y,z stream)" do
      trajectory = described_class.generate_trajectory(0.0, 0.0, 0.0, 22.0, 5)
      expect(trajectory.size).to eq(SilkenNet::Attractor::ITERATIONS * 3)
      expect(trajectory).to all(be_a(Float).and(be_finite))
    end

    it "is deterministic for identical inputs" do
      a = described_class.generate_trajectory(0.1, 0.2, 0.3, 22.0, 5)
      b = described_class.generate_trajectory(0.1, 0.2, 0.3, 22.0, 5)
      expect(a).to eq(b)
    end
  end

  describe "constants" do
    it "exposes Float-only base constants (firmware mruby parity)" do
      expect(SilkenNet::Attractor::BASE_SIGMA).to be_a(Float)
      expect(SilkenNet::Attractor::BASE_RHO).to be_a(Float)
      expect(SilkenNet::Attractor::BASE_BETA).to be_a(Float)
    end

    it "BASE_BETA == IEEE-754 8.0/3.0 (bit-identical to firmware)" do
      expect(SilkenNet::Attractor::BASE_BETA).to eq(8.0 / 3.0)
    end

    it "DT == 0.01 and ITERATIONS == 250" do
      expect(SilkenNet::Attractor::DT).to eq(0.01)
      expect(SilkenNet::Attractor::ITERATIONS).to eq(250)
    end

    it "exposes σ/ρ Range clamps" do
      expect(SilkenNet::Attractor::SIGMA_LIMITS).to be_a(Range)
      expect(SilkenNet::Attractor::RHO_LIMITS).to be_a(Range)
    end
  end

  # [E.64] Пакування статусу синтетичного ECB-кадру — кожна гілка прямо.
  describe ".pack_status_byte" do
    def unpack(byte) = [ (byte >> 5) & 0x03, byte & 0x1F ]

    it "stress: нижче абсолютної підлоги → status 1, GP рівно 1" do
      byte = described_class.pack_status_byte(1.5, 20, 1800, critical_z_min: 2.0, critical_z_max: 45.0)
      expect(unpack(byte)).to eq([ 1, described_class::GP_STRESS ])
    end

    it "anomaly: вище ρ-ВІДНОСНОЇ стелі → status 2, емісія нуль" do
      # ceiling(20 °C) = ρ(32) + (45 − 28) = 49 → 60 поза нею.
      byte = described_class.pack_status_byte(60.0, 20, 1800, critical_z_min: 2.0, critical_z_max: 45.0)
      expect(unpack(byte)).to eq([ 2, 0 ])
    end

    it "homeostasis: GP бере метаболізм, а не Z" do
      byte = described_class.pack_status_byte(31.0, 20, described_class::DELTA_T_SLOW_S,
                                              critical_z_min: 2.0, critical_z_max: 45.0)
      expect(unpack(byte)).to eq([ 0, described_class::GP_HOMEO_MIN ])
    end

    # 🔴 [ARCH.102] Оголошений регістр «я тут, але не міряв»: гомеостаз ВИМІРЯНО
    # (Лоренц-гейт відпрацював), метаболізм — ні. Пара `status 0 / GP 0` мусить
    # пережити дзеркало, інакше DCI оголосила б розходженням чесну відмову вузла.
    it "сентинел: метаболізм не виміряно → status 0, GP 0 (а НЕ гомеостаз-мінімум)" do
      byte = described_class.pack_status_byte(31.0, 20, described_class::DELTA_T_UNKNOWN_S,
                                              critical_z_min: 2.0, critical_z_max: 45.0)
      expect(unpack(byte)).to eq([ 0, described_class::GP_UNMEASURED ])
    end

    # ⊥ Ліхтар: ρ-відносність не є декорацією. На теплому дні та сама Z лишається
    # гомеостазом — саме цей фікс [E.64] прибрав хибну аномалію від ambient-temp.
    it "та сама Z на теплому дні лишається гомеостазом (ρ-відносна стеля)" do
      cold = described_class.pack_status_byte(47.0, -10, 1800, critical_z_min: 2.0, critical_z_max: 45.0)
      warm = described_class.pack_status_byte(47.0, 40, 1800, critical_z_min: 2.0, critical_z_max: 45.0)

      expect(unpack(cold).first).to eq(2)
      expect(unpack(warm).first).to eq(0)
    end
  end

  # [ARCH.102] Дзеркало сентинела «метаболізм не виміряно». Дім значення й
  # підстави — `firmware/bio_contracts/metabolic_core.rb`; тут доводиться, що
  # DCI-звірка не оголосить розходженням саме чесну відмову пристрою.
  #
  # 🔴 Чому це money-path: доти guard-и wall-time і непрогріта EMA віддавали
  # `BASELINE_DELTA_T_S = 60`, а `metabolic_health(60)` = 1.08 → clamp 1.0 →
  # GP = `GP_HOMEO_MAX`. Тобто відмова виміряти нараховувала МАКСИМУМ балів,
  # які йшли у `Wallet#credit!` (і доти — у `leaf0` тижневого L1-якоря; суми з нього знято 2026-11-29).
  # ⊕ [DOC-T.131 · W1] Гаманець знято; бали кадру лишаються в `telemetry_logs` і листі якоря.
  describe ".expected_homeostasis_gp" do
    it "credits nothing when the metabolism was not measured" do
      expect(described_class.expected_homeostasis_gp(described_class::DELTA_T_UNKNOWN_S)).to eq(0)
    end

    # ⊥ Ліхтар: сентинел не сміє зрізати ЖВАВІСТЬ. Виміряні 60 с — це дуже
    # швидкий перезаряд, і він і далі дає максимум; без цієї половини фікс
    # не відрізнити від «просто занизили бали».
    it "still peaks on a genuinely measured fast recharge" do
      expect(described_class.expected_homeostasis_gp(60)).to eq(described_class::GP_HOMEO_MAX)
    end

    it "keeps the measured band between the calibration thresholds" do
      expect(described_class.expected_homeostasis_gp(described_class::DELTA_T_SLOW_S))
        .to eq(described_class::GP_HOMEO_MIN)
    end
  end

  # ⚖️ [FW.66 S4] Контракт CCM-ери (firmware/bio_contracts/ccm_contract.rb + metabolic_core.rb) ⟷
  # серверна формула. У CCM-ері заява пристрою — тест відповідності: розбіжність коштує балів кадру
  # («утримання» GP, 03_04 §7.3), тож межі Δt пінимо тут — на СПРАВЖНЬОМУ контракті (підпроцес), над байтами, які складає серверний же формат розпаковки CCM-кадру.
  describe "CCM-era contract parity (ccm_state ⟷ .expected_homeostasis_gp)" do
    def run_ccm_contract(plaintexts)
      runner = Rails.root.join("tools/firmware/contract_runner.rb").to_s
      out = IO.popen([ Gem.ruby, runner ], "r+") do |io|
        io.write(JSON.generate(ccm_cases: plaintexts.map { |pt| pt.unpack1("H*") }))
        io.close_write
        io.read
      end
      raise "contract_runner.rb failed (status #{$?.exitstatus}): #{out}" unless $?.success?
      JSON.parse(out)
    end

    def plaintext(ema)
      [ 3300, 25, 0x2A, 600, 0, 0x31, 0, 0, 0, ema ].pack(TelemetryUnpackerService::CCM_SENSOR_PAYLOAD_FORMAT)
    end

    # ВЕСЬ uint16-діапазон, не вибірка: межі (0 · 599–601 · 7199–7201 · 0xFFFF) і обидва точні
    # півцілі (2250 → 24.5 → 25 · 5550 → 11.5 → 12 — round half away в обох рантаймах) — усередині.
    it "claims exactly the server's GP for every EMA in the uint16 range, with status 0" do
      emas = (0..0xFFFF).to_a
      claims = run_ccm_contract(emas.map { |ema| plaintext(ema) })

      expect(claims.map { |byte| byte >> 5 }).to all(eq(0))
      expect(claims.map { |byte| byte & 0x1F }).to eq(emas.map { |ema| described_class.expected_homeostasis_gp(ema) })
    end

    it "reads the EMA from the bytes the firmware's golden plaintext carries (test_ccm.c G_PT_REV22)" do
      src = Rails.root.join("firmware/test/test_ccm.c").read
      golden = src[/G_PT_REV22\[[^\]]*\]\s*=\s*\{([^}]*)\}/m, 1].to_s.scan(/0x(\h{2})/).flatten.map { |h| h.to_i(16) }
      expect(golden.size).to eq(14)
      ema = golden.pack("C*").unpack(TelemetryUnpackerService::CCM_SENSOR_PAYLOAD_FORMAT).last

      expect(run_ccm_contract([ golden.pack("C*") ])).to eq([ described_class.expected_homeostasis_gp(ema) ])
    end
  end
end
