# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

RSpec.describe SilkenNet::LoadTest::DrainBench do
  # Рядки тих самих дерев, покладені ДО старту: у звіті їх бути не сміє.
  let(:forest) do
    SilkenNet::LoadTest::Provisioning.provision(trees: 2).tap { |f| f.trees.each { |tree| create(:telemetry_log, tree: tree) } }
  end
  let(:started_at) { Time.current }
  let(:pushed_at)  { [] }
  let(:worker)     { {} } # `done_at` — коли він закінчить батч, який уже взяв із черги

  before do
    ENV["TELEMETRY_CCM_ENABLED"] = "true"
    freeze_time
    sidekiq_says
    forest
    travel(1.second)
    started_at
  end

  # Що каже про себе Sidekiq. Кінець прогону від цього залежати не сміє: «зайнятих» він оновлює раз на десять секунд, а
  # retry й scheduled у нього спільні на весь Redis.
  def sidekiq_says(busy: 0, retries: 0, scheduled: 0)
    allow(Sidekiq::Queue).to receive(:new) do |name|
      waiting = UnpackTelemetryWorker.jobs.size - (worker[:done_at] ? 1 : 0)
      instance_double(Sidekiq::Queue, size: name == "uplink" ? waiting : 0)
    end
    allow(Sidekiq::Workers).to receive(:new).and_return(instance_double(Sidekiq::Workers, size: busy))
    allow(Sidekiq::RetrySet).to receive(:new).and_return(instance_double(Sidekiq::RetrySet, size: retries))
    allow(Sidekiq::ScheduledSet).to receive(:new).and_return(instance_double(Sidekiq::ScheduledSet, size: scheduled))
  end

  # Один воркер у віртуальному часі: `service` секунд на батч, і дренажить він увесь час, поки гарнес ставить джоби
  # (`push` секунд на звернення до Redis) чи спить. Рядки кладе справжній `UnpackTelemetryWorker`.
  def run_worker(service:, push: 0)
    allow(described_class).to receive(:sleep) { |seconds| work_for(seconds, service) }
    %i[perform_async perform_bulk].each do |enqueue|
      allow(UnpackTelemetryWorker).to receive(enqueue).and_wrap_original do |original, *args, **options|
        pushed_at << (Time.current - started_at)
        original.call(*args, **options)
        work_for(push, service)
      end
    end
  end

  def work_for(seconds, service)
    till = Time.current + seconds
    loop do
      worker[:done_at] ||= Time.current + service if UnpackTelemetryWorker.jobs.any?
      break if worker[:done_at].nil? || worker[:done_at] > till

      travel_to(worker.delete(:done_at), with_usec: true)
      UnpackTelemetryWorker.perform_one
    end
    travel_to(till, with_usec: true)
  end

  # На цьому стоїть критерій кінця: якби кадр гарнеса ставив щось далі по чергах, останній рядок кінцем уже не був би.
  it "кадр гарнеса далі по чергах не ставить нічого" do
    run_worker(service: 1)

    expect { described_class.run_backlog(forest, batches: 1) }.not_to have_enqueued_job
    expect(Sidekiq::Job.jobs).to be_empty
  end

  it "без CCM на сервері відмовляється ще до постановки: з його батча не ліг би жоден рядок" do
    ENV.delete("TELEMETRY_CCM_ENABLED")

    expect { described_class.run_backlog(forest, batches: 1) }.to raise_error(/TELEMETRY_CCM_ENABLED/)
    expect(UnpackTelemetryWorker.jobs).to be_empty
  end

  describe "backlog → μ" do
    # Стеля воркера — батч за секунду, постановка триває три: три батчі лягають ще протягом неї.
    it "рахує час від першої постановки, а не від останньої" do
      run_worker(service: 1, push: 3)

      expect(described_class.run_backlog(forest, batches: 4))
        .to include(mode: :backlog, jobs: 4, wall_s: 4.0, throughput_jobs_s: 1.0, rows_landed: 8, rows_expected: 8)
    end

    {
      "черги порожні й «зайнятих» нуль, а воркер ще працює" => {},
      "чужі джоби в retry і scheduled, «зайнятий» за старим серцем" => { busy: 1, retries: 1, scheduled: 1 }
    }.each do |state, counters|
      it "закінчує на останньому рядку прогону: #{state}" do
        sidekiq_says(**counters)
        run_worker(service: 5)

        expect(described_class.run_backlog(forest, batches: 2))
          .to include(wall_s: 10.0, throughput_jobs_s: 0.2, rows_landed: 4)
      end
    end

    it "каже, скільки рядків не лягло, і в пропускну здатність їх не бере" do
      forest.trees.last.destroy!
      run_worker(service: 1)

      expect(described_class.run_backlog(forest, batches: 4))
        .to include(wall_s: 4.0, throughput_jobs_s: 0.5, rows_landed: 4, rows_expected: 8)
    end

    it "без жодного рядка числа не вигадує, а питає про Sidekiq" do
      allow(described_class).to receive(:sleep) { |seconds| travel_to(Time.current + seconds, with_usec: true) }

      expect { described_class.run_backlog(forest, batches: 1) }.to raise_error(/Sidekiq/)
    end

    # `rails runner` загортає код у кеш запитів: повторне опитування віддавало б перший нуль, хоч рядки вже лягли.
    it "опитує базу, а не кеш запитів" do
      allow(described_class).to receive(:sleep) { |seconds| travel_to(Time.current + seconds, with_usec: true) }
      asked = Hash.new(0)
      count = ->(*, query) { asked[query[:cached].present?] += 1 if query[:sql].start_with?("SELECT COUNT(*) FROM \"telemetry_logs\"") }

      ActiveSupport::Notifications.subscribed(count, "sql.active_record") do
        ActiveRecord::Base.cache { expect { described_class.run_backlog(forest, batches: 1) }.to raise_error(/Sidekiq/) }
      end

      expect(asked).to match(false => be > 1)
    end
  end

  describe "arrival → чи встигає дренаж" do
    it "подає за розкладом, а не спить повний інтервал поверх постановки" do
      run_worker(service: 0.1, push: 0.4)

      report = described_class.run_arrival(forest, batches: 4, lambda_per_s: 2)

      expect(pushed_at).to eq([ 0.0, 0.5, 1.0, 1.5 ])
      expect(report).to include(achieved_lambda: 2.0)
    end

    it "називає темп, якого справді досяг, коли постановка повільніша за запитаний" do
      run_worker(service: 0.1, push: 1)

      expect(described_class.run_arrival(forest, batches: 4, lambda_per_s: 2))
        .to include(lambda_per_s: 2, achieved_lambda: 1.0)
    end

    it "λ вдвічі вища за стелю воркера: черга росте, а хвіст — від останньої подачі до останнього рядка" do
      run_worker(service: 1)

      expect(described_class.run_arrival(forest, batches: 6, lambda_per_s: 2))
        .to include(mode: :arrival, batches: 6, backlog_trajectory: [ 0, 1, 1, 2, 2, 3 ], backlog_diverged: true,
                    drain_tail_s: 3.5, rows_landed: 12, rows_expected: 12)
    end

    it "хвоста не називає, коли лягло не все: останній рядок тоді старший за останню подачу" do
      run_worker(service: 1)
      allow(UnpackTelemetryWorker).to receive(:perform_one).and_wrap_original do |original|
        original.call
        worker[:done_at] = 1.day.from_now # наступний батч узяв і завис
      end

      expect(described_class.run_arrival(forest, batches: 4, lambda_per_s: 1))
        .to include(drain_tail_s: nil, rows_landed: 2, rows_expected: 8)
    end

    it "відмовляє на непозитивному темпі ще до постановки" do
      expect { described_class.run_arrival(forest, batches: 1, lambda_per_s: 0) }
        .to raise_error(ArgumentError, /lambda_per_s/)
    end
  end

  describe "arrival divergence detection" do
    it "flagує монотонно зростаючий backlog, не чіпає плоский" do
      expect(described_class.send(:diverging?, (1..12).to_a)).to be(true)
      expect(described_class.send(:diverging?, Array.new(12, 5))).to be(false)
    end

    # Другий ряд — із живого прогону під стелею: черга хитається й наприкінці порожня.
    it "не бракує здорову λ, коли черга, порожня на старті, раз у раз порожніє й далі" do
      expect(described_class.send(:diverging?, ([ 0 ] * 299) + [ 1 ])).to be(false)
      expect(described_class.send(:diverging?, [ 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 2, 2, 1, 1, 2, 1, 0, 1, 2, 3, 2, 1, 1, 0 ])).to be(false)
    end

    it "withholds a verdict on fewer than six samples (too short to judge a trend)" do
      expect(described_class.send(:diverging?, [ 1, 2, 3, 4, 5 ])).to be(false)
    end
  end
end
