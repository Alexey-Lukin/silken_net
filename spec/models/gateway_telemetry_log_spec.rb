# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

RSpec.describe GatewayTelemetryLog, type: :model do
  # [ARCH.56] Дзеркало TelemetryLog: без self.primary_key = "id" composite
  # partition-PK робить record.id масивом [id, created_at].
  describe "primary key" do
    it "exposes a scalar id despite the composite partition PK" do
      gateway = create(:gateway)
      log = create(:gateway_telemetry_log, gateway: gateway, queen_uid: gateway.uid)
      expect(log.id).to be_an(Integer)
    end
  end

  # =========================================================================
  # CONSTANTS
  # =========================================================================
  describe "constants" do
    it "defines LOW_BATTERY_THRESHOLD" do
      expect(described_class::LOW_BATTERY_THRESHOLD).to eq(3300)
    end

    it "defines OVERHEAT_THRESHOLD" do
      expect(described_class::OVERHEAT_THRESHOLD).to eq(65)
    end

    it "defines LOW_SIGNAL_THRESHOLD" do
      expect(described_class::LOW_SIGNAL_THRESHOLD).to eq(5)
    end

    it "defines LOW_TEMPERATURE_THRESHOLD (LiFePO4 discharge floor, 02_05 §4а.5)" do
      expect(described_class::LOW_TEMPERATURE_THRESHOLD).to eq(-20)
    end
  end

  # =========================================================================
  # VALIDATIONS
  # =========================================================================
  # [KENOSIS TITAN]: AR-валідації видалено з моделі для hot-path оптимізації.
  # Перевірка даних відбувається в GatewayTelemetryWorker.valid_gateway_stats?
  # перед записом. insert_all ігнорує AR-валідації моделі.
  describe "validations" do
    it "is valid with factory defaults (no AR validations enforced on model)" do
      log = build(:gateway_telemetry_log)
      expect(log).to be_valid
    end

    it "is valid even with nil numeric fields (validated at worker level)" do
      log = build(:gateway_telemetry_log, voltage_mv: nil, temperature_c: nil)
      expect(log).to be_valid
    end
  end

  # =========================================================================
  # SCOPES
  # =========================================================================
  describe "scopes" do
    describe ".recent" do
      it "orders by created_at descending" do
        gateway = create(:gateway)
        old_log = create(:gateway_telemetry_log, gateway: gateway, queen_uid: gateway.uid, created_at: 1.hour.ago)
        new_log = create(:gateway_telemetry_log, gateway: gateway, queen_uid: gateway.uid, created_at: 1.minute.ago)

        expect(described_class.recent.first).to eq(new_log)
        expect(described_class.recent.last).to eq(old_log)
      end
    end

    describe ".critical_battery" do
      it "returns logs below LOW_BATTERY_THRESHOLD" do
        gateway    = create(:gateway)
        low_log    = create(:gateway_telemetry_log, :low_battery, gateway: gateway, queen_uid: gateway.uid)
        normal_log = create(:gateway_telemetry_log, gateway: gateway, queen_uid: gateway.uid,
                            voltage_mv: GatewayTelemetryLog::LOW_BATTERY_THRESHOLD + 100)

        expect(described_class.critical_battery).to include(low_log)
        expect(described_class.critical_battery).not_to include(normal_log)
      end
    end

    describe ".overheated" do
      it "returns logs above OVERHEAT_THRESHOLD" do
        gateway  = create(:gateway)
        hot_log  = create(:gateway_telemetry_log, :overheated, gateway: gateway, queen_uid: gateway.uid)
        cool_log = create(:gateway_telemetry_log, gateway: gateway, queen_uid: gateway.uid,
                          temperature_c: GatewayTelemetryLog::OVERHEAT_THRESHOLD - 1)

        expect(described_class.overheated).to include(hot_log)
        expect(described_class.overheated).not_to include(cool_log)
      end
    end

    describe ".freezing" do
      it "returns logs below LOW_TEMPERATURE_THRESHOLD" do
        gateway     = create(:gateway)
        cold_log    = create(:gateway_telemetry_log, :freezing, gateway: gateway, queen_uid: gateway.uid)
        edge_log    = create(:gateway_telemetry_log, gateway: gateway, queen_uid: gateway.uid,
                             temperature_c: GatewayTelemetryLog::LOW_TEMPERATURE_THRESHOLD)
        normal_log  = create(:gateway_telemetry_log, gateway: gateway, queen_uid: gateway.uid,
                             temperature_c: 5.0)

        expect(described_class.freezing).to include(cold_log)
        expect(described_class.freezing).not_to include(edge_log, normal_log)
      end
    end

    describe ".weak_signal" do
      it "returns logs with CSQ below LOW_SIGNAL_THRESHOLD (excluding 99)" do
        gateway      = create(:gateway)
        weak_log     = create(:gateway_telemetry_log, :weak_signal, gateway: gateway, queen_uid: gateway.uid)
        unknown_log  = create(:gateway_telemetry_log, :unknown_signal, gateway: gateway, queen_uid: gateway.uid)
        strong_log   = create(:gateway_telemetry_log, gateway: gateway, queen_uid: gateway.uid,
                              cellular_signal_csq: 20)

        expect(described_class.weak_signal).to include(weak_log)
        expect(described_class.weak_signal).not_to include(unknown_log, strong_log)
      end
    end
  end

  # =========================================================================
  # INSTANCE METHODS
  # =========================================================================
  describe "#signal_quality_percentage" do
    # [ARCH.84] 🔴 Обидва приклади цементували дефект, і перший зізнавався у ВЛАСНІЙ
    # НАЗВІ: «returns 0 for CSQ = 99 (unknown)» — спека знала, що 99 означає
    # «невідомо», і вимагала друкувати це нулем. Канон каже те саме (`04_01`:
    # «0-31, 99=unknown»), а сусідній `signal_dbm` від початку віддавав `nil`.
    it "returns nil for CSQ = 99, the 3GPP sentinel for «unknown»" do
      log = build(:gateway_telemetry_log, cellular_signal_csq: 99)
      expect(log.signal_quality_percentage).to be_nil
    end

    it "returns nil when the modem reported nothing at all" do
      log = build(:gateway_telemetry_log, cellular_signal_csq: 15)
      allow(log).to receive(:cellular_signal_csq).and_return(nil)
      expect(log.signal_quality_percentage).to be_nil
    end

    # ⊥ Ліхтар на цю пару вже стоїть нижче — «returns 0 for minimum CSQ (0)»:
    # виміряний нуль (−113 dBm, гранична чутливість) лишається ДОСЯЖНИМ, і саме
    # тому його не можна було ділити з «невідомо».

    it "returns 100 for maximum CSQ (31)" do
      log = build(:gateway_telemetry_log, cellular_signal_csq: 31)
      expect(log.signal_quality_percentage).to eq(100.0)
    end

    it "returns 0 for minimum CSQ (0)" do
      log = build(:gateway_telemetry_log, cellular_signal_csq: 0)
      expect(log.signal_quality_percentage).to eq(0.0)
    end

    it "calculates correct percentage for mid-range CSQ" do
      # CSQ 15 / 31 * 100 = 48.4%
      log = build(:gateway_telemetry_log, cellular_signal_csq: 15)
      expect(log.signal_quality_percentage).to be_within(0.1).of(48.4)
    end
  end

  describe "#signal_dbm" do
    it "returns nil for CSQ = 99 (unknown)" do
      log = build(:gateway_telemetry_log, cellular_signal_csq: 99)
      expect(log.signal_dbm).to be_nil
    end

    it "returns -113 for CSQ = 0 (minimum sensitivity)" do
      log = build(:gateway_telemetry_log, cellular_signal_csq: 0)
      expect(log.signal_dbm).to eq(-113)
    end

    it "returns -51 for CSQ = 31 (best signal)" do
      log = build(:gateway_telemetry_log, cellular_signal_csq: 31)
      expect(log.signal_dbm).to eq(-51)
    end

    it "applies the 3GPP formula: 2 * CSQ - 113" do
      log = build(:gateway_telemetry_log, cellular_signal_csq: 15)
      expect(log.signal_dbm).to eq(2 * 15 - 113)
    end
  end

  describe "#critical_fault?" do
    it "returns true when voltage is below LOW_BATTERY_THRESHOLD" do
      log = build(:gateway_telemetry_log, :low_battery)
      expect(log.critical_fault?).to be true
    end

    it "returns true when temperature exceeds OVERHEAT_THRESHOLD" do
      log = build(:gateway_telemetry_log, :overheated)
      expect(log.critical_fault?).to be true
    end

    it "returns true when temperature is below LOW_TEMPERATURE_THRESHOLD (LiFePO4 risk)" do
      log = build(:gateway_telemetry_log, :freezing)
      expect(log.critical_fault?).to be true
    end

    it "returns true when signal is weak (CSQ below LOW_SIGNAL_THRESHOLD, not 99)" do
      log = build(:gateway_telemetry_log, :weak_signal)
      expect(log.critical_fault?).to be true
    end

    it "returns false for CSQ = 99 even though value < LOW_SIGNAL_THRESHOLD" do
      # 99 means "unknown", not truly weak — should not trigger
      log = build(:gateway_telemetry_log, :unknown_signal)
      expect(log.critical_fault?).to be false
    end

    it "returns false when all metrics are within safe bounds" do
      log = build(:gateway_telemetry_log,
                  voltage_mv: GatewayTelemetryLog::LOW_BATTERY_THRESHOLD + 500,
                  temperature_c: GatewayTelemetryLog::OVERHEAT_THRESHOLD - 5,
                  cellular_signal_csq: 20)
      expect(log.critical_fault?).to be false
    end

    # [KENOSIS TITAN]: Nil-safety — без AR-валідацій поля можуть бути nil при insert_all
    it "returns false when voltage_mv is nil (guard clause)" do
      log = build(:gateway_telemetry_log, voltage_mv: nil)
      expect(log.critical_fault?).to be false
    end

    it "returns false when temperature_c is nil (guard clause)" do
      log = build(:gateway_telemetry_log, temperature_c: nil)
      expect(log.critical_fault?).to be false
    end

    it "returns false when cellular_signal_csq is nil (guard clause)" do
      log = build(:gateway_telemetry_log, cellular_signal_csq: nil)
      expect(log.critical_fault?).to be false
    end
  end

  # [FW.2 гейт (а)] Wire-видимість atomic-cutover'а (wire: queen_attest.h
  # QATT_HFLAG_LEGACY_DROPS/QATT_HFLAG_CCM_SPOOF — біти 2/3 health_flags)
  describe "cutover visibility flags" do
    it "decodes legacy-drops bit (0x04)" do
      log = build(:gateway_telemetry_log, health_flags: 0x04)
      expect(log.legacy_drops_seen?).to be true
      expect(log.ccm_spoof_seen?).to be false
    end

    it "decodes ccm-spoof bit (0x08) alongside ccm_era (0x01)" do
      log = build(:gateway_telemetry_log, health_flags: 0x09)
      expect(log.ccm_spoof_seen?).to be true
      expect(log.ccm_era?).to be true
      expect(log.legacy_drops_seen?).to be false
    end

    it "is nil-safe (KENOSIS: insert_all може лишити nil)" do
      log = build(:gateway_telemetry_log, health_flags: nil)
      expect(log.legacy_drops_seen?).to be false
      expect(log.ccm_spoof_seen?).to be false
    end
  end

  # [FW.59] Причина ребута Королеви — старші ТРИ біти health_flags
  # (wire-дім: firmware/common/reset_cause.h; розкладка: queen_attest.h
  # QATT_HFLAG_RESET_{SHIFT,MASK}). Host-сюїта прошивки пінить ту саму
  # арифметику з боку C — тут пінимо бекендний бік того ж контракту.
  describe "#reset_cause / #reset_fault?" do
    it "reads 0 as the NOT-REPORTED sentinel, never as a cold start" do
      # 🔴 Несуче: КОЖЕН рядок пульсу, старший за FW.59, несе тут нуль. Якби
      # нуль означав power_on, ми заднім числом приписали б усій історії
      # причину, якої ніхто не міряв.
      expect(build(:gateway_telemetry_log, health_flags: 0x00).reset_cause).to eq(:unknown)
      expect(build(:gateway_telemetry_log, health_flags: nil).reset_cause).to eq(:unknown)
      expect(build(:gateway_telemetry_log, health_flags: 0x00).reset_fault?).to be false
    end

    it "decodes every wire code independently of the four live flags and the SEC.21 booking" do
      # Молодші п'ять бітів (0x1F) = чотири прапорці + заброньований bit4:
      # причина мусить читатись однаково з ними й без них.
      { 0x00 => :unknown, 0x20 => :power_on, 0x40 => :pin,       0x60 => :software,
        0x80 => :iwdg,    0xA0 => :wwdg,     0xC0 => :hardfault, 0xE0 => :low_power
      }.each do |bits, cause|
        expect(build(:gateway_telemetry_log, health_flags: bits).reset_cause).to eq(cause)
        expect(build(:gateway_telemetry_log, health_flags: bits | 0x1F).reset_cause).to eq(cause)
      end
    end

    it "keeps the neighbouring flags readable while a cause is present" do
      log = build(:gateway_telemetry_log, health_flags: 0x80 | 0x01 | 0x04)
      expect(log.reset_cause).to eq(:iwdg)
      expect(log.ccm_era?).to be true
      expect(log.legacy_drops_seen?).to be true
    end

    it "classifies only vendor-attributable causes as a firmware fault" do
      # power_on = brownout/сонце — це залізо й майданчик, НЕ наш код; а
      # атрибуція тут вирішує, кому колись виставить рахунок slashing.
      expect(build(:gateway_telemetry_log, :watchdog_reset).reset_fault?).to be true
      expect(build(:gateway_telemetry_log, :hardfault_reset).reset_fault?).to be true
      expect(build(:gateway_telemetry_log, health_flags: 0xA0).reset_fault?).to be true
      expect(build(:gateway_telemetry_log, health_flags: 0xE0).reset_fault?).to be true

      expect(build(:gateway_telemetry_log, :clean_reboot).reset_fault?).to be false
      expect(build(:gateway_telemetry_log, health_flags: 0x40).reset_fault?).to be false
      expect(build(:gateway_telemetry_log, health_flags: 0x60).reset_fault?).to be false
    end
  end

  # Лічильник провалів і причина ребуту стоять увесь boot, тож один рядок не знає, чи це сталося щойно.
  describe "judging a pulse against the previous one" do
    def pulse(uptime_min, coap_fail_count, **attributes)
      build(:gateway_telemetry_log, uptime_min: uptime_min, coap_fail_count: coap_fail_count, **attributes)
    end

    it "counts only the failures added since the previous pulse of the same boot" do
      expect(pulse(660, 12).failed_flushes_since(pulse(600, 12))).to eq(0)
      expect(pulse(660, 15).failed_flushes_since(pulse(600, 12))).to eq(3)
    end

    it "counts from zero after a reboot and on the first pulse ever seen" do
      expect(pulse(20, 11).failed_flushes_since(pulse(600, 200))).to eq(11)
      expect(pulse(700, 11).failed_flushes_since(pulse(600, 200))).to eq(11) # аптайм уже переріс, лічильник — ні
      expect(pulse(600, 12).failed_flushes_since(nil)).to eq(12)
    end

    it "calls the uplink recovered only on a counter that stood still below its ceiling" do
      expect(pulse(660, 12).uplink_recovered_since?(pulse(600, 12))).to be true
      expect(pulse(660, 13).uplink_recovered_since?(pulse(600, 12))).to be false
      # Насичений лічильник стоїть завжди, тож про канал не свідчить.
      expect(pulse(660, 255).uplink_recovered_since?(pulse(600, 255))).to be false
      expect(pulse(660, nil).uplink_recovered_since?(pulse(600, nil))).to be false
    end

    it "sees a firmware reset once — on the pulse after the boot, not on every pulse of it" do
      after_reset = pulse(20, 0, health_flags: 0x80)

      expect(after_reset.reset_fault_since?(pulse(600, 0, health_flags: 0x80))).to be true   # той самий код, новий boot
      expect(pulse(700, 0, health_flags: 0x80).reset_fault_since?(pulse(600, 0, health_flags: 0x20))).to be true
      expect(pulse(80, 0, health_flags: 0x80).reset_fault_since?(after_reset)).to be false
      expect(pulse(20, 0, health_flags: 0x20).reset_fault_since?(pulse(600, 0))).to be false # штатний power-on
    end
  end

  describe ".latest_per_gateway" do
    let(:gateway) { create(:gateway) }

    it "returns the newest heartbeat per uid, never an older one" do
      create(:gateway_telemetry_log, gateway: gateway, cellular_signal_csq: 5, created_at: 3.hours.ago)
      newest = create(:gateway_telemetry_log, gateway: gateway, cellular_signal_csq: 27, created_at: 1.minute.ago)

      result = described_class.latest_per_gateway([ gateway.uid ])

      expect(result.keys).to eq([ gateway.uid ])
      expect(result[gateway.uid].id).to eq(newest.id)
    end

    # [PERF.1 (а)] Організація без жодного шлюзу — звичайний стан (свіжий орендар),
    # тож рання відсічка реальна, а не оборонна. ⚠️ Вона про ВАРТІСТЬ, не про
    # безпеку: `unnest(ARRAY[]::character varying[])` віддає нуль рядків і не кидає
    # (перевірено окремо), тож пін мусить стверджувати саме відсутність ЗАПИТУ —
    # інакше він зелений і зі знятою відсічкою.
    it "asks the database nothing for an empty set" do
      queries = []
      sub = ActiveSupport::Notifications.subscribe("sql.active_record") do |*, payload|
        queries << payload[:sql] if payload[:sql]&.include?("gateway_telemetry_logs")
      end

      result = described_class.latest_per_gateway([])

      ActiveSupport::Notifications.unsubscribe(sub)
      expect(result).to eq({})
      expect(queries).to be_empty
    end
  end
end
