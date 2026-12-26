# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

RSpec.describe TreeChronicleService do
  let(:organization) { create(:organization) }
  let(:cluster) { create(:cluster, organization: organization) }
  let(:tree) { create(:tree, cluster: cluster) }

  describe ".call" do
    context "with no events" do
      it "returns empty entries and valid pagy" do
        result = described_class.call(tree: tree)

        expect(result[:entries]).to be_empty
        expect(result[:pagy]).to respond_to(:page)
        expect(result[:pagy].count).to eq(0)
      end
    end

    context "with AiInsight events" do
      it "formats homeostasis events when stress_index < 0.2" do
        create(:ai_insight, :daily_health_summary, analyzable: tree,
               target_date: 1.day.ago, stress_index: 0.1, reasoning: { "avg_z" => "24.3" })

        result = described_class.call(tree: tree)
        entry = result[:entries].first

        expect(entry.event_type).to eq(:homeostasis)
        expect(entry.title).to eq("Homeostasis status band")
        expect(entry.severity).to eq(:stable)
        expect(entry.source_type).to eq("AiInsight")
      end

      it "formats stress events when stress_index >= 0.3" do
        create(:ai_insight, :daily_health_summary, analyzable: tree,
               target_date: 1.day.ago, stress_index: 0.5,
               reasoning: { "max_temp" => "42" })

        result = described_class.call(tree: tree)
        entry = result[:entries].first

        expect(entry.event_type).to eq(:stress)
        expect(entry.severity).to eq(:warning)
      end

      it "formats critical stress events when stress_index >= 0.8" do
        create(:ai_insight, :daily_health_summary, analyzable: tree,
               target_date: 1.day.ago, stress_index: 0.85)

        result = described_class.call(tree: tree)
        entry = result[:entries].first

        expect(entry.severity).to eq(:critical)
      end

      it "formats fraud events" do
        create(:ai_insight, :daily_health_summary, analyzable: tree,
               target_date: 1.day.ago, fraud_detected: true,
               reasoning: { "deviation_from_baseline" => "35" })

        result = described_class.call(tree: tree)
        entry = result[:entries].first

        expect(entry.event_type).to eq(:fraud)
        expect(entry.severity).to eq(:critical)
        expect(entry.icon).to eq("\u26A0")
      end

      # ⚖️ [E.64 (Б)] Доба без виміру стресу запису не дістає: `else`-гілка сервісу друкує
      # «Deep Homeostasis» — твердження, якого ніхто не робив. Фрод від стресу не залежить.
      it "writes no entry for a day whose stress was not measured" do
        create(:ai_insight, :daily_health_summary, analyzable: tree,
               target_date: 1.day.ago, stress_index: nil)

        expect(described_class.call(tree: tree)[:entries]).to be_empty
      end

      it "keeps the fraud entry of a day whose stress is nil" do
        create(:ai_insight, :daily_health_summary, analyzable: tree,
               target_date: 1.day.ago, stress_index: nil, fraud_detected: true)

        expect(described_class.call(tree: tree)[:entries].map(&:event_type)).to eq([ :fraud ])
      end
    end

    context "with EwsAlert events" do
      it "formats alert events" do
        create(:ews_alert, tree: tree, cluster: cluster,
               alert_type: :fire_detected, severity: :critical,
               message_key: "hydrological_stress")

        result = described_class.call(tree: tree)
        alert_entry = result[:entries].find { |e| e.event_type == :alert }

        expect(alert_entry).to be_present
        expect(alert_entry.severity).to eq(:critical)
        expect(alert_entry.icon).to include("\u{1F525}")
      end

      it "includes recovery events for resolved alerts" do
        alert = create(:ews_alert, tree: tree, cluster: cluster,
                       alert_type: :severe_drought, severity: :medium,
                       message_key: "hydrological_stress")
        alert.update_columns(status: "resolved", resolved_at: Time.current,
                             resolution_log: [ { "text" => "Rain restored moisture" } ])

        result = described_class.call(tree: tree)
        recovery_entry = result[:entries].find { |e| e.event_type == :recovery }

        expect(recovery_entry).to be_present
        expect(recovery_entry.title).to eq("Incident Resolved")
        expect(recovery_entry.severity).to eq(:stable)
      end

      # 🔴 Ітеруємо РЕАЛЬНІ значення enum'а, а не власний перелік: саме
      # розрив між ними й був дефектом — `EwsAlert` веде словник
      # `low/medium/critical`, а хроніка малює за `stable/info/warning/
      # critical`, тож `:medium` падав у той самий дефолт, що й `:stable`,
      # і тривога середньої тяжкості виглядала як «усе гаразд».
      # Нове значення в enum'і зробить цей приклад червоним — що й треба.
      describe "alert severity translation" do
        # Словник, який ЗНАЄ `Trees::Chronicle` — усе поза ним падає в його
        # дефолтну гілку, тобто малюється як «усе гаразд».
        let(:chronicle_vocabulary) { %i[stable info warning critical] }

        EwsAlert.severities.each_key do |alert_severity|
          it "maps EwsAlert severity #{alert_severity.inspect} into the chronicle vocabulary" do
            create(:ews_alert, tree: tree, cluster: cluster,
                   alert_type: :severe_drought, severity: alert_severity,
                   message_key: "hydrological_stress")

            entry = described_class.call(tree: tree)[:entries]
                                   .find { |e| e.source_type == "EwsAlert" }

            expect(chronicle_vocabulary).to include(entry.severity)
            # Негативна половина несуча: без неї приклад був би зеленим і
            # тоді, коли КОЖНА тяжкість мапиться в один і той самий колір.
            expect(entry.severity).not_to eq(:stable)
          end
        end
      end
    end

    context "with MaintenanceRecord events" do
      it "formats maintenance events" do
        user = create(:user, organization: organization)
        create(:maintenance_record, maintainable: tree, user: user,
               action_type: :inspection, performed_at: 1.day.ago)

        result = described_class.call(tree: tree)
        entry = result[:entries].find { |e| e.event_type == :maintenance }

        expect(entry).to be_present
        expect(entry.severity).to eq(:info)
        expect(entry.icon).to eq("\u2699")
      end
    end

    # ⊕ [DOC-T.131 · W1] Рядки мінту/спалення в хроніці знято разом із гаманцем і транзакціями.

    context "with pagination" do
      before do
        25.times do |i|
          create(:ai_insight, :daily_health_summary, analyzable: tree,
                 target_date: i.days.ago, stress_index: 0.1,
                 model_source: "test_#{i}")
        end
      end

      it "returns paginated results (default 20 per page)" do
        result = described_class.call(tree: tree, page: 1)

        expect(result[:entries].size).to eq(20)
        expect(result[:pagy].count).to eq(25)
        expect(result[:pagy].last).to eq(2)
      end

      it "returns second page" do
        result = described_class.call(tree: tree, page: 2)

        expect(result[:entries].size).to eq(5)
      end
    end

    context "with chronological ordering" do
      it "sorts entries by date descending (newest first)" do
        create(:ai_insight, :daily_health_summary, analyzable: tree,
               target_date: 3.days.ago, stress_index: 0.1, model_source: "old")
        create(:ai_insight, :daily_health_summary, analyzable: tree,
               target_date: 1.day.ago, stress_index: 0.1, model_source: "new")

        result = described_class.call(tree: tree)
        dates = result[:entries].map(&:date)

        expect(dates).to eq(dates.sort.reverse)
      end
    end

    context "with unresolved alerts" do
      it "does not include recovery entry for unresolved alert" do
        create(:ews_alert, tree: tree, cluster: cluster,
               alert_type: :severe_drought, severity: :medium,
               message_key: "hydrological_stress")

        result = described_class.call(tree: tree)
        recovery_entries = result[:entries].select { |e| e.event_type == :recovery }

        expect(recovery_entries).to be_empty
      end
    end

    context "with resolved alert but nil resolved_at" do
      it "does not include recovery entry when resolved_at is nil" do
        alert = create(:ews_alert, tree: tree, cluster: cluster,
                       alert_type: :severe_drought, severity: :medium,
                       message_key: "hydrological_stress")
        alert.update_columns(status: "resolved", resolved_at: nil)

        result = described_class.call(tree: tree)
        recovery_entries = result[:entries].select { |e| e.event_type == :recovery }

        expect(recovery_entries).to be_empty
      end
    end

    context "with stress_index boundary values" do
      it "formats homeostasis for stress_index 0.29 (below stress threshold)" do
        create(:ai_insight, :daily_health_summary, analyzable: tree,
               target_date: 1.day.ago, stress_index: 0.29,
               reasoning: { "avg_z" => "24.3" })

        result = described_class.call(tree: tree)
        entry = result[:entries].first

        expect(entry.event_type).to eq(:homeostasis)
        expect(entry.severity).to eq(:stable)
      end

      it "formats stress for stress_index exactly 0.3" do
        create(:ai_insight, :daily_health_summary, analyzable: tree,
               target_date: 1.day.ago, stress_index: 0.3,
               reasoning: { "max_temp" => "42" })

        result = described_class.call(tree: tree)
        entry = result[:entries].first

        expect(entry.event_type).to eq(:stress)
        expect(entry.severity).to eq(:warning)
      end

      it "formats stress with warning severity for stress_index 0.79" do
        create(:ai_insight, :daily_health_summary, analyzable: tree,
               target_date: 1.day.ago, stress_index: 0.79)

        result = described_class.call(tree: tree)
        entry = result[:entries].first

        expect(entry.severity).to eq(:warning)
      end

      it "formats stress with critical severity for stress_index exactly 0.8" do
        create(:ai_insight, :daily_health_summary, analyzable: tree,
               target_date: 1.day.ago, stress_index: 0.8)

        result = described_class.call(tree: tree)
        entry = result[:entries].first

        expect(entry.severity).to eq(:critical)
      end
    end

    context "with pagination edge cases" do
      it "clamps page to 1 when page is 0" do
        create(:ai_insight, :daily_health_summary, analyzable: tree,
               target_date: 1.day.ago, stress_index: 0.1)

        result = described_class.call(tree: tree, page: 0)
        expect(result[:entries]).not_to be_empty
        expect(result[:pagy].page).to eq(1)
      end

      it "clamps page to 1 when page is negative" do
        create(:ai_insight, :daily_health_summary, analyzable: tree,
               target_date: 1.day.ago, stress_index: 0.1)

        result = described_class.call(tree: tree, page: -5)
        expect(result[:entries]).not_to be_empty
        expect(result[:pagy].page).to eq(1)
      end

      it "clamps per_page to 100 when exceeding maximum" do
        result = described_class.call(tree: tree, per_page: 200)
        # Should not raise, per_page clamped internally
        expect(result[:entries]).to be_an(Array)
      end

      it "clamps per_page to 1 when below minimum" do
        create(:ai_insight, :daily_health_summary, analyzable: tree,
               target_date: 1.day.ago, stress_index: 0.1)
        create(:ai_insight, :daily_health_summary, analyzable: tree,
               target_date: 2.days.ago, stress_index: 0.1, model_source: "test2")

        result = described_class.call(tree: tree, per_page: 0)
        expect(result[:entries].size).to eq(1)
      end

      it "returns empty entries for page beyond total" do
        create(:ai_insight, :daily_health_summary, analyzable: tree,
               target_date: 1.day.ago, stress_index: 0.1)

        # Друга сторінка довша за машинне ціле: `Array#[]` на такому зсуві кидає RangeError, тобто 500.
        expect([ 999, "9" * 30 ].map { |page| described_class.call(tree: tree, page: page)[:entries] }).to all(be_empty)
      end
    end

    # Лісник бачив «не показано: 12» — і не мав куди натиснути: реєстр тривог за деревом не шукає.
    context "when the tree has seen more than one page holds" do
      let!(:alerts) { create_list(:ews_alert, 31, tree: tree, cluster: cluster, status: :resolved, resolved_at: 1.hour.ago) }

      it "leads to every alert and every visit" do
        visits = create_list(:maintenance_record, 21, maintainable: tree)

        first = described_class.call(tree: tree)
        entries = (1..first[:pagy].last).flat_map { |page| described_class.call(tree: tree, page: page)[:entries] }

        expect(entries.group_by(&:source_type).transform_values { |group| group.map(&:source_id).uniq })
          .to match("EwsAlert" => match_array(alerts.map(&:id)), "MaintenanceRecord" => match_array(visits.map(&:id)))
        expect(first[:older_not_shown]).to eq(0)
      end

      # Слова коштують у рази дорожче за рядок бази: складені для всіх, вони тримали б сторінку секундами.
      it "words only the events of the page it returns" do
        allow(TreeChronicle::TextFormatter).to receive(:alert_description).and_call_original

        described_class.call(tree: tree)

        expect(TreeChronicle::TextFormatter).to have_received(:alert_description).at_most(20).times
      end
    end

    # Стеля — твердження: обрізане, подане як повне, читається «доти звітів не було».
    context "when there are more daily summaries than the chronicle reads" do
      def summaries(days)
        days.times { |i| create(:ai_insight, :daily_health_summary, analyzable: tree, target_date: i.days.ago, stress_index: 0.1) }
      end

      it "says how many older ones are not shown" do
        summaries(52)

        expect(described_class.call(tree: tree)).to include(older_not_shown: 2, pagy: have_attributes(count: 50))
      end

      it "claims nothing hidden when they end exactly at the ceiling" do
        summaries(50)

        expect(described_class.call(tree: tree)[:older_not_shown]).to eq(0)
      end
    end

    context "with mixed event sources" do
      it "collects entries from all three sources and sorts chronologically" do
        # Create one entry from each source
        create(:ai_insight, :daily_health_summary, analyzable: tree,
               target_date: 4.days.ago, stress_index: 0.1, model_source: "mixed_test")
        create(:ews_alert, tree: tree, cluster: cluster,
               alert_type: :fire_detected, severity: :critical,
               message_key: "hydrological_stress", created_at: 3.days.ago)
        user = create(:user, organization: organization)
        create(:maintenance_record, maintainable: tree, user: user,
               action_type: :inspection, performed_at: 2.days.ago)

        result = described_class.call(tree: tree)

        event_types = result[:entries].map(&:event_type)
        expect(event_types).to include(:homeostasis, :alert, :maintenance)
        expect(event_types).not_to include(:minting, :burning)

        # Verify chronological order (newest first)
        dates = result[:entries].map(&:date)
        expect(dates).to eq(dates.sort.reverse)
      end
    end
  end

  # Новий вогонь при незакритій старій тривозі пишеться в її рядок (`fire_recurred`): за народженням рядка серпнева
  # пожежа стояла б у липні, а тривалість лічилась би звідти ж.
  describe "a fire that recurred in an old alert" do
    let(:first_fire) { Time.utc(2026, 7, 3, 8) }
    let(:second_fire) { Time.utc(2026, 8, 14, 10, 5) }
    let!(:alert) do
      create(:ews_alert, :fire_recurred, cluster: cluster, tree: tree, created_at: first_fire, crossed_at: second_fire)
    end

    def entries(type) = described_class.call(tree: tree)[:entries].select { |entry| entry.event_type == type }

    it "dates the recurrence by the fire and keeps the first fire on its own day" do
      expect(entries(:alert).map(&:date)).to eq([ second_fire, first_fire ])
      expect(entries(:alert).map(&:title).uniq).to eq([ "Fire Detected" ])
    end

    # Температуру першого вогню повтор переписав: хроніка не приписує йому серпневої.
    it "does not lend the first fire the temperature of the second" do
      recurrence, first = entries(:alert).map(&:description)

      expect(recurrence).to include("85")
      expect(first).to eq("Alert triggered")
    end

    # Вогонь часу обриву переписує рядок старої тривоги іншим ключем — перший вогонь і тоді має власний день.
    it "keeps the first fire on its own day when the row now tells about a late one" do
      alert.update_columns(message_key: "fire_reported_late")

      expect(entries(:alert).map(&:date)).to eq([ second_fire, first_fire ])
    end

    it "counts the duration from the fire that was put out" do
      alert.update_columns(status: "resolved", resolved_at: second_fire + 2.hours)

      expect(entries(:recovery).sole.description).to include("about 2 hours")
    end
  end

  # `resolved_at` повернення зняло, тож без журналу закриття зникало з історії дерева, а повернення не мало де стати.
  describe "a closing taken back by a corrected record" do
    let(:fire_at) { Time.utc(2026, 8, 1, 10) }
    let(:log) do
      [ { "key" => "maintenance_restored", "params" => { "record_id" => 17 }, "at" => "2026-08-01T13:00:00Z" },
        { "key" => "maintenance_withdrawn", "params" => { "record_id" => 17 }, "at" => "2026-08-02T09:00:00Z" } ]
    end
    let!(:alert) { create(:ews_alert, :fire, tree: tree, cluster: cluster, created_at: fire_at, resolution_log: log) }

    def story(viewer: User.new(role: :forester))
      described_class.call(tree: tree, viewer: viewer)[:entries].select { |entry| entry.source_type == "EwsAlert" }
                     .map { |entry| [ entry.event_type, entry.date.utc.iso8601, entry.description ] }.reverse
    end

    it "keeps both moments, and the alarm stands again at the end" do
      told, closed, reopened = story

      expect(story.map(&:first)).to eq(%i[alert recovery alert])
      expect([ told, closed, reopened ].map(&:second)).to eq(%w[2026-08-01T10:00:00Z 2026-08-01T13:00:00Z 2026-08-02T09:00:00Z])
      expect(closed.last).to include("about 3 hours", "#17")
      expect(closed.last).not_to include("Reopened")
      expect(reopened.last).to start_with("Reopened: record #17")
    end

    it "tells of the final closing only what was said after the alarm came back" do
      alert.update_columns(status: "resolved", resolved_at: Time.utc(2026, 8, 2, 12),
                           resolution_log: [ *log, { "text" => "Put out by hand", "at" => "2026-08-02T12:00:00Z" } ])

      expect(story.map(&:first)).to eq(%i[alert recovery alert recovery])
      expect(story.last.last).to include("Put out by hand")
      expect(story.last.last).not_to include("#17")
      # ⚖️ [SEC.18, founder 2026-12-26] Слова людини — не замовникові.
      expect(story(viewer: User.new(role: :subscriber)).last.last).to end_with("Closed by the operator.")
    end

    # Закрили вдруге без жодного слова: останнє слово журналу — про повернення, а не про це закриття.
    it "does not put the return into the mouth of a silent final closing" do
      alert.update_columns(status: "resolved", resolved_at: Time.utc(2026, 8, 2, 12))

      expect(story.last).to eq([ :recovery, "2026-08-02T12:00:00Z", "Incident closed. Duration: 1 day." ])
    end

    # Рядок переписав новий вогонь: від нього назад до старого закриття тривалості не лічать.
    it "gives no duration to a closing older than the fire the row now tells about" do
      alert.destroy!
      create(:ews_alert, :fire_recurred, tree: tree, cluster: cluster, created_at: fire_at, resolution_log: log,
                                         crossed_at: Time.utc(2026, 8, 5, 10))
      closed = story.find { |type, *| type == :recovery }

      expect(closed.last).to include("#17")
      expect(closed.last).not_to include("Duration")
    end
  end

  # Кадр, що перечекав відмову бази, кладе рядок пізніше за вогонь.
  it "dates a fire processed late by the moment it was received" do
    create(:ews_alert, :fire, cluster: cluster, tree: tree, created_at: Time.utc(2026, 8, 15, 2),
                              message_params: { temperature_c: 85, fire_limit: 60, crossed_at: "2026-08-14T13:00:00Z" })

    expect(described_class.call(tree: tree)[:entries].sole.date).to eq(Time.utc(2026, 8, 14, 13))
  end

  # ⚖️ [SEC.37, founder 2026-10-25] Дата події в хроніці — у зоні ділянки дерева: біля опівночі
  # UTC-дата інша.
  describe "entry date in the site zone [SEC.37]" do
    it "dates the visit in the site zone" do
      cluster.update!(time_zone: "Asia/Tokyo")
      create(:maintenance_record, maintainable: tree, performed_at: Time.utc(2026, 5, 23, 20, 0, 0))

      entry = described_class.call(tree: tree)[:entries].find { |e| e.event_type == :maintenance }

      expect(entry.date.to_date).to eq(Date.new(2026, 5, 24))
    end

    # Реєстр тривог друкує ту саму мить у зоні ділянки — хроніка не сміє називати іншу добу.
    it "dates an alert and its recovery in the same site zone" do
      cluster.update!(time_zone: "Asia/Tokyo")
      alert = create(:ews_alert, :fire, cluster: cluster, tree: tree)
      alert.update_columns(created_at: Time.utc(2026, 5, 23, 20), status: "resolved", resolved_at: Time.utc(2026, 5, 24, 16))

      dates = described_class.call(tree: tree)[:entries].to_h { |entry| [ entry.event_type, entry.date.to_date ] }

      expect(dates).to include(alert: Date.new(2026, 5, 24), recovery: Date.new(2026, 5, 25))
    end

    it "dates the visit in an explicitly named UTC for a tree without a site" do
      lone_tree = create(:tree, cluster: nil)
      create(:maintenance_record, maintainable: lone_tree, performed_at: Time.utc(2026, 5, 23, 20, 0, 0))

      entry = described_class.call(tree: lone_tree, viewer: User.new(role: :forester))[:entries].find { |e| e.event_type == :maintenance }

      expect(entry.date.to_date).to eq(Date.new(2026, 5, 23))
      expect(entry.date.time_zone.name).to eq("UTC")
    end
  end
end
