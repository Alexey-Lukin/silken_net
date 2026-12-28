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
  # QATT_HFLAG_CCM_SPOOF — біт 3 health_flags; біт 2 прошивка вже не ставить)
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
  describe "judging a pulse against the earlier ones" do
    let(:gateway) { create(:gateway) }
    let(:now) { Time.current.floor(6) }

    # `ago` — скільки тому прийнято; `uptime` — скільки на той момент триває boot.
    def pulse(ago:, uptime:, failures: 0, flags: 0)
      create(:gateway_telemetry_log, gateway: gateway, created_at: now - ago, uptime_min: uptime.in_minutes.to_i,
                                     coap_fail_count: failures, health_flags: flags)
    end

    describe "#failed_flushes_last_day" do
      it "counts from the oldest pulse of the last day, whatever the counter had gathered before" do
        pulse(ago: 25.hours, uptime: 5.days, failures: 30)
        pulse(ago: 23.hours, uptime: 5.days + 2.hours, failures: 40)
        pulse(ago: 1.hour, uptime: 6.days, failures: 51)

        expect(pulse(ago: 0.hours, uptime: 6.days + 1.hour, failures: 52).failed_flushes_last_day).to eq(12)
      end

      # Провал на годину пари пульсів ніколи не лякав, хоч канал губить кожен другий флаш.
      it "sees a channel that loses every other flush" do
        24.downto(1) { |hour| pulse(ago: hour.hours, uptime: 5.days - hour.hours, failures: 50 - hour) }

        expect(pulse(ago: 0.hours, uptime: 5.days, failures: 50).failed_flushes_last_day).to eq(24)
      end

      it "counts from zero on a boot younger than a day — the counter itself was reset" do
        pulse(ago: 2.hours, uptime: 9.days, failures: 200)

        expect(pulse(ago: 0.hours, uptime: 1.hour, failures: 11).failed_flushes_last_day).to eq(11)
      end

      # Королева живе без ребута місяцями, тож лічильник не раз проходить нуль.
      it "counts across the turn of the counter" do
        pulse(ago: 2.hours, uptime: 90.days, failures: 250)

        expect(pulse(ago: 0.hours, uptime: 90.days + 2.hours, failures: 4).failed_flushes_last_day).to eq(10)
      end

      it "does not take a pulse heard out of order for a full turn" do
        pulse(ago: 1.hour, uptime: 5.days, failures: 12)

        expect(pulse(ago: 0.hours, uptime: 5.days, failures: 11).failed_flushes_last_day).to eq(0)
      end

      it "adds up the failures of every boot of the day, not only of the last one" do
        pulse(ago: 20.hours, uptime: 5.days, failures: 3)
        pulse(ago: 12.hours, uptime: 5.days + 8.hours, failures: 9)
        pulse(ago: 6.hours, uptime: 2.hours, failures: 4)

        expect(pulse(ago: 0.hours, uptime: 1.hour, failures: 2).failed_flushes_last_day).to eq(6 + 4 + 2)
      end

      it "does not count the first minute of a boot twice" do
        pulse(ago: 3640.seconds, uptime: 10.seconds, failures: 2)

        expect(pulse(ago: 0.seconds, uptime: 3650.seconds, failures: 5).failed_flushes_last_day).to eq(5)
      end

      # За який час набігло, невідомо: «за добу» було б вигадкою.
      it "claims nothing on an old boot nobody heard for a day" do
        pulse(ago: 3.days, uptime: 2.days, failures: 0)

        expect(pulse(ago: 0.hours, uptime: 5.days, failures: 255).failed_flushes_last_day).to eq(0)
      end

      it "reads only its own Queen" do
        create(:gateway_telemetry_log, created_at: now - 5.hours, coap_fail_count: 0, uptime_min: 9000)

        expect(pulse(ago: 0.hours, uptime: 5.days, failures: 12).failed_flushes_last_day).to eq(0)
      end
    end

    describe "#uplink_recovered?" do
      it "needs a whole watched day with fewer than half the alarming failures" do
        pulse(ago: 23.5.hours, uptime: 5.days, failures: 12)

        expect(pulse(ago: 0.hours, uptime: 6.days, failures: 16)).to be_uplink_recovered
        expect(pulse(ago: 0.hours, uptime: 6.days, failures: 17)).not_to be_uplink_recovered
      end

      it "refuses while part of the day went unwatched after a silence" do
        pulse(ago: 5.hours, uptime: 5.days, failures: 12)

        expect(pulse(ago: 0.hours, uptime: 5.days + 5.hours, failures: 12)).not_to be_uplink_recovered
      end

      # Провали доби лишились у лічильнику попереднього boot, а новий рахує з нуля.
      it "refuses right after a reboot, however long the Queen has been heard" do
        pulse(ago: 23.5.hours, uptime: 5.days, failures: 0)
        pulse(ago: 1.hour, uptime: 6.days, failures: 12)

        expect(pulse(ago: 0.hours, uptime: 20.minutes, failures: 0)).not_to be_uplink_recovered
      end

      # Доти boot, молодший за добу, відмовляв завжди: тривога стояла роками й ковтала кожну нову деградацію.
      it "recovers on a Queen that reboots every day, once the day itself was clean" do
        24.downto(1) { |hour| pulse(ago: hour.hours, uptime: (24 - hour).hours + 30.minutes, failures: 0) }

        expect(pulse(ago: 0.hours, uptime: 20.minutes, failures: 0)).to be_uplink_recovered
      end

      # Доти 255 означало «лічильник став, далі не видно», і тривога такої Королеви не закривалась до ребута.
      it "recovers whatever number the counter stands at" do
        24.downto(1) { |hour| pulse(ago: hour.hours, uptime: 90.days - hour.hours, failures: 255) }

        expect(pulse(ago: 0.hours, uptime: 90.days, failures: 255)).to be_uplink_recovered
      end

      it "refuses when the previous boot had been silent for hours before the reboot" do
        pulse(ago: 23.5.hours, uptime: 5.days, failures: 0)
        pulse(ago: 10.hours, uptime: 5.days + 13.5.hours, failures: 0)

        expect(pulse(ago: 0.hours, uptime: 20.minutes, failures: 0)).not_to be_uplink_recovered
      end

      it "refuses on a counter never reported" do
        pulse(ago: 23.5.hours, uptime: 5.days, failures: 0)

        expect(pulse(ago: 0.hours, uptime: 6.days, failures: nil)).not_to be_uplink_recovered
      end
    end

    it "sees a firmware reset once — on the pulse after the boot, not on every pulse of it" do
      before_reset = pulse(ago: 3.hours, uptime: 10.hours, flags: 0x80)
      after_reset  = pulse(ago: 2.hours, uptime: 20.minutes, flags: 0x80)
      later        = pulse(ago: 1.hour, uptime: 80.minutes, flags: 0x80)

      expect(after_reset.reset_fault_since?(before_reset)).to be true
      expect(after_reset.reset_fault_since?(nil)).to be true
      expect(later.reset_fault_since?(after_reset)).to be false

      power_on = pulse(ago: 0.hours, uptime: 20.minutes, flags: 0x20)
      expect(power_on.reset_fault_since?(later)).to be false # живлення повернулось — не збій…
      expect(power_on.booted_since?(later)).to be true       # …але теж ребут
    end

    # 🔴 Крешлуп, що встигає один пульс на boot, щоразу приносить той самий аптайм — «менший за попередній» його не бачив.
    it "sees every bite of a crash loop that manages a single pulse per boot" do
      first = pulse(ago: 10.minutes, uptime: 2.minutes, flags: 0x80)

      expect(pulse(ago: 0.minutes, uptime: 2.minutes, flags: 0x80).reset_fault_since?(first)).to be true
      expect(pulse(ago: 0.minutes, uptime: 9.minutes, flags: 0x80).reset_fault_since?(first)).to be true # аптайм уже переріс
    end

    # Аптайм їде цілими хвилинами вниз: пульс 30-ї секунди життя несе нуль, 3650-ї — шістдесят, і старт, порахований від нього,
    # опинявся ПІСЛЯ першого пульсу. Тривога про ребут, яку людина закрила між ними, верталась ще раз.
    it "takes no two pulses of one boot for two boots, whatever second of its first minute the first came at" do
      booted_at = now - 2.hours
      at = ->(second) { build(:gateway_telemetry_log, gateway: gateway, created_at: booted_at + second, uptime_min: second / 60, health_flags: 0x80) }

      reborn = [ 5, 30, 59 ].product([ 40, 61, 119, 170, 3650, 3659 ]).select { |first, later| later > first && at.(later).booted_since?(at.(first)) }

      expect(reborn).to be_empty
    end

    # Королеву щойно ввімкнули, і в ту саму хвилину її вкусив пес: двох життів годинник тут не розрізнить, а причина — так.
    it "sees a bite within the very minute the Queen was switched on" do
      switched_on = pulse(ago: 40.seconds, uptime: 30.seconds, flags: 0x20)

      expect(pulse(ago: 0.seconds, uptime: 25.seconds, flags: 0x80).reset_fault_since?(switched_on)).to be true
    end

    # Ціна допуску. Перший флаш чекає щонайбільше хвилину джиттера, тож у швидкому крешлупі два життя з тією самою
    # причиною лежать ближче за хвилину й читаються одним. Дальший пульс тієї самої петлі ребут уже видає.
    it "reads two bites closer than a minute as one life, and the next one further away as a reboot" do
      first = pulse(ago: 100.seconds, uptime: 35.seconds, flags: 0xC0)

      expect(pulse(ago: 55.seconds, uptime: 40.seconds, flags: 0xC0).reset_fault_since?(first)).to be false
      expect(pulse(ago: 30.seconds, uptime: 40.seconds, flags: 0xC0).reset_fault_since?(first)).to be true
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
