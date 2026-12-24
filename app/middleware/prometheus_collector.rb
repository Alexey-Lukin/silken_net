# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "prometheus/client/formats/text"
require "sidekiq/api"

# = ===================================================================
# 📊 PROMETHEUS COLLECTOR MIDDLEWARE
# = ===================================================================
# Rack middleware that serves the /metrics endpoint for Prometheus scraping.
#
# Security (Task 3):
#   1. IP Allowlist — only localhost and private networks (RFC 1918/4193) that did
#      not come through kamal-proxy, and IPs from PROMETHEUS_ALLOWED_IPS env var.
#   2. HTTP Basic Auth — when PROMETHEUS_AUTH_USER and PROMETHEUS_AUTH_PASSWORD
#      are set, requests must provide valid credentials.
#   3. Non-matching IPs or failed auth → 403 Forbidden.
#
# Sidekiq queue gauges are refreshed on each scrape (cheap Sidekiq::Queue API).
class PrometheusCollector
  METRICS_PATH = "/metrics"

  # RFC 1918 + RFC 4193 private ranges (same as Rack::Attack safelist)
  PRIVATE_RANGES = [
    IPAddr.new("127.0.0.0/8"),
    IPAddr.new("::1/128"),
    IPAddr.new("10.0.0.0/8"),
    IPAddr.new("172.16.0.0/12"),
    IPAddr.new("192.168.0.0/16"),
    IPAddr.new("fc00::/7")
  ].freeze

  def initialize(app)
    @app = app
  end

  def call(env)
    request = Rack::Request.new(env)

    unless request.path == METRICS_PATH
      return @app.call(env)
    end

    # --- SECURITY GATE ---
    return forbidden_response unless allowed_ip?(request)
    return forbidden_response unless authorized?(env)

    # --- REFRESH ON-SCRAPE GAUGES (Sidekiq queues + DB pool + process/runtime) ---
    # Queue/DeadSet gauges — глобальний Redis-факт: семплить лише job-процес
    # (Sidekiq.server?), інакше три scrape-таргети (web/job/coap — 06_03 §2.9)
    # віддають три ІДЕНТИЧНІ серії → потрійний page на одну подію.
    refresh_sidekiq_gauges if Sidekiq.server?
    SilkenNet::Metrics.sample_connection_pool!
    SilkenNet::Metrics.sample_process_runtime!

    # --- RENDER METRICS ---
    body = Prometheus::Client::Formats::Text.marshal(SilkenNet::Metrics::REGISTRY)

    [
      200,
      { "content-type" => Prometheus::Client::Formats::Text::CONTENT_TYPE },
      [ body ]
    ]
  end

  private

  # Check if the request IP is in the allowlist
  #
  # 🔴 [INF.4] A private address is OUR scraper only with at most one X-Forwarded-For entry: Alloy
  # reaches the container past kamal-proxy, and Thruster adds the single one. Through kamal-proxy there
  # are always two or more — a client can add entries, never remove them. That is how a plain request
  # to the anchor's public IP arrives: under the ANCHOR's private address (its HAProxy is `mode tcp`).
  # The raw header is counted because `request.forwarded_for` would read `Forwarded` first.
  def allowed_ip?(request)
    parsed = IPAddr.new(request.ip)

    if PRIVATE_RANGES.any? { |range| range.include?(parsed) }
      return request.get_header("HTTP_X_FORWARDED_FOR").to_s.split(",").size <= 1
    end

    # Check custom allowlist from ENV
    extra_ips = ENV["PROMETHEUS_ALLOWED_IPS"]
    if extra_ips
      extra_ips.split(",").any? do |allowed|
        IPAddr.new(allowed.strip).include?(parsed)
      end
    else
      false
    end
  rescue IPAddr::InvalidAddressError
    false
  end

  # HTTP Basic Auth (optional — only enforced when ENV vars are set)
  def authorized?(env)
    expected_user = ENV["PROMETHEUS_AUTH_USER"]
    expected_pass = ENV["PROMETHEUS_AUTH_PASSWORD"]

    # If no credentials configured, skip auth (rely on IP allowlist alone)
    return true unless expected_user.present? && expected_pass.present?

    auth = Rack::Auth::Basic::Request.new(env)
    return false unless auth.provided? && auth.basic?

    credentials = auth.credentials
    ActiveSupport::SecurityUtils.secure_compare(credentials[0], expected_user) &&
      ActiveSupport::SecurityUtils.secure_compare(credentials[1], expected_pass)
  end

  # Refresh Sidekiq queue gauges on each Prometheus scrape.
  # Uses Sidekiq::Queue API (reads from Redis, ~1ms per queue).
  # [PLAN 1.3]: Monitor ALL queues (strict priority order), not just web3.
  # The `uplink` queue has the highest priority but was previously invisible.
  def refresh_sidekiq_gauges
    all_queues = %w[uplink alerts critical downlink default web3_low low]

    all_queues.each do |queue_name|
      queue = Sidekiq::Queue.new(queue_name)
      SilkenNet::Metrics::SIDEKIQ_QUEUE_SIZE.set(queue.size, labels: { queue: queue_name })
      SilkenNet::Metrics::SIDEKIQ_QUEUE_LATENCY.set(queue.latency, labels: { queue: queue_name })
    end

    # [ARCH.45] DeadSet — job-и, що вичерпали retry.
    SilkenNet::Metrics::SIDEKIQ_DEAD_SET_SIZE.set(Sidekiq::DeadSet.new.size)
    SilkenNet::Metrics::SIDEKIQ_SAMPLE_TIMESTAMP.set(Time.current.to_i)
  rescue => e
    # Don't let Sidekiq/Redis errors break the metrics endpoint: the gauges freeze, and the stamp above says so
    Rails.logger.warn "[Prometheus] Failed to refresh Sidekiq gauges: #{e.message}"
  end

  def forbidden_response
    [ 403, { "content-type" => "text/plain" }, [ "Forbidden" ] ]
  end
end
