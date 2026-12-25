# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

RSpec.describe EmergencyResponseService do
  let(:organization) { create(:organization) }
  let(:cluster) { create(:cluster, organization: organization) }
  let(:tree) { create(:tree, cluster: cluster) }
  let(:gateway) { create(:gateway, :online, cluster: cluster) }

  describe ".call" do
    context "with severe_drought alert" do
      let(:alert) { create(:ews_alert, :drought, cluster: cluster, tree: tree) }

      it "splits 7200s duration into two 3600s commands per actuator" do
        valve = create(:actuator, :water_valve, gateway: gateway, state: :idle)

        described_class.call(alert)

        commands = ActuatorCommand.where(actuator: valve, ews_alert: alert)
        expect(commands.count).to eq(2)
        expect(commands.pluck(:duration_seconds)).to all(eq(3600))
        expect(commands.pluck(:command_payload)).to all(eq("OPEN_VALVE"))
      end
    end

    context "with fire_detected alert" do
      let(:alert) { create(:ews_alert, :fire, cluster: cluster, tree: tree) }

      it "splits 14400s duration into four 3600s valve commands" do
        valve = create(:actuator, :water_valve, gateway: gateway, state: :idle)

        described_class.call(alert)

        commands = ActuatorCommand.where(actuator: valve, ews_alert: alert)
        expect(commands.count).to eq(4)
        expect(commands.pluck(:duration_seconds)).to all(eq(3600))
      end

      it "creates a single 3600s siren command" do
        # [FW.64] На РЕАЛЬНОМУ каденсі прошивки (1 год) сирену пишуть best-effort і одразу
        # попереджають людину (⚖️ founder 2026-09-27) — запінено окремим прикладом. Тут
        # предметом є ФОРМА протоколу, тож каденс стабимо, щоб попередження не шуміло.
        stub_const("Downlink::PendingQueueService::WORST_CASE_POLL_INTERVAL_S", 60)
        siren = create(:actuator, :fire_siren, gateway: gateway, state: :idle)

        described_class.call(alert)

        commands = ActuatorCommand.where(actuator: siren, ews_alert: alert)
        expect(commands.count).to eq(1)
        expect(commands.first.duration_seconds).to eq(3600)
        expect(commands.first.command_payload).to eq("ACTIVATE_SIREN")
      end
    end
  end

  describe "alert without a cluster" do
    it "returns early and dispatches nothing when the alert has no cluster" do
      alert_no_cluster = instance_double(EwsAlert, cluster: nil)

      expect {
        expect(described_class.call(alert_no_cluster)).to be_nil
      }.not_to change(ActuatorCommand, :count)
    end
  end

  describe "bulk insert (N+1 fix)" do
    let(:alert) { create(:ews_alert, :drought, cluster: cluster, tree: tree) }

    it "creates commands for multiple actuators in a single insert" do
      3.times { create(:actuator, :water_valve, gateway: gateway, state: :idle) }

      # 3 actuators × 2 chunks (7200/3600) = 6 commands total
      expect { described_class.call(alert) }
        .to change(ActuatorCommand, :count).by(6)
    end

    it "leaves the commands :issued for the Queen's poll (FW.60: push-доставки немає)" do
      2.times { create(:actuator, :water_valve, gateway: gateway, state: :idle) }

      # Створені команди (:issued) видимі poll-тракту через scope .pending. Push-джоба в CGNAT-діру fail!'ила б їх ДО
      # першого poll'а — і їхала б цією чергою.
      expect { described_class.call(alert) }.not_to(change { Sidekiq::Queues["downlink"].size })
      expect(ActuatorCommand.pending.count).to eq(4)
    end

    # [ARCH.58] `insert_all` колбеків не має: протокол сам умикав сирену, а сторінка сирени казала «спокій».
    it "tells every device page it gave an order to" do
      valves = Array.new(2) { create(:actuator, :water_valve, gateway: gateway, state: :idle) }
      allow(Turbo::StreamsChannel).to receive(:broadcast_refresh_to)

      described_class.call(alert)

      valves.each { |valve| expect(Turbo::StreamsChannel).to have_received(:broadcast_refresh_to).with([ valve, :commands ]) }
    end
  end

  # Гард тотальності приватного API: живий викликач порожній набір уже відсіює
  # (`report_step_unserved` → next), тож ця гілка досяжна лише прямим викликом —
  # пін тримає її свідомим no-op'ом, а не випадковим залишком.
  describe ".dispatch_commands із порожнім набором" do
    it "no-op'ає без жодного запису й без винятку" do
      alert = create(:ews_alert, :drought, cluster: cluster, tree: tree)
      expect {
        described_class.send(:dispatch_commands, [], { device_type: "water_valve", payload: "OPEN_VALVE", duration: 3600 },
                             deadline: 1.hour.from_now, alert: alert, waiting: {})
      }.not_to change(ActuatorCommand, :count)
    end
  end

  describe ".duration_chunks" do
    it "returns single chunk for duration <= 3600" do
      expect(described_class.send(:duration_chunks, 3600)).to eq([ 3600 ])
      expect(described_class.send(:duration_chunks, 1800)).to eq([ 1800 ])
    end

    it "splits 7200 into two 3600 chunks" do
      expect(described_class.send(:duration_chunks, 7200)).to eq([ 3600, 3600 ])
    end

    it "splits 14400 into four 3600 chunks" do
      expect(described_class.send(:duration_chunks, 14400)).to eq([ 3600, 3600, 3600, 3600 ])
    end

    it "handles remainders correctly" do
      expect(described_class.send(:duration_chunks, 5400)).to eq([ 3600, 1800 ])
    end
  end

  # =========================================================================
  # [ARCH.75] НЕ-ДІЯ мусить свідчити про себе — інакше вона невідрізнима від успіху
  # =========================================================================
  # 🔴 Доти тут стояв рівно один приклад — «returns early when no actuators are
  # available» з піном на `Rails.logger.warn`, — і він ЦЕМЕНТУВАВ дефект: лог, якого
  # ніхто не читає, був єдиним слідом того, що аварійний протокол не виконався. Гірша
  # ж половина класу не мала прикладу взагалі: коли крок протоколу не має свого
  # інструмента, а сусідній має, відповідь іде НАПОЛОВИНУ й виглядає як повний успіх.
  describe "protocol steps that nothing can serve" do
    let(:alert) { create(:ews_alert, :drought, cluster: cluster, tree: tree) }

    it "raises a critical alert instead of a log line when the cluster has no actuators at all" do
      expect { described_class.call(alert) }.not_to change(ActuatorCommand, :count)

      raised = EwsAlert.alert_type_emergency_response_undeliverable
                       .find_by(message_key: "emergency_response_no_actuator")
      expect(raised).to be_present
      expect(raised.severity).to eq("critical")
      expect(raised.message_params).to include("device_type" => "water_valve")
    end

    # 🔴 Найдорожча половина класу: пожежа на кластері, де є полив і НЕМАЄ сирени.
    # Пара «лишається ⊥ відпадає» тут несуча — без неї «алерт створено» не відрізнити
    # від «нічого не поїхало», а саме часткове виконання й читалось як успіх.
    it "fires the valve AND names the missing siren — a half-executed protocol is not a success" do
      valve = create(:actuator, :water_valve, gateway: gateway, state: :idle)
      fire = create(:ews_alert, :fire, cluster: cluster, tree: tree)

      described_class.call(fire)

      expect(ActuatorCommand.where(ews_alert: fire).pluck(:actuator_id).uniq).to eq([ valve.id ])
      raised = EwsAlert.alert_type_emergency_response_undeliverable
                       .find_by(message_key: "emergency_response_no_actuator")
      expect(raised).to be_present
      expect(raised.message_params).to include("device_type" => "fire_siren")
    end

    # Два відсутні інструменти — ДВА факти, не один: кластер, у якому не поставили
    # нічого, мусить дізнатись про обидва кроки протоколу окремо.
    it "reports every unserved step separately" do
      fire = create(:ews_alert, :fire, cluster: cluster, tree: tree)

      described_class.call(fire)

      named = EwsAlert.alert_type_emergency_response_undeliverable
                      .pluck(:message_params).map { _1["device_type"] }
      expect(named).to match_array(%w[fire_siren water_valve])
    end

    # 🔴 Дискримінатор, заради якого фільтр придатності поїхав із SQL у памʼять:
    # «заліза немає» і «залізо є, але недосяжне» — різні дії людини, і доти вони
    # згорталися в один мовчазний `warn`.
    it "tells hardware that was never installed apart from hardware that cannot be reached" do
      silent_gateway = create(:gateway, :offline, cluster: cluster)
      create(:actuator, :water_valve, gateway: silent_gateway, state: :idle)
      create(:actuator, :water_valve, gateway: gateway, state: :maintenance_needed)

      expect { described_class.call(alert) }.not_to change(ActuatorCommand, :count)

      raised = EwsAlert.alert_type_emergency_response_undeliverable
                       .find_by(message_key: "emergency_response_all_unavailable")
      expect(raised).to be_present
      expect(raised.message_params).to include(
        "device_type" => "water_valve", "installed" => 2,
        "silent_gateway" => 1, "out_of_service" => 1
      )
    end

    # ⚖️ founder 2026-09-27 (ARCH.75): шлюз на обслуговуванні непридатний — свіп тиші його
    # свідомо не судить, тож наказ за ним, якщо шлюз змовкне після запису, помер би без сліду.
    # Відмова ПОАКТУАТОРНА, як і стеля пристрою.
    it "does not route an emergency command through a gateway under maintenance" do
      serviced = create(:gateway, :online, cluster: cluster, state: :maintenance)
      valve = create(:actuator, :water_valve, gateway: serviced, state: :idle)

      expect { described_class.call(alert) }.not_to change(ActuatorCommand, :count)

      raised = EwsAlert.alert_type_emergency_response_undeliverable
                       .find_by(message_key: "emergency_response_gateway_maintenance")
      expect(raised.message_params).to include("actuator_id" => valve.id)
    end

    # 🔴 Регресія, яку спіймало адверсарне рев'ю 2026-09-27: фільтр на рівні КРОКУ мовчав,
    # щойно крок обслуговував інший шлюз, — клапан за шлюзом на обслуговуванні лишався без
    # наказу й без сліду.
    it "refuses loudly per actuator even when the step is served elsewhere" do
      serviced = create(:gateway, :online, cluster: cluster, state: :maintenance)
      behind_maintenance = create(:actuator, :water_valve, gateway: serviced, state: :idle)
      served = create(:actuator, :water_valve, gateway: gateway, state: :idle)

      described_class.call(alert)

      expect(ActuatorCommand.where(ews_alert: alert).distinct.pluck(:actuator_id)).to eq([ served.id ])
      raised = EwsAlert.alert_type_emergency_response_undeliverable
                       .find_by(message_key: "emergency_response_gateway_maintenance")
      expect(raised.message_params).to include("actuator_id" => behind_maintenance.id)
    end

    # 🔴 Дві Королеви, одна мовчить: крок обслужено, тож позначено зробленим, і пристрою за мовчазною ця тривога вже
    # нічого не замовить. Без цього сліду він лишався без наказу мовчки.
    it "names the actuator behind a silent gateway when the step is served elsewhere" do
      silent = create(:gateway, :offline, cluster: cluster)
      behind_silence = create(:actuator, :water_valve, gateway: silent, state: :idle)
      served = create(:actuator, :water_valve, gateway: gateway, state: :idle)

      described_class.call(alert)

      expect(ActuatorCommand.where(ews_alert: alert).distinct.pluck(:actuator_id)).to eq([ served.id ])
      raised = EwsAlert.alert_type_emergency_response_undeliverable
      expect(raised.pluck(:message_key, Arel.sql("message_params ->> 'actuator_id'")))
        .to eq([ [ "emergency_response_gateway_silent", behind_silence.id.to_s ] ])
      expect(raised.sole.named_gateway).to eq(silent)
      expect(alert.reload.answered_steps).to eq([ "water_valve" ])
    end

    # Обслуговування лишається власною причиною й тоді, коли шлюз при цьому мовчить: біля нього може стояти людина.
    it "keeps naming maintenance when the serviced gateway is silent too" do
      serviced = create(:gateway, :offline, cluster: cluster, state: :maintenance)
      create(:actuator, :water_valve, gateway: serviced, state: :idle)
      create(:actuator, :water_valve, gateway: gateway, state: :idle)

      described_class.call(alert)

      expect(EwsAlert.alert_type_emergency_response_undeliverable.pluck(:message_key))
        .to eq([ "emergency_response_gateway_maintenance" ])
    end

    # Наказу не дістав ніхто, а одна з причин мине сама: крок лишається незробленим, доки мовчазна Королева не озветься.
    it "leaves the step open for a silent gateway when everyone in reach was refused" do
      create(:actuator, :water_valve, gateway: gateway, state: :idle, max_active_duration_s: 120)
      silent = create(:gateway, :offline, cluster: cluster)
      valve = create(:actuator, :water_valve, gateway: silent, state: :idle)

      described_class.call(alert)
      expect(alert.reload.answered_steps).to eq([])

      silent.update_columns(last_seen_at: Time.current)
      expect { described_class.call(alert) }.to change(ActuatorCommand.where(actuator: valve), :count).by(2)
    end

    # Лист про обслуговування каже, що нинішня тривога наказу не повторить, — тиша такого шлюзу цього не скасовує.
    it "closes that step when the silent gateway is under maintenance" do
      create(:actuator, :water_valve, gateway: gateway, state: :idle, max_active_duration_s: 120)
      serviced = create(:gateway, :offline, cluster: cluster, state: :maintenance)
      create(:actuator, :water_valve, gateway: serviced, state: :idle)

      described_class.call(alert)

      expect(alert.reload.answered_steps).to eq([ "water_valve" ])
    end

    # ⊕ [ARCH.75, ⚖️ founder 2026-10-24] І `faulty`, що ще в межах вікна живості
    # (`available?` його пропускає): втрату звʼязку оголошено, тож наказ лише чекав би
    # прибиральника. Власний ключ — бо й причина інша.
    it "does not route an emergency command through a faulty gateway that still looks online" do
      faulty = create(:gateway, :online, cluster: cluster, state: :faulty)
      valve = create(:actuator, :water_valve, gateway: faulty, state: :idle)

      expect { described_class.call(alert) }.not_to change(ActuatorCommand, :count)

      raised = EwsAlert.alert_type_emergency_response_undeliverable
                       .find_by(message_key: "emergency_response_gateway_faulty")
      expect(raised.message_params).to include("actuator_id" => valve.id)
    end

    # ⊕ [ARCH.75 · ARCH.109] `faulty` без тиші: підпис Королеви не сходиться, тож живості немає, але по накази вона
    # приходить щогодини з чинним HMAC. Відмовити їй — лишити пожежу без сирени за живою Королевою.
    it "routes through a silent faulty gateway that still polls for commands" do
      polling = create(:gateway, :offline, cluster: cluster, state: :faulty, last_poll_at: 5.minutes.ago)
      valve = create(:actuator, :water_valve, gateway: polling, state: :idle)

      expect { described_class.call(alert) }.to change(ActuatorCommand.where(actuator: valve), :count).by(2)
      expect(EwsAlert.where(message_key: %w[emergency_response_gateway_faulty emergency_response_all_unavailable])).to be_empty
    end

    # Звіт про неслужений крок лічить МОВЧАЗНІ шлюзи — Королева, що поллить, до них не належить.
    it "does not count a polling gateway as silent when its actuator is out of service" do
      polling = create(:gateway, :offline, cluster: cluster, state: :faulty, last_poll_at: 5.minutes.ago)
      create(:actuator, :water_valve, gateway: polling, state: :maintenance_needed)

      described_class.call(alert)

      expect(EwsAlert.find_by!(message_key: "emergency_response_all_unavailable").message_params)
        .to include("installed" => 1, "silent_gateway" => 0, "out_of_service" => 1)
    end

    # Межа присуду — `maintenance` і `faulty` (`Gateway::COMMAND_REFUSING_STATES`): шлюз,
    # що оновлює прошивку, свіп тиші судить, тож аварійні накази він отримує, як і раніше.
    it "still routes through a gateway that is updating firmware" do
      updating = create(:gateway, :online, cluster: cluster, state: :updating)
      valve = create(:actuator, :water_valve, gateway: updating, state: :idle)

      expect { described_class.call(alert) }.to change(ActuatorCommand.where(actuator: valve), :count).by(2)
    end

    # 🔴 GREEN-половина (§Guard-craft #52), і без неї клас закритий лише наполовину:
    # усі піни вище стверджують, що алерт Є, тобто over-broad писач — той, що кричить і
    # на ОБСЛУЖЕНОМУ кроці, — лишався б непоміченим. Виміряно мутацією: безумовний
    # виклик червонить рівно двох СУСІДІВ («still dispatches to the sibling», «does not
    # pile up a duplicate»), чиї назви про цю вісь мовчать — тобто механізм тримався на
    # чужих пінах, і наступний рефактор прочитав би ті падіння як «поправити фікстуру».
    it "stays SILENT when every protocol step has a healthy actuator" do
      create(:actuator, :water_valve, gateway: gateway, state: :idle)

      # Ліхтар обовʼязковий: без нього «нуль алертів» не відрізнити від «нічого не
      # виконувалось» — та сама порожня множина, що вже коштувала на `seismic_anomaly`.
      expect { described_class.call(alert) }.to change(ActuatorCommand, :count)
      expect(EwsAlert.alert_type_emergency_response_undeliverable.count).to eq(0)
    end

    # Дедуп ключується на ТИПІ, не на актуаторі — інакше крок, якому нема кому
    # виконуватись, писав би новий рядок на кожну тривогу кластера.
    # Другий тригер — той самий перил на ІНШОМУ дереві: модель не дає двох
    # активних алертів одного типу на одне дерево.
    it "does not pile up a duplicate alert for the same missing device type" do
      second = create(:ews_alert, :drought, cluster: cluster, tree: create(:tree, cluster: cluster))

      described_class.call(alert)
      described_class.call(second)

      expect(EwsAlert.alert_type_emergency_response_undeliverable.count).to eq(1)
    end
  end

  describe "nil organization chain" do
    it "handles nil cluster.organization_id gracefully" do
      alert = create(:ews_alert, :drought, cluster: cluster, tree: tree)
      valve = create(:actuator, :water_valve, gateway: gateway, state: :idle)

      allow(cluster).to receive(:organization_id).and_return(nil)

      expect {
        described_class.call(alert)
      }.to change(ActuatorCommand, :count)
    end
  end

  describe "unknown alert_type" do
    let(:alert) { create(:ews_alert, cluster: cluster, tree: tree, alert_type: :chainsaw_detected, severity: :critical) }

    it "logs info but does not create commands" do
      create(:actuator, :water_valve, gateway: gateway, state: :idle)

      allow(Rails.logger).to receive(:info).with(/Тип тривоги.*обробляється лише сповіщенням/)

      expect {
        described_class.call(alert)
      }.not_to change(ActuatorCommand, :count)

      expect(Rails.logger).to have_received(:info).with(/Тип тривоги.*обробляється лише сповіщенням/)
    end
  end

  describe "insert_all failure" do
    let(:alert) { create(:ews_alert, :drought, cluster: cluster, tree: tree) }

    it "logs error when insert_all fails" do
      create(:actuator, :water_valve, gateway: gateway, state: :idle)

      allow(ActuatorCommand).to receive(:insert_all).and_raise(StandardError, "DB insert failed")

      allow(Rails.logger).to receive(:error).with(/Масове створення наказів провалене/)

      described_class.call(alert)

      expect(Rails.logger).to have_received(:error).with(/Масове створення наказів провалене/)
    end
  end

  # =========================================================================
  # FIRE: MIXED ACTUATOR TYPES (valve + siren)
  # =========================================================================
  describe "fire_detected dispatches both valves and sirens" do
    let(:alert) { create(:ews_alert, :fire, cluster: cluster, tree: tree) }

    it "creates valve AND siren commands for fire alert" do
      # [FW.64] На РЕАЛЬНОМУ каденсі прошивки (1 год) сирену пишуть best-effort і одразу
      # попереджають людину (⚖️ founder 2026-09-27) — запінено окремим прикладом. Тут
      # предметом є ФОРМА протоколу, тож каденс стабимо, щоб попередження не шуміло.
      stub_const("Downlink::PendingQueueService::WORST_CASE_POLL_INTERVAL_S", 60)
      valve = create(:actuator, :water_valve, gateway: gateway, state: :idle)
      siren = create(:actuator, :fire_siren, gateway: gateway, state: :idle)

      described_class.call(alert)

      valve_cmds = ActuatorCommand.where(actuator: valve, ews_alert: alert)
      siren_cmds = ActuatorCommand.where(actuator: siren, ews_alert: alert)

      expect(valve_cmds.count).to eq(4) # 14400 / 3600 = 4
      expect(siren_cmds.count).to eq(1) # 3600 / 3600 = 1
      expect(valve_cmds.pluck(:command_payload).uniq).to eq([ "OPEN_VALVE" ])
      expect(siren_cmds.pluck(:command_payload).uniq).to eq([ "ACTIVATE_SIREN" ])
    end
  end

  # =========================================================================
  # COMMAND ATTRIBUTES (org_id, idempotency, priority, expires_at)
  # =========================================================================
  describe "command attributes" do
    let(:alert) { create(:ews_alert, :drought, cluster: cluster, tree: tree) }

    it "sets organization_id from cluster for Turbo broadcast" do
      create(:actuator, :water_valve, gateway: gateway, state: :idle)

      described_class.call(alert)

      cmd = ActuatorCommand.last
      expect(cmd.organization_id).to eq(cluster.organization_id)
    end

    it "assigns unique idempotency_token to each command" do
      create(:actuator, :water_valve, gateway: gateway, state: :idle)

      described_class.call(alert)

      tokens = ActuatorCommand.where(ews_alert: alert).pluck(:idempotency_token)
      expect(tokens.uniq.size).to eq(tokens.size) # all unique
      expect(tokens).to all(match(/\A[0-9a-f\-]{36}\z/)) # UUID format
    end

    it "sets priority to high for emergency commands" do
      create(:actuator, :water_valve, gateway: gateway, state: :idle)

      described_class.call(alert)

      cmd = ActuatorCommand.last
      expect(cmd.priority).to eq("high")
    end

    # [ARCH.75] TTL більше НЕ фіксовані 15 хв: це вікно РЕЛЕВАНТНОСТІ кроку, тобто
    # твердження про фізику події. Пін на дві різні величини в одному протоколі —
    # інакше «взяли з таблиці» не відрізнити від «знову одна константа».
    it "sets expires_at to the step's relevance window, not a flat constant" do
      create(:actuator, :water_valve, gateway: gateway, state: :idle)

      described_class.call(alert)

      cmd = ActuatorCommand.last
      expect(cmd.expires_at).to be_within(1.minute).of(6.hours.from_now)
    end

    it "gives the siren a SHORTER window than the valve in the same fire protocol" do
      # Каденс стабимо: на РЕАЛЬНОМУ (годинному) сирену пишуть best-effort із
      # попередженням — запінено окремо нижче. Тут перевіряємо, що
      # вікна РІЗНІ, а не що сирена доїжджає.
      stub_const("Downlink::PendingQueueService::WORST_CASE_POLL_INTERVAL_S", 60)
      fire = create(:ews_alert, :fire, cluster: cluster, tree: tree)
      create(:actuator, :water_valve, gateway: gateway, state: :idle)
      create(:actuator, :fire_siren, gateway: gateway, state: :idle)

      described_class.call(fire)

      siren = ActuatorCommand.joins(:actuator).where(ews_alert: fire, actuators: { device_type: :fire_siren }).first
      valve = ActuatorCommand.joins(:actuator).where(ews_alert: fire, actuators: { device_type: :water_valve }).first
      expect(siren.expires_at).to be_within(1.minute).of(15.minutes.from_now)
      expect(valve.expires_at).to be_within(1.minute).of(2.hours.from_now)
    end

    # 🔴 Пін, якого НЕ БУЛО, і саме тому весь клас ARCH.75 прожив непоміченим:
    # `insert_all` обходить валідації, тож спеки роками пінили `duration_seconds`
    # і жодна не питала, чи створений рядок узагалі можна зберегти. Невалідний
    # наказ не вміє ні виконатись, ні померти.
    # ⚠️ Слабкий актуатор у наборі — НЕ декорація: без нього приклад вакуумний.
    # Виміряно мутацією: зі самим лише дефолтним пристроєм (стеля = чанк) зняття
    # перевірки стелі лишає цей пін ЗЕЛЕНИМ, бо в наборі немає нічого, що механізм
    # мусить відкинути. Фільтр доводиться парою «лишається ⊥ відпадає».
    it "creates only commands that pass their own model validations" do
      create(:actuator, :water_valve, gateway: gateway, state: :idle, max_active_duration_s: 120)
      create(:actuator, :water_valve, gateway: gateway, state: :idle)

      described_class.call(alert)

      commands = ActuatorCommand.where(ews_alert: alert)
      expect(commands).to be_any
      expect(commands.reject(&:valid?)).to be_empty
    end
  end

  # =========================================================================
  # [ARCH.75] ГУЧНА ВІДМОВА замість тихого невалідного рядка
  # =========================================================================
  describe "undeliverable physical response" do
    let(:alert) { create(:ews_alert, :drought, cluster: cluster, tree: tree) }

    context "when the protocol exceeds the actuator's physical ceiling" do
      it "issues NO command and raises a critical alert naming both numbers" do
        create(:actuator, :water_valve, gateway: gateway, state: :idle, max_active_duration_s: 120)

        expect { described_class.call(alert) }.not_to change(ActuatorCommand, :count)

        raised = EwsAlert.alert_type_emergency_response_undeliverable.last
        expect(raised.message_key).to eq("emergency_response_over_ceiling")
        expect(raised.severity).to eq("critical")
        expect(raised.message_params).to include("chunk_s" => 3600, "limit_s" => 120)
      end
    end

    # 🔴 Ратифікована поведінка (⚖️ founder 2026-09-27, FW.64), а не побічний ефект: каденс
    # флашу Королеви — компайл-тайм константа прошивки (1 год), тож доставку 15-хвилинної
    # сирени не гарантовано, але вона можлива (перший poll буває й до 900 с). Наказ пишеться
    # best-effort, а людина дістає попередження ОДРАЗУ; доти (⚖️ 2026-08-15) сирену
    # відмовляли наперед. Каденс тут СВІДОМО не стабиться — предметом піна є саме дефолт.
    context "when the response stays relevant for less than the fleet's real poll cadence" do
      it "writes the siren best-effort AND warns at once, naming the cadence rather than the ceiling" do
        create(:actuator, :fire_siren, gateway: gateway, state: :idle)
        fire = create(:ews_alert, :fire, cluster: cluster, tree: tree)

        expect { described_class.call(fire) }
          .to change(ActuatorCommand.where(command_payload: "ACTIVATE_SIREN"), :count).by(1)

        # 🔴 Адресація за КЛЮЧЕМ, не `.last`: у цьому кластері немає клапана, тож
        # пожежний протокол законно лишає ДВА сліди — попередження про сирену й невстановлений
        # полив. Доти приклад брав останній рядок і був би зелений на чужому факті.
        raised = EwsAlert.alert_type_emergency_response_undeliverable
                         .find_by(message_key: "emergency_response_too_slow")
        expect(raised).to be_present
        expect(raised.message_params).to include("relevance_min" => 15, "cadence_min" => 61)
      end

      # Попередження — про ПОДІЮ: стоячий алерт першої пожежі не сміє глушити другу
      # (адверсарне рев'ю 2026-09-27: доти дедуп по актуатору мовчав на кожній наступній).
      # Між пожежами — вікно сирени: у тій самій хвилі друге дерево нового наказу не дає (блок «one fire,
      # many trees» нижче), тож і попереджати нема про що.
      it "warns again on the next fire instead of hiding behind the first warning" do
        create(:actuator, :fire_siren, gateway: gateway, state: :idle)
        first = create(:ews_alert, :fire, cluster: cluster, tree: tree)
        second = nil

        described_class.call(first)
        travel_to(16.minutes.from_now) do
          second = create(:ews_alert, :fire, cluster: cluster, tree: create(:tree, cluster: cluster))
          described_class.call(second)
        end

        warnings = EwsAlert.alert_type_emergency_response_undeliverable.where(message_key: "emergency_response_too_slow")
        expect(warnings.map { _1.message_params["ews_alert_id"] }).to contain_exactly(first.id, second.id)
      end

      # 🔴 Друга пожежа того самого дерева йде ТИМ САМИМ рядком, тож id тривоги події не називає: липневе
      # попередження глушило серпневе.
      it "warns again when the same alert row carries a new fire" do
        create(:actuator, :fire_siren, gateway: gateway, state: :idle)
        fire = create(:ews_alert, :fire, cluster: cluster, tree: tree)
        described_class.call(fire)

        travel_to(16.minutes.from_now) do
          fire.update!(message_key: "fire_recurred",
                       message_params: { temperature_c: 78, fire_limit: 60, crossed_at: Time.current.utc.iso8601 })
          described_class.call(fire)
        end

        warnings = EwsAlert.alert_type_emergency_response_undeliverable.where(message_key: "emergency_response_too_slow")
        expect(warnings.map { _1.message_params["ews_alert_id"] }).to eq([ fire.id, fire.id ])
      end

      # «Поставлено в чергу» пишеться ПІСЛЯ запису: збій `insert_all` не сміє лишити
      # попередження про наказ, якого немає.
      it "does not warn about a command that failed to be written" do
        create(:actuator, :fire_siren, gateway: gateway, state: :idle)
        fire = create(:ews_alert, :fire, cluster: cluster, tree: tree)
        allow(ActuatorCommand).to receive(:insert_all).and_raise(ActiveRecord::StatementInvalid)

        described_class.call(fire)

        expect(EwsAlert.where(message_key: "emergency_response_too_slow")).to be_empty
      end
    end

    # Дзеркало «лишається ⊥ відпадає»: без нього «нуль порушень» не відрізнити
    # від «нуль доставки». Відмова мусить бути ПОАКТУАТОРНОЮ.
    it "still dispatches to the sibling actuator that CAN deliver" do
      weak = create(:actuator, :water_valve, gateway: gateway, state: :idle, max_active_duration_s: 120)
      strong = create(:actuator, :water_valve, gateway: gateway, state: :idle)

      described_class.call(alert)

      served = ActuatorCommand.where(ews_alert: alert).pluck(:actuator_id).uniq
      expect(served).to eq([ strong.id ])
      expect(EwsAlert.alert_type_emergency_response_undeliverable.count).to eq(1)
      expect(EwsAlert.alert_type_emergency_response_undeliverable.last.message_params["actuator_id"]).to eq(weak.id)
    end

    # Другий тригер — ІНШЕ дерево: модель не дає двох активних алертів одного
    # типу на одне дерево, а дедуп тут ключується на ПАРІ (причина, актуатор) —
    # не на алерті, що його спричинив. [ARCH.102] Інакший тип більше не годиться:
    # єдиний інший клапанний протокол (fire) тягне ще й сирену, чий unserved-слід
    # зашумив би лічильник.
    it "does not pile up a duplicate alert for the same actuator and cause" do
      create(:actuator, :water_valve, gateway: gateway, state: :idle, max_active_duration_s: 120)
      second = create(:ews_alert, :drought, cluster: cluster, tree: create(:tree, cluster: cluster))

      described_class.call(alert)
      described_class.call(second)

      expect(EwsAlert.alert_type_emergency_response_undeliverable.count).to eq(1)
    end
  end

  # =========================================================================
  # [ARCH.75] Одна пожежа — багато дерев: тривога на кожне, а сирена й клапан ті самі
  # =========================================================================
  describe "one fire, many trees" do
    let!(:siren) { create(:actuator, :fire_siren, gateway: gateway, state: :idle) }
    let!(:valve) { create(:actuator, :water_valve, gateway: gateway, state: :idle) }

    def fire! = described_class.call(create(:ews_alert, :fire, cluster: cluster, tree: create(:tree, cluster: cluster)))

    def queued(payload) = ActuatorCommand.live_pending.where(command_payload: payload)

    it "queues the protocol once and warns once, however many trees it trips" do
      3.times { fire! }

      expect(queued("ACTIVATE_SIREN").count).to eq(1)
      expect(queued("OPEN_VALVE").count).to eq(4)
      expect(EwsAlert.where(message_key: "emergency_response_too_slow").count).to eq(1)
    end

    # Без подовження пізніше дерево тієї ж хвилі втрачало б шанс, який дала б йому копія: наказ першого
    # протухав би за своїм вікном, а poll приходить уже після нього.
    it "keeps the waiting step alive for the later tree's window, as its own copy would" do
      fire!
      later = 10.minutes.from_now
      travel_to(later) { fire! }

      expect(queued("ACTIVATE_SIREN").sole.expires_at).to be_within(2.seconds).of(later + 15.minutes)
      expect(queued("OPEN_VALVE").pluck(:expires_at)).to all(be_within(2.seconds).of(later + 2.hours))
    end

    # Хвиля скінчилась, щойно Королева забрала бодай один наказ кроку: далі нове дерево — нова пожежа.
    it "gives a tree that ignites after the Queen has started taking the step its own orders" do
      fire!
      queued("ACTIVATE_SIREN").sole.update_columns(status: ActuatorCommand.statuses[:acknowledged])
      queued("OPEN_VALVE").first.update_columns(status: ActuatorCommand.statuses[:acknowledged])

      expect { fire! }.to change { ActuatorCommand.where(actuator: siren).count }.by(1)
        .and change { ActuatorCommand.where(actuator: valve).count }.by(4)
        .and change { EwsAlert.where(message_key: "emergency_response_too_slow").count }.by(1)
    end

    # Листи про шлюз кажуть рівно це: пристрою, за який крок зробив сусід, нинішня тривога наказу вже не дасть, а нова —
    # дасть. Людина за ними вирішує, чи подавати наказ руками.
    { "silent" => { last_seen_at: 3.hours.ago }, "faulty" => { state: :faulty }, "maintenance" => { state: :maintenance } }
      .each do |trouble, attributes|
      it "orders the siren behind a #{trouble} gateway for the next tree, not for the fire already answered" do
        away = create(:gateway, cluster: cluster, **attributes)
        behind = create(:actuator, :fire_siren, gateway: away, state: :idle)
        fire = create(:ews_alert, :fire, cluster: cluster, tree: tree)
        described_class.call(fire)
        expect(EwsAlert.find_by!(message_key: "emergency_response_gateway_#{trouble}").message)
          .to include("a new fire alert in the cluster will order")

        away.update_columns(state: :idle, last_seen_at: Time.current)

        expect { described_class.call(fire.reload) }.not_to change(ActuatorCommand, :count)
        expect { fire! }.to change(ActuatorCommand.where(actuator: behind), :count).by(1)
      end
    end

    # Між читанням черги й подовженням наказ може протухнути чи доїхати; повірити прочитаному означало б
    # лишити пожежу цієї миті без сирени.
    it "writes its own order when the waiting one is gone by the time it is renewed" do
      fire!
      allow(described_class).to receive(:waiting_orders).and_wrap_original do |original, *args|
        original.call(*args).tap { ActuatorCommand.where(actuator: siren).update_all(status: ActuatorCommand.statuses[:failed]) }
      end

      expect { fire! }.to change { ActuatorCommand.where(actuator: siren).count }.by(1)
      expect(queued("ACTIVATE_SIREN").count).to eq(1)
    end

    it "does not take another threat's step, or a human's order, for its own" do
      fire!
      ActuatorCommand.where(actuator: siren).delete_all
      create(:actuator_command, actuator: siren, command_payload: "ACTIVATE_SIREN", duration_seconds: 60, ews_alert: nil)

      expect { fire! }.to change { ActuatorCommand.where(actuator: siren).where.not(ews_alert_id: nil).count }.by(1)
      drought = create(:ews_alert, :drought, cluster: cluster, tree: tree)
      expect { described_class.call(drought) }.to change { ActuatorCommand.where(ews_alert: drought).count }.by(2)
    end
  end

  # =========================================================================
  # [ARCH.59 · ⚖️ 2026-08-20] Вікно релевантності лічиться від події, а не від запису наказу
  # =========================================================================
  describe "a fire whose frame waited for the database" do
    let!(:siren) { create(:actuator, :fire_siren, gateway: gateway, state: :idle) }
    let!(:valve) { create(:actuator, :water_valve, gateway: gateway, state: :idle) }
    let(:too_late) { EwsAlert.where(message_key: "emergency_response_too_late") }

    def fire!(received_at)
      described_class.call(create(:ews_alert, :fire, cluster: cluster, tree: create(:tree, cluster: cluster),
                                                     message_params: { crossed_at: received_at.utc.iso8601 }))
    end

    # 🔴 Доти сирена вмикалась «зараз», за години після вогню, і поливали теж від «зараз».
    it "does not order the step whose window has passed, says so, and orders the rest until ITS end" do
      received_at = 90.minutes.ago
      fire!(received_at)

      expect(ActuatorCommand.where(actuator: siren)).to be_empty
      expect(too_late.sole).to have_attributes(severity: "critical", alert_type: "emergency_response_undeliverable")
      expect(too_late.sole.message_params).to include("device_type" => "fire_siren", "late_min" => 90, "relevance_min" => 15)
      I18n.with_locale(:uk) { expect(too_late.sole.message).to include("НЕ замовлено", "90 хв", "15 хв") }

      expect(ActuatorCommand.where(actuator: valve).pluck(:expires_at)).to all(be_within(2.seconds).of(received_at + 2.hours))
    end

    # Гарантію теж міряють залишком: пів години до кінця вікна проти години до poll-а.
    it "warns about delivery by what is left of the window" do
      fire!(90.minutes.ago)

      warning = EwsAlert.where(message_key: "emergency_response_too_slow").sole
      expect(warning.message_params).to include("actuator_id" => valve.id, "relevance_min" => 30)
    end

    it "tells once per hour of the event, however many trees burned in it" do
      hour = 5.hours.ago.beginning_of_hour
      [ hour + 5.minutes, hour + 25.minutes, hour + 45.minutes ].each { |received_at| fire!(received_at) }

      expect(too_late.map { _1.message_params["device_type"] }).to contain_exactly("fire_siren", "water_valve")

      fire!(hour + 65.minutes)

      expect(too_late.count).to eq(4)
    end

    # Черга не за порядком: старіша подія, оброблена пізніше, вже замовленого кроку не вкорочує.
    it "never shortens a waiting step" do
      fire!(Time.current)

      expect { fire!(10.minutes.ago) }.not_to change { ActuatorCommand.order(:id).pluck(:expires_at) }
    end
  end

  # =========================================================================
  # [ARCH.75] Ієрархія Виживання — сирена мусить ВИЙТИ З ЧЕРГИ першою
  # =========================================================================
  describe "fire dispatch order" do
    # Без стабу каденсу: з ⚖️ FW.64 2026-09-27 сирену пишуть і на реальному каденсі, тож
    # це розкладка продакшну.
    it "puts the siren ahead of the watering chunks in the poll queue" do
      fire = create(:ews_alert, :fire, cluster: cluster, tree: tree)
      create(:actuator, :water_valve, gateway: gateway, state: :idle)
      create(:actuator, :fire_siren, gateway: gateway, state: :idle)

      described_class.call(fire)

      # Королева дренажує лише QUEEN_POLL_MAX_PER_FLUSH=3 накази за флаш, тож
      # п'ята позиція = наступний флаш = смерть по TTL для 15-хвилинного вікна.
      first = ActuatorCommand.where(ews_alert: fire).by_priority.first
      expect(first.command_payload).to eq("ACTIVATE_SIREN")
    end

    # Усередині кроку рядки ділять `created_at`, а Королева бере ≤ 3 накази за флаш:
    # actuator-major вставка віддавала перший флаш чанкам ОДНОГО клапана, і сусід на
    # тому ж шлюзі чекав наступного флашу. Порядок черги = round-robin по актуаторах.
    it "queues the first chunk of every actuator before anyone's second" do
      drought = create(:ews_alert, :drought, cluster: cluster, tree: tree)
      valves = create_list(:actuator, 2, :water_valve, gateway: gateway, state: :idle)

      described_class.call(drought)

      head = ActuatorCommand.where(ews_alert: drought).by_priority.first(2).map(&:actuator_id)
      expect(head).to match_array(valves.map(&:id))
    end
  end

  # =========================================================================
  # [ARCH.75] Парність таблиці протоколів проти обох enum'ів
  # =========================================================================
  # 🔴 Найдешевший гейт цього тракту, і доти його не існувало: `by_device_type.fetch(k, [])`
  # + `return if actuators.empty?` означає, що друкарська помилка в ключі (чи символ
  # замість рядка) дає НУЛЬ команд, НУЛЬ алертів і НУЛЬ логів — тобто аварійний
  # протокол мовчки зникає. `drone_launcher` уже показав, що enum-значення без гілки
  # диспетчеризації в цьому домені трапляється.
  describe "PROTOCOLS parity" do
    it "keys every step by a real Actuator#device_type" do
      declared = described_class::PROTOCOLS.values.flatten.map { _1[:device_type] }.uniq
      expect(declared - Actuator.device_types.keys).to be_empty
    end

    it "keys every protocol by a real EwsAlert#alert_type" do
      expect(described_class::PROTOCOLS.keys.map(&:to_s) - EwsAlert.alert_types.keys).to be_empty
    end

    it "declares a relevance window and a positive duration for every step" do
      described_class::PROTOCOLS.values.flatten.each do |step|
        expect(step[:relevance].to_i).to be > 0, "крок #{step[:payload]} без вікна релевантності"
        expect(step[:duration].to_i).to be > 0, "крок #{step[:payload]} без тривалості"
      end
    end
  end

  # =========================================================================
  # MIXED GATEWAY ONLINE/OFFLINE
  # =========================================================================
  describe "only uses actuators from online gateways" do
    let(:alert) { create(:ews_alert, :drought, cluster: cluster, tree: tree) }

    it "ignores actuators from offline gateways" do
      online_gw = create(:gateway, :online, cluster: cluster)
      offline_gw = create(:gateway, cluster: cluster, last_seen_at: 3.hours.ago)

      online_actuator = create(:actuator, :water_valve, gateway: online_gw, state: :idle)
      _offline_actuator = create(:actuator, :water_valve, gateway: offline_gw, state: :idle)

      described_class.call(alert)

      actuator_ids = ActuatorCommand.where(ews_alert: alert).pluck(:actuator_id).uniq
      expect(actuator_ids).to include(online_actuator.id)
      expect(actuator_ids).not_to include(_offline_actuator.id)
    end

    # Черга в кожної Королеви своя, тож накази мусять піти за ОБИДВА живі шлюзи —
    # «обслужити один шлюз кластера» інакше лишався б зеленим.
    it "serves actuators behind every live gateway of the cluster" do
      second_gateway = create(:gateway, :online, cluster: cluster)
      first_valve = create(:actuator, :water_valve, gateway: gateway, state: :idle)
      second_valve = create(:actuator, :water_valve, gateway: second_gateway, state: :idle)

      described_class.call(alert)

      served = ActuatorCommand.where(ews_alert: alert).distinct.pluck(:actuator_id)
      expect(served).to contain_exactly(first_valve.id, second_valve.id)
    end
  end
end
