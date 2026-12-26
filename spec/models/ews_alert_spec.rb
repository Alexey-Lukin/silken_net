# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

RSpec.describe EwsAlert, type: :model do
  before do
    allow(AlertNotificationWorker).to receive(:perform_async)
    silence_broadcasts!(:alert_notify, :alert_update, :alert_new)
  end

  # =========================================================================
  # ASSOCIATIONS
  # =========================================================================
  describe "associations" do
    it "belongs to cluster (optional)" do
      association = described_class.reflect_on_association(:cluster)
      expect(association.macro).to eq(:belongs_to)
      expect(association.options[:optional]).to be(true)
    end

    it "belongs to tree (optional)" do
      association = described_class.reflect_on_association(:tree)
      expect(association.macro).to eq(:belongs_to)
      expect(association.options[:optional]).to be(true)
    end

    it "belongs to resolver (optional User)" do
      association = described_class.reflect_on_association(:resolver)
      expect(association.macro).to eq(:belongs_to)
      expect(association.options[:class_name]).to eq("User")
      expect(association.options[:foreign_key]).to eq("resolved_by")
      expect(association.options[:optional]).to be(true)
    end
  end

  # =========================================================================
  # ENUMS
  # =========================================================================
  describe "enums" do
    it "defines status enum with prefix" do
      alert = build(:ews_alert)
      expect(alert).to respond_to(:status_active?)
      expect(alert).to respond_to(:status_resolved?)
      expect(alert).to respond_to(:status_ignored?)
    end

    it "defines severity enum with prefix" do
      alert = build(:ews_alert)
      expect(alert).to respond_to(:severity_low?)
      expect(alert).to respond_to(:severity_medium?)
      expect(alert).to respond_to(:severity_critical?)
    end

    it "defines alert_type enum with prefix" do
      alert = build(:ews_alert)
      expect(alert).to respond_to(:alert_type_severe_drought?)
      expect(alert).to respond_to(:alert_type_fire_detected?)
      expect(alert).to respond_to(:alert_type_system_fault?)
      expect(alert).to respond_to(:alert_type_field_audit?)
    end

    it "defines firmware_fault alert type (SLASH-1: wire vm_error, NOT tamper)" do
      alert = build(:ews_alert, alert_type: :firmware_fault)
      expect(alert).to be_alert_type_firmware_fault
    end
  end

  # [SLASH-1] Dedup cluster-level Field-Audit ескалацій: одна АКТИВНА на кластер —
  # щоденні crons не плодять дубль щодоби.
  describe ".escalate_field_audit!" do
    let(:cluster) { create(:cluster) }

    it "creates an active cluster-level field_audit alert" do
      alert = described_class.escalate_field_audit!(cluster: cluster, message_key: "probe_silence")

      expect(alert).to be_persisted
      expect(alert.alert_type).to eq("field_audit")
      expect(alert.severity).to eq("critical")
      expect(alert.tree_id).to be_nil
    end

    it "skips (returns nil) while an active cluster field_audit already exists" do
      described_class.escalate_field_audit!(cluster: cluster, message_key: "probe_silence")

      expect {
        result = described_class.escalate_field_audit!(cluster: cluster, message_key: "probe_silence")
        expect(result).to be_nil
      }.not_to change(described_class, :count)
    end

    it "creates a fresh escalation after the previous one is resolved" do
      first = described_class.escalate_field_audit!(cluster: cluster, message_key: "probe_silence")
      first.update!(status: :resolved)

      second = described_class.escalate_field_audit!(cluster: cluster, message_key: "probe_silence")
      expect(second).to be_persisted
    end

    it "does not dedup across different clusters" do
      other_cluster = create(:cluster)
      described_class.escalate_field_audit!(cluster: cluster, message_key: "probe_silence")

      expect(described_class.escalate_field_audit!(cluster: other_cluster, message_key: "probe_silence")).to be_persisted
    end

    # 🔴 [ARCH.110] Дедуп тепер за (кластер, ПРИЧИНА). Доти продюсер, що приходив
    # другим, діставав `nil`, а виклик-сайти на `nil` не реагують за побудовою —
    # тобто справжній blackout після іншої причини не був би записаний НІДЕ, хоч
    # це різні причини з різними діями людини. Друга причина тут — вигаданий ключ: живого
    # другого cluster-level продюсера після зрізу W2 немає, а правило дедупу лишається.
    it "не конфлатить РІЗНІ причини на одному кластері" do
      freeze = described_class.escalate_field_audit!(cluster: cluster,
                                                     message_key: "probe_other_cause")
      silence = described_class.escalate_field_audit!(cluster: cluster,
                                                       message_key: "probe_silence")

      expect(freeze).to be_persisted
      expect(silence).to be_persisted
      expect(silence.id).not_to eq(freeze.id)
    end

    # Дзеркало, без якого правило вище знімає анти-спам: ТОЙ САМИЙ продюсер
    # (щоденний cron при тривалому блекауті) дедуплікується далі.
    it "та сама причина дедуплікується, як і доти" do
      described_class.escalate_field_audit!(cluster: cluster, message_key: "probe_other_cause")

      expect(described_class.escalate_field_audit!(cluster: cluster,
                                                   message_key: "probe_other_cause")).to be_nil
    end

    # Програна unique-гонка МУСИТЬ гаситись SAVEPOINT'ом: викликач, що тримає відкриту
    # транзакцію (таким був `arm_candidate!`, знятий зрізом W3; форма лишається) — без requires_new PG-абортована транзакція тихо
    # перетворює імпліцитний COMMIT на ROLLBACK і trigger! зникає без ексепшена.
    it "does not poison an enclosing transaction when losing the unique race (savepoint)" do
      described_class.escalate_field_audit!(cluster: cluster, message_key: "probe_silence")
      # Сліпимо dedup-скан → create! реально б'ється об partial unique index.
      allow(described_class).to receive(:active_cluster_field_audit_for).and_return(nil)

      sibling = nil
      ActiveRecord::Base.transaction do
        sibling = create(:ews_alert, cluster: cluster, alert_type: :fire_detected, severity: :critical)
        expect(described_class.escalate_field_audit!(cluster: cluster, message_key: "probe_silence")).to be_nil
      end

      expect(sibling.reload).to be_persisted # зовнішня транзакція КОМІТНУЛАСЬ
    end
  end

  # [SILENCE-1] Per-tree гілка: dedup тримають модельна валідація + частковий
  # unique-index (..._unique_active_per_tree); скоупи ⊥ cluster-level.
  describe ".escalate_field_audit! (per-tree, SILENCE-1)" do
    let(:cluster) { create(:cluster) }
    let(:tree) { create(:tree, cluster: cluster) }

    it "creates an active per-tree field_audit alert" do
      alert = described_class.escalate_field_audit!(cluster: cluster, tree: tree, message_key: "probe_silence")

      expect(alert).to be_persisted
      expect(alert.alert_type).to eq("field_audit")
      expect(alert.severity).to eq("critical")
      expect(alert.tree_id).to eq(tree.id)
    end

    it "skips (returns nil) while an active per-tree field_audit already exists" do
      described_class.escalate_field_audit!(cluster: cluster, tree: tree, message_key: "probe_silence")

      expect {
        expect(described_class.escalate_field_audit!(cluster: cluster, tree: tree, message_key: "probe_silence")).to be_nil
      }.not_to change(described_class, :count)
    end

    it "coexists with an active cluster-level escalation in BOTH directions (⊥ dedup-скоупи)" do
      cluster_level = described_class.escalate_field_audit!(cluster: cluster, message_key: "probe_silence")
      per_tree = described_class.escalate_field_audit!(cluster: cluster, tree: tree, message_key: "probe_silence")

      expect(cluster_level).to be_persisted
      expect(per_tree).to be_persisted
      # І назад: активний per-tree не блокує новий cluster-level після resolve першого.
      cluster_level.update!(status: :resolved)
      expect(described_class.escalate_field_audit!(cluster: cluster, message_key: "probe_silence")).to be_persisted
    end

    it "does not dedup across different trees" do
      other_tree = create(:tree, cluster: cluster)
      described_class.escalate_field_audit!(cluster: cluster, tree: tree, message_key: "probe_silence")

      expect(
        described_class.escalate_field_audit!(cluster: cluster, tree: other_tree, message_key: "probe_silence")
      ).to be_persisted
    end

    it "creates a fresh escalation after the previous one is resolved" do
      first = described_class.escalate_field_audit!(cluster: cluster, tree: tree, message_key: "probe_silence")
      first.update!(status: :resolved)

      expect(described_class.escalate_field_audit!(cluster: cluster, tree: tree, message_key: "probe_silence")).to be_persisted
    end

    # 🔴 ДРУГИЙ КІНЕЦЬ ДИСКРИМІНАТОРА. `rescue RecordInvalid` ловить ВУЗЬКО —
    # `raise unless tree && e.record.errors.of_kind?(:alert_type, :taken)`, — і доти
    # пінили лише ту гілку, що ковтає (програну гонку). Тобто «вузькість» була
    # заявою без піна: якби гард розширили до голого `rescue RecordInvalid`, жоден
    # приклад не почервонів би, а справжній баг тихо повертав би `nil` замість
    # летіти. Тут пін на протилежний вихід: валідаційний збій, що НЕ є `:taken`,
    # мусить пробити rescue наскрізь.
    it "re-raises a validation failure that is NOT the dedup race (вузьке перехоплення)" do
      allow(described_class).to receive(:active_tree_field_audit_for).and_return(nil)
      invalid = described_class.new(cluster: cluster, tree: tree, severity: :critical,
                                    alert_type: :field_audit, message_key: nil)
      invalid.validate
      expect(invalid.errors.of_kind?(:alert_type, :taken)).to be(false) # не гонка — справжній збій
      allow(described_class).to receive(:create!).and_raise(ActiveRecord::RecordInvalid.new(invalid))

      expect {
        described_class.escalate_field_audit!(cluster: cluster, tree: tree, message_key: "probe_silence")
      }.to raise_error(ActiveRecord::RecordInvalid)
    end

    it "does not poison an enclosing transaction when losing the unique race (savepoint)" do
      described_class.escalate_field_audit!(cluster: cluster, tree: tree, message_key: "probe_silence")
      # Сліпимо dedup-скан → create! б'ється об модельну uniqueness-валідацію
      # (committed-переможець видимий її SELECT'у) → вузький RecordInvalid-rescue
      # (:taken) → nil. TOCTOU-шлях повз валідацію (uncommitted-паралель →
      # RecordNotUnique з індексу) ділить rescue з cluster-гілкою — тест вище.
      allow(described_class).to receive(:active_tree_field_audit_for).and_return(nil)

      sibling = nil
      ActiveRecord::Base.transaction do
        sibling = create(:ews_alert, cluster: cluster, alert_type: :fire_detected, severity: :critical)
        expect(described_class.escalate_field_audit!(cluster: cluster, tree: tree, message_key: "probe_silence")).to be_nil
      end

      expect(sibling.reload).to be_persisted # зовнішня транзакція КОМІТНУЛАСЬ
    end

    # TOCTOU-шлях per-tree гілки ЧЕРЕЗ ІНДЕКС: переможець закомітився ПІСЛЯ
    # валідаційного SELECT'а, але ДО INSERT'а — валідація гонку не бачила (тут це
    # емулює зняття perform_validations), тож дубль бʼється об частковий
    # unique-index → RecordNotUnique → та сама ковтальна гілка, що в cluster-гонки,
    # але лог мусить назвати ДЕРЕВО. Доти tree-половина цього rescue жила без прогону.
    it "swallows a tree-side duplicate that slips past validation (TOCTOU → index), naming the tree" do
      described_class.escalate_field_audit!(cluster: cluster, tree: tree, message_key: "probe_silence")
      allow(described_class).to receive(:active_tree_field_audit_for).and_return(nil)
      allow_any_instance_of(described_class).to receive(:perform_validations).and_return(true)
      allow(Rails.logger).to receive(:info).and_call_original

      expect(
        described_class.escalate_field_audit!(cluster: cluster, tree: tree, message_key: "probe_silence")
      ).to be_nil
      expect(Rails.logger).to have_received(:info).with(/дереву #{Regexp.escape(tree.did)}/)
    end
  end

  # =========================================================================
  # VALIDATIONS
  # =========================================================================
  describe "validations" do
    describe "presence" do
      it "requires severity" do
        alert = build(:ews_alert, severity: nil)
        expect(alert).not_to be_valid
        expect(alert.errors[:severity]).to be_present
      end

      it "requires alert_type" do
        alert = build(:ews_alert, alert_type: nil)
        expect(alert).not_to be_valid
        expect(alert.errors[:alert_type]).to be_present
      end

      it "requires message_key (the message itself is now a render, not a column)" do
        alert = build(:ews_alert, message_key: nil)
        expect(alert).not_to be_valid
        expect(alert.errors[:message_key]).to be_present
        expect(alert.message).to be_nil
      end
    end

    describe "deduplication (Storm Protection)" do
      it "prevents duplicate active alerts for the same tree and alert_type" do
        tree = create(:tree)
        cluster = tree.cluster

        create(:ews_alert, tree: tree, cluster: cluster, alert_type: :fire_detected, status: :active)
        duplicate = build(:ews_alert, tree: tree, cluster: cluster, alert_type: :fire_detected, status: :active)

        expect(duplicate).not_to be_valid
        expect(duplicate.errors[:alert_type]).to include("вже є активним для цього вузла")
      end

      it "allows same alert_type on different trees" do
        cluster = create(:cluster)
        tree_a = create(:tree, cluster: cluster)
        tree_b = create(:tree, cluster: cluster)

        create(:ews_alert, tree: tree_a, cluster: cluster, alert_type: :fire_detected, status: :active)
        second = build(:ews_alert, tree: tree_b, cluster: cluster, alert_type: :fire_detected, status: :active)

        expect(second).to be_valid
      end

      it "allows different alert_types on the same tree" do
        tree = create(:tree)
        cluster = tree.cluster

        create(:ews_alert, tree: tree, cluster: cluster, alert_type: :fire_detected, status: :active)
        second = build(:ews_alert, tree: tree, cluster: cluster, alert_type: :severe_drought, status: :active)

        expect(second).to be_valid
      end

      it "allows duplicate alert_type if previous alert is resolved" do
        tree = create(:tree)
        cluster = tree.cluster

        create(:ews_alert, tree: tree, cluster: cluster, alert_type: :fire_detected, status: :resolved)
        second = build(:ews_alert, tree: tree, cluster: cluster, alert_type: :fire_detected, status: :active)

        expect(second).to be_valid
      end

      it "skips uniqueness check when tree_id is nil (cluster-level alert)" do
        cluster = create(:cluster)

        create(:ews_alert, tree: nil, cluster: cluster, alert_type: :system_fault, status: :active)
        second = build(:ews_alert, tree: nil, cluster: cluster, alert_type: :system_fault, status: :active)

        expect(second).to be_valid
      end

      it "skips uniqueness check for non-active statuses" do
        tree = create(:tree)
        cluster = tree.cluster

        create(:ews_alert, tree: tree, cluster: cluster, alert_type: :fire_detected, status: :ignored)
        second = build(:ews_alert, tree: tree, cluster: cluster, alert_type: :fire_detected, status: :ignored)

        expect(second).to be_valid
      end
    end
  end

  # =========================================================================
  # SCOPES
  # =========================================================================
  describe "scopes" do
    describe ".unresolved" do
      it "returns only active alerts" do
        active = create(:ews_alert, status: :active)
        _resolved = create(:ews_alert, status: :resolved)
        _ignored = create(:ews_alert, status: :ignored)

        expect(described_class.unresolved).to eq([ active ])
      end
    end

    describe ".critical" do
      it "returns only critical active alerts" do
        critical_active = create(:ews_alert, :fire)
        _medium_active = create(:ews_alert, :drought)
        _critical_resolved = create(:ews_alert, severity: :critical, alert_type: :fire_detected, status: :resolved)

        expect(described_class.critical).to eq([ critical_active ])
      end
    end

    # Чотири рядки, на яких розходяться всі хибні ключі: народження рядка, час події й пізніше з цих двох.
    describe ".latest_first" do
      it "orders by the moment people were told, whatever the row or the fire is dated by" do
        plain = create(:ews_alert, created_at: 3.days.ago)
        recurred = create(:ews_alert, :fire_recurred, created_at: 9.days.ago, crossed_at: 2.days.ago)
        late = create(:ews_alert, :fire, created_at: 1.day.ago, message_params: { crossed_at: 4.days.ago.utc.iso8601 })
        late_recurred = create(:ews_alert, :fire_recurred, created_at: 8.days.ago, crossed_at: 6.days.ago, announced_at: 1.hour.ago)

        ordered = described_class.latest_first
        expect(ordered).to eq([ late_recurred, late, recurred, plain ])
        expect(ordered.map(&:announced_at)).to eq(ordered.map(&:announced_at).sort.reverse) # SQL і Ruby — одне правило
      end

      # Вираз індексу й скоупу — одна формула у двох домах: розійдуться — стрічка мовчки сортуватиме всю історію.
      it "is served by its index" do
        plan = described_class.transaction do
          described_class.connection.execute("SET LOCAL enable_sort = off; SET LOCAL enable_seqscan = off")
          described_class.latest_first.limit(3).explain.inspect
        end
        expect(plan).to include("index_ews_alerts_on_announced_at")
      end
    end
  end

  # =========================================================================
  # CALLBACKS
  # =========================================================================
  describe "callbacks" do
    describe "after_create_commit :dispatch_notifications!" do
      it "enqueues AlertNotificationWorker" do
        restore_broadcasts!(:alert_notify)
        create(:ews_alert, :fire)

        expect(AlertNotificationWorker).to have_received(:perform_async).with(kind_of(Integer))
      end
    end

    # [ARCH.59 · лік 3] Мітку знімає лише УСПІШНА постановка; відмова Redis її лишає для свіпу, а
    # дефолт бази — true, тож і рядок повз колбек свіп бачить.
    describe "notification_pending" do
      before { restore_broadcasts!(:alert_notify) }

      it "is cleared once the notification is enqueued" do
        expect(create(:ews_alert, :fire).reload.notification_pending).to be(false)
      end

      it "stays set when Redis refuses the enqueue — the alert itself is committed" do
        allow(AlertNotificationWorker).to receive(:perform_async).and_raise(RedisClient::CannotConnectError)

        expect { create(:ews_alert, :fire) }.to raise_error(RedisClient::CannotConnectError)
        expect(described_class.last.notification_pending).to be(true)
      end

      # Колбеки біжать у порядку оголошення, а відмова Redis обриває решту ланцюга — тож гасіння кешу
      # бейджа (Solid Cache, без TTL) оголошено ДО постановки.
      it "still busts the organization badge cache when Redis refuses the enqueue" do
        cluster = create(:cluster)
        alert = build(:ews_alert, :fire, cluster: cluster)
        expect(cluster.organization.cached_unresolved_alert_count).to eq(0) # прогріває кеш
        allow(AlertNotificationWorker).to receive(:perform_async).and_raise(RedisClient::CannotConnectError)

        expect { alert.save! }.to raise_error(RedisClient::CannotConnectError)
        expect(cluster.organization.cached_unresolved_alert_count).to eq(1)
      end

      it "defaults to true in the database, so a row written past the callbacks stays visible to the sweep" do
        expect(described_class.column_defaults["notification_pending"]).to be(true)
      end
    end


    # 🔴 [INF.26] Дім лічильника переїхав сюди з `DclimateVerificationWorker` (знятий
    # зрізом W3, 2026-12-02), де він стояв ще й під `if result`. Пін навмисно бере тип,
    # якого СТАРИЙ сайт порахувати не міг у принципі: `system_fault` у супутниковий тракт
    # не потрапляв — а метрика зветься «total EWS alerts». Плюс рядок без кластера, бо
    # такі теж лічаться (їх пише монітор скарбниці).
    describe "after_create_commit :count_created_alert" do
      it "counts a cluster-less system_fault (the type the old satellite-gated site never saw)" do
        metric = SilkenNet::Metrics::EWS_ALERTS_TOTAL
        before_val = metric.get(labels: { alert_type: "system_fault" })

        create(:ews_alert, alert_type: :system_fault, severity: :critical, cluster: nil, tree: nil)

        expect(metric.get(labels: { alert_type: "system_fault" }) - before_val).to eq(1)
      end
    end
  end

  # =========================================================================
  # METHODS
  # =========================================================================
  describe "#resolve!" do
    it "sets status and resolved_at" do
      alert = create(:ews_alert, :drought)
      user = create(:user, :forester)

      alert.resolve!(user: user, notes: "Irrigation activated manually")
      alert.reload

      expect(alert).to be_status_resolved
      expect(alert.resolved_at).not_to be_nil
      expect(alert.resolver).to eq(user)
      # [I18N.1] Людська нотатка — text-запис як є (мова резолвера, не каталог).
      expect(alert.resolution_texts(viewer: user)).to eq([ "Irrigation activated manually" ])
    end

    # [I18N.1] У БД лежить КЛЮЧ, не проза; дефолт деривується від агента закриття —
    # доти «Закрито системою» діставав і оператор, що лишив поле порожнім.
    it "logs a system_closed key when neither notes nor resolver are given" do
      alert = create(:ews_alert, :drought)
      alert.resolve!
      alert.reload

      expect(alert.resolution_log.last["key"]).to eq("system_closed")
      I18n.with_locale(:uk) do
        expect(alert.resolution_texts.join).to include("Закрито системою")
      end
    end

    it "logs an operator_closed key when a resolver leaves the note empty" do
      alert = create(:ews_alert, :drought)
      alert.resolve!(user: create(:user, :forester))
      alert.reload

      expect(alert.resolution_log.last["key"]).to eq("operator_closed")
    end

    it "returns true on success" do
      alert = create(:ews_alert, :drought)
      expect(alert.resolve!).to be true
    end

    # 🔒 [SEC.37, 2026-10-24] Запис обслуговування — факт виконаної роботи без стану, тож
    # «закривати» в ньому нічого, а колишній `update_all` переписував нотатки лісника й
    # `performed_at` — момент, із яким `verify` звіряє пульс вузла.
    it "leaves the linked maintenance records untouched" do
      tree = create(:tree)
      alert = create(:ews_alert, cluster: tree.cluster, tree: tree, severity: :critical,
                                 alert_type: :fire_detected, status: :active)
      record = create(:maintenance_record, maintainable: tree, ews_alert: alert, notes: "Звіт лісника")
      performed_at = record.performed_at

      alert.resolve!(user: create(:user, :forester))

      expect(record.reload.notes).to eq("Звіт лісника")
      expect(record.performed_at).to eq(performed_at)
    end

    it "clears the Redis silence filter" do
      alert = create(:ews_alert, :fire)
      silence_key = "ews_silence:#{alert.tree_id}:#{alert.alert_type}"
      Rails.cache.write(silence_key, true)

      alert.resolve!

      expect(Rails.cache.exist?(silence_key)).to be false
    end
  end

  # [SEC.37] Писачі кладуть момент UTC-рядком. Текст стоїть поруч із клітинкою часу ділянки і
  # їде тим самим листом, тож сирий ISO тут — другий годинник на одному екрані.
  describe "moments inside the prose" do
    let(:site) { Cluster.new(name: "Riga-1", time_zone: "Europe/Riga") }

    it "prints a moment parameter in the site zone, whatever its key" do
      # Перелік — із самої локалі: новий ключ із `*_at` потрапляє сюди сам.
      keys = I18n.t("alerts.messages", locale: :en).select { |_key, text| text.to_s.match?(/%\{\w+_at\}/) }
      expect(keys).to include(:queen_silent, :queen_still_silent, :tree_silent, :fire_recurred, :queen_uplink_lost_reported)

      keys.each do |key, text|
        params = text.scan(/%\{(\w+)\}/).flatten.index_with { |name| name.end_with?("_at") ? "2026-12-24T09:00:00Z" : "7" }

        expect(described_class.new(message_key: key.to_s, message_params: params, cluster: site).message)
          .to include("24.12.26 // 11:00 EET"), "ключ #{key} друкує сирий момент"
      end
    end

    it "does the same for the closing notes" do
      alert = described_class.new(cluster: site)
      alert.log_resolution(key: "gateway_returned", params: { uid: "Q1", seen_at: "2026-12-24T09:00:00Z" })

      expect(alert.resolution_texts.first).to include("24.12.26 // 11:00 EET")
    end

    it "names UTC without a site and prints an unknown format as it came" do
      params = { uid: "Q1", silent_for_min: 5 }

      expect(described_class.new(message_key: "queen_silent", message_params: params.merge(last_seen_at: "2026-12-24T09:00:00Z")).message)
        .to include("24.12.26 // 09:00 UTC")
      expect(described_class.new(message_key: "queen_silent", message_params: params.merge(last_seen_at: "учора")).message)
        .to include("учора")
    end
  end

  # Сектор буває з двома Королевами: замовкла одна — дерева, яких чує друга, далі дають дані, і звіт поруч це показує.
  # Тож лист про одну каже лише про її дерева.
  describe "messages about one silent queen" do
    {
      en: /trees heard only through this Queen are unwatched/i,
      uk: /дерева, яких чу(?:ла|є) лише вона, без нагляду/i,
      lv: /koki, kurus dzird(?:ēja)? tikai tā, paliek bez uzraudzības/i,
      lt: /medžiai, kuriuos gird(?:ėjo|i) tik ji, lieka be priežiūros/i
    }.each do |locale, her_trees|
      it "speak of the trees only she heard, never of the whole sector [#{locale}]" do
        texts = GatewayStalenessSweepWorker::SILENCE_KEYS.values.flatten.map { |key| I18n.t("alerts.messages.#{key}", locale: locale) }

        expect(texts).to all(match(her_trees))
      end
    end
  end

  describe "#message (param-label resolve)" do
    # [I18N.1] Параметр несе ВИМІР, мітку збирає читач у локалі глядача. ⊕ [DOC-T.131 · W1]
    # Резолвер `token_type` знято разом із ключами детектора обсягу мінту; механізм свідчить
    # живий резолвер `vcap_mv` [FW.50].
    it "резолвить невимір vcap_mv у мітку локалі глядача, а не друкує нуль мВ" do
      alert = build_stubbed(:ews_alert,
                            message_key: "queen_uplink_lost",
                            message_params: { "uid" => "Q1", "reason" => "lte", "vcap_mv" => 0, "uptime_min" => 5 })

      I18n.with_locale(:uk) do
        expect(alert.message).to include("vcap=Не виміряно")
        expect(alert.message).not_to include("vcap=0")
      end
    end

    it "параметри без резолвера проходять у фразу як є" do
      alert = build_stubbed(:ews_alert,
                            message_key: "queen_uplink_lost",
                            message_params: { "uid" => "Q1", "reason" => "lte", "vcap_mv" => 3300, "uptime_min" => 42 })

      aggregate_failures do
        expect(alert.message).to include("vcap=3300 mV")
        expect(alert.message).to include("uptime=42min")
      end
    end
  end

  describe "#coordinates" do
    it "returns tree coordinates when tree is present" do
      alert = create(:ews_alert, :drought)
      coords = alert.coordinates

      expect(coords).to eq([ alert.tree.latitude, alert.tree.longitude ])
    end

    it "falls back to cluster geo_center when tree has no GPS" do
      cluster = create(:cluster)
      tree = create(:tree, cluster: cluster, latitude: nil, longitude: nil)
      alert = create(:ews_alert, tree: tree, cluster: cluster)

      geo_center = { lat: 50.0, lng: 30.0 }
      allow(cluster).to receive(:geo_center).and_return(geo_center)

      coords = alert.coordinates
      expect(coords).to eq([ 50.0, 30.0 ])
    end

    # Королеву тривога називає `uid`, а стоїть вона за кілометри від центру ділянки.
    describe "an alert about a Queen" do
      let(:cluster) { create(:cluster, geojson_polygon: { "type" => "Polygon", "coordinates" => [ [ [ 31.0, 49.0 ], [ 32.0, 49.0 ], [ 32.0, 50.0 ], [ 31.0, 50.0 ] ] ] }) }
      let(:queen) { create(:gateway, cluster: cluster, latitude: 49.1, longitude: 31.1) }
      let(:alert) { create(:ews_alert, cluster: cluster, tree: nil, alert_type: :queen_offline, message_params: { "uid" => queen.uid }) }

      it "points at the Queen, not at the middle of the sector" do
        expect(alert.coordinates).to eq([ queen.latitude, queen.longitude ])
      end

      it "falls back to the middle of the sector while the Queen has no position" do
        queen.update!(latitude: nil, longitude: nil)

        expect(alert.coordinates).to eq([ 49.5, 31.5 ])
      end
    end

    # 🔴 [ARCH.82] Доти тут стояло `[0.0, 0.0]` «щоб не ламати Leaflet.js» — і
    # три піни цементували це як контракт. Нульова точка не є відсутністю: (0,0)
    # — Гвінейська затока. Ціна не косметична: координати віддає `AlertBlueprint`,
    # тобто це точка, куди їде патруль (до зрізу W3 їх годували ще й у запит про
    # пожежу, чий вердикт лягав на алерт як ДОКАЗ).
    it "віддає nil, коли координат немає — вигаданої точки більше нема" do
      cluster = create(:cluster)
      alert = create(:ews_alert, tree: nil, cluster: cluster)

      allow(cluster).to receive(:geo_center).and_return(nil)

      coords = alert.coordinates
      expect(coords).to be_nil
    end

    # Regression: cluster is optional (одиноке дерево / тестова інсталяція).
    # Раніше друга гілка крашила NoMethodError: undefined method `geo_center'
    # for nil, бо ішла через `cluster.geo_center` без safe-nav.
    it "does not raise when both tree and cluster are nil" do
      alert = build(:ews_alert, tree: nil, cluster: nil)
      expect { alert.coordinates }.not_to raise_error
      expect(alert.coordinates).to be_nil
    end

    it "віддає nil, коли дерево без GPS і кластера немає" do
      tree = create(:tree, latitude: nil, longitude: nil)
      alert = build(:ews_alert, tree: tree, cluster: nil)

      expect { alert.coordinates }.not_to raise_error
      expect(alert.coordinates).to be_nil
    end
  end

  describe "#actionable?" do
    it "returns true for critical fire" do
      alert = create(:ews_alert, :fire)
      expect(alert).to be_actionable
    end

    it "returns true for critical drought" do
      alert = create(:ews_alert, severity: :critical, alert_type: :severe_drought)
      expect(alert).to be_actionable
    end

    it "returns false for medium drought" do
      alert = create(:ews_alert, :drought)
      expect(alert).not_to be_actionable
    end

    it "returns false for a critical non-actionable type" do
      alert = create(:ews_alert, severity: :critical, alert_type: :chainsaw_detected)
      expect(alert).not_to be_actionable
    end

    it "returns false for low fire" do
      alert = create(:ews_alert, severity: :low, alert_type: :fire_detected)
      expect(alert).not_to be_actionable
    end
  end

  # =========================================================================
  # THROTTLING
  # =========================================================================
  describe "broadcast throttling" do
    # 🔴 [UI.4] Пін на НАСЛІДОК, а не на механізм: попередній блок тут пінив
    # саму наявність константи й те, що `should_broadcast?` віддає `false` у
    # вікні, — тобто цементував поведінку, яка й була дефектом.
    #
    # Тротл був **leading-edge з ВИКИДАННЯМ**: перший виклик у вікні проходив,
    # решта гинули. Для сигналу «перечитай сторінку» це втрата саме ОСТАННЬОГО
    # оновлення — а останнє на тривозі це закриття. Ланцюг досяжний двома
    # акторами на ОДНІЙ тривозі: машинний писач (виміряно на супутниковому вердикті,
    # знятому зрізом W3) ставить ключ (сигнал 1), оператор тисне «закрити» в
    # тому ж вікні (сигнал 2 — у нікуди). Власна сторінка оператора оновиться
    # редиректом, а в усіх інших тривога лишиться активною.
    #
    # Гем при цьому вже робить правильну річ: `broadcast_refresh_later_to`
    # обгорнутий у `refresh_debouncer_for(...).debounce`, ключований ІМЕНЕМ
    # СТРІМУ і **trailing-edge** — останній виклик завжди виграє.
    it "сигналить і на оновлення, що йде ОДРАЗУ за попереднім (закриття не губиться)" do
      restore_broadcasts!(:alert_update)

      cluster = create(:cluster)
      alert   = create(:ews_alert, cluster: cluster, tree: nil)

      signals = []
      allow(Turbo::StreamsChannel).to receive(:broadcast_refresh_later_to) { |*args| signals << args }

      alert.log_resolution(text: "машинний запис")
      alert.save!
      after_first = signals.size

      # Ліхтар: без непорожньої першої множини приклад був би зелений на нулі.
      expect(after_first).to be > 0,
                             "перше оновлення не дало жодного сигналу — приклад безпредметний"

      alert.resolve!(notes: "закрито оператором")

      expect(signals.size).to be > after_first,
                              "сигнал про ЗАКРИТТЯ не пішов — чужі відкриті сторінки лишаться з активною тривогою"
    end
  end

  # =========================================================================
  # NIL-SAFE BROADCAST (regression for одиноке дерево / cluster: nil)
  # =========================================================================
  describe "#broadcast_alert_update (nil-safe)" do
    it "is a silent no-op when cluster is nil (no NoMethodError on cluster.organization_id)" do
      # Дозволяємо реальний broadcast_alert_update (знімаємо outer stub) лише
      # для цього прикладу — інакше тест перевіряв би тільки stub.
      restore_broadcasts!(:alert_update)

      alert = create(:ews_alert, tree: nil, cluster: nil)

      # Без guard на `return unless cluster` `cluster.organization_id`
      # підриває NoMethodError при будь-якому update.
      expect { alert.update!(message_key: "hydrological_stress") }.not_to raise_error
    end
  end

  # =========================================================================
  # PRIVATE METHODS
  # =========================================================================
  describe "#clear_silence_filter! (private)" do
    it "deletes the Redis silence key for tree+alert_type" do
      alert = create(:ews_alert, :fire)
      silence_key = "ews_silence:#{alert.tree_id}:#{alert.alert_type}"
      Rails.cache.write(silence_key, true)

      alert.send(:clear_silence_filter!)

      expect(Rails.cache.exist?(silence_key)).to be false
    end

    it "does nothing when tree_id is nil" do
      alert = create(:ews_alert, tree: nil)

      allow(Rails.cache).to receive(:delete)
      alert.send(:clear_silence_filter!)

      expect(Rails.cache).not_to have_received(:delete)
    end
  end

  # =========================================================================
  # FACTORY TRAITS
  # =========================================================================
  describe "factory" do
    it "creates a valid default ews_alert" do
      expect(build(:ews_alert)).to be_valid
    end

    it "creates a valid drought alert" do
      alert = build(:ews_alert, :drought)
      expect(alert).to be_valid
      expect(alert).to be_severity_medium
      expect(alert).to be_alert_type_severe_drought
    end

    it "creates a valid fire alert" do
      alert = build(:ews_alert, :fire)
      expect(alert).to be_valid
      expect(alert).to be_severity_critical
      expect(alert).to be_alert_type_fire_detected
    end
  end

  describe "coordinates when tree is nil" do
    let(:cluster_coord) { create(:cluster) }

    it "falls back to cluster geo_center when tree is nil" do
      alert = create(:ews_alert, cluster: cluster_coord, tree: nil)
      allow(cluster_coord).to receive(:geo_center).and_return({ lat: 50.0, lng: 30.0 })
      expect(alert.coordinates).to eq([ 50.0, 30.0 ])
    end

    it "віддає nil, коли дерева немає, а кластер без geo_center" do
      alert = create(:ews_alert, cluster: cluster_coord, tree: nil)
      allow(cluster_coord).to receive(:geo_center).and_return(nil)
      expect(alert.coordinates).to be_nil
    end
  end

  describe "broadcast_alert_update execution" do
    let(:cluster_bc) { create(:cluster) }

    # 🔴 [UI.4] Тут стояли ТРИ блоки, що пінили знятий `should_broadcast?` —
    # включно з прикладом «skips broadcast when throttle cache exists», тобто
    # сюїта вимагала саме тієї поведінки, яка губила сигнал про закриття
    # тривоги. Живий інваріант — нижче: сигналів РІВНО два (панель кластера ⊥
    # org-список), і жоден із них не `replace`.
    it "sends both refresh signals and never a replace" do
      tree = create(:tree, cluster: cluster_bc)
      restore_broadcasts!(:alert_update)
      allow(Turbo::StreamsChannel).to receive(:broadcast_replace_to)
      allow(Turbo::StreamsChannel).to receive(:broadcast_refresh_later_to)
      alert = create(:ews_alert, cluster: cluster_bc, tree: tree)

      alert.send(:broadcast_alert_update)
      expect(Turbo::StreamsChannel).to have_received(:broadcast_refresh_later_to).twice
      expect(Turbo::StreamsChannel).not_to have_received(:broadcast_replace_to)
    end

    # Пін саме на АДРЕСИ обох сигналів: «броадкаст стався» лишався б зеленим
    # і тоді, коли одна з двох поверхонь випала (саме так `Alerts::Index`
    # роками не бачила нових тривог — продюсер і підписник були на різних
    # стрімах). Плюс негативна половина: жодного рендереного HTML — рядок
    # несе десять `t()` і `TextFormatter`, тож push повернув би локаль
    # продюсера всім підписникам.
    it "signals BOTH surfaces and pushes no rendered markup to either" do
      tree = create(:tree, cluster: cluster_bc)
      restore_broadcasts!(:alert_update)
      allow(Turbo::StreamsChannel).to receive(:broadcast_replace_to)
      allow(Turbo::StreamsChannel).to receive(:broadcast_refresh_later_to)
      alert = create(:ews_alert, cluster: cluster_bc, tree: tree)

      Rails.cache.delete("ews_alert_broadcast_throttle:#{alert.id}")

      alert.send(:broadcast_alert_update)

      expect(Turbo::StreamsChannel).to have_received(:broadcast_refresh_later_to)
        .with("ews_alerts_org_#{cluster_bc.organization_id}_e#{cluster_bc.organization.stream_epoch}")
      expect(Turbo::StreamsChannel).to have_received(:broadcast_refresh_later_to)
        .with([ cluster_bc, :alerts ])
      expect(Turbo::StreamsChannel).not_to have_received(:broadcast_replace_to)
    end

    # Осиротілий кластер. Досяжний лише не-AR записом (`belongs_to :organization`
    # обовʼязковий), АЛЕ два інші продюсери цієї осі його гасять явно, а тут ціна
    # мовчазно змінилась із переїздом на дім імен: до — броадкаст у мертве
    # СПІЛЬНЕ імʼя `ews_alerts_org_`, після — виняток усередині `after_*_commit`,
    # тобто Sidekiq-retry на вже закоміченій тривозі (їх створює й money-шлях).
    # Пін саме на fail-closed: панель кластера жива, org-сигнал просто мовчить.
    it "stays silent on the org stream when the cluster lost its organization" do
      tree = create(:tree, cluster: cluster_bc)
      # ⚠️ `and_call_original` тут ОБОВʼЯЗКОВИЙ, як і в сусідньому прикладі: у
      # цьому файлі метод заглушено, тож без нього `send` бʼє в заглушку й
      # приклад «проходить», не виконавши нічого — саме так він і збрехав під
      # час написання (0 викликів при цілком живому стані).
      restore_broadcasts!(:alert_update)
      alert = create(:ews_alert, cluster: cluster_bc, tree: tree)
      cluster_bc.update_columns(organization_id: nil)
      alert.cluster.reload

      allow(Turbo::StreamsChannel).to receive(:broadcast_refresh_later_to)
      Rails.cache.delete("ews_alert_broadcast_throttle:#{alert.id}")

      expect { alert.send(:broadcast_alert_update) }.not_to raise_error
      expect(Turbo::StreamsChannel).to have_received(:broadcast_refresh_later_to)
        .with([ alert.cluster, :alerts ])
      expect(Turbo::StreamsChannel).not_to have_received(:broadcast_refresh_later_to)
        .with(a_string_matching(/\Aews_alerts_org_/))
    end
  end

  # =========================================================================
  # BROADCAST NEW ALERT (after_create_commit)
  # =========================================================================
  describe "broadcast_new_alert" do
    let(:cluster_bc) { create(:cluster) }

    before do
      restore_broadcasts!(:alert_new)
      allow(Turbo::StreamsChannel).to receive(:broadcast_refresh_later_to)
      allow(Turbo::StreamsChannel).to receive(:broadcast_prepend_later_to)
    end

    it "signals the cluster panel instead of pushing a row into it" do
      tree = create(:tree, cluster: cluster_bc)

      create(:ews_alert, cluster: cluster_bc, tree: tree)

      expect(Turbo::StreamsChannel).to have_received(:broadcast_refresh_later_to)
        .with([ cluster_bc, :alerts ])
      # Негативна половина несуча: панель тримає список як `<div>`-и, тож
      # будь-який повернутий сюди prepend знову вставляв би `<tr>` у `<div>`.
      expect(Turbo::StreamsChannel).not_to have_received(:broadcast_prepend_later_to)
    end

    # Регресія на дірку, що прожила непоміченою: сторінка списку підписана на
    # ОРГ-стрім, а продюсер слав лише в cluster-стрім — обидва кінці існували,
    # адреси не збігались, і нова тривога не з'являлась без перезавантаження.
    it "also signals the organization-wide alert list" do
      tree = create(:tree, cluster: cluster_bc)

      create(:ews_alert, cluster: cluster_bc, tree: tree)

      expect(Turbo::StreamsChannel).to have_received(:broadcast_refresh_later_to)
        .with("ews_alerts_org_#{cluster_bc.organization_id}_e#{cluster_bc.organization.stream_epoch}")
    end

    it "skips broadcast when cluster is nil" do
      create(:ews_alert, cluster: nil, tree: nil)

      expect(Turbo::StreamsChannel).not_to have_received(:broadcast_refresh_later_to)
    end
  end

  # =========================================================================
  # AASM STATE MACHINE
  # =========================================================================
  describe "AASM state machine" do
    let(:cluster) { create(:cluster, organization: create(:organization)) }
    let(:tree) { create(:tree, cluster: cluster) }

    describe "initial state" do
      it "starts as active" do
        alert = build(:ews_alert, cluster: cluster, tree: tree, status: :active)
        expect(alert).to be_active
      end
    end

    describe "AASM #resolve via mark_resolved" do
      it "transitions from active to resolved" do
        alert = create(:ews_alert, cluster: cluster, tree: tree, status: :active)
        alert.resolve!
        expect(alert.reload).to be_resolved
      end

      it "rejects transition from ignored" do
        alert = create(:ews_alert, cluster: cluster, tree: tree)
        alert.update_columns(status: described_class.statuses[:ignored])
        alert.reload
        expect { alert.resolve! }.to raise_error(AASM::InvalidTransition)
      end
    end

    describe "AASM #ignore event" do
      it "transitions from active to ignored" do
        alert = create(:ews_alert, cluster: cluster, tree: tree, status: :active)
        alert.ignore!
        expect(alert.reload).to be_ignored
      end
    end

    describe "AASM #reopen event" do
      it "transitions from resolved to active" do
        alert = create(:ews_alert, cluster: cluster, tree: tree)
        alert.update_columns(status: described_class.statuses[:resolved])
        alert.reload
        alert.reopen!
        expect(alert.reload).to be_active
      end

      # Свіпи тиші читають ці мітки як «людина вже відповіла».
      it "takes the closing marks off, and keeps the trace" do
        alert = create(:ews_alert, cluster: cluster, tree: tree)
        alert.resolve!(user: create(:user), notes: "Closed by mistake.")
        alert.reopen!

        expect(alert.reload).to have_attributes(resolved_at: nil, resolver: nil)
        expect(alert.resolution_texts(viewer: User.new(role: :forester))).to eq([ "Closed by mistake." ])
      end
    end

    # ⚖️ [SEC.18, founder 2026-12-26] Слова людини — лише тому, хто сам працює в лісі.
    describe "#resolution_texts" do
      let(:alert) { described_class.new(resolution_log: [ { "text" => "Smoke from a barbecue" }, { "key" => "maintenance_restored", "params" => { "record_id" => 17 } } ]) }

      it "віддає слова лісникові, адміністраторові й super_admin" do
        texts = %i[forester admin super_admin].map { |role| alert.resolution_texts(viewer: User.new(role: role)).first }

        expect(texts).to all(eq("Smoke from a barbecue"))
      end

      it "замовникові й без глядача каже, що закрив оператор, а машинні записи лишає як є" do
        [ User.new(role: :subscriber), nil ].each do |viewer|
          expect(alert.resolution_texts(viewer: viewer)).to eq([ "Closed by the operator.", "Restored by maintenance (record #17)." ])
        end
      end
    end

    describe "#superseded?" do
      it "sees an active alert about the same tree, and only it" do
        old = create(:ews_alert, :fire, cluster: cluster, tree: tree, status: :resolved)
        create(:ews_alert, cluster: cluster, tree: tree, alert_type: :hardware_fault)
        create(:ews_alert, :fire, cluster: cluster, tree: create(:tree, cluster: cluster))

        expect(old).not_to be_superseded
        create(:ews_alert, :fire, cluster: cluster, tree: tree)
        expect(old).to be_superseded
      end

      # Унікальність тривоги дерева про кластер не питає: дерево могли перенести, поки стара лежала закритою.
      it "sees it after the tree moved to another cluster" do
        old = create(:ews_alert, :fire, cluster: cluster, tree: tree, status: :resolved)
        create(:ews_alert, :fire, cluster: create(:cluster), tree: tree)

        expect(old).to be_superseded
      end

      # Тривога про шлюз дерева не має: дві Королеви одного кластера розрізняє лише `uid`.
      it "does not take another Queen's alert for the same one" do
        old, = %w[SNET-Q-0000000A SNET-Q-0000000B].zip(%i[resolved active]).map do |uid, status|
          create(:ews_alert, cluster: cluster, tree: nil, alert_type: :firmware_fault, status: status,
                             message_key: "gateway_reset_fault", message_params: { uid: uid, cause: "iwdg" })
        end

        expect(old).not_to be_superseded
      end

      # Сирена й клапан стоять на одному шлюзі, а в кроку протоколу, якому нема пристрою, шлюзу немає зовсім.
      { actuator_id: [ 7, 8 ], device_type: %w[fire_siren water_valve] }.each do |subject, (this, other)|
        it "tells two alerts apart by #{subject}" do
          old, = [ [ this, :resolved ], [ other, :active ] ].map do |value, status|
            create(:ews_alert, cluster: cluster, tree: nil, alert_type: :emergency_response_undeliverable, status: status,
                               message_key: "emergency_response_gateway_silent", message_params: { subject => value })
          end
          expect(old).not_to be_superseded

          create(:ews_alert, cluster: cluster, tree: nil, alert_type: :emergency_response_undeliverable,
                             message_key: "emergency_response_gateway_silent", message_params: { subject => this })
          expect(old).to be_superseded
        end
      end
    end

    describe "may_ query methods" do
      it "reports valid transitions from active" do
        alert = build(:ews_alert, cluster: cluster, tree: tree, status: :active)
        expect(alert.may_mark_resolved?).to be true
        expect(alert.may_ignore?).to be true
        expect(alert.may_reopen?).to be false
      end
    end
  end

  # =========================================================================
  # [E.20] ДИСПЕТЧЕРИЗАЦІЯ — «хто зараз на гачку» ⊥ «хто закрив»
  # =========================================================================
  describe "assignment" do
    let(:organization) { create(:organization) }
    let(:forester) { create(:user, :forester, organization: organization) }
    let(:other_forester) { create(:user, :forester, organization: organization) }
    let(:admin) { create(:user, :admin, organization: organization) }
    # Фабрика сама будує cluster+tree — власні `let` тут не потрібні.
    let(:alert) { create(:ews_alert, status: :active) }

    describe "#claim!" do
      it "records the assignee and the moment of joining" do
        freeze_time do
          expect(alert.claim!(forester)).to be_truthy
          expect(alert.reload.assignee).to eq(forester)
          expect(alert.assigned_at).to eq(Time.current)
        end
      end

      # 🔴 Найдорожчий пін групи: `update!` на повторі зсунув би `assigned_at`,
      # тобто другий клік по власній кнопці МОВЧКИ покращував би власний SLA —
      # а саме ним міряють «неприєднання Forester'а до інциденту в SLA» (формула —
      # `04_01 §7`; до зрізу W2 — ще й Кат-A-сигнал слешингу).
      it "is a no-op on re-claim by the same user — the SLA clock must not move" do
        alert.claim!(forester)
        original = alert.reload.assigned_at

        travel 30.minutes do
          expect(alert.claim!(forester)).to be_truthy
          expect(alert.reload.assigned_at).to eq(original)
        end
      end

      it "refuses a claim on an alert someone else already took" do
        alert.claim!(forester)

        expect { alert.claim!(other_forester) }.to raise_error(EwsAlert::AlreadyAssigned)
        expect(alert.reload.assignee).to eq(forester)
      end

      # Гард стану живе на МОДЕЛІ, не лише в кнопці: інакше API фіксував би
      # приєднання після резолюції й отруював метрику, заради якої колонка є.
      it "refuses a claim on a closed alert" do
        alert.resolve!(user: forester)

        expect { alert.reload.claim!(other_forester) }.to raise_error(EwsAlert::AlertClosed)
        expect(alert.reload.assigned_to_id).to be_nil
      end
    end

    describe "#release!" do
      before { alert.claim!(forester) }

      it "clears both halves of the assignment" do
        expect(alert.release!(forester)).to be_truthy
        expect(alert.reload.assignee).to be_nil
        expect(alert.assigned_at).to be_nil
      end

      # Без цієї гілки один хибний клік замикав би тривогу на людині назавжди —
      # тобто ми створили б стан без виходу.
      it "lets an admin release someone else's alert" do
        expect(alert.release!(admin)).to be_truthy
        expect(alert.reload.assignee).to be_nil
      end

      it "refuses release by an unrelated forester" do
        expect { alert.release!(other_forester) }.to raise_error(EwsAlert::NotAssignee)
        expect(alert.reload.assignee).to eq(forester)
      end
    end
  end

  # Дім алерту про газ оракульного гаманця: ідентичність — ПАРА (мережа, підписант), тож і
  # дедуп, і одужання мусять бути рівно завширшки з парою — ні вужчі, ні ширші. Живий
  # продюсер один (семплер якоря, ethereum/anchor; грошовий монітор знято зрізом W1).
  # 🔴 Сусіди нижче — фікстури, і кожен відрізняється від пари РІВНО ОДНІЄЮ віссю
  # (`ssot-maintenance` guard-craft #187): сусід, що різниться обома осями, пропустив би
  # мутанта, який ключує лише одну з них.
  describe "газ оракульного гаманця — .oracle_balance_low! / .oracle_balance_recovered!" do
    let(:pair) { { network: "ethereum", signer: "anchor" } }
    let(:same_network) { { network: "ethereum", signer: "other_signer" } }
    let(:same_signer) { { network: "other_network", signer: "anchor" } }
    let(:low) { { balance: "0.001000", currency: "ETH", min_threshold: "0.010000", ratio: 0.1 } }

    it "піднімає один активний алерт на пару і мовчить на дублі" do
      first = described_class.oracle_balance_low!(**pair, **low)

      expect(first).to be_persisted
      expect(first.message_params).to include("network" => "ethereum", "signer" => "anchor", "ratio" => 0.1)
      expect(described_class.oracle_balance_low!(**pair, **low)).to be_nil
      expect(described_class.where(message_key: "oracle_balance_low").count).to eq(1)
    end

    it "тримає пари нарізно — сусід по одній осі дедупом не є" do
      described_class.oracle_balance_low!(**same_network, **low)
      described_class.oracle_balance_low!(**same_signer, **low)

      expect(described_class.oracle_balance_low!(**pair, **low)).to be_persisted
    end

    it "закриває лише алерт своєї пари" do
      mine = described_class.oracle_balance_low!(**pair, **low)
      by_signer = described_class.oracle_balance_low!(**same_network, **low)
      by_network = described_class.oracle_balance_low!(**same_signer, **low)

      closed = described_class.oracle_balance_recovered!(**pair, balance: "0.500000", threshold: "0.010000",
                                                                 currency: "ETH")

      expect(closed).to eq(mine)
      expect(mine.reload.status).to eq("resolved")
      expect(mine.resolution_log.last["key"]).to eq("oracle_balance_recovered")
      expect(by_signer.reload.status).to eq("active")
      expect(by_network.reload.status).to eq("active")
    end

    it "повертає nil, коли закривати нічого" do
      expect(described_class.oracle_balance_recovered!(**pair, balance: "0.5", threshold: "0.01", currency: "ETH"))
        .to be_nil
    end

    it "після закриття дозволяє підняти наступний" do
      described_class.oracle_balance_low!(**pair, **low)
      described_class.oracle_balance_recovered!(**pair, balance: "0.5", threshold: "0.01", currency: "ETH")

      expect(described_class.oracle_balance_low!(**pair, **low)).to be_persisted
    end
  end
end
