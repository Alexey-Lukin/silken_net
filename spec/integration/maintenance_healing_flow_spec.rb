# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Maintenance and ecosystem healing flow" do
  let(:organization) { create(:organization) }
  let(:cluster) { create(:cluster, organization: organization) }
  let(:tree_family) { create(:tree_family) }
  let(:admin) { create(:user, :admin, organization: organization) }

  before do
    silence_broadcasts!(:tree_map)
    allow(AlertNotificationWorker).to receive(:perform_async)
    allow(EmergencyResponseService).to receive_messages(call: nil, unfinished?: false)
  end

  describe "MaintenanceRecord triggers EcosystemHealingWorker" do
    let!(:tree) { create(:tree, cluster: cluster, tree_family: tree_family) }

    it "enqueues EcosystemHealingWorker on creation" do
      record = create(:maintenance_record, user: admin, maintainable: tree)
      expect(EcosystemHealingWorker.jobs.size).to eq(1)
      expect(EcosystemHealingWorker.jobs.first["args"]).to eq([ record.id ])
    end

    it "marks tree as removed on decommissioning" do
      record = create(:maintenance_record, user: admin, maintainable: tree,
                                           action_type: :decommissioning)
      EcosystemHealingWorker.new.perform(record.id)

      expect(tree.reload.status).to eq("removed")
    end

    # Те саме правкою: тривогу вписали в уже поданий запис — її закрито, як і під час подання. Правив
    # сам автор, тож під закриттям — він.
    it "heals an edited record the way it heals a created one" do
      alert = create(:ews_alert, cluster: cluster, tree: tree, status: :active)
      record = create(:maintenance_record, user: admin, maintainable: tree, action_type: :inspection)
      EcosystemHealingWorker.clear

      record.ews_alert = alert
      record.record_editor(admin)
      record.save!
      EcosystemHealingWorker.drain

      expect(alert.reload.status).to eq("resolved")
      expect(alert.resolver).to eq(admin)
    end

    # Дату вписали хибну: пожежі, пізнішої за візит, запис не закриває. Виправлений час — новий вхід, і
    # питання ставлять знову; доти правка дати нічого не запускала, і тривога лишалась активною.
    it "asks again once a mistyped visit time is corrected" do
      fire = create(:ews_alert, :fire, cluster: cluster, tree: tree, created_at: 3.hours.ago)
      record = create(:maintenance_record, user: admin, maintainable: tree, ews_alert: fire, performed_at: 2.days.ago)
      EcosystemHealingWorker.drain
      expect(fire.reload.status).to eq("active")

      record.performed_at = 1.hour.ago
      record.record_editor(admin)
      record.save!
      EcosystemHealingWorker.drain

      expect(fire.reload.status).to eq("resolved")
    end

    # 🔴 Лісник приїхав на перегрів, а вписав номер пожежі: її закрито «Відновлено обслуговуванням». Виправлений
    # номер закривав і перегрів, а пожежа так і лишалась закритою — у списку активних її вже не було.
    describe "an alert closed by a mistake the edit takes back" do
      let(:visit_time) { 1.hour.ago }
      let!(:fire) { create(:ews_alert, :fire, cluster: cluster, tree: tree, created_at: 3.hours.ago) }
      let!(:overheat) { create(:ews_alert, cluster: cluster, tree: tree, alert_type: :hardware_fault) }
      let!(:record) do
        create(:maintenance_record, user: admin, maintainable: tree, ews_alert: fire, performed_at: visit_time)
          .tap { EcosystemHealingWorker.drain }
      end

      # Валідатори фото питають вкладення на кожному збереженні: кілька правок в одному прикладі детектор
      # читає як N+1. Воркер — уже під ним.
      def correct(**attributes)
        Prosopite.pause do
          record.reload.assign_attributes(attributes)
          record.record_editor(admin)
          record.save!
        end
        EcosystemHealingWorker.drain
      end

      it "opens it again once the number is corrected, and closes the right one" do
        expect(fire.reload.status).to eq("resolved")

        correct(ews_alert: overheat)

        expect(fire.reload).to have_attributes(status: "active", resolved_at: nil, resolver: nil)
        expect(overheat.reload.status).to eq("resolved")
      end

      it "opens it again once the visit turns out to be older than the fire" do
        correct(performed_at: 1.day.ago)

        expect(fire.reload.status).to eq("active")
      end

      it "keeps it closed through an edit that leaves the reason standing" do
        correct(performed_at: 2.hours.ago)

        expect(fire.reload.status).to eq("resolved")
      end

      it "does not touch a closing that a person made since" do
        correct(ews_alert: overheat)
        fire.reload.resolve!(user: admin, notes: "Looked at the site, no fire.")

        correct(performed_at: 2.hours.ago)

        expect(fire.reload).to have_attributes(status: "resolved", resolver: admin)
      end

      # Унікальність двох активних про те саме не пустить — і відкотила б разом із собою закриття правильної.
      it "leaves it closed when a newer alert already says the same, and still closes the right one" do
        newer = create(:ews_alert, :fire, cluster: cluster, tree: tree)

        correct(ews_alert: overheat)

        expect(newer.reload.status).to eq("active")
        expect(fire.reload.status).to eq("resolved")
        expect(overheat.reload.status).to eq("resolved")
      end

      # Те саме, коли новішу вписали в сам запис: він пояснює обидві. Зцілення перепитує на кожній правці, і
      # вдруге новіша вже закрита — судити за самим «активна» означало б відкрити стару.
      it "leaves it closed when the corrected number is that newer alert, however often it is asked" do
        newer = create(:ews_alert, :fire, cluster: cluster, tree: tree, created_at: 2.hours.ago)

        correct(ews_alert: newer)
        expect(newer.reload.status).to eq("resolved")
        expect(fire.reload.status).to eq("resolved")

        correct(performed_at: 30.minutes.ago)
        expect(fire.reload.status).to eq("resolved")
      end

      # Навпаки не читається: запис про давнішу пожежу про новішу не каже нічого, а закрив її він.
      it "opens the newer one again once the record turns out to be about the older" do
        older = create(:ews_alert, :fire, cluster: cluster, tree: tree, status: :resolved, created_at: 1.day.ago)

        correct(ews_alert: older, performed_at: 5.hours.ago)

        expect(fire.reload.status).to eq("active")
      end

      # ⚖️ [E.20, делеговано founder-ом 2026-12-25] Про нову критичну тривогу власникові йде лист, а про цю, знову чинну, поза
      # екраном не дізнавався ніхто. Шлях справжній, до самого листа.
      describe "the letter about it" do
        include ActiveJob::TestHelper

        let(:open_again) { [ [ organization.billing_email ], a_string_including("open again", "Fire Detected", cluster.name) ] }

        before do
          allow(AlertNotificationWorker).to receive(:perform_async).and_call_original
          ActionMailer::Base.deliveries.clear
        end

        def letters
          perform_enqueued_jobs { AlertNotificationWorker.drain }
          ActionMailer::Base.deliveries.map { |letter| [ letter.to, letter.subject ] }
        end

        it "goes to the organization's address, and calls no siren" do
          correct(ews_alert: overheat)

          expect(letters).to match([ open_again ])
          expect(EmergencyResponseService).not_to have_received(:call)
        end

        # Закриття листа не шле, тож сказане першим — «знову відкрита» — лишається правдою.
        it "goes once, however often the same record is corrected back and forth" do
          correct(ews_alert: overheat)
          correct(ews_alert: fire)
          correct(ews_alert: overheat)

          expect(fire.reload.status).to eq("active")
          expect(letters).to match([ open_again ])
        end

        it "is not written for an alert below critical" do
          expect { correct(ews_alert: overheat) }.to change(AlertNotificationWorker.jobs, :size).by(1) # ліхтар: пожежа

          expect { correct(ews_alert: fire) }.not_to change(AlertNotificationWorker.jobs, :size)
          expect(overheat.reload.status).to eq("active")
        end

        # Тривога вже відкрита, а постановки Redis не взяв: лист доносить той самий свіп, що й про нову.
        it "is carried by the sweep when Redis refuses it" do
          allow(AlertNotificationWorker).to receive(:perform_async).and_raise(RedisClient::CannotConnectError, "redis down")
          expect { correct(ews_alert: overheat) }.to raise_error(RedisClient::CannotConnectError)
          expect(fire.reload.status).to eq("active")

          allow(AlertNotificationWorker).to receive(:perform_async).and_call_original
          expect { AlertNotificationSweepWorker.new.perform }.not_to change(AlertNotificationWorker.jobs, :size) # ще в запасі
          travel(AlertNotificationSweepWorker::GRACE + 1.minute) { AlertNotificationSweepWorker.new.perform }

          expect(letters).to match([ open_again ])
        end
      end
    end

    # Хто саме вписав тривогу, запис не памʼятає: імʼя автора під закриттям було б здогадом.
    it "signs the closing with nobody's name once someone else edited the record" do
      forester = create(:user, :forester, organization: organization)
      alert = create(:ews_alert, cluster: cluster, tree: tree, status: :active)
      record = create(:maintenance_record, user: forester, maintainable: tree)

      record.ews_alert = alert
      record.record_editor(admin)
      record.save!
      EcosystemHealingWorker.new.perform(record.id)

      expect(alert.reload.status).to eq("resolved")
      expect(alert.resolver).to be_nil
      expect(alert.resolution_log.last["params"]["record_id"]).to eq(record.id)
    end

    # Без імені — не означає «закрила машина»: стану запис не міняє, тож без доби паузи наступний слабкий пульс
    # вертав би щойно закриту тривогу новим листом.
    it "gives the nameless closing the same day of quiet as one with a name" do
      gateway = create(:gateway, cluster: cluster)
      weak_pulse = lambda do
        GatewayTelemetryWorker.new.perform(gateway.uid, { "uptime_min" => 5310, "cifo_fill" => 12, "cellular_signal_csq" => 3 })
      end
      weak_pulse.call
      alert = EwsAlert.find_by!(message_key: "gateway_weak_signal")
      record = create(:maintenance_record, user: create(:user, :forester, organization: organization), maintainable: gateway)

      record.ews_alert = alert
      record.record_editor(admin)
      record.save!
      EcosystemHealingWorker.new.perform(record.id)
      expect(alert.reload).to have_attributes(status: "resolved", resolver: nil)

      expect { weak_pulse.call }.not_to change(EwsAlert, :count)
      travel_to(25.hours.from_now) { expect { weak_pulse.call }.to change(EwsAlert, :count).by(1) }
    end

    it "resolves associated EWS alert" do
      alert = create(:ews_alert, cluster: cluster, tree: tree, status: :active)
      record = create(:maintenance_record, user: admin, maintainable: tree,
                                           ews_alert: alert)
      EcosystemHealingWorker.new.perform(record.id)

      alert.reload
      expect(alert.status).to eq("resolved")
      expect(alert.resolved_at).to be_present
    end
  end

  describe "EWS alert resolution clears silence filter" do
    let!(:tree) { create(:tree, cluster: cluster, tree_family: tree_family) }

    it "clears cache silence key on alert resolution" do
      # Create a fire alert with silence filter
      log = create(:telemetry_log, tree: tree, temperature_c: 70,
                                   bio_status: :homeostasis, voltage_mv: 3500,
                                   acoustic_events: 0, z_value: 25.0)
      AlertDispatchService.analyze_and_trigger!(log)

      alert = EwsAlert.last
      silence_key = "ews_silence:#{tree.id}:fire_detected"
      expect(Rails.cache.exist?(silence_key)).to be true

      # Resolve the alert
      alert.resolve!(user: admin, notes: "Fire extinguished")
      expect(Rails.cache.exist?(silence_key)).to be false

      # Now a new fire alert can be created
      log2 = create(:telemetry_log, tree: tree, temperature_c: 72,
                                    bio_status: :homeostasis, voltage_mv: 3500,
                                    acoustic_events: 0, z_value: 25.0)
      expect { AlertDispatchService.analyze_and_trigger!(log2) }
        .to change(EwsAlert, :count).by(1)
    end
  end

  describe "MaintenanceRecord validations" do
    let!(:tree) { create(:tree, cluster: cluster, tree_family: tree_family) }

    it "requires photos for repair actions" do
      record = build(:maintenance_record, :repair, user: admin, maintainable: tree)
      expect(record).not_to be_valid
      expect(record.errors[:photos]).to be_present
    end

    it "requires photos for installation actions" do
      record = build(:maintenance_record, :installation, user: admin, maintainable: tree)
      expect(record).not_to be_valid
      expect(record.errors[:photos]).to be_present
    end

    it "does not require photos for inspection actions" do
      record = build(:maintenance_record, user: admin, maintainable: tree,
                                          action_type: :inspection)
      expect(record).to be_valid
    end

    it "calculates total cost correctly" do
      record = build(:maintenance_record, :with_cost, user: admin, maintainable: tree)
      # labor_hours: 2.5 * $50/hr = $125 + parts_cost: $150 = $275
      expect(record.total_cost).to eq(275.0)
    end

    it "validates performed_at is not in the future" do
      record = build(:maintenance_record, user: admin, maintainable: tree,
                                          performed_at: 1.day.from_now)
      expect(record).not_to be_valid
      expect(record.errors[:performed_at]).to be_present
    end
  end

  describe "Actuator repair via EcosystemHealingWorker" do
    let!(:gateway) { create(:gateway, :online, cluster: cluster) }
    let!(:actuator) { create(:actuator, gateway: gateway, state: :maintenance_needed) }

    it "resets actuator to idle on repair record" do
      record = create(:maintenance_record, :repair, user: admin,
                                           maintainable: actuator,
                                           photos: [
                                             fixture_file_upload("spec/fixtures/files/test_photo.jpg", "image/jpeg")
                                           ])
      EcosystemHealingWorker.new.perform(record.id)

      expect(actuator.reload.state).to eq("idle")
    end
  end
end
