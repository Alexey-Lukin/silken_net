# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"
require "net/http"

# Реальний HTTP-прохід (не мок): Puma::Server — внутрішній клас гема, його
# API-дрейф на bump'і має ламати CI, а не деплой мовчки.
RSpec.describe SilkenNet::MetricsExporter do
  it "serves the Prometheus registry on /metrics and 404s any other path" do
    server = described_class.start(port: 0, host: "127.0.0.1")
    expect(server).not_to be_nil

    port = server.connected_ports.first
    metrics = Net::HTTP.get_response(URI("http://127.0.0.1:#{port}/metrics"))
    expect(metrics.code).to eq("200")
    expect(metrics.body).to include("silkennet_")

    other = Net::HTTP.get_response(URI("http://127.0.0.1:#{port}/anything-else"))
    expect(other.code).to eq("404")
  ensure
    server&.stop(true)
  end

  # [S2.4] Пул Puma описує лише web: там за скрейпом стоїть сервер, який приймає відвідувачів. Експортер — теж
  # Puma, з одним власним потоком, і панель не сміє видавати його за пул процесу.
  describe "the Puma pool gauges" do
    def pool_on(server)
      Net::HTTP.get(URI("http://127.0.0.1:#{server.connected_ports.first}/metrics"))[/^silkennet_puma_max_threads (\S+)$/, 1].to_f
    ensure
      server.stop(true)
    end

    before { SilkenNet::Metrics::PUMA_MAX_THREADS.set(0) }

    it "show the server that answers the scrape in the web role" do
      web = Puma::Server.new(->(env) { PrometheusCollector.new(described_class::NOT_FOUND).call(env) }, nil, min_threads: 3, max_threads: 3)
      web.add_tcp_listener("127.0.0.1", 0)
      web.run

      expect(pool_on(web)).to eq(3)
    end

    it "stay silent in the job and coap processes, in the gauge and in the log" do
      allow(Rails.logger).to receive(:warn)

      expect(pool_on(described_class.start(port: 0, host: "127.0.0.1"))).to eq(0)
      expect(Rails.logger).not_to have_received(:warn).with(/Puma stats/)
    end
  end

  it "returns nil instead of raising when the port is already taken" do
    blocker = TCPServer.new("127.0.0.1", 0)
    taken_port = blocker.addr[1]

    expect(described_class.start(port: taken_port, host: "127.0.0.1")).to be_nil
  ensure
    blocker&.close
  end

  it "still returns nil (no NameError) when the Sentry constant is unavailable" do
    hide_const("Sentry")
    blocker = TCPServer.new("127.0.0.1", 0)
    taken_port = blocker.addr[1]

    expect(described_class.start(port: taken_port, host: "127.0.0.1")).to be_nil
  ensure
    blocker&.close
  end
end
