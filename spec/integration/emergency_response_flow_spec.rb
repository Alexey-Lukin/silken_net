# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Emergency response and actuator command flow" do
  let(:organization) { create(:organization) }
  let(:cluster) { create(:cluster, organization: organization) }
  let(:tree_family) { create(:tree_family) }

  before do
    silence_broadcasts!(:tree_map)
    allow(AlertNotificationWorker).to receive(:perform_async)
  end

  describe "EmergencyResponseService dispatches actuator commands" do
    let!(:tree) { create(:tree, cluster: cluster, tree_family: tree_family, latitude: 49.4, longitude: 32.0) }
    let!(:gateway) { create(:gateway, :online, cluster: cluster, latitude: 49.41, longitude: 32.01) }
    let!(:water_valve) { create(:actuator, :water_valve, gateway: gateway) }

    it "dispatches water valve command for drought alert" do
      alert = create(:ews_alert, :drought, cluster: cluster, tree: tree)

      # Drought: OPEN_VALVE for 7200s = 2 chunks of 3600s
      expect { EmergencyResponseService.call(alert) }
        .to change(ActuatorCommand, :count).by(2)

      cmds = ActuatorCommand.where(command_payload: "OPEN_VALVE")
      expect(cmds.count).to eq(2)
      expect(cmds.pluck(:duration_seconds).uniq).to eq([ 3600 ])
      expect(cmds.first.priority).to eq("high")
      expect(cmds.first.actuator).to eq(water_valve)
    end

    it "dispatches water valve and fire siren for fire alert" do
      # [FW.64] На РЕАЛЬНОМУ каденсі прошивки (1 год) сирену пишуть best-effort і одразу
      # попереджають людину (⚖️ founder 2026-09-27) — запінено окремим прикладом. Тут
      # предметом є ФОРМА протоколу, тож каденс стабимо, щоб попередження не шуміло.
      stub_const("Downlink::PendingQueueService::WORST_CASE_POLL_INTERVAL_S", 60)
      fire_siren = create(:actuator, :fire_siren, gateway: gateway)
      alert = create(:ews_alert, :fire, cluster: cluster, tree: tree)

      expect { EmergencyResponseService.call(alert) }
        .to change(ActuatorCommand, :count).by_at_least(2)

      payloads = ActuatorCommand.pluck(:command_payload)
      expect(payloads).to include("OPEN_VALVE")
      expect(payloads).to include("ACTIVATE_SIREN")
    end

    it "does not dispatch commands when no actuators are available" do
      # Gateway offline
      gateway.update_columns(last_seen_at: 2.hours.ago)

      alert = create(:ews_alert, :fire, cluster: cluster, tree: tree)

      expect { EmergencyResponseService.call(alert) }
        .not_to change(ActuatorCommand, :count)
    end

    it "chunks long durations into ActuatorCommand::MAX_DURATION_S pieces" do
      alert = create(:ews_alert, :fire, cluster: cluster, tree: tree)

      EmergencyResponseService.call(alert)

      # Fire: OPEN_VALVE for 14400s = 4 chunks of 3600s
      valve_cmds = ActuatorCommand.where(command_payload: "OPEN_VALVE")
      expect(valve_cmds.count).to eq(4)
      expect(valve_cmds.pluck(:duration_seconds).uniq).to eq([ 3600 ])
    end
  end

  # 🔴 [ARCH.75] «Про цей вогонь уже сказано» забирало сирену в пожежі, що горить ЗАРАЗ: крок, який спізнився чи обірвався,
  # не відрізнявся від зробленого, і всі наступні гарячі кадри читались дублями.
  describe "a protocol step the first frame of the fire could not make" do
    let!(:tree)    { create(:tree, cluster: cluster, tree_family: tree_family) }
    let!(:gateway) { create(:gateway, :online, cluster: cluster) }

    before do
      create(:actuator, :water_valve, gateway: gateway)
      create(:actuator, :fire_siren, gateway: gateway)
      Prosopite.pause if defined?(Prosopite) # історія з кількох кадрів, а не один запит
    end

    after { Prosopite.resume if defined?(Prosopite) }

    def hot_frame(received_at: Time.current, **order)
      AlertDispatchService.analyze_and_trigger!(create(:telemetry_log, tree: tree, temperature_c: 80), received_at: received_at, **order)
    end

    # Тиша типу — 5 хв.
    def next_hot_frame = travel(6.minutes) { hot_frame }

    def orders = ActuatorCommand.group(:command_payload).count

    it "is made by the next hot frame when the first one had waited for the database past the siren's window" do
      hot_frame(received_at: 20.minutes.ago)
      expect(orders).to eq("OPEN_VALVE" => 4)

      ActuatorCommand.find_each { |order| order.update_columns(status: :confirmed) } # клапан Королева вже забрала
      next_hot_frame

      expect(orders).to eq("ACTIVATE_SIREN" => 1, "OPEN_VALVE" => 4)
      expect(EwsAlert.where(message_key: "emergency_response_too_late").count).to eq(1)
      expect(AlertNotificationWorker).to have_received(:perform_async).with(tree.ews_alerts.alert_type_fire_detected.sole.id).once
    end

    it "is made by the next hot frame when the database fell between the alert and the orders" do
      allow(Actuator).to receive(:joins).and_raise(ActiveRecord::ConnectionFailed, "server closed the connection")
      expect { hot_frame }.to raise_error(ActiveRecord::ConnectionFailed)
      expect(tree.ews_alerts.alert_type_fire_detected.count).to eq(1)

      allow(Actuator).to receive(:joins).and_call_original
      travel(1.minute) { hot_frame } # обірваний протокол тиші не ставить

      expect(orders).to eq("ACTIVATE_SIREN" => 1, "OPEN_VALVE" => 4)
    end

    it "is made by the next hot frame when the orders themselves were not written — and a human hears of it" do
      allow(SilkenNet::SentryReport).to receive(:capture)
      allow(ActuatorCommand).to receive(:insert_all).and_raise(ActiveRecord::StatementInvalid, "boom")
      hot_frame
      expect(SilkenNet::SentryReport).to have_received(:capture).twice # сирена й клапан

      allow(ActuatorCommand).to receive(:insert_all).and_call_original
      next_hot_frame

      expect(orders).to eq("ACTIVATE_SIREN" => 1, "OPEN_VALVE" => 4)
    end

    it "is made by the next hot frame once the gateway that was silent is heard again" do
      gateway.update_columns(last_seen_at: 3.hours.ago)
      hot_frame
      expect(ActuatorCommand.count).to eq(0)

      gateway.update_columns(last_seen_at: Time.current)
      next_hot_frame

      expect(orders).to eq("ACTIVATE_SIREN" => 1, "OPEN_VALVE" => 4)
    end

    # Тиша типу (5 хв) ковтала й той свіжий кадр, що приходив за хвилину після спізнілого.
    it "does not wait out the five-minute silence while steps are left" do
      hot_frame(received_at: 20.minutes.ago)
      travel(1.minute) { hot_frame }

      expect(orders).to include("ACTIVATE_SIREN" => 1)
    end

    it "does not wait it out after a duplicate frame that could not make the steps either" do
      gateway.update_columns(last_seen_at: 3.hours.ago)
      hot_frame
      next_hot_frame
      expect(ActuatorCommand.count).to eq(0)

      gateway.update_columns(last_seen_at: Time.current)
      travel(7.minutes) { hot_frame }

      expect(orders).to eq("ACTIVATE_SIREN" => 1, "OPEN_VALVE" => 4)
    end

    # Тиша, поставлена після протоколу, стерегла б тип, за яким уже немає відкритої тривоги: дерево горить далі й мовчить.
    { "unnumbered frames" => [ nil, nil ], "numbered frames" => [ [ 0, 7 ], [ 0, 8 ] ] }.each do |kind, (first, second)|
      it "leaves no silence behind an alert that a person closed while the steps were being made (#{kind})" do
        closings = 1
        allow(EmergencyResponseService).to receive(:call).and_wrap_original do |respond, alert, **since|
          respond.call(alert, **since)
          EwsAlert.find(alert.id).resolve!(user: create(:user, :forester)) if (closings -= 1) >= 0
        end

        hot_frame(frame: first)
        travel(1.minute) { hot_frame(frame: second) }

        expect(tree.ews_alerts.alert_type_fire_detected.order(:id).pluck(:status)).to eq(%w[resolved active])
      end
    end

    # Шлюз озвався, але першим доходить батч, прийнятий ще до тривоги: вікно лічиться від молодшої з двох подій.
    it "is not judged by a frame older than the alert itself" do
      gateway.update_columns(last_seen_at: 3.hours.ago)
      hot_frame

      gateway.update_columns(last_seen_at: Time.current)
      travel(6.minutes) { hot_frame(received_at: 40.minutes.ago) }

      expect(orders).to eq("ACTIVATE_SIREN" => 1, "OPEN_VALVE" => 4)
      expect(EwsAlert.where(message_key: "emergency_response_too_late")).to be_empty
    end

    # Два кадри одного дерева з різних батчів ідуть двома потоками: другий тримає копію тривоги, прочитану ДО кроку.
    it "is made once by two frames that raced each other" do
      hot_frame
      fire = tree.ews_alerts.alert_type_fire_detected.sole
      fire.update_columns(message_params: fire.message_params.except("answered"))
      ActuatorCommand.delete_all
      racers = Array.new(2) { EwsAlert.find(fire.id) }

      racers.each do |stale|
        EmergencyResponseService.call(stale)
        ActuatorCommand.find_each { |order| order.update_columns(status: :confirmed) } # Королева забрала між ними
      end

      expect(orders).to eq("ACTIVATE_SIREN" => 1, "OPEN_VALVE" => 4)
    end

    # Обрив між наказами й COMMIT: у базі кроку немає, а копія в памʼяті вже казала «зроблено» — і наступний крок
    # записував її перелік цілим.
    it "is not taken for made when its transaction rolled back" do
      allow(SilkenNet::SentryReport).to receive(:capture)
      falls = 1
      allow(ActuatorCommand).to receive(:insert_all).and_wrap_original do |original, orders|
        original.call(orders)
        raise ActiveRecord::StatementInvalid, "обрив на COMMIT" if (falls -= 1) >= 0
      end
      hot_frame
      expect(orders).to eq("OPEN_VALVE" => 4)

      next_hot_frame

      expect(orders).to eq("ACTIVATE_SIREN" => 1, "OPEN_VALVE" => 4)
    end

    # Біля клапана на обслуговуванні може стояти людина: лист каже, що нинішня тривога наказу не повторить, і так воно й є.
    it "is left to the human when the gateway was under maintenance" do
      gateway.update_columns(state: Gateway.states[:maintenance])
      hot_frame

      gateway.update_columns(state: Gateway.states[:active])
      expect { next_hot_frame }.not_to change(ActuatorCommand, :count)
    end

    # Сирени в кластері немає зовсім: добирати нічого, і закритий людиною слід наступний кадр не вертає.
    it "is not asked for again when the cluster has no such hardware at all" do
      Actuator.device_type_fire_siren.destroy_all
      hot_frame
      EwsAlert.find_by!(message_key: "emergency_response_no_actuator").resolve!

      next_hot_frame

      expect(EwsAlert.unresolved.where(message_key: "emergency_response_no_actuator")).to be_empty
    end

    it "is not made twice: what the Queen has already taken stays taken" do
      hot_frame
      ActuatorCommand.find_each { |order| order.update_columns(status: :confirmed) }

      expect { next_hot_frame }.not_to change(ActuatorCommand, :count)
    end
  end

  describe "ActuatorCommand lifecycle" do
    let!(:gateway) { create(:gateway, :online, cluster: cluster) }
    let!(:actuator) { create(:actuator, :water_valve, gateway: gateway) }

    it "auto-assigns idempotency token on create" do
      cmd = create(:actuator_command, actuator: actuator, expires_at: 30.minutes.from_now)
      expect(cmd.idempotency_token).to be_present
      expect(cmd.idempotency_token).to match(/\A[0-9a-f-]{36}\z/)
    end

    it "denormalizes organization_id from actuator chain" do
      cmd = create(:actuator_command, actuator: actuator, expires_at: 30.minutes.from_now)
      expect(cmd.organization_id).to eq(organization.id)
    end

    it "auto-sets override priority for STOP commands" do
      cmd = build(:actuator_command, actuator: actuator, command_payload: "STOP",
                                     priority: :low, expires_at: 30.minutes.from_now)
      cmd.valid?
      expect(cmd.priority).to eq("override")
    end

    it "auto-sets override priority for EMERGENCY_SHUTDOWN" do
      cmd = build(:actuator_command, actuator: actuator, command_payload: "EMERGENCY_SHUTDOWN",
                                     priority: :low, expires_at: 30.minutes.from_now)
      cmd.valid?
      expect(cmd.priority).to eq("override")
    end

    it "cancels pending commands on override" do
      pending_cmd = create(:actuator_command, actuator: actuator, status: :issued,
                                              expires_at: 30.minutes.from_now)
      expect(pending_cmd.status).to eq("issued")

      _override_cmd = create(:actuator_command, actuator: actuator, command_payload: "STOP",
                                                duration_seconds: 10, expires_at: 30.minutes.from_now)

      pending_cmd.reload
      expect(pending_cmd.status).to eq("failed")
      expect(pending_cmd.error_message).to include("override")
    end

    it "validates duration within safety envelope" do
      actuator.update!(max_active_duration_s: 120)
      cmd = build(:actuator_command, actuator: actuator, duration_seconds: 300,
                                     expires_at: 30.minutes.from_now)
      expect(cmd).not_to be_valid
      expect(cmd.errors[:duration_seconds]).to be_present
    end
  end

  describe "Actuator state management" do
    let!(:gateway) { create(:gateway, :online, cluster: cluster) }
    let!(:actuator) { create(:actuator, :water_valve, gateway: gateway) }

    it "marks actuator active and updates gateway pulse" do
      actuator.mark_active!
      expect(actuator.reload.state).to eq("active")
      expect(actuator.last_activated_at).to be_present
    end

    it "returns to idle state" do
      actuator.mark_active!
      actuator.mark_idle!
      expect(actuator.reload.state).to eq("idle")
    end

    it "creates system fault alert on require_maintenance!" do
      expect { actuator.require_maintenance!("CoAP timeout") }
        .to change(EwsAlert, :count).by(1)

      expect(actuator.reload.state).to eq("maintenance_needed")
      alert = EwsAlert.last
      # [SLASH-1 2026-09-04] Клас атрибуції: відмова актуатора є ЗАЛІЗНОЮ, тож
      # їде `hardware_fault`, а подію далі несе `message_key`.
      expect(alert.alert_type).to eq("hardware_fault")
      expect(alert.message).to include("CoAP timeout")
    end

    it "checks ready_for_deployment? correctly" do
      expect(actuator.ready_for_deployment?).to be true

      actuator.mark_active!
      expect(actuator.ready_for_deployment?).to be false
    end
  end
end
