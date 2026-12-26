# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

RSpec.describe EcosystemHealingWorker, type: :worker do
  before do
    allow(Turbo::StreamsChannel).to receive(:broadcast_replace_to)
    allow(Turbo::StreamsChannel).to receive(:broadcast_prepend_to)
    allow(Turbo::StreamsChannel).to receive(:broadcast_remove_to)
  end

  describe "#perform" do
    context "when target is an Actuator with repair" do
      it "marks actuator as idle after repair" do
        actuator = create(:actuator, state: :maintenance_needed)
        record = build(:maintenance_record, :repair, maintainable: actuator)
        record.photos.attach(io: StringIO.new("fake"), filename: "photo.jpg", content_type: "image/jpeg")
        record.save!

        described_class.new.perform(record.id)

        actuator.reload
        expect(actuator.state).to eq("idle")
      end
    end

    context "when target is an already-idle Actuator with repair (preventive)" do
      it "skips deactivate (may_deactivate? false) without AASM::InvalidTransition" do
        actuator = create(:actuator, state: :idle)
        record = build(:maintenance_record, :repair, maintainable: actuator)
        record.photos.attach(io: StringIO.new("fake"), filename: "photo.jpg", content_type: "image/jpeg")
        record.save!

        expect { described_class.new.perform(record.id) }.not_to raise_error
        expect(actuator.reload.state).to eq("idle")
      end
    end

    context "when target is an already-removed Tree with decommissioning" do
      it "skips decommission (may_decommission? false) without raising" do
        tree = create(:tree, status: :removed)
        record = create(:maintenance_record, maintainable: tree, action_type: :decommissioning)

        expect { described_class.new.perform(record.id) }.not_to raise_error
        expect(tree.reload.status).to eq("removed")
      end
    end

    context "when target is a Tree with decommissioning" do
      it "sets tree status to removed" do
        tree = create(:tree, status: :active)
        record = create(:maintenance_record, maintainable: tree, action_type: :decommissioning)

        described_class.new.perform(record.id)

        tree.reload
        expect(tree.status).to eq("removed")
      end
    end

    # 🔴 [ARCH.76] Дзеркало прикладу вище, і саме воно було відсутнє: те, що для
    # Дерева є переходом стану, для Королеви не існує як механізм узагалі —
    # її enum це операційна петля без точки виходу. Доти такий запис
    # створювався, валідувався й тихо не робив нічого, тобто журнал стверджував
    # дію, якої не сталося. Пін тримає ГУЧНІСТЬ, а не стан: термінального стану
    # свідомо немає (присуд власника 2026-08-14 — відкликання довіри без
    # фізичного re-provision є театром).
    context "when target is a Gateway with decommissioning" do
      it "кричить у лог замість тихого no-op" do
        gateway = create(:gateway)
        record = create(:maintenance_record, maintainable: gateway, action_type: :decommissioning)

        allow(Rails.logger).to receive(:error).with(/ARCH\.76.*НЕ змінив стан/m)

        described_class.new.perform(record.id)

        expect(Rails.logger).to have_received(:error).with(/ARCH\.76.*НЕ змінив стан/m)
      end

      it "не вигадує шлюзу термінального стану" do
        gateway = create(:gateway)
        record = create(:maintenance_record, maintainable: gateway, action_type: :decommissioning)
        before_state = gateway.state

        described_class.new.perform(record.id)

        # Ліхтар: пін не про «нічого не сталось», а про те, що НЕ ЗʼЯВИВСЯ стан,
        # якого enum не має — інакше приклад був би зелений і на порожньому enum'і.
        expect(Gateway.states.keys).not_to include("retired", "revoked", "decommissioned")
        expect(gateway.reload.state).to eq(before_state)
      end
    end

    # -----------------------------------------------------------------
    # [ARCH.109] Людський запис НЕ пише машинний канал живості.
    #
    # 🔬 Піни навмисно читають СТАН ПІСЛЯ прогону воркера, а не мок на
    # `mark_seen!`: попередня форма пінила виклик, тож будь-яка інша дорога до
    # `last_seen_at` пройшла б повз неї. Дім класу — скіл `backend` #78.
    # -----------------------------------------------------------------
    describe "запис обслуговування на мовчазному вузлі" do
      it "лишає дерево мовчазним — пульс, тиша й вердикт про залізо незмінні" do
        silent_since = 3.days.ago
        tree = create(:tree, status: :active, last_seen_at: silent_since)
        record = create(:maintenance_record, maintainable: tree,
                                             action_type: :inspection, performed_at: 1.hour.ago)

        described_class.new.perform(record.id)

        expect(tree.reload.last_seen_at).to be_within(1.second).of(silent_since)
        expect(Tree.silent).to include(tree)
        expect(tree.fresh_signal?).to be false
        expect(record.reload.hardware_pulse_confirmed?).to be false
      end

      it "лишає шлюз мовчазним — `Gateway#online?` не оживає з паперу" do
        gateway = create(:gateway, last_seen_at: 3.days.ago)
        record = create(:maintenance_record, maintainable: gateway, action_type: :inspection)

        expect { described_class.new.perform(record.id) }
          .not_to change { gateway.reload.last_seen_at }

        expect(gateway.online?).to be false
      end
    end

    context "when associated EWS alert is active" do
      it "resolves the alert" do
        tree = create(:tree)
        alert = create(:ews_alert, cluster: tree.cluster, tree: tree, status: :active)
        record = build(:maintenance_record, :repair, maintainable: tree, ews_alert: alert)
        record.photos.attach(io: StringIO.new("fake"), filename: "photo.jpg", content_type: "image/jpeg")
        record.save!

        described_class.new.perform(record.id)

        alert.reload
        expect(alert.status).to eq("resolved")
        # [I18N.1] Ключ замість зашитої укр. прози; тип дії у фразі відсутній
        # СВІДОМО (сирий enum у перекладеному реченні — окремий клас).
        expect(alert.resolution_log.last["key"]).to eq("maintenance_restored")
        expect(alert.resolution_log.last["params"]["record_id"]).to eq(record.id)
        I18n.with_locale(:uk) do
          expect(alert.resolution_texts.join).to include("Відновлено")
        end
      end
    end

    # Тиші папір не спростовує: запис «огляд: модем мертвий, замовили» закривав єдину правдиву тривогу з текстом
    # «Відновлено обслуговуванням», а Королева далі мовчала.
    context "when the alert says a Queen is silent" do
      def queen_alert(gateway, type: :queen_offline)
        create(:ews_alert, cluster: gateway.cluster, tree: nil, severity: :critical, alert_type: type,
                           message_key: "queen_silent", message_params: { uid: gateway.uid })
      end

      def heal(gateway, alert)
        described_class.new.perform(
          create(:maintenance_record, maintainable: gateway, action_type: :inspection, ews_alert: alert).id
        )
      end

      %i[queen_offline queen_uplink_lost].each do |type|
        it "leaves #{type} active while the Queen is still silent" do
          gateway = create(:gateway, state: :faulty, last_seen_at: 2.days.ago)
          alert = queen_alert(gateway, type: type)

          heal(gateway, alert)

          expect(alert.reload.status).to eq("active")
        end
      end

      it "resolves it once the Queen is back on the air" do
        gateway = create(:gateway, state: :faulty, last_seen_at: 1.minute.ago)
        alert = queen_alert(gateway)

        heal(gateway, alert)

        expect(alert.reload.status).to eq("resolved")
      end

      it "resolves it when the gateway no longer exists — nobody is left to come back" do
        alert = queen_alert(create(:gateway, last_seen_at: 2.days.ago))
        alert.update!(message_params: { uid: "SNET-Q-00000000" })

        heal(create(:gateway, cluster: alert.cluster), alert)

        expect(alert.reload.status).to eq("resolved")
      end
    end

    # Те саме про дерево: запис «огляд: вузол мертвий, замовили» закривав повістку текстом «Відновлено обслуговуванням»,
    # а за пʼять хвилин свіп ставив нову — без виконавця й з новим листом.
    context "when the alert says a tree is silent" do
      let(:tree) { create(:tree, last_seen_at: 30.hours.ago) }
      let(:alert) do
        EwsAlert.escalate_field_audit!(cluster: tree.cluster, tree: tree, message_key: TreeStalenessSweepWorker::SILENCE_MESSAGE_KEY)
      end

      def heal(**attributes)
        described_class.new.perform(create(:maintenance_record, maintainable: tree, ews_alert: alert, **attributes).id)
        alert.reload.status
      end

      it "leaves the summons active while the tree is still silent" do
        expect(heal(action_type: :inspection)).to eq("active")
      end

      it "resolves it once the tree has spoken since" do
        alert
        tree.mark_seen!

        expect(heal(action_type: :inspection)).to eq("resolved")
      end

      # Демонтаж міняє статус кроком раніше: у флоті дерева вже немає, і питання тиші знято.
      it "resolves it when the record takes the tree out of the fleet" do
        expect(heal(action_type: :decommissioning)).to eq("resolved")
      end

      it "asks no such question about another alert of the same silent tree" do
        other = create(:ews_alert, :drought, cluster: tree.cluster, tree: tree)

        described_class.new.perform(create(:maintenance_record, maintainable: tree, ews_alert: other, action_type: :inspection).id)

        expect(other.reload.status).to eq("resolved")
      end
    end

    # 🔥 Пожежа — подія: робота, виконана до неї, її не гасила. Тривога вузла одна, і повторний перетин
    # переписує її ж рядок, тож липневий запис, у який вписали тривогу, закривав би серпневий вогонь.
    context "when the alert is a fire" do
      let(:tree) { create(:tree) }

      def close_with(alert, performed_at:)
        record = create(:maintenance_record, maintainable: tree, ews_alert: alert, performed_at: performed_at)
        described_class.new.perform(record.id)
        alert.reload.status
      end

      it "leaves a fire that crossed the threshold again after the visit" do
        fire = create(:ews_alert, :fire, cluster: tree.cluster, tree: tree, created_at: 40.days.ago)
        fire.update!(message_key: "fire_recurred",
                     message_params: fire.message_params.merge("crossed_at" => 2.hours.ago.utc.iso8601))

        expect(close_with(fire, performed_at: 30.days.ago)).to eq("active")
        expect(close_with(fire, performed_at: 1.hour.ago)).to eq("resolved")
      end

      it "leaves a first fire that started after the visit" do
        fire = create(:ews_alert, :fire, cluster: tree.cluster, tree: tree, created_at: 2.hours.ago)

        expect(close_with(fire, performed_at: 1.day.ago)).to eq("active")
      end

      # Поле часу має точність хвилини: візит тієї ж хвилини пожежу закриває.
      it "closes a fire of the same minute" do
        moment = 2.hours.ago.beginning_of_minute
        fire = create(:ews_alert, :fire, cluster: tree.cluster, tree: tree, created_at: moment + 40.seconds)

        expect(close_with(fire, performed_at: moment)).to eq("resolved")
      end

      it "asks no such question about any other alert" do
        drought = create(:ews_alert, :drought, cluster: tree.cluster, tree: tree, created_at: 2.hours.ago)

        expect(close_with(drought, performed_at: 1.day.ago)).to eq("resolved")
      end
    end

    # Лагодили клапан, а номер вписали сусідньої сирени. Тривоги писав сам актуатор, тож `uid` і ключ у них ті самі.
    context "when the corrected record names the other actuator of the same gateway" do
      it "opens the alert about the siren again" do
        gateway = create(:gateway)
        siren, valve = %i[fire_siren water_valve].map do |device|
          create(:actuator, gateway: gateway, device_type: device).require_maintenance!("CoAP timeout")
          EwsAlert.last
        end
        record = create(:maintenance_record, maintainable: gateway, ews_alert: siren)
        described_class.new.perform(record.id)

        record.update!(ews_alert: valve)
        described_class.new.perform(record.id)

        expect([ siren, valve ].map { |alert| alert.reload.status }).to eq(%w[active resolved])
      end
    end

    # Подвійне «Зберегти» на правці ставить два зцілення одного запису. Зʼєднання справжні: транзакційні фікстури ділять одне
    # на всі потоки, і приклад був би зелений за будь-якої реалізації.
    context "when two healings of one corrected record run at the same moment" do
      self.use_transactional_tests = false

      # Гард `rails_helper` вимагає порожньої бази, а решта рядків прикладу висить на цих трьох зовнішніми ключами.
      after { ActiveRecord::Base.connection.execute("TRUNCATE organizations, users, tree_families CASCADE") }

      def on_own_connection(&) = Thread.new { ActiveRecord::Base.connection_pool.with_connection(&) }

      it "opens the alert once and queues one letter, after the commit" do
        tree = create(:tree)
        fire = create(:ews_alert, :fire, cluster: tree.cluster, tree: tree, created_at: 3.hours.ago)
        record = create(:maintenance_record, maintainable: tree, ews_alert: fire)
        described_class.new.perform(record.id)
        record.update!(ews_alert: nil)

        # Обидва прочитали її закритою — або другий уже стоїть за рядком першого.
        read = Concurrent::AtomicFixnum.new
        rival_waits = "SELECT EXISTS (SELECT 1 FROM pg_stat_activity WHERE pg_backend_pid() = ANY(pg_blocking_pids(pid)))"
        allow_any_instance_of(EwsAlert).to receive(:withdrawn_by?).and_wrap_original do |judge, *args|
          read.increment
          500.times { read.value == 2 || EwsAlert.connection.select_value(rival_waits) ? break : sleep(0.01) }
          judge.call(*args)
        end
        seen_by_the_letter = Concurrent::Array.new
        allow(AlertNotificationWorker).to receive(:perform_async) do |id|
          seen_by_the_letter << on_own_connection { EwsAlert.find(id).status }.value
        end

        Array.new(2) { on_own_connection { described_class.new.perform(record.id) } }.each(&:join)

        expect(seen_by_the_letter).to eq(%w[active])
        expect(fire.reload.resolution_log.map { |entry| entry["key"] }).to eq(%w[maintenance_restored maintenance_withdrawn])
      end
    end

    context "when alert is already resolved" do
      it "does not re-resolve" do
        tree = create(:tree)
        alert = create(:ews_alert, cluster: tree.cluster, tree: tree, status: :resolved,
                                   resolved_at: 1.hour.ago,
                                   resolution_log: [ { "text" => "Already done" } ])
        record = create(:maintenance_record, maintainable: tree, ews_alert: alert)

        described_class.new.perform(record.id)

        alert.reload
        expect(alert.resolution_log).to eq([ { "text" => "Already done" } ])
      end
    end

    it "raises RecordNotFound for missing record" do
      expect { described_class.new.perform(-1) }.to raise_error(ActiveRecord::RecordNotFound)
    end

    context "when target is a Gateway" do
      it "completes without error" do
        gateway = create(:gateway)
        record = create(:maintenance_record, maintainable: gateway, action_type: :inspection)

        expect { described_class.new.perform(record.id) }.not_to raise_error
      end
    end

    # -----------------------------------------------------------------
    # Afterlife Economy — Biomass Extraction
    # -----------------------------------------------------------------
    context "when target is a Tree with biomass_extraction" do
      # ⚖️ [E.20, 2026-08-25] Заявка більше НЕ вбиває дерево — незворотна дія
      # переїхала за підпис другої пари очей.
      it "лишає дерево живим — смерть оголошує підпис, не заявка" do
        tree = create(:tree, status: :active)
        record = create(:maintenance_record, :biomass_extraction, :with_evidence, maintainable: tree)


        described_class.new.perform(record.id)

        expect(tree.reload.status).to eq("active")
      end

      it "не чіпає вже мертве дерево й не падає" do
        tree = create(:tree, status: :deceased)
        record = create(:maintenance_record, :biomass_extraction, :with_evidence, maintainable: tree)


        expect { described_class.new.perform(record.id) }.not_to raise_error

        tree.reload
        expect(tree.status).to eq("deceased")
      end
end

# -----------------------------------------------------------------
# Transaction Safety (P0 Fix)
# -----------------------------------------------------------------
context "when the transaction rolls back mid-perform" do
  # 🔴 Пін ПЕРЕЦІЛЕНО двічі, і другий раз — цією ж сесією. Спершу він стеріг
  # «джоба не ставиться в чергу всередині транзакції»; далі — відкат
  # `declare_deceased!`. Після ⚖️ [E.20, 2026-08-25] смерть переїхала в
  # `attest!`, тож обидва предмети тут зникли, і приклад лишився б ЗЕЛЕНИМ на
  # порожній множині (мок на метод, якого воркер більше не кличе).
  # Дзеркало відкату підпису стоїть у `spec/models/maintenance_record_spec.rb`.
  #
  # Тут лишається інваріант, який у воркера ЖИВИЙ: крах у життєвому циклі дерева
  # мусить відкотити й закриття тривоги — інакше журнал стверджував би усунення
  # проблеми, якої ніхто не усунув.
  it "не закриває тривогу, коли життєвий цикл дерева впав" do
    tree = create(:tree, status: :active)
    alert = create(:ews_alert, cluster: tree.cluster, tree: tree, status: :active)
    record = create(:maintenance_record, maintainable: tree, ews_alert: alert,
                                         action_type: :decommissioning)

    allow_any_instance_of(Tree).to receive(:decommission!).and_raise(StandardError, "DB constraint violation")

    expect { described_class.new.perform(record.id) }.to raise_error(StandardError, /DB constraint/)

    expect(alert.reload.status).to eq("active")
    expect(tree.reload.status).to eq("active")
  end
    end
  end
end
