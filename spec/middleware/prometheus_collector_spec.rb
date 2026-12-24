# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

RSpec.describe PrometheusCollector, type: :request do
  before do
    # Disable N+1 detection — these tests exercise middleware, not ActiveRecord.
    Prosopite.pause if defined?(Prosopite)
  end

  after do
    Prosopite.resume if defined?(Prosopite)
  end

  # -----------------------------------------------------------------------
  # PASSTHROUGH (non-/metrics requests)
  # -----------------------------------------------------------------------
  describe "passthrough" do
    # Назва обіцяє, що запит дійшов ДО ЗАСТОСУНКУ, а не що він завершився 200:
    # флип `unless`→`if` завернув би `/up` у рендер метрик, і той теж віддав би
    # 200 (`REMOTE_ADDR` у rack-test = 127.0.0.1, тобто гард пропускає). Тож пін
    # мусить називати, ЧИЄ це тіло.
    it "passes non-/metrics requests to the app" do
      get "/up"

      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include("silkennet_")
    end
  end

  # -----------------------------------------------------------------------
  # /metrics ENDPOINT — ACCESS CONTROL
  # -----------------------------------------------------------------------
  describe "GET /metrics" do
    # Запит із контейнерної мережі, як його бачить Puma: сусід — Thruster, решту шляху несе заголовок.
    def scrape(forwarded_for, extra = {})
      get "/metrics", headers: { "REMOTE_ADDR" => "127.0.0.1", "X-Forwarded-For" => forwarded_for }.merge(extra)
    end

    context "when accessed from localhost (127.0.0.1)" do
      it "returns Prometheus text output" do
        get "/metrics", headers: { "REMOTE_ADDR" => "127.0.0.1" }

        expect(response).to have_http_status(:ok)
        expect(response.content_type).to include("text/plain")
        expect(response.body).to include("silkennet_telemetry_processed_total")
        # Рядок TYPE, а не підрядок: стара назва `…_missed_weeks_total` містить нову, а лічильник
        # замість ґейджа множив розрив на ретраї [ARCH.66].
        expect(response.body).to match(/^# TYPE silkennet_anchor_missed_weeks gauge$/)
      end
    end

    context "when accessed from private network (10.x.x.x)" do
      it "returns metrics" do
        get "/metrics", headers: { "REMOTE_ADDR" => "10.0.1.50" }

        expect(response).to have_http_status(:ok)
        expect(response.body).to include("silkennet_telemetry_processed_total")
      end
    end

    context "when accessed from private network (172.16.x.x)" do
      it "returns metrics" do
        get "/metrics", headers: { "REMOTE_ADDR" => "172.16.0.1" }
        expect(response).to have_http_status(:ok)
      end
    end

    context "when accessed from private network (192.168.x.x)" do
      it "returns metrics" do
        get "/metrics", headers: { "REMOTE_ADDR" => "192.168.1.1" }
        expect(response).to have_http_status(:ok)
      end
    end

    context "when accessed from public IP (not in allowlist)" do
      it "returns 403 Forbidden" do
        get "/metrics", headers: { "REMOTE_ADDR" => "8.8.8.8" }

        expect(response).to have_http_status(:forbidden)
        expect(response.body).to eq("Forbidden")
      end
    end

    # 🔴 [INF.4] Приватна адреса за проксі — це адреса АНКЕРА, а не скрейпера: його HAProxy `mode tcp`, тож
    # прямий запит повз Cloudflare, навіть без жодного заголовка, приходить із 10.0.0.x і діставав 200.
    # Скрейп від публічного запиту відрізняє довжина ланцюга: Alloy іде повз kamal-proxy (адресу дописує
    # один Thruster), а крізь нього їх щонайменше дві.
    context "when the request came through proxies" do
      it "admits the scraper, whose only hop is Thruster" do
        expect(scrape("172.18.0.5")).to eq(200)
      end

      it "refuses a direct hit on the anchor, with and without a forged header" do
        expect(scrape("10.0.0.2, 172.18.0.3")).to eq(403)
        expect(scrape("10.1.1.1, 10.0.0.2, 172.18.0.3")).to eq(403)
        expect(scrape("10.0.0.2, 172.18.0.3", "Forwarded" => "for=10.1.1.1")).to eq(403)
        expect(scrape("${jndi:ldap://x}, 10.0.0.2, 172.18.0.3")).to eq(403)
      end

      it "refuses a visitor behind Cloudflare" do
        expect(scrape("198.51.100.7, 10.0.0.2, 172.18.0.3")).to eq(403)
      end
    end

    context "when accessed from IP in PROMETHEUS_ALLOWED_IPS env" do
      around do |example|
        original = ENV["PROMETHEUS_ALLOWED_IPS"]
        ENV["PROMETHEUS_ALLOWED_IPS"] = "203.0.113.0/24,198.51.100.5"
        example.run
      ensure
        if original
          ENV["PROMETHEUS_ALLOWED_IPS"] = original
        else
          ENV.delete("PROMETHEUS_ALLOWED_IPS")
        end
      end

      it "allows IPs from the custom allowlist" do
        get "/metrics", headers: { "REMOTE_ADDR" => "203.0.113.42" }
        expect(response).to have_http_status(:ok)
      end

      it "allows exact IPs from the custom allowlist" do
        get "/metrics", headers: { "REMOTE_ADDR" => "198.51.100.5" }
        expect(response).to have_http_status(:ok)
      end

      it "rejects IPs not in the custom allowlist" do
        get "/metrics", headers: { "REMOTE_ADDR" => "198.51.100.6" }
        expect(response).to have_http_status(:forbidden)
      end

      # Приватна адреса в переліку (`.env.example` має саме `127.0.0.1`) не відчиняє прямого шляху:
      # за проксі її пише сам клієнт.
      it "admits a listed scraper through the proxies, but never a listed private address" do
        ENV["PROMETHEUS_ALLOWED_IPS"] += ",127.0.0.1"

        expect(scrape("203.0.113.42, 10.0.0.2, 172.18.0.3")).to eq(200)
        expect(scrape("127.0.0.1, 10.0.0.2, 172.18.0.3")).to eq(403)
      end
    end

    # -----------------------------------------------------------------------
    # HTTP BASIC AUTH
    # -----------------------------------------------------------------------
    context "with HTTP Basic Auth configured" do
      around do |example|
        original_user = ENV["PROMETHEUS_AUTH_USER"]
        original_pass = ENV["PROMETHEUS_AUTH_PASSWORD"]
        ENV["PROMETHEUS_AUTH_USER"] = "prom"
        ENV["PROMETHEUS_AUTH_PASSWORD"] = "secret123"
        example.run
      ensure
        if original_user
          ENV["PROMETHEUS_AUTH_USER"] = original_user
        else
          ENV.delete("PROMETHEUS_AUTH_USER")
        end
        if original_pass
          ENV["PROMETHEUS_AUTH_PASSWORD"] = original_pass
        else
          ENV.delete("PROMETHEUS_AUTH_PASSWORD")
        end
      end

      it "returns 403 when no credentials are provided from localhost" do
        get "/metrics", headers: { "REMOTE_ADDR" => "127.0.0.1" }
        expect(response).to have_http_status(:forbidden)
      end

      it "returns 403 with wrong credentials" do
        get "/metrics", headers: {
          "REMOTE_ADDR" => "127.0.0.1",
          "HTTP_AUTHORIZATION" => ActionController::HttpAuthentication::Basic.encode_credentials("prom", "wrong")
        }
        expect(response).to have_http_status(:forbidden)
      end

      it "returns metrics with correct credentials" do
        get "/metrics", headers: {
          "REMOTE_ADDR" => "127.0.0.1",
          "HTTP_AUTHORIZATION" => ActionController::HttpAuthentication::Basic.encode_credentials("prom", "secret123")
        }
        expect(response).to have_http_status(:ok)
        expect(response.body).to include("silkennet_")
      end
    end

    # -----------------------------------------------------------------------
    # SIDEKIQ GAUGE REFRESH
    # -----------------------------------------------------------------------
    # Gauge refresh runs ONLY inside the job process (`if Sidekiq.server?`, §2.9 triple-target
    # de-dup). RSpec is not a Sidekiq server → без цього стабу refresh_sidekiq_gauges НЕ бігає,
    # і «Redis error» тест був би вакуумним (raise ніколи не стрілив би).
    describe "Sidekiq gauge refresh (job-process scrape)" do
      before { allow(Sidekiq).to receive(:server?).and_return(true) }

      it "refreshes a gauge for EVERY queue config/sidekiq.yml declares" do
        # Один Sidekiq::Queue.new на кожну чергу — не-вакуумний доказ, що
        # refresh_sidekiq_gauges справді відпрацював, а не лише зареєстровані імена метрик.
        # 🔴 [ARCH.59, 2026-11-04] Перелік ДЕРИВУЄТЬСЯ з `config/sidekiq.yml`, а не пишеться
        # числом: колектор тримає власний літеральний перелік черг, і нова черга, якої він не
        # знає, невидима і для gauge, і для `sn-alert-sidekiq-latency`. Число тут уже раз
        # протухло б мовчки — пін судить ПАРНІСТЬ поіменно.
        declared = YAML.load_file(Rails.root.join("config/sidekiq.yml"), permitted_classes: [ Symbol ])[:queues]
        expect(declared).not_to be_empty
        allow(Sidekiq::Queue).to receive(:new).and_call_original

        get "/metrics", headers: { "REMOTE_ADDR" => "127.0.0.1" }

        declared.each { |queue| expect(Sidekiq::Queue).to have_received(:new).with(queue) }
        expect(Sidekiq::Queue).to have_received(:new).exactly(declared.size).times
        expect(response).to have_http_status(:ok)
        expect(response.body).to include("silkennet_sidekiq_queue_size")
        expect(response.body).to include("silkennet_sidekiq_queue_latency_seconds")
      end

      it "refreshes the DeadSet size gauge [ARCH.45]" do
        allow(Sidekiq::DeadSet).to receive(:new).and_call_original

        get "/metrics", headers: { "REMOTE_ADDR" => "127.0.0.1" }

        expect(Sidekiq::DeadSet).to have_received(:new)
        expect(response).to have_http_status(:ok)
        expect(response.body).to include("silkennet_sidekiq_dead_set_size")
      end
    end

    # 🔴 [S2.4, виміряно з ЖИВОГО стека 2026-09-03] Ці чотири ґейджі не мали жодної серії
    # НІКОЛИ: `sample_connection_pool!` кликав `all_connection_pools`, якого на Rails 8.1
    # немає, а власний `rescue StandardError` ловив `NoMethodError` у `logger.warn`. Сусід
    # `sample_process_runtime!` (наступний рядок колектора) віддавав свої серії, тож
    # «метрики рендеряться» було правдою — і саме тому симптом не читався. Покриття теж
    # лишалось зеленим: request-спека виконувала і тіло, і `rescue`.
    # ⚠️ Форма піна несуча — рівно ЗНАЧЕННЯ в тілі відповіді. Пін на «не кинуло» вакуумний
    # (rescue), а пін на самé імʼя метрики — теж: prometheus-client друкує `# HELP`/`# TYPE`
    # і для ґейджа, якому ніхто нічого не `set`. Дім класу — 06_03 §2.9.
    describe "DB-pool gauge refresh (all scrape targets)" do
      it "populates the four connection-pool gauges with real values on scrape" do
        get "/metrics", headers: { "REMOTE_ADDR" => "127.0.0.1" }

        expect(response).to have_http_status(:ok)
        %w[silkennet_db_pool_size silkennet_db_pool_connections
           silkennet_db_pool_idle silkennet_db_pool_waiting].each do |gauge|
          expect(response.body).to match(/^#{Regexp.escape(gauge)}\{database="[^"]+"\} \d/),
            "#{gauge} не має ЖОДНОГО значення — семплер пулу мовчить (його rescue ковтає збій)"
        end
      end
    end

    describe "on-scrape gauges without a Sidekiq server (web/coap targets)" do
      it "renders metrics but skips the Sidekiq refresh when not a server process" do
        allow(Sidekiq::Queue).to receive(:new) # §2.9: тільки job-процес семплить черги
        allow(Sidekiq).to receive(:server?).and_return(false)

        get "/metrics", headers: { "REMOTE_ADDR" => "127.0.0.1" }

        expect(Sidekiq::Queue).not_to have_received(:new)
        expect(response).to have_http_status(:ok)
      end
    end

    context "when IP address is invalid" do
      it "returns 403 Forbidden" do
        get "/metrics", headers: { "REMOTE_ADDR" => "not_an_ip" }
        expect(response).to have_http_status(:forbidden)
      end
    end

    context "when a public IP is checked and no custom allowlist is configured" do
      around do |example|
        original = ENV.delete("PROMETHEUS_ALLOWED_IPS") # force the extra_ips=nil else-branch
        example.run
      ensure
        ENV["PROMETHEUS_ALLOWED_IPS"] = original if original
      end

      it "returns 403 Forbidden (allowlist absent → no fallback grant)" do
        get "/metrics", headers: { "REMOTE_ADDR" => "8.8.8.8" }
        expect(response).to have_http_status(:forbidden)
      end
    end

    context "when Sidekiq/Redis is unavailable during gauge refresh" do
      it "still returns metrics despite a Sidekiq error (rescue keeps the endpoint up)" do
        allow(Sidekiq).to receive(:server?).and_return(true) # інакше refresh не бігав би — тест вакуумний
        allow(Sidekiq::Queue).to receive(:new).and_raise(Redis::CannotConnectError)

        get "/metrics", headers: { "REMOTE_ADDR" => "127.0.0.1" }
        expect(response).to have_http_status(:ok)
      end

      # 🔴 [S2.4] Без Redis не обробляється нічого, а ґейджі черг і DeadSet стоять на останньому, тобто здоровому, числі.
      # Каже про це штамп зняття: з живим Redis він «зараз», з мертвим — стоїть.
      it "stops the sample stamp, so frozen queue gauges cannot pass for a healthy queue" do
        allow(Sidekiq).to receive(:server?).and_return(true)
        freeze_time
        scrape = lambda do
          get "/metrics", headers: { "REMOTE_ADDR" => "127.0.0.1" }
          response.body[/^silkennet_sidekiq_sample_timestamp_seconds (\S+)$/, 1].to_f
        end

        sampled_at = Time.current.to_i
        expect(scrape.call).to eq(sampled_at)

        travel 1.minute
        allow(Sidekiq::DeadSet).to receive(:new).and_raise(RedisClient::CannotConnectError) # збій на останньому кроці зняття
        expect(scrape.call).to eq(sampled_at)
      end
    end
  end

  # -----------------------------------------------------------------------
  # MIDDLEWARE STACK
  # -----------------------------------------------------------------------
  describe "middleware stack" do
    it "includes PrometheusCollector in the middleware stack" do
      middlewares = Rails.application.middleware.map(&:name)
      expect(middlewares).to include("PrometheusCollector")
    end
  end
end
