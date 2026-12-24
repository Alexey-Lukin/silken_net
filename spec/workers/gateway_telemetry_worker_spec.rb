# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

# [ARCH.54 Шар 1] Споживач пульсу Королеви: stats приходить з ПІДПИСАНОГО
# health-блоку QATT-v2 (UnpackTelemetryWorker#enqueue_envelope_health) —
# стара DID=0-милиця з voltage/temp вбита; напруги/температури v2 не несе
# (Королева без ADC — колонки лишаються nil до заліза).
RSpec.describe GatewayTelemetryWorker, type: :worker do
  let(:cluster) { create(:cluster) }
  let(:gateway) { create(:gateway, cluster: cluster) }

  let(:valid_stats) do
    {
      "uptime_min" => 5310,
      "cifo_fill" => 12,
      "lora_rx_drops" => 0,
      "coap_fail_count" => 0,
      "cellular_signal_csq" => 15,
      "flags" => 0,
      "ip_address" => "10.0.0.42"
    }
  end

  before do
    allow(Turbo::StreamsChannel).to receive(:broadcast_replace_to)
  end

  describe "#perform" do
    it "logs the gateway uid and re-raises a StandardError raised after the gateway is loaded" do
      allow_any_instance_of(described_class).to receive(:check_system_health).and_raise(StandardError, "boom")

      allow(Rails.logger).to receive(:error).with(a_string_including(gateway.uid))

      expect {
        described_class.new.perform(gateway.uid, valid_stats)
      }.to raise_error(StandardError, "boom")

      expect(Rails.logger).to have_received(:error).with(a_string_including(gateway.uid))
    end

    it "creates a GatewayTelemetryLog pulse record" do
      expect {
        described_class.new.perform(gateway.uid, valid_stats)
      }.to change(GatewayTelemetryLog, :count).by(1)

      log = GatewayTelemetryLog.last
      expect(log.uptime_min).to eq(5310)
      expect(log.cifo_fill).to eq(12)
      expect(log.lora_rx_drops).to eq(0)
      expect(log.coap_fail_count).to eq(0)
      expect(log.cellular_signal_csq).to eq(15)
      expect(log.health_flags).to eq(0)
      # v2-пульс напруги не несе — чесний nil, не фальшивий нуль
      expect(log.voltage_mv).to be_nil
      expect(log.temperature_c).to be_nil
    end

    it "updates gateway last_seen_at and IP (без voltage — нема ADC)" do
      freeze_time do
        described_class.new.perform(gateway.uid, valid_stats)

        gateway.reload
        expect(gateway.ip_address).to eq("10.0.0.42")
        expect(gateway.last_seen_at).to be_within(1.second).of(Time.current)
        expect(gateway.latest_voltage_mv).to be_nil
      end
    end

    # [ARCH.59 лік 2] Живість штампується моментом ПРИЙОМУ конверта, не виконання джоби.
    it "stamps last_seen_at and dates the pulse row with the envelope's receive moment" do
      received = 4.minutes.ago.utc.change(usec: 0)
      gateway.update_columns(last_seen_at: 1.hour.ago)

      described_class.new.perform(gateway.uid, valid_stats, received.iso8601)

      expect(gateway.reload.last_seen_at).to be_within(1.second).of(received)
      expect(GatewayTelemetryLog.last.created_at).to eq(received)
    end

    # Пульс стає в чергу раніше, ніж батч доходить до `heard!`, і сусідній тред устигає першим. Голий штамп зсунув би
    # «останній голос» кластера, і кінця закритій людиною мовчанці вже не дописав би ніхто — далі повістки на весь кластер.
    it "speaks for the Queen as the batch does: ends the closed silence of the cluster and returns her to service" do
      dead = create(:gateway, cluster: cluster, last_seen_at: 5.days.ago)
      closed = create(:ews_alert, cluster: cluster, tree: nil, alert_type: :queen_offline, message_key: "queen_silent",
                                  message_params: { uid: dead.uid }, status: :resolved, resolved_at: 4.days.ago,
                                  resolver: create(:user, :forester))
      gateway.update_columns(last_seen_at: 6.days.ago, state: Gateway.states[:faulty])
      received = 1.minute.ago.floor

      described_class.new.perform(gateway.uid, valid_stats, received.utc.iso8601(6))
      gateway.reload.heard!(at: received)

      expect(closed.reload.message_params["cluster_heard_at"]).to eq(received.utc.iso8601)
      expect(gateway.reload.state).to eq("idle")
    end

    it "falls back to now on a malformed receive moment" do
      gateway.update_columns(last_seen_at: 1.hour.ago)

      freeze_time do
        described_class.new.perform(gateway.uid, valid_stats, "not-a-time")

        expect(gateway.reload.last_seen_at).to be_within(1.second).of(Time.current)
      end
    end

    it "accepts nil csq (модем не відповів — сентинель 0xFF на дроті)" do
      stats = valid_stats.merge("cellular_signal_csq" => nil)

      expect {
        described_class.new.perform(gateway.uid, stats)
      }.to change(GatewayTelemetryLog, :count).by(1)

      expect(GatewayTelemetryLog.last.cellular_signal_csq).to be_nil
    end

    context "with critical pulse" do
      it "creates EwsAlert for weak signal" do
        stats = valid_stats.merge("cellular_signal_csq" => 2)

        expect {
          described_class.new.perform(gateway.uid, stats)
        }.to change(EwsAlert, :count).by(1)

        alert = EwsAlert.last
        expect(alert.severity).to eq("critical")
        I18n.with_locale(:uk) { expect(alert.message).to include("Слабкий сигнал") }
      end

      it "creates EwsAlert for degraded uplink (coap_fail_count ≥ поріг)" do
        stats = valid_stats.merge("uptime_min" => 600, "coap_fail_count" => 12)

        expect {
          described_class.new.perform(gateway.uid, stats)
        }.to change(EwsAlert, :count).by(1)

        I18n.with_locale(:uk) { expect(EwsAlert.last.message).to include("12 провалених", "за останню добу") }
      end

      # 🔴 Лічильник прошивки лише росте, тож сума за аптайм тримала критичну тривогу до ребута; а приріст між двома
      # пульсами дублював «Королева мовчить» і мовчав про канал, що губить кожен другий флаш. Судимо добу.
      describe "провали флашу рахуються за добу" do
        let(:degraded) { EwsAlert.where(message_key: "gateway_uplink_degraded") }
        let(:now) { Time.current.floor(6) }
        let(:forester) { create(:user, :forester) }

        # `hour` — година історії; boot триває вже сьому добу, якщо не сказано інакше.
        def pulse(hour, failures, uptime: 7.days + hour.hours, **overrides)
          stats = valid_stats.merge("uptime_min" => uptime.in_minutes.to_i, "coap_fail_count" => failures,
                                    **overrides.stringify_keys)
          described_class.new.perform(gateway.uid, stats, (now - 100.hours + hour.hours).utc.iso8601(6))
        end

        it "канал, що губить флаш щогодини, дістає тривогу, щойно набігло десять, — і лише одну" do
          (0..30).each { |hour| pulse(hour, hour) }

          expect(degraded.sole.message_params).to include("uid" => gateway.uid, "fail_count" => 10)
        end

        it "давні провали того самого boot тривоги не дають" do
          pulse(0, 200)

          expect { pulse(1, 200) }.not_to change(EwsAlert, :count)
        end

        # Десять провалів поспіль прошивка набирає за півтори години мовчанки — про неї вже сказав сторож Королеви.
        it "довгого обриву вдруге не повторює — ні щойно по ньому, ні решту доби" do
          pulse(0, 0)
          silence = create(:ews_alert, cluster: cluster, tree: nil, severity: :critical, alert_type: :queen_offline,
                                       message_key: "queen_silent", message_params: { uid: gateway.uid })
          silence.update!(status: :resolved, resolved_at: now - 100.hours + 3.hours)

          pulse(3, 11)
          pulse(20, 11)

          expect(degraded).to be_empty
        end

        it "обрив сусідки про цю Королеву не каже нічого" do
          create(:ews_alert, cluster: cluster, tree: nil, severity: :critical, alert_type: :queen_offline,
                             message_key: "queen_silent", message_params: { uid: "SNET-Q-0000BEEF" })
          pulse(0, 0)

          expect { pulse(5, 12) }.to change(degraded, :count).by(1)
        end

        # Закрити тривогу — не полагодити канал, але й не привід слати лист щогодини.
        it "закрита людиною вертається за добу, а не наступним пульсом" do
          (0..10).each { |hour| pulse(hour, hour) }
          degraded.sole.resolve!(user: forester)
          degraded.sole.update!(resolved_at: now - 100.hours + 10.5.hours)

          (11..34).each { |hour| pulse(hour, hour) }
          expect(degraded.unresolved).to be_empty

          pulse(35, 35)
          expect(degraded.unresolved.count).to eq(1)
        end

        it "після ребуту рахує від нуля" do
          pulse(0, 200)

          expect { pulse(1, 11, uptime: 50.minutes) }.to change(degraded, :count).by(1)
          expect(degraded.sole.message_params["fail_count"]).to eq(11)
        end

        describe "машинне закриття" do
          before do
            pulse(0, 0)
            pulse(5, 12)
          end

          def quiet_pulses(hours) = hours.each { |hour| pulse(hour, 12) }

          it "настає за добу без провалів, лишаючи resolved_by NULL" do
            quiet_pulses(6..27)
            expect(degraded.sole.status).to eq("active")

            quiet_pulses(28..28)

            expect(degraded.sole).to have_attributes(status: "resolved", resolved_by: nil)
            expect(degraded.sole.resolution_log.last).to include("key" => "gateway_uplink_recovered")
            expect(degraded.sole.resolution_log.last["params"]).to include("fail_count" => 0)
          end

          # Нова хвиля після машинного закриття — нова подія: паузи вона не має.
          it "не затуляє наступної хвилі" do
            quiet_pulses(6..30)

            expect { pulse(31, 24) }.to change { degraded.unresolved.count }.from(0).to(1)
          end

          it "тривогу іншої Королеви того самого кластера не чіпає" do
            other = create(:ews_alert, cluster: cluster, tree: nil, alert_type: :comms_fault, severity: :critical,
                                       message_key: "gateway_uplink_degraded", message_params: { uid: "SNET-Q-0000BEEF" })
            quiet_pulses(6..30)

            expect(other.reload.status).to eq("active")
          end

          # 🔴 Беклог: здоровий старіший пульс, оброблений після новішого, закривав тривогу, яку новіший підняв.
          it "не йде за пульсом, старішим за вже записаний" do
            quiet_pulses(6..29)
            degraded.sole.update!(status: :active, resolved_at: nil)
            pulse(31, 24)

            pulse(30, 12)

            expect(degraded.sole.status).to eq("active")
          end
        end

        # Ретрай того самого пульсу (Redis упав після коміту) не сміє прочитати попереднім себе самого.
        it "ретрай того самого пульсу тривоги не закриває й не множить" do
          pulse(0, 0)
          2.times { pulse(5, 12) }

          expect(degraded.sole.status).to eq("active")
        end

        # Провали видно цілу добу, тож без умови «ще не сказано» стояча тривога ховала б кволу антену — причину.
        it "стояча тривога про канал слабкого сигналу не ковтає" do
          pulse(0, 0)

          pulse(5, 12, cellular_signal_csq: 2)
          expect(EwsAlert.unresolved.pluck(:message_key)).to eq(%w[gateway_uplink_degraded])

          pulse(6, 12, cellular_signal_csq: 2)
          expect(EwsAlert.unresolved.pluck(:message_key)).to contain_exactly("gateway_uplink_degraded", "gateway_weak_signal")
        end
      end

      # Квола антена — стан: закриття («антену замовлено») його не міняє, тож наступний пульс вертав би тривогу з новим
      # листом. А полагоджену антену тривога не сміє пережити: стояча ковтала б наступне падіння.
      describe "слабкий сигнал — стан, а не подія" do
        let(:weak) { EwsAlert.where(message_key: "gateway_weak_signal") }
        let(:start) { 200.hours.ago.floor(6) }

        def pulse(hour, csq) = described_class.new.perform(gateway.uid, valid_stats.merge("cellular_signal_csq" => csq),
                                                           (start + hour.hours).utc.iso8601(6))

        def close_at(hour)
          weak.sole.resolve!(user: create(:user, :forester))
          weak.sole.update!(resolved_at: start + hour.hours)
        end

        it "закрита людиною вертається за добу, а не наступним пульсом" do
          pulse(0, 3)
          close_at(0.5)

          (1..24).each { |hour| pulse(hour, 3) }
          expect(weak.unresolved).to be_empty

          pulse(25, 3)
          expect(weak.unresolved.count).to eq(1)
        end

        it "за цілу добу виміряного доброго сигналу її закриває машина, і наступне падіння дістає власну тривогу" do
          pulse(0, 3)
          (1..23).each { |hour| pulse(hour, 20) }
          expect(weak.sole.status).to eq("active")

          (24..25).each { |hour| pulse(hour, 20) }
          expect(weak.sole).to have_attributes(status: "resolved", resolved_by: nil)
          expect(weak.sole.resolution_texts.join).to include(gateway.uid, "CSQ — 20")

          expect { pulse(26, 2) }.to change { weak.unresolved.count }.from(0).to(1)
        end

        # nil — модем не відповів, 99 — «невідомо» за 3GPP: про антену не каже ні те, ні те.
        { "модем раз не відповів" => nil, "модем раз сказав «невідомо»" => 99, "сигнал раз упав під поріг" => 4 }.each do |story, csq|
          it "#{story} — доба не закриває" do
            pulse(0, 3)
            (1..26).each { |hour| pulse(hour, hour == 12 ? csq : 20) }

            expect(weak.sole.status).to eq("active")
          end
        end

        it "один добрий пульс по довгій мовчанці нічого не спростовує" do
          pulse(0, 3)
          pulse(60, 20)

          expect(weak.sole.status).to eq("active")
        end

        # Беклог: здоровий старіший пульс, оброблений після новішого слабкого, про «зараз» не каже.
        it "не йде за пульсом, старішим за вже записаний" do
          pulse(0, 3)
          pulse(40, 3)
          (14..39).each { |hour| pulse(hour, 20) }

          expect(weak.sole.status).to eq("active")
        end

        it "тривогу іншої Королеви того самого кластера не закриває" do
          other = create(:ews_alert, cluster: cluster, tree: nil, alert_type: :comms_fault, severity: :critical,
                                     message_key: "gateway_weak_signal", message_params: { uid: "SNET-Q-0000BEEF", csq: 3 })
          (0..25).each { |hour| pulse(hour, 20) }

          expect(other.reload.status).to eq("active")
        end
      end

      # [SLASH-1 2026-09-04] Тип виводиться з ключа, і це НЕ косметика: клас атрибуції несе
      # `alert_type`, а не `message_key`, тож деградований uplink, чийого винуватця встановити
      # неможливо, мусить їхати власним типом, а не кошиком `system_fault`.
      it "деградований uplink дістає ВЛАСНИЙ тип [SLASH-1]" do
        stats = valid_stats.merge("uptime_min" => 600, "coap_fail_count" => 99)

        expect {
          described_class.new.perform(gateway.uid, stats)
        }.to change(EwsAlert, :count).by(1)

        alert = EwsAlert.last
        expect(alert.alert_type).to eq("comms_fault")
        expect(alert.message_key).to eq("gateway_uplink_degraded")
      end

      # [SLASH-1 2026-09-04] ДРУГИЙ канальний ключ у тому самому класі: збитий шлюз
      # не є недбалістю лісника, тож слабкий CSQ теж — і саме тому тип названо
      # КЛАСОМ, а не подією.
      it "слабкий CSQ їде тим самим класом каналу [SLASH-1]" do
        expect {
          described_class.new.perform(gateway.uid, valid_stats.merge("cellular_signal_csq" => 2))
        }.to change(EwsAlert, :count).by(1)

        alert = EwsAlert.last
        expect(alert.alert_type).to eq("comms_fault")
        expect(alert.message_key).to eq("gateway_weak_signal")
      end

      it "стоячий system_fault НЕ глушить алерт нового типу [SLASH-1]" do
        create(:ews_alert, cluster: cluster, tree: nil,
                           alert_type: :system_fault, severity: :critical,
                           message_key: "gateway_overheat", message_params: { uid: gateway.uid, temperature_c: 71 })

        expect {
          described_class.new.perform(gateway.uid, valid_stats.merge("uptime_min" => 600, "coap_fail_count" => 99))
        }.to change(EwsAlert, :count).by(1)

        expect(EwsAlert.last.alert_type).to eq("comms_fault")
      end

      it "не плодить дублікат тієї самої причини тієї самої Королеви (анти-спам)" do
        stats = valid_stats.merge("cellular_signal_csq" => 2)
        described_class.new.perform(gateway.uid, stats)

        expect {
          described_class.new.perform(gateway.uid, stats)
        }.not_to change(EwsAlert, :count)
      end

      # 🔴 [ARCH.54] Той самий клас, що вже лікували в `GatewayStalenessSweepWorker` і `HeliumSosWorker`: ключ,
      # вужчий за множину причин, глушить не дубль, а сусіда. Пін на СКЛАД, не на потужність.
      it "друга Королева того самого кластера дістає ВЛАСНУ тривогу з тієї самої причини" do
        weak = valid_stats.merge("cellular_signal_csq" => 2)
        other = create(:gateway, cluster: cluster)
        described_class.new.perform(other.uid, weak)

        expect { described_class.new.perform(gateway.uid, weak) }.to change(EwsAlert, :count).by(1)
        expect(EwsAlert.pluck(Arel.sql("message_params ->> 'uid'"))).to contain_exactly(gateway.uid, other.uid)
      end

      # Обидві причини мають один тип `comms_fault`, тож глушник по типу ховав провали флашу за кволою антеною.
      it "стоячий слабкий сигнал не ковтає провалів флашу тієї самої Королеви" do
        described_class.new.perform(gateway.uid, valid_stats.merge("uptime_min" => 540, "cellular_signal_csq" => 2))

        described_class.new.perform(gateway.uid, valid_stats.merge("uptime_min" => 600, "cellular_signal_csq" => 2,
                                                                   "coap_fail_count" => 12))

        expect(EwsAlert.unresolved.pluck(:message_key)).to contain_exactly("gateway_weak_signal", "gateway_uplink_degraded")
      end

      it "не глушиться стоячим tree-scoped system_fault (fraud/power-loss — чужий сигнал) [SLASH-1]" do
        tree = create(:tree, cluster: cluster)
        create(:ews_alert, cluster: cluster, tree: tree,
                           alert_type: :system_fault, severity: :critical,
                           message_key: "fraud_telemetry_detected", message_params: { target_date: "2026-03-14" })

        stats = valid_stats.merge("cellular_signal_csq" => 2)
        expect {
          described_class.new.perform(gateway.uid, stats)
        }.to change(EwsAlert, :count).by(1)

        expect(EwsAlert.last.tree_id).to be_nil
        expect(EwsAlert.last.message_key).to eq("gateway_weak_signal")
        I18n.with_locale(:uk) { expect(EwsAlert.last.message).to include("Слабкий сигнал") }
      end

      it "fallback-повідомлення для battery-critical (voltage поза thermal/signal-гілками; майбутній ADC-шлях)" do
        # Пульс v2 напруги не несе, але модель дозволяє legacy/ADC-рядки
        # (insert_all-ера): voltage-critical лог мусить дати чесний вердикт.
        log = gateway.gateway_telemetry_logs.create!(gateway_id: gateway.id, voltage_mv: 3000)
        key, = described_class.new.send(:health_message_key, gateway, log)
        expect(key).to eq("gateway_hardware_fault")
      end

      it "❄️-вердикт для замерзання (temperature_c < LOW_TEMPERATURE_THRESHOLD; межа розряду комірки, 02_05 §4а.5)" do
        log = gateway.gateway_telemetry_logs.create!(gateway_id: gateway.id, temperature_c: -25)
        key, = described_class.new.send(:health_message_key, gateway, log)
        expect(key).to eq("gateway_freezing")
      end

      it "🔥-вердикт для перегріву (temperature_c > OVERHEAT_THRESHOLD)" do
        log = gateway.gateway_telemetry_logs.create!(gateway_id: gateway.id, temperature_c: 70)
        key, = described_class.new.send(:health_message_key, gateway, log)
        expect(key).to eq("gateway_overheat")
      end

      # [FW.59] Пес/HardFault поклали Королеву — це збій НАШОГО коду, тож
      # кошик той самий, що в Солдатського `vm_error`.
      it "ребут через сторожового пса дістає firmware_fault, а не кошик оператора" do
        stats = valid_stats.merge("flags" => 0x80) # iwdg (4 << 5)

        expect {
          described_class.new.perform(gateway.uid, stats)
        }.to change(EwsAlert, :count).by(1)

        alert = EwsAlert.last
        expect(alert.alert_type).to eq("firmware_fault")
        expect(alert.message_key).to eq("gateway_reset_fault")
        expect(alert.message_params["cause"]).to eq("iwdg")
      end

      it "штатний power-on алерту НЕ піднімає (ребут ≠ збій)" do
        expect {
          described_class.new.perform(gateway.uid, valid_stats.merge("flags" => 0x20))
        }.not_to change(EwsAlert, :count)
      end

      # Причина ребуту стоїть увесь boot, тож без переходу закрита тривога верталась би кожним пульсом.
      it "закрита тривога про ребут не вертається наступним пульсом того самого boot" do
        pulse = lambda do |uptime_min, received_at|
          described_class.new.perform(gateway.uid, valid_stats.merge("uptime_min" => uptime_min, "flags" => 0x80),
                                      received_at.utc.iso8601(6))
        end
        pulse.call(20, 2.hours.ago)
        EwsAlert.last.resolve!

        expect { pulse.call(80, 1.hour.ago) }.not_to change(EwsAlert, :count)

        # Наступний укус пса — новий boot, тобто нова подія: пауза стану її б сховала.
        EwsAlert.last.update!(resolver: create(:user, :forester))
        expect { pulse.call(15, 1.minute.ago) }.to change(EwsAlert, :count).by(1)
      end

      # 🔴 ПОРЯДОК гілок є присудом, і цей приклад — його єдиний сторож: провали
      # флашу правдоподібно породжує сам збій прошивки, тож симптом над причиною
      # мовчки ховав би її.
      it "збій прошивки перебиває провали флашу (інакше симптом ховає причину)" do
        stats = valid_stats.merge("flags" => 0xC0, "coap_fail_count" => 99) # hardfault + провали флашу

        described_class.new.perform(gateway.uid, stats)

        alert = EwsAlert.last
        expect(alert.message_key).to eq("gateway_reset_fault")
        expect(alert.message_params["cause"]).to eq("hardfault")
      end

      it "no_signal (csq 99) не тригерить алерт (за специфікацією 3GPP)" do
        stats = valid_stats.merge("cellular_signal_csq" => 99)

        expect {
          described_class.new.perform(gateway.uid, stats)
        }.not_to change(EwsAlert, :count)
      end
    end

    context "with invalid stats (KENOSIS-гейт)" do
      it "rejects pulse without uptime_min" do
        stats = valid_stats.except("uptime_min")

        expect {
          described_class.new.perform(gateway.uid, stats)
        }.not_to change(GatewayTelemetryLog, :count)
      end

      it "rejects pulse without cifo_fill" do
        stats = valid_stats.except("cifo_fill")

        expect {
          described_class.new.perform(gateway.uid, stats)
        }.not_to change(GatewayTelemetryLog, :count)
      end

      it "rejects out-of-range csq (не 0-31/99)" do
        stats = valid_stats.merge("cellular_signal_csq" => 42)

        expect {
          described_class.new.perform(gateway.uid, stats)
        }.not_to change(GatewayTelemetryLog, :count)
      end
    end

    it "re-raises unexpected errors for Sidekiq retry (broad-rescue не ковтає)" do
      allow(Gateway).to receive(:find_by!).and_raise(ActiveRecord::ConnectionTimeoutError, "db hiccup")

      expect {
        described_class.new.perform(gateway.uid, valid_stats)
      }.to raise_error(ActiveRecord::ConnectionTimeoutError)
    end

    it "logs error for phantom gateway without raising" do
      expect {
        described_class.new.perform("SNET-Q-DEADBEEF", valid_stats)
      }.not_to change(GatewayTelemetryLog, :count)
    end
  end
end
