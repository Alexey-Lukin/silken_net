# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

RSpec.describe Gateway, type: :model do
  describe "UID validation" do
    it "normalizes UID to uppercase" do
      gateway = build(:gateway, uid: "snet-q-00000abc")
      gateway.valid?

      expect(gateway.uid).to eq("SNET-Q-00000ABC")
    end

    it "accepts valid hardware UID format" do
      gateway = build(:gateway, uid: "SNET-Q-1A2B3C4D")
      expect(gateway).to be_valid
    end

    it "rejects UID that does not match hardware format" do
      gateway = build(:gateway, uid: "INVALID-UID")
      expect(gateway).not_to be_valid
      expect(gateway.errors[:uid]).to be_present
    end

    it "rejects UID with wrong prefix" do
      gateway = build(:gateway, uid: "GW-00000001")
      expect(gateway).not_to be_valid
    end

    it "rejects UID with wrong length" do
      gateway = build(:gateway, uid: "SNET-Q-123")
      expect(gateway).not_to be_valid
    end
  end

  describe "#mark_seen!" do
    it "updates last_seen_at" do
      gateway = create(:gateway, last_seen_at: nil)

      gateway.mark_seen!
      gateway.reload

      expect(gateway.last_seen_at).to be_within(2.seconds).of(Time.current)
    end

    it "updates ip_address when provided" do
      gateway = create(:gateway, ip_address: "10.0.0.1")

      gateway.mark_seen!(new_ip: "10.0.0.2")
      gateway.reload

      expect(gateway.ip_address).to eq("10.0.0.2")
    end

    # Батч, що перечекав відмову бази, розпаковують через години після прийому, а свіжіші вже лягли.
    it "does not let the address and voltage of an older batch overwrite fresher ones" do
      gateway = create(:gateway, last_seen_at: nil)
      gateway.mark_seen!(new_ip: "10.0.0.2", voltage_mv: 4100, at: 1.minute.ago)

      gateway.mark_seen!(new_ip: "10.0.0.1", voltage_mv: 3300, at: 3.hours.ago)

      expect(gateway).to have_attributes(ip_address: "10.0.0.2", latest_voltage_mv: 4100)
      expect(gateway.reload).to have_attributes(ip_address: "10.0.0.2", latest_voltage_mv: 4100)
    end

    it "updates latest_voltage_mv when provided" do
      gateway = create(:gateway)

      gateway.mark_seen!(voltage_mv: 4100)
      gateway.reload

      expect(gateway.latest_voltage_mv).to eq(4100)
    end

    it "never regresses last_seen_at (GREATEST semantics)" do
      gateway = create(:gateway)
      future_time = 1.hour.from_now

      gateway.update_columns(last_seen_at: future_time)
      gateway.mark_seen!
      gateway.reload

      expect(gateway.last_seen_at).to be_within(2.seconds).of(future_time)
    end

    # [ARCH.59 лік 2] `at:` — момент прийому: новіший рухає мітку, старіший не відкочує її ні в
    # базі, ні в памʼяті (рядок у памʼяті — теж max).
    it "stamps the receive moment passed as at: and never moves it backwards" do
      gateway = create(:gateway, last_seen_at: 10.minutes.ago)
      received = 3.minutes.ago

      gateway.mark_seen!(at: received)
      expect(gateway.last_seen_at).to be_within(1.second).of(received)
      expect(gateway.reload.last_seen_at).to be_within(1.second).of(received)

      gateway.mark_seen!(at: 7.minutes.ago)
      expect(gateway.last_seen_at).to be_within(1.second).of(received)
      expect(gateway.reload.last_seen_at).to be_within(1.second).of(received)
    end

    it "does not modify uid when updating via mark_seen!" do
      gateway = create(:gateway)
      # mark_seen! uses update_all which bypasses callbacks and normalization
      expect { gateway.mark_seen! }.not_to change { gateway.reload.uid }
    end

    it "syncs in-memory state without reload" do
      gateway = create(:gateway, ip_address: "10.0.0.1", latest_voltage_mv: nil)

      gateway.mark_seen!(new_ip: "10.0.0.2", voltage_mv: 3800)

      expect(gateway.last_seen_at).to be_within(2.seconds).of(Time.current)
      expect(gateway.ip_address).to eq("10.0.0.2")
      expect(gateway.latest_voltage_mv).to eq(3800)
    end
  end

  # [ARCH.75] Штамп + повернення в стрій у мить доказу. Правило «`faulty` відмовляє» не міняється —
  # коротшає сам стан (наскрізний пін — `telemetry_ingestion_pipeline_spec`).
  describe "#heard!" do
    it "returns a Queen declared silent to service and closes her comms alerts only" do
      gateway = create(:gateway, state: :faulty, last_seen_at: 3.hours.ago)
      own = create(:ews_alert, cluster: gateway.cluster, tree: nil, alert_type: :queen_offline, message_params: { uid: gateway.uid })
      neighbour = create(:ews_alert, cluster: gateway.cluster, tree: nil, alert_type: :queen_offline, message_params: { uid: "SNET-Q-00000009" })

      gateway.heard!

      expect(gateway).to be_idle
      expect(own.reload).to be_status_resolved
      expect(neighbour.reload).to be_status_active
    end

    # Батч, що пролежав у черзі довше за вікно, живості «зараз» не доводить: та сама межа, що в скоупі свіпу.
    it "does not return her on a stamp older than the liveness window" do
      gateway = create(:gateway, state: :faulty, last_seen_at: 5.hours.ago)

      gateway.heard!(at: 3.hours.ago)

      expect(gateway.reload).to be_faulty
    end

    # Свіп міг оголосити її мовчазною, доки батч розпаковувався: рядок у памʼяті того не знає.
    it "returns a Queen declared silent while her batch was being unpacked" do
      loaded_earlier = create(:gateway, state: :active, last_seen_at: 3.hours.ago)
      GatewayStalenessSweepWorker.new.perform
      expect(described_class.find(loaded_earlier.id)).to be_faulty

      loaded_earlier.heard!

      expect(described_class.find(loaded_earlier.id)).to be_idle
    end

    # Сторож дерев віднімає від їхньої тиші мовчанку Королеви, а рядок, закритий людиною, сам її кінця не знає.
    describe "the end of a silence whose alert a person has closed" do
      let(:cluster) { create(:cluster) }
      let(:dead) { create(:gateway, cluster: cluster, last_seen_at: 5.days.ago) }
      let(:heir) { create(:gateway, cluster: cluster, last_seen_at: nil) }
      let!(:alert) { closed_alert(dead, closed_at: 4.days.ago) }

      def closed_alert(gateway, closed_at:)
        create(:ews_alert, cluster: gateway.cluster, tree: nil, alert_type: :queen_offline, message_key: "queen_silent",
                           message_params: { uid: gateway.uid }, status: :resolved, resolved_at: closed_at,
                           resolver: create(:user, :forester))
      end

      def cluster_heard_at = alert.reload.message_params["cluster_heard_at"]

      it "is the first voice of the deaf cluster, whoever speaks, by the moment it was received" do
        received = 3.hours.ago.floor

        heir.heard!(at: received)
        heir.heard!

        expect(cluster_heard_at).to eq(received.utc.iso8601)
      end

      it "is the first voice even when the silent Queen has left the cluster" do
        dead.update!(cluster: create(:cluster))

        expect { heir.heard! }.to change { cluster_heard_at }.from(nil)
      end

      # Її мітка — голос з іншого кластера: тут її ще не чув ніхто.
      it "is the first voice of a Queen moved in from a cluster that heard her only yesterday" do
        moved = create(:gateway, last_seen_at: 1.day.ago)
        moved.update!(cluster: cluster)

        expect { moved.heard! }.to change { cluster_heard_at }.from(nil)
      end

      # Кампанію наказували попередньому кластеру: під печаткою нового її ніхто не просив.
      it "leaves her campaign behind when she moves, but not a state a human or a fault has put her in" do
        campaign = { pending_firmware_id: create(:bio_contract_firmware).id, ota_started_at: 1.hour.ago }
        updating = create(:gateway, state: :updating, **campaign)
        broken = create(:gateway, state: :faulty, **campaign)

        [ updating, broken ].each { |queen| queen.update!(cluster: cluster) }

        expect(updating.reload).to have_attributes(pending_firmware_id: nil, ota_started_at: nil, state: "idle")
        expect(broken.reload).to have_attributes(pending_firmware_id: nil, ota_started_at: nil, state: "faulty")
      end

      # Диспетчер пише ціль повз завантажений рядок: людина в консолі тримає копію, де кампанії ще немає.
      it "leaves behind even a campaign ordered after the row was loaded" do
        queen = create(:gateway, state: :idle)
        described_class.where(id: queen.id).update_all(state: described_class.states[:updating], ota_started_at: Time.current,
                                               pending_firmware_id: create(:bio_contract_firmware).id)

        queen.update!(cluster: cluster)

        expect(queen.reload).to have_attributes(pending_firmware_id: nil, ota_started_at: nil, state: "idle")
      end

      # Відкрити клапан просили на попередній ділянці. А «Стоп» береже пристрій, де б він не був.
      it "does not carry the orders of the old cluster into the new one, except a STOP" do
        valve = create(:actuator, gateway: create(:gateway))
        waiting = create(:actuator_command, actuator: valve)
        stop = create(:actuator_command, actuator: valve, command_payload: "STOP", priority: :override)
        waiting.update_columns(status: ActuatorCommand.statuses[:issued])

        valve.gateway.update!(cluster: cluster)

        expect(waiting.reload).to be_status_failed
        expect(waiting.error_message).to be_present
        expect(stop.reload).to be_status_issued
      end

      it "stays the closure when a neighbour could hear the cluster then" do
        create(:gateway, cluster: cluster, last_seen_at: 1.minute.ago)

        expect { heir.heard! }.not_to change { cluster_heard_at }
      end

      # Повтор батча, прийнятого ще до мовчанки, — не голос: інакше справжнього першого слова рядок уже не взяв би.
      it "is not a retried batch received before the silence began" do
        expect { dead.heard!(at: 6.days.ago) }.not_to change { cluster_heard_at }
      end

      it "leaves another cluster and an alert closed by the machine alone" do
        other = closed_alert(create(:gateway, last_seen_at: 5.days.ago), closed_at: 4.days.ago)
        alert.update!(resolver: nil)

        heir.heard!

        expect([ cluster_heard_at, other.reload.message_params["cluster_heard_at"] ]).to eq([ nil, nil ])
      end
    end

    # Стан, поставлений людиною, сигналом не знімається, а рядок «мовчить» — знімається: про ефір каже лише ефір.
    it "leaves a gateway in maintenance where the human put it, but closes the alert that she is silent" do
      gateway = create(:gateway, state: :maintenance, last_seen_at: 3.hours.ago)
      alert = create(:ews_alert, cluster: gateway.cluster, tree: nil, alert_type: :queen_offline, message_params: { uid: gateway.uid })

      expect { gateway.heard! }.not_to change { gateway.reload.state }
      expect(alert.reload).to be_status_resolved
    end

    # Кластер далі чула сусідка, тож кінця закритій мовчанці інший голос не допише: лише власне повернення, за будь-якого стану.
    it "writes her return on an alert a person has closed, even in maintenance" do
      gateway = create(:gateway, state: :maintenance, last_seen_at: 1.day.ago)
      create(:gateway, cluster: gateway.cluster, last_seen_at: 1.minute.ago)
      alert = create(:ews_alert, cluster: gateway.cluster, tree: nil, alert_type: :queen_offline, message_params: { uid: gateway.uid },
                                 status: :resolved, resolved_at: 20.hours.ago, resolver: create(:user, :forester))

      gateway.heard!

      expect(alert.reload.message_params["returned_at"]).to eq(gateway.last_seen_at.utc.iso8601)
      expect(gateway.reload).to be_maintenance
      expect(described_class.declared_silent).to be_empty # інакше її «повертав» би кожен батч
    end

    # Рядок у памʼяті несе свою мітку незбереженою, а `recover!` зберігає весь рядок.
    it "does not roll back a newer stamp another batch has already written" do
      gateway = create(:gateway, state: :faulty, last_seen_at: 3.hours.ago)
      newer = 1.minute.ago
      described_class.where(id: gateway.id).update_all(last_seen_at: newer)

      gateway.heard!(at: 10.minutes.ago)

      expect(gateway.reload).to be_idle
      expect(gateway.last_seen_at).to be_within(1.second).of(newer)
    end

    # Повернення — побічна дія прийому: його збій не сміє коштувати батча. Свіп лишається підстраховкою.
    it "does not cost the batch when the return itself fails" do
      gateway = create(:gateway, state: :faulty, last_seen_at: 3.hours.ago)
      described_class.where(id: gateway.id).update_all(config_sleep_interval_s: 1) # рядок, що не проходить валідацію

      expect { gateway.heard! }.not_to raise_error
      expect(gateway.reload).to be_faulty
      expect(gateway.last_seen_at).to be_within(5.seconds).of(Time.current)
    end

    # Кличуть і з транзакції рядка телеметрії, тож повернення має власний savepoint. Без нього рядок комітив би
    # Королеву «в строю» з відкритою тривогою мовчання — половину пари, яку читачі стану й рядка бачать порізно.
    it "takes the state back together with the alert when closing it fails inside the row's transaction" do
      gateway = create(:gateway, state: :faulty, last_seen_at: 3.hours.ago)
      alert = create(:ews_alert, cluster: gateway.cluster, tree: nil, alert_type: :queen_offline, message_params: { uid: gateway.uid })
      allow_any_instance_of(EwsAlert).to receive(:resolve!).and_raise(ActiveRecord::RecordInvalid)

      described_class.transaction { gateway.heard! }

      expect(gateway.reload).to be_faulty
      expect(alert.reload).to be_status_active
      expect(gateway.last_seen_at).to be_within(5.seconds).of(Time.current)
    end
  end

  describe "#online?" do
    it "returns false when last_seen_at is nil" do
      gateway = build(:gateway, last_seen_at: nil)
      expect(gateway).not_to be_online
    end

    it "returns true when recently seen" do
      gateway = build(:gateway, config_sleep_interval_s: 300, last_seen_at: 1.minute.ago)
      expect(gateway).to be_online
    end

    it "returns false when not seen within threshold" do
      gateway = build(:gateway, last_seen_at: (Gateway::LIVENESS_WINDOW_S + 60).seconds.ago)
      expect(gateway).not_to be_online
    end

    # 🔴 [ARCH.115] Доти цей приклад звався «uses 1.2x multiplier» і будував вікно з
    # `config_sleep_interval_s: 300` — тобто пінив ВИГАДАНУ величину: прошивка тієї
    # колонки не читає (`grep sleep_interval firmware/` = нуль), а реальний каденс
    # зашитий компайл-тайм таймером. Множник 1.2 лишився; змінилась БАЗА, і саме її
    # тепер пінимо.
    it "derives the window from the measured firmware cadence, not from the column" do
      gateway = build(:gateway, config_sleep_interval_s: 300)

      gateway.last_seen_at = (Gateway::LIVENESS_WINDOW_S - 60).seconds.ago
      expect(gateway).to be_online

      gateway.last_seen_at = (Gateway::LIVENESS_WINDOW_S + 60).seconds.ago
      expect(gateway).not_to be_online
    end

    # ⊥ Дзеркало, без якого приклад вище зелений і на старій формулі: колонка більше
    # НЕ впливає на вердикт. Два шлюзи з протилежними значеннями інтервалу й однаковим
    # `last_seen_at` мусять судитись однаково — доти сідовий (1800) числився `offline`
    # ~25 хв щогодини, що давало хибний critical `queen_offline`, виключало його з
    # `ota_deployable` і робило `EmergencyResponseService.deliverable?` хибним.
    it "judges two gateways identically regardless of their configured interval" do
      seen = (Gateway::LIVENESS_WINDOW_S - 120).seconds.ago
      short = build(:gateway, config_sleep_interval_s: 300, last_seen_at: seen)
      long  = build(:gateway, config_sleep_interval_s: 3600, last_seen_at: seen)

      expect(short.online?).to eq(long.online?)
      expect(short).to be_online
    end
  end

  # 🔴 [FW.64, ⚖️ делеговано 2026-09-28] Між двома штампами живості лежить таймер Королеви
  # ПЛЮС тривалість флашу: вона ставить `last_flush_time` після флашу, а штамп ставить обробка
  # флашу. На годинному таймері цей член ховався в люфті 20 %, тож стара формула (таймер × 1.2)
  # зеленіла; на ратифікованих 660 с вона дає 792 < 660 + 190 — здорова Королева числилась
  # би `offline`. Тому пін судить ОБИДВА режими, а не лише сьогоднішню константу.
  describe ".liveness_window_for" do
    it "covers the timer plus the flush session on both the hourly and the ratified 10-minute cadence" do
      budget = Downlink::PendingQueueService::FLUSH_SESSION_BUDGET_S

      [ Downlink::PendingQueueService::WORST_CASE_POLL_INTERVAL_S, 660 ].each do |poll_interval_s|
        expect(described_class.liveness_window_for(poll_interval_s)).to be >= poll_interval_s + budget
      end
    end

    it "is the base of LIVENESS_WINDOW_S, so the scopes and #online? move with it" do
      expect(described_class::LIVENESS_WINDOW_S)
        .to eq(described_class.liveness_window_for(Downlink::PendingQueueService::WORST_CASE_POLL_INTERVAL_S))
    end
  end

  # [ARCH.59 лік 2, ⚖️ founder 2026-12-18 «Прийом + латентність»] Під беклогом `uplink` вікно
  # живості ширшає на латентність черги: штамп часом ПРИЙОМУ інакше читав би живу Королеву
  # `offline`; після дренажу добавка ≈ 0, і мертву видно одразу. Кеш латентності живе в класі —
  # скидаємо його до й після кожного прикладу, щоб він не протік у сусідні спеки.
  describe "liveness window extended by the uplink queue latency" do
    before { described_class.instance_variable_set(:@uplink_latency_read_at, nil) }
    after { described_class.instance_variable_set(:@uplink_latency_read_at, nil) }

    let!(:queen) { create(:gateway, last_seen_at: (Gateway::LIVENESS_WINDOW_S + 300).seconds.ago) }

    it "keeps a Queen online while its packets wait in uplink — predicate and both scopes" do
      allow(described_class).to receive(:uplink_latency_s).and_return(600.0)

      expect(queen.online?).to be(true)
      expect(described_class.online).to include(queen)
      expect(described_class.offline).not_to include(queen)
    end

    it "reads the same Queen offline once uplink is drained" do
      allow(described_class).to receive(:uplink_latency_s).and_return(0.0)

      expect(queen.online?).to be(false)
      expect(described_class.online).not_to include(queen)
      expect(described_class.offline).to include(queen)
    end

    it "rounds a fractional latency up into whole seconds of window" do
      allow(described_class).to receive(:uplink_latency_s).and_return(0.4)

      expect(described_class.liveness_window_now_s).to eq(Gateway::LIVENESS_WINDOW_S + 1)
    end

    # Приклади нижче читають СПРАВЖНІЙ метод — глобальна заглушка `rails_helper` його вимикає.
    context "with the real queue reader" do
      before { allow(described_class).to receive(:uplink_latency_s).and_call_original }

      it "reads the latency from the uplink queue, caches it for the TTL and re-reads after it" do
        allow(Sidekiq::Queue).to receive(:new).with("uplink").and_return(instance_double(Sidekiq::Queue, latency: 42.5))
        clock = [ 100.0, 100.0, 103.0, 106.0, 106.0 ]
        allow(Process).to receive(:clock_gettime).with(Process::CLOCK_MONOTONIC) { clock.shift }

        expect(described_class.uplink_latency_s).to eq(42.5) # читання
        expect(described_class.uplink_latency_s).to eq(42.5) # кеш (3 с < TTL)
        expect(described_class.uplink_latency_s).to eq(42.5) # TTL минув — нове читання
        expect(Sidekiq::Queue).to have_received(:new).twice
      end

      it "never reports a negative latency (clock skew between enqueuer and reader)" do
        allow(Sidekiq::Queue).to receive(:new).with("uplink").and_return(instance_double(Sidekiq::Queue, latency: -3.0))

        expect(described_class.uplink_latency_s).to eq(0.0)
      end

      it "falls back to zero — the bare window — when Redis cannot be read, and caches the failure" do
        allow(Sidekiq::Queue).to receive(:new).and_raise(RedisClient::CannotConnectError, "down")
        allow(Rails.logger).to receive(:warn)

        expect(described_class.uplink_latency_s).to eq(0.0)
        expect(described_class.uplink_latency_s).to eq(0.0)
        expect(Sidekiq::Queue).to have_received(:new).once
        expect(Rails.logger).to have_received(:warn).with(/Латентність черги uplink/).once
      end
    end
  end

  # [ARCH.75 · ARCH.109] Мітка poll-а — не живість: вона каже лише, що чергу наказів є кому забрати.
  describe "the poll mark — who still collects commands" do
    let(:silent_since) { (Gateway::LIVENESS_WINDOW_S + 300).seconds.ago }

    def queen(state:, polled:, seen: silent_since)
      create(:gateway, state: state, last_seen_at: seen, last_poll_at: polled)
    end

    it "keeps a faulty Queen that still polls reachable, without calling it online" do
      polling = queen(state: :faulty, polled: 5.minutes.ago)

      expect(polling).to be_polling.and be_reachable
      expect(polling.refuses_commands?).to be(false)
      expect(polling).not_to be_online
    end

    it "lets the mark expire on the liveness window — then faulty means what it did" do
      fresh = queen(state: :faulty, polled: (Gateway::LIVENESS_WINDOW_S - 60).seconds.ago)
      stale = queen(state: :faulty, polled: silent_since)
      never = queen(state: :faulty, polled: nil)

      expect([ fresh, stale, never ].map(&:refuses_commands?)).to eq([ false, true, true ])
      expect([ fresh, stale, never ].map(&:reachable?)).to eq([ true, false, false ])
      expect(described_class.polling).to contain_exactly(fresh) # SQL-двійник предиката
    end

    # ⚖️ founder 2026-09-27: обслуговування веде людина, і poll цього не скасовує.
    it "never lifts the maintenance refusal" do
      expect(queen(state: :maintenance, polled: 1.minute.ago, seen: Time.current).refuses_commands?).to be(true)
    end
  end

  describe "scopes" do
    it ".online returns gateways seen within threshold" do
      online_gw = create(:gateway, config_sleep_interval_s: 300, last_seen_at: 1.minute.ago)
      offline_gw = create(:gateway, config_sleep_interval_s: 300, last_seen_at: (Gateway::LIVENESS_WINDOW_S + 60).seconds.ago)

      expect(described_class.online).to include(online_gw)
      expect(described_class.online).not_to include(offline_gw)
    end

    it ".offline returns gateways not seen within threshold or never seen" do
      online_gw = create(:gateway, config_sleep_interval_s: 300, last_seen_at: 1.minute.ago)
      offline_gw = create(:gateway, config_sleep_interval_s: 300, last_seen_at: (Gateway::LIVENESS_WINDOW_S + 60).seconds.ago)
      never_seen = create(:gateway, config_sleep_interval_s: 300, last_seen_at: nil)

      expect(described_class.offline).to include(offline_gw, never_seen)
      expect(described_class.offline).not_to include(online_gw)
    end
  end

  describe "#battery_critical?" do
    it "returns true below LOW_POWER_MV" do
      gateway = build(:gateway, latest_voltage_mv: Gateway::LOW_POWER_MV - 1)
      expect(gateway).to be_battery_critical
    end

    it "returns false at LOW_POWER_MV" do
      gateway = build(:gateway, latest_voltage_mv: Gateway::LOW_POWER_MV)
      expect(gateway).not_to be_battery_critical
    end

    it "returns false when voltage is nil" do
      gateway = build(:gateway, latest_voltage_mv: nil)
      expect(gateway).not_to be_battery_critical
    end
  end

  describe "associations" do
    it "has trees through cluster" do
      gateway = create(:gateway)
      tree = create(:tree, cluster: gateway.cluster)

      expect(gateway.trees).to include(tree)
    end

    it "returns an empty collection when cluster has no trees" do
      gateway = create(:gateway)
      expect(gateway.trees).to be_empty
    end

    it "requires cluster (NOT NULL in DB)" do
      gateway = build(:gateway, cluster: nil)
      expect(gateway).not_to be_valid
      expect(gateway.errors[:cluster]).to be_present
    end
  end

  describe "#system_fault?" do
    # ⚠️ [FW.59 2026-09-08] `tree: nil` тут ЯВНО, і це не оздоба: фабрика
    # `ews_alert` асоціює дерево за замовчуванням, тож обидва приклади нижче
    # роками будували TREE-scoped алерт, звучись «cluster has unresolved…» —
    # предикат про Королеву не перевірявся на тому, про що питає. Виявлено
    # звуженням читача до cluster-level (`tree_id: nil`).
    it "returns true when cluster has unresolved cluster-level system_fault alerts" do
      gateway = create(:gateway)
      create(:ews_alert,
        cluster: gateway.cluster,
        tree: nil,
        alert_type: :system_fault,
        severity: :critical,
        status: :active
      )

      expect(gateway).to be_system_fault
    end

    # [SLASH-1 2026-09-04] Розкол кошика `system_fault` за атрибуцією не сміє
    # звужувати ОПЕРАЦІЙНУ вісь: питання «чи їхати патрульному» ⊥ питання «хто
    # породив подію». Пін цілиться в НОВИЙ тип — саме він зник би, якби читач
    # лишився на одному `alert_type_system_fault`.
    it "returns true for a type SPLIT OUT of the system_fault basket (ops axis ⊥ penalty axis)" do
      gateway = create(:gateway)
      create(:ews_alert,
        cluster: gateway.cluster,
        # ⛔ ЛІТЕРАЛ, не `GATEWAY_FAULT_TYPES.last`: пін на саму константу рухається
        # РАЗОМ із нею, тобто вакуумний рівно для тієї регресії, яку має ловити
        # (доведено мутацією 2026-09-04 — зняття типу з родини лишало пін зеленим).
        alert_type: :hardware_fault,
        tree: nil,
        severity: :critical,
        status: :active
      )

      expect(gateway).to be_system_fault
    end

    # 🔴 [FW.59 2026-09-08] Зворотний бік розширення родини: `firmware_fault`
    # масово пише СОЛДАТСЬКИЙ тракт (`vm_error` per-tree), тож без звуження до
    # cluster-level один зламаний mruby оголошував би Королеву несправною.
    # ⛔ Літерал `:firmware_fault`, не `GATEWAY_FAULT_TYPES.last` — пін на саму
    # константу рухався б разом із нею (той самий присуд, що на прикладі вище).
    it "returns false for a TREE-scoped alert of a family type (ops axis is about the QUEEN)" do
      gateway = create(:gateway)
      tree = create(:tree, cluster: gateway.cluster)
      create(:ews_alert,
        cluster: gateway.cluster,
        tree: tree,
        alert_type: :firmware_fault,
        severity: :critical,
        status: :active
      )

      expect(gateway).not_to be_system_fault
    end

    it "returns true when battery is critical" do
      gateway = build(:gateway, latest_voltage_mv: Gateway::LOW_POWER_MV - 100, cluster: nil)
      expect(gateway).to be_system_fault
    end

    it "returns false when no faults and battery is fine" do
      gateway = create(:gateway, latest_voltage_mv: 4200)
      expect(gateway).not_to be_system_fault
    end

    it "returns false when cluster is nil" do
      gateway = build(:gateway, cluster: nil, latest_voltage_mv: 4200)
      expect(gateway).not_to be_system_fault
    end
  end

  describe "#geolocated?" do
    it "returns true when both latitude and longitude are present" do
      gateway = build(:gateway, :geolocated)
      expect(gateway).to be_geolocated
    end

    it "returns false when latitude is nil" do
      gateway = build(:gateway, latitude: nil, longitude: 32.0)
      expect(gateway).not_to be_geolocated
    end

    it "returns false when longitude is nil" do
      gateway = build(:gateway, latitude: 49.0, longitude: nil)
      expect(gateway).not_to be_geolocated
    end
  end

  describe "#next_wakeup_expected_at" do
    it "returns last_seen_at + config_sleep_interval_s" do
      seen_at = Time.current
      gateway = build(:gateway, last_seen_at: seen_at, config_sleep_interval_s: 300)

      expected = seen_at + 300.seconds
      expect(gateway.next_wakeup_expected_at).to be_within(1.second).of(expected)
    end

    it "returns nil when last_seen_at is nil" do
      gateway = build(:gateway, last_seen_at: nil)
      expect(gateway.next_wakeup_expected_at).to be_nil
    end
  end

  # =========================================================================
  # FIRMWARE UPDATE STATUS (OTA Status Tracking)
  # =========================================================================
  describe "firmware_update_status" do
    it "defaults to fw_idle" do
      gateway = build(:gateway)
      expect(gateway.firmware_update_status).to eq("fw_idle")
    end

    it "supports all OTA lifecycle states" do
      gateway = build(:gateway)
      %w[fw_idle fw_pending fw_downloading fw_verifying fw_flashing fw_failed fw_completed].each do |state|
        gateway.firmware_update_status = state
        expect(gateway.firmware_update_status).to eq(state)
      end
    end

    it "provides prefixed query methods" do
      gateway = build(:gateway, firmware_update_status: :fw_flashing)
      expect(gateway).to be_firmware_fw_flashing
      expect(gateway).not_to be_firmware_fw_idle
    end
  end

  # =========================================================================
  # AASM STATE MACHINE
  # =========================================================================
  describe "AASM state machine" do
    describe "initial state" do
      it "starts as idle" do
        expect(build(:gateway)).to be_idle
      end
    end

    describe "#wake!" do
      it "transitions from idle to active" do
        gateway = create(:gateway, state: :idle)
        gateway.wake!
        expect(gateway.reload).to be_active
      end
    end

    describe "#sleep!" do
      it "transitions from active to idle" do
        gateway = create(:gateway)
        gateway.update_columns(state: described_class.states[:active])
        gateway.reload
        gateway.sleep!
        expect(gateway.reload).to be_idle
      end
    end

    describe "#begin_update!" do
      it "transitions from idle to updating" do
        gateway = create(:gateway, state: :idle)
        gateway.begin_update!
        expect(gateway.reload).to be_updating
      end
    end

    describe "#finish_update!" do
      it "transitions from updating to idle" do
        gateway = create(:gateway)
        gateway.update_columns(state: described_class.states[:updating])
        gateway.reload
        gateway.finish_update!
        expect(gateway.reload).to be_idle
      end
    end

    describe "#report_fault!" do
      it "transitions from active to faulty" do
        gateway = create(:gateway)
        gateway.update_columns(state: described_class.states[:active])
        gateway.reload
        gateway.report_fault!
        expect(gateway.reload).to be_faulty
      end
    end

    describe "#enter_maintenance!" do
      it "transitions from idle to maintenance" do
        gateway = create(:gateway, state: :idle)
        gateway.enter_maintenance!
        expect(gateway.reload).to be_maintenance
      end
    end

    describe "#exit_maintenance!" do
      it "transitions from maintenance to idle" do
        gateway = create(:gateway)
        gateway.update_columns(state: described_class.states[:maintenance])
        gateway.reload
        gateway.exit_maintenance!
        expect(gateway.reload).to be_idle
      end
    end

    describe "may_ query methods" do
      it "reports valid transitions from idle" do
        gateway = build(:gateway, state: :idle)
        expect(gateway.may_wake?).to be true
        expect(gateway.may_sleep?).to be false
        expect(gateway.may_begin_update?).to be true
        expect(gateway.may_report_fault?).to be true
      end
    end
  end

  # =========================================================================
  # AASM FIRMWARE STATE MACHINE (from Firmwareable concern)
  # =========================================================================
  describe "AASM firmware state machine" do
    let(:gateway) { create(:gateway) }

    describe "#schedule_update!" do
      it "transitions from fw_idle to fw_pending" do
        gateway.schedule_update!
        expect(gateway.reload).to be_firmware_fw_pending
      end
    end

    describe "#start_download!" do
      it "transitions from fw_pending to fw_downloading" do
        gateway.update_columns(firmware_update_status: described_class.firmware_update_statuses[:fw_pending])
        gateway.reload
        gateway.start_download!
        expect(gateway.reload).to be_firmware_fw_downloading
      end
    end

    describe "#complete_update!" do
      it "transitions from fw_flashing to fw_completed" do
        gateway.update_columns(firmware_update_status: described_class.firmware_update_statuses[:fw_flashing])
        gateway.reload
        gateway.complete_update!
        expect(gateway.reload).to be_firmware_fw_completed
      end
    end

    describe "#fail_update!" do
      it "transitions from fw_downloading to fw_failed" do
        gateway.update_columns(firmware_update_status: described_class.firmware_update_statuses[:fw_downloading])
        gateway.reload
        gateway.fail_update!
        expect(gateway.reload).to be_firmware_fw_failed
      end
    end

    describe "#reset_firmware!" do
      it "transitions from fw_failed to fw_idle" do
        gateway.update_columns(firmware_update_status: described_class.firmware_update_statuses[:fw_failed])
        gateway.reload
        gateway.reset_firmware!
        expect(gateway.reload).to be_firmware_fw_idle
      end
    end
  end
end
