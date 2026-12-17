# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

RSpec.describe GenerateClusterInsightWorker, type: :worker do
  let(:cluster) { create(:cluster) }
  let(:tree) { create(:tree, cluster: cluster, status: :active) }
  let(:date) { Date.new(2026, 3, 6) }

  before do
    silence_broadcasts!(:tree_map)
    allow(Turbo::StreamsChannel).to receive(:broadcast_replace_to)

    # create_fraud_alert! — публічний class method; ізоляційний стаб (гард інертний,
    # живого виклику тут немає — носій обох полюсів у сервісному спеку).
    allow(AlertDispatchService).to receive(:create_fraud_alert!)
  end

  describe "#perform" do
    context "with clusters that have telemetry data" do
      before do
        create(:telemetry_log, tree: tree,
          temperature_c: 25.0, voltage_mv: 3500, z_value: 0.5,
          acoustic_events: 0, growth_points: 10,
          bio_status: :homeostasis, metabolism_s: 1000,
          created_at: date.beginning_of_day + 12.hours)
      end

      it "creates tree-level AiInsight for each tree with data" do
        expect {
          described_class.new.perform([ cluster.id ], date.to_s)
        }.to change { AiInsight.where(analyzable_type: "Tree", insight_type: :daily_health_summary).count }.by(1)

        insight = AiInsight.find_by(analyzable: tree, insight_type: :daily_health_summary, target_date: date)
        expect(insight).to be_present
        expect(insight.average_temperature).to eq(25.0)
      end

      it "creates cluster-level AiInsight aggregation" do
        expect {
          described_class.new.perform([ cluster.id ], date.to_s)
        }.to change { AiInsight.where(analyzable_type: "Cluster", insight_type: :daily_health_summary).count }.by(1)

        cluster_insight = AiInsight.find_by(
          analyzable: cluster,
          insight_type: :daily_health_summary,
          target_date: date
        )
        expect(cluster_insight).to be_present
        expect(cluster_insight.summary).to include(cluster.name)
      end

      it "is idempotent — reruns delete and recreate insights" do
        described_class.new.perform([ cluster.id ], date.to_s)
        initial_count = AiInsight.where(insight_type: :daily_health_summary, target_date: date).count
        expect(initial_count).to be > 0

        described_class.new.perform([ cluster.id ], date.to_s)
        final_count = AiInsight.where(insight_type: :daily_health_summary, target_date: date).count

        expect(final_count).to eq(initial_count)
      end

      # [ARCH.59 лік 1] Застарілий `health_index` — навмисне маркер-значення: перерахунок мусить
      # його переписати значенням з ЩОЙНО записаного інсайту доби звіту, і лише тоді.
      context "when the chunk's day is the reporting day" do
        before { travel_to(date + 1.day + 3.hours) }

        it "recalculates its own clusters' health from the fresh daily insight, after writing it" do
          cluster.update_column(:health_index, 0.123)
          # Застарілий інсайт ТІЄЇ Ж доби (стрес 0.4): чанк його видаляє й пише свій. Перерахунок
          # ДО запису дав би 0.6 — тож приклад тримає ПОРЯДОК, а не лише факт виклику.
          create(:ai_insight, analyzable: cluster, insight_type: :daily_health_summary, target_date: date, stress_index: 0.4)
          # Кластер поза чанком: перерахунок не сміє вийти за межі своїх `cluster_ids`.
          other = create(:cluster)
          other.update_column(:health_index, 0.321)

          described_class.new.perform([ cluster.id ], date.to_s)

          # Без прямого сигналу стрес — `nil` [E.64 (Б)], тож чесне здоровʼя сьогодні теж `nil`.
          insight = AiInsight.find_by!(analyzable: cluster, insight_type: :daily_health_summary, target_date: date)
          expected = insight.stress_index && (1.0 - insight.stress_index.to_f).round(2)
          expect(cluster.reload.health_index).to eq(expected)
          expect(other.reload.health_index).to eq(0.321)
        end

        it "logs a failed recalculation without failing the chunk" do
          allow_any_instance_of(Cluster).to receive(:recalculate_health_index!).and_raise(StandardError, "boom")
          allow(Rails.logger).to receive(:warn)

          expect { described_class.new.perform([ cluster.id ], date.to_s) }.not_to raise_error

          expect(Rails.logger).to have_received(:warn).with(/Перерахунок здоровʼя кластера ##{cluster.id}.*boom/)
          expect(AiInsight.where(analyzable: cluster, insight_type: :daily_health_summary, target_date: date)).to exist
        end
      end

      context "when the chunk re-aggregates a past day" do
        before { travel_to(date + 10.days) }

        it "leaves the cached health of the reporting day untouched" do
          cluster.update_column(:health_index, 0.123)

          described_class.new.perform([ cluster.id ], date.to_s)

          expect(cluster.reload.health_index).to eq(0.123)
        end
      end
    end

    context "with clusters that have no telemetry data" do
      it "handles gracefully" do
        expect {
          described_class.new.perform([ cluster.id ], date.to_s)
        }.not_to raise_error
      end

      it "does not create insights" do
        expect {
          described_class.new.perform([ cluster.id ], date.to_s)
        }.not_to change(AiInsight, :count)
      end
    end

    context "with empty cluster_ids" do
      it "handles gracefully" do
        expect {
          described_class.new.perform([], date.to_s)
        }.not_to raise_error
      end
    end

    context "with nonexistent cluster_ids" do
      it "handles gracefully" do
        expect {
          described_class.new.perform([ -1, -2 ], date.to_s)
        }.not_to raise_error
      end
    end

    context "with multiple clusters" do
      let(:cluster2) { create(:cluster) }
      let(:tree2) { create(:tree, cluster: cluster2, status: :active) }

      before do
        create(:telemetry_log, tree: tree,
          temperature_c: 25.0, voltage_mv: 3500, z_value: 0.5,
          acoustic_events: 0, growth_points: 10,
          bio_status: :homeostasis, metabolism_s: 1000,
          created_at: date.beginning_of_day + 12.hours)
        create(:telemetry_log, tree: tree2,
          temperature_c: 30.0, voltage_mv: 4000, z_value: 0.8,
          acoustic_events: 0, growth_points: 20,
          bio_status: :homeostasis, metabolism_s: 1200,
          created_at: date.beginning_of_day + 12.hours)
      end

      it "processes multiple clusters in a single chunk" do
        expect {
          described_class.new.perform([ cluster.id, cluster2.id ], date.to_s)
        }.to change { AiInsight.where(analyzable_type: "Tree", insight_type: :daily_health_summary).count }.by(2)
      end
    end

    # 🔴 Пін на ОГОЛОШЕНУ інертність fraud-гарда й у батч-шляху
    # (`InsightGeneratorService#detect_fraud?` → false: одна виміряна вісь —
    # температура — не є доказом фроду; хвіст доводиться стабом у сервісному спеку).
    context "with the inert fraud guard in batch mode" do
      let(:normal_tree) { create(:tree, cluster: cluster, status: :active) }
      let(:warm_edge_tree) { create(:tree, cluster: cluster, status: :active) }

      before do
        # Два нормальних дерева встановлюють базлайн кластера
        [ tree, normal_tree ].each do |t|
          create(:telemetry_log, tree: t,
            temperature_c: 25.0, voltage_mv: 3500, z_value: 0.5,
            acoustic_events: 0, growth_points: 10,
            bio_status: :homeostasis, metabolism_s: 1000,
            created_at: date.beginning_of_day + 12.hours)
        end

        # Тепле дерево: температура відхиляється >30% від базлайну — одна вісь
        create(:telemetry_log, tree: warm_edge_tree,
          temperature_c: 50.0, voltage_mv: 3500, z_value: 0.5,
          acoustic_events: 0, growth_points: 10,
          bio_status: :homeostasis, metabolism_s: 1000,
          created_at: date.beginning_of_day + 12.hours)
      end

      it "не звинувачує відхильне дерево і не смикає грошовий хвіст" do
        described_class.new.perform([ cluster.id ], date.to_s)

        insight = AiInsight.find_by(
          analyzable: warm_edge_tree,
          insight_type: :daily_health_summary,
          target_date: date
        )
        expect(insight).to be_present
        expect(insight.fraud_detected).to be false
        # ⊥ Ні фродовий 1.0, ні будь-яке інше число: без прямого сигналу стрес `nil` [E.64 (Б)]
        expect(insight.stress_index).to be_nil
        expect(insight.total_growth_points).to eq(10)

        cluster_insight = AiInsight.find_by(
          analyzable: cluster,
          insight_type: :daily_health_summary,
          target_date: date
        )
        expect(cluster_insight.summary).not_to include("фрод")
      end
    end
  end

  describe "sidekiq options" do
    it "uses low queue" do
      expect(described_class.get_sidekiq_options["queue"]).to eq("low")
    end

    it "retries 3 times" do
      expect(described_class.get_sidekiq_options["retry"]).to eq(3)
    end
  end

  describe "error handling" do
    context "when process_cluster_batch raises an error" do
      before do
        allow_any_instance_of(InsightGeneratorService).to receive(:process_cluster_batch)
          .and_raise(StandardError, "DB timeout")
      end

      it "logs the error and re-raises for Sidekiq retry" do
        allow(Rails.logger).to receive(:error).with(/Помилка чанку/)

        expect {
          described_class.new.perform([ cluster.id ], date.to_s)
        }.to raise_error(StandardError, "DB timeout")

        expect(Rails.logger).to have_received(:error).with(/Помилка чанку/)
      end
    end
  end
end
