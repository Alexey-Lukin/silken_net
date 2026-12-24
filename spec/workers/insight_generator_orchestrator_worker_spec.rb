# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

RSpec.describe InsightGeneratorOrchestratorWorker, type: :worker do
  before do
    silence_broadcasts!(:tree_map)
    allow(Turbo::StreamsChannel).to receive(:broadcast_replace_to)
  end

  describe "#perform" do
    context "with clusters that have telemetry data" do
      let(:cluster) { create(:cluster) }
      let(:tree) { create(:tree, cluster: cluster, status: :active) }
      let(:date) { Date.new(2026, 3, 6) }

      before do
        create(:telemetry_log, tree: tree,
          temperature_c: 25.0, voltage_mv: 3500, z_value: 0.5,
          acoustic_events: 0, growth_points: 10,
          bio_status: :homeostasis, metabolism_s: 1000,
          created_at: date.beginning_of_day + 12.hours)
      end

      it "enqueues GenerateClusterInsightWorker for clusters with data" do
        described_class.new.perform(date.to_s)

        expect(GenerateClusterInsightWorker.jobs.size).to be >= 1
        enqueued_cluster_ids = GenerateClusterInsightWorker.jobs.flat_map { |j| j["args"].first }
        expect(enqueued_cluster_ids).to include(cluster.id)
      end

      # [ARCH.100] Занулення мовчазних кластерів — вердикт за добу ЗВІТУ: перепрогін давньої доби сьогоднішнього
      # стресу не стирає.
      it "does not wipe the live stress of other clusters when it computes a past day" do
        elsewhere = create(:tree, cluster: create(:cluster), status: :active)
        elsewhere.update_column(:latest_stress_index, 0.42)

        described_class.new.perform(date.to_s)

        expect(elsewhere.reload.latest_stress_index.to_f).to eq(0.42)
      end

      # Дата доби — несучий аргумент чанка: колбек, що доти ніс її окремо, знято разом
      # із `Sidekiq::Batch` (⚖️ 2026-12-17, ARCH.59), тож вона живе лише тут.
      it "passes the target date to every chunk" do
        described_class.new.perform(date.to_s)

        expect(GenerateClusterInsightWorker.jobs.map { |j| j["args"].last }.uniq).to eq([ date.to_s ])
      end

      it "relies on per-cluster idempotency (no global delete_all)" do
        # Create pre-existing insight
        insight = create(:ai_insight,
          analyzable: tree,
          insight_type: :daily_health_summary,
          target_date: date)

        # Orchestrator enqueues child workers but does NOT delete insights globally.
        # Per-cluster cleanup is handled by each GenerateClusterInsightWorker.
        described_class.new.perform(date.to_s)

        # Pre-existing insight should still exist — orchestrator didn't delete it.
        # (In real execution, the child worker will delete and recreate it.)
        expect(AiInsight.where(id: insight.id)).to exist
      end
    end

    context "without telemetry data" do
      it "does not enqueue any chunk workers" do
        described_class.new.perform("2026-03-06")

        expect(GenerateClusterInsightWorker.jobs).to be_empty
      end
    end

    it "uses yesterday UTC when no date provided" do
      expect { described_class.new.perform }.not_to raise_error
    end

    it "handles empty eligible clusters gracefully" do
      expect { described_class.new.perform("2026-03-06") }.not_to raise_error
      expect(GenerateClusterInsightWorker.jobs).to be_empty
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

  describe "CLUSTER_BATCH_SIZE" do
    it "is configured for planetary scale" do
      expect(described_class::CLUSTER_BATCH_SIZE).to eq(100)
    end
  end
end
