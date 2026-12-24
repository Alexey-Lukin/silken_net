# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

RSpec.describe DailyAggregationWorker, type: :worker do
  before do
    allow(Turbo::StreamsChannel).to receive(:broadcast_replace_to)
  end

  def orchestrated_days = InsightGeneratorOrchestratorWorker.jobs.map { |job| job["args"].first }

  describe "#perform" do
    context "when telemetry data exists" do
      before do
        tree = create(:tree, status: :active)
        create(:telemetry_log, tree: tree,
          temperature_c: 25.0, voltage_mv: 3500, z_value: 0.5,
          acoustic_events: 0, growth_points: 10,
          bio_status: :homeostasis, metabolism_s: 1000,
          created_at: Date.new(2026, 3, 6).beginning_of_day + 12.hours)
      end

      it "enqueues InsightGeneratorOrchestratorWorker with target date" do
        described_class.new.perform("2026-03-06")

        expect(InsightGeneratorOrchestratorWorker.jobs.size).to eq(1)
        expect(InsightGeneratorOrchestratorWorker.jobs.first["args"]).to eq([ "2026-03-06" ])
      end

      # Тік аргументу не несе, тож добу він мусить ЗАФІКСУВАТИ: доти її рахував кожен повтор наново, і Retry
      # з DeadSet після півночі UTC звітував успіх за іншу добу, а доба збою лишалась порожньою.
      it "pins the day at the tick, so a retry past midnight still computes that day" do
        create(:telemetry_log, tree: create(:tree, status: :active), created_at: Time.utc(2026, 12, 20, 12))

        travel_to(Time.utc(2026, 12, 21, 1)) { described_class.new.perform }
        expect(described_class.jobs.map { |job| job["args"] }).to eq([ [ "2026-12-20" ] ])

        travel_to(Time.utc(2026, 12, 22, 7)) { described_class.drain }
        expect(orchestrated_days).to eq([ "2026-12-20" ])
      end

      it "does not directly chain ClusterHealthCheckWorker (handled by batch callback)" do
        described_class.new.perform("2026-03-06")

        expect(ClusterHealthCheckWorker.jobs).to be_empty
      end
    end

    # О 01:00 лежав Redis чи сама машина — тіку не було, і доби не наздоганяв ніхто: sidekiq-scheduler пропущеного
    # не повторює.
    context "when an earlier tick was missed" do
      let(:tree) { create(:tree, status: :active) }

      before do
        [ 18, 19, 20 ].each { |day| create(:telemetry_log, tree: tree, created_at: Time.utc(2026, 12, day, 12)) }
        create(:ai_insight, analyzable: tree.cluster, insight_type: :daily_health_summary, target_date: Date.new(2026, 12, 19))
      end

      # Вікно — тиждень: доба, що випала за нього, чекає руки, а та, що стоїть на його краю, — ще ні. Темну від
      # пропущеної відрізняє вже оркестратор: чанк дістає лише доба з телеметрією.
      it "picks up the days of the past week that have no insight, after the reporting day itself" do
        [ 12, 13 ].each { |day| create(:telemetry_log, tree: tree, created_at: Time.utc(2026, 12, day, 12)) }

        travel_to(Time.utc(2026, 12, 21, 1)) do
          described_class.new.perform
          described_class.drain
        end

        expect(orchestrated_days).to eq([ "2026-12-20", *(13..18).map { |day| "2026-12-#{day}" } ])

        InsightGeneratorOrchestratorWorker.drain
        expect(GenerateClusterInsightWorker.jobs.map { |job| job["args"].last }).to eq([ "2026-12-20", "2026-12-13", "2026-12-18" ])
      end

      # 🔴 Добір іде ПІСЛЯ оркестратора звітної доби, тож виняток звідси повторював би джобу разом із ним: два
      # оркестратори пишуть ту саму добу паралельно, а унікальний індекс рядків із порожнім `model_source` не зводить.
      it "does not orchestrate the reporting day again because catching up failed" do
        allow(AiInsight).to receive(:where).and_raise(ActiveRecord::ConnectionFailed, "server closed the connection")
        allow(SilkenNet::SentryReport).to receive(:capture)

        travel_to(Time.utc(2026, 12, 21, 1)) do
          expect { described_class.new.perform("2026-12-20") }.not_to raise_error
        end

        expect(orchestrated_days).to eq([ "2026-12-20" ])
        expect(SilkenNet::SentryReport).to have_received(:capture).with(an_instance_of(ActiveRecord::ConnectionFailed))
      end

      # Добирає лише тік доби звіту: перепрогін давньої доби руками чи з DeadSet не сміє запускати інших.
      it "does not start catching up from a re-run of an old day" do
        travel_to(Time.utc(2026, 12, 21, 1)) { described_class.new.perform("2026-12-19") }

        expect(orchestrated_days).to eq([ "2026-12-19" ])
        expect(described_class.jobs).to be_empty
      end
    end

    context "when no telemetry data available" do
      # Єдина Королева лягла — за добу жодного кадру ніде. Без цього проходу дерева тримали б стрес останньої живої
      # доби весь час темряви: і сторінка дерева, і колір на мапі.
      it "clears the stress of the last live day" do
        tree = create(:tree, status: :active)
        tree.update_column(:latest_stress_index, 0.42)

        travel_to(Time.utc(2026, 12, 21, 1)) do
          described_class.new.perform("2026-12-20")
          InsightGeneratorOrchestratorWorker.drain
        end

        expect(tree.reload.latest_stress_index).to be_nil
        expect(GenerateClusterInsightWorker.jobs).to be_empty
      end

      # ⊕ [ARCH.123] Повістку `global_blackout` знято («П4 — договір NaaS» Р2, ⚖️ founder
      # 2026-12-20): робоча доба без жодного кадру більше не пише cluster-level field_audit.
      # Пін — на відсутність запису саме в будень, де писач доти стріляв.
      it "does not escalate any alert on a weekday without telemetry" do
        create(:cluster)
        weekday = Date.new(2026, 3, 6) # пʼятниця
        weekday += 1 until weekday.on_weekday?

        expect { described_class.new.perform(weekday.to_s) }.not_to change(EwsAlert, :count)
      end
    end

    context "when error handling" do
      it "handles invalid date format" do
        allow(Rails.logger).to receive(:error).with(/Невірний формат дати/)

        expect { described_class.new.perform("not-a-date") }.not_to raise_error

        expect(Rails.logger).to have_received(:error).with(/Невірний формат дати/)
      end

      # [OPS.19] Пін на ДЕТАЛЬ, а не на факт логування: сусідній приклад вище
      # зелений і тоді, коли виняток не біндиться взагалі (`rescue Date::Error`
      # без `=> e`) — саме так дефект і прожив. Тут дві незалежні вимоги:
      # повідомлення винятку доїхало, і аргумент названо ЯВНО (`nil` на cron-шляху
      # мусить читатись як «аргументу не було», а не як порожній рядок).
      it "carries the exception detail AND names the argument explicitly" do
        allow(Rails.logger).to receive(:error)

        described_class.new.perform("not-a-date")

        expect(Rails.logger).to have_received(:error).with(/invalid date/)
        expect(Rails.logger).to have_received(:error).with(/"not-a-date"/)
      end

      it "re-raises a refused enqueue, so Sidekiq repeats the day" do
        allow(InsightGeneratorOrchestratorWorker).to receive(:perform_async).and_raise(RedisClient::CannotConnectError)

        expect { described_class.new.perform("2026-03-06") }.to raise_error(RedisClient::CannotConnectError)
      end
    end
  end
end
