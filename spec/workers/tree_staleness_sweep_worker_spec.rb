# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

# [SILENCE-1] Dead-man switch Солдата: аномальна тиша → per-tree field_audit
# («слухай, не карай»), повернення в ефір → машинний resolve (gap-E);
# статус дерева недоторканний — dormant/removed/deceased лишаються людям.
RSpec.describe TreeStalenessSweepWorker, type: :worker do
  subject(:sweep) { described_class.new.perform }

  let(:cluster) { create(:cluster) }

  def silent_tree(silent_for: 25.hours)
    tree = create(:tree, cluster: cluster)
    tree.update_columns(last_seen_at: silent_for.ago)
    tree
  end

  describe "мовчазний вузол" do
    it "створює критичний per-tree field_audit, НЕ чіпаючи статус дерева" do
      tree = silent_tree

      expect { sweep }.to change { EwsAlert.alert_type_field_audit.count }.by(1)

      alert = EwsAlert.alert_type_field_audit.last
      expect(alert.tree_id).to eq(tree.id)
      expect(alert.cluster_id).to eq(cluster.id)
      expect(alert.severity_critical?).to be(true)
      expect(alert.message).to include(tree.did)
      expect(tree.reload.status).to eq("active") # «слухай, не карай» — жодного suspend
    end

    it "не дублює активну ескалацію того ж дерева (другий прохід)" do
      silent_tree
      sweep

      expect { described_class.new.perform }
        .not_to change { EwsAlert.alert_type_field_audit.count }
    end

    # Закриття тиші не спростовує: без паузи нова критична з новим листом ішла б за пʼять хвилин після кожного, а
    # виконавець, якого щойно призначили, лишався б на закритому рядку.
    describe "повістку закрила людина, а дерево далі мовчить" do
      include FleetClock

      let(:summons) { EwsAlert.alert_type_field_audit }

      def close_the_summons(by: create(:user, :forester)) = summons.unresolved.sole.resolve!(user: by)

      it "нагадує за добу, а не наступним проходом — і знову лише раз" do
        silent_tree
        sweep
        close_the_summons

        time_passes(23.hours)
        expect { described_class.new.perform }.not_to change(summons, :count)

        time_passes(2.hours)
        expect { 2.times { described_class.new.perform } }.to change(summons, :count).by(1)
      end

      # Пауза — про ту саму мовчанку: дерево озвалось і замовкло знову — це вже нове питання.
      it "нової мовчанки пауза не ховає" do
        SystemParameter.set(:tree_silence_threshold_hours, 6, value_type: "integer", category: "alerts")
        tree = silent_tree(silent_for: 7.hours)
        sweep
        close_the_summons
        tree.reload.mark_seen!
        time_passes(7.hours)

        expect { described_class.new.perform }.to change(summons, :count).by(1)
      end

      it "закрите машиною паузи не дає" do
        silent_tree
        sweep
        close_the_summons(by: nil)

        expect { described_class.new.perform }.to change(summons, :count).by(1)
      end

      it "повістка з іншої причини, закрита людиною, про тишу не казала нічого" do
        tree = silent_tree
        EwsAlert.escalate_field_audit!(cluster: cluster, tree: tree, message_key: "tamper_suspected")
        close_the_summons

        expect { sweep }.to change(summons, :count).by(1)
      end

      it "пауза одного дерева сусіда не глушить" do
        silent_tree
        sweep
        close_the_summons
        neighbour = silent_tree

        described_class.new.perform

        expect(summons.unresolved.sole.tree).to eq(neighbour)
      end
    end

    # Програна dedup-гонка (`escalate_field_audit!` → nil на RecordNotUnique/
    # RecordInvalid) НЕ рахується як флаг. Гонку двох одночасних проходів у
    # однопотоковому тесті не відтворити, тож пін іде по контракту колаборанта:
    # анти-джойн скоупу дерево пропустив, а створення все одно не відбулось.
    it "не лічить дерево флагнутим, коли ескалацію програно в гонці" do
      silent_tree
      allow(EwsAlert).to receive(:escalate_field_audit!).and_return(nil)

      allow(SilkenNet::Metrics::TREE_SILENCE_TOTAL).to receive(:increment)

      expect { sweep }.not_to change { EwsAlert.alert_type_field_audit.count }

      expect(SilkenNet::Metrics::TREE_SILENCE_TOTAL).not_to have_received(:increment)
    end

    # ⊥ dedup-скоупів (SILENCE-1 факт (2)) живе на рівні моделі — тест
    # «coexists in BOTH directions» в ews_alert_spec; ВОРКЕР же по темному
    # кластеру свідомо не ескалює (dark-cluster suppression нижче).
    it "пропускає легітимно-мовчазні статуси (dormant/removed/deceased)" do
      %i[dormant removed deceased].each do |status|
        tree = create(:tree, cluster: cluster)
        tree.update_columns(status: status, last_seen_at: 25.hours.ago)
      end

      expect { sweep }.not_to change { EwsAlert.alert_type_field_audit.count }
    end

    it "пропускає ніколи-не-бачених (last_seen_at nil — ще не народжений в ефірі)" do
      create(:tree, cluster: cluster, last_seen_at: nil)

      expect { sweep }.not_to change { EwsAlert.alert_type_field_audit.count }
    end

    it "не чіпає вузол у межах порога" do
      silent_tree(silent_for: 23.hours)

      expect { sweep }.not_to change { EwsAlert.alert_type_field_audit.count }
    end

    it "поріг живе у SystemParameter (48h → 25-годинна тиша ще легітимна)" do
      SystemParameter.set(:tree_silence_threshold_hours, 48,
                          value_type: "integer", category: "alerts")
      silent_tree(silent_for: 25.hours)

      expect { sweep }.not_to change { EwsAlert.alert_type_field_audit.count }
    end

    # Fail-safe: misconfig-значення тихо давало б threshold→0 → flag ВСЬОГО флоту.
    it "misconfig-поріг (non-numeric string) → fail-safe до дефолту 24h, НЕ 0" do
      SystemParameter.set(:tree_silence_threshold_hours, "garbage",
                          value_type: "string", category: "alerts")
      fresh = create(:tree, cluster: cluster)
      fresh.update_columns(last_seen_at: 1.hour.ago) # при threshold→0 флагнулось би
      silent_tree(silent_for: 25.hours)              # при дефолті 24h — флагається

      expect { sweep }.to change { EwsAlert.alert_type_field_audit.count }.by(1)
      expect(EwsAlert.alert_type_field_audit.last.tree_id).not_to eq(fresh.id)
    end
  end

  # Анти-шторм: gateway на кластер один, дерев — тисячі; Queen падає → через
  # поріг УВЕСЬ кластер «мовчазний» → без глушника N critical-алертів разом.
  describe "dark-cluster suppression (корельована тиша)" do
    include FleetClock

    let(:summons) { EwsAlert.alert_type_field_audit }

    def queen(last_seen_at:, state: :active) = create(:gateway, cluster: cluster, state: state, last_seen_at: last_seen_at)

    # Дерево, почуте за `before` до того, як Королева замовкла: до її останнього доказу.
    def tree_heard_by(gateway, before: 20.minutes)
      create(:tree, cluster: cluster).tap { |tree| tree.update_columns(last_seen_at: gateway.last_seen_at - before) }
    end

    def gateway_sweep = GatewayStalenessSweepWorker.new.perform

    # Королева замовкла `silent_for` тому; тривогу про це ставить справжній свіп.
    def silent_queen(silent_for:)
      queen(last_seen_at: (Gateway::LIVENESS_WINDOW_S + 60).seconds.ago).tap do |gateway|
        gateway_sweep
        time_passes(silent_for - (Gateway::LIVENESS_WINDOW_S + 60).seconds)
        gateway.reload
      end
    end

    def close_her_alert = EwsAlert.unresolved.alert_type_queen_offline.sole.resolve!(user: create(:user, :forester))

    it "Королева мовчить — жодне з її дерев повістки не дістає" do
      gateway = silent_queen(silent_for: 30.hours)
      3.times { tree_heard_by(gateway) }

      expect { sweep }.not_to change(summons, :count)
    end

    # 🔴 Перший флаш після повернення несе до 50 записів, а решта дерев озветься згодом: без цього кожне ще не почуте
    # дерево діставало критичну тривогу й лист за пʼять хвилин після ремонту.
    it "щойно повернулась — ще не почутих дерев не викликаємо, а за поріг викликаємо" do
      gateway = silent_queen(silent_for: 30.hours)
      3.times { tree_heard_by(gateway) }
      gateway.heard!

      expect { sweep }.not_to change(summons, :count)

      time_passes(25.hours)
      gateway.reload.heard!

      expect { described_class.new.perform }.to change(summons, :count).by(3)
    end

    # 🔴 Доти виняток «нагадування поруч із живою Королевою» приймав за живу сусідку її саму, щойно вона повернулась, —
    # і всі ще не почуті дерева кластера діставали повістки одним проходом.
    describe "повернулась після нагадування" do
      let!(:gateway) { silent_queen(silent_for: 26.hours) }

      before do
        3.times { tree_heard_by(gateway) }
        close_her_alert
        time_passes(25.hours)
        gateway_sweep
      end

      # Ліхтар в обох прикладах: справді нагадування, а не перша тривога.
      it "нагадування закрито поверненням — дерев, яких вона ще не переслала, не викликаємо" do
        gateway.reload.heard!
        expect(EwsAlert.find_by!(message_key: "queen_still_silent").status).to eq("resolved")

        expect { sweep }.not_to change(summons, :count)
      end

      # Свіп дерев випередив повернення в стрій: нагадування ще відкрите, а Королева вже в ефірі.
      it "нагадування ще відкрите — те саме" do
        gateway.reload.mark_seen!
        expect(EwsAlert.unresolved.alert_type_queen_offline.sole.message_key).to eq("queen_still_silent")

        expect { sweep }.not_to change(summons, :count)
      end
    end

    # Закрила людина ще до повернення: кінець мовчанки дописує саме повернення.
    it "тривогу закрито людиною, а Королева повернулась за десять годин — тиша дерев іде від повернення" do
      gateway = silent_queen(silent_for: 14.hours)
      3.times { tree_heard_by(gateway) }
      close_her_alert
      time_passes(10.hours)
      gateway.reload.heard!
      time_passes(20.hours) # від закриття — 30 год, від повернення — 20
      gateway.reload.heard!

      expect { sweep }.not_to change(summons, :count)

      time_passes(5.hours)
      gateway.reload.heard!

      expect { described_class.new.perform }.to change(summons, :count).by(3)
    end

    # 🔴 Відкритий рядок про Королеву, яку вже чути, ховав би це дерево «до тепер» — без кінця.
    it "Королева повернулась на обслуговуванні — дерево, що замовкло ще до неї, за поріг повістку дістає" do
      gateway = silent_queen(silent_for: 14.hours)
      tree_heard_by(gateway)
      gateway.enter_maintenance!
      gateway.mark_seen!

      expect { sweep }.not_to change(summons, :count)

      time_passes(25.hours)
      gateway.reload.heard!

      expect { described_class.new.perform }.to change(summons, :count).by(1)
    end

    # Сусідка чує кластер, тож за кінець цієї мовчанки править лише власне повернення, — і дописати його мусить і цей прохід.
    it "повернулась на обслуговуванні, а тривогу раніше закрила людина — тиша її дерев іде від повернення" do
      gateway = silent_queen(silent_for: 2.hours)
      tree_heard_by(gateway)
      close_her_alert
      gateway.enter_maintenance!
      time_passes(22.hours)
      gateway.reload.mark_seen!
      queen(last_seen_at: 1.minute.ago)
      described_class.new.perform
      time_passes(1.hour)

      expect { described_class.new.perform }.not_to change(summons, :count)
    end

    # Мовчанка забирає з тиші дерева рівно себе: дві години нечутності відкладають повістку на дві години.
    it "дві години мовчанки відкладають повістку на той самий час, а не на добу" do
      gateway = silent_queen(silent_for: Gateway::LIVENESS_WINDOW_S.seconds + 61.seconds + 2.hours)
      tree_heard_by(gateway, before: 23.hours) # тиша 26 год 17 хв, з них чутних — 24 год 17 хв
      other = tree_heard_by(gateway, before: 21.hours)
      gateway.heard!

      expect { sweep }.to change(summons, :count).by(1)
      expect(summons.pluck(:tree_id)).not_to include(other.id)

      time_passes(2.hours)
      gateway.reload.heard!

      expect { described_class.new.perform }.to change(summons, :count).by(1)
    end

    # 🔴 Обидві історії тримали кластер темним без кінця: вкрадене дерево повістки не діставало ніколи.
    { "губить кожен другий годинний флаш" => [ 80.minutes, 40.minutes, 20 ],
      "мовчить щоночі по чотирнадцять годин" => [ 10.hours, 14.hours, 3 ] }.each do |story, (heard_for, silent_for, cycles)|
      it "Королева, що #{story}, сторожа дерев не вимикає" do
        gateway = queen(last_seen_at: Time.current)
        stolen = create(:tree, cluster: cluster)
        stolen.update_columns(last_seen_at: Time.current)

        cycles.times do
          gateway.reload.update_columns(last_seen_at: heard_for.from_now - 80.minutes) # останній флаш перед обривом
          time_passes(heard_for)
          gateway_sweep
          time_passes(silent_for)
          gateway.reload.heard!
          described_class.new.perform
        end

        expect(EwsAlert.alert_type_queen_offline.count).to eq(cycles) # ліхтар: обриви справді були
        expect(summons.sole.tree).to eq(stolen)
      end
    end

    # Рядок тривоги могла закрити людина, його може ще не бути, а на обслуговуванні його й не буває: судимо стан шлюзів.
    %i[faulty active maintenance].each do |state|
      it "кластер, чия єдина Королева (#{state}) не в ефірі, темний і без жодної тривоги" do
        tree_heard_by(queen(last_seen_at: 3.days.ago, state: state))

        expect { sweep }.not_to change(summons, :count)
      end
    end

    describe "у кластері чує інша Королева" do
      let!(:gateway) { silent_queen(silent_for: 30.hours) }

      # Дерева, яких чула лише вона, пояснює ЇЇ мовчанка: без цього за добу після її смерті пішло б по листу на кожне.
      it "дерев, яких не чув ніхто, відколи вона замовкла, не викликаємо, доки тривога про неї відкрита" do
        3.times { tree_heard_by(gateway) }
        queen(last_seen_at: 1.minute.ago)

        expect { sweep }.not_to change(summons, :count)

        time_passes(10.days)
        Gateway.where.not(id: gateway.id).sole.heard!
        gateway_sweep

        expect { described_class.new.perform }.not_to change(summons, :count)
      end

      # 🔴 Королеву A замінено на B, а тривогу про A не закрито: сторож дерев мовчав безстроково.
      it "дерево, яке вона чула вже по тому, повістку дістає — і лише воно" do
        tree_heard_by(gateway)
        heir = queen(last_seen_at: 1.minute.ago)
        stolen = create(:tree, cluster: cluster)
        stolen.update_columns(last_seen_at: 25.hours.ago)

        expect { sweep }.to change(summons, :count).by(1)
        expect(heir.reload).to be_online # ліхтар: чує справді вона
        expect(summons.sole.tree).to eq(stolen)
      end

      # Тривогу закрила людина, тобто цієї Королеви більше не чекають, — і за поріг дерева питають про себе самі.
      it "тривогу закрито, а Королева не повернулась — за поріг дерева дістають повістки, і нагадування їх не глушить" do
        tree_heard_by(gateway)
        heir = queen(last_seen_at: 1.minute.ago)
        close_her_alert

        expect { sweep }.not_to change(summons, :count)

        time_passes(25.hours)
        heir.reload.heard!
        gateway_sweep
        expect(EwsAlert.unresolved.alert_type_queen_offline.sole.message_key).to eq("queen_still_silent") # ліхтар

        expect { described_class.new.perform }.to change(summons, :count).by(1)
      end

      # Нагадування стоїть відкритим, доки його не закриють, тож дерево, що замовкло незадовго до нього, чекало б вічно.
      it "дерево, яке сусідка чула ще за годину до нагадування, повістку дістає" do
        heir = queen(last_seen_at: 1.minute.ago)
        close_her_alert
        time_passes(25.hours)
        heir.reload.heard!
        stolen = create(:tree, cluster: cluster)
        stolen.update_columns(last_seen_at: 1.hour.ago)
        gateway_sweep
        expect(EwsAlert.unresolved.alert_type_queen_offline.sole.message_key).to eq("queen_still_silent") # ліхтар
        time_passes(24.hours)
        heir.reload.heard!

        expect { sweep }.to change(summons, :count).by(1)
        expect(summons.sole.tree).to eq(stolen)
      end
    end

    # Дві Королеви мовчали навперехресть: спільний час віднімається раз, а не двічі.
    it "мовчанки, що накладаються, рахуються один раз" do
      first = queen(last_seen_at: 30.hours.ago)
      second = queen(last_seen_at: 30.hours.ago)
      gateway_sweep
      EwsAlert.alert_type_queen_offline.update_all(created_at: 28.hours.ago)
      tree = create(:tree, cluster: cluster)
      tree.update_columns(last_seen_at: 29.hours.ago)
      time_passes(1.hour) # чули 29 → 28 год тому, далі мовчали обидві
      [ first, second ].each { |gateway| gateway.reload.heard! }
      time_passes(20.hours)
      [ first, second ].each { |gateway| gateway.reload.heard! }

      expect { sweep }.not_to change(summons, :count) # чутних — 21 год

      time_passes(4.hours)
      [ first, second ].each { |gateway| gateway.reload.heard! }

      expect { described_class.new.perform }.to change(summons, :count).by(1) # 25 — а подвійний лік дав би 25 − 29 < 0
    end

    # Батч, що перечекав відмову бази в повторах, пишеться ПІСЛЯ тривоги, а прийнятий до неї.
    it "дерева з батча, записаного вже після тривоги, після повернення не викликаємо" do
      gateway = silent_queen(silent_for: 26.hours)
      late = create(:tree, cluster: cluster)
      late.update_columns(last_seen_at: gateway.last_seen_at + 30.minutes)
      gateway.heard!

      expect { sweep }.not_to change(summons, :count)
    end

    # Рядок про мовчанку народжується тоді, коли її помітили, а не коли вона почалась: лежав увесь стек або шлюз довго
    # стояв на обслуговуванні. Обидва приклади — перший прохід свіпу по довгій перерві.
    describe "мовчанку помічено запізно" do
      it "віднімається все одно від останнього доказу Королеви" do
        gateway = queen(last_seen_at: 40.hours.ago)
        tree_heard_by(gateway)
        gateway_sweep
        gateway.reload.heard!

        expect { sweep }.not_to change(summons, :count)
      end

      # Його голос прийняв той самий шлюз, лише записали пізно: про іншу Королеву він не свідчить.
      it "дерево з батча, записаного по довгій перерві, теж чекає повороту" do
        gateway = queen(last_seen_at: 40.hours.ago)
        gateway_sweep
        create(:tree, cluster: cluster).update_columns(last_seen_at: 30.hours.ago)
        gateway.reload.heard!

        expect { sweep }.not_to change(summons, :count)
      end

      # Обидва рядки народив один прохід, тож порядок їхньої появи про порядок мовчанок не каже нічого.
      it "дві мовчанки, помічені разом, накладаються за часом, а не за номером рядка" do
        queen(last_seen_at: 3.hours.ago)
        tree_heard_by(queen(last_seen_at: 40.hours.ago))
        gateway_sweep
        queen(last_seen_at: 1.minute.ago) # кластер чує третя

        expect { sweep }.not_to change(summons, :count)
      end
    end

    # Часу останнього доказу крик SOS не несе, тож його мовчанка лічиться від самого крику.
    it "крик SOS пояснює тишу дерев так само, як тривога свіпу" do
      gateway = queen(last_seen_at: 30.hours.ago)
      tree_heard_by(gateway)
      create(:ews_alert, cluster: cluster, tree: nil, severity: :critical, alert_type: :queen_uplink_lost,
                         message_key: "queen_uplink_lost", message_params: { uid: gateway.uid }, created_at: 28.hours.ago)
      gateway.heard!

      expect { sweep }.not_to change(summons, :count)

      time_passes(23.hours)
      gateway.reload.heard!

      expect { described_class.new.perform }.to change(summons, :count).by(1) # 2 год 20 хв до крику + 23
    end

    # ⊕ [ARCH.123] Реєстр порожній з «П4 — договір NaaS» Р2 — продюсера немає, а гілку
    # лишено для детектора SILENCE-1. Тож ключ оголошено фікстурою: пін тримає саму гілку
    # глушника, а не ключ, якого вже немає.
    it "активний cluster-level field_audit, що стверджує нечутність, глушить per-tree fan-out" do
      stub_const("EwsAlert::SILENCE_ASSERTING_KEYS", %w[probe_silence])
      EwsAlert.escalate_field_audit!(cluster: cluster, message_key: "probe_silence")
      silent_tree

      expect { sweep }
        .not_to change { EwsAlert.alert_type_field_audit.where.not(tree_id: nil).count }
    end

    # 🔴 [ARCH.110] Дзеркало піна вище, і саме воно несе присуд: cluster-level
    # field_audit, що НЕ стверджує нечутності, глушити тишу не сміє. Доти
    # slash-freeze, порожній баланс і озброєний страховий кандидат викидали ВСІ
    # дерева кластера з dead-man switch'а — тиша гасилась грішми. Живого такого
    # продюсера після зрізу W2 немає, тож ключ вигаданий — фільтр лишається.
    it "cluster-level field_audit поза SILENCE_ASSERTING_KEYS НЕ глушить per-tree fan-out" do
      EwsAlert.escalate_field_audit!(cluster: cluster, message_key: "probe_other_cause")
      silent_tree

      expect { sweep }
        .to change { EwsAlert.alert_type_field_audit.where.not(tree_id: nil).count }.by(1)
    end

    it "cluster-less дерево НЕ глушиться темним чужим кластером (NOT IN NULL-пастка)" do
      silent_queen(silent_for: 30.hours)
      orphan = create(:tree, cluster: nil)
      orphan.update_columns(last_seen_at: 31.hours.ago)

      expect { sweep }.to change { EwsAlert.alert_type_field_audit.count }.by(1)
      expect(EwsAlert.alert_type_field_audit.last.tree_id).to eq(orphan.id)
    end
  end

  describe "повернення в ефір" do
    it "резолвить ескалацію машинно (resolved_by NULL — дискримінатор gap-E)" do
      tree = silent_tree
      sweep
      alert = EwsAlert.alert_type_field_audit.last

      tree.reload.mark_seen! # свіжий last_seen_at → тиша спростована
      described_class.new.perform

      expect(alert.reload.status_resolved?).to be(true)
      expect(alert.resolved_by).to be_nil
      expect(alert.resolution_log.last["key"]).to eq("tree_returned")
      expect(alert.resolution_texts.join).to include(tree.did)
    end

    it "НЕ резолвить cluster-level field_audit (tree_id nil — не наш сигнал)" do
      EwsAlert.escalate_field_audit!(cluster: cluster, message_key: "probe_silence")
      tree = create(:tree, cluster: cluster)
      tree.mark_seen! # свіже дерево в кластері ≠ спростування cluster-level ескалації

      described_class.new.perform

      expect(EwsAlert.alert_type_field_audit.where(tree_id: nil).first.status_active?).to be(true)
    end

    # [SILENCE-1 2026-08-30] Джерельний дискримінатор: «дерево заговорило» спростовує
    # рівно ТИШУ, а не будь-яку per-tree ескалацію. Майбутній продюсер (тут — його
    # фікстура через той самий публічний API) інакше діставав би тихе авто-закриття
    # своїх алертів першим ефіром дерева.
    it "НЕ резолвить per-tree field_audit ЧУЖОГО джерела, коли дерево знову в ефірі" do
      tree = create(:tree, cluster: cluster)
      foreign = EwsAlert.escalate_field_audit!(
        cluster: cluster, tree: tree, message_key: "tamper_suspected"
      )
      tree.mark_seen! # ефір спростовує тишу — не підозру тамперу

      described_class.new.perform

      expect(foreign.reload.status_active?).to be(true)
    end

    it "тримає ескалацію живою, доки вузол мовчить" do
      silent_tree
      sweep

      expect { described_class.new.perform }
        .not_to change { EwsAlert.status_resolved.count }
    end

    # Інакше критичний алерт висів би вічно: last_seen_at такого дерева
    # більше не оновиться, а escalate non-active не чіпає.
    it "резолвить ескалацію, коли флагнуте дерево покинуло active (removed)" do
      tree = silent_tree
      sweep
      alert = EwsAlert.alert_type_field_audit.last

      tree.update_columns(status: :removed) # людське рішення: тиша вже не аномалія
      described_class.new.perform

      expect(alert.reload.status_resolved?).to be(true)
      expect(alert.resolution_log.last["key"]).to eq("tree_left_active")
      expect(alert.resolution_log.last["params"]["status"]).to eq("removed")
      I18n.with_locale(:uk) do
        expect(alert.resolution_texts.join).to include("покинув active")
      end
      expect(alert.resolved_by).to be_nil
    end
  end

  describe "метрики" do
    # Правило P1 каже «повістки відкрито — виїхати слухати», тож ґейдж лічить самі повістки: у глухому кластері їх
    # свідомо немає, а про нього вже кричить P0.
    it "лічить відкриті повістки, а не всі мовчазні дерева" do
      create(:gateway, cluster: cluster, state: :faulty, last_seen_at: 30.hours.ago)
      3.times { silent_tree(silent_for: 30.hours) }
      heard = create(:cluster)
      create(:gateway, cluster: heard, last_seen_at: 1.minute.ago)
      create(:tree, cluster: heard).update_columns(last_seen_at: 30.hours.ago)
      EwsAlert.escalate_field_audit!(cluster: heard, tree: create(:tree, cluster: heard), message_key: "tamper_suspected")

      sweep

      expect(SilkenNet::Metrics::TREES_SILENT.get).to eq(1)
    end

    it "ставить gauge флоту та інкрементить лічильник переходів" do
      silent_tree
      allow(SilkenNet::Metrics::TREE_SILENCE_TOTAL).to receive(:increment)
      allow(SilkenNet::Metrics::TREES_SILENT).to receive(:set).with(1)

      sweep

      expect(SilkenNet::Metrics::TREE_SILENCE_TOTAL).to have_received(:increment)
      expect(SilkenNet::Metrics::TREES_SILENT).to have_received(:set).with(1)
    end
  end
end
