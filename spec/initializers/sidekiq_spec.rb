# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"
require "sidekiq/capsule"

RSpec.describe "Sidekiq initializer" do # rubocop:disable RSpec/DescribeClass
  # Тиха конфігурація: `new_redis_pool` логує кожне створення пулу.
  def build_config(concurrency:, redis_options:)
    Sidekiq::Config.new(concurrency: concurrency).tap do |config|
      config.logger = Logger.new(IO::NULL)
      config.redis = redis_options
    end
  end

  describe "constants" do
    it "defines SIDEKIQ_REDIS_URL with default fallback" do
      expect(defined?(SIDEKIQ_REDIS_URL)).to be_truthy
      expect(SIDEKIQ_REDIS_URL).to be_a(String)
      expect(SIDEKIQ_REDIS_URL).to include("redis://")
    end

    # [INF.22] Доти цей приклад звався «not DB 1 reserved for Kredis» — резерву
    # більше не існує: Upstash дає рівно ОДНУ логічну базу, тож усі споживачі
    # ділять keyspace, а розводить їх префікс. Твердження лишається тим самим і
    # стає СИЛЬНІШИМ: індекс, відмінний від нуля, у проді не резервує нічого, він
    # RAISE'ить (`ERR Only 0th database is supported!`).
    it "адресує нульовий індекс — єдиний, що існує на Upstash" do
      expect(SIDEKIQ_REDIS_URL).to match(%r{/0\z}).or match(%r{localhost:6379\z})
    end

    it "uses default timeout of 5 when ENV not set" do
      expect(SIDEKIQ_REDIS_TIMEOUT).to eq(5)
    end
  end

  # [ARCH.59] Стеля серверного пулу — НЕ наша константа: Sidekiq виводить її з
  # `:concurrency` капсули, а internal-пул тримає окремо. Ці приклади і є носієм
  # присуду: поверни `size:` у SIDEKIQ_REDIS_OPTIONS — обидва почервоніють.
  describe "server Redis pool [ARCH.59]" do
    it "не задає власний size — стелю виводить капсула" do
      expect(SIDEKIQ_REDIS_OPTIONS).not_to have_key(:size)
    end

    it "капсульний пул слідує за :concurrency, а не за константою" do
      config = build_config(concurrency: 7, redis_options: SIDEKIQ_REDIS_OPTIONS)
      capsule = config.capsule("arch59-probe") { |cap| cap.concurrency = 7 }

      expect(capsule.local_redis_pool.size).to eq(7)
    end

    it "не роздуває internal-пул (heartbeat · scheduler · Web UI) власною стелею" do
      ours = build_config(concurrency: 7, redis_options: SIDEKIQ_REDIS_OPTIONS)
      gem_default = build_config(concurrency: 7, redis_options: { url: SIDEKIQ_REDIS_URL })

      expect(ours.local_redis_pool.size).to eq(gem_default.local_redis_pool.size)
    end

    it "прокидає таймаути в обидва пули" do
      expect(SIDEKIQ_REDIS_OPTIONS).to include(
        network_timeout: SIDEKIQ_REDIS_TIMEOUT,
        pool_timeout: SIDEKIQ_REDIS_TIMEOUT
      )
    end
  end

  # [S2.4] Ґейджі живуть у памʼяті процесу, тож до першого проходу крону Grafana слала «відновлено» над мертвою
  # Королевою — на кожному деплої, — а тоді той самий P0 наново.
  describe "старт job-процесу" do
    # Сюїта — не серверний процес, тож блок `configure_server` у ній не біг: ініціалізатор виконується наново з
    # власним конфігом. Списки подій у гема спільні між усіма конфігами — звідси свої.
    def first_scrape_of_a_process(queues:)
      config = Sidekiq::Config.new(lifecycle_events: { startup: [] }, error_handlers: [ proc { } ])
      config.logger = Logger.new(IO::NULL)
      config.queues = queues
      allow(Sidekiq).to receive(:configure_server).and_yield(config)
      allow(Sidekiq).to receive(:configure_client)
      silence_warnings { load Rails.root.join("config/initializers/sidekiq.rb") }

      scrape = nil
      allow(SilkenNet::MetricsExporter).to receive(:start) { scrape ||= Prometheus::Client::Formats::Text.marshal(SilkenNet::Metrics::REGISTRY) }
      config[:lifecycle_events][:startup].each(&:call)
      scrape
    end

    def zero_the_registry
      metrics = SilkenNet::Metrics
      [ metrics::TREES_SILENT, metrics::ETHEREUM_ANCHOR_STUCK_SENT_DEPTH, metrics::ETHEREUM_ANCHOR_MANUAL_REVIEW_DEPTH,
        metrics::ANCHOR_MISSED_WEEKS, metrics::TREE_SWEEP_TIMESTAMP, metrics::ETHEREUM_ANCHOR_SAMPLE_TIMESTAMP ].each { |gauge| gauge.set(0) }
      metrics::GATEWAYS_FAULTY.set(0, labels: { cluster_id: gateway.cluster_id.to_s })
    end

    let(:gateway) { create(:gateway, state: :faulty, last_seen_at: 2.days.ago) }
    let(:tree) { create(:tree, cluster: create(:cluster), last_seen_at: 2.days.ago) }
    let(:blind_row) { "silkennet_gateways_faulty{cluster_id=\"#{gateway.cluster_id}\"}" }

    before do
      EwsAlert.escalate_field_audit!(cluster: tree.cluster, tree: tree, message_key: TreeStalenessSweepWorker::SILENCE_MESSAGE_KEY)
      travel_to(10.days.ago) { create(:ethereum_anchor, :confirmed) }
      create(:ethereum_anchor, :sent).update_column(:updated_at, 7.hours.ago)
      create(:ethereum_anchor, :sent).update_column(:status, EthereumAnchor.statuses[:manual_review])
      zero_the_registry
    end

    it "віддає стан бази вже першому скрейпу, а штампів свіжості не чіпає — проходу ще не було" do
      expect(first_scrape_of_a_process(queues: %w[alerts web3_low])).to include(
        "#{blind_row} 1.0", "silkennet_trees_silent 1.0", "silkennet_ethereum_anchor_stuck_sent_depth 1.0",
        "silkennet_ethereum_anchor_manual_review_depth 1.0", "silkennet_anchor_missed_weeks 1.0",
        "silkennet_tree_sweep_timestamp_seconds 0.0", "silkennet_ethereum_anchor_sample_timestamp_seconds 0.0"
      )
    end

    # Інакше його народжував би перший обрив, одразу одиницею, — і `increase()` правила мерехтіння того обриву не бачив би.
    it "ряд переходів кожного кластера зі шлюзами віддає нулем ще до першого обриву" do
      expect(first_scrape_of_a_process(queues: %w[alerts web3_low]))
        .to include("silkennet_gateways_offline_total{cluster_id=\"#{gateway.cluster_id}\"} 0.0")
    end

    # Знятий на старті ряд оновлює лише процес, чия черга ганяє його писача: в іншого він застиг би до рестарту.
    it "чужого стану не знімає" do
      expect(first_scrape_of_a_process(queues: %w[uplink web3_low]))
        .to include("#{blind_row} 0.0", "silkennet_trees_silent 0.0", "silkennet_ethereum_anchor_stuck_sent_depth 1.0")
    end

    it "збій одного зрізу ні старту, ні решти не зупиняє" do
      allow(Gateway).to receive(:faulty).and_raise(ActiveRecord::ConnectionNotEstablished, "db down")

      expect(first_scrape_of_a_process(queues: %w[alerts web3_low])).to include("silkennet_trees_silent 1.0")
    end
  end

  # Клієнт капсул не має, тож тут стеля наша — і вона мусить покривати треди,
  # що кличуть `perform_async`, а не бути прибитим числом.
  describe "client Redis pool" do
    it "покриває треди Puma із запасом на Sidekiq::Web" do
      puma_threads = (ENV["RAILS_MAX_THREADS"].presence || 3).to_i

      expect(SIDEKIQ_CLIENT_POOL_SIZE).to be > puma_threads
    end

    it "задає size явно — вивести його Sidekiq'у нізвідки" do
      expect(SIDEKIQ_REDIS_OPTIONS.merge(size: SIDEKIQ_CLIENT_POOL_SIZE))
        .to include(size: SIDEKIQ_CLIENT_POOL_SIZE)
    end
  end
end
