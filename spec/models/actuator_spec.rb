# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

RSpec.describe Actuator, type: :model do
  before do
    silence_broadcasts!(:alert_notify, :alert_update)
  end

  # =========================================================================
  # VALIDATIONS
  # =========================================================================
  describe "validations" do
    it "is valid with default factory attributes" do
      expect(build(:actuator)).to be_valid
    end

    it "requires name" do
      expect(build(:actuator, name: nil)).not_to be_valid
    end

    it "requires device_type" do
      actuator = build(:actuator)
      actuator.device_type = nil
      expect(actuator).not_to be_valid
    end

    it "requires endpoint" do
      expect(build(:actuator, endpoint: nil)).not_to be_valid
    end

    it "enforces endpoint uniqueness within the same gateway" do
      gateway  = create(:gateway)
      create(:actuator, gateway: gateway, endpoint: "coap/valve/1")
      duplicate = build(:actuator, gateway: gateway, endpoint: "coap/valve/1")

      expect(duplicate).not_to be_valid
      expect(duplicate.errors[:endpoint]).to be_present
    end

    it "allows the same endpoint on different gateways" do
      create(:actuator, endpoint: "coap/valve/1")
      second = build(:actuator, endpoint: "coap/valve/1")

      expect(second).to be_valid
    end

    it "rejects negative max_active_duration_s" do
      expect(build(:actuator, max_active_duration_s: -1)).not_to be_valid
    end

    it "rejects zero max_active_duration_s" do
      expect(build(:actuator, max_active_duration_s: 0)).not_to be_valid
    end

    it "allows nil max_active_duration_s" do
      expect(build(:actuator, max_active_duration_s: nil)).to be_valid
    end

    it "accepts positive max_active_duration_s" do
      expect(build(:actuator, max_active_duration_s: 60)).to be_valid
    end

    it "rejects negative estimated_mj_per_action" do
      expect(build(:actuator, estimated_mj_per_action: -1)).not_to be_valid
    end

    it "allows nil estimated_mj_per_action" do
      expect(build(:actuator, estimated_mj_per_action: nil)).to be_valid
    end

    it "allows zero estimated_mj_per_action" do
      expect(build(:actuator, estimated_mj_per_action: 0)).to be_valid
    end
  end

  # =========================================================================
  # ENUMS
  # =========================================================================
  describe "enums" do
    it "defines device_type values with prefix" do
      actuator = build(:actuator)
      expect(actuator).to respond_to(:device_type_water_valve?)
      expect(actuator).to respond_to(:device_type_fire_siren?)
      expect(actuator).to respond_to(:device_type_seismic_beacon?)
      expect(actuator).to respond_to(:device_type_drone_launcher?)
    end

    it "defines state values without prefix" do
      actuator = build(:actuator)
      expect(actuator).to respond_to(:idle?)
      expect(actuator).to respond_to(:active?)
      expect(actuator).to respond_to(:offline?)
      expect(actuator).to respond_to(:maintenance_needed?)
    end
  end

  # =========================================================================
  # SCOPES
  # =========================================================================
  describe ".operational" do
    it "returns only idle actuators" do
      idle_one   = create(:actuator, state: :idle)
      active_one = create(:actuator, state: :active)
      offline    = create(:actuator, state: :offline)

      expect(described_class.operational).to include(idle_one)
      expect(described_class.operational).not_to include(active_one, offline)
    end
  end

  # =========================================================================
  # INSTANCE METHODS
  # =========================================================================
  describe "#ready_for_deployment?" do
    it "returns false when not idle" do
      gateway  = create(:gateway, :online)
      actuator = create(:actuator, gateway: gateway, state: :active)

      expect(actuator.ready_for_deployment?).to be false
    end

    it "returns false when gateway is offline" do
      gateway  = create(:gateway, :offline)
      actuator = create(:actuator, gateway: gateway, state: :idle)
      allow(gateway).to receive_messages(online?: false, updating?: false)

      expect(actuator.ready_for_deployment?).to be false
    end

    # [ARCH.75, ⚖️ founder 2026-10-24] Межа шлюза — та сама, що в ERS: оновлення прошивки
    # одиночному наказу не заважає (доти тут стояла відмова), обслуговування й
    # несправність — заважають, навіть коли шлюз ще в межах вікна живості.
    it "returns true when the gateway is updating firmware" do
      gateway  = create(:gateway, :online, state: :updating)
      actuator = create(:actuator, gateway: gateway, state: :idle)

      expect(actuator.ready_for_deployment?).to be true
    end

    it "returns false when the gateway is under maintenance or declared faulty, even if online" do
      %i[maintenance faulty].each do |state|
        gateway  = create(:gateway, :online, state: state)
        actuator = create(:actuator, gateway: gateway, state: :idle)

        expect(actuator.ready_for_deployment?).to be(false), "gateway state #{state}"
      end
    end

    # [ARCH.75 · ARCH.109] Без чинного підпису живість не рухається, але poll із чинним HMAC наказ забере.
    it "returns true behind a silent faulty gateway that still polls for commands" do
      gateway  = create(:gateway, :offline, state: :faulty, last_poll_at: 5.minutes.ago)
      actuator = create(:actuator, gateway: gateway, state: :idle)

      expect(actuator.ready_for_deployment?).to be true
    end

    it "returns true when idle and gateway is online and not updating" do
      gateway  = create(:gateway, :online)
      actuator = create(:actuator, gateway: gateway, state: :idle)
      allow(gateway).to receive_messages(online?: true, updating?: false)

      expect(actuator.ready_for_deployment?).to be true
    end
  end

  describe "#mark_active!" do
    it "changes state to active" do
      actuator = create(:actuator, state: :idle)

      actuator.mark_active!

      expect(actuator.reload.state).to eq("active")
    end

    it "records last_activated_at timestamp" do
      actuator = create(:actuator, state: :idle)

      freeze_time do
        actuator.mark_active!
        expect(actuator.reload.last_activated_at).to be_within(1.second).of(Time.current)
      end
    end

    # [ARCH.54] Луна наказу приходить poll-ом, а живість доводить лише підписаний батч: Королева без чинного підпису
    # «поверталась» від кожної луни, а за годину сторож слав про неї новий лист.
    it "does not take the echo for a sign of life of the gateway" do
      gateway  = create(:gateway, last_seen_at: 3.hours.ago)
      actuator = create(:actuator, gateway: gateway, state: :idle)

      expect { actuator.mark_active! }.not_to(change { gateway.reload.last_seen_at })
    end
  end

  describe "#mark_idle!" do
    it "changes state back to idle" do
      actuator = create(:actuator, state: :active)

      actuator.mark_idle!

      expect(actuator.reload.state).to eq("idle")
    end
  end

  # [ARCH.58] Стан і остання дія стоять на картці, а міняють їх шлюз, сторож і ремонт — не той, хто на неї дивиться.
  describe "signal to the device page" do
    it "tells the page to read itself again when the device changes" do
      actuator = create(:actuator, state: :active)
      allow(Turbo::StreamsChannel).to receive(:broadcast_refresh_to)

      actuator.mark_idle!

      expect(Turbo::StreamsChannel).to have_received(:broadcast_refresh_to).with([ actuator, :commands ])
    end

    it "does not let a dead cable take the change with it" do
      actuator = create(:actuator, state: :active)
      allow(Turbo::StreamsChannel).to receive(:broadcast_refresh_to).and_raise(StandardError, "cable down")

      expect { actuator.mark_idle! }.not_to raise_error
      expect(actuator.reload).to be_idle
    end
  end

  describe "#require_maintenance!" do
    it "changes state to maintenance_needed" do
      actuator = create(:actuator, state: :active)

      actuator.require_maintenance!

      expect(actuator.reload.state).to eq("maintenance_needed")
    end

    it "creates a critical EwsAlert when the actuator has a cluster" do
      cluster  = create(:cluster)
      gateway  = create(:gateway, cluster: cluster)
      actuator = create(:actuator, gateway: gateway)

      expect {
        actuator.require_maintenance!("Test fault")
      }.to change(EwsAlert, :count).by(1)

      alert = EwsAlert.last
      expect(alert.cluster).to eq(cluster)
      expect(alert).to be_alert_type_hardware_fault # [SLASH-1] відмова актуатора = клас заліза
      expect(alert).to be_severity_critical
      expect(alert.message).to include(actuator.name)
      expect(alert.message).to include("Test fault")
      expect(alert.named_gateway).to eq(gateway)
    end

    it "does not create an EwsAlert when the actuator has no cluster" do
      gateway  = create(:gateway)
      actuator = create(:actuator, gateway: gateway)
      allow(gateway).to receive(:cluster_id).and_return(nil)

      expect {
        actuator.require_maintenance!
      }.not_to change(EwsAlert, :count)
    end

    it "uses the default reason when none is provided" do
      cluster  = create(:cluster)
      gateway  = create(:gateway, cluster: cluster)
      actuator = create(:actuator, gateway: gateway)

      actuator.require_maintenance!

      # Відсутність причини — ОКРЕМИЙ ключ, а не український дефолт-літерал,
      # який раніше їхав у будь-яку локаль незмінним.
      expect(EwsAlert.last.message_key).to eq("actuator_fault_unknown")
      I18n.with_locale(:uk) { expect(EwsAlert.last.message).to include("Причина невідома") }
    end
  end

  # =========================================================================
  # AASM STATE MACHINE
  # =========================================================================
  describe "AASM state machine" do
    let(:gateway) { create(:gateway, :online) }
    let(:actuator) { create(:actuator, gateway: gateway, state: :idle) }

    describe "initial state" do
      it "starts as idle" do
        expect(build(:actuator, gateway: gateway)).to be_idle
      end
    end

    describe "#activate! (via mark_active!)" do
      it "transitions from idle to active" do
        freeze_time do
          actuator.mark_active!
          actuator.reload
          expect(actuator).to be_active
          expect(actuator.last_activated_at).to be_within(1.second).of(Time.current)
        end
      end

      it "rejects transition from maintenance_needed" do
        actuator.update_columns(state: described_class.states[:maintenance_needed])
        actuator.reload
        expect { actuator.mark_active! }.to raise_error(AASM::InvalidTransition)
      end
    end

    describe "#deactivate! (via mark_idle!)" do
      it "transitions from active to idle" do
        actuator.update_columns(state: described_class.states[:active])
        actuator.reload
        actuator.mark_idle!
        expect(actuator.reload).to be_idle
      end

      it "transitions from maintenance_needed to idle (repair)" do
        actuator.update_columns(state: described_class.states[:maintenance_needed])
        actuator.reload
        actuator.mark_idle!
        expect(actuator.reload).to be_idle
      end
    end

    describe "#report_fault! (via require_maintenance!)" do
      it "transitions from idle to maintenance_needed and creates EWS alert" do
        silence_broadcasts!(:alert_notify)
        actuator.require_maintenance!("CoAP timeout")
        expect(actuator.reload).to be_maintenance_needed
      end
    end

    describe "may_ query methods" do
      it "reports valid transitions from idle" do
        expect(actuator.may_activate?).to be true
        expect(actuator.may_deactivate?).to be false
        expect(actuator.may_report_fault?).to be true
      end
    end
  end
end
